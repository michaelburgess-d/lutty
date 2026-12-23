#!/usr/bin/env python3
"""Measure picking in Cull: how soon the next picture shows, how many are never shown, and how busy the main thread is.

  benchmark_picking.py --raw Samples/Media/Sony-a7IV.ARW [--app dist/Lutty.app] [--count 1000] [--out picking.json]

Makes a project of --count copies of one photo, once as RAW and once as JPEG, four in each burst, and deletes them
afterwards. The copies share their pixels with the original on APFS, so they take almost no space. The hidden, isolated
Lutty of Scripts/ui-capture opens it, and P or X is pressed at a steady pace. Nothing here uses accessibility: once a
program has asked for the window's controls, SwiftUI keeps that list up to date on every step, which roughly doubles the
work. --accessibility asks for it first, to measure the app as someone using VoiceOver has it.

Needs lutty-cli beside the app or in --cli (`Scripts/dev build --profile complete`), and an optimised build for numbers
that mean anything. Times come from the app's own --profiling log:
  shown    from choosing the next picture to the first frame of it on screen
  exact    from choosing it to its full-quality preview being ready
  missed   pictures replaced by the next one before any frame of them reached the screen
  main     milliseconds the main thread worked for each step, from /usr/bin/sample
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import statistics as st
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "ui-capture")]
import lutty_ui
from benchmark_ui_perf import Log, require_unlocked_screen, rss_mb

ROOT = HERE.parents[1]
DATE = re.compile(rb"20\d\d:\d\d:\d\d \d\d:\d\d:\d\d")
PICK, REJECT = "35 p", "7 x"
# name, milliseconds between presses, presses
PACES = [("calm", 1200, 12), ("quick", 330, 24), ("rapid", 160, 30)]


def make_shoot(photo: Path, folder: Path, count: int) -> None:
    """Copies of `photo`, four 2 s apart in each burst and bursts 2 minutes apart, by their Exif times."""
    folder.mkdir(parents=True)
    with photo.open("rb") as file:
        spots = [m.start() for m in DATE.finditer(file.read(200_000))]
    if not spots:
        sys.exit(f"{photo.name} has no capture time to change.")
    start = datetime(2026, 5, 2, 9, 0, 0)
    for i in range(count):
        copy = folder / f"DSC{i + 1:05d}{photo.suffix.upper()}"
        subprocess.run(["/bin/cp", "-c", str(photo), str(copy)], check=True)
        copy.chmod(0o644)
        taken = start + timedelta(minutes=2 * (i // 4), seconds=2 * (i % 4))
        with copy.open("r+b") as file:
            for spot in spots:
                file.seek(spot)
                file.write(taken.strftime("%Y:%m:%d %H:%M:%S").encode())
        os.utime(copy, (taken.timestamp(), taken.timestamp()))


def main_thread_ms(report: Path) -> float:
    """Milliseconds the main thread did something other than wait for events, from a 1 ms sample."""
    main = re.split(r"\n    \d+ Thread_", report.read_text(errors="replace").split("Call graph:")[1])[1]
    total = int(re.search(r"^ +\+ (\d+) ", main, re.M)[1])
    return total - sum(int(m) for m in re.findall(r"(\d+) mach_msg2_trap ", main))


def steps(events: list[dict]) -> dict:
    """What happened to each picture chosen in `events`. The last one is always given time to show."""
    chosen = [e["trace"] for e in events if e["event"] == "media.select"]
    shown, exact, decoding, latest = {}, {}, {}, None
    for e in events:
        if e["event"] == "media.select":
            latest = e["trace"]
        elif e["event"] == "media.decode.start":  # Opening has a trace of its own.
            decoding[e["trace"]] = latest
        elif e["event"] == "viewer.presented" and e.get("trace") in chosen:
            shown.setdefault(e["trace"], e["elapsedMS"])
        elif e["event"] == "media.decode.end" and e.get("outcome") == "ready" and decoding.get(e.get("trace")):
            exact.setdefault(decoding[e["trace"]], e["elapsedMS"])
    began = {e["trace"]: e["elapsedMS"] for e in events if e["event"] == "media.select"}
    return {"steps": len(chosen), "missed": sum(t not in shown for t in chosen),
            "shown": [shown[t] - began[t] for t in chosen if t in shown],
            "exact": [exact[t] - began[t] for t in chosen if t in exact]}


def spread(values: list[float]) -> dict:
    if not values:
        return {"n": 0}
    q = sorted(values)
    return {"n": len(q), "median": round(st.median(q), 1), "p95": round(q[min(len(q) - 1, int(len(q) * .95))], 1),
            "max": round(q[-1], 1)}


def session(app: Path, project: Path, work: Path, name: str, keep: Path | None, accessibility: bool) -> dict:
    log_path = work / f"{name}.jsonl"
    s = lutty_ui.launch(app, work / "capture", project=project,
                        extra_args=["--profiling", "--profile-output", str(log_path)])
    log, result = Log(log_path), {}
    try:
        opened = time.time() + 90
        while not any(e["event"] == "viewer.presented" for e in log.events()):
            if time.time() > opened:
                raise RuntimeError("The project did not open.")
        s.cmd("key 8 c opt")  # Cull
        time.sleep(15)
        if accessibility:
            s.labels(r"\|lutty\.")
        for index, (pace, interval, presses) in enumerate(PACES):
            n = log.mark()
            report = work / f"{name}-{pace}.sample.txt"
            seconds = max(2, interval * presses // 1000)
            s.cmd(f"repeat {presses} {interval} {REJECT if index % 2 else PICK}")
            subprocess.run(["/usr/bin/sample", str(s.pid), str(seconds), "1", "-mayDie", "-file", str(report)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            time.sleep(2.5)
            seen = steps(log.events()[n:])
            if seen["steps"] < presses * 0.9:
                raise RuntimeError(f"Only {seen['steps']} of {presses} presses chose a picture.")
            result[pace] = {
                "steps": seen["steps"], "missed": seen["missed"], "shown": spread(seen["shown"]),
                "exact": spread(seen["exact"]), "main": round(main_thread_ms(report) / (seconds * 1000 / interval), 1),
            }
            if keep:
                shutil.copy(report, keep)
        result["memory"] = rss_mb(s.pid)
        if keep:
            shutil.copy(log_path, keep)
    finally:
        lutty_ui.stop(quiet=True)
    return result


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--app", type=Path, default=ROOT / "dist/Lutty.app")
    ap.add_argument("--cli", type=Path, default=ROOT / "dist/lutty-cli")
    ap.add_argument("--raw", type=Path, default=ROOT / "Samples/Media/Sony-a7IV.ARW")
    ap.add_argument("--jpeg", type=Path, help="default: made from --raw at full size")
    ap.add_argument("--count", type=int, default=1000)
    ap.add_argument("--only", choices=["raw", "jpeg"])
    ap.add_argument("--accessibility", action="store_true", help="measure with the window's controls being read")
    ap.add_argument("--out", type=Path)
    ap.add_argument("--keep", type=Path, help="folder for the logs and main-thread samples")
    a = ap.parse_args()
    require_unlocked_screen()
    for needed in (a.app, a.cli, a.raw):
        if not needed.exists():
            sys.exit(f"{needed} is missing.")
    if a.keep:
        a.keep.mkdir(parents=True, exist_ok=True)
    results = {}
    work = Path(tempfile.mkdtemp(prefix="lutty-picking-"))
    try:
        for name in ("raw", "jpeg"):
            if a.only and a.only != name:
                continue
            photo = a.raw if name == "raw" else a.jpeg
            if photo is None:
                photo = work / "photo.jpg"
                subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", "95", str(a.raw),
                                "--out", str(photo)], check=True, stdout=subprocess.DEVNULL)
            make_shoot(photo, work / name, a.count)
            project = work / f"{name}.luttyproj"
            subprocess.run([str(a.cli), "project", "init", str(project), "--kind", "edit", "--folder", str(work / name),
                            "--media-mode", "referenced"], check=True, stdout=subprocess.DEVNULL)
            results[name] = session(a.app.resolve(), project, work, name, a.keep, a.accessibility)
            shutil.rmtree(work / name)
            for pace, r in results[name].items():
                if pace == "memory":
                    print(f"{name:5} memory {r:.0f} MB")
                    continue
                text = "  ".join(f"{k} {r[k].get('median', float('nan')):.0f}/{r[k].get('p95', float('nan')):.0f} ms"
                                 for k in ("shown", "exact"))
                print(f"{name:5} {pace:6} {r['steps']:3} steps  missed {r['missed']:2}  {text}  main {r['main']:.0f} ms a step",
                      flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    if a.out:
        a.out.write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
