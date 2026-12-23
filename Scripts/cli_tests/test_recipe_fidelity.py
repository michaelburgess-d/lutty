"""Portable recipe and Automation fidelity through the CLI."""

from __future__ import annotations

import hashlib
from json import dumps
from pathlib import Path
import struct
import subprocess
from uuid import uuid4

from .fixtures import encode_png_bytes
from .harness import CLI, scenario

SWAP_CUBE = "LUT_3D_SIZE 2\n0 0 0\n0 0 1\n0 1 0\n0 1 1\n1 0 0\n1 0 1\n1 1 0\n1 1 1\n"
INVERT_CUBE = "LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n"
FILM_PRESET = (
    "[Exposure]\nCurve=1;0;0;0.25;0.15;0.75;0.85;1;1;\n\n"
    "[Film Simulation]\nEnabled=true\nClutFilename=film.cube\nStrength=100\n"
)


def fingerprint(path):
    return "sha256:" + hashlib.sha256(Path(path).read_bytes()).hexdigest()


def halves(path):
    """A 64x36 still: red on the left half, blue on the right (pure Python, no ffmpeg)."""
    row = b"\xff\x00\x00" * 32 + b"\x00\x00\xff" * 32
    Path(path).write_bytes(encode_png_bytes(64, 36, [row] * 36, color_type=2))


def ramp_clip(path):
    """One second of a 64x36 horizontal luma ramp."""
    subprocess.run(
        [
            "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "nullsrc=s=64x36:r=24:d=1",
            "-vf", "geq=lum='X*4':cb=128:cr=128", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(path),
        ],
        check=True,
        timeout=20,
    )


def pixels(path):
    return subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(path), "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
        timeout=20,
    )


def largest_difference(a, b):
    assert len(a) == len(b), (len(a), len(b))
    return max(abs(x - y) for x, y in zip(a, b))


def exposure_style(path, ev=1.0):
    """An exposure-only darktable style, which Lutty runs on scene light for a log source."""
    params = struct.pack("<IffffI", 0, 0.0, ev, 50.0, -4.0, 0)
    Path(path).write_text(
        '<darktable_style version="1.0"><info><name>Plus one</name></info><style>'
        "<plugin><num>0</num><module>6</module><operation>exposure</operation>"
        f"<op_params>{params.hex()}</op_params><enabled>1</enabled><blendop_params></blendop_params>"
        "<multi_priority>0</multi_priority></plugin></style></darktable_style>"
    )


def preset_library(root, name, cube):
    folder = root / name
    folder.mkdir()
    (folder / "look.pp3").write_text(FILM_PRESET)
    if cube is not None:
        (folder / "film.cube").write_text(cube)
    return folder


def workspace(cli, root, name):
    return CLI(cli.binary, root / f"{name}-workspace.json")


@scenario(name="recipe-fidelity-target-crop-variants", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("recipe",), legacy_suite="extension")
def target_crop_variants(cli, root):
    """F5: a crop recipe without variants keeps the target's two saved per-aspect crops."""
    still = root / "halves.png"
    halves(still)
    other = root / "other.png"
    other.write_bytes(still.read_bytes())
    cli.call("workspace", "init")
    cli.call("media", "add", still, other)
    cli.call("media", "select", other)
    cli.call("grade", "auto", "off")
    cli.call("picture", "crop", "--aspect", "16:9")
    recipe = root / "wide.json"
    saved = cli.call("recipe", "save", "Wide", recipe, "--groups", "crop")["recipe"]
    assert saved["version"] == 1 and "variants" not in saved["crop"], saved

    cli.call("media", "select", still)
    cli.call("grade", "auto", "off")
    cli.call("picture", "crop", "--aspect", "1:1", "--rect", "0,0,0.5625,1")
    cli.call("picture", "variant", "save")
    cli.call("picture", "crop", "--aspect", "4:5", "--rect", "0.55,0,0.45,1")
    cli.call("picture", "variant", "save")
    variants = cli.call("picture", "variant", "list")["variants"]
    assert set(variants) == {"1:1", "4:5"}, variants

    cli.call("edit", "recipe", "--recipe-file", recipe)
    grade = cli.call("grade", "show")
    assert grade["crop"] == "16:9" and grade.get("cropVariants") == variants, grade
    for key, (red, blue) in (("1:1", (True, False)), ("4:5", (False, True))):
        cli.call("picture", "variant", "select", key)
        output = root / f"{key.replace(':', 'x')}.png"
        cli.call("export", "preview", output)
        r, _, b = pixels(output)[6:9]
        assert (r > 180) == red and (b > 180) == blue, (key, r, b)

    lut = root / "offline.cube"
    lut.write_text(SWAP_CUBE)
    cli.call("look", "import", lut)
    cli.call("look", "select", lut, "--strength", "0.4")
    lut.unlink()
    cli.call("edit", "recipe", "--recipe-file", recipe)
    grade = cli.call("grade", "show")
    assert grade["look"] == str(lut) and grade["strength"] == 0.4, grade
    assert grade["crop"] == "16:9" and grade["cropVariants"] == variants, grade


