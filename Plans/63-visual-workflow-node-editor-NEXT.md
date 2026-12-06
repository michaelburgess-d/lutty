# Visual Workflow Node Editor and Conditional Branching (`If / Else`)

> **Status (6 Dec 2026):** **Milestones 1 & 2 implemented and verified headlessly.** Milestone 1 delivered `LuttyCore` + `LuttyCLI` (`WorkflowGraph`, `WorkflowCondition`, `WorkflowGraphEvaluator`, `AutomationWorkflow` **v18** persistence strictly above v17 retouch operations, `automation graph inspect|templates|set`, lock-free `automation dry-run`, branched `automation preview|apply|run`, `WorkflowGraphTests`, and `automation_workflow_graph` CLI parity). Milestone 2 delivered pure `WorkflowGraphCanvasModel` geometry/snapping/viewport/undo/list-tree helpers (`WorkflowNodeCanvasTests`), `HistoryDocument.workflowGraph`, `PaletteDestination.workflowGraph`, and the `LuttyApp` interactive `List | Graph` visual node editor (`WorkflowNodeCanvas`, `WorkflowConditionBuilder`, `WorkflowNodeInspector`, `WorkspaceWorkflowGraph`, `AutomationPanel`, `AutomationWorkspace`, `BatchPanel` Pipeline/Workflow section, `WorkspaceView`, `WorkspaceEditing` branched apply, `HistoryBar`, and `LuttySectionRegistry`). Hands-on live GUI checks remain open in `OPEN_ISSUES.md`.

Add an interactive **visual node-based graph editor** to **Batch | Workflows** so users can visually see every step in a workflow/batch pipeline, reorder, insert, edit, enable/disable, or wire steps together — and add **`If / Else`** and **`Switch / Route`** conditional branching nodes based on video/image properties, capture metadata, analysis scores, and library filters.

Owner request, 5 December 2026 (hands-on testing of `v0.8.0`). Builds on [plan 55](55-selection-batch-and-workflows.md), [plan 57](57-sections-reset-and-layout-fixes-NEXT.md), [AutomationWorkflow.swift](../Sources/LuttyCore/AutomationWorkflow.swift), [AutomationPanel.swift](../Sources/LuttyApp/AutomationPanel.swift), [AutomationWorkspace.swift](../Sources/LuttyApp/AutomationWorkspace.swift) and [BatchPanel.swift](../Sources/LuttyApp/BatchPanel.swift).

---

## Why

Today’s Workflows and Batch inspector show edits strictly as a linear vertical list inside `AutomationPanel.swift` and `BatchPanel.swift`:

1. **No bird’s-eye view of multi-step workflows or Batch runs.** Users building a complex workflow (Auto + Style + Smart Mask + Audio Denoise + Text Token + Export) cannot easily visualise the pipeline, trace how steps interact, temporarily bypass one step without deleting it, or inspect what Batch will execute across selected files.
2. **No conditional `If / Else` routing.** Real shoots mix vertical Reels and horizontal 4K videos, RAW stills and already-graded JPEGs, noisy high-ISO clips and clean studio footage, `Pick` vs `Reject` culls, or long vs short clips. Without `If / Else` branching based on media properties, metadata, and filters, users have to manually split selections into separate Batch runs.

---

## Experience

### Reconciliation with Plan 57 (Inspector-first vs Graph view)

Plan 57 keeps the main column showing the media preview by default when browsing **Workflows** or **Batch**. This plan preserves that cleanly while unlocking a rich node canvas on demand:
- **View toggle (`List` | `Graph`):** Both **Workflows** (`AutomationPanel`) and **Batch** (`BatchPanel`) add a **List | Graph** mode toggle at the top of the Workflow / Pipeline section.
- **In `List` mode (default):** Existing compact inspector-first step list (plus compact inline pills for `If / Else` branches cleanly indented).
- **In `Graph` mode:** The main column switches seamlessly to **`WorkflowNodeCanvas`** showing the visual flowchart left-to-right (with an optional floating/docked mini **Preview** corner card showing the currently inspected media file after the selected node!), while the right-hand 378 pt inspector becomes the **Node Palette & Node Inspector** (showing editable sliders, dropdowns, and `If / Else` condition builder for whichever node is selected!). Returning to `List` immediately restores the standard media preview.

### Visual Node-Based Graph Canvas (`WorkflowNodeCanvas`)

