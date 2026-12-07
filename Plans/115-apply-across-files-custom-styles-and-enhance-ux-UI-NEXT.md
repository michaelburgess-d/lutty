# Plan 115 · Reusable Edits UX: Unified `Apply Edits to…`, App-Wide Custom Styles, Inline Enhance Steps & Honest `Remembered Tweaks`

> **Status:** Approved by owner (7 Dec 2026, Decision 1A) — Ready for implementation (Wave 2A).
> **Scope:** `StylesPanel`, `StyleContextMenus`, `StyleTile`, `LookBaseStackView`, `LookLocalMasksSection`, `RecipeControls`, `EditClipboard`, `EnhanceControl`, `PersonalAutoControls`, `WorkspaceStyles`, `WorkspaceBrushes`, `WorkspaceEditing`, `WorkspaceEnhance`, `WorkspacePersonalAuto`, `WorkflowStore`, `WorkflowNodeInspector`, `SettingsEditingAndAISections` (Enhance/AutoBias rows only).
> **Depends on:** Plan 114 (Core & CLI foundation), Plans 65, 90, 91, 92, 105–107.

---

## 1. Goal & Motivation

Collapse Lutty's seven overlapping save/reuse/apply mechanisms into three unmistakable, orthogonal user jobs aligned with Plan 65's glossary:
1. **Auto-Fix (`Enhance` · `Auto Adjust` · `Remembered Tweaks`):** One-press multi-tab `Enhance` with inline step toggles, plus `Remembered Tweaks` genuinely wired into `Auto Adjust` and `Enhance` (making `"Auto Adjust + my tweaks"` 100% truthful).
2. **Instant Transfer (`Copy / Paste / Paste Special / Same as Previous` + unified `Apply Edits to…`):** One shared `RecipeGroup` checklist (now including v10 `.source`) and all five UXP-5 scopes across `Styles › Look`, `Edit` menu, and `Batch › Apply`.
3. **Named Reusable Library (`Custom Styles` · `Edit Recipes` · `Workflows`):** App-wide compositable `Custom Styles` (capturing multi-LUT base stack + Texture + Adjustments with live frame thumbnails and restored whole-frame slider editability), App+CLI shared `Edit Recipes`, and Workflow quick-add nodes from saved Recipes & Custom Styles.

---

## 2. Detailed Specification

### 2.1 App-Wide Compositable Custom Styles & Whole-Frame Editability
- **App-wide store (`WorkspaceBrushes.swift`, `WorkspaceStyles.swift`):**
  - Load/save Custom Styles via `CustomStyleStore` (Plan 114). On library/project open, automatically union-import any legacy `library_meta.customStyles` into `CustomStyleStore` so existing projects lose nothing.
- **Capture LUTs + Texture + Adjustments (`WorkspaceBrushes.swift`, `AdjustmentBrushSheets.swift`, `StylesPanel.swift`, `LookLocalMasksSection.swift`):**
  - `Save as Custom Style…` from Whole Picture captures the active whole-frame base LUT stack (`baseLayers`) + `StyleTexture` + `grade.picture.withoutVignette` (when non-identity).
  - `Save as Custom Style…` from a drilled Local Mask or mask `⋯` menu captures that layer's `styleKey` + `texture` + `adjustments` (no longer dropping LUTs & Texture!).
- **Fix whole-frame dead-end (`WorkspaceBrushes.swift`, `LookBaseStackView.swift`):**
  - Applying an **adjustments-only** Custom Style at Level 1 (`mode == .only`) applies its `adjustments` cleanly into `grade.picture` (or opens an inline editable base adjustment inspector) so sliders remain directly tweakable in `Styles › Look › Adjustments` instead of vanishing into an uneditable `mask == .whole` shell.
  - For a Custom Style carrying LUTs + Adjustments, apply its whole-frame base layers non-destructively below Local Masks AND allow clicking any base layer with adjustments in `LookBaseStackView` to inspect/edit its sliders (or bake adjustments into Whole Picture adjustments with 1-click Undo).
- **Live thumbnails & hover audition (`StylesPanel.swift`, `StyleTile.swift`, `StyleContextMenus.swift`):**
  - Render `CustomStyleTile` with live current-frame preview thumbnails (matching Plan 65 `O-13`) and a clean compact badge (`LUT + Adj`, `LUT`, or `Adj`), plus `Apply to Selected files (n)` in its context menu.

