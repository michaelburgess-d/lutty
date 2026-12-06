# Picture Tab: Explicit Crop, Destinations and Task Order

**Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

Make the Picture tab open calm and enter crop editing only on purpose, separate viewer zoom from Crop Scale and Max Crop-In, reorder sections by frequency with Crop & Framing as the starting section, lead framing with named destinations before bare aspect ratios, surface saved per-ratio crops up front, unify the commit rule for rotate/straighten/lens edits, consolidate composition and Instagram safe-zone guides, turn Retouch and Depth Effects into explicit staged tools with a visible retouch list and unified brush language, align photo and video differences cleanly, expose Stabilisation's settings and crop cost before analysis, and prepare Cinematic Focus for Cinematic-mode clips.

Takes the Picture UI slices from [plan 11](11-depth-effects-NEXT.md), [plan 14](14-retouch-brushes-NEXT.md), [plan 34](34-brush-layers-adjustments-UI-NEXT.md) (deferred Slice 4), [plan 41](41-stabilisation-NEXT.md), [plan 84](84-instagram-safe-zones-NEXT.md), [plan 94](94-macos-platform-apis-NEXT.md) (Stage 7), and [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md).

## Why

Picture holds Lutty's strongest framing and pixel tools — ratio-locked and free crops, saved per-ratio variants, straighten/perspective/lens correction, Auto Frame, Photoshop-style retouching, depth blur/haze and video stabilisation — yet today it opens as six identical closed doors while silently dropping the canvas into a modal crop transaction (`shots/video-picture.png`, `shots/photo-picture.png`). Leaving the tab silently commits whatever was dragged (`Workspace.swift:1245`), Apply/Cancel hide inside a collapsed section (`PicturePanel.swift:296-310`), and opening Retouch silently commits the crop while closing Retouch resumes cropping (`WorkspaceRetouch.swift:327,349`).

Five structural problems follow from this:

1. **Modal by surprise, blind at rest.** There is no visual distinction between an applied crop, an unapplied draft, and a clean view of the delivered frame (`shots/complex-video-picture-cropped.png`). Collapsed Crop & Framing and Geometry headers carry no summary, the pixel-size badge fades after 0.9 s, and Auto Frame's explanation vanishes into the status line.
2. **Three different "zooms", with the harmless one blocked.** Viewer Zoom (view-only) labels Fit as `"100%"`, lives fifth of six sections, and is disabled while cropping — which is Picture's default state. Meanwhile Geometry **Scale** (discards pixels) and Stabilisation **Max Zoom** (crops in) borrow the same mental model.
3. **Feature order instead of task order.** Tall Retouch (629 pt) and Depth Effects (781 pt) toolboxes sit between Crop & Framing and Rotate/Straighten. Fourteen bare ratios appear in declaration order with no destination strip ("Instagram Feed 4:5", "Instagram Reel/Story 9:16", "YouTube 16:9"), forcing a Reel creator across three tabs.
4. **Split commit rules and scattered guides.** Geometry sliders secretly start a crop draft while Rotate/Flip commit live outside a draft; **Overlay Guide** ("Safe Area") exists only during a draft while **Safe-Zone Guide** sits in Viewer, Text, Export and the View menu under a near-identical name.
5. **Hidden cost and uneven retouch tooling.** Stabilisation hides its Mode/Strength/Max Crop-In controls until after analysis and turns off stabilisation during crop editing; Retouch hides its applied-edit list unless the tool is active, uses a different Size unit from the Style brush, lacks Settings defaults, and cannot directly drag-move or resize placed spots.

All fixes stay inside Lutty's existing dark inspector-and-rail visual language and preserve every underlying edit model, recipe schema and CLI command.

## Patterns applied

This plan implements shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md); do not invent local variants:

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — Crop & Framing as the starting section, frequency-ordered sections, opening a section never entering a tool, staged Depth Effects and pre-analysis Stabilisation controls (`UX-061`, `UX-064`, `UX-066`, `UX-069`).
- **UXP-3 What's applied** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — collapsed-header summaries across every Picture section (blank at default), persistent crop readout, pinned Auto Frame reason, visible Retouch list with parameter summaries (`UX-066`, `UX-068`).
- **UXP-4 Mode bar** ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — explicit entry and top-centre mode bar for Crop (`UX-059`), Retouch (`UX-066`), Pick Focus (`UX-066`) and Cinematic Focus (`UX-253`); survives Expand Preview and Full Screen; locks conflicting transport actions.
- **UXP-7 Reset and undo grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — dimmed `↺` kept at default (`O-21`), live one-undo commit rule for rotate/straighten/lens (`O-14`), `Revert to Recorded Focus` (`UX-064`, `UX-067`, `UX-068`, `UX-253`).
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — en-GB spelling (`Stabilisation`, `Analyse`, `Reanalyse`, `Centre`, `Colour`), **Crop Scale**, **Max Crop-In**, **Composition Guide** (**Broadcast Margins**), **Safe-Zone Guide**, unified brush Size unit, and O-18 tooltips (`UX-060`, `UX-065`, `UX-214`).
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — disabled reasons on `Save Crop` for Original, Stabilisation on stills (`Video only`), idle Stabilisation controls, and hiding video-only Depth / non-Cinematic focus controls (`UX-063`, `UX-067`, `UX-069`, `UX-253`).
- **UXP-11 Labels over glyphs** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — titled **Swap**, **Save Crop for 9:16** / **Update Saved 9:16 Crop**, and group labels on `Rotate ⟲ ⟳ · Flip ↔ ↕` (`UX-062`, `UX-063`, `UX-064`).
- **UXP-12 Gesture grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) — direct drag-to-move and edge-drag-to-resize on Retouch spots (`UX-281`), explicit Cinematic Focus picking (`UX-253`), view-zoom vs crop-box pinch separation (`UX-060`).
- **UXP-13 Preview truth (view vs output)** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — viewer zoom moved to the transport with honest Fit/Actual Size readouts, live zoom during crop, and stabilised warp preview during crop (`UX-060`, `UX-069`).
- **UXP-15 Destination-first output** ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)) — destination strip ahead of ratios, visible saved per-ratio crops mirrored in Export, and one shared Safe-Zone Guide across Picture, Text, Export and View (`UX-062`, `UX-063`, `UX-117`).

## Decisions applied

All decisions below were approved on 6 Dec 2026 and are settled:

