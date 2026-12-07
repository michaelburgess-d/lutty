"""Grading, styles, auto-enhance, shot match, masks, depth, brushes, geometry/history, stabilization, and text tokens scenarios."""

import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
from uuid import uuid4
import zlib

from .fixtures import (
    decode_rgba_pixels,
    tiny_png,
    write_jpeg_with_camera,
    write_jpeg_with_exif,
    write_png,
    write_solid_gray_png,
    write_solid_png,
)
from .harness import CHART, CLI, PHOTO, SAMPLES, WARM, digest, probe, setup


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
        assert [step["step"] for step in row["steps"]] == ["tone", "whiteBalance", "vibrance", "level", "audio"]
        assert row["steps"][4]["state"] == "unavailable" and row["steps"][4]["changed"] == []
    assert any(step["state"] == "applied" for step in rows[str(photo)]["steps"][:3])
    assert "picture" in rows[str(photo)]["decision"]
    assert digest(cli.workspace) == baseline and not lock.exists()
    # Without --steps, Enhance runs the disjoint defaults: opt-in steps (clarity, level, audioClean, stabilise) stay off.
    default = cli.call("edit", "enhance", "--scope", "all", "--dry-run")
    for row in default["results"]:
        assert [step["step"] for step in row["steps"]] == ["tone", "whiteBalance", "vibrance", "audio"]
    for invalid in ("", "tone,unknown", "tone,"):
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

    applied = cli.call("edit", "enhance", "--steps", "tone,clarity", "--file", photo)
    assert not applied["dryRun"] and applied["results"][0]["decision"]["picture"]["definition"] > 0
    assert cli.call("grade", "show")["picture"]["definition"] > 0
    cli.call("edit", "enhance", "--file", photo, "--off", "tone")
    baseline = digest(cli.workspace)
    skipped = cli.call("edit", "enhance", "--steps", "tone")["results"][0]
    assert skipped["steps"][0]["state"] in ("off", "ok")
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
    cli.call("edit", "enhance", "--file", photo, "--off", "clarity")
    scoped = cli.call("edit", "enhance", "--scope", "selection", "--steps", "clarity")
    assert set(scoped["files"]) == {str(photo), str(hidden)}
    assert {row["file"]: row["steps"][0]["state"] for row in scoped["results"]} == {
        str(photo): "ok", str(hidden): "applied",
    }
    saved = json.loads(cli.workspace.read_text())["state"]["decisions"]
    assert saved[str(hidden)]["picture"]["definition"] > 0 and str(unselected) not in saved

    cli.call("edit", "enhance", "--file", unselected, "--off", "level")
    baseline = digest(cli.workspace)
    record = cli.call("workspace", "status")["enhanceByFile"][str(unselected)]
    assert record == {"off": ["level"]}
    declined = cli.call("edit", "enhance", "--file", unselected, "--steps", "level")
    assert declined["results"][0]["steps"][0]["state"] == "off"
    assert str(unselected) not in json.loads(cli.workspace.read_text())["state"]["decisions"]
    assert digest(cli.workspace) == baseline
    permitted = cli.call("edit", "enhance", "--file", unselected, "--on", "level", "--dry-run")
    assert permitted["results"][0]["declined"] == [] and digest(cli.workspace) == baseline
    moved = unselected.with_name("moved-preference.jpg")
    unselected.rename(moved)
    cli.call("workspace", "relink", unselected, moved)
    relinked = cli.call("workspace", "status")["enhanceByFile"]
    assert relinked.get(str(moved)) == record and str(unselected) not in relinked
    cli.call("edit", "enhance", "--file", moved, "--on", "level")
    assert str(moved) not in cli.call("workspace", "status").get("enhanceByFile", {})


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
    # Opt-in steps stay off, so Enhance on Open runs only the default steps.
    assert set(opened["enhanceByFile"][str(clip)]["opened"]["steps"]) == {"tone", "whiteBalance", "vibrance", "audio"}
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


def depth_effects(cli, root):
    import zlib

    still = root / "depth-still.png"
    write_solid_png(still, 32, 24, (40, 120, 200))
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


