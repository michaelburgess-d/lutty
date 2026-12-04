#!/usr/bin/env python3
"""Measure experimental audio moment suggestions in a local video folder."""

import argparse
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime
import json
from math import isfinite, log10, sqrt
import os
from pathlib import Path
import shutil
import signal
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory
from typing import Optional
import wave


RATE = 16000
BINS_PER_SECOND = 10
LONGEST_COUNT = 6
VIDEO_SUFFIXES = {".mov", ".mp4", ".m4v", ".mkv", ".webm", ".avi", ".mts", ".m2ts", ".mxf"}
LOCAL_INPUT = [
    "-protocol_whitelist", "file",
    "-format_whitelist", "mov,matroska,webm,avi,mpegts,mxf",
]
INTEREST = ("speech", "laughter", "belly_laugh", "shout", "yell", "children_shouting")
NOISE = ("engine", "engine_idling", "engine_accelerating_revving",
         "motorboat_speedboat", "wind", "wind_noise_microphone")
# Comparison settings from the Stage 0 prototype.
BASELINES = {"level": -60, "novelty": 0.35, "combined": 0.35}


class ProbeError(Exception):
    """A diagnostic safe to include in the anonymized report."""


@dataclass
class Clip:
    id: str
    path: Path
    seconds: float
    capture: Optional[datetime]
    track: Optional[dict]

    @property
    def audio_start(self):
        return self.track["sourceStart"]


def run_command(stage, command, timeout):
    # A timeout or interrupt also stops any compiler children. Never forward
    # tool diagnostics, which can contain media paths or tags.
    environment = os.environ.copy()
    environment.pop("FFREPORT", None)
    try:
        with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, env=environment,
                              start_new_session=True) as process:
            try:
                output, _ = process.communicate(timeout=timeout)
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                if isinstance(error, KeyboardInterrupt):
                    raise
                raise ProbeError(f"{stage} timed out after {timeout}s") from None
            if process.returncode:
                raise ProbeError(f"{stage} exited with status {process.returncode}")
            return output
    except OSError:
        raise ProbeError(f"{stage} could not start") from None


def read_json(stage, command, timeout):
    try:
        return json.loads(run_command(stage, command, timeout))
    except (ValueError, RecursionError):
        raise ProbeError(f"{stage} returned invalid JSON") from None


def number(value):
    try:
        result = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return result if isfinite(result) else None


def capture_second(tags):
    for key in ("com.apple.quicktime.creationdate", "creation_time"):
        if raw := tags.get(key):
            try:
                return datetime.fromisoformat(raw.replace("Z", "+00:00")).replace(microsecond=0)
            except ValueError:
                continue
    return None


def inspect_clip(clip_id, path):
    metadata = read_json("ffprobe", [
        "ffprobe", "-v", "error", *LOCAL_INPUT,
        "-show_entries",
        "stream=index,codec_type,channels,start_time,duration:"
        "stream_disposition=attached_pic:"
        "format=start_time,duration:format_tags=com.apple.quicktime.creationdate,creation_time",
        "-of", "json", str(path),
    ], timeout=15)
    streams = metadata.get("streams", [])
    if not any(stream.get("codec_type") == "video" and
               not stream.get("disposition", {}).get("attached_pic") for stream in streams):
        raise ProbeError("no video stream")
    container = metadata.get("format", {})
    seconds = number(container.get("duration"))
    if seconds is None or seconds <= 0:
        raise ProbeError("no positive container duration")

    audio = [stream for stream in streams if stream.get("codec_type") == "audio"]
    track = None
    if audio:
        # Keep the prototype's first mono/stereo preference, even if an
        # earlier spatial stream carries the default disposition.
        preferred = next((stream for stream in audio if stream.get("channels") in (1, 2)), audio[0])
        track = {key: preferred[key] for key in ("index", "channels", "start_time", "duration")
                 if key in preferred}
        start = number(preferred.get("start_time"))
        origin = number(container.get("start_time")) or 0
        track["sourceStart"] = max(0, start - origin) if start is not None else 0
    return Clip(clip_id, path, seconds, capture_second(container.get("tags", {})), track)


