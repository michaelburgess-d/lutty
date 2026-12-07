# Plan 130 — UI Design System Implementation Roadmap

**Status:** Implemented & verified headlessly (`Scripts/build.sh all`, `test_section_inventory.py --self-test`, targeted & fast test suites; live `lutty_ui.py` GUI capture requires an active desktop login session)  
**Scope:** `Sources/LuttyCore/`, `Sources/LuttyApp/` presentation layer, unit tests, visual capture & regression checks  
**Build & agent rules:** Strictly follows [`AGENTS.md`](../AGENTS.md) — shared `.build`, `LUTTY_NATIVE_DEBUG=1`, `--jobs 4`, module-batched edits, disjoint file ownership, zero `@State` (CLT-safe `@StateObject`), full preview/export/CLI/undo/Automation parity.

---

## 1. Non-Negotiable Engineering Invariants

1. **Zero behavioural regressions:** Every moved, restyled, or spatially redesigned control preserves its exact undo coalescing, Automation recording, CLI parity (`LUTTY_PARITY_STRICT=1`), accessibility identifiers (`lutty.*`), VoiceOver labels/values, and British English (`en-GB`) glossary wording.
2. **Preview & export pixel parity:** Changing `PictureAnchor` default from `.bottom` to `.center` updates `PreviewLayout.Regions.resolvedPictureAnchor` in `LuttyCore` so `Viewer`, overlays (`CropOverlay`, `RetouchCanvas`, `StyleBrushCanvas`, `SmartMaskOverlay`, `DepthFocusOverlay`, `SafeZoneOverlayView`, `CarouselSplitOverlay`), and `LuttyCLI view render` stay 100% synchronised from one source of truth.
3. **Scroll-wheel & precision control ergonomics:** Any new spatial adjustment control (Rotary Dial, Vertical Fader, Scrubber Pill, or Colour Wheel) must:
   - Never hijack vertical `ScrollView` scrolling accidentally (use deliberate hover-engage / modifier / click-drag or explicit opt-in scroll capture that plays cleanly with trackpad inertia).
   - Support fine-grain drag (`⌥` or `⇧` precision multiplier), double-click to reset to neutral, direct numeric entry on click/Return, keyboard arrow nudging, and VoiceOver `.accessibilityAdjustableAction`.
   - Coalesce continuous drags into a single undo transaction (`onEditingChanged(true/false)`), matching existing `PictureAdjustmentControls`.
4. **Accessibility contrast & Reduce Transparency / Differentiate Without Color:** Removing default wireframe borders must NEVER break high-contrast accessibility. Under `accessibilityDisplayShouldIncreaseContrast` or `accessibilityDifferentiateWithoutColor`, surfaces automatically step up subtle `1 pt` neutral strokes and explicit selection marks.
5. **CLT compatibility:** Zero SwiftUI `@State` macro usage; use `@StateObject` + `@MainActor private final class ...: ObservableObject`.

---

## 2. Sequenced Implementation Batches

Each batch compiles cleanly on its own (`Scripts/build.sh core` or `Scripts/build.sh all`) and leaves focused tests passing before the next batch begins.

### Batch A — Design Token, Surface, Disclosure, Banner & Focus Foundation
*Must land first; establishes the shared primitives consumed by Batches B–E.*

**Owned files:**
- `Sources/LuttyCore/Settings/SettingsRegistry.swift` (register `"neon"` as the default `appearance.theme` alongside `"nearBlack"` and `"graphite"`, plus dismissal persistence keys)
- `Sources/LuttyApp/LuttyTheme.swift`
- `Sources/LuttyApp/LuttyChromeKit.swift`
- `Sources/LuttyApp/EditorControls.swift`
- `Sources/LuttyApp/LuttyDisclosure.swift`
- `Sources/LuttyApp/StateBanners.swift`
- `Sources/LuttyApp/TabArtwork.swift` (focus ring suppression + pipe-free `LuttyWordSwitcher` + masthead artwork containment)
- `Sources/LuttyApp/LuttySettings.swift` (`LuttyAppearance.neon` default + dismissal persistence keys)