- **O-1 (First-visit disclosure; revises plan 57):** **Crop & Framing** is open on the first visit to Picture and after Reset UI; every other Picture section starts collapsed with its UXP-3 summary. User open/closed choices are remembered after the first visit.
- **O-3 (Picture crop entry; changes README-documented behaviour):** Picture opens calm (delivered frame, no handles, no thirds grid). Crop editing starts only on **Edit Crop**, pressing `C`, or dragging a handle or the crop box.
- **O-4 (Pending draft on leaving a tab or file):** Leaving Picture or switching file with a changed crop draft never commits silently; a sheet asks **`Apply crop? [Apply] [Discard] [Keep Editing]`**.
- **O-11 (Safe-zone guide home and default):** One global view-only setting (`Safe-Zone Guide`), shown as the same control in Picture › Crop & Framing › Guides, Text, Export › Output Settings › Framing, and the View menu; default stays **Off** ([plan 84](84-instagram-safe-zones-NEXT.md)).
- **O-12 (Spelling):** British English (`Stabilisation`, `Analyse`, `Reanalyse`, `Centre`, `Colour`) in all display strings.
- **O-14 (Framing commit rule):** Only the crop box is a draft with Apply/Cancel. Straighten, rotate, flip and Perspective & Lens edits apply **live**, each gesture (or coalesced slider drag) committing as one undo step.
- **O-17 (Compare and viewer zoom placement):** Viewer zoom leaves Picture and joins Compare in the transport's **Preview** (view-only) group on every tab, with [plan 60](60-scopes-LATER.md)'s viewer bar adopting the same place.
- **O-18 (Tooltip style):** Title Case control name + one or two sentence-case sentences stating what it changes and its scope/reversibility; ~3 s display duration.
- **O-20 (Unavailable sections on stills):** Keep **Stabilisation** visible and disabled on stills with `"Video only"` (matching `146323e` and superseding Plan 41's earlier "hidden for stills" placement note).
- **O-21 (Reset arrows at default):** Every stateful section always shows its `↺` header arrow, dimmed at default with tooltip `"Nothing to reset"` (matching `146323e`).
- **OA-1 / OA-2 (Two split trays):** Active modes (Crop, Retouch, Pick Focus, Cinematic Focus) mirror at top precedence in the info area's Mode slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-132`); Picture's Edits summary line mirrors in the info area's Applied slot.

## Items

### UX-059 — Crop is entered on purpose and never committed silently

- **Sources:** `F-picture-01`, `L-complex-state-06`, `C-preview-07`, `A-shell-13` (part: Picture) · Evidence: `shots/video-picture.png`, `shots/photo-picture.png`, `shots/complex-video-picture-cropped.png`, `shots/complex-photo-picture-cropped.png`, `ax/video-picture.txt`, `ax/complex-video-picture-cropped.txt`.
- **Extends:** [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md) §Interface (line 136: crop as explicit mode toggled by `C`); [Plan 56](56-one-preview-area-and-custom-layout.md) (Picture only forces Single while a crop or retouch edit is active, not at rest); [Plan 97](97-ui-polish-pass-LATER.md) §7.
- **Pattern:** UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - **Calm entry (O-3):** Opening Picture shows the delivered picture with **no crop handles and no thirds grid**. Remove automatic `beginCrop()` on tab entry (`Workspace.swift:1247`), remove automatic `beginCrop()` when `sourceSize` arrives (`Workspace.swift:1334`), and stop `endRetouch(resumeCrop:)` from resuming crop editing (`WorkspaceRetouch.swift:349`).
  - **Explicit triggers:** Crop editing starts only via:
    1. **`Edit Crop (9:16)`** (or `Edit Crop` when Original) pinned at the top of **Crop & Framing** (the starting section, O-1);
    2. Pressing `C`;
    3. Grabbing/dragging a crop handle or the crop box directly if handles are explicitly invoked.
  - **Shared mode bar (UXP-4):** While cropping, the top-centre mode bar reads **`"Cropping 9:16 — [Cancel] [Apply Crop ✓] (Return · Esc)"`** (showing a `●` Modified dot and giving **Apply Crop** primary emphasis only once the draft differs from the applied crop). The bar survives Expand Preview and Full Screen. Crop & Framing auto-expands and scrolls into view for the duration of the draft, restoring its prior collapse state on exit.
  - **No silent commit on leave (O-4):** Remove silent `finishCrop()` on tab switch (`Workspace.swift:1245`) and file switch. Leaving Picture or switching file with an **unchanged** draft closes the draft quietly. Leaving with a **changed** draft presents an explicit sheet: **`"Apply crop?"`** with **`[Apply]`**, **`[Discard]`**, and **`[Keep Editing]`**.
  - **Mode locks & playback:** During a crop draft, file-acting transport buttons (**Enhance**, **AI Clean Up**, **Save Frame**) and **Compare** are disabled with `"Apply or cancel the crop first"` (ending the cancel-and-reopen flicker around Enhance). Pressing **Play** during a crop draft previews playback of the draft without committing it (replacing `WorkspacePlayback.swift:397-399`).
  - **Mutual exclusion:** Crop handles and Retouch overlays never render simultaneously. When Picture is at rest (not in crop or retouch editing), Multi preview is no longer forced to Single solely by visiting Picture.
- **Code anchors:** `../Sources/LuttyApp/Workspace.swift` (`page` didSet lines 1245–1247, `sourceSize` didSet line 1334, `cropEditing` line 1337), `../Sources/LuttyApp/WorkspaceFraming.swift` (`beginCrop()` line 13, `finishCrop()` line 98, `cancelCrop()` line 120), `../Sources/LuttyApp/WorkspaceRetouch.swift` (`endRetouch(resumeCrop:)` line 341), `../Sources/LuttyApp/WorkspacePlayback.swift` (play-commits-crop lines 397–399), `../Sources/LuttyApp/PicturePanel.swift` (`cropActions` lines 296–310), `../Sources/LuttyApp/CropOverlay.swift` (`CropOverlay` line 85).
- **CLI, Automation and undo:** The `draft → Apply` transaction, its single undo step, Automation's `CropChange` step, and all `lutty-cli picture crop` commands are unchanged; only when a draft begins and ends changes. Choosing **Discard** records no edit or undo entry. The mode bar is view-only and never renders into export or Save Frame. **Cross-file updates needed:** update `README.md:72` ("Opening Picture enters crop editing…") and guided tutorials targeting `applyCrop` ([98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Switching to Picture on a photo or video shows the clean delivered frame with zero handles and no playback pause.
  - Clicking `Edit Crop` or pressing `C` shows handles, opens Crop & Framing, and displays the mode bar; moving a handle adds the `●` Modified dot and emphasises `Apply Crop`.
  - Leaving Picture or clicking another file with a dirty draft shows `Apply / Discard / Keep Editing`; clicking Discard restores the prior crop with no undo entry.
  - Pressing Play during a draft plays the video without committing; Enhance / AI Clean Up / Save Frame / Compare are disabled with `"Apply or cancel the crop first"`.

---

### UX-060 — One meaning of zoom; viewer zoom always available

- **Sources:** `F-picture-02`; `plan97-§7` · Evidence: `PicturePanel.swift:96-106`, `WorkspaceShortcuts.swift:644-656`, `Viewer.swift:728-730`, `StabilisationControls.swift:257,455,457`, `ax/video-picture.txt`.
- **Extends:** [Plan 56](56-one-preview-area-and-custom-layout.md) (controls row); [Plan 60](60-scopes-LATER.md) (viewer bar placement per O-17); [Plan 41](41-stabilisation-NEXT.md) (`Max Zoom` label); [Plan 97](97-ui-polish-pass-LATER.md) §7 Viewer; coordinates directly with [Plan 66](66-transport-and-preview-UI-NEXT.md) (`UX-025`, `UX-030`).
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - **Separate the three "zooms":**
    1. **Viewer Zoom (view-only, never exported):** Remove the Zoom slider and Fit button from the Picture inspector (retiring `picture.viewer` in `UX-061`) and mount them beside **Compare** in the transport's **Preview** group on every tab (O-17, sharing the readout slot with [66](66-transport-and-preview-UI-NEXT.md) `UX-030`). Provide **Zoom to Fit** (`1`), **Actual Size** (`2`) and a compact slider/popover. Never format Fit as bare `"100%"` — format honestly as **`"Fit"`**, **`"100% (actual pixels)"`**, or **`"240% of fit"`** (allowing values below 1.0× when Actual Size of a small source is smaller than Fit). Tooltip (O-18): `"Zoom — Changes only what you see, never the exported picture. 1 Fit · 2 Actual Size · 0 toggles."`
    2. **Geometry Scale → `Crop Scale`:** Rename Geometry **Scale** to **Crop Scale**, move it into **Crop & Framing** (`UX-064`), and format its readout with pixel consequence: **`"200% · 1920 × 1080 kept"`**.
    3. **Stabilisation Max Zoom → `Max Crop-In`:** Rename **Max Zoom** to **Max Crop-In** throughout `StabilisationControls.swift`, including the drift warnings at lines 455 and 457.
  - **View zoom works while cropping:** Remove the crop-mode disable guards on the zoom slider (`PicturePanel.swift:106`), the `2` key (`WorkspaceShortcuts.swift:644-656`) and the forced `zoom = 1` override in `Viewer.swift:729` (keeping handles mapped in canvas coordinates so edges stay grabbable when magnified). **`⌘`-scroll and `⌘`-pinch** zoom the viewer; a **plain pinch** on the crop box resizes the crop, and the crop mode bar / tooltip notes this. *(Fallback only if hit-testing/rendering hits an insurmountable platform constraint: keep the control enabled and have it explain `"Apply or cancel the crop to zoom the view."`)*
  - **Rail tooltip cleanup:** Drop `"and adjust the viewer zoom"` from `lutty.rail.picture`'s tooltip.
  - View-menu items (`Zoom to Fit`, `Actual Size`) are wired in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) (`UX-023`).
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (old Viewer section lines 94–106, Scale slider line 73), `../Sources/LuttyApp/PreviewOverlays.swift` (Preview group zoom control), `../Sources/LuttyApp/Viewer.swift` (forced zoom reset line 728–730, pinch/scroll gesture routing), `../Sources/LuttyApp/WorkspaceShortcuts.swift` (`zoomToActual()` line 644, `fit()` line 653), `../Sources/LuttyApp/WorkspaceFraming.swift` (`cropScale` line 236), `../Sources/LuttyApp/StabilisationControls.swift` (`Max Zoom` lines 257, 455, 457).
- **CLI, Automation and undo:** Viewer zoom remains pure view state outside undo and Automation. Crop Scale and Max Crop-In keep their stored fields, undo behaviour and CLI flags (`picture` scale, `picture stabilize --max-zoom`); only display labels change, and `CLI.md` maps them. Move the command-palette target `viewerZoom` from `picture.viewer` to the transport Preview group.
- **Acceptance checks:**
  - Viewer zoom is accessible from the transport Preview group on every editing tab; Fit reads `"Fit"` (never `"100%"`); pressing `2` reads `"100% (actual pixels)"`.
  - While `cropEditing == true`, `⌘`-scroll / `2` / slider magnify the canvas with crop handles remaining aligned and draggable; plain pinch resizes the crop box.
  - Crop Scale reads `"200% · W × H kept"` inside Crop & Framing; Stabilisation reads `"Max Crop-In"` including in drift warnings.
  - `⌘K` jump to `viewerZoom` focuses/highlights the transport zoom control without opening Picture.

---

### UX-061 — Order Picture by frequency

- **Sources:** `F-picture-03` · Evidence: `LuttySectionRegistry.swift:117-129`, `PicturePanel.swift:94-130`, `crops/video-picture--inspector.png`, `ax/video-picture--expanded-p1.txt`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §2; [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md) stages 3–4 (line 68); [Plan 84](84-instagram-safe-zones-NEXT.md) placement table (`Picture › Viewer` moves to `Crop & Framing`).
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Reorder Picture's inspector sections by task frequency while keeping the existing `LuttyDisclosure` style:
    1. **Crop & Framing** — **starting section** open on first visit and after Reset UI (O-1). Holds the destination strip and reordered ratio grid (`UX-062`), saved per-ratio crops (`UX-063`), Rotate/Flip, Straighten and Crop Scale (`UX-064`), and Guides (`UX-065`).
    2. **Perspective & Lens** — promoted out of Geometry to its own top-level section (Vertical, Horizontal, Optical Distortion, Vignetting, Fringing, Anamorphic Stretch, plus RAW Lens Profile at the top for RAW stills per `UX-067`).
    3. **Retouch** — normal disclosure (no longer `.tool` auto-entry, `UX-066`).
    4. **Depth Effects** — staged Background Blur & Atmospheric Haze ahead of Fine-Tune (`UX-066`), plus Cinematic Focus on Cinematic clips (`UX-253`).
    5. **Stabilisation** — stays last (`146323e`), visible and disabled with `"Video only"` on stills (O-20).
  - **Retire the Viewer section (`picture.viewer`):** Viewer Zoom moves to the transport (`UX-060`); Safe-Zone Guide moves to Crop & Framing › Guides (`UX-065`); **Reset Viewer** retires with the section (its two jobs become Zoom to Fit and Safe-Zone Guide = Off). Remove the retired `"Exposure, color and detail are Style Controls in Styles."` signpost and its `"Open Style Controls"` button (`PicturePanel.swift:113-125`).
  - Closed headers show UXP-3 summaries (`UX-068`), and every section-header tooltip describes what the section does (UXP-8 / `UX-003`), never `"Expands this section."`.
