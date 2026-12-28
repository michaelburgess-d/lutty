"""Turning one video into a numbered sequence of short clips, from silence detection to export."""

from array import array
import csv
import json
import math
from pathlib import Path
import subprocess
import time
import wave

from .harness import cli_path, ffprobe_movie, scenario
from .test_project import _pcall


def _write_tone_and_silence_video(path: Path, scratch: Path) -> None:
    """Generate a 64x36 7 s video with two audible stretches separated by 2 s of silence."""
    sample_rate = 48_000
    duration = 7.0
    total_frames = int(sample_rate * duration)
    samples = array("h", [0] * total_frames)
    amplitude = int(0.3 * 32_767)
    for idx in range(int(sample_rate * 0.0), int(sample_rate * 2.5)):
        samples[idx] = int(amplitude * math.sin(2.0 * math.pi * 440.0 * idx / sample_rate))
    for idx in range(int(sample_rate * 4.5), total_frames):
        samples[idx] = int(amplitude * math.sin(2.0 * math.pi * 660.0 * idx / sample_rate))

    wav_path = scratch / "lesson-audio.wav"
    with wave.open(str(wav_path), "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(sample_rate)
        wav.writeframes(samples.tobytes())

    subprocess.run(
        [
            "ffmpeg", "-v", "error", "-y",
            "-f", "lavfi", "-i", "color=c=0x406080:s=64x36:r=24:d=7.0",
            "-i", str(wav_path),
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-shortest", "-threads", "1", str(path),
        ],
        check=True,
        timeout=30,
    )


def _video_dimensions(movie_path: Path) -> tuple[int, int]:
    probed = ffprobe_movie(movie_path)
    video_streams = [s for s in probed["streams"] if s.get("codec_type") == "video"]
    assert video_streams, probed
    return int(video_streams[0]["width"]), int(video_streams[0]["height"])


def _frame(movie_path: Path, seconds: float) -> tuple[bytes, int, int]:
    """One decoded frame as RGB bytes, with its width and height."""
    width, height = _video_dimensions(movie_path)
    pixels = subprocess.run(
        [
            "ffmpeg", "-v", "error", "-ss", f"{seconds:.3f}", "-i", str(movie_path),
            "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-",
        ],
        check=True,
        capture_output=True,
        timeout=30,
    ).stdout
    assert len(pixels) == width * height * 3, (len(pixels), width, height, movie_path)
    return pixels, width, height


def _changed_pixels(first: Path, second: Path, seconds: float) -> tuple[list[tuple[int, int]], int, int]:
    """Places where two films clearly differ at one time, as (x, y) from the top left."""
    a, width, height = _frame(first, seconds)
    b, other_width, other_height = _frame(second, seconds)
    assert (width, height) == (other_width, other_height), (first, second)
    changed = [
        (i % width, i // width)
        for i in range(width * height)
        if max(abs(a[i * 3 + c] - b[i * 3 + c]) for c in range(3)) > 40
    ]
    return changed, width, height


def _check_titles_and_cards(cli, root):
    """Titles suggested from what is said, the title card, and the contents file."""
    folder = root / "titles"
    folder.mkdir()
    film = folder / "Light.mp4"
    project = folder / "Light.luttyproj"
    subprocess.run(
        [
            "ffmpeg", "-v", "error", "-y",
            "-f", "lavfi", "-i", "color=c=0x305070:s=320x180:r=24:d=6.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=6.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "96k",
            "-shortest", "-threads", "1", str(film),
        ],
        check=True,
        timeout=30,
    )
    subtitles = folder / "Light.srt"
    subtitles.write_text(
        "1\n00:00:00,200 --> 00:00:02,200\n<i>Um, so today we look at how light falls</i>\non a face from one side.\n\n"
        "2\n00:00:02,600 --> 00:00:04,400\nNow, move the lamp closer.\n",
        encoding="utf-8",
    )
    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)
    _pcall(cli, project, "project", "media", "add", film)

    def call(*args, **kwargs):
        return _pcall(cli, project, "clips", *args, **kwargs)

    def titles_now():
        return [clip["title"] for clip in call("show", film)["clips"]]

    call("add", film, "--start", "0", "--end", "2.4")
    call("add", film, "--start", "2.4", "--end", "4.8", "--title", "Soft light")
    call("add", film, "--start", "4.8", "--end", "5.9")

    # A dry run only says what it would do. The real one fills empty titles, keeps the typed one, and is one Undo step.
    from_speech = "Today we look at how light falls on a face from…"
    tried = call("titles", film, "--dry-run")
    assert tried["source"] == "subtitles" and tried["dryRun"] is True and tried["changed"] is False, tried
    assert [item["title"] for item in tried["suggested"]] == [from_speech], tried
    assert tried["noSpeech"] == [3], tried
    assert titles_now() == ["", "Soft light", ""]

    named = call("titles", film)
    assert named["changed"] is True and titles_now() == [from_speech, "Soft light", ""], named
    assert [clip["titleSuggested"] for clip in named["clips"]] == [True, False, False], named
    assert call("undo")["undone"] == "Suggest Titles"
    assert titles_now() == ["", "Soft light", ""]
    call("redo")

    # A saved transcript comes before the subtitles. It replaces a suggested title but not a typed one.
    fixture = folder / "transcript.json"
    fixture.write_text(json.dumps({
        "language": "en-GB",
        "tokens": [
            {"text": "Okay", "startSeconds": 0.2, "endSeconds": 0.5, "confidence": 0.96},
            {"text": "plan", "startSeconds": 0.6, "endSeconds": 0.9, "confidence": 0.96},
            {"text": "B.", "startSeconds": 1.0, "endSeconds": 1.1, "confidence": 0.96},
            {"text": "Move", "startSeconds": 1.2, "endSeconds": 1.4, "confidence": 0.96},
            {"text": "it", "startSeconds": 1.4, "endSeconds": 1.5, "confidence": 0.96},
            {"text": "Closer.", "startSeconds": 3.0, "endSeconds": 3.4, "confidence": 0.96},
        ],
    }))
    spoken = {"LUTTY_TRANSCRIPT_FIXTURE": str(fixture)}
    _pcall(cli, project, "transcript", "analyze", "--file", film, "--language", "en-GB", env_overrides=spoken)
    renamed = call("titles", film, env_overrides=spoken)
    assert renamed["source"] == "transcript", renamed
    assert titles_now() == ["Plan B", "Soft light", ""], renamed

    # With neither, it says so and changes nothing.
    subtitles.rename(folder / "elsewhere.srt")
    call("titles", film, expected=("E_NO_SPEECH", 1))
    assert titles_now() == ["Plan B", "Soft light", ""]

    # The title card is off until asked for, is saved in the project, and can be undone.
    assert call("options", film)["titleCard"] is False
    saved = call("options", film, "--title-card", "on", "--title-style", "editorial-title")
    assert saved["titleCard"] is True and saved["titleStyle"] == "editorial-title", saved
    call("undo")
    shown = call("show", film)
    assert shown["titleCard"] is False and shown["titleStyle"] == "opening-title", shown
    call("redo")
    assert call("show", film)["titleCard"] is True
    call("options", film, "--title-style", "lower-third", expected=("E_USAGE", 2))

    # The card shows for the first 1.2 s of a 2.4 s clip, then goes. The clip is the same length with and without it.
    with_card = call("export", film, folder / "with", "--title-style", "opening-title")
    without = call("export", film, folder / "without", "--title-card", "off")
    assert with_card["count"] == without["count"] == 3 and with_card["failed"] == without["failed"] == [], with_card
    assert [row.get("titleCard", False) for row in with_card["saved"]] == [True, True, False], with_card
    assert "titleCardNote" in with_card["saved"][2] and "titleCardNote" not in with_card["saved"][0], with_card
    assert all("titleCard" not in row and "titleCardNote" not in row for row in without["saved"]), without
    carded, plain = (Path(result["saved"][0]["file"]) for result in (with_card, without))
    assert len(_changed_pixels(carded, plain, 0.0)[0]) > 100
    assert len(_changed_pixels(carded, plain, 1.0)[0]) > 100
    assert _changed_pixels(carded, plain, 1.4)[0] == []

    # The second clip starts in the middle of the film. Its card is timed from its own start.
    later = [Path(result["saved"][1]["file"]) for result in (with_card, without)]
    assert len(_changed_pixels(*later, 0.0)[0]) > 100
    assert len(_changed_pixels(*later, 1.0)[0]) > 100
    assert _changed_pixels(*later, 1.4)[0] == []
    lengths = [float(ffprobe_movie(path)["format"]["duration"]) for path in (carded, plain)]
    assert abs(lengths[0] - lengths[1]) < 0.01, lengths

    # A clip without a title gets no card.
    untitled = [Path(result["saved"][2]["file"]) for result in (with_card, without)]
    assert _changed_pixels(*untitled, 0.1)[0] == []

    # A very long title in 9:16 wraps, and stays inside the part of the frame that a Reel leaves clear.
    call("set", film, 1, "--title", "How soft light from one side shows the shape of a face, and why moving the lamp "
         "a little closer makes the shadows gentler than turning it down")
    call("set", film, 3, "--title", "{always}")
    tall_card = call("export", film, folder / "tall", "--shape", "9x16", "--title-style", "opening-title")
    tall_plain = call("export", film, folder / "tall-plain", "--shape", "9x16", "--title-card", "off")
    marks, width, height = _changed_pixels(
        Path(tall_card["saved"][0]["file"]), Path(tall_plain["saved"][0]["file"]), 0.3
    )
    assert height > width and len(marks) > 200, (width, height, len(marks))
    columns, rows = [x for x, _ in marks], [y for _, y in marks]
    assert min(columns) >= width * 0.13 and max(columns) <= width * 0.87, (width, min(columns), max(columns))
    assert min(rows) >= height * 0.12 and max(rows) <= height * 0.80, (height, min(rows), max(rows))
    assert max(rows) - min(rows) > height * 0.15, "The title should wrap over several lines."

    # A title is drawn as typed. Read as a token, this one would draw nothing.
    braces = [Path(result["saved"][2]["file"]) for result in (tall_card, tall_plain)]
    assert len(_changed_pixels(*braces, 0.1)[0]) > 20

    # The contents file has a row for each clip, and is never written over.
    call("set", film, 1, "--title", "Light, from \"one side\"")
    table = folder / "contents.csv"
    written = call("contents", film, table)
    assert written["count"] == 3 and written["output"] == cli_path(table), written
    with table.open(encoding="utf-8-sig", newline="") as handle:
        lines = list(csv.DictReader(handle))
    assert [line["Title"] for line in lines] == ["Light, from \"one side\"", "Soft light", "{always}"], lines
    assert lines[1]["Start"] == "00:00:02.400" and lines[1]["Files"] == "02 - Soft light.mp4", lines
    call("contents", film, table, expected=("E_EXISTS", 1))


@scenario(name="clips", tier="full", needs_samples=False, needs_ffmpeg=True, serial=True, tags=("project", "export"))
def clips(cli, root):
    film = root / "Lesson.mp4"
    project = root / "Lesson.luttyproj"
    _write_tone_and_silence_video(film, root)

    # Subtitle sidecar beside the film: cues crossing clip 1's frame-exact edges (0.25..2.25) and none in clip 2 (4.5..7.0).
    srt_beside = root / "Lesson.srt"
    srt_beside.write_text(
        "1\n"
        "00:00:00,000 --> 00:00:01,050\n"
        "Opening line\n"
        "\n"
        "2\n"
        "00:00:01,250 --> 00:00:01,850\n"
        "Middle line\n"
        "\n"
        "3\n"
        "00:00:02,050 --> 00:00:02,650\n"
        "Edge line\n",
        encoding="utf-8",
    )

    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)
    _pcall(cli, project, "project", "media", "add", film)

    def call(*args, **kwargs):
        return _pcall(cli, project, "clips", *args, **kwargs)

    # Find audible stretches by silence.
    found = call("find", film, "--split", "silence", "--lead-in", "0.2", "--lead-out", "0.2", "--min-length", "1.5")
    assert found["count"] == 2, found
    first, second = found["clips"]
    assert first["start"] < first["end"] <= second["start"] < second["end"], found["clips"]
    assert first["end"] <= 3.5 and second["start"] >= 3.5, found["clips"]

    # Edit titles, trim, split, merge, reorder, and verify non-consecutive merge is refused.
    edited = call("set", film, 1, "--title", "Intro", "--start", "0.25", "--end", "2.25")
    assert edited["clips"][0]["title"] == "Intro"
    assert abs(edited["clips"][0]["duration"] - 2.0) < 1e-6, edited["clips"][0]

    call("set", film, 2, "--title", "Intro")
    split = call("split", film, 2, "--at", "5.5")
    assert split["count"] == 3, split
    merged = call("merge", film, 2)
    assert merged["count"] == 2, merged

    moved = call("move", film, 2, "--to", 1)
    assert moved["clips"][0]["start"] > moved["clips"][1]["start"], moved["clips"]
    call("merge", film, 1, expected=("E_CLIPS", 1))

    # Undo and redo survive across CLI invocations.
    undone = call("undo")
    assert undone["undone"] == "Move Clip" and undone["redo"] == "Move Clip", undone
    shown = call("show", film)
    assert shown["clips"][0]["start"] < shown["clips"][1]["start"], shown["clips"]
    redone = call("redo")
    assert redone["redone"] == "Move Clip", redone
    assert call("show", film)["clips"][0]["start"] > call("show", film)["clips"][1]["start"]
    call("undo")

    call("add", film, "--start", "2.6", "--end", "3.8", "--title", "Pause")
    call("set", film, 3, "--include", "off")
    after_remove = call("remove", film, 3)
    assert after_remove["count"] == 2, after_remove
    call("undo")
    restored = call("show", film)
    assert restored["count"] == 3 and not restored["clips"][2]["included"], restored

    # Dry-run names must match exported names, avoid overwriting an existing file, and give distinct names for duplicate titles.
    out_dir = root / "exports"
    out_dir.mkdir()
    existing = out_dir / "Intro.mp4"
    existing.write_bytes(b"keep existing file")

    plan = call("export", film, out_dir, "--preset", "original", "--name", "{title}", "--dry-run")
    assert plan["dryRun"] is True and plan["count"] == 2, plan
    planned_names = [c["filename"] for c in plan["clips"]]
    assert len(set(planned_names)) == 2 and "Intro.mp4" not in planned_names, planned_names

    exported = call("export", film, out_dir, "--preset", "original", "--name", "{title}")
    assert exported["dryRun"] is False and exported["count"] == 2 and exported["failed"] == [], exported
    exported_names = [c["filename"] for c in exported["saved"]]
    assert exported_names == planned_names, (exported_names, planned_names)
    assert existing.read_bytes() == b"keep existing file"

    for clip in exported["saved"]:
        output_file = Path(clip["file"])
        assert output_file.is_file() and output_file.stat().st_size > 0, clip
        probed = ffprobe_movie(output_file)
        actual_duration = float(probed["format"]["duration"])
        assert abs(actual_duration - clip["duration"]) <= 0.25, (actual_duration, clip)

    # Options: inspect defaults, save shapes and captions, and verify undo/redo.
    default_opts = call("options", film)
    assert default_opts["shapes"] == ["original"] and default_opts["captions"] is False, default_opts
    assert default_opts["captionsAvailable"] is True, default_opts

    saved_opts = call("options", film, "--shape", "original,9x16", "--captions", "on", "--name", "{index:02} - {title}")
    assert saved_opts["shapes"] == ["original", "9x16"] and saved_opts["captions"] is True, saved_opts
    call("undo")
    assert call("options", film)["shapes"] == ["original"]
    call("redo")
    assert call("options", film)["shapes"] == ["original", "9x16"]

    # Two shapes + captions: 2 files per clip with right dimensions, planned == exported, relative trimmed .srt.
    # Also verify Shared list recording: dry run adds nothing, multi-shape export adds one entry immediately with
    # only the saved videos (no .srt), gets one kept copy, and `shared open` restores the clip sequence.
    def wait_shared(env, expected_count: int, *, timeout: float = 60.0):
        deadline = time.monotonic() + timeout
        last = None
        while True:
            last = cli.call("shared", "list", without_workspace=True, env_overrides=env)
            assert last["count"] == expected_count, last
            if all(item["hasKeptCopy"] for item in last["items"]):
                return last
            if time.monotonic() >= deadline:
                raise AssertionError(f"Timed out waiting for {expected_count} shared entries with copies: {last}")
            time.sleep(0.05)

    shared_state = root / "shared-state"
    shared_env = {"LUTTY_STATE_DIR": str(shared_state)}

    multi_dir = root / "exports-multi"
    multi_dir.mkdir()
    existing_srt = multi_dir / "01 - Intro (original).srt"
    existing_srt.write_text("keep existing captions\n", encoding="utf-8")

    multi_plan = call("export", film, multi_dir, "--preset", "original", "--dry-run", env_overrides=shared_env)
    assert multi_plan["dryRun"] is True and multi_plan["count"] == 4, multi_plan
    assert cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)["count"] == 0
    multi_planned_names = [c["filename"] for c in multi_plan["clips"]]
    assert len(set(multi_planned_names)) == 4, multi_planned_names
    assert "01 - Intro (original).mp4" not in multi_planned_names, multi_planned_names

    # Clip 2 has no dialogue cues, so its plan rows carry no captionsFile and explain why.
    clip2_plan_rows = [c for c in multi_plan["clips"] if c["index"] == 2]
    assert len(clip2_plan_rows) == 2, clip2_plan_rows
    for row in clip2_plan_rows:
        assert "captionsFile" not in row and row.get("captionsNote"), row

    expected_sequence = call("show", film)

    def check_reopened(package, source):
        sequence = _pcall(cli, package, "clips", "show", source, env_overrides=shared_env)
        assert sequence["exists"] and sequence["file"] == cli_path(source), sequence
        assert sequence["undo"] is None and sequence["redo"] is None, sequence
        for key in ("clips", "split", "rules", "shapes", "captions", "namePattern", "titleCard", "titleStyle"):
            assert sequence[key] == expected_sequence[key], (key, sequence)

    multi_exported = call("export", film, multi_dir, "--preset", "original", env_overrides=shared_env)
    assert multi_exported["dryRun"] is False and multi_exported["count"] == 4 and multi_exported["failed"] == [], multi_exported
    multi_exported_names = [c["filename"] for c in multi_exported["saved"]]
    assert multi_exported_names == multi_planned_names, (multi_exported_names, multi_planned_names)
    assert existing_srt.read_text(encoding="utf-8") == "keep existing captions\n"

    first_shared = cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)
    assert first_shared["count"] == 1 and len(first_shared["items"]) == 1, first_shared
    shared_entry = first_shared["items"][0]
    multi_shared_id = shared_entry["id"]
    expected_video_paths = [row["file"] for row in multi_exported["saved"]]
    assert shared_entry["outputPaths"] == expected_video_paths, shared_entry
    assert all(not path.endswith(".srt") for path in shared_entry["outputPaths"]), shared_entry
    assert shared_entry["destinationID"] == "original" and shared_entry["destinationName"] == "Original", shared_entry
    assert shared_entry["projectPath"] == cli_path(project) and shared_entry["projectID"] is not None, shared_entry
    assert shared_entry["clipCount"] == expected_sequence["count"], shared_entry

    listed_with_copy = wait_shared(shared_env, 1)
    assert listed_with_copy["totalCopyBytes"] == film.stat().st_size, listed_with_copy
    copied_entry = listed_with_copy["items"][0]
    assert copied_entry["hasKeptCopy"] is True and Path(copied_entry["keptCopyPath"]).is_file(), copied_entry

    shown_shared = cli.call("shared", "show", multi_shared_id, without_workspace=True, env_overrides=shared_env)
    assert shown_shared["clipCount"] == expected_sequence["count"], shown_shared

    reopened_proj = root / "reopened-clips.luttyproj"
    opened_shared = cli.call(
        "shared", "open", multi_shared_id, "--project", reopened_proj,
        without_workspace=True, env_overrides=shared_env,
    )
    assert opened_shared["restoredFromCopy"] is False and opened_shared["clipCount"] == expected_sequence["count"], opened_shared
    check_reopened(reopened_proj, film)
    first_sequence = (reopened_proj / "clips.json").read_bytes()
    # Excluded clip titles and the sequence itself belong only in the local project/history.
    for summary in (shared_entry, shown_shared, opened_shared):
        assert "Pause" not in json.dumps(summary) and "clipSequence" not in summary

    expected_srt = (
        "1\n"
        "00:00:00,000 --> 00:00:00,800\n"
        "Opening line\n"
        "\n"
        "2\n"
        "00:00:01,000 --> 00:00:01,600\n"
        "Middle line\n"
        "\n"
        "3\n"
        "00:00:01,800 --> 00:00:02,000\n"
        "Edge line\n"
    )
    for row in multi_exported["saved"]:
        video_path = Path(row["file"])
        assert video_path.is_file() and video_path.stat().st_size > 0, row
        w, h = _video_dimensions(video_path)
        if row["shape"] == "original":
            assert w > h and (w, h) == (64, 36), (w, h, row)
        elif row["shape"] == "9x16":
            assert h > w and abs((w / h) - (9.0 / 16.0)) <= 0.05, (w, h, row)
        if row["index"] == 1:
            srt_path = Path(row["captionsFile"])
            assert srt_path.is_file() and srt_path.stem == video_path.stem and srt_path.suffix == ".srt", row
            assert srt_path.read_text(encoding="utf-8") == expected_srt, srt_path.read_text(encoding="utf-8")
        else:
            assert "captionsFile" not in row, row
            assert not video_path.with_suffix(".srt").exists(), video_path

    # A fixed-aspect preset states a problem on incompatible shapes without blocking compatible ones,
    # while Original on a mismatched fixed-shape preset stays exportable with a non-blocking bars note.
    yt_plan = call("export", film, multi_dir, "--preset", "youtube-1080p", "--shape", "original,9x16", "--captions", "off", "--dry-run")
    yt_original = [c for c in yt_plan["clips"] if c["shape"] == "original"]
    yt_vertical = [c for c in yt_plan["clips"] if c["shape"] == "9x16"]
    assert len(yt_original) == 2 and len(yt_vertical) == 2, yt_plan
    assert all("problem" not in c and "note" not in c for c in yt_original), yt_original
    assert all("problem" in c for c in yt_vertical), yt_vertical

    reel_plan = call("export", film, multi_dir, "--preset", "instagram-reel", "--shape", "original,9x16", "--captions", "off", "--dry-run")
    reel_original = [c for c in reel_plan["clips"] if c["shape"] == "original"]
    reel_vertical = [c for c in reel_plan["clips"] if c["shape"] == "9x16"]
    assert len(reel_original) == 2 and len(reel_vertical) == 2, reel_plan
    assert all("problem" not in c and "bars" in c.get("note", "").lower() for c in reel_original), reel_original
    assert all("problem" not in c and "note" not in c for c in reel_vertical), reel_vertical

    wa_plan = call("export", film, multi_dir, "--preset", "whatsapp-480p", "--shape", "9x16", "--captions", "off", "--dry-run")
    assert len(wa_plan["clips"]) == 2 and all("problem" not in c for c in wa_plan["clips"]), wa_plan

    # Chapters: starts at 0:00, adds Opening when first clip starts after 0:00, warns without blocking,
    # deduplicates same-second starts, and refuses overwrite.
    call("set", film, 1, "--start", "1.25", "--end", "2.25", "--title", "Introduction")
    call("set", film, 2, "--title", "Demo")
    chapters_printed = call("chapters", film)
    assert chapters_printed["text"].startswith("0:00 Opening\n0:01 Introduction\n"), chapters_printed
    assert chapters_printed["warnings"], chapters_printed

    chapters_file = root / "chapters.txt"
    chapters_written = call("chapters", film, chapters_file)
    assert chapters_written["output"] == cli_path(chapters_file), chapters_written
    assert chapters_file.read_text(encoding="utf-8") == chapters_printed["text"]
    call("chapters", film, chapters_file, expected=("E_EXISTS", 1))

    call("add", film, "--start", "1.75", "--end", "2.25", "--title", "Same Second")
    dedup_chapters = call("chapters", film)
    assert dedup_chapters["text"].count("0:01 ") == 1 and "Same Second" not in dedup_chapters["text"], dedup_chapters
    assert any("Same Second" in w for w in dedup_chapters["warnings"]), dedup_chapters
    call("undo")

    # Timeline gaps inside a clip are preserved in exported duration and caption timing.
    call("set", film, 1, "--start", "0.25", "--end", "2.25", "--title", "Gapped")
    _pcall(cli, project, "media", "select", film)
    _pcall(cli, project, "timeline", "split", "1.0")
    _pcall(cli, project, "timeline", "split", "1.5")
    segs = _pcall(cli, project, "timeline", "list")["segments"]
    gap_seg = next(s for s in segs if abs(s["sourceStart"] - 1.0) < 0.1 and abs(s["sourceEnd"] - 1.5) < 0.1)
    _pcall(cli, project, "timeline", "delete", gap_seg["id"], "--keep-gap")

    gap_dir = root / "exports-gap"
    gap_dir.mkdir()
    gap_exported = call("export", film, gap_dir, "--preset", "original", "--shape", "original", "--captions", "on")
    assert gap_exported["count"] == 2 and gap_exported["failed"] == [], gap_exported
    gapped_clip = gap_exported["saved"][0]
    assert abs(gapped_clip["duration"] - 2.0) <= 0.1, gapped_clip
    probed_gap = ffprobe_movie(Path(gapped_clip["file"]))
    assert abs(float(probed_gap["format"]["duration"]) - 2.0) <= 0.25, probed_gap
    expected_gap_srt = (
        "1\n"
        "00:00:00,000 --> 00:00:00,750\n"
        "Opening line\n"
        "\n"
        "2\n"
        "00:00:01,250 --> 00:00:01,600\n"
        "Middle line\n"
        "\n"
        "3\n"
        "00:00:01,800 --> 00:00:02,000\n"
        "Edge line\n"
    )
    assert Path(gapped_clip["captionsFile"]).read_text(encoding="utf-8") == expected_gap_srt

    # A clip starting inside a timeline gap keeps a timed title overlapping the partial gap (no NaN drop).
    added_title = _pcall(
        cli, project, "text", "add",
        "--content", "GAP TITLE", "--start", "1.25", "--end", "2.25",
        "--backing", "pill", "--backing-color", "#FFFFFF", "--backing-opacity", "1.0",
    )
    title_id = added_title["overlays"][-1]["id"]
    call("set", film, 1, "--start", "1.25", "--end", "2.25", "--title", "PartialGap")
    partial_gap_dir = root / "exports-partial-gap"
    partial_gap_dir.mkdir()
    partial_exported = call("export", film, partial_gap_dir, "--preset", "original", "--shape", "original", "--captions", "off")
    assert partial_exported["count"] == 2 and partial_exported["failed"] == [], partial_exported
    partial_clip = partial_exported["saved"][0]
    assert abs(partial_clip["duration"] - 1.0) <= 0.1, partial_clip
    frame_bytes = subprocess.run(
        [
            "ffmpeg", "-v", "error", "-ss", "0.10", "-i", partial_clip["file"],
            "-vframes", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-",
        ],
        check=True,
        capture_output=True,
        timeout=30,
    ).stdout
    assert frame_bytes and max(frame_bytes) > 100, (len(frame_bytes), max(frame_bytes) if frame_bytes else 0)
    _pcall(cli, project, "text", "remove", title_id)
    _pcall(cli, project, "timeline", "reset")

    # A sub-frame clip gets a row problem without blocking ready clips, and the partial run still records one Shared entry.
    call("add", film, "--start", "3.00", "--end", "3.01", "--title", "Tiny")
    tiny_plan = call("export", film, gap_dir, "--preset", "original", "--shape", "original", "--captions", "off", "--dry-run")
    tiny_rows = [c for c in tiny_plan["clips"] if c["title"] == "Tiny"]
    other_rows = [c for c in tiny_plan["clips"] if c["title"] != "Tiny"]
    assert len(tiny_rows) == 1 and "problem" in tiny_rows[0] and "frame" in tiny_rows[0]["problem"].lower(), tiny_rows
    assert len(other_rows) == 2 and all("problem" not in c for c in other_rows), other_rows

    partial_fail_dir = root / "exports-partial-fail"
    partial_fail_dir.mkdir()
    partial_fail = call(
        "export", film, partial_fail_dir,
        "--preset", "original", "--shape", "original", "--captions", "off",
        env_overrides=shared_env,
    )
    assert partial_fail["count"] == 2 and len(partial_fail["failed"]) == 1, partial_fail
    assert partial_fail["failed"][0]["title"] == "Tiny", partial_fail["failed"]
    after_partial = wait_shared(shared_env, 2)
    assert after_partial["totalCopyBytes"] == film.stat().st_size, after_partial
    partial_entry = after_partial["items"][0]
    assert partial_entry["id"] != multi_shared_id, after_partial
    assert partial_entry["outputPaths"] == [row["file"] for row in partial_fail["saved"]], partial_entry
    assert partial_entry["clipCount"] == 4, partial_entry

    # A non-empty sequence blocks removing the film, whereas an empty sequence does not,
    # and removing the film purges its empty sequence and undo/redo history.
    _pcall(cli, project, "project", "media", "remove", film, expected=("E_MEDIA", 1))
    while call("show", film)["count"] > 0:
        call("remove", film, 1)
    assert call("show", film)["count"] == 0
    _pcall(cli, project, "project", "media", "remove", film)
    call("undo", expected=("E_NO_HISTORY", 1))

    saved_clips = json.loads((project / "clips.json").read_text())
    assert saved_clips["schemaVersion"] == 1
    assert saved_clips["items"] == [] and saved_clips["undoSteps"] == [] and saved_clips["redoSteps"] == [], saved_clips

    # Deleting the film and running `shared open` restores it from its kept copy and updates the clip sequence's path.
    original_bytes = film.read_bytes()
    first_delivery = Path(expected_video_paths[0])
    delivered_bytes = first_delivery.read_bytes()
    film.unlink()
    restored_proj = root / "restored-clips.luttyproj"
    opened_from_copy = cli.call(
        "shared", "open", multi_shared_id, "--project", restored_proj,
        without_workspace=True, env_overrides=shared_env,
    )
    assert opened_from_copy["restoredFromCopy"] is True and opened_from_copy["clipCount"] == expected_sequence["count"], opened_from_copy
    restored_film = Path(opened_from_copy["originalPath"])
    assert restored_film.is_file() and restored_film.resolve() != film.resolve(), opened_from_copy
    assert restored_film.read_bytes() == original_bytes
    assert (shared_state / "Restored").resolve() in restored_film.resolve().parents
    assert restored_film.resolve() != Path(copied_entry["keptCopyPath"]).resolve()
    check_reopened(restored_proj, restored_film)
    _pcall(cli, restored_proj, "clips", "set", restored_film, 1, "--title", "Second version", env_overrides=shared_env)
    assert (reopened_proj / "clips.json").read_bytes() == first_sequence
    assert first_delivery.read_bytes() == delivered_bytes

    _check_titles_and_cards(cli, root)


