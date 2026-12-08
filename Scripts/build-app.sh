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
    local model_res="$model_bundle/Contents/Resources"
    if [[ ! -f "$model_res/rnnoise-model.lzfse" ]]; then
        model_res="$model_bundle"
    fi
    /usr/bin/shasum -a 256 "$binaries/Lutty" "$binaries/lutty-cli" \
        "$model_res/rnnoise-model.lzfse" "$model_res/COPYING"
}

# Swift Build 27.0 may invalidate unchanged objects when its CLT toolchain
# identifier changes. A release from the same commit can reuse verified
# products directly. Keep the record in .build so SwiftPM clean removes it.
cache_record=.build/lutty-release-products
cache_entry=$(release_cache_entry) || cache_entry=
if [[ -z $cache_entry || ! -f $cache_record || $cache_entry != "$(<"$cache_record")" ]]; then
    lutty_swift build "${lutty_release_build_args[@]}" --product Lutty
    lutty_swift build "${lutty_release_build_args[@]}" --product lutty-cli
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
# Plan 132 (Tier 1): strip local non-global symbols from release executables before ad-hoc signing.
/usr/bin/strip -x "$bundle/Contents/MacOS/Lutty"
/usr/bin/strip -x "$output_dir/lutty-cli"
/usr/bin/ditto "$model_bundle" "$bundle/Contents/Resources/Lutty_CRNNoise.bundle"
/usr/bin/ditto "$model_bundle" "$output_dir/Lutty_CRNNoise.bundle"
install -m 644 CHANGELOG.md "$bundle/Contents/Resources/CHANGELOG.md"
install -m 644 CHANGELOG.md "$output_dir/CHANGELOG.md"

if [[ "$bundle_models" == "1" ]]; then
    Scripts/fetch-models.sh
    staged_models="$scratch/staged-models"
    /usr/bin/python3 -I "$PWD/Scripts/bundle_models.py" "$PWD" "$staged_models"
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
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Lutty Project</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSTypeIsPackage</key><true/>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.michaelburgess-d.lutty.project</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.michaelburgess-d.lutty.project</string>
            <key>UTTypeDescription</key><string>Lutty Project</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>com.apple.package</string>
                <string>public.directory</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>luttyproj</string>
                </array>
            </dict>
        </dict>
    </array>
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
