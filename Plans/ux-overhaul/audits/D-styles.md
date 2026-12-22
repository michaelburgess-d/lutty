# Area D: making the picture look good (Styles: Look, TouchUp, Frame; Enhance)

Paths are relative to the worktree. Bare Swift file names are in `Sources/LuttyApp/`. "Crop" means a file in `.build/ux/before/crops/`. Sizes: S under 30 lines, M under 200, L more.

## 1. Verdict

The tools are strong and nearly everything is undoable, but the Look tab is ordered by architecture, not by how often people need things. Adjustments and Auto Adjust sit below a 24-tile grid and Local Masks, and a style's Strength sits below the same grid. Edited markers can't be trusted: an untouched file is marked as edited, and a file with only a blemish removed is not. The local-mask editor repeats the ordering problem and puts the whole style grid between a mask and its Exposure control. **The change that would help most is to reorder Look: active style and Strength first, a compact style picker, then Adjustments open by default, then Local Masks (P1).**

## 2. Findings

No blockers. 13 Major, 17 Minor, 6 Polish.

| ID | Title | Severity | Criteria | Size | Risk |
|---|---|---|---|---|---|
| D1 | Removing a blemish doesn't count as an edit: Revert stays disabled, no Edited mark | Major | L7, R5 | S | Low |
| D2 | Adjustments and Auto Adjust are off-screen below the library and masks | Major | L4, T7 | M | Medium |
| D3 | Style Strength is below the whole tile grid | Major | T2, L4 | M | Medium |
| D4 | A new mask opens the style grid, not its adjustments | Major | T3, L4 | S | Low |
| D5 | No direct way to brighten a face | Major | T3, D3 | M (L with a face mask) | Medium |
| D6 | Untouched files show Input Profile as edited; its reset doesn't restore the default | Major | L7 | S | Medium |
| D7 | Crop reset and edited markers disagree | Major | L7 | S–M | Low |
| D8 | Deleting a custom style is immediate and can't be undone | Major | R5 | S | Low |
| D9 | Three slider types with three sets of behaviour | Major | I1, I3 | L | Medium |
| D10 | Pills hide per-control reset and Auto behind right-click | Major | I5, L7 | M | Low |
| D11 | Four overlapping "auto" ideas, separated only by tooltips | Major | D3, W1 | M | Medium |
| D12 | Neutral pill values are 2.06:1 | Major | A1 | S | Low |
| D13 | Small targets on constantly used controls | Major | A3 | M | Low |
| D14 | Two Add Mask buttons a few points apart | Minor | L1, D3 | S | Low |
| D15 | Several filled accent buttons in one pane | Minor | L1 | S | Low |
| D16 | Adding a mask takes a type chip and then a second button | Minor | T3 | M | Low |
| D17 | Tiles give more room to names than pictures; grid leaves a gap | Minor | L8 | M | Low |
| D18 | Custom style tiles behave differently from built-in tiles | Minor | I3, W3 | M | Low |
| D19 | "Apply Edits to…" squeezes style search | Minor | L2, L4 | S | Low |
| D20 | Match controls live in Local Masks | Minor | D3 | S | Low |
| D21 | Input Profile summary is truncated at default width | Minor | L2 | S | Low |
| D22 | Banner sends people to a section called "Source" | Minor | W1 | S | Low |
| D23 | "‹ Whole Picture" and "Done" do the same thing | Minor | L1 | S | Low |
| D24 | Mask name field accepts an empty name | Minor | A5 | S | Low |
| D25 | Fourteen ratio tiles above Straighten; captions vary in size | Minor | A4, L8 | M | Low |
| D26 | "Show 3:4 Grid Crop on Reel" is ticked but has no effect | Minor | R3 | S | Low |
| D27 | Depth Effects: three levels and a duplicate blur control | Minor | L6 | M | Low |
| D28 | Implementation wording in visible text and tooltips | Minor | W3, W4 | S | Low |
| D29 | "Denoise / Noise Reduction", "RGB", "Whole Image / Whole Picture" | Minor | W1 | S | Low |
| D30 | "Remember My Tweaks" is in Input Profile | Minor | L4 | S | Low |
| D31 | Starting-point tip is hidden inside a collapsed section | Polish | R1 | S | Low |
| D32 | Retouch shortcut hint is accent on accent | Polish | A1, D1 | S | Low |
| D33 | Same split glyph for Compare, Before/After, Match to… and nearly for Reset UI | Polish | I3 | S | Low |
| D34 | Pill centre line reads as a column divider | Polish | L8 | S | Low |
| D35 | Slider tracks stop short of their readouts | Polish | L8 | S | Low |
| D36 | Enhance's unavailable message omits a supported tab; Suggested Styles can't be reached | Polish | R3 | S | Low |

