# Plan 100 — Wave 6: Visual Hierarchy, De-Clutter & Component Consistency

**Source:** Synthesis of 5 independent full-codebase audits (`Audit-1` through `Audit-5`, 145 findings: `A1-01..25`, `A2-01..32`, `A3-01..25`, `A4-01..32`, `A5-01..31`) plus live owner review & screenshots of Release `0.11.0 (409)`:
> *"many of the panels are still dense and overwhelming -- and adding help icons everywhere just adds more visual clutter with no payoff"*
> *"all tab sections to start collapsed, except perhaps for a first area per tab, which should be a really clear simple obvious starting point (which should be collapsible anyway)"*
> *"move 'Load examples' to next to 'Open folder' in the main preview area — there's an 'add media' button bizarrely at the bottom only in one place — move that to the top tray"*
> *"I don't like all the tiny buttons in the play/timeline area — it all has the feeling of 'insider knowledge you need to remember' ... equally I don't want visual overwhelm of borders, text, buttons everywhere"*
> *"consider 'edit crop' — huge amount there! we want these features but we want the ordinary workflow of any given thing to be simple, obvious, quick, intuitive"*
> *"it's hard to see the subheadings — change their colour to the 'tab colour' so e.g. 'Retouch' is the same colour as the 'Picture' tab icon"*
> *"[Record Capture] is an overwhelming mess"*

