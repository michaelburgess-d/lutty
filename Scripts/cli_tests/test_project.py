"""Black-box CLI lifecycle tests for .luttyproj packages and --project commands."""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3

from .fixtures import decode_rgba_pixels, image_size, tiny_png
from .harness import cli_path, scenario


def _pcall(cli, project_path, *args, expected=None, env_overrides=None, return_envelope=False):
    return cli.call(
        "--project",
        project_path,
        *args,
        expected=expected,
        without_workspace=True,
        env_overrides=env_overrides,
        return_envelope=return_envelope,
    )


@scenario(name="project_lifecycle", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("project",), legacy_suite="prototype")
def project_lifecycle(cli, root):
    media_dir = root / "media"
    media_dir.mkdir()
    photo_a = media_dir / "alpha.png"
    photo_b = media_dir / "beta.png"
    photo_c = media_dir / "gamma.png"
    tiny_png(photo_a, rgb=(180, 90, 60))
    tiny_png(photo_b, rgb=(60, 140, 190))
    tiny_png(photo_c, rgb=(90, 175, 110))

    # 1. project init across all 4 kinds
    edit_proj = root / "Editorial.luttyproj"
    reel_proj = root / "Highlights.luttyproj"
    comp_proj = root / "DemoTalk.luttyproj"
    stream_proj = root / "LiveDesk.luttyproj"

    created_edit = cli.call(
        "project", "init", edit_proj,
        "--kind", "edit",
        "--name", "Editorial Shoot",
        "--folder", media_dir,
        without_workspace=True,
    )
    assert created_edit["kind"] == "mediaEdit" and created_edit["cliKind"] == "edit", created_edit
    assert created_edit["name"] == "Editorial Shoot" and created_edit["mediaCount"] == 3, created_edit
    assert (edit_proj / "project.json").is_file() and (edit_proj / "edits.sqlite").is_file()

    # Duplicate init fails without --force, succeeds with --force
    cli.call("project", "init", edit_proj, "--kind", "edit", expected=("E_IO", 1), without_workspace=True)
    recreated = cli.call(
        "project", "init", edit_proj,
        "--kind", "edit",
        "--name", "Editorial Shoot",
        without_workspace=True,
        # Re-init empty so we test project media add explicitly below
        *(["--force"]),
    )
    assert recreated["mediaCount"] == 0, recreated

    created_reel = cli.call("project", "init", reel_proj, "--kind", "reel", "--folder", media_dir, without_workspace=True)
    assert created_reel["kind"] == "reel" and created_reel["cliKind"] == "reel" and created_reel["mediaCount"] == 3

    # A new Reel takes its shape from its media, however the media gets there
    def reel_canvas(project):
        return json.loads((project / "unify.json").read_text())["commit"]["options"]["canvas"]

    assert reel_canvas(reel_proj) == "landscape-1080"
    upright_dir = root / "upright"
    upright_dir.mkdir()
    tiny_png(upright_dir / "tall.png", width=36, height=64)
    tall_reel = root / "Tall.luttyproj"
    cli.call("project", "init", tall_reel, "--kind", "reel", "--folder", upright_dir, without_workspace=True)
    assert reel_canvas(tall_reel) == "portrait-1080"
    late_reel = root / "Late.luttyproj"
    cli.call("project", "init", late_reel, "--kind", "reel", without_workspace=True)
    assert reel_canvas(late_reel) == "portrait-1080"
    _pcall(cli, late_reel, "project", "media", "add", photo_a)
    assert reel_canvas(late_reel) == "landscape-1080"
    _pcall(cli, late_reel, "project", "media", "add", upright_dir / "tall.png")
    assert reel_canvas(late_reel) == "landscape-1080"
    # Someone picked the shape an empty Reel starts with, so it stays.
    chosen_reel = root / "Chosen.luttyproj"
    cli.call("project", "init", chosen_reel, "--kind", "reel", without_workspace=True)
    chosen = json.loads((chosen_reel / "unify.json").read_text())
    assert chosen["canvasFollowsMedia"] is True, chosen
    chosen["canvasFollowsMedia"] = False
    (chosen_reel / "unify.json").write_text(json.dumps(chosen))
    _pcall(cli, chosen_reel, "project", "media", "add", photo_a)
    assert reel_canvas(chosen_reel) == "portrait-1080"

    created_comp = cli.call("project", "init", comp_proj, "--kind", "composite", without_workspace=True)
    assert created_comp["kind"] == "composite" and created_comp["cliKind"] == "composite"

    created_stream = cli.call("project", "init", stream_proj, "--kind", "stream", without_workspace=True)
    assert created_stream["kind"] == "stream" and created_stream["cliKind"] == "stream"

    # Reject passing both --project and --workspace
    cli.call("--project", edit_proj, "project", "info", expected=("E_USAGE", 2))

    # 2. project info, project rename (manifest-only & --rename-package), project tabs list/set, project kind set
    info = _pcall(cli, edit_proj, "project", "info")
    assert info["name"] == "Editorial Shoot" and info["kind"] == "mediaEdit" and info["cliKind"] == "edit", info
    assert info["schemaVersion"] == 1 and info["mediaStorageMode"] == "referenced", info
    assert info["diskUsageBytes"] > 0 and "export" in info["visibleTabs"], info
    assert "exportPlan" in info and "deliverable" in info, info

    renamed = _pcall(cli, edit_proj, "project", "rename", "Editorial Renamed")
    assert renamed["oldName"] == "Editorial Shoot" and renamed["name"] == "Editorial Renamed", renamed
    assert renamed["renamedPackage"] is False and _pcall(cli, edit_proj, "project", "info")["name"] == "Editorial Renamed"

    renamed_pkg = _pcall(cli, edit_proj, "project", "rename", "Editorial Final", "--rename-package")
    assert renamed_pkg["renamedPackage"] is True, renamed_pkg
    edit_proj = root / "Editorial Final.luttyproj"
    assert edit_proj.is_dir() and Path(renamed_pkg["path"]).resolve() == edit_proj.resolve()

    tabs_before = _pcall(cli, edit_proj, "project", "tabs", "list")
    assert "video" in tabs_before["visibleTabs"] and "audio" in tabs_before["visibleTabs"] and "video" in tabs_before["toggleableTabs"], tabs_before

    tabs_disabled = _pcall(cli, edit_proj, "project", "tabs", "set", "--disable", "audio", "--disable", "text")
    assert "audio" not in tabs_disabled["visibleTabs"] and "text" not in tabs_disabled["visibleTabs"], tabs_disabled
    assert set(tabs_disabled["disabledOverrides"]) == {"audio", "text"}, tabs_disabled

    tabs_enabled = _pcall(cli, edit_proj, "project", "tabs", "set", "--enable", "audio")
    assert "audio" in tabs_enabled["visibleTabs"] and "text" not in tabs_enabled["visibleTabs"], tabs_enabled

    tabs_reset = _pcall(cli, edit_proj, "project", "tabs", "set", "--reset")
    assert "audio" in tabs_reset["visibleTabs"] and "text" in tabs_reset["visibleTabs"], tabs_reset
    assert tabs_reset["disabledOverrides"] == [] and tabs_reset["enabledOverrides"] == [], tabs_reset

    # Converting kind in place updates tabs & deliverable non-destructively
    converted = _pcall(cli, comp_proj, "project", "kind", "set", "reel")
    assert converted["oldCliKind"] == "composite" and converted["cliKind"] == "reel", converted
    assert "unify" in converted["visibleTabs"] and "composite" not in converted["visibleTabs"], converted
    converted_back = _pcall(cli, comp_proj, "project", "kind", "set", "composite")
    assert converted_back["cliKind"] == "composite" and "composite" in converted_back["visibleTabs"], converted_back

    # 3. project media add / status / relink / remove
    added = _pcall(cli, edit_proj, "project", "media", "add", photo_a, photo_b)
    assert added["mediaCount"] == 2 and len(added["added"]) == 2, added

    status = _pcall(cli, edit_proj, "project", "media", "status")
    assert status["mediaCount"] == 2 and status["resolvedCount"] == 2 and status["missingCount"] == 0, status
    assert all(not item["missing"] for item in status["items"]), status

    # 4. Standard CLI edit commands persist in edits.sqlite and stay isolated between two projects
    second_proj = root / "Isolated.luttyproj"
    cli.call("project", "init", second_proj, "--kind", "edit", without_workspace=True)
    _pcall(cli, second_proj, "project", "media", "add", photo_a)

    _pcall(cli, edit_proj, "media", "select", photo_a)
    _pcall(cli, edit_proj, "look", "select", "warm", "--strength", "0.75")
    _pcall(cli, edit_proj, "picture", "set", '{"exposure":0.4}')
    _pcall(cli, edit_proj, "media", "mark", "pick")

    _pcall(cli, second_proj, "media", "select", photo_a)
    _pcall(cli, second_proj, "look", "select", "cool", "--strength", "0.5")

    grade_first = _pcall(cli, edit_proj, "grade", "show", "--file", photo_a)
    grade_second = _pcall(cli, second_proj, "grade", "show", "--file", photo_a)
    assert grade_first["look"] == "warm" and abs(grade_first["strength"] - 0.75) < 1e-6, grade_first
    assert grade_second["look"] == "cool" and abs(grade_second["strength"] - 0.5) < 1e-6, grade_second

    pic_first = _pcall(cli, edit_proj, "picture", "show", "--file", photo_a)
    pic_second = _pcall(cli, second_proj, "picture", "show", "--file", photo_a)
    assert abs(pic_first["picture"]["exposure"] - 0.4) < 1e-6, pic_first
    assert abs(pic_second["picture"].get("exposure", 0.0)) < 1e-6, pic_second

    # 4b. CLI history persists across commands in a project package and refuses stale steps
    history_file = second_proj / "cli-history.json"
    assert history_file.is_file(), "expected persisted CLI history journal in package"
    listed_initial = _pcall(cli, second_proj, "history", "list")
    assert len(listed_initial["undo"]) == 1 and listed_initial["redo"] == [], listed_initial

    # Dry-run never mutates edits or the persisted journal
    history_before_dry = history_file.read_bytes()
    _pcall(cli, second_proj, "picture", "set", '{"exposure":0.8}', "--dry-run")
    assert history_file.read_bytes() == history_before_dry
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"].get("exposure", 0.0)) < 1e-6

    # Edit, undo in a second command, and redo in a third, checking saved value after each
    _pcall(cli, second_proj, "picture", "set", '{"exposure":0.4}')
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"]["exposure"] - 0.4) < 1e-6
    listed_after_edit = _pcall(cli, second_proj, "history", "list")
    assert len(listed_after_edit["undo"]) == 2 and listed_after_edit["undo"][0]["command"] == "picture set", listed_after_edit

    undone_step = _pcall(cli, second_proj, "history", "undo")
    assert undone_step["action"] == "undo" and undone_step["edits"][0]["command"] == "picture set", undone_step
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"].get("exposure", 0.0)) < 1e-6
    listed_after_undo = _pcall(cli, second_proj, "history", "list")
    assert len(listed_after_undo["undo"]) == 1 and len(listed_after_undo["redo"]) == 1, listed_after_undo

    redone_step = _pcall(cli, second_proj, "history", "redo")
    assert redone_step["action"] == "redo" and redone_step["edits"][0]["command"] == "picture set", redone_step
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"]["exposure"] - 0.4) < 1e-6

    # Package validation still passes with cli-history.json present
    validated_with_history = cli.call("project", "validate", second_proj, without_workspace=True)
    assert validated_with_history["isValid"] is True and validated_with_history["issues"] == [], validated_with_history

    # Changing the saved edit outside the CLI (e.g., via Lutty.app) causes history undo to refuse without overwriting
    conn = sqlite3.connect(second_proj / "edits.sqlite")
    try:
        rows = conn.execute("SELECT file_path, edit_json FROM media_edits").fetchall()
        assert len(rows) == 1, rows
        edit_path, raw_edit = rows[0]
        edit_obj = json.loads(raw_edit)
        edit_obj["picture"]["exposure"] = 0.9
        conn.execute(
            "UPDATE media_edits SET edit_json = ? WHERE file_path = ?",
            (json.dumps(edit_obj), edit_path),
        )
        conn.commit()
    finally:
        conn.close()
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"]["exposure"] - 0.9) < 1e-6
    refusal = _pcall(cli, second_proj, "history", "undo", expected=("E_HISTORY", 1))
    assert "changed after this edit" in refusal.lower(), refusal
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"]["exposure"] - 0.9) < 1e-6

    # Newer-version journal (real saved file with only schemaVersion bumped) is untouched by read-only / no-op commands
    newer_obj = json.loads(history_file.read_text())
    newer_obj["schemaVersion"] = 99
    newer_bytes = (json.dumps(newer_obj) + "\n").encode()
    history_file.write_bytes(newer_bytes)
    assert _pcall(cli, second_proj, "history", "list") == {"undo": [], "redo": []}
    assert history_file.read_bytes() == newer_bytes
    nothing = _pcall(cli, second_proj, "history", "undo", expected=("E_HISTORY", 1))
    assert "nothing to undo" in nothing.lower(), nothing
    assert history_file.read_bytes() == newer_bytes
    _pcall(cli, second_proj, "picture", "set", '{"exposure":0.2}')
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"]["exposure"] - 0.2) < 1e-6
    assert len(_pcall(cli, second_proj, "history", "list")["undo"]) == 1
    _pcall(cli, second_proj, "history", "undo")
    assert abs(_pcall(cli, second_proj, "picture", "show", "--file", photo_a)["picture"]["exposure"] - 0.9) < 1e-6

    # Relink photo_b -> photo_c drops saved CLI history and updates media status
    assert (edit_proj / "cli-history.json").is_file()
    relinked = _pcall(cli, edit_proj, "project", "media", "relink", photo_b, photo_c)
    assert Path(relinked["new"]).resolve() == photo_c.resolve(), relinked
    assert not (edit_proj / "cli-history.json").exists()
    assert _pcall(cli, edit_proj, "history", "list") == {"undo": [], "redo": []}
    assert "nothing to undo" in _pcall(cli, edit_proj, "history", "undo", expected=("E_HISTORY", 1)).lower()
    status_after_relink = _pcall(cli, edit_proj, "project", "media", "status")
    resolved_paths = {Path(item["resolvedPath"]).resolve() for item in status_after_relink["items"]}
    assert resolved_paths == {photo_a.resolve(), photo_c.resolve()}, status_after_relink

    # Remove & re-add photo_c to exercise project media remove cleanly
    removed = _pcall(cli, edit_proj, "project", "media", "remove", photo_c)
    assert removed["mediaCount"] == 1 and len(removed["removed"]) == 1, removed
    readded = _pcall(cli, edit_proj, "project", "media", "add", photo_c)
    assert readded["mediaCount"] == 2 and len(readded["added"]) == 1, readded

    # Linked look edits spread across linked files and undo whole across every linked file
    linked = _pcall(cli, edit_proj, "look", "link", photo_a, photo_c)
    assert linked.get("id"), linked
    _pcall(cli, edit_proj, "media", "select", photo_a)
    _pcall(cli, edit_proj, "look", "select", "cool", "--strength", "0.6")
    for linked_photo in (photo_a, photo_c):
        graded = _pcall(cli, edit_proj, "grade", "show", "--file", linked_photo)
        assert graded["look"] == "cool" and abs(graded["strength"] - 0.6) < 1e-6, graded
    _pcall(cli, edit_proj, "history", "undo")
    for linked_photo in (photo_a, photo_c):
        restored = _pcall(cli, edit_proj, "grade", "show", "--file", linked_photo)
        assert restored["look"] == "warm" and abs(restored["strength"] - 0.75) < 1e-6, restored

    # The app has since joined one of them to another group, so undoing the link is refused
    other_link = "AAAAAAAA-0000-4000-8000-000000000001"
    conn = sqlite3.connect(edit_proj / "edits.sqlite")
    try:
        moved = conn.execute(
            "UPDATE media_edits SET edit_json = replace(edit_json, ?, ?) WHERE file_path LIKE ? AND instr(edit_json, ?)",
            (linked["id"], other_link, f"%/{photo_c.name}", linked["id"])).rowcount
        conn.commit()
        assert moved == 1, (moved, linked)
        refusal = _pcall(cli, edit_proj, "history", "undo", expected=("E_HISTORY", 1))
        assert "changed after this edit" in refusal.lower(), refusal
        [(saved,)] = conn.execute("SELECT count(*) FROM media_edits WHERE instr(edit_json, ?)", (other_link,))
        assert saved == 1, "Undo replaced a link made since"
    finally:
        conn.close()

    # 5. project save-as (leaves CLI history behind) & project spawn --kind reel
    assert (edit_proj / "cli-history.json").is_file()
    cloned_proj = root / "Editorial Cloned.luttyproj"
    saved_as = _pcall(cli, edit_proj, "project", "save-as", cloned_proj, "--name", "Cloned Copy")
    assert saved_as["name"] == "Cloned Copy" and saved_as["id"] != info["id"], saved_as
    assert _pcall(cli, cloned_proj, "grade", "show", "--file", photo_a)["look"] == "warm"
    assert not (cloned_proj / "cli-history.json").exists()
    assert _pcall(cli, cloned_proj, "history", "list") == {"undo": [], "redo": []}
    assert "nothing to undo" in _pcall(cli, cloned_proj, "history", "undo", expected=("E_HISTORY", 1)).lower()

    spawned_reel = root / "Picked Reel.luttyproj"
    spawned = _pcall(
        cli, edit_proj, "project", "spawn", spawned_reel,
        "--kind", "reel", "--name", "Picked Reel", "--scope", "picked",
    )
    assert spawned["kind"] == "reel" and spawned["mediaCount"] == 1 and spawned["scope"] == "picked", spawned
    assert reel_canvas(spawned_reel) == "landscape-1080"
    # Spawned reel inherits the saved edits from edits.sqlite
    assert _pcall(cli, spawned_reel, "grade", "show", "--file", photo_a)["look"] == "warm"

    # 6. project consolidate --dry-run & real consolidate + deleting external original + project validate
    consolidate_dir = root / "external-media"
    consolidate_dir.mkdir()
    ephemeral_photo = consolidate_dir / "ephemeral.png"
    tiny_png(ephemeral_photo, rgb=(210, 130, 80))

    portable_proj = root / "Portable.luttyproj"
    cli.call("project", "init", portable_proj, "--kind", "edit", "--folder", consolidate_dir, without_workspace=True)
    _pcall(cli, portable_proj, "look", "select", "warm")

    dry = _pcall(cli, portable_proj, "project", "consolidate", "--dry-run")
    assert dry["dryRun"] is True and dry["copiedMediaCount"] == 1, dry
    assert _pcall(cli, portable_proj, "project", "info")["mediaStorageMode"] == "referenced"

    real_consolidate = _pcall(cli, portable_proj, "project", "consolidate")
    assert real_consolidate["dryRun"] is False and real_consolidate["copiedMediaCount"] == 1, real_consolidate
    assert real_consolidate["mediaStorageMode"] == "managed", real_consolidate

    # Delete original external file; managed copy inside package must keep the project valid and graded!
    ephemeral_photo.unlink()
    portable_status = _pcall(cli, portable_proj, "project", "media", "status")
    assert portable_status["missingCount"] == 0 and portable_status["resolvedCount"] == 1, portable_status
    assert portable_status["items"][0]["tier"] == "packageRelative", portable_status
    managed_path = portable_status["items"][0]["resolvedPath"]
    assert _pcall(cli, portable_proj, "grade", "show", "--file", managed_path)["look"] == "warm"

    validated = cli.call("project", "validate", portable_proj, without_workspace=True)
    assert validated["isValid"] is True and validated["missingCount"] == 0 and validated["issues"] == [], validated

    # 7. project export --plan across all 4 kinds + real mediaEdit export
    plan_edit = _pcall(cli, edit_proj, "project", "export", "--plan")
    assert plan_edit["kind"] == "mediaEdit" and plan_edit["isBlocked"] is False and plan_edit["targetCount"] >= 1, plan_edit

    plan_reel = _pcall(cli, reel_proj, "project", "export", "--plan")
    assert plan_reel["kind"] == "reel" and plan_reel["actionTitle"] == "Export Reel", plan_reel
    assert plan_reel["isBlocked"] is False and plan_reel["targetCount"] >= 1, plan_reel

    plan_comp = _pcall(cli, comp_proj, "project", "export", "--plan")
    assert plan_comp["kind"] == "composite" and plan_comp["actionTitle"] == "Export Composite", plan_comp
    assert plan_comp["isBlocked"] is True, plan_comp  # empty composite has no sources yet

    plan_stream = _pcall(cli, stream_proj, "project", "export", "--plan")
    assert plan_stream["kind"] == "stream" and plan_stream["actionTitle"] == "Go On Air", plan_stream

    # Real export for .mediaEdit produces an actual output JPEG
    export_dir = root / "exports"
    exported = _pcall(cli, edit_proj, "project", "export", "--destination", export_dir)
    assert exported["kind"] == "mediaEdit" and exported["outputCount"] == 1, exported
    out_file = Path(exported["output"])
    assert out_file.is_file() and out_file.stat().st_size > 100, exported
    assert out_file.read_bytes()[:2] == b"\xff\xd8"

    # Explicit output path respects --overwrite
    explicit_out = root / "single-export.jpg"
    _pcall(cli, edit_proj, "project", "export", explicit_out)
    assert explicit_out.is_file() and explicit_out.read_bytes()[:2] == b"\xff\xd8"
    _pcall(cli, edit_proj, "project", "export", explicit_out, expected=("E_EXISTS", 1))
    _pcall(cli, edit_proj, "project", "export", explicit_out, "--overwrite")
    assert explicit_out.is_file()

    # 8. E_PROJECT_KIND_MISMATCH guardrails
    _pcall(cli, comp_proj, "unify", "plan", photo_a, expected=("E_PROJECT_KIND_MISMATCH", 1))
    _pcall(cli, stream_proj, "unify", "plan", photo_a, expected=("E_PROJECT_KIND_MISMATCH", 1))
    _pcall(cli, reel_proj, "composite", "plan", root / "unused.composite.json", expected=("E_PROJECT_KIND_MISMATCH", 1))
    _pcall(cli, edit_proj, "stream", "status", expected=("E_PROJECT_KIND_MISMATCH", 1))
    _pcall(cli, stream_proj, "project", "export", expected=("E_PROJECT_KIND_MISMATCH", 1))

    # 9. project import: a Composite file and a folder of Reel settings become projects.
    composite_json = root / "talk.composite.json"
    comma_photo = root / "slide, final.png"
    shutil.copy2(photo_a, comma_photo)
    cli.call("composite", "new", composite_json, "--content", photo_a, "--content", comma_photo, "--name", "Talk",
             without_workspace=True)
    imported_comp_proj = root / "ImportedComp.luttyproj"
    imported_comp = cli.call("project", "import", imported_comp_proj, "--composite-json", composite_json,
                             "--name", "Studio Talk", without_workspace=True)
    assert imported_comp["kind"] == "composite" and imported_comp["sourceCount"] == 2, imported_comp
    assert imported_comp["name"] == "Studio Talk", imported_comp
    assert json.loads((imported_comp_proj / "composite.json").read_text())["name"] == "Studio Talk"
    comp_plan_after = _pcall(cli, imported_comp_proj, "project", "export", "--plan")
    assert comp_plan_after["kind"] == "composite" and comp_plan_after["isBlocked"] is False, comp_plan_after

    reel_settings = root / "ReelSettings"
    reel_settings.mkdir()
    (reel_settings / "files.json").write_text(json.dumps([str(photo_a)]))
    (reel_settings / "options.json").write_text("{}")
    imported_reel = cli.call("project", "import", root / "ImportedReel.luttyproj", "--unify-folder", reel_settings,
                             without_workspace=True)
    assert imported_reel["kind"] == "reel" and imported_reel["mediaCount"] == 1, imported_reel
    cli.call("project", "import", root / "Nothing.luttyproj", without_workspace=True, expected=("E_USAGE", 2))

    # 10. Settings for new projects: location and the first presets. Projects made before keep their own.
    def delivery(project):
        return json.loads((project / "export.json").read_text())["mediaEdit"]

    def run_location(*args, project=second_proj):
        ran = _pcall(cli, project, "export", "run", root / "location", "--preset", "web-2048", *args)
        assert ran["failures"] == 0 and len(ran["jobs"]) == 1, ran
        return ran["jobs"][0]["recipe"]["location"]

    assert delivery(second_proj)["stripGPS"] is True and delivery(second_proj)["photoPresetID"] == "original"
    assert run_location() == "omit"
    cli.call("settings", "set", "export.location", "include", without_workspace=True)
    cli.call("settings", "set", "export.newProject.photoPreset", "lastUsed", without_workspace=True)
    cli.call("settings", "set", "export.newProject.videoPreset", "youtube-4k", without_workspace=True)
    assert run_location() == "omit", "The setting must not add location to a project that leaves it out"
    assert run_location("--location", "include") == "include"

    new_proj = root / "FollowsSettings.luttyproj"
    cli.call("project", "init", new_proj, "--kind", "edit", without_workspace=True)
    started = delivery(new_proj)
    assert started["stripGPS"] is False and started["photoPresetID"] == "web-2048", started
    assert started["activePresetID"] == "web-2048" and started["videoPresetID"] == "youtube-4k", started
    _pcall(cli, new_proj, "project", "media", "add", photo_a)
    _pcall(cli, new_proj, "media", "select", photo_a)
    assert run_location(project=new_proj) == "include"
    # What the command says always wins.
    assert run_location("--location", "omit", project=new_proj) == "omit"
    assert run_location("--strip-gps", project=new_proj) == "omit"
    assert delivery(second_proj)["stripGPS"] is True
    cli.call("settings", "reset", "--all", without_workspace=True)

    # A failed --project export returns exit 1 with empty outputs and leaves export.json unchanged.
    export_json_before = (second_proj / "export.json").read_bytes()
    locked_proj_out = root / "project-locked-out"
    locked_proj_out.mkdir()
    os.chmod(locked_proj_out, 0o500)
    try:
        failed_proj_env = _pcall(
            cli, second_proj, "export", "run", locked_proj_out, "--preset", "instagram-feed",
            expected=("E_EXPORT", 1), return_envelope=True,
        )
    finally:
        os.chmod(locked_proj_out, 0o755)
    failed_proj_res = failed_proj_env["result"]
    assert "1 export failed" in failed_proj_env["error"]["message"], failed_proj_env
    assert failed_proj_res["failures"] == 1 and failed_proj_res["outputs"] == [], failed_proj_res
    assert failed_proj_res["jobs"][0]["status"] == "failed", failed_proj_res
    assert (second_proj / "export.json").read_bytes() == export_json_before


