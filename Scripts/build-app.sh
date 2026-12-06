#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/build-common.sh
if ! command -v rsvg-convert >/dev/null; then
    printf '%s\n' 'Install librsvg (rsvg-convert) to render the bundled SVG artwork.' >&2
    exit 1
fi

version=${LUTTY_VERSION:-0.1.0}
build_number=${LUTTY_BUILD_NUMBER:-2}
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ || ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' 'Use a version such as 0.1.0 or 1.0.0-rc1 and a positive integer build number.' >&2
    exit 1
fi
output_dir=${LUTTY_OUTPUT_DIR:-"$PWD/dist"}
bundle="$output_dir/Lutty.app"
bundle_models=${LUTTY_BUNDLE_MODELS:-1}
if [[ "$bundle_models" != "0" && "$bundle_models" != "1" ]]; then
    printf '%s\n' 'Set LUTTY_BUNDLE_MODELS to 0 or 1.' >&2
    exit 1
fi

lutty_pin_release_toolchain
lutty_lock_build
binaries=$(lutty_swift build "${lutty_release_build_args[@]}" --show-bin-path)

model_bundle="$binaries/Lutty_CRNNoise.bundle"

release_cache_entry() {
    local commit=${LUTTY_RELEASE_COMMIT:-}
    local changes
    [[ -n $commit && $commit == "$(git rev-parse HEAD)" ]] || return 1
    # The package builds from its manifest and Sources, with no external
    # dependencies. Any local input makes SwiftPM responsible for reuse.
    changes=$(git --no-optional-locks status --porcelain --ignored --untracked-files=all \
        -- 'Package*.swift' Package.resolved Sources) || return 1
    [[ -z $changes && -x $binaries/Lutty && -x $binaries/lutty-cli ]] || return 1
    printf '%s\n' "$commit" "$lutty_release_compiler" "$lutty_release_sdk_build" \
        "${lutty_release_build_args[@]}" "${lutty_swift_flags[@]}"
    /usr/bin/shasum -a 256 "$binaries/Lutty" "$binaries/lutty-cli" \
        "$model_bundle/Contents/Resources/rnnoise-model.lzfse" "$model_bundle/Contents/Resources/COPYING"
}

# Swift Build 27.0 may invalidate unchanged objects when its CLT toolchain
# identifier changes. A release from the same commit can reuse verified
# products directly. Keep the record in .build so SwiftPM clean removes it.
cache_record=.build/lutty-release-products
cache_entry=$(release_cache_entry) || cache_entry=
if [[ -z $cache_entry || ! -f $cache_record || $cache_entry != "$(<"$cache_record")" ]]; then
    lutty_swift build "${lutty_release_build_args[@]}"
    cache_entry=
fi
for executable in Lutty lutty-cli; do
    if [[ $(/usr/bin/lipo -archs "$binaries/$executable") != arm64 ]]; then
        printf 'Expected an arm64-only executable at %s\n' "$binaries/$executable" >&2
        exit 1
    fi
done
if [[ -n $cache_entry ]]; then
    printf '%s\n' 'Reusing Lutty and lutty-cli release binaries.' >&2
elif cache_entry=$(release_cache_entry); then
    printf '%s\n' "$cache_entry" >"$cache_record"
fi
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
install -m 755 "$binaries/Lutty" "$bundle/Contents/MacOS/Lutty"
install -m 755 "$binaries/lutty-cli" "$output_dir/lutty-cli"
/usr/bin/ditto "$model_bundle" "$bundle/Contents/Resources/Lutty_CRNNoise.bundle"
/usr/bin/ditto "$model_bundle" "$output_dir/Lutty_CRNNoise.bundle"
install -m 644 CHANGELOG.md "$bundle/Contents/Resources/CHANGELOG.md"
install -m 644 CHANGELOG.md "$output_dir/CHANGELOG.md"