### Non-Negotiable Owner Mandates Added to Wave 6
1. **Tab-coloured section subheadings (`@Environment(\.luttySectionTint)`):** Every `.section` disclosure title (and optional icon) uses the active tab's rail icon accent colour (injected by `WorkspacePane` from `LuttyTheme.tabAccent(for: page)`), making subheadings instantly scannable without extra borders.
2. **At most ONE simple, obvious, collapsible starting section per tab:** Never open 2 sections on first visit (fix Record, Unify, Help); all other sections start collapsed.
3. **`Load Examples` next to `Open Folder` in `WorkspaceStage.emptyStage`:** Directly beside `Open Folder` in the main preview empty area (when bundled examples exist and aren't loaded yet).
4. **`Add Media` moved from bottom status toggle (`WorkspaceView.swift`) to top preview tray (`PreviewTopStrip.swift`):** Bottom `Media` toggle stays a clean panel-visibility toggle (quiet/disabled when no folder is open); top tray offers a clear `Add Media` button/menu (`Open Folder…` / `Add Media Files…`).
5. **Calm, self-evident Play & Timeline area:** Replace the 9-cell 25×18 cryptic icon wall on the LHS timeline rail with a clean spacious rail (only the 2–3 self-evident essentials at ≥26×24, with Split / Ripple / Freeze / Speed / Fit neatly grouped into one clear `Edit ▾` menu + segment context menu); replace the cryptic 76 pt dotted speed rail in `TransportView` with a clean labelled `1×` speed menu.
6. **Simple ordinary workflows first:**
   - **Crop & Framing (`PicturePanel.swift`):** Level 1 = `Edit Crop` + `Auto Frame` + 5 quick `Destinations` pills + `Rotate / Flip` + `Straighten`. Tuck the 14-tile `All Aspect Ratios` grid + `Swap` + `Custom` + `Saved Crops` and `Crop Scale` + `Guides` into collapsed `.group` disclosures (`"More Ratios & Saved Crops"`, `"Scale & Guides"`), auto-revealing when non-default or jumped to.
   - **Record › Capture (`RecordPanel.swift`):** Pinned `PrimaryActionHeader` (`Record` button + 1 concise status/consequence line or 1 clickable blocker link). Delete the giant bordered `Permissions needed` box, `While recording` disclosure, `Show Cue Keys` box, and privacy `?` button from the header; delete redundant `Next / Size / Disk` value rows from the `Record` section; never open both `Record` and `Permissions` together.

**Scope & Invariants:** Presentation-layer overhaul in `Sources/LuttyApp/`.
- **Zero `@State`** anywhere in `Sources/LuttyApp/` (CLT lacks `SwiftUIMacros`; use `@StateObject` + `@MainActor private final class ...: ObservableObject` or `LuttySettings` section state).
- **Zero regressions** to undo coalescing, Automation recording, preview/export pixel parity, CLI parity (`LUTTY_PARITY_STRICT=1`), British English glossary (`en-GB`), or `Scripts/test_section_inventory.py --self-test` (all 9 seed strings preserved).
- Every moved control keeps its existing action closure, binding, accessibility identifier, and tutorial/palette reveal path.

---

## Batch 6.1 — Foundation, Tokens, Disclosures, Resets & Shared Component Kit

Executed first and compiled cleanly before Batch 6.2 fans out across all 5 disjoint surface tracks.

### Owned Files (Batch 6.1)
- `Sources/LuttyApp/LuttySettings.swift` (`LuttyTheme` tokens)
- `Sources/LuttyApp/LuttyDisclosure.swift`
- `Sources/LuttyApp/SliderReset.swift`
- `Sources/LuttyApp/EditorControls.swift`
- `Sources/LuttyApp/StateBanners.swift`
- `Sources/LuttyApp/PrimaryActionHeader.swift`
- `Sources/LuttyApp/OptionTooltip.swift`
- `Sources/LuttyApp/LargeIconButton.swift`
- `Sources/LuttyApp/LuttyFlowLayout.swift`
- `Sources/LuttyApp/UndoNoticeBanner.swift`
- `Sources/LuttyApp/LuttyCanvasPrimitives.swift` *(new: `LuttyResizeHandles` + `CGSize.aspectFit(in:)`)*
- `Sources/LuttyApp/LuttySectionRegistry.swift` *(starting sections + all Batch 6.2 `.group` registrations)*

### Deliverables (Batch 6.1)
1. **Remove `?` Help Icon Clutter Everywhere (`A1-01`, `A3-02`, `A4-02`, `A5-01`):**
   - Remove `defaultHelpTopic(for:)` auto-derivation from `LuttyDisclosure.swift` completely, and stop rendering `LuttyDisclosureHelpButton` in disclosure headers (keep `helpTopic` init/modifier as a no-op compatibility hook so call sites never break, or strip explicit `.helpTopic(...)` calls cleanly). Help stays discoverable via Help tab, ⌘K Command Palette, Help menu, and `.optionTooltip()` on hover.
2. **Eliminate Always-On Ghost `↺` Reset Columns (`A1-03`, `A3-01`, `A5-06`):**
   - Introduce one unified `LuttyResetButton` used by `LuttyDisclosure` section/group reset, `SliderReset` (`sliderReset`), and `LuttySettingResetButton` (`EditorControls.swift`).
   - Render `↺` **only when enabled / overridden** (at defaults, reserve quiet clear space on sliders/settings so labels do not jump, or omit cleanly on disclosure headers — ZERO dimmed 28% ghost glyphs at rest!). Keep reset accessible via double-click / context menu / VoiceOver action.
   - In `LuttySettingRow` (`EditorControls.swift`), remove the redundant 6 pt overridden dot when `↺` is already shown, and move flag badges into `.optionTooltip()` detail so every Settings row breathes.
3. **Calm `LuttyDisclosure` Hierarchy (`A1-02`, `A1-05`, `A1-08`, `A1-16`):**
   - Trailing chevron on **both** `.section` and `.group` (no leading-chevron zigzag). Differentiate `.group` via `secondaryFont.weight(.semibold)` in `LuttyTheme.secondary`, no horizontal divider rule, and tighter top/content spacing (`8`/`6`).
   - Give disclosure `title` `.layoutPriority(1)` so `detail` truncates first instead of truncating the section title.
   - Quiet collapsed headers: only render `accessory` when expanded (or keep `busy` spinner cleanly) so collapsed stacks read as calm scannable titles + concise details.
   - Use `LuttyTheme.sectionSpacing` (`20`), `LuttyTheme.controlSpacing` (`12`), `LuttyTheme.rowSpacing` (`8`).
4. **Strengthen `LuttyTheme` Type Scale, Spacing & Semantic Tokens (`A1-04`, `A1-05`, `A1-20`, `A3-24`, `A4-28`, `A5-30`):**
   - `sectionFont`: **17 pt semibold** (clears 13 pt labels visually instead of 16 vs 15).
   - Add `microFont` (`10 pt`, for timeline rails/rulers/tiny badges), `panelCornerRadius: CGFloat = 12`, `groupIndent: CGFloat = 12`, `disabledOpacity: Double = 0.45`, `sectionSpacing: CGFloat = 20`.
   - Add muted semantic colour tokens: `LuttyTheme.warning`, `LuttyTheme.error`, `LuttyTheme.success`, `LuttyTheme.live`.
   - Fix `LuttyOptionLabel` raw font sizes (16/14) to theme tokens.
5. **Shared Component Kit (`A1-17..25`, `A2-23..31`, `A3-17..23`, `A4-24..32`, `A5-26..31`):**
   - `LuttyDivider` (1 pt `LuttyTheme.divider`, optional bleed) & `LuttyMiddleDot`.
   - `LuttySearchField` (magnifier + clear `×` + focus ring on `optionSurface(field)`).
   - `LuttyStatusPill` / `LuttyPill` (unified Capsule/badge pill using `badgeCornerRadius`, semantic tint, optional icon/count).
   - `LuttyBanner` / `LuttyInlineNotice` (`severity: .info | .warning | .error` on `optionSurface`, optional action/dismiss; migrate `UndoNoticeBanner` & `StateBanners` to shared tokens).
   - `LuttyChip` (tappable filter/option chip with `segmentMinHeight`, `fieldCornerRadius`, optional `overImage: Bool`).
   - `LuttyGroupLabel` (consistent 11/13 pt group heading token) & `LuttyLinkButtonStyle` (accent + quiet secondary).
   - `LuttyTitleMenu` (title + optional icon + chevron using `LuttyPicker` field metrics) & `LuttyPicker` extensions (`isActive: Bool`, optional `Optional<Selection>` placeholder, optional extra menu items).
   - `LuttySlider` optional `Binding<Double?>` convenience (reset-to-nil for Unify) & `LuttyButtonStyle(compact: Bool)`.
   - `LuttyRailCell` (26×24 minimum target for all timeline/composite rails).
   - `LuttyColorSwatchRow` (shared colour swatch strip + optional hex input) & `LuttyListRow` (selectable row with icon, title, subtitle, trailing accessory).
   - `LuttySheet` shell (title, content, Cancel/primary footer) for consistent modal sheets.
   - `LuttyResizeHandles` + `CGSize.aspectFit(in:)` in `LuttyCanvasPrimitives.swift`.
   - `PrimaryActionHeader` extensions: optional `trailingActions` slot, optional `headerContent` (e.g., Workflows scope picker) and `banner` slot, optional `prominentTint` (e.g., Stream live red) — preserving `.button`, `.consequence`, `.blockedReason` identifiers.
   - `OptionTooltip.swift`: tokenize font (`secondaryFont.weight(.semibold)` / `captionFont`) and radius (`controlCornerRadius`), and suppress showing an empty/title-repeating tooltip when `detail` is empty or matches `title`.
   - `LuttyFlowLayout.swift`: standard default `spacing: 6, rowSpacing: 6`.
6. **`LuttySectionRegistry.swift` Starting Sections Update (`A4-03`, `A4-05`, `A4-10`, `A5-09`):**
   - Unify starting sections: `["unify.style"]` only (not `["unify.reel", "unify.style"]`).
   - Help starting sections: `["help.startHere"]` only (not `["help.startHere", "help.byJob"]`).
   - Composite starting section: `record.composite.sources` when empty, else `record.composite.scene` (add `compositeHasSources: Bool` to `LuttyStartingSectionState`).
   - Stream starting section: `record.stream.display` until on air / configured, else `record.stream.connect` (add `streamIsOnAir: Bool` to `LuttyStartingSectionState`).
   - *(New `.group` IDs for Batch 6.2 will be registered in a tiny Coordinator pass immediately after Batch 6.2 lands, so `test_section_inventory.py` is 100% clean at every step!)*

---

## Batch 6.2 — 5 Strictly Disjoint Parallel Surface Tracks

Zero overlapping files across tracks! Each track focuses exclusively on its own files and adopts Batch 6.1's shared primitives.

### Track 6.2A — Shell, Chrome, Trays, Timelines & Media Selector (`Audit-1`)
- **Owned Files:** `WorkspacePane.swift`, `WorkspaceView.swift`, `WorkspaceStage.swift`, `WorkspaceTray.swift`, `PreviewTray.swift`, `InfoTray.swift`, `PreviewTopStrip.swift`, `TransportView.swift`, `TabArtwork.swift`, `RailIcon.swift`, `CommandPalette.swift`, `MediaSelector.swift`, `PreviewOverlays.swift`, `EditSummaryAdapter.swift`, `TimelineEditor.swift`, `AudioTimeline.swift`, `Timeline/NLETimelineView.swift`, `Record/CompositeTimeline.swift`.
- **Key Fixes:** `A1-05` (`WorkspacePane` uses `LuttyTheme.sectionSpacing` + adds pinned-header slot for verb-ending tabs + feeds `compositeHasSources`/`streamIsOnAir` to `LuttyStartingSectionState`), `A1-06` (one home per fact across TopStrip/CanvasModeBar/PreviewTray/InfoTray, raise trays to 28 pt, remove duplicate Back-to-Composite pill & top-strip filename duplicate), `A1-07` (MediaSelector tile max-2 badge budget, drop redundant `"Current"` tag), `A1-09` (calmer masthead, quiet Collapse All), `A1-10` (neutral rest state on `RailIcon`, `fieldCornerRadius`), `A1-11` (stable top-strip Actions menu + `SpeedMenu` in transport), `A1-12` (calmer InfoTray + `LuttyStatusPill`), `A1-13` (`LuttyRailCell` 26×24 + default summary effect pills in NLE lanes), `A1-14` (cleaner Command Palette rows & placeholder), `A1-15` (simpler MediaSelector grid header using filter popover), `A1-25` (delete `PreviewTrayItem`, use `StatusItem`, `LuttyDivider`, `LuttyMiddleDot`).

### Track 6.2B — Media › Library | Cull | AI Generation & Styles (`Audit-2`)
- **Owned Files:** `MediaPanel.swift`, `MediaCatalogSection.swift`, `MediaInfoSection.swift`, `MediaStackTile.swift`, `MediaVersionsUI.swift`, `CullInspectorControls.swift`, `CullOverlayView.swift`, `MultiPreview.swift`, `PhotoStyleCarousel.swift`, `GenerationPanel.swift`, `GenerationComposer.swift`, `GenerationDraftEditor.swift`, `GenerationModelShelf.swift`, `GenerationOutputs.swift`, `StylesPanel.swift`, `StyleTile.swift`, `StyleLayerControls.swift`, `StyleLayerMaskRow.swift`, `StyleBrushToolBlock.swift`, `PersonalAutoControls.swift`, `ShotMatchControls.swift`, `RecipeControls.swift`, `EnhanceControl.swift`.
- **Key Fixes:** `A2-01..A2-32` — delete duplicate Check Missing Media & Open Folder; 2-badge tile budget; fold Media filters (`More Filters`), Folder Settings, Technical Details, Cull Options, Recipes Groups to Apply; calm Cull status card & capped 4-chip HUD; single-source AI Generation budget/job actions + delete dead `GenerationComposer`/`GenerationDraftEditor` structs + unify Clean Up order; strip Styles preamble walls & tile hover/check duplication; progressive-disclose Mask & Brush sub-controls; replace bespoke pickers/menus/chips/flow-layouts with `LuttyPicker`, `LuttyTitleMenu`, `LuttyChip`, `LuttyFlowLayout`, `LuttySearchField`, `LuttyBanner`, `LuttyValueRow`, `LuttySegments`.

### Track 6.2C — Picture, Audio, Text & Timeline Popovers (`Audit-3`)
- **Owned Files:** `PicturePanel.swift`, `PictureAdjustmentControls.swift`, `TonalRGBControls.swift`, `ShotPictureControls.swift`, `RetouchControls.swift`, `DepthEffectsControls.swift`, `StabilisationControls.swift`, `SafeZoneOverlayView.swift`, `AudioPanel.swift`, `AudioVisualizer.swift`, `AudioMatchToSheet.swift`, `TextPanel.swift`, `TextOverlayMenu.swift`, `MomentsInspector.swift`, `SegmentSpeedPopover.swift`.
- **Key Fixes:** `A3-03..A3-25` — calm Picture Crop & Framing (group All Aspect Ratios & Guides, drop duplicate ratio caption/dots), Perspective & Lens (group Lens plumbing), Retouch active (group Brush Dynamics, gate Find Dust to Spot Heal/candidates, cap layer list at 8 + dust at 6), Depth (remove `.helpTopic(...)`, deduplicate Blur/Depth View/download CTA), Stabilisation (hide idle ghost controls), Looks Adjustments (seed only Light open, clearer Shot offset mode chip); Audio (remove tooltip-duplicating prose in Loudness/Cleanup, register `audio.equalizer.bands` disclosure, tidy Track/Match); Text (move Font into Text Layers inline editor, drop redundant tile subtitles, deduplicate popover vs inline & single token-issue callout); Moments (drop raw float score & enum pills, use `captionFont` + `LuttyIconButton`); Speed popover (`.luttyFormControls()`, `.optionTooltip`, `captionFont`, hide ramp curve when off, calm presets).

### Track 6.2D — Compose › Unify | Composite & Record › Capture | Stream (`Audit-4`)
- **Owned Files:** `UnifyPanel.swift`, `UnifyBrowser.swift`, `UnifyAutomation.swift`, `Record/CompositePanel.swift`, `Record/CompositeStage.swift`, `Record/CompositeRegionsEditor.swift`, `Record/RecordPanel.swift`, `Record/RecordStage.swift`, `Record/RecordStylesSection.swift`, `Record/RecordLayoutEditorCanvas.swift`, `Record/StreamPanel.swift`.
- **Key Fixes:** `A4-01..A4-32` — adopt `PrimaryActionHeader` on all 4 surfaces; Unify (lean Reel, clean Template moving Before/After→Transitions & Beat Sync→Audio, group Pacing Length/Trim/Order, delete `issueList` duplicate & cap storyboard header warnings, single stage pill, `LuttySlider` optional overload); Composite (reorder Sources→Scene→Layouts→Regions→Titles→Audio→Output→Layout Parts→Styles, calm Regions gated on regions-exist, deduplicate Sources row vs editor & remove nested ScrollView, Edit-or-Insert Titles with `LuttyColorSwatchRow`, tidy Audio per-source, move JSON to `⋯` menu, explicit Studio toggle on stage); Capture (single home for permissions, cap Record warning wall with `"N more notices"` group, group Layout Parts & Styles sub-areas, calm Screen menu & Layout duplication, inline name prompt); Stream (single On Air toggle, reorder Display→Sources→Connect→Stream→Sound, calm Sources & Layout picker, hoist pending Display confirm); adopt `LuttyResizeHandles`, `CGSize.aspectFit(in:)`, `LuttyListRow`, `LuttyBanner`, `LuttyTheme` semantic tokens.

### Track 6.2E — Batch, Workflows, Export, Settings, Help, Updates & Popovers (`Audit-5`)
- **Owned Files:** `BatchPanel.swift`, `BatchAudioMatchSheet.swift`, `AutomationPanel.swift`, `Workflows/WorkflowNodeCanvas.swift`, `Workflows/WorkflowNodeInspector.swift`, `Workflows/WorkflowConditionBuilder.swift`, `ExportPanel.swift`, `ExportPresetViews.swift`, `ExportSetsView.swift`, `ReelCoverControls.swift`, `CarouselExportControls.swift`, `PostNotesSection.swift`, `CustomExportControls.swift`, `TargetSizeControls.swift`, `LuttySettingsPanel.swift`, `FFmpegControls.swift`, `ML/ModelsSettingsView.swift`, `PrivacySettingsView.swift`, `TutorialViews.swift`, `UpdatesPanel.swift`, `BackgroundJobsTray.swift`, `HistoryBar.swift`.
- **Key Fixes:** `A5-02..A5-31` — adopt `PrimaryActionHeader` on Batch, Export, and Workflows; Batch (delete duplicate in-section Apply/Export/Queue primaries, group Arrange & More, condense Selection & Apply details, simplify Audio Match sheet); Workflows (replace 4 per-step icon buttons with one `⋯` menu, calm canvas top strip with View menu, tidy Node Inspector & Condition Builder nesting, read-only canvas scope); Export (group Destination/Framing/Format Details & Carousel/Reel Cover, exclude Recent from expanded categories, unify warning wall into `"Checks"` group, calm Post Notes/Custom/Target Size, single accent preset tiles); Settings (pin only search+switcher, move Changed-only to `…` menu, delete intro wall, calm Plugins Storage/Model rows, single-line Privacy rows, cleaner Keys rows, rename AI `"Connection & Defaults"`); Help (compact expandable Quick Start row, group By Job, clean empty Search + collapsible CLI block); Updates (clean empty state, keep history calm); Popovers (collapse Recent in Background Jobs, simplify History direction segments); adopt `LuttySearchField`, `LuttyBanner`, `LuttyPill`, `LuttyDivider`, `LuttySheet`, `LuttyTheme` semantic tokens.
