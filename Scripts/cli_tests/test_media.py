"""Media library, concurrency, analyse-on-open, places, versions, missing, culling, and layout scenarios."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from .fixtures import write_jpeg_with_camera, write_jpeg_with_gps, write_png
from .harness import CHART, PHOTO, ROOT, SAMPLES, WARM, digest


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


def concurrent(cli, root):
    cli.call("workspace", "init")
    cases = [root / f"{index}.mp4" for index in range(8)]
    for case in cases:
        shutil.copy(CHART, case)
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda path: cli.call("media", "add", path), cases))
    assert cli.call("media", "list")["count"] == len(cases)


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

    # Scripts/media_versions.py inspection script runs cleanly against the folder.
    script_out = subprocess.run(
        [sys.executable, str(ROOT / "Scripts" / "media_versions.py"), "--cli", str(cli.binary), str(folder)],
        capture_output=True, text=True, timeout=60, env={**os.environ, **env_cache},
    )
    assert script_out.returncode == 0, script_out.stderr
    assert "01-keeper.mov" in script_out.stdout and "03-trim.mov" in script_out.stdout, script_out.stdout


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
    relinked = cli.call("media", "missing", "relink", a, replacement)
    assert relinked["old"] == str(a.resolve()) and relinked["new"] == str(replacement.resolve())
    pending_history = cli.call("history", "list")
    assert len(pending_history["redo"]) == 1, pending_history
    assert pending_history["redo"][0]["files"] == [str(replacement.resolve())], pending_history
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
    dismissed_one = cli.call("media", "missing", "dismiss", b)
    assert dismissed_one["dismissed"] == [str(b.resolve())]
    assert set(dismissed_one["remaining"]) == {str(c.resolve()), str(d.resolve())}
    assert cli.call("media", "missing", "list")["count"] == 2

    undone = cli.call("history", "undo")
    assert undone["action"] == "undo", undone
    assert undone["edits"][0]["files"] == [str(replacement.resolve())], undone
    cli.call("history", "redo")
    assert cli.call("grade", "show", "--file", replacement)["look"] == "warm"

    write_jpeg_with_camera(b, make="Sony", model="ILCE-7M4")
    relinked_to_dismissed = cli.call("media", "missing", "relink", d, b)
    assert relinked_to_dismissed["new"] == str(b.resolve())
    assert cli.call("media", "missing", "list")["count"] == 1

    # Dismiss all remaining missing items (`c`).
    dismissed_all = cli.call("media", "missing", "dismiss", "--all")
    assert dismissed_all["dismissed"] == [str(c.resolve())]
    assert dismissed_all["remaining"] == []
    assert cli.call("media", "missing", "list")["count"] == 0

    # Relink a missing path that exists only in decisions/marks (not in `state.files`):
    # replacement must be added to `state.files` so `grade show --file <replacement>` succeeds.
    orphan_path = str((media_dir / "orphan-only.jpg").resolve())
    ws_data = json.loads(cli.workspace.read_text())
    ws_data["state"].setdefault("decisions", {})[orphan_path] = {
        "input": "display", "look": "vibrant", "strength": 1, "crop": "original", "auto": "default"
    }
    ws_data["state"].setdefault("marks", {})[orphan_path] = "pick"
    cli.workspace.write_text(json.dumps(ws_data))

    orphan_relink = cli.call("media", "missing", "relink", orphan_path, orphan_replacement)
    assert orphan_relink["old"] == orphan_path and orphan_relink["new"] == str(orphan_replacement.resolve())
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
        {"action": "unify", "value": {"add": [str(replacement.resolve())]}},
        {"action": "history", "value": "on"},
    ]))["state"]
    assert unify_history["page"] == "unify"
    assert unify_history["historyTray"]["open"] is True
    assert unify_history["historyTray"]["document"] == "reel"
    assert unify_history["historyTray"]["canUndo"] is True

    # `ui action jobs` counts active, paused, and failed jobs and emits structured job rows (UX-285).
    ws_data = json.loads(cli.workspace.read_text())
    sample_file = str(replacement.resolve())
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

    # Dry-run auto-pick writes nothing to the workspace and matches CullActions.autoPickPreview counts
    dry_pick = cli.call("media", "cull", "auto-pick", "--dry-run")
    assert dry_pick["dryRun"] is True and dry_pick["changedCount"] >= 2, dry_pick
    assert dry_pick["pickCount"] + dry_pick["rejectCount"] == dry_pick["changedCount"], dry_pick
    assert dry_pick["pickCount"] >= 1 and dry_pick["rejectCount"] >= 1, dry_pick
    assert digest(cli.workspace) == before_analyze

    # Real auto-pick applies marks as one undoable media history entry
    picked = cli.call("media", "cull", "auto-pick")
    assert picked["dryRun"] is False and picked["changedCount"] == dry_pick["changedCount"], picked
    picks = cli.call("media", "list", "--mark", "pick")
    rejects = cli.call("media", "list", "--mark", "reject")
    assert picks["count"] >= 1 and rejects["count"] >= 1, (picks, rejects)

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

    # Headless UI action keyboard marking: P -> X -> undo restores Pick, and P is gated off Picture
    cli.call("media", "select", sharp_1)
    key = lambda **value: {"action": "key", "value": value}
    mark_seq = [
        key(key="p"),
        key(key="x"),
        {"action": "history", "value": {"direction": "undo"}},
    ]
    ui_marked = cli.call("ui", "action", "sequence", "--value", json.dumps(mark_seq))["state"]
    assert ui_marked["mark"] == "pick", ui_marked
    assert [e["label"] for e in ui_marked["history"]] == ["Mark Pick", "Mark Reject"], ui_marked["history"]
    assert [e["isApplied"] for e in ui_marked["history"]] == [True, False], ui_marked["history"]

    picture_mark_seq = [
        key(key="3", command=True),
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
    palette_stacks = cli.call("palette", "search", "Group Burst Stacks")
    stacks_entry = next(e for e in palette_stacks if e["title"] == "Group Burst Stacks")
    assert stacks_entry["enabled"] is False and stacks_entry["disabledReason"] == "Only in Cull mode", stacks_entry

    cull_on = cli.call("ui", "action", "cull-mode", "--value", "on")["state"]
    assert cull_on["cull"]["enabled"] is True and cull_on["cull"]["active"] is True, cull_on
    assert cull_on["cull"]["groupCount"] == grouped["groupCount"], cull_on
    assert digest(cli.workspace) == before_ui

    # Cull mode sequence: ⌥C -> P (marks sharp_1 Pick & advances past collapsed burst stack) -> X -> undo
    cull_p_seq = [
        key(key="c", option=True),
        key(key="p"),
    ]
    after_p = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_p_seq))["state"]
    assert after_p["cull"]["active"] is True and after_p["cull"]["autoAdvance"] is True, after_p
    assert after_p["marks"].get(str(sharp_1)) == "pick", after_p
    second_item = after_p["current"]
    assert second_item is not None and second_item not in member_files, (second_item, member_files)

    cull_pxu_seq = [
        key(key="c", option=True),
        key(key="p"),
        key(key="x"),
        {"action": "history", "value": {"direction": "undo"}},
    ]
    after_undo = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_pxu_seq))["state"]
    assert after_undo["marks"] == {str(sharp_1): "pick"}, after_undo
    assert [e["label"] for e in after_undo["history"]] == ["Mark Pick", "Mark Reject"], after_undo["history"]
    assert [e["isApplied"] for e in after_undo["history"]] == [True, False], after_undo["history"]
    assert digest(cli.workspace) == before_ui

    # G toggles stacks only in Cull mode (turning stacks off steps to sharp_2 next); F and I toggle loupe and overlay
    cull_toggles_seq = [
        key(key="c", option=True),
        key(key="g"),
        key(key="f"),
        key(key="i"),
        key(key="p"),
    ]
    toggled = cli.call("ui", "action", "sequence", "--value", json.dumps(cull_toggles_seq))["state"]
    assert toggled["cull"]["stacks"] is False, toggled
    assert toggled["cull"]["faceLoupe"] is False, toggled
    assert toggled["cull"]["overlay"] is False, toggled
    assert toggled["current"] == str(sharp_2), toggled
    assert toggled["marks"] == {str(sharp_1): "pick"}, toggled

    # ⌥Space is declined on the burst best, works after ⌥→/⌥← steps to another member in the group
    best_file = pair_groups[0]["best"]
    cli.call("media", "select", best_file)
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


def media_preview_layout(cli, root):
    cli.call("workspace", "init")
    # Empty library: no selector, no collapse state, and only stage tabs reserve the preview controls row.
    for page in ("media", "unify", "generation", "automation"):
        cli.call("view", "page", page)
        empty = cli.call("view", "layout", "--width", 840, "--height", 700)
        stage = page != "unify"
        assert empty["surface"] == ("stage" if stage else "storyboard"), page
        assert not empty["showsFilmstrip"] and not empty["selectorCollapsed"] and not empty["lanesCollapsed"], page
        assert empty["showsPreviewControls"] == stage, page
        assert empty["previewControlsHeight"] == (34 if stage else 0), page
        assert empty["trayHeight"] == (34 + 122 if page == "unify" else 0), page
        assert empty["pictureAnchor"] == ("bottom" if page == "unify" else "center"), page
        for key in ("mediaSelectorTop", "timelineTop", "audioLaneTop", "momentsLaneTop"):
            assert key not in empty, (page, key)
    cli.call("view", "page", "media")
    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    clip = SAMPLES / "Extra/Pacific-Arena-Cove-Stereo.mp4"
    cli.call("media", "add", photo, clip)
    cli.call("media", "select", clip)
    video = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert video["timelineHeightClass"] == "compact", video
    tall_video = cli.call("view", "layout", "--width", 840, "--height", 860)
    assert tall_video["timelineHeightClass"] == "standard", tall_video
    # Filtering the library down to zero items keeps the selector and tray anchored.
    cli.call("media", "filter", "--search", "nonexistent-xyz")
    filtered = cli.call("view", "layout", "--width", 840, "--height", 700)
    for key in ("showsFilmstrip", "filmstripHeight", "mediaSelectorTop", "canvasHeight"):
        assert filtered[key] == video[key], key
    cli.call("media", "filter", "--search", "")
    assert video["filmstripHeight"] >= 88 and not video["showsStyleCarousel"]
    assert video["timelineTop"] - video["transportTop"] == 34
    # The preview's controls sit below the canvas, at the end of a clip's transport row.
    assert video["showsPreviewControls"] and video["previewControlsHeight"] == 0
    assert video["previewControlsTop"] == video["transportTop"] == video["canvasHeight"]
    assert video["audioLaneTop"] - video["timelineTop"] == 40
    # The tray shows the lanes and the selector, so the picture sits on the transport row.
    assert video["pictureAnchor"] == "bottom"
    click = {"action": "preview-double-click", "value": None}
    play = {"action": "key", "value": {"key": "space"}}
    single = {"action": "preview-single-click", "value": None}
    assert cli.call("ui", "action", "preview-single-click")["state"]["playing"]
    paused = cli.call("ui", "action", "sequence", "--value", json.dumps([play, single]))["state"]
    assert not paused["playing"] and paused["previewMode"] == "editor"
    two_singles = cli.call("ui", "action", "sequence", "--value", json.dumps([single, single]))["state"]
    assert not two_singles["playing"] and two_singles["previewMode"] == "editor"
    playing = cli.call("ui", "action", "sequence", "--value", json.dumps([play, click]))["state"]
    assert playing["playing"] and playing["previewMode"] == "fullscreen"
    assert cli.call("ui", "action", "preview-double-click")["state"]["previewMode"] == "fullscreen"
    assert cli.call("ui", "action", "sequence", "--value", json.dumps([click, click]))["state"]["previewMode"] == "editor"
    audio = cli.call("ui", "action", "key", "--value", '{"key":"4","command":true}')
    assert audio["state"]["page"] == "audio"
    # Hidden Scheme 1 compatibility alias (⌘0) still routes to Audio when unmapped.
    assert cli.call("ui", "action", "key", "--value", '{"key":"0","command":true}')["state"]["page"] == "audio"
    assert cli.call("view", "page", "audio")["page"] == "audio"
    assert cli.call("ui", "action", "preview-double-click")["state"]["previewMode"] == "editor"
    cli.call("view", "page", "media")
    cli.call("media", "select", photo)
    assert not cli.call("ui", "action", "preview-single-click")["state"]["playing"]
    layout = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert layout["showsStyleCarousel"] and layout["styleCarouselHeight"] > 100
    assert layout["styleCarouselTop"] == video["transportTop"]
    assert layout["filmstripHeight"] == video["filmstripHeight"]
    assert layout["styleCarouselHeight"] == 132
    # A still has no transport row, so the controls get a row of their own between the canvas and the style shelf.
    assert layout["showsPreviewControls"] and layout["previewControlsHeight"] == 34
    assert layout["previewControlsTop"] == layout["canvasHeight"] == layout["styleCarouselTop"] - 34
    assert abs(layout["canvasHeight"] + layout["previewControlsHeight"] + layout["styleCarouselHeight"]
               + layout["filmstripHeight"] - 700) < 0.01
    assert layout["pictureAnchor"] == "bottom"
    before = digest(cli.workspace)
    hover = cli.call("ui", "action", "hover-look", "--value", '"warm"')["state"]
    assert hover["previewLook"] == "warm" and not hover["lookCommitted"]
    assert digest(cli.workspace) == before
    assert cli.call("ui", "action", "toggle-media-grid")["state"]["previewGallery"] == "grid"
    assert cli.call("view", "gallery", "grid")["previewGallery"] == "grid"
    grid = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert grid["previewGallery"] == "grid"
    assert grid["filmstripHeight"] == layout["filmstripHeight"] and grid["canvasHeight"] == layout["canvasHeight"]
    assert layout["galleryRows"] == 1 and layout["galleryThumbnailScale"] == 1
    assert grid["galleryRows"] == 2 and grid["galleryThumbnailScale"] == 0.5
    cli.call("media", "select", clip)
    video_grid = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert video_grid["filmstripHeight"] == video["filmstripHeight"]
    assert video_grid["timelineTop"] == video["timelineTop"] and video_grid["galleryRows"] == 2
    # Every editing tab shares one stage: the transport and media selector keep their place across tabs.
    assert video_grid["surface"] == "stage" and video_grid["mediaSelectorTop"] == 700 - video_grid["filmstripHeight"]
    for page in ("looks", "picture", "audio", "text", "export"):
        cli.call("view", "page", page)
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["surface"] == "stage" and tab["previewGallery"] == "grid"
        for key in ("canvasHeight", "transportTop", "timelineTop", "filmstripHeight", "mediaSelectorTop"):
            assert tab[key] == video_grid[key], (page, key)
    assert cli.call("ui", "action", "toggle-media-grid")["state"]["previewGallery"] == "filmstrip"
    cli.call("view", "gallery", "grid")
    cli.call("media", "select", photo)
    still_export = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert not still_export["showsStyleCarousel"] and still_export["mediaSelectorTop"] == video_grid["mediaSelectorTop"]
    assert still_export["canvasHeight"] == layout["canvasHeight"] + layout["styleCarouselHeight"]
    # One tray on every tab, not only the editing tabs: the media selector never moves, and the transport keeps
    # its place for the same media. Unify routes the transport to its storyboard and drops the clip lanes.
    tray_keys = ("canvasHeight", "transportTop", "timelineTop", "filmstripHeight", "mediaSelectorTop",
                 "trayTop", "trayHeight")
    other_tabs = ("media", "looks", "picture", "audio", "text", "export",
                  "batch", "generation", "automation", "settings", "help", "updates")
    cli.call("media", "select", clip)
    for page in other_tabs:
        assert cli.call("view", "page", page)["page"] == page
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["trayTransport"] == "clip" and tab["previewGallery"] == "grid", page
        assert tab["traySelector"] == "choose", page
        # Plan 57 E: every non-Unify tab shows the shared preview stage and its inline controls on a clip's transport.
        assert tab["surface"] == "stage", page
        assert tab["showsPreviewControls"] and tab["previewControlsHeight"] == 0, page
        assert tab.get("previewControlsTop") == tab["transportTop"], page
        if page in ("settings", "help", "updates"):
            # Plan 57 UX-020: Settings, Help, and Updates start with clip lanes hidden without mutating stored lanes.
            assert not tab["lanes"] and not tab["showsLanes"] and tab["lanesCollapsed"], page
            assert "timelineTop" not in tab and tab["mediaSelectorTop"] == video_grid["mediaSelectorTop"], page
            assert tab["filmstripHeight"] == video_grid["filmstripHeight"], page
            assert tab["trayHeight"] == 34 + tab["filmstripHeight"], page
        else:
            if page in ("generation", "automation"):
                assert tab["audioLaneTop"] == tab["timelineTop"] + 40, page
                assert tab["audioLaneTop"] + 58 == tab["mediaSelectorTop"], page
            for key in tray_keys:
                assert tab[key] == video_grid[key], (page, key)
    assert cli.call("view", "page", "unify")["page"] == "unify"
    unify = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert unify["surface"] == "storyboard" and unify["trayTransport"] == "storyboard"
    assert unify["traySelector"] == "storyboardMembership" and "timelineTop" not in unify
    assert unify["mediaSelectorTop"] == video_grid["mediaSelectorTop"]
    assert unify["transportTop"] == unify["mediaSelectorTop"] - (34 + 122)
    assert not unify["showsPreviewControls"] and "previewControlsTop" not in unify
    cli.call("media", "select", photo)
    for page in other_tabs:
        cli.call("view", "page", page)
        tab = cli.call("view", "layout", "--width", 840, "--height", 700)
        assert tab["trayTransport"] == "none" and "transportTop" not in tab, page
        assert tab["mediaSelectorTop"] == video_grid["mediaSelectorTop"], page
        assert tab["trayTop"] == tab["mediaSelectorTop"] and tab["trayHeight"] == tab["filmstripHeight"], page
        # Plan 57 UX-020: still PhotoStyleCarousel shows on Media and Styles in Single preview.
        assert tab["showsStyleCarousel"] == (page in ("media", "looks")), page
        assert tab["surface"] == "stage", page
        assert tab["showsPreviewControls"] and tab["previewControlsHeight"] == 34, page
        assert tab.get("previewControlsTop") == tab["canvasHeight"], page
        if page not in ("media", "looks"):
            assert tab["canvasHeight"] == layout["canvasHeight"] + layout["styleCarouselHeight"], page
    cli.call("view", "page", "unify")
    assert cli.call("view", "layout", "--width", 840, "--height", 700)["mediaSelectorTop"] == video_grid["mediaSelectorTop"]
    # The selector toggle belongs to the shared tray, so it works away from the editing tabs too.
    assert cli.call("ui", "action", "toggle-media-grid")["state"]["previewGallery"] == "filmstrip"
    cli.call("view", "gallery", "grid")
    cli.call("view", "page", "media")
    cli.call("media", "select", photo)
    cli.call("view", "fullscreen", "on")
    focused = cli.call("view", "layout", "--height", 700)
    # Full screen keeps the controls row, so Exit Full Screen stays in reach for a still as it does for a clip.
    assert focused["canvasHeight"] == 700 - 34 and focused["previewControlsTop"] == 700 - 34
    assert not focused["showsStyleCarousel"] and not focused["showsFilmstrip"]
    # Full screen centres the picture.
    assert focused["pictureAnchor"] == "center"
    # Full screen on a clip keeps the transport, lanes, and inline preview controls while hiding chrome and selector.
    cli.call("view", "fullscreen", "off")
    cli.call("media", "select", clip)
    cli.call("view", "fullscreen", "on")
    focused_clip = cli.call("view", "layout", "--width", 840, "--height", 700)
    assert focused_clip["showsTransport"] and focused_clip["timelineTop"] == focused_clip["transportTop"] + 34
    assert focused_clip["audioLaneTop"] == focused_clip["timelineTop"] + 40
    assert focused_clip["showsPreviewControls"] and focused_clip["previewControlsTop"] == focused_clip["transportTop"]
    assert focused_clip["previewControlsHeight"] == 0
    assert not focused_clip["showsInspector"] and not focused_clip["showsRail"]
    assert not focused_clip["showsFilmstrip"] and not focused_clip["selectorCollapsed"]
    assert focused_clip["pictureAnchor"] == "center"
    cli.call("view", "fullscreen", "off")


def custom_layout(cli, root):
    """Layout preferences: selector sizes, lanes, inspector, Single and Multi, the Info overlay, reset and the gallery
    alias."""
    pages = ("media", "looks", "picture", "audio", "text", "export", "unify", "batch", "generation", "automation",
             "settings", "help", "updates")
    # Info is the only overlay: the preview's controls sit in a row below the preview and do not move.
    default_overlays = {"info": {"anchor": "bottomLeading", "hidden": True}}

    def layout():
        return cli.call("view", "layout", "--width", 840, "--height", 700)

    def stored_view():
        return json.loads(cli.workspace.read_text())["state"]["view"]

    def rewrite_view(change):
        stored = json.loads(cli.workspace.read_text())
        change(stored["state"]["view"])
        cli.workspace.write_text(json.dumps(stored))

    cli.call("workspace", "init")
    # No media: Multi has nothing to show.
    assert cli.call("view", "preview", "multi")["layout"]["arrangement"] == "multi"
    empty = layout()
    assert empty["previewArrangement"] == "multi" and "multiColumns" not in empty and not empty["showsFilmstrip"]
    cli.call("view", "selector", "hidden")
    empty_hidden = layout()
    assert not empty_hidden["showsFilmstrip"] and not empty_hidden["selectorCollapsed"]
    assert empty_hidden["pictureAnchor"] == "center"
    cli.call("view", "layout-reset")

    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    clips = [Path(shutil.copy(CHART, root / f"clip{index}.mp4")) for index in range(4)]
    cli.call("media", "add", photo, *clips)
    cli.call("media", "select", clips[0])
    default = layout()
    assert default["selector"] == "strip" and default["lanes"] and default["previewArrangement"] == "single"
    assert default["previewGallery"] == "filmstrip" and default["galleryRows"] == 1
    assert default["multiPerPage"] == 4 and default["overlays"] == default_overlays
    assert default["showsInspector"] and "gridFraction" not in default and "multiColumns" not in default
    assert default["filmstripHeight"] == 112 and default["timelineTop"] - default["transportTop"] == 34
    assert not default["selectorCollapsed"] and not default["lanesCollapsed"]
    assert default["showsPreviewControls"] and default["previewControlsTop"] == default["transportTop"]
    assert default["side"] == "left" and default["inspectorWidth"] is None
    assert default["statusTrays"] == "split"
    info_area = default["infoArea"]
    assert set(info_area.keys()) == {"identity", "scope", "applied", "mode", "progress", "recovery", "version"}, info_area
    assert info_area["identity"]["fileName"] == clips[0].name and info_area["identity"]["muted"] is False
    assert isinstance(info_area["version"], str) and info_area["version"]

    # The selector keeps its place on every tab, at every size. The grid takes its share of the column and the
    # canvas keeps at least 120 points.
    for size in ("hidden", "strip", "rows", "grid"):
        assert cli.call("view", "selector", size)["layout"]["selector"] == size
        reference = None
        for page in pages:
            cli.call("view", "page", page)
            tab = layout()
            assert tab["selector"] == size, (size, page)
            # Hidden takes no room. `selectorCollapsed` says the status line offers Show Media to bring it back.
            assert tab["selectorCollapsed"] == (size == "hidden"), (size, page)
            if size == "hidden":
                assert not tab["showsFilmstrip"] and tab["filmstripHeight"] == 0, page
                assert "mediaSelectorTop" not in tab, page
                assert "galleryRows" not in tab and "galleryThumbnailScale" not in tab, page
            else:
                assert tab["mediaSelectorTop"] + tab["filmstripHeight"] == 700, (size, page)
            if size in ("strip", "rows"):
                assert tab["filmstripHeight"] == 112 and tab["galleryRows"] == (1 if size == "strip" else 2), page
            if size == "grid":
                assert abs(tab["filmstripHeight"] - 0.45 * 700) < 0.01 and tab["gridFraction"] == 0.45, page
                assert tab["canvasHeight"] >= 120 and "galleryRows" not in tab, page
            reference = reference or tab
            assert tab["filmstripHeight"] == reference["filmstripHeight"], (size, page)
            assert abs(tab["trayTop"] + tab["trayHeight"] - 700) < 0.01, (size, page)
            # Clip lanes start hidden on Settings/Help/Updates (UX-020), so hiding the selector on those tabs centres
            # the picture. Unify shows its own NLE timeline lanes (`122 pt`), keeping the picture anchored at bottom.
            lanes_hidden_tab = page in ("settings", "help", "updates")
            assert tab["pictureAnchor"] == ("center" if size == "hidden" and lanes_hidden_tab else "bottom"), (size, page)
            if page in ("settings", "help", "updates"):
                assert not tab["lanes"] and tab["lanesCollapsed"], (size, page)
            if not lanes_hidden_tab and page != "unify":
                for key in ("canvasHeight", "trayTop", "trayHeight", "transportTop", "timelineTop"):
                    assert tab[key] == reference[key], (size, page, key)
        cli.call("view", "page", "media")
    hidden_selector = cli.call("view", "selector", "hidden")
    assert hidden_selector["layout"]["selector"] == "hidden"
    hidden = layout()
    assert hidden["canvasHeight"] == 700 - 132 and hidden["trayHeight"] == 132 and hidden["selectorCollapsed"]
    tall = cli.call("view", "selector", "grid", "--fraction", 0.8)
    assert tall["layout"]["gridFraction"] == 0.8
    squeezed = layout()
    assert squeezed["canvasHeight"] == 120 and squeezed["filmstripHeight"] == 700 - 132 - 120
    cli.call("view", "selector", "grid", "--fraction", 0.9, expected=("E_USAGE", 2))
    cli.call("view", "selector", "huge", expected=("E_USAGE", 2))
    cli.call("view", "selector", "strip")

    # Lanes off keeps the transport row and drops the moments, video and audio lanes.
    assert not cli.call("view", "lanes", "off")["layout"]["lanes"]
    lanes_off = layout()
    assert not lanes_off["lanes"] and lanes_off["showsTransport"] and lanes_off["trayHeight"] == 34 + 112
    # The transport row stays, with the preview's controls; `lanesCollapsed` says the status line offers Show Timeline.
    assert lanes_off["lanesCollapsed"] and lanes_off["previewControlsTop"] == lanes_off["transportTop"]
    assert lanes_off["transportTop"] == lanes_off["mediaSelectorTop"] - 34
    assert lanes_off["mediaSelectorTop"] == default["mediaSelectorTop"]
    for key in ("timelineTop", "audioLaneTop", "momentsLaneTop"):
        assert key not in lanes_off, key
    cli.call("view", "page", "unify")
    storyboard = layout()
    # Unify's transport supports collapsible NLE lanes, so turning lanes off collapses them just like clips.
    assert storyboard["transportTop"] == lanes_off["transportTop"] and storyboard["lanesCollapsed"]
    cli.call("view", "page", "media")
    assert cli.call("view", "lanes", "toggle")["layout"]["lanes"]
    restored_lanes = layout()
    assert restored_lanes["timelineTop"] == default["timelineTop"] and not restored_lanes["lanesCollapsed"]
    cli.call("view", "lanes", "maybe", expected=("E_USAGE", 2))

    # Moments lane stacks above the video and audio lanes when lanes are on, hides when lanes are off or on Unify,
    # and disappears when every moment is dismissed.
    moment_id = cli.call("media", "moments", "add", "0.75", "--start", "0.25", "--end", "1.25")["moment"]["id"]
    with_moments = layout()
    assert with_moments["momentsLaneHeight"] == 24
    assert with_moments["momentsLaneTop"] == with_moments["transportTop"] + 34
    assert with_moments["timelineTop"] == with_moments["momentsLaneTop"] + 24
    assert with_moments["audioLaneTop"] == with_moments["timelineTop"] + 40
    assert with_moments["audioLaneTop"] + 58 == with_moments["mediaSelectorTop"]
    assert with_moments["trayHeight"] == 156 + 112
    cli.call("view", "lanes", "off")
    moments_lanes_off = layout()
    for key in ("momentsLaneTop", "momentsLaneHeight", "timelineTop", "audioLaneTop"):
        assert key not in moments_lanes_off, key
    assert moments_lanes_off["trayHeight"] == 34 + 112 and moments_lanes_off["lanesCollapsed"]
    cli.call("view", "lanes", "on")
    cli.call("view", "page", "unify")
    moments_unify = layout()
    for key in ("momentsLaneTop", "momentsLaneHeight", "timelineTop", "audioLaneTop"):
        assert key not in moments_unify, key
    assert moments_unify["trayHeight"] == 34 + 122 + 112
    cli.call("view", "page", "media")
    cli.call("media", "moments", "set", moment_id, "--state", "dismissed")
    moments_dismissed = layout()
    assert "momentsLaneTop" not in moments_dismissed and "momentsLaneHeight" not in moments_dismissed
    assert moments_dismissed["timelineTop"] == moments_dismissed["transportTop"] + 34
    assert moments_dismissed["trayHeight"] == 132 + 112
    cli.call("media", "moments", "remove", moment_id)

    # Plan 57: the picture sits on the tray while it shows the lanes or the selector, and is centred when both are
    # hidden and in full screen. `view render` places it by the same decision; the square canvas letterboxes the clip.
    assert default["pictureAnchor"] == lanes_off["pictureAnchor"] == restored_lanes["pictureAnchor"] == "bottom"
    on_tray, centred, full, back = (root / f"{name}.png" for name in ("on-tray", "centred", "full-screen", "back"))

    def render(path):
        assert cli.call("view", "render", path, "--width", 320, "--height", 320)["height"] == 320

    render(on_tray)
    cli.call("view", "lanes", "off")
    cli.call("view", "selector", "hidden")
    bare = layout()
    assert bare["pictureAnchor"] == "center" and bare["selectorCollapsed"] and bare["lanesCollapsed"]
    render(centred)
    assert digest(centred) != digest(on_tray)
    # Either region alone puts it back on the tray.
    cli.call("view", "lanes", "on")
    assert layout()["pictureAnchor"] == "bottom"
    cli.call("view", "lanes", "off")
    cli.call("view", "selector", "strip")
    assert layout()["pictureAnchor"] == "bottom"
    cli.call("view", "lanes", "on")
    cli.call("view", "fullscreen", "on")
    assert layout()["pictureAnchor"] == "center"
    render(full)
    assert digest(full) == digest(centred)
    cli.call("view", "fullscreen", "off")
    render(back)
    assert digest(back) == digest(on_tray)

    # The inspector hides; the rail stays.
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    no_inspector = layout()
    assert not no_inspector["showsInspector"] and no_inspector["showsRail"]
    assert no_inspector["canvasHeight"] == default["canvasHeight"]
    assert cli.call("view", "inspector", "toggle")["layout"]["inspector"]
    assert layout()["showsInspector"]

    # Multi shows the selection in library order, a page at a time, on the stage tabs only.
    cli.call("view", "preview", "multi")
    one = layout()
    assert one["previewArrangement"] == "multi" and "multiColumns" not in one
    cli.call("media", "select", clips[3], clips[1])
    two = layout()
    assert two["multiColumns"] == 2 and two["multiRows"] == 1 and two["multiPages"] == 1 and two["multiPage"] == 1
    assert two["multiFiles"] == [str(clips[1]), str(clips[3])]
    cli.call("media", "select", photo, *clips)
    five = layout()
    assert five["multiColumns"] == 2 and five["multiRows"] == 2 and five["multiPages"] == 2
    assert len(five["multiFiles"]) == 4 and len(five["multiCells"]) == 4
    for x, y, width, height in five["multiCells"]:
        assert x >= 0 and y >= 0 and x + width <= 840.01 and y + height <= five["canvasHeight"] + 0.01
    assert cli.call("view", "preview", "multi", "--page", 2)["multiPage"] == 2
    second = layout()
    assert second["multiPage"] == 2 and len(second["multiFiles"]) == 1 and len(second["multiCells"]) == 1
    assert set(five["multiFiles"] + second["multiFiles"]) == {str(photo), *map(str, clips)}
    assert second["multiCells"][0] == five["multiCells"][0]
    cli.call("view", "preview", "multi", "--page", 9)
    assert layout()["multiPage"] == 2
    six = cli.call("view", "preview", "multi", "--per-page", 6)
    assert six["layout"]["multiPerPage"] == 6 and "multiPage" not in six
    six = layout()
    assert six["multiColumns"] == 3 and six["multiRows"] == 2 and six["multiPages"] == 1 and len(six["multiFiles"]) == 5
    cli.call("view", "preview", "multi", "--per-page", 5, expected=("E_USAGE", 2))
    cli.call("view", "preview", "multi", "--page", 0, expected=("E_USAGE", 2))
    cli.call("view", "preview", "multi", "--per-page", 4)
    for page in ("batch", "generation", "automation", "settings", "help", "updates"):
        cli.call("view", "page", page)
        assert layout()["multiPages"] == 2, page
    for page in ("unify",):
        cli.call("view", "page", page)
        assert "multiColumns" not in layout(), page
    # Picture edits the current file on one canvas, so it shows Single while a file is current.
    cli.call("view", "page", "picture")
    picture = layout()
    assert picture["previewArrangement"] == "multi" and "multiColumns" not in picture and "multiFiles" not in picture
    cli.call("view", "page", "media")
    # A current file outside the selection shows alone: Multi would leave it out.
    cli.call("media", "select", clips[1], clips[2])
    assert layout()["multiFiles"] == [str(clips[1]), str(clips[2])]
    stored = json.loads(cli.workspace.read_text())
    stored["state"]["current"] = str(clips[0])
    cli.workspace.write_text(json.dumps(stored))
    outside = layout()
    assert outside["previewArrangement"] == "multi" and "multiColumns" not in outside and "multiFiles" not in outside
    assert "multiPage" not in cli.call("ui", "action", "toggle-lanes")["state"]
    cli.call("media", "select", photo, *clips)

    # UI actions drive the same preferences. They report state and do not save it.
    before = digest(cli.workspace)
    paging = cli.call("ui", "action", "multi-page", "--value", '"next"')["state"]
    assert paging["previewArrangement"] == "multi" and paging["multiPage"] == 2 and paging["multiPages"] == 2
    assert cli.call("ui", "action", "multi-page", "--value", '"previous"')["state"]["multiPage"] == 1
    assert cli.call("ui", "action", "multi-page", "--value", "7")["state"]["multiPage"] == 2
    cli.call("ui", "action", "multi-page", "--value", '"sideways"', expected=("E_USAGE", 2))
    cropping = cli.call("ui", "action", "drag-crop", "--value", "[0.1, 0.1, 0.5, 0.5]")["state"]
    assert cropping["previewArrangement"] == "multi" and "multiPage" not in cropping
    single = cli.call("ui", "action", "set-arrangement", "--value", '"single"')["state"]
    assert single["previewArrangement"] == "single" and "multiPage" not in single
    grid = cli.call("ui", "action", "set-selector", "--value", '"grid"')["state"]
    assert grid["selector"] == "grid"
    cli.call("ui", "action", "set-selector", "--value", '"huge"', expected=("E_USAGE", 2))
    steps = [dict(action="set-selector", value="grid"), dict(action="toggle-media-grid", value=None)]
    toggled = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert toggled["selector"] == "rows" and toggled["previewGallery"] == "grid"
    toggled = cli.call("ui", "action", "toggle-media-grid")["state"]
    assert toggled["selector"] == "rows" and toggled["previewGallery"] == "grid"
    assert not cli.call("ui", "action", "toggle-lanes")["state"]["lanes"]
    assert not cli.call("ui", "action", "toggle-inspector")["state"]["inspector"]
    assert digest(cli.workspace) == before

    # The Info overlay: anchor and hidden round-trip. Lock was retired: overlays move only when asked. The preview's
    # controls are no longer an overlay, so `controls` is a usage error.
    info = {"anchor": "top", "hidden": False}
    placed = cli.call("view", "overlay", "info", "--anchor", "top", "--hidden", "off")
    assert placed["layout"]["overlays"] == {"info": info}
    cli.call("view", "overlay", "controls", "--anchor", "bottomLeading", "--hidden", "on", expected=("E_USAGE", 2))
    assert layout()["overlays"] == {"info": info}
    cli.call("view", "overlay", "info", "--anchor", "nowhere", expected=("E_USAGE", 2))
    cli.call("view", "overlay", "scopes", expected=("E_USAGE", 2))
    cli.call("view", "overlay", "info", "--hidden", "maybe", expected=("E_USAGE", 2))
    cli.call("view", "overlay", "info", "--locked", "on", expected=("E_USAGE", 2))

    # The gallery is an alias for the strip and rows, in both directions.
    alias = cli.call("view", "gallery", "grid")
    assert alias["previewGallery"] == "grid" and alias["layout"]["selector"] == "rows"
    rows = layout()
    assert rows["selector"] == "rows" and rows["previewGallery"] == "grid"
    assert rows["galleryRows"] == 2 and rows["galleryThumbnailScale"] == 0.5
    cli.call("view", "selector", "hidden")
    alias_hidden = layout()
    assert alias_hidden["previewGallery"] == "grid" and alias_hidden["selector"] == "hidden"
    assert "galleryRows" not in alias_hidden and "galleryThumbnailScale" not in alias_hidden
    assert cli.call("view", "selector", "strip")["previewGallery"] == "filmstrip"
    assert layout()["previewGallery"] == "filmstrip"

    # Reset restores every default.
    cli.call("view", "lanes", "off")
    cli.call("view", "inspector", "off")
    cli.call("view", "selector", "grid", "--fraction", 0.3)
    reset = cli.call("view", "layout-reset")
    assert reset["layout"]["selector"] == "strip" and reset["layout"]["overlays"] == default_overlays
    assert reset["layout"]["lanes"] and reset["layout"]["inspector"] and reset["layout"]["arrangement"] == "single"
    assert "multiPage" not in reset and "previewGallery" not in reset
    cli.call("media", "select", clips[0])
    restored = layout()
    for key, value in default.items():
        assert restored[key] == value, key

    # Wave 2 layout parity: --inspector-width (UX-288), appearance.layout.side (UX-134),
    # per-surface effective lanes & infoArea on Settings/Help (UX-020 / UX-132), and Settings auto-reveal (UX-289).
    cli.call("view", "layout-reset")
    cli.call("view", "page", "media")
    cli.call("media", "select", clips[0])
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "420")["inspectorWidth"] == 420
    assert layout()["inspectorWidth"] == 420
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "200")["inspectorWidth"] == 300
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "680")["inspectorWidth"] == 520
    assert cli.call("view", "layout", "--width", 840, "--height", 700, "--inspector-width", "auto")["inspectorWidth"] is None
    assert layout()["inspectorWidth"] is None
    cli.call("view", "layout", "--inspector-width", "wide", expected=("E_USAGE", 2))

    # Left/right bias setting updates view layout side; reset-ui and view layout-reset restore left cleanly.
    cli.call("settings", "set", "appearance.layout.side", "right", without_workspace=True)
    assert layout()["side"] == "right"
    assert cli.call("ui", "action", "reset-ui")["state"]["side"] == "left"
    assert layout()["side"] == "right"
    cli.call("view", "layout-reset")
    assert layout()["side"] == "left"
    cli.call("settings", "set", "appearance.layout.side", "right", without_workspace=True)
    assert layout()["side"] == "right"
    cli.call("settings", "reset", "appearance.layout.side", without_workspace=True)
    assert layout()["side"] == "left"

    # Settings and Help start with effective lanes hidden without mutating stored lanes, and explicit toggle overrides per visit.
    cli.call("view", "lanes", "on")
    cli.call("view", "page", "settings")
    settings_layout = layout()
    assert settings_layout["lanes"] is False and settings_layout["showsLanes"] is False and settings_layout["lanesCollapsed"] is True
    assert settings_layout["infoArea"]["identity"]["muted"] is True
    assert settings_layout["infoArea"]["scope"] is None and settings_layout["infoArea"]["applied"] == []
    assert cli.call("view", "status")["layout"]["lanes"] is True
    # Explicit view lanes toggle while on Settings reveals lanes for the visit.
    cli.call("view", "lanes", "toggle")
    settings_lanes_on = layout()
    assert settings_lanes_on["lanes"] is True and settings_lanes_on["showsLanes"] is True
    # Headless UI action toggle-lanes on Settings uses surfaceLanesOverride too.
    headless_lanes_off = cli.call("ui", "action", "toggle-lanes")["state"]
    assert headless_lanes_off["lanes"] is False
    # Navigating away and back clears the per-visit lanes override.
    cli.call("view", "page", "media")
    assert layout()["lanes"] is True
    cli.call("view", "page", "help")
    help_lanes = layout()
    assert help_lanes["lanes"] is False and help_lanes["showsLanes"] is False
    assert help_lanes["infoArea"]["identity"]["muted"] is True and help_lanes["infoArea"]["scope"] is None
    cli.call("view", "page", "updates")
    updates_lanes = layout()
    assert updates_lanes["lanes"] is False and updates_lanes["showsLanes"] is False
    assert updates_lanes["infoArea"]["identity"]["muted"] is True and updates_lanes["infoArea"]["scope"] is None
    cli.call("view", "page", "media")

    # UX-289: visiting Settings with a hidden Inspector temporarily reveals it and leaving restores hidden state.
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    assert not layout()["showsInspector"]
    cli.call("view", "page", "settings")
    assert layout()["showsInspector"] is True
    cli.call("view", "page", "media")
    assert layout()["showsInspector"] is False
    cli.call("view", "inspector", "on")
    assert layout()["showsInspector"] is True

    # A workspace from before layout preferences keeps its gallery; invalid stored values fall back to defaults.
    rewrite_view(lambda view: (view.pop("layout", None), view.update(previewGallery="grid")))
    assert layout()["selector"] == "rows"
    # A layout saved while the controls were an overlay still loads; its `controls` entry is ignored.
    rewrite_view(lambda view: view.update(layout={"selector": "huge", "gridFraction": 5, "lanes": "no",
                                                  "overlays": {"info": {"anchor": "top"},
                                                               "controls": {"anchor": "bottom", "hidden": True}}}))
    tolerant = layout()
    assert tolerant["selector"] == "strip" and tolerant["lanes"]
    assert tolerant["overlays"] == {"info": {"anchor": "top", "hidden": True}}
    assert stored_view()["layout"]["selector"] == "huge"
