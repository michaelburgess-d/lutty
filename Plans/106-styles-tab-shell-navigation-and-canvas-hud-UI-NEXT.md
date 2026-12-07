# Plan 106 · Unified `Styles` Rail Tab (`Look | TouchUp | Frame`), Section Registry & Unified Canvas Mode Bar

> **Status:** Approved by owner (7 Dec 2026) — Ready for implementation (Wave 2, after Plan 105).
> **Scope:** `LuttyApp` navigation shell, masthead, section registry, shortcuts, command palette, tutorials, canvas mode bar, `TouchUpPanel` shell, `PicturePanel` Frame-only split, `Scripts/test_section_inventory.py`, `Scripts/ui-capture/lutty_ui.py`.
> **Depends on:** Plan 105.
> **Followed by:** Plans 107 (`Look` inspector overhaul) & 108 (`TouchUp` & `Frame` panels overhaul) in parallel.

---

## 1. Goal & Motivation

Previously, Lutty split visual image editing across two separate left-rail tabs — **`Styles`** and **`Picture`** — forcing users to hunt between tabs for colour/masks vs. retouch/depth/crop. On the preview canvas, three separate overlays (`CanvasModeBar`, `SmartMaskOverlay`, `DepthFocusOverlay`) each drew their own top-center floating pill, causing overlapping chrome.

This plan unifies the app shell and canvas HUD around the owner-approved **Option B** navigation model:

1. **One `Styles` Rail Tab (`Look | TouchUp | Frame`):**
   - Consolidate `Styles` and `Picture` into a single left-rail tab named **`Styles`** (reducing the Edit rail group from 5 icons to 4: `Media`, `Styles`, `Audio`, `Text`).
   - Inside `Styles`, display Lutty's standard `LuttyWordSwitcher` masthead switcher: **`Look | TouchUp | Frame`**, matching `Media | Cull | AI`, `Unify | Composite`, and `Capture | Stream`.
   - Map `Page.looks` → **`Look`**, `Page.touchUp` → **`TouchUp`**, and `Page.picture` → **`Frame`**, all sharing `railPage == .looks` while keeping `"looks"` and `"picture"` automation/CLI/project names 100% backward-compatible.
2. **Clean Section Inventory & Zero Mode Bleed:**
   - Scope `LuttySectionRegistry` cleanly across `.page(.looks)`, `.page(.touchUp)`, and `.page(.picture)`:
     - `Look` (`.looks`): `styles.*` (starting section `"styles.library"`)
     - `TouchUp` (`.touchUp`): `"picture.retouch"`, `"picture.depth"` and their sub-groups (starting section `"picture.retouch"`)
     - `Frame` (`.picture`): `"picture.crop"`, `"picture.perspective"`, `"picture.stabilisation"` and their sub-groups (starting section `"picture.crop"`)
   - Keeping `"picture.retouch"` and `"picture.depth"` IDs preserves saved `LuttySettings` disclosure states, `PaletteJump`, `EditSummaryAdapter`, and `BackgroundJobs` links while routing every jump to `Styles › TouchUp`.
   - Route Retouch & Depth Focus canvas modes strictly to `page == .touchUp`, Crop strictly to `page == .picture`, and Style Brush / Smart Mask / Depth Mask strictly to `page == .looks` — automatically exiting inactive canvas modes on sub-tab switch.
3. **One Unified `CanvasModeBar`:**
   - Extend `CanvasModeKind` with `.maskSelect` and `.depthMaskPick` (alongside `.brush`, `.retouch`, `.pickFocus`, `.crop`, `.textEdit`, `.layoutStudio`, `.compositeReturn`).
   - Remove the duplicate top-center floating pills from `DepthFocusOverlay.swift` (and prepare `SmartMaskOverlay.swift` so Plan 107 uses `CanvasModeBar` exclusively for click/object/hover-select pills).
   - Add compact inline micro-controls directly inside `CanvasModeBar` for active painting/masking modes (`Paint | Erase` toggle, compact `Size` stepper/slider, `Overlay` toggle, `Done` button) so users never have to leave the canvas while brushing or selecting.
4. **Shared `Workspace` Hooks for Parallel Wave 3:**
   - Add `@Published var stylesDrilledMaskID: UUID? = nil` and `@Published var stylesAddMaskInitialSection: String? = nil` (or `pendingOpenBrushPresets: Bool = false`) on `Workspace.swift` in this wave so Plans 107 and 108 compile cleanly in parallel without touching `Workspace.swift`.

---

## 2. File Ownership & Exact Changes