@scenario(name="project_folders_and_removed_media", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("project", "media"))
def project_folders_and_removed_media(cli, root):
    """Opening another folder keeps files added one by one, and a removed file only leaves the project's list."""
    first, second, loose = root / "First", root / "Second", root / "Loose"
    for folder in (first, second, loose):
        folder.mkdir()
    shot, picked, other = first / "shot.png", first / "picked.png", second / "other.png"
    cover = loose / "cover.png"
    for index, path in enumerate((shot, picked, other, cover)):
        tiny_png(path, rgb=(40 + index * 40, 120, 90))
    proj = root / "Folders.luttyproj"
    cli.call("project", "init", proj, "--kind", "edit", "--name", "Folders", without_workspace=True)

    def names():
        listed = _pcall(cli, proj, "project", "media", "status")
        return sorted(Path(item["absolutePath"]).name for item in listed["items"])

    def look(path):
        return _pcall(cli, proj, "grade", "show", "--file", path)["look"]

    # Added one by one, one of them from the folder opened next.
    _pcall(cli, proj, "project", "media", "add", picked, cover)
    for path in (picked, cover):
        _pcall(cli, proj, "media", "select", path)
        _pcall(cli, proj, "look", "select", "warm")
        _pcall(cli, proj, "media", "mark", "pick")
    _pcall(cli, proj, "media", "open", first)
    assert names() == ["cover.png", "picked.png", "shot.png"], names()
    # Each call opens and saves the project again, so this is also what a person finds the next day.
    _pcall(cli, proj, "media", "open", second)
    assert names() == ["cover.png", "other.png", "picked.png"], names()
    assert look(picked) == "warm" and look(cover) == "warm"
    listed = {Path(item["path"]).name: item for item in _pcall(cli, proj, "media", "list")["items"]}
    assert listed["cover.png"]["mark"] == "pick" and listed["picked.png"]["mark"] == "pick", listed
    # Reading the same folder again doesn't drop them either.
    _pcall(cli, proj, "media", "open", second)
    assert names() == ["cover.png", "other.png", "picked.png"], names()

    # Remove: the folder doesn't bring it back, and its original and edits stay.
    _pcall(cli, proj, "media", "select", other)
    _pcall(cli, proj, "look", "select", "cool")
    removed = _pcall(cli, proj, "project", "media", "remove", other)
    assert removed["mediaCount"] == 2 and other.is_file(), removed
    _pcall(cli, proj, "media", "open", second)
    _pcall(cli, proj, "media", "drop", second)
    assert names() == ["cover.png", "picked.png"], names()
    hidden = _pcall(cli, proj, "project", "media", "status")["removed"]
    assert [Path(path).name for path in hidden] == ["other.png"], hidden

    # Adding it again brings its edits back, through either command.
    _pcall(cli, proj, "project", "media", "add", other)
    assert look(other) == "cool"
    assert _pcall(cli, proj, "project", "media", "status")["removed"] == []
    _pcall(cli, proj, "project", "media", "remove", other)
    _pcall(cli, proj, "media", "add", other)
    assert look(other) == "cool" and "other.png" in names(), names()
    assert _pcall(cli, proj, "project", "media", "status")["removed"] == []

    # A Reel keeps its shots: removing one it plays is refused unless that is asked for.
    reel = root / "Shots.luttyproj"
    cli.call("project", "init", reel, "--kind", "reel", "--name", "Shots", without_workspace=True)
    _pcall(cli, reel, "project", "media", "add", shot, cover)
    _pcall(cli, reel, "media", "open", second)
    files = json.loads((reel / "unify.json").read_text())["commit"]["files"]
    assert len(files) == 2 and "cover.png" in str(files), files
    _pcall(cli, reel, "project", "media", "remove", cover, expected=("E_MEDIA", 1))
    assert json.loads((reel / "unify.json").read_text())["commit"]["files"] == files
    _pcall(cli, reel, "project", "media", "remove", cover, "--from-reel")
    files = json.loads((reel / "unify.json").read_text())["commit"]["files"]
    assert len(files) == 1 and "shot.png" in str(files), files


