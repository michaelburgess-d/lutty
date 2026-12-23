"""Canonical synthetic media fixtures (PNG, JPEG+EXIF, WAV, MP4, RGBA decoding) and session caches."""

from __future__ import annotations

from array import array
import atexit
import json
import math
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import threading
import wave
import zlib

_SESSION_LOCK = threading.Lock()
_SESSION_DIRS: list[Path] = []
_FAULT_LIBRARY_CACHE: dict[str, Path] = {}
_UNIFY_MEDIA_CACHE: Path | None = None
_DEPTH_AUX_JPEG_CACHE: Path | None = None
_APPLE_LOG_CLIPS_CACHE: tuple[Path, Path] | None = None

UNIFY_ORDER = ["bright.png", "clip.mp4", "dark.jpg"]
UNIFY_OPTIONS = {
    "night-vibe": {
        "style": "night-vibe",
        "draft": True,
        "fps": 24,
        "photoSeconds": 2.5,
        "maxClipSeconds": 2.5,
        "title": {"title": "Unify parity", "seconds": 1.5},
        "audio": {"soundtrack": "click-120.wav", "clipAudio": "keep"},
    },
    "before-after": {
        "style": "before-after",
        "draft": True,
        "fps": 24,
        "photoSeconds": 2,
        "maxClipSeconds": 2,
    },
    "beat-sync": {
        "style": "beat-sync",
        "draft": True,
        "fps": 24,
        "audio": {"soundtrack": "click-120.wav"},
    },
}


def _cleanup_session_dirs() -> None:
    for directory in list(_SESSION_DIRS):
        shutil.rmtree(directory, ignore_errors=True)
    _SESSION_DIRS.clear()


atexit.register(_cleanup_session_dirs)


def _make_session_dir(prefix: str) -> Path:
    directory = Path(tempfile.mkdtemp(prefix=prefix))
    _SESSION_DIRS.append(directory)
    return directory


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


def image_size(path) -> dict[str, int]:
    """Read (width, height) from a PNG or JPEG header in pure Python (no ffprobe required)."""
    data = Path(path).read_bytes()
    if data[:8] == b"\x89PNG\r\n\x1a\n" and len(data) >= 24:
        width, height = struct.unpack(">II", data[16:24])
        return {"width": width, "height": height}
    if data[:2] == b"\xff\xd8":
        offset = 2
        length = len(data)
        while offset + 4 <= length:
            while offset < length and data[offset] != 0xFF:
                offset += 1
            while offset < length and data[offset] == 0xFF:
                offset += 1
            if offset >= length:
                break
            marker = data[offset]
            offset += 1
            if marker in (0xD8, 0xD9, 0x01) or 0xD0 <= marker <= 0xD7:
                continue
            if offset + 2 > length:
                break
            seg_len = struct.unpack(">H", data[offset:offset + 2])[0]
            if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                if offset + 7 <= length:
                    height, width = struct.unpack(">HH", data[offset + 3:offset + 7])
                    return {"width": width, "height": height}
                break
            offset += seg_len
    raise ValueError(f"Unsupported or truncated image header: {path}")


def _parse_exif_from_tiff(tiff: bytes) -> dict[str, object]:
    """Extract Model (0x0110), DateTimeOriginal (0x9003), and GPS presence (0x8825) from a TIFF block."""
    out: dict[str, object] = {"hasGPS": False}
    if len(tiff) < 8:
        return out
    if tiff[:2] == b"MM":
        endian = ">"
    elif tiff[:2] == b"II":
        endian = "<"
    else:
        return out
    ifd0_offset = struct.unpack(endian + "I", tiff[4:8])[0]

    def read_ifd(offset: int) -> list[tuple[int, int, int, bytes]]:
        if offset + 2 > len(tiff):
            return []
        count = struct.unpack(endian + "H", tiff[offset:offset + 2])[0]
        entries = []
        cursor = offset + 2
        for _ in range(count):
            if cursor + 12 > len(tiff):
                break
            tag, typ, cnt = struct.unpack(endian + "HHI", tiff[cursor:cursor + 8])
            val_raw = tiff[cursor + 8:cursor + 12]
            entries.append((tag, typ, cnt, val_raw))
            cursor += 12
        return entries

    def read_ascii(cnt: int, val_raw: bytes) -> str:
        if cnt <= 4:
            raw = val_raw[:cnt]
        else:
            off = struct.unpack(endian + "I", val_raw)[0]
            raw = tiff[off:off + cnt]
        return raw.rstrip(b"\x00").decode("ascii", errors="replace")

    exif_offset = None
    for tag, typ, cnt, val_raw in read_ifd(ifd0_offset):
        if tag == 0x0110 and typ == 2:
            out["model"] = read_ascii(cnt, val_raw)
        elif tag == 0x8769 and typ == 4 and cnt >= 1:
            exif_offset = struct.unpack(endian + "I", val_raw)[0]
        elif tag == 0x8825 and typ == 4 and cnt >= 1:
            gps_off = struct.unpack(endian + "I", val_raw)[0]
            if read_ifd(gps_off):
                out["hasGPS"] = True

    if exif_offset is not None:
        for tag, typ, cnt, val_raw in read_ifd(exif_offset):
            if tag == 0x9003 and typ == 2:
                out["dateTimeOriginal"] = read_ascii(cnt, val_raw)
    return out


