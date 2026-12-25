#!/usr/bin/env python3
"""Runs Lutty Snap's checks on a connected iPhone and compares its pictures with the Mac's.

    Scripts/snap/phone.py --team <Apple team ID> [photo or clip ...]

Every look, Auto, crops and trims are drawn by the phone itself, so an image kernel that iOS can't run shows up here. It
also prints how long each took. It needs Xcode signed in to an Apple account, and an unlocked phone with Developer Mode
on. Afterwards the ordinary app is installed in its place. NOT YET RUN: no phone has been connected.
"""
import argparse, json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build, check  # noqa: E402

BUNDLE = "com.michaelburgess-d.lutty.snap"


def devicectl(*arguments, **options):
    return subprocess.run(["xcrun", "devicectl", "device", *[str(part) for part in arguments]],
                          env={**os.environ, "DEVELOPER_DIR": str(build.XCODE)}, check=True, **options)


def phone():
    with tempfile.NamedTemporaryFile(suffix=".json") as file:
        subprocess.run(["xcrun", "devicectl", "list", "devices", "--timeout", "10", "--json-output", file.name], check=True,
                       capture_output=True, env={**os.environ, "DEVELOPER_DIR": str(build.XCODE)})
        devices = json.load(open(file.name))["result"]["devices"]
    phones = [device for device in devices if device["hardwareProperties"].get("deviceType") == "iPhone"]
    if not phones:
        sys.exit("No iPhone is connected. Plug it in, unlock it and tap Trust.")
    return phones[0]["identifier"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--team", required=True)
    parser.add_argument("files", nargs="*", type=Path)
    args = parser.parse_args()
    files = [file.resolve() for file in args.files] or [build.ROOT / name for name in check.SAMPLES]
    device = phone()
    signing = ["-allowProvisioningUpdates", f"DEVELOPMENT_TEAM={args.team}"]
    slot = build.acquire_build_slot()
    try:
        app = build.iphone(*signing, "SWIFT_ACTIVE_COMPILATION_CONDITIONS=SNAP_CHECKS")
        devicectl("install", "app", "--device", device, app)
        app = build.iphone(*signing)
    except build.Failed as error:
        sys.exit(str(error))
    finally:
        slot.close()
    if subprocess.run([sys.executable, build.ROOT / "Scripts" / "snap" / "build.py", "--checks", "--mac"]).returncode:
        return 1
    place = ["--device", device, "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE]
    for file in files:
        devicectl("copy", "to", *place, "--source", file, "--destination", f"Documents/Checks/in/{file.name}")
    done = devicectl("process", "launch", "--device", device, "--console", "--terminate-existing",
                     "--environment-variables", json.dumps({"SNAP_CHECKS": "1"}), BUNDLE, capture_output=True, text=True)
    print(done.stdout)
    output = check.OUT.parent / "phone"
    shutil.rmtree(output, ignore_errors=True)
    output.mkdir(parents=True)
    devicectl("copy", "from", *place, "--source", "Documents/Checks/out", "--destination", output / "phone")
    subprocess.run([build.ROOT / ".build" / "snap-mac" / "snap-checks", "render", output / "mac", *files], check=True)
    failed = check.compare(output / "phone", output / "mac") + ("PASS" not in done.stdout)
    devicectl("install", "app", "--device", device, app)
    print("PASS" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
