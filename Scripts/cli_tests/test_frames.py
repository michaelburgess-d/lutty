"""Agent walkthroughs for standalone, read-only and edited Find Frames requests."""

import json
import subprocess

from .fixtures import decode_rgba_pixels, make_video
from .harness import scenario


@scenario(name="frames_help", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract",))
def frames_help(cli, root):
    guide = cli.call("help", "frames", without_workspace=True)
    assert "frames extract" in guide["guide"] and "--dry-run" in guide["guide"]
    assert "diverse" in guide["features"]["modes"]
    extract = next(item for item in guide["commands"] if item["usage"].startswith("frames extract"))
    assert "dry-run" in extract["flags"] and "sigma" in extract["values"]
    assert "step-frames" in extract["values"] and guide["features"]["sequence"]["maxCount"] == 200
    treat = next(item for item in guide["commands"] if item["usage"].startswith("frames treat"))
    look_flags = {"still-colour", "style", "lut", "strength", "book-style", "book-lut", "book-strength"}
    assert look_flags == set(treat["values"]) and look_flags <= set(extract["values"])
    assert guide["features"]["treatment"]["styles"] == ["original", "restored", "print", "rich", "editorial"]
    assert "frames treat" in guide["guide"] and "--book-style" in guide["guide"]
    for flags in (["--style", "unknown"], ["--strength", 0.3], ["--book-strength", 0.75],
                  ["--style", "rich", "--strength", 1.1], ["--book-style", "print", "--book-strength", "nan"],
                  ["--still-colour", "log"], ["--style", "rich", "--lut", "a.cube"],
                  ["--book-style", "rich", "--book-lut", "b.cube"], ["--lut", "a.jpg"]):
        cli.call("frames", "treat", "a.jpg", "b.png", *flags, without_workspace=True, expected=("E_USAGE", 2))
    cli.call("frames", "treat", "a.jpg", "b.png", expected=("E_USAGE", 2))
    assert "credit-subtitle" in extract["flags"]
    assert {"credit-title", "credit-srt", "credit-track", "credit-scale",
            "credit-font", "subtitle-font"} <= set(extract["values"])
    assert "Charter" in guide["guide"] and "top right" in guide["guide"]
    for flags in (["--credit-title", " "], ["--credit-subtitle"], ["--credit-scale", 1],
                  ["--credit-font", "Charter"], ["--credit-title", "Film", "--subtitle-font", "Menlo"],
                  ["--credit-title", "Film", "--credit-font", "Not a real Lutty font"],
                  ["--credit-srt", "a.srt", "--subtitle-font", " "],
                  ["--credit-title", "Film", "--credit-scale", 2], ["--credit-srt", "a.srt", "--credit-track", 1]):
        cli.call("frames", "extract", "missing.mp4", "--at", 0, "--dry-run", *flags,
                 without_workspace=True, expected=("E_USAGE", 2))
    for flags in ([], ["--count", 201], ["--count", 2, "--distribution", "uniform"],
                  ["--count", 2, "--around", 1], ["--count", 2, "--pick", "best"],
                  ["--count", 2, "--render", "edited"]):
        cli.call("frames", "extract", "missing.mp4", "--at", 0, "--dry-run", "--step-frames", 1, *flags,
                 without_workspace=True, expected=("E_USAGE", 2))
    srt = root / "A title.en.srt"
    srt.write_text("2\n00:00:00,000 --> 00:00:00,200\n<i>Hello</i>\nWorld\n\n"
                   "2\n00:00:00,250 --> 00:00:00,450\nHello again\n")
    (root / "broken.srt").write_bytes(b"\xff")
    folder = cli.call("frames", "find", "--srt", root, "--text", "again", without_workspace=True)
    assert folder["count"] == 1 and folder["warnings"]
    result = cli.call("frames", "find", "--srt", srt, "--text", "hello world", "--context", 1,
                      "--subtitle-offset", "-0.1", without_workspace=True)
    assert result["count"] == 1 and result["matches"][0]["adjustedStart"] == -0.1, result
    assert result["matches"][0]["after"][0]["text"] == "Hello again"
    cli.call("frames", "find", "--srt", srt, "--cue", 2, without_workspace=True, expected=("E_USAGE", 2))
    assert cli.call("frames", "find", "--srt", srt, "--text", "absent", without_workspace=True)["count"] == 0
    cli.call("frames", "extract", "missing.mp4", root / "out", "--srt", srt, "--text", "hello",
             without_workspace=True, expected=("E_USAGE", 2))
    cli.call("frames", "extract", "missing.mp4", root / "out", "--at", 1, "--count", 2,
             without_workspace=True, expected=("E_USAGE", 2))


@scenario(name="frames_delivery", tier="full", needs_samples=False, needs_ffmpeg=True,
          needs_ffprobe=True, serial=True, tags=("frames",))
def frames_delivery(cli, root):
    video = root / "clip.mp4"
    make_video(video, "0xAA0011", duration=1)
    sheet = root / "review.jpg"
    plan = root / "plan.json"
    out = root / "stills"
    args = ["frames", "extract", video, "--at", "00:00.500", "--around", "0.4",
            "--distribution", "normal", "--count", 5, "--random", "--seed", 42]
    dry = cli.call(*args, out, "--dry-run", without_workspace=True)
    assert not out.exists() and dry["count"] == 5
    preview = cli.call(*args, "--sheet-only", sheet, "--save-plan", plan, without_workspace=True)
    assert preview["picks"] == dry["picks"] and sheet.stat().st_size > 0
    saved = json.loads(plan.read_text())
    saved["picks"] = saved["picks"][1:3]
    plan.write_text(json.dumps(saved))
    result = cli.call("frames", "extract", video, out, "--plan", plan, without_workspace=True)
    assert result["count"] == 2 and len(list(out.glob("*.png"))) == 2
    first = {path.name: path.read_bytes() for path in out.iterdir()}
    again = cli.call("frames", "extract", video, out, "--plan", plan, "--contact-sheet", without_workspace=True)
    assert again["setNumber"] == 2 and again["manifest"].endswith("frames-2.json"), again
    assert again["sheet"].endswith("contact-sheet-2.jpg") and (out / "contact-sheet-2.jpg").stat().st_size > 0
    assert all(pick["filename"].endswith("-2.png") for pick in again["picks"]), again
    assert len(list(out.glob("*.png"))) == 4 and (out / "frames-2.json").exists()
    assert all((out / name).read_bytes() == data for name, data in first.items())
    cli.call("frames", "extract", video, out, "--plan", plan, "--sheet", sheet,
             without_workspace=True, expected=("E_EXISTS", 1))
    cli.call("workspace", "init")
    cli.call("media", "add", video)
    cli.call("media", "moments", "add", "0.25")
    result = cli.call("frames", "extract", "--moments", "kept", "--render", "edited", "--dry-run")
    assert result["count"] == 1 and abs(result["picks"][0]["time"] - 0.25) < 0.001, result
    srt = root / "embedded.srt"
    srt.write_text("1\n00:00:00,125 --> 00:00:00,625\nExample\n")
    mkv = root / "clip.mkv"
    subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-i", srt, "-c", "copy", mkv], check=True, timeout=15)
    tracks = cli.call("frames", "tracks", mkv, without_workspace=True)["tracks"]
    match = cli.call("frames", "find", mkv, "--track", tracks[0]["id"], without_workspace=True)
    assert match["matches"][0]["text"] == "Example", match
    embedded = cli.call("frames", "extract", mkv, "--track", tracks[0]["id"], "--cue-id", 1,
                        "--credit-subtitle", "--dry-run", without_workspace=True)
    assert embedded["options"]["credit"]["track"] == tracks[0]["id"] and "Example" not in json.dumps(embedded)

    # Irregular presentation times at 0, 1/24, 5/24 and 8/24 seconds.
    vfr = root / "vfr.mov"
    subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-vf",
                    r"select=eq(n\,0)+eq(n\,1)+eq(n\,5)+eq(n\,8)", "-fps_mode", "vfr",
                    "-c:v", "libx264", "-threads", "1", vfr], check=True, timeout=15)
    result = cli.call("frames", "extract", vfr, root / "vfr", "--at", "0.16,0.31", without_workspace=True)
    pts = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v",
                     "-show_entries", "frame=pts_time", "-of", "json", vfr], timeout=15))["frames"]
    times = [float(frame["pts_time"]) for frame in pts]
    assert len(times) == 4 and result["count"] == 2
    for wanted, pick in zip((0.16, 0.31), result["picks"]):
        assert abs(pick["time"] - min(times, key=lambda t: abs(t - wanted))) < 1e-6, result
    # Starting at a shifted subtitle anchor uses frame 1. No nominal-fps arithmetic.
    seq = cli.call("frames", "extract", vfr, root / "sequence", "--srt", srt, "--cue-id", 1,
                   "--anchor", "start", "--offset", "-0.08", "--count", 3, "--step-frames", 1,
                   without_workspace=True)
    assert seq["count"] == 3 and not seq["warnings"], seq
    assert all(abs(p["time"] - t) < 1e-6 for p, t in zip(seq["picks"], times[1:])), seq
    stride = cli.call("frames", "extract", vfr, "--at", 0, "--count", 3, "--step-frames", 2,
                      "--dry-run", without_workspace=True)
    assert stride["count"] == 2 and stride["warnings"], stride
    assert all(abs(p["time"] - t) < 1e-6 for p, t in zip(stride["picks"], times[::2])), stride


