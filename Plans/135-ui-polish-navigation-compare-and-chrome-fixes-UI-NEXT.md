# Plan 135 · UI Fixes: Export Feedback, Navigation Chrome, Section-Scoped Compare, Alignment, Cloud AI Sub-Tabs & Menu Bar Popover

- **Status:** Implemented & verified (8 Dec 2026)
- **Depends on:** Plan 127 (`Cloud AI`), Plan 128 (`Activity` & `Settings`), Plan 130 (`UI Design System` & `LuttyWatermarkWordmark`)
- **Primary scope:** `LuttyApp` (plus `SettingsRegistry` in `LuttyCore` for `export.revealInFinderAfterExport`)
- **Workstreams:** 4 parallel non-overlapping slices + single coordinated build, test, merge & `~/Shared` release

---

## 1. Goals & Owner Checklist

Every item below maps 1-to-1 to the owner's 8 Dec 2026 UI feedback:

| # | Area | Requirement | Workstream |
|---|---|---|---|
| 1 | **Export completion** | Open Finder at the export location when export finishes (guarded against headless/test runs, configurable via `export.revealInFinderAfterExport`, default `true`) and show prominent, clear success feedback (dismissible Export Complete toast/HUD banner with checkmark, filename/count summary, `Show in Finder` button, plus status bar notice). | WS 4 (+ mount in WS 2) |
| 2 | **Status bar swap** | Swap LHS and RHS parts of the bottom status bar so `PreviewTray` (`Inspector / Timeline / Media`, `Undo / Redo`, `Reset UI`, `Activity`, `History`) sits underneath the Navigation Rail + Inspector side, and `InfoTray` (filename, update/status/tip, `(i)`) sits underneath the Preview stage (respecting `regions.side` left/right). | WS 2 |
| 3 | **Compare button icon & full original** | Replace the global `Compare` eye icon with a clear before/after split icon (`rectangle.split.2x1` / `rectangle.lefthalf.filled`), and ensure global `Compare` (`normalized`) truly bypasses **all** visual edits (looks, style layers, adjustments, auto-adjust, shot match, retouch, depth, video FX, clip motion, stabilisation, motion blur, TNR, text overlays). | WS 2 (icon) + WS 3 (pipeline) |
| 4 | **Section-scoped Before/After** | Add a compact before/after toggle button right next to the unfold chevron on collapsible effect sections across main editing tabs (`Styles › Look`, `Styles › TouchUp`, `Styles › Frame`, `Video › Effects`, `Video › Audio`, `Text`) that bypasses **only** that section's effects (with an active highlight + subtle stage badge `"Before: <Section>"` + `Esc` / file-switch reset). | WS 3 |
| 5 | **Default zoom: Fit to Actual Size** | Make **Fit to Actual Size** (`min(1.0, actualPixelsZoomFactor)` — renders at crisp 100% actual pixels when the image fits in the Retina viewport without upscaling, and fits inside the viewport when larger) the default zoom level on open/fit, staying dynamically synced as viewport/source size settles until user explicitly zooms. Allow pinch/scroll down to `min(1.0, actualPixelsZoomFactor)`. | WS 2 (+ clamp in WS 3) |
| 6 | **Top tray Guides & Multi-Preview** | Move the `Single | Multi` arrangement toggle, `Guides` HUD (`StageGuidesHUDControl`), and `MultiPreviewPaging` from the bottom preview bar up into `StagePreviewTopStrip`, positioned right next to `Expand Preview`. | WS 2 |
| 7 | **Scrollable Video Speed** | Make the video speed control area (both `SegmentSpeedPopover` and `InlineShotSpeedEditor` in `Video › Edit`) scrollable with mouse wheel / trackpad to increase/decrease speed smoothly with debounced commit. | WS 4 |
| 8 | **TouchUp `"Use AI"` section** | Convert the unwrapped `"Cloud Edit"` card in `Styles › TouchUp` into a collapsible `LuttyDisclosure("Use AI", id: "picture.useAI", ...)` registered in `LuttySectionRegistry`. | WS 4 |
| 9 | **Cloud AI `Generate \| Edit` sub-tabs** | Replace Cloud AI's in-panel 3-way `Image | Video | Cloud Edit` segmented control with the standard masthead sub-tab switcher (`Generate | Edit`, matching `Video`'s `Edit | Effects | Audio`), where `Generate` contains collapsible `Video` and `Image` sections and `Edit` contains the Cloud Edit composer. | WS 1 (masthead) + WS 4 (panel & model) |
| 10 | **Play / NLE / Media Selector icon alignment** | Align the Play/Transport button column, NLE Timeline tool rail (`zoom -/+`, `scissors/trash`, `speed/freeze`, `sparkles/Aa`, `mute`), and Media Selector edge icon column (`strip`, `grid`, `filter`) to one shared leading rail geometry (`leading = 8 pt`, column width `58 pt`, center `x = 37 pt`, spacing `6 pt`, content start `x = 72 pt`). | WS 2 |
| 11 | **Bottom-RHS Tab Title & Logo watermark** | On every tab, in the same bottom footer row as `LuttyWatermarkWordmark` (LHS), render a matching `TabWatermarkBadge` on the RHS displaying the rail tab's icon and title (e.g. `Styles`, `Video`, `Cloud AI`) in a comparable font size, tinted in the tab's icon colour, with matching quiet watermark rest state and hover glow + travelling sheen + twinkling sparkles (respecting Reduce Motion). | WS 1 |
| 12 | **Sub-tab underline matches tab icon colour** | Tint every tab's active sub-tab underline (in `LuttyWordSwitcher` / `LuttySwitcherWord` and `SettingsSectionSegmentedTrack`) with that rail tab's icon colour (e.g. purple on `Styles`, coral-tangerine on `Video`, green on `Batch`, red on `Cloud AI`, silver on `Settings`). | WS 1 |
| 13 | **Updated Tab Colour Palette** | Change `Video` away from blue to **vibrant coral-tangerine** (`0xFF784F` Neon / `0xD4826A` Default); give `Batch` (+ `Workflows`) **emerald green** (`0x42E68A` / `0x72BA8C`); give `Cloud AI` **crimson red** (`0xFF4C5B` / `0xD96C72`); change `Settings` to **cool silver/grey** (`0xB8C2CC` / `0x9CA4AE`). Keep `Styles` sub-pages (`.touchUp`, `.picture`) unified under `Styles`'s purple (`0xCC7AFF` / `0xB599DB`). | WS 1 |
| 14 | **Remove stray `"Adjustments"` header** | Remove the lone blue underlined `EditsSummaryLine` mounted directly below `LuttyPaneMasthead` on editing tabs in `WorkspacePane.swift` (keep `EditsSummaryLine` itself for `ExportPanel`'s `"Exports this file with:"` line). | WS 1 |
| 15 | **Unified inspector-width-driven masthead font sizing** | Replace per-tab `ViewThatFits` masthead sizing with a single deterministic `LuttyTheme.mastheadMetrics(forInspectorWidth:)` function passed `inspectorWidth` from `WorkspaceInspectorHost` so all tabs (multi-tab and single-title) share identical header typography at any inspector width and scale smoothly together when the inspector divider is dragged. | WS 1 |
| 16 | **Icons on every sub-tab title** | Add `systemImage: String?` to `LuttyWord<Value>` and render a matching leading SF Symbol on every sub-tab title across all tabs (`Look`, `TouchUp`, `Frame`, `Edit`, `Effects`, `Audio`, `Media`, `Cull`, `Capture`, `Stream`, `Unify`/`Reel`, `Composite`, `Batch`, `Workflows`, `Generate`, `Edit`, `Files`, `Carousel`, `Sets`, `Help`, `Updates`, plus Settings sub-tabs). | WS 1 |

---

## 2. Shared Cross-Workstream API Contracts

To allow all four workstreams to edit in parallel cleanly with zero merge conflicts:

1. **Cloud AI Section (`WS 1` ↔ `WS 4`)**:
   - Defined in `Sources/LuttyApp/GenerationWorkspace.swift` (`WS 4`):
     ```swift
     enum CloudAISection: String, CaseIterable, Hashable {
         case generate
         case edit
     }
     ```
   - On `GenerationWorkspace`:
     - `@Published var section: CloudAISection = .generate`
     - `func selectSection(_ next: CloudAISection)` — switches between `.generate` (activating `draft(mode)`) and `.edit` (activating `cleanupDraft`).
   - `openCleanup(...)` sets `section = .edit`; `selectMode(...)` sets `section = .generate`.
   - `LuttyPaneMasthead` (`TabArtwork.swift`, `WS 1`) binds the `.generation` masthead `LuttyWordSwitcher` to `workspace.generation.section` / `workspace.generation.selectSection(...)`.

2. **Section-Scoped Compare (`WS 3` self-contained)**:
   - Defined in new `Sources/LuttyApp/SectionCompare.swift`:
     - `enum SectionCompareScope: String, CaseIterable, Hashable, Sendable` with `.displayTitle: String`.
     - Cases: `.stylesLibrary`, `.adjustments`, `.localMasks`, `.inputProfile`, `.retouch`, `.depthEffects`, `.crop`, `.perspective`, `.videoFX`, `.clipMotion`, `.stabilisation`, `.frameProcessing`, `.audioLoudness`, `.audioCleanup`, `.audioEqualizer`, `.textLayers`.
     - `struct SectionCompareBadge: View` — subtle dismissible stage pill shown when `workspace.activeSectionCompare != nil`.
   - On `Workspace` (`Sources/LuttyApp/Workspace.swift`, owned by `WS 3`):
     - `@Published var activeSectionCompare: SectionCompareScope? = nil`
     - `func toggleSectionCompare(_ scope: SectionCompareScope)`
     - `func clearSectionCompare()`
     - Cleared automatically on selection change, global `compareMode` activation, or `Esc`.
   - On `LuttyDisclosure` (`Sources/LuttyApp/LuttyDisclosure.swift`, owned by `WS 3`):
     - `.compareAction(active: Bool, disabled: Bool = false, help: String, onToggle: @escaping () -> Void)` placing a compact before/after icon button (`rectangle.lefthalf.filled` / `rectangle.split.2x1`) immediately next to the unfold chevron whenever `!disabled`.

3. **Export Success Notice (`WS 4` ↔ `WS 2` mount)**:
   - Defined in new `Sources/LuttyApp/ExportSuccessBanner.swift` (`WS 4`):
     - `struct ExportSuccessNotice: Identifiable` (`id`, `title`, `detail`, `outputs: [URL]`)
     - `@MainActor final class ExportSuccessCenter: ObservableObject` with `static let shared = ExportSuccessCenter()`, `@Published private(set) var current: ExportSuccessNotice?`, `func show(outputs: [URL], summary: String?)`, `func dismiss()`.
     - `struct ExportSuccessBanner: View` observing `ExportSuccessCenter.shared` — calm floating card with green `checkmark.circle.fill`, summary text, `"Show in Finder"` button, and dismiss `×` button.
   - Mounted as a single `.overlay(alignment: .bottom) { ExportSuccessBanner() }` in `WorkspaceView.swift` (`WS 2`).

4. **Default Zoom Fit-to-Actual (`WS 2` ↔ `WS 3` pinch clamp)**:
   - `enum ViewerZoomMode: String, Equatable, Sendable { case fitToActual, fit, actualPixels, custom }` stored on `ViewportZoomStore` (`Sources/LuttyApp/WorkspaceStores.swift`, `WS 2`), defaulting to `.fitToActual`.
   - Helper `workspace.fitToActualZoomFactor: Double` (`min(1.0, actualPixelsZoomFactor ?? 1.0)`) and `workspace.minimumInteractiveZoom: Double` (`min(1.0, actualPixelsZoomFactor ?? 1.0)`).
   - `Viewer.swift` (`WS 3`) uses `workspace.minimumInteractiveZoom` as the lower clamp for pinch/scroll zoom and calls `workspace.syncDefaultZoomIfNeeded()` when `viewportSize` changes.

---

## 3. Workstream File Ownership (Zero Overlap)

- **WS 1 (Theme, Mastheads, Sub-Tab Icons, Shared Font Scaling, Watermark Badge, Remove Stray Adjustments):**
  - `Sources/LuttyApp/LuttyTheme.swift`
  - `Sources/LuttyApp/TabArtwork.swift`
  - `Sources/LuttyApp/WorkspacePane.swift`
  - `Sources/LuttyApp/LuttySettingsPanel.swift`
- **WS 2 (Status Bar Swap, NLE/Play/Media Alignment, Default Zoom Fit-to-Actual, Top Tray Guides/Multi, Compare Icon):**
  - `Sources/LuttyApp/WorkspaceView.swift`
  - `Sources/LuttyApp/PreviewTray.swift`
  - `Sources/LuttyApp/TransportView.swift`
  - `Sources/LuttyApp/WorkspaceTray.swift`
  - `Sources/LuttyApp/MediaSelector.swift`
  - `Sources/LuttyApp/PreviewTopStrip.swift`
  - `Sources/LuttyApp/PreviewOverlays.swift`
  - `Sources/LuttyApp/WorkspaceStores.swift`
  - `Sources/LuttyApp/WorkspaceLoading.swift`
  - `Sources/LuttyApp/WorkspaceShortcuts.swift`
- **WS 3 (Section-Scoped Before/After Pipeline, Full Global Compare, Disclosure Compare Button, Section Wiring):**
  - `Sources/LuttyApp/SectionCompare.swift` (new)
  - `Sources/LuttyApp/LuttyDisclosure.swift`
  - `Sources/LuttyApp/Workspace.swift`
  - `Sources/LuttyApp/WorkspaceStage.swift`
  - `Sources/LuttyApp/Viewer.swift`
  - `Sources/LuttyApp/MultiPreviewPlayback.swift`
  - `Sources/LuttyApp/WorkspacePlayback.swift`
  - `Sources/LuttyApp/StylesPanel.swift`
  - `Sources/LuttyApp/LookLocalMasksSection.swift`
  - `Sources/LuttyApp/RetouchControls.swift`
  - `Sources/LuttyApp/DepthEffectsControls.swift`
  - `Sources/LuttyApp/PicturePanel.swift`
  - `Sources/LuttyApp/VideoEffectsPanel.swift`
  - `Sources/LuttyApp/StabilisationControls.swift`
  - `Sources/LuttyApp/AudioPanel.swift`
  - `Sources/LuttyApp/TextPanel.swift`
- **WS 4 (Export Open Finder + Success Feedback, Scrollable Video Speed, TouchUp `"Use AI"`, Cloud AI `Generate | Edit`):**
  - `Sources/LuttyApp/ExportSuccessBanner.swift` (new)
  - `Sources/LuttyApp/WorkspaceExport.swift`
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift`
  - `Sources/LuttyApp/LuttySettings.swift`
  - `Sources/LuttyApp/SettingsEditingAndAISections.swift`
  - `Sources/LuttyApp/SegmentSpeedPopover.swift`
  - `Sources/LuttyApp/VideoEditPanel.swift`
  - `Sources/LuttyApp/TouchUpPanel.swift`
  - `Sources/LuttyApp/GenerationWorkspace.swift`
  - `Sources/LuttyApp/GenerationPanel.swift`
  - `Sources/LuttyApp/LuttySectionRegistry.swift`

---

## 4. Workstream 5 · Lutty-Styled macOS Menu Bar Companion Popover & Stream Deck

Added 8 Dec 2026 on top of Plan 118 (`Sources/LuttyApp/MenuBar/`):

- **Calligraphic `"L"` Status Bar Icon (`MenuBarLogoIcon.swift`)**: Render the exact looped calligraphic `"L"` Bezier path from `Sources/LuttyApp/Resources/LuttyWordmark.svg` as a crisp `@2x`/`@3x` template `NSImage` for the macOS menu bar button (with recording red badge, On Air indicator, and active-job progress styling).
- **App-Styled Popover (`MenuBarPopoverView.swift`, `MenuBarCompanion.swift`, `MenuBarDropTargetView.swift`)**: Replace the native `NSMenu` on left-click with a Lutty-themed `NSPopover` (`sharingType = .none`, tonal Neon/Obsidian/Graphite surfaces, revised concise labels, right-click minimal utility menu).
- **Drop-In Media Target**: Prominent drag-and-drop card inside the popover (`"Drop photo or video here"` — adds to the active project or creates a new Photo & Video project if none is active, plus browse & `"Paste & Enhance"` clipboard shortcut), alongside status-icon drag-drop.
- **Collapsible Live Mini-Preview**: Expandable/collapsible 16:9 live preview of the app's stage (`Viewer(workspace:, cleanExternalOutput: true)` or `LiveCompositorSurfaceView` when On Air) with Play/Pause, Enhance, Grab Frame, and **Quick Export & Share** (runs quick export and opens macOS `NSSharingServicePicker` anchored to the button).
- **Stream Deck Panel**: Tactile rounded deck keys for live controls (`Record / Stop`, `On Air`, `Mic Mute`, `Mark`, `Desktop`, `All Sources`, `Window`, `Pointer Guard` / `Redo Here` / `Record Too`, with a single clean permission-grant banner instead of repeated disabled strings) plus visual schematic **Live Layout Template** keys (`Presenter`, `Side by Side`, `Screen`, `PiP`, `Camera`, `Cam + Panel`, `Two Up`, `Thumb`, `Title`) that switch layouts live on the fly via `stream.selectLayout(id:)` / `composite.switchLayout(id:)`.
- **Projects & Activity Footer**: Compact live Activity/Recent Exports row, Recent Projects, New Project pills, Open Lutty, and Menu Bar Settings.

---

## 5. Verification & Release Checklist

- [ ] `Scripts/check_theme_literals.py --check` reports 0 hard violations.
- [ ] `Scripts/test_section_inventory.py` passes with updated `TouchUp` (`picture.useAI`) and `Cloud AI` (`generation.video`, `generation.image`) disclosures.
- [ ] `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` succeeds with 0 errors.
- [ ] `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` passes (including new/updated tests for SettingsRegistry, section compare, zoom fit-to-actual, and masthead metrics).
- [ ] Merge `plan-131-ui-fixes` onto `main`, verify clean tree, and build + publish release bundle to `~/Shared/lutty`.