### 2.1 `Page` & Navigation Shell
- **`Sources/LuttyApp/Page.swift`:**
  - Add `case touchUp = "TouchUp"` between `.looks` and `.picture`.
  - `railPage`: `.looks`, `.touchUp`, `.picture` all return `.looks`.
  - `sectionPages`: `.looks` returns `[.looks, .touchUp, .picture]`.
  - `sectionTitle`: `.looks` → `"Look"`, `.touchUp` → `"TouchUp"`, `.picture` → `"Frame"`.
  - `railLabel`: `.looks` → `"Styles"`.
  - `accessibilityTitle`: `.looks` → `"Look, styles, masks and colour adjustments"`, `.touchUp` → `"TouchUp, retouch and depth effects"`, `.picture` → `"Frame, crop, perspective and stabilisation"`.
  - `icon`: `.touchUp` → `"bandage"`.
  - `automationName`: `.touchUp` → `"touchup"`, `.picture` → `"picture"`, `.looks` → `"looks"`.
  - `railTooltipTitle`: `.looks` → `"Styles (Look, TouchUp & Frame)"`.
  - `railDetail`: `.looks` → `"Apply styles, local masks, and colour adjustments (Look), retouch and add depth effects (TouchUp), or crop and stabilise (Frame)."`
  - `paletteKeywords`: add `"picture"`, `"framing"`, `"crop"`, `"touchup"`, `"retouch"`, `"depth"`, `"look"`, `"masks"` so Command Palette search finds every sub-tab by old or new terms.
  - `goMenuGroups`:
    - Edit rail group: `[.media, .looks, .audio, .text]`
    - Header sub-pages group: `[.generation, .touchUp, .picture, .automation, .updates]`
- **`Sources/LuttyApp/TabArtwork.swift`:**
  - Add `case .looks, .touchUp, .picture: stylesMastheadTitle(policy: policy)` in `LuttyPaneMasthead.mastheadTitle` using `LuttyWordSwitcher` with **`Look | TouchUp | Frame`**.
  - Set accessibility identifiers `"lutty.section.looks"`, `"lutty.section.touchup"`, `"lutty.section.picture"`, container `"lutty.sections.looks"`.
  - Update `TabArtwork(page:)` to map `.touchUp` to appropriate artwork (e.g. Picture/Styles artwork, never crashing or blank).
- **`Sources/LuttyApp/LuttyTheme.swift`:**
  - Map `railAccent(for: .touchUp)` to match the Styles/Picture palette cleanly (using `LuttyTheme` tokens).
- **`Sources/LuttyApp/WorkspaceView.swift`:**
  - `NavigationRail.editTabs`: `[.media, .looks, .audio, .text]` (remove separate `.picture` rail button!).
  - Update every `[.media, .looks, .picture, .audio, .text]` membership check to include `.touchUp`.
  - Update `editorControls`:
    - `case .looks`: `StylesPanel(workspace: workspace)`
    - `case .touchUp`: `TouchUpPanel(workspace: workspace)`
    - `case .picture`: `PicturePanel(workspace: workspace)`
  - Update `BackgroundJobs` navigation handler (`case .picture(let file, let section)`) so `"retouch"` / `"depth"` route to `workspace.page = .touchUp` and `"crop"` / `"perspective"` / `"stabilisation"` route to `workspace.page = .picture`.
- **`Sources/LuttyApp/WorkspacePane.swift`:**
  - Include `.touchUp` alongside `.looks`, `.picture`, `.audio`, `.text` for `EditsSummaryLine`.
  - Keep `StylesEditingTargetHeader` slot clean (in Plan 107, `StylesPanel` renders its pinned drill-in breadcrumb cleanly inside `WorkspacePane` or `StylesPanel`).
- **`Sources/LuttyApp/EditSummaryAdapter.swift`:**
  - Update `Page.railPage(for scope: EditScope)`: both `.styles` and `.picture` return `.looks` so the single `Styles` rail tab lights its edited dot for any Look, TouchUp, or Frame edit!
- **`Sources/LuttyApp/Project/ProjectTopStripPill.swift`, `WorkspaceLoading.swift`, `Project/WorkspaceProject.swift`, `CommandPalette.swift`, `PaletteJump.swift`, `GuidedTutorials.swift`, `WorkspaceShortcuts.swift`, `WorkspaceEditing.swift`, `WorkspaceEnhance.swift`, `WorkspaceFolderEnhance.swift`, `WorkspaceBatchEnhance.swift`, `ShortcutCheatSheetExporter.swift`:**
  - Handle `Page.touchUp` exhaustively everywhere `Page` is switched on.
  - Ensure `⌘2` opens `Styles` (`Look`), `⌘3` (`pictureTab`) opens `Styles › Frame`, and `H` (`.retouch`) switches to `.touchUp` when invoked from another tab (or works on `.touchUp`).
  - Ensure switching away from `.touchUp` ends retouch & depth focus picking cleanly; switching away from `.picture` handles crop cleanly; switching away from `.looks` ends style brushing, click-masking, and depth-mask picking cleanly.