### Job traces

| Job | Route today | Steps | Problem |
|---|---|---|---|
| Dull photo to good (T1) | Enhance → popover → Enhance. Or Styles → click a tile (first visit) | 2 | Passes. The Auto Adjust route is Styles → scroll → open Adjustments → Auto Adjust: 4 (D2) |
| Pick a style, dial it back | Styles → tile → scroll past the grid → drag Strength | 4 | The quick route, scrolling on the tile, is only in a tooltip (D3) |
| Brighten only a face | Styles → Add Mask → People & Sky → Mask People → (Person n) → scroll past the style grid → open Adjustments on Mask → drag Exposure | 7–8 | It masks whole people, not faces (D4, D5, D16) |
| Crop to 4:5, straighten | Styles → Frame → 4:5 → drag Straighten | 4 | Good. A ratio tile commits straight away (`WorkspaceFraming.swift:170-218`), so no Apply Crop is needed. The filled Edit Crop button suggests otherwise (D25) |
| Remove a blemish | Styles → TouchUp → Start Retouching → click the spot | 4 | Works; Done or Esc leaves. The file then doesn't count as edited (D1) |
| Undo one thing, keep the rest | ⌘Z if it was last; History › Current File for a named step; Enhance chips; group ↺; double-click a pill; eye on a look or mask | 1–3 | Good coverage, but resetting one pill is hidden (D10) and Revert is all-or-nothing |

### Major

**D1. Removing a blemish doesn't count as an edit.**
- *Evidence:* `Workspace.isEdited` checks `settings.retouch` but not `retouchOperations` (`WorkspaceLoading.swift:583-593`). The current retouch canvas commits only to `retouchOperations` (`RetouchCanvas.swift:437, 523`; `WorkspaceRetouch.swift:729`), as do dust healing (`:1405, 1423`). `isEdited` drives Revert (`PreviewTopStrip.swift:326, 357`), the menu item's "No edits to revert." (`LuttyApp.swift:1038`) and the media Edited marks (`MediaSelector.swift:1102, 2296`; `MediaPanel.swift:746`). It also ignores Input Profile and Base Contrast changes. The edits themselves are saved (`WorkspaceLibrary.swift:973`). Read from code, not seen running.
- *Why it matters:* someone retouches a portrait, and Lutty says the file has no edits and won't revert it.
- *Fix:* add `!settings.retouchOperations.isEmpty` to `isEdited`, plus a non-default input, rendering or technical look, using the corrected default from D6. Add a small test with one retouch stroke.

**D2. Adjustments and Auto Adjust are off-screen.**
- *Evidence:* the order is Style Library, Local Masks, Adjustments, Input Profile, Recipes (`StylesPanel.swift:60-100`). In crop `video-looks--expanded-p1--inspector.png` the library and masks fill a 1073 pt window and Adjustments is just cut off at the bottom. With everything open, Auto Adjust is at about y 1051 in the AX tree. A first visit opens only the library, so at 1280×800 Adjustments is off-screen (inferred from those heights).
- *Why it matters:* Exposure is the most-used control in any photo editor, and a newcomer sees no sign of it.
- *Fix:* P1. At minimum, move `StylesWholeImageAdjustmentsSectionView` above `LookLocalMasksSection` and add `styles.controls` to the starting sections for `.looks` in `LuttySectionRegistry.swift`.

