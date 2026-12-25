"""Unify and Unify Automation CLI scenarios (using session-cached media fixtures)."""

from __future__ import annotations

from array import array
from json import dumps, loads
import os
from pathlib import Path
import selectors
import shlex
import shutil
import signal
import subprocess
import tempfile
import time
from uuid import uuid4
import wave

from .fixtures import (
    UNIFY_OPTIONS as OPTIONS,
    UNIFY_ORDER as ORDER,
    copy_unify_media,
    tiny_png,
    write_click_track_wav as click_track,
)
from .harness import CLI, digest, probe, register_scenario, scenario

STYLES = [
    "slideshow", "screensaver", "day-vibe", "night-vibe", "party-vibe", "cinematic", "memories", "noir",
    "highlights", "before-after", "beat-sync",
]


def ffmpeg(*arguments):
    subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, arguments)], check=True, timeout=60)


def media(folder):
    """Populate `folder` with the session-cached Unify fixture media."""
    return copy_unify_media(Path(folder))


def save_grades(cli, folder):
    """Saved grades the Unify commands must pick up: a 1:1 crop on the bright photo and Warm on the dark one."""
    bright, clip, dark = [folder / name for name in ORDER]
    cli.call("workspace", "init")
    cli.call("media", "add", bright, clip, dark)
    cli.call("media", "select", bright)
    cli.call("picture", "crop", "--aspect", "1:1")
    cli.call("media", "select", dark)
    cli.call("look", "select", "warm")
    cli.call("media", "select", bright, clip, dark)


def ffprobe_movie(path):
    result = loads(subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", str(path)],
        timeout=20,
    ))
    video = next(stream for stream in result["streams"] if stream["codec_type"] == "video")
    audio = [stream for stream in result["streams"] if stream["codec_type"] == "audio"]
    return video, audio, float(result["format"]["duration"])


def decode_frames(path):
    """Decode every video frame; ffmpeg fails on a corrupt movie."""
    output = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v:0", "-f", "null", "-"],
        capture_output=True, text=True, timeout=120,
    )
    assert output.returncode == 0 and not output.stderr.strip(), output.stderr


def check_movie(result, plan):
    """The movie decodes, and its size, duration and audio agree with the plan and the command result."""
    movie = Path(result["output"])
    video, audio, duration = ffprobe_movie(movie)
    assert (video["width"], video["height"]) == (plan["width"], plan["height"]), (video, plan["width"])
    assert (result["width"], result["height"]) == (plan["width"], plan["height"]), result
    frame_sec = 1 / plan["fps"]
    assert abs(float(video["duration"]) - plan["duration"]) <= frame_sec + 1e-3, (video["duration"], plan["duration"])
    assert abs(duration - plan["duration"]) <= 0.1, (duration, plan["duration"])
    assert abs(result["duration"] - plan["duration"]) <= 0.1, result
    assert bool(audio) == plan["hasAudio"] == result["hasAudio"], (audio, plan["hasAudio"])
    if audio:
        assert audio[0]["codec_name"] == "aac" and int(audio[0]["sample_rate"]) == 48_000, audio
    assert result["fileSize"] == movie.stat().st_size > 0
    decode_frames(movie)
    assert not [entry for entry in os.listdir(movie.parent) if entry.startswith(".lutty-")]


def rgb(path, x, y):
    data = subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(path), "-vf", f"crop=1:1:{x}:{y}",
         "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
        timeout=20,
    )
    return tuple(data[:3])


@scenario(name="unify-styles", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("unify",), legacy_suite="extension")
def styles(cli, root):
    result = cli.call("unify", "styles", without_workspace=True)
    assert [style["id"] for style in result["styles"]] == STYLES, result["styles"]
    titles = {style["id"]: style["title"] for style in result["styles"]}
    assert titles["before-after"] == "Before / After" and titles["beat-sync"] == "Beat Sync"
    assert all(style["icon"] and style["detail"] and style["recipe"]["photoSeconds"] > 0 for style in result["styles"])
    recipes = {style["id"]: style["recipe"] for style in result["styles"]}
    assert recipes["before-after"]["beforeAfter"] and recipes["before-after"]["motion"] == "none"
    assert recipes["beat-sync"]["beatSync"] and recipes["beat-sync"]["clipAudio"] == "mute"
    assert recipes["highlights"]["targetSeconds"] == 30 and recipes["slideshow"]["targetSeconds"] is None
    assert result["defaults"]["style"] == "slideshow" and result["frameRates"] == [24, 25, 30, 60]
    inventory = cli.call("capabilities", without_workspace=True)
    assert [style["id"] for style in inventory["unifyStyles"]] == STYLES
    usage = {entry["command"]: entry["usage"] for entry in inventory["commands"]}
    assert {"unify styles", "unify plan", "unify frame", "unify run"} <= usage.keys()
    assert "|".join(STYLES) in usage["unify plan"]
    assert "unify" in usage["view page"]
    cli.call("workspace", "init")
    assert cli.call("view", "page", "unify")["page"] == "unify"


