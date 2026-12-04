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
