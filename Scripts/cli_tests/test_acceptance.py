"""Consolidated CLI acceptance scenarios (deduplicated from legacy Scripts/cli_acceptance.py)."""

from __future__ import annotations

from array import array
from concurrent.futures import ThreadPoolExecutor
from fractions import Fraction
from json import dumps, loads
from math import cos, tau
import os
from pathlib import Path
import shutil
import subprocess
from uuid import uuid4

from .fixtures import (
    cached_apple_log_clips,
    encode_png_bytes,
    tiny_png,
    write_solid_png,
)
from .harness import CHART, CLI, COOL, PHOTO, ROOT, WARM, digest, probe, register_scenario, scenario, setup

PRESETS = {
    "instagram-feed": ("mp4", "h264", (1080, 1350)),
    "high-def-video": ("mov", "prores", (640, 360)),
    "custom": ("mp4", "hevc", (480, 270)),
}

SOAK_PRESETS = {
    "youtube-4k": ("mp4", "hevc", (3840, 2160)),
}

_NAMED_RGB = {
    "blue": (0, 0, 255),
    "red": (255, 0, 0),
    "orange": (255, 165, 0),
    "gray": (128, 128, 128),
    "white": (255, 255, 255),
    "black": (0, 0, 0),
}


def flat_fixture(path, color="blue", video=False):
    path = Path(path)
    if not video:
        write_solid_png(path, 320, 180, _NAMED_RGB.get(color, (0, 0, 255)))
        return
    command = [
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", f"color=c={color}:s=320x180:r=24",
        "-t", "3", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(path),
    ]
    subprocess.run(command, check=True, timeout=20)


def solid_color_fixture(path, *encoding):
    path = Path(path)
    if path.suffix.lower() == ".png":
        write_solid_png(path, 160, 96, (0x80, 0x50, 0x30))
        return
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=0x805030:s=160x96:r=12", *encoding, str(path)],
        check=True,
        timeout=15,
    )


def sampled_colors(path, *points):
    info = probe(path)
    width, height = info["width"], info["height"]
    frame = subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(path), "-frames:v", "1",
         "-pix_fmt", "rgb24", "-threads", "1", "-f", "rawvideo", "-"],
        timeout=15,
    )
    assert len(frame) == width * height * 3
    colors = []
    for x, y in points:
        index = 3 * (int((1 - y) * height) * width + int(x * width))
        colors.append(tuple(frame[index:index + 3]))
    return colors


def rgb_frame(path, seconds=None):
    command = ["ffmpeg", "-v", "error"]
    if seconds is not None:
        command += ["-ss", str(seconds)]
    return subprocess.check_output(
        [*command, "-i", str(path), "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
        timeout=20,
    )


def tone_power(samples, frequency):
    coefficient = 2 * cos(tau * frequency / 48000)
    previous = earlier = 0
    for sample in samples:
        current = sample + coefficient * previous - earlier
        previous, earlier = current, previous
    return previous ** 2 + earlier ** 2 - coefficient * previous * earlier


@scenario(name="bundled-model-inventory", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("models", "contract"), legacy_suite="extension")
def bundled_model_inventory(cli, root):
    isolated_env = {"LUTTY_BUNDLED_MODELS_DIR": "none"}
    not_found = ("E_MODEL_NOT_FOUND", 1)
    result = cli.call("models", "list", "--status", "bundled", without_workspace=True, env_overrides=isolated_env)
    [rnnoise] = result["models"]
    assert rnnoise["id"] == "rnnoise" and rnnoise["available"], rnnoise
    cli.call("models", "verify", "rnnoise", without_workspace=True, env_overrides=isolated_env)
    cli.call("models", "verify", "missing-model", expected=not_found, without_workspace=True, env_overrides=isolated_env)

    standalone = root / "lutty-cli"
    shutil.copy2(cli.binary, standalone)
    CLI(standalone, root / "unused.json").call(
        "models", "verify", "rnnoise", expected=("E_MODEL_MISSING", 1),
        without_workspace=True, env_overrides=isolated_env,
    )


@scenario(name="workspace-misc-contracts", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("workspace",), legacy_suite="extension")
def workspace_misc_contracts(cli, root):
    """Consolidated recents, folder defaults, actual zoom, gamut3 input, and redacted debug info."""
    setup(cli)
    # Recents
    assert cli.call("workspace", "recent")[0]["path"] == str(CHART.parent)
    # Actual zoom
    assert cli.call("view", "zoom", "actual")["zoomMode"] == "actual"
    assert cli.call("view", "zoom", "toggle")["zoomMode"] == "fit"
    # Sony Gamut3
    assert cli.call("grade", "input", "slog3-gamut3")["input"] == "slog3Gamut3"
    # Redacted debug info
    debug_file = root / "debug.json"
    result = cli.call("debug", "info", debug_file)
    assert Path(result["output"]) == debug_file and debug_file.is_file()
    assert str(PHOTO) not in debug_file.read_text()
    # Folder defaults inherited by newly added clip
    cli.call("workspace", "defaults", "--input", "slog3-cine", "--auto", "tone")
    source = root / "later.mp4"
    shutil.copy(CHART, source)
    cli.call("media", "add", source)
    assert cli.call("grade", "show", "--file", source)["auto"] == "tone"
    assert cli.call("grade", "show", "--file", source)["input"] == "slog3Cine"


@scenario(name="missing-file-relink", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("workspace",), legacy_suite="extension")
def relink(cli, root):
    cli.call("workspace", "init")
    original = root / "original.ARW"
    replacement = root / "replacement.ARW"
    shutil.copy(PHOTO, original)
    cli.call("media", "add", original)
    cli.call("picture", "crop", "--aspect", "4:5")
    cli.call("picture", "set", '{"warmth":0.32}')
    cli.call("history", "undo", "--scope", "styles")
    original.rename(replacement)
    assert cli.call("media", "info")["missing"]
    cli.call("workspace", "relink", original, replacement)
    assert cli.call("grade", "show", "--file", replacement)["crop"] == "4:5"
    assert not cli.call("media", "info", replacement)["missing"]
    assert cli.call("history", "list")["redo"][0]["files"] == [str(replacement)]
    cli.call("history", "redo")
    assert cli.call("picture", "show", "--file", replacement)["picture"]["warmth"] == 0.32
    cli.call("history", "undo")
    assert cli.call("picture", "show", "--file", replacement)["picture"]["warmth"] == 0
    assert cli.call("grade", "show", "--file", replacement)["crop"] == "4:5"
    # Relinked to another file instead, there is nothing left to redo that names the first one.
    cli.call("history", "undo")
    other = root / "other.ARW"
    shutil.copy(replacement, other)
    cli.call("workspace", "relink", original, other)
    assert cli.call("history", "list")["redo"] == []


@scenario(name="embedded-poster-and-video-poster", tier="full", needs_samples=True, needs_ffprobe=True, tags=("media",), legacy_suite="extension")
def poster(cli, root):
    setup(cli)
    for media_item in (PHOTO, CHART):
        png = root / f"{media_item.stem}.png"
        cli.call("media", "poster", png, "--file", media_item, "--long-edge", 160)
        info = probe(png)
        assert max(info["width"], info["height"]) == 160


@scenario(name="capture-metadata-info", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("media",), legacy_suite="extension")
def capture_metadata_info(cli, root):
    clip = root / "camera.mov"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=gray:s=64x36:r=12",
        "-frames:v", "6", "-c:v", "libx264",
        "-metadata", "creation_time=2026-01-23T23:59:59-08:30", str(clip),
    ], check=True, timeout=15)
    cli.call("workspace", "init")
    cli.call("media", "add", clip)
    info = cli.call("media", "info", clip)
    assert info["captured"].startswith("2026-01-24T08:29:59"), info
    assert "utcOffset" not in info, info
    assert info["captureTimeAssumesLocalZone"] is False, info
    assert (info["width"], info["height"], info["orientation"]) == (64, 36, "landscape"), info
    assert info["audioTracks"] == [] and info["bytes"] == clip.stat().st_size, info
    assert info["format"]["container"] == "mov", info
    assert info["flags"] == ["too-short"] and info["mark"] == "unmarked", info


@scenario(name="capture-metadata-order", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("media",), legacy_suite="extension")
def capture_metadata_order(cli, root):
    clips = [root / "z-early.mov", root / "a-late.mov"]
    for clip, timestamp, frames in zip(clips, ["2026-01-01T12:00:00Z", "2026-01-03T12:00:00Z"], [6, 12]):
        subprocess.run([
            "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=gray:s=64x36:r=12",
            "-frames:v", str(frames), "-c:v", "libx264", "-metadata", f"creation_time={timestamp}", str(clip),
        ], check=True, timeout=15)
    still = root / "undated.png"
    flat_fixture(still)
    cli.call("workspace", "init")
    cli.call("media", "add", *clips, still)
    receipt = cli.call("media", "list", "--sort", "captured", "--group", "day")
    assert [item["name"] for item in receipt["items"]] == [clip.name for clip in clips] + [still.name], receipt
    assert [group["count"] for group in receipt["groups"]] == [1, 1, 1], receipt
    assert receipt["groups"][-1]["title"] == "Undated", receipt
    duration_order = cli.call("media", "list", "--sort", "duration")
    assert [item["name"] for item in duration_order["items"]] == [clips[1].name, clips[0].name, still.name]
    longer = cli.call("media", "list", "--orientation", "landscape", "--min-seconds", 0.75, "--group", "day")
    assert [item["name"] for item in longer["items"]] == [clips[1].name], longer
    assert len(longer["groups"]) == 1 and longer["groups"][0]["count"] == 1, longer
    assert cli.call("media", "list", "--has-audio")["count"] == 0
    flagged = cli.call("media", "list", "--flag", "too-short", "--group", "day")
    assert [item["name"] for item in flagged["items"]] == [clips[0].name], flagged
    assert len(flagged["groups"]) == 1 and flagged["groups"][0]["count"] == 1, flagged
    assert cli.call("media", "info", clips[1])["flags"] == []
    assert cli.call("media", "info", still)["flags"] == []
    assert cli.call("media", "list", "--flag", "too-short", "--min-seconds", 1)["count"] == 0
    cli.call("media", "list", "--flag", "unknown", expected=("E_USAGE", 2))
    cli.call("media", "list", "--min-seconds", 2, "--max-seconds", 1, expected=("E_USAGE", 2))
    default_order = cli.call("media", "list")
    assert [item["name"] for item in default_order["items"]] == [clips[1].name, still.name, clips[0].name]


@scenario(name="shared-capture-analysis-cache", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("media", "cache"), legacy_suite="extension")
def shared_capture_analysis_cache(cli, root):
    files = [root / "first.png", root / "second.png"]
    for file in files:
        tiny_png(file)
    workspaces = [CLI(cli.binary, root / f"catalog-{index}.json") for index in range(2)]
    for workspace in workspaces:
        workspace.call("workspace", "init")
        workspace.call("media", "add", *files)
    with ThreadPoolExecutor(max_workers=2) as pool:
        first, second = pool.map(lambda ws: ws.call("media", "list", "--sort", "captured"), workspaces)
    assert first["items"] == second["items"], (first, second)
    scope = ("--feature", "media.metadata")
    status = cli.call("analysis", "status", *scope, without_workspace=True)
    assert status["enabled"] and status["stats"]["entries"] == len(files), status
    cleared = cli.call("analysis", "clear", *scope, without_workspace=True)
    assert cleared["removed"] == len(files), cleared
    assert cli.call("analysis", "status", without_workspace=True)["stats"]["entries"] == 0
    disabled = cli.call("analysis", "status", without_workspace=True, env_overrides={"LUTTY_ANALYSIS_CACHE_DIR": "off"})
    assert disabled["enabled"] is False, disabled


@scenario(name="style-formats", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("looks",), legacy_suite="extension")
def style_formats(cli, root):
    """Consolidated 1D cube, 3DL, Hald PNG, Lightroom XMP, RawTherapee PP3, and darktable dtstyle import & preview."""
    setup(cli)
    hald_png = root / "identity.png"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "haldclutsrc=level=2", "-frames:v", "1", str(hald_png)],
        check=True, timeout=15,
    )
    cases = [
        ("cube", "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n", "ready", False),
        ("3dl", "0 1023\n" + "".join(f"{r} {g} {b}\n" for r in (0, 4095) for g in (0, 4095) for b in (0, 4095)), "ready", False),
        ("png", hald_png.read_bytes(), "ready", True),
        ("xmp", '<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
                'xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+1.00"/>', "partial", False),
        ("pp3", "[Exposure]\nCompensation=1.0\n", "partial", False),
        ("dtstyle", "<darktable_style version='1.0'><info><name>Fixture</name></info><style>"
                    "<plugin><operation>exposure</operation><enabled>1</enabled><modversion>6</modversion>"
                    "<op_params>00000000000000000000803f000000000000000000000000</op_params>"
                    "</plugin></style></darktable_style>", "partial", False),
    ]
    for extension, content, expected, binary in cases:
        path = root / f"fixture.{extension}"
        if binary:
            path.write_bytes(content)
        else:
            path.write_text(content)
        look = cli.call("look", "import", path)[0]
        assert look["status"] == expected, (extension, look)
        cli.call("look", "select", path)
        assert cli.call("grade", "show")["look"] == str(path)
        png = root / f"{extension}.png"
        cli.call("look", "preview", path, png, "--long-edge", 160)
        assert probe(png)["width"] == 160


@scenario(name="technical-lut", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("looks",), legacy_suite="extension")
def technical_lut(cli, root):
    setup(cli)
    fixture = root / "Technical-SLog3-to-709.cube"
    values = ("0 0 0", "1 0 0", "0 1 0", "1 1 0", "0 0 1", "1 0 1", "0 1 1", "1 1 1")
    fixture.write_text("LUT_3D_SIZE 2\n" + "\n".join(values) + "\n")
    cli.call("look", "import", fixture, "--role", "input", "--gamut", "slog3-cine")
    cli.call("grade", "input", "slog3-cine", "--lut", fixture)
    cli.call("look", "select", "Warm")
    grade = cli.call("grade", "show")
    assert grade["inputLut"] == str(fixture) and grade["look"] == str(WARM)


