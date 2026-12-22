#!/usr/bin/env python3
"""End-to-end performance suite for lutty-cli: timings, CPU, peak memory and an output fingerprint per workload.

  benchmark_perf_suite.py run --cli PATH --out result.json [--only REGEX] [--runs N]
  benchmark_perf_suite.py ab --before PATH --after PATH --out DIR [--only REGEX] [--runs N]
  benchmark_perf_suite.py compare baseline.json candidate.json [--targets perf-targets.json]

Every process runs in its own empty home, cache and settings folder, so numbers are "cold app cache" unless the
workload says `warm`. The OS file cache is warm: each source is read once before timing. `compare` fails when a
fingerprint differs, so a change that is fast because it does something else is reported as a mismatch.

Use `ab` on a machine that is doing other work: it alternates the two binaries run by run, so both see the same load.
"""
from __future__ import annotations

import argparse
import array
import hashlib
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Callable

sys.path.insert(0, str(Path(__file__).resolve().parent))
import perf_corpus

ROOT = perf_corpus.ROOT
WORKLOADS: list[tuple[str, int, Callable]] = []


def workload(name: str, runs: int):
    def add(fn):
        WORKLOADS.append((name, runs, fn))
        return fn
    return add


class Box:
    """One isolated home plus the measured process launcher."""

    def __init__(self, cli: str, corpus: Path):
        self.cli, self.corpus = cli, corpus
        self.dir = Path(tempfile.mkdtemp(prefix="lutty-perf-"))
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("LUTTY_")}
        self.env |= {
            "CFFIXED_USER_HOME": str(self.dir / "home"), "LUTTY_SETTINGS_DIR": str(self.dir / "settings"),
            "LUTTY_CACHE_DIR": str(self.dir / "cache"), "LUTTY_ANALYSIS_CACHE_DIR": str(self.dir / "analysis"),
            "LUTTY_LUT_CACHE": str(self.dir / "lut"), "LUTTY_OFFLINE": "1", "LUTTY_HEADLESS": "1",
        }
        (self.dir / "home").mkdir()
        self.ws = str(self.dir / "ws.json")
        self.wall = self.cpu = 0.0
        self.rss = 0

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def run(self, *args, timed=True, ok=True) -> dict:
        out = self.dir / "stdout"
        with open(out, "wb") as f:
            t = time.perf_counter()
            p = subprocess.Popen([self.cli, *map(str, args)], stdout=f, stderr=subprocess.PIPE, env=self.env)
            err = p.stderr.read()
            _, status, usage = os.wait4(p.pid, 0)
            elapsed = time.perf_counter() - t
        p.returncode = os.waitstatus_to_exitcode(status)
        text = out.read_bytes()
        if ok and p.returncode != 0:
            raise RuntimeError(f"{args} exit {p.returncode}: {text[-600:]!r} {err[-300:]!r}")
        if timed:
            self.wall += elapsed
            self.cpu += usage.ru_utime + usage.ru_stime
            self.rss = max(self.rss, usage.ru_maxrss)
        self.text = text
        try:
            return json.loads(text)
        except ValueError:
            return {}

    def w(self, *args, **kw) -> dict:
        return self.run("--json", "--workspace", self.ws, *args, **kw)

    def scrub(self, data: bytes) -> bytes:
        """Remove run-specific paths, ids and dates before fingerprinting JSON."""
        s = data.decode("utf-8", "replace").replace("/private" + str(self.dir), "BOX").replace(str(self.dir), "BOX")
        s = re.sub(r"[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}", "UUID", s)
        s = re.sub(r"\d{4}-\d\d-\d\dT[\d:.]+Z?", "DATE", s)
        return re.sub(r'"(?:[A-Za-z]*(?:[sS]econds|MS|[eE]lapsed|[dD]uration|[bB]ytes|[mM]odified|[uU]pdated|[cC]reated)[A-Za-z]*)":[-\d.eE]+',
                      '"N":0', s).encode()

    def workspace(self, *media, select=None):
        self.w("workspace", "init", timed=False)
        self.w("media", "open" if len(media) == 1 and Path(media[0]).is_dir() else "add", *media, timed=False)
        if select:
            self.w("media", "select", select, timed=False)


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()[:16]


def pixels(path: Path) -> str:
    """Hash decoded pixels, ignoring container metadata such as dates."""
    r = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v", "-f", "rawvideo", "-pix_fmt", "rgb48le", "-"],
                       capture_output=True, check=True)
    return sha(r.stdout)


