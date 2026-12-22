#!/usr/bin/env python3
"""Measure the real app: launch, tab switches, item selection, sliders, scrubbing, idle CPU and memory.

  benchmark_ui_perf.py --app dist/Lutty.app --out ui.json [--runs 3] [--library]

Uses Scripts/ui-capture's hidden, isolated instance (its own home folder, behind other windows, never activated) and
the app's --profiling log. Durations come from in-app trace events, so the cost of the accessibility driver is excluded
from them; `main.gap` totals include it, equally for every build. --library opens a project with 1,000 photos.
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import statistics as st
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "ui-capture")]
import lutty_ui
import perf_corpus

RAILS = ["looks", "video", "text", "export", "batch", "media", "settings", "help"]


def cpu_seconds(pid: int) -> float:
    text = subprocess.run(["ps", "-o", "cputime=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    total = 0.0
    for part in text.replace("-", ":").split(":"):
        total = total * 60 + float(part or 0)
    return total


def rss_mb(pid: int) -> float:
    out = subprocess.run(["/usr/bin/footprint", "-p", str(pid)], capture_output=True, text=True).stdout
    m = re.search(r"Footprint:\s*([\d.]+)\s*(KB|MB|GB)", out)
    return float(m[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[m[2]] if m else 0.0


def require_unlocked_screen() -> None:
    """A locked or sleeping display stops drawing and hides every control from accessibility, so results would be empty or wrong."""
    out = subprocess.run(["/usr/sbin/ioreg", "-n", "Root", "-d1", "-a"], capture_output=True, text=True).stdout
    if re.search(r"<key>CGSSessionScreenIsLocked</key>\s*<true/>", out):
        sys.exit("The screen is locked. Unlock the Mac and run this again; tab, slider and scrub timings need a live display.")


class Log:
    def __init__(self, path: Path):
        self.path = path

    def events(self) -> list[dict]:
        time.sleep(0.6)  # the profiler flushes every 250 ms
        return [json.loads(l) for l in self.path.read_text().splitlines() if l.strip()] if self.path.exists() else []

    def mark(self) -> int:
        return len(self.events())


def durations(events, name, **match):
    return [e["durationMS"] for e in events if e["event"] == name and e.get("durationMS") is not None
            and all(e.get(k) == v for k, v in match.items())]


# Two seconds of dragging at 60 events a second, out and back.
SWEEP = [(0.1 + 0.8 * abs(1 - abs(i / 60 - 1)), 0.5) for i in range(121)]


def drag(s, out: Path, name: str, pattern: str) -> float:
    """Drags a control for two seconds and returns the percentage of that time the main thread was working rather than
    waiting for events. The app's own frame events are sampled four times a second, so they can't show how smooth a
    drag is. The stacks stay in the output folder for finding what the work was."""
    x, y, w, h = s.element_frame(pattern)
    points = " ".join("{:.1f},{:.1f}".format(*s.to_window(x + w * fx, y + h * fy)) for fx, fy in SWEEP)
    report = out / f"{name}-{time.time_ns()}.sample.txt"
    s.cmd(f"pdrag 16 {points}")
    subprocess.run(["/usr/bin/sample", str(s.pid), "2", "1", "-mayDie", "-file", str(report)],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.8)
    main = re.split(r"\n    \d+ Thread_", report.read_text(errors="replace").split("Call graph:")[1])[1]
    total = int(re.search(r"^ +\+ (\d+) ", main, re.M)[1])
    return 100 * (1 - sum(int(m) for m in re.findall(r"(\d+) mach_msg2_trap ", main)) / total)


def session(app: Path, out: Path, project: Path | None) -> dict:
    log_path = out / f"profile-{time.time_ns()}.jsonl"
    if project:  # the app saves into the package, so each session gets its own copy
        copy = out / "Library.luttyproj"
        shutil.rmtree(copy, ignore_errors=True)
        project = Path(shutil.copytree(project, copy))
    s = lutty_ui.launch(app, out / "capture", project=project, project_kind=None if project else "edit",
                        examples=project is None, extra_args=["--profiling", "--profile-output", str(log_path)])
    log, r = Log(log_path), {}
    try:
        time.sleep(4)
        ev = log.events()
        first = [e["elapsedMS"] for e in ev if e["event"] == "tab.layout"]
        shown = [e["elapsedMS"] for e in ev if e["event"] == "viewer.presented"]
        r["launch.first-layout"] = first[:1]
        r["launch.first-picture"] = shown[:1]
        r["launch.cpu"] = [cpu_seconds(s.pid) * 1000]
        r["launch.main-stall"] = [sum(durations(ev, "main.heartbeat.gap"))]

        time.sleep(4)  # settle, then idle for ten seconds without touching the app
        c = cpu_seconds(s.pid); time.sleep(10)
        r["idle.cpu-ms-per-s"] = [(cpu_seconds(s.pid) - c) * 100]

        n = log.mark()
        for _ in range(2):
            for rail in RAILS:
                s.press(rf"lutty\.rail\.{rail}\|", settle=0.9)
        ev = log.events()[n:]
        r["tab.layout"] = durations(ev, "tab.layout")
        r["tab.state"] = durations(ev, "tab.state")

        s.press(r"lutty\.rail\.media\|", settle=1.0)
        thumbs = ([rf"\|\|IMG_00{i:02d}\|" for i in range(1, 9)] if project else
                  [r"\|Lavender · Rec\.709\|", r"\|Sony RX100 V · RAW\|", r"\|Pacific Ocean · Stereo\|", r"\|Lavender · S-Log3\|"])
        n = log.mark()
        for _ in range(2):
            for t in thumbs:
                s.press(t, settle=1.6)
        ev = log.events()[n:]
        starts = {e["trace"]: e for e in ev if e["event"] == "media.select"}
        r["select.decode"] = durations(ev, "media.decode.end", outcome="ready")
        r["select.presented"] = [e["durationMS"] for e in ev if e["event"] == "viewer.presented" and e.get("trace") in starts or
                                 e["event"] == "viewer.presented" and e.get("durationMS", 0) > 60][:len(starts)]

        s.press(thumbs[0], settle=1.5)
        s.press(r"lutty\.rail\.looks\|", settle=1.5)
        s.press(r"lutty\.disclosure\.styles\.controls\|.*\|v=Collapsed", settle=1.5)
        n, c = log.mark(), cpu_seconds(s.pid)
        busy = [drag(s, out, name.lower(), rf"AXUnknown\|\|{name}\|") for name in ("Exposure", "Contrast")]
        ev = log.events()[n:]
        r["slider.main-busy-%"] = busy
        r["slider.cpu"] = [(cpu_seconds(s.pid) - c) * 1000]
        r["slider.latency"] = durations(ev, "viewer.presented")
        r["slider.stall"] = [sum(durations(ev, "main.heartbeat.gap"))]
        if not project:
            n, c = log.mark(), cpu_seconds(s.pid)
            r["scrub.main-busy-%"] = [drag(s, out, "scrub", r"\|Timeline ruler\|")]
            ev = log.events()[n:]
            r["scrub.cpu"] = [(cpu_seconds(s.pid) - c) * 1000]
            r["scrub.seek"] = durations(ev, "seek.callback")
            r["scrub.latency"] = durations(ev, "seek.frame")
            r["scrub.stall"] = [sum(durations(ev, "main.heartbeat.gap"))]
        r["memory.footprint"] = [rss_mb(s.pid)]
        r["main.gap-total"] = [sum(durations(log.events(), "main.heartbeat.gap"))]
    finally:
        lutty_ui.stop(quiet=True)
    return r


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--app", type=Path, default=perf_corpus.ROOT / "dist/Lutty.app")
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--library", type=Path, help="a .luttyproj package to open instead of the bundled examples")
    a = ap.parse_args()
    require_unlocked_screen()
    work = perf_corpus.ROOT / ".build/perf-ui"
    work.mkdir(parents=True, exist_ok=True)
    merged: dict[str, list[float]] = {}
    for i in range(a.runs):
        for k, v in session(a.app.resolve(), work, a.library and a.library.resolve()).items():
            merged.setdefault(k, []).extend(v)
    result = {}
    for k, v in merged.items():
        if not v:
            print(f"{k:24} no samples"); result[k] = {"n": 0}; continue
        q = sorted(v)
        result[k] = {"n": len(q), "median": round(st.median(q), 1), "p95": round(q[min(len(q) - 1, int(len(q) * .95))], 1), "max": round(q[-1], 1)}
        print(f"{k:24} n={len(q):<4} median {result[k]['median']:>9.1f}  p95 {result[k]['p95']:>9.1f}  max {result[k]['max']:>9.1f}", flush=True)
    a.out.write_text(json.dumps(result, indent=1))


if __name__ == "__main__":
    main()
