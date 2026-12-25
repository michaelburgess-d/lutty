#!/usr/bin/env python3
"""Builds Lutty Snap and the parts of Lutty it uses, on a Mac without Xcode.

    Scripts/snap/build.py                 the core and the app, against iOS rules
    Scripts/snap/build.py --iphone        the real app with the iPhone SDK, unsigned (needs Xcode)
    Scripts/snap/build.py --checks        the core and the checks, against iOS rules
    Scripts/snap/build.py --checks --mac  the same checks as an ordinary Mac program

iOS rules means Mac Catalyst: `os(iOS)` is true, and calls iOS doesn't have are errors. The result also runs on this Mac.
It isn't a substitute for the iPhone SDK or a real phone. Output goes to .build/snap and .build/snap-mac.
"""
import argparse, hashlib, os, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Scripts"))
from lutty_dev.lock import acquire_build_slot  # noqa: E402

SNAP = ROOT / "iPhone" / "LuttySnap"
C = ROOT / "Sources" / "CRNNoise"
XCODE = Path("/Applications/Xcode.app/Contents/Developer")
PLUGINS = XCODE / "Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins"
# In build order, each with the modules it needs.
MODULES = {
    "LuttyFoundation": [],
    "LuttyAudio": ["LuttyFoundation"],
    "LuttySettings": ["LuttyFoundation"],
    "LuttyMLRuntime": ["LuttyFoundation", "LuttySettings"],
    "LuttyCore": ["LuttyFoundation", "LuttyAudio", "LuttySettings", "LuttyMLRuntime"],
}


class Failed(Exception):
    pass


def run(command, log):
    done = subprocess.run([str(part) for part in command], cwd=ROOT, text=True, capture_output=True)
    text = done.stdout + done.stderr
    log.write_text(text)
    if done.returncode:
        errors = list(dict.fromkeys(line for line in text.splitlines() if "error:" in line)) or text.splitlines()[-20:]
        raise Failed("\n".join([f"{log.stem}: {len(errors)} errors, log in {log}", *errors]))


def digest(sources, stamps):
    value = hashlib.sha256()
    for path in [*sources, *stamps]:
        value.update(path.read_bytes())
    return value.hexdigest()


def build(out, target, extra, product):
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    swift = ["swiftc", "-target", target, "-sdk", sdk, *[part.format(sdk=sdk) for part in extra], "-swift-version", "6",
             "-I", out, "-I", C / "include", "-j4", "-num-threads", "4", "-O", "-wmo",
             "-Xcc", "-DCI_SILENCE_GL_DEPRECATION", "-Xcc", "-DACCELERATE_NEW_LAPACK"]
    objects = []
    for source in sorted([*(C / "src").glob("*.c"), *(C / "src").glob("*.m")]):
        output = out / f"c-{source.stem}.o"
        if not output.exists() or output.stat().st_mtime < source.stat().st_mtime:
            run(["clang", "-target", target, "-isysroot", sdk, "-O2", "-DDISABLE_DEBUG_FLOAT=1", "-DRNNOISE_BUILD", "-fobjc-arc", "-fmodules",
                 f"-I{C / 'src'}", f"-I{C / 'include'}", "-c", source, "-o", output], out / f"c-{source.stem}.log")
        objects.append(output)
    run(["libtool", "-static", "-o", out / "libCRNNoise.a", *objects], out / "CRNNoise.log")
    for name, needs in MODULES.items():
        sources = sorted((ROOT / "Sources" / name).rglob("*.swift"))
        stamp = out / f"{name}.stamp"
        wanted = digest(sources, [out / f"{need}.stamp" for need in needs])
        if not stamp.exists() or stamp.read_text() != wanted:
            stamp.unlink(missing_ok=True)
            run([*swift, "-package-name", "lutty", "-module-name", name, "-parse-as-library", "-static", "-emit-module",
                 "-emit-library", "-suppress-warnings", "-emit-module-path", out / f"{name}.swiftmodule",
                 "-o", out / f"lib{name}.a", *sources], out / f"{name}.log")
            stamp.write_text(wanted)
        print(f"{name}: builds", flush=True)
    sources = [*sorted((SNAP / "Kit").glob("*.swift")), *sorted((SNAP / product).glob("*.swift"))]
    if product == "Screens":
        sources += [file for file in sorted((SNAP / "App").glob("*.swift")) if file.name != "LuttySnapApp.swift"]
    # Snap is outside Lutty's package, so it may use only what the core makes public.
    name = {"App": "LuttySnap", "Checks": "snap-checks", "Screens": "SnapScreens"}[product]
    # SwiftUI's own macros come only with Xcode. The core and the checks don't need them.
    macros = PLUGINS / "libSwiftUIMacros.dylib"
    if product != "Checks" and not macros.exists():
        raise Failed(f"{name} needs Xcode for SwiftUI's macros: {macros} is missing.")
    run([*swift, *(["-plugin-path", PLUGINS] if macros.exists() else []), "-module-name", name.replace("-", "_"), *([] if product == "Checks" else ["-parse-as-library"]), *(["-D", "SNAP_CHECKS"] if product == "Checks" else []),
         "-L", out, "-lCRNNoise", *[f"-l{module}" for module in MODULES], "-lc++",
         "-o", out / name, *sources], out / f"{name}.log")
    print(f"{name}: builds, {out / name}")


