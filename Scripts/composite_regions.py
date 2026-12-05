#!/usr/bin/env python3
"""Visual verification harness for Single-Recording Composite region detection (Plan 81).

Runs `lutty-cli composite regions detect RECORDING --samples N` on a single recording
or every supported recording inside a directory, extracts one midpoint frame per
detected stretch via `ffmpeg`, draws color-coded labeled bounding boxes:

  * screen             -> blue  (#2E7DFF)
  * camera (presenter) -> gold  (#FFB800)
  * camera             -> green (#28C864)
  * content            -> cyan  (#00C8D4)
  * ignore             -> red   (#E53935)

Writes one annotated PNG per stretch plus a `summary.json` report into `--out`.
Uses `ffmpeg` `drawbox` (plus Pillow or `drawtext` for text labels when available,
falling back cleanly to pure stdlib + `ffmpeg drawbox` with zero third-party deps).
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

MEDIA_EXTENSIONS = {
    ".mp4",
    ".mov",
    ".m4v",
    ".mkv",
    ".webm",
    ".avi",
    ".png",
    ".jpg",
    ".jpeg",
    ".heic",
}

ROLE_COLORS = {
    "screen": ("#2E7DFF", (46, 125, 255)),
    "camera_presenter": ("#FFB800", (255, 184, 0)),
    "camera": ("#28C864", (40, 200, 100)),
    "content": ("#00C8D4", (0, 200, 212)),
    "ignore": ("#E53935", (229, 57, 53)),
}


def discover_cli(explicit: Path | None) -> Path:
    if explicit is not None:
        return explicit.expanduser().resolve()
    repo_root = Path(__file__).resolve().parent.parent
    for candidate in (
        repo_root / ".build" / "debug" / "lutty-cli",
        repo_root / ".build" / "release" / "lutty-cli",
    ):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate
    in_path = shutil.which("lutty-cli")
    if in_path:
        return Path(in_path)
    raise FileNotFoundError(
        "Could not locate lutty-cli. Pass --cli PATH or build with `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh cli`."
    )


def collect_recordings(target: Path) -> list[Path]:
    resolved = target.expanduser().resolve()
    if resolved.is_file():
        return [resolved]
    if not resolved.is_dir():
        raise FileNotFoundError(f"Input path not found: {resolved}")
    files = [
        p
        for p in sorted(resolved.rglob("*"))
        if p.is_file() and p.suffix.lower() in MEDIA_EXTENSIONS and not p.name.startswith(".")
    ]
    return files


def sanitize_slug(text: str) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "_", text).strip("_")
    return slug or "item"


def region_color(region: dict[str, Any]) -> tuple[str, tuple[int, int, int]]:
    role = str(region.get("role", "content")).lower()
    if role == "camera" and bool(region.get("isPresenter")):
        return ROLE_COLORS["camera_presenter"]
    return ROLE_COLORS.get(role, ROLE_COLORS["content"])


def sanitize_caption(text: str) -> str:
    cleaned = " ".join(text.splitlines())
    cleaned = re.sub(r"[\x00-\x1f\x7f]+", " ", cleaned)
    return re.sub(r"\s+", " ", cleaned).strip()


def region_caption(region: dict[str, Any]) -> str:
    role = str(region.get("role", "region"))
    label = sanitize_caption(str(region.get("label") or role.capitalize()))
    if role == "camera" and bool(region.get("isPresenter")):
        label = f"{label} [Presenter]"
    px = region.get("pixelSize") or {}
    w = int(px.get("width") or 0)
    h = int(px.get("height") or 0)
    conf = region.get("confidence")
    parts = [label]
    if w > 0 and h > 0:
        parts.append(f"{w}x{h}")
    if isinstance(conf, (int, float)):
        parts.append(f"{int(round(conf * 100))}%")
    return sanitize_caption(" ".join(parts))


def ffmpeg_has_drawtext(ffmpeg_bin: str) -> bool:
    try:
        proc = subprocess.run(
            [ffmpeg_bin, "-hide_banner", "-filters"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        return " drawtext " in proc.stdout
    except (OSError, subprocess.SubprocessError):
        return False


def escape_drawtext(text: str) -> str:
    sanitized = sanitize_caption(text)
    return (
        sanitized.replace("\\", r"\\")
        .replace(":", r"\:")
        .replace("'", r"'\''")
        .replace("%", r"\%")
    )


def escape_drawtext_path(path: Path) -> str:
    return (
        str(path)
        .replace("\\", r"\\")
        .replace(":", r"\:")
        .replace("'", r"'\''")
    )


def run_detect(cli_path: Path, recording: Path, samples: int) -> dict[str, Any]:
    cmd = [
        str(cli_path),
        "composite",
        "regions",
        "detect",
        str(recording),
        "--samples",
        str(samples),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=300, check=False)
    try:
        envelope = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(
            f"lutty-cli returned non-JSON output (exit {proc.returncode}): {proc.stdout or proc.stderr}"
        ) from exc
    if proc.returncode != 0 or not envelope.get("ok"):
        err = envelope.get("error") or {}
        raise RuntimeError(f"detect failed for {recording.name}: {err.get('code', 'ERROR')} {err.get('message', '')}")
    return envelope["result"]


def overlay_labels_with_pillow(
    png_path: Path,
    regions: list[dict[str, Any]],
    header_text: str,
) -> bool:
    try:
        from PIL import Image, ImageDraw  # type: ignore
    except ImportError:
        return False

    with Image.open(png_path) as raw_img:
        img = raw_img.convert("RGBA")
        draw = ImageDraw.Draw(img, "RGBA")
        width, height = img.size

        # Top header bar showing stretch range & region count
        safe_header = sanitize_caption(header_text)
        header_x1 = max(9, min(width - 8, 8 + max(160, len(safe_header) * 7 + 16)))
        header_box = (8, 8, header_x1, min(height - 1, 30))
        draw.rectangle(header_box, fill=(16, 20, 28, 200))
        draw.text((14, 13), safe_header, fill=(245, 248, 255, 255))

        for region in regions:
            rect = region.get("rect") or {}
            x = max(0, min(width - 1, int(round(float(rect.get("x", 0.0)) * width))))
            y = max(0, min(height - 1, int(round(float(rect.get("y", 0.0)) * height))))
            w = max(1, int(round(float(rect.get("width", 0.0)) * width)))
            h = max(1, int(round(float(rect.get("height", 0.0)) * height)))
            _, rgb = region_color(region)
            caption = region_caption(region)

            # Crisp double-outline box reinforcement
            draw.rectangle((x, y, max(x, min(width - 1, x + w)), max(y, min(height - 1, y + h))), outline=rgb + (255,), width=3)

            tag_w = max(1, min(width - 4, max(48, len(caption) * 6 + 12)))
            tag_h = min(18, max(1, height - 2))
            tag_y = y + 2 if (y + tag_h + 2) < height else max(0, y - tag_h - 2)
            tag_x = max(0, min(width - tag_w, x + 2))
            draw.rectangle(
                (tag_x, tag_y, max(tag_x, min(width - 1, tag_x + tag_w)), max(tag_y, min(height - 1, tag_y + tag_h))),
                fill=rgb + (215,),
            )
            text_color = (16, 18, 22, 255) if rgb == ROLE_COLORS["camera_presenter"][1] else (255, 255, 255, 255)
            draw.text((tag_x + 5, tag_y + 3), caption, fill=text_color)

        img.convert("RGB").save(png_path, format="PNG")
    return True


def render_annotated_stretch(
    ffmpeg_bin: str,
    recording: Path,
    midpoint_seconds: float,
    frame_width: int,
    frame_height: int,
    stretch: dict[str, Any],
    out_png: Path,
    use_drawtext: bool,
) -> None:
    regions = stretch.get("regions") or []
    filters: list[str] = []

    with tempfile.TemporaryDirectory(prefix="lutty-regions-labels-") as label_tmp:
        label_dir = Path(label_tmp)
        if frame_width > 0 and frame_height > 0:
            for idx, region in enumerate(regions):
                rect = region.get("rect") or {}
                x = max(0, int(round(float(rect.get("x", 0.0)) * frame_width)))
                y = max(0, int(round(float(rect.get("y", 0.0)) * frame_height)))
                w = max(2, int(round(float(rect.get("width", 0.0)) * frame_width)))
                h = max(2, int(round(float(rect.get("height", 0.0)) * frame_height)))
                hex_color, _ = region_color(region)
                ff_color = "0x" + hex_color.lstrip("#")
                filters.append(f"drawbox=x={x}:y={y}:w={w}:h={h}:color={ff_color}@0.95:t=3")
                if use_drawtext:
                    caption_text = region_caption(region)
                    text_file = label_dir / f"label_{idx}.txt"
                    text_file.write_text(caption_text, encoding="utf-8")
                    escaped_file = escape_drawtext_path(text_file)
                    tx = min(max(2, x + 4), max(2, frame_width - 20))
                    ty = min(max(2, y + 4), max(2, frame_height - 20))
                    filters.append(
                        f"drawtext=textfile='{escaped_file}':expansion=none:x={tx}:y={ty}:fontsize=14:"
                        f"fontcolor=white:box=1:boxcolor={ff_color}@0.80:boxborderw=4"
                    )

        cmd = [ffmpeg_bin, "-loglevel", "error", "-y"]
        if recording.suffix.lower() not in {".png", ".jpg", ".jpeg", ".heic"}:
            cmd += ["-ss", f"{max(0.0, midpoint_seconds):.3f}"]
        cmd += ["-i", str(recording), "-frames:v", "1"]
        if filters:
            cmd += ["-vf", ",".join(filters)]
        cmd.append(str(out_png))

        subprocess.run(cmd, check=True, timeout=60)

    header = (
        f"{recording.name} | {stretch.get('id', 'stretch')} "
        f"[{float(stretch.get('startSeconds', 0.0)):.2f}s - {float(stretch.get('endSeconds', 0.0)):.2f}s] "
        f"({len(regions)} regions)"
    )
    if not use_drawtext:
        overlay_labels_with_pillow(out_png, regions, header)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run `lutty-cli composite regions detect` on a recording or folder and write annotated stretch PNGs plus summary.json."
    )
    parser.add_argument(
        "input",
        type=Path,
        help="Path to a single recording file or a directory containing recordings.",
    )
    parser.add_argument(
        "--cli",
        type=Path,
        default=None,
        help="Path to lutty-cli executable (defaults to .build/debug/lutty-cli or PATH).",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("composite-regions-out"),
        help="Output directory for annotated stretch PNGs and summary.json (default: ./composite-regions-out).",
    )
    parser.add_argument(
        "--samples",
        type=int,
        default=8,
        help="Number of frames sampled per recording (1..120, default: 8).",
    )
    args = parser.parse_args(argv)
    if not (1 <= args.samples <= 120):
        parser.error("--samples must be between 1 and 120.")
    return args


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv if argv is not None else sys.argv[1:])

    ffmpeg_bin = shutil.which("ffmpeg")
    if not ffmpeg_bin:
        print("Error: ffmpeg is required to extract and annotate stretch frames.", file=sys.stderr)
        return 1

    try:
        cli_path = discover_cli(args.cli)
        recordings = collect_recordings(args.input)
    except FileNotFoundError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    if not recordings:
        print(f"Error: No supported recordings found under {args.input}", file=sys.stderr)
        return 1

    out_dir = args.out.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    # Prefer Pillow labels when available; otherwise use ffmpeg drawtext if built in;
    # if neither is available, ffmpeg drawbox still renders crisp color-coded bounding boxes.
    has_pillow = False
    try:
        import PIL.Image  # type: ignore  # noqa: F401
        has_pillow = True
    except ImportError:
        has_pillow = False
    use_drawtext = (not has_pillow) and ffmpeg_has_drawtext(ffmpeg_bin)

    input_root = args.input.expanduser().resolve()
    summary_items: list[dict[str, Any]] = []
    errors: list[dict[str, str]] = []

    for recording in recordings:
        rel_name = (
            str(recording.relative_to(input_root))
            if input_root.is_dir()
            else recording.name
        )
        prefix = sanitize_slug(Path(rel_name).with_suffix("").as_posix())
        try:
            detection = run_detect(cli_path, recording, args.samples)
            nat = detection.get("naturalSize") or {}
            frame_w = int(nat.get("width") or detection.get("frameWidth") or 0)
            frame_h = int(nat.get("height") or detection.get("frameHeight") or 0)
            duration = float(detection.get("durationSeconds") or 0.0)
            stretches = detection.get("stretches") or []

            annotated_files: list[dict[str, Any]] = []
            for idx, stretch in enumerate(stretches):
                stretch_id = str(stretch.get("id") or f"stretch-{idx + 1}")
                start_s = float(stretch.get("startSeconds") or 0.0)
                end_s = float(stretch.get("endSeconds") or duration or start_s)
                mid_s = 0.5 * (start_s + end_s)
                if duration > 0.05:
                    mid_s = min(max(0.0, mid_s), max(0.0, duration - 0.05))
                png_name = f"{prefix}__{sanitize_slug(stretch_id)}.png"
                png_path = out_dir / png_name
                render_annotated_stretch(
                    ffmpeg_bin=ffmpeg_bin,
                    recording=recording,
                    midpoint_seconds=mid_s,
                    frame_width=frame_w,
                    frame_height=frame_h,
                    stretch=stretch,
                    out_png=png_path,
                    use_drawtext=use_drawtext,
                )
                annotated_files.append(
                    {
                        "stretchID": stretch_id,
                        "startSeconds": start_s,
                        "endSeconds": end_s,
                        "midpointSeconds": mid_s,
                        "regionCount": len(stretch.get("regions") or []),
                        "image": str(png_path),
                    }
                )

            summary_items.append(
                {
                    "recording": str(recording),
                    "relativePath": rel_name,
                    "detection": detection,
                    "annotatedStretches": annotated_files,
                }
            )
            print(f"OK {rel_name}: {len(stretches)} stretch(es) -> {len(annotated_files)} PNG(s)")
        except Exception as exc:  # noqa: BLE001
            errors.append({"recording": str(recording), "error": str(exc)})
            print(f"FAIL {rel_name}: {exc}", file=sys.stderr)

    summary = {
        "generatedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
        "cli": str(cli_path),
        "samples": args.samples,
        "outputDirectory": str(out_dir),
        "recordings": summary_items,
        "errors": errors,
    }
    summary_path = out_dir / "summary.json"
    summary_path.write_text(json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"Wrote {summary_path}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