@scenario(name="explicit-hdr-input", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("grading",), legacy_suite="extension")
def explicit_hdr_input(cli, root):
    clip = root / "reference-white.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=0xbfbfbf:s=64x36:r=12",
        "-frames:v", "6", "-c:v", "libx264", "-pix_fmt", "yuv420p",
        "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", str(clip),
    ], check=True, timeout=15)
    still = root / "still.png"
    flat_fixture(still)
    cli.call("workspace", "init")
    cli.call("media", "add", clip, still)
    display = root / "display.png"
    cli.call("frame", clip, display, "--input", "display", without_workspace=True)
    [display_rgb] = sampled_colors(display, (0.5, 0.5))
    usage = ("E_USAGE", 2)
    for profile in ("hlg", "pq"):
        cli.call("media", "select", clip)
        assert cli.call("grade", "input", profile)["input"] == profile
        assert cli.call("grade", "show", "--file", clip)["input"] == profile
        cli.call("grade", "input", profile, "--rendering", "neutral", expected=usage)
        cli.call("grade", "input", profile, "--lut", WARM, expected=usage)
        cli.call("media", "select", still)
        cli.call("grade", "input", profile, expected=usage)
        hdr = root / f"{profile}.png"
        cli.call("frame", clip, hdr, "--input", profile, without_workspace=True)
        [hdr_rgb] = sampled_colors(hdr, (0.5, 0.5))
        assert min(hdr_rgb) > max(display_rgb) + 12, (profile, display_rgb, hdr_rgb)


@scenario(name="auto-modes-and-analysis", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("grading",), legacy_suite="extension")
def auto_modes_and_analysis(cli, root):
    setup(cli)
    for mode in ("default", "auto", "color", "tone"):
        assert cli.call("grade", "auto", mode)["auto"] == mode
    analysis = cli.call("grade", "analyze")
    assert analysis["scope"] == "clip" and 1 <= analysis["sampleCount"] <= 5
    assert -2 <= analysis["exposureStops"] <= 2 and len(analysis["whiteBalanceGains"]) == 3
    cli.call("transport", "seek", 2)
    assert cli.call("grade", "analyze") == analysis
    cli.call("media", "select", PHOTO)
    still_analysis = cli.call("grade", "analyze", "--file", PHOTO)
    assert still_analysis["scope"] == "still" and still_analysis["sampleCount"] == 1


@scenario(name="stock-looks", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("looks",), legacy_suite="extension")
def stock_looks(cli, root):
    setup(cli)
    for name in ("rich-contrast", "warm", "mono"):
        cli.call("look", "select", name)
        assert cli.call("grade", "show")["look"] == name
        image = root / f"{name}.png"
        cli.call("look", "preview", name, image)
        assert image.is_file()


@scenario(name="live-look-thumbnails", tier="full", needs_samples=True, needs_ffprobe=True, tags=("looks",), legacy_suite="extension")
def thumbnails(cli, root):
    setup(cli)
    directory = root / "thumbs"
    first = cli.call("look", "thumbnails", directory, "--time", 1, "--long-edge", 160)
    warm = next(Path(item["output"]) for item in first["items"] if item["look"] == str(WARM))
    cool = next(Path(item["output"]) for item in first["items"] if item["look"] == str(COOL))
    assert probe(warm)["width"] == 160 and digest(warm) != digest(cool)
    later = cli.call("look", "thumbnails", root / "later", "--time", 3, "--long-edge", 160)
    warm_later = next(Path(item["output"]) for item in later["items"] if item["look"] == str(WARM))
    assert digest(warm) != digest(warm_later)


@scenario(name="crop-and-nudge", tier="full", needs_samples=True, needs_ffprobe=True, tags=("grading",), legacy_suite="extension")
def crop_and_nudge(cli, root):
    setup(cli)
    result = cli.call("picture", "crop", "--aspect", "free", "--rect", "0.25,0.25,0.5,0.5")
    assert result["rectangle"] == [0.25, 0.25, 0.5, 0.5]
    image = root / "cropped.png"
    cli.call("look", "compare", "creative", image)
    assert (probe(image)["width"], probe(image)["height"]) == (320, 180)

    cli.call("picture", "crop", "--aspect", "1:1")
    before = [140 / 640, 0, 360 / 640, 1]
    moved = cli.call("picture", "nudge", "whole", "--dx", 10, "--dy", 0)["rectangle"]
    assert abs(moved[0] - before[0] - 10 / 640) < 0.0001 and moved[1:] == before[1:]

    for name, width, height in (("1:1", 360, 360), ("2:3", 240, 360), ("2:1", 640, 320), ("2.39:1", 640, 267)):
        assert cli.call("picture", "crop", "--aspect", name)["crop"] == name
        output = root / f"{width}x{height}.png"
        frame = cli.call("look", "compare", "normalized", output)
        assert (frame["width"], frame["height"]) == (width, height)


@scenario(name="edit-picture", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("grading",), legacy_suite="extension")
def edit_picture(cli, root):
    cli.call("workspace", "init")
    source = root / "color.png"
    solid_color_fixture(source)
    cli.call("media", "add", source)
    cli.call("grade", "auto", "off")
    before = root / "before.png"
    cli.call("view", "render", before, "--width", 160, "--height", 96)

    # One picked colour and the brightness curve, each undone again.
    plain = cli.call("picture", "show")["picture"]
    cli.call("picture", "colour", "add", "--at", "0.5,0.5", "--saturation", -1)
    [colour] = cli.call("picture", "colour", "list")["colours"]
    changed = root / "colour.png"
    cli.call("view", "render", changed, "--width", 160, "--height", 96)
    [grey] = sampled_colors(changed, (0.5, 0.5))
    assert max(grey) - min(grey) <= 4, grey
    cli.call("picture", "colour", "add", "--colour", "#808080", expected=("E_COLOUR", 1))
    cli.call("picture", "colour", "remove", colour["id"])
    cli.call("picture", "curve", "0,0 0.4,0.7 1,1")
    changed = root / "curve.png"
    cli.call("view", "render", changed, "--width", 160, "--height", 96)
    assert sum(sampled_colors(changed, (0.5, 0.5))[0]) > sum(sampled_colors(before, (0.5, 0.5))[0]) + 60
    cli.call("picture", "curve", "reset")
    assert cli.call("picture", "show")["picture"] == plain

    initial = {"exposure": 1, "contrast": 0.05, "brilliance": 0.1, "noiseReduction": 0.15}
    [edit] = cli.call("edit", "recipe", dumps({"picture": initial}))["edits"]
    assert all(edit["picture"][key] == value for key, value in initial.items())
    cli.call("edit", "recipe", dumps({"picture": {"saturation": -1}}))
    settings = cli.call("grade", "show")["picture"]
    assert settings["saturation"] == -1 and all(settings[key] == value for key, value in initial.items())

    after = root / "after.png"
    cli.call("view", "render", after, "--width", 160, "--height", 96)
    [original] = sampled_colors(before, (0.5, 0.5))
    [adjusted] = sampled_colors(after, (0.5, 0.5))
    assert max(original) - min(original) > 35
    assert max(adjusted) - min(adjusted) <= 2 and sum(adjusted) > sum(original) + 60, (original, adjusted)
    [job] = cli.call("export", "run", root / "out", "--preset", "custom")["jobs"]
    assert job["status"] == "done", job
    [exported] = sampled_colors(job["output"], (0.5, 0.5))
    assert max(abs(actual - expected) for actual, expected in zip(exported, adjusted)) <= 5

    other = root / "second.png"
    other.write_bytes(source.read_bytes())
    cli.call("media", "add", other)
    cli.call("media", "select", source)
    cli.call("picture", "crop", "--rect", "0.1,0.1,0.8,0.8")
    existing = cli.call("grade", "show")
    baseline = digest(cli.workspace)
    lock = Path(str(cli.workspace) + ".lock")
    lock.unlink(missing_ok=True)
    assert cli.call("picture", "show")["picture"] == settings
    preview = cli.call("picture", "set", dumps({"warmth": 0.55}), "--scope", "all", "--dry-run")
    assert preview["dryRun"] and len(preview["edits"]) == 2
    assert all(row["picture"]["warmth"] == 0.55 for row in preview["edits"])
    assert digest(cli.workspace) == baseline and not lock.exists()
    cli.call("picture", "set", '{"unrecognised":0.5}', "--scope", "all", expected=("E_USAGE", 2))
    assert digest(cli.workspace) == baseline

    cli.call("picture", "set", dumps(settings), "--file", other)
    assert cli.call("picture", "show", "--file", other)["picture"] == settings
    cli.call("picture", "set", '{"warmth":0.55}')
    assert cli.call("picture", "show")["picture"] == dict(settings, warmth=0.55)
    cli.call("picture", "reset")
    reset = cli.call("grade", "show")
    assert reset["rectangle"] == existing["rectangle"] and reset["auto"] == existing["auto"]
    assert all(value == 0 for value in cli.call("picture", "show")["picture"].values())

    # Check Exposure: detail that an edit lost has a fix that works, and white that is in the file has none.
    def grey_fixture(name, level):
        path = root / name
        row = b"".join(bytes([level(x)] * 3) for x in range(64))
        subprocess.run(["ffmpeg", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "64x36", "-i", "-",
                        "-frames:v", "1", str(path)], input=row * 36, check=True, timeout=15)
        cli.call("media", "add", path)
        cli.call("media", "select", path)
        cli.call("grade", "auto", "off")
        return path

    sky = grey_fixture("sky.png", lambda x: 128 if x < 40 else 238 + (x - 40) * 13 // 23)
    assert "side" not in cli.call("picture", "check")["check"]
    cli.call("picture", "set", dumps({"highlights": 1, "contrast": 1}))
    saved = digest(cli.workspace)
    lost = cli.call("picture", "check")
    assert lost["check"]["side"] == "bright" and lost["check"]["lostBeforeEdit"] is False, lost
    assert lost["check"]["fix"]["control"] == "highlights" and "Highlights" in lost["summary"], lost
    assert digest(cli.workspace) == saved
    cli.call("picture", "check", "--time", 1, expected=("E_USAGE", 2))
    cli.call("picture", "set", dumps({"highlights": lost["check"]["fix"]["value"]}))
    assert cli.call("picture", "check")["check"]["brightArea"] < lost["check"]["brightArea"] * 0.3
    clipped = grey_fixture("clipped.png", lambda x: 128 if x < 40 else 255)
    cli.call("media", "select", sky)
    source_loss = cli.call("picture", "check", clipped)
    assert Path(source_loss["file"]).name == clipped.name, source_loss
    assert source_loss["check"]["lostBeforeEdit"] and "fix" not in source_loss["check"], source_loss

    # A one-second clip that turns partly white halfway, so the answer depends on the frame.
    clip = root / "flash.mov"
    frames = b"".join(bytes([128] * 120 + [level] * 72) * 36 for level in [128] * 6 + [255] * 6)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "64x36", "-r", "12", "-i", "-",
                    "-c:v", "libx264", "-qp", "1", "-pix_fmt", "yuv420p", str(clip)], input=frames, check=True, timeout=15)
    cli.call("media", "add", clip)
    cli.call("media", "select", clip)
    cli.call("grade", "auto", "off")
    early, late = (cli.call("picture", "check", clip, "--time", time)["check"] for time in (0.2, 0.8))
    assert "side" not in early and abs(early["time"] - 0.2) < 0.1, early
    assert late["side"] == "bright" and late["brightArea"] > 0.3 and abs(late["time"] - 0.8) < 0.1, late