def adjustment_brushes(cli, root):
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

    # Hybrid layers (Plan 105): a single layer can hold adjustments, styleKey, and texture together,
    # and add-adjustment accepts migrated Local Mask Brush Presets (--preset).
    lut_added = cli.call("style", "layers", "add", "warm")
    lut_layer_id = lut_added["layer"]["id"]
    hybrid_from_lut = cli.call(
        "style", "layers", "set", lut_layer_id,
        json.dumps({"adjustments": {"exposure": 0.2}}),
    )
    assert hybrid_from_lut["layer"]["styleKey"] == "warm"
    assert abs(hybrid_from_lut["layer"]["adjustments"]["exposure"] - 0.2) < 1e-6

    preset_added = cli.call("style", "layers", "add-adjustment", "--preset", "dodge")
    preset_layer = preset_added["layer"]
    assert preset_layer["name"] == "Dodge Mask"
    assert preset_layer["adjustments"]["exposure"] > 0
    cli.call("style", "layers", "add-adjustment", "--preset", "unknown-preset", expected=("E_USAGE", 2))

    adj_added = cli.call(
        "style", "layers", "add-adjustment",
        "--name", "Undoable Adj",
        "--adjustments", json.dumps({"exposure": 0.3}),
    )
    adj_layer_id = adj_added["layer"]["id"]

    # add-adjustment undo/redo.
    cli.call("history", "undo")
    after_adj_undo = cli.call("style", "layers", "list")["layers"]
    assert all(l["id"] != adj_layer_id for l in after_adj_undo)
    cli.call("history", "redo")
    after_adj_redo = cli.call("style", "layers", "list")["layers"]
    assert any(l["id"] == adj_layer_id for l in after_adj_redo)

    # Adjustment layer can also receive styleKey and texture (hybrid), then clear styleKey while keeping adjustments.
    hybrid_adj = cli.call(
        "style", "layers", "set", adj_layer_id,
        json.dumps({"styleKey": "warm", "texture": {"glow": 0.3}}),
    )
    assert hybrid_adj["layer"]["styleKey"] == "warm"
    assert abs(hybrid_adj["layer"]["texture"]["glow"] - 0.3) < 1e-6
    assert abs(hybrid_adj["layer"]["adjustments"]["exposure"] - 0.3) < 1e-6
    cleared_style = cli.call(
        "style", "layers", "set", adj_layer_id,
        json.dumps({"styleKey": None}),
    )
    assert cleared_style["layer"].get("styleKey") is None
    assert abs(cleared_style["layer"]["adjustments"]["exposure"] - 0.3) < 1e-6


def retouch_brushes(cli, root):
    import struct
    import zlib

    cli.call("workspace", "init")
    sky = root / "sky-dust.png"
    # Flat sky with two dark sensor dust spots at (20, 32) and (44, 24) (top-down PNG y).
    def sky_pixel(x, y):
        if (x - 20) ** 2 + (y - 32) ** 2 <= 3 or (x - 44) ** 2 + (y - 24) ** 2 <= 3:
            return (60, 75, 95)
        return (175, 200, 230)

    write_png(sky, 64, 64, sky_pixel, rgba=True)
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
    write_png(second, 64, 64, lambda x, y: (150, 160, 170), rgba=True)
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


def crop_geometry_history(cli, root):
    import struct
    import zlib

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

    # 7. edit enhance (--dry-run & --off preserve redo; Enhance / Enhance Selection)
    cli.call("media", "select", second)
    cli.call("picture", "reset")
    cli.call("grade", "auto", "default")
    before_enhance = cli.call("grade", "show", "--file", second)
    # Put an entry on redo before --dry-run and --off checks
    cli.call("picture", "set", '{"warmth":0.1}')
    cli.call("history", "undo")
    hist_before_enhance = cli.call("history", "list")
    assert len(hist_before_enhance["redo"]) == 1
    cli.call("edit", "enhance", "--steps", "clarity", "--dry-run")
    cli.call("edit", "enhance", "--off", "level")
    assert cli.call("history", "list") == hist_before_enhance

    cli.call("edit", "enhance", "--steps", "clarity")
    after_enhance = cli.call("grade", "show", "--file", second)
    assert after_enhance["picture"]["definition"] > 0
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance"
    assert top["scope"] == "media" and top["files"] == [str(second)], top
    cli.call("history", "undo")
    assert cli.call("grade", "show", "--file", second) == before_enhance
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", second) == after_enhance

    # --off / --on on any step updates per-file preferences without creating an edit history entry
    hist_after_enhance = cli.call("history", "list")
    cli.call("edit", "enhance", "--off", "tone")
    assert cli.call("history", "list") == hist_after_enhance
    cli.call("edit", "enhance", "--on", "tone")
    assert cli.call("history", "list") == hist_after_enhance

    # Enhance Selection with non-current --scope even when only 1 file changes
    cli.call("media", "select", first)
    cli.call("picture", "reset")
    cli.call("grade", "auto", "default")
    cli.call("media", "select", first, second)  # second already has clarity; first is neutral
    cli.call("edit", "enhance", "--steps", "clarity", "--scope", "selection")
    top = cli.call("history", "list")["undo"][0]
    assert top["command"] == "edit enhance" and top["label"] == "Enhance Selection"
    assert top["scope"] == "batch" and top["files"] == [str(first)], top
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

    # 11i. Camera log tags seeded on edit enhance and history undo (item 3)
    cam_ws = root / "cam-tag-workspace.json"
    cam_cli = CLI(cli.binary, cam_ws)
    cam_cli.call("workspace", "init")
    cam_cli.call("media", "add", clip)
    cam_cli.call("media", "select", clip)
    raw_cam = json.loads(cam_ws.read_text())
    raw_cam["state"]["cameraLogTags"][str(clip)]["profile"] = "appleLog"
    cam_ws.write_text(json.dumps(raw_cam))
    cam_cli.call("edit", "enhance", "--steps", "clarity")
    after_cam_enhance = cam_cli.call("grade", "show", "--file", clip)
    assert after_cam_enhance["input"] == "appleLog" and after_cam_enhance["picture"]["definition"] > 0, after_cam_enhance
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