**D3. Style Strength is below the whole tile grid.**
- *Evidence:* `LookBaseStackView` is drawn after the grid (`StylesPanel.swift:461-463`). The grid is six rows, about 490 pt (crop p1). The shortcut, "Scroll on the tile to adjust strength", exists only in a tooltip (`StyleTile.swift:372`).
- *Why it matters:* "nice, but too strong" is the first reaction to any preset, and the control for it is out of sight.
- *Fix:* draw `LookBaseStackView` above the search row, so it reads "Warm · 100% ——●" as soon as a style is applied. Keep the space reserved, or animate it, so tiles don't jump between the two clicks of a double-click.

**D4. A new mask opens the style grid, not its adjustments.**
- *Evidence:* the Subject, Object, Depth and People creators all call `LuttySectionRegistry.open("styles.mask")` and `open("styles.library")`, never `styles.controls` (`WorkspaceSmartMasks.swift:1543-1735`). Brush masks do open `styles.controls` (`WorkspaceBrushes.swift:532-536`). Inside a mask the order is Selection & Motion, Style on Mask, Adjustments on Mask (`StylesPanel.swift:156-210`). Both levels share the ids `styles.library` and `styles.controls` (`:351, 935`), so closing the grid inside a mask also closes the main library.
- *Why it matters:* people mask something to brighten or darken it. They get 24 styles and a closed Adjustments header below them.
- *Fix:* put Adjustments on Mask before Style on Mask. Open `styles.controls` and `styles.controls.light` instead of the library in all four creators. Give the mask level its own ids, `styles.mask.style` and `styles.mask.controls`, and register them (update `PaletteJump.swift` and `test_section_inventory.py`).

**D5. No direct way to brighten a face.**
- *Evidence:* the People & Sky tab offers only Mask People, plus Hair, Skin and Sky when the camera embedded those mattes (`AddMaskChooserPopover.swift:475-545`). Mask People selects whole people, clothes included.
- *Why it matters:* this is among the commonest local edits, and nothing in the interface uses the word "face".
- *Fix, small:* add a **Brighten Face** entry to the brush presets that starts a soft brush with Exposure +0.5 and a hint, "Paint over the face". *Fix, larger:* a Face mask kind built from Vision face regions, intersected with the person matte and feathered. That is new engine work and also needs CLI and export parity.

**D6. Input Profile shows as edited on an untouched file.**
- *Evidence:* `canResetSourceSettings` treats `autoMode != .off` as a change (`WorkspaceSectionResets.swift:205-215`), but the default is `.folderDefault` (`Sources/LuttyCore/Grade.swift:194`, `WorkspaceLibrary.swift:713`). Crop `video-looks--expanded-p2--inspector.png` shows ↺ and Before/After on Input Profile while undo is disabled. Reset then sets `.off` (`:225`), though its tooltip promises "defaults". Revert Edits also sets `.off` (`WorkspaceEditing.swift:65`), so a reverted file differs from a new one.
- *Why it matters:* every file looks altered, and pressing reset turns off the folder's setting.
- *Fix:* add one helper returning the default `autoMode` for a file (the folder value, else `.folderDefault`), and use it in `canResetSourceSettings`, `resetSourceSettings` and `resetCurrentEdits`. Drop the `autoAdjustment != nil` test when the mode is the default.
- *Risk:* `.off` in Revert may be deliberate, so check existing tests first.