@scenario(name="project_relink_folder", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("project", "media"))
def project_relink_folder(cli, root):
    """The project's own record of a file finds it where its folder's name doesn't, and rules out another file."""
    original = root / "card" / "day-1"
    original.mkdir(parents=True)
    kept, replaced = original / "IMG_0001.png", original / "IMG_0002.png"
    tiny_png(kept, rgb=(180, 90, 60))
    tiny_png(replaced, rgb=(60, 140, 190))
    project = root / "Trip.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", "--folder", original, without_workspace=True)
    _pcall(cli, project, "picture", "set", '{"exposure":0.3}', "--file", kept)
    assert (project / "cli-history.json").is_file()

    moved = root / "drive"
    (moved / "sorted").mkdir(parents=True)
    (moved / "day-1").mkdir()
    found, impostor = moved / "sorted" / kept.name, moved / "day-1" / replaced.name
    shutil.copy2(kept, found)
    shutil.copy(replaced, impostor)
    os.utime(impostor, (1_000_000, 1_000_000))
    expected_match = [{"old": cli_path(kept), "new": cli_path(found)}]
    expected_unclear = [{"old": cli_path(replaced), "candidates": [cli_path(impostor)]}]
    shutil.rmtree(original)

    # Another reader has the project open. A dry run only reads too, so it works; relinking has to wait its turn.
    with (project / ".project.lock").open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        planned = _pcall(cli, project, "media", "missing", "relink-folder", moved, "--dry-run")
        _pcall(cli, project, "media", "missing", "relink-folder", moved, expected=("E_PROJECT_LOCKED", 1))
    # Open in Lutty, a project can still be read as it was last saved, and nothing else can change it. The newest edits
    # are in the database's log, which only Lutty may tidy away.
    edits, log = project / "edits.sqlite", project / "edits.sqlite-wal"
    writer = sqlite3.connect(edits)
    writer.execute("UPDATE library_meta SET updated_at = updated_at + 1")
    writer.commit()
    unsaved = edits.read_bytes(), log.read_bytes()
    writer.close()
    edits.write_bytes(unsaved[0])
    log.write_bytes(unsaved[1])
    with (project / ".project.lock").open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert _pcall(cli, project, "media", "missing", "list")["count"] == 2
        assert _pcall(cli, project, "project", "info")["name"] == "Trip"
        assert (edits.read_bytes(), log.read_bytes()) == unsaved and unsaved[1]
        _pcall(cli, project, "composite", "sources", "add-selection", expected=("E_PROJECT_LOCKED", 1))
        _pcall(cli, project, "media", "missing", "relink-folder", moved, expected=("E_PROJECT_LOCKED", 1))
    assert planned["dryRun"] is True and planned["relinked"] == expected_match, planned
    assert planned["unclear"] == expected_unclear and planned["skipped"] == planned["notFound"] == [], planned
    assert _pcall(cli, project, "media", "missing", "list")["count"] == 2

    applied = _pcall(cli, project, "media", "missing", "relink-folder", moved)
    assert applied["relinked"] == expected_match and applied["unclear"] == expected_unclear, applied
    assert _pcall(cli, project, "media", "missing", "list")["count"] == 1
    assert not (project / "cli-history.json").exists()
    assert _pcall(cli, project, "history", "list") == {"undo": [], "redo": []}
    assert "nothing to undo" in _pcall(cli, project, "history", "undo", expected=("E_HISTORY", 1)).lower()
    assert abs(_pcall(cli, project, "picture", "show", "--file", found)["picture"]["exposure"] - 0.3) < 1e-6

    # A Reel follows each way of relinking a file.
    reel, names = root / "Reel.luttyproj", ["a.png", "b.png", "c.png"]
    lost, back = root / "lost", root / "back"
    lost.mkdir()
    back.mkdir()
    for shade, name in enumerate(names):
        tiny_png(lost / name, rgb=(40 * shade, 90, 60))
    cli.call("project", "init", reel, "--kind", "reel", "--folder", lost, without_workspace=True)
    for name in names:
        shutil.copy2(lost / name, back / name)
    shutil.rmtree(lost)

    def reel_files():
        return json.loads((reel / "unify.json").read_text())["commit"]["files"]

    before = reel_files()
    ids = [item["id"] for item in _pcall(cli, reel, "project", "media", "status")["items"]]
    # A file with edits of its own can't take a missing file's place, and a refusal leaves the project as it was.
    edited = back / "edited.png"
    tiny_png(edited, rgb=(9, 9, 9))
    _pcall(cli, reel, "project", "media", "add", edited)
    _pcall(cli, reel, "media", "select", edited)
    _pcall(cli, reel, "media", "mark", "pick")
    _pcall(cli, reel, "project", "media", "remove", edited, "--from-reel")
    saved = (reel / "project.json").read_bytes()
    _pcall(cli, reel, "project", "media", "relink", lost / "a.png", edited, expected=("E_MEDIA", 1))
    assert (reel / "project.json").read_bytes() == saved and reel_files() == before
    _pcall(cli, reel, "media", "missing", "relink", lost / "a.png", back / "a.png")
    assert reel_files() == [cli_path(back / "a.png"), *before[1:]]
    _pcall(cli, reel, "project", "media", "relink", lost / "b.png", back / "b.png")
    _pcall(cli, reel, "media", "missing", "relink-folder", back)
    assert reel_files() == [cli_path(back / name) for name in names]
    # Each file keeps its place in the project, however it was relinked.
    status = _pcall(cli, reel, "project", "media", "status")
    assert [item["id"] for item in status["items"]] == ids and status["missingCount"] == 0, status