```text
+---------------------------------------------------------------------------------------------------+
| [+ Add Step ▾] [+ If / Else] [Preview Flow (12 files)] [Tidy] [Fit] [List | *Graph*]              |
|---------------------------------------------------------------------------------------------------|
|                                                      ╭─── True (7) ──▶ [Style: Warm] ─▶ [Exp: Reel]
|  ╭────────────────╮      ╭───────────────╮          /
|  │ Input Media    │─────▶│ Auto Enhance  │────▶ ◇ If / Else
|  │ 12 items       │      │ On · All      │        "Orientation == Portrait AND Duration < 60s"
|  ╰────────────────╯      ╰───────────────╯          \
|                                                      ╰── False (5) ──▶ [Stabilise] ──▶ [Exp: YT4K]
+---------------------------------------------------------------------------------------------------+
```

Interactive capabilities:
- **See & inspect every step clearly:** Each node displays an icon, step name, concise live parameter summary (e.g., `"Style: Warm · 75%"`, `"Crop: 9:16 Auto Frame"`, `"Denoise · Voice"`), active/bypass toggle switch, and error/model preflight badge (`On-Device` / missing asset warning).
- **Direct visual editing:**
  - Drag nodes freely (with subtle snap alignment + one-click **Tidy Layout** hierarchical DAG arrange).
  - Drag from an output port to another node’s input port to connect; drop a new node straight onto an existing wire to insert it mid-chain!
  - Click any node to edit all its parameters directly in the right-hand inspector (or double-click to inspect its rendered preview output on the active media item).
  - Bypass toggle (`B` or eye/power icon on node) skips a step non-destructively during runs without deleting its configuration; `⌘D` duplicates a node; `Delete` heals upstream→downstream connections cleanly when removing a mid-chain node!
  - Pan (`Space`-drag or middle/background drag) & zoom (pinch, trackpad scroll, `-`/`+`/`Fit Graph`), plus corner mini-map for large workflows.
- **Live Dry-Run Flow Badges (`Preview Flow`):**
  - One click runs a non-destructive dry run across the active Batch / Workflow selection and stamps live routed item counts onto every branch wire (`12 in → True: 7 / False: 5`) and highlights the active path taken by the currently focused media file! Clicking any branch count badge selects only the items routed down that branch in Media/Batch!

### Flow Control & `If / Else` Conditional Nodes

1. **`If / Else` Branch Node:**
   - 1 input port → **True (`✓`)** and **False (`✕`)** output ports.
   - Downstream steps attach independently to True and/or False chains (either ending in separate actions like different Export presets, or rejoining at a **Merge** node before a shared downstream step!).
2. **`Switch / Multi-Route` Node:**
   - Evaluates ordered condition cases (`Case 1`, `Case 2`, …, `Else`) so users don’t need deeply nested `If` diamonds for 3+ branches (e.g. `Still` / `Short Vertical Video` / `Landscape Video`).
3. **`Filter / Guard` Node:**
   - Passes matching items downstream and drops non-matching items cleanly (`Stop Branch`), ideal for `"Skip Rejects"` or `"Only Unedited Files"`.
4. **`Merge` Node:**
   - Combines converging branches into shared downstream steps (for example, branching Color Match for Log vs Rec.709 footage and merging into a single Audio + Export pipeline).

### Rich Condition Builder (`WorkflowCondition`)

Rules inside `If / Else`, `Switch`, and `Filter` support compound logic (**All of** / **Any of** / **Not** groups) across Lutty’s existing library/filter/analysis attributes (all fast, deterministic, local):

| Category | Fields & Operators |
|---|---|
| **Media Kind & Format** | `Media Kind` (`Photo` / `Video`), `File Type / RAW` (`is RAW`, extension is `ARW`/`DNG`/`MOV`/`MP4`/…), `Video Codec` (`HEVC`, `H.264`, `ProRes`), `Has Alpha Channel`, `Dynamic Range / Profile` (`HDR HLG`, `HDR PQ`, `Log / S-Log3`, `SDR Rec.709`). |
| **Geometry & Timing** | `Orientation` (`Portrait`, `Landscape`, `Square`), `Aspect Ratio` (`is`, `within`, `<`, `>`), `Width / Height / Long Edge` (`>= 3840`, `< 1080`), `Duration` (`<`, `<=`, `>=`, `between` seconds), `Frame Rate` (`>= 50 fps` for high-frame-rate conform). |
| **Metadata & File Filters** | `Filename` (`contains`, `matches`, `prefix/suffix`), `Folder Name`, `Camera Make / Model` (EXIF/QuickTime), `Lens`, `ISO` (`>= 3200`), `Capture Date` (`before`, `after`, `within days`), `Has GPS`, `Place Name` (if cached, Plan 53), `Matches Library Filter Preset`. |
| **Audio & Analysis (Plans 51, 54)** | `Has Audio Track`, `Has Speech` (cached signal), `Integrated Loudness` (`< -24 LUFS`, `> -10 LUFS`), `Cull Mark` (`Pick`, `Reject`, `Unmarked`), `Is Best in Burst`, `Cull Quality Score`, `Moments Count` (`> 0`). |
| **Edit State** | `Has Style / LUT Applied`, `Has Crop`, `Has Timeline Cuts / Speed`, `Has Retouch`, `Has Smart Mask`. |