def _parse_jpeg_exif(data: bytes) -> dict[str, object]:
    """Scan JPEG APP1 Exif segments for Model, DateTimeOriginal, and GPS."""
    if data[:2] != b"\xff\xd8":
        return {"hasGPS": False}
    offset = 2
    length = len(data)
    while offset + 4 <= length:
        if data[offset] != 0xFF:
            break
        while offset < length and data[offset] == 0xFF:
            offset += 1
        if offset >= length:
            break
        marker = data[offset]
        offset += 1
        if marker in (0xD9, 0xDA):
            break
        if offset + 2 > length:
            break
        seg_len = struct.unpack(">H", data[offset:offset + 2])[0]
        seg_data = data[offset + 2:offset + seg_len]
        if marker == 0xE1 and seg_data.startswith(b"Exif\x00\x00"):
            return _parse_exif_from_tiff(seg_data[6:])
        offset += seg_len
    return {"hasGPS": False}


def inspect_still_metadata(paths) -> dict[str, dict[str, object]]:
    """Inspect still image dimensions, DPI, alpha, and JPEG EXIF/GPS using sips + stdlib (no swift -)."""
    path_list = [Path(p) for p in paths]
    if not path_list:
        return {}
    cmd = [
        "sips",
        "-g", "pixelWidth",
        "-g", "pixelHeight",
        "-g", "dpiWidth",
        "-g", "dpiHeight",
        "-g", "hasAlpha",
        *[str(p) for p in path_list],
    ]
    stdout = subprocess.check_output(cmd, text=True, timeout=30)
    by_path: dict[str, dict[str, object]] = {}
    current: dict[str, object] | None = None
    for raw_line in stdout.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if ":" not in line:
            current = {"hasGPS": False}
            by_path[line] = current
            continue
        key, _, value = line.partition(":")
        key = key.strip()
        value = value.strip()
        if current is None:
            continue
        if key == "pixelWidth":
            current["width"] = int(value)
        elif key == "pixelHeight":
            current["height"] = int(value)
        elif key == "dpiWidth":
            current["dpiWidth"] = float(value)
        elif key == "dpiHeight":
            current["dpiHeight"] = float(value)
        elif key == "hasAlpha":
            current["hasAlpha"] = value.lower() == "yes"

    result: dict[str, dict[str, object]] = {}
    for p in path_list:
        key_str = str(p)
        info = by_path.get(key_str) or by_path.get(str(p.resolve())) or {"hasGPS": False}
        if p.suffix.lower() in (".jpg", ".jpeg"):
            exif = _parse_jpeg_exif(p.read_bytes())
            info.update(exif)
        elif p.suffix.lower() in (".tif", ".tiff"):
            exif = _parse_exif_from_tiff(p.read_bytes())
            info.update(exif)
        result[key_str] = info
    return result


def make_noisy_jpeg(path, width=1600, height=1200):
    """Generate a deterministic high-frequency noise JPEG via FFmpeg (no swift -)."""
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", f"color=c=gray:s={width}x{height}:d=1",
            "-vf", "noise=alls=100:allf=u",
            "-frames:v", "1", "-q:v", "2", str(path),
        ],
        check=True,
        capture_output=True,
        timeout=30,
    )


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