@scenario(name="picture-retouch", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("grading",), legacy_suite="extension")
def picture_retouch(cli, root):
    cli.call("workspace", "init")
    source = root / "blemish.png"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=0x805030:s=64x64:r=1",
        "-vf", "drawbox=x=20:y=30:w=4:h=4:color=black:t=fill",
        "-frames:v", "1", "-threads", "1", str(source),
    ], check=True, timeout=15)
    cli.call("media", "add", source)
    cli.call("grade", "auto", "off")
    baseline = digest(cli.workspace)
    assert cli.call("picture", "retouch", "list")["spots"] == []
    assert digest(cli.workspace) == baseline
    before = root / "before.png"
    cli.call("view", "render", before, "--width", 64, "--height", 64)

    added = cli.call("picture", "retouch", "add", "--x", 22 / 64, "--y", 0.5, "--radius", 0.0625,
                     "--mode", "clone", "--source-x", 46 / 64, "--source-y", 0.5)
    spot = added["spot"]
    assert added["spots"] == [spot] and added["source"] == [46 / 64, 0.5]
    assert cli.call("picture", "retouch", "list", "--file", source)["spots"] == [spot]

    after = root / "after.png"
    cli.call("view", "render", after, "--width", 64, "--height", 64)
    points = [(22 / 64, 0.5), (46 / 64, 0.5), (0.5, 0.2)]
    blemish, donor, outside = sampled_colors(before, *points)
    fixed, donor_after, outside_after = sampled_colors(after, *points)
    assert max(blemish) < max(donor) - 50
    assert fixed == donor == donor_after and outside == outside_after

    [job] = cli.call("export", "run", root / "out", "--preset", "custom")["jobs"]
    assert job["status"] == "done", job
    for pixel, expected in zip(sampled_colors(job["output"], *points), (fixed, donor, outside)):
        assert max(abs(actual - wanted) for actual, wanted in zip(pixel, expected)) <= 5

    saved = digest(cli.workspace)
    cli.call("picture", "retouch", "set", spot["id"], "--source-x", 0.99, "--source-y", 0.5,
             expected=("E_RETOUCH_SOURCE", 1))
    assert digest(cli.workspace) == saved
    update = cli.call("picture", "retouch", "set", spot["id"], "--opacity", 0.5)["spot"]
    assert update["id"] == spot["id"] and update["opacity"] == 0.5
    assert cli.call("picture", "retouch", "remove", spot["id"])["spots"] == []
    assert "retouch" not in cli.call("grade", "show")

    workflow = root / "Retouch.json"
    workflow.write_text(dumps({
        "version": 7, "id": str(uuid4()), "name": "Repair dust",
        "steps": [{"id": str(uuid4()), "title": "Add Retouch Spot", "dependencyNames": {},
                   "retouch": {"before": [], "after": [spot]}}],
    }))
    base = digest(cli.workspace)
    [preview] = cli.call("automation", "preview", workflow)["items"]
    assert preview["compatible"] and preview["decision"]["retouch"] == [spot]
    assert digest(cli.workspace) == base
    tiny = root / "tiny.png"
    write_solid_png(tiny, 8, 8, (128, 128, 128))
    cli.call("media", "add", tiny)
    cli.call("media", "select", source)
    saved = digest(cli.workspace)
    cli.call("automation", "apply", workflow, "--scope", "all", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == saved
    cli.call("automation", "apply", workflow)
    assert cli.call("picture", "retouch", "list")["spots"] == [spot]
    cli.call("picture", "rotate", "right")
    rotated = root / "repaired-rotated.png"
    cli.call("view", "render", rotated, "--width", 64, "--height", 64)
    assert cli.call("picture", "retouch", "clear")["spots"] == []
    untreated = root / "untreated-rotated.png"
    cli.call("view", "render", untreated, "--width", 64, "--height", 64)
    target = (0.5, 1 - 22 / 64)
    [restored] = sampled_colors(rotated, target)
    [unrepaired] = sampled_colors(untreated, target)
    assert restored == donor and max(unrepaired) < max(restored) - 50, (restored, unrepaired)

    heal = cli.call("picture", "retouch", "add", "--x", 22 / 64, "--y", 0.5, "--radius", 0.0625)
    assert heal["spot"]["mode"] == "heal"
    assert cli.call("picture", "retouch", "clear")["spots"] == []


@scenario(name="edit-regional-style-layers", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("grading",), legacy_suite="extension")
def edit_regional_style_layers(cli, root):
    cli.call("workspace", "init")
    source = root / "color.mp4"
    solid_color_fixture(source, "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p")
    cli.call("media", "add", source)
    cli.call("grade", "auto", "off")
    cli.call("look", "import", WARM)
    original = root / "original.png"
    cli.call("look", "compare", "creative", original, "--time", 0.5)
    paint = {"points": [{"x": 0.25, "y": 0.25}], "radius": 0.3, "hardness": 1, "erases": False}
    repair = {**paint, "radius": 0.05, "erases": True}
    layers = [{"styleKey": str(WARM), "mask": "whole"},
              {"styleKey": "mono", "mask": "brush", "strokes": [paint, repair]}]
    cli.call("edit", "recipe", dumps({"styleLayers": layers}))
    saved = cli.call("grade", "show")["styleLayers"]
    assert [layer["styleKey"] for layer in saved] == [str(WARM), "mono"]
    assert saved[1]["strokes"] == [paint, repair]

    frame = root / "layers.png"
    cli.call("view", "render", frame, "--width", 160, "--height", 96, "--time", 0.5)
    points = [(0.33, 0.25), (0.25, 0.25), (0.33, 0.75)]
    painted, erased, outside = sampled_colors(frame, *points)
    [original_outside] = sampled_colors(original, points[2])
    assert max(painted) - min(painted) <= 3
    assert max(outside) - min(outside) > 25 and erased == outside, (painted, erased, outside)
    assert original_outside[2] > outside[2] + 3, (original_outside, outside)

    [job] = cli.call("export", "run", root / "out", "--preset", "custom")["jobs"]
    assert job["status"] == "done", job
    painted, erased, outside = sampled_colors(job["output"], *points)
    assert max(painted) - min(painted) <= 7
    assert max(outside) - min(outside) > 25
    assert max(abs(restored - untouched) for restored, untouched in zip(erased, outside)) <= 10


@scenario(name="edit-inverse-brush-and-feather", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("grading",), legacy_suite="extension")
def edit_inverse_brush_and_feather(cli, root):
    cli.call("workspace", "init")
    source = root / "color.mp4"
    solid_color_fixture(source, "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p")
    cli.call("media", "add", source)
    cli.call("grade", "auto", "off")
    points = [(0.25, 0.25), (0.4, 0.25), (0.65, 0.25)]
    stroke = {"points": [{"x": 0.25, "y": 0.20}, {"x": 0.25, "y": 0.30}],
              "radius": 0.17, "hardness": 1, "erases": False}

    def render(name, mask, strokes):
        layer = {"styleKey": "mono", "mask": mask, "strokes": strokes}
        cli.call("edit", "recipe", dumps({"styleLayers": [layer]}))
        frame = root / f"{name}.png"
        cli.call("view", "render", frame, "--width", 160, "--height", 96, "--time", 0.5)
        return sampled_colors(frame, *points)

    def chroma(pixel):
        return max(pixel) - min(pixel)

    full = render("empty-inverse", "inverseBrush", [])
    assert all(chroma(pixel) <= 3 for pixel in full), full
    hard = render("hard-inverse", "inverseBrush", [stroke])
    assert chroma(hard[0]) > 40 and hard[1:] == full[1:], hard

    feathered = dict(stroke, feather=1.0)
    soft = render("feather-inverse", "inverseBrush", [feathered])
    assert soft[0] == hard[0] and soft[2] == full[2], soft
    assert 8 < chroma(soft[1]) < chroma(soft[0]) - 8, soft
    normal = render("feather-normal", "brush", [feathered])
    assert normal[0] == full[0] and normal[2] == hard[0], normal
    assert 8 < chroma(normal[1]) < chroma(normal[2]) - 8, normal
    restored = render("restored-inverse", "inverseBrush", [feathered, dict(stroke, radius=0.06, erases=True)])
    assert restored[0] == full[0] and restored[1:] == soft[1:], restored

    # Verify export parity with feathered inverse brush + eraser stroke first.
    [job] = cli.call("export", "run", root / "out", "--preset", "custom")["jobs"]
    assert job["status"] == "done", job
    exported = sampled_colors(job["output"], *points)
    assert chroma(exported[0]) <= 7 and chroma(exported[2]) <= 7, exported
    assert abs(chroma(exported[1]) - chroma(restored[1])) <= 8, (exported, restored)

    # Plan 15 C2: saved portable recipes retain brush layers as empty shells (strokes are clip-specific).
    recipe = root / "inverse.json"
    cli.call("recipe", "save", "Inverse feather", recipe, "--groups", "styles")
    cli.call("edit", "recipe", dumps({"styleLayers": []}))
    cli.call("edit", "recipe", "--recipe-file", recipe)
    [layer] = cli.call("grade", "show")["styleLayers"]
    assert layer["mask"] == "inverseBrush" and not layer.get("strokes"), layer


@scenario(name="fast-play-rates", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("transport",), legacy_suite="extension")
def fast_play_rates(cli, root):
    setup(cli)
    for rate in (-2, 4, 8):
        cli.call("transport", "seek", 2)
        cli.call("transport", "speed", rate)
        result = cli.call("transport", "play", "--seconds", 0.2)
        assert result["speed"] == rate and result["muted"]
        assert (result["times"][-1] - result["times"][0]) * rate > 0


@scenario(name="variable-frame-step", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("transport",), legacy_suite="extension")
def variable_frame_step(cli, root):
    cli.call("workspace", "init")
    file = root / "variable.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-i", str(CHART), "-vf",
        "select='not(mod(n,7))+eq(n,47)'", "-t", "2", "-fps_mode", "vfr", "-an",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", str(file),
    ], check=True, timeout=30)
    cli.call("media", "add", file)
    raw = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_frames",
        "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", str(file),
    ], timeout=15)
    times = [float(frame["best_effort_timestamp_time"]) for frame in loads(raw)["frames"]]
    assert len(times) >= 5 and len({round(b - a, 3) for a, b in zip(times, times[1:])}) > 1
    start = cli.call("transport", "seek", 0.15)["time"]
    drawn = cli.call("view", "render", root / "held.png", "--time", 0.15)
    assert abs(start - drawn["time"]) < 0.002
    cli.call("transport", "speed", 0.1)
    positions = [cli.call("transport", "play", "--seconds", 0.35)["position"] for _ in range(3)]
    assert 0 < positions[0] < positions[1] < positions[2], positions
    end = cli.call("transport", "status")["duration"]
    rendered_tail = cli.call("view", "render", root / "last.png", "--time", end)
    assert abs(rendered_tail["time"] - times[-1]) < 0.002
    tail = cli.call("transport", "step", 100)["time"]
    assert abs(tail - times[-1]) < 0.002, (tail, times)
    assert abs(cli.call("transport", "step", -1)["time"] - times[-2]) < 0.002


@scenario(name="timeline-cuts", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline",), legacy_suite="extension")
def timeline_cuts(cli, root):
    cli.call("workspace", "init")
    file = root / "timeline.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=red:s=160x90:r=30:d=4",
        "-f", "lavfi", "-i", "sine=frequency=450:sample_rate=48000:duration=4",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(file),
    ], check=True, timeout=15)
    cli.call("media", "add", file)
    cli.call("grade", "auto", "off")
    middle = cli.call("timeline", "split", 1)["splitID"]
    cli.call("timeline", "split", 2)
    gap = cli.call("timeline", "delete", middle, "--keep-gap")
    assert gap["segments"][1]["isGap"] and abs(gap["duration"] - 4) < 0.002
    assert cli.call("timeline", "list")["segments"] == gap["segments"]
    scrub = root / "gap.png"
    assert cli.call("transport", "scrub", 1.5, scrub)["time"] == 1.5
    pixels = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(scrub), "-vf", "scale=1:1",
        "-pix_fmt", "rgb24", "-f", "rawvideo", "-",
    ], timeout=15)
    assert pixels == bytes(3)
    play = cli.call("transport", "play", "--seconds", 0.2)
    assert 1.5 < play["position"] < 2 and len(play["times"]) > 1

    for mode, duration in (("gap", 4), ("ripple", 3)):
        if mode == "ripple":
            ripple = cli.call("timeline", "delete", middle)
            assert abs(ripple["duration"] - duration) < 0.002 and len(ripple["segments"]) == 2
        [job] = cli.call("export", "run", root / mode, "--preset", "custom")["jobs"]
        assert job["status"] == "done" and abs(float(probe(job["output"])["duration"]) - duration) < 0.05
        samples = array("f")
        samples.frombytes(subprocess.check_output([
            "ffmpeg", "-v", "error", "-ss", "1.5", "-i", job["output"],
            "-t", "0.15", "-map", "0:a:0", "-f", "f32le", "-",
        ], timeout=15))
        assert samples
        peak = max(map(abs, samples))
        assert peak < 0.001 if mode == "gap" else peak > 0.05
    assert len(cli.call("timeline", "reset")["segments"]) == 1


def preset(cli, root, identifier, table=PRESETS):
    setup(cli)
    ext, codec, size = table[identifier]
    args = ["--settings", dumps({"codec": "hevc", "longEdge": 480})] if identifier == "custom" else []
    [job] = cli.call("export", "run", root / "out", "--preset", identifier, *args)["jobs"]
    assert job["status"] == "done" and Path(job["output"]).suffix == "." + ext
    media_info = probe(job["output"])
    assert (media_info["width"], media_info["height"]) == size and media_info["codec_name"] == codec
    assert abs(float(media_info["duration"]) - 4) < 0.1
    assert media_info["color_space"] == "bt709"
    if identifier.startswith("instagram"):
        assert media_info["r_frame_rate"] == probe(CHART)["r_frame_rate"] == "24/1", media_info["r_frame_rate"]


for _preset_name in PRESETS:
    register_scenario(
        lambda c, t, _id=_preset_name: preset(c, t, _id, PRESETS),
        name=f"preset-{_preset_name}",
        tier="full",
        needs_samples=True,
        needs_ffprobe=True,
        tags=("export",),
        legacy_suite="extension",
    )

if os.environ.get("LUTTY_CLI_MEDIA_SOAK") == "1":
    for _preset_name in SOAK_PRESETS:
        register_scenario(
            lambda c, t, _id=_preset_name: preset(c, t, _id, SOAK_PRESETS),
            name=f"preset-{_preset_name}",
            tier="full",
            needs_samples=True,
            needs_ffprobe=True,
            tags=("export", "soak"),
            legacy_suite="extension",
        )


@scenario(name="preset-high-def-image", tier="full", needs_samples=True, needs_ffprobe=True, tags=("export",), legacy_suite="extension")
def high_def_still_and_metadata(cli, root):
    """Combined 7008px RAW high-def still export + location metadata include (decodes 39 MB RAW once)."""
    setup(cli)
    cli.call("media", "select", PHOTO)
    result = cli.call("export", "run", root / "out", "--preset", "high-def-image", "--location", "include")
    assert all(job["status"] == "done" and job["metadata"]["locationPolicy"] == "include" for job in result["jobs"])
    outputs = {Path(job["output"]).suffix: job["output"] for job in result["jobs"] if job["status"] == "done"}
    assert set(outputs) == {".tiff", ".jpg"}
    assert probe(outputs[".tiff"])["pix_fmt"] in {"rgb48le", "rgb48be", "rgba64le", "rgba64be"}
    assert probe(outputs[".jpg"])["width"] == 7008


@scenario(name="preset-high-def-hevc", tier="full", needs_samples=True, needs_ffprobe=True, tags=("export",), legacy_suite="extension")
def high_def_hevc(cli, root):
    setup(cli)
    [job] = cli.call("export", "run", root / "out", "--preset", "high-def-video",
                     "--settings", '{"codec":"hevc-10bit"}')["jobs"]
    assert job["status"] == "done"
    stream = probe(job["output"])
    assert stream["codec_name"] == "hevc" and "10" in stream["pix_fmt"]


