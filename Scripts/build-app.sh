#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v rsvg-convert >/dev/null; then
    printf '%s\n' 'Install librsvg (rsvg-convert) to render the bundled SVG artwork.' >&2
    exit 1
fi

build_args=(-c release)
if [[ ${LUTTY_UNIVERSAL:-0} == 1 ]]; then
    build_args+=(--arch arm64 --arch x86_64)
fi
version=${LUTTY_VERSION:-0.1.0}
build_number=${LUTTY_BUILD_NUMBER:-2}
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' 'Use a version such as 0.1.0 and a positive integer build number.' >&2
    exit 1
fi
output_dir=${LUTTY_OUTPUT_DIR:-"$PWD/dist"}
bundle="$output_dir/Lutty.app"

swift build "${build_args[@]}" --product Lutty
swift build "${build_args[@]}" --product lutty-cli
binaries=$(swift build "${build_args[@]}" --show-bin-path)
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$binaries/Lutty" "$bundle/Contents/MacOS/Lutty"
install -m 755 "$binaries/lutty-cli" "$output_dir/lutty-cli"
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
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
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
</dict>
</plist>
PLIST
codesign --force --sign - "$bundle"
touch "$bundle"
printf '%s\n' "$bundle"