@scenario(name="virtual_copies", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("project", "edit"))
def virtual_copies(cli, root):
    """A copy has its own edit and exports it under its own name, follows a relinked file, and never touches the original."""
    def mean_luma(path):
        size = image_size(path)
        raw = decode_rgba_pixels(path, size["width"], size["height"])
        total = 0.0
        for index in range(0, len(raw), 4):
            total += 0.2126 * raw[index] + 0.7152 * raw[index + 1] + 0.0722 * raw[index + 2]
        return total / (size["width"] * size["height"])

    folder = root / "shoot"
    folder.mkdir()
    photo = folder / "IMG_0001.png"
    tiny_png(photo, rgb=(180, 90, 60))
    project = root / "Shoot.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", "--folder", folder, without_workspace=True)
    call = lambda *args, **kw: _pcall(cli, project, *args, **kw)
    exposure = lambda file: call("picture", "show", "--file", file)["picture"]["exposure"]
    copies = lambda: call("media", "copy", "list", "--file", photo)["copies"]

    call("picture", "set", '{"exposure":0.5}', "--file", photo)
    copy = call("media", "copy", "create", "--name", "Dark", "--file", photo)["copies"][0]["file"]
    call("media", "copy", "create", "--name", "dark", "--file", photo, expected=("E_INVALID", 1))
    call("media", "copy", "create", "--name", "a" * 61, "--file", photo, expected=("E_INVALID", 1))
    call("media", "copy", "create", "--name", "Bad\x07Name", "--file", photo, expected=("E_INVALID", 1))
    assert exposure(copy) == 0.5
    call("picture", "set", '{"exposure":-2}', "--file", copy)
    assert (exposure(photo), exposure(copy)) == (0.5, -2)
    assert [item["name"] for item in call("media", "list")["items"]] == ["IMG_0001.png", "IMG_0001.png · Dark"]
    # The project's list of files names only real ones.
    assert "lutty-vc" not in (project / "project.json").read_text()

    # A Reel project shows only the original, which isn't reported missing. Naming the copy explains itself.
    as_reel = root / "AsReel.luttyproj"
    shutil.copytree(project, as_reel)
    _pcall(cli, as_reel, "project", "kind", "set", "reel")
    assert _pcall(cli, as_reel, "unify", "plan", "--scope", "all")["inputs"] == [cli_path(photo)]
    assert "virtual copy" in cli.call("unify", "plan", copy, without_workspace=True, expected=("E_MEDIA", 1))

    # A collection would show the original's edits in place of the copy's, so it takes the picture only without edits.
    call("collection", "create", "Set")
    call("collection", "add", "Set", copy, expected=("E_COLLECTION", 1))
    plain = call("collection", "add", "Set", copy, "--edits", "off")["pictures"]
    assert [item["file"] for item in plain] == [cli_path(photo)], plain

    # Each version exports its own picture under its own name, with the darker picture named "IMG_0001 - Dark".
    call("media", "select", photo, copy)
    out = root / "out"
    call("export", "batch", out, "--scope", "selection")
    batch_files = [path for path in out.iterdir() if path.is_file()]
    batch_dark = [path for path in batch_files if path.name.startswith("IMG_0001 - Dark")]
    batch_orig = [path for path in batch_files if path not in batch_dark]
    assert len(batch_files) == 2 and len(batch_dark) == 1 and len(batch_orig) == 1, sorted(p.name for p in batch_files)
    assert mean_luma(batch_dark[0]) < mean_luma(batch_orig[0]) - 30, (mean_luma(batch_dark[0]), mean_luma(batch_orig[0]))

    # The copy is still the current file for the next command, so an edit can't land on the original by mistake.
    assert call("picture", "show")["picture"]["exposure"] == -2
    # The status bar names the copy as people know it, never by its internal path.
    assert call("view", "layout", "--width", 840, "--height", 700)["infoArea"]["identity"]["fileName"] == "IMG_0001.png · Dark"
    # Every file on show, where a new project exports only the current one.
    config = json.loads((project / "export.json").read_text())
    config["mediaEdit"]["scope"] = "shown"
    (project / "export.json").write_text(json.dumps(config))
    all_dir = root / "all"
    exported = call("project", "export", "--destination", all_dir)
    proj_files = [path for path in all_dir.iterdir() if path.is_file()]
    proj_dark = [path for path in proj_files if path.name.startswith("IMG_0001 - Dark")]
    proj_orig = [path for path in proj_files if path not in proj_dark]
    assert len(proj_files) == 2 and len(proj_dark) == 1 and len(proj_orig) == 1, exported
    assert mean_luma(proj_dark[0]) < mean_luma(proj_orig[0]) - 30, (mean_luma(proj_dark[0]), mean_luma(proj_orig[0]))

    # A reset leaves the copy in place, and a file that is missing takes its copy along when it is found.
    call("media", "mark", "reject", "--scope", "current")
    call("edit", "reset", "--file", copy)
    assert [c["name"] for c in copies()] == ["Dark"] and exposure(copy) == 0
    call("picture", "set", '{"exposure":-1}', "--file", copy)

    # Relinking a copy itself, or relinking onto a file that only has virtual copies, is refused.
    other = root / "IMG_0002.png"
    tiny_png(other, rgb=(90, 120, 150))
    call("project", "media", "add", other)
    call("media", "copy", "create", "--name", "Alt", "--file", other)
    call("project", "media", "remove", other)
    moved = folder / "copied.png"
    shutil.copyfile(photo, moved)
    photo.unlink()
    assert [item["path"] for item in call("media", "missing", "list")["missing"]] == [str(photo)]
    call("project", "media", "relink", copy, moved, expected=("E_MEDIA", 1))
    call("project", "media", "relink", photo, other, expected=("E_MEDIA", 1))
    call("media", "missing", "relink", photo, other, expected=("E_MEDIA", 1))
    call("media", "missing", "relink", photo, moved)
    photo = moved
    [found] = copies()
    assert found["name"] == "Dark" and (exposure(photo), exposure(found["file"])) == (0.5, -1)
    marks = {item["name"]: item["mark"] for item in call("media", "list")["items"]}
    assert marks["copied.png · Dark"] == "reject" and marks["copied.png"] == "unmarked", marks

    # Two outputs of one project export run never share a name, even with --overwrite.
    collision = root / "copied - Dark.png"
    tiny_png(collision, rgb=(220, 220, 220))
    call("project", "media", "add", collision)
    over = root / "overwrite"
    over_result = call("project", "export", "--destination", over, "--overwrite")
    over_paths = [entry["output"] for entry in over_result["outputs"]]
    assert over_result["outputCount"] == 3 and len(set(over_paths)) == 3, over_result
    assert all(Path(path).is_file() for path in over_paths), over_paths
    call("project", "media", "remove", collision)

    # A copy of a file with a linked look starts unlinked, so changing its look can't change the original's.
    call("look", "link", photo, found["file"])
    call("media", "copy", "create", "--name", "Third", "--file", photo)
    [group] = call("look", "links")
    assert sorted(group["files"]) == sorted([str(photo), found["file"]]), group
    call("media", "copy", "delete", "--name", "Third", "--file", photo)
    call("look", "unlink", photo, found["file"])

    # Renaming a copy keeps its path, edit and mark, enforces name rules, updates exports, and refuses another copy's name.
    renamed_list = call("media", "copy", "rename", "--name", "Dark", "--to", "Moody", "--file", photo)["copies"]
    assert len(renamed_list) == 1 and renamed_list[0]["name"] == "Moody" and renamed_list[0]["file"] == found["file"]
    assert (exposure(photo), exposure(found["file"])) == (0.5, -1)
    assert [item["name"] for item in call("media", "list")["items"]] == ["copied.png", "copied.png · Moody"]
    renamed_marks = {item["name"]: item["mark"] for item in call("media", "list")["items"]}
    assert renamed_marks["copied.png · Moody"] == "reject" and renamed_marks["copied.png"] == "unmarked"
    assert "lutty-vc" not in (project / "project.json").read_text()
    renamed_out = root / "renamed_out"
    call("project", "export", "--destination", renamed_out)
    renamed_files = sorted(p.name for p in renamed_out.iterdir() if p.is_file())
    assert len(renamed_files) == 2 and any(name.startswith("copied - Moody") for name in renamed_files), renamed_files
    assert not any("Dark" in name for name in renamed_files), renamed_files
    call("media", "copy", "create", "--name", "Warm", "--file", photo)
    call("media", "copy", "rename", "--name", "Moody", "--to", "warm", "--file", photo, expected=("E_INVALID", 1))
    call("media", "copy", "rename", "--name", "Moody", "--to", "a" * 61, "--file", photo, expected=("E_INVALID", 1))
    call("media", "copy", "rename", "--name", "Moody", "--to", "Bad/Name", "--file", photo, expected=("E_INVALID", 1))
    call("media", "copy", "rename", "--name", "Moody", "--to", "Bad\x07Name", "--file", photo, expected=("E_INVALID", 1))
    call("media", "copy", "rename", "--name", "Ghost", "--to", "Other", "--file", photo, expected=("E_INVALID", 1))
    case_only = call("media", "copy", "rename", "--name", "Moody", "--to", "moody", "--file", photo)["copies"]
    assert any(c["file"] == found["file"] and c["name"] == "moody" for c in case_only)
    fresh_copies = {c["file"]: c["name"] for c in copies()}
    assert fresh_copies[found["file"]] == "moody", fresh_copies
    assert "copied.png · moody" in [item["name"] for item in call("media", "list")["items"]]
    call("media", "copy", "delete", "--name", "Warm", "--file", photo)

    call("media", "copy", "delete", "--name", "moody", "--file", photo)
    assert copies() == [] and photo.exists() and exposure(photo) == 0.5
    assert [item["name"] for item in call("media", "list")["items"]] == ["copied.png"]

    # Creating a copy from a snapshot starts with the snapshot's edit (including crop and look),
    # does not inherit the original's snapshots, starts unlinked, and leaves the original untouched.
    warmth = lambda file: call("picture", "show", "--file", file)["picture"]["warmth"]
    grade = lambda file: call("grade", "show", "--file", file)
    call("media", "select", photo)
    call("picture", "set", '{"warmth":0.4}', "--file", photo)
    call("picture", "crop", "--aspect", "4:5")
    call("look", "select", "warm")
    call("edit", "snapshot", "create", "--name", "Warm Look", "--file", photo)
    call("picture", "set", '{"warmth":-0.25,"exposure":1}', "--file", photo)
    call("picture", "crop", "--aspect", "1:1")
    call("look", "select", "mono")
    call("media", "copy", "create", "--from-snapshot", "Missing", "--file", photo, expected=("E_INVALID", 1))
    from_snap = call("media", "copy", "create", "--from-snapshot", "Warm Look", "--file", photo)["copies"]
    assert len(from_snap) == 1 and from_snap[0]["name"] == "Warm Look"
    snap_copy = from_snap[0]["file"]
    assert (exposure(snap_copy), warmth(snap_copy)) == (0.5, 0.4)
    assert (grade(snap_copy)["crop"], grade(snap_copy)["look"]) == ("4:5", "warm")
    assert (exposure(photo), warmth(photo)) == (1, -0.25)
    assert (grade(photo)["crop"], grade(photo)["look"]) == ("1:1", "mono")
    assert call("edit", "snapshot", "list", "--file", snap_copy)["snapshots"] == []
    # A second copy from the same snapshot with no --name gets a free name, and starts unlinked even when looks match.
    call("media", "select", photo)
    call("look", "select", "warm")
    call("look", "link", photo, snap_copy)
    second_snap = call("media", "copy", "create", "--from-snapshot", "Warm Look", "--file", photo)["copies"]
    second_copy = [c for c in second_snap if c["file"] != snap_copy][0]
    assert second_copy["name"] == "Copy 1", second_snap
    assert (exposure(second_copy["file"]), warmth(second_copy["file"])) == (0.5, 0.4)
    assert (grade(second_copy["file"])["crop"], grade(second_copy["file"])["look"]) == ("4:5", "warm")
    assert call("edit", "snapshot", "list", "--file", second_copy["file"])["snapshots"] == []
    [snap_group] = call("look", "links")
    assert sorted(snap_group["files"]) == sorted([str(photo), snap_copy]), snap_group
    call("look", "unlink", photo, snap_copy)
    named_snap = call("media", "copy", "create", "--name", "Warm Alt", "--from-snapshot", "Warm Look", "--file", photo)["copies"]
    alt_copy = [c["file"] for c in named_snap if c["name"] == "Warm Alt"][0]
    assert (exposure(alt_copy), warmth(alt_copy)) == (0.5, 0.4)
    assert (grade(alt_copy)["crop"], grade(alt_copy)["look"]) == ("4:5", "warm")
    assert "lutty-vc" not in (project / "project.json").read_text()
    for copy_name in ("Warm Look", "Copy 1", "Warm Alt"):
        call("media", "copy", "delete", "--name", copy_name, "--file", photo)
    assert copies() == [] and (exposure(photo), warmth(photo)) == (1, -0.25)

    # CLI history undo of a relink rewrites virtual copy paths in history, so undoing the copy's edit still works.
    alt_moved = root / "alt-moved.png"
    shutil.copyfile(photo, alt_moved)
    cli.call("workspace", "init")
    cli.call("media", "add", photo)
    ws = json.loads(cli.workspace.read_text())
    ws_photo = ws["state"]["files"][0]
    ws_copy = ws_photo[:-4] + "::lutty-vc=11111111-2222-3333-4444-555555555555.png"
    ws["state"]["files"].append(ws_copy)
    ws["state"]["virtualCopies"] = {ws_copy: {"name": "Dark", "createdAt": 0}}
    cli.workspace.write_text(json.dumps(ws))
    cli.call("picture", "set", '{"exposure":-1}', "--file", ws_copy)
    cli.call("workspace", "relink", ws_copy, alt_moved, expected=("E_MEDIA", 1))
    cli.call("workspace", "relink", ws_photo, alt_moved)
    cli.call("history", "undo")
    cli.call("history", "undo")
    assert cli.call("picture", "show", "--file", ws_copy)["picture"]["exposure"] == 0