---

## Design

### Core DAG Schema & Evaluator (`Sources/LuttyCore/WorkflowGraph.swift`)

Keep full backwards compatibility with all existing linear `AutomationWorkflow` versions (`<= 11`) while adding version **12** for visual graphs & branching:

1. **Backwards-compatible extension to `AutomationWorkflow` ([AutomationWorkflow.swift](../Sources/LuttyCore/AutomationWorkflow.swift)):**
   - Add optional `public var graph: WorkflowGraph?` (`version` stays `<= 11` for plain linear workflows; bumps to **`12`** only when `graph` contains conditional/routing nodes or explicit DAG edges).
   - Pure helper `WorkflowGraph.fromLinear(steps:unify:audioMatch:)` auto-materialises any existing linear workflow into a clean left-to-right node chain with zero migration breakage, and `linearEquivalence()` converts unbranched enabled nodes cleanly back to `steps` so existing tools see consistent edits.
2. **DAG structures (`WorkflowGraph`):**
   - `WorkflowNode`: `id: UUID`, `kind` (`.input`, `.step(AutomationStep)`, `.ifElse(WorkflowCondition)`, `.switchRoute([WorkflowRouteCase])`, `.filter(WorkflowCondition)`, `.merge`, `.exportPreset(presetID:kind:)`, `.unify`), `title: String?`, `enabled: Bool`, `position: CGPoint` (canvas coordinates).
   - `WorkflowEdge`: `id: UUID`, `fromNode: UUID`, `fromPort: WorkflowPort` (`.out`, `.trueBranch`, `.falseBranch`, `.route(Int)`), `toNode: UUID`, `toPort: WorkflowPort` (`.in`).
   - Strict invariant validated in Core: **acyclic graph** (cycle check on every edge add / decode rejects loops clearly with `"Workflow graphs cannot contain cycles."`).
3. **`WorkflowGraphEvaluator`:**
   - Given an input media item (URL + resolved metadata + current `Grade` + cached analysis/marks) and a `WorkflowGraph`, evaluates topology deterministically from `.input`, recording exact `WorkflowItemTrace` (nodes visited, condition outcomes true/false with evaluated field values, bypassed nodes, final resolved `Grade` edits & queued Export targets).
   - Drives **both** App Workflows/Batch execution and `lutty-cli automation run` / `automation dry-run` so GUI and CLI behave identically.
4. **History & Automation Recording parity:**
   - Every graph mutation (add/delete/move/rewire node, edit `If / Else` condition, bypass toggle) is undoable inside the workflow editor’s own undo manager (matching how `AutomationWorkspace` edits drafts cleanly).
   - Curated starter branching templates included in **+ New from Template** (*Portrait → Reel / Landscape → YouTube*, *RAW Archival Master + JPEG Web*, *Skip Rejects & Denoise Low-Light Clips*).

---

## Implementation

### New files

- `Sources/LuttyCore/WorkflowGraph.swift` — `WorkflowGraph`, `WorkflowNode`, `WorkflowEdge`, `WorkflowCondition`, `WorkflowPredicate`, `WorkflowGraphEvaluator`, `WorkflowItemTrace`, DAG cycle validator, linear-to-graph bidirectional mapper.
- `Sources/LuttyApp/Workflows/WorkflowNodeCanvas.swift` — Pannable/zoomable Bezier-wire node graph canvas, port drag-to-connect, drop-on-wire insertion, live dry-run branch count badges, Tidy Layout engine, and mini-map.
- `Sources/LuttyApp/Workflows/WorkflowNodeInspector.swift` — Selected node configuration view (step controls + visual `If / Else` & `Switch` predicate builder + live sample evaluation preview).

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/AutomationWorkflow.swift` | Add `version 12`, optional `graph: WorkflowGraph?`, `declaredVersion` checks, and graph validation inside `validate()`. |
| `Sources/LuttyApp/AutomationWorkspace.swift`, `AutomationPanel.swift` | Add **List \| Graph** mode switch, dry-run flow evaluator, undoable graph operations, starter branching templates, and host `WorkflowNodeCanvas` when **Graph** mode is active. |
| `Sources/LuttyApp/BatchPanel.swift`, `WorkspaceBatchEnhance.swift` | Add **Graph** pipeline view for Batch (showing chosen Batch workflow or Batch steps + conditional Export routing) and mixed-branch progress summary. |
| `Sources/LuttyApp/WorkspaceView.swift`, `LuttySectionRegistry.swift` | Allow Workflow/Batch **Graph** mode to render `WorkflowNodeCanvas` inside the stage column cleanly while keeping Inspector sections docked on the right (matching Plan 57). |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation*.swift` | Add `automation graph inspect`, `automation dry-run` (reporting exact branch counts & per-item route JSON), and extend `automation run` to execute v12 branched graphs. |

