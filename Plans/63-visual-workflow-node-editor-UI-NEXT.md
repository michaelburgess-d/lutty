# Visual Workflow Node Editor and Conditional Branching (`If / Else`)

> **Status (6 Dec 2026):** **Milestones 1 & 2 implemented and verified headlessly.** Milestone 1 delivered `LuttyCore` + `LuttyCLI` (`WorkflowGraph`, `WorkflowCondition`, `WorkflowGraphEvaluator`, `AutomationWorkflow` **v18** persistence strictly above v17 retouch operations, `automation graph inspect|templates|set`, lock-free `automation dry-run`, branched `automation preview|apply|run`, `WorkflowGraphTests`, and `automation_workflow_graph` CLI parity). Milestone 2 delivered pure `WorkflowGraphCanvasModel` geometry/snapping/viewport/undo/list-tree helpers (`WorkflowNodeCanvasTests`), `HistoryDocument.workflowGraph`, `PaletteDestination.workflowGraph`, and the `LuttyApp` interactive `List | Graph` visual node editor (`WorkflowNodeCanvas`, `WorkflowConditionBuilder`, `WorkflowNodeInspector`, `WorkspaceWorkflowGraph`, `AutomationPanel`, `AutomationWorkspace`, `BatchPanel` Pipeline/Workflow section, `WorkspaceView`, `WorkspaceEditing` branched apply, `HistoryBar`, and `LuttySectionRegistry`). Hands-on live GUI checks remain open in `OPEN_ISSUES.md`. The UX overhaul items below (UX-108, UX-240–242) refine the shipped Milestone 2 canvas.

Add an interactive **visual node-based graph editor** to **Batch | Workflows** so users can visually see every step in a workflow/batch pipeline, reorder, insert, edit, enable/disable, or wire steps together — and add **`If / Else`** and **`Switch / Route`** conditional branching nodes based on video/image properties, capture metadata, analysis scores, and library filters.

