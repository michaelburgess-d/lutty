#!/usr/bin/env python3
"""Black-box tests for the versioned Lutty command contract."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from uuid import uuid4
import zlib

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = ROOT / "Samples"
PHOTO = SAMPLES / "Media/Sony-a7IV.ARW"
CHART = SAMPLES / "Media/SLog3-Cine-MovingChart.mp4"
WARM = SAMPLES / "Looks/Warm.cube"
COOL = SAMPLES / "Looks/Cool.cube"


class Pending(Exception):
    pass


class CLI:
    def __init__(self, binary, workspace):
        self.binary = binary
        self.workspace = workspace

    def call(self, *args, expected=None, without_workspace=False, stdin=None, env_overrides=None):
        prefix = [self.binary, "--json"]
        if not without_workspace:
            prefix += ["--workspace", self.workspace]
        environment = dict(os.environ, LUTTY_CACHE_DIR=str(self.workspace.parent / "previews"),
                           LUTTY_ANALYSIS_CACHE_DIR=str(self.workspace.parent / "analysis"),
                           LUTTY_AUTO_BIAS_DIR=str(self.workspace.parent / "auto-bias"),
                           LUTTY_SETTINGS_DIR=str(self.workspace.parent / "settings"),
                           LUTTY_EXPORT_SETS_DIR=str(self.workspace.parent / "export-sets"),
                           LUTTY_EXPORT_PRESETS_PATH=str(self.workspace.parent / "ExportPresets.json"))
        if env_overrides:
            environment.update(env_overrides)
        process = subprocess.run([*prefix, *map(str, args)], input=stdin, capture_output=True, text=True, timeout=90, env=environment)
        try:
            envelope = json.loads(process.stdout)
        except ValueError as error:
            raise AssertionError(f"{args}: invalid JSON: {process.stdout} {process.stderr}") from error
        assert envelope["version"] == 1, envelope
        if expected:
            code, status = expected
            assert process.returncode == status and not envelope["ok"], (args, process.returncode, envelope)
            assert envelope["error"]["code"] == code, envelope
            return envelope["error"]["message"]
        if process.returncode == 3 and envelope.get("error", {}).get("code") == "E_NOT_IMPLEMENTED":
            raise Pending(envelope["error"]["message"])
        assert process.returncode == 0 and envelope["ok"], (args, envelope, process.stderr)
        return envelope["result"]


def probe(path):
    result = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0",
                                      "-show_streams", "-of", "json", str(path)], timeout=20)
    return json.loads(result)["streams"][0]


def digest(path):
    return hashlib.sha256(path.read_bytes()).digest()


def write_jpeg_with_gps(path, latitude=None, longitude=None):
    """Write a minimal valid 1x1 JPEG with optional EXIF APP1 GPS tags readable by ImageIO."""
    body = bytes.fromhex(
        "ffdb004300" + "08" * 64 +
        "ffc0000b080001000101011100" +
        "ffc40014000100000000000000000000000000000000" +
        "ffc40014100100000000000000000000000000000000" +
        "ffda0008010100003f007fffd9"
    )
    app1 = b""
    if latitude is not None and longitude is not None:
        def dms_rationals(degrees):
            total_micro_sec = round(abs(degrees) * 3600 * 1_000_000)
            deg, rem = divmod(total_micro_sec, 3600 * 1_000_000)
            minutes, micro_sec = divmod(rem, 60 * 1_000_000)
            return struct.pack(">IIIIII", deg, 1, minutes, 1, micro_sec, 1_000_000)

        lat_ref = b"S\x00\x00\x00" if latitude < 0 else b"N\x00\x00\x00"
        lon_ref = b"W\x00\x00\x00" if longitude < 0 else b"E\x00\x00\x00"
        tiff = (
            b"MM\x00\x2a\x00\x00\x00\x08"
            + struct.pack(">HHHIII", 1, 0x8825, 4, 1, 26, 0)
            + struct.pack(">H", 4)
            + struct.pack(">HHI", 0x0001, 2, 2) + lat_ref
            + struct.pack(">HHII", 0x0002, 5, 3, 80)
            + struct.pack(">HHI", 0x0003, 2, 2) + lon_ref
            + struct.pack(">HHII", 0x0004, 5, 3, 104)
            + struct.pack(">I", 0)
            + dms_rationals(latitude)
            + dms_rationals(longitude)
        )
        payload = b"Exif\x00\x00" + tiff
        app1 = b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload
    path.write_bytes(b"\xff\xd8" + app1 + body)


def write_jpeg_with_camera(path, make=None, model=None):
    """Write a minimal valid 1x1 JPEG with optional EXIF APP1 Make/Model tags readable by ImageIO."""
    body = bytes.fromhex(
        "ffdb004300" + "08" * 64 +
        "ffc0000b080001000101011100" +
        "ffc40014000100000000000000000000000000000000" +
        "ffc40014100100000000000000000000000000000000" +
        "ffda0008010100003f007fffd9"
    )
    app1 = b""
    tags = []
    if make is not None:
        tags.append((0x010F, make))
    if model is not None:
        tags.append((0x0110, model))
    if tags:
        data_offset = 8 + 2 + 12 * len(tags) + 4
        entries = bytearray()
        extra = bytearray()
        for tag_id, value in tags:
            raw = value.encode("ascii") + b"\x00"
            count = len(raw)
            if count <= 4:
                entries += struct.pack(">HHI", tag_id, 2, count) + raw.ljust(4, b"\x00")
            else:
                entries += struct.pack(">HHII", tag_id, 2, count, data_offset + len(extra))
                extra += raw
                if len(extra) % 2 == 1:
                    extra += b"\x00"
        tiff = b"MM\x00\x2a" + struct.pack(">IH", 8, len(tags)) + bytes(entries) + struct.pack(">I", 0) + bytes(extra)
        payload = b"Exif\x00\x00" + tiff
        assert len(payload) + 2 <= 0xFFFF
        app1 = b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload
    path.write_bytes(b"\xff\xd8" + app1 + body)


def contract(cli, root):
    inventory = cli.call("capabilities", without_workspace=True)
    commands = {entry["command"]: entry for entry in inventory["commands"]}
    assert len(commands) == len(inventory["commands"])
    assert {entry["status"] for entry in commands.values()} <= {"ready", "partial", "planned"}
    assert {"media open", "media cull analyze", "media cull list", "media cull groups",
            "media cull auto-pick", "media cull reject-flagged",
            "look preview", "grade auto", "picture crop", "transport scrub",
            "export run", "ui screenshot"} <= commands.keys()
    assert commands["auto bias set"]["usage"] == (
        "auto bias set JSON [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video] [--strength N]"
    ), commands["auto bias set"]
    assert commands["auto bias remove"]["usage"] == (
        "auto bias remove [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video]"
    ), commands["auto bias remove"]
    assert commands["audio profile"]["usage"] == (
        "audio profile [--file PATH | --scope SCOPE] [--track SPEC] [--no-cache]"
    ), commands["audio profile"]
    assert commands["audio match"]["usage"] == (
        "audio match [--file PATH | --scope SCOPE] [--mode off|levels|tone] [--reference PATH] [--keep-reference] [--speech-target LUFS] [--ambience-offset DB] [--max-boost DB] [--track SPEC] [--dry-run] [--no-cache]"
    ), commands["audio match"]
    for entry in inventory["commands"]:
        result = subprocess.run([cli.binary, *entry["command"].split(), "--help"], capture_output=True, text=True)
        assert result.returncode == 0 and result.stdout.strip() == entry["usage"], entry
    cli.call("media", "open", expected=("E_USAGE", 2))
    cli.call("workspace", "status", expected=("E_WORKSPACE", 1))
    cli.call("workspace", "init")
    cli.call("workspace", "init", expected=("E_EXISTS", 1))
    cli.call("view", "pan", "nan", "0", expected=("E_USAGE", 2))
    baseline = digest(cli.workspace)
    if commands["workspace recent"]["status"] == "planned":
        cli.call("workspace", "recent", expected=("E_NOT_IMPLEMENTED", 3))
        assert digest(cli.workspace) == baseline


def media(cli, root):
    cli.call("workspace", "init")
    folder = root / "footage with spaces"
    folder.mkdir()
    clip = shutil.copy(CHART, folder / "a.mp4")
    photo = shutil.copy(PHOTO, folder / "b.ARW")
    bins = [folder / part for part in ("sub", ".hidden", "Lutty Export", "export", "export-batch")]
    for path in bins:
        path.mkdir()
        shutil.copy(CHART, path / "skip.mp4")
    assert cli.call("media", "open", folder)["count"] == 2
    view = cli.call("media", "open", folder, "--recursive")
    assert [p["name"] for p in view["items"]] == ["a.mp4", "b.ARW", "skip.mp4"], view
    assert cli.call("media", "list", "--kind", "still", "--search", "B.")["count"] == 1
    assert cli.call("media", "filter", "--kind", "still")["count"] == 1
    assert cli.call("media", "move", "next")["current"] == str(photo)
    cli.call("media", "filter", "--kind", "all", "--sort", "name")
    assert cli.call("media", "select", clip, "--extend")["current"] == str(clip)
    assert set(cli.call("workspace", "status")["selected"]) == {str(clip), str(photo)}
    assert cli.call("media", "info")["duration"] == 4
    cli.call("media", "drop", CHART, WARM)
    assert cli.call("media", "info")["dropped"]
    assert cli.call("grade", "show")["look"] == str(WARM)
    assert cli.call("grade", "show")["input"] == "slog3Cine"
    assert cli.call("media", "add", CHART)["count"] == 4
    Path(photo).unlink()
    assert cli.call("media", "info", photo)["missing"]


def concurrent(cli, root):
    cli.call("workspace", "init")
    cases = [root / f"{index}.mp4" for index in range(8)]
    for case in cases:
        shutil.copy(CHART, case)
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda path: cli.call("media", "add", path), cases))
    assert cli.call("media", "list")["count"] == len(cases)


def setup(cli):
    cli.call("workspace", "init")
    cli.call("media", "open", SAMPLES / "Media")
    cli.call("look", "import", SAMPLES / "Looks")
    cli.call("media", "select", CHART)


def grade_and_view(cli, root):
    setup(cli)
    assert cli.call("look", "list", "--search", "oo")[0]["title"] == "Cool"
    assert cli.call("style", "inspect", "Warm")["path"] == str(WARM)
    assert cli.call("style", "inspect", "mono")["title"] == "Mono"
    methods = cli.call("style", "methods")
    assert methods["default"] == "balanced"
    assert {m["id"] for m in methods["methods"]} == {"balanced", "subtle", "levels"}
    measured = cli.call("style", "auto", "--method", "subtle", "--controls", "exposure", "--dry-run")
    assert measured["method"] == "subtle" and measured["files"] == [str(CHART)]
    assert cli.call("view", "page", "styles")["page"] == "looks"
    bad = root / "bad.cube"
    bad.write_text("LUT_3D_SIZE 3\n0 0 0\n")
    assert cli.call("look", "import", bad)[0]["status"] == "unsupported"
    cli.call("look", "select", "bad", expected=("E_LOOK", 1))
    cli.call("look", "select", "Warm", "--strength", 0.85)
    cli.call("grade", "input", "slog3-cine")
    cli.call("grade", "auto", "off")
    cli.call("picture", "crop", "--aspect", "1:1")
    original = digest(cli.workspace)
    warm, cool, normalized, zero = [root / (name + ".png") for name in ("warm", "cool", "base", "zero")]
    assert cli.call("look", "preview", "Warm", warm)["width"] == 360
    cli.call("look", "preview", "Cool", cool)
    cli.call("look", "compare", "normalized", normalized)
    cli.call("look", "preview", "Warm", zero, "--strength", 0)
    assert len({digest(warm), digest(cool), digest(normalized)}) == 3
    assert digest(zero) == digest(normalized)
    assert digest(cli.workspace) == original
    cli.call("look", "preview", "Warm", warm, expected=("E_EXISTS", 1))
    cli.call("look", "preview", "Warm", root / "thumb.png", "--long-edge", 160)
    assert probe(root / "thumb.png")["width"] == 160
    for page in ["media", "looks", "picture", "text", "export", "batch", "generation", "automation", "settings"]:
        assert cli.call("view", "page", page)["page"] == page
        assert cli.call("grade", "show")["crop"] == "1:1"
    # Workflows and Repeat are one page named "automation"; Scheme 2 (UX-024) maps ⌥⌘8 to Workflows, ⌘9 to Export,
    # ⌘? to Help, and ⌥⌘? to Updates.
    assert cli.call("view", "page", "workflows")["page"] == "automation"
    workflow_key = '{"key":"8","command":true,"option":true}'
    assert cli.call("ui", "action", "key", "--value", workflow_key)["state"]["page"] == "automation"
    export_key = '{"key":"9","command":true}'
    assert cli.call("ui", "action", "key", "--value", export_key)["state"]["page"] == "export"
    help_key = '{"key":"?","command":true}'
    assert cli.call("ui", "action", "key", "--value", help_key)["state"]["page"] == "help"
    updates_key = '{"key":"?","command":true,"option":true}'
    assert cli.call("ui", "action", "key", "--value", updates_key)["state"]["page"] == "updates"
    import_key = '{"key":"i","command":true,"shift":true}'
    assert cli.call("ui", "action", "key", "--value", import_key)["state"]["shortcutAction"] == "importMedia"
    render = root / "viewer.png"
    assert cli.call("view", "render", render, "--width", 640, "--height", 480)["height"] == 480
    cli.call("view", "zoom", 3)
    cli.call("view", "pan", 120, -80)
    moved = root / "viewer-panned.png"
    cli.call("view", "render", moved, "--width", 640, "--height", 480)
    assert digest(render) != digest(moved)
    assert cli.call("view", "zoom", "fit")["pan"] == [0, 0]
    renderings = {}
    for rendering in ("neutral", "standard", "punchy"):
        assert cli.call("grade", "input", "slog3-cine", "--rendering", rendering)["rendering"] == rendering
        renderings[rendering] = root / f"{rendering}.png"
        cli.call("look", "compare", "normalized", renderings[rendering])
    assert len({digest(path) for path in renderings.values()}) == 3
    assert digest(renderings["standard"]) == digest(normalized)
    assert cli.call("grade", "input", "slog3-gamut3")["rendering"] == "punchy"
    cli.call("grade", "input", "slog3-cine", "--rendering", "vivid", expected=("E_USAGE", 2))
    cli.call("grade", "input", "display", "--rendering", "punchy", expected=("E_USAGE", 2))
    cli.call("grade", "input", "slog3-cine", "--rendering", "standard")
    cli.call("look", "remove", "Warm")
    assert cli.call("grade", "show").get("look") is None
    # Camera RAW scene development is for Sony RAW stills, with the log renderings.
    cli.call("grade", "input", "camera-raw", expected=("E_USAGE", 2))
    cli.call("media", "select", PHOTO)
    cli.call("grade", "input", "slog3-cine", expected=("E_USAGE", 2))
    scene = cli.call("grade", "input", "camera-raw", "--rendering", "punchy")
    assert scene["input"] == "cameraRaw" and scene["rendering"] == "punchy", scene
    raw_scene, raw_camera = root / "raw-scene.png", root / "raw-camera.png"
    cli.call("view", "render", raw_scene, "--width", 320, "--height", 240)
    cli.call("grade", "input", "display")
    cli.call("view", "render", raw_camera, "--width", 320, "--height", 240)
    assert digest(raw_scene) != digest(raw_camera)


def batch_apply(cli, root):
    setup(cli)
    cli.call("media", "select", PHOTO, CHART)
    cli.call("picture", "crop", "--aspect", "9:16")
    cli.call("look", "select", "Warm", "--strength", 0.5)
    baseline = digest(cli.workspace)
    assert len(cli.call("look", "apply", "--scope", "selection", "--dry-run")["targets"]) == 2
    assert digest(cli.workspace) == baseline
    cli.call("look", "apply", "--scope", "selection", "--include-input")
    still = cli.call("grade", "show", "--file", PHOTO)
    assert still["crop"] == "original" and still["input"] == "display" and still["look"] == str(WARM)
    assert cli.call("grade", "show", "--file", CHART)["crop"] == "9:16"
    cli.call("media", "filter", "--kind", "video")
    assert cli.call("look", "apply", "--scope", "filtered")["targets"] == [str(CHART)]
    assert digest(PHOTO).hex() == "73c79fd9fbd73dff89548b611aaedc3c5a7e3412ec190c23881ea8434ff2214c"


def transport(cli, root):
    setup(cli)
    assert cli.call("transport", "status")["fps"] == 24
    assert abs(cli.call("transport", "seek", 1.75)["time"] - 1.75) < 0.05
    png = root / "scrub.png"
    assert abs(cli.call("transport", "scrub", 2, png)["time"] - 2) < 0.05
    assert png.is_file()
    assert abs(cli.call("transport", "step", -1)["time"] - (2 - 1 / 24)) < 0.003
    for rate in (0.1, 0.33, 1, 1.5, 2, 3):
        cli.call("transport", "seek", 0.25)
        cli.call("transport", "speed", rate)
        playback = cli.call("transport", "play", "--seconds", 0.8 if rate == 0.1 else 0.35)
        assert playback["speed"] == rate and playback["muted"] == (rate != 1)
        times = playback["times"]
        assert len(times) >= 2 and times[-1] > times[0] and times == sorted(times), playback
    assert cli.call("transport", "pause")["playing"] is False


def exports(cli, root):
    setup(cli)
    cli.call("look", "select", "Cool")
    cli.call("media", "select", PHOTO, CHART)
    cli.call("look", "apply", "--scope", "selection")
    directory = root / "exports"
    preset_ids = {p["id"] for p in cli.call("export", "presets", without_workspace=True)}
    assert {"instagram-feed", "instagram-portrait", "instagram-reel", "instagram-story", "youtube-1080p", "youtube-4k",
            "whatsapp", "high-def-image", "high-def-video", "custom"} <= preset_ids
    assert cli.call("export", "preset", "instagram-reel", without_workspace=True)["height"] == 1920
    assert cli.call("export", "preset", "instagram-portrait", without_workspace=True)["height"] == 1440
    dry = cli.call("export", "plan", directory, "--preset", "high-def-image", "--scope", "selection")
    assert {Path(job["output"]).suffix for job in dry["jobs"]} == {".tiff", ".jpg"}
    assert dry["skipped"] == [str(CHART)] and not directory.exists()
    result = cli.call("export", "run", directory, "--scope", "selection")
    assert not result["failures"] and len(result["jobs"]) == 2
    outputs = {Path(job["output"]).suffix: Path(job["output"]) for job in result["jobs"]}
    assert probe(outputs[".jpg"])["width"] == 7008
    video = probe(outputs[".mp4"])
    assert video["codec_name"] == "h264" and video["color_space"] == "bt709"
    assert abs(float(video["duration"]) - 3) < 0.1
    before = digest(outputs[".mp4"])
    again = cli.call("export", "run", directory)["jobs"][0]
    assert Path(again["output"]).stem.endswith("-1") and digest(outputs[".mp4"]) == before
    assert len(cli.call("export", "queue")) == 3
    corrupted = root / "broken.mp4"
    corrupted.write_bytes(b"broken")
    cli.call("media", "add", corrupted)
    cli.call("media", "select", corrupted, PHOTO)
    partial = cli.call("export", "run", directory, "--scope", "selection")
    assert [job["status"] for job in partial["jobs"]] == ["failed", "done"]
    assert not Path(partial["jobs"][0]["output"]).exists()
    direct = root / "direct.jpg"
    cli.call("frame", PHOTO, direct, "--lut", WARM, without_workspace=True)
    assert probe(direct)["width"] == 7008


def bundled_examples(cli, root):
    cli.call("workspace", "init")
    folder = SAMPLES / "Extra"
    listing = cli.call("media", "open", folder)
    assert {item["name"] for item in listing["items"]} == {
        "Lavender-Rec709.mp4", "Lavender-SLog3-Cine-Derived.mp4", "Lavender-Stereo-Demo.mp4",
        "Pacific-Arena-Cove-Stereo.mp4", "Sony-RX100V-Flower.ARW",
    }
    clip = folder / "Pacific-Arena-Cove-Stereo.mp4"
    cli.call("media", "select", clip)
    waveform = cli.call("audio", "waveform", "--bins", 64)
    assert waveform["channelCount"] == 2 and len(waveform["left"]) == len(waveform["right"]) == 64
    assert max(waveform["left"]) > 0.05 and max(abs(l - r) for l, r in zip(waveform["left"], waveform["right"])) > 0.03
    derived = folder / "Lavender-SLog3-Cine-Derived.mp4"
    cli.call("media", "select", derived)
    assert cli.call("grade", "show")["input"] == "slog3Cine"
    assert "10" in probe(derived)["pix_fmt"]
    result = cli.call("transport", "scrub", 0.75, root / "lavender.png")
    assert abs(result["time"] - 0.75) < 0.1
    cli.call("media", "select", folder / "Sony-RX100V-Flower.ARW")
    preview = root / "flower.jpg"
    cli.call("look", "compare", "normalized", preview)
    assert probe(preview)["width"] >= 4000


def audio_editing(cli, root):
    source = SAMPLES / "Extra/Lavender-Stereo-Demo.mp4"
    cli.call("workspace", "init")
    cli.call("media", "add", source, CHART)
    cli.call("media", "select", source)
    waveform = cli.call("audio", "waveform", "--bins", 64)
    assert waveform["channelCount"] == 2
    assert len(waveform["left"]) == len(waveform["right"]) == 64
    assert max(waveform["left"]) > 0.05 and waveform["left"] != waveform["right"]
    assert cli.call("audio", "waveform", "--file", CHART) == {"channelCount": 0, "left": [], "right": []}
    cli.call("audio", "set", '{"voiceMode":"reduce","normalizeLoudness":true,"leftMuted":true,"bassDB":3,"highPassHz":80}')
    cli.call("audio", "set", '{"lowMidDB":2,"leftEQ":{"bassDB":6,"highMidDB":-2},"rightEQ":{"bassDB":-4,"trebleDB":3}}')
    cli.call("audio", "set", '{"leftEQ":{"midDB":1},"rightEQ":{"lowMidDB":4}}')
    previous = cli.call("audio", "show")
    assert previous["voiceMode"] == "reduce" and previous["normalizeLoudness"] and previous["leftMuted"]
    assert previous["bassDB"] == 3 and previous["lowMidDB"] == 2 and previous["highPassHz"] == 80
    assert previous["leftEQ"] == {"bassDB": 6, "highMidDB": -2, "midDB": 1}
    assert previous["rightEQ"] == {"bassDB": -4, "trebleDB": 3, "lowMidDB": 4}
    cli.call("audio", "set", '{"gainDB":30}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"leftEQ":{"bassDB":13}}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"rightEQ":{"midDB":true}}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"highPassHz":10}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"highPassHz":250}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"highPassHz":true}', expected=("E_USAGE", 2))
    assert cli.call("audio", "show") == previous
    recipe = root / "audio-recipe.json"
    cli.call("recipe", "save", "Audio settings", recipe, "--groups", "audio")
    cli.call("audio", "set", "null")
    assert cli.call("audio", "show")["voiceMode"] == "off"
    assert "highPassHz" not in cli.call("audio", "show")
    cli.call("edit", "recipe", "--recipe-file", recipe)
    assert cli.call("audio", "show") == previous
    cli.call("audio", "set", '{"highPassHz":null}')
    assert "highPassHz" not in cli.call("audio", "show")
    cli.call("audio", "set", '{"bassDB":-2,"highMidDB":-1,"rightEQ":{"lowMidDB":null}}')
    linked = cli.call("audio", "show")
    assert linked["bassDB"] == -2 and linked["highMidDB"] == -1
    assert linked["leftEQ"] == {"midDB": 1} and linked["rightEQ"] == {"trebleDB": 3}
    cli.call("audio", "set", '{"leftEQ":null}')
    assert "leftEQ" not in cli.call("audio", "show")
    presets = {item["id"]: item for item in cli.call("audio", "presets", without_workspace=True)}
    assert {"flat", "treble", "bass", "w", "v", "voice", "jazz", "rock", "classical", "lessboomy"} <= presets.keys()
    cli.call("audio", "preset", "voice", "--channel", "left")
    voice = cli.call("audio", "show")
    assert voice["leftEQ"]["highMidDB"] == presets["voice"]["gains"]["highMidDB"]
    assert voice["rightEQ"] == {"trebleDB": 3} and voice["voiceMode"] == "reduce"
    cli.call("audio", "preset", "flat")
    flat = cli.call("audio", "show")
    assert "leftEQ" not in flat and "rightEQ" not in flat and flat["leftMuted"]
    assert flat["bassDB"] == flat["midDB"] == flat["trebleDB"] == 0
    assert "eqPresetID" not in flat
    # Wave 3 (UX-072): lessboomy EQ preset and optional eqPresetID provenance in audio CLI JSON.
    cli.call("audio", "preset", "lessboomy")
    less_boomy = cli.call("audio", "show")
    assert less_boomy["bassDB"] == -6 and less_boomy["lowMidDB"] == -3 and less_boomy["midDB"] == 0, less_boomy
    assert less_boomy["eqPresetID"] == "lessboomy", less_boomy
    cli.call("audio", "set", '{"bassDB":-4}')
    modified_eq = cli.call("audio", "show")
    assert modified_eq["bassDB"] == -4 and modified_eq["eqPresetID"] == "lessboomy", modified_eq
    cli.call("audio", "set", '{"eqPresetID":null}')
    assert "eqPresetID" not in cli.call("audio", "show")
    cli.call("audio", "set", '{"eqPresetID":"less-boomy"}')
    assert cli.call("audio", "show")["eqPresetID"] == "lessboomy"
    cli.call("audio", "set", '{"eqPresetID":"unknown-curve"}', expected=("E_USAGE", 2))
    cli.call("audio", "preset", "flat")
    assert "eqPresetID" not in cli.call("audio", "show")
    cli.call("audio", "set", '{"removed":true}')
    job = cli.call("export", "run", root / "out", "--preset", "whatsapp-480p")["jobs"][0]
    assert job["status"] == "done", job
    tracks = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries",
                                      "stream=index", "-of", "csv=p=0", job["output"]], timeout=20)
    assert not tracks.strip()


def preview_and_tutorial(cli, root):
    cli.call("workspace", "init")
    cli.call("view", "fullscreen", "on", expected=("E_USAGE", 2))
    cli.call("media", "add", CHART)
    cli.call("media", "select", CHART)
    media_layout = cli.call("view", "layout", "--width", 900, "--height", 600)
    assert cli.call("view", "page", "help")["page"] == "help"
    # Help shows the shared preview and tray, with clip timeline lanes starting hidden by default (plan 57 D / UX-020).
    help_layout = cli.call("view", "layout", "--width", 900, "--height", 600)
    assert help_layout["surface"] == "stage" and help_layout["showsInspector"] and help_layout["showsPreviewControls"]
    assert help_layout["traySelector"] == "choose" and help_layout["trayTransport"] == "clip"
    assert not help_layout["lanes"] and not help_layout["showsLanes"] and help_layout["lanesCollapsed"]
    assert help_layout["mediaSelectorTop"] == media_layout["mediaSelectorTop"]
    assert help_layout["trayHeight"] == 34 + help_layout["filmstripHeight"]
    assert help_layout["canvasHeight"] == help_layout["transportTop"] == help_layout["previewControlsTop"]
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    assert not cli.call("view", "layout", "--width", 900, "--height", 600)["showsInspector"]
    assert cli.call("view", "inspector", "on")["layout"]["inspector"]
    assert cli.call("view", "fullscreen", "on") == {"previewMode": "fullscreen", "page": "media"}
    layout = cli.call("view", "layout", "--width", 900, "--height", 600)
    assert not layout["showsInspector"] and not layout["showsRail"] and not layout["showsFilmstrip"]
    assert layout["showsTransport"] and layout["canvasHeight"] == layout["transportTop"]
    assert cli.call("ui", "action", "key", "--value", '{"key":"escape"}')["state"]["previewMode"] == "editor"
    assert cli.call("view", "fullscreen", "off")["previewMode"] == "editor"
    assert cli.call("view", "layout")["showsFilmstrip"]
    steps = [dict(action="scrub", value=0.75), dict(action="open-cleanup", value=None)]
    cleanup = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert cleanup["page"] == "generation" and cleanup["cleanupSource"] == str(CHART)
    assert abs(cleanup["cleanupSourceTime"] - 0.75) < 0.01
    cut = cli.call("timeline", "split", 1)
    cli.call("timeline", "delete", cut["splitID"], "--keep-gap")
    steps[0]["value"] = 1.5
    cleanup = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert cleanup["page"] == "generation" and "cleanupSourceTime" not in cleanup

    def tutorial(*args, **kwargs):
        return cli.call("tutorial", *args, without_workspace=True, **kwargs)

    assert [guide["id"] for guide in tutorial("list")["tutorials"]] == [
        "video", "photo", "batch", "workflows", "unify", "cull", "shot-match", "stabilise", "speed",
        "smart-masks", "depth"]
    fix_part = tutorial("list", "--group", "fix-part")["tutorials"]
    assert [g["id"] for g in fix_part] == ["smart-masks", "depth"]
    checked = tutorial("check")
    assert checked["ok"] and checked["checked"] == 11 and checked["problems"] == []
    guide = tutorial("show", "video")
    assert guide["stepCount"] == 14
    assert [step["action"] for step in guide["steps"]] == [
        "tab:media", "example:video", "play", "scrub", "split", "tab:looks", "style:warm", "tab:picture",
        "crop:1:1", "apply-crop", "tab:export", "preset:whatsapp-480p", "export-scope", "export",
    ]
    events = root / "tutorial-events.json"
    events.write_text(json.dumps([step["action"] for step in guide["steps"]]))
    result = tutorial("verify", "video", events)
    assert result == {"guide": "video", "complete": True, "completedSteps": 14, "skippedSteps": 0, "totalSteps": 14, "ignoredEvents": 0}
    events.write_text(json.dumps(["play", "tab:media", "split", "example:video"]))
    result = tutorial("verify", "video", events)
    assert not result["complete"] and result["completedSteps"] == 2 and result["ignoredEvents"] == 2
    assert result["nextStep"]["action"] == "play"
    events.write_text(json.dumps(["unknown"]))
    tutorial("verify", "video", events, expected=("E_USAGE", 2))
    batch = tutorial("show", "batch")
    assert batch["title"] == "Edit Many at Once" and batch["stepCount"] == 6
    assert [step["action"] for step in batch["steps"]] == [
        "tab:batch", "select:2", "apply-kind:Enhance", "apply", "batch-preset:whatsapp-480p", "batch-export",
    ]
    assert batch["steps"][1]["samples"] == ["Lavender-Rec709", "Pacific-Arena-Cove-Stereo"]
    assert batch["steps"][1]["page"] == "batch" and "samples" not in batch["steps"][0]
    events.write_text(json.dumps([step["action"] for step in batch["steps"]]))
    result = tutorial("verify", "batch", events)
    assert result == {"guide": "batch", "complete": True, "completedSteps": 6, "skippedSteps": 0, "totalSteps": 6, "ignoredEvents": 0}
    events.write_text(json.dumps(["tab:batch", "apply", "select:2", "batch-export"]))
    result = tutorial("verify", "batch", events)
    assert not result["complete"] and result["completedSteps"] == 2 and result["ignoredEvents"] == 2
    assert result["nextStep"]["action"] == "apply-kind:Enhance"
    # Plan 98 UX-218 & UX-128: verify smart-masks, depth (including "skipped"), and docs generate.
    for new_guide_id in ("smart-masks", "depth"):
        shown = tutorial("show", new_guide_id)
        actions = [step["action"] for step in shown["steps"]]
        actions[3] = "skipped"
        events.write_text(json.dumps(actions))
        verified = tutorial("verify", new_guide_id, events)
        assert verified["complete"] and verified["skippedSteps"] == 1 and verified["completedSteps"] == shown["stepCount"]
    docs_out = root / "shortcuts-ref.md"
    generated = cli.call("docs", "generate", "shortcuts", docs_out, without_workspace=True)
    assert generated["kind"] == "shortcuts" and docs_out.exists() and docs_out.stat().st_size > 100


def media_preview_layout(cli, root):
    cli.call("workspace", "init")
    # Empty library: no selector, no collapse state, and only stage tabs reserve the preview controls row.
    for page in ("media", "unify", "generation", "automation"):
        cli.call("view", "page", page)
        empty = cli.call("view", "layout", "--width", 840, "--height", 700)
        stage = page != "unify"
        assert empty["surface"] == ("stage" if stage else "storyboard"), page
        assert not empty["showsFilmstrip"] and not empty["selectorCollapsed"] and not empty["lanesCollapsed"], page
        assert empty["showsPreviewControls"] == stage, page
        assert empty["previewControlsHeight"] == (34 if stage else 0), page
        assert empty["trayHeight"] == (34 if page == "unify" else 0), page
        assert empty["pictureAnchor"] == "center", page
        for key in ("mediaSelectorTop", "timelineTop", "audioLaneTop", "momentsLaneTop"):
            assert key not in empty, (page, key)
    cli.call("view", "page", "media")
    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    clip = SAMPLES / "Extra/Pacific-Arena-Cove-Stereo.mp4"
    cli.call("media", "add", photo, clip)
    cli.call("media", "select", clip)
    video = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert video["timelineHeightClass"] == "compact", video
    tall_video = cli.call("view", "layout", "--width", 840, "--height", 860)
    assert tall_video["timelineHeightClass"] == "standard", tall_video
    # Filtering the library down to zero items keeps the selector and tray anchored.
    cli.call("media", "filter", "--search", "nonexistent-xyz")
    filtered = cli.call("view", "layout", "--width", 840, "--height", 700)
    for key in ("showsFilmstrip", "filmstripHeight", "mediaSelectorTop", "canvasHeight"):
        assert filtered[key] == video[key], key
    cli.call("media", "filter", "--search", "")
    assert video["filmstripHeight"] >= 88 and not video["showsStyleCarousel"]
    assert video["timelineTop"] - video["transportTop"] == 34
    # The preview's controls sit below the canvas, at the end of a clip's transport row.
    assert video["showsPreviewControls"] and video["previewControlsHeight"] == 0
    assert video["previewControlsTop"] == video["transportTop"] == video["canvasHeight"]
    assert video["audioLaneTop"] - video["timelineTop"] == 40
    # The tray shows the lanes and the selector, so the picture sits on the transport row.
    assert video["pictureAnchor"] == "bottom"
    click = {"action": "preview-double-click", "value": None}
    play = {"action": "key", "value": {"key": "space"}}
    single = {"action": "preview-single-click", "value": None}
    assert cli.call("ui", "action", "preview-single-click")["state"]["playing"]
    paused = cli.call("ui", "action", "sequence", "--value", json.dumps([play, single]))["state"]
    assert not paused["playing"] and paused["previewMode"] == "editor"
    two_singles = cli.call("ui", "action", "sequence", "--value", json.dumps([single, single]))["state"]
    assert not two_singles["playing"] and two_singles["previewMode"] == "editor"
    playing = cli.call("ui", "action", "sequence", "--value", json.dumps([play, click]))["state"]
    assert playing["playing"] and playing["previewMode"] == "fullscreen"
    assert cli.call("ui", "action", "preview-double-click")["state"]["previewMode"] == "fullscreen"
    assert cli.call("ui", "action", "sequence", "--value", json.dumps([click, click]))["state"]["previewMode"] == "editor"
    audio = cli.call("ui", "action", "key", "--value", '{"key":"4","command":true}')
    assert audio["state"]["page"] == "audio"
    # Hidden Scheme 1 compatibility alias (⌘0) still routes to Audio when unmapped.
    assert cli.call("ui", "action", "key", "--value", '{"key":"0","command":true}')["state"]["page"] == "audio"
    assert cli.call("view", "page", "audio")["page"] == "audio"
    assert cli.call("ui", "action", "preview-double-click")["state"]["previewMode"] == "editor"
    cli.call("view", "page", "media")
    cli.call("media", "select", photo)
    assert not cli.call("ui", "action", "preview-single-click")["state"]["playing"]
    layout = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert layout["showsStyleCarousel"] and layout["styleCarouselHeight"] > 100
    assert layout["styleCarouselTop"] == video["transportTop"]
    assert layout["filmstripHeight"] == video["filmstripHeight"]
    assert layout["styleCarouselHeight"] == 132
    # A still has no transport row, so the controls get a row of their own between the canvas and the style shelf.
    assert layout["showsPreviewControls"] and layout["previewControlsHeight"] == 34
    assert layout["previewControlsTop"] == layout["canvasHeight"] == layout["styleCarouselTop"] - 34
    assert abs(layout["canvasHeight"] + layout["previewControlsHeight"] + layout["styleCarouselHeight"]
               + layout["filmstripHeight"] - 700) < 0.01
    assert layout["pictureAnchor"] == "bottom"
    before = digest(cli.workspace)
    hover = cli.call("ui", "action", "hover-look", "--value", '"warm"')["state"]
    assert hover["previewLook"] == "warm" and not hover["lookCommitted"]
    assert digest(cli.workspace) == before
    assert cli.call("ui", "action", "toggle-media-grid")["state"]["previewGallery"] == "grid"
    assert cli.call("view", "gallery", "grid")["previewGallery"] == "grid"
    grid = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert grid["previewGallery"] == "grid"
    assert grid["filmstripHeight"] == layout["filmstripHeight"] and grid["canvasHeight"] == layout["canvasHeight"]
    assert layout["galleryRows"] == 1 and layout["galleryThumbnailScale"] == 1
    assert grid["galleryRows"] == 2 and grid["galleryThumbnailScale"] == 0.5
    cli.call("media", "select", clip)
    video_grid = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert video_grid["filmstripHeight"] == video["filmstripHeight"]
    assert video_grid["timelineTop"] == video["timelineTop"] and video_grid["galleryRows"] == 2
    # Every editing tab shares one stage: the transport and media selector keep their place across tabs.
    assert video_grid["surface"] == "stage" and video_grid["mediaSelectorTop"] == 700 - video_grid["filmstripHeight"]
    for page in ("looks", "picture", "audio", "text", "export"):
        cli.call("view", "page", page)
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["surface"] == "stage" and tab["previewGallery"] == "grid"
        for key in ("canvasHeight", "transportTop", "timelineTop", "filmstripHeight", "mediaSelectorTop"):
            assert tab[key] == video_grid[key], (page, key)
    assert cli.call("ui", "action", "toggle-media-grid")["state"]["previewGallery"] == "filmstrip"
    cli.call("view", "gallery", "grid")
    cli.call("media", "select", photo)
    still_export = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert not still_export["showsStyleCarousel"] and still_export["mediaSelectorTop"] == video_grid["mediaSelectorTop"]
    assert still_export["canvasHeight"] == layout["canvasHeight"] + layout["styleCarouselHeight"]
    # One tray on every tab, not only the editing tabs: the media selector never moves, and the transport keeps
    # its place for the same media. Unify routes the transport to its storyboard and drops the clip lanes.
    tray_keys = ("canvasHeight", "transportTop", "timelineTop", "filmstripHeight", "mediaSelectorTop",
                 "trayTop", "trayHeight")
    other_tabs = ("media", "looks", "picture", "audio", "text", "export",
                  "batch", "generation", "automation", "settings", "help", "updates")
    cli.call("media", "select", clip)
    for page in other_tabs:
        assert cli.call("view", "page", page)["page"] == page
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["trayTransport"] == "clip" and tab["previewGallery"] == "grid", page
        assert tab["traySelector"] == "choose", page
        # Plan 57 E: every non-Unify tab shows the shared preview stage and its inline controls on a clip's transport.
        assert tab["surface"] == "stage", page
        assert tab["showsPreviewControls"] and tab["previewControlsHeight"] == 0, page
        assert tab.get("previewControlsTop") == tab["transportTop"], page
        if page in ("settings", "help", "updates"):
            # Plan 57 UX-020: Settings, Help, and Updates start with clip lanes hidden without mutating stored lanes.
            assert not tab["lanes"] and not tab["showsLanes"] and tab["lanesCollapsed"], page
            assert "timelineTop" not in tab and tab["mediaSelectorTop"] == video_grid["mediaSelectorTop"], page
            assert tab["filmstripHeight"] == video_grid["filmstripHeight"], page
            assert tab["trayHeight"] == 34 + tab["filmstripHeight"], page
        else:
            if page in ("generation", "automation"):
                assert tab["audioLaneTop"] == tab["timelineTop"] + 40, page
                assert tab["audioLaneTop"] + 58 == tab["mediaSelectorTop"], page
            for key in tray_keys:
                assert tab[key] == video_grid[key], (page, key)
    assert cli.call("view", "page", "unify")["page"] == "unify"
    unify = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert unify["surface"] == "storyboard" and unify["trayTransport"] == "storyboard"
    assert unify["traySelector"] == "storyboardMembership" and "timelineTop" not in unify
    assert unify["mediaSelectorTop"] == video_grid["mediaSelectorTop"]
    assert unify["transportTop"] == unify["mediaSelectorTop"] - 34
    assert not unify["showsPreviewControls"] and "previewControlsTop" not in unify
    cli.call("media", "select", photo)
    for page in other_tabs:
        cli.call("view", "page", page)
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["trayTransport"] == "none" and "transportTop" not in tab, page
        assert tab["mediaSelectorTop"] == video_grid["mediaSelectorTop"], page
        assert tab["trayTop"] == tab["mediaSelectorTop"] and tab["trayHeight"] == tab["filmstripHeight"], page
        # Plan 57 UX-020: still PhotoStyleCarousel shows on Media and Styles in Single preview.
        assert tab["showsStyleCarousel"] == (page in ("media", "looks")), page
        assert tab["surface"] == "stage", page
        assert tab["showsPreviewControls"] and tab["previewControlsHeight"] == 34, page
        assert tab.get("previewControlsTop") == tab["canvasHeight"], page
        if page not in ("media", "looks"):
            assert tab["canvasHeight"] == layout["canvasHeight"] + layout["styleCarouselHeight"], page
    cli.call("view", "page", "unify")
    assert cli.call("view", "layout", "--width", 840, "--height", 700)["mediaSelectorTop"] == video_grid["mediaSelectorTop"]
    # The selector toggle belongs to the shared tray, so it works away from the editing tabs too.
    assert cli.call("ui", "action", "toggle-media-grid")["state"]["previewGallery"] == "filmstrip"
    cli.call("view", "gallery", "grid")
    cli.call("view", "page", "media")
    cli.call("media", "select", photo)
    cli.call("view", "fullscreen", "on")
    focused = cli.call("view", "layout", "--height", 700)
    # Full screen keeps the controls row, so Exit Full Screen stays in reach for a still as it does for a clip.
    assert focused["canvasHeight"] == 700 - 34 and focused["previewControlsTop"] == 700 - 34
    assert not focused["showsStyleCarousel"] and not focused["showsFilmstrip"]
    # Full screen centres the picture.
    assert focused["pictureAnchor"] == "center"
    # Full screen on a clip keeps the transport, lanes, and inline preview controls while hiding chrome and selector.
    cli.call("view", "fullscreen", "off")
    cli.call("media", "select", clip)
    cli.call("view", "fullscreen", "on")
    focused_clip = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert focused_clip["showsTransport"] and focused_clip["timelineTop"] == focused_clip["transportTop"] + 34
    assert focused_clip["audioLaneTop"] == focused_clip["timelineTop"] + 40
    assert focused_clip["showsPreviewControls"] and focused_clip["previewControlsTop"] == focused_clip["transportTop"]
    assert focused_clip["previewControlsHeight"] == 0
    assert not focused_clip["showsInspector"] and not focused_clip["showsRail"]
    assert not focused_clip["showsFilmstrip"] and not focused_clip["selectorCollapsed"]
    assert focused_clip["pictureAnchor"] == "center"
    cli.call("view", "fullscreen", "off")


def custom_layout(cli, root):
    """Layout preferences: selector sizes, lanes, inspector, Single and Multi, the Info overlay, reset and the gallery
    alias."""
    pages = ("media", "looks", "picture", "audio", "text", "export", "unify", "batch", "generation", "automation",
             "settings", "help", "updates")
    # Info is the only overlay: the preview's controls sit in a row below the preview and do not move.
    default_overlays = {"info": {"anchor": "bottomLeading", "hidden": True}}

    def layout():
        return cli.call("view", "layout", "--width", 840, "--height", 700)

    def stored_view():
        return json.loads(cli.workspace.read_text())["state"]["view"]

    def rewrite_view(change):
        stored = json.loads(cli.workspace.read_text())
        change(stored["state"]["view"])
        cli.workspace.write_text(json.dumps(stored))

    cli.call("workspace", "init")
    # No media: Multi has nothing to show.
    assert cli.call("view", "preview", "multi")["layout"]["arrangement"] == "multi"
    empty = layout()
    assert empty["previewArrangement"] == "multi" and "multiColumns" not in empty and not empty["showsFilmstrip"]
    cli.call("view", "selector", "hidden")
    empty_hidden = layout()
    assert not empty_hidden["showsFilmstrip"] and not empty_hidden["selectorCollapsed"]
    assert empty_hidden["pictureAnchor"] == "center"
    cli.call("view", "layout-reset")

    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    clips = [Path(shutil.copy(CHART, root / f"clip{index}.mp4")) for index in range(4)]
    cli.call("media", "add", photo, *clips)
    cli.call("media", "select", clips[0])
    default = layout()
    assert default["selector"] == "strip" and default["lanes"] and default["previewArrangement"] == "single"
    assert default["previewGallery"] == "filmstrip" and default["galleryRows"] == 1
    assert default["multiPerPage"] == 4 and default["overlays"] == default_overlays
    assert default["showsInspector"] and "gridFraction" not in default and "multiColumns" not in default
    assert default["filmstripHeight"] == 112 and default["timelineTop"] - default["transportTop"] == 34
    assert not default["selectorCollapsed"] and not default["lanesCollapsed"]
    assert default["showsPreviewControls"] and default["previewControlsTop"] == default["transportTop"]
    assert default["side"] == "right" and default["inspectorWidth"] is None
    assert default["statusTrays"] == "split"
    info_area = default["infoArea"]
    assert set(info_area.keys()) == {"identity", "scope", "applied", "mode", "progress", "recovery", "version"}, info_area
    assert info_area["identity"]["fileName"] == clips[0].name and info_area["identity"]["muted"] is False
    assert isinstance(info_area["version"], str) and info_area["version"]

    # The selector keeps its place on every tab, at every size. The grid takes its share of the column and the
    # canvas keeps at least 120 points.
    for size in ("hidden", "strip", "rows", "grid"):
        assert cli.call("view", "selector", size)["layout"]["selector"] == size
        reference = None
        for page in pages:
            cli.call("view", "page", page)
            tab = layout()
            assert tab["selector"] == size, (size, page)
            # Hidden takes no room. `selectorCollapsed` says the status line offers Show Media to bring it back.
            assert tab["selectorCollapsed"] == (size == "hidden"), (size, page)
            if size == "hidden":
                assert not tab["showsFilmstrip"] and tab["filmstripHeight"] == 0, page
                assert "mediaSelectorTop" not in tab, page
                assert "galleryRows" not in tab and "galleryThumbnailScale" not in tab, page
            else:
                assert tab["mediaSelectorTop"] + tab["filmstripHeight"] == 700, (size, page)
            if size in ("strip", "rows"):
                assert tab["filmstripHeight"] == 112 and tab["galleryRows"] == (1 if size == "strip" else 2), page
            if size == "grid":
                assert abs(tab["filmstripHeight"] - 0.45 * 700) < 0.01 and tab["gridFraction"] == 0.45, page
                assert tab["canvasHeight"] >= 120 and "galleryRows" not in tab, page
            reference = reference or tab
            assert tab["filmstripHeight"] == reference["filmstripHeight"], (size, page)
            assert abs(tab["trayTop"] + tab["trayHeight"] - 700) < 0.01, (size, page)
            # Clip lanes start hidden on Settings/Help/Updates (UX-020) and Unify uses a storyboard row, so hiding the
            # selector on those tabs centres the picture.
            lanes_hidden_tab = page in ("unify", "settings", "help", "updates")
            assert tab["pictureAnchor"] == ("center" if size == "hidden" and lanes_hidden_tab else "bottom"), (size, page)
            if page in ("settings", "help", "updates"):
                assert not tab["lanes"] and tab["lanesCollapsed"], (size, page)
            if not lanes_hidden_tab:
                for key in ("canvasHeight", "trayTop", "trayHeight", "transportTop", "timelineTop"):
                    assert tab[key] == reference[key], (size, page, key)
        cli.call("view", "page", "media")
    hidden_selector = cli.call("view", "selector", "hidden")
    assert hidden_selector["layout"]["selector"] == "hidden"
    hidden = layout()
    assert hidden["canvasHeight"] == 700 - 132 and hidden["trayHeight"] == 132 and hidden["selectorCollapsed"]
    tall = cli.call("view", "selector", "grid", "--fraction", 0.8)
    assert tall["layout"]["gridFraction"] == 0.8
    squeezed = layout()
    assert squeezed["canvasHeight"] == 120 and squeezed["filmstripHeight"] == 700 - 132 - 120
    cli.call("view", "selector", "grid", "--fraction", 0.9, expected=("E_USAGE", 2))
    cli.call("view", "selector", "huge", expected=("E_USAGE", 2))
    cli.call("view", "selector", "strip")

    # Lanes off keeps the transport row and drops the moments, video and audio lanes.
    assert not cli.call("view", "lanes", "off")["layout"]["lanes"]
    lanes_off = layout()
    assert not lanes_off["lanes"] and lanes_off["showsTransport"] and lanes_off["trayHeight"] == 34 + 112
    # The transport row stays, with the preview's controls; `lanesCollapsed` says the status line offers Show Timeline.
    assert lanes_off["lanesCollapsed"] and lanes_off["previewControlsTop"] == lanes_off["transportTop"]
    assert lanes_off["transportTop"] == lanes_off["mediaSelectorTop"] - 34
    assert lanes_off["mediaSelectorTop"] == default["mediaSelectorTop"]
    for key in ("timelineTop", "audioLaneTop", "momentsLaneTop"):
        assert key not in lanes_off, key
    cli.call("view", "page", "unify")
    storyboard = layout()
    # Unify's transport has no lanes to hide.
    assert storyboard["transportTop"] == lanes_off["transportTop"] and not storyboard["lanesCollapsed"]
    cli.call("view", "page", "media")
    assert cli.call("view", "lanes", "toggle")["layout"]["lanes"]
    restored_lanes = layout()
    assert restored_lanes["timelineTop"] == default["timelineTop"] and not restored_lanes["lanesCollapsed"]
    cli.call("view", "lanes", "maybe", expected=("E_USAGE", 2))

    # Moments lane stacks above the video and audio lanes when lanes are on, hides when lanes are off or on Unify,
    # and disappears when every moment is dismissed.
    moment_id = cli.call("media", "moments", "add", "0.75", "--start", "0.25", "--end", "1.25")["moment"]["id"]
    with_moments = layout()
    assert with_moments["momentsLaneHeight"] == 24
    assert with_moments["momentsLaneTop"] == with_moments["transportTop"] + 34
    assert with_moments["timelineTop"] == with_moments["momentsLaneTop"] + 24
    assert with_moments["audioLaneTop"] == with_moments["timelineTop"] + 40
    assert with_moments["audioLaneTop"] + 58 == with_moments["mediaSelectorTop"]
    assert with_moments["trayHeight"] == 156 + 112
    cli.call("view", "lanes", "off")
    moments_lanes_off = layout()
    for key in ("momentsLaneTop", "momentsLaneHeight", "timelineTop", "audioLaneTop"):
        assert key not in moments_lanes_off, key
    assert moments_lanes_off["trayHeight"] == 34 + 112 and moments_lanes_off["lanesCollapsed"]
    cli.call("view", "lanes", "on")
    cli.call("view", "page", "unify")
    moments_unify = layout()
    for key in ("momentsLaneTop", "momentsLaneHeight", "timelineTop", "audioLaneTop"):
        assert key not in moments_unify, key
    assert moments_unify["trayHeight"] == 34 + 112
    cli.call("view", "page", "media")
    cli.call("media", "moments", "set", moment_id, "--state", "dismissed")
    moments_dismissed = layout()
    assert "momentsLaneTop" not in moments_dismissed and "momentsLaneHeight" not in moments_dismissed
    assert moments_dismissed["timelineTop"] == moments_dismissed["transportTop"] + 34
    assert moments_dismissed["trayHeight"] == 132 + 112
    cli.call("media", "moments", "remove", moment_id)

    # Plan 57: the picture sits on the tray while it shows the lanes or the selector, and is centred when both are
    # hidden and in full screen. `view render` places it by the same decision; the square canvas letterboxes the clip.
    assert default["pictureAnchor"] == lanes_off["pictureAnchor"] == restored_lanes["pictureAnchor"] == "bottom"
    on_tray, centred, full, back = (root / f"{name}.png" for name in ("on-tray", "centred", "full-screen", "back"))

    def render(path):
        assert cli.call("view", "render", path, "--width", 320, "--height", 320)["height"] == 320

    render(on_tray)
    cli.call("view", "lanes", "off")
    cli.call("view", "selector", "hidden")
    bare = layout()
    assert bare["pictureAnchor"] == "center" and bare["selectorCollapsed"] and bare["lanesCollapsed"]
    render(centred)
    assert digest(centred) != digest(on_tray)
    # Either region alone puts it back on the tray.
    cli.call("view", "lanes", "on")
    assert layout()["pictureAnchor"] == "bottom"
    cli.call("view", "lanes", "off")
    cli.call("view", "selector", "strip")
    assert layout()["pictureAnchor"] == "bottom"
    cli.call("view", "lanes", "on")
    cli.call("view", "fullscreen", "on")
    assert layout()["pictureAnchor"] == "center"
    render(full)
    assert digest(full) == digest(centred)
    cli.call("view", "fullscreen", "off")
    render(back)
    assert digest(back) == digest(on_tray)

    # The inspector hides; the rail stays.
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    no_inspector = layout()
    assert not no_inspector["showsInspector"] and no_inspector["showsRail"]
    assert no_inspector["canvasHeight"] == default["canvasHeight"]
    assert cli.call("view", "inspector", "toggle")["layout"]["inspector"]
    assert layout()["showsInspector"]

    # Multi shows the selection in library order, a page at a time, on the stage tabs only.
    cli.call("view", "preview", "multi")
    one = layout()
    assert one["previewArrangement"] == "multi" and "multiColumns" not in one
    cli.call("media", "select", clips[3], clips[1])
    two = layout()
    assert two["multiColumns"] == 2 and two["multiRows"] == 1 and two["multiPages"] == 1 and two["multiPage"] == 1
    assert two["multiFiles"] == [str(clips[1]), str(clips[3])]
    cli.call("media", "select", photo, *clips)
    five = layout()
    assert five["multiColumns"] == 2 and five["multiRows"] == 2 and five["multiPages"] == 2
    assert len(five["multiFiles"]) == 4 and len(five["multiCells"]) == 4
    for x, y, width, height in five["multiCells"]:
        assert x >= 0 and y >= 0 and x + width <= 840.01 and y + height <= five["canvasHeight"] + 0.01
    assert cli.call("view", "preview", "multi", "--page", 2)["multiPage"] == 2
    second = layout()
    assert second["multiPage"] == 2 and len(second["multiFiles"]) == 1 and len(second["multiCells"]) == 1
    assert set(five["multiFiles"] + second["multiFiles"]) == {str(photo), *map(str, clips)}
    assert second["multiCells"][0] == five["multiCells"][0]
    cli.call("view", "preview", "multi", "--page", 9)
    assert layout()["multiPage"] == 2
    six = cli.call("view", "preview", "multi", "--per-page", 6)
    assert six["layout"]["multiPerPage"] == 6 and "multiPage" not in six
    six = layout()
    assert six["multiColumns"] == 3 and six["multiRows"] == 2 and six["multiPages"] == 1 and len(six["multiFiles"]) == 5
    cli.call("view", "preview", "multi", "--per-page", 5, expected=("E_USAGE", 2))
    cli.call("view", "preview", "multi", "--page", 0, expected=("E_USAGE", 2))
    cli.call("view", "preview", "multi", "--per-page", 4)
    for page in ("batch", "generation", "automation", "settings", "help", "updates"):
        cli.call("view", "page", page)
        assert layout()["multiPages"] == 2, page
    for page in ("unify",):
        cli.call("view", "page", page)
        assert "multiColumns" not in layout(), page
    # Picture edits the current file on one canvas, so it shows Single while a file is current.
    cli.call("view", "page", "picture")
    picture = layout()
    assert picture["previewArrangement"] == "multi" and "multiColumns" not in picture and "multiFiles" not in picture
    cli.call("view", "page", "media")
    # A current file outside the selection shows alone: Multi would leave it out.
    cli.call("media", "select", clips[1], clips[2])
    assert layout()["multiFiles"] == [str(clips[1]), str(clips[2])]
    stored = json.loads(cli.workspace.read_text())
    stored["state"]["current"] = str(clips[0])
    cli.workspace.write_text(json.dumps(stored))
    outside = layout()
    assert outside["previewArrangement"] == "multi" and "multiColumns" not in outside and "multiFiles" not in outside
    assert "multiPage" not in cli.call("ui", "action", "toggle-lanes")["state"]
    cli.call("media", "select", photo, *clips)

    # UI actions drive the same preferences. They report state and do not save it.
    before = digest(cli.workspace)
    paging = cli.call("ui", "action", "multi-page", "--value", '"next"')["state"]
    assert paging["previewArrangement"] == "multi" and paging["multiPage"] == 2 and paging["multiPages"] == 2
    assert cli.call("ui", "action", "multi-page", "--value", '"previous"')["state"]["multiPage"] == 1
    assert cli.call("ui", "action", "multi-page", "--value", "7")["state"]["multiPage"] == 2
    cli.call("ui", "action", "multi-page", "--value", '"sideways"', expected=("E_USAGE", 2))
    cropping = cli.call("ui", "action", "drag-crop", "--value", "[0.1, 0.1, 0.5, 0.5]")["state"]
    assert cropping["previewArrangement"] == "multi" and "multiPage" not in cropping
    single = cli.call("ui", "action", "set-arrangement", "--value", '"single"')["state"]
    assert single["previewArrangement"] == "single" and "multiPage" not in single
    grid = cli.call("ui", "action", "set-selector", "--value", '"grid"')["state"]
    assert grid["selector"] == "grid"
    cli.call("ui", "action", "set-selector", "--value", '"huge"', expected=("E_USAGE", 2))
    steps = [dict(action="set-selector", value="grid"), dict(action="toggle-media-grid", value=None)]
    toggled = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert toggled["selector"] == "rows" and toggled["previewGallery"] == "grid"
    toggled = cli.call("ui", "action", "toggle-media-grid")["state"]
    assert toggled["selector"] == "rows" and toggled["previewGallery"] == "grid"
    assert not cli.call("ui", "action", "toggle-lanes")["state"]["lanes"]
    assert not cli.call("ui", "action", "toggle-inspector")["state"]["inspector"]
    assert digest(cli.workspace) == before

    # The Info overlay: anchor and hidden round-trip. Lock was retired: overlays move only when asked. The preview's
    # controls are no longer an overlay, so `controls` is a usage error.
    info = {"anchor": "top", "hidden": False}
    placed = cli.call("view", "overlay", "info", "--anchor", "top", "--hidden", "off")
    assert placed["layout"]["overlays"] == {"info": info}
    cli.call("view", "overlay", "controls", "--anchor", "bottomLeading", "--hidden", "on", expected=("E_USAGE", 2))
    assert layout()["overlays"] == {"info": info}
    cli.call("view", "overlay", "info", "--anchor", "nowhere", expected=("E_USAGE", 2))
    cli.call("view", "overlay", "scopes", expected=("E_USAGE", 2))
    cli.call("view", "overlay", "info", "--hidden", "maybe", expected=("E_USAGE", 2))
    cli.call("view", "overlay", "info", "--locked", "on", expected=("E_USAGE", 2))

    # The gallery is an alias for the strip and rows, in both directions.
    alias = cli.call("view", "gallery", "grid")
    assert alias["previewGallery"] == "grid" and alias["layout"]["selector"] == "rows"
    rows = layout()
    assert rows["selector"] == "rows" and rows["previewGallery"] == "grid"
    assert rows["galleryRows"] == 2 and rows["galleryThumbnailScale"] == 0.5
    cli.call("view", "selector", "hidden")
    alias_hidden = layout()
    assert alias_hidden["previewGallery"] == "grid" and alias_hidden["selector"] == "hidden"
    assert "galleryRows" not in alias_hidden and "galleryThumbnailScale" not in alias_hidden
    assert cli.call("view", "selector", "strip")["previewGallery"] == "filmstrip"
    assert layout()["previewGallery"] == "filmstrip"

    # Reset restores every default.
    cli.call("view", "lanes", "off")
    cli.call("view", "inspector", "off")
    cli.call("view", "selector", "grid", "--fraction", 0.3)
    reset = cli.call("view", "layout-reset")
    assert reset["layout"]["selector"] == "strip" and reset["layout"]["overlays"] == default_overlays
    assert reset["layout"]["lanes"] and reset["layout"]["inspector"] and reset["layout"]["arrangement"] == "single"
    assert "multiPage" not in reset and "previewGallery" not in reset
    cli.call("media", "select", clips[0])
    restored = layout()
    for key, value in default.items():
        assert restored[key] == value, key

    # Wave 2 layout parity: --inspector-width (UX-288), appearance.layout.side (UX-134),
    # per-surface effective lanes & infoArea on Settings/Help (UX-020 / UX-132), and Settings auto-reveal (UX-289).
    cli.call("view", "layout-reset")
    cli.call("view", "page", "media")
    cli.call("media", "select", clips[0])
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "420")["inspectorWidth"] == 420
    assert layout()["inspectorWidth"] == 420
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "200")["inspectorWidth"] == 300
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "680")["inspectorWidth"] == 520
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "auto")["inspectorWidth"] is None
    assert layout()["inspectorWidth"] is None
    cli.call("view", "layout", "--inspector-width", "wide", expected=("E_USAGE", 2))

    # Left/right bias setting updates view layout side; reset-ui and view layout-reset restore right cleanly.
    cli.call("settings", "set", "appearance.layout.side", "left", without_workspace=True)
    assert layout()["side"] == "left"
    assert cli.call("ui", "action", "reset-ui")["state"]["side"] == "right"
    assert layout()["side"] == "left"
    cli.call("view", "layout-reset")
    assert layout()["side"] == "right"
    cli.call("settings", "set", "appearance.layout.side", "left", without_workspace=True)
    assert layout()["side"] == "left"
    cli.call("settings", "reset", "appearance.layout.side", without_workspace=True)
    assert layout()["side"] == "right"

    # Settings and Help start with effective lanes hidden without mutating stored lanes, and explicit toggle overrides per visit.
    cli.call("view", "lanes", "on")
    cli.call("view", "page", "settings")
    settings_layout = layout()
    assert settings_layout["lanes"] is False and settings_layout["showsLanes"] is False and settings_layout["lanesCollapsed"] is True
    assert settings_layout["infoArea"]["identity"]["muted"] is True
    assert settings_layout["infoArea"]["scope"] is None and settings_layout["infoArea"]["applied"] == []
    assert cli.call("view", "status")["layout"]["lanes"] is True
    # Explicit view lanes toggle while on Settings reveals lanes for the visit.
    cli.call("view", "lanes", "toggle")
    settings_lanes_on = layout()
    assert settings_lanes_on["lanes"] is True and settings_lanes_on["showsLanes"] is True
    # Headless UI action toggle-lanes on Settings uses surfaceLanesOverride too.
    headless_lanes_off = cli.call("ui", "action", "toggle-lanes")["state"]
    assert headless_lanes_off["lanes"] is False
    # Navigating away and back clears the per-visit lanes override.
    cli.call("view", "page", "media")
    assert layout()["lanes"] is True
    cli.call("view", "page", "help")
    help_lanes = layout()
    assert help_lanes["lanes"] is False and help_lanes["showsLanes"] is False
    assert help_lanes["infoArea"]["identity"]["muted"] is True and help_lanes["infoArea"]["scope"] is None
    cli.call("view", "page", "updates")
    updates_lanes = layout()
    assert updates_lanes["lanes"] is False and updates_lanes["showsLanes"] is False
    assert updates_lanes["infoArea"]["identity"]["muted"] is True and updates_lanes["infoArea"]["scope"] is None
    cli.call("view", "page", "media")

    # UX-289: visiting Settings with a hidden Inspector temporarily reveals it and leaving restores hidden state.
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    assert not layout()["showsInspector"]
    cli.call("view", "page", "settings")
    assert layout()["showsInspector"] is True
    cli.call("view", "page", "media")
    assert layout()["showsInspector"] is False
    cli.call("view", "inspector", "on")
    assert layout()["showsInspector"] is True

    # A workspace from before layout preferences keeps its gallery; invalid stored values fall back to defaults.
    rewrite_view(lambda view: (view.pop("layout", None), view.update(previewGallery="grid")))
    assert layout()["selector"] == "rows"
    # A layout saved while the controls were an overlay still loads; its `controls` entry is ignored.
    rewrite_view(lambda view: view.update(layout={"selector": "huge", "gridFraction": 5, "lanes": "no",
                                                  "overlays": {"info": {"anchor": "top"},
                                                               "controls": {"anchor": "bottom", "hidden": True}}}))
    tolerant = layout()
    assert tolerant["selector"] == "strip" and tolerant["lanes"]
    assert tolerant["overlays"] == {"info": {"anchor": "top", "hidden": True}}
    assert stored_view()["layout"]["selector"] == "huge"


def generation_contract(cli, root):
    env = {"OPENROUTER_API_KEY": "", "LUTTY_GENERATION_DIR": str(root / "generation")}

    def generate(*args, **kwargs):
        return cli.call("generate", *args, without_workspace=True, env_overrides=env, **kwargs)

    cli.call("workspace", "init")
    assert cli.call("view", "page", "generation")["page"] == "generation"
    shortcuts_by_id = {
        action["id"]: action["bindings"]
        for action in cli.call("shortcuts", "list", without_workspace=True)["actions"]
    }
    expected_scheme2_tabs = {
        "mediaTab": ["⌘1"],
        "stylesTab": ["⌘2"],
        "pictureTab": ["⌘3"],
        "audioTab": ["⌘4"],
        "textTab": ["⌘5"],
        "recordTab": ["⌘6"],
        "unifyTab": ["⌘7"],
        "batchTab": ["⌘8"],
        "exportTab": ["⌘9"],
        "settingsTab": ["⌘,"],
        "helpTab": ["⌘?"],
        "generationTab": ["⌥⌘1"],
        "automationTab": ["⌥⌘8"],
        "updatesTab": ["⌥⌘?"],
        "workflowsTab": [],
    }
    for action_id, expected_bindings in expected_scheme2_tabs.items():
        assert shortcuts_by_id.get(action_id) == expected_bindings, (action_id, shortcuts_by_id.get(action_id))
    assert generate("jobs") == {"jobs": []}
    generate("submit", "missing.json", expected=("E_USAGE", 2))
    generate("submit", "missing.json", "--max-cost-usd", "0.2x", expected=("E_USAGE", 2))
    generate("models", "--kind", "invalid", expected=("E_USAGE", 2))
    generate("status", "bad-job-id", expected=("E_USAGE", 2))
    generate("status", "00000000-0000-0000-0000-000000000000", expected=("E_GENERATION", 1))
    generate("download", "00000000-0000-0000-0000-000000000000", "--import", expected=("E_USAGE", 2))
    malformed = root / "request.json"
    malformed.write_text(json.dumps({"modelID": "sample/model", "kind": "image", "prompt": "Headless fixture",
                                    "references": [{"file": "https://example.test/reference.png"}]}))
    generate("plan", malformed, expected=("E_USAGE", 2))
    updated = generate("budget", "--per-job-usd", "0.35", "--period-usd", "2.50", "--period-days", "7")
    assert updated == {"perJobUSD": 0.35, "periodUSD": 2.50, "periodDays": 7}
    assert generate("budget") == updated
    assert generate("budget", "--per-job-usd", "off") == {"periodUSD": 2.50, "periodDays": 7}


def cleanup_quotes(cli, root):
    ledger = root / "generation"
    ledger.mkdir()
    (ledger / "images.json").write_text(json.dumps({"data": [{"id": "test/cleanup", "name": "Cleanup"}]}))
    (ledger / "image-test@cleanup.json").write_text(json.dumps({"id": "test/cleanup", "endpoints": [{
        "provider_tag": "test-provider", "supported_parameters": {"input_references": {"min": 1, "max": 1}},
        "pricing": [{"billable": "output_image", "unit": "image", "cost_usd": 0.04}],
    }]}))
    clip_model = "black-forest-labs/flux-video-edit"
    (ledger / "videos.json").write_text(json.dumps({"data": [{
        "id": clip_model, "name": "FLUX Video Edit", "provider_tag": "test-provider",
        "input_modalities": [{"type": "video"}], "pricing_skus": {"cents_per_second_output": "3"},
    }]}))
    env = {"OPENROUTER_API_KEY": "", "LUTTY_GENERATION_DIR": str(ledger)}

    def generate(*args, **kwargs):
        return cli.call("generate", *args, without_workspace=True, env_overrides=env, **kwargs)

    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    image_quote = generate("cleanup", photo, "--target", "photo", "--model", "test/cleanup")
    assert image_quote["target"] == "photo" and image_quote["upperBoundUSD"] == 0.04
    assert not any("metadata" in warning.lower() for warning in image_quote["warnings"]), image_quote
    frame_quote = generate("cleanup", CHART, "--target", "frame", "--model", "test/cleanup",
                           "--time", 0.75, "--input", "slog3-cine")
    assert frame_quote["frameSeconds"] == 0.75 and frame_quote["input"] == "slog3Cine"
    assert frame_quote["upperBoundUSD"] == 0.04
    assert not any("metadata" in warning.lower() for warning in frame_quote["warnings"]), frame_quote
    clip_quote = generate("cleanup", CHART, "--target", "clip", "--model", clip_model)
    assert clip_quote["target"] == "clip"
    assert abs(clip_quote["upperBoundUSD"] - clip_quote["duration"] * 0.03) < 1e-8
    assert any("metadata" in warning.lower() for warning in clip_quote["warnings"]), clip_quote
    plan_file = root / "plan-unstripped.json"
    plan_file.write_text(json.dumps({
        "modelID": "test/cleanup", "kind": "image", "prompt": "Keep metadata",
        "references": [{"file": str(photo)}], "stripReferenceMetadata": False,
    }))
    unstripped_quote = generate("plan", plan_file)
    assert any("metadata" in warning.lower() for warning in unstripped_quote["warnings"]), unstripped_quote
    plan_file.write_text(json.dumps({
        "modelID": "test/cleanup", "kind": "image", "prompt": "Strip metadata",
        "references": [{"file": str(photo)}], "stripReferenceMetadata": True,
    }))
    stripped_quote = generate("plan", plan_file)
    assert not any("metadata" in warning.lower() for warning in stripped_quote["warnings"]), stripped_quote
    generate("cleanup", CHART, "--target", "frame", "--model", "test/cleanup", expected=("E_USAGE", 2))
    generate("cleanup", photo, "--target", "photo", "--model", "test/cleanup", "--mode", "custom", expected=("E_USAGE", 2))
    generate("cleanup", photo, "--target", "photo", "--model", "test/cleanup", "--max-cost-usd", 0.1,
             expected=("E_GENERATION_KEY", 1))
    assert generate("jobs") == {"jobs": []}


def hardening(cli, root):
    setup(cli)
    # Dangling symlinks must be rejected early via lstat without creating targets.
    missing_png = root / "missing-preview-target.png"
    dangling_png = root / "dangling-preview.png"
    dangling_png.symlink_to(missing_png)
    cli.call("look", "preview", "Warm", dangling_png, expected=("E_EXISTS", 1))
    assert dangling_png.is_symlink() and not missing_png.exists()

    missing_debug = root / "missing-debug-target.json"
    dangling_debug = root / "dangling-debug.json"
    dangling_debug.symlink_to(missing_debug)
    cli.call("debug", "info", dangling_debug, expected=("E_EXISTS", 1))
    assert dangling_debug.is_symlink() and not missing_debug.exists()

    debug_out = root / "debug.json"
    cli.call("debug", "info", debug_out)
    assert debug_out.is_file()
    cli.call("debug", "info", debug_out, expected=("E_EXISTS", 1))

    # Bounded reads reject oversized JSON option files (> 4 MiB) and manifests (> 16 MiB).
    big_option = root / "oversized-option.json"
    with big_option.open("wb") as stream:
        stream.truncate(4 * 1024 * 1024 + 1)
    cli.call("edit", "recipe", "--recipe-file", big_option, expected=("E_USAGE", 2))
    cli.call("export", "batch", root / "out", "--settings-file", big_option, "--dry-run", expected=("E_USAGE", 2))

    bad_utf8 = root / "bad-utf8.json"
    bad_utf8.write_bytes(b"\xff\xfe")
    cli.call("edit", "recipe", "--recipe-file", bad_utf8, expected=("E_USAGE", 2))

    big_manifest = root / "oversized-manifest.txt"
    with big_manifest.open("wb") as stream:
        stream.truncate(16 * 1024 * 1024 + 1)
    cli.call("export", "batch", root / "out", "--files-from", big_manifest, "--dry-run", expected=("E_USAGE", 2))
    cli.call("export", "batch", root / "out", "--files-from", "-", "--dry-run",
             stdin="a" * (16 * 1024 * 1024 + 1), expected=("E_USAGE", 2))


def visual(cli, root, app):
    outputs = {}
    bundled = app / "Contents/Resources/Samples"
    files = {
        "media": bundled / "Extra/Pacific-Arena-Cove-Stereo.mp4",
        "looks": bundled / "Extra/Sony-RX100V-Flower.ARW",
        "picture": bundled / "Extra/Lavender-SLog3-Cine-Derived.mp4",
        "audio": bundled / "Extra/Pacific-Arena-Cove-Stereo.mp4",
        "text": bundled / "Extra/Lavender-Rec709.mp4",
        "export": bundled / "Extra/Lavender-Rec709.mp4",
        "batch": bundled / "Extra/Lavender-Rec709.mp4",
        "generation": None,
        "automation": None,
        "settings": bundled / "Extra/Lavender-Rec709.mp4",
        "help": None,
        "updates": None,
    }
    for page, source in files.items():
        png = root / f"{page}.png"
        arguments = ["--app", app, "--page", page, "--backend", "content"]
        if source:
            arguments += ["--file", source, "--look", bundled / "Looks/Warm.cube"]
        if source and page not in ("looks", "settings"):
            arguments += ["--time", "1.5"]
        result = cli.call("ui", "screenshot", png, *arguments, without_workspace=True)
        assert result["page"] == page and png.is_file()
        size = probe(png)
        assert size["width"] >= 820 and size["height"] >= 570, (page, size)
        outputs[page] = digest(png)
    assert len(set(outputs.values())) == len(files)
    photo = root / "media-photo-style-carousel.png"
    result = cli.call("ui", "screenshot", photo, "--app", app, "--page", "media", "--file", files["looks"],
                      "--backend", "content", without_workspace=True)
    assert result["page"] == "media" and digest(photo) != outputs["media"]
    cool = root / "looks-cool.png"
    cli.call("ui", "screenshot", cool, "--app", app, "--page", "looks", "--file", files["looks"],
             "--look", bundled / "Looks/Cool.cube", "--backend", "content", without_workspace=True)
    assert digest(cool) != outputs["looks"]
    preview = root / "full-screen-preview.png"
    result = cli.call("ui", "screenshot", preview, "--app", app, "--file", files["media"],
                      "--preview-fullscreen", "--backend", "content", without_workspace=True)
    assert result["previewMode"] == "fullscreen" and digest(preview) != outputs["media"]
    cleanup = root / "cleanup.png"
    result = cli.call("ui", "screenshot", cleanup, "--app", app, "--file", files["media"], "--time", 1.5,
                      "--cleanup", "--backend", "content", without_workspace=True)
    assert result["page"] == "generation" and result["cleanup"] and digest(cleanup) != outputs["generation"]
    gen_media = root / "generation-media.png"
    result = cli.call("ui", "screenshot", gen_media, "--app", app, "--page", "generation", "--file", files["media"],
                      "--time", "1.5", "--look", bundled / "Looks/Warm.cube", "--backend", "content",
                      without_workspace=True)
    assert result["page"] == "generation" and digest(gen_media) != outputs["generation"]
    auto_media = root / "automation-media.png"
    result = cli.call("ui", "screenshot", auto_media, "--app", app, "--page", "automation", "--file", files["media"],
                      "--time", "1.5", "--look", bundled / "Looks/Warm.cube", "--backend", "content",
                      without_workspace=True)
    assert result["page"] == "automation" and digest(auto_media) != outputs["automation"]
    cleanup_photo = root / "cleanup-photo.png"
    result = cli.call("ui", "screenshot", cleanup_photo, "--app", app, "--file", files["looks"], "--cleanup",
                      "--backend", "content", without_workspace=True)
    assert result["page"] == "generation" and result["cleanup"]
    assert digest(cleanup_photo) != outputs["generation"] and digest(cleanup_photo) != digest(cleanup)
    tutorial = root / "tutorial.png"
    result = cli.call("ui", "screenshot", tutorial, "--app", app, "--tutorial", "video",
                      "--backend", "content", without_workspace=True)
    assert result["page"] == "help" and result["tutorial"] == "video" and digest(tutorial) != outputs["help"]


def command_palette(cli, root):
    actions = cli.call("palette", "search", "Go to Picture", "--limit", "1", without_workspace=True)
    assert actions == [{"id": "action:pictureTab", "kind": "action", "title": "Go to Picture",
                        "action": "Run", "enabled": True, "shortcut": "⌘3"}]
    assert cli.call("palette", "search", "", "--limit", "0", without_workspace=True) == []
    controls = cli.call("palette", "search", "warmth", "--limit", "1", without_workspace=True)
    assert controls[0]["id"] == "control:warmth" and not controls[0]["enabled"]
    for query, expected_id in (
        ("ai generation jobs", "control:generationJobs"),
        ("workflow steps", "control:workflowSteps"),
        ("workflow graph", "control:workflowGraph"),
        ("workflow last run", "control:workflowLastRun"),
    ):
        found = cli.call("palette", "search", query, "--limit", "1", without_workspace=True)
        assert found and found[0]["id"] == expected_id and found[0]["enabled"], (query, found)
    settings = cli.call("ui", "action", "palette", "--value", '{"query":"keyboard shortcuts","run":0}',
                        without_workspace=True)["state"]
    assert settings["page"] == "settings" and settings["paletteDestination"] == "setting:keyboardSettings"
    assert settings["inspector"]
    disabled = cli.call("palette", "search", "Split at Playhead", "--limit", "1", without_workspace=True)[0]
    assert disabled["id"] == "action:split" and not disabled["enabled"] and disabled["disabledReason"]
    cli.call("ui", "action", "palette", "--value", '{"query":"Split at Playhead","run":0}',
             expected=("E_UI", 1), without_workspace=True)
    cli.call("ui", "action", "palette", "--value", '{"query":"","run":-1}',
             expected=("E_USAGE", 2), without_workspace=True)

    photo = root / "Palette Test Photo.jpg"
    shutil.copy2(SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg", photo)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", photo)
    # Control and Settings jumps show a hidden inspector, since their destinations live in it; tab jumps don't.
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    start = digest(cli.workspace)
    palette = cli.call("ui", "action", "palette", "--value", '{"query":"Go to Picture","run":0}')["state"]
    shortcut = cli.call("ui", "action", "key", "--value", '{"key":"3","command":true}')["state"]
    assert palette == shortcut and palette["page"] == "picture" and not palette["inspector"]
    control = cli.call("ui", "action", "palette", "--value", '{"query":"warmth","run":0}')["state"]
    assert control["page"] == "looks" and control["paletteDestination"] == "control:warmth"
    assert control["current"] == str(photo) and not control["history"] and control["inspector"]
    setting = cli.call("ui", "action", "palette", "--value", '{"query":"keyboard shortcuts","run":0}')["state"]
    assert setting["page"] == "settings" and setting["paletteDestination"] == "setting:keyboardSettings"
    assert setting["inspector"]
    # Plan 57 E: AI Generation Jobs and Workflows Steps / Last Run destinations auto-reveal a hidden inspector.
    for query, expected_page, expected_dest in (
        ("ai generation jobs", "generation", "control:generationJobs"),
        ("workflow steps", "automation", "control:workflowSteps"),
        ("workflow last run", "automation", "control:workflowLastRun"),
    ):
        jumped = cli.call("ui", "action", "palette", "--value", json.dumps({"query": query, "run": 0}))["state"]
        assert jumped["page"] == expected_page and jumped["paletteDestination"] == expected_dest, jumped
        assert jumped["inspector"], jumped
    # A jump on the open tab leaves full-screen preview, as the app does.
    steps = [{"action": "palette", "value": {"query": "Go to Media", "run": 0}},
             {"action": "fullscreen", "value": "on"},
             {"action": "palette", "value": {"query": "sort media", "run": 0}}]
    same_tab = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert same_tab["page"] == "media" and same_tab["paletteDestination"] == "control:mediaSort", same_tab
    assert same_tab["previewMode"] == "editor" and same_tab["inspector"], same_tab
    # UI actions don't save: the saved layout still hides the inspector.
    assert not cli.call("view", "layout")["showsInspector"]
    cli.call("ui", "action", "palette", "--value", '{"query":"normalize loudness","run":0}', expected=("E_UI", 1))
    style = cli.call("ui", "action", "palette", "--value", '{"query":"Warm","run":0}')["state"]
    assert style["lookCommitted"] and style["committedLook"] == "warm" and style["history"]
    results = cli.call("palette", "search", "Palette Test Photo", "--limit", "1")
    assert results[0]["kind"] == "media" and results[0]["enabled"], results
    # Plan 93 remainder: action synonyms and newly indexed inspector control destinations.
    for query, expected_id in (
        ("razor", "action:split"),
        ("blemish", "action:retouch"),
        ("culling", "action:toggleCullMode"),
        ("multicam", "action:recordCompositeTab"),
        ("rgb channels", "control:tonalRGB"),
        ("keystone", "control:perspective"),
        ("watch folder", "control:folderAnalyze"),
        ("multi preset", "control:exportSets"),
        ("carousel export", "control:batchExport"),
        ("dialogue", "control:voiceIsolation"),
    ):
        found = cli.call("palette", "search", query, "--limit", "5")
        assert any(item["id"] == expected_id for item in found), (query, expected_id, found)

    # Folder-dependent controls are disabled without an open folder and enabled once a folder is open.
    no_folder_analyze = cli.call("palette", "search", "Analyse on Open", "--limit", "1", without_workspace=True)[0]
    assert no_folder_analyze["id"] == "control:folderAnalyze" and not no_folder_analyze["enabled"], no_folder_analyze
    assert no_folder_analyze["disabledReason"] == "Open a folder first", no_folder_analyze
    for query, expected_page, expected_dest in (
        ("tonal rgb", "looks", "control:tonalRGB"),
        ("shot match", "looks", "control:shotMatch"),
        ("perspective", "picture", "control:perspective"),
        ("analyse on open", "media", "control:folderAnalyze"),
        ("export sets", "export", "control:exportSets"),
        ("batch export", "batch", "control:batchExport"),
    ):
        jumped = cli.call("ui", "action", "palette", "--value", json.dumps({"query": query, "run": 0}))["state"]
        assert jumped["page"] == expected_page and jumped["paletteDestination"] == expected_dest, (query, jumped)
        assert jumped["inspector"], jumped
    cli.call("ui", "action", "palette", "--value", '{"query":"voice isolation","run":0}', expected=("E_UI", 1))
    assert digest(cli.workspace) == start


def analyse_on_open(cli, root):
    def write_png(path, width, height, rgb):
        row = b"\x00" + bytes(rgb) * width

        def chunk(tag, payload):
            crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
            return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)

        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))

    cli.call("workspace", "init")
    # Rejects --analyze without an open folder.
    cli.call("workspace", "defaults", "--analyze", "on", expected=("E_USAGE", 2))

    folder = root / "analyse-folder"
    folder.mkdir()
    still_a = folder / "a.png"
    still_b = folder / "b.png"
    write_png(still_a, 64, 36, (180, 90, 50))
    write_png(still_b, 64, 36, (40, 120, 200))

    # With Analyse on Open off (default), media open omits the analysis payload.
    first_off = cli.call("media", "open", folder)
    assert "analysis" not in first_off, first_off

    # Turn Analyse on Open on for this folder (and reject invalid --analyze values).
    cli.call("workspace", "defaults", "--analyze", "maybe", expected=("E_USAGE", 2))
    defaults = cli.call("workspace", "defaults", "--analyze", "on")
    assert defaults.get("analyzeOnOpen") is True, defaults
    assert cli.call("workspace", "defaults").get("analyzeOnOpen") is True

    # Opening the folder runs local analysis (metadata + cull + moments on videos) without creating edits/history.
    first_on = cli.call("media", "open", folder)
    analysis1 = first_on["analysis"]
    assert analysis1["totalFiles"] == 2, analysis1
    assert analysis1["newlyAnalyzedCount"] == 4, analysis1
    assert analysis1["cachedCount"] == 0, analysis1
    assert analysis1["failedCount"] == 0 and not analysis1["cancelled"], analysis1
    steps1 = {step["step"]: step for step in analysis1["steps"]}
    assert steps1["metadata"]["status"] == "completed", steps1
    assert steps1["cull"]["status"] == "completed", steps1
    assert steps1["moments"]["status"] == "skipped-cached" and steps1["moments"]["totalCount"] == 0, steps1

    status = cli.call("workspace", "status")
    assert status["decisions"] == {}, status
    assert status.get("history") in (None, []), status
    for path in (str(still_a), str(still_b)):
        assert "analyzeOnOpen" not in status["inheritedDefaults"][path], status["inheritedDefaults"][path]

    # Reopening the folder hits cache with zero new decoding work.
    second_on = cli.call("media", "open", folder)
    analysis2 = second_on["analysis"]
    assert analysis2["totalFiles"] == 2, analysis2
    assert analysis2["cachedCount"] == 4, analysis2
    assert analysis2["newlyAnalyzedCount"] == 0, analysis2
    steps2 = {step["step"]: step for step in analysis2["steps"]}
    assert steps2["metadata"]["status"] == "skipped-cached", steps2
    assert steps2["cull"]["status"] == "skipped-cached", steps2

    # Adding a new file inside the watched/open folder analyses only that new file.
    still_c = folder / "c.png"
    write_png(still_c, 64, 36, (90, 200, 110))
    added = cli.call("media", "add", still_c)
    analysis_add = added["analysis"]
    assert analysis_add["totalFiles"] == 1, analysis_add
    assert analysis_add["newlyAnalyzedCount"] == 2, analysis_add
    assert analysis_add["cachedCount"] == 0, analysis_add
    status_after_add = cli.call("workspace", "status")
    assert "analyzeOnOpen" not in status_after_add["inheritedDefaults"][str(still_c)]

    # Adding a file outside the open folder omits the analysis payload.
    outside_dir = root / "outside-folder"
    outside_dir.mkdir()
    outside_still = outside_dir / "outside.png"
    write_png(outside_still, 64, 36, (120, 120, 120))
    added_outside = cli.call("media", "add", outside_still)
    assert "analysis" not in added_outside, added_outside

    # Dropping a new file inside the open folder analyses only that newly dropped file.
    still_d = folder / "d.png"
    write_png(still_d, 64, 36, (210, 160, 70))
    dropped_file = cli.call("media", "drop", still_d)
    analysis_drop_file = dropped_file["analysis"]
    assert analysis_drop_file["totalFiles"] == 1, analysis_drop_file
    assert analysis_drop_file["newlyAnalyzedCount"] == 2, analysis_drop_file
    assert analysis_drop_file["cachedCount"] == 0, analysis_drop_file

    # Re-dropping the already-open folder still runs analysis across the folder (hitting cache cleanly).
    dropped_folder = cli.call("media", "drop", folder)
    analysis_drop_folder = dropped_folder["analysis"]
    assert analysis_drop_folder["totalFiles"] == 4, analysis_drop_folder
    assert analysis_drop_folder["cachedCount"] == 8, analysis_drop_folder
    assert analysis_drop_folder["newlyAnalyzedCount"] == 0, analysis_drop_folder
    steps_drop = {step["step"]: step for step in analysis_drop_folder["steps"]}
    assert steps_drop["metadata"]["status"] == "skipped-cached", steps_drop
    assert steps_drop["cull"]["status"] == "skipped-cached", steps_drop

    # Opening recursively discovers and analyses nested subfolder files while reusing top-level cache.
    nested = folder / "nested"
    nested.mkdir()
    still_sub = nested / "sub.png"
    write_png(still_sub, 64, 36, (60, 180, 190))
    opened_recursive = cli.call("media", "open", folder, "--recursive")
    analysis_rec = opened_recursive["analysis"]
    assert analysis_rec["totalFiles"] == 5, analysis_rec
    assert analysis_rec["cachedCount"] == 8, analysis_rec
    assert analysis_rec["newlyAnalyzedCount"] == 2, analysis_rec
    assert analysis_rec["failedCount"] == 0 and not analysis_rec["cancelled"], analysis_rec

    # Turning Analyse on Open off removes the setting and omits analysis on reopen.
    defaults_off = cli.call("workspace", "defaults", "--analyze", "off")
    assert "analyzeOnOpen" not in defaults_off, defaults_off
    reopened_off = cli.call("media", "open", folder)
    assert "analysis" not in reopened_off, reopened_off


def manual_moments(cli, root):
    clip = root / "manual-moments.mp4"
    shutil.copy2(CHART, clip)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", clip)
    assert cli.call("media", "moments", "list")["moments"] == []
    before_keys = digest(cli.workspace)
    key = lambda **value: {"action": "key", "value": value}
    events = [key(key="m"), key(key="z", command=True), key(key="z", command=True, shift=True), key(key="delete")]
    keyboard = cli.call("ui", "action", "sequence", "--value", json.dumps(events))["state"]
    assert [edit["label"] for edit in keyboard["history"]] == ["Add Moment", "Dismiss Moment"]
    assert keyboard["moments"][0]["state"] == "dismissed" and "selectedMomentID" not in keyboard
    assert digest(cli.workspace) == before_keys
    moment = cli.call("media", "moments", "add", "0.75", "--start", "0.25", "--end", "1.25",
                      "--label", "Opening")["moment"]
    moment_id = moment["id"]
    assert moment["time"] == moment["sourceTime"] == 0.75
    assert moment["fragments"] == [{"start": 0.25, "end": 1.25}]
    assert (moment["state"], moment["origin"], moment["label"]) == ("kept", "user", "Opening")
    assert str(clip) not in cli.call("workspace", "status")["decisions"]
    cli.call("history", "undo", "--scope", "timeline")
    assert cli.call("media", "moments", "list")["moments"] == []
    cli.call("history", "redo")
    assert cli.call("media", "moments", "list")["moments"] == [moment]
    assert str(clip) not in cli.call("workspace", "status")["decisions"]
    before = digest(cli.workspace)
    listed = cli.call("media", "moments", "list", "--file", clip, "--state", "kept")["moments"]
    assert listed == [moment]
    assert digest(cli.workspace) == before

    cli.call("timeline", "split", "0.5")
    legacy = json.loads(cli.workspace.read_text())
    legacy["state"]["decisions"][str(clip)]["moments"] = legacy["state"].pop("momentsByFile")[str(clip)]
    cli.workspace.write_text(json.dumps(legacy))
    assert cli.call("media", "moments", "list")["moments"] == [moment]
    adjusted = cli.call("media", "moments", "set", moment_id, "--end", "1.5", "--state", "dismissed")["moment"]
    upgraded = cli.call("workspace", "status")
    assert str(clip) in upgraded["momentsByFile"] and "moments" not in upgraded["decisions"][str(clip)]
    assert adjusted["id"] == moment_id and adjusted["sourceEnd"] == 1.5
    assert cli.call("media", "moments", "list", "--state", "kept")["moments"] == []
    assert cli.call("media", "moments", "list", "--state", "dismissed")["moments"] == [adjusted]
    moved = clip.with_name("relinked-moments.mp4")
    clip.rename(moved)
    cli.call("workspace", "relink", clip, moved)
    assert cli.call("media", "moments", "list")["moments"] == [adjusted]
    assert cli.call("media", "moments", "remove", moment_id)["removed"] == moment_id
    assert cli.call("media", "moments", "list")["moments"] == []
    cli.call("history", "undo", "--scope", "timeline")
    assert cli.call("media", "moments", "list")["moments"] == [adjusted]
    cli.call("history", "redo")
    cli.call("media", "moments", "remove", moment_id, expected=("E_MOMENT", 1))


def automation_moments(cli, root):
    clip = root / "workflow-moments.mp4"
    shutil.copy2(CHART, clip)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", clip)

    def step(title, **value):
        return {"id": str(uuid4()), "title": title, "dependencyNames": {}, **value}

    def write_workflow(name, steps, version=4):
        path = root / f"{name}.json"
        path.write_text(json.dumps({"id": str(uuid4()), "version": version, "name": name, "steps": steps}))
        return path

    moment_id = str(uuid4()).upper()
    moment = {"id": moment_id, "origin": "user", "state": "kept", "score": 1, "reasons": ["manual"], "label": "Opening",
              "sourceStart": {"value": 1, "timescale": 4}, "sourceTime": {"value": 3, "timescale": 4},
              "sourceEnd": {"value": 5, "timescale": 4}}
    add = step("Add Moment", moments={"operations": [{"kind": "add", "id": moment_id, "moment": moment}]})
    add_only = write_workflow("Only Moment", [add])
    layout_before = cli.call("view", "layout")
    reel_before = cli.call("unify", "plan", "--scope", "current")
    before_preview = digest(cli.workspace)
    preview = cli.call("automation", "preview", add_only)
    assert preview["items"][0]["compatible"] and preview["items"][0]["moments"][0]["id"] == moment_id
    assert digest(cli.workspace) == before_preview
    cli.call("automation", "apply", add_only)
    assert str(clip) not in cli.call("workspace", "status")["decisions"]
    layout_after = cli.call("view", "layout")
    assert layout_after["mediaSelectorTop"] == layout_before["mediaSelectorTop"]
    assert layout_after["momentsLaneHeight"] == 24
    assert layout_after["timelineTop"] == layout_after["momentsLaneTop"] + 24
    replayed_reel = cli.call("unify", "plan", "--scope", "current", "--workflow", add_only)
    assert replayed_reel["plan"] == reel_before["plan"]
    assert replayed_reel["unsavedMomentSteps"] == 1 and replayed_reel["skippedMomentOperations"] == 1
    recipe = root / "reel-recipe"
    recipe.mkdir()
    saved = cli.call("unify", "recipe", recipe, "--scope", "current", "--workflow", add_only)
    assert saved["unappliedGradeSteps"] == 0 and saved["unappliedMomentSteps"] == 1
    assert cli.call("automation", "apply", add_only)["items"][0]["skippedMomentOperations"] == 1
    before_export = digest(cli.workspace)
    export = cli.call("export", "batch", "--scope", "current", "--preset", "prototype",
                      "--workflow-file", add_only, "--dry-run")
    assert export["jobs"] and export["unsavedMomentSteps"] == 1 and export["skippedMomentOperations"] == 1
    assert digest(cli.workspace) == before_export

    split = step("Split", timeline={"reset": False, "addedBoundaries": [0.5], "removedBoundaries": [], "dispositions": []})
    dismiss = step("Dismiss", moments={"operations": [{"kind": "set", "id": moment_id, "fields": ["state"],
                                                      "moment": dict(moment, state="dismissed")}]})
    mixed = write_workflow("Split then Dismiss", [split, dismiss])
    cli.call("automation", "apply", mixed)
    sections = cli.call("timeline", "list")["segments"]
    assert len(sections) == 2 and sections[1]["sourceStart"] == 0.5
    stored = cli.call("media", "moments", "list")["moments"]
    assert len(stored) == 1 and stored[0]["id"] == moment_id and stored[0]["state"] == "dismissed"

    late_id = str(uuid4())
    late = dict(moment, id=late_id, sourceStart={"value": 900, "timescale": 1},
                sourceTime={"value": 901, "timescale": 1}, sourceEnd={"value": 902, "timescale": 1})
    failure = write_workflow("Late", [step("Lift", picture={"exposure": 1.0}),
                                     step("Late Moment", moments={"operations": [{"kind": "add", "id": late_id, "moment": late}]})])
    before_failure = digest(cli.workspace)
    message = cli.call("automation", "apply", failure, expected=("E_AUTOMATION", 1))
    assert "Step 2" in message and "Late Moment" in message
    assert digest(cli.workspace) == before_failure
    mislabelled = write_workflow("Mislabelled", [add], version=3)
    cli.call("automation", "validate", mislabelled, without_workspace=True, expected=("E_AUTOMATION", 1))

    shortened = root / "z-shortened.mp4"
    shutil.copy2(CHART, shortened)
    cli.call("media", "add", shortened)
    cli.call("media", "select", shortened)
    shortened_sections = cli.call("timeline", "split", "1.0")["segments"]
    cli.call("timeline", "delete", shortened_sections[0]["id"])
    fresh_id = str(uuid4())
    fresh = dict(moment, id=fresh_id)
    all_files = write_workflow("Whole batch", [step("Lift", picture={"exposure": 1.0}),
                                              step("New Moment", moments={"operations": [
                                                  {"kind": "add", "id": fresh_id, "moment": fresh}
                                              ]})])
    before_batch = digest(cli.workspace)
    candidates = cli.call("automation", "preview", all_files, "--scope", "all")["items"]
    assert {item["file"]: item["compatible"] for item in candidates} == {str(clip): True, str(shortened): False}
    cli.call("automation", "apply", all_files, "--scope", "all", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before_batch


def auto_moments(cli, root):
    import zlib

    burst = root / "a-burst.mov"
    quiet = root / "b-quiet.mov"
    still = root / "c-still.png"

    # Generate an 18 s 64x36 clip with quiet ambient audio and a loud tone burst at 8..10 s
    # so the long-clip detector produces a bounded sub-range (~6..11 s) for keep-only trimming.
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x1c1c1c:s=64x36:r=15:d=18",
        "-f", "lavfi", "-i", "aevalsrc=exprs=if(between(t\\,8\\,10)\\,0.75*sin(2*PI*880*t)\\,0.01*sin(2*PI*200*t)):s=16000:d=18",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le",
        str(burst),
    ], check=True)
    # Generate a 3 s quiet static clip with no highlights.
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x202020:s=64x36:r=15:d=3",
        "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono:d=3",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le",
        str(quiet),
    ], check=True)

    # Write a tiny 8x8 PNG still to verify v13 Automation skips stills gracefully.
    def write_png(path):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes((64, 96, 128)) * 8 for _ in range(8))
        ihdr = struct.pack(">IIBBBBB", 8, 8, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
    write_png(still)

    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", burst)

    # 0. Before analysis: --moments not-analyzed lists both videos, and cold-cache keep-only --dry-run
    # analyzes lock-free instead of returning a false no-op (R9).
    before_cold = digest(cli.workspace)
    not_analyzed = cli.call("media", "list", "--moments", "not-analyzed")["items"]
    assert {item["path"] for item in not_analyzed} == {str(burst), str(quiet)}, not_analyzed
    cold_dry = cli.call(
        "media", "moments", "keep-only", "--dry-run",
        env_overrides={"LUTTY_ANALYSIS_CACHE_DIR": str(root / "cold-cache")},
    )
    assert digest(cli.workspace) == before_cold
    assert cold_dry["dryRun"] is True and cold_dry["changed"] is True, cold_dry
    assert cold_dry["retainedMomentCount"] >= 1 and 0 < cold_dry["duration"] < cold_dry["sourceDuration"], cold_dry

    # 1. Analyze all clips lock-free with --dump-signals.
    before_analyze = digest(cli.workspace)
    signals_dump = root / "signals.json"
    analyzed = cli.call("media", "moments", "analyze", "--scope", "all", "--dump-signals", signals_dump)
    assert digest(cli.workspace) == before_analyze
    assert analyzed["analyzedCount"] == 2 and analyzed["skippedNonVideo"] == 1
    assert signals_dump.is_file()
    dump_payload = json.loads(signals_dump.read_text())
    assert len(dump_payload["clips"]) == 2
    assert cli.call("media", "list", "--moments", "not-analyzed")["items"] == []

    # 2. List suggested moments on the burst clip (lock-free, deterministic ID).
    suggested = cli.call("media", "moments", "list", "--state", "suggested")
    assert digest(cli.workspace) == before_analyze
    assert len(suggested["moments"]) >= 1, suggested
    first_suggested = suggested["moments"][0]
    suggested_id = first_suggested["id"]
    assert first_suggested["state"] == "suggested" and first_suggested["origin"] == "auto"
    assert suggested["interest"]["momentCount"] >= 1 and len(suggested["interest"]["heatBins"]) > 0

    # 3. Adjust bounds on a suggested moment directly, undo, dismiss it, undo, then keep it by deterministic ID.
    adj_start = max(0.0, first_suggested["sourceStart"] + 0.25)
    adj_end = min(18.0, first_suggested["sourceEnd"] - 0.25)
    if adj_start < first_suggested["sourceTime"] < adj_end:
        adjusted_sugg = cli.call(
            "media", "moments", "set", suggested_id,
            "--start", f"{adj_start:.3f}", "--end", f"{adj_end:.3f}",
        )["moment"]
        assert adjusted_sugg["id"] == suggested_id
        assert abs(adjusted_sugg["sourceStart"] - adj_start) < 0.05
        assert abs(adjusted_sugg["sourceEnd"] - adj_end) < 0.05
        cli.call("history", "undo")

    dismissed = cli.call("media", "moments", "set", suggested_id, "--state", "dismissed")["moment"]
    assert dismissed["id"] == suggested_id and dismissed["state"] == "dismissed"
    assert cli.call("media", "moments", "list", "--state", "dismissed")["moments"][0]["id"] == suggested_id
    assert all(m["id"] != suggested_id for m in cli.call("media", "moments", "list", "--state", "suggested")["moments"])
    cli.call("history", "undo")

    kept = cli.call("media", "moments", "set", suggested_id, "--state", "kept")["moment"]
    assert kept["id"] == suggested_id and kept["state"] == "kept"
    assert cli.call("media", "moments", "list", "--state", "kept")["moments"][0]["id"] == suggested_id

    # R11: media moments analyze excludes already-kept moments from active suggestions.
    reanalyzed = cli.call("media", "moments", "analyze", "--scope", "current")
    assert all(m["id"] != suggested_id for m in reanalyzed["clips"][0]["suggested"]), reanalyzed
    assert reanalyzed["suggestedCount"] == len(reanalyzed["clips"][0]["suggested"])

    # 4. Media sort by interest & moments and --moments filter (all lock-free).
    before_sort = digest(cli.workspace)
    by_interest = cli.call("media", "list", "--sort", "interest")["items"]
    by_moments = cli.call("media", "list", "--sort", "moments")["items"]
    has_moments = cli.call("media", "list", "--moments", "has-moments")["items"]
    no_moments = cli.call("media", "list", "--moments", "no-moments")["items"]
    assert digest(cli.workspace) == before_sort
    assert by_interest[0]["path"] == str(burst)
    assert by_moments[0]["path"] == str(burst)
    assert [item["path"] for item in has_moments] == [str(burst)]
    assert [item["path"] for item in no_moments] == [str(quiet)]

    # 5. keep-only --dry-run is lock-free and previews trimmed duration.
    before_dry = digest(cli.workspace)
    dry = cli.call("media", "moments", "keep-only", "--dry-run")
    assert digest(cli.workspace) == before_dry
    assert dry["dryRun"] is True and dry["changed"] is True
    assert 0 < dry["duration"] < dry["sourceDuration"]

    # 6. keep-only mutates timeline and is undoable / redoable under scope timeline.
    applied = cli.call("media", "moments", "keep-only")
    assert applied["changed"] is True and applied["dryRun"] is False
    tl_after = cli.call("timeline", "list")
    assert tl_after["duration"] < tl_after["sourceDuration"]
    cli.call("history", "undo", "--scope", "timeline")
    tl_undone = cli.call("timeline", "list")
    assert abs(tl_undone["duration"] - tl_undone["sourceDuration"]) < 0.1
    cli.call("history", "redo")
    tl_redone = cli.call("timeline", "list")
    assert abs(tl_redone["duration"] - tl_after["duration"]) < 0.05

    # 7. Automation v13 workflow replays findMoments + keepOnlyMoments and skips stills gracefully (R4).
    cli.call("timeline", "reset")
    wf_bad_v12 = root / "auto-moments-v12-invalid.json"
    wf_bad_v12.write_text(json.dumps({
        "id": str(uuid4()),
        "version": 12,
        "name": "Invalid v12 Auto Moments",
        "steps": [
            {"id": str(uuid4()), "title": "Find Moments", "dependencyNames": {},
             "momentsAction": {"kind": "findMoments"}},
        ],
    }))
    cli.call("automation", "apply", wf_bad_v12, "--scope", "current", expected=("E_AUTOMATION", 1))

    wf_path = root / "auto-moments-v13.json"
    wf_path.write_text(json.dumps({
        "id": str(uuid4()),
        "version": 13,
        "name": "Find and Keep Moments",
        "steps": [
            {"id": str(uuid4()), "title": "Find Moments", "dependencyNames": {},
             "momentsAction": {"kind": "findMoments"}},
            {"id": str(uuid4()), "title": "Keep Only Moments", "dependencyNames": {},
             "momentsAction": {"kind": "keepOnlyMoments", "scope": "auto"}},
        ],
    }))
    auto_applied = cli.call("automation", "apply", wf_path, "--scope", "all")
    assert all(row["compatible"] for row in auto_applied["items"]), auto_applied
    tl_workflow = cli.call("timeline", "list")
    assert tl_workflow["duration"] < tl_workflow["sourceDuration"]


def one_press_enhance(cli, root):
    photo = root / "portrait.jpg"
    silent = root / "silent.mp4"
    shutil.copy2(SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg", photo)
    shutil.copy2(CHART, silent)

    cli.call("workspace", "init")
    cli.call("media", "add", photo, silent)
    cli.call("media", "select", photo)
    baseline = digest(cli.workspace)
    lock = cli.workspace.with_name(cli.workspace.name + ".lock")
    lock.unlink(missing_ok=True)

    preview = cli.call("edit", "enhance", "--steps", "audio,frame,colour", "--scope", "all", "--dry-run")
    assert preview["dryRun"] and set(preview["files"]) == {str(photo), str(silent)}
    rows = {row["file"]: row for row in preview["results"]}
    for row in rows.values():
        assert [step["step"] for step in row["steps"]] == ["colour", "frame", "audio"]
        assert row["steps"][2]["state"] == "unavailable" and row["steps"][2]["changed"] == []
    assert rows[str(photo)]["steps"][0]["state"] == "applied"
    assert rows[str(photo)]["decision"]["auto"] == "auto"
    assert digest(cli.workspace) == baseline and not lock.exists()
    # Without --steps, Enhance runs the defaults: Level & Frame, which crops, is opt-in.
    default = cli.call("edit", "enhance", "--scope", "all", "--dry-run")
    for row in default["results"]:
        assert [step["step"] for step in row["steps"]] == ["colour", "audio"]
    for invalid in ("", "colour,unknown", "colour,"):
        cli.call("edit", "enhance", "--steps", invalid, "--dry-run", expected=("E_USAGE", 2))
    cli.call("edit", "enhance", "--file", photo, "--scope", "all", "--dry-run", expected=("E_USAGE", 2))
    assert digest(cli.workspace) == baseline

    keys = [{"action": "key", "value": {"key": "e"}},
            {"action": "key", "value": {"key": "z", "command": True}}]
    undone = cli.call("ui", "action", "sequence", "--value", json.dumps(keys))["state"]
    assert len(undone["history"]) == 1 and undone["history"][0]["label"] == "Enhance"
    assert not undone["history"][0]["isApplied"]
    keys.append({"action": "key", "value": {"key": "z", "command": True, "shift": True}})
    redone = cli.call("ui", "action", "sequence", "--value", json.dumps(keys))["state"]
    assert len(redone["history"]) == 1 and redone["history"][0]["isApplied"]
    assert digest(cli.workspace) == baseline

    applied = cli.call("edit", "enhance", "--steps", "colour", "--file", photo)
    assert not applied["dryRun"] and applied["results"][0]["decision"]["auto"] == "auto"
    assert cli.call("grade", "show")["auto"] == "auto"
    cli.call("grade", "auto", "off")
    baseline = digest(cli.workspace)
    skipped = cli.call("edit", "enhance", "--steps", "colour")["results"][0]
    assert skipped["steps"][0]["state"] == "off" and skipped["decision"]["auto"] == "off"
    assert digest(cli.workspace) == baseline

    no_audio = cli.call("edit", "enhance", "--steps", "audio", "--file", silent)["results"][0]
    assert no_audio["steps"][0]["state"] == "unavailable"
    assert str(silent) not in json.loads(cli.workspace.read_text())["state"]["decisions"]
    assert digest(cli.workspace) == baseline

    silent.unlink()
    cli.call("edit", "enhance", "--scope", "all", expected=("E_MEDIA", 1))
    assert digest(cli.workspace) == baseline

    hidden = root / "other-member.jpg"
    unselected = root / "outside-selection.jpg"
    shutil.copy2(photo, hidden)
    shutil.copy2(photo, unselected)
    cli.call("media", "add", hidden, unselected)
    cli.call("media", "select", photo, hidden)
    cli.call("media", "filter", "--search", "portrait")
    scoped = cli.call("edit", "enhance", "--scope", "selection", "--steps", "colour")
    assert set(scoped["files"]) == {str(photo), str(hidden)}
    assert {row["file"]: row["steps"][0]["state"] for row in scoped["results"]} == {
        str(photo): "off", str(hidden): "applied",
    }
    saved = json.loads(cli.workspace.read_text())["state"]["decisions"]
    assert saved[str(hidden)]["auto"] == "auto" and str(unselected) not in saved

    cli.call("edit", "enhance", "--file", unselected, "--off", "frame")
    baseline = digest(cli.workspace)
    record = cli.call("workspace", "status")["enhanceByFile"][str(unselected)]
    assert record == {"off": ["frame"]}
    declined = cli.call("edit", "enhance", "--file", unselected, "--steps", "frame")
    assert declined["results"][0]["steps"][0]["state"] == "off"
    assert str(unselected) not in json.loads(cli.workspace.read_text())["state"]["decisions"]
    assert digest(cli.workspace) == baseline
    permitted = cli.call("edit", "enhance", "--file", unselected, "--on", "frame", "--dry-run")
    assert permitted["results"][0]["declined"] == [] and digest(cli.workspace) == baseline
    moved = unselected.with_name("moved-preference.jpg")
    unselected.rename(moved)
    cli.call("workspace", "relink", unselected, moved)
    assert cli.call("workspace", "status")["enhanceByFile"] == {str(moved): record}
    cli.call("edit", "enhance", "--file", moved, "--on", "frame")
    assert "enhanceByFile" not in cli.call("workspace", "status")


    folder = root / "enhance-on-open"
    folder.mkdir()
    clip = folder / "no-audio.mp4"
    shutil.copy2(CHART, clip)
    cli.call("media", "open", folder)
    cli.call("workspace", "defaults", "--enhance", "on")
    assert cli.call("workspace", "defaults")["enhance"] is True
    old = digest(cli.workspace)
    proposed = cli.call("edit", "enhance", "--steps", "audio", "--unedited", "--dry-run")
    assert len(proposed["results"]) == 1 and digest(cli.workspace) == old
    cli.call("edit", "enhance", "--steps", "audio", "--unedited")
    replay = cli.call("edit", "enhance", "--steps", "audio", "--unedited")
    assert replay["skipped"] == 1 and replay["results"] == []
    cli.call("media", "open", folder)
    opened = cli.call("workspace", "status")
    # Level & Frame is opt-in, so Enhance on Open runs only the default steps.
    assert set(opened["enhanceByFile"][str(clip)]["opened"]["steps"]) == {"colour", "audio"}
    assert "enhance" not in opened["inheritedDefaults"][str(clip)]
    cli.call("workspace", "defaults", "--enhance", "off")
    assert "enhance" not in cli.call("workspace", "defaults")


def personal_auto_preferences(cli, root):
    photo = root / "portrait.jpg"
    other = root / "other.jpg"
    shutil.copy2(SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg", photo)
    shutil.copy2(photo, other)
    assert cli.call("auto", "bias", "list", without_workspace=True) == {"entries": []}
    cli.call("auto", "bias", "set", '{"warmth":0.5}', without_workspace=True)
    cli.call("auto", "bias", "set", '{"contrast":-0.25}', "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", '{"warmth":-0.5}', "--profile", "display", "--kind", "still",
             "--strength", 0.5, without_workspace=True)
    assert len(cli.call("auto", "bias", "list", without_workspace=True)["entries"]) == 3
    cli.call("auto", "bias", "set", '{"sharpness":0.5}', without_workspace=True, expected=("E_USAGE", 2))

    cli.call("workspace", "init")
    cli.call("media", "add", photo, other)
    cli.call("media", "select", photo)
    cli.call("grade", "auto", "auto")
    cli.call("media", "select", other)
    cli.call("grade", "auto", "off")
    assert cli.call("auto", "bias", "update", "--scope", "all")["updated"] == []
    assert cli.call("grade", "show", "--file", photo)["autoBias"] == {"warmth": -0.25}
    assert "autoBias" not in cli.call("grade", "show", "--file", other)
    before = digest(cli.workspace)
    cli.call("auto", "bias", "remove", "--profile", "display", "--kind", "still", without_workspace=True)
    assert cli.call("grade", "show", "--file", photo)["autoBias"] == {"warmth": -0.25}
    assert digest(cli.workspace) == before
    cli.call("auto", "bias", "update", "--scope", "all")
    assert cli.call("grade", "show", "--file", photo)["autoBias"] == {"contrast": -0.25}

    cli.call("media", "select", photo)
    cli.call("edit", "recipe", '{"picture":{"warmth":0.25}}')
    before_save = digest(cli.workspace)
    stored = cli.call("auto", "bias", "save-from")
    assert stored["offset"] == {"contrast": -0.25, "warmth": 0.25}
    assert digest(cli.workspace) == before_save
    cli.call("media", "select", other)
    assert cli.call("grade", "auto", "auto")["autoBias"] == stored["offset"]


def personal_auto_camera_tags(cli, root):
    expected_set_usage = (
        "auto bias set JSON [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video] [--strength N]"
    )
    expected_remove_usage = (
        "auto bias remove [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video]"
    )

    # Coverage 1: Contract & --help
    inventory = cli.call("capabilities", without_workspace=True)
    commands = {entry["command"]: entry for entry in inventory["commands"]}
    assert commands["auto bias set"]["usage"] == expected_set_usage, commands["auto bias set"]
    assert commands["auto bias remove"]["usage"] == expected_remove_usage, commands["auto bias remove"]
    for subcommand, expected_usage in (("set", expected_set_usage), ("remove", expected_remove_usage)):
        help_result = subprocess.run([cli.binary, "auto", "bias", subcommand, "--help"], capture_output=True, text=True, timeout=30)
        assert help_result.returncode == 0 and help_result.stdout.strip() == expected_usage, help_result.stdout
        assert "--camera-make MAKE" in help_result.stdout and "--camera-model MODEL" in help_result.stdout

    # Coverage 2: E_USAGE (exit 2) validation on invalid camera tags & incompatible profile/kind
    invalid_values = ["", "   ", " \t ", "unknown", "  UNKNOWN  ", "Apple\x01"]
    invalid_option_sets = []
    for bad in invalid_values:
        invalid_option_sets.append(["--camera-make", bad])
        invalid_option_sets.append(["--camera-model", bad])
        invalid_option_sets.append(["--camera-make", "Apple", "--camera-model", bad])
        invalid_option_sets.append(["--camera-make", bad, "--camera-model", "iPhone 17 Pro"])
    for profile, kind in (
        ("slog3-cine", "still"),
        ("apple-log", "still"),
        ("hlg", "still"),
        ("camera-raw", "video"),
    ):
        invalid_option_sets.append(["--camera-make", "Apple", "--camera-model", "iPhone 17 Pro", "--profile", profile, "--kind", kind])

    for opts in invalid_option_sets:
        cli.call("auto", "bias", "set", '{"warmth":0.1}', *opts, without_workspace=True, expected=("E_USAGE", 2))
        cli.call("auto", "bias", "remove", *opts, without_workspace=True, expected=("E_USAGE", 2))
    assert cli.call("auto", "bias", "list", without_workspace=True) == {"entries": []}

    # Generate EXIF-tagged fixtures and validate via media info
    cam_a1 = root / "cam_a1.jpg"
    cam_a2 = root / "cam_a2.jpg"
    cam_a3 = root / "cam_a3.jpg"
    cam_b1 = root / "cam_b1.jpg"
    cam_b2 = root / "cam_b2.jpg"
    cam_make_only = root / "cam_make_only.jpg"
    cam_model_only = root / "cam_model_only.jpg"
    untagged = root / "untagged.jpg"

    for path in (cam_a1, cam_a2, cam_a3):
        write_jpeg_with_camera(path, make="Apple", model="iPhone 17 Pro")
    for path in (cam_b1, cam_b2):
        write_jpeg_with_camera(path, make="SONY", model="ILCE-7M4")
    write_jpeg_with_camera(cam_make_only, make="DJI", model=None)
    write_jpeg_with_camera(cam_model_only, make=None, model="G7")
    write_jpeg_with_camera(untagged, make=None, model=None)

    cli.call("workspace", "init")
    cli.call("media", "add", cam_a1, cam_a2, cam_a3, cam_b1, cam_b2, cam_make_only, cam_model_only, untagged)

    for path in (cam_a1, cam_a2, cam_a3):
        info = cli.call("media", "info", path)
        assert info.get("make") == "Apple" and info.get("model") == "iPhone 17 Pro", info
    for path in (cam_b1, cam_b2):
        info = cli.call("media", "info", path)
        assert info.get("make") == "SONY" and info.get("model") == "ILCE-7M4", info
    make_only_info = cli.call("media", "info", cam_make_only)
    assert make_only_info.get("make") == "DJI" and "model" not in make_only_info, make_only_info
    model_only_info = cli.call("media", "info", cam_model_only)
    assert "make" not in model_only_info and model_only_info.get("model") == "G7", model_only_info
    untagged_info = cli.call("media", "info", untagged)
    assert "make" not in untagged_info and "model" not in untagged_info, untagged_info

    # Coverage 3: 8-tier specificity, cross-camera & make/model-only isolation, strength scaling, v1<->v2 offsets.json
    offsets_path = root / "auto-bias" / "offsets.json"
    tier8_global = {"exposure": 0.1}
    tier7_kind = {"highlights": -0.25}
    tier6_profile = {"shadows": 0.25}
    tier5_profile_kind = {"contrast": -0.25}
    tier4_cam = {"brilliance": 0.25}
    tier3_cam_profile = {"tint": 0.25}
    tier2_cam_kind = {"vibrance": 0.25}
    tier1_cam_profile_kind_raw = {"warmth": 0.5}
    tier1_cam_profile_kind_scaled = {"warmth": 0.25}
    cam_b_still = {"saturation": 0.25}
    apple_make_only_still = {"blackPoint": 0.25}
    iphone_model_only_still = {"blackPoint": -0.25}
    dji_make_only_still = {"tint": -0.25}
    g7_model_only_still = {"shadows": -0.25}

    cli.call("auto", "bias", "set", json.dumps(tier8_global), without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(tier7_kind), "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(tier6_profile), "--profile", "display", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(tier5_profile_kind), "--profile", "display", "--kind", "still", without_workspace=True)
    assert json.loads(offsets_path.read_text())["version"] == 1

    cli.call("auto", "bias", "set", json.dumps(tier4_cam),
             "--camera-make", "Apple", "--camera-model", "iPhone 17 Pro", without_workspace=True)
    assert json.loads(offsets_path.read_text())["version"] == 2
    cli.call("auto", "bias", "set", json.dumps(tier3_cam_profile),
             "--camera-make", "Apple", "--camera-model", "iPhone 17 Pro", "--profile", "display", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(tier2_cam_kind),
             "--camera-make", "Apple", "--camera-model", "iPhone 17 Pro", "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(tier1_cam_profile_kind_raw),
             "--camera-make", "Apple", "--camera-model", "iPhone 17 Pro", "--profile", "display", "--kind", "still",
             "--strength", 0.5, without_workspace=True)

    cli.call("auto", "bias", "set", json.dumps(cam_b_still),
             "--camera-make", "SONY", "--camera-model", "ILCE-7M4", "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(apple_make_only_still),
             "--camera-make", "Apple", "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(iphone_model_only_still),
             "--camera-model", "iPhone 17 Pro", "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(dji_make_only_still),
             "--camera-make", "DJI", "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "set", json.dumps(g7_model_only_still),
             "--camera-model", "G7", "--kind", "still", without_workspace=True)

    for path, expected_bias in (
        (cam_a1, tier1_cam_profile_kind_scaled),
        (cam_b1, cam_b_still),
        (untagged, tier5_profile_kind),
        (cam_make_only, dji_make_only_still),
        (cam_model_only, g7_model_only_still),
    ):
        cli.call("media", "select", path)
        assert cli.call("grade", "auto", "auto")["autoBias"] == expected_bias

    # Peel off Camera A tiers 1 -> 2 -> 3 -> 4 using case/whitespace-variant remove
    peel_steps = [
        (["--camera-make", "  apple  ", "--camera-model", "iphone   17\tpro", "--profile", "display", "--kind", "still"],
         tier1_cam_profile_kind_scaled, tier2_cam_kind),
        (["--camera-make", "APPLE", "--camera-model", "  IPHONE 17   PRO ", "--kind", "still"],
         tier2_cam_kind, tier3_cam_profile),
        (["--camera-make", "\tApple ", "--camera-model", "iPhone\t17 Pro", "--profile", "display"],
         tier3_cam_profile, tier4_cam),
        (["--camera-make", "  apple  ", "--camera-model", "iphone   17\tpro"],
         tier4_cam, tier5_profile_kind),
    ]
    for remove_opts, prior_bias, next_bias in peel_steps:
        before = digest(cli.workspace)
        cli.call("auto", "bias", "remove", *remove_opts, without_workspace=True)
        assert digest(cli.workspace) == before
        assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == prior_bias
        update_result = cli.call("auto", "bias", "update", "--scope", "all")
        assert update_result["updated"] == [str(cam_a1)], update_result
        assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == next_bias
        assert cli.call("grade", "show", "--file", cam_b1)["autoBias"] == cam_b_still

    # Peel off non-camera tiers 5 -> 6 -> 7 -> 8 (global)
    for remove_opts, next_bias in (
        (["--profile", "display", "--kind", "still"], tier6_profile),
        (["--profile", "display"], tier7_kind),
        (["--kind", "still"], tier8_global),
    ):
        cli.call("auto", "bias", "remove", *remove_opts, without_workspace=True)
        update_result = cli.call("auto", "bias", "update", "--scope", "all")
        assert set(update_result["updated"]) == {str(cam_a1), str(untagged)}, update_result
        assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == next_bias
        assert cli.call("grade", "show", "--file", untagged)["autoBias"] == next_bias

    # Remove all remaining camera entries and verify offsets.json downgrades back to version 1
    for remove_opts in (
        ["--camera-make", "sony", "--camera-model", "ilce-7m4", "--kind", "still"],
        ["--camera-make", "  apple ", "--kind", "still"],
        ["--camera-model", "iphone   17 pro", "--kind", "still"],
        ["--camera-make", "dji", "--kind", "still"],
        ["--camera-model", "g7", "--kind", "still"],
    ):
        cli.call("auto", "bias", "remove", *remove_opts, without_workspace=True)
    assert json.loads(offsets_path.read_text())["version"] == 1
    assert len(cli.call("auto", "bias", "list", without_workspace=True)["entries"]) == 1

    # Coverage 4: Lock-free auto bias save-from (current + explicit [PATH]), same-camera apply, no Camera B leak
    assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == tier8_global
    cli.call("media", "select", cam_a1)
    cli.call("picture", "set", '{"warmth":0.3}')
    lock_path = Path(str(cli.workspace) + ".lock")
    lock_path.unlink(missing_ok=True)
    before = digest(cli.workspace)
    saved_current = cli.call("auto", "bias", "save-from")
    assert not lock_path.exists()
    assert digest(cli.workspace) == before
    assert saved_current["key"] == {"camera": {"make": "Apple", "model": "iPhone 17 Pro"}, "kind": "still"}, saved_current
    assert saved_current["offset"] == {"exposure": 0.1, "warmth": 0.3}, saved_current
    assert json.loads(offsets_path.read_text())["version"] == 2

    cli.call("picture", "set", '{"warmth":0.35}')
    cli.call("media", "select", cam_b1)
    lock_path.unlink(missing_ok=True)
    before = digest(cli.workspace)
    saved_explicit = cli.call("auto", "bias", "save-from", cam_a1)
    assert not lock_path.exists()
    assert digest(cli.workspace) == before
    assert saved_explicit["key"] == {"camera": {"make": "Apple", "model": "iPhone 17 Pro"}, "kind": "still"}, saved_explicit
    assert saved_explicit["offset"] == {"exposure": 0.1, "warmth": 0.35}, saved_explicit

    expected_saved_offset = {"exposure": 0.1, "warmth": 0.35}
    cli.call("media", "select", cam_a2)
    assert cli.call("grade", "auto", "auto")["autoBias"] == expected_saved_offset
    cli.call("media", "select", cam_b2)
    assert cli.call("grade", "auto", "auto")["autoBias"] == tier8_global

    # Coverage 5: Case/whitespace-variant remove + immutability until update --scope selection vs --scope all
    # Sync cam_a1 (and earlier active items) to the current store so both cam_a1 and cam_a2 hold the saved Camera A offset.
    cli.call("auto", "bias", "update", "--scope", "all")
    assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == expected_saved_offset
    assert cli.call("grade", "show", "--file", cam_a2)["autoBias"] == expected_saved_offset

    before = digest(cli.workspace)
    cli.call("auto", "bias", "remove", "--camera-make", "  APPLE\t", "--camera-model", "  iphone   17 pro ",
             "--kind", "still", without_workspace=True)
    assert digest(cli.workspace) == before
    assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == expected_saved_offset
    assert cli.call("grade", "show", "--file", cam_a2)["autoBias"] == expected_saved_offset

    cli.call("media", "select", cam_a1)
    selection_update = cli.call("auto", "bias", "update", "--scope", "selection")
    assert selection_update["updated"] == [str(cam_a1)], selection_update
    assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == tier8_global
    assert cli.call("grade", "show", "--file", cam_a2)["autoBias"] == expected_saved_offset

    all_update = cli.call("auto", "bias", "update", "--scope", "all")
    assert all_update["updated"] == [str(cam_a2)], all_update
    assert str(cam_a1) not in all_update["updated"]
    assert cli.call("grade", "show", "--file", cam_a2)["autoBias"] == tier8_global

    # Coverage 6: strength: 0 camera entry wins resolution and clears autoBias without leaking fallback
    still_fallback = {"highlights": -0.1}
    cli.call("auto", "bias", "set", json.dumps(still_fallback), "--kind", "still", without_workspace=True)
    cli.call("auto", "bias", "update", "--scope", "all")
    for path in (cam_a1, cam_a2, cam_b2):
        assert cli.call("grade", "show", "--file", path)["autoBias"] == still_fallback

    cli.call("auto", "bias", "set", '{"warmth":0.25}',
             "--camera-make", "Apple", "--camera-model", "iPhone 17 Pro", "--kind", "still",
             "--strength", 0, without_workspace=True)
    assert cli.call("grade", "show", "--file", cam_a1)["autoBias"] == still_fallback
    assert cli.call("grade", "show", "--file", cam_a2)["autoBias"] == still_fallback

    muted_update = cli.call("auto", "bias", "update", "--scope", "all")
    assert set(muted_update["updated"]) == {str(cam_a1), str(cam_a2)}, muted_update
    assert "autoBias" not in cli.call("grade", "show", "--file", cam_a1)
    assert "autoBias" not in cli.call("grade", "show", "--file", cam_a2)
    assert cli.call("grade", "show", "--file", cam_b2)["autoBias"] == still_fallback

    cli.call("media", "select", cam_a3)
    assert "autoBias" not in cli.call("grade", "auto", "auto")


def automation_enhance(cli, root):
    first = root / "auto.jpg"
    other = root / "off.jpg"
    shutil.copy2(SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg", first)
    shutil.copy2(first, other)
    cli.call("workspace", "init")
    cli.call("media", "add", first, other)
    cli.call("media", "select", other)
    cli.call("grade", "auto", "off")
    cli.call("edit", "enhance", "--file", first, "--off", "frame")
    payload = {
        "id": str(uuid4()), "version": 6, "name": "Enhance each item",
        "steps": [{"id": str(uuid4()), "title": "Enhance", "dependencyNames": {},
                   "enhance": {"steps": ["colour", "frame"], "automaticLoudnessTarget": "podcast"}}],
    }
    workflow = root / "enhance.json"
    workflow.write_text(json.dumps(payload))
    before = digest(cli.workspace)
    result = cli.call("automation", "preview", workflow, "--scope", "all")
    rows = {row["file"]: row for row in result["items"]}
    assert rows[str(first)]["compatible"] and rows[str(first)]["decision"]["auto"] == "auto"
    assert "rectangle" not in rows[str(first)]["decision"]
    assert rows[str(other)]["compatible"] and rows[str(other)]["decision"]["auto"] == "off"
    assert digest(cli.workspace) == before
    cli.call("automation", "apply", workflow, "--scope", "all")
    state = cli.call("workspace", "status")
    assert state["decisions"][str(first)]["auto"] == "auto"
    assert state["enhanceByFile"][str(first)] == {"off": ["frame"]}
    assert state["decisions"][str(other)]["auto"] == "off"

    payload["version"] = 5
    workflow.write_text(json.dumps(payload))
    before = digest(cli.workspace)
    cli.call("automation", "apply", workflow, "--scope", "all", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before


def crop_geometry_history(cli, root):
    import struct
    import zlib

    def tiny_png(path, rgb=(96, 128, 160), width=64, height=36):
        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    first = root / "first.png"
    second = root / "second.png"
    tiny_png(first, (96, 128, 160))
    tiny_png(second, (140, 110, 90))
    cli.call("workspace", "init")
    cli.call("media", "add", first, second)
    cli.call("media", "select", first)

    baseline = digest(cli.workspace)
    assert cli.call("picture", "crop")["crop"] == "original"
    assert cli.call("picture", "geometry") == {}
    assert cli.call("picture", "geometry", "show") == {}
    assert cli.call("picture", "variant", "list") == {"variants": {}}
    cli.call("picture", "auto-frame", "--dry-run")
    assert cli.call("history", "list") == {"undo": [], "redo": []}
    assert digest(cli.workspace) == baseline

    cropped = cli.call("picture", "crop", "--aspect", "7:5", "--rect", "0.1,0.15,0.75,0.7")
    assert cropped["crop"] == "Custom" and cropped["customCropRatio"] == 1.4
    assert cropped["rectangle"] == [0.1, 0.15, 0.75, 0.7]
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "picture crop" and top["scope"] == "picture" and top["files"] == [str(first)]

    nudged = cli.call("picture", "nudge", "whole", "--dx", 4, "--dy", -2)
    assert nudged["rectangle"] != cropped["rectangle"]
    saved_variant = cli.call("picture", "variant", "save")
    assert "7:5" in saved_variant["cropVariants"]
    switched = cli.call("picture", "crop", "--aspect", "4:5")
    assert switched["crop"] == "4:5" and "customCropRatio" not in switched and "rectangle" not in switched
    reselected = cli.call("picture", "variant", "select", "7:5")
    assert reselected["crop"] == "Custom" and reselected["customCropRatio"] == 1.4
    assert reselected["rectangle"] == saved_variant["cropVariants"]["7:5"]
    deleted = cli.call("picture", "variant", "delete", "7:5")
    assert "cropVariants" not in deleted

    cli.call("history", "undo", "--scope", "picture")
    assert cli.call("grade", "show", "--file", first) == reselected
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", first) == deleted
    cli.call("history", "undo", "--scope", "picture")
    assert cli.call("grade", "show", "--file", first) == reselected

    cli.call("picture", "set", '{"warmth":0.25}')
    before_multi = {file: cli.call("grade", "show", "--file", file) for file in (first, second)}
    assert before_multi[first]["picture"]["warmth"] == 0.25

    cli.call("picture", "rotate", "right", "--scope", "all")
    rotated = {file: cli.call("grade", "show", "--file", file) for file in (first, second)}
    assert rotated[first]["geometry"]["quarterTurns"] == 1 and rotated[second]["geometry"]["quarterTurns"] == 1
    assert rotated[first]["picture"]["warmth"] == 0.25
    assert rotated[first]["cropVariants"] != before_multi[first]["cropVariants"]
    rotate_entry = cli.call("history", "list")["undo"][0]
    assert rotate_entry["command"] == "picture rotate" and rotate_entry["scope"] == "picture"
    assert rotate_entry["files"] == sorted([str(first), str(second)])
    rotate_seq = rotate_entry["sequence"]

    cli.call("picture", "straighten", "3", "--scope", "all")
    straightened = {file: cli.call("grade", "show", "--file", file) for file in (first, second)}
    cli.call("picture", "perspective", "--vertical", "6", "--focal", "35", "--scope", "all")
    cli.call("picture", "lens", "--vignetting", "on", "--raw", "off", "--scope", "all")
    cli.call("picture", "flip", "horizontal", "--scope", "all")
    cli.call("picture", "stretch", "1.1", "--scope", "all")
    cli.call("picture", "distortion", "0.2", "--scope", "all")
    cli.call("picture", "swap-orientation", "--scope", "all")
    swapped = {file: cli.call("grade", "show", "--file", file) for file in (first, second)}
    cli.call("picture", "geometry", "reset", "--scope", "all")
    reset_geom = {file: cli.call("grade", "show", "--file", file) for file in (first, second)}
    assert all("geometry" not in reset_geom[file] and "rectangle" not in reset_geom[file] for file in (first, second))
    assert reset_geom[first]["picture"]["warmth"] == 0.25

    cli.call("history", "undo", "--scope", "picture")
    assert {file: cli.call("grade", "show", "--file", file) for file in (first, second)} == swapped
    before_ro = digest(cli.workspace)
    before_hist = cli.call("history", "list")
    assert len(before_hist["redo"]) == 1 and before_hist["redo"][0]["command"] == "picture geometry"
    cli.call("picture", "crop")
    cli.call("picture", "geometry", "show")
    cli.call("picture", "variant", "list")
    cli.call("picture", "auto-frame", "--dry-run")
    assert cli.call("history", "list") == before_hist and digest(cli.workspace) == before_ro
    cli.call("history", "redo")
    assert {file: cli.call("grade", "show", "--file", file) for file in (first, second)} == reset_geom

    cli.call("history", "undo", "--scope", "picture", "--to", rotate_seq)
    assert {file: cli.call("grade", "show", "--file", file) for file in (first, second)} == before_multi
    assert cli.call("media", "info", second)["edited"] is False
    assert cli.call("picture", "show", "--file", first)["picture"]["warmth"] == 0.25

    cli.call("history", "redo")
    assert {file: cli.call("grade", "show", "--file", file) for file in (first, second)} == rotated
    assert cli.call("media", "info", second)["edited"] is True

    cli.call("history", "undo", "--scope", "styles")
    assert cli.call("picture", "show", "--file", first)["picture"]["warmth"] == 0
    after_styles_undo = cli.call("grade", "show", "--file", first)
    for key in ("crop", "rectangle", "customCropRatio", "cropVariants", "geometry"):
        assert after_styles_undo.get(key) == rotated[first].get(key)

    renamed = root / "renamed.png"
    second.rename(renamed)
    cli.call("workspace", "relink", second, renamed)
    relinked = cli.call("history", "list")
    assert all(str(second) not in entry["files"] for stack in relinked.values() for entry in stack)
    assert any(str(renamed) in entry["files"] for entry in relinked["undo"])
    assert any(str(renamed) in entry["files"] for entry in relinked["redo"])
    cli.call("history", "redo")
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", first) == straightened[first]
    assert cli.call("grade", "show", "--file", renamed) == straightened[second]
    cli.call("history", "undo", "--scope", "picture")
    assert cli.call("grade", "show", "--file", first) == rotated[first]
    assert cli.call("grade", "show", "--file", renamed) == rotated[second]

    cli.call("edit", "recipe", '{"geometry":{"straighten":7}}')
    stale = digest(cli.workspace)
    cli.call("history", "undo", "--scope", "picture", expected=("E_HISTORY", 1))
    assert digest(cli.workspace) == stale

    cli.call("media", "select", renamed)
    cli.call("picture", "crop", "--aspect", "4:5")
    cli.call("edit", "recipe", '{"picture":{"contrast":0.3}}')
    cli.call("history", "undo", "--scope", "picture")
    after_independent = cli.call("grade", "show", "--file", renamed)
    assert after_independent["crop"] == rotated[second]["crop"]
    assert after_independent["geometry"] == rotated[second]["geometry"]
    assert after_independent["picture"]["contrast"] == 0.3


def history_compound(cli, root):
    import struct
    import zlib

    def tiny_png(path, rgb=(48, 72, 130), width=64, height=36):
        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    first = root / "first.png"
    second = root / "second.png"
    third = root / "third.png"
    tiny_png(first, (36, 60, 120))
    tiny_png(second, (150, 110, 75))
    tiny_png(third, (90, 120, 95))
    clip = root / "clip.mp4"
    if shutil.which("ffmpeg"):
        subprocess.run([
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "color=c=#305080:s=64x36:r=24:d=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip),
        ], check=True, timeout=30)
    else:
        shutil.copy2(CHART, clip)

    cube = root / "custom.cube"
    cube.write_text(
        "TITLE \"Custom Warm\"\nLUT_3D_SIZE 2\n"
        "0.0 0.0 0.0\n1.0 0.0 0.0\n0.0 1.0 0.0\n1.0 1.0 0.0\n"
        "0.0 0.0 1.0\n1.0 0.0 1.0\n0.0 1.0 1.0\n1.0 1.0 1.0\n"
    )
    cube2 = root / "second-look.cube"
    cube2.write_text(
        "TITLE \"Custom Cool\"\nLUT_3D_SIZE 2\n"
        "0.0 0.0 0.0\n0.9 0.0 0.0\n0.0 0.9 0.0\n0.9 0.9 0.0\n"
        "0.0 0.0 1.0\n0.9 0.0 1.0\n0.0 0.9 1.0\n0.9 0.9 1.0\n"
    )

    cli.call("workspace", "init")
    cli.call("media", "add", first, second, third, clip)
    cli.call("media", "select", first)

    # 1. edit reset: single transaction, sparse deltas + isFullReset, blocks scoped undo, undo/redo restores exact state
    cli.call("picture", "crop", "--aspect", "4:5")
    cli.call("picture", "set", '{"warmth":0.3}')
    before_reset = cli.call("grade", "show", "--file", first)
    after_reset = cli.call("edit", "reset")
    assert after_reset["crop"] == "original" and after_reset["auto"] == "off" and "picture" not in after_reset
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit reset" and top["label"] == "Reset Edits"
    assert top["scope"] == "media" and top["files"] == [str(first)], top

    # Verify sparse journal encoding: isFullReset=True, deltas only for changed domains, no full Decision before/after
    raw_ws = json.loads(cli.workspace.read_text())
    reset_entry = raw_ws["state"]["history"]["applied"][-1]
    assert reset_entry.get("isFullReset") is True, reset_entry
    reset_patch = reset_entry["compoundPatches"][0]
    assert "before" not in reset_patch and "after" not in reset_patch, reset_patch
    assert set(d["domain"] for d in reset_patch["deltas"]) == {"auto", "picture", "crop"}, reset_patch["deltas"]

    # Scoped undo of earlier Picture or Styles edits after edit reset on the same file must be refused
    before_refusal = digest(cli.workspace)
    err_pic = cli.call("history", "undo", "--scope", "picture", expected=("E_HISTORY", 1))
    assert "Reset Edits" in err_pic, err_pic
    err_styles = cli.call("history", "undo", "--scope", "styles", expected=("E_HISTORY", 1))
    assert "Reset Edits" in err_styles, err_styles
    assert digest(cli.workspace) == before_refusal

    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == before_reset
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", first) == after_reset

    # No-op edit reset records nothing and preserves a populated redo stack
    cli.call("picture", "set", '{"exposure":0.2}')
    cli.call("history", "undo")  # now redo has picture set, and first is already in reset state
    hist_with_redo = cli.call("history", "list")
    assert len(hist_with_redo["redo"]) == 1
    before_noop_digest = digest(cli.workspace)
    cli.call("edit", "reset")  # already reset -> no-op
    assert cli.call("history", "list") == hist_with_redo
    assert digest(cli.workspace) == before_noop_digest

    # 2. edit recipe on two files (--scope selection): one transaction, undo/redo, multi-file atomicity, named recipe
    cli.call("media", "select", first, second)
    before_recipe = {f: cli.call("grade", "show", "--file", f) for f in (first, second)}
    cli.call("edit", "recipe", '{"picture":{"contrast":0.25},"look":"warm"}', "--scope", "selection")
    after_recipe = {f: cli.call("grade", "show", "--file", f) for f in (first, second)}
    assert all(after_recipe[f]["look"] == "warm" and after_recipe[f]["picture"]["contrast"] == 0.25 for f in (first, second))
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit recipe" and top["label"] == "Apply Recipe"
    assert top["scope"] == "batch" and top["files"] == sorted([str(first), str(second)]), top

    # Verify sparse journal encoding on edit recipe
    raw_ws = json.loads(cli.workspace.read_text())
    recipe_entry = raw_ws["state"]["history"]["applied"][-1]
    assert "isFullReset" not in recipe_entry
    for p in recipe_entry["compoundPatches"]:
        assert "before" not in p and "after" not in p, p
        assert set(d["domain"] for d in p["deltas"]) == {"styles", "picture"}, p["deltas"]

    # Multi-file atomicity: tamper with file 2 of the two-file edit recipe; undo fails and file 1 is untouched
    saved_ws_text = cli.workspace.read_text()
    tampered_ws = json.loads(saved_ws_text)
    tampered_ws["state"]["decisions"][str(second)]["picture"]["contrast"] = 0.77
    cli.workspace.write_text(json.dumps(tampered_ws))
    tampered_digest = digest(cli.workspace)
    cli.call("history", "undo", expected=("E_HISTORY", 1))
    assert digest(cli.workspace) == tampered_digest
    assert cli.call("grade", "show", "--file", first) == after_recipe[first]
    cli.workspace.write_text(saved_ws_text)

    cli.call("history", "undo")
    assert {f: cli.call("grade", "show", "--file", f) for f in (first, second)} == before_recipe
    cli.call("history", "redo")
    assert {f: cli.call("grade", "show", "--file", f) for f in (first, second)} == after_recipe

    # Named portable recipe via --recipe-file records "Apply <name>"
    recipe_file = root / "warm-portrait.json"
    cli.call("media", "select", first)
    cli.call("recipe", "save", "Warm Portrait", recipe_file)
    cli.call("media", "select", third)
    before_named = cli.call("grade", "show", "--file", third)
    cli.call("edit", "recipe", "--recipe-file", recipe_file, "--scope", "current")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit recipe" and top["label"] == "Apply Warm Portrait"
    assert top["scope"] == "batch" and top["files"] == [str(third)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", third) == before_named
    assert cli.call("media", "info", third)["edited"] is False

    # 3. edit copy-from (--dry-run preserves redo; live run records Paste Edits / Paste Edits Special)
    cli.call("media", "select", first)
    cli.call("picture", "set", '{"exposure":0.4}')
    cli.call("media", "select", second)
    before_copy = cli.call("grade", "show", "--file", second)
    # Put an entry on redo before --dry-run check
    cli.call("picture", "set", '{"shadows":0.1}')
    cli.call("history", "undo")
    before_dry_copy = cli.call("history", "list")
    assert len(before_dry_copy["redo"]) == 1
    dry_copy = cli.call("edit", "copy-from", first, "--scope", "current", "--dry-run")
    assert dry_copy["skipped"] == 0, dry_copy
    assert cli.call("history", "list") == before_dry_copy

    live_copy = cli.call("edit", "copy-from", first, "--scope", "current")
    assert live_copy["skipped"] == 0, live_copy
    # Copying from first onto scope=all skips first (source) itself
    all_dry_copy = cli.call("edit", "copy-from", first, "--scope", "all", "--dry-run")
    assert all_dry_copy["skipped"] == 1, all_dry_copy
    after_copy = cli.call("grade", "show", "--file", second)
    assert after_copy["picture"]["exposure"] == 0.4
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit copy-from" and top["label"] == "Paste Edits"
    assert top["scope"] == "batch" and top["files"] == [str(second)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", second) == before_copy
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", second) == after_copy

    # edit copy-from --groups records Paste Edits Special
    cli.call("media", "select", third)
    before_special = cli.call("grade", "show", "--file", third)
    cli.call("edit", "copy-from", first, "--groups", "picture", "--scope", "current")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit copy-from" and top["label"] == "Paste Edits Special"
    assert top["scope"] == "batch" and top["files"] == [str(third)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", third) == before_special
    assert cli.call("media", "info", third)["edited"] is False

    # 4. look select (Choose / Adjust Style / Clear Style), look apply (--dry-run preserves redo), look remove (library + decisions)
    cli.call("look", "import", cube)
    cli.call("look", "import", cube2)
    cli.call("media", "select", first)
    before_select = cli.call("grade", "show", "--file", first)
    cli.call("look", "select", "Custom Warm", "--strength", "0.75")
    after_select = cli.call("grade", "show", "--file", first)
    assert after_select["look"] == str(cube) and after_select["strength"] == 0.75
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "look select" and top["label"] == "Choose Custom Warm"
    assert top["scope"] == "styles" and top["files"] == [str(first)], top

    # Adjust Style (strength only, same look)
    cli.call("look", "select", "Custom Warm", "--strength", "0.5")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "look select" and top["label"] == "Adjust Style" and top["scope"] == "styles", top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == after_select

    # Clear Style
    cli.call("look", "select", "original")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "look select" and top["label"] == "Clear Style" and top["scope"] == "styles", top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == after_select

    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == before_select
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", first) == after_select

    cli.call("media", "select", second, first)  # current is first (source), selection has both
    before_apply = {f: cli.call("grade", "show", "--file", f) for f in (first, second)}
    # Put an entry on redo before look apply --dry-run
    cli.call("picture", "set", '{"vibrance":0.1}', "--file", first)
    cli.call("history", "undo")
    hist_before_dry_apply = cli.call("history", "list")
    assert len(hist_before_dry_apply["redo"]) == 1
    cli.call("look", "apply", "--scope", "selection", "--dry-run")
    assert cli.call("history", "list") == hist_before_dry_apply

    cli.call("look", "apply", "--scope", "selection")
    after_apply = {f: cli.call("grade", "show", "--file", f) for f in (first, second)}
    assert after_apply[second]["look"] == str(cube) and after_apply[second]["strength"] == 0.75
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "look apply" and top["label"] == "Apply Styles to Media"
    assert top["scope"] == "styles" and top["files"] == [str(second)], top
    cli.call("history", "undo")
    assert {f: cli.call("grade", "show", "--file", f) for f in (first, second)} == before_apply
    cli.call("history", "redo")
    assert {f: cli.call("grade", "show", "--file", f) for f in (first, second)} == after_apply

    # look remove restores both decisions AND look library entry at its original index
    before_remove = {f: cli.call("grade", "show", "--file", f) for f in (first, second)}
    before_looks = [item["path"] for item in cli.call("look", "list") if item["path"] in (str(cube), str(cube2))]
    assert before_looks == [str(cube), str(cube2)]
    cli.call("look", "remove", "Custom Warm")
    after_remove = {f: cli.call("grade", "show", "--file", f) for f in (first, second)}
    assert all("look" not in after_remove[f] for f in (first, second))
    cli.call("look", "inspect", "Custom Warm", expected=("E_LOOK", 1))
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "look remove" and top["label"] == "Remove Style"
    assert top["scope"] == "styles" and top["files"] == sorted([str(first), str(second)]), top

    cli.call("history", "undo")
    assert {f: cli.call("grade", "show", "--file", f) for f in (first, second)} == before_remove
    # After undoing look remove, look inspect and edit copy-from must both succeed, and original index is restored
    inspected = cli.call("look", "inspect", "Custom Warm")
    assert inspected["path"] == str(cube) and inspected["title"] == "Custom Warm", inspected
    restored_looks = [item["path"] for item in cli.call("look", "list") if item["path"] in (str(cube), str(cube2))]
    assert restored_looks == [str(cube), str(cube2)]
    cli.call("media", "select", third)
    cli.call("edit", "copy-from", first, "--groups", "styles", "--scope", "current")
    assert cli.call("grade", "show", "--file", third)["look"] == str(cube)
    cli.call("history", "undo")  # undo the copy-from so redo stack is clean -> actually redo look remove needs redo stack!
    # Re-run look remove + undo + redo cleanly
    cli.call("look", "remove", "Custom Warm")
    cli.call("history", "undo")
    assert cli.call("look", "inspect", "Custom Warm")["path"] == str(cube)
    cli.call("history", "redo")
    assert {f: cli.call("grade", "show", "--file", f) for f in (first, second)} == after_remove
    cli.call("look", "inspect", "Custom Warm", expected=("E_LOOK", 1))

    # Removing an unused look clears redo (so a pending look select cannot re-apply a deleted look) and is undoable
    cli.call("media", "select", first)
    cli.call("look", "select", "Custom Cool")
    cli.call("history", "undo")  # Custom Cool is now unused, and redo holds look select Custom Cool
    assert len(cli.call("history", "list")["redo"]) == 1
    cli.call("look", "remove", "Custom Cool")
    assert cli.call("history", "list")["redo"] == []
    cli.call("history", "redo", expected=("E_HISTORY", 1))
    cli.call("history", "undo")
    assert cli.call("look", "inspect", "Custom Cool")["path"] == str(cube2)

    # look import clears a pending redo (outside journal change to state.looks)
    cli.call("history", "redo")  # removes Custom Cool; redo is empty
    cli.call("history", "undo")  # restores Custom Cool; redo now has Remove Style
    assert len(cli.call("history", "list")["redo"]) == 1
    cli.call("look", "import", cube)
    assert cli.call("history", "list")["redo"] == []

    # 5. grade input (Change Input Profile & Change Log Rendering) and grade auto on video
    cli.call("media", "select", clip)
    before_input = cli.call("grade", "show", "--file", clip)
    cli.call("grade", "input", "slog3-cine", "--rendering", "punchy")
    after_input = cli.call("grade", "show", "--file", clip)
    assert after_input["input"] == "slog3Cine" and after_input["rendering"] == "punchy"
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "grade input" and top["label"] == "Change Input Profile"
    assert top["scope"] == "styles" and top["files"] == [str(clip)], top

    cli.call("grade", "input", "slog3-cine", "--rendering", "neutral")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "grade input" and top["label"] == "Change Log Rendering"
    assert top["scope"] == "styles" and top["files"] == [str(clip)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", clip) == after_input

    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", clip) == before_input
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", clip) == after_input

    before_auto = cli.call("grade", "show", "--file", clip)
    cli.call("grade", "auto", "off")
    after_auto = cli.call("grade", "show", "--file", clip)
    assert after_auto["auto"] == "off"
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "grade auto" and top["label"] == "Change Auto" and top["scope"] == "styles", top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", clip) == before_auto
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", clip) == after_auto

    # 6. style auto (--dry-run preserves redo; Auto Style Controls & Auto Tone / Auto Temperature labels)
    cli.call("media", "select", first)
    before_style_auto = cli.call("grade", "show", "--file", first)
    cli.call("picture", "set", '{"highlights":0.1}')
    cli.call("history", "undo")
    hist_before_dry_style = cli.call("history", "list")
    assert len(hist_before_dry_style["redo"]) == 1
    cli.call("style", "auto", "--dry-run")
    assert cli.call("history", "list") == hist_before_dry_style

    cli.call("style", "auto")
    after_style_auto = cli.call("grade", "show", "--file", first)
    assert after_style_auto != before_style_auto
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "style auto" and top["label"] == "Auto Style Controls"
    assert top["scope"] == "styles" and top["files"] == [str(first)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == before_style_auto

    # Auto Tone (or Auto Temperature) label check
    cli.call("style", "auto", "--controls", "tone")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "style auto" and top["label"] == "Auto Tone" and top["scope"] == "styles", top
    cli.call("history", "undo")
    cli.call("style", "auto", "--controls", "temperature")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "style auto" and top["label"] == "Auto Temperature" and top["scope"] == "styles", top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == before_style_auto
    cli.call("style", "auto")
    cli.call("history", "undo")
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", first) == after_style_auto

    # 7. edit enhance (--dry-run & --off frame preserve redo; Enhance / Enhance Selection / Enhance Color Off & On)
    cli.call("media", "select", second)
    cli.call("picture", "reset")
    cli.call("grade", "auto", "default")
    before_enhance = cli.call("grade", "show", "--file", second)
    # Put an entry on redo before --dry-run and --off frame checks
    cli.call("picture", "set", '{"warmth":0.1}')
    cli.call("history", "undo")
    hist_before_enhance = cli.call("history", "list")
    assert len(hist_before_enhance["redo"]) == 1
    cli.call("edit", "enhance", "--steps", "colour", "--dry-run")
    cli.call("edit", "enhance", "--off", "frame")
    assert cli.call("history", "list") == hist_before_enhance

    cli.call("edit", "enhance", "--steps", "colour")
    after_enhance = cli.call("grade", "show", "--file", second)
    assert after_enhance["auto"] == "auto"
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance"
    assert top["scope"] == "media" and top["files"] == [str(second)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", second) == before_enhance
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", second) == after_enhance

    # Enhance Color Off (single file -> scope styles) and Enhance Color On (single file -> scope styles)
    cli.call("edit", "enhance", "--off", "colour")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance Color Off"
    assert top["scope"] == "styles" and top["files"] == [str(second)], top
    cli.call("edit", "enhance", "--on", "colour")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance Color On"
    assert top["scope"] == "styles" and top["files"] == [str(second)], top

    # Enhance Selection with non-current --scope even when only 1 file changes, and Enhance Color Off with multi-target scope
    cli.call("media", "select", first)
    cli.call("picture", "reset")
    cli.call("grade", "auto", "default")
    cli.call("media", "select", first, second)  # second already auto="auto"; first is auto="default"
    cli.call("edit", "enhance", "--steps", "colour", "--scope", "selection")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance Selection"
    assert top["scope"] == "batch" and top["files"] == [str(first)], top
    cli.call("edit", "enhance", "--off", "colour", "--scope", "selection")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance Color Off"
    assert top["scope"] == "batch" and top["files"] == sorted([str(first), str(second)]), top
    cli.call("history", "undo")

    # 8. auto bias update
    cli.call("auto", "bias", "set", '{"warmth":0.15}', without_workspace=True)
    cli.call("media", "select", first)
    cli.call("grade", "auto", "off")
    cli.call("grade", "auto", "auto")
    before_bias = cli.call("grade", "show", "--file", first)
    assert before_bias["autoBias"]["warmth"] == 0.15
    cli.call("auto", "bias", "set", '{"warmth":0.3}', without_workspace=True)
    cli.call("auto", "bias", "update", "--scope", "current")
    after_bias = cli.call("grade", "show", "--file", first)
    assert after_bias["autoBias"]["warmth"] == 0.3
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "auto bias update" and top["label"] == "Update to Current My Auto"
    assert top["scope"] == "styles" and top["files"] == [str(first)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", first) == before_bias
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", first) == after_bias

    # 9. automation apply (changes both decision and momentsByFile in one transaction)
    cli.call("media", "select", clip)
    before_auto_dec = cli.call("grade", "show", "--file", clip)
    before_auto_moments = cli.call("media", "moments", "list", "--file", clip)["moments"]
    moment_id = str(uuid4()).upper()
    moment = {
        "id": moment_id, "origin": "user", "state": "kept", "score": 1, "reasons": ["manual"], "label": "Beat",
        "sourceStart": {"value": 1, "timescale": 10},
        "sourceTime": {"value": 3, "timescale": 10},
        "sourceEnd": {"value": 5, "timescale": 10},
    }
    workflow_path = root / "compound-flow.json"
    workflow_path.write_text(json.dumps({
        "id": str(uuid4()), "version": 4, "name": "Compound Flow",
        "steps": [
            {"id": str(uuid4()), "title": "Lift", "dependencyNames": {}, "picture": {"exposure": 0.5}},
            {"id": str(uuid4()), "title": "Add Moment", "dependencyNames": {},
             "moments": {"operations": [{"kind": "add", "id": moment_id, "moment": moment}]}},
        ],
    }))
    cli.call("automation", "apply", workflow_path, "--file", clip)
    after_auto_dec = cli.call("grade", "show", "--file", clip)
    after_auto_moments = cli.call("media", "moments", "list", "--file", clip)["moments"]
    assert after_auto_dec["picture"]["exposure"] == 0.5
    assert [m["id"] for m in after_auto_moments] == [moment_id]
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "automation apply" and top["label"] == "Apply Compound Flow"
    assert top["scope"] == "batch" and top["files"] == [str(clip)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", clip) == before_auto_dec
    assert cli.call("media", "moments", "list", "--file", clip)["moments"] == before_auto_moments
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", clip) == after_auto_dec
    assert cli.call("media", "moments", "list", "--file", clip)["moments"] == after_auto_moments

    # 10. Precondition check on compound entry refuses rather than clobbering external edit on touched domain
    saved_ws_text = cli.workspace.read_text()
    raw_ws = json.loads(saved_ws_text)
    raw_ws["state"]["decisions"][str(clip)]["picture"]["exposure"] = -0.25
    cli.workspace.write_text(json.dumps(raw_ws))
    tampered_digest = digest(cli.workspace)
    cli.call("history", "undo", expected=("E_HISTORY", 1))
    assert digest(cli.workspace) == tampered_digest
    cli.workspace.write_text(saved_ws_text)

    # 11. Scoped undo & tampering edge cases on isolated workspace
    edge_ws = root / "edge-workspace.json"
    edge_cli = CLI(cli.binary, edge_ws)
    edge_cli.call("workspace", "init")
    edge_cli.call("media", "add", first, second, third, clip)
    edge_cli.call("media", "select", first)

    # 11a. Scoped undo of a non-conflicting domain succeeds after a compound edit and keeps the later edit
    edge_cli.call("picture", "crop", "--aspect", "4:5")
    edge_cli.call("edit", "recipe", '{"picture":{"contrast":0.3}}')
    edge_cli.call("history", "undo", "--scope", "picture")
    after_nonconflict = edge_cli.call("grade", "show", "--file", first)
    assert after_nonconflict["crop"] == "original" and after_nonconflict["picture"]["contrast"] == 0.3

    # 11b. Tampering with an unrelated domain still lets the compound undo run
    edge_cli.call("edit", "recipe", '{"look":"warm"}')
    raw_edge = json.loads(edge_ws.read_text())
    raw_edge["state"]["decisions"][str(first)]["crop"] = "16:9"  # unrelated to styles-only recipe
    edge_ws.write_text(json.dumps(raw_edge))
    edge_cli.call("history", "undo")
    after_tamper_undo = edge_cli.call("grade", "show", "--file", first)
    assert "look" not in after_tamper_undo and after_tamper_undo["crop"] == "16:9"

    # 11c. Non-reset compound edit blocks a conflicting scoped undo
    edge_cli.call("picture", "set", '{"warmth":0.2}')
    edge_cli.call("edit", "recipe", '{"picture":{"contrast":0.45}}')
    before_conflict_digest = digest(edge_ws)
    err = edge_cli.call("history", "undo", "--scope", "styles", expected=("E_HISTORY", 1))
    assert "Apply Recipe" in err, err
    assert digest(edge_ws) == before_conflict_digest

    # 11d. Marks don't conflict with edit reset or compound edits
    edge_cli.call("media", "select", second)
    edge_cli.call("picture", "set", '{"warmth":0.2}')
    edge_cli.call("media", "mark", "pick")
    edge_cli.call("edit", "reset")
    assert edge_cli.call("media", "info", second)["mark"] == "pick"
    edge_cli.call("history", "undo", "--scope", "media")  # undoes edit reset
    assert edge_cli.call("media", "info", second)["mark"] == "pick"
    assert edge_cli.call("picture", "show", "--file", second)["picture"]["warmth"] == 0.2
    edge_cli.call("edit", "recipe", '{"look":"warm"}')
    edge_cli.call("media", "mark", "reject")
    # Scoped undo of batch succeeds across later mark on same file; mark is preserved
    edge_cli.call("history", "undo", "--scope", "batch")
    assert "look" not in edge_cli.call("grade", "show", "--file", second)
    assert edge_cli.call("media", "info", second)["mark"] == "reject"

    # 11e. history undo --to spanning field and compound entries in the same scope
    edge_cli.call("media", "select", second)
    before_span = edge_cli.call("grade", "show", "--file", second)
    edge_cli.call("picture", "set", '{"exposure":0.15}')
    span_start = edge_cli.call("history", "list")["undo"][0]["sequence"]
    edge_cli.call("look", "select", "warm")
    edge_cli.call("picture", "set", '{"contrast":0.2}')
    edge_cli.call("history", "undo", "--scope", "styles", "--to", span_start)
    assert edge_cli.call("grade", "show", "--file", second) == before_span

    # 11f. workspace relink with compound entries (both undo and redo stacks)
    rel_src = root / "relink-src.png"
    rel_dst = root / "relink-dst.png"
    tiny_png(rel_src, (80, 90, 100))
    edge_cli.call("media", "add", rel_src)
    edge_cli.call("media", "select", rel_src)
    edge_cli.call("edit", "recipe", '{"look":"warm"}')
    edge_cli.call("edit", "recipe", '{"picture":{"exposure":0.3}}')
    edge_cli.call("history", "undo")  # exposure recipe is on redo, look recipe is on undo
    rel_src.rename(rel_dst)
    edge_cli.call("workspace", "relink", rel_src, rel_dst)
    relinked_hist = edge_cli.call("history", "list")
    assert all(str(rel_src) not in e["files"] for stack in relinked_hist.values() for e in stack)
    assert any(str(rel_dst) in e["files"] and e["command"] == "edit recipe" for e in relinked_hist["undo"])
    assert any(str(rel_dst) in e["files"] and e["command"] == "edit recipe" for e in relinked_hist["redo"])
    edge_cli.call("history", "redo")
    assert edge_cli.call("grade", "show", "--file", rel_dst)["picture"]["exposure"] == 0.3
    edge_cli.call("history", "undo")
    assert "picture" not in edge_cli.call("grade", "show", "--file", rel_dst)
    assert edge_cli.call("grade", "show", "--file", rel_dst)["look"] == "warm"

    # 11g. Timeline <-> timed-text field conflict (item 4): timed text blocks timeline undo; untimed text does not
    edge_cli.call("media", "select", clip)
    edge_cli.call("timeline", "split", "0.5")
    edge_cli.call("text", "add", "--content", "Timed", "--start", "0", "--end", "0.5")
    before_tl_refusal = digest(edge_ws)
    edge_cli.call("history", "undo", "--scope", "timeline", expected=("E_HISTORY", 1))
    assert digest(edge_ws) == before_tl_refusal
    edge_cli.call("history", "undo", "--scope", "text")
    edge_cli.call("text", "add", "--content", "Always")
    edge_cli.call("history", "undo", "--scope", "timeline")
    assert "timeline" not in edge_cli.call("grade", "show", "--file", clip)
    assert len(edge_cli.call("text", "list", "--file", clip)["overlays"]) == 1

    # 11h. Normalised no-ops (item 2) and no-op write guards (item 8): record nothing, keep redo, keep edited=False
    edge_cli.call("media", "select", third)
    assert edge_cli.call("media", "info", third)["edited"] is False
    # Ensure a redo entry exists before testing all normalised no-ops
    edge_cli.call("picture", "set", '{"warmth":0.1}', "--file", second)
    edge_cli.call("history", "undo")
    before_norm_hist = edge_cli.call("history", "list")
    assert len(before_norm_hist["redo"]) >= 1
    before_norm_digest = digest(edge_ws)
    edge_cli.call("edit", "recipe", '{"picture":{"exposure":0}}')
    edge_cli.call("edit", "recipe", '{"styleLayers":[]}')
    edge_cli.call("edit", "recipe", '{"textOverlays":[]}')
    edge_cli.call("edit", "recipe", '{"audio":{}}')
    edge_cli.call("edit", "recipe", '{"geometry":{}}')
    edge_cli.call("look", "select", "original")
    edge_cli.call("grade", "auto", "default")
    assert edge_cli.call("media", "info", third)["edited"] is False
    assert edge_cli.call("history", "list") == before_norm_hist
    assert digest(edge_ws) == before_norm_digest

    # rendering nil vs "standard" and timeline rippleDelete noise on uncut timeline are no-ops too
    edge_cli.call("media", "select", clip)
    edge_cli.call("grade", "input", "slog3-cine")
    edge_cli.call("picture", "set", '{"warmth":0.1}', "--file", second)
    edge_cli.call("history", "undo")
    hist_before_std = edge_cli.call("history", "list")
    assert len(hist_before_std["redo"]) >= 1
    edge_cli.call("grade", "input", "slog3-cine", "--rendering", "standard")
    assert edge_cli.call("history", "list") == hist_before_std

    # Uncut timeline with rippleDelete=false and empty cropVariants={} vs nil
    raw_edge = json.loads(edge_ws.read_text())
    raw_edge["state"]["decisions"][str(clip)]["timeline"] = {
        "sections": [{"id": "00000000-0000-0000-0000-000000000000", "start": 0, "disposition": "keep"}],
        "rippleDelete": False,
    }
    raw_edge["state"]["decisions"][str(clip)]["cropVariants"] = {}
    edge_ws.write_text(json.dumps(raw_edge))
    edge_cli.call("edit", "recipe", '{"picture":{"exposure":0}}')
    assert edge_cli.call("history", "list") == hist_before_std

    # 11i. Camera log tags seeded on edit enhance --off/--on and history undo (item 3)
    cam_ws = root / "cam-tag-workspace.json"
    cam_cli = CLI(cli.binary, cam_ws)
    cam_cli.call("workspace", "init")
    cam_cli.call("media", "add", clip)
    cam_cli.call("media", "select", clip)
    raw_cam = json.loads(cam_ws.read_text())
    raw_cam["state"]["cameraLogTags"][str(clip)]["profile"] = "appleLog"
    cam_ws.write_text(json.dumps(raw_cam))
    cam_cli.call("edit", "enhance", "--off", "colour")
    after_cam_off = cam_cli.call("grade", "show", "--file", clip)
    assert after_cam_off["input"] == "appleLog" and after_cam_off["auto"] == "off", after_cam_off
    cam_cli.call("history", "undo")
    cam_info = cam_cli.call("media", "info", clip)
    assert cam_info["edited"] is False and cam_info["input"] == "appleLog", cam_info

    # 12. Older workspace JSON (single-field entries AND legacy 16db769 full-Decision compound entries) still load and undo cleanly
    legacy_ws = root / "legacy-workspace.json"
    legacy_cli = CLI(cli.binary, legacy_ws)
    legacy_cli.call("workspace", "init")
    legacy_cli.call("media", "add", first)
    legacy_cli.call("media", "select", first)
    legacy_cli.call("picture", "set", '{"warmth":0.2}')
    payload = json.loads(legacy_ws.read_text())
    legacy_entry = payload["state"]["history"]["applied"][0]
    assert set(legacy_entry.keys()) == {"sequence", "command", "field", "patches"}, legacy_entry
    assert "compoundPatches" not in legacy_entry and "label" not in legacy_entry and "scope" not in legacy_entry
    # Append a legacy 16db769 full-Decision compound entry
    before_dec = dict(payload["state"]["decisions"][str(first)])
    after_dec = dict(before_dec)
    after_dec["look"] = "warm"
    payload["state"]["decisions"][str(first)] = after_dec
    payload["state"]["history"]["sequence"] = 2
    payload["state"]["history"]["applied"].append({
        "sequence": 2,
        "command": "look select",
        "scope": "styles",
        "label": "Choose Warm",
        "compoundPatches": [{
            "file": str(first),
            "before": before_dec,
            "after": after_dec,
            "hadDecision": True,
        }],
    })
    legacy_ws.write_text(json.dumps(payload))
    listed = legacy_cli.call("history", "list")
    assert len(listed["undo"]) == 2
    assert listed["undo"][0]["command"] == "look select" and listed["undo"][0]["label"] == "Choose Warm"
    assert listed["undo"][1]["command"] == "picture set"
    legacy_cli.call("history", "undo")
    assert "look" not in legacy_cli.call("grade", "show", "--file", first)
    legacy_cli.call("history", "redo")
    assert legacy_cli.call("grade", "show", "--file", first)["look"] == "warm"
    legacy_cli.call("history", "undo")
    legacy_cli.call("history", "undo")
    assert legacy_cli.call("picture", "show", "--file", first)["picture"]["warmth"] == 0


def media_places(cli, root):
    places_help = subprocess.run([cli.binary, "media", "places", "--help"], capture_output=True, text=True, timeout=30)
    assert places_help.returncode == 0 and places_help.stdout.strip() == "media places [--resolve] [--clear]", places_help.stdout
    list_help = subprocess.run([cli.binary, "media", "list", "--help"], capture_output=True, text=True, timeout=30)
    assert list_help.returncode == 0 and "[--group day|event|place|camera|orientation]" in list_help.stdout, list_help.stdout

    folder = root / "places"
    folder.mkdir()
    sd_a = folder / "01-sd-a.jpg"
    sd_b = folder / "02-sd-b.jpg"
    la = folder / "03-la.jpg"
    unlocated = folder / "04-unlocated.jpg"
    write_jpeg_with_gps(sd_a, 32.71512, -117.16114)
    write_jpeg_with_gps(sd_b, 32.71601, -117.16201)
    write_jpeg_with_gps(la, 34.05223, -118.24368)
    write_jpeg_with_gps(unlocated)

    cli.call("workspace", "init")
    cli.call("media", "open", folder)
    lock_path = Path(str(cli.workspace) + ".lock")
    lock_path.unlink(missing_ok=True)
    before = digest(cli.workspace)

    fixture_path = root / "places-fixture.json"
    request_log_path = root / "places-requests.jsonl"
    env_overrides = {
        "LUTTY_PLACES_RESOLVER_FIXTURE": str(fixture_path),
        "LUTTY_PLACES_REQUEST_LOG": str(request_log_path),
    }

    plain = cli.call("media", "places", env_overrides=env_overrides)
    assert not lock_path.exists()
    assert digest(cli.workspace) == before
    assert not request_log_path.exists()
    assert not (root / "analysis").exists()
    assert plain["requestsAttempted"] == 0 and plain["savedCount"] == 0 and plain["unlocatedCount"] == 1, plain
    assert len(plain["places"]) == 2, plain
    cluster_keys = [place["key"] for place in plain["places"]]
    assert cluster_keys == ["32.716,-117.162", "34.052,-118.244"], plain
    assert [place["count"] for place in plain["places"]] == [2, 1], plain
    assert [place["name"] for place in plain["places"]] == ["32.72° N, 117.16° W", "34.05° N, 118.24° W"], plain
    assert all(place["savedName"] is None for place in plain["places"]), plain
    assert set(plain["places"][0]["items"]) == {str(sd_a), str(sd_b)}, plain
    assert plain["places"][1]["items"] == [str(la)], plain

    cli.call("media", "places", "--resolve", expected=("E_PLACES", 1), env_overrides=env_overrides)
    fixture_path.write_text("{not-json")
    cli.call("media", "places", "--resolve", expected=("E_PLACES", 1), env_overrides=env_overrides)
    assert digest(cli.workspace) == before and not request_log_path.exists()

    fixture_path.write_text(json.dumps({
        cluster_keys[0]: {"locality": "San Diego"},
        cluster_keys[1]: "Los Angeles",
    }))

    grouped_before = cli.call("media", "list", "--group", "place", env_overrides=env_overrides)
    assert not request_log_path.exists()
    assert digest(cli.workspace) == before
    assert [group["title"] for group in grouped_before["groups"]] == [
        "32.72° N, 117.16° W", "34.05° N, 118.24° W", "No location",
    ], grouped_before
    assert [group["count"] for group in grouped_before["groups"]] == [2, 1, 1], grouped_before
    assert grouped_before["groups"][0]["key"] == cluster_keys[0]
    assert grouped_before["groups"][1]["key"] == cluster_keys[1]
    assert "key" not in grouped_before["groups"][2]
    assert [item["path"] for item in grouped_before["groups"][2]["items"]] == [str(unlocated)]

    info_before = cli.call("media", "info", sd_a, env_overrides=env_overrides)
    assert not request_log_path.exists()
    assert abs(info_before["latitude"] - 32.71512) < 1e-5
    assert abs(info_before["longitude"] - (-117.16114)) < 1e-5
    assert "place" not in info_before, info_before

    lock_path.unlink(missing_ok=True)
    cli.call("media", "places", "--resolve", "--clear", expected=("E_USAGE", 2), env_overrides=env_overrides)
    assert not lock_path.exists()
    assert digest(cli.workspace) == before
    assert not request_log_path.exists()

    resolved = cli.call("media", "places", "--resolve", env_overrides=env_overrides)
    assert resolved["requestsAttempted"] == 2 and resolved["savedCount"] == 2 and resolved["unlocatedCount"] == 1, resolved
    assert [place["savedName"] for place in resolved["places"]] == ["San Diego", "Los Angeles"], resolved
    assert [place["name"] for place in resolved["places"]] == ["San Diego", "Los Angeles"], resolved

    raw_log = request_log_path.read_text()
    log_lines = [line for line in raw_log.splitlines() if line.strip()]
    assert len(log_lines) == 2, log_lines
    logged = [json.loads(line) for line in log_lines]
    for entry in logged:
        assert set(entry.keys()) == {"key", "latitude", "longitude"}, entry
        assert entry["key"] == f"{entry['latitude']:.3f},{entry['longitude']:.3f}", entry
    assert [entry["key"] for entry in logged] == cluster_keys, logged
    for forbidden in ("32.71512", "-117.16114", "32.71601", "-117.16201", "34.05223", "-118.24368",
                      sd_a.name, sd_b.name, la.name, unlocated.name, str(folder)):
        assert forbidden not in raw_log, (forbidden, raw_log)

    after_first_resolve = digest(cli.workspace)
    resolved_again = cli.call("media", "places", "--resolve", env_overrides=env_overrides)
    assert resolved_again["requestsAttempted"] == 0 and resolved_again["savedCount"] == 2, resolved_again
    assert [place["savedName"] for place in resolved_again["places"]] == ["San Diego", "Los Angeles"], resolved_again
    assert digest(cli.workspace) == after_first_resolve
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    grouped_after = cli.call("media", "list", "--group", "place", env_overrides=env_overrides)
    assert [group["title"] for group in grouped_after["groups"]] == ["San Diego", "Los Angeles", "No location"], grouped_after
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    located_groups = cli.call("media", "list", "--group", "place", "--has-location", env_overrides=env_overrides)
    assert [group["title"] for group in located_groups["groups"]] == ["San Diego", "Los Angeles"], located_groups
    assert located_groups["count"] == 3, located_groups
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    by_place = cli.call("media", "list", "--search", "San Diego", env_overrides=env_overrides)
    assert [item["path"] for item in by_place["items"]] == [str(sd_a), str(sd_b)], by_place
    by_coord = cli.call("media", "list", "--search", "32.72", env_overrides=env_overrides)
    assert by_coord["items"] == [] and by_coord["count"] == 0, by_coord
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    assert cli.call("media", "info", sd_a, env_overrides=env_overrides)["place"] == "San Diego"
    assert cli.call("media", "info", sd_b, env_overrides=env_overrides)["place"] == "San Diego"
    assert cli.call("media", "info", la, env_overrides=env_overrides)["place"] == "Los Angeles"
    assert "place" not in cli.call("media", "info", unlocated, env_overrides=env_overrides)
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    cleared = cli.call("media", "places", "--clear", env_overrides=env_overrides)
    assert cleared["requestsAttempted"] == 0 and cleared["savedCount"] == 0 and cleared["clearedCount"] == 2, cleared
    assert all(place["savedName"] is None for place in cleared["places"]), cleared
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    after_clear = digest(cli.workspace)
    cleared_again = cli.call("media", "places", "--clear", env_overrides=env_overrides)
    assert cleared_again["requestsAttempted"] == 0 and cleared_again["savedCount"] == 0 and cleared_again["clearedCount"] == 0, cleared_again
    assert digest(cli.workspace) == after_clear
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    plain_after_clear = cli.call("media", "places", env_overrides=env_overrides)
    assert plain_after_clear["requestsAttempted"] == 0 and plain_after_clear["savedCount"] == 0, plain_after_clear
    assert [place["name"] for place in plain_after_clear["places"]] == ["32.72° N, 117.16° W", "34.05° N, 118.24° W"]
    assert all(place["savedName"] is None for place in plain_after_clear["places"])
    assert "place" not in cli.call("media", "info", sd_a, env_overrides=env_overrides)
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2


def audio_match(cli, root):
    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny audio_match fixtures."

    def make_clip(path, freq, volume_db):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x304050:s=64x36:r=24:d=1.5",
                "-f", "lavfi", "-i", f"sine=frequency={freq}:sample_rate=48000:duration=1.5",
                "-filter_complex", f"[1:a]volume={volume_db}dB,aformat=channel_layouts=stereo[a]",
                "-map", "0:v", "-map", "[a]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "128k",
                "-shortest", str(path),
            ],
            check=True,
            timeout=30,
        )

    def make_dual_stereo_clip(path):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x403050:s=64x36:r=24:d=1.5",
                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.5",
                "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=1.5",
                "-filter_complex",
                "[1:a]volume=-10dB,aformat=channel_layouts=stereo[a0];"
                "[2:a]volume=-26dB,aformat=channel_layouts=stereo[a1]",
                "-map", "0:v", "-map", "[a0]", "-map", "[a1]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "128k",
                "-shortest", str(path),
            ],
            check=True,
            timeout=30,
        )

    clip_loud = root / "clip-loud.mov"
    clip_quiet = root / "clip-quiet.mov"
    clip_ref = root / "clip-external-ref.mov"
    clip_dual = root / "clip-dual-stereo.mov"
    make_clip(clip_loud, 440, -10)
    make_clip(clip_quiet, 500, -24)
    make_clip(clip_ref, 660, -15)
    make_dual_stereo_clip(clip_dual)

    cli.call("workspace", "init")
    cli.call("media", "add", clip_loud, clip_quiet)
    cli.call("media", "select", clip_loud, clip_quiet)
    lock_path = Path(str(cli.workspace) + ".lock")

    # 1. Lock-free audio profile + AnalysisCache hit / --no-cache
    lock_path.unlink(missing_ok=True)
    baseline = digest(cli.workspace)
    first_profile = cli.call("audio", "profile", "--scope", "selection")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert len(first_profile["items"]) == 2, first_profile
    for item in first_profile["items"]:
        assert item["cacheHit"] is False, item
        assert item["track"] is not None and item["track"]["channelCount"] == 2, item
        assert len(item["availableTracks"]) == 1, item
        assert item["snapshotToken"].startswith("track:"), item
        assert item["profile"]["integratedLUFS"] is not None, item

    cache_status = cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)
    assert cache_status["enabled"] is True and cache_status["stats"]["entries"] == 2, cache_status

    second_profile = cli.call("audio", "profile", "--scope", "selection")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert all(item["cacheHit"] is True for item in second_profile["items"]), second_profile

    uncached_profile = cli.call("audio", "profile", "--scope", "selection", "--no-cache")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert all(item["cacheHit"] is False for item in uncached_profile["items"]), uncached_profile

    # 2. Lock-free audio match --dry-run + usage checks
    cli.call("audio", "profile", "--file", clip_loud, "--scope", "selection", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--file", clip_loud, "--scope", "selection", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--keep-reference", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--mode", "bogus", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--speech-target", "-30", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--ambience-offset", "25", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--max-boost", "20", "--dry-run", expected=("E_USAGE", 2))

    lock_path.unlink(missing_ok=True)
    dry = cli.call("audio", "match", "--scope", "selection", "--mode", "tone", "--dry-run")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert dry["dryRun"] is True and dry["matchedCount"] == 2 and dry["changedCount"] == 2, dry
    assert cli.call("history", "list") == {"undo": [], "redo": []}

    # 3. Atomic audio match --scope selection --mode tone + one-step history undo/redo
    cli.call("audio", "set", '{"normalizeLoudness":true}', "--scope", "selection")
    before_match = {
        clip_loud: cli.call("audio", "show", "--file", clip_loud),
        clip_quiet: cli.call("audio", "show", "--file", clip_quiet),
    }
    assert before_match[clip_loud]["normalizeLoudness"] is True
    assert before_match[clip_quiet]["normalizeLoudness"] is True

    matched = cli.call("audio", "match", "--scope", "selection", "--mode", "tone")
    assert matched["dryRun"] is False and matched["matchedCount"] == 2 and matched["changedCount"] == 2, matched
    matched_by_file = {item["file"]: item for item in matched["items"]}
    after_match = {
        clip_loud: cli.call("audio", "show", "--file", clip_loud),
        clip_quiet: cli.call("audio", "show", "--file", clip_quiet),
    }
    for clip in (clip_loud, clip_quiet):
        assert after_match[clip]["normalizeLoudness"] is False
        assert abs(after_match[clip]["gainDB"] - matched_by_file[str(clip)]["after"]["gainDB"]) < 1e-6
    assert after_match[clip_quiet]["gainDB"] > after_match[clip_loud]["gainDB"]

    hist = cli.call("history", "list")
    assert hist["undo"][0]["command"] == "audio match" and hist["undo"][0]["scope"] == "audio", hist
    assert set(hist["undo"][0]["files"]) == {str(clip_loud), str(clip_quiet)}, hist

    cli.call("history", "undo", "--scope", "audio")
    assert cli.call("audio", "show", "--file", clip_loud) == before_match[clip_loud]
    assert cli.call("audio", "show", "--file", clip_quiet) == before_match[clip_quiet]

    cli.call("history", "redo")
    assert cli.call("audio", "show", "--file", clip_loud) == after_match[clip_loud]
    assert cli.call("audio", "show", "--file", clip_quiet) == after_match[clip_quiet]

    # 4. --reference PATH (external reference untouched, in-scope --keep-reference untouched)
    ext_match = cli.call("audio", "match", "--scope", "selection", "--mode", "levels", "--reference", clip_ref)
    assert ext_match["reference"] == str(clip_ref) and ext_match["keepReferenceUnchanged"] is True, ext_match
    assert ext_match["referenceUnchangedCount"] == 1, ext_match
    ext_items = {item["file"]: item for item in ext_match["items"]}
    assert ext_items[str(clip_ref)]["isReference"] is True
    assert ext_items[str(clip_ref)]["disposition"] == "referenceUnchanged"
    assert ext_items[str(clip_ref)]["changed"] is False
    status_after_ext = cli.call("workspace", "status")
    assert str(clip_ref) not in status_after_ext["files"]
    assert str(clip_ref) not in status_after_ext["decisions"]

    cli.call("media", "select", clip_loud)
    cli.call("audio", "set", '{"gainDB":1.5}')
    cli.call("media", "select", clip_loud, clip_quiet)
    keep_ref = cli.call("audio", "match", "--scope", "selection", "--mode", "levels",
                        "--reference", clip_loud, "--keep-reference")
    assert keep_ref["reference"] == str(clip_loud) and keep_ref["keepReferenceUnchanged"] is True, keep_ref
    assert keep_ref["referenceUnchangedCount"] == 1, keep_ref
    keep_items = {item["file"]: item for item in keep_ref["items"]}
    assert keep_items[str(clip_loud)]["disposition"] == "referenceUnchanged"
    assert keep_items[str(clip_loud)]["changed"] is False
    assert cli.call("audio", "show", "--file", clip_loud)["gainDB"] == 1.5

    # 5. Ambiguous dual-stereo MOV: fail closed without --track, succeed with --track scalar and JSON map
    cli.call("media", "add", clip_dual)
    ambiguous_msg = cli.call("audio", "profile", "--file", clip_dual, expected=("E_AMBIGUOUS_AUDIO_TRACK", 1))
    assert clip_dual.name in ambiguous_msg and "2ch" in ambiguous_msg and "enabled" in ambiguous_msg, ambiguous_msg
    track_ids = [int(tid) for tid in re.findall(r"track (\d+)", ambiguous_msg)]
    assert len(track_ids) == 2 and len(set(track_ids)) == 2, ambiguous_msg
    cli.call("audio", "match", "--file", clip_dual, "--dry-run", expected=("E_AMBIGUOUS_AUDIO_TRACK", 1))

    t1, t2 = track_ids[0], track_ids[1]
    p_t1 = cli.call("audio", "profile", "--file", clip_dual, "--track", str(t1))["items"][0]
    p_t2 = cli.call("audio", "profile", "--file", clip_dual, "--track", str(t2))["items"][0]
    assert p_t1["track"]["trackID"] == t1 and p_t2["track"]["trackID"] == t2
    assert p_t1["profile"]["integratedLUFS"] > p_t2["profile"]["integratedLUFS"] + 8.0, (p_t1, p_t2)

    p_map = cli.call("audio", "profile", "--file", clip_dual, "--track", json.dumps({clip_dual.name: t2}))["items"][0]
    assert p_map["track"]["trackID"] == t2 and p_map["cacheHit"] is True, p_map
    m_map = cli.call("audio", "match", "--file", clip_dual, "--track", json.dumps({clip_dual.name: t2}), "--dry-run")
    assert m_map["matchedCount"] == 1 and m_map["items"][0]["track"]["trackID"] == t2, m_map

    cli.call("audio", "profile", "--file", clip_dual, "--track", "0", expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual, "--track", "99", expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual, "--track", json.dumps({clip_dual.name: True}), expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual, "--track", json.dumps({clip_dual.name: 2.5}), expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual,
             "--track", json.dumps({str(clip_dual): t1, clip_dual.name: t2}), expected=("E_USAGE", 2))

    # 6. v10 workflow JSON with audioMatch: ZERO re-profiling & missingTargetPolicy fail vs skipMissing
    def audio_edits_payload(gain_db=0.0, high_pass_hz=None):
        payload = {
            "muted": False,
            "removed": False,
            "leftMuted": False,
            "rightMuted": False,
            "normalizeLoudness": False,
            "gainDB": gain_db,
            "bassDB": 0.0,
            "midDB": 0.0,
            "trebleDB": 0.0,
            "noiseReduction": 0.0,
            "voiceMode": "off",
        }
        if high_pass_hz is not None:
            payload["highPassHz"] = high_pass_hz
        return payload

    def audio_match_entry(path, gain_db, high_pass_hz=80.0):
        p = Path(path)
        return {
            "target": {
                "sourcePath": str(p),
                "relativePath": p.name,
                "fileName": p.name,
            },
            "clipClass": "ambience",
            "disposition": "matched",
            "isReference": False,
            "before": audio_edits_payload(0.0, None),
            "after": audio_edits_payload(gain_db, high_pass_hz),
        }

    wf_fail_id = str(uuid4())
    wf_fail_payload = {
        "id": wf_fail_id,
        "version": 10,
        "name": "Match Audio Replay Strict",
        "steps": [],
        "audioMatch": [{
            "id": str(uuid4()),
            "title": "Match Audio",
            "mode": "tone",
            "missingTargetPolicy": "fail",
            "entries": [
                audio_match_entry(clip_loud, -3.5, 80.0),
                audio_match_entry(clip_quiet, 5.25, 80.0),
            ],
        }],
    }
    wf_fail = root / "match-audio-v10-fail.json"
    wf_fail.write_text(json.dumps(wf_fail_payload))
    wf_library = root / "workflows-v10.json"
    wf_library.write_text(json.dumps([wf_fail_payload]))

    validated = cli.call("automation", "validate", wf_fail, without_workspace=True)
    assert validated["version"] == 10 and validated["requiresVideo"] is True, validated
    assert len(validated["audioMatchSteps"]) == 1, validated
    assert validated["audioMatchSteps"][0]["mode"] == "tone"
    assert validated["audioMatchSteps"][0]["missingTargetPolicy"] == "fail"
    assert validated["audioMatchSteps"][0]["entryCount"] == 2

    inspected = cli.call("automation", "inspect", wf_fail_id, "--library", wf_library, without_workspace=True)
    assert inspected["summary"]["version"] == 10
    assert inspected["summary"]["audioMatchSteps"][0]["entryCount"] == 2

    cli.call("media", "select", clip_loud, clip_quiet)
    cli.call("audio", "set", "null", "--scope", "selection")
    cli.call("analysis", "clear", "--feature", "audio.profile", without_workspace=True)
    cleared_status = cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)
    assert cleared_status["stats"]["entries"] == 0, cleared_status

    before_preview = digest(cli.workspace)
    previewed = cli.call("automation", "preview", wf_fail, "--scope", "selection")
    assert digest(cli.workspace) == before_preview
    preview_items = {row["file"]: row for row in previewed["items"]}
    assert preview_items[str(clip_loud)]["compatible"] is True
    assert preview_items[str(clip_loud)]["decision"]["audio"]["gainDB"] == -3.5
    assert preview_items[str(clip_loud)]["decision"]["audio"]["highPassHz"] == 80.0
    assert preview_items[str(clip_quiet)]["compatible"] is True
    assert preview_items[str(clip_quiet)]["decision"]["audio"]["gainDB"] == 5.25
    assert preview_items[str(clip_quiet)]["decision"]["audio"]["highPassHz"] == 80.0
    assert set(previewed["audioMatch"]["matchedTargets"]) == {str(clip_loud), str(clip_quiet)}
    assert set(previewed["audioMatch"]["changedTargets"]) == {str(clip_loud), str(clip_quiet)}
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    applied_v10 = cli.call("automation", "apply", wf_fail, "--scope", "selection")
    assert set(applied_v10["audioMatch"]["changedTargets"]) == {str(clip_loud), str(clip_quiet)}
    assert cli.call("audio", "show", "--file", clip_loud)["gainDB"] == -3.5
    assert cli.call("audio", "show", "--file", clip_loud)["highPassHz"] == 80.0
    assert cli.call("audio", "show", "--file", clip_quiet)["gainDB"] == 5.25
    assert cli.call("audio", "show", "--file", clip_quiet)["highPassHz"] == 80.0
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    # Verify automation run --dry-run replays v10 audioMatch without profiling
    cli.call("audio", "set", "null", "--scope", "selection")
    run_dry = cli.call("automation", "run", wf_fail, "--scope", "selection", "--preset", "prototype", "--dry-run")
    job_by_file = {job["file"]: job for job in run_dry["jobs"]}
    assert job_by_file[str(clip_loud)]["recipe"]["decision"]["audio"]["gainDB"] == -3.5
    assert job_by_file[str(clip_quiet)]["recipe"]["decision"]["audio"]["gainDB"] == 5.25
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    # missingTargetPolicy: "fail" refuses atomically on missing or extra clip
    cli.call("media", "select", clip_loud)
    before_fail = digest(cli.workspace)
    fail_preview_missing = cli.call("automation", "preview", wf_fail, "--scope", "selection")
    assert "audioMatchError" in fail_preview_missing
    assert fail_preview_missing["items"][0]["compatible"] is False
    cli.call("automation", "apply", wf_fail, "--scope", "selection", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before_fail

    cli.call("media", "select", clip_loud, clip_quiet, clip_dual)
    before_extra = digest(cli.workspace)
    fail_preview_extra = cli.call("automation", "preview", wf_fail, "--scope", "selection")
    assert "audioMatchError" in fail_preview_extra
    assert all(row["compatible"] is False for row in fail_preview_extra["items"])
    cli.call("automation", "apply", wf_fail, "--scope", "selection", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before_extra
    cli.call("automation", "run", wf_fail, "--scope", "selection", "--preset", "prototype", "--dry-run",
             expected=("E_AUTOMATION", 1))

    # missingTargetPolicy: "skipMissing" applies matched clips and leaves unmatched untouched
    wf_skip_payload = {
        "id": str(uuid4()),
        "version": 10,
        "name": "Match Audio Replay SkipMissing",
        "steps": [],
        "audioMatch": [{
            "id": str(uuid4()),
            "title": "Match Audio",
            "mode": "tone",
            "missingTargetPolicy": "skipMissing",
            "entries": [
                audio_match_entry(clip_loud, -3.5, 80.0),
                audio_match_entry(root / "missing-recorded.mov", 2.0, 80.0),
            ],
        }],
    }
    wf_skip = root / "match-audio-v10-skip.json"
    wf_skip.write_text(json.dumps(wf_skip_payload))

    cli.call("media", "select", clip_loud, clip_dual)
    applied_skip = cli.call("automation", "apply", wf_skip, "--scope", "selection")
    assert applied_skip["audioMatch"]["matchedTargets"] == [str(clip_loud)], applied_skip
    assert applied_skip["audioMatch"]["changedTargets"] == [str(clip_loud)], applied_skip
    assert applied_skip["audioMatch"]["unmatchedTargets"] == [str(clip_dual)], applied_skip
    assert applied_skip["audioMatch"]["skippedMissingEntries"] == ["missing-recorded.mov"], applied_skip
    assert cli.call("audio", "show", "--file", clip_loud)["gainDB"] == -3.5
    assert cli.call("audio", "show", "--file", clip_loud)["highPassHz"] == 80.0
    dual_audio = cli.call("audio", "show", "--file", clip_dual)
    assert dual_audio["gainDB"] == 0 and "highPassHz" not in dual_audio
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    # Still-only workspace on a v10 audioMatch workflow skips cleanly without E_AUTOMATION
    still_cli = CLI(cli.binary, root / "still-only-workspace.json")
    still_cli.call("workspace", "init")
    still_cli.call("media", "add", PHOTO)
    still_out = root / "still-only-out"
    still_run = still_cli.call("automation", "run", wf_fail, still_out, "--scope", "all", "--dry-run")
    assert still_run["jobs"] == [], still_run
    assert still_run["skipped"] == [str(PHOTO)], still_run
    assert len(still_run["workflowSkipped"]) == 1, still_run
    assert still_run["workflowSkipped"][0]["file"] == str(PHOTO), still_run
    assert "video" in still_run["workflowSkipped"][0]["error"].lower(), still_run
    assert "audioMatch" not in still_run, still_run
    assert not still_out.exists()


def cli_parity(cli, root):
    inventory = cli.call("capabilities", without_workspace=True)
    raw_commands = inventory.get("commands")
    assert isinstance(raw_commands, list) and raw_commands, inventory
    cap_list = [entry["command"] for entry in raw_commands]
    assert all(isinstance(cid, str) and cid for cid in cap_list), raw_commands
    assert len(cap_list) == len(set(cap_list)), "duplicate command ids in capabilities"
    cap_ids = set(cap_list)

    parity = json.loads((ROOT / "Tests/Resources/cli-parity.json").read_text())
    json_commands = parity["commands"]
    json_ids = {entry["id"] for entry in json_commands}

    doc_text = (ROOT / "CLI.md").read_text()
    # Exclude the Parity inventory gap table so planned-command mentions do not count as command docs.
    doc_body = re.sub(r"(?ms)^## Parity inventory\b.*?(?=^## |\Z)", "", doc_text)
    expanded = set()
    for match in re.finditer(r"`([a-z][a-z0-9-]*(?:\s+[a-z][a-z0-9-]*)?)\s+([a-z][a-z0-9-]*(?:/[a-z][a-z0-9-]*)+)`", doc_body):
        prefix = match.group(1)
        for verb in match.group(2).split("/"):
            expanded.add(f"{prefix} {verb}")
    list_re = re.compile(
        r"`([a-z][a-z0-9-]*(?:\s+[a-z][a-z0-9-]*)?)\s+([a-z][a-z0-9-]*)(?:\s+[^`]*)?`"
        r"((?:(?:\s*,\s*|\s+and\s+)`[a-z][a-z0-9-]*(?:\s+[^`]*)?`)+)"
    )
    for match in list_re.finditer(doc_body):
        prefix = match.group(1)
        expanded.add(f"{prefix} {match.group(2)}")
        for verb in re.findall(r"`([a-z][a-z0-9-]*)(?:\s+[^`]*)?`", match.group(3)):
            expanded.add(f"{prefix} {verb}")

    def in_cli_doc(cmd_id):
        if cmd_id in expanded:
            return True
        if re.search(r"(?<![A-Za-z0-9_-])" + re.escape(cmd_id) + r"(?![A-Za-z0-9_-])", doc_body):
            return True
        parts = cmd_id.split()
        prefix = " ".join(parts[:-1])
        verb = parts[-1]
        for match in re.finditer(r"(?<![A-Za-z0-9_-])" + re.escape(prefix) + r"\s+([a-z][a-z0-9-]*(?:/[a-z][a-z0-9-]*)+)", doc_body):
            if verb in match.group(1).split("/"):
                return True
        return False

    in_cap_not_json = sorted(cap_ids - json_ids)
    in_json_not_cap = sorted(json_ids - cap_ids)
    json_cap_mismatch = sorted(entry["id"] for entry in json_commands if entry["inCapabilities"] != (entry["id"] in cap_ids))
    in_cap_not_doc = sorted(cid for cid in cap_ids if not in_cli_doc(cid))
    json_doc_mismatch = sorted(entry["id"] for entry in json_commands if entry["inCLIdoc"] != in_cli_doc(entry["id"]))

    strict = os.environ.get("LUTTY_PARITY_STRICT") == "1"
    print(
        f"cli_parity ({'strict' if strict else 'report-only'}; capabilities={len(cap_ids)}, json={len(json_ids)}):\n"
        f"  inCapabilitiesNotInJSON ({len(in_cap_not_json)}): {in_cap_not_json}\n"
        f"  inJSONNotInCapabilities ({len(in_json_not_cap)}): {in_json_not_cap}\n"
        f"  jsonInCapabilitiesMismatch ({len(json_cap_mismatch)}): {json_cap_mismatch}\n"
        f"  inCapabilitiesNotInCLIdoc ({len(in_cap_not_doc)}): {in_cap_not_doc}\n"
        f"  jsonInCLIdocMismatch ({len(json_doc_mismatch)}): {json_doc_mismatch}",
        flush=True,
    )
    if strict:
        assert not in_cap_not_json, f"capabilities missing from cli-parity.json: {in_cap_not_json}"
        assert not in_json_not_cap, f"cli-parity.json commands missing from capabilities: {in_json_not_cap}"
        assert not json_cap_mismatch, f"cli-parity.json inCapabilities mismatch: {json_cap_mismatch}"
        assert not in_cap_not_doc, f"capabilities commands missing from CLI.md: {in_cap_not_doc}"
        assert not json_doc_mismatch, f"cli-parity.json inCLIdoc mismatch: {json_doc_mismatch}"


def export_quick(cli, root):
    import fcntl
    import time
    import zlib

    def write_solid_png(path, width, height, rgb):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    def wait_for_export_worker(timeout=5.0):
        worker_lock = Path(str(cli.workspace) + ".export-worker.lock")
        if not worker_lock.exists():
            return
        deadline = time.monotonic() + timeout
        while True:
            with worker_lock.open("r+b") as handle:
                try:
                    fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise AssertionError("export worker did not release its lock in time")
                    time.sleep(0.02)
                else:
                    fcntl.flock(handle, fcntl.LOCK_UN)
                    return

    first = root / "first.png"
    second_src = root / "second-src"
    second_src.mkdir()
    second = second_src / "second.png"
    write_solid_png(first, 120, 80, (40, 120, 200))
    write_solid_png(second, 160, 80, (200, 110, 40))

    cli.call("workspace", "init")
    cli.call("media", "add", first, second)
    cli.call("media", "select", first)

    # Fresh workspace JSON has no lastExport and fails cleanly with E_EXPORT.
    initial_payload = json.loads(cli.workspace.read_text())
    assert "lastExport" not in initial_payload["state"], initial_payload["state"]
    cli.call("export", "quick", expected=("E_EXPORT", 1))

    lock_file = Path(str(cli.workspace) + ".lock")
    lock_file.unlink(missing_ok=True)
    cli.call("export", "quick", "--dry-run", expected=("E_EXPORT", 1))
    assert not lock_file.exists(), "dry-run should not acquire the workspace lock"

    # Run a custom preset export with explicit dimensions/format and destination.
    custom_dir = root / "quick-custom"
    run_result = cli.call(
        "export", "run", custom_dir,
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":64}',
    )
    assert run_result["failures"] == 0 and len(run_result["jobs"]) == 1, run_result
    first_out = Path(run_result["jobs"][0]["output"])
    assert first_out.resolve().parent == custom_dir.resolve() and first_out.suffix == ".png", first_out
    first_info = probe(first_out)
    assert first_info["width"] == 64 and first_info["height"] == 43, first_info

    saved_before_quick = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_before_quick["preset"] == "custom", saved_before_quick
    assert saved_before_quick["settings"]["format"] == "png", saved_before_quick
    assert saved_before_quick["settings"]["longEdge"] == "64", saved_before_quick

    # export plan and export batch must leave lastExport unchanged.
    cli.call("export", "plan", root / "plan-out", "--preset", "instagram-feed")
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"] == saved_before_quick
    batch_dir = root / "batch-out"
    batch_result = cli.call(
        "export", "batch", batch_dir,
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":32}',
        "--scope", "current",
    )
    assert batch_result["failures"] == 0 and len(batch_result["jobs"]) == 1, batch_result
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"] == saved_before_quick

    # --dry-run and --enqueue together fail with E_USAGE.
    cli.call("export", "quick", "--dry-run", "--enqueue", expected=("E_USAGE", 2))

    # Switch to the second item, wait for the export worker to exit, and verify --dry-run is lock-free.
    cli.call("media", "select", second)
    wait_for_export_worker()
    lock_file.unlink(missing_ok=True)
    before_dry = digest(cli.workspace)
    dry = cli.call("export", "quick", "--dry-run")
    assert not lock_file.exists(), "export quick --dry-run must be lock-free"
    assert digest(cli.workspace) == before_dry, "export quick --dry-run must not modify workspace"
    assert dry["preset"]["id"] == "custom", dry
    assert len(dry["jobs"]) == 1 and Path(dry["jobs"][0]["file"]).resolve() == second.resolve(), dry
    planned_out = Path(dry["jobs"][0]["output"])
    assert planned_out.resolve().parent == custom_dir.resolve() and planned_out.suffix == ".png", planned_out
    assert not planned_out.exists(), "export quick --dry-run must not write outputs"

    # Run export quick on second.png and verify same preset/dimensions rule without overwriting lastExport.
    quick_result = cli.call("export", "quick")
    assert quick_result["failures"] == 0 and len(quick_result["jobs"]) == 1, quick_result
    second_out = Path(quick_result["jobs"][0]["output"])
    assert second_out.resolve().parent == custom_dir.resolve() and second_out.suffix == ".png", second_out
    second_info = probe(second_out)
    assert second_info["width"] == 64 and second_info["height"] == 32, second_info
    saved_after_quick = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_after_quick == saved_before_quick, (saved_after_quick, saved_before_quick)

    # export quick --scope selection with two items produces two jobs.
    cli.call("media", "select", first, second)
    multi_quick = cli.call("export", "quick", "--scope", "selection")
    assert multi_quick["failures"] == 0 and len(multi_quick["jobs"]) == 2, multi_quick
    assert {Path(job["file"]).resolve() for job in multi_quick["jobs"]} == {first.resolve(), second.resolve()}, multi_quick
    assert all(Path(job["output"]).is_file() for job in multi_quick["jobs"]), multi_quick

    # export run without a directory argument records no destination and replays --location include beside each source.
    cli.call("media", "select", first)
    default_run = cli.call(
        "export", "run",
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":48}',
        "--location", "include",
    )
    assert default_run["failures"] == 0 and len(default_run["jobs"]) == 1, default_run
    assert Path(default_run["jobs"][0]["output"]).resolve().parent == (first.parent / "export").resolve(), default_run
    saved_default = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_default.get("destination") is None, saved_default
    assert saved_default["location"] is True, saved_default

    cli.call("media", "select", second)
    wait_for_export_worker()
    dry_default = cli.call("export", "quick", "--dry-run")
    assert dry_default["location"] == "include", dry_default
    assert len(dry_default["jobs"]) == 1 and dry_default["jobs"][0]["recipe"]["location"] == "include", dry_default
    assert Path(dry_default["jobs"][0]["output"]).resolve().parent == (second.parent / "export").resolve(), dry_default

    quick_default = cli.call("export", "quick")
    assert quick_default["failures"] == 0 and len(quick_default["jobs"]) == 1, quick_default
    quick_default_job = quick_default["jobs"][0]
    assert Path(quick_default_job["output"]).resolve().parent == (second.parent / "export").resolve(), quick_default_job
    assert quick_default_job["recipe"]["location"] == "include", quick_default_job
    assert quick_default_job["metadata"]["locationPolicy"] == "include", quick_default_job

    # Verify a named social preset (instagram-feed) with --aspect set carries across items.
    social_dir = root / "quick-social"
    cli.call("media", "select", first)
    social_run = cli.call("export", "run", social_dir, "--preset", "instagram-feed", "--aspect", "set")
    assert social_run["failures"] == 0 and len(social_run["jobs"]) == 1, social_run
    social_first = probe(Path(social_run["jobs"][0]["output"]))
    assert social_first["width"] == 1080 and social_first["height"] == 1350, social_first

    cli.call("media", "select", second)
    social_quick = cli.call("export", "quick")
    assert social_quick["failures"] == 0 and len(social_quick["jobs"]) == 1, social_quick
    social_second_path = Path(social_quick["jobs"][0]["output"])
    assert social_second_path.resolve().parent == social_dir.resolve() and "__instagram-feed" in social_second_path.stem
    social_second = probe(social_second_path)
    assert social_second["width"] == 1080 and social_second["height"] == 1350, social_second

    # Unwritable explicit destination must fail with E_EXPORT on both normal and --dry-run calls.
    os.chmod(social_dir, 0o555)
    try:
        cli.call("export", "quick", expected=("E_EXPORT", 1))
        cli.call("export", "quick", "--dry-run", expected=("E_EXPORT", 1))
    finally:
        os.chmod(social_dir, 0o755)

    # Wait for any worker before editing workspace.json directly.
    wait_for_export_worker()

    # Old-shape workspace JSON without lastExport loads cleanly and reports no previous export.
    stripped = json.loads(cli.workspace.read_text())
    del stripped["state"]["lastExport"]
    cli.workspace.write_text(json.dumps(stripped))
    old_status = cli.call("workspace", "status")
    assert len(old_status["files"]) == 2 and "lastExport" not in old_status, old_status
    old_error = cli.call("export", "quick", expected=("E_EXPORT", 1))
    assert "No previous export" in old_error, old_error

    # Malformed lastExport still loads cleanly and export quick reports E_EXPORT rather than a decode error.
    malformed = json.loads(cli.workspace.read_text())
    malformed["state"]["lastExport"] = {"preset": "custom", "aspect": "keep", "location": "yes", "settings": {}}
    cli.workspace.write_text(json.dumps(malformed))
    malformed_status = cli.call("workspace", "status")
    assert len(malformed_status["files"]) == 2 and "lastExport" not in malformed_status, malformed_status
    malformed_error = cli.call("export", "quick", expected=("E_EXPORT", 1))
    assert "No previous export" in malformed_error, malformed_error
    cli.call("media", "select", first)
    resaved_state = json.loads(cli.workspace.read_text())["state"]
    assert "lastExport" not in resaved_state, resaved_state


def record_cli(cli, root):
    # 1. composite layouts returns all 9 built-in layouts without a workspace
    layouts_res = cli.call("composite", "layouts", without_workspace=True)
    layouts = layouts_res["layouts"]
    assert len(layouts) == 9, layouts_res
    assert [layout["id"] for layout in layouts] == [
        "presenter", "presenter-thumbnail", "side-by-side", "screen",
        "picture-in-picture", "camera", "camera-panel", "two-up", "title-card",
    ], layouts
    assert [layout["number"] for layout in layouts] == list(range(1, 10)), layouts

    # 2. record devices returns JSON with expected top-level keys without a workspace or hardware assertions
    devices = cli.call("record", "devices", without_workspace=True)
    assert {"permissions", "cameras", "microphones", "screen"} <= set(devices.keys()), devices
    assert isinstance(devices["cameras"], list), devices
    assert isinstance(devices["microphones"], list), devices
    assert isinstance(devices["screen"], dict) and "available" in devices["screen"], devices
    for cam in devices["cameras"]:
        assert isinstance(cam.get("supportsHDR"), bool), cam
    for mic in devices["microphones"]:
        assert "inputChannelCount" in mic and (mic["inputChannelCount"] is None or isinstance(mic["inputChannelCount"], int)), mic

    # 3. record plan writes nothing to disk, reports files, estimate, and missing-attachment warnings
    sessions_root = root / "record-sessions"
    sessions_root.mkdir()
    missing_bg = root / "missing-bg.mp4"
    existing_slide = root / "slides.mp4"
    existing_slide.write_bytes(b"placeholder")
    missing_demo = root / "missing-demo.mov"
    plan = cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--microphone", "mic-test",
        "--display", "1",
        "--system-audio",
        "--voice-wav",
        "--background", missing_bg,
        "--content", f"{existing_slide},{missing_demo}",
        "--layout", "presenter",
        "--screen-fps", "60",
        "--folder", sessions_root,
        "--name", "CLI Demo",
        without_workspace=True,
    )
    assert list(sessions_root.iterdir()) == [], "record plan must not write any files or directories"
    file_names = [entry["fileName"] for entry in plan["files"]]
    assert file_names == ["camera.mov", "screen.mov", "voice.wav"], plan
    assert plan["estimatedBytesPerMinute"] > 0, plan
    assert plan["nextTakeNumber"] == 1 and plan["takeFolderName"] == "Take 1", plan
    assert any(str(missing_bg) in warning for warning in plan["warnings"]), plan["warnings"]
    assert any(str(missing_demo) in warning for warning in plan["warnings"]), plan["warnings"]
    attachments_by_path = {item["path"]: item for item in plan["attachments"]}
    assert attachments_by_path[str(missing_bg)]["exists"] is False, plan["attachments"]
    assert attachments_by_path[str(existing_slide)]["exists"] is True, plan["attachments"]
    assert attachments_by_path[str(missing_demo)]["exists"] is False, plan["attachments"]

    # record plan with --app + --display pairing and Stage 4 flags (--pointer-log, --hide-cursor)
    stage4_plan = cli.call(
        "record", "plan",
        "--app", "com.apple.Keynote",
        "--display", "1",
        "--pointer-log",
        "--hide-cursor",
        "--folder", sessions_root,
        "--name", "Keynote Demo",
        without_workspace=True,
    )
    assert stage4_plan["recordPointerLog"] is True, stage4_plan
    assert stage4_plan["showsCursor"] is False, stage4_plan
    assert stage4_plan["settings"]["recordPointerLog"] is True, stage4_plan["settings"]
    assert stage4_plan["settings"]["showsCursor"] is False, stage4_plan["settings"]
    assert stage4_plan["settings"]["screen"]["kind"] == "application", stage4_plan["settings"]["screen"]
    assert stage4_plan["settings"]["screen"]["bundleIdentifier"] == "com.apple.Keynote", stage4_plan["settings"]["screen"]
    assert stage4_plan["settings"]["screen"]["displayID"] == 1, stage4_plan["settings"]["screen"]
    assert stage4_plan["microphoneChannelMode"] == "mono" and stage4_plan["cameraHDR"] is False, stage4_plan

    # record plan with --mic-channels and --hdr flags (Plan 64, UX-290)
    pro_plan = cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--microphone", "mic-test",
        "--mic-channels", "stereo",
        "--hdr", "on",
        "--folder", sessions_root,
        "--name", "Pro Audio HDR",
        without_workspace=True,
    )
    assert pro_plan["microphoneChannelMode"] == "stereo" and pro_plan["cameraHDR"] is True, pro_plan
    assert pro_plan["settings"]["microphoneChannelMode"] == "stereo", pro_plan["settings"]
    assert pro_plan["settings"]["cameraHDR"] is True, pro_plan["settings"]
    cli.call(
        "record", "plan",
        "--microphone", "mic-test",
        "--mic-channels", "quad",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--hdr", "maybe",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    # Reject --window combined with --display or --app
    cli.call(
        "record", "plan",
        "--window", "42",
        "--display", "1",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "record", "plan",
        "--window", "42",
        "--app", "com.apple.Keynote",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    # record plan with no sources fails with E_USAGE
    cli.call("record", "plan", "--folder", sessions_root, expected=("E_USAGE", 2), without_workspace=True)

    # record plan with unknown layout fails with E_USAGE
    cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--layout", "not-a-real-layout",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    # 4. record session show validates a v1 synthetic take folder (backward compatibility)
    take_dir = root / "Synthetic 2026-12-04" / "Take 1"
    take_dir.mkdir(parents=True)
    voice_file = take_dir / "voice.wav"
    voice_file.write_bytes(b"RIFF\x24\x00\x00\x00WAVE")
    manifest = {
        "version": 1,
        "id": str(uuid4()),
        "name": "Synthetic",
        "takeNumber": 1,
        "createdAt": "2026-12-04T15:30:00Z",
        "status": "completed",
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 3000000000,
        },
        "streams": {
            "microphone": {
                "kind": "microphone",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "voice.wav",
                "container": "wav",
                "isFragmented": False,
                "timing": {
                    "firstSampleNanoseconds": 1005000000,
                    "lastSampleNanoseconds": 2995000000,
                    "startOffsetNanoseconds": 5000000,
                    "durationNanoseconds": 1990000000,
                    "isVariableFrameRate": False,
                },
                "audio": {
                    "content": "microphone",
                    "codec": "pcm",
                    "sampleRate": 48000,
                    "channels": 1,
                },
                "sourceDevice": {
                    "deviceID": "mic-1",
                    "displayName": "Test Mic",
                },
            }
        },
    }
    (take_dir / "session.json").write_text(json.dumps(manifest))

    shown = cli.call("record", "session", "show", take_dir, without_workspace=True)
    assert shown["validation"]["valid"] is True, shown
    assert shown["validation"]["streamCount"] == 1, shown
    assert shown["validation"]["allDeclaredFilesReadable"] is True, shown
    assert shown["manifest"]["name"] == "Synthetic", shown
    assert shown["manifest"]["takeNumber"] == 1, shown

    # 5. v2 synthetic session.json with layoutID, attachments, and cues round-trips through record session show
    v2_take_dir = root / "SyntheticV2 2026-12-05" / "Take 1"
    v2_take_dir.mkdir(parents=True)
    (v2_take_dir / "voice.wav").write_bytes(b"RIFF\x24\x00\x00\x00WAVE")
    v2_manifest = {
        "version": 2,
        "id": str(uuid4()),
        "name": "Synthetic V2",
        "takeNumber": 1,
        "createdAt": "2026-12-05T07:00:00Z",
        "status": "completed",
        "layoutID": "side-by-side",
        "attachments": [
            {
                "role": "background",
                "index": 0,
                "originalPath": "/tmp/beach.mp4",
                "copiedFileName": "attachments/beach.mp4",
            },
            {
                "role": "content",
                "index": 0,
                "originalPath": "/tmp/missing.mov",
                "copyError": "Attachment file not found",
            },
        ],
        "cues": [
            {"kind": {"kind": "mark"}, "clockNanoseconds": 1000000000},
            {"kind": {"kind": "layout", "number": 3}, "clockNanoseconds": 1500000000},
            {"kind": {"kind": "focus-next"}, "clockNanoseconds": 2000000000},
            {"kind": {"kind": "content-start", "index": 0}, "clockNanoseconds": 2500000000},
            {"kind": {"kind": "redo-from-here"}, "clockNanoseconds": 3000000000},
        ],
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 3000000000,
        },
        "streams": manifest["streams"],
    }
    (v2_take_dir / "session.json").write_text(json.dumps(v2_manifest))

    shown_v2 = cli.call("record", "session", "show", v2_take_dir, without_workspace=True)
    assert shown_v2["validation"]["valid"] is True, shown_v2
    assert shown_v2["validation"]["version"] == 2, shown_v2
    assert shown_v2["validation"]["layoutID"] == "side-by-side", shown_v2
    assert shown_v2["validation"]["attachmentCount"] == 2, shown_v2
    assert shown_v2["validation"]["cueCount"] == 5, shown_v2
    assert shown_v2["manifest"]["layoutID"] == "side-by-side", shown_v2
    assert shown_v2["manifest"]["attachments"] == v2_manifest["attachments"], shown_v2
    assert shown_v2["manifest"]["cues"] == v2_manifest["cues"], shown_v2

    # 5b. Check that record session show reports pointerLogFileName when present
    v2_ptr_dir = root / "PointerTake 2026-12-05" / "Take 1"
    v2_ptr_dir.mkdir(parents=True)
    (v2_ptr_dir / "voice.wav").write_bytes(b"RIFF\x24\x00\x00\x00WAVE")
    (v2_ptr_dir / "pointer.ndjson").write_text('{"clockNanoseconds":100000000,"x":0.5,"y":0.5,"displayID":1}\n')
    ptr_manifest = dict(v2_manifest)
    ptr_manifest["id"] = str(uuid4())
    ptr_manifest["name"] = "PointerTake"
    ptr_manifest["pointerLogFileName"] = "pointer.ndjson"
    (v2_ptr_dir / "session.json").write_text(json.dumps(ptr_manifest))
    shown_ptr = cli.call("record", "session", "show", v2_ptr_dir, without_workspace=True)
    assert shown_ptr["validation"]["valid"] is True, shown_ptr
    assert shown_ptr["validation"]["pointerLogFileName"] == "pointer.ndjson", shown_ptr
    assert shown_ptr["manifest"]["pointerLogFileName"] == "pointer.ndjson", shown_ptr

    # Missing folder fails with E_IO; invalid manifest fails with E_INVALID
    cli.call("record", "session", "show", root / "does-not-exist", expected=("E_IO", 1), without_workspace=True)
    bad_dir = root / "bad-take"
    bad_dir.mkdir()
    (bad_dir / "session.json").write_text("{not valid json")
    cli.call("record", "session", "show", bad_dir, expected=("E_INVALID", 1), without_workspace=True)

    # 6. record session recover repairs a SIGKILL-unfinalized WAV in an in-progress take and updates session.json
    recover_dir = root / "Recoverable 2026-12-05" / "Take 1"
    recover_dir.mkdir(parents=True)
    expected_frames = 4800
    pcm_payload = struct.pack(f"<{expected_frames}f", *([0.125] * expected_frames))
    # Build a 44-byte Float32 PCM WAV with zeroed RIFF and data chunk sizes plus 3 trailing partial-frame bytes.
    unfinalized_wav = (
        b"RIFF" + struct.pack("<I", 0) + b"WAVE"
        + b"fmt " + struct.pack("<IHHIIHH", 16, 3, 1, 48000, 192000, 4, 32)
        + b"data" + struct.pack("<I", 0)
        + pcm_payload
        + b"\xAB\xCD\xEF"
    )
    recover_wav = recover_dir / "voice.wav"
    recover_wav.write_bytes(unfinalized_wav)
    in_progress_manifest = {
        "version": 2,
        "id": str(uuid4()),
        "name": "Recoverable",
        "takeNumber": 1,
        "createdAt": "2026-12-05T08:00:00Z",
        "status": "in-progress",
        "layoutID": "presenter",
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
        },
        "streams": {
            "microphone": {
                "kind": "microphone",
                "status": "recording",
                "writerOutcome": "unfinalized",
                "fileName": "voice.wav",
                "container": "wav",
                "isFragmented": False,
                "timing": {
                    "firstSampleNanoseconds": 1020000000,
                    "startOffsetNanoseconds": 20000000,
                    "isVariableFrameRate": False,
                },
                "audio": {
                    "content": "microphone",
                    "codec": "pcm",
                    "sampleRate": 48000,
                    "channels": 1,
                },
                "sourceDevice": {
                    "deviceID": "mic-1",
                    "displayName": "Test Mic",
                },
            }
        },
    }
    (recover_dir / "session.json").write_text(json.dumps(in_progress_manifest))

    recovered = cli.call("record", "session", "recover", recover_dir, without_workspace=True)
    assert recovered["validation"]["valid"] is True, recovered
    assert recovered["validation"]["status"] == "partially-recovered", recovered
    assert recovered["manifest"]["status"] == "partially-recovered", recovered
    assert recovered["validation"]["allDeclaredFilesReadable"] is True, recovered
    assert len(recovered["validation"]["streams"]) == 1, recovered
    mic_stream = recovered["validation"]["streams"][0]
    assert mic_stream["kind"] == "microphone", mic_stream
    assert mic_stream["status"] == "partially-recovered", mic_stream
    assert mic_stream["codecPlayability"] == "playable", mic_stream
    assert mic_stream["byteCount"] == 44 + len(pcm_payload), mic_stream
    # Verify WAV header sizes were actually repaired and trailing partial bytes truncated.
    repaired_bytes = recover_wav.read_bytes()
    assert len(repaired_bytes) == 44 + len(pcm_payload), len(repaired_bytes)
    assert struct.unpack("<I", repaired_bytes[4:8])[0] == 36 + len(pcm_payload)
    assert struct.unpack("<I", repaired_bytes[40:44])[0] == len(pcm_payload)
    # Persisted session.json reflects recovered state and re-running recover is rejected.
    shown_recovered = cli.call("record", "session", "show", recover_dir, without_workspace=True)
    assert shown_recovered["manifest"]["status"] == "partially-recovered", shown_recovered
    cli.call("record", "session", "recover", recover_dir, expected=("E_RECORD", 1), without_workspace=True)
    cli.call("record", "session", "recover", root / "does-not-exist", expected=("E_IO", 1), without_workspace=True)

    # 7. Unmounted /Volumes/<name> target warns in record plan and fails cleanly in record run
    missing_volume_folder = "/Volumes/NonexistentLUTTYHardeningVolume/Takes"
    unmounted_plan = cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--folder", missing_volume_folder,
        "--name", "External Drive Check",
        without_workspace=True,
    )
    assert any("not mounted" in warning.lower() for warning in unmounted_plan["warnings"]), unmounted_plan["warnings"]
    cli.call(
        "record", "run",
        "--camera", "cam-test",
        "--folder", missing_volume_folder,
        "--duration", "0.2",
        expected=("E_IO", 1),
        without_workspace=True,
    )


def composite_cli(cli, root):
    import math
    import zlib

    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny composite_cli fixtures."

    def write_solid_png(path, width, height, rgb):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    def write_tone_wav(path, duration=0.8, freq=440.0, sample_rate=48000):
        count = int(duration * sample_rate)
        samples = [0.2 * math.sin(2.0 * math.pi * freq * i / sample_rate) for i in range(count)]
        pcm = struct.pack(f"<{count}f", *samples)
        riff_size = 36 + len(pcm)
        wav = (
            b"RIFF" + struct.pack("<I", riff_size) + b"WAVE"
            + b"fmt " + struct.pack("<IHHIIHH", 16, 3, 1, sample_rate, sample_rate * 4, 4, 32)
            + b"data" + struct.pack("<I", len(pcm)) + pcm
        )
        path.write_bytes(wav)

    def make_video(path, color_hex, duration=0.8, with_audio=False):
        cmd = [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", f"color=c={color_hex}:s=64x36:r=24:d={duration}",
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

    cam_clip = root / "camera.mp4"
    screen_clip = root / "screen.mp4"
    slides_clip = root / "slides.mp4"
    bg_png = root / "background.png"
    voice_wav = root / "voice.wav"
    make_video(cam_clip, "0xCC3333", duration=0.8, with_audio=True)
    make_video(screen_clip, "0x3366CC", duration=0.8, with_audio=False)
    make_video(slides_clip, "0x33AA66", duration=0.8, with_audio=False)
    write_solid_png(bg_png, 64, 36, (24, 28, 36))
    write_tone_wav(voice_wav, duration=0.8, freq=440.0)

    # 1. composite layouts returns all 9 built-in layouts
    layouts_res = cli.call("composite", "layouts", without_workspace=True)
    assert len(layouts_res["layouts"]) == 9, layouts_res

    # 2. composite new (manual camera + screen + background + voice)
    proj_path = root / "demo.composite.json"
    created = cli.call(
        "composite", "new", proj_path,
        "--camera", cam_clip,
        "--screen", screen_clip,
        "--background", bg_png,
        "--voice", voice_wav,
        "--layout", "presenter",
        "--width", "64",
        "--height", "36",
        "--fps", "24",
        "--name", "Tiny Composite",
        without_workspace=True,
    )
    assert Path(created["path"]).is_file(), created
    assert created["project"]["name"] == "Tiny Composite", created
    assert [s["id"] for s in created["project"]["sources"]] == ["camera", "screen", "background", "voice"], created
    assert created["project"]["output"]["width"] == 64 and created["project"]["output"]["height"] == 36, created

    # Existing project refused without --force
    cli.call("composite", "new", proj_path, "--camera", cam_clip, expected=("E_EXISTS", 1), without_workspace=True)

    # 3. composite source add / update / remove & offset nudge
    added = cli.call(
        "composite", "source", proj_path,
        "--action", "add",
        "--id", "slides",
        "--path", slides_clip,
        "--role", "content",
        "--label", "Slides Deck",
        "--offset", "0.1",
        without_workspace=True,
    )
    assert any(s["id"] == "slides" and abs(s["offsetSeconds"] - 0.1) < 1e-6 for s in added["project"]["sources"]), added

    updated_src = cli.call(
        "composite", "source", proj_path,
        "--action", "update",
        "--id", "slides",
        "--offset", "0.25",
        "--gain", "0.8",
        without_workspace=True,
    )
    slides_entry = next(s for s in updated_src["project"]["sources"] if s["id"] == "slides")
    assert abs(slides_entry["offsetSeconds"] - 0.25) < 1e-6 and abs(slides_entry["audioGain"] - 0.8) < 1e-6, slides_entry

    # 4. composite scene: layout switch (cut), focus cycle, title card insert
    cut_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "cut",
        "--time", "0.4",
        "--layout", "side-by-side",
        "--transition", "crossfade",
        "--transition-seconds", "0.1",
        without_workspace=True,
    )
    assert len(cut_res["project"]["scenes"]) == 2, cut_res["project"]["scenes"]
    assert cut_res["project"]["scenes"][1]["layoutID"] == "side-by-side", cut_res["project"]["scenes"]

    focus_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "focus",
        "--time", "0.4",
        without_workspace=True,
    )
    assert focus_res["project"]["scenes"][1]["focusSourceID"] == "slides", focus_res["project"]["scenes"]

    # composite scene --focus-region (set/update/clear/validate) and --content alias for --secondary (Plan 64)
    second_scene_id = focus_res["project"]["scenes"][1]["id"]
    region_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "set",
        "--id", second_scene_id,
        "--focus-region", "0.1,0.1,0.5,0.5",
        "--content", "screen",
        without_workspace=True,
    )
    updated_scene = next(s for s in region_res["project"]["scenes"] if s["id"] == second_scene_id)
    assert updated_scene["secondarySourceID"] == "screen", updated_scene
    assert abs(updated_scene["focusRegion"]["x"] - 0.1) < 1e-6 and abs(updated_scene["focusRegion"]["width"] - 0.5) < 1e-6, updated_scene
    cli.call(
        "composite", "scene", proj_path,
        "--action", "update",
        "--id", second_scene_id,
        "--focus-region", "0.8,0.0,0.5,0.5",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cleared_region = cli.call(
        "composite", "scene", proj_path,
        "--action", "update",
        "--id", second_scene_id,
        "--focus-region", "clear",
        without_workspace=True,
    )
    cleared_scene = next(s for s in cleared_region["project"]["scenes"] if s["id"] == second_scene_id)
    assert "focusRegion" not in cleared_scene, cleared_scene

    card_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "title-card",
        "--time", "0.0",
        "--duration", "0.2",
        "--title", "Intro Card",
        "--subtitle", "CLI Test",
        "--background-hex", "#18202C",
        without_workspace=True,
    )
    assert card_res["project"]["scenes"][0]["layoutID"] == "title-card", card_res["project"]["scenes"]
    assert card_res["project"]["scenes"][0]["titleCard"]["title"] == "Intro Card", card_res["project"]["scenes"]

    # Remove extra source cleanly after testing focus
    removed_src = cli.call(
        "composite", "source", proj_path,
        "--action", "remove",
        "--id", "slides",
        without_workspace=True,
    )
    assert all(s["id"] != "slides" for s in removed_src["project"]["sources"]), removed_src

    # 5. composite audio & composite output
    audio_res = cli.call(
        "composite", "audio", proj_path,
        "--primary-voice", "voice",
        "--music-duck-db", "-14",
        "--fade-in", "0.05",
        "--fade-out", "0.05",
        "--ceiling-db", "-1.5",
        without_workspace=True,
    )
    assert audio_res["audio"]["primaryVoiceSourceID"] == "voice", audio_res
    assert abs(audio_res["audio"]["musicDuckDB"] - (-14.0)) < 1e-6, audio_res
    assert abs(audio_res["audio"]["ceilingDB"] - (-1.5)) < 1e-6, audio_res

    output_res = cli.call(
        "composite", "output", proj_path,
        "--width", "64",
        "--height", "36",
        "--fps", "24",
        "--container", "mp4",
        "--codec", "h264",
        "--dynamic-range", "sdr",
        "--audio-codec", "aac",
        "--end-policy", "hold",
        "--half-scale-preview", "false",
        without_workspace=True,
    )
    assert output_res["output"]["width"] == 64 and output_res["output"]["height"] == 36, output_res

    # 6. composite plan: standalone determinism + --workspace saved edits parity
    plan_a = cli.call("composite", "plan", proj_path, without_workspace=True)
    plan_b = cli.call("composite", "plan", proj_path, without_workspace=True)
    assert plan_a == plan_b, "composite plan must be deterministic"
    assert plan_a["durationSeconds"] > 0 and plan_a["frameCount"] > 0, plan_a
    assert plan_a["canvasSize"] == {"width": 64, "height": 36}, plan_a
    assert plan_a["workspaceApplied"] is False and plan_a["appliedSourceEdits"] == [], plan_a
    assert len(plan_a["scenes"]) >= 2, plan_a["scenes"]
    for scene in plan_a["scenes"]:
        for slot in scene["slots"]:
            assert {"role", "sourceID", "frameTopLeft", "frameBottomLeft", "sourceTimeRange"} <= set(slot.keys()), slot
    assert any(v["sourceID"] == "voice" and v["isPrimaryVoice"] is True for v in plan_a["audioVoices"]), plan_a["audioVoices"]

    # Create a workspace with saved edits for screen_clip and verify --workspace picks them up
    cli.call("workspace", "init")
    cli.call("media", "add", screen_clip)
    cli.call("media", "select", screen_clip)
    cli.call("picture", "set", json.dumps({"exposure": 0.45}))
    ws_plan = cli.call("composite", "plan", proj_path)
    assert ws_plan["workspaceApplied"] is True, ws_plan
    assert "screen" in ws_plan["appliedSourceEdits"], ws_plan

    # Also test Automation v12 Composite workflow replay via composite plan --workflow
    wf_path = root / "composite-wf.json"
    wf_payload = {
        "id": str(uuid4()),
        "version": 12,
        "name": "Composite Switch",
        "steps": [],
        "composite": [
            {
                "id": str(uuid4()),
                "title": "Switch Output to 96x54",
                "change": {
                    "kind": "output",
                    "output": {
                        "width": 96,
                        "height": 54,
                        "frameRate": {"numerator": 24, "denominator": 1},
                        "container": "mp4",
                        "codec": "h264",
                        "dynamicRange": "sdr",
                        "videoBitrate": 2000000,
                        "audioCodec": "aac",
                        "audioBitrate": 128000,
                        "endPolicy": "holdLastFrame",
                        "halfScalePreview": False,
                    },
                },
            }
        ],
    }
    wf_path.write_text(json.dumps(wf_payload))
    validated_wf = cli.call("automation", "validate", wf_path, without_workspace=True)
    assert validated_wf["version"] == 12 and len(validated_wf["compositeSteps"]) == 1, validated_wf
    wf_plan = cli.call("composite", "plan", proj_path, "--workflow", wf_path, without_workspace=True)
    assert wf_plan["canvasSize"] == {"width": 96, "height": 54}, wf_plan

    # 7. composite frame: renders valid PNG and guards against overwriting without --force
    frame_png = root / "frame.png"
    frame_res = cli.call("composite", "frame", frame_png, proj_path, "--time", "0.3", without_workspace=True)
    assert frame_png.is_file() and frame_png.stat().st_size > 0, frame_res
    assert frame_res["width"] == 64 and frame_res["height"] == 36, frame_res
    assert frame_png.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), "output must be a valid PNG"
    cli.call("composite", "frame", frame_png, proj_path, "--time", "0.3", expected=("E_EXISTS", 1), without_workspace=True)
    cli.call("composite", "frame", frame_png, proj_path, "--time", "0.3", "--force", without_workspace=True)

    # 8. composite run: exports playable MP4 with video + audio
    export_mp4 = root / "composite-out.mp4"
    run_res = cli.call("composite", "run", export_mp4, proj_path, without_workspace=True)
    assert export_mp4.is_file() and export_mp4.stat().st_size > 0, run_res
    assert run_res["videoFramesWritten"] > 0, run_res
    assert run_res["audioFramesWritten"] > 0, run_res
    assert run_res["fileSizeBytes"] > 0 and run_res["receipt"], run_res
    probed = probe(export_mp4)
    assert probed["width"] == 64 and probed["height"] == 36, probed
    cli.call("composite", "run", export_mp4, proj_path, expected=("E_EXISTS", 1), without_workspace=True)

    # 9. composite new --session FOLDER (Plan 82 handover with offsets, duplicate audio, attachments, cues, pointer log)
    take_dir = root / "Handover 2026-12-05" / "Take 1"
    take_dir.mkdir(parents=True)
    shutil.copy(cam_clip, take_dir / "camera.mov")
    shutil.copy(screen_clip, take_dir / "screen.mov")
    shutil.copy(voice_wav, take_dir / "voice.wav")
    att_dir = take_dir / "attachments"
    att_dir.mkdir()
    shutil.copy(bg_png, att_dir / "bg.png")
    shutil.copy(slides_clip, att_dir / "slides.mp4")
    (take_dir / "pointer.ndjson").write_text('{"clockNanoseconds":100000000,"x":0.5,"y":0.5,"displayID":1}\n')

    session_manifest = {
        "version": 2,
        "id": str(uuid4()),
        "name": "Handover Demo",
        "takeNumber": 1,
        "createdAt": "2026-12-05T10:00:00Z",
        "status": "completed",
        "layoutID": "presenter",
        "pointerLogFileName": "pointer.ndjson",
        "attachments": [
            {"role": "background", "index": 0, "originalPath": str(bg_png), "copiedFileName": "attachments/bg.png"},
            {"role": "content", "index": 0, "originalPath": str(slides_clip), "copiedFileName": "attachments/slides.mp4"},
        ],
        "cues": [
            {"kind": {"kind": "layout", "number": 3}, "clockNanoseconds": 1300000000},
            {"kind": {"kind": "content-start", "index": 0}, "clockNanoseconds": 1400000000},
            {"kind": {"kind": "mark"}, "clockNanoseconds": 1500000000},
        ],
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 1800000000,
        },
        "streams": {
            "camera": {
                "kind": "camera",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "camera.mov",
                "container": "mov",
                "isFragmented": True,
                "timing": {
                    "firstSampleNanoseconds": 1050000000,
                    "lastSampleNanoseconds": 1800000000,
                    "startOffsetNanoseconds": 50000000,
                    "durationNanoseconds": 750000000,
                    "isVariableFrameRate": False,
                },
                "video": {"codec": "h264", "width": 64, "height": 36, "nominalFrameRate": 24},
                "audio": {"content": "microphone", "codec": "aac", "sampleRate": 48000, "channels": 1, "duplicateOf": "microphone"},
            },
            "screen": {
                "kind": "screen",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "screen.mov",
                "container": "mov",
                "isFragmented": True,
                "timing": {
                    "firstSampleNanoseconds": 1000000000,
                    "lastSampleNanoseconds": 1800000000,
                    "startOffsetNanoseconds": 0,
                    "durationNanoseconds": 800000000,
                    "isVariableFrameRate": True,
                },
                "video": {"codec": "h264", "width": 64, "height": 36, "nominalFrameRate": 24},
            },
            "microphone": {
                "kind": "microphone",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "voice.wav",
                "container": "wav",
                "isFragmented": False,
                "timing": {
                    "firstSampleNanoseconds": 1020000000,
                    "lastSampleNanoseconds": 1800000000,
                    "startOffsetNanoseconds": 20000000,
                    "durationNanoseconds": 780000000,
                    "isVariableFrameRate": False,
                },
                "audio": {"content": "microphone", "codec": "pcm", "sampleRate": 48000, "channels": 1},
            },
        },
    }
    (take_dir / "session.json").write_text(json.dumps(session_manifest))

    handover_proj = root / "handover.composite.json"
    handover_res = cli.call(
        "composite", "new", handover_proj,
        "--session", take_dir,
        "--width", "64",
        "--height", "36",
        without_workspace=True,
    )
    h_sources = {s["id"]: s for s in handover_res["project"]["sources"]}
    assert abs(h_sources["camera"]["offsetSeconds"] - 0.05) < 1e-6, h_sources["camera"]
    assert abs(h_sources["voice"]["offsetSeconds"] - 0.02) < 1e-6, h_sources["voice"]
    assert h_sources["camera"]["audioDuplicateOfSourceID"] == "voice" and h_sources["camera"]["audioMuted"] is True, h_sources["camera"]
    assert h_sources["screen"]["pointerLogPath"].endswith("pointer.ndjson"), h_sources["screen"]
    assert abs(h_sources["content-1"]["offsetSeconds"] - 0.4) < 1e-6, h_sources["content-1"]
    assert len(handover_res["project"]["marks"]) == 1, handover_res["project"]["marks"]
    assert len(handover_res["project"]["scenes"]) == 2 and handover_res["project"]["scenes"][1]["layoutID"] == "side-by-side", handover_res["project"]["scenes"]

    handover_plan = cli.call("composite", "plan", handover_proj, without_workspace=True)
    # Duplicate camera audio must not appear alongside voice in planned audio voices
    voice_ids = [v["sourceID"] for v in handover_plan["audioVoices"]]
    assert voice_ids == ["voice"], handover_plan["audioVoices"]

    # 10. view page record --section composite|capture|stream
    view_comp = cli.call("view", "page", "record", "--section", "composite")
    assert view_comp["page"] == "record" and view_comp["recordSection"] == "composite", view_comp
    view_cap = cli.call("view", "page", "record", "--section", "capture")
    assert view_cap["page"] == "record" and view_cap["recordSection"] == "capture", view_cap
    view_stream = cli.call("view", "page", "record", "--section", "stream")
    assert view_stream["page"] == "record" and view_stream["recordSection"] == "stream", view_stream
    # --section rejected on non-record pages
    cli.call("view", "page", "media", "--section", "composite", expected=("E_USAGE", 2))


def composite_regions_cli(cli, root):
    import zlib

    assert shutil.which("ffmpeg"), "ffmpeg is required to generate the composite_regions_cli fixture."

    def read_png_pixels(path):
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {path}"
        pos = 8
        width = height = bit_depth = color_type = None
        idat = bytearray()
        while pos < len(data):
            length = struct.unpack(">I", data[pos:pos + 4])[0]
            kind = data[pos + 4:pos + 8]
            chunk_data = data[pos + 8:pos + 8 + length]
            pos += 12 + length
            if kind == b"IHDR":
                width, height, bit_depth, color_type = struct.unpack(">IIBB", chunk_data[:10])
            elif kind == b"IDAT":
                idat.extend(chunk_data)
            elif kind == b"IEND":
                break
        assert bit_depth == 8 and color_type in (2, 6), (width, height, bit_depth, color_type)
        bpp = 4 if color_type == 6 else 3
        stride = width * bpp
        raw = zlib.decompress(bytes(idat))
        out = bytearray(height * stride)
        in_pos = 0
        for y in range(height):
            flt = raw[in_pos]
            in_pos += 1
            row = bytearray(raw[in_pos:in_pos + stride])
            in_pos += stride
            prev_offset = (y - 1) * stride
            out_offset = y * stride
            for i in range(stride):
                a = out[out_offset + i - bpp] if i >= bpp else 0
                b = out[prev_offset + i] if y > 0 else 0
                c = out[prev_offset + i - bpp] if (y > 0 and i >= bpp) else 0
                val = row[i]
                if flt == 1:
                    val = (val + a) & 0xFF
                elif flt == 2:
                    val = (val + b) & 0xFF
                elif flt == 3:
                    val = (val + ((a + b) >> 1)) & 0xFF
                elif flt == 4:
                    p = a + b - c
                    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                    pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                    val = (val + pr) & 0xFF
                out[out_offset + i] = val
        return width, height, bpp, bytes(out)

    def sample_rgb(img, x, y):
        width, height, bpp, pixels = img
        px = min(width - 1, max(0, int(round(x))))
        py = min(height - 1, max(0, int(round(y))))
        off = (py * width + px) * bpp
        return pixels[off], pixels[off + 1], pixels[off + 2]

    # 1. Generate a 2-second 320x180 synthetic multi-panel recording with audio:
    #    - Bright red screen panel (left): x=10..200, y=10..170
    #    - Bright green camera panel (top-right): x=212..310, y=10..85
    #    - Bright blue ignored panel (bottom-right): x=212..310, y=95..170
    clip = root / "meeting-recording.mp4"
    filter_expr = (
        "color=c=0x101014:s=320x180:r=24:d=2.0,"
        "drawbox=x=10:y=10:w=190:h=160:color=0xEE2222:t=fill,"
        "drawbox=x=212:y=10:w=98:h=75:color=0x22EE22:t=fill,"
        "drawbox=x=212:y=95:w=98:h=75:color=0x2244EE:t=fill"
    )
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", filter_expr,
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2.0",
            "-map", "0:v", "-map", "1:a",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-shortest", str(clip),
        ],
        check=True,
        timeout=30,
    )

    # 2. composite regions detect --samples 3 --out regions.json
    detected_out = root / "regions.json"
    detect_res = cli.call(
        "composite", "regions", "detect", clip,
        "--samples", "3",
        "--out", detected_out,
        without_workspace=True,
    )
    assert detected_out.is_file(), detect_res
    assert json.loads(detected_out.read_text()) == detect_res, "detect --out JSON must match stdout result"
    assert detect_res["naturalSize"] == {"width": 320, "height": 180}, detect_res
    assert detect_res["sampleCount"] == 3 and detect_res["durationSeconds"] > 0, detect_res
    assert len(detect_res["stretches"]) >= 1, detect_res
    for stretch in detect_res["stretches"]:
        assert {"id", "startSeconds", "endSeconds", "regions"} <= set(stretch.keys()), stretch
        for region in stretch["regions"]:
            assert {"id", "role", "rect", "pixelSize", "confidence", "isPresenter"} <= set(region.keys()), region

    # Refuses existing --out without --force; succeeds with --force; validates --samples range
    cli.call("composite", "regions", "detect", clip, "--samples", "2", "--out", detected_out,
             expected=("E_EXISTS", 1), without_workspace=True)
    cli.call("composite", "regions", "detect", clip, "--samples", "2", "--out", detected_out, "--force",
             without_workspace=True)
    cli.call("composite", "regions", "detect", clip, "--samples", "0", expected=("E_USAGE", 2), without_workspace=True)

    # 3. Deterministic explicit 2-region + 1-ignore regions-manual.json + composite new --recording
    manual_regions_path = root / "regions-manual.json"
    manual_regions = {
        "recordingPath": str(clip),
        "frameWidth": 320,
        "frameHeight": 180,
        "durationSeconds": 2.0,
        "sampleCount": 3,
        "stretches": [
            {
                "id": "stretch-1",
                "startSeconds": 0.0,
                "endSeconds": 2.0,
                "activeSpeakerRegionID": "cam-main",
                "regions": [
                    {
                        "id": "scr-main",
                        "role": "screen",
                        "rect": {"x": 0.05, "y": 0.10, "width": 0.55, "height": 0.80},
                        "pixelSize": {"width": 176, "height": 144},
                        "confidence": 0.95,
                        "label": "Shared Screen",
                    },
                    {
                        "id": "cam-main",
                        "role": "camera",
                        "rect": {"x": 0.68, "y": 0.08, "width": 0.28, "height": 0.38},
                        "pixelSize": {"width": 90, "height": 68},
                        "confidence": 0.92,
                        "label": "Camera · Priya",
                        "isPresenter": True,
                    },
                    {
                        "id": "ign-participant",
                        "role": "ignore",
                        "rect": {"x": 0.68, "y": 0.55, "width": 0.28, "height": 0.38},
                        "pixelSize": {"width": 90, "height": 68},
                        "confidence": 0.90,
                        "label": "Other Participant",
                    },
                ],
            }
        ],
    }
    manual_regions_path.write_text(json.dumps(manual_regions, indent=2))

    # Reject combining --recording with --session
    proj_path = root / "single-rec.composite.json"
    cli.call(
        "composite", "new", proj_path,
        "--recording", clip,
        "--session", root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    created = cli.call(
        "composite", "new", proj_path,
        "--recording", clip,
        "--regions-file", manual_regions_path,
        "--preset", "presenter",
        "--hide-others", "cover",
        "--width", "320",
        "--height", "180",
        "--fps", "24",
        "--name", "Single Rec Demo",
        without_workspace=True,
    )
    assert Path(created["path"]).is_file(), created
    assert created["project"]["name"] == "Single Rec Demo", created
    assert created["project"]["hideIgnoredRegions"] is True, created
    assert created["privacySuggestionActive"] is False, created
    assert isinstance(created["resolutionWarnings"], list), created
    assert len(created["regions"]) == 3, created["regions"]

    # 4. composite regions list
    listed = cli.call("composite", "regions", "list", proj_path, without_workspace=True)
    by_id = {item["id"]: item for item in listed["regions"]}
    assert set(by_id.keys()) == {"screen-1", "camera-1", "ignore-1"}, by_id
    assert by_id["screen-1"]["role"] == "screen" and by_id["screen-1"]["pixelSize"] == {"width": 176, "height": 144}, by_id
    assert by_id["camera-1"]["role"] == "camera" and by_id["camera-1"]["isPresenter"] is True, by_id
    assert by_id["ignore-1"]["role"] == "ignore" and by_id["ignore-1"]["style"] == "cover", by_id
    assert listed["hideIgnoredRegions"] is True and listed["privacySuggestionActive"] is False, listed
    assert isinstance(listed["resolutionWarnings"], list), listed

    # 5. composite plan: single non-duplicate audio voice & resolutionWarnings
    plan_res = cli.call("composite", "plan", proj_path, without_workspace=True)
    assert len(plan_res["audioVoices"]) == 1, plan_res["audioVoices"]
    assert "resolutionWarnings" in plan_res and isinstance(plan_res["resolutionWarnings"], list), plan_res
    assert "privacySuggestionActive" in plan_res and plan_res["privacySuggestionActive"] is False, plan_res
    assert len(plan_res["scenes"]) >= 2 and plan_res["scenes"][0]["layoutID"] == "title-card", plan_res["scenes"]
    presenter_scene = plan_res["scenes"][1]
    assert presenter_scene["layoutID"] == "presenter", presenter_scene

    # 6. composite frame at --time 3.5 (after opening 3s title card): verify green camera & red screen slot centers
    presenter_png = root / "presenter-frame.png"
    cli.call("composite", "frame", presenter_png, proj_path, "--time", "3.5", without_workspace=True)
    pres_img = read_png_pixels(presenter_png)
    slots_by_role = {slot["role"]: slot["frameTopLeft"] for slot in presenter_scene["slots"]}
    cam_rect = slots_by_role["camera"]
    focus_rect = slots_by_role["focus"]
    cam_rgb = sample_rgb(pres_img, cam_rect["x"] + cam_rect["width"] * 0.5, cam_rect["y"] + cam_rect["height"] * 0.5)
    focus_rgb = sample_rgb(pres_img, focus_rect["x"] + focus_rect["width"] * 0.7, focus_rect["y"] + focus_rect["height"] * 0.55)
    assert cam_rgb[1] > cam_rgb[0] + 70 and cam_rgb[1] > cam_rgb[2] + 70, f"expected green camera slot, got {cam_rgb}"
    assert focus_rgb[0] > focus_rgb[1] + 70 and focus_rgb[0] > focus_rgb[2] + 70, f"expected red screen slot, got {focus_rgb}"

    # 7. composite regions set: invalid rect E_USAGE, geometry update, role conversion to/from ignore, --hide-others blur, --emit-workflow
    cli.call(
        "composite", "regions", "set", proj_path, "screen-1",
        "--x", "0.8", "--width", "0.5",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "composite", "regions", "set", proj_path, "screen-1",
        "--presenter", "true",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    wf_path = root / "regions-workflow.json"
    edited = cli.call(
        "composite", "regions", "set", proj_path, "camera-1",
        "--x", "0.69", "--y", "0.09", "--width", "0.26", "--height", "0.36",
        "--label", "Presenter Cam",
        "--hide-others", "blur",
        "--emit-workflow", wf_path,
        without_workspace=True,
    )
    assert edited["workflowPath"] == str(wf_path) and wf_path.is_file(), edited
    assert edited["ignoreStyle"] == "blur" and edited["hideIgnoredRegions"] is True, edited
    wf_valid = cli.call("automation", "validate", wf_path, without_workspace=True)
    assert wf_valid["version"] == 12 and len(wf_valid["compositeSteps"]) == 1, wf_valid

    # Role conversion: ignore -> camera (with presenter promotion) -> back to ignore
    promoted = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--role", "camera", "--presenter", "true",
        without_workspace=True,
    )
    prom_by_id = {item["id"]: item for item in promoted["regions"]}
    assert prom_by_id["ignore-1"]["role"] == "camera" and prom_by_id["ignore-1"]["isPresenter"] is True, prom_by_id
    assert prom_by_id["camera-1"]["isPresenter"] is False, prom_by_id

    reignored = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--role", "ignore",
        without_workspace=True,
    )
    reig_by_id = {item["id"]: item for item in reignored["regions"]}
    assert reig_by_id["ignore-1"]["role"] == "ignore", reig_by_id
    plan_after_conv = cli.call("composite", "plan", proj_path, without_workspace=True)
    assert len(plan_after_conv["audioVoices"]) == 1, plan_after_conv["audioVoices"]

    # 8. Full-frame screen covering the blue ignored panel: verify --hide-others cover hides blue, while off exposes it
    cli.call(
        "composite", "regions", "set", proj_path, "screen-1",
        "--x", "0", "--y", "0", "--width", "1", "--height", "1",
        "--preset", "screen-only",
        "--hide-others", "cover",
        without_workspace=True,
    )
    covered_png = root / "covered-frame.png"
    cli.call("composite", "frame", covered_png, proj_path, "--time", "3.5", without_workspace=True)
    cov_img = read_png_pixels(covered_png)
    # Center of blue ignored panel (x=212..310 -> 261, y=95..170 -> 132)
    cov_rgb = sample_rgb(cov_img, 261, 132)
    assert cov_rgb[2] < 90, f"expected blue ignored panel to be covered, got {cov_rgb}"

    off_res = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--hide-others", "off",
        without_workspace=True,
    )
    assert off_res["hideIgnoredRegions"] is False and off_res["privacySuggestionActive"] is True, off_res
    uncovered_png = root / "uncovered-frame.png"
    cli.call("composite", "frame", uncovered_png, proj_path, "--time", "3.5", without_workspace=True)
    uncov_img = read_png_pixels(uncovered_png)
    uncov_rgb = sample_rgb(uncov_img, 261, 132)
    assert uncov_rgb[2] > uncov_rgb[0] + 70 and uncov_rgb[2] > uncov_rgb[1] + 50, (
        f"expected exposed blue ignored panel when hide-others off, got {uncov_rgb}"
    )

    # 9. R16: Reject combining --regions-file with --samples (E_USAGE) and reject directory target with --force
    cli.call(
        "composite", "new", root / "conflict.composite.json",
        "--recording", clip,
        "--regions-file", manual_regions_path,
        "--samples", "4",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    dir_target = root / "dir-as-project"
    dir_target.mkdir()
    cli.call(
        "composite", "new", dir_target,
        "--recording", clip,
        "--regions-file", manual_regions_path,
        "--force",
        expected=("E_IO", 1),
        without_workspace=True,
    )

    # 10. R12 & R13: --preset tidy --hide-others off --emit-workflow preserves hide-others off, and --remove deletes ignore region
    tidy_wf_path = root / "tidy-off-workflow.json"
    tidy_off = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--preset", "tidy",
        "--hide-others", "off",
        "--emit-workflow", tidy_wf_path,
        without_workspace=True,
    )
    assert tidy_off["hideIgnoredRegions"] is False, tidy_off
    wf_json = json.loads(tidy_wf_path.read_text())
    cleanup_steps = [s for s in wf_json["composite"] if s["change"]["kind"] == "cleanupPreset"]
    assert len(cleanup_steps) == 1 and cleanup_steps[0]["change"].get("hideIgnoredRegionsOverride") is False, cleanup_steps

    # Incompatible --remove + --label returns E_USAGE
    cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--remove", "--label", "Nope",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    removed_res = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--remove",
        without_workspace=True,
    )
    assert removed_res["removed"] is True, removed_res
    assert all(item["id"] != "ignore-1" for item in removed_res["regions"]), removed_res["regions"]

    # 11. R7: Smoke-test Scripts/composite_regions.py escaping & Pillow right-edge clamp with apostrophe caption
    import importlib.util
    helper_spec = importlib.util.spec_from_file_location(
        "composite_regions_script",
        Path(__file__).resolve().parent / "composite_regions.py",
    )
    assert helper_spec and helper_spec.loader
    helper_mod = importlib.util.module_from_spec(helper_spec)
    helper_spec.loader.exec_module(helper_mod)
    apostrophe_stretch = {
        "id": "stretch-1",
        "startSeconds": 0.0,
        "endSeconds": 2.0,
        "regions": [
            {
                "id": "cam-1",
                "role": "camera",
                "rect": {"x": 0.96, "y": 0.05, "width": 0.04, "height": 0.30},
                "pixelSize": {"width": 13, "height": 54},
                "confidence": 0.92,
                "label": "Camera · O'Brien\nHost",
                "isPresenter": True,
            },
        ],
    }
    smoke_png_dt = root / "regions-drawtext-smoke.png"
    helper_mod.render_annotated_stretch(
        ffmpeg_bin=shutil.which("ffmpeg"),
        recording=clip,
        midpoint_seconds=0.5,
        frame_width=320,
        frame_height=180,
        stretch=apostrophe_stretch,
        out_png=smoke_png_dt,
        use_drawtext=helper_mod.ffmpeg_has_drawtext(shutil.which("ffmpeg")),
    )
    assert smoke_png_dt.is_file() and smoke_png_dt.stat().st_size > 0
    smoke_png_pil = root / "regions-pillow-smoke.png"
    helper_mod.render_annotated_stretch(
        ffmpeg_bin=shutil.which("ffmpeg"),
        recording=clip,
        midpoint_seconds=0.5,
        frame_width=320,
        frame_height=180,
        stretch=apostrophe_stretch,
        out_png=smoke_png_pil,
        use_drawtext=False,
    )
    assert smoke_png_pil.is_file() and smoke_png_pil.stat().st_size > 0
    assert "\n" not in helper_mod.region_caption(apostrophe_stretch["regions"][0])
    assert r"\[" not in helper_mod.escape_drawtext("Camera · O'Brien [Presenter]")

    # 12. Verify Palette destination `.compositeRegions` jumps cleanly to Compose > Composite with inspector open
    pal_hits = cli.call("palette", "search", "composite regions", "--limit", "1", without_workspace=True)
    assert pal_hits and pal_hits[0]["id"] == "control:compositeRegions" and pal_hits[0]["enabled"], pal_hits
    pal_state = cli.call(
        "ui", "action", "palette",
        "--value", '{"query":"composite regions","run":0}',
        without_workspace=True,
    )["state"]
    assert pal_state["page"] == "unify" and pal_state["recordSection"] == "composite", pal_state
    assert pal_state["paletteDestination"] == "control:compositeRegions" and pal_state["inspector"], pal_state


def cull(cli, root):
    import zlib

    def write_png(path, width, height, rgb_fn):
        rows = bytearray()
        for y in range(height):
            rows.append(0)
            for x in range(width):
                r, g, b = rgb_fn(x, y)
                rows.extend((r, g, b))

        def chunk(tag, payload):
            crc = zlib.crc32(tag + payload) & 0xFFFFFFFF
            return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)

        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        idat = zlib.compress(bytes(rows), level=6)
        data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")
        path.write_bytes(data)

    folder = root / "cull-shoot"
    folder.mkdir()
    w = h = 256

    # Scene A: crisp high-contrast architectural checker + lines
    scene_a = [[(0, 0, 0)] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            if y < 80:
                r, g, b = 70 + y, 110 + y, 185 + y // 2
                if (x % 32 == 0) or (y % 16 == 0):
                    r, g, b = 230, 235, 245
            else:
                tile = ((x // 8) + (y // 8)) % 2
                v = 205 if tile == 0 else 45
                r, g, b = v, max(0, v - 15), max(0, v - 30)
                if x % 24 == 0:
                    r, g, b = 240, 238, 230
            scene_a[y][x] = (min(255, r), min(255, g), min(255, b))

    # Fast separable box blur (3 passes of radius 6 -> smooth Gaussian-like blur)
    def box_blur(grid, radius=6, passes=3):
        cur = grid
        span = 2 * radius + 1
        for _ in range(passes):
            horiz = [[(0, 0, 0)] * w for _ in range(h)]
            for y in range(h):
                row = cur[y]
                sr = sg = sb = 0
                for dx in range(-radius, radius + 1):
                    p = row[min(w - 1, max(0, dx))]
                    sr += p[0]
                    sg += p[1]
                    sb += p[2]
                for x in range(w):
                    horiz[y][x] = (sr // span, sg // span, sb // span)
                    out_p = row[max(0, x - radius)]
                    in_p = row[min(w - 1, x + radius + 1)]
                    sr += in_p[0] - out_p[0]
                    sg += in_p[1] - out_p[1]
                    sb += in_p[2] - out_p[2]
            vert = [[(0, 0, 0)] * w for _ in range(h)]
            for x in range(w):
                sr = sg = sb = 0
                for dy in range(-radius, radius + 1):
                    p = horiz[min(h - 1, max(0, dy))][x]
                    sr += p[0]
                    sg += p[1]
                    sb += p[2]
                for y in range(h):
                    vert[y][x] = (sr // span, sg // span, sb // span)
                    out_p = horiz[max(0, y - radius)][x]
                    in_p = horiz[min(h - 1, y + radius + 1)][x]
                    sr += in_p[0] - out_p[0]
                    sg += in_p[1] - out_p[1]
                    sb += in_p[2] - out_p[2]
            cur = vert
        return cur

    blur_a = box_blur(scene_a, radius=6, passes=3)

    sharp_1 = folder / "01_scene_a_sharp.png"
    sharp_2 = folder / "02_scene_a_dup.png"
    blurred = folder / "03_scene_a_blur.png"
    distinct = folder / "04_scene_b_other.png"

    write_png(sharp_1, w, h, lambda x, y: scene_a[y][x])
    write_png(
        sharp_2,
        w,
        h,
        lambda x, y: (
            max(0, scene_a[y][x][0] - 8),
            max(0, scene_a[y][x][1] - 8),
            max(0, scene_a[y][x][2] - 8),
        ),
    )
    write_png(blurred, w, h, lambda x, y: blur_a[y][x])
    write_png(
        distinct,
        w,
        h,
        lambda x, y: (
            210 if ((x - 128) ** 2 + (y - 128) ** 2) < 75 ** 2 else 35,
            50 + (y * 120) // h,
            190 if (x // 16) % 2 == 0 else 60,
        ),
    )

    cli.call("workspace", "init")
    cli.call("media", "open", folder)
    before_analyze = digest(cli.workspace)

    analyzed = cli.call("media", "cull", "analyze")
    assert analyzed["analyzedCount"] == 4 and analyzed["failedCount"] == 0, analyzed
    assert isinstance(analyzed["aestheticsAvailable"], bool), analyzed
    assert digest(cli.workspace) == before_analyze
    assert cli.call("analysis", "status", "--feature", "media.cull", without_workspace=True)["stats"]["entries"] == 4

    by_file = {item["file"]: item for item in analyzed["items"]}
    assert "blurry" in by_file[str(blurred)]["issues"], by_file[str(blurred)]
    assert "blurry" not in by_file[str(sharp_1)]["issues"], by_file[str(sharp_1)]

    grouped = cli.call("media", "cull", "groups", "--sensitivity", "normal")
    assert grouped["sensitivity"] == "normal"
    assert grouped["groupCount"] >= 1, grouped
    assert digest(cli.workspace) == before_analyze
    # The two sharp near-duplicates of scene A should group together, separate from distinct scene B.
    pair_groups = [g for g in grouped["groups"] if str(sharp_1) in {m["file"] for m in g["members"]}]
    assert len(pair_groups) == 1, grouped
    member_files = {m["file"] for m in pair_groups[0]["members"]}
    assert str(sharp_2) in member_files and str(distinct) not in member_files, grouped

    listed = cli.call("media", "cull", "list", "--filter", "issues", "--sort", "quality")
    assert str(blurred) in {item["file"] for item in listed["items"]}, listed

    # media list --sort score|burst (Plan 67, UX-282) and backwards-compatible interest alias
    score_sorted = cli.call("media", "list", "--sort", "score")
    assert score_sorted["count"] == 4, score_sorted
    burst_sorted = cli.call("media", "list", "--sort", "burst")
    assert burst_sorted["count"] == 4, burst_sorted
    interest_sorted = cli.call("media", "list", "--sort", "interest")
    assert interest_sorted["count"] == 4, interest_sorted

    # Dry-run auto-pick writes nothing to the workspace and matches CullActions.autoPickPreview counts
    dry_pick = cli.call("media", "cull", "auto-pick", "--dry-run")
    assert dry_pick["dryRun"] is True and dry_pick["changedCount"] >= 2, dry_pick
    assert dry_pick["pickCount"] + dry_pick["rejectCount"] == dry_pick["changedCount"], dry_pick
    assert dry_pick["pickCount"] >= 1 and dry_pick["rejectCount"] >= 1, dry_pick
    assert digest(cli.workspace) == before_analyze

    # Real auto-pick applies marks as one undoable media history entry
    picked = cli.call("media", "cull", "auto-pick")
    assert picked["dryRun"] is False and picked["changedCount"] == dry_pick["changedCount"], picked
    picks = cli.call("media", "list", "--mark", "pick")
    rejects = cli.call("media", "list", "--mark", "reject")
    assert picks["count"] >= 1 and rejects["count"] >= 1, (picks, rejects)

    undone = cli.call("history", "undo", "--scope", "media")
    assert len(undone["edits"]) == 1 and undone["edits"][0]["command"] == "media cull auto-pick", undone
    assert cli.call("media", "list", "--mark", "pick")["count"] == 0
    assert cli.call("media", "list", "--mark", "reject")["count"] == 0

    redone = cli.call("history", "redo")
    assert redone["edits"][0]["command"] == "media cull auto-pick", redone
    assert cli.call("media", "list", "--mark", "pick")["count"] >= 1

    # Reject-flagged dry-run and real apply (undoable via history undo --scope media)
    before_reject = digest(cli.workspace)
    dry_reject = cli.call("media", "cull", "reject-flagged", "--blurry", "--overwrite", "--dry-run")
    assert dry_reject["dryRun"] is True, dry_reject
    assert digest(cli.workspace) == before_reject

    # Reset marks first so blurred is unmarked and clearly rejected by reject-flagged
    cli.call("media", "mark", "unmarked", "--scope", "all")
    applied_reject = cli.call("media", "cull", "reject-flagged", "--blurry")
    assert applied_reject["changedCount"] >= 1, applied_reject
    assert str(blurred) in {c["file"] for c in applied_reject["changes"]}, applied_reject
    assert cli.call("media", "info", blurred)["mark"] == "reject"

    undone_reject = cli.call("history", "undo", "--scope", "media")
    assert undone_reject["edits"][0]["command"] == "media cull reject-flagged", undone_reject
    assert cli.call("media", "info", blurred)["mark"] == "unmarked"

    # Headless UI action keyboard marking: P -> X -> undo restores Pick, and P is gated off Picture
    cli.call("media", "select", sharp_1)
    key = lambda **value: {"action": "key", "value": value}
    mark_seq = [
        key(key="p"),
        key(key="x"),
        {"action": "history", "value": {"direction": "undo"}},
    ]
    ui_marked = cli.call("ui", "action", "sequence", "--value", json.dumps(mark_seq))["state"]
    assert ui_marked["mark"] == "pick", ui_marked
    assert [e["label"] for e in ui_marked["history"]] == ["Mark Pick", "Mark Reject"], ui_marked["history"]
    assert [e["isApplied"] for e in ui_marked["history"]] == [True, False], ui_marked["history"]

    picture_mark_seq = [
        key(key="3", command=True),
        key(key="p"),
    ]
    ui_picture = cli.call("ui", "action", "sequence", "--value", json.dumps(picture_mark_seq))["state"]
    assert ui_picture["page"] == "picture", ui_picture
    assert ui_picture["mark"] == "unmarked" and ui_picture["history"] == [], ui_picture
    assert ui_picture.get("shortcutAction") is None, ui_picture

    # Headless Cull mode: G/F/I/⌥Space are gated outside Cull mode; ⌥C and cull-mode enable Cull mode without writing workspace
    before_ui = digest(cli.workspace)
    browse_g = cli.call("ui", "action", "key", "--value", json.dumps({"key": "g"}))["state"]
    assert browse_g["cull"]["active"] is False and browse_g["cull"]["stacks"] is True, browse_g
    assert browse_g.get("shortcutAction") is None, browse_g
    palette_stacks = cli.call("palette", "search", "Group Burst Stacks")
    stacks_entry = next(e for e in palette_stacks if e["title"] == "Group Burst Stacks")
    assert stacks_entry["enabled"] is False and stacks_entry["disabledReason"] == "Only in Cull mode", stacks_entry

    cull_on = cli.call("ui", "action", "cull-mode", "--value", "on")["state"]
    assert cull_on["cull"]["enabled"] is True and cull_on["cull"]["active"] is True, cull_on
    assert cull_on["cull"]["groupCount"] == grouped["groupCount"], cull_on
    assert digest(cli.workspace) == before_ui

    # Cull mode sequence: ⌥C -> P (marks sharp_1 Pick & advances past collapsed burst stack) -> X -> undo
    cull_p_seq = [
        key(key="c", option=True),
        key(key="p"),
    ]
    after_p = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_p_seq))["state"]
    assert after_p["cull"]["active"] is True and after_p["cull"]["autoAdvance"] is True, after_p
    assert after_p["marks"].get(str(sharp_1)) == "pick", after_p
    second_item = after_p["current"]
    assert second_item is not None and second_item not in member_files, (second_item, member_files)

    cull_pxu_seq = [
        key(key="c", option=True),
        key(key="p"),
        key(key="x"),
        {"action": "history", "value": {"direction": "undo"}},
    ]
    after_undo = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_pxu_seq))["state"]
    assert after_undo["marks"] == {str(sharp_1): "pick"}, after_undo
    assert [e["label"] for e in after_undo["history"]] == ["Mark Pick", "Mark Reject"], after_undo["history"]
    assert [e["isApplied"] for e in after_undo["history"]] == [True, False], after_undo["history"]
    assert digest(cli.workspace) == before_ui

    # G toggles stacks only in Cull mode (turning stacks off steps to sharp_2 next); F and I toggle loupe and overlay
    cull_toggles_seq = [
        key(key="c", option=True),
        key(key="g"),
        key(key="f"),
        key(key="i"),
        key(key="p"),
    ]
    toggled = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_toggles_seq))["state"]
    assert toggled["cull"]["stacks"] is False, toggled
    assert toggled["cull"]["faceLoupe"] is False, toggled
    assert toggled["cull"]["overlay"] is False, toggled
    assert toggled["current"] == str(sharp_2), toggled
    assert toggled["marks"] == {str(sharp_1): "pick"}, toggled

    # ⌥Space is declined on the burst best, works after ⌥→/⌥← steps to another member in the group
    best_file = pair_groups[0]["best"]
    cli.call("media", "select", best_file)
    before_compare = digest(cli.workspace)
    compare_on_best = cli.call(
        "ui", "action", "sequence",
        "--value", json.dumps([key(key="c", option=True), key(key="space", option=True)]),
    )["state"]
    assert compare_on_best["cull"]["compareBest"] is False, compare_on_best
    assert compare_on_best.get("shortcutAction") is None, compare_on_best

    # With stacks on, the expanded stack puts best_file first, so ⌥→ steps to the next member and ⌥← returns to best.
    compare_on_other = cli.call(
        "ui", "action", "sequence",
        "--value", json.dumps([
            key(key="c", option=True),
            key(key="right", option=True),
            key(key="space", option=True),
        ]),
    )["state"]
    assert compare_on_other["current"] != best_file and compare_on_other["current"] in member_files, compare_on_other
    assert compare_on_other["cull"]["compareBest"] is True, compare_on_other
    back_to_best = cli.call(
        "ui", "action", "sequence",
        "--value", json.dumps([
            key(key="c", option=True),
            key(key="right", option=True),
            key(key="left", option=True),
        ]),
    )["state"]
    assert back_to_best["current"] == best_file, back_to_best
    assert digest(cli.workspace) == before_compare

    # Guided tutorial: Cull a Shoot
    cull_guide = cli.call("tutorial", "show", "cull", without_workspace=True)
    assert cull_guide["title"] == "Cull a Shoot" and cull_guide["stepCount"] == 4, cull_guide
    expected_actions = ["tab:media", "cull:enter", "mark:pick", "cull:select-picks"]
    assert [step["action"] for step in cull_guide["steps"]] == expected_actions, cull_guide
    cull_events = root / "cull-tutorial-events.json"
    cull_events.write_text(json.dumps(expected_actions))
    verified = cli.call("tutorial", "verify", "cull", cull_events, without_workspace=True)
    assert verified == {
        "guide": "cull", "complete": True, "completedSteps": 4, "skippedSteps": 0, "totalSteps": 4, "ignoredEvents": 0
    }, verified
    cull_events.write_text(json.dumps(["cull:enter", "tab:media", "cull:select-picks", "cull:enter"]))
    partial = cli.call("tutorial", "verify", "cull", cull_events, without_workspace=True)
    assert not partial["complete"] and partial["completedSteps"] == 2 and partial["ignoredEvents"] == 2, partial
    assert partial["nextStep"]["action"] == "mark:pick", partial


def models_store(cli, root):
    models_dir = root / "models"
    env = {"LUTTY_MODELS_DIR": str(models_dir), "LUTTY_BUNDLED_MODELS_DIR": "none"}

    inventory = cli.call("capabilities", without_workspace=True, env_overrides=env)
    commands = {entry["command"]: entry for entry in inventory["commands"]}
    assert {"models list", "models fetch", "models remove", "models verify"} <= commands.keys()

    listed = cli.call("models", "list", without_workspace=True, env_overrides=env)
    assert listed["modelsDirectory"] == str(models_dir), listed
    assert listed["totalInstalledBytes"] == 0, listed
    assert listed["totalPartialBytes"] == 0, listed
    assert listed["totalStagingBytes"] == 0, listed
    by_id = {entry["id"]: entry for entry in listed["models"]}
    assert {"rnnoise", "apple-vision", "apple-sound", "sam2.1-small", "depth-anything-v2-small"} <= by_id.keys()

    # Filtered list checks.
    installed_only = cli.call("models", "list", "--status", "installed", without_workspace=True, env_overrides=env)
    assert installed_only["models"] == [], installed_only

    depth_only = cli.call("models", "list", "--feature", "depth-effects", without_workspace=True, env_overrides=env)
    assert [entry["id"] for entry in depth_only["models"]] == ["depth-anything-v2-small"], depth_only

    sam = by_id["sam2.1-small"]
    assert sam["delivery"] == "download" and sam["status"] == "notInstalled" and sam["available"] is False, sam
    assert sam["downloadBytes"] == 93_893_011 and sam["installedBytes"] == 0, sam
    assert sam["features"] == ["smart-masks"] and sam["license"]["spdx"] == "Apache-2.0", sam

    depth = by_id["depth-anything-v2-small"]
    assert depth["delivery"] == "download" and depth["status"] == "notInstalled" and depth["available"] is False, depth
    assert depth["downloadBytes"] == 49_819_122 and depth["installedBytes"] == 0, depth
    assert depth["features"] == ["depth-effects"] and depth["license"]["spdx"] == "Apache-2.0", depth

    # Removing a download model that is not installed returns it in skipped.
    removed_missing = cli.call("models", "remove", "depth-anything-v2-small", without_workspace=True, env_overrides=env)
    assert removed_missing["removed"] == [], removed_missing
    assert removed_missing["skipped"] == [{"id": "depth-anything-v2-small", "reason": "notInstalled"}], removed_missing
    assert removed_missing["freedBytes"] == 0, removed_missing

    # Offline fetch is rejected before network access and reports per-model failures in the envelope.
    offline_env = {**env, "LUTTY_OFFLINE": "1"}
    cli.call("models", "fetch", "sam2.1-small", without_workspace=True, env_overrides=offline_env,
             expected=("E_MODEL_OFFLINE", 1))
    cli.call("models", "fetch", "--all", without_workspace=True, env_overrides=offline_env,
             expected=("E_MODEL_OFFLINE", 1))
    fetch_all_proc = subprocess.run(
        [cli.binary, "--json", "models", "fetch", "--all"],
        capture_output=True, text=True, timeout=30,
        env={**os.environ, **offline_env},
    )
    assert fetch_all_proc.returncode == 1, fetch_all_proc.stdout
    fetch_all_env = json.loads(fetch_all_proc.stdout)
    assert fetch_all_env["ok"] is False and fetch_all_env["error"]["code"] == "E_MODEL_OFFLINE", fetch_all_env
    assert {f["id"] for f in fetch_all_env["result"]["failures"]} >= {"sam2.1-small", "depth-anything-v2-small"}, fetch_all_env

    # Unknown IDs and usage validation.
    cli.call("models", "fetch", "nonexistent", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_FOUND", 1))
    cli.call("models", "fetch", without_workspace=True, env_overrides=env, expected=("E_USAGE", 2))
    cli.call("models", "remove", "nonexistent", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_FOUND", 1))
    cli.call("models", "remove", without_workspace=True, env_overrides=env, expected=("E_USAGE", 2))

    # Bundled and system models cannot be removed.
    cli.call("models", "remove", "rnnoise", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_REMOVABLE", 1))
    cli.call("models", "remove", "apple-vision", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_REMOVABLE", 1))

    # Verify checks bundled RNNoise cleanly, reports all models on partial failure, and rejects missing/unknown downloads.
    verified = cli.call("models", "verify", without_workspace=True, env_overrides=env)
    assert verified["valid"] is True and any(item["id"] == "rnnoise" for item in verified["checked"]), verified
    cli.call("models", "verify", "sam2.1-small", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_MISSING", 1))
    mixed_verify_proc = subprocess.run(
        [cli.binary, "--json", "models", "verify", "rnnoise", "sam2.1-small"],
        capture_output=True, text=True, timeout=30,
        env={**os.environ, **env},
    )
    assert mixed_verify_proc.returncode == 1, mixed_verify_proc.stdout
    mixed_verify_env = json.loads(mixed_verify_proc.stdout)
    assert mixed_verify_env["ok"] is False and mixed_verify_env["error"]["code"] == "E_MODEL_MISSING", mixed_verify_env
    assert mixed_verify_env["result"]["valid"] is False, mixed_verify_env
    checked_by_id = {c["id"]: c for c in mixed_verify_env["result"]["checked"]}
    assert checked_by_id["rnnoise"]["valid"] is True, checked_by_id
    assert checked_by_id["sam2.1-small"]["valid"] is False, checked_by_id
    cli.call("models", "verify", "nonexistent", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_FOUND", 1))

    # Bundled Core ML model policy (<= 100 MB) via LUTTY_BUNDLED_MODELS_DIR:
    # stage a synthetic depth-anything-v2-small bundle matching the pinned manifest digests.
    bundled_dir = root / "bundled-models"
    depth_version = "2.0-apple-cfef6f6"
    depth_install = bundled_dir / "depth-anything-v2-small" / depth_version
    depth_compiled = depth_install / "compiled" / "DepthAnythingV2SmallF16.mlmodelc"
    depth_compiled.mkdir(parents=True)
    payload_file = depth_compiled / "coremldata.bin"
    payload_bytes = b"synthetic-compiled-depth-model"
    payload_file.write_bytes(payload_bytes)
    notice_file = depth_install / "NOTICE.txt"
    notice_file.write_text("Depth (Depth Anything V2 Small)\nLicense: Apache-2.0\n", encoding="utf-8")

    rel_path = "DepthAnythingV2SmallF16.mlmodelc/coremldata.bin"
    file_sha = hashlib.sha256(payload_bytes).hexdigest()
    tree_hasher = hashlib.sha256()
    tree_hasher.update(rel_path.encode("utf-8"))
    tree_hasher.update(b"\x00")
    tree_hasher.update(file_sha.encode("utf-8"))
    tree_hasher.update(b"\n")
    tree_digest = tree_hasher.hexdigest()

    receipt = {
        "schemaVersion": 1,
        "modelID": "depth-anything-v2-small",
        "version": depth_version,
        "fileDigests": {
            "DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/model.mlmodel":
                "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042",
            "DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/weights/weight.bin":
                "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed",
            "DepthAnythingV2SmallF16.mlpackage/Manifest.json":
                "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7",
        },
        "treeDigest": tree_digest,
        "macOSVersion": "15.0.0",
        "architecture": "arm64",
        "installedAt": "2026-12-05T00:00:00.000Z",
        "installedBytes": len(payload_bytes) + notice_file.stat().st_size,
        "licenseSPDX": "Apache-2.0",
    }
    (depth_install / "receipt.json").write_text(json.dumps(receipt, indent=2, sort_keys=True), encoding="utf-8")
    (bundled_dir / "depth-anything-v2-small" / "active.json").write_text(
        json.dumps({"version": depth_version, "directory": depth_version}), encoding="utf-8"
    )

    bundled_env = {
        "LUTTY_MODELS_DIR": str(models_dir),
        "LUTTY_BUNDLED_MODELS_DIR": str(bundled_dir),
        "LUTTY_OFFLINE": "1",
    }

    bundled_listed = cli.call("models", "list", without_workspace=True, env_overrides=bundled_env)
    assert bundled_listed["totalInstalledBytes"] == 0, bundled_listed
    assert bundled_listed["totalBundledBytes"] > 0, bundled_listed
    bundled_by_id = {entry["id"]: entry for entry in bundled_listed["models"]}
    b_depth = bundled_by_id["depth-anything-v2-small"]
    assert b_depth["delivery"] == "bundled" and b_depth["status"] == "bundled" and b_depth["available"] is True, b_depth
    assert b_depth["installedVersion"] == depth_version and b_depth["bundledBytes"] > 0, b_depth
    assert b_depth["installedBytes"] == 0, b_depth

    only_bundled = cli.call("models", "list", "--status", "bundled", without_workspace=True, env_overrides=bundled_env)
    assert {e["id"] for e in only_bundled["models"]} == {"rnnoise", "depth-anything-v2-small"}, only_bundled
    only_installed = cli.call("models", "list", "--status", "installed", without_workspace=True, env_overrides=bundled_env)
    assert only_installed["models"] == [], only_installed
    only_available = cli.call("models", "list", "--status", "available", without_workspace=True, env_overrides=bundled_env)
    assert "depth-anything-v2-small" in {e["id"] for e in only_available["models"]}, only_available

    # Fetching a bundled model offline skips it cleanly as "bundled".
    fetched_bundled = cli.call("models", "fetch", "depth-anything-v2-small",
                               without_workspace=True, env_overrides=bundled_env)
    assert fetched_bundled["fetched"] == [], fetched_bundled
    assert fetched_bundled["skipped"] == [{"id": "depth-anything-v2-small", "reason": "bundled"}], fetched_bundled
    assert fetched_bundled["failures"] == [], fetched_bundled

    # Removing a bundled Core ML model is refused with E_MODEL_NOT_REMOVABLE.
    cli.call("models", "remove", "depth-anything-v2-small", without_workspace=True, env_overrides=bundled_env,
             expected=("E_MODEL_NOT_REMOVABLE", 1))

    # Verify with no args verifies both rnnoise and the bundled Core ML model.
    verified_all = cli.call("models", "verify", without_workspace=True, env_overrides=bundled_env)
    assert verified_all["valid"] is True, verified_all
    assert {"rnnoise", "depth-anything-v2-small"} <= {item["id"] for item in verified_all["checked"]}, verified_all

    verified_depth = cli.call("models", "verify", "depth-anything-v2-small",
                              without_workspace=True, env_overrides=bundled_env)
    assert verified_depth["valid"] is True, verified_depth

    # Tampering with a bundled compiled file causes models verify to fail with E_MODEL_CHECKSUM.
    payload_file.write_bytes(b"tampered-compiled-depth-model!")
    tampered_proc = subprocess.run(
        [cli.binary, "--json", "models", "verify", "depth-anything-v2-small"],
        capture_output=True, text=True, timeout=30,
        env={**os.environ, **bundled_env},
    )
    assert tampered_proc.returncode == 1, tampered_proc.stdout
    tampered_env = json.loads(tampered_proc.stdout)
    assert tampered_env["ok"] is False and tampered_env["error"]["code"] == "E_MODEL_CHECKSUM", tampered_env
    assert tampered_env["result"]["valid"] is False, tampered_env
    assert tampered_env["result"]["checked"][0]["valid"] is False, tampered_env


def write_jpeg_with_exif(path, width=160, height=90, date_original=None, offset_original=None,
                         latitude=None, longitude=None):
    """Write a minimal valid solid-gray JPEG with optional EXIF DateTimeOriginal, OffsetTimeOriginal and GPS."""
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
    ifd0_tags = []
    if date_original is not None or offset_original is not None:
        ifd0_tags.append("exif")
    if latitude is not None and longitude is not None:
        ifd0_tags.append("gps")
    app1 = b""
    if ifd0_tags:
        header = b"MM\x00\x2a" + struct.pack(">I", 8)
        ifd0_size = 2 + 12 * len(ifd0_tags) + 4
        cursor = 8 + ifd0_size
        ifd0_entries = bytearray()
        sub_blocks = bytearray()

        if "exif" in ifd0_tags:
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
            block = struct.pack(">H", len(exif_items)) + bytes(exif_entries) + struct.pack(">I", 0) + bytes(exif_extra)
            sub_blocks += block
            cursor += len(block)

        if "gps" in ifd0_tags:
            gps_offset = cursor
            ifd0_entries += struct.pack(">HHII", 0x8825, 4, 1, gps_offset)

            def dms_rationals(degrees):
                total_micro_sec = round(abs(degrees) * 3600 * 1_000_000)
                deg, rem = divmod(total_micro_sec, 3600 * 1_000_000)
                minutes, micro_sec = divmod(rem, 60 * 1_000_000)
                return struct.pack(">IIIIII", deg, 1, minutes, 1, micro_sec, 1_000_000)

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

        tiff = header + struct.pack(">H", len(ifd0_tags)) + bytes(ifd0_entries) + struct.pack(">I", 0) + bytes(sub_blocks)
        payload = b"Exif\x00\x00" + tiff
        app1 = b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload
    path.write_bytes(b"\xff\xd8" + app1 + body)


def decode_rgba_pixels(path, width, height):
    raw = subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(path), "-f", "rawvideo", "-pix_fmt", "rgba", "-"],
        timeout=30,
    )
    assert len(raw) == width * height * 4, (len(raw), width, height)
    return raw


def text_tokens(cli, root):
    folder = root / "tokens"
    folder.mkdir()
    tokyo = folder / "01-tokyo.jpg"
    plain = folder / "02-plain.jpg"
    harbor = folder / "03-harbor.jpg"
    write_jpeg_with_exif(
        tokyo, width=160, height=90,
        date_original="2026:07:14 01:15:00", offset_original="+09:00",
        latitude=35.6762, longitude=139.6503,
    )
    write_jpeg_with_exif(
        plain, width=160, height=90,
        date_original="2026:08:20 09:30:00", offset_original="+00:00",
    )
    write_jpeg_with_exif(
        harbor, width=160, height=90,
        date_original="2026:09:05 14:45:00", offset_original="+09:00",
        latitude=35.0116, longitude=135.7681,
    )

    cli.call("workspace", "init")
    cli.call("media", "open", folder)

    fixture_path = root / "places-fixture.json"
    fixture_path.write_text(json.dumps({
        "35.676,139.650": {"locality": "Tokyo"},
        "35.012,135.768": {"locality": "Kyoto"},
    }))
    env_overrides = {"LUTTY_PLACES_RESOLVER_FIXTURE": str(fixture_path)}
    places = cli.call("media", "places", "--resolve", env_overrides=env_overrides)
    assert places["savedCount"] == 2, places
    saved_names = {entry["savedName"] for entry in places["places"]}
    assert saved_names == {"Tokyo", "Kyoto"}, places

    # Add token overlay to first still (with saved place and +09:00 capture offset).
    template = "{date} {place} {index}"
    added = cli.call("text", "add", "--content", template)
    overlay_id = added["overlay"]["id"]
    assert added["overlay"]["content"] == template, added

    # `text list` is read-only (does not modify workspace or create analysis cache) and returns raw + resolved.
    before = digest(cli.workspace)
    listed = cli.call("text", "list")
    assert digest(cli.workspace) == before
    assert not (root / "analysis").exists()
    assert len(listed["overlays"]) == 1 and listed["overlays"][0]["content"] == template, listed
    assert listed["resolved"] == [{"id": overlay_id, "text": "2026-07-14 Tokyo 1", "issues": [], "placeholder": False}], listed

    # Render via `view render` and `export run` (custom PNG), verify pixel parity and frozen recipe context.
    viewer_png = root / "viewer-tokens.png"
    cli.call("view", "render", viewer_png, "--width", 160, "--height", 90)
    export_dir = root / "export-tokens"
    exported = cli.call(
        "export", "run", export_dir, "--preset", "custom",
        "--settings", json.dumps({"format": "png"}),
    )
    job = exported["jobs"][0]
    assert job["status"] == "done", job
    recipe_ctx = job["recipe"]["tokenContext"]
    assert recipe_ctx["fileName"] == "01-tokyo", recipe_ctx
    assert recipe_ctx["savedPlaceName"] == "Tokyo", recipe_ctx
    assert recipe_ctx["index"] == 1, recipe_ctx
    assert recipe_ctx["captureUTCOffsetSeconds"] == 9 * 3600, recipe_ctx

    export_png = Path(job["output"])
    assert export_png.is_file(), export_png
    viewer_pixels = decode_rgba_pixels(viewer_png, 160, 90)
    export_pixels = decode_rgba_pixels(export_png, 160, 90)
    max_diff = max(abs(a - b) for a, b in zip(viewer_pixels, export_pixels))
    assert max_diff <= 2, f"viewer and export differ by {max_diff}/255"

    # `look thumbnails` resolves {place} and {index} identically to `view render`.
    thumbs_dir = root / "thumbs-tokens"
    thumbs = cli.call("look", "thumbnails", thumbs_dir, "--long-edge", 160)
    natural_thumb = next(item for item in thumbs["items"] if item["look"] == "natural")
    thumb_pixels = decode_rgba_pixels(Path(natural_thumb["output"]), 160, 90)
    thumb_diff = max(abs(a - b) for a, b in zip(viewer_pixels, thumb_pixels))
    assert thumb_diff <= 2, f"look thumbnails and viewer differ by {thumb_diff}/255"

    # Verify the rendered pixels match a literal "2026-07-14 Tokyo 1" overlay byte-for-byte.
    cli.call("text", "set", overlay_id, json.dumps({"content": "2026-07-14 Tokyo 1"}))
    literal_png = root / "viewer-literal.png"
    cli.call("view", "render", literal_png, "--width", 160, "--height", 90)
    assert digest(viewer_png) == digest(literal_png)
    # Restore token template on tokyo for subsequent batch and retry checks.
    cli.call("text", "set", overlay_id, json.dumps({"content": template}))

    # Second still has no GPS/saved place: {place} and unknown token resolve empty and report issues.
    cli.call("media", "select", plain)
    added2 = cli.call("text", "add", "--content", "{date} {place} {index} {bogus}")
    id2 = added2["overlay"]["id"]
    listed2 = cli.call("text", "list")
    assert listed2["overlays"][0]["content"] == "{date} {place} {index} {bogus}", listed2
    assert len(listed2["resolved"]) == 1, listed2
    res2 = listed2["resolved"][0]
    assert res2["id"] == id2 and res2["text"] == "2026-08-20  2 ", res2
    assert res2["issues"] == [
        {"kind": "empty", "token": "place", "raw": "{place}"},
        {"kind": "unknown", "raw": "{bogus}"},
    ], res2

    # `media filter --search <savedPlace>` updates `{index}` consistently across media list, text list,
    # view render, look thumbnails, and export even when the filename does not contain the place name.
    cli.call("media", "select", harbor)
    added3 = cli.call("text", "add", "--content", "{place} #{index}")
    id3 = added3["overlay"]["id"]
    assert cli.call("text", "list")["resolved"] == [{"id": id3, "text": "Kyoto #3", "issues": [], "placeholder": False}]

    cli.call("media", "filter", "--search", "Kyoto")
    filtered_list = cli.call("media", "list")
    assert [item["name"] for item in filtered_list["items"]] == ["03-harbor.jpg"], filtered_list
    filtered_text = cli.call("text", "list")
    assert filtered_text["resolved"] == [{"id": id3, "text": "Kyoto #1", "issues": [], "placeholder": False}], filtered_text

    filtered_view = root / "viewer-kyoto-filtered.png"
    cli.call("view", "render", filtered_view, "--width", 160, "--height", 90)
    filtered_export_dir = root / "export-kyoto-filtered"
    filtered_export = cli.call(
        "export", "run", filtered_export_dir, "--preset", "custom",
        "--settings", json.dumps({"format": "png"}),
    )
    fjob = filtered_export["jobs"][0]
    assert fjob["status"] == "done", fjob
    assert fjob["recipe"]["tokenContext"]["savedPlaceName"] == "Kyoto", fjob
    assert fjob["recipe"]["tokenContext"]["index"] == 1, fjob
    filtered_view_px = decode_rgba_pixels(filtered_view, 160, 90)
    filtered_exp_px = decode_rgba_pixels(Path(fjob["output"]), 160, 90)
    assert max(abs(a - b) for a, b in zip(filtered_view_px, filtered_exp_px)) <= 2

    filtered_thumbs_dir = root / "thumbs-kyoto-filtered"
    filtered_thumbs = cli.call("look", "thumbnails", filtered_thumbs_dir, "--long-edge", 160)
    filtered_nat = next(item for item in filtered_thumbs["items"] if item["look"] == "natural")
    filtered_thumb_px = decode_rgba_pixels(Path(filtered_nat["output"]), 160, 90)
    assert max(abs(a - b) for a, b in zip(filtered_view_px, filtered_thumb_px)) <= 2

    cli.call("text", "set", id3, json.dumps({"content": "Kyoto #1"}))
    filtered_literal = root / "viewer-kyoto-literal.png"
    cli.call("view", "render", filtered_literal, "--width", 160, "--height", 90)
    assert digest(filtered_view) == digest(filtered_literal)
    cli.call("media", "filter", "--search", "")

    # `export batch` with a `{date}` recipe renders distinct dates across items while preserving raw templates.
    cli.call("text", "set", id3, json.dumps({"content": "{date}"}))
    date_recipe = root / "date-token-recipe.json"
    cli.call("recipe", "save", "Date Token", date_recipe, "--groups", "text")
    cli.call("media", "select", tokyo, plain, harbor)
    batch_dir = root / "export-batch-tokens"
    batched = cli.call(
        "export", "batch", batch_dir, "--scope", "selection",
        "--preset", "custom", "--settings", json.dumps({"format": "png"}),
        "--recipe-file", date_recipe,
    )
    assert batched["failures"] == 0 and len(batched["jobs"]) == 3, batched
    batch_digests = set()
    for bjob in batched["jobs"]:
        assert bjob["status"] == "done", bjob
        overlays = bjob["recipe"]["decision"]["textOverlays"]
        assert len(overlays) == 1 and overlays[0]["content"] == "{date}", bjob
        batch_digests.add(digest(Path(bjob["output"])))
    assert len(batch_digests) == 3, "Expected distinct rendered dates across all three stills"

    # `export retry` preserves the frozen tokenContext after saved place names and filters change.
    cli.call("media", "select", tokyo)
    retry_dir = root / "export-retry-tokens"
    retry_dir.mkdir()
    os.chmod(retry_dir, 0o500)
    try:
        failed_run = cli.call(
            "export", "run", retry_dir, "--preset", "custom",
            "--settings", json.dumps({"format": "png"}),
        )
    finally:
        os.chmod(retry_dir, 0o755)
    failed_job = failed_run["jobs"][0]
    assert failed_job["status"] == "failed", failed_job
    assert failed_job["recipe"]["tokenContext"]["savedPlaceName"] == "Tokyo", failed_job
    assert failed_job["recipe"]["tokenContext"]["index"] == 1, failed_job

    # Mutate workspace state: clear saved places and filter out tokyo before retrying.
    cli.call("media", "places", "--clear")
    cli.call("media", "filter", "--search", "plain")
    retried = cli.call("export", "retry", failed_job["id"])
    finished_retry = cli.call("export", "wait", retried["id"])
    assert finished_retry["status"] == "done", finished_retry
    retry_ctx = finished_retry["recipe"]["tokenContext"]
    assert retry_ctx["savedPlaceName"] == "Tokyo", retry_ctx
    assert retry_ctx["index"] == 1, retry_ctx
    retry_pixels = decode_rgba_pixels(Path(finished_retry["output"]), 160, 90)
    retry_diff = max(abs(a - b) for a, b in zip(viewer_pixels, retry_pixels))
    assert retry_diff <= 2, f"retried export differs from original frozen render by {retry_diff}/255"

    # Wave 3 (UX-078): derived read-only `placeholder` flag on `text list` resolved entries.
    cli.call("media", "filter", "--search", "")
    cli.call("media", "select", plain)
    preset_added = cli.call("text", "add", "--preset", "opening-title")
    preset_id = preset_added["overlay"]["id"]
    assert "placeholder" not in preset_added["overlay"], preset_added
    preset_listed = cli.call("text", "list")
    preset_resolved = next(item for item in preset_listed["resolved"] if item["id"] == preset_id)
    assert preset_resolved["placeholder"] is True, preset_resolved
    cli.call("text", "set", preset_id, json.dumps({"content": "Custom Opening"}))
    edited_listed = cli.call("text", "list")
    edited_resolved = next(item for item in edited_listed["resolved"] if item["id"] == preset_id)
    assert edited_resolved["placeholder"] is False, edited_resolved


def smart_masks(cli, root):
    portrait = SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg"
    assert portrait.is_file(), f"Missing portrait fixture: {portrait}"

    cli.call("workspace", "init")
    cli.call("media", "add", portrait)
    cli.call("media", "select", portrait)
    added = cli.call("style", "layers", "add", "warm")
    layer_id = added["layer"]["id"]

    # Initial status is whole and uncached.
    initial = cli.call("mask", "status", "--layer", "0")
    assert initial["mask"] == "whole" and initial["kind"] == "whole" and initial["cached"] is False, initial

    # Set person mask (real Vision on portrait fixture).
    applied = cli.call("mask", "set", "--layer", "0", "--kind", "person")
    assert applied["layerIndex"] == 0 and applied["layerID"] == layer_id, applied
    assert applied["kind"] == "person", applied
    assert applied["model"].startswith("apple.vision."), applied
    assert applied["empty"] is False, applied
    assert 0.05 <= applied["coverage"] <= 0.80, applied
    assert applied["cacheHit"] is False, applied

    # Status reports cached matte without recomputing.
    status = cli.call("mask", "status", "--layer", layer_id)
    assert status["mask"] == "smart" and status["kind"] == "person" and status["cached"] is True, status
    assert status["empty"] is False and status["instanceCount"] >= 1, status

    # Refinement reuses cached matte (cacheHit is True).
    refined = cli.call("mask", "set", "--layer", "0", "--kind", "person", "--feather", "0.1", "--expand", "0.05")
    assert refined["cacheHit"] is True, refined

    # Export matte PNG: dimensions <= 1024 long edge and 8-bit greyscale (PNG color type 0).
    matte_path = root / "person-matte.png"
    exported = cli.call("mask", "export", "--layer", "0", matte_path)
    assert matte_path.is_file(), exported
    assert exported["raw"] is False, exported
    assert 1 <= exported["width"] <= 1024 and 1 <= exported["height"] <= 1024, exported
    png_bytes = matte_path.read_bytes()
    assert png_bytes[:8] == b"\x89PNG\r\n\x1a\n", "Not a PNG file"
    bit_depth, color_type = png_bytes[24], png_bytes[25]
    assert bit_depth == 8 and color_type == 0, f"Expected 8-bit grayscale PNG, got depth={bit_depth} type={color_type}"

    # Export raw (unrefined) matte PNG with --raw; must differ from the refined (--feather/--expand) export.
    raw_matte_path = root / "person-matte-raw.png"
    exported_raw = cli.call("mask", "export", "--layer", "0", "--raw", raw_matte_path)
    assert raw_matte_path.is_file(), exported_raw
    assert exported_raw["raw"] is True, exported_raw
    assert exported_raw["width"] == exported["width"] and exported_raw["height"] == exported["height"], exported_raw
    assert digest(raw_matte_path) != digest(matte_path), "Raw matte export should differ from refined export"

    # Render masked vs unmasked frame to verify masked layer changes pixels inside the mask differently from whole.
    masked_render = root / "masked.png"
    cli.call("view", "render", masked_render, "--width", 160, "--height", 160)
    assert masked_render.is_file()

    # Click without prompts is a usage error (exit 2); click with prompts validates cleanly
    # and reports E_MODEL_MISSING when sam2.1-small is absent (or succeeds if installed).
    cli.call("mask", "set", "--layer", "0", "--kind", "click", expected=("E_USAGE", 2))
    click_probe = cli.call("mask", "click", "--layer", "0", "--point", "0.5,0.5,+",
                           env_overrides={"LUTTY_MODELS_DIR": str(root / "empty-models"), "LUTTY_BUNDLED_MODELS_DIR": "none"},
                           expected=("E_MODEL_MISSING", 1))
    assert isinstance(click_probe, str) and ("sam2.1-small" in click_probe or "model" in click_probe.lower()), click_probe

    # Undo refinement, then undo person mask -> restores Whole.
    cli.call("history", "undo")
    cli.call("history", "undo")
    after_undo = cli.call("mask", "status", "--layer", "0")
    assert after_undo["mask"] == "whole" and after_undo["kind"] == "whole", after_undo

    whole_render = root / "whole.png"
    cli.call("view", "render", whole_render, "--width", 160, "--height", 160)
    assert digest(masked_render) != digest(whole_render), "Masked render should differ from whole-frame render"

    # Re-apply person mask (cache hit) and clear it.
    reapplied = cli.call("mask", "set", "--layer", "0", "--kind", "person")
    assert reapplied["cacheHit"] is True, reapplied
    cleared = cli.call("mask", "clear", "--layer", "0")
    assert cleared["kind"] == "whole", cleared
    after_clear = cli.call("mask", "status", "--layer", "0")
    assert after_clear["mask"] == "whole" and after_clear["kind"] == "whole", after_clear

    # UI actions mask-select, mask-click, and mask-overlay work headlessly.
    ui_mask = cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([
            {"action": "mask-select", "value": {"kind": "subject", "layer": 0}},
            {"action": "mask-overlay", "value": {"mode": "ruby"}},
        ])
    )["state"]
    assert ui_mask["styleLayers"][0]["mask"] == "smart", ui_mask
    assert ui_mask["styleLayers"][0]["smartMask"]["kind"] == "subject", ui_mask
    assert ui_mask["maskOverlay"] == "ruby", ui_mask

    ui_click = cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([
            {"action": "mask-click", "value": {"x": 0.5, "y": 0.4, "positive": True, "layer": 0}},
            {"action": "mask-click", "value": {"x": 0.1, "y": 0.9, "positive": False, "layer": 0}},
        ])
    )["state"]
    assert ui_click["styleLayers"][0]["mask"] == "smart", ui_click
    assert ui_click["styleLayers"][0]["smartMask"]["kind"] == "click", ui_click
    assert len(ui_click["styleLayers"][0]["smartMask"]["prompts"]) == 2, ui_click

    # Empty inverted smart mask exports an all-black PNG (never inverted to all-white).
    def write_solid_gray_png(path, width, height, value=128):
        def chunk(tag, payload):
            return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes([value, value, value]) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    def decode_gray8_png_pixels(png_data):
        assert png_data[:8] == b"\x89PNG\r\n\x1a\n"
        pos, width, height, idat = 8, 0, 0, bytearray()
        while pos < len(png_data):
            length = struct.unpack(">I", png_data[pos:pos + 4])[0]
            tag = png_data[pos + 4:pos + 8]
            payload = png_data[pos + 8:pos + 8 + length]
            pos += 12 + length
            if tag == b"IHDR":
                width, height, depth, ctype = struct.unpack(">IIBB", payload[:10])
                assert depth == 8 and ctype == 0
            elif tag == b"IDAT":
                idat.extend(payload)
            elif tag == b"IEND":
                break
        decompressed = zlib.decompress(bytes(idat))
        stride = width + 1
        assert len(decompressed) == stride * height
        prev = bytearray(width)
        pixels = bytearray()
        for row in range(height):
            ftype = decompressed[row * stride]
            scan = decompressed[row * stride + 1:(row + 1) * stride]
            cur = bytearray(width)
            for i in range(width):
                a = cur[i - 1] if i > 0 else 0
                b = prev[i]
                c = prev[i - 1] if i > 0 else 0
                if ftype == 0:
                    val = scan[i]
                elif ftype == 1:
                    val = (scan[i] + a) & 0xFF
                elif ftype == 2:
                    val = (scan[i] + b) & 0xFF
                elif ftype == 3:
                    val = (scan[i] + ((a + b) // 2)) & 0xFF
                elif ftype == 4:
                    p = a + b - c
                    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                    pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                    val = (scan[i] + pr) & 0xFF
                else:
                    raise AssertionError(f"Unexpected PNG filter {ftype}")
                cur[i] = val
            pixels.extend(cur)
            prev = cur
        return bytes(pixels)

    blank_path = root / "blank.png"
    write_solid_gray_png(blank_path, 64, 64)
    cli.call("media", "add", blank_path)
    cli.call("media", "select", blank_path)
    cli.call("style", "layers", "add", "warm")
    empty_inv = cli.call("mask", "set", "--layer", "0", "--kind", "person", "--invert")
    assert empty_inv["empty"] is True, empty_inv
    empty_inv_path = root / "empty-inverted.png"
    empty_exported = cli.call("mask", "export", "--layer", "0", empty_inv_path)
    assert empty_exported["empty"] is True and empty_exported["raw"] is False, empty_exported
    empty_pixels = decode_gray8_png_pixels(empty_inv_path.read_bytes())
    assert len(empty_pixels) > 0 and max(empty_pixels) == 0, "Empty inverted matte export must be all-black"

    # Video clip: mask set --time captures requested sourceTime, mask track builds a .lmask pack,
    # mask status reports tracked ranges, and mask export --time resolves tracked frames.
    video_fixture = SAMPLES / "Fixtures/SLog3-Cine-MovingChart-TV.mp4"
    assert video_fixture.is_file(), f"Missing video fixture: {video_fixture}"
    cli.call("media", "add", video_fixture)
    cli.call("media", "select", video_fixture)
    cli.call("style", "layers", "add", "warm")
    video_mask = cli.call("mask", "set", "--layer", "0", "--kind", "subject", "--time", "0.25", "--fine-edges", "on")
    assert video_mask["kind"] == "subject", video_mask
    assert video_mask["origin"] == "model", video_mask
    assert video_mask["sourceTime"] is not None and 0.1 <= video_mask["sourceTime"] <= 0.4, video_mask
    video_status = cli.call("mask", "status", "--layer", "0")
    assert video_status["mask"] == "smart" and video_status["cached"] is True, video_status
    assert video_status["origin"] == "model", video_status
    assert video_status["sourceTime"] is not None and 0.1 <= video_status["sourceTime"] <= 0.4, video_status

    tracked = cli.call("mask", "track", "--layer", "0", "--scope", "segment", "--time", "0.25")
    assert tracked["layerIndex"] == 0 and tracked["kind"] == "subject", tracked
    assert tracked["framesTracked"] >= 1, tracked
    assert tracked["cacheBytes"] > 0, tracked
    assert isinstance(tracked["coverage"], list) and len(tracked["coverage"]) >= 1, tracked
    assert isinstance(tracked["cutsDetected"], list), tracked

    tracked_status = cli.call("mask", "status", "--layer", "0")
    assert tracked_status["tracked"] is True, tracked_status
    assert tracked_status["trackedFrames"] == tracked["framesTracked"], tracked_status

    tracked_png = root / "tracked-frame.png"
    exported_tracked = cli.call("mask", "export", "--layer", "0", "--time", "0.25", tracked_png)
    assert tracked_png.is_file(), exported_tracked
    assert exported_tracked["tracked"] is True, exported_tracked

    # Re-tracking with a different --time persists updated sourceTime so status and export hit the track,
    # and trimming the timeline still maps --time cleanly for --fine-edges export.
    cli.call("mask", "set", "--layer", "0", "--kind", "subject", "--time", "0.1", "--fine-edges", "on")
    retracked = cli.call("mask", "track", "--layer", "0", "--scope", "segment", "--time", "0.6")
    assert retracked["framesTracked"] >= 1, retracked
    retracked_status = cli.call("mask", "status", "--layer", "0")
    assert retracked_status["tracked"] is True, retracked_status
    assert retracked_status["sourceTime"] is not None and 0.45 <= retracked_status["sourceTime"] <= 0.75, retracked_status
    retracked_png = root / "retracked-frame.png"
    retracked_export = cli.call("mask", "export", "--layer", "0", "--time", "0.6", retracked_png)
    assert retracked_png.is_file() and retracked_export["tracked"] is True, retracked_export

    # Split and ripple-delete the opening 0.3s -> edited t=0.2 maps to source t=0.5, still hitting the source-space track!
    split_segments = cli.call("timeline", "split", "0.3")["segments"]
    cli.call("timeline", "delete", split_segments[0]["id"])
    trimmed_png = root / "trimmed-tracked-frame.png"
    trimmed_export = cli.call("mask", "export", "--layer", "0", "--time", "0.2", trimmed_png)
    assert trimmed_png.is_file() and trimmed_export["tracked"] is True, trimmed_export

    # Reject boolean x/y in ui action mask-click.
    cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([{"action": "mask-click", "value": {"x": True, "y": 0.5, "layer": 0}}]),
        expected=("E_USAGE", 2),
    )


def shot_match(cli, root):
    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny shot_match fixtures."

    def make_png(path, hex_color):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", f"color=c={hex_color}:s=64x36:d=0.1",
                "-frames:v", "1", str(path),
            ],
            check=True,
            timeout=30,
        )

    def make_two_shot_clip(path):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x283850:s=64x36:r=24:d=0.5",
                "-f", "lavfi", "-i", "color=c=0xb88868:s=64x36:r=24:d=0.5",
                "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0[v]",
                "-map", "[v]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p",
                str(path),
            ],
            check=True,
            timeout=30,
        )

    hero = root / "hero.png"
    target = root / "target.png"
    second = root / "second.png"
    clip = root / "clip.mov"
    make_png(hero, "0xc49468")
    make_png(target, "0x344458")
    make_png(second, "0x404850")
    make_two_shot_clip(clip)

    cli.call("workspace", "init")
    cli.call("media", "add", hero, target, second, clip)
    cli.call("media", "select", target)
    lock_path = Path(str(cli.workspace) + ".lock")

    # 1. Lock-free show before any match
    lock_path.unlink(missing_ok=True)
    baseline = digest(cli.workspace)
    empty_show = cli.call("grade", "match", "show")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert empty_show["file"] == str(target)
    assert empty_show["hasMatch"] is False and empty_show["match"] is None

    # 2. Lock-free dry-run apply leaves workspace untouched
    dry_apply = cli.call(
        "grade", "match", "apply",
        "--reference", hero,
        "--strength", "0.9",
        "--tone-strength", "0.85",
        "--color-strength", "0.8",
        "--no-skin-aware",
        "--skin-protection", "0.5",
        "--dry-run",
    )
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert dry_apply["dryRun"] is True
    assert dry_apply["reference"]["path"] == str(hero)
    assert dry_apply["reference"]["mode"] == "graded"
    [dry_row] = dry_apply["results"]
    assert dry_row["target"] == str(target) and dry_row["shotID"] is None
    assert dry_row["computed"]["exposureEV"] > 0.3, dry_row
    assert dry_row["strength"] == 0.9 and dry_row["toneStrength"] == 0.85
    assert dry_row["colorStrength"] == 0.8 and dry_row["skinAware"] is False
    assert dry_row["skinProtection"] == 0.5 and dry_row["elapsedMs"] >= 0
    assert isinstance(dry_apply.get("warnings"), list) and any("tone range" in w for w in dry_apply["warnings"]), dry_apply

    # 3. Apply commits match (dry-run did not write to AnalysisCache), populates grade show, and hits cache on repeat
    applied = cli.call(
        "grade", "match", "apply",
        "--reference", hero,
        "--strength", "0.9",
        "--tone-strength", "0.85",
        "--color-strength", "0.8",
        "--no-skin-aware",
        "--skin-protection", "0.5",
    )
    assert applied["dryRun"] is False
    [row] = applied["results"]
    assert row["cacheHit"] is False and applied["reference"]["cacheHit"] is False

    repeat_applied = cli.call(
        "grade", "match", "apply",
        "--reference", hero,
        "--strength", "0.9",
        "--tone-strength", "0.85",
        "--color-strength", "0.8",
        "--no-skin-aware",
        "--skin-protection", "0.5",
    )
    assert repeat_applied["results"][0]["cacheHit"] is True and repeat_applied["reference"]["cacheHit"] is True

    uncached = cli.call("grade", "match", "apply", "--reference", hero, "--no-cache", "--dry-run")
    assert uncached["reference"]["cacheHit"] is False and uncached["results"][0]["cacheHit"] is False

    shown = cli.call("grade", "match", "show")
    assert shown["hasMatch"] is True
    assert shown["match"]["options"]["strength"] == 0.9
    grade_shown = cli.call("grade", "show")
    assert "shotMatch" in grade_shown and grade_shown["shotMatch"] == shown["match"]

    # 4. Set updates options and fine-tune parameters (plus dry-run check)
    before_set = digest(cli.workspace)
    lock_path.unlink(missing_ok=True)
    dry_set = cli.call("grade", "match", "set", "--strength", "0.5", "--dry-run")
    assert dry_set["dryRun"] is True and not lock_path.exists() and digest(cli.workspace) == before_set

    updated = cli.call(
        "grade", "match", "set",
        "--strength", "0.75",
        "--exposure", "0.6",
        "--warmth", "0.15",
        "--tint", "-0.05",
        "--contrast", "0.1",
        "--enabled", "false",
    )
    [set_row] = updated["results"]
    assert set_row["changed"] is True
    assert set_row["strength"] == 0.75 and set_row["enabled"] is False
    assert abs(set_row["effective"]["exposureEV"] - 0.6) < 1e-6
    assert abs(set_row["effective"]["warmth"] - 0.15) < 1e-6
    assert abs(set_row["effective"]["tint"] - (-0.05)) < 1e-6
    assert abs(set_row["effective"]["contrast"] - 0.1) < 1e-6

    # 5. History undo/redo under --scope styles
    cli.call("history", "undo", "--scope", "styles")
    after_undo_set = cli.call("grade", "match", "show")
    assert after_undo_set["match"]["options"]["strength"] == 0.9
    assert after_undo_set["match"]["options"]["enabled"] is True

    cli.call("history", "undo", "--scope", "styles")
    assert cli.call("grade", "match", "show")["hasMatch"] is False

    cli.call("history", "redo")
    restored_show = cli.call("grade", "match", "show")
    assert restored_show["hasMatch"] is True and restored_show["match"]["options"]["strength"] == 0.9

    # 6. Portable recipe save / apply and edit copy-from round-trip
    recipe_path = root / "shot-match-recipe.json"
    saved = cli.call("recipe", "save", "Hero Match", recipe_path, "--groups", "match")
    assert saved["recipe"]["version"] == 5 and "shotMatch" in saved["recipe"]

    cli.call("media", "select", second)
    assert cli.call("grade", "match", "show")["hasMatch"] is False
    cli.call("edit", "recipe", "--recipe-file", recipe_path, "--groups", "match")
    assert cli.call("grade", "match", "show")["match"] == restored_show["match"]

    # Inline edit recipe can clear shotMatch and edit copy-from copies it back
    cli.call("edit", "recipe", json.dumps({"shotMatch": None}))
    assert cli.call("grade", "match", "show")["hasMatch"] is False
    copied = cli.call("edit", "copy-from", target, "--groups", "match")
    assert copied["items"][0]["applied"] == ["match"]
    assert cli.call("grade", "match", "show")["match"] == restored_show["match"]

    # 7. Remove + undo/redo
    cli.call("media", "select", target)
    removed = cli.call("grade", "match", "remove")
    assert removed["removed"] == [str(target)]
    assert cli.call("grade", "match", "show")["hasMatch"] is False
    assert "shotMatch" not in cli.call("grade", "show")
    cli.call("history", "undo", "--scope", "styles")
    assert cli.call("grade", "match", "show")["hasMatch"] is True
    cli.call("history", "redo")
    assert cli.call("grade", "match", "show")["hasMatch"] is False

    # 8. Per-shot match on split clip + default prototype export parity + styles undo
    cli.call("media", "select", clip)
    cli.call("timeline", "split", "0.5")
    shot_applied = cli.call("grade", "match", "apply", "--reference", hero, "--file", clip, "--shot", "2")
    shot_id = shot_applied["results"][0]["shotID"]
    assert shot_id is not None
    assert cli.call("grade", "match", "show", "--file", clip, "--shot", "2")["hasMatch"] is True
    assert cli.call("grade", "match", "show", "--file", clip, "--shot", "1")["hasMatch"] is False
    assert cli.call("grade", "match", "show", "--file", clip)["hasMatch"] is False
    # Split-only clip with per-shot Shot Match must route through ProductionExport on the default prototype preset.
    proto_dir = root / "shot-match-proto-export"
    proto_dir.mkdir(exist_ok=True)
    proto_job = cli.call("export", "run", proto_dir)["jobs"][0]
    assert proto_job["status"] == "done", proto_job
    assert Path(proto_job["output"]).exists()
    cli.call("history", "undo", "--scope", "styles")
    assert cli.call("grade", "match", "show", "--file", clip, "--shot", "2")["hasMatch"] is False

    # 9. Automation v11 workflow validate & apply
    wf_path = root / "shot-match-v11.json"
    wf_payload = {
        "id": str(uuid4()),
        "version": 11,
        "name": "Apply Saved Match",
        "steps": [
            {
                "id": str(uuid4()),
                "title": "Apply Shot Match",
                "shotMatch": {
                    "layer": restored_show["match"],
                },
                "dependencyNames": {},
            }
        ],
    }
    wf_path.write_text(json.dumps(wf_payload), encoding="utf-8")
    validated = cli.call("automation", "validate", wf_path, without_workspace=True)
    assert validated["version"] == 11, validated
    cli.call("automation", "apply", wf_path, "--file", target)
    assert cli.call("grade", "match", "show", "--file", target)["match"] == restored_show["match"]

    # 9b. Automation v11 resolveWhenAvailable + graded: automation run and export batch --workflow-file
    #     must resolve the reference's workspace grade identically to automation preview / apply.
    cli.call("media", "select", hero)
    cli.call("edit", "recipe", json.dumps({"picture": {"exposure": -1.2}}))
    source_baseline = cli.call(
        "grade", "match", "apply",
        "--reference", hero, "--reference-mode", "source",
        "--file", second, "--no-skin-aware", "--dry-run",
    )["results"][0]["computed"]["exposureEV"]
    stale_layer = json.loads(json.dumps(restored_show["match"]))
    stale_layer["reference"]["path"] = str(hero)
    stale_layer["reference"]["referenceMode"] = "graded"
    stale_layer["parameters"]["exposureEV"] = -1.5
    resolve_wf_path = root / "shot-match-v11-resolve.json"
    resolve_wf_payload = {
        "id": str(uuid4()),
        "version": 11,
        "name": "Resolve Graded Match",
        "steps": [
            {
                "id": str(uuid4()),
                "title": "Resolve Shot Match",
                "shotMatch": {
                    "layer": stale_layer,
                    "replayMode": "resolveWhenAvailable",
                },
                "dependencyNames": {},
            }
        ],
    }
    resolve_wf_path.write_text(json.dumps(resolve_wf_payload), encoding="utf-8")
    resolve_preview = cli.call("automation", "preview", resolve_wf_path, "--file", second)
    preview_match = resolve_preview["items"][0]["decision"]["shotMatch"]
    # Must re-solve (not fall back to stale -1.5) and reflect hero's -1.2 EV workspace grade (lower than ungraded source).
    assert preview_match["parameters"]["exposureEV"] > 0.0, preview_match
    assert preview_match["parameters"]["exposureEV"] < source_baseline - 0.5, (preview_match, source_baseline)

    resolve_run = cli.call(
        "automation", "run", resolve_wf_path, root / "resolve-run-out",
        "--file", second, "--preset", "prototype", "--dry-run",
    )
    run_match = resolve_run["jobs"][0]["recipe"]["decision"]["shotMatch"]
    assert run_match == preview_match, (run_match, preview_match)

    # 10. CLI `render` and `export preview` on HLG HDR video with ShotMatchLayer match ProductionExport.
    hlg_clip = root / "hdr-match-hlg.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=25:duration=0.4",
            "-vf", "format=yuv420p10le,setparams=range=tv:colorspace=bt2020nc:color_primaries=bt2020:color_trc=arib-std-b67",
            "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-tag:v", "hvc1",
            "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc",
            str(hlg_clip),
        ],
        check=True,
    )
    cli.call("media", "add", hlg_clip)
    cli.call("media", "select", hlg_clip)
    cli.call("grade", "auto", "off")
    cli.call("grade", "match", "apply", "--reference", hero, "--file", hlg_clip, "--no-skin-aware")

    hlg_render_png = root / "hlg-render.png"
    hlg_preview_png = root / "hlg-preview.png"
    hlg_poster_preview = root / "hlg-poster-preview.png"
    hlg_poster_dir = root / "hlg-poster-export"
    hlg_poster_dir.mkdir(exist_ok=True)
    cli.call("view", "render", hlg_render_png, "--width", "64", "--height", "36", "--time", "0.04")
    cli.call("transport", "seek", "0.04")
    cli.call("export", "preview", hlg_preview_png, "--preset", "prototype")
    cli.call("export", "preview", hlg_poster_preview, "--preset", "poster-frame", "--settings", json.dumps({"time": 0.04}))
    hlg_export_job = cli.call(
        "export", "run", hlg_poster_dir, "--preset", "poster-frame", "--settings", json.dumps({"time": 0.04}),
    )["jobs"][0]
    assert hlg_export_job["status"] == "done", hlg_export_job

    def decode_rgb24(path):
        proc = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(path), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
            check=True, capture_output=True,
        )
        return proc.stdout

    render_rgb = decode_rgb24(hlg_render_png)
    preview_rgb = decode_rgb24(hlg_preview_png)
    poster_rgb = decode_rgb24(hlg_poster_preview)
    export_rgb = decode_rgb24(hlg_export_job["output"])
    assert len(render_rgb) == len(preview_rgb) == len(poster_rgb) == len(export_rgb) and len(render_rgb) > 0
    render_vs_preview = sum(abs(a - b) for a, b in zip(render_rgb, preview_rgb)) / len(render_rgb)
    render_vs_poster = sum(abs(a - b) for a, b in zip(render_rgb, poster_rgb)) / len(render_rgb)
    poster_vs_export = sum(abs(a - b) for a, b in zip(poster_rgb, export_rgb)) / len(poster_rgb)
    assert render_vs_preview <= 2.0, f"CLI render vs export preview diverged on HLG Shot Match: {render_vs_preview}"
    assert render_vs_poster <= 2.0, f"CLI render vs poster-frame preview diverged on HLG Shot Match: {render_vs_poster}"
    assert poster_vs_export <= 4.0, f"CLI poster-frame preview vs ProductionExport diverged on HLG Shot Match: {poster_vs_export}"

    cli.call("media", "select", second)
    resolve_batch = cli.call(
        "export", "batch", root / "resolve-batch-out",
        "--scope", "current", "--preset", "prototype",
        "--workflow-file", resolve_wf_path, "--dry-run",
    )
    batch_match = resolve_batch["jobs"][0]["recipe"]["decision"]["shotMatch"]
    assert batch_match == preview_match, (batch_match, preview_match)

    cli.call("automation", "apply", resolve_wf_path, "--file", second)
    apply_match = cli.call("grade", "match", "show", "--file", second)["match"]
    assert apply_match == preview_match, (apply_match, preview_match)

    # 10. UI parity actions: open-match-picker reveals Styles + inspector, toggle-match-reference toggles comparison,
    # Escape ends comparison, and Option+V is declined when the current item has no Match Layer.
    cli.call("media", "select", target)
    opened = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "toggle-inspector", "value": None},
        {"action": "open-match-picker", "value": None},
    ]))["state"]
    assert opened["page"] == "looks" and opened["inspector"] is True and opened["matchPicker"] is True
    assert opened.get("matchReference") is None
    compare_seq = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "open-match-picker", "value": None},
        {"action": "toggle-match-reference", "value": None},
    ]))["state"]
    assert compare_seq["matchReference"] == "side-by-side" and compare_seq["matchPicker"] is True
    escaped = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "open-match-picker", "value": None},
        {"action": "toggle-match-reference", "value": None},
        {"action": "key", "value": {"key": "escape"}},
    ]))["state"]
    assert escaped.get("matchReference") is None
    toggled = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "toggle-match-reference", "value": None},
        {"action": "toggle-match-reference", "value": None},
    ]))["state"]
    assert toggled.get("matchReference") is None
    keyed = cli.call("ui", "action", "key", "--value", json.dumps({"key": "v", "option": True}))["state"]
    assert keyed["shortcutAction"] == "toggleMatchReference" and keyed["matchReference"] == "side-by-side"
    keyed = cli.call("ui", "action", "key", "--value", json.dumps({"key": "m", "option": True}))["state"]
    assert keyed["shortcutAction"] == "matchToReference" and keyed["matchPicker"] is True
    cli.call("media", "select", second)
    cli.call("edit", "recipe", json.dumps({"shotMatch": None}))
    unmatched = cli.call("ui", "action", "toggle-match-reference")["state"]
    assert unmatched.get("matchReference") is None
    unmatched_key = cli.call("ui", "action", "key", "--value", json.dumps({"key": "v", "option": True}))["state"]
    assert unmatched_key.get("shortcutAction") is None and unmatched_key.get("matchReference") is None

    # Wave 3 (UX-280): `grade match apply --dry-run` warnings for near-black reference and shared creative Style.
    near_black = root / "near-black.png"
    make_png(near_black, "0x020202")
    near_black_dry = cli.call("grade", "match", "apply", "--reference", near_black, "--dry-run")
    assert any("nearly black" in w for w in near_black_dry.get("warnings", [])), near_black_dry

    cli.call("media", "select", hero)
    cli.call("look", "select", "warm")
    cli.call("media", "select", second)
    cli.call("look", "select", "warm")
    shared_graded = cli.call("grade", "match", "apply", "--reference", hero, "--reference-mode", "graded", "--dry-run")
    assert any("Warm" in w and "source" in w for w in shared_graded.get("warnings", [])), shared_graded
    shared_source = cli.call("grade", "match", "apply", "--reference", hero, "--reference-mode", "source", "--dry-run")
    assert not any("Warm" in w for w in shared_source.get("warnings", [])), shared_source


def settings(cli, root):
    listed = cli.call("settings", "list", without_workspace=True)
    assert listed["count"] >= 35 and listed["overrideCount"] == 0, listed
    keys = {entry["key"] for entry in listed["settings"]}
    assert "appearance.theme" in keys and "media.placeNames.enabled" in keys

    editing = cli.call("settings", "list", "--section", "editing", without_workspace=True)
    assert editing["count"] > 0 and all(e["section"] == "editing" for e in editing["settings"]), editing

    privacy = cli.call("settings", "list", "--section", "privacy", without_workspace=True)
    assert privacy["count"] >= 2, privacy
    for entry in privacy["settings"]:
        assert entry["value"] in (False, "disconnected", None), entry

    searched = cli.call("settings", "list", "--search", "tooltip", without_workspace=True)
    assert searched["count"] >= 3 and all("tooltip" in e["key"] for e in searched["settings"]), searched

    theme = cli.call("settings", "get", "appearance.theme", without_workspace=True)
    assert theme["value"] == "nearBlack" and theme["default"] == "nearBlack" and theme["isOverridden"] is False

    # Brush defaults: metadata, valid set, range validation, reset, and search (leaves no overrides behind)
    brush_size = cli.call("settings", "get", "editing.brush.defaultSize", without_workspace=True)
    assert brush_size["value"] == 0.05 and brush_size["default"] == 0.05 and brush_size["isOverridden"] is False, brush_size
    assert brush_size["min"] == 0.005 and brush_size["max"] == 0.2 and brush_size["step"] == 0.005, brush_size
    assert brush_size["affectsRendering"] is False, brush_size

    set_brush_size = cli.call("settings", "set", "editing.brush.defaultSize", "0.08", without_workspace=True)
    assert set_brush_size["newValue"] == 0.08 and set_brush_size["isOverridden"] is True, set_brush_size

    cli.call("settings", "set", "editing.brush.defaultSize", "0.5", expected=("E_USAGE", 2), without_workspace=True)
    assert cli.call("settings", "get", "editing.brush.defaultSize", without_workspace=True)["value"] == 0.08

    reset_brush_size = cli.call("settings", "reset", "editing.brush.defaultSize", without_workspace=True)
    assert "editing.brush.defaultSize" in reset_brush_size["resetKeys"], reset_brush_size
    assert cli.call("settings", "get", "editing.brush.defaultSize", without_workspace=True)["isOverridden"] is False

    brush_hardness = cli.call("settings", "get", "editing.brush.defaultHardness", without_workspace=True)
    assert brush_hardness["value"] == 0.75 and brush_hardness["default"] == 0.75 and brush_hardness["isOverridden"] is False, brush_hardness
    assert brush_hardness["min"] == 0 and brush_hardness["max"] == 1 and brush_hardness["step"] == 0.05, brush_hardness
    assert brush_hardness["affectsRendering"] is False, brush_hardness
    cli.call("settings", "set", "editing.brush.defaultHardness", "1.5", expected=("E_USAGE", 2), without_workspace=True)
    assert cli.call("settings", "get", "editing.brush.defaultHardness", without_workspace=True)["isOverridden"] is False

    brush_feather = cli.call("settings", "get", "editing.brush.defaultFeather", without_workspace=True)
    assert brush_feather["value"] == 0.2 and brush_feather["default"] == 0.2 and brush_feather["isOverridden"] is False, brush_feather
    assert brush_feather["min"] == 0 and brush_feather["max"] == 1 and brush_feather["step"] == 0.05, brush_feather
    assert brush_feather["affectsRendering"] is False, brush_feather
    cli.call("settings", "set", "editing.brush.defaultFeather", "-0.1", expected=("E_USAGE", 2), without_workspace=True)
    assert cli.call("settings", "get", "editing.brush.defaultFeather", without_workspace=True)["isOverridden"] is False

    brush_search = cli.call("settings", "list", "--search", "brush", without_workspace=True)
    brush_search_keys = {entry["key"] for entry in brush_search["settings"]}
    assert {
        "editing.brush.defaultSize",
        "editing.brush.defaultHardness",
        "editing.brush.defaultFeather",
    }.issubset(brush_search_keys), brush_search_keys

    # Wave 2 settings: appearance.layout.side (UX-134) and appearance.notifications.longJobs (UX-254)
    side_default = cli.call("settings", "get", "appearance.layout.side", without_workspace=True)
    assert side_default["value"] == "right" and side_default["default"] == "right" and side_default["isOverridden"] is False
    side_set = cli.call("settings", "set", "appearance.layout.side", "left", without_workspace=True)
    assert side_set["oldValue"] == "right" and side_set["newValue"] == "left" and side_set["isOverridden"] is True
    cli.call("settings", "set", "appearance.layout.side", "center", expected=("E_USAGE", 2), without_workspace=True)
    assert cli.call("settings", "get", "appearance.layout.side", without_workspace=True)["value"] == "left"
    cli.call("settings", "reset", "appearance.layout.side", without_workspace=True)
    assert cli.call("settings", "get", "appearance.layout.side", without_workspace=True)["value"] == "right"

    notify_default = cli.call("settings", "get", "appearance.notifications.longJobs", without_workspace=True)
    assert notify_default["value"] is True and notify_default["default"] is True and notify_default["isOverridden"] is False
    notify_set = cli.call("settings", "set", "appearance.notifications.longJobs", "false", without_workspace=True)
    assert notify_set["oldValue"] is True and notify_set["newValue"] is False and notify_set["isOverridden"] is True
    assert cli.call("settings", "get", "appearance.notifications.longJobs", without_workspace=True)["value"] is False
    cli.call("settings", "reset", "appearance.notifications.longJobs", without_workspace=True)
    assert cli.call("settings", "get", "appearance.notifications.longJobs", without_workspace=True)["value"] is True

    # Wave 3 settings: editing.retouch.* (UX-214) and editing.shotMatch.* (UX-280)
    wave3_retouch_keys = [
        f"editing.retouch.{family}.{prop}"
        for family in ("heal", "tone", "detail")
        for prop in ("size", "hardness", "opacity")
    ]
    assert set(wave3_retouch_keys).issubset(keys), sorted(set(wave3_retouch_keys) - keys)
    assert {"editing.shotMatch.defaultMode", "editing.shotMatch.skinAwareWhenFacesFound"}.issubset(keys), keys

    heal_size = cli.call("settings", "get", "editing.retouch.heal.size", without_workspace=True)
    assert heal_size["value"] == 0.05 and heal_size["affectsRendering"] is False, heal_size
    cli.call("settings", "set", "editing.retouch.heal.size", "0.12", without_workspace=True)
    assert cli.call("settings", "get", "editing.retouch.heal.size", without_workspace=True)["value"] == 0.12
    cli.call("settings", "set", "editing.retouch.heal.size", "0.9", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "reset", "editing.retouch.heal.size", without_workspace=True)
    assert cli.call("settings", "get", "editing.retouch.heal.size", without_workspace=True)["isOverridden"] is False

    sm_mode = cli.call("settings", "get", "editing.shotMatch.defaultMode", without_workspace=True)
    assert sm_mode["value"] == "graded" and sm_mode["default"] == "graded", sm_mode
    cli.call("settings", "set", "editing.shotMatch.defaultMode", "source", without_workspace=True)
    assert cli.call("settings", "get", "editing.shotMatch.defaultMode", without_workspace=True)["value"] == "source"
    cli.call("settings", "set", "editing.shotMatch.defaultMode", "invalid", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "reset", "editing.shotMatch.defaultMode", without_workspace=True)
    assert cli.call("settings", "get", "editing.shotMatch.defaultMode", without_workspace=True)["value"] == "graded"

    sm_skin = cli.call("settings", "get", "editing.shotMatch.skinAwareWhenFacesFound", without_workspace=True)
    assert sm_skin["value"] is True and sm_skin["default"] is True, sm_skin
    cli.call("settings", "set", "editing.shotMatch.skinAwareWhenFacesFound", "false", without_workspace=True)
    assert cli.call("settings", "get", "editing.shotMatch.skinAwareWhenFacesFound", without_workspace=True)["value"] is False
    cli.call("settings", "reset", "editing.shotMatch.skinAwareWhenFacesFound", without_workspace=True)
    assert cli.call("settings", "get", "editing.shotMatch.skinAwareWhenFacesFound", without_workspace=True)["value"] is True

    # Valid sets across types
    set_theme = cli.call("settings", "set", "appearance.theme", "graphite", without_workspace=True)
    assert set_theme["oldValue"] == "nearBlack" and set_theme["newValue"] == "graphite"
    assert set_theme["changed"] is True and set_theme["isOverridden"] is True

    set_delay = cli.call("settings", "set", "editing.stylePreviewDelay", "1.2", without_workspace=True)
    assert set_delay["newValue"] == 1.2 and set_delay["isOverridden"] is True

    set_multi = cli.call("settings", "set", "appearance.layout.multiPerPage", "6", without_workspace=True)
    assert set_multi["newValue"] == 6 and set_multi["isOverridden"] is True

    set_steps = cli.call("settings", "set", "editing.enhance.stillSteps", "colour,frame", without_workspace=True)
    assert set_steps["newValue"] == ["colour", "frame"] and set_steps["isOverridden"] is True

    set_ffmpeg = cli.call("settings", "set", "tools.ffmpegPath", "/opt/homebrew/bin/ffmpeg", without_workspace=True)
    assert set_ffmpeg["newValue"] == "/opt/homebrew/bin/ffmpeg" and set_ffmpeg["isOverridden"] is True

    # Invalid sets: unknown key, out-of-range, disallowed choice/int
    cli.call("settings", "set", "unknown.key", "1", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "set", "editing.stylePreviewDelay", "9.9", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "set", "appearance.layout.multiPerPage", "5", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "set", "appearance.theme", "neon", expected=("E_USAGE", 2), without_workspace=True)

    changed = cli.call("settings", "list", "--changed", without_workspace=True)
    changed_keys = {entry["key"] for entry in changed["settings"]}
    assert changed_keys == {
        "appearance.theme",
        "editing.stylePreviewDelay",
        "appearance.layout.multiPerPage",
        "editing.enhance.stillSteps",
        "tools.ffmpegPath",
    }, changed_keys

    # Export overrides-only JSON
    exported_path = root / "settings-export.json"
    exported = cli.call("settings", "export", exported_path, without_workspace=True)
    assert exported["version"] == 2 and exported["overrideCount"] == 5 and exported_path.is_file()
    cli.call("settings", "export", exported_path, expected=("E_EXISTS", 1), without_workspace=True)
    payload = json.loads(exported_path.read_text())
    assert payload["version"] == 2 and set(payload["overrides"].keys()) == changed_keys

    # Reset validation + single key + section + all
    cli.call("settings", "reset", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "reset", "appearance.theme", "--all", expected=("E_USAGE", 2), without_workspace=True)

    reset_one = cli.call("settings", "reset", "tools.ffmpegPath", without_workspace=True)
    assert reset_one["scope"] == "key" and reset_one["resetKeys"] == ["tools.ffmpegPath"]
    assert cli.call("settings", "get", "tools.ffmpegPath", without_workspace=True)["value"] is None

    reset_sec = cli.call("settings", "reset", "--section", "editing", without_workspace=True)
    assert reset_sec["scope"] == "section" and set(reset_sec["resetKeys"]) == {
        "editing.stylePreviewDelay", "editing.enhance.stillSteps"
    }

    reset_all = cli.call("settings", "reset", "--all", without_workspace=True)
    assert reset_all["scope"] == "all" and set(reset_all["resetKeys"]) == {
        "appearance.theme", "appearance.layout.multiPerPage"
    }
    assert cli.call("settings", "list", "--changed", without_workspace=True)["count"] == 0

    # Import --dry-run with an unknown key must report changes + unknownKeys without mutating
    with_unknown = root / "settings-import-unknown.json"
    payload["overrides"]["future.unrecognizedOption"] = "experimental"
    with_unknown.write_text(json.dumps(payload, indent=2))

    dry = cli.call("settings", "import", with_unknown, "--dry-run", without_workspace=True)
    assert dry["dryRun"] is True and dry["applied"] is False
    assert dry["changeCount"] == 5 and dry["unknownKeys"] == ["future.unrecognizedOption"], dry
    assert cli.call("settings", "list", "--changed", without_workspace=True)["count"] == 0

    # Real import restores all 5 overrides and ignores unknown key
    applied = cli.call("settings", "import", with_unknown, without_workspace=True)
    assert applied["dryRun"] is False and applied["applied"] is True
    assert applied["changeCount"] == 5 and applied["unknownKeys"] == ["future.unrecognizedOption"]
    assert cli.call("settings", "get", "appearance.theme", without_workspace=True)["value"] == "graphite"
    assert cli.call("settings", "get", "editing.enhance.stillSteps", without_workspace=True)["value"] == ["colour", "frame"]
    assert cli.call("settings", "get", "tools.ffmpegPath", without_workspace=True)["value"] == "/opt/homebrew/bin/ffmpeg"

    # Invalid import value fails cleanly without partial writes
    bad_import = root / "settings-import-bad.json"
    bad_import.write_text(json.dumps({
        "version": 2,
        "overrides": {
            "appearance.theme": "nearBlack",
            "appearance.layout.multiPerPage": 7,
        },
    }))
    cli.call("settings", "import", bad_import, expected=("E_USAGE", 2), without_workspace=True)
    assert cli.call("settings", "get", "appearance.theme", without_workspace=True)["value"] == "graphite"

    # Verify affectsRendering metadata is exposed and false for all current settings
    assert theme["affectsRendering"] is False
    assert all(entry.get("affectsRendering") is False for entry in listed["settings"])

    # CLI error-path tests: unknown key, unknown section, missing/dir/FIFO/oversized/corrupt/future imports
    cli.call("settings", "get", "unknown.key", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "list", "--section", "bogus", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "import", root / "does-not-exist.json", expected=("E_USAGE", 2), without_workspace=True)
    import_dir = root / "settings-import-dir"
    import_dir.mkdir()
    cli.call("settings", "import", import_dir, expected=("E_USAGE", 2), without_workspace=True)
    import_fifo = root / "settings-import.fifo"
    os.mkfifo(import_fifo)
    cli.call("settings", "import", import_fifo, expected=("E_USAGE", 2), without_workspace=True)
    oversized_import = root / "settings-import-oversized.json"
    oversized_import.write_text('{"version":2,"overrides":{"tools.ffmpegPath":"' + ("a" * (1024 * 1024 + 64)) + '"}}')
    cli.call("settings", "import", oversized_import, expected=("E_USAGE", 2), without_workspace=True)
    corrupt_import = root / "settings-import-corrupt.json"
    corrupt_import.write_text("{corrupt json")
    cli.call("settings", "import", corrupt_import, expected=("E_USAGE", 2), without_workspace=True)
    future_import = root / "settings-import-future.json"
    future_import.write_text(json.dumps({"version": 99, "overrides": {"appearance.theme": "graphite"}}))
    cli.call("settings", "import", future_import, expected=("E_USAGE", 2), without_workspace=True)

    # Corrupt and future-version overrides.json on disk must fail list/get/set cleanly without clobbering
    for label, content in (
        ("future", json.dumps({"version": 99, "overrides": {"appearance.theme": "graphite"}})),
        ("corrupt", "{truncated"),
    ):
        fault_dir = root / f"settings-fault-{label}"
        fault_dir.mkdir()
        fault_file = fault_dir / "overrides.json"
        fault_file.write_text(content)
        env = {"LUTTY_SETTINGS_DIR": str(fault_dir)}
        cli.call("settings", "list", expected=("E_USAGE", 2), without_workspace=True, env_overrides=env)
        cli.call("settings", "get", "appearance.theme", expected=("E_USAGE", 2), without_workspace=True, env_overrides=env)
        cli.call("settings", "set", "appearance.theme", "graphite", expected=("E_USAGE", 2), without_workspace=True, env_overrides=env)
        assert fault_file.read_text() == content

    # End-to-end CLI render-parity check: mutating settings across every category must not change rendered pixels
    parity_dir = root / "settings-render-parity"
    parity_dir.mkdir()
    sample_png = parity_dir / "synthetic.png"
    width, height = 64, 36
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows.extend(((x * 255) // (width - 1), (y * 255) // (height - 1), ((x + y) * 127) // (width + height - 2)))

    def png_chunk(tag, data):
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    sample_png.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", zlib.compress(bytes(rows), level=6))
        + png_chunk(b"IEND", b"")
    )

    cli.call("settings", "reset", "--all", without_workspace=True)
    cli.call("workspace", "init")
    cli.call("media", "open", parity_dir)
    cli.call("picture", "set", '{"exposure":0.35,"warmth":0.22,"saturation":0.18,"contrast":0.12}')
    before_render = root / "settings-parity-before.png"
    cli.call("view", "render", before_render, "--width", width, "--height", height)

    parity_mutations = [
        ("general.recentFolders.limit", "25"),
        ("media.placeNames.enabled", "true"),
        ("editing.enhance.stillSteps", "colour,frame"),
        ("editing.enhance.videoSteps", "colour,frame,audio"),
        ("editing.stylePreviewDelay", "1.4"),
        ("editing.styleAuto.method", "levels"),
        ("editing.crop.guide", "golden"),
        ("editing.timeline.rippleDelete", "false"),
        ("timeline.freezeFrame.defaultSeconds", "4.5"),
        ("text.title.defaultDurationSeconds", "5.0"),
        ("editing.history.maxEntries", "250"),
        ("editing.history.coalesceMs", "1200"),
        ("cache.analysis.maxMB", "2048"),
        ("ai.openRouter.credentialSource", "keychain"),
        ("ai.generation.defaultMode", "video"),
        ("cache.preview.maxMB", "1024"),
        ("cache.mkv.maxMB", "4096"),
        ("tools.developerMode", "true"),
        ("appearance.theme", "graphite"),
        ("appearance.showArt", "false"),
        ("appearance.tooltips.visibility", "off"),
        ("appearance.tooltips.delay", "1.1"),
        ("appearance.tooltips.duration", "3.5"),
        ("appearance.layout.selector", "grid"),
        ("appearance.layout.gridFraction", "0.6"),
        ("appearance.layout.showLanes", "false"),
        ("appearance.layout.showInspector", "false"),
        ("appearance.layout.side", "left"),
        ("appearance.layout.previewArrangement", "multi"),
        ("appearance.layout.multiPerPage", "9"),
        ("appearance.layout.infoOverlayAnchor", "topTrailing"),
        ("appearance.layout.infoOverlayHidden", "false"),
        ("appearance.viewer.sdrViewingTransform", "bt1886"),
        ("appearance.notifications.longJobs", "false"),
        ("appearance.viewer.surface", "8bit"),
    ]
    for key, value in parity_mutations:
        cli.call("settings", "set", key, value, without_workspace=True)

    # Confirm appearance.layout.side override propagates into view layout alongside split status trays.
    side_layout = cli.call("view", "layout", "--width", 800, "--height", 600)
    assert side_layout["side"] == "left" and side_layout["statusTrays"] == "split", side_layout
    assert set(side_layout["infoArea"].keys()) == {"identity", "scope", "applied", "mode", "progress", "recovery", "version"}

    after_render = root / "settings-parity-after.png"
    cli.call("view", "render", after_render, "--width", width, "--height", height)
    assert digest(before_render) == digest(after_render), "Settings mutations altered saved grade render output!"
    cli.call("settings", "reset", "--all", without_workspace=True)


def media_versions(cli, root):
    help_out = subprocess.run([cli.binary, "media", "versions", "--help"], capture_output=True, text=True, timeout=30)
    assert help_out.returncode == 0
    assert "--confirm" in help_out.stdout and "--reject-duplicates" in help_out.stdout and "--record-trim-moments" in help_out.stdout, help_out.stdout

    folder = root / "versions-shoot"
    folder.mkdir()
    keeper = folder / "01-keeper.mov"
    dup = folder / "02-duplicate.mov"
    trim = folder / "03-trim.mov"
    short_clip = folder / "04-too-short.mov"

    common_meta = [
        "-metadata", "date=2026-01-23T12:00:00-08:00",
        "-metadata", "make=Example",
        "-metadata", "model=CamPro",
    ]
    audio_expr = (
        "0.04+0.65*(exp(-pow((t-0.45)/0.08,2))+0.85*exp(-pow((t-1.25)/0.06,2))"
        "+exp(-pow((t-1.80)/0.10,2))+0.8*exp(-pow((t-2.45)/0.07,2)))"
        "*(sin(2*PI*330*t)+0.5*sin(2*PI*660*t))"
    )

    def gen_clip(dst, start, dur, meta):
        video_filter = f"color=c=black:s=64x36:r=30:d={dur},geq=r='mod(round((T+{start})*60)+20,255)':g='mod(round((3.0-(T+{start}))*60)+40,255)':b='mod(round((T+{start})*90)+10,255)'"
        expr = audio_expr.replace("t-", f"(t+{start})-").replace("*t", f"*(t+{start})")
        subprocess.run([
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", video_filter,
            "-f", "lavfi", "-i", f"aevalsrc='{expr}':s=48000:d={dur}",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
            *meta, str(dst),
        ], check=True, timeout=60)

    gen_clip(keeper, 0.0, 3.0, common_meta)
    gen_clip(dup, 0.0, 3.0, common_meta)
    gen_clip(trim, 1.0, 1.5, common_meta)
    gen_clip(short_clip, 0.0, 0.5, [
        "-metadata", "date=2026-01-23T12:05:00-08:00",
        "-metadata", "make=Example",
        "-metadata", "model=CamPro",
    ])
    # Make keeper strictly earlier in filesystem creation/mtime order if equal duration tie-breaks.
    os.utime(keeper, (1700000000, 1700000000))
    os.utime(dup, (1700000100, 1700000100))

    cli.call("workspace", "init")
    cli.call("media", "open", folder)

    # Lock-free metadata-only listing writes zero bytes to workspace/lock/cache.
    cache_dir = root / "isolated-cache"
    env_cache = {"LUTTY_ANALYSIS_CACHE_DIR": str(cache_dir)}
    lock_path = Path(str(cli.workspace) + ".lock")
    lock_path.unlink(missing_ok=True)
    ws_before = digest(cli.workspace)

    meta_only = cli.call("media", "versions", env_overrides=env_cache)
    assert len(meta_only["stacks"]) == 1, meta_only
    assert meta_only["stacks"][0]["evidence"] == "metadata-only"
    assert not lock_path.exists() and digest(cli.workspace) == ws_before
    assert not cache_dir.exists()

    # Lock-free --confirm confirms both duplicate and trim with range, still zero writes.
    confirmed = cli.call("media", "versions", "--confirm", env_overrides=env_cache)
    assert not lock_path.exists() and digest(cli.workspace) == ws_before
    assert not cache_dir.exists()
    stack = confirmed["stacks"][0]
    by_name = {Path(m["file"]).name: m for m in stack["members"]}
    assert by_name["02-duplicate.mov"]["relation"] == "duplicate", stack
    assert by_name["03-trim.mov"]["relation"] == "trim", stack
    rng = by_name["03-trim.mov"]["range"]
    assert abs(rng["start"] - 1.0) <= 0.25 and abs(rng["end"] - 2.5) <= 0.25, rng

    # Mutual exclusion check.
    cli.call("media", "versions", "--reject-duplicates", "--record-trim-moments",
             expected=("E_USAGE", 2), env_overrides=env_cache)

    # --reject-duplicates --dry-run does not mutate workspace.
    dry_reject = cli.call("media", "versions", "--reject-duplicates", "--dry-run", env_overrides=env_cache)
    assert dry_reject["dryRun"] is True and dry_reject["changedCount"] == 1, dry_reject
    assert digest(cli.workspace) == ws_before

    # --reject-duplicates mutates marks and records undoable media-scope history.
    applied_reject = cli.call("media", "versions", "--reject-duplicates", env_overrides=env_cache)
    assert applied_reject["dryRun"] is False and applied_reject["changedCount"] == 1, applied_reject
    listed_rejects = cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)
    assert [Path(item["path"]).name for item in listed_rejects["items"]] == ["02-duplicate.mov"], listed_rejects
    undone_mark = cli.call("history", "undo", "--scope", "media", env_overrides=env_cache)
    assert undone_mark["edits"][0]["command"] == "media versions", undone_mark
    assert cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)["count"] == 0
    cli.call("history", "redo", env_overrides=env_cache)
    assert cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)["count"] == 1

    # --record-trim-moments --dry-run does not mutate; live call commits .trim moment + deduplicates + undoes cleanly.
    ws_before_trim = digest(cli.workspace)
    dry_trim = cli.call("media", "versions", "--record-trim-moments", "--dry-run", env_overrides=env_cache)
    assert dry_trim["dryRun"] is True and dry_trim["addedMomentsCount"] == 1, dry_trim
    assert digest(cli.workspace) == ws_before_trim

    applied_trim = cli.call("media", "versions", "--record-trim-moments", env_overrides=env_cache)
    assert applied_trim["addedMomentsCount"] == 1, applied_trim
    moments = cli.call("media", "moments", "list", "--file", str(keeper), env_overrides=env_cache)["moments"]
    assert len(moments) == 1 and moments[0]["origin"] == "trim" and moments[0]["reasons"] == ["trim"], moments
    # Second call deduplicates cleanly.
    repeat_trim = cli.call("media", "versions", "--record-trim-moments", env_overrides=env_cache)
    assert repeat_trim["addedMomentsCount"] == 0, repeat_trim
    undone_trim = cli.call("history", "undo", "--scope", "timeline", env_overrides=env_cache)
    assert undone_trim["edits"][0]["command"] == "media versions", undone_trim
    assert cli.call("media", "moments", "list", "--file", str(keeper), env_overrides=env_cache)["moments"] == []

    # media list --flag too-short and --flag duplicate (including combined filters and lock-free accidental).
    too_short_items = cli.call("media", "list", "--flag", "too-short", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in too_short_items] == ["04-too-short.mov"], too_short_items
    dup_items = cli.call("media", "list", "--flag", "duplicate", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in dup_items] == ["02-duplicate.mov"], dup_items

    # Combined filters (`--mark reject --flag duplicate` and `--search ... --flag duplicate`) must still see the keeper.
    dup_rejected = cli.call("media", "list", "--mark", "reject", "--flag", "duplicate", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in dup_rejected] == ["02-duplicate.mov"], dup_rejected
    dup_searched = cli.call("media", "list", "--search", "duplicate", "--flag", "duplicate", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in dup_searched] == ["02-duplicate.mov"], dup_searched

    # --reject-duplicates respects existing non-reject marks unless --overwrite is passed.
    cli.call("media", "select", str(dup), env_overrides=env_cache)
    cli.call("media", "mark", "pick", env_overrides=env_cache)
    no_overwrite = cli.call("media", "versions", "--reject-duplicates", env_overrides=env_cache)
    assert no_overwrite["changedCount"] == 0, no_overwrite
    assert cli.call("media", "list", "--mark", "pick", env_overrides=env_cache)["count"] == 1
    with_overwrite = cli.call("media", "versions", "--reject-duplicates", "--overwrite", env_overrides=env_cache)
    assert with_overwrite["changedCount"] == 1 and with_overwrite["overwrite"] is True, with_overwrite
    assert [Path(i["path"]).name for i in cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)["items"]] == ["02-duplicate.mov"]

    # Lock-free `media list --flag accidental` runs without taking workspace.json.lock.
    lock_path.unlink(missing_ok=True)
    ws_before_accidental = digest(cli.workspace)
    accidental = cli.call("media", "list", "--flag", "accidental", env_overrides=env_cache)
    assert isinstance(accidental["items"], list)
    assert not lock_path.exists() and digest(cli.workspace) == ws_before_accidental

    # Scripts/media_versions.py inspection script runs cleanly against the folder.
    script_out = subprocess.run(
        [sys.executable, str(ROOT / "Scripts" / "media_versions.py"), "--cli", str(cli.binary), str(folder)],
        capture_output=True, text=True, timeout=60, env={**os.environ, **env_cache},
    )
    assert script_out.returncode == 0, script_out.stderr
    assert "01-keeper.mov" in script_out.stdout and "03-trim.mov" in script_out.stdout, script_out.stdout


def instagram_workflow(cli, root):
    import struct
    import zlib

    def write_png(path, width, height, rgb):
        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        row = b"\x00" + bytes(rgb) * width
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))

    # 1. Presets inventory
    presets = {p["id"]: p for p in cli.call("export", "presets", without_workspace=True)}
    for pid in ("instagram-feed", "instagram-portrait", "instagram-reel", "instagram-story"):
        assert pid in presets, pid
    portrait_meta = cli.call("export", "preset", "instagram-portrait", without_workspace=True)
    assert portrait_meta["width"] == 1080 and portrait_meta["height"] == 1440
    assert portrait_meta["still"] == ["jpg"] and portrait_meta["video"] == []
    reel_meta = cli.call("export", "preset", "instagram-reel", without_workspace=True)
    assert reel_meta["width"] == 1080 and reel_meta["height"] == 1920
    assert reel_meta["still"] == [] and reel_meta["video"] == ["mp4"] and 60 in reel_meta["fps"]

    # 2. Tiny generated still + clip
    media_dir = root / "ig-media"
    media_dir.mkdir()
    still = media_dir / "still.png"
    write_png(still, 64, 86, (180, 110, 70))
    clip = media_dir / "clip.mp4"
    subprocess.run(
        ["ffmpeg", "-y", "-f", "lavfi", "-i", "color=c=0x446699:s=64x114:r=30:d=1",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip)],
        check=True, capture_output=True,
    )
    cli.call("workspace", "init")
    cli.call("media", "add", still, clip)

    # 3. export plan preflight & export preflight
    cli.call("media", "select", still)
    still_plan = cli.call("export", "plan", root / "plan-out", "--preset", "instagram-portrait")
    assert still_plan["details"][0]["plan"]["width"] == 1080
    assert still_plan["details"][0]["plan"]["height"] == 1440
    assert isinstance(still_plan["details"][0]["plan"]["preflight"], list)

    blocked_reel = cli.call("export", "preflight", "--preset", "instagram-reel")
    assert blocked_reel["blockedCount"] == 1 and blocked_reel["items"][0]["blocked"] is True
    assert blocked_reel["skipped"] == [str(still)]

    cli.call("media", "select", clip)
    blocked_portrait = cli.call("export", "preflight", "--preset", "instagram-portrait")
    assert blocked_portrait["blockedCount"] == 1 and blocked_portrait["items"][0]["blocked"] is True

    hlg_plan = cli.call("export", "plan", root / "hlg-out", "--preset", "instagram-reel",
                        "--settings", json.dumps({"dynamicRange": "hlg", "codec": "hevc-10bit"}))
    assert hlg_plan["details"][0]["plan"]["codec"] == "hevc-10bit"
    assert hlg_plan["details"][0]["plan"]["dynamicRange"] == "hlg"

    # 1s clip triggers reel-duration-short warning in export preflight
    reel_preflight = cli.call("export", "preflight", "--preset", "instagram-reel")
    assert reel_preflight["blockedCount"] == 0 and reel_preflight["warningCount"] >= 1
    codes = {n["code"] for n in reel_preflight["items"][0]["preflight"]}
    assert "reel-duration-short" in codes

    # 4. Live-state safe-zone parity: safe-zone off vs instagram-reel never alters export run, export frame, or view render
    def decoded_first_frame_rgb(video_path):
        return subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(video_path), "-vframes", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
        )

    cli.call("view", "safe-zone", "off")
    cli.call("media", "select", still)
    portrait_off = cli.call("export", "run", root / "out-portrait-off", "--preset", "instagram-portrait")
    assert portrait_off["failures"] == 0 and len(portrait_off["jobs"]) == 1
    portrait_off_path = Path(portrait_off["jobs"][0]["output"])
    portrait_info = probe(portrait_off_path)
    assert portrait_info["width"] == 1080 and portrait_info["height"] == 1440
    render_off_path = root / "view-render-off.png"
    cli.call("view", "render", render_off_path)

    cli.call("media", "select", clip)
    reel_off = cli.call("export", "run", root / "out-reel-off", "--preset", "instagram-reel")
    assert reel_off["failures"] == 0 and len(reel_off["jobs"]) == 1
    reel_off_path = Path(reel_off["jobs"][0]["output"])
    reel_info = probe(reel_off_path)
    assert reel_info["width"] == 1080 and reel_info["height"] == 1920 and reel_info["codec_name"] == "h264"
    frame_off_path = root / "export-frame-off.png"
    cli.call("export", "frame", frame_off_path, "--time", "0.2")

    cli.call("view", "safe-zone", "instagram-reel", "--grid-crop", "on")
    cli.call("media", "select", still)
    portrait_on = cli.call("export", "run", root / "out-portrait-on", "--preset", "instagram-portrait")
    assert portrait_on["failures"] == 0 and len(portrait_on["jobs"]) == 1
    portrait_on_path = Path(portrait_on["jobs"][0]["output"])
    render_on_path = root / "view-render-on.png"
    cli.call("view", "render", render_on_path)

    cli.call("media", "select", clip)
    reel_on = cli.call("export", "run", root / "out-reel-on", "--preset", "instagram-reel")
    assert reel_on["failures"] == 0 and len(reel_on["jobs"]) == 1
    reel_on_path = Path(reel_on["jobs"][0]["output"])
    frame_on_path = root / "export-frame-on.png"
    cli.call("export", "frame", frame_on_path, "--time", "0.2")

    assert portrait_off_path.read_bytes() == portrait_on_path.read_bytes(), "Still export differed with safe-zone on"
    assert render_off_path.read_bytes() == render_on_path.read_bytes(), "view render differed with safe-zone on"
    assert frame_off_path.read_bytes() == frame_on_path.read_bytes(), "export frame differed with safe-zone on"
    reel_on_info = probe(reel_on_path)
    assert reel_on_info["width"] == reel_info["width"] and reel_on_info["height"] == reel_info["height"]
    assert decoded_first_frame_rgb(reel_off_path) == decoded_first_frame_rgb(reel_on_path), "Decoded video pixels differed with safe-zone on"

    story_run = cli.call("export", "run", root / "out-story", "--preset", "instagram-story")
    assert story_run["failures"] == 0 and len(story_run["jobs"]) == 1
    story_info = probe(Path(story_run["jobs"][0]["output"]))
    assert story_info["width"] == 1080 and story_info["height"] == 1920

    # Mixed-media scope with autoFit8MB=on succeeds cleanly without rejecting video
    mixed_fit = cli.call("export", "plan", root / "out-mixed-fit", "--preset", "instagram-feed",
                         "--scope", "filtered", "--settings", json.dumps({"autoFit8MB": "on"}))
    assert len(mixed_fit["details"]) == 2

    # 5. Safe-zone guides: view safe-zone, view layout, text list safeZoneOverlaps, ui action, Reset UI
    cli.call("view", "safe-zone", "instagram-reel", "--grid-crop", "on")
    layout = cli.call("view", "layout")
    assert layout["safeZoneGuide"] == "instagram-reel"
    assert layout["safeZoneResolved"] == "instagram-reel"
    assert layout["safeZoneActive"] is True
    assert layout["showReelGridCrop"] is True
    assert len(layout["safeRect"]) == 4 and len(layout["excludedRects"]) == 3 and len(layout["gridCropRect"]) == 4

    # instagram-grid-crop emits both gridCropRect and squareCropRect
    cli.call("view", "safe-zone", "instagram-grid-crop")
    grid_layout = cli.call("view", "layout")
    assert grid_layout["safeZoneResolved"] == "instagram-grid-crop"
    assert len(grid_layout["gridCropRect"]) == 4 and len(grid_layout["squareCropRect"]) == 4

    cli.call("view", "safe-zone", "follow-export-preset")
    follow_reel = cli.call("view", "layout", "--preset", "instagram-reel")
    assert follow_reel["safeZoneResolved"] == "instagram-reel" and follow_reel["safeZoneActive"] is True
    follow_yt = cli.call("view", "layout", "--preset", "youtube-1080p")
    assert follow_yt["safeZoneResolved"] == "off" and follow_yt["safeZoneActive"] is False
    # Invalid --preset fails with usage error
    cli.call("view", "layout", "--preset", "not-a-preset", expected=("E_USAGE", 2))

    cli.call("view", "safe-zone", "instagram-reel")
    cli.call("text", "add", "--content", "Bottom Caption", "--x", "0.5", "--y", "0.08")
    listed = cli.call("text", "list")
    assert "bottomBar" in listed["resolved"][0].get("safeZoneOverlaps", []), listed

    ui_set = cli.call("ui", "action", "safe-zone-guide", "--value", "instagram-story")["state"]
    assert ui_set["safeZoneGuide"] == "instagram-story"
    ui_reset = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "safe-zone-guide", "value": "instagram-reel"},
        {"action": "reset-ui", "value": None},
    ]))["state"]
    assert ui_reset["safeZoneGuide"] == "off"

    cli.call("view", "layout-reset")
    layout_reset = cli.call("view", "layout")
    assert layout_reset["safeZoneGuide"] == "off" and layout_reset["safeZoneActive"] is False


def adjustment_brushes(cli, root):
    def write_solid_png(path, width, height, rgb):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    folder = root / "brushes"
    folder.mkdir()
    first = folder / "01-plate.png"
    second = folder / "02-target.png"
    write_solid_png(first, 128, 72, (118, 114, 110))
    write_solid_png(second, 128, 72, (118, 114, 110))

    cli.call("workspace", "init")
    cli.call("media", "add", first, second, CHART)
    cli.call("media", "select", first)
    cli.call("grade", "auto", "off")

    # 1. style layers add-adjustment & style layers set with tonal RGB + brush strokes.
    added = cli.call(
        "style", "layers", "add-adjustment",
        "--name", "Face Lift",
        "--mask", "brush",
        "--strength", "0.85",
        "--adjustments", json.dumps({"exposure": 0.5, "rgb": {"shadows": {"red": 0.4}}}),
    )
    layer_id = added["layer"]["id"]
    assert added["layer"]["name"] == "Face Lift"
    assert added["layer"]["mask"] == "brush"
    assert abs(added["layer"]["adjustments"]["exposure"] - 0.5) < 1e-9
    assert abs(added["layer"]["adjustments"]["rgb"]["shadows"]["red"] - 0.4) < 1e-9

    # Reject vignette on adjustment layer.
    cli.call(
        "style", "layers", "set", layer_id,
        json.dumps({"adjustments": {"vignette": 0.3}}),
        expected=("E_USAGE", 2),
    )

    # Partial RGB update preserves shadows.red while setting highlights.blue and adding a stroke.
    updated = cli.call(
        "style", "layers", "set", layer_id,
        json.dumps({
            "adjustments": {"rgb": {"highlights": {"blue": -0.25}}},
            "strokes": [{"points": [{"x": 0.25, "y": 0.25}], "radius": 0.22, "hardness": 1.0, "erases": False}],
        }),
    )
    assert abs(updated["layer"]["adjustments"]["rgb"]["shadows"]["red"] - 0.4) < 1e-9
    assert abs(updated["layer"]["adjustments"]["rgb"]["highlights"]["blue"] + 0.25) < 1e-9
    assert len(updated["layer"]["strokes"]) == 1

    # 2. Preview vs Export parity inside and outside partial brush mask.
    viewer_png = root / "brush-viewer.png"
    cli.call("view", "render", viewer_png, "--width", 128, "--height", 72)
    export_dir = root / "brush-export"
    exported = cli.call(
        "export", "run", export_dir, "--preset", "custom",
        "--settings", json.dumps({"format": "png"}),
    )
    job = exported["jobs"][0]
    assert job["status"] == "done", job
    export_png = Path(job["output"])
    viewer_pixels = decode_rgba_pixels(viewer_png, 128, 72)
    export_pixels = decode_rgba_pixels(export_png, 128, 72)
    max_diff = max(abs(a - b) for a, b in zip(viewer_pixels, export_pixels))
    assert max_diff <= 3, f"viewer and export differ by {max_diff}/255"

    # Inside stroke (bottom-left -> y=54 in top-down PNG) is visibly brighter than outside (top-right -> y=18).
    def px(buf, x, y):
        off = (y * 128 + x) * 4
        return buf[off], buf[off + 1], buf[off + 2]
    inside_r = px(viewer_pixels, 32, 54)[0]
    outside_r = px(viewer_pixels, 96, 18)[0]
    assert abs(outside_r - 118) <= 2, outside_r
    assert inside_r >= outside_r + 18, (inside_r, outside_r)

    # 3. style layers move-adjustments --fill + history undo/redo restoring global picture + stack + look.
    cli.call("media", "select", second)
    cli.call("grade", "auto", "off")
    cli.call("look", "select", "warm", "--strength", "0.6")
    cli.call("picture", "set", json.dumps({
        "exposure": 0.4,
        "contrast": 0.2,
        "vignette": 0.25,
        "rgb": {"shadows": {"red": 0.35}},
    }))
    moved = cli.call("style", "layers", "move-adjustments", "--fill", "--name", "Moved Glow")
    assert set(moved["moved"]) == {"exposure", "contrast", "rgb"}, moved
    assert moved["keptGlobal"] == ["vignette"], moved
    assert moved["layers"][0]["name"] == "Moved Glow"
    assert moved["layers"][0]["mask"] == "inverseBrush"
    assert moved["layers"][1]["styleKey"] == "warm"
    assert abs(moved["picture"]["exposure"]) < 1e-9
    assert abs(moved["picture"]["vignette"] - 0.25) < 1e-9

    # Single-step undo restores global picture, stack, and legacy look; redo brings move back.
    cli.call("history", "undo")
    after_undo = cli.call("grade", "show")
    assert after_undo["look"] == "warm" and abs(after_undo["strength"] - 0.6) < 1e-9
    assert abs(after_undo["picture"]["exposure"] - 0.4) < 1e-9
    assert abs(after_undo["picture"]["rgb"]["shadows"]["red"] - 0.35) < 1e-9
    assert not after_undo.get("styleLayers"), after_undo

    cli.call("history", "redo")
    after_redo = cli.call("grade", "show")
    assert after_redo.get("look") is None
    assert len(after_redo["styleLayers"]) == 2
    assert after_redo["styleLayers"][0]["name"] == "Moved Glow"

    # 4. style custom save / list / apply / delete & independence after delete.
    saved = cli.call("style", "custom", "save", "Warm Lift", "--layer", layer_id, "--file", first)
    custom_id = saved["style"]["id"]
    assert saved["style"]["name"] == "Warm Lift"
    assert abs(saved["style"]["adjustments"]["exposure"] - 0.5) < 1e-9
    assert abs(saved["style"]["adjustments"]["rgb"]["shadows"]["red"] - 0.4) < 1e-9

    listed = cli.call("style", "custom", "list")
    assert [s["id"] for s in listed["styles"]] == [custom_id]

    applied = cli.call("style", "custom", "apply", "Warm Lift", "--mode", "brush", "--file", second)
    applied_layer_id = applied["layer"]["id"]
    assert applied["layer"]["mask"] == "brush" and applied["layer"]["strokes"] == []
    assert abs(applied["layer"]["adjustments"]["exposure"] - 0.5) < 1e-9

    cli.call("style", "custom", "delete", custom_id)
    assert cli.call("style", "custom", "list")["styles"] == []
    still_there = cli.call("style", "layers", "list", "--file", second)["layers"]
    matching = [l for l in still_there if l["id"] == applied_layer_id]
    assert len(matching) == 1 and abs(matching[0]["adjustments"]["exposure"] - 0.5) < 1e-9

    # 5. edit recipe with partial rgb & null reset.
    cli.call("edit", "recipe", json.dumps({"picture": {"rgb": {"midtones": {"green": 0.2}}}}))
    pic = cli.call("picture", "show")["picture"]
    assert abs(pic["rgb"]["midtones"]["green"] - 0.2) < 1e-9
    cli.call("edit", "recipe", json.dumps({"picture": {"rgb": None}}))
    pic_reset = cli.call("picture", "show")["picture"]
    assert "rgb" not in pic_reset

    # 6. Automation v12 workflow replay with adjustment layer & tonal RGB.
    wf_layer_id = str(uuid4()).upper()
    workflow = {
        "id": str(uuid4()),
        "version": 12,
        "name": "Tonal Brush Workflow",
        "steps": [
            {
                "id": str(uuid4()),
                "title": "Apply Tonal RGB and Brush",
                "dependencyNames": {},
                "picture": {"rgb.highlights.red": -0.3},
                "styles": {
                    "upserts": [{
                        "id": wf_layer_id,
                        "name": "Auto Brush",
                        "strength": 0.75,
                        "enabled": True,
                        "mask": "whole",
                        "strokes": [],
                        "adjustments": {
                            "exposure": 0.35, "contrast": 0, "brilliance": 0, "blackPoint": 0,
                            "saturation": 0, "vibrance": 0, "highlights": 0, "shadows": 0,
                            "warmth": 0, "tint": 0, "definition": 0, "noiseReduction": 0,
                            "sharpness": 0, "vignette": 0,
                            "rgb": {"shadows": {"red": 0.25, "green": 0, "blue": 0}},
                        },
                    }],
                    "removes": [],
                },
            }
        ],
    }
    wf_path = root / "tonal-brush.luttyworkflow.json"
    wf_path.write_text(json.dumps(workflow))
    cli.call("automation", "validate", wf_path)
    cli.call("automation", "apply", wf_path, "--file", second)
    replayed = cli.call("grade", "show", "--file", second)
    assert abs(replayed["picture"]["rgb"]["highlights"]["red"] + 0.3) < 1e-9
    wf_layers = [l for l in replayed["styleLayers"] if l["id"] == wf_layer_id]
    assert len(wf_layers) == 1 and abs(wf_layers[0]["adjustments"]["exposure"] - 0.35) < 1e-9

    # 7. view selector hidden/strip preserves selection and nonzero video playhead.
    cli.call("media", "select", CHART)
    cli.call("transport", "seek", "0.5")
    cli.call("view", "selector", "hidden")
    hidden_status = cli.call("workspace", "status")
    assert hidden_status["current"] == str(CHART.resolve())
    assert abs(hidden_status["transport"]["time"] - 0.5) < 1e-6
    cli.call("view", "selector", "strip")
    strip_status = cli.call("workspace", "status")
    assert strip_status["current"] == str(CHART.resolve())
    assert abs(strip_status["transport"]["time"] - 0.5) < 1e-6

    # 8. --controls valid & invalid subsets (non-commuting, coupled stage-3 splits) and rendersScene (slog3-cine).
    third = folder / "03-controls.png"
    write_solid_png(third, 128, 72, (118, 114, 110))
    cli.call("media", "add", third)
    cli.call("media", "select", third)
    cli.call("grade", "auto", "off")
    cli.call("picture", "set", json.dumps({
        "exposure": 0.4,
        "highlights": -0.3,
        "shadows": 0.25,
        "contrast": 0.2,
        "saturation": 0.15,
    }))
    # Non-commuting subset (exposure runs before contrast) -> rejected.
    cli.call("style", "layers", "move-adjustments", "--controls", "exposure", expected=("E_OPERATION", 1))
    # Coupled stage-3 split (highlights without shadows) -> rejected.
    cli.call("style", "layers", "move-adjustments", "--controls", "highlights,contrast,saturation", expected=("E_OPERATION", 1))
    # Valid tail subset (saturation only) -> succeeds.
    tail_moved = cli.call("style", "layers", "move-adjustments", "--controls", "saturation", "--name", "Sat Only")
    assert tail_moved["moved"] == ["saturation"], tail_moved
    assert set(tail_moved["keptGlobal"]) == {"exposure", "highlights", "shadows", "contrast"}, tail_moved

    # rendersScene (slog3-cine) keeps 6 scene controls global and moves post-render controls.
    cli.call("media", "select", CHART)
    cli.call("grade", "auto", "off")
    cli.call("grade", "input", "slog3-cine")
    cli.call("picture", "set", json.dumps({
        "exposure": 0.3, "warmth": 0.2, "tint": -0.1, "contrast": 0.2, "highlights": -0.2, "shadows": 0.2,
        "brilliance": 0.25, "saturation": 0.15,
    }))
    slog_moved = cli.call("style", "layers", "move-adjustments", "--fill")
    assert set(slog_moved["moved"]) == {"brilliance", "saturation"}, slog_moved
    assert set(slog_moved["keptGlobal"]) == {"exposure", "warmth", "tint", "contrast", "highlights", "shadows"}, slog_moved

    # 9. style custom save neutral rejection, case-insensitive in-place update, rename, and all apply modes.
    neutral_still = folder / "04-neutral.png"
    write_solid_png(neutral_still, 64, 36, (120, 120, 120))
    cli.call("media", "add", neutral_still)
    cli.call("media", "select", neutral_still)
    cli.call("grade", "auto", "off")
    cli.call("style", "custom", "save", "Neutral Reject", expected=("E_USAGE", 2))

    cli.call("picture", "set", json.dumps({"exposure": 0.3, "rgb": {"shadows": {"red": 0.2}}}))
    first_save = cli.call("style", "custom", "save", "Golden Hour")
    saved_id = first_save["style"]["id"]
    saved_created = first_save["style"]["createdAt"]
    cli.call("picture", "set", json.dumps({"exposure": 0.6}))
    # Case-insensitive duplicate updates in place, preserving id and createdAt.
    updated_save = cli.call("style", "custom", "save", "golden hour")
    assert updated_save["style"]["id"] == saved_id
    assert updated_save["style"]["createdAt"] == saved_created
    assert updated_save["style"]["name"] == "golden hour"
    assert abs(updated_save["style"]["adjustments"]["exposure"] - 0.6) < 1e-9
    assert len(updated_save["styles"]) == 1

    # Save a second custom style to test duplicate-name rename rejection.
    cli.call("picture", "set", json.dumps({"contrast": 0.25}))
    cli.call("style", "custom", "save", "Crisp")
    cli.call("style", "custom", "rename", "GOLDEN HOUR", "crisp", expected=("E_OPERATION", 1))
    renamed = cli.call("style", "custom", "rename", "GOLDEN HOUR", "Sunset Lift")
    assert renamed["style"]["id"] == saved_id and renamed["style"]["name"] == "Sunset Lift"

    # Apply modes: only, stack, brush-out (and verify rename/delete leaves applied layers intact).
    only_applied = cli.call("style", "custom", "apply", "sunset lift", "--mode", "only")
    assert len(only_applied["layers"]) == 1 and only_applied["layer"]["mask"] == "whole"
    stack_applied = cli.call("style", "custom", "apply", "Crisp", "--mode", "stack")
    assert len(stack_applied["layers"]) == 2 and stack_applied["layer"]["mask"] == "whole"
    brush_out_applied = cli.call("style", "custom", "apply", "Sunset Lift", "--mode", "brush-out")
    assert len(brush_out_applied["layers"]) == 3 and brush_out_applied["layer"]["mask"] == "inverseBrush"

    # 10. Out-of-range/bool/string/unknown-key tonal RGB & scalar rejection, hybrid layer rejection, add-adjustment undo/redo.
    cli.call("picture", "set", json.dumps({"exposure": 5.5}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"contrast": -1.5}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"definition": -0.2}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"rgb": {"shadows": {"red": 1.5}}}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"rgb": {"shadows": {"red": True}}}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"rgb": {"shadows": {"red": "0.2"}}}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"rgb": {"unknown": {"red": 0.1}}}), expected=("E_USAGE", 2))
    cli.call("picture", "set", json.dumps({"rgb": {"all": {"cyan": 0.1}}}), expected=("E_USAGE", 2))
    cli.call(
        "style", "layers", "add-adjustment",
        "--adjustments", json.dumps({"exposure": 6.0}),
        expected=("E_USAGE", 2),
    )

    # Hybrid layer rejection: LUT layer cannot receive adjustments; adjustment layer cannot receive styleKey or texture.
    lut_added = cli.call("style", "layers", "add", "warm")
    lut_layer_id = lut_added["layer"]["id"]
    cli.call(
        "style", "layers", "set", lut_layer_id,
        json.dumps({"adjustments": {"exposure": 0.2}}),
        expected=("E_USAGE", 2),
    )
    adj_added = cli.call(
        "style", "layers", "add-adjustment",
        "--name", "Undoable Adj",
        "--adjustments", json.dumps({"exposure": 0.3}),
    )
    adj_layer_id = adj_added["layer"]["id"]
    cli.call(
        "style", "layers", "set", adj_layer_id,
        json.dumps({"styleKey": "warm"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "style", "layers", "set", adj_layer_id,
        json.dumps({"texture": {"glow": 0.3}}),
        expected=("E_USAGE", 2),
    )

    # add-adjustment undo/redo.
    cli.call("history", "undo")
    after_adj_undo = cli.call("style", "layers", "list")["layers"]
    assert all(l["id"] != adj_layer_id for l in after_adj_undo)
    cli.call("history", "redo")
    after_adj_redo = cli.call("style", "layers", "list")["layers"]
    assert any(l["id"] == adj_layer_id for l in after_adj_redo)


def updates_cli(cli, root):
    cli.call("workspace", "init")
    assert cli.call("view", "page", "updates")["page"] == "updates"
    assert cli.call("view", "page", "changelog")["page"] == "updates"

    palette = cli.call("palette", "search", "changelog", without_workspace=True)
    assert any(entry["id"] == "tab:updates" and entry["kind"] == "tab" for entry in palette), palette

    listing = cli.call("updates", "list", without_workspace=True)
    releases = listing["releases"]
    assert releases and any(r["version"] == "v1.0.0-rc1" for r in releases), releases

    latest = cli.call("updates", "show", "latest", without_workspace=True)
    assert latest["version"] == "v1.0.0-rc1" and not latest["isUnreleased"]
    assert len(latest["changes"]) == next(r["changeCount"] for r in releases if r["version"] == "v1.0.0-rc1")

    explicit = cli.call("updates", "show", "1.0.0-rc1", without_workspace=True)
    assert explicit == latest

    cli.call("updates", "show", "v99.0.0", without_workspace=True, expected=("E_USAGE", 2))

def instagram_carousel(cli, root):
    import fcntl
    import hashlib
    import struct
    import time
    import zlib

    def write_png(path, width, height, rgb):
        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        row = b"\x00" + bytes(rgb) * width
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))

    def workspace_digest():
        return hashlib.sha256(cli.workspace.read_bytes()).hexdigest()

    media_dir = root / "carousel-media"
    media_dir.mkdir()
    wide_still = media_dir / "pano.png"
    write_png(wide_still, 192, 80, (120, 150, 190))
    land_still = media_dir / "land.png"
    write_png(land_still, 64, 36, (40, 100, 170))
    port_clip = media_dir / "port.mp4"
    subprocess.run(
        ["ffmpeg", "-y", "-f", "lavfi", "-i", "color=c=0xaa5533:s=36x64:r=30:d=1",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", str(port_clip)],
        check=True, capture_output=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", wide_still, land_still, port_clip)
    cli.call("media", "select", wide_still)

    # 1. export plan with settings JSON and with --carousel-slides / --carousel-align
    plan_json = cli.call(
        "export", "plan", root / "plan-split-json",
        "--preset", "instagram-feed",
        "--settings", json.dumps({"carouselSlides": "3", "carouselAlign": "0"}),
    )
    assert plan_json["carouselSplit"]["slideCount"] == 3
    assert plan_json["carouselSplit"]["stripWidth"] == 3240
    assert plan_json["carouselSplit"]["stripHeight"] == 1350
    assert len(plan_json["carouselSplit"]["outputs"]) == 3
    assert Path(plan_json["outputs"][0]).name.startswith("01_")
    assert Path(plan_json["outputs"][2]).name.startswith("03_")

    plan_flags = cli.call(
        "export", "plan", root / "plan-split-flags",
        "--preset", "instagram-feed",
        "--carousel-slides", "3",
        "--carousel-align", "-0.5",
    )
    assert plan_flags["carouselSplit"]["slideCount"] == 3
    assert abs(plan_flags["carouselSplit"]["alignment"] - (-0.5)) < 1e-6

    # 2. export split --dry-run (zero workspace mutation)
    before_split_dry = workspace_digest()
    split_dry = cli.call(
        "export", "split", root / "split-dry",
        "--preset", "instagram-feed",
        "--slides", "3",
        "--align", "0",
        "--dry-run",
    )
    assert workspace_digest() == before_split_dry, "export split --dry-run mutated workspace"
    assert not (root / "split-dry").exists()
    assert split_dry["carouselSplit"]["slideCount"] == 3
    assert len(split_dry["outputs"]) == 3

    # 3. export split on wide still (4:5 3 slides + 3:4 2 slides)
    split_feed = cli.call(
        "export", "split", root / "split-feed",
        "--preset", "instagram-feed",
        "--slides", "3",
    )
    assert split_feed["failures"] == 0
    assert len(split_feed["outputs"]) == 3
    for out in split_feed["outputs"]:
        p = Path(out)
        assert p.is_file(), out
        info = probe(p)
        assert info["width"] == 1080 and info["height"] == 1350, info

    split_portrait = cli.call(
        "export", "split", root / "split-portrait",
        "--preset", "instagram-portrait",
        "--slides", "2",
    )
    assert split_portrait["failures"] == 0
    assert len(split_portrait["outputs"]) == 2
    for out in split_portrait["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1440, info

    # 4. export preview with --carousel-slides 3 verifies 3240×1350 unified strip
    preview_strip = root / "strip-preview.png"
    prev = cli.call("export", "preview", preview_strip, "--preset", "instagram-feed", "--carousel-slides", "3")
    assert prev["width"] == 3240 and prev["height"] == 1350, prev
    assert probe(preview_strip)["width"] == 3240 and probe(preview_strip)["height"] == 1350

    # 5. export carousel --dry-run (zero mutation) & live export carousel on mixed still + clip
    cli.call("media", "select", land_still, port_clip)
    before_carousel_dry = workspace_digest()
    carousel_dry = cli.call(
        "export", "carousel", root / "carousel-dry",
        "--scope", "selection",
        "--frame", "4:5",
        "--aspect", "keep",
        "--fill", "matte",
        "--matte-width", "0.06",
        "--matte-color", "ffffff",
        "--dry-run",
    )
    assert workspace_digest() == before_carousel_dry, "export carousel --dry-run mutated workspace"
    assert not (root / "carousel-dry").exists()
    assert carousel_dry["frame"] == "4:5" and carousel_dry["preset"] == "instagram-feed"
    assert len(carousel_dry["outputs"]) == 2
    assert Path(carousel_dry["outputs"][0]).name == "01_land.jpg"
    assert Path(carousel_dry["outputs"][1]).name == "02_port.mp4"

    carousel_4x5 = cli.call(
        "export", "carousel", root / "carousel-4x5",
        "--scope", "selection",
        "--frame", "4:5",
        "--aspect", "keep",
        "--fill", "matte",
        "--matte-width", "0.06",
        "--matte-color", "ffffff",
    )
    assert carousel_4x5["failures"] == 0 and len(carousel_4x5["outputs"]) == 2
    for out in carousel_4x5["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1350, info

    # 1:1 Square -> 1080×1080
    carousel_1x1 = cli.call(
        "export", "carousel", root / "carousel-1x1",
        "--scope", "selection",
        "--frame", "1:1",
    )
    assert carousel_1x1["failures"] == 0 and len(carousel_1x1["outputs"]) == 2
    for out in carousel_1x1["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1080, info

    # 3:4 skips video and triggers 1-item carousel-too-few warning
    carousel_3x4 = cli.call(
        "export", "carousel", root / "carousel-3x4",
        "--scope", "selection",
        "--frame", "3:4",
        "--dry-run",
    )
    assert len(carousel_3x4["outputs"]) == 1
    assert len(carousel_3x4["skipped"]) == 1
    assert any(n["code"] == "carousel-too-few" for n in carousel_3x4["preflight"])

    # 6. export batch --carousel + Automation workflow replay leaving decisions and history untouched
    workflow_file = root / "carousel-workflow.json"
    workflow_file.write_text(json.dumps({
        "version": 1,
        "id": "00000000-0000-0000-0000-000000000085",
        "name": "Carousel Exposure Boost",
        "steps": [{
            "id": "00000000-0000-0000-0000-000000000086",
            "title": "Boost Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.5},
        }],
    }))
    decisions_before = cli.call("workspace", "status")["decisions"]
    history_before = cli.call("history", "list")

    batch_carousel = cli.call(
        "export", "batch", root / "batch-carousel",
        "--scope", "selection",
        "--carousel",
        "--carousel-frame", "4:5",
        "--workflow-file", workflow_file,
    )
    assert batch_carousel["failures"] == 0 and len(batch_carousel["outputs"]) == 2
    assert batch_carousel["workflow"]["name"] == "Carousel Exposure Boost"
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before

    wf_carousel = cli.call(
        "export", "carousel", root / "wf-carousel",
        "--scope", "selection",
        "--frame", "4:5",
        "--workflow-file", workflow_file,
    )
    assert wf_carousel["failures"] == 0 and len(wf_carousel["outputs"]) == 2
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before

    # Pixel-verify that the workflow exposure boost actually brightened the exported carousel still.
    def center_luma(path, width, height):
        raw = decode_rgba_pixels(path, width, height)
        idx = ((height // 2) * width + (width // 2)) * 4
        return 0.2126 * raw[idx] + 0.7152 * raw[idx + 1] + 0.0722 * raw[idx + 2]

    base_luma = center_luma(Path(carousel_4x5["outputs"][0]), 1080, 1350)
    boosted_luma = center_luma(Path(wf_carousel["outputs"][0]), 1080, 1350)
    assert boosted_luma > base_luma + 15.0, (base_luma, boosted_luma)

    # 7. --recipe / --recipe-file non-mutating replay on export carousel
    recipe_payload = json.dumps({"picture": {"exposure": 0.6}})
    recipe_file = root / "carousel-recipe.json"
    recipe_file.write_text(recipe_payload)
    recipe_inline = cli.call(
        "export", "carousel", root / "recipe-inline-carousel",
        "--scope", "selection",
        "--frame", "4:5",
        "--recipe", recipe_payload,
    )
    assert recipe_inline["failures"] == 0 and len(recipe_inline["outputs"]) == 2
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before
    assert center_luma(Path(recipe_inline["outputs"][0]), 1080, 1350) > base_luma + 15.0

    recipe_from_file = cli.call(
        "export", "carousel", root / "recipe-file-carousel",
        "--scope", "selection",
        "--frame", "4:5",
        "--recipe-file", recipe_file,
    )
    assert recipe_from_file["failures"] == 0 and len(recipe_from_file["outputs"]) == 2
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before
    assert center_luma(Path(recipe_from_file["outputs"][0]), 1080, 1350) > base_luma + 15.0

    # 8. export carousel 1:1 + autoFit8MB and explicit CLI flag precedence over --settings
    square_autofit = cli.call(
        "export", "carousel", root / "carousel-1x1-autofit",
        "--scope", "selection",
        "--frame", "1:1",
        "--fill", "matte",
        "--matte-width", "0.06",
        "--matte-color", "ffffff",
        "--settings", json.dumps({"autoFit8MB": "on", "fill": "color"}),
    )
    assert square_autofit["failures"] == 0 and len(square_autofit["outputs"]) == 2
    assert not square_autofit["skipped"], square_autofit["skipped"]
    for out in square_autofit["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1080, info
    # Verify --fill matte beat --settings '{"fill":"color"}': corner pixel must be white matte.
    sq_still_rgba = decode_rgba_pixels(Path(square_autofit["outputs"][0]), 1080, 1080)
    corner = (2 * 1080 + 2) * 4
    assert sq_still_rgba[corner] > 240 and sq_still_rgba[corner + 1] > 240 and sq_still_rgba[corner + 2] > 240, sq_still_rgba[corner:corner + 4]

    # 9. Lock-free export split --dry-run and export carousel --dry-run while holding exclusive flock on workspace.json.lock
    cli.call("media", "select", wide_still)
    lock_path = Path(str(cli.workspace) + ".lock")
    with lock_path.open("a+b") as lock_handle:
        fcntl.flock(lock_handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            locked_split = cli.call(
                "export", "split", root / "locked-split-dry",
                "--preset", "instagram-feed", "--slides", "3", "--dry-run",
            )
            assert locked_split["carouselSplit"]["slideCount"] == 3
            locked_carousel = cli.call(
                "export", "carousel", root / "locked-carousel-dry",
                "--scope", "all", "--frame", "4:5", "--dry-run",
            )
            assert len(locked_carousel["outputs"]) == 3
        finally:
            fcntl.flock(lock_handle, fcntl.LOCK_UN)

    # 10. export run --carousel-slides 3
    run_split = cli.call(
        "export", "run", root / "run-split",
        "--preset", "instagram-feed",
        "--carousel-slides", "3",
    )
    assert run_split["failures"] == 0 and len(run_split["outputs"]) == 3
    for out in run_split["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1350, info

    # 11. export split --enqueue + export cancel + export retry + export wait (retry stays inside DIRECTORY)
    def wait_for_worker_idle(timeout=5.0):
        wlock = Path(str(cli.workspace) + ".export-worker.lock")
        if not wlock.exists():
            return
        deadline = time.monotonic() + timeout
        while True:
            with wlock.open("r+b") as fh:
                try:
                    fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise AssertionError("export worker did not release its lock in time")
                    time.sleep(0.02)
                else:
                    fcntl.flock(fh, fcntl.LOCK_UN)
                    return

    wait_for_worker_idle()
    retry_dir = root / "split-retry-dir"
    worker_lock_path = Path(str(cli.workspace) + ".export-worker.lock")
    with worker_lock_path.open("a+b") as worker_handle:
        fcntl.flock(worker_handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            enqueued = cli.call(
                "export", "split", retry_dir,
                "--preset", "instagram-feed", "--slides", "3", "--enqueue",
            )
            job_id = enqueued["jobs"][0]["id"]
            cancelled = cli.call("export", "cancel", job_id)
            assert cancelled["status"] == "cancelled", cancelled
            assert not list(retry_dir.glob("*.jpg"))
        finally:
            fcntl.flock(worker_handle, fcntl.LOCK_UN)

    retried = cli.call("export", "retry", job_id)
    assert retried["id"] != job_id
    retried_outputs = retried["carouselSplitOutputs"]
    assert len(retried_outputs) == 3
    for out in retried_outputs:
        assert Path(out).resolve().parent == retry_dir.resolve(), out
    assert not (root / "split-retry-dir-1").exists()
    waited = cli.call("export", "wait", retried["id"])
    assert waited["status"] == "done", waited
    for out in retried_outputs:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1350, info
    assert not (root / "split-retry-dir-1").exists()

    # 12. Validation rejections: invalid carouselSlides in export split, carouselSlides in export carousel,
    # and prototype + --carousel-slides in export plan / run / preview.
    cli.call(
        "export", "split", root / "bad-split",
        "--preset", "instagram-feed",
        "--settings", json.dumps({"carouselSlides": "9"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "carousel", root / "bad-carousel",
        "--scope", "all",
        "--settings", json.dumps({"carouselSlides": "3"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "carousel", root / "bad-autofit",
        "--scope", "all",
        "--settings", json.dumps({"autoFit8MB": "maybe"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "plan", root / "bad-proto-plan",
        "--preset", "prototype",
        "--carousel-slides", "3",
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "preview", root / "bad-proto-preview.png",
        "--preset", "prototype",
        "--carousel-slides", "3",
        expected=("E_USAGE", 2),
    )


def export_sets(cli, root):
    def write_png(path, width, height, rgb):
        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        row = b"\x00" + bytes(rgb) * width
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))

    def sample_center_rgb(media_path):
        info = probe(media_path)
        w, h = info["width"], info["height"]
        raw = subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(media_path), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
            timeout=20,
        )
        idx = ((h // 2) * w + (w // 2)) * 3
        return raw[idx], raw[idx + 1], raw[idx + 2]

    # 1. Workspace-free export sets management & validation
    listed = cli.call("export", "sets", "list", without_workspace=True)
    names = [entry["name"] for entry in listed["sets"]]
    assert "Video + Vertical + Poster" in names and "Social Photo Pack" in names, listed

    shown = cli.call("export", "sets", "show", "Video + Vertical + Poster", without_workspace=True)
    assert shown["isBuiltIn"] is True
    assert [m["preset"] for m in shown["members"]] == ["youtube-1080p", "instagram-reel", "poster-frame"], shown

    saved = cli.call(
        "export", "sets", "save", "Delivery Trio",
        "--preset", "youtube-1080p",
        "--preset", "instagram-reel",
        "--preset", "poster-frame",
        without_workspace=True,
    )
    assert saved["name"] == "Delivery Trio" and saved["isBuiltIn"] is False
    assert [m["preset"] for m in saved["members"]] == ["youtube-1080p", "instagram-reel", "poster-frame"]

    # Updating an existing user set preserves ID and persists --aspect, --location, --settings
    updated = cli.call(
        "export", "sets", "save", "Delivery Trio",
        "--preset", "poster-frame",
        "--aspect", "keep",
        "--location", "include",
        "--settings", json.dumps({"format": "png", "longEdge": 1280}),
        without_workspace=True,
    )
    assert updated["id"] == saved["id"], updated
    assert updated["members"][0]["aspect"] == "keep" and updated["members"][0]["location"] == "include", updated
    assert updated["members"][0]["settings"] == {"format": "png", "longEdge": 1280}, updated

    # Validation errors: unknown set, invalid/prototype preset, non-scalar/mismatched settings, removing/overwriting built-in
    cli.call("export", "sets", "show", "Does Not Exist", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "remove", "Does Not Exist", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "save", "Bad", "--preset", "not-a-preset", without_workspace=True, expected=("E_USAGE", 2))
    cli.call("export", "sets", "save", "BadProto", "--preset", "prototype", without_workspace=True, expected=("E_USAGE", 2))
    cli.call(
        "export", "sets", "save", "BadScalarArray",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": ["png"]}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "sets", "save", "BadScalarNull",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": None}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "sets", "save", "BadScalarObject",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": {"nested": True}}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "sets", "save", "BadMismatch",
        "--preset", "youtube-1080p",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": "png"}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call("export", "sets", "save", "Video + Vertical + Poster", "--preset", "poster-frame", without_workspace=True, expected=("E_USAGE", 2))
    cli.call("export", "sets", "remove", "Video + Vertical + Poster", without_workspace=True, expected=("E_USAGE", 2))

    removed = cli.call("export", "sets", "remove", "Delivery Trio", without_workspace=True)
    assert removed["removed"]["name"] == "Delivery Trio"
    assert "Delivery Trio" not in [s["name"] for s in cli.call("export", "sets", "list", without_workspace=True)["sets"]]

    # 2. Synthetic 3-color clip (top-left green, bottom-left red, right blue) + synthetic stills
    media_dir = root / "media"
    media_dir.mkdir()
    clip = media_dir / "three_color.mp4"
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "color=c=0x22DD33:s=64x36:r=24:d=1",
            "-f", "lavfi", "-i", "color=c=0xEE2222:s=64x36:r=24:d=1",
            "-f", "lavfi", "-i", "color=c=0x2233EE:s=64x72:r=24:d=1",
            "-filter_complex", "[0:v][1:v]vstack=inputs=2[left];[left][2:v]hstack=inputs=2",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip),
        ],
        check=True, capture_output=True,
    )
    still = media_dir / "photo.png"
    still2 = media_dir / "photo2.png"
    write_png(still, 80, 60, (120, 170, 90))
    write_png(still2, 80, 60, (90, 130, 200))

    cli.call("workspace", "init")
    cli.call("media", "add", clip, still, still2)
    cli.call("media", "select", clip)

    # Conflict between --set and --preset, prototype in multi-preset, and duplicate non-repeatable flags fail cleanly
    cli.call("export", "plan", "--set", "Video + Vertical + Poster", "--preset", "poster-frame", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--preset", "prototype", "--preset", "poster-frame", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--set", "Video + Vertical + Poster", "--set", "Social Photo Pack", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--aspect", "keep", "--aspect", "set", expected=("E_USAGE", 2))
    cli.call("export", "preflight", "--preset", "poster-frame", "--preset", "youtube-1080p", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--set", "No Such Set", expected=("E_EXPORT", 1))

    # Save distinct 16:9 (top-left green) and 9:16 (right blue) cropVariants, plus bottom-left current crop (red fallback)
    cli.call("picture", "crop", "--rect", "0.0,0.5,0.5,0.5")
    cli.call("picture", "variant", "save", "16:9")
    cli.call("picture", "crop", "--rect", "0.65,0.0,0.3164,1.0")
    cli.call("picture", "variant", "save", "9:16")
    cli.call("picture", "crop", "--aspect", "original", "--rect", "0.0,0.0,0.5,0.5")

    # 3. Plan & Run 3-output set on clip
    out_set = root / "out-set"
    plan = cli.call("export", "plan", out_set, "--set", "Video + Vertical + Poster")
    assert plan["set"] == "Video + Vertical + Poster", plan
    assert plan["group"]["total"] == 3 and len(plan["jobs"]) == 3 and len(plan["details"]) == 3, plan

    run = cli.call("export", "run", out_set, "--set", "Video + Vertical + Poster")
    assert run["failures"] == 0 and run["set"] == "Video + Vertical + Poster", run
    assert run["group"]["total"] == 3 and run["group"]["completed"] == 3 and run["group"]["failed"] == 0, run
    group_ids = {job["groupID"] for job in run["jobs"]}
    assert len(group_ids) == 1 and None not in group_ids, run["jobs"]

    outputs_by_preset = {job["recipe"]["preset"]: Path(job["output"]) for job in run["jobs"]}
    assert set(outputs_by_preset) == {"youtube-1080p", "instagram-reel", "poster-frame"}, outputs_by_preset
    assert len(set(outputs_by_preset.values())) == 3

    yt_info = probe(outputs_by_preset["youtube-1080p"])
    reel_info = probe(outputs_by_preset["instagram-reel"])
    poster_info = probe(outputs_by_preset["poster-frame"])
    assert yt_info["width"] == 1920 and yt_info["height"] == 1080, yt_info
    assert reel_info["width"] == 1080 and reel_info["height"] == 1920, reel_info
    assert poster_info["width"] == 64 and poster_info["height"] == 36, poster_info

    yt_rgb = sample_center_rgb(outputs_by_preset["youtube-1080p"])
    reel_rgb = sample_center_rgb(outputs_by_preset["instagram-reel"])
    poster_rgb = sample_center_rgb(outputs_by_preset["poster-frame"])
    assert yt_rgb[1] > 160 and yt_rgb[0] < 90 and yt_rgb[2] < 90, f"expected green 16:9 variant, got {yt_rgb}"
    assert reel_rgb[2] > 160 and reel_rgb[0] < 90 and reel_rgb[1] < 90, f"expected blue 9:16 variant, got {reel_rgb}"
    assert poster_rgb[0] > 160 and poster_rgb[1] < 90 and poster_rgb[2] < 90, f"expected red fallback poster, got {poster_rgb}"

    # 4. export quick --dry-run and export quick repeat the full Export Set with non-colliding names
    quick_dry = cli.call("export", "quick", "--dry-run")
    assert quick_dry["set"] == "Video + Vertical + Poster" and quick_dry["group"]["total"] == 3, quick_dry
    assert all(not Path(job["output"]).exists() for job in quick_dry["jobs"])

    quick_run = cli.call("export", "quick")
    assert quick_run["failures"] == 0 and quick_run["group"]["completed"] == 3, quick_run
    second_paths = {Path(job["output"]) for job in quick_run["jobs"]}
    assert len(second_paths) == 3 and second_paths.isdisjoint(set(outputs_by_preset.values()))
    assert all(p.is_file() for p in second_paths)

    # 5. Repeated identical presets + multi-output presets collision avoidance + mixed-media export batch --set
    cli.call("media", "select", still)
    dup_out = root / "out-dup-preset"
    dup_run = cli.call(
        "export", "run", dup_out,
        "--preset", "poster-frame",
        "--preset", "poster-frame",
    )
    assert dup_run["failures"] == 0 and dup_run["group"]["total"] == 2 and dup_run["group"]["completed"] == 2, dup_run
    dup_paths = {job["output"] for job in dup_run["jobs"]}
    assert len(dup_paths) == 2 and all(Path(p).is_file() for p in dup_paths), dup_run

    cli.call("media", "select", still, still2)
    multi_out = root / "out-multi-output"
    multi_run = cli.call(
        "export", "run", multi_out,
        "--scope", "selection",
        "--preset", "high-def-image",
        "--preset", "poster-frame",
    )
    # 2 stills × (high-def-image: tiff + jpg, poster-frame: jpg) = 6 distinct outputs
    assert multi_run["failures"] == 0 and multi_run["group"]["total"] == 6 and multi_run["group"]["completed"] == 6, multi_run
    multi_paths = [Path(job["output"]) for job in multi_run["jobs"]]
    assert len(set(multi_paths)) == 6 and all(p.is_file() for p in multi_paths), multi_run

    cli.call("media", "select", clip, still)
    batch_out = root / "out-batch-set"
    batch_res = cli.call("export", "batch", batch_out, "--set", "Video + Vertical + Poster", "--scope", "selection")
    assert batch_res["failures"] == 0 and batch_res["group"]["total"] == 4 and batch_res["group"]["completed"] == 4, batch_res
    assert batch_res["skipped"] == []

    # 6. automation run --set
    cli.call("media", "select", still)
    wf_path = root / "bump.luttyworkflow"
    wf_path.write_text(json.dumps({
        "version": 11,
        "id": str(uuid4()),
        "name": "Brighten",
        "steps": [{
            "id": str(uuid4()),
            "title": "Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.25},
        }],
    }))
    auto_out = root / "out-auto-set"
    auto_res = cli.call("automation", "run", wf_path, auto_out, "--set", "Social Photo Pack", "--scope", "current")
    assert auto_res["failures"] == 0 and auto_res["group"]["total"] == 3 and auto_res["group"]["completed"] == 3, auto_res

    # 7. Poster-frame preview matches export run timestamp and pixels on a time-varying clip
    time_clip = media_dir / "time_varying.mp4"
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "color=c=0xEE2222:s=64x36:r=24:d=0.5",
            "-f", "lavfi", "-i", "color=c=0x22DD33:s=64x36:r=24:d=0.5",
            "-f", "lavfi", "-i", "color=c=0x2233EE:s=64x36:r=24:d=0.5",
            "-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1:a=0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(time_clip),
        ],
        check=True, capture_output=True,
    )
    cli.call("media", "add", time_clip)
    cli.call("media", "select", time_clip)
    # Transport is at 0.0 (red), so default poster-frame preview and export must both pick midpoint (~0.75s, green).
    mid_preview_path = root / "poster-mid-preview.png"
    mid_preview = cli.call("export", "preview", mid_preview_path, "--preset", "poster-frame")
    mid_export_dir = root / "poster-mid-export"
    mid_export = cli.call("export", "run", mid_export_dir, "--preset", "poster-frame", "--settings", json.dumps({"format": "png"}))
    assert mid_export["failures"] == 0, mid_export
    mid_preview_rgb = sample_center_rgb(mid_preview_path)
    mid_export_rgb = sample_center_rgb(Path(mid_export["jobs"][0]["output"]))
    assert mid_preview["time"] > 0.5, mid_preview
    assert mid_preview_rgb[1] > 160 and mid_preview_rgb[0] < 90, f"expected green midpoint preview, got {mid_preview_rgb}"
    assert mid_export_rgb[1] > 160 and mid_export_rgb[0] < 90, f"expected green midpoint export, got {mid_export_rgb}"

    # Explicit time=1.2s (blue) matches between preview and export.
    late_preview_path = root / "poster-late-preview.png"
    late_preview = cli.call("export", "preview", late_preview_path, "--preset", "poster-frame", "--settings", json.dumps({"time": 1.2}))
    late_export_dir = root / "poster-late-export"
    late_export = cli.call("export", "run", late_export_dir, "--preset", "poster-frame", "--settings", json.dumps({"format": "png", "time": 1.2}))
    assert late_export["failures"] == 0, late_export
    late_preview_rgb = sample_center_rgb(late_preview_path)
    late_export_rgb = sample_center_rgb(Path(late_export["jobs"][0]["output"]))
    assert abs(late_preview["time"] - 1.2) < 0.01, late_preview
    assert late_preview_rgb[2] > 160 and late_preview_rgb[0] < 90, f"expected blue t=1.2 preview, got {late_preview_rgb}"
    assert late_export_rgb[2] > 160 and late_export_rgb[0] < 90, f"expected blue t=1.2 export, got {late_export_rgb}"

    # 8. One failed output (both encode failure and planning/outputExtensions failure) leaves sibling outputs completing cleanly
    cli.call("media", "select", clip)
    sets_dir = cli.workspace.parent / "export-sets"
    sets_dir.mkdir(parents=True, exist_ok=True)
    sets_file = sets_dir / "sets.json"
    sets_file.write_text(json.dumps({
        "version": 1,
        "sets": [
            {
                "id": str(uuid4()),
                "name": "Partial Failure Set",
                "isBuiltIn": False,
                "members": [
                    {"id": str(uuid4()), "preset": "youtube-1080p", "aspect": "set", "settings": {"targetBytes": "4096"}},
                    {"id": str(uuid4()), "preset": "poster-frame", "aspect": "set", "settings": {"format": "png"}},
                ],
            },
            {
                "id": str(uuid4()),
                "name": "Bad Member Settings Set",
                "isBuiltIn": False,
                "members": [
                    {"id": str(uuid4()), "preset": "poster-frame", "aspect": "set", "settings": {"format": "tiff"}},
                    {"id": str(uuid4()), "preset": "youtube-1080p", "aspect": "set", "settings": {}},
                ],
            },
        ],
    }))
    partial_out = root / "out-partial"
    partial = cli.call("export", "run", partial_out, "--set", "Partial Failure Set")
    assert partial["failures"] == 1, partial
    assert partial["group"]["total"] == 2 and partial["group"]["completed"] == 1 and partial["group"]["failed"] == 1, partial
    statuses = {job["recipe"]["preset"]: job["status"] for job in partial["jobs"]}
    assert statuses == {"youtube-1080p": "failed", "poster-frame": "done"}, statuses
    poster_ok = Path([job["output"] for job in partial["jobs"] if job["recipe"]["preset"] == "poster-frame"][0])
    assert poster_ok.is_file()

    isolated_out = root / "out-isolated"
    isolated = cli.call("export", "run", isolated_out, "--set", "Bad Member Settings Set")
    assert isolated["failures"] == 1, isolated
    assert isolated["group"]["total"] == 2 and isolated["group"]["completed"] == 1 and isolated["group"]["failed"] == 1, isolated
    iso_statuses = {job["recipe"]["preset"]: job["status"] for job in isolated["jobs"]}
    assert iso_statuses == {"poster-frame": "failed", "youtube-1080p": "done"}, iso_statuses
    yt_ok = Path([job["output"] for job in isolated["jobs"] if job["recipe"]["preset"] == "youtube-1080p"][0])
    assert yt_ok.is_file()

    # 9. Corrupt sets.json returns E_EXPORT across set commands without clobbering disk
    corrupt_bytes = b"{ corrupt sets json"
    sets_file.write_bytes(corrupt_bytes)
    cli.call("export", "sets", "list", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "show", "Video + Vertical + Poster", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "save", "Blocked", "--preset", "poster-frame", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "remove", "Blocked", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "plan", "--set", "Video + Vertical + Poster", expected=("E_EXPORT", 1))
    assert sets_file.read_bytes() == corrupt_bytes


def media_missing(cli, root):
    media_dir = root / "media"
    media_dir.mkdir()
    a = media_dir / "shot-a.jpg"
    b = media_dir / "shot-b.jpg"
    c = media_dir / "shot-c.jpg"
    d = media_dir / "shot-d.jpg"
    replacement = media_dir / "shot-a-relinked.jpg"
    orphan_replacement = media_dir / "orphan-relinked.jpg"
    for target in (a, b, c, d, replacement, orphan_replacement):
        write_jpeg_with_camera(target, make="Sony", model="ILCE-7M4")

    cli.call("workspace", "init")
    cli.call("media", "add", a, b, c, d)
    cli.call("media", "select", a)
    cli.call("look", "select", "warm")
    # Leave a pending redo entry for `a` before relinking so we prove relink preserves redo stack.
    cli.call("history", "undo")
    assert len(cli.call("history", "list")["redo"]) == 1

    # Remove `a` and relink -> pending redo must survive and migrate to `replacement`.
    a.unlink()
    relinked = cli.call("media", "missing", "relink", a, replacement)
    assert relinked["old"] == str(a.resolve()) and relinked["new"] == str(replacement.resolve())
    pending_history = cli.call("history", "list")
    assert len(pending_history["redo"]) == 1, pending_history
    assert pending_history["redo"][0]["files"] == [str(replacement.resolve())], pending_history
    cli.call("history", "redo")
    grade = cli.call("grade", "show", "--file", replacement)
    assert grade["look"] == "warm", grade

    # Edit `b` (creating a history entry) and mark it; leave `c` and `d` unmarked/unedited.
    cli.call("media", "select", b)
    cli.call("look", "select", "cool")
    cli.call("media", "mark", "pick", "--scope", "current")

    assert cli.call("media", "missing", "list")["count"] == 0

    # Remove b, c, d from disk so they become missing media entries.
    b.unlink()
    c.unlink()
    d.unlink()

    listed = cli.call("media", "missing", "list")
    assert listed["count"] == 3, listed
    by_name = {item["name"]: item for item in listed["missing"]}
    assert by_name["shot-b.jpg"]["hasEdits"] is True and by_name["shot-b.jpg"]["hasMark"] is True
    assert by_name["shot-c.jpg"]["hasEdits"] is False and by_name["shot-c.jpg"]["hasMark"] is False
    assert by_name["shot-d.jpg"]["hasEdits"] is False and by_name["shot-d.jpg"]["hasMark"] is False

    # Dismiss argument validation: require exactly one of PATH or --all, and reject on-disk files clearly.
    cli.call("media", "missing", "dismiss", expected=("E_USAGE", 2))
    cli.call("media", "missing", "dismiss", b, "--all", expected=("E_USAGE", 2))
    cli.call("media", "missing", "dismiss", root / "does-not-exist.jpg", expected=("E_MEDIA", 1))
    existing_err = cli.call("media", "missing", "dismiss", replacement, expected=("E_MEDIA", 1))
    assert "still exists on disk" in existing_err, existing_err

    # Dismiss edited missing item `b`: must strip stale history references so `history undo` succeeds
    # without E_HISTORY, and relinking another missing item (`d`) to `b`'s path succeeds cleanly.
    dismissed_one = cli.call("media", "missing", "dismiss", b)
    assert dismissed_one["dismissed"] == [str(b.resolve())]
    assert set(dismissed_one["remaining"]) == {str(c.resolve()), str(d.resolve())}
    assert cli.call("media", "missing", "list")["count"] == 2

    undone = cli.call("history", "undo")
    assert undone["action"] == "undo", undone
    assert undone["edits"][0]["files"] == [str(replacement.resolve())], undone
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", replacement)["look"] == "warm"

    write_jpeg_with_camera(b, make="Sony", model="ILCE-7M4")
    relinked_to_dismissed = cli.call("media", "missing", "relink", d, b)
    assert relinked_to_dismissed["new"] == str(b.resolve())
    assert cli.call("media", "missing", "list")["count"] == 1

    # Dismiss all remaining missing items (`c`).
    dismissed_all = cli.call("media", "missing", "dismiss", "--all")
    assert dismissed_all["dismissed"] == [str(c.resolve())]
    assert dismissed_all["remaining"] == []
    assert cli.call("media", "missing", "list")["count"] == 0

    # Relink a missing path that exists only in decisions/marks (not in `state.files`):
    # replacement must be added to `state.files` so `grade show --file <replacement>` succeeds.
    orphan_path = str((media_dir / "orphan-only.jpg").resolve())
    ws_data = json.loads(cli.workspace.read_text())
    ws_data["state"].setdefault("decisions", {})[orphan_path] = {
        "input": "display", "look": "vibrant", "strength": 1, "crop": "original", "auto": "default"
    }
    ws_data["state"].setdefault("marks", {})[orphan_path] = "pick"
    cli.workspace.write_text(json.dumps(ws_data))

    orphan_relink = cli.call("media", "missing", "relink", orphan_path, orphan_replacement)
    assert orphan_relink["old"] == orphan_path and orphan_relink["new"] == str(orphan_replacement.resolve())
    orphan_grade = cli.call("grade", "show", "--file", orphan_replacement)
    assert orphan_grade["look"] == "vibrant", orphan_grade

    # Status tray CLI ui action parity: reset-edits, history, and jobs without --value,
    # raw JSON null vs quoted "\"null\"" string, unify reel history, and active/failed jobs counts.
    cli.call("media", "select", replacement)
    history_state = cli.call("ui", "action", "history")["state"]
    assert history_state["historyTray"]["open"] is True
    assert history_state["historyTray"]["document"] == "edits"
    assert history_state["historyTray"]["entryCount"] == 0

    cli.call("ui", "action", "history", "--value", '"null"', expected=("E_USAGE", 2))
    cli.call("ui", "action", "jobs", "--value", '"null"', expected=("E_USAGE", 2))
    assert cli.call("ui", "action", "history", "--value", "null")["state"]["historyTray"]["open"] is True
    assert cli.call("ui", "action", "jobs", "--value", "null")["state"]["jobsTray"]["open"] is True

    jobs_state = cli.call("ui", "action", "jobs")["state"]
    assert jobs_state["jobsTray"]["open"] is True
    assert jobs_state["jobsTray"]["activeCount"] == 0
    assert jobs_state["jobsTray"]["pausedCount"] == 0
    assert jobs_state["jobsTray"]["failedCount"] == 0
    assert jobs_state["jobsTray"]["jobs"] == []

    reset_state = cli.call("ui", "action", "reset-edits")["state"]
    assert reset_state.get("committedLook") is None
    assert any(entry["label"] == "Reset Edits" for entry in reset_state["history"])

    # UX-021: `revert-edits` is accepted as an alias for canonical `reset-edits`.
    revert_state = cli.call("ui", "action", "revert-edits")["state"]
    assert revert_state.get("committedLook") is None
    assert any(entry["label"] == "Reset Edits" for entry in revert_state["history"])

    tray_seq = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "click-style", "value": {"style": "cool", "clicks": 1}},
        {"action": "revert-edits", "value": None},
        {"action": "history", "value": "on"},
        {"action": "jobs", "value": "on"},
    ]))["state"]
    assert tray_seq["historyTray"]["open"] is True
    assert tray_seq["historyTray"]["canUndo"] is True
    assert tray_seq["historyTray"]["undoLabel"] == "Reset Edits"
    assert tray_seq["jobsTray"]["open"] is True

    # `ui action history` on Unify switches document to `"reel"`.
    unify_history = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "unify", "value": {"add": [str(replacement.resolve())]}},
        {"action": "history", "value": "on"},
    ]))["state"]
    assert unify_history["page"] == "unify"
    assert unify_history["historyTray"]["open"] is True
    assert unify_history["historyTray"]["document"] == "reel"
    assert unify_history["historyTray"]["canUndo"] is True

    # `ui action jobs` counts active, paused, and failed jobs and emits structured job rows (UX-285).
    ws_data = json.loads(cli.workspace.read_text())
    sample_file = str(replacement.resolve())
    ws_data["state"]["jobs"] = [
        {"id": "j1", "file": sample_file, "output": str(root / "out1.jpg"), "status": "waiting"},
        {"id": "j2", "file": sample_file, "output": str(root / "out2.jpg"), "status": "rendering"},
        {"id": "j3", "file": sample_file, "output": str(root / "out3.jpg"), "status": "publishing"},
        {"id": "j4", "file": sample_file, "output": str(root / "out4.jpg"), "status": "failed", "error": "Disk full"},
        {"id": "j5", "file": sample_file, "output": str(root / "out5.jpg"), "status": "done"},
        {"id": "j6", "file": sample_file, "output": str(root / "out6.jpg"), "status": "paused", "metadata": {"pauseReason": "low-power-mode"}},
    ]
    cli.workspace.write_text(json.dumps(ws_data))
    seeded_jobs = cli.call("ui", "action", "jobs")["state"]["jobsTray"]
    assert seeded_jobs["open"] is True
    assert seeded_jobs["activeCount"] == 3, seeded_jobs
    assert seeded_jobs["pausedCount"] == 1, seeded_jobs
    assert seeded_jobs["failedCount"] == 1, seeded_jobs
    assert seeded_jobs["totalCount"] == 6, seeded_jobs
    assert len(seeded_jobs["jobs"]) == 6, seeded_jobs
    for row in seeded_jobs["jobs"]:
        assert set(row.keys()) == {"id", "name", "scope", "state", "pauseReason", "progress", "source"}, row
    paused_row = next(row for row in seeded_jobs["jobs"] if row["id"] == "j6")
    assert paused_row["state"] == "paused" and paused_row["pauseReason"] == "low-power-mode", paused_row
    assert paused_row["scope"] == replacement.name and paused_row["source"] == "export.queue", paused_row

    # UX-208: `analysis status` exposes scheduler pauseReason/pausedCount/activeCount/pausedByReason,
    # and `analysis resume --all` / `analysis run-now` round-trip cleanly.
    analysis_st = cli.call("analysis", "status", without_workspace=True)
    assert analysis_st["pauseReason"] in ("none", "low-power-mode", "thermal", "playing", "user"), analysis_st
    assert isinstance(analysis_st["pausedCount"], int) and analysis_st["pausedCount"] >= 0, analysis_st
    assert isinstance(analysis_st["activeCount"], int) and analysis_st["activeCount"] >= 0, analysis_st
    assert isinstance(analysis_st["pausedByReason"], dict), analysis_st
    resumed_all = cli.call("analysis", "resume", "--all", without_workspace=True)
    assert resumed_all["resumedIDs"] == [] and resumed_all["resumedCount"] == 0, resumed_all
    assert resumed_all["pauseReason"] in ("none", "low-power-mode", "thermal", "playing", "user"), resumed_all
    run_now = cli.call("analysis", "run-now", "--reason", "low-power-mode", without_workspace=True)
    assert run_now["resumedCount"] == 0 and run_now["reason"] == "low-power-mode", run_now
    cli.call("analysis", "resume", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("analysis", "resume", "--reason", "bogus", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("analysis", "resume", "not-a-uuid", expected=("E_USAGE", 2), without_workspace=True)


def stabilization(cli, root):
    cli.call("workspace", "init")
    cli.call("media", "add", CHART, PHOTO)
    cli.call("media", "select", CHART)

    # 1. --status is strictly read-only and does not mutate workspace or history.
    before_workspace = cli.workspace.read_text()
    status_before = cli.call("picture", "stabilize", "--status")
    assert status_before["file"] == str(CHART.resolve())
    assert status_before["settings"]["enabled"] is False
    assert status_before["solution"] is None
    assert cli.workspace.read_text() == before_workspace
    assert cli.call("history", "list")["undo"] == []

    # 2. Enable smooth stabilisation (runs Vision analysis & caches track).
    enabled = cli.call(
        "picture", "stabilize",
        "--mode", "smooth",
        "--strength", "0.6",
        "--max-zoom", "1.25",
        "--rolling-shutter", "off",
    )
    assert enabled["file"] == str(CHART.resolve())
    assert enabled["settings"]["enabled"] is True
    assert enabled["settings"]["mode"] == "smooth"
    assert abs(enabled["settings"]["strength"] - 0.6) < 1e-6
    assert abs(enabled["settings"]["maxZoom"] - 1.25) < 1e-6
    assert enabled["settings"]["framing"] == "crop-to-fill"
    assert enabled["settings"]["rollingShutter"] == "off"
    assert enabled["settings"]["tripodReferenceSourceTime"] is None
    assert enabled["solution"]["frameCount"] > 0
    assert enabled["solution"]["segmentCount"] >= 1
    assert enabled["solution"]["minimumZoom"] >= 1.0
    assert enabled["solution"]["effectiveWidth"] > 0
    assert enabled["solution"]["effectiveHeight"] > 0

    # 3. --status now reports cached=True and populated solution without mutating history.
    hist_count = len(cli.call("history", "list")["undo"])
    status_after = cli.call("picture", "stabilize", "--status")
    assert status_after["cached"] is True
    assert status_after["solution"]["frameCount"] == enabled["solution"]["frameCount"]
    assert len(cli.call("history", "list")["undo"]) == hist_count

    # 4. Tripod mode with --reference-time hits cached track.
    tripod = cli.call(
        "picture", "stabilize",
        "--mode", "tripod",
        "--reference-time", "0.5",
        "--max-zoom", "1.30",
    )
    assert tripod["cached"] is True
    assert tripod["settings"]["mode"] == "tripod"
    assert abs(tripod["settings"]["maxZoom"] - 1.30) < 1e-6
    assert tripod["settings"]["tripodReferenceSourceTime"] is not None
    assert abs(tripod["settings"]["tripodReferenceSourceTime"] - 0.5) < 0.05

    # 5. History records picture stabilize under picture scope and undo/redo restores it.
    undo_list = cli.call("history", "list")["undo"]
    assert undo_list[0]["command"] == "picture stabilize"
    assert undo_list[0]["scope"] == "picture"
    cli.call("history", "undo")
    after_undo = cli.call("picture", "stabilize", "--status")
    assert after_undo["settings"]["mode"] == "smooth"
    cli.call("history", "redo")
    after_redo = cli.call("picture", "stabilize", "--status")
    assert after_redo["settings"]["mode"] == "tripod"

    # 6. --off disables stabilisation.
    off = cli.call("picture", "stabilize", "--off")
    assert off["settings"]["enabled"] is False
    assert off["solution"] is None

    # 7. Still rejection returns exit 1 with E_MEDIA.
    cli.call("media", "select", PHOTO)
    still_err = cli.call("picture", "stabilize", expected=("E_MEDIA", 1))
    assert "video" in str(still_err).lower()

    # 8. edit recipe with stabilisation applies to video and skips silently on still.
    recipe_json = json.dumps({"stabilisation": {"enabled": True, "mode": "smooth", "strength": 0.5, "maxZoom": 1.25}})
    cli.call("edit", "recipe", recipe_json, "--scope", "all")
    workspace_doc = json.loads(cli.workspace.read_text())
    photo_decision = workspace_doc.get("decisions", {}).get(str(PHOTO.resolve()), {})
    assert "stabilisation" not in photo_decision or photo_decision["stabilisation"] is None, (
        f"PHOTO must not receive stabilisation under edit recipe --scope all: {photo_decision}"
    )
    cli.call("media", "select", CHART)
    recipe_status = cli.call("picture", "stabilize", "--status")
    assert recipe_status["settings"]["enabled"] is True
    assert abs(recipe_status["settings"]["strength"] - 0.5) < 1e-6

    # 8b. Mixed video + still export batch --recipe-file applies stabilisation only to video.
    stab_recipe_file = root / "stabilise-batch-recipe.json"
    stab_recipe_file.write_text(recipe_json)
    batch_out = root / "stabilise-batch-out"
    batched = cli.call(
        "export", "batch", batch_out,
        "--scope", "all",
        "--preset", "custom",
        "--recipe-file", stab_recipe_file,
    )
    assert batched["failures"] == 0 and len(batched["jobs"]) == 2, batched
    jobs_by_source = {Path(j["file"]).resolve(): j for j in batched["jobs"]}
    assert jobs_by_source[CHART.resolve()]["status"] == "done"
    assert jobs_by_source[PHOTO.resolve()]["status"] == "done"
    assert jobs_by_source[CHART.resolve()]["recipe"]["decision"].get("stabilisation", {}).get("enabled") is True
    assert jobs_by_source[PHOTO.resolve()]["recipe"]["decision"].get("stabilisation") is None, (
        f"Still job in batch export received stabilisation: {jobs_by_source[PHOTO.resolve()]}"
    )

    # 9. ui action stabilize updates state & records EditHistory under picture scope.
    ui_res = cli.call(
        "ui", "action", "stabilize",
        "--value", json.dumps({"enabled": True, "mode": "smooth", "strength": 0.75}),
    )
    assert ui_res["state"]["stabilisation"]["enabled"] is True
    assert abs(ui_res["state"]["stabilisation"]["strength"] - 0.75) < 1e-6
    assert any(entry["scope"] == "picture" and "Stabilisation" in entry["label"] for entry in ui_res["state"]["history"])

    # 10. tutorial verify stabilise completes all steps.
    guide = cli.call("tutorial", "show", "stabilise", without_workspace=True)
    events_path = root / "stabilise-events.json"
    events_path.write_text(json.dumps([step["action"] for step in guide["steps"]]))
    verified = cli.call("tutorial", "verify", "stabilise", events_path, without_workspace=True)
    assert verified["complete"] is True
    assert verified["completedSteps"] == verified["totalSteps"]


def record_layout_studio_cli(cli, root):
    import zlib

    def make_png_bytes(width, height, rgba_rows):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + row for row in rgba_rows)
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
        return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")

    def write_solid_rgba_png(path, width, height, rgba):
        row = bytes(rgba) * width
        path.write_bytes(make_png_bytes(width, height, [row] * height))

    def write_alpha_cutout_ring_png(path, size=128, inner_frac=0.76, outer_frac=0.98):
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
        path.write_bytes(make_png_bytes(size, size, rows))

    def decode_png_rgba(path):
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {path}"
        pos = 8
        width = height = bit_depth = color_type = None
        idat = bytearray()
        while pos < len(data):
            length = struct.unpack(">I", data[pos:pos + 4])[0]
            kind = data[pos + 4:pos + 8]
            chunk_data = data[pos + 8:pos + 8 + length]
            pos += 12 + length
            if kind == b"IHDR":
                width, height, bit_depth, color_type = struct.unpack(">IIBB", chunk_data[:10])
            elif kind == b"IDAT":
                idat.extend(chunk_data)
            elif kind == b"IEND":
                break
        assert bit_depth == 8 and color_type in (2, 6), (width, height, bit_depth, color_type)
        bpp = 4 if color_type == 6 else 3
        stride = width * bpp
        raw = zlib.decompress(bytes(idat))
        out = bytearray(height * stride)
        in_pos = 0
        for y in range(height):
            flt = raw[in_pos]
            in_pos += 1
            row = bytearray(raw[in_pos:in_pos + stride])
            in_pos += stride
            prev_offset = (y - 1) * stride
            out_offset = y * stride
            for i in range(stride):
                a = out[out_offset + i - bpp] if i >= bpp else 0
                b = out[prev_offset + i] if y > 0 else 0
                c = out[prev_offset + i - bpp] if (y > 0 and i >= bpp) else 0
                val = row[i]
                if flt == 1:
                    val = (val + a) & 0xFF
                elif flt == 2:
                    val = (val + b) & 0xFF
                elif flt == 3:
                    val = (val + ((a + b) >> 1)) & 0xFF
                elif flt == 4:
                    p = a + b - c
                    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                    pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                    val = (val + pr) & 0xFF
                out[out_offset + i] = val
        return width, height, bpp, bytes(out)

    # 1. Prepare tiny synthetic PNG assets (no ffmpeg or bundled samples needed)
    cam_png = root / "camera-green.png"
    screen_png = root / "screen-blue.png"
    bg_png = root / "bg-dark.png"
    ring_png = root / "red-ring.png"
    badge_png = root / "yellow-badge.png"
    write_solid_rgba_png(cam_png, 128, 128, (0, 240, 0, 255))
    write_solid_rgba_png(screen_png, 128, 128, (20, 90, 220, 255))
    write_solid_rgba_png(bg_png, 128, 128, (18, 22, 28, 255))
    write_alpha_cutout_ring_png(ring_png, size=128, inner_frac=0.72, outer_frac=0.96)
    write_solid_rgba_png(badge_png, 32, 32, (240, 210, 20, 255))

    # 2. Create project and inspect initial layout
    proj_path = root / "studio.composite.json"
    cli.call(
        "composite", "new", proj_path,
        "--camera", cam_png,
        "--screen", screen_png,
        "--background", bg_png,
        "--layout", "presenter",
        "--width", "128",
        "--height", "128",
        "--fps", "24",
        "--name", "Layout Studio Test",
        without_workspace=True,
    )
    inspected = cli.call("composite", "layout", "inspect", proj_path, without_workspace=True)
    assert inspected["layoutID"] == "presenter", inspected
    assert inspected["unifiedLayerOrder"] == ["background", "focus", "camera"], inspected

    # Standalone LAYOUT.json file support
    standalone_path = root / "standalone-layout.json"
    standalone_path.write_text(json.dumps(inspected["layout"], indent=2))
    standalone_inspected = cli.call("composite", "layout", "inspect", standalone_path, without_workspace=True)
    assert standalone_inspected["targetKind"] == "layout-file", standalone_inspected

    # 3. composite layout slot set across all 6 shapes + properties + workflow emission
    for shape_name, extra in [
        ("rectangle", []),
        ("rounded", ["--corner-fraction", "0.08"]),
        ("circle", []),
        ("squircle", ["--corner-fraction", "0.18"]),
        ("ellipse", []),
        ("pill", []),
    ]:
        res = cli.call(
            "composite", "layout", "slot", "set", standalone_path, "focus",
            "--shape", shape_name, *extra,
            without_workspace=True,
        )
        assert res["slot"]["shape"]["kind"] == shape_name, res["slot"]

    workflow_path = root / "studio-workflow.json"
    styled_slot = cli.call(
        "composite", "layout", "slot", "set", proj_path, "focus",
        "--rect", "0.10,0.10,0.80,0.80",
        "--shape", "squircle",
        "--corner-fraction", "0.14",
        "--opacity", "0.95",
        "--backdrop", "frosted-glass",
        "--border-width", "0.005",
        "--border-color", "#FFFFFF40",
        "--shadow", "medium",
        "--fit", "fill",
        "--mirror", "true",
        "--z-index", "5",
        "--lock", "true",
        "--hide", "false",
        "--emit-workflow", workflow_path,
        without_workspace=True,
    )
    slot_data = styled_slot["slot"]
    assert slot_data["shape"]["kind"] == "squircle" and abs(slot_data["shape"]["cornerFraction"] - 0.14) < 1e-6, slot_data
    assert slot_data["backdropStyle"] == "frostedGlass" and slot_data["isLocked"] is True, slot_data
    assert slot_data["isMirrored"] is True and slot_data["zOrder"] == 5, slot_data
    assert workflow_path.is_file()

    # 4. composite layout order (front, forward, backward, back)
    reordered = cli.call("composite", "layout", "order", proj_path, "camera", "front", without_workspace=True)
    assert reordered["unifiedLayerOrder"][-1] == "camera", reordered["unifiedLayerOrder"]
    reordered_back = cli.call("composite", "layout", "order", proj_path, "camera", "backward", without_workspace=True)
    assert reordered_back["unifiedLayerOrder"][-1] == "focus", reordered_back["unifiedLayerOrder"]
    cli.call("composite", "layout", "order", proj_path, "camera", "front", without_workspace=True)

    # 5. composite layout part add (text with tokens + image) & part remove
    added_text = cli.call(
        "composite", "layout", "part", "add", proj_path,
        "--kind", "text",
        "--id", "badge-text",
        "--name", "Live Badge",
        "--text", "Live {date}",
        "--font", "HelveticaNeue-Bold",
        "--rect", "0.04,0.80,0.40,0.14",
        "--shape", "pill",
        "--backdrop", "dark-card",
        "--z-index", "30",
        without_workspace=True,
    )
    assert added_text["partID"] == "badge-text", added_text
    assert "badge-text" in added_text["unifiedLayerOrder"], added_text

    added_img = cli.call(
        "composite", "layout", "part", "add", proj_path,
        "--kind", "image",
        "--id", "corner-logo",
        "--path", badge_png,
        "--rect", "0.74,0.04,0.20,0.20",
        "--shape", "rounded",
        "--corner-fraction", "0.10",
        "--z-index", "31",
        without_workspace=True,
    )
    assert added_img["partID"] == "corner-logo", added_img

    removed_img = cli.call("composite", "layout", "part", "remove", proj_path, "corner-logo", without_workspace=True)
    assert removed_img["removedPartID"] == "corner-logo", removed_img
    assert "corner-logo" not in removed_img["unifiedLayerOrder"], removed_img

    # 6. composite layout style list & apply (built-in + custom user styles + workflow emission)
    user_styles_path = root / "user-styles.json"
    user_styles_path.write_text(json.dumps([
        {
            "id": "amber-pill",
            "name": "Amber Pill",
            "isBuiltIn": False,
            "shape": {"kind": "pill"},
            "opacity": 0.96,
            "border": {"widthFraction": 0.005, "colorHex": "#F59E0B"},
            "backdropStyle": "darkCard",
        }
    ], indent=2))
    style_list = cli.call("composite", "layout", "style", "list", "--styles-file", user_styles_path, without_workspace=True)
    built_in_ids = {s["id"] for s in style_list["builtIn"]}
    assert {
        "minimal-dark-hairline", "soft-studio-elevation", "broadcast-accent-ring",
        "gradient-glow-ring", "rounded-frosted-card", "pill-callout",
    } <= built_in_ids, style_list
    assert any(s["id"] == "amber-pill" for s in style_list["user"]), style_list
    assert len(style_list["builtInBorders"]) == 4, style_list

    applied_builtin = cli.call(
        "composite", "layout", "style", "apply", proj_path, "camera", "broadcast-accent-ring",
        "--emit-workflow", workflow_path,
        without_workspace=True,
    )
    assert applied_builtin["style"]["id"] == "broadcast-accent-ring", applied_builtin

    # R16.1: Manual style override via `slot set` must clear stale styleID
    overridden = cli.call(
        "composite", "layout", "slot", "set", proj_path, "camera",
        "--shape", "squircle",
        without_workspace=True,
    )
    assert overridden["slot"].get("styleID") is None, overridden["slot"]

    # R16.3: Invalid hex colors fail cleanly with E_USAGE
    cli.call(
        "composite", "layout", "slot", "set", proj_path, "camera",
        "--border-color", "not-a-hex",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "composite", "layout", "part", "add", proj_path,
        "--kind", "text",
        "--id", "bad-color-part",
        "--text", "Hi",
        "--text-color", "#ZZZZZZ",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    applied_user = cli.call(
        "composite", "layout", "style", "apply", proj_path, "badge-text", "amber-pill",
        "--styles-file", user_styles_path,
        "--emit-workflow", workflow_path,
        without_workspace=True,
    )
    assert applied_user["style"]["id"] == "amber-pill", applied_user

    # Validate & replay emitted v12 workflow (.layoutStudio + .partStyle with sceneID) via automation validate & composite plan
    wf_desc = cli.call("automation", "validate", workflow_path, without_workspace=True)
    assert wf_desc["version"] == 12 and len(wf_desc["compositeSteps"]) == 3, wf_desc
    wf_raw = json.loads(workflow_path.read_text())
    assert all(step["change"].get("sceneID") for step in wf_raw["composite"]), wf_raw["composite"]
    wf_plan = cli.call("composite", "plan", proj_path, "--workflow", workflow_path, without_workspace=True)
    assert wf_plan["workflow"]["version"] == 12, wf_plan

    # 7. Render frame with alpha-cutout PNG AND SVG visual borders & verify transparent centre doesn't occlude green camera
    alpha_proj = root / "alpha-ring.composite.json"
    cli.call(
        "composite", "new", alpha_proj,
        "--camera", cam_png,
        "--background", bg_png,
        "--layout", "camera",
        "--width", "128",
        "--height", "128",
        "--fps", "24",
        without_workspace=True,
    )
    cli.call(
        "composite", "layout", "slot", "set", alpha_proj, "camera",
        "--rect", "0,0,1,1",
        "--shape", "circle",
        "--border-image", ring_png,
        "--border-inset", "0",
        "--border-scale", "1",
        "--border-opacity", "1",
        without_workspace=True,
    )
    frame_png = root / "alpha-ring-frame.png"
    frame_res = cli.call("composite", "frame", frame_png, alpha_proj, "--time", "0", without_workspace=True)
    assert frame_png.is_file() and frame_png.stat().st_size > 0, frame_res
    w, h, bpp, pixels = decode_png_rgba(frame_png)
    assert (w, h) == (128, 128), (w, h)

    def px(x, y):
        off = (y * w + x) * bpp
        return pixels[off], pixels[off + 1], pixels[off + 2]

    center_rgb = px(64, 64)
    ring_rgb = px(64, 8)
    assert center_rgb[1] > 180 and center_rgb[0] < 60 and center_rgb[2] < 60, f"Center occluded: {center_rgb}"
    assert ring_rgb[0] > 180 and ring_rgb[1] < 60, f"Red ring missing at top rim: {ring_rgb}"

    # R5: SVG border image direct render via CLI
    ring_svg = root / "red-ring.svg"
    ring_svg.write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">'
        '<circle cx="64" cy="64" r="56" fill="none" stroke="#FF0000" stroke-width="14"/></svg>'
    )
    cli.call(
        "composite", "layout", "slot", "set", alpha_proj, "camera",
        "--border-image", ring_svg,
        without_workspace=True,
    )
    svg_frame_png = root / "svg-ring-frame.png"
    cli.call("composite", "frame", svg_frame_png, alpha_proj, "--time", "0", without_workspace=True)
    w, h, bpp, pixels = decode_png_rgba(svg_frame_png)
    assert px(64, 64)[1] > 180 and px(64, 64)[0] < 60, f"SVG center occluded: {px(64, 64)}"
    assert px(64, 8)[0] > 180 and px(64, 8)[1] < 80, f"SVG red ring missing at top rim: {px(64, 8)}"

    # 8. UI actions for Record Layout Studio (Z-order, pause-preview, apply-style, R16.4 unknown layout error)
    cli.call("workspace", "init")
    cli.call(
        "ui", "action", "record.select-part",
        "--value", json.dumps({"partID": "camera", "project": str(proj_path), "layout": "nonexistent-layout-id"}),
        expected=("E_USAGE", 2),
    )
    front_ui = cli.call("ui", "action", "record.bring-to-front")
    assert front_ui["state"]["recordStudio"]["layerOrder"] == ["background", "camera", "focus"], front_ui["state"]["recordStudio"]

    seq_ui = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "record.select-part", "value": {"partID": "camera", "layout": "presenter"}},
            {"action": "record.send-backward", "value": {}},
            {"action": "record.send-to-back", "value": {}},
            {"action": "record.bring-forward", "value": {}},
            {"action": "record.pause-preview", "value": "on"},
            {"action": "record.apply-style", "value": {"partID": "camera", "styleID": "broadcast-accent-ring"}},
        ])
    )
    studio_state = seq_ui["state"]["recordStudio"]
    assert studio_state["layerOrder"] == ["background", "camera", "focus"], studio_state
    assert studio_state["previewPaused"] is True, studio_state
    assert studio_state["suspensionReason"] == "pausedByUser", studio_state
    cam_slot = next(s for s in studio_state["layout"]["slots"] if s["id"] == "camera")
    assert cam_slot["styleID"] == "broadcast-accent-ring", cam_slot

    # 9. record screen-preview contract, validation & safe non-hanging headless diagnostics
    help_run = subprocess.run([str(cli.binary), "record", "screen-preview", "--help"], capture_output=True, text=True, timeout=10)
    assert help_run.returncode == 0 and "screen-preview" in help_run.stdout, help_run

    cli.call("record", "screen-preview", "--window", "1", "--display", "2", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("record", "screen-preview", "--duration", "0", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("record", "screen-preview", "--out", root / "bad.jpg", expected=("E_USAGE", 2), without_workspace=True)

    check_res = cli.call("record", "screen-preview", "--check", "--display", "1", without_workspace=True)
    assert check_res["mode"] == "check", check_res
    assert {"camera", "microphone", "screen"} <= set(check_res["permissions"].keys()), check_res
    assert check_res["previewPolicy"]["appActiveDoesNotSuspend"] is True, check_res
    assert "tccutil reset ScreenCapture" in check_res["tccGuidance"]["resetCommand"], check_res

    if not check_res["screenAuthorized"]:
        # Must fail fast with E_PERMISSION and actionable TCC guidance rather than hanging
        cli.call("record", "screen-preview", "--display", "1", "--duration", "0.2", expected=("E_PERMISSION", 1), without_workspace=True)


def speed_ramps_conform(cli, root):
    clip30 = root / "clip30.mov"
    clip120 = root / "clip120.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=0x4080c0:s=64x36:r=30:d=1",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(clip30),
        ],
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=0xc06040:s=64x36:r=120:d=0.5",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip120),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", clip30, clip120)
    cli.call("media", "select", clip30)

    # Timed text overlay [0.2, 0.6]
    cli.call("text", "add", "--content", "Caption", "--start", "0.2", "--end", "0.6")
    overlays_before = cli.call("text", "list")["overlays"]
    assert len(overlays_before) == 1, overlays_before
    assert abs(overlays_before[0]["start"] - 0.2) < 0.01 and abs(overlays_before[0]["end"] - 0.6) < 0.01

    # Constant speed + pitch + method + atomic overlay retiming
    sped = cli.call("timeline", "speed", "0", "0.5", "--pitch", "varispeed", "--method", "blend", "--retime-overlays")
    assert abs(sped["duration"] - 2.0) < 0.08, sped
    seg0 = sped["segments"][0]
    assert seg0["audioMode"] == "varispeed" and seg0["slowMotionMethod"] == "blend", seg0
    overlays_after_speed = cli.call("text", "list")["overlays"]
    assert abs(overlays_after_speed[0]["start"] - 0.4) < 0.04 and abs(overlays_after_speed[0]["end"] - 1.2) < 0.04, overlays_after_speed

    # Atomic single timeline undo reverts BOTH timeline speed and remapped overlay
    cli.call("history", "undo", "--scope", "timeline")
    after_undo_tl = cli.call("timeline", "list")
    assert abs(after_undo_tl["duration"] - 1.0) < 0.08, after_undo_tl
    overlays_after_undo = cli.call("text", "list")["overlays"]
    assert abs(overlays_after_undo[0]["start"] - 0.2) < 0.02 and abs(overlays_after_undo[0]["end"] - 0.6) < 0.02, overlays_after_undo

    # Redo restores both
    cli.call("history", "redo")
    overlays_after_redo = cli.call("text", "list")["overlays"]
    assert abs(overlays_after_redo[0]["start"] - 0.4) < 0.04 and abs(overlays_after_redo[0]["end"] - 1.2) < 0.04, overlays_after_redo

    # Speed ramp preset
    ramped = cli.call("timeline", "ramp", "0", "--preset", "dip", "--pitch", "keep", "--method", "nearest", "--retime-overlays")
    assert ramped["duration"] > 2.0, ramped
    assert isinstance(ramped["segments"][0]["ramp"], list) and len(ramped["segments"][0]["ramp"]) == 4, ramped
    assert ramped["segments"][0]["rate"] < 0.9, f"Expected ramp averageRate < 0.9, got {ramped['segments'][0]}"

    # Headless ui action parity for Plan 42 timeline actions (timeline-speed, timeline-freeze, timeline-ramp, timeline-conform)
    ui_seq = cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([
            {"action": "timeline-speed", "value": {"rate": 0.5, "pitch": "varispeed", "method": "blend"}},
            {"action": "timeline-freeze", "value": {"time": 0.5, "duration": 1.0}},
            {"action": "timeline-ramp", "value": {"preset": "ease-in", "pitch": "keep"}},
        ]),
    )["state"]
    assert ui_seq["timelineDuration"] is not None and ui_seq["timelineDuration"] > 2.0, ui_seq
    assert any(entry["label"] == "Set Speed Ramp" for entry in ui_seq["history"]), ui_seq["history"]

    # Retimed target-size and MKV export run
    out_dir = root / "retimed-out"
    ts_res = cli.call(
        "export", "run", out_dir, "--preset", "custom",
        "--settings", json.dumps({"container": "mp4", "targetBytes": "350000"}),
    )
    assert ts_res["failures"] == 0, ts_res
    ts_file = Path(ts_res["jobs"][0]["output"])
    assert ts_file.is_file() and 0 < ts_file.stat().st_size <= 350_000, ts_file.stat().st_size

    mkv_res = cli.call(
        "export", "run", out_dir, "--preset", "custom",
        "--settings", json.dumps({"container": "mkv"}),
    )
    assert mkv_res["failures"] == 0, mkv_res
    mkv_file = Path(mkv_res["jobs"][0]["output"])
    assert mkv_file.is_file() and mkv_file.stat().st_size > 0

    cli.call("timeline", "reset")

    # High-FPS Conform on 120 fps clip
    cli.call("media", "select", clip120)
    ui_conform = cli.call("ui", "action", "timeline-conform", "--value", "30")["state"]
    assert abs(ui_conform["timelineDuration"] - 2.0) < 0.08, ui_conform
    conformed = cli.call("timeline", "conform", "--fps", "30")
    assert conformed["conformedFps"] == 30, conformed
    assert conformed["segments"][0]["isConformed"] is True, conformed
    assert abs(conformed["duration"] - 2.0) < 0.08, conformed
    unconformed = cli.call("timeline", "conform", "--fps", "off")
    assert unconformed["conformedFps"] is None, unconformed
    assert abs(unconformed["duration"] - 0.5) < 0.08, unconformed

    # Batch High-FPS Conform --dry-run on both clips (120 fps conforms to 2.0 s, 30 fps stays 1.0 s)
    cli.call("media", "select", clip30, clip120)
    batch_plan = cli.call("export", "batch", root / "batch-out", "--preset", "custom",
                          "--scope", "selection", "--conform-high-fps", "30", "--dry-run")
    plans_by_name = {Path(item["output"]).name: item["plan"] for item in batch_plan["details"]}
    plan30 = next(plan for name, plan in plans_by_name.items() if "clip30" in name)
    plan120 = next(plan for name, plan in plans_by_name.items() if "clip120" in name)
    assert abs(plan30["duration"] - 1.0) < 0.08, plan30
    assert abs(plan120["duration"] - 2.0) < 0.08, plan120

    # Guided Tutorial for Speed
    tut = cli.call("tutorial", "show", "speed", without_workspace=True)
    assert tut["id"] == "speed" and tut["title"] == "Slow Motion & Freeze Frames", tut


def instagram_grid_cover_notes(cli, root):
    import fcntl
    import struct
    import zlib

    def write_png(path, width, height, rgb):
        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        row = b"\x00" + bytes(rgb) * width
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(row * height)) + chunk(b"IEND", b""))

    media_dir = root / "media"
    media_dir.mkdir()
    photo1 = media_dir / "photo1.png"
    photo2 = media_dir / "photo2.png"
    photo3 = media_dir / "photo3.png"
    write_png(photo1, 120, 150, (210, 110, 60))
    write_png(photo2, 120, 150, (60, 140, 210))
    write_png(photo3, 120, 150, (90, 190, 110))

    # Synthesize a tiny 64x114 2-second vertical H.264 clip (red 0..1s, blue 1..2s)
    reel = media_dir / "reel.mp4"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=red:s=64x114:r=15:d=1",
            "-f", "lavfi", "-i", "color=c=blue:s=64x114:r=15:d=1",
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0[v]",
            "-map", "[v]", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(reel),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", reel, photo1, photo2, photo3)
    cli.call("media", "select", reel)

    # 1. Reel cover set / undo / redo / clear + rejections
    cover_set = cli.call("edit", "reel-cover", "--time", "1.2", "--grid-offset", "0.25")
    assert abs(cover_set["timeSeconds"] - 1.2) < 1e-6, cover_set
    assert abs(cover_set["gridOffset"] - 0.25) < 1e-6, cover_set
    assert len(cover_set["gridCropRect"]) == 4 and cover_set["cleared"] is False, cover_set

    cli.call("history", "undo")
    after_undo = cli.call("workspace", "status")
    assert (after_undo["decisions"].get(str(reel.resolve())) or {}).get("reelCover") is None

    cli.call("history", "redo")
    after_redo = cli.call("workspace", "status")
    assert abs(after_redo["decisions"][str(reel.resolve())]["reelCover"]["timeSeconds"] - 1.2) < 1e-6

    # Validation rejections: still photo, out-of-range offset, out-of-range time
    cli.call("edit", "reel-cover", "--time", "0.5", "--file", photo1, expected=("E_MEDIA", 1))
    cli.call("edit", "reel-cover", "--grid-offset", "2.0", expected=("E_USAGE", 2))
    cli.call("edit", "reel-cover", "--time", "99.0", expected=("E_USAGE", 2))

    # 2. Post Notes set / lock-free get / reset preservation / clear / undo
    notes_res = cli.call(
        "notes", "set",
        "--caption", "Golden hour reel #sunset #city",
        "--alt-text", "Vertical street view at dusk",
    )
    assert notes_res["caption"] == "Golden hour reel #sunset #city"
    assert notes_res["altText"] == "Vertical street view at dusk"
    assert notes_res["isEmpty"] is False
    assert notes_res["metrics"]["hashtagCount"] == 2

    # Lock-free `notes get` succeeds while workspace.json.lock is held exclusively
    lock_file = Path(str(cli.workspace) + ".lock")
    with open(lock_file, "a+b") as lock_handle:
        fcntl.flock(lock_handle.fileno(), fcntl.LOCK_EX)
        try:
            locked_notes = cli.call("notes", "get")
        finally:
            fcntl.flock(lock_handle.fileno(), fcntl.LOCK_UN)
    assert locked_notes["caption"] == notes_res["caption"]
    assert locked_notes["altText"] == notes_res["altText"]

    # Visual `edit reset` clears reelCover AND preserves postNotes!
    cli.call("picture", "set", '{"exposure": 0.4}')
    cli.call("edit", "reset")
    after_reset_status = cli.call("workspace", "status")
    assert (after_reset_status["decisions"].get(str(reel.resolve())) or {}).get("reelCover") is None, after_reset_status
    after_reset = cli.call("notes", "get")
    assert after_reset["caption"] == "Golden hour reel #sunset #city"

    # Re-set reelCover for export test
    cli.call("edit", "reel-cover", "--time", "1.2", "--grid-offset", "0.0")

    # 3. Export Reel with --export-cover and --write-caption
    reel_out = root / "reel-export"
    exp = cli.call(
        "export", "run", reel_out,
        "--preset", "instagram-reel",
        "--export-cover",
        "--write-caption",
    )
    assert exp["failures"] == 0, exp
    cover_path = Path(exp["coverOutput"])
    assert cover_path.is_file() and cover_path.name.endswith("__cover.jpg"), exp
    cover_probe = json.loads(subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "json", str(cover_path)],
        text=True,
    ))
    assert cover_probe["streams"][0]["width"] == 1080 and cover_probe["streams"][0]["height"] == 1920, cover_probe
    # Pixel parity check: compare --export-cover JPEG against `export frame --time 1.2`
    frame_ref = root / "reel-frame-1.2.png"
    cli.call("export", "frame", frame_ref, "--time", "1.2")
    def avg_rgb(img_path):
        raw = subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(img_path), "-vf", "scale=32:57", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
        )
        n = len(raw) // 3
        return (sum(raw[0::3]) / n, sum(raw[1::3]) / n, sum(raw[2::3]) / n)
    cover_rgb = avg_rgb(cover_path)
    frame_rgb = avg_rgb(frame_ref)
    assert cover_rgb[2] > cover_rgb[0] + 40, f"Expected blue cover at 1.2s, got {cover_rgb}"
    assert all(abs(a - b) <= 12 for a, b in zip(cover_rgb, frame_rgb)), (cover_rgb, frame_rgb)

    sidecar_path = Path(exp["captionSidecar"])
    assert sidecar_path.is_file(), exp
    sidecar_text = sidecar_path.read_text(encoding="utf-8")
    assert "Golden hour reel #sunset #city" in sidecar_text and "Alt text: Vertical street view at dusk" in sidecar_text

    # Reject --export-cover / --write-caption with --enqueue, and --export-cover on still photos
    cli.call("export", "run", root / "bad-enqueue", "--preset", "instagram-reel", "--export-cover", "--enqueue", expected=("E_USAGE", 2))
    cli.call("export", "run", root / "bad-caption-enqueue", "--preset", "instagram-reel", "--write-caption", "--enqueue", expected=("E_USAGE", 2))
    cli.call("media", "select", photo1)
    cli.call("export", "run", root / "bad-still-cover", "--preset", "instagram-feed", "--export-cover", expected=("E_EXPORT", 1))

    # Empty notes write no sidecar
    empty_out = root / "empty-notes-export"
    empty_exp = cli.call("export", "run", empty_out, "--preset", "instagram-feed", "--write-caption")
    assert empty_exp["failures"] == 0 and "captionSidecar" not in empty_exp
    assert not list(empty_out.glob("*.txt"))

    # Whitespace-only notes round-trip through CLI without stale state (#1)
    ws_set = cli.call("notes", "set", "--file", photo3, "--caption", "   ")
    assert ws_set["caption"] == "   " and ws_set["isEmpty"] is True, ws_set
    ws_get = cli.call("notes", "get", "--file", photo3)
    assert ws_get["caption"] == "   " and ws_get["isEmpty"] is True, ws_get
    cli.call("notes", "clear", "--file", photo3)
    assert cli.call("notes", "get", "--file", photo3)["caption"] == ""

    # 4. Carousel export, export split, export batch, and multi-output deduplication with --write-caption
    cli.call("notes", "set", "--file", photo1, "--caption", "Carousel story #set", "--alt-text", "First slide")
    cli.call("notes", "set", "--file", photo2, "--alt-text", "Second slide")

    # Multi-output preset (high-def-image: TIFF + JPEG) writes only ONE .txt sidecar (#8)
    cli.call("media", "select", photo1)
    hdi_out = root / "hdi-export"
    hdi = cli.call("export", "run", hdi_out, "--preset", "high-def-image", "--write-caption")
    assert hdi["failures"] == 0, hdi
    hdi_txts = list(hdi_out.glob("*.txt"))
    assert len(hdi_txts) == 1, hdi_txts

    # `export split --write-caption` writes caption.txt in split directory (and rejects --enqueue)
    cli.call("export", "split", root / "bad-split-enqueue", "--slides", "2", "--write-caption", "--enqueue", expected=("E_USAGE", 2))
    split_out = root / "split-export"
    split_res = cli.call("export", "split", split_out, "--slides", "2", "--write-caption")
    assert split_res["failures"] == 0, split_res
    split_sidecar = Path(split_res["captionSidecar"])
    assert split_sidecar.is_file() and split_sidecar.name == "caption.txt"
    assert "Carousel story #set" in split_sidecar.read_text(encoding="utf-8")

    # `export batch --write-caption` writes sidecars for non-empty items (and rejects --enqueue)
    cli.call("media", "select", photo1, photo2, photo3)
    cli.call("export", "batch", root / "bad-batch-enqueue", "--scope", "selection", "--preset", "instagram-feed", "--write-caption", "--enqueue", expected=("E_USAGE", 2))
    batch_out = root / "batch-export"
    batch_res = cli.call("export", "batch", batch_out, "--scope", "selection", "--preset", "instagram-feed", "--write-caption")
    assert batch_res["failures"] == 0, batch_res
    assert len(batch_res["captionSidecars"]) == 2, batch_res

    carousel_out = root / "carousel-export"
    car = cli.call("export", "carousel", carousel_out, "--scope", "selection", "--write-caption")
    assert car["failures"] == 0, car
    car_sidecar = Path(car["captionSidecar"])
    assert car_sidecar.is_file() and car_sidecar.name == "caption.txt"
    car_text = car_sidecar.read_text(encoding="utf-8")
    assert "Carousel story #set" in car_text and "Slide 1: First slide" in car_text and "Slide 2: Second slide" in car_text

    # `debug info` must NOT leak raw postNotes text
    debug_out = root / "debug-info.json"
    cli.call("debug", "info", debug_out)
    debug_raw = debug_out.read_text(encoding="utf-8")
    assert "Carousel story #set" not in debug_raw
    assert "Golden hour reel #sunset #city" not in debug_raw
    assert "Vertical street view at dusk" not in debug_raw

    # `edit reel-cover` after timeline trim rejects --time past trimmed editedDuration (#11)
    cli.call("media", "select", reel)
    trim_split = cli.call("timeline", "split", "1.0")
    cli.call("timeline", "delete", trim_split["segments"][1]["id"])
    cli.call("edit", "reel-cover", "--time", "1.5", expected=("E_USAGE", 2))
    trimmed_cover = cli.call("edit", "reel-cover", "--time", "0.6")
    assert abs(trimmed_cover["timeSeconds"] - 0.6) < 1e-6

    # `workspace relink` migrates postNotes + profileGridOrder and rejects colliding postNotes
    photo_relink = media_dir / "photo1-relinked.png"
    write_png(photo_relink, 120, 150, (210, 110, 60))
    photo_collide = media_dir / "photo-collide.png"
    write_png(photo_collide, 120, 150, (210, 110, 60))
    ws_path = Path(cli.workspace)
    ws_data = json.loads(ws_path.read_text(encoding="utf-8"))
    ws_data["state"]["profileGridOrder"] = {"__session__": [str(photo1.resolve()), str(photo2.resolve())]}
    ws_data["state"].setdefault("postNotes", {})[str(photo_collide.resolve())] = {"caption": "Existing notes", "altText": ""}
    ws_path.write_text(json.dumps(ws_data), encoding="utf-8")
    # Collision check: photo_collide is outside workspace.files but has postNotes -> relink must fail
    cli.call("workspace", "relink", photo1, photo_collide, expected=("E_MEDIA", 1))
    # Valid relink photo1 -> photo_relink migrates postNotes and profileGridOrder
    cli.call("workspace", "relink", photo1, photo_relink)
    relinked_notes = cli.call("notes", "get", "--file", photo_relink)
    assert relinked_notes["caption"] == "Carousel story #set"
    ws_after_relink = json.loads(ws_path.read_text(encoding="utf-8"))
    assert str(photo_relink.resolve()) in ws_after_relink["state"]["profileGridOrder"]["__session__"]
    assert str(photo1.resolve()) not in ws_after_relink["state"]["profileGridOrder"]["__session__"]

    # `notes clear` + `history undo`
    cli.call("notes", "clear", "--file", photo_relink)
    assert cli.call("notes", "get", "--file", photo_relink)["isEmpty"] is True
    cli.call("history", "undo")
    assert cli.call("notes", "get", "--file", photo_relink)["caption"] == "Carousel story #set"

    # Re-select 3 photos for Profile Grid test below
    cli.call("media", "select", photo_relink, photo2, photo3)

    # Clear reel cover cleanly
    cleared = cli.call("edit", "reel-cover", "--file", reel, "--clear")
    assert cleared["cleared"] is True

    # 5. Profile Grid view preview / layout / ui action / layout-reset
    cli.call("view", "preview", "multi", "--style", "profile-grid", "--grid-aspect", "4:5")
    layout = cli.call("view", "layout", "--width", "900", "--height", "700")
    assert layout["multiStyle"] == "profileGrid", layout
    assert layout["profileGridAspect"] == "4:5", layout
    assert layout["profileGridColumns"] == 3, layout
    assert len(layout["profileGridCells"]) == 3, layout
    assert len(layout["profileGridFiles"]) == 3, layout

    ui_on = cli.call("ui", "action", "profile-grid", "--value", "3:4")
    assert ui_on["state"]["multiStyle"] == "profileGrid" and ui_on["state"]["profileGridAspect"] == "3:4"
    ui_off = cli.call("ui", "action", "profile-grid", "--value", "off")
    assert ui_off["state"]["multiStyle"] == "compare"

    cli.call("view", "layout-reset")
    reset_layout = cli.call("view", "layout", "--width", "900", "--height", "700")
    assert reset_layout["multiStyle"] == "compare" and reset_layout["profileGridAspect"] == "3:4"

    # 6. Settings CLI round-trip for export.photosAlbum and export.copyCaptionAfterExport
    settings_dir = root / "settings"
    settings_env = {**os.environ, "LUTTY_SETTINGS_DIR": str(settings_dir)}

    def run_settings(*args):
        proc = subprocess.run(
            [str(cli.binary), "--json", *args],
            capture_output=True, text=True, check=True, env=settings_env,
        )
        payload = json.loads(proc.stdout)
        assert payload["ok"] is True, payload
        return payload["result"]

    assert run_settings("settings", "get", "export.photosAlbum")["value"] is None
    assert run_settings("settings", "get", "export.copyCaptionAfterExport")["value"] is False
    run_settings("settings", "set", "export.photosAlbum", "Lutty Exports")
    run_settings("settings", "set", "export.copyCaptionAfterExport", "true")
    assert run_settings("settings", "get", "export.photosAlbum")["value"] == "Lutty Exports"
    assert run_settings("settings", "get", "export.copyCaptionAfterExport")["value"] is True
    run_settings("settings", "reset", "export.photosAlbum")
    run_settings("settings", "reset", "export.copyCaptionAfterExport")
    assert run_settings("settings", "get", "export.photosAlbum")["value"] is None
    assert run_settings("settings", "get", "export.copyCaptionAfterExport")["value"] is False


def depth_effects(cli, root):
    import zlib

    def write_png(path, width=32, height=24):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes([40, 120, 200]) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    still = root / "depth-still.png"
    write_png(still)
    cli.call("workspace", "init")
    cli.call("media", "add", str(still))

    # depth status on unanalyzed file
    status = cli.call("depth", "status")
    assert status["cached"] is False, status
    assert status["cameraAuxiliaryAvailable"] is False, status

    # depth blur configuration & round-trip
    blur = cli.call(
        "depth", "blur",
        "--amount", "0.45", "--focus", "0.24", "--range", "0.20",
        "--highlight-boost", "0.35", "--aperture", "7-blade", "--edge-protect", "0.8"
    )
    depth = blur["edits"][0]["depth"]
    assert abs(depth["blur"]["amount"] - 0.45) < 1e-6, depth
    assert abs(depth["blur"]["focus"] - 0.24) < 1e-6, depth
    assert depth["blur"]["aperture"] == "sevenBlade", depth
    assert depth["blur"]["focusMode"] == "manual", depth

    # depth haze configuration
    haze = cli.call("depth", "haze", "--amount", "0.30", "--start", "0.40", "--falloff", "0.50", "--tint", "0.12")
    depth2 = haze["edits"][0]["depth"]
    assert abs(depth2["haze"]["amount"] - 0.30) < 1e-6, depth2
    assert abs(depth2["haze"]["tint"] - 0.12) < 1e-6, depth2

    # picture show carries depth; edit recipe updates picture.depth
    pic = cli.call("picture", "show")["picture"]
    assert abs(pic["depth"]["blur"]["amount"] - 0.45) < 1e-6, pic
    cli.call("edit", "recipe", json.dumps({
        "picture": {
            "depth": {
                "blur": {"amount": 0.6, "aperture": "oval", "focusMode": "auto-foreground"},
                "haze": {"amount": 0.2, "tint": -0.25},
            }
        }
    }))
    pic2 = cli.call("picture", "show")["picture"]
    assert abs(pic2["depth"]["blur"]["amount"] - 0.6) < 1e-6, pic2
    assert pic2["depth"]["blur"]["aperture"] == "oval", pic2
    assert pic2["depth"]["blur"]["focusMode"] == "autoForeground", pic2
    assert abs(pic2["depth"]["haze"]["tint"] - (-0.25)) < 1e-6, pic2

    # Portable edit recipe save uses version 8 for depth edits
    recipe_path = root / "depth.luttyrecipe"
    saved = cli.call("recipe", "save", "Depth Recipe", str(recipe_path), "--groups", "picture")
    assert saved["recipe"]["version"] == 8, saved

    # depth blur/haze reset clears depth cleanly
    cli.call("depth", "blur", "--reset")
    cli.call("depth", "haze", "--reset")
    pic3 = cli.call("picture", "show")["picture"]
    assert "depth" not in pic3, pic3

    # edit recipe accepts blur.keyframes without unknown-key error
    cli.call("edit", "recipe", json.dumps({
        "picture": {
            "depth": {
                "blur": {
                    "amount": 0.4,
                    "keyframes": [
                        {"sourceTime": 0.5, "focusDepth": 0.2},
                        {"sourceTime": 2.0, "focusDepth": 0.8},
                    ],
                }
            }
        }
    }))
    pic_kf = cli.call("picture", "show")["picture"]
    assert len(pic_kf["depth"]["blur"]["keyframes"]) == 2, pic_kf
    cli.call("depth", "blur", "--reset")

    # Create a synthetic JPEG with embedded camera auxiliary disparity (Plan 94, zero ML weights needed).
    aux_jpg = root / "depth-camera-aux.jpg"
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
    proc = subprocess.run(["swift", "-", str(aux_jpg)], input=aux_script, text=True, capture_output=True)
    assert proc.returncode == 0 and aux_jpg.is_file(), f"Failed to synthesize aux JPEG: {proc.stderr}"

    cli.call("media", "add", str(aux_jpg))
    cli.call("media", "select", str(aux_jpg))

    aux_status = cli.call("depth", "status")
    assert aux_status["cameraAuxiliaryAvailable"] is True, aux_status

    analyzed = cli.call("depth", "analyze")
    assert analyzed["origin"] == "camera", analyzed
    assert analyzed["framesAnalyzed"] == 1 and analyzed["model"] == "apple.imageio.auxiliary.disparity", analyzed

    depth_png = root / "exported-depth.png"
    exported = cli.call("depth", "export", str(depth_png))
    assert depth_png.is_file(), exported
    assert exported["width"] == 32 and exported["height"] == 24, exported
    png_bytes = depth_png.read_bytes()
    assert png_bytes[:8] == b"\x89PNG\r\n\x1a\n" and png_bytes[24] == 16 and png_bytes[25] == 0, "Expected 16-bit grayscale PNG"

    # depth blur --focus-point and --dry-run on camera-auxiliary photo
    dry = cli.call("depth", "blur", "--focus-point", "0.2,0.5", "--amount", "0.5", "--dry-run")
    assert dry["dryRun"] is True, dry
    assert dry["edits"][0]["depth"]["blur"]["focusMode"] == "point", dry
    assert dry["edits"][0]["depth"]["blur"]["focusPoint"] == [0.2, 0.5], dry
    assert "depth" not in cli.call("picture", "show")["picture"]

    picked = cli.call("depth", "blur", "--focus-point", "0.8,0.5", "--amount", "0.5")
    assert picked["edits"][0]["depth"]["blur"]["focusMode"] == "point", picked
    assert picked["edits"][0]["depth"]["blur"]["focusPoint"] == [0.8, 0.5], picked

    # mask set --kind depth with range flags & invalid --near > --far rejection
    cli.call("style", "layers", "add", "warm")
    mask_res = cli.call("mask", "set", "--layer", "0", "--kind", "depth", "--near", "0.1", "--far", "0.6", "--falloff", "0.25")
    assert mask_res["kind"] == "depth", mask_res
    assert mask_res["origin"] == "camera", mask_res
    cli.call("mask", "set", "--layer", "0", "--kind", "depth", "--near", "0.8", "--far", "0.2", expected=("E_USAGE", 2))

    # ui action mask-select depth + F / D shortcuts + Escape / page switch / selection change clearing pickingFocusPoint
    masked = cli.call("ui", "action", "mask-select", "--value", json.dumps({"kind": "depth", "layer": 0}))
    assert masked["state"]["styleLayers"][0]["smartMask"]["kind"] == "depth", masked
    cli.call("view", "page", "picture")
    f_state = cli.call("ui", "action", "key", "--value", json.dumps({"key": "f"}))["state"]
    assert f_state["shortcutAction"] == "pickFocusPoint", f_state
    assert f_state["pickingFocusPoint"] is True, f_state
    d_state = cli.call("ui", "action", "key", "--value", json.dumps({"key": "d"}))["state"]
    assert d_state["shortcutAction"] == "toggleDepthOverlay", d_state
    assert d_state["depthOverlay"] == "depthMap", d_state

    # Escape clears pickingFocusPoint on Picture tab
    esc_state = cli.call("ui", "action", "key", "--value", json.dumps({"key": "escape"}))["state"]
    assert esc_state["pickingFocusPoint"] is False, esc_state

    # Page switch clears pickingFocusPoint
    cli.call("ui", "action", "key", "--value", json.dumps({"key": "f"}))
    page_state = cli.call("ui", "action", "key", "--value", json.dumps({"key": "1"}))["state"]
    assert page_state["pickingFocusPoint"] is False, page_state

    # Selection change clears pickingFocusPoint
    cli.call("view", "page", "picture")
    cli.call("ui", "action", "key", "--value", json.dumps({"key": "f"}))
    sel_state = cli.call("ui", "action", "key", "--value", json.dumps({"key": "d", "file": str(still)}))["state"]
    assert sel_state["pickingFocusPoint"] is False, sel_state

    # ModelPreflight structured model-missing failure on export batch when depth model is absent (Plan 74, UX-215)
    cli.call("media", "select", str(aux_jpg))
    empty_models_env = {
        **os.environ,
        "LUTTY_MODELS_DIR": str(root / "empty-models"),
        "LUTTY_BUNDLED_MODELS_DIR": "none",
    }
    preflight_proc = subprocess.run(
        [cli.binary, "--json", "--workspace", str(cli.workspace),
         "export", "batch", str(root / "preflight-out"), "--scope", "current", "--preset", "prototype", "--dry-run"],
        capture_output=True, text=True, timeout=30, env=empty_models_env,
    )
    assert preflight_proc.returncode == 1, (preflight_proc.returncode, preflight_proc.stdout, preflight_proc.stderr)
    preflight_env = json.loads(preflight_proc.stdout)
    assert preflight_env["ok"] is False, preflight_env
    assert preflight_env["error"]["code"] == "model-missing", preflight_env
    assert "depth-anything-v2-small" in preflight_env["error"]["missingModels"], preflight_env
    assert "lutty-cli models fetch depth-anything-v2-small" in preflight_env["error"]["fetchCommand"], preflight_env
    assert "lutty-cli models fetch" in preflight_env["error"]["message"], preflight_env


def retouch_brushes(cli, root):
    import struct
    import zlib

    def write_png(path, width, height, pixel_fn):
        rows = bytearray()
        for y in range(height):
            rows.append(0)
            for x in range(width):
                r, g, b = pixel_fn(x, y)
                rows.extend((r, g, b, 255))

        def chunk(tag, data):
            return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

        ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
        png = (
            b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", zlib.compress(bytes(rows)))
            + chunk(b"IEND", b"")
        )
        path.write_bytes(png)

    cli.call("workspace", "init")
    sky = root / "sky-dust.png"
    # Flat sky with two dark sensor dust spots at (20, 32) and (44, 24) (top-down PNG y).
    def sky_pixel(x, y):
        if (x - 20) ** 2 + (y - 32) ** 2 <= 3 or (x - 44) ** 2 + (y - 24) ** 2 <= 3:
            return (60, 75, 95)
        return (175, 200, 230)

    write_png(sky, 64, 64, sky_pixel)
    cli.call("media", "add", sky)
    cli.call("grade", "auto", "off")

    # 1. Read-only list & find-dust leave workspace untouched.
    baseline = digest(cli.workspace)
    listed = cli.call("picture", "retouch", "list")
    assert listed["spots"] == [] and listed["operations"] == []
    scan = cli.call("picture", "retouch", "find-dust", "--sensitivity", "0.6")
    assert len(scan["candidates"]) >= 1 and scan["accepted"] == 0
    assert digest(cli.workspace) == baseline

    # 2. Legacy spot add still works identically.
    spot_res = cli.call("picture", "retouch", "add", "--x", "0.3125", "--y", "0.5", "--radius", "0.05",
                        "--mode", "clone", "--source-x", "0.75", "--source-y", "0.5")
    spot_id = spot_res["spot"]["id"]
    assert len(spot_res["spots"]) == 1

    # 3. add-stroke (heal), add-brush (dodge), add-patch
    stroke_res = cli.call(
        "picture", "retouch", "add-stroke",
        "--tool", "heal",
        "--points", "[[0.25,0.4],[0.30,0.42],[0.35,0.41]]",
        "--source-x", "0.65", "--source-y", "0.4",
        "--radius", "0.04", "--hardness", "0.6", "--aligned", "true",
    )
    stroke_id = stroke_res["operation"]["stroke"]["_0"]["id"]
    assert len(stroke_res["operations"]) == 1

    brush_res = cli.call(
        "picture", "retouch", "add-brush",
        "--tool", "dodge", "--range", "midtones", "--strength", "0.4",
        "--points", "[[0.5,0.5],[0.55,0.52]]", "--radius", "0.05",
    )
    brush_id = brush_res["operation"]["stroke"]["_0"]["id"]
    assert len(brush_res["operations"]) == 2

    patch_res = cli.call(
        "picture", "retouch", "add-patch",
        "--contour", "[[0.15,0.15],[0.30,0.15],[0.30,0.30],[0.15,0.30]]",
        "--source-x", "0.65", "--source-y", "0.22",
        "--mode", "source-to-dest", "--feather", "0.15",
    )
    patch_id = patch_res["operation"]["patch"]["_0"]["id"]
    assert len(patch_res["operations"]) == 3

    # 4. set opacity/visible on operation
    set_res = cli.call("picture", "retouch", "set", brush_id, "--opacity", "0.5", "--visible", "false")
    assert set_res["operation"]["stroke"]["_0"]["opacity"] == 0.5
    assert set_res["operation"]["stroke"]["_0"]["visible"] is False

    # 5. Recipe v9 save & apply with --groups retouch on a second still
    recipe_path = root / "retouch-v9.json"
    saved = cli.call("recipe", "save", "Retouch V9", recipe_path, "--groups", "retouch")
    assert saved["recipe"]["version"] == 9
    second = root / "second.png"
    write_png(second, 64, 64, lambda x, y: (150, 160, 170))
    cli.call("media", "add", second)
    cli.call("media", "select", second)
    cli.call("edit", "recipe", "--recipe-file", recipe_path, "--groups", "retouch")
    second_list = cli.call("picture", "retouch", "list")
    assert len(second_list["spots"]) == 1 and len(second_list["operations"]) == 3

    # 6. find-dust --accept, remove, clear, and history undo/redo on first image
    cli.call("media", "select", sky)
    accepted = cli.call("picture", "retouch", "find-dust", "--sensitivity", "0.6", "--accept", "--max", "4")
    assert accepted["accepted"] >= 1
    total_before_remove = len(accepted["operations"])
    removed = cli.call("picture", "retouch", "remove", patch_id)
    assert len(removed["operations"]) == total_before_remove - 1

    cleared = cli.call("picture", "retouch", "clear")
    assert cleared["spots"] == [] and cleared["operations"] == []
    cli.call("history", "undo")
    restored = cli.call("picture", "retouch", "list")
    assert len(restored["spots"]) == 1 and restored["spots"][0]["id"] == spot_id
    assert len(restored["operations"]) == total_before_remove - 1
    cli.call("history", "redo")
    assert cli.call("picture", "retouch", "list")["operations"] == []
    assert stroke_id != brush_id

    # 7. Spot Heal add-stroke resolves and persists sourceOffset on commit; strict validation rejects bad flags.
    spot_heal_res = cli.call(
        "picture", "retouch", "add-stroke",
        "--tool", "spot-heal", "--points", "[[0.3125,0.5]]", "--radius", "0.04",
    )
    sh_payload = spot_heal_res["operation"]["stroke"]["_0"]
    assert sh_payload.get("sourceOffset") is not None, f"Spot Heal must persist resolved sourceOffset: {sh_payload}"

    # Reject --start/--end on stills
    cli.call(
        "picture", "retouch", "add-brush",
        "--tool", "dodge", "--points", "[[0.5,0.5]]", "--start", "0.5", "--end", "1.5",
        expected=("E_USAGE", 2),
    )
    # Reject inapplicable flags on picture retouch set
    sh_id = sh_payload["id"]
    cli.call("picture", "retouch", "set", sh_id, "--feather", "0.2", expected=("E_USAGE", 2))
    cli.call("picture", "retouch", "set", sh_id, "--strength", "0.5", expected=("E_USAGE", 2))
    dodge_res = cli.call("picture", "retouch", "add-brush", "--tool", "dodge", "--points", "[[0.5,0.5]]")
    dodge_id = dodge_res["operation"]["stroke"]["_0"]["id"]
    cli.call("picture", "retouch", "set", dodge_id, "--source-x", "0.2", "--source-y", "0.2", expected=("E_USAGE", 2))

    # 8. Backward-compatible decoding of legacy pre-Milestone-3 WorkspaceHistory retouch entries
    #    ({"retouch": {}} and {"retouch": {"_0": [...]}}).
    cli.call("picture", "retouch", "clear")
    legacy_spot = {
        "id": str(uuid4()).upper(),
        "mode": "clone",
        "center": [0.35, 0.5],
        "radius": 0.04,
        "feather": 0.4,
        "opacity": 1.0,
        "sourceOffset": [0.25, 0.0],
    }
    ws_data = json.loads(cli.workspace.read_text(encoding="utf-8"))
    ws_state = ws_data["state"]
    sky_key = str(sky)
    ws_state.setdefault("decisions", {}).setdefault(sky_key, {})["retouch"] = [legacy_spot]
    ws_state["decisions"][sky_key].pop("retouchOperations", None)
    ws_state["history"] = {
        "sequence": 1,
        "applied": [
            {
                "sequence": 1,
                "command": "picture retouch add",
                "field": "retouch",
                "patches": [
                    {
                        "file": sky_key,
                        "before": {"retouch": {}},
                        "after": {"retouch": {"_0": [legacy_spot]}},
                        "hadDecision": True,
                    }
                ],
            }
        ],
        "undone": [],
    }
    cli.workspace.write_text(json.dumps(ws_data), encoding="utf-8")
    listed_hist = cli.call("history", "list")
    assert len(listed_hist["undo"]) == 1
    cli.call("history", "undo")
    after_legacy_undo = cli.call("picture", "retouch", "list")
    assert after_legacy_undo["spots"] == [] and after_legacy_undo["operations"] == []
    cli.call("history", "redo")
    after_legacy_redo = cli.call("picture", "retouch", "list")
    assert len(after_legacy_redo["spots"]) == 1 and after_legacy_redo["spots"][0]["id"] == legacy_spot["id"]


def stream_cli(cli, root):
    # 1. stream sizes (works without workspace)
    sizes = cli.call("stream", "sizes", without_workspace=True)
    assert sizes["defaultPreset"] == "full-hd", sizes
    assert sizes["defaultSize"] == "1920×1080", sizes
    preset_ids = [p["id"] for p in sizes["presets"]]
    assert preset_ids == ["full-hd", "hd", "qhd", "4k", "vertical", "square", "custom"], preset_ids
    assert sizes["frameRates"] == [30, 60], sizes
    assert sizes["defaultFrameRate"] == 30, sizes
    assert sizes["customBounds"]["evenOnly"] is True, sizes
    for preset in sizes["presets"]:
        assert {"id", "title", "aspect", "isDefault", "summary"} <= set(preset.keys()), preset
        if preset["id"] == "custom":
            assert "width" not in preset and "height" not in preset, preset
        else:
            assert preset["width"] % 2 == 0 and preset["height"] % 2 == 0, preset

    # 2. stream status (works without workspace and with initialized workspace)
    status = cli.call("stream", "status", without_workspace=True)
    assert isinstance(status["virtualDisplayRuntimeAvailable"], bool), status
    assert isinstance(status["displays"], list), status
    assert isinstance(status["activeVirtualDisplayIDs"], list), status
    assert status["fallbackOrder"] == ["virtual-display", "real-display", "output-window"], status
    assert status["onAir"] is False, status
    assert status["configuration"]["preset"] == "full-hd", status
    assert status["configuration"]["width"] == 1920 and status["configuration"]["height"] == 1080, status
    for disp in status["displays"]:
        assert {
            "displayID", "name", "widthPixels", "heightPixels",
            "pointPixelScale", "refreshRateHz", "isMain", "isVirtual",
        } <= set(disp.keys()), disp

    # 3. stream help for all supported apps + invalid app error
    for app in ("zoom", "teams", "meet", "slack", "other"):
        guide = cli.call("stream", "help", app, without_workspace=True)
        assert guide["app"] == app, guide
        assert guide["shareTargetName"] == "Lutty Stream", guide
        assert isinstance(guide["steps"], list) and len(guide["steps"]) >= 2, guide
        assert any("Lutty Stream" in step for step in guide["steps"]), guide
        assert isinstance(guide["audioNote"], str) and guide["audioNote"].strip(), guide
        assert isinstance(guide["cameraTip"], str) and guide["cameraTip"].strip(), guide
        assert isinstance(guide["notes"], list) and guide["notes"], guide
        if app == "zoom":
            assert any("Optimize for video clip" in step for step in guide["steps"]), guide
        if app == "teams":
            assert any("Include sound" in step for step in guide["steps"]), guide

    cli.call("stream", "help", "bogus", expected=("E_USAGE", 2), without_workspace=True)

    # 4. ui action Stream controls (with initialized workspace)
    cli.call("workspace", "init")
    ws_status = cli.call("stream", "status")
    assert ws_status["onAir"] is False and ws_status["configuration"]["preset"] == "full-hd", ws_status

    size_hd = cli.call("ui", "action", "stream.set-size", "--value", "1280x720")["state"]
    assert size_hd["page"] == "record" and size_hd["recordSection"] == "stream", size_hd
    assert size_hd["stream"]["width"] == 1280 and size_hd["stream"]["height"] == 720, size_hd["stream"]
    assert size_hd["stream"]["preset"] == "hd" and size_hd["stream"]["formatted"] == "1280×720", size_hd["stream"]

    size_4k = cli.call("ui", "action", "stream.set-size", "--value", "4k")["state"]
    assert size_4k["stream"]["width"] == 3840 and size_4k["stream"]["height"] == 2160, size_4k["stream"]
    assert size_4k["stream"]["preset"] == "4k" and size_4k["stream"]["formatted"] == "3840×2160", size_4k["stream"]

    size_obj = cli.call("ui", "action", "stream.set-size", "--value", json.dumps({"width": 1600, "height": 900}))["state"]
    assert size_obj["stream"]["width"] == 1600 and size_obj["stream"]["height"] == 900, size_obj["stream"]
    assert size_obj["stream"]["preset"] == "custom" and size_obj["stream"]["formatted"] == "1600×900", size_obj["stream"]

    # Odd dimension, unsupported fps, invalid output mode, and unknown connect app must fail cleanly with E_USAGE
    cli.call("ui", "action", "stream.set-size", "--value", "1921x1080", expected=("E_USAGE", 2))
    cli.call("ui", "action", "stream.set-fps", "--value", "24", expected=("E_USAGE", 2))
    cli.call("ui", "action", "stream.set-output-mode", "--value", "invalid-mode", expected=("E_USAGE", 2))
    cli.call("ui", "action", "stream.set-connect-app", "--value", "discord", expected=("E_USAGE", 2))

    fps60 = cli.call("ui", "action", "stream.set-fps", "--value", "60")["state"]
    assert fps60["stream"]["fps"] == 60, fps60["stream"]

    for mode in ("automatic", "virtual-display", "real-display", "output-window"):
        mode_state = cli.call("ui", "action", "stream.set-output-mode", "--value", mode)["state"]
        assert mode_state["stream"]["outputMode"] == mode, mode_state["stream"]

    on_air = cli.call("ui", "action", "stream.on-air")["state"]
    assert on_air["stream"]["onAir"] is True, on_air["stream"]
    assert on_air["recordStudio"].get("suspensionReason") is None, on_air["recordStudio"]

    off_air = cli.call("ui", "action", "stream.off-air")["state"]
    assert off_air["stream"]["onAir"] is False, off_air["stream"]

    toggled_on = cli.call("ui", "action", "stream.toggle-on-air")["state"]
    assert toggled_on["stream"]["onAir"] is True, toggled_on["stream"]
    toggled_cycle = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "stream.toggle-on-air", "value": None},
            {"action": "stream.toggle-on-air", "value": None},
        ])
    )["state"]
    assert toggled_cycle["stream"]["onAir"] is False, toggled_cycle["stream"]

    safe_on = cli.call("ui", "action", "stream.toggle-safe-area")["state"]
    assert safe_on["stream"]["showSafeArea"] is True, safe_on["stream"]
    safe_off = cli.call("ui", "action", "stream.toggle-safe-area", "--value", "off")["state"]
    assert safe_off["stream"]["showSafeArea"] is False, safe_off["stream"]

    guard_off = cli.call("ui", "action", "stream.toggle-pointer-guard")["state"]
    assert guard_off["stream"]["pointerGuard"] is False, guard_off["stream"]
    guard_on = cli.call("ui", "action", "stream.toggle-pointer-guard", "--value", "on")["state"]
    assert guard_on["stream"]["pointerGuard"] is True, guard_on["stream"]

    rec_on = cli.call("ui", "action", "stream.toggle-record-too")["state"]
    assert rec_on["stream"]["recordToo"] is True, rec_on["stream"]
    rec_off = cli.call("ui", "action", "stream.toggle-record-too", "--value", "off")["state"]
    assert rec_off["stream"]["recordToo"] is False, rec_off["stream"]

    teams_app = cli.call("ui", "action", "stream.set-connect-app", "--value", "teams")["state"]
    assert teams_app["stream"]["connectApp"] == "teams", teams_app["stream"]

    seq_stream = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "record.pause-preview", "value": "on"},
            {"action": "stream.set-size", "value": "1280x720"},
            {"action": "stream.set-fps", "value": 60},
            {"action": "stream.set-output-mode", "value": "output-window"},
            {"action": "stream.on-air", "value": None},
            {"action": "stream.toggle-safe-area", "value": "on"},
            {"action": "stream.toggle-pointer-guard", "value": "off"},
            {"action": "stream.toggle-record-too", "value": "on"},
            {"action": "stream.set-connect-app", "value": "teams"},
        ])
    )["state"]
    assert seq_stream["stream"]["onAir"] is True, seq_stream["stream"]
    assert seq_stream["stream"]["preset"] == "hd" and seq_stream["stream"]["fps"] == 60, seq_stream["stream"]
    assert seq_stream["stream"]["outputMode"] == "output-window", seq_stream["stream"]
    assert seq_stream["stream"]["showSafeArea"] is True, seq_stream["stream"]
    assert seq_stream["stream"]["pointerGuard"] is False, seq_stream["stream"]
    assert seq_stream["stream"]["recordToo"] is True, seq_stream["stream"]
    assert seq_stream["stream"]["connectApp"] == "teams", seq_stream["stream"]
    # Going On Air overrides preview pause in RecordMonitorPolicy
    assert seq_stream["recordStudio"].get("suspensionReason") is None, seq_stream["recordStudio"]

    paused_off_air = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "record.pause-preview", "value": "on"},
            {"action": "stream.off-air", "value": None},
        ])
    )["state"]
    assert paused_off_air["stream"]["onAir"] is False, paused_off_air["stream"]
    assert paused_off_air["recordStudio"].get("suspensionReason") == "pausedByUser", paused_off_air["recordStudio"]

    # Verify `stream status --workspace FILE` reflects persisted workspace StreamState cleanly
    ws_data = json.loads(cli.workspace.read_text(encoding="utf-8"))
    ws_data["state"]["stream"] = {
        "onAir": True,
        "width": 2560,
        "height": 1440,
        "preset": "qhd",
        "fps": 60,
        "showSafeArea": True,
        "pointerGuard": False,
        "recordToo": True,
        "connectApp": "meet",
        "outputMode": "real-display",
    }
    cli.workspace.write_text(json.dumps(ws_data), encoding="utf-8")
    roundtrip_status = cli.call("stream", "status")
    assert roundtrip_status["onAir"] is True, roundtrip_status
    cfg = roundtrip_status["configuration"]
    assert cfg["width"] == 2560 and cfg["height"] == 1440 and cfg["preset"] == "qhd", cfg
    assert cfg["fps"] == 60 and cfg["outputMode"] == "real-display" and cfg["connectApp"] == "meet", cfg
    assert cfg["showSafeArea"] is True and cfg["pointerGuard"] is False and cfg["recordToo"] is True, cfg

    # 5. Command Palette integration for Stream
    palette_hits = cli.call("palette", "search", "virtual display", without_workspace=True)
    hit_ids = [hit["id"] for hit in palette_hits]
    assert "control:recordStream" in hit_ids, palette_hits
    stream_idx = hit_ids.index("control:recordStream")
    jumped = cli.call(
        "ui", "action", "palette",
        "--value", json.dumps({"query": "virtual display", "run": stream_idx}),
    )["state"]
    assert jumped["page"] == "record" and jumped["recordSection"] == "stream", jumped
    assert jumped["paletteDestination"] == "control:recordStream", jumped
    assert jumped["stream"] is not None, jumped


def automation_workflow_graph(cli, root):
    import fcntl

    def write_solid_png(path, width, height, rgb):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    def uid():
        return str(uuid4()).upper()

    # 1. Starter templates command (workspace-independent) returns all 3 valid branching templates.
    templates_resp = cli.call("automation", "graph", "templates", without_workspace=True)
    templates = templates_resp["templates"]
    assert len(templates) == 3, templates_resp
    for index, entry in enumerate(templates):
        assert entry["name"] and entry["summary"]["hasGraph"] is True, entry
        assert entry["summary"]["branchNodeCount"] >= 1, entry
        template_file = root / f"template-{index}.json"
        template_file.write_text(json.dumps(entry["workflow"]))
        validated = cli.call("automation", "validate", template_file, without_workspace=True)
        assert validated["version"] == 18 and validated["hasGraph"] is True, validated

    # 2. Linear v1 workflow graph inspection (materialized without explicit graph).
    linear_step_id = uid()
    linear_file = root / "linear-v1.json"
    linear_file.write_text(json.dumps({
        "id": uid(),
        "version": 1,
        "name": "Linear Exposure",
        "steps": [{
            "id": linear_step_id,
            "title": "Lift Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.4},
        }],
    }))
    linear_inspected = cli.call("automation", "graph", "inspect", linear_file, without_workspace=True)
    assert linear_inspected["hasExplicitGraph"] is False, linear_inspected
    assert linear_inspected["hasBranchingGraph"] is False, linear_inspected
    assert linear_inspected["linearEquivalentStepCount"] == 1, linear_inspected
    assert "hasGraph" not in linear_inspected["workflow"], linear_inspected["workflow"]
    assert len(linear_inspected["topologicalOrder"]) == 2, linear_inspected

    # 2b. Deterministic UUIDs across repeated linear graph inspect calls + graph set round-trip using inspected node ID.
    linear_inspected_2 = cli.call("automation", "graph", "inspect", linear_file, without_workspace=True)
    assert linear_inspected["topologicalOrder"] == linear_inspected_2["topologicalOrder"], (linear_inspected, linear_inspected_2)
    assert linear_inspected["graph"] == linear_inspected_2["graph"]
    linear_step_node_id = next(n["id"] for n in linear_inspected["graph"]["nodes"] if n["kind"]["kind"] == "step")
    linear_disabled_out = root / "linear-disabled.json"
    cli.call("automation", "graph", "set", linear_file, linear_disabled_out,
             "--node-id", linear_step_node_id, "--enabled", "false",
             without_workspace=True)
    linear_disabled_inspected = cli.call("automation", "graph", "inspect", linear_disabled_out, without_workspace=True)
    assert linear_disabled_inspected["hasExplicitGraph"] is True and linear_disabled_inspected["hasBranchingGraph"] is True, linear_disabled_inspected
    disabled_node = next(n for n in linear_disabled_inspected["graph"]["nodes"] if n["id"] == linear_step_node_id)
    assert disabled_node["enabled"] is False, disabled_node

    # 3. Branched v18 workflow (Filter: reject cullMark == reject; If/Else: orientation == portrait).
    input_id = uid()
    filter_id = uid()
    branch_id = uid()
    true_step_node_id = uid()
    false_step_node_id = uid()
    true_export_id = uid()
    false_export_id = uid()

    branched_graph = {
        "nodes": [
            {"id": input_id, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
            {
                "id": filter_id,
                "kind": {
                    "kind": "filter",
                    "condition": {
                        "kind": "not",
                        "condition": {
                            "kind": "predicate",
                            "predicate": {"kind": "cullMark", "op": "equals", "values": ["reject"]},
                        },
                    },
                },
                "title": "Skip Rejects",
                "enabled": True,
                "position": {"x": 200, "y": 0},
            },
            {
                "id": branch_id,
                "kind": {
                    "kind": "ifElse",
                    "condition": {
                        "kind": "predicate",
                        "predicate": {"kind": "orientation", "op": "equals", "value": "portrait"},
                    },
                },
                "title": "Is Portrait?",
                "enabled": True,
                "position": {"x": 400, "y": 0},
            },
            {
                "id": true_step_node_id,
                "kind": {
                    "kind": "step",
                    "step": {
                        "id": uid(),
                        "title": "Warm Exposure",
                        "dependencyNames": {},
                        "picture": {"exposure": 0.6},
                    },
                },
                "title": "Warm Exposure",
                "enabled": True,
                "position": {"x": 650, "y": -100},
            },
            {
                "id": true_export_id,
                "kind": {
                    "kind": "exportPreset",
                    "target": {"presetID": "instagram-feed", "kind": "photo"},
                },
                "title": "Export Feed",
                "enabled": True,
                "position": {"x": 900, "y": -100},
            },
            {
                "id": false_step_node_id,
                "kind": {
                    "kind": "step",
                    "step": {
                        "id": uid(),
                        "title": "Cool Contrast",
                        "dependencyNames": {},
                        "picture": {"contrast": 0.35},
                    },
                },
                "title": "Cool Contrast",
                "enabled": True,
                "position": {"x": 650, "y": 100},
            },
            {
                "id": false_export_id,
                "kind": {
                    "kind": "exportPreset",
                    "target": {"presetID": "instagram-story", "kind": "photo"},
                },
                "title": "Export Story",
                "enabled": True,
                "position": {"x": 900, "y": 100},
            },
        ],
        "edges": [
            {"id": uid(), "fromNode": input_id, "fromPort": "out", "toNode": filter_id, "toPort": "in"},
            {"id": uid(), "fromNode": filter_id, "fromPort": "out", "toNode": branch_id, "toPort": "in"},
            {"id": uid(), "fromNode": branch_id, "fromPort": "true", "toNode": true_step_node_id, "toPort": "in"},
            {"id": uid(), "fromNode": true_step_node_id, "fromPort": "out", "toNode": true_export_id, "toPort": "in"},
            {"id": uid(), "fromNode": branch_id, "fromPort": "false", "toNode": false_step_node_id, "toPort": "in"},
            {"id": uid(), "fromNode": false_step_node_id, "fromPort": "out", "toNode": false_export_id, "toPort": "in"},
        ],
    }

    branched_file = root / "branched-v18.json"
    branched_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Orientation Branch",
        "steps": [],
        "graph": branched_graph,
    }))

    branched_inspected = cli.call("automation", "graph", "inspect", branched_file, without_workspace=True)
    assert branched_inspected["hasExplicitGraph"] is True, branched_inspected
    assert branched_inspected["hasBranchingGraph"] is True, branched_inspected
    assert branched_inspected["linearEquivalentStepCount"] is None, branched_inspected
    assert branched_inspected["workflow"]["hasGraph"] is True, branched_inspected["workflow"]
    assert branched_inspected["workflow"]["graphNodeCount"] == 7, branched_inspected["workflow"]
    assert branched_inspected["workflow"]["graphEdgeCount"] == 6, branched_inspected["workflow"]
    assert branched_inspected["workflow"]["branchNodeCount"] == 2, branched_inspected["workflow"]
    assert branched_inspected["topologicalOrder"][0] == input_id, branched_inspected
    # Plan 63 (UX-241): additive nodeSentences and per-port display labels
    assert isinstance(branched_inspected.get("nodeSentences"), dict), branched_inspected
    assert branch_id in branched_inspected["nodeSentences"] and branched_inspected["nodeSentences"][branch_id], branched_inspected["nodeSentences"]
    assert filter_id in branched_inspected["nodeSentences"] and branched_inspected["nodeSentences"][filter_id].startswith("Keep if "), branched_inspected["nodeSentences"]
    assert isinstance(branched_inspected.get("portLabels"), dict), branched_inspected
    assert branched_inspected["portLabels"][branch_id].get("true") == "True", branched_inspected["portLabels"]
    assert branched_inspected["portLabels"][branch_id].get("false") == "False", branched_inspected["portLabels"]

    # 4. Reject cyclic graph and mislabelled v17 workflow with graph present.
    cyc_in, cyc_a, cyc_b = uid(), uid(), uid()
    cyclic_file = root / "cyclic.json"
    cyclic_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Cyclic Graph",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": cyc_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": cyc_a, "kind": {"kind": "merge"}, "enabled": True, "position": {"x": 100, "y": 0}},
                {"id": cyc_b, "kind": {"kind": "merge"}, "enabled": True, "position": {"x": 200, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": cyc_in, "fromPort": "out", "toNode": cyc_a, "toPort": "in"},
                {"id": uid(), "fromNode": cyc_a, "fromPort": "out", "toNode": cyc_b, "toPort": "in"},
                {"id": uid(), "fromNode": cyc_b, "fromPort": "out", "toNode": cyc_a, "toPort": "in"},
            ],
        },
    }))
    cli.call("automation", "validate", cyclic_file, without_workspace=True, expected=("E_AUTOMATION", 1))

    mislabelled_file = root / "mislabelled-v17.json"
    mislabelled_file.write_text(json.dumps({
        "id": uid(),
        "version": 17,
        "name": "Mislabelled Graph",
        "steps": [],
        "graph": branched_graph,
    }))
    cli.call("automation", "validate", mislabelled_file, without_workspace=True, expected=("E_AUTOMATION", 1))

    # 5. automation graph set: update condition, bypass node, tidy layout, and reject invalid arguments.
    cli.call("automation", "graph", "set", branched_file, root / "noop.json",
             without_workspace=True, expected=("E_USAGE", 2))
    cli.call("automation", "graph", "set", branched_file, root / "bad-enabled.json",
             "--node-id", true_step_node_id, "--enabled", "maybe",
             without_workspace=True, expected=("E_USAGE", 2))
    cli.call("automation", "graph", "set", branched_file, root / "bad-cond-node.json",
             "--node-id", true_step_node_id,
             "--condition", json.dumps({"kind": "predicate", "predicate": {"kind": "orientation", "op": "equals", "value": "landscape"}}),
             without_workspace=True, expected=("E_AUTOMATION", 1))

    updated_cond_file = root / "updated-cond.json"
    landscape_cond = {"kind": "predicate", "predicate": {"kind": "orientation", "op": "equals", "value": "landscape"}}
    set_cond = cli.call("automation", "graph", "set", branched_file, updated_cond_file,
                        "--node-id", branch_id, "--condition", json.dumps(landscape_cond), "--tidy",
                        without_workspace=True)
    assert set_cond["output"] == str(updated_cond_file.resolve()) and updated_cond_file.is_file(), set_cond
    cli.call("automation", "validate", updated_cond_file, without_workspace=True)
    updated_inspected = cli.call("automation", "graph", "inspect", updated_cond_file, without_workspace=True)
    branch_after = next(n for n in updated_inspected["graph"]["nodes"] if n["id"] == branch_id)
    assert branch_after["kind"]["condition"]["predicate"]["value"] == "landscape", branch_after

    bypassed_file = root / "bypassed-step.json"
    cli.call("automation", "graph", "set", branched_file, bypassed_file,
             "--node-id", true_step_node_id, "--enabled", "false",
             without_workspace=True)
    cli.call("automation", "validate", bypassed_file, without_workspace=True)
    bypassed_inspected = cli.call("automation", "graph", "inspect", bypassed_file, without_workspace=True)
    step_after = next(n for n in bypassed_inspected["graph"]["nodes"] if n["id"] == true_step_node_id)
    assert step_after["enabled"] is False, step_after

    graph_json_file = root / "replacement-graph.json"
    graph_json_file.write_text(json.dumps(branched_graph))
    replaced_file = root / "replaced-graph.json"
    cli.call("automation", "graph", "set", linear_file, replaced_file,
             "--graph-file", graph_json_file, "--tidy",
             without_workspace=True)
    replaced_valid = cli.call("automation", "validate", replaced_file, without_workspace=True)
    assert replaced_valid["version"] == 18 and replaced_valid["hasGraph"] is True and replaced_valid["branchNodeCount"] == 2, replaced_valid

    # 6. Build tiny synthetic media workspace: portrait, landscape, and rejected portrait stills.
    media_dir = root / "media"
    media_dir.mkdir()
    portrait = media_dir / "a-portrait.png"
    landscape = media_dir / "b-landscape.png"
    rejected = media_dir / "c-reject-portrait.png"
    write_solid_png(portrait, 36, 64, (180, 120, 90))
    write_solid_png(landscape, 64, 36, (90, 140, 200))
    write_solid_png(rejected, 36, 64, (120, 120, 120))

    cli.call("workspace", "init")
    cli.call("media", "open", media_dir)
    cli.call("media", "select", rejected)
    cli.call("media", "mark", "reject")
    cli.call("media", "select", portrait, rejected)

    # 7. automation dry-run is lock-free (succeeds even while workspace lock is held exclusively).
    before_dry_run = digest(cli.workspace)
    lock_path = Path(str(cli.workspace) + ".lock")
    with open(lock_path, "a+b") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        try:
            dry_selected = cli.call("automation", "dry-run", branched_file, "--scope", "selected")
            dry_all = cli.call("automation", "dry-run", branched_file, "--scope", "all")
            dry_single = cli.call("automation", "dry-run", branched_file, "--file", landscape)
            manifest_path = root / "dry-run-manifest.txt"
            manifest_path.write_text(f"{portrait}\n{landscape}\n")
            dry_manifest = cli.call("automation", "dry-run", branched_file, "--files-from", manifest_path)
        finally:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)

    assert digest(cli.workspace) == before_dry_run
    assert dry_single["totalItems"] == 1 and dry_single["portCounts"][branch_id] == {"false": 1}, dry_single
    assert dry_manifest["totalItems"] == 2 and dry_manifest["portCounts"][branch_id] == {"true": 1, "false": 1}, dry_manifest
    assert dry_selected["totalItems"] == 2 and dry_selected["completedItems"] == 1 and dry_selected["filteredOutItems"] == 1, dry_selected
    assert dry_selected["portCounts"][branch_id] == {"true": 1}, dry_selected["portCounts"]
    assert dry_selected["portItems"][branch_id]["true"] == [str(portrait.resolve())], dry_selected["portItems"]

    assert dry_all["totalItems"] == 3 and dry_all["completedItems"] == 2 and dry_all["filteredOutItems"] == 1 and dry_all["failedItems"] == 0, dry_all
    assert dry_all["portCounts"][branch_id] == {"true": 1, "false": 1}, dry_all["portCounts"]
    assert dry_all["portItems"][branch_id]["true"] == [str(portrait.resolve())], dry_all["portItems"]
    assert dry_all["portItems"][branch_id]["false"] == [str(landscape.resolve())], dry_all["portItems"]
    assert len(dry_all["itemTraces"]) == 3, dry_all["itemTraces"]

    # 8. automation preview & automation apply + history undo.
    before_preview = digest(cli.workspace)
    preview = cli.call("automation", "preview", branched_file, "--scope", "all")
    assert digest(cli.workspace) == before_preview
    preview_by_file = {item["file"]: item for item in preview["items"]}
    assert preview_by_file[str(portrait.resolve())]["decision"]["picture"]["exposure"] == 0.6, preview_by_file
    assert preview_by_file[str(landscape.resolve())]["decision"]["picture"]["contrast"] == 0.35, preview_by_file
    assert preview_by_file[str(rejected.resolve())].get("filteredOut") is True, preview_by_file
    assert "picture" not in preview_by_file[str(rejected.resolve())]["decision"], preview_by_file
    assert all("trace" in item for item in preview["items"]), preview["items"]

    applied = cli.call("automation", "apply", branched_file, "--scope", "all")
    assert applied["skipped"] == 1, applied
    applied_by_file = {item["file"]: item for item in applied["items"]}
    assert applied_by_file[str(rejected.resolve())].get("filteredOut") is True, applied_by_file
    status_after_apply = cli.call("workspace", "status")
    assert status_after_apply["decisions"][str(portrait.resolve())]["picture"]["exposure"] == 0.6, status_after_apply["decisions"]
    assert status_after_apply["decisions"][str(landscape.resolve())]["picture"]["contrast"] == 0.35, status_after_apply["decisions"]
    assert str(rejected.resolve()) not in status_after_apply["decisions"], status_after_apply["decisions"]

    history = cli.call("history", "list")
    assert any(entry["command"] == "automation apply" for entry in history["undo"]), history
    cli.call("history", "undo")
    status_after_undo = cli.call("workspace", "status")
    assert str(portrait.resolve()) not in status_after_undo["decisions"], status_after_undo["decisions"]
    assert str(landscape.resolve()) not in status_after_undo["decisions"], status_after_undo["decisions"]
    assert str(rejected.resolve()) not in status_after_undo["decisions"], status_after_undo["decisions"]

    # 9. automation run (--dry-run and real execution) routes per-branch .exportPreset targets & skips filtered reject.
    out_dir = root / "branch-exports"
    before_run_dry = digest(cli.workspace)
    run_dry = cli.call("automation", "run", branched_file, out_dir, "--scope", "all", "--dry-run")
    assert digest(cli.workspace) == before_run_dry
    assert not out_dir.exists()
    assert run_dry["graphSummary"]["visitedItems"] == 3, run_dry["graphSummary"]
    assert run_dry["graphSummary"]["routedItems"] == 2, run_dry["graphSummary"]
    assert run_dry["graphSummary"]["filteredOutItems"] == 1, run_dry["graphSummary"]
    assert run_dry["graphSummary"]["workflowFiltered"] == [str(rejected.resolve())], run_dry["graphSummary"]
    assert str(rejected.resolve()) in run_dry["skipped"], run_dry["skipped"]
    dry_jobs_by_file = {job["file"]: job for job in run_dry["jobs"]}
    assert set(dry_jobs_by_file.keys()) == {str(portrait.resolve()), str(landscape.resolve())}, dry_jobs_by_file
    assert dry_jobs_by_file[str(portrait.resolve())]["recipe"]["preset"] == "instagram-feed", dry_jobs_by_file
    assert dry_jobs_by_file[str(landscape.resolve())]["recipe"]["preset"] == "instagram-story", dry_jobs_by_file

    run_real = cli.call("automation", "run", branched_file, out_dir, "--scope", "all")
    assert run_real["failures"] == 0, run_real
    assert run_real["graphSummary"]["workflowFiltered"] == [str(rejected.resolve())], run_real["graphSummary"]
    assert len(run_real["outputs"]) == 2, run_real
    exported_names = sorted(Path(p).name for p in run_real["outputs"])
    assert exported_names == ["a-portrait__instagram-feed.jpg", "b-landscape__instagram-story.jpg"], exported_names
    for output_path in run_real["outputs"]:
        assert Path(output_path).is_file() and Path(output_path).stat().st_size > 0, output_path
    assert not any("c-reject-portrait" in p.name for p in out_dir.iterdir()), list(out_dir.iterdir())

    # 10. export batch --workflow-file and export carousel --workflow-file on branched v18 graph; unify plan fails closed.
    batch_dir = root / "batch-branched"
    batch_dry = cli.call("export", "batch", batch_dir, "--scope", "all", "--workflow-file", branched_file, "--dry-run")
    assert batch_dry["graphSummary"]["visitedItems"] == 3, batch_dry["graphSummary"]
    assert batch_dry["graphSummary"]["filteredOutItems"] == 1, batch_dry["graphSummary"]
    assert batch_dry["graphSummary"]["workflowFiltered"] == [str(rejected.resolve())], batch_dry["graphSummary"]
    batch_jobs = {job["file"]: job for job in batch_dry["jobs"]}
    assert set(batch_jobs.keys()) == {str(portrait.resolve()), str(landscape.resolve())}, batch_jobs
    assert batch_jobs[str(portrait.resolve())]["recipe"]["decision"]["picture"]["exposure"] == 0.6, batch_jobs
    assert batch_jobs[str(landscape.resolve())]["recipe"]["decision"]["picture"]["contrast"] == 0.35, batch_jobs

    carousel_dir = root / "carousel-branched"
    carousel_dry = cli.call("export", "carousel", carousel_dir, "--scope", "all", "--workflow-file", branched_file, "--dry-run")
    assert carousel_dry["graphSummary"]["visitedItems"] == 3, carousel_dry["graphSummary"]
    assert carousel_dry["graphSummary"]["filteredOutItems"] == 1, carousel_dry["graphSummary"]
    assert carousel_dry["graphSummary"]["workflowFiltered"] == [str(rejected.resolve())], carousel_dry["graphSummary"]
    carousel_jobs = {job["file"]: job for job in carousel_dry["jobs"]}
    assert set(carousel_jobs.keys()) == {str(portrait.resolve()), str(landscape.resolve())}, carousel_jobs
    assert carousel_jobs[str(portrait.resolve())]["recipe"]["decision"]["picture"]["exposure"] == 0.6, carousel_jobs
    assert carousel_jobs[str(landscape.resolve())]["recipe"]["decision"]["picture"]["contrast"] == 0.35, carousel_jobs

    cli.call("unify", "plan", "--scope", "all", "--workflow", branched_file, expected=("E_AUTOMATION", 1))

    # 11. Mid-chain .exportPreset grade isolation on automation run --dry-run.
    mc_in, mc_s1, mc_e1, mc_s2, mc_e2 = uid(), uid(), uid(), uid(), uid()
    midchain_file = root / "midchain-exports.json"
    midchain_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Mid-Chain Exports",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": mc_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {
                    "id": mc_s1,
                    "kind": {
                        "kind": "step",
                        "step": {
                            "id": uid(),
                            "title": "Exposure Lift",
                            "dependencyNames": {},
                            "picture": {"exposure": 0.5},
                        },
                    },
                    "enabled": True,
                    "position": {"x": 200, "y": 0},
                },
                {
                    "id": mc_e1,
                    "kind": {"kind": "exportPreset", "target": {"presetID": "instagram-feed", "kind": "photo"}},
                    "enabled": True,
                    "position": {"x": 400, "y": 0},
                },
                {
                    "id": mc_s2,
                    "kind": {
                        "kind": "step",
                        "step": {
                            "id": uid(),
                            "title": "Contrast Boost",
                            "dependencyNames": {},
                            "picture": {"contrast": 0.4},
                        },
                    },
                    "enabled": True,
                    "position": {"x": 600, "y": 0},
                },
                {
                    "id": mc_e2,
                    "kind": {"kind": "exportPreset", "target": {"presetID": "instagram-story", "kind": "photo"}},
                    "enabled": True,
                    "position": {"x": 800, "y": 0},
                },
            ],
            "edges": [
                {"id": uid(), "fromNode": mc_in, "fromPort": "out", "toNode": mc_s1, "toPort": "in"},
                {"id": uid(), "fromNode": mc_s1, "fromPort": "out", "toNode": mc_e1, "toPort": "in"},
                {"id": uid(), "fromNode": mc_e1, "fromPort": "out", "toNode": mc_s2, "toPort": "in"},
                {"id": uid(), "fromNode": mc_s2, "fromPort": "out", "toNode": mc_e2, "toPort": "in"},
            ],
        },
    }))
    mc_dry = cli.call("automation", "run", midchain_file, root / "midchain-out", "--file", portrait, "--dry-run")
    assert len(mc_dry["jobs"]) == 2, mc_dry["jobs"]
    mc_by_preset = {job["recipe"]["preset"]: job["recipe"]["decision"]["picture"] for job in mc_dry["jobs"]}
    assert mc_by_preset["instagram-feed"].get("exposure") == 0.5, mc_by_preset
    assert mc_by_preset["instagram-feed"].get("contrast", 0) == 0, mc_by_preset
    assert mc_by_preset["instagram-story"].get("exposure") == 0.5, mc_by_preset
    assert mc_by_preset["instagram-story"].get("contrast") == 0.4, mc_by_preset

    # 12. automation dry-run with an unreadable/missing path in --files-from isolates error per item.
    missing_path = root / "does-not-exist.png"
    mixed_manifest = root / "mixed-manifest.txt"
    mixed_manifest.write_text(f"{portrait}\n{missing_path}\n{landscape}\n")
    dry_mixed = cli.call("automation", "dry-run", branched_file, "--files-from", mixed_manifest)
    assert dry_mixed["totalItems"] == 3 and dry_mixed["completedItems"] == 2 and dry_mixed["failedItems"] == 1, dry_mixed
    missing_trace = next(t for t in dry_mixed["itemTraces"] if t["file"] == str(missing_path.resolve()))
    assert missing_trace["error"] and missing_trace["visitedNodeIDs"] == [], missing_trace

    # 13. automation run: --preset prototype override, invalid presetID isolation, media-scope mismatch warning, --saved --library.
    proto_dry = cli.call("automation", "run", branched_file, root / "proto-out", "--scope", "all", "--preset", "prototype", "--dry-run")
    assert len(proto_dry["jobs"]) == 2, proto_dry["jobs"]
    assert all(job["recipe"]["preset"] == "prototype" for job in proto_dry["jobs"]), proto_dry["jobs"]

    bad_in, bad_br, bad_ok, bad_err = uid(), uid(), uid(), uid()
    bad_preset_file = root / "bad-preset.json"
    bad_preset_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Invalid Preset Branch",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": bad_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {
                    "id": bad_br,
                    "kind": {
                        "kind": "ifElse",
                        "condition": {"kind": "predicate", "predicate": {"kind": "orientation", "op": "equals", "value": "portrait"}},
                    },
                    "enabled": True,
                    "position": {"x": 200, "y": 0},
                },
                {"id": bad_ok, "kind": {"kind": "exportPreset", "target": {"presetID": "instagram-feed", "kind": "photo"}}, "enabled": True, "position": {"x": 400, "y": -80}},
                {"id": bad_err, "kind": {"kind": "exportPreset", "target": {"presetID": "nonexistent-preset-xyz", "kind": "photo"}}, "enabled": True, "position": {"x": 400, "y": 80}},
            ],
            "edges": [
                {"id": uid(), "fromNode": bad_in, "fromPort": "out", "toNode": bad_br, "toPort": "in"},
                {"id": uid(), "fromNode": bad_br, "fromPort": "true", "toNode": bad_ok, "toPort": "in"},
                {"id": uid(), "fromNode": bad_br, "fromPort": "false", "toNode": bad_err, "toPort": "in"},
            ],
        },
    }))
    bad_dry = cli.call("automation", "run", bad_preset_file, root / "bad-preset-out", "--files-from", manifest_path, "--dry-run")
    assert len(bad_dry["jobs"]) == 1 and bad_dry["jobs"][0]["file"] == str(portrait.resolve()), bad_dry
    assert any(entry["file"] == str(landscape.resolve()) for entry in bad_dry["workflowSkipped"]), bad_dry["workflowSkipped"]

    vid_in, vid_exp = uid(), uid()
    video_only_export_file = root / "video-only-export.json"
    video_only_export_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Video Only Export",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": vid_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": vid_exp, "kind": {"kind": "exportPreset", "target": {"presetID": "youtube-4k", "kind": "video"}}, "enabled": True, "position": {"x": 200, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": vid_in, "fromPort": "out", "toNode": vid_exp, "toPort": "in"},
            ],
        },
    }))
    mismatch_dry = cli.call("automation", "run", video_only_export_file, root / "mismatch-out", "--file", portrait, "--dry-run")
    assert len(mismatch_dry["jobs"]) == 0, mismatch_dry
    assert len(mismatch_dry["workflowSkipped"]) == 1, mismatch_dry["workflowSkipped"]
    assert "Skipped video export preset 'youtube-4k' for photo." in mismatch_dry["workflowSkipped"][0]["error"], mismatch_dry["workflowSkipped"]

    saved_library = root / "saved-workflows.json"
    saved_library.write_text(json.dumps([json.loads(branched_file.read_text())]))
    saved_run_dry = cli.call("automation", "run", "Orientation Branch", root / "saved-run-out",
                             "--saved", "--library", saved_library, "--scope", "all", "--dry-run")
    assert saved_run_dry["graphSummary"]["visitedItems"] == 3 and len(saved_run_dry["jobs"]) == 2, saved_run_dry

    # 14. Linear v18 workflow (`hasGraph == true, hasBranchingGraph == false`) with `.audioMatch` node present vs removed.
    am_clip = media_dir / "d-audio-clip.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=30:duration=1.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(am_clip),
        ],
        check=True,
    )
    cli.call("media", "add", str(am_clip))

    def make_audio_edits(gain_db):
        return {
            "muted": False,
            "removed": False,
            "leftMuted": False,
            "rightMuted": False,
            "normalizeLoudness": False,
            "gainDB": gain_db,
            "bassDB": 0.0,
            "midDB": 0.0,
            "trebleDB": 0.0,
            "noiseReduction": 0.0,
            "voiceMode": "off",
        }

    am_step_payload = [{
        "id": uid(),
        "title": "Match Audio",
        "mode": "levels",
        "missingTargetPolicy": "fail",
        "entries": [{
            "target": {
                "sourcePath": str(am_clip.resolve()),
                "relativePath": am_clip.name,
                "fileName": am_clip.name,
            },
            "clipClass": "ambience",
            "disposition": "matched",
            "isReference": False,
            "before": make_audio_edits(0.0),
            "after": make_audio_edits(3.5),
        }],
    }]

    lin_in, lin_step_node, lin_am_node = uid(), uid(), uid()
    lin_step_obj = {
        "id": uid(),
        "title": "Lift Exposure",
        "dependencyNames": {},
        "picture": {"exposure": 0.25},
    }

    # Case A: linear v18 WITH `.audioMatch` node present -> dry-run visits `.audioMatch` and apply runs audioMatch.
    lin_with_am = root / "linear-v18-with-am.json"
    lin_with_am.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Linear V18 With AudioMatch",
        "steps": [lin_step_obj],
        "audioMatch": am_step_payload,
        "graph": {
            "nodes": [
                {"id": lin_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": lin_step_node, "kind": {"kind": "step", "step": lin_step_obj}, "enabled": True, "position": {"x": 260, "y": 0}},
                {"id": lin_am_node, "kind": {"kind": "audioMatch"}, "enabled": True, "position": {"x": 520, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": lin_in, "fromPort": "out", "toNode": lin_step_node, "toPort": "in"},
                {"id": uid(), "fromNode": lin_step_node, "fromPort": "out", "toNode": lin_am_node, "toPort": "in"},
            ],
        },
    }))
    insp_with_am = cli.call("automation", "graph", "inspect", lin_with_am, without_workspace=True)
    assert insp_with_am["hasExplicitGraph"] is True and insp_with_am["hasBranchingGraph"] is False, insp_with_am
    dry_with_am = cli.call("automation", "dry-run", lin_with_am, "--file", am_clip)
    assert dry_with_am["nodeCounts"].get(lin_am_node) == 1, dry_with_am
    applied_with_am = cli.call("automation", "apply", lin_with_am, "--file", am_clip)
    assert applied_with_am.get("audioMatch") is not None, applied_with_am
    assert str(am_clip.resolve()) in applied_with_am["audioMatch"]["changedTargets"], applied_with_am
    assert cli.call("audio", "show", "--file", am_clip)["gainDB"] == 3.5
    cli.call("history", "undo")
    assert cli.call("audio", "show", "--file", am_clip).get("gainDB", 0.0) == 0.0

    # Case B: linear v18 WITH `.audioMatch` node REMOVED -> dry-run has no `.audioMatch` node and apply skips audioMatch.
    lin_no_am = root / "linear-v18-without-am.json"
    lin_no_am.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Linear V18 Without AudioMatch",
        "steps": [lin_step_obj],
        "audioMatch": am_step_payload,
        "graph": {
            "nodes": [
                {"id": lin_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": lin_step_node, "kind": {"kind": "step", "step": lin_step_obj}, "enabled": True, "position": {"x": 260, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": lin_in, "fromPort": "out", "toNode": lin_step_node, "toPort": "in"},
            ],
        },
    }))
    insp_no_am = cli.call("automation", "graph", "inspect", lin_no_am, without_workspace=True)
    assert insp_no_am["hasExplicitGraph"] is True and insp_no_am["hasBranchingGraph"] is False, insp_no_am
    assert insp_no_am["workflow"]["requiresVideo"] is False, insp_no_am
    dry_no_am = cli.call("automation", "dry-run", lin_no_am, "--file", am_clip)
    assert lin_am_node not in dry_no_am["nodeCounts"], dry_no_am
    applied_no_am = cli.call("automation", "apply", lin_no_am, "--file", am_clip)
    assert applied_no_am.get("audioMatch") is None, applied_no_am
    assert cli.call("audio", "show", "--file", am_clip).get("gainDB", 0.0) == 0.0
    cli.call("history", "undo")


def nle_timeline(cli, root):
    def write_png(path, width=64, height=36):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes([50, 120, 190]) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    still = root / "nle-still.png"
    clip = root / "nle-clip.mov"
    write_png(still)
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=30:duration=1.2",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.2",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(clip),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", str(still), str(clip))

    # 1. Unedited still: virtual 5.0 s bar, no effects, video lane only.
    cli.call("media", "select", str(still))
    before_ws = cli.workspace.read_text()
    still_snap = cli.call("timeline", "inspect")
    assert still_snap["schemaVersion"] == 1, still_snap
    assert still_snap["version"] >= 1, still_snap
    assert abs(still_snap["totalDuration"] - 5.0) < 1e-6, still_snap
    assert still_snap["capabilities"]["canSplit"] is False, still_snap
    assert still_snap["effects"] == [], still_snap
    assert still_snap["transitions"] == [], still_snap
    assert [lane["kind"] for lane in still_snap["lanes"]] == ["video"], still_snap
    assert cli.workspace.read_text() == before_ws
    assert cli.call("history", "list")["undo"] == []

    # 2. Unedited video: no effects, video + audio lanes only (no moments/overlays/keyframes).
    cli.call("media", "select", str(clip))
    video_snap = cli.call("timeline", "inspect")
    assert video_snap["totalDuration"] > 1.0, video_snap
    assert video_snap["capabilities"]["canSplit"] is True, video_snap
    assert video_snap["effects"] == [], video_snap
    assert video_snap["transitions"] == [], video_snap
    assert [lane["kind"] for lane in video_snap["lanes"]] == ["video", "audio"], video_snap
    assert len(video_snap["segments"]) == 1 and video_snap["segments"][0]["effects"] == [], video_snap

    # --file targets the still without changing selection or adding undo history.
    via_file = cli.call("timeline", "inspect", "--file", str(still))
    assert [lane["kind"] for lane in via_file["lanes"]] == ["video"], via_file
    assert cli.call("history", "list")["undo"] == []

    # Retouch applies to stills: add a retouch spot on the still and verify active-only badge.
    cli.call("picture", "retouch", "add", "--file", str(still), "--x", "0.5", "--y", "0.5", "--radius", "0.05", "--source-x", "0.3", "--source-y", "0.5")
    still_retouched = cli.call("timeline", "inspect", "--file", str(still))
    assert [badge["category"] for badge in still_retouched["effects"]] == ["retouch"], still_retouched["effects"]

    # 3. Apply edits across video NLE categories and conditional lanes.
    cli.call("timeline", "split", "0.6")
    cli.call("timeline", "speed", "0", "2")
    cli.call("timeline", "freeze", "0.1", "--duration", "0.25")
    cli.call("look", "select", "warm")
    cli.call("picture", "set", json.dumps({"exposure": 0.4}))
    cli.call("edit", "recipe", json.dumps({
        "picture": {
            "depth": {
                "blur": {
                    "amount": 0.45,
                    "keyframes": [
                        {"sourceTime": 0.2, "focusDepth": 0.3},
                        {"sourceTime": 0.9, "focusDepth": 0.7},
                    ],
                }
            }
        }
    }))
    cli.call("picture", "stabilize", "--mode", "smooth", "--strength", "0.5")
    cli.call("text", "add", "--content", "Scene 1", "--start", "0.1", "--end", "0.8")
    cli.call("audio", "set", json.dumps({"voiceMode": "isolate", "noiseReduction": 0.35, "normalizeLoudness": True}))
    cli.call("media", "moments", "add", "0.5", "--start", "0.4", "--end", "0.7", "--label", "Peak")

    hist_before = len(cli.call("history", "list")["undo"])
    edited_snap = cli.call("timeline", "inspect")
    assert len(cli.call("history", "list")["undo"]) == hist_before

    lane_kinds = [lane["kind"] for lane in edited_snap["lanes"]]
    assert lane_kinds == ["moments", "overlays", "keyframes", "video", "audio"], lane_kinds
    assert len(edited_snap["transitions"]) >= 2, edited_snap["transitions"]
    assert all(tr["kind"] == "cut" for tr in edited_snap["transitions"]), edited_snap["transitions"]

    effect_categories = {badge["category"] for badge in edited_snap["effects"]}
    for expected in ("style", "colour", "depth", "stabilise", "retime", "audio"):
        assert expected in effect_categories, (expected, effect_categories, edited_snap["effects"])

    kf_lane = next(lane for lane in edited_snap["lanes"] if lane["kind"] == "keyframes")
    # Source 0.2s sits at the 0.1s freeze boundary (holding 0.25s), so timeMap projects it to both
    # edited 0.1s and 0.35s, plus source 0.9s -> edited 0.85s (matching WorkspaceDepth).
    kf_times = [item["overlay"]["_0"]["anchorTime"] for item in kf_lane["items"]]
    assert len(kf_times) == 3, kf_lane
    assert abs(kf_times[0] - 0.1) < 0.05 and abs(kf_times[1] - 0.35) < 0.05 and abs(kf_times[2] - 0.85) < 0.05, kf_times

    # 4. Byte-for-byte JSON determinism across repeated `timeline inspect` invocations.
    edited_snap_again = cli.call("timeline", "inspect")
    assert json.dumps(edited_snap, sort_keys=True) == json.dumps(edited_snap_again, sort_keys=True)

    # 5. Timed video retouch operations overlap only matching segments.
    cli.call(
        "picture", "retouch", "add-brush",
        "--tool", "dodge", "--points", "[[0.5,0.5]]",
        "--start", "0.0", "--end", "0.25",
    )
    retouch_video_snap = cli.call("timeline", "inspect")
    assert any(b["category"] == "retouch" for b in retouch_video_snap["segments"][0]["effects"]), retouch_video_snap["segments"]
    assert not any(b["category"] == "retouch" for b in retouch_video_snap["segments"][-1]["effects"]), retouch_video_snap["segments"]

    # 6. audio.removed suppresses all other audio badges.
    cli.call("audio", "set", json.dumps({"removed": True, "muted": True, "voiceMode": "isolate", "noiseReduction": 0.4, "normalizeLoudness": True}))
    removed_audio_snap = cli.call("timeline", "inspect")
    audio_lane = next(lane for lane in removed_audio_snap["lanes"] if lane["kind"] == "audio")
    audio_badges = audio_lane["items"][0]["audio"]["_0"]["effects"]
    assert [b["id"] for b in audio_badges] == ["audio.removed"], audio_badges

    # 7. Speed ramp (`timeline ramp`) and gap (`timeline delete --keep-gap`).
    cli.call("timeline", "reset")
    cli.call("timeline", "split", "0.6")
    segs_after_split = cli.call("timeline", "list")["segments"]
    cli.call("timeline", "ramp", "0", "--preset", "ease-in")
    cli.call("timeline", "delete", segs_after_split[1]["id"], "--keep-gap")
    ramp_gap_snap = cli.call("timeline", "inspect")
    assert ramp_gap_snap["segments"][0]["speedSummary"]["kind"] == "ramp", ramp_gap_snap["segments"]
    assert len(ramp_gap_snap["segments"][0]["speedSummary"]["rampPoints"]) >= 2, ramp_gap_snap["segments"]
    assert ramp_gap_snap["segments"][1]["kind"] == "gap", ramp_gap_snap["segments"]

    # 8. High-FPS conformed clip resolves conformed frameRate in `timeline inspect`.
    hfr_clip = root / "nle-hfr-60.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=60:duration=1.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(hfr_clip),
        ],
        check=True,
    )
    cli.call("media", "add", str(hfr_clip))
    cli.call("media", "select", str(hfr_clip))
    cli.call("timeline", "conform", "--fps", "30")
    conformed_snap = cli.call("timeline", "inspect")
    assert abs(conformed_snap["frameRate"] - 30.0) < 0.05, conformed_snap
    assert conformed_snap["segments"][0]["speedSummary"]["kind"] == "conformed", conformed_snap["segments"]

    # 9. Error handling: missing workspace item, deleted video/still on disk, and corrupted still file -> E_MEDIA.
    cli.call("timeline", "inspect", "--file", str(root / "not-in-workspace.mov"), expected=("E_MEDIA", 1))

    corrupt_still = root / "corrupt-still.png"
    corrupt_still.write_bytes(b"not-a-valid-png")
    deleted_still = root / "deleted-still.png"
    write_png(deleted_still)
    deleted_video = root / "deleted-video.mov"
    deleted_video.write_bytes(clip.read_bytes())
    cli.call("media", "add", str(corrupt_still), str(deleted_still), str(deleted_video))
    deleted_still.unlink()
    deleted_video.unlink()

    cli.call("timeline", "inspect", "--file", str(corrupt_still), expected=("E_MEDIA", 1))
    cli.call("timeline", "inspect", "--file", str(deleted_still), expected=("E_MEDIA", 1))
    cli.call("timeline", "inspect", "--file", str(deleted_video), expected=("E_MEDIA", 1))

    # 10. Wave 3 (UX-080, UX-087, UX-243): `timeline trim`, `timeline remove-cut`, `timeline close-gap`, undo/redo,
    #     and `view layout` `timelineHeightClass`.
    cli.call("media", "select", str(clip))
    cli.call("timeline", "reset")
    compact_layout = cli.call("view", "layout", "--width", 840, "--height", 700)
    standard_layout = cli.call("view", "layout", "--width", 840, "--height", 860)
    assert compact_layout["timelineHeightClass"] == "compact", compact_layout
    assert standard_layout["timelineHeightClass"] == "standard", standard_layout

    cli.call("timeline", "split", "0.6")
    split_segs = cli.call("timeline", "list")["segments"]
    assert len(split_segs) == 2, split_segs

    # Interior roll via `timeline trim` + undo/redo.
    rolled = cli.call("timeline", "trim", "0", "--edge", "trailing", "--delta", "0.2")
    assert rolled["trimKind"] == "interiorRoll", rolled
    assert abs(rolled["segments"][0]["end"] - 0.8) < 0.05, rolled
    assert abs(rolled["duration"] - 1.2) < 0.05, rolled
    cli.call("history", "undo")
    undone_roll = cli.call("timeline", "list")
    assert abs(undone_roll["segments"][0]["end"] - 0.6) < 0.05, undone_roll
    cli.call("history", "redo")
    redone_roll = cli.call("timeline", "list")
    assert abs(redone_roll["segments"][0]["end"] - 0.8) < 0.05, redone_roll

    # Head trim via `timeline trim` + undo.
    head_trimmed = cli.call("timeline", "trim", "0", "--edge", "leading", "--delta", "0.2")
    assert head_trimmed["trimKind"] == "headTrim", head_trimmed
    assert abs(head_trimmed["duration"] - 1.0) < 0.05, head_trimmed
    cli.call("history", "undo")
    assert abs(cli.call("timeline", "list")["duration"] - 1.2) < 0.05

    # Cut healing via `timeline remove-cut` using `timeline inspect` join ID + undo.
    snap_before_heal = cli.call("timeline", "inspect")
    join_id = snap_before_heal["transitions"][0]["id"]
    healed = cli.call("timeline", "remove-cut", join_id)
    assert len(healed["segments"]) == 1, healed
    assert healed["survivingID"] == healed["segments"][0]["id"], healed
    assert abs(healed["duration"] - 1.2) < 0.05, healed
    cli.call("history", "undo")
    assert len(cli.call("timeline", "list")["segments"]) == 2

    # Retained gap + `timeline close-gap` + undo.
    segs_for_gap = cli.call("timeline", "list")["segments"]
    cli.call("timeline", "delete", segs_for_gap[0]["id"], "--keep-gap")
    gapped_segs = cli.call("timeline", "list")["segments"]
    gap_seg = next(seg for seg in gapped_segs if seg["isGap"])
    closed = cli.call("timeline", "close-gap", gap_seg["id"])
    assert closed["closedGapID"] == gap_seg["id"], closed
    assert all(not seg["isGap"] for seg in closed["segments"]), closed
    assert closed["duration"] < 1.0, closed
    cli.call("history", "undo")
    assert any(seg["isGap"] for seg in cli.call("timeline", "list")["segments"])


def photo_export_presets(cli, root):
    presets_env = {"LUTTY_EXPORT_PRESETS_PATH": str(root / "ExportPresets.json")}

    # 1. Preset catalog queries: --kind photo, --kind video, --kind all (and default)
    photo_presets = cli.call("export", "presets", "--kind", "photo", without_workspace=True, env_overrides=presets_env)
    video_presets = cli.call("export", "presets", "--kind", "video", without_workspace=True, env_overrides=presets_env)
    all_presets = cli.call("export", "presets", "--kind", "all", without_workspace=True, env_overrides=presets_env)
    default_presets = cli.call("export", "presets", without_workspace=True, env_overrides=presets_env)
    assert all_presets == default_presets

    expected_photo_ids = [
        "instagram-feed", "instagram-portrait", "instagram-square", "instagram-story",
        "whatsapp", "social-wide", "web-2048", "web-email", "portfolio-4k", "png-alpha",
        "print-4x6", "print-5x7", "print-8x10", "print-a4",
        "high-def-image", "archival-tiff", "hdr-heif", "custom-photo",
    ]
    expected_video_ids = [
        "instagram-reel", "instagram-story", "instagram-feed", "vertical-hd",
        "youtube-1080p", "youtube-4k", "whatsapp", "whatsapp-480p",
        "high-def-video", "poster-frame", "custom-video",
    ]
    assert [p["id"] for p in photo_presets] == expected_photo_ids, [p["id"] for p in photo_presets]
    assert [p["id"] for p in video_presets] == expected_video_ids, [p["id"] for p in video_presets]
    all_by_id = {p["id"]: p for p in all_presets}
    assert set(expected_photo_ids) | set(expected_video_ids) | {"prototype", "custom"} <= set(all_by_id.keys())

    # Check Plan 59 metadata fields and legacy fields
    p8x10 = all_by_id["print-8x10"]
    assert p8x10["category"] == "print" and p8x10["mediaKinds"] == ["photo"]
    assert p8x10["container"] == "tiff / jpg" and p8x10["dpi"] == 300
    assert p8x10["dimensions"]["width"] == 3000 and p8x10["dimensions"]["height"] == 2400
    assert p8x10["dimensions"]["autoOrient"] is True and p8x10["isUserPreset"] is False
    assert p8x10["width"] == 3000 and p8x10["height"] == 2400 and p8x10["still"] == ["tiff", "jpg"] and p8x10["video"] == []

    vhd = all_by_id["vertical-hd"]
    assert vhd["category"] == "social" and vhd["mediaKinds"] == ["video"]
    assert vhd["container"] == "mp4" and vhd["width"] == 1080 and vhd["height"] == 1920 and 60 in vhd["fps"]
    assert all_by_id["instagram-feed"]["mediaKinds"] == ["photo", "video"]
    assert all_by_id["custom"]["mediaKinds"] == ["photo", "video"]
    assert all_by_id["prototype"]["category"] == "utility"
    cli.call("export", "presets", "--kind", "audio", without_workspace=True, expected=("E_USAGE", 2), env_overrides=presets_env)

    # 2. Synthesize test fixtures via CoreGraphics / ImageIO in one fast pass
    media_dir = root / "media"
    media_dir.mkdir()
    landscape_jpg = media_dir / "landscape_gps.jpg"
    portrait_png = media_dir / "portrait.png"
    alpha_png = media_dir / "alpha.png"
    noisy_jpg = media_dir / "noisy.jpg"

    synth_script = """
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outLandscape = URL(fileURLWithPath: CommandLine.arguments[1])
let outPortrait = URL(fileURLWithPath: CommandLine.arguments[2])
let outAlpha = URL(fileURLWithPath: CommandLine.arguments[3])
let outNoisy = URL(fileURLWithPath: CommandLine.arguments[4])
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func makeImage(w: Int, h: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let (r, g, b, a) = pixel(x, y)
            let idx = (y * w + x) * 4
            rgba[idx] = r; rgba[idx + 1] = g; rgba[idx + 2] = b; rgba[idx + 3] = a
        }
    }
    let provider = CGDataProvider(data: Data(rgba) as CFData)!
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}

func write(_ image: CGImage, to url: URL, type: UTType, props: [CFString: Any]? = nil) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, props as CFDictionary?)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
}

// 120x80 landscape JPEG with EXIF DateTimeOriginal, TIFF Make/Model, and GPS
let landscape = makeImage(w: 120, h: 80) { x, y in
    (UInt8((x * 2) % 256), UInt8((y * 3) % 256), 140, 255)
}
let metaProps: [CFString: Any] = [
    kCGImageDestinationLossyCompressionQuality: 0.92,
    kCGImagePropertyTIFFDictionary: [
        kCGImagePropertyTIFFMake: "LuttyCam",
        kCGImagePropertyTIFFModel: "Lutty M1",
    ],
    kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2026:12:05 10:30:00",
    ],
    kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLatitude: 37.7749,
        kCGImagePropertyGPSLongitudeRef: "W",
        kCGImagePropertyGPSLongitude: 122.4194,
    ],
]
write(landscape, to: outLandscape, type: .jpeg, props: metaProps)

// 48x64 portrait PNG
let portrait = makeImage(w: 48, h: 64) { x, y in
    (120, UInt8((x * 5) % 256), UInt8((y * 3) % 256), 255)
}
write(portrait, to: outPortrait, type: .png)

// 64x48 PNG with transparent border
let alpha = makeImage(w: 64, h: 48) { x, y in
    if x < 16 || x >= 48 || y < 12 || y >= 36 { return (0, 0, 0, 0) }
    return (200, 120, 60, 255)
}
write(alpha, to: outAlpha, type: .png)

// 1600x1200 high-frequency deterministic noise JPEG so web-email exercises <= 500 KB budget
var state: UInt64 = 0x1234_5678_9abc_def0
let nw = 1600, nh = 1200
var nrgba = [UInt8](repeating: 255, count: nw * nh * 4)
for i in 0..<(nw * nh) {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    let v = state >> 32
    nrgba[i * 4] = UInt8(v & 0xff)
    nrgba[i * 4 + 1] = UInt8((v >> 8) & 0xff)
    nrgba[i * 4 + 2] = UInt8((v >> 16) & 0xff)
    nrgba[i * 4 + 3] = 255
}
let nProvider = CGDataProvider(data: Data(nrgba) as CFData)!
let noisy = CGImage(width: nw, height: nh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: nw * 4,
                    space: srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: nProvider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
write(noisy, to: outNoisy, type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 0.98])
"""
    synth = subprocess.run(
        ["swift", "-", str(landscape_jpg), str(portrait_png), str(alpha_png), str(noisy_jpg)],
        input=synth_script, text=True, capture_output=True, timeout=60,
    )
    assert synth.returncode == 0, synth.stderr

    # Synthetic 1s 60fps clip
    clip = media_dir / "clip60.mp4"
    subprocess.run(
        ["ffmpeg", "-y", "-f", "lavfi", "-i", "color=c=0x3366aa:s=128x72:r=60:d=1",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip)],
        check=True, capture_output=True, timeout=30,
    )

    def inspect_images(paths):
        inspect_script = """
import Foundation
import ImageIO

var out: [String: [String: Any]] = [:]
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else {
        out[path] = ["error": "unreadable"]
        continue
    }
    var info: [String: Any] = [:]
    if let w = props[kCGImagePropertyPixelWidth as String] { info["width"] = w }
    if let h = props[kCGImagePropertyPixelHeight as String] { info["height"] = h }
    if let dw = props[kCGImagePropertyDPIWidth as String] { info["dpiWidth"] = dw }
    if let dh = props[kCGImagePropertyDPIHeight as String] { info["dpiHeight"] = dh }
    if let d = props[kCGImagePropertyDepth as String] { info["depth"] = d }
    info["hasAlpha"] = (props[kCGImagePropertyHasAlpha as String] as? Bool) ?? false
    info["hasGPS"] = (props[kCGImagePropertyGPSDictionary as String] as? [String: Any])?.isEmpty == false
    if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
        if let model = tiff[kCGImagePropertyTIFFModel as String] { info["model"] = model }
    }
    if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
        if let dto = exif[kCGImagePropertyExifDateTimeOriginal as String] { info["dateTimeOriginal"] = dto }
    }
    out[path] = info
}
let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
FileHandle.standardOutput.write(data)
"""
        proc = subprocess.run(
            ["swift", "-", *[str(p) for p in paths]],
            input=inspect_script, text=True, capture_output=True, timeout=60,
        )
        assert proc.returncode == 0, proc.stderr
        return json.loads(proc.stdout)

    cli.call("workspace", "init", env_overrides=presets_env)
    cli.call("media", "add", landscape_jpg, portrait_png, alpha_png, noisy_jpg, clip, env_overrides=presets_env)

    # 3. print-8x10 auto-orientation (landscape 3000x2400 vs portrait 2400x3000) & 300 DPI TIFF
    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    plan_land = cli.call("export", "plan", root / "p-land", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert plan_land["details"][0]["plan"]["width"] == 3000 and plan_land["details"][0]["plan"]["height"] == 2400, plan_land
    assert plan_land["details"][0]["plan"]["dpi"] == 300, plan_land
    run_land = cli.call("export", "run", root / "out-print-8x10-land", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert run_land["failures"] == 0 and len(run_land["jobs"]) == 1, run_land
    out_8x10_land = Path(run_land["jobs"][0]["output"])
    assert out_8x10_land.suffix == ".tiff" and out_8x10_land.is_file()

    cli.call("media", "select", portrait_png, env_overrides=presets_env)
    plan_port = cli.call("export", "plan", root / "p-port", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert plan_port["details"][0]["plan"]["width"] == 2400 and plan_port["details"][0]["plan"]["height"] == 3000, plan_port
    run_port = cli.call("export", "run", root / "out-print-8x10-port", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert run_port["failures"] == 0, run_port
    out_8x10_port = Path(run_port["jobs"][0]["output"])

    # 4. print-4x6 JPEG with --dpi 150 override, plus --strip-gps vs --metadata omit
    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    cli.call("export", "plan", root / "bad-gps", "--preset", "print-4x6", "--location", "include", "--strip-gps",
             expected=("E_USAGE", 2), env_overrides=presets_env)
    cli.call("export", "plan", root / "bad-dpi", "--preset", "print-4x6", "--dpi", "3000",
             expected=("E_USAGE", 2), env_overrides=presets_env)

    run_4x6 = cli.call("export", "run", root / "out-print-4x6", "--preset", "print-4x6", "--dpi", "150", "--strip-gps", env_overrides=presets_env)
    assert run_4x6["failures"] == 0, run_4x6
    out_4x6 = Path(run_4x6["jobs"][0]["output"])
    assert out_4x6.suffix == ".jpg"

    run_with_gps = cli.call("export", "run", root / "out-with-gps", "--preset", "print-4x6", "--location", "include", env_overrides=presets_env)
    assert run_with_gps["failures"] == 0, run_with_gps
    out_with_gps = Path(run_with_gps["jobs"][0]["output"])

    run_no_meta = cli.call("export", "run", root / "out-no-meta", "--preset", "print-4x6", "--dpi", "200", "--metadata", "omit", env_overrides=presets_env)
    assert run_no_meta["failures"] == 0, run_no_meta
    out_no_meta = Path(run_no_meta["jobs"][0]["output"])

    # 5. png-alpha preserves transparency
    cli.call("media", "select", alpha_png, env_overrides=presets_env)
    run_alpha = cli.call("export", "run", root / "out-alpha", "--preset", "png-alpha", env_overrides=presets_env)
    assert run_alpha["failures"] == 0, run_alpha
    out_alpha = Path(run_alpha["jobs"][0]["output"])
    assert out_alpha.suffix == ".png"

    # 6. web-email <= 500_000 bytes on noisy 1600x1200 JPEG
    cli.call("media", "select", noisy_jpg, env_overrides=presets_env)
    run_email = cli.call("export", "run", root / "out-email", "--preset", "web-email", env_overrides=presets_env)
    assert run_email["failures"] == 0, run_email
    out_email = Path(run_email["jobs"][0]["output"])
    assert out_email.suffix == ".jpg" and out_email.stat().st_size <= 500_000, out_email.stat().st_size

    # 7. hdr-heif exports valid .heic
    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    run_heif = cli.call("export", "run", root / "out-heif", "--preset", "hdr-heif", env_overrides=presets_env)
    assert run_heif["failures"] == 0, run_heif
    out_heif = Path(run_heif["jobs"][0]["output"])
    assert out_heif.suffix == ".heic" and out_heif.is_file() and out_heif.stat().st_size > 0
    sips_heif = subprocess.check_output(["sips", "-g", "format", str(out_heif)], text=True, timeout=20)
    assert "heic" in sips_heif.lower(), sips_heif

    # 8. Legacy --preset custom alias works on still and video
    run_custom_still = cli.call("export", "run", root / "out-custom-still", "--preset", "custom", env_overrides=presets_env)
    assert run_custom_still["failures"] == 0 and Path(run_custom_still["jobs"][0]["output"]).suffix == ".jpg"
    cli.call("media", "select", clip, env_overrides=presets_env)
    run_custom_video = cli.call("export", "run", root / "out-custom-video", "--preset", "custom", env_overrides=presets_env)
    assert run_custom_video["failures"] == 0 and Path(run_custom_video["jobs"][0]["output"]).suffix == ".mp4"

    # 9. vertical-hd on synthetic 60fps clip
    plan_vhd = cli.call("export", "plan", root / "p-vhd", "--preset", "vertical-hd", "--aspect", "set", env_overrides=presets_env)
    assert plan_vhd["details"][0]["plan"]["width"] == 1080 and plan_vhd["details"][0]["plan"]["height"] == 1920, plan_vhd
    assert plan_vhd["details"][0]["plan"]["codec"] == "h264", plan_vhd
    run_vhd = cli.call("export", "run", root / "out-vhd", "--preset", "vertical-hd", "--aspect", "set", env_overrides=presets_env)
    assert run_vhd["failures"] == 0, run_vhd
    out_vhd = Path(run_vhd["jobs"][0]["output"])
    vhd_probe = probe(out_vhd)
    assert vhd_probe["width"] == 1080 and vhd_probe["height"] == 1920 and vhd_probe["codec_name"] == "h264", vhd_probe

    # Verify photo-only / video-only preflight messages
    preflight_photo_on_clip = cli.call("export", "preflight", "--preset", "print-8x10", env_overrides=presets_env)
    assert preflight_photo_on_clip["blockedCount"] == 1
    assert "exports photos only" in preflight_photo_on_clip["items"][0]["error"], preflight_photo_on_clip

    # 10. Mixed batch: --photo-preset + --video-preset on 1 still + 1 video
    cli.call("media", "select", landscape_jpg, clip, env_overrides=presets_env)
    mixed_dry = cli.call(
        "export", "batch", root / "mixed-dry", "--scope", "selection",
        "--photo-preset", "web-2048", "--video-preset", "youtube-1080p", "--dry-run",
        env_overrides=presets_env,
    )
    assert len(mixed_dry["jobs"]) == 2 and mixed_dry["skipped"] == [], mixed_dry
    assert {Path(j["output"]).suffix for j in mixed_dry["jobs"]} == {".jpg", ".mp4"}, mixed_dry

    mixed_run = cli.call(
        "export", "batch", root / "mixed-out", "--scope", "selection",
        "--photo-preset", "web-2048", "--video-preset", "youtube-1080p",
        env_overrides=presets_env,
    )
    assert mixed_run["failures"] == 0 and len(mixed_run["jobs"]) == 2 and mixed_run["skipped"] == [], mixed_run
    assert all(j["status"] == "done" for j in mixed_run["jobs"]), mixed_run
    assert {Path(j["output"]).suffix for j in mixed_run["jobs"]} == {".jpg", ".mp4"}, mixed_run

    # Partial mixed batch: only --photo-preset skips video cleanly
    photo_only_batch = cli.call(
        "export", "batch", root / "photo-only-batch", "--scope", "selection",
        "--photo-preset", "web-2048", "--dry-run",
        env_overrides=presets_env,
    )
    assert len(photo_only_batch["jobs"]) == 1 and photo_only_batch["skipped"] == [str(clip)], photo_only_batch
    cli.call("export", "batch", root / "bad-mix", "--scope", "selection",
             "--photo-preset", "youtube-1080p", expected=("E_USAGE", 2), env_overrides=presets_env)
    cli.call("export", "batch", root / "bad-mix", "--scope", "selection",
             "--video-preset", "print-4x6", expected=("E_USAGE", 2), env_overrides=presets_env)
    cli.call("export", "batch", root / "bad-mix", "--scope", "selection",
             "--photo-preset", "web-2048", "--preset", "custom", expected=("E_USAGE", 2), env_overrides=presets_env)

    # 11. User presets end-to-end: save, list, show, export run, rename, remove
    saved_user = cli.call(
        "export", "presets", "save", "My Lab Print",
        "--kind", "photo", "--base-preset", "print-4x6",
        "--dpi", "600", "--strip-gps", "--aspect", "set",
        without_workspace=True, env_overrides=presets_env,
    )
    assert saved_user["id"] == "user:my-lab-print" and saved_user["title"] == "My Lab Print", saved_user
    assert saved_user["isUserPreset"] is True and saved_user["basePreset"] == "print-4x6", saved_user
    assert saved_user["dpi"] == 600 and saved_user["location"] == "omit", saved_user

    listed_with_user = cli.call("export", "presets", "--kind", "photo", without_workspace=True, env_overrides=presets_env)
    assert any(p["id"] == "user:my-lab-print" and p["isUserPreset"] is True for p in listed_with_user), listed_with_user

    shown_user = cli.call("export", "preset", "user:my-lab-print", without_workspace=True, env_overrides=presets_env)
    assert shown_user["id"] == "user:my-lab-print" and shown_user["dpi"] == 600, shown_user

    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    run_user = cli.call("export", "run", root / "out-user-preset", "--preset", "user:my-lab-print", env_overrides=presets_env)
    assert run_user["failures"] == 0 and len(run_user["jobs"]) == 1, run_user
    out_user = Path(run_user["jobs"][0]["output"])
    assert out_user.suffix == ".jpg" and ":" not in out_user.name, out_user.name
    assert "user-my-lab-print" in out_user.name, out_user.name

    renamed_user = cli.call("export", "presets", "rename", "user:my-lab-print", "Lab Glossy",
                            without_workspace=True, env_overrides=presets_env)
    assert renamed_user["id"] == "user:my-lab-print" and renamed_user["title"] == "Lab Glossy", renamed_user

    removed_user = cli.call("export", "presets", "remove", "Lab Glossy",
                            without_workspace=True, env_overrides=presets_env)
    assert removed_user["removed"]["id"] == "user:my-lab-print", removed_user
    listed_after_remove = cli.call("export", "presets", "--kind", "photo", without_workspace=True, env_overrides=presets_env)
    assert all(p["id"] != "user:my-lab-print" for p in listed_after_remove)

    # 12. Inspect all exported stills via ImageIO in a single pass
    meta = inspect_images([out_8x10_land, out_8x10_port, out_4x6, out_with_gps, out_no_meta, out_alpha, out_email, out_heif, out_user])

    m_land = meta[str(out_8x10_land)]
    assert m_land["width"] == 3000 and m_land["height"] == 2400, m_land
    assert round(m_land["dpiWidth"]) == 300 and round(m_land["dpiHeight"]) == 300, m_land

    m_port = meta[str(out_8x10_port)]
    assert m_port["width"] == 2400 and m_port["height"] == 3000, m_port
    assert round(m_port["dpiWidth"]) == 300 and round(m_port["dpiHeight"]) == 300, m_port

    m_4x6 = meta[str(out_4x6)]
    assert round(m_4x6["dpiWidth"]) == 150 and round(m_4x6["dpiHeight"]) == 150, m_4x6
    assert m_4x6["hasGPS"] is False, m_4x6
    assert m_4x6.get("model") == "Lutty M1" and m_4x6.get("dateTimeOriginal") == "2026:12:05 10:30:00", m_4x6

    m_gps = meta[str(out_with_gps)]
    assert m_gps["hasGPS"] is True, m_gps

    m_no_meta = meta[str(out_no_meta)]
    assert round(m_no_meta["dpiWidth"]) == 200 and round(m_no_meta["dpiHeight"]) == 200, m_no_meta
    assert m_no_meta["hasGPS"] is False and "model" not in m_no_meta and "dateTimeOriginal" not in m_no_meta, m_no_meta

    m_alpha = meta[str(out_alpha)]
    assert m_alpha["hasAlpha"] is True and m_alpha["width"] == 64 and m_alpha["height"] == 48, m_alpha

    m_email = meta[str(out_email)]
    assert max(m_email["width"], m_email["height"]) <= 1280, m_email

    m_heif = meta[str(out_heif)]
    assert m_heif["width"] == 120 and m_heif["height"] == 80, m_heif

    m_user = meta[str(out_user)]
    assert m_user["width"] == 1800 and m_user["height"] == 1200, m_user
    assert round(m_user["dpiWidth"]) == 600 and round(m_user["dpiHeight"]) == 600, m_user
    assert m_user["hasGPS"] is False, m_user

    # 13. Stage 5 expanded CLI coverage: error paths, export quick, preview, split, automation, sets, mixed user batch, corrupt/v2 store
    sets_env = {**presets_env, "LUTTY_EXPORT_SETS_DIR": str(root / "export-sets")}

    # export presets save error paths
    cli.call("export", "presets", "save", "Bad Proto", "--kind", "photo", "--base-preset", "prototype",
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Chain", "--kind", "photo", "--base-preset", "user:something",
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad GPS", "--kind", "photo", "--base-preset", "web-2048",
             "--strip-gps", "--location", "include",
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Strip Setting", "--kind", "photo", "--base-preset", "web-2048",
             "--settings", '{"stripGPS":"true"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Meta Setting", "--kind", "photo", "--base-preset", "web-2048",
             "--settings", '{"includeMetadata":"false"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad HDR Space", "--kind", "photo", "--base-preset", "hdr-heif",
             "--settings", '{"colorSpace":"srgb"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Print 16", "--kind", "photo", "--base-preset", "print-4x6",
             "--settings", '{"bitDepth":"16"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)

    # prototype rejects photo flags
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    cli.call("export", "plan", root / "proto-bad-dpi", "--preset", "prototype", "--dpi", "300",
             expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "plan", root / "proto-bad-meta", "--preset", "prototype", "--metadata", "omit",
             expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "plan", root / "proto-bad-gps", "--preset", "prototype", "--strip-gps",
             expected=("E_USAGE", 2), env_overrides=sets_env)

    # export plan returns merged typed settings (matching export quick --dry-run)
    merged_plan = cli.call("export", "plan", root / "plan-merged", "--preset", "web-2048",
                           "--dpi", "150", "--metadata", "omit", "--strip-gps", env_overrides=sets_env)
    assert merged_plan["settings"].get("dpi") == 150, merged_plan["settings"]
    assert merged_plan["settings"].get("includeMetadata") == "false", merged_plan["settings"]
    assert merged_plan["settings"].get("stripGPS") == "true", merged_plan["settings"]

    # Create fresh photo, video, and poster-frame user presets for quick, preview, sets, and mixed batch
    user_photo = cli.call(
        "export", "presets", "save", "Client Web 150",
        "--kind", "photo", "--base-preset", "web-2048",
        "--dpi", "150", "--metadata", "omit", "--strip-gps",
        without_workspace=True, env_overrides=sets_env,
    )
    user_video = cli.call(
        "export", "presets", "save", "Client ProRes",
        "--kind", "video", "--base-preset", "custom-video",
        "--settings", '{"codec":"prores-422"}', "--strip-gps",
        without_workspace=True, env_overrides=sets_env,
    )
    assert user_video["video"] == ["mov"] and user_video["container"] == "mov", user_video

    user_poster = cli.call(
        "export", "presets", "save", "Poster PNG Half",
        "--kind", "video", "--base-preset", "poster-frame",
        "--settings", '{"format":"png","time":0.5}',
        without_workspace=True, env_overrides=sets_env,
    )
    assert user_poster["video"] == ["png"] and user_poster["container"] == "png", user_poster

    user_portrait_print = cli.call(
        "export", "presets", "save", "Portrait 4x6",
        "--kind", "photo", "--base-preset", "print-4x6",
        "--settings", '{"orientation":"portrait"}',
        without_workspace=True, env_overrides=sets_env,
    )
    assert user_portrait_print["width"] == 1200 and user_portrait_print["height"] == 1800, user_portrait_print
    assert user_portrait_print["dimensions"]["autoOrient"] is False, user_portrait_print

    # export quick repeats --dpi / --strip-gps / --metadata omit AND user: preset
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    run_for_quick = cli.call("export", "run", root / "quick-target", "--preset", user_photo["id"],
                             "--dpi", "240", "--metadata", "omit", "--strip-gps", env_overrides=sets_env)
    assert run_for_quick["failures"] == 0, run_for_quick
    quick_dry = cli.call("export", "quick", "--dry-run", env_overrides=sets_env)
    assert quick_dry["preset"]["id"] == user_photo["id"], quick_dry
    assert quick_dry["settings"].get("dpi") == 240, quick_dry["settings"]
    quick_run = cli.call("export", "quick", env_overrides=sets_env)
    assert quick_run["failures"] == 0, quick_run
    out_quick = Path(quick_run["jobs"][0]["output"])

    # export preview --preset print-8x10 on portrait still and --preset user:<poster-preset> on video
    cli.call("media", "select", portrait_png, env_overrides=sets_env)
    prev_print = cli.call("export", "preview", root / "prev-print.png", "--preset", "print-8x10", "--aspect", "set",
                          env_overrides=sets_env)
    assert prev_print["width"] == 2400 and prev_print["height"] == 3000, prev_print
    cli.call("media", "select", clip, env_overrides=sets_env)
    prev_poster_path = root / "prev-poster.png"
    prev_poster = cli.call("export", "preview", prev_poster_path, "--preset", user_poster["id"],
                           env_overrides=sets_env)
    assert prev_poster_path.is_file() and abs((prev_poster.get("time") or 0) - 0.5) < 0.1, prev_poster

    # export split with --dpi / --metadata omit / --strip-gps
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    split_run = cli.call("export", "split", root / "out-split", "--preset", "instagram-feed", "--slides", "2",
                         "--dpi", "150", "--metadata", "omit", "--strip-gps", env_overrides=sets_env)
    assert split_run["failures"] == 0 and len(split_run["outputs"]) == 2, split_run
    out_split_0 = Path(split_run["outputs"][0])

    # automation run with --dpi / --metadata omit / --strip-gps
    wf_file = root / "simple.luttyworkflow"
    wf_file.write_text(json.dumps({
        "version": 11,
        "id": str(uuid4()),
        "name": "Export Photo Workflow",
        "steps": [{
            "id": str(uuid4()),
            "title": "Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.1},
        }],
    }), encoding="utf-8")
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    auto_run = cli.call("automation", "run", wf_file, root / "out-auto", "--scope", "selection",
                        "--preset", "web-2048", "--dpi", "180", "--metadata", "omit", "--strip-gps",
                        env_overrides=sets_env)
    assert auto_run["failures"] == 0 and len(auto_run["jobs"]) == 1, auto_run
    out_auto = Path(auto_run["jobs"][0]["output"])

    # export sets save with a user: preset and running --set + repeatable --preset with user: preset
    saved_set = cli.call("export", "sets", "save", "User Client Pack",
                         "--preset", user_photo["id"], "--preset", "instagram-feed",
                         without_workspace=True, env_overrides=sets_env)
    assert [m["preset"] for m in saved_set["members"]] == [user_photo["id"], "instagram-feed"], saved_set
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    set_run = cli.call("export", "run", root / "out-user-set", "--set", "User Client Pack", env_overrides=sets_env)
    assert set_run["failures"] == 0 and len(set_run["jobs"]) == 2, set_run
    assert all(":" not in Path(j["output"]).name for j in set_run["jobs"]), set_run

    multi_run = cli.call("export", "run", root / "out-multi-user",
                         "--preset", user_photo["id"], "--preset", "web-2048", env_overrides=sets_env)
    assert multi_run["failures"] == 0 and len(multi_run["jobs"]) == 2, multi_run

    # Mixed batch with --photo-preset user:... --video-preset user:... (+ --dpi/--metadata/--strip-gps)
    cli.call("media", "select", landscape_jpg, clip, env_overrides=sets_env)
    mixed_user_dry = cli.call(
        "export", "batch", root / "mixed-user-dry", "--scope", "selection",
        "--photo-preset", user_photo["id"], "--video-preset", user_video["id"],
        "--dpi", "200", "--metadata", "omit", "--strip-gps", "--dry-run",
        env_overrides=sets_env,
    )
    assert len(mixed_user_dry["jobs"]) == 2 and mixed_user_dry["skipped"] == [], mixed_user_dry
    video_job_dry = next(j for j in mixed_user_dry["jobs"] if j["file"] == str(clip))
    photo_job_dry = next(j for j in mixed_user_dry["jobs"] if j["file"] == str(landscape_jpg))
    assert "dpi" not in (video_job_dry["recipe"].get("settings") or {}), video_job_dry
    assert "includeMetadata" not in (video_job_dry["recipe"].get("settings") or {}), video_job_dry
    assert (video_job_dry["recipe"].get("settings") or {}).get("stripGPS") == "true", video_job_dry
    assert (photo_job_dry["recipe"].get("settings") or {}).get("dpi") == "200", photo_job_dry

    # Inspect quick, split, and automation exported still metadata
    extra_meta = inspect_images([out_quick, out_split_0, out_auto])
    assert round(extra_meta[str(out_quick)]["dpiWidth"]) == 240 and extra_meta[str(out_quick)]["hasGPS"] is False
    assert "model" not in extra_meta[str(out_quick)]
    assert round(extra_meta[str(out_split_0)]["dpiWidth"]) == 150 and extra_meta[str(out_split_0)]["hasGPS"] is False
    assert "model" not in extra_meta[str(out_split_0)]
    assert round(extra_meta[str(out_auto)]["dpiWidth"]) == 180 and extra_meta[str(out_auto)]["hasGPS"] is False
    assert "model" not in extra_meta[str(out_auto)]

    # E_EXPORT on corrupt JSON and v2 ExportPresets.json via both ID and display name lookup
    corrupt_path = root / "corrupt-presets.json"
    corrupt_path.write_text("{corrupt", encoding="utf-8")
    corrupt_env = {"LUTTY_EXPORT_PRESETS_PATH": str(corrupt_path)}
    cli.call("export", "preset", "user:anything", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=corrupt_env)
    cli.call("export", "preset", "My Display Name", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=corrupt_env)

    v2_path = root / "v2-presets.json"
    v2_path.write_text('{"version":2,"presets":[]}', encoding="utf-8")
    v2_env = {"LUTTY_EXPORT_PRESETS_PATH": str(v2_path)}
    cli.call("export", "preset", "user:anything", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=v2_env)
    cli.call("export", "preset", "My Display Name", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=v2_env)


def record_tray_integration(cli, root):
    import math
    import zlib

    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny record_tray_integration fixtures."

    def write_solid_png(path, width, height, rgb):
        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    def write_tone_wav(path, duration=0.3, freq=440.0, sample_rate=48000):
        count = int(duration * sample_rate)
        samples = [0.2 * math.sin(2.0 * math.pi * freq * i / sample_rate) for i in range(count)]
        pcm = struct.pack(f"<{count}f", *samples)
        riff_size = 36 + len(pcm)
        wav = (
            b"RIFF" + struct.pack("<I", riff_size) + b"WAVE"
            + b"fmt " + struct.pack("<IHHIIHH", 16, 3, 1, sample_rate, sample_rate * 4, 4, 32)
            + b"data" + struct.pack("<I", len(pcm)) + pcm
        )
        path.write_bytes(wav)

    def make_video(path, color_hex, duration=0.5):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", f"color=c={color_hex}:s=64x36:r=24:d={duration}",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", str(path),
            ],
            check=True,
            timeout=30,
        )

    screen_clip = root / "screen.mp4"
    cam_clip = root / "camera.mp4"
    bg_png = root / "background.png"
    slides_png = root / "slides.png"
    overlay_png = root / "overlay.png"
    voice_wav = root / "voice.wav"

    make_video(screen_clip, "0x3366CC", duration=0.5)
    make_video(cam_clip, "0xCC3333", duration=0.5)
    write_solid_png(bg_png, 64, 36, (24, 28, 36))
    write_solid_png(slides_png, 64, 36, (240, 240, 240))
    write_solid_png(overlay_png, 64, 36, (220, 120, 40))
    write_tone_wav(voice_wav, duration=0.3)

    cli.call("workspace", "init")
    cli.call("media", "add", screen_clip, cam_clip, bg_png, slides_png, overlay_png)
    cli.call("media", "select", screen_clip)
    cli.call("media", "moments", "add", "0.2", "--start", "0.1", "--end", "0.3")

    # 1. Record › Capture (idle, countdown, recording, finalising)
    capture_default = cli.call("view", "layout", "--width", 840, "--height", 700, "--page", "record", "--record-section", "capture")
    assert capture_default["page"] == "record"
    assert capture_default["recordSection"] == "capture"
    assert capture_default["recordPhase"] == "idle"
    assert capture_default["trayTransport"] == "none"
    assert capture_default["selectorRole"] == "recordAttachments"
    assert capture_default["traySelector"] == "recordAttachments"
    assert capture_default["lanesHeight"] == 0
    assert capture_default["showsLanes"] is False
    assert capture_default["showsPreviewControls"] is False
    for key in ("timelineTop", "audioLaneTop", "momentsLaneTop"):
        assert key not in capture_default, (key, capture_default)

    for phase in ("idle", "countdown", "recording", "finalising"):
        lay = cli.call("view", "layout", "--width", 840, "--height", 700,
                       "--page", "record", "--record-section", "capture", "--record-phase", phase)
        assert lay["recordPhase"] == phase
        assert lay["trayTransport"] == "none", phase
        assert lay["selectorRole"] == "recordAttachments", phase
        assert lay["traySelector"] == "recordAttachments", phase
        assert lay["lanesHeight"] == 0, phase
        assert lay["showsPreviewControls"] is False, phase

    # 2. Record › Capture › Review
    review_on = cli.call("view", "layout", "--width", 840, "--height", 700,
                         "--page", "record", "--record-section", "capture", "--record-phase", "review")
    assert review_on["trayTransport"] == "recordReview", review_on
    assert review_on["selectorRole"] == "recordAttachments", review_on
    assert review_on["traySelector"] == "recordAttachments", review_on
    assert review_on["showsLanes"] is True and review_on["lanesHeight"] == 44, review_on
    assert review_on["showsPreviewControls"] is False, review_on

    cli.call("view", "lanes", "off")
    review_off = cli.call("view", "layout", "--width", 840, "--height", 700,
                          "--page", "record", "--record-section", "capture", "--record-phase", "review")
    assert review_off["trayTransport"] == "recordReview", review_off
    assert review_off["showsLanes"] is False and review_off["lanesHeight"] == 0, review_off
    assert review_off["lanesCollapsed"] is True, review_off
    cli.call("view", "lanes", "on")

    # 3. Record › Composite (video clip with moment selected -> still zero duplicate clip lanes)
    comp_on = cli.call("view", "layout", "--width", 840, "--height", 700,
                       "--page", "record", "--record-section", "composite")
    assert comp_on["trayTransport"] == "composite", comp_on
    assert comp_on["selectorRole"] == "compositeSources", comp_on
    assert comp_on["traySelector"] == "compositeSources", comp_on
    assert comp_on["showsLanes"] is True and comp_on["lanesHeight"] == 122, comp_on
    assert comp_on["showsPreviewControls"] is False, comp_on
    for key in ("timelineTop", "audioLaneTop", "momentsLaneTop"):
        assert key not in comp_on, (key, comp_on)

    cli.call("view", "lanes", "off")
    comp_off = cli.call("view", "layout", "--width", 840, "--height", 700,
                        "--page", "record", "--record-section", "composite")
    assert comp_off["trayTransport"] == "composite", comp_off
    assert comp_off["showsLanes"] is False and comp_off["lanesHeight"] == 0, comp_off
    assert comp_off["lanesCollapsed"] is True, comp_off
    cli.call("view", "lanes", "on")

    # 4. Record › Stream
    stream_lay = cli.call("view", "layout", "--width", 840, "--height", 700,
                          "--page", "record", "--record-section", "stream")
    assert stream_lay["trayTransport"] == "none", stream_lay
    assert stream_lay["selectorRole"] == "recordAttachments", stream_lay
    assert stream_lay["traySelector"] == "recordAttachments", stream_lay
    assert stream_lay["lanesHeight"] == 0 and stream_lay["showsLanes"] is False, stream_lay
    assert stream_lay["showsPreviewControls"] is False, stream_lay

    # 5. Usage error when --record-section or --record-phase passed on non-record page
    cli.call("view", "layout", "--page", "media", "--record-section", "capture", expected=("E_USAGE", 2))
    cli.call("view", "layout", "--page", "media", "--record-phase", "review", expected=("E_USAGE", 2))

    # Active record page inherits recordSection without --page override
    cli.call("view", "page", "record", "--section", "composite")
    inherited_comp = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert inherited_comp["page"] == "record" and inherited_comp["recordSection"] == "composite"
    assert inherited_comp["trayTransport"] == "composite" and inherited_comp["selectorRole"] == "compositeSources"
    cli.call("view", "page", "media")

    # 6. composite sources add-selection (workspace-backed): role inference, starter layout, duplicates, undo/redo
    cli.call("media", "select", screen_clip, cam_clip, bg_png, slides_png)
    ws_add = cli.call("composite", "sources", "add-selection", "--fit-layout")
    assert ws_add["historyRecorded"] is True, ws_add
    assert ws_add["skippedDuplicates"] == [], ws_add
    assert ws_add["layoutID"] == "presenter-thumbnail", ws_add
    assert [s["role"] for s in ws_add["addedSources"]] == ["screen", "camera", "background", "content"], ws_add["addedSources"]
    assert "projectPath" not in ws_add, ws_add

    ws_dup = cli.call("composite", "sources", "add-selection")
    assert ws_dup["addedSources"] == [] and len(ws_dup["skippedDuplicates"]) == 4, ws_dup
    assert ws_dup["historyRecorded"] is False, ws_dup

    cli.call("history", "undo")
    ws_after_undo = cli.call("workspace", "status")
    assert ws_after_undo.get("compositeProject") is None, ws_after_undo.get("compositeProject")

    cli.call("history", "redo")
    ws_after_redo = cli.call("workspace", "status")
    assert len(ws_after_redo["compositeProject"]["sources"]) == 4, ws_after_redo["compositeProject"]
    assert ws_after_redo["compositeProject"]["scenes"][0]["layoutID"] == "presenter-thumbnail", ws_after_redo["compositeProject"]

    # 7. composite sources add-selection (file-backed PROJECT.json) including audio-only role inference & undo/redo
    proj_path = root / "tray-selection.composite.json"
    cli.call("media", "select", screen_clip, bg_png)
    stored = json.loads(cli.workspace.read_text())
    stored["state"]["selected"].append(str(voice_wav.resolve()))
    cli.workspace.write_text(json.dumps(stored))

    file_add_1 = cli.call("composite", "sources", "add-selection", proj_path, "--fit-layout")
    assert file_add_1["historyRecorded"] is True, file_add_1
    assert file_add_1["projectPath"] == str(proj_path.resolve()), file_add_1
    assert [s["role"] for s in file_add_1["addedSources"]] == ["screen", "background", "voice"], file_add_1["addedSources"]
    assert file_add_1["layoutID"] == "screen", file_add_1
    assert proj_path.is_file()

    cli.call("media", "select", cam_clip, slides_png)
    file_add_2 = cli.call("composite", "sources", "add-selection", "--project", proj_path, "--fit-layout")
    assert file_add_2["historyRecorded"] is True, file_add_2
    assert [s["role"] for s in file_add_2["addedSources"]] == ["camera", "content"], file_add_2["addedSources"]
    assert file_add_2["layoutID"] == "presenter-thumbnail", file_add_2
    assert len(file_add_2["sources"]) == 5, file_add_2

    # Conflicting positional and --project raises usage error
    cli.call("composite", "sources", "add-selection", proj_path, "--project", root / "other.json", expected=("E_USAGE", 2))

    # Undo restores BOTH workspace state AND PROJECT.json on disk
    cli.call("history", "undo")
    on_disk_undo = json.loads(proj_path.read_text())
    ws_file_undo = cli.call("workspace", "status")["compositeProject"]
    assert len(on_disk_undo["sources"]) == 3 and on_disk_undo["scenes"][0]["layoutID"] == "screen", on_disk_undo
    assert len(ws_file_undo["sources"]) == 3 and ws_file_undo["scenes"][0]["layoutID"] == "screen", ws_file_undo

    # Redo restores BOTH workspace state AND PROJECT.json on disk
    cli.call("history", "redo")
    on_disk_redo = json.loads(proj_path.read_text())
    ws_file_redo = cli.call("workspace", "status")["compositeProject"]
    assert len(on_disk_redo["sources"]) == 5 and on_disk_redo["scenes"][0]["layoutID"] == "presenter-thumbnail", on_disk_redo
    assert len(ws_file_redo["sources"]) == 5 and ws_file_redo["scenes"][0]["layoutID"] == "presenter-thumbnail", ws_file_redo

    # 8. record attach: background, content (content1 then content2), overlay, fallback to current, clear, undo/redo
    att_bg = cli.call("record", "attach", "--slot", "background", "--file", bg_png)
    assert att_bg["slot"] == "background" and att_bg["historyRecorded"] is True, att_bg
    assert att_bg["attachments"]["background"] == str(bg_png.resolve()), att_bg

    # Fallback to selected current media when --file omitted, plus secondary->content alias (Plan 64, UX-112)
    cli.call("media", "select", screen_clip)
    att_c1 = cli.call("record", "attach", "--slot", "secondary")
    assert att_c1["slot"] == "content", att_c1
    assert att_c1["file"] == str(screen_clip.resolve()) and att_c1["historyRecorded"] is True, att_c1
    assert att_c1["attachments"]["content1"] == str(screen_clip.resolve()), att_c1
    assert att_c1["attachments"]["content2"] is None, att_c1

    # Second --slot content fills content2
    att_c2 = cli.call("record", "attach", "--slot", "content", "--file", cam_clip)
    assert att_c2["historyRecorded"] is True, att_c2
    assert att_c2["attachments"]["content1"] == str(screen_clip.resolve()), att_c2
    assert att_c2["attachments"]["content2"] == str(cam_clip.resolve()), att_c2

    # Overlay attach & idempotent duplicate
    att_ov = cli.call("record", "attach", "--slot", "overlay", "--file", overlay_png)
    assert att_ov["historyRecorded"] is True and att_ov["attachments"]["overlays"] == [str(overlay_png.resolve())], att_ov
    att_ov_dup = cli.call("record", "attach", "--slot", "overlay", "--file", overlay_png)
    assert att_ov_dup["historyRecorded"] is False, att_ov_dup

    # Clear single slot (--slot background --clear) and verify undo/redo
    clr_bg = cli.call("record", "attach", "--slot", "background", "--clear")
    assert clr_bg["historyRecorded"] is True and clr_bg["attachments"]["background"] is None, clr_bg
    assert clr_bg["attachments"]["content1"] == str(screen_clip.resolve()), clr_bg
    assert clr_bg["attachments"]["content2"] == str(cam_clip.resolve()), clr_bg
    assert clr_bg["attachments"]["overlays"] == [str(overlay_png.resolve())], clr_bg

    cli.call("history", "undo")
    ws_bg_restored = cli.call("workspace", "status")["recordAttachments"]
    assert ws_bg_restored["background"] == str(bg_png.resolve()), ws_bg_restored

    cli.call("history", "redo")
    ws_bg_cleared = cli.call("workspace", "status")["recordAttachments"]
    assert ws_bg_cleared.get("background") is None, ws_bg_cleared

    # Clear all slots (--slot clear) and verify undo/redo
    clr_all = cli.call("record", "attach", "--slot", "clear")
    assert clr_all["historyRecorded"] is True, clr_all
    assert clr_all["attachments"] == {"background": None, "content1": None, "content2": None, "overlays": []}, clr_all

    cli.call("history", "undo")
    ws_all_restored = cli.call("workspace", "status")["recordAttachments"]
    assert ws_all_restored["content1"] == str(screen_clip.resolve()), ws_all_restored
    assert ws_all_restored["content2"] == str(cam_clip.resolve()), ws_all_restored
    assert ws_all_restored["overlays"] == [str(overlay_png.resolve())], ws_all_restored

    cli.call("history", "redo")
    assert cli.call("workspace", "status").get("recordAttachments") is None

    # Error cases for record attach
    cli.call("record", "attach", "--slot", "clear", "--file", bg_png, expected=("E_USAGE", 2))
    cli.call("record", "attach", "--slot", "background", "--file", root / "missing.png", expected=("E_MEDIA", 1))
    cli.call("record", "attach", "--slot", "background", "--file", voice_wav, expected=("E_MEDIA", 1))
    cli.call("record", "attach", "--slot", "overlay", "--file", screen_clip, expected=("E_MEDIA", 1))

    # 9. record attach additional combinations: explicit content1/content2, --slot content --clear,
    #    --slot overlay --clear --file, and E_MEDIA when neither --file nor state.current is set
    overlay_2 = root / "overlay-2.png"
    write_solid_png(overlay_2, 64, 36, (40, 180, 90))
    cli.call("record", "attach", "--slot", "background", "--file", bg_png)
    att_exp_1 = cli.call("record", "attach", "--slot", "content1", "--file", screen_clip)
    assert att_exp_1["attachments"]["content1"] == str(screen_clip.resolve()), att_exp_1
    att_exp_2 = cli.call("record", "attach", "--slot", "content2", "--file", cam_clip)
    assert att_exp_2["attachments"]["content2"] == str(cam_clip.resolve()), att_exp_2
    cli.call("record", "attach", "--slot", "overlay", "--file", overlay_png)
    cli.call("record", "attach", "--slot", "overlay", "--file", overlay_2)

    clr_content = cli.call("record", "attach", "--slot", "content", "--clear")
    assert clr_content["attachments"]["content1"] is None and clr_content["attachments"]["content2"] is None, clr_content
    assert clr_content["attachments"]["background"] == str(bg_png.resolve()), clr_content
    assert len(clr_content["attachments"]["overlays"]) == 2, clr_content

    clr_one_ov = cli.call("record", "attach", "--slot", "overlay", "--clear", "--file", overlay_png)
    assert clr_one_ov["attachments"]["overlays"] == [str(overlay_2.resolve())], clr_one_ov

    # Neither --file nor state.current set -> E_MEDIA
    stored = json.loads(cli.workspace.read_text())
    stored["state"]["current"] = None
    stored["state"]["selected"] = []
    cli.workspace.write_text(json.dumps(stored))
    cli.call("record", "attach", "--slot", "background", expected=("E_MEDIA", 1))

    # 10. composite sources add-selection error paths: empty selection (E_USAGE) & missing file (E_MEDIA)
    cli.call("composite", "sources", "add-selection", expected=("E_USAGE", 2))
    ghost = root / "ghost-deleted.png"
    write_solid_png(ghost, 64, 36, (10, 10, 10))
    cli.call("media", "add", ghost)
    cli.call("media", "select", ghost)
    ghost.unlink()
    cli.call("composite", "sources", "add-selection", expected=("E_MEDIA", 1))

    # 11. Initial creation undo/redo on a brand-new --project file starting from nil workspace.compositeProject
    fresh_ws = root / "fresh-composite-ws.lutty.json"
    fresh_cli = CLI(cli.binary, fresh_ws)
    fresh_cli.call("workspace", "init")
    fresh_cli.call("media", "add", screen_clip, cam_clip)
    fresh_cli.call("media", "select", screen_clip)
    created_proj = root / "initial-created.composite.json"
    assert not created_proj.exists()
    init_add = fresh_cli.call("composite", "sources", "add-selection", "--project", created_proj, "--fit-layout")
    assert init_add["historyRecorded"] is True and created_proj.is_file(), init_add

    # Undo initial creation: removes the newly created file from disk AND restores state.compositeProject to nil
    fresh_cli.call("history", "undo")
    assert not created_proj.exists(), "Undoing initial creation must delete newly created project file"
    assert fresh_cli.call("workspace", "status").get("compositeProject") is None

    # Redo recreates the project file on disk AND restores state.compositeProject
    fresh_cli.call("history", "redo")
    assert created_proj.is_file(), "Redoing initial creation must recreate project file"
    assert len(json.loads(created_proj.read_text())["sources"]) == 1
    assert len(fresh_cli.call("workspace", "status")["compositeProject"]["sources"]) == 1

    # 12. Multi-step `history undo --to` failure atomicity: external .composite.json stays untouched on E_HISTORY
    fresh_cli.call("media", "mark", "pick")
    hist_after_mark = fresh_cli.call("history", "list")["undo"]
    mark_seq = next(item["sequence"] for item in hist_after_mark if item["command"] == "media mark")
    fresh_cli.call("media", "select", cam_clip)
    fresh_cli.call("composite", "sources", "add-selection", "--project", created_proj, "--fit-layout")
    before_fail_bytes = created_proj.read_bytes()
    assert len(json.loads(before_fail_bytes)["sources"]) == 2

    # Corrupt the saved mark out-of-band so the earlier entry in `--to mark_seq` fails validation with E_HISTORY
    fresh_json = json.loads(fresh_ws.read_text())
    fresh_json["state"]["marks"][str(screen_clip.resolve())] = "reject"
    fresh_ws.write_text(json.dumps(fresh_json))

    fresh_cli.call("history", "undo", "--to", str(mark_seq), expected=("E_HISTORY", 1))
    assert created_proj.read_bytes() == before_fail_bytes, "External project file must remain untouched when multi-step undo fails"

    # 13. Headless `ui action key` on Record › Composite (Space / K / B) and `.toggleTimelineLanes` gating
    fresh_cli.call("view", "page", "record", "--section", "composite")
    play_state = fresh_cli.call("ui", "action", "key", "--value", '{"key":"space"}')["state"]
    assert play_state["shortcutAction"] == "playPause" and play_state["playing"] is True, play_state

    seq_stop = fresh_cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([
            {"action": "key", "value": {"key": "space"}},
            {"action": "key", "value": {"key": "k"}},
        ]),
    )["state"]
    assert seq_stop["shortcutAction"] == "stop" and seq_stop["playing"] is False, seq_stop

    cut_key = fresh_cli.call("ui", "action", "key", "--value", '{"key":"b"}')["state"]
    assert cut_key["shortcutAction"] == "compositeCutScene", cut_key

    # `.toggleTimelineLanes` disabled on Capture setup & Stream with exact palette reasons
    fresh_cli.call("view", "page", "record", "--section", "capture")
    lanes_capture = fresh_cli.call("ui", "action", "key", "--value", '{"key":"l","command":true,"option":true}')["state"]
    assert lanes_capture.get("shortcutAction") is None and lanes_capture["lanes"] is True, lanes_capture
    cap_pal = [r for r in fresh_cli.call("palette", "search", "Timeline Lanes", "--limit", "5") if r["id"] == "action:toggleTimelineLanes"]
    assert cap_pal and not cap_pal[0]["enabled"] and cap_pal[0]["disabledReason"] == "Not used while setting up Capture.", cap_pal

    fresh_cli.call("view", "page", "record", "--section", "stream")
    lanes_stream = fresh_cli.call("ui", "action", "key", "--value", '{"key":"l","command":true,"option":true}')["state"]
    assert lanes_stream.get("shortcutAction") is None and lanes_stream["lanes"] is True, lanes_stream
    stream_pal = [r for r in fresh_cli.call("palette", "search", "Timeline Lanes", "--limit", "5") if r["id"] == "action:toggleTimelineLanes"]
    assert stream_pal and not stream_pal[0]["enabled"] and stream_pal[0]["disabledReason"] == "Not used while streaming.", stream_pal


PROTOTYPE = [contract, media, concurrent, grade_and_view, batch_apply, transport, exports, bundled_examples,
             generation_contract, audio_editing, audio_match, shot_match, preview_and_tutorial, media_preview_layout, custom_layout, cleanup_quotes,
             hardening,
             command_palette, analyse_on_open, manual_moments, automation_moments, auto_moments, speed_ramps_conform, one_press_enhance, personal_auto_preferences,
             personal_auto_camera_tags, automation_enhance, automation_workflow_graph, crop_geometry_history, history_compound, media_places, media_versions, cli_parity, export_quick, export_sets, photo_export_presets,
             cull, record_cli, record_tray_integration, composite_cli, composite_regions_cli, record_layout_studio_cli, stream_cli, models_store, text_tokens, smart_masks, depth_effects, settings, instagram_workflow,
             instagram_carousel, instagram_grid_cover_notes, adjustment_brushes, updates_cli, media_missing, stabilization, retouch_brushes, nle_timeline]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=("prototype", "full", "visual"), default="prototype")
    parser.add_argument("--with-ui", action="store_true",
                        help="Include the native GUI tests in the full suite. Opens app windows.")
    parser.add_argument("--match", help="Run scenarios whose name contains this string.")
    parser.add_argument("--cli", type=Path)
    parser.add_argument("--app", type=Path, default=ROOT / "dist/Lutty.app")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/cli-visual")
    options = parser.parse_args()
    if options.cli is None:
        binary = subprocess.check_output(
            [ROOT / "Scripts/build.sh", "cli", "--print-bin-path"], cwd=ROOT, text=True
        )
        options.cli = Path(binary.rstrip("\n"))
    cases = [(case.__name__, case) for case in PROTOTYPE]
    if options.suite == "full":
        from cli_acceptance import scenarios
        from cli_unify import scenarios as unify_scenarios
        from cli_unify_automation import scenarios as unify_automation_scenarios
        from cli_recipe_fidelity import scenarios as recipe_fidelity_scenarios
        cases += scenarios() + unify_scenarios() + unify_automation_scenarios() + recipe_fidelity_scenarios()
        if options.with_ui:
            cases.append(("visual", lambda cli, root: visual(cli, root, options.app.resolve())))
    if options.suite == "visual":
        cases = [("visual", lambda cli, root: visual(cli, root, options.app.resolve()))]

    if options.match:
        pattern = re.compile(options.match)
        cases = [(name, case) for name, case in cases if pattern.search(name)]
        if not cases:
            parser.error("No test scenarios matched.")
    no_samples = {"contract", "cull", "media_versions", "settings", "cli_parity", "instagram_workflow", "instagram_carousel", "instagram_grid_cover_notes", "updates_cli", "export_quick", "export_sets", "photo_export_presets", "auto_moments", "media_missing", "analyse_on_open", "record_layout_studio_cli", "record_tray_integration", "stream_cli", "speed_ramps_conform", "depth_effects", "composite_regions_cli", "retouch_brushes", "automation_workflow_graph", "nle_timeline"}
    no_ffmpeg_tools = {"contract", "cull", "settings", "cli_parity", "updates_cli", "media_missing", "analyse_on_open", "record_layout_studio_cli", "stream_cli", "depth_effects", "retouch_brushes", "automation_workflow_graph"}
    if not PHOTO.is_file() and any(name not in no_samples for name, _ in cases):
        parser.error("Run Scripts/fetch-samples.sh to download and verify the CC0 RAW fixture.")
    needs_ffprobe = any(name not in no_ffmpeg_tools for name, _ in cases)
    needs_ffmpeg = options.suite == "full" or any(name in {"media_versions", "instagram_workflow", "instagram_carousel", "instagram_grid_cover_notes", "export_sets", "photo_export_presets", "auto_moments", "speed_ramps_conform", "composite_regions_cli", "record_tray_integration", "nle_timeline"} for name, _ in cases)
    if (needs_ffprobe and not shutil.which("ffprobe")) or (needs_ffmpeg and not shutil.which("ffmpeg")):
        parser.error("Install ffprobe and FFmpeg to inspect outputs and generate the required fixtures.")
    failures = pending = 0
    for name, case in cases:
        with tempfile.TemporaryDirectory(prefix="lutty-cli-test-") as work:
            root = Path(work)
            cli = CLI(options.cli.resolve(), root / "workspace.json")
            try:
                case(cli, root)
                if name == "visual":
                    options.output.mkdir(parents=True, exist_ok=True)
                    for image in root.glob("*.png"):
                        shutil.copy(image, options.output / image.name)
                print(f"PASS {name}", flush=True)
            except Pending as error:
                pending += 1
                print(f"PENDING {name} ({error})", flush=True)
            except (AssertionError, KeyError, IndexError, OSError, subprocess.SubprocessError) as error:
                failures += 1
                print(f"FAIL {name} ({error})", file=sys.stderr, flush=True)
    print(f"{len(cases) - pending - failures} passed, {pending} pending, {failures} failed")
    return 1 if failures or pending else 0


if __name__ == "__main__":
    sys.exit(main())
