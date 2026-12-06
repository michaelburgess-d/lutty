"""Canonical synthetic media fixtures (PNG, JPEG+EXIF, WAV, MP4, RGBA decoding)."""

import math
from pathlib import Path
import struct
import subprocess
import zlib


def _png_chunk(tag, payload):
    crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)


def encode_png_bytes(width, height, rows, *, color_type=2, level=None):
    """Encode raw scanline rows (without filter prefix bytes) into a PNG byte string."""
    raw = b"".join(b"\x00" + bytes(row) for row in rows)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    idat = zlib.compress(raw) if level is None else zlib.compress(raw, level=level)
    return b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")


def write_solid_png(path, width, height, rgb):
    """Write an 8-bit RGB PNG filled with a single (r, g, b) tuple."""
    row = bytes(rgb) * width
    Path(path).write_bytes(encode_png_bytes(width, height, [row] * height, color_type=2))


def tiny_png(path, rgb=(96, 128, 160), width=64, height=36):
    """Write a small solid RGB PNG (default 64x36)."""
    write_solid_png(path, width, height, rgb)


def write_solid_gray_png(path, width, height, value=128):
    """Write an 8-bit RGB PNG filled with a uniform gray level."""
    write_solid_png(path, width, height, (value, value, value))


def write_solid_rgba_png(path, width, height, rgba, *, level=None):
    """Write an 8-bit RGBA PNG filled with a single (r, g, b, a) tuple."""
    row = bytes(rgba) * width
    Path(path).write_bytes(encode_png_bytes(width, height, [row] * height, color_type=6, level=level))


def write_png(path, width, height, pixels, *, rgba=False, level=None):
    """Write an 8-bit RGB or RGBA PNG from a constant color tuple or pixel_fn(x, y)."""
    if callable(pixels):
        rows = []
        color_type = 6 if rgba else 2
        detected_rgba = rgba
        for y in range(height):
            row = bytearray()
            for x in range(width):
                px = pixels(x, y)
                if len(px) == 4:
                    detected_rgba = True
                    row.extend(px)
                elif rgba:
                    row.extend((px[0], px[1], px[2], 255))
                else:
                    row.extend(px)
            rows.append(bytes(row))
        if detected_rgba:
            color_type = 6
        Path(path).write_bytes(encode_png_bytes(width, height, rows, color_type=color_type, level=level))
        return

    color = tuple(pixels)
    if len(color) == 4:
        write_solid_rgba_png(path, width, height, color, level=level)
    elif rgba:
        write_solid_rgba_png(path, width, height, (color[0], color[1], color[2], 255), level=level)
    else:
        row = bytes(color) * width
        Path(path).write_bytes(encode_png_bytes(width, height, [row] * height, color_type=2, level=level))


def write_alpha_cutout_ring_png(path, size=128, inner_frac=0.76, outer_frac=0.98):
    """Write a square RGBA PNG with an opaque red circular ring over a transparent background."""
    center = size * 0.5
    half = size * 0.5
    inner_r = half * inner_frac
    outer_r = half * outer_frac
    rows = []
    for y in range(size):
        row = bytearray(size * 4)
        dy = (y + 0.5) - center
        for x in range(size):
            dx = (x + 0.5) - center
            dist = (dx * dx + dy * dy) ** 0.5
            if inner_r <= dist <= outer_r:
                i = x * 4
                row[i:i + 4] = bytes((255, 0, 0, 255))
        rows.append(bytes(row))
    Path(path).write_bytes(encode_png_bytes(size, size, rows, color_type=6))


def dms_rationals(degrees):
    """Encode decimal degrees as three big-endian EXIF RATIONAL pairs (deg, min, sec)."""
    total_micro_sec = round(abs(degrees) * 3600 * 1_000_000)
    deg, rem = divmod(total_micro_sec, 3600 * 1_000_000)
    minutes, micro_sec = divmod(rem, 60 * 1_000_000)
    return struct.pack(">IIIIII", deg, 1, minutes, 1, micro_sec, 1_000_000)


