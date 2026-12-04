# One Selection, Batch and Workflows

Make "many files" one idea across the app. There is one selection of files, which Batch, Workflows, Copy and Paste Edits, Enhance and Unify all use. Batch becomes the place to work on that selection: apply edits to it, then export it. Workflows and Repeat become one Workflows page.

Branch: `feature/multi-asset-overhaul`, from `adb6854`.

## Why

The user's path through a shoot is **Gather → Edit one → Spread to the rest → Deliver**. Lutty had several copies of the same ideas along that path:

- **Three multi-selections.** `mediaSelection` (Media, Repeat's "Selected Assets", Styles' "Selected Media"), `batchSelection` (Batch export, Enhance Batch, paste onto Batch) and Unify's ordered sources. Choosing 12 files in Media left Batch empty.
- **Two filters over one library.** Media's kind segments filtered `visibleMedia`. Batch's search, kind and mark filtered `visibleBatchMedia`. The tray switched between them by tab.
- **Two meanings of "apply".** Repeat's Apply Workflow, Enhance Batch and Paste Edits commit edits with one undo. Batch's Style, shared Picture, Recipe and Workflow choices changed only the exported file, so the preview never showed what Batch would export.
- **Two pages for workflows.** Repeat (Automation) and Workflows showed the same saved workflows with opposite layouts.

## Model

### One selection

- `Workspace.batchSelection` is the only multi-selection. The UI calls it **the selection** ("12 selected"), never "the Batch".
- A plain click on any media tile shows that file in the preview (the *current* file). It never changes the selection.
- Command-click, the tile's check badge and the section checkbox in Media add or remove files. Shift-click adds the range from the last toggled file, within the files shown.
- These rules apply in the tray on every tab except Unify, in Media's catalogue and in Batch's grid. `TraySelectorRole` has two cases: `choose` (all tabs except Unify) and `storyboardMembership` (Unify).
- **Targets for "Selected" commands.** Style tiles' Selected Media, recipe Apply to Selected, Paste Edits and Repeat's Run on Selection act on the selection when the current file is in it. Otherwise they act on the current file. This is the rule `EditClipboard` already used.
- **Clear Selection** (existing shortcut) and **Select Shown** (existing Select Visible shortcut) work on every tab with the tray.
- Unify keeps its ordered source list. **Make Reel from Selection** appends the selected files to the reel in library order (`UnifyWorkspace.add`) and opens Unify.

### One library filter

- Search text, kind and mark form one filter (`WorkflowStore.batchQuery`, `batchKind` and `batchMarkFilter`, with `Workspace.mediaKind` folded in). It defines `visibleMedia` for Media, Batch and the tray.
- The Media inspector's kind control and Batch's toolbar edit the same values.
- When any filter is active, the tray shows a compact "Filtered · Clear" chip. A filter is then never hidden on a tab that has no filter controls.
- Selected files that the filter hides stay selected. Counts say so, for example "12 selected (3 hidden by filters)".
- The Unify browser keeps its own filters. It belongs to the Unify thread; see Open questions.

### Apply commits; Export exports

On Batch the inspector has three sections:

1. **Selection.** Shows "N selected · M shown", plus Select All, Select Shown, Clear, Add Current or Remove Current, **Make Reel from Selection**, and Import from Photos or Open Folder.
2. **Apply** (one undo per apply, recorded by Automation and available from the CLI):
   - **What** picker: Enhance · Copied Edits · Recipe · Workflow.
     - *Enhance*: the existing Enhance Batch, with progress and cancel.
     - *Copied Edits*: Copy from Current, Paste, Paste Special. This uses the existing `EditClipboard` and replaces the toolbar menu.
     - *Recipe*: the existing recipe picker and group ticks, applied to the selection through the committed recipe path that `RecipeControls` uses for Selected Media.
     - *Workflow*: the saved-workflow picker (`automation.batchWorkflowID`) with Preview (dry run report) and Apply (`runAutomation(…, purpose: .apply)`). If something else sets `batchWorkflowID`, such as Workflows' **Use in Batch**, the picker shows Workflow.
   - The **Apply to N** button.
3. **Export.** Preset (Custom shows the custom controls), the `export-batch/` note, **Export N**, and Export Queue. Export renders each file's committed edits. Nothing is overridden at export time.

Removed from the app's Batch: the export-time Style or strength override, "Apply shared Picture settings", and export-time recipe or workflow application. Copied Edits (Paste Special by group) and Recipe now cover these by committing. The CLI's `export batch` with recipe and settings files is unchanged. It is a headless pipeline with no preview to disagree with.