**D7. Crop reset and edited markers disagree.**
- *Evidence:* `canResetCrop` returns true when only the Safe-Zone Guide is on, and `resetCrop` turns that guide off, although it is a view setting shared by every tab (`WorkspaceSectionResets.swift:230-260`; tooltip in `PicturePanel.swift`). `canResetCrop` ignores Straighten, Rotate and Flip, which the section summary and Before/After do count (`PicturePanel.swift:164-173, 199-208`).
- *Why it matters:* a straightened photo says "Straightened 2.0°" with no reset on the section, while an uncropped one offers a reset because a guide is showing.
- *Fix:* base both on `hasCropOrFramingEdits`, stop touching `safeZoneGuide`, and have reset clear straighten, turns and flips. Rename it "Reset Crop & Framing" and update the detail text.

**D8. Deleting a custom style can't be undone.**
- *Evidence:* Delete calls `deleteCustomAdjustmentStyle` directly (`StylesPanel.swift:1285, 1398`), which removes it from the app-wide store and only sets a status line (`WorkspaceBrushes.swift:972-980`).
- *Why it matters:* one slip in a context menu loses a saved look in every project.
- *Fix:* keep the removed value and show `StylesUndoNotices.shared.show("Deleted “Name”")`, with an action that puts it back into `CustomStyleStore`.

**D9. Three slider types with three sets of behaviour.**
- *Evidence:*

| | Fine drag | Type a value | Double-click resets | Visible ↺ |
|---|---|---|---|---|
| `LuttyScrubberPill` (`LuttySpatialControls.swift:111-290`), used for Adjustments | Yes | No | Yes | No |
| `LuttyInlineSliderRow` (`LuttySliders.swift`), used for Strength and masks | Yes | Yes | On the readout it opens typing | Yes |
| `LuttySlider` (`LuttySliders.swift:35-129`), used for Straighten, perspective, depth | No | No | No | Yes |

- *Why it matters:* what people learn on one control fails on the next, and an exact Exposure or Straighten value can't be typed at all.
- *Fix:* one shared interaction layer in `LuttyDesignSystem`: drag, ⌥/⇧ fine, double-click the track to reset, click the readout to type, arrow keys. Apply it to all three and keep their looks. DESIGN-GUIDE §5.5 lists pill gestures without typing, so propose adding "click the value to type" there.

**D10. Per-control reset and Auto are hidden on pills.**
- *Evidence:* reset is by double-click or context menu, and Auto for a single control is in the context menu, with "Right-click for Auto …" in the tooltip (`PictureAdjustmentControls.swift:375-396`). The only visible reset covers the whole group (`:117-190`). The Auto Adjust menu covers only some controls singly (`StylesPanel.swift:845-865`).
- *Why it matters:* undoing Contrast but not Exposure is a basic need, and nothing on screen offers it.
- *Fix:* when a pill is adjusted and hovered or focused, show a small ↺ before the value with a 24 pt target. Keep the context menu as a second route.

**D11. Four overlapping "auto" ideas.**
- *Evidence:* Enhance (`wand.and.rays`, `EnhanceControl.swift`) and Auto Adjust (`wand.and.stars`, `StylesPanel.swift:833`) look alike, and Enhance's tone, white balance and vibrance steps set the same sliders. Normalise Source changes exposure and white balance with no slider moving (`StylesPanel.swift:1063-1079`). Remember My Tweaks alters what Auto does. Only tooltips explain the difference (`EnhanceControl.swift`, `summary`). The first Enhance press opens a popover rather than running, and later runs open a results popover.
- *Why it matters:* people can't tell which button to press, or whether pressing both doubles the correction.
- *Fix:*
  - Make Enhance the one-press choice and rename Auto Adjust to **Auto Light & Colour**, using a slider glyph rather than a second wand. This amends DESIGN-GUIDE §5.5.
  - Add a line in the Enhance popover: "Light and colour appear in Styles › Adjustments, where you can change them."
  - Move Normalise Source under an "Advanced" group in Input Profile.
  - After a run, show results in the existing confirmation with a **Details** button rather than opening the popover over the picture.