- **Code anchors:** `../Sources/LuttyApp/LuttySectionRegistry.swift` (`picture` section list lines 117–129 — remove `.tool` from `picture.retouch`, retire `picture.viewer`, promote `picture.perspective` / keep `picture.geometry` migration), `../Sources/LuttyApp/PicturePanel.swift` (`PicturePanel` body lines 54–130), `../Sources/LuttyApp/WorkspaceSectionResets.swift` (retire `Reset Viewer`), `../Sources/LuttyCore/SettingsMigration.swift` (or persisted section-state migration).
- **CLI, Automation and undo:** No edit-model change. Keep stable section IDs (`picture.crop`, `picture.retouch`, `picture.depth`, `picture.stabilisation`) and migrate `picture.geometry` / `picture.perspective` / `picture.viewer` cleanly in `SettingsMigration` so persisted user collapse state, command-palette targets (`viewerZoom`, `safeZoneGuide`), tutorials, and CLI `ui` commands keep working.
- **Acceptance checks:**
  - Fresh visit to Picture (and Reset UI) opens **Crop & Framing** only, with **Perspective & Lens**, **Retouch**, **Depth Effects**, and **Stabilisation** collapsed below it in that exact order.
  - No `Viewer` section and no `"Style Controls"` signpost remain on Picture.
  - `Scripts/test_section_inventory.py` passes with updated Picture section IDs; palette jumps to `viewerZoom` and `safeZoneGuide` land on their new homes.

---

### UX-062 — Destinations before ratios

- **Sources:** `F-picture-04` · Evidence: `Grade.swift:113-127`, `PicturePanel.swift:4-22,186-226`. (The sub-claim putting the safe-zone guide inside the ratio's undo step is excluded per Plan 84:62 — guides stay view-only.)
- **Extends:** [Plan 84](84-instagram-safe-zones-NEXT.md) (Follow Export Preset resolver); [Plan 87](87-instagram-presets-and-preflight-NEXT.md) (Instagram presets; Feed 4:5 vs 3:4 settled here); [Plan 59](59-photo-and-video-export-presets-NEXT.md); [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md).
- **Pattern:** UXP-15 Destination-first output ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)); UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - **One-row destination strip above the ratio grid:** Lead Crop & Framing with five named destinations matching Export's Social & Messaging presets (UXP-15):
    **`Original · Instagram Feed 4:5 · Instagram Reel/Story 9:16 · YouTube 16:9 · Square Post 1:1`**
    - Picking a destination makes **one undoable ratio edit** and loads that ratio's saved per-ratio crop if one exists (`UX-063`).
    - As a **separate view-only side effect** outside undo and Automation, picking an Instagram destination also switches the shared `Safe-Zone Guide` (`UX-117`) to that destination's matching guide (e.g. `Instagram Reel` for Reel/Story, `Instagram Grid Crop` for Feed 4:5), while leaving the default guide **Off** until chosen (O-11).
    - Include a quiet caption directly beneath the strip stating the cross-tab contract: **`"Export will offer the matching preset."`** Picture never changes Export's active preset silently.
    - This settles Plan 87's open question by leading the destination strip with **Instagram Feed 4:5** while keeping `3:4` (`Feed 3:4` / Instagram portrait) clearly labelled in the ratio grid right below it.
  - **Shape-ordered ratio grid (all 14 ratios kept):** Reorder the tile grid visually from `Original`, then portrait tall → square → landscape:
    `Original`, `9:16`, `2:3`, `5:7`, `3:4`, `4:5`, `1:1`, `5:4`, `4:3`, `3:2`, `16:9`, `2:1`, `2.39:1`, and `Custom` last.
    - Where tile width allows, show the existing friendly `displayName` under the ratio (`"4:5 · Social portrait"`, `"9:16 · Vertical video"`, `"16:9 · Widescreen"`).
    - Give every ratio tile its own specific O-18 tooltip instead of repeating one boilerplate sentence.
  - **Label Swap Orientation (UXP-11):** Give the icon-only Swap Orientation button the visible text label **`Swap`** beside its glyph.
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (friendly `displayName` lines 4–22, grid rendering lines 186–240, Swap button), `../Sources/LuttyCore/Grade.swift` (`FrameCrop` enum lines 113–127 — keep raw values and declaration compatibility; define display order separately in UI), `../Sources/LuttyApp/WorkspaceInstagram.swift` (`safeZoneGuideBinding()`).
- **CLI, Automation and undo:** Picking a destination commits the same single undoable, Automation-recorded framing edit as tapping a ratio tile. Switching the Safe-Zone Guide stays pure view state (not undoable, not recorded, never exported). `FrameCrop` raw values and CLI `--aspect` identifiers are unchanged (an optional CLI `--destination` alias may be added as a non-breaking convenience).
- **Acceptance checks:**
  - Destination strip renders above the ratio grid with the five settled destinations and `"Export will offer the matching preset."`.
  - Clicking `Instagram Reel/Story 9:16` applies a 9:16 ratio in one Undo step, loads any saved 9:16 variant, sets the shared Safe-Zone Guide to Instagram Reel (undoing the ratio does not undo the view-only guide), and leaves Export's preset untouched.
  - Ratio grid displays in shape order (`Original`, tall portrait → square → wide landscape, `Custom` last) with friendly names and unique tooltips.
  - Swap button displays icon + `"Swap"`.

---

### UX-063 — Show saved per-ratio crops up front

- **Sources:** `F-picture-05` · Evidence: `PicturePanel.swift:213,292-295,326-328`, `WorkspaceFraming.swift:176`, `Grade.swift:264`, `GEOMETRY-PLANS.md:155`. (The F-05 sub-claim shrinking the button to icon-only once saved is excluded per UXP-11 / O-9.)
- **Extends:** [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md) line 155 ("Crop variants per delivery aspect" — finishes the unshipped tile dot); coordinates with [Plan 74](74-export-and-batch-UI-NEXT.md) (`UX-107`) for the Export-side mirror.
- **Pattern:** UXP-15 Destination-first output ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)); UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)); UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **Titled save button:** Replace the icon-only bookmark button with a titled button reading **`Save Crop for 9:16`** (substituting the active ratio). Once a saved crop already exists for that ratio, the title changes to **`Update Saved 9:16 Crop`** (never shrinking back to icon-only).
  - **Disabled reason on Original (UXP-9):** When the active ratio is Original, disable the button with the explicit inline/tooltip reason **`"Original always uses the full frame."`**
  - **Always-visible Saved Crops row:** Render the **Saved Crops** row whenever Crop & Framing is open (removing the `if !keys.isEmpty` hide guard). When empty, display the teaching empty state (UXP-14): **`"No saved crops yet. Frame a ratio, then Save Crop for… Exports at that ratio will reuse it."`**
  - **Planned tile dots:** Add the small saved-crop indicator dot to any ratio tile (and matching destination pill) that holds a saved variant, with tooltip **`"Saved crop · Click to load it."`**
  - **Inline staged-draft notice:** Saving a crop variant while an unapplied crop draft is open displays **`"Will be saved when you apply the crop."`** directly below the row, instead of sending the notice only to the status line (`WorkspaceFraming.swift:176`).
  - **Export-side mirror (built with [74](74-export-and-batch-UI-NEXT.md) `UX-107`):** When an export preset matches a saved variant via the existing 2% aspect-tolerance rule (`Grade.swift:264`), Export displays **`"Using your saved 9:16 crop — Edit in Picture"`** with a jump button and a tooltip explaining the 2% matching rule.
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (`presetTile` line 213, save-variant button lines 292–295, `Saved Crops` row lines 326–328), `../Sources/LuttyApp/WorkspaceFraming.swift` (staged save line 176), `../Sources/LuttyCore/Grade.swift` (2% variant matching rule line 264).
- **CLI, Automation and undo:** No model change. Variants already persist, undo as one history step each, round-trip through Portable Recipes and CLI, and feed Export's `aspect: set` path.
- **Acceptance checks:**
  - Opening Crop & Framing on a clean file displays the Saved Crops empty-state message and a disabled Save button with `"Original always uses the full frame."`.
  - Choosing 9:16 enables `Save Crop for 9:16`; saving adds the dot to the 9:16 tile, switches the button to `Update Saved 9:16 Crop`, and lists 9:16 in Saved Crops.
  - Saving during an unapplied crop draft displays `"Will be saved when you apply the crop."` inline below the row.

---

### UX-064 — Group rotate, straighten and lens; one commit rule

- **Sources:** `F-picture-06` · Evidence: `PicturePanel.swift:71,375,449-452`, `WorkspaceFraming.swift:403`, `GEOMETRY-PLANS.md:68`.
- **Extends:** [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md) Implementation stages 3–4 (line 68); [Plan 97](97-ui-polish-pass-LATER.md) §7 (coalesced slider undo).
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)); UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)); UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **One framing home:** Move Rotate/Flip, Straighten and **Crop Scale** (`UX-060`) out of Geometry into **Crop & Framing**, directly beneath the ratio grid (matching `GEOMETRY-PLANS.md:68`).
    - Render orientation buttons as one compact labelled row: **`Rotate ⟲ ⟳ · Flip ↔ ↕`** (text group labels paired with clear icon pairs, UXP-11), followed by the **Straighten** and **Crop Scale** sliders.
    - **Perspective & Lens** becomes the only advanced geometry section (`UX-061`), removing the old two-level Geometry → Perspective & Lens nesting.
  - **One commit rule (O-14):** Straighten, Rotate, Flip, Crop Scale, and Perspective & Lens edits **apply live**.
    - Each button click is one undo step (`"Rotate Right"`, `"Flip Horizontal"`), and each slider drag coalesces into one undo step (`"Straighten"`, `"Adjust Crop Scale"`).
    - **Only the crop box** is a draft with Apply/Cancel (`UX-059`). Moving a geometry slider no longer calls `beginCrop()` (`PicturePanel.swift:449-452`).
    - If the user adjusts Straighten/Rotate/Flip/Lens *while* a crop draft is open, `applyFramingMutation` commits the live geometry change immediately and carries the draft crop rectangle along inside the rotated quad so the crop box stays a pending draft.
  - **First-drag Straighten explanation:** On the first Straighten drag on a file, display **`"The crop shrinks to avoid empty corners."`** directly beneath the Straighten slider (explaining the carried-crop quad shrinkage).
  - **Quiet Anamorphic Stretch:** Keep Anamorphic Stretch below Optical Distortion inside Perspective & Lens, and hide its `1×–2×` desqueeze chips until stretch ≠ `1.0` or the file's container declares non-square pixels (applied identically to stills and video).
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (Geometry controls lines 71, 375, slider auto-`beginCrop()` lines 449–452), `../Sources/LuttyApp/WorkspaceFraming.swift` (`applyFramingMutation` line 403, `CarriedCrop`), `../Sources/LuttyApp/LuttySectionRegistry.swift`.
- **CLI, Automation and undo:** Rotate and Flip already commit live outside a draft; now they and all geometry sliders commit live even when a crop draft is open, each as its own coalesced undo step. History labels (`"Rotate Right"`, `"Straighten"`, etc.) and Automation's `CropChange` step must record the exact final values. CLI `picture` geometry commands are unchanged. Check guided-tutorial undo/step counts ([98](98-help-and-tutorials-pass-UI-NEXT.md)) and note the live-commit change in release notes.
- **Acceptance checks:**
  - Dragging Straighten on a calm Picture tab tilts the image live without opening crop handles or requiring Apply, and produces one coalesced `"Straighten"` undo entry.
  - Dragging Straighten the first time on a file shows `"The crop shrinks to avoid empty corners."` under the slider.
  - Rotating or straightening while a crop draft is open commits the geometry step live while keeping the crop draft open and fitted inside the rotated frame.
  - Anamorphic `1×–2×` chips are hidden on standard square-pixel photos and clips until stretch ≠ `1.0`.

