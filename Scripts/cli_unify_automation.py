#!/usr/bin/env python3
"""Unify Automation CLI scenarios: version 2 workflows with Unify steps, reel recipes and Unify undo in `ui action`.

They run in the full suite and match `--match unify`:

    python3 Scripts/test_cli.py --suite full --match unify-automation --cli PATH

The fixture media are small generated stills and a 3 s clip from cli_unify.media().
"""

from json import dumps, loads
from pathlib import Path
import os
import shutil
import sys
import tempfile
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cli_unify import check_movie, click_track, ffmpeg, media, rgb  # noqa: E402


def step(title, **change):
    return {"id": str(uuid4()), "title": title, **change}


def workflow(name, unify, grades=()):
    return {"version": 2, "id": str(uuid4()), "name": name, "steps": list(grades), "unify": unify}


NIGHT = [
    step("Choose Night Vibe", style="night-vibe"),
    step("Pace", options={"photoSeconds": 2, "maxClipSeconds": 2, "vibeStrength": 0.5},
         fields=["photoSeconds", "maxClipSeconds", "vibeStrength"]),
]
# The same reel written as plain options, for the parity checks.
NIGHT_OPTIONS = {"style": "night-vibe", "photoSeconds": 2, "maxClipSeconds": 2, "vibeStrength": 0.5}
LIFT = {"id": str(uuid4()), "title": "Lift", "dependencyNames": {}, "picture": {"exposure": 1.0}}


def workflow_compatibility(cli, root):
    """Version 1 summaries are unchanged; version 2 lists Unify steps; per-file commands refuse Unify-only workflows."""
    bright, clip, dark = media(root / "fixture")
    old = root / "old.lutty-workflow.json"
    old.write_text(dumps({"version": 1, "id": str(uuid4()), "name": "Exposure", "steps": [LIFT]}))
    summary = cli.call("automation", "validate", old, without_workspace=True)
    assert summary["version"] == 1 and "unifySteps" not in summary and [s["title"] for s in summary["steps"]] == ["Lift"]
    night = root / "night.lutty-workflow.json"
    night.write_text(dumps(workflow("Night reel", NIGHT)))
    summary = cli.call("automation", "validate", night, without_workspace=True)
    assert summary["version"] == 2 and summary["steps"] == []
    assert [s["title"] for s in summary["unifySteps"]] == ["Choose Night Vibe", "Pace"], summary
    assert not any(s["namesFiles"] for s in summary["unifySteps"])
    future = root / "future.json"
    future.write_text(dumps({"version": 999, "id": str(uuid4()), "name": "Later", "steps": []}))
    message = cli.call("automation", "validate", future, without_workspace=True, expected=("E_AUTOMATION", 1))
    assert "newer version" in message, message
    cli.call("workspace", "init")
    cli.call("media", "add", bright)
    cli.call("automation", "apply", night, expected=("E_AUTOMATION", 1))
    cli.call("automation", "preview", night, expected=("E_AUTOMATION", 1))
    cli.call("unify", "plan", bright, "--saved", expected=("E_USAGE", 2))


