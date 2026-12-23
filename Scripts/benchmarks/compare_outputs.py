#!/usr/bin/env python3
"""Checks that two lutty-cli builds write the same decoded frames and audio samples.

  compare_outputs.py --before PATH --after PATH [--only REGEX]

Each workload runs twice with the old build and once with the new one. "same" is a bit-exact match, and "rounding"
means that only audio samples differ, by at most one 24-bit step. Where the old
build doesn't repeat itself, the largest difference is reported next to the old build's own.
Apple's voice isolation gives one of two slightly different results for the same sound, so a
workload that uses it only has to match in level.
"""
from __future__ import annotations

import argparse
import array
import json
import math
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import perf_corpus
from benchmark_perf_suite import ROOT, Box, retouch

CASES = []
ROUNDING = "audio within one 24-bit step"
SAME_LEVEL = "audio at the same level"
ONLY_LEVEL_REPEATS = {"video.audio-voice"}
PRORES = '{"codec":"prores-422-hq","container":"mov"%s}'
GRADE = ("picture", "set", '{"exposure":0.3,"contrast":0.2,"definition":0.3}')


def case(name):
    def add(fn):
        CASES.append((name, fn))
        return fn
    return add


def export(b: Box, source: Path, *edits, preset="custom-video", settings=PRORES % ""):
    b.workspace(source, select=source)
    for edit in edits:
        edit(b) if callable(edit) else b.w(*edit)
    d = b.dir / "exports"
    b.w("export", "run", d, "--preset", preset, *(["--settings", settings] if settings else []))
    return sorted(p for p in d.rglob("*") if p.is_file())


def style(b: Box):
    """A style with glow and grain, whose noise and blur depend on the frame and its size."""
    layer = b.w("style", "layers", "add", "warm")
    b.w("style", "layers", "set", (layer.get("result") or layer)["layer"]["id"], '{"texture":{"glow":0.3,"grain":0.5}}')


def clip(name):
    return perf_corpus_dir / "video" / name


def cut(b: Box):
    b.w("timeline", "split", "3")
    second = b.w("timeline", "split", "8")
    b.w("timeline", "delete", second["result"]["segments"][1]["id"])
    b.w("timeline", "transition", "set", "0", "--kind", "dissolve", "--duration", "1")


SHORT = "clip-1080p-12s.mp4"
case("video.plain-1080p")(lambda b: export(b, clip(SHORT)))
case("video.graded-1080p")(lambda b: export(b, clip(SHORT), GRADE, style, ("text", "add", "--content", "Same", "--start", "0", "--end", "9")))
case("video.graded-4k10")(lambda b: export(b, clip("clip-4k10-10s.mp4"), GRADE, style))
case("video.h264-1080p")(lambda b: export(b, clip(SHORT), GRADE, preset="youtube-1080p", settings=None))
case("video.retouched")(lambda b: export(b, clip(SHORT), lambda b: retouch(b, 6)))
case("video.transition")(lambda b: export(b, clip(SHORT), cut))
case("video.noise-and-blur")(lambda b: export(b, extra("Lavender-Rec709.mp4"), ("picture", "set", '{"temporalNoiseReduction":true,"motionBlur":0.5}')))
case("video.optical-flow-slow")(lambda b: export(b, extra("Pacific-Arena-Cove-Stereo.mp4"), ("timeline", "speed", "0", "0.5", "--method", "optical-flow")))
case("video.log-10bit")(lambda b: export(b, extra("Lavender-SLog3-Cine-Derived.mp4"), GRADE))
case("video.hlg")(lambda b: export(b, hlg(), GRADE))
case("video.audio-cleanup")(lambda b: export(b, extra("Pacific-Arena-Cove-Stereo.mp4"), ("audio", "set", '{"normalizeLoudness":true,"noiseReduction":0.6,"bassDB":3}')))
case("video.audio-voice")(lambda b: export(b, extra("Pacific-Arena-Cove-Stereo.mp4"), ("audio", "set", '{"normalizeLoudness":true,"voiceMode":"isolate"}')))
for kind in ("jpg", "heic", "tiff16", "png16"):
    @case(f"still.open-{kind}")
    def _(b, kind=kind):
        out = b.dir / "o.png"
        b.run("frame", still(kind), out, "--lut", ROOT / "Samples/Looks/Warm.cube")
        return [out]

    @case(f"still.export-{kind}")
    def _(b, kind=kind):
        return export(b, still(kind), GRADE, preset="web-2048", settings=None)


@case("still.retouched-export")
def _(b):
    return export(b, still("jpg"), lambda b: retouch(b, 8), GRADE, preset="web-2048", settings=None)


@case("still.carousel")
def _(b):
    source = still("jpg")
    b.workspace(source, select=source)
    b.w(*GRADE)
    d = b.dir / "slides"
    b.w("export", "split", d, "--slides", "5")
    return sorted(p for p in d.rglob("*") if p.is_file())


@case("still.raw-export")
def _(b):
    return export(b, extra("Sony-RX100V-Flower.ARW"), GRADE, preset="web-2048", settings=None)


def extra(name):
    return ROOT / "Samples/Extra" / name


def made(name, *command):
    path = scratch / name
    if not path.exists():
        subprocess.run([str(c) for c in command] + [str(path)], check=True, capture_output=True)
    return path


