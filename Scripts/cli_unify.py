#!/usr/bin/env python3
"""Unify CLI scenarios and the reusable mixed-media parity fixture.

Scenarios run in the full suite (`python3 Scripts/test_cli.py --suite full --match unify`).
Build the parity fixture and record its exact commands and results with:

    python3 Scripts/cli_unify.py fixture DIRECTORY [--cli PATH]
"""

import argparse
from array import array
from json import dumps, loads
import math
import os
from pathlib import Path
import shutil
import shlex
import selectors
import signal
import subprocess
import sys
import time
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_cli import CLI, ROOT, digest, probe  # noqa: E402

STYLES = ["slideshow", "screensaver", "day-vibe", "night-vibe", "party-vibe", "cinematic", "memories", "noir",
          "highlights", "before-after", "beat-sync"]

# The parity fixture: three ordered items (bright photo with a saved crop, clip with audio, dark photo with a
# saved look), a 120 BPM click soundtrack, and partial options files for Night Vibe, Before / After and Beat Sync.
ORDER = ["bright.png", "clip.mp4", "dark.jpg"]
OPTIONS = {
    "night-vibe": {"style": "night-vibe", "draft": True, "fps": 24, "photoSeconds": 2.5, "maxClipSeconds": 2.5,
                   "title": {"title": "Unify parity", "seconds": 1.5},
                   "audio": {"soundtrack": "click-120.wav", "clipAudio": "keep"}},
    "before-after": {"style": "before-after", "draft": True, "fps": 24, "photoSeconds": 2, "maxClipSeconds": 2},
    "beat-sync": {"style": "beat-sync", "draft": True, "fps": 24, "audio": {"soundtrack": "click-120.wav"}},
}


def ffmpeg(*arguments):
    subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, arguments)], check=True, timeout=60)


def click_track(path, bpm=120, seconds=8.0, rate=44_100):
    """A mono click track: a short decaying 1 kHz burst on every beat from t = 0."""
    samples = array("h", [0]) * int(seconds * rate)
    period = 60 / bpm
    burst = int(0.03 * rate)
    beat = 0
    while beat * period < seconds:
        start = int(beat * period * rate)
        for offset in range(min(burst, len(samples) - start)):
            envelope = math.exp(-offset / (0.006 * rate))
            samples[start + offset] = int(26_000 * envelope * math.sin(math.tau * 1_000 * offset / rate))
        beat += 1
    with wave.open(str(path), "wb") as stream:
        stream.setnchannels(1)
        stream.setsampwidth(2)
        stream.setframerate(rate)
        stream.writeframes(samples.tobytes())


def media(folder):
    """Generate the fixture media. Bright and dark stills, and a 3 s clip with a 440 Hz stereo tone."""
    folder.mkdir(parents=True, exist_ok=True)
    ffmpeg("-f", "lavfi", "-i", "color=c=0xF4C430:s=640x480", "-frames:v", "1", folder / "bright.png")
    ffmpeg("-f", "lavfi", "-i", "color=c=0x102040:s=480x640", "-frames:v", "1", "-q:v", "2", folder / "dark.jpg")
    ffmpeg("-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=3", "-f", "lavfi", "-i", "sine=f=440:d=3:r=48000",
           "-ac", "2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", folder / "clip.mp4")
    click_track(folder / "click-120.wav")
    (folder / "order.txt").write_text("".join(name + "\n" for name in ORDER))
    for name, options in OPTIONS.items():
        (folder / f"options-{name}.json").write_text(dumps(options, indent=2) + "\n")
    return [folder / name for name in ORDER]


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
    result = loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json",
                                            str(path)], timeout=20))
    video = next(stream for stream in result["streams"] if stream["codec_type"] == "video")
    audio = [stream for stream in result["streams"] if stream["codec_type"] == "audio"]
    return video, audio, float(result["format"]["duration"])


def decode_frames(path):
    """Decode every video frame; ffmpeg fails on a corrupt movie."""
    output = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v:0", "-f", "null", "-"],
                            capture_output=True, text=True, timeout=120)
    assert output.returncode == 0 and not output.stderr.strip(), output.stderr


