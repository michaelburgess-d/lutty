#!/usr/bin/env python3
"""
EVALUATION ONLY — not wired into build/manifest; owner gate per Plan 50.

Evaluates OpenCLIP ViT-B-32 (Core ML .mlpackage and/or PyTorch FP32 reference)
against Plan 50 Stage 2 gates:
  (a) PARITY: 32 deterministic synthetic images + 16 fixed prompts, Core ML vs
      PyTorch FP32 reference (PASS/FAIL vs mean cosine >= 0.995).
  (b) CORPUS: embeds media files found under Samples/ (including Samples/Extra/,
      Samples/Media/, Samples/Fixtures/), runs Plan 50 queries + negative query,
      reports top-5, rank of expected files, and negative query max score.
  (c) LATENCY: median of 20 text embeds + 20 image embeds per active backend.
  (d) FIND-SIMILAR: ranks corpus by image-image cosine similarity for an anchor
      and checks whether same-stem Lavender relatives outrank Pacific coastline.

Never commit weights or generated model packages into git.
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Callable, Optional

MODEL_ARCH = "ViT-B-32"
DEFAULT_PRETRAINED_TAG = "datacomp_xl_s13b_b90k"
IMAGE_SIZE = 224
PARITY_THRESHOLD = 0.995
SYNTHETIC_IMAGE_COUNT = 32
LATENCY_ITERATIONS = 20
LATENCY_WARMUP = 3

STILL_EXTENSIONS = {
    ".jpg",
    ".jpeg",
    ".png",
    ".heic",
    ".heif",
    ".tif",
    ".tiff",
    ".webp",
    ".bmp",
    ".arw",
    ".dng",
    ".cr2",
    ".cr3",
    ".nef",
    ".raf",
    ".orf",
}
VIDEO_EXTENSIONS = {".mp4", ".mov", ".m4v", ".mkv"}

FIXED_PARITY_PROMPTS = [
    "purple lavender field",
    "ocean coastline waves",
    "close up flower",
    "snowy mountain",
    "golden hour sunset beach",
    "portrait in studio lighting",
    "neon city street at night",
    "dense green forest canopy",
    "black and white architecture",
    "warm cozy cafe interior",
    "people laughing outdoors",
    "red sports car on mountain road",
    "macro raindrops on window glass",
    "aerial view of winding river",
    "calm lake reflecting clouds",
    "minimalist wooden desk workspace",
]

# Plan 50 verification queries and expected filenames (None = negative query).
PLAN_QUERIES: list[tuple[str, Optional[str]]] = [
    ("purple lavender field", "Lavender-Rec709.mp4"),
    ("ocean coastline waves", "Pacific-Arena-Cove-Stereo.mp4"),
    ("close up flower", "Sony-RX100V-Flower.ARW"),
    ("snowy mountain", None),
]

FIND_SIMILAR_ANCHOR = "Lavender-Rec709.mp4"
FIND_SIMILAR_EXPECTED_RELATIVES = (
    "Lavender-SLog3-Cine-Derived.mp4",
    "Lavender-Stereo-Demo.mp4",
)
FIND_SIMILAR_DISTRACTOR = "Pacific-Arena-Cove-Stereo.mp4"


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "EVALUATION ONLY: Run parity, corpus retrieval, latency, and "
            "Find Similar agreement probes for OpenCLIP ViT-B-32 (Plan 50 Stage 2)."
        )
    )
    parser.add_argument(
        "--coreml-dir",
        type=Path,
        default=None,
        help="Directory containing clip-vit-b32-image*.mlpackage and clip-vit-b32-text*.mlpackage.",
    )
    parser.add_argument(
        "--torch",
        action="store_true",
        help="Run corpus, latency, and Find Similar evaluation on the PyTorch FP32 reference.",
    )
    parser.add_argument(
        "--palettized",
        action="store_true",
        help="When --coreml-dir is set, load the *-palettized.mlpackage variants instead of FP16.",
    )
    parser.add_argument(
        "--weights",
        type=Path,
        default=None,
        help=(
            "Optional local checkpoint path for PyTorch reference (avoids downloading "
            "pretrained tag 'datacomp_xl_s13b_b90k')."
        ),
    )
    parser.add_argument(
        "--samples",
        type=Path,
        default=Path("Samples"),
        help="Root samples directory (default: Samples).",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=None,
        help="Optional path to write full JSON evaluation report.",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=0,
        help="Deterministic seed for synthetic parity images (default: 0).",
    )
    return parser.parse_args(argv)


def l2_normalize(vec: Any) -> Any:
    import numpy as np

    arr = np.asarray(vec, dtype=np.float32).reshape(-1)
    norm = float(np.linalg.norm(arr))
    if not math.isfinite(norm) or norm <= 0.0:
        return np.zeros_like(arr, dtype=np.float32)
    return arr / norm


def cosine_similarity(a: Any, b: Any) -> float:
    import numpy as np

    va = l2_normalize(a)
    vb = l2_normalize(b)
    return float(np.clip(np.dot(va, vb), -1.0, 1.0))


def center_crop_square_224(image: Any) -> Any:
    """Match OpenCLIP's Resize(224, BICUBIC) shortest-edge + CenterCrop(224)."""
    from PIL import Image

    rgb = image.convert("RGB")
    w, h = rgb.size
    if w <= 0 or h <= 0:
        raise ValueError(f"Empty image dimensions: {w}x{h}")
    if w < h:
        new_w = IMAGE_SIZE
        new_h = max(IMAGE_SIZE, int(round(h * (IMAGE_SIZE / float(w)))))
    else:
        new_h = IMAGE_SIZE
        new_w = max(IMAGE_SIZE, int(round(w * (IMAGE_SIZE / float(h)))))
    resized = rgb.resize((new_w, new_h), Image.Resampling.BICUBIC)
    left = (new_w - IMAGE_SIZE) // 2
    top = (new_h - IMAGE_SIZE) // 2
    return resized.crop((left, top, left + IMAGE_SIZE, top + IMAGE_SIZE))