if [[ "$bundle_models" == "1" ]]; then
    Scripts/fetch-models.sh
    staged_models="$scratch/staged-models"
    /usr/bin/python3 -I - "$PWD" "$staged_models" <<'PY'
from __future__ import annotations
import datetime
import hashlib
import fcntl
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path


def parse_notices(notices_path: Path) -> dict[str, str]:
    src = notices_path.read_text(encoding="utf-8")

    def extract_multiline(var_name: str) -> str:
        m = re.search(rf"\blet\s+{re.escape(var_name)}\s*=\s*\"\"\"\n(.*?)\n([ \t]*)\"\"\"", src, re.DOTALL)
        if not m:
            raise ValueError(f"Could not extract multiline string '{var_name}' from {notices_path}")
        raw_body = m.group(1)
        indent = m.group(2)
        lines = raw_body.split("\n")
        out_lines = []
        for line in lines:
            if line == "":
                out_lines.append("")
            elif line.startswith(indent):
                out_lines.append(line[len(indent):])
            else:
                out_lines.append(line)
        return "\n".join(out_lines)

    apache2 = extract_multiline("apache2LicenseText")

    # Find noticesByID map: ["key": varName, ...]
    map_match = re.search(r"noticesByID\s*:\s*\[String\s*:\s*String\]\s*=\s*\[(.*?)\]", src, re.DOTALL)
    if not map_match:
        raise ValueError(f"Could not find noticesByID in {notices_path}")

    notices: dict[str, str] = {}
    for key, var_name in re.findall(r'"([^"]+)"\s*:\s*([A-Za-z_][A-Za-z0-9_]*)', map_match.group(1)):
        text = extract_multiline(var_name)
        text = text.replace(r"\(apache2LicenseText)", apache2)
        if not text.strip():
            raise ValueError(f"Extracted empty notice for '{key}'")
        notices[key] = text
    return notices


def sha256_regular_file(path: Path) -> tuple[str, int]:
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode):
        raise ValueError(f"Expected regular file, got non-regular/symlink: {path}")
    h = hashlib.sha256()
    total = 0
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
            total += len(chunk)
    return h.hexdigest(), total


def copy_clean_tree(src_dir: Path, dst_dir: Path) -> None:
    src_st = os.lstat(src_dir)
    if not stat.S_ISDIR(src_st.st_mode):
        raise ValueError(f"Refusing non-directory or symlink source: {src_dir}")
    dst_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(dst_dir, 0o755)
    for name in sorted(os.listdir(src_dir)):
        if name == ".DS_Store":
            continue
        s = src_dir / name
        d = dst_dir / name
        st = os.lstat(s)
        if stat.S_ISLNK(st.st_mode):
            raise ValueError(f"Refusing symlink in bundled model tree: {s}")
        if stat.S_ISDIR(st.st_mode):
            copy_clean_tree(s, d)
        elif stat.S_ISREG(st.st_mode):
            shutil.copyfile(s, d)
            os.chmod(d, 0o644)
        else:
            raise ValueError(f"Refusing non-regular entry in bundled model tree: {s}")


def compute_installation_tree_digest(install_dir: Path) -> tuple[str, int]:
    entries: list[tuple[str, Path]] = []

    def walk(root: Path, prefix: str) -> None:
        st = os.lstat(root)
        if not stat.S_ISDIR(st.st_mode):
            raise ValueError(f"Expected regular directory: {root}")
        for name in sorted(os.listdir(root)):
            child = root / name
            cst = os.lstat(child)
            rel = f"{prefix}/{name}" if prefix else name
            if stat.S_ISREG(cst.st_mode):
                entries.append((rel, child))
            elif stat.S_ISDIR(cst.st_mode):
                walk(child, rel)
            else:
                raise ValueError(f"Unexpected non-regular entry in compiled tree: {rel}")

    walk(install_dir / "compiled", "")
    assets_dir = install_dir / "assets"
    if os.path.lexists(assets_dir):
        ast = os.lstat(assets_dir)
        if not stat.S_ISDIR(ast.st_mode):
            raise ValueError(f"assets/ is not a regular directory: {assets_dir}")
        walk(assets_dir, "assets")

    entries.sort(key=lambda item: item[0].encode("utf-8"))
    h = hashlib.sha256()
    total_bytes = 0
    for rel, path in entries:
        digest, size = sha256_regular_file(path)
        h.update(rel.encode("utf-8"))
        h.update(b"\x00")
        h.update(digest.encode("utf-8"))
        h.update(b"\n")
        total_bytes += size
    return h.hexdigest(), total_bytes