def video_print(path: Path) -> dict:
    """Hardware encoders are not promised to be bit-stable, so keep a tiny decoded proxy for PSNR-style comparison."""
    probe = json.loads(subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-show_entries",
                                       "stream=codec_name,width,height,nb_read_frames,r_frame_rate,pix_fmt", "-of", "json",
                                       str(path)], capture_output=True, check=True).stdout)["streams"]
    proxy = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v:0", "-vf", "select=not(mod(n\\,30)),scale=32:18:flags=area",
                            "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], capture_output=True, check=True).stdout
    audio = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0?", "-f", "s16le", "-ac", "1", "-ar", "400", "-"],
                           capture_output=True).stdout
    return {"streams": probe, "proxy": proxy.hex(), "audio": audio.hex()}


# ---- process and contract ------------------------------------------------------------------------------------------

@workload("cli.startup.help", 15)
def _(b: Box):
    b.run("help"); return sha(b.text)

@workload("cli.startup.usage-error", 15)
def _(b: Box):
    b.run("nonsense", ok=False); return sha(b.text)

@workload("cli.capabilities", 10)
def _(b: Box):
    b.run("capabilities"); return sha(b.text)

@workload("cli.settings.list", 10)
def _(b: Box):
    b.run("--json", "settings", "list"); return sha(b.scrub(b.text))

# ---- library and project -------------------------------------------------------------------------------------------

@workload("library.open-1000", 4)
def _(b: Box):
    b.w("workspace", "init", timed=False)
    b.w("media", "open", b.corpus / "library"); return sha(b.scrub(b.text))

@workload("library.list-1000", 6)
def _(b: Box):
    b.workspace(b.corpus / "library")
    b.w("media", "list", "--sort", "captured"); return sha(b.scrub(b.text))

@workload("library.edit-20-commands", 3)
def _(b: Box):
    b.workspace(b.corpus / "library", select=b.corpus / "library/IMG_0001.jpg")
    for i in range(20):
        b.w("picture", "set", json.dumps({"exposure": round(0.05 * i, 2)}))
    b.w("picture", "show", timed=False); return sha(b.scrub(b.text))

@workload("project.add-1000", 3)
def _(b: Box):
    p = b.dir / "P.luttyproj"
    b.run("project", "init", p, "--kind", "edit", timed=False)
    b.run("--project", p, "project", "media", "add", *sorted((b.corpus / "library").glob("*.jpg")))
    b.run("--project", p, "project", "media", "status", timed=False); return sha(b.scrub(b.text))

@workload("project.info-1000", 5)
def _(b: Box):
    p = b.dir / "P.luttyproj"
    b.run("project", "init", p, "--kind", "edit", timed=False)
    b.run("--project", p, "project", "media", "add", *sorted((b.corpus / "library").glob("*.jpg")), timed=False)
    b.run("--project", p, "project", "info"); return sha(b.scrub(b.text))

@workload("project.list-200-videos", 4)
def _(b: Box):
    p = b.dir / "P.luttyproj"
    b.run("project", "init", p, "--kind", "edit", timed=False)
    b.run("--project", p, "project", "media", "add", *sorted((b.corpus / "clips").glob("*.mp4")), timed=False)
    b.run("--project", p, "media", "list", timed=False)
    b.run("--project", p, "media", "list"); return sha(b.scrub(b.text))

@workload("project.mark-with-40-styles", 4)
def _(b: Box):
    p, photo = b.dir / "P.luttyproj", b.corpus / "library/IMG_0001.jpg"
    b.run("project", "init", p, "--kind", "edit", timed=False)
    b.run("--project", p, "project", "media", "add", photo, timed=False)
    b.run("--project", p, "look", "import", b.corpus / "styles", timed=False)
    b.run("--project", p, "media", "select", photo, timed=False)
    b.run("--project", p, "media", "mark", "pick"); return sha(b.scrub(b.text))

# ---- stills --------------------------------------------------------------------------------------------------------

@workload("still.frame-24mp", 5)
def _(b: Box):
    o = b.dir / "o.png"
    b.run("frame", b.corpus / "photos/DSC_0001.jpg", o, "--lut", ROOT / "Samples/Looks/Warm.cube"); return pixels(o)

@workload("still.frame-raw", 4)
def _(b: Box):
    o = b.dir / "o.png"
    b.run("frame", b.corpus / "photos/Sony-RX100V-Flower.ARW", o); return pixels(o)