def workflow_plan_parity(cli, root):
    """`--workflow` gives the same reel and plan as the equivalent options, and a recipe replays it exactly."""
    bright, clip, dark = media(root / "fixture")
    night = root / "night.lutty-workflow.json"
    night.write_text(dumps(workflow("Night reel", NIGHT)))
    base = dumps({"fps": 24})
    replayed = cli.call("unify", "plan", dark, bright, clip, "--options", base, "--workflow", night,
                        without_workspace=True)
    explicit = cli.call("unify", "plan", dark, bright, clip, "--options", dumps({"fps": 24, **NIGHT_OPTIONS}),
                        without_workspace=True)
    assert replayed["inputs"] == explicit["inputs"] == [str(dark), str(bright), str(clip)]
    assert replayed["options"] == explicit["options"], (replayed["options"], explicit["options"])
    assert replayed["plan"] == explicit["plan"]
    assert replayed["workflow"]["version"] == 2 and "workflow" not in explicit
    # A recipe folder holds the replayed reel; plain unify plan reads it back to the same plan.
    folder = root / "recipe"
    folder.mkdir()
    written = cli.call("unify", "recipe", folder, dark, bright, clip, "--options", base, "--workflow", night,
                       without_workspace=True)
    assert loads(Path(written["filesPath"]).read_text()) == replayed["inputs"]
    assert written["unappliedGradeSteps"] == 0
    again = cli.call("unify", "plan", "--files-from", written["filesPath"], "--options-file", written["optionsPath"],
                     without_workspace=True)
    assert again["plan"] == replayed["plan"]
    cli.call("unify", "recipe", folder, dark, "--workflow", night, without_workspace=True, expected=("E_EXISTS", 1))
    # A workflow that records its own media needs no input paths, and reports media that has gone.
    reordered = root / "media.lutty-workflow.json"
    reordered.write_text(dumps(workflow("Media", [step("Reorder Unify Media", sources=[str(clip), str(bright)])])))
    listed = cli.call("unify", "plan", "--workflow", reordered, without_workspace=True)
    assert listed["inputs"] == [str(clip), str(bright)]
    gone = root / "gone.lutty-workflow.json"
    gone.write_text(dumps(workflow("Gone", [step("Media", sources=[str(root / "missing.jpg")])])))
    message = cli.call("unify", "plan", bright, "--workflow", gone, without_workspace=True, expected=("E_AUTOMATION", 1))
    assert "missing" in message, message


def workflow_grades_and_render(cli, root):
    """Grade steps apply to each source's saved grade without saving it, and a replayed reel renders."""
    bright, clip, dark = media(root / "fixture")
    lifted = root / "lift.lutty-workflow.json"
    lifted.write_text(dumps(workflow("Lifted reel", [step("Pace", options={"photoSeconds": 1}, fields=["photoSeconds"])],
                                     grades=[LIFT])))
    keep = dumps({"styling": "keep-edits", "draft": True, "motion": "none", "framing": "fit"})
    brighter, plain = root / "lifted.png", root / "plain.png"
    rendered = cli.call("unify", "frame", brighter, dark, "--options", keep, "--workflow", lifted, without_workspace=True)
    assert (rendered["width"], rendered["height"]) == (960, 540), rendered
    cli.call("unify", "frame", plain, dark, "--options", keep, without_workspace=True)
    assert sum(rgb(brighter, 480, 270)) > sum(rgb(plain, 480, 270)) + 15, (rgb(brighter, 480, 270), rgb(plain, 480, 270))
    cli.call("workspace", "init")
    cli.call("media", "add", dark)
    before = cli.call("grade", "show", "--file", dark)
    output = root / "lifted.mp4"
    result = cli.call("unify", "run", output, bright, dark, "--options", dumps({"draft": True, "fps": 24}),
                      "--workflow", lifted)
    assert result["summary"]["segments"] == 2 and result["options"]["photoSeconds"] == 1
    check_movie(result, result["summary"])
    assert cli.call("grade", "show", "--file", dark) == before


def ui_undo(cli, root):
    """⌘Z and ⇧⌘Z on the Unify tab undo and redo the reel, with the app's labels; grades are untouched."""
    bright, clip, dark = media(root / "fixture")
    cli.call("workspace", "init")
    assert cli.call("view", "page", "unify")["page"] == "unify"
    edits = [
        {"action": "unify", "value": {"add": [str(bright), str(dark)]}},
        {"action": "unify", "value": {"style": "noir"}},
        {"action": "unify", "value": {"options": {"vibeStrength": 0.5}}},
        {"action": "unify", "value": {"move": {"file": str(dark), "before": str(bright)}}},
        {"action": "key", "value": {"key": "z", "command": True}},
        {"action": "key", "value": {"key": "z", "command": True}},
        {"action": "key", "value": {"key": "z", "command": True}},
    ]
    reel = cli.call("ui", "action", "sequence", "--value", dumps(edits))["state"]["unify"]
    assert reel["files"] == [str(bright), str(dark)] and reel["options"]["style"] == "slideshow", reel
    assert reel["undo"] == ["Add Unify Media"], reel
    assert reel["redo"] == ["Choose Noir", "Adjust Unify Options", "Reorder Unify Media"], reel
    redo = {"action": "key", "value": {"key": "z", "command": True, "shift": True}}
    state = cli.call("ui", "action", "sequence", "--value", dumps(edits + [redo, redo]))["state"]
    reel = state["unify"]
    assert state["shortcutAction"] == "redo" and reel["options"]["style"] == "noir" and reel["options"]["vibeStrength"] == 0.5
    assert reel["undo"] == ["Adjust Unify Options", "Choose Noir", "Add Unify Media"] and reel["redo"] == ["Reorder Unify Media"]
    # A recipe opens as one step, and a workflow applies its Unify steps as one step.
    folder = root / "recipe"
    folder.mkdir()
    cli.call("unify", "recipe", folder, dark, bright, "--style", "memories", without_workspace=True)
    night = root / "night.lutty-workflow.json"
    night.write_text(dumps(workflow("Night reel", NIGHT)))
    opened = cli.call("ui", "action", "sequence", "--value", dumps([
        {"action": "unify", "value": {"recipe": str(folder)}},
        {"action": "unify", "value": {"workflow": str(night)}},
    ]))["state"]["unify"]
    assert opened["files"] == [str(dark), str(bright)] and opened["options"]["style"] == "night-vibe"
    assert opened["options"]["photoSeconds"] == 2 and opened["undo"] == ["Apply Night reel", "Open Reel Recipe"], opened
    cli.call("ui", "action", "unify", "--value", dumps({"options": {"fps": 7}}), expected=("E_USAGE", 2))
    cli.call("ui", "action", "unify", "--value", dumps({"style": "noir", "defaults": True}), expected=("E_USAGE", 2))