@scenario(name="recipe-fidelity-creative-slot", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("recipe",), legacy_suite="extension")
def creative_slot_scene_exposure(cli, root):
    """F6: saving and applying a recipe keeps the creative slot, so a darktable exposure stays on scene light."""
    clip = root / "ramp.mp4"
    ramp_clip(clip)
    style = root / "plus.dtstyle"
    exposure_style(style)
    cli.call("workspace", "init")
    cli.call("media", "add", clip)
    cli.call("grade", "input", "slog3-cine")
    cli.call("grade", "auto", "off")
    cli.call("look", "import", style)
    cli.call("look", "select", style, "--strength", "0.5")
    before = root / "before.png"
    cli.call("export", "preview", before)
    recipe = root / "plus.json"
    saved = cli.call("recipe", "save", "Plus", recipe, "--groups", "styles")["recipe"]
    assert saved["version"] == 2 and saved["look"]["strength"] == 0.5 and saved["styleLayers"] == [], saved
    assert saved["look"]["styleKey"] == fingerprint(style), saved

    layer = cli.call("edit", "recipe", dumps({"look": None, "strength": 1, "styleLayers": [
        {"name": "Plus one", "styleKey": str(style), "strength": 0.5}]}))["edits"][0]["styleLayers"][0]
    as_layer = root / "layer.png"
    cli.call("export", "preview", as_layer)
    assert largest_difference(pixels(before), pixels(as_layer)) >= 3, "the fixture should tell slot from layer"

    cli.call("edit", "recipe", "--recipe-file", recipe)
    grade = cli.call("grade", "show")
    assert grade["look"] == str(style) and grade["strength"] == 0.5 and not grade.get("styleLayers"), grade
    after = root / "after.png"
    cli.call("export", "preview", after)
    assert largest_difference(pixels(before), pixels(after)) <= 1

    legacy = root / "legacy.json"
    layer["styleKey"] = fingerprint(style)
    legacy.write_text(dumps({"id": str(uuid4()), "name": "Plus", "version": 1,
                             "references": {fingerprint(style): "Plus one"}, "styleLayers": [layer]}))
    cli.call("edit", "recipe", "--recipe-file", legacy)
    grade = cli.call("grade", "show")
    assert not grade.get("look") and grade["styleLayers"][0]["styleKey"] == str(style), grade
    replayed = root / "legacy.png"
    cli.call("export", "preview", replayed)
    assert largest_difference(pixels(as_layer), pixels(replayed)) <= 1