@workload("still.preview-render", 5)
def _(b: Box):
    b.workspace(b.corpus / "photos/DSC_0001.jpg", select=b.corpus / "photos/DSC_0001.jpg")
    b.w("picture", "set", '{"exposure":0.4,"contrast":0.2,"definition":0.3}', timed=False)
    o = b.dir / "o.png"
    b.w("view", "render", o, "--width", "1600", "--height", "1067"); return pixels(o)

@workload("still.style-thumbnails", 4)
def _(b: Box):
    b.workspace(b.corpus / "photos/DSC_0001.jpg", select=b.corpus / "photos/DSC_0001.jpg")
    b.w("look", "import", ROOT / "Samples/Looks", timed=False)
    d = b.dir / "thumbs"
    b.w("look", "thumbnails", d, "--long-edge", "320"); return [pixels(p) for p in sorted(d.rglob("*.png"))]

@workload("still.batch-export-24x24mp", 3)
def _(b: Box):
    files = sorted((b.corpus / "photos").glob("DSC_*.jpg"))
    b.workspace(*files)
    b.w("media", "select", *files, timed=False)
    d = b.dir / "exports"
    b.w("export", "run", d, "--scope", "filtered", "--preset", "web-2048")
    return [pixels(p) for p in sorted(d.rglob("*")) if p.suffix.lower() in (".jpg", ".jpeg")]

@workload("still.queue-300-tiny", 2)
def _(b: Box):
    b.workspace(b.corpus / "tiny")
    b.w("media", "select", *sorted((b.corpus / "tiny").glob("*.jpg")), timed=False)
    d = b.dir / "exports"
    b.w("export", "run", d, "--scope", "filtered", "--preset", "web-2048")
    return [pixels(p) for p in sorted(d.rglob("*.jpg"))[::25]]

@workload("still.retouched-render", 4)
def _(b: Box):
    src = b.corpus / "photos/DSC_0002.jpg"
    b.workspace(src, select=src)
    retouch(b, 12)
    o = b.dir / "o.png"
    b.w("view", "render", o, "--width", "1600", "--height", "1067"); return pixels(o)

# ---- video ---------------------------------------------------------------------------------------------------------

def retouch(b: Box, strokes: int):
    for i in range(strokes):
        y = 0.1 + 0.8 * i / strokes
        points = [[round(0.15 + 0.012 * k, 3), round(y + 0.01 * (k % 3), 3)] for k in range(12)]
        b.w("picture", "retouch", "add-stroke", "--tool", "heal", "--points", json.dumps(points),
            "--source-x", "0.65", "--source-y", f"{y:.3f}", "--radius", "0.03", timed=False)


def export_video(b: Box, clip: str, preset: str, *edits):
    src = b.corpus / "video" / clip
    b.workspace(src, select=src)
    for e in edits:
        b.w(*e, timed=False)
    d = b.dir / "exports"
    b.w("export", "run", d, "--preset", preset)
    out = [p for p in d.rglob("*") if p.suffix.lower() in (".mp4", ".mov")]
    assert len(out) == 1, out
    return video_print(out[0])

@workload("video.export-1080p-60s", 3)
def _(b: Box):
    return export_video(b, "clip-1080p-60s.mp4", "youtube-1080p")

@workload("video.export-1080p-12s-edited", 3)
def _(b: Box):
    return export_video(b, "clip-1080p-12s.mp4", "youtube-1080p",
                        ("look", "import", ROOT / "Samples/Looks"), ("look", "select", "Warm", "--strength", "0.8"),
                        ("picture", "set", '{"exposure":0.3,"contrast":0.2,"definition":0.3}'),
                        ("text", "add", "--content", "Performance", "--start", "0", "--end", "12"),
                        ("audio", "set", '{"bassDB":3,"trebleDB":2}'))

@workload("video.export-12s-clean-audio", 3)
def _(b: Box):
    return export_video(b, "clip-1080p-12s.mp4", "youtube-1080p",
                        ("audio", "set", '{"normalizeLoudness":true,"noiseReduction":0.6}'))

@workload("video.export-12s-retouched", 3)
def _(b: Box):
    src = b.corpus / "video/clip-1080p-12s.mp4"
    b.workspace(src, select=src)
    retouch(b, 6)
    d = b.dir / "exports"
    b.w("export", "run", d, "--preset", "youtube-1080p")
    return video_print(next(d.rglob("*.mp4")))