**D12. Neutral pill values are nearly unreadable.**
- *Evidence:* an unadjusted value uses `LuttyTheme.muted` (`LuttySpatialControls.swift:201`), which `ux_audit.py` measures at 2.06:1. "0.0 EV" and "0%" are barely visible in crop `video-looks--expanded-p2--inspector.png`.
- *Fix:* use `LuttyTheme.secondary` at neutral. The audit gives it 4.24:1 at worst, so it also needs lightening slightly to reach 4.5:1. That token is shared, so coordinate with the theme owner.

**D13. Small targets on constantly used controls.**
- *Evidence:* 22×22 pt: eye, ↑, ↓ and remove in Active Looks (`LookBaseStackView.swift:99, 153, 171, 191`) and the eye in mask rows (`LookLocalMasksSection.swift:219`). 20×20: tip close (`StylesPanel.swift:807`) and Add Mask close (`AddMaskChooserPopover.swift:108`). 17×19: slider reset (`SliderReset.swift:116`). 22 pt high: Done on the section compare badge (`SectionCompare.swift:262`).
- *Fix:* set these frames to 24×24, and to 28×28 for the eye and slider reset, using `contentShape` so the glyphs don't grow. Slider reset can extend its hit area over the reserved space.

### Minor

**D14. Two Add Mask buttons.** The empty section shows one in the header and a full-width filled one just below (`LookLocalMasksSection.swift:71-92, 121-141`; crop p1). Both open the popover from the header button. *Fix:* hide the header accessory while the list is empty, and attach the popover to whichever button was pressed.

**D15. Several filled accent buttons in one pane.** Add Mask and Save Recipe… are both filled (crop p2), and the log banner adds a third (`StylesPanel.swift:217`). While cropping, Apply Crop and the Auto Frame notice's Apply do the same thing and can both be filled (`PicturePanel.swift:294, 359`). *Fix:* make Add Mask and Save Recipe… quiet. Drop the notice's Apply and keep its Undo.

**D16. Adding a mask takes two presses after the popover opens.** Subject, Object and People each need a type chip and then a filled button that is nearly the tab's only content (`AddMaskChooserPopover.swift:115-240, 475-500`). *Fix:* replace chips with a list of one-press rows: Subject, People, Object…, Brush, Background, Sky, More…. Only Brush presets and custom Depth open a second step.

**D17. Style tiles give more room to names than to the picture.** Each 76×76 tile has a 32 pt black name strip and 44 pt of picture, with a badge over one corner (`StyleTile.swift:323, 337, 346`). On the captured picture many tiles look identical. Fixed-width columns also leave about 32 pt empty on the right (328 of 360 pt), out of line with the fields above (crop p1). *Fix:* three flexible columns, a picture at least 72 pt high, one line of name below, and no kind badge unless two names clash.

**D18. Custom style tiles behave differently.** `CustomStyleTile` has no hover preview, + Stack button, scroll strength or in-use mark (`StylesPanel.swift:1147-1301`), all of which `StyleTile` has. Badges read "LUT + Adj" and "Adj" (`:1176-1182`), and Active Looks also uses "Adj" (`LookBaseStackView.swift`). *Fix:* render custom styles through `StyleTile` with a source enum. Say "Style + sliders" or "Sliders".

**D19. "Apply Edits to…" squeezes style search.** Search, Import… and Apply Edits to… share one row, leaving the search field about 111 pt wide with its placeholder filling it (crop p1; `StylesPanel.swift:357-377, 521-538`). Applying edits to other files has nothing to do with browsing. *Fix:* move it to the Adjustments "…" menu, which now holds a single, usually disabled item (`:725-746`), and rename that menu "More".

**D20. Match controls live in Local Masks.** Match to… is in Adjustments, but its strength card is drawn inside Local Masks (`LookLocalMasksSection.swift:65`), so "Matched to X — Adjust" opens a different section (`StylesPanel.swift:762-775`). *Fix:* draw `MatchLayerCard` under the Auto row in Adjustments, drop the Adjust link and simplify the `cardVisible` checks.

**D21. Input Profile summary is truncated.** It reads "Display · No…older Default" at default width (crop p2; `sourceDetail`, `StylesPanel.swift:1114-1132`). *Fix:* show only what differs from default: "Display", and add "Normalised +0.3 EV" when it applies.