@scenario(name="frames_credits", tier="full", needs_samples=False, needs_ffmpeg=True,
          needs_ffprobe=True, serial=True, tags=("frames",))
def frames_credits(cli, root):
    video = root / "film.mp4"
    make_video(video, "black", duration=0.6, size="312x176")
    srt = root / "subtitles.srt"
    srt.write_text("1\n00:00:00,000 --> 00:00:00,250\nPrivate dialogue\n")
    base = ["frames", "extract", video]
    plan, sheet = root / "credits.json", root / "sheet.png"
    out = root / "credited"
    result = cli.call(*base, out, "--at", "0.12,0.375", "--credit-title", "Film (2026)", "--credit-srt", srt,
                      "--credit-font", "Helvetica Neue", "--subtitle-font", "Menlo",
                      "--subtitle-offset", 0.125, "--credit-scale", 1, "--save-plan", plan, "--sheet", sheet,
                      without_workspace=True)
    assert [pick["time"] for pick in result["picks"]] == [0.125, 0.375]
    assert "Private dialogue" not in json.dumps(result) + plan.read_text() + (out / "frames.json").read_text()
    credit = result["options"]["credit"]
    assert credit["title"] == "Film (2026)"
    assert credit["creditFont"] == "Helvetica Neue" and credit["subtitleFont"] == "Menlo"
    assert json.loads(plan.read_text())["options"]["credit"] == credit
    first, second = [out / pick["filename"] for pick in result["picks"]]
    active = decode_rgba_pixels(first, 312, 176)
    silent = decode_rgba_pixels(second, 312, 176)
    row = 312 * 4
    # The label hugs its text and is flush against the top and right edges.
    start = next(x for x in range(312) if active[x * 4] > 40)
    assert 200 < start < 255 and 50 < active[row - 4] < 130
    assert max(active[11 * row:12 * row:4]) < 15
    assert all(abs(a - b) <= 2 for a, b in zip(active[:11 * row], silent[:11 * row]))  # same elapsed second
    # Centred translucent dialogue without a bottom strip, disappearing at cue end.
    ink = [x for x in range(312) if max(active[-24 * row + 4 * x::row]) > 80]
    assert ink and abs(ink[0] + ink[-1] - 311) < 6
    assert max(active[-24 * row::4]) < 235
    assert max(active[-24 * row::row]) < 15 and max(active[-4 * row::4]) < 15
    assert max(silent[-24 * row::4]) < 15
    tiles = decode_rgba_pixels(sheet, 336, 432)
    assert tiles[(12 * 336 + 324) * 4] > 50  # label in the first thumbnail
    assert tiles[(12 * 336 + 150) * 4] < 15
    assert tiles[(170 * 336 + 12) * 4] < 15
    replay = root / "replay"
    cli.call(*base, replay, "--plan", plan, without_workspace=True)
    assert decode_rgba_pixels(replay / first.name, 312, 176) == active
    cli.call(*base, "--plan", plan, "--credit-font", "Menlo", "--dry-run",
             without_workspace=True, expected=("E_USAGE", 2))
    selected = cli.call(*base, "--srt", srt, "--cue-id", 1, "--credit-subtitle", "--dry-run",
                        without_workspace=True)
    assert "Private dialogue" not in json.dumps(selected)
    assert selected["options"]["credit"]["sidecar"] == result["options"]["credit"]["sidecar"]
    srt.write_text("1\n00:00:00,000 --> 00:00:00,250\nChanged\n")
    cli.call(*base, "--plan", plan, "--dry-run", without_workspace=True, expected=("E_MEDIA", 1))