**Changes:**
1. **5-Tier Surface Ramp & Default Neon Theme (`SettingsRegistry.swift`, `LuttySettings.swift`, `LuttyTheme.swift`):** Define `canvas`, `chrome`, `panel` (`inspector`), `surface`, `elevated`, `pressed` for `.neon` (default), `.nearBlack`, and `.graphite`, plus the Neon accent palette (`#38C7FF` Electric Sky CTA, luminous per-tab accents, subtle active bloom only — zero wireframe borders).
2. **Replace Wireframe `LuttyOptionSurface` (`LuttyTheme.swift`, `EditorControls.swift`, `LuttyChromeKit.swift`):**
   - Unselected interactive surfaces use tonal `surface` fill (zero default `1 pt` outline) and lift to `elevated` on hover.
   - Selected surfaces use `elevated` fill + crisp subtle indicator (or per-tab pastel tint) instead of a `1.5 pt` glowing `#72A6FF` cage.
   - `LuttyButtonStyle(prominent: true)` renders a **solid `#72A6FF` fill** with dark `#08111F` high-contrast foreground (or semantic tint for Record/Live) so the single primary CTA per pane has unmistakable hierarchy.
   - Add a unified `LuttySplitButton` primitive so paired actions like `Auto Adjust ▾` render as one cohesive borderless tonal control rather than two separate bordered boxes.
3. **Calm Disclosures (`LuttyDisclosure.swift`):**
   - Remove unconditional full-width `1 pt` `divider` lines beneath every section title; use clean vertical spacing (`20 pt` between sections, `10 pt` inside) and optional soft tonal group containers.
4. **Dismissable Quiet Notices (`StateBanners.swift`):**
   - Restyle `LuttyBanner` as a quiet tonal card (`surface`) with a `2 pt` leading semantic bar (no full glowing outline).
   - Ensure informational and migration banners support first-class dismissal (`×`) wired to persistent dismissal keys in `LuttySettings`.
5. **Focus Ring Hygiene (`TabArtwork.swift`, `EditorControls.swift`, `LuttyChromeKit.swift`):**
   - Gate AppKit focus rings via `.focusEffectDisabled(!fullKeyboardAccess)` on custom-styled tabs/chips/buttons so mouse clicks never spawn double blue rings, while Full Keyboard Access renders one clean, unified focus indicator.
6. **Optical Icon Scale (`LuttyTheme.swift`):**
   - Define canonical `iconSmall` (`13 pt`), `iconMedium` (`15 pt`), `iconRail` (`18 pt`) font/symbol weight tokens (`.regular`/`.medium` uniform stroke).

---

### Batch B — Project Hub & Empty Media Stage Unification
*Depends on Batch A.*

**Owned files:**
- `Sources/LuttyApp/Project/ProjectHubView.swift`
- `Sources/LuttyApp/WorkspaceStage.swift`

