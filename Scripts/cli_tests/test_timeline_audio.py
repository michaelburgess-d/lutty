"""Transport, NLE timeline, speed ramps/conform, moments, and audio editing/matching scenarios."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from uuid import uuid4

from .fixtures import write_solid_png
from .harness import CHART, CLI, PHOTO, SAMPLES, digest, scenario, setup


@scenario(name="transport", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("transport",))
def transport(cli, root):
    setup(cli)
    assert cli.call("transport", "status")["fps"] == 24
    assert abs(cli.call("transport", "seek", 1.75)["time"] - 1.75) < 0.05
    png = root / "scrub.png"
    assert abs(cli.call("transport", "scrub", 2, png)["time"] - 2) < 0.05
    assert png.is_file()
    assert abs(cli.call("transport", "step", -1)["time"] - (2 - 1 / 24)) < 0.003
    for rate in (0.1, 0.33, 1, 1.5, 2, 3):
        cli.call("transport", "seek", 0.25)
        cli.call("transport", "speed", rate)
        playback = cli.call("transport", "play", "--seconds", 0.8 if rate == 0.1 else 0.35)
        assert playback["speed"] == rate and playback["muted"] == (rate != 1)
        times = playback["times"]
        assert len(times) >= 2 and times[-1] > times[0] and times == sorted(times), playback
    assert cli.call("transport", "pause")["playing"] is False


@scenario(name="nle_timeline", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline",))
def nle_timeline(cli, root):
    still = root / "nle-still.png"
    clip = root / "nle-clip.mov"
    write_solid_png(still, 64, 36, (50, 120, 190))
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=30:duration=1.2",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.2",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(clip),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", str(still), str(clip))

    # 1. Unedited still: virtual 5.0 s bar, no effects, video lane only.
    cli.call("media", "select", str(still))
    before_ws = cli.workspace.read_text()
    still_snap = cli.call("timeline", "inspect")
    assert still_snap["schemaVersion"] == 1, still_snap
    assert still_snap["version"] >= 1, still_snap
    assert abs(still_snap["totalDuration"] - 5.0) < 1e-6, still_snap
    assert still_snap["capabilities"]["canSplit"] is False, still_snap
    assert still_snap["effects"] == [], still_snap
    assert still_snap["transitions"] == [], still_snap
    assert [lane["kind"] for lane in still_snap["lanes"]] == ["video"], still_snap
    assert cli.workspace.read_text() == before_ws
    assert cli.call("history", "list")["undo"] == []

    # 2. Unedited video: no effects, video + audio lanes only (no moments/overlays/keyframes).
    cli.call("media", "select", str(clip))
    video_snap = cli.call("timeline", "inspect")
    assert video_snap["totalDuration"] > 1.0, video_snap
    assert video_snap["capabilities"]["canSplit"] is True, video_snap
    assert video_snap["effects"] == [], video_snap
    assert video_snap["transitions"] == [], video_snap
    assert [lane["kind"] for lane in video_snap["lanes"]] == ["video", "audio"], video_snap
    assert len(video_snap["segments"]) == 1 and video_snap["segments"][0]["effects"] == [], video_snap

    # --file targets the still without changing selection or adding undo history.
    via_file = cli.call("timeline", "inspect", "--file", str(still))
    assert [lane["kind"] for lane in via_file["lanes"]] == ["video"], via_file
    assert cli.call("history", "list")["undo"] == []

    # Retouch applies to stills: add a retouch spot on the still and verify active-only badge.
    cli.call("picture", "retouch", "add", "--file", str(still), "--x", "0.5", "--y", "0.5", "--radius", "0.05", "--source-x", "0.3", "--source-y", "0.5")
    still_retouched = cli.call("timeline", "inspect", "--file", str(still))
    assert [badge["category"] for badge in still_retouched["effects"]] == ["retouch"], still_retouched["effects"]

    # 3. Apply edits across video NLE categories and conditional lanes.
    cli.call("timeline", "split", "0.6")
    cli.call("timeline", "speed", "0", "2")
    cli.call("timeline", "freeze", "0.1", "--duration", "0.25")
    cli.call("look", "select", "warm")
    cli.call("picture", "set", json.dumps({"exposure": 0.4}))
    cli.call("edit", "recipe", json.dumps({
        "picture": {
            "depth": {
                "blur": {
                    "amount": 0.45,
                    "keyframes": [
                        {"sourceTime": 0.2, "focusDepth": 0.3},
                        {"sourceTime": 0.9, "focusDepth": 0.7},
                    ],
                }
            }
        }
    }))
    cli.call("picture", "stabilize", "--mode", "smooth", "--strength", "0.5")
    cli.call("text", "add", "--content", "Scene 1", "--start", "0.1", "--end", "0.8")
    cli.call("audio", "set", json.dumps({"voiceMode": "isolate", "noiseReduction": 0.35, "normalizeLoudness": True}))
    cli.call("media", "moments", "add", "0.5", "--start", "0.4", "--end", "0.7", "--label", "Peak")

    hist_before = len(cli.call("history", "list")["undo"])
    edited_snap = cli.call("timeline", "inspect")
    assert len(cli.call("history", "list")["undo"]) == hist_before

    lane_kinds = [lane["kind"] for lane in edited_snap["lanes"]]
    assert lane_kinds == ["moments", "overlays", "keyframes", "video", "audio"], lane_kinds
    assert len(edited_snap["transitions"]) >= 2, edited_snap["transitions"]
    assert all(tr["kind"] == "cut" for tr in edited_snap["transitions"]), edited_snap["transitions"]

    effect_categories = {badge["category"] for badge in edited_snap["effects"]}
    for expected in ("style", "colour", "depth", "stabilise", "retime", "audio"):
        assert expected in effect_categories, (expected, effect_categories, edited_snap["effects"])

    kf_lane = next(lane for lane in edited_snap["lanes"] if lane["kind"] == "keyframes")
    # Source 0.2s sits at the 0.1s freeze boundary (holding 0.25s), so timeMap projects it to both
    # edited 0.1s and 0.35s, plus source 0.9s -> edited 0.85s (matching WorkspaceDepth).
    kf_times = [item["overlay"]["_0"]["anchorTime"] for item in kf_lane["items"]]
    assert len(kf_times) == 3, kf_lane
    assert abs(kf_times[0] - 0.1) < 0.05 and abs(kf_times[1] - 0.35) < 0.05 and abs(kf_times[2] - 0.85) < 0.05, kf_times

    # 4. Byte-for-byte JSON determinism across repeated `timeline inspect` invocations.
    edited_snap_again = cli.call("timeline", "inspect")
    assert json.dumps(edited_snap, sort_keys=True) == json.dumps(edited_snap_again, sort_keys=True)

    # 5. Timed video retouch operations overlap only matching segments.
    cli.call(
        "picture", "retouch", "add-brush",
        "--tool", "dodge", "--points", "[[0.5,0.5]]",
        "--start", "0.0", "--end", "0.25",
    )
    retouch_video_snap = cli.call("timeline", "inspect")
    assert any(b["category"] == "retouch" for b in retouch_video_snap["segments"][0]["effects"]), retouch_video_snap["segments"]
    assert not any(b["category"] == "retouch" for b in retouch_video_snap["segments"][-1]["effects"]), retouch_video_snap["segments"]

    # 6. audio.removed suppresses all other audio badges.
    cli.call("audio", "set", json.dumps({"removed": True, "muted": True, "voiceMode": "isolate", "noiseReduction": 0.4, "normalizeLoudness": True}))
    removed_audio_snap = cli.call("timeline", "inspect")
    audio_lane = next(lane for lane in removed_audio_snap["lanes"] if lane["kind"] == "audio")
    audio_badges = audio_lane["items"][0]["audio"]["_0"]["effects"]
    assert [b["id"] for b in audio_badges] == ["audio.removed"], audio_badges

    # 7. Speed ramp (`timeline ramp`) and gap (`timeline delete --keep-gap`).
    cli.call("timeline", "reset")
    cli.call("timeline", "split", "0.6")
    segs_after_split = cli.call("timeline", "list")["segments"]
    cli.call("timeline", "ramp", "0", "--preset", "ease-in")
    cli.call("timeline", "delete", segs_after_split[1]["id"], "--keep-gap")
    ramp_gap_snap = cli.call("timeline", "inspect")
    assert ramp_gap_snap["segments"][0]["speedSummary"]["kind"] == "ramp", ramp_gap_snap["segments"]
    assert len(ramp_gap_snap["segments"][0]["speedSummary"]["rampPoints"]) >= 2, ramp_gap_snap["segments"]
    assert ramp_gap_snap["segments"][1]["kind"] == "gap", ramp_gap_snap["segments"]

    # 8. High-FPS conformed clip resolves conformed frameRate in `timeline inspect`.
    hfr_clip = root / "nle-hfr-60.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=60:duration=1.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(hfr_clip),
        ],
        check=True,
    )
    cli.call("media", "add", str(hfr_clip))
    cli.call("media", "select", str(hfr_clip))
    cli.call("timeline", "conform", "--fps", "30")
    conformed_snap = cli.call("timeline", "inspect")
    assert abs(conformed_snap["frameRate"] - 30.0) < 0.05, conformed_snap
    assert conformed_snap["segments"][0]["speedSummary"]["kind"] == "conformed", conformed_snap["segments"]

    # 9. Error handling: missing workspace item, deleted video/still on disk, and corrupted still file -> E_MEDIA.
    cli.call("timeline", "inspect", "--file", str(root / "not-in-workspace.mov"), expected=("E_MEDIA", 1))

    corrupt_still = root / "corrupt-still.png"
    corrupt_still.write_bytes(b"not-a-valid-png")
    deleted_still = root / "deleted-still.png"
    write_solid_png(deleted_still, 64, 36, (50, 120, 190))
    deleted_video = root / "deleted-video.mov"
    deleted_video.write_bytes(clip.read_bytes())
    cli.call("media", "add", str(corrupt_still), str(deleted_still), str(deleted_video))
    deleted_still.unlink()
    deleted_video.unlink()

    cli.call("timeline", "inspect", "--file", str(corrupt_still), expected=("E_MEDIA", 1))
    cli.call("timeline", "inspect", "--file", str(deleted_still), expected=("E_MEDIA", 1))
    cli.call("timeline", "inspect", "--file", str(deleted_video), expected=("E_MEDIA", 1))

    # 10. Wave 3 (UX-080, UX-087, UX-243): `timeline trim`, `timeline remove-cut`, `timeline close-gap`, undo/redo,
    #     and `view layout` `timelineHeightClass`.
    cli.call("media", "select", str(clip))
    cli.call("timeline", "reset")
    compact_layout = cli.call("view", "layout", "--width", 840, "--height", 700)
    standard_layout = cli.call("view", "layout", "--width", 840, "--height", 860)
    assert compact_layout["timelineHeightClass"] == "compact", compact_layout
    assert standard_layout["timelineHeightClass"] == "standard", standard_layout

    cli.call("timeline", "split", "0.6")
    split_segs = cli.call("timeline", "list")["segments"]
    assert len(split_segs) == 2, split_segs

    # Interior roll via `timeline trim` + undo/redo.
    rolled = cli.call("timeline", "trim", "0", "--edge", "trailing", "--delta", "0.2")
    assert rolled["trimKind"] == "interiorRoll", rolled
    assert abs(rolled["segments"][0]["end"] - 0.8) < 0.05, rolled
    assert abs(rolled["duration"] - 1.2) < 0.05, rolled
    cli.call("history", "undo")
    undone_roll = cli.call("timeline", "list")
    assert abs(undone_roll["segments"][0]["end"] - 0.6) < 0.05, undone_roll
    cli.call("history", "redo")
    redone_roll = cli.call("timeline", "list")
    assert abs(redone_roll["segments"][0]["end"] - 0.8) < 0.05, redone_roll

    # Head trim via `timeline trim` + undo.
    head_trimmed = cli.call("timeline", "trim", "0", "--edge", "leading", "--delta", "0.2")
    assert head_trimmed["trimKind"] == "headTrim", head_trimmed
    assert abs(head_trimmed["duration"] - 1.0) < 0.05, head_trimmed
    cli.call("history", "undo")
    assert abs(cli.call("timeline", "list")["duration"] - 1.2) < 0.05

    # Cut healing via `timeline remove-cut` using `timeline inspect` join ID + undo.
    snap_before_heal = cli.call("timeline", "inspect")
    join_id = snap_before_heal["transitions"][0]["id"]
    healed = cli.call("timeline", "remove-cut", join_id)
    assert len(healed["segments"]) == 1, healed
    assert healed["survivingID"] == healed["segments"][0]["id"], healed
    assert abs(healed["duration"] - 1.2) < 0.05, healed
    cli.call("history", "undo")
    assert len(cli.call("timeline", "list")["segments"]) == 2

    # Retained gap + `timeline close-gap` + undo.
    segs_for_gap = cli.call("timeline", "list")["segments"]
    cli.call("timeline", "delete", segs_for_gap[0]["id"], "--keep-gap")
    gapped_segs = cli.call("timeline", "list")["segments"]
    gap_seg = next(seg for seg in gapped_segs if seg["isGap"])
    closed = cli.call("timeline", "close-gap", gap_seg["id"])
    assert closed["closedGapID"] == gap_seg["id"], closed
    assert all(not seg["isGap"] for seg in closed["segments"]), closed
    assert closed["duration"] < 1.0, closed
    cli.call("history", "undo")
    assert any(seg["isGap"] for seg in cli.call("timeline", "list")["segments"])

    # 11. Plan 140 Stage 1: per-shot volume (`timeline volume`), errors, remove-cut notice, undo, and exported levels.
    vol_clip = root / "shot-volume-tone.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=0x304050:s=64x36:r=30:d=1.2",
            "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000:duration=1.2",
            "-filter_complex", "[1:a]volume=-18dB,aformat=channel_layouts=stereo[a]",
            "-map", "0:v", "-map", "[a]",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k", "-shortest", str(vol_clip),
        ],
        check=True,
    )
    cli.call("media", "add", str(vol_clip))
    cli.call("media", "select", str(vol_clip))
    cli.call("timeline", "split", "0.6")
    vol_segs = cli.call("timeline", "list")["segments"]
    assert len(vol_segs) == 2 and all(seg["gainDB"] == 0 for seg in vol_segs), vol_segs

    # Set by index (+6 dB) and verify history label and no-op behavior.
    vol_set0 = cli.call("timeline", "volume", "0", "6")
    assert vol_set0["segments"][0]["gainDB"] == 6 and vol_set0["segments"][1]["gainDB"] == 0, vol_set0
    assert cli.call("history", "list")["undo"][0]["label"] == "Set Shot Volume"
    before_noop = digest(cli.workspace)
    hist_noop = len(cli.call("history", "list")["undo"])
    cli.call("timeline", "volume", "0", "6")
    assert digest(cli.workspace) == before_noop and len(cli.call("history", "list")["undo"]) == hist_noop

    # Set by ID with negative argument (-6 dB) and verify `timeline inspect` reports shot volume spans.
    seg1_id = vol_segs[1]["id"]
    vol_set1 = cli.call("timeline", "volume", seg1_id, "-6")
    assert vol_set1["segments"][0]["gainDB"] == 6 and vol_set1["segments"][1]["gainDB"] == -6, vol_set1
    vol_inspect = cli.call("timeline", "inspect")
    vol_audio = next(lane for lane in vol_inspect["lanes"] if lane["kind"] == "audio")["items"][0]["audio"]["_0"]
    assert [(s["shotID"], s["gainDB"]) for s in vol_audio["shotVolumes"]] == [
        (vol_segs[0]["id"], 6), (vol_segs[1]["id"], -6)
    ] and vol_audio["gainEnvelope"] == [], vol_audio

    # Export and verify measured audio levels differ by ~12 dB between shot 0 (+6 dB) and shot 1 (-6 dB).
    vol_out = root / "shot-volume-out"
    vol_export = cli.call("export", "run", vol_out, "--preset", "custom")
    assert vol_export["failures"] == 0, vol_export
    exported_vol = Path(vol_export["jobs"][0]["output"])
    assert exported_vol.is_file()

    def measure_mean_db(path: Path, start: float, duration: float) -> float:
        proc = subprocess.run(
            [
                "ffmpeg", "-hide_banner", "-ss", f"{start:.2f}", "-t", f"{duration:.2f}",
                "-i", str(path), "-af", "volumedetect", "-f", "null", "-",
            ],
            capture_output=True, text=True, check=True, timeout=30,
        )
        match = re.search(r"mean_volume:\s*(-?\d+(?:\.\d+)?)\s*dB", proc.stderr)
        assert match, proc.stderr
        return float(match.group(1))

    shot0_db = measure_mean_db(exported_vol, 0.10, 0.40)
    shot1_db = measure_mean_db(exported_vol, 0.70, 0.40)
    assert 10.0 <= (shot0_db - shot1_db) <= 14.0, (shot0_db, shot1_db)

    # Remove Cut between shots with differing volumes keeps left shot's volume and reports keptGainDB + message.
    healed_vol = cli.call("timeline", "remove-cut", "0")
    assert healed_vol["keptGainDB"] == 6, healed_vol
    assert "+6.0 dB" in healed_vol["message"], healed_vol
    assert len(healed_vol["segments"]) == 1 and healed_vol["segments"][0]["gainDB"] == 6, healed_vol
    cli.call("history", "undo", "--scope", "timeline")
    restored_vol = cli.call("timeline", "list")["segments"]
    assert [seg["gainDB"] for seg in restored_vol] == [6, -6], restored_vol

    # Out-of-range, non-numeric, unknown index, freeze frame, gap, and Silent shot fail with E_USAGE and change nothing.
    before_bad = digest(cli.workspace)
    for bad_args in (("0", "25"), ("0", "-30"), ("0", "abc"), ("9", "2"), ("all", "13")):
        cli.call("timeline", "volume", *bad_args, expected=("E_USAGE", 2))
    assert digest(cli.workspace) == before_bad

    frozen_vol = cli.call("timeline", "freeze", "0.2", "--duration", "0.2")
    before_freeze_err = digest(cli.workspace)
    cli.call("timeline", "volume", frozen_vol["freezeID"], "2", expected=("E_USAGE", 2))
    assert digest(cli.workspace) == before_freeze_err
    cli.call("history", "undo", "--scope", "timeline")

    cli.call("timeline", "delete", seg1_id, "--keep-gap")
    gap_vol_seg = next(seg for seg in cli.call("timeline", "list")["segments"] if seg["isGap"])
    assert gap_vol_seg["gainDB"] == 0, gap_vol_seg
    before_gap_err = digest(cli.workspace)
    cli.call("timeline", "volume", gap_vol_seg["id"], "2", expected=("E_USAGE", 2))
    assert digest(cli.workspace) == before_gap_err
    cli.call("history", "undo", "--scope", "timeline")

    # Silent shot keeps stored gainDB, rejects direct volume edit, is skipped by `all -3`, and reset by `all 0`.
    cli.call("timeline", "speed", "1", "1", "--pitch", "mute")
    muted_segs = cli.call("timeline", "list")["segments"]
    assert muted_segs[1]["audioMode"] == "mute" and muted_segs[1]["gainDB"] == -6, muted_segs
    before_mute_err = digest(cli.workspace)
    silent_err = cli.call("timeline", "volume", "1", "3", expected=("E_USAGE", 2))
    assert "Silent" in silent_err and "Keep Pitch" in silent_err and "Change Pitch" in silent_err, silent_err
    assert digest(cli.workspace) == before_mute_err

    all_neg = cli.call("timeline", "volume", "all", "-3")
    assert [seg["gainDB"] for seg in all_neg["segments"]] == [-3, -6], all_neg
    assert cli.call("history", "list")["undo"][0]["label"] == "Set Volume of All Shots"

    reset_one = cli.call("timeline", "volume", "0", "0")
    assert [seg["gainDB"] for seg in reset_one["segments"]] == [0, -6], reset_one
    assert cli.call("history", "list")["undo"][0]["label"] == "Reset Shot Volume"

    reset_all = cli.call("timeline", "volume", "all", "0")
    assert [seg["gainDB"] for seg in reset_all["segments"]] == [0, 0], reset_all
    assert cli.call("history", "list")["undo"][0]["label"] == "Reset All Shot Volumes"

    cli.call("history", "undo", "--scope", "timeline")
    assert [seg["gainDB"] for seg in cli.call("timeline", "list")["segments"]] == [0, -6]
    cli.call("history", "redo")
    assert [seg["gainDB"] for seg in cli.call("timeline", "list")["segments"]] == [0, 0]

    # 12. Plan 21 step 2: `timeline level-dialogue` (--dry-run, apply, peak limit, non-speech untouched, idempotence, undo).
    # FFmpeg makes mono 3 dB quieter as stereo, so the burst that leaves the last shot no headroom goes over 1.
    speech_expr = "(0.5*sin(2*PI*550*t)+0.35*sin(2*PI*1100*t)+0.15*sin(2*PI*1800*t))*(0.05+0.475*(1-cos(2*PI*4*t)))"
    dialogue_expr = (
        f"lt(t,1.2)*0.12*{speech_expr}"
        f"+gte(t,1.2)*lt(t,2.4)*0.30*{speech_expr}"
        f"+gte(t,2.4)*lt(t,3.6)*0.45*{speech_expr}"
        f"+gte(t,3.6)*lt(t,4.8)*0.15*sin(2*PI*1000*t)"
        f"+gte(t,4.8)*(0.12*{speech_expr}+between(t,5.30,5.302)*1.1*sin(2*PI*8000*t))"
    )
    dialogue_clip = root / "dialogue-level.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=0x304050:s=64x36:r=30:d=6.0",
            "-f", "lavfi", "-i", f"aevalsrc='{dialogue_expr}':s=48000:d=6.0",
            "-filter_complex", "[1:a]aformat=channel_layouts=stereo[a]",
            "-map", "0:v", "-map", "[a]",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k", "-shortest", str(dialogue_clip),
        ],
        check=True,
        timeout=30,
    )
    cli.call("media", "add", str(dialogue_clip))
    cli.call("media", "select", str(dialogue_clip))
    for split_t in ("1.2", "2.4", "3.6", "4.8"):
        cli.call("timeline", "split", split_t)
    dlg_segs = cli.call("timeline", "list")["segments"]
    assert len(dlg_segs) == 5 and all(seg["gainDB"] == 0 for seg in dlg_segs), dlg_segs

    # Dry run reports per-shot suggestions without mutating the workspace or history.
    lock_path = Path(str(cli.workspace) + ".lock")
    lock_path.unlink(missing_ok=True)
    before_dry = digest(cli.workspace)
    hist_before_dry = len(cli.call("history", "list")["undo"])
    dry_level = cli.call("timeline", "level-dialogue", "--dry-run")
    assert not lock_path.exists()
    assert digest(cli.workspace) == before_dry
    assert len(cli.call("history", "list")["undo"]) == hist_before_dry
    assert dry_level["dryRun"] is True and dry_level["applied"] is False and dry_level["changed"] is True, dry_level
    assert len(dry_level["shots"]) == 5 and dry_level["speechShotCount"] == 4, dry_level
    dry_shots = dry_level["shots"]
    assert dry_shots[0]["hasClearSpeech"] and dry_shots[0]["suggestedGainDB"] > 1.0, dry_shots[0]
    assert dry_shots[2]["hasClearSpeech"] and dry_shots[2]["suggestedGainDB"] < -1.0, dry_shots[2]
    assert abs(dry_shots[0]["speechLUFSAfter"] - dry_shots[2]["speechLUFSAfter"]) <= 0.5, (dry_shots[0], dry_shots[2])
    assert not dry_shots[3]["hasClearSpeech"] and not dry_shots[3]["changed"], dry_shots[3]
    assert dry_shots[3]["suggestedGainDB"] == 0 and dry_shots[3]["reason"] == "noClearSpeech", dry_shots[3]
    assert dry_shots[4]["hasClearSpeech"] and "heldBackByPeakLimit" in dry_shots[4]["flags"], dry_shots[4]
    assert dry_shots[4]["suggestedGainDB"] < dry_shots[0]["suggestedGainDB"], (dry_shots[4], dry_shots[0])
    assert dry_shots[4]["truePeakAfterDBTP"] <= -1.0 + 1e-6, dry_shots[4]

    # Apply sets shot volumes in one undo step labelled "Level Dialogue".
    applied_level = cli.call("timeline", "level-dialogue")
    assert applied_level["dryRun"] is False and applied_level["applied"] is True and applied_level["changed"] is True, applied_level
    assert applied_level["message"].startswith("Levelled "), applied_level
    assert cli.call("history", "list")["undo"][0]["label"] == "Level Dialogue"
    assert [seg["gainDB"] for seg in applied_level["segments"]] == [s["suggestedGainDB"] for s in applied_level["shots"]], applied_level
    assert applied_level["segments"][3]["gainDB"] == 0, applied_level["segments"][3]

    # Running a second time changes nothing and adds no undo step.
    after_apply = digest(cli.workspace)
    hist_after_apply = len(cli.call("history", "list")["undo"])
    second_level = cli.call("timeline", "level-dialogue")
    assert second_level["applied"] is False and second_level["changed"] is False and second_level["changedCount"] == 0, second_level
    assert second_level["message"], second_level
    assert digest(cli.workspace) == after_apply
    assert len(cli.call("history", "list")["undo"]) == hist_after_apply

    # One timeline undo restores all 5 shots to 0 dB.
    cli.call("history", "undo", "--scope", "timeline")
    assert [seg["gainDB"] for seg in cli.call("timeline", "list")["segments"]] == [0, 0, 0, 0, 0]

    # Replacing the first shot's quiet words with the third shot's loud ones is what gets measured, here and in
    # Match Audio, though the clip was measured and cached before.
    loud_take = root / "dialogue-take.wav"
    subprocess.run(
        ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", "-ss", "2.4", "-t", "1.2", "-i", str(dialogue_clip),
         "-vn", "-c:a", "pcm_s24le", str(loud_take)],
        check=True, timeout=30,
    )
    old_words = cli.call("audio", "profile", "--file", str(dialogue_clip))["items"][0]["profile"]
    cli.call("audio", "replace", "set", "--file", str(dialogue_clip), "--start", "0", "--end", "1.2",
             "--source", str(loud_take))
    new_words = cli.call("audio", "profile", "--file", str(dialogue_clip))["items"][0]
    assert not new_words["cacheHit"], new_words
    assert new_words["profile"]["integratedLUFS"] > old_words["integratedLUFS"] + 0.5, (old_words, new_words)
    replaced_shots = cli.call("timeline", "level-dialogue")["shots"]
    assert abs(replaced_shots[0]["speechLUFSBefore"] - dry_shots[2]["speechLUFSBefore"]) < 0.5, (replaced_shots[0], dry_shots[2])
    assert replaced_shots[1]["speechLUFSBefore"] == dry_shots[1]["speechLUFSBefore"], (replaced_shots[1], dry_shots[1])
    # The volumes it set are heard on the new words, so a second run finds nothing to do.
    assert cli.call("timeline", "level-dialogue", "--dry-run")["changed"] is False
    cli.call("history", "undo")
    cli.call("history", "undo")
    assert cli.call("audio", "replace", "list", "--file", str(dialogue_clip))["replacements"] == []

    # Letting a shot's sound run over a cut never changes what its neighbour is levelled to.
    expected_gains = [shot["suggestedGainDB"] for shot in dry_shots]
    for split in ("-0.6", "0.6"):
        for cut in ("0", "2"):
            cli.call("timeline", "audio-split", "set", cut, split)
        overlapped = cli.call("timeline", "level-dialogue", "--dry-run")["shots"]
        assert [shot["suggestedGainDB"] for shot in overlapped] == expected_gains, (split, overlapped, expected_gains)


@scenario(name="speed_ramps_conform", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline",))
def speed_ramps_conform(cli, root):
    clip30 = root / "clip30.mov"
    clip120 = root / "clip120.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=0x4080c0:s=64x36:r=30:d=1",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(clip30),
        ],
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=0xc06040:s=64x36:r=120:d=0.5",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip120),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", clip30, clip120)
    cli.call("media", "select", clip30)

    # Timed text overlay [0.2, 0.6]
    cli.call("text", "add", "--content", "Caption", "--start", "0.2", "--end", "0.6")
    overlays_before = cli.call("text", "list")["overlays"]
    assert len(overlays_before) == 1, overlays_before
    assert abs(overlays_before[0]["start"] - 0.2) < 0.01 and abs(overlays_before[0]["end"] - 0.6) < 0.01

    # Constant speed + pitch + method + atomic overlay retiming
    sped = cli.call("timeline", "speed", "0", "0.5", "--pitch", "varispeed", "--method", "blend", "--retime-overlays")
    assert abs(sped["duration"] - 2.0) < 0.08, sped
    seg0 = sped["segments"][0]
    assert seg0["audioMode"] == "varispeed" and seg0["slowMotionMethod"] == "blend", seg0
    overlays_after_speed = cli.call("text", "list")["overlays"]
    assert abs(overlays_after_speed[0]["start"] - 0.4) < 0.04 and abs(overlays_after_speed[0]["end"] - 1.2) < 0.04, overlays_after_speed

    # Atomic single timeline undo reverts BOTH timeline speed and remapped overlay
    cli.call("history", "undo", "--scope", "timeline")
    after_undo_tl = cli.call("timeline", "list")
    assert abs(after_undo_tl["duration"] - 1.0) < 0.08, after_undo_tl
    overlays_after_undo = cli.call("text", "list")["overlays"]
    assert abs(overlays_after_undo[0]["start"] - 0.2) < 0.02 and abs(overlays_after_undo[0]["end"] - 0.6) < 0.02, overlays_after_undo

    # Redo restores both
    cli.call("history", "redo")
    overlays_after_redo = cli.call("text", "list")["overlays"]
    assert abs(overlays_after_redo[0]["start"] - 0.4) < 0.04 and abs(overlays_after_redo[0]["end"] - 1.2) < 0.04, overlays_after_redo

    # Speed ramp preset
    ramped = cli.call("timeline", "ramp", "0", "--preset", "dip", "--pitch", "keep", "--method", "nearest", "--retime-overlays")
    assert ramped["duration"] > 2.0, ramped
    assert isinstance(ramped["segments"][0]["ramp"], list) and len(ramped["segments"][0]["ramp"]) == 4, ramped
    assert ramped["segments"][0]["rate"] < 0.9, f"Expected ramp averageRate < 0.9, got {ramped['segments'][0]}"

    # Headless ui action parity for Plan 42 timeline actions (timeline-speed, timeline-freeze, timeline-ramp, timeline-conform)
    ui_seq = cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([
            {"action": "timeline-speed", "value": {"rate": 0.5, "pitch": "varispeed", "method": "blend"}},
            {"action": "timeline-freeze", "value": {"time": 0.5, "duration": 1.0}},
            {"action": "timeline-ramp", "value": {"preset": "ease-in", "pitch": "keep"}},
        ]),
    )["state"]
    assert ui_seq["timelineDuration"] is not None and ui_seq["timelineDuration"] > 2.0, ui_seq
    assert any(entry["label"] == "Set Speed Ramp" for entry in ui_seq["history"]), ui_seq["history"]

    # Retimed target-size and MKV export run
    out_dir = root / "retimed-out"
    ts_res = cli.call(
        "export", "run", out_dir, "--preset", "custom",
        "--settings", json.dumps({"container": "mp4", "targetBytes": "350000"}),
    )
    assert ts_res["failures"] == 0, ts_res
    ts_file = Path(ts_res["jobs"][0]["output"])
    assert ts_file.is_file() and 0 < ts_file.stat().st_size <= 350_000, ts_file.stat().st_size

    mkv_res = cli.call(
        "export", "run", out_dir, "--preset", "custom",
        "--settings", json.dumps({"container": "mkv"}),
    )
    assert mkv_res["failures"] == 0, mkv_res
    mkv_file = Path(mkv_res["jobs"][0]["output"])
    assert mkv_file.is_file() and mkv_file.stat().st_size > 0

    cli.call("timeline", "reset")

    # High-FPS Conform on 120 fps clip
    cli.call("media", "select", clip120)
    ui_conform = cli.call("ui", "action", "timeline-conform", "--value", "30")["state"]
    assert abs(ui_conform["timelineDuration"] - 2.0) < 0.08, ui_conform
    conformed = cli.call("timeline", "conform", "--fps", "30")
    assert conformed["conformedFps"] == 30, conformed
    assert conformed["segments"][0]["isConformed"] is True, conformed
    assert abs(conformed["duration"] - 2.0) < 0.08, conformed
    unconformed = cli.call("timeline", "conform", "--fps", "off")
    assert unconformed["conformedFps"] is None, unconformed
    assert abs(unconformed["duration"] - 0.5) < 0.08, unconformed

    # Batch High-FPS Conform --dry-run on both clips (120 fps conforms to 2.0 s, 30 fps stays 1.0 s)
    cli.call("media", "select", clip30, clip120)
    batch_plan = cli.call("export", "batch", root / "batch-out", "--preset", "custom",
                          "--scope", "selection", "--conform-high-fps", "30", "--dry-run")
    plans_by_name = {Path(item["output"]).name: item["plan"] for item in batch_plan["details"]}
    plan30 = next(plan for name, plan in plans_by_name.items() if "clip30" in name)
    plan120 = next(plan for name, plan in plans_by_name.items() if "clip120" in name)
    assert abs(plan30["duration"] - 1.0) < 0.08, plan30
    assert abs(plan120["duration"] - 2.0) < 0.08, plan120

    # Guided Tutorial for Speed
    tut = cli.call("tutorial", "show", "speed", without_workspace=True)
    assert tut["id"] == "speed" and tut["title"] == "Slow Motion & Freeze Frames", tut


@scenario(name="manual_moments", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("moments",))
def manual_moments(cli, root):
    clip = root / "manual-moments.mp4"
    shutil.copy2(CHART, clip)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", clip)
    assert cli.call("media", "moments", "list")["moments"] == []
    before_keys = digest(cli.workspace)
    key = lambda **value: {"action": "key", "value": value}
    events = [key(key="m"), key(key="z", command=True), key(key="z", command=True, shift=True), key(key="delete")]
    keyboard = cli.call("ui", "action", "sequence", "--value", json.dumps(events))["state"]
    assert [edit["label"] for edit in keyboard["history"]] == ["Add Moment", "Dismiss Moment"]
    assert keyboard["moments"][0]["state"] == "dismissed" and "selectedMomentID" not in keyboard
    assert digest(cli.workspace) == before_keys
    moment = cli.call("media", "moments", "add", "0.75", "--start", "0.25", "--end", "1.25",
                      "--label", "Opening")["moment"]
    moment_id = moment["id"]
    assert moment["time"] == moment["sourceTime"] == 0.75
    assert moment["fragments"] == [{"start": 0.25, "end": 1.25}]
    assert (moment["state"], moment["origin"], moment["label"]) == ("kept", "user", "Opening")
    assert str(clip) not in cli.call("workspace", "status")["decisions"]
    cli.call("history", "undo", "--scope", "timeline")
    assert cli.call("media", "moments", "list")["moments"] == []
    cli.call("history", "redo")
    assert cli.call("media", "moments", "list")["moments"] == [moment]
    assert str(clip) not in cli.call("workspace", "status")["decisions"]
    before = digest(cli.workspace)
    listed = cli.call("media", "moments", "list", "--file", clip, "--state", "kept")["moments"]
    assert listed == [moment]
    assert digest(cli.workspace) == before

    cli.call("timeline", "split", "0.5")
    assert cli.call("media", "moments", "list")["moments"] == [moment]
    adjusted = cli.call("media", "moments", "set", moment_id, "--end", "1.5", "--state", "dismissed")["moment"]
    saved = cli.call("workspace", "status")
    assert str(clip) in saved["momentsByFile"] and "moments" not in saved["decisions"][str(clip)]
    assert adjusted["id"] == moment_id and adjusted["sourceEnd"] == 1.5
    assert cli.call("media", "moments", "list", "--state", "kept")["moments"] == []
    assert cli.call("media", "moments", "list", "--state", "dismissed")["moments"] == [adjusted]
    moved = clip.with_name("relinked-moments.mp4")
    clip.rename(moved)
    cli.call("workspace", "relink", clip, moved)
    assert cli.call("media", "moments", "list")["moments"] == [adjusted]
    assert cli.call("media", "moments", "remove", moment_id)["removed"] == moment_id
    assert cli.call("media", "moments", "list")["moments"] == []
    cli.call("history", "undo", "--scope", "timeline")
    assert cli.call("media", "moments", "list")["moments"] == [adjusted]
    cli.call("history", "redo")
    cli.call("media", "moments", "remove", moment_id, expected=("E_MOMENT", 1))


@scenario(name="auto_moments", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("moments",))
def auto_moments(cli, root):
    import zlib

    burst = root / "a-burst.mov"
    quiet = root / "b-quiet.mov"
    still = root / "c-still.png"

    # Generate an 18 s 64x36 clip with quiet ambient audio and a loud tone burst at 8..10 s
    # so the long-clip detector produces a bounded sub-range (~6..11 s) for keep-only trimming.
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x1c1c1c:s=64x36:r=15:d=18",
        "-f", "lavfi", "-i", "aevalsrc=exprs=if(between(t\\,8\\,10)\\,0.75*sin(2*PI*880*t)\\,0.01*sin(2*PI*200*t)):s=16000:d=18",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le",
        str(burst),
    ], check=True)
    # Generate a 3 s quiet static clip with no highlights.
    subprocess.run([
        "ffmpeg", "-nostdin", "-v", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x202020:s=64x36:r=15:d=3",
        "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono:d=3",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le",
        str(quiet),
    ], check=True)

    # Write a tiny 8x8 PNG still to verify v13 Automation skips stills gracefully.
    write_solid_png(still, 8, 8, (64, 96, 128))

    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", burst)

    # 0. Before analysis: --moments not-analyzed lists both videos, and cold-cache keep-only --dry-run
    # analyzes lock-free instead of returning a false no-op (R9).
    before_cold = digest(cli.workspace)
    not_analyzed = cli.call("media", "list", "--moments", "not-analyzed")["items"]
    assert {item["path"] for item in not_analyzed} == {str(burst), str(quiet)}, not_analyzed
    cold_dry = cli.call(
        "media", "moments", "keep-only", "--dry-run",
        env_overrides={"LUTTY_ANALYSIS_CACHE_DIR": str(root / "cold-cache")},
    )
    assert digest(cli.workspace) == before_cold
    assert cold_dry["dryRun"] is True and cold_dry["changed"] is True, cold_dry
    assert cold_dry["retainedMomentCount"] >= 1 and 0 < cold_dry["duration"] < cold_dry["sourceDuration"], cold_dry

    # 1. Analyze all clips lock-free with --dump-signals.
    before_analyze = digest(cli.workspace)
    signals_dump = root / "signals.json"
    analyzed = cli.call("media", "moments", "analyze", "--scope", "all", "--dump-signals", signals_dump)
    assert digest(cli.workspace) == before_analyze
    assert analyzed["analyzedCount"] == 2 and analyzed["skippedNonVideo"] == 1
    assert signals_dump.is_file()
    dump_payload = json.loads(signals_dump.read_text())
    assert len(dump_payload["clips"]) == 2
    assert cli.call("media", "list", "--moments", "not-analyzed")["items"] == []

    # 2. List suggested moments on the burst clip (lock-free, deterministic ID).
    suggested = cli.call("media", "moments", "list", "--state", "suggested")
    assert digest(cli.workspace) == before_analyze
    assert len(suggested["moments"]) >= 1, suggested
    first_suggested = suggested["moments"][0]
    suggested_id = first_suggested["id"]
    assert first_suggested["state"] == "suggested" and first_suggested["origin"] == "auto"
    assert suggested["interest"]["momentCount"] >= 1 and len(suggested["interest"]["heatBins"]) > 0

    # 3. Adjust bounds on a suggested moment directly, undo, dismiss it, undo, then keep it by deterministic ID.
    adj_start = max(0.0, first_suggested["sourceStart"] + 0.25)
    adj_end = min(18.0, first_suggested["sourceEnd"] - 0.25)
    if adj_start < first_suggested["sourceTime"] < adj_end:
        adjusted_sugg = cli.call(
            "media", "moments", "set", suggested_id,
            "--start", f"{adj_start:.3f}", "--end", f"{adj_end:.3f}",
        )["moment"]
        assert adjusted_sugg["id"] == suggested_id
        assert abs(adjusted_sugg["sourceStart"] - adj_start) < 0.05
        assert abs(adjusted_sugg["sourceEnd"] - adj_end) < 0.05
        cli.call("history", "undo")

    dismissed = cli.call("media", "moments", "set", suggested_id, "--state", "dismissed")["moment"]
    assert dismissed["id"] == suggested_id and dismissed["state"] == "dismissed"
    assert cli.call("media", "moments", "list", "--state", "dismissed")["moments"][0]["id"] == suggested_id
    assert all(m["id"] != suggested_id for m in cli.call("media", "moments", "list", "--state", "suggested")["moments"])
    cli.call("history", "undo")

    kept = cli.call("media", "moments", "set", suggested_id, "--state", "kept")["moment"]
    assert kept["id"] == suggested_id and kept["state"] == "kept"
    assert cli.call("media", "moments", "list", "--state", "kept")["moments"][0]["id"] == suggested_id

    # R11: media moments analyze excludes already-kept moments from active suggestions.
    reanalyzed = cli.call("media", "moments", "analyze", "--scope", "current")
    assert all(m["id"] != suggested_id for m in reanalyzed["clips"][0]["suggested"]), reanalyzed
    assert reanalyzed["suggestedCount"] == len(reanalyzed["clips"][0]["suggested"])

    # 4. Media sort by interest & moments and --moments filter (all lock-free).
    before_sort = digest(cli.workspace)
    by_interest = cli.call("media", "list", "--sort", "interest")["items"]
    by_moments = cli.call("media", "list", "--sort", "moments")["items"]
    has_moments = cli.call("media", "list", "--moments", "has-moments")["items"]
    no_moments = cli.call("media", "list", "--moments", "no-moments")["items"]
    assert digest(cli.workspace) == before_sort
    assert by_interest[0]["path"] == str(burst)
    assert by_moments[0]["path"] == str(burst)
    assert [item["path"] for item in has_moments] == [str(burst)]
    assert [item["path"] for item in no_moments] == [str(quiet)]

    # 5. keep-only --dry-run is lock-free and previews trimmed duration.
    before_dry = digest(cli.workspace)
    dry = cli.call("media", "moments", "keep-only", "--dry-run")
    assert digest(cli.workspace) == before_dry
    assert dry["dryRun"] is True and dry["changed"] is True
    assert 0 < dry["duration"] < dry["sourceDuration"]

    # 6. keep-only mutates timeline and is undoable / redoable under scope timeline.
    applied = cli.call("media", "moments", "keep-only")
    assert applied["changed"] is True and applied["dryRun"] is False
    tl_after = cli.call("timeline", "list")
    assert tl_after["duration"] < tl_after["sourceDuration"]
    cli.call("history", "undo", "--scope", "timeline")
    tl_undone = cli.call("timeline", "list")
    assert abs(tl_undone["duration"] - tl_undone["sourceDuration"]) < 0.1
    cli.call("history", "redo")
    tl_redone = cli.call("timeline", "list")
    assert abs(tl_redone["duration"] - tl_after["duration"]) < 0.05

    # 7. Automation v13 workflow replays findMoments + keepOnlyMoments and skips stills gracefully (R4).
    cli.call("timeline", "reset")
    wf_bad_v12 = root / "auto-moments-v12-invalid.json"
    wf_bad_v12.write_text(json.dumps({
        "id": str(uuid4()),
        "version": 12,
        "name": "Invalid v12 Auto Moments",
        "steps": [
            {"id": str(uuid4()), "title": "Find Moments", "dependencyNames": {},
             "momentsAction": {"kind": "findMoments"}},
        ],
    }))
    cli.call("automation", "apply", wf_bad_v12, "--scope", "current", expected=("E_AUTOMATION", 1))

    wf_path = root / "auto-moments-v13.json"
    wf_path.write_text(json.dumps({
        "id": str(uuid4()),
        "version": 13,
        "name": "Find and Keep Moments",
        "steps": [
            {"id": str(uuid4()), "title": "Find Moments", "dependencyNames": {},
             "momentsAction": {"kind": "findMoments"}},
            {"id": str(uuid4()), "title": "Keep Only Moments", "dependencyNames": {},
             "momentsAction": {"kind": "keepOnlyMoments", "scope": "auto"}},
        ],
    }))
    auto_applied = cli.call("automation", "apply", wf_path, "--scope", "all")
    assert all(row["compatible"] for row in auto_applied["items"]), auto_applied
    tl_workflow = cli.call("timeline", "list")
    assert tl_workflow["duration"] < tl_workflow["sourceDuration"]


@scenario(name="audio_editing", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffprobe=True, tags=("audio",))
def audio_editing(cli, root):
    source = SAMPLES / "Extra/Lavender-Stereo-Demo.mp4"
    cli.call("workspace", "init")
    cli.call("media", "add", source, CHART)
    cli.call("media", "select", source)
    waveform = cli.call("audio", "waveform", "--bins", 64)
    assert waveform["channelCount"] == 2
    assert len(waveform["left"]) == len(waveform["right"]) == 64
    assert max(waveform["left"]) > 0.05 and waveform["left"] != waveform["right"]
    assert cli.call("audio", "waveform", "--file", CHART) == {"channelCount": 0, "left": [], "right": []}
    cli.call("audio", "set", '{"voiceMode":"reduce","normalizeLoudness":true,"leftMuted":true,"bassDB":3,"highPassHz":80}')
    cli.call("audio", "set", '{"lowMidDB":2,"leftEQ":{"bassDB":6,"highMidDB":-2},"rightEQ":{"bassDB":-4,"trebleDB":3}}')
    cli.call("audio", "set", '{"leftEQ":{"midDB":1},"rightEQ":{"lowMidDB":4}}')
    previous = cli.call("audio", "show")
    assert previous["voiceMode"] == "reduce" and previous["normalizeLoudness"] and previous["leftMuted"]
    assert previous["bassDB"] == 3 and previous["lowMidDB"] == 2 and previous["highPassHz"] == 80
    assert previous["leftEQ"] == {"bassDB": 6, "highMidDB": -2, "midDB": 1}
    assert previous["rightEQ"] == {"bassDB": -4, "trebleDB": 3, "lowMidDB": 4}
    cli.call("audio", "set", '{"gainDB":30}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"leftEQ":{"bassDB":13}}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"rightEQ":{"midDB":true}}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"highPassHz":10}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"highPassHz":250}', expected=("E_USAGE", 2))
    cli.call("audio", "set", '{"highPassHz":true}', expected=("E_USAGE", 2))
    assert cli.call("audio", "show") == previous
    recipe = root / "audio-recipe.json"
    cli.call("recipe", "save", "Audio settings", recipe, "--groups", "audio")
    cli.call("audio", "set", "null")
    assert cli.call("audio", "show")["voiceMode"] == "off"
    assert "highPassHz" not in cli.call("audio", "show")
    cli.call("edit", "recipe", "--recipe-file", recipe)
    assert cli.call("audio", "show") == previous
    cli.call("audio", "set", '{"highPassHz":null}')
    assert "highPassHz" not in cli.call("audio", "show")
    cli.call("audio", "set", '{"bassDB":-2,"highMidDB":-1,"rightEQ":{"lowMidDB":null}}')
    linked = cli.call("audio", "show")
    assert linked["bassDB"] == -2 and linked["highMidDB"] == -1
    assert linked["leftEQ"] == {"midDB": 1} and linked["rightEQ"] == {"trebleDB": 3}
    cli.call("audio", "set", '{"leftEQ":null}')
    assert "leftEQ" not in cli.call("audio", "show")
    presets = {item["id"]: item for item in cli.call("audio", "presets", without_workspace=True)}
    assert {"flat", "treble", "bass", "w", "v", "voice", "jazz", "rock", "classical", "lessboomy"} <= presets.keys()
    cli.call("audio", "preset", "voice", "--channel", "left")
    voice = cli.call("audio", "show")
    assert voice["leftEQ"]["highMidDB"] == presets["voice"]["gains"]["highMidDB"]
    assert voice["rightEQ"] == {"trebleDB": 3} and voice["voiceMode"] == "reduce"
    cli.call("audio", "preset", "flat")
    flat = cli.call("audio", "show")
    assert "leftEQ" not in flat and "rightEQ" not in flat and flat["leftMuted"]
    assert flat["bassDB"] == flat["midDB"] == flat["trebleDB"] == 0
    assert "eqPresetID" not in flat
    # Wave 3 (UX-072): lessboomy EQ preset and optional eqPresetID provenance in audio CLI JSON.
    cli.call("audio", "preset", "lessboomy")
    less_boomy = cli.call("audio", "show")
    assert less_boomy["bassDB"] == -6 and less_boomy["lowMidDB"] == -3 and less_boomy["midDB"] == 0, less_boomy
    assert less_boomy["eqPresetID"] == "lessboomy", less_boomy
    cli.call("audio", "set", '{"bassDB":-4}')
    modified_eq = cli.call("audio", "show")
    assert modified_eq["bassDB"] == -4 and modified_eq["eqPresetID"] == "lessboomy", modified_eq
    cli.call("audio", "set", '{"eqPresetID":null}')
    assert "eqPresetID" not in cli.call("audio", "show")
    cli.call("audio", "set", '{"eqPresetID":"less-boomy"}')
    assert cli.call("audio", "show")["eqPresetID"] == "lessboomy"
    cli.call("audio", "set", '{"eqPresetID":"unknown-curve"}', expected=("E_USAGE", 2))
    cli.call("audio", "preset", "flat")
    assert "eqPresetID" not in cli.call("audio", "show")
    # Clearer Speech, the one-click preset: level, voice and tone together; the mute set earlier stays.
    cli.call("audio", "preset", "clearer-speech", "--channel", "left", expected=("E_USAGE", 2))
    cli.call("audio", "preset", "clearer-speech")
    speech = cli.call("audio", "show")
    assert speech["normalizeLoudness"] and speech["voiceMode"] == "isolate", speech
    assert speech["eqPresetID"] == "podcast" and speech["leftMuted"], speech
    cli.call("audio", "set", '{"removed":true}')
    job = cli.call("export", "run", root / "out", "--preset", "whatsapp-480p")["jobs"][0]
    assert job["status"] == "done", job
    tracks = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries",
                                      "stream=index", "-of", "csv=p=0", job["output"]], timeout=20)
    assert not tracks.strip()


@scenario(name="audio_match", tier="full", needs_samples=True, needs_ffmpeg=True, tags=("audio",))
def audio_match(cli, root):
    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny audio_match fixtures."

    def make_clip(path, freq, volume_db):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x304050:s=64x36:r=24:d=1.5",
                "-f", "lavfi", "-i", f"sine=frequency={freq}:sample_rate=48000:duration=1.5",
                "-filter_complex", f"[1:a]volume={volume_db}dB,aformat=channel_layouts=stereo[a]",
                "-map", "0:v", "-map", "[a]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "128k",
                "-shortest", str(path),
            ],
            check=True,
            timeout=30,
        )

    def make_dual_stereo_clip(path):
        subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", "color=c=0x403050:s=64x36:r=24:d=1.5",
                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.5",
                "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000:duration=1.5",
                "-filter_complex",
                "[1:a]volume=-10dB,aformat=channel_layouts=stereo[a0];"
                "[2:a]volume=-26dB,aformat=channel_layouts=stereo[a1]",
                "-map", "0:v", "-map", "[a0]", "-map", "[a1]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "128k",
                "-shortest", str(path),
            ],
            check=True,
            timeout=30,
        )

    clip_loud = root / "clip-loud.mov"
    clip_quiet = root / "clip-quiet.mov"
    clip_ref = root / "clip-external-ref.mov"
    clip_dual = root / "clip-dual-stereo.mov"
    make_clip(clip_loud, 440, -10)
    make_clip(clip_quiet, 500, -24)
    make_clip(clip_ref, 660, -15)
    make_dual_stereo_clip(clip_dual)

    cli.call("workspace", "init")
    cli.call("media", "add", clip_loud, clip_quiet)
    cli.call("media", "select", clip_loud, clip_quiet)
    lock_path = Path(str(cli.workspace) + ".lock")

    # 1. Lock-free audio profile + AnalysisCache hit / --no-cache
    lock_path.unlink(missing_ok=True)
    baseline = digest(cli.workspace)
    first_profile = cli.call("audio", "profile", "--scope", "selection")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert len(first_profile["items"]) == 2, first_profile
    for item in first_profile["items"]:
        assert item["cacheHit"] is False, item
        assert item["track"] is not None and item["track"]["channelCount"] == 2, item
        assert len(item["availableTracks"]) == 1, item
        assert item["snapshotToken"].startswith("track:"), item
        assert item["profile"]["integratedLUFS"] is not None, item

    cache_status = cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)
    assert cache_status["enabled"] is True and cache_status["stats"]["entries"] == 2, cache_status

    second_profile = cli.call("audio", "profile", "--scope", "selection")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert all(item["cacheHit"] is True for item in second_profile["items"]), second_profile

    uncached_profile = cli.call("audio", "profile", "--scope", "selection", "--no-cache")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert all(item["cacheHit"] is False for item in uncached_profile["items"]), uncached_profile

    # 2. Lock-free audio match --dry-run + usage checks
    cli.call("audio", "profile", "--file", clip_loud, "--scope", "selection", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--file", clip_loud, "--scope", "selection", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--keep-reference", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--mode", "bogus", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--speech-target", "-30", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--ambience-offset", "25", "--dry-run", expected=("E_USAGE", 2))
    cli.call("audio", "match", "--max-boost", "20", "--dry-run", expected=("E_USAGE", 2))

    lock_path.unlink(missing_ok=True)
    dry = cli.call("audio", "match", "--scope", "selection", "--mode", "tone", "--dry-run")
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert dry["dryRun"] is True and dry["matchedCount"] == 2 and dry["changedCount"] == 2, dry
    assert cli.call("history", "list") == {"undo": [], "redo": []}

    # 3. Atomic audio match --scope selection --mode tone + one-step history undo/redo
    cli.call("audio", "set", '{"normalizeLoudness":true}', "--scope", "selection")
    before_match = {
        clip_loud: cli.call("audio", "show", "--file", clip_loud),
        clip_quiet: cli.call("audio", "show", "--file", clip_quiet),
    }
    assert before_match[clip_loud]["normalizeLoudness"] is True
    assert before_match[clip_quiet]["normalizeLoudness"] is True

    matched = cli.call("audio", "match", "--scope", "selection", "--mode", "tone")
    assert matched["dryRun"] is False and matched["matchedCount"] == 2 and matched["changedCount"] == 2, matched
    matched_by_file = {item["file"]: item for item in matched["items"]}
    after_match = {
        clip_loud: cli.call("audio", "show", "--file", clip_loud),
        clip_quiet: cli.call("audio", "show", "--file", clip_quiet),
    }
    for clip in (clip_loud, clip_quiet):
        assert after_match[clip]["normalizeLoudness"] is False
        assert abs(after_match[clip]["gainDB"] - matched_by_file[str(clip)]["after"]["gainDB"]) < 1e-6
    assert after_match[clip_quiet]["gainDB"] > after_match[clip_loud]["gainDB"]

    hist = cli.call("history", "list")
    assert hist["undo"][0]["command"] == "audio match" and hist["undo"][0]["scope"] == "audio", hist
    assert set(hist["undo"][0]["files"]) == {str(clip_loud), str(clip_quiet)}, hist

    cli.call("history", "undo", "--scope", "audio")
    assert cli.call("audio", "show", "--file", clip_loud) == before_match[clip_loud]
    assert cli.call("audio", "show", "--file", clip_quiet) == before_match[clip_quiet]

    cli.call("history", "redo")
    assert cli.call("audio", "show", "--file", clip_loud) == after_match[clip_loud]
    assert cli.call("audio", "show", "--file", clip_quiet) == after_match[clip_quiet]

    # 4. --reference PATH (external reference untouched, in-scope --keep-reference untouched)
    ext_match = cli.call("audio", "match", "--scope", "selection", "--mode", "levels", "--reference", clip_ref)
    assert ext_match["reference"] == str(clip_ref) and ext_match["keepReferenceUnchanged"] is True, ext_match
    assert ext_match["referenceUnchangedCount"] == 1, ext_match
    ext_items = {item["file"]: item for item in ext_match["items"]}
    assert ext_items[str(clip_ref)]["isReference"] is True
    assert ext_items[str(clip_ref)]["disposition"] == "referenceUnchanged"
    assert ext_items[str(clip_ref)]["changed"] is False
    status_after_ext = cli.call("workspace", "status")
    assert str(clip_ref) not in status_after_ext["files"]
    assert str(clip_ref) not in status_after_ext["decisions"]

    cli.call("media", "select", clip_loud)
    cli.call("audio", "set", '{"gainDB":1.5}')
    cli.call("media", "select", clip_loud, clip_quiet)
    keep_ref = cli.call("audio", "match", "--scope", "selection", "--mode", "levels",
                        "--reference", clip_loud, "--keep-reference")
    assert keep_ref["reference"] == str(clip_loud) and keep_ref["keepReferenceUnchanged"] is True, keep_ref
    assert keep_ref["referenceUnchangedCount"] == 1, keep_ref
    keep_items = {item["file"]: item for item in keep_ref["items"]}
    assert keep_items[str(clip_loud)]["disposition"] == "referenceUnchanged"
    assert keep_items[str(clip_loud)]["changed"] is False
    assert cli.call("audio", "show", "--file", clip_loud)["gainDB"] == 1.5

    # 5. Ambiguous dual-stereo MOV: fail closed without --track, succeed with --track scalar and JSON map
    cli.call("media", "add", clip_dual)
    ambiguous_msg = cli.call("audio", "profile", "--file", clip_dual, expected=("E_AMBIGUOUS_AUDIO_TRACK", 1))
    assert clip_dual.name in ambiguous_msg and "2ch" in ambiguous_msg and "enabled" in ambiguous_msg, ambiguous_msg
    track_ids = [int(tid) for tid in re.findall(r"track (\d+)", ambiguous_msg)]
    assert len(track_ids) == 2 and len(set(track_ids)) == 2, ambiguous_msg
    cli.call("audio", "match", "--file", clip_dual, "--dry-run", expected=("E_AMBIGUOUS_AUDIO_TRACK", 1))

    t1, t2 = track_ids[0], track_ids[1]
    p_t1 = cli.call("audio", "profile", "--file", clip_dual, "--track", str(t1))["items"][0]
    p_t2 = cli.call("audio", "profile", "--file", clip_dual, "--track", str(t2))["items"][0]
    assert p_t1["track"]["trackID"] == t1 and p_t2["track"]["trackID"] == t2
    assert p_t1["profile"]["integratedLUFS"] > p_t2["profile"]["integratedLUFS"] + 8.0, (p_t1, p_t2)

    p_map = cli.call("audio", "profile", "--file", clip_dual, "--track", json.dumps({clip_dual.name: t2}))["items"][0]
    assert p_map["track"]["trackID"] == t2 and p_map["cacheHit"] is True, p_map
    m_map = cli.call("audio", "match", "--file", clip_dual, "--track", json.dumps({clip_dual.name: t2}), "--dry-run")
    assert m_map["matchedCount"] == 1 and m_map["items"][0]["track"]["trackID"] == t2, m_map

    cli.call("audio", "profile", "--file", clip_dual, "--track", "0", expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual, "--track", "99", expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual, "--track", json.dumps({clip_dual.name: True}), expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual, "--track", json.dumps({clip_dual.name: 2.5}), expected=("E_USAGE", 2))
    cli.call("audio", "profile", "--file", clip_dual,
             "--track", json.dumps({str(clip_dual): t1, clip_dual.name: t2}), expected=("E_USAGE", 2))

    # 6. v10 workflow JSON with audioMatch: ZERO re-profiling & missingTargetPolicy fail vs skipMissing
    def audio_edits_payload(gain_db=0.0, high_pass_hz=None):
        payload = {
            "muted": False,
            "removed": False,
            "leftMuted": False,
            "rightMuted": False,
            "normalizeLoudness": False,
            "gainDB": gain_db,
            "bassDB": 0.0,
            "midDB": 0.0,
            "trebleDB": 0.0,
            "noiseReduction": 0.0,
            "voiceMode": "off",
        }
        if high_pass_hz is not None:
            payload["highPassHz"] = high_pass_hz
        return payload

    def audio_match_entry(path, gain_db, high_pass_hz=80.0):
        p = Path(path)
        return {
            "target": {
                "sourcePath": str(p),
                "relativePath": p.name,
                "fileName": p.name,
            },
            "clipClass": "ambience",
            "disposition": "matched",
            "isReference": False,
            "before": audio_edits_payload(0.0, None),
            "after": audio_edits_payload(gain_db, high_pass_hz),
        }

    wf_fail_id = str(uuid4())
    wf_fail_payload = {
        "id": wf_fail_id,
        "version": 10,
        "name": "Match Audio Replay Strict",
        "steps": [],
        "audioMatch": [{
            "id": str(uuid4()),
            "title": "Match Audio",
            "mode": "tone",
            "missingTargetPolicy": "fail",
            "entries": [
                audio_match_entry(clip_loud, -3.5, 80.0),
                audio_match_entry(clip_quiet, 5.25, 80.0),
            ],
        }],
    }
    wf_fail = root / "match-audio-v10-fail.json"
    wf_fail.write_text(json.dumps(wf_fail_payload))
    wf_library = root / "workflows-v10.json"
    wf_library.write_text(json.dumps([wf_fail_payload]))

    validated = cli.call("automation", "validate", wf_fail, without_workspace=True)
    assert validated["version"] == 10 and validated["requiresVideo"] is True, validated
    assert len(validated["audioMatchSteps"]) == 1, validated
    assert validated["audioMatchSteps"][0]["mode"] == "tone"
    assert validated["audioMatchSteps"][0]["missingTargetPolicy"] == "fail"
    assert validated["audioMatchSteps"][0]["entryCount"] == 2

    inspected = cli.call("automation", "inspect", wf_fail_id, "--library", wf_library, without_workspace=True)
    assert inspected["summary"]["version"] == 10
    assert inspected["summary"]["audioMatchSteps"][0]["entryCount"] == 2

    cli.call("media", "select", clip_loud, clip_quiet)
    cli.call("audio", "set", "null", "--scope", "selection")
    cli.call("analysis", "clear", "--feature", "audio.profile", without_workspace=True)
    cleared_status = cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)
    assert cleared_status["stats"]["entries"] == 0, cleared_status

    before_preview = digest(cli.workspace)
    previewed = cli.call("automation", "preview", wf_fail, "--scope", "selection")
    assert digest(cli.workspace) == before_preview
    preview_items = {row["file"]: row for row in previewed["items"]}
    assert preview_items[str(clip_loud)]["compatible"] is True
    assert preview_items[str(clip_loud)]["decision"]["audio"]["gainDB"] == -3.5
    assert preview_items[str(clip_loud)]["decision"]["audio"]["highPassHz"] == 80.0
    assert preview_items[str(clip_quiet)]["compatible"] is True
    assert preview_items[str(clip_quiet)]["decision"]["audio"]["gainDB"] == 5.25
    assert preview_items[str(clip_quiet)]["decision"]["audio"]["highPassHz"] == 80.0
    assert set(previewed["audioMatch"]["matchedTargets"]) == {str(clip_loud), str(clip_quiet)}
    assert set(previewed["audioMatch"]["changedTargets"]) == {str(clip_loud), str(clip_quiet)}
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    applied_v10 = cli.call("automation", "apply", wf_fail, "--scope", "selection")
    assert set(applied_v10["audioMatch"]["changedTargets"]) == {str(clip_loud), str(clip_quiet)}
    assert cli.call("audio", "show", "--file", clip_loud)["gainDB"] == -3.5
    assert cli.call("audio", "show", "--file", clip_loud)["highPassHz"] == 80.0
    assert cli.call("audio", "show", "--file", clip_quiet)["gainDB"] == 5.25
    assert cli.call("audio", "show", "--file", clip_quiet)["highPassHz"] == 80.0
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    # Verify automation run --dry-run replays v10 audioMatch without profiling
    cli.call("audio", "set", "null", "--scope", "selection")
    run_dry = cli.call("automation", "run", wf_fail, "--scope", "selection", "--preset", "prototype", "--dry-run")
    job_by_file = {job["file"]: job for job in run_dry["jobs"]}
    assert job_by_file[str(clip_loud)]["recipe"]["decision"]["audio"]["gainDB"] == -3.5
    assert job_by_file[str(clip_quiet)]["recipe"]["decision"]["audio"]["gainDB"] == 5.25
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    # missingTargetPolicy: "fail" refuses atomically on missing or extra clip
    cli.call("media", "select", clip_loud)
    before_fail = digest(cli.workspace)
    fail_preview_missing = cli.call("automation", "preview", wf_fail, "--scope", "selection")
    assert "audioMatchError" in fail_preview_missing
    assert fail_preview_missing["items"][0]["compatible"] is False
    cli.call("automation", "apply", wf_fail, "--scope", "selection", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before_fail

    cli.call("media", "select", clip_loud, clip_quiet, clip_dual)
    before_extra = digest(cli.workspace)
    fail_preview_extra = cli.call("automation", "preview", wf_fail, "--scope", "selection")
    assert "audioMatchError" in fail_preview_extra
    assert all(row["compatible"] is False for row in fail_preview_extra["items"])
    cli.call("automation", "apply", wf_fail, "--scope", "selection", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before_extra
    cli.call("automation", "run", wf_fail, "--scope", "selection", "--preset", "prototype", "--dry-run",
             expected=("E_AUTOMATION", 1))

    # missingTargetPolicy: "skipMissing" applies matched clips and leaves unmatched untouched
    wf_skip_payload = {
        "id": str(uuid4()),
        "version": 10,
        "name": "Match Audio Replay SkipMissing",
        "steps": [],
        "audioMatch": [{
            "id": str(uuid4()),
            "title": "Match Audio",
            "mode": "tone",
            "missingTargetPolicy": "skipMissing",
            "entries": [
                audio_match_entry(clip_loud, -3.5, 80.0),
                audio_match_entry(root / "missing-recorded.mov", 2.0, 80.0),
            ],
        }],
    }
    wf_skip = root / "match-audio-v10-skip.json"
    wf_skip.write_text(json.dumps(wf_skip_payload))

    cli.call("media", "select", clip_loud, clip_dual)
    applied_skip = cli.call("automation", "apply", wf_skip, "--scope", "selection")
    assert applied_skip["audioMatch"]["matchedTargets"] == [str(clip_loud)], applied_skip
    assert applied_skip["audioMatch"]["changedTargets"] == [str(clip_loud)], applied_skip
    assert applied_skip["audioMatch"]["unmatchedTargets"] == [str(clip_dual)], applied_skip
    assert applied_skip["audioMatch"]["skippedMissingEntries"] == ["missing-recorded.mov"], applied_skip
    assert cli.call("audio", "show", "--file", clip_loud)["gainDB"] == -3.5
    assert cli.call("audio", "show", "--file", clip_loud)["highPassHz"] == 80.0
    dual_audio = cli.call("audio", "show", "--file", clip_dual)
    assert dual_audio["gainDB"] == 0 and "highPassHz" not in dual_audio
    assert cli.call("analysis", "status", "--feature", "audio.profile", without_workspace=True)["stats"]["entries"] == 0

    # Still-only workspace on a v10 audioMatch workflow skips cleanly without E_AUTOMATION
    still_cli = CLI(cli.binary, root / "still-only-workspace.json")
    still_cli.call("workspace", "init")
    still_cli.call("media", "add", PHOTO)
    still_out = root / "still-only-out"
    still_run = still_cli.call("automation", "run", wf_fail, still_out, "--scope", "all", "--dry-run")
    assert still_run["jobs"] == [], still_run
    assert still_run["skipped"] == [str(PHOTO)], still_run
    assert len(still_run["workflowSkipped"]) == 1, still_run
    assert still_run["workflowSkipped"][0]["file"] == str(PHOTO), still_run
    assert "video" in still_run["workflowSkipped"][0]["error"].lower(), still_run
    assert "audioMatch" not in still_run, still_run
    assert not still_out.exists()


@scenario(name="audio_replace_voice", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("audio",))
def audio_replace_voice(cli, root):
    import math
    import struct

    clip = root / "voice-base.mov"
    replacement = root / "voice-take.wav"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=30:duration=3.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=3.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-shortest", str(clip),
        ],
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000:duration=1.5",
            "-c:a", "pcm_s24le", str(replacement),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", str(clip))

    # 0. Baseline export with no voice replacement so we can verify sound outside the range is identical.
    baseline_dir = root / "replace-baseline-out"
    baseline_dir.mkdir(parents=True, exist_ok=True)
    baseline_exp = cli.call("export", "run", baseline_dir, "--preset", "custom")
    assert baseline_exp["failures"] == 0 and len(baseline_exp["jobs"]) == 1, baseline_exp
    baseline_file = Path(baseline_exp["jobs"][0]["output"])
    assert baseline_file.is_file()

    # 1. Read-only list starts empty and writes no history.
    initial = cli.call("audio", "replace", "list", "--file", str(clip))
    assert initial["replacements"] == [] and initial["missing"] == [], initial
    assert cli.call("history", "list")["undo"] == []

    # 2. Dry-run previews length mismatch without touching the workspace.
    before_ws = cli.workspace.read_text()
    preview = cli.call(
        "audio", "replace", "set",
        "--file", str(clip), "--start", "1.0", "--end", "2.0",
        "--source", str(replacement), "--gain", "0", "--dry-run",
    )
    assert preview["dryRun"] is True, preview
    assert abs(preview["differenceSeconds"] - 0.5) < 0.08, preview
    assert "trimmed" in preview.get("notice", "").lower(), preview
    assert cli.workspace.read_text() == before_ws

    # 3. Commit replacement and export; verify 1000 Hz inside [1.0, 2.0] and 440 Hz outside.
    applied = cli.call(
        "audio", "replace", "set",
        "--file", str(clip), "--start", "1.0", "--end", "2.0",
        "--source", str(replacement), "--gain", "0",
    )
    assert applied["dryRun"] is False and len(applied["replacements"]) == 1, applied
    listed = cli.call("audio", "replace", "list", "--file", str(clip))
    assert len(listed["replacements"]) == 1 and listed["missing"] == [], listed

    out_dir = root / "replace-out"
    out_dir.mkdir(parents=True, exist_ok=True)
    exported = cli.call("export", "run", out_dir, "--preset", "custom")
    assert exported["failures"] == 0 and len(exported["jobs"]) == 1, exported
    exported_file = Path(exported["jobs"][0]["output"])
    assert exported_file.is_file()

    def tone_power(path: Path, start: float, duration: float, freq_hz: float) -> float:
        rate = 48_000
        raw = subprocess.run(
            [
                "ffmpeg", "-hide_banner", "-loglevel", "error",
                "-ss", f"{start:.2f}", "-t", f"{duration:.2f}",
                "-i", str(path), "-ac", "1", "-ar", str(rate), "-f", "f32le", "-",
            ],
            capture_output=True, check=True, timeout=30,
        ).stdout
        samples = struct.unpack(f"<{len(raw) // 4}f", raw)
        assert len(samples) > 1000, len(samples)
        w = 2.0 * math.pi * freq_hz / rate
        coeff = 2.0 * math.cos(w)
        s1 = s2 = 0.0
        for x in samples:
            s0 = x + coeff * s1 - s2
            s2 = s1
            s1 = s0
        power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return math.sqrt(max(0.0, power)) / len(samples)

    # Before range [0.2, 0.8]: original 440 Hz unchanged.
    p440_before = tone_power(exported_file, 0.20, 0.60, 440.0)
    p1000_before = tone_power(exported_file, 0.20, 0.60, 1000.0)
    assert p440_before > 0.05 and p440_before > p1000_before * 10.0, (p440_before, p1000_before)

    # Inside range [1.2, 1.8]: replacement 1000 Hz replaces original 440 Hz.
    p440_inside = tone_power(exported_file, 1.20, 0.60, 440.0)
    p1000_inside = tone_power(exported_file, 1.20, 0.60, 1000.0)
    assert p1000_inside > 0.05 and p1000_inside > p440_inside * 10.0, (p440_inside, p1000_inside)

    # After range [2.2, 2.8]: original 440 Hz unchanged.
    p440_after = tone_power(exported_file, 2.20, 0.60, 440.0)
    p1000_after = tone_power(exported_file, 2.20, 0.60, 1000.0)
    assert p440_after > 0.05 and p440_after > p1000_after * 10.0, (p440_after, p1000_after)

    # Sound outside the replaced range matches the unedited baseline export (limiter was not switched on).
    def pcm_slice(path: Path, start: float, duration: float) -> tuple[float, ...]:
        raw = subprocess.run(
            [
                "ffmpeg", "-hide_banner", "-loglevel", "error",
                "-ss", f"{start:.2f}", "-t", f"{duration:.2f}",
                "-i", str(path), "-ac", "1", "-ar", "48000", "-f", "f32le", "-",
            ],
            capture_output=True, check=True, timeout=30,
        ).stdout
        return struct.unpack(f"<{len(raw) // 4}f", raw)

    for label, start_s in [("before range", 0.20), ("after range", 2.20)]:
        a = pcm_slice(baseline_file, start_s, 0.60)
        b = pcm_slice(exported_file, start_s, 0.60)
        n = min(len(a), len(b))
        assert n > 1000, (label, n)
        max_diff = max(abs(a[i] - b[i]) for i in range(n))
        assert max_diff < 0.002, (label, max_diff)

    # The shot's volume applies to the new words as well as the old ones.
    cli.call("timeline", "volume", "all", "-12")
    quiet_dir = root / "replace-quiet-out"
    quiet_dir.mkdir(parents=True, exist_ok=True)
    quiet_exp = cli.call("export", "run", quiet_dir, "--preset", "custom")
    assert quiet_exp["failures"] == 0 and len(quiet_exp["jobs"]) == 1, quiet_exp
    quiet_file = Path(quiet_exp["jobs"][0]["output"])
    for label, start_s, freq, full in [("old words", 0.20, 440.0, p440_before), ("new words", 1.20, 1000.0, p1000_inside)]:
        ratio = tone_power(quiet_file, start_s, 0.60, freq) / full
        assert abs(ratio - 10 ** (-12 / 20)) < 0.02, (label, ratio)
    cli.call("history", "undo")

    # Reel export using a clip with a replaced voice is refused cleanly.
    blocked_reel = root / "voice-reel.mp4"
    reel_err = cli.call("unify", "run", str(blocked_reel), "--scope", "current", expected=("E_UNIFY", 1))
    assert clip.name in reel_err or "voice" in reel_err.lower(), reel_err
    assert not blocked_reel.exists()

    # Captions overlapping a replaced voice are refused cleanly.
    fixture = root / "voice-transcript-fixture.json"
    fixture.write_text(json.dumps({
        "language": "en-GB",
        "tokens": [
            {"id": "w1", "text": "Hello", "startSeconds": 0.20, "endSeconds": 0.60, "confidence": 0.96},
            {"id": "w2", "text": "replaced", "startSeconds": 1.20, "endSeconds": 1.70, "confidence": 0.96},
            {"id": "w3", "text": "world.", "startSeconds": 2.30, "endSeconds": 2.70, "confidence": 0.96},
        ],
    }))
    voice_env = {"LUTTY_TRANSCRIPT_FIXTURE": str(fixture)}
    cli.call("transcript", "analyze", env_overrides=voice_env)
    blocked_vtt = root / "voice-captions.vtt"
    cap_err = cli.call(
        "transcript", "export", "--format", "vtt", "--output", str(blocked_vtt),
        env_overrides=voice_env,
        expected=("E_OPERATION", 1),
    )
    assert "export" in cap_err.lower() and "voice" in cap_err.lower(), cap_err
    assert not blocked_vtt.exists()

    # Damaged replacement audio is refused by name when setting.
    damaged = root / "voice-damaged.wav"
    damaged.write_bytes(b"not a valid audio file" * 64)
    damaged_err = cli.call(
        "audio", "replace", "set",
        "--file", str(clip), "--start", "1.0", "--end", "2.0",
        "--source", str(damaged),
        expected=("E_AUDIO", 1),
    )
    assert damaged.name in damaged_err, damaged_err

    # 4. Missing replacement source is reported by list and blocks export cleanly.
    moved = root / "voice-take-moved.wav"
    replacement.rename(moved)
    missing_list = cli.call("audio", "replace", "list", "--file", str(clip))
    assert missing_list["missing"] == [str(replacement)], missing_list

    blocked_out = root / "replace-missing-out"
    blocked_out.mkdir(parents=True, exist_ok=True)
    blocked = cli.call("export", "run", blocked_out, "--preset", "custom",
                       expected=("E_EXPORT", 1), return_envelope=True)["result"]
    assert blocked["failures"] == 1, blocked
    assert blocked["jobs"][0]["status"] == "failed", blocked
    assert replacement.name in blocked["jobs"][0].get("error", ""), blocked
    assert not Path(blocked["jobs"][0]["output"]).exists()

    # 5. Undo restores original sound, redo restores take; trimming before the range keeps the take on its words.
    moved.rename(replacement)
    cli.call("history", "undo")
    assert cli.call("audio", "replace", "list", "--file", str(clip))["replacements"] == []
    cli.call("history", "redo")
    assert len(cli.call("audio", "replace", "list", "--file", str(clip))["replacements"]) == 1

    trimmed_tl = cli.call("timeline", "trim", "0", "--edge", "leading", "--delta", "0.51")
    assert trimmed_tl["trimKind"] == "headTrim", trimmed_tl
    after_trim = cli.call("audio", "replace", "list", "--file", str(clip))
    assert len(after_trim["replacements"]) == 1, after_trim
    shifted = after_trim["replacements"][0]
    assert abs(shifted["start"] - 0.5) < 0.05 and abs(shifted["end"] - 1.5) < 0.05, shifted
    trim_out = root / "replace-trim-out"
    trim_out.mkdir(parents=True, exist_ok=True)
    trim_exp = cli.call("export", "run", trim_out, "--preset", "custom")
    assert trim_exp["failures"] == 0 and len(trim_exp["jobs"]) == 1, trim_exp
    trim_file = Path(trim_exp["jobs"][0]["output"])
    assert tone_power(trim_file, 0.70, 0.60, 1000.0) > tone_power(trim_file, 0.70, 0.60, 440.0) * 10.0
    assert tone_power(trim_file, 1.70, 0.50, 440.0) > tone_power(trim_file, 1.70, 0.50, 1000.0) * 10.0

    # 6. Remove with --dry-run leaves replacement; remove without --dry-run clears it.
    dry_rm = cli.call("audio", "replace", "remove", "--file", str(clip), "--start", "0.4", "--end", "1.6", "--dry-run")
    assert dry_rm["dryRun"] is True and dry_rm["removed"] == 1, dry_rm
    assert len(cli.call("audio", "replace", "list", "--file", str(clip))["replacements"]) == 1

    removed = cli.call("audio", "replace", "remove", "--file", str(clip), "--start", "0.4", "--end", "1.6")
    assert removed["dryRun"] is False and removed["removed"] == 1 and removed["replacements"] == [], removed
    assert cli.call("audio", "replace", "list", "--file", str(clip))["replacements"] == []


@scenario(name="replacements_follow_edits", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("picture", "audio", "video"))
def replacements_follow_edits(cli, root):
    """After a trim, cut, freeze or speed change, every moment of a replaced screen and voice is the one it was before,
    in Video's export and in a Composite of the clip."""
    from array import array
    import math

    rate, fps, width, height = 48_000, 24, 128, 72
    film = root / "film.mov"

    # Neighbouring pictures have their bar in a different place, and both sounds rise in pitch, so a wrong moment shows
    # as well as a wrong source. The film is red and low. The replacements are blue and high.
    def picture(channel, seconds):
        bar = "if(eq(floor(X/8),mod(N,16)),40,235)"
        values = ":".join(f"{name}='{bar if name == channel else 20}'" for name in "rgb")
        return f"color=c=black:s={width}x{height}:r={fps}:d={seconds},format=gbrp,geq={values}"

    def tone(base, seconds):
        return f"aevalsrc=0.25*sin(2*PI*({base}*t+40*t*t)):s={rate}:d={seconds}"

    def make(*args):
        subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, args)], check=True, timeout=60)

    video = ("-c:v", "libx264", "-crf", "8", "-pix_fmt", "yuv420p")
    make("-f", "lavfi", "-i", picture("r", 4), "-f", "lavfi", "-i", tone(300, 4), *video, "-c:a", "aac", "-b:a", "192k", "-shortest", film)

    def frames(path):
        raw = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v:0", "-fps_mode", "passthrough", "-f", "rawvideo",
             "-pix_fmt", "rgb24", "-"], check=True, capture_output=True, timeout=60).stdout
        size = width * height * 3
        middle = (height // 2) * width * 3
        return [raw[at + middle:at + middle + width * 3] for at in range(0, len(raw), size)]

    def sound(path):
        return array("f", subprocess.run(
            ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0", "-ac", "1", "-ar", str(rate), "-f", "f32le", "-"],
            check=True, capture_output=True, timeout=60).stdout)

    def level(samples):
        return math.sqrt(sum(x * x for x in samples) / max(1, len(samples)))

    def difference(a, b):
        return sum(abs(x - y) for x, y in zip(a, b)) / len(a)

    def is_blue(row):
        return sum(row[2::3]) > 3 * sum(row[0::3])

    def export(name):
        folder = root / name
        folder.mkdir()
        result = cli.call("export", "run", folder, "--preset", "original")
        assert result["failures"] == 0, (name, result)
        path = Path(result["jobs"][0]["output"])
        return frames(path), sound(path)

    def middle_shot():
        shots = cli.call("timeline", "list")["segments"]
        return next(shot["id"] for shot in shots if abs(shot["sourceStart"] - 1.5) < 0.01)

    def trim():
        cli.call("timeline", "trim", "0", "--edge", "leading", "--delta", "1", "--retime-overlays")

    def cut():
        cli.call("timeline", "split", "1.5")
        cli.call("timeline", "split", "2.5")
        cli.call("timeline", "delete", middle_shot())

    def freeze():
        cli.call("timeline", "freeze", "2", "--duration", "0.5", "--retime-overlays")

    def speed():
        cli.call("timeline", "split", "0.5")
        cli.call("timeline", "speed", "0", "2", "--retime-overlays")

    # Each gives the time before the edit of a time after it, or None where the two can't be compared.
    edits = {
        "trim": (trim, 1, 3, lambda t: t + 1),
        "cut": (cut, 3, 3, lambda t: t if t < 1.5 else t + 1),
        "freeze": (freeze, 1, 4.5, lambda t: t if t < 2 else None if t < 2.5 else t - 0.5),
        "speed": (speed, 2, 3.75, lambda t: None if t < 0.25 else t + 0.25),
    }
    cli.call("workspace", "init")
    cli.call("media", "add", film)
    # The shorter files run out before the cut and before the trim: the last picture is held, and the voice is silent.
    for length in (3, 0.4):
        screen, voice = root / f"screen-{length}.mov", root / f"voice-{length}.wav"
        make("-f", "lavfi", "-i", picture("b", length), *video, screen)
        make("-f", "lavfi", "-i", tone(2000, length), "-c:a", "pcm_s16le", voice)
        cli.call("picture", "replace", "set", "--file", film, "--start", "0.5", "--end", "3.5", "--source", screen)
        cli.call("audio", "replace", "set", "--file", film, "--start", "0.5", "--end", "3.5", "--source", voice)
        cli.call("text", "add", "--content", "MMMM", "--y", "0.5", "--start", "2.75", "--end", "3.25")
        whole_frames, whole_sound = export(f"whole-{length}")
        assert len(whole_frames) == 4 * fps
        for index, row in enumerate(whole_frames):
            assert is_blue(row) == (0.5 <= index / fps < 3.5), ("whole", length, index)
        titled = [index / fps for index, row in enumerate(whole_frames) if max(row[1::3]) > 150]
        assert titled and 2.7 < titled[0] and titled[-1] < 3.3, titled

        for name, (edit, steps, duration, before) in edits.items():
            edit()
            label = f"{name}-{length}"
            edited_frames, edited_sound = export(label)
            assert abs(len(edited_frames) - duration * fps) <= 1, (label, len(edited_frames))
            for index, row in enumerate(edited_frames):
                at = before(index / fps + 0.001)
                if at is None:
                    # The frozen frame of a replaced screen stays covered.
                    assert name != "freeze" or is_blue(row), (label, "uncovered", index / fps)
                    continue
                wrong = difference(row, whole_frames[min(int(at * fps), len(whole_frames) - 1)])
                assert wrong < 5, (label, "picture", index / fps, wrong)
            # In steps of 50 ms, leaving out those beside a join, which fade, and the ends, where the encoder starts.
            joins = {"trim": (2.5,), "cut": (0.5, 1.5, 2.5), "freeze": (0.5, 2, 2.5, 4), "speed": (0.25, 3.25)}[name]
            for step in range(2, round(duration * 20) - 2):
                start = step * 0.05
                at = before(start + 0.001)
                if at is None or any(start - 0.051 < join < start + 0.101 for join in joins):
                    continue
                mine = edited_sound[round(start * rate):round((start + 0.05) * rate)]
                first = round((at - 0.001) * rate)
                theirs = whole_sound[first:first + len(mine)]
                wrong = level([a - b for a, b in zip(mine, theirs)]) / max(level(theirs), 0.01)
                assert wrong < 0.15, (label, "sound", start, wrong)

            # Composite refuses a replaced voice, so only the screen is in it.
            cli.call("audio", "replace", "remove", "--file", film, "--all")
            composite, movie = root / f"{label}.composite.json", root / f"{label}-composite.mp4"
            cli.call("composite", "new", composite, "--screen", film, "--layout", "screen", "--width", width,
                     "--height", height, "--fps", fps)
            cli.call("composite", "run", movie, composite)
            composite_frames = frames(movie)
            assert abs(len(composite_frames) - len(edited_frames)) <= 1, (label, len(composite_frames))
            for index, (row, other) in enumerate(zip(composite_frames, edited_frames)):
                assert is_blue(row) == is_blue(other), (label, "composite screen", index / fps)
                assert difference(row, other) < 6, (label, "composite picture", index / fps, difference(row, other))
            for _ in range(steps + 1):
                cli.call("history", "undo")
        for _ in ("title", "voice", "screen"):
            cli.call("history", "undo")


@scenario(name="picture_replace_screen", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("picture", "video"))
def picture_replace_screen(cli, root):
    import math
    import struct

    clip = root / "screen-base.mov"
    replacement = root / "screen-step.mov"
    # 3.0 s 64x36 30fps red clip with 440 Hz tone.
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=red:size=64x36:rate=30:duration=3.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=3.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-shortest", str(clip),
        ],
        check=True,
    )
    # 0.5 s 36x36 24fps blue replacement (shorter than 1.0 s range, 1:1 proportions -> pillarboxed) with 1000 Hz tone.
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=blue:size=36x36:rate=24:duration=0.5",
            "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000:duration=0.5",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-shortest", str(replacement),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", str(clip))

    # 1. Read-only list starts empty and writes no history.
    initial = cli.call("picture", "replace", "list", "--file", str(clip))
    assert initial["replacements"] == [] and initial["missing"] == [], initial
    assert cli.call("history", "list")["undo"] == []

    # 2. Dry-run reports both shorter length (held last frame) and black bars without touching the workspace.
    before_ws = cli.workspace.read_text()
    preview = cli.call(
        "picture", "replace", "set",
        "--file", str(clip), "--start", "1.0", "--end", "2.0",
        "--source", str(replacement), "--dry-run",
    )
    assert preview["dryRun"] is True, preview
    assert preview["addsBlackBars"] is True, preview
    assert abs(preview["differenceSeconds"] - (-0.5)) < 0.1, preview
    notice = preview.get("notice", "").lower()
    assert "held" in notice and "black bars" in notice, preview
    assert cli.workspace.read_text() == before_ws

    # 3. Commit replacement, export video and frames; verify pixels inside/outside, held last frame, black bars, and unchanged sound.
    applied = cli.call(
        "picture", "replace", "set",
        "--file", str(clip), "--start", "1.0", "--end", "2.0",
        "--source", str(replacement),
    )
    assert applied["dryRun"] is False and len(applied["replacements"]) == 1, applied

    out_dir = root / "screen-out"
    out_dir.mkdir(parents=True, exist_ok=True)
    exported = cli.call("export", "run", out_dir, "--preset", "custom")
    assert exported["failures"] == 0 and len(exported["jobs"]) == 1, exported
    exported_file = Path(exported["jobs"][0]["output"])
    assert exported_file.is_file()

    def sample_rgb(path: Path, at_seconds: float | None, x: int, y: int) -> tuple[int, int, int]:
        cmd = ["ffmpeg", "-v", "error"]
        if at_seconds is not None:
            cmd += ["-ss", f"{at_seconds:.2f}"]
        cmd += ["-i", str(path), "-frames:v", "1", "-vf", "scale=64:36:flags=neighbor", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
        raw = subprocess.run(cmd, capture_output=True, check=True, timeout=30).stdout
        offset = (y * 64 + x) * 3
        return raw[offset], raw[offset + 1], raw[offset + 2]

    def expect_red(rgb, label):
        r, g, b = rgb
        assert r > 170 and b < 70, (label, rgb)

    def expect_blue(rgb, label):
        r, g, b = rgb
        assert b > 170 and r < 70, (label, rgb)

    def expect_black(rgb, label):
        r, g, b = rgb
        assert r < 30 and g < 30 and b < 30, (label, rgb)

    # Exported video: red outside, blue centre + black pillarbox inside, held last frame at 1.8 s.
    expect_red(sample_rgb(exported_file, 0.50, 32, 18), "video before")
    expect_blue(sample_rgb(exported_file, 1.20, 32, 18), "video inside centre")
    expect_black(sample_rgb(exported_file, 1.20, 4, 18), "video inside left bar")
    expect_blue(sample_rgb(exported_file, 1.80, 32, 18), "video held last frame centre")
    expect_black(sample_rgb(exported_file, 1.80, 4, 18), "video held last frame left bar")
    expect_red(sample_rgb(exported_file, 2.50, 32, 18), "video after")

    # Frame export matches video export at the same timestamps.
    frame_inside = root / "frame-inside.png"
    frame_outside = root / "frame-outside.png"
    cli.call("export", "frame", str(frame_inside), "--time", "1.2")
    cli.call("export", "frame", str(frame_outside), "--time", "0.5")
    expect_blue(sample_rgb(frame_inside, None, 32, 18), "frame inside centre")
    expect_black(sample_rgb(frame_inside, None, 4, 18), "frame inside left bar")
    expect_red(sample_rgb(frame_outside, None, 32, 18), "frame outside")

    # Sound inside the replaced range stays 440 Hz (never mixes in the replacement's 1000 Hz).
    def tone_power(path: Path, start: float, duration: float, freq_hz: float) -> float:
        rate = 48_000
        raw = subprocess.run(
            [
                "ffmpeg", "-hide_banner", "-loglevel", "error",
                "-ss", f"{start:.2f}", "-t", f"{duration:.2f}",
                "-i", str(path), "-ac", "1", "-ar", str(rate), "-f", "f32le", "-",
            ],
            capture_output=True, check=True, timeout=30,
        ).stdout
        samples = struct.unpack(f"<{len(raw) // 4}f", raw)
        assert len(samples) > 1000, len(samples)
        w = 2.0 * math.pi * freq_hz / rate
        coeff = 2.0 * math.cos(w)
        s1 = s2 = 0.0
        for x in samples:
            s0 = x + coeff * s1 - s2
            s2 = s1
            s1 = s0
        power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        return math.sqrt(max(0.0, power)) / len(samples)

    p440 = tone_power(exported_file, 1.20, 0.60, 440.0)
    p1000 = tone_power(exported_file, 1.20, 0.60, 1000.0)
    assert p440 > 0.05 and p440 > p1000 * 10.0, (p440, p1000)

    # 4. Missing replacement video is reported by list and refuses both video and frame export with the file's name.
    moved = root / "screen-step-moved.mov"
    replacement.rename(moved)
    missing_list = cli.call("picture", "replace", "list", "--file", str(clip))
    assert missing_list["missing"] == [str(replacement)], missing_list

    blocked_out = root / "screen-missing-out"
    blocked_out.mkdir(parents=True, exist_ok=True)
    blocked = cli.call("export", "run", blocked_out, "--preset", "custom",
                       expected=("E_EXPORT", 1), return_envelope=True)["result"]
    assert blocked["failures"] == 1 and blocked["jobs"][0]["status"] == "failed", blocked
    assert replacement.name in blocked["jobs"][0].get("error", ""), blocked
    assert not Path(blocked["jobs"][0]["output"]).exists()

    blocked_frame = root / "frame-missing.png"
    frame_err = cli.call("export", "frame", str(blocked_frame), "--time", "1.2", expected=("E_OPERATION", 1))
    assert replacement.name in frame_err, frame_err
    assert not blocked_frame.exists()

    # Reel export with a missing replacement is refused by name.
    blocked_reel = root / "screen-missing-reel.mp4"
    reel_err = cli.call("unify", "run", str(blocked_reel), "--scope", "current", expected=("E_UNIFY", 1))
    assert replacement.name in reel_err, reel_err
    assert not blocked_reel.exists()

    # Damaged replacement video is refused by name when setting.
    damaged = root / "screen-damaged.mov"
    damaged.write_bytes(b"not a valid video container" * 64)
    damaged_err = cli.call(
        "picture", "replace", "set",
        "--file", str(clip), "--start", "1.0", "--end", "2.0",
        "--source", str(damaged),
        expected=("E_MEDIA", 1),
    )
    assert damaged.name in damaged_err, damaged_err

    # 5. Undo restores original picture, redo restores replacement; trimming before the range moves it even without --retime-overlays.
    moved.rename(replacement)
    cli.call("history", "undo")
    assert cli.call("picture", "replace", "list", "--file", str(clip))["replacements"] == []
    cli.call("history", "redo")
    assert len(cli.call("picture", "replace", "list", "--file", str(clip))["replacements"]) == 1

    trimmed_tl = cli.call("timeline", "trim", "0", "--edge", "leading", "--delta", "0.51")
    assert trimmed_tl["trimKind"] == "headTrim", trimmed_tl
    after_trim = cli.call("picture", "replace", "list", "--file", str(clip))
    assert len(after_trim["replacements"]) == 1, after_trim
    trimmed_rep = after_trim["replacements"][0]
    assert abs(trimmed_rep["start"] - 0.5) < 0.05 and abs(trimmed_rep["end"] - 1.5) < 0.05, trimmed_rep
    frame_shifted = root / "frame-after-trim.png"
    frame_past_shifted = root / "frame-past-trim.png"
    cli.call("export", "frame", str(frame_shifted), "--time", "0.8")
    cli.call("export", "frame", str(frame_past_shifted), "--time", "1.7")
    expect_blue(sample_rgb(frame_shifted, None, 32, 18), "frame inside shifted replacement")
    expect_red(sample_rgb(frame_past_shifted, None, 32, 18), "frame past shifted replacement")

    # Other routes use the same edited time: source 0.71 s is before the replacement and 1.71 s is inside it.
    composite = root / "screen.composite.json"
    cli.call("composite", "new", composite, "--screen", clip, "--layout", "screen",
             "--width", "64", "--height", "36", "--fps", "30", without_workspace=True)
    for at, expect in ((0.2, expect_red), (1.2, expect_blue)):
        composite_frame = root / f"composite-{at}.png"
        cli.call("composite", "frame", composite_frame, composite, "--time", at)
        expect(sample_rgb(composite_frame, None, 32, 18), f"composite frame at {at}")
        extracted = root / f"extracted-{at}"
        cli.call("frames", "extract", extracted, "--at", at, "--render", "edited", "--include-frame-fx")
        [extracted_frame] = [path for path in extracted.rglob("*") if path.suffix in (".jpg", ".png")]
        expect(sample_rgb(extracted_frame, None, 32, 18), f"extracted frame at {at}")

    # A recording split into parts shows each part's own piece of the replacement, not all of it squeezed in.
    halves = root / "screen-halves.mov"
    subprocess.run(
        ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=blue:size=32x36:rate=30:duration=1,pad=64:36:0:0:red",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", str(halves)], check=True)
    cli.call("picture", "replace", "set", "--file", clip, "--start", "0.5", "--end", "1.5", "--source", halves)
    parts = json.loads(composite.read_text())
    parts["sources"][0]["region"] = {"rect": {"x": 0, "y": 0, "width": 0.5, "height": 1}}
    split_composite, split_frame = root / "parts.composite.json", root / "parts.png"
    split_composite.write_text(json.dumps(parts))
    cli.call("composite", "frame", split_frame, split_composite, "--time", "1.2")
    for x in (24, 40):
        expect_blue(sample_rgb(split_frame, None, x, 18), f"part of a replaced screen at {x}")
    cli.call("history", "undo")

    # Picking the best frame looks at the replacement too. The clip is flat, so a detailed one wins, inside its range.
    detailed = root / "screen-detailed.mov"
    subprocess.run(
        ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=30:duration=1", "-c:v", "libx264",
         "-pix_fmt", "yuv420p", str(detailed)], check=True)
    cli.call("picture", "replace", "set", "--file", clip, "--start", "0.5", "--end", "1.5", "--source", detailed)
    picked = cli.call("frames", "extract", root / "picked", "--from", "1.6", "--to", "2.9", "--count", "1",
                      "--pick", "best", "--render", "edited", "--dry-run")
    [frame] = picked["picks"]
    # Edited 0.5 to 1.5 s is 1.0 to 2.0 s in the file.
    assert frame["source"] < 2.05, frame
    cli.call("history", "undo")

    removed = cli.call("picture", "replace", "remove", "--file", str(clip), "--all")
    assert removed["removed"] == 1 and removed["replacements"] == [], removed

    # 6. 29.97 fps clip: frame export and video export agree at both snapped edges.
    clip_2997 = root / "screen-2997.mov"
    rep_2997 = root / "screen-2997-rep.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=red:size=64x36:rate=30000/1001:duration=2.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip_2997),
        ],
        check=True,
    )
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=green:size=64x36:rate=30000/1001:duration=1.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(rep_2997),
        ],
        check=True,
    )
    cli.call("media", "add", str(clip_2997))
    cli.call("media", "select", str(clip_2997))
    set_2997 = cli.call(
        "picture", "replace", "set",
        "--file", str(clip_2997), "--start", "0.5", "--end", "1.0",
        "--source", str(rep_2997),
    )
    snapped_start = set_2997["replacement"]["start"]
    snapped_end = set_2997["replacement"]["end"]
    step_2997 = 1001.0 / 30000.0
    out_2997 = root / "screen-2997-out"
    out_2997.mkdir(parents=True, exist_ok=True)
    exp_2997 = cli.call("export", "run", out_2997, "--preset", "custom")
    assert exp_2997["failures"] == 0 and len(exp_2997["jobs"]) == 1, exp_2997
    vid_2997 = Path(exp_2997["jobs"][0]["output"])

    raw_frames = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(vid_2997), "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
        capture_output=True, check=True, timeout=30,
    ).stdout
    frame_bytes = 64 * 36 * 3
    frame_count = len(raw_frames) // frame_bytes
    assert frame_count >= 45, frame_count

    def video_frame_rgb(index: int) -> tuple[int, int, int]:
        offset = index * frame_bytes + (18 * 64 + 32) * 3
        return raw_frames[offset], raw_frames[offset + 1], raw_frames[offset + 2]

    def expect_green(rgb, label):
        r, g, b = rgb
        assert g > 110 and r < 70 and b < 70, (label, rgb)

    start_idx = round(snapped_start / step_2997)
    end_idx = round(snapped_end / step_2997)
    for label, idx, is_replaced in [
        ("29.97 before start", start_idx - 1, False),
        ("29.97 at start", start_idx, True),
        ("29.97 before end", end_idx - 1, True),
        ("29.97 at end", end_idx, False),
    ]:
        t = (idx + 0.25) * step_2997
        frame_path = root / f"frame-2997-{idx}.png"
        cli.call("export", "frame", str(frame_path), "--time", f"{t:.6f}")
        v_rgb = video_frame_rgb(idx)
        f_rgb = sample_rgb(frame_path, None, 32, 18)
        check = expect_green if is_replaced else expect_red
        check(v_rgb, f"video {label}")
        check(f_rgb, f"frame {label}")


