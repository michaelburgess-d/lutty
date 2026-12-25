#!/usr/bin/env python3
"""Builds the parts of Lutty that Lutty Snap uses against iOS rules, on a Mac without Xcode.

It compiles for Mac Catalyst: `os(iOS)` is true, and calls iOS doesn't have are errors. The result also runs on this
Mac. It isn't a substitute for the iPhone SDK or a real phone. Output goes to .build/snap.
"""
import argparse, hashlib, json, os, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Scripts"))
from lutty_dev.lock import acquire_build_slot  # noqa: E402

OUT = ROOT / ".build" / "snap"
TARGET = "arm64-apple-ios26.0-macabi"
# In build order, each with the modules it needs.
MODULES = {
    "LuttyFoundation": [],
    "LuttyAudio": ["LuttyFoundation"],
    "LuttySettings": ["LuttyFoundation"],
    "LuttyMLRuntime": ["LuttyFoundation", "LuttySettings"],
    "LuttyCore": ["LuttyFoundation", "LuttyAudio", "LuttySettings", "LuttyMLRuntime"],
}


def run(command):
    done = subprocess.run([str(part) for part in command], cwd=ROOT, text=True, capture_output=True)
    return done.returncode, done.stdout + done.stderr


def sdk():
    return subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", help="stop after this module")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    slot = acquire_build_slot()
    try:
        return build(args)
    finally:
        slot.close()


def build(args):
    path = sdk()
    support = f"{path}/System/iOSSupport"
    common = ["-target", TARGET, "-sdk", path, "-Fsystem", f"{support}/System/Library/Frameworks"]
    c = ROOT / "Sources" / "CRNNoise"
    objects = []
    for source in sorted((c / "src").glob("*.c")):
        output = OUT / f"c-{source.stem}.o"
        if not output.exists() or output.stat().st_mtime < source.stat().st_mtime:
            code, log = run(["clang", "-target", TARGET, "-isysroot", path, "-O2", "-DDISABLE_DEBUG_FLOAT=1",
                             "-DRNNOISE_BUILD", f"-I{c / 'src'}", f"-I{c / 'include'}", "-c", source, "-o", output])
            if code:
                print(log)
                return code
        objects.append(output)
    code, log = run(["libtool", "-static", "-o", OUT / "libCRNNoise.a", *objects])
    if code:
        print(log)
        return code
    for name, needs in MODULES.items():
        sources = sorted((ROOT / "Sources" / name).rglob("*.swift"))
        digest = hashlib.sha256()
        for source in sources:
            digest.update(source.read_bytes())
        for need in needs:
            digest.update((OUT / f"{need}.stamp").read_bytes())
        stamp = OUT / f"{name}.stamp"
        if not (stamp.exists() and stamp.read_text() == digest.hexdigest()):
            stamp.unlink(missing_ok=True)
            command = ["swiftc", *common, "-swift-version", "6", "-package-name", "lutty", "-module-name", name,
                       "-parse-as-library", "-static", "-emit-module", "-emit-library", "-j4", "-num-threads", "4",
                       "-O", "-wmo", "-suppress-warnings",
                       "-I", OUT, "-I", c / "include", "-Xcc", "-DCI_SILENCE_GL_DEPRECATION",
                       "-Xcc", "-DACCELERATE_NEW_LAPACK", "-emit-module-path", OUT / f"{name}.swiftmodule",
                       "-o", OUT / f"lib{name}.a", *sources]
            code, log = run(command)
            (OUT / f"{name}.log").write_text(log)
            errors = [line for line in log.splitlines() if ": error:" in line]
            if code:
                print(f"{name}: {len(errors)} errors, log in {OUT / (name + '.log')}")
                print("\n".join(dict.fromkeys(errors)))
                return code
            stamp.write_text(digest.hexdigest())
        print(f"{name}: builds for iOS")
        if name == args.only:
            break
    return 0


if __name__ == "__main__":
    sys.exit(main())