@scenario(name="edit_snapshots", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("project", "edit"))
def edit_snapshots(cli, root):
    """Named copies of an edit outlast later edits, a reset and a relink, and come back as one step."""
    folder = root / "shoot"
    folder.mkdir()
    photo = folder / "IMG_0001.png"
    tiny_png(photo, rgb=(180, 90, 60))
    project = root / "Shoot.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", "--folder", folder, without_workspace=True)
    warmth = lambda file: _pcall(cli, project, "picture", "show", "--file", file)["picture"]["warmth"]
    names = lambda file: [s["name"] for s in _pcall(cli, project, "edit", "snapshot", "list", "--file", file)["snapshots"]]
    call = lambda *args, **kw: _pcall(cli, project, *args, "--file", photo, **kw)

    call("picture", "set", '{"warmth":0.32}')
    call("edit", "snapshot", "create", "--name", "Warm")
    call("edit", "snapshot", "create", "--name", " warm ", expected=("E_INVALID", 1))
    call("picture", "set", '{"warmth":-0.2}')
    call("edit", "snapshot", "create", "--name", "Cool")
    call("edit", "reset")
    assert names(photo) == ["Cool", "Warm"] and warmth(photo) == 0

    # A copy, because a project follows a file that is only renamed.
    moved = folder / "copied.png"
    shutil.copyfile(photo, moved)
    photo.unlink()
    _pcall(cli, project, "media", "missing", "relink", photo, moved)
    photo = moved
    call("edit", "snapshot", "restore", "--name", "warm")
    assert names(photo) == ["Cool", "Warm"] and warmth(photo) == 0.32
    call("edit", "snapshot", "delete", "--name", "Warm")
    assert names(photo) == ["Cool"] and warmth(photo) == 0.32

    # Undo takes a restore back whole, and brings back a deleted snapshot.
    cli.call("workspace", "init")
    cli.call("media", "add", photo)
    cli.call("picture", "set", '{"warmth":0.4}')
    cli.call("edit", "snapshot", "create", "--name", "First")
    cli.call("picture", "set", '{"warmth":0.1,"contrast":0.2}')
    cli.call("edit", "snapshot", "restore", "--name", "First")
    assert cli.call("picture", "show")["picture"]["contrast"] == 0
    # Restoring what is already there changes nothing, so there is still one step to undo.
    cli.call("edit", "snapshot", "restore", "--name", "First")
    cli.call("history", "undo")
    assert cli.call("picture", "show")["picture"]["contrast"] == 0.2
    cli.call("edit", "snapshot", "delete", "--name", "First")
    cli.call("history", "undo")
    assert [s["name"] for s in cli.call("edit", "snapshot", "list")["snapshots"]] == ["First"]

    # A snapshot with another look takes the file out of its link, and leaves the others alone.
    other = folder / "linked.png"
    shutil.copyfile(photo, other)
    cli.call("media", "add", other)
    strengths = lambda: [cli.call("grade", "show", "--file", file)["strength"] for file in (photo, other)]
    cli.call("media", "select", photo)
    cli.call("look", "select", "warm", "--strength", 0.5)
    cli.call("edit", "snapshot", "create", "--name", "Half", "--file", photo)
    cli.call("look", "link", photo, other)
    # The same look again, so the link stays.
    cli.call("picture", "set", '{"contrast":0.3}', "--file", photo)
    cli.call("edit", "snapshot", "restore", "--name", "Half", "--file", photo)
    assert len(cli.call("look", "links")) == 1
    cli.call("look", "select", "warm", "--strength", 0.25)
    assert strengths() == [0.25, 0.25]
    cli.call("edit", "snapshot", "restore", "--name", "Half", "--file", photo)
    assert strengths() == [0.5, 0.25] and cli.call("look", "links") == []


