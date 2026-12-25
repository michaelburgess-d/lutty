"""Turning one video into a numbered sequence of short clips, from silence detection to export."""

from array import array
import json
import math
from pathlib import Path
import subprocess
import wave

from .harness import ffprobe_movie, scenario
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


@scenario(name="clips", tier="full", needs_samples=False, needs_ffmpeg=True, serial=True, tags=("project", "export"))
def clips(cli, root):
    film = root / "Lesson.mp4"
    project = root / "Lesson.luttyproj"
    _write_tone_and_silence_video(film, root)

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
    edited = call("set", film, 1, "--title", "Intro", "--start", "0.2", "--end", "2.2")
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

    assert json.loads((project / "clips.json").read_text())["schemaVersion"] == 1