**D22. The banner names a section that doesn't exist.** "Set Input Profile in Source." (`WorkspaceStyles.swift:31`); the section is Input Profile. The undo label is "Reset Source Settings" (`WorkspaceSectionResets.swift:227`). *Fix:* "This clip looks like S-Log3, so its colours may look flat. Choose the matching Input Profile." and "Reset Input Profile".

**D23. Two exits side by side.** The mask header has "‹ Whole Picture" and a filled "Done" that do the same thing (`LookMaskDrillInHeader.swift:15-50`). *Fix:* keep "‹ Whole Picture" and remove Done. Esc should also leave.

**D24. The mask name field accepts an empty name.** It writes each keystroke to the edit (`LookMaskDrillInHeader.swift:141-154`), bypassing the trimmed check in `renameStyleLayer` (`WorkspaceStyles.swift:374-382`). An empty name gives buttons spoken as "Hide " and an editing header with no name. Undo is fine, as names merge into one entry (`Workspace.swift:2890`). *Fix:* edit a local draft and commit on Return or loss of focus through `renameStyleLayer`.

**D25. The ratio grid.** Fourteen tiles sit above Rotate, Flip and Straighten. Captions repeat the title ("Original / Original", "Custom / Custom ratio", "Feed 3:4"), and `minimumScaleFactor(0.7)` shrinks 11 pt text by different amounts per tile (`PicturePanel.swift:20, 458-467`; crop `video-looks-frame-…--expanded-p1`). Edit Crop is the filled button although a tile already applies the crop. *Fix:* show Original, 4:5, 1:1, 9:16, 16:9, 3:2 and Custom, with the rest under More Ratios. Drop captions into tooltips. Put Straighten directly under Edit Crop. Label the button "Adjust Crop".

**D26. "Show 3:4 Grid Crop on Reel" is ticked while Safe-Zone Guide is Off.** It only affects the Reel guide (`PicturePanel.swift:705-709`; crop as above), so the tick has no visible result. *Fix:* show it only when the 9:16 guide is on. Do the same in `ExportHandoffStrip.swift:217`.

**D27. Depth Effects goes three levels deep and repeats itself.** Depth Effects › Fine-Tune › Bokeh Options (`DepthEffectsControls.swift:450, 569`). Fine-Tune's Blur edits the same amount as Background Blur (`:275, 517`), and Focus reads 25% with blur off. Haze is split between two places. *Fix:* two groups, **Background Blur** (Off/Light/Strong, then Amount, Focus, Range, and Shape in place) and **Haze** (Amount, Start, Falloff, Tint). Disable the focus controls, with a reason, until blur is on. Give Tint a unit.

**D28. Implementation wording.** Suggested text:

| Now | Where | Instead |
|---|---|---|
| "Commits live as one undo step." | `PicturePanel.swift:652-672` | Remove it |
| "Applies live." | `PicturePanel.swift:640, 745-808` | Remove it |
| "Dodge, Burn, Clarity & Sharpen live in Look › Brush Masks for live sliders & video tracking." | `RetouchControls.swift:1373` | "To lighten, darken or sharpen an area, use a brush mask in Look." |
| "reusing the cached Depth Anything V2 map with no recomputation" | `DepthEffectsControls.swift:765` | "Adjust just the foreground or background." |
| "neutralise crimson red-eye pupils", "donor source area" | `RetouchControls.swift:43, 318, 353, 457` | "fix red-eye", "the area to copy from" |
| "Lutty (scene light) develops linear light…" | `StylesPanel.swift:1009-1015` | "Lutty keeps more detail in bright and dark areas." |
| "Applies after scene tone rendering." | `PictureAdjustmentControls.swift:84` | Remove it |
| "Paint your area (shown in Ruby)…" | `StyleBrushToolBlock.swift:104` | "Paint the area. It shows in red." |
| "More than 4 people — masking everyone. Use Select Object…" | `StyleLayerMaskRow.swift:570` | "Everyone is selected. Choose Select One Person to pick someone." |