@scenario(name="drafts_lifecycle", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("project", "drafts"), legacy_suite="prototype")
def drafts_lifecycle(cli, root):
    """Agent drafts lifecycle in isolated temporary projects, cache, state, and Trash folders."""
    projects_dir, trash_dir, cache_dir, state_dir = root / "projects", root / "trash", root / "previews", root / "state"
    drafts_dir = projects_dir / "Drafts"
    env = {"LUTTY_PROJECTS_DIR": str(projects_dir), "LUTTY_TRASH_DIR": str(trash_dir),
           "LUTTY_CACHE_DIR": str(cache_dir), "LUTTY_STATE_DIR": str(state_dir)}

    def dcall(*args, expected=None):
        return cli.call(*args, expected=expected, without_workspace=True, env_overrides=env)

    def snap(pkg: Path) -> dict[str, bytes]:
        return {str(p.relative_to(pkg)): p.read_bytes() for p in sorted(pkg.rglob("*")) if p.is_file()}

    originals = root / "originals"
    originals.mkdir()
    photo_a, photo_b = originals / "sunset.png", originals / "managed.png"
    tiny_png(photo_a, width=64, height=36, rgb=(80, 100, 120))
    tiny_png(photo_b, width=48, height=32, rgb=(150, 90, 70))
    orig_a_bytes, orig_b_bytes = photo_a.read_bytes(), photo_b.read_bytes()

    # Empty list must not create Drafts/.
    assert dcall("draft", "list")["drafts"] == [] and not drafts_dir.exists()

    # Create a draft with media and an empty stream draft, capture picture before edits, then edit and mark ready.
    created = dcall("draft", "create", "Sunset Post", "--asked", "Square warm version for Instagram", "--media", photo_a)
    draft_path = Path(created["path"])
    assert created["kind"] == "edit" and created["ready"] is False and draft_path.parent.resolve() == drafts_dir.resolve()
    assert (draft_path / "project.json").is_file() and (draft_path / "draft.json").is_file()
    assert dcall("draft", "create", "Live Setup", "--kind", "stream", "--asked", "Check layout")["kind"] == "stream"

    before = {r["name"]: r for r in dcall("draft", "list")["drafts"]}
    pic_before = Path(before["Sunset Post"]["picture"])
    assert image_size(pic_before) == {"width": 64, "height": 36} and not str(pic_before.resolve()).startswith(str(draft_path.resolve()))
    assert before["Live Setup"]["picture"] is None

    _pcall(cli, draft_path, "picture", "set", '{"exposure":1.4,"warmth":0.35}', env_overrides=env)
    _pcall(cli, draft_path, "picture", "crop", "--aspect", "1:1", env_overrides=env)
    updated = dcall("draft", "update", "Sunset Post", "--decided", "Cropped 1:1 and lifted exposure", "--ready", "true")
    assert updated["ready"] is True and "Cropped 1:1" in updated["decided"]

    # Damaged draft beside good drafts: shown with its problem without hiding others or mutating packages.
    damaged = drafts_dir / "Broken.luttyproj"
    damaged.mkdir()
    (damaged / "project.json").write_text("{not valid json")
    (damaged / "draft.json").write_text("{broken")

    before_list_snap = snap(draft_path)
    listed = {r["name"]: r for r in dcall("draft", "list")["drafts"]}
    assert snap(draft_path) == before_list_snap, "draft list must not change any project"
    assert set(listed) == {"Sunset Post", "Live Setup", "Broken"}
    sunset = listed["Sunset Post"]
    pic_after = Path(sunset["picture"])
    assert sunset["ready"] is True and sunset["problem"] is None and not (draft_path / "thumbnail.jpg").exists()
    assert str(pic_after.resolve()).startswith(str((cache_dir / "Drafts").resolve()))
    assert image_size(pic_after) == {"width": 36, "height": 36} and pic_after.read_bytes() != pic_before.read_bytes()
    assert listed["Broken"]["problem"] == "This draft is damaged and can’t be opened." and listed["Broken"]["picture"] is None

    # Save As excludes draft.json; stray draft.json outside Drafts is ignored and refused (including by draft undo).
    saved_as = root / "SavedCopy.luttyproj"
    _pcall(cli, draft_path, "project", "save-as", saved_as, env_overrides=env)
    assert not (saved_as / "draft.json").exists()
    (saved_as / "draft.json").write_text(json.dumps({"asked": "stray", "decided": "", "ready": True}))
    assert all(Path(r["path"]).resolve() != saved_as.resolve() for r in dcall("draft", "list")["drafts"])
    for verb in ("update", "keep", "discard", "undo"):
        args = (verb, saved_as, "--ready", "false") if verb == "update" else (verb, saved_as)
        dcall("draft", *args, expected=("E_PROJECT", 1))
    assert saved_as.is_dir()

    # Locked draft is refused for update, keep, and discard; read-only list still succeeds without a problem.
    with (draft_path / ".project.lock").open("a+b") as lock_file:
        fcntl.flock(lock_file, fcntl.LOCK_EX)
        dcall("draft", "update", draft_path, "--ready", "false", expected=("E_PROJECT_LOCKED", 1))
        dcall("draft", "keep", draft_path, expected=("E_PROJECT_LOCKED", 1))
        dcall("draft", "discard", draft_path, expected=("E_PROJECT_LOCKED", 1))
        listed_locked = {r["name"]: r for r in dcall("draft", "list")["drafts"]}
        assert len(listed_locked) == 3 and listed_locked["Sunset Post"]["problem"] is None

    # Keep with a taken name picks a free name without replacing the existing project; edits, links, recents, and undo work.
    existing = projects_dir / "Sunset Post.luttyproj"
    dcall("project", "init", existing, "--kind", "edit", "--name", "Sunset Post")
    existing_snap = snap(existing)
    dcall("draft", "undo", existing, expected=("E_PROJECT", 1))
    assert existing.is_dir()

    kept = dcall("draft", "keep", "Sunset Post")
    kept_path = Path(kept["path"])
    # It keeps the picture the draft was shown with, or its card has none until it is opened.
    assert (kept_path / "thumbnail.jpg").read_bytes() == pic_after.read_bytes()
    assert kept["renamedForCollision"] is True and kept_path != existing and kept_path.parent.resolve() == projects_dir.resolve()
    assert not draft_path.exists() and not (kept_path / "draft.json").exists() and snap(existing) == existing_snap
    recent_file = state_dir / "recent-projects.json"
    assert cli_path(kept_path) in [e["packagePath"] for e in json.loads(recent_file.read_text())["entries"]]
    assert _pcall(cli, kept_path, "project", "media", "status", env_overrides=env)["missingCount"] == 0
    assert abs(_pcall(cli, kept_path, "picture", "show", "--file", photo_a, env_overrides=env)["picture"]["exposure"] - 1.4) < 1e-6

    undone_keep = dcall(*kept["undoCommand"])
    assert undone_keep["undone"] is True and Path(undone_keep["path"]).resolve() == draft_path.resolve()
    assert not kept_path.exists() and json.loads((draft_path / "draft.json").read_text())["ready"] is True
    assert cli_path(kept_path) not in [e["packagePath"] for e in json.loads(recent_file.read_text())["entries"]]

    # Managed draft: edits and media survive keep, undo of keep, discard --confirm, and undo of discard.
    managed_path = Path(dcall("draft", "create", "Managed Clip", "--asked", "Keep copy", "--media", photo_b, "--media-mode", "managed")["path"])
    _pcall(cli, managed_path, "picture", "set", '{"exposure":0.75}', env_overrides=env)

    def assert_managed_intact(pkg: Path):
        assert _pcall(cli, pkg, "project", "media", "status", env_overrides=env)["missingCount"] == 0
        assert abs(_pcall(cli, pkg, "picture", "show", env_overrides=env)["picture"]["exposure"] - 0.75) < 1e-6

    kept_m = dcall("draft", "keep", managed_path)
    kept_m_path = Path(kept_m["path"])
    assert not managed_path.exists() and not (kept_m_path / "draft.json").exists()
    assert_managed_intact(kept_m_path)
    assert Path(dcall(*kept_m["undoCommand"])["path"]).resolve() == managed_path.resolve()
    assert not kept_m_path.exists() and (managed_path / "draft.json").is_file()
    assert_managed_intact(managed_path)

    dcall("draft", "discard", managed_path, expected=("E_PROJECT", 1))
    assert managed_path.is_dir() and not trash_dir.exists()
    discarded_m = dcall("draft", "discard", managed_path, "--confirm")
    trash_m = Path(discarded_m["trashPath"])
    assert len(discarded_m["containedMediaPaths"]) == 1 and trash_m.parent.resolve() == trash_dir.resolve()
    assert not managed_path.exists() and (trash_m / "draft.json").is_file()
    assert Path(dcall(*discarded_m["undoCommand"])["path"]).resolve() == managed_path.resolve()
    assert not trash_m.exists() and (managed_path / "draft.json").is_file()
    assert_managed_intact(managed_path)

    discarded_ref = dcall("draft", "discard", draft_path)
    trash_ref = Path(discarded_ref["trashPath"])
    assert discarded_ref["containedMediaPaths"] == [] and not draft_path.exists() and trash_ref.parent.resolve() == trash_dir.resolve()
    assert Path(dcall("draft", "undo")["path"]).resolve() == draft_path.resolve()
    assert not trash_ref.exists() and (draft_path / "draft.json").is_file()

    # Originals outside packages are unchanged byte-for-byte.
    assert photo_a.read_bytes() == orig_a_bytes and photo_b.read_bytes() == orig_b_bytes


