"""Turning one video into a numbered sequence of short clips, from silence detection to export."""

from array import array
import json
import math
from pathlib import Path
import subprocess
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
    multi_dir = root / "exports-multi"
    multi_dir.mkdir()
    existing_srt = multi_dir / "01 - Intro (original).srt"
    existing_srt.write_text("keep existing captions\n", encoding="utf-8")

    multi_plan = call("export", film, multi_dir, "--preset", "original", "--dry-run")
    assert multi_plan["dryRun"] is True and multi_plan["count"] == 4, multi_plan
    multi_planned_names = [c["filename"] for c in multi_plan["clips"]]
    assert len(set(multi_planned_names)) == 4, multi_planned_names
    assert "01 - Intro (original).mp4" not in multi_planned_names, multi_planned_names

    # Clip 2 has no dialogue cues, so its plan rows carry no captionsFile and explain why.
    clip2_plan_rows = [c for c in multi_plan["clips"] if c["index"] == 2]
    assert len(clip2_plan_rows) == 2, clip2_plan_rows
    for row in clip2_plan_rows:
        assert "captionsFile" not in row and row.get("captionsNote"), row

    multi_exported = call("export", film, multi_dir, "--preset", "original")
    assert multi_exported["dryRun"] is False and multi_exported["count"] == 4 and multi_exported["failed"] == [], multi_exported
    multi_exported_names = [c["filename"] for c in multi_exported["saved"]]
    assert multi_exported_names == multi_planned_names, (multi_exported_names, multi_planned_names)
    assert existing_srt.read_text(encoding="utf-8") == "keep existing captions\n"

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

    # A sub-frame clip gets a row problem without blocking ready clips.
    call("add", film, "--start", "3.00", "--end", "3.01", "--title", "Tiny")
    tiny_plan = call("export", film, gap_dir, "--preset", "original", "--shape", "original", "--captions", "off", "--dry-run")
    tiny_rows = [c for c in tiny_plan["clips"] if c["title"] == "Tiny"]
    other_rows = [c for c in tiny_plan["clips"] if c["title"] != "Tiny"]
    assert len(tiny_rows) == 1 and "problem" in tiny_rows[0] and "frame" in tiny_rows[0]["problem"].lower(), tiny_rows
    assert len(other_rows) == 2 and all("problem" not in c for c in other_rows), other_rows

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