**D29. Names that change between places.** The pill says Denoise, but its reset, Enhance and the guide say Noise Reduction (`PictureAdjustmentControls.swift:171, 184-190`). "RGB" is a colour balance wheel; the guide calls it Colour Balance. The panel says Whole Picture while the brush sheet says Whole Image and "adjustment brush layer" (`AdjustmentBrushSheets.swift:39-44, 89, 151`). *Fix:* Noise Reduction, Colour Balance and Whole Picture everywhere; "brush mask" in the sheet.

**D30. "Remember My Tweaks" is in Input Profile.** It concerns Auto Adjust (`StylesPanel.swift:1084`; `PersonalAutoControls.swift:7-60`). The Adjustments section already has its own bar when relevant (`AdjustmentsPersonalAutoBar`). *Fix:* remove the copy from Input Profile, put its options in the Auto menu, and point the `.personalAuto` palette target there.

### Polish

**D31. Starting-point tip.** "New to this? Try Auto Adjust, then Exposure and Warmth." sits inside the collapsed Adjustments section, and Warmth is in a collapsed group (`StylesPanel.swift:788-817`). It wasn't visible in crop p2; I don't know why. *Fix:* with P1 it lands on screen. Otherwise shorten it to "Try Auto Adjust, then Exposure."

**D32. Start Retouching's shortcut can't be read.** The key is drawn in accent at 75% on the accent-filled button (`RetouchControls.swift:169-178`), and the TouchUp crop shows none. *Fix:* use the button's own label colour, and centre the label like other full-width buttons.

**D33. One glyph, four meanings.** `rectangle.split.2x1` is Compare (`PreviewOverlays.swift:581`), section Before/After (`LuttyDisclosure.swift:385`) and Match to… (`ShotMatchControls.swift:132`). Reset UI uses the near-identical `square.split.2x1` (`PreviewTray.swift:438`). *Fix:* keep it for comparing. Use `eyedropper.halffull` for Match to… and a sidebar-with-arrow symbol for Reset UI.

**D34. Pill centre line.** The neutral mark runs the full height at 50% (`LuttySpatialControls.swift:168-174`), so the pills look like a two-column table (crop p2). *Fix:* a 6 pt tick at the bottom edge.

**D35. Slider tracks stop about 21 pt short of their readouts**, because space for ↺ is always reserved (Frame and TouchUp crops). *Fix:* put ↺ in the header row beside the value and let the track run full width.

**D36. Small dead ends.** Enhance's message lists "Media, Styles, Audio, Text and Export" (`WorkspaceEnhance.swift:201`) and leaves out Video, which it supports. Suggested Styles needs the `LUTTY_SEMANTIC_MODEL_DIR` environment variable (`SuggestedStylesRow.swift:6-12`; `SemanticSearchController.swift:14, 211`), so ordinary users never see it. `Docs/OPEN_ISSUES.md` records that as a deliberate release gate, so no action beyond the message. Separately, `LuttyScrubberPill.onHover` pops the cursor on exit even when a disabled pill never pushed it (`LuttySpatialControls.swift:265-272`); track the push (inferred, not seen).

## 3. Structural proposals

### P1. Look in order of use (covers D2, D3, D19, D20, D30, D31)

```
 Look   TouchUp   Frame
 ┌ Style ───────────────────────────────┐
 │ Warm   ————————●——  80%    👁  ✕     │  only when a style is applied
 │ [ Search styles            ] [Import]│
 │ [All][Warm][Mono][Film][Mine]        │  collections as chips
 │ [ tile ][ tile ][ tile ]             │  two rows
 │ Show All 24                          │
 └──────────────────────────────────────┘
 ┌ Adjustments ──────────────────  More ┐  open by default
 │ [Auto Adjust ▾]          [Match to…] │
 │ Exposure | Brilliance                │
 │ Contrast | Highlights                │
 │ Shadows  | Black Point               │
 │ › Colour  › Colour Balance  › Detail │
 └──────────────────────────────────────┘
 › Local Masks                 + Add Mask
 › Input Profile                  Display
 › Recipes
```