@workload("video.export-far-transition", 3)
def _(b: Box):
    src = b.corpus / "video/clip-1080p-60s.mp4"
    b.workspace(src, select=src)
    b.w("timeline", "split", "4", timed=False)
    cut = b.w("timeline", "split", "56", timed=False)
    b.w("timeline", "delete", cut["result"]["segments"][1]["id"], timed=False)
    b.w("timeline", "transition", "set", "0", "--kind", "dissolve", "--duration", "1", timed=False)
    d = b.dir / "exports"
    b.w("export", "run", d, "--preset", "youtube-1080p")
    return video_print(next(d.rglob("*.mp4")))

@workload("video.export-4k10-10s", 3)
def _(b: Box):
    return export_video(b, "clip-4k10-10s.mp4", "youtube-4k")

@workload("video.frame-grab", 5)
def _(b: Box):
    o = b.dir / "o.png"
    b.run("frame", b.corpus / "video/clip-1080p-60s.mp4", o, "--time", "41.3"); return pixels(o)

@workload("video.frames-extract-24", 3)
def _(b: Box):
    d = b.dir / "stills"
    b.run("--json", "frames", "extract", b.corpus / "video/clip-1080p-60s.mp4", d, "--from", "0", "--to", "60", "--count", "24")
    return [pixels(p) for p in sorted(d.rglob("*.png"))]

# ---- analysis and audio --------------------------------------------------------------------------------------------

@workload("analysis.shots-60s", 3)
def _(b: Box):
    b.run("--json", "shots", "detect", b.corpus / "video/clip-1080p-60s.mp4", "--no-cache"); return sha(b.scrub(b.text))

@workload("analysis.moments-60s", 3)
def _(b: Box):
    src = b.corpus / "video/clip-1080p-60s.mp4"
    b.workspace(src, select=src)
    b.w("media", "moments", "analyze", "--force")
    b.w("media", "moments", "list", timed=False); return sha(b.scrub(b.text))

@workload("analysis.cull-120", 3)
def _(b: Box):
    b.workspace(*[b.corpus / f"library/IMG_{i:04d}.jpg" for i in range(1, 121)])
    b.w("media", "cull", "analyze", "--force")
    b.w("media", "cull", "list", timed=False); return sha(b.scrub(b.text))

@workload("analysis.stabilise-8s", 3)
def _(b: Box):
    src = b.corpus / "video/clip-shaky-8s.mp4"
    b.workspace(src, select=src)
    b.w("picture", "stabilize", "--mode", "smooth"); return sha(b.scrub(b.text))

@workload("audio.waveform-60s", 5)
def _(b: Box):
    src = b.corpus / "video/clip-1080p-60s.mp4"
    b.workspace(src, select=src)
    b.w("audio", "waveform", "--bins", "2000"); return sha(b.scrub(b.text))

@workload("audio.profile-60s", 3)
def _(b: Box):
    src = b.corpus / "video/clip-1080p-60s.mp4"
    b.workspace(src, select=src)
    b.w("audio", "profile", "--file", src, "--no-cache"); return sha(b.scrub(b.text))

@workload("analysis.depth-8s", 2)
def _(b: Box):
    src = b.corpus / "video/clip-shaky-8s.mp4"
    b.workspace(src, select=src)
    b.w("depth", "analyze", "--scope", "clip", "--force")
    o = b.dir / "d.png"
    b.w("depth", "export", o, "--time", "4", timed=False); return pixels(o)

@workload("analysis.mask-subject-8s", 2)
def _(b: Box):
    src = b.corpus / "video/clip-shaky-8s.mp4"
    b.workspace(src, select=src)
    b.w("style", "layers", "add-adjustment", "--name", "Subject", timed=False)
    b.w("mask", "set", "--layer", "0", "--kind", "subject", timed=False)
    b.w("mask", "track", "--layer", "0", "--scope", "clip", "--force")
    o = b.dir / "m.png"
    b.w("mask", "export", "--layer", "0", o, "--time", "4", timed=False); return pixels(o)

# ---- assemblies ---------------------------------------------------------------------------------------------------

def unify_media(b: Box):
    return [b.corpus / "video/clip-1080p-12s.mp4", b.corpus / "video/clip-shaky-8s.mp4",
            *[b.corpus / f"photos/DSC_{i:04d}.jpg" for i in range(1, 7)]]

@workload("unify.plan", 3)
def _(b: Box):
    b.run("--json", "unify", "plan", *unify_media(b), "--style", "slideshow"); return sha(b.scrub(b.text))

@workload("unify.run", 3)
def _(b: Box):
    o = b.dir / "reel.mp4"
    b.run("--json", "unify", "run", o, *unify_media(b), "--style", "slideshow"); return video_print(o)