@scenario(name="unify-plan-order-and-partial-options", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def plan_order_and_options(cli, root):
    bright, clip, dark = media(root / "fixture")
    options = root / "partial.json"
    options.write_text(dumps({"photoSeconds": 3, "transition": "cut", "maxClipSeconds": 2}))
    forward = cli.call("unify", "plan", bright, clip, dark, "--options-file", options, without_workspace=True)
    plan = forward["plan"]
    assert forward["inputs"] == [str(bright), str(clip), str(dark)]
    assert [segment["source"] for segment in plan["segments"]] == forward["inputs"]
    assert [segment["item"] for segment in plan["segments"]] == [0, 1, 2]
    assert [segment["kind"] for segment in plan["segments"]] == ["photo", "clip", "photo"]
    assert [segment["duration"] for segment in plan["segments"]] == [3, 2, 3], plan["segments"]
    assert plan["style"] == "slideshow" and plan["duration"] == 8 and (plan["width"], plan["height"]) == (1920, 1080)
    assert forward["options"]["photoSeconds"] == 3 and forward["options"]["style"] == "slideshow"
    assert forward["summary"]["frameCount"] == plan["frameCount"] == 240
    assert [item["kind"] for item in forward["items"]] == ["photo", "clip", "photo"]
    assert forward["items"][1]["hasAudio"] and "activity" not in forward["items"][1]
    reverse = cli.call("unify", "plan", dark, clip, bright, "--style", "noir", "--options", dumps({"photoSeconds": 3}),
                       without_workspace=True)
    assert [segment["source"] for segment in reverse["plan"]["segments"]] == [str(dark), str(clip), str(bright)]
    assert reverse["plan"]["style"] == "noir"
    manifest = root / "fixture/reordered.json"
    manifest.write_text(dumps(["clip.mp4", "dark.jpg", "clip.mp4", "bright.png"]))
    listed = cli.call("unify", "plan", "--files-from", manifest, without_workspace=True)
    assert listed["inputs"] == [str(clip), str(dark), str(clip), str(bright)]
    assert [segment["item"] for segment in listed["plan"]["segments"]] == [0, 1, 2, 3]
    piped = cli.call("unify", "plan", "--files-from", "-", without_workspace=True, stdin=f"{dark}\0{bright}\0")
    assert piped["inputs"] == [str(dark), str(bright)]


@scenario(name="unify-invalid-options", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def invalid_options(cli, root):
    bright, clip, dark = media(root / "fixture")
    plan = ("unify", "plan", bright)
    usage = ("E_USAGE", 2)
    assert "colour" in cli.call(*plan, "--options", '{"colour":1}', expected=usage, without_workspace=True)
    assert "Photo duration" in cli.call(*plan, "--options", '{"photoSeconds":0.1}', expected=usage, without_workspace=True)
    assert "style" in cli.call(*plan, "--options", '{"style":"disco"}', expected=usage, without_workspace=True)
    assert "wrong type" in cli.call(*plan, "--options", '{"fps":"fast"}', expected=usage, without_workspace=True)
    assert "Unknown Unify audio" in cli.call(*plan, "--options", '{"audio":{"music":"x.wav"}}', expected=usage,
                                             without_workspace=True)
    assert "Frame rate" in cli.call(*plan, "--options", '{"fps":29}', expected=usage, without_workspace=True)
    assert "Title card" in cli.call(*plan, "--options", '{"title":{"title":" "}}', expected=usage, without_workspace=True)
    cli.call(*plan, "--options", "[1,2]", expected=usage, without_workspace=True)
    cli.call(*plan, "--options", "{", expected=usage, without_workspace=True)
    cli.call(*plan, "--style", "disco", expected=usage, without_workspace=True)
    options = root / "options.json"
    options.write_text("{}")
    cli.call(*plan, "--options", "{}", "--options-file", options, expected=usage, without_workspace=True)
    cli.call("unify", "plan", expected=usage, without_workspace=True)
    cli.call(*plan, "--files-from", root / "fixture/order.txt", expected=usage, without_workspace=True)
    cli.call("unify", "plan", "--scope", "all", expected=usage, without_workspace=True)
    cli.call("unify", "plan", root / "missing.png", expected=("E_MEDIA", 1), without_workspace=True)
    (root / "notes.txt").write_text("not media")
    cli.call("unify", "plan", root / "notes.txt", expected=("E_MEDIA", 1), without_workspace=True)
    cli.call(*plan, "--options", '{"audio":{"soundtrack":"nowhere.wav"}}', expected=("E_MEDIA", 1),
             without_workspace=True)
    cli.call("unify", "run", root / "movie.mov", bright, expected=usage, without_workspace=True)
    cli.call("unify", "frame", root / "frame.tiff", bright, expected=usage, without_workspace=True)
    cli.call("unify", "run", root / "absent/movie.mp4", bright, expected=usage, without_workspace=True)
    cli.call("unify", "frame", root / "frame.png", bright, "--time", 999, expected=usage, without_workspace=True)
    assert not list(root.glob("*.png")) and not list(root.glob("*.mp4"))


@scenario(name="unify-saved-grades", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def saved_grades(cli, root):
    folder = root / "fixture"
    bright, clip, dark = media(folder)
    bare = cli.call("unify", "plan", bright, clip, dark, "--style", "before-after", without_workspace=True)
    save_grades(cli, folder)
    before = digest(cli.workspace)
    saved = cli.call("unify", "plan", "--scope", "selection", "--style", "before-after")
    assert digest(cli.workspace) == before
    assert saved["inputs"] == [str(bright), str(clip), str(dark)]
    assert (bare["items"][0]["width"], bare["items"][0]["height"]) == (640, 480)
    assert saved["items"][0]["width"] == saved["items"][0]["height"] == 480, saved["items"][0]
    assert not bare["items"][2]["hasEdits"] or bare["items"][2] != saved["items"][2]
    assert saved["items"][2]["hasEdits"]
    dark_segment = next(segment for segment in saved["plan"]["segments"] if segment["item"] == 2)
    assert dark_segment["grading"] == "edits" and dark_segment["comparison"], dark_segment
    explicit = cli.call("unify", "plan", bright, clip, dark, "--style", "before-after")
    assert explicit["plan"] == saved["plan"]
    warm, plain = root / "warm.png", root / "plain.png"
    keep = dumps({"styling": "keep-edits", "draft": True, "motion": "none", "framing": "fit"})
    cli.call("unify", "frame", warm, dark, "--options", keep)
    cli.call("unify", "frame", plain, dark, "--options", keep, without_workspace=True)
    graded, original = rgb(warm, 480, 270), rgb(plain, 480, 270)
    assert graded != original and graded[0] - graded[2] > original[0] - original[2], (graded, original)

    # Edit for Me via CLI: rejects stay out, deterministic, kept shots survive unchanged,
    # total length matches plan accounting within one frame, too little material isn't repeated, and `run` renders it.
    cli.call("media", "select", dark)
    cli.call("media", "mark", "reject")
    cli.call("media", "select", bright)
    cli.call("media", "mark", "pick")
    edit_opts = dumps({"targetSeconds": 6, "transition": "cut"})
    edit_first = cli.call("unify", "plan", bright, clip, dark, "--edit-for-me", "--options", edit_opts)
    edit_second = cli.call("unify", "plan", bright, clip, dark, "--edit-for-me", "--options", edit_opts)
    assert edit_first["plan"] == edit_second["plan"] and edit_first["inputs"] == edit_second["inputs"]
    assert edit_first["editForMe"] is True
    assert str(dark) not in edit_first["inputs"], edit_first["inputs"]
    assert str(bright) in edit_first["inputs"], edit_first["inputs"]
    assert abs(edit_first["plan"]["duration"] - 6.0) <= 1.0 / edit_first["plan"]["fps"] + 1e-6, edit_first["plan"]
    # Only what is known is given as a reason: the bright photo is a pick.
    bright_reason = next(entry["reason"] for entry in edit_first["reasons"] if entry["file"] == str(bright))
    assert "5 stars" in bright_reason, edit_first["reasons"]

    # With more material than fits, the weaker clip is dropped.
    tight = cli.call("unify", "plan", clip, bright, "--edit-for-me",
                     "--options", dumps({"targetSeconds": 2.5, "transition": "cut"}))
    assert tight["inputs"] == [str(bright)] and abs(tight["plan"]["duration"] - 2.5) < 0.05, tight["plan"]

    kept_opts = dumps({
        "targetSeconds": 6,
        "transition": "cut",
        "shots": {str(clip): {"kept": True, "sourceStart": 0.5, "duration": 1.5, "reason": "Kept clip"}},
    })
    kept_plan = cli.call("unify", "plan", bright, clip, dark, "--edit-for-me", "--options", kept_opts)
    assert len(kept_plan["keptShots"]) == 1 and kept_plan["keptShots"][0]["file"] == str(clip), kept_plan
    kept_seg = next(seg for seg in kept_plan["plan"]["segments"] if seg["source"] == str(clip))
    assert kept_seg.get("kept") is True
    assert abs(kept_seg["sourceStart"] - 0.5) < 1e-6 and abs(kept_seg["duration"] - 1.5) < 1e-6, kept_seg

    # Two kept shots, one of them a reject, stay in the reel's order at their exact lengths beside dissolves.
    two_kept = {
        str(dark): {"kept": True, "duration": 1.5},
        str(clip): {"kept": True, "sourceStart": 0.5, "duration": 1.2},
    }
    two_opts = dumps({"targetSeconds": 6, "transition": "dissolve", "shots": two_kept})
    two_plan = cli.call("unify", "plan", dark, bright, clip, "--edit-for-me", "--options", two_opts)
    assert [entry["file"] for entry in two_plan["keptShots"]] == [str(dark), str(clip)], two_plan["keptShots"]
    assert [entry["duration"] for entry in two_plan["keptShots"]] == [1.5, 1.2], two_plan["keptShots"]
    assert sorted(two_plan["inputs"]) == sorted([str(bright), str(clip), str(dark)]), two_plan["inputs"]

    # A kept shot taken out of the reel stays out, and its settings go with it.
    removed = cli.call("unify", "plan", bright, clip, "--edit-for-me", "--options", two_opts)
    assert str(dark) not in removed["inputs"] and str(dark) not in removed["options"]["shots"], removed["options"]
    assert [entry["file"] for entry in removed["keptShots"]] == [str(clip)], removed["keptShots"]

    scarce_plan = cli.call("unify", "plan", bright, clip, "--edit-for-me",
                           "--options", dumps({"targetSeconds": 60, "transition": "cut"}))
    assert len(scarce_plan["inputs"]) == 2 and len(set(scarce_plan["inputs"])) == 2, scarce_plan
    assert scarce_plan["plan"]["duration"] < 30 and scarce_plan.get("notice"), scarce_plan

    edit_movie = root / "edit-for-me.mp4"
    rendered = cli.call("unify", "run", edit_movie, bright, clip, dark, "--edit-for-me",
                        "--options", dumps({"draft": True, "targetSeconds": 6, "transition": "cut"}))
    assert str(dark) not in rendered["inputs"] and rendered["editForMe"] is True and rendered["reasons"], rendered
    check_movie(rendered, rendered["plan"])

    # A Moment saved on a clip that was cut afterwards plays where it now is, and no further than its end.
    cli.call("media", "select", clip)
    cli.call("media", "moments", "add", 2, "--start", 1.5, "--end", 2.5)
    sections = cli.call("timeline", "split", 1)["segments"]
    cli.call("timeline", "delete", sections[0]["id"])
    moment_plan = cli.call("unify", "plan", bright, clip, "--edit-for-me", "--options", edit_opts)
    moment_seg = next(seg for seg in moment_plan["plan"]["segments"] if seg["source"] == str(clip))
    assert abs(moment_seg["sourceStart"] - 0.5) < 0.05 and abs(moment_seg["duration"] - 1) < 0.05, moment_seg
    assert moment_seg["reason"].startswith("Saved Moment"), moment_seg

    # An unreadable non-kept file is dropped without leaving itemIssues in the finished plan.
    corrupt = root / "corrupt-non-kept.jpg"
    corrupt.write_bytes(b"not-a-valid-jpeg")
    resilient = cli.call("unify", "plan", bright, corrupt, "--edit-for-me",
                         "--options", dumps({"targetSeconds": 4, "transition": "cut"}))
    assert resilient["inputs"] == [str(bright)], resilient
    assert not resilient.get("itemIssues") and not resilient["plan"].get("itemIssues"), resilient

    # `unify plan --edit-for-me` lists each shot's alternatives (file, start?, duration, reason)
    # so an agent can swap a shot through `--options` shots.
    alt_plan = cli.call("unify", "plan", clip, bright, "--edit-for-me",
                        "--options", dumps({"targetSeconds": 2.5, "transition": "cut"}))
    assert alt_plan["inputs"] == [str(bright)] and alt_plan.get("alternatives"), alt_plan
    first_alts = alt_plan["alternatives"][0]["alternatives"]
    clip_alt = next(entry for entry in first_alts if entry["file"] == str(clip))
    assert clip_alt["duration"] > 0 and "start" in clip_alt, clip_alt
    swapped_opts = dumps({
        "targetSeconds": 2.5,
        "transition": "cut",
        "shots": {clip_alt["file"]: {"kept": True, "sourceStart": clip_alt["start"], "duration": clip_alt["duration"]}},
    })
    swapped_plan = cli.call("unify", "plan", clip_alt["file"], "--options", swapped_opts)
    swapped_seg = swapped_plan["plan"]["segments"][0]
    assert swapped_seg["source"] == str(clip) and abs(swapped_seg["duration"] - clip_alt["duration"]) < 1e-4, swapped_seg

    # A file given twice on the CLI becomes two shots, each keeping its own start/duration across plan and recipe.
    twice_opts = dumps({
        "transition": "cut",
        "shotIDs": [str(clip), "shot:2"],
        "shots": {
            str(clip): {"sourceStart": 0.0, "duration": 0.8},
            "shot:2": {"sourceStart": 1.0, "duration": 0.9},
        },
    })
    twice_plan = cli.call("unify", "plan", clip, clip, "--options", twice_opts, without_workspace=True)
    assert twice_plan["inputs"] == [str(clip), str(clip)], twice_plan
    segs = twice_plan["plan"]["segments"]
    assert len(segs) == 2
    assert abs(segs[0]["sourceStart"] - 0.0) < 1e-4 and abs(segs[0]["duration"] - 0.8) < 1e-4, segs
    assert abs(segs[1]["sourceStart"] - 1.0) < 1e-4 and abs(segs[1]["duration"] - 0.9) < 1e-4, segs
    recipe_dir = root / "twice-recipe"
    recipe_dir.mkdir()
    cli.call("unify", "recipe", recipe_dir, clip, clip, "--options", twice_opts, without_workspace=True)
    replayed = cli.call("unify", "plan", "--files-from", recipe_dir / "files.json",
                        "--options-file", recipe_dir / "options.json", without_workspace=True)
    assert replayed["inputs"] == [str(clip), str(clip)] and replayed["plan"] == twice_plan["plan"], replayed

    # `project media add` and `project media remove --from-reel` preserve `shotIDs` and per-shot settings on a Reel
    # that uses the same recording more than once.
    reel_proj = root / "RepeatedShots.luttyproj"
    cli.call("project", "init", reel_proj, "--kind", "reel", without_workspace=True)
    cli.call("--project", reel_proj, "project", "media", "add", clip, bright, without_workspace=True)
    unify_path = reel_proj / "unify.json"
    state = loads(unify_path.read_text())
    clip_path, bright_path = state["commit"]["files"]
    state["commit"]["files"] = [clip_path, bright_path, clip_path]
    state["commit"]["options"]["transition"] = "cut"
    state["commit"]["options"]["shotIDs"] = ["shot:2", bright_path, clip_path]
    state["commit"]["options"]["shots"] = {
        "shot:2": {"kept": True, "sourceStart": 1.0, "duration": 0.9},
        clip_path: {"sourceStart": 0.0, "duration": 0.8},
    }
    unify_path.write_text(dumps(state))
    cli.call("--project", reel_proj, "project", "media", "add", dark, without_workspace=True)
    after_add = loads(unify_path.read_text())["commit"]
    dark_path = after_add["files"][3]
    assert after_add["files"] == [clip_path, bright_path, clip_path, dark_path], after_add
    assert after_add["options"]["shotIDs"] == ["shot:2", bright_path, clip_path, dark_path], after_add
    assert after_add["options"]["shots"]["shot:2"]["sourceStart"] == 1.0, after_add
    assert after_add["options"]["shots"][clip_path]["sourceStart"] == 0.0, after_add
    cli.call("--project", reel_proj, "project", "media", "remove", bright, "--from-reel", without_workspace=True)
    after_remove = loads(unify_path.read_text())["commit"]
    assert after_remove["files"] == [clip_path, clip_path, dark_path], after_remove
    assert after_remove["options"]["shotIDs"] == ["shot:2", clip_path, dark_path], after_remove
    assert after_remove["options"]["shots"]["shot:2"]["sourceStart"] == 1.0, after_remove
    assert after_remove["options"]["shots"][clip_path]["sourceStart"] == 0.0, after_remove


@scenario(name="unify-frame", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def frame(cli, root):
    bright, clip, dark = media(root / "fixture")
    output = root / "night.png"
    options = dumps({"style": "night-vibe", "draft": True, "framing": "fill", "motion": "none"})
    result = cli.call("unify", "frame", output, bright, clip, "--options", options, "--time", 1.5,
                      without_workspace=True)
    assert (result["width"], result["height"]) == (960, 540) and result["time"] == 1.5, result
    assert result["segments"] == [0] and result["summary"]["style"] == "night-vibe"
    size = probe(output)
    assert (size["width"], size["height"]) == (960, 540)
    red, green, blue = rgb(output, 480, 270)
    assert max(red, green, blue) - min(red, green, blue) < 16, (red, green, blue)
    original = rgb(bright, 320, 240)
    assert max(original) - min(original) > 100
    cli.call("unify", "frame", output, bright, "--options", options, expected=("E_EXISTS", 1), without_workspace=True)
    default = root / "default.jpg"
    result = cli.call("unify", "frame", default, bright, dark, "--options", '{"draft":true}', without_workspace=True)
    assert 0 < result["time"] < result["summary"]["duration"] and default.is_file()


@scenario(name="unify-run-mixed-audio", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def run_with_audio(cli, root):
    folder = root / "fixture"
    bright, clip, dark = media(folder)
    save_grades(cli, folder)
    output = root / "renders" / "mixed.mp4"
    output.parent.mkdir()
    options = folder / "options-night-vibe.json"
    planned = cli.call("unify", "plan", "--files-from", folder / "order.txt", "--options-file", options)
    plan = planned["plan"]
    assert plan["hasAudio"] and [segment["kind"] for segment in plan["segments"]] == ["title", "photo", "clip", "photo"]
    assert planned["options"]["audio"]["soundtrack"] == str(folder / "click-120.wav")
    result = cli.call("unify", "run", output, "--files-from", folder / "order.txt", "--options-file", options)
    assert result["plan"] == plan, "run must render the plan that plan reports"
    check_movie(result, plan)
    assert result["fps"] == 24 and result["frameCount"] == plan["frameCount"]
    pcm = array("h")
    pcm.frombytes(subprocess.check_output(
        ["ffmpeg", "-v", "error", "-i", str(output), "-map", "0:a:0", "-ac", "1", "-ar", "8000", "-f", "s16le", "-"],
        timeout=30,
    ))
    assert max(abs(sample) for sample in pcm) > 1_000
    original = digest(output)
    cli.call("unify", "run", output, "--files-from", folder / "order.txt", "--options-file", options,
             expected=("E_EXISTS", 1))
    assert digest(output) == original
    dangling = root / "renders" / "dangling.mp4"
    dangling.symlink_to(root / "renders" / "nowhere.mp4")
    cli.call("unify", "run", dangling, bright, expected=("E_EXISTS", 1), without_workspace=True)
    assert dangling.is_symlink() and not (root / "renders" / "nowhere.mp4").exists()


@scenario(name="unify-beat-sync", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def beat_sync(cli, root):
    folder = root / "fixture"
    bright, clip, dark = media(folder)
    synced = cli.call("unify", "plan", bright, clip, dark, "--options-file", folder / "options-beat-sync.json",
                      without_workspace=True)
    plan = synced["plan"]
    assert plan["beatSynced"] and abs(plan["tempo"] - 120) <= 2, (plan["tempo"], plan["warnings"])
    assert abs(synced["soundtrack"]["tempo"] - 120) <= 2
    track = synced["soundtrack"]
    grid = [beat + loop * track["duration"] for loop in range(4) for beat in track["beats"]]
    assert all(abs(beat - round(beat * 2) / 2) <= 0.03 for beat in track["beats"][1:]), track["beats"]
    for segment in plan["segments"]:
        assert segment["beats"] >= 1, segment
    for segment in plan["segments"][:-1]:
        assert min(abs(segment["start"] + segment["duration"] - beat) for beat in grid) <= 1 / 48, (segment, grid[:8])
    fallback = cli.call("unify", "plan", bright, dark, "--options", '{"style":"beat-sync","draft":true}',
                        without_workspace=True)["plan"]
    assert not fallback["beatSynced"] and fallback.get("tempo") is None
    assert "Beat Sync needs a soundtrack. Using regular pacing." in fallback["warnings"]
    any_vibe = cli.call("unify", "plan", bright, dark, "--options", '{"style":"memories","beatSync":true}',
                        without_workspace=True)["plan"]
    assert "Beat Sync needs a soundtrack. Using regular pacing." in any_vibe["warnings"]
    output = root / "fallback.mp4"
    result = cli.call("unify", "run", output, bright, dark, "--options", '{"style":"beat-sync","draft":true}',
                      without_workspace=True)
    assert result["summary"]["warnings"] == fallback["warnings"] and not result["hasAudio"]
    check_movie(result, fallback)
    silence = folder / "silence.wav"
    with wave.open(str(silence), "wb") as stream:
        stream.setnchannels(1)
        stream.setsampwidth(2)
        stream.setframerate(44_100)
        stream.writeframes(bytes(4 * 44_100 * 2))
    beatless = cli.call("unify", "plan", bright, dark, "--style", "beat-sync",
                        "--options", dumps({"audio": {"soundtrack": str(silence)}}), without_workspace=True)["plan"]
    assert "No steady beat was found in the soundtrack. Using regular pacing." in beatless["warnings"]
    assert not beatless["beatSynced"] and beatless["hasAudio"]


@scenario(name="unify-cancel", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify",), legacy_suite="extension")
def cancel(cli, root):
    bright, clip, dark = media(root / "fixture")
    output = root / "cancelled.mp4"
    options = dumps({"style": "slideshow", "photoSeconds": 30, "canvas": "landscape-4k"})
    command = [cli.binary, "--json", "unify", "run", str(output), str(bright), str(dark), "--options", options]
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=cli.env())
    deadline = time.monotonic() + 60
    while not list(root.glob(".lutty-*/movie.mp4")) and process.poll() is None and time.monotonic() < deadline:
        time.sleep(0.05)
    assert process.poll() is None, "the render finished before it could be interrupted"
    process.send_signal(signal.SIGINT)
    stdout, _ = process.communicate(timeout=60)
    envelope = loads(stdout)
    assert process.returncode == 1 and envelope["error"]["code"] == "E_CANCELLED", (process.returncode, envelope)
    assert not output.exists() and not [entry for entry in os.listdir(root) if entry.startswith(".lutty-")], \
        list(root.iterdir())


def cancel_during_analysis(cli, root):
    bright, dark = root / "bright.png", root / "dark.png"
    tiny_png(bright, (255, 255, 255))
    tiny_png(dark, (0, 0, 0))
    for interrupt in (signal.SIGINT, signal.SIGTERM):
        output = root / f"cancel-{interrupt.name}.mp4"
        command = [cli.binary, "--json", "unify", "run", str(output), str(bright), str(dark)]
        env = cli.env({"LUTTY_TEST_UNIFY_ANALYSIS_PAUSE": "1"})
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        try:
            with selectors.DefaultSelector() as ready:
                ready.register(process.stderr, selectors.EVENT_READ)
                assert ready.select(timeout=10), "Unify did not reach its analysis checkpoint (requires a debug CLI)"
                assert process.stderr.readline().strip() == "Unify analysis paused"
            process.send_signal(interrupt)
            stdout, stderr = process.communicate(timeout=10)
            envelope = loads(stdout)
            assert not stderr and process.returncode == 1 and envelope["error"]["code"] == "E_CANCELLED", (
                process.returncode, envelope, stderr)
            assert not output.exists() and not list(root.glob(".lutty-*")), list(root.iterdir())
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)


@scenario(name="unify-named-preparation-inputs", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("unify",), legacy_suite="extension")
def named_preparation_inputs(cli, root):
    photo = root / "photo.png"
    tiny_png(photo, (255, 255, 255))
    manifest, options = root / "files.json", root / "options.json"
    data = [(manifest, dumps([photo.name, photo.name])), (options, dumps({"style": "noir"}))]
    for file, content in data:
        regular = file.with_suffix(".regular")
        regular.write_text(content)
        file.symlink_to(regular.name)
    named = cli.call("unify", "plan", "--files-from", manifest, "--options-file", options, without_workspace=True)
    for stream in (dumps([str(photo)]), str(photo) + "\n", str(photo) + "\0"):
        streamed = cli.call("unify", "plan", "--files-from", "-", "--options-file", options,
                            stdin=stream, without_workspace=True)
        # A file named twice is two shots.
        assert streamed["inputs"] == [str(photo)] and named["inputs"] == [str(photo)] * 2
        assert streamed["options"] == named["options"] and named["options"]["style"] == "noir"

    output = root / "fifo.mp4"
    command = [cli.binary, "--json", "unify", "run", str(output), "--files-from", str(manifest),
               "--options-file", str(options)]
    for file, _ in data:
        fifo = file.with_suffix(".fifo")
        os.mkfifo(fifo)
        regular = file.readlink()
        file.unlink()
        file.symlink_to(fifo.name)
        try:
            for idle_producer in (False, True):
                handle = os.open(fifo, os.O_RDWR | os.O_NONBLOCK) if idle_producer else None
                try:
                    result = subprocess.run(command, capture_output=True, text=True, timeout=5, env=cli.env())
                    envelope = loads(result.stdout)
                    assert result.returncode == 2 and envelope["error"]["code"] == "E_USAGE", envelope
                    assert "regular file" in envelope["error"]["message"] and str(file) in envelope["error"]["message"]
                    assert not output.exists() and not list(root.glob(".lutty-*")), list(root.iterdir())
                finally:
                    if handle is not None:
                        os.close(handle)
        finally:
            file.unlink()
            file.symlink_to(regular)


def cancel_during_tag_read(cli, root):
    clips = [root / f"tag-{i}.mp4" for i in range(3)]
    ffmpeg("-f", "lavfi", "-i", "color=c=black:s=64x36:r=12:d=1", "-c:v", "libx264", clips[0])
    for clip in clips[1:]:
        shutil.copyfile(clips[0], clip)
    plan = cli.call("unify", "plan", *clips, without_workspace=True)
    assert plan["inputs"] == list(map(str, clips))
    for interrupt in (signal.SIGINT, signal.SIGTERM):
        output = root / f"tag-cancel-{interrupt.name}.mp4"
        command = [cli.binary, "--json", "unify", "run", str(output), *map(str, clips)]
        env = cli.env({"LUTTY_TEST_UNIFY_TAG_READ_PAUSE": "1"})
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        try:
            with selectors.DefaultSelector() as ready:
                ready.register(process.stderr, selectors.EVENT_READ)
                assert ready.select(timeout=10), "Unify did not enter the first cold tag read (requires a debug CLI)"
                assert process.stderr.readline().strip() == f"Unify tag read paused for {clips[0].name}"
            process.send_signal(interrupt)
            stdout, stderr = process.communicate(timeout=5)
            envelope = loads(stdout)
            assert not stderr and process.returncode == 1 and envelope["error"]["code"] == "E_CANCELLED", (
                process.returncode, envelope, stderr)
            assert not output.exists() and not list(root.glob(".lutty-*")), list(root.iterdir())
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)


if os.environ.get("LUTTY_TEST_UNIFY_ANALYSIS_PAUSE") == "1":
    register_scenario(
        cancel_during_analysis,
        name="unify-cancel-during-analysis",
        tier="full",
        needs_samples=False,
        needs_ffmpeg=False,
        tags=("unify",),
        legacy_suite="extension",
    )

if os.environ.get("LUTTY_TEST_UNIFY_TAG_READ_PAUSE") == "1":
    register_scenario(
        cancel_during_tag_read,
        name="unify-cancel-during-tag-read",
        tier="full",
        needs_samples=False,
        needs_ffmpeg=True,
        tags=("unify",),
        legacy_suite="extension",
    )


# --- Unify Automation scenarios (consolidated from Scripts/cli_unify_automation.py) ---

def step(title, **change):
    return {"id": str(uuid4()), "title": title, **change}


def workflow(name, unify, grades=()):
    return {"version": 2, "id": str(uuid4()), "name": name, "steps": list(grades), "unify": unify}


NIGHT = [
    step("Choose Night Vibe", style="night-vibe"),
    step("Pace", options={"photoSeconds": 2, "maxClipSeconds": 2, "vibeStrength": 0.5},
         fields=["photoSeconds", "maxClipSeconds", "vibeStrength"]),
]
NIGHT_OPTIONS = {"style": "night-vibe", "photoSeconds": 2, "maxClipSeconds": 2, "vibeStrength": 0.5}
LIFT = {"id": str(uuid4()), "title": "Lift", "dependencyNames": {}, "picture": {"exposure": 1.0}}


@scenario(name="unify-automation-compatibility", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify", "automation"), legacy_suite="extension")
def workflow_compatibility(cli, root):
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


@scenario(name="unify-automation-plan-parity", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify", "automation"), legacy_suite="extension")
def workflow_plan_parity(cli, root):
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
    reordered = root / "media.lutty-workflow.json"
    reordered.write_text(dumps(workflow("Media", [step("Reorder Unify Media", sources=[str(clip), str(bright)])])))
    listed = cli.call("unify", "plan", "--workflow", reordered, without_workspace=True)
    assert listed["inputs"] == [str(clip), str(bright)]
    gone = root / "gone.lutty-workflow.json"
    gone.write_text(dumps(workflow("Gone", [step("Media", sources=[str(root / "missing.jpg")])])))
    message = cli.call("unify", "plan", bright, "--workflow", gone, without_workspace=True, expected=("E_AUTOMATION", 1))
    assert "missing" in message, message


@scenario(name="unify-automation-grades-and-render", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify", "automation"), legacy_suite="extension")
def workflow_grades_and_render(cli, root):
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


@scenario(name="unify-automation-ui-undo", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("unify", "automation"), legacy_suite="extension")
def ui_undo(cli, root):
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


@scenario(name="unify-automation-recipe-options-and-errors", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("unify", "automation"), legacy_suite="extension")
def recipe_options_and_errors(cli, root):
    folder = root / "recipe"
    folder.mkdir()
    bright = folder / "bright.png"
    tiny_png(bright, (255, 255, 255))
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
    # Exercise ~/ tilde expansion without writing anything under $HOME: store inside isolated temp root.
    home = Path.home().resolve()
    with tempfile.TemporaryDirectory(prefix="lutty-recipe-tilde-", dir=root) as temporary:
        music = (Path(temporary) / "music.wav").resolve()
        shutil.copyfile(folder / "music.wav", music)
        tilde_rel = os.path.relpath(str(music), str(home))
        options.write_text(dumps({"audio": {"soundtrack": "~/" + tilde_rel}}))
        planned = cli.call(*plan, without_workspace=True)["options"]
        assert cli.call(*opened)["state"]["unify"]["options"] == planned
        assert Path(planned["audio"]["soundtrack"]).resolve() == music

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
    (output / "options.json").symlink_to(output / "missing")
    cli.call("unify", "recipe", output, bright, without_workspace=True, expected=("E_EXISTS", 1))
    assert list(output.iterdir()) == [output / "options.json"]
    assert (output / "options.json").is_symlink()


def scenarios():
    base = [
        ("unify-styles", styles),
        ("unify-plan-order-and-partial-options", plan_order_and_options),
        ("unify-invalid-options", invalid_options),
        ("unify-saved-grades", saved_grades),
        ("unify-frame", frame),
        ("unify-run-mixed-audio", run_with_audio),
        ("unify-beat-sync", beat_sync),
        ("unify-cancel", cancel),
        ("unify-named-preparation-inputs", named_preparation_inputs),
    ]
    if os.environ.get("LUTTY_TEST_UNIFY_ANALYSIS_PAUSE") == "1":
        base.append(("unify-cancel-during-analysis", cancel_during_analysis))
    if os.environ.get("LUTTY_TEST_UNIFY_TAG_READ_PAUSE") == "1":
        base.append(("unify-cancel-during-tag-read", cancel_during_tag_read))
    return base


def automation_scenarios():
    return [
        ("unify-automation-compatibility", workflow_compatibility),
        ("unify-automation-plan-parity", workflow_plan_parity),
        ("unify-automation-grades-and-render", workflow_grades_and_render),
        ("unify-automation-ui-undo", ui_undo),
        ("unify-automation-recipe-options-and-errors", recipe_options_and_errors),
    ]


def build_parity_fixture(directory, binary):
    """Build the parity fixture, run the exact plan, frame and run commands, and record results."""
    directory = Path(directory).resolve()
    if directory.exists() and any(directory.iterdir()):
        raise SystemExit(f"{directory} must be empty or absent.")
    media(directory)
    workspace = directory / "workspace.json"
    cli = CLI(binary, workspace)
    save_grades(cli, directory)
    (directory / "results").mkdir()
    (directory / "out").mkdir()
    prefix = [str(binary), "--json", "--workspace", str(workspace)]
    inputs = ["--files-from", str(directory / "order.txt")]
    commands = []
    for name in OPTIONS:
        options = ["--options-file", str(directory / f"options-{name}.json")]
        commands += [
            (f"plan-{name}", ["unify", "plan", *inputs, *options]),
            (f"frame-{name}", ["unify", "frame", str(directory / f"out/{name}.png"), *inputs, *options, "--time", "2"]),
            (f"run-{name}", ["unify", "run", str(directory / f"out/{name}.mp4"), *inputs, *options]),
        ]
    script = [
        "#!/bin/sh",
        "# Exact Unify parity commands. Outputs must not exist before running.",
        "# Set LUTTY_CLI to run them with another lutty-cli build.",
        "set -e",
    ]
    summary = {}
    for name, arguments in commands:
        line = " ".join([f'"${{LUTTY_CLI:-{binary}}}"', *(shlex.quote(part) for part in [*prefix[1:], *arguments])])
        script.append(f"{line} > {shlex.quote(str(directory / 'results' / (name + '.json')))}")
        result = cli.call(*arguments)
        (directory / "results" / f"{name}.json").write_text(dumps(result, indent=2, sort_keys=True) + "\n")
        if name.startswith("run-"):
            check_movie(result, result["plan"])
        summary[name] = result.get("summary")
        print(f"ok {name}", flush=True)
    (directory / "commands.sh").write_text("\n".join(script) + "\n")
    (directory / "commands.sh").chmod(0o755)
    (directory / "results" / "summary.json").write_text(dumps(summary, indent=2, sort_keys=True) + "\n")
    print(directory / "commands.sh")
