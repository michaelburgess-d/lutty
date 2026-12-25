"""Media library, concurrency, analyse-on-open, places, versions, missing, culling, and layout scenarios."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from .fixtures import tiny_png, write_jpeg_with_camera, write_jpeg_with_exif, write_jpeg_with_gps, write_png, write_rated_photo
from .harness import CHART, PHOTO, ROOT, SAMPLES, WARM, cli_path, digest, scenario
from .test_storage import hold_lock


@scenario(name="media", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("media",))
def media(cli, root):
    cli.call("workspace", "init")
    folder = root / "footage with spaces"
    folder.mkdir()
    clip = shutil.copy(CHART, folder / "a.mp4")
    photo = shutil.copy(PHOTO, folder / "b.ARW")
    bins = [folder / part for part in ("sub", ".hidden", "Lutty Export", "export", "export-batch")]
    for path in bins:
        path.mkdir()
        shutil.copy(CHART, path / "skip.mp4")
    assert cli.call("media", "open", folder)["count"] == 2
    view = cli.call("media", "open", folder, "--recursive")
    assert [p["name"] for p in view["items"]] == ["a.mp4", "b.ARW", "skip.mp4"], view
    assert cli.call("media", "list", "--kind", "still", "--search", "B.")["count"] == 1
    assert cli.call("media", "filter", "--kind", "still")["count"] == 1
    assert cli.call("media", "move", "next")["current"] == str(photo)
    cli.call("media", "filter", "--kind", "all", "--sort", "name")
    assert cli.call("media", "select", clip, "--extend")["current"] == str(clip)
    assert set(cli.call("workspace", "status")["selected"]) == {str(clip), str(photo)}
    assert cli.call("media", "info")["duration"] == 4
    cli.call("media", "drop", CHART, WARM)
    assert cli.call("media", "info")["dropped"]
    assert cli.call("grade", "show")["look"] == str(WARM)
    assert cli.call("grade", "show")["input"] == "slog3Cine"
    assert cli.call("media", "add", CHART)["count"] == 4
    Path(photo).unlink()
    assert cli.call("media", "info", photo)["missing"]


@scenario(name="concurrent", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("media", "concurrency"))
def concurrent(cli, root):
    cli.call("workspace", "init")
    cases = [root / f"{index}.png" for index in range(8)]
    for idx, case in enumerate(cases):
        tiny_png(case, rgb=(40 + idx * 20, 100, 160))
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda path: cli.call("media", "add", path), cases))
    assert cli.call("media", "list")["count"] == len(cases)


@scenario(name="analyse_on_open", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("media",))
def analyse_on_open(cli, root):
    cli.call("workspace", "init")
    # Rejects --analyze without an open folder.
    cli.call("workspace", "defaults", "--analyze", "on", expected=("E_USAGE", 2))

    folder = root / "analyse-folder"
    folder.mkdir()
    still_a = folder / "a.png"
    still_b = folder / "b.png"
    write_png(still_a, 64, 36, (180, 90, 50))
    write_png(still_b, 64, 36, (40, 120, 200))

    # With Analyse on Open off (default), media open omits the analysis payload.
    first_off = cli.call("media", "open", folder)
    assert "analysis" not in first_off, first_off

    # Turn Analyse on Open on for this folder (and reject invalid --analyze values).
    cli.call("workspace", "defaults", "--analyze", "maybe", expected=("E_USAGE", 2))
    defaults = cli.call("workspace", "defaults", "--analyze", "on")
    assert defaults.get("analyzeOnOpen") is True, defaults
    assert cli.call("workspace", "defaults").get("analyzeOnOpen") is True

    # Opening the folder runs local analysis (metadata + cull + moments on videos) without creating edits/history.
    first_on = cli.call("media", "open", folder)
    analysis1 = first_on["analysis"]
    assert analysis1["totalFiles"] == 2, analysis1
    assert analysis1["newlyAnalyzedCount"] == 4, analysis1
    assert analysis1["cachedCount"] == 0, analysis1
    assert analysis1["failedCount"] == 0 and not analysis1["cancelled"], analysis1
    steps1 = {step["step"]: step for step in analysis1["steps"]}
    assert steps1["metadata"]["status"] == "completed", steps1
    assert steps1["cull"]["status"] == "completed", steps1
    assert steps1["moments"]["status"] == "skipped-cached" and steps1["moments"]["totalCount"] == 0, steps1

    status = cli.call("workspace", "status")
    assert status["decisions"] == {}, status
    assert status.get("history") in (None, []), status
    for path in (str(still_a), str(still_b)):
        assert "analyzeOnOpen" not in status["inheritedDefaults"][path], status["inheritedDefaults"][path]

    # Reopening the folder hits cache with zero new decoding work.
    second_on = cli.call("media", "open", folder)
    analysis2 = second_on["analysis"]
    assert analysis2["totalFiles"] == 2, analysis2
    assert analysis2["cachedCount"] == 4, analysis2
    assert analysis2["newlyAnalyzedCount"] == 0, analysis2
    steps2 = {step["step"]: step for step in analysis2["steps"]}
    assert steps2["metadata"]["status"] == "skipped-cached", steps2
    assert steps2["cull"]["status"] == "skipped-cached", steps2

    # Adding a new file inside the watched/open folder analyses only that new file.
    still_c = folder / "c.png"
    write_png(still_c, 64, 36, (90, 200, 110))
    added = cli.call("media", "add", still_c)
    analysis_add = added["analysis"]
    assert analysis_add["totalFiles"] == 1, analysis_add
    assert analysis_add["newlyAnalyzedCount"] == 2, analysis_add
    assert analysis_add["cachedCount"] == 0, analysis_add
    status_after_add = cli.call("workspace", "status")
    assert "analyzeOnOpen" not in status_after_add["inheritedDefaults"][str(still_c)]

    # Adding a file outside the open folder omits the analysis payload.
    outside_dir = root / "outside-folder"
    outside_dir.mkdir()
    outside_still = outside_dir / "outside.png"
    write_png(outside_still, 64, 36, (120, 120, 120))
    added_outside = cli.call("media", "add", outside_still)
    assert "analysis" not in added_outside, added_outside

    # Dropping a new file inside the open folder analyses only that newly dropped file.
    still_d = folder / "d.png"
    write_png(still_d, 64, 36, (210, 160, 70))
    dropped_file = cli.call("media", "drop", still_d)
    analysis_drop_file = dropped_file["analysis"]
    assert analysis_drop_file["totalFiles"] == 1, analysis_drop_file
    assert analysis_drop_file["newlyAnalyzedCount"] == 2, analysis_drop_file
    assert analysis_drop_file["cachedCount"] == 0, analysis_drop_file

    # Re-dropping the already-open folder still runs analysis across the folder (hitting cache cleanly).
    dropped_folder = cli.call("media", "drop", folder)
    analysis_drop_folder = dropped_folder["analysis"]
    assert analysis_drop_folder["totalFiles"] == 4, analysis_drop_folder
    assert analysis_drop_folder["cachedCount"] == 8, analysis_drop_folder
    assert analysis_drop_folder["newlyAnalyzedCount"] == 0, analysis_drop_folder
    steps_drop = {step["step"]: step for step in analysis_drop_folder["steps"]}
    assert steps_drop["metadata"]["status"] == "skipped-cached", steps_drop
    assert steps_drop["cull"]["status"] == "skipped-cached", steps_drop

    # Opening recursively discovers and analyses nested subfolder files while reusing top-level cache.
    nested = folder / "nested"
    nested.mkdir()
    still_sub = nested / "sub.png"
    write_png(still_sub, 64, 36, (60, 180, 190))
    opened_recursive = cli.call("media", "open", folder, "--recursive")
    analysis_rec = opened_recursive["analysis"]
    assert analysis_rec["totalFiles"] == 5, analysis_rec
    assert analysis_rec["cachedCount"] == 8, analysis_rec
    assert analysis_rec["newlyAnalyzedCount"] == 2, analysis_rec
    assert analysis_rec["failedCount"] == 0 and not analysis_rec["cancelled"], analysis_rec

    # Turning Analyse on Open off removes the setting and omits analysis on reopen.
    defaults_off = cli.call("workspace", "defaults", "--analyze", "off")
    assert "analyzeOnOpen" not in defaults_off, defaults_off
    reopened_off = cli.call("media", "open", folder)
    assert "analysis" not in reopened_off, reopened_off


@scenario(name="media_places", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("media",))
def media_places(cli, root):
    places_help = subprocess.run([cli.binary, "media", "places", "--help"], capture_output=True, text=True, timeout=30)
    assert places_help.returncode == 0 and places_help.stdout.strip() == "media places [--resolve] [--clear]", places_help.stdout
    list_help = subprocess.run([cli.binary, "media", "list", "--help"], capture_output=True, text=True, timeout=30)
    assert list_help.returncode == 0 and "[--group day|event|place|camera|orientation]" in list_help.stdout, list_help.stdout

    folder = root / "places"
    folder.mkdir()
    sd_a = folder / "01-sd-a.jpg"
    sd_b = folder / "02-sd-b.jpg"
    la = folder / "03-la.jpg"
    unlocated = folder / "04-unlocated.jpg"
    write_jpeg_with_gps(sd_a, 32.71512, -117.16114)
    write_jpeg_with_gps(sd_b, 32.71601, -117.16201)
    write_jpeg_with_gps(la, 34.05223, -118.24368)
    write_jpeg_with_gps(unlocated)

    cli.call("workspace", "init")
    cli.call("media", "open", folder)
    lock_path = Path(str(cli.workspace) + ".lock")
    lock_path.unlink(missing_ok=True)
    before = digest(cli.workspace)

    fixture_path = root / "places-fixture.json"
    request_log_path = root / "places-requests.jsonl"
    env_overrides = {
        "LUTTY_PLACES_RESOLVER_FIXTURE": str(fixture_path),
        "LUTTY_PLACES_REQUEST_LOG": str(request_log_path),
    }

    plain = cli.call("media", "places", env_overrides=env_overrides)
    assert not lock_path.exists()
    assert digest(cli.workspace) == before
    assert not request_log_path.exists()
    assert not (root / "analysis").exists()
    assert plain["requestsAttempted"] == 0 and plain["savedCount"] == 0 and plain["unlocatedCount"] == 1, plain
    assert len(plain["places"]) == 2, plain
    cluster_keys = [place["key"] for place in plain["places"]]
    assert cluster_keys == ["32.716,-117.162", "34.052,-118.244"], plain
    assert [place["count"] for place in plain["places"]] == [2, 1], plain
    assert [place["name"] for place in plain["places"]] == ["32.72° N, 117.16° W", "34.05° N, 118.24° W"], plain
    assert all(place["savedName"] is None for place in plain["places"]), plain
    assert set(plain["places"][0]["items"]) == {str(sd_a), str(sd_b)}, plain
    assert plain["places"][1]["items"] == [str(la)], plain

    cli.call("media", "places", "--resolve", expected=("E_PLACES", 1), env_overrides=env_overrides)
    fixture_path.write_text("{not-json")
    cli.call("media", "places", "--resolve", expected=("E_PLACES", 1), env_overrides=env_overrides)
    assert digest(cli.workspace) == before and not request_log_path.exists()

    fixture_path.write_text(json.dumps({
        cluster_keys[0]: {"locality": "San Diego"},
        cluster_keys[1]: "Los Angeles",
    }))

    grouped_before = cli.call("media", "list", "--group", "place", env_overrides=env_overrides)
    assert not request_log_path.exists()
    assert digest(cli.workspace) == before
    assert [group["title"] for group in grouped_before["groups"]] == [
        "32.72° N, 117.16° W", "34.05° N, 118.24° W", "No location",
    ], grouped_before
    assert [group["count"] for group in grouped_before["groups"]] == [2, 1, 1], grouped_before
    assert grouped_before["groups"][0]["key"] == cluster_keys[0]
    assert grouped_before["groups"][1]["key"] == cluster_keys[1]
    assert "key" not in grouped_before["groups"][2]
    assert [item["path"] for item in grouped_before["groups"][2]["items"]] == [str(unlocated)]

    info_before = cli.call("media", "info", sd_a, env_overrides=env_overrides)
    assert not request_log_path.exists()
    assert abs(info_before["latitude"] - 32.71512) < 1e-5
    assert abs(info_before["longitude"] - (-117.16114)) < 1e-5
    assert "place" not in info_before, info_before

    lock_path.unlink(missing_ok=True)
    cli.call("media", "places", "--resolve", "--clear", expected=("E_USAGE", 2), env_overrides=env_overrides)
    assert not lock_path.exists()
    assert digest(cli.workspace) == before
    assert not request_log_path.exists()

    resolved = cli.call("media", "places", "--resolve", env_overrides=env_overrides)
    assert resolved["requestsAttempted"] == 2 and resolved["savedCount"] == 2 and resolved["unlocatedCount"] == 1, resolved
    assert [place["savedName"] for place in resolved["places"]] == ["San Diego", "Los Angeles"], resolved
    assert [place["name"] for place in resolved["places"]] == ["San Diego", "Los Angeles"], resolved

    raw_log = request_log_path.read_text()
    log_lines = [line for line in raw_log.splitlines() if line.strip()]
    assert len(log_lines) == 2, log_lines
    logged = [json.loads(line) for line in log_lines]
    for entry in logged:
        assert set(entry.keys()) == {"key", "latitude", "longitude"}, entry
        assert entry["key"] == f"{entry['latitude']:.3f},{entry['longitude']:.3f}", entry
    assert [entry["key"] for entry in logged] == cluster_keys, logged
    for forbidden in ("32.71512", "-117.16114", "32.71601", "-117.16201", "34.05223", "-118.24368",
                      sd_a.name, sd_b.name, la.name, unlocated.name, str(folder)):
        assert forbidden not in raw_log, (forbidden, raw_log)

    after_first_resolve = digest(cli.workspace)
    resolved_again = cli.call("media", "places", "--resolve", env_overrides=env_overrides)
    assert resolved_again["requestsAttempted"] == 0 and resolved_again["savedCount"] == 2, resolved_again
    assert [place["savedName"] for place in resolved_again["places"]] == ["San Diego", "Los Angeles"], resolved_again
    assert digest(cli.workspace) == after_first_resolve
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    grouped_after = cli.call("media", "list", "--group", "place", env_overrides=env_overrides)
    assert [group["title"] for group in grouped_after["groups"]] == ["San Diego", "Los Angeles", "No location"], grouped_after
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    located_groups = cli.call("media", "list", "--group", "place", "--has-location", env_overrides=env_overrides)
    assert [group["title"] for group in located_groups["groups"]] == ["San Diego", "Los Angeles"], located_groups
    assert located_groups["count"] == 3, located_groups
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    by_place = cli.call("media", "list", "--search", "San Diego", env_overrides=env_overrides)
    assert [item["path"] for item in by_place["items"]] == [str(sd_a), str(sd_b)], by_place
    by_coord = cli.call("media", "list", "--search", "32.72", env_overrides=env_overrides)
    assert by_coord["items"] == [] and by_coord["count"] == 0, by_coord
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    assert cli.call("media", "info", sd_a, env_overrides=env_overrides)["place"] == "San Diego"
    assert cli.call("media", "info", sd_b, env_overrides=env_overrides)["place"] == "San Diego"
    assert cli.call("media", "info", la, env_overrides=env_overrides)["place"] == "Los Angeles"
    assert "place" not in cli.call("media", "info", unlocated, env_overrides=env_overrides)
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    cleared = cli.call("media", "places", "--clear", env_overrides=env_overrides)
    assert cleared["requestsAttempted"] == 0 and cleared["savedCount"] == 0 and cleared["clearedCount"] == 2, cleared
    assert all(place["savedName"] is None for place in cleared["places"]), cleared
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    after_clear = digest(cli.workspace)
    cleared_again = cli.call("media", "places", "--clear", env_overrides=env_overrides)
    assert cleared_again["requestsAttempted"] == 0 and cleared_again["savedCount"] == 0 and cleared_again["clearedCount"] == 0, cleared_again
    assert digest(cli.workspace) == after_clear
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2

    plain_after_clear = cli.call("media", "places", env_overrides=env_overrides)
    assert plain_after_clear["requestsAttempted"] == 0 and plain_after_clear["savedCount"] == 0, plain_after_clear
    assert [place["name"] for place in plain_after_clear["places"]] == ["32.72° N, 117.16° W", "34.05° N, 118.24° W"]
    assert all(place["savedName"] is None for place in plain_after_clear["places"])
    assert "place" not in cli.call("media", "info", sd_a, env_overrides=env_overrides)
    assert len([line for line in request_log_path.read_text().splitlines() if line.strip()]) == 2


@scenario(name="media_versions", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("media",))
def media_versions(cli, root):
    help_out = subprocess.run([cli.binary, "media", "versions", "--help"], capture_output=True, text=True, timeout=30)
    assert help_out.returncode == 0
    assert "--confirm" in help_out.stdout and "--reject-duplicates" in help_out.stdout and "--record-trim-moments" in help_out.stdout, help_out.stdout

    folder = root / "versions-shoot"
    folder.mkdir()
    keeper = folder / "01-keeper.mov"
    dup = folder / "02-duplicate.mov"
    trim = folder / "03-trim.mov"
    short_clip = folder / "04-too-short.mov"

    common_meta = [
        "-metadata", "date=2026-01-23T12:00:00-08:00",
        "-metadata", "make=Example",
        "-metadata", "model=CamPro",
    ]
    audio_expr = (
        "0.04+0.65*(exp(-pow((t-0.45)/0.08,2))+0.85*exp(-pow((t-1.25)/0.06,2))"
        "+exp(-pow((t-1.80)/0.10,2))+0.8*exp(-pow((t-2.45)/0.07,2)))"
        "*(sin(2*PI*330*t)+0.5*sin(2*PI*660*t))"
    )

    def gen_clip(dst, start, dur, meta):
        video_filter = f"color=c=black:s=64x36:r=30:d={dur},geq=r='mod(round((T+{start})*60)+20,255)':g='mod(round((3.0-(T+{start}))*60)+40,255)':b='mod(round((T+{start})*90)+10,255)'"
        expr = audio_expr.replace("t-", f"(t+{start})-").replace("*t", f"*(t+{start})")
        subprocess.run([
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", video_filter,
            "-f", "lavfi", "-i", f"aevalsrc='{expr}':s=48000:d={dur}",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
            *meta, str(dst),
        ], check=True, timeout=60)

    gen_clip(keeper, 0.0, 3.0, common_meta)
    gen_clip(dup, 0.0, 3.0, common_meta)
    gen_clip(trim, 1.0, 1.5, common_meta)
    gen_clip(short_clip, 0.0, 0.5, [
        "-metadata", "date=2026-01-23T12:05:00-08:00",
        "-metadata", "make=Example",
        "-metadata", "model=CamPro",
    ])
    # Make keeper strictly earlier in filesystem creation/mtime order if equal duration tie-breaks.
    os.utime(keeper, (1700000000, 1700000000))
    os.utime(dup, (1700000100, 1700000100))

    cli.call("workspace", "init")
    cli.call("media", "open", folder)

    # Lock-free metadata-only listing writes zero bytes to workspace/lock/cache.
    cache_dir = root / "isolated-cache"
    env_cache = {"LUTTY_ANALYSIS_CACHE_DIR": str(cache_dir)}
    lock_path = Path(str(cli.workspace) + ".lock")
    lock_path.unlink(missing_ok=True)
    ws_before = digest(cli.workspace)

    meta_only = cli.call("media", "versions", env_overrides=env_cache)
    assert len(meta_only["stacks"]) == 1, meta_only
    assert meta_only["stacks"][0]["evidence"] == "metadata-only"
    assert not lock_path.exists() and digest(cli.workspace) == ws_before
    assert not cache_dir.exists()

    # Lock-free --confirm confirms both duplicate and trim with range, still zero writes.
    confirmed = cli.call("media", "versions", "--confirm", env_overrides=env_cache)
    assert not lock_path.exists() and digest(cli.workspace) == ws_before
    assert not cache_dir.exists()
    stack = confirmed["stacks"][0]
    by_name = {Path(m["file"]).name: m for m in stack["members"]}
    assert by_name["02-duplicate.mov"]["relation"] == "duplicate", stack
    assert by_name["03-trim.mov"]["relation"] == "trim", stack
    rng = by_name["03-trim.mov"]["range"]
    assert abs(rng["start"] - 1.0) <= 0.25 and abs(rng["end"] - 2.5) <= 0.25, rng

    # Mutual exclusion check.
    cli.call("media", "versions", "--reject-duplicates", "--record-trim-moments",
             expected=("E_USAGE", 2), env_overrides=env_cache)

    # --reject-duplicates --dry-run does not mutate workspace.
    dry_reject = cli.call("media", "versions", "--reject-duplicates", "--dry-run", env_overrides=env_cache)
    assert dry_reject["dryRun"] is True and dry_reject["changedCount"] == 1, dry_reject
    assert digest(cli.workspace) == ws_before

    # --reject-duplicates mutates marks and records undoable media-scope history.
    applied_reject = cli.call("media", "versions", "--reject-duplicates", env_overrides=env_cache)
    assert applied_reject["dryRun"] is False and applied_reject["changedCount"] == 1, applied_reject
    listed_rejects = cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)
    assert [Path(item["path"]).name for item in listed_rejects["items"]] == ["02-duplicate.mov"], listed_rejects
    undone_mark = cli.call("history", "undo", "--scope", "media", env_overrides=env_cache)
    assert undone_mark["edits"][0]["command"] == "media versions", undone_mark
    assert cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)["count"] == 0
    cli.call("history", "redo", env_overrides=env_cache)
    assert cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)["count"] == 1

    # --record-trim-moments --dry-run does not mutate; live call commits .trim moment + deduplicates + undoes cleanly.
    ws_before_trim = digest(cli.workspace)
    dry_trim = cli.call("media", "versions", "--record-trim-moments", "--dry-run", env_overrides=env_cache)
    assert dry_trim["dryRun"] is True and dry_trim["addedMomentsCount"] == 1, dry_trim
    assert digest(cli.workspace) == ws_before_trim

    applied_trim = cli.call("media", "versions", "--record-trim-moments", env_overrides=env_cache)
    assert applied_trim["addedMomentsCount"] == 1, applied_trim
    moments = cli.call("media", "moments", "list", "--file", str(keeper), env_overrides=env_cache)["moments"]
    assert len(moments) == 1 and moments[0]["origin"] == "trim" and moments[0]["reasons"] == ["trim"], moments
    # Second call deduplicates cleanly.
    repeat_trim = cli.call("media", "versions", "--record-trim-moments", env_overrides=env_cache)
    assert repeat_trim["addedMomentsCount"] == 0, repeat_trim
    undone_trim = cli.call("history", "undo", "--scope", "timeline", env_overrides=env_cache)
    assert undone_trim["edits"][0]["command"] == "media versions", undone_trim
    assert cli.call("media", "moments", "list", "--file", str(keeper), env_overrides=env_cache)["moments"] == []

    # media list --flag too-short and --flag duplicate (including combined filters and lock-free accidental).
    too_short_items = cli.call("media", "list", "--flag", "too-short", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in too_short_items] == ["04-too-short.mov"], too_short_items
    dup_items = cli.call("media", "list", "--flag", "duplicate", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in dup_items] == ["02-duplicate.mov"], dup_items

    # Combined filters (`--mark reject --flag duplicate` and `--search ... --flag duplicate`) must still see the keeper.
    dup_rejected = cli.call("media", "list", "--mark", "reject", "--flag", "duplicate", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in dup_rejected] == ["02-duplicate.mov"], dup_rejected
    dup_searched = cli.call("media", "list", "--search", "duplicate", "--flag", "duplicate", env_overrides=env_cache)["items"]
    assert [Path(i["path"]).name for i in dup_searched] == ["02-duplicate.mov"], dup_searched

    # --reject-duplicates respects existing non-reject marks unless --overwrite is passed.
    cli.call("media", "select", str(dup), env_overrides=env_cache)
    cli.call("media", "mark", "pick", env_overrides=env_cache)
    no_overwrite = cli.call("media", "versions", "--reject-duplicates", env_overrides=env_cache)
    assert no_overwrite["changedCount"] == 0, no_overwrite
    assert cli.call("media", "list", "--mark", "pick", env_overrides=env_cache)["count"] == 1
    with_overwrite = cli.call("media", "versions", "--reject-duplicates", "--overwrite", env_overrides=env_cache)
    assert with_overwrite["changedCount"] == 1 and with_overwrite["overwrite"] is True, with_overwrite
    assert [Path(i["path"]).name for i in cli.call("media", "list", "--mark", "reject", env_overrides=env_cache)["items"]] == ["02-duplicate.mov"]

    # Lock-free `media list --flag accidental` runs without taking workspace.json.lock.
    lock_path.unlink(missing_ok=True)
    ws_before_accidental = digest(cli.workspace)
    accidental = cli.call("media", "list", "--flag", "accidental", env_overrides=env_cache)
    assert isinstance(accidental["items"], list)
    assert not lock_path.exists() and digest(cli.workspace) == ws_before_accidental

    # Scripts/probes/media_versions.py inspection script runs cleanly against the folder.
    script_out = subprocess.run(
        [sys.executable, str(ROOT / "Scripts" / "probes" / "media_versions.py"), "--cli", str(cli.binary), str(folder)],
        capture_output=True, text=True, timeout=60, env={**os.environ, **env_cache},
    )
    assert script_out.returncode == 0, script_out.stderr
    assert "01-keeper.mov" in script_out.stdout and "03-trim.mov" in script_out.stdout, script_out.stdout


@scenario(name="media_missing", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("media",))
def media_missing(cli, root):
    media_dir = root / "media"
    media_dir.mkdir()
    a = media_dir / "shot-a.jpg"
    b = media_dir / "shot-b.jpg"
    c = media_dir / "shot-c.jpg"
    d = media_dir / "shot-d.jpg"
    replacement = media_dir / "shot-a-relinked.jpg"
    orphan_replacement = media_dir / "orphan-relinked.jpg"
    for target in (a, b, c, d, replacement, orphan_replacement):
        write_jpeg_with_camera(target, make="Sony", model="ILCE-7M4")

    cli.call("workspace", "init")
    cli.call("media", "add", a, b, c, d)
    cli.call("media", "select", a)
    cli.call("look", "select", "warm")
    # Leave a pending redo entry for `a` before relinking so we prove relink preserves redo stack.
    cli.call("history", "undo")
    assert len(cli.call("history", "list")["redo"]) == 1

    # Remove `a` and relink -> pending redo must survive and migrate to `replacement`.
    a.unlink()
    # A temporary folder has a /private spelling too, and a missing file must match under either.
    relinked = cli.call("media", "missing", "relink", a.resolve(), replacement)
    assert relinked["old"] == cli_path(a) and relinked["new"] == cli_path(replacement)
    pending_history = cli.call("history", "list")
    assert len(pending_history["redo"]) == 1, pending_history
    assert pending_history["redo"][0]["files"] == [cli_path(replacement)], pending_history
    cli.call("history", "redo")
    grade = cli.call("grade", "show", "--file", replacement)
    assert grade["look"] == "warm", grade

    # Edit `b` (creating a history entry) and mark it; leave `c` and `d` unmarked/unedited.
    cli.call("media", "select", b)
    cli.call("look", "select", "cool")
    cli.call("media", "mark", "pick", "--scope", "current")

    assert cli.call("media", "missing", "list")["count"] == 0

    # Remove b, c, d from disk so they become missing media entries.
    b.unlink()
    c.unlink()
    d.unlink()

    listed = cli.call("media", "missing", "list")
    assert listed["count"] == 3, listed
    by_name = {item["name"]: item for item in listed["missing"]}
    assert by_name["shot-b.jpg"]["hasEdits"] is True and by_name["shot-b.jpg"]["hasMark"] is True
    assert by_name["shot-c.jpg"]["hasEdits"] is False and by_name["shot-c.jpg"]["hasMark"] is False
    assert by_name["shot-d.jpg"]["hasEdits"] is False and by_name["shot-d.jpg"]["hasMark"] is False

    # Dismiss argument validation: require exactly one of PATH or --all, and reject on-disk files clearly.
    cli.call("media", "missing", "dismiss", expected=("E_USAGE", 2))
    cli.call("media", "missing", "dismiss", b, "--all", expected=("E_USAGE", 2))
    cli.call("media", "missing", "dismiss", root / "does-not-exist.jpg", expected=("E_MEDIA", 1))
    existing_err = cli.call("media", "missing", "dismiss", replacement, expected=("E_MEDIA", 1))
    assert "still exists on disk" in existing_err, existing_err

    # Dismiss edited missing item `b`: must strip stale history references so `history undo` succeeds
    # without E_HISTORY, and relinking another missing item (`d`) to `b`'s path succeeds cleanly.
    dismissed_one = cli.call("media", "missing", "dismiss", b.resolve())
    assert dismissed_one["dismissed"] == [cli_path(b)]
    assert set(dismissed_one["remaining"]) == {cli_path(c), cli_path(d)}
    assert cli.call("media", "missing", "list")["count"] == 2

    undone = cli.call("history", "undo")
    assert undone["action"] == "undo", undone
    assert undone["edits"][0]["files"] == [cli_path(replacement)], undone
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", replacement)["look"] == "warm"

    write_jpeg_with_camera(b, make="Sony", model="ILCE-7M4")
    # On a case-insensitive volume, relinking must match both /private and letter-case variants of a missing path.
    relink_d_arg = d
    # _PC_CASE_SENSITIVE, which Python has no name for.
    if os.pathconf(str(media_dir), 11) == 0:
        relink_d_arg = d.resolve().with_name("SHOT-D.JPG")
    relinked_to_dismissed = cli.call("media", "missing", "relink", relink_d_arg, b)
    assert relinked_to_dismissed["old"] == cli_path(d) and relinked_to_dismissed["new"] == cli_path(b)
    assert cli.call("media", "missing", "list")["count"] == 1

    # The name alone is not enough: cameras reuse names, so another folder's file is only offered as a candidate.
    other_day = root / "moved" / "day-1"
    other_day.mkdir(parents=True)
    write_jpeg_with_camera(other_day / "SHOT-C.jpg", make="Sony", model="ILCE-7M4")
    unclear = cli.call("media", "missing", "relink-folder", root / "moved")
    assert unclear["relinked"] == [] and unclear["notFound"] == [], unclear
    assert unclear["unclear"] == [
        {"old": cli_path(c), "candidates": [cli_path(other_day / "SHOT-C.jpg")]}
    ], unclear
    assert cli.call("media", "missing", "list")["count"] == 1

    # A file already in the workspace never replaces a missing one.
    reused = root / "reused" / "media"
    reused.mkdir(parents=True)
    write_jpeg_with_camera(reused / "shot-c.jpg", make="Sony", model="ILCE-7M4")
    cli.call("media", "add", reused / "shot-c.jpg")
    taken = cli.call("media", "missing", "relink-folder", root / "reused")
    assert taken["relinked"] == [] and taken["unclear"] == [], taken
    assert [(item["old"], item["new"]) for item in taken["skipped"]] == [
        (cli_path(c), cli_path(reused / "shot-c.jpg"))
    ], taken
    assert "already in the project" in taken["skipped"][0]["reason"], taken

    # One folder relinks what it finds. A dry run reports the same, changes nothing and needs no lock.
    moved = root / "moved" / "media"
    moved.mkdir(parents=True)
    write_jpeg_with_camera(moved / "SHOT-C.jpg", make="Sony", model="ILCE-7M4")
    expected_match = [{"old": cli_path(c), "new": cli_path(moved / "SHOT-C.jpg")}]
    with hold_lock(cli.workspace, ".lock"):
        planned = cli.call("media", "missing", "relink-folder", root / "moved", "--dry-run")
    assert planned["dryRun"] is True and planned["relinked"] == expected_match, planned
    assert cli.call("media", "missing", "list")["count"] == 1
    applied = cli.call("media", "missing", "relink-folder", root / "moved")
    assert applied["relinked"] == expected_match and applied["skipped"] == [], applied
    assert cli.call("media", "missing", "list")["count"] == 0
    cli.call("media", "missing", "relink-folder", root / "no-such-folder", expected=("E_MEDIA", 1))
    c = moved / "SHOT-C.jpg"
    c.unlink()

    # Dismiss all remaining missing items (`c`).
    dismissed_all = cli.call("media", "missing", "dismiss", "--all")
    assert dismissed_all["dismissed"] == [cli_path(c)]
    assert dismissed_all["remaining"] == []
    assert cli.call("media", "missing", "list")["count"] == 0

    # Relink a missing path that exists only in decisions/marks (not in `state.files`):
    # replacement must be added to `state.files` so `grade show --file <replacement>` succeeds.
    orphan_path = cli_path(media_dir / "orphan-only.jpg")
    ws_data = json.loads(cli.workspace.read_text())
    ws_data["state"].setdefault("decisions", {})[orphan_path] = {
        "input": "display", "look": "vibrant", "strength": 1, "crop": "original", "auto": "default"
    }
    ws_data["state"].setdefault("marks", {})[orphan_path] = "pick"
    cli.workspace.write_text(json.dumps(ws_data))

    orphan_relink = cli.call("media", "missing", "relink", orphan_path, orphan_replacement)
    assert orphan_relink["old"] == orphan_path and orphan_relink["new"] == cli_path(orphan_replacement)
    orphan_grade = cli.call("grade", "show", "--file", orphan_replacement)
    assert orphan_grade["look"] == "vibrant", orphan_grade

    # Status tray CLI ui action parity: reset-edits, history, and jobs without --value,
    # raw JSON null vs quoted "\"null\"" string, unify reel history, and active/failed jobs counts.
    cli.call("media", "select", replacement)
    history_state = cli.call("ui", "action", "history")["state"]
    assert history_state["historyTray"]["open"] is True
    assert history_state["historyTray"]["document"] == "edits"
    assert history_state["historyTray"]["entryCount"] == 0

    cli.call("ui", "action", "history", "--value", '"null"', expected=("E_USAGE", 2))
    cli.call("ui", "action", "jobs", "--value", '"null"', expected=("E_USAGE", 2))
    assert cli.call("ui", "action", "history", "--value", "null")["state"]["historyTray"]["open"] is True
    assert cli.call("ui", "action", "jobs", "--value", "null")["state"]["jobsTray"]["open"] is True

    jobs_state = cli.call("ui", "action", "jobs")["state"]
    assert jobs_state["jobsTray"]["open"] is True
    assert jobs_state["jobsTray"]["activeCount"] == 0
    assert jobs_state["jobsTray"]["pausedCount"] == 0
    assert jobs_state["jobsTray"]["failedCount"] == 0
    assert jobs_state["jobsTray"]["jobs"] == []

    reset_state = cli.call("ui", "action", "reset-edits")["state"]
    assert reset_state.get("committedLook") is None
    assert any(entry["label"] == "Reset Edits" for entry in reset_state["history"])

    # UX-021: `revert-edits` is accepted as an alias for canonical `reset-edits`.
    revert_state = cli.call("ui", "action", "revert-edits")["state"]
    assert revert_state.get("committedLook") is None
    assert any(entry["label"] == "Reset Edits" for entry in revert_state["history"])

    tray_seq = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "click-style", "value": {"style": "cool", "clicks": 1}},
        {"action": "revert-edits", "value": None},
        {"action": "history", "value": "on"},
        {"action": "jobs", "value": "on"},
    ]))["state"]
    assert tray_seq["historyTray"]["open"] is True
    assert tray_seq["historyTray"]["canUndo"] is True
    assert tray_seq["historyTray"]["undoLabel"] == "Reset Edits"
    assert tray_seq["jobsTray"]["open"] is True

    # `ui action history` on Unify switches document to `"reel"`.
    unify_history = cli.call("ui", "action", "sequence", "--value", json.dumps([
        {"action": "unify", "value": {"add": [cli_path(replacement)]}},
        {"action": "history", "value": "on"},
    ]))["state"]
    assert unify_history["page"] == "unify"
    assert unify_history["historyTray"]["open"] is True
    assert unify_history["historyTray"]["document"] == "reel"
    assert unify_history["historyTray"]["canUndo"] is True

    # `ui action jobs` counts active, paused, and failed jobs and emits structured job rows (UX-285).
    ws_data = json.loads(cli.workspace.read_text())
    sample_file = cli_path(replacement)
    ws_data["state"]["jobs"] = [
        {"id": "j1", "file": sample_file, "output": str(root / "out1.jpg"), "status": "waiting"},
        {"id": "j2", "file": sample_file, "output": str(root / "out2.jpg"), "status": "rendering"},
        {"id": "j3", "file": sample_file, "output": str(root / "out3.jpg"), "status": "publishing"},
        {"id": "j4", "file": sample_file, "output": str(root / "out4.jpg"), "status": "failed", "error": "Disk full"},
        {"id": "j5", "file": sample_file, "output": str(root / "out5.jpg"), "status": "done"},
        {"id": "j6", "file": sample_file, "output": str(root / "out6.jpg"), "status": "paused", "metadata": {"pauseReason": "low-power-mode"}},
    ]
    cli.workspace.write_text(json.dumps(ws_data))
    seeded_jobs = cli.call("ui", "action", "jobs")["state"]["jobsTray"]
    assert seeded_jobs["open"] is True
    assert seeded_jobs["activeCount"] == 3, seeded_jobs
    assert seeded_jobs["pausedCount"] == 1, seeded_jobs
    assert seeded_jobs["failedCount"] == 1, seeded_jobs
    assert seeded_jobs["totalCount"] == 6, seeded_jobs
    assert len(seeded_jobs["jobs"]) == 6, seeded_jobs
    for row in seeded_jobs["jobs"]:
        assert set(row.keys()) == {"id", "name", "scope", "state", "pauseReason", "progress", "source"}, row
    paused_row = next(row for row in seeded_jobs["jobs"] if row["id"] == "j6")
    assert paused_row["state"] == "paused" and paused_row["pauseReason"] == "low-power-mode", paused_row
    assert paused_row["scope"] == replacement.name and paused_row["source"] == "export.queue", paused_row

    # UX-208: `analysis status` exposes scheduler pauseReason/pausedCount/activeCount/pausedByReason,
    # and `analysis resume --all` / `analysis run-now` round-trip cleanly.
    analysis_st = cli.call("analysis", "status", without_workspace=True)
    assert analysis_st["pauseReason"] in ("none", "low-power-mode", "thermal", "playing", "user"), analysis_st
    assert isinstance(analysis_st["pausedCount"], int) and analysis_st["pausedCount"] >= 0, analysis_st
    assert isinstance(analysis_st["activeCount"], int) and analysis_st["activeCount"] >= 0, analysis_st
    assert isinstance(analysis_st["pausedByReason"], dict), analysis_st
    resumed_all = cli.call("analysis", "resume", "--all", without_workspace=True)
    assert resumed_all["resumedIDs"] == [] and resumed_all["resumedCount"] == 0, resumed_all
    assert resumed_all["pauseReason"] in ("none", "low-power-mode", "thermal", "playing", "user"), resumed_all
    run_now = cli.call("analysis", "run-now", "--reason", "low-power-mode", without_workspace=True)
    assert run_now["resumedCount"] == 0 and run_now["reason"] == "low-power-mode", run_now
    cli.call("analysis", "resume", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("analysis", "resume", "--reason", "bogus", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("analysis", "resume", "not-a-uuid", expected=("E_USAGE", 2), without_workspace=True)


@scenario(name="cull", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("media", "cull"))
def cull(cli, root):
    import zlib

    folder = root / "cull-shoot"
    folder.mkdir()
    w = h = 256

    # Scene A: crisp high-contrast architectural checker + lines
    scene_a = [[(0, 0, 0)] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            if y < 80:
                r, g, b = 70 + y, 110 + y, 185 + y // 2
                if (x % 32 == 0) or (y % 16 == 0):
                    r, g, b = 230, 235, 245
            else:
                tile = ((x // 8) + (y // 8)) % 2
                v = 205 if tile == 0 else 45
                r, g, b = v, max(0, v - 15), max(0, v - 30)
                if x % 24 == 0:
                    r, g, b = 240, 238, 230
            scene_a[y][x] = (min(255, r), min(255, g), min(255, b))

    # Fast separable box blur (3 passes of radius 6 -> smooth Gaussian-like blur)
    def box_blur(grid, radius=6, passes=3):
        cur = grid
        span = 2 * radius + 1
        for _ in range(passes):
            horiz = [[(0, 0, 0)] * w for _ in range(h)]
            for y in range(h):
                row = cur[y]
                sr = sg = sb = 0
                for dx in range(-radius, radius + 1):
                    p = row[min(w - 1, max(0, dx))]
                    sr += p[0]
                    sg += p[1]
                    sb += p[2]
                for x in range(w):
                    horiz[y][x] = (sr // span, sg // span, sb // span)
                    out_p = row[max(0, x - radius)]
                    in_p = row[min(w - 1, x + radius + 1)]
                    sr += in_p[0] - out_p[0]
                    sg += in_p[1] - out_p[1]
                    sb += in_p[2] - out_p[2]
            vert = [[(0, 0, 0)] * w for _ in range(h)]
            for x in range(w):
                sr = sg = sb = 0
                for dy in range(-radius, radius + 1):
                    p = horiz[min(h - 1, max(0, dy))][x]
                    sr += p[0]
                    sg += p[1]
                    sb += p[2]
                for y in range(h):
                    vert[y][x] = (sr // span, sg // span, sb // span)
                    out_p = horiz[max(0, y - radius)][x]
                    in_p = horiz[min(h - 1, y + radius + 1)][x]
                    sr += in_p[0] - out_p[0]
                    sg += in_p[1] - out_p[1]
                    sb += in_p[2] - out_p[2]
            cur = vert
        return cur

    blur_a = box_blur(scene_a, radius=6, passes=3)

    sharp_1 = folder / "01_scene_a_sharp.png"
    sharp_2 = folder / "02_scene_a_dup.png"
    blurred = folder / "03_scene_a_blur.png"
    distinct = folder / "04_scene_b_other.png"

    write_png(sharp_1, w, h, lambda x, y: scene_a[y][x])
    write_png(
        sharp_2,
        w,
        h,
        lambda x, y: (
            max(0, scene_a[y][x][0] - 8),
            max(0, scene_a[y][x][1] - 8),
            max(0, scene_a[y][x][2] - 8),
        ),
    )
    write_png(blurred, w, h, lambda x, y: blur_a[y][x])
    write_png(
        distinct,
        w,
        h,
        lambda x, y: (
            210 if ((x - 128) ** 2 + (y - 128) ** 2) < 75 ** 2 else 35,
            50 + (y * 120) // h,
            190 if (x // 16) % 2 == 0 else 60,
        ),
    )

    cli.call("workspace", "init")
    cli.call("media", "open", folder)
    before_analyze = digest(cli.workspace)

    analyzed = cli.call("media", "cull", "analyze")
    assert analyzed["analyzedCount"] == 4 and analyzed["failedCount"] == 0, analyzed
    assert isinstance(analyzed["aestheticsAvailable"], bool), analyzed
    assert digest(cli.workspace) == before_analyze
    assert cli.call("analysis", "status", "--feature", "media.cull", without_workspace=True)["stats"]["entries"] == 4

    by_file = {item["file"]: item for item in analyzed["items"]}
    assert "blurry" in by_file[str(blurred)]["issues"], by_file[str(blurred)]
    assert "blurry" not in by_file[str(sharp_1)]["issues"], by_file[str(sharp_1)]

    grouped = cli.call("media", "cull", "groups", "--sensitivity", "normal")
    assert grouped["sensitivity"] == "normal"
    assert grouped["groupCount"] >= 1, grouped
    assert digest(cli.workspace) == before_analyze
    # The two sharp near-duplicates of scene A should group together, separate from distinct scene B.
    pair_groups = [g for g in grouped["groups"] if str(sharp_1) in {m["file"] for m in g["members"]}]
    assert len(pair_groups) == 1, grouped
    member_files = {m["file"] for m in pair_groups[0]["members"]}
    assert str(sharp_2) in member_files and str(distinct) not in member_files, grouped

    listed = cli.call("media", "cull", "list", "--filter", "issues", "--sort", "quality")
    assert str(blurred) in {item["file"] for item in listed["items"]}, listed

    # media list --sort score|burst (Plan 67, UX-282) and backwards-compatible interest alias
    score_sorted = cli.call("media", "list", "--sort", "score")
    assert score_sorted["count"] == 4, score_sorted
    burst_sorted = cli.call("media", "list", "--sort", "burst")
    assert burst_sorted["count"] == 4, burst_sorted
    interest_sorted = cli.call("media", "list", "--sort", "interest")
    assert interest_sorted["count"] == 4, interest_sorted

    # To Review: a burst is one entry with its best picture first, and what is blurred comes last.
    review = cli.call("media", "cull", "list", "--filter", "review")
    burst = next(item for item in review["items"] if len(item["members"]) > 1)
    assert burst["file"] == pair_groups[0]["best"] == burst["members"][0], review
    assert set(burst["members"]) == member_files and review["items"][-1]["file"] in {str(blurred), burst["file"]}, review
    everything = cli.call("media", "cull", "list")
    assert everything["sort"] == "pile" and [item["file"] for item in everything["items"]] == [
        str(sharp_1), str(sharp_2), str(blurred), str(distinct)
    ], everything

    # Dry-run auto-pick writes nothing to the workspace. The rest of a burst is settled, not rejected.
    dry_pick = cli.call("media", "cull", "auto-pick", "--dry-run")
    assert dry_pick["dryRun"] is True and dry_pick["changedCount"] == grouped["groupCount"], dry_pick
    assert dry_pick["pickCount"] == dry_pick["changedCount"] and dry_pick["clearedCount"] == 0, dry_pick
    assert digest(cli.workspace) == before_analyze

    # Real auto-pick applies marks as one undoable media history entry
    picked = cli.call("media", "cull", "auto-pick")
    assert picked["dryRun"] is False and picked["changedCount"] == dry_pick["changedCount"], picked
    picks = cli.call("media", "list", "--mark", "pick")
    rejects = cli.call("media", "list", "--mark", "reject")
    assert picks["count"] == grouped["groupCount"] and rejects["count"] == 0, (picks, rejects)
    assert {item["stars"] for item in picks["items"]} == {5}, picks
    # A settled burst is not asked about again, and choosing again leaves it alone.
    left = {item["file"] for item in cli.call("media", "cull", "list", "--filter", "review")["items"]}
    assert not left & member_files, left
    assert cli.call("media", "cull", "auto-pick")["changedCount"] == 0

    undone = cli.call("history", "undo", "--scope", "media")
    assert len(undone["edits"]) == 1 and undone["edits"][0]["command"] == "media cull auto-pick", undone
    assert cli.call("media", "list", "--mark", "pick")["count"] == 0
    assert cli.call("media", "list", "--mark", "reject")["count"] == 0

    redone = cli.call("history", "redo")
    assert redone["edits"][0]["command"] == "media cull auto-pick", redone
    assert cli.call("media", "list", "--mark", "pick")["count"] >= 1

    # Reject-flagged dry-run and real apply (undoable via history undo --scope media)
    before_reject = digest(cli.workspace)
    dry_reject = cli.call("media", "cull", "reject-flagged", "--blurry", "--overwrite", "--dry-run")
    assert dry_reject["dryRun"] is True, dry_reject
    assert digest(cli.workspace) == before_reject

    # Reset marks first so blurred is unmarked and clearly rejected by reject-flagged
    cli.call("media", "mark", "unmarked", "--scope", "all")
    applied_reject = cli.call("media", "cull", "reject-flagged", "--blurry")
    assert applied_reject["changedCount"] >= 1, applied_reject
    assert str(blurred) in {c["file"] for c in applied_reject["changes"]}, applied_reject
    assert cli.call("media", "info", blurred)["mark"] == "reject"

    undone_reject = cli.call("history", "undo", "--scope", "media")
    assert undone_reject["edits"][0]["command"] == "media cull reject-flagged", undone_reject
    assert cli.call("media", "info", blurred)["mark"] == "unmarked"

    # Suggest dry-run writes nothing, real run picks the same photos, and one media undo clears them all
    before_suggest = digest(cli.workspace)
    dry_suggest = cli.call("media", "cull", "suggest", "--dry-run")
    assert dry_suggest["dryRun"] is True and dry_suggest["count"] == 10, dry_suggest
    assert dry_suggest["changedCount"] >= 1, dry_suggest
    dry_suggest_files = {c["file"] for c in dry_suggest["changes"]}
    assert str(blurred) not in dry_suggest_files, dry_suggest
    assert len(dry_suggest_files & member_files) <= 1, dry_suggest
    assert digest(cli.workspace) == before_suggest

    applied_suggest = cli.call("media", "cull", "suggest")
    assert applied_suggest["dryRun"] is False, applied_suggest
    assert {c["file"] for c in applied_suggest["changes"]} == dry_suggest_files, (applied_suggest, dry_suggest)
    assert applied_suggest["changedCount"] == dry_suggest["changedCount"], (applied_suggest, dry_suggest)
    suggested_picks = cli.call("media", "list", "--mark", "pick")
    assert {item["file"] for item in suggested_picks["items"]} == dry_suggest_files, suggested_picks
    cli.call("media", "cull", "suggest", "--count", "0", expected=("E_USAGE", 2))
    cli.call("media", "cull", "suggest", "--count", "51", expected=("E_USAGE", 2))

    undone_suggest = cli.call("history", "undo", "--scope", "media")
    assert len(undone_suggest["edits"]) == 1 and undone_suggest["edits"][0]["command"] == "media cull suggest", undone_suggest
    assert cli.call("media", "list", "--mark", "pick")["count"] == 0

    # Headless UI action keyboard marking: P -> X -> undo restores the five stars, and P is gated off Picture
    cli.call("media", "select", sharp_1)
    key = lambda **value: {"action": "key", "value": value}
    mark_seq = [
        key(key="p"),
        key(key="x"),
        {"action": "history", "value": {"direction": "undo"}},
    ]
    ui_marked = cli.call("ui", "action", "sequence", "--value", json.dumps(mark_seq))["state"]
    assert ui_marked["mark"] == "pick", ui_marked
    assert [e["label"] for e in ui_marked["history"]] == ["Five Stars", "Reject"], ui_marked["history"]
    assert [e["isApplied"] for e in ui_marked["history"]] == [True, False], ui_marked["history"]

    picture_mark_seq = [
        key(key="2", command=True),
        key(key="3", control=True),
        key(key="p"),
    ]
    ui_picture = cli.call("ui", "action", "sequence", "--value", json.dumps(picture_mark_seq))["state"]
    assert ui_picture["page"] == "picture", ui_picture
    assert ui_picture["mark"] == "unmarked" and ui_picture["history"] == [], ui_picture
    assert ui_picture.get("shortcutAction") is None, ui_picture

    # Headless Cull mode: G/F/I/⌥Space are gated outside Cull mode; ⌥C and cull-mode enable Cull mode without writing workspace
    before_ui = digest(cli.workspace)
    browse_g = cli.call("ui", "action", "key", "--value", json.dumps({"key": "g"}))["state"]
    assert browse_g["cull"]["active"] is False and browse_g["cull"]["stacks"] is True, browse_g
    assert browse_g.get("shortcutAction") is None, browse_g
    palette_stacks = cli.call("palette", "search", "Group Bursts")
    stacks_entry = next(e for e in palette_stacks if e["title"] == "Group Bursts")
    assert stacks_entry["enabled"] is False and stacks_entry["disabledReason"] == "Only in Cull mode", stacks_entry

    cull_on = cli.call("ui", "action", "cull-mode", "--value", "on")["state"]
    assert cull_on["cull"]["enabled"] is True and cull_on["cull"]["active"] is True, cull_on
    assert cull_on["cull"]["groupCount"] == grouped["groupCount"], cull_on
    assert digest(cli.workspace) == before_ui

    # Cull opens on To Review with the best of the burst in view. P gives it five stars, which settles the burst, and
    # moves on to the next picture that needs a decision. X -> undo brings the last one back.
    best_file = pair_groups[0]["best"]
    cli.call("media", "select", best_file)
    before_ui = digest(cli.workspace)
    cull_p_seq = [
        key(key="c", option=True),
        key(key="p"),
    ]
    after_p = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_p_seq))["state"]
    assert after_p["cull"]["active"] is True and after_p["cull"]["autoAdvance"] is True, after_p
    assert after_p["marks"] == {best_file: "pick"}, after_p
    second_item = after_p["current"]
    assert second_item is not None and second_item not in member_files, (second_item, member_files)

    cull_pxu_seq = [
        key(key="c", option=True),
        key(key="p"),
        key(key="x"),
        {"action": "history", "value": {"direction": "undo"}},
    ]
    after_undo = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_pxu_seq))["state"]
    assert after_undo["marks"] == {best_file: "pick"}, after_undo
    assert [e["label"] for e in after_undo["history"]] == ["Five Stars", "Reject"], after_undo["history"]
    assert [e["isApplied"] for e in after_undo["history"]] == [True, False], after_undo["history"]
    assert digest(cli.workspace) == before_ui

    # Rejecting a burst nobody opened rejects all of it as one step. Space and 0 stay on the picture, and 5 is P.
    def keys(*presses):
        return cli.call("ui", "action", "sequence", "--value",
                        json.dumps([key(key="c", option=True)] + [key(**press) for press in presses]))["state"]

    rejected = keys(dict(key="x"))
    assert rejected["marks"] == {path: "reject" for path in member_files} and len(rejected["history"]) == 1, rejected
    # An opened burst is marked one picture at a time.
    opened = keys(dict(key="right", option=True), dict(key="left", option=True), dict(key="x"))
    assert opened["marks"] == {best_file: "reject"}, opened
    stays = keys(dict(key="space"))
    assert stays["marks"] == {best_file: "pick"} and stays["current"] == best_file, stays
    assert keys(dict(key="space"), dict(key="space"))["marks"] == {}
    assert keys(dict(key="5"))["marks"] == {best_file: "pick"}
    assert keys(dict(key="space"), dict(key="0"))["marks"] == {}
    # 1, 2 and 3 open the piles.
    assert [keys(dict(key=number))["cull"]["filter"] for number in "123"] == ["picks", "unreviewed", "all"]

    # G turns bursts off only in Cull mode; F and I toggle the loupe and the label.
    toggled = keys(dict(key="g"), dict(key="f"), dict(key="i"), dict(key="p"))
    assert toggled["cull"]["stacks"] is False, toggled
    assert toggled["cull"]["faceLoupe"] is False, toggled
    assert toggled["cull"]["overlay"] is False, toggled
    assert toggled["marks"] == {best_file: "pick"}, toggled

    # ⌥Space is declined on the burst best, works after ⌥→/⌥← steps to another member in the group
    before_compare = digest(cli.workspace)
    compare_on_best = cli.call(
        "ui", "action", "sequence",
        "--value", json.dumps([key(key="c", option=True), key(key="space", option=True)]),
    )["state"]
    assert compare_on_best["cull"]["compareBest"] is False, compare_on_best
    assert compare_on_best.get("shortcutAction") is None, compare_on_best

    # With stacks on, the expanded stack puts best_file first, so ⌥→ steps to the next member and ⌥← returns to best.
    compare_on_other = cli.call(
        "ui", "action", "sequence",
        "--value", json.dumps([
            key(key="c", option=True),
            key(key="right", option=True),
            key(key="space", option=True),
        ]),
    )["state"]
    assert compare_on_other["current"] != best_file and compare_on_other["current"] in member_files, compare_on_other
    assert compare_on_other["cull"]["compareBest"] is True, compare_on_other
    back_to_best = cli.call(
        "ui", "action", "sequence",
        "--value", json.dumps([
            key(key="c", option=True),
            key(key="right", option=True),
            key(key="left", option=True),
        ]),
    )["state"]
    assert back_to_best["current"] == best_file, back_to_best
    assert digest(cli.workspace) == before_compare

    # Guided tutorial: Cull a Shoot
    cull_guide = cli.call("tutorial", "show", "cull", without_workspace=True)
    assert cull_guide["title"] == "Cull a Shoot" and cull_guide["stepCount"] == 4, cull_guide
    expected_actions = ["tab:media", "cull:enter", "mark:pick", "cull:select-picks"]
    assert [step["action"] for step in cull_guide["steps"]] == expected_actions, cull_guide
    cull_events = root / "cull-tutorial-events.json"
    cull_events.write_text(json.dumps(expected_actions))
    verified = cli.call("tutorial", "verify", "cull", cull_events, without_workspace=True)
    assert verified == {
        "guide": "cull", "complete": True, "completedSteps": 4, "skippedSteps": 0, "totalSteps": 4, "ignoredEvents": 0
    }, verified
    cull_events.write_text(json.dumps(["cull:enter", "tab:media", "cull:select-picks", "cull:enter"]))
    partial = cli.call("tutorial", "verify", "cull", cull_events, without_workspace=True)
    assert not partial["complete"] and partial["completedSteps"] == 2 and partial["ignoredEvents"] == 2, partial
    assert partial["nextStep"]["action"] == "mark:pick", partial


@scenario(name="camera_stars", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("media", "cull", "project"))
def camera_stars(cli, root):
    """Five stars from the camera are a pick, once, and a RAW with its JPEG is one picture everywhere."""
    shoot = root / "stars-shoot"
    shoot.mkdir()
    raw, jpeg = shoot / "DSC1.ARW", shoot / "DSC1.JPG"
    three, alone = shoot / "DSC2.ARW", shoot / "DSC3.JPG"
    write_rated_photo(raw, 5, "2026:05:02 10:00:00")
    write_rated_photo(jpeg, 0, "2026:05:02 10:00:01")
    write_rated_photo(three, 3, "2026:05:02 11:00:00")
    write_rated_photo(alone, 0, "2026:05:02 12:00:00")

    cli.call("workspace", "init")
    proj = root / "Stars.luttyproj"
    cli.call("project", "init", proj, "--kind", "edit", "--folder", shoot, without_workspace=True)

    def workspace(*args, **options):
        return cli.call(*args, **options)

    def project(*args, **options):
        return cli.call("--project", proj, *args, without_workspace=True, **options)

    cli.call("media", "open", shoot)
    for call in (workspace, project):
        listed = call("media", "list")
        assert [Path(item["path"]).name for item in listed["items"]] == ["DSC1.ARW", "DSC2.ARW", "DSC3.JPG"], listed
        assert [(item["mark"], item["stars"]) for item in listed["items"]] == [("pick", 5), ("unmarked", 3), ("unmarked", 0)], listed
        assert listed["items"][0]["pair"] == str(jpeg) and listed["items"][1]["pair"] is None, listed
        # This is what the camera wrote, not an edit.
        assert call("history", "list")["undo"] == []

        assert [Path(item["path"]).name for item in call("media", "list", "--sort", "stars")["items"]] == [
            "DSC1.ARW", "DSC2.ARW", "DSC3.JPG"]
        assert call("media", "list", "--min-stars", "3")["count"] == 2
        assert call("media", "list", "--mark", "pick")["count"] == 1
        # The camera's three stars are asked about first.
        review = call("media", "cull", "list", "--filter", "review")
        assert [Path(item["file"]).name for item in review["items"]] == ["DSC2.ARW", "DSC3.JPG"], review
        assert [item["stars"] for item in review["items"]] == [3, 0], review

        # A mark covers both files, and clearing it sticks when the folder is read again.
        call("media", "select", raw)
        marked = call("media", "mark", "unmarked")
        assert marked["files"] == [str(raw)], marked
        assert call("media", "info", jpeg)["mark"] == "unmarked"
        call("media", "open", shoot)
        assert call("media", "list", "--mark", "pick")["count"] == 0
        assert call("media", "info", raw)["stars"] == 0 and call("media", "info", raw)["cameraStars"] == 5
        call("media", "mark", "5", "--scope", "all")
        assert call("media", "info", jpeg)["mark"] == "pick" and call("media", "list", "--mark", "pick")["count"] == 3
        # A project keeps no undo history between commands.
        if call is workspace:
            call("history", "undo", "--scope", "media")
        else:
            call("media", "mark", "unmarked", "--scope", "all")
        assert call("media", "info", jpeg)["mark"] == "unmarked"

        # The JPEG can be shown beside its RAW, and has edits of its own only when somebody edits it.
        assert call("media", "pair", "both", "--file", raw)["pair"] == str(jpeg)
        assert call("media", "list")["count"] == 4
        call("media", "pair", "one", "--file", jpeg)
        assert call("media", "list")["count"] == 3
        call("picture", "set", json.dumps({"exposure": 0.5}), "--file", jpeg)
        assert call("media", "list")["count"] == 4
        assert call("media", "pair", "one", "--file", raw, expected=("E_MEDIA", 1))

    # The same photos added one at a time: the JPEG joins the mark its RAW already has.
    loose = root / "Loose.luttyproj"
    cli.call("project", "init", loose, "--kind", "edit", without_workspace=True)
    for path in (raw, jpeg):
        cli.call("--project", loose, "project", "media", "add", path, without_workspace=True)
    listed = cli.call("--project", loose, "media", "list", without_workspace=True)
    assert listed["count"] == 1 and listed["items"][0]["mark"] == "pick", listed
    assert cli.call("--project", loose, "media", "info", jpeg, without_workspace=True)["mark"] == "pick"
    # Nothing is lost: both files are in the project, and a new Edit project takes both, where a Reel uses the RAW.
    assert len(cli.call("--project", loose, "project", "media", "status", without_workspace=True)["items"]) == 2
    for kind, count in (("edit", 2), ("reel", 1)):
        spawned = cli.call("--project", loose, "project", "spawn", root / f"{kind}.luttyproj", "--kind", kind,
                           "--scope", "picked", without_workspace=True)
        assert spawned["mediaCount"] == count, spawned

    # Two cameras with inverted names vs capture times in a non-UTC time zone, plus an undated file
    # from the corrected camera: picked order follows corrected capture time, clock match shifts the wrong
    # camera, `unify plan` date order follows the correction, saved order wins for placed files, and undo works.
    day_out = root / "two-cameras"
    day_out.mkdir()
    a_undated = day_out / "a_undated.jpg"
    b_iphone_mid = day_out / "b_iphone_mid.jpg"
    c_sony_later = day_out / "c_sony_later.jpg"
    d_iphone_moment = day_out / "d_iphone_moment.jpg"
    e_sony_moment = day_out / "e_sony_moment.jpg"
    f_late_pick = day_out / "f_late_pick.jpg"
    write_jpeg_with_exif(a_undated, width=32, height=24, make="SONY", model="ILCE-7CM2")
    write_jpeg_with_exif(b_iphone_mid, width=32, height=24, date_original="2026:05:02 13:30:00",
                         offset_original="+02:00", make="Apple", model="iPhone 16 Pro")
    write_jpeg_with_exif(c_sony_later, width=32, height=24, date_original="2026:05:02 13:00:00",
                         offset_original="+02:00", make="SONY", model="ILCE-7CM2")
    write_jpeg_with_exif(d_iphone_moment, width=32, height=24, date_original="2026:05:02 13:00:00",
                         offset_original="+02:00", make="Apple", model="iPhone 16 Pro")
    write_jpeg_with_exif(e_sony_moment, width=32, height=24, date_original="2026:05:02 12:00:00",
                         offset_original="+02:00", make="SONY", model="ILCE-7CM2")
    write_jpeg_with_exif(f_late_pick, width=32, height=24, date_original="2026:05:02 12:15:00",
                         offset_original="+02:00", make="SONY", model="ILCE-7CM2")

    before_order = ["e_sony_moment.jpg", "c_sony_later.jpg", "d_iphone_moment.jpg", "b_iphone_mid.jpg", "a_undated.jpg"]
    after_order = ["d_iphone_moment.jpg", "e_sony_moment.jpg", "b_iphone_mid.jpg", "c_sony_later.jpg", "a_undated.jpg"]
    unify_before = ["e_sony_moment.jpg", "c_sony_later.jpg", "d_iphone_moment.jpg", "b_iphone_mid.jpg"]
    unify_after = ["d_iphone_moment.jpg", "e_sony_moment.jpg", "b_iphone_mid.jpg", "c_sony_later.jpg"]

    cli.call("media", "open", day_out)
    # Leave `f_late_pick` unmarked until after a saved Style & Send order exists.
    cli.call("media", "select", a_undated, b_iphone_mid, c_sony_later, d_iphone_moment, e_sony_moment)
    cli.call("media", "mark", "pick", "--scope", "selection")
    assert cli.call("media", "clock", "list")["count"] == 0

    dry_before = cli.call("export", "batch", root / "picked-before", "--scope", "picked", "--dry-run")
    assert [Path(job["file"]).name for job in dry_before["jobs"]] == before_order, dry_before
    plan_before = cli.call("unify", "plan", b_iphone_mid, c_sony_later, d_iphone_moment, e_sony_moment,
                           "--options", json.dumps({"order": "date"}))
    assert [Path(seg["source"]).name for seg in plan_before["plan"]["segments"]] == unify_before, plan_before
    iphone_before = next(item for item in plan_before["items"] if item["url"].endswith("/d_iphone_moment.jpg"))
    assert iphone_before["captureDate"] == "2026-05-02T11:00:00Z", iphone_before

    matched = cli.call("media", "clock", "match", d_iphone_moment, e_sony_moment)
    assert matched["offsetSeconds"] == 3600 and matched["cameraName"] == "ILCE-7CM2", matched
    assert "1 hour later" in matched["message"], matched
    assert cli.call("media", "clock", "list")["offsets"] == {"sony|ilce-7cm2": 3600}

    # Matching the same pair again replaces the offset rather than adding to it.
    matched_again = cli.call("media", "clock", "match", d_iphone_moment, e_sony_moment)
    assert matched_again["offsetSeconds"] == 3600, matched_again

    dry_after = cli.call("export", "batch", root / "picked-after", "--scope", "picked", "--dry-run")
    assert [Path(job["file"]).name for job in dry_after["jobs"]] == after_order, dry_after
    plan_after = cli.call("unify", "plan", b_iphone_mid, c_sony_later, d_iphone_moment, e_sony_moment,
                          "--options", json.dumps({"order": "date"}))
    assert [Path(seg["source"]).name for seg in plan_after["plan"]["segments"]] == unify_after, plan_after
    iphone_after = next(item for item in plan_after["items"] if item["url"].endswith("/d_iphone_moment.jpg"))
    assert iphone_after["captureDate"] == "2026-05-02T11:00:00Z", iphone_after

    captured_sort = cli.call("media", "list", "--sort", "captured")
    assert [Path(item["path"]).name for item in captured_sort["items"]] == [
        "d_iphone_moment.jpg", "e_sony_moment.jpg", "f_late_pick.jpg",
        "b_iphone_mid.jpg", "c_sony_later.jpg", "a_undated.jpg",
    ], captured_sort
    sony_info = cli.call("media", "info", e_sony_moment)
    assert sony_info["cameraClockOffsetSeconds"] == 3600 and sony_info["utcOffset"] == 7200, sony_info
    assert sony_info["captured"].startswith("2026-05-02T11:00:00"), sony_info
    # An undated file from a corrected camera does not report a clock offset.
    undated_info = cli.call("media", "info", a_undated)
    assert undated_info.get("captured") is None and "cameraClockOffsetSeconds" not in undated_info, undated_info

    # Same camera and missing date are rejected clearly.
    cli.call("media", "clock", "match", d_iphone_moment, b_iphone_mid, expected=("E_MEDIA", 1))
    cli.call("media", "clock", "match", d_iphone_moment, a_undated, expected=("E_MEDIA", 1))

    # Undo restores the original order; redo restores the offset.
    cli.call("history", "undo")
    assert cli.call("media", "clock", "list")["count"] == 0
    dry_undone = cli.call("export", "batch", root / "picked-undone", "--scope", "picked", "--dry-run")
    assert [Path(job["file"]).name for job in dry_undone["jobs"]] == before_order, dry_undone

    cli.call("history", "redo")
    assert cli.call("media", "clock", "list")["offsets"] == {"sony|ilce-7cm2": 3600}

    # A file picked after a Style & Send order was saved is appended after the saved order in corrected time order.
    ws_data = json.loads(cli.workspace.read_text())
    ws_data["state"]["profileGridOrder"] = {
        "style-and-send": [cli_path(c_sony_later), cli_path(b_iphone_mid)],
    }
    cli.workspace.write_text(json.dumps(ws_data))
    cli.call("media", "select", f_late_pick)
    cli.call("media", "mark", "pick")
    dry_saved = cli.call("export", "batch", root / "picked-saved", "--scope", "picked", "--dry-run")
    assert [Path(job["file"]).name for job in dry_saved["jobs"]] == [
        "c_sony_later.jpg", "b_iphone_mid.jpg",
        "d_iphone_moment.jpg", "e_sony_moment.jpg", "f_late_pick.jpg", "a_undated.jpg",
    ], dry_saved

    reset = cli.call("media", "clock", "reset")
    assert reset["cleared"] == 1 and cli.call("media", "clock", "list")["count"] == 0
    cli.call("history", "undo")
    assert cli.call("media", "clock", "list")["offsets"] == {"sony|ilce-7cm2": 3600}

    # Project package persists camera clocks and carries them into `project spawn --scope picked`.
    day_proj = root / "DayOut.luttyproj"
    cli.call("project", "init", day_proj, "--kind", "edit", "--folder", day_out, without_workspace=True)
    cli.call("--project", day_proj, "media", "mark", "pick", "--scope", "all", without_workspace=True)
    cli.call("--project", day_proj, "media", "clock", "match", d_iphone_moment, e_sony_moment, without_workspace=True)
    assert cli.call("--project", day_proj, "media", "clock", "list", without_workspace=True)["offsets"] == {
        "sony|ilce-7cm2": 3600
    }
    cli.call("--project", day_proj, "history", "undo", without_workspace=True)
    assert cli.call("--project", day_proj, "media", "clock", "list", without_workspace=True)["count"] == 0
    cli.call("--project", day_proj, "history", "redo", without_workspace=True)
    spawned_reel = root / "DayOutReel.luttyproj"
    cli.call("--project", day_proj, "project", "spawn", spawned_reel, "--kind", "reel", "--scope", "picked",
             without_workspace=True)
    spawned_status = cli.call("--project", spawned_reel, "project", "media", "status", without_workspace=True)
    assert [Path(item["absolutePath"]).name for item in spawned_status["items"]] == [
        "d_iphone_moment.jpg", "e_sony_moment.jpg", "f_late_pick.jpg",
        "b_iphone_mid.jpg", "c_sony_later.jpg", "a_undated.jpg",
    ], spawned_status
    assert cli.call("--project", spawned_reel, "media", "clock", "list", without_workspace=True)["offsets"] == {
        "sony|ilce-7cm2": 3600
    }


@scenario(name="media_preview_layout", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffmpeg=False, tags=("layout",))
def media_preview_layout(cli, root):
    cli.call("workspace", "init")
    # Empty library: stage tabs reserve preview controls row; Unify uses storyboard surface.
    for page in ("media", "unify"):
        cli.call("view", "page", page)
        empty = cli.call("view", "layout", "--width", 840, "--height", 700)
        stage = page != "unify"
        assert empty["surface"] == ("stage" if stage else "storyboard"), page
        assert not empty["showsFilmstrip"] and not empty["selectorCollapsed"] and not empty["lanesCollapsed"], page
        assert empty["showsPreviewControls"] == stage, page
        assert empty["previewControlsHeight"] == (34 if stage else 0), page
        assert empty["trayHeight"] == (34 + 122 if page == "unify" else 0), page
        assert empty["pictureAnchor"] == "center", page
        for key in ("mediaSelectorTop", "timelineTop", "audioLaneTop", "momentsLaneTop"):
            assert key not in empty, (page, key)

    cli.call("view", "page", "media")
    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    clip = SAMPLES / "Extra/Pacific-Arena-Cove-Stereo.mp4"
    cli.call("media", "add", photo, clip)
    cli.call("media", "select", clip)
    video = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert video["timelineHeightClass"] == "compact", video
    assert cli.call("view", "layout", "--width", 840, "--height", 860)["timelineHeightClass"] == "standard"
    assert video["filmstripHeight"] == 48 and video["usesMediaRow"] and not video["showsStyleCarousel"]
    assert video["timelineTop"] - video["transportTop"] == 34 and video["audioLaneTop"] - video["timelineTop"] == 40
    assert video["showsPreviewControls"] and video["previewControlsHeight"] == 0
    assert video["previewControlsTop"] == video["transportTop"] == video["canvasHeight"] and video["pictureAnchor"] == "center"

    # Zero-match filter keeps selector and tray anchored.
    cli.call("media", "filter", "--search", "nonexistent-xyz")
    filtered = cli.call("view", "layout", "--width", 840, "--height", 700)
    for key in ("showsFilmstrip", "filmstripHeight", "mediaSelectorTop", "canvasHeight"):
        assert filtered[key] == video[key], key
    cli.call("media", "filter", "--search", "")

    # Preview click/double-click/shortcut interactions (non-mutating).
    click = {"action": "preview-double-click", "value": None}
    play = {"action": "key", "value": {"key": "space"}}
    single = {"action": "preview-single-click", "value": None}
    assert cli.call("ui", "action", "preview-single-click")["state"]["playing"]
    paused = cli.call("ui", "action", "sequence", "--value", json.dumps([play, single]))["state"]
    assert not paused["playing"] and paused["previewMode"] == "editor"
    playing = cli.call("ui", "action", "sequence", "--value", json.dumps([play, click]))["state"]
    assert playing["playing"] and playing["previewMode"] == "fullscreen"
    assert cli.call("ui", "action", "key", "--value", '{"key":"3","command":true}')["state"]["page"] == "video"

    # Still layout + gallery grid toggle + hover look non-mutation.
    cli.call("media", "select", photo)
    layout = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert layout["showsStyleCarousel"] and layout["styleCarouselHeight"] == 132
    # A photo keeps the full strip; the clip had the slim row.
    assert layout["filmstripHeight"] == 112 and not layout["usesMediaRow"]
    assert layout["styleCarouselTop"] == video["transportTop"] - (112 - 48)
    assert layout["showsPreviewControls"] and layout["previewControlsHeight"] == 34
    assert layout["previewControlsTop"] == layout["canvasHeight"] == layout["styleCarouselTop"] - 34
    assert abs(layout["canvasHeight"] + layout["previewControlsHeight"] + layout["styleCarouselHeight"]
               + layout["filmstripHeight"] - 700) < 0.01
    before = digest(cli.workspace)
    hover = cli.call("ui", "action", "hover-look", "--value", '"warm"')["state"]
    assert hover["previewLook"] == "warm" and not hover["lookCommitted"] and digest(cli.workspace) == before

    assert cli.call("view", "gallery", "grid")["previewGallery"] == "grid"
    grid = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert grid["galleryRows"] == 2 and grid["galleryThumbnailScale"] == 0.5 and grid["canvasHeight"] == layout["canvasHeight"]

    # Representative cross-tab layout invariants (editing, automation, settings/help/updates, unify).
    cli.call("media", "select", clip)
    video_grid = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert video_grid["surface"] == "stage" and video_grid["mediaSelectorTop"] == 700 - video_grid["filmstripHeight"]
    tray_keys = ("canvasHeight", "transportTop", "timelineTop", "filmstripHeight", "mediaSelectorTop", "trayTop", "trayHeight")
    for page in ("looks", "automation", "settings", "unify"):
        assert cli.call("view", "page", page)["page"] == page
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["mediaSelectorTop"] == video_grid["mediaSelectorTop"], page
        if page == "unify":
            assert tab["surface"] == "storyboard" and tab["trayTransport"] == "storyboard" and "timelineTop" not in tab
            assert not tab["showsPreviewControls"] and "previewControlsTop" not in tab
        elif page == "settings":
            assert tab["surface"] == "stage" and not tab["lanes"] and tab["lanesCollapsed"] and "timelineTop" not in tab
            assert tab["trayHeight"] == 34 + tab["filmstripHeight"]
        else:
            assert tab["surface"] == "stage" and tab["trayTransport"] == "clip"
            for key in tray_keys:
                assert tab[key] == video_grid[key], (page, key)

    # Fullscreen on still and clip keeps controls reachable and centres picture.
    cli.call("view", "page", "media")
    cli.call("media", "select", photo)
    cli.call("view", "fullscreen", "on")
    focused = cli.call("view", "layout", "--height", 700)
    assert focused["canvasHeight"] == 700 - 34 and focused["previewControlsTop"] == 700 - 34 and focused["pictureAnchor"] == "center"
    assert not focused["showsStyleCarousel"] and not focused["showsFilmstrip"]
    cli.call("media", "select", clip)
    focused_clip = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert focused_clip["showsTransport"] and focused_clip["timelineTop"] == focused_clip["transportTop"] + 34
    assert focused_clip["showsPreviewControls"] and focused_clip["previewControlsTop"] == focused_clip["transportTop"]
    assert not focused_clip["showsInspector"] and not focused_clip["showsRail"] and focused_clip["pictureAnchor"] == "center"
    cli.call("view", "fullscreen", "off")


@scenario(name="custom_layout", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffmpeg=False, tags=("layout",))
def custom_layout(cli, root):
    """Layout preferences: selector sizes, lanes, inspector, Single/Multi, Info overlay, reset, and legacy fallback."""
    default_overlays = {"info": {"anchor": "bottomLeading", "hidden": True}}

    def layout():
        return cli.call("view", "layout", "--width", 840, "--height", 700)

    def rewrite_view(change):
        stored = json.loads(cli.workspace.read_text())
        change(stored["state"]["view"])
        cli.workspace.write_text(json.dumps(stored))

    cli.call("workspace", "init")
    assert cli.call("view", "preview", "multi")["layout"]["arrangement"] == "multi"
    empty = layout()
    assert empty["previewArrangement"] == "multi" and "multiColumns" not in empty and not empty["showsFilmstrip"]
    cli.call("view", "layout-reset")

    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    clips = [Path(shutil.copy(CHART, root / f"clip{index}.mp4")) for index in range(4)]
    cli.call("media", "add", photo, *clips)
    cli.call("media", "select", clips[0])
    default = layout()
    assert default["selector"] == "strip" and default["lanes"] and default["previewArrangement"] == "single"
    assert default["multiPerPage"] == 4 and default["overlays"] == default_overlays
    assert default["showsInspector"] and default["filmstripHeight"] == 48 and default["side"] == "left"
    assert default["statusTrays"] == "split" and default["inspectorWidth"] is None
    assert set(default["infoArea"].keys()) == {"identity", "scope", "applied", "mode", "progress", "recovery", "version"}
    assert default["infoArea"]["identity"]["fileName"] == clips[0].name and default["infoArea"]["identity"]["muted"] is False

    # Representative selector sizes across stage, storyboard, and lanes-hidden surfaces.
    for size in ("hidden", "rows", "grid"):
        assert cli.call("view", "selector", size)["layout"]["selector"] == size
        for page in ("media", "unify", "settings"):
            cli.call("view", "page", page)
            tab = layout()
            assert tab["selector"] == size and tab["selectorCollapsed"] == (size == "hidden"), (size, page)
            if size == "hidden":
                assert not tab["showsFilmstrip"] and tab["filmstripHeight"] == 0 and "mediaSelectorTop" not in tab
            elif size == "rows":
                assert tab["filmstripHeight"] == 112 and tab["galleryRows"] == 2
            else:
                assert abs(tab["filmstripHeight"] - 0.45 * 700) < 0.01 and tab["gridFraction"] == 0.45
                assert tab["canvasHeight"] >= 120
            assert tab["pictureAnchor"] == "center", (size, page)
        cli.call("view", "page", "media")

    assert cli.call("view", "selector", "grid", "--fraction", 0.8)["layout"]["gridFraction"] == 0.8
    assert layout()["canvasHeight"] == 120
    cli.call("view", "selector", "grid", "--fraction", 0.9, expected=("E_USAGE", 2))
    cli.call("view", "selector", "huge", expected=("E_USAGE", 2))
    assert cli.call("view", "selector", "strip", "--video", "full")["layout"]["fullStripForVideo"]
    assert layout()["filmstripHeight"] == 112 and layout()["fullStripForVideo"]
    cli.call("view", "selector", "strip", "--video", "tall", expected=("E_USAGE", 2))
    cli.call("view", "selector", "grid", "--video", "full", expected=("E_USAGE", 2))
    assert not cli.call("view", "selector", "strip", "--video", "row")["layout"]["fullStripForVideo"]

    # Lanes, moments lane stacking, pictureAnchor render parity, and inspector toggle.
    moment_id = cli.call("media", "moments", "add", "0.75", "--start", "0.25", "--end", "1.25")["moment"]["id"]
    with_moments = layout()
    assert with_moments["momentsLaneHeight"] == 24 and with_moments["trayHeight"] == 156 + 48
    cli.call("media", "moments", "remove", moment_id)

    on_tray, centred = root / "on-tray.png", root / "centred.png"
    assert cli.call("view", "render", on_tray, "--width", 320, "--height", 320)["height"] == 320
    assert not cli.call("view", "lanes", "off")["layout"]["lanes"]
    cli.call("view", "selector", "hidden")
    bare = layout()
    assert bare["pictureAnchor"] == "center" and bare["selectorCollapsed"] and bare["lanesCollapsed"]
    assert cli.call("view", "render", centred, "--width", 320, "--height", 320)["height"] == 320
    assert digest(centred) == digest(on_tray)
    cli.call("view", "lanes", "toggle")
    cli.call("view", "selector", "strip")
    cli.call("view", "lanes", "maybe", expected=("E_USAGE", 2))

    # Multi preview arrangement, paging, per-page, and non-mutating UI actions.
    cli.call("view", "preview", "multi")
    cli.call("media", "select", photo, *clips)
    five = layout()
    assert five["multiColumns"] == 2 and five["multiRows"] == 2 and five["multiPages"] == 2 and len(five["multiFiles"]) == 4
    assert cli.call("view", "preview", "multi", "--page", 2)["multiPage"] == 2
    assert len(layout()["multiFiles"]) == 1
    assert cli.call("view", "preview", "multi", "--per-page", 6)["layout"]["multiPerPage"] == 6
    assert layout()["multiPages"] == 1
    cli.call("view", "preview", "multi", "--per-page", 5, expected=("E_USAGE", 2))
    cli.call("view", "preview", "multi", "--page", 0, expected=("E_USAGE", 2))
    cli.call("view", "preview", "multi", "--per-page", 4)

    before = digest(cli.workspace)
    assert cli.call("ui", "action", "multi-page", "--value", '"next"')["state"]["multiPage"] == 2
    assert cli.call("ui", "action", "set-arrangement", "--value", '"single"')["state"]["previewArrangement"] == "single"
    assert not cli.call("ui", "action", "toggle-lanes")["state"]["lanes"]
    assert not cli.call("ui", "action", "toggle-inspector")["state"]["inspector"]
    cli.call("ui", "action", "set-selector", "--value", '"huge"', expected=("E_USAGE", 2))
    assert digest(cli.workspace) == before

    # Info overlay + gallery alias + layout-reset.
    info = {"anchor": "top", "hidden": False}
    assert cli.call("view", "overlay", "info", "--anchor", "top", "--hidden", "off")["layout"]["overlays"] == {"info": info}
    cli.call("view", "overlay", "controls", "--anchor", "bottomLeading", "--hidden", "on", expected=("E_USAGE", 2))
    assert cli.call("view", "gallery", "grid")["layout"]["selector"] == "rows"
    reset = cli.call("view", "layout-reset")
    assert reset["layout"]["selector"] == "strip" and reset["layout"]["overlays"] == default_overlays

    # Wave 2: --inspector-width clamping, appearance.layout.side, Settings lanes override & Inspector auto-reveal.
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "420")["inspectorWidth"] == 420
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "200")["inspectorWidth"] == 300
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "auto")["inspectorWidth"] is None
    cli.call("view", "layout", "--inspector-width", "wide", expected=("E_USAGE", 2))

    cli.call("settings", "set", "appearance.layout.side", "right", without_workspace=True)
    assert layout()["side"] == "right"
    assert cli.call("ui", "action", "reset-ui")["state"]["side"] == "left"
    cli.call("settings", "reset", "appearance.layout.side", without_workspace=True)

    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    cli.call("view", "page", "settings")
    settings_layout = layout()
    assert settings_layout["showsInspector"] is True and settings_layout["lanes"] is False and settings_layout["infoArea"]["identity"]["muted"] is True
    cli.call("view", "lanes", "toggle")
    assert layout()["lanes"] is True
    cli.call("view", "page", "media")
    assert layout()["showsInspector"] is False

    # Legacy workspace & tolerant fallback on invalid stored values.
    rewrite_view(lambda view: view.update(layout={"selector": "huge", "gridFraction": 5, "lanes": "no",
                                                  "overlays": {"info": {"anchor": "top"},
                                                               "controls": {"anchor": "bottom", "hidden": True}}}))
    tolerant = layout()
    assert tolerant["selector"] == "strip" and tolerant["lanes"]
    assert tolerant["overlays"] == {"info": {"anchor": "top", "hidden": True}}