@workload("composite.run-12s", 3)
def _(b: Box):
    p, o = b.dir / "c.json", b.dir / "c.mp4"
    b.run("--json", "composite", "new", p, timed=False)
    v = b.corpus / "video"
    b.run("--json", "composite", "source", p, "--action", "add", "--id", "screen", "--path", v / "clip-1080p-12s.mp4", "--role", "screen", timed=False)
    b.run("--json", "composite", "source", p, "--action", "add", "--id", "camera", "--path", v / "clip-shaky-8s.mp4", "--role", "camera", timed=False)
    b.run("--json", "composite", "run", o, p); return video_print(o)


def one_run(cli: str, corpus: Path, fn: Callable) -> dict:
    b = Box(cli, corpus)
    try:
        fingerprint = fn(b)
        return {"wall": b.wall * 1000, "cpu": b.cpu * 1000, "rss": b.rss / 1048576, "print": fingerprint}
    except Exception as e:  # noqa: BLE001 - recorded, then the suite continues
        return {"error": str(e)[:900]}
    finally:
        b.close()


def summary(samples: list[dict]) -> dict:
    """The first run warms dyld, shader and file caches and is dropped from timings, not from the fingerprint check."""
    failed = next((s for s in samples if "error" in s), None)
    if failed:
        return {"error": failed["error"]}
    kept = samples[1:]
    walls, cpus = [s["wall"] for s in kept], [s["cpu"] for s in kept]
    return {"wall_ms": round(statistics.median(walls), 2), "min_ms": round(min(walls), 2), "max_ms": round(max(walls), 2),
            "cpu_ms": round(statistics.median(cpus), 2), "rss_mb": round(max(s["rss"] for s in kept), 1),
            "print": samples[-1]["print"], "noise": spread([s["print"] for s in samples]),
            "print_stable": all(same(samples[0]["print"], s["print"])[0] for s in samples)}


def line(name: str, r: dict) -> str:
    if "error" in r:
        return f"{name:44} ERROR {r['error']}"
    return (f"{name:44} {r['wall_ms']:>9.1f} ms  (min {r['min_ms']:.1f} max {r['max_ms']:.1f})  cpu {r['cpu_ms']:>9.1f}"
            f"  rss {r['rss_mb']:>7.1f} MB{'' if r['print_stable'] else '  output varies between runs'}")


def styled_composite(b: Box) -> Path:
    p, v = b.dir / "c.json", b.corpus / "video"
    b.run("--json", "composite", "new", p, "--camera", v / "clip-shaky-8s.mp4", "--screen", v / "clip-1080p-60s.mp4", timed=False)
    b.run("--json", "composite", "layout", "slot", "set", p, "camera", "--shape", "squircle", "--shadow", "deep",
          "--border-width", "0.01", "--border-color", "#FFFFFF", timed=False)
    for i in range(2):
        b.run("--json", "composite", "layout", "part", "add", p, "--kind", "text", "--text", f"Label {i} · performance",
              "--rect", f"0.05,{0.05 + 0.12 * i:.2f},0.3,0.08", timed=False)
    return p

@workload("composite.run-styled-60s", 2)
def _(b: Box):
    p, o = styled_composite(b), b.dir / "c.mp4"
    b.run("--json", "composite", "run", o, p); return video_print(o)

@workload("composite.frame-late", 3)
def _(b: Box):
    p, o = styled_composite(b), b.dir / "f.png"
    b.run("--json", "composite", "frame", o, p, "--time", "55"); return pixels(o)


def measure(clis: list[str], only: str | None, runs: int | None) -> list[dict]:
    corpus = perf_corpus.build()
    for f in corpus.rglob("*"):
        if f.is_file():
            f.read_bytes()
    results: list[dict] = [{} for _ in clis]
    for name, default_runs, fn in WORKLOADS:
        if only and not re.search(only, name):
            continue
        samples: list[list[dict]] = [[] for _ in clis]
        for i in range((runs or default_runs) + 1):
            order = list(range(len(clis)))
            for k in order if i % 2 == 0 else reversed(order):  # swap the order so neither binary always goes first
                samples[k].append(one_run(clis[k], corpus, fn))
            if all("error" in s[-1] for s in samples):
                break
        for k, s in enumerate(samples):
            results[k][name] = summary(s)
            print(line(name if len(clis) == 1 else f"{name} [{'BA'[k == 0]}]", results[k][name]), flush=True)
    return results


