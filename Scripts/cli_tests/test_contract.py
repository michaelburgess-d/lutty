"""Contract, CLI parity, hardening, settings, updates, models store, and command palette scenarios."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
import re
import shutil
import subprocess

from .fixtures import inspect_still_metadata, tiny_png, write_jpeg_with_exif, write_png
from .harness import ROOT, SAMPLES, digest, scenario


@scenario(name="contract", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract",), legacy_suite="prototype")
def contract(cli, root):
    inventory = cli.call("capabilities", without_workspace=True)
    commands = {entry["command"]: entry for entry in inventory["commands"]}
    assert len(commands) == len(inventory["commands"])
    assert {entry["status"] for entry in commands.values()} <= {"ready", "partial", "planned"}
    assert {"media open", "media cull analyze", "media cull list", "media cull groups",
            "media cull auto-pick", "media cull reject-flagged",
            "look preview", "grade auto", "picture crop", "transport scrub",
            "export run", "ui screenshot"} <= commands.keys()
    assert commands["auto bias set"]["usage"] == (
        "auto bias set JSON [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video] [--strength N]"
    ), commands["auto bias set"]
    assert commands["auto bias remove"]["usage"] == (
        "auto bias remove [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video]"
    ), commands["auto bias remove"]
    assert commands["audio profile"]["usage"] == (
        "audio profile [--file PATH | --scope SCOPE] [--track SPEC] [--no-cache]"
    ), commands["audio profile"]
    assert commands["audio match"]["usage"] == (
        "audio match [--file PATH | --scope SCOPE] [--mode off|levels|tone] [--reference PATH] [--keep-reference] [--speech-target LUFS] [--ambience-offset DB] [--max-boost DB] [--track SPEC] [--dry-run] [--no-cache]"
    ), commands["audio match"]

    help_env = cli.env()
    plain_help = subprocess.run(
        [cli.binary, "help"],
        capture_output=True,
        text=True,
        timeout=30,
        env=help_env,
    )
    assert plain_help.returncode == 0 and "Usage: lutty-cli" in plain_help.stdout, (
        plain_help.returncode, plain_help.stdout, plain_help.stderr
    )

    help_all = cli.call("help", "--all", without_workspace=True)
    help_entries = help_all["commands"]
    assert [entry["id"] for entry in help_entries] == [entry["command"] for entry in inventory["commands"]]
    error_codes = help_all["errorCodes"]
    assert isinstance(error_codes, list) and error_codes == sorted(set(error_codes)), error_codes
    assert all(isinstance(code, str) and code.startswith("E_") for code in error_codes), error_codes
    assert {"E_USAGE", "E_WORKSPACE", "E_PROJECT_LOCKED", "E_PROJECT_KIND_MISMATCH", "E_NOT_IMPLEMENTED"} <= set(error_codes)

    sources = ROOT / "Sources"
    used = {code for file in sources.rglob("*.swift") if file.name != "CommandInventory.swift"
            for code in re.findall(r'"(E_[A-Z_]+)"', file.read_text())}
    assert set(error_codes) == used, set(error_codes) ^ used

    help_by_id = {entry["id"]: entry for entry in help_entries}
    valid_project_kinds = {"edit", "reel", "composite", "stream"}
    for entry in help_entries:
        args_spec = entry["arguments"]
        assert isinstance(args_spec["min"], int) and isinstance(args_spec["max"], int)
        assert 0 <= args_spec["min"] <= args_spec["max"], entry
        assert entry["changes"] in {"none", "edits", "depends"}, entry
        assert isinstance(entry["dryRun"], bool), entry
        assert set(entry["projectKinds"]) <= valid_project_kinds, entry
        assert entry["usage"] == entry["id"] or entry["usage"].startswith(entry["id"] + " "), entry
        opt_names = [opt["name"] for opt in entry["options"]]
        assert opt_names == sorted(opt_names), entry
        for opt in entry["options"]:
            assert isinstance(opt["takesValue"], bool) and isinstance(opt["repeatable"], bool), opt
            if "values" in opt:
                assert opt["takesValue"] is True and isinstance(opt["values"], list) and len(opt["values"]) >= 2, opt

    def check_help(entry):
        usage_words = entry["usage"].split()[:len(entry["id"].split())]
        assert usage_words == entry["id"].split(), entry
        result = subprocess.run(
            [cli.binary, *usage_words, "--help"],
            capture_output=True,
            text=True,
            timeout=30,
            env=help_env,
        )
        assert result.returncode == 0 and result.stdout.strip() == entry["usage"], (
            entry, result.returncode, result.stdout, result.stderr
        )
        single = subprocess.run(
            [cli.binary, "--json", "help", *usage_words],
            capture_output=True,
            text=True,
            timeout=30,
            env=help_env,
        )
        assert single.returncode == 0, (entry, single.returncode, single.stdout, single.stderr)
        envelope = json.loads(single.stdout)
        assert envelope["version"] == 1 and envelope["ok"] is True and envelope["result"] == entry, (entry, envelope)

    with ThreadPoolExecutor(max_workers=8) as pool:
        list(pool.map(check_help, help_entries))

    look_apply = cli.call("help", "look", "apply", without_workspace=True)
    assert look_apply == {
        "id": "look apply",
        "usage": "look apply [--scope current|selection|filtered|picked|all] [--include-input] [--dry-run]",
        "status": "ready",
        "arguments": {"min": 0, "max": 0},
        "options": [
            {"name": "dry-run", "takesValue": False, "repeatable": False},
            {"name": "include-input", "takesValue": False, "repeatable": False},
            {
                "name": "scope",
                "takesValue": True,
                "repeatable": False,
                "values": ["current", "selection", "filtered", "picked", "all"],
            },
        ],
        "changes": "edits",
        "dryRun": True,
        "projectKinds": ["edit", "reel", "composite", "stream"],
    }, look_apply

    mask_status = cli.call("help", "mask", "status", without_workspace=True)
    assert mask_status["changes"] == "none" and mask_status["dryRun"] is False, mask_status
    assert help_by_id["picture set"]["changes"] == "edits" and help_by_id["picture set"]["dryRun"] is True
    for command in ("media places", "recipe save"):
        assert help_by_id[command]["changes"] == "depends", help_by_id[command]
    # These need no lock on a project, but change something else that is saved.
    for command in ("auto bias save-from", "cache clear", "camera latest", "record session recover"):
        assert help_by_id[command]["changes"] == "edits", help_by_id[command]
    assert "stream" not in help_by_id["project export"]["projectKinds"]
    assert help_by_id["unify plan"]["projectKinds"] == ["reel"] and help_by_id["unify plan"]["changes"] == "none"
    assert help_by_id["export run"]["projectKinds"] == ["edit", "reel", "composite"]
    mask_set_opts = {opt["name"]: opt for opt in help_by_id["mask set"]["options"]}
    assert mask_set_opts["point"]["repeatable"] is True and "subject" in mask_set_opts["kind"]["values"]

    frames_guide = cli.call("help", "frames", without_workspace=True)
    assert "guide" in frames_guide and "commands" in frames_guide, frames_guide
    cli.call("help", "no", "such", "command", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("help", "mask", "status", "extra", expected=("E_USAGE", 2), without_workspace=True)

    cli.call("media", "open", expected=("E_USAGE", 2))
    cli.call("workspace", "status", expected=("E_WORKSPACE", 1))
    cli.call("workspace", "init")
    cli.call("workspace", "init", expected=("E_EXISTS", 1))
    cli.call("view", "pan", "nan", "0", expected=("E_USAGE", 2))
    baseline = digest(cli.workspace)
    if commands["workspace recent"]["status"] == "planned":
        cli.call("workspace", "recent", expected=("E_NOT_IMPLEMENTED", 3))
        assert digest(cli.workspace) == baseline


@scenario(name="cli_parity", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract", "parity"), legacy_suite="prototype")
def cli_parity(cli, root):
    inventory = cli.call("capabilities", without_workspace=True)
    raw_commands = inventory.get("commands")
    assert isinstance(raw_commands, list) and raw_commands, inventory
    cap_list = [entry["command"] for entry in raw_commands]
    assert all(isinstance(cid, str) and cid for cid in cap_list), raw_commands
    assert len(cap_list) == len(set(cap_list)), "duplicate command ids in capabilities"
    cap_ids = set(cap_list)

    parity = json.loads((ROOT / "Tests/Resources/cli-parity.json").read_text())
    json_commands = parity["commands"]
    json_ids = {entry["id"] for entry in json_commands}

    doc_path = ROOT / "Docs/CLI.md" if (ROOT / "Docs/CLI.md").is_file() else ROOT / "CLI.md"
    doc_text = doc_path.read_text()
    # Exclude the Parity inventory gap table so planned-command mentions do not count as command docs.
    doc_body = re.sub(r"(?ms)^## Parity inventory\b.*?(?=^## |\Z)", "", doc_text)
    expanded = set()
    for match in re.finditer(r"`([a-z][a-z0-9-]*(?:\s+[a-z][a-z0-9-]*)?)\s+([a-z][a-z0-9-]*(?:/[a-z][a-z0-9-]*)+)`", doc_body):
        prefix = match.group(1)
        for verb in match.group(2).split("/"):
            expanded.add(f"{prefix} {verb}")
    list_re = re.compile(
        r"`([a-z][a-z0-9-]*(?:\s+[a-z][a-z0-9-]*)?)\s+([a-z][a-z0-9-]*)(?:\s+[^`]*)?`"
        r"((?:(?:\s*,\s*|\s+and\s+)`[a-z][a-z0-9-]*(?:\s+[^`]*)?`)+)"
    )
    for match in list_re.finditer(doc_body):
        prefix = match.group(1)
        expanded.add(f"{prefix} {match.group(2)}")
        for verb in re.findall(r"`([a-z][a-z0-9-]*)(?:\s+[^`]*)?`", match.group(3)):
            expanded.add(f"{prefix} {verb}")

    def in_cli_doc(cmd_id):
        if cmd_id in expanded:
            return True
        if re.search(r"(?<![A-Za-z0-9_-])" + re.escape(cmd_id) + r"(?![A-Za-z0-9_-])", doc_body):
            return True
        parts = cmd_id.split()
        prefix = " ".join(parts[:-1])
        verb = parts[-1]
        for match in re.finditer(r"(?<![A-Za-z0-9_-])" + re.escape(prefix) + r"\s+([a-z][a-z0-9-]*(?:/[a-z][a-z0-9-]*)+)", doc_body):
            if verb in match.group(1).split("/"):
                return True
        return False

    in_cap_not_json = sorted(cap_ids - json_ids)
    in_json_not_cap = sorted(json_ids - cap_ids)
    json_cap_mismatch = sorted(entry["id"] for entry in json_commands if entry["inCapabilities"] != (entry["id"] in cap_ids))
    in_cap_not_doc = sorted(cid for cid in cap_ids if not in_cli_doc(cid))
    json_doc_mismatch = sorted(entry["id"] for entry in json_commands if entry["inCLIdoc"] != in_cli_doc(entry["id"]))

    strict = os.environ.get("LUTTY_PARITY_STRICT") == "1"
    report = (
        f"cli_parity ({'strict' if strict else 'report-only'}; capabilities={len(cap_ids)}, json={len(json_ids)}):\n"
        f"  inCapabilitiesNotInJSON ({len(in_cap_not_json)}): {in_cap_not_json}\n"
        f"  inJSONNotInCapabilities ({len(in_json_not_cap)}): {in_json_not_cap}\n"
        f"  jsonInCapabilitiesMismatch ({len(json_cap_mismatch)}): {json_cap_mismatch}\n"
        f"  inCapabilitiesNotInCLIdoc ({len(in_cap_not_doc)}): {in_cap_not_doc}\n"
        f"  jsonInCLIdocMismatch ({len(json_doc_mismatch)}): {json_doc_mismatch}"
    )
    if strict:
        assert not in_cap_not_json, f"{report}\ncapabilities missing from cli-parity.json: {in_cap_not_json}"
        assert not in_json_not_cap, f"{report}\ncli-parity.json commands missing from capabilities: {in_json_not_cap}"
        assert not json_cap_mismatch, f"{report}\ncli-parity.json inCapabilities mismatch: {json_cap_mismatch}"
        assert not in_cap_not_doc, f"{report}\ncapabilities commands missing from CLI.md: {in_cap_not_doc}"
        assert not json_doc_mismatch, f"{report}\ncli-parity.json inCLIdoc mismatch: {json_doc_mismatch}"
    return report


@scenario(name="hardening", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract", "security"), legacy_suite="prototype")
def hardening(cli, root):
    sample = root / "sample.png"
    tiny_png(sample)
    cli.call("workspace", "init")
    cli.call("media", "add", sample)
    cli.call("media", "select", sample)

    # Dangling symlinks must be rejected early via lstat without creating targets.
    missing_png = root / "missing-preview-target.png"
    dangling_png = root / "dangling-preview.png"
    dangling_png.symlink_to(missing_png)
    cli.call("look", "preview", "warm", dangling_png, expected=("E_EXISTS", 1))
    assert dangling_png.is_symlink() and not missing_png.exists()

    missing_debug = root / "missing-debug-target.json"
    dangling_debug = root / "dangling-debug.json"
    dangling_debug.symlink_to(missing_debug)
    cli.call("debug", "info", dangling_debug, expected=("E_EXISTS", 1))
    assert dangling_debug.is_symlink() and not missing_debug.exists()

    debug_out = root / "debug.json"
    cli.call("debug", "info", debug_out)
    assert debug_out.is_file()
    cli.call("debug", "info", debug_out, expected=("E_EXISTS", 1))

    # Bounded reads reject oversized JSON option files (> 4 MiB) and manifests (> 16 MiB).
    big_option = root / "oversized-option.json"
    with big_option.open("wb") as stream:
        stream.truncate(4 * 1024 * 1024 + 1)
    cli.call("edit", "recipe", "--recipe-file", big_option, expected=("E_USAGE", 2))
    cli.call("export", "batch", root / "out", "--settings-file", big_option, "--dry-run", expected=("E_USAGE", 2))

    bad_utf8 = root / "bad-utf8.json"
    bad_utf8.write_bytes(b"\xff\xfe")
    cli.call("edit", "recipe", "--recipe-file", bad_utf8, expected=("E_USAGE", 2))

    big_manifest = root / "oversized-manifest.txt"
    with big_manifest.open("wb") as stream:
        stream.truncate(16 * 1024 * 1024 + 1)
    cli.call("export", "batch", root / "out", "--files-from", big_manifest, "--dry-run", expected=("E_USAGE", 2))
    cli.call("export", "batch", root / "out", "--files-from", "-", "--dry-run",
             stdin="a" * (16 * 1024 * 1024 + 1), expected=("E_USAGE", 2))


@scenario(name="picture_privacy", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract", "security"))
def picture_privacy(cli, root):
    """Every command that writes a picture leaves out where the photo was taken and with which camera."""
    photo = root / "photo.jpg"
    write_jpeg_with_exif(photo, latitude=51.5, longitude=-0.12, make="Test", model="Test Camera")
    original = inspect_still_metadata([photo])[str(photo)]
    assert original["hasGPS"] and original["model"] == "Test Camera", original
    out = root / "out"
    out.mkdir()
    cli.call("workspace", "init")
    cli.call("media", "add", photo)
    cli.call("media", "select", photo)
    cli.call("look", "preview", "warm", out / "look.jpg")
    cli.call("look", "compare", "creative", out / "compare.jpg")
    cli.call("view", "render", out / "view.jpg")
    cli.call("export", "preview", out / "preview.jpg")
    cli.call("frames", "treat", photo, out / "treat.jpg", without_workspace=True)
    for command in ("frame", "export"):
        subprocess.run([cli.binary, command, photo, out / f"{command}.jpg"], env=cli.env(), check=True, capture_output=True)
    written = inspect_still_metadata(sorted(out.iterdir()))
    assert len(written) == 7, written
    leaks = {path: found for path, found in written.items() if found["hasGPS"] or "model" in found}
    assert not leaks, leaks


@scenario(name="settings", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract", "settings"), legacy_suite="prototype")
def settings(cli, root):
    listed = cli.call("settings", "list", without_workspace=True)
    assert listed["count"] >= 35 and listed["overrideCount"] == 0, listed
    assert all(entry.get("affectsRendering") is False for entry in listed["settings"])
    keys = {entry["key"] for entry in listed["settings"]}
    assert {"appearance.theme", "media.placeNames.enabled", "editing.brush.defaultSize",
            "editing.shotMatch.defaultMode", "appearance.layout.side"} <= keys

    editing = cli.call("settings", "list", "--section", "editing", without_workspace=True)
    assert editing["count"] > 0 and all(e["section"] == "editing" for e in editing["settings"]), editing

    privacy = cli.call("settings", "list", "--section", "privacy", without_workspace=True)
    assert privacy["count"] >= 2 and all(e["value"] in (False, "disconnected", None) for e in privacy["settings"]), privacy

    searched = cli.call("settings", "list", "--search", "tooltip", without_workspace=True)
    assert searched["count"] >= 3 and all("tooltip" in e["key"] for e in searched["settings"]), searched

    # Dynamic theme default & choice check (supports neon default introduced in v2.0.0-rc2)
    theme = cli.call("settings", "get", "appearance.theme", without_workspace=True)
    default_theme = theme["default"]
    theme_choices = [c["value"] if isinstance(c, dict) else c for c in theme.get("choices", [])]
    assert theme["value"] == default_theme and theme["isOverridden"] is False and theme["affectsRendering"] is False, theme
    assert "neon" in theme_choices, (theme_choices, theme)
    alt_theme = next((c for c in theme_choices if c != default_theme), "graphite")

    # Choices that change how Lutty behaves: each starts at the approved default, takes its other values, and
    # refuses anything else.
    for key, default, others in [
        ("interface.reopenLastProject", True, [False]),
        ("general.dontSave", "trash", ["keepCopy"]),
        ("general.scrollOverControls", "panel", ["value"]),
        ("appearance.viewer.openingZoom", "fit", ["actualSize"]),
        ("appearance.layout.expandPreviewHides", "everything", ["inspector"]),
        ("export.location", "omit", ["include"]),
        ("timeline.reelPreviewsWhileIdle", True, [False]),
        ("export.newProject.photoPreset", "original", ["lastUsed", "print-4x6", "user:my-preset"]),
        ("export.newProject.videoPreset", "original", ["lastUsed", "youtube-4k", "user:my-preset"]),
        ("record.stopCue.onAir", "recording", ["recordingAndBroadcast"]),
    ]:
        shown = cli.call("settings", "get", key, without_workspace=True)
        assert shown["value"] == default and shown["default"] == default, shown
        for value in others:
            text = str(value).lower() if isinstance(value, bool) else value
            cli.call("settings", "set", key, text, without_workspace=True)
            assert cli.call("settings", "get", key, without_workspace=True)["value"] == value, key
        cli.call("settings", "set", key, "__invalid__", expected=("E_USAGE", 2), without_workspace=True)
        assert cli.call("settings", "get", key, without_workspace=True)["value"] == others[-1], key
        cli.call("settings", "reset", key, without_workspace=True)
    shown = cli.call("settings", "get", "export.newProject.photoPreset", without_workspace=True)
    assert shown["alsoAccepts"] == "user:<name>", shown

    # Valid sets across types: choice, float range, int choices, string list, optional string
    set_theme = cli.call("settings", "set", "appearance.theme", alt_theme, without_workspace=True)
    assert set_theme["oldValue"] == default_theme and set_theme["newValue"] == alt_theme
    assert set_theme["changed"] is True and set_theme["isOverridden"] is True

    set_delay = cli.call("settings", "set", "editing.stylePreviewDelay", "1.2", without_workspace=True)
    assert set_delay["newValue"] == 1.2 and set_delay["isOverridden"] is True

    set_multi = cli.call("settings", "set", "appearance.layout.multiPerPage", "6", without_workspace=True)
    assert set_multi["newValue"] == 6 and set_multi["isOverridden"] is True

    set_steps = cli.call("settings", "set", "editing.enhance.stillSteps", "tone,level", without_workspace=True)
    assert set_steps["newValue"] == ["tone", "level"] and set_steps["isOverridden"] is True

    set_ffmpeg = cli.call("settings", "set", "tools.ffmpegPath", "/opt/homebrew/bin/ffmpeg", without_workspace=True)
    assert set_ffmpeg["newValue"] == "/opt/homebrew/bin/ffmpeg" and set_ffmpeg["isOverridden"] is True

    # Invalid sets: unknown key, out-of-range, disallowed choice/int
    cli.call("settings", "set", "unknown.key", "1", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "set", "editing.stylePreviewDelay", "9.9", expected=("E_USAGE", 2), without_workspace=True)
    cli.call("settings", "set", "appearance.theme", "__invalid_theme__", expected=("E_USAGE", 2), without_workspace=True)

    changed = cli.call("settings", "list", "--changed", without_workspace=True)
    changed_keys = {entry["key"] for entry in changed["settings"]}
    assert changed_keys == {
        "appearance.theme",
        "editing.stylePreviewDelay",
        "appearance.layout.multiPerPage",
        "editing.enhance.stillSteps",
        "tools.ffmpegPath",
    }, changed_keys

    # Export overrides-only JSON + E_EXISTS guard
    exported_path = root / "settings-export.json"
    exported = cli.call("settings", "export", exported_path, without_workspace=True)
    assert exported["version"] == 2 and exported["overrideCount"] == 5 and exported_path.is_file()
    cli.call("settings", "export", exported_path, expected=("E_EXISTS", 1), without_workspace=True)
    payload = json.loads(exported_path.read_text())
    assert payload["version"] == 2 and set(payload["overrides"].keys()) == changed_keys

    # Reset validation + single key + section + all
    cli.call("settings", "reset", expected=("E_USAGE", 2), without_workspace=True)
    reset_one = cli.call("settings", "reset", "tools.ffmpegPath", without_workspace=True)
    assert reset_one["scope"] == "key" and reset_one["resetKeys"] == ["tools.ffmpegPath"]
    reset_sec = cli.call("settings", "reset", "--section", "editing", without_workspace=True)
    assert reset_sec["scope"] == "section" and set(reset_sec["resetKeys"]) == {
        "editing.stylePreviewDelay", "editing.enhance.stillSteps"
    }
    reset_all = cli.call("settings", "reset", "--all", without_workspace=True)
    assert reset_all["scope"] == "all" and set(reset_all["resetKeys"]) == {
        "appearance.theme", "appearance.layout.multiPerPage"
    }

    # Import --dry-run (with unknownKeys), real import, and atomic invalid import rejection
    with_unknown = root / "settings-import-unknown.json"
    payload["overrides"]["future.unrecognizedOption"] = "experimental"
    with_unknown.write_text(json.dumps(payload, indent=2))
    dry = cli.call("settings", "import", with_unknown, "--dry-run", without_workspace=True)
    assert dry["dryRun"] is True and dry["applied"] is False and dry["changeCount"] == 5
    assert dry["unknownKeys"] == ["future.unrecognizedOption"], dry

    applied = cli.call("settings", "import", with_unknown, without_workspace=True)
    assert applied["applied"] is True and applied["changeCount"] == 5
    assert cli.call("settings", "get", "appearance.theme", without_workspace=True)["value"] == alt_theme

    bad_import = root / "settings-import-bad.json"
    bad_import.write_text(json.dumps({
        "version": 2,
        "overrides": {"appearance.theme": default_theme, "appearance.layout.multiPerPage": 7},
    }))
    cli.call("settings", "import", bad_import, expected=("E_USAGE", 2), without_workspace=True)
    assert cli.call("settings", "get", "appearance.theme", without_workspace=True)["value"] == alt_theme

    # Error-path checks: FIFO import & corrupt on-disk overrides.json (no clobber)
    import_fifo = root / "settings-import.fifo"
    os.mkfifo(import_fifo)
    cli.call("settings", "import", import_fifo, expected=("E_USAGE", 2), without_workspace=True)
    fault_dir = root / "settings-fault-corrupt"
    fault_dir.mkdir()
    fault_file = fault_dir / "overrides.json"
    fault_file.write_text("{truncated")
    for arguments in (("list",), ("get", "appearance.theme"), ("set", "appearance.theme", alt_theme), ("reset", "--all"),
                      ("export", root / "settings-fault-export.json"), ("import", with_unknown)):
        problem = cli.call("settings", *arguments, expected=("E_IO", 1), without_workspace=True,
                           env_overrides={"LUTTY_SETTINGS_DIR": str(fault_dir)})
        assert "damaged" in problem and "Trash" in problem and str(fault_file) in problem, problem
    assert fault_file.read_text() == "{truncated"

    # End-to-end CLI render-parity check: import many settings in a single call and verify identical pixels
    parity_dir = root / "settings-render-parity"
    parity_dir.mkdir()
    sample_png = parity_dir / "synthetic.png"
    width, height = 64, 36
    write_png(
        sample_png, width, height,
        lambda x, y: ((x * 255) // (width - 1), (y * 255) // (height - 1), ((x + y) * 127) // (width + height - 2)),
        level=6,
    )
    cli.call("settings", "reset", "--all", without_workspace=True)
    cli.call("workspace", "init")
    cli.call("media", "open", parity_dir)
    cli.call("picture", "set", '{"exposure":0.35,"warmth":0.22,"saturation":0.18,"contrast":0.12}')
    before_render = root / "settings-parity-before.png"
    cli.call("view", "render", before_render, "--width", width, "--height", height)

    parity_overrides = {
        "general.recentFolders.limit": 25,
        "general.dontSave": "keepCopy",
        "general.scrollOverControls": "value",
        "appearance.viewer.openingZoom": "actualSize",
        "appearance.layout.expandPreviewHides": "inspector",
        "export.location": "include",
        "export.newProject.photoPreset": "print-4x6",
        "record.stopCue.onAir": "recordingAndBroadcast",
        "media.placeNames.enabled": True,
        "editing.enhance.stillSteps": ["tone", "level"],
        "editing.enhance.videoSteps": ["tone", "whiteBalance", "vibrance", "level", "audio"],
        "editing.stylePreviewDelay": 1.4,
        "editing.styleAuto.method": "levels",
        "editing.crop.guide": "golden",
        "editing.timeline.rippleDelete": False,
        "timeline.freezeFrame.defaultSeconds": 4.5,
        "text.title.defaultDurationSeconds": 5.0,
        "editing.history.maxEntries": 250,
        "editing.history.coalesceMs": 1200,
        "cache.analysis.maxMB": 2048,
        "ai.openRouter.credentialSource": "keychain",
        "ai.generation.defaultMode": "video",
        "cache.preview.maxMB": 1024,
        "cache.mkv.maxMB": 4096,
        "tools.developerMode": True,
        "appearance.theme": alt_theme,
        "appearance.showArt": False,
        "appearance.tooltips.visibility": "off",
        "appearance.tooltips.delay": 1.1,
        "appearance.tooltips.duration": 3.5,
        "appearance.layout.selector": "grid",
        "appearance.layout.gridFraction": 0.6,
        "appearance.layout.showLanes": False,
        "appearance.layout.showInspector": False,
        "appearance.layout.side": "right",
        "appearance.layout.previewArrangement": "multi",
        "appearance.layout.multiPerPage": 9,
        "appearance.layout.infoOverlayAnchor": "topTrailing",
        "appearance.layout.infoOverlayHidden": False,
        "appearance.viewer.sdrViewingTransform": "bt1886",
        "appearance.notifications.longJobs": False,
        "appearance.viewer.surface": "8bit",
    }
    parity_file = root / "settings-parity-all.json"
    parity_file.write_text(json.dumps({"version": 2, "overrides": parity_overrides}))
    cli.call("settings", "import", parity_file, without_workspace=True)

    side_layout = cli.call("view", "layout", "--width", 800, "--height", 600)
    assert side_layout["side"] == "right" and side_layout["statusTrays"] == "split", side_layout
    after_render = root / "settings-parity-after.png"
    cli.call("view", "render", after_render, "--width", width, "--height", height)
    assert digest(before_render) == digest(after_render), "Settings mutations altered saved grade render output!"


@scenario(name="updates_cli", tier="smoke", needs_samples=False, needs_ffmpeg=False, tags=("contract", "updates"), legacy_suite="prototype")
def updates_cli(cli, root):
    cli.call("workspace", "init")
    assert cli.call("view", "page", "updates")["page"] == "updates"
    assert cli.call("view", "page", "changelog")["page"] == "updates"

    palette = cli.call("palette", "search", "changelog", without_workspace=True)
    assert any(entry["id"] == "tab:updates" and entry["kind"] == "tab" for entry in palette), palette

    listing = cli.call("updates", "list", without_workspace=True)
    releases = listing["releases"]
    published = [r for r in releases if not r["isUnreleased"]]
    assert releases and published, releases

    latest = cli.call("updates", "show", "latest", without_workspace=True)
    assert re.match(r"^v?\d+\.\d+\.\d+", latest["version"]), latest
    assert not latest["isUnreleased"], latest
    assert published[0]["version"] == latest["version"], (published[0], latest)
    if not releases[0]["isUnreleased"]:
        assert releases[0]["version"] == latest["version"], (releases[0], latest)
    assert len(latest["changes"]) == published[0]["changeCount"] > 0, latest
    assert all(isinstance(c.get("summary"), str) and c["summary"].strip() for c in latest["changes"]), latest

    explicit = cli.call("updates", "show", latest["version"].lstrip("v"), without_workspace=True)
    assert explicit == latest

    cli.call("updates", "show", "v99.0.0", without_workspace=True, expected=("E_USAGE", 2))


@scenario(name="models_store", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("models",), legacy_suite="prototype")
def models_store(cli, root):
    models_dir = root / "models"
    env = {"LUTTY_MODELS_DIR": str(models_dir), "LUTTY_BUNDLED_MODELS_DIR": "none"}

    inventory = cli.call("capabilities", without_workspace=True, env_overrides=env)
    commands = {entry["command"]: entry for entry in inventory["commands"]}
    assert {"models list", "models fetch", "models remove", "models verify"} <= commands.keys()

    listed = cli.call("models", "list", without_workspace=True, env_overrides=env)
    assert listed["modelsDirectory"] == str(models_dir), listed
    assert listed["totalInstalledBytes"] == 0, listed
    assert listed["totalPartialBytes"] == 0, listed
    assert listed["totalStagingBytes"] == 0, listed
    by_id = {entry["id"]: entry for entry in listed["models"]}
    assert {"rnnoise", "apple-vision", "apple-sound", "sam2.1-small", "depth-anything-v2-small"} <= by_id.keys()

    installed_only = cli.call("models", "list", "--status", "installed", without_workspace=True, env_overrides=env)
    assert installed_only["models"] == [], installed_only

    depth_only = cli.call("models", "list", "--feature", "depth-effects", without_workspace=True, env_overrides=env)
    assert [entry["id"] for entry in depth_only["models"]] == ["depth-anything-v2-small"], depth_only

    sam = by_id["sam2.1-small"]
    assert sam["delivery"] == "download" and sam["status"] == "notInstalled" and sam["available"] is False, sam
    assert sam["downloadBytes"] == 93_893_011 and sam["installedBytes"] == 0, sam
    assert sam["features"] == ["smart-masks"] and sam["license"]["spdx"] == "Apache-2.0", sam

    depth = by_id["depth-anything-v2-small"]
    assert depth["delivery"] == "download" and depth["status"] == "notInstalled" and depth["available"] is False, depth
    assert depth["downloadBytes"] == 49_819_122 and depth["installedBytes"] == 0, depth
    assert depth["features"] == ["depth-effects"] and depth["license"]["spdx"] == "Apache-2.0", depth

    removed_missing = cli.call("models", "remove", "depth-anything-v2-small", without_workspace=True, env_overrides=env)
    assert removed_missing["removed"] == [], removed_missing
    assert removed_missing["skipped"] == [{"id": "depth-anything-v2-small", "reason": "notInstalled"}], removed_missing
    assert removed_missing["freedBytes"] == 0, removed_missing

    offline_env = {**env, "LUTTY_OFFLINE": "1"}
    cli.call("models", "fetch", "sam2.1-small", without_workspace=True, env_overrides=offline_env,
             expected=("E_MODEL_OFFLINE", 1))
    cli.call("models", "fetch", "--all", without_workspace=True, env_overrides=offline_env,
             expected=("E_MODEL_OFFLINE", 1))
    fetch_all_proc = subprocess.run(
        [cli.binary, "--json", "models", "fetch", "--all"],
        capture_output=True, text=True, timeout=30,
        env=cli.env(offline_env),
    )
    assert fetch_all_proc.returncode == 1, fetch_all_proc.stdout
    fetch_all_env = json.loads(fetch_all_proc.stdout)
    assert fetch_all_env["ok"] is False and fetch_all_env["error"]["code"] == "E_MODEL_OFFLINE", fetch_all_env
    assert {f["id"] for f in fetch_all_env["result"]["failures"]} >= {"sam2.1-small", "depth-anything-v2-small"}, fetch_all_env

    cli.call("models", "fetch", "nonexistent", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_FOUND", 1))
    cli.call("models", "fetch", without_workspace=True, env_overrides=env, expected=("E_USAGE", 2))
    cli.call("models", "remove", "nonexistent", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_FOUND", 1))
    cli.call("models", "remove", without_workspace=True, env_overrides=env, expected=("E_USAGE", 2))

    cli.call("models", "remove", "rnnoise", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_REMOVABLE", 1))
    cli.call("models", "remove", "apple-vision", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_REMOVABLE", 1))

    verified = cli.call("models", "verify", without_workspace=True, env_overrides=env)
    assert verified["valid"] is True and any(item["id"] == "rnnoise" for item in verified["checked"]), verified
    cli.call("models", "verify", "sam2.1-small", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_MISSING", 1))
    mixed_verify_proc = subprocess.run(
        [cli.binary, "--json", "models", "verify", "rnnoise", "sam2.1-small"],
        capture_output=True, text=True, timeout=30,
        env=cli.env(env),
    )
    assert mixed_verify_proc.returncode == 1, mixed_verify_proc.stdout
    mixed_verify_env = json.loads(mixed_verify_proc.stdout)
    assert mixed_verify_env["ok"] is False and mixed_verify_env["error"]["code"] == "E_MODEL_MISSING", mixed_verify_env
    assert mixed_verify_env["result"]["valid"] is False, mixed_verify_env
    checked_by_id = {c["id"]: c for c in mixed_verify_env["result"]["checked"]}
    assert checked_by_id["rnnoise"]["valid"] is True, checked_by_id
    assert checked_by_id["sam2.1-small"]["valid"] is False, checked_by_id
    cli.call("models", "verify", "nonexistent", without_workspace=True, env_overrides=env,
             expected=("E_MODEL_NOT_FOUND", 1))

    bundled_dir = root / "bundled-models"
    depth_version = "2.0-apple-cfef6f6"
    depth_install = bundled_dir / "depth-anything-v2-small" / depth_version
    depth_compiled = depth_install / "compiled" / "DepthAnythingV2SmallF16.mlmodelc"
    depth_compiled.mkdir(parents=True)
    payload_file = depth_compiled / "coremldata.bin"
    payload_bytes = b"synthetic-compiled-depth-model"
    payload_file.write_bytes(payload_bytes)
    notice_file = depth_install / "NOTICE.txt"
    notice_file.write_text("Depth (Depth Anything V2 Small)\nLicense: Apache-2.0\n", encoding="utf-8")

    rel_path = "DepthAnythingV2SmallF16.mlmodelc/coremldata.bin"
    file_sha = hashlib.sha256(payload_bytes).hexdigest()
    tree_hasher = hashlib.sha256()
    tree_hasher.update(rel_path.encode("utf-8"))
    tree_hasher.update(b"\x00")
    tree_hasher.update(file_sha.encode("utf-8"))
    tree_hasher.update(b"\n")
    tree_digest = tree_hasher.hexdigest()

    receipt = {
        "schemaVersion": 1,
        "modelID": "depth-anything-v2-small",
        "version": depth_version,
        "fileDigests": {
            "DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/model.mlmodel":
                "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042",
            "DepthAnythingV2SmallF16.mlpackage/Data/com.apple.CoreML/weights/weight.bin":
                "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed",
            "DepthAnythingV2SmallF16.mlpackage/Manifest.json":
                "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7",
        },
        "treeDigest": tree_digest,
        "macOSVersion": "15.0.0",
        "architecture": "arm64",
        "installedAt": "2026-12-05T00:00:00.000Z",
        "installedBytes": len(payload_bytes) + notice_file.stat().st_size,
        "licenseSPDX": "Apache-2.0",
    }
    (depth_install / "receipt.json").write_text(json.dumps(receipt, indent=2, sort_keys=True), encoding="utf-8")
    (bundled_dir / "depth-anything-v2-small" / "active.json").write_text(
        json.dumps({"version": depth_version, "directory": depth_version}), encoding="utf-8"
    )

    bundled_env = {
        "LUTTY_MODELS_DIR": str(models_dir),
        "LUTTY_BUNDLED_MODELS_DIR": str(bundled_dir),
        "LUTTY_OFFLINE": "1",
    }

    bundled_listed = cli.call("models", "list", without_workspace=True, env_overrides=bundled_env)
    assert bundled_listed["totalInstalledBytes"] == 0, bundled_listed
    assert bundled_listed["totalBundledBytes"] > 0, bundled_listed
    bundled_by_id = {entry["id"]: entry for entry in bundled_listed["models"]}
    b_depth = bundled_by_id["depth-anything-v2-small"]
    assert b_depth["delivery"] == "bundled" and b_depth["status"] == "bundled" and b_depth["available"] is True, b_depth
    assert b_depth["installedVersion"] == depth_version and b_depth["bundledBytes"] > 0, b_depth
    assert b_depth["installedBytes"] == 0, b_depth

    only_bundled = cli.call("models", "list", "--status", "bundled", without_workspace=True, env_overrides=bundled_env)
    assert {e["id"] for e in only_bundled["models"]} == {"rnnoise", "depth-anything-v2-small"}, only_bundled
    only_installed = cli.call("models", "list", "--status", "installed", without_workspace=True, env_overrides=bundled_env)
    assert only_installed["models"] == [], only_installed
    only_available = cli.call("models", "list", "--status", "available", without_workspace=True, env_overrides=bundled_env)
    assert "depth-anything-v2-small" in {e["id"] for e in only_available["models"]}, only_available

    fetched_bundled = cli.call("models", "fetch", "depth-anything-v2-small",
                               without_workspace=True, env_overrides=bundled_env)
    assert fetched_bundled["fetched"] == [], fetched_bundled
    assert fetched_bundled["skipped"] == [{"id": "depth-anything-v2-small", "reason": "bundled"}], fetched_bundled
    assert fetched_bundled["failures"] == [], fetched_bundled

    cli.call("models", "remove", "depth-anything-v2-small", without_workspace=True, env_overrides=bundled_env,
             expected=("E_MODEL_NOT_REMOVABLE", 1))

    verified_all = cli.call("models", "verify", without_workspace=True, env_overrides=bundled_env)
    assert verified_all["valid"] is True, verified_all
    assert {"rnnoise", "depth-anything-v2-small"} <= {item["id"] for item in verified_all["checked"]}, verified_all

    verified_depth = cli.call("models", "verify", "depth-anything-v2-small",
                              without_workspace=True, env_overrides=bundled_env)
    assert verified_depth["valid"] is True, verified_depth

    payload_file.write_bytes(b"tampered-compiled-depth-model!")
    tampered_proc = subprocess.run(
        [cli.binary, "--json", "models", "verify", "depth-anything-v2-small"],
        capture_output=True, text=True, timeout=30,
        env=cli.env(bundled_env),
    )
    assert tampered_proc.returncode == 1, tampered_proc.stdout
    tampered_env = json.loads(tampered_proc.stdout)
    assert tampered_env["ok"] is False and tampered_env["error"]["code"] == "E_MODEL_CHECKSUM", tampered_env
    assert tampered_env["result"]["valid"] is False, tampered_env
    assert tampered_env["result"]["checked"][0]["valid"] is False, tampered_env


@scenario(name="command_palette", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffmpeg=False, tags=("palette",), legacy_suite="prototype")
def command_palette(cli, root):
    actions = cli.call("palette", "search", "Go to Picture", "--limit", "1", without_workspace=True)
    assert actions == [{"id": "action:pictureTab", "kind": "action", "title": "Go to Frame",
                        "action": "Run", "enabled": True}]
    assert cli.call("palette", "search", "", "--limit", "0", without_workspace=True) == []
    controls = cli.call("palette", "search", "warmth", "--limit", "1", without_workspace=True)
    assert controls[0]["id"] == "control:warmth" and not controls[0]["enabled"]
    for query, expected_id in (
        ("ai generation jobs", "control:generationJobs"),
        ("workflow steps", "control:workflowSteps"),
        ("workflow graph", "control:workflowGraph"),
        ("workflow last run", "control:workflowLastRun"),
    ):
        found = cli.call("palette", "search", query, "--limit", "1", without_workspace=True)
        assert found and found[0]["id"] == expected_id and found[0]["enabled"], (query, found)
    settings_state = cli.call("ui", "action", "palette", "--value", '{"query":"keyboard shortcuts","run":0}',
                              without_workspace=True)["state"]
    assert settings_state["page"] == "settings" and settings_state["paletteDestination"] == "setting:keyboardSettings"
    assert settings_state["inspector"]
    disabled = cli.call("palette", "search", "Split at Playhead", "--limit", "1", without_workspace=True)[0]
    assert disabled["id"] == "action:split" and not disabled["enabled"] and disabled["disabledReason"]
    cli.call("ui", "action", "palette", "--value", '{"query":"Split at Playhead","run":0}',
             expected=("E_UI", 1), without_workspace=True)
    cli.call("ui", "action", "palette", "--value", '{"query":"","run":-1}',
             expected=("E_USAGE", 2), without_workspace=True)

    photo = root / "Palette Test Photo.jpg"
    shutil.copy2(SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg", photo)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", photo)
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    start = digest(cli.workspace)
    palette = cli.call("ui", "action", "palette", "--value", '{"query":"Go to Styles","run":0}')["state"]
    shortcut = cli.call("ui", "action", "key", "--value", '{"key":"2","command":true}')["state"]
    assert palette == shortcut and palette["page"] == "looks" and not palette["inspector"]
    control = cli.call("ui", "action", "palette", "--value", '{"query":"warmth","run":0}')["state"]
    assert control["page"] == "looks" and control["paletteDestination"] == "control:warmth"
    assert control["current"] == str(photo) and not control["history"] and control["inspector"]
    setting = cli.call("ui", "action", "palette", "--value", '{"query":"keyboard shortcuts","run":0}')["state"]
    assert setting["page"] == "settings" and setting["paletteDestination"] == "setting:keyboardSettings"
    assert setting["inspector"]
    for query, expected_page, expected_dest in (
        ("ai generation jobs", "generation", "control:generationJobs"),
        ("workflow steps", "automation", "control:workflowSteps"),
        ("workflow last run", "automation", "control:workflowLastRun"),
    ):
        jumped = cli.call("ui", "action", "palette", "--value", json.dumps({"query": query, "run": 0}))["state"]
        assert jumped["page"] == expected_page and jumped["paletteDestination"] == expected_dest, jumped
        assert jumped["inspector"], jumped
    steps = [{"action": "palette", "value": {"query": "Go to Media", "run": 0}},
             {"action": "fullscreen", "value": "on"},
             {"action": "palette", "value": {"query": "sort media", "run": 0}}]
    same_tab = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert same_tab["page"] == "media" and same_tab["paletteDestination"] == "control:mediaSort", same_tab
    assert same_tab["previewMode"] == "editor" and same_tab["inspector"], same_tab
    assert not cli.call("view", "layout")["showsInspector"]
    cli.call("ui", "action", "palette", "--value", '{"query":"normalize loudness","run":0}', expected=("E_UI", 1))
    style = cli.call("ui", "action", "palette", "--value", '{"query":"Warm","run":0}')["state"]
    assert style["lookCommitted"] and style["committedLook"] == "warm" and style["history"]
    results = cli.call("palette", "search", "Palette Test Photo", "--limit", "1")
    assert results[0]["kind"] == "media" and results[0]["enabled"], results
    for query, expected_id in (
        ("razor", "action:split"),
        ("blemish", "action:retouch"),
        ("culling", "action:toggleCullMode"),
        ("multicam", "action:recordCompositeTab"),
        ("rgb channels", "control:tonalRGB"),
        ("keystone", "control:perspective"),
        ("watch folder", "control:folderAnalyze"),
        ("multi preset", "control:exportSets"),
        ("carousel export", "control:batchExport"),
        ("dialogue", "control:voiceIsolation"),
    ):
        found = cli.call("palette", "search", query, "--limit", "5")
        assert any(item["id"] == expected_id for item in found), (query, expected_id, found)

    no_folder_analyze = cli.call("palette", "search", "Analyse on Open", "--limit", "1", without_workspace=True)[0]
    assert no_folder_analyze["id"] == "control:folderAnalyze" and not no_folder_analyze["enabled"], no_folder_analyze
    assert no_folder_analyze["disabledReason"] == "Open a folder first", no_folder_analyze
    for query, expected_page, expected_dest in (
        ("tonal rgb", "looks", "control:tonalRGB"),
        ("shot match", "looks", "control:shotMatch"),
        ("perspective", "picture", "control:perspective"),
        ("analyse on open", "media", "control:folderAnalyze"),
        ("export sets", "export", "control:exportSets"),
        ("batch export", "batch", "control:batchExport"),
    ):
        jumped = cli.call("ui", "action", "palette", "--value", json.dumps({"query": query, "run": 0}))["state"]
        assert jumped["page"] == expected_page and jumped["paletteDestination"] == expected_dest, (query, jumped)
        assert jumped["inspector"], jumped
    cli.call("ui", "action", "palette", "--value", '{"query":"voice isolation","run":0}', expected=("E_UI", 1))
    assert digest(cli.workspace) == start
