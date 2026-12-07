#!/usr/bin/env python3
"""
EVALUATION ONLY — not wired into build/manifest; owner gate per Plan 50.

Reproducible OpenCLIP ViT-B-32 -> Core ML (.mlpackage) conversion probe for
Plan 50 Stage 2 evaluation (laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K).

Produces:
  - clip-vit-b32-image.mlpackage            (FP16 MLProgram, macOS 14+)
  - clip-vit-b32-text.mlpackage             (FP16 MLProgram, macOS 14+)
  - clip-vit-b32-image-palettized.mlpackage (when --palettize 8, 8-bit k-means)
  - clip-vit-b32-text-palettized.mlpackage  (when --palettize 8, 8-bit k-means)
  - vocab.json / merges.txt                 (copied/exported from local assets when available)

Never commit generated weights or .mlpackage directories into git.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import os
import platform
import random
import shutil
import sys
from pathlib import Path
from typing import Any, Optional

MODEL_ARCH = "ViT-B-32"
DEFAULT_PRETRAINED_TAG = "datacomp_xl_s13b_b90k"
HF_REPO_URL = "https://huggingface.co/laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K"

# OpenCLIP ViT-B-32 channel normalization statistics.
CLIP_MEAN = [0.48145466, 0.4578275, 0.40821073]
CLIP_STD = [0.26862954, 0.26130258, 0.27577711]
IMAGE_SIZE = 224
CONTEXT_LENGTH = 77
SOT_TOKEN_ID = 49406
EOT_TOKEN_ID = 49407


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "EVALUATION ONLY: Convert OpenCLIP ViT-B-32 (datacomp_xl_s13b_b90k) "
            "to Core ML mlpackage artifacts for Plan 50 Stage 2."
        )
    )
    parser.add_argument(
        "--out",
        type=Path,
        required=True,
        help="Output directory for .mlpackage models and tokenizer assets.",
    )
    parser.add_argument(
        "--weights",
        type=Path,
        default=None,
        help=(
            "Optional path to a local checkpoint (.safetensors / .bin / .pt). "
            "If omitted, open_clip downloads pretrained tag 'datacomp_xl_s13b_b90k'."
        ),
    )
    parser.add_argument(
        "--palettize",
        choices=("8", "none"),
        default="8",
        help="Weight palettization mode: '8' (8-bit k-means, default) or 'none' (FP16 only).",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=0,
        help="Deterministic PRNG seed for tracing inputs and k-means palettization (default: 0).",
    )
    return parser.parse_args(argv)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def artifact_size_bytes(path: Path) -> int:
    if path.is_file():
        return path.stat().st_size
    total = 0
    for root, _dirs, files in os.walk(path):
        for name in files:
            total += (Path(root) / name).stat().st_size
    return total


def format_bytes(num_bytes: int) -> str:
    mib = num_bytes / (1024.0 * 1024.0)
    return f"{num_bytes:,} B ({mib:.2f} MiB)"


def locate_cached_pretrained_weights(open_clip: Any) -> Optional[Path]:
    """Best-effort offline lookup of the local weight file cached by open_clip / huggingface_hub."""
    try:
        cfg = open_clip.pretrained.get_pretrained_cfg(MODEL_ARCH, DEFAULT_PRETRAINED_TAG)
        if not cfg:
            return None
        hf_hub = cfg.get("hf_hub")
        if hf_hub:
            repo_id = hf_hub.rstrip("/")
            from huggingface_hub import hf_hub_download  # type: ignore[import-not-found]

            for filename in ("open_clip_model.safetensors", "open_clip_pytorch_model.bin"):
                try:
                    cached = hf_hub_download(
                        repo_id=repo_id,
                        filename=filename,
                        local_files_only=True,
                    )
                    if cached and Path(cached).is_file():
                        return Path(cached)
                except Exception:
                    continue
    except Exception:
        return None
    return None


def export_tokenizer_assets(
    out_dir: Path,
    weights_path: Optional[Path],
    open_clip: Any,
) -> list[tuple[str, Path, str]]:
    """Copy vocab.json and merges.txt if locatable locally, or materialize from open_clip's bundled BPE."""
    written: list[tuple[str, Path, str]] = []
    search_dirs: list[Path] = []
    if weights_path is not None:
        search_dirs.append(weights_path.parent)
    open_clip_dir = Path(open_clip.__file__).resolve().parent
    search_dirs.append(open_clip_dir)

    found_vocab: Optional[Path] = None
    found_merges: Optional[Path] = None
    for directory in search_dirs:
        v_cand = directory / "vocab.json"
        m_cand = directory / "merges.txt"
        if found_vocab is None and v_cand.is_file():
            found_vocab = v_cand
        if found_merges is None and m_cand.is_file():
            found_merges = m_cand

    vocab_dst = out_dir / "vocab.json"
    merges_dst = out_dir / "merges.txt"

    if found_vocab is not None and found_merges is not None:
        shutil.copy2(found_vocab, vocab_dst)
        shutil.copy2(found_merges, merges_dst)
        written.append(("vocab.json", vocab_dst, f"copied from {found_vocab}"))
        written.append(("merges.txt", merges_dst, f"copied from {found_merges}"))
        return written

    # Fallback: export exact vocab.json and merges.txt offline from open_clip's installed SimpleTokenizer.
    try:
        from open_clip.tokenizer import SimpleTokenizer, default_bpe  # type: ignore[import-not-found]

        tok = SimpleTokenizer()
        vocab_dst.write_text(
            json.dumps(tok.encoder, ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )
        written.append(("vocab.json", vocab_dst, "exported from open_clip.tokenizer.SimpleTokenizer.encoder"))

        bpe_gz = Path(default_bpe())
        if bpe_gz.is_file():
            with gzip.open(bpe_gz, "rt", encoding="utf-8") as fh:
                all_lines = fh.read().splitlines()
            # OpenCLIP slices merges as lines[1 : 49152 - 256 - 2 + 1].
            header = all_lines[0] if all_lines and all_lines[0].startswith("#") else "#version: 0.2"
            merge_lines = all_lines[1 : 49152 - 256 - 2 + 1]
            merges_dst.write_text(
                "\n".join([header, *merge_lines]) + "\n",
                encoding="utf-8",
            )
            written.append(("merges.txt", merges_dst, f"exported from {bpe_gz}"))
            return written
    except Exception as exc:
        print(
            f"[WARN] Could not export tokenizer assets from open_clip package: {exc}",
            file=sys.stderr,
        )

    print(
        "[WARN] Could not locate local vocab.json / merges.txt.\n"
        f"       Obtain them from {HF_REPO_URL}/tree/main (vocab.json and merges.txt)\n"
        f"       or decompress open_clip's bpe_simple_vocab_16e6.txt.gz.",
        file=sys.stderr,
    )
    return written


def build_wrappers_and_convert(args: argparse.Namespace) -> int:
    import coremltools as ct  # type: ignore[import-not-found]
    import numpy as np
    import open_clip  # type: ignore[import-not-found]
    import torch
    import torch.nn as nn
    import torch.nn.functional as F

    random.seed(args.seed)
    np.random.seed(args.seed)
    torch.manual_seed(args.seed)

    # Disable PyTorch's fused _native_multi_head_attention fast path which coremltools cannot lower,
    # and prefer explicit math SDPA over fused Flash/MemEfficient kernels when available.
    if hasattr(torch.backends, "mha") and hasattr(torch.backends.mha, "set_fastpath_enabled"):
        torch.backends.mha.set_fastpath_enabled(False)
    if hasattr(torch.backends, "cuda"):
        if hasattr(torch.backends.cuda, "enable_flash_sdp"):
            torch.backends.cuda.enable_flash_sdp(False)
        if hasattr(torch.backends.cuda, "enable_mem_efficient_sdp"):
            torch.backends.cuda.enable_mem_efficient_sdp(False)
        if hasattr(torch.backends.cuda, "enable_math_sdp"):
            torch.backends.cuda.enable_math_sdp(True)

    weights_path: Optional[Path] = args.weights
    if weights_path is not None:
        weights_path = weights_path.expanduser().resolve()
        if not weights_path.is_file():
            print(f"[ERROR] --weights path does not exist: {weights_path}", file=sys.stderr)
            return 2
        pretrained_arg = str(weights_path)
        print(f"Loading OpenCLIP {MODEL_ARCH} from local weights: {weights_path}")
    else:
        print("=" * 78, file=sys.stderr)
        print(
            "WARNING: --weights was NOT provided.\n"
            f"         Using pretrained='{DEFAULT_PRETRAINED_TAG}' WILL DOWNLOAD ~605 MB\n"
            f"         of weights over the network from {HF_REPO_URL}.",
            file=sys.stderr,
        )
        print("=" * 78, file=sys.stderr)
        pretrained_arg = DEFAULT_PRETRAINED_TAG

    model, _preprocess_train, _preprocess_val = open_clip.create_model_and_transforms(
        MODEL_ARCH,
        pretrained=pretrained_arg,
        device="cpu",
    )
    model.eval()
    model.float()

    class ExplicitMultiheadAttention(nn.Module):
        """Drop-in nn.MultiheadAttention replacement using explicit matmul + softmax for Core ML."""

        def __init__(self, mha: nn.MultiheadAttention) -> None:
            super().__init__()
            self.embed_dim = mha.embed_dim
            self.num_heads = mha.num_heads
            self.head_dim = mha.embed_dim // mha.num_heads
            self.scale = float(self.head_dim) ** -0.5
            self.batch_first = bool(getattr(mha, "batch_first", False))
            self.in_proj_weight = nn.Parameter(mha.in_proj_weight.detach().clone())
            if mha.in_proj_bias is not None:
                self.in_proj_bias = nn.Parameter(mha.in_proj_bias.detach().clone())
            else:
                self.register_parameter("in_proj_bias", None)
            self.out_proj = nn.Linear(mha.embed_dim, mha.embed_dim, bias=mha.out_proj.bias is not None)
            self.out_proj.weight = nn.Parameter(mha.out_proj.weight.detach().clone())
            if mha.out_proj.bias is not None:
                self.out_proj.bias = nn.Parameter(mha.out_proj.bias.detach().clone())

        def forward(
            self,
            query: torch.Tensor,
            key: torch.Tensor,
            value: torch.Tensor,
            key_padding_mask: Optional[torch.Tensor] = None,
            need_weights: bool = False,
            attn_mask: Optional[torch.Tensor] = None,
            average_attn_weights: bool = True,
            is_causal: bool = False,
        ) -> tuple[torch.Tensor, Optional[torch.Tensor]]:
            del key_padding_mask, need_weights, average_attn_weights, is_causal
            if not self.batch_first:
                query = query.transpose(0, 1)
                key = key.transpose(0, 1)
                value = value.transpose(0, 1)

            bsz, tgt_len, embed_dim = query.shape
            src_len = key.shape[1]

            w_q, w_k, w_v = self.in_proj_weight.chunk(3, dim=0)
            if self.in_proj_bias is not None:
                b_q, b_k, b_v = self.in_proj_bias.chunk(3, dim=0)
            else:
                b_q = b_k = b_v = None

            q = F.linear(query, w_q, b_q).view(bsz, tgt_len, self.num_heads, self.head_dim).transpose(1, 2)
            k = F.linear(key, w_k, b_k).view(bsz, src_len, self.num_heads, self.head_dim).transpose(1, 2)
            v = F.linear(value, w_v, b_v).view(bsz, src_len, self.num_heads, self.head_dim).transpose(1, 2)

            attn_scores = torch.matmul(q, k.transpose(-2, -1)) * self.scale
            if attn_mask is not None:
                if attn_mask.dtype == torch.bool:
                    additive = torch.zeros_like(attn_mask, dtype=attn_scores.dtype)
                    additive = additive.masked_fill(attn_mask, float("-inf"))
                else:
                    additive = attn_mask.to(dtype=attn_scores.dtype)
                if additive.dim() == 2:
                    attn_scores = attn_scores + additive.unsqueeze(0).unsqueeze(0)
                elif additive.dim() == 3:
                    attn_scores = attn_scores + additive.view(bsz, self.num_heads, tgt_len, src_len)
                else:
                    attn_scores = attn_scores + additive

            attn_probs = F.softmax(attn_scores, dim=-1)
            out = torch.matmul(attn_probs, v)
            out = out.transpose(1, 2).contiguous().view(bsz, tgt_len, embed_dim)
            out = self.out_proj(out)

            if not self.batch_first:
                out = out.transpose(0, 1)
            return out, None

    def patch_mha_modules(root: nn.Module) -> int:
        replaced = 0
        for name, child in list(root.named_children()):
            if isinstance(child, nn.MultiheadAttention) and child.in_proj_weight is not None:
                setattr(root, name, ExplicitMultiheadAttention(child))
                replaced += 1
            else:
                replaced += patch_mha_modules(child)
        return replaced

    class VisionEncoderWrapper(nn.Module):
        """
        Wraps OpenCLIP's public `encode_image` path to output L2-normalized (1, 512) embeddings.

        Core ML's ImageType protobuf only supports a single scalar `imageScale` (not a
        3-channel per-channel scale list). We therefore pass `scale=1/255` in ct.ImageType
        (delivering float [0, 1] RGB tensors into the graph) and fuse exact per-channel
        CLIP normalization `(x - mean) / std` here — mathematically identical to
        per-channel `scale = 1/(255*std)` and `bias = -mean/std`.
        """

        def __init__(self, clip_model: nn.Module) -> None:
            super().__init__()
            self.clip_model = clip_model
            self.register_buffer("mean", torch.tensor(CLIP_MEAN, dtype=torch.float32).view(1, 3, 1, 1))
            self.register_buffer("std", torch.tensor(CLIP_STD, dtype=torch.float32).view(1, 3, 1, 1))

        def forward(self, image: torch.Tensor) -> torch.Tensor:
            normalized = (image - self.mean) / self.std
            features = self.clip_model.encode_image(normalized)
            return F.normalize(features.float(), p=2, dim=-1)

    class TextEncoderWrapper(nn.Module):
        """
        Primary text wrapper calling OpenCLIP's public `encode_text` path directly
        (token+positional embedding, causal transformer with version-correct tensor layout
        and mask handling, ln_final, EOT argmax pooling, text_projection) + L2-normalization.

        Accepts int32 (1, 77) token IDs for Core ML compatibility and casts to int64 internally
        as required by PyTorch's nn.Embedding and argmax indexing.
        """

        def __init__(self, clip_model: nn.Module) -> None:
            super().__init__()
            self.clip_model = clip_model

        def forward(self, input_ids: torch.Tensor) -> torch.Tensor:
            tokens = input_ids.to(torch.int64)
            features = self.clip_model.encode_text(tokens)
            return F.normalize(features.float(), p=2, dim=-1)

    class ManualTextEncoderWrapper(nn.Module):
        """
        Fallback text wrapper used only if tracing or converting `clip_model.encode_text` fails
        (e.g. due to advanced-indexing EOT pooling in older coremltools). Feeds batch-first NLD
        directly into `transformer` with `clip_model.attn_mask` as-is (open_clip >= 3.x is
        batch-first internally) and pools the EOT token with `torch.gather`.
        """

        def __init__(self, clip_model: nn.Module) -> None:
            super().__init__()
            self.token_embedding = clip_model.token_embedding
            self.positional_embedding = clip_model.positional_embedding
            self.transformer = clip_model.transformer
            self.ln_final = clip_model.ln_final
            self.text_projection = clip_model.text_projection
            attn_mask = getattr(clip_model, "attn_mask", None)
            if attn_mask is not None:
                self.register_buffer("attn_mask", attn_mask.detach().clone())
            else:
                self.register_buffer("attn_mask", None)

        def forward(self, input_ids: torch.Tensor) -> torch.Tensor:
            tokens = input_ids.to(torch.int64)
            x = self.token_embedding(tokens)
            x = x + self.positional_embedding
            # open_clip >= 3.x text Transformer expects batch-first NLD without permuting.
            x = self.transformer(x, attn_mask=self.attn_mask)
            x = self.ln_final(x)

            # Pool the EOT token position (highest token ID in CLIP sequences: 49407).
            eot_indices = tokens.argmax(dim=-1)
            gather_idx = eot_indices.view(-1, 1, 1).expand(-1, 1, x.shape[-1])
            pooled = torch.gather(x, dim=1, index=gather_idx).squeeze(1)

            if self.text_projection is not None:
                if isinstance(self.text_projection, nn.Module):
                    pooled = self.text_projection(pooled)
                else:
                    pooled = pooled @ self.text_projection

            return F.normalize(pooled.float(), p=2, dim=-1)

    # Capture reference outputs before patching MHA to verify mathematical equivalence.
    example_image = torch.rand((1, 3, IMAGE_SIZE, IMAGE_SIZE), dtype=torch.float32)
    example_tokens = torch.zeros((1, CONTEXT_LENGTH), dtype=torch.int32)
    example_tokens[0, 0] = SOT_TOKEN_ID
    example_tokens[0, 1] = 320  # "a"
    example_tokens[0, 2] = 1125  # "photo"
    example_tokens[0, 3] = EOT_TOKEN_ID

    with torch.no_grad():
        mean_t = torch.tensor(CLIP_MEAN, dtype=torch.float32).view(1, 3, 1, 1)
        std_t = torch.tensor(CLIP_STD, dtype=torch.float32).view(1, 3, 1, 1)
        ref_image_emb = F.normalize(model.encode_image((example_image - mean_t) / std_t).float(), p=2, dim=-1)
        ref_text_emb = F.normalize(model.encode_text(example_tokens.to(torch.int64)).float(), p=2, dim=-1)

    patched_count = patch_mha_modules(model)
    print(f"Patched {patched_count} nn.MultiheadAttention modules to explicit matmul attention.")

    # Finite-clamp -inf in causal attn_mask buffers so coremltools k-means palettization and ANE FP16 avoid non-finite constants.
    def clamp_causal_attn_masks(root: nn.Module) -> int:
        clamped = 0
        seen: set[int] = set()
        candidates: list[torch.Tensor] = []
        for name, buf in root.named_buffers():
            if buf is not None and (name == "attn_mask" or name.endswith(".attn_mask")):
                candidates.append(buf)
        direct_mask = getattr(root, "attn_mask", None)
        if isinstance(direct_mask, torch.Tensor):
            candidates.append(direct_mask)
        for mask in candidates:
            if id(mask) in seen or mask.dtype == torch.bool or not mask.is_floating_point():
                continue
            seen.add(id(mask))
            if torch.isneginf(mask).any():
                mask.copy_(torch.where(torch.isneginf(mask), torch.full_like(mask, -10000.0), mask))
                clamped += 1
        return clamped

    clamped_masks = clamp_causal_attn_masks(model)
    if clamped_masks:
        print(f"Clamped -inf to -10000.0 in {clamped_masks} causal attn_mask buffer(s) for palettization/ANE.")

    vision_wrapper = VisionEncoderWrapper(model).eval()
    text_wrapper = TextEncoderWrapper(model).eval()

    with torch.no_grad():
        check_image_emb = vision_wrapper(example_image)
        img_diff = float((ref_image_emb - check_image_emb).abs().max().item())
        print(f"Vision wrapper parity vs open_clip FP32 — max|diff|={img_diff:.2e}")
        if img_diff > 1e-4:
            print("[ERROR] Vision wrapper output diverged from unpatched open_clip reference.", file=sys.stderr)
            return 1
        traced_vision = torch.jit.trace(vision_wrapper, example_image)

    def convert_text_wrapper(wrapper: nn.Module, label: str) -> Any:
        with torch.no_grad():
            check_text_emb = wrapper(example_tokens)
            txt_diff = float((ref_text_emb - check_text_emb).abs().max().item())
            print(f"Text wrapper ({label}) parity vs open_clip FP32 — max|diff|={txt_diff:.2e}")
            if txt_diff > 1e-4:
                raise RuntimeError(
                    f"Text wrapper ({label}) diverged from reference (max|diff|={txt_diff:.2e} > 1e-4)."
                )
            traced = torch.jit.trace(wrapper, example_tokens)

        return ct.convert(
            traced,
            convert_to="mlprogram",
            minimum_deployment_target=ct.target.macOS14,
            compute_precision=ct.precision.FLOAT16,
            inputs=[
                ct.TensorType(
                    name="input_ids",
                    shape=(1, CONTEXT_LENGTH),
                    dtype=np.int32,
                )
            ],
            outputs=[ct.TensorType(name="embedding")],
        )

    out_dir: Path = args.out.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    # Convert vision tower: ct.ImageType applies scalar 1/255 scaling; VisionEncoderWrapper
    # applies exact per-channel (x - CLIP_MEAN) / CLIP_STD (equivalent to per-channel
    # scale 1/(255*std) and bias -mean/std).
    print("Converting vision encoder to Core ML mlprogram (macOS 14+, FP16)...")
    vision_mlmodel = ct.convert(
        traced_vision,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT16,
        inputs=[
            ct.ImageType(
                name="image",
                shape=(1, 3, IMAGE_SIZE, IMAGE_SIZE),
                scale=1.0 / 255.0,
                bias=[0.0, 0.0, 0.0],
                color_layout=ct.colorlayout.RGB,
            )
        ],
        outputs=[ct.TensorType(name="embedding")],
    )
    vision_path = out_dir / "clip-vit-b32-image.mlpackage"
    if vision_path.exists():
        shutil.rmtree(vision_path)
    vision_mlmodel.save(str(vision_path))

    print("Converting text encoder to Core ML mlprogram (macOS 14+, FP16)...")
    try:
        text_mlmodel = convert_text_wrapper(text_wrapper, "encode_text")
    except Exception as primary_exc:
        print(
            f"[WARN] Primary encode_text wrapper failed ({type(primary_exc).__name__}: {primary_exc}); "
            "retrying with ManualTextEncoderWrapper (NLD + torch.gather EOT pooling)...",
            file=sys.stderr,
        )
        fallback_text_wrapper = ManualTextEncoderWrapper(model).eval()
        text_mlmodel = convert_text_wrapper(fallback_text_wrapper, "manual-fallback")
    text_path = out_dir / "clip-vit-b32-text.mlpackage"
    if text_path.exists():
        shutil.rmtree(text_path)
    text_mlmodel.save(str(text_path))

    artifacts: list[tuple[str, Path]] = [
        ("clip-vit-b32-image.mlpackage", vision_path),
        ("clip-vit-b32-text.mlpackage", text_path),
    ]

    if args.palettize == "8":
        print("Applying 8-bit k-means weight palettization (ct.optimize.coreml.palettize_weights)...")
        pal_config = ct.optimize.coreml.OptimizationConfig(
            global_config=ct.optimize.coreml.OpPalettizerConfig(
                mode="kmeans",
                nbits=8,
            )
        )

        vision_pal = ct.optimize.coreml.palettize_weights(vision_mlmodel, config=pal_config)
        vision_pal_path = out_dir / "clip-vit-b32-image-palettized.mlpackage"
        if vision_pal_path.exists():
            shutil.rmtree(vision_pal_path)
        vision_pal.save(str(vision_pal_path))
        artifacts.append(("clip-vit-b32-image-palettized.mlpackage", vision_pal_path))

        text_pal = ct.optimize.coreml.palettize_weights(text_mlmodel, config=pal_config)
        text_pal_path = out_dir / "clip-vit-b32-text-palettized.mlpackage"
        if text_pal_path.exists():
            shutil.rmtree(text_pal_path)
        text_pal.save(str(text_pal_path))
        artifacts.append(("clip-vit-b32-text-palettized.mlpackage", text_pal_path))

    tokenizer_artifacts = export_tokenizer_assets(out_dir, weights_path, open_clip)
    for label, path, source_note in tokenizer_artifacts:
        print(f"Tokenizer asset {label}: {source_note}")
        artifacts.append((label, path))

    resolved_weights = weights_path or locate_cached_pretrained_weights(open_clip)
    weights_sha256 = sha256_file(resolved_weights) if resolved_weights is not None else "unavailable"

    print("\n=== OpenCLIP Core ML Conversion Summary (EVALUATION ONLY) ===")
    print(f"Python:        {platform.python_version()} ({platform.platform()})")
    print(f"torch:         {torch.__version__}")
    print(f"coremltools:   {ct.__version__}")
    print(f"open_clip:     {getattr(open_clip, '__version__', 'unknown')}")
    print(f"Model:         {MODEL_ARCH} ({pretrained_arg})")
    print(f"Seed:          {args.seed}")
    print(f"Weights file:  {resolved_weights if resolved_weights else 'cache path not resolved'}")
    print(f"Weights SHA256:{' '}{weights_sha256}")
    print("Artifacts:")
    for label, path in artifacts:
        size = artifact_size_bytes(path)
        print(f"  - {label:42s} {format_bytes(size)}")
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    return build_wrappers_and_convert(args)


if __name__ == "__main__":
    raise SystemExit(main())