---

### UX-065 — One guides control with clear names

- **Sources:** `F-picture-07`; `plan84-risks-visual-clutter` · Evidence: `PicturePanel.swift:109,311`, `CropOverlay.swift:4-10`, `menus/video-picture--expanded-p1--safe-zone-guide.txt`.
- **Extends:** [Plan 84](84-instagram-safe-zones-NEXT.md) control table (lines 53–57) and placement row (`Picture › Viewer` moves to `Picture › Crop & Framing`).
- **Pattern:** UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)); UXP-15 Destination-first output ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)).
- **Severity:** major · **Effort:** S.
- **Experience change:**
  - Place one **Guides** group inside **Crop & Framing**, always visible whether or not a crop draft is open, with two clearly named rows:
    1. **Composition Guide** (renamed from Overlay Guide): `Rule of Thirds` / `Golden Ratio` / `Grid` / `Diagonals` / `Crosshair` / **`Broadcast Margins`** (renamed from `Safe Area` so it never collides with Instagram safe zones) / `Off`. Can be changed before entering crop editing; its lines draw while a crop draft is open, as today.
    2. **Safe-Zone Guide:** The one global shared control (`UX-117`, O-11), identical in name and values to its mirrors in Text, Export › Output Settings › Framing, and View › Safe-Zone Guides: `Off` / `Follow Export Preset` / `Instagram Reel` / `Instagram Story` / `Instagram Grid Crop`. Default remains **Off** (O-11).
  - Tooltips (O-18):
    - `"Composition Guide — Draws lines to help place the subject while cropping. View only."`
    - `"Safe-Zone Guide — Shows where Instagram's buttons and captions cover the picture, so titles and faces stay clear. View only; never exported."`
  - Ship alongside `UX-059` so Composition Guide is no longer trapped behind an active crop draft.
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (Overlay Guide line 311, Safe-Zone Guide line 109), `../Sources/LuttyApp/CropOverlay.swift` (`CropGuideOverlay` enum lines 4–15, rename `"Safe Area"` display string to `"Broadcast Margins"`).
- **CLI, Automation and undo:** Both guides are pure view preferences — not undoable, not recorded by Automation, never rendered into export or Save Frame ([Plan 84](84-instagram-safe-zones-NEXT.md):62). Keep the `editing.crop.guide` setting slug, `CropGuideOverlay` stored case raw value, and `ui action safe-zone-guide` unchanged.
- **Acceptance checks:**
  - Opening Crop & Framing at rest shows the **Guides** group with **Composition Guide** and **Safe-Zone Guide**.
  - Composition Guide lists `Broadcast Margins` (never `Safe Area`) and persists across crop sessions.
  - Changing Safe-Zone Guide here immediately updates Text, Export and `View › Safe-Zone Guides`.

---

### UX-066 — Retouch and Depth as explicit tools; a retouch list

- **Sources:** `F-picture-08`, `L-complex-state-07`; `plan14-experience` · Evidence: `RetouchControls.swift:102-117,665-812`, `LuttySectionRegistry.swift:120-121`, `WorkspaceRetouch.swift:324-349`, `DepthEffectsControls.swift:35-95`, `Workspace.swift:1339`. (Per TRIAGE §8.1, `Retouch Layers (n)` with eye/select/reorder/delete/Video Range already exists inside `RetouchControls.swift:665-812` but renders only while Retouch is active; this item exposes it at rest and adds the missing summaries/centring/numbering.)
- **Extends:** [Plan 14](14-retouch-brushes-NEXT.md); [Plan 11](11-depth-effects-NEXT.md); [Plan 97](97-ui-polish-pass-LATER.md) §Why.
- **Pattern:** UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)); UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)); UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **Retouch — explicit tool entry & always-accessible edit list:**
    1. Expanding the **Retouch** section no longer calls `beginRetouch()` (UXP-1, UXP-4). Remove `.tool` coupling from `LuttySectionRegistry`.
    2. When Retouch is inactive, the expanded body shows a concise one-line description, **`Start Retouching`** (`H`), and the **Retouch Layers (n)** list if edits exist.
    3. Starting Retouch while a changed crop draft is pending triggers the O-4 choice (`Apply / Discard / Keep Editing`). Clicking **Done** or pressing `Esc` returns to the calm Picture view — never automatically back into crop editing (`endRetouch(resumeCrop: false)`).
    4. While Retouch is active, the shared mode bar (UXP-4) reads **`"Retouching: Spot Healing · 4% — [Show Overlays] [Done] (Esc)"`** (reflecting the active tool and unified displayed size from `UX-214`).
    5. Always render the existing `"Retouch Layers (n)"` list (visibility eye, select, reorder, delete, opacity, Video Range) whenever the Retouch section is expanded, whether or not the tool is active. Upgrade each row with a concise parameter summary (e.g. `"Dodge · Midtones · 60%"`, `"Spot Heal · 4%"`), centre/reveal the edit's overlay on canvas when clicked, number canvas overlays to match row order, and format the collapsed section header as **`"6 edits"`** (blank when 0).
  - **Depth Effects — staged disclosure & Pick Focus mode bar:**
    1. Lead Depth Effects with two simple task rows:
       - **`Background Blur`**: segmented control **`Off | Light | Strong`** (mapping to Blur `0% / 35% / 70%` with `Auto` foreground focus — `"Light"` avoids clashing with Auto Adjust's `"Subtle"` method).
       - **`Atmospheric Haze`**: single **`Amount`** slider.
    2. Move Focus, Focus Range, Bokeh Options and Haze tuning under nested disclosures opened by **`Fine-Tune`** (or automatically when choosing Pick Focus / Manual).
    3. On video clips, show **Analyse Shot** / **Analyse Clip** only once Blur or Haze is above zero (`UX-067` sets their consequence labels).
    4. **Pick Focus (`F`)** enters an explicit mode with its own shared mode bar: **`"Picking Focus — click the subject (Esc)"`**, rather than silently cancelling a crop draft (`Workspace.swift:1339`); starting Pick Focus with a dirty crop draft honours O-4.
- **Code anchors:** `../Sources/LuttyApp/RetouchControls.swift` (auto-begin lines 108–117, header count lines 102–105, `Retouch Layers` list lines 665–812), `../Sources/LuttyApp/WorkspaceRetouch.swift` (`beginRetouch()` line 324, `endRetouch(resumeCrop:)` line 341), `../Sources/LuttyApp/LuttySectionRegistry.swift` (`picture.retouch` line 121), `../Sources/LuttyApp/DepthEffectsControls.swift` (`DepthEffectsControls` line 9), `../Sources/LuttyApp/Workspace.swift` (Pick Focus / crop coupling lines 1337–1348).
- **CLI, Automation and undo:** Retouch strokes, list visibility/reorder/delete actions (each one undo & Automation step), depth keyframes, `picture retouch` / `depth` CLI commands and Portable Recipe versions are untouched. `Background Blur` (`Off / Light / Strong`) writes ordinary Blur/Auto-focus values so it stays undoable, Automation-recorded and CLI-reachable. Mode bars are view-only. Update the `H` shortcut and any tutorial expanding Retouch to land on `Start Retouching` ([98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Expanding Retouch on an edited clip does not activate the brush cursor or alter a crop; it shows `Start Retouching (H)` and the numbered edit list with parameter summaries.
  - Clicking a row highlights/centres its numbered overlay; toggling its eye bypasses it in one Undo; collapsing/leaving Retouch never re-enters crop mode.
  - Opening Depth Effects shows `Background Blur` (`Off | Light | Strong`) and `Atmospheric Haze` (`Amount`) above a collapsed `Fine-Tune` disclosure; Analyse Shot/Clip stays hidden on video until Blur or Haze > 0.
  - Pressing `F` / Pick Focus displays `"Picking Focus — click the subject (Esc)"` in the mode bar.

---

### UX-067 — Photo and video show their real differences

- **Sources:** `F-picture-09` · Evidence: `StabilisationControls.swift:50-51,71`, `PicturePanel.swift:424`, `RetouchControls.swift:783-812`, `shots/photo-picture.png`, `shots/photo-picture--expanded-p3.png`. (F-09's proposal to omit Stabilisation on stills is superseded by O-20; per-edit Video Range already shipped in `51350bf`.)
- **Extends:** [Plan 41](41-stabilisation-NEXT.md) (supersedes its earlier "hidden for stills" note per O-20); [Plan 11](11-depth-effects-NEXT.md) (video depth analysis); [Plan 14](14-retouch-brushes-NEXT.md) Stage 4 (timed strokes).
- **Pattern:** UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)).
- **Severity:** major · **Effort:** S.
- **Experience change:**
  - **Stabilisation on stills (O-20, O-21):** Keep Stabilisation visible at the bottom of Picture on stills, disabled with **`"Video only"`** in its header (no expandable dead body paragraph). Tooltip (O-18): `"Stabilisation — Works on video clips. Select a video to use it."` Its `↺` header arrow stays present and dimmed with `"Nothing to reset"` (O-21).
  - **RAW Lens Profile promoted:** On RAW files (e.g. `.arw`), move **RAW Lens Profile** from the bottom checkbox of Perspective & Lens to the section's **first line**, reading **`"Lens Profile from This RAW File: On"`** (toggleable as today; it re-develops the RAW on change so its default must be inspectable immediately).
  - **Video-only Depth controls:** Omit **Analyse Shot / Analyse Clip** and **Add Focus Keyframe** on stills (there is no temporal axis to act on). On video clips (once Blur or Haze > 0 per `UX-066`), label the buttons by consequence in en-GB:
    - **`Analyse Shot`** — subtitle/tooltip: `"Faster; may flicker at cuts."`
    - **`Analyse Clip`** — subtitle/tooltip: `"Steadier across cuts."`
  - **Anamorphic chips:** Follow `UX-064`'s rule on stills and video alike.
  - **Timed Retouch discoverability on video:** After the user paints their first retouch stroke on a video clip, show a one-time inline hint inside Retouch: **`"This edit applies to the whole clip. Change it in the edit's row."`** pointing directly to the existing per-edit `Video Range` (`Full Clip / Use Playhead`) control (`RetouchControls.swift:783-812`).
- **Code anchors:** `../Sources/LuttyApp/StabilisationControls.swift` (still disabled header lines 50–51, 71), `../Sources/LuttyApp/PicturePanel.swift` (`RAW Lens Profile` line 424), `../Sources/LuttyApp/DepthEffectsControls.swift` (`Analyse Shot` / `Analyse Clip`, focus keyframes), `../Sources/LuttyApp/RetouchControls.swift` (Video Range lines 783–812, first-stroke video hint).
- **CLI, Automation and undo:** No edit-model changes. Palette and CLI targets for Stabilisation continue to report `"Video only"`, and `lutty-cli picture stabilize` on a still continues to return `E_MEDIA`. RAW Lens Profile keeps its value and undo behaviour.
- **Acceptance checks:**
  - On a RAW still, Stabilisation renders as a single disabled header (`"Video only"`, non-expanding, dimmed `↺`); Perspective & Lens opens with `"Lens Profile from This RAW File: On"` as its first row; video-only Depth buttons do not appear.
  - On a video clip with Depth Blur > 0, `Analyse Shot` and `Analyse Clip` carry their consequence copy; painting the first Retouch stroke shows the one-time Video Range hint.

---

### UX-068 — Picture at rest says what changed and what you'll get

- **Sources:** `F-picture-11` · Evidence: `PicturePanel.swift:56,71`, `CropOverlay.swift:59`, `menus/video-picture--expanded-p1--auto-frame-options.txt`, `WorkspaceFraming.swift:386`, `crops/video-picture--inspector.png`. (F-11's "hide reset icons at default" is excluded per O-21.)
- **Extends:** [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md) §Auto Frame Principles (line 81: "It says what it did"); [Plan 87](87-instagram-presets-and-preflight-NEXT.md) (upscale preflight line 44); [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B2 rule 2.
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)); UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)).
- **Severity:** major · **Effort:** S.
- **Experience change:**
  - **Derived UXP-3 collapsed-header summaries (blank at default, `↺` always present and dimmed at default per O-21):**
    - **Crop & Framing:** e.g. `"9:16 · 1080 × 1920"`, appending `"· Straightened 1.8°"` (or `"· Rotated 90°"`) when framing geometry is non-default.
    - **Perspective & Lens:** `"Adjusted"` when any perspective, distortion, vignetting, fringing or stretch value is non-default.
    - **Retouch:** `"6 edits"` (singular `"1 edit"`, blank when 0).
    - **Depth Effects:** names the active effects, e.g. **`"Blur 35% · Haze"`** (replacing generic `"Active"`).
    - **Stabilisation:** keeps existing `"112% zoom"` / `"Stale"` / `"Video only"`.
  - **Persistent pixel readout & upscale preflight during crop:** Replace the transient 0.9 s fading pixel badge (`CropOverlay.swift:59`) with a persistent readout inside Crop & Framing while cropping: **`"Keeping 1080 × 1920 of 3840 × 2160"`**. Whenever the kept width falls below the active export preset's width (reusing Plan 87's preflight check), display an inline warning beneath it: **`"Below Instagram Reel's 1080 px width; export will upscale."`**
  - **Pinned Auto Frame explanation:** After running **Auto Frame**, pin its one-line reason (`suggestion.reason` / `advice.summary`) directly beneath the Auto Frame button alongside **Apply** and **Undo** until the draft settles (fulfilling `GEOMETRY-PLANS.md:81`). Keep the VoiceOver announcement via the status/info system.
  - **Plain-outcome Auto Frame split menu:** Rename the split menu's tier items to outcomes:
    - **`Level, Frame and Compose`**
    - **`Level Horizon Only`**
    - **`Find Inner Frame Only`**
    - **`Recompose Around Subject Only`**
  - Tab-level Edits summary line and rail edited dot come automatically from `UX-004` ([65](65-ux-foundations-UI-NEXT.md)) and mirror in the info area (`UX-132`).
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (section headers lines 56, 71; Auto Frame menu & readout), `../Sources/LuttyApp/CropOverlay.swift` (fading pixel badge line 59), `../Sources/LuttyApp/DepthEffectsControls.swift` (`"Active"` detail line 88), `../Sources/LuttyApp/WorkspaceFraming.swift` (Auto Frame reason line 386).
- **CLI, Automation and undo:** Derived display state only — nothing stored. Auto Frame's Apply and Undo use the existing pending-suggestion undo path; upscale note reuses Plan 87's core preflight helper.
- **Acceptance checks:**
  - Every Picture section header is blank at default with a dimmed `↺` (`"Nothing to reset"`), and displays its exact UXP-3 summary once edited.
  - Dragging a crop shows persistent `"Keeping W × H of SW × SH"` inside Crop & Framing (no 0.9 s disappearance) and shows the upscale note when below the active export preset's width.
  - Running Auto Frame pins its explanation with Apply and Undo directly beneath the Auto Frame button until settled; the split menu shows the four outcome labels.

