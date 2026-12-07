# Plan 116 · Clean `Batch | Workflows` Split: One Pinned Action, Inline Target Scope & Zero Export/Workflow Duplication

> **Status:** Approved by owner (7 Dec 2026, Decision 2A) — Ready for implementation (Wave 2A + Wave 3 shared shell wiring).
> **Scope:** `BatchPanel.swift`, `AutomationPanel.swift`, `AutomationWorkspace.swift`, `WorkspaceBatchEnhance.swift`, `WorkspaceWorkflowGraph.swift`, `WorkflowNodeCanvas.swift`, plus Wave 3 shared shell wiring (`WorkspacePane.swift`, `LuttySectionRegistry.swift`, `PaletteJump.swift`, `TutorialGuide.swift`).
> **Depends on:** Plans 63, 65, 74, 102–104, 114, 115.

---

## 1. Goal & Motivation

`BatchPanel.swift` currently acts as a five-section junk drawer duplicating `Media` (200-line `Selection` + `Arrange & More`), `Export` (`syncedExportSelectedCard` + tutorial-only `guidedBatchExport` + `batchExportPreviewActive` stage hijack), and `Workflows` (`Batch › Apply › Workflow` with a second read-only `WorkflowNodeCanvas` and single-slot checkbox). Meanwhile, `Workflows`'s own header (`AutomationPanel.pinnedRunHeader`) scrolls away inside `ScrollView`, `workflows.run` is redundant, and `.picked` is missing from `WorkflowRunScope`.

This plan establishes a sharp, zero-duplication contract inside the existing `Batch | Workflows` rail tab (`⌘6` / `⌘9`):
- **`Batch` (`Act Once`):** Apply one-off edits and matches across your target files via **one** pinned primary action header.
- **`Workflows` (`Saved Pipeline`):** Record, branch (`List | Graph`), save, and replay multi-step pipelines — the sole host of saved workflows and the visual Graph editor.

---

## 2. Detailed Specification

### 2.1 Streamlined `Batch` (`BatchPanel.swift`, `WorkspaceBatchEnhance.swift`)
1. **Inline Target Scope strip inside `BatchPrimaryActionHeader` (retires 200-line `batch.selection` + `batch.selection.arrange`):**
   - Replace `Batch › Selection` with a compact 1-line Target Scope row directly inside the pinned header:
     - Scope menu: `Selected files (n)` / `Picked files (k)` / `Shown files (m)` (defaulting to `Selected files`, synced with `Workspace.batchSelection` helpers `selectShown()`, `selectAllMedia()`, `selectPickedMedia()`, `clearBatchSelection()`).
     - Compact `Select…` quick-action menu (`Select Shown`, `Select Picks`, `Select All`, `Add/Remove Current`, `Clear`, `Show Media Tray`).
     - Inline hidden-by-filter warning pill + `Clear Filters` when `hiddenSelectionCount > 0`.
   - Zero Sort/Group/Import/Cull/Versions/Reel/Composite duplication (those belong canonically to `Media` & `MediaSelector`).
2. **One Pinned Primary Action Header (`UXP-10` compliant) over 4 Clean Operations:**
   - Replace `BatchApplyKind` (`enhance | copiedEdits | recipe | workflow`) with 4 genuinely distinct one-off multi-file operations:
     - **`Enhance`:** Live `"Will run: …"` summary + Remembered Tweaks status + inline step toggles / Settings link. Pinned CTA: `"Enhance N files"`.
     - **`Copied Edits`:** Shows what is currently on `EditClipboard` (source filename + inline toggleable `RecipeGroup` chips including `.source`, defaulting to `defaultCopyGroups`) + `Copy Current` + `Paste Special…`. Pinned CTA (`"Paste M Groups to N files"`) honours the inline chips directly without forcing a modal detour! Also fix inaccurate summary copy (`BatchPanel.swift:767`) so `Shot Match` and `Normalise Source` are named accurately.
     - **`Recipe`:** Mounts `RecipeControls(workspace: workspace, batch: true)` with unique `"batch.recipes.groups"` disclosure ID + depth auto-focus / object-mask handling options. Pinned CTA: `"Apply \"<Recipe>\" to N files"`.
     - **`Match`:** Unifies visual **Colour (`Shot Match`)** (`Match to Active`, `Match to Still…`, `Clear Match` via `WorkspaceShotMatch`) and **Audio (`Match Audio…`)** (calling `BatchAudioMatchSheet` through the existing `presentBatchAudioMatch` contract preserved for Sibling Thread A!). Pinned CTA runs the active Match mode (or launches Match Audio when Audio sub-choice is active), eliminating competing execute buttons.
