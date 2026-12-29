"""Export pipeline, quick export, export sets, photo presets, Instagram workflows, and bundled examples scenarios."""

from __future__ import annotations

import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
from urllib.parse import unquote, urlparse
from uuid import uuid4

from .fixtures import (
    decode_rgba_pixels,
    image_size,
    inspect_still_metadata,
    make_noisy_jpeg,
    write_jpeg_with_exif,
    write_png,
    write_solid_png,
)
from .harness import CHART, PHOTO, SAMPLES, WARM, cli_path, digest, ffprobe_movie, probe, scenario, setup


@scenario(name="exports", tier="full", needs_samples=True, needs_ffprobe=True, tags=("export",))
def exports(cli, root):
    setup(cli)
    cli.call("look", "select", "Cool")
    cli.call("media", "select", PHOTO, CHART)
    cli.call("look", "apply", "--scope", "selection")
    directory = root / "exports"
    preset_ids = {p["id"] for p in cli.call("export", "presets", without_workspace=True)}
    assert {"instagram-feed", "instagram-portrait", "instagram-reel", "instagram-story", "youtube-1080p", "youtube-4k",
            "whatsapp", "high-def-image", "high-def-video", "custom"} <= preset_ids
    assert cli.call("export", "preset", "instagram-reel", without_workspace=True)["height"] == 1920
    assert cli.call("export", "preset", "instagram-portrait", without_workspace=True)["height"] == 1440
    dry = cli.call("export", "plan", directory, "--preset", "high-def-image", "--scope", "selection")
    assert {Path(job["output"]).suffix for job in dry["jobs"]} == {".tiff", ".jpg"}
    assert dry["skipped"] == [str(CHART)] and not directory.exists()
    result = cli.call("export", "run", directory, "--scope", "selection")
    assert not result["failures"] and len(result["jobs"]) == 2
    outputs = {Path(job["output"]).suffix: Path(job["output"]) for job in result["jobs"]}
    assert probe(outputs[".jpg"])["width"] == 7008
    video = probe(outputs[".mp4"])
    assert video["codec_name"] == "h264" and video["color_space"] == "bt709"
    assert abs(float(video["duration"]) - 3) < 0.1
    before = digest(outputs[".mp4"])
    again = cli.call("export", "run", directory)["jobs"][0]
    assert Path(again["output"]).stem.endswith("-1") and digest(outputs[".mp4"]) == before
    assert len(cli.call("export", "queue")) == 3
    corrupted = root / "broken.mp4"
    corrupted.write_bytes(b"broken")
    cli.call("media", "add", corrupted)
    cli.call("media", "select", corrupted, PHOTO)
    partial_env = cli.call(
        "export", "run", directory, "--scope", "selection",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    partial = partial_env["result"]
    assert "1 of 2 exports failed" in partial_env["error"]["message"], partial_env
    assert partial["failures"] == 1, partial
    assert [job["status"] for job in partial["jobs"]] == ["failed", "done"]
    assert not Path(partial["jobs"][0]["output"]).exists()
    assert partial["outputs"] == [partial["jobs"][1]["output"]], partial
    assert Path(partial["outputs"][0]).is_file()
    direct = root / "direct.jpg"
    cli.call("frame", PHOTO, direct, "--lut", WARM, without_workspace=True)
    assert probe(direct)["width"] == 7008


@scenario(name="export_quick", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("export",))
def export_quick(cli, root):
    import fcntl
    import time
    def wait_for_export_worker(timeout=5.0):
        worker_lock = Path(str(cli.workspace) + ".export-worker.lock")
        if not worker_lock.exists():
            return
        deadline = time.monotonic() + timeout
        while True:
            with worker_lock.open("r+b") as handle:
                try:
                    fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise AssertionError("export worker did not release its lock in time")
                    time.sleep(0.02)
                else:
                    fcntl.flock(handle, fcntl.LOCK_UN)
                    return

    first = root / "first.png"
    second_src = root / "second-src"
    second_src.mkdir()
    second = second_src / "second.png"
    write_solid_png(first, 120, 80, (40, 120, 200))
    write_solid_png(second, 160, 80, (200, 110, 40))

    cli.call("workspace", "init")
    cli.call("media", "add", first, second)
    cli.call("media", "select", first)

    # Fresh workspace JSON has no lastExport and fails cleanly with E_EXPORT.
    initial_payload = json.loads(cli.workspace.read_text())
    assert "lastExport" not in initial_payload["state"], initial_payload["state"]
    cli.call("export", "quick", expected=("E_EXPORT", 1))

    lock_file = Path(str(cli.workspace) + ".lock")
    lock_file.unlink(missing_ok=True)
    cli.call("export", "quick", "--dry-run", expected=("E_EXPORT", 1))
    assert not lock_file.exists(), "dry-run should not acquire the workspace lock"

    # Run a custom preset export with explicit dimensions/format and destination.
    custom_dir = root / "quick-custom"
    run_result = cli.call(
        "export", "run", custom_dir,
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":64}',
    )
    assert run_result["failures"] == 0 and len(run_result["jobs"]) == 1, run_result
    first_out = Path(run_result["jobs"][0]["output"])
    assert first_out.resolve().parent == custom_dir.resolve() and first_out.suffix == ".png", first_out
    first_info = image_size(first_out)
    assert first_info["width"] == 64 and first_info["height"] == 43, first_info

    saved_before_quick = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_before_quick["preset"] == "custom", saved_before_quick
    assert saved_before_quick["settings"]["format"] == "png", saved_before_quick
    assert saved_before_quick["settings"]["longEdge"] == "64", saved_before_quick

    # export plan and export batch must leave lastExport unchanged.
    cli.call("export", "plan", root / "plan-out", "--preset", "instagram-feed")
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"] == saved_before_quick
    batch_dir = root / "batch-out"
    batch_result = cli.call(
        "export", "batch", batch_dir,
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":32}',
        "--scope", "current",
    )
    assert batch_result["failures"] == 0 and len(batch_result["jobs"]) == 1, batch_result
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"] == saved_before_quick

    # --dry-run and --enqueue together fail with E_USAGE.
    cli.call("export", "quick", "--dry-run", "--enqueue", expected=("E_USAGE", 2))

    # Switch to the second item, wait for the export worker to exit, and verify --dry-run is lock-free.
    cli.call("media", "select", second)
    wait_for_export_worker()
    lock_file.unlink(missing_ok=True)
    before_dry = digest(cli.workspace)
    dry = cli.call("export", "quick", "--dry-run")
    assert not lock_file.exists(), "export quick --dry-run must be lock-free"
    assert digest(cli.workspace) == before_dry, "export quick --dry-run must not modify workspace"
    assert dry["preset"]["id"] == "custom", dry
    assert len(dry["jobs"]) == 1 and Path(dry["jobs"][0]["file"]).resolve() == second.resolve(), dry
    planned_out = Path(dry["jobs"][0]["output"])
    assert planned_out.resolve().parent == custom_dir.resolve() and planned_out.suffix == ".png", planned_out
    assert not planned_out.exists(), "export quick --dry-run must not write outputs"

    # Run export quick on second.png and verify same preset/dimensions rule without overwriting lastExport.
    quick_result = cli.call("export", "quick")
    assert quick_result["failures"] == 0 and len(quick_result["jobs"]) == 1, quick_result
    second_out = Path(quick_result["jobs"][0]["output"])
    assert second_out.resolve().parent == custom_dir.resolve() and second_out.suffix == ".png", second_out
    second_info = image_size(second_out)
    assert second_info["width"] == 64 and second_info["height"] == 32, second_info
    saved_after_quick = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_after_quick == saved_before_quick, (saved_after_quick, saved_before_quick)

    # export quick --scope selection with two items produces two jobs.
    cli.call("media", "select", first, second)
    multi_quick = cli.call("export", "quick", "--scope", "selection")
    assert multi_quick["failures"] == 0 and len(multi_quick["jobs"]) == 2, multi_quick
    assert {Path(job["file"]).resolve() for job in multi_quick["jobs"]} == {first.resolve(), second.resolve()}, multi_quick
    assert all(Path(job["output"]).is_file() for job in multi_quick["jobs"]), multi_quick

    # export run without a directory argument records no destination and replays --location include beside each source.
    cli.call("media", "select", first)
    default_run = cli.call(
        "export", "run",
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":48}',
        "--location", "include",
    )
    assert default_run["failures"] == 0 and len(default_run["jobs"]) == 1, default_run
    assert Path(default_run["jobs"][0]["output"]).resolve().parent == (first.parent / "export").resolve(), default_run
    saved_default = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_default.get("destination") is None, saved_default
    assert saved_default["location"] is True, saved_default

    cli.call("media", "select", second)
    wait_for_export_worker()
    dry_default = cli.call("export", "quick", "--dry-run")
    assert dry_default["location"] == "include", dry_default
    assert len(dry_default["jobs"]) == 1 and dry_default["jobs"][0]["recipe"]["location"] == "include", dry_default
    assert Path(dry_default["jobs"][0]["output"]).resolve().parent == (second.parent / "export").resolve(), dry_default

    quick_default = cli.call("export", "quick")
    assert quick_default["failures"] == 0 and len(quick_default["jobs"]) == 1, quick_default
    quick_default_job = quick_default["jobs"][0]
    assert Path(quick_default_job["output"]).resolve().parent == (second.parent / "export").resolve(), quick_default_job
    assert quick_default_job["recipe"]["location"] == "include", quick_default_job
    assert quick_default_job["metadata"]["locationPolicy"] == "include", quick_default_job

    # Verify a named social preset (instagram-feed) with --aspect set carries across items.
    social_dir = root / "quick-social"
    cli.call("media", "select", first)
    social_run = cli.call("export", "run", social_dir, "--preset", "instagram-feed", "--aspect", "set")
    assert social_run["failures"] == 0 and len(social_run["jobs"]) == 1, social_run
    social_first = image_size(Path(social_run["jobs"][0]["output"]))
    assert social_first["width"] == 1080 and social_first["height"] == 1350, social_first

    cli.call("media", "select", second)
    social_quick = cli.call("export", "quick")
    assert social_quick["failures"] == 0 and len(social_quick["jobs"]) == 1, social_quick
    social_second_path = Path(social_quick["jobs"][0]["output"])
    assert social_second_path.resolve().parent == social_dir.resolve() and "__instagram-feed" in social_second_path.stem
    social_second = image_size(social_second_path)
    assert social_second["width"] == 1080 and social_second["height"] == 1350, social_second

    # Unwritable explicit destination must fail with E_EXPORT on both normal and --dry-run calls.
    os.chmod(social_dir, 0o555)
    try:
        cli.call("export", "quick", expected=("E_EXPORT", 1))
        cli.call("export", "quick", "--dry-run", expected=("E_EXPORT", 1))
    finally:
        os.chmod(social_dir, 0o755)

    # Wait for any worker before editing workspace.json directly.
    wait_for_export_worker()

    # Old-shape workspace JSON without lastExport loads cleanly and reports no previous export.
    stripped = json.loads(cli.workspace.read_text())
    del stripped["state"]["lastExport"]
    cli.workspace.write_text(json.dumps(stripped))
    old_status = cli.call("workspace", "status")
    assert len(old_status["files"]) == 2 and "lastExport" not in old_status, old_status
    old_error = cli.call("export", "quick", expected=("E_EXPORT", 1))
    assert "No previous export" in old_error, old_error

    # Malformed lastExport still loads cleanly and export quick reports E_EXPORT rather than a decode error.
    malformed = json.loads(cli.workspace.read_text())
    malformed["state"]["lastExport"] = {"preset": "custom", "aspect": "keep", "location": "yes", "settings": {}}
    cli.workspace.write_text(json.dumps(malformed))
    malformed_status = cli.call("workspace", "status")
    assert len(malformed_status["files"]) == 2 and "lastExport" not in malformed_status, malformed_status
    malformed_error = cli.call("export", "quick", expected=("E_EXPORT", 1))
    assert "No previous export" in malformed_error, malformed_error
    cli.call("media", "select", first)
    resaved_state = json.loads(cli.workspace.read_text())["state"]
    assert "lastExport" not in resaved_state, resaved_state

    # Exporting into a folder without write permission exits 1, reports no written outputs,
    # writes no caption sidecar, and leaves lastExport unset.
    cli.call("notes", "set", "--file", first, "--caption", "Good photo caption")
    locked_dir = root / "no-write-dir"
    locked_dir.mkdir()
    os.chmod(locked_dir, 0o500)
    try:
        locked_env = cli.call(
            "export", "run", locked_dir, "--preset", "whatsapp", "--write-caption",
            expected=("E_EXPORT", 1), return_envelope=True,
        )
    finally:
        os.chmod(locked_dir, 0o755)
    locked_res = locked_env["result"]
    assert "1 export failed" in locked_env["error"]["message"], locked_env
    assert locked_res["failures"] == 1 and locked_res["outputs"] == [], locked_res
    assert locked_res["jobs"][0]["status"] == "failed", locked_res
    assert not Path(locked_res["jobs"][0]["output"]).exists()
    assert "captionSidecar" not in locked_res and "captionSidecars" not in locked_res, locked_res
    assert not list(locked_dir.iterdir()), list(locked_dir.iterdir())
    assert "lastExport" not in json.loads(cli.workspace.read_text())["state"]

    # A broken clip beside a good photo exits 1, lists only the good photo in outputs,
    # writes a caption sidecar only for the good photo, and records lastExport for the written file.
    broken = root / "broken.mp4"
    broken.write_bytes(b"broken")
    cli.call("media", "add", broken)
    cli.call("notes", "set", "--file", broken, "--caption", "Broken clip caption")
    cli.call("media", "select", broken, first)
    mixed_dir = root / "mixed-partial"
    mixed_env = cli.call(
        "export", "run", mixed_dir, "--scope", "selection", "--preset", "whatsapp", "--write-caption",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    mixed_res = mixed_env["result"]
    assert "1 of 2 exports failed" in mixed_env["error"]["message"], mixed_env
    assert mixed_res["failures"] == 1, mixed_res
    jobs_by_name = {Path(job["file"]).name: job for job in mixed_res["jobs"]}
    assert jobs_by_name["broken.mp4"]["status"] == "failed", mixed_res
    assert jobs_by_name["first.png"]["status"] == "done", mixed_res
    good_out = jobs_by_name["first.png"]["output"]
    broken_out = jobs_by_name["broken.mp4"]["output"]
    assert mixed_res["outputs"] == [good_out], mixed_res
    assert broken_out not in mixed_res["outputs"] and not Path(broken_out).exists()
    assert Path(good_out).is_file()
    assert mixed_res.get("captionSidecars") == [mixed_res.get("captionSidecar")], mixed_res
    good_sidecar = Path(mixed_res["captionSidecar"])
    assert good_sidecar.is_file() and good_sidecar.stem == Path(good_out).stem, mixed_res
    assert len(list(mixed_dir.glob("*.txt"))) == 1, list(mixed_dir.glob("*.txt"))
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"]["preset"] == "whatsapp"

    # --enqueue stays a success with empty outputs; once waited, export quick uses the new preset.
    cli.call("media", "select", first)
    enqueued_dir = root / "enqueued-out"
    enqueued = cli.call("export", "run", enqueued_dir, "--preset", "instagram-feed", "--enqueue")
    assert enqueued["outputs"] == [] and len(enqueued["jobs"]) == 1, enqueued
    assert cli.call("export", "wait", enqueued["jobs"][0]["id"], "--seconds", 20)["status"] == "done"
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"]["preset"] == "instagram-feed"
    cli.call("media", "select", second)
    quick_after_enq = cli.call("export", "quick")
    assert quick_after_enq["failures"] == 0 and len(quick_after_enq["outputs"]) == 1, quick_after_enq
    assert quick_after_enq["jobs"][0]["recipe"]["preset"] == "instagram-feed", quick_after_enq
    assert Path(quick_after_enq["outputs"][0]).is_file()

    # A carousel with --write-caption where one slide fails exits 1, lists only the written slides,
    # and writes caption.txt for the written slides only.
    cli.call("notes", "set", "--file", first, "--caption", "Good photo caption", "--alt-text", "First slide alt")
    cli.call("notes", "set", "--file", broken, "--caption", "Broken clip caption", "--alt-text", "Broken clip alt")
    cli.call("notes", "set", "--file", second, "--alt-text", "Second slide alt")
    cli.call("media", "select", first, broken, second)
    partial_carousel_dir = root / "partial-carousel"
    carousel_env = cli.call(
        "export", "carousel", partial_carousel_dir, "--scope", "selection", "--write-caption",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    carousel_res = carousel_env["result"]
    assert "1 of 3 exports failed" in carousel_env["error"]["message"], carousel_env
    assert carousel_res["failures"] == 1, carousel_res
    assert [job["status"] for job in carousel_res["jobs"]] == ["done", "failed", "done"], carousel_res
    expected_slides = [carousel_res["jobs"][0]["output"], carousel_res["jobs"][2]["output"]]
    assert carousel_res["outputs"] == expected_slides, carousel_res
    assert not Path(carousel_res["jobs"][1]["output"]).exists()
    assert all(Path(path).is_file() for path in expected_slides)
    carousel_caption = Path(carousel_res["captionSidecar"])
    assert carousel_caption.is_file() and carousel_caption.name == "caption.txt", carousel_res
    carousel_text = carousel_caption.read_text(encoding="utf-8")
    assert "Good photo caption" in carousel_text, carousel_text
    assert "Slide 1: First slide alt" in carousel_text and "Slide 3: Second slide alt" in carousel_text, carousel_text
    assert "Broken clip alt" not in carousel_text and "Broken clip caption" not in carousel_text, carousel_text

    # A synchronous export to a paused volume fails with exit 1 instead of reporting success.
    cli.call("media", "select", first)
    wait_for_export_worker()
    mount = root.resolve()
    while not mount.is_mount() and mount.parent != mount:
        mount = mount.parent
    paused_state = json.loads(cli.workspace.read_text())
    paused_state["state"]["pausedExportVolumes"] = [str(mount)]
    cli.workspace.write_text(json.dumps(paused_state))
    paused_env = cli.call(
        "export", "run", root / "paused-out", "--preset", "whatsapp",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    paused_res = paused_env["result"]
    assert "paused" in paused_env["error"]["message"].lower() and "full" in paused_env["error"]["message"].lower(), paused_env
    assert paused_res["outputs"] == [] and paused_res["jobs"][0]["status"] == "waiting", paused_res
    assert json.loads(cli.workspace.read_text())["state"]["lastExport"]["preset"] == "instagram-feed"
    wait_for_export_worker()

    # The disk has space again. The older export finishes after a newer one, and export quick still repeats the newer.
    cli.call("export", "run", root / "paused-newer", "--preset", "web-2048", expected=("E_EXPORT", 1))
    wait_for_export_worker()
    resumed_state = json.loads(cli.workspace.read_text())
    del resumed_state["state"]["pausedExportVolumes"]
    jobs = resumed_state["state"]["jobs"]
    waiting = [job for job in jobs if job["status"] == "waiting"]
    assert [job["recipe"]["preset"] for job in waiting] == ["whatsapp", "web-2048"], waiting
    resumed_state["state"]["jobs"] = [job for job in jobs if job["status"] != "waiting"] + waiting[::-1]
    cli.workspace.write_text(json.dumps(resumed_state))
    cli.call("export", "quick")
    resumed_jobs = json.loads(cli.workspace.read_text())["state"]
    assert all(job["status"] == "done" for job in resumed_jobs["jobs"][-3:]), resumed_jobs["jobs"][-3:]
    assert resumed_jobs["lastExport"]["preset"] == "web-2048", resumed_jobs["lastExport"]
    wait_for_export_worker()
    cli.call("media", "select", first)

    # Instagram photo presets default to Fill Frame (`set`) without mutating edits; explicit `--aspect keep` keeps bars.
    ig_plan = cli.call("export", "plan", root / "ig-default-plan", "--preset", "instagram-feed")
    assert ig_plan["aspect"] == "set", ig_plan
    assert ig_plan["details"][0]["plan"]["crop"][1] == [64, 80], ig_plan["details"][0]["plan"]
    ig_preview = cli.call("export", "preview", root / "ig-default-preview.png", "--preset", "instagram-feed")
    assert ig_preview["padding"] is False, ig_preview
    ig_run = cli.call("export", "run", root / "ig-default-run", "--preset", "instagram-feed")
    assert ig_run["failures"] == 0 and ig_run["jobs"][0]["recipe"]["aspect"] == "set", ig_run
    assert cli.call("grade", "show")["crop"] == "original"

    ig_keep_plan = cli.call("export", "plan", root / "ig-keep-plan", "--preset", "instagram-feed", "--aspect", "keep")
    assert ig_keep_plan["aspect"] == "keep", ig_keep_plan
    assert ig_keep_plan["details"][0]["plan"]["crop"][1] == [120, 80], ig_keep_plan["details"][0]["plan"]
    ig_keep_preview = cli.call("export", "preview", root / "ig-keep-preview.png", "--preset", "instagram-feed", "--aspect", "keep")
    assert ig_keep_preview["padding"] is True, ig_keep_preview

    ig_fill_color_plan = cli.call(
        "export", "plan", root / "ig-fillcolor-plan",
        "--preset", "instagram-feed",
        "--settings", '{"fillColor":"112233"}',
    )
    assert ig_fill_color_plan["aspect"] == "keep", ig_fill_color_plan
    ig_fill_color_preview = cli.call(
        "export", "preview", root / "ig-fillcolor-preview.png",
        "--preset", "instagram-feed",
        "--settings", '{"fillColor":"112233"}',
    )
    assert ig_fill_color_preview["padding"] is True, ig_fill_color_preview

    # `export run --copy` rejects `--enqueue`, and copies finished outputs in order onto a named pasteboard.
    cli.call("export", "run", root / "copy-enqueue", "--copy", "--enqueue", expected=("E_USAGE", 2))
    from urllib.parse import unquote, urlparse

    pb_name = f"lutty-cli-export-copy-{uuid4().hex}"
    read_pb_js = (
        "ObjC.import('AppKit');"
        f"const pb = $.NSPasteboard.pasteboardWithName($({json.dumps(pb_name)}));"
        "const items = pb.pasteboardItems;"
        "const out = [];"
        "if (items && !items.isNil()) {"
        "  for (let i = 0; i < items.count; i++) {"
        "    const item = items.objectAtIndex(i);"
        "    const url = item.stringForType($.NSPasteboardTypeFileURL);"
        "    const jpg = item.dataForType($('public.jpeg'));"
        "    out.push({url: (url && !url.isNil()) ? ObjC.unwrap(url) : null, hasJpeg: Boolean(jpg && !jpg.isNil() && jpg.length > 0)});"
        "  }"
        "}"
        "JSON.stringify(out);"
    )
    clear_pb_js = (
        "ObjC.import('AppKit');"
        f"const pb = $.NSPasteboard.pasteboardWithName($({json.dumps(pb_name)}));"
        "pb.clearContents;"
        "pb.releaseGlobally;"
    )
    try:
        copy_jpg = cli.call(
            "export", "run", root / "copy-jpg",
            "--preset", "instagram-feed",
            "--copy",
            env_overrides={"LUTTY_PASTEBOARD": pb_name},
        )
        assert copy_jpg["failures"] == 0 and copy_jpg["copied"] is True, copy_jpg
        jpg_out = copy_jpg["jobs"][0]["output"]
        assert copy_jpg["copiedFiles"] == [jpg_out], copy_jpg
        pb_items = json.loads(subprocess.check_output(["osascript", "-l", "JavaScript", "-e", read_pb_js], text=True))
        assert len(pb_items) == 1 and pb_items[0]["hasJpeg"] is True, pb_items
        assert Path(unquote(urlparse(pb_items[0]["url"]).path)).resolve() == Path(jpg_out).resolve(), pb_items
        assert Path(unquote(urlparse(pb_items[0]["url"]).path)).resolve() != first.resolve(), pb_items

        cli.call("media", "select", first, second)
        copy_png = cli.call(
            "export", "run", root / "copy-png",
            "--scope", "selection",
            "--preset", "custom",
            "--settings", '{"format":"png","longEdge":48}',
            "--copy",
            env_overrides={"LUTTY_PASTEBOARD": pb_name},
        )
        assert copy_png["failures"] == 0 and copy_png["copied"] is True, copy_png
        png_outs = [job["output"] for job in copy_png["jobs"]]
        assert len(png_outs) == 2 and copy_png["copiedFiles"] == png_outs, copy_png
        pb_png_items = json.loads(subprocess.check_output(["osascript", "-l", "JavaScript", "-e", read_pb_js], text=True))
        assert [Path(unquote(urlparse(item["url"]).path)).resolve() for item in pb_png_items] == [
            Path(p).resolve() for p in png_outs
        ], pb_png_items
        assert all(item["hasJpeg"] is False for item in pb_png_items), pb_png_items

        # A `--copy` run that exports nothing reports `copied: false` and leaves the named pasteboard intact.
        cli.call("media", "select", first)
        copy_none = cli.call(
            "export", "run", root / "copy-none",
            "--preset", "instagram-reel",
            "--copy",
            env_overrides={"LUTTY_PASTEBOARD": pb_name},
        )
        assert copy_none["jobs"] == [] and copy_none["copied"] is False, copy_none
        pb_after_none = json.loads(subprocess.check_output(["osascript", "-l", "JavaScript", "-e", read_pb_js], text=True))
        assert [Path(unquote(urlparse(item["url"]).path)).resolve() for item in pb_after_none] == [
            Path(p).resolve() for p in png_outs
        ], pb_after_none
    finally:
        subprocess.run(["osascript", "-l", "JavaScript", "-e", clear_pb_js], capture_output=True)

    # Clear the simulated full-volume pause before testing --file exports.
    wait_for_export_worker()
    unpaused_state = json.loads(cli.workspace.read_text())
    unpaused_state["state"].pop("pausedExportVolumes", None)
    unpaused_state["state"]["jobs"] = [
        job for job in unpaused_state["state"]["jobs"] if job["status"] != "waiting"
    ]
    cli.workspace.write_text(json.dumps(unpaused_state))

    # --file exports the named item on export run and export quick without changing which file is current,
    # and still saves lastExport when the job finishes.
    cli.call("media", "select", first)
    file_run_dir = root / "file-flag-run"
    file_run = cli.call(
        "export", "run", file_run_dir,
        "--file", second,
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":40}',
    )
    assert file_run["failures"] == 0 and len(file_run["jobs"]) == 1, file_run
    assert Path(file_run["jobs"][0]["file"]).resolve() == second.resolve(), file_run
    file_run_out = Path(file_run["jobs"][0]["output"])
    file_run_size = image_size(file_run_out)
    assert file_run_size["width"] == 40 and file_run_size["height"] == 20, file_run_size
    assert Path(cli.call("workspace", "status")["current"]).resolve() == first.resolve()
    saved_after_file_run = json.loads(cli.workspace.read_text())["state"]["lastExport"]
    assert saved_after_file_run["preset"] == "custom", saved_after_file_run
    saved_folder = unquote(urlparse(saved_after_file_run["destination"]).path)
    assert Path(saved_folder).resolve() == file_run_dir.resolve(), saved_after_file_run

    # export quick --file reuses lastExport for the named file while still leaving current unchanged.
    file_quick = cli.call("export", "quick", "--file", second)
    assert file_quick["failures"] == 0 and len(file_quick["jobs"]) == 1, file_quick
    assert Path(file_quick["jobs"][0]["file"]).resolve() == second.resolve(), file_quick
    file_quick_size = image_size(Path(file_quick["jobs"][0]["output"]))
    assert file_quick_size["width"] == 40 and file_quick_size["height"] == 20, file_quick_size
    assert Path(cli.call("workspace", "status")["current"]).resolve() == first.resolve()

    # Without --file, export quick exports the current item (first) and names its source file in the job.
    current_quick = cli.call("export", "quick")
    assert current_quick["failures"] == 0 and len(current_quick["jobs"]) == 1, current_quick
    assert Path(current_quick["jobs"][0]["file"]).resolve() == first.resolve(), current_quick
    current_quick_size = image_size(Path(current_quick["jobs"][0]["output"]))
    assert current_quick_size["width"] == 40 and current_quick_size["height"] == 27, current_quick_size

    # A path not in the workspace, or combining --file with --scope, is a usage error that writes nothing.
    outside = root / "outside.png"
    write_solid_png(outside, 32, 32, (20, 20, 20))
    outside_dir = root / "outside-out"
    cli.call("export", "run", outside_dir, "--file", outside, "--preset", "custom", expected=("E_USAGE", 2))
    assert not outside_dir.exists()
    before_quick_files = sorted(file_run_dir.iterdir())
    cli.call("export", "quick", "--file", outside, expected=("E_USAGE", 2))
    assert sorted(file_run_dir.iterdir()) == before_quick_files
    cli.call("export", "run", outside_dir, "--file", second, "--scope", "current", expected=("E_USAGE", 2))
    cli.call("export", "quick", "--file", second, "--scope", "current", expected=("E_USAGE", 2))
    assert not outside_dir.exists()
    assert Path(cli.call("workspace", "status")["current"]).resolve() == first.resolve()

    # Under --project, --file accepts a virtual copy path, rejects outside paths, and preserves current.
    vc_project = root / "vc-export.luttyproj"
    cli.call("project", "init", vc_project, "--kind", "edit", without_workspace=True)
    cli.call("--project", vc_project, "media", "add", first, second, without_workspace=True)
    cli.call("--project", vc_project, "media", "select", first, without_workspace=True)
    vc_created = cli.call("--project", vc_project, "media", "copy", "create", "--file", second, "--name", "Mono",
                          without_workspace=True)
    copy_path = vc_created["copies"][0]["file"]
    # Validate --file and --scope before checking for a saved previous export.
    cli.call("--project", vc_project, "export", "quick", "--file", outside, expected=("E_USAGE", 2),
             without_workspace=True)
    cli.call("--project", vc_project, "export", "quick", "--file", copy_path, "--scope", "current",
             expected=("E_USAGE", 2), without_workspace=True)
    vc_out_dir = root / "vc-out"
    vc_run = cli.call(
        "--project", vc_project, "export", "run", vc_out_dir,
        "--file", copy_path,
        "--preset", "custom",
        "--settings", '{"format":"png","longEdge":40}',
        without_workspace=True,
    )
    assert vc_run["failures"] == 0 and len(vc_run["jobs"]) == 1, vc_run
    assert vc_run["jobs"][0]["file"] == copy_path, vc_run
    vc_out_file = Path(vc_run["jobs"][0]["output"])
    assert vc_out_file.is_file() and "second - Mono" in vc_out_file.name, vc_out_file
    assert image_size(vc_out_file) == {"width": 40, "height": 20}
    assert Path(cli.call("--project", vc_project, "workspace", "status", without_workspace=True)["current"]).resolve() == first.resolve()

    vc_quick = cli.call("--project", vc_project, "export", "quick", "--file", copy_path, without_workspace=True)
    assert vc_quick["failures"] == 0 and len(vc_quick["jobs"]) == 1, vc_quick
    assert vc_quick["jobs"][0]["file"] == copy_path, vc_quick
    assert Path(vc_quick["jobs"][0]["output"]).is_file(), vc_quick
    # The Shared list knows which copy was shared, so reopening it can't put the copy's edit on the photo itself.
    vc_shared = cli.call("shared", "list", without_workspace=True)["items"]
    assert "Mono" in [item["virtualCopyName"] for item in vc_shared], vc_shared
    assert Path(cli.call("--project", vc_project, "workspace", "status", without_workspace=True)["current"]).resolve() == first.resolve()

    vc_outside_dir = root / "vc-outside-out"
    cli.call("--project", vc_project, "export", "run", vc_outside_dir, "--file", outside, "--preset", "custom",
             expected=("E_USAGE", 2), without_workspace=True)
    assert not vc_outside_dir.exists()
    vc_before_quick = sorted(vc_out_dir.iterdir())
    cli.call("--project", vc_project, "export", "quick", "--file", outside, expected=("E_USAGE", 2),
             without_workspace=True)
    assert sorted(vc_out_dir.iterdir()) == vc_before_quick

    # Shared list & kept copies of originals: export a small photo with a look and crop, verify
    # deduplication (sharing twice, same bytes at another path, same-size different bytes),
    # reference-counted removal, restoring from a kept copy into LUTTY_STATE_DIR/Restored after
    # removing the original, `shared remove --copy` / `--copies`, and the detached
    # `--shared-copy-worker` (with no path in argv) — all isolated under LUTTY_STATE_DIR.
    import struct
    import time
    import zlib

    def with_png_note(base_bytes: bytes, tag: bytes) -> bytes:
        assert base_bytes.endswith(b"\x00\x00\x00\x00IEND\xae\x42\x60\x82")
        payload = b"LuttyNote\x00" + tag
        chunk = (
            struct.pack(">I", len(payload))
            + b"tEXt"
            + payload
            + struct.pack(">I", zlib.crc32(b"tEXt" + payload) & 0xFFFFFFFF)
        )
        return base_bytes[:-12] + chunk + base_bytes[-12:]

    def wait_shared(env, expected_count: int, *, timeout: float = 60.0):  # Copying runs at background priority.
        deadline = time.monotonic() + timeout
        last = None
        while True:
            last = cli.call("shared", "list", without_workspace=True, env_overrides=env)
            # A finished export is listed at once. Only its copy is made in the background.
            assert last["count"] == expected_count, last
            if all(item["hasKeptCopy"] for item in last["items"]):
                return last
            if time.monotonic() >= deadline:
                raise AssertionError(f"Timed out waiting for {expected_count} shared entries with copies: {last}")
            time.sleep(0.05)

    shared_state = root / "shared-state"
    shared_env = {"LUTTY_STATE_DIR": str(shared_state)}
    originals_dir = shared_state / "Originals"
    restored_root = shared_state / "Restored"
    shared_photo = root / "shared-photo.png"
    write_solid_png(shared_photo, 120, 90, (70, 140, 210))
    base_png = shared_photo.read_bytes()
    shared_photo_bytes = with_png_note(base_png, b"aaaa")
    same_size_bytes = with_png_note(base_png, b"bbbb")
    assert len(shared_photo_bytes) == len(same_size_bytes) and shared_photo_bytes != same_size_bytes
    shared_photo.write_bytes(shared_photo_bytes)

    cli.call("media", "add", shared_photo)
    cli.call("media", "select", shared_photo)
    cli.call("grade", "auto", "off")
    cube = root / "Cool.cube"
    cube.write_text("LUT_3D_SIZE 2\n" + "".join(
        f"{r * 0.8} {g} {b}\n" for b in (0, 1) for g in (0, 1) for r in (0, 1)))
    cli.call("look", "import", cube)
    cli.call("look", "select", "Cool", "--strength", "0.65")
    cli.call("picture", "crop", "--aspect", "4:5", "--rect", "0.1,0.1,0.6,0.8")
    expected_grade = cli.call("grade", "show")

    shared_export = cli.call(
        "export", "run", root / "shared-out",
        "--preset", "whatsapp",
        env_overrides=shared_env,
    )
    assert shared_export["failures"] == 0 and len(shared_export["jobs"]) == 1, shared_export

    listed = wait_shared(shared_env, 1)
    assert listed["count"] == 1 and len(listed["items"]) == 1, listed
    assert listed["totalCopyBytes"] == len(shared_photo_bytes), listed
    shared_entry = listed["items"][0]
    shared_id = shared_entry["id"]
    assert shared_entry["destinationID"] == "whatsapp", shared_entry
    assert shared_entry["originalAvailable"] is True, shared_entry
    assert shared_entry["thumbnailPath"] and Path(shared_entry["thumbnailPath"]).is_file(), shared_entry
    assert shared_entry["hasKeptCopy"] is True and shared_entry["keptCopyBytes"] == len(shared_photo_bytes), shared_entry
    first_copy_path = Path(shared_entry["keptCopyPath"])
    assert first_copy_path.is_file() and first_copy_path.parent.resolve() == originals_dir.resolve(), shared_entry

    # Sharing the same original again (different destination) reuses the single kept copy.
    second_export = cli.call(
        "export", "run", root / "shared-out-ig",
        "--preset", "instagram-feed",
        env_overrides=shared_env,
    )
    assert second_export["failures"] == 0 and len(second_export["jobs"]) == 1, second_export
    listed_twice = wait_shared(shared_env, 2)
    assert listed_twice["count"] == 2 and listed_twice["totalCopyBytes"] == len(shared_photo_bytes), listed_twice
    second_entry = next(item for item in listed_twice["items"] if item["id"] != shared_id)
    assert Path(second_entry["keptCopyPath"]).resolve() == first_copy_path.resolve(), listed_twice

    # Identical bytes at another path make no second copy.
    twin_photo = root / "shared-photo-twin.png"
    twin_photo.write_bytes(shared_photo_bytes)
    cli.call("media", "add", twin_photo)
    cli.call("media", "select", twin_photo)
    twin_export = cli.call(
        "export", "run", root / "shared-out-twin",
        "--preset", "whatsapp",
        env_overrides=shared_env,
    )
    assert twin_export["failures"] == 0, twin_export
    listed_twin = wait_shared(shared_env, 3)
    assert listed_twin["count"] == 3 and listed_twin["totalCopyBytes"] == len(shared_photo_bytes), listed_twin
    twin_entry = next(item for item in listed_twin["items"] if item["id"] not in {shared_id, second_entry["id"]})
    assert Path(twin_entry["keptCopyPath"]).resolve() == first_copy_path.resolve(), listed_twin

    # A different file of the exact same size makes a second kept copy.
    same_size_photo = root / "shared-photo-same-size.png"
    same_size_photo.write_bytes(same_size_bytes)
    cli.call("media", "add", same_size_photo)
    cli.call("media", "select", same_size_photo)
    same_size_export = cli.call(
        "export", "run", root / "shared-out-same-size",
        "--preset", "whatsapp",
        env_overrides=shared_env,
    )
    assert same_size_export["failures"] == 0, same_size_export
    listed_four = wait_shared(shared_env, 4)
    assert listed_four["count"] == 4 and listed_four["totalCopyBytes"] == 2 * len(shared_photo_bytes), listed_four
    same_size_entry = next(
        item for item in listed_four["items"]
        if item["id"] not in {shared_id, second_entry["id"], twin_entry["id"]}
    )
    second_copy_path = Path(same_size_entry["keptCopyPath"])
    assert second_copy_path.is_file() and second_copy_path.resolve() != first_copy_path.resolve(), listed_four

    # Removing one of the entries sharing the first copy keeps the file on disk.
    cli.call("shared", "remove", twin_entry["id"], without_workspace=True, env_overrides=shared_env)
    assert first_copy_path.is_file()
    removed_copy_only = cli.call(
        "shared", "remove", second_entry["id"], "--copy",
        without_workspace=True, env_overrides=shared_env,
    )
    assert removed_copy_only["removed"] is False and removed_copy_only["removedCopy"] is True, removed_copy_only
    assert first_copy_path.is_file()
    cli.call("shared", "remove", second_entry["id"], without_workspace=True, env_overrides=shared_env)
    assert first_copy_path.is_file()

    # A failed export adds nothing to the Shared list.
    broken_photo = root / "broken-shared.jpg"
    broken_photo.write_bytes(b"not-a-valid-image")
    cli.call("media", "add", broken_photo)
    cli.call("media", "select", broken_photo)
    failed_export = cli.call(
        "export", "run", root / "shared-fail-out",
        "--preset", "whatsapp",
        env_overrides=shared_env,
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    assert failed_export["result"]["failures"] == 1, failed_export
    listed_after_fail = cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)
    assert listed_after_fail["count"] == 2, listed_after_fail

    # `shared show` returns the shared edit, kept copy metadata and total, and `shared open` preserves the edit.
    shown = cli.call("shared", "show", shared_id, without_workspace=True, env_overrides=shared_env)
    assert shown["hasKeptCopy"] is True and shown["keptCopyBytes"] == len(shared_photo_bytes), shown
    assert shown["totalCopyBytes"] == 2 * len(shared_photo_bytes), shown
    assert shown["edit"]["look"] == expected_grade["look"], (shown["edit"], expected_grade)
    assert shown["edit"]["crop"] == expected_grade["crop"], (shown["edit"], expected_grade)

    reopened_proj = root / "reopened-shared.luttyproj"
    opened = cli.call(
        "shared", "open", shared_id, "--project", reopened_proj,
        without_workspace=True, env_overrides=shared_env,
    )
    assert Path(opened["projectPath"]).is_dir() and opened["restoredFromCopy"] is False, opened
    reopened_grade = cli.call("--project", reopened_proj, "grade", "show", without_workspace=True, env_overrides=shared_env)
    assert reopened_grade["look"] == expected_grade["look"], (reopened_grade, expected_grade)
    assert abs(reopened_grade["strength"] - expected_grade["strength"]) < 1e-6, (reopened_grade, expected_grade)
    assert reopened_grade["crop"] == expected_grade["crop"], (reopened_grade, expected_grade)
    assert reopened_grade["rectangle"] == expected_grade["rectangle"], (reopened_grade, expected_grade)
    assert reopened_grade["auto"] == expected_grade["auto"], (reopened_grade, expected_grade)

    # Removing the original and running `shared open` restores the kept copy into shared_state/Restored
    # with the same bytes and edit, reuses it on a second open, and keeps the project's file intact
    # after removing the Shared entry (which deletes the kept copy in Originals/).
    shared_photo.unlink()
    reopened_from_copy = root / "reopened-from-copy.luttyproj"
    opened_from_copy = cli.call(
        "shared", "open", shared_id, "--project", reopened_from_copy,
        without_workspace=True, env_overrides=shared_env,
    )
    assert opened_from_copy["restoredFromCopy"] is True, opened_from_copy
    restored_path = Path(opened_from_copy["originalPath"])
    assert restored_path.is_file() and restored_path.read_bytes() == shared_photo_bytes, opened_from_copy
    assert restored_path.resolve().is_relative_to(restored_root.resolve()), restored_path
    assert not restored_path.resolve().is_relative_to(originals_dir.resolve()), restored_path
    restored_grade = cli.call("--project", reopened_from_copy, "grade", "show", without_workspace=True, env_overrides=shared_env)
    assert restored_grade["look"] == expected_grade["look"], (restored_grade, expected_grade)
    assert abs(restored_grade["strength"] - expected_grade["strength"]) < 1e-6, (restored_grade, expected_grade)
    assert restored_grade["crop"] == expected_grade["crop"], (restored_grade, expected_grade)
    assert restored_grade["rectangle"] == expected_grade["rectangle"], (restored_grade, expected_grade)

    # Opening a second time uses the file already put back.
    reopened_second = root / "reopened-from-copy-2.luttyproj"
    opened_second = cli.call(
        "shared", "open", shared_id, "--project", reopened_second,
        without_workspace=True, env_overrides=shared_env,
    )
    assert opened_second["restoredFromCopy"] is False, opened_second
    assert Path(opened_second["originalPath"]).resolve() == restored_path.resolve(), opened_second

    # Removing the entry deletes its thumbnail and kept copy, while the restored project file stays.
    thumb_path = Path(shared_entry["thumbnailPath"])
    removed = cli.call("shared", "remove", shared_id, without_workspace=True, env_overrides=shared_env)
    assert removed["removed"] is True, removed
    assert not thumb_path.exists()
    assert not first_copy_path.exists()
    assert restored_path.is_file() and restored_path.read_bytes() == shared_photo_bytes

    # Deleting the original and removing the kept copy with `--copy` makes `shared open` fail cleanly
    # while leaving the entry in the list.
    # While the original is gone, every way to delete that copy needs `--confirm`.
    same_size_photo.unlink()
    for target in ([same_size_entry["id"]], [same_size_entry["id"], "--copy"], ["--copies"]):
        refusal = cli.call(
            "shared", "remove", *target,
            without_workspace=True, env_overrides=shared_env, expected=("E_OPERATION", 1),
        )
        assert "--confirm" in refusal and "only original left" in refusal, (target, refusal)
        assert second_copy_path.is_file(), target
    removed_second_copy = cli.call(
        "shared", "remove", same_size_entry["id"], "--copy", "--confirm",
        without_workspace=True, env_overrides=shared_env,
    )
    assert removed_second_copy["removed"] is False and removed_second_copy["removedCopy"] is True, removed_second_copy
    assert removed_second_copy["totalCopyBytes"] == 0 and not second_copy_path.exists(), removed_second_copy
    missing_msg = cli.call(
        "shared", "open", same_size_entry["id"], "--project", root / "missing-shared.luttyproj",
        without_workspace=True, env_overrides=shared_env, expected=("E_MEDIA", 1),
    )
    assert "original" in missing_msg.lower(), missing_msg
    assert not (root / "missing-shared.luttyproj").exists()
    still_listed = cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)
    assert still_listed["count"] == 1 and still_listed["items"][0]["originalAvailable"] is False, still_listed
    cli.call("shared", "remove", same_size_entry["id"], without_workspace=True, env_overrides=shared_env)
    assert cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)["count"] == 0

    # Direct `--shared-copy-worker` test: argv holds no file path, reads pending entry from shared.json,
    # and creates its kept copy in Originals/.
    worker_state = root / "worker-only-state"
    worker_state.mkdir(parents=True, exist_ok=True)
    worker_photo = root / "worker-photo.png"
    worker_photo.write_bytes(shared_photo_bytes)
    worker_stat = worker_photo.stat()
    worker_entry_id = str(uuid4()).upper()
    (worker_state / "shared.json").write_text(json.dumps({
        "version": 1,
        "sent": [{
            "id": worker_entry_id,
            "date": "2026-12-25T12:00:00Z",
            "isVideo": False,
            "originalPath": str(worker_photo.resolve()),
            "originalFileSize": worker_stat.st_size,
            "originalModifiedSeconds": int(worker_stat.st_mtime_ns // 1_000_000_000),
            "originalModifiedNanoseconds": int(worker_stat.st_mtime_ns % 1_000_000_000),
            "projectPath": str(reopened_proj.resolve()),
            "pendingCopy": True,
        }],
    }))
    worker_argv = [str(cli.binary), "--shared-copy-worker"]
    assert len(worker_argv) == 2 and str(worker_photo) not in " ".join(worker_argv), worker_argv
    worker_proc = subprocess.run(
        worker_argv,
        env={**os.environ, "LUTTY_STATE_DIR": str(worker_state)},
        capture_output=True,
        text=True,
        timeout=15,
    )
    assert worker_proc.returncode == 0, (worker_proc.returncode, worker_proc.stderr)
    worker_listed = cli.call(
        "shared", "list", without_workspace=True,
        env_overrides={"LUTTY_STATE_DIR": str(worker_state)},
    )
    assert worker_listed["count"] == 1 and worker_listed["totalCopyBytes"] == len(shared_photo_bytes), worker_listed
    worker_item = worker_listed["items"][0]
    assert worker_item["id"] == worker_entry_id and worker_item["hasKeptCopy"] is True, worker_item
    assert Path(worker_item["keptCopyPath"]).read_bytes() == shared_photo_bytes

    # While the project it was shared from still exists, opening the copy in another one keeps the old place in the
    # list. Only that place lets the first project relink the file.
    worker_photo.unlink()
    worker_opened = cli.call(
        "shared", "open", worker_entry_id, "--project", root / "worker-reopened.luttyproj",
        without_workspace=True, env_overrides={"LUTTY_STATE_DIR": str(worker_state)},
    )
    assert worker_opened["restoredFromCopy"] is True, worker_opened
    worker_after = cli.call(
        "shared", "list", without_workspace=True,
        env_overrides={"LUTTY_STATE_DIR": str(worker_state)},
    )
    assert worker_after["items"][0]["originalPath"] == worker_item["originalPath"], worker_after

    # Trimmed clip + `export run --enqueue`: Reel creation (`unify run`) adds nothing to Shared,
    # exporting a trimmed clip via `--enqueue` records one entry, `shared open` preserves the trim,
    # and `shared remove --copies` removes all kept copies while keeping entries.
    clip_path = root / "shared-clip.mp4"
    cli.call(
        "unify", "run", clip_path, first, second,
        "--options", '{"style":"slideshow","draft":true,"fps":24,"photoSeconds":1.0}',
        without_workspace=True, env_overrides=shared_env,
    )
    assert clip_path.is_file()
    assert cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)["count"] == 0

    cli.call("media", "add", clip_path)
    cli.call("media", "select", clip_path)
    cli.call("grade", "auto", "off")
    full_timeline = cli.call("timeline", "inspect")
    trim_split = cli.call("timeline", "split", "0.8")
    cli.call("timeline", "delete", trim_split["segments"][0]["id"])
    expected_timeline = cli.call("timeline", "inspect")
    assert expected_timeline["totalDuration"] < full_timeline["totalDuration"] - 0.5, (expected_timeline, full_timeline)

    enqueued = cli.call(
        "export", "run", root / "shared-clip-out",
        "--preset", "custom",
        "--settings", '{"longEdge":160}',
        "--enqueue",
        env_overrides=shared_env,
    )
    assert len(enqueued["jobs"]) == 1, enqueued
    enqueued_id = enqueued["jobs"][0]["id"]
    waited = cli.call("export", "wait", enqueued_id, "--seconds", "30", env_overrides=shared_env)
    assert waited["status"] == "done", waited

    listed_clip = wait_shared(shared_env, 1)
    assert listed_clip["count"] == 1, listed_clip
    clip_entry = listed_clip["items"][0]
    assert clip_entry["isVideo"] is True and clip_entry["originalAvailable"] is True, clip_entry
    assert clip_entry["hasKeptCopy"] is True and listed_clip["totalCopyBytes"] == clip_path.stat().st_size, listed_clip
    clip_copy_path = Path(clip_entry["keptCopyPath"])
    assert clip_copy_path.is_file()

    reopened_clip_proj = root / "reopened-clip.luttyproj"
    cli.call(
        "shared", "open", clip_entry["id"], "--project", reopened_clip_proj,
        without_workspace=True, env_overrides=shared_env,
    )
    reopened_timeline = cli.call(
        "--project", reopened_clip_proj, "timeline", "inspect",
        without_workspace=True, env_overrides=shared_env,
    )
    assert abs(reopened_timeline["totalDuration"] - expected_timeline["totalDuration"]) < 0.05, (
        reopened_timeline, expected_timeline
    )
    assert len(reopened_timeline["segments"]) == len(expected_timeline["segments"]), (
        reopened_timeline, expected_timeline
    )
    assert reopened_timeline["totalDuration"] < full_timeline["totalDuration"] - 0.5, reopened_timeline

    cleared_copies = cli.call("shared", "remove", "--copies", without_workspace=True, env_overrides=shared_env)
    assert cleared_copies["removedCopies"] == 1 and cleared_copies["totalCopyBytes"] == 0, cleared_copies
    assert not clip_copy_path.exists()
    after_clear_copies = cli.call("shared", "list", without_workspace=True, env_overrides=shared_env)
    assert after_clear_copies["count"] == 1 and after_clear_copies["items"][0]["hasKeptCopy"] is False, after_clear_copies


@scenario(name="export_sets", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",))
def export_sets(cli, root):
    def sample_center_rgb(media_path):
        info = probe(media_path)
        w, h = info["width"], info["height"]
        raw = subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(media_path), "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
            timeout=20,
        )
        idx = ((h // 2) * w + (w // 2)) * 3
        return raw[idx], raw[idx + 1], raw[idx + 2]

    # 1. Workspace-free export sets management & validation
    listed = cli.call("export", "sets", "list", without_workspace=True)
    names = [entry["name"] for entry in listed["sets"]]
    assert "Video + Vertical + Poster" in names and "Social Photo Pack" in names, listed

    shown = cli.call("export", "sets", "show", "Video + Vertical + Poster", without_workspace=True)
    assert shown["isBuiltIn"] is True
    assert [m["preset"] for m in shown["members"]] == ["youtube-1080p", "instagram-reel", "poster-frame"], shown

    saved = cli.call(
        "export", "sets", "save", "Delivery Trio",
        "--preset", "youtube-1080p",
        "--preset", "instagram-reel",
        "--preset", "poster-frame",
        without_workspace=True,
    )
    assert saved["name"] == "Delivery Trio" and saved["isBuiltIn"] is False
    assert [m["preset"] for m in saved["members"]] == ["youtube-1080p", "instagram-reel", "poster-frame"]

    # Updating an existing user set preserves ID and persists --aspect, --location, --settings
    updated = cli.call(
        "export", "sets", "save", "Delivery Trio",
        "--preset", "poster-frame",
        "--aspect", "keep",
        "--location", "include",
        "--settings", json.dumps({"format": "png", "longEdge": 1280}),
        without_workspace=True,
    )
    assert updated["id"] == saved["id"], updated
    assert updated["members"][0]["aspect"] == "keep" and updated["members"][0]["location"] == "include", updated
    assert updated["members"][0]["settings"] == {"format": "png", "longEdge": 1280}, updated

    # Validation errors: unknown set, invalid/prototype preset, non-scalar/mismatched settings, removing/overwriting built-in
    cli.call("export", "sets", "show", "Does Not Exist", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "remove", "Does Not Exist", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "save", "Bad", "--preset", "not-a-preset", without_workspace=True, expected=("E_USAGE", 2))
    cli.call("export", "sets", "save", "BadProto", "--preset", "prototype", without_workspace=True, expected=("E_USAGE", 2))
    cli.call(
        "export", "sets", "save", "BadScalarArray",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": ["png"]}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "sets", "save", "BadScalarNull",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": None}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "sets", "save", "BadScalarObject",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": {"nested": True}}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "sets", "save", "BadMismatch",
        "--preset", "youtube-1080p",
        "--preset", "poster-frame",
        "--settings", json.dumps({"format": "png"}),
        without_workspace=True,
        expected=("E_USAGE", 2),
    )
    cli.call("export", "sets", "save", "Video + Vertical + Poster", "--preset", "poster-frame", without_workspace=True, expected=("E_USAGE", 2))
    cli.call("export", "sets", "remove", "Video + Vertical + Poster", without_workspace=True, expected=("E_USAGE", 2))

    removed = cli.call("export", "sets", "remove", "Delivery Trio", without_workspace=True)
    assert removed["removed"]["name"] == "Delivery Trio"
    assert "Delivery Trio" not in [s["name"] for s in cli.call("export", "sets", "list", without_workspace=True)["sets"]]

    # 2. Synthetic 3-color clip (top-left green, bottom-left red, right blue) + synthetic stills
    media_dir = root / "media"
    media_dir.mkdir()
    clip = media_dir / "three_color.mp4"
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "color=c=0x22DD33:s=64x36:r=24:d=1",
            "-f", "lavfi", "-i", "color=c=0xEE2222:s=64x36:r=24:d=1",
            "-f", "lavfi", "-i", "color=c=0x2233EE:s=64x72:r=24:d=1",
            "-filter_complex", "[0:v][1:v]vstack=inputs=2[left];[left][2:v]hstack=inputs=2",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip),
        ],
        check=True, capture_output=True,
    )
    still = media_dir / "photo.png"
    still2 = media_dir / "photo2.png"
    write_png(still, 80, 60, (120, 170, 90))
    write_png(still2, 80, 60, (90, 130, 200))

    cli.call("workspace", "init")
    cli.call("media", "add", clip, still, still2)
    cli.call("media", "select", clip)

    # Conflict between --set and --preset, prototype in multi-preset, and duplicate non-repeatable flags fail cleanly
    cli.call("export", "plan", "--set", "Video + Vertical + Poster", "--preset", "poster-frame", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--preset", "prototype", "--preset", "poster-frame", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--set", "Video + Vertical + Poster", "--set", "Social Photo Pack", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--aspect", "keep", "--aspect", "set", expected=("E_USAGE", 2))
    cli.call("export", "preflight", "--preset", "poster-frame", "--preset", "youtube-1080p", expected=("E_USAGE", 2))
    cli.call("export", "plan", "--set", "No Such Set", expected=("E_EXPORT", 1))

    # Save distinct 16:9 (top-left green) and 9:16 (right blue) cropVariants, plus bottom-left current crop (red fallback)
    cli.call("picture", "crop", "--rect", "0.0,0.5,0.5,0.5")
    cli.call("picture", "variant", "save", "16:9")
    cli.call("picture", "crop", "--rect", "0.65,0.0,0.3164,1.0")
    cli.call("picture", "variant", "save", "9:16")
    cli.call("picture", "crop", "--aspect", "original", "--rect", "0.0,0.0,0.5,0.5")

    # 3. Plan & Run 3-output set on clip
    out_set = root / "out-set"
    plan = cli.call("export", "plan", out_set, "--set", "Video + Vertical + Poster")
    assert plan["set"] == "Video + Vertical + Poster", plan
    assert plan["group"]["total"] == 3 and len(plan["jobs"]) == 3 and len(plan["details"]) == 3, plan

    run = cli.call("export", "run", out_set, "--set", "Video + Vertical + Poster")
    assert run["failures"] == 0 and run["set"] == "Video + Vertical + Poster", run
    assert run["group"]["total"] == 3 and run["group"]["completed"] == 3 and run["group"]["failed"] == 0, run
    group_ids = {job["groupID"] for job in run["jobs"]}
    assert len(group_ids) == 1 and None not in group_ids, run["jobs"]

    outputs_by_preset = {job["recipe"]["preset"]: Path(job["output"]) for job in run["jobs"]}
    assert set(outputs_by_preset) == {"youtube-1080p", "instagram-reel", "poster-frame"}, outputs_by_preset
    assert len(set(outputs_by_preset.values())) == 3

    yt_info = probe(outputs_by_preset["youtube-1080p"])
    reel_info = probe(outputs_by_preset["instagram-reel"])
    poster_info = probe(outputs_by_preset["poster-frame"])
    assert yt_info["width"] == 1920 and yt_info["height"] == 1080, yt_info
    assert reel_info["width"] == 1080 and reel_info["height"] == 1920, reel_info
    assert poster_info["width"] == 64 and poster_info["height"] == 36, poster_info

    yt_rgb = sample_center_rgb(outputs_by_preset["youtube-1080p"])
    reel_rgb = sample_center_rgb(outputs_by_preset["instagram-reel"])
    poster_rgb = sample_center_rgb(outputs_by_preset["poster-frame"])
    assert yt_rgb[1] > 160 and yt_rgb[0] < 90 and yt_rgb[2] < 90, f"expected green 16:9 variant, got {yt_rgb}"
    assert reel_rgb[2] > 160 and reel_rgb[0] < 90 and reel_rgb[1] < 90, f"expected blue 9:16 variant, got {reel_rgb}"
    assert poster_rgb[0] > 160 and poster_rgb[1] < 90 and poster_rgb[2] < 90, f"expected red fallback poster, got {poster_rgb}"

    # 4. export quick --dry-run and export quick repeat the full Export Set with non-colliding names
    quick_dry = cli.call("export", "quick", "--dry-run")
    assert quick_dry["set"] == "Video + Vertical + Poster" and quick_dry["group"]["total"] == 3, quick_dry
    assert all(not Path(job["output"]).exists() for job in quick_dry["jobs"])

    quick_run = cli.call("export", "quick")
    assert quick_run["failures"] == 0 and quick_run["group"]["completed"] == 3, quick_run
    second_paths = {Path(job["output"]) for job in quick_run["jobs"]}
    assert len(second_paths) == 3 and second_paths.isdisjoint(set(outputs_by_preset.values()))
    assert all(p.is_file() for p in second_paths)

    # 5. Repeated identical presets + multi-output presets collision avoidance + mixed-media export batch --set
    cli.call("media", "select", still)
    dup_out = root / "out-dup-preset"
    dup_run = cli.call(
        "export", "run", dup_out,
        "--preset", "poster-frame",
        "--preset", "poster-frame",
    )
    assert dup_run["failures"] == 0 and dup_run["group"]["total"] == 2 and dup_run["group"]["completed"] == 2, dup_run
    dup_paths = {job["output"] for job in dup_run["jobs"]}
    assert len(dup_paths) == 2 and all(Path(p).is_file() for p in dup_paths), dup_run

    cli.call("media", "select", still, still2)
    multi_out = root / "out-multi-output"
    multi_run = cli.call(
        "export", "run", multi_out,
        "--scope", "selection",
        "--preset", "high-def-image",
        "--preset", "poster-frame",
    )
    # 2 stills × (high-def-image: tiff + jpg, poster-frame: jpg) = 6 distinct outputs
    assert multi_run["failures"] == 0 and multi_run["group"]["total"] == 6 and multi_run["group"]["completed"] == 6, multi_run
    multi_paths = [Path(job["output"]) for job in multi_run["jobs"]]
    assert len(set(multi_paths)) == 6 and all(p.is_file() for p in multi_paths), multi_run

    cli.call("media", "select", clip, still)
    batch_out = root / "out-batch-set"
    batch_res = cli.call("export", "batch", batch_out, "--set", "Video + Vertical + Poster", "--scope", "selection")
    assert batch_res["failures"] == 0 and batch_res["group"]["total"] == 4 and batch_res["group"]["completed"] == 4, batch_res
    assert batch_res["skipped"] == []

    # 6. automation run --set
    cli.call("media", "select", still)
    wf_path = root / "bump.luttyworkflow"
    wf_path.write_text(json.dumps({
        "version": 11,
        "id": str(uuid4()),
        "name": "Brighten",
        "steps": [{
            "id": str(uuid4()),
            "title": "Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.25},
        }],
    }))
    auto_out = root / "out-auto-set"
    auto_res = cli.call("automation", "run", wf_path, auto_out, "--set", "Social Photo Pack", "--scope", "current")
    assert auto_res["failures"] == 0 and auto_res["group"]["total"] == 3 and auto_res["group"]["completed"] == 3, auto_res

    # 7. Poster-frame preview matches export run timestamp and pixels on a time-varying clip
    time_clip = media_dir / "time_varying.mp4"
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "color=c=0xEE2222:s=64x36:r=24:d=0.5",
            "-f", "lavfi", "-i", "color=c=0x22DD33:s=64x36:r=24:d=0.5",
            "-f", "lavfi", "-i", "color=c=0x2233EE:s=64x36:r=24:d=0.5",
            "-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1:a=0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(time_clip),
        ],
        check=True, capture_output=True,
    )
    cli.call("media", "add", time_clip)
    cli.call("media", "select", time_clip)
    # Transport is at 0.0 (red), so default poster-frame preview and export must both pick midpoint (~0.75s, green).
    mid_preview_path = root / "poster-mid-preview.png"
    mid_preview = cli.call("export", "preview", mid_preview_path, "--preset", "poster-frame")
    mid_export_dir = root / "poster-mid-export"
    mid_export = cli.call("export", "run", mid_export_dir, "--preset", "poster-frame", "--settings", json.dumps({"format": "png"}))
    assert mid_export["failures"] == 0, mid_export
    mid_preview_rgb = sample_center_rgb(mid_preview_path)
    mid_export_rgb = sample_center_rgb(Path(mid_export["jobs"][0]["output"]))
    assert mid_preview["time"] > 0.5, mid_preview
    assert mid_preview_rgb[1] > 160 and mid_preview_rgb[0] < 90, f"expected green midpoint preview, got {mid_preview_rgb}"
    assert mid_export_rgb[1] > 160 and mid_export_rgb[0] < 90, f"expected green midpoint export, got {mid_export_rgb}"

    # Explicit time=1.2s (blue) matches between preview and export.
    late_preview_path = root / "poster-late-preview.png"
    late_preview = cli.call("export", "preview", late_preview_path, "--preset", "poster-frame", "--settings", json.dumps({"time": 1.2}))
    late_export_dir = root / "poster-late-export"
    late_export = cli.call("export", "run", late_export_dir, "--preset", "poster-frame", "--settings", json.dumps({"format": "png", "time": 1.2}))
    assert late_export["failures"] == 0, late_export
    late_preview_rgb = sample_center_rgb(late_preview_path)
    late_export_rgb = sample_center_rgb(Path(late_export["jobs"][0]["output"]))
    # The reported time is that of the frame shown, the last one at or before 1.2 s.
    assert abs(late_preview["time"] - 28 / 24) < 0.01, late_preview
    assert late_preview_rgb[2] > 160 and late_preview_rgb[0] < 90, f"expected blue t=1.2 preview, got {late_preview_rgb}"
    assert late_export_rgb[2] > 160 and late_export_rgb[0] < 90, f"expected blue t=1.2 export, got {late_export_rgb}"

    # 8. One failed output (both encode failure and planning/outputExtensions failure) leaves sibling outputs completing cleanly
    cli.call("media", "select", clip)
    sets_dir = cli.workspace.parent / "export-sets"
    sets_dir.mkdir(parents=True, exist_ok=True)
    sets_file = sets_dir / "sets.json"
    sets_file.write_text(json.dumps({
        "version": 1,
        "sets": [
            {
                "id": str(uuid4()),
                "name": "Partial Failure Set",
                "isBuiltIn": False,
                "members": [
                    {"id": str(uuid4()), "preset": "youtube-1080p", "aspect": "set", "settings": {"targetBytes": "4096"}},
                    {"id": str(uuid4()), "preset": "poster-frame", "aspect": "set", "settings": {"format": "png"}},
                ],
            },
            {
                "id": str(uuid4()),
                "name": "Bad Member Settings Set",
                "isBuiltIn": False,
                "members": [
                    {"id": str(uuid4()), "preset": "poster-frame", "aspect": "set", "settings": {"format": "tiff"}},
                    {"id": str(uuid4()), "preset": "youtube-1080p", "aspect": "set", "settings": {}},
                ],
            },
        ],
    }))
    partial_out = root / "out-partial"
    partial_env = cli.call(
        "export", "run", partial_out, "--set", "Partial Failure Set",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    partial = partial_env["result"]
    assert partial["failures"] == 1, partial
    assert partial["group"]["total"] == 2 and partial["group"]["completed"] == 1 and partial["group"]["failed"] == 1, partial
    statuses = {job["recipe"]["preset"]: job["status"] for job in partial["jobs"]}
    assert statuses == {"youtube-1080p": "failed", "poster-frame": "done"}, statuses
    poster_job = [job for job in partial["jobs"] if job["recipe"]["preset"] == "poster-frame"][0]
    assert partial["outputs"] == [poster_job["output"]], partial
    poster_ok = Path(poster_job["output"])
    assert poster_ok.is_file()

    isolated_out = root / "out-isolated"
    isolated_env = cli.call(
        "export", "run", isolated_out, "--set", "Bad Member Settings Set",
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    isolated = isolated_env["result"]
    assert isolated["failures"] == 1, isolated
    assert isolated["group"]["total"] == 2 and isolated["group"]["completed"] == 1 and isolated["group"]["failed"] == 1, isolated
    iso_statuses = {job["recipe"]["preset"]: job["status"] for job in isolated["jobs"]}
    assert iso_statuses == {"poster-frame": "failed", "youtube-1080p": "done"}, iso_statuses
    yt_job = [job for job in isolated["jobs"] if job["recipe"]["preset"] == "youtube-1080p"][0]
    assert isolated["outputs"] == [yt_job["output"]], isolated
    yt_ok = Path(yt_job["output"])
    assert yt_ok.is_file()

    # 9. Corrupt sets.json returns E_EXPORT across set commands without clobbering disk
    corrupt_bytes = b"{ corrupt sets json"
    sets_file.write_bytes(corrupt_bytes)
    cli.call("export", "sets", "list", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "show", "Video + Vertical + Poster", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "save", "Blocked", "--preset", "poster-frame", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "sets", "remove", "Blocked", without_workspace=True, expected=("E_EXPORT", 1))
    cli.call("export", "plan", "--set", "Video + Vertical + Poster", expected=("E_EXPORT", 1))
    assert sets_file.read_bytes() == corrupt_bytes


@scenario(name="photo_export_presets", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",))
def photo_export_presets(cli, root):
    presets_env = {"LUTTY_EXPORT_PRESETS_PATH": str(root / "ExportPresets.json")}

    # 1. Preset catalog queries: --kind photo, --kind video, --kind all (and default)
    photo_presets = cli.call("export", "presets", "--kind", "photo", without_workspace=True, env_overrides=presets_env)
    video_presets = cli.call("export", "presets", "--kind", "video", without_workspace=True, env_overrides=presets_env)
    all_presets = cli.call("export", "presets", "--kind", "all", without_workspace=True, env_overrides=presets_env)
    default_presets = cli.call("export", "presets", without_workspace=True, env_overrides=presets_env)
    assert all_presets == default_presets

    expected_photo_ids = [
        "original", "instagram-feed", "instagram-portrait", "instagram-square", "instagram-story",
        "whatsapp", "social-wide", "web-2048", "web-email", "portfolio-4k", "png-alpha",
        "print-4x6", "print-5x7", "print-8x10", "print-a4",
        "high-def-image", "archival-tiff", "hdr-heif", "custom-photo",
    ]
    expected_video_ids = [
        "original", "instagram-reel", "instagram-story", "instagram-feed", "vertical-hd",
        "youtube-1080p", "youtube-4k", "whatsapp", "whatsapp-480p",
        "high-def-video", "poster-frame", "custom-video",
    ]
    assert [p["id"] for p in photo_presets] == expected_photo_ids, [p["id"] for p in photo_presets]
    assert [p["id"] for p in video_presets] == expected_video_ids, [p["id"] for p in video_presets]
    all_by_id = {p["id"]: p for p in all_presets}
    assert set(expected_photo_ids) | set(expected_video_ids) | {"prototype", "custom"} <= set(all_by_id.keys())

    # Check Plan 59 metadata fields and legacy fields
    p8x10 = all_by_id["print-8x10"]
    assert p8x10["category"] == "print" and p8x10["mediaKinds"] == ["photo"]
    assert p8x10["container"] == "tiff / jpg" and p8x10["dpi"] == 300
    assert p8x10["dimensions"]["width"] == 3000 and p8x10["dimensions"]["height"] == 2400
    assert p8x10["dimensions"]["autoOrient"] is True and p8x10["isUserPreset"] is False
    assert p8x10["width"] == 3000 and p8x10["height"] == 2400 and p8x10["still"] == ["tiff", "jpg"] and p8x10["video"] == []

    vhd = all_by_id["vertical-hd"]
    assert vhd["category"] == "social" and vhd["mediaKinds"] == ["video"]
    assert vhd["container"] == "mp4" and vhd["width"] == 1080 and vhd["height"] == 1920 and 60 in vhd["fps"]
    assert all_by_id["instagram-feed"]["mediaKinds"] == ["photo", "video"]
    assert all_by_id["custom"]["mediaKinds"] == ["photo", "video"]
    assert all_by_id["prototype"]["category"] == "utility"
    cli.call("export", "presets", "--kind", "audio", without_workspace=True, expected=("E_USAGE", 2), env_overrides=presets_env)

    # 2. Synthesize test fixtures without spawning `swift -`
    media_dir = root / "media"
    media_dir.mkdir()
    landscape_jpg = media_dir / "landscape_gps.jpg"
    portrait_png = media_dir / "portrait.png"
    alpha_png = media_dir / "alpha.png"
    noisy_jpg = media_dir / "noisy.jpg"

    write_jpeg_with_exif(
        landscape_jpg,
        width=120,
        height=80,
        make="LuttyCam",
        model="Lutty M1",
        date_original="2026:12:05 10:30:00",
        latitude=37.7749,
        longitude=-122.4194,
    )
    write_png(portrait_png, 48, 64, lambda x, y: (120, (x * 5) % 256, (y * 3) % 256))
    write_png(
        alpha_png,
        64,
        48,
        lambda x, y: (0, 0, 0, 0) if (x < 16 or x >= 48 or y < 12 or y >= 36) else (200, 120, 60, 255),
        rgba=True,
    )
    make_noisy_jpeg(noisy_jpg, width=1600, height=1200)

    # Synthetic 1s 60fps clip that says where it was filmed
    clip = media_dir / "clip60.mov"
    subprocess.run(
        ["ffmpeg", "-y", "-f", "lavfi", "-i", "color=c=0x3366aa:s=128x72:r=60:d=1",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", "-metadata", "location=+37.7749-122.4194/", str(clip)],
        check=True, capture_output=True, timeout=30,
    )

    def movie_has_location(path):
        tags = ffprobe_movie(path)["format"].get("tags", {})
        return any("location" in key.lower() for key in tags)

    assert movie_has_location(clip)

    def inspect_images(paths):
        return inspect_still_metadata(paths)

    cli.call("workspace", "init", env_overrides=presets_env)
    cli.call("media", "add", landscape_jpg, portrait_png, alpha_png, noisy_jpg, clip, env_overrides=presets_env)

    # 3. print-8x10 auto-orientation (landscape 3000x2400 vs portrait 2400x3000) & 300 DPI TIFF
    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    plan_land = cli.call("export", "plan", root / "p-land", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert plan_land["details"][0]["plan"]["width"] == 3000 and plan_land["details"][0]["plan"]["height"] == 2400, plan_land
    assert plan_land["details"][0]["plan"]["dpi"] == 300, plan_land
    run_land = cli.call("export", "run", root / "out-print-8x10-land", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert run_land["failures"] == 0 and len(run_land["jobs"]) == 1, run_land
    out_8x10_land = Path(run_land["jobs"][0]["output"])
    assert out_8x10_land.suffix == ".tiff" and out_8x10_land.is_file()

    cli.call("media", "select", portrait_png, env_overrides=presets_env)
    plan_port = cli.call("export", "plan", root / "p-port", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert plan_port["details"][0]["plan"]["width"] == 2400 and plan_port["details"][0]["plan"]["height"] == 3000, plan_port
    run_port = cli.call("export", "run", root / "out-print-8x10-port", "--preset", "print-8x10", "--aspect", "set", env_overrides=presets_env)
    assert run_port["failures"] == 0, run_port
    out_8x10_port = Path(run_port["jobs"][0]["output"])

    # 4. print-4x6 JPEG with --dpi 150 override, plus --strip-gps vs --metadata omit
    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    cli.call("export", "plan", root / "bad-gps", "--preset", "print-4x6", "--location", "include", "--strip-gps",
             expected=("E_USAGE", 2), env_overrides=presets_env)
    cli.call("export", "plan", root / "bad-dpi", "--preset", "print-4x6", "--dpi", "3000",
             expected=("E_USAGE", 2), env_overrides=presets_env)

    run_4x6 = cli.call("export", "run", root / "out-print-4x6", "--preset", "print-4x6", "--dpi", "150", "--strip-gps", env_overrides=presets_env)
    assert run_4x6["failures"] == 0, run_4x6
    out_4x6 = Path(run_4x6["jobs"][0]["output"])
    assert out_4x6.suffix == ".jpg"

    run_with_gps = cli.call("export", "run", root / "out-with-gps", "--preset", "print-4x6", "--location", "include", env_overrides=presets_env)
    assert run_with_gps["failures"] == 0, run_with_gps
    out_with_gps = Path(run_with_gps["jobs"][0]["output"])

    run_no_meta = cli.call("export", "run", root / "out-no-meta", "--preset", "print-4x6", "--dpi", "200", "--metadata", "omit", env_overrides=presets_env)
    assert run_no_meta["failures"] == 0, run_no_meta
    out_no_meta = Path(run_no_meta["jobs"][0]["output"])

    # 5. png-alpha preserves transparency
    cli.call("media", "select", alpha_png, env_overrides=presets_env)
    run_alpha = cli.call("export", "run", root / "out-alpha", "--preset", "png-alpha", env_overrides=presets_env)
    assert run_alpha["failures"] == 0, run_alpha
    out_alpha = Path(run_alpha["jobs"][0]["output"])
    assert out_alpha.suffix == ".png"

    # 6. web-email <= 500_000 bytes on noisy 1600x1200 JPEG
    cli.call("media", "select", noisy_jpg, env_overrides=presets_env)
    run_email = cli.call("export", "run", root / "out-email", "--preset", "web-email", env_overrides=presets_env)
    assert run_email["failures"] == 0, run_email
    out_email = Path(run_email["jobs"][0]["output"])
    assert out_email.suffix == ".jpg" and out_email.stat().st_size <= 500_000, out_email.stat().st_size

    # 7. hdr-heif exports valid .heic
    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    run_heif = cli.call("export", "run", root / "out-heif", "--preset", "hdr-heif", env_overrides=presets_env)
    assert run_heif["failures"] == 0, run_heif
    out_heif = Path(run_heif["jobs"][0]["output"])
    assert out_heif.suffix == ".heic" and out_heif.is_file() and out_heif.stat().st_size > 0
    sips_heif = subprocess.check_output(["sips", "-g", "format", str(out_heif)], text=True, timeout=20)
    assert "heic" in sips_heif.lower(), sips_heif

    # 8. Legacy --preset custom alias works on still and video
    run_custom_still = cli.call("export", "run", root / "out-custom-still", "--preset", "custom", env_overrides=presets_env)
    assert run_custom_still["failures"] == 0 and Path(run_custom_still["jobs"][0]["output"]).suffix == ".jpg"
    cli.call("media", "select", clip, env_overrides=presets_env)
    run_custom_video = cli.call("export", "run", root / "out-custom-video", "--preset", "custom", env_overrides=presets_env)
    assert run_custom_video["failures"] == 0 and Path(run_custom_video["jobs"][0]["output"]).suffix == ".mp4"

    # Location is written only when it is asked for. The stills are checked with the others below.
    assert not movie_has_location(run_custom_video["jobs"][0]["output"]), run_custom_video
    run_video_with_location = cli.call("export", "run", root / "out-video-location", "--preset", "custom", "--location", "include",
                                       env_overrides=presets_env)
    assert run_video_with_location["failures"] == 0, run_video_with_location
    assert movie_has_location(run_video_with_location["jobs"][0]["output"]), run_video_with_location

    # 9. vertical-hd on synthetic 60fps clip
    plan_vhd = cli.call("export", "plan", root / "p-vhd", "--preset", "vertical-hd", "--aspect", "set", env_overrides=presets_env)
    assert plan_vhd["details"][0]["plan"]["width"] == 1080 and plan_vhd["details"][0]["plan"]["height"] == 1920, plan_vhd
    assert plan_vhd["details"][0]["plan"]["codec"] == "h264", plan_vhd
    run_vhd = cli.call("export", "run", root / "out-vhd", "--preset", "vertical-hd", "--aspect", "set", env_overrides=presets_env)
    assert run_vhd["failures"] == 0, run_vhd
    out_vhd = Path(run_vhd["jobs"][0]["output"])
    vhd_probe = probe(out_vhd)
    assert vhd_probe["width"] == 1080 and vhd_probe["height"] == 1920 and vhd_probe["codec_name"] == "h264", vhd_probe

    # Verify photo-only / video-only preflight messages
    preflight_photo_on_clip = cli.call("export", "preflight", "--preset", "print-8x10", env_overrides=presets_env)
    assert preflight_photo_on_clip["blockedCount"] == 1
    assert "exports photos only" in preflight_photo_on_clip["items"][0]["error"], preflight_photo_on_clip

    # 10. Mixed batch: --photo-preset + --video-preset on 1 still + 1 video
    cli.call("media", "select", landscape_jpg, clip, env_overrides=presets_env)
    mixed_dry = cli.call(
        "export", "batch", root / "mixed-dry", "--scope", "selection",
        "--photo-preset", "web-2048", "--video-preset", "youtube-1080p", "--dry-run",
        env_overrides=presets_env,
    )
    assert len(mixed_dry["jobs"]) == 2 and mixed_dry["skipped"] == [], mixed_dry
    assert {Path(j["output"]).suffix for j in mixed_dry["jobs"]} == {".jpg", ".mp4"}, mixed_dry

    mixed_run = cli.call(
        "export", "batch", root / "mixed-out", "--scope", "selection",
        "--photo-preset", "web-2048", "--video-preset", "youtube-1080p",
        env_overrides=presets_env,
    )
    assert mixed_run["failures"] == 0 and len(mixed_run["jobs"]) == 2 and mixed_run["skipped"] == [], mixed_run
    assert all(j["status"] == "done" for j in mixed_run["jobs"]), mixed_run
    assert {Path(j["output"]).suffix for j in mixed_run["jobs"]} == {".jpg", ".mp4"}, mixed_run

    # Partial mixed batch: only --photo-preset skips video cleanly
    photo_only_batch = cli.call(
        "export", "batch", root / "photo-only-batch", "--scope", "selection",
        "--photo-preset", "web-2048", "--dry-run",
        env_overrides=presets_env,
    )
    assert len(photo_only_batch["jobs"]) == 1 and photo_only_batch["skipped"] == [str(clip)], photo_only_batch
    cli.call("export", "batch", root / "bad-mix", "--scope", "selection",
             "--photo-preset", "youtube-1080p", expected=("E_USAGE", 2), env_overrides=presets_env)
    cli.call("export", "batch", root / "bad-mix", "--scope", "selection",
             "--video-preset", "print-4x6", expected=("E_USAGE", 2), env_overrides=presets_env)
    cli.call("export", "batch", root / "bad-mix", "--scope", "selection",
             "--photo-preset", "web-2048", "--preset", "custom", expected=("E_USAGE", 2), env_overrides=presets_env)

    # 11. User presets end-to-end: save, list, show, export run, rename, remove
    saved_user = cli.call(
        "export", "presets", "save", "My Lab Print",
        "--kind", "photo", "--base-preset", "print-4x6",
        "--dpi", "600", "--strip-gps", "--aspect", "set",
        without_workspace=True, env_overrides=presets_env,
    )
    assert saved_user["id"] == "user:my-lab-print" and saved_user["title"] == "My Lab Print", saved_user
    assert saved_user["isUserPreset"] is True and saved_user["basePreset"] == "print-4x6", saved_user
    assert saved_user["dpi"] == 600 and saved_user["location"] == "omit", saved_user

    listed_with_user = cli.call("export", "presets", "--kind", "photo", without_workspace=True, env_overrides=presets_env)
    assert any(p["id"] == "user:my-lab-print" and p["isUserPreset"] is True for p in listed_with_user), listed_with_user

    shown_user = cli.call("export", "preset", "user:my-lab-print", without_workspace=True, env_overrides=presets_env)
    assert shown_user["id"] == "user:my-lab-print" and shown_user["dpi"] == 600, shown_user

    cli.call("media", "select", landscape_jpg, env_overrides=presets_env)
    run_user = cli.call("export", "run", root / "out-user-preset", "--preset", "user:my-lab-print", env_overrides=presets_env)
    assert run_user["failures"] == 0 and len(run_user["jobs"]) == 1, run_user
    out_user = Path(run_user["jobs"][0]["output"])
    assert out_user.suffix == ".jpg" and ":" not in out_user.name, out_user.name
    assert "user-my-lab-print" in out_user.name, out_user.name

    renamed_user = cli.call("export", "presets", "rename", "user:my-lab-print", "Lab Glossy",
                            without_workspace=True, env_overrides=presets_env)
    assert renamed_user["id"] == "user:my-lab-print" and renamed_user["title"] == "Lab Glossy", renamed_user

    removed_user = cli.call("export", "presets", "remove", "Lab Glossy",
                            without_workspace=True, env_overrides=presets_env)
    assert removed_user["removed"]["id"] == "user:my-lab-print", removed_user
    listed_after_remove = cli.call("export", "presets", "--kind", "photo", without_workspace=True, env_overrides=presets_env)
    assert all(p["id"] != "user:my-lab-print" for p in listed_after_remove)

    # 12. Inspect all exported stills via ImageIO in a single pass
    out_default = Path(run_custom_still["jobs"][0]["output"])
    meta = inspect_images([out_default, out_8x10_land, out_8x10_port, out_4x6, out_with_gps, out_no_meta, out_alpha, out_email, out_heif, out_user])

    m_default = meta[str(out_default)]
    assert m_default["hasGPS"] is False and m_default.get("model") == "Lutty M1", m_default

    m_land = meta[str(out_8x10_land)]
    assert m_land["width"] == 3000 and m_land["height"] == 2400, m_land
    assert round(m_land["dpiWidth"]) == 300 and round(m_land["dpiHeight"]) == 300, m_land

    m_port = meta[str(out_8x10_port)]
    assert m_port["width"] == 2400 and m_port["height"] == 3000, m_port
    assert round(m_port["dpiWidth"]) == 300 and round(m_port["dpiHeight"]) == 300, m_port

    m_4x6 = meta[str(out_4x6)]
    assert round(m_4x6["dpiWidth"]) == 150 and round(m_4x6["dpiHeight"]) == 150, m_4x6
    assert m_4x6["hasGPS"] is False, m_4x6
    assert m_4x6.get("model") == "Lutty M1" and m_4x6.get("dateTimeOriginal") == "2026:12:05 10:30:00", m_4x6

    m_gps = meta[str(out_with_gps)]
    assert m_gps["hasGPS"] is True, m_gps

    m_no_meta = meta[str(out_no_meta)]
    assert round(m_no_meta["dpiWidth"]) == 200 and round(m_no_meta["dpiHeight"]) == 200, m_no_meta
    assert m_no_meta["hasGPS"] is False and "model" not in m_no_meta and "dateTimeOriginal" not in m_no_meta, m_no_meta

    m_alpha = meta[str(out_alpha)]
    assert m_alpha["hasAlpha"] is True and m_alpha["width"] == 64 and m_alpha["height"] == 48, m_alpha

    m_email = meta[str(out_email)]
    assert max(m_email["width"], m_email["height"]) <= 1280, m_email

    m_heif = meta[str(out_heif)]
    assert m_heif["width"] == 120 and m_heif["height"] == 80, m_heif

    m_user = meta[str(out_user)]
    assert m_user["width"] == 1800 and m_user["height"] == 1200, m_user
    assert round(m_user["dpiWidth"]) == 600 and round(m_user["dpiHeight"]) == 600, m_user
    assert m_user["hasGPS"] is False, m_user

    # 13. Stage 5 expanded CLI coverage: error paths, export quick, preview, split, automation, sets, mixed user batch, corrupt/v2 store
    sets_env = {**presets_env, "LUTTY_EXPORT_SETS_DIR": str(root / "export-sets")}

    # export presets save error paths
    cli.call("export", "presets", "save", "Bad Proto", "--kind", "photo", "--base-preset", "prototype",
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Chain", "--kind", "photo", "--base-preset", "user:something",
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad GPS", "--kind", "photo", "--base-preset", "web-2048",
             "--strip-gps", "--location", "include",
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Strip Setting", "--kind", "photo", "--base-preset", "web-2048",
             "--settings", '{"stripGPS":"true"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Meta Setting", "--kind", "photo", "--base-preset", "web-2048",
             "--settings", '{"includeMetadata":"false"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad HDR Space", "--kind", "photo", "--base-preset", "hdr-heif",
             "--settings", '{"colorSpace":"srgb"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "presets", "save", "Bad Print 16", "--kind", "photo", "--base-preset", "print-4x6",
             "--settings", '{"bitDepth":"16"}',
             without_workspace=True, expected=("E_USAGE", 2), env_overrides=sets_env)

    # prototype rejects photo flags
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    cli.call("export", "plan", root / "proto-bad-dpi", "--preset", "prototype", "--dpi", "300",
             expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "plan", root / "proto-bad-meta", "--preset", "prototype", "--metadata", "omit",
             expected=("E_USAGE", 2), env_overrides=sets_env)
    cli.call("export", "plan", root / "proto-bad-gps", "--preset", "prototype", "--strip-gps",
             expected=("E_USAGE", 2), env_overrides=sets_env)

    # export plan returns merged typed settings (matching export quick --dry-run)
    merged_plan = cli.call("export", "plan", root / "plan-merged", "--preset", "web-2048",
                           "--dpi", "150", "--metadata", "omit", "--strip-gps", env_overrides=sets_env)
    assert merged_plan["settings"].get("dpi") == 150, merged_plan["settings"]
    assert merged_plan["settings"].get("includeMetadata") == "false", merged_plan["settings"]
    assert merged_plan["settings"].get("stripGPS") == "true", merged_plan["settings"]

    # Create fresh photo, video, and poster-frame user presets for quick, preview, sets, and mixed batch
    user_photo = cli.call(
        "export", "presets", "save", "Client Web 150",
        "--kind", "photo", "--base-preset", "web-2048",
        "--dpi", "150", "--metadata", "omit", "--strip-gps",
        without_workspace=True, env_overrides=sets_env,
    )
    user_video = cli.call(
        "export", "presets", "save", "Client ProRes",
        "--kind", "video", "--base-preset", "custom-video",
        "--settings", '{"codec":"prores-422"}', "--strip-gps",
        without_workspace=True, env_overrides=sets_env,
    )
    assert user_video["video"] == ["mov"] and user_video["container"] == "mov", user_video

    user_poster = cli.call(
        "export", "presets", "save", "Poster PNG Half",
        "--kind", "video", "--base-preset", "poster-frame",
        "--settings", '{"format":"png","time":0.5}',
        without_workspace=True, env_overrides=sets_env,
    )
    assert user_poster["video"] == ["png"] and user_poster["container"] == "png", user_poster

    user_portrait_print = cli.call(
        "export", "presets", "save", "Portrait 4x6",
        "--kind", "photo", "--base-preset", "print-4x6",
        "--settings", '{"orientation":"portrait"}',
        without_workspace=True, env_overrides=sets_env,
    )
    assert user_portrait_print["width"] == 1200 and user_portrait_print["height"] == 1800, user_portrait_print
    assert user_portrait_print["dimensions"]["autoOrient"] is False, user_portrait_print

    # export quick repeats --dpi / --strip-gps / --metadata omit AND user: preset
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    run_for_quick = cli.call("export", "run", root / "quick-target", "--preset", user_photo["id"],
                             "--dpi", "240", "--metadata", "omit", "--strip-gps", env_overrides=sets_env)
    assert run_for_quick["failures"] == 0, run_for_quick
    quick_dry = cli.call("export", "quick", "--dry-run", env_overrides=sets_env)
    assert quick_dry["preset"]["id"] == user_photo["id"], quick_dry
    assert quick_dry["settings"].get("dpi") == 240, quick_dry["settings"]
    quick_run = cli.call("export", "quick", env_overrides=sets_env)
    assert quick_run["failures"] == 0, quick_run
    out_quick = Path(quick_run["jobs"][0]["output"])

    # export preview --preset print-8x10 on portrait still and --preset user:<poster-preset> on video
    cli.call("media", "select", portrait_png, env_overrides=sets_env)
    prev_print = cli.call("export", "preview", root / "prev-print.png", "--preset", "print-8x10", "--aspect", "set",
                          env_overrides=sets_env)
    assert prev_print["width"] == 2400 and prev_print["height"] == 3000, prev_print
    cli.call("media", "select", clip, env_overrides=sets_env)
    prev_poster_path = root / "prev-poster.png"
    prev_poster = cli.call("export", "preview", prev_poster_path, "--preset", user_poster["id"],
                           env_overrides=sets_env)
    assert prev_poster_path.is_file() and abs((prev_poster.get("time") or 0) - 0.5) < 0.1, prev_poster

    # export split with --dpi / --metadata omit / --strip-gps
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    split_run = cli.call("export", "split", root / "out-split", "--preset", "instagram-feed", "--slides", "2",
                         "--dpi", "150", "--metadata", "omit", "--strip-gps", env_overrides=sets_env)
    assert split_run["failures"] == 0 and len(split_run["outputs"]) == 2, split_run
    out_split_0 = Path(split_run["outputs"][0])

    # automation run with --dpi / --metadata omit / --strip-gps
    wf_file = root / "simple.luttyworkflow"
    wf_file.write_text(json.dumps({
        "version": 11,
        "id": str(uuid4()),
        "name": "Export Photo Workflow",
        "steps": [{
            "id": str(uuid4()),
            "title": "Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.1},
        }],
    }), encoding="utf-8")
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    auto_run = cli.call("automation", "run", wf_file, root / "out-auto", "--scope", "selection",
                        "--preset", "web-2048", "--dpi", "180", "--metadata", "omit", "--strip-gps",
                        env_overrides=sets_env)
    assert auto_run["failures"] == 0 and len(auto_run["jobs"]) == 1, auto_run
    out_auto = Path(auto_run["jobs"][0]["output"])

    # export sets save with a user: preset and running --set + repeatable --preset with user: preset
    saved_set = cli.call("export", "sets", "save", "User Client Pack",
                         "--preset", user_photo["id"], "--preset", "instagram-feed",
                         without_workspace=True, env_overrides=sets_env)
    assert [m["preset"] for m in saved_set["members"]] == [user_photo["id"], "instagram-feed"], saved_set
    cli.call("media", "select", landscape_jpg, env_overrides=sets_env)
    set_run = cli.call("export", "run", root / "out-user-set", "--set", "User Client Pack", env_overrides=sets_env)
    assert set_run["failures"] == 0 and len(set_run["jobs"]) == 2, set_run
    assert all(":" not in Path(j["output"]).name for j in set_run["jobs"]), set_run

    multi_run = cli.call("export", "run", root / "out-multi-user",
                         "--preset", user_photo["id"], "--preset", "web-2048", env_overrides=sets_env)
    assert multi_run["failures"] == 0 and len(multi_run["jobs"]) == 2, multi_run

    # Mixed batch with --photo-preset user:... --video-preset user:... (+ --dpi/--metadata/--strip-gps)
    cli.call("media", "select", landscape_jpg, clip, env_overrides=sets_env)
    mixed_user_dry = cli.call(
        "export", "batch", root / "mixed-user-dry", "--scope", "selection",
        "--photo-preset", user_photo["id"], "--video-preset", user_video["id"],
        "--dpi", "200", "--metadata", "omit", "--strip-gps", "--dry-run",
        env_overrides=sets_env,
    )
    assert len(mixed_user_dry["jobs"]) == 2 and mixed_user_dry["skipped"] == [], mixed_user_dry
    video_job_dry = next(j for j in mixed_user_dry["jobs"] if j["file"] == str(clip))
    photo_job_dry = next(j for j in mixed_user_dry["jobs"] if j["file"] == str(landscape_jpg))
    assert "dpi" not in (video_job_dry["recipe"].get("settings") or {}), video_job_dry
    assert "includeMetadata" not in (video_job_dry["recipe"].get("settings") or {}), video_job_dry
    assert (video_job_dry["recipe"].get("settings") or {}).get("stripGPS") == "true", video_job_dry
    assert (photo_job_dry["recipe"].get("settings") or {}).get("dpi") == "200", photo_job_dry

    # Inspect quick, split, and automation exported still metadata
    extra_meta = inspect_images([out_quick, out_split_0, out_auto])
    assert round(extra_meta[str(out_quick)]["dpiWidth"]) == 240 and extra_meta[str(out_quick)]["hasGPS"] is False
    assert "model" not in extra_meta[str(out_quick)]
    assert round(extra_meta[str(out_split_0)]["dpiWidth"]) == 150 and extra_meta[str(out_split_0)]["hasGPS"] is False
    assert "model" not in extra_meta[str(out_split_0)]
    assert round(extra_meta[str(out_auto)]["dpiWidth"]) == 180 and extra_meta[str(out_auto)]["hasGPS"] is False
    assert "model" not in extra_meta[str(out_auto)]

    # E_EXPORT on corrupt JSON and v2 ExportPresets.json via both ID and display name lookup
    corrupt_path = root / "corrupt-presets.json"
    corrupt_path.write_text("{corrupt", encoding="utf-8")
    corrupt_env = {"LUTTY_EXPORT_PRESETS_PATH": str(corrupt_path)}
    cli.call("export", "preset", "user:anything", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=corrupt_env)
    cli.call("export", "preset", "My Display Name", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=corrupt_env)

    v2_path = root / "v2-presets.json"
    v2_path.write_text('{"version":2,"presets":[]}', encoding="utf-8")
    v2_env = {"LUTTY_EXPORT_PRESETS_PATH": str(v2_path)}
    cli.call("export", "preset", "user:anything", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=v2_env)
    cli.call("export", "preset", "My Display Name", without_workspace=True, expected=("E_EXPORT", 1), env_overrides=v2_env)


@scenario(name="instagram_workflow", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export", "instagram"))
def instagram_workflow(cli, root):
    import struct
    import zlib

    # 1. Presets inventory
    presets = {p["id"]: p for p in cli.call("export", "presets", without_workspace=True)}
    for pid in ("instagram-feed", "instagram-portrait", "instagram-reel", "instagram-story"):
        assert pid in presets, pid
    portrait_meta = cli.call("export", "preset", "instagram-portrait", without_workspace=True)
    assert portrait_meta["width"] == 1080 and portrait_meta["height"] == 1440
    assert portrait_meta["still"] == ["jpg"] and portrait_meta["video"] == []
    reel_meta = cli.call("export", "preset", "instagram-reel", without_workspace=True)
    assert reel_meta["width"] == 1080 and reel_meta["height"] == 1920
    assert reel_meta["still"] == [] and reel_meta["video"] == ["mp4"] and 60 in reel_meta["fps"]

    # 2. Tiny generated still + clip
    media_dir = root / "ig-media"
    media_dir.mkdir()
    still = media_dir / "still.png"
    write_png(still, 64, 86, (180, 110, 70))
    clip = media_dir / "clip.mp4"
    subprocess.run(
        ["ffmpeg", "-y", "-f", "lavfi", "-i", "color=c=0x446699:s=64x114:r=30:d=1",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", str(clip)],
        check=True, capture_output=True,
    )
    cli.call("workspace", "init")
    cli.call("media", "add", still, clip)

    # 3. export plan preflight & export preflight
    cli.call("media", "select", still)
    still_plan = cli.call("export", "plan", root / "plan-out", "--preset", "instagram-portrait")
    assert still_plan["details"][0]["plan"]["width"] == 1080
    assert still_plan["details"][0]["plan"]["height"] == 1440
    assert isinstance(still_plan["details"][0]["plan"]["preflight"], list)

    blocked_reel = cli.call("export", "preflight", "--preset", "instagram-reel")
    assert blocked_reel["blockedCount"] == 1 and blocked_reel["items"][0]["blocked"] is True
    assert blocked_reel["skipped"] == [str(still)]

    cli.call("media", "select", clip)
    blocked_portrait = cli.call("export", "preflight", "--preset", "instagram-portrait")
    assert blocked_portrait["blockedCount"] == 1 and blocked_portrait["items"][0]["blocked"] is True

    hlg_plan = cli.call("export", "plan", root / "hlg-out", "--preset", "instagram-reel",
                        "--settings", json.dumps({"dynamicRange": "hlg", "codec": "hevc-10bit"}))
    assert hlg_plan["details"][0]["plan"]["codec"] == "hevc-10bit"
    assert hlg_plan["details"][0]["plan"]["dynamicRange"] == "hlg"

    # 1s clip triggers reel-duration-short warning in export preflight
    reel_preflight = cli.call("export", "preflight", "--preset", "instagram-reel")
    assert reel_preflight["blockedCount"] == 0 and reel_preflight["warningCount"] >= 1
    codes = {n["code"] for n in reel_preflight["items"][0]["preflight"]}
    assert "reel-duration-short" in codes

    # 4. Live-state safe-zone parity: safe-zone off vs instagram-reel never alters export run, export frame, or view render
    def decoded_first_frame_rgb(video_path):
        return subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(video_path), "-vframes", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
        )

    cli.call("view", "safe-zone", "off")
    cli.call("media", "select", still)
    portrait_off = cli.call("export", "run", root / "out-portrait-off", "--preset", "instagram-portrait")
    assert portrait_off["failures"] == 0 and len(portrait_off["jobs"]) == 1
    portrait_off_path = Path(portrait_off["jobs"][0]["output"])
    portrait_info = probe(portrait_off_path)
    assert portrait_info["width"] == 1080 and portrait_info["height"] == 1440
    render_off_path = root / "view-render-off.png"
    cli.call("view", "render", render_off_path)

    cli.call("media", "select", clip)
    reel_off = cli.call("export", "run", root / "out-reel-off", "--preset", "instagram-reel")
    assert reel_off["failures"] == 0 and len(reel_off["jobs"]) == 1
    reel_off_path = Path(reel_off["jobs"][0]["output"])
    reel_info = probe(reel_off_path)
    assert reel_info["width"] == 1080 and reel_info["height"] == 1920 and reel_info["codec_name"] == "h264"
    frame_off_path = root / "export-frame-off.png"
    cli.call("export", "frame", frame_off_path, "--time", "0.2")

    cli.call("view", "safe-zone", "instagram-reel", "--grid-crop", "on")
    cli.call("media", "select", still)
    portrait_on = cli.call("export", "run", root / "out-portrait-on", "--preset", "instagram-portrait")
    assert portrait_on["failures"] == 0 and len(portrait_on["jobs"]) == 1
    portrait_on_path = Path(portrait_on["jobs"][0]["output"])
    render_on_path = root / "view-render-on.png"
    cli.call("view", "render", render_on_path)

    cli.call("media", "select", clip)
    reel_on = cli.call("export", "run", root / "out-reel-on", "--preset", "instagram-reel")
    assert reel_on["failures"] == 0 and len(reel_on["jobs"]) == 1
    reel_on_path = Path(reel_on["jobs"][0]["output"])
    frame_on_path = root / "export-frame-on.png"
    cli.call("export", "frame", frame_on_path, "--time", "0.2")

    assert portrait_off_path.read_bytes() == portrait_on_path.read_bytes(), "Still export differed with safe-zone on"
    assert render_off_path.read_bytes() == render_on_path.read_bytes(), "view render differed with safe-zone on"
    assert frame_off_path.read_bytes() == frame_on_path.read_bytes(), "export frame differed with safe-zone on"
    reel_on_info = probe(reel_on_path)
    assert reel_on_info["width"] == reel_info["width"] and reel_on_info["height"] == reel_info["height"]
    assert decoded_first_frame_rgb(reel_off_path) == decoded_first_frame_rgb(reel_on_path), "Decoded video pixels differed with safe-zone on"

    story_run = cli.call("export", "run", root / "out-story", "--preset", "instagram-story")
    assert story_run["failures"] == 0 and len(story_run["jobs"]) == 1
    story_info = probe(Path(story_run["jobs"][0]["output"]))
    assert story_info["width"] == 1080 and story_info["height"] == 1920

    # Mixed-media scope with autoFit8MB=on succeeds cleanly without rejecting video
    mixed_fit = cli.call("export", "plan", root / "out-mixed-fit", "--preset", "instagram-feed",
                         "--scope", "filtered", "--settings", json.dumps({"autoFit8MB": "on"}))
    assert len(mixed_fit["details"]) == 2

    # WhatsApp video preset caps at 30 fps and `export run --preset whatsapp --copy` copies a clip onto a named pasteboard.
    wa_meta = cli.call("export", "preset", "whatsapp", without_workspace=True)
    assert wa_meta["fps"] == [24, 25, 30], wa_meta
    from urllib.parse import unquote, urlparse

    wa_pb = f"lutty-cli-wa-copy-{uuid4().hex}"
    read_wa_pb_js = (
        "ObjC.import('AppKit');"
        f"const pb = $.NSPasteboard.pasteboardWithName($({json.dumps(wa_pb)}));"
        "const items = pb.pasteboardItems;"
        "const out = [];"
        "if (items && !items.isNil()) {"
        "  for (let i = 0; i < items.count; i++) {"
        "    const url = items.objectAtIndex(i).stringForType($.NSPasteboardTypeFileURL);"
        "    out.push((url && !url.isNil()) ? ObjC.unwrap(url) : null);"
        "  }"
        "}"
        "JSON.stringify(out);"
    )
    clear_wa_pb_js = (
        "ObjC.import('AppKit');"
        f"const pb = $.NSPasteboard.pasteboardWithName($({json.dumps(wa_pb)}));"
        "pb.clearContents;"
        "pb.releaseGlobally;"
    )
    try:
        cli.call("media", "select", clip)
        wa_copy = cli.call(
            "export", "run", root / "out-wa-copy",
            "--preset", "whatsapp",
            "--copy",
            env_overrides={"LUTTY_PASTEBOARD": wa_pb},
        )
        assert wa_copy["failures"] == 0 and wa_copy["copied"] is True, wa_copy
        wa_out = wa_copy["jobs"][0]["output"]
        assert wa_copy["copiedFiles"] == [wa_out], wa_copy
        assert probe(Path(wa_out))["codec_name"] == "h264"
        wa_pb_urls = json.loads(subprocess.check_output(["osascript", "-l", "JavaScript", "-e", read_wa_pb_js], text=True))
        assert len(wa_pb_urls) == 1 and wa_pb_urls[0] is not None, wa_pb_urls
        assert Path(unquote(urlparse(wa_pb_urls[0]).path)).resolve() == Path(wa_out).resolve(), wa_pb_urls
        assert Path(unquote(urlparse(wa_pb_urls[0]).path)).resolve() != clip.resolve(), wa_pb_urls
    finally:
        subprocess.run(["osascript", "-l", "JavaScript", "-e", clear_wa_pb_js], capture_output=True)

    # 5. Safe-zone guides: view safe-zone, view layout, text list safeZoneOverlaps, ui action, Reset UI
    cli.call("view", "safe-zone", "instagram-reel", "--grid-crop", "on")
    layout = cli.call("view", "layout")
    assert layout["safeZoneGuide"] == "instagram-reel"
    assert layout["safeZoneResolved"] == "instagram-reel"
    assert layout["safeZoneActive"] is True
    assert layout["showReelGridCrop"] is True
    assert len(layout["safeRect"]) == 4 and len(layout["excludedRects"]) == 3 and len(layout["gridCropRect"]) == 4

    # instagram-grid-crop emits both gridCropRect and squareCropRect
    cli.call("view", "safe-zone", "instagram-grid-crop")
    grid_layout = cli.call("view", "layout")
    assert grid_layout["safeZoneResolved"] == "instagram-grid-crop"
    assert len(grid_layout["gridCropRect"]) == 4 and len(grid_layout["squareCropRect"]) == 4

    cli.call("view", "safe-zone", "follow-export-preset")
    follow_reel = cli.call("view", "layout", "--preset", "instagram-reel")
    assert follow_reel["safeZoneResolved"] == "instagram-reel" and follow_reel["safeZoneActive"] is True
    follow_yt = cli.call("view", "layout", "--preset", "youtube-1080p")
    assert follow_yt["safeZoneResolved"] == "off" and follow_yt["safeZoneActive"] is False
    # Invalid --preset fails with usage error
    cli.call("view", "layout", "--preset", "not-a-preset", expected=("E_USAGE", 2))

    cli.call("view", "safe-zone", "instagram-reel")
    cli.call("text", "add", "--content", "Bottom Caption", "--x", "0.5", "--y", "0.08")
    listed = cli.call("text", "list")
    assert "bottomBar" in listed["resolved"][0].get("safeZoneOverlaps", []), listed

    ui_set = cli.call("ui", "action", "safe-zone-guide", "--value", "instagram-story")["state"]
    assert ui_set["safeZoneGuide"] == "instagram-story"
    ui_reset = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "safe-zone-guide", "value": "instagram-reel"},
        {"action": "reset-ui", "value": None},
    ]))["state"]
    assert ui_reset["safeZoneGuide"] == "off"

    cli.call("view", "layout-reset")
    layout_reset = cli.call("view", "layout")
    assert layout_reset["safeZoneGuide"] == "off" and layout_reset["safeZoneActive"] is False


@scenario(name="instagram_carousel", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export", "instagram"))
def instagram_carousel(cli, root):
    import fcntl
    import hashlib
    import struct
    import time
    import zlib

    def workspace_digest():
        return hashlib.sha256(cli.workspace.read_bytes()).hexdigest()

    media_dir = root / "carousel-media"
    media_dir.mkdir()
    wide_still = media_dir / "pano.png"
    write_png(wide_still, 192, 80, (120, 150, 190))
    land_still = media_dir / "land.png"
    write_png(land_still, 64, 36, (40, 100, 170))
    port_clip = media_dir / "port.mp4"
    subprocess.run(
        ["ffmpeg", "-y", "-f", "lavfi", "-i", "color=c=0xaa5533:s=36x64:r=30:d=1",
         "-c:v", "libx264", "-pix_fmt", "yuv420p", str(port_clip)],
        check=True, capture_output=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", wide_still, land_still, port_clip)
    cli.call("media", "select", wide_still)

    # 1. export plan with settings JSON and with --carousel-slides / --carousel-align
    plan_json = cli.call(
        "export", "plan", root / "plan-split-json",
        "--preset", "instagram-feed",
        "--settings", json.dumps({"carouselSlides": "3", "carouselAlign": "0"}),
    )
    assert plan_json["carouselSplit"]["slideCount"] == 3
    assert plan_json["carouselSplit"]["stripWidth"] == 3240
    assert plan_json["carouselSplit"]["stripHeight"] == 1350
    assert len(plan_json["carouselSplit"]["outputs"]) == 3
    assert Path(plan_json["outputs"][0]).name.startswith("01_")
    assert Path(plan_json["outputs"][2]).name.startswith("03_")

    plan_flags = cli.call(
        "export", "plan", root / "plan-split-flags",
        "--preset", "instagram-feed",
        "--carousel-slides", "3",
        "--carousel-align", "-0.5",
    )
    assert plan_flags["carouselSplit"]["slideCount"] == 3
    assert abs(plan_flags["carouselSplit"]["alignment"] - (-0.5)) < 1e-6

    # 2. export split --dry-run (zero workspace mutation)
    before_split_dry = workspace_digest()
    split_dry = cli.call(
        "export", "split", root / "split-dry",
        "--preset", "instagram-feed",
        "--slides", "3",
        "--align", "0",
        "--dry-run",
    )
    assert workspace_digest() == before_split_dry, "export split --dry-run mutated workspace"
    assert not (root / "split-dry").exists()
    assert split_dry["carouselSplit"]["slideCount"] == 3
    assert len(split_dry["outputs"]) == 3

    # 3. export split on wide still (4:5 3 slides + 3:4 2 slides)
    split_feed = cli.call(
        "export", "split", root / "split-feed",
        "--preset", "instagram-feed",
        "--slides", "3",
    )
    assert split_feed["failures"] == 0
    assert len(split_feed["outputs"]) == 3
    for out in split_feed["outputs"]:
        p = Path(out)
        assert p.is_file(), out
        info = probe(p)
        assert info["width"] == 1080 and info["height"] == 1350, info

    split_portrait = cli.call(
        "export", "split", root / "split-portrait",
        "--preset", "instagram-portrait",
        "--slides", "2",
    )
    assert split_portrait["failures"] == 0
    assert len(split_portrait["outputs"]) == 2
    for out in split_portrait["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1440, info

    # 4. export preview with --carousel-slides 3 verifies 3240×1350 unified strip
    preview_strip = root / "strip-preview.png"
    prev = cli.call("export", "preview", preview_strip, "--preset", "instagram-feed", "--carousel-slides", "3")
    assert prev["width"] == 3240 and prev["height"] == 1350, prev
    assert probe(preview_strip)["width"] == 3240 and probe(preview_strip)["height"] == 1350

    # 5. export carousel --dry-run (zero mutation) & live export carousel on mixed still + clip
    cli.call("media", "select", land_still, port_clip)
    before_carousel_dry = workspace_digest()
    carousel_dry = cli.call(
        "export", "carousel", root / "carousel-dry",
        "--scope", "selection",
        "--frame", "4:5",
        "--aspect", "keep",
        "--fill", "matte",
        "--matte-width", "0.06",
        "--matte-color", "ffffff",
        "--dry-run",
    )
    assert workspace_digest() == before_carousel_dry, "export carousel --dry-run mutated workspace"
    assert not (root / "carousel-dry").exists()
    assert carousel_dry["frame"] == "4:5" and carousel_dry["preset"] == "instagram-feed"
    assert len(carousel_dry["outputs"]) == 2
    assert Path(carousel_dry["outputs"][0]).name == "01_land.jpg"
    assert Path(carousel_dry["outputs"][1]).name == "02_port.mp4"

    carousel_4x5 = cli.call(
        "export", "carousel", root / "carousel-4x5",
        "--scope", "selection",
        "--frame", "4:5",
        "--aspect", "keep",
        "--fill", "matte",
        "--matte-width", "0.06",
        "--matte-color", "ffffff",
    )
    assert carousel_4x5["failures"] == 0 and len(carousel_4x5["outputs"]) == 2
    for out in carousel_4x5["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1350, info

    # 1:1 Square -> 1080×1080
    carousel_1x1 = cli.call(
        "export", "carousel", root / "carousel-1x1",
        "--scope", "selection",
        "--frame", "1:1",
    )
    assert carousel_1x1["failures"] == 0 and len(carousel_1x1["outputs"]) == 2
    for out in carousel_1x1["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1080, info

    # 3:4 skips video and triggers 1-item carousel-too-few warning
    carousel_3x4 = cli.call(
        "export", "carousel", root / "carousel-3x4",
        "--scope", "selection",
        "--frame", "3:4",
        "--dry-run",
    )
    assert len(carousel_3x4["outputs"]) == 1
    assert len(carousel_3x4["skipped"]) == 1
    assert any(n["code"] == "carousel-too-few" for n in carousel_3x4["preflight"])

    # 6. export batch --carousel + Automation workflow replay leaving decisions and history untouched
    workflow_file = root / "carousel-workflow.json"
    workflow_file.write_text(json.dumps({
        "version": 1,
        "id": "00000000-0000-0000-0000-000000000085",
        "name": "Carousel Exposure Boost",
        "steps": [{
            "id": "00000000-0000-0000-0000-000000000086",
            "title": "Boost Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.5},
        }],
    }))
    decisions_before = cli.call("workspace", "status")["decisions"]
    history_before = cli.call("history", "list")

    batch_carousel = cli.call(
        "export", "batch", root / "batch-carousel",
        "--scope", "selection",
        "--carousel",
        "--carousel-frame", "4:5",
        "--workflow-file", workflow_file,
    )
    assert batch_carousel["failures"] == 0 and len(batch_carousel["outputs"]) == 2
    assert batch_carousel["workflow"]["name"] == "Carousel Exposure Boost"
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before

    wf_carousel = cli.call(
        "export", "carousel", root / "wf-carousel",
        "--scope", "selection",
        "--frame", "4:5",
        "--workflow-file", workflow_file,
    )
    assert wf_carousel["failures"] == 0 and len(wf_carousel["outputs"]) == 2
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before

    # Pixel-verify that the workflow exposure boost actually brightened the exported carousel still.
    def center_luma(path, width, height):
        raw = decode_rgba_pixels(path, width, height)
        idx = ((height // 2) * width + (width // 2)) * 4
        return 0.2126 * raw[idx] + 0.7152 * raw[idx + 1] + 0.0722 * raw[idx + 2]

    base_luma = center_luma(Path(carousel_4x5["outputs"][0]), 1080, 1350)
    boosted_luma = center_luma(Path(wf_carousel["outputs"][0]), 1080, 1350)
    assert boosted_luma > base_luma + 15.0, (base_luma, boosted_luma)

    # 7. --recipe / --recipe-file non-mutating replay on export carousel
    recipe_payload = json.dumps({"picture": {"exposure": 0.6}})
    recipe_file = root / "carousel-recipe.json"
    recipe_file.write_text(recipe_payload)
    recipe_inline = cli.call(
        "export", "carousel", root / "recipe-inline-carousel",
        "--scope", "selection",
        "--frame", "4:5",
        "--recipe", recipe_payload,
    )
    assert recipe_inline["failures"] == 0 and len(recipe_inline["outputs"]) == 2
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before
    assert center_luma(Path(recipe_inline["outputs"][0]), 1080, 1350) > base_luma + 15.0

    recipe_from_file = cli.call(
        "export", "carousel", root / "recipe-file-carousel",
        "--scope", "selection",
        "--frame", "4:5",
        "--recipe-file", recipe_file,
    )
    assert recipe_from_file["failures"] == 0 and len(recipe_from_file["outputs"]) == 2
    assert cli.call("workspace", "status")["decisions"] == decisions_before
    assert cli.call("history", "list") == history_before
    assert center_luma(Path(recipe_from_file["outputs"][0]), 1080, 1350) > base_luma + 15.0

    # 8. export carousel 1:1 + autoFit8MB and explicit CLI flag precedence over --settings
    square_autofit = cli.call(
        "export", "carousel", root / "carousel-1x1-autofit",
        "--scope", "selection",
        "--frame", "1:1",
        "--fill", "matte",
        "--matte-width", "0.06",
        "--matte-color", "ffffff",
        "--settings", json.dumps({"autoFit8MB": "on", "fill": "color"}),
    )
    assert square_autofit["failures"] == 0 and len(square_autofit["outputs"]) == 2
    assert not square_autofit["skipped"], square_autofit["skipped"]
    for out in square_autofit["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1080, info
    # Verify --fill matte beat --settings '{"fill":"color"}': corner pixel must be white matte.
    sq_still_rgba = decode_rgba_pixels(Path(square_autofit["outputs"][0]), 1080, 1080)
    corner = (2 * 1080 + 2) * 4
    assert sq_still_rgba[corner] > 240 and sq_still_rgba[corner + 1] > 240 and sq_still_rgba[corner + 2] > 240, sq_still_rgba[corner:corner + 4]

    # 9. Lock-free export split --dry-run and export carousel --dry-run while holding exclusive flock on workspace.json.lock
    cli.call("media", "select", wide_still)
    lock_path = Path(str(cli.workspace) + ".lock")
    with lock_path.open("a+b") as lock_handle:
        fcntl.flock(lock_handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            locked_split = cli.call(
                "export", "split", root / "locked-split-dry",
                "--preset", "instagram-feed", "--slides", "3", "--dry-run",
            )
            assert locked_split["carouselSplit"]["slideCount"] == 3
            locked_carousel = cli.call(
                "export", "carousel", root / "locked-carousel-dry",
                "--scope", "all", "--frame", "4:5", "--dry-run",
            )
            assert len(locked_carousel["outputs"]) == 3
        finally:
            fcntl.flock(lock_handle, fcntl.LOCK_UN)

    # 10. export run --carousel-slides 3
    run_split = cli.call(
        "export", "run", root / "run-split",
        "--preset", "instagram-feed",
        "--carousel-slides", "3",
    )
    assert run_split["failures"] == 0 and len(run_split["outputs"]) == 3
    for out in run_split["outputs"]:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1350, info

    # 11. export split --enqueue + export cancel + export retry + export wait (retry stays inside DIRECTORY)
    def wait_for_worker_idle(timeout=5.0):
        wlock = Path(str(cli.workspace) + ".export-worker.lock")
        if not wlock.exists():
            return
        deadline = time.monotonic() + timeout
        while True:
            with wlock.open("r+b") as fh:
                try:
                    fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise AssertionError("export worker did not release its lock in time")
                    time.sleep(0.02)
                else:
                    fcntl.flock(fh, fcntl.LOCK_UN)
                    return

    wait_for_worker_idle()
    retry_dir = root / "split-retry-dir"
    worker_lock_path = Path(str(cli.workspace) + ".export-worker.lock")
    with worker_lock_path.open("a+b") as worker_handle:
        fcntl.flock(worker_handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            enqueued = cli.call(
                "export", "split", retry_dir,
                "--preset", "instagram-feed", "--slides", "3", "--enqueue",
            )
            job_id = enqueued["jobs"][0]["id"]
            cancelled = cli.call("export", "cancel", job_id)
            assert cancelled["status"] == "cancelled", cancelled
            assert not list(retry_dir.glob("*.jpg"))
        finally:
            fcntl.flock(worker_handle, fcntl.LOCK_UN)

    retried = cli.call("export", "retry", job_id)
    assert retried["id"] != job_id
    retried_outputs = retried["carouselSplitOutputs"]
    assert len(retried_outputs) == 3
    for out in retried_outputs:
        assert Path(out).resolve().parent == retry_dir.resolve(), out
    assert not (root / "split-retry-dir-1").exists()
    waited = cli.call("export", "wait", retried["id"])
    assert waited["status"] == "done", waited
    for out in retried_outputs:
        info = probe(Path(out))
        assert info["width"] == 1080 and info["height"] == 1350, info
    assert not (root / "split-retry-dir-1").exists()

    # 12. Validation rejections: invalid carouselSlides in export split, carouselSlides in export carousel,
    # and prototype + --carousel-slides in export plan / run / preview.
    cli.call(
        "export", "split", root / "bad-split",
        "--preset", "instagram-feed",
        "--settings", json.dumps({"carouselSlides": "9"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "carousel", root / "bad-carousel",
        "--scope", "all",
        "--settings", json.dumps({"carouselSlides": "3"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "carousel", root / "bad-autofit",
        "--scope", "all",
        "--settings", json.dumps({"autoFit8MB": "maybe"}),
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "plan", root / "bad-proto-plan",
        "--preset", "prototype",
        "--carousel-slides", "3",
        expected=("E_USAGE", 2),
    )
    cli.call(
        "export", "preview", root / "bad-proto-preview.png",
        "--preset", "prototype",
        "--carousel-slides", "3",
        expected=("E_USAGE", 2),
    )


@scenario(name="instagram_grid_cover_notes", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export", "instagram"))
def instagram_grid_cover_notes(cli, root):
    import fcntl
    import struct
    import zlib

    media_dir = root / "media"
    media_dir.mkdir()
    photo1 = media_dir / "photo1.png"
    photo2 = media_dir / "photo2.png"
    photo3 = media_dir / "photo3.png"
    write_png(photo1, 120, 150, (210, 110, 60))
    write_png(photo2, 120, 150, (60, 140, 210))
    write_png(photo3, 120, 150, (90, 190, 110))

    # Synthesize a tiny 64x114 2-second vertical H.264 clip (red 0..1s, blue 1..2s)
    reel = media_dir / "reel.mp4"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=red:s=64x114:r=15:d=1",
            "-f", "lavfi", "-i", "color=c=blue:s=64x114:r=15:d=1",
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0[v]",
            "-map", "[v]", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(reel),
        ],
        check=True,
    )

    cli.call("workspace", "init")
    cli.call("media", "add", reel, photo1, photo2, photo3)
    cli.call("media", "select", reel)

    # 1. Reel cover set / undo / redo / clear + rejections
    cover_set = cli.call("edit", "reel-cover", "--time", "1.2", "--grid-offset", "0.25")
    assert abs(cover_set["timeSeconds"] - 1.2) < 1e-6, cover_set
    assert abs(cover_set["gridOffset"] - 0.25) < 1e-6, cover_set
    assert len(cover_set["gridCropRect"]) == 4 and cover_set["cleared"] is False, cover_set

    cli.call("history", "undo")
    after_undo = cli.call("workspace", "status")
    assert (after_undo["decisions"].get(cli_path(reel)) or {}).get("reelCover") is None

    cli.call("history", "redo")
    after_redo = cli.call("workspace", "status")
    assert abs(after_redo["decisions"][cli_path(reel)]["reelCover"]["timeSeconds"] - 1.2) < 1e-6

    # Validation rejections: still photo, out-of-range offset, out-of-range time
    cli.call("edit", "reel-cover", "--time", "0.5", "--file", photo1, expected=("E_MEDIA", 1))
    cli.call("edit", "reel-cover", "--grid-offset", "2.0", expected=("E_USAGE", 2))
    cli.call("edit", "reel-cover", "--time", "99.0", expected=("E_USAGE", 2))

    # 2. Post Notes set / lock-free get / reset preservation / clear / undo
    notes_res = cli.call(
        "notes", "set",
        "--caption", "Golden hour reel #sunset #city",
        "--alt-text", "Vertical street view at dusk",
    )
    assert notes_res["caption"] == "Golden hour reel #sunset #city"
    assert notes_res["altText"] == "Vertical street view at dusk"
    assert notes_res["isEmpty"] is False
    assert notes_res["metrics"]["hashtagCount"] == 2

    # Lock-free `notes get` succeeds while workspace.json.lock is held exclusively
    lock_file = Path(str(cli.workspace) + ".lock")
    with open(lock_file, "a+b") as lock_handle:
        fcntl.flock(lock_handle.fileno(), fcntl.LOCK_EX)
        try:
            locked_notes = cli.call("notes", "get")
        finally:
            fcntl.flock(lock_handle.fileno(), fcntl.LOCK_UN)
    assert locked_notes["caption"] == notes_res["caption"]
    assert locked_notes["altText"] == notes_res["altText"]

    # Visual `edit reset` clears reelCover AND preserves postNotes!
    cli.call("picture", "set", '{"exposure": 0.4}')
    cli.call("edit", "reset")
    after_reset_status = cli.call("workspace", "status")
    assert (after_reset_status["decisions"].get(cli_path(reel)) or {}).get("reelCover") is None, after_reset_status
    after_reset = cli.call("notes", "get")
    assert after_reset["caption"] == "Golden hour reel #sunset #city"

    # Re-set reelCover for export test
    cli.call("edit", "reel-cover", "--time", "1.2", "--grid-offset", "0.0")

    # 3. Export Reel with --export-cover and --write-caption
    reel_out = root / "reel-export"
    exp = cli.call(
        "export", "run", reel_out,
        "--preset", "instagram-reel",
        "--export-cover",
        "--write-caption",
    )
    assert exp["failures"] == 0, exp
    cover_path = Path(exp["coverOutput"])
    assert cover_path.is_file() and cover_path.name.endswith("__cover.jpg"), exp
    cover_probe = json.loads(subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "json", str(cover_path)],
        text=True,
    ))
    assert cover_probe["streams"][0]["width"] == 1080 and cover_probe["streams"][0]["height"] == 1920, cover_probe
    # Pixel parity check: compare --export-cover JPEG against `export frame --time 1.2`
    frame_ref = root / "reel-frame-1.2.png"
    cli.call("export", "frame", frame_ref, "--time", "1.2")
    def avg_rgb(img_path):
        raw = subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(img_path), "-vf", "scale=32:57", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
        )
        n = len(raw) // 3
        return (sum(raw[0::3]) / n, sum(raw[1::3]) / n, sum(raw[2::3]) / n)
    cover_rgb = avg_rgb(cover_path)
    frame_rgb = avg_rgb(frame_ref)
    assert cover_rgb[2] > cover_rgb[0] + 40, f"Expected blue cover at 1.2s, got {cover_rgb}"
    assert all(abs(a - b) <= 12 for a, b in zip(cover_rgb, frame_rgb)), (cover_rgb, frame_rgb)

    sidecar_path = Path(exp["captionSidecar"])
    assert sidecar_path.is_file(), exp
    sidecar_text = sidecar_path.read_text(encoding="utf-8")
    assert "Golden hour reel #sunset #city" in sidecar_text and "Alt text: Vertical street view at dusk" in sidecar_text

    # A stalled cover must leave the already published Reel available to the caller.
    stalled_dir = root / "cover-stalled"
    stalled = cli.call(
        "export", "run", stalled_dir, "--preset", "instagram-reel", "--export-cover",
        env_overrides={"LUTTY_TEST_EXPORT_STALL_MODE": "cover-hang"},
        expected=("E_EXPORT", 1), return_envelope=True,
    )
    assert "tried twice" in stalled["error"]["message"], stalled
    assert len(stalled["result"]["outputs"]) == 1, stalled
    assert Path(stalled["result"]["outputs"][0]).stat().st_size > 0, stalled
    assert not list(stalled_dir.glob("*__cover.jpg")) and not list(stalled_dir.glob(".lutty-*")), stalled
    assert cover_path.is_file(), "An unrelated cover was removed"

    # Reject --export-cover / --write-caption with --enqueue, and --export-cover on still photos
    cli.call("export", "run", root / "bad-enqueue", "--preset", "instagram-reel", "--export-cover", "--enqueue", expected=("E_USAGE", 2))
    cli.call("export", "run", root / "bad-caption-enqueue", "--preset", "instagram-reel", "--write-caption", "--enqueue", expected=("E_USAGE", 2))
    cli.call("media", "select", photo1)
    cli.call("export", "run", root / "bad-still-cover", "--preset", "instagram-feed", "--export-cover", expected=("E_EXPORT", 1))

    # Empty notes write no sidecar
    empty_out = root / "empty-notes-export"
    empty_exp = cli.call("export", "run", empty_out, "--preset", "instagram-feed", "--write-caption")
    assert empty_exp["failures"] == 0 and "captionSidecar" not in empty_exp
    assert not list(empty_out.glob("*.txt"))

    # Whitespace-only notes round-trip through CLI without stale state (#1)
    ws_set = cli.call("notes", "set", "--file", photo3, "--caption", "   ")
    assert ws_set["caption"] == "   " and ws_set["isEmpty"] is True, ws_set
    ws_get = cli.call("notes", "get", "--file", photo3)
    assert ws_get["caption"] == "   " and ws_get["isEmpty"] is True, ws_get
    cli.call("notes", "clear", "--file", photo3)
    assert cli.call("notes", "get", "--file", photo3)["caption"] == ""

    # 4. Carousel export, export split, export batch, and multi-output deduplication with --write-caption
    cli.call("notes", "set", "--file", photo1, "--caption", "Carousel story #set", "--alt-text", "First slide")
    cli.call("notes", "set", "--file", photo2, "--alt-text", "Second slide")

    # Multi-output preset (high-def-image: TIFF + JPEG) writes only ONE .txt sidecar (#8)
    cli.call("media", "select", photo1)
    hdi_out = root / "hdi-export"
    hdi = cli.call("export", "run", hdi_out, "--preset", "high-def-image", "--write-caption")
    assert hdi["failures"] == 0, hdi
    hdi_txts = list(hdi_out.glob("*.txt"))
    assert len(hdi_txts) == 1, hdi_txts

    # `export split --write-caption` writes caption.txt in split directory (and rejects --enqueue)
    cli.call("export", "split", root / "bad-split-enqueue", "--slides", "2", "--write-caption", "--enqueue", expected=("E_USAGE", 2))
    split_out = root / "split-export"
    split_res = cli.call("export", "split", split_out, "--slides", "2", "--write-caption")
    assert split_res["failures"] == 0, split_res
    split_sidecar = Path(split_res["captionSidecar"])
    assert split_sidecar.is_file() and split_sidecar.name == "caption.txt"
    assert "Carousel story #set" in split_sidecar.read_text(encoding="utf-8")

    # `export batch --write-caption` writes sidecars for non-empty items (and rejects --enqueue)
    cli.call("media", "select", photo1, photo2, photo3)
    cli.call("export", "batch", root / "bad-batch-enqueue", "--scope", "selection", "--preset", "instagram-feed", "--write-caption", "--enqueue", expected=("E_USAGE", 2))
    batch_out = root / "batch-export"
    batch_res = cli.call("export", "batch", batch_out, "--scope", "selection", "--preset", "instagram-feed", "--write-caption")
    assert batch_res["failures"] == 0, batch_res
    assert len(batch_res["captionSidecars"]) == 2, batch_res

    carousel_out = root / "carousel-export"
    car = cli.call("export", "carousel", carousel_out, "--scope", "selection", "--write-caption")
    assert car["failures"] == 0, car
    car_sidecar = Path(car["captionSidecar"])
    assert car_sidecar.is_file() and car_sidecar.name == "caption.txt"
    car_text = car_sidecar.read_text(encoding="utf-8")
    assert "Carousel story #set" in car_text and "Slide 1: First slide" in car_text and "Slide 2: Second slide" in car_text

    # `debug info` must NOT leak raw postNotes text
    debug_out = root / "debug-info.json"
    cli.call("debug", "info", debug_out)
    debug_raw = debug_out.read_text(encoding="utf-8")
    assert "Carousel story #set" not in debug_raw
    assert "Golden hour reel #sunset #city" not in debug_raw
    assert "Vertical street view at dusk" not in debug_raw

    # `edit reel-cover` after timeline trim rejects --time past trimmed editedDuration (#11)
    cli.call("media", "select", reel)
    trim_split = cli.call("timeline", "split", "1.0")
    cli.call("timeline", "delete", trim_split["segments"][1]["id"])
    cli.call("edit", "reel-cover", "--time", "1.5", expected=("E_USAGE", 2))
    trimmed_cover = cli.call("edit", "reel-cover", "--time", "0.6")
    assert abs(trimmed_cover["timeSeconds"] - 0.6) < 1e-6

    # `workspace relink` migrates postNotes + profileGridOrder and rejects colliding postNotes
    photo_relink = media_dir / "photo1-relinked.png"
    write_png(photo_relink, 120, 150, (210, 110, 60))
    photo_collide = media_dir / "photo-collide.png"
    write_png(photo_collide, 120, 150, (210, 110, 60))
    ws_path = Path(cli.workspace)
    ws_data = json.loads(ws_path.read_text(encoding="utf-8"))
    ws_data["state"]["profileGridOrder"] = {"__session__": [cli_path(photo1), cli_path(photo2)]}
    ws_data["state"].setdefault("postNotes", {})[cli_path(photo_collide)] = {"caption": "Existing notes", "altText": ""}
    ws_path.write_text(json.dumps(ws_data), encoding="utf-8")
    # Collision check: photo_collide is outside workspace.files but has postNotes -> relink must fail
    cli.call("workspace", "relink", photo1, photo_collide, expected=("E_MEDIA", 1))
    # Valid relink photo1 -> photo_relink migrates postNotes and profileGridOrder
    cli.call("workspace", "relink", photo1, photo_relink)
    relinked_notes = cli.call("notes", "get", "--file", photo_relink)
    assert relinked_notes["caption"] == "Carousel story #set"
    ws_after_relink = json.loads(ws_path.read_text(encoding="utf-8"))
    assert cli_path(photo_relink) in ws_after_relink["state"]["profileGridOrder"]["__session__"]
    assert cli_path(photo1) not in ws_after_relink["state"]["profileGridOrder"]["__session__"]

    # `notes clear` + `history undo`
    cli.call("notes", "clear", "--file", photo_relink)
    assert cli.call("notes", "get", "--file", photo_relink)["isEmpty"] is True
    cli.call("history", "undo")
    assert cli.call("notes", "get", "--file", photo_relink)["caption"] == "Carousel story #set"

    # Re-select 3 photos for Profile Grid test below
    cli.call("media", "select", photo_relink, photo2, photo3)

    # Clear reel cover cleanly
    cleared = cli.call("edit", "reel-cover", "--file", reel, "--clear")
    assert cleared["cleared"] is True

    # 5. Profile Grid view preview / layout / ui action / layout-reset
    cli.call("view", "preview", "multi", "--style", "profile-grid", "--grid-aspect", "4:5")
    layout = cli.call("view", "layout", "--width", "900", "--height", "700")
    assert layout["multiStyle"] == "profileGrid", layout
    assert layout["profileGridAspect"] == "4:5", layout
    assert layout["profileGridColumns"] == 3, layout
    assert len(layout["profileGridCells"]) == 3, layout
    assert len(layout["profileGridFiles"]) == 3, layout

    ui_on = cli.call("ui", "action", "profile-grid", "--value", "3:4")
    assert ui_on["state"]["multiStyle"] == "profileGrid" and ui_on["state"]["profileGridAspect"] == "3:4"
    ui_off = cli.call("ui", "action", "profile-grid", "--value", "off")
    assert ui_off["state"]["multiStyle"] == "compare"

    cli.call("view", "layout-reset")
    reset_layout = cli.call("view", "layout", "--width", "900", "--height", "700")
    assert reset_layout["multiStyle"] == "compare" and reset_layout["profileGridAspect"] == "3:4"

    # 6. Settings CLI round-trip for export.photosAlbum and export.copyCaptionAfterExport
    settings_dir = root / "settings"
    settings_env = {**os.environ, "LUTTY_SETTINGS_DIR": str(settings_dir)}

    def run_settings(*args):
        proc = subprocess.run(
            [str(cli.binary), "--json", *args],
            capture_output=True, text=True, check=True, env=settings_env,
        )
        payload = json.loads(proc.stdout)
        assert payload["ok"] is True, payload
        return payload["result"]

    assert run_settings("settings", "get", "export.photosAlbum")["value"] is None
    assert run_settings("settings", "get", "export.copyCaptionAfterExport")["value"] is False
    run_settings("settings", "set", "export.photosAlbum", "Lutty Exports")
    run_settings("settings", "set", "export.copyCaptionAfterExport", "true")
    assert run_settings("settings", "get", "export.photosAlbum")["value"] == "Lutty Exports"
    assert run_settings("settings", "get", "export.copyCaptionAfterExport")["value"] is True
    run_settings("settings", "reset", "export.photosAlbum")
    run_settings("settings", "reset", "export.copyCaptionAfterExport")
    assert run_settings("settings", "get", "export.photosAlbum")["value"] is None
    assert run_settings("settings", "get", "export.copyCaptionAfterExport")["value"] is False


@scenario(name="bundled_examples", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffprobe=True, tags=("samples",))
def bundled_examples(cli, root):
    cli.call("workspace", "init")
    folder = SAMPLES / "Extra"
    listing = cli.call("media", "open", folder)
    assert {item["name"] for item in listing["items"]} == {
        "Lavender-Rec709.mp4", "Lavender-SLog3-Cine-Derived.mp4", "Lavender-Stereo-Demo.mp4",
        "Pacific-Arena-Cove-Stereo.mp4", "Sony-RX100V-Flower.ARW",
    }
    clip = folder / "Pacific-Arena-Cove-Stereo.mp4"
    cli.call("media", "select", clip)
    waveform = cli.call("audio", "waveform", "--bins", 64)
    assert waveform["channelCount"] == 2 and len(waveform["left"]) == len(waveform["right"]) == 64
    assert max(waveform["left"]) > 0.05 and max(abs(l - r) for l, r in zip(waveform["left"], waveform["right"])) > 0.03
    derived = folder / "Lavender-SLog3-Cine-Derived.mp4"
    cli.call("media", "select", derived)
    assert cli.call("grade", "show")["input"] == "slog3Cine"
    assert "10" in probe(derived)["pix_fmt"]
    result = cli.call("transport", "scrub", 0.75, root / "lavender.png")
    assert abs(result["time"] - 0.75) < 0.1
    cli.call("media", "select", folder / "Sony-RX100V-Flower.ARW")
    preview = root / "flower.jpg"
    cli.call("look", "compare", "normalized", preview)
    assert probe(preview)["width"] >= 4000


@scenario(name="export_inspect", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export",))
def export_inspect(cli, root):
    """An exported file is compared with what it was meant to be, so lost sound, a cut-off file and a silence nobody
    asked for are found, and a pause that was asked for is not."""
    def ffmpeg(*args):
        subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, args)], check=True, timeout=20)

    def checks(report, severity):
        return [item["check"] for item in report["findings"] if item["severity"] == severity]

    cli.call("workspace", "init")
    clip = root / "flash-and-tone.mp4"
    ffmpeg("-f", "lavfi", "-i", "testsrc2=s=160x90:r=25:d=4,drawbox=c=white:t=fill:enable='between(t,2,2.08)'",
           "-f", "lavfi", "-i", "sine=frequency=450:sample_rate=48000:duration=4",
           "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", clip)
    cli.call("media", "add", clip)
    cli.call("grade", "auto", "off")

    # The export's own check is saved with the job, and a full scan of the untouched file agrees.
    [job] = cli.call("export", "run", root / "plain", "--preset", "custom")["jobs"]
    [saved] = job["deliveries"]
    assert saved["report"]["mode"] == "quick" and saved["report"]["outcome"] == "passed", saved
    [good] = cli.call("export", "inspect", job["id"], "--full")["files"]
    assert good["output"] == job["output"]
    assert good["report"]["outcome"] == "passed" and not good["changedSinceExport"], good
    assert str(root) not in json.dumps(good["report"])

    # Another file in its place gets no benefit from that pass.
    output = Path(job["output"])
    original = root / "original.mp4"
    shutil.copy(output, original)
    ffmpeg("-i", original, "-an", "-c", "copy", output)
    [silent] = cli.call("export", "inspect", job["id"])["files"]
    assert silent["changedSinceExport"] and silent["report"]["outcome"] == "failed", silent
    assert "stream-inventory" in checks(silent["report"], "failure"), silent

    # A file that stops part-way.
    cut = root / "cut.mp4"
    cut.write_bytes(original.read_bytes()[: original.stat().st_size * 6 // 10])
    assert cli.call("export", "inspect", cut, without_workspace=True)["outcome"] == "failed"

    # A silence nobody asked for is a warning with its time.
    ffmpeg("-i", original, "-af", "volume=0:enable='between(t,1,2.5)'", "-c:v", "copy", "-c:a", "aac", output)
    [dropped] = cli.call("export", "inspect", job["id"], "--full")["files"]
    [gap] = [item for item in dropped["report"]["findings"] if item["check"] == "silent-interval"]
    assert dropped["report"]["outcome"] == "warnings" and gap["severity"] == "warning", dropped
    assert abs(gap["range"]["start"] - 1) < 0.15 and abs(gap["range"]["end"] - 2.5) < 0.15, gap

    # A scan that is stopped is never a pass.
    stopped = cli.call("export", "inspect", original, "--full", "--seconds", 0, without_workspace=True)
    assert stopped["outcome"] == "cancelled", stopped

    # A pause left in the edit is meant.
    middle = cli.call("timeline", "split", 1)["splitID"]
    cli.call("timeline", "split", 2.5)
    cli.call("timeline", "delete", middle, "--keep-gap")
    [paused] = cli.call("export", "run", root / "pause", "--preset", "custom")["jobs"]
    [meant] = cli.call("export", "inspect", paused["id"], "--full")["files"]
    assert meant["report"]["outcome"] == "passed", meant

    # Sound that goes on after the picture ends is how the clip is, not a fault in its export.
    outro = root / "outro.mov"
    ffmpeg("-f", "lavfi", "-i", "testsrc2=s=160x90:r=25:d=1", "-f", "lavfi", "-i", "sine=duration=3",
           "-c:v", "prores_ks", "-profile:v", "4444", "-c:a", "pcm_s16le", outro)
    cli.call("media", "add", outro)
    cli.call("media", "select", outro)
    [longer] = cli.call("export", "run", root / "outro", "--preset", "custom")["jobs"]
    assert longer["deliveries"][0]["report"]["outcome"] == "passed", longer
    # A format that Lutty reads but doesn't write is played through as well.
    assert "decode" not in checks(cli.call("export", "inspect", outro, "--full", without_workspace=True), "failure")

    # GIF and WebP files are also checked for opening, size and frame count.
    sample_gif = root / "sample.gif"
    ffmpeg("-f", "lavfi", "-i", "testsrc2=s=32x32:r=5:d=0.4", sample_gif)
    gif_report = cli.call("export", "inspect", sample_gif, without_workspace=True)
    assert gif_report["outcome"] == "passed", gif_report
    bad_gif = root / "bad.gif"
    bad_gif.write_bytes(b"GIF89a\x00")
    assert cli.call("export", "inspect", bad_gif, without_workspace=True)["outcome"] == "failed"
    sample_webp = root / "sample.webp"
    sample_webp.write_bytes(base64.b64decode("UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA="))
    webp_report = cli.call("export", "inspect", sample_webp, without_workspace=True)
    assert webp_report["outcome"] == "passed", webp_report


@scenario(name="export_course", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("export", "transcript"))
def export_course(cli, root):
    """Course clip export: first export, safe replacement, media.toml preservation, ownership refusal, and rollback on failure."""
    import re
    import tomllib

    clip = root / "course-source.mp4"
    # Tiny 64x36 4.0 s clip: blue 0..2 s, orange 2..4 s, with voiced tone and middle silence.
    subprocess.run(
        [
            "ffmpeg", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "color=c=#224466:s=64x36:r=24:d=2.0",
            "-f", "lavfi", "-i", "color=c=#cc6622:s=64x36:r=24:d=2.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.5",
            "-f", "lavfi", "-i", "anullsrc=channel_layout=mono:sample_rate=48000:duration=1.5",
            "-f", "lavfi", "-i", "sine=frequency=520:sample_rate=48000:duration=1.0",
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0[v];[2:a][3:a][4:a]concat=n=3:v=0:a=1[a]",
            "-map", "[v]", "-map", "[a]",
            "-c:v", "libx264", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "96k",
            "-metadata", "creation_time=2020-01-02T03:04:05Z",
            "-shortest", str(clip),
        ],
        check=True,
        timeout=30,
    )
    source_digest = digest(clip)

    fixture = root / "course-transcript.json"
    fixture.write_text(json.dumps({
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
    env_overrides = {"LUTTY_TRANSCRIPT_FIXTURE": str(fixture)}

    cli.call("workspace", "init")
    cli.call("media", "add", clip)
    cli.call("media", "select", clip)

    # 1. Validation before exporting anything (ts-builder rules, trailing newlines, and missing transcript).
    uncreated_dir = root / "not-created-yet"
    cli.call("export", "course", uncreated_dir, "--id", "123bad", "--title", "Valid", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "../escape", "--title", "Valid", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "demo-join\n", "--title", "Valid", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "demo-join", "--title", "   ", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "demo-join", "--title", "Valid", "--kind", "bogus", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "demo-join", "--title", "Valid", "--alt", "  ", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "demo-join", "--title", "Valid", "--lang", "123", expected=("E_USAGE", 2))
    cli.call("export", "course", uncreated_dir, "--id", "demo-join", "--title", "Valid", "--lang", "en-GB\n", expected=("E_USAGE", 2))
    no_transcript = cli.call(
        "export", "course", uncreated_dir,
        "--id", "demo-join", "--title", "Join two tables",
        env_overrides=env_overrides,
        expected=("E_OPERATION", 1),
    )
    assert "transcript analyze" in no_transcript, no_transcript
    assert not uncreated_dir.exists(), "failed pre-checks must not create the destination folder"

    # Transcribe, apply an imported custom look (whose name must not leak into MP4 metadata), and cut a filler.
    secret_look = root / "SecretClientLook.cube"
    secret_look.write_text(
        "TITLE \"SecretClientLook\"\n"
        "LUT_3D_SIZE 2\n"
        "0.0 0.0 0.0\n"
        "1.0 0.0 0.0\n"
        "0.0 1.0 0.0\n"
        "1.0 1.0 0.0\n"
        "0.0 0.0 1.0\n"
        "1.0 0.0 1.0\n"
        "0.0 1.0 1.0\n"
        "1.0 1.0 1.0\n",
        encoding="utf-8",
    )
    cli.call("look", "import", secret_look)
    cli.call("look", "select", secret_look)
    cli.call("transcript", "analyze", env_overrides=env_overrides)
    cli.call("timeline", "split", "0.5")
    cut_segment = cli.call("timeline", "split", "0.875")["segments"][1]
    cli.call("timeline", "delete", cut_segment["id"])

    # 2. First export into a folder with an existing media.toml containing comments, CRLF endings,
    # another entry with arrays, multi-line strings, script, and [[media.voices]], plus a different-files entry.
    media_dir = root / "courseware" / "unit01-sql" / "learner" / "module01-joins" / "clips"
    media_dir.mkdir(parents=True)
    media_toml = media_dir / "media.toml"
    existing_prefix = (
        "# Course media catalogue — keep this comment\r\n"
        "\r\n"
        "[[media]]\r\n"
        'id = "existing-clip" # inline comment\r\n'
        'kind = "screencast"\r\n'
        'title = "Keep this entry untouched"\r\n'
        'script = "script-owned.md"\r\n'
        'alt = """Multi-line\r\n'
        '[[media]] not a header\r\n'
        '"""\r\n'
        'review-manifests = [\r\n'
        '  "review/a.json",\r\n'
        '  "review/b.json",\r\n'
        ']\r\n'
        'poster = "existing-clip.png"\r\n'
        "minutes = 1.5\r\n"
        "[[media.voices]]\r\n"
        'name = "Alice"\r\n'
        'file = "alice-owned.mp4"\r\n'
        'captions = "alice-owned.vtt"\r\n'
        "\r\n"
        "[[media]]\r\n"
        'id = "m-grain"\r\n'
        'kind = "animation"\r\n'
        'title = "Name the grain"\r\n'
        'file = "grain.webm"\r\n'
        'captions = "grain.en.vtt"\r\n'
        'transcript = "grain.md"\r\n'
        'poster = "grain.png"\r\n'
        "minutes = 0.5\r\n"
    )
    media_toml.write_bytes(existing_prefix.encode("utf-8"))

    workspace_before = digest(cli.workspace)
    first = cli.call(
        "export", "course", media_dir,
        "--id", "demo-join",
        "--title", "Join two tables",
        "--kind", "demo",
        "--lang", "en-GB",
        "--poster", "0.4",
        "--alt", "Demonstrate joining two tables",
        env_overrides=env_overrides,
    )
    assert digest(cli.workspace) == workspace_before, "export course must not mutate the workspace"
    assert first["id"] == "demo-join" and first["kind"] == "demo" and first["lang"] == "en-GB", first
    assert first["replaced"] is False, first
    assert first["lessonLine"] == "![Demonstrate joining two tables](clips/demo-join.mp4){media=demo-join}", first

    video_path = media_dir / "demo-join.mp4"
    vtt_path = media_dir / "demo-join.vtt"
    md_path = media_dir / "demo-join.md"
    poster_path = media_dir / "demo-join.png"
    expected_files = {
        "video": str(video_path),
        "captions": str(vtt_path),
        "transcript": str(md_path),
        "poster": str(poster_path),
        "mediaToml": str(media_toml),
    }
    assert first["files"] == expected_files, first
    assert first["outputs"] == [
        str(video_path), str(vtt_path), str(md_path), str(poster_path), str(media_toml)
    ], first
    assert sorted(p.name for p in media_dir.iterdir()) == [
        "demo-join.md", "demo-join.mp4", "demo-join.png", "demo-join.vtt", "media.toml",
    ]

    # Verify exported video, poster, captions, transcript, and privacy (no date, look name, source name, GPS or serial).
    movie_info = ffprobe_movie(video_path)
    video_streams = [s for s in movie_info["streams"] if s.get("codec_type") == "video"]
    assert len(video_streams) == 1 and video_streams[0]["codec_name"] == "h264", movie_info
    exported_duration = float(movie_info["format"]["duration"])
    assert abs(exported_duration - 3.625) < 0.25, exported_duration
    format_tags = {k.lower(): str(v) for k, v in movie_info["format"].get("tags", {}).items()}
    assert not any("location" in k or "serial" in k or "gps" in k for k in format_tags), format_tags
    mp4_bytes = video_path.read_bytes()
    assert b"SecretClientLook" not in mp4_bytes, "imported look name must not appear in exported MP4"
    assert b"course-source" not in mp4_bytes, "source clip name must not appear in exported MP4"
    assert b"2020-01-02" not in mp4_bytes and "2020-01-02" not in json.dumps(movie_info), format_tags
    assert "date" not in format_tags and "description" not in format_tags and "comment" not in format_tags, format_tags

    assert image_size(poster_path) == {"width": 64, "height": 36}
    poster_meta = inspect_still_metadata([poster_path])[str(poster_path)]
    assert not poster_meta["hasGPS"] and "model" not in poster_meta, poster_meta
    first_poster_digest = digest(poster_path)

    vtt_text = vtt_path.read_text(encoding="utf-8")
    assert vtt_text.startswith("WEBVTT\n\n"), vtt_text
    assert "um" not in vtt_text and "Open the file." in vtt_text and "Then save it." in vtt_text, vtt_text
    cue_ends = re.findall(r"-->\s+(\d{2}):(\d{2}):(\d{2}\.\d{3})", vtt_text)
    assert cue_ends, vtt_text
    last_cue_end = max(int(h) * 3600 + int(m) * 60 + float(s) for h, m, s in cue_ends)
    md_text = md_path.read_text(encoding="utf-8")
    assert md_text.startswith("# Join two tables\n\n"), md_text
    assert "course-source" not in md_text, md_text
    assert "Open the file." in md_text and "Then save it." in md_text and "um" not in md_text, md_text

    # Verify media.toml kept existing comments, arrays, voices, and entries byte-for-byte, kept CRLF, and passes ts-builder rules.
    toml_raw = media_toml.read_bytes()
    assert toml_raw.startswith(existing_prefix.encode("utf-8")), toml_raw
    assert b"\r\n" in toml_raw and b"\n" not in toml_raw.replace(b"\r\n", b""), toml_raw
    catalogue = tomllib.loads(toml_raw.decode("utf-8"))
    assert list(catalogue.keys()) == ["media"] and len(catalogue["media"]) == 3, catalogue
    assert catalogue["media"][0]["id"] == "existing-clip" and catalogue["media"][1]["id"] == "m-grain", catalogue
    entry = catalogue["media"][2]
    assert entry["id"] == "demo-join" and entry["kind"] == "demo" and entry["title"] == "Join two tables", entry
    assert entry["file"] == "demo-join.mp4" and entry["captions"] == "demo-join.vtt", entry
    assert entry["transcript"] == "demo-join.md" and entry["poster"] == "demo-join.png", entry
    assert entry["lang"] == "en-GB", entry
    assert entry["minutes"] > 0 and entry["minutes"] * 60 >= last_cue_end, (entry, last_cue_end)

    # 3. Second export with the same id replaces files in place, keeping unmanaged fields, comments, and other entries.
    with_unmanaged = toml_raw.decode("utf-8") + '# Keep my note\r\nalt = "Author custom field"\r\n'
    media_toml.write_bytes(with_unmanaged.encode("utf-8"))

    second = cli.call(
        "export", "course", media_dir,
        "--id", "demo-join",
        "--title", "Join two tables (updated)",
        "--kind", "screencast",
        "--poster", "2.5",
        "--alt", "Updated join demo",
        env_overrides=env_overrides,
    )
    assert second["replaced"] is True, second
    assert second["lessonLine"] == "![Updated join demo](clips/demo-join.mp4){media=demo-join}", second
    assert sorted(p.name for p in media_dir.iterdir()) == [
        "demo-join.md", "demo-join.mp4", "demo-join.png", "demo-join.vtt", "media.toml",
    ]
    assert digest(poster_path) != first_poster_digest, "poster at 2.5 s (orange) must differ from 0.4 s (blue)"
    assert md_path.read_text(encoding="utf-8").startswith("# Join two tables (updated)\n\n")

    replaced_raw = media_toml.read_bytes()
    assert replaced_raw.startswith(existing_prefix.encode("utf-8")), replaced_raw
    assert b"# Keep my note\r\n" in replaced_raw, replaced_raw
    assert b'alt = "Author custom field"\r\n' in replaced_raw, replaced_raw
    assert b'lang = "en-GB"\r\n' in replaced_raw, replaced_raw
    assert b"\n" not in replaced_raw.replace(b"\r\n", b""), replaced_raw
    replaced_catalogue = tomllib.loads(replaced_raw.decode("utf-8"))
    assert len(replaced_catalogue["media"]) == 3, replaced_catalogue
    updated_entry = replaced_catalogue["media"][2]
    assert updated_entry["title"] == "Join two tables (updated)" and updated_entry["kind"] == "screencast", updated_entry
    assert updated_entry["alt"] == "Author custom field" and updated_entry["lang"] == "en-GB", updated_entry

    # 4. Refusal for entries with other files, voices-owned files (case-insensitively), unowned files, source file, and unsafe media.toml.
    toml_before_refusal = digest(media_toml)
    cli.call(
        "export", "course", media_dir,
        "--id", "m-grain", "--title", "Must not hijack m-grain",
        env_overrides=env_overrides,
        expected=("E_EXISTS", 1),
    )
    assert digest(media_toml) == toml_before_refusal and not (media_dir / "m-grain.mp4").exists()

    # Refuses overwriting a voice or script file belonging to another entry, even with different letter case.
    cli.call(
        "export", "course", media_dir,
        "--id", "Alice-Owned", "--title", "Must not overwrite voice file",
        env_overrides=env_overrides,
        expected=("E_EXISTS", 1),
    )
    cli.call(
        "export", "course", media_dir,
        "--id", "Script-Owned", "--title", "Must not overwrite script file",
        env_overrides=env_overrides,
        expected=("E_EXISTS", 1),
    )
    assert digest(media_toml) == toml_before_refusal
    assert not (media_dir / "Alice-Owned.mp4").exists() and not (media_dir / "Script-Owned.md").exists()

    stranger = media_dir / "stranger.mp4"
    stranger.write_bytes(b"hand-made video")
    stranger_digest = digest(stranger)
    refused_unowned = cli.call(
        "export", "course", media_dir,
        "--id", "stranger", "--title", "Should not overwrite",
        env_overrides=env_overrides,
        expected=("E_EXISTS", 1),
    )
    assert "stranger.mp4" in refused_unowned, refused_unowned
    assert digest(stranger) == stranger_digest and digest(media_toml) == toml_before_refusal
    assert not (media_dir / "stranger.vtt").exists()
    assert not (media_dir / "stranger.md").exists()
    assert not (media_dir / "stranger.png").exists()
    stranger.unlink()

    # Never overwrite the source file being edited.
    cli.call(
        "export", "course", root,
        "--id", "course-source", "--title", "Must not clobber source",
        env_overrides=env_overrides,
        expected=("E_EXPORT", 1),
    )
    assert digest(clip) == source_digest

    # Never modify a media.toml that cannot be parsed safely.
    bad_dir = root / "bad-toml-media"
    bad_dir.mkdir()
    bad_toml = bad_dir / "media.toml"
    bad_toml.write_text('[[media]]\nid = "unclosed\n', encoding="utf-8")
    bad_digest = digest(bad_toml)
    cli.call(
        "export", "course", bad_dir,
        "--id", "demo-join", "--title", "Should fail safely",
        env_overrides=env_overrides,
        expected=("E_EXPORT", 1),
    )
    assert digest(bad_toml) == bad_digest
    assert sorted(p.name for p in bad_dir.iterdir()) == ["media.toml"]

    # 5. A failed re-export leaves every file of the old clip and media.toml intact.
    snapshot_before_failure = {
        path.name: digest(path)
        for path in (video_path, vtt_path, md_path, poster_path, media_toml)
    }

    # Muting the clip's sound must be refused before export and leave the old set intact.
    cli.call("audio", "set", '{"muted":true}')
    muted_msg = cli.call(
        "export", "course", media_dir,
        "--id", "demo-join", "--title", "Should fail when muted",
        env_overrides=env_overrides,
        expected=("E_OPERATION", 1),
    )
    assert "muted" in muted_msg or "removed" in muted_msg, muted_msg
    for path in (video_path, vtt_path, md_path, poster_path, media_toml):
        assert digest(path) == snapshot_before_failure[path.name], f"{path.name} changed after muted export"
    cli.call("history", "undo")

    # Mute all shots so no transcribed words can be heard; export must fail and keep the old set untouched.
    cli.call("timeline", "speed", "0", "1", "--pitch", "mute")
    cli.call("timeline", "speed", "1", "1", "--pitch", "mute")
    cli.call(
        "export", "course", media_dir,
        "--id", "demo-join", "--title", "Should fail on muted clip",
        env_overrides=env_overrides,
        expected=("E_OPERATION", 1),
    )
    for path in (video_path, vtt_path, md_path, poster_path, media_toml):
        assert digest(path) == snapshot_before_failure[path.name], f"{path.name} changed after failed export"
    cli.call("history", "undo")
    cli.call("history", "undo")

    # A corrupt clip selected with --file also fails cleanly without touching the existing set or leaving staging dirs.
    broken = root / "broken.mp4"
    broken.write_bytes(b"not a valid movie")
    cli.call("media", "add", broken)
    cli.call(
        "export", "course", media_dir,
        "--id", "demo-join", "--title", "Should fail on broken clip",
        "--file", broken,
        env_overrides=env_overrides,
        expected=("E_OPERATION", 1),
    )
    for path in (video_path, vtt_path, md_path, poster_path, media_toml):
        assert digest(path) == snapshot_before_failure[path.name], f"{path.name} changed after broken-clip failure"
    assert sorted(p.name for p in media_dir.iterdir()) == [
        "demo-join.md", "demo-join.mp4", "demo-join.png", "demo-join.vtt", "media.toml",
    ]
    assert digest(clip) == source_digest
