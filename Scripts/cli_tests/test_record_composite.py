"""Record, record tray, layout studio, composite, composite regions, and streaming CLI scenarios."""

from __future__ import annotations

import json
import os
import re
from pathlib import Path
import shutil
import signal
import struct
import subprocess
import time
from uuid import uuid4
import zlib

from .fixtures import (
    make_video,
    write_alpha_cutout_ring_png,
    write_solid_png,
    write_solid_rgba_png,
    write_tone_wav,
)
from .harness import CLI, ROOT, cli_path, digest, probe, scenario


@scenario(name="record_cli", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("record",))
def record_cli(cli, root):
    # 1. composite layouts returns all 9 built-in layouts without a workspace
    layouts_res = cli.call("composite", "layouts", without_workspace=True)
    layouts = layouts_res["layouts"]
    assert len(layouts) == 9, layouts_res
    assert [layout["id"] for layout in layouts] == [
        "presenter", "presenter-thumbnail", "side-by-side", "screen",
        "picture-in-picture", "camera", "camera-panel", "two-up", "title-card",
    ], layouts
    assert [layout["number"] for layout in layouts] == list(range(1, 10)), layouts

    # 2. record devices returns JSON with expected top-level keys without a workspace or hardware assertions
    devices = cli.call("record", "devices", without_workspace=True)
    assert {"permissions", "cameras", "microphones", "screen"} <= set(devices.keys()), devices
    assert isinstance(devices["cameras"], list), devices
    assert isinstance(devices["microphones"], list), devices
    assert isinstance(devices["screen"], dict) and "available" in devices["screen"], devices
    for cam in devices["cameras"]:
        assert isinstance(cam.get("supportsHDR"), bool), cam
    # A microphone's formats are its own: the rate and channels macOS says it runs at are among them.
    audio = json.loads(subprocess.run(["system_profiler", "-json", "SPAudioDataType"], capture_output=True, text=True,
                                      check=True, timeout=60).stdout)
    running = {item["_name"]: item for group in audio["SPAudioDataType"] for item in group.get("_items", [])}
    for mic in devices["microphones"]:
        assert "inputChannelCount" in mic and (mic["inputChannelCount"] is None or isinstance(mic["inputChannelCount"], int)), mic
        formats = [(entry["sampleRate"], entry["channels"]) for entry in mic["formats"]]
        assert formats == sorted(set(formats)) and all(rate > 0 and channels > 0 for rate, channels in formats), mic
        now = running.get(mic["name"], {})
        if formats and "coreaudio_device_input" in now:
            assert (int(now["coreaudio_device_srate"]), int(now["coreaudio_device_input"])) in formats, (mic, now)

    # 3. record plan writes nothing to disk, reports files, estimate, and missing-attachment warnings
    sessions_root = root / "record-sessions"
    sessions_root.mkdir()
    missing_bg = root / "missing-bg.mp4"
    existing_slide = root / "slides, final.mp4"
    existing_slide.write_bytes(b"placeholder")
    missing_demo = root / "missing-demo.mov"
    plan = cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--microphone", "mic-test",
        "--display", "1",
        "--system-audio",
        "--voice-wav",
        "--background", missing_bg,
        "--content", existing_slide,
        "--content", missing_demo,
        "--layout", "presenter",
        "--screen-fps", "60",
        "--folder", sessions_root,
        "--name", "CLI Demo",
        without_workspace=True,
    )
    assert list(sessions_root.iterdir()) == [], "record plan must not write any files or directories"
    file_names = [entry["fileName"] for entry in plan["files"]]
    assert file_names == ["camera.mov", "screen.mov", "voice.wav"], plan
    assert plan["estimatedBytesPerMinute"] > 0, plan
    assert plan["nextTakeNumber"] == 1 and plan["takeFolderName"] == "Take 1", plan
    assert any(str(missing_bg) in warning for warning in plan["warnings"]), plan["warnings"]
    assert any(str(missing_demo) in warning for warning in plan["warnings"]), plan["warnings"]
    attachments_by_path = {item["path"]: item for item in plan["attachments"]}
    assert attachments_by_path[str(missing_bg)]["exists"] is False, plan["attachments"]
    assert attachments_by_path[str(existing_slide)]["exists"] is True, plan["attachments"]
    assert attachments_by_path[str(missing_demo)]["exists"] is False, plan["attachments"]
    assert len(attachments_by_path) == 3, plan["attachments"]
    cli.call("record", "plan", "--microphone", "mic-test", "--content", "", "--folder", sessions_root,
             expected=("E_USAGE", 2), without_workspace=True)

    # record plan with --app + --display pairing and Stage 4 flags (--pointer-log, --hide-cursor)
    stage4_plan = cli.call(
        "record", "plan",
        "--app", "com.apple.Keynote",
        "--display", "1",
        "--pointer-log",
        "--hide-cursor",
        "--folder", sessions_root,
        "--name", "Keynote Demo",
        without_workspace=True,
    )
    assert stage4_plan["recordPointerLog"] is True, stage4_plan
    assert stage4_plan["showsCursor"] is False, stage4_plan
    assert stage4_plan["settings"]["recordPointerLog"] is True, stage4_plan["settings"]
    assert stage4_plan["settings"]["showsCursor"] is False, stage4_plan["settings"]
    assert stage4_plan["settings"]["screen"]["kind"] == "application", stage4_plan["settings"]["screen"]
    assert stage4_plan["settings"]["screen"]["bundleIdentifier"] == "com.apple.Keynote", stage4_plan["settings"]["screen"]
    assert stage4_plan["settings"]["screen"]["displayID"] == 1, stage4_plan["settings"]["screen"]
    assert stage4_plan["microphoneChannelMode"] == "mono" and stage4_plan["cameraHDR"] is False, stage4_plan

    # record plan with --mic-channels and --hdr flags (Plan 64, UX-290)
    pro_plan = cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--microphone", "mic-test",
        "--mic-channels", "stereo",
        "--hdr", "on",
        "--folder", sessions_root,
        "--name", "Pro Audio HDR",
        without_workspace=True,
    )
    assert pro_plan["microphoneChannelMode"] == "stereo" and pro_plan["cameraHDR"] is True, pro_plan
    assert pro_plan["settings"]["microphoneChannelMode"] == "stereo", pro_plan["settings"]
    assert pro_plan["settings"]["cameraHDR"] is True, pro_plan["settings"]
    cli.call(
        "record", "plan",
        "--microphone", "mic-test",
        "--mic-channels", "quad",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--hdr", "maybe",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    # Reject --window combined with --display or --app
    cli.call(
        "record", "plan",
        "--window", "42",
        "--display", "1",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "record", "plan",
        "--window", "42",
        "--app", "com.apple.Keynote",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    # record plan with no sources fails with E_USAGE
    cli.call("record", "plan", "--folder", sessions_root, expected=("E_USAGE", 2), without_workspace=True)

    # record plan with unknown layout fails with E_USAGE
    cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--layout", "not-a-real-layout",
        "--folder", sessions_root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    # 4. record session show validates a v1 synthetic take folder (backward compatibility)
    take_dir = root / "Synthetic 2026-12-04" / "Take 1"
    take_dir.mkdir(parents=True)
    voice_file = take_dir / "voice.wav"
    voice_file.write_bytes(b"RIFF\x24\x00\x00\x00WAVE")
    manifest = {
        "version": 1,
        "id": str(uuid4()),
        "name": "Synthetic",
        "takeNumber": 1,
        "createdAt": "2026-12-04T15:30:00Z",
        "status": "completed",
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 3000000000,
        },
        "streams": {
            "microphone": {
                "kind": "microphone",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "voice.wav",
                "container": "wav",
                "isFragmented": False,
                "timing": {
                    "firstSampleNanoseconds": 1005000000,
                    "lastSampleNanoseconds": 2995000000,
                    "startOffsetNanoseconds": 5000000,
                    "durationNanoseconds": 1990000000,
                    "isVariableFrameRate": False,
                },
                "audio": {
                    "content": "microphone",
                    "codec": "pcm",
                    "sampleRate": 48000,
                    "channels": 1,
                },
                "sourceDevice": {
                    "deviceID": "mic-1",
                    "displayName": "Test Mic",
                },
            }
        },
    }
    (take_dir / "session.json").write_text(json.dumps(manifest))

    shown = cli.call("record", "session", "show", take_dir, without_workspace=True)
    assert shown["validation"]["valid"] is True, shown
    assert shown["validation"]["streamCount"] == 1, shown
    assert shown["validation"]["allDeclaredFilesReadable"] is True, shown
    assert shown["manifest"]["name"] == "Synthetic", shown
    assert shown["manifest"]["takeNumber"] == 1, shown

    # 5. v2 synthetic session.json with layoutID, attachments, and cues round-trips through record session show
    v2_take_dir = root / "SyntheticV2 2026-12-05" / "Take 1"
    v2_take_dir.mkdir(parents=True)
    (v2_take_dir / "voice.wav").write_bytes(b"RIFF\x24\x00\x00\x00WAVE")
    v2_manifest = {
        "version": 2,
        "id": str(uuid4()),
        "name": "Synthetic V2",
        "takeNumber": 1,
        "createdAt": "2026-12-05T07:00:00Z",
        "status": "completed",
        "layoutID": "side-by-side",
        "attachments": [
            {
                "role": "background",
                "index": 0,
                "originalPath": "/tmp/beach.mp4",
                "copiedFileName": "attachments/beach.mp4",
            },
            {
                "role": "content",
                "index": 0,
                "originalPath": "/tmp/missing.mov",
                "copyError": "Attachment file not found",
            },
        ],
        "cues": [
            {"kind": {"kind": "mark"}, "clockNanoseconds": 1000000000},
            {"kind": {"kind": "layout", "number": 3}, "clockNanoseconds": 1500000000},
            {"kind": {"kind": "focus-next"}, "clockNanoseconds": 2000000000},
            {"kind": {"kind": "content-start", "index": 0}, "clockNanoseconds": 2500000000},
            {"kind": {"kind": "redo-from-here"}, "clockNanoseconds": 3000000000},
        ],
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 3000000000,
        },
        "streams": manifest["streams"],
    }
    (v2_take_dir / "session.json").write_text(json.dumps(v2_manifest))

    shown_v2 = cli.call("record", "session", "show", v2_take_dir, without_workspace=True)
    assert shown_v2["validation"]["valid"] is True, shown_v2
    assert shown_v2["validation"]["version"] == 2, shown_v2
    assert shown_v2["validation"]["layoutID"] == "side-by-side", shown_v2
    assert shown_v2["validation"]["attachmentCount"] == 2, shown_v2
    assert shown_v2["validation"]["cueCount"] == 5, shown_v2
    assert shown_v2["manifest"]["layoutID"] == "side-by-side", shown_v2
    assert shown_v2["manifest"]["attachments"] == v2_manifest["attachments"], shown_v2
    assert shown_v2["manifest"]["cues"] == v2_manifest["cues"], shown_v2

    # 5b. Check that record session show reports pointerLogFileName when present
    v2_ptr_dir = root / "PointerTake 2026-12-05" / "Take 1"
    v2_ptr_dir.mkdir(parents=True)
    (v2_ptr_dir / "voice.wav").write_bytes(b"RIFF\x24\x00\x00\x00WAVE")
    (v2_ptr_dir / "pointer.ndjson").write_text('{"clockNanoseconds":100000000,"x":0.5,"y":0.5,"displayID":1}\n')
    ptr_manifest = dict(v2_manifest)
    ptr_manifest["id"] = str(uuid4())
    ptr_manifest["name"] = "PointerTake"
    ptr_manifest["pointerLogFileName"] = "pointer.ndjson"
    (v2_ptr_dir / "session.json").write_text(json.dumps(ptr_manifest))
    shown_ptr = cli.call("record", "session", "show", v2_ptr_dir, without_workspace=True)
    assert shown_ptr["validation"]["valid"] is True, shown_ptr
    assert shown_ptr["validation"]["pointerLogFileName"] == "pointer.ndjson", shown_ptr
    assert shown_ptr["manifest"]["pointerLogFileName"] == "pointer.ndjson", shown_ptr

    # Missing folder fails with E_IO; invalid manifest fails with E_INVALID
    cli.call("record", "session", "show", root / "does-not-exist", expected=("E_IO", 1), without_workspace=True)
    bad_dir = root / "bad-take"
    bad_dir.mkdir()
    (bad_dir / "session.json").write_text("{not valid json")
    cli.call("record", "session", "show", bad_dir, expected=("E_INVALID", 1), without_workspace=True)

    # 6. record session recover repairs a SIGKILL-unfinalized WAV in an in-progress take and updates session.json
    recover_dir = root / "Recoverable 2026-12-05" / "Take 1"
    recover_dir.mkdir(parents=True)
    expected_frames = 4800
    pcm_payload = struct.pack(f"<{expected_frames}f", *([0.125] * expected_frames))
    # Build a 44-byte Float32 PCM WAV with zeroed RIFF and data chunk sizes plus 3 trailing partial-frame bytes.
    unfinalized_wav = (
        b"RIFF" + struct.pack("<I", 0) + b"WAVE"
        + b"fmt " + struct.pack("<IHHIIHH", 16, 3, 1, 48000, 192000, 4, 32)
        + b"data" + struct.pack("<I", 0)
        + pcm_payload
        + b"\xAB\xCD\xEF"
    )
    recover_wav = recover_dir / "voice.wav"
    recover_wav.write_bytes(unfinalized_wav)
    in_progress_manifest = {
        "version": 2,
        "id": str(uuid4()),
        "name": "Recoverable",
        "takeNumber": 1,
        "createdAt": "2026-12-05T08:00:00Z",
        "status": "in-progress",
        "layoutID": "presenter",
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
        },
        "streams": {
            "microphone": {
                "kind": "microphone",
                "status": "recording",
                "writerOutcome": "unfinalized",
                "fileName": "voice.wav",
                "container": "wav",
                "isFragmented": False,
                "timing": {
                    "firstSampleNanoseconds": 1020000000,
                    "startOffsetNanoseconds": 20000000,
                    "isVariableFrameRate": False,
                },
                "audio": {
                    "content": "microphone",
                    "codec": "pcm",
                    "sampleRate": 48000,
                    "channels": 1,
                },
                "sourceDevice": {
                    "deviceID": "mic-1",
                    "displayName": "Test Mic",
                },
            }
        },
    }
    (recover_dir / "session.json").write_text(json.dumps(in_progress_manifest))

    recovered = cli.call("record", "session", "recover", recover_dir, without_workspace=True)
    assert recovered["validation"]["valid"] is True, recovered
    assert recovered["validation"]["status"] == "partially-recovered", recovered
    assert recovered["manifest"]["status"] == "partially-recovered", recovered
    assert recovered["validation"]["allDeclaredFilesReadable"] is True, recovered
    assert len(recovered["validation"]["streams"]) == 1, recovered
    mic_stream = recovered["validation"]["streams"][0]
    assert mic_stream["kind"] == "microphone", mic_stream
    assert mic_stream["status"] == "partially-recovered", mic_stream
    assert mic_stream["codecPlayability"] == "playable", mic_stream
    assert mic_stream["byteCount"] == 44 + len(pcm_payload), mic_stream
    # Verify WAV header sizes were actually repaired and trailing partial bytes truncated.
    repaired_bytes = recover_wav.read_bytes()
    assert len(repaired_bytes) == 44 + len(pcm_payload), len(repaired_bytes)
    assert struct.unpack("<I", repaired_bytes[4:8])[0] == 36 + len(pcm_payload)
    assert struct.unpack("<I", repaired_bytes[40:44])[0] == len(pcm_payload)
    # Persisted session.json reflects recovered state and re-running recover is rejected.
    shown_recovered = cli.call("record", "session", "show", recover_dir, without_workspace=True)
    assert shown_recovered["manifest"]["status"] == "partially-recovered", shown_recovered
    cli.call("record", "session", "recover", recover_dir, expected=("E_RECORD", 1), without_workspace=True)
    cli.call("record", "session", "recover", root / "does-not-exist", expected=("E_IO", 1), without_workspace=True)

    # 6b. record run, with a made-up microphone (debug CLI only) in place of a real one.
    def record_run(behaviour, name):
        command = [cli.binary, "--json", "record", "run", "--microphone", "mic-test", "--voice-wav",
                   "--folder", str(sessions_root), "--name", name, "--duration", "60"]
        return subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                env=cli.env({"LUTTY_TEST_RECORD_MICROPHONE": behaviour}))

    # Every source failing is an error, which says where the finished take is.
    process = record_run("fault", "Unplugged")
    stdout, _ = process.communicate(timeout=30)
    envelope = json.loads(stdout)
    assert process.returncode == 1 and envelope["error"]["code"] == "E_RECORD", (process.returncode, envelope)
    message, take = envelope["error"]["message"], Path(envelope["result"]["takeDirectory"])
    assert "The test microphone was unplugged. What was recorded is in " in message and str(take) in message, message
    assert take.is_relative_to(cli_path(sessions_root)) and (take / "voice.wav").stat().st_size > 44, list(take.iterdir())
    kept = cli.call("record", "session", "show", take, without_workspace=True)
    assert kept["validation"]["valid"] and envelope["result"]["session"]["streams"], (kept, envelope)

    # The first Ctrl-C finishes the files. The second stops at once, and the take can still be recovered.
    process = record_run("slow", "Interrupted")
    try:
        deadline = time.monotonic() + 30
        # The take notes its first sound in session.json, and only then is there something to recover.
        def recording():
            return any(json.loads(manifest.read_text())["streams"]["microphone"]["status"] != "pending"
                       for manifest in sessions_root.glob("*Interrupted*/*/session.json"))

        while not recording():
            assert process.poll() is None and time.monotonic() < deadline, "the recording did not start"
            time.sleep(0.05)
        process.send_signal(signal.SIGINT)
        assert process.stderr.readline().strip() == "Finishing the recording. Press Ctrl-C again to stop at once."
        assert process.stderr.readline().strip() == "Test microphone stopping"
        process.send_signal(signal.SIGINT)
        assert process.wait(timeout=5) == -signal.SIGINT, process.returncode
    finally:
        if process.poll() is None:
            process.kill()
        process.communicate(timeout=5)
    take = next(sessions_root.glob("*Interrupted*/*/session.json")).parent
    repaired = cli.call("record", "session", "recover", take, without_workspace=True)
    assert repaired["validation"]["valid"] and repaired["validation"]["allDeclaredFilesReadable"], repaired
    assert repaired["validation"]["streams"][0]["byteCount"] > 44, repaired

    # 7. Unmounted /Volumes/<name> target warns in record plan and fails cleanly in record run
    missing_volume_folder = "/Volumes/NonexistentLUTTYHardeningVolume/Takes"
    unmounted_plan = cli.call(
        "record", "plan",
        "--camera", "cam-test",
        "--folder", missing_volume_folder,
        "--name", "External Drive Check",
        without_workspace=True,
    )
    assert any("not mounted" in warning.lower() for warning in unmounted_plan["warnings"]), unmounted_plan["warnings"]
    cli.call(
        "record", "run",
        "--camera", "cam-test",
        "--folder", missing_volume_folder,
        "--duration", "0.2",
        expected=("E_IO", 1),
        without_workspace=True,
    )

    # 8. Quick Capture (Plan 118): help, status, --plan-only dry run, validation, and menu bar settings
    quick_help = subprocess.run(
        [cli.binary, "record", "quick", "--help"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert quick_help.returncode == 0, (quick_help.returncode, quick_help.stdout, quick_help.stderr)
    assert "record quick --mode last|desktop|all|window" in quick_help.stdout, quick_help.stdout

    quick_status_help = subprocess.run(
        [cli.binary, "record", "quick", "status", "--help"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert quick_status_help.returncode == 0, (quick_status_help.returncode, quick_status_help.stdout, quick_status_help.stderr)
    assert "record quick status [--folder PATH]" in quick_status_help.stdout, quick_status_help.stdout

    quick_settings_dir = root / "quick-capture-settings"
    quick_settings_dir.mkdir()
    quick_env = {"LUTTY_SETTINGS_DIR": str(quick_settings_dir)}

    quick_status = cli.call(
        "record", "quick", "status",
        "--folder", sessions_root,
        without_workspace=True,
        env_overrides=quick_env,
    )
    assert {"menuBar", "permissions", "savedSetup", "modes"} <= set(quick_status.keys()), quick_status
    menu_bar = quick_status["menuBar"]
    assert menu_bar["enabled"] is True, menu_bar
    assert {"enabled", "afterCapture", "countdown", "dropAction", "optionClickAction"} <= set(menu_bar.keys()), menu_bar
    assert {"camera", "microphone", "screen"} <= set(quick_status["permissions"].keys()), quick_status["permissions"]
    modes = quick_status["modes"]
    assert [m["mode"] for m in modes] == ["last", "desktop", "all", "window"], modes
    for mode_row in modes:
        assert isinstance(mode_row["available"], bool), mode_row
        assert isinstance(mode_row["title"], str) and mode_row["title"], mode_row
        assert mode_row["summary"] is None or isinstance(mode_row["summary"], str), mode_row
        assert isinstance(mode_row["gaps"], list), mode_row
        assert "disabledReason" in mode_row, mode_row

    # Usage validation for record quick
    cli.call(
        "record", "quick",
        "--mode", "invalid",
        "--plan-only",
        expected=("E_USAGE", 2),
        without_workspace=True,
        env_overrides=quick_env,
    )
    cli.call(
        "record", "quick",
        "--plan-only",
        expected=("E_USAGE", 2),
        without_workspace=True,
        env_overrides=quick_env,
    )
    cli.call(
        "record", "quick",
        "--mode", "desktop",
        expected=("E_USAGE", 2),
        without_workspace=True,
        env_overrides=quick_env,
    )

    # Headless-safe dry-run check for record quick --mode desktop --plan-only
    plan_proc = subprocess.run(
        [
            str(cli.binary), "--json",
            "record", "quick",
            "--mode", "desktop",
            "--folder", str(sessions_root),
            "--plan-only",
        ],
        capture_output=True,
        text=True,
        timeout=30,
        env=cli.env(quick_env),
    )
    plan_envelope = json.loads(plan_proc.stdout)
    assert plan_envelope["version"] == 1, plan_envelope
    if plan_proc.returncode == 0:
        assert plan_envelope["ok"] is True, plan_envelope
        quick_res = plan_envelope["result"]
        assert quick_res["mode"] == "desktop" and quick_res["planOnly"] is True, quick_res
        assert {"summary", "sources", "gaps", "sessionFolder", "takeNumber", "plan"} <= set(quick_res.keys()), quick_res
        assert list(sessions_root.iterdir()) == [], "record quick --plan-only must not write to disk"
    else:
        assert plan_proc.returncode == 1 and plan_envelope["ok"] is False, (plan_proc.returncode, plan_envelope)
        assert plan_envelope["error"]["code"] in ("E_PERMISSION", "E_DEVICE"), plan_envelope
        assert plan_envelope["error"]["message"], plan_envelope

    # Menu bar settings round-trip in isolated LUTTY_SETTINGS_DIR
    mb_get = cli.call(
        "settings", "get", "record.menuBar.enabled",
        without_workspace=True,
        env_overrides=quick_env,
    )
    assert mb_get["value"] is True and mb_get["default"] is True and mb_get["isOverridden"] is False, mb_get

    mb_set = cli.call(
        "settings", "set", "record.menuBar.enabled", "false",
        without_workspace=True,
        env_overrides=quick_env,
    )
    assert mb_set["oldValue"] is True and mb_set["newValue"] is False and mb_set["isOverridden"] is True, mb_set

    quick_status_disabled = cli.call(
        "record", "quick", "status",
        "--folder", sessions_root,
        without_workspace=True,
        env_overrides=quick_env,
    )
    assert quick_status_disabled["menuBar"]["enabled"] is False, quick_status_disabled["menuBar"]


@scenario(name="record_tray_integration", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("record",))
def record_tray_integration(cli, root):
    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny record_tray_integration fixtures."

    screen_clip = root / "screen.mp4"
    cam_clip = root / "camera.mp4"
    bg_png = root / "background.png"
    slides_png = root / "slides.png"
    overlay_png = root / "overlay.png"
    voice_wav = root / "voice.wav"

    make_video(screen_clip, "0x3366CC", duration=0.5)
    make_video(cam_clip, "0xCC3333", duration=0.5)
    write_solid_png(bg_png, 64, 36, (24, 28, 36))
    write_solid_png(slides_png, 64, 36, (240, 240, 240))
    write_solid_png(overlay_png, 64, 36, (220, 120, 40))
    write_tone_wav(voice_wav, duration=0.3)

    cli.call("workspace", "init")
    cli.call("media", "add", screen_clip, cam_clip, bg_png, slides_png, overlay_png)
    cli.call("media", "select", screen_clip)
    cli.call("media", "moments", "add", "0.2", "--start", "0.1", "--end", "0.3")

    # 1. Record › Capture (idle, countdown, recording, finalising)
    capture_default = cli.call("view", "layout", "--width", 840, "--height", 700, "--page", "record", "--record-section", "capture")
    assert capture_default["page"] == "record"
    assert capture_default["recordSection"] == "capture"
    assert capture_default["recordPhase"] == "idle"
    assert capture_default["trayTransport"] == "none"
    assert capture_default["selectorRole"] == "recordAttachments"
    assert capture_default["traySelector"] == "recordAttachments"
    assert capture_default["lanesHeight"] == 0
    assert capture_default["showsLanes"] is False
    assert capture_default["showsPreviewControls"] is False
    for key in ("timelineTop", "audioLaneTop", "momentsLaneTop"):
        assert key not in capture_default, (key, capture_default)

    for phase in ("idle", "countdown", "recording", "finalising"):
        lay = cli.call("view", "layout", "--width", 840, "--height", 700,
                       "--page", "record", "--record-section", "capture", "--record-phase", phase)
        assert lay["recordPhase"] == phase
        assert lay["trayTransport"] == "none", phase
        assert lay["selectorRole"] == "recordAttachments", phase
        assert lay["traySelector"] == "recordAttachments", phase
        assert lay["lanesHeight"] == 0, phase
        assert lay["showsPreviewControls"] is False, phase

    # 2. Record › Capture › Review
    review_on = cli.call("view", "layout", "--width", 840, "--height", 700,
                         "--page", "record", "--record-section", "capture", "--record-phase", "review")
    assert review_on["trayTransport"] == "recordReview", review_on
    assert review_on["selectorRole"] == "recordAttachments", review_on
    assert review_on["traySelector"] == "recordAttachments", review_on
    assert review_on["showsLanes"] is True and review_on["lanesHeight"] == 44, review_on
    assert review_on["showsPreviewControls"] is False, review_on

    cli.call("view", "lanes", "off")
    review_off = cli.call("view", "layout", "--width", 840, "--height", 700,
                          "--page", "record", "--record-section", "capture", "--record-phase", "review")
    assert review_off["trayTransport"] == "recordReview", review_off
    assert review_off["showsLanes"] is False and review_off["lanesHeight"] == 0, review_off
    assert review_off["lanesCollapsed"] is True, review_off
    cli.call("view", "lanes", "on")

    # 3. Record › Composite (video clip with moment selected -> still zero duplicate clip lanes)
    comp_on = cli.call("view", "layout", "--width", 840, "--height", 700,
                       "--page", "record", "--record-section", "composite")
    assert comp_on["trayTransport"] == "composite", comp_on
    assert comp_on["selectorRole"] == "compositeSources", comp_on
    assert comp_on["traySelector"] == "compositeSources", comp_on
    assert comp_on["showsLanes"] is True and comp_on["lanesHeight"] == 122, comp_on
    assert comp_on["showsPreviewControls"] is False, comp_on
    for key in ("timelineTop", "audioLaneTop", "momentsLaneTop"):
        assert key not in comp_on, (key, comp_on)

    cli.call("view", "lanes", "off")
    comp_off = cli.call("view", "layout", "--width", 840, "--height", 700,
                        "--page", "record", "--record-section", "composite")
    assert comp_off["trayTransport"] == "composite", comp_off
    assert comp_off["showsLanes"] is False and comp_off["lanesHeight"] == 0, comp_off
    assert comp_off["lanesCollapsed"] is True, comp_off
    cli.call("view", "lanes", "on")

    # 4. Record › Stream
    stream_lay = cli.call("view", "layout", "--width", 840, "--height", 700,
                          "--page", "record", "--record-section", "stream")
    assert stream_lay["trayTransport"] == "none", stream_lay
    assert stream_lay["selectorRole"] == "recordAttachments", stream_lay
    assert stream_lay["traySelector"] == "recordAttachments", stream_lay
    assert stream_lay["lanesHeight"] == 0 and stream_lay["showsLanes"] is False, stream_lay
    assert stream_lay["showsPreviewControls"] is False, stream_lay

    # 5. Usage error when --record-section or --record-phase passed on non-record page
    cli.call("view", "layout", "--page", "media", "--record-section", "capture", expected=("E_USAGE", 2))
    cli.call("view", "layout", "--page", "media", "--record-phase", "review", expected=("E_USAGE", 2))

    # Active record page inherits recordSection without --page override
    cli.call("view", "page", "record", "--section", "composite")
    inherited_comp = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert inherited_comp["page"] == "record" and inherited_comp["recordSection"] == "composite"
    assert inherited_comp["trayTransport"] == "composite" and inherited_comp["selectorRole"] == "compositeSources"
    cli.call("view", "page", "media")

    # 6. composite sources add-selection (workspace-backed): role inference, starter layout, duplicates, undo/redo
    cli.call("media", "select", screen_clip, cam_clip, bg_png, slides_png)
    ws_add = cli.call("composite", "sources", "add-selection", "--fit-layout")
    assert ws_add["historyRecorded"] is True, ws_add
    assert ws_add["skippedDuplicates"] == [], ws_add
    assert ws_add["layoutID"] == "presenter-thumbnail", ws_add
    assert [s["role"] for s in ws_add["addedSources"]] == ["screen", "camera", "background", "content"], ws_add["addedSources"]
    assert "projectPath" not in ws_add, ws_add

    ws_dup = cli.call("composite", "sources", "add-selection")
    assert ws_dup["addedSources"] == [] and len(ws_dup["skippedDuplicates"]) == 4, ws_dup
    assert ws_dup["historyRecorded"] is False, ws_dup

    cli.call("history", "undo")
    ws_after_undo = cli.call("workspace", "status")
    assert ws_after_undo.get("compositeProject") is None, ws_after_undo.get("compositeProject")

    cli.call("history", "redo")
    ws_after_redo = cli.call("workspace", "status")
    assert len(ws_after_redo["compositeProject"]["sources"]) == 4, ws_after_redo["compositeProject"]
    assert ws_after_redo["compositeProject"]["scenes"][0]["layoutID"] == "presenter-thumbnail", ws_after_redo["compositeProject"]

    # 7. composite sources add-selection (file-backed PROJECT.json) including audio-only role inference & undo/redo
    proj_path = root / "tray-selection.composite.json"
    cli.call("media", "select", screen_clip, bg_png)
    stored = json.loads(cli.workspace.read_text())
    stored["state"]["selected"].append(cli_path(voice_wav))
    cli.workspace.write_text(json.dumps(stored))

    file_add_1 = cli.call("composite", "sources", "add-selection", proj_path, "--fit-layout")
    assert file_add_1["historyRecorded"] is True, file_add_1
    assert file_add_1["projectPath"] == cli_path(proj_path), file_add_1
    assert [s["role"] for s in file_add_1["addedSources"]] == ["screen", "background", "voice"], file_add_1["addedSources"]
    assert file_add_1["layoutID"] == "screen", file_add_1
    assert proj_path.is_file()

    cli.call("media", "select", cam_clip, slides_png)
    file_add_2 = cli.call("composite", "sources", "add-selection", "--project", proj_path, "--fit-layout")
    assert file_add_2["historyRecorded"] is True, file_add_2
    assert [s["role"] for s in file_add_2["addedSources"]] == ["camera", "content"], file_add_2["addedSources"]
    assert file_add_2["layoutID"] == "presenter-thumbnail", file_add_2
    assert len(file_add_2["sources"]) == 5, file_add_2

    # Conflicting positional and --project raises usage error
    cli.call("composite", "sources", "add-selection", proj_path, "--project", root / "other.json", expected=("E_USAGE", 2))

    # Undo restores BOTH workspace state AND PROJECT.json on disk
    cli.call("history", "undo")
    on_disk_undo = json.loads(proj_path.read_text())
    ws_file_undo = cli.call("workspace", "status")["compositeProject"]
    assert len(on_disk_undo["sources"]) == 3 and on_disk_undo["scenes"][0]["layoutID"] == "screen", on_disk_undo
    assert len(ws_file_undo["sources"]) == 3 and ws_file_undo["scenes"][0]["layoutID"] == "screen", ws_file_undo

    # Redo restores BOTH workspace state AND PROJECT.json on disk
    cli.call("history", "redo")
    on_disk_redo = json.loads(proj_path.read_text())
    ws_file_redo = cli.call("workspace", "status")["compositeProject"]
    assert len(on_disk_redo["sources"]) == 5 and on_disk_redo["scenes"][0]["layoutID"] == "presenter-thumbnail", on_disk_redo
    assert len(ws_file_redo["sources"]) == 5 and ws_file_redo["scenes"][0]["layoutID"] == "presenter-thumbnail", ws_file_redo

    # 8. record attach: background, content (content1 then content2), overlay, fallback to current, clear, undo/redo
    att_bg = cli.call("record", "attach", "--slot", "background", "--file", bg_png)
    assert att_bg["slot"] == "background" and att_bg["historyRecorded"] is True, att_bg
    assert att_bg["attachments"]["background"] == cli_path(bg_png), att_bg

    # Fallback to selected current media when --file omitted, plus secondary->content alias (Plan 64, UX-112)
    cli.call("media", "select", screen_clip)
    att_c1 = cli.call("record", "attach", "--slot", "secondary")
    assert att_c1["slot"] == "content", att_c1
    assert att_c1["file"] == cli_path(screen_clip) and att_c1["historyRecorded"] is True, att_c1
    assert att_c1["attachments"]["content1"] == cli_path(screen_clip), att_c1
    assert att_c1["attachments"]["content2"] is None, att_c1

    # Second --slot content fills content2
    att_c2 = cli.call("record", "attach", "--slot", "content", "--file", cam_clip)
    assert att_c2["historyRecorded"] is True, att_c2
    assert att_c2["attachments"]["content1"] == cli_path(screen_clip), att_c2
    assert att_c2["attachments"]["content2"] == cli_path(cam_clip), att_c2

    # Overlay attach & idempotent duplicate
    att_ov = cli.call("record", "attach", "--slot", "overlay", "--file", overlay_png)
    assert att_ov["historyRecorded"] is True and att_ov["attachments"]["overlays"] == [cli_path(overlay_png)], att_ov
    att_ov_dup = cli.call("record", "attach", "--slot", "overlay", "--file", overlay_png)
    assert att_ov_dup["historyRecorded"] is False, att_ov_dup

    # Clear single slot (--slot background --clear) and verify undo/redo
    clr_bg = cli.call("record", "attach", "--slot", "background", "--clear")
    assert clr_bg["historyRecorded"] is True and clr_bg["attachments"]["background"] is None, clr_bg
    assert clr_bg["attachments"]["content1"] == cli_path(screen_clip), clr_bg
    assert clr_bg["attachments"]["content2"] == cli_path(cam_clip), clr_bg
    assert clr_bg["attachments"]["overlays"] == [cli_path(overlay_png)], clr_bg

    cli.call("history", "undo")
    ws_bg_restored = cli.call("workspace", "status")["recordAttachments"]
    assert ws_bg_restored["background"] == cli_path(bg_png), ws_bg_restored

    cli.call("history", "redo")
    ws_bg_cleared = cli.call("workspace", "status")["recordAttachments"]
    assert ws_bg_cleared.get("background") is None, ws_bg_cleared

    # Clear all slots (--slot clear) and verify undo/redo
    clr_all = cli.call("record", "attach", "--slot", "clear")
    assert clr_all["historyRecorded"] is True, clr_all
    assert clr_all["attachments"] == {"background": None, "content1": None, "content2": None, "overlays": []}, clr_all

    cli.call("history", "undo")
    ws_all_restored = cli.call("workspace", "status")["recordAttachments"]
    assert ws_all_restored["content1"] == cli_path(screen_clip), ws_all_restored
    assert ws_all_restored["content2"] == cli_path(cam_clip), ws_all_restored
    assert ws_all_restored["overlays"] == [cli_path(overlay_png)], ws_all_restored

    cli.call("history", "redo")
    assert cli.call("workspace", "status").get("recordAttachments") is None

    # Error cases for record attach
    cli.call("record", "attach", "--slot", "clear", "--file", bg_png, expected=("E_USAGE", 2))
    cli.call("record", "attach", "--slot", "background", "--file", root / "missing.png", expected=("E_MEDIA", 1))
    cli.call("record", "attach", "--slot", "background", "--file", voice_wav, expected=("E_MEDIA", 1))
    cli.call("record", "attach", "--slot", "overlay", "--file", screen_clip, expected=("E_MEDIA", 1))

    # 9. record attach additional combinations: explicit content1/content2, --slot content --clear,
    #    --slot overlay --clear --file, and E_MEDIA when neither --file nor state.current is set
    overlay_2 = root / "overlay-2.png"
    write_solid_png(overlay_2, 64, 36, (40, 180, 90))
    cli.call("record", "attach", "--slot", "background", "--file", bg_png)
    att_exp_1 = cli.call("record", "attach", "--slot", "content1", "--file", screen_clip)
    assert att_exp_1["attachments"]["content1"] == cli_path(screen_clip), att_exp_1
    att_exp_2 = cli.call("record", "attach", "--slot", "content2", "--file", cam_clip)
    assert att_exp_2["attachments"]["content2"] == cli_path(cam_clip), att_exp_2
    cli.call("record", "attach", "--slot", "overlay", "--file", overlay_png)
    cli.call("record", "attach", "--slot", "overlay", "--file", overlay_2)

    clr_content = cli.call("record", "attach", "--slot", "content", "--clear")
    assert clr_content["attachments"]["content1"] is None and clr_content["attachments"]["content2"] is None, clr_content
    assert clr_content["attachments"]["background"] == cli_path(bg_png), clr_content
    assert len(clr_content["attachments"]["overlays"]) == 2, clr_content

    clr_one_ov = cli.call("record", "attach", "--slot", "overlay", "--clear", "--file", overlay_png)
    assert clr_one_ov["attachments"]["overlays"] == [cli_path(overlay_2)], clr_one_ov

    # Neither --file nor state.current set -> E_MEDIA
    stored = json.loads(cli.workspace.read_text())
    stored["state"]["current"] = None
    stored["state"]["selected"] = []
    cli.workspace.write_text(json.dumps(stored))
    cli.call("record", "attach", "--slot", "background", expected=("E_MEDIA", 1))

    # 10. composite sources add-selection error paths: empty selection (E_USAGE) & missing file (E_MEDIA)
    cli.call("composite", "sources", "add-selection", expected=("E_USAGE", 2))
    ghost = root / "ghost-deleted.png"
    write_solid_png(ghost, 64, 36, (10, 10, 10))
    cli.call("media", "add", ghost)
    cli.call("media", "select", ghost)
    ghost.unlink()
    cli.call("composite", "sources", "add-selection", expected=("E_MEDIA", 1))

    # 11. Initial creation undo/redo on a brand-new --project file starting from nil workspace.compositeProject
    fresh_ws = root / "fresh-composite-ws.lutty.json"
    fresh_cli = CLI(cli.binary, fresh_ws)
    fresh_cli.call("workspace", "init")
    fresh_cli.call("media", "add", screen_clip, cam_clip)
    fresh_cli.call("media", "select", screen_clip)
    created_proj = root / "initial-created.composite.json"
    assert not created_proj.exists()
    init_add = fresh_cli.call("composite", "sources", "add-selection", "--project", created_proj, "--fit-layout")
    assert init_add["historyRecorded"] is True and created_proj.is_file(), init_add

    # Undo initial creation: removes the newly created file from disk AND restores state.compositeProject to nil
    fresh_cli.call("history", "undo")
    assert not created_proj.exists(), "Undoing initial creation must delete newly created project file"
    assert fresh_cli.call("workspace", "status").get("compositeProject") is None

    # Redo recreates the project file on disk AND restores state.compositeProject
    fresh_cli.call("history", "redo")
    assert created_proj.is_file(), "Redoing initial creation must recreate project file"
    assert len(json.loads(created_proj.read_text())["sources"]) == 1
    assert len(fresh_cli.call("workspace", "status")["compositeProject"]["sources"]) == 1

    # 12. Multi-step `history undo --to` failure atomicity: external .composite.json stays untouched on E_HISTORY
    fresh_cli.call("media", "mark", "pick")
    hist_after_mark = fresh_cli.call("history", "list")["undo"]
    mark_seq = next(item["sequence"] for item in hist_after_mark if item["command"] == "media mark")
    fresh_cli.call("media", "select", cam_clip)
    fresh_cli.call("composite", "sources", "add-selection", "--project", created_proj, "--fit-layout")
    before_fail_bytes = created_proj.read_bytes()
    assert len(json.loads(before_fail_bytes)["sources"]) == 2

    # Corrupt the saved mark out-of-band so the earlier entry in `--to mark_seq` fails validation with E_HISTORY
    fresh_json = json.loads(fresh_ws.read_text())
    fresh_json["state"]["marks"][cli_path(screen_clip)] = "reject"
    fresh_ws.write_text(json.dumps(fresh_json))

    fresh_cli.call("history", "undo", "--to", str(mark_seq), expected=("E_HISTORY", 1))
    assert created_proj.read_bytes() == before_fail_bytes, "External project file must remain untouched when multi-step undo fails"

    # 13. Headless `ui action key` on Record › Composite (Space / K / B) and `.toggleTimelineLanes` gating
    fresh_cli.call("view", "page", "record", "--section", "composite")
    play_state = fresh_cli.call("ui", "action", "key", "--value", '{"key":"space"}')["state"]
    assert play_state["shortcutAction"] == "playPause" and play_state["playing"] is True, play_state

    seq_stop = fresh_cli.call(
        "ui", "action", "sequence", "--value",
        json.dumps([
            {"action": "key", "value": {"key": "space"}},
            {"action": "key", "value": {"key": "k"}},
        ]),
    )["state"]
    assert seq_stop["shortcutAction"] == "stop" and seq_stop["playing"] is False, seq_stop

    cut_key = fresh_cli.call("ui", "action", "key", "--value", '{"key":"b"}')["state"]
    assert cut_key["shortcutAction"] == "compositeCutScene", cut_key

    # `.toggleTimelineLanes` disabled on Capture setup & Stream with exact palette reasons
    fresh_cli.call("view", "page", "record", "--section", "capture")
    lanes_capture = fresh_cli.call("ui", "action", "key", "--value", '{"key":"l","command":true,"option":true}')["state"]
    assert lanes_capture.get("shortcutAction") is None and lanes_capture["lanes"] is True, lanes_capture
    cap_pal = [r for r in fresh_cli.call("palette", "search", "Timeline Lanes", "--limit", "5") if r["id"] == "action:toggleTimelineLanes"]
    assert cap_pal and not cap_pal[0]["enabled"] and cap_pal[0]["disabledReason"] == "Not used while setting up Capture.", cap_pal

    fresh_cli.call("view", "page", "record", "--section", "stream")
    lanes_stream = fresh_cli.call("ui", "action", "key", "--value", '{"key":"l","command":true,"option":true}')["state"]
    assert lanes_stream.get("shortcutAction") is None and lanes_stream["lanes"] is True, lanes_stream
    stream_pal = [r for r in fresh_cli.call("palette", "search", "Timeline Lanes", "--limit", "5") if r["id"] == "action:toggleTimelineLanes"]
    assert stream_pal and not stream_pal[0]["enabled"] and stream_pal[0]["disabledReason"] == "Not used while streaming.", stream_pal


@scenario(name="record_layout_studio_cli", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("record",))
def record_layout_studio_cli(cli, root):
    import zlib

    def decode_png_rgba(path):
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {path}"
        pos = 8
        width = height = bit_depth = color_type = None
        idat = bytearray()
        while pos < len(data):
            length = struct.unpack(">I", data[pos:pos + 4])[0]
            kind = data[pos + 4:pos + 8]
            chunk_data = data[pos + 8:pos + 8 + length]
            pos += 12 + length
            if kind == b"IHDR":
                width, height, bit_depth, color_type = struct.unpack(">IIBB", chunk_data[:10])
            elif kind == b"IDAT":
                idat.extend(chunk_data)
            elif kind == b"IEND":
                break
        assert bit_depth == 8 and color_type in (2, 6), (width, height, bit_depth, color_type)
        bpp = 4 if color_type == 6 else 3
        stride = width * bpp
        raw = zlib.decompress(bytes(idat))
        out = bytearray(height * stride)
        in_pos = 0
        for y in range(height):
            flt = raw[in_pos]
            in_pos += 1
            row = bytearray(raw[in_pos:in_pos + stride])
            in_pos += stride
            prev_offset = (y - 1) * stride
            out_offset = y * stride
            for i in range(stride):
                a = out[out_offset + i - bpp] if i >= bpp else 0
                b = out[prev_offset + i] if y > 0 else 0
                c = out[prev_offset + i - bpp] if (y > 0 and i >= bpp) else 0
                val = row[i]
                if flt == 1:
                    val = (val + a) & 0xFF
                elif flt == 2:
                    val = (val + b) & 0xFF
                elif flt == 3:
                    val = (val + ((a + b) >> 1)) & 0xFF
                elif flt == 4:
                    p = a + b - c
                    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                    pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                    val = (val + pr) & 0xFF
                out[out_offset + i] = val
        return width, height, bpp, bytes(out)

    # 1. Prepare tiny synthetic PNG assets (no ffmpeg or bundled samples needed)
    cam_png = root / "camera-green.png"
    screen_png = root / "screen-blue.png"
    bg_png = root / "bg-dark.png"
    ring_png = root / "red-ring.png"
    badge_png = root / "yellow-badge.png"
    write_solid_rgba_png(cam_png, 128, 128, (0, 240, 0, 255))
    write_solid_rgba_png(screen_png, 128, 128, (20, 90, 220, 255))
    write_solid_rgba_png(bg_png, 128, 128, (18, 22, 28, 255))
    write_alpha_cutout_ring_png(ring_png, size=128, inner_frac=0.72, outer_frac=0.96)
    write_solid_rgba_png(badge_png, 32, 32, (240, 210, 20, 255))

    # 2. Create project and inspect initial layout
    proj_path = root / "studio.composite.json"
    cli.call(
        "composite", "new", proj_path,
        "--camera", cam_png,
        "--screen", screen_png,
        "--background", bg_png,
        "--layout", "presenter",
        "--width", "128",
        "--height", "128",
        "--fps", "24",
        "--name", "Layout Studio Test",
        without_workspace=True,
    )
    inspected = cli.call("composite", "layout", "inspect", proj_path, without_workspace=True)
    assert inspected["layoutID"] == "presenter", inspected
    assert inspected["unifiedLayerOrder"] == ["background", "focus", "camera"], inspected

    # Standalone LAYOUT.json file support
    standalone_path = root / "standalone-layout.json"
    standalone_path.write_text(json.dumps(inspected["layout"], indent=2))
    standalone_inspected = cli.call("composite", "layout", "inspect", standalone_path, without_workspace=True)
    assert standalone_inspected["targetKind"] == "layout-file", standalone_inspected

    # 3. composite layout slot set across all 6 shapes + properties + workflow emission
    for shape_name, extra in [
        ("rectangle", []),
        ("rounded", ["--corner-fraction", "0.08"]),
        ("circle", []),
        ("squircle", ["--corner-fraction", "0.18"]),
        ("ellipse", []),
        ("pill", []),
    ]:
        res = cli.call(
            "composite", "layout", "slot", "set", standalone_path, "focus",
            "--shape", shape_name, *extra,
            without_workspace=True,
        )
        assert res["slot"]["shape"]["kind"] == shape_name, res["slot"]

    workflow_path = root / "studio-workflow.json"
    styled_slot = cli.call(
        "composite", "layout", "slot", "set", proj_path, "focus",
        "--rect", "0.10,0.10,0.80,0.80",
        "--shape", "squircle",
        "--corner-fraction", "0.14",
        "--opacity", "0.95",
        "--backdrop", "frosted-glass",
        "--border-width", "0.005",
        "--border-color", "#FFFFFF40",
        "--shadow", "medium",
        "--fit", "fill",
        "--mirror", "true",
        "--z-index", "5",
        "--lock", "true",
        "--hide", "false",
        "--emit-workflow", workflow_path,
        without_workspace=True,
    )
    slot_data = styled_slot["slot"]
    assert slot_data["shape"]["kind"] == "squircle" and abs(slot_data["shape"]["cornerFraction"] - 0.14) < 1e-6, slot_data
    assert slot_data["backdropStyle"] == "frostedGlass" and slot_data["isLocked"] is True, slot_data
    assert slot_data["isMirrored"] is True and slot_data["zOrder"] == 5, slot_data
    assert workflow_path.is_file()

    # 4. composite layout order (front, forward, backward, back)
    reordered = cli.call("composite", "layout", "order", proj_path, "camera", "front", without_workspace=True)
    assert reordered["unifiedLayerOrder"][-1] == "camera", reordered["unifiedLayerOrder"]
    reordered_back = cli.call("composite", "layout", "order", proj_path, "camera", "backward", without_workspace=True)
    assert reordered_back["unifiedLayerOrder"][-1] == "focus", reordered_back["unifiedLayerOrder"]
    cli.call("composite", "layout", "order", proj_path, "camera", "front", without_workspace=True)

    # 5. composite layout part add (text with tokens + image) & part remove
    added_text = cli.call(
        "composite", "layout", "part", "add", proj_path,
        "--kind", "text",
        "--id", "badge-text",
        "--name", "Live Badge",
        "--text", "Live {date}",
        "--font", "HelveticaNeue-Bold",
        "--rect", "0.04,0.80,0.40,0.14",
        "--shape", "pill",
        "--backdrop", "dark-card",
        "--z-index", "30",
        without_workspace=True,
    )
    assert added_text["partID"] == "badge-text", added_text
    assert "badge-text" in added_text["unifiedLayerOrder"], added_text

    added_img = cli.call(
        "composite", "layout", "part", "add", proj_path,
        "--kind", "image",
        "--id", "corner-logo",
        "--path", badge_png,
        "--rect", "0.74,0.04,0.20,0.20",
        "--shape", "rounded",
        "--corner-fraction", "0.10",
        "--z-index", "31",
        without_workspace=True,
    )
    assert added_img["partID"] == "corner-logo", added_img

    removed_img = cli.call("composite", "layout", "part", "remove", proj_path, "corner-logo", without_workspace=True)
    assert removed_img["removedPartID"] == "corner-logo", removed_img
    assert "corner-logo" not in removed_img["unifiedLayerOrder"], removed_img

    # 6. composite layout style list & apply (built-in + custom user styles + workflow emission)
    user_styles_path = root / "user-styles.json"
    user_styles_path.write_text(json.dumps([
        {
            "id": "amber-pill",
            "name": "Amber Pill",
            "isBuiltIn": False,
            "shape": {"kind": "pill"},
            "opacity": 0.96,
            "border": {"widthFraction": 0.005, "colorHex": "#F59E0B"},
            "backdropStyle": "darkCard",
        }
    ], indent=2))
    style_list = cli.call("composite", "layout", "style", "list", "--styles-file", user_styles_path, without_workspace=True)
    built_in_ids = {s["id"] for s in style_list["builtIn"]}
    assert {
        "minimal-dark-hairline", "soft-studio-elevation", "broadcast-accent-ring",
        "gradient-glow-ring", "rounded-frosted-card", "pill-callout",
    } <= built_in_ids, style_list
    assert any(s["id"] == "amber-pill" for s in style_list["user"]), style_list
    assert len(style_list["builtInBorders"]) == 4, style_list

    applied_builtin = cli.call(
        "composite", "layout", "style", "apply", proj_path, "camera", "broadcast-accent-ring",
        "--emit-workflow", workflow_path,
        without_workspace=True,
    )
    assert applied_builtin["style"]["id"] == "broadcast-accent-ring", applied_builtin

    # R16.1: Manual style override via `slot set` must clear stale styleID
    overridden = cli.call(
        "composite", "layout", "slot", "set", proj_path, "camera",
        "--shape", "squircle",
        without_workspace=True,
    )
    assert overridden["slot"].get("styleID") is None, overridden["slot"]

    # R16.3: Invalid hex colors fail cleanly with E_USAGE
    cli.call(
        "composite", "layout", "slot", "set", proj_path, "camera",
        "--border-color", "not-a-hex",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "composite", "layout", "part", "add", proj_path,
        "--kind", "text",
        "--id", "bad-color-part",
        "--text", "Hi",
        "--text-color", "#ZZZZZZ",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    applied_user = cli.call(
        "composite", "layout", "style", "apply", proj_path, "badge-text", "amber-pill",
        "--styles-file", user_styles_path,
        "--emit-workflow", workflow_path,
        without_workspace=True,
    )
    assert applied_user["style"]["id"] == "amber-pill", applied_user

    # Validate & replay emitted v12 workflow (.layoutStudio + .partStyle with sceneID) via automation validate & composite plan
    wf_desc = cli.call("automation", "validate", workflow_path, without_workspace=True)
    assert wf_desc["version"] == 12 and len(wf_desc["compositeSteps"]) == 3, wf_desc
    wf_raw = json.loads(workflow_path.read_text())
    assert all(step["change"].get("sceneID") for step in wf_raw["composite"]), wf_raw["composite"]
    wf_plan = cli.call("composite", "plan", proj_path, "--workflow", workflow_path, without_workspace=True)
    assert wf_plan["workflow"]["version"] == 12, wf_plan

    # 7. Render frame with alpha-cutout PNG AND SVG visual borders & verify transparent centre doesn't occlude green camera
    alpha_proj = root / "alpha-ring.composite.json"
    cli.call(
        "composite", "new", alpha_proj,
        "--camera", cam_png,
        "--background", bg_png,
        "--layout", "camera",
        "--width", "128",
        "--height", "128",
        "--fps", "24",
        without_workspace=True,
    )
    cli.call(
        "composite", "layout", "slot", "set", alpha_proj, "camera",
        "--rect", "0,0,1,1",
        "--shape", "circle",
        "--border-image", ring_png,
        "--border-inset", "0",
        "--border-scale", "1",
        "--border-opacity", "1",
        without_workspace=True,
    )
    frame_png = root / "alpha-ring-frame.png"
    frame_res = cli.call("composite", "frame", frame_png, alpha_proj, "--time", "0", without_workspace=True)
    assert frame_png.is_file() and frame_png.stat().st_size > 0, frame_res
    w, h, bpp, pixels = decode_png_rgba(frame_png)
    assert (w, h) == (128, 128), (w, h)

    def px(x, y):
        off = (y * w + x) * bpp
        return pixels[off], pixels[off + 1], pixels[off + 2]

    center_rgb = px(64, 64)
    ring_rgb = px(64, 8)
    assert center_rgb[1] > 180 and center_rgb[0] < 60 and center_rgb[2] < 60, f"Center occluded: {center_rgb}"
    assert ring_rgb[0] > 180 and ring_rgb[1] < 60, f"Red ring missing at top rim: {ring_rgb}"

    # R5: SVG border image direct render via CLI
    ring_svg = root / "red-ring.svg"
    ring_svg.write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">'
        '<circle cx="64" cy="64" r="56" fill="none" stroke="#FF0000" stroke-width="14"/></svg>'
    )
    cli.call(
        "composite", "layout", "slot", "set", alpha_proj, "camera",
        "--border-image", ring_svg,
        without_workspace=True,
    )
    svg_frame_png = root / "svg-ring-frame.png"
    cli.call("composite", "frame", svg_frame_png, alpha_proj, "--time", "0", without_workspace=True)
    w, h, bpp, pixels = decode_png_rgba(svg_frame_png)
    assert px(64, 64)[1] > 180 and px(64, 64)[0] < 60, f"SVG center occluded: {px(64, 64)}"
    assert px(64, 8)[0] > 180 and px(64, 8)[1] < 80, f"SVG red ring missing at top rim: {px(64, 8)}"

    # 8. UI actions for Record Layout Studio (Z-order, pause-preview, apply-style, R16.4 unknown layout error)
    cli.call("workspace", "init")
    cli.call(
        "ui", "action", "record.select-part",
        "--value", json.dumps({"partID": "camera", "project": str(proj_path), "layout": "nonexistent-layout-id"}),
        expected=("E_USAGE", 2),
    )
    front_ui = cli.call("ui", "action", "record.bring-to-front")
    assert front_ui["state"]["recordStudio"]["layerOrder"] == ["background", "camera", "focus"], front_ui["state"]["recordStudio"]

    seq_ui = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "record.select-part", "value": {"partID": "camera", "layout": "presenter"}},
            {"action": "record.send-backward", "value": {}},
            {"action": "record.send-to-back", "value": {}},
            {"action": "record.bring-forward", "value": {}},
            {"action": "record.pause-preview", "value": "on"},
            {"action": "record.apply-style", "value": {"partID": "camera", "styleID": "broadcast-accent-ring"}},
        ])
    )
    studio_state = seq_ui["state"]["recordStudio"]
    assert studio_state["layerOrder"] == ["background", "camera", "focus"], studio_state
    assert studio_state["previewPaused"] is True, studio_state
    assert studio_state["suspensionReason"] == "pausedByUser", studio_state
    cam_slot = next(s for s in studio_state["layout"]["slots"] if s["id"] == "camera")
    assert cam_slot["styleID"] == "broadcast-accent-ring", cam_slot

    # 9. record screen-preview contract, validation & safe non-hanging headless diagnostics
    help_run = subprocess.run([str(cli.binary), "record", "screen-preview", "--help"], capture_output=True, text=True, timeout=10)
    assert help_run.returncode == 0 and "screen-preview" in help_run.stdout, help_run

    cli.call("record", "screen-preview", "--window", "1", "--display", "2", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("record", "screen-preview", "--duration", "0", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("record", "screen-preview", "--out", root / "bad.jpg", expected=("E_USAGE", 2), without_workspace=True)

    check_res = cli.call("record", "screen-preview", "--check", "--display", "1", without_workspace=True)
    assert check_res["mode"] == "check", check_res
    assert {"camera", "microphone", "screen"} <= set(check_res["permissions"].keys()), check_res
    assert check_res["previewPolicy"]["appActiveDoesNotSuspend"] is True, check_res
    assert "tccutil reset ScreenCapture" in check_res["tccGuidance"]["resetCommand"], check_res

    if not check_res["screenAuthorized"]:
        # Must fail fast with E_PERMISSION and actionable TCC guidance rather than hanging
        cli.call("record", "screen-preview", "--display", "1", "--duration", "0.2", expected=("E_PERMISSION", 1), without_workspace=True)


@scenario(name="composite_cli", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("composite",))
def composite_cli(cli, root):
    assert shutil.which("ffmpeg"), "ffmpeg is required to generate tiny composite_cli fixtures."

    cam_clip = root / "camera.mp4"
    screen_clip = root / "screen.mp4"
    slides_clip = root / "slides.mp4"
    bg_png = root / "background.png"
    voice_wav = root / "voice.wav"
    make_video(cam_clip, "0xCC3333", duration=1.6, with_audio=True)
    make_video(screen_clip, "0x3366CC", duration=1.6, with_audio=False)
    make_video(slides_clip, "0x33AA66", duration=1.6, with_audio=False)
    write_solid_png(bg_png, 64, 36, (24, 28, 36))
    write_tone_wav(voice_wav, duration=1.6, freq=440.0)

    # 1. composite layouts returns all 9 built-in layouts
    layouts_res = cli.call("composite", "layouts", without_workspace=True)
    assert len(layouts_res["layouts"]) == 9, layouts_res

    # 2. composite new (manual camera + screen + background + voice)
    proj_path = root / "demo.composite.json"
    created = cli.call(
        "composite", "new", proj_path,
        "--camera", cam_clip,
        "--screen", screen_clip,
        "--background", bg_png,
        "--voice", voice_wav,
        "--layout", "presenter",
        "--width", "64",
        "--height", "36",
        "--fps", "24",
        "--name", "Tiny Composite",
        without_workspace=True,
    )
    assert Path(created["path"]).is_file(), created
    assert created["project"]["name"] == "Tiny Composite", created
    assert [s["id"] for s in created["project"]["sources"]] == ["camera", "screen", "background", "voice"], created
    assert created["project"]["output"]["width"] == 64 and created["project"]["output"]["height"] == 36, created

    # Existing project refused without --force
    cli.call("composite", "new", proj_path, "--camera", cam_clip, expected=("E_EXISTS", 1), without_workspace=True)

    # 3. composite source add / update / remove & offset nudge
    added = cli.call(
        "composite", "source", proj_path,
        "--action", "add",
        "--id", "slides",
        "--path", slides_clip,
        "--role", "content",
        "--label", "Slides Deck",
        "--offset", "0.1",
        without_workspace=True,
    )
    assert any(s["id"] == "slides" and abs(s["offsetSeconds"] - 0.1) < 1e-6 for s in added["project"]["sources"]), added

    updated_src = cli.call(
        "composite", "source", proj_path,
        "--action", "update",
        "--id", "slides",
        "--offset", "0.25",
        "--gain", "0.8",
        without_workspace=True,
    )
    slides_entry = next(s for s in updated_src["project"]["sources"] if s["id"] == "slides")
    assert abs(slides_entry["offsetSeconds"] - 0.25) < 1e-6 and abs(slides_entry["audioGain"] - 0.8) < 1e-6, slides_entry

    # 4. composite scene: layout switch (cut), focus cycle, title card insert
    cut_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "cut",
        "--time", "1.2",
        "--layout", "side-by-side",
        "--transition", "crossfade",
        "--transition-seconds", "0.1",
        without_workspace=True,
    )
    assert len(cut_res["project"]["scenes"]) == 2, cut_res["project"]["scenes"]
    assert cut_res["project"]["scenes"][1]["layoutID"] == "side-by-side", cut_res["project"]["scenes"]

    focus_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "focus",
        "--time", "1.2",
        without_workspace=True,
    )
    assert focus_res["project"]["scenes"][1]["focusSourceID"] == "slides", focus_res["project"]["scenes"]

    # composite scene --focus-region (set/update/clear/validate) and --content alias for --secondary (Plan 64)
    second_scene_id = focus_res["project"]["scenes"][1]["id"]
    region_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "set",
        "--id", second_scene_id,
        "--focus-region", "0.1,0.1,0.5,0.5",
        "--content", "screen",
        without_workspace=True,
    )
    updated_scene = next(s for s in region_res["project"]["scenes"] if s["id"] == second_scene_id)
    assert updated_scene["secondarySourceID"] == "screen", updated_scene
    assert abs(updated_scene["focusRegion"]["x"] - 0.1) < 1e-6 and abs(updated_scene["focusRegion"]["width"] - 0.5) < 1e-6, updated_scene
    cli.call(
        "composite", "scene", proj_path,
        "--action", "update",
        "--id", second_scene_id,
        "--focus-region", "0.8,0.0,0.5,0.5",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cleared_region = cli.call(
        "composite", "scene", proj_path,
        "--action", "update",
        "--id", second_scene_id,
        "--focus-region", "clear",
        without_workspace=True,
    )
    cleared_scene = next(s for s in cleared_region["project"]["scenes"] if s["id"] == second_scene_id)
    assert "focusRegion" not in cleared_scene, cleared_scene

    card_res = cli.call(
        "composite", "scene", proj_path,
        "--action", "title-card",
        "--time", "0.0",
        "--duration", "0.2",
        "--title", "Intro Card",
        "--subtitle", "CLI Test",
        "--background-hex", "#18202C",
        without_workspace=True,
    )
    assert card_res["project"]["scenes"][0]["layoutID"] == "title-card", card_res["project"]["scenes"]
    assert card_res["project"]["scenes"][0]["titleCard"]["title"] == "Intro Card", card_res["project"]["scenes"]

    # A card's background and length can be changed after it is added.
    card_id = card_res["project"]["scenes"][0]["id"]
    edited_card = cli.call(
        "composite", "scene", proj_path,
        "--action", "update",
        "--id", card_id,
        "--background-hex", "#1A2233",
        "--background-bottom-hex", "#07090E",
        "--duration", "0.6",
        "--ripple",
        without_workspace=True,
    )
    edited_scene = next(s for s in edited_card["project"]["scenes"] if s["id"] == card_id)
    assert edited_scene["durationSeconds"] == 0.6, edited_scene
    assert [s["startSeconds"] for s in edited_card["project"]["scenes"]] == [0, 0.6, 1.2], edited_card["project"]["scenes"]
    assert edited_scene["titleCard"]["background"] != card_res["project"]["scenes"][0]["titleCard"]["background"], edited_scene
    assert edited_scene["titleCard"]["title"] == "Intro Card", edited_scene

    # A length that can't be applied in full is refused, and the project stays as it was.
    before_refusals = proj_path.read_bytes()
    for reason, *refused in (
        ("at most 0.7 seconds", "--action", "update", "--id", card_id, "--duration", "0.9", "--ripple"),
        ("at least 0.5 seconds", "--action", "update", "--id", card_id, "--duration", "0.2", "--ripple"),
        ("at most 0.6 seconds", "--action", "update", "--id", card_id, "--duration", "0.9"),
        ("at most 0.4 seconds", "--action", "add", "--time", "0.8", "--duration", "0.9"),
        ("at most 0.4 seconds", "--action", "cut", "--time", "0.8", "--duration", "0.9"),
        ("Use --duration with", "--action", "focus", "--time", "0.8", "--duration", "0.2"),
    ):
        message = cli.call("composite", "scene", proj_path, *refused, expected=("E_USAGE", 2), without_workspace=True)
        assert reason in message and proj_path.read_bytes() == before_refusals, (refused, message)

    # Remove extra source cleanly after testing focus
    removed_src = cli.call(
        "composite", "source", proj_path,
        "--action", "remove",
        "--id", "slides",
        without_workspace=True,
    )
    assert all(s["id"] != "slides" for s in removed_src["project"]["sources"]), removed_src

    # 5. composite audio & composite output
    audio_res = cli.call(
        "composite", "audio", proj_path,
        "--primary-voice", "voice",
        "--music-duck-db", "-14",
        "--fade-in", "0.05",
        "--fade-out", "0.05",
        "--ceiling-db", "-1.5",
        without_workspace=True,
    )
    assert audio_res["audio"]["primaryVoiceSourceID"] == "voice", audio_res
    assert abs(audio_res["audio"]["musicDuckDB"] - (-14.0)) < 1e-6, audio_res
    assert abs(audio_res["audio"]["ceilingDB"] - (-1.5)) < 1e-6, audio_res

    output_res = cli.call(
        "composite", "output", proj_path,
        "--width", "64",
        "--height", "36",
        "--fps", "24",
        "--container", "mp4",
        "--codec", "h264",
        "--dynamic-range", "sdr",
        "--audio-codec", "aac",
        "--end-policy", "hold",
        "--half-scale-preview", "false",
        without_workspace=True,
    )
    assert output_res["output"]["width"] == 64 and output_res["output"]["height"] == 36, output_res

    # 6. composite plan: standalone determinism + --workspace saved edits parity
    plan_a = cli.call("composite", "plan", proj_path, without_workspace=True)
    plan_b = cli.call("composite", "plan", proj_path, without_workspace=True)
    assert plan_a == plan_b, "composite plan must be deterministic"
    assert plan_a["durationSeconds"] > 0 and plan_a["frameCount"] > 0, plan_a
    assert plan_a["canvasSize"] == {"width": 64, "height": 36}, plan_a
    assert plan_a["workspaceApplied"] is False and plan_a["appliedSourceEdits"] == [], plan_a
    assert len(plan_a["scenes"]) >= 2, plan_a["scenes"]
    for scene in plan_a["scenes"]:
        for slot in scene["slots"]:
            assert {"role", "sourceID", "frameTopLeft", "frameBottomLeft", "sourceTimeRange"} <= set(slot.keys()), slot
    assert any(v["sourceID"] == "voice" and v["isPrimaryVoice"] is True for v in plan_a["audioVoices"]), plan_a["audioVoices"]

    # Create a workspace with saved edits for screen_clip and verify --workspace picks them up
    cli.call("workspace", "init")
    cli.call("media", "add", screen_clip)
    cli.call("media", "select", screen_clip)
    cli.call("picture", "set", json.dumps({"exposure": 0.45}))
    ws_plan = cli.call("composite", "plan", proj_path)
    assert ws_plan["workspaceApplied"] is True, ws_plan
    assert "screen" in ws_plan["appliedSourceEdits"], ws_plan
    assert ws_plan["warnings"] == [], ws_plan

    # 6b. Remove Passage across a camera-and-screen take keeps both in step, emits replayable workflow, and undoes cleanly
    take_proj = root / "take-cut.composite.json"
    cli.call(
        "composite", "new", take_proj,
        "--camera", cam_clip,
        "--screen", screen_clip,
        "--layout", "side-by-side",
        "--width", "64",
        "--height", "36",
        "--fps", "24",
        "--name", "Take Cut",
        without_workspace=True,
    )
    cli.call(
        "composite", "scene", take_proj,
        "--action", "cut",
        "--time", "1.2",
        "--layout", "presenter",
        without_workspace=True,
    )
    before_cut_plan = cli.call("composite", "plan", take_proj)
    assert before_cut_plan["warnings"] == [], before_cut_plan
    cut_wf = root / "remove-passage-wf.json"
    removed_passage = cli.call(
        "composite", "scene", take_proj,
        "--action", "remove-range",
        "--start", "0.4",
        "--end", "0.8",
        "--emit-workflow", cut_wf,
    )
    assert removed_passage["historyRecorded"] is True, removed_passage
    assert Path(removed_passage["workflowPath"]).is_file(), removed_passage
    for src in removed_passage["project"]["sources"]:
        ranges = src.get("removedRanges", [])
        assert len(ranges) == 1 and abs(ranges[0]["startSeconds"] - 0.4) < 1e-3 and abs(ranges[0]["endSeconds"] - 0.8) < 1e-3, src

    after_cut_plan = cli.call("composite", "plan", take_proj)
    assert after_cut_plan["warnings"] == [], after_cut_plan
    assert abs(after_cut_plan["durationSeconds"] - (before_cut_plan["durationSeconds"] - 0.4)) < 0.05, (before_cut_plan, after_cut_plan)
    assert len(after_cut_plan["scenes"]) == 2, after_cut_plan["scenes"]
    post_cut_scene = after_cut_plan["scenes"][1]
    assert abs(post_cut_scene["startSeconds"] - 0.8) < 1e-3, post_cut_scene
    slots_by_id = {slot["sourceID"]: slot for slot in post_cut_scene["slots"] if slot.get("sourceID")}
    cam_src_start = slots_by_id["camera"]["sourceTimeRange"]["startSeconds"]
    scr_src_start = slots_by_id["screen"]["sourceTimeRange"]["startSeconds"]
    assert abs(cam_src_start - 1.2) < 1e-2 and abs(scr_src_start - 1.2) < 1e-2, slots_by_id
    assert abs(cam_src_start - scr_src_start) < 1e-4, slots_by_id

    # Invalid remove-range calls fail cleanly without changing the project.
    before_bad_cut = take_proj.read_bytes()
    cli.call("composite", "scene", take_proj, "--action", "remove-range", "--start", "0.8", "--end", "0.4",
             expected=("E_USAGE", 2))
    cli.call("composite", "scene", take_proj, "--action", "remove-range", "--start", "0.0", "--end", "10.0",
             expected=("E_COMPOSITE", 1))
    assert take_proj.read_bytes() == before_bad_cut

    # Undo puts back the removed passage on disk and in the plan.
    cli.call("history", "undo")
    undone_plan = cli.call("composite", "plan", take_proj)
    assert abs(undone_plan["durationSeconds"] - before_cut_plan["durationSeconds"]) < 1e-3, (before_cut_plan, undone_plan)
    undone_project = json.loads(take_proj.read_text())
    assert all(not src.get("removedRanges") for src in undone_project["sources"]), undone_project

    # Replaying the emitted workflow onto the restored project produces the same cut plan.
    replayed_cut_plan = cli.call("composite", "plan", take_proj, "--workflow", cut_wf)
    assert abs(replayed_cut_plan["durationSeconds"] - after_cut_plan["durationSeconds"]) < 1e-3, replayed_cut_plan
    replayed_slots = {slot["sourceID"]: slot for slot in replayed_cut_plan["scenes"][1]["slots"] if slot.get("sourceID")}
    assert abs(replayed_slots["camera"]["sourceTimeRange"]["startSeconds"] - 1.2) < 1e-2, replayed_slots
    assert abs(replayed_slots["screen"]["sourceTimeRange"]["startSeconds"] - 1.2) < 1e-2, replayed_slots

    # Cutting only Camera in Video triggers the mismatch warning in composite plan; undoing clears it.
    cli.call("media", "add", cam_clip)
    cli.call("media", "select", cam_clip)
    cli.call("timeline", "trim", "0", "--edge", "leading", "--delta", "0.2")
    mismatch_plan = cli.call("composite", "plan", take_proj)
    assert mismatch_plan["warnings"] == [
        "Camera and Screen were cut differently in Video, so they may be out of step. Undo those cuts, then use Remove Passage here."
    ], mismatch_plan
    # Imported takes share a clock. A leading trim in Video must not silently
    # pair later camera frames with earlier screen frames on delivery.
    recorded_take = root / "recorded-take.composite.json"
    recorded_take.write_text(json.dumps({**json.loads(take_proj.read_text()), "sourceSessionDirectory": str(root)}))
    recorded_bytes = recorded_take.read_bytes()
    shifted = root / "shifted.mp4"
    cli.call("composite", "run", shifted, recorded_take, expected=("E_COMPOSITE", 1))
    assert not shifted.exists()
    cli.call("composite", "scene", recorded_take, "--action", "remove-range", "--start", "0.4", "--end", "0.8",
             expected=("E_COMPOSITE", 1))
    assert recorded_take.read_bytes() == recorded_bytes
    cli.call("history", "undo")
    cli.call("composite", "run", shifted, recorded_take)
    assert shifted.stat().st_size > 0
    cleared_plan = cli.call("composite", "plan", take_proj)
    assert cleared_plan["warnings"] == [], cleared_plan

    # Also test Automation v12 Composite workflow replay via composite plan --workflow
    wf_path = root / "composite-wf.json"
    wf_payload = {
        "id": str(uuid4()),
        "version": 12,
        "name": "Composite Switch",
        "steps": [],
        "composite": [
            {
                "id": str(uuid4()),
                "title": "Switch Output to 96x54",
                "change": {
                    "kind": "output",
                    "output": {
                        "width": 96,
                        "height": 54,
                        "frameRate": {"numerator": 24, "denominator": 1},
                        "container": "mp4",
                        "codec": "h264",
                        "dynamicRange": "sdr",
                        "videoBitrate": 2000000,
                        "audioCodec": "aac",
                        "audioBitrate": 128000,
                        "endPolicy": "holdLastFrame",
                        "halfScalePreview": False,
                    },
                },
            }
        ],
    }
    wf_path.write_text(json.dumps(wf_payload))
    validated_wf = cli.call("automation", "validate", wf_path, without_workspace=True)
    assert validated_wf["version"] == 12 and len(validated_wf["compositeSteps"]) == 1, validated_wf
    wf_plan = cli.call("composite", "plan", proj_path, "--workflow", wf_path, without_workspace=True)
    assert wf_plan["canvasSize"] == {"width": 96, "height": 54}, wf_plan

    # 7. composite frame: renders valid PNG and guards against overwriting without --force
    frame_png = root / "frame.png"
    frame_res = cli.call("composite", "frame", frame_png, proj_path, "--time", "0.3", without_workspace=True)
    assert frame_png.is_file() and frame_png.stat().st_size > 0, frame_res
    assert frame_res["width"] == 64 and frame_res["height"] == 36, frame_res
    assert frame_png.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), "output must be a valid PNG"
    cli.call("composite", "frame", frame_png, proj_path, "--time", "0.3", expected=("E_EXISTS", 1), without_workspace=True)
    cli.call("composite", "frame", frame_png, proj_path, "--time", "0.3", "--force", without_workspace=True)

    # 8. composite run: exports playable MP4 with video + audio
    export_mp4 = root / "composite-out.mp4"
    run_res = cli.call("composite", "run", export_mp4, proj_path, without_workspace=True)
    assert export_mp4.is_file() and export_mp4.stat().st_size > 0, run_res
    assert run_res["videoFramesWritten"] > 0, run_res
    assert run_res["audioFramesWritten"] > 0, run_res
    assert run_res["fileSizeBytes"] > 0 and run_res["receipt"], run_res
    probed = probe(export_mp4)
    assert probed["width"] == 64 and probed["height"] == 36, probed
    cli.call("composite", "run", export_mp4, proj_path, expected=("E_EXISTS", 1), without_workspace=True)

    # 9. composite new --session FOLDER (Plan 82 handover with offsets, duplicate audio, attachments, cues, pointer log)
    take_dir = root / "Handover 2026-12-05" / "Take 1"
    take_dir.mkdir(parents=True)
    shutil.copy(cam_clip, take_dir / "camera.mov")
    shutil.copy(screen_clip, take_dir / "screen.mov")
    shutil.copy(voice_wav, take_dir / "voice.wav")
    att_dir = take_dir / "attachments"
    att_dir.mkdir()
    shutil.copy(bg_png, att_dir / "bg.png")
    shutil.copy(slides_clip, att_dir / "slides.mp4")
    (take_dir / "pointer.ndjson").write_text('{"clockNanoseconds":100000000,"x":0.5,"y":0.5,"displayID":1}\n')

    session_manifest = {
        "version": 2,
        "id": str(uuid4()),
        "name": "Handover Demo",
        "takeNumber": 1,
        "createdAt": "2026-12-05T10:00:00Z",
        "status": "completed",
        "layoutID": "presenter",
        "pointerLogFileName": "pointer.ndjson",
        "attachments": [
            {"role": "background", "index": 0, "originalPath": str(bg_png), "copiedFileName": "attachments/bg.png"},
            {"role": "content", "index": 0, "originalPath": str(slides_clip), "copiedFileName": "attachments/slides.mp4"},
        ],
        "cues": [
            {"kind": {"kind": "layout", "number": 3}, "clockNanoseconds": 1300000000},
            {"kind": {"kind": "content-start", "index": 0}, "clockNanoseconds": 1400000000},
            {"kind": {"kind": "mark"}, "clockNanoseconds": 1500000000},
        ],
        "clock": {
            "kind": "host-monotonic",
            "originNanoseconds": 1000000000,
            "endNanoseconds": 2600000000,
        },
        "streams": {
            "camera": {
                "kind": "camera",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "camera.mov",
                "container": "mov",
                "isFragmented": True,
                "timing": {
                    "firstSampleNanoseconds": 1050000000,
                    "lastSampleNanoseconds": 2600000000,
                    "startOffsetNanoseconds": 50000000,
                    "durationNanoseconds": 1550000000,
                    "isVariableFrameRate": False,
                },
                "video": {"codec": "h264", "width": 64, "height": 36, "nominalFrameRate": 24},
                "audio": {"content": "microphone", "codec": "aac", "sampleRate": 48000, "channels": 1, "duplicateOf": "microphone"},
            },
            "screen": {
                "kind": "screen",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "screen.mov",
                "container": "mov",
                "isFragmented": True,
                "timing": {
                    "firstSampleNanoseconds": 1000000000,
                    "lastSampleNanoseconds": 2600000000,
                    "startOffsetNanoseconds": 0,
                    "durationNanoseconds": 1600000000,
                    "isVariableFrameRate": True,
                },
                "video": {"codec": "h264", "width": 64, "height": 36, "nominalFrameRate": 24},
            },
            "microphone": {
                "kind": "microphone",
                "status": "completed",
                "writerOutcome": "finalized",
                "fileName": "voice.wav",
                "container": "wav",
                "isFragmented": False,
                "timing": {
                    "firstSampleNanoseconds": 1020000000,
                    "lastSampleNanoseconds": 2600000000,
                    "startOffsetNanoseconds": 20000000,
                    "durationNanoseconds": 1580000000,
                    "isVariableFrameRate": False,
                },
                "audio": {"content": "microphone", "codec": "pcm", "sampleRate": 48000, "channels": 1},
            },
        },
    }
    (take_dir / "session.json").write_text(json.dumps(session_manifest))

    handover_proj = root / "handover.composite.json"
    handover_res = cli.call(
        "composite", "new", handover_proj,
        "--session", take_dir,
        "--width", "64",
        "--height", "36",
        without_workspace=True,
    )
    h_sources = {s["id"]: s for s in handover_res["project"]["sources"]}
    assert abs(h_sources["camera"]["offsetSeconds"] - 0.05) < 1e-6, h_sources["camera"]
    assert abs(h_sources["voice"]["offsetSeconds"] - 0.02) < 1e-6, h_sources["voice"]
    assert h_sources["camera"]["audioDuplicateOfSourceID"] == "voice" and h_sources["camera"]["audioMuted"] is True, h_sources["camera"]
    assert h_sources["screen"]["pointerLogPath"].endswith("pointer.ndjson"), h_sources["screen"]
    assert abs(h_sources["content-1"]["offsetSeconds"] - 0.4) < 1e-6, h_sources["content-1"]
    assert len(handover_res["project"]["marks"]) == 1, handover_res["project"]["marks"]
    assert len(handover_res["project"]["scenes"]) == 2 and handover_res["project"]["scenes"][1]["layoutID"] == "side-by-side", handover_res["project"]["scenes"]

    handover_plan = cli.call("composite", "plan", handover_proj, without_workspace=True)
    # Duplicate camera audio must not appear alongside voice in planned audio voices
    voice_ids = [v["sourceID"] for v in handover_plan["audioVoices"]]
    assert voice_ids == ["voice"], handover_plan["audioVoices"]

    # 9b. composite draft --session FOLDER: improved draft preserves originals, layout, cues, and lists changes
    draft_take_dir = root / "Draft Take"
    shutil.copytree(take_dir, draft_take_dir)
    # Place the layout cue (0.60 s) and mark (0.80 s) inside the spoken span so both scenes survive leading trim.
    draft_manifest = json.loads((draft_take_dir / "session.json").read_text())
    draft_manifest["cues"] = [
        {"kind": {"kind": "layout", "number": 3}, "clockNanoseconds": 1600000000},
        {"kind": {"kind": "content-start", "index": 0}, "clockNanoseconds": 1700000000},
        {"kind": {"kind": "mark"}, "clockNanoseconds": 1800000000},
    ]
    (draft_take_dir / "session.json").write_text(json.dumps(draft_manifest))
    # Replace voice.wav with 0.45 s silence + 0.70 s of a quiet 440 Hz tone + 0.45 s silence (1.6 s total)
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=0.45",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=0.70",
            "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono:d=0.45",
            "-filter_complex", "[1:a]volume=-25dB[quiet];[0:a][quiet][2:a]concat=n=3:v=0:a=1[a]",
            "-map", "[a]",
            "-c:a", "pcm_s16le",
            str(draft_take_dir / "voice.wav"),
        ],
        check=True,
        timeout=30,
    )
    original_digests = {
        name: digest(draft_take_dir / name)
        for name in ("camera.mov", "screen.mov", "voice.wav", "session.json")
    }

    draft_proj = root / "draft.composite.json"
    draft_preview = cli.call(
        "composite", "draft", draft_proj,
        "--session", draft_take_dir,
        "--changes-only",
        without_workspace=True,
    )
    assert draft_preview["written"] is False and not draft_proj.exists(), draft_preview
    preview_kinds = {c["kind"] for c in draft_preview["changes"]}
    assert {"speech-cleanup", "trim-leading-silence", "trim-trailing-silence"} <= preview_kinds, draft_preview

    draft_wf = root / "draft.luttyworkflow"
    draft_res = cli.call(
        "composite", "draft", draft_proj,
        "--session", draft_take_dir,
        "--emit-workflow", draft_wf,
        without_workspace=True,
    )
    assert draft_res["written"] is True and draft_proj.is_file() and draft_wf.is_file(), draft_res
    for name, before_sha in original_digests.items():
        assert digest(draft_take_dir / name) == before_sha, f"original take file modified: {name}"
    d_sources = {s["id"]: s for s in draft_res["project"]["sources"]}
    assert d_sources["voice"]["audioEdits"]["voiceMode"] == "isolate", d_sources["voice"]
    assert d_sources["voice"]["audioEdits"]["normalizeLoudness"] is True, d_sources["voice"]
    assert d_sources["voice"].get("trimStartSeconds", 0) > 0, d_sources["voice"]
    assert d_sources["voice"].get("trimEndSeconds", 0) > d_sources["voice"]["trimStartSeconds"], d_sources["voice"]
    assert [s["layoutID"] for s in draft_res["project"]["scenes"]] == ["presenter", "side-by-side"], draft_res["project"]["scenes"]
    assert len(draft_res["project"]["marks"]) == 1, draft_res["project"]["marks"]

    draft_wf_check = cli.call("automation", "validate", draft_wf, without_workspace=True)
    assert len(draft_wf_check["compositeSteps"]) == 1, draft_wf_check

    draft_plan = cli.call("composite", "plan", draft_proj, without_workspace=True)
    assert [v["sourceID"] for v in draft_plan["audioVoices"]] == ["voice"], draft_plan["audioVoices"]
    assert draft_plan["durationSeconds"] < handover_plan["durationSeconds"], (draft_plan, handover_plan)

    # Replaying the recorded draft on the take as recorded gives the same edit.
    undrafted = root / "undrafted.composite.json"
    cli.call("composite", "new", undrafted, "--session", draft_take_dir, without_workspace=True)
    replayed_plan = cli.call("composite", "plan", undrafted, "--workflow", draft_wf, without_workspace=True)
    assert abs(replayed_plan["durationSeconds"] - draft_plan["durationSeconds"]) < 1e-6, (replayed_plan, draft_plan)
    assert replayed_plan["scenes"] == draft_plan["scenes"], (replayed_plan, draft_plan)

    # A change can also be turned off in a draft that was saved with it.
    turned_off = cli.call(
        "composite", "draft", draft_proj, "--disable", "trim-leading-silence,trim-trailing-silence", "--changes-only",
        without_workspace=True,
    )
    assert "speech-cleanup" in {c["kind"] for c in turned_off["changes"]}, turned_off
    assert all(s.get("trimStartSeconds") is None and s.get("trimEndSeconds") is None
               for s in turned_off["project"]["sources"]), turned_off

    draft_no_trim = root / "draft-no-trim.composite.json"
    no_trim_res = cli.call(
        "composite", "draft", draft_no_trim,
        "--session", draft_take_dir,
        "--disable", "trim-leading-silence,trim-trailing-silence",
        without_workspace=True,
    )
    no_trim_kinds = {c["kind"] for c in no_trim_res["changes"]}
    assert "speech-cleanup" in no_trim_kinds, no_trim_res
    assert "trim-leading-silence" not in no_trim_kinds and "trim-trailing-silence" not in no_trim_kinds, no_trim_res
    nt_sources = {s["id"]: s for s in no_trim_res["project"]["sources"]}
    assert nt_sources["voice"].get("trimStartSeconds") is None and nt_sources["voice"].get("trimEndSeconds") is None, nt_sources["voice"]

    # 10. view page record --section composite|capture|stream
    view_comp = cli.call("view", "page", "record", "--section", "composite")
    assert view_comp["page"] == "record" and view_comp["recordSection"] == "composite", view_comp
    view_cap = cli.call("view", "page", "record", "--section", "capture")
    assert view_cap["page"] == "record" and view_cap["recordSection"] == "capture", view_cap
    view_stream = cli.call("view", "page", "record", "--section", "stream")
    assert view_stream["page"] == "record" and view_stream["recordSection"] == "stream", view_stream
    # --section rejected on non-record pages
    cli.call("view", "page", "media", "--section", "composite", expected=("E_USAGE", 2))

    # 11. composite annotation add / list / edit / remove + automatic step numbering + workflow emit
    ann_wf = root / "annotations-wf.json"
    unmarked_path = root / "before-annotations.json"
    shutil.copy(proj_path, unmarked_path)
    hl_res = cli.call(
        "composite", "annotation", "add", proj_path,
        "--kind", "highlight",
        "--id", "hl-1",
        "--source", "screen",
        "--start", "0.2",
        "--duration", "0.6",
        "--rect", "0.15,0.15,0.70,0.70",
        "--text", "Focus here",
        "--fade-in", "0.05",
        "--fade-out", "0.05",
        "--color", "#FFFF00",
        "--fill-opacity", "0.9",
        "--emit-workflow", ann_wf,
        without_workspace=True,
    )
    for option in ("--fill-opacity", "--stroke-width"):
        cli.call("composite", "annotation", "add", proj_path, "--kind", "step", "--source", "screen", "--start", "0.2",
                 option, "0.2", without_workspace=True, expected=("E_USAGE", 2))
    hl = hl_res["annotation"]
    assert hl["id"] == "hl-1" and hl["kind"] == "highlight", hl
    assert hl["anchor"] == {"kind": "source", "sourceID": "screen"}, hl
    assert hl["text"] == "Focus here", hl
    assert abs(hl["timing"]["startSeconds"] - 0.2) < 1e-6 and abs(hl["timing"]["endSeconds"] - 0.8) < 1e-6, hl
    assert hl["style"]["colorHex"] == "#FFFF00" and hl["style"]["revision"] == 1, hl

    arrow_res = cli.call(
        "composite", "annotation", "add", proj_path,
        "--kind", "arrow",
        "--id", "arr-1",
        "--anchor", "canvas",
        "--start", "0.3",
        "--end", "0.9",
        "--from", "0.1,0.1",
        "--to", "0.5,0.5",
        "--text", "Click",
        without_workspace=True,
    )
    assert arrow_res["annotation"]["anchor"] == {"kind": "canvas"}, arrow_res

    cli.call(
        "composite", "annotation", "add", proj_path,
        "--kind", "step",
        "--id", "step-late",
        "--source", "screen",
        "--start", "0.8",
        "--duration", "0.4",
        "--text", "Second",
        without_workspace=True,
    )
    cli.call(
        "composite", "annotation", "add", proj_path,
        "--kind", "step",
        "--id", "step-early",
        "--source", "screen",
        "--start", "0.2",
        "--duration", "0.4",
        "--text", "First",
        without_workspace=True,
    )

    listed = cli.call("composite", "annotation", "list", proj_path, without_workspace=True)
    assert listed["count"] == 4, listed
    by_id = {item["id"]: item for item in listed["annotations"]}
    assert by_id["step-early"]["stepNumber"] == 1 and by_id["step-late"]["stepNumber"] == 2, by_id

    edited = cli.call(
        "composite", "annotation", "edit", proj_path, "step-late",
        "--start", "0.1",
        "--text", "Now first",
        "--color", "#52EB8C",
        "--emit-workflow", ann_wf,
        without_workspace=True,
    )
    assert edited["annotation"]["stepNumber"] == 1, edited
    assert edited["annotation"]["text"] == "Now first", edited
    assert edited["annotation"]["style"]["revision"] == 2, edited
    edited_by_id = {item["id"]: item for item in edited["annotations"]}
    assert edited_by_id["step-early"]["stepNumber"] == 2, edited_by_id

    removed = cli.call(
        "composite", "annotation", "remove", proj_path, "step-late",
        "--emit-workflow", ann_wf,
        without_workspace=True,
    )
    assert removed["removedID"] == "step-late", removed
    rem_by_id = {item["id"]: item for item in removed["annotations"]}
    assert "step-late" not in rem_by_id and rem_by_id["step-early"]["stepNumber"] == 1, rem_by_id

    ann_wf_val = cli.call("automation", "validate", ann_wf, without_workspace=True)
    assert ann_wf_val["version"] == 20 and len(ann_wf_val["compositeSteps"]) == 3, ann_wf_val

    ann_frame_png = root / "annotated-frame.png"
    ann_frame_res = cli.call("composite", "frame", ann_frame_png, proj_path, "--time", "0.5", without_workspace=True)
    assert ann_frame_png.is_file() and ann_frame_res["width"] == 64 and ann_frame_res["height"] == 36, ann_frame_res

    # The callouts are drawn, and replaying the workflow on the untouched project draws the same picture.
    unmarked_png, replayed_png = root / "unmarked-frame.png", root / "replayed-frame.png"
    cli.call("composite", "frame", unmarked_png, unmarked_path, "--time", "0.5", without_workspace=True)
    cli.call("composite", "frame", replayed_png, unmarked_path, "--time", "0.5", "--workflow", ann_wf, without_workspace=True)
    assert ann_frame_png.read_bytes() != unmarked_png.read_bytes()
    assert ann_frame_png.read_bytes() == replayed_png.read_bytes()

    for bad in (
        ("add", proj_path, "--kind", "arrow", "--from", "0.5,0.5", "--to", "0.5,0.5"),
        ("add", proj_path, "--kind", "arrow", "--rect", "0.1,0.1,0.5,0.5", "--from", "0.2,0.2"),
        ("add", proj_path, "--kind", "highlight", "--start", "1", "--end", "1.01"),
        ("edit", proj_path, "hl-1"),
    ):
        cli.call("composite", "annotation", *bad, without_workspace=True, expected=("E_USAGE", 2))

    # 13. Reusable lesson themes (Plan 157): save from lesson 1 with custom layout, unnamed logo carrying
    # PNG text metadata, header-before-lower-third ordering, bad {date:...} words, title-card style and
    # background; delete originals; apply to lesson 2 (with a hand-changed scene on an existing custom
    # layout, an existing still background with stale crop/profile/times, unmatched layout, and extra
    # lesson parts); verify metadata stripping, neutral image naming, name-only text matching without
    # overwriting tokens, preserved hand-changed scene and notice, workflow replay + missing-asset/font
    # failure, undo/redo, and identical frames before and after theme remove.
    themes_file = root / "lesson-themes-scenario" / "LessonThemes.json"
    themes_env = {"LUTTY_LESSON_THEMES_PATH": str(themes_file)}

    lesson1_cam = root / "lesson1-camera-secret.mp4"
    lesson1_screen = root / "lesson1-screen-secret.mp4"
    lesson1_bg = root / "lesson1-bg-secret.png"
    lesson1_logo = root / "secret-lesson1-logo.png"
    make_video(lesson1_cam, "0xAA3333", duration=0.8, with_audio=False)
    make_video(lesson1_screen, "0x3355AA", duration=0.8, with_audio=False)
    write_solid_png(lesson1_bg, 64, 36, (18, 32, 48))
    write_solid_rgba_png(lesson1_logo, 24, 24, (255, 220, 40, 255))
    # Embed PNG tEXt metadata into the source logo so we can prove saving strips it.
    raw_logo = lesson1_logo.read_bytes()
    assert raw_logo.endswith(b"\x00\x00\x00\x00IEND\xaeB`\x82")
    text_payload = b"Author\x00Dr. Alice Secret GPS 51.5074"
    text_chunk = (
        struct.pack(">I", len(text_payload))
        + b"tEXt"
        + text_payload
        + struct.pack(">I", zlib.crc32(b"tEXt" + text_payload) & 0xFFFFFFFF)
    )
    lesson1_logo.write_bytes(raw_logo[:-12] + text_chunk + raw_logo[-12:])
    assert b"Dr. Alice Secret GPS" in lesson1_logo.read_bytes()

    lesson1_path = root / "lesson1.composite.json"
    cli.call(
        "composite", "new", lesson1_path,
        "--camera", lesson1_cam,
        "--screen", lesson1_screen,
        "--background", lesson1_bg,
        "--layout", "presenter",
        "--width", "64", "--height", "36", "--fps", "24",
        "--name", "Secret Lesson One",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "scene", lesson1_path,
        "--action", "title-card",
        "--time", "0", "--duration", "0.3",
        "--title", "Secret Lesson One Title",
        "--speaker", "Dr. Alice Secret",
        "--background-hex", "#1E293B",
        "--background-bottom-hex", "#0F172A",
        without_workspace=True, env_overrides=themes_env,
    )
    # Give lesson 1 a custom layout and explicit title-card font/colour.
    lesson1_doc = json.loads(lesson1_path.read_text())
    lesson1_doc["scenes"][0]["titleCard"]["fontName"] = "Helvetica Neue"
    lesson1_doc["scenes"][0]["titleCard"]["textColorHex"] = "#FACC15"
    lesson1_doc["customLayouts"].append({
        "id": "course-split",
        "name": "Course Split",
        "number": 0,
        "slots": [
            {"id": "focus", "role": "focus", "frame": {"x": 0.04, "y": 0.08, "width": 0.62, "height": 0.84},
             "shape": {"kind": "rounded", "cornerFraction": 0.05}, "fit": "fit", "hasShadow": False,
             "zOrder": 1, "isMirrored": False},
            {"id": "camera", "role": "camera", "frame": {"x": 0.70, "y": 0.16, "width": 0.26, "height": 0.68},
             "shape": {"kind": "rounded", "cornerFraction": 0.08}, "fit": "fill", "hasShadow": False,
             "zOrder": 2, "isMirrored": False},
        ],
    })
    lesson1_path.write_text(json.dumps(lesson1_doc, indent=2))

    # Add logo WITHOUT --name (so default name is the file stem), add Header BEFORE Lower Third
    # (so Header gets text-1 and Lower Third gets text-2), and add a {date:...} with quoted words.
    cli.call(
        "composite", "layout", "part", "add", lesson1_path,
        "--layout", "presenter", "--kind", "image",
        "--path", lesson1_logo, "--rect", "0.68,0.06,0.26,0.26",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "part", "add", lesson1_path,
        "--layout", "presenter", "--kind", "text", "--name", "Header",
        "--text", "{title}", "--font", "Helvetica Neue",
        "--text-color", "#FFFFFF", "--rect", "0.06,0.06,0.40,0.12",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "part", "add", lesson1_path,
        "--layout", "presenter", "--kind", "text", "--name", "Lower Third",
        "--text", "Dr. Alice Secret", "--font", "Helvetica Neue",
        "--text-color", "#FACC15", "--bg-color", "#111318CC",
        "--rect", "0.06,0.78,0.44,0.14",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "part", "add", lesson1_path,
        "--layout", "presenter", "--kind", "text", "--name", "Date Stamp",
        "--text", "{date:'Dr. Alice Secret' yyyy}", "--font", "Helvetica Neue",
        "--text-color", "#FFFFFF", "--rect", "0.52,0.78,0.40,0.12",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "slot", "set", lesson1_path, "camera",
        "--layout", "side-by-side", "--shape", "circle",
        without_workspace=True, env_overrides=themes_env,
    )

    saved_theme = cli.call(
        "composite", "theme", "save", "Course Look", "--from", lesson1_path,
        without_workspace=True, env_overrides=themes_env,
    )
    assert saved_theme["name"] == "Course Look" and saved_theme["hasTitleCardStyle"] is True, saved_theme
    assert saved_theme["hasBackgroundImage"] is True, saved_theme
    assert {"course-split", "presenter", "side-by-side"} <= set(saved_theme["layoutIDs"]), saved_theme

    # Duplicate save is refused without --replace.
    cli.call(
        "composite", "theme", "save", "Course Look", "--from", lesson1_path,
        without_workspace=True, expected=("E_EXISTS", 1), env_overrides=themes_env,
    )
    listed_themes = cli.call("composite", "theme", "list", without_workspace=True, env_overrides=themes_env)
    assert listed_themes["count"] == 1 and listed_themes["themes"][0]["name"] == "Course Look", listed_themes
    shown_theme = cli.call("composite", "theme", "show", "Course Look", without_workspace=True, env_overrides=themes_env)
    assert shown_theme["name"] == "Course Look" and shown_theme["layoutCount"] >= 3, shown_theme

    # Theme file must contain none of lesson 1's source paths, filename stems, or typed words; token stays.
    raw_theme_store = themes_file.read_text(encoding="utf-8")
    for forbidden in (
        "Secret Lesson One",
        "Dr. Alice Secret",
        "lesson1-camera-secret",
        "lesson1-screen-secret",
        "lesson1-bg-secret",
        "secret-lesson1-logo",
        str(lesson1_cam),
        str(lesson1_logo),
    ):
        assert forbidden not in raw_theme_store, f"Unexpected lesson 1 leak in theme store: {forbidden}"
    saved_presenter = next(l for l in shown_theme["theme"]["layouts"] if l["id"] == "presenter")
    saved_parts_by_name = {p["name"]: p for p in saved_presenter["customParts"]}
    assert "Image" in saved_parts_by_name, saved_parts_by_name
    assert saved_parts_by_name["Header"]["content"]["text"]["text"] == "{title}", saved_parts_by_name
    assert saved_parts_by_name["Lower Third"]["content"]["text"]["text"] == "", saved_parts_by_name
    assert saved_parts_by_name["Date Stamp"]["content"]["text"]["text"] == "", saved_parts_by_name

    # Stored logo PNG must have its tEXt / EXIF / XMP metadata stripped.
    stored_logo_rel = saved_parts_by_name["Image"]["content"]["path"]
    assert stored_logo_rel.startswith("LessonThemeAssets/") and stored_logo_rel.endswith(".png"), stored_logo_rel
    stored_logo_path = themes_file.parent / stored_logo_rel
    stored_logo_bytes = stored_logo_path.read_bytes()
    assert stored_logo_bytes.startswith(b"\x89PNG\r\n\x1a\n")
    for forbidden_meta in (b"tEXt", b"iTXt", b"zTXt", b"eXIf", b"Dr. Alice Secret", b"51.5074"):
        assert forbidden_meta not in stored_logo_bytes, f"Metadata leaked into theme PNG: {forbidden_meta!r}"

    # Delete original logo and background files before applying to lesson 2.
    lesson1_logo.unlink()
    lesson1_bg.unlink()
    assert not lesson1_logo.exists() and not lesson1_bg.exists()

    # Lesson 2: different length (2.0 s), existing still background with stale crop/profile/label/times,
    # its own presenter Lower Third (added FIRST so its ID collides with theme Header's ID!), its own
    # Header words, extra Lesson Note + lesson badge image, an unmatched "screen" scene, and a hand-edited
    # scene on "side-by-side" which lesson 2 ALREADY has in customLayouts.
    lesson2_cam = root / "lesson2-camera.mp4"
    lesson2_screen = root / "lesson2-screen.mp4"
    lesson2_old_bg = root / "lesson2-old-bg.png"
    lesson2_badge = root / "lesson2-badge.png"
    make_video(lesson2_cam, "0x227755", duration=2.0, with_audio=False)
    make_video(lesson2_screen, "0x444488", duration=2.0, with_audio=False)
    write_solid_png(lesson2_old_bg, 64, 36, (90, 20, 20))
    write_solid_rgba_png(lesson2_badge, 16, 16, (40, 200, 120, 255))

    lesson2_path = root / "lesson2.composite.json"
    cli.call(
        "composite", "new", lesson2_path,
        "--camera", lesson2_cam,
        "--screen", lesson2_screen,
        "--background", lesson2_old_bg,
        "--layout", "screen",
        "--width", "64", "--height", "36", "--fps", "24",
        "--name", "Lesson Two",
        without_workspace=True, env_overrides=themes_env,
    )
    # Give lesson 2's existing still background stale crop, profile, label, and times to verify reset.
    lesson2_doc = json.loads(lesson2_path.read_text())
    bg_src = next(s for s in lesson2_doc["sources"] if s["role"] == "background")
    bg_src["label"] = "Stale Lesson Background"
    bg_src["offsetSeconds"] = 0.25
    bg_src["trimStartSeconds"] = 0.1
    bg_src["inputProfile"] = "display"
    bg_src["region"] = {"rect": {"x": 0.1, "y": 0.1, "width": 0.5, "height": 0.5}}
    lesson2_path.write_text(json.dumps(lesson2_doc, indent=2))

    # Add Lower Third FIRST (gets text-1, colliding with theme Header's text-1), Header SECOND, plus
    # lesson-owned text and image parts on presenter, and put side-by-side in customLayouts first.
    cli.call(
        "composite", "layout", "part", "add", lesson2_path,
        "--layout", "presenter", "--kind", "text", "--name", "Lower Third",
        "--text", "Prof. Bob Caption", "--font", "Helvetica Neue",
        "--text-color", "#FFFFFF", "--rect", "0.06,0.78,0.44,0.14",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "part", "add", lesson2_path,
        "--layout", "presenter", "--kind", "text", "--name", "Header",
        "--text", "Old Header Words", "--font", "Helvetica Neue",
        "--text-color", "#FFFFFF", "--rect", "0.06,0.06,0.40,0.12",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "part", "add", lesson2_path,
        "--layout", "presenter", "--kind", "text", "--name", "Lesson Note",
        "--text", "Keep This Note", "--font", "Helvetica Neue",
        "--text-color", "#FFFFFF", "--rect", "0.06,0.42,0.36,0.10",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "part", "add", lesson2_path,
        "--layout", "presenter", "--kind", "image", "--name", "Lesson Badge",
        "--path", lesson2_badge, "--rect", "0.06,0.22,0.14,0.14",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "layout", "slot", "set", lesson2_path, "camera",
        "--layout", "side-by-side", "--shape", "rounded",
        without_workspace=True, env_overrides=themes_env,
    )

    cli.call(
        "composite", "scene", lesson2_path,
        "--action", "title-card",
        "--id", "scene-card", "--time", "0", "--duration", "0.5",
        "--title", "Lesson Two Real Title", "--speaker", "Prof. Bob Real",
        "--background-hex", "#111318",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "scene", lesson2_path,
        "--action", "cut", "--id", "scene-presenter", "--time", "0.8", "--layout", "presenter",
        without_workspace=True, env_overrides=themes_env,
    )
    cli.call(
        "composite", "scene", lesson2_path,
        "--action", "cut", "--id", "scene-hand", "--time", "1.6", "--layout", "side-by-side",
        without_workspace=True, env_overrides=themes_env,
    )
    # Hand-edit scene-hand on "side-by-side" (already in lesson2.customLayouts -> written to both places).
    cli.call(
        "composite", "layout", "slot", "set", lesson2_path, "camera",
        "--scene", "scene-hand", "--rect", "0.10,0.10,0.30,0.30",
        without_workspace=True, env_overrides=themes_env,
    )

    before_lesson2 = json.loads(lesson2_path.read_text())
    before_scene_timing = [
        (s["id"], s["startSeconds"], s.get("durationSeconds"), s["layoutID"],
         s.get("focusSourceID"), s.get("secondarySourceID"), s.get("cameraSourceID"))
        for s in before_lesson2["scenes"]
    ]
    before_theme_png = root / "lesson2-before-theme.png"
    cli.call("composite", "frame", before_theme_png, lesson2_path, "--time", "1.0", without_workspace=True)

    # Apply theme with workspace undo tracking and --emit-workflow.
    theme_cli = CLI(cli.binary, root / "lesson-themes-workspace.json")
    theme_cli.call("workspace", "init", env_overrides=themes_env)
    theme_wf = root / "lesson-theme-workflow.json"
    applied_theme = theme_cli.call(
        "composite", "theme", "apply", "Course Look", lesson2_path,
        "--emit-workflow", theme_wf,
        env_overrides=themes_env,
    )
    assert applied_theme["changed"] is True and applied_theme["historyRecorded"] is True, applied_theme
    assert {"course-split", "presenter", "side-by-side"} <= set(applied_theme["updatedLayouts"]), applied_theme
    assert applied_theme["updatedTitleCards"] == 1 and applied_theme["updatedBackground"] is True, applied_theme
    assert applied_theme["preservedCustomScenes"] == ["scene-hand"], applied_theme
    assert applied_theme["keptCustomSceneCount"] == 1, applied_theme
    assert "1 scene kept its own layout" in applied_theme["note"], applied_theme
    assert any(sid != "scene-hand" for sid in applied_theme["keptUnmatchedScenes"]), applied_theme

    # Saved workflow must keep store-relative asset paths (no user/temp directory prefix).
    raw_theme_wf = theme_wf.read_text(encoding="utf-8")
    assert "LessonThemeAssets/" in raw_theme_wf, raw_theme_wf
    assert str(themes_file.parent) not in raw_theme_wf, raw_theme_wf

    after_lesson2 = json.loads(lesson2_path.read_text())
    after_scene_timing = [
        (s["id"], s["startSeconds"], s.get("durationSeconds"), s["layoutID"],
         s.get("focusSourceID"), s.get("secondarySourceID"), s.get("cameraSourceID"))
        for s in after_lesson2["scenes"]
    ]
    assert after_scene_timing == before_scene_timing, (before_scene_timing, after_scene_timing)

    # Title-card words stayed, style updated.
    card_after = next(s for s in after_lesson2["scenes"] if s["id"] == "scene-card")["titleCard"]
    assert card_after["title"] == "Lesson Two Real Title" and card_after["speaker"] == "Prof. Bob Real", card_after
    assert card_after["background"] == {"kind": "gradient", "topHex": "#1E293B", "bottomHex": "#0F172A"}, card_after
    assert card_after["textColorHex"] == "#FACC15", card_after

    # Existing still background had its stale crop, profile, label, and times reset.
    bg_after = next(s for s in after_lesson2["sources"] if s["role"] == "background")
    assert bg_after["label"] == "Theme Background" and bg_after["offsetSeconds"] == 0, bg_after
    assert bg_after.get("region") is None and bg_after.get("inputProfile") is None, bg_after
    assert bg_after.get("trimStartSeconds") is None and Path(bg_after["path"]).is_file(), bg_after

    # Presenter matched text by name only (never overwriting {title}), kept Lower Third words with theme
    # colour, added theme's neutral-named Image, and carried over Lesson Note and Lesson Badge.
    presenter_after = next(l for l in after_lesson2["customLayouts"] if l["id"] == "presenter")
    parts_after = {p["name"]: p for p in presenter_after["customParts"]}
    assert "Image" in parts_after and Path(parts_after["Image"]["content"]["path"]).is_file(), parts_after
    assert parts_after["Header"]["content"]["text"]["text"] == "{title}", parts_after
    assert parts_after["Lower Third"]["content"]["text"]["text"] == "Prof. Bob Caption", parts_after
    assert parts_after["Lower Third"]["content"]["text"]["textColorHex"] == "#FACC15", parts_after
    assert parts_after["Lesson Note"]["content"]["text"]["text"] == "Keep This Note", parts_after
    assert "Lesson Badge" in parts_after, parts_after

    # Hand-edited scene on an already-custom layout kept its manual camera frame.
    hand_scene_after = next(s for s in after_lesson2["scenes"] if s["id"] == "scene-hand")
    hand_cam_slot = next(sl for sl in hand_scene_after["customLayout"]["slots"] if sl["id"] == "camera")
    assert abs(hand_cam_slot["frame"]["x"] - 0.10) < 1e-6 and abs(hand_cam_slot["frame"]["width"] - 0.30) < 1e-6, hand_cam_slot

    # Rendered frame changed using the copied theme-store logo after original logo was deleted.
    after_theme_png = root / "lesson2-after-theme.png"
    cli.call("composite", "frame", after_theme_png, lesson2_path, "--time", "1.0", without_workspace=True)
    assert after_theme_png.read_bytes() != before_theme_png.read_bytes()

    # Emitted workflow validates as version 20 with 1 composite step.
    theme_wf_val = cli.call("automation", "validate", theme_wf, without_workspace=True)
    assert theme_wf_val["version"] == 20 and len(theme_wf_val["compositeSteps"]) == 1, theme_wf_val

    # Undo restores lesson 2 in one step; replaying the workflow produces the exact same frame as apply.
    theme_cli.call("history", "undo", env_overrides=themes_env)
    assert json.loads(lesson2_path.read_text()) == before_lesson2
    undone_theme_png = root / "lesson2-undone-theme.png"
    cli.call("composite", "frame", undone_theme_png, lesson2_path, "--time", "1.0", without_workspace=True)
    assert undone_theme_png.read_bytes() == before_theme_png.read_bytes()

    replayed_theme_png = root / "lesson2-replayed-theme.png"
    cli.call(
        "composite", "frame", replayed_theme_png, lesson2_path,
        "--time", "1.0", "--workflow", theme_wf,
        without_workspace=True, env_overrides=themes_env,
    )
    assert replayed_theme_png.read_bytes() == after_theme_png.read_bytes()

    theme_cli.call("history", "redo", env_overrides=themes_env)
    assert json.loads(lesson2_path.read_text()) == after_lesson2

    # Missing font is refused with a clear message naming it, unless --font supplies a replacement.
    theme_store_doc = json.loads(themes_file.read_text(encoding="utf-8"))
    missing_theme_entry = json.loads(json.dumps(theme_store_doc["themes"][0]))
    missing_theme_entry["name"] = "MissingFontTheme"
    missing_theme_entry["theme"]["titleCardStyle"]["fontName"] = "NoSuchLuttyFont999"
    for layout in missing_theme_entry["theme"]["layouts"]:
        for part in layout.get("customParts") or []:
            if part["content"]["kind"] == "text":
                part["content"]["text"]["fontName"] = "NoSuchLuttyFont999"
    theme_store_doc["themes"].append(missing_theme_entry)
    themes_file.write_text(json.dumps(theme_store_doc), encoding="utf-8")

    missing_font_err = cli.call(
        "composite", "theme", "apply", "MissingFontTheme", lesson2_path,
        without_workspace=True, expected=("E_COMPOSITE", 1), env_overrides=themes_env,
    )
    assert "NoSuchLuttyFont999" in missing_font_err, missing_font_err

    replaced_font = cli.call(
        "composite", "theme", "apply", "MissingFontTheme", lesson2_path, "--font", "Menlo",
        without_workspace=True, env_overrides=themes_env,
    )
    assert replaced_font["replacedFonts"] == {"NoSuchLuttyFont999": "Menlo"}, replaced_font
    lesson2_menlo = json.loads(lesson2_path.read_text())
    menlo_card = next(s for s in lesson2_menlo["scenes"] if s["id"] == "scene-card")["titleCard"]
    assert menlo_card["title"] == "Lesson Two Real Title" and menlo_card["fontName"] == "Menlo", menlo_card

    # Renaming and removing saved themes leaves existing lessons rendering pixel-identically.
    before_remove_png = root / "lesson2-before-theme-remove.png"
    cli.call("composite", "frame", before_remove_png, lesson2_path, "--time", "1.0", without_workspace=True)
    renamed_theme = cli.call(
        "composite", "theme", "rename", "Course Look", "Course Look v2",
        without_workspace=True, env_overrides=themes_env,
    )
    assert renamed_theme["name"] == "Course Look v2" and renamed_theme["previousName"] == "Course Look", renamed_theme
    cli.call("composite", "theme", "remove", "Course Look v2", without_workspace=True, env_overrides=themes_env)
    cli.call("composite", "theme", "remove", "MissingFontTheme", without_workspace=True, env_overrides=themes_env)
    assert cli.call("composite", "theme", "list", without_workspace=True, env_overrides=themes_env)["count"] == 0

    after_remove_png = root / "lesson2-after-theme-remove.png"
    cli.call("composite", "frame", after_remove_png, lesson2_path, "--time", "1.0", without_workspace=True)
    assert after_remove_png.read_bytes() == before_remove_png.read_bytes()

    # Replaying a workflow fails with an error naming the missing font or missing stored image.
    missing_font_wf = root / "lesson-theme-missing-font-workflow.json"
    missing_font_wf_doc = json.loads(theme_wf.read_text(encoding="utf-8"))
    missing_font_wf_doc["composite"][0]["change"]["theme"]["titleCardStyle"]["fontName"] = "NoSuchWorkflowFont999"
    missing_font_wf.write_text(json.dumps(missing_font_wf_doc), encoding="utf-8")
    wf_font_err = cli.call(
        "composite", "frame", root / "wf-missing-font.png", lesson2_path,
        "--time", "1.0", "--workflow", missing_font_wf,
        without_workspace=True, expected=("E_AUTOMATION", 1), env_overrides=themes_env,
    )
    assert "NoSuchWorkflowFont999" in wf_font_err, wf_font_err

    stored_logo_path.unlink()
    wf_img_err = cli.call(
        "composite", "frame", root / "wf-missing-img.png", lesson2_path,
        "--time", "1.0", "--workflow", theme_wf,
        without_workspace=True, expected=("E_AUTOMATION", 1), env_overrides=themes_env,
    )
    assert stored_logo_path.name in wf_img_err, wf_img_err

    # 14. composite chapter add / rename / list / remove + MP4 chapter track read back with ffprobe
    assert shutil.which("ffprobe"), "ffprobe is required to verify exported chapter tracks."

    def read_chapters(video_path):
        out = subprocess.run(
            ["ffprobe", "-v", "error", "-print_format", "json", "-show_chapters", str(video_path)],
            capture_output=True,
            text=True,
            check=True,
            timeout=30,
        ).stdout
        return json.loads(out).get("chapters", [])

    chapter_clip = root / "chapters-src.mp4"
    make_video(chapter_clip, "0x336699", duration=3.0, with_audio=True)
    chap_proj = root / "chapters.composite.json"
    cli.call(
        "composite", "new", chap_proj,
        "--screen", chapter_clip,
        "--layout", "screen",
        "--width", "64",
        "--height", "36",
        "--fps", "24",
        "--name", "Class Chapters",
        without_workspace=True,
    )
    chap_clean_proj = root / "chapters-clean.composite.json"
    clean = json.loads(chap_proj.read_text())
    clean["output"]["container"] = "mov"
    chap_clean_proj.write_text(json.dumps(clean))

    chap_wf = root / "chapters-wf.json"
    added_ch1 = cli.call(
        "composite", "chapter", "add", chap_proj,
        "--time", "1.0",
        "--id", "mark-1",
        "--emit-workflow", chap_wf,
        without_workspace=True,
    )
    assert added_ch1["id"] == "mark-1", added_ch1
    cli.call(
        "composite", "chapter", "add", chap_proj,
        "--time", "2.0",
        "--id", "mark-2",
        without_workspace=True,
    )
    renamed_ch1 = cli.call(
        "composite", "chapter", "rename", chap_proj, "mark-1",
        "--name", "Main Idea",
        "--emit-workflow", chap_wf,
    )
    assert renamed_ch1["historyRecorded"] is True, renamed_ch1
    cli.call("history", "undo")
    assert json.loads(chap_proj.read_text())["marks"][0].get("label") is None
    cli.call("history", "redo")
    assert renamed_ch1["mark"]["label"] == "Main Idea", renamed_ch1

    listed_ch = cli.call("composite", "chapter", "list", chap_proj, without_workspace=True)
    assert listed_ch["count"] == 3, listed_ch
    assert [(c["id"], c["timestamp"], c["title"]) for c in listed_ch["chapters"]] == [
        (None, "0:00", "Opening"),
        ("mark-1", "0:01", "Main Idea"),
        ("mark-2", "0:02", "Chapter 3"),
    ], listed_ch
    assert abs(listed_ch["chapters"][1]["seconds"] - 1.0) < 1e-6, listed_ch
    assert abs(listed_ch["chapters"][2]["seconds"] - 2.0) < 1e-6, listed_ch

    chap_wf_val = cli.call("automation", "validate", chap_wf, without_workspace=True)
    assert chap_wf_val["version"] == 20 and len(chap_wf_val["compositeSteps"]) == 2, chap_wf_val

    chap_mp4 = root / "chapters-out.mp4"
    cli.call("composite", "run", chap_mp4, chap_proj, without_workspace=True)
    probed_chapters = read_chapters(chap_mp4)
    assert len(probed_chapters) == 3, probed_chapters
    assert [c["tags"]["title"] for c in probed_chapters] == ["Opening", "Main Idea", "Chapter 3"], probed_chapters
    assert abs(float(probed_chapters[0]["start_time"]) - 0.0) < 0.05, probed_chapters
    assert abs(float(probed_chapters[1]["start_time"]) - 1.0) < 0.05, probed_chapters
    assert abs(float(probed_chapters[2]["start_time"]) - 2.0) < 0.05, probed_chapters
    assert abs(float(probed_chapters[2]["end_time"]) - 3.0) < 0.1, probed_chapters

    # Replaying the emitted chapter workflow on the untouched project writes the same chapters, in a MOV too.
    replayed_chap_mp4 = root / "chapters-replayed.mov"
    cli.call("composite", "run", replayed_chap_mp4, chap_clean_proj, "--workflow", chap_wf, without_workspace=True)
    replayed_chapters = read_chapters(replayed_chap_mp4)
    assert [c["tags"]["title"] for c in replayed_chapters] == ["Opening", "Main Idea", "Chapter 3"], replayed_chapters

    # Turning chapters off via --no-chapters writes no chapters into the file.
    no_chap_mp4 = root / "chapters-disabled.mp4"
    cli.call("composite", "run", no_chap_mp4, chap_proj, "--no-chapters", without_workspace=True)
    assert read_chapters(no_chap_mp4) == [], read_chapters(no_chap_mp4)

    # A failed workflow write must leave the saved chapter names intact.
    bad_workflow = root / "invalid-chapter-workflow.json"
    bad_workflow.write_text("invalid")
    before_failed_rename = chap_proj.read_bytes()
    cli.call("composite", "chapter", "rename", chap_proj, "mark-2", "--name", "Lost",
             "--emit-workflow", bad_workflow, expected=("E_AUTOMATION", 1))
    assert chap_proj.read_bytes() == before_failed_rename

    # The cover and the second chapter refer to the same original time.
    covers = root / "notice.json"
    covers.write_text(json.dumps([{
        "id": "notice", "sourceID": "screen", "start": 2, "end": 2.5, "style": "solid", "enabled": True,
        "points": [{"seconds": 2, "rect": {"x": 0.25, "y": 0.25, "width": 0.5, "height": 0.5}}],
    }]))
    cli.call("composite", "cover", "set", chap_proj, covers, without_workspace=True)
    # Cut through the first mark and check the later one against both the website list and the movie.
    cli.call("composite", "chapter", "rename", chap_proj, "mark-2", "--name", "Discussion")
    cli.call("composite", "scene", chap_proj, "--action", "remove-range", "--start", "0.75", "--end", "1.25")
    cut_list = cli.call("composite", "chapter", "list", chap_proj)
    assert cut_list["text"] == "0:00 Opening\n0:01 Discussion", cut_list
    cut_movie = root / "chapters-cut.mp4"
    cli.call("composite", "run", cut_movie, chap_proj, without_workspace=True)
    cut_chapters = read_chapters(cut_movie)
    assert [c["tags"]["title"] for c in cut_chapters] == ["Opening", "Discussion"], cut_chapters
    assert abs(float(cut_chapters[1]["start_time"]) - 1.5) < 0.05, cut_chapters
    frames = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(cut_movie), "-vf", "crop=4:4", "-pix_fmt", "rgb24",
        "-f", "rawvideo", "pipe:1",
    ], timeout=30)
    # At 24 fps the cut shifts [2, 2.5) to frames 36 through 47 inclusive.
    covered = [i for i in range(len(frames) // 48) if max(frames[i * 48:(i + 1) * 48]) < 20]
    assert covered == list(range(36, 48)), covered
    cli.call("history", "undo")

    # Removing all marks also writes no chapters into the file.
    cli.call("composite", "chapter", "remove", chap_proj, "mark-1", without_workspace=True)
    cli.call("composite", "chapter", "remove", chap_proj, "mark-2", without_workspace=True)
    empty_list = cli.call("composite", "chapter", "list", chap_proj, without_workspace=True)
    assert empty_list["count"] == 0 and empty_list["chapters"] == [], empty_list
    removed_chap_mp4 = root / "chapters-removed.mp4"
    cli.call("composite", "run", removed_chap_mp4, chap_proj, without_workspace=True)
    assert read_chapters(removed_chap_mp4) == [], read_chapters(removed_chap_mp4)

    # Invalid chapter CLI usage fails cleanly with E_USAGE.
    for bad in (
        ("add", chap_proj),
        ("rename", chap_proj, "missing-id", "--name", "Nope"),
        ("remove", chap_proj, "missing-id"),
    ):
        cli.call("composite", "chapter", *bad, without_workspace=True, expected=("E_USAGE", 2))


@scenario(name="composite_regions_cli", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("composite",))
def composite_regions_cli(cli, root):
    import zlib

    assert shutil.which("ffmpeg"), "ffmpeg is required to generate the composite_regions_cli fixture."

    def read_png_pixels(path):
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {path}"
        pos = 8
        width = height = bit_depth = color_type = None
        idat = bytearray()
        while pos < len(data):
            length = struct.unpack(">I", data[pos:pos + 4])[0]
            kind = data[pos + 4:pos + 8]
            chunk_data = data[pos + 8:pos + 8 + length]
            pos += 12 + length
            if kind == b"IHDR":
                width, height, bit_depth, color_type = struct.unpack(">IIBB", chunk_data[:10])
            elif kind == b"IDAT":
                idat.extend(chunk_data)
            elif kind == b"IEND":
                break
        assert bit_depth == 8 and color_type in (2, 6), (width, height, bit_depth, color_type)
        bpp = 4 if color_type == 6 else 3
        stride = width * bpp
        raw = zlib.decompress(bytes(idat))
        out = bytearray(height * stride)
        in_pos = 0
        for y in range(height):
            flt = raw[in_pos]
            in_pos += 1
            row = bytearray(raw[in_pos:in_pos + stride])
            in_pos += stride
            prev_offset = (y - 1) * stride
            out_offset = y * stride
            for i in range(stride):
                a = out[out_offset + i - bpp] if i >= bpp else 0
                b = out[prev_offset + i] if y > 0 else 0
                c = out[prev_offset + i - bpp] if (y > 0 and i >= bpp) else 0
                val = row[i]
                if flt == 1:
                    val = (val + a) & 0xFF
                elif flt == 2:
                    val = (val + b) & 0xFF
                elif flt == 3:
                    val = (val + ((a + b) >> 1)) & 0xFF
                elif flt == 4:
                    p = a + b - c
                    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                    pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                    val = (val + pr) & 0xFF
                out[out_offset + i] = val
        return width, height, bpp, bytes(out)

    def sample_rgb(img, x, y):
        width, height, bpp, pixels = img
        px = min(width - 1, max(0, int(round(x))))
        py = min(height - 1, max(0, int(round(y))))
        off = (py * width + px) * bpp
        return pixels[off], pixels[off + 1], pixels[off + 2]

    # 1. Generate a 2-second 320x180 synthetic multi-panel recording with audio:
    #    - Bright red screen panel (left): x=10..200, y=10..170
    #    - Bright green camera panel (top-right): x=212..310, y=10..85
    #    - Bright blue ignored panel (bottom-right): x=212..310, y=95..170
    clip = root / "meeting-recording.mp4"
    filter_expr = (
        "color=c=0x101014:s=320x180:r=24:d=2.0,"
        "drawbox=x=10:y=10:w=190:h=160:color=0xEE2222:t=fill,"
        "drawbox=x=212:y=10:w=98:h=75:color=0x22EE22:t=fill,"
        "drawbox=x=212:y=95:w=98:h=75:color=0x2244EE:t=fill"
    )
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", filter_expr,
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2.0",
            "-map", "0:v", "-map", "1:a",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-shortest", str(clip),
        ],
        check=True,
        timeout=30,
    )

    # 2. composite regions detect --samples 3 --out regions.json
    detected_out = root / "regions.json"
    detect_res = cli.call(
        "composite", "regions", "detect", clip,
        "--samples", "3",
        "--out", detected_out,
        without_workspace=True,
    )
    assert detected_out.is_file(), detect_res
    assert json.loads(detected_out.read_text()) == detect_res, "detect --out JSON must match stdout result"
    assert detect_res["naturalSize"] == {"width": 320, "height": 180}, detect_res
    assert detect_res["sampleCount"] >= 3 and detect_res["durationSeconds"] > 0, detect_res
    assert len(detect_res["stretches"]) >= 1, detect_res
    for stretch in detect_res["stretches"]:
        assert {"id", "startSeconds", "endSeconds", "regions"} <= set(stretch.keys()), stretch
        for region in stretch["regions"]:
            assert {"id", "role", "rect", "pixelSize", "confidence", "isPresenter"} <= set(region.keys()), region

    # Refuses existing --out without --force; succeeds with --force; validates --samples range
    cli.call("composite", "regions", "detect", clip, "--samples", "2", "--out", detected_out,
             expected=("E_EXISTS", 1), without_workspace=True)
    cli.call("composite", "regions", "detect", clip, "--samples", "2", "--out", detected_out, "--force",
             without_workspace=True)
    cli.call("composite", "regions", "detect", clip, "--samples", "0", expected=("E_USAGE", 2), without_workspace=True)

    # 3. Deterministic explicit 2-region + 1-ignore regions-manual.json + composite new --recording
    manual_regions_path = root / "regions-manual.json"
    manual_regions = {
        "recordingPath": str(clip),
        "frameWidth": 320,
        "frameHeight": 180,
        "durationSeconds": 2.0,
        "sampleCount": 3,
        "checkedRanges": [{"startSeconds": 0.0, "endSeconds": 2.0,
                           "fileRevision": f"{clip.stat().st_size}-{clip.stat().st_mtime_ns}"}],
        "stretches": [
            {
                "id": "stretch-1",
                "startSeconds": 0.0,
                "endSeconds": 2.0,
                "regions": [
                    {
                        "id": "scr-main",
                        "role": "screen",
                        "rect": {"x": 0.05, "y": 0.10, "width": 0.55, "height": 0.80},
                        "pixelSize": {"width": 176, "height": 144},
                        "confidence": 0.95,
                        "label": "Shared Screen",
                    },
                    {
                        "id": "cam-main",
                        "role": "camera",
                        "rect": {"x": 0.68, "y": 0.08, "width": 0.28, "height": 0.38},
                        "pixelSize": {"width": 90, "height": 68},
                        "confidence": 0.92,
                        "label": "Camera · Priya",
                        "isPresenter": True,
                    },
                    {
                        "id": "ign-participant",
                        "role": "ignore",
                        "rect": {"x": 0.68, "y": 0.55, "width": 0.28, "height": 0.38},
                        "pixelSize": {"width": 90, "height": 68},
                        "confidence": 0.90,
                        "label": "Other Participant",
                    },
                ],
            }
        ],
    }
    manual_regions_path.write_text(json.dumps(manual_regions, indent=2))

    # Reject combining --recording with --session
    proj_path = root / "single-rec.composite.json"
    cli.call(
        "composite", "new", proj_path,
        "--recording", clip,
        "--session", root,
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    created = cli.call(
        "composite", "new", proj_path,
        "--recording", clip,
        "--regions-file", manual_regions_path,
        "--preset", "presenter",
        "--hide-others", "cover",
        "--width", "320",
        "--height", "180",
        "--fps", "24",
        "--name", "Single Rec Demo",
        without_workspace=True,
    )
    assert Path(created["path"]).is_file(), created
    assert created["project"]["name"] == "Single Rec Demo", created
    assert created["project"]["hideIgnoredRegions"] is True, created
    assert created["privacySuggestionActive"] is False, created
    assert created["privacyIssues"] == [], created
    assert created.get("privacyReviewNote"), "Even a clear issue list needs a manual review reminder."
    assert isinstance(created["resolutionWarnings"], list), created
    assert len(created["regions"]) == 3, created["regions"]

    # 4. composite regions list
    listed = cli.call("composite", "regions", "list", proj_path, without_workspace=True)
    by_id = {item["id"]: item for item in listed["regions"]}
    assert set(by_id.keys()) == {"screen-1", "camera-1", "ignore-1"}, by_id
    assert by_id["screen-1"]["role"] == "screen" and by_id["screen-1"]["pixelSize"] == {"width": 176, "height": 144}, by_id
    assert by_id["camera-1"]["role"] == "camera" and by_id["camera-1"]["isPresenter"] is True, by_id
    assert by_id["ignore-1"]["role"] == "ignore", by_id
    assert listed["hideIgnoredRegions"] is True and listed["privacySuggestionActive"] is False, listed
    assert isinstance(listed["resolutionWarnings"], list), listed

    # 5. composite plan: single non-duplicate audio voice & resolutionWarnings
    plan_res = cli.call("composite", "plan", proj_path, without_workspace=True)
    assert len(plan_res["audioVoices"]) == 1, plan_res["audioVoices"]
    assert "resolutionWarnings" in plan_res and isinstance(plan_res["resolutionWarnings"], list), plan_res
    assert "privacySuggestionActive" in plan_res and plan_res["privacySuggestionActive"] is False, plan_res
    assert len(plan_res["scenes"]) >= 2 and plan_res["scenes"][0]["layoutID"] == "title-card", plan_res["scenes"]
    presenter_scene = plan_res["scenes"][1]
    assert presenter_scene["layoutID"] == "presenter", presenter_scene

    # 6. composite frame at --time 3.5 (after opening 3s title card): verify green camera & red screen slot centers
    presenter_png = root / "presenter-frame.png"
    cli.call("composite", "frame", presenter_png, proj_path, "--time", "3.5", without_workspace=True)
    pres_img = read_png_pixels(presenter_png)
    slots_by_role = {slot["role"]: slot["frameTopLeft"] for slot in presenter_scene["slots"]}
    cam_rect = slots_by_role["camera"]
    focus_rect = slots_by_role["focus"]
    cam_rgb = sample_rgb(pres_img, cam_rect["x"] + cam_rect["width"] * 0.5, cam_rect["y"] + cam_rect["height"] * 0.5)
    focus_rgb = sample_rgb(pres_img, focus_rect["x"] + focus_rect["width"] * 0.7, focus_rect["y"] + focus_rect["height"] * 0.55)
    assert cam_rgb[1] > cam_rgb[0] + 70 and cam_rgb[1] > cam_rgb[2] + 70, f"expected green camera slot, got {cam_rgb}"
    assert focus_rgb[0] > focus_rgb[1] + 70 and focus_rgb[0] > focus_rgb[2] + 70, f"expected red screen slot, got {focus_rgb}"

    # 7. composite regions set: invalid rect E_USAGE, --hide-others blur rejected, geometry update, role conversion, --emit-workflow
    cli.call(
        "composite", "regions", "set", proj_path, "screen-1",
        "--x", "0.8", "--width", "0.5",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "composite", "regions", "set", proj_path, "screen-1",
        "--presenter", "true",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    cli.call(
        "composite", "regions", "set", proj_path, "camera-1",
        "--hide-others", "blur",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )

    wf_path = root / "regions-workflow.json"
    edited = cli.call(
        "composite", "regions", "set", proj_path, "camera-1",
        "--x", "0.69", "--y", "0.09", "--width", "0.26", "--height", "0.36",
        "--label", "Presenter Cam",
        "--hide-others", "cover",
        "--emit-workflow", wf_path,
        without_workspace=True,
    )
    assert edited["workflowPath"] == str(wf_path) and wf_path.is_file(), edited
    assert edited["hideIgnoredRegions"] is True, edited
    wf_valid = cli.call("automation", "validate", wf_path, without_workspace=True)
    assert wf_valid["version"] == 12 and len(wf_valid["compositeSteps"]) == 1, wf_valid

    # Role conversion: ignore -> camera (with presenter promotion) -> back to ignore
    promoted = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--role", "camera", "--presenter", "true",
        without_workspace=True,
    )
    prom_by_id = {item["id"]: item for item in promoted["regions"]}
    assert prom_by_id["ignore-1"]["role"] == "camera" and prom_by_id["ignore-1"]["isPresenter"] is True, prom_by_id
    assert prom_by_id["camera-1"]["isPresenter"] is False, prom_by_id

    reignored = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--role", "ignore",
        without_workspace=True,
    )
    reig_by_id = {item["id"]: item for item in reignored["regions"]}
    assert reig_by_id["ignore-1"]["role"] == "ignore", reig_by_id
    plan_after_conv = cli.call("composite", "plan", proj_path, without_workspace=True)
    assert len(plan_after_conv["audioVoices"]) == 1, plan_after_conv["audioVoices"]

    # 8. Full-frame screen covering the blue ignored panel: verify --hide-others cover hides blue, while off exposes it
    cli.call(
        "composite", "regions", "set", proj_path, "screen-1",
        "--x", "0", "--y", "0", "--width", "1", "--height", "1",
        "--preset", "screen-only",
        "--hide-others", "cover",
        without_workspace=True,
    )
    covered_png = root / "covered-frame.png"
    cli.call("composite", "frame", covered_png, proj_path, "--time", "3.5", without_workspace=True)
    cov_img = read_png_pixels(covered_png)
    # Center of blue ignored panel (x=212..310 -> 261, y=95..170 -> 132)
    cov_rgb = sample_rgb(cov_img, 261, 132)
    assert cov_rgb[2] < 90, f"expected blue ignored panel to be covered, got {cov_rgb}"

    off_res = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--hide-others", "off",
        without_workspace=True,
    )
    assert off_res["hideIgnoredRegions"] is False and off_res["privacySuggestionActive"] is True, off_res
    assert len(off_res["privacyIssues"]) >= 1, off_res
    assert off_res["privacyReviewNote"] is None
    uncovered_png = root / "uncovered-frame.png"
    cli.call("composite", "frame", uncovered_png, proj_path, "--time", "3.5", without_workspace=True)
    uncov_img = read_png_pixels(uncovered_png)
    uncov_rgb = sample_rgb(uncov_img, 261, 132)
    assert uncov_rgb[2] > uncov_rgb[0] + 70 and uncov_rgb[2] > uncov_rgb[1] + 50, (
        f"expected exposed blue ignored panel when hide-others off, got {uncov_rgb}"
    )

    # 9. R16: Reject combining --regions-file with --samples (E_USAGE) and reject directory target with --force
    cli.call(
        "composite", "new", root / "conflict.composite.json",
        "--recording", clip,
        "--regions-file", manual_regions_path,
        "--samples", "4",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    dir_target = root / "dir-as-project"
    dir_target.mkdir()
    cli.call(
        "composite", "new", dir_target,
        "--recording", clip,
        "--regions-file", manual_regions_path,
        "--force",
        expected=("E_IO", 1),
        without_workspace=True,
    )

    # 10. R12 & R13: --preset tidy --hide-others off --emit-workflow preserves hide-others off, and --remove deletes ignore region
    tidy_wf_path = root / "tidy-off-workflow.json"
    tidy_off = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--preset", "tidy",
        "--hide-others", "off",
        "--emit-workflow", tidy_wf_path,
        without_workspace=True,
    )
    assert tidy_off["hideIgnoredRegions"] is False, tidy_off
    wf_json = json.loads(tidy_wf_path.read_text())
    cleanup_steps = [s for s in wf_json["composite"] if s["change"]["kind"] == "cleanupPreset"]
    assert len(cleanup_steps) == 1 and cleanup_steps[0]["change"].get("hideIgnoredRegionsOverride") is False, cleanup_steps

    # Incompatible --remove + --label returns E_USAGE
    cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--remove", "--label", "Nope",
        expected=("E_USAGE", 2),
        without_workspace=True,
    )
    removed_res = cli.call(
        "composite", "regions", "set", proj_path, "ignore-1",
        "--remove",
        without_workspace=True,
    )
    assert removed_res["removed"] is True, removed_res
    assert all(item["id"] != "ignore-1" for item in removed_res["regions"]), removed_res["regions"]

    # 11. R7: Smoke-test Scripts/probes/composite_regions.py escaping & Pillow right-edge clamp with apostrophe caption
    import importlib.util
    helper_spec = importlib.util.spec_from_file_location(
        "composite_regions_script",
        ROOT / "Scripts" / "probes" / "composite_regions.py",
    )
    assert helper_spec and helper_spec.loader
    helper_mod = importlib.util.module_from_spec(helper_spec)
    helper_spec.loader.exec_module(helper_mod)
    apostrophe_stretch = {
        "id": "stretch-1",
        "startSeconds": 0.0,
        "endSeconds": 2.0,
        "regions": [
            {
                "id": "cam-1",
                "role": "camera",
                "rect": {"x": 0.96, "y": 0.05, "width": 0.04, "height": 0.30},
                "pixelSize": {"width": 13, "height": 54},
                "confidence": 0.92,
                "label": "Camera · O'Brien\nHost",
                "isPresenter": True,
            },
        ],
    }
    smoke_png_dt = root / "regions-drawtext-smoke.png"
    helper_mod.render_annotated_stretch(
        ffmpeg_bin=shutil.which("ffmpeg"),
        recording=clip,
        midpoint_seconds=0.5,
        frame_width=320,
        frame_height=180,
        stretch=apostrophe_stretch,
        out_png=smoke_png_dt,
        use_drawtext=helper_mod.ffmpeg_has_drawtext(shutil.which("ffmpeg")),
    )
    assert smoke_png_dt.is_file() and smoke_png_dt.stat().st_size > 0
    smoke_png_pil = root / "regions-pillow-smoke.png"
    helper_mod.render_annotated_stretch(
        ffmpeg_bin=shutil.which("ffmpeg"),
        recording=clip,
        midpoint_seconds=0.5,
        frame_width=320,
        frame_height=180,
        stretch=apostrophe_stretch,
        out_png=smoke_png_pil,
        use_drawtext=False,
    )
    assert smoke_png_pil.is_file() and smoke_png_pil.stat().st_size > 0
    assert "\n" not in helper_mod.region_caption(apostrophe_stretch["regions"][0])
    assert r"\[" not in helper_mod.escape_drawtext("Camera · O'Brien [Presenter]")

    # 12. Verify Palette destination `.compositeRegions` jumps cleanly to Compose > Composite with inspector open
    pal_hits = cli.call("palette", "search", "composite regions", "--limit", "1", without_workspace=True)
    assert pal_hits and pal_hits[0]["id"] == "control:compositeRegions" and pal_hits[0]["enabled"], pal_hits
    pal_state = cli.call(
        "ui", "action", "palette",
        "--value", '{"query":"composite regions","run":0}',
        without_workspace=True,
    )["state"]
    assert pal_state["page"] == "unify" and pal_state["recordSection"] == "composite", pal_state
    assert pal_state["paletteDestination"] == "control:compositeRegions" and pal_state["inspector"], pal_state

    # 13. Privacy refusal & review gate: a 12s class clip with real slide text and a learner who appears
    #     for 2 seconds only (t = 6..8s) is caught by default 2s scanning, refused while unchecked,
    #     covered in single-frame inspection, cleared in one answer per row, and exports with zero learner pixels.
    slide_png = root / "class-slide.png"
    learner_png = root / "class-learner.png"
    # macOS draws the slide, because ffmpeg here may have no text filter.
    draw_slide = """
        ObjC.import('AppKit');
        function run(a){
         const rep=$.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(null,480,270,8,4,true,false,'NSDeviceRGBColorSpace',0,0);
         $.NSGraphicsContext.setCurrentContext($.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep));
         $.NSColor.blackColor.set; $.NSRectFill($.NSMakeRect(0,0,480,270));
         $.NSColor.colorWithDeviceRedGreenBlueAlpha(25/255,220/255,45/255,1).set; $.NSRectFill($.NSMakeRect(12,12,327,246));
         const at=$.NSDictionary.dictionaryWithObjectForKey($.NSFont.systemFontOfSize(15),'NSFont');
         ["Lesson 4: Optics and Refraction","Snell's Law connects angles of light","Measure the index in glass and water"].forEach((t,i)=>$(t).drawAtPointWithAttributes($.NSMakePoint(26,218-i*44),at));
         rep.representationUsingTypeProperties(4,$({})).writeToFileAtomically(a[0],true);
        }
    """
    subprocess.run(["osascript", "-l", "JavaScript", "-e", draw_slide, str(slide_png)], check=True, timeout=30)
    assert slide_png.is_file(), "The slide was not drawn"
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
            "color=black:s=480x270,format=rgb24,drawbox=24:24:197:127:0xEB1EE1:fill,drawbox=260:24:197:127:0xEB1EE1:fill",
            "-frames:v", "1", str(learner_png),
        ],
        check=True,
        timeout=30,
    )

    class_clip = root / "tiny-class.mp4"
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-loop", "1", "-t", "6.0", "-r", "6", "-i", str(slide_png),
            "-loop", "1", "-t", "2.0", "-r", "6", "-i", str(learner_png),
            "-loop", "1", "-t", "4.0", "-r", "6", "-i", str(slide_png),
            "-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1:a=0[v]",
            "-map", "[v]", "-r", "6",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            str(class_clip),
        ],
        check=True,
        timeout=30,
    )
    class_proj = root / "tiny-class.composite.json"
    class_created = cli.call(
        "composite", "new", class_proj,
        "--recording", class_clip,
        "--preset", "tidy",
        "--hide-others", "cover",
        "--width", "160",
        "--height", "90",
        "--fps", "6",
        without_workspace=True,
    )
    assert class_created["privacySuggestionActive"] is True, class_created
    assert len(class_created["privacyIssues"]) >= 1, class_created

    refused_mp4 = root / "tiny-class-refused.mp4"
    cli.call(
        "composite", "run", refused_mp4, class_proj,
        expected=("E_PRIVACY_CHECK", 1),
        without_workspace=True,
    )
    assert not refused_mp4.exists(), "Refused export must not create an output file"

    # Single-frame rendering remains allowed so the person can inspect any moment, and covers the 2s learner.
    check_png = root / "tiny-class-check.png"
    cli.call("composite", "frame", check_png, class_proj, "--time", "7.0", without_workspace=True)
    assert check_png.is_file(), "Single-frame check must succeed while export is refused"
    chk_w, chk_h, chk_bpp, chk_px = read_png_pixels(check_png)
    chk_magenta = sum(
        1 for off in range(0, chk_w * chk_h * chk_bpp, chk_bpp)
        if chk_px[off] > 150 and chk_px[off + 2] > 140 and chk_px[off + 1] < 110
    )
    assert chk_magenta == 0, f"Single-frame preview during 2s learner leaked {chk_magenta} magenta pixels"

    # The screen is shown one question at a time, never everywhere at once.
    for target in ([], ["all"], ["unchecked"]):
        cli.call("composite", "regions", "set", class_proj, *target, "--review", "show-screen",
                 expected=("E_USAGE", 2), without_workspace=True)

    # Check each listed row using its issue id (one answer covers the whole coalesced row).
    for issue in class_created["privacyIssues"]:
        cli.call(
            "composite", "regions", "set", class_proj, issue["id"],
            "--review", "keep-covered",
            without_workspace=True,
        )

    checked_list = cli.call("composite", "regions", "list", class_proj, without_workspace=True)
    assert checked_list["privacyIssues"] == [] and checked_list["privacySuggestionActive"] is False, checked_list

    # Adding a missed section blocks export again; reviewing it by its section id clears only that section.
    cli.call(
        "composite", "regions", "set", class_proj, "missed-1",
        "--add-section", "--start", "1.0", "--end", "1.5",
        without_workspace=True,
    )
    cli.call(
        "composite", "run", refused_mp4, class_proj,
        expected=("E_PRIVACY_CHECK", 1),
        without_workspace=True,
    )
    cli.call(
        "composite", "regions", "set", class_proj, "missed-1",
        "--review", "keep-covered",
        without_workspace=True,
    )
    # Show screen on any split clean neighbour stretches created by inserting missed-1.
    after_missed = cli.call("composite", "regions", "list", class_proj, without_workspace=True)
    for issue in after_missed["privacyIssues"]:
        action = "show-screen" if issue.get("canShowScreen") else "keep-covered"
        cli.call(
            "composite", "regions", "set", class_proj, issue["id"],
            "--review", action,
            without_workspace=True,
        )
    after_recheck = cli.call("composite", "regions", "list", class_proj, without_workspace=True)
    assert after_recheck["privacyIssues"] == [], after_recheck

    # Using another file for a region takes its cover off the first one, so that is asked about again.
    moved_proj = root / "tiny-class-moved.composite.json"
    shutil.copy(class_proj, moved_proj)
    region = next(item["id"] for item in after_recheck["regions"] if item["role"] != "ignore")
    cli.call("composite", "source", moved_proj, "--action", "update", "--id", region, "--path", clip, without_workspace=True)
    cli.call("composite", "run", refused_mp4, moved_proj, expected=("E_PRIVACY_CHECK", 1), without_workspace=True)

    # In a project, nothing makes a picture straight from the recording, and an uncovered project picture goes.
    package = root / "TinyClass.luttyproj"
    cli.call("project", "import", package, "--composite-json", class_proj, without_workspace=True)
    raw = root / "raw"
    raw.mkdir()
    refused = {
        "media cull develop": [clip, raw / "develop.tiff"],
        "media cull proof": [clip, raw / "proof.png"],
        "export frame": [raw / "a.png"], "export run": [raw], "export split": [raw], "export carousel": [raw],
        "export batch": [raw], "export preview": [raw / "a.mp4"], "export course": [raw, "--id", "a", "--title", "A"],
        "automation run": ["Any", raw], "media poster": [raw / "a.png"], "look preview": ["Any", raw / "a.png"],
        "look compare": ["creative", raw / "a.png"], "look thumbnails": [raw], "view render": [raw / "a.png"],
        "frames extract": [clip, raw, "--at", "1"], "transport scrub": ["1", raw / "a.png"],
        "mask export": ["--layer", "1", raw / "a.png"], "depth export": [raw / "a.png"],
    }
    refused_without_a_file = {"export quick": [], "automation preview": ["Any"]}
    for name, arguments in {**refused, **refused_without_a_file}.items():
        cli.call("--project", package, *name.split(), *arguments, expected=("E_PRIVACY_CHECK", 1), without_workspace=True)
    cli.call("--project", package, "generate", "cleanup", clip, "--target", "clip", "--model", "any",
             expected=("E_PRIVACY_CHECK", 1), without_workspace=True)
    assert not list(raw.iterdir())
    cli.call("--project", package, "transport", "scrub", "1", without_workspace=True)

    # A screenshot of a class is refused too. An ordinary photo is not.
    picture_proj = root / "class-picture.composite.json"
    cli.call("composite", "new", picture_proj, "--recording", learner_png, "--hide-others", "cover", without_workspace=True)
    picture_package = root / "ClassPicture.luttyproj"
    cli.call("project", "import", picture_package, "--composite-json", picture_proj, without_workspace=True)
    cli.call("--project", picture_package, "view", "render", raw / "a.png", expected=("E_PRIVACY_CHECK", 1), without_workspace=True)
    cli.call("--project", picture_package, "generate", "cleanup", learner_png, "--target", "photo", "--model", "any",
             expected=("E_PRIVACY_CHECK", 1), without_workspace=True)
    assert not list(raw.iterdir())
    photo_proj = root / "photo.composite.json"
    cli.call("composite", "new", photo_proj, "--content", slide_png, without_workspace=True)
    saved = json.loads(photo_proj.read_text())
    saved.get("project", saved)["hideIgnoredRegions"] = True
    photo_proj.write_text(json.dumps(saved))
    photo_package = root / "Photo.luttyproj"
    cli.call("project", "import", photo_package, "--composite-json", photo_proj, without_workspace=True)
    cli.call("--project", photo_package, "view", "render", raw / "a.png", without_workspace=True)
    (raw / "a.png").unlink()

    # A new command that writes files has to be put in one of these lists.
    covered = {"composite frame", "composite run", "project export"}
    no_picture = {
        "recipe save", "automation export", "automation graph set", "shortcuts export", "docs generate", "export plan",
        "export preflight", "debug info", "settings export", "composite new", "composite draft", "media open",
        "media missing relink-folder",
    }
    names_its_own_file = {"frames treat", "ui screenshot"}
    copies_the_project = {"project init", "project save-as", "project spawn", "project import"}
    # 3D commands accept Photo & Video projects only, even for a generated room.
    cli.call("--project", package, "spatial", "room", raw / "room", "--preset", "game",
             expected=("E_PROJECT_KIND_MISMATCH", 1), without_workspace=True)
    assert not list(raw.iterdir())
    other_projects_or_sources = ("collection ", "clips ", "unify ", "camera ", "photos ", "draft ", "record ", "spatial ")
    writers = {
        item["id"] for item in cli.call("help", "--all", without_workspace=True)["commands"]
        if re.search(r"\b(OUTPUT|DIRECTORY|DIR|DEST|\w*FOLDER)\b", item["usage"])
        and not item["id"].startswith(other_projects_or_sources)
    }
    listed = set(refused) | covered | no_picture | names_its_own_file | copies_the_project
    assert writers == listed, writers ^ listed

    # Copying the recording into the project keeps its answers. It is the same file.
    cli.call("--project", package, "project", "consolidate", without_workspace=True)
    copied = cli.call("composite", "regions", "list", package / "composite.json", without_workspace=True)
    assert copied["privacyIssues"] == [], copied

    # So does moving, renaming, saving as or duplicating that project, and renaming the recording in it.
    def answered(at):
        # Any change saves where the files are now.
        cli.call("--project", at, "project", "rename", "Class", without_workspace=True)
        saved = json.loads((at / "composite.json").read_text())
        sources = saved.get("project", saved)["sources"]
        assert sources and all(Path(s["path"]).resolve().is_relative_to(at.resolve())
                               and Path(s["path"]).is_file() for s in sources), sources
        listed = cli.call("composite", "regions", "list", at / "composite.json", without_workspace=True)
        assert listed["privacyIssues"] == [], (at, listed)

    for consolidate in ([], ["--consolidate"]):
        saved_as = root / f"SavedAs{len(consolidate)}.luttyproj"
        cli.call("--project", package, "project", "save-as", saved_as, *consolidate, without_workspace=True)
        answered(saved_as)
    elsewhere = root / "elsewhere"
    elsewhere.mkdir()
    saved_as = saved_as.rename(elsewhere / "Moved in Finder.luttyproj")
    answered(saved_as)
    cli.call("--project", saved_as, "project", "rename", "Renamed", "--rename-package", without_workspace=True)
    saved_as = elsewhere / "Renamed.luttyproj"
    answered(saved_as)
    for recording in list((saved_as / "media").iterdir()):
        recording.rename(recording.with_name(f"renamed-{recording.name}"))
    answered(saved_as)
    (package / "thumbnail.jpg").write_bytes(b"uncovered")
    cli.call("composite", "source", package / "composite.json", "--action", "update", "--id", region, "--label", "Class",
             without_workspace=True)
    assert not (package / "thumbnail.jpg").exists()

    clean_mp4 = root / "tiny-class-clean.mp4"
    cli.call("composite", "run", clean_mp4, class_proj, without_workspace=True)
    assert clean_mp4.is_file(), "Export must succeed once every issue is checked"

    # Verify zero magenta (2s learner) pixels reach ANY exported frame, while the green slide still renders.
    frames_dir = root / "tiny-class-frames"
    frames_dir.mkdir()
    subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-y", "-i", str(clean_mp4), str(frames_dir / "f-%03d.png")],
        check=True,
        timeout=30,
    )
    frame_pngs = sorted(frames_dir.glob("f-*.png"))
    assert len(frame_pngs) >= 60, f"Expected exported frames, got {len(frame_pngs)}"
    saw_green = False
    for idx, fpath in enumerate(frame_pngs):
        img = read_png_pixels(fpath)
        w, h, bpp, pixels = img
        magenta = 0
        green = 0
        for off in range(0, w * h * bpp, bpp):
            r, g, b = pixels[off], pixels[off + 1], pixels[off + 2]
            if r > 150 and b > 140 and g < 110:
                magenta += 1
            if g > 150 and r < 90 and b < 90:
                green += 1
        assert magenta == 0, f"Exported frame {idx} leaked {magenta} magenta 2s-learner pixels"
        if idx == 0 and green > 300:
            saw_green = True
    assert saw_green, "Main green slide screen should still render in exported frame 0"