@scenario(name="export-audio", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("export", "audio"), legacy_suite="extension")
def export_audio(cli, root):
    setup(cli)
    sound = root / "with-tone.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-i", str(CHART), "-f", "lavfi", "-i",
        "sine=frequency=440:sample_rate=48000", "-c:v", "copy", "-c:a", "aac",
        "-shortest", str(sound),
    ], check=True, timeout=15)
    cli.call("media", "add", sound)
    cli.call("media", "select", sound)
    [job] = cli.call("export", "run", root / "out", "--preset", "youtube-1080p")["jobs"]
    raw = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_streams", "-of", "json", job["output"]],
        timeout=15,
    )
    [audio] = loads(raw)["streams"]
    assert audio["codec_name"] == "aac"
    assert abs(float(audio["duration"]) - 4) <= 0.12


@scenario(name="export-target-video", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",), legacy_suite="extension")
def export_target_video(cli, root):
    cli.call("workspace", "init")
    source = root / "60fps-stereo.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=854x480:rate=60",
        "-f", "lavfi", "-i", "aevalsrc=sin(2*PI*440*t)|sin(2*PI*880*t):s=48000",
        "-t", "2.4", "-c:v", "libx264", "-preset", "fast", "-crf", "13",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", str(source),
    ], check=True, timeout=30)
    padding = 5_120_000
    with source.open("ab") as stream:
        stream.write(padding.to_bytes(4, "big") + b"free" + bytes(padding - 8))
    cli.call("media", "add", source)
    cli.call("grade", "auto", "off")
    output = root / "out"
    full_size = source.stat().st_size
    plan = cli.call("export", "plan", output, "--preset", "custom",
                    "--settings", dumps({"targetBytes": full_size}))["details"][0]["plan"]
    assert plan["qualityLoss"] == "light" and plan["compressionRatio"] == 1
    assert plan["width"] == 854 and plan["framesPerSecond"] == 60

    for mode, limit, bitrate, channels in (
        ("mono", 55_000, 64, 1),
        ("stereo", 200_000, 128, 2),
        ("none", 55_000, None, None),
    ):
        settings = {"targetBytes": limit, "audioMode": mode}
        if bitrate is not None:
            settings["audioKbps"] = bitrate
        args = ("--preset", "custom", "--settings", dumps(settings))
        plan = cli.call("export", "plan", output, *args)["details"][0]["plan"]
        assert plan["audioMode"] == mode and plan["targetBytes"] == limit <= full_size
        if mode == "mono":
            assert plan["qualityLoss"] == "extreme" and plan["compressionRatio"] > 50
            assert plan["framesPerSecond"] < 60 and plan["width"] < 854
        assert plan["estimatedBytes"] <= limit
        [job] = cli.call("export", "run", output, *args)["jobs"]
        assert job["status"] == "done", job
        path = Path(job["output"])
        assert path.stat().st_size <= limit, (mode, path.stat().st_size, limit)
        assert int(job["metadata"]["actualBytes"]) == path.stat().st_size
        track = probe(path)
        assert track["codec_name"] == "hevc" and float(track["duration"]) > 2.20
        if mode == "mono":
            assert track["width"] < 854 and float(Fraction(track["r_frame_rate"])) < 60
        raw = subprocess.check_output(
            ["ffprobe", "-v", "error", "-select_streams", "a", "-show_streams", "-of", "json", str(path)],
            timeout=15,
        )
        audio = loads(raw)["streams"]
        if channels is None:
            assert not audio
        else:
            [track] = audio
            assert track["codec_name"] == "aac" and track["channels"] == channels
            assert abs(float(track["duration"]) - 2.4) < 0.13
            assert plan["audioBitrate"] == bitrate * 1000
            assert abs(int(track["bit_rate"]) - bitrate * 1000) < bitrate * 250
            if mode == "mono":
                pcm = subprocess.check_output(
                    ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0", "-t", "1", "-f", "f32le", "-"],
                    timeout=15,
                )
                powers = [tone_power(array("f", pcm), frequency) for frequency in (440, 880)]
                assert min(powers) > 0.1 * max(powers), powers


@scenario(name="export-target-photo", tier="full", needs_samples=True, needs_ffprobe=True, tags=("export",), legacy_suite="extension")
def export_target_photo(cli, root):
    setup(cli)
    cli.call("media", "select", PHOTO)
    target = 80_000
    args = ("--preset", "high-def-image", "--settings", dumps({"targetBytes": target}))
    [detail] = cli.call("export", "plan", root / "out", *args)["details"]
    assert detail["plan"]["targetBytes"] == target and detail["plan"]["qualityLoss"] == "extreme"
    [job] = cli.call("export", "run", root / "out", *args)["jobs"]
    assert job["status"] == "done", job
    output = Path(job["output"])
    assert output.suffix == ".jpg" and output.stat().st_size <= target
    assert int(job["metadata"]["actualBytes"]) == output.stat().st_size
    stream = probe(output)
    assert stream["codec_name"] == "mjpeg" and 0 < stream["width"] < 7008


@scenario(name="export-aspect-preview", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("export",), legacy_suite="extension")
def export_aspect(cli, root):
    setup(cli)
    output = root / "layout.png"
    result = cli.call("export", "preview", output, "--preset", "instagram-feed", "--aspect", "keep")
    assert result["padding"] is True
    source = probe(output)
    assert (source["width"], source["height"]) == (1080, 1350)
    assert cli.call("grade", "show")["crop"] == "original"
    plain = cli.call("export", "preview", root / "plain.png", "--preset", "youtube-1080p", "--aspect", "keep")
    assert plain["padding"] is False
    matte = cli.call("export", "preview", root / "matte.png", "--preset", "youtube-1080p", "--aspect", "keep",
                     "--settings", dumps({"fill": "matte", "matteWidth": 0.05}))
    assert matte["padding"] is True
    coloured = root / "fill-colour.png"
    cli.call("export", "preview", coloured, "--preset", "instagram-story", "--aspect", "keep",
             "--settings", dumps({"fillColor": "336699"}))
    rgb = subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(coloured), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        timeout=15,
    )
    corner = rgb[(1080 * 20 + 540) * 3:(1080 * 20 + 540) * 3 + 3]
    assert all(abs(a - b) <= 2 for a, b in zip(corner, (0x33, 0x66, 0x99))), corner


@scenario(name="queue-lifecycle", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("export", "queue"), legacy_suite="extension")
def queue_lifecycle(cli, root):
    setup(cli)
    # Wait
    [job] = cli.call("export", "run", root / "wait-exports", "--enqueue")["jobs"]
    assert job["status"] in {"waiting", "rendering"}
    assert cli.call("export", "wait", job["id"], "--seconds", 20)["status"] == "done"
    # Cancel & Retry
    [job2] = cli.call("export", "run", root / "cancel-exports", "--enqueue")["jobs"]
    changed = cli.call("export", "cancel", job2["id"])
    assert changed["status"] in {"cancelling", "cancelled"}
    cancelled_wait = cli.call(
        "export", "wait", job2["id"], "--seconds", 20,
        expected=("E_CANCELLED", 1), return_envelope=True,
    )["result"]
    assert cancelled_wait["status"] == "cancelled", cancelled_wait
    retry = cli.call("export", "retry", job2["id"])
    assert cli.call("export", "wait", retry["id"], "--seconds", 20)["status"] == "done"


@scenario(name="custom-pixel-budget", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("export",), legacy_suite="extension")
def custom_pixel_budget(cli, root):
    setup(cli)
    cli.call("media", "select", PHOTO)
    output = root / "exports"
    settings = '{"format":"tiff","longEdge":50000,"aspect":"1:1"}'
    planned = cli.call("export", "plan", output, "--preset", "custom", "--settings", settings)
    assert "pixel budget" in planned["details"][0]["error"]
    failed_res = cli.call(
        "export", "run", output, "--preset", "custom", "--settings", settings,
        expected=("E_EXPORT", 1), return_envelope=True,
    )["result"]
    [job] = failed_res["jobs"]
    assert job["status"] == "failed" and not Path(job["output"]).exists()
    assert failed_res["outputs"] == [], failed_res


@scenario(name="cache-commands", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("cache",), legacy_suite="extension")
def cache_commands(cli, root):
    setup(cli)
    stats = cli.call("cache", "stats")
    assert 0 <= stats["bytes"] <= 2 * 1024 ** 3
    cli.call("cache", "clear")
    assert cli.call("cache", "stats")["bytes"] == 0
    bench = cli.call("cache", "benchmark", "--runs", 5, "--file", CHART)
    assert bench["sampleCount"] == 5 and 0 < bench["residentSwitchP95Milliseconds"] < 100


@scenario(name="text-titles-and-watermark", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("text",), legacy_suite="extension")
def text_and_titles(cli, root):
    # Text presets catalog contract
    presets = cli.call("text", "presets", without_workspace=True)
    assert {item["kind"] for item in presets} == {"title", "text", "watermark"}
    assert {
        "opening-title", "color-card", "editorial-title", "chapter-title", "end-card",
        "subtitle", "date-stamp", "signature", "proof-mark", "studio-mark",
    } <= {item["id"] for item in presets}

    clip = root / "canvas.mp4"
    flat_fixture(clip, video=True)
    cli.call("workspace", "init")
    cli.call("media", "add", clip)
    assert cli.call("view", "page", "text")["page"] == "text"
    background = dict(red=1, green=0, blue=0, alpha=1)
    overlays = [
        dict(kind="title", content="LUTTY", background=background, start=0.5, end=1.5, fontScale=0.2),
        dict(kind="title", content="TITLE", start=1.5, end=2.5, fontScale=0.2),
        dict(kind="watermark", content="Studio", position=[0.8, 0.12], fontScale=0.12, opacity=1),
    ]
    cli.call("edit", "recipe", dumps({"textOverlays": overlays}))
    saved = cli.call("grade", "show")["textOverlays"]
    assert len(saved) == 3
    baseline = digest(cli.workspace)
    lock = Path(str(cli.workspace) + ".lock")
    lock.unlink(missing_ok=True)
    assert cli.call("text", "list", "--file", clip)["overlays"] == saved
    assert digest(cli.workspace) == baseline and not lock.exists()

    overlay = cli.call("text", "add", "--preset", "copyright", "--content", "Test credit",
                       "--x", 0.9, "--y", 0.1, "--start", 0.5, "--end", 1.25)["overlay"]
    assert overlay["position"] == [0.9, 0.1] and overlay["start"] == 0.5 and overlay["end"] == 1.25
    overlay_id = overlay["id"]
    baseline = digest(cli.workspace)
    cli.call("text", "set", overlay_id, '{"end":0.25}', expected=("E_USAGE", 2))
    assert digest(cli.workspace) == baseline
    updated = cli.call("text", "set", overlay_id, '{"opacity":0.25,"end":null}')["overlay"]
    assert updated["id"] == overlay_id and updated["content"] == "Test credit" and updated["opacity"] == 0.25
    assert updated.get("end") is None
    assert cli.call("text", "remove", overlay_id, "--file", clip)["overlays"] == saved
    cli.call("transport", "seek", 0.5)
    title = cli.call("text", "add", "--preset", "opening-title")["overlay"]
    assert title["start"] == 0.5 and 0.5 < title["end"] <= 3.5
    assert cli.call("text", "remove", title["id"])["overlays"] == saved

    [job] = cli.call("export", "run", "--preset", "custom", "--settings", '{"longEdge":320}')["jobs"]
    movie = Path(job["output"])
    assert job["status"] == "done" and movie.parent == root / "export", job
    assert job["metadata"]["actualBytes"] == str(movie.stat().st_size)
    original, solid, transparent = [rgb_frame(movie, time_s) for time_s in (0.25, 1, 2)]
    assert original[2] > 220 and transparent[2] > 220 and solid[0] > 220 and solid[2] < 25
    center = slice(3 * (320 * 68), 3 * (320 * 109))
    assert sum(value > 180 for value in solid[center][2::3]) > 120
    assert sum(value > 180 for value in transparent[center][0::3]) > 120
    lower_right = 3 * (320 * 135)
    assert sum(value > 150 for value in original[lower_right::3]) > 40

    [prototype] = cli.call("export", "run", root / "prototype", "--preset", "prototype")["jobs"]
    assert prototype["status"] == "done", prototype
    short_movie = Path(prototype["output"])
    assert rgb_frame(short_movie, 0.25)[2] > 220 and rgb_frame(short_movie, 1)[0] > 220


@scenario(name="batch-shared-recipe", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("batch",), legacy_suite="extension")
def shared_batch_recipe(cli, root):
    # Lutty's own state folder is in the root, and holds pictures for the Shared list.
    root = root / "media"
    root.mkdir()
    image = root / "red.png"
    clip = root / "blue.mp4"
    flat_fixture(image, "red")
    flat_fixture(clip, video=True)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    assert cli.call("view", "page", "batch")["page"] == "batch"
    original = [digest(media_item) for media_item in (image, clip)]
    cli.call("media", "select", image, clip)
    recipe = dumps({"look": "mono", "picture": {"exposure": 0.5, "contrast": 0.1}})
    for repeat in range(2):
        batch = cli.call("export", "batch", "--recipe", recipe, "--settings", '{"longEdge":320}')
        assert not batch["failures"] and len(batch["jobs"]) == 2, batch
        for job in batch["jobs"]:
            output = Path(job["output"])
            assert output.parent == root / "export-batch" and output.is_file()
            assert output.stem.endswith("-1") == bool(repeat)
            r, g, b = rgb_frame(output)[:3]
            assert max(r, g, b) - min(r, g, b) < 12 and min(r, g, b) > 10, (output, r, g, b)
    assert [digest(media_item) for media_item in (image, clip)] == original
    assert "look" not in cli.call("grade", "show", "--file", image)
    assert cli.call("media", "open", root, "--recursive")["count"] == 2