---

### UX-069 — Stabilisation: settings before analysis, with a preview of the crop

- **Sources:** `F-picture-10` · Evidence: `StabilisationControls.swift:102-137,219`, `Viewer.swift:722-725`, `CropOverlay.swift:105`, `Stabilisation.swift:66`, `shots/video-picture--expanded-p4.png`.
- **Extends:** [Plan 41](41-stabilisation-NEXT.md) §Exact controls (revises the `idle` row) and §Where it lives; [GEOMETRY-PLANS.md](../GEOMETRY-PLANS.md):162.
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)); UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **Pre-analysis controls & cost feedforward (revises Plan 41 idle state):** In Stabilisation's idle state (on video clips), render the ready-state controls directly beneath **Stabilise Video** — **Mode** (`Smooth | Tripod`), **Strength**, **Max Crop-In** (`UX-060`) and **Framing** — readable but disabled with one shared UXP-9 reason (`"Run Stabilise Video to adjust"`), plus one feedforward line built from `StabilisationSettings.defaultMaxZoom` (`1.25` → `125%`):
    **`"Steadies handheld shake by zooming in up to 125% (Max Crop-In, adjustable after analysis). Smooth keeps pans; Tripod locks the frame."`**
    Also state briefly that analysis runs as a background job while settings remain undoable. Once analysis finishes, the controls enable in place with zero layout jump.
  - **Truthful crop preview on a stabilised clip:** While a crop draft is open on a stabilised clip, render the **stabilised warp at the playhead** instead of switching stabilisation off (`Viewer.swift:722-725`), so reframing matches exported framing pixel for pixel. *(Fallback only if per-frame warp during interactive drag proves too costly: label the cyan dashed safe-area rectangle on canvas **`"Stabilised area — framing outside it may show edges"`** and add a press-and-hold **`Preview Stabilised`** button to the crop mode bar.)*
  - Preserve the existing collapsed header summary (`"112% zoom"`, `"Stale"`) and the `Stale` / `Reanalyse` states unchanged.
  - Playback during a crop draft previews the draft without committing (`UX-059`, replacing `WorkspacePlayback.swift:397-399`).
- **Code anchors:** `../Sources/LuttyApp/StabilisationControls.swift` (idle view lines 102–137, ready controls line 219), `../Sources/LuttyCore/Stabilisation.swift` (`defaultMaxZoom` line 66), `../Sources/LuttyApp/Viewer.swift` (stabilisation disabled during crop lines 722–725), `../Sources/LuttyApp/CropOverlay.swift` (cyan safe-area rectangle line 105), `../Sources/LuttyApp/WorkspacePlayback.swift` (lines 397–399).
- **CLI, Automation and undo:** Analysis remains a cancellable background job outside undo; settings stay undoable (`"Adjust Stabilisation"` with coalescing keys), Automation-recorded and reachable via `lutty-cli picture stabilize` (`--max-zoom` keeps its CLI flag name; `CLI.md` maps it to Max Crop-In). Rendering the stabilised warp during crop editing strengthens preview/export parity.
- **Acceptance checks:**
  - Expanding Stabilisation on an unanalysed clip shows `Stabilise Video`, the feedforward copy using `defaultMaxZoom` (`125%`), and the disabled Mode / Strength / Max Crop-In / Framing controls; after analysis they enable in place without jumping.
  - Entering Edit Crop on a stabilised clip shows the stabilised warp at the playhead (or, if fallback is used, the labelled cyan area plus hold-to-preview `Preview Stabilised` in the mode bar) and pressing Play previews without committing.

---

### UX-117 — Safe-zone guide: one setting, one control, follows the destination

