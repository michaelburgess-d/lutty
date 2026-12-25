"""Automation moments, enhance, workflow graph, generation contract, cleanup quotes, and preview/tutorial scenarios."""

from __future__ import annotations

import json
from pathlib import Path
import shlex
import shutil
import subprocess
from uuid import uuid4

from .fixtures import write_solid_png
from .harness import CHART, SAMPLES, cli_path, digest, scenario


@scenario(name="automation_moments", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("automation", "moments"))
def automation_moments(cli, root):
    clip = root / "workflow-moments.mp4"
    shutil.copy2(CHART, clip)
    cli.call("workspace", "init")
    cli.call("media", "open", root)
    cli.call("media", "select", clip)

    def step(title, **value):
        return {"id": str(uuid4()), "title": title, "dependencyNames": {}, **value}

    def write_workflow(name, steps, version=4):
        path = root / f"{name}.json"
        path.write_text(json.dumps({"id": str(uuid4()), "version": version, "name": name, "steps": steps}))
        return path

    moment_id = str(uuid4()).upper()
    moment = {"id": moment_id, "origin": "user", "state": "kept", "score": 1, "reasons": ["manual"], "label": "Opening",
              "sourceStart": {"value": 1, "timescale": 4}, "sourceTime": {"value": 3, "timescale": 4},
              "sourceEnd": {"value": 5, "timescale": 4}}
    add = step("Add Moment", moments={"operations": [{"kind": "add", "id": moment_id, "moment": moment}]})
    add_only = write_workflow("Only Moment", [add])
    layout_before = cli.call("view", "layout")
    reel_before = cli.call("unify", "plan", "--scope", "current")
    before_preview = digest(cli.workspace)
    preview = cli.call("automation", "preview", add_only)
    assert preview["items"][0]["compatible"] and preview["items"][0]["moments"][0]["id"] == moment_id
    assert digest(cli.workspace) == before_preview
    cli.call("automation", "apply", add_only)
    assert str(clip) not in cli.call("workspace", "status")["decisions"]
    layout_after = cli.call("view", "layout")
    assert layout_after["mediaSelectorTop"] == layout_before["mediaSelectorTop"]
    assert layout_after["momentsLaneHeight"] == 24
    assert layout_after["timelineTop"] == layout_after["momentsLaneTop"] + 24
    replayed_reel = cli.call("unify", "plan", "--scope", "current", "--workflow", add_only)
    assert replayed_reel["plan"] == reel_before["plan"]
    assert replayed_reel["unsavedMomentSteps"] == 1 and replayed_reel["skippedMomentOperations"] == 1
    recipe = root / "reel-recipe"
    recipe.mkdir()
    saved = cli.call("unify", "recipe", recipe, "--scope", "current", "--workflow", add_only)
    assert saved["unappliedGradeSteps"] == 0 and saved["unappliedMomentSteps"] == 1
    assert cli.call("automation", "apply", add_only)["items"][0]["skippedMomentOperations"] == 1
    before_export = digest(cli.workspace)
    export = cli.call("export", "batch", "--scope", "current", "--preset", "prototype",
                      "--workflow-file", add_only, "--dry-run")
    assert export["jobs"] and export["unsavedMomentSteps"] == 1 and export["skippedMomentOperations"] == 1
    assert digest(cli.workspace) == before_export

    split = step("Split", timeline={"reset": False, "addedBoundaries": [0.5], "removedBoundaries": [], "dispositions": []})
    dismiss = step("Dismiss", moments={"operations": [{"kind": "set", "id": moment_id, "fields": ["state"],
                                                      "moment": dict(moment, state="dismissed")}]})
    mixed = write_workflow("Split then Dismiss", [split, dismiss])
    cli.call("automation", "apply", mixed)
    sections = cli.call("timeline", "list")["segments"]
    assert len(sections) == 2 and sections[1]["sourceStart"] == 0.5
    stored = cli.call("media", "moments", "list")["moments"]
    assert len(stored) == 1 and stored[0]["id"] == moment_id and stored[0]["state"] == "dismissed"

    late_id = str(uuid4())
    late = dict(moment, id=late_id, sourceStart={"value": 900, "timescale": 1},
                sourceTime={"value": 901, "timescale": 1}, sourceEnd={"value": 902, "timescale": 1})
    failure = write_workflow("Late", [step("Lift", picture={"exposure": 1.0}),
                                     step("Late Moment", moments={"operations": [{"kind": "add", "id": late_id, "moment": late}]})])
    before_failure = digest(cli.workspace)
    message = cli.call("automation", "apply", failure, expected=("E_AUTOMATION", 1))
    assert "Step 2" in message and "Late Moment" in message
    assert digest(cli.workspace) == before_failure
    mislabelled = write_workflow("Mislabelled", [add], version=3)
    cli.call("automation", "validate", mislabelled, without_workspace=True, expected=("E_AUTOMATION", 1))

    shortened = root / "z-shortened.mp4"
    shutil.copy2(CHART, shortened)
    cli.call("media", "add", shortened)
    cli.call("media", "select", shortened)
    shortened_sections = cli.call("timeline", "split", "1.0")["segments"]
    cli.call("timeline", "delete", shortened_sections[0]["id"])
    fresh_id = str(uuid4())
    fresh = dict(moment, id=fresh_id)
    all_files = write_workflow("Whole batch", [step("Lift", picture={"exposure": 1.0}),
                                              step("New Moment", moments={"operations": [
                                                  {"kind": "add", "id": fresh_id, "moment": fresh}
                                              ]})])
    before_batch = digest(cli.workspace)
    candidates = cli.call("automation", "preview", all_files, "--scope", "all")["items"]
    assert {item["file"]: item["compatible"] for item in candidates} == {str(clip): True, str(shortened): False}
    cli.call("automation", "apply", all_files, "--scope", "all", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before_batch


@scenario(name="automation_enhance", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffmpeg=False, tags=("automation",))
def automation_enhance(cli, root):
    first = root / "auto.jpg"
    other = root / "off.jpg"
    shutil.copy2(SAMPLES / "Fixtures/Portrait-PD-Gardner-1863.jpg", first)
    shutil.copy2(first, other)
    cli.call("workspace", "init")
    cli.call("media", "add", first, other)
    cli.call("media", "select", other)
    cli.call("edit", "enhance", "--file", other, "--off", "clarity")
    cli.call("edit", "enhance", "--file", first, "--off", "level")
    payload = {
        "id": str(uuid4()), "version": 6, "name": "Enhance each item",
        "steps": [{"id": str(uuid4()), "title": "Enhance", "dependencyNames": {},
                   "enhance": {"steps": ["clarity", "level"], "automaticLoudnessTarget": "podcast"}}],
    }
    workflow = root / "enhance.json"
    workflow.write_text(json.dumps(payload))
    before = digest(cli.workspace)
    result = cli.call("automation", "preview", workflow, "--scope", "all")
    rows = {row["file"]: row for row in result["items"]}
    assert rows[str(first)]["compatible"] and rows[str(first)]["decision"]["picture"]["definition"] > 0
    assert "rectangle" not in rows[str(first)]["decision"]
    assert rows[str(other)]["compatible"] and "picture" not in rows[str(other)]["decision"]
    assert digest(cli.workspace) == before
    cli.call("automation", "apply", workflow, "--scope", "all")
    state = cli.call("workspace", "status")
    assert state["decisions"][str(first)]["picture"]["definition"] > 0
    assert state["enhanceByFile"][str(first)] == {"off": ["level"]}
    assert str(other) not in state["decisions"] or "picture" not in state["decisions"][str(other)]

    payload["version"] = 5
    workflow.write_text(json.dumps(payload))
    before = digest(cli.workspace)
    cli.call("automation", "apply", workflow, "--scope", "all", expected=("E_AUTOMATION", 1))
    assert digest(cli.workspace) == before


@scenario(name="automation_workflow_graph", tier="full", needs_samples=False, needs_ffmpeg=True, tags=("automation",))
def automation_workflow_graph(cli, root):
    import fcntl

    def uid():
        return str(uuid4()).upper()

    # 1. Starter templates command (workspace-independent) returns all 3 valid branching templates.
    templates_resp = cli.call("automation", "graph", "templates", without_workspace=True)
    templates = templates_resp["templates"]
    assert len(templates) == 3, templates_resp
    for index, entry in enumerate(templates):
        assert entry["name"] and entry["summary"]["hasGraph"] is True, entry
        assert entry["summary"]["branchNodeCount"] >= 1, entry
        template_file = root / f"template-{index}.json"
        template_file.write_text(json.dumps(entry["workflow"]))
        validated = cli.call("automation", "validate", template_file, without_workspace=True)
        assert validated["version"] == 18 and validated["hasGraph"] is True, validated

    # 2. Linear v1 workflow graph inspection (materialized without explicit graph).
    linear_step_id = uid()
    linear_file = root / "linear-v1.json"
    linear_file.write_text(json.dumps({
        "id": uid(),
        "version": 1,
        "name": "Linear Exposure",
        "steps": [{
            "id": linear_step_id,
            "title": "Lift Exposure",
            "dependencyNames": {},
            "picture": {"exposure": 0.4},
        }],
    }))
    linear_inspected = cli.call("automation", "graph", "inspect", linear_file, without_workspace=True)
    assert linear_inspected["hasExplicitGraph"] is False, linear_inspected
    assert linear_inspected["hasBranchingGraph"] is False, linear_inspected
    assert linear_inspected["linearEquivalentStepCount"] == 1, linear_inspected
    assert "hasGraph" not in linear_inspected["workflow"], linear_inspected["workflow"]
    assert len(linear_inspected["topologicalOrder"]) == 2, linear_inspected

    # 2b. Deterministic UUIDs across repeated linear graph inspect calls + graph set round-trip using inspected node ID.
    linear_inspected_2 = cli.call("automation", "graph", "inspect", linear_file, without_workspace=True)
    assert linear_inspected["topologicalOrder"] == linear_inspected_2["topologicalOrder"], (linear_inspected, linear_inspected_2)
    assert linear_inspected["graph"] == linear_inspected_2["graph"]
    linear_step_node_id = next(n["id"] for n in linear_inspected["graph"]["nodes"] if n["kind"]["kind"] == "step")
    linear_disabled_out = root / "linear-disabled.json"
    cli.call("automation", "graph", "set", linear_file, linear_disabled_out,
             "--node-id", linear_step_node_id, "--enabled", "false",
             without_workspace=True)
    linear_disabled_inspected = cli.call("automation", "graph", "inspect", linear_disabled_out, without_workspace=True)
    assert linear_disabled_inspected["hasExplicitGraph"] is True and linear_disabled_inspected["hasBranchingGraph"] is True, linear_disabled_inspected
    disabled_node = next(n for n in linear_disabled_inspected["graph"]["nodes"] if n["id"] == linear_step_node_id)
    assert disabled_node["enabled"] is False, disabled_node

    # 3. Branched v18 workflow (Filter: reject cullMark == reject; If/Else: orientation == portrait).
    input_id = uid()
    filter_id = uid()
    branch_id = uid()
    true_step_node_id = uid()
    false_step_node_id = uid()
    true_export_id = uid()
    false_export_id = uid()

    branched_graph = {
        "nodes": [
            {"id": input_id, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
            {
                "id": filter_id,
                "kind": {
                    "kind": "filter",
                    "condition": {
                        "kind": "not",
                        "condition": {
                            "kind": "predicate",
                            "predicate": {"kind": "cullMark", "op": "equals", "values": ["reject"]},
                        },
                    },
                },
                "title": "Skip Rejects",
                "enabled": True,
                "position": {"x": 200, "y": 0},
            },
            {
                "id": branch_id,
                "kind": {
                    "kind": "ifElse",
                    "condition": {
                        "kind": "predicate",
                        "predicate": {"kind": "orientation", "op": "equals", "value": "portrait"},
                    },
                },
                "title": "Is Portrait?",
                "enabled": True,
                "position": {"x": 400, "y": 0},
            },
            {
                "id": true_step_node_id,
                "kind": {
                    "kind": "step",
                    "step": {
                        "id": uid(),
                        "title": "Warm Exposure",
                        "dependencyNames": {},
                        "picture": {"exposure": 0.6},
                    },
                },
                "title": "Warm Exposure",
                "enabled": True,
                "position": {"x": 650, "y": -100},
            },
            {
                "id": true_export_id,
                "kind": {
                    "kind": "exportPreset",
                    "target": {"presetID": "instagram-feed", "kind": "photo"},
                },
                "title": "Export Feed",
                "enabled": True,
                "position": {"x": 900, "y": -100},
            },
            {
                "id": false_step_node_id,
                "kind": {
                    "kind": "step",
                    "step": {
                        "id": uid(),
                        "title": "Cool Contrast",
                        "dependencyNames": {},
                        "picture": {"contrast": 0.35},
                    },
                },
                "title": "Cool Contrast",
                "enabled": True,
                "position": {"x": 650, "y": 100},
            },
            {
                "id": false_export_id,
                "kind": {
                    "kind": "exportPreset",
                    "target": {"presetID": "instagram-story", "kind": "photo"},
                },
                "title": "Export Story",
                "enabled": True,
                "position": {"x": 900, "y": 100},
            },
        ],
        "edges": [
            {"id": uid(), "fromNode": input_id, "fromPort": "out", "toNode": filter_id, "toPort": "in"},
            {"id": uid(), "fromNode": filter_id, "fromPort": "out", "toNode": branch_id, "toPort": "in"},
            {"id": uid(), "fromNode": branch_id, "fromPort": "true", "toNode": true_step_node_id, "toPort": "in"},
            {"id": uid(), "fromNode": true_step_node_id, "fromPort": "out", "toNode": true_export_id, "toPort": "in"},
            {"id": uid(), "fromNode": branch_id, "fromPort": "false", "toNode": false_step_node_id, "toPort": "in"},
            {"id": uid(), "fromNode": false_step_node_id, "fromPort": "out", "toNode": false_export_id, "toPort": "in"},
        ],
    }

    branched_file = root / "branched-v18.json"
    branched_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Orientation Branch",
        "steps": [],
        "graph": branched_graph,
    }))

    branched_inspected = cli.call("automation", "graph", "inspect", branched_file, without_workspace=True)
    assert branched_inspected["hasExplicitGraph"] is True, branched_inspected
    assert branched_inspected["hasBranchingGraph"] is True, branched_inspected
    assert branched_inspected["linearEquivalentStepCount"] is None, branched_inspected
    assert branched_inspected["workflow"]["hasGraph"] is True, branched_inspected["workflow"]
    assert branched_inspected["workflow"]["graphNodeCount"] == 7, branched_inspected["workflow"]
    assert branched_inspected["workflow"]["graphEdgeCount"] == 6, branched_inspected["workflow"]
    assert branched_inspected["workflow"]["branchNodeCount"] == 2, branched_inspected["workflow"]
    assert branched_inspected["topologicalOrder"][0] == input_id, branched_inspected
    # Plan 63 (UX-241): additive nodeSentences and per-port display labels
    assert isinstance(branched_inspected.get("nodeSentences"), dict), branched_inspected
    assert branch_id in branched_inspected["nodeSentences"] and branched_inspected["nodeSentences"][branch_id], branched_inspected["nodeSentences"]
    assert filter_id in branched_inspected["nodeSentences"] and branched_inspected["nodeSentences"][filter_id].startswith("Keep if "), branched_inspected["nodeSentences"]
    assert isinstance(branched_inspected.get("portLabels"), dict), branched_inspected
    assert branched_inspected["portLabels"][branch_id].get("true") == "True", branched_inspected["portLabels"]
    assert branched_inspected["portLabels"][branch_id].get("false") == "False", branched_inspected["portLabels"]

    # 4. Reject cyclic graph and mislabelled v17 workflow with graph present.
    cyc_in, cyc_a, cyc_b = uid(), uid(), uid()
    cyclic_file = root / "cyclic.json"
    cyclic_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Cyclic Graph",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": cyc_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": cyc_a, "kind": {"kind": "merge"}, "enabled": True, "position": {"x": 100, "y": 0}},
                {"id": cyc_b, "kind": {"kind": "merge"}, "enabled": True, "position": {"x": 200, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": cyc_in, "fromPort": "out", "toNode": cyc_a, "toPort": "in"},
                {"id": uid(), "fromNode": cyc_a, "fromPort": "out", "toNode": cyc_b, "toPort": "in"},
                {"id": uid(), "fromNode": cyc_b, "fromPort": "out", "toNode": cyc_a, "toPort": "in"},
            ],
        },
    }))
    cli.call("automation", "validate", cyclic_file, without_workspace=True, expected=("E_AUTOMATION", 1))

    mislabelled_file = root / "mislabelled-v17.json"
    mislabelled_file.write_text(json.dumps({
        "id": uid(),
        "version": 17,
        "name": "Mislabelled Graph",
        "steps": [],
        "graph": branched_graph,
    }))
    cli.call("automation", "validate", mislabelled_file, without_workspace=True, expected=("E_AUTOMATION", 1))

    # 5. automation graph set: update condition, bypass node, tidy layout, and reject invalid arguments.
    cli.call("automation", "graph", "set", branched_file, root / "noop.json",
             without_workspace=True, expected=("E_USAGE", 2))
    cli.call("automation", "graph", "set", branched_file, root / "bad-enabled.json",
             "--node-id", true_step_node_id, "--enabled", "maybe",
             without_workspace=True, expected=("E_USAGE", 2))
    cli.call("automation", "graph", "set", branched_file, root / "bad-cond-node.json",
             "--node-id", true_step_node_id,
             "--condition", json.dumps({"kind": "predicate", "predicate": {"kind": "orientation", "op": "equals", "value": "landscape"}}),
             without_workspace=True, expected=("E_AUTOMATION", 1))

    updated_cond_file = root / "updated-cond.json"
    landscape_cond = {"kind": "predicate", "predicate": {"kind": "orientation", "op": "equals", "value": "landscape"}}
    set_cond = cli.call("automation", "graph", "set", branched_file, updated_cond_file,
                        "--node-id", branch_id, "--condition", json.dumps(landscape_cond), "--tidy",
                        without_workspace=True)
    assert set_cond["output"] == cli_path(updated_cond_file) and updated_cond_file.is_file(), set_cond
    cli.call("automation", "validate", updated_cond_file, without_workspace=True)
    updated_inspected = cli.call("automation", "graph", "inspect", updated_cond_file, without_workspace=True)
    branch_after = next(n for n in updated_inspected["graph"]["nodes"] if n["id"] == branch_id)
    assert branch_after["kind"]["condition"]["predicate"]["value"] == "landscape", branch_after

    bypassed_file = root / "bypassed-step.json"
    cli.call("automation", "graph", "set", branched_file, bypassed_file,
             "--node-id", true_step_node_id, "--enabled", "false",
             without_workspace=True)
    cli.call("automation", "validate", bypassed_file, without_workspace=True)
    bypassed_inspected = cli.call("automation", "graph", "inspect", bypassed_file, without_workspace=True)
    step_after = next(n for n in bypassed_inspected["graph"]["nodes"] if n["id"] == true_step_node_id)
    assert step_after["enabled"] is False, step_after

    graph_json_file = root / "replacement-graph.json"
    graph_json_file.write_text(json.dumps(branched_graph))
    replaced_file = root / "replaced-graph.json"
    cli.call("automation", "graph", "set", linear_file, replaced_file,
             "--graph-file", graph_json_file, "--tidy",
             without_workspace=True)
    replaced_valid = cli.call("automation", "validate", replaced_file, without_workspace=True)
    assert replaced_valid["version"] == 18 and replaced_valid["hasGraph"] is True and replaced_valid["branchNodeCount"] == 2, replaced_valid

    # 6. Build tiny synthetic media workspace: portrait, landscape, and rejected portrait stills.
    media_dir = root / "media"
    media_dir.mkdir()
    portrait = media_dir / "a-portrait.png"
    landscape = media_dir / "b-landscape.png"
    rejected = media_dir / "c-reject-portrait.png"
    write_solid_png(portrait, 36, 64, (180, 120, 90))
    write_solid_png(landscape, 64, 36, (90, 140, 200))
    write_solid_png(rejected, 36, 64, (120, 120, 120))

    cli.call("workspace", "init")
    cli.call("media", "open", media_dir)
    cli.call("media", "select", rejected)
    cli.call("media", "mark", "reject")
    cli.call("media", "select", portrait, rejected)

    # 7. automation dry-run is lock-free (succeeds even while workspace lock is held exclusively).
    before_dry_run = digest(cli.workspace)
    lock_path = Path(str(cli.workspace) + ".lock")
    with open(lock_path, "a+b") as lock_fh:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
        try:
            dry_selected = cli.call("automation", "dry-run", branched_file, "--scope", "selected")
            dry_all = cli.call("automation", "dry-run", branched_file, "--scope", "all")
            dry_single = cli.call("automation", "dry-run", branched_file, "--file", landscape)
            manifest_path = root / "dry-run-manifest.txt"
            manifest_path.write_text(f"{portrait}\n{landscape}\n")
            dry_manifest = cli.call("automation", "dry-run", branched_file, "--files-from", manifest_path)
        finally:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)

    assert digest(cli.workspace) == before_dry_run
    assert dry_single["totalItems"] == 1 and dry_single["portCounts"][branch_id] == {"false": 1}, dry_single
    assert dry_manifest["totalItems"] == 2 and dry_manifest["portCounts"][branch_id] == {"true": 1, "false": 1}, dry_manifest
    assert dry_selected["totalItems"] == 2 and dry_selected["completedItems"] == 1 and dry_selected["filteredOutItems"] == 1, dry_selected
    assert dry_selected["portCounts"][branch_id] == {"true": 1}, dry_selected["portCounts"]
    assert dry_selected["portItems"][branch_id]["true"] == [cli_path(portrait)], dry_selected["portItems"]

    assert dry_all["totalItems"] == 3 and dry_all["completedItems"] == 2 and dry_all["filteredOutItems"] == 1 and dry_all["failedItems"] == 0, dry_all
    assert dry_all["portCounts"][branch_id] == {"true": 1, "false": 1}, dry_all["portCounts"]
    assert dry_all["portItems"][branch_id]["true"] == [cli_path(portrait)], dry_all["portItems"]
    assert dry_all["portItems"][branch_id]["false"] == [cli_path(landscape)], dry_all["portItems"]
    assert len(dry_all["itemTraces"]) == 3, dry_all["itemTraces"]

    # 8. automation preview & automation apply + history undo.
    before_preview = digest(cli.workspace)
    preview = cli.call("automation", "preview", branched_file, "--scope", "all")
    assert digest(cli.workspace) == before_preview
    preview_by_file = {item["file"]: item for item in preview["items"]}
    assert preview_by_file[cli_path(portrait)]["decision"]["picture"]["exposure"] == 0.6, preview_by_file
    assert preview_by_file[cli_path(landscape)]["decision"]["picture"]["contrast"] == 0.35, preview_by_file
    assert preview_by_file[cli_path(rejected)].get("filteredOut") is True, preview_by_file
    assert "picture" not in preview_by_file[cli_path(rejected)]["decision"], preview_by_file
    assert all("trace" in item for item in preview["items"]), preview["items"]

    applied = cli.call("automation", "apply", branched_file, "--scope", "all")
    assert applied["skipped"] == 1, applied
    applied_by_file = {item["file"]: item for item in applied["items"]}
    assert applied_by_file[cli_path(rejected)].get("filteredOut") is True, applied_by_file
    status_after_apply = cli.call("workspace", "status")
    assert status_after_apply["decisions"][cli_path(portrait)]["picture"]["exposure"] == 0.6, status_after_apply["decisions"]
    assert status_after_apply["decisions"][cli_path(landscape)]["picture"]["contrast"] == 0.35, status_after_apply["decisions"]
    assert cli_path(rejected) not in status_after_apply["decisions"], status_after_apply["decisions"]

    history = cli.call("history", "list")
    assert any(entry["command"] == "automation apply" for entry in history["undo"]), history
    cli.call("history", "undo")
    status_after_undo = cli.call("workspace", "status")
    assert cli_path(portrait) not in status_after_undo["decisions"], status_after_undo["decisions"]
    assert cli_path(landscape) not in status_after_undo["decisions"], status_after_undo["decisions"]
    assert cli_path(rejected) not in status_after_undo["decisions"], status_after_undo["decisions"]

    # 9. automation run (--dry-run and real execution) routes per-branch .exportPreset targets & skips filtered reject.
    out_dir = root / "branch-exports"
    before_run_dry = digest(cli.workspace)
    run_dry = cli.call("automation", "run", branched_file, out_dir, "--scope", "all", "--dry-run")
    assert digest(cli.workspace) == before_run_dry
    assert not out_dir.exists()
    assert run_dry["graphSummary"]["visitedItems"] == 3, run_dry["graphSummary"]
    assert run_dry["graphSummary"]["routedItems"] == 2, run_dry["graphSummary"]
    assert run_dry["graphSummary"]["filteredOutItems"] == 1, run_dry["graphSummary"]
    assert run_dry["graphSummary"]["workflowFiltered"] == [cli_path(rejected)], run_dry["graphSummary"]
    assert cli_path(rejected) in run_dry["skipped"], run_dry["skipped"]
    dry_jobs_by_file = {job["file"]: job for job in run_dry["jobs"]}
    assert set(dry_jobs_by_file.keys()) == {cli_path(portrait), cli_path(landscape)}, dry_jobs_by_file
    assert dry_jobs_by_file[cli_path(portrait)]["recipe"]["preset"] == "instagram-feed", dry_jobs_by_file
    assert dry_jobs_by_file[cli_path(landscape)]["recipe"]["preset"] == "instagram-story", dry_jobs_by_file

    run_real = cli.call("automation", "run", branched_file, out_dir, "--scope", "all")
    assert run_real["failures"] == 0, run_real
    assert run_real["graphSummary"]["workflowFiltered"] == [cli_path(rejected)], run_real["graphSummary"]
    assert len(run_real["outputs"]) == 2, run_real
    exported_names = sorted(Path(p).name for p in run_real["outputs"])
    assert exported_names == ["a-portrait__instagram-feed.jpg", "b-landscape__instagram-story.jpg"], exported_names
    for output_path in run_real["outputs"]:
        assert Path(output_path).is_file() and Path(output_path).stat().st_size > 0, output_path
    assert not any("c-reject-portrait" in p.name for p in out_dir.iterdir()), list(out_dir.iterdir())

    # 10. export batch --workflow-file and export carousel --workflow-file on branched v18 graph; unify plan fails closed.
    batch_dir = root / "batch-branched"
    batch_dry = cli.call("export", "batch", batch_dir, "--scope", "all", "--workflow-file", branched_file, "--dry-run")
    assert batch_dry["graphSummary"]["visitedItems"] == 3, batch_dry["graphSummary"]
    assert batch_dry["graphSummary"]["filteredOutItems"] == 1, batch_dry["graphSummary"]
    assert batch_dry["graphSummary"]["workflowFiltered"] == [cli_path(rejected)], batch_dry["graphSummary"]
    batch_jobs = {job["file"]: job for job in batch_dry["jobs"]}
    assert set(batch_jobs.keys()) == {cli_path(portrait), cli_path(landscape)}, batch_jobs
    assert batch_jobs[cli_path(portrait)]["recipe"]["decision"]["picture"]["exposure"] == 0.6, batch_jobs
    assert batch_jobs[cli_path(landscape)]["recipe"]["decision"]["picture"]["contrast"] == 0.35, batch_jobs

    carousel_dir = root / "carousel-branched"
    carousel_dry = cli.call("export", "carousel", carousel_dir, "--scope", "all", "--workflow-file", branched_file, "--dry-run")
    assert carousel_dry["graphSummary"]["visitedItems"] == 3, carousel_dry["graphSummary"]
    assert carousel_dry["graphSummary"]["filteredOutItems"] == 1, carousel_dry["graphSummary"]
    assert carousel_dry["graphSummary"]["workflowFiltered"] == [cli_path(rejected)], carousel_dry["graphSummary"]
    carousel_jobs = {job["file"]: job for job in carousel_dry["jobs"]}
    assert set(carousel_jobs.keys()) == {cli_path(portrait), cli_path(landscape)}, carousel_jobs
    assert carousel_jobs[cli_path(portrait)]["recipe"]["decision"]["picture"]["exposure"] == 0.6, carousel_jobs
    assert carousel_jobs[cli_path(landscape)]["recipe"]["decision"]["picture"]["contrast"] == 0.35, carousel_jobs

    cli.call("unify", "plan", "--scope", "all", "--workflow", branched_file, expected=("E_AUTOMATION", 1))

    # 11. Mid-chain .exportPreset grade isolation on automation run --dry-run.
    mc_in, mc_s1, mc_e1, mc_s2, mc_e2 = uid(), uid(), uid(), uid(), uid()
    midchain_file = root / "midchain-exports.json"
    midchain_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Mid-Chain Exports",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": mc_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {
                    "id": mc_s1,
                    "kind": {
                        "kind": "step",
                        "step": {
                            "id": uid(),
                            "title": "Exposure Lift",
                            "dependencyNames": {},
                            "picture": {"exposure": 0.5},
                        },
                    },
                    "enabled": True,
                    "position": {"x": 200, "y": 0},
                },
                {
                    "id": mc_e1,
                    "kind": {"kind": "exportPreset", "target": {"presetID": "instagram-feed", "kind": "photo"}},
                    "enabled": True,
                    "position": {"x": 400, "y": 0},
                },
                {
                    "id": mc_s2,
                    "kind": {
                        "kind": "step",
                        "step": {
                            "id": uid(),
                            "title": "Contrast Boost",
                            "dependencyNames": {},
                            "picture": {"contrast": 0.4},
                        },
                    },
                    "enabled": True,
                    "position": {"x": 600, "y": 0},
                },
                {
                    "id": mc_e2,
                    "kind": {"kind": "exportPreset", "target": {"presetID": "instagram-story", "kind": "photo"}},
                    "enabled": True,
                    "position": {"x": 800, "y": 0},
                },
            ],
            "edges": [
                {"id": uid(), "fromNode": mc_in, "fromPort": "out", "toNode": mc_s1, "toPort": "in"},
                {"id": uid(), "fromNode": mc_s1, "fromPort": "out", "toNode": mc_e1, "toPort": "in"},
                {"id": uid(), "fromNode": mc_e1, "fromPort": "out", "toNode": mc_s2, "toPort": "in"},
                {"id": uid(), "fromNode": mc_s2, "fromPort": "out", "toNode": mc_e2, "toPort": "in"},
            ],
        },
    }))
    mc_dry = cli.call("automation", "run", midchain_file, root / "midchain-out", "--file", portrait, "--dry-run")
    assert len(mc_dry["jobs"]) == 2, mc_dry["jobs"]
    mc_by_preset = {job["recipe"]["preset"]: job["recipe"]["decision"]["picture"] for job in mc_dry["jobs"]}
    assert mc_by_preset["instagram-feed"].get("exposure") == 0.5, mc_by_preset
    assert mc_by_preset["instagram-feed"].get("contrast", 0) == 0, mc_by_preset
    assert mc_by_preset["instagram-story"].get("exposure") == 0.5, mc_by_preset
    assert mc_by_preset["instagram-story"].get("contrast") == 0.4, mc_by_preset

    # 12. automation dry-run with an unreadable/missing path in --files-from isolates error per item.
    missing_path = root / "does-not-exist.png"
    mixed_manifest = root / "mixed-manifest.txt"
    mixed_manifest.write_text(f"{portrait}\n{missing_path}\n{landscape}\n")
    dry_mixed = cli.call("automation", "dry-run", branched_file, "--files-from", mixed_manifest)
    assert dry_mixed["totalItems"] == 3 and dry_mixed["completedItems"] == 2 and dry_mixed["failedItems"] == 1, dry_mixed
    missing_trace = next(t for t in dry_mixed["itemTraces"] if t["file"] == cli_path(missing_path))
    assert missing_trace["error"] and missing_trace["visitedNodeIDs"] == [], missing_trace

    # 13. automation run: --preset prototype override, invalid presetID isolation, media-scope mismatch warning, --saved --library.
    proto_dry = cli.call("automation", "run", branched_file, root / "proto-out", "--scope", "all", "--preset", "prototype", "--dry-run")
    assert len(proto_dry["jobs"]) == 2, proto_dry["jobs"]
    assert all(job["recipe"]["preset"] == "prototype" for job in proto_dry["jobs"]), proto_dry["jobs"]

    bad_in, bad_br, bad_ok, bad_err = uid(), uid(), uid(), uid()
    bad_preset_file = root / "bad-preset.json"
    bad_preset_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Invalid Preset Branch",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": bad_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {
                    "id": bad_br,
                    "kind": {
                        "kind": "ifElse",
                        "condition": {"kind": "predicate", "predicate": {"kind": "orientation", "op": "equals", "value": "portrait"}},
                    },
                    "enabled": True,
                    "position": {"x": 200, "y": 0},
                },
                {"id": bad_ok, "kind": {"kind": "exportPreset", "target": {"presetID": "instagram-feed", "kind": "photo"}}, "enabled": True, "position": {"x": 400, "y": -80}},
                {"id": bad_err, "kind": {"kind": "exportPreset", "target": {"presetID": "nonexistent-preset-xyz", "kind": "photo"}}, "enabled": True, "position": {"x": 400, "y": 80}},
            ],
            "edges": [
                {"id": uid(), "fromNode": bad_in, "fromPort": "out", "toNode": bad_br, "toPort": "in"},
                {"id": uid(), "fromNode": bad_br, "fromPort": "true", "toNode": bad_ok, "toPort": "in"},
                {"id": uid(), "fromNode": bad_br, "fromPort": "false", "toNode": bad_err, "toPort": "in"},
            ],
        },
    }))
    bad_dry = cli.call("automation", "run", bad_preset_file, root / "bad-preset-out", "--files-from", manifest_path, "--dry-run")
    assert len(bad_dry["jobs"]) == 1 and bad_dry["jobs"][0]["file"] == cli_path(portrait), bad_dry
    assert any(entry["file"] == cli_path(landscape) for entry in bad_dry["workflowSkipped"]), bad_dry["workflowSkipped"]

    vid_in, vid_exp = uid(), uid()
    video_only_export_file = root / "video-only-export.json"
    video_only_export_file.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Video Only Export",
        "steps": [],
        "graph": {
            "nodes": [
                {"id": vid_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": vid_exp, "kind": {"kind": "exportPreset", "target": {"presetID": "youtube-4k", "kind": "video"}}, "enabled": True, "position": {"x": 200, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": vid_in, "fromPort": "out", "toNode": vid_exp, "toPort": "in"},
            ],
        },
    }))
    mismatch_dry = cli.call("automation", "run", video_only_export_file, root / "mismatch-out", "--file", portrait, "--dry-run")
    assert len(mismatch_dry["jobs"]) == 0, mismatch_dry
    assert len(mismatch_dry["workflowSkipped"]) == 1, mismatch_dry["workflowSkipped"]
    assert "Skipped video export preset 'youtube-4k' for photo." in mismatch_dry["workflowSkipped"][0]["error"], mismatch_dry["workflowSkipped"]

    saved_library = root / "saved-workflows.json"
    saved_library.write_text(json.dumps([json.loads(branched_file.read_text())]))
    saved_run_dry = cli.call("automation", "run", "Orientation Branch", root / "saved-run-out",
                             "--saved", "--library", saved_library, "--scope", "all", "--dry-run")
    assert saved_run_dry["graphSummary"]["visitedItems"] == 3 and len(saved_run_dry["jobs"]) == 2, saved_run_dry

    # 14. Linear v18 workflow (`hasGraph == true, hasBranchingGraph == false`) with `.audioMatch` node present vs removed.
    am_clip = media_dir / "d-audio-clip.mov"
    subprocess.run(
        [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=64x36:rate=30:duration=1.0",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.0",
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(am_clip),
        ],
        check=True,
    )
    cli.call("media", "add", str(am_clip))

    def make_audio_edits(gain_db):
        return {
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

    am_step_payload = [{
        "id": uid(),
        "title": "Match Audio",
        "mode": "levels",
        "missingTargetPolicy": "fail",
        "entries": [{
            "target": {
                "sourcePath": cli_path(am_clip),
                "relativePath": am_clip.name,
                "fileName": am_clip.name,
            },
            "clipClass": "ambience",
            "disposition": "matched",
            "isReference": False,
            "before": make_audio_edits(0.0),
            "after": make_audio_edits(3.5),
        }],
    }]

    lin_in, lin_step_node, lin_am_node = uid(), uid(), uid()
    lin_step_obj = {
        "id": uid(),
        "title": "Lift Exposure",
        "dependencyNames": {},
        "picture": {"exposure": 0.25},
    }

    # Case A: linear v18 WITH `.audioMatch` node present -> dry-run visits `.audioMatch` and apply runs audioMatch.
    lin_with_am = root / "linear-v18-with-am.json"
    lin_with_am.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Linear V18 With AudioMatch",
        "steps": [lin_step_obj],
        "audioMatch": am_step_payload,
        "graph": {
            "nodes": [
                {"id": lin_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": lin_step_node, "kind": {"kind": "step", "step": lin_step_obj}, "enabled": True, "position": {"x": 260, "y": 0}},
                {"id": lin_am_node, "kind": {"kind": "audioMatch"}, "enabled": True, "position": {"x": 520, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": lin_in, "fromPort": "out", "toNode": lin_step_node, "toPort": "in"},
                {"id": uid(), "fromNode": lin_step_node, "fromPort": "out", "toNode": lin_am_node, "toPort": "in"},
            ],
        },
    }))
    insp_with_am = cli.call("automation", "graph", "inspect", lin_with_am, without_workspace=True)
    assert insp_with_am["hasExplicitGraph"] is True and insp_with_am["hasBranchingGraph"] is False, insp_with_am
    dry_with_am = cli.call("automation", "dry-run", lin_with_am, "--file", am_clip)
    assert dry_with_am["nodeCounts"].get(lin_am_node) == 1, dry_with_am
    applied_with_am = cli.call("automation", "apply", lin_with_am, "--file", am_clip)
    assert applied_with_am.get("audioMatch") is not None, applied_with_am
    assert cli_path(am_clip) in applied_with_am["audioMatch"]["changedTargets"], applied_with_am
    assert cli.call("audio", "show", "--file", am_clip)["gainDB"] == 3.5
    cli.call("history", "undo")
    assert cli.call("audio", "show", "--file", am_clip).get("gainDB", 0.0) == 0.0

    # Case B: linear v18 WITH `.audioMatch` node REMOVED -> dry-run has no `.audioMatch` node and apply skips audioMatch.
    lin_no_am = root / "linear-v18-without-am.json"
    lin_no_am.write_text(json.dumps({
        "id": uid(),
        "version": 18,
        "name": "Linear V18 Without AudioMatch",
        "steps": [lin_step_obj],
        "audioMatch": am_step_payload,
        "graph": {
            "nodes": [
                {"id": lin_in, "kind": {"kind": "input"}, "enabled": True, "position": {"x": 0, "y": 0}},
                {"id": lin_step_node, "kind": {"kind": "step", "step": lin_step_obj}, "enabled": True, "position": {"x": 260, "y": 0}},
            ],
            "edges": [
                {"id": uid(), "fromNode": lin_in, "fromPort": "out", "toNode": lin_step_node, "toPort": "in"},
            ],
        },
    }))
    insp_no_am = cli.call("automation", "graph", "inspect", lin_no_am, without_workspace=True)
    assert insp_no_am["hasExplicitGraph"] is True and insp_no_am["hasBranchingGraph"] is False, insp_no_am
    assert insp_no_am["workflow"]["requiresVideo"] is False, insp_no_am
    dry_no_am = cli.call("automation", "dry-run", lin_no_am, "--file", am_clip)
    assert lin_am_node not in dry_no_am["nodeCounts"], dry_no_am
    applied_no_am = cli.call("automation", "apply", lin_no_am, "--file", am_clip)
    assert applied_no_am.get("audioMatch") is None, applied_no_am
    assert cli.call("audio", "show", "--file", am_clip).get("gainDB", 0.0) == 0.0
    cli.call("history", "undo")


@scenario(name="generation_contract", tier="full", needs_samples=False, needs_ffmpeg=False, tags=("generation",))
def generation_contract(cli, root):
    env = {"OPENROUTER_API_KEY": "", "LUTTY_GENERATION_DIR": str(root / "generation")}

    def generate(*args, **kwargs):
        return cli.call("generate", *args, without_workspace=True, env_overrides=env, **kwargs)

    cli.call("workspace", "init")
    assert cli.call("view", "page", "generation")["page"] == "generation"
    shortcuts_by_id = {
        action["id"]: action["bindings"]
        for action in cli.call("shortcuts", "list", without_workspace=True)["actions"]
    }
    # ⌘1 to ⌘9 follow the sidebar, and ⌃1 to ⌃3 the pages inside a tab.
    expected_tabs = {
        "mediaTab": ["⌘1"],
        "stylesTab": ["⌘2"],
        "videoTab": ["⌘3"],
        "textTab": ["⌘4"],
        "recordTab": ["⌘5"],
        "unifyTab": ["⌘6"],
        "batchTab": ["⌘7"],
        "generationTab": ["⌘8"],
        "exportTab": ["⌘9"],
        "firstPage": ["⌃1"],
        "secondPage": ["⌃2"],
        "thirdPage": ["⌃3"],
        "showShortcuts": ["?"],
        "settingsTab": ["⌘,"],
        "helpTab": ["⌘?"],
        "pictureTab": [],
        "audioTab": [],
        "automationTab": [],
        "updatesTab": [],
    }
    for action_id, expected_bindings in expected_tabs.items():
        assert shortcuts_by_id.get(action_id) == expected_bindings, (action_id, shortcuts_by_id.get(action_id))
    assert generate("jobs") == {"jobs": []}
    generate("submit", "missing.json", expected=("E_USAGE", 2))
    generate("submit", "missing.json", "--max-cost-usd", "0.2x", expected=("E_USAGE", 2))
    generate("models", "--kind", "invalid", expected=("E_USAGE", 2))
    generate("status", "bad-job-id", expected=("E_USAGE", 2))
    generate("status", "00000000-0000-0000-0000-000000000000", expected=("E_GENERATION", 1))
    generate("download", "00000000-0000-0000-0000-000000000000", "--import", expected=("E_USAGE", 2))
    malformed = root / "request.json"
    malformed.write_text(json.dumps({"modelID": "sample/model", "kind": "image", "prompt": "Headless fixture",
                                    "references": [{"file": "https://example.test/reference.png"}]}))
    generate("plan", malformed, expected=("E_USAGE", 2))
    updated = generate("budget", "--per-job-usd", "0.35", "--period-usd", "2.50", "--period-days", "7")
    assert updated == {"perJobUSD": 0.35, "periodUSD": 2.50, "periodDays": 7}
    assert generate("budget") == updated
    assert generate("budget", "--per-job-usd", "off") == {"periodUSD": 2.50, "periodDays": 7}


@scenario(name="cleanup_quotes", tier="full", needs_samples=True, needs_extra_samples=True, needs_ffmpeg=False, tags=("generation",))
def cleanup_quotes(cli, root):
    ledger = root / "generation"
    ledger.mkdir()
    (ledger / "images.json").write_text(json.dumps({"data": [{"id": "test/cleanup", "name": "Cleanup"}]}))
    (ledger / "image-test@cleanup.json").write_text(json.dumps({"id": "test/cleanup", "endpoints": [{
        "provider_tag": "test-provider", "supported_parameters": {"input_references": {"min": 1, "max": 1}},
        "pricing": [{"billable": "output_image", "unit": "image", "cost_usd": 0.04}],
    }]}))
    clip_model = "black-forest-labs/flux-video-edit"
    (ledger / "videos.json").write_text(json.dumps({"data": [{
        "id": clip_model, "name": "FLUX Video Edit", "provider_tag": "test-provider",
        "input_modalities": [{"type": "video"}], "pricing_skus": {"cents_per_second_output": "3"},
    }]}))
    env = {"OPENROUTER_API_KEY": "", "LUTTY_GENERATION_DIR": str(ledger)}

    def generate(*args, **kwargs):
        return cli.call("generate", *args, without_workspace=True, env_overrides=env, **kwargs)

    photo = SAMPLES / "Extra/Sony-RX100V-Flower.ARW"
    image_quote = generate("cleanup", photo, "--target", "photo", "--model", "test/cleanup")
    assert image_quote["target"] == "photo" and image_quote["upperBoundUSD"] == 0.04
    assert not any("metadata" in warning.lower() for warning in image_quote["warnings"]), image_quote
    frame_quote = generate("cleanup", CHART, "--target", "frame", "--model", "test/cleanup",
                           "--time", 0.75, "--input", "slog3-cine")
    assert frame_quote["frameSeconds"] == 0.75 and frame_quote["input"] == "slog3Cine"
    assert frame_quote["upperBoundUSD"] == 0.04
    assert not any("metadata" in warning.lower() for warning in frame_quote["warnings"]), frame_quote
    clip_quote = generate("cleanup", CHART, "--target", "clip", "--model", clip_model)
    assert clip_quote["target"] == "clip"
    assert abs(clip_quote["upperBoundUSD"] - clip_quote["duration"] * 0.03) < 1e-8
    assert any("metadata" in warning.lower() for warning in clip_quote["warnings"]), clip_quote
    plan_file = root / "plan-unstripped.json"
    plan_file.write_text(json.dumps({
        "modelID": "test/cleanup", "kind": "image", "prompt": "Keep metadata",
        "references": [{"file": str(photo)}], "stripReferenceMetadata": False,
    }))
    unstripped_quote = generate("plan", plan_file)
    assert any("metadata" in warning.lower() for warning in unstripped_quote["warnings"]), unstripped_quote
    plan_file.write_text(json.dumps({
        "modelID": "test/cleanup", "kind": "image", "prompt": "Strip metadata",
        "references": [{"file": str(photo)}], "stripReferenceMetadata": True,
    }))
    stripped_quote = generate("plan", plan_file)
    assert not any("metadata" in warning.lower() for warning in stripped_quote["warnings"]), stripped_quote
    generate("cleanup", CHART, "--target", "frame", "--model", "test/cleanup", expected=("E_USAGE", 2))
    generate("cleanup", photo, "--target", "photo", "--model", "test/cleanup", "--mode", "custom", expected=("E_USAGE", 2))
    generate("cleanup", photo, "--target", "photo", "--model", "test/cleanup", "--max-cost-usd", 0.1,
             expected=("E_GENERATION_KEY", 1))
    assert generate("jobs") == {"jobs": []}


@scenario(name="preview_and_tutorial", tier="full", needs_samples=True, needs_ffmpeg=False, tags=("tutorial",))
def preview_and_tutorial(cli, root):
    cli.call("workspace", "init")
    cli.call("view", "fullscreen", "on", expected=("E_USAGE", 2))
    cli.call("media", "add", CHART)
    cli.call("media", "select", CHART)
    media_layout = cli.call("view", "layout", "--width", 900, "--height", 600)
    assert cli.call("view", "page", "help")["page"] == "help"
    # Help shows the shared preview and tray, with clip timeline lanes starting hidden by default (plan 57 D / UX-020).
    help_layout = cli.call("view", "layout", "--width", 900, "--height", 600)
    assert help_layout["surface"] == "stage" and help_layout["showsInspector"] and help_layout["showsPreviewControls"]
    assert help_layout["traySelector"] == "choose" and help_layout["trayTransport"] == "clip"
    assert not help_layout["lanes"] and not help_layout["showsLanes"] and help_layout["lanesCollapsed"]
    assert help_layout["mediaSelectorTop"] == media_layout["mediaSelectorTop"]
    assert help_layout["trayHeight"] == 34 + help_layout["filmstripHeight"]
    assert help_layout["canvasHeight"] == help_layout["transportTop"] == help_layout["previewControlsTop"]
    assert not cli.call("view", "inspector", "off")["layout"]["inspector"]
    assert not cli.call("view", "layout", "--width", 900, "--height", 600)["showsInspector"]
    assert cli.call("view", "inspector", "on")["layout"]["inspector"]
    assert cli.call("view", "fullscreen", "on") == {"previewMode": "fullscreen", "page": "media"}
    layout = cli.call("view", "layout", "--width", 900, "--height", 600)
    assert not layout["showsInspector"] and not layout["showsRail"] and not layout["showsFilmstrip"]
    assert layout["showsTransport"] and layout["canvasHeight"] == layout["transportTop"]
    assert cli.call("ui", "action", "key", "--value", '{"key":"escape"}')["state"]["previewMode"] == "editor"
    assert cli.call("view", "fullscreen", "off")["previewMode"] == "editor"
    assert cli.call("view", "layout")["showsFilmstrip"]
    steps = [dict(action="scrub", value=0.75), dict(action="open-cleanup", value=None)]
    cleanup = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert cleanup["page"] == "generation" and cleanup["cleanupSource"] == str(CHART)
    assert abs(cleanup["cleanupSourceTime"] - 0.75) < 0.01
    cut = cli.call("timeline", "split", 1)
    cli.call("timeline", "delete", cut["splitID"], "--keep-gap")
    steps[0]["value"] = 1.5
    cleanup = cli.call("ui", "action", "sequence", "--value", json.dumps(steps))["state"]
    assert cleanup["page"] == "generation" and "cleanupSourceTime" not in cleanup

    def tutorial(*args, **kwargs):
        return cli.call("tutorial", *args, without_workspace=True, **kwargs)

    assert [guide["id"] for guide in tutorial("list")["tutorials"]] == [
        "video", "photo", "batch", "workflows", "unify", "cull", "shot-match", "stabilise", "speed",
        "smart-masks", "depth", "objectTracking", "frame-fx", "projects", "copy-edits", "find-similar",
        "enhance", "export-sets", "touch-up", "local-brush", "stack-looks", "audio-cleanup", "add-title", "video-fx",
        # VIDEO tutorials (round 2)
        "transitions", "clip-motion", "moments",
        # PICTURE tutorials (round 2)
        "adjust-photo", "custom-style", "straighten-lens",
        # Whole-job scenario tutorials
        "trim-and-send", "snap-and-send", "teach-live", "fly-pick-share", "share-to-post",
        "day-out-to-post", "one-video-many-clips"]
    fix_part = tutorial("list", "--group", "fix-part")["tutorials"]
    assert [g["id"] for g in fix_part] == ["smart-masks", "depth", "objectTracking", "touch-up", "local-brush"]
    whole_jobs = tutorial("list", "--group", "whole-jobs")["tutorials"]
    assert [g["id"] for g in whole_jobs] == [
        "trim-and-send", "snap-and-send", "teach-live", "fly-pick-share", "share-to-post",
        "day-out-to-post", "one-video-many-clips"]
    checked = tutorial("check")
    assert checked["ok"] and checked["checked"] == 37 and checked["problems"] == []
    guide = tutorial("show", "video")
    assert guide["stepCount"] == 14
    assert [step["action"] for step in guide["steps"]] == [
        "tab:media", "example:video", "play", "scrub", "split", "tab:looks", "style:warm", "tab:picture",
        "crop:1:1", "apply-crop", "tab:export", "preset:whatsapp-480p", "export-scope", "export",
    ]
    events = root / "tutorial-events.json"
    events.write_text(json.dumps([step["action"] for step in guide["steps"]]))
    result = tutorial("verify", "video", events)
    assert result == {"guide": "video", "complete": True, "completedSteps": 14, "skippedSteps": 0, "totalSteps": 14, "ignoredEvents": 0}
    events.write_text(json.dumps(["play", "tab:media", "split", "example:video"]))
    result = tutorial("verify", "video", events)
    assert not result["complete"] and result["completedSteps"] == 2 and result["ignoredEvents"] == 2
    assert result["nextStep"]["action"] == "play"
    events.write_text(json.dumps(["unknown"]))
    tutorial("verify", "video", events, expected=("E_USAGE", 2))
    batch = tutorial("show", "batch")
    assert batch["title"] == "Edit Many at Once" and batch["stepCount"] == 7
    assert [step["action"] for step in batch["steps"]] == [
        "tab:batch", "select:2", "apply-kind:Enhance", "apply", "tab:export", "preset:whatsapp-480p", "export",
    ]
    assert batch["steps"][1]["samples"] == ["Lavender-Rec709", "Pacific-Arena-Cove-Stereo"]
    assert batch["steps"][1]["page"] == "batch" and "samples" not in batch["steps"][0]
    events.write_text(json.dumps([step["action"] for step in batch["steps"]]))
    result = tutorial("verify", "batch", events)
    assert result == {"guide": "batch", "complete": True, "completedSteps": 7, "skippedSteps": 0, "totalSteps": 7, "ignoredEvents": 0}
    events.write_text(json.dumps(["tab:batch", "apply", "select:2", "export"]))
    result = tutorial("verify", "batch", events)
    assert not result["complete"] and result["completedSteps"] == 2 and result["ignoredEvents"] == 2
    assert result["nextStep"]["action"] == "apply-kind:Enhance"
    # Plan 98 UX-218 & UX-128: verify smart-masks, depth (including "skipped"), and docs generate.
    for new_guide_id in ("smart-masks", "depth"):
        shown = tutorial("show", new_guide_id)
        actions = [step["action"] for step in shown["steps"]]
        actions[3] = "skipped"
        events.write_text(json.dumps(actions))
        verified = tutorial("verify", new_guide_id, events)
        assert verified["complete"] and verified["skippedSteps"] == 1 and verified["completedSteps"] == shown["stepCount"]

    expected_scenario_steps = {
        "trim-and-send": [
            "tab:media", "example:video", "trim-start", "trim-end", "tab:looks", "style:warm",
            "copy-for-whatsapp",
        ],
        "snap-and-send": [
            "tab:media", "example:photo", "tab:looks", "style:warm", "tab:picture", "crop:4:5",
            "copy-for-whatsapp",
        ],
        "teach-live": [
            "tab:record", "stream-connect-app", "stream-display-preset", "stream-safe-area",
            "stream-layout", "stream-focus", "stream-record-too",
        ],
        "fly-pick-share": [
            "tab:media", "example:video", "trim-start", "trim-end", "tab:looks", "style:warm",
            "tab:video-effects", "copy-for-whatsapp",
        ],
        "share-to-post": [
            "tab:media", "example:video", "tab:picture", "crop:9:16", "apply-crop", "tab:export",
            "preset:instagram-reel", "reel-cover", "copy-caption", "export", "reveal-export",
        ],
        "day-out-to-post": [
            "tab:media", "cull:enter", "mark:pick", "tab:looks", "style:warm", "tab:batch",
            "select:3", "apply-kind:Match", "apply", "tab:export", "export-carousel",
            "reorder-carousel", "export",
        ],
        "one-video-many-clips": [
            "tab:media", "example:video", "trim-start", "trim-end", "tab:unify", "reel-add:3",
            "reel-style:highlights", "reel-reorder", "reel-swap", "reel-transition", "reel-audio",
            "reel-draft", "reel-export",
        ],
    }
    for guide_id, expected_actions in expected_scenario_steps.items():
        shown = tutorial("show", guide_id)
        assert shown["stepCount"] == len(expected_actions), (guide_id, shown["stepCount"])
        assert [step["action"] for step in shown["steps"]] == expected_actions
        events.write_text(json.dumps(expected_actions))
        verified = tutorial("verify", guide_id, events)
        assert verified == {
            "guide": guide_id,
            "complete": True,
            "completedSteps": len(expected_actions),
            "skippedSteps": 0,
            "totalSteps": len(expected_actions),
            "ignoredEvents": 0,
        }
        skipped = list(expected_actions)
        skipped[3] = "skipped"
        events.write_text(json.dumps(skipped))
        verified_skip = tutorial("verify", guide_id, events)
        assert verified_skip["complete"] and verified_skip["skippedSteps"] == 1
        out_of_order = [expected_actions[2], expected_actions[0], expected_actions[3], expected_actions[1]]
        events.write_text(json.dumps(out_of_order))
        partial = tutorial("verify", guide_id, events)
        assert not partial["complete"] and partial["completedSteps"] == 2 and partial["ignoredEvents"] == 2
        assert partial["nextStep"]["action"] == expected_actions[2]

    examples_help = cli.call("help", "examples", without_workspace=True)
    assert examples_help["topics"] == [
        "trim-and-send", "snap-and-send", "teach-live", "fly-pick-share", "share-to-post",
        "day-out-to-post", "one-video-many-clips"]
    caps = cli.call("capabilities", without_workspace=True)
    ready_commands = {entry["command"]: entry for entry in caps["commands"] if entry["status"] == "ready"}
    max_verb_words = max(len(cmd.split()) for cmd in ready_commands)
    scenario_tmp = root / "scenario-help-check"
    scenario_tmp.mkdir(exist_ok=True)
    dry_run_checked = 0
    for scenario_id, expected_scenario, aliases in (
        ("trim-and-send", "S2", ("s2",)),
        ("snap-and-send", "S1", ("s1", "s1c")),
        ("teach-live", "S6", ("s6",)),
        ("fly-pick-share", "S9", ("s9",)),
        ("share-to-post", "S3", ("s3",)),
        ("day-out-to-post", "S4", ("s4",)),
        ("one-video-many-clips", "S5", ("s5",)),
    ):
        scenario_help = cli.call("help", scenario_id, without_workspace=True)
        assert scenario_help["id"] == scenario_id and scenario_help["scenario"] == expected_scenario and scenario_help["commands"]
        for alias in (scenario_id, *aliases):
            by_alias = cli.call("help", alias, without_workspace=True)
            assert by_alias["id"] == scenario_id
            human = subprocess.run(
                [cli.binary, "help", alias],
                capture_output=True,
                text=True,
                timeout=30,
                env=cli.env(),
            )
            assert human.returncode == 0 and scenario_help["title"].split("(")[0].strip() in human.stdout
        for command_line in scenario_help["commands"]:
            tokens = shlex.split(command_line)
            assert tokens[0] == "lutty-cli", command_line
            rest = tokens[1:]
            while rest and rest[0] in ("--json", "--project", "--workspace"):
                flag = rest.pop(0)
                if flag in ("--project", "--workspace"):
                    assert rest, command_line
                    rest.pop(0)
            matched_verb = None
            for length in range(min(max_verb_words, len(rest)), 0, -1):
                candidate = " ".join(rest[:length])
                if candidate in ready_commands:
                    matched_verb = rest[:length]
                    break
            assert matched_verb is not None, f"Unrecognised ScenarioHelp command: {command_line}"
            help_proc = subprocess.run(
                [cli.binary, *matched_verb, "--help"],
                capture_output=True,
                text=True,
                timeout=30,
                env=cli.env(),
            )
            assert help_proc.returncode == 0 and help_proc.stdout.strip(), (command_line, help_proc.stderr)
            verb_id = " ".join(matched_verb)
            operands = rest[len(matched_verb):]
            if verb_id == "project init":
                target_proj = scenario_tmp / f"{scenario_id}-{dry_run_checked}.luttyproj"
                cli.call("project", "init", str(target_proj), *operands[1:], without_workspace=True)
                dry_run_checked += 1
            elif verb_id in ("stream sizes", "stream status", "stream help"):
                cli.call(*matched_verb, *operands, without_workspace=True)
                dry_run_checked += 1
    assert dry_run_checked >= 10
    docs_out = root / "shortcuts-ref.md"
    generated = cli.call("docs", "generate", "shortcuts", docs_out, without_workspace=True)
    assert generated["kind"] == "shortcuts" and docs_out.exists() and docs_out.stat().st_size > 100