@scenario(name="transcript_editing", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("timeline", "transcript"))
def transcript_editing(cli, root):
    """Transcript analyze, show, filler/pause/selection review, apply, stale rejection, and single-step undo."""
    clip = root / "dialogue.mp4"
    # 4.0 s 24fps clip: voiced tone 0..1.5s, silence 1.5..3.0s, voiced tone 3.0..4.0s.
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "color=c=#224466:s=64x36:r=24:d=4.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.5",
            "-f", "lavfi", "-i", "anullsrc=channel_layout=mono:sample_rate=48000:duration=1.5",
            "-f", "lavfi", "-i", "sine=frequency=520:sample_rate=48000:duration=1.0",
            "-filter_complex", "[1:a][2:a][3:a]concat=n=3:v=0:a=1[a]",
            "-map", "0:v", "-map", "[a]",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-shortest", str(clip),
        ],
        check=True,
        timeout=30,
    )
    original_digest = digest(clip)

    fixture = root / "transcript-fixture.json"
    fixture.write_text(json.dumps({
        "language": "en-GB",
        "tokens": [
            {"id": "t0001", "text": "We", "startSeconds": 0.10, "endSeconds": 0.40, "confidence": 0.96},
            {"id": "t0002", "text": "uh", "startSeconds": 0.50, "endSeconds": 0.85, "confidence": 0.94},
            {"id": "t0003", "text": "left", "startSeconds": 0.95, "endSeconds": 1.40, "confidence": 0.97},
            {"id": "t0004", "text": "early.", "startSeconds": 3.10, "endSeconds": 3.80, "confidence": 0.95},
        ],
    }))
    env_overrides = {"LUTTY_TRANSCRIPT_FIXTURE": str(fixture)}

    cli.call("workspace", "init")
    cli.call("media", "add", clip)
    cli.call("media", "select", clip)
    lock_path = Path(str(cli.workspace) + ".lock")
    initial_timeline = cli.call("timeline", "inspect")
    initial_duration = initial_timeline["totalDuration"]
    assert len(initial_timeline["segments"]) == 1, initial_timeline

    # 1. Analyze caches on first run and hits cache on second, without touching the workspace or shared AnalysisCache.
    lock_path.unlink(missing_ok=True)
    baseline = digest(cli.workspace)
    first = cli.call("transcript", "analyze", "--language", "en-GB", env_overrides=env_overrides)
    assert not lock_path.exists()
    assert digest(cli.workspace) == baseline
    assert first["status"] == "ready" and first["tokenCount"] == 4 and first["cacheHit"] is False, first
    shared_cache = cli.call("analysis", "status", "--feature", "speech.transcript", without_workspace=True)
    assert shared_cache["stats"]["entries"] == 0, shared_cache

    second = cli.call("transcript", "analyze", "--language", "en-GB", env_overrides=env_overrides)
    assert second["cacheHit"] is True and second["analysisKey"] == first["analysisKey"], second

    # 2. Show lists rational source and edited ranges and marks the filler token.
    shown = cli.call("transcript", "show", env_overrides=env_overrides)
    assert shown["totalTokens"] == 4 and shown["nextAfter"] is None, shown
    tokens_by_id = {tok["id"]: tok for tok in shown["tokens"]}
    assert tokens_by_id["t0002"]["isFiller"] is True and tokens_by_id["t0002"]["visible"] is True
    assert "timescale" in tokens_by_id["t0001"]["sourceRange"]["start"]

    # 3. Review fillers (unchecked by default) and apply one cut as one undoable step.
    filler_review = cli.call("transcript", "review", "fillers", env_overrides=env_overrides)
    assert filler_review["fillerSuggestionsAvailable"] is True
    assert len(filler_review["proposals"]) == 1, filler_review
    filler_prop = filler_review["proposals"][0]
    filler_id = filler_prop["id"]
    assert filler_prop["checked"] is False and filler_prop["enabled"] is True
    assert filler_prop["frames"] == 9, filler_prop
    filler_review_path = root / "filler-review.json"
    filler_review_path.write_text(json.dumps(filler_review))

    applied_filler = cli.call("transcript", "apply", filler_review_path, "--ids", filler_id, env_overrides=env_overrides)
    assert applied_filler["historyLabel"] == "Remove Filler Words", applied_filler
    assert abs((initial_duration - applied_filler["editedDuration"]) - filler_prop["durationSeconds"]) < 0.01, applied_filler
    tl_after_filler = cli.call("timeline", "inspect")
    assert len(tl_after_filler["segments"]) == 2
    assert abs(tl_after_filler["totalDuration"] - applied_filler["editedDuration"]) < 0.01

    # Stale review must be rejected once the timeline has changed.
    cli.call("transcript", "apply", filler_review_path, "--ids", filler_id, expected=("E_OPERATION", 1), env_overrides=env_overrides)

    after_filler_show = cli.call("transcript", "show", env_overrides=env_overrides)
    after_by_id = {tok["id"]: tok for tok in after_filler_show["tokens"]}
    assert after_by_id["t0002"]["visible"] is False and after_by_id["t0002"]["editedRange"] is None
    assert after_by_id["t0003"]["visible"] is True

    # 4. Review pauses detects the real 1.5 s silent gap between "left" and "early." and checks it by default.
    pause_review = cli.call("transcript", "review", "pauses", "--min-pause", "1.0", env_overrides=env_overrides)
    assert len(pause_review["proposals"]) == 1, pause_review
    pause_prop = pause_review["proposals"][0]
    pause_id = pause_prop["id"]
    assert pause_prop["checked"] is True and pause_prop["enabled"] is True
    assert pause_prop["frames"] >= 30, pause_prop
    pause_review_path = root / "pause-review.json"
    pause_review_path.write_text(json.dumps(pause_review))

    applied_pause = cli.call("transcript", "apply", pause_review_path, "--ids", pause_id, env_overrides=env_overrides)
    assert applied_pause["historyLabel"] == "Remove Long Pauses", applied_pause
    assert abs((applied_filler["editedDuration"] - applied_pause["editedDuration"]) - pause_prop["durationSeconds"]) < 0.01, applied_pause
    tl_after_pause = cli.call("timeline", "inspect")
    assert len(tl_after_pause["segments"]) == 3
    assert abs(tl_after_pause["totalDuration"] - applied_pause["editedDuration"]) < 0.01

    # A take recorded as separate files can't be cut in one of them. One whose other file is gone can.
    take, screen = root / "session.json", root / "screen.mov"
    take.write_text(json.dumps({"streams": {"camera": {"fileName": clip.name}, "screen": {"fileName": screen.name}}}))
    screen.write_bytes(b"screen")
    select = ("transcript", "review", "selection", "--from", "t0001", "--through", "t0001")
    refused = cli.call(*select, expected=("E_OPERATION", 1), env_overrides=env_overrides)
    assert screen.name in refused, refused
    screen.unlink()
    cli.call(*select, env_overrides=env_overrides)
    take.unlink()

    # 5. Review and apply a spoken selection, then verify single-step undo restores cuts and exact duration.
    sel_review = cli.call("transcript", "review", "selection", "--from", "t0001", "--through", "t0001", env_overrides=env_overrides)
    assert len(sel_review["proposals"]) == 1, sel_review
    sel_prop = sel_review["proposals"][0]
    sel_id = sel_prop["id"]
    sel_review_path = root / "selection-review.json"
    sel_review_path.write_text(json.dumps(sel_review))

    applied_sel = cli.call("transcript", "apply", sel_review_path, "--ids", sel_id, env_overrides=env_overrides)
    assert applied_sel["historyLabel"] == "Delete Spoken Selection", applied_sel
    assert abs((applied_pause["editedDuration"] - applied_sel["editedDuration"]) - sel_prop["durationSeconds"]) < 0.01, applied_sel
    after_sel_show = cli.call("transcript", "show", env_overrides=env_overrides)
    after_sel_by_id = {tok["id"]: tok for tok in after_sel_show["tokens"]}
    assert after_sel_by_id["t0001"]["visible"] is False and after_sel_by_id["t0001"]["editedRange"] is None

    hist = cli.call("history", "list")
    assert len(hist["undo"]) == 3, hist
    assert [entry["label"] for entry in hist["undo"][:3]] == [
        "Delete Spoken Selection",
        "Remove Long Pauses",
        "Remove Filler Words",
    ], hist

    cli.call("history", "undo")
    cli.call("history", "undo")
    cli.call("history", "undo")
    restored = cli.call("transcript", "show", env_overrides=env_overrides)
    assert all(tok["visible"] is True for tok in restored["tokens"]), restored
    restored_timeline = cli.call("timeline", "inspect")
    assert len(restored_timeline["segments"]) == 1, restored_timeline
    assert abs(restored_timeline["totalDuration"] - initial_duration) < 0.01, (restored_timeline, initial_duration)

    # 6. Save captions and the transcript. Their words and times are the edited video's.
    file_fixture = root / "file-fixture.json"
    file_fixture.write_text(json.dumps({
        "language": "en-GB",
        "tokens": [
            {"text": "Open", "startSeconds": 0.10, "endSeconds": 0.40},
            {"text": "um", "startSeconds": 0.42, "endSeconds": 0.80},
            {"text": "the", "startSeconds": 0.80, "endSeconds": 1.20},
            {"text": "file.", "startSeconds": 1.25, "endSeconds": 1.60},
            {"text": "Then", "startSeconds": 2.60, "endSeconds": 2.80},
            {"text": "save", "startSeconds": 2.85, "endSeconds": 3.30},
            {"text": "it.", "startSeconds": 3.35, "endSeconds": 3.70},
        ],
    }))
    file_env = {"LUTTY_TRANSCRIPT_FIXTURE": str(file_fixture)}
    vtt = root / "dialogue.vtt"
    markdown = root / "dialogue.md"

    def export(kind, path, *flags, expected=None):
        return cli.call("transcript", "export", "--format", kind, "--output", path, *flags,
                        env_overrides=file_env, expected=expected)

    def captions():
        export("vtt", vtt, "--overwrite")
        return vtt.read_text(encoding="utf-8")

    # Nothing is written before the clip is transcribed.
    assert "transcript analyze" in export("vtt", vtt, expected=("E_OPERATION", 1))
    assert not vtt.exists()
    cli.call("transcript", "analyze", env_overrides=file_env)

    # Cut 0.5 to 0.875 s: most of "um" goes, and most of "the" stays.
    cli.call("timeline", "split", "0.5")
    cut_out = cli.call("timeline", "split", "0.875")["segments"][1]
    assert cut_out["sourceStart"] == 0.5 and cut_out["sourceEnd"] == 0.875, cut_out
    cli.call("timeline", "delete", cut_out["id"])
    before_export = digest(cli.workspace)
    saved = export("vtt", vtt)
    assert saved["output"] == str(vtt) and saved["format"] == "vtt", saved
    after_cut = ("WEBVTT\n\n00:00:00.100 --> 00:00:01.225\nOpen the file.\n\n"
                 "00:00:02.225 --> 00:00:03.325\nThen save it.\n")
    assert vtt.read_text(encoding="utf-8") == after_cut
    found = cli.call("frames", "find", "--srt", vtt, without_workspace=True)
    assert not found["warnings"], found
    assert [(cue["start"], cue["end"], cue["text"]) for cue in found["matches"]] == [
        (0.1, 1.225, "Open the file."), (2.225, 3.325, "Then save it."),
    ], found
    export("markdown", markdown)
    assert markdown.read_text(encoding="utf-8") == (
        "# dialogue\n\n**00:00:00** Open the file.\n\n**00:00:02** Then save it.\n"
    )

    # A file already there stays without --overwrite, and the extension must match the format.
    vtt.write_text("mine")
    export("vtt", vtt, expected=("E_EXISTS", 1))
    assert vtt.read_text() == "mine"
    export("vtt", clip, "--overwrite", expected=("E_USAGE", 2))
    assert captions() == after_cut

    # --overwrite only replaces a normal file, and a folder that isn't there is named.
    blocked, link = root / "folder.vtt", root / "link.vtt"
    blocked.mkdir()
    link.symlink_to(vtt)
    for item in (blocked, link):
        refused = export("vtt", item, "--overwrite", expected=("E_IO", 1))
        assert item.name in refused and "can’t be replaced" in refused, refused
    assert link.is_symlink() and vtt.read_text(encoding="utf-8") == after_cut
    blocked.rmdir()
    link.unlink()
    for flags in ((), ("--overwrite",)):
        refused = export("vtt", root / "nowhere" / "a.vtt", *flags, expected=("E_IO", 1))
        assert "“nowhere”" in refused, refused
    assert digest(cli.workspace) == before_export

    # Captions follow the sound where it is cut earlier (J) or later (L) than the picture: 0.3 s more of "um" is heard
    # in place of "Open", then all of "um" in place of "the".
    cli.call("timeline", "audio-split", "set", "0", "-0.3")
    j_cut = captions()
    assert "\n\n00:00:00.200 --> 00:00:01.225\num the file.\n\n" in j_cut, j_cut
    cli.call("history", "undo")
    cli.call("timeline", "audio-split", "set", "0", "0.3")
    l_cut = captions()
    assert "\n\n00:00:00.100 --> 00:00:01.225\nOpen um file.\n\n" in l_cut, l_cut
    cli.call("history", "undo")

    # A muted video has no words to save.
    cli.call("audio", "set", '{"muted":true}')
    assert "muted or removed" in export("vtt", vtt, "--overwrite", expected=("E_OPERATION", 1))
    cli.call("history", "undo")
    assert captions() == after_cut

    # A freeze and a slower shot move the words after them. A word with a freeze inside it is timed where most of it is.
    cli.call("timeline", "freeze", "2.0", "--duration", "0.5")
    assert "00:00:02.725 --> 00:00:03.825\nThen save it.\n" in captions()
    cli.call("history", "undo")
    cli.call("timeline", "freeze", "2.64", "--duration", "0.8")
    held = captions()
    assert held.endswith("\n\n00:00:02.225 --> 00:00:03.225\nThen\n\n"
                         "00:00:03.425 --> 00:00:04.425\nsave it.\n"), held
    cli.call("history", "undo")
    cli.call("timeline", "speed", "1", "0.5")
    slowed = captions()
    assert slowed == ("WEBVTT\n\n00:00:00.100 --> 00:00:01.950\nOpen the file.\n\n"
                      "00:00:03.950 --> 00:00:06.150\nThen save it.\n"), slowed

    # Words in a silent shot are left out. With none left, the file already there is unchanged.
    cli.call("timeline", "speed", "1", "1", "--pitch", "mute")
    only_first = captions()
    assert only_first == "WEBVTT\n\n00:00:00.100 --> 00:00:01.100\nOpen\n", only_first
    cli.call("timeline", "speed", "0", "1", "--pitch", "mute")
    assert "can be heard" in export("vtt", vtt, "--overwrite", expected=("E_OPERATION", 1))
    assert vtt.read_text(encoding="utf-8") == only_first

    # A virtual copy in a project saves its own cut under its own name, from the original's transcript.
    shoot = root / "shoot"
    shoot.mkdir()
    original = shoot / clip.name
    shutil.copy(clip, original)
    project = root / "Shoot.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", "--folder", shoot, without_workspace=True)

    def in_project(*args):
        return cli.call("--project", project, *args, without_workspace=True, env_overrides=file_env)

    in_project("transcript", "analyze", "--file", original)
    copy = in_project("media", "copy", "create", "--name", "Short", "--file", original)["copies"][0]["file"]
    in_project("media", "select", copy)
    in_project("timeline", "split", "0.5")
    in_project("timeline", "delete", in_project("timeline", "inspect")["segments"][0]["id"])
    for file, expected in (
        (copy, "# dialogue - Short\n\n**00:00:00** um the file.\n\n**00:00:02** Then save it.\n"),
        (original, "# dialogue\n\n**00:00:00** Open um the file.\n\n**00:00:02** Then save it.\n"),
    ):
        in_project("transcript", "export", "--format", "markdown", "--output", markdown, "--file", file, "--overwrite")
        assert markdown.read_text(encoding="utf-8") == expected, markdown.read_text(encoding="utf-8")

    # A transcript of an earlier version of the file isn't used.
    os.utime(clip, (1, 1))
    assert "version of the video" in export("vtt", vtt, "--overwrite", expected=("E_OPERATION", 1))
    assert vtt.read_text(encoding="utf-8") == only_first
    assert sorted(path.name for path in root.glob("*.vtt")) == ["dialogue.vtt"]
    assert digest(clip) == original_digest