@scenario(name="batch-file-manifest", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("batch",), legacy_suite="extension")
def batch_file_manifest(cli, root):
    image = root / "A photo.png"
    video = root / "B clip.mp4"
    flat_fixture(image, "red")
    flat_fixture(video, video=True)
    manifest = root / "assets.json"
    manifest.write_text(dumps([image.name, video.name, image.name, "missing.png"]))
    recipe = root / "recipe.json"
    recipe.write_text(dumps({"picture": {"exposure": 0.4}, "styleLayers": [
        {"styleKey": "warm", "strength": 0.3}, {"styleKey": "mono", "strength": 0.65}],
        "textOverlays": [{"preset": "copyright", "content": "Studio"}]}))
    settings = root / "settings.json"
    settings.write_text('{"longEdge":320}')
    output = root / "deliveries"
    cli.call("workspace", "init")
    before = digest(cli.workspace)
    common = ("--recipe-file", recipe, "--settings-file", settings, "--preset", "custom")
    preview = cli.call("export", "batch", output, *common, "--files-from", manifest, "--dry-run")
    assert not output.exists() and digest(cli.workspace) == before
    assert [job["file"] for job in preview["jobs"]] == [str(image), str(video)]
    assert preview["skipped"] == [str(root / "missing.png")]
    assert all(detail["plan"]["width"] == 320 for detail in preview["details"])
    queued = cli.call("export", "batch", output, *common, "--files-from", "-", "--enqueue",
                      stdin=f"{image}\0{video}\0")
    ids = [job["id"] for job in queued["jobs"]]
    jobs = cli.call("export", "wait", *ids, "--seconds", 30)["jobs"]
    assert [job["status"] for job in jobs] == ["done", "done"], jobs
    assert cli.call("media", "list")["count"] == 0
    assert len(list(output.iterdir())) == 2
    cli.call("media", "add", image, video)
    assert len(cli.call("edit", "recipe", "--recipe-file", recipe, "--scope", "all")["edits"]) == 2
    saved = cli.call("grade", "show", "--file", image)
    assert saved["textOverlays"][0]["kind"] == "watermark" and saved["textOverlays"][0]["content"] == "Studio"


@scenario(name="batch-manifest-apple-log", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("batch",), legacy_suite="extension")
def batch_manifest_apple_log(cli, root):
    clips = root / "clips"
    clips.mkdir()
    cached_tagged, cached_plain = cached_apple_log_clips(ROOT)
    tagged, plain = clips / "IMG_0001.mov", clips / "IMG_0002.mov"
    shutil.copy2(cached_tagged, tagged)
    shutil.copy2(cached_plain, plain)
    manifest = clips / "assets.json"
    manifest.write_text(dumps([tagged.name, plain.name]))
    library = root / "workflows.json"
    lift, display = str(uuid4()), str(uuid4())
    library.write_text(dumps([
        {"version": 1, "id": lift, "name": "Lift", "steps": [
            {"id": str(uuid4()), "title": "Lift exposure", "dependencyNames": {}, "picture": {"exposure": 0.25}}]},
        {"version": 1, "id": display, "name": "Display", "steps": [
            {"id": str(uuid4()), "title": "Display input", "dependencyNames": {}, "input": "display"}]},
    ]))

    def inputs(result):
        return {Path(job["file"]).name: job["recipe"]["decision"]["input"] for job in result["jobs"]}

    def outputs(result):
        assert [job["status"] for job in result["jobs"]] == ["done"] * len(result["jobs"]), result["jobs"]
        return {Path(job["file"]).name: Path(job["output"]) for job in result["jobs"]}

    def max_difference(a, b):
        first, second = rgb_frame(a), rgb_frame(b)
        assert len(first) == len(second) == 64 * 36 * 3, (len(first), len(second))
        return max(abs(x - y) for x, y in zip(first, second))

    cli.call("workspace", "init")
    before = digest(cli.workspace)
    preset_args = ("--preset", "high-def-video")
    dry = cli.call("export", "batch", root / "dry", *preset_args, "--files-from", manifest, "--dry-run")
    assert inputs(dry) == {tagged.name: "appleLog", plain.name: "display"}, inputs(dry)
    assert all("plan" in detail for detail in dry["details"]), dry["details"]
    saved = ("--saved", "--library", library)
    run = cli.call("automation", "run", lift, root / "dry", *saved, "--files-from", manifest, "--dry-run")
    assert inputs(run) == {tagged.name: "appleLog", plain.name: "display"}, inputs(run)
    assert run["jobs"][0]["recipe"]["decision"]["picture"]["exposure"] == 0.25
    override = cli.call("automation", "run", display, root / "dry", *saved, "--files-from", manifest, "--dry-run")
    assert inputs(override)[tagged.name] == "display", inputs(override)
    assert digest(cli.workspace) == before and not (root / "dry").exists()

    manifest_only = outputs(cli.call("export", "batch", root / "manifest", *preset_args, "--files-from", manifest))
    shown = outputs(cli.call("automation", "run", display, root / "display", *saved, "--file", tagged))
    assert cli.call("media", "list")["count"] == 0

    added = CLI(cli.binary, root / "added.json")
    added.call("workspace", "init")
    added.call("media", "add", tagged, plain)
    assert added.call("grade", "show", "--file", tagged)["input"] == "appleLog"
    reference = added.call("export", "batch", root / "dry", *preset_args, "--scope", "all", "--dry-run")
    assert inputs(reference) == inputs(dry), (inputs(reference), inputs(dry))
    added_first = outputs(added.call("export", "batch", root / "added", *preset_args, "--scope", "all"))
    for name in (tagged.name, plain.name):
        assert max_difference(manifest_only[name], added_first[name]) <= 1, name
    assert max_difference(shown[tagged.name], manifest_only[tagged.name]) > 16

    added.call("media", "select", tagged)
    added.call("grade", "input", "display")
    kept = added.call("export", "batch", root / "dry", *preset_args, "--files-from", manifest, "--dry-run")
    assert inputs(kept) == {tagged.name: "display", plain.name: "display"}, inputs(kept)
    inherited = CLI(cli.binary, root / "inherited.json")
    inherited.call("workspace", "init")
    inherited.call("workspace", "defaults", "--input", "display")
    inherited.call("media", "add", tagged)
    folder = inherited.call("export", "batch", root / "dry", *preset_args, "--files-from", manifest, "--dry-run")
    assert inputs(folder)[tagged.name] == "display", inputs(folder)


@scenario(name="stacked-style-strengths", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("looks",), legacy_suite="extension")
def stacked_style_strengths(cli, root):
    still = root / "red.png"
    flat_fixture(still, "red")
    cli.call("workspace", "init")
    cli.call("media", "add", still)
    warm = {"styleKey": "warm", "strength": 0.25}
    mono = {"styleKey": "mono", "strength": 0.7}
    edits = [[warm, mono], [warm, dict(mono, enabled=False)], [warm, dict(mono, strength=0.35)]]
    images = []
    for index, layers in enumerate(edits):
        cli.call("edit", "recipe", dumps({"styleLayers": layers}))
        stored = cli.call("grade", "show")["styleLayers"]
        assert [item["strength"] for item in stored] == [layer["strength"] for layer in layers]
        out = root / f"style-stack-{index}.png"
        cli.call("view", "render", out, "--width", 320, "--height", 180)
        images.append(rgb_frame(out))
    assert len(set(images)) == 3
    assert images[0][0] - images[0][1] < images[2][0] - images[2][1] < images[1][0] - images[1][1]

    before = digest(cli.workspace)
    lock = Path(str(cli.workspace) + ".lock")
    lock.unlink(missing_ok=True)
    existing = cli.call("style", "layers", "list", "--file", still)["layers"]
    assert digest(cli.workspace) == before and not lock.exists()
    for layer in existing:
        cli.call("style", "layers", "remove", layer["id"])
    first = cli.call("style", "layers", "add", "warm", "--strength", 0.25)["layer"]
    second = cli.call("style", "layers", "add", "mono", "--strength", 0.7, "--at", 0)["layer"]
    moved = cli.call("style", "layers", "move", second["id"], 1)["layers"]
    assert moved == [first, second]
    direct = root / "direct.png"
    cli.call("view", "render", direct, "--width", 320, "--height", 180)
    assert rgb_frame(direct) == images[0]

    baseline = digest(cli.workspace)
    cli.call("style", "layers", "set", second["id"], '{"strength":1.1}', expected=("E_USAGE", 2))
    assert digest(cli.workspace) == baseline
    disabled = cli.call("style", "layers", "set", second["id"], '{"enabled":false}')["layer"]
    assert disabled["id"] == second["id"] and disabled["strength"] == second["strength"]
    cli.call("view", "render", root / "disabled.png", "--width", 320, "--height", 180)
    assert rgb_frame(root / "disabled.png") == images[1]
    stroke = {"points": [{"x": 0.25, "y": 0.4}], "radius": 0.1, "hardness": 0.8, "erases": False}
    masked = cli.call("style", "layers", "set", second["id"],
                      dumps({"mask": "brush", "strokes": [stroke]}))["layer"]
    assert masked["mask"] == "brush" and masked["strokes"] == [stroke]
    assert cli.call("style", "layers", "remove", second["id"])["layers"] == [first]


@scenario(name="whatsapp-480p", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",), legacy_suite="extension")
def whatsapp_480p(cli, root):
    source = root / "large.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=1280x720:r=24",
        "-t", "0.75", "-c:v", "libx264", "-preset", "ultrafast", str(source),
    ], check=True, timeout=20)
    cli.call("workspace", "init")
    cli.call("media", "add", source)
    preset_args = ("--preset", "whatsapp-480p")
    [landscape] = cli.call("export", "plan", root / "out", *preset_args)["details"]
    width = landscape["plan"]["width"]
    assert 850 <= width <= 854 and width % 2 == 0 and landscape["plan"]["height"] == 480
    [job] = cli.call("export", "run", root / "out", *preset_args)["jobs"]
    result = probe(job["output"])
    assert (result["width"], result["height"], result["codec_name"]) == (width, 480, "h264")
    cli.call("picture", "crop", "--aspect", "9:16")
    [portrait] = cli.call("export", "plan", root / "out", *preset_args)["details"]
    plan = portrait["plan"]
    assert plan["width"] < plan["height"] <= 854 and plan["width"] <= 480


@scenario(name="workflow-marks-and-reset", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("workflow",), legacy_suite="extension")
def workflow_marks_and_reset(cli, root):
    clip = Path(shutil.copy(CHART, root / CHART.name))
    photo = Path(shutil.copy(PHOTO, root / PHOTO.name))
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", clip)
    cli.call("media", "mark", "pick")
    cli.call("grade", "input", "display")
    cli.call("grade", "auto", "color")
    cli.call("picture", "crop", "--aspect", "1:1")
    cli.call("timeline", "split", "1")
    reset = cli.call("edit", "reset")
    assert reset["input"] == "slog3Cine" and reset["auto"] == "off" and reset["crop"] == "original"
    assert len(cli.call("timeline", "list")["segments"]) == 1
    assert cli.call("media", "info")["mark"] == "pick"

    cli.call("media", "select", photo)
    cli.call("media", "mark", "reject")
    assert [item["path"] for item in cli.call("media", "list", "--mark", "reject")["items"]] == [str(photo)]
    picked = cli.call("export", "batch", root / "out", "--scope", "picked", "--dry-run")
    assert [job["file"] for job in picked["jobs"]] == [str(clip)]

    replacement = root / "moved.mp4"
    clip.rename(replacement)
    cli.call("workspace", "relink", clip, replacement)
    cli.call("media", "open", root)
    assert [item["path"] for item in cli.call("media", "list", "--mark", "pick")["items"]] == [str(replacement)]


@scenario(name="workflow-portable-recipe", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("workflow", "recipe"), legacy_suite="extension")
def workflow_portable_recipe(cli, root):
    setup(cli)
    cli.call("look", "select", WARM)
    cli.call("edit", "recipe", dumps({"picture": {"exposure": 1.25}}))
    recipe_file = root / "portable.json"
    saved = cli.call("recipe", "save", "Warm Light", recipe_file)["recipe"]
    assert saved["version"] == 2 and str(WARM) not in recipe_file.read_text()
    assert saved["look"]["styleKey"].startswith("sha256:") and saved["styleLayers"] == [], saved
    cli.call("look", "remove", WARM)
    cli.call("look", "select", COOL)
    cli.call("edit", "recipe", "--recipe-file", recipe_file, "--groups", "picture")
    grade = cli.call("grade", "show")
    assert grade["look"] == str(COOL) and grade["picture"]["exposure"] == 1.25
    assert "missing recipe styles" in cli.call("edit", "recipe", "--recipe-file", recipe_file,
                                               "--groups", "styles", expected=("E_OPERATION", 1))
    renamed = Path(shutil.copy(WARM, root / "renamed.cube"))
    cli.call("look", "import", renamed)
    cli.call("edit", "recipe", "--recipe-file", recipe_file, "--groups", "styles")
    grade = cli.call("grade", "show")
    assert grade["look"] == str(renamed) and not grade.get("styleLayers"), grade
    assert grade["picture"]["exposure"] == 1.25