Owner request, 5 December 2026 (hands-on testing of `v0.8.0`). Builds on [plan 55](55-selection-batch-and-workflows.md), [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [AutomationWorkflow.swift](../Sources/LuttyCore/AutomationWorkflow.swift), [AutomationPanel.swift](../Sources/LuttyApp/AutomationPanel.swift), [AutomationWorkspace.swift](../Sources/LuttyApp/AutomationWorkspace.swift) and [BatchPanel.swift](../Sources/LuttyApp/BatchPanel.swift).

---

## Why

Today’s Workflows and Batch inspector show edits strictly as a linear vertical list inside `AutomationPanel.swift` and `BatchPanel.swift`:

1. **No bird’s-eye view of multi-step workflows or Batch runs.** Users building a complex workflow (Auto + Style + Smart Mask + Audio Denoise + Text Token + Export) cannot easily visualise the pipeline, trace how steps interact, temporarily bypass one step without deleting it, or inspect what Batch will execute across selected files.
2. **No conditional `If / Else` routing.** Real shoots mix vertical Reels and horizontal 4K videos, RAW stills and already-graded JPEGs, noisy high-ISO clips and clean studio footage, `Pick` vs `Reject` culls, or long vs short clips. Without `If / Else` branching based on media properties, metadata, and filters, users have to manually split selections into separate Batch runs.

---

## Experience

### Reconciliation with Plan 57 (Inspector-first vs Graph view)

*(Extended and refined by [UX-108](#ux-108--workflows-in-task-order-with-visible-run-scope) and [UX-240](#ux-240--graph-view-as-an-explicit-mode-with-one-node-grammar): Workflows sections reorder to task order first, and Graph view opens as an explicit UXP-4 mode with a dedicated mode bar and `Esc` exit.)*

Plan 57 keeps the main column showing the media preview by default when browsing **Workflows** or **Batch**. This plan preserves that cleanly while unlocking a rich node canvas on demand:
- **View toggle (`List` | `Graph`):** Both **Workflows** (`AutomationPanel`) and **Batch** (`BatchPanel`) add a **List | Graph** mode toggle at the top of the Workflow / Pipeline section.
- **In `List` mode (default):** Existing compact inspector-first step list (plus compact inline pills for `If / Else` branches cleanly indented).
- **In `Graph` mode:** The main column switches seamlessly to **`WorkflowNodeCanvas`** showing the visual flowchart left-to-right (with an optional floating/docked mini **Preview** corner card showing the currently inspected media file after the selected node!), while the right-hand 378 pt inspector becomes the **Node Palette & Node Inspector** (showing editable sliders, dropdowns, and `If / Else` condition builder for whichever node is selected!). Returning to `List` immediately restores the standard media preview.

### Visual Node-Based Graph Canvas (`WorkflowNodeCanvas`)

*(Revisions in the UX overhaul below: the top bar becomes the shared UXP-4 mode bar in [UX-240](#ux-240--graph-view-as-an-explicit-mode-with-one-node-grammar) and [UX-242](#ux-242--preview-flow-counts-on-every-branch-and-a-click-selects-those-files); the bypass control becomes a labelled **Skip** toggle using canvas-scoped **`S`** rather than `B` or an eye/power glyph.)*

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
  - Bypass toggle (`B` or eye/power icon on node — *superseded by [UX-240](#ux-240--graph-view-as-an-explicit-mode-with-one-node-grammar): labelled **Skip** toggle and canvas-scoped **`S`**, since `B` is Split*) skips a step non-destructively during runs without deleting its configuration; `⌘D` duplicates a node; `Delete` heals upstream→downstream connections cleanly when removing a mid-chain node!
  - Pan (`Space`-drag or middle/background drag) & zoom (pinch, trackpad scroll, `-`/`+`/`Fit Graph`), plus corner mini-map for large workflows.
- **Live Dry-Run Flow Badges (`Preview Flow`):** *(refined by [UX-242](#ux-242--preview-flow-counts-on-every-branch-and-a-click-selects-those-files) to share `UX-108`'s run scope picker)*
  - One click runs a non-destructive dry run across the active Batch / Workflow selection and stamps live routed item counts onto every branch wire (`12 in → True: 7 / False: 5`) and highlights the active path taken by the currently focused media file! Clicking any branch count badge selects only the items routed down that branch in Media/Batch!

### Flow Control & `If / Else` Conditional Nodes

1. **`If / Else` Branch Node:**
   - 1 input port → **True (`✓`)** and **False (`✕`)** output ports.
   - Downstream steps attach independently to True and/or False chains (either ending in separate actions like different Export presets, or rejoining at a **Merge** node before a shared downstream step!).
2. **`Switch / Multi-Route` Node:**
   - Evaluates ordered condition cases (`Case 1`, `Case 2`, …, `Else`) so users don’t need deeply nested `If` diamonds for 3+ branches (e.g. `Still` / `Short Vertical Video` / `Landscape Video`). *(Port labels superseded by [UX-241](#ux-241--conditions-read-as-sentences-and-test-against-the-current-file): show each case's own summary instead of `"Case 1"`.)*
3. **`Filter / Guard` Node:**
   - Passes matching items downstream and drops non-matching items cleanly (`Stop Branch`), ideal for `"Skip Rejects"` or `"Only Unedited Files"`.
4. **`Merge` Node:**
   - Combines converging branches into shared downstream steps (for example, branching Color Match for Log vs Rec.709 footage and merging into a single Audio + Export pipeline).

### Rich Condition Builder (`WorkflowCondition`)

*(Presentation refined by [UX-241](#ux-241--conditions-read-as-sentences-and-test-against-the-current-file): sentence rows, `"Match all of these"` / `"any of these"` / `"none of these"` group headers, live current-file evaluation, and cost/scan notices.)*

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

Keep full backwards compatibility with all existing linear `AutomationWorkflow` versions (`<= 11`) while adding version **12** for visual graphs & branching *(note: Milestone 1 shipped at schema **v18**, strictly above v17 retouch operations)*:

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

1. **Core `WorkflowGraph` v12, `WorkflowCondition` & CLI dry-run/run:** Schema, cycle validator, linear interoperability, predicate evaluator across media/metadata/marks/edits, `WorkflowGraphTests`, and CLI scenarios. *(Done at v18.)*
2. **Visual Node Canvas & Inspector Condition Builder:** `WorkflowNodeCanvas.swift` (Bezier wires, drag/zoom, snap, tidy layout, port wiring, bypass), `List | Graph` switch in Workflows, and visual `If / Else` predicate UI in `WorkflowNodeInspector.swift`. *(Extended by UX-108, UX-240, UX-241 below.)*
3. **Live Dry-Run Flow Badges, Batch Graph View & Branched Templates:** Live per-wire item counts, click-wire-to-select-branch, Batch integration (including per-branch Photo/Video exports from Plan 59), and starter templates. *(Extended by UX-242 below.)*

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

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

> **Status:** Approved 6 Dec 2026 from the v0.10.0 (228) UX review (`I-batch-export-10`, Plan 63 Milestone 2 scan, and `OPEN_ISSUES.md` Workstream 3B). Four items (`UX-108`, `UX-240`, `UX-241`, `UX-242`).

### Why

The v0.10.0 UI tour (`shots/video-batch-workflows-record-and-run-saved-workflows.png`, `crops/video-batch-workflows-record-and-run-saved-workflows--expanded-p1--inspector.png`, `menus/video-batch-workflows-record-and-run-saved-workflows--expanded-p1--manage-workflow.txt`) showed four usability problems in Workflows before Milestone 2 even begins:

1. **Backwards task order.** Workflows opens as six bare collapsed rows in the order `Workflow → Last Run → Library → Record → Save → Run` (`Sources/LuttyApp/AutomationPanel.swift:22-40`). The verb that starts everything (**Record**) sits fourth, below two empty-state sections, and an empty draft repeats the same prerequisite four times in four wordings.
2. **Ambiguous "Record" verb and hidden run scope.** Workflows uses `"Record"` (`Record`, `Record Unify Changes`, `Lutty Tools › Record Workflow`) while the rail has a **Record** tab for screen/camera capture. At run time, **Preview ▾** and **Apply ▾** hide the three target scopes (`Current file`, `Selected files`, `Unify reel`) inside split-button menus, visible only in AX help. Disabled `Manage…` items (`Export Workflow`, `Revert`, `Remove`) give no reason.
3. **Graph mode needs explicit entry, exit and grammar.** Swapping the preview stage for `WorkflowNodeCanvas` without a mode bar risks disorienting users; Plan 63's original `B` shortcut for Bypass collides with **Split** (`Sources/LuttyCore/Shortcuts.swift:495`), and an eye/power icon breaks the labelled-control policy.
4. **Conditions and dry-run counts must read plainly and match Run.** Raw `All / Any / Not` logic and `"Case 1"` ports ask users to translate predicates in their head; dry-run wire counts need to share the exact same scope picker as Run so preview and execution can never disagree.

### Patterns applied

This UX overhaul implements the shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md):

- **UXP-1 Disclosure ladder** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — stateful starting section for Workflows (`Record Steps` when empty, `Workflow` when steps exist, `Run` when a saved workflow is chosen from Library) and task-ordered sections.
- **UXP-2 Primary action header** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header)) — pinned Run header with scope picker, Preview/Apply buttons, and one consequence line.
- **UXP-3 What's applied** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — collapsed section header summaries (`5 steps`, `3 saved`, `Preview · 3 files`) and concise node-card parameter summaries.
- **UXP-4 Mode bar** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — explicit Graph view mode bar above the canvas with `Esc` / `List` exit, mirrored in the info area's Mode slot.
- **UXP-5 Scope and target grammar** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) — one explicit scope picker (`Current file`, `Selected files (n)`, `Unify reel`, and `Shown files (x of y)` where supported) shared between Run and Preview Flow.
- **UXP-6 Status contract** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — Automation recording badge and Graph mode in the **info area** under the inspector (OA-2, UX-132), and graph undo read-outs in the **preview tray**'s middle Undo/Redo slot (OA-1).
- **UXP-7 Reset and undo grammar** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — named workflow draft undo entries (`"Undo Delete Step · Denoise"`) surfaced in the preview tray; one-Undo guarantee for applied workflows.
- **UXP-8 Glossary and copy style** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — sentence-form condition rows using glossary terms (`Pick`/`Reject`, `Score`, `Moment`, `Style`, `Input Profile`), British spelling, and O-19 `"Record Steps"`.
- **UXP-9 Explain the unavailable** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — single prerequisite status line for Save/Run, inline reason on disabled Manage items, and `"Needs analysis"` / unavailable reasons on condition fields.
- **UXP-11 Labels over glyphs** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — labelled **Skip** toggle on node cards instead of an icon-only eye/power glyph.
- **UXP-12 Gesture grammar** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) — consistent click/drag/wire/drop-on-wire/right-click node grammar and canvas-scoped keys (`S`, `⌘D`, `Delete`).
- **UXP-13 Preview truth** ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — live current-file evaluation under every condition builder and non-destructive `Preview Flow` powered by `WorkflowGraphEvaluator.dryRun`.

### Decisions applied

- **O-1 (Stateful starting section):** Level-0 Workflows opens `Record Steps` when the draft is empty, `Workflow` once steps exist, and `Run` when a saved workflow is selected in Library. Reset UI restores the starting state for the current workflow state rather than all-collapsed.
- **O-12 (Honest scope & counts):** Run and Preview Flow always display the chosen scope and live file count (`Selected files (3)`, `Current file`, `Unify reel`) before the user clicks.
- **O-19 (Workflows' recording verb):** Rename the Automation recording verb from `"Record"` to **`Record Steps`** everywhere (`Record Steps`, `Record Steps at Start`, `Record Unify Steps`, `Record Composite Steps`, `Lutty Tools › Record Steps`), reserving plain `"Record"` for the Record capture tab. Keep `"Record Workflow"` as a Command Palette synonym.
- **OA-1 & OA-2 (Two-tray layout):** The preview tray under the preview area holds Timeline/Media toggles on the left, Undo/Redo with the last-command read-out in the middle (showing graph draft edits while in Graph mode and `"Applied 'Warm Grade' to 3 files"` after Run), and `Reset UI · Jobs · History · Reset Edits` on the right. The **info area** under the inspector column holds the Automation recording badge (`Recording Steps · 3 captured — Pause`) and the active Graph mode marker in its Mode slot, plus background scan/run progress in its Progress slot.
- **OA-5 (Plan 63 renamed to `-UI-NEXT`):** Milestone 1 (core + CLI at v18) is complete; Milestone 2 (`WorkflowNodeCanvas` + `WorkflowNodeInspector`) proceeds under this plan after `UX-108`.

---

### Items

#### UX-108 — Workflows in task order, with visible run scope

- **Sources:** `I-batch-export-10`, Workflows part of `I-batch-export-01`; `OPEN_ISSUES#workstream-3b-visual-workflow-node-editor-and-conditional-branching-plan-63`, `plan63-reconciliation-with-plan57`. Evidence: `shots/video-batch-workflows-record-and-run-saved-workflows.png`, `crops/video-batch-workflows-record-and-run-saved-workflows--expanded-p1--inspector.png`, `menus/video-batch-workflows-record-and-run-saved-workflows--expanded-p1--manage-workflow.txt`, `ax/video-batch-workflows-record-and-run-saved-workflows--expanded-p1.txt`.
- **Pattern:** UXP-1 Disclosure ladder / UXP-2 Primary action header / UXP-5 Scope and target grammar.
- **Severity:** critical · **Effort:** M.
- **Revises earlier plan:** Extends *Experience › Reconciliation with Plan 57* and *Stage 2* above; lands **before** Milestone 2's Graph canvas so Graph mode inherits the clearer task order and shared scope picker. Also refines [plan 55](55-selection-batch-and-workflows.md) §Workflows section ordering.
- **Experience:**
  1. **Task-ordered sections (keeping IDs).** Reorder the six Workflows sections from `Workflow → Last Run → Library → Record → Save → Run` to:
     - **Workflow** (name, single status line, steps list, and Plan 63's `List | Graph` toggle)
     - **Record Steps**
     - **Save**
     - **Run**
     - **Library**
     - **Last Run**
     Keep existing `workflows.*` section IDs (`LuttySectionRegistry`) so tutorials, palette jumps and settings migration stay intact.
  2. **Stateful starting section (O-1, UXP-1).** On first visit and after `Reset UI`:
     - Empty draft (`steps.isEmpty`): opens **Record Steps**.
     - Draft with steps: opens **Workflow**.
     - Saved workflow selected from Library: opens **Run**.
     After the user manually opens/closes sections, their choices win for the session.
  3. **One status line instead of four repeated prerequisites (UXP-9).** Directly under the workflow name in **Workflow**, show one concise status line when empty: `"No steps yet — press Record Steps, edit the current file on any tab, then Pause here."` **Save** and **Run** disable using that same predicate and reason (no repeated empty-state paragraphs inside Save, Run, and Last Run).
  4. **Recording verb renamed (O-19).** Rename Automation recording controls to eliminate collision with the Record capture tab:
     - **Record Steps** (primary draft recorder),
     - **Record Steps at Start** / **Record Steps After Step**,
     - **Record Unify Steps**, with a one-line qualifier `"For reel order and style changes in Unify"`,
     - **Record Composite Steps**,
     - `Lutty Tools › Record Steps` in the menu bar.
     Keep `"Record Workflow"` as a Command Palette search synonym. While recording steps, the active recording badge (`Recording Steps · 3 captured — [Pause]`) lives in the **info area's** Mode slot ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132, OA-2) and stays clickable even when a tutorial spotlight is active.
  5. **Pinned Run primary action header with visible scope (UXP-2, UXP-5).** Promote **Run**'s action into the pinned UXP-2 header under the `Batch | Workflows` masthead (also mirrored/expanded inside the Run section when needed, without duplicating competing Apply buttons):
     - An explicit segmented/menu scope picker: **`Current file | Selected files (n) | Unify reel`** (updating live with the shared selection count).
     - Side-by-side **Preview** (first, non-destructive) and **Apply** buttons, replacing the hidden split-button chevrons (`Preview ▾` / `Apply ▾`).
     - One live consequence line below the buttons: `"Apply 'Warm Grade' · 5 steps · Selected files (3) · one Undo"`. When blocked (e.g. no steps or `Selected files (0)`), the line shows the one blocking reason as a link to the fixing section (`"No steps yet — Record Steps"`, `"Select files first — Batch › Selection"`).
     - Applying a workflow over multiple files uses the shared in-place progress + `Cancel` contract from [plan 74](74-export-and-batch-UI-NEXT.md) (`UX-286`) and runs the shared `ModelPreflight` check ([plan 74](74-export-and-batch-UI-NEXT.md) `UX-215`) before starting when a step requires an undownloaded model.
  6. **Save absorbs "Use in Batch".** Remove the disabled standalone `Use in Batch` button from the bottom of Run and turn it into a checkbox inside **Save**: `"Also offer it in Batch › Apply"` (persisted on `batchWorkflowID` / workflow library visibility so saving immediately bridges Workflows to Batch › Apply).
  7. **Explain disabled Manage items (UXP-9).** In the `Manage…` menu (`Export Workflow`, `Revert`, `Remove`), attach the unified disabled-reason predicate so an unsaved draft shows `"Save the workflow to export or remove it."` instead of silent disabled rows.
  8. **Collapsed header summaries (UXP-3).** Populate the `detail:` slot of each Workflows section: **Workflow** `"5 steps"` (or `"Empty"`), **Record Steps** `"Recording · 3"` when active (blank when idle), **Save** `"Unsaved changes"` or `"Saved"`, **Run** `"Selected files (3)"`, **Library** `"3 saved"`, **Last Run** `"Preview · 3 files"` (or `"Applied · 3 files · 1 skipped"`).
  9. **Update tutorial targets.** Re-anchor the `"Record a Workflow"` tutorial targets (`.record`, `.saveWorkflow`, `.runWorkflow`) to the reordered sections and `Record Steps` labels.
- **Code anchors:** `Sources/LuttyApp/AutomationPanel.swift` (`AutomationPanel`, sections ordering lines 22–40, `workflowDetail` line 44, `lastRunDetail` line 50, `batchWorkflowID` lines 96, 455, 639–644); `Sources/LuttyApp/AutomationWorkspace.swift` (`batchWorkflowID` line 43, recording state, preview/apply actions); `Sources/LuttyApp/LuttySectionRegistry.swift` (stateful starting section for Workflows); `Sources/LuttyApp/WorkspaceView.swift` (info area recording badge); menu bar & palette definitions for `Record Steps`.
- **CLI, Automation & undo parity:** Section IDs (`workflows.*`), `ShortcutAction` IDs, and CLI `automation preview|apply|run --scope current|selected|unify` are unchanged (the CLI already models the three scopes explicitly). `"Record Steps"` is a display rename; `"Record Workflow"` remains a palette synonym. Recording semantics, one-Undo apply semantics, and `AutomationRunReport` fields (`applied` / `skipped`, aligned with `UX-286`) are unchanged. *(Note: if `SourceFingerprint` / `AutomationRunReport` fallback surfacing from Plan 31 Engineering #3 is later displayed in `Last Run`, it renders inside `Last Run`'s existing per-file detail row without adding a new section.)*
- **Acceptance checks:**
  - Opening Workflows on an empty draft shows **Record Steps** expanded, sections in `Workflow → Record Steps → Save → Run → Library → Last Run` order, and one prerequisite line under the workflow name.
  - Opening Workflows with steps in the draft opens **Workflow**; picking a saved workflow from Library opens **Run**.
  - Selecting `Selected files (3)` updates the pinned consequence line live and runs `Preview` or `Apply` on those 3 files with one Undo.
  - No `"Record"` button inside Workflows lacks `"Steps"` (`Record Steps`, `Record Unify Steps`, `Record Composite Steps`); `Lutty Tools › Record Steps` starts and pauses recording and shows the badge in the info area.
  - `Manage…` on an unsaved draft explains `"Save the workflow to export or remove it."`.
  - `"Also offer it in Batch › Apply"` in Save makes the saved workflow selectable in Batch › Apply immediately.

#### UX-240 — Graph view as an explicit mode, with one node grammar

- **Sources:** `plan63-milestone2` (`List | Graph`, `WorkflowNodeCanvas`, `WorkflowNodeInspector`), `plan63-reconciliation-with-plan57`, `plan63-risks-1`; `OPEN_ISSUES.md` Workstream 3B; `Sources/LuttyCore/Shortcuts.swift:495` (`b` is Split).
- **Pattern:** UXP-4 Mode bar / UXP-12 Gesture grammar (and UXP-11 Labels over glyphs).
- **Severity:** major · **Effort:** L.
- **Revises earlier plan:** Supersedes the top toolbar sketch and Bypass shortcut (`B` / eye-or-power icon) in *Experience › Visual Node-Based Graph Canvas* above; governs *Stage 2* implementation.
- **Experience:**
  1. **Explicit mode entry and exit (UXP-4).** The **Workflow** section header carries the titled **`List | Graph`** toggle (`List` is the default). Switching to **Graph** swaps the left preview stage for `WorkflowNodeCanvas` (with an optional floating mini media preview of the focused file at the selected node) and shows the UXP-4 mode bar across the top of the canvas:
     `"Workflow Graph: Warm Grade · 7 steps — [Preview Flow (12 files)] [Tidy] [Fit] [List] (Esc)"`
     The **info area's** Mode slot mirrors `"Graph Mode · Esc to return"`. Pressing **`Esc`** or clicking **`List`** restores the normal media preview immediately. The `List | Graph` choice and canvas pan/zoom are remembered per workflow as UI state (not edits).
  2. **Contextual right-hand inspector.** Keeping Plan 57's 378 pt right inspector anchored:
     - When a node is selected, the inspector masthead reads `"Step: Style · Warm"` (or `"Branch: If / Else"`) and shows that node's editable parameters or condition builder.
     - When no node is selected, the inspector shows the node palette: **Add Step**, **Add If / Else**, **Add Switch**, **Add Filter**, **Add Merge**, and **New from Template…** (with the starter branching templates from Plan 63).
  3. **Node card anatomy (UXP-3, UXP-11).** Each node card displays:
     - step icon + step name,
     - one UXP-3 parameter summary line (`"Style: Warm · 75%"`, `"Crop: 9:16 Auto Frame"`, `"Denoise · Voice"`),
     - a labelled **`Skip`** toggle (replaces the earlier eye/power icon-only toggle per UXP-11),
     - an `On-Device` or missing-model preflight badge when relevant (UX-201, UX-215).
     Skipped nodes dim cleanly and their outgoing wires draw dashed.
  4. **One gesture grammar (UXP-12).**
     - Click selects a node; clicking empty canvas clears selection.
     - Dragging a node body moves it (with subtle snap alignment).
     - Dragging from an output port to an input port creates a wire (rejecting cycles with `"Workflow graphs cannot contain cycles."`).
     - Dropping a node onto an existing wire inserts it mid-chain cleanly.
     - Double-clicking a node focuses the optional mini preview on that node's output (never destructive).
     - Right-clicking a node opens the canonical node menu (UXP-10, showing effective shortcuts): **Skip Step (`S`)**, **Duplicate (`⌘D`)**, **Delete and Reconnect (`⌫`)**, **Rename…**.
     - Keyboard focus and arrow-key navigation satisfy the accessibility baseline (UX-202).
  5. **Canvas-scoped shortcuts.** Replace Plan 63's `B` bypass shortcut (which collides with Split at `Sources/LuttyCore/Shortcuts.swift:495`) with **`S`** (**Skip**) scoped strictly to the Graph canvas when focused, alongside **`⌘D`** (Duplicate) and **`Delete`** (Delete and Reconnect, healing upstream → downstream edges). None of these keys steal shortcuts when a text field has focus or when Graph mode is inactive.
  6. **One Undo read-out (UXP-7, OA-1).** Every graph mutation (add, move, wire, drop-on-wire, Skip, duplicate, delete-and-reconnect, Tidy Layout, condition edit) pushes onto the workflow draft's undo stack and updates the **preview tray's** middle Undo/Redo label and last-command read-out (`"Undo Delete Step · Denoise"`).
- **Code anchors:** New `Sources/LuttyApp/Workflows/WorkflowNodeCanvas.swift`, `Sources/LuttyApp/Workflows/WorkflowNodeInspector.swift`; `Sources/LuttyApp/AutomationPanel.swift`, `Sources/LuttyApp/AutomationWorkspace.swift`, `Sources/LuttyApp/WorkspaceView.swift`, `Sources/LuttyCore/WorkflowGraph.swift`, `Sources/LuttyCore/Shortcuts.swift` (line 495 conflict avoided by scoping `S` to canvas).
- **CLI, Automation & undo parity:** Graph edits live on the workflow draft's own undo stack (separate from per-asset edit history) and round-trip losslessly through v18 `AutomationWorkflow.graph` (`lutty-cli automation graph inspect` and `automation graph set`). `List | Graph` and canvas pan/zoom are view state only. **Record Steps** (`UX-108`) never records graph-editing gestures themselves.
- **Acceptance checks:**
  - Switching `List | Graph` enters Graph mode with the UXP-4 mode bar; `Esc` or `List` restores the media preview without shifting the 378 pt inspector.
  - Every node card uses a labelled **Skip** toggle (zero icon-only bypass glyphs); pressing `S` on a focused node skips it without triggering Split, and `B` outside Graph still triggers Split.
  - Port wiring, drop-on-wire insertion, `⌘D`, `Delete` (healing upstream → downstream), and `Tidy` all preserve DAG acyclicity and produce named Undo labels in the preview tray.
  - Cycle attempts show `"Workflow graphs cannot contain cycles."` and leave the graph valid.

#### UX-241 — Conditions read as sentences and test against the current file

- **Sources:** `plan63-rich-condition-builder`, `plan63-flow-control-nodes`, `plan63-risks-2` (uncached metadata); `OPEN_ISSUES.md` Workstream 3B.
- **Pattern:** UXP-8 Glossary and copy style / UXP-13 Preview truth (and UXP-9 Explain the unavailable).
- **Severity:** major · **Effort:** M.
- **Revises earlier plan:** Supersedes raw `All of / Any of / Not` headings and `"Case 1"` Switch port labels in *Experience › Flow Control* and *Rich Condition Builder* above.
- **Experience:**
  1. **Sentence rows.** Inside `WorkflowNodeInspector` for `If / Else`, `Switch`, and `Filter` nodes, each predicate renders as a plain-English sentence row:
     `[Orientation] [is] [Portrait]`
     `[Duration] [is under] [60 s]`
     `[Cull Mark] [is] [Pick]`
     The field menu is grouped into Plan 63's five categories (**Media Kind & Format**, **Geometry & Timing**, **Metadata**, **Audio & Analysis**, **Edit State**) using the UX-001 glossary (`Pick` / `Reject`, `Score` rather than Interest, `Moment`, `Style`, `Input Profile`).
  2. **Readable group headers.** Replace raw `All of` / `Any of` / `Not` with **`Match all of these`**, **`Match any of these`**, and **`Match none of these`**.
  3. **Live test against the current file (UXP-13).** Directly beneath the rules, show a live evaluation line for the currently focused file:
     `"This file: Landscape · 2:14 → False (goes to the False branch)"`
     Each predicate row shows its own inline `✓` or `✕` (with text/symbol accessibility labels for Differentiate Without Colour, UX-202), updating live as rules change or the user switches the current file.
  4. **Cost and async scan visibility (UXP-9, Plan 63 Risk 2).** Fields that depend on cached analysis or uncached file headers (`Audio Loudness`, `Has Speech`, `Score`, `Moments Count`, `Camera Model`, `Place Name`) show a subtle `"Needs analysis"` tag and an inline explanation when data is missing (`"No loudness analysis yet — evaluates as unavailable"`). When evaluating across a large uncached set, show non-blocking progress (`"Reading 500 files… counts are partial"`) off the main actor.
  5. **Meaningful branch and card labels.** `If / Else` output ports read **`True`** and **`False`**. `Switch` output ports read each case's own sentence summary (`"Portrait video"`, `"RAW photo"`, `"Else"`) rather than `"Case 1"` / `"Case 2"`. On the canvas, the condition node card displays its generated sentence middle-truncated, with the full sentence in its tooltip.
- **Code anchors:** New `Sources/LuttyApp/Workflows/WorkflowNodeInspector.swift` (`WorkflowConditionBuilder`); `Sources/LuttyCore/WorkflowGraph.swift` (`WorkflowCondition`, `WorkflowPredicate`, `WorkflowGraphEvaluator`); `Sources/LuttyCore/AutomationWorkflow.swift` (v18 JSON).
- **CLI, Automation & undo parity:** Condition edits are draft edits on the workflow undo stack (`"Undo Edit Condition · If / Else"`) and persist in v18 workflow JSON. The human-readable sentence formatter lives in `LuttyCore` so `WorkflowNodeInspector`, canvas node cards, `lutty-cli automation graph inspect`, and `lutty-cli automation dry-run` emit identical wording.
- **Acceptance checks:**
  - Building a compound `If / Else` rule (`Orientation is Portrait` AND `Duration is under 60 s`) reads as natural sentences under `"Match all of these"`.
  - Switching the current media item updates `"This file: … → True/False"` and per-row `✓`/`✕` immediately without mutating edits or recording Automation steps.
  - A `Switch` node labels its output ports with each case's summary rather than `"Case 1"`.
  - Uncached metadata fields never block the main thread; unavailable analysis fields explain why inline.
  - Sentence output in the inspector matches `lutty-cli automation graph inspect`.

#### UX-242 — Preview Flow: counts on every branch, and a click selects those files

- **Sources:** `plan63-live-dry-run-flow-badges`, `plan63-stage3` (Batch graph view, per-branch exports); `OPEN_ISSUES.md` Workstream 3B.
- **Pattern:** UXP-5 Scope and target grammar / UXP-13 Preview truth.
- **Severity:** major · **Effort:** M.
- **Revises earlier plan:** Refines *Experience › Live Dry-Run Flow Badges* and *Stage 3* above so Preview Flow shares `UX-108`'s scope picker and feeds [plan 74](74-export-and-batch-UI-NEXT.md)'s Batch consequence line.
- **Experience:**
  1. **Shared scope with Run (UXP-5).** **`Preview Flow (12 files)`** lives in the Graph mode bar (`UX-240`) and binds to the exact same scope picker as `UX-108` (`Current file`, `Selected files (n)`, `Shown files (x of y)`, `Unify reel`), so preview and run can never disagree. Its label always includes the live target count.
  2. **Live wire and branch counts.** Clicking **Preview Flow** runs a non-destructive dry run asynchronously and stamps counts on every wire (`7`, `5`) and branch node (`12 in → True 7 · False 5`). While uncached metadata is still scanning, counts update incrementally with a `"partial"` marker. Any subsequent graph edit marks existing counts stale (dimmed, with an inline `"Preview again"` action) rather than showing misleading numbers.
  3. **Click a branch count to select those files.** Clicking any wire or branch count badge sets Lutty's shared library selection (Plan 55) to the exact files routed down that branch and posts a confirmation in the preview tray's middle read-out / info area:
     `"Selected files (7) — True branch of 'Portrait?'"`
  4. **Focused file route highlight (UXP-13).** The currently focused file's evaluated path highlights end-to-end across nodes and wires, agreeing with `UX-241`'s live current-file evaluation in the inspector.
  5. **Read-only Batch › Pipeline Graph view.** `BatchPanel` gains a **`List | Graph`** toggle for its Pipeline (read-only in Batch, with `"Edit in Workflows →"` jumping into Workflows Graph mode). Per-branch Export nodes display their resolved preset (`"Photos → Web Crisp 2048"`, `"Portrait → Reel"`, `"Landscape → YouTube 4K"`). When a branched workflow is selected in Batch, its dry-run routing feeds [plan 74](74-export-and-batch-UI-NEXT.md) `UX-096`'s pinned consequence line:
     `"Apply 'Sort by Shape' to 12: Portrait (7) → Reel · Landscape (5) → YouTube 4K"`.
- **Code anchors:** `Sources/LuttyCore/WorkflowGraphEvaluator.swift` (`WorkflowGraphEvaluator.dryRun` line 688); `Sources/LuttyApp/Workflows/WorkflowNodeCanvas.swift`; `Sources/LuttyApp/AutomationWorkspace.swift`; `Sources/LuttyApp/BatchPanel.swift` (read-only Batch Pipeline graph + consequence line feed for `UX-096`).
- **CLI, Automation & undo parity:** `Preview Flow` is non-destructive, creates no edit history entry, and records nothing in Automation. Counts and traces call `WorkflowGraphEvaluator.dryRun` — the exact same evaluator behind `lutty-cli automation dry-run --scope`. Clicking a branch count updates only the shared media selection (not an edit, per Plan 55).
- **Acceptance checks:**
  - `Preview Flow (n files)` uses `UX-108`'s scope and matches `lutty-cli automation dry-run --scope` counts identically on mixed photo/video fixtures.
  - Editing any node or condition after a dry run dims the counts and shows `"Preview again"`.
  - Clicking a branch count selects those exact files in Media/Batch and posts `"Selected files (7) — True branch of '…'"` in the status read-out.
  - Highlighted path for the current file matches `UX-241`'s live evaluation row.
  - Batch › Pipeline in Graph mode displays per-branch Export presets read-only and populates `UX-096`'s Batch consequence line.

---

### UX overhaul stages and dependencies

**Dependencies:** [plan 65](65-ux-foundations-UI-NEXT.md) Stage 8 (UXP-1 starting sections, UXP-2 pinned primary action header, UXP-4 mode bar, UXP-7 named Undo read-out, UXP-9 disabled-reason predicate, UXP-11 labelled controls, UXP-12 gesture grammar); [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (info area Mode/Progress slots for the Automation recording badge and Graph mode); [plan 74](74-export-and-batch-UI-NEXT.md) (`UX-096` Batch consequence line, `UX-215` shared `ModelPreflight`, `UX-286` in-place batch progress/cancel).

1. **UX Slice A (quick win, prerequisite to Milestone 2): Workflows task order & visible run scope (`UX-108`).** Reorder `AutomationPanel` sections, wire stateful starting sections, rename to `Record Steps` (O-19), pin the Run header with explicit scope picker and Preview/Apply buttons, fold `Use in Batch` into Save, add disabled Manage reasons, populate header summaries, and re-anchor tutorials.
2. **UX Slice B (Milestone 2 core): Graph mode canvas & node grammar (`UX-240`).** Build `WorkflowNodeCanvas` and `WorkflowNodeInspector` inside an explicit UXP-4 mode bar with labelled `Skip` toggles, canvas-scoped `S` / `⌘D` / `Delete`, right-click menu, cycle validation, and named workflow draft Undo in the preview tray.
3. **UX Slice C (Milestone 2 conditions): Sentence condition builder & live test (`UX-241`).** Implement `WorkflowConditionBuilder` with sentence rows, `"Match all/any/none of these"`, live current-file evaluation, Switch summary port labels, `"Needs analysis"` / async scan indicators, and shared Core sentence formatter.
4. **UX Slice D (Milestone 3 / Stage 3): Preview Flow badges & Batch Pipeline Graph (`UX-242`).** Connect `Preview Flow (n files)` to `UX-108`'s scope and `WorkflowGraphEvaluator.dryRun`, render live/partial/stale wire counts, enable click-to-select-branch, highlight the focused file route, and add read-only Graph view in Batch › Pipeline feeding `UX-096`.

---

### Invariants

- **Look and feel unchanged:** Graph cards, wires, mode bar, and reordered Workflows sections reuse existing dark `LuttyTheme` surfaces, typography, and accent tokens (UX-205). The 378 pt right inspector stays anchored on every tab (Plan 57 invariant).
- **Preview and export render the same pixels:** Running a workflow via Preview, Apply, Batch, or `lutty-cli automation run` executes the exact same Core `WorkflowGraphEvaluator` and produces byte-equivalent edits and exports.
- **Mode bars, guides and overlays never render into export:** The Graph canvas, mode bar, flow badges, and focused-path highlights are strictly UI chrome and never affect rendered media.
- **No accidental recording loops:** `Record Steps` never records `List | Graph` toggles, pan/zoom, `Preview Flow`, or graph-editing mutations.
- **Schema and CLI compatibility:** Existing linear workflows (`<= v17`) load and run unchanged; branched workflows persist at `v18` and round-trip identically between App and `lutty-cli`.

---

### Verification (UX overhaul)

#### Headless & automated tests

- Extend `WorkflowGraphTests` for the Core sentence formatter (`WorkflowCondition` → human sentence) and verify parity with `lutty-cli automation graph inspect` and `automation dry-run`.
- Unit-test `AutomationWorkspace` draft undo labels (`"Undo Delete Step · …"`), `UX-108` stateful starting-section selection (empty → `Record Steps`, steps → `Workflow`, saved library item → `Run`), disabled Manage reason predicate, and `Batch` consequence-line formatting for branched graphs.
- Verify `Scripts/test_section_inventory.py` passes with the reordered `workflows.*` sections, header summaries, and zero icon-only bypass controls outside UX-012's allowlist.
- Verify `Scripts/test_cli.py` `automation_workflow_graph` and `automation preview|apply --scope` scenarios remain green.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)

Capture before/after screenshots, inspector crops, AX trees, and menu dumps for all previously missing Workflows states (closing the open capture gap from TRIAGE §8.3):
- `workflows-empty-default` (showing task order with **Record Steps** open by default, single status line, pinned Run header disabled with reason, and `Manage…` menu dump showing disabled reasons).
- `workflows-recording-active` (recording in progress with `Recording Steps` badge in the info area Mode slot and steps accumulating).
- `workflows-draft-steps` (multi-step draft with **Workflow** open, 2-row step cards, `Record Steps After Step`, and Save checkbox `"Also offer it in Batch › Apply"`).
- `workflows-library-and-run` (Library with 2–3 saved workflows, **Run** open, explicit scope picker `Selected files (3)`, Preview/Apply buttons, and consequence line).
- `workflows-last-run` (Last Run after Preview and after Apply with per-file applied/skipped results).
- `workflows-graph-mode` (`List | Graph` switched to **Graph** with UXP-4 mode bar, `If / Else` sentence node, labelled `Skip` toggle, live `Preview Flow` wire counts, highlighted current-file path, and `WorkflowNodeInspector` live test).
- `batch-pipeline-graph` (Batch › Pipeline read-only Graph view showing per-branch Export presets and `UX-096` consequence line).

#### Live GUI checklist

- **Workflows at narrow width (304 pt) and standard width (378 pt):** name field, 2-row step cards, Missing Clips picker, Last Run auto-expand, Notice badge, Library error note, and task-ordered sections remain readable without clipping (`OPEN_ISSUES` Sections / Plan 55).
- **Lutty Tools › Record Steps and pause:** start recording from the menu bar (`Lutty Tools › Record Steps`) and from the inspector; confirm the badge appears in the info area, steps accumulate as edits are made across tabs, Pause stops recording cleanly, and `"Record Workflow"` still resolves in the Command Palette (`O-19`).
- **Smart Masks workflow replay (Plan 10 check):** record a Subject mask step in Workflows and replay it via `Preview` and `Apply` onto another asset; verify mask output matches and undoes in one `⌘Z`.
- **Graph canvas direct manipulation (Plan 63 M2):** enter Graph mode via `List | Graph`, verify UXP-4 mode bar and `Esc` exit; test port wiring, cycle rejection, drop-on-wire insertion, labelled `Skip` toggle and canvas-scoped `S` key (confirming `B` still splits on the timeline outside Graph), `⌘D`, `Delete` (healing upstream → downstream), right-click node menu, Tidy Layout, mini-map, and named Undo in the preview tray.
- **Condition builder & Preview Flow:** build an `If / Else` and a `Switch` rule using sentence rows; confirm live current-file evaluation (`✓`/`✕`) updates on file switch, `"Needs analysis"` / async `"partial"` scan never blocks the UI, `Preview Flow (n files)` wire counts match `lutty-cli automation dry-run`, clicking a branch count updates shared selection with tray confirmation, and Batch › Pipeline Graph displays per-branch Export presets read-only.
- **Accessibility (UX-202):** verify VoiceOver labels/values on `List | Graph`, node cards, `Skip` toggles, condition sentence rows, and `✓`/`✕` indicators under Differentiate Without Colour and Reduce Motion.