- **Sources:** `G-audio-text-11`, `F-picture-07` (part), `I-batch-export-06` (part), `F-picture-04` (part); `plan84-where-it-lives`, `plan84-controls-show-grid-crop` · Evidence: `WorkspaceInstagram.swift:12`, `TextPanel.swift:72`, `PicturePanel.swift:109`, `ExportPanel.swift:252`, `LuttyApp.swift:103`.
- **Extends:** [Plan 84](84-instagram-safe-zones-NEXT.md) §Experience › Controls and Behaviour rules; coordinates with [73](73-audio-and-text-UI-NEXT.md) (Text) and [74](74-export-and-batch-UI-NEXT.md) (`UX-101`, Export).
- **Pattern:** UXP-15 Destination-first output ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)).
- **Severity:** major · **Effort:** S.
- **Experience change:**
  - Keep **Safe-Zone Guide** bound to one global view-only setting (`layout.safeZoneGuide` via `safeZoneGuideBinding()`, default **Off** per O-11), presenting the exact same label and option list everywhere framing is decided:
    **`Safe-Zone Guide: Off · Follow Export Preset · Instagram Reel · Instagram Story · Instagram Grid Crop`**
  - **Three inspector homes + View menu + Command Palette:**
    1. **Picture › Crop & Framing › Guides** (moved out of the retired Viewer section, beside Composition Guide, `UX-065`).
    2. **Export › Output Settings › Framing** (coordinate with [74](74-export-and-batch-UI-NEXT.md) `UX-101`).
    3. **Text › Text Layers (quiet footer row)** — moved from the top of the section to a quiet row at the foot of Text Layers so it no longer reads as a per-layer property (coordinate with [73](73-audio-and-text-UI-NEXT.md)).
    4. Mirrored in **`View › Safe-Zone Guides`** (with `✓` checkmark) and **`⌘K`**.
  - **Unified tooltip (O-18) on every copy:** `"Safe-Zone Guide — Shows where Instagram's buttons and captions will cover your picture. One setting for every tab; never exported."`
  - **Surface overlaps where they matter:** When a guide is active, Text Layers' header area surfaces `safeZoneTextOverlaps` proactively: **`"Guide: Instagram Reel — 1 layer may be covered"`** (or `"Guide: Instagram Reel"` when clear).
  - Picture's destination strip (`UX-062`) sets the guide as view state beside its undoable ratio edit.
  - Re-point command-palette and tutorial anchors from `picture.viewer` to `picture.crop` › Guides.
- **Code anchors:** `../Sources/LuttyApp/WorkspaceInstagram.swift` (`safeZoneGuideBinding()` line 12, `safeZoneTextOverlaps`), `../Sources/LuttyCore/LayoutPreferences.swift` (`safeZoneGuide` line 139, default `.off`), `../Sources/LuttyApp/PicturePanel.swift`, `../Sources/LuttyApp/TextPanel.swift` (line 72), `../Sources/LuttyApp/ExportPanel.swift` (line 252), `../Sources/LuttyApp/LuttyApp.swift` (`View › Safe-Zone Guides` line 103), `../Sources/LuttyApp/SafeZoneOverlayView.swift`.
- **CLI, Automation and undo:** Pure view preference — not undoable, not recorded by Automation, never rendered into export or Save Frame ([Plan 84](84-instagram-safe-zones-NEXT.md)). Storage and `lutty-cli view safe-zone` / `ui action safe-zone-guide` are unchanged.
- **Acceptance checks:**
  - All three inspector placements (Picture › Crop & Framing › Guides, Export › Output Settings › Framing, Text › Text Layers footer) plus `View › Safe-Zone Guides` show identical names, options and tooltips and stay live-synced to `layout.safeZoneGuide`.
  - Default on fresh launch and after Reset UI is **Off**.
  - With Instagram Reel active and a bottom caption overlapping the bottom bar, Text Layers' header displays `"Guide: Instagram Reel — 1 layer may be covered"`.

---

### UX-214 — Retouch uses the same brush language as the style brush

- **Sources:** `plan34-slice4` (Retouch row geometry & `editing.retouch.*` defaults), `plan34-A8` (brush unit mismatch), `plan34-owner-decision-1` (size unit) · Evidence: `RetouchControls.swift:285-292` (diameter as share of long edge) vs [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §C1 (radius as share of shorter side).
- **Extends:** [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B5, §C1 and deferred Slice 4; [Plan 14](14-retouch-brushes-NEXT.md); implemented together with `UX-281` and coordinated with [Plan 96](96-settings-and-configuration-pass-UI-NEXT.md).
- **Pattern:** UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)).
- **Severity:** minor · **Effort:** M.
- **Experience change:**
  - **One displayed brush Size unit across Styles and Retouch:** Today `5%` in Retouch (diameter ÷ long edge) is a completely different on-screen circle from `5%` in the Style brush (radius ÷ shorter side). Unify the **display layer** of both brushes to **`Size = diameter as a share of the picture's shorter side`** (converting purely at the UI display/slider boundary so `5%` draws the exact same circle diameter on both tabs). State the unit clearly in both Size tooltips.
  - **Shared single-column row geometry:** Align `RetouchControls` tool options with `StyleBrushToolBlock`'s exact single-column layout (`65 pt` label column, `44 pt` value readout, identical slider travel) in the exact order **Size → Hardness → Feather or Opacity** (Retouch derives feather from hardness, so it shows Opacity where applicable and never a redundant Feather slider).
  - **Settings defaults (`editing.retouch.*`):** Add Retouch brush defaults (Size, Hardness, Opacity) under `Settings › Editing › Brushes` beside Style Brushes, with Restore Defaults and Plan 34's live-rebase rule (parameters the user has not manually moved follow live Settings changes). Tool-family grouping and unified Restore button are detailed in `UX-281`.
  - **Matching canvas cursor rings:** Both Style brush and Retouch brush draw the same outer and inner (hardness falloff) rings on the canvas.
- **Code anchors:** `../Sources/LuttyApp/RetouchControls.swift` (Size/Hardness/Opacity rows lines 285–340), `../Sources/LuttyApp/RetouchOverlayCursor.swift`, `../Sources/LuttyApp/StyleBrushToolBlock.swift` (or Styles brush slider block), `../Sources/LuttyApp/LuttySettingsPanel.swift` (`settings.editing.brushes` line 858), `../Sources/LuttyCore/SettingsRegistry.swift` (`editing.retouch.*` descriptors).
- **CLI, Automation and undo:** Display-layer conversion only — stored `RetouchStroke` / style mask radii and the CLI units of `lutty-cli picture retouch` and `style layers` stay bit-for-bit backwards-compatible; `CLI.md` documents the stored units beside the UI display definition. The new `editing.retouch.*` settings (`affectsRendering: false`) register in `SettingsRegistry` so `lutty-cli settings` reaches them and stay outside edit history.
- **Acceptance checks:**
  - Setting Size to `5%` on both a Style brush and a Retouch brush on the same 16:9 image renders an identical outer ring diameter on canvas.
  - Switching between Styles brush controls and Picture › Retouch shows identical label widths (`65 pt`), readout widths (`44 pt`), and slider alignment at 340 pt and 378 pt inspector widths.
  - Changing a Retouch brush default in Settings rebases untouched active parameters without overwriting sliders the user already moved.

---

### UX-253 — Cinematic Focus: shown only for Cinematic clips, with an explicit focus tool

- **Sources:** `plan94-cinematic-mode-video` · Evidence: no `CNAssetInfo` integration yet; waits on [Plan 94](94-macos-platform-apis-NEXT.md) Stage 7 and [Plan 11](11-depth-effects-NEXT.md) controls.
- **Extends:** [Plan 94](94-macos-platform-apis-NEXT.md) §Cinematic-mode video (Stage 7); [Plan 11](11-depth-effects-NEXT.md) (Depth Effects).
- **Pattern:** UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)); UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)); UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)).
- **Severity:** minor · **Effort:** M.
- **Experience change:**
  - **Hide on non-Cinematic media (UXP-9 hide rule):** Because Cinematic focus can never apply to stills or standard video, hide **Cinematic Focus** completely on non-Cinematic files.
  - **Presence on Cinematic clips:** When `CNAssetInfo` identifies a Cinematic-mode clip, show a **Cinematic Focus** group at the top of **Picture › Depth Effects**, carrying a `"From camera"` badge (matching Plan 94's camera-mattes marker) and a UXP-3 header summary: **`"Recorded focus · f/4.5"`** at default, or **`"Edited focus · 3 changes"`** once modified.
  - **Explicit focus tool (UXP-4, UXP-12):** Subject-tapping is an explicit canvas mode, never a stray click. Clicking **`Choose Focus Subject`** activates the tool and shows the mode bar: **`"Cinematic Focus: click a subject to focus from the playhead — [Done] (Esc)"`**. Entering with a dirty crop draft honours O-4.
  - **Aperture slider:** Provide an **Aperture** slider (`f/2.0`–`f/16` per clip range) with a subtle tick marking the camera's recorded aperture on the track.
  - **Timeline markers:** Display user focus changes as small markers on the video lane; right-clicking a marker opens its context menu to remove it (UXP-10 / UXP-12).
  - **Reset grammar (UXP-7):** Provide **`Revert to Recorded Focus`** (single undo step; tooltip `"Restores the camera's recorded focus decisions and aperture. ⌘Z undoes."`).
- **Code anchors:** `../Sources/LuttyApp/DepthEffectsControls.swift` (`DepthEffectsControls`, `DepthFromCameraBadge` line 604), `../Sources/LuttyApp/DepthFocusOverlay.swift`, `../Sources/LuttyApp/WorkspaceDepth.swift`, `../Sources/LuttyApp/WorkspaceTray.swift` (video lane focus markers), plus Plan 94 Stage 7 `Cinematic` framework wrapper in `LuttyCore`.
- **CLI, Automation and undo:** Focus decisions and aperture edits render identically in preview and export, commit as undoable steps, record into Automation, and require CLI parity (**flag for [Plan 95](95-cli-parity-pass.md):** new `lutty-cli depth cinematic set …` / `revert` subcommands). The mode bar is view-only and never exported.
- **Acceptance checks:**
  - Non-Cinematic clips and stills show zero Cinematic Focus controls.
  - Opening a Cinematic-mode clip shows `Cinematic Focus` with `"From camera"`, recorded aperture tick, and header `"Recorded focus · f/…"`.
  - Clicking `Choose Focus Subject` raises the mode bar; clicking a subject adds a focus decision marker on the video lane, updates header to `"Edited focus · 1 change"`, and matches exported frames.
  - `Revert to Recorded Focus` restores recorded decisions in one Undo step.

---

### UX-281 — Retouch: brush defaults in Settings, and spots you can move and resize

- **Sources:** `OPEN_ISSUES#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34` (Deferred Slice 4); `OPEN_ISSUES#spot-removal` ("Direct drag-to-move and resize … remain open") · Evidence: `RetouchCanvas.swift:269-349` (only donor handle drags; spots cannot move or resize), `LuttySettingsPanel.swift:858` (Brushes covers style brushes only), no `editing.retouch.*` key in `SettingsRegistry.swift`.
- **Extends:** [Plan 14](14-retouch-brushes-NEXT.md); [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) (deferred Slice 4); [Plan 13](13-spot-removal-LATER.md); builds on `UX-066` and shares Settings/row alignment with `UX-214`.
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)).
- **Severity:** minor · **Effort:** M.
- **Experience change:**
  - **Settings › Editing › Brushes split (coordinate with [96](96-settings-and-configuration-pass-UI-NEXT.md) and `UX-214`):** Split **Brushes** into **Style Brushes** (existing controls) and **Retouch Brushes**, with default **Size** (in the unified `UX-214` unit), **Hardness**, and **Opacity** per tool family:
    - `Heal and Clone`
    - `Dodge, Burn and Sponge`
    - `Smooth, Blur and Sharpen`
    Provide one **`Restore Brush Defaults`** button resetting both Style and Retouch brush defaults. New retouch sessions seed from these defaults, and live Settings changes rebase only parameters the user has not touched (matching `StyleBrushDefaults`).
  - **Shared brush block (`UX-214`):** `RetouchControls` adopts `StyleBrushToolBlock`'s exact single-column Size / Hardness / Opacity layout and slider travel so switching between Style brushes and Retouch shifts nothing.
  - **Direct on-canvas spot editing (UXP-12):**
    - Hovering a placed **Spot Heal** or **Heal / Clone** spot (when overlays are shown in Retouch) reveals its ring with a **centre handle** and an **edge handle**.
    - Dragging the **centre** moves the spot; dragging the **edge** resizes it; **`⌥`-drag** continues to move the donor source.
    - While a spot is selected, **Arrow keys** nudge it by 1 step, **`⇧`-Arrow** nudges 10× as far, and **`Delete`** removes it.
    - Each move or resize commits as **one undo step** named with the spot number: **`"Move Spot 3"`** or **`"Resize Spot 3"`**.
    - Freehand brush strokes remain non-editable paths (removable/toggleable via the Retouch list in `UX-066`).