def tree_regular_byte_count(root: Path) -> int:
    st = os.lstat(root)
    if stat.S_ISLNK(st.st_mode):
        raise ValueError(f"Refusing symlink in staged model directory: {root}")
    if stat.S_ISREG(st.st_mode):
        return st.st_size
    if not stat.S_ISDIR(st.st_mode):
        raise ValueError(f"Unexpected non-regular entry in staged model directory: {root}")
    total = 0
    for name in sorted(os.listdir(root)):
        total += tree_regular_byte_count(root / name)
    return total


def compile_mlpackage(package_dir: Path, output_mlmodelc: Path, use_coremlcompiler: bool) -> None:
    if output_mlmodelc.exists():
        shutil.rmtree(output_mlmodelc)
    output_mlmodelc.parent.mkdir(parents=True, exist_ok=True)

    if use_coremlcompiler:
        with tempfile.TemporaryDirectory(dir=str(output_mlmodelc.parent)) as tmp_out:
            subprocess.run(
                ["/usr/bin/xcrun", "coremlcompiler", "compile", str(package_dir), tmp_out],
                check=True,
            )
            stem = package_dir.stem
            produced = Path(tmp_out) / f"{stem}.mlmodelc"
            if not produced.is_dir():
                matches = [p for p in Path(tmp_out).iterdir() if p.suffix == ".mlmodelc" and p.is_dir()]
                if len(matches) != 1:
                    raise RuntimeError(f"coremlcompiler produced unexpected output in {tmp_out}")
                produced = matches[0]
            copy_clean_tree(produced, output_mlmodelc)
    else:
        swift_code = (
            "import CoreML\n"
            "import Foundation\n"
            "let args = CommandLine.arguments\n"
            "guard args.count == 3 else {\n"
            "    FileHandle.standardError.write(Data(\"usage: <package> <dest>\\n\".utf8))\n"
            "    exit(2)\n"
            "}\n"
            "let src = URL(fileURLWithPath: args[1], isDirectory: true)\n"
            "let dst = URL(fileURLWithPath: args[2], isDirectory: true)\n"
            "let compiled = try MLModel.compileModel(at: src)\n"
            "defer { try? FileManager.default.removeItem(at: compiled) }\n"
            "if FileManager.default.fileExists(atPath: dst.path) {\n"
            "    try FileManager.default.removeItem(at: dst)\n"
            "}\n"
            "try FileManager.default.copyItem(at: compiled, to: dst)\n"
        )
        with tempfile.TemporaryDirectory(dir=str(output_mlmodelc.parent)) as tmp_out:
            raw_compiled = Path(tmp_out) / "compiled.mlmodelc"
            subprocess.run(
                ["/usr/bin/xcrun", "swift", "-", str(package_dir), str(raw_compiled)],
                input=swift_code,
                text=True,
                check=True,
            )
            copy_clean_tree(raw_compiled, output_mlmodelc)


def normalize_macos_version(raw: str) -> str:
    parts = raw.strip().split(".")
    while len(parts) < 3:
        parts.append("0")
    return ".".join(parts[:3])