@scenario(name="recipe-fidelity-preset-lut-content", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("recipe",), legacy_suite="extension")
def preset_lut_content(cli, root):
    """F7: a recipe and a workflow refuse a library whose same-named LUT differs from the one recorded."""
    still = root / "halves.png"
    halves(still)
    first = preset_library(root, "first", SWAP_CUBE)
    second = preset_library(root, "second", INVERT_CUBE)
    missing = preset_library(root, "missing", None)
    preset = fingerprint(first / "look.pp3")
    assert preset == fingerprint(second / "look.pp3")

    def library(name, folder):
        session = workspace(cli, root, name)
        session.call("workspace", "init")
        session.call("media", "add", still)
        session.call("grade", "auto", "off")
        imports = [folder / "look.pp3"] + ([folder / "film.cube"] if (folder / "film.cube").exists() else [])
        session.call("look", "import", *imports)
        return session

    recorder = library("record", first)
    recorder.call("edit", "recipe", dumps({"styleLayers": [{"name": "Film", "styleKey": str(first / "look.pp3")}]}))
    reference = root / "reference.png"
    recorder.call("export", "preview", reference)
    recipe = root / "film.json"
    saved = recorder.call("recipe", "save", "Film", recipe, "--groups", "styles")["recipe"]
    assert saved["version"] == 2, saved
    assert saved["lutDependencies"] == {preset: {"film.cube": fingerprint(first / "film.cube")}}, saved

    for name, folder in (("second", second), ("missing", missing)):
        message = library(name, folder).call("edit", "recipe", "--recipe-file", recipe,
                                             expected=("E_OPERATION", 1))
        assert "differ" in message, message
    replay = library("replay", first)
    replay.call("edit", "recipe", "--recipe-file", recipe)
    rendered = root / "replay.png"
    replay.call("export", "preview", rendered)
    assert largest_difference(pixels(reference), pixels(rendered)) <= 1

    legacy = dict(saved, version=1)
    legacy.pop("lutDependencies")
    (root / "legacy.json").write_text(dumps(legacy))
    library("legacy", second).call("edit", "recipe", "--recipe-file", root / "legacy.json")

    step = {"id": str(uuid4()), "title": "Choose Film", "dependencyNames": {preset: "look"},
            "lutDependencies": {preset: {"film.cube": fingerprint(first / "film.cube")}},
            "look": {"use": {"_0": preset}}, "strength": 1}
    workflow = root / "film.lutty-workflow.json"
    workflow.write_text(dumps({"version": 3, "id": str(uuid4()), "name": "Film", "steps": [step]}))
    assert cli.call("automation", "validate", workflow, without_workspace=True)["version"] == 3
    message = library("workflow-second", second).call("automation", "apply", workflow,
                                                      expected=("E_AUTOMATION", 1))
    assert "differ" in message, message
    applied = library("workflow-first", first)
    applied.call("automation", "apply", workflow)
    assert applied.call("grade", "show")["look"] == str(first / "look.pp3")
    mislabelled = root / "mislabelled.lutty-workflow.json"
    mislabelled.write_text(dumps({"version": 1, "id": str(uuid4()), "name": "Film", "steps": [step]}))
    message = cli.call("automation", "validate", mislabelled, without_workspace=True, expected=("E_AUTOMATION", 1))
    assert "version 3" in message, message


@scenario(name="recipe-fidelity-auto-frame-json", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("recipe",), legacy_suite="extension")
def auto_frame_json(cli, root):
    """F12: Auto Frame with the old debug variable set prints only the JSON envelope, even for a tiny still.

    A recipe with a look, Auto and a crop does to every five-star photo what Style & Send does, as one step to undo.
    """
    still = root / "halves.png"
    halves(still)
    cli.call("workspace", "init")
    cli.call("media", "add", still)
    result = cli.call("picture", "auto-frame", "--dry-run", env_overrides={"LUTTY_AUTOFRAME_DEBUG": "1"})
    assert isinstance(result, dict), result

    other = root / "other.png"
    halves(other)
    cli.call("media", "add", other)
    cli.call("media", "mark", "5", "--scope", "all")
    cli.call("edit", "recipe", dumps({"picture": {"contrast": 0.2}}), "--scope", "picked")
    before = cli.call("grade", "show")
    edits = cli.call("edit", "recipe", dumps({"look": "warm", "auto": True, "crop": "4:5"}), "--scope", "picked")["edits"]
    assert len(edits) == 2, edits
    for edit in edits:
        x, y, width, height = edit["rectangle"]
        assert edit["look"] == "warm" and edit["auto"] == "auto" and edit["crop"] == "4:5", edit
        assert abs(width * 64 / (height * 36) - 0.8) < 0.03 and height == 1 and 0 <= x <= 1 - width, edit
        assert edit["picture"]["contrast"] == 0.2, "the photo's own edits stay"
    shaped = cli.call("picture", "auto-frame", "--aspect", "1:1", "--mode", "shape", "--dry-run")["decision"]
    assert shaped["crop"] == "1:1" and abs(shaped["rectangle"][2] - 36 / 64) < 0.03, shaped
    cli.call("history", "undo")
    assert cli.call("grade", "show") == before
    cli.call("edit", "recipe", dumps({"crop": "wide"}), expected=("E_USAGE", 2))
    cli.call("edit", "recipe", dumps({"auto": 1}), expected=("E_USAGE", 2))


def scenarios():
    return [
        ("recipe-fidelity-target-crop-variants", target_crop_variants),
        ("recipe-fidelity-creative-slot", creative_slot_scene_exposure),
        ("recipe-fidelity-preset-lut-content", preset_lut_content),
        ("recipe-fidelity-auto-frame-json", auto_frame_json),
    ]