def inventory(root, include_filenames):
    clips = []
    entries = []
    paths = sorted(path for path in root.iterdir()
                   if path.suffix.lower() in VIDEO_SUFFIXES and not path.is_symlink() and path.is_file())
    for index, path in enumerate(paths, 1):
        entry = {"id": f"clip-{index:03d}"}
        if include_filenames:
            entry["file"] = path.name
        try:
            clip = inspect_clip(entry["id"], path)
            clips.append(clip)
            entry.update(seconds=clip.seconds, track=clip.track)
        except ProbeError as error:
            entry["error"] = str(error)
        entries.append(entry)
    return clips, entries


def sample(clips):
    groups = defaultdict(list)
    for clip in clips:
        if clip.capture is not None:
            groups[clip.capture].append(clip)

    references = {}
    for group in groups.values():
        original = max(group, key=lambda clip: clip.seconds)
        shorter = [clip for clip in group if original.seconds - clip.seconds > 1]
        if shorter:
            references[original.id] = shorter

    longest = {clip.id for clip in sorted(clips, key=lambda clip: clip.seconds, reverse=True)[:LONGEST_COUNT]}
    subjects = [clip for clip in clips if clip.id in longest or clip.id in references]
    return subjects, references


def extract_audio(clip, wav):
    run_command("ffmpeg audio decode", [
        "ffmpeg", "-nostdin", "-v", "error", *LOCAL_INPUT, "-i", str(clip.path),
        "-map", f"0:{clip.track['index']}", "-vn", "-ac", "1", "-ar", str(RATE),
        "-map_metadata", "-1", "-map_metadata:s", "-1", "-map_chapters", "-1",
        "-c:a", "pcm_s16le", "-y", str(wav),
    ], timeout=80)
    levels = []
    try:
        with wave.open(str(wav), "rb") as reader:
            frames = reader.getnframes()
            while block := reader.readframes(RATE // BINS_PER_SECOND):
                samples = memoryview(block).cast("h")
                rms = sqrt(sum(value * value for value in samples) / len(samples)) / (1 << 15)
                levels.append(20 * log10(max(rms, 1e-4)))
    except (EOFError, OSError, ValueError, wave.Error):
        raise ProbeError("could not read decoded waveform") from None
    if not levels:
        raise ProbeError("empty decoded audio")
    if max(levels) <= -80:
        raise ProbeError("audio at or below the -80 dBFS envelope floor")
    return levels, frames


def find_trim(long_levels, short_levels):
    # Compare the middle (up to 24 s) of the shorter recording to all offsets
    # where its full envelope fits. Keep the best alternative outside ±1 s.
    if len(short_levels) < 30 or len(long_levels) < len(short_levels):
        return None
    center = len(short_levels) // 2
    width = min(center, 120)
    base = center - width
    marker = short_levels[base:center + width]
    center_level = median(marker)
    target = [value - center_level for value in marker]
    total = sum(target)
    power = sum(value * value for value in target) - total**2 / len(marker)
    if power <= 1:
        return None

    prefix = [0.0]
    squared = [0.0]
    for value in long_levels:
        prefix.append(prefix[-1] + value)
        squared.append(squared[-1] + value**2)
    correlations = []
    for index in range(len(long_levels) - len(short_levels) + 1):
        start = index + base
        end = start + len(marker)
        sum_x = prefix[end] - prefix[start]
        variance = squared[end] - squared[start] - sum_x**2 / len(marker)
        if variance <= 1:
            continue
        cross = sum(x * y for x, y in zip(long_levels[start:end], target))
        correlation = (cross - sum_x * total / len(marker)) / sqrt(power * variance)
        correlations.append((correlation, index))
    if not correlations:
        return None

    best, location = max(correlations)
    runner_up = max((value for value, index in correlations if abs(index - location) > 10), default=0)
    correlation, runner_up = round(best, 3), round(runner_up, 3)
    return {
        "start": location / BINS_PER_SECOND,
        "duration": len(short_levels) / BINS_PER_SECOND,
        "correlation": correlation,
        "runner_up": runner_up,
        "reliable": correlation >= 0.75 and correlation - runner_up >= 0.15,
    }


def measure_trim(clip, reference, levels, wav):
    result = {"referenceId": reference.id}
    if reference.track is None:
        result["error"] = "reference has no audio stream"
        return result
    try:
        short_levels, _ = extract_audio(reference, wav)
        match = find_trim(levels, short_levels)
        if match is None:
            result["error"] = "no usable envelope correlation"
        else:
            match["start"] += clip.audio_start
            match["end"] = match["start"] + match["duration"]
            result.update(match)
    except ProbeError as error:
        result["error"] = str(error)
    finally:
        wav.unlink(missing_ok=True)
    return result


def sound_classifier(binary, temporary):
    if binary is None:
        source = Path(__file__).with_name("moments_sound_probe.swift").resolve()
        binary = temporary / "classify"
        run_command("Swift collector compilation", [
            "xcrun", "swiftc", "-module-cache-path", str(temporary / "modules"),
            "-o", str(binary), str(source),
        ], timeout=90)
    labels = read_json("SoundAnalysis label query", [str(binary)], timeout=15)
    if not isinstance(labels, list) or not labels or not all(isinstance(label, str) for label in labels):
        raise ProbeError("SoundAnalysis returned an invalid label vocabulary")
    return binary, sorted(labels)


def classify(binary, wav, interest, noise):
    windows = read_json("SoundAnalysis classification", [
        str(binary), str(wav), *interest, *noise,
    ], timeout=100)
    if not isinstance(windows, list):
        raise ProbeError("SoundAnalysis returned invalid windows")
    requested = set(interest + noise)
    for window in windows:
        if not isinstance(window, dict):
            raise ProbeError("SoundAnalysis returned an invalid window")
        labels = window.get("labels")
        start = number(window.get("start"))
        duration = number(window.get("duration"))
        if (start is None or start < 0 or duration is None or duration <= 0
                or not isinstance(labels, dict) or not labels.keys() <= requested
                or any(not isinstance(value, (int, float)) or not 0 <= value <= 1
                       for value in labels.values())):
            raise ProbeError("SoundAnalysis returned an invalid window")
        window["start"], window["duration"] = start, duration
    if not windows:
        raise ProbeError("SoundAnalysis returned no complete windows")
    return windows


def envelope_windows(frames):
    # The classifier uses full 1 s windows with 0.5 s overlap. Use the
    # same grid for the two envelope baselines if classification fails.
    if frames < RATE:
        return [{"start": 0, "duration": frames / RATE, "labels": {}}]
    return [{"start": start / RATE, "duration": 1, "labels": {}}
            for start in range(0, frames - RATE + 1, RATE // 2)]


def score_windows(clip, levels, windows, interest, noise):
    scores = []
    for window in windows:
        midpoint = window["start"] + window["duration"] / 2
        at = min(len(levels) - 1, round(midpoint * BINS_PER_SECOND))
        level = median(levels[max(0, at - 2):at + 3])
        floor = median(levels[max(0, at - 100):at + 101])
        novelty = max(0, min(1, (level - floor) / 12))
        labels = window["labels"]
        positive = max(interest, key=lambda label: labels.get(label, 0), default=None)
        negative = max(noise, key=lambda label: labels.get(label, 0), default=None)
        good = labels.get(positive, 0)
        bad = labels.get(negative, 0)
        scores.append({
            "sourceSecond": midpoint + clip.audio_start,
            "level": level,
            "novelty": novelty,
            "combined": max(0, 0.65 * good + 0.35 * novelty - 0.5 * bad),
            "interestLabel": positive if good else None,
            "interestConfidence": good,
            "noiseLabel": negative if bad else None,
            "noiseConfidence": bad,
        })
    return scores


def compare(scores, baseline, duration, trims):
    selected = []
    limit = 3 + int(duration / 20)
    for sample in sorted(scores, key=lambda row: row[baseline], reverse=True):
        time = sample["sourceSecond"]
        if len(selected) >= limit or sample[baseline] < BASELINES[baseline]:
            break
        if not 0 <= time <= duration or any(abs(time - row["sourceSecond"]) < 8 for row in selected):
            continue
        reasons = {"level": ["loudness"], "novelty": ["loudness novelty"]}.get(baseline)
        if baseline == "combined":
            reasons = [sample["interestLabel"]] if sample["interestLabel"] else []
            if sample["novelty"] > 0:
                reasons.append("loudness novelty")
        suggestion = {
            "rank": len(selected) + 1,
            "sourceSecond": time,
            "start": max(0, time - 2),
            "end": min(duration, time + 3),
            "score": round(sample[baseline], 3),
            "reasons": reasons,
        }
        if baseline == "combined":
            suggestion.update(
                novelty=round(sample["novelty"], 3),
                interestConfidence=round(sample["interestConfidence"], 3),
                noiseLabel=sample["noiseLabel"],
                noiseConfidence=round(sample["noiseConfidence"], 3),
            )
        selected.append(suggestion)

    overlaps = []
    for trim in trims:
        if not trim.get("reliable"):
            continue
        ranks = []
        for row in selected:
            overlap = max(0, min(row["end"], trim["end"]) - max(row["start"], trim["start"]))
            if overlap >= (row["end"] - row["start"]) / 2:
                ranks.append(row["rank"])
        overlaps.append({
            "referenceId": trim["referenceId"],
            "firstOverlappingRank": ranks[0] if ranks else None,
            "overlappingRanks": ranks,
        })
    return {
        "count": len(selected),
        "perMinute": round(len(selected) * 60 / duration, 2),
        "trimOverlaps": overlaps,
        "suggestions": selected,
    }


def measure_clip(clip, references, binary, interest, noise, temporary):
    result = {
        "id": clip.id, "seconds": clip.seconds, "windows": 0,
        "trims": [{"referenceId": ref.id} for ref in references], "comparisons": {},
    }
    if clip.track is None:
        result.update(status="skipped", error="no audio stream")
        return result

    wav = temporary / "primary.wav"
    windows = None
    try:
        levels, frames = extract_audio(clip, wav)
        if binary is not None:
            try:
                windows = classify(binary, wav, interest, noise)
            except ProbeError as error:
                result["classifierError"] = str(error)
    except ProbeError as error:
        result.update(status="skipped", error=str(error))
        return result
    finally:
        wav.unlink(missing_ok=True)

    result["trims"] = [measure_trim(clip, ref, levels, temporary / "reference.wav") for ref in references]
    classified = windows is not None
    result["status"] = "classified" if classified else "envelope-only"
    if classified:
        result["windows"] = len(windows)
    scores = score_windows(clip, levels, windows if classified else envelope_windows(frames), interest, noise)
    if classified:
        result["maxInterest"] = round(max(row["interestConfidence"] for row in scores), 3)
        result["maxNoise"] = round(max(row["noiseConfidence"] for row in scores), 3)
    for baseline in BASELINES:
        if baseline != "combined" or classified:
            result["comparisons"][baseline] = compare(scores, baseline, clip.seconds, result["trims"])
    return result


def summarize(clips, results):
    summary = {
        "inventoryClips": len(clips),
        "inventoryMinutes": round(sum(clip.seconds for clip in clips) / 60, 2),
        "sampledClips": len(results),
        "sampledMinutes": round(sum(row["seconds"] for row in results) / 60, 2),
        "skippedClips": sum(row["status"] == "skipped" for row in results),
        "classifierWindows": sum(row["windows"] for row in results),
        "trimCandidates": sum(len(row["trims"]) for row in results),
        "reliableTrimMatches": sum(trim.get("reliable", False) for row in results for trim in row["trims"]),
        "baselines": {},
    }
    for baseline in BASELINES:
        overlaps = [overlap for row in results if baseline in row["comparisons"]
                    for overlap in row["comparisons"][baseline]["trimOverlaps"]]
        summary["baselines"][baseline] = {
            "trimHits": sum(overlap["firstOverlappingRank"] is not None for overlap in overlaps),
            "evaluatedTrims": len(overlaps),
        }
    return summary


def measure_folder(args):
    clips, entries = inventory(args.folder.absolute(), args.include_filenames)
    subjects, references = sample(clips)
    collector = {"knownLabels": [], "interestLabels": [], "noiseLabels": []}
    results = []
    if subjects:
        with TemporaryDirectory(prefix="lutty-moments-") as directory:
            temporary = Path(directory).resolve()
            binary = None
            interest = noise = ()
            if any(clip.track is not None for clip in subjects):
                try:
                    supplied = args.sound_probe.absolute() if args.sound_probe else None
                    binary, labels = sound_classifier(supplied, temporary)
                    interest = tuple(label for label in INTEREST if label in labels)
                    noise = tuple(label for label in NOISE if label in labels)
                    collector.update(knownLabels=labels, interestLabels=interest, noiseLabels=noise)
                    if not interest or not noise:
                        binary = None
                        collector["error"] = "SoundAnalysis lacks interest or noise labels for the combined baseline"
                except ProbeError as error:
                    collector["error"] = str(error)
            results = [
                measure_clip(clip, references.get(clip.id, []), binary, interest, noise, temporary)
                for clip in subjects
            ]
    return {"summary": summarize(clips, results), "inventory": entries,
            "classifier": collector, "results": results}


def interrupted(_signum, _frame):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""Reads top-level MOV, MP4, M4V, MKV, WebM, AVI, MTS, M2TS and MXF files.
Samples the six longest videos plus the longest source in each capture-second
group with a candidate trim over one second shorter. Reports Stage 0 loudness,
novelty and combined baselines. A trim hit covers half of a suggestion or more.
Requires ffprobe and ffmpeg on PATH, plus macOS CLT for the SoundAnalysis collector.

Examples:
  python3 Scripts/moments_probe.py /path/to/clips --output -
  python3 Scripts/moments_probe.py /path/to/clips --output private.json --include-filenames
""",
    )
    parser.add_argument("folder", type=Path, help="Folder containing video clips.")
    parser.add_argument("--output", required=True, help="New private JSON file, or - for stdout.")
    parser.add_argument("--include-filenames", action="store_true",
                        help="Include input basenames in a private JSON file.")
    parser.add_argument("--sound-probe", type=Path,
                        help="Use an existing compiled SoundAnalysis collector.")
    args = parser.parse_args()
    if args.output == "-" and args.include_filenames:
        parser.error("--include-filenames requires a private output file")
    if args.output != "-" and os.path.lexists(args.output):
        parser.error("--output must be a new file")
    if not args.folder.is_dir():
        parser.error("folder must be a readable directory")
    if not all(shutil.which(tool) for tool in ("ffmpeg", "ffprobe")):
        parser.error("ffmpeg and ffprobe must be available on PATH")

    signal.signal(signal.SIGTERM, interrupted)
    try:
        payload = json.dumps(measure_folder(args), indent=2, allow_nan=False) + "\n"
        if args.output == "-":
            sys.stdout.write(payload)
        else:
            # Exclusive creation also rejects hard links and symlinks to inputs.
            descriptor = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as output:
                output.write(payload)
    except KeyboardInterrupt:
        print("Moments probe interrupted.", file=sys.stderr)
        return 130
    except OSError:
        print("Moments probe could not read the folder or write the report.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