@scenario(name="copy-edits-between-items", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("workflow",), legacy_suite="extension")
def copy_edits_between_items(cli, root):
    source, target, still = (root / name for name in ("source.mp4", "target.mp4", "still.png"))
    flat_fixture(source, video=True)
    shutil.copyfile(source, target)
    flat_fixture(still)
    cli.call("workspace", "init")
    cli.call("media", "add", source, target, still)
    cli.call("media", "select", source)
    cli.call("grade", "auto", "off")
    cli.call("picture", "crop", "--aspect", "1:1")
    paint = {"points": [{"x": 0.25, "y": 0.25}], "radius": 0.3, "hardness": 1, "erases": False}
    cli.call("edit", "recipe", dumps({
        "picture": {"exposure": 0.75},
        "styleLayers": [{"styleKey": "mono", "mask": "brush", "strokes": [paint]}],
        "textOverlays": [{"kind": "watermark", "content": "Studio"}],
        "audio": {"gainDB": 3},
    }))
    cli.call("timeline", "split", 1)
    source_before = cli.call("grade", "show", "--file", source)
    cli.call("media", "select", target)
    cli.call("timeline", "split", 2)
    target_timeline = cli.call("timeline", "list")
    before = digest(cli.workspace)
    snapshot = root / "preview.json"
    shutil.copyfile(cli.workspace, snapshot)
    preview_cli = type(cli)(cli.binary, snapshot)

    groups = "audio,text,crop"
    previews = preview_cli.call("edit", "copy-from", source, "--scope", "all", "--groups", groups, "--dry-run")
    assert previews["source"] == str(source) and previews["dryRun"]
    assert digest(snapshot) == digest(cli.workspace) == before
    assert not (root / "preview.json.lock").exists()
    by_file = {Path(item["file"]): item for item in previews["items"]}
    assert set(by_file[still]["applied"]) == {"crop", "text"} and by_file[still]["skipped"] == ["audio"]
    assert set(by_file[target]["applied"]) == {"crop", "audio", "text"}
    assert not by_file[source]["applied"]

    copied = cli.call("edit", "copy-from", source)
    assert set(copied["items"][0]["applied"]) == {"styles", "picture", "auto"}
    target_grade = cli.call("grade", "show", "--file", target)
    assert target_grade["picture"]["exposure"] == 0.75 and target_grade["auto"] == "off"
    # Plan 15 C2: static brush layers are omitted on copy-from rather than promoted to whole-frame looks.
    assert not target_grade.get("styleLayers"), target_grade
    assert target_grade["crop"] == "original" and not target_grade.get("textOverlays")

    applied = cli.call("edit", "copy-from", source, "--scope", "all", "--groups", groups)
    assert applied["items"] == previews["items"] and not applied["dryRun"]
    still_grade = cli.call("grade", "show", "--file", still)
    target_grade = cli.call("grade", "show", "--file", target)
    for grade in (still_grade, target_grade):
        assert grade["crop"] == "1:1" and grade["textOverlays"][0]["content"] == "Studio"
    assert target_grade["audio"]["gainDB"] == 3 and not still_grade.get("audio")
    assert cli.call("timeline", "list") == target_timeline
    assert cli.call("grade", "show", "--file", source) == source_before

    before = digest(cli.workspace)
    [audio_from_still] = cli.call("edit", "copy-from", still, "--groups", "audio")["items"]
    assert audio_from_still["applied"] == [] and audio_from_still["skipped"] == ["audio"]
    assert digest(cli.workspace) == before


@scenario(name="native-shot-detection", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline",), legacy_suite="extension")
def native_shot_detection(cli, root):
    source = root / "hard-cuts.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error",
        "-f", "lavfi", "-i", "color=black:s=64x36:r=30:d=0.6",
        "-f", "lavfi", "-i", "color=white:s=64x36:r=30:d=0.6",
        "-f", "lavfi", "-i", "color=black:s=64x36:r=30:d=0.6",
        "-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1,select='not(mod(n,2))+not(mod(n,3))+eq(n,53)'",
        "-fps_mode", "vfr", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(source),
    ], check=True, timeout=20)
    detected = cli.call("shots", "detect", source, "--no-cache", without_workspace=True)
    assert detected["engine"] == "heuristic"
    assert [row["kind"] for row in detected["boundaries"]] == ["cut", "cut"]
    times = [Fraction(row["sourceTimeValue"], row["sourceTimeScale"]) for row in detected["boundaries"]]
    assert times == [Fraction(3, 5), Fraction(6, 5)]
    assert not cli.workspace.exists()
    cli.call("workspace", "init")
    cli.call("media", "add", source)
    saved = digest(cli.workspace)
    assert cli.call("shots", "detect", source) == detected
    assert cli.call("shots", "detect", source) == detected
    assert digest(cli.workspace) == saved
    shifted = {"action": "key", "value": {"key": "b", "shift": True}}
    suggested = cli.call("ui", "action", "key", "--value", dumps(shifted["value"]))["state"]
    assert suggested["shortcutAction"] == "detectShots"
    assert suggested["shotSuggestions"] == [0.6, 1.2] and not suggested["history"]
    sequence = [shifted, {"action": "accept-shot-splits", "value": None},
                {"action": "history", "value": {"direction": "undo"}}]
    preview = cli.call("ui", "action", "sequence", "--value", dumps(sequence))["state"]
    assert [entry["scope"] for entry in preview["history"]] == ["timeline"]
    assert not preview["history"][0]["isApplied"] and digest(cli.workspace) == saved
    assert preview["shotSuggestions"] == suggested["shotSuggestions"]

    cli.call("timeline", "speed", "0", "1/2")
    applied = cli.call("shots", "split", source, "--from-detect")["splits"]
    assert [row["sourceTimeSeconds"] for row in applied] == [0.6, 1.2]
    assert [segment["rate"] for segment in cli.call("timeline", "list")["segments"]] == [0.5] * 3
    saved = digest(cli.workspace)
    skips = cli.call("shots", "split", source, "--at", "0,0.6,1.8")["splits"]
    assert [row["skip"] for row in skips] == ["outsideClip", "existingBoundary", "outsideClip"]
    assert digest(cli.workspace) == saved
    cli.call("history", "undo", "--scope", "timeline")
    assert [segment["rate"] for segment in cli.call("timeline", "list")["segments"]] == [0.5]
    cli.call("history", "redo")
    assert len(cli.call("timeline", "list")["segments"]) == 3
    before_invalid = digest(cli.workspace)
    cli.call("shots", "split", source, "--at", "0.1,invalid", expected=("E_USAGE", 2))
    assert digest(cli.workspace) == before_invalid

    # One shot gets its own Picture adjustments, on top of the whole video's.
    def exposures():
        return [shot["effectivePicture"].get("exposure", 0) for shot in cli.call("shots", "grade", "list")["shots"]]

    def red_at(seconds, name):
        cli.call("export", "frame", root / name, "--time", seconds)
        return subprocess.run(["ffmpeg", "-v", "error", "-i", str(root / name), "-vf", "scale=1:1", "-f", "rawvideo",
                               "-pix_fmt", "rgb24", "-"], check=True, capture_output=True, timeout=20).stdout[0]

    cli.call("picture", "set", '{"brilliance":0.1}')
    plain = red_at(1.8, "plain.png")
    before_shot = digest(cli.workspace)
    planned = cli.call("shots", "grade", "set", "2", '{"exposure":-1}', "--dry-run")
    assert planned["dryRun"] is True and planned["shot"]["pictureDelta"] == {"exposure": -1}, planned
    assert digest(cli.workspace) == before_shot
    second = cli.call("shots", "grade", "set", "2", '{"exposure":-1,"contrast":0.2}')["shot"]
    assert second["effectivePicture"]["brilliance"] == 0.1, second
    assert exposures() == [0, -1, 0]
    # The middle shot is white, and at half speed it runs from 1.2 to 2.4 seconds.
    assert red_at(1.8, "darker.png") < plain - 20
    shown = cli.call("shots", "grade", "show", second["sectionID"])["shot"]
    assert shown == cli.call("shots", "grade", "show", "2")["shot"] == second
    # Null takes one control's change away and leaves the other.
    assert cli.call("shots", "grade", "set", "2", '{"exposure":null}')["shot"]["pictureDelta"] == {"contrast": 0.2}
    cli.call("shots", "grade", "set", "1", '{"exposure":0.5}')
    assert len(cli.call("shots", "grade", "reset", "--all")["reset"]) == 2
    assert exposures() == [0, 0, 0]
    cli.call("history", "undo")
    cli.call("history", "undo")
    cli.call("history", "undo")
    assert exposures() == [0, -1, 0]
    before_invalid = digest(cli.workspace)
    for invalid in (("set", "4", '{"exposure":1}'), ("set", "1", '{"glow":1}'), ("reset",), ("reset", "1", "--all")):
        cli.call("shots", "grade", *invalid, expected=("E_USAGE", 2))
    assert digest(cli.workspace) == before_invalid


@scenario(name="retimed-timeline", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline",), legacy_suite="extension")
def retimed_timeline(cli, root):
    source = root / "clip.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=navy:s=64x36:r=30:d=3",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=3",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(source),
    ], check=True, timeout=15)
    cli.call("workspace", "init")
    cli.call("media", "add", source)
    clean = digest(cli.workspace)
    key = cli.call("ui", "action", "key", "--value", dumps({"key": "f", "shift": True}))["state"]
    assert key["shortcutAction"] == "freezeFrame"
    assert abs(key["timelineDuration"] - 5) < 0.04
    assert [entry["label"] for entry in key["history"]] == ["Insert Freeze Frame"]
    assert digest(cli.workspace) == clean
    moment = cli.call("media", "moments", "add", 1.3, "--start", 0.7, "--end", 1.8)["moment"]
    split = cli.call("timeline", "split", 1)
    first = split["segments"][0]["id"]
    fast = cli.call("timeline", "speed", 0, "2/1")
    assert fast["segments"][0]["rate"] == 2 and abs(fast["duration"] - 2.5) < 0.04
    frozen = cli.call("timeline", "freeze", 0.5, "--duration", 0.5)
    hold = frozen["freezeID"]
    timeline = cli.call("timeline", "list")
    assert abs(timeline["duration"] - 3) < 0.04
    assert [segment["kind"] for segment in timeline["segments"]] == ["clip", "freeze", "clip"]
    assert timeline["segments"][1]["id"] == hold
    assert timeline["segments"][1]["sourceStart"] == timeline["segments"][1]["sourceEnd"] == 1
    before = digest(cli.workspace)
    [projected] = cli.call("media", "moments", "list")["moments"]
    assert projected["id"] == moment["id"] and projected["sourceTime"] == moment["sourceTime"]
    assert projected["fragments"] == [{"start": 0.35, "end": 0.5}, {"start": 1, "end": 1.8}]
    refused = cli.call("media", "moments", "add", 0.8, expected=("E_OPERATION", 1))
    assert "freeze frame" in refused
    cli.call("timeline", "speed", hold, "1/2", expected=("E_USAGE", 2))
    cli.call("timeline", "speed", first, "0.09", expected=("E_USAGE", 2))
    waveform = cli.call("audio", "waveform", "--bins", 6)
    assert waveform["channelCount"] == 1 and len(waveform["left"]) == 6
    assert waveform["left"][0] > 0.03 and waveform["left"][1] < 0.001
    assert max(waveform["left"][2:]) > 0.03
    early, late = root / "hold-early.png", root / "hold-late.png"
    captured = cli.call("export", "frame", early, "--time", 0.61)
    assert abs(captured["time"] - 0.6) < 1e-6
    cli.call("export", "frame", late, "--time", 0.9)
    assert rgb_frame(early) == rgb_frame(late)
    [detail] = cli.call("export", "plan", root / "out", "--preset", "custom")["details"]
    assert abs(detail["plan"]["duration"] - 3) < 0.04
    assert digest(cli.workspace) == before
    playback = cli.call("transport", "play", "--seconds", 0.2)
    assert len(playback["times"]) > 1 and 0.15 <= playback["position"] <= 0.25
    cli.call("transport", "seek", 0.5)
    assert abs(cli.call("transport", "step", 1)["time"] - 16 / 30) < 1e-6
    cli.call("transport", "seek", 2.9)
    cli.call("history", "undo", "--scope", "timeline")
    assert abs(cli.call("transport", "status")["time"] - 2.5) < 0.04
    cli.call("history", "redo")
    assert cli.call("timeline", "list")["segments"][1]["id"] == hold
    cli.call("timeline", "delete", hold)
    assert all(segment["kind"] != "freeze" for segment in cli.call("timeline", "list")["segments"])
    gapped = cli.call("timeline", "delete", first, "--keep-gap")
    assert gapped["segments"][0]["kind"] == "gap" and abs(gapped["segments"][0]["end"] - 0.5) < 1e-6
    assert abs(gapped["duration"] - 2.5) < 0.04
    cli.call("history", "undo", "--scope", "timeline")
    store = loads(cli.workspace.read_text())
    store["state"]["decisions"][str(source)]["timeline"]["sections"][0]["rateNumerator"] = 3
    cli.workspace.write_text(dumps(store))
    stale = digest(cli.workspace)
    cli.call("history", "undo", "--scope", "timeline", expected=("E_HISTORY", 1))
    assert digest(cli.workspace) == stale


@scenario(name="timed-edits-follow-footage", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline",), legacy_suite="extension")
def timed_edits_follow_footage(cli, root):
    clip, reference = root / "clip.mp4", root / "reference.png"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=0x283850:s=64x36:r=24:d=2",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip),
    ], check=True, timeout=15)
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=c=0xc49468:s=64x36:d=0.1",
        "-frames:v", "1", str(reference),
    ], check=True, timeout=15)
    cli.call("workspace", "init")
    cli.call("media", "add", clip, reference)
    cli.call("media", "select", clip)

    def decision():
        return loads(cli.workspace.read_text())["state"]["decisions"][str(clip)]

    # No titles: effects and retouching move, and come back with one undo, without them.
    first = cli.call("timeline", "split", 1)["segments"][0]["id"]
    cli.call("fx", "add", "blur", "--start", 1.25, "--end", 1.75)
    for start, end in ((0.25, 0.75), (1.25, 1.75)):
        cli.call("picture", "retouch", "add", "--x", 0.5, "--y", 0.5, "--radius", 0.05,
                 "--source-x", 0.3, "--source-y", 0.5, "--start", start, "--end", end)
    before = decision()
    cli.call("timeline", "delete", first)
    after = decision()
    assert [(round(x["start"], 2), round(x["end"], 2)) for x in after["retouch"]] == [(0.25, 0.75)], after["retouch"]
    assert after["retouch"][0]["id"] == before["retouch"][1]["id"]
    assert abs(after["videoFX"][0]["startTime"] - 0.25) < 0.01, after["videoFX"]
    cli.call("history", "undo", "--scope", "timeline")
    restored = decision()
    assert restored["retouch"] == before["retouch"] and restored["videoFX"] == before["videoFX"]
    assert restored["timeline"] == before["timeline"]

    # The UI's cut and delete keep a shot's own grade with the shot.
    cli.call("grade", "match", "apply", "--reference", reference, "--file", clip, "--shot", "2")

    def grades(*steps):
        value = dumps([{"action": action, "value": argument} for action, argument in steps])
        return cli.call("ui", "action", "sequence", "--value", value)["state"]["shotGradeCount"]

    cut = ("cut-at", 1.5)
    assert grades(cut) == 2
    assert grades(cut, ("delete-section", {"time": 1.25})) == 1
    assert grades(("delete-section", {"time": 1.25})) == 0
    assert grades(("delete-section", {"time": 0.5})) == 1