The Batch stage keeps its toolbar: filters, the summary, Clear Filters, Select Shown and Clear Selection. These act on the collection shown on the stage. It keeps the current-file preview above the grid. The Copy and Paste menu moves to the inspector.

### Workflows (formerly Repeat and Workflows)

- One page, **Workflows**, reached from the Batch title (**Batch | Workflows**), ⌘8 and ⌘9 (both kept so saved shortcut profiles still resolve), the command palette and the CLI (`view page automation`, with `workflows` accepted as an alias).
- **Main area: the workflow being edited.** Its name, its steps (move, delete, record after) and the Unify steps, with the run report below.
- **Inspector: everything you do with it.**
  - *Library*: the saved list, New and Import.
  - *Record*: Record, Record at Start, Record Unify Changes and Pause.
  - *Save*: Save, with a Manage menu for Export, Revert and Remove.
  - *Run*: Preview and Apply on the Current File, the Selection or the Unify Reel, plus **Use in Batch**.
- **Recording works app-wide.** A menu command starts or pauses recording without visiting the page. It records on the current file, or on the Unify reel when Unify is open. The existing recording badge in the window shows that recording is on and pauses it.
- `Page.workflows` is removed as a separate page. Code that navigated to it opens the merged page.

## Layout rule

- **Stage:** the thing at the tab's scale. That is one file on the editing tabs, the selection's collection on Batch, the reel on Unify, and the workflow's steps on Workflows. It holds direct manipulation only: select, reorder, scrub and compare.
- **Inspector:** settings and the buttons that commit them, such as Apply, Export, Record and Save.
- **Tray:** the library, the filter chip and selection membership.

## Stages