def main() -> int:
    repo_root = Path(sys.argv[1]).resolve()
    staged_root = Path(sys.argv[2]).resolve()
    if staged_root.exists():
        shutil.rmtree(staged_root)
    staged_root.mkdir(parents=True, exist_ok=True)
    os.chmod(staged_root, 0o755)

    meta_raw = subprocess.check_output(
        [str(repo_root / "Scripts/fetch-models.sh"), "--print-json"],
        text=True,
    )
    meta = json.loads(meta_raw)
    cache_root = Path(meta["cacheRoot"])
    byte_limit = int(meta["byteLimit"])
    models = meta["models"]

    notices = parse_notices(repo_root / "Sources/LuttyCore/ML/ModelNotices.swift")

    product_version = normalize_macos_version(
        subprocess.check_output(["/usr/bin/sw_vers", "-productVersion"], text=True)
    )
    build_version = subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip()
    use_coremlcompiler = (
        subprocess.run(
            ["/usr/bin/xcrun", "--find", "coremlcompiler"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        == 0
    )
    compiler_label = "coremlcompiler" if use_coremlcompiler else "swift-coreml"

    for model in models:
        model_id = model["id"]
        version = model["version"]
        download_bytes = int(model["downloadBytes"])
        if download_bytes > byte_limit:
            raise RuntimeError(
                f"Model '{model_id}' manifest payload ({download_bytes} bytes) exceeds <= {byte_limit} byte limit."
            )

        file_digests: dict[str, str] = {}
        for comp in model["components"]:
            for f in comp["files"]:
                file_digests[f"{comp['packageName']}/{f['relativePath']}"] = f["sha256"]

        compiled_cache_dir = cache_root / "compiled" / model_id / version / f"{product_version}-{build_version}"
        key_file = compiled_cache_dir / ".compile-key.json"
        expected_key = {
            "compiler": compiler_label,
            "components": [c["name"] for c in model["components"]],
            "fileDigests": file_digests,
            "macOSBuild": build_version,
            "macOSVersion": product_version,
        }

        cache_root.mkdir(parents=True, exist_ok=True)
        lock_path = cache_root / f".compile-{model_id}-{version}.lock"
        with open(lock_path, "a+") as lock_file:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
            try:
                cache_hit = False
                if key_file.is_file():
                    try:
                        if json.loads(key_file.read_text(encoding="utf-8")) == expected_key:
                            cache_hit = all(
                                (compiled_cache_dir / f"{c['name']}.mlmodelc").is_dir()
                                and not (compiled_cache_dir / f"{c['name']}.mlmodelc").is_symlink()
                                for c in model["components"]
                            )
                    except Exception:
                        cache_hit = False

                if cache_hit:
                    print(f"[build-app] Reusing compiled Core ML cache for {model_id} ({version})", file=sys.stderr)
                else:
                    print(
                        f"[build-app] Compiling Core ML model {model_id} ({version}) via {compiler_label}…",
                        file=sys.stderr,
                    )
                    compiled_cache_dir.parent.mkdir(parents=True, exist_ok=True)
                    tmp_cache = Path(tempfile.mkdtemp(prefix=f".compile-{model_id}-", dir=str(compiled_cache_dir.parent)))
                    try:
                        for comp in model["components"]:
                            pkg_dir = cache_root / model_id / version / "packages" / comp["packageName"]
                            if not pkg_dir.is_dir():
                                raise RuntimeError(f"Missing cached package directory: {pkg_dir}")
                            compile_mlpackage(pkg_dir, tmp_cache / f"{comp['name']}.mlmodelc", use_coremlcompiler)
                        (tmp_cache / ".compile-key.json").write_text(
                            json.dumps(expected_key, indent=2, sort_keys=True) + "\n",
                            encoding="utf-8",
                        )
                        os.chmod(tmp_cache / ".compile-key.json", 0o644)
                        if compiled_cache_dir.exists():
                            shutil.rmtree(compiled_cache_dir)
                        os.replace(tmp_cache, compiled_cache_dir)
                    except Exception:
                        shutil.rmtree(tmp_cache, ignore_errors=True)
                        raise

                model_stage_dir = staged_root / model_id
                install_stage_dir = model_stage_dir / version
                compiled_stage_dir = install_stage_dir / "compiled"
                compiled_stage_dir.mkdir(parents=True, exist_ok=True)
                os.chmod(model_stage_dir, 0o755)
                os.chmod(install_stage_dir, 0o755)
                os.chmod(compiled_stage_dir, 0o755)

                for comp in model["components"]:
                    copy_clean_tree(
                        compiled_cache_dir / f"{comp['name']}.mlmodelc",
                        compiled_stage_dir / f"{comp['name']}.mlmodelc",
                    )
            finally:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)

        notice_id = model["license"].get("noticeID") or model_id
        if notice_id not in notices:
            raise RuntimeError(f"Missing notice text for '{notice_id}' in ModelNotices.swift")
        notice_path = install_stage_dir / "NOTICE.txt"
        notice_bytes = notices[notice_id].encode("utf-8")
        notice_path.write_bytes(notice_bytes)
        os.chmod(notice_path, 0o644)

        tree_digest, compiled_bytes = compute_installation_tree_digest(install_stage_dir)
        installed_bytes = compiled_bytes + len(notice_bytes)
        now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        receipt = {
            "architecture": "arm64",
            "fileDigests": file_digests,
            "installedAt": now_iso,
            "installedBytes": installed_bytes,
            "licenseSPDX": model["license"]["spdx"],
            "macOSVersion": product_version,
            "modelID": model_id,
            "schemaVersion": 1,
            "treeDigest": tree_digest,
            "version": version,
        }
        receipt_path = install_stage_dir / "receipt.json"
        receipt_path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.chmod(receipt_path, 0o644)

        active_path = model_stage_dir / "active.json"
        active_path.write_text(
            json.dumps({"directory": version, "version": version}, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        os.chmod(active_path, 0o644)

        packaged_bytes = tree_regular_byte_count(model_stage_dir)
        if packaged_bytes > byte_limit:
            raise RuntimeError(
                f"Packaged bundled model '{model_id}' ({packaged_bytes} bytes) exceeds <= {byte_limit} byte guard!"
            )
        print(
            f"[build-app] Staged bundled model {model_id} ({version}): "
            f"{packaged_bytes} bytes (<= {byte_limit})",
            file=sys.stderr,
        )

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"[build-app] Model bundling failed: {exc}", file=sys.stderr)
        sys.exit(1)
PY
    rm -rf "$bundle/Contents/Resources/Models" "$output_dir/Lutty_Models.bundle"
    mkdir -p "$bundle/Contents/Resources/Models" "$output_dir/Lutty_Models.bundle/Contents/Resources/Models"
    /usr/bin/ditto "$staged_models" "$bundle/Contents/Resources/Models"
    /usr/bin/ditto "$staged_models" "$output_dir/Lutty_Models.bundle/Contents/Resources/Models"
else
    rm -rf "$bundle/Contents/Resources/Models" "$output_dir/Lutty_Models.bundle"
fi
bundled_samples="$bundle/Contents/Resources/Samples"
rm -rf "$bundled_samples"
mkdir -p "$bundled_samples/Looks" "$bundled_samples/Media" "$bundled_samples/Extra"
sample_files=(
    "Looks/Cool.cube"
    "Looks/Warm.cube"
    "Media/SLog3-Cine-MovingChart.mp4"
    "Extra/Lavender-Rec709.mp4"
    "Extra/Lavender-SLog3-Cine-Derived.mp4"
    "Extra/Lavender-Stereo-Demo.mp4"
    "Extra/Pacific-Arena-Cove-Stereo.mp4"
    "Extra/Sony-RX100V-Flower.ARW"
    "Extra/README.md"
)
for sample in "${sample_files[@]}"; do
    install -m 644 "Samples/$sample" "$bundled_samples/$sample"
done
artwork="Sources/LuttyApp/Resources"
assets="$bundle/Contents/Resources"
iconset="$scratch/Lutty.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    rsvg-convert -w "$size" -h "$size" "$artwork/LuttyIcon.svg" -o "$iconset/icon_${size}x${size}.png"
    rsvg-convert -w "$((size * 2))" -h "$((size * 2))" "$artwork/LuttyIcon.svg" -o "$iconset/icon_${size}x${size}@2x.png"
done
/usr/bin/iconutil -c icns "$iconset" -o "$assets/Lutty-Wordmark.icns"
if [[ -f "$assets/Lutty.icns" ]]; then
    mv "$assets/Lutty.icns" "$scratch/Lutty-previous.icns"
fi
rsvg-convert "$artwork/ViewerBackdrop.svg" -o "$assets/ViewerBackdrop.png"
install -m 644 "$artwork/LuttyIcon.svg" "$artwork/ViewerBackdrop.svg" "$assets/"
for artwork_path in "$artwork"/Tab*.svg "$artwork/LuttyWordmark.svg"; do
    name=$(basename "$artwork_path" .svg)
    rsvg-convert -w 760 "$artwork_path" -o "$assets/$name.png"
    install -m 644 "$artwork_path" "$assets/"
done
cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Lutty</string>
    <key>CFBundleIdentifier</key><string>com.michaelburgess-d.lutty</string>
    <key>CFBundleName</key><string>Lutty</string>
    <key>CFBundleIconFile</key><string>Lutty-Wordmark.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build_number</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPhotoLibraryAddUsageDescription</key><string>Save the files you choose from Lutty’s export queue as new items in Photos.</string>
    <key>NSCameraUsageDescription</key><string>Record camera video and preview your layout in Lutty’s Record tab.</string>
    <key>NSMicrophoneUsageDescription</key><string>Record microphone audio in Lutty’s Record tab.</string>
</dict>
</plist>
PLIST
if [[ "${LUTTY_SKIP_CHANGELOG_CHECK:-0}" != "1" ]]; then
    python3 "$PWD/Scripts/check_release_changelog.py" --app "$bundle" --changelog "$PWD/CHANGELOG.md"
fi
# The linker signs the executable ad hoc and an earlier run leaves its bundle signature. Clear both, so signing
# starts from an unsigned bundle instead of reporting that it replaced a signature.
rm -rf "$bundle/Contents/_CodeSignature"
/usr/bin/codesign --remove-signature "$bundle/Contents/MacOS/Lutty"
codesign_identity=${LUTTY_CODESIGN_IDENTITY:-"-"}
codesign_entitlements=${LUTTY_ENTITLEMENTS:-}
codesign_args=(--force --sign "$codesign_identity")
if [[ "$codesign_identity" != "-" ]]; then
    codesign_args+=(--options runtime)
    if [[ "${LUTTY_CODESIGN_TIMESTAMP:-0}" == "1" ]]; then
        codesign_args+=(--timestamp)
    fi
fi
if [[ -n "$codesign_entitlements" ]]; then
    if [[ ! -f "$codesign_entitlements" ]]; then
        printf 'Entitlements plist not found: %s\n' "$codesign_entitlements" >&2
        exit 1
    fi
    codesign_args+=(--entitlements "$codesign_entitlements")
fi
codesign "${codesign_args[@]}" "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ "$codesign_identity" == "-" ]]; then
    printf 'Note: %s is ad-hoc signed ("-"); macOS TCC may require re-approving Screen Recording after rebuilds (set LUTTY_CODESIGN_IDENTITY to a stable signing identity, or run Scripts/record-tcc-check.sh).\n' "$bundle" >&2
fi
touch "$bundle"
printf '%s\n' "$bundle"
