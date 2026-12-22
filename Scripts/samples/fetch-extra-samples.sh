#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

samples=Samples/Extra
mkdir -p "$samples"
samples="$PWD/$samples"
photo="$samples/Sony-RX100V-Flower.ARW"
display="$samples/Lavender-Rec709.mp4"
log="$samples/Lavender-SLog3-Cine-Derived.mp4"
photo_sha=82a4c49ca797eb67732021be9fb2ed19b4dc1f6d90286167b1fc80f688f21bce

verify_sha() {
    printf '%s  %s\n' "$1" "$2" | shasum -a 256 --check
}

fixture_stage=$(mktemp -d "$samples/.fetch.XXXXXXXX")
trap 'rm -rf "$fixture_stage"' EXIT
cd "$fixture_stage"

if [ ! -f "$photo" ]; then
    curl --fail --location --silent --show-error --retry 2 \
        'https://raw.pixls.us/getfile.php/1324/nice/Sony%20-%20DSC-RX100M5%20-%2012bit%2012bit%20compressed%20%283%3A2%29.ARW' \
        --output flower.arw
    verify_sha "$photo_sha" flower.arw
    mv -n flower.arw "$photo"
fi
verify_sha "$photo_sha" "$photo"

if [ -f "$display" ] && [ -f "$log" ]; then
    exit 0
fi

curl --fail --location --silent --show-error --retry 2 \
    --user-agent 'LuttyFixture/1.0 (https://github.com/michaelburgess-d/lutty)' \
    'https://upload.wikimedia.org/wikipedia/commons/4/4e/Lavender_-_17156.webm' \
    --output lavender.webm
verify_sha bdce24cd02fae1782b75a83cd7240ca08abffe723607828f95ef37f3df01f7bc lavender.webm

# Decode VP8's limited-range BT.601 YCbCr matrix. Treat its untagged RGB as Rec.709.
rgb_filter='fps=30000/1001,scale=1280:720:flags=lanczos:in_color_matrix=bt601:in_range=limited,format=rgb48le'
ffmpeg_input=(-hide_banner -loglevel error -i lavender.webm -map 0:v:0 -an -t 8 -map_metadata -1)

if [ ! -f "$display" ]; then
    ffmpeg "${ffmpeg_input[@]}" \
        -vf "$rgb_filter,scale=out_color_matrix=bt709:out_range=limited,format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709" \
        -c:v libx264 -preset fast -crf 17 -threads 1 \
        -color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
        -movflags +faststart display.mp4
    mv -n display.mp4 "$display"
fi

if [ ! -f "$log" ]; then
    python3 - > rec709-to-slog3.cube <<'PY'
from math import log10


def decode_rec709(value):
    if value < 4.5 * 0.018:
        return value / 4.5
    return ((value + 0.099) / 1.099) ** (1 / 0.45)


def encode_slog3(value):
    if value < 0.01125:
        code = 95 + value * (171.2102946929 - 95) / 0.01125
    else:
        code = 420 + 261.5 * log10((value + 0.01) / 0.19)
    return code / 1023


# Linear Rec.709 to S-Gamut3.Cine, both D65. Inverse of Lutty's matrix.
matrix = (
    (0.645679475, 0.259114531, 0.095205994),
    (0.087529978, 0.759699564, 0.152770457),
    (0.036957408, 0.129280869, 0.833761723),
)
size = 65
levels = [decode_rec709(index / (size - 1)) for index in range(size)]
print(f"LUT_3D_SIZE {size}")
for blue in levels:
    for green in levels:
        for red in levels:
            cine = (row[0] * red + row[1] * green + row[2] * blue for row in matrix)
            print(" ".join(f"{encode_slog3(channel):.9f}" for channel in cine))
PY

    ffmpeg "${ffmpeg_input[@]}" \
        -vf "$rgb_filter,lut3d=rec709-to-slog3.cube:interp=tetrahedral,scale=out_color_matrix=bt709:out_range=full,format=yuv420p10le" \
        -c:v libx265 -preset fast -crf 15 -tag:v hvc1 \
        -x265-params 'log-level=error:pools=none:frame-threads=1:wpp=0' \
        -color_range pc -colorspace bt709 -color_primaries unknown -color_trc unknown \
        -movflags +faststart log.mp4
    mv -n log.mp4 "$log"
fi