Two rows of tiles instead of six put Auto Adjust and Exposure on screen at 1280×800 (estimated). Size L. Risk: tutorials anchored on `.lookStrength`, `.adjustLight` and `.autoAdjust`, and saved section state.

### P2. A mask editor that starts with the edit (D4, D5, D16, D23)

```
 ‹ Whole Picture
 (•) Person Mask   [name]          👁
 Strength ————————————●  100%
 ┌ Adjustments ─────────────────────────┐  open
 │ Exposure | Brilliance  …             │
 └──────────────────────────────────────┘
 › Selection     All · Person 1 · Person 2
 › Style                              None
```

If more than one person is found, keep Selection open until one is chosen. Size M. Risk: the mask tutorials and the shared section ids.

### P3. One value control (D9, D10, D12, D34, D35)

```
 at rest        Exposure           0.0 EV
 adjusted       Exposure ▏███   ↺  +0.6 EV
 click value    Exposure        [ +0.65 ]
```

The pill, inline row and full slider share one interaction model and differ only in width. Size L, but each control can move over separately. It needs a line in DESIGN-GUIDE §5.5.

## 4. Keep

- Enhance's per-step chips, so one correction can be switched off alone, and its "⌘Z undoes all" confirmation.
- Style tiles drawn on the user's own picture, and hover preview that never changes the edit.
- Changing the base style leaves Local Masks alone; replacing a stack shows "Replaced N looks" with Undo.
- Ratio tiles and Straighten commit immediately, and Straighten restores the crop when dragged back.
- One canvas mode bar naming the tool, its target and the way out, with Done and Esc (`CanvasModeBar.swift`).
- "Before: Local Masks" badge for section compare, cleared by Done or Esc (`SectionCompare.swift:218-297`; `WorkspaceShortcuts.swift:155-158`).
- One undo entry per drag, and History filtered to the current file.
- Retouch doesn't start until asked, and offers three plain modes.
- Group-level reset, and only Light open in Adjustments.
- Masks that combine a style with adjustments; Inside/Outside; Mask Opposite.
- Per-person chips that highlight each person on hover.
- Revert Edits is undoable and says so.

## 5. Not verified

- **States not captured when I finished:** all photo states, all tray states except `tray-menus`, and all complex states. So I did not see a photo in Styles, an applied style with Strength, an open mask, an open crop, Retouch in use, the Enhance popover, or History after many edits. Findings about those come from code.
- **Capture problems to fix before rerunning:** the tour was no longer running at 11:08. The log says the photo pass found no "Sony RX100 V · RAW" thumbnail, and it recorded no states. `complex_styles` in `lutty_ui.py` also looks for "Add layer" and "Exposure / ISO", labels I did not see in the current Look tab, so those steps will probably miss.
- **Not a bug:** every section is closed in the base captures because the capture tool presses Collapse All first. A real first visit opens Style Library. I judged first-visit layout from code.
- **1280×800 layout** is worked out from a 1073 pt window, not seen.
- **VoiceOver:** pills appear as `AXUnknown` with no value in the AX dump, but the code sets a label, value and adjust action (`LuttySpatialControls.swift:280-290`). The dump tool reads only `kAXValueAttribute`. Check by hand.
- **Runtime behaviour** of D1, D6 (what reset leaves), D8 and the cursor item in D36 was read from code only.
- **Source not read:** `StyleBrushCanvas`, `RetouchCanvas`, `StyleContextMenus` and `DepthFocusOverlay`. I only searched or read parts of `SmartMaskOverlay`, `ShotMatchControls`, `StyleBrushToolBlock` and `RetouchControls`. On-canvas brush and mask feel is not assessed.