def generate_synthetic_images(count: int, seed: int) -> list[Any]:
    """Generate `count` deterministic 224x224 RGB PIL images (gradients, bands, rings, checkers)."""
    import numpy as np
    from PIL import Image

    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:IMAGE_SIZE, 0:IMAGE_SIZE].astype(np.float32)
    nx = xx / float(IMAGE_SIZE - 1)
    ny = yy / float(IMAGE_SIZE - 1)

    images: list[Any] = []
    for idx in range(count):
        pattern = idx % 4
        c1 = rng.uniform(0.0, 1.0, size=3).astype(np.float32)
        c2 = rng.uniform(0.0, 1.0, size=3).astype(np.float32)
        if pattern == 0:
            # Rotated linear gradient.
            angle = float(rng.uniform(0.0, 2.0 * math.pi))
            t = 0.5 + 0.5 * (
                math.cos(angle) * (nx - 0.5) * 2.0 + math.sin(angle) * (ny - 0.5) * 2.0
            )
            t = np.clip(t, 0.0, 1.0)[..., None]
            arr = c1 * (1.0 - t) + c2 * t
        elif pattern == 1:
            # Radial concentric rings.
            cx = float(rng.uniform(0.25, 0.75))
            cy = float(rng.uniform(0.25, 0.75))
            freq = float(rng.uniform(4.0, 14.0))
            r = np.sqrt((nx - cx) ** 2 + (ny - cy) ** 2)
            t = (0.5 + 0.5 * np.sin(r * freq * math.pi))[..., None]
            arr = c1 * (1.0 - t) + c2 * t
        elif pattern == 2:
            # Checkerboard blocks + diagonal stripe.
            cell = int(rng.integers(8, 32))
            mask = (((xx.astype(np.int32) // cell) + (yy.astype(np.int32) // cell)) % 2).astype(
                np.float32
            )[..., None]
            arr = c1 * (1.0 - mask) + c2 * mask
        else:
            # Low-frequency smooth noise blended with horizontal bars.
            low = rng.uniform(0.0, 1.0, size=(16, 16, 3)).astype(np.float32)
            low_img = Image.fromarray((low * 255.0).astype(np.uint8), mode="RGB").resize(
                (IMAGE_SIZE, IMAGE_SIZE), Image.Resampling.BICUBIC
            )
            arr = np.asarray(low_img, dtype=np.float32) / 255.0
            stripe = (0.5 + 0.5 * np.sin(ny * float(rng.uniform(6.0, 18.0)) * math.pi))[..., None]
            arr = np.clip(0.65 * arr + 0.35 * (c1 * stripe + c2 * (1.0 - stripe)), 0.0, 1.0)

        uint8_img = np.clip(np.round(arr * 255.0), 0, 255).astype(np.uint8)
        images.append(Image.fromarray(uint8_img, mode="RGB"))
    return images


def discover_corpus_files(samples_dir: Path) -> list[Path]:
    """Collect candidate media files under Samples/ (including Samples/Extra, Media, Fixtures)."""
    if not samples_dir.exists():
        return []
    discovered: list[Path] = []
    for path in sorted(samples_dir.rglob("*")):
        if not path.is_file():
            continue
        ext = path.suffix.lower()
        if ext in STILL_EXTENSIONS or ext in VIDEO_EXTENSIONS:
            discovered.append(path)
    return discovered


def decode_corpus_image(
    path: Path,
    ffmpeg_bin: Optional[str],
    temp_dir: Path,
) -> tuple[Optional[Any], Optional[str]]:
    """Decode a still or extract one video poster frame; returns (PIL_RGB_224, skip_reason)."""
    from PIL import Image

    ext = path.suffix.lower()
    if ext in STILL_EXTENSIONS:
        try:
            with Image.open(path) as img:
                return center_crop_square_224(img), None
        except Exception as exc:
            return None, f"PIL failed to decode still ({type(exc).__name__}: {exc})"

    if ext in VIDEO_EXTENSIONS:
        if ffmpeg_bin is None:
            return None, "ffmpeg not found on PATH (video poster extraction skipped)"
        poster_path = temp_dir / f"{path.stem}_{abs(hash(str(path)))}.png"
        for seek_seconds in ("1.0", "0.0"):
            cmd = [
                ffmpeg_bin,
                "-hide_banner",
                "-loglevel",
                "error",
                "-y",
                "-ss",
                seek_seconds,
                "-i",
                str(path),
                "-frames:v",
                "1",
                str(poster_path),
            ]
            proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
            if proc.returncode == 0 and poster_path.is_file() and poster_path.stat().st_size > 0:
                try:
                    with Image.open(poster_path) as img:
                        cropped = center_crop_square_224(img)
                    poster_path.unlink(missing_ok=True)
                    return cropped, None
                except Exception as exc:
                    poster_path.unlink(missing_ok=True)
                    return None, f"PIL failed to read ffmpeg poster ({type(exc).__name__}: {exc})"
        poster_path.unlink(missing_ok=True)
        return None, "ffmpeg failed to extract a poster frame"

    return None, f"unsupported extension '{ext}'"


class TorchBackend:
    """PyTorch FP32 OpenCLIP reference backend."""

    def __init__(self, weights_path: Optional[Path]) -> None:
        import open_clip  # type: ignore[import-not-found]
        import torch

        self.name = "torch-fp32"
        self._torch = torch
        if weights_path is not None:
            resolved = weights_path.expanduser().resolve()
            if not resolved.is_file():
                raise FileNotFoundError(f"--weights file does not exist: {resolved}")
            pretrained = str(resolved)
        else:
            print(
                f"[WARN] Loading PyTorch reference with pretrained='{DEFAULT_PRETRAINED_TAG}' "
                "(may download weights if not cached locally).",
                file=sys.stderr,
            )
            pretrained = DEFAULT_PRETRAINED_TAG

        model, _train_tf, val_tf = open_clip.create_model_and_transforms(
            MODEL_ARCH,
            pretrained=pretrained,
            device="cpu",
        )
        model.eval()
        model.float()
        self.model = model
        self.preprocess = val_tf
        self.tokenizer = open_clip.get_tokenizer(MODEL_ARCH)

    def embed_image(self, pil_image: Any) -> Any:
        import torch.nn.functional as F

        tensor = self.preprocess(pil_image).unsqueeze(0).float()
        with self._torch.no_grad():
            feat = self.model.encode_image(tensor)
            feat = F.normalize(feat.float(), p=2, dim=-1)
        return feat.squeeze(0).cpu().numpy()

    def embed_text(self, prompt: str) -> Any:
        import torch.nn.functional as F

        tokens = self.tokenizer([prompt])
        with self._torch.no_grad():
            feat = self.model.encode_text(tokens)
            feat = F.normalize(feat.float(), p=2, dim=-1)
        return feat.squeeze(0).cpu().numpy()

    def tokenize_int32(self, prompt: str) -> Any:
        import numpy as np

        tokens = self.tokenizer([prompt]).cpu().numpy().astype(np.int32)
        return tokens


class CoreMLBackend:
    """Core ML .mlpackage backend via coremltools.models.MLModel."""

    def __init__(self, coreml_dir: Path, palettized: bool, tokenizer_fn: Callable[[str], Any]) -> None:
        import coremltools as ct  # type: ignore[import-not-found]

        suffix = "-palettized" if palettized else ""
        self.name = f"coreml{'-palettized' if palettized else '-fp16'}"
        image_pkg = coreml_dir / f"clip-vit-b32-image{suffix}.mlpackage"
        text_pkg = coreml_dir / f"clip-vit-b32-text{suffix}.mlpackage"
        if not image_pkg.exists():
            raise FileNotFoundError(f"Missing Core ML image model: {image_pkg}")
        if not text_pkg.exists():
            raise FileNotFoundError(f"Missing Core ML text model: {text_pkg}")

        self.image_model_path = image_pkg
        self.text_model_path = text_pkg
        self.image_model = ct.models.MLModel(str(image_pkg))
        self.text_model = ct.models.MLModel(str(text_pkg))
        self._tokenize_int32 = tokenizer_fn

        self._image_input_name = self.image_model.get_spec().description.input[0].name
        self._image_output_name = self.image_model.get_spec().description.output[0].name
        self._text_input_name = self.text_model.get_spec().description.input[0].name
        self._text_output_name = self.text_model.get_spec().description.output[0].name

    def embed_image(self, pil_image: Any) -> Any:
        prepared = pil_image if pil_image.size == (IMAGE_SIZE, IMAGE_SIZE) else center_crop_square_224(pil_image)
        out = self.image_model.predict({self._image_input_name: prepared})
        return l2_normalize(out[self._image_output_name])

    def embed_text(self, prompt: str) -> Any:
        token_ids = self._tokenize_int32(prompt)
        out = self.text_model.predict({self._text_input_name: token_ids})
        return l2_normalize(out[self._text_output_name])


def evaluate_parity(
    torch_backend: TorchBackend,
    coreml_backend: CoreMLBackend,
    seed: int,
) -> dict[str, Any]:
    synth_images = generate_synthetic_images(SYNTHETIC_IMAGE_COUNT, seed=seed)

    image_cosines = [
        cosine_similarity(torch_backend.embed_image(img), coreml_backend.embed_image(img))
        for img in synth_images
    ]
    text_cosines = [
        cosine_similarity(torch_backend.embed_text(prompt), coreml_backend.embed_text(prompt))
        for prompt in FIXED_PARITY_PROMPTS
    ]

    image_mean = float(statistics.fmean(image_cosines))
    image_min = float(min(image_cosines))
    text_mean = float(statistics.fmean(text_cosines))
    text_min = float(min(text_cosines))

    return {
        "threshold": PARITY_THRESHOLD,
        "seed": seed,
        "image": {
            "count": len(image_cosines),
            "mean_cosine": image_mean,
            "min_cosine": image_min,
            "pass": image_mean >= PARITY_THRESHOLD,
        },
        "text": {
            "count": len(text_cosines),
            "mean_cosine": text_mean,
            "min_cosine": text_min,
            "pass": text_mean >= PARITY_THRESHOLD,
        },
        "overall_pass": (image_mean >= PARITY_THRESHOLD) and (text_mean >= PARITY_THRESHOLD),
    }


def evaluate_corpus_and_similarity(
    backend: Any,
    samples_dir: Path,
    decoded_items: list[tuple[str, Path, Any]],
    skipped_items: list[dict[str, str]],
) -> dict[str, Any]:
    embeddings: dict[str, Any] = {}
    name_to_rel: dict[str, str] = {}
    for rel_path, full_path, pil_img in decoded_items:
        embeddings[rel_path] = backend.embed_image(pil_img)
        name_to_rel[full_path.name] = rel_path

    skipped_by_name = {Path(item["file"]).name: item["reason"] for item in skipped_items}

    query_results: list[dict[str, Any]] = []
    for query_text, expected_name in PLAN_QUERIES:
        q_emb = backend.embed_text(query_text)
        scored = [
            (rel_path, cosine_similarity(q_emb, img_emb))
            for rel_path, img_emb in embeddings.items()
        ]
        scored.sort(key=lambda pair: (-pair[1], pair[0]))

        expected_rank: Optional[int] = None
        expected_score: Optional[float] = None
        expected_status = "negative_query"
        if expected_name is not None:
            if expected_name in name_to_rel:
                target_rel = name_to_rel[expected_name]
                for rank_idx, (rel_path, score) in enumerate(scored, start=1):
                    if rel_path == target_rel:
                        expected_rank = rank_idx
                        expected_score = score
                        expected_status = "ranked"
                        break
            elif expected_name in skipped_by_name:
                expected_status = f"skipped ({skipped_by_name[expected_name]})"
            else:
                expected_status = "not_found"

        query_results.append(
            {
                "query": query_text,
                "expected_file": expected_name,
                "expected_status": expected_status,
                "expected_rank": expected_rank,
                "expected_score": expected_score,
                "max_score": scored[0][1] if scored else None,
                "top5": [{"file": rel, "cosine": score} for rel, score in scored[:5]],
            }
        )

    # (d) Find-Similar agreement.
    anchor_rel: Optional[str] = None
    if FIND_SIMILAR_ANCHOR in name_to_rel:
        anchor_rel = name_to_rel[FIND_SIMILAR_ANCHOR]
    elif decoded_items:
        anchor_rel = decoded_items[0][0]

    find_similar: dict[str, Any]
    if anchor_rel is None or len(embeddings) < 2:
        find_similar = {
            "anchor": anchor_rel,
            "status": "skipped (fewer than 2 embedded corpus items)",
            "ranking": [],
            "relatives_outrank_pacific": None,
        }
    else:
        anchor_emb = embeddings[anchor_rel]
        sim_scored = [
            (rel_path, cosine_similarity(anchor_emb, emb))
            for rel_path, emb in embeddings.items()
            if rel_path != anchor_rel
        ]
        sim_scored.sort(key=lambda pair: (-pair[1], pair[0]))
        ranks = {Path(rel).name: (idx, score) for idx, (rel, score) in enumerate(sim_scored, start=1)}

        pacific_entry = ranks.get(FIND_SIMILAR_DISTRACTOR)
        present_relatives = [
            name
            for name in ranks
            if name in FIND_SIMILAR_EXPECTED_RELATIVES or name.startswith("Lavender-")
        ]
        outranks: Optional[bool] = None
        if pacific_entry is not None and present_relatives:
            pacific_rank = pacific_entry[0]
            outranks = all(ranks[rel_name][0] < pacific_rank for rel_name in present_relatives)

        find_similar = {
            "anchor": anchor_rel,
            "expected_relatives_present": present_relatives,
            "pacific_rank": pacific_entry[0] if pacific_entry else None,
            "pacific_cosine": pacific_entry[1] if pacific_entry else None,
            "relatives_outrank_pacific": outranks,
            "ranking": [{"file": rel, "cosine": score} for rel, score in sim_scored[:10]],
        }

    return {
        "samples_dir": str(samples_dir),
        "embedded_count": len(embeddings),
        "skipped": skipped_items,
        "queries": query_results,
        "find_similar": find_similar,
    }


def evaluate_latency(backend: Any, sample_image: Any) -> dict[str, Any]:
    sample_prompt = FIXED_PARITY_PROMPTS[0]

    for _ in range(LATENCY_WARMUP):
        backend.embed_text(sample_prompt)
        backend.embed_image(sample_image)

    text_ms: list[float] = []
    for _ in range(LATENCY_ITERATIONS):
        t0 = time.perf_counter()
        backend.embed_text(sample_prompt)
        text_ms.append((time.perf_counter() - t0) * 1000.0)

    image_ms: list[float] = []
    for _ in range(LATENCY_ITERATIONS):
        t0 = time.perf_counter()
        backend.embed_image(sample_image)
        image_ms.append((time.perf_counter() - t0) * 1000.0)

    return {
        "iterations": LATENCY_ITERATIONS,
        "text_median_ms": float(statistics.median(text_ms)),
        "text_mean_ms": float(statistics.fmean(text_ms)),
        "image_median_ms": float(statistics.median(image_ms)),
        "image_mean_ms": float(statistics.fmean(image_ms)),
    }


def print_report(report: dict[str, Any]) -> None:
    print("=== OpenCLIP ViT-B-32 Evaluation Report (EVALUATION ONLY) ===")

    parity = report.get("parity")
    if parity is None:
        print("\n[PARITY] Skipped (--coreml-dir not provided).")
    else:
        img = parity["image"]
        txt = parity["text"]
        verdict = "PASS" if parity["overall_pass"] else "FAIL"
        print(f"\n[PARITY] Overall: {verdict} (threshold >= {parity['threshold']:.3f})")
        print(
            f"  Image ({img['count']} synthetic): mean={img['mean_cosine']:.6f}, "
            f"min={img['min_cosine']:.6f} -> {'PASS' if img['pass'] else 'FAIL'}"
        )
        print(
            f"  Text  ({txt['count']} prompts):   mean={txt['mean_cosine']:.6f}, "
            f"min={txt['min_cosine']:.6f} -> {'PASS' if txt['pass'] else 'FAIL'}"
        )

    for backend_name, data in report.get("backends", {}).items():
        print(f"\n--- Backend: {backend_name} ---")
        lat = data["latency"]
        print(
            f"[LATENCY] ({lat['iterations']} runs) "
            f"text median={lat['text_median_ms']:.2f} ms (mean {lat['text_mean_ms']:.2f} ms), "
            f"image median={lat['image_median_ms']:.2f} ms (mean {lat['image_mean_ms']:.2f} ms)"
        )

        corpus = data["corpus"]
        print(
            f"[CORPUS] Embedded {corpus['embedded_count']} files from {corpus['samples_dir']}; "
            f"skipped {len(corpus['skipped'])}."
        )
        for skipped in corpus["skipped"]:
            print(f"  skipped: {skipped['file']} ({skipped['reason']})")

        for q in corpus["queries"]:
            if q["expected_file"] is None:
                max_s = f"{q['max_score']:.4f}" if q["max_score"] is not None else "n/a"
                print(f"\n  Query (NEGATIVE): \"{q['query']}\" -> max cosine={max_s}")
            else:
                rank_desc = (
                    f"rank #{q['expected_rank']} (cosine={q['expected_score']:.4f})"
                    if q["expected_rank"] is not None
                    else q["expected_status"]
                )
                print(
                    f"\n  Query: \"{q['query']}\" | expected={q['expected_file']} -> {rank_desc}"
                )
            for idx, hit in enumerate(q["top5"], start=1):
                print(f"    {idx}. {hit['file']:48s} cosine={hit['cosine']:.4f}")

        fs = corpus["find_similar"]
        print(f"\n[FIND-SIMILAR] Anchor: {fs.get('anchor')}")
        if fs.get("relatives_outrank_pacific") is True:
            print("  Relatives outrank Pacific-Arena-Cove-Stereo.mp4: PASS")
        elif fs.get("relatives_outrank_pacific") is False:
            print("  Relatives outrank Pacific-Arena-Cove-Stereo.mp4: FAIL")
        else:
            print("  Relatives outrank Pacific-Arena-Cove-Stereo.mp4: N/A (required files not embedded)")
        for idx, hit in enumerate(fs.get("ranking", []), start=1):
            print(f"    {idx}. {hit['file']:48s} cosine={hit['cosine']:.4f}")


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    if args.coreml_dir is None and not args.torch:
        print(
            "[ERROR] Specify --coreml-dir DIR and/or --torch to run evaluation.",
            file=sys.stderr,
        )
        return 2

    torch_backend = TorchBackend(weights_path=args.weights)
    coreml_backend: Optional[CoreMLBackend] = None
    if args.coreml_dir is not None:
        coreml_backend = CoreMLBackend(
            coreml_dir=args.coreml_dir.expanduser().resolve(),
            palettized=args.palettized,
            tokenizer_fn=torch_backend.tokenize_int32,
        )

    report: dict[str, Any] = {
        "model": MODEL_ARCH,
        "seed": args.seed,
        "parity": None,
        "backends": {},
    }

    if coreml_backend is not None:
        report["parity"] = evaluate_parity(torch_backend, coreml_backend, seed=args.seed)

    # Decode corpus once so all evaluated backends see identical RGB frames.
    samples_dir = args.samples.expanduser().resolve()
    ffmpeg_bin = shutil.which("ffmpeg")
    discovered = discover_corpus_files(samples_dir)
    decoded_items: list[tuple[str, Path, Any]] = []
    skipped_items: list[dict[str, str]] = []

    with tempfile.TemporaryDirectory(prefix="lutty-openclip-eval-") as tmp:
        tmp_path = Path(tmp)
        for file_path in discovered:
            rel_path = str(file_path.relative_to(samples_dir))
            img, skip_reason = decode_corpus_image(file_path, ffmpeg_bin=ffmpeg_bin, temp_dir=tmp_path)
            if img is not None:
                decoded_items.append((rel_path, file_path, img))
            else:
                skipped_items.append({"file": rel_path, "reason": skip_reason or "unknown"})

    active_backends: list[Any] = []
    if coreml_backend is not None:
        active_backends.append(coreml_backend)
    if args.torch:
        active_backends.append(torch_backend)

    latency_image = generate_synthetic_images(1, seed=args.seed)[0]
    for backend in active_backends:
        report["backends"][backend.name] = {
            "latency": evaluate_latency(backend, sample_image=latency_image),
            "corpus": evaluate_corpus_and_similarity(
                backend,
                samples_dir=samples_dir,
                decoded_items=decoded_items,
                skipped_items=skipped_items,
            ),
        }

    print_report(report)

    if args.out is not None:
        out_path = args.out.expanduser().resolve()
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"\nWrote JSON report to {out_path}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