**Changes:**
1. **Project Hub (`ProjectHubView.swift`):**
   - Make *"Legacy Composite Project"* migration banner a single-line quiet dismissable strip (`Import…` + `×`, persisted per composite ID in `LuttySettings`, with a quiet way to re-surface from `File › Import Legacy Composite…`).
   - Restyle the 4 `ProjectKind` cards as border-free tonal cards (`surface` → `elevated` when selected, subtle top/left accent bar in the kind's signature hue, clean muted uppercase micro-labels `FILES` / `1 REEL` / `1 VIDEO` / `ON AIR` replacing boxed pill badges).
   - Single solid primary CTA (`Start Photo & Video`) with quiet tonal secondary actions (`Add Media ▾`, `Load Examples`).
   - Replace hard divider above `Recent Projects` with generous vertical breathing room (`28 pt`).
2. **Empty Media Stage (`WorkspaceStage.swift`):**
   - Harmonise layout, spacing, header treatment, and button hierarchy with `ProjectHubView`: subtle project context pill (`Photo & Video · Untitled`), one clear solid primary CTA (`Open Folder…` or `Add Media…`), consistent quiet secondary actions (`Add Files…`, `Load Examples`, `Switch Project…`), and calm drag-and-drop prompt.

---

### Batch C — Preview Centering, Quiet Transport, Visible Revert & Unified Icons
*Depends on Batch A. Touches `LuttyCore` (`PreviewLayout.swift`) first so core compiles cleanly before `LuttyApp`.*

**Owned files:**
- `Sources/LuttyCore/PreviewLayout.swift` (+ unit tests in `Tests/LuttyCoreTests/`)
- `Sources/LuttyApp/PreviewOverlays.swift`
- `Sources/LuttyApp/PreviewTopStrip.swift`
- `Sources/LuttyApp/TransportView.swift`
- `Sources/LuttyApp/WorkspaceTray.swift`
- `Sources/LuttyApp/MediaSelector.swift`
- `Sources/LuttyApp/PreviewTray.swift`
- `Sources/LuttyApp/Timeline/NLETimelineView.swift` & `NLEVideoLaneView.swift`

**Changes:**
1. **Centred Preview Viewport (`PreviewLayout.swift`):**
   - Update `PreviewLayout.Regions.resolvedPictureAnchor` to return `.center` (removing the `.bottom` slam against the transport bar).
   - Update `PreviewLayoutTests` and verify all canvas overlays (`Crop`, `Text`, `Brush`, `Retouch`, `SmartMask`, `SafeZone`, `CLI view render`) align pixel-for-pixel at `.center`.
2. **Quiet Viewer Zoom Control (`PreviewOverlays.swift`):**
   - Replace `"100% (actual pixels)"` glowing blue box with concise monospaced readout (`Fit`, `100%`, `200%`), keeping `"100% (actual pixels) — Double-click to Fit"` in tooltip and accessibility value.
   - Style active zoomed state with a quiet neutral tonal pill (`elevated`) and primary text — never blue glowing border.
3. **Pipe-Free Top Strip & Visible `Revert` Action (`PreviewTopStrip.swift`):**
   - Remove all `PreviewTopStripDivider` vertical `|` bars; group controls cleanly with `16 pt` inter-group spacing vs `4 pt` intra-group spacing.
   - Replace the hidden faint `↺` icon with a legible labelled **`Revert`** button beside `Enhance ▾` (with subtle dot/edit count badge when edits exist, warm muted hover tint, unmistakable even at rest).
4. **Unified Optical Icon Grid (`TransportView.swift`, `WorkspaceTray.swift`, `NLETimelineView.swift`, `MediaSelector.swift`, `PreviewTray.swift`):**
   - Normalise transport/timeline rail icons to `13 pt` uniform stroke weight; replace raw `Aa` with stroke-matched `textformat`.
   - Normalise `MediaSelector` left-rail icons (`Strip`, `Grid`, `Filter`) to `15 pt` uniform stroke weight (eliminating the oversized thick icons).
   - Give `PreviewTray` toggles distinct semantic icons at **all** widths (`sidebar.right` for `Inspector`, `film` for `Timeline`, `photo.stack` for `Media`), retiring the triple-`eye` icon.
5. **Dismissable Timeline Hint (`WorkspaceTray.swift`, `NLEVideoLaneView.swift`):**
   - Make `"Drag the ends to trim · Split (B) to cut · drag a cut to move it"` a compact, dismissable (`×`) hint persisted via `LuttySettings` (or automatically dismissed after first trim/split) so it never permanently covers thumbnails.

---

### Batch D — Spatial Adjustments Controls & Clean Export / Inspector Chrome
*Depends on Batch A and owner's chosen Adjustments concept from Plan 129 Plate 04.*

**Owned files:**
- `Sources/LuttyApp/LuttySpatialControls.swift` *(new reusable control component(s): approved Rotary Dial / Vertical Fader / Scrubber Pill / Colour Wheel primitives with scroll-wheel, drag, double-click reset, numeric input, and VoiceOver support)*
- `Sources/LuttyApp/PictureAdjustmentControls.swift`
- `Sources/LuttyApp/TonalRGBControls.swift`
- `Sources/LuttyApp/StylesPanel.swift`
- `Sources/LuttyApp/PrimaryActionHeader.swift`
- `Sources/LuttyApp/Project/ReelExportView.swift`
- `Sources/LuttyApp/ExportPanel.swift`
- `Sources/LuttyApp/WorkspacePane.swift`

**Changes:**
1. **Horizontal-First Adjustments — Concept C (`LuttySpatialControls.swift`, `PictureAdjustmentControls.swift`, `TonalRGBControls.swift`):**
   - Implement **2-Column Tactile Scrubber Pills** (`LuttyScrubberPill`) for Light (6), Colour (4), and Detail (3–4) with horizontal click-drag, `⌥`/`⇧` fine precision, deliberate hovered scroll-wheel nudging, double-click reset, keyboard arrows, VoiceOver adjustable actions, and coalesced Undo.
   - Implement an interactive **2D RGB Colour Balance Wheel** (`LuttyColourWheel`) inside `TonalRGBControls` with quiet recessed range tabs (`All · Shadows · Midtones · Highlights`), draggable puck, live scrubbable R/G/B percentage readouts, and inline reset.
   - Clean up `StylesPanel` action bar: unified borderless `Auto Adjust ▾` split pill + quiet `Match to…` tonal button, removing the surrounding horizontal divider rules.
2. **Clean Masthead & Export Reel Header (`WorkspacePane.swift`, `PrimaryActionHeader.swift`, `ReelExportView.swift`, `ExportPanel.swift`):**
   - Fix `WorkspacePane` masthead so `Collapse All` sits cleanly inline with the title with zero cropped `TabArtwork` collision and no overhanging hairline bar.
   - Restyle `PrimaryActionHeader` with solid primary CTA + quiet tonal trailing actions + structured **2-line output summary surface** (Filename + destination path on line 1; cleanly spaced monospaced spec tokens on line 2).
   - Remove duplicated format metadata from `Reel Format` disclosure header when already displayed in the summary card above.

---

### Batch E — Single-Row Settings Navigation & Visual Regression Verification
*Depends on Batch A and owner's chosen Settings tab style from Plan 129 Plate 05.*

**Owned files:**
- `Sources/LuttyApp/LuttySettingsPanel.swift`
- `Sources/LuttyApp/TabArtwork.swift`
- `Tests/` (updated layout, settings label, and accessibility tests)
- Docs: `DESIGN-GUIDE.md`, `DESIGN.md`, `Plans/README.md`

**Changes:**
1. **Zero-Overflow Single-Row Settings Switcher (`LuttySettingsPanel.swift`):**
   - Rename compact visible tab labels to `Interface`, `Edit`, `Models`, `AI`, `Privacy`, `Keys` while keeping full glossary names (`Editing`, `On-Device Models`, `Cloud AI`, `Shortcuts`) for VoiceOver, Settings search, Command Palette, and tooltips.
   - Render using locked **Option 1 — Quiet Segmented Track** (`canvas` recessed pill track + `elevated` active pill) guaranteed to fit `368 pt` width without wrapping or focus rings.
   - Expose the `Neon · Near Black · Graphite` Theme picker in `Settings › Interface`.
2. **Build, Test & Visual Verification Gate:**
   - Run `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh core` → `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`.
   - Run targeted tests: `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh all --filter 'PreviewLayoutTests|SettingsRegistryTests|PictureControlsTests'`, followed by coordinator `Scripts/test.sh fast`.
   - Capture live before/after visual verification of every modified surface (Project Hub, Empty Stage, Preview + Timeline, Styles Adjustments, Export Reel, Settings) using `Scripts/ui-capture/lutty_ui.py` and visually audit every screenshot against `DESIGN-GUIDE.md`.

---

## 3. Risks & Mitigations

| Risk | Mitigation |
|---|---|
| Scroll-wheel on dials/faders/scrubbers conflicts with Inspector vertical `ScrollView` | Require brief hover settle or explicit pointer-over-control intercept only when pointer is stationary inside dial/pill bounds (or horizontal/scroll-wheel lock with clean pass-through during momentum scroll), tested live on macOS trackpad & mouse wheel. |
| Removing borders lowers legibility on uncalibrated displays or Graphite theme | Verify WCAG AA contrast on both `.nearBlack` and `.graphite` palettes, plus automatic `1 pt` subtle border elevation when macOS `Increase Contrast` or `Differentiate Without Color` is enabled. |
| `PictureAnchor.center` shifts interactive overlays (`Crop`, `Text`, `Brush`, `Retouch`) | All overlays already consume `workspace.pictureAnchor` via `PictureFit` in `LuttyCore`; add explicit unit tests for `.center` projection across `Viewer`, `TextOverlayHitTest`, and `CLI view render`. |
| Changing visible Settings labels breaks tests/palette/CLI | Keep `SettingsSection.identifierKey` (`lutty.settings.section.*`), `.title` glossary strings, and CLI keys unchanged; only shorten display `.word`. |