def write_jpeg_with_exif(
    path,
    width=160,
    height=90,
    date_original=None,
    offset_original=None,
    latitude=None,
    longitude=None,
    *,
    make=None,
    model=None,
):
    """Write a minimal valid solid-gray JPEG with optional EXIF Make, Model, DateTimeOriginal, OffsetTimeOriginal, and GPS."""
    mcus = ((width + 7) // 8) * ((height + 7) // 8)
    scan_bits = mcus * 2
    scan_bytes = (scan_bits + 7) // 8
    scan = bytearray(scan_bytes)
    pad_bits = scan_bytes * 8 - scan_bits
    if pad_bits:
        scan[-1] = (1 << pad_bits) - 1
    body = (
        bytes.fromhex("ffdb004300" + "08" * 64)
        + bytes.fromhex("ffc0000b08") + struct.pack(">HH", height, width) + bytes.fromhex("01011100")
        + bytes.fromhex("ffc40014000100000000000000000000000000000000")
        + bytes.fromhex("ffc40014100100000000000000000000000000000000")
        + bytes.fromhex("ffda0008010100003f00") + bytes(scan) + bytes.fromhex("ffd9")
    )

    ifd0_ascii = []
    if make is not None:
        ifd0_ascii.append((0x010F, make.encode("ascii") + b"\x00"))
    if model is not None:
        ifd0_ascii.append((0x0110, model.encode("ascii") + b"\x00"))
    has_exif = date_original is not None or offset_original is not None
    has_gps = latitude is not None and longitude is not None
    ifd0_count = len(ifd0_ascii) + int(has_exif) + int(has_gps)

    app1 = b""
    if ifd0_count:
        header = b"MM\x00\x2a" + struct.pack(">I", 8)
        ifd0_size = 2 + 12 * ifd0_count + 4
        cursor = 8 + ifd0_size
        ifd0_entries = bytearray()
        sub_blocks = bytearray()

        for tag_id, raw in ifd0_ascii:
            if len(raw) <= 4:
                ifd0_entries += struct.pack(">HHI", tag_id, 2, len(raw)) + raw.ljust(4, b"\x00")
            else:
                ifd0_entries += struct.pack(">HHII", tag_id, 2, len(raw), cursor)
                sub_blocks += raw
                cursor += len(raw)
                if len(raw) % 2 == 1:
                    sub_blocks += b"\x00"
                    cursor += 1

        if has_exif:
            exif_offset = cursor
            ifd0_entries += struct.pack(">HHII", 0x8769, 4, 1, exif_offset)
            exif_items = []
            if date_original is not None:
                exif_items.append((0x9003, date_original.encode("ascii") + b"\x00"))
            if offset_original is not None:
                exif_items.append((0x9011, offset_original.encode("ascii") + b"\x00"))
            exif_data_offset = exif_offset + 2 + 12 * len(exif_items) + 4
            exif_entries = bytearray()
            exif_extra = bytearray()
            for tag_id, raw in exif_items:
                if len(raw) <= 4:
                    exif_entries += struct.pack(">HHI", tag_id, 2, len(raw)) + raw.ljust(4, b"\x00")
                else:
                    exif_entries += struct.pack(">HHII", tag_id, 2, len(raw), exif_data_offset + len(exif_extra))
                    exif_extra += raw
                    if len(exif_extra) % 2 == 1:
                        exif_extra += b"\x00"
            block = (
                struct.pack(">H", len(exif_items))
                + bytes(exif_entries)
                + struct.pack(">I", 0)
                + bytes(exif_extra)
            )
            sub_blocks += block
            cursor += len(block)

        if has_gps:
            gps_offset = cursor
            ifd0_entries += struct.pack(">HHII", 0x8825, 4, 1, gps_offset)
            lat_ref = b"S\x00\x00\x00" if latitude < 0 else b"N\x00\x00\x00"
            lon_ref = b"W\x00\x00\x00" if longitude < 0 else b"E\x00\x00\x00"
            gps_data_offset = gps_offset + 2 + 12 * 4 + 4
            block = (
                struct.pack(">H", 4)
                + struct.pack(">HHI", 0x0001, 2, 2) + lat_ref
                + struct.pack(">HHII", 0x0002, 5, 3, gps_data_offset)
                + struct.pack(">HHI", 0x0003, 2, 2) + lon_ref
                + struct.pack(">HHII", 0x0004, 5, 3, gps_data_offset + 24)
                + struct.pack(">I", 0)
                + dms_rationals(latitude)
                + dms_rationals(longitude)
            )
            sub_blocks += block
            cursor += len(block)

        tiff = header + struct.pack(">H", ifd0_count) + bytes(ifd0_entries) + struct.pack(">I", 0) + bytes(sub_blocks)
        payload = b"Exif\x00\x00" + tiff
        assert len(payload) + 2 <= 0xFFFF
        app1 = b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload

    Path(path).write_bytes(b"\xff\xd8" + app1 + body)


def write_jpeg_with_gps(path, latitude=None, longitude=None):
    """Write a minimal valid 1x1 JPEG with optional EXIF APP1 GPS tags readable by ImageIO."""
    write_jpeg_with_exif(path, width=1, height=1, latitude=latitude, longitude=longitude)


def write_jpeg_with_camera(path, make=None, model=None):
    """Write a minimal valid 1x1 JPEG with optional EXIF APP1 Make/Model tags readable by ImageIO."""
    write_jpeg_with_exif(path, width=1, height=1, make=make, model=model)


def write_tone_wav(path, duration=0.8, freq=440.0, sample_rate=48000):
    """Write a 32-bit float mono sine-wave WAV file."""
    count = int(duration * sample_rate)
    samples = [0.2 * math.sin(2.0 * math.pi * freq * i / sample_rate) for i in range(count)]
    pcm = struct.pack(f"<{count}f", *samples)
    riff_size = 36 + len(pcm)
    wav = (
        b"RIFF" + struct.pack("<I", riff_size) + b"WAVE"
        + b"fmt " + struct.pack("<IHHIIHH", 16, 3, 1, sample_rate, sample_rate * 4, 4, 32)
        + b"data" + struct.pack("<I", len(pcm)) + pcm
    )
    Path(path).write_bytes(wav)


def make_video(path, color_hex, duration=0.8, with_audio=False, size="64x36", fps=24):
    """Generate a tiny solid-color H.264 MP4 clip with optional AAC sine-wave audio."""
    cmd = [
        "ffmpeg", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", f"color=c={color_hex}:s={size}:r={fps}:d={duration}",
    ]
    if with_audio:
        cmd += [
            "-f", "lavfi", "-i", f"sine=frequency=520:sample_rate=48000:duration={duration}",
            "-map", "0:v", "-map", "1:a",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-shortest", str(path),
        ]
    else:
        cmd += [
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            str(path),
        ]
    subprocess.run(cmd, check=True, timeout=30)


def decode_rgba_pixels(path, width, height):
    """Decode an image file to raw RGBA bytes via ffmpeg and verify exact byte count."""
    raw = subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(path), "-f", "rawvideo", "-pix_fmt", "rgba", "-"],
        timeout=30,
    )
    assert len(raw) == width * height * 4, (len(raw), width, height)
    return raw