1. One selection and one library filter (`Workspace`, `Filmstrip`, Media catalogue, shortcuts, `EditClipboard`, recipes, styles and the CLI's UI state).
2. The Batch inspector: Selection, Apply and Export; removal of export-time overrides; Make Reel from Selection.
3. Merge the Workflows page, move its actions to the inspector, add the recording menu command, and retitle to **Batch | Workflows**.
4. Docs: README, DESIGN, CLI.md and Plans/README. Record anything unverified in `OPEN_ISSUES.md`.

## Open questions

- **Recipes and workflows.** These are two kinds of saved edit, a snapshot versus recorded steps. This plan shows them side by side in one Apply picker. Merging them into one library is a later decision, which plans 91 and 92 should weigh.
- **Unify browser filters.** These are owned by the Unify thread. It is proposed that its browser use the shared library filter and the shared selection's check badges.
- **Graded tiles.** Batch tiles show ungraded posters. Showing each file's committed look would make the grid a true before/after view. This needs a bounded thumbnail renderer and a cache.

## Help tutorials

Three guided tutorials join **Edit a Video** and **Style a Photo** in Help. The Help list order is video, photo, batch, workflows, unify. Each uses the bundled examples:

| Name | Kind |
|---|---|
| Lavender-Rec709 | video |
| Lavender-SLog3-Cine-Derived | video |
| Lavender-Stereo-Demo | video |
| Pacific-Arena-Cove-Stereo | video |
| Sony-RX100V-Flower | RAW still |

Each tutorial highlights the control for each step, as the existing tutorials do.

### Contract (exact names)

**Core `TutorialGuide` cases**, with their `rawValue` used as the CLI id:
- `batch` = "batch", title "Edit Many at Once", subtitle "Select, apply and export together";
- `workflows` = "workflows", title "Record a Workflow", subtitle "Record once, apply to many";
- `unify` = "unify", title "Make a Reel", subtitle "Turn several files into one video".

**New `TutorialAction.Kind` cases**, raw values in quotes:

| Kind | Raw value | Value | Emitted when |
|---|---|---|---|
| `select` | "select" | the required count, e.g. "2" | the selection holds at least that many of the step's samples |
| `applyKind` | "apply-kind" | a `BatchApplyKind` raw value, e.g. "Enhance" | Batch's Apply picker is set to it |
| `apply` | "apply" | — | a Batch Apply on the tutorial's samples has committed |
| `batchPreset` | "batch-preset" | an `ExportTarget` raw value | Batch's Export preset is set to it |
| `batchExport` | "batch-export" | — | Export N is clicked and jobs are queued; the tutorial completes when all of them finish |
| `reelAdd` | "reel-add" | the required count, e.g. "3" | the Unify reel holds at least that many of the samples |
| `reelStyle` | "reel-style" | a `UnifyStyle` raw value | the Unify style is set to it |
| `reelDraft` | "reel-draft" | — | Play Draft or Render and Play Draft starts |
| `reelExport` | "reel-export" | — | Export Video… starts a reel export; the tutorial completes when it finishes |
| `record` | "record" | — | recording starts on the tutorial's source |
| `pause` | "pause" | — | recording pauses, from the Workflows page, the badge or Lutty Tools |
| `saveWorkflow` | "save-workflow" | — | the draft is saved |
| `runWorkflow` | "run-workflow" | — | Apply on the Selection commits; the tutorial completes with no output file |

**App `TutorialTarget` cases**, one per kind:
- `.select(Int)`
- `.applyKind(BatchApplyKind)`
- `.apply`
- `.batchPreset(ExportTarget)`
- `.batchExport`
- `.reelAdd(Int)`
- `.reelStyle(UnifyStyle)`
- `.reelDraft`
- `.reelExport`
- `.record`
- `.pause`
- `.saveWorkflow`
- `.runWorkflow`

`.select` and `.reelAdd` are in the `.preview` area. The rest are in `.inspector`.

**Samples.**
- `TutorialStep` gains an optional `samples: [String]`, the example base names the step highlights and counts.
- `GuidedTutorials.Run` keeps every sample URL the tutorial has used.
- `GuidedTutorials` exposes `func samples(for step: TutorialStep, in examples: [URL]) -> [URL]` and `func isTutorialSample(_ url: URL) -> Bool`, so tiles can highlight them.

**Completion.**
- `Completion.output` becomes `URL?`.
- `GuidedTutorials` gains:
  - `func exportsQueued(_ jobs: [AppExportJob])` for Batch, which completes when every job is done and reveals the first job's folder;
  - `func reelExportStarted(destination: URL)` and `func reelExportFinished(success: Bool, message: String?)` for Unify;
  - `func finish()` for completion with no output, used by Workflows.

### Steps

**Batch**
1. Open Batch.
2. Select Lavender-Rec709 and Pacific-Arena-Cove-Stereo: `select` "2".
3. Choose Enhance: `applyKind` "Enhance".
4. Apply: `apply`.
5. Choose WhatsApp 480p: `batchPreset` "whatsapp-480p".
6. Export: `batchExport`.

**Workflows**
1. Open Media.
2. Load the video sample: `example` video, Lavender-Rec709.
3. Open Workflows: `tab` "automation".
4. Record: `record`.
5. Open Styles.
6. Apply Warm: `style` warm.
7. Pause: `pause`.
8. Open Workflows.
9. Save: `saveWorkflow`.
10. Select Lavender-Stereo-Demo and Pacific-Arena-Cove-Stereo: `select` "2".
11. Run ▸ Apply ▸ Selection: `runWorkflow`.

**Unify**
1. Open Unify.
2. Add Sony-RX100V-Flower, Lavender-Rec709 and Pacific-Arena-Cove-Stereo: `reelAdd` "3".
3. Choose Memories: `reelStyle` "memories".
4. Play the draft: `reelDraft`.
5. Export: `reelExport`.

Each guide's recap describes what the user did and what to try next.

### Implementation notes

- **Window-level highlights.** The recording badge and the **Batch | Workflows** title sit outside any scrolling pane, so `TutorialTarget` has a `.window` area for `.pause` and the Workflows tab step. Away from Batch, the Batch rail icon stands in for the title.
- **Count events.** The coach sends the `select` and `reelAdd` count events itself. It watches the selection, and the reel during the Unify tutorial, so panels need no hook.
- **Repeated choices advance.** Picker steps (`applyKind`, `batchPreset`, `reelStyle`) advance on any click, including the value already chosen. This matters for the defaults and on a re-run.
- **Starting a tutorial** (`Workspace.beginTutorial`) adds the samples its selection steps name to the library and clears a filter that would hide them. Batch and Workflows also clear the selection. Workflows pauses any recording and opens a fresh draft if a saved one is open. Its Record step clears the sample's style first, as one undoable edit, so the Warm step always records.
- **Cancelling** (`Workspace.cancelTutorial`, the callout's X or Esc) pauses a recording the tutorial started.
- **Display names in step text.** Step text uses the tiles' display names, such as "Lavender · Rec.709"; `samples` keeps the base names.
