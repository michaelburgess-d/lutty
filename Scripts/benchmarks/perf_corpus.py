#!/usr/bin/env python3
"""Build the media corpus used by benchmark_perf_suite.py from the bundled CC samples (needs FFmpeg)."""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SAMPLES = ROOT / "Samples"
CORPUS = ROOT / ".build" / "perf-corpus"
VERSION = "3"


def ff(*args: str) -> None:
    subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-y", *args], check=True)


def build(force: bool = False) -> Path:
    stamp = CORPUS / "version"
    if not force and stamp.exists() and stamp.read_text() == VERSION:
        return CORPUS
    for name in ("library", "photos", "video", "clips", "styles", "tiny"):
        (CORPUS / name).mkdir(parents=True, exist_ok=True)
    lavender = str(SAMPLES / "Extra/Lavender-Rec709.mp4")
    slog = str(SAMPLES / "Extra/Lavender-SLog3-Cine-Derived.mp4")
    ocean = str(SAMPLES / "Extra/Pacific-Arena-Cove-Stereo.mp4")
    # 1,000 distinct small photos: catalogue scale (open, list, filter, tray).
    ff("-stream_loop", "4", "-i", lavender, "-vf", "hue=h=n*0.7,scale=1200:-2", "-frames:v", "1000", "-q:v", "4",
       str(CORPUS / "library/IMG_%04d.jpg"))
    # 24 photos at 24 megapixels: decode, render and encode cost.
    ff("-i", lavender, "-vf", "fps=3,scale=6000:4000:flags=lanczos,noise=alls=6:allf=t", "-frames:v", "24", "-q:v", "3",
       str(CORPUS / "photos/DSC_%04d.jpg"))
    # Sixty seconds of 1080p with stereo sound and four scene changes.
    ff("-stream_loop", "8", "-i", lavender, "-stream_loop", "6", "-i", ocean, "-t", "60", "-map", "0:v", "-map", "1:a",
       "-vf", "scale=1920:1080:flags=lanczos,hue=h='90*floor(t/12)',format=yuv420p", "-r", "30",
       "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-g", "60", "-c:a", "aac", "-b:a", "192k",
       "-movflags", "+faststart", str(CORPUS / "video/clip-1080p-60s.mp4"))
    ff("-i", str(CORPUS / "video/clip-1080p-60s.mp4"), "-t", "12", "-c", "copy", str(CORPUS / "video/clip-1080p-12s.mp4"))
    ff("-stream_loop", "1", "-i", slog, "-t", "10", "-an", "-vf", "scale=3840:2160:flags=lanczos,format=yuv420p10le",
       "-r", "30", "-c:v", "libx265", "-preset", "superfast", "-crf", "20", "-x265-params", "log-level=error",
       "-tag:v", "hvc1", str(CORPUS / "video/clip-4k10-10s.mp4"))
    # Handheld-style motion for stabilisation and tracking.
    ff("-i", lavender, "-an", "-vf",
       "scale=2112:1188,crop=1920:1080:x='96+60*sin(n/5)+20*sin(n/1.7)':y='54+36*cos(n/6)+12*cos(n/2.1)',format=yuv420p",
       "-r", "30", "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", str(CORPUS / "video/clip-shaky-8s.mp4"))
    raw = CORPUS / "photos/Sony-RX100V-Flower.ARW"
    if not raw.exists():
        raw.write_bytes((SAMPLES / "Extra/Sony-RX100V-Flower.ARW").read_bytes())
    # 200 tiny clips with a camera-tag-sized read each, 40 distinct 33-point LUTs, and 300 tiny photos for queue scale.
    seed = CORPUS / "clips/CLIP_0001.mp4"
    ff("-i", lavender, "-t", "1", "-an", "-vf", "scale=64:36", "-c:v", "libx264", "-preset", "veryfast", str(seed))
    for i in range(2, 201):
        (CORPUS / f"clips/CLIP_{i:04d}.mp4").write_bytes(seed.read_bytes())
    for i in range(40):
        rows = [f'TITLE "Bench {i:02d}"', "LUT_3D_SIZE 33"]
        gamma = 0.8 + i * 0.01
        for b in range(33):
            for g in range(33):
                for r in range(33):
                    rows.append(" ".join(f"{(v / 32) ** gamma:.6f}" for v in (r, g, b)))
        (CORPUS / f"styles/Bench-{i:02d}.cube").write_text("\n".join(rows) + "\n")
    ff("-stream_loop", "4", "-i", lavender, "-vf", "scale=160:-2", "-frames:v", "300", "-q:v", "5", str(CORPUS / "tiny/T_%04d.jpg"))
    stamp.write_text(VERSION)
    return CORPUS


if __name__ == "__main__":
    print(build(force="--force" in sys.argv))