- **`Sources/LuttyApp/TouchUpPanel.swift` (new) & `Sources/LuttyApp/PicturePanel.swift`:**
  - Create `TouchUpPanel` hosting `RetouchControls(workspace: workspace)` and `DepthEffectsControls(workspace: workspace)`.
  - Remove `RetouchControls` and `DepthEffectsControls` from `PicturePanel.swift` so `PicturePanel` is purely `Frame` (`Crop & Framing`, `Perspective & Lens`, `Stabilisation`).
  - Update `WorkspaceStage.swift`, `WorkspaceRetouch.swift`, `WorkspaceDepth.swift`, `PreviewOverlays.swift`, `WorkspaceShortcuts.swift` so Retouch and Depth Focus checks use `page == .touchUp` (while Depth Mask picking on Look stays `page == .looks`).
- **`Sources/LuttyApp/Workspace.swift`:**
  - Add `@Published var stylesDrilledMaskID: UUID? = nil` (clears automatically on `selection` change or leaving `.looks`).
  - Add `@Published var pendingOpenBrushPresets: Bool = false` (consumed by `StylesPanel` to jump straight to `+ Add Mask › Brush` presets from `TouchUp`).
  - Add helper `func openLookBrushPresets()` switching `page = .looks`, clearing `stylesDrilledMaskID = nil`, opening `"styles.library"`, and setting `pendingOpenBrushPresets = true`.
- **`Sources/LuttyApp/LuttySectionRegistry.swift` & `Scripts/test_section_inventory.py`:**
  - Move `picture.retouch`, `picture.retouch.brushDynamics`, `picture.retouch.sourceTransform`, `picture.depth`, `picture.depth.fineTune`, `picture.depth.bokeh` to scope `.page(.touchUp)`.
  - Set `startingSectionID` for `.page(.touchUp)` to `"picture.retouch"`, and keep `.page(.picture)` at `"picture.crop"` and `.page(.looks)` at `"styles.library"`.
  - Update `Scripts/test_section_inventory.py` `PREFIXES` with `"page.touchUp": ("picture.", "touchup.")`.
- **`Sources/LuttyApp/CanvasModeBar.swift`, `DepthFocusOverlay.swift`, `PreviewOverlays.swift`:**
  - Add `.maskSelect` and `.depthMaskPick` cases to `CanvasModeKind`.
  - Add optional inline micro-controls support on `CanvasModeBarModel` (e.g., `brushMicroControls` for `Paint | Erase`, brush size, overlay toggle) so active brush/retouch modes expose fast controls directly in the one top-center pill without adding a second bar!
  - Route `DepthFocusOverlay`'s focus-pick / depth-mask-pick / cinematic-focus pill through `CanvasModeBar` (`Workspace.canvasModeBarModel`) and remove the bespoke top-center pill from `DepthFocusOverlay.swift`.
  - Route click/object mask selection mode pill through `CanvasModeBar` (`Workspace.canvasModeBarModel`) with `Done (Esc)`.
- **`Scripts/ui-capture/lutty_ui.py`:**
  - Update any tour step that clicked `lutty.rail.picture` to click `lutty.rail.looks` + `lutty.section.touchup` / `lutty.section.picture` so headless UI capture tests the new `Styles` (`Look | TouchUp | Frame`) structure cleanly.

---

## 3. Compliance & Verification Gates

- **Glossary (`Scripts/check_glossary.py`):** en-GB only (`Colour`, `Centre`, `Stabilisation`, `Analyse`, `Equaliser`, `Normalise`); no retired phrases.
- **Theme literals (`Scripts/check_theme_literals.py --check`):** zero raw font sizes, hex/RGB colours, `NSColor`, or raw corner radii.
- **Icon-only (`Scripts/check_icon_only.py --check`):** all segments and buttons labelled.
- **Accessibility (`Scripts/check_accessibility.py --check`):** zero hard violations.
- **Section Inventory (`python3 Scripts/test_section_inventory.py --self-test`):** 0 errors.
- **Build & tests:**
  - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`
  - `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'SectionInventory|PaletteIndex|ProjectModelAndExport'`
