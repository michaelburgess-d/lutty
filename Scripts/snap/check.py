#!/usr/bin/env python3
"""Checks Lutty Snap without a phone: its rules, and that iOS rules and the Mac make the same pictures.

    Scripts/snap/check.py [photo or clip ...]

Without files it uses Lutty's own samples. Results go to .build/snap/checks.
"""
import shutil, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".build" / "snap" / "checks"
SAMPLES = ["Samples/Fixtures/Portrait-PD-Gardner-1863.jpg", "Samples/Extra/Lavender-Stereo-Demo.mp4"]
# The largest difference allowed at any point, in levels of 255.
LIMIT = 2


def pixels(file):
    """RGB bytes of a picture, or of the middle frame of a clip."""
    seek = ["-ss", "0.4"] if file.suffix == ".mp4" else []
    return subprocess.run(["ffmpeg", "-v", "error", *seek, "-i", str(file), "-frames:v", "1", "-f", "rawvideo",
                           "-pix_fmt", "rgb24", "-"], check=True, capture_output=True).stdout


def compare(ours, mac):
    """How many pictures and clips differ from the Mac's by more than the limit."""
    failed = 0
    print()
    made = [file for file in sorted(ours.rglob("*")) if file.is_file()]
    if not made:
        print("FAIL nothing was made")
        return 1
    for file in made:
        name = file.relative_to(ours)
        if not (mac / name).exists():
            print(f"FAIL {name} is missing on the Mac side")
            failed += 1
            continue
        a, b = pixels(file), pixels(mac / name)
        worst = max((abs(x - y) for x, y in zip(a, b)), default=0) if len(a) == len(b) and a else 255
        failed += worst > LIMIT
        print(f"{'ok  ' if worst <= LIMIT else 'FAIL'} {name}: differs by at most {worst} of 255")
    return failed


def main():
    files = [Path(name).resolve() for name in sys.argv[1:]] or [ROOT / name for name in SAMPLES]
    build = ROOT / "Scripts" / "snap" / "build.py"
    for extra in ([], ["--mac"]):
        if subprocess.run([sys.executable, build, "--checks", *extra]).returncode:
            return 1
    shutil.rmtree(OUT, ignore_errors=True)
    failed = 0
    for name in ("snap", "snap-mac"):
        program = ROOT / ".build" / name / "snap-checks"
        for command in ([program, "rules"], [program, "render", OUT / name, *files]):
            print(f"\n{name}: {command[1]}", flush=True)
            failed += subprocess.run([str(part) for part in command]).returncode != 0
    failed += compare(OUT / "snap", OUT / "snap-mac")
    print("PASS" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