@scenario(name="clip-replacements", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("project", "export"))
def clip_replacements(cli, root):
    """A clip cut from a film with Replace Screen and Replace Voice matches the full film's export, frame by frame."""
    rate, fps, size = 48_000, 24, (128, 72)
    film, screen, voice = root / "Film.mov", root / "Screen.mov", root / "Voice.wav"
    project = root / "Film.luttyproj"

    # Every picture has its bar in a different place to its neighbours, and both sounds rise steadily in pitch, so a
    # wrong moment shows as well as a wrong source. The film is red and low. The replacements are blue and high.
    def picture(channel, seconds):
        bar = "if(eq(floor(X/8),mod(N,16)),40,235)"
        values = ":".join(f"{name}='{bar if name == channel else 20}'" for name in "rgb")
        return f"color=c=black:s={size[0]}x{size[1]}:r={fps}:d={seconds},format=gbrp,geq={values}"

    def tone(base, seconds):
        return f"aevalsrc=0.25*sin(2*PI*({base}*t+20*t*t)):s={rate}:d={seconds}"

    def make(*args):
        subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, args)], check=True, timeout=60)

    encoded = ("-c:v", "libx264", "-crf", "8", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-shortest")
    make("-f", "lavfi", "-i", picture("r", 8), "-f", "lavfi", "-i", tone(300, 8), *encoded, film)
    make("-f", "lavfi", "-i", picture("b", 1.5), *encoded[:6], screen)
    make("-f", "lavfi", "-i", tone(2000, 1.25), "-c:a", "pcm_s16le", voice)

    # Half a second is cut out first, so times in the edited film and in the original differ.
    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)
    _pcall(cli, project, "project", "media", "add", film)
    _pcall(cli, project, "media", "select", film)
    _pcall(cli, project, "timeline", "split", "0.5")
    _pcall(cli, project, "timeline", "split", "1.0")
    removed = next(s for s in _pcall(cli, project, "timeline", "list")["segments"] if abs(s["sourceStart"] - 0.5) < 0.01)
    _pcall(cli, project, "timeline", "delete", removed["id"])
    cut = 0.5
    _pcall(cli, project, "picture", "replace", "set", "--file", film, "--start", "2", "--end", "4",
           "--source", screen, "--source-start", "0.5")
    _pcall(cli, project, "audio", "replace", "set", "--file", film, "--start", "2.5", "--end", "4.5",
           "--source", voice, "--source-start", "0.25")

    # Start and end in the edited film. The screen is replaced from 2 to 4 s, and the voice from 2.5 to 4.5 s. Both
    # files are shorter than that: the last picture is held from 3 s, and there is silence from 3.5 s.
    clips = {
        "Starts inside": (2.75, 5.5), "Ends inside": (1.0, 3.5), "Whole passage": (1.5, 5.0),
        "Within the passage": (2.75, 3.75), "Starts after the files end": (3.75, 5.25), "After": (5.0, 7.0), "Before": (0.75, 1.75),
    }
    for title, (start, end) in clips.items():
        _pcall(cli, project, "clips", "add", film, "--start", start + cut, "--end", end + cut, "--title", title)

    full_dir = root / "full"
    full_dir.mkdir()
    full = _pcall(cli, project, "export", "run", full_dir, "--preset", "original")
    assert full["failures"] == 0 and len(full["jobs"]) == 1, full
    exported = _pcall(cli, project, "clips", "export", film, root / "clips", "--preset", "original", "--name", "{title}")
    assert exported["count"] == len(clips) and exported["failed"] == [], exported

    def frames(path):
        raw = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v:0", "-fps_mode", "passthrough",
             "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], check=True, capture_output=True, timeout=60).stdout
        length = size[0] * size[1] * 3
        # One row across the middle is enough, because every row is the same.
        middle = (size[1] // 2) * size[0] * 3
        return [raw[at + middle:at + middle + size[0] * 3] for at in range(0, len(raw), length)]

    def sound(path):
        raw = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0", "-ac", "1", "-ar", str(rate), "-f", "f32le", "-"],
            check=True, capture_output=True, timeout=60).stdout
        return array("f", raw)

    def level(samples):
        return math.sqrt(sum(x * x for x in samples) / len(samples))

    def pitch(samples):
        return sum(1 for a, b in zip(samples, samples[1:]) if (a < 0) != (b < 0)) * rate / (2 * len(samples))

    def passage(samples, start, end):
        return samples[round(start * rate):round(end * rate)]

    full_file = Path(full["jobs"][0]["output"])
    full_frames, full_sound = frames(full_file), sound(full_file)

    # The full film itself has the replacements where they were put.
    for seconds, channel in ((1.0, 0), (1.9, 0), (2.1, 2), (3.9, 2), (4.1, 0), (6.0, 0)):
        row = full_frames[round(seconds * fps)]
        assert sum(row[channel::3]) > 3 * sum(row[2 - channel::3]), (seconds, channel)
    for seconds, replaced in ((2.0, False), (2.6, True), (3.3, True), (4.6, False)):
        assert (pitch(passage(full_sound, seconds, seconds + 0.1)) > 1500) == replaced, (seconds, replaced)

    assert level(passage(full_sound, 3.6, 4.4)) < 0.005

    for row in exported["saved"]:
        start, end = clips[row["title"]]
        clip_frames, clip_sound = frames(row["file"]), sound(row["file"])
        first = round(start * fps)
        assert len(clip_frames) == round((end - start) * fps), (row["title"], len(clip_frames))
        for index, frame in enumerate(clip_frames):
            other = full_frames[first + index]
            difference = sum(abs(a - b) for a, b in zip(frame, other)) / len(frame)
            assert difference < 5, (row["title"], "picture", start + index / fps, difference)
        # In steps of 50 ms, leaving out the first and last, where the encoder starts and stops.
        for step in range(1, round((end - start) * 20) - 1):
            at = step * 0.05
            mine = passage(clip_sound, at, at + 0.05)
            theirs = passage(full_sound, start + at, start + at + 0.05)
            error = level([a - b for a, b in zip(mine, theirs)]) / max(level(theirs), 0.01)
            assert len(mine) == len(theirs) and error < 0.1, (row["title"], "sound", start + at, error, level(mine), level(theirs))