@scenario(name="stream_cli", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("stream",))
def stream_cli(cli, root):
    # 1. stream sizes (works without workspace)
    sizes = cli.call("stream", "sizes", without_workspace=True)
    assert sizes["defaultPreset"] == "full-hd", sizes
    assert sizes["defaultSize"] == "1920×1080", sizes
    preset_ids = [p["id"] for p in sizes["presets"]]
    assert preset_ids == ["full-hd", "hd", "qhd", "4k", "vertical", "square", "custom"], preset_ids
    assert sizes["frameRates"] == [30, 60], sizes
    assert sizes["defaultFrameRate"] == 30, sizes
    assert sizes["customBounds"]["evenOnly"] is True, sizes
    for preset in sizes["presets"]:
        assert {"id", "title", "aspect", "isDefault", "summary"} <= set(preset.keys()), preset
        if preset["id"] == "custom":
            assert "width" not in preset and "height" not in preset, preset
        else:
            assert preset["width"] % 2 == 0 and preset["height"] % 2 == 0, preset

    # 2. stream status (works without workspace and with initialized workspace)
    status = cli.call("stream", "status", without_workspace=True)
    assert isinstance(status["virtualDisplayRuntimeAvailable"], bool), status
    assert isinstance(status["displays"], list), status
    assert isinstance(status["activeVirtualDisplayIDs"], list), status
    assert status["fallbackOrder"] == ["virtual-display", "real-display", "output-window"], status
    assert status["onAir"] is False, status
    assert status["configuration"]["preset"] == "full-hd", status
    assert status["configuration"]["width"] == 1920 and status["configuration"]["height"] == 1080, status
    for disp in status["displays"]:
        assert {
            "displayID", "name", "widthPixels", "heightPixels",
            "pointPixelScale", "refreshRateHz", "isMain", "isVirtual",
        } <= set(disp.keys()), disp

    # 3. stream help for all supported apps + invalid app error
    for app in ("zoom", "teams", "meet", "slack", "other"):
        guide = cli.call("stream", "help", app, without_workspace=True)
        assert guide["app"] == app, guide
        assert guide["shareTargetName"] == "Lutty Stream", guide
        assert isinstance(guide["steps"], list) and len(guide["steps"]) >= 2, guide
        assert any("Lutty Stream" in step for step in guide["steps"]), guide
        assert isinstance(guide["audioNote"], str) and guide["audioNote"].strip(), guide
        assert isinstance(guide["cameraTip"], str) and guide["cameraTip"].strip(), guide
        assert isinstance(guide["notes"], list) and guide["notes"], guide
        if app == "zoom":
            assert any('Leave "Optimize for video clip" off' in step for step in guide["steps"]), guide
        if app == "teams":
            assert any("Include sound" in step for step in guide["steps"]), guide

    cli.call("stream", "help", "bogus", expected=("E_USAGE", 2), without_workspace=True)

    # 4. ui action Stream controls (with initialized workspace)
    cli.call("workspace", "init")
    ws_status = cli.call("stream", "status")
    assert ws_status["onAir"] is False and ws_status["configuration"]["preset"] == "full-hd", ws_status

    size_hd = cli.call("ui", "action", "stream.set-size", "--value", "1280x720")["state"]
    assert size_hd["page"] == "record" and size_hd["recordSection"] == "stream", size_hd
    assert size_hd["stream"]["width"] == 1280 and size_hd["stream"]["height"] == 720, size_hd["stream"]
    assert size_hd["stream"]["preset"] == "hd" and size_hd["stream"]["formatted"] == "1280×720", size_hd["stream"]

    size_4k = cli.call("ui", "action", "stream.set-size", "--value", "4k")["state"]
    assert size_4k["stream"]["width"] == 3840 and size_4k["stream"]["height"] == 2160, size_4k["stream"]
    assert size_4k["stream"]["preset"] == "4k" and size_4k["stream"]["formatted"] == "3840×2160", size_4k["stream"]

    size_obj = cli.call("ui", "action", "stream.set-size", "--value", json.dumps({"width": 1600, "height": 900}))["state"]
    assert size_obj["stream"]["width"] == 1600 and size_obj["stream"]["height"] == 900, size_obj["stream"]
    assert size_obj["stream"]["preset"] == "custom" and size_obj["stream"]["formatted"] == "1600×900", size_obj["stream"]

    # Odd dimension, unsupported fps, invalid output mode, and unknown connect app must fail cleanly with E_USAGE
    cli.call("ui", "action", "stream.set-size", "--value", "1921x1080", expected=("E_USAGE", 2))
    cli.call("ui", "action", "stream.set-fps", "--value", "24", expected=("E_USAGE", 2))
    cli.call("ui", "action", "stream.set-output-mode", "--value", "invalid-mode", expected=("E_USAGE", 2))
    cli.call("ui", "action", "stream.set-connect-app", "--value", "discord", expected=("E_USAGE", 2))

    fps60 = cli.call("ui", "action", "stream.set-fps", "--value", "60")["state"]
    assert fps60["stream"]["fps"] == 60, fps60["stream"]

    for mode in ("automatic", "virtual-display", "real-display", "output-window"):
        mode_state = cli.call("ui", "action", "stream.set-output-mode", "--value", mode)["state"]
        assert mode_state["stream"]["outputMode"] == mode, mode_state["stream"]

    on_air = cli.call("ui", "action", "stream.on-air")["state"]
    assert on_air["stream"]["onAir"] is True, on_air["stream"]
    assert on_air["recordStudio"].get("suspensionReason") is None, on_air["recordStudio"]

    off_air = cli.call("ui", "action", "stream.off-air")["state"]
    assert off_air["stream"]["onAir"] is False, off_air["stream"]

    toggled_on = cli.call("ui", "action", "stream.toggle-on-air")["state"]
    assert toggled_on["stream"]["onAir"] is True, toggled_on["stream"]
    toggled_cycle = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "stream.toggle-on-air", "value": None},
            {"action": "stream.toggle-on-air", "value": None},
        ])
    )["state"]
    assert toggled_cycle["stream"]["onAir"] is False, toggled_cycle["stream"]

    safe_on = cli.call("ui", "action", "stream.toggle-safe-area")["state"]
    assert safe_on["stream"]["showSafeArea"] is True, safe_on["stream"]
    safe_off = cli.call("ui", "action", "stream.toggle-safe-area", "--value", "off")["state"]
    assert safe_off["stream"]["showSafeArea"] is False, safe_off["stream"]

    guard_off = cli.call("ui", "action", "stream.toggle-pointer-guard")["state"]
    assert guard_off["stream"]["pointerGuard"] is False, guard_off["stream"]
    guard_on = cli.call("ui", "action", "stream.toggle-pointer-guard", "--value", "on")["state"]
    assert guard_on["stream"]["pointerGuard"] is True, guard_on["stream"]

    rec_on = cli.call("ui", "action", "stream.toggle-record-too")["state"]
    assert rec_on["stream"]["recordToo"] is True, rec_on["stream"]
    rec_off = cli.call("ui", "action", "stream.toggle-record-too", "--value", "off")["state"]
    assert rec_off["stream"]["recordToo"] is False, rec_off["stream"]

    teams_app = cli.call("ui", "action", "stream.set-connect-app", "--value", "teams")["state"]
    assert teams_app["stream"]["connectApp"] == "teams", teams_app["stream"]

    seq_stream = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "record.pause-preview", "value": "on"},
            {"action": "stream.set-size", "value": "1280x720"},
            {"action": "stream.set-fps", "value": 60},
            {"action": "stream.set-output-mode", "value": "output-window"},
            {"action": "stream.on-air", "value": None},
            {"action": "stream.toggle-safe-area", "value": "on"},
            {"action": "stream.toggle-pointer-guard", "value": "off"},
            {"action": "stream.toggle-record-too", "value": "on"},
            {"action": "stream.set-connect-app", "value": "teams"},
        ])
    )["state"]
    assert seq_stream["stream"]["onAir"] is True, seq_stream["stream"]
    assert seq_stream["stream"]["preset"] == "hd" and seq_stream["stream"]["fps"] == 60, seq_stream["stream"]
    assert seq_stream["stream"]["outputMode"] == "output-window", seq_stream["stream"]
    assert seq_stream["stream"]["showSafeArea"] is True, seq_stream["stream"]
    assert seq_stream["stream"]["pointerGuard"] is False, seq_stream["stream"]
    assert seq_stream["stream"]["recordToo"] is True, seq_stream["stream"]
    assert seq_stream["stream"]["connectApp"] == "teams", seq_stream["stream"]
    # Going On Air overrides preview pause in RecordMonitorPolicy
    assert seq_stream["recordStudio"].get("suspensionReason") is None, seq_stream["recordStudio"]

    paused_off_air = cli.call(
        "ui", "action", "sequence", "--value", json.dumps([
            {"action": "record.pause-preview", "value": "on"},
            {"action": "stream.off-air", "value": None},
        ])
    )["state"]
    assert paused_off_air["stream"]["onAir"] is False, paused_off_air["stream"]
    assert paused_off_air["recordStudio"].get("suspensionReason") == "pausedByUser", paused_off_air["recordStudio"]

    # Verify `stream status --workspace FILE` reflects persisted workspace StreamState cleanly
    ws_data = json.loads(cli.workspace.read_text(encoding="utf-8"))
    ws_data["state"]["stream"] = {
        "onAir": True,
        "width": 2560,
        "height": 1440,
        "preset": "qhd",
        "fps": 60,
        "showSafeArea": True,
        "pointerGuard": False,
        "recordToo": True,
        "connectApp": "meet",
        "outputMode": "real-display",
    }
    cli.workspace.write_text(json.dumps(ws_data), encoding="utf-8")
    roundtrip_status = cli.call("stream", "status")
    assert roundtrip_status["onAir"] is True, roundtrip_status
    cfg = roundtrip_status["configuration"]
    assert cfg["width"] == 2560 and cfg["height"] == 1440 and cfg["preset"] == "qhd", cfg
    assert cfg["fps"] == 60 and cfg["outputMode"] == "real-display" and cfg["connectApp"] == "meet", cfg
    assert cfg["showSafeArea"] is True and cfg["pointerGuard"] is False and cfg["recordToo"] is True, cfg

    # 5. Command Palette integration for Stream
    palette_hits = cli.call("palette", "search", "virtual display", without_workspace=True)
    hit_ids = [hit["id"] for hit in palette_hits]
    assert "control:recordStream" in hit_ids, palette_hits
    stream_idx = hit_ids.index("control:recordStream")
    jumped = cli.call(
        "ui", "action", "palette",
        "--value", json.dumps({"query": "virtual display", "run": stream_idx}),
    )["state"]
    assert jumped["page"] == "record" and jumped["recordSection"] == "stream", jumped
    assert jumped["paletteDestination"] == "control:recordStream", jumped
    assert jumped["stream"] is not None, jumped