def recipe_options_and_errors(cli, root):
    folder = root / "recipe"
    folder.mkdir()
    bright = folder / "bright.png"
    ffmpeg("-f", "lavfi", "-i", "color=c=white:s=64x36", "-frames:v", "1", bright)
    click_track(folder / "music.wav", seconds=1)
    files = folder / "files.json"
    options = folder / "options.json"
    files.write_text(dumps([str(bright)]))
    cli.call("workspace", "init")
    plan = ("unify", "plan", "--files-from", files, "--options-file", options)
    opened = ("ui", "action", "unify", "--value", dumps({"recipe": str(folder)}))
    options.write_text("[]")
    assert "JSON object" in cli.call(*plan, without_workspace=True, expected=("E_USAGE", 2))
    assert "JSON object" in cli.call(*opened, expected=("E_UNIFY", 1))
    options.write_text("{}")
    assert cli.call(*opened)["state"]["unify"]["options"] == cli.call(*plan, without_workspace=True)["options"]
    options.write_text(dumps({"audio": {"soundtrack": "music.wav"}}))
    assert cli.call(*opened)["state"]["unify"]["options"] == cli.call(*plan, without_workspace=True)["options"]
    # Use an isolated home-relative target and delete it through the fixture context manager.
    home = Path.home()
    with tempfile.TemporaryDirectory(prefix=".lutty-recipe-test-", dir=home) as temporary:
        music = Path(temporary) / "music.wav"
        shutil.copyfile(folder / "music.wav", music)
        options.write_text(dumps({"audio": {"soundtrack": "~/" + str(music.relative_to(home))}}))
        planned = cli.call(*plan, without_workspace=True)["options"]
        assert cli.call(*opened)["state"]["unify"]["options"] == planned
        assert planned["audio"]["soundtrack"] == str(music)

    output = root / "output"
    output.mkdir()
    if os.geteuid() != 0:
        output.chmod(0o500)
        try:
            error = cli.call("unify", "recipe", output, bright, without_workspace=True, expected=("E_IO", 1))
            assert "denied" in error.lower() or "permission" in error.lower(), error
            assert not list(output.iterdir())
        finally:
            output.chmod(0o700)
    # A dangling symlink still occupies a recipe filename.
    (output / "options.json").symlink_to(output / "missing")
    cli.call("unify", "recipe", output, bright, without_workspace=True, expected=("E_EXISTS", 1))
    assert list(output.iterdir()) == [output / "options.json"]
    assert (output / "options.json").is_symlink()


def scenarios():
    return [
        ("unify-automation-compatibility", workflow_compatibility),
        ("unify-automation-plan-parity", workflow_plan_parity),
        ("unify-automation-grades-and-render", workflow_grades_and_render),
        ("unify-automation-ui-undo", ui_undo),
        ("unify-automation-recipe-options-and-errors", recipe_options_and_errors),
    ]
