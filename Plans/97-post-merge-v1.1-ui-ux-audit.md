# Post-Merge UI/UX Audit & Unification Plan (v1.1.0)

Post-merge pass executed on `main` after merging Plans 90, 13, 50, 15, and 40 onto `v1.0.0-rc3` (`d8008ce`).

## Capture Environment Note

`Scripts/ui-capture/lutty_ui.py tour` and `lutty-cli ui screenshot --backend content` require an active macOS Aqua GUI session. This build host runs as user `remote` in a `Background` launchd domain (`OSLaunchdErrorDomain Code=125` / `E_SCREENSHOT`), so live visual capture cannot execute from this headless session. Live visual spot-checks of the staged `v1.1.0` bundle remain listed in `OPEN_ISSUES.md` for a GUI session.

This pass audits every post-merge inspector, overlay, timeline, tray, and static UI/UX invariant across the codebase and fixes all concrete code-level UI faults, theme violations, component mismatches, accessibility/tooltip gaps, and en-GB copy issues.

---

## Audit Findings & Action Plan

### Batch A — Post-Merge Inspector Faults, Overflow & Component Unification
1. **Eliminate hidden horizontal scroll in inspector (`SuggestedStylesRow.swift`)**: Replace `ScrollView(.horizontal, showsIndicators: false)` with the same adaptive `LazyVGrid` used by `StylesPanel`, move side-effect out of `init` into `.task(id:)`, and replace the ad-hoc leading-chevron disclosure + `"On-device"` badge with `LuttyDisclosure("Suggested for this shot", id: "styles.library.suggested", level: .group, defaultExpanded: true)` + `OnDeviceBadge`.
2. **Replace raw AppKit segmented `Picker`s breaking the dark theme (`FrameProcessingControls.swift`, `PictureAdjustmentControls.swift`)**: Convert all three `.pickerStyle(.segmented)` pickers to `LuttySegments` with concise non-truncating labels and per-choice `detail:` tooltips.
3. **Fix `HStack` overflow / clipping risks at 368–378 pt (`StyleLayerMaskRow.swift`, `FrameProcessingControls.swift`, `BatchPanel.swift`, `StyleBrushToolBlock.swift`)**: Convert non-wrapping multi-button `HStack` rows (`emptyState`, `videoDepthAnalysisRow`, `objectControls`, `videoTrackingActionRow`, `clickPromptsStrip`, slow-render warning actions, Motion preview/live controls, Batch selection row, Style Brush actions) to `LuttyFlowLayout(spacing: 6, rowSpacing: 6)` and replace `.menuStyle(.borderlessButton)` in `MotionFrameFXControls` with `LuttyTitleMenu`.
4. **Unify ad-hoc warnings, banners, checkboxes, sliders & tokens (`FrameProcessingControls.swift`, `PicturePanel.swift`, `EnhanceControl.swift`, `ExportPanel.swift`, `RetouchControls.swift`, `SmartMaskOverlay.swift`)**:
   - Replace hand-rolled warning `Label` blocks and custom accent cards with `LuttyBanner`.
   - Remove `.toggleStyle(.checkbox)` override in `EnhanceControl.swift` so Settings checkboxes inherit `LuttyToggleStyle`.
   - Use `LuttySlider` for `ExportPanel` Matte border and align `RetouchControls` `Overlay Opacity` with `LuttyInlineSliderRow`.
   - Replace hardcoded `.orange` / `.system(size: 11)` / `cornerRadius: 4` in `SmartMaskOverlay.swift` with `LuttyTheme.warning`, `LuttyTheme.captionFont`, `LuttyTheme.badgeCornerRadius`.
5. **Visual hierarchy, resets & UXP-9 disabled reasons**:
   - Flatten redundant 3rd-level `Advanced` disclosure in Export/Batch `Frame Processing` so the single `Quality` picker sits directly inside `Frame Processing` (retiring the unused `*.frameProcessing.advanced` section registry IDs).
   - Add missing per-section `.resetAction(...)` resets on Export/Batch `Frame Processing`, Retouch `Brush Dynamics`, and Smart Mask `Depth Range`.
   - Add UXP-9 disabled tooltips (`Correct Here…`, `Refine with Brush`, `Invert`/`Overlay`, `Find Similar`, `Start Retouching`, `Preview`/`Preview Flow`), depth-band chip details, Export/Batch privacy & object-mask tooltips, and fix duplicate `"Use Quick Subject"` fallback button in `.unsupported` model state.
   - Standardise en-GB copy (`"synthesises"`, `"neighbouring"`).

### Batch B — App-Wide Theme Literal Tokenisation (72 HARD → 0 HARD) & Shared View A11y
1. Add clean semantic tokens to `LuttyTheme.swift` (`emptyStateGlyphFont`, `microCornerRadius`, `miniGlyphFont`, `largeIconCompactFont`, `largeIconRegularFont`, `countdownFont`, `stageTimerFont`).
2. Replace all 72 `HARD` raw font sizes and corner radii across `Sources/LuttyApp/` (and allowlist genuine AppKit dock-tile drawing in `DockProgressReporter.swift` and 2 pt canvas minimap geometry in `WorkflowNodeCanvas.swift` in `Scripts/check_theme_literals.py`).
3. Fix icon-control tooltips, hit targets (`>= 22–24 pt` + `.contentShape(Rectangle())`), and interactive `.onTapGesture` accessibility actions across `MediaPanel`, `MediaSelector`, `CompositePanel`, `CompositeRegionsEditor`, `CompositeTimeline`, `RecordLayoutEditorCanvas`, `StreamPanel`, `WorkflowNodeCanvas`, `WorkflowNodeInspector`, `GenerationModelShelf`, `GenerationPanel`, and remove the dead `"Stabilized"` replacement shim in `AnalysisStatusViews.swift`.

### Batch C — Remaining Accessibility, Omitted Tooltip Details & Safe en-GB Glossary Pass
1. Add `.accessibilityLabel` / `.accessibilityAddTraits` / `.accessibilityAction` on interactive tap targets in `LuttyCanvasPrimitives`, `MultiPreview`, `SegmentSpeedPopover`.
2. Add missing `.optionTooltip` + `24×24` hit targets in `WorkflowConditionBuilder`, `LuttySettingsPanel`, and `RecordReview`, and supply concise en-GB `detail:` strings across all remaining `omitted-tooltip-detail` `LuttyIconButton` / `LuttySegments` sites (eliminating all 71 empty tooltip bodies).
3. Fix all 35 unasserted en-GB spelling and glossary slips across `LuttyApp` and `LuttyCore` (plus `PreviewTopStrip.swift` `"Revert Edits"`), and allowlist non-display CSS (`ShortcutCheatSheetExporter`), verbatim Apache 2.0 notice (`ModelNotices`), verbatim Adobe XMP names (`StylePresets`), and literal CLI option values (`StyleControlsAuto`, `ProductionExport`) in `Scripts/check_glossary.py`.

---

## Verification Gates
- `python3 Scripts/check_theme_literals.py --check` — **0 HARD**
- `python3 Scripts/check_accessibility.py --check` — **0 HARD**, minimal/zero actionable candidates
- `python3 Scripts/check_icon_only.py --check` — **0 HARD**
- `python3 Scripts/test_section_inventory.py --self-test` — **0 problems**
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` — **0 errors, 0 `Sources/` warnings**
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` — **100% pass**
- `LUTTY_PARITY_STRICT=1 Scripts/test_cli.py --jobs 4` — **57/57 pass** (`cli_parity` strict)