### 2.2 Unified Transfer Engine — `Apply Edits to…` & `Paste Special`
- **Replace `Styles › Look › Apply to…` (`StylesPanel.swift`, `StyleContextMenus.swift`, `WorkspaceEditing.swift`, `RecipeControls.swift`):**
  - Clicking `Apply Edits to…` in `Styles › Look` opens a clean popover/sheet backed by the **shared `RecipeGroup` checklist** (including v10 `.source` `"Source Profile"` — retiring the hidden session-only `Also Copy Input Profile` toggle) and all UXP-5 scopes (`Selected files (n)`, `Shown files (x of y)`, `Picked files (n)`, `Whole folder (n)`), pre-ticking `[.styles, .picture]` (or current active groups) with a single `"Apply N Groups to <scope>"` button and `"Save as Recipe…"` secondary action.
- **Non-destructive `StyleTile` multi-file apply (`StyleTile.swift`, `StyleContextMenus.swift`, `WorkspaceEditing.swift`):**
  - `⌥`-click or right-click `Apply to Selected files (n)` on a single `StyleTile` / `CustomStyleTile` applies **only that clicked Look** non-destructively to each target (preserving each target's Local Masks, `autoMode`, and `autoBias` instead of overwriting them!).
- **Fix `PasteSpecialSheet` & `EditClipboard` copy (`RecipeControls.swift`, `EditClipboard.swift`):**
  - Replace contradictory `"Cuts, moments and retouch spots are never pasted."` with `"Cuts and moments are never pasted; retouch spots and strokes are optional below."`.
  - Fix bare `"Auto"` label in `EditClipboard.swift:140` → `"Normalise Source"`.

### 2.3 App+CLI Shared Recipes (`WorkflowStore.swift`, `RecipeControls.swift`)
- Migrate `WorkflowStore`'s saved Recipes out of `UserDefaults` (`lutty.workflow.v1`) into `RecipeLibraryStore` (`~/Library/Application Support/Lutty/Recipes/`) on first load (one-time idempotent import, keeping `UserDefaults` intact for downgrade safety).
- Expand `RecipeControls` `Apply ▾` menu to offer all 5 UXP-5 scopes (`Current file`, `Selected files (n)`, `Shown files (x of y)`, `Picked files (n)`, `Whole folder (n)`), with disabled reasons on zero-count scopes (Plan 65 `UXP-9`).
- Fix `RecipeControls.swift:123` disclosure ID collision: use `"batch.recipes.groups"` when `batch == true` and `"styles.recipes.groups"` when `batch == false`.

### 2.4 Inline `Enhance` Step Toggles & Honest `Remembered Tweaks`
- **Inline `EnhancePopover` steps (`EnhanceControl.swift`, `WorkspaceEnhance.swift`):**
  - Add a compact collapsible `"Steps…"` disclosure directly inside `EnhancePopover` showing toggles for the current media kind's Enhance steps (synced live to `SettingsStore` `editing.enhance.stillSteps` / `editing.enhance.videoSteps`) so users can adjust defaults right from the preview without jumping away to Settings (keeping `Open in Settings →` as a secondary link).
  - Update stale `"Picture"` strings in `WorkspaceEnhance.swift:42,45` (`"Crop & Framing in Styles › Frame"`, `"Stabilisation in Styles › Frame"`) and `SettingsEditingAndAISections.swift:214`.
- **Honest `AutoBias` wiring (`WorkspaceStyles.swift`, `WorkspaceEnhance.swift`, `WorkspaceBatchEnhance.swift`, `WorkspacePersonalAuto.swift`, `PersonalAutoControls.swift`, `SettingsEditingAndAISections.swift`):**
  - Resolve the matching camera/profile `AutoBias` from `AutoBiasStore` when running **Auto Adjust** (`Styles › Look › Adjustments`), **Enhance** (single & batch), and **Normalise Source**.
  - Surface `Remember My Tweaks` and the `"Auto Adjust + my tweaks"` status badge directly beside `Auto Adjust` in `Styles › Look › Adjustments` (in addition to `Source` when `Normalise Source` is active), so users can save their post-Auto-Adjust nudge right where they made it!
  - Update `Settings › Editing › Remembered Tweaks` (`settings.editing.myAuto`) detail summary from static `"Per camera"` to live count (`"3 saved"` or `"None saved"`).

### 2.5 Workflow Composition Quick-Steps (`WorkflowNodeInspector.swift`)
- Add **`+ Apply Saved Recipe`** and **`+ Apply Custom Style`** buttons to `WorkflowNodePaletteView`, embedding a self-contained portable `AutomationStep` snapshot into the workflow graph so users can compose workflows from existing Recipes and Custom Styles while keeping exported `.json` workflows 100% portable.

---

## 3. Sibling Boundaries
- Do **not** edit `MediaPanel.swift`, `MediaSelector.swift`, `AudioPanel.swift`, `ExportPanel.swift`, or `BackgroundJobsTray.swift`.
- Keep all `SettingsEditingAndAISections.swift` edits strictly limited to Enhance, Styles/AutoBias, and stale `"Picture"` string lines (never touch Export & Photos rows).