@scenario(tags=("project", "drafts", "automation"))
def draft_shoot_replay(cli, root):
    """A local agent can change one slide without losing the edit or the contributing frames."""
    env = {"LUTTY_PROJECTS_DIR": str(root / "projects"), "LUTTY_CACHE_DIR": str(root / "cache"),
           "LUTTY_STATE_DIR": str(root / "state")}

    def draft(*args, expected=None):
        return cli.call("draft", *args, without_workspace=True, env_overrides=env, expected=expected)

    photos = [root / f"shot {i}.png" for i in range(13)]
    for i, photo in enumerate(photos):
        tiny_png(photo, width=64, height=36, rgb=(30 + 10 * i, 80, 120))
    originals = {photo: photo.read_bytes() for photo in photos}
    picks = photos[:8][::-1]
    options = [v for p in picks for v in ("--pick", p)] + [v for p in photos[8:11] for v in ("--alternative", p)]
    first = draft("shoot", "Night", "--asked", "Eight pictures", "--decided", "Sharpest city views",
                  *options, "--source", f"2={photos[11]}", "--source", f"2={photos[12]}")
    assert not first["ready"] and len(first["alternatives"]) == 3
    assert [Path(p).name for p in first["picks"]] == [p.name for p in picks]
    project = Path(first["path"])
    _pcall(cli, project, "picture", "set", '{"exposure":0.4}', env_overrides=env)
    changed = draft("replay", project, "--replace", picks[1], "--with", photos[9], "--warmth", "0.25")
    expected = first["picks"].copy()
    expected[1] = first["alternatives"][1]
    assert changed["picks"] == expected and changed["sources"] == first["sources"]
    again = draft("replay", changed["path"])
    assert again["picks"] == expected and again["sources"] == changed["sources"]
    assert len({first["path"], changed["path"], again["path"]}) == 3
    for result in (first, again):
        def read(*args):
            return _pcall(cli, result["path"], *args, env_overrides=env)

        marked = read("media", "list", "--mark", "pick")["items"]
        assert {item["name"] for item in marked} == {Path(p).name for p in result["picks"]}
        picture = read("picture", "show", "--file", picks[0])["picture"]
        assert picture["exposure"] == 0.4 and picture.get("warmth", 0) == (0 if result is first else 0.25)
        rows = {Path(r["absolutePath"]).name: r for r in read("project", "media", "status")["items"]}
        for frame in photos[11:]:
            assert rows[frame.name]["roleHint"] == "source-for:" + rows[picks[1].name]["id"]
    draft("replay", project, "--replace", picks[1], "--with", picks[0], expected=("E_USAGE", 2))
    draft("replay", project, "--send", expected=("E_USAGE", 2))
    assert all(p.read_bytes() == data for p, data in originals.items())
    photos[-1].unlink()
    error = draft("replay", project, expected=("E_MEDIA", 1))
    assert photos[-1].name in error and len(draft("list")["drafts"]) == 3
    restored = root / "recovered.png"
    restored.write_bytes(originals[photos[-1]])
    _pcall(cli, project, "project", "media", "relink", photos[-1], restored, env_overrides=env)
    relinked = draft("replay", project)
    assert {Path(k).name for k in relinked["sources"]} == {restored.name, photos[11].name}
    assert set(relinked["sources"].values()) == {first["picks"][1]}

    output = root / "recover"
    output.mkdir()
    picks[1].unlink()
    error = draft("replay", project, "--recover-missing", output, expected=("E_MEDIA", 1))
    assert picks[1].name in error and "recipe" in error and not list(output.iterdir())

    # Generated stand-ins exercise evidence checks before a RAW decoder is needed.
    merged = root / "sky.tiff"
    merged.write_bytes(originals[picks[1]])
    frames = [root / f"DSC0100{i}.ARW" for i in range(3)]
    for i, frame in enumerate(frames):
        frame.write_bytes(originals[photos[i]])
    recipe = root / "burst.json"
    recipe.write_text(json.dumps({
        "version": 1, "referenceIndex": 1, "portrait": False,
        "sources": [{"name": f.name, "seconds": 0.01, "sha256": hashlib.sha256(f.read_bytes()).hexdigest()}
                    for f in frames],
    }))
    links = [v for frame in reversed(frames) for v in ("--source", f"1={frame}")]
    saved = draft("shoot", "Sky", "--asked", "Clean sky", "--decided", "Sharp middle frame",
                  "--pick", merged, *links, "--recipe", f"1={recipe}")
    recipe.unlink()
    copy = draft("replay", saved["path"], "--recover-missing", output)
    assert copy["recovered"] == {} and copy["picks"] == saved["picks"]
    merged.unlink()
    assert merged.name in draft("replay", copy["path"], expected=("E_MEDIA", 1))
    frames[0].write_bytes(originals[photos[4]])
    sentinel = output / merged.name
    sentinel.write_bytes(b"existing")
    error = draft("replay", copy["path"], "--recover-missing", output, expected=("E_MEDIA", 1))
    assert merged.name in error and "do not match the recipe" in error, error
    assert list(output.iterdir()) == [sentinel] and sentinel.read_bytes() == b"existing"
    assert not merged.exists() and frames[0].read_bytes() == originals[photos[4]]