def write_rated_photo(path, stars, date_original):
    """Write a tiny photo with the camera's stars and capture time: a TIFF for .ARW, as Sony's RAW is, otherwise a JPEG."""
    xmp = (
        '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">'
        f"<xmp:Rating>{stars}</xmp:Rating></rdf:Description></rdf:RDF></x:xmpmeta>"
    ).encode()
    path = Path(path)
    if path.suffix.lower() != ".arw":
        write_jpeg_with_exif(path, width=16, height=16, date_original=date_original)
        block = b"http://ns.adobe.com/xap/1.0/\x00" + xmp
        jpeg = path.read_bytes()
        path.write_bytes(jpeg[:2] + b"\xff\xe1" + struct.pack(">H", len(block) + 2) + block + jpeg[2:])
        return
    date = date_original.encode() + b"\x00"
    fields = 11
    exif = 8 + 2 + 12 * fields + 4
    text = exif + 2 + 12 + 4
    packet = text + len(date)
    pixels = packet + len(xmp)
    short, long, byte, ascii_ = 3, 4, 1, 2
    entries = [
        (256, long, 1, 1), (257, long, 1, 1), (258, short, 1, 8), (259, short, 1, 1), (262, short, 1, 1),
        (273, long, 1, pixels), (277, short, 1, 1), (278, long, 1, 1), (279, long, 1, 1),
        (700, byte, len(xmp), packet), (0x8769, long, 1, exif),
    ]
    assert len(entries) == fields
    ifd = struct.pack("<H", fields) + b"".join(struct.pack("<HHII", *entry) for entry in entries) + bytes(4)
    exif_ifd = struct.pack("<HHHII", 1, 0x9003, ascii_, len(date), text) + bytes(4)
    path.write_bytes(b"II*\x00" + struct.pack("<I", 8) + ifd + exif_ifd + date + xmp + b"\x80")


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


def write_click_track_wav(path, bpm=120, seconds=8.0, rate=44_100):
    """Write a mono 16-bit PCM click track using one precomputed 30 ms burst copied at each beat."""
    total = int(seconds * rate)
    samples = array("h", [0]) * total
    burst_len = int(0.03 * rate)
    burst = array(
        "h",
        (
            int(26_000 * math.exp(-offset / (0.006 * rate)) * math.sin(math.tau * 1_000 * offset / rate))
            for offset in range(burst_len)
        ),
    )
    period = 60.0 / bpm
    beat = 0
    while beat * period < seconds:
        start = int(beat * period * rate)
        end = min(start + burst_len, total)
        if end > start:
            samples[start:end] = burst[:end - start]
        beat += 1
    with wave.open(str(path), "wb") as stream:
        stream.setnchannels(1)
        stream.setsampwidth(2)
        stream.setframerate(rate)
        stream.writeframes(samples.tobytes())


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


def cached_fault_library(source: Path | None = None) -> Path:
    """Compile Scripts/cli_tests/cli_storage_faults.c once per session and return the shared .dylib path."""
    resolved_src = (source or (Path(__file__).resolve().parent / "cli_storage_faults.c")).resolve()
    key = str(resolved_src)
    with _SESSION_LOCK:
        cached = _FAULT_LIBRARY_CACHE.get(key)
        if cached is not None and cached.is_file():
            return cached
        cache_dir = _make_session_dir("lutty-fault-dylib-")
        library = cache_dir / "storage-faults.dylib"
        subprocess.run(
            ["/usr/bin/clang", "-Wall", "-Wextra", "-Werror", "-dynamiclib", str(resolved_src), "-o", str(library)],
            check=True,
            timeout=20,
            capture_output=True,
        )
        _FAULT_LIBRARY_CACHE[key] = library
        return library


def cached_unify_media() -> Path:
    """Build the shared Unify media fixture directory once per session (read-only template)."""
    global _UNIFY_MEDIA_CACHE
    with _SESSION_LOCK:
        if _UNIFY_MEDIA_CACHE is not None and _UNIFY_MEDIA_CACHE.is_dir():
            return _UNIFY_MEDIA_CACHE
        cache_dir = _make_session_dir("lutty-unify-media-")
        # bright.png in pure Python (zero ffmpeg spawn)
        write_solid_png(cache_dir / "bright.png", 640, 480, (0xF4, 0xC4, 0x30))
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=0x102040:s=480x640",
             "-frames:v", "1", "-q:v", "2", str(cache_dir / "dark.jpg")],
            check=True,
            timeout=30,
        )
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y",
             "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=3",
             "-f", "lavfi", "-i", "sine=f=440:d=3:r=48000",
             "-ac", "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
             "-shortest", str(cache_dir / "clip.mp4")],
            check=True,
            timeout=60,
        )
        write_click_track_wav(cache_dir / "click-120.wav")
        (cache_dir / "order.txt").write_text("".join(name + "\n" for name in UNIFY_ORDER))
        for name, options in UNIFY_OPTIONS.items():
            (cache_dir / f"options-{name}.json").write_text(json.dumps(options, indent=2) + "\n")
        _UNIFY_MEDIA_CACHE = cache_dir
        return cache_dir