3. **Retire `Batch › Export` completely:**
   - Remove `syncedExportSelectedCard`, `guidedBatchExport`, and the stray `Auto-track smart masks` duplicate from `BatchPanel.swift`.
   - Replace with a single **quiet footer handoff button** (non-prominent, zero Export settings, zero stage hijacking): `"Ready to export? → Export Selected (N)"`, which switches to `.export` with `exportScope = .selected` (or the active Batch target scope).
   - Multi-file `High-FPS Conform` is rescued into `Export` (Plan 117), and dead views (`BatchFilesExportControls`, `BatchExportSetControls`, `BatchFrameProcessingControls`, `batchExportPreviewActive`) are deleted.
4. **Retire `Batch › Apply › Workflow` completely:**
   - Remove `BatchApplyKind.workflow`, `automation.batchViewMode`, read-only `WorkflowNodeCanvas` mounting inside Batch, and the single-slot `"Also offer it in Batch › Apply"` checkbox (`automation.batchWorkflowID` UI).
   - `ProjectBatchState` (`ProjectSidecarModels.swift`) keeps decoding legacy `"workflow"` cleanly, falling back to `"enhance"` without data loss.

### 2.2 Truly Pinned, Focused `Workflows` (`AutomationPanel.swift`, `AutomationWorkspace.swift`, `WorkspacePane.swift`)
1. **Pin `AutomationPanel.pinnedRunHeader` in `WorkspacePane.hasPinnedPrimaryActionHeader`:**
   - Move `pinnedRunHeader` out of `AutomationPanel`'s `ScrollView` into `WorkspacePane`'s pinned slot (matching `Batch`, `Export`, `Unify`, `Composite`).
2. **Add `.picked` to `WorkflowRunScope` (`AutomationWorkspace.swift`, `ProjectTabPolicy.swift`):**
   - Support `Picked files (k)` in `.mediaEdit` projects with live count and disabled-when-zero reason (`UXP-5`, `UXP-9`).
3. **Retire redundant `workflows.run` section:**
   - Move its only two unique links (`Adjust selection` → pinned header scope menu; `Open Graph` → `Workflow` `List | Graph` switcher) and remove the empty section.
4. **Clean `Workflow` authoring toolbar:**
   - Remove `"Also offer it in Batch › Apply"` from `workflows.save`; keep `Record Steps`, `Save`, `Manage…`, `Node Inspector`, `Node Palette` (with Plan 115's `+ Apply Saved Recipe` & `+ Apply Custom Style`), `Library`, and `Last Run` crisp and uncluttered.

### 2.3 Section Registry, Aliases & Tutorials (Wave 3 Coordinator Wiring)
- **`LuttySectionRegistry.swift`:**
  - Retire `batch.selection`, `batch.selection.arrange`, `batch.export`, `batch.export.frameProcessing`, `workflows.run`.
  - Register `batch.recipes.groups` (and keep `batch.apply`, `batch.apply.details`, `batch.results`, `workflows.workflow`, `workflows.nodeInspector`, `workflows.nodePalette`, `workflows.record`, `workflows.save`, `workflows.library`, `workflows.lastRun`).
  - Starting section for `Batch`: always `batch.apply` (since Target Scope is always visible in the pinned header!).
- **`PaletteJump.swift` (`Workspace.openInspectorSection`):**
  - Keep backwards-compatible aliases:
    - `"batch.export"` → switches to `.export` with `exportScope = .selected`
    - `"batch.selection"` → reveals bottom tray (`showLayoutRegion(.tray)`) or focuses `media.selection`
    - `"batch.match"` / `"batch.audio"` → opens `.batch` on `batch.apply` (`Match` mode)
    - `"workflows.run"` → opens `.automation` (pinned header immediately visible)
- **`TutorialGuide.swift`:**
  - Update `batchSteps` final steps to click `"Export Selected →"` into unified `Export` (using `.preset("whatsapp-480p")` + `.export`), retiring tutorial-only `guidedBatchExport`.
  - Update `workflowSteps` completion copy to remove `"Also offer it in Batch › Apply"`.

---

## 3. Sibling Boundaries
- **Sibling A (`lutty-vid`):** Do **not** edit `AudioPanel.swift`, `AudioMatchToSheet.swift`, `TimelineEditor.swift`, or `SegmentSpeedPopover.swift`. Keep `BatchAudioMatchSheet`, `BatchAudioMatchController`, and `commitBatchAudioMatch` intact.
- **Sibling B (Media / Cull / Jobs):** Do **not** edit `MediaPanel.swift`, `MediaSelector.swift`, `BackgroundJobs.swift`, or `BackgroundJobsTray.swift`. Keep `SourceDestination.batchApply` and `.workflowLastRun` intact.