---

## CLI contract

```sh
lutty-cli automation graph inspect WORKFLOW.json
lutty-cli --workspace "$session" automation dry-run WORKFLOW.json --scope selected
lutty-cli --workspace "$session" automation run WORKFLOW.json --scope selected
```

`automation dry-run` prints deterministic JSON mapping every node ID & port (`trueBranch`, `falseBranch`) to matched file counts and evaluated condition explanations without modifying library edits or writing exports.

---

## Verification

- **Core unit tests (`WorkflowGraphTests`, `.timeLimit`):**
  - Linear v11 workflow converts cleanly to `WorkflowGraph` and executes identically to sequential `steps`.
  - Cycle rejection: adding an edge creating `A → B → A` throws a structured validation error and preserves valid graph state.
  - Compound `WorkflowCondition` evaluation (`All` / `Any` / `Not`) against synthetic fixtures: Portrait vs Landscape dims, Duration `< 60s` vs `>= 60s`, RAW `.ARW` vs `.JPG`, HDR HLG vs SDR Rec.709, `MediaMark.pick` vs `.reject`, filename glob, and cached ISO/camera metadata.
  - Branched `If / Else` + `Merge` evaluation produces exact downstream grade mutations and export preset choices per branch across mixed photo+video test inputs.
  - JSON encode/decode round-trip at schema version 12 + strict refusal of malformed graphs or cycles on load.
- **UI & canvas tests:**
  - Port connection, drop-on-wire insertion, bypass toggle, node delete relinking, and Tidy Layout preserve DAG integrity; dry-run wire counts match evaluator results.
- **CLI parity:** `Scripts/test_cli.py` scenarios run `automation dry-run` and `automation run` on a v12 branched workflow fixture covering both `True` and `False` execution paths.

---

## Stages

1. **Core `WorkflowGraph` v12, `WorkflowCondition` & CLI dry-run/run:** Schema, cycle validator, linear interoperability, predicate evaluator across media/metadata/marks/edits, `WorkflowGraphTests`, and CLI scenarios.
2. **Visual Node Canvas & Inspector Condition Builder:** `WorkflowNodeCanvas.swift` (Bezier wires, drag/zoom, snap, tidy layout, port wiring, bypass), `List | Graph` switch in Workflows, and visual `If / Else` predicate UI in `WorkflowNodeInspector.swift`.
3. **Live Dry-Run Flow Badges, Batch Graph View & Branched Templates:** Live per-wire item counts, click-wire-to-select-branch, Batch integration (including per-branch Photo/Video exports from Plan 59), and starter templates.

Size: **L**.

---

## Not in scope

- Arbitrary Turing-complete loops / recursion (`for` / `while` cycles inside a workflow) — graphs remain deterministic DAGs over the selected media items.
- Shader-graph pixel math wiring (node editing models pipeline steps, conditions, filters, and export routing cleanly at workflow/clip granularity).

---

## Risks and open questions

1. **Preserving Plan 57’s layout invariant:** Plan 57 retired legacy full pages so the inspector stays right-docked and never disappears. Rendering `WorkflowNodeCanvas` as an explicit **Graph** view mode inside the left stage column (with an optional floating mini media preview of the selected node’s result) keeps the 378 pt right inspector anchored in the exact same position on every tab.
2. **Reading uncached metadata during `If / Else` evaluation:** Evaluating `Camera Model` or `Audio Loudness` on 500 unselected/uncached files could stall UI dry-runs if done synchronously on MainActor. Evaluate dry-runs asynchronously via `MediaCatalog` / `AnalysisCache` with fast header reads (`CGImageSource` properties / `AVURLAsset` tracks) and show instant partial wire counts while scanning.
3. **Coordinating with Batch / E2 (`Workstream E2`):** Land Core `AutomationWorkflow` v12 additive `graph` field cleanly after/alongside v11 so existing linear workflows recorded in App or CLI require zero edits.