@scenario(name="workflow-frame-capture", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",), legacy_suite="extension")
def workflow_frame_capture(cli, root):
    clip = root / "two-scenes.mp4"
    subprocess.run([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=red:s=160x90:r=24:d=1",
        "-f", "lavfi", "-i", "color=blue:s=160x90:r=24:d=1", "-filter_complex", "[0:v][1:v]concat=n=2:v=1",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip),
    ], check=True, timeout=20)
    cli.call("workspace", "init")
    cli.call("media", "add", clip)
    cli.call("grade", "auto", "off")
    cli.call("picture", "crop", "--aspect", "1:1")
    end = cli.call("timeline", "split", 1)["splitID"]
    cli.call("timeline", "delete", end)
    last = root / "last.png"
    result = cli.call("export", "frame", last, "--time", 1)
    # The last frame of a 24 fps, 1 s timeline starts at 23/24 s, and that is the time reported.
    assert (result["width"], result["height"]) == (90, 90) and abs(result["time"] - 23 / 24) < 0.001, result
    pixels = rgb_frame(last)
    assert pixels[0] > 180 and pixels[2] < 35
    cli.call("export", "frame", last, "--time", 1, expected=("E_EXISTS", 1))

    cli.call("timeline", "reset")
    removed = cli.call("timeline", "split", 1)["splitID"]
    cli.call("timeline", "delete", removed, "--keep-gap")
    gap = root / "gap.png"
    cli.call("export", "frame", gap, "--time", 1.5)
    assert max(rgb_frame(gap)) <= 1
    cli.call("edit", "recipe", dumps({"textOverlays": [{"preset": "color-card", "start": 1, "end": 2}]}))
    title = root / "title.jpg"
    cli.call("export", "frame", title, "--time", 1.5)
    assert max(rgb_frame(title)) > 100


@scenario(name="workflow-shortcut-profile", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("shortcuts",), legacy_suite="extension")
def workflow_shortcut_profile(cli, root):
    profile = root / "shortcuts.json"
    profile.write_text(dumps({"version": 1, "overrides": {"settingsTab": {"chord": None}}}))
    valid = cli.call("shortcuts", "validate", profile, without_workspace=True)
    assert valid["valid"] and not valid["problems"]
    actions = cli.call("shortcuts", "list", "--profile", profile, without_workspace=True)["actions"]
    assert next(action for action in actions if action["id"] == "settingsTab")["bindings"] == []
    exported = root / "exported-shortcuts.json"
    cli.call("shortcuts", "export", exported, "--profile", profile, without_workspace=True)
    assert cli.call("shortcuts", "list", "--profile", exported, without_workspace=True)["actions"] == actions
    cli.call("shortcuts", "export", exported, without_workspace=True, expected=("E_EXISTS", 1))
    profile.write_text(dumps({"version": 1, "overrides": {"unknownAction": {"chord": None}}}))
    invalid = cli.call("shortcuts", "validate", profile, without_workspace=True)
    assert not invalid["valid"] and "unknownAction" in invalid["problems"][0]
    cli.call("workspace", "init")
    assert cli.call("view", "page", "settings")["page"] == "settings"

    # The guide for one screen reads the same profile. Z is Enhance here, so Fit or Actual Size has no key.
    still = root / "guide.png"
    tiny_png(still)
    cli.call("media", "add", still)
    profile.write_text(dumps({"version": 1, "overrides": {"enhance": {"chord": {"key": "z", "modifiers": 0}}}}))

    def rows(page):
        guide = cli.call("shortcuts", "list", "--profile", profile, "--page", page)
        return guide, {key["key"]: (key["id"], key.get("unavailable"))
                       for part in ("onThisScreen", "everywhere") for section in guide[part]
                       for row in section["rows"] for key in row["keys"]}

    guide, keys = rows("styles")
    assert guide["title"] == "Shortcuts in Styles" and guide["page"] == "looks"
    assert keys["Z"] == ("enhance", None) and "E" not in keys and keys["⌘E"][0] == "quickExport", keys
    assert keys["⌃3"][0] == "thirdPage" and keys["⌘2"][0] == "stylesTab" and "B" not in keys, keys
    assert keys["⌥V"] == ("toggleMatchReference", "Apply a Shot Match first"), keys
    # In Cull, Z looks closely and Space gives five stars, whatever they do elsewhere.
    keys = rows("cull")[1]
    assert keys["Z"][0] == "closeLook" and keys["Space"][0] == "toggleFiveStars" and keys["⎋"][0] == "escape", keys
    # The Project Hub has keys nobody can change.
    guide, keys = rows("hub")
    assert guide["title"] == "Shortcuts on the Project Hub"
    assert keys["1"][0] == "hubKind" and keys["↩"][0] == "hubStart" and "⌘1" not in keys, keys
    cli.call("shortcuts", "list", "--page", "nowhere", expected=("E_USAGE", 2))


@scenario(name="workflow-creative-catalog", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("looks",), legacy_suite="extension")
def workflow_creative_catalog(cli, root):
    still = root / "portrait.png"
    flat_fixture(still, "orange")
    cli.call("workspace", "init")
    cli.call("media", "add", still)
    assert cli.call("style", "inspect", "ethereal")["title"] == "Ethereal"
    assert cli.call("style", "inspect", "orange-blue")["title"] == "Orange & Blue"
    layer = {"styleKey": "violet-gold", "strength": 0.7}
    outputs = []
    for index, settings in enumerate((layer, dict(layer, texture={"glow": 0, "grain": 0.7}))):
        cli.call("edit", "recipe", dumps({"styleLayers": [settings]}))
        actual = cli.call("grade", "show")["styleLayers"][0]
        assert actual.get("texture") == settings.get("texture")
        frame = root / f"creative-{index}.png"
        cli.call("view", "render", frame, "--width", 320, "--height", 180)
        outputs.append(rgb_frame(frame))
    assert outputs[0] != outputs[1]


@scenario(name="ui-basic-actions", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("ui-actions",), legacy_suite="extension")
def ui_basic_actions(cli, root):
    actions = [
        ("drop", [str(CHART.parent)], {"folder": str(CHART.parent)}),
        ("key", {"key": "return", "file": str(PHOTO)}, {"page": "picture"}),
        ("hover-look", str(COOL), {"lookCommitted": False}),
        ("drag-crop", [0.25, 0.25, 0.5, 0.5], {"cropEdited": True}),
        ("hover-scrub", 1.5, {"playing": False, "playhead": 0}),
        ("scrub", 1.5, {"playing": False, "playhead": 1.5}),
        ("key", {"key": "grave", "file": str(PHOTO)}, {"compare": "normalized"}),
        ("key", {"key": "grave", "shift": True, "file": str(PHOTO)}, {"compare": "creative"}),
    ]
    for action, value, expected in actions:
        result = cli.call("ui", "action", action, "--value", dumps(value), without_workspace=True)
        for key, item in expected.items():
            assert result["state"][key] == item, (action, key, result["state"])


@scenario(name="shared-selection-shortcuts", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("ui-actions", "shortcuts"), legacy_suite="extension")
def shared_selection_shortcuts(cli, root):
    cli.call("workspace", "init")
    cli.call("media", "add", PHOTO, CHART)
    cli.call("media", "select", PHOTO)
    cli.call("media", "filter", "--kind", "video")
    cli.call("view", "page", "picture")
    profile = root / "shared-selection-shortcuts.json"
    profile.write_text(dumps({"version": 1, "overrides": {
        "selectVisible": {"chord": {"key": "g", "modifiers": 4}},
        "clearSelection": {"chord": {"key": "u", "modifiers": 4}},
    }}))
    before = digest(cli.workspace)
    added = cli.call("ui", "action", "key", "--profile", profile,
                     "--value", dumps({"key": "g", "control": True}))["state"]
    assert added["current"] == str(PHOTO)
    assert set(added["selected"]) == {str(PHOTO), str(CHART)}
    assert digest(cli.workspace) == before

    stored = loads(cli.workspace.read_text())
    stored["state"]["view"]["page"] = "workflows"
    cli.workspace.write_text(dumps(stored))
    before = digest(cli.workspace)
    assert cli.call("view", "status")["page"] == "automation"
    steps = [{"action": "key", "value": {"key": "u", "control": True}},
             {"action": "key", "value": {"key": "g", "control": True}}]
    applied = cli.call("ui", "action", "sequence", "--profile", profile, "--value", dumps(steps))["state"]
    assert applied["page"] == "automation" and applied["selected"] == [str(CHART)]
    assert applied["current"] == str(PHOTO) and digest(cli.workspace) == before

    cli.call("media", "filter", "--kind", "all")
    cli.call("view", "page", "media")
    files = cli.call("media", "list")["items"]
    arrow = "right" if files[0]["path"] == str(PHOTO) else "left"
    browsed = cli.call("ui", "action", "key", "--value", dumps({"key": arrow}))["state"]
    assert browsed["current"] == str(CHART) and browsed["selected"] == [str(PHOTO)]
    found = cli.call("ui", "action", "palette",
                     "--value", dumps({"query": CHART.name, "run": 0}))["state"]
    assert found["current"] == str(CHART) and found["selected"] == [str(PHOTO)]


@scenario(name="ui-shortcut-profile", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("ui-actions", "shortcuts"), legacy_suite="extension")
def ui_shortcut_profile(cli, root):
    profile = root / "remapped.json"
    profile.write_text(dumps({"version": 1, "overrides": {
        "stylesTab": {"chord": {"key": "p", "modifiers": 1}},
        "compareCreative": {"chord": {"key": "code-50", "modifiers": 0}},
    }}))

    def key(value):
        return cli.call("ui", "action", "key", "--profile", profile, "--value", dumps(value),
                        without_workspace=True)["state"]

    assert key({"key": "p", "command": True, "editingText": True})["page"] == "looks"
    assert key({"key": "p", "command": True, "modal": True})["page"] == "media"
    assert key({"key": "2", "command": True})["page"] == "media"
    assert key({"key": "ò", "physicalCode": 50, "file": str(PHOTO)})["compare"] == "creative"
    assert key({"key": "", "physicalCode": 50, "file": str(PHOTO)})["compare"] == "creative"
    assert key({"key": "ò", "physicalCode": 50, "editingText": True}).get("compare") is None
    steps = [{"action": "key", "value": {"key": "ò", "physicalCode": 50, "file": str(PHOTO)}},
             {"action": "key", "value": {"key": "ò", "physicalCode": 50, "phase": "up"}}]
    result = cli.call("ui", "action", "sequence", "--profile", profile, "--value", dumps(steps),
                      without_workspace=True)["state"]
    assert result.get("compare") is None and result["current"] == str(PHOTO)


@scenario(name="ui-edit-gestures", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("ui-actions",), legacy_suite="extension")
def ui_edit_gestures(cli, root):
    setup(cli)
    cli.call("edit", "recipe", dumps({"textOverlays": [{"preset": "copyright"}]}))
    previous = digest(cli.workspace)

    def sequence(*steps):
        value = dumps([{"action": action, "value": argument} for action, argument in steps])
        return cli.call("ui", "action", "sequence", "--value", value)["state"]

    warm = ("click-style", {"style": "warm", "clicks": 1})
    cool = ("click-style", {"style": "cool", "clicks": 2})
    dramatic = ("click-style", {"style": "dramatic", "clicks": 1})
    stack = sequence(warm, cool, ("hover-look", "ethereal"))
    assert stack["previewLook"] == "ethereal" and not stack["lookCommitted"]
    assert [layer["styleKey"] for layer in stack["styleLayers"] if layer["enabled"]] == ["warm", "cool"]
    only = sequence(warm, cool, dramatic)
    assert [(layer["styleKey"], layer["enabled"]) for layer in only["styleLayers"]] == [("dramatic", True)]
    repeated = sequence(warm, dramatic, warm)
    assert [(layer["styleKey"], layer["enabled"]) for layer in repeated["styleLayers"]] == [("warm", True)]
    replaced = sequence(warm, cool, dramatic, ("history", {"direction": "undo", "scope": "styles"}))
    assert [(layer["styleKey"], layer["enabled"]) for layer in replaced["styleLayers"]] == [("warm", True), ("cool", True)]
    original = sequence(warm, cool, ("click-style", {"style": "original", "clicks": 1}))
    assert original["styleLayers"] == []
    undone = sequence(warm, cool, ("delete-overlay", 0), ("history", {"direction": "undo", "scope": "styles"}))
    assert undone["overlayCount"] == 0
    assert [layer["styleKey"] for layer in undone["styleLayers"] if layer["enabled"]] == ["warm"]
    restored = sequence(warm, ("reset-edits", None), ("history", {"direction": "undo"}))
    assert restored["overlayCount"] == 1 and restored["styleLayers"][0]["enabled"]
    edits = (("cut-at", 1.005), ("cut-at", 2), ("delete-section", {"time": 1.5}))
    cut = sequence(*edits)
    assert abs(cut["timelineDuration"] - 3) < 0.01 and [x["sequence"] for x in cut["history"]] == [1, 2, 3]
    gap = sequence(*edits[:2], ("delete-section", {"time": 1.5, "ripple": False}))
    assert abs(gap["timelineDuration"] - 4) < 0.01
    history = sequence(*edits, ("history", {"direction": "undo", "through": 1}))
    assert abs(history["timelineDuration"] - 4) < 0.01 and not any(x["isApplied"] for x in history["history"])
    assert digest(cli.workspace) == previous