def iphone(*options, configuration="Release"):
    """`xcode-select` stays on Command Line Tools, which Lutty's releases need, so Xcode is named only here."""
    log = ROOT / ".build" / "snap" / "iphone.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    environment = {**os.environ, "DEVELOPER_DIR": str(XCODE)}
    command = ["xcodebuild", "-project", SNAP / "LuttySnap.xcodeproj", "-scheme", "LuttySnap", "-configuration", configuration,
               "-destination", "generic/platform=iOS", "-derivedDataPath", ROOT / ".build" / "snap-xcode", "-jobs", "4",
               "-skipMacroValidation", *(options or ["CODE_SIGNING_ALLOWED=NO"]), "build"]
    with open(log, "w") as file:
        code = subprocess.run([str(part) for part in command], cwd=ROOT, env=environment, stdout=file, stderr=file).returncode
    if code:
        lines = [line for line in log.read_text().splitlines() if "error:" in line]
        raise Failed("\n".join([f"iPhone build failed, log in {log}", *dict.fromkeys(lines)]))
    app = ROOT / ".build" / "snap-xcode" / "Build" / "Products" / f"{configuration}-iphoneos" / "LuttySnap.app"
    print(f"LuttySnap: builds for iPhone, {app}")
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--iphone", action="store_true", help="build the real app with Xcode")
    parser.add_argument("--checks", action="store_true", help="build the checks instead of the app")
    parser.add_argument("--screens", action="store_true", help="build the program that draws Snap's screens")
    parser.add_argument("--mac", action="store_true", help="build the checks for the Mac, to compare with")
    args = parser.parse_args()
    if args.mac and not args.checks:
        parser.error("--mac goes with --checks: the app is for iOS only")
    out = ROOT / ".build" / ("snap-mac" if args.mac else "snap")
    out.mkdir(parents=True, exist_ok=True)
    support = "{sdk}/System/iOSSupport"
    target, extra = ("arm64-apple-macos14.0", []) if args.mac else (
        "arm64-apple-ios26.0-macabi", ["-Fsystem", f"{support}/System/Library/Frameworks", "-I", f"{support}/usr/lib/swift",
                                       "-L", f"{support}/usr/lib/swift", "-L", f"{support}/usr/lib"])
    slot = acquire_build_slot()
    try:
        if args.iphone:
            iphone()
        else:
            build(out, target, extra, "Checks" if args.checks else "Screens" if args.screens else "App")
    except Failed as error:
        print(error)
        return 1
    finally:
        slot.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