- **Code anchors:** `../Sources/LuttyApp/RetouchCanvas.swift` (spot hit-testing & drag handlers lines 269–349), `../Sources/LuttyApp/RetouchControls.swift` (shared brush block geometry), `../Sources/LuttyApp/WorkspaceRetouch.swift` (move/resize commit + undo labels), `../Sources/LuttyApp/LuttySettingsPanel.swift` (`settings.editing.brushes` line 858), `../Sources/LuttyCore/SettingsRegistry.swift` (`editing.retouch.*`), `../Sources/LuttyCLI/` (`picture retouch set ID` — add `--x` and `--y`).
- **CLI, Automation and undo:** Spot moves and resizes commit through existing retouch history and Automation v17 `retouchOperations`. `lutty-cli picture retouch set ID` already accepts `--radius`; **add `--x` and `--y` options** (flag for [Plan 95](95-cli-parity-pass.md)) so the CLI can move a spot with full parity. New `editing.retouch.*` Settings descriptors (`affectsRendering: false`) are reachable via `lutty-cli settings` and stay outside edit history.
- **Acceptance checks:**
  - `Settings › Editing › Brushes` shows `Style Brushes` and `Retouch Brushes` (three tool families) with one `Restore Brush Defaults`; `lutty-cli settings` reads and writes `editing.retouch.*`.
  - Hovering a Spot Heal or Clone spot shows centre + edge handles; dragging moves/resizes live across zoom, rotation, flips and crop; `⌥`-drag still moves the donor; arrow / `⇧`-arrow nudge and `Delete` remove; Undo shows `"Move Spot N"` / `"Resize Spot N"`.
  - `lutty-cli picture retouch set ID --x … --y … --radius …` matches the app's moved/resized spot pixel for pixel.

## Stages and dependencies

**Dependencies:**
- **[Plan 65](65-ux-foundations-UI-NEXT.md)** stages 1 (glossary & tooltips), 3 (UXP-3 summary generator), 4 (shared on-canvas mode bar), 5 (disabled-reason predicates) and 8 (starting section).
- **[Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)** for mirroring active modes and Picture edits in the info area (`UX-132`).
- Coordinate with **[Plan 66](66-transport-and-preview-UI-NEXT.md)** (`UX-025`, `UX-030`) on the transport Preview-group zoom control (`UX-060`), **[Plan 73](73-audio-and-text-UI-NEXT.md)** (Text Safe-Zone Guide footer & overlap header, `UX-117`), **[Plan 74](74-export-and-batch-UI-NEXT.md)** (Export Safe-Zone Guide & saved-crop mirror, `UX-063`, `UX-117`), **[Plan 96](96-settings-and-configuration-pass-UI-NEXT.md)** (`Settings › Editing › Brushes`, `UX-214`, `UX-281`), **[Plan 94](94-macos-platform-apis-NEXT.md)** Stage 7 (`UX-253`), **[Plan 95](95-cli-parity-pass.md)** (`picture retouch set --x/--y`, `depth cinematic`), and **[Plan 98](98-help-and-tutorials-pass-UI-NEXT.md)** (tutorials updated for calm Picture entry and explicit Retouch start).

Order slices quick wins first, then the core explicit-crop & zoom restructure, then framing/destinations, then Retouch/Depth/Stabilisation, and Cinematic Focus when Plan 94 Stage 7 lands:

| Stage | Items | Scope | Owned files (primary) | Dependencies |
|---|---|---|---|---|
| **Stage 1 · Quick wins: summaries, guides, photo/video copy** | `UX-065`, `UX-067`, `UX-068`, `UX-117` | UXP-3 collapsed headers; persistent crop pixel readout & upscale note; pinned Auto Frame reason & outcome menu; one Guides group (`Composition Guide` with `Broadcast Margins` + shared `Safe-Zone Guide`, default Off); Text footer & overlap header; RAW Lens Profile promoted; Stabilisation disabled header on stills; video Depth consequence labels & Retouch range hint | `PicturePanel.swift`, `CropOverlay.swift`, `DepthEffectsControls.swift`, `StabilisationControls.swift`, `TextPanel.swift`, `ExportPanel.swift`, `WorkspaceInstagram.swift`, `WorkspaceFraming.swift` | 65 stages 1, 3, 5; coordinate 73 & 74 |
| **Stage 2 · Explicit crop, zoom separation & section order** | `UX-059`, `UX-060`, `UX-061`, `UX-064` | Calm Picture entry (O-3), mode bar & O-4 leave prompt; play-without-commit; move Viewer Zoom to transport Preview group & enable zoom while cropping; rename Crop Scale & Max Crop-In; reorder sections with Crop & Framing starting section and retire Viewer; move Rotate/Flip/Straighten/Crop Scale into Crop & Framing with live O-14 commit rule; hide unused Anamorphic chips | `Workspace.swift`, `WorkspaceFraming.swift`, `WorkspacePlayback.swift`, `WorkspaceRetouch.swift`, `PicturePanel.swift`, `CropOverlay.swift`, `Viewer.swift`, `WorkspaceShortcuts.swift`, `PreviewOverlays.swift`, `LuttySectionRegistry.swift`, `SettingsMigration.swift` | Stage 1; 65 stages 4, 8; 58; coordinate 66 (`UX-025`, `UX-030`) |
| **Stage 3 · Destinations & saved per-ratio crops** | `UX-062`, `UX-063` | Destination strip above shape-ordered 14-ratio grid (`Swap` labelled, friendly names, unique tooltips, view-only guide sync); titled `Save Crop for …` / `Update Saved …` button; disabled reason on Original; always-visible Saved Crops row with empty state; planned tile dots; inline staged-draft note | `PicturePanel.swift`, `WorkspaceFraming.swift`, `WorkspaceInstagram.swift` | Stage 2; coordinate 74 (`UX-107`) |
| **Stage 4 · Retouch & Depth staged tools, unified brush & spot editing** | `UX-066`, `UX-214`, `UX-281` | Normal Retouch disclosure with `Start Retouching (H)`, mode bar & always-visible numbered `Retouch Layers` list; staged Depth Effects (`Background Blur` + `Atmospheric Haze` + `Fine-Tune`) & Pick Focus mode bar; unified displayed brush Size unit & shared row geometry; `Settings › Editing › Brushes` Retouch families (`editing.retouch.*`); direct spot drag-move, edge-resize, nudge & CLI `--x/--y` | `RetouchControls.swift`, `RetouchCanvas.swift`, `RetouchOverlayCursor.swift`, `WorkspaceRetouch.swift`, `DepthEffectsControls.swift`, `LuttySettingsPanel.swift`, `SettingsRegistry.swift`, `LuttyCLI` | Stage 2; 65 stage 4; coordinate 34 & 96 |
| **Stage 5 · Stabilisation feedforward & warp-aware crop** | `UX-069` | Idle Stabilisation preview of Mode/Strength/Max Crop-In/Framing with `defaultMaxZoom` feedforward copy; render stabilised warp at playhead during crop draft (or labelled cyan area + hold-to-preview fallback) | `StabilisationControls.swift`, `Viewer.swift`, `CropOverlay.swift` | Stage 2 |
| **Stage 6 · Cinematic Focus (with Plan 94 Stage 7)** | `UX-253` | `CNAssetInfo`-gated Cinematic Focus group in Depth Effects, `"From camera"` badge, `Choose Focus Subject` mode bar, Aperture slider with recorded tick, timeline focus markers, `Revert to Recorded Focus`, CLI parity | `DepthEffectsControls.swift`, `DepthFocusOverlay.swift`, `WorkspaceDepth.swift`, `WorkspaceTray.swift`, `LuttyCore`, `LuttyCLI` | Stage 4; Plan 94 Stage 7; Plan 95 |

## Invariants