def still(kind):
    source = perf_corpus_dir / "photos/DSC_0003.jpg"
    if kind == "jpg":
        return source
    if kind == "heic":
        return made("still.heic", "sips", "-s", "format", "heic", source, "--out")
    extension, fmt = ("tiff", "rgb48le") if kind == "tiff16" else ("png", "rgb48be")
    return made(f"still16.{extension}", "ffmpeg", "-v", "error", "-i", source, "-vf", "gblur=2", "-pix_fmt", fmt)


def hlg():
    return made("hlg.mp4", "ffmpeg", "-v", "error", "-i", clip(SHORT), "-t", "5", "-vf",
                "format=yuv420p10le",
                "-c:v", "libx265", "-x265-params",
                "log-level=none:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc", "-tag:v", "hvc1")


def decoded(path: Path) -> dict[str, list[str]]:
    """One hash per decoded frame and one for all audio samples."""
    result = {}
    if path.suffix.lower() in (".mp4", ".mov", ".m4v"):
        audio = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-map", "0:a?", "-c:a", "pcm_f32le", "-f", "md5", "-"],
                               capture_output=True).stdout
        result["audio"] = [audio.decode().strip()]
    # Native pixel format, so that no conversion can hide or add a difference.
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-map", "0:v:0", "-fps_mode", "passthrough", "-f", "framemd5", "-"],
                         capture_output=True, check=True).stdout.decode()
    rows = [line.split(",") for line in out.splitlines() if not line.startswith("#")]
    result["frames"] = [row[5].strip() for row in rows]
    result["times"] = [row[2].strip() for row in rows]
    return result


def samples(path: Path) -> array.array:
    data = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-map", "0:a", "-f", "f32le", "-"], capture_output=True).stdout
    return array.array("f", data)


def level(sound: array.array) -> float:
    return 10 * math.log10(sum(v * v for v in sound) / max(len(sound), 1) + 1e-12)


def audio_note(a: Path, b: Path, only_level: bool) -> str:
    x, y = samples(a), samples(b)
    if len(x) != len(y):
        return f"{len(x)} and {len(y)} samples"
    peak = max((abs(p - q) for p, q in zip(x, y)), default=0)
    if peak > 2 ** -23 and only_level and abs(level(x) - level(y)) <= 0.1:
        return SAME_LEVEL
    return ROUNDING if peak <= 2 ** -23 else f"largest difference {peak:.2g}"


def worst(a: Path, b: Path) -> str:
    out = subprocess.run(["ffmpeg", "-v", "info", "-i", a, "-i", b, "-lavfi", "[0:v:0][1:v:0]psnr", "-f", "null", "-"],
                         capture_output=True).stderr.decode()
    found = re.search(r"average:(\S+) min:(\S+)", out)
    return f"PSNR avg {found[1]} min {found[2]}" if found else "not comparable"


def differences(a: list[Path], b: list[Path], only_level: bool) -> list[str]:
    if [p.name for p in a] != [p.name for p in b]:
        return [f"files {[p.name for p in a]} and {[p.name for p in b]}"]
    found = []
    for x, y in zip(a, b):
        if x.suffix.lower() in (".txt", ".json"):
            continue
        left, right = decoded(x), decoded(y)
        for key in left:
            if left[key] != right[key]:
                bad = [i for i, (p, q) in enumerate(zip(left[key], right[key])) if p != q]
                if key == "audio":
                    found.append(audio_note(x, y, only_level))
                    continue
                note = f", {worst(x, y)}" if key == "frames" else ""
                found.append(f"{x.name}: {len(bad)} of {len(left[key])}/{len(right[key])} {key} differ, first {bad[:3]}{note}")
    return found


def main() -> int:
    global perf_corpus_dir, scratch
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--before", required=True)
    parser.add_argument("--after", required=True)
    parser.add_argument("--corpus", type=Path, default=ROOT / ".build/perf-corpus")
    parser.add_argument("--only", default="")
    options = parser.parse_args()
    perf_corpus_dir = options.corpus.resolve()
    failed = 0
    with tempfile.TemporaryDirectory(prefix="lutty-same-") as folder:
        scratch = Path(folder)
        for name, fn in CASES:
            if not re.search(options.only, name):
                continue
            boxes = [Box(cli, perf_corpus_dir) for cli in (options.before, options.before, options.after)]
            try:
                old, again, new = (fn(b) for b in boxes)
                only_level = name in ONLY_LEVEL_REPEATS
                changed, noise = differences(old, new, only_level), differences(old, again, only_level)
                if not changed:
                    print(f"same     {name} ({len(old)} file(s))", flush=True)
                elif changed == [ROUNDING]:
                    print(f"rounding {name}: {ROUNDING}", flush=True)
                elif changed == [SAME_LEVEL]:
                    print(f"level    {name}: {SAME_LEVEL}", flush=True)
                elif noise:
                    print(f"unstable {name}: new {changed}; old build against itself {noise}", flush=True)
                else:
                    failed += 1
                    print(f"DIFFERS  {name}: {changed}", flush=True)
            except Exception as error:
                failed += 1
                print(f"ERROR    {name}: {str(error)[:500]}", flush=True)
            finally:
                for b in boxes:
                    b.close()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