def check_movie(result, plan):
    """The movie decodes, and its size, duration and audio agree with the plan and the command result."""
    movie = Path(result["output"])
    video, audio, duration = ffprobe_movie(movie)
    assert (video["width"], video["height"]) == (plan["width"], plan["height"]), (video, plan["width"])
    assert (result["width"], result["height"]) == (plan["width"], plan["height"]), result
    frame = 1 / plan["fps"]
    assert abs(float(video["duration"]) - plan["duration"]) <= frame + 1e-3, (video["duration"], plan["duration"])
    assert abs(duration - plan["duration"]) <= 0.1, (duration, plan["duration"])
    assert abs(result["duration"] - plan["duration"]) <= 0.1, result
    assert bool(audio) == plan["hasAudio"] == result["hasAudio"], (audio, plan["hasAudio"])
    if audio:
        assert audio[0]["codec_name"] == "aac" and int(audio[0]["sample_rate"]) == 48_000, audio
    assert result["fileSize"] == movie.stat().st_size > 0
    decode_frames(movie)
    assert not [entry for entry in os.listdir(movie.parent) if entry.startswith(".lutty-")]


def rgb(path, x, y):
    data = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(path), "-vf", f"crop=1:1:{x}:{y}",
                                    "-frames:v", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], timeout=20)
    return tuple(data[:3])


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
    # A manifest keeps its own order, resolves relative to itself and drops repeats.
    manifest = root / "fixture/reordered.json"
    manifest.write_text(dumps(["clip.mp4", "dark.jpg", "clip.mp4", "bright.png"]))
    listed = cli.call("unify", "plan", "--files-from", manifest, without_workspace=True)
    assert listed["inputs"] == [str(clip), str(dark), str(bright)]
    piped = cli.call("unify", "plan", "--files-from", "-", without_workspace=True, stdin=f"{dark}\0{bright}\0")
    assert piped["inputs"] == [str(dark), str(bright)]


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
    # Before / After keeps an edited item's own grade as "after".
    dark_segment = next(segment for segment in saved["plan"]["segments"] if segment["item"] == 2)
    assert dark_segment["grading"] == "edits" and dark_segment["comparison"], dark_segment
    # Explicit paths read the same saved decisions as --scope.
    explicit = cli.call("unify", "plan", bright, clip, dark, "--style", "before-after")
    assert explicit["plan"] == saved["plan"]
    # A saved look shows in a keep-edits frame: Warm on a dark blue still lifts red over the vibe-free original.
    warm, plain = root / "warm.png", root / "plain.png"
    keep = dumps({"styling": "keep-edits", "draft": True, "motion": "none", "framing": "fit"})
    cli.call("unify", "frame", warm, dark, "--options", keep)
    cli.call("unify", "frame", plain, dark, "--options", keep, without_workspace=True)
    graded, original = rgb(warm, 480, 270), rgb(plain, 480, 270)
    assert graded != original and graded[0] - graded[2] > original[0] - original[2], (graded, original)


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
    assert max(red, green, blue) - min(red, green, blue) < 16, (red, green, blue)  # bright colour turns monochrome
    original = rgb(bright, 320, 240)
    assert max(original) - min(original) > 100
    cli.call("unify", "frame", output, bright, "--options", options, expected=("E_EXISTS", 1), without_workspace=True)
    default = root / "default.jpg"
    result = cli.call("unify", "frame", default, bright, dark, "--options", '{"draft":true}', without_workspace=True)
    assert 0 < result["time"] < result["summary"]["duration"] and default.is_file()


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
    # The soundtrack and clip mix is audible.
    pcm = array("h")
    pcm.frombytes(subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(output), "-map", "0:a:0", "-ac", "1",
                                           "-ar", "8000", "-f", "s16le", "-"], timeout=30))
    assert max(abs(sample) for sample in pcm) > 1_000
    original = digest(output)
    cli.call("unify", "run", output, "--files-from", folder / "order.txt", "--options-file", options,
             expected=("E_EXISTS", 1))
    assert digest(output) == original
    dangling = root / "renders" / "dangling.mp4"
    dangling.symlink_to(root / "renders" / "nowhere.mp4")
    cli.call("unify", "run", dangling, bright, expected=("E_EXISTS", 1), without_workspace=True)
    assert dangling.is_symlink() and not (root / "renders" / "nowhere.mp4").exists()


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
    for segment in plan["segments"][:-1]:  # every cut lands on a detected beat, within half a frame
        assert min(abs(segment["start"] + segment["duration"] - beat) for beat in grid) <= 1 / 48, (segment, grid[:8])
    # Without a soundtrack, Beat Sync falls back to regular pacing with a warning instead of failing.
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


