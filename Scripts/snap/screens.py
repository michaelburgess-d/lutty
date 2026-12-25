#!/usr/bin/env python3
"""Draws Lutty Snap's real screens to PNG files on a Mac, from a folder of pictures. It never takes focus.

    Scripts/snap/screens.py <folder of photos and clips> <output folder>

It needs Xcode for SwiftUI's macros. It also shares, leaves and comes back once, and fails if that goes wrong.
"""
import plistlib, shutil, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    pictures, output = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    if subprocess.run([sys.executable, ROOT / "Scripts" / "snap" / "build.py", "--screens"]).returncode:
        return 1
    app = ROOT / ".build" / "snap" / "SnapScreens.app"
    shutil.rmtree(app, ignore_errors=True)
    (app / "Contents" / "MacOS").mkdir(parents=True)
    shutil.copy2(ROOT / ".build" / "snap" / "SnapScreens", app / "Contents" / "MacOS")
    with open(app / "Contents" / "Info.plist", "wb") as file:
        plistlib.dump({"CFBundleIdentifier": "com.michaelburgess-d.lutty.snap.screens", "CFBundleExecutable": "SnapScreens",
                       "CFBundleName": "SnapScreens", "CFBundlePackageType": "APPL", "LSUIElement": True,
                       "LSMinimumSystemVersion": "26.0", "UIDeviceFamily": [2, 6],
                       "UIApplicationSceneManifest": {"UIApplicationSupportsMultipleScenes": False}}, file)
    subprocess.run(["codesign", "-s", "-", "-f", str(app)], check=True, capture_output=True)
    output.mkdir(parents=True, exist_ok=True)
    # -g keeps it in the background, -n makes it a copy of its own, -W waits.
    log = output / "screens.log"
    subprocess.run(["open", "-g", "-n", "-W", "--env", f"SNAP_PICTURES={pictures}", "--env", f"SNAP_OUTPUT={output}",
                    "--stdout", str(log), "--stderr", str(log), str(app)], timeout=600)
    text = log.read_text() if log.exists() else "It wrote nothing."
    print(text)
    return 0 if (output / "welcome.png").exists() and "FAIL" not in text else 1


if __name__ == "__main__":
    sys.exit(main())