@scenario(name="spatial_session_replay", tags=("project", "spatial", "automation"))
def spatial_session_replay(cli, root):
    project = root / "Object.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)
    reel = root / "Reel.luttyproj"
    cli.call("project", "init", reel, "--kind", "reel", without_workspace=True)
    _pcall(cli, reel, "spatial", "list", expected=("E_PROJECT_KIND_MISMATCH", 1))
    cli.call("spatial", "list", without_workspace=True, expected=("E_USAGE", 2))

    def spatial(*args, expected=None):
        return _pcall(cli, project, "spatial", *args, expected=expected)

    photos = root / "photos"
    photos.mkdir()
    for i in range(6):
        tiny_png(photos / f"view-{i}.png", rgb=(30 * i, 120, 200 - 20 * i))
    initial = spatial("prepare", photos, "--name", "Cup")["session"]
    session = initial["id"]
    assert [item["id"] for item in spatial("list")["sessions"]] == [session]
    views = [view["id"] for view in initial["views"]]
    assert len(views) == 6
    spatial("group", session, "group", *views[:2])
    spatial("group", session, "group", *views[2:4])
    spatial("select", session, "include", *views)
    spatial("select", session, "exclude", views[-1])
    adjusted = spatial("set", session, "--width-metres", "0.12", "--mask", "off")["session"]
    assert adjusted["views"][0]["group"] == adjusted["views"][1]["group"]
    assert adjusted["views"][2]["group"] == adjusted["views"][3]["group"] != adjusted["views"][0]["group"]
    assert not adjusted["mask"] and adjusted["widthMetres"] == 0.12
    _pcall(cli, project, "history", "undo")
    assert "widthMetres" not in spatial("inspect", session)["session"]
    _pcall(cli, project, "history", "redo")
    assert spatial("inspect", session)["session"] == adjusted
    spatial("export", session, root / "cup.glb", "--preset", "glb", expected=("E_EXPORT", 1))

    # Same-volume renames can be followed by a bookmark. Simulate an offline
    # original drive and a separate backup with different file identities.
    moved = shutil.copytree(photos, root / "moved")
    shutil.rmtree(photos)
    assert set(spatial("inspect", session)["missing"]) == set(views)
    spatial("reconstruct", session, "--resume", expected=("E_MEDIA", 1))
    spatial("relink", session, root, expected=("E_MEDIA", 1))
    assert spatial("inspect", session)["session"] == adjusted
    fixed = spatial("relink", session, moved)
    assert not fixed["missing"] and fixed["included"] == 5
    assert [view["id"] for view in fixed["session"]["views"]] == views
    recipe = root / "cup.json"
    spatial("recipe", session, recipe)
    assert str(root) not in recipe.read_text().replace("\\/", "/")
    replay = spatial("replay", recipe, moved, "--name", "Second cup")["session"]
    assert replay["id"] != session and replay["name"] == "Second cup"
    assert replay["widthMetres"] == 0.12 and not replay["mask"]
    assert [v["included"] for v in replay["views"]] == [True] * 5 + [False]
    assert replay["views"][0]["group"] == replay["views"][1]["group"]
    _pcall(cli, project, "history", "undo")
    assert len(spatial("list")["sessions"]) == 1
    spatial("remove", session)
    assert not spatial("list")["sessions"]
    _pcall(cli, project, "history", "undo")
    assert spatial("inspect", session)["session"] == fixed["session"]


@scenario(name="spatial_sample_room", tags=("project", "spatial", "export"))
def spatial_sample_room(cli, root):
    project = root / "Room.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)
    for preset in ("game", "exploration", "assets"):
        folder = root / preset
        args = ("spatial", "room", folder, "--preset", preset)
        result = _pcall(cli, project, *args)
        assert result["preset"] == preset and result["bytes"] > 0
        files = {path: path.stat().st_size for path in folder.rglob("*") if path.is_file()}
        assert result["bytes"] == sum(files.values())
        assert any(path.suffix == ".glb" and path.read_bytes()[:4] == b"glTF" for path in files)
        _pcall(cli, project, *args, expected=("E_EXISTS", 1))
        assert all(path.stat().st_size == size for path, size in files.items())
    assert not _pcall(cli, project, "spatial", "list")["sessions"]


@scenario(name="spatial_video_replay", tags=("project", "spatial", "automation"), needs_ffmpeg=True, needs_samples=False)
def spatial_video_replay(cli, root):
    from .fixtures import make_video

    project = root / "Video.luttyproj"
    cli.call("project", "init", project, "--kind", "edit", without_workspace=True)
    movie = root / "Private-name.mp4"
    make_video(movie, "0x425691", duration=1.0, fps=10)
    original = movie.read_bytes()
    result = _pcall(cli, project, "spatial", "video", movie, "--samples", "6")
    session = result["session"]
    sid = session["id"]
    assert result["included"] == 0  # Solid colour has no usable features.
    times = [float(v["metadata"]["Movie time (seconds)"]) for v in session["views"]]
    assert len(times) == 6 and times == sorted(set(times))
    _pcall(cli, project, "spatial", "select", sid, "include", session["views"][1]["id"])
    recipe = root / "views.json"
    _pcall(cli, project, "spatial", "recipe", sid, recipe)
    assert str(root) not in recipe.read_text().replace("\\/", "/")
    assert _pcall(cli, project, "automation", "validate", recipe)["views"] == 6
    copy = root / "Moved.mp4"
    movie.rename(copy)
    assert _pcall(cli, project, "spatial", "inspect", sid)["movieMissing"]
    _pcall(cli, project, "spatial", "relink-video", sid, copy)
    replay = _pcall(cli, project, "automation", "apply", recipe, "--file", copy)
    assert replay["included"] == 1 and replay["session"]["id"] != sid
    _pcall(cli, project, "history", "undo")
    assert len(_pcall(cli, project, "spatial", "list")["sessions"]) == 1
    assert copy.read_bytes() == original