def cancel(cli, root):
    bright, clip, dark = media(root / "fixture")
    output = root / "cancelled.mp4"
    options = dumps({"style": "slideshow", "photoSeconds": 30, "canvas": "landscape-4k"})
    command = [cli.binary, "--json", "unify", "run", str(output), str(bright), str(dark), "--options", options]
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    deadline = time.monotonic() + 60
    # Interrupt once the encoder has created its movie inside the private staging folder.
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
    # A debug-only pause in the real preparation progress callback leaves the second source pending.
    bright, dark = root / "bright.png", root / "dark.png"
    for color, photo in [("white", bright), ("black", dark)]:
        ffmpeg("-f", "lavfi", "-i", f"color=c={color}:s=64x36", "-frames:v", "1", photo)
    for interrupt in (signal.SIGINT, signal.SIGTERM):
        output = root / f"cancel-{interrupt.name}.mp4"
        command = [cli.binary, "--json", "unify", "run", str(output), str(bright), str(dark)]
        env = dict(os.environ, LUTTY_TEST_UNIFY_ANALYSIS_PAUSE="1")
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


def named_preparation_inputs(cli, root):
    photo = root / "photo.png"
    ffmpeg("-f", "lavfi", "-i", "color=c=white:s=64x36", "-frames:v", "1", photo)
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
        assert streamed["inputs"] == named["inputs"] == [str(photo)]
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
                # Keep the FIFO open without writing. A blocking implementation gets stuck on
                # open without a producer, or on read with this idle producer.
                handle = os.open(fifo, os.O_RDWR | os.O_NONBLOCK) if idle_producer else None
                try:
                    result = subprocess.run(command, capture_output=True, text=True, timeout=5)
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
        env = dict(os.environ, LUTTY_TEST_UNIFY_TAG_READ_PAUSE="1")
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


def scenarios():
    return [
        ("unify-styles", styles), ("unify-plan-order-and-partial-options", plan_order_and_options),
        ("unify-invalid-options", invalid_options), ("unify-saved-grades", saved_grades),
        ("unify-frame", frame), ("unify-run-mixed-audio", run_with_audio), ("unify-beat-sync", beat_sync),
        ("unify-cancel", cancel), ("unify-named-preparation-inputs", named_preparation_inputs),
    ] + ([("unify-cancel-during-analysis", cancel_during_analysis)]
         if os.environ.get("LUTTY_TEST_UNIFY_ANALYSIS_PAUSE") == "1" else []) + (
        [("unify-cancel-during-tag-read", cancel_during_tag_read)]
        if os.environ.get("LUTTY_TEST_UNIFY_TAG_READ_PAUSE") == "1" else []
    )


def fixture(directory, binary):
    """Build the parity fixture, run the exact plan, frame and run commands, and record results."""
    directory = directory.resolve()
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
    script = ["#!/bin/sh", "# Exact Unify parity commands. Outputs must not exist before running.",
              "# Set LUTTY_CLI to run them with another lutty-cli build.", "set -e"]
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


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("action", choices=["fixture"])
    parser.add_argument("directory", type=Path)
    parser.add_argument("--cli", type=Path)
    options = parser.parse_args()
    binary = options.cli
    if binary is None:
        binary = Path(subprocess.check_output(
            [ROOT / "Scripts/build.sh", "cli", "--print-bin-path"], cwd=ROOT, text=True
        ).rstrip("\n"))
    fixture(options.directory, binary.resolve())


if __name__ == "__main__":
    main()