@scenario(name="frames_treatments", tier="full", needs_samples=False, needs_ffmpeg=True,
          serial=True, tags=("frames",))
def frames_treatments(cli, root):
    video = root / "treatment.mp4"
    make_video(video, "0x808080", duration=0.6)
    base = ["frames", "extract", video]
    clean = root / "clean"
    source = cli.call(*base, clean, "--at", 0.25, without_workspace=True)
    assert source["options"]["stillColour"] == "auto"
    still = clean / source["picks"][0]["filename"]
    original = still.read_bytes()
    # A managed still re-entering the pipeline should match a direct SDR export.
    raw = decode_rgba_pixels(still, 64, 36)
    assert abs(raw[0] - 128) <= 3
    old = root / "managed"
    legacy = cli.call(*base, old, "--at", 0.25, "--still-colour", "srgb", without_workspace=True)
    managed = old / legacy["picks"][0]["filename"]
    assert decode_rgba_pixels(managed, 64, 36)[0] > raw[0] + 5
    corrected = root / "corrected.png"
    cli.call("frames", "treat", managed, corrected, "--still-colour", "video", without_workspace=True)
    assert max(abs(a - b) for a, b in zip(raw, decode_rgba_pixels(corrected, 64, 36))) <= 3
    proof = root / "proof.png"
    result = cli.call("frames", "treat", still, proof, "--style", "restored", "--strength", 0.65,
                      "--book-style", "editorial", "--book-strength", 0.3, without_workspace=True)
    assert result["stillColour"] == "srgb"
    assert result["filmLook"]["style"] == "restored" and result["filmLook"]["strength"] == 0.65
    assert result["bookLook"]["style"] == "editorial" and result["bookLook"]["strength"] == 0.3
    assert proof.is_file() and still.read_bytes() == original
    cli.call("frames", "treat", still, proof, without_workspace=True, expected=("E_EXISTS", 1))

    # Constant-colour LUTs give an unambiguous test of film → book order.
    first, last = root / "Red film.cube", root / "Blue book.cube"
    first.write_text("LUT_3D_SIZE 2\n" + "1 0 0\n" * 8)
    last.write_text("LUT_3D_SIZE 2\n" + "0 0 1\n" * 8)
    flags = ["--lut", first, "--book-lut", last]
    layered = root / "layered.png"
    cli.call("frames", "treat", still, layered, *flags, without_workspace=True)
    pixels = decode_rgba_pixels(layered, 64, 36)
    assert pixels[0] < 10 and pixels[1] < 10 and pixels[2] > 245
    out, plan = root / "grade", root / "selection.json"
    saved = cli.call(*base, out, "--at", 0.25, *flags, "--book-strength", 0, "--save-plan", plan,
                     without_workspace=True)
    assert saved["picks"] == source["picks"]
    filename = saved["picks"][0]["filename"]
    red = decode_rgba_pixels(out / filename, 64, 36)
    assert red[0] > 245 and red[1] < 10 and red[2] < 10
    replay = root / "replay"
    cli.call(*base, replay, "--plan", plan, without_workspace=True)
    assert decode_rgba_pixels(replay / filename, 64, 36) == red
    cli.call(*base, "--plan", plan, "--dry-run", "--style", "original",
             without_workspace=True, expected=("E_USAGE", 2))
    first.write_text("LUT_3D_SIZE 2\n" + "0 1 0\n" * 8 + "# changed\n")
    cli.call(*base, "--plan", plan, "--dry-run", without_workspace=True, expected=("E_MEDIA", 1))