def copy_unify_media(folder: Path) -> list[Path]:
    """Populate a per-scenario Unify fixture directory from the session-cached template."""
    template = cached_unify_media()
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    for item in template.iterdir():
        shutil.copy2(item, folder / item.name)
    return [folder / name for name in UNIFY_ORDER]


def cached_depth_aux_jpeg() -> Path:
    """Synthesize the 32x24 camera-auxiliary disparity JPEG once per session."""
    global _DEPTH_AUX_JPEG_CACHE
    with _SESSION_LOCK:
        if _DEPTH_AUX_JPEG_CACHE is not None and _DEPTH_AUX_JPEG_CACHE.is_file():
            return _DEPTH_AUX_JPEG_CACHE
        cache_dir = _make_session_dir("lutty-depth-aux-")
        aux_jpg = cache_dir / "depth-camera-aux.jpg"
        aux_script = """
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
let outPath = CommandLine.arguments[1]
let w = 32, h = 24
var rgba = [UInt8](repeating: 0, count: w * h * 4)
for i in 0..<(w * h) { rgba[i*4] = 80; rgba[i*4+1] = 140; rgba[i*4+2] = 200; rgba[i*4+3] = 255 }
let provider = CGDataProvider(data: Data(rgba) as CFData)!
let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
let url = URL(fileURLWithPath: outPath)
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
var disp = [Float](repeating: 0.2, count: w * h)
for y in 0..<h { for x in 0..<(w / 2) { disp[y * w + x] = 3.0 } }
let data = disp.withUnsafeBytes { Data($0) }
let aux: [CFString: Any] = [
    kCGImageAuxiliaryDataInfoData: data,
    kCGImageAuxiliaryDataInfoDataDescription: [
        kCGImagePropertyWidth: w, kCGImagePropertyHeight: h,
        kCGImagePropertyBytesPerRow: w * MemoryLayout<Float>.stride,
        kCGImagePropertyPixelFormat: kCVPixelFormatType_DisparityFloat32,
    ] as [CFString: Any],
]
CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeDisparity, aux as CFDictionary)
guard CGImageDestinationFinalize(dest) else { exit(1) }
"""
        proc = subprocess.run(["swift", "-", str(aux_jpg)], input=aux_script, text=True, capture_output=True, timeout=60)
        assert proc.returncode == 0 and aux_jpg.is_file(), f"Failed to synthesize aux JPEG: {proc.stderr}"
        _DEPTH_AUX_JPEG_CACHE = aux_jpg
        return aux_jpg


def cached_apple_log_clips(root_dir: Path | None = None) -> tuple[Path, Path]:
    """Compile make-apple-log-clip.swift and generate tagged/plain clips once per session."""
    global _APPLE_LOG_CLIPS_CACHE
    with _SESSION_LOCK:
        if _APPLE_LOG_CLIPS_CACHE is not None and all(p.is_file() for p in _APPLE_LOG_CLIPS_CACHE):
            return _APPLE_LOG_CLIPS_CACHE
        repo_root = root_dir or Path(__file__).resolve().parents[2]
        cache_dir = _make_session_dir("lutty-apple-log-")
        tool = cache_dir / "make-apple-log-clip"
        subprocess.run(
            ["xcrun", "swiftc", "-parse-as-library", str(Path(__file__).resolve().parent / "make-apple-log-clip.swift"),
             "-o", str(tool)],
            check=True,
            timeout=180,
            capture_output=True,
        )
        tagged = cache_dir / "tagged.mov"
        plain = cache_dir / "plain.mov"
        subprocess.run([str(tool), str(tagged), "tagged"], check=True, timeout=60, capture_output=True)
        subprocess.run([str(tool), str(plain), "plain"], check=True, timeout=60, capture_output=True)
        _APPLE_LOG_CLIPS_CACHE = (tagged, plain)
        return _APPLE_LOG_CLIPS_CACHE