@scenario(name="ui-reset-ui", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("ui-actions",), legacy_suite="extension")
def ui_reset_ui(cli, root):
    cli.call("workspace", "init")
    cli.call("media", "add", PHOTO, CHART)
    cli.call("media", "select", PHOTO)
    cli.call("edit", "recipe", dumps({"picture": {"contrast": 0.25}}))
    cli.call("view", "page", "picture")
    cli.call("view", "lanes", "off")
    cli.call("view", "inspector", "off")
    cli.call("view", "selector", "grid", "--fraction", 0.3)
    cli.call("view", "preview", "multi")
    before = digest(cli.workspace)

    def assert_defaults(state):
        assert state["selector"] == "strip" and state["lanes"] and state["inspector"], state
        assert state["previewArrangement"] == "single" and state["page"] == "picture", state
        assert state["current"] == str(PHOTO) and state["selected"] == [str(PHOTO)], state

    assert_defaults(cli.call("ui", "action", "reset-ui")["state"])
    assert digest(cli.workspace) == before
    assert cli.call("grade", "show")["picture"]["contrast"] == 0.25

    steps = [{"action": "toggle-lanes", "value": None}, {"action": "set-selector", "value": "hidden"},
             {"action": "reset-ui", "value": None}]
    assert_defaults(cli.call("ui", "action", "sequence", "--value", dumps(steps))["state"])

    found = cli.call("ui", "action", "palette", "--value", dumps({"query": "Reset UI", "run": 0}))["state"]
    assert found["shortcutAction"] == "resetUI", found
    assert_defaults(found)
    assert digest(cli.workspace) == before


@scenario(name="format-stills", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",), legacy_suite="extension")
def format_stills(cli, root):
    cli.call("workspace", "init")
    source = root / "transparent.png"
    row = bytes([245, 50, 20, 0]) * 32 + bytes([245, 50, 20, 128]) * 32
    source.write_bytes(encode_png_bytes(64, 40, [row] * 40, color_type=6))
    cli.call("media", "add", source)
    cli.call("grade", "auto", "off")
    assert cli.call("media", "info")["format"]["container"] == "png"
    settings = {"format": "png", "longEdge": 48, "aspect": "1:1"}
    args = ("--preset", "custom", "--settings", dumps(settings))
    [detail] = cli.call("export", "plan", root / "out", *args)["details"]
    assert detail["plan"]["preservesAlpha"] and detail["plan"]["container"] == "png", detail
    [job] = cli.call("export", "run", root / "out", *args)["jobs"]
    assert job["status"] == "done" and Path(job["output"]).suffix == ".png", job
    preview = root / "preview.png"
    assert cli.call("export", "preview", preview, *args)["padding"]
    for file in (job["output"], preview):
        rgba = subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(file), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgba", "-"],
            timeout=15,
        )
        assert len(rgba) == 48 * 48 * 4, len(rgba)
        assert rgba[3] == 0 and rgba[(48 * 24 + 8) * 4 + 3] == 0
        assert abs(rgba[(48 * 24 + 36) * 4 + 3] - 128) <= 1
    capped = dumps(dict(settings, targetBytes=16000))
    problem = cli.call("export", "plan", "--preset", "custom", "--settings", capped, expected=("E_OPERATION", 1))
    assert "PNG" in problem and "size" in problem.lower()

    jpeg = {"format": "jpeg", "jpegBackground": "FFFFFF", "quality": 0.95}
    [job] = cli.call("export", "run", root / "out", "--preset", "custom", "--settings", dumps(jpeg))["jobs"]
    assert job["status"] == "done" and Path(job["output"]).suffix in (".jpg", ".jpeg"), job
    rgb = rgb_frame(job["output"])
    assert min(rgb[(64 * 20 + 8) * 3:(64 * 20 + 8) * 3 + 3]) >= 246
    second = root / "another.jpeg"
    shutil.copy(job["output"], second)
    cli.call("media", "add", second)
    assert cli.call("media", "info", second)["format"]["container"] == "jpeg"


@scenario(name="format-video", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("export",), legacy_suite="extension")
def format_video(cli, root):
    cli.call("workspace", "init")
    source = root / "camera.mkv"
    subtitle = root / "subtitle.srt"
    subtitle.write_text("1\n00:00:00,200 --> 00:00:01,500\nFixture subtitle\n")
    subprocess.run([
        "ffmpeg", "-v", "error", "-i", str(CHART), "-f", "lavfi", "-i",
        "sine=frequency=600:sample_rate=48000", "-i", str(subtitle), "-map", "0:v:0",
        "-map", "1:a:0", "-map", "2:s:0", "-t", "2", "-c:v", "copy", "-c:a", "pcm_s16le",
        "-c:s", "srt", str(source),
    ], check=True, timeout=15)
    tools = {"LUTTY_FFMPEG": shutil.which("ffmpeg"), "LUTTY_FFPROBE": shutil.which("ffprobe")}
    formats = cli.call("export", "formats", without_workspace=True, env_overrides=tools)
    assert formats["ffmpegAvailable"] and "png" in formats["stillFormats"], formats
    assert cli.call("media", "open", root)["count"] == 1
    info = cli.call("media", "info", env_overrides=tools)
    assert info["path"] == str(source) and info["kind"] == "video" and abs(info["duration"] - 2) < 0.2, info
    assert info["format"]["warnings"], info
    cli.call("grade", "auto", "off")
    assert cli.call("media", "poster", root / "poster.png", env_overrides=tools)["width"] == 320
    assert 0 < cli.call("transport", "scrub", 0.5, root / "scrub.png", env_overrides=tools)["time"] < 1
    cli.call("timeline", "split", 1, env_overrides=tools)
    for container, codec, expected in (("mov", "h264", "h264"), ("mkv", "h264", "h264"), ("mkv", "h265", "hevc")):
        data = dumps({"container": container, "codec": codec, "longEdge": 320, "audioMode": "mono"})
        args = ("--preset", "custom", "--settings", data)
        [detail] = cli.call("export", "plan", root / "out", *args, env_overrides=tools)["details"]
        assert detail["plan"]["container"] == container and detail["plan"]["codec"] == expected, detail
        [job] = cli.call("export", "run", root / "out", *args, env_overrides=tools)["jobs"]
        assert job["status"] == "done" and Path(job["output"]).suffix == "." + container, job
        raw = subprocess.check_output(
            ["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", job["output"]],
            timeout=15,
        )
        metadata = loads(raw)
        streams = {track["codec_type"]: track for track in metadata["streams"]}
        assert set(streams) == {"video", "audio"}, streams
        assert streams["video"]["codec_name"] == expected and streams["audio"]["codec_name"] == "aac"
        assert streams["video"]["width"] == 320 and streams["audio"]["channels"] == 1
        assert abs(float(metadata["format"]["duration"]) - info["duration"]) < 0.07, (info, metadata["format"])
        assert abs(float(streams["video"]["start_time"]) - float(streams["audio"]["start_time"])) < 0.05
        assert ("matroska" if container == "mkv" else "mov") in metadata["format"]["format_name"]
    unavailable = {"LUTTY_FFMPEG": str(root / "missing"), "LUTTY_FFPROBE": str(root / "missing")}
    assert not cli.call("export", "formats", without_workspace=True, env_overrides=unavailable)["ffmpegAvailable"]
    native = next((root / "out").glob("*.mov"))
    cli.call("media", "add", native)
    assert cli.call("media", "info", native, env_overrides=unavailable)["duration"] > 1.8


@scenario(name="automation-workflow", tier="full", needs_samples=True, needs_ffprobe=True, tags=("automation",), legacy_suite="extension")
def automation_workflow(cli, root):
    cli.call("workspace", "init")
    image = root / "Input.png"
    flat_fixture(image)
    cli.call("media", "add", image, CHART)
    cli.call("media", "select", image)
    cli.call("edit", "recipe", dumps({"picture": {"contrast": 0.37}}))
    baseline = digest(cli.workspace)
    original = digest(image)
    workflow = root / "Edits.json"
    document = {
        "version": 1, "id": str(uuid4()), "name": "Exposure",
        "steps": [{"id": str(uuid4()), "title": "Lighten", "dependencyNames": {}, "picture": {"exposure": 1.0}},
                  {"id": str(uuid4()), "title": "Refine", "dependencyNames": {}, "picture": {"exposure": 0.5}}],
    }
    workflow.write_text(dumps(document))
    valid = cli.call("automation", "validate", workflow, without_workspace=True)
    assert [step["title"] for step in valid["steps"]] == ["Lighten", "Refine"]
    [preview] = cli.call("automation", "preview", workflow)["items"]
    assert preview["compatible"] and preview["decision"]["picture"]["exposure"] == 0.5
    assert preview["decision"]["picture"]["contrast"] == 0.37 and digest(cli.workspace) == baseline
    [job] = cli.call("export", "batch", root / "exported", "--scope", "current",
                     "--workflow-file", workflow, "--settings", dumps({"longEdge": 120}))["jobs"]
    assert job["status"] == "done" and probe(job["output"])["width"] == 120
    assert cli.call("grade", "show")["picture"]["exposure"] == 0
    cli.call("automation", "apply", workflow)
    applied = cli.call("grade", "show")["picture"]
    assert applied["exposure"] == 0.5 and applied["contrast"] == 0.37 and digest(image) == original
    document["steps"].append({"id": str(uuid4()), "title": "Split", "dependencyNames": {},
                              "timeline": {"reset": False, "addedBoundaries": [1.0],
                                           "removedBoundaries": [], "dispositions": []}})
    workflow.write_text(dumps(document))
    baseline = digest(cli.workspace)
    preview = cli.call("automation", "preview", workflow, "--scope", "all")["items"]
    assert {row["file"]: row["compatible"] for row in preview} == {str(image): False, str(CHART): True}
    cli.call("automation", "apply", workflow, "--scope", "all", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == baseline
    batch = cli.call("export", "batch", root / "planned", "--scope", "all", "--workflow-file", workflow, "--dry-run")
    assert [job["file"] for job in batch["jobs"]] == [str(CHART)] and batch["skipped"] == [str(image)]
    assert batch["workflowSkipped"][0]["file"] == str(image)
    assert cli.call("view", "page", "automation")["page"] == "automation"
    keyboard = cli.call("ui", "action", "sequence", "--value", dumps([
        {"action": "key", "value": {"key": "7", "command": True}}, {"action": "key", "value": {"key": "2", "control": True}}]))
    assert keyboard["state"]["page"] == "automation"


@scenario(name="automation-library-and-run", tier="full", needs_samples=False, needs_ffprobe=True, tags=("automation",), legacy_suite="extension")
def automation_library_and_run(cli, root):
    cli.call("workspace", "init")
    first = root / "First still.png"
    other = root / "Other still.png"
    outside = root / "Unregistered still.png"
    missing = root / "Missing.png"
    for image in (first, other, outside):
        flat_fixture(image)
    cli.call("media", "add", first, other)
    cli.call("media", "select", other)
    baseline = digest(cli.workspace)
    source = digest(first)

    identifier = str(uuid4())
    document = {
        "version": 1, "id": identifier, "name": "Studio Lighting",
        "steps": [{"id": str(uuid4()), "title": "Lift exposure", "dependencyNames": {}, "picture": {"exposure": 0.5}}],
    }
    library = root / "workflows.json"
    library.write_text(dumps([document, dict(document, id=str(uuid4()), name="studio lighting")]))
    listed = cli.call("automation", "list", "--library", library, without_workspace=True)["workflows"]
    assert listed[0]["id"].lower() == identifier and len(listed) == 2
    reason = cli.call("automation", "inspect", "Studio Lighting", "--library", library,
                      without_workspace=True, expected=("E_AUTOMATION", 1))
    assert "workflow ID" in reason
    details = cli.call("automation", "inspect", identifier, "--library", library, without_workspace=True)
    assert details["workflow"]["steps"][0]["picture"] == {"exposure": 0.5}
    assert details["summary"]["name"] == "Studio Lighting"
    portable = root / "Portable.json"
    cli.call("automation", "export", identifier, portable, "--library", library, without_workspace=True)
    assert cli.call("automation", "validate", portable, without_workspace=True)["id"].lower() == identifier
    cli.call("automation", "export", identifier, portable, "--library", library,
             without_workspace=True, expected=("E_EXISTS", 1))

    saved = ("--saved", "--library", library)
    [single] = cli.call("automation", "preview", identifier, *saved, "--file", first)["items"]
    assert single["file"] == str(first) and single["compatible"]
    manifest = root / "assets.json"
    manifest.write_text(dumps([first.name, first.name, outside.name, missing.name]))
    preview = cli.call("automation", "preview", portable, "--files-from", manifest)["items"]
    assert [row["file"] for row in preview] == [str(first), str(outside), str(missing)]
    assert [row["compatible"] for row in preview] == [True, False, False]
    assert digest(cli.workspace) == baseline
    cli.call("automation", "apply", portable, "--files-from", manifest, expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == baseline
    cli.call("automation", "apply", portable, "--file", first, "--scope", "all", expected=("E_USAGE", 2))
    cli.call("automation", "apply", identifier, *saved, "--files-from", "-", stdin=str(first) + "\0")
    assert cli.call("grade", "show", "--file", first)["picture"]["exposure"] == 0.5
    assert cli.call("grade", "show", "--file", other).get("picture", {}).get("exposure", 0) == 0
    assert digest(first) == source

    output = root / "Renders"
    before = digest(cli.workspace)
    dry = cli.call("automation", "run", identifier, output, *saved, "--files-from", manifest, "--dry-run")
    assert [job["file"] for job in dry["jobs"]] == [str(first), str(outside)]
    assert dry["workflow"]["id"].lower() == identifier
    assert dry["workflowSkipped"][0]["file"] == str(missing)
    assert not output.exists() and digest(cli.workspace) == before
    cli.call("automation", "run", portable, output, "--file", outside, "--dry-run", "--enqueue",
             expected=("E_USAGE", 2))
    cli.call("export", "batch", output, "--workflow", identifier, "--library", library,
             "--recipe-file", missing, expected=("E_USAGE", 2))
    [queued] = cli.call("automation", "run", portable, output, "--file", outside, "--enqueue",
                        "--settings", dumps({"longEdge": 96}))["jobs"]
    finished = cli.call("export", "wait", queued["id"], "--seconds", 20)
    assert finished["status"] == "done" and probe(finished["output"])["width"] == 96
    [again] = cli.call("export", "batch", output, "--workflow", identifier, "--library", library,
                       "--files-from", "-", stdin=str(outside))["jobs"]
    assert again["status"] == "done" and again["output"] != finished["output"]
    assert cli.call("media", "list")["count"] == 2