def deltas(a: dict, b: dict) -> tuple[int, float, int] | None:
    """Largest and mean picture-proxy difference (0-255) and largest sound difference (16-bit); None if the layout differs."""
    x, y = bytes.fromhex(a["proxy"]), bytes.fromhex(b["proxy"])
    p, q = array.array("h", bytes.fromhex(a["audio"])), array.array("h", bytes.fromhex(b["audio"]))
    if a["streams"] != b["streams"] or len(x) != len(y) or len(p) != len(q):
        return None
    d = [abs(i - j) for i, j in zip(x, y)]
    return max(d, default=0), sum(d) / max(len(d), 1), max((abs(i - j) for i, j in zip(p, q)), default=0)


def same(a, b, noise=(0, 0.0, 0)) -> tuple[bool, str]:
    """Exact for stills and JSON. Encoded video is allowed the build's own run-to-run `noise` plus a small margin."""
    if isinstance(a, dict) and "proxy" in a:
        d = deltas(a, b)
        if d is None:
            return False, "stream layout or length differs"
        ok = d[0] <= noise[0] + 2 and d[1] <= noise[1] + 0.05 and d[2] <= noise[2] + 8
        return ok, f"picture max {d[0]} mean {d[1]:.3f}, sound max {d[2]} (own noise {noise[0]}/{noise[1]:.3f}/{noise[2]})"
    return a == b, "identical" if a == b else "fingerprint differs"


def spread(prints: list) -> list:
    if not (isinstance(prints[0], dict) and "proxy" in prints[0]):
        return [0, 0.0, 0]
    d = [deltas(prints[0], p) or (255, 255.0, 32767) for p in prints[1:]] or [(0, 0.0, 0)]
    return [max(v[i] for v in d) for i in range(3)]


def compare(base: dict, cand: dict, targets: dict) -> int:
    bad = 0
    print(f"{'workload':36} {'before':>10} {'after':>10} {'speed':>7} {'cpu':>7} {'rss':>7}  target   output")
    for name, a in base.items():
        b = cand.get(name)
        if b is None:
            continue
        if "error" in a or "error" in b:
            print(f"{name:36} error before={'error' in a} after={'error' in b}"); bad += "error" in b; continue
        ok, note = same(a["print"], b["print"], a.get("noise", (0, 0.0, 0)))
        speed = a["wall_ms"] / b["wall_ms"]
        limit = targets.get(name)
        hit = "" if limit is None else ("hit" if speed >= limit else "MISS")
        bad += (not ok) + (hit == "MISS")
        print(f"{name:36} {a['wall_ms']:>10.1f} {b['wall_ms']:>10.1f} {speed:>6.2f}x {a['cpu_ms'] / max(b['cpu_ms'], .01):>6.2f}x "
              f"{b['rss_mb'] / max(a['rss_mb'], .01):>6.2f}x  {limit or '':>6} {hit:5} {'ok' if ok else 'MISMATCH'}: {note}")
    return 1 if bad else 0


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--cli", default=str(ROOT / "dist/lutty-cli")); r.add_argument("--out", required=True)
    r.add_argument("--only"); r.add_argument("--runs", type=int); r.add_argument("--merge", action="store_true", help="update --out in place")
    d = sub.add_parser("ab")
    d.add_argument("--before", required=True); d.add_argument("--after", required=True); d.add_argument("--out", type=Path, required=True)
    d.add_argument("--only"); d.add_argument("--runs", type=int); d.add_argument("--targets")
    c = sub.add_parser("compare")
    c.add_argument("baseline"); c.add_argument("candidate"); c.add_argument("--targets")
    a = ap.parse_args()
    if a.cmd == "run":
        old = json.loads(Path(a.out).read_text()) if a.merge and Path(a.out).exists() else {}
        old.update(measure([a.cli], a.only, a.runs)[0])
        Path(a.out).write_text(json.dumps(old, indent=1))
    elif a.cmd == "ab":
        before, after = measure([a.before, a.after], a.only, a.runs)
        a.out.mkdir(parents=True, exist_ok=True)
        (a.out / "before.json").write_text(json.dumps(before, indent=1))
        (a.out / "after.json").write_text(json.dumps(after, indent=1))
        sys.exit(compare(before, after, json.loads(Path(a.targets).read_text()) if a.targets else {}))
    else:
        targets = json.loads(Path(a.targets).read_text()) if a.targets else {}
        sys.exit(compare(json.loads(Path(a.baseline).read_text()), json.loads(Path(a.candidate).read_text()), targets))


if __name__ == "__main__":
    main()
