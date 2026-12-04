"""Generate Lutty's CC0 moving chart and two creative .cube fixtures."""

from array import array
from math import log10
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1] / "Samples"
WIDTH, HEIGHT, FPS = 640, 360, 24
PATCHES = [
    (0.0, 0.0, 0.0), (0.03, 0.03, 0.03), (0.09, 0.09, 0.09),
    (0.18, 0.18, 0.18), (0.45, 0.45, 0.45), (0.9, 0.9, 0.9),
    (0.42, 0.16, 0.10), (0.15, 0.32, 0.16), (0.13, 0.20, 0.50),
    (0.37, 0.31, 0.10), (0.34, 0.15, 0.31), (0.12, 0.30, 0.31),
]


def encode_slog3(value):
    if value < 0.01125:
        code = 95 + value * (171.2102946929 - 95) / 0.01125
    else:
        code = 420 + 261.5 * log10((value + 0.01) / 0.19)
    return round(code * 65535 / 1023)


def encoded_pixel(rgb):
    channels = array("H", map(encode_slog3, rgb))
    if sys.byteorder == "big":
        channels.byteswap()
    return channels.tobytes()


def _write_chart_video(output, limited_range=False):
    output.parent.mkdir(parents=True, exist_ok=True)
    ramps = b"".join(encoded_pixel((x / (WIDTH - 1),) * 3) for x in range(WIDTH))
    chart_rows = [
        b"".join(encoded_pixel(PATCHES[j * 6 + x * 6 // WIDTH]) for x in range(WIDTH))
        for j in range(2)
    ]
    marker = encoded_pixel((0.7, 0.28, 0.18)) * 32
    background = encoded_pixel((0.04,) * 3)
    if limited_range:
        # Keep unscaled 10-bit S-Log3 codes and tag the stream limited/tv range,
        # matching real Sony tv-flagged S-Log3 recordings.
        vf = (
            "scale=out_color_matrix=bt709:out_range=full,"
            "format=yuv420p10le,"
            "setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709"
        )
        color_args = [
            "-x265-params",
            "log-level=error:range=limited:colormatrix=bt709:colorprim=bt709:transfer=bt709",
        ]
    else:
        vf = "scale=out_color_matrix=bt709:out_range=full,format=yuv420p10le"
        color_args = [
            "-color_range", "pc", "-colorspace", "bt709", "-color_primaries", "bt709",
            "-color_trc", "bt709", "-x265-params", "log-level=error",
        ]
    command = [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "rawvideo", "-pixel_format", "rgb48le", "-video_size", f"{WIDTH}x{HEIGHT}",
        "-framerate", str(FPS), "-i", "-", "-an",
        "-vf", vf,
        "-c:v", "libx265", "-preset", "fast", "-crf", "15", "-tag:v", "hvc1",
        *color_args, "-movflags", "+faststart",
        str(output),
    ]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as process:
        for index in range(FPS * 4):
            left = round(index * (WIDTH - 32) / (FPS * 4 - 1))
            marker_row = background * left + marker + background * (WIDTH - left - 32)
            process.stdin.write(chart_rows[0] * 120 + chart_rows[1] * 120 + ramps * 60 + marker_row * 60)
        process.stdin.close()
        if process.wait():
            raise SystemExit(f"FFmpeg could not generate {output.name}")


def write_clip():
    _write_chart_video(ROOT / "Media" / "SLog3-Cine-MovingChart.mp4", limited_range=False)


def write_tv_clip():
    _write_chart_video(ROOT / "Fixtures" / "SLog3-Cine-MovingChart-TV.mp4", limited_range=True)


def write_cubes():
    looks = ROOT / "Looks"
    looks.mkdir(parents=True, exist_ok=True)
    for title, gains, lift in [
        ("Warm", (1.08, 1.00, 0.84), (0.025, 0.015, 0.0)),
        ("Cool", (0.84, 0.98, 1.10), (0.0, 0.015, 0.030)),
    ]:
        rows = [f'TITLE "{title}"', "LUT_3D_SIZE 2"]
        for blue in range(2):
            for green in range(2):
                for red in range(2):
                    rgb = zip((red, green, blue), gains, lift)
                    rows.append(" ".join(f"{min(1, channel * gain + offset):.6f}"
                                         for channel, gain, offset in rgb))
        (looks / f"{title}.cube").write_text("\n".join(rows) + "\n", encoding="utf-8")


if __name__ == "__main__":
    if "--tv-only" in sys.argv[1:]:
        write_tv_clip()
    else:
        write_clip()
        write_tv_clip()
        write_cubes()