- **Look and feel unchanged:** Keep existing `LuttyDisclosure` chrome, ratio tile geometry, Near Black and Graphite themes, and overlay-pill styling (`UX-205` in [65](65-ux-foundations-UI-NEXT.md)).
- **Preview = export pixels:** Crop, straighten, rotate, flip, Perspective & Lens, Retouch, Depth Effects, Stabilisation and Cinematic Focus render through the exact same Core Image / Metal / AVFoundation graph in preview and export.
- **No chrome in output:** Crop handles, dimmed surrounds, Composition Guides, Safe-Zone Guides, cyan stabilisation safe rectangles, Retouch spot rings/numbers, Pick Focus reticles and mode bars never render into Save Frame or export.
- **Explicit transactions & clean undo:** Every committed edit stays undoable, Automation-recorded and CLI-reachable; view-only state (viewer zoom, Composition Guide, Safe-Zone Guide, mode bars) never enters edit history or Automation.

## Verification

### Headless tests

- **Explicit crop lifecycle (`ExplicitCropTests`):** Verify switching to `.picture` and `sourceSize` load keep `cropEditing == false`; `beginCrop()` sets `cropEditing == true`; leaving Picture with unchanged draft closes quietly without prompt; leaving with dirty draft triggers the O-4 choice; **Discard** leaves the committed `Grade` and undo stack untouched; **Apply** commits one undo step; Play during a draft does not commit.
- **Live geometry commit rule (`FramingCommitTests`):** Verify Straighten, Rotate, Flip, Crop Scale and Perspective & Lens commit live without starting a crop draft; slider drags coalesce to one undo step; mutating geometry during an open crop draft commits geometry immediately while carrying the draft crop box inside the rotated quad.
- **Zoom & Crop Scale (`ViewerZoomTests`):** Verify Fit formats as `"Fit"` (never `"100%"`), Actual Size formats as `"100% (actual pixels)"`, zoom stays unlocked during `cropEditing == true`, and Crop Scale formats `"N% · W × H kept"`.
- **Brush unit conversion & Retouch spot editing (`RetouchTests`):** Verify display-layer conversion produces identical pixel diameters at `5%` for Style and Retouch brushes across 16:9, 3:2 and 9:16 images while preserving stored stroke/CLI units; verify spot move (`--x/--y`) and resize (`--radius`) produce single `"Move Spot N"` / `"Resize Spot N"` undo steps and bit-identical CLI vs app renders.
- **Safe-zone & export exclusion (`SafeZoneGuideTests`, parity):** Verify `SafeZoneGuide` defaults to `.off`, destination strip switches guide as view-only state outside undo, and Save Frame / Export pixels with active Composition Guide, Safe-Zone Guide, Retouch overlays and mode bars are bit-identical to `.off`.
- **Section inventory & migrations:** Run `Scripts/test_section_inventory.py`, `SettingsMigration` tests (`picture.viewer` / `picture.geometry` migration), `Scripts/test.sh fast`, and `Scripts/test_cli.py` scenarios (`picture`, `depth`, `view safe-zone`, `settings`).

### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)

Capture before-and-after pairs and inspect full shots plus `--inspector.png` and `--tray.png` crops (adding open Picture captures from TRIAGE §8.3):

- **Existing states to re-capture and compare:** `video-picture` (now calm, Crop & Framing open, no handles), `photo-picture` (calm, Stabilisation disabled `"Video only"`), `video-picture--expanded-p1`…`p4`, `photo-picture--expanded-p1`…`p3`, `complex-video-picture-cropped`, `complex-photo-picture-cropped` (and their `--expanded` pages).
- **New states to add to `lutty_ui.py`:**
  - **Crop draft mid-edit:** small off-centre crop with shade, persistent `"Keeping W × H of SW × SH"` readout, mode bar (`Cropping 9:16 ● — [Cancel] [Apply Crop ✓]`), locked 9:16 crop on landscape video with Instagram Reel safe zones drawn, the O-4 `Apply / Discard / Keep Editing` sheet on tab leave, and crop mode in Expand Preview.
  - **Auto Frame:** searching state, pinned suggestion reason with Apply/Undo, and declined state.
  - **Destination strip & Saved Crops:** empty Saved Crops teaching state, two saved per-ratio variants with tile dots, Custom ratio row, and inline staged-draft save notice.
  - **Straighten mid-drag:** alignment grid, picture quad, and `"The crop shrinks to avoid empty corners."` caption.
  - **Stabilisation:** idle state showing disabled controls + `125%` feedforward copy, analysing, ready with drift warning (`Max Crop-In`), stale, failed, and cropping on a stabilised clip.
  - **Depth Effects:** default staged view (`Background Blur` + `Atmospheric Haze` + collapsed `Fine-Tune`), expanded `Fine-Tune`, Depth Map / Focus Band views, Pick Focus mode bar, and model-download prompt.
  - **Retouch:** expanded at rest showing `Start Retouching (H)` + numbered `Retouch Layers` list with parameter summaries, active Retouch mode bar, hovered spot with centre/edge move & resize handles at 100% and zoomed, Dodge/Burn overlays, and timed stroke on video with Video Range hint.
  - **Graphite appearance & narrow width (`820 × 570`):** verify crop handle contrast, guide legibility, and ratio tile wrapping.

### Live GUI checklist

Hands-on checks assigned to Plan 69 from TRIAGE Appendix 8.4 plus new items from this plan (must be verified interactively by a person):

- [ ] **Calm Picture entry & explicit crop (O-3, O-4):** Switch to Picture on a clip and a photo: confirm zero handles and uninterrupted playback. Press `C` or click `Edit Crop`: confirm mode bar, handles, and Expand Preview survival. Drag a handle and switch tabs: confirm `Apply / Discard / Keep Editing` sheet; test all three outcomes. Press Play during a draft: confirm playback previews without committing.
- [ ] **Viewer zoom during crop & three-zoom clarity (O-17):** Zoom with transport Preview-group controls, `1`, `2`, `0`, `⌘`-scroll and `⌘`-pinch while cropping; verify handles stay aligned and grabbable, plain pinch resizes the crop box, and readout never labels Fit as `"100%"`. Verify Crop Scale and Max Crop-In labels.
- [ ] **Geometry & registration spot-check:** Drag Straighten, Rotate, Flip and Perspective & Lens live (both at rest and during a crop draft); confirm single-step undo, first-drag Straighten caption, and that brush, text and style layers stay registered after rotate, straighten and perspective. *(OI#2-expert-pass-on-auto-frame-geometry-and-picture-controls)*
- [ ] **Destinations & saved per-ratio crops:** Pick `Instagram Reel/Story 9:16` from the destination strip, confirm one undo step + view-only Reel guide + unchanged Export preset; save two per-ratio crops, confirm tile dots, `Update Saved …` label, Original disabled reason, and Export framing mirror.
- [ ] **Safe-zone overlay alignment:** Verify Reel, Story and Grid Crop overlay alignment during crop drag, zoom and pan, text drag and Export preview (`Follow Export Preset`), legibility on bright and dark footage, `View › Safe-Zone Guides` checkmark, and the `3:4` Grid Crop toggle. *(P2 plan 84; OI#workstream-g-local-first-instagram-workflow-plans-8488; OI#ui-foundation-review)*
- [ ] **Per-shot Picture:** Verify Clip/Shot scope and chevrons across cuts, freezes and gaps (including retimed clips), mid-drag latching with one undo per drag, header layout at `340 pt` and `378 pt`, timeline override pip contrast, VoiceOver and keyboard navigation. *(OI#post-v070-place-names-and-capture-adapter)*
- [ ] **Retouch end to end:** Expanding Retouch does not enter the tool; `Start Retouching (H)` enters with mode bar; `Retouch Layers` list shows at rest with parameter summaries and click-to-centre. Verify cursor rings (unified `5%` diameter matching Style brush) and live donor preview across zoom, pan, rotation, flips and Source Transform; right-click and `⌥`-click donor picking with no context menu on Heal/Clone; missing-donor pill; `⌃`-click menu; 60 fps drag with 20+ strokes; Aligned vs Unaligned crosshair; Patch lasso; Find Dust markers, dismiss badges, Accept All single undo and sensitivity sweep; scoped keys (`1`–`9`/`0` opacity only in Retouch, `[` / `]` and `⇧[` / `⇧]` on stills and video, Space play/pan, `\` compare); timed retouch on a stabilised clip staying locked across Start/End boundaries and matching export. *(P1 plan 14; OI#workstream-b2-retouch-brushes--plan-31-shot-match-follow-up-plans-14--31)*
- [ ] **Direct spot move/resize & Settings defaults:** Place spots after crop, rotate, straighten and perspective; verify hover centre/edge handles, drag-to-move, drag-to-resize, `⌥`-drag donor, arrow / `⇧`-arrow nudge, `Delete`, keyboard repeat, VoiceOver, live latency on RAW, save/reopen, and `Settings › Editing › Brushes` Retouch defaults + live rebasing. *(OI#spot-removal)*
- [ ] **Depth Effects & Cinematic Focus:** Test staged `Background Blur` (`Off / Light / Strong`), `Atmospheric Haze`, `Fine-Tune`, inline model card, Pick Focus mode bar + reticle + focus band, Depth View modes (`D`), video `Analyse Shot` / `Analyse Clip` and focus keyframe strip. Once Plan 94 Stage 7 lands, verify Cinematic Focus on a real iPhone Cinematic clip (`Choose Focus Subject`, Aperture recorded tick, lane markers, `Revert to Recorded Focus`) and complete absence on non-Cinematic clips. *(P1 plan 11)*
- [ ] **Stabilisation:** Verify disabled `"Video only"` header at bottom of Picture on stills. On video: idle disabled controls + `125%` feedforward copy, live zoom readout, stabilised warp preview during crop (or labelled cyan safe area + hold-to-preview + borrowed-margin feedback), Jobs progress and cancel after 500 ms, stale-source banner with Reanalyse, VoiceOver, and real-footage 60 fps playback / rolling-shutter band count / `VTOpticalFlow` vs Vision timing (performance tracked with [plan 99](99-robustness-performance-and-code-quality-pass-NEXT.md)). *(P1 plan 41; OI#record-crash-fix-3-zone-status-bar-picture-stabilisation--per-subheading-resets; OI#workstream-b2-video-stabilisation-plan-41)*
