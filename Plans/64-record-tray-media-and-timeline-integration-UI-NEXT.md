# Record Tab: Shared Tray, Media Selector, Timeline & UX Overhaul

> **Status (6 December 2026 — Workstream 3E, `ws3/e-record-tray-timeline`):** Stages 1–4 implemented, independently `xhigh`-reviewed (all 19 findings + 7 test gaps resolved), and verified headlessly (see `OPEN_ISSUES.md` for measured verification results and open live GUI checks). Design note: `WorkspaceSurface.historyDocument(page: "record", recordSection: .stream, recordPhase: .idle)` routes to `.recordCapture` (and `.edits` when non-idle) so attachment and layout edits made via `MediaSelector` or `StreamStage` drops undo/redo directly with `⌘Z`/`⇧⌘Z` against the shared `RecordWorkspace` undo stack.

> **Status.** Original tray/media/timeline integration queued 5 Dec 2026 and implemented as above; extended with the UX overhaul from the UX review of v0.10.0 (228), approved 6 Dec 2026.

> **Goal.** Make the **Record** tab (`Capture`, `Composite`, `Stream`) and the shared lower-left tray (**Transport**, **Timeline lanes**, **Media Selector**, **Status Tray**, and keyboard shortcuts) behave as one cohesive workspace, eliminating duplicate timelines/transports, silent off-screen media mutations, and dead or misrouted controls — and bring every Record subtab onto the shared UX framework in [plan 65](65-ux-foundations-UI-NEXT.md).

> **Owner decision (5 December 2026).** Queue this plan into `-NEXT` (renamed `-UI-NEXT` on 6 December 2026) so `Capture`, `Composite` (including [plan 81](81-composite-single-recording-NEXT.md) Single-Recording Regions), and `Stream` integrate directly with `MediaSelector`, `WorkspaceTray`, `PreviewLayout`, `ShortcutContext`, and the future shared Visual NLE Timeline ([plan 62](62-visual-nle-timeline-UI-NEXT.md)).

## 1. Current Disconnects (Codebase Audit)

Per [plan 56](56-one-preview-area-and-custom-layout.md) and [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md), every rail tab renders its primary content above the single shared `WorkspaceTray` (`Sources/LuttyApp/WorkspaceTray.swift`) inside the left column. On `Record`, however, `WorkspaceSurface` and `PreviewLayout` still treat `record` identically to a still/video editing tab (`WorkspaceSurface.init(page: "record") -> .stage`), causing five structural mismatches:

1. **Unrelated clip transport and lanes mounted below Record.**
   - `WorkspaceSurface.transport(video:)` (`Sources/LuttyCore/WorkspaceSurface.swift:50`) only checks whether `workspace.selection` is a video (`video ? .clip : .none`).
   - Whenever the user has a video selected elsewhere in the library and switches to `Record › Capture`, `Record › Composite`, or `Record › Stream`, `WorkspaceTray` keeps showing the hidden clip's `TransportView`, `MomentsLane`, `TimelineEditor`, and `AudioTimeline` (`132–156 pt` of vertical space) driving a viewer that is not even on screen (`WorkspaceColumnHost` swaps `WorkspaceStage` out for `RecordStage` in `Sources/LuttyApp/WorkspaceView.swift:247-260`).
2. **Double transport & double timeline in `Record › Composite`, and inline AVPlayer controls in `Record › Review`.**
   - `CompositeStage` (`Sources/LuttyApp/Record/CompositeStage.swift:20-33, 246`) embeds its own `CompositeTransportBar` and `CompositeTimeline` (`112–168 pt`) *above* `WorkspaceTray`, so users see two timelines and two transport bars stacked vertically whenever a library clip is selected, while the lower-left status-bar `Timeline` toggle hides the wrong (invisible-clip) timeline.
   - `RecordReviewStage` (`Sources/LuttyApp/Record/RecordReview.swift:50-71`) embeds `AVPlayerView` with `.inline` transport controls above the same unrelated `WorkspaceTray`.
3. **Permanent 204 pt `Sources` bin competing with `MediaSelector`.**
   - `CompositeStage` reserves a fixed `204 pt` left `sourcesBin` sidebar (`Sources/LuttyApp/Record/CompositeStage.swift:23-24`) above the shared `MediaSelector` strip (`Sources/LuttyApp/MediaSelector.swift`), forcing users either to leave the shared selector idle or to browse Finder repeatedly (`Add Sources…`) even when the exact clips, slides, backgrounds, or takes are already visible right underneath in `MediaSelector`.
4. **Silent off-screen selection mutation in `MediaSelector`.**
   - `TraySelectorRole.init(page:)` (`Sources/LuttyCore/WorkspaceSurface.swift:108-110`) returns `.choose` for everything except `"unify"` (`storyboardMembership`).
   - Clicking a thumbnail in `MediaSelector` on `Record › Composite` or `Record › Capture` calls `workspace.chooseMedia(...)` (`Sources/LuttyApp/MediaSelector.swift`), mutating `workspace.selection` for a hidden viewer with **no visible change on screen**, no membership/role badges, no slot assignment affordance, and no drag-to-canvas from `MediaSelector`.
5. **Transport, playback continuity, and undo routing leaks.**
   - `WorkspaceSurface.keepsPlayback` (`Sources/LuttyCore/WorkspaceSurface.swift:45`) is `true` for `.record`, so background clip audio keeps playing underneath live Capture previews or Composite playback.
   - In `WorkspaceShortcuts.swift:292-304`, `.playPause` branches for `isCompositeActive`, while `.stop`, `.previousFrame`, `.nextFrame`, `.slower`, `.faster`, and `.shuttleReverse/.shuttleForward` still control the hidden main clip transport; `.toggleTimelineLanes` toggles the hidden clip lanes rather than `CompositeTimeline`; and `WorkspaceSurface.historyDocument` does not yet reflect `.composite` or `.recordCapture` without runtime overrides.

## 2. Design Principles & Target Integration

1. **One transport and one timeline at a time.** `WorkspaceTray` owns the single transport row and timeline region for the entire left column. `Record › Composite` and `Record › Capture › Review` host their transport/timeline inside `WorkspaceTray` rather than stacking private toolbars above an unrelated clip tray.
2. **Every click in `MediaSelector` has clear, immediate meaning on the active tab.** Just as Unify switched `MediaSelector` from `.choose` to `.storyboardMembership`, Record subtabs declare their own `TraySelectorRole` modes with visual role badges, active indicators, context menus, and drag-and-drop.
3. **No background audio surprises.** Entering `Record` (or starting Countdown/Recording) cleanly pauses the hidden library clip player; leaving `Composite` or `Review` pauses their players before returning to the editing stage.
4. **Preserve Plan 56 / Plan 57 invariance.** `MediaSelector` keeps its exact bottom position, edge size toggles (`Strip | Rows | Grid`), filter state, and Status Tray (`Reset`, `History`, `Jobs`, `Timeline`, `Media`) across all tab switches. *(Status tray layout updated by [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) OA-1: Timeline and Media on the left, Undo/Redo with last-command read-out in the middle, Reset UI · Jobs · History · Reset Edits on the right, and the info area under the inspector; see [UX-115](#ux-115--the-tray-follows-the-record-stage).)*

## 3. Detailed Specification

### A. Subtab- & Phase-Aware `TrayTransport` and `PreviewLayout`
Extend `TrayTransport` (`Sources/LuttyCore/WorkspaceSurface.swift`) and `PreviewLayout.Regions` (`Sources/LuttyCore/PreviewLayout.swift`):

| Active Record Context | `TrayTransport` | What Renders in `WorkspaceTray` (Above `MediaSelector`) | Left-Column Stage Gain |
|---|---|---|---|
| `Record › Capture` (idle, countdown, recording, finalising) | `.none` | Empty — no phantom clip transport or lanes; Status Tray `Timeline` toggle disabled with tooltip `"Not used while setting up Capture."` | Reclaims `132–156 pt` vertical height for live Camera/Screen layout preview |
| `Record › Capture › Review` (`record.phase == .review`) | `.recordReview` | Unified single-take transport row driving `record.reviewPlayer`: Play/Pause, scrub bar, elapsed/duration timecode, speed (`1x…2x`), video stream switcher (`Camera \| Screen`), plus optional collapsible mark/cue strip when `lanes` is expanded | Removes duplicate inline `AVPlayerView` bar; integrates `record.reviewPlayer` with Status Tray `Timeline` & keyboard transport |
| `Record › Composite` (including Plan 81 Regions) | `.composite` | Unified `CompositeTransportBar` (`34 pt`) + collapsible `CompositeTimeline` (`lanesHeight`, driven by `lanes` preference and Status Tray `Timeline` toggle; later hosted by Plan 62 `NLETimelineModel`) | Eliminates duplicate clip tray + private `CompositeTimeline` stacking; `Timeline` toggle directly shows/hides `CompositeTimeline` |
| `Record › Stream` ([plan 83](83-stream-NEXT.md)) | `.none` | Empty — maximum height for live Programme / Virtual Display stage | Zero phantom clip controls on Air |

- Pass `recordSection: RecordSection?` and `recordPhase: RecordPhaseKind?` (pure enum mirroring `idle`, `countdown`, `recording`, `finalising`, `review`) into `PreviewLayout.Regions` so `PreviewLayout` remains a pure, deterministic layout value shared between SwiftUI and `lutty-cli view layout`.
- **Stage cleanup in `CompositeStage.swift` & `RecordReview.swift`:**
  - Move `CompositeTransportBar` and `CompositeTimeline` mounting out of `CompositeStage` into `WorkspaceTray`'s `case .composite:` branch.
  - Set `AVPlayerView.controlsStyle = .none` on `RecordReviewPlayer` and hoist review transport + optional mark/cue strip into `WorkspaceTray`'s `case .recordReview:` branch.
- **Audio & playback handoff:**
  - Update `WorkspaceSurface.keepsPlayback(for:recordSection:)` and `Workspace` tab-switch observers so switching to `Record` (or beginning Capture countdown/recording) pauses `player`, and leaving `Record › Composite` or `.review` pauses `composite.playback` / `reviewPlayer` cleanly.

### B. Context-Aware `TraySelectorRole` & `MediaSelector` Integration
Extend `TraySelectorRole` (`Sources/LuttyCore/WorkspaceSurface.swift`) with two Record modes (or parameterized cases):

1. **`.compositeSources` (`Record › Composite`)** *(Click grammar and role badge vocabulary revised by [UX-246](#ux-246--composite-sources-come-from-the-media-selector-with-roles-shown): clicking a non-member tile opens an anchored role menu with the inferred role first and marked "Suggested" instead of silently adding, and badges use full glossary words.)*
   - **Smart Click Behavior:**
     - If `url` is **not yet in** `composite.project.sources`: clicking the tile adds it with smart role inference (video → `.screen` if none else `.camera`; still image → `.background` if none else `.slides`; audio-only → `.audio`) and focuses it (`composite.selectedSourceID`), or if the user holds `⌥` / clicks the tile's `+ Role` badge, opens the role menu immediately. *(Superseded by [UX-246](#ux-246--composite-sources-come-from-the-media-selector-with-roles-shown): always open the anchored role menu with the inferred role first as "Suggested" rather than adding silently.)*
     - If `url` **is already in** `composite.project.sources`: clicking selects that source in `Composite` (`composite.selectedSourceID`, scrolling/highlighting its timeline track and slot in the inspector and scrolling `MediaSelector` when clicked in Reverse).
     - `⌘`-click (or clicking the active role/check pill) toggles membership or opens a quick `Change Role / Remove` menu rather than silently mutating `workspace.selection`.
   - **Visual Badges & Feedback:**
     - Accent border when `url` is an active source in `composite.project.sources`.
     - Compact top-left pill badge showing assigned role (`Cam`, `Screen`, `Slides`, `BG`, `Audio`, or `Region` for Plan 81 single-recording virtual regions). *(Superseded by [UX-246](#ux-246--composite-sources-come-from-the-media-selector-with-roles-shown): use full glossary words — `Camera`, `Screen`, `Content`, `Background`, `Voice`, `Music`, or `Region`.)*
     - If `url` is a session take directory or recorded stream inside `Record`'s session folder, show a subtle `Take` indicator.
   - **Drag-and-Drop & Slot Drop Targets:**
     - Every `MediaSelector` tile exposes `.onDrag` vending its `NSItemProvider(object: url as NSURL)`.
     - `RecordLayoutEditorCanvas` / `CompositeStage` highlight individual slot outlines on hover (`RecordLayoutSlot`) so dropping a file onto a **Screen**, **Camera**, **Background**, or **Overlay** slot both adds the source with that matching role/assignment and updates the active scene immediately (undoable in `HistoryDocument.composite`).
   - **Context Menu Additions (`.compositeSources`):**
     - `Add to Composite as ▸` (`Camera`, `Screen`, `Slides`, `Background`, `Audio`, `Overlay`)
     - `Assign to Selected Layout Slot` (when a slot is selected on canvas)
     - `Open as Single-Recording Composite (Regions…)` (Plan 81 integration when `url` is a video)
     - `Remove from Composite` (when present)
     - `Grade / Trim Source in Editor…` (see Section C; renamed `Fix in Editor…` in [UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite))
   - **Grid Header (`MediaSelector.gridHeader`):**
     - Summary reads `"<N> shown · <M> in Composite"` (matching Unify's `"<N> shown · <K> in the video"`).
     - Add an `In Composite` filter chip and an `Add Selected` button (for adding any `batchSelection` brought over from `Media`/`Batch`) plus `Open Regions…` when one video is selected.
   - **Retire Redundant Permanent Left Sidebar (`CompositeStage.sourcesBin`):**
     - Remove the `204 pt` permanent left `sourcesBin` column in `CompositeStage` once `MediaSelector` (`.compositeSources`) + `CompositeSourcesSection` (`Inspector › Sources`, `record.composite.sources`) cover adding, browsing, role-switching, offsets, gain, mute/solo, and removal — reclaiming `204 pt` of horizontal canvas width for the Studio preview!

2. **`.recordAttachments` (`Record › Capture` & `Record › Stream`)** *(See also [UX-112](#ux-112--stage-slots-show-empty-filled-and-blocked) and [UX-115](#ux-115--the-tray-follows-the-record-stage) for in-slot empty-state buttons and popover wording.)*
   - **Clear Non-Silent Click Behavior:**
     - Clicking a library thumbnail in `Capture` or `Stream` **never** silently mutates off-screen `workspace.selection`.
     - If the user has an attachment target armed (e.g., clicked `Pick from Media…` beside `Background` or `Content` in `Inspector › Attachments`) or drops a tile onto a slot in `RecordLayoutPreview`, assign immediately with visual slot highlight (undoable in `HistoryDocument.recordCapture`).
     - Otherwise, clicking a tile opens a lightweight inline slot-assignment popover anchored to the tile: `Set as Background`, `Set as Content`, `Add as Image Overlay` (Plan 89 part), `Open Take in Review` (if it's a recorded take), or `Open in Composite`.
   - **Visual Badges:**
     - Tiles currently bound in `Capture` / `Stream` display crisp role badges (`BG`, `Content`, `Overlay`, or `Take`).
   - **Session Takes Scope in `MediaSelector`:**
     - Add a lightweight segmented scope chip inside the selector header/popover when `Record` is active (`Library | Takes`), or surface current-session takes alongside library files, so newly finished takes (`Camera`, `Screen`, `Audio`, `Take`) can be browsed, dragged into `Composite`, or reopened in `Review` without leaving `Lutty`.

### C. Bidirectional Selection & Cross-Tab Round-Trip Workflows
*(Labels and return-pill placement refined by [UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite) and [UX-248](#ux-248--composite-suggestions-are-reviewed-not-applied-roles-sync-and-suggest-scenes).)*
- **Composite → `MediaSelector` sync:** Selecting a source in `Composite` (`Inspector › Sources` or clicking a slot on canvas) highlights and auto-scrolls to the matching tile in `MediaSelector` (when visible).
- **`Media` / `Batch` → `Composite` handoff:**
  - When 2 or more files are selected in `Media`/`Batch`, add a context/action affordance **"Compose Selected in Record › Composite…"** *(refined to **"Compose Selected (n)…"** in [UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite))* that switches to `.record` (`.composite`), imports the selection into `composite.project.sources`, infers initial roles, and fits the best starter template.
  - When 1 video is selected, **"Open in Composite (Regions…)"** remains synced with Plan 81.
- **Composite → Grade / Trim Source → Back to Composite:**
  - Because Lutty intentionally keeps per-file color/audio/retouch/speed/trim editing in `Styles` / `Picture` / `Audio`, choosing **Grade / Trim Source…** *(renamed **Fix in Editor…** with Styles / Picture / Audio submenu in [UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite))* on any Composite source sets `workspace.selection = sourceURL`, opens `Styles` or `Picture`, and shows a compact dismissible return pill (`"← Back to Composite"`) in the status/controls row *(moved to the UXP-4 mode-bar slot in [UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite))* so the user can bounce straight back after tweaking exposure or trim handles.
  - Ensure `Edit` changes made on source files invalidate/refresh `CompositePlaybackEngine` frames automatically upon returning to `Record › Composite`.

### D. Unified Shortcuts, History Document & Command Palette
- **`WorkspaceSurface.historyDocument(page:recordSection:)` & `Workspace.activeHistoryDocument` (`Sources/LuttyCore/WorkspaceSurface.swift`, `Sources/LuttyApp/WorkspaceShortcuts.swift`):**
  - Return `.recordCapture` when on `Record › Capture` idle, `.composite` when on `Record › Composite` or `Record › Stream`, `.reel` on `Unify`, and `.edits` elsewhere, so Edit menu labels, `⌘Z`/`⇧⌘Z`, and the lower-left Status Tray History popover always match what the user is looking at.
- **Transport Shortcut Routing (`WorkspaceShortcuts.swift`):**
  - Route ALL transport actions — `.playPause`, `.stop`, `.previousFrame` (step backward 1 frame), `.nextFrame` (step forward 1 frame), `.slower`, `.faster`, `.shuttleReverse`, `.shuttleForward`, `.fastReverse`, `.fastForward` — through one helper switching on `activeTrayTransport`:
    - `.clip` → `workspace.player`
    - `.storyboard` → `workspace.unify`
    - `.composite` → `workspace.record.composite.playback`
    - `.recordReview` → `workspace.record.reviewPlayer`
    - `.none` → cleanly unavailable (`ShortcutContext` reason `"Only available while previewing media, Review, or Composite"`) instead of mutating an off-screen clip.
- **Timeline Toggle Routing (`WorkspaceLayout.swift`, Status Tray):**
  - `.toggleTimelineLanes` and the Status Tray `Timeline` button collapse/expand `CompositeTimeline` when `activeTrayTransport == .composite`, toggle the Review mark/cue strip when `.recordReview`, and disable cleanly with an explanatory tooltip when `.none` (`Capture` setup / `Stream`).
- **Command Palette & `LuttySectionRegistry` (`PaletteIndex.swift`, `Shortcuts.swift`, `LuttySectionRegistry.swift`):**
  - Add actions & palette aliases: `addSelectionToComposite` ("Add Selected Media to Composite"), `returnToComposite` ("Back to Composite"), `switchTrayToTakes` ("Show Session Takes in Media Selector"), updating `ShortcutAction.paletteKeywords` exhaustively and checking `python3 Scripts/test_section_inventory.py --self-test` (`0 problems`).

### E. CLI, Layout Report & Automation Parity
- Update `lutty-cli view layout` / `PreviewLayout` snapshot output so `--page record --record-section capture|composite|stream [--record-phase review]` reports accurate `trayTransport`, `selectorRole` (`.compositeSources` / `.recordAttachments`), zero duplicate `timeline` height on `.capture`/`.stream`, and `CompositeTimeline` height on `.composite`.
- Add CLI Parity commands with full undo & `cli-parity.json` / `Scripts/test_cli.py` coverage:
  - `composite sources add-selection` (adds active `workspace.batchSelection` URLs to Composite with smart role inference)
  - `record attach --slot background|content|overlay [--file <url>]` (assigns selected or explicit media to Capture/Stream slot; `clear` supported)
- Enforce hard boundary: leave `Package.swift`, `Sources/LuttyCore/Unify/`, and `Sources/LuttyApp/Unify*` untouched.

## 4. Phased Implementation Plan

- **Stage 1 — `WorkspaceSurface`, `PreviewLayout` & Audio Handoff (`LuttyCore` + `WorkspaceTray`):**
  - Extend `TrayTransport` (`.composite`, `.recordReview`), `TraySelectorRole` (`.compositeSources`, `.recordAttachments`), `WorkspaceSurface.keepsPlayback`, `WorkspaceSurface.historyDocument`, and `PreviewLayout.Regions`.
  - Hoist `CompositeTransportBar` + `CompositeTimeline` into `WorkspaceTray`, replace inline `AVPlayerView` controls in `RecordReviewStage` with `.recordReview` tray transport, and pause hidden clip playback when entering `Record`.
  - Add unit tests in `Tests/LuttyCoreTests/PreviewLayoutTests.swift` & `WorkspaceNavigationReducerTests.swift` verifying all Record subtab/phase layouts.
- **Stage 2 — `MediaSelector` Badges, Smart Click, Drag-to-Slot & Retire `sourcesBin` (`LuttyApp`):**
  - Implement `.compositeSources` and `.recordAttachments` tile overlays (role pills, `Take` badge, active ring), smart click/popover role picking, `In Composite` header chip & summary, `.onDrag` `.fileURL` payload, and drop targets on `CompositeStage` (`RecordLayoutEditorCanvas`) and `RecordLayoutPreview`.
  - Retire `CompositeStage`'s redundant `204 pt` `sourcesBin` once `MediaSelector` + `Inspector › Sources` cover 100% of source management workflows.
- **Stage 3 — Shortcuts, Bidirectional Sync, Round-Trip Breadcrumb & Plan 62 Hooks:**
  - Unify `WorkspaceShortcuts` transport routing across `.clip` / `.storyboard` / `.composite` / `.recordReview`, Status Tray `Timeline` toggle routing, `MediaSelector` ↔ `Composite` selection scrolling, `"Compose Selected in Composite"`, `"Grade / Trim Source…"` + `"← Back to Composite"` return banner, and `Session Takes` selector scope.
  - Ensure `CompositeTimeline` slots cleanly behind [plan 62](62-visual-nle-timeline-UI-NEXT.md)'s unified `NLETimelineModel` when Plan 62 lands.
- **Stage 4 — CLI Parity, Strict Check & End-to-End Verification:**
  - Update `Sources/LuttyCLI` (`view layout`, `composite sources add-selection`, `record attach`), `Tests/Resources/cli-parity.json`, `Scripts/test_cli.py`, and docs (`CLI.md`, `DESIGN.md`).
  - Verify `python3 Scripts/test_section_inventory.py --self-test` (`0 problems`), `Scripts/build.sh all`, `Scripts/test.sh fast`, `Scripts/test.sh media`, and `LUTTY_PARITY_STRICT=1 Scripts/test_cli.py`.

## 5. Verification Checklist

- **Headless:**
  - `PreviewLayout` / `WorkspaceSurface` tests verify `.record` (`capture`, `capture-review`, `composite`, `stream`) transport, timeline height, and `TraySelectorRole` transitions across all window sizes.
  - Strict `cli_parity` (`0` mismatches) and new `Scripts/test_cli.py` cases for `view layout` on Record subtabs, `composite sources add-selection`, and `record attach`.
- **Live GUI (at merge / [plan 97](97-ui-polish-pass-LATER.md)):**
  - Switch between `Media`, `Styles`, `Record › Capture`, `Record › Capture › Review`, `Record › Composite`, and `Record › Stream` while a clip is loaded: confirm zero duplicate timelines/transports, hidden clip audio pauses automatically, and the Status Tray `Timeline` & `Media` buttons control the visible region cleanly.
  - Drag thumbnails from `MediaSelector` onto `CompositeStage` and `Capture` layout slots, verify role badges appear on tiles immediately, jump to `Styles` via `Fix in Editor…` (formerly `Grade / Trim Source…`), tweak exposure, click `Back to Composite`, and confirm updated frames render live.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

> **Status.** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026. Absorbs the open UI slices of [plan 80](80-composite-NEXT.md), [plan 81](81-composite-single-recording-NEXT.md), [plan 82](82-record.md), [plan 83](83-stream-NEXT.md), [plan 89](89-record-live-screen-share-and-layout-studio-NEXT.md), and `OPEN_ISSUES.md#record-capture-tab`.

### Why

The v0.10.0 capture tour (`.build/ui-capture/tour-0.10.0/shots/video-record.png`, `video-record--expanded-p1.png` through `p4.png`, `crops/video-record--tray.png`, `ax/video-record*.txt`, `menus/video-record*.txt`, reviewed in `H-record-unify.md`) exposed eight structural UX problems on the Record tab on top of the tray disconnects documented in §1:

1. **The Record button is hidden on arrival.** `Record · Take 1` starts collapsed (`RecordPanel.swift:23-24`, `revealed: record.phase != .idle`), leaving no visible `● Record` control while the stage hint (`RecordStage.swift:180`) tells the user to "Press Record (⌘↩)".
2. **First-run permissions are split across three disconnected places.** In the v0.10.0 capture, camera and microphone reported `.notDetermined` (shown as "Not asked" for Camera/Mic vs "Not allowed" for Screen in `RecordPanel.swift:597`). The stage shows a dead, non-interactive yellow `"Camera Permission Needed"` badge (`RecordStage.swift:301`), the `Allow…` fix lives ~1000 px away at the bottom of nine sections (`RecordPanel.swift:79`), and Sources displays `FaceTime HD Camera` and `MacBook Air Microphone` as if ready above a silent meter.
3. **Capture opens as a full layout-design studio and hides that it records separate files.** Plan 89's Layout Studio (toolbar, `Layout Parts`, `Styles`, ~60-item context menu) occupies Level 0 even though Capture writes separate synced `camera.mov` / `screen.mov` / `voice.wav` files and never bakes the layout.
4. **Stage slots look like pickers but act as style targets, with conflicting nouns.** Empty slots (`Screen`, `Content`, `Background`) have no in-place pick action; stage says `Content`, layer list and Target picker say `Secondary` (`menus/video-record--expanded-p1--target.txt`), and attachments say `Content 1` / `Content 2`.
5. **Layout controls are duplicated across three places with two undo stacks and an independent Styles Target picker.** Layout picker, Add Text/Image, Pause Preview, and layer ordering repeat between the canvas toolbar, Layout Parts, Styles, and Permissions; `RecordWorkspace` maintains a separate `LayoutUndoSnapshot` stack (`RecordWorkspace.swift:434`) outside `HistoryDocument.recordCapture`.
6. **Inspector order fights the task and hides key facts across four scroll pages (~3400 px).** `Save To` and `Formats` sit on pages 3–4 without collapsed-header `detail:` summaries, while `Global cue keys (⌃⌥)` is buried inside Formats.
7. **The shared tray still drives an unseen library clip** (already diagnosed in §1, now prioritised as Capture-first slice in UX-115) and leaks stale tool hints (`Retouch`) into the status line.
8. **While-recording and after-Stop controls are undiscoverable until commitment**, and Composite / Capture / Stream still need unified UX for selector-backed sources, editor round trips, reviewed suggestions, direct focus-region drawing, multi-channel mics, HDR camera choice, countdown continuity, honest meters, and audio-only Review.

### Patterns applied

All Record items reuse the shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md) without inventing local variants:

- [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) — Simple capture first, Layout Studio on request; task-ordered sections; starting section driven by state (Permissions checklist while ungranted, Sources while empty).
- [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) — pinned readiness header with `● Record (⌘↩)` and one consequence/blocking-reason line; same header grammar later for Composite and Stream.
- [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied) — configuration-section `detail:` summaries on every Record disclosure (always showing current value, no label prefix).
- [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) — on-canvas mode bar for Layout Studio (`Done`/`Esc`), Focus Region drawing (`Apply`/`Cancel`), and the Composite `Back to Composite` return pill.
- [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) — live counts (`Compose Selected (n)…`, `24 shown · 4 in Composite`), `.recordAttachments` and `.compositeSources` selector roles, and full glossary role names.
- [UXP-6 Status contract](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract) — split preview tray and info area ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)), tab-scoped idle identity (`Record · Capture · Take 1`), top-precedence recording status, zero leaked hints from other tabs.
- [UXP-7 Reset and undo grammar](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar) — one undo stack (`HistoryDocument.recordCapture` / `.composite`), named undo labels (`Undo Move Part · Camera`), suggestions never entering history until accepted as one transaction.
- [UXP-8 Glossary and copy style](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style) — en-GB spelling (`Colour`, `Normalise`, `Centre`); `Part` (not Layer), `Content` (not Secondary), `Screen` (not Screen / Focus), `Frame` (for visual borders), layout names without cue-key prefixes (`Presenter  ⌃⌥1`), `Not yet allowed` for `.notDetermined`.
- [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable) — tappable blocking reasons in the readiness header, disabled-reason tooltips on the Timeline toggle and transport shortcuts, hiding dead channel/HDR rows when hardware lacks them, and disabled-reason labels on `Paste Part Style` / `Clear Visual Border`.
- [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract) — one canonical Record part context menu with checkmarks on current values (cross-referenced with [plan 68](68-unify-tab-UI-NEXT.md#ux-046--unify-headers-and-menus-show-current-values) part 2) and menu-bar `Start/Stop Recording ⌘↩` ([plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-023).
- [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs) — full words on role badges and actions, permanent text labels on file-acting and mode-entry controls.
- [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) — click selects, drag moves, edge resizes, right-click opens canonical menu, no silent tile additions on click, direct waveform drag for sync nudge, direct rectangle drag for focus region.
- [UXP-13 Preview truth](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth) — live preview through the 3-2-1 countdown, honest meter ballistics with peak-hold and clip latch, Mac audio meter, audio-only waveform Review, and reviewed-before-committed Composite suggestions.
- [UXP-14 Learn in place](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place) — "No camera? Open the sample session" link in the readiness checklist ([plan 98](98-help-and-tutorials-pass-UI-NEXT.md)), `?` "About recording & privacy" popover, and the in-setup "While recording" cue preview.

### Decisions applied

All owner decisions from TRIAGE §7 affecting Record are settled and applied here:

- **O-1 (First-visit disclosure):** one starting section open on first visit and after `Reset UI` (for Capture: permission checklist while ungranted, then `Sources` while empty), revising [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md)'s all-collapsed first-visit default.
- **O-12 (Spelling):** en-GB display strings (`Colour`, `Normalise`, `Centre`, `Finalising`, `Customise`).
- **O-18 (Tooltip style):** Title Case control name + 1–2 sentence-case body (what it changes, then scope or reversibility), ~3 s display.
- **O-21 (Reset arrows at default):** `↺` stays visible and dimmed at default with `"Nothing to reset"`.
- **OA-1 / OA-2 (Split preview tray + info area):** Timeline and Media toggles on the left of the preview tray; Undo/Redo with last-command read-out in the middle; `Reset UI · Jobs · History · Reset Edits` on the right; the preview tray ends at the preview column edge; the info area sits under the inspector column.
- **OA-4 (Left/right bias):** Record stage, popovers, and trays honour the `appearance.layout.side` region host ([plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-134).
- **Capture-AV owner decisions (UX-290 / UX-291):** Screen menu puts `Choose Screen…` first (with up to 3 Recent items + `All Screens and Windows ▸` submenu once granted); multi-input mics offer `Channels: Mono — Mix (default) · Input 1 · Input 2 · Stereo` (hidden on single-input mics); HDR camera defaults to `Off` (8-bit SDR) with per-device persistence; preview stays live through 3-2-1 (or freezes last frame under `"Starting…"` until Plan 82 Stage 3's Capture Source Hub lands).
- **Open choice noted in UX-116:** [plan 82](82-record.md) originally intended Review to play the composed layout; while Review plays one raw stream (`Camera` or `Screen`), the heading reads `"Playing: Camera."` (or `Screen`). If composed Review playback lands later, the heading updates to `"Playing: your layout"`.

### Items

#### UX-109 — The Record button is always visible
- **Sources:** `H-record-unify-01`, `plan83-going-on-air`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record.png`, `ax/video-record.txt:89` (`Record, Take 1 … v=Collapsed`, no `lutty.record.start`), `shots/video-record--expanded-p1.png`.
- **Pattern:** [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header)
- **Severity:** critical · **Effort:** S
- **Experience change:**
  - Move `● Record` (`⌘↩`) out of the collapsed `Record` disclosure into a pinned **readiness header** at the top of the `Record › Capture` inspector, styled in the existing section-header idiom.
  - Directly beneath the button, show one live consequence line:
    - When ready: `"Ready · Take 1 · About 55 MB/min · Over 10 hours left"` (derived from the same readiness model `record plan` reports).
    - When blocked: the single blocking reason from `recordUnavailableReason` rendered as a tappable link that opens and highlights the section that fixes it — e.g. `"Allow camera access — Permissions"`, `"Choose a camera — Sources"`, or `"Not enough free disk space — Save To"`.
  - While any required permission is ungranted, the permission checklist ([UX-110](#ux-110--permissions-as-a-readiness-checklist)) sits inside this pinned header.
  - Keep the existing `Record` disclosure (`id: "record.recording"`) below the header for elapsed time, warnings, unfinished-take recovery, and the Focus reminder; keep it revealed while `record.phase != .idle`, and default it open until the first completed take.
  - Do **not** add a second Record button on the stage — one home, always visible — so the stage hint (`RecordStage.swift:180`, `"Press Record (⌘↩) to start…"`) names a visible control.
  - While `record.phase == .recording` or `.finalising`, the pinned header swaps to **■ Stop** and **Mark** with live elapsed time; after Stop it hands over to Review ([UX-116](#ux-116--show-what-happens-while-recording-and-after-stop)).
  - `Record › Composite` (Export) and `Record › Stream` (On Air / Off Air) adopt the same pinned header pattern once those subtabs are captured and verified.
- **Code anchors:** `Sources/LuttyApp/Record/RecordPanel.swift:22-24` (`LuttyDisclosure("Record", id: "record.recording", ...)`), `RecordPanel.swift:91-176` (`recordDetail`, `recordControls`, `recordButtons`), `Sources/LuttyApp/Record/RecordStage.swift:177-187` (`hint`), `Sources/LuttyApp/Record/RecordWorkspace.swift:820` (`recordUnavailableReason`), `Sources/LuttyApp/Record/StreamPanel.swift:50-100` (`topBar`).
- **CLI, Automation & undo implications:** None. `startRecording`, shortcut `⌘↩`, and accessibility identifier `lutty.record.start` move with the button. Recording is not an undoable edit (`RecordPanel.swift:8`). Menu-bar `Start/Stop Recording ⌘↩` is tracked in [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) (UX-023).
- **Acceptance checks:**
  - Opening `Record › Capture` with all sections collapsed still shows `● Record (⌘↩)` and its live readiness or tappable blocking-reason line.
  - Clicking a blocking reason opens and highlights the target section (`Permissions`, `Sources`, or `Save To`).
  - `lutty.record.start` is present in the default (unexpanded) `ax/video-record.txt` capture.
  - Entering `.recording` swaps the pinned header cleanly to `■ Stop` + `Mark` + elapsed time without clipping at 340 pt inspector width.

#### UX-110 — Permissions as a readiness checklist
- **Sources:** `H-record-unify-02`, `plan89-part-A3-tcc`, `plan94-rules-ask-permission-when-used`, `plan98-samples-record`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record.png`, `shots/video-record--expanded-p1.png`, `shots/video-record--expanded-p4.png`, `ax/video-record.txt:110-124`, `menus/video-record--expanded-p1--screen.txt` (grounded in the capture's first-run state where camera and microphone reported `.notDetermined` / not allowed).
- **Pattern:** [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable) · [UXP-14 Learn in place](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)
- **Severity:** critical · **Effort:** M
- **Experience change:**
  - **Stage badges become the fix.** In `RecordLayoutPreview`, the yellow camera badge (`"Camera Permission Needed"`) becomes a clickable **Allow Camera…** button (and **Open Settings** when denied/restricted), and the screen slot badge becomes **Allow Screen Recording…** or **Choose Screen…**, reusing `record.requestPermission(_:)` / `record.openPrivacySettings(_:)` / `record.presentScreenPicker()`.
  - **Checklist in the readiness header.** Move the three permission rows into the pinned readiness header ([UX-109](#ux-109--the-record-button-is-always-visible)) as a compact checklist shown **only while a required permission is ungranted**:
    - `Camera — Not yet allowed · [Allow…]`
    - `Microphone — Not yet allowed · [Allow…]`
    - `Screen — Not needed until you choose one` (switches to `Allow…` / `Choose Screen…` if a screen target is selected)
    - Include a quiet fallback link at the foot of the checklist: **"No camera? Open the sample session"** ([plan 98](98-help-and-tutorials-pass-UI-NEXT.md)).
    - Once all required permissions are `Allowed`, the checklist hides and the bottom `Permissions` disclosure collapses to a single status row (`Permissions · All allowed`, [UX-114](#ux-114--record-inspector-in-task-order)).
  - **One vocabulary everywhere.** Replace the split `stream == .screen ? "Not allowed" : "Not asked"` (`RecordPanel.swift:597`) with **`Not yet allowed`** for `.notDetermined` on all three streams; keep `"Lutty hasn't asked macOS yet."` in the tooltip. Keep `Allowed`, `Denied`, and `Restricted` for the other states.
  - **Honest Sources pickers and meter.** While Camera or Microphone is ungranted, suffix the picker value inline (`FaceTime HD Camera — Allow…`, `MacBook Air Microphone — Allow…`) and replace the silent `RecordLevelMeter` with `"Microphone not allowed yet"` until granted.
  - **Break up the bottom wall of text.** Move the `Choose Screen…` vs persistent-list explanation (`RecordPanel.swift:585-586`) into a disabled header line inside `screenMenu` and into the Screen picker tooltip; move the ⌘Tab continuity and local-only privacy notes (`RecordPanel.swift:583-584, 587-588`) into a single `?` **"About recording & privacy"** popover anchored in the readiness header. Keep the post-grant `"Restart Lutty to Apply"` banner and button (`RecordPanel.swift:539-558`) visible in the readiness checklist when triggered.
  - **Pressing Record with missing permissions.** Instead of only setting `startError` inside a possibly collapsed section (`RecordWorkspace.swift:2475, 2559`), reveal the readiness checklist and focus/name the first missing permission.
  - Move `Pause Live Preview` and `Refresh` out of `Permissions` per [UX-113](#ux-113--layout-controls-in-one-place-with-one-undo).
- **Code anchors:** `Sources/LuttyApp/Record/RecordPanel.swift:79-80` (`LuttyDisclosure("Permissions", ...)`), `RecordPanel.swift:215-225` (`sources` pickers + `RecordLevelMeter`), `RecordPanel.swift:535-647` (`permissions`, `permissionRow`, line 597 status label), `Sources/LuttyApp/Record/RecordStage.swift:291-312` (`slotInnerContent`, line 301 `"Camera Permission Needed"`), `Sources/LuttyApp/Record/RecordWorkspace.swift:2475-2580` (`startRecordingFlow`, `ensurePermissions`).
- **CLI, Automation & undo implications:** No CLI change (`record plan` already reports without recording). Permissions are macOS TCC state outside edit history. Real-hardware TCC prompts (`.notDetermined` → grant/deny, Screen Recording relaunch) must be verified by a person on an ad-hoc build.
- **Acceptance checks:**
  - In the first-run ungranted state (camera/mic `.notDetermined`), clicking the camera stage circle triggers `requestPermission(.camera)`.
  - All three streams read `"Not yet allowed"` for `.notDetermined`; `"Not asked"` no longer appears.
  - Sources shows `"Microphone not allowed yet"` in place of a flat meter while microphone access is ungranted.
  - The `?` popover in the readiness header contains the ⌘Tab and local-privacy notes; the three-paragraph block is gone from the bottom of `Permissions`.
  - Once Camera and Microphone are `Allowed` (and Screen is `None`), the checklist hides from the readiness header and `Permissions` collapses to `All allowed`.

#### UX-111 — Simple capture first, layout studio on request
- **Sources:** `H-record-unify-03`, `plan80-layout-tiles`, `plan89-part-B1-direct-canvas`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record.png`, `shots/video-record--expanded-p2.png`, `shots/video-record--expanded-p3.png`, `menus/video-record--menu.txt` (~60 items). *(Code check confirmed the default layout is `"presenter"` at `RecordWorkspace.swift:368, 627`; `"2. Presenter with Thumbnail"` in the capture was persisted state.)*
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) · [UXP-8 Glossary and copy style](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Introduce two disclosure modes on `Record › Capture` sharing **one underlying layout state** (`layoutID` and custom layout):
    1. **Simple (default)** until the user enters Studio, customises a layout, or opens Composite:
       - Shows the readiness header, `Sources`, `Save To` summary, and one **Layout** picker with three plain choices mapped to existing built-in presets:
         - **Camera only** → `camera`
         - **Me + screen** → `presenter` *(code default; does not require a Content attachment)*
         - **Screen only** → `screen`
       - Below the three choices, offer **More Layouts…** (all 9 built-in + saved layouts) and **Customise Layout…** which enters Studio.
       - On a fresh setup with no user override yet, auto-match the layout to chosen sources (e.g. camera-only sources ⇒ `Camera only`).
       - The stage preview is non-editing in Simple mode (no resize handles, no Snap/Safe/Text/Image toolbar). Under the stage hint, show one sentence making the Capture contract explicit: *"Records camera, microphone and screen as separate synced files. This layout is your starting point in Composite — nothing is baked in."*
    2. **Studio (explicit mode)** entered via **Customise Layout…** (or when editing a custom layout):
       - Reveals today's Plan 89 canvas toolbar, `Layout Parts`, `Styles`, and direct canvas editing exactly as built.
       - Displays the shared [UXP-4](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) on-canvas mode bar: **`Layout Studio: Presenter · 4 parts — [Save Layout As…] [Done] (Esc)`**. Clicking **Done** or pressing `Esc` returns to Simple while keeping the customised layout active.
  - Drop leading cue-key numbers from layout picker titles everywhere (`Presenter`, `Presenter with Thumbnail`, `Side by Side`, …) and show the cue key as trailing shortcut text (`⌃⌥1` … `⌃⌥9`) per [UX-001](65-ux-foundations-UI-NEXT.md#ux-001--adopt-one-interface-glossary-and-en-gb-spelling).
- **Code anchors:** `Sources/LuttyApp/Record/RecordPanel.swift:35-71` (`Layout`, `Layout Parts`, `Styles`), `RecordPanel.swift:404-430` (`layout`), `Sources/LuttyApp/Record/RecordStage.swift:177-187, 222-227` (`RecordLayoutEditorCanvas` gating), `Sources/LuttyApp/Record/RecordWorkspace.swift:368, 627` (`layoutID = "presenter"` and Capture→Composite sync), `Sources/LuttyApp/Record/CompositePanel.swift:270-273` (numbered layout titles).
- **CLI, Automation & undo implications:** No new recording semantics. Simple writes the same `layoutID` / custom layout that Studio and Composite share. The Simple/Studio state is a Record UI preference; switching modes pushes **no** layout undo step. Automation and CLI continue to record/read layout IDs unchanged.
- **Acceptance checks:**
  - First visit to `Record › Capture` opens in Simple mode with no canvas editing handles, no `Layout Parts` or `Styles` sections, and the explicit separate-files note under the stage.
  - Choosing `Camera only` with only a camera selected previews the full-frame camera layout.
  - Clicking `Customise Layout…` enters Studio, mounts the UXP-4 mode bar (`Done` / `Esc`), and reveals `Layout Parts` and `Styles`; `Done` returns to Simple with customisations preserved and pushes no undo entry.
  - Layout pickers show plain names with trailing `⌃⌥n` shortcut text rather than `"2. Presenter with Thumbnail"`.

#### UX-112 — Stage slots show empty, filled and blocked
- **Sources:** `H-record-unify-04`, `plan89-part-B2-right-click-menu`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record.png`, `ax/video-record.txt` (Layout preview), `menus/video-record--expanded-p1--target.txt` (`Camera`, `Secondary`, `Screen / Focus`, `Background`).
- **Pattern:** [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) · [UXP-8 Glossary and copy style](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style) · [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)
- **Severity:** major · **Effort:** M
- **Experience change:**
  - **Distinct empty, blocked, and filled slot states** (in the existing placeholder styling):
    - **Blocked** (permission missing): clickable action button matching [UX-110](#ux-110--permissions-as-a-readiness-checklist) (`Allow Camera…` / `Allow Screen Recording…`).
    - **Empty** (no source assigned): clickable in-place action button inside the slot — Camera: **Choose Camera…**; Screen: **Choose Screen…**; Content: **Add Video or Picture…**; Background: **Add Background…**. Each opens the existing picker/file panel or reveals and focuses its inspector row. This is the keyboard and VoiceOver equivalent of §3B's drag-to-slot and lands with or before it.
    - **Filled**: shows a small caption naming the active source (device name, window/app title, or filename) so the stage reads at a glance as a setup summary.
  - **Unify slot & object vocabulary** per [UX-001](65-ux-foundations-UI-NEXT.md#ux-001--adopt-one-interface-glossary-and-en-gb-spelling):
    - Rename `Secondary` → **`Content`** in Layout Parts, context menus, and Composite Scene pickers (`CompositePanel.swift:284`).
    - Rename `Screen / Focus` → **`Screen`** everywhere outside Composite focus cues (where `Focus` suffices).
    - Use **`Part`** for Record layout objects (`Hide Part`, `Part Order` instead of `Layer Order` at `RecordLayoutEditorCanvas.swift:690`), and **`Frame`** for visual borders (`No Frame`, `Accent Ring`, `Import Frame Image…`).
  - **Gesture grammar ([UXP-12](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)):**
    - In **Simple mode** ([UX-111](#ux-111--simple-capture-first-layout-studio-on-request)), clicking a slot triggers its source/attachment picker action directly.
    - In **Studio mode**, clicking selects the part, dragging moves it, edge/corner handles resize it, and right-click opens the one canonical Part context menu ([UXP-10](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)); empty slots still expose their clickable empty-state button inside the slot.
  - **Cross-reference ([plan 68](68-unify-tab-UI-NEXT.md#ux-046--unify-headers-and-menus-show-current-values) part 2):** In the canonical Record part context menu (`RecordLayoutEditorCanvas.swift:699-825`), add `✓` checkmarks for the current `Shape`, applied `Built-in Style`, `Visual Border Frame`, `Solid Border`, `Soft Shadow`, and `Backdrop` (`Fill Slot`, `Fit Whole Source`, and `Flip Horizontal` already draw checkmarks at `:720-733`), and add inline disabled reasons: `"Paste Part Style (nothing copied)"` and `"Clear Visual Border (no border set)"`.
- **Code anchors:** `Sources/LuttyApp/Record/RecordStage.swift:247-345` (`slotView`, `slotInnerContent`, `screenSlotContent`), `Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift:690-835` (context menu: `Layer Order`, `Change Shape`, `Framing & Source`, `Style`, `Visual Border & Effects`), `Sources/LuttyApp/Record/CompositePanel.swift:284-291` (`Secondary` picker).
- **CLI, Automation & undo implications:** Slot actions reuse existing bindings so Automation stays 1:1. Internal slot role IDs keep `secondary`; CLI `layout inspect` / `record attach` accept both `content` and `secondary` during transition.
- **Acceptance checks:**
  - Each empty slot on `Record › Capture` shows its explicit action label and triggers the corresponding picker via mouse, keyboard, and VoiceOver.
  - Filled slots display the device, window/app, or file name caption.
  - `"Secondary"` and `"Layer Order"` no longer appear in Record UI strings or menus.
  - Right-clicking a part in Studio shows checkmarks on active Shape, Style, Frame, Solid Border, Shadow, and Backdrop, and explains disabled Paste/Clear items.

#### UX-113 — Layout controls in one place, with one undo
- **Sources:** `H-record-unify-05`, `plan64-section3D-history-document`, `plan89-part-B4-styles-section`, `plan89-part-A2-pause-preview`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record--expanded-p2.png`, `shots/video-record--expanded-p4.png`, `ax/video-record--expanded-p1.txt`.
- **Pattern:** [UXP-7 Reset and undo grammar](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)
- **Severity:** major · **Effort:** M
- **Experience change:**
  - **One home per verb:**
    1. **Layout picker:** lives only in `Inspector › Layout`. In Studio, the canvas toolbar layout name becomes a read-only clickable label that scrolls to and reveals `Inspector › Layout` (absent in Simple).
    2. **Add Text / Add Image…:** live only in the Studio canvas toolbar (canvas-adjacent); remove the duplicate `Add Text` / `Add Image…` buttons from `Layout Parts`, which keeps the part list and `Save Layout As…`.
    3. **Pause Live Preview & Refresh:** place one **Pause Live Preview** toggle in the readiness header / stage banner area; remove both `Pause Live Preview` and `Refresh` from `Permissions` (`RecordPanel.swift:562-581`). Refresh runs automatically when `Permissions` is revealed, keeping a manual Refresh button only inside the active readiness checklist ([UX-110](#ux-110--permissions-as-a-readiness-checklist)).
    4. **Delete the Styles `Target` picker** (`RecordStylesSection.swift:1237-1240`). `Styles` always edits the current canvas / `Layout Parts` selection, showing the selected part's name in the section `detail:` (`selectedStyleDetail`, `RecordPanel.swift:396`) and an empty state `"Select a part on the stage"` when nothing is selected. This eliminates the mode error of styling Camera while Screen is highlighted.
    5. **Drop tiny per-row `↑` / `↓` buttons** (8×9 px) in `Layout Parts`; keep per-row eye (visibility) and lock controls alongside the existing `Front / Up / Down / Back` row, canvas drag, and `Part Order` context menu.
  - **One undo stack:** retire the private `LayoutUndoSnapshot` stack (`RecordWorkspace.swift:434-459`) or route it directly into `HistoryDocument.recordCapture` (`WorkspaceSurface.historyDocument` returning `.recordCapture` on `Record › Capture`, per §3D). The Studio toolbar Undo/Redo buttons bind to the exact same `recordCapture` history as the preview tray Undo/Redo and Edit menu, with consistent named labels (`"Undo Move Part · Camera"`, `"Undo Change Shape · Camera"` per [UXP-7](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)).
- **Code anchors:** `Sources/LuttyApp/Record/RecordStylesSection.swift:234, 762, 1232-1241` (`effectiveInspectorTargetID`, `LuttyPicker("Target", ...)`), `Sources/LuttyApp/Record/RecordPanel.swift:58-62, 396-402, 562-581` (`selectedStyleDetail`, Permissions Pause/Refresh), `Sources/LuttyApp/Record/RecordWorkspace.swift:434-459` (`LayoutUndoSnapshot`), `Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift` (Studio toolbar Undo/Redo & layout menu), `Sources/LuttyCore/WorkspaceSurface.swift:47, 77` (`historyDocument`, `.recordCapture`).
- **CLI, Automation & undo implications:** Keep all underlying actions and section IDs (`record.layout`, `record.layoutParts`, `record.styles`); only duplicate UI controls are removed. Existing Automation recordings that targeted a removed duplicate must replay cleanly via the canonical action. Unifying layout undo into `HistoryDocument.recordCapture` makes Capture layout undo/redo visible to History popover, Edit menu, and CLI history inspection.
- **Acceptance checks:**
  - `Styles` contains no `Target` picker; selecting any part on canvas or in `Layout Parts` immediately updates `Styles` and its header detail.
  - `Permissions` contains no `Pause Live Preview` or `Refresh` row when all permissions are granted.
  - Moving or restyling a part in Studio updates the preview tray's last-command read-out (`"Move Part · Camera"`), Edit menu (`"Undo Move Part · Camera"`), and History popover identically; `⌘Z` and toolbar Undo reverse the exact same step.

#### UX-114 — Record inspector in task order
- **Sources:** `H-record-unify-06`, `plan96-owner-decisions-9`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record.png`, `shots/video-record--expanded-p1.png` through `p4.png`, `ax/video-record.txt:89-110` (only 4 of 9 headers carried `detail:`; expanded height ≈ 3400 px).
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)
- **Severity:** major · **Effort:** S
- **Experience change:**
  - Reorder `Record › Capture` disclosures into causal task order — **gate → inputs → destination → layout → attachments → formats → permissions** — and populate `detail:` on **every** header (configuration sections always show their current value, no label prefix, middle-truncated with full string in tooltip per [UXP-3](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)):
    1. **Pinned readiness header** (`● Record (⌘↩)` + consequence/blocking line + conditional permission checklist, [UX-109](#ux-109--the-record-button-is-always-visible)/[UX-110](#ux-110--permissions-as-a-readiness-checklist)), followed by the `Record` disclosure (`id: "record.recording"`, detail e.g. `Take 1` or live elapsed time).
    2. **Sources** (`id: "record.sources"`) — detail e.g. `FaceTime Camera · Mic · No screen`; opens automatically when `!record.hasAnySource && record.phase == .idle` (starting section once permissions are allowed, per [UXP-1](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)).
    3. **Save To** (`id: "record.save"`) — detail e.g. `Talk · Take 1 · Lutty Sessions`.
    4. **Layout** (`id: "record.layout"`) — detail e.g. `Presenter` (or `Camera only` in Simple); `Layout Parts` (`id: "record.layoutParts"`, detail `4`) and `Styles` (`id: "record.styles"`, detail `Camera`) follow immediately **only in Studio mode** ([UX-111](#ux-111--simple-capture-first-layout-studio-on-request)).
    5. **Background and Content** (`id: "record.attachments"`) — detail `None` or `2 files`.
    6. **Formats** (`id: "record.formats"`) — detail e.g. `HEVC · 30 fps`.
    7. **Permissions** (`id: "record.permissions"`) — detail `All allowed` or `2 to allow`; collapses to one compact status row once all streams are granted.
  - Move **`Global cue keys (⌃⌥)`** out of `Formats` into the `"While recording"` preview line under the readiness/Record area ([UX-116](#ux-116--show-what-happens-while-recording-and-after-stop)), linking to `Settings › Shortcuts`.
  - Hide raw filenames in everyday labels: e.g. `"Separate voice file"` (detail tooltip mentions `voice.wav`) and `"Pointer log for Composite zoom"` (detail tooltip mentions `pointer.ndjson`) per [UX-001](65-ux-foundations-UI-NEXT.md#ux-001--adopt-one-interface-glossary-and-en-gb-spelling).
  - Coordination with [plan 96](96-settings-and-configuration-pass-UI-NEXT.md): if Plan 96 Stage 2 promotes Record defaults (sessions folder, codecs, countdown, cue keys) to Settings, `Save To` and `Formats` show current/last-used values with a Settings link rather than duplicating default editors.
- **Code anchors:** `Sources/LuttyApp/Record/RecordPanel.swift:22-81` (section order & `detail:`), `RecordPanel.swift:230` (`Separate voice.wav`), `RecordPanel.swift:475-527` (`formats` including `Global cue keys`), `Sources/LuttyApp/LuttySectionRegistry.swift` (`record.*` IDs).
- **CLI, Automation & undo implications:** All `record.*` section IDs and reset actions remain unchanged so Automation, tutorials, and Command Palette jumps continue working. Header summaries are read-only derived strings.
- **Acceptance checks:**
  - Every `Record › Capture` section header displays a non-empty `detail:` summary when collapsed, readable in `ax/video-record.txt`.
  - `Sources` and `Save To` sit directly below the readiness/Record area, visible without scrolling on a 1073 pt window.
  - `python3 Scripts/test_section_inventory.py --self-test` reports `0 problems`.

#### UX-115 — The tray follows the Record stage
- **Sources:** `H-record-unify-07`, `A-shell-05` (part: Record), `plan64-section3A`, `plan64-section3B2`, `plan64-section3D-transport-routing`; evidence `.build/ui-capture/tour-0.10.0/shots/video-record.png`, `crops/video-record--tray.png` (clip transport/timeline for `Pacific-Arena-Cove-Stereo.mp4` + leaked Retouch status hint).
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-6 Status contract](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Prioritise **Stage 1's Capture slice** ahead of Composite bin retirement so nothing beneath `Record › Capture` acts on a hidden file:
    1. `Capture` (idle, countdown, recording, finalising) and `Stream` use `TrayTransport.none` — zero clip transport, Moments lane, timeline lanes, or clip editing tools; the Record stage reclaims the 132–156 pt height.
    2. Entering `Record` (and starting countdown/recording) pauses the hidden library clip player (`WorkspaceSurface.keepsPlayback` updated per §3A).
    3. On `Capture` setup and `Stream`, the preview tray's **Timeline** toggle ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) OA-1) is disabled with the tooltip `"Not used while setting up Capture."` / `"Not used while streaming."` ([UXP-9](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)). On `Composite`, it toggles `CompositeTimeline` (`TrayTransport.composite`); on `Review`, it toggles the Review mark/cue strip (`TrayTransport.recordReview`, [UX-116](#ux-116--show-what-happens-while-recording-and-after-stop)).
    4. `MediaSelector` adopts `.recordAttachments` (§3B.2) on `Capture` and `Stream`: clicking a thumbnail **never** silently mutates off-screen `workspace.selection`. Instead, it assigns to an armed slot, accepts drag-to-slot, or opens an anchored popover (`Use as Background`, `Use as Content`, `Add as Image Overlay`, `Open Take in Review`, `Open in Record › Composite`), displaying `Background` / `Content` / `Overlay` / `Take` badges on bound tiles.
    5. Under [UXP-6](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract) and [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), clear any leaked editing-tab hints (such as Retouch) on tab switch; the info area's Identity slot displays Record's own idle identity (`"Record · Capture · Take 1"`, `"Record · Composite · <Project>"`, or `"Record · Stream · Off Air"`).
    6. Transport shortcuts pressed on `Capture` setup or `Stream` report cleanly (`"Only available while previewing media, Review or Composite"`) instead of controlling the hidden clip (§3D).
- **Code anchors:** `Sources/LuttyCore/WorkspaceSurface.swift:45-55, 81-111` (`keepsPlayback`, `historyDocument`, `TrayTransport`, `TraySelectorRole`), `Sources/LuttyCore/PreviewLayout.swift`, `Sources/LuttyApp/WorkspaceTray.swift`, `Sources/LuttyApp/MediaSelector.swift`, `Sources/LuttyApp/WorkspaceShortcuts.swift:292-304`.
- **CLI, Automation & undo implications:** `PreviewLayout` changes flow directly to `lutty-cli view layout --page record --record-section capture|composite|stream [--record-phase review]` (§3E). `record attach --slot background|content|overlay [--file <url>]` provides CLI parity for `.recordAttachments` with undo in `HistoryDocument.recordCapture`.
- **Acceptance checks:**
  - Switching from a playing video in `Styles` to `Record › Capture` pauses clip audio immediately, removes clip transport/lanes, and expands the stage height.
  - Clicking a thumbnail in `MediaSelector` on `Capture` opens the slot-assignment popover and does not change `workspace.selection`.
  - Pressing `Space` on `Capture` idle does not start the hidden clip; pressing `⌘Z` acts on `HistoryDocument.recordCapture`.
  - `ax/video-record.txt` contains no Retouch hint and no clip transport controls; `lutty-cli view layout --page record --record-section capture` reports `trayTransport: none` and `selectorRole: recordAttachments`.

#### UX-116 — Show what happens while recording and after Stop
- **Sources:** `H-record-unify-08`, `plan64-section3A-review`; code-cited (`RecordControlStrip.swift`, `RecordStage.swift:546`, `RecordPanel.swift:17, 187`, `RecordReview.swift:8`; recording and review states not yet captured in `tour-0.10.0`).
- **Pattern:** [UXP-6 Status contract](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract) · [UXP-14 Learn in place](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)
- **Severity:** major · **Effort:** M
- **Experience change:**
  - **In-setup "While recording" preview:** in the readiness area (visible in Simple mode), add a one-line preview: *"A floating strip and menu-bar timer give you Mark and Stop in any app. `⌃⌥.` stops."* beside a **Show Cue Keys** popover that lists the active `⌃⌥` bindings read live from the user's `RecordGlobalCueProfile` (never hard-coded), with an **"Edit in Settings › Shortcuts"** link. Show this line expanded until the user's first completed take, then collapse it to a compact row. This absorbs `Formats › Global cue keys (⌃⌥)` ([UX-114](#ux-114--record-inspector-in-task-order)).
  - **Recording status precedence:** while `record.phase == .recording`, the info area Mode slot takes top precedence ([UXP-6](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)): `"Recording · Take 1 · 02:14 — ⌘↩ or ⌃⌥. stops"`.
  - **Clear Review heading and primary consequence:** head `RecordReviewStage` with plain context: *"Take 1 saved — camera and screen as separate synced files. Playing: Camera."* (or `Screen`; if Plan 82's composed Review playback lands later, `"Playing: your layout"`). Label the prominent primary button with its consequence: **`Continue in Composite — see them combined in your layout`**. Keep `Quick Export…` secondary as today.
  - **Unified Review transport:** adopt §3A's `.recordReview` tray transport (`AVPlayerView.controlsStyle = .none` in `RecordReview.swift:55`, hoisting Play/Pause, scrubber, timecode, speed, `Camera | Screen` switcher, and collapsible mark/cue strip into `WorkspaceTray`).
  - **Clean post-Review focus:** after `Discard Take…` (which keeps confirm-then-Bin because a take is not an undoable edit) or `Record Another Take`, return keyboard focus and inspector scroll position to the pinned readiness header; confirm Discard in the info area (`"Take 1 moved to the Bin"`).
- **Code anchors:** `Sources/LuttyApp/Record/RecordControlStrip.swift`, `Sources/LuttyApp/Record/RecordStage.swift:546` (`RecordingStatusStage`), `Sources/LuttyApp/Record/RecordPanel.swift:17-20, 187`, `Sources/LuttyApp/Record/RecordReview.swift:8-118` (`RecordReviewStage`, `RecordReviewPlayer`, `RecordReviewSection`), `Sources/LuttyCore/Record/RecordGlobalCueShortcuts.swift`.
- **CLI, Automation & undo implications:** No change to take file formats. Recording is not an edit; Discard remains a confirmed move-to-Bin. The `Show Cue Keys` popover reads the live `RecordGlobalCueProfile`. `lutty-cli view layout --page record --record-section capture --record-phase review` reports `trayTransport: recordReview`.
- **Acceptance checks:**
  - Before the first completed take, the setup screen shows the "While recording" line and `Show Cue Keys` popover reflecting any customised `RecordGlobalCueProfile` keys.
  - During Review, no AVKit inline transport bar appears inside `RecordReviewStage`; Play/Pause, scrubbing, and `Space` / `J` / `K` / `L` / `,` / `.` all drive `record.reviewPlayer` through `WorkspaceTray`.
  - After `Record Another Take` or `Move to Bin`, focus lands on the readiness header and the info area confirms `"Take 1 moved to the Bin"` on discard.

#### UX-246 — Composite sources come from the media selector, with roles shown
- **Sources:** `plan64-section3B1` (`.compositeSources`), `plan64-section3B2` (Session Takes scope), `plan64-stage2`, `plan64-section3C` (selection sync); code-verified (`WorkspaceSurface.swift:104-106`, `CompositeStage.swift:23-24`).
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) · [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)
- **Severity:** major · **Effort:** L
- **Experience change (revises §3B.1):**
  - Make `MediaSelector` (`.compositeSources`) the source bin for `Record › Composite`, so every click visibly acts on Composite:
    1. **Role badges:** tiles already in `composite.project.sources` display an accent ring and a full-word glossary role pill (**`Camera`**, **`Screen`**, **`Content`**, **`Background`**, **`Voice`**, **`Music`**, or **`Region`** for Plan 81 single-recording regions) — replacing the abbreviated pills in §3B.1 (`Cam`, `BG`, `Slides`, `Audio`). Recorded takes carry a **`Take`** marker.
    2. **Click grammar (revises §3B.1 Smart Click):** clicking a tile that is **not yet** a Composite source opens a compact anchored menu — **`Add as Camera · Screen · Content · Background · Voice · Music`** — with the inferred role listed first and tagged **`Suggested`**. It never adds silently on click. Clicking an existing source selects it in Composite (`composite.selectedSourceID`), highlighting and scrolling its timeline track into view. Right-click adds **Remove from Composite**, **Change Role ▸**, **Open Regions…** (video), and **Fix in Editor…** ([UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite)).
    3. **Drag to a canvas slot:** dragging any `MediaSelector` tile onto a slot in `CompositeStage` / `RecordLayoutEditorCanvas` highlights the slot and assigns both source role and active scene slot in one undoable step.
    4. **Selector header:** shows `"24 shown · 4 in Composite"`, an **In Composite** filter chip, and **Add Selected (n)** (disabled with reason when selection is empty).
    5. **Session Takes scope:** a **Library | Takes** segmented switch in the selector header while `Record` is active lets users browse current-session takes without leaving Lutty.
    6. **Retire the 204 pt `sourcesBin` sidebar** in `CompositeStage.swift:23-24` once `MediaSelector` + `Inspector › Sources` cover offsets, gain, mute/solo, role switching, and removal. Selection stays bidirectionally synced between `Composite` and `MediaSelector`.
- **Code anchors:** `Sources/LuttyCore/WorkspaceSurface.swift:101-111` (`TraySelectorRole`), `Sources/LuttyApp/MediaSelector.swift`, `Sources/LuttyApp/Record/CompositeStage.swift:20-36` (`sourcesBin`, `.onDrop`), `Sources/LuttyApp/Record/CompositePanel.swift:336-380` (`sourcesContent`), `Sources/LuttyApp/Record/CompositeWorkspace.swift`.
- **CLI, Automation & undo implications:** Adding sources, changing roles, and slot drops are `HistoryDocument.composite` edits — undoable, recorded as Automation `composite` steps, and mirrored by CLI `composite sources add-selection` (§3E). `selectorRole`, the `In Composite` filter chip, and `Library | Takes` are view state reported by `lutty-cli view layout`.
- **Acceptance checks:**
  - Clicking an unadded tile on `Record › Composite` opens the anchored role menu with the inferred role first as `Suggested` and does not mutate `workspace.selection` or silently add.
  - Added tiles show full-word role pills (`Camera`, `Screen`, `Content`, `Background`, `Voice`, `Music`, `Region`) and accent rings; selecting a source in Inspector scrolls its tile into view.
  - Dragging a tile onto a Composite canvas slot adds and assigns it in one `⌘Z` step; `CompositeStage` has no left `204 pt` `sourcesBin` column.

#### UX-247 — Round trips between Composite and the editors: Fix in Editor and Back to Composite
- **Sources:** `plan64-section3C` (`Grade / Trim Source…`, `← Back to Composite`, `Compose Selected in Composite`), `plan64-section3D` (palette actions); code-verified (`MediaSelector.swift:906`, `MediaPanel.swift:516` have `"Open in Composite"` only).
- **Pattern:** [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) (return pill) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)
- **Severity:** major · **Effort:** M
- **Experience change (revises §3C):**
  - **`Fix in Editor…` (replaces `"Grade / Trim Source…"`):** available on a Composite source's context menu, canvas slot menu, and `Inspector › Sources` row (with submenu choices `Styles`, `Picture`, `Audio`; default action opens `Styles`). Choosing it sets `workspace.selection = sourceURL`, switches to that tab, and mounts a persistent return pill in the **[UXP-4](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) mode-bar position** (replacing §3C's status-row placement):
    - **`Editing Camera source for 'Talk' — [Back to Composite] [×]`**
  - The return pill survives tab switches (e.g. `Styles` → `Picture` → `Audio`) until the user clicks **Back to Composite**, presses `⌘[`, or dismisses it.
  - On return, `CompositePlaybackEngine` invalidates and refreshes frames for the edited source, and the info area confirms e.g. `"Camera source updated — 2 edits"`.
  - **`Compose Selected (n)…` (replaces `"Compose Selected in Record › Composite…"`):** in `Media` and `Batch` when 2 or more files are selected, opens `Record › Composite`, imports the selected files with inferred roles marked **`Suggested`** ([UX-248](#ux-248--composite-suggestions-are-reviewed-not-applied-roles-sync-and-suggest-scenes)), and fits the best starter layout — all in one undoable transaction. When 1 video is selected, **Open in Record › Composite (Regions…)** remains synced with [plan 81](81-composite-single-recording-NEXT.md).
  - Add Command Palette entries: `"Back to Composite"`, `"Add Selected Media to Composite"`, and `"Show Session Takes"`.
- **Code anchors:** `Sources/LuttyApp/MediaSelector.swift:906`, `Sources/LuttyApp/MediaPanel.swift:516`, `Sources/LuttyApp/Record/CompositePanel.swift:348-378`, `Sources/LuttyApp/Record/CompositePlaybackEngine.swift`, `Sources/LuttyApp/PaletteIndex.swift`, `Sources/LuttyCore/Shortcuts.swift`.
- **CLI, Automation & undo implications:** `Fix in Editor…` and `Back to Composite` are navigation only; edits made in `Styles`/`Picture`/`Audio` are ordinary per-file `HistoryDocument.edits` steps. `Compose Selected (n)…` is one `HistoryDocument.composite` transaction, recorded by Automation and mirrored by CLI `composite sources add-selection` or `composite new --camera … --content …`.
- **Acceptance checks:**
  - Choosing `Fix in Editor…` on a Composite source opens `Styles` with the source current and displays the return pill in the mode-bar position; switching to `Audio` keeps the pill visible.
  - Tweaking exposure and clicking `Back to Composite` (or pressing `⌘[`) returns to `Record › Composite`, refreshes rendered frames live, and shows the update confirmation in the info area.
  - Selecting 3 files in `Media` exposes `Compose Selected (3)…`, creates the Composite setup in one `⌘Z`-reversible step, and tags inferred roles as `Suggested`.

#### UX-248 — Composite suggestions are reviewed, not applied: roles, sync and Suggest Scenes
- **Sources:** `plan80-automatic-help` (Sync, Roles, Camera framing, Suggest Scenes, Zoom on activity), `plan80-suggestions-versus-commits`, `plan80-risks`; code-verified (`CompositePanel.swift:361-366` has manual nudge buttons; automatic role inference, audio sync, and Suggest Scenes are Plan 80 Stages 2 and 5).
- **Pattern:** [UXP-13 Preview truth](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth) · [UXP-7 Reset and undo grammar](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar) · [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)
- **Severity:** major · **Effort:** M
- **Experience change:**
  - As [plan 80](80-composite-NEXT.md) Stages 2 and 5 land, give every automatic Composite proposal one consistent **review-before-commit** idiom matching Moments ([plan 54](54-moments-NEXT.md)):
    1. **Suggested roles:** a guessed role appears on the source row and `MediaSelector` tile as **`Screen · Suggested`** with an inline **Accept** button and role menu; **Accept All Roles** sits in the `Sources` section header.
    2. **Audio sync:** after Sync runs, each source row states the factual outcome — `"Synced by sound · +1.24 s"` or `"Couldn't sync — no shared sound. Nudge against the waveforms."` — and waveforms align visibly in `CompositeTimeline`. Per Plan 80, failed sync **never** moves a source by guessing. Keep the manual nudge buttons (`-1s`, `-0.1s`, `-1f`, `+1f`, `+0.1s`, `+1s` at `CompositePanel.swift:361-366`), and make horizontal drag of a source's waveform in `CompositeTimeline` the direct-manipulation equivalent ([UXP-12](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)).
    3. **Suggest Scenes:** renders proposed scene cuts as dashed blocks on the scenes lane with a review bar: **`7 suggested scenes — [Accept All] [Clear Suggestions]`**. Each suggested block's context menu offers **Accept** and **Remove**.
    4. **Undo grammar:** suggestions never enter edit history. Accepting a role, sync offset, or scene set commits as **one** named undo step in `HistoryDocument.composite` (e.g. `"Undo Accept 7 Scenes"`).
- **Code anchors:** `Sources/LuttyApp/Record/CompositePanel.swift:352-377`, `Sources/LuttyApp/Record/CompositeTimeline.swift`, `Sources/LuttyApp/Record/CompositeWorkspace.swift`.
- **CLI, Automation & undo implications:** Unaccepted suggestions are ephemeral and outside edit history (Plan 80). Accepting is a `HistoryDocument.composite` edit, recorded by Automation and mirrored by CLI `composite suggest --roles|--scenes` and `composite sync [--dry-run]`.
- **Acceptance checks:**
  - Running `Suggest Scenes` creates dashed preview blocks without pushing an undo step; `Clear Suggestions` leaves history unchanged; `Accept All` commits in one named undo step (`"Undo Accept N Scenes"`).
  - A source with no shared audio reports `"Couldn't sync — no shared sound. Nudge against the waveforms."` and preserves its `0.00 s` offset.
  - Dragging a source waveform horizontally adjusts `offsetSeconds` live and matches the nudge buttons.

#### UX-249 — Draw the focus region on the source, not only from presets
- **Sources:** `plan80-zoom-within-a-source`, `plan89-part-B2` (`Framing & Source › Zoom to Focus Region…`), `plan81-zooming-into-the-screen` (1.5× softness flag); code-verified (`CompositePanel.swift:293-300` and `RecordLayoutEditorCanvas.swift:750-756` offer `CompositeFocusRegionPreset` pickers only).
- **Pattern:** [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) · [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)
- **Severity:** minor · **Effort:** M
- **Experience change:**
  - Add direct rectangle drawing on the source canvas for focus regions:
    1. **Zoom to Focus Region…** in the slot's right-click menu (`RecordLayoutEditorCanvas.swift:750`) and in `Composite › Scene` (`CompositePanel.swift:293`) enters Focus Region mode with the shared [UXP-4](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) mode bar: **`Focus Region: Scene 4 · Screen — [Presets ▾] [Apply] [Cancel] (Esc)`**.
    2. While active, the slot temporarily displays the **whole source** with the current focus rectangle outlined using the shared 8-point resize handles.
    3. Dragging draws or adjusts the rectangle; locking to the slot's aspect ratio is the default (holding `⇧` toggles free/locked aspect) so regions do not accidentally letterbox.
    4. Show a live enlargement readout in the bar, flagging Plan 81's 1.5× threshold: e.g. **`Enlarges 1.8× — may look soft`**.
    5. Existing `CompositeFocusRegionPreset` choices (`Whole`, `Centre`, `Top Left`, …) stay available in the mode bar's `Presets ▾` menu.
    6. **Apply** commits the focus region (with ease-in/out) as one undo step; **Cancel** or `Esc` restores the scene unchanged.
- **Code anchors:** `Sources/LuttyApp/Record/CompositePanel.swift:293-300` (`Focus region` picker), `Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift:750-756` (`Zoom to Focus Region`), `Sources/LuttyApp/Record/CompositeStage.swift`.
- **CLI, Automation & undo implications:** Focus region is a scene property, so `Apply` commits one `HistoryDocument.composite` edit recorded by Automation. Flag for [plan 95](95-cli-parity-pass.md) parity: ensure CLI supports `composite scene set --focus-region x,y,w,h` (not presets alone).
- **Acceptance checks:**
  - Entering `Zoom to Focus Region…` mounts the UXP-4 mode bar and shows the full source with draggable 8-point handles.
  - Drawing a region smaller than `1/1.5` of slot width displays the `"Enlarges N.N× — may look soft"` warning live.
  - `Apply` commits in one undoable step; `Cancel` / `Esc` leaves the scene untouched; mode handles never render into export.

#### UX-290 — Capture sources: the system screen picker first, microphone channels, HDR as a choice
- **Sources:** `OPEN_ISSUES#record-capture-tab` (owner decisions 2, 3, 4: Capture-AV #4 10-bit/HDR camera default, #5 `SCContentSharingPicker` UX, #6C mic channel routing); code-verified (`Sources/LuttyCore/Record/RecordPlan.swift:583` hard-codes `microphoneChannels = 1`; `RecordPanel.swift:246-288` puts `Choose Screen…` first with the full persistent list inline below).
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major *(hard-coded mono breaks two-input audio interfaces and dual-lav receivers)* · **Effort:** M
- **Experience change:**
  - **Screen menu (`RecordPanel.swift:246`):** keep **`Choose Screen…`** (macOS `SCContentSharingPicker`) first. While Screen Recording permission is not granted, show only `None`, `Choose Screen…`, the one-line disabled picker explanation ([UX-110](#ux-110--permissions-as-a-readiness-checklist)), and `Allow Persistent List…`. Once granted, show up to **three Recent** targets right below `Choose Screen…`, and fold the full Displays / Windows / Apps enumeration into an **`All Screens and Windows ▸`** submenu so the menu stays short and scannable.
  - **Microphone channels:** when the selected microphone reports 2 or more input channels, show **`Channels`** in `Sources` with **`Mono — Mix` (default) · `Input 1` · `Input 2` · `Stereo`**. On single-input microphones, omit the row completely ([UXP-9](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable): no dead control). When `Stereo` is selected, `RecordLevelMeter` splits into a two-bar L/R meter. Persist per device ID.
  - **HDR camera:** when the selected camera advertises 10-bit HDR capability, show **`HDR (HLG): Off | On`** under Camera with the caption *"Larger files; best for phones and HDR displays."* Default **`Off`** (8-bit SDR) so takes match Composite and export defaults. Omit the control when the camera is SDR-only. Persist per device ID.
- **Code anchors:** `Sources/LuttyApp/Record/RecordPanel.swift:210-315` (`sources`, `screenMenu`), `Sources/LuttyCore/Record/RecordPlan.swift:583` (`microphoneChannels`), `Sources/LuttyCore/Record/RecordCaptureDevices.swift`, `Sources/LuttyCore/Record/RecordAVCaptureAdapter.swift`.
- **CLI, Automation & undo implications:** Setup choices outside edit history (stored in Record preferences per device and written into the take manifest). Add CLI flags `record run --mic-channels mono|1|2|stereo --hdr on|off`, and extend `record devices` to report real HAL channel counts and HDR capability (Capture-AV #14).
- **Acceptance checks:**
  - With Screen Recording granted, `screenMenu` shows `None`, `Choose Screen…`, up to 3 Recent items, and `All Screens and Windows ▸` (not an unbounded flat list).
  - Selecting a 2-channel audio interface reveals `Channels` (`Mono — Mix` default); choosing `Stereo` splits the meter into two bars; selecting the built-in single-channel mic hides `Channels`.
  - Selecting an HDR-capable camera reveals `HDR (HLG)` defaulting to `Off`; selecting an SDR-only camera hides it; switching devices remembers each device's choice.

#### UX-291 — Monitoring you can trust: live through the countdown, honest meters, audio-only Review
- **Sources:** `OPEN_ISSUES#record-capture-tab` (owner decision 5, Capture-AV #7C/BP1 preview teardown before countdown; Capture-AV #15 meter ballistics, peak-hold, clip latch, system-audio meter, and audio-only Review); code-verified (no peak-hold/clip-latch code in `Sources/LuttyApp/Record/`, and `RecordReview.swift:31-43` shows a static placeholder with no playback for audio-only takes).
- **Pattern:** [UXP-13 Preview truth](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)
- **Severity:** minor · **Effort:** M
- **Experience change:**
  - **Live through the 3-2-1 countdown:** camera and screen previews keep running live through `3 · 2 · 1` so the framing seen at `1` is exactly what starts recording, with no black flash on writer hand-off (delivered by [plan 82](82-record.md) Stage 3 Capture Source Hub). Until the Capture Source Hub lands, freeze the **last live preview frame** under a `"Starting…"` label rather than dropping to black.
  - **Honest audio meters:** upgrade `RecordLevelMeter` to standard ballistics (fast attack, ~300 ms release), a **peak-hold tick** held for 1.5 s, and a clickable **red clip latch** that stays lit until clicked, with tooltip `"Clipped at 0:42 — lower the input level."` When **System audio** is enabled, show a second meter labelled **`Mac audio`** directly below the microphone meter.
  - **Audio-only Review:** when a finished take contains `voice.wav` (or audio only, no video track), `RecordReviewStage` renders the audio waveform with its recorded marks overlaid and drives playback through the shared `.recordReview` tray transport ([UX-116](#ux-116--show-what-happens-while-recording-and-after-stop)), replacing the static `"This take has sound only"` placeholder (`RecordReview.swift:32-42`).
- **Code anchors:** `Sources/LuttyApp/Record/RecordStage.swift:162-175` (`countdown`), `Sources/LuttyApp/Record/RecordPanel.swift:217-221` (`RecordLevelMeter`), `Sources/LuttyApp/Record/RecordReview.swift:27-44` (`RecordReviewStage` audio-only fallback), `Sources/LuttyCore/Record/RecordMonitorPolicy.swift`, `Sources/LuttyCore/Record/RecordLiveCaptureCoordinator.swift`.
- **CLI, Automation & undo implications:** Monitoring and Review playback are view-only (not undoable or recorded by Automation). `record run` JSON progress may optionally expose `peakDBFS` and `clipped` for headless soak verification.
- **Acceptance checks:**
  - During the 3-2-1 countdown, the preview never flashes black (live feed once Capture Source Hub lands; frozen last frame with `"Starting…"` before then).
  - Exceeding 0 dBFS lights the clip latch with the timestamp tooltip and stays lit until clicked; enabling System audio displays the `Mac audio` meter.
  - Opening Review for a microphone-only take shows a playable waveform with marks and working Play/Pause/scrub in `WorkspaceTray`.

### Stages & dependencies (UX overhaul)

Build after [plan 65](65-ux-foundations-UI-NEXT.md) Stages 1–2, 4–8 and [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (split trays and info area), with [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) (left/right bias and menu bar) landed first:

1. **Slice R1 — Quick wins (S effort, unblocks first-run Capture immediately):**
   - [UX-109](#ux-109--the-record-button-is-always-visible) (pinned readiness header with `● Record ⌘↩` and tappable blocking reason)
   - [UX-114](#ux-114--record-inspector-in-task-order) (task-ordered Capture inspector + `detail:` summaries on every header)
   - Copy/menu polish from [UX-112](#ux-112--stage-slots-show-empty-filled-and-blocked) (glossary renames `Content`/`Screen`/`Part`/`Frame`, Record canvas menu checkmarks & disabled reasons cross-referenced from [plan 68](68-unify-tab-UI-NEXT.md#ux-046--unify-headers-and-menus-show-current-values) part 2) and [UX-111](#ux-111--simple-capture-first-layout-studio-on-request) (drop leading layout numbers in favour of trailing `⌃⌥n`)
2. **Slice R2 — First-run permissions & Capture tray off-switch (critical/major):**
   - [UX-110](#ux-110--permissions-as-a-readiness-checklist) (clickable stage permission badges, readiness checklist, `Not yet allowed` vocabulary, Sources inline status, `?` privacy popover)
   - [UX-115](#ux-115--the-tray-follows-the-record-stage) (Plan 64 Stage 1 Capture slice: `TrayTransport.none`, clip audio pause, disabled Timeline toggle with reason, `.recordAttachments`, clean info-area identity)
3. **Slice R3 — Simple/Studio disclosure, slot actions, single undo & Review lifecycle:**
   - [UX-111](#ux-111--simple-capture-first-layout-studio-on-request) (Simple vs Studio with UXP-4 mode bar, source-matched default layout, separate-files note)
   - [UX-112](#ux-112--stage-slots-show-empty-filled-and-blocked) (in-place empty-slot action buttons, filled captions, Simple vs Studio gesture grammar)
   - [UX-113](#ux-113--layout-controls-in-one-place-with-one-undo) (remove duplicates and Styles `Target` picker, unify `LayoutUndoSnapshot` into `HistoryDocument.recordCapture`)
   - [UX-116](#ux-116--show-what-happens-while-recording-and-after-stop) ("While recording" cue preview, top-precedence recording status, Review heading, `.recordReview` tray transport, post-Review focus return)
4. **Slice R4 — Capture source & monitoring polish:**
   - [UX-290](#ux-290--capture-sources-the-system-screen-picker-first-microphone-channels-hdr-as-a-choice) (Screen menu hierarchy, multi-channel mic selector & stereo meter, HDR camera choice + CLI flags)
   - [UX-291](#ux-291--monitoring-you-can-trust-live-through-the-countdown-honest-meters-audio-only-review) (countdown continuity, meter ballistics/peak-hold/clip-latch/Mac audio meter, audio-only waveform Review)
5. **Slice R5 — Composite selector integration, round trips, reviewed suggestions & direct focus drawing:**
   - [UX-246](#ux-246--composite-sources-come-from-the-media-selector-with-roles-shown) (`.compositeSources`, anchored role menu, full-word role badges, `Library | Takes`, drag-to-slot, retire 204 pt `sourcesBin`; coordinates with Plan 64 Stage 2 and [plan 62](62-visual-nle-timeline-UI-NEXT.md) Stage 4)
   - [UX-247](#ux-247--round-trips-between-composite-and-the-editors-fix-in-editor-and-back-to-composite) (`Fix in Editor…`, UXP-4 `Back to Composite` return pill, `Compose Selected (n)…`, palette actions)
   - [UX-248](#ux-248--composite-suggestions-are-reviewed-not-applied-roles-sync-and-suggest-scenes) (reviewed roles, honest sync + waveform drag, dashed `Suggest Scenes` review bar; lands with [plan 80](80-composite-NEXT.md) Stages 2 & 5)
   - [UX-249](#ux-249--draw-the-focus-region-on-the-source-not-only-from-presets) (direct focus-region drawing mode with UXP-4 bar and 1.5× softness readout; coordinates with [plan 80](80-composite-NEXT.md) & [plan 81](81-composite-single-recording-NEXT.md))

### Invariants

- **Look and feel unchanged:** keep the existing dark theme, typography, iconography, disclosure chrome, and inspector-and-rail layout.
- **Preview = export parity:** Capture, Composite, and Stream previews render the same composition pixels as `composite frame` / `composite run` and Stream output.
- **No chrome in output:** mode bars (Layout Studio, Focus Region, `Back to Composite`), safe-area guides, selection handles, empty-slot action buttons, and permission badges **never** render into recorded files, exports, Save Frame, or Stream output.
- **Ownership boundary:** leave `Package.swift`, `Sources/LuttyCore/Unify/`, and `Sources/LuttyApp/Unify*` untouched.

### Extended verification (UX overhaul)

#### Headless tests
- Extend `Tests/LuttyCoreTests/PreviewLayoutTests.swift` and `WorkspaceNavigationReducerTests.swift` for every Record subtab/phase (`capture`, `capture-review`, `composite`, `stream`), `TrayTransport`, `TraySelectorRole`, `keepsPlayback`, and `historyDocument` (`.recordCapture`, `.composite`).
- Add unit tests for `RecordPlan` / `RecordWorkspace` readiness consequence strings, single-vs-multi-channel mic selection, per-device HDR persistence, `.notDetermined` unified label, and `HistoryDocument.recordCapture` undo coalescing.
- CLI & parity: `python3 Scripts/test_section_inventory.py --self-test` (`0 problems`), `LUTTY_PARITY_STRICT=1 Scripts/test_cli.py`, covering `view layout --page record --record-section … --record-phase …`, `record attach`, `composite sources add-selection`, `record run --mic-channels … --hdr …`, `record devices`, and `composite scene set --focus-region`.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (`.build/ui-capture/tour-0.10.0/shots/video-record*.png`, `crops/video-record--tray.png`, `ax/video-record*.txt`) and after, adding `crops/*--inspector.png` for every Record state and capturing the states missing from `tour-0.10.0` (TRIAGE §8.3):
- `video-record` (Simple mode default, first-run ungranted permissions with readiness checklist, clickable stage badges, no clip tray, collapsed headers with `detail:`);
- `video-record--studio` (Studio mode with UXP-4 mode bar, part selected with resize handles and snap guides, Safe margins, text/image part selected, Save Layout / Save Style prompts, rendered right-click menu);
- `video-record--live-sources` (camera + mic allowed and live with active meters, screen target chosen with live preview, `Choose Screen…` picker result);
- `video-record--permissions-denied` (Denied/Restricted chips, `Restart Lutty to Apply` banner, `.preparing` state);
- `video-record--countdown`, `--recording` (in-window stage, pinned Stop/Mark header, floating strip, menu-bar item), `--finalising`, `--fault`, `--review` (camera+screen+marks, audio-only waveform Review, Discard dialog, unfinished-take recovery);
- `video-record--composite` (default + expanded, `.compositeSources` badges, `Library | Takes`, `Back to Composite` pill, `Suggest Scenes` dashed blocks, Focus Region drawing mode);
- `video-record--stream` (Off Air and On Air, default + expanded);
- `video-record--storage-attachments` (low-disk warn/stop, missing save volume, filled Background/Content captions).

#### End-to-end workflow targets ([plan 65](65-ux-foundations-UI-NEXT.md) UX-206)
Walk and record step counts (clicks, key presses, tab switches, waits) against Plan 65's targets before closing Plan 64:
1. **Record a talk** (open Record → grant/confirm camera & mic → pick layout → Record → Mark → Stop → Review → Continue in Composite).
2. **Tidy a meeting recording** (select recording → Open in Composite (Regions…) → adjust region / clean-up preset → export).
3. **Present live** (Record › Stream → confirm sources/layout → Go On Air → switch layouts → Off Air).

#### Live GUI checklist (hands-on — TRIAGE §8.4)
Every check below requires a person on real macOS hardware and must pass before Plan 64 is marked complete:

- **Tray, selector & round trips (Plan 64):**
  - [ ] Switch `Media` ↔ `Styles` ↔ `Record › Capture` ↔ `Review` ↔ `Composite` ↔ `Stream` with a clip loaded and playing: zero duplicate transports or timelines, hidden clip audio pauses automatically, and the preview tray's `Timeline` and `Media` toggles act on the visible region cleanly.
  - [ ] Drag `MediaSelector` tiles onto `CompositeStage` and `Capture` layout slots; verify full-word role badges appear immediately; click an unadded tile on Composite and confirm the anchored `Suggested` role menu appears without silent add; jump to `Styles` via `Fix in Editor…`, tweak exposure, click `Back to Composite` (and test `⌘[`), and confirm updated frames render live.
  - [ ] Record opens with an existing saved Composite project without crashing.
- **Permissions & Capture sources (Plans 82 / 89 / UX-110 / UX-290 / UX-291):**
  - [ ] Permissions on an ad-hoc build: `Allow…` (from stage badge and readiness checklist), `Open Settings`, `Restart Lutty to Apply`; unified `Not yet allowed` label across Camera, Microphone, and Screen; `Choose Screen…` flow with Lutty windows excluded; Screen menu shows `Choose Screen…`, up to 3 Recent, and `All Screens and Windows ▸` once granted.
  - [ ] Sources alone and together (display, window, app, picker): Lutty windows, the floating strip, and the menu-bar item are absent from the recording; live screen preview renders; camera hand-off has no `"in use"` error; camera-slot messages display accurately.
  - [ ] Multi-channel audio interface reveals `Channels` (`Mono — Mix` / `Input 1` / `Input 2` / `Stereo` with 2-bar meter); single-input mic hides `Channels`; HDR camera shows `HDR (HLG)` defaulting to `Off` and persists per device.
  - [ ] Mic meter moves before recording with smooth ballistics, 1.5 s peak-hold tick, and clickable red clip latch (with timestamp tooltip), stops when leaving Capture; `Mac audio` meter appears when System audio is enabled.
  - [ ] Preview pauses when inactive or covered, keeps running across `⌘Tab` while Lutty is visible, and respects `Pause Live Preview` from the readiness header.
- **Countdown, recording, faults & Review (Plans 82 / 89 / UX-116 / UX-291):**
  - [ ] Countdown: preview stays live (or freezes last frame under `"Starting…"`) with no black flash; `Esc` and `Cancel` restore live preview; `⌘↩`, `⌃1–⌃3`, and VoiceOver work cleanly.
  - [ ] Floating strip clicks without activating Lutty, supports Full Keyboard Access and VoiceOver, and resizes cleanly; menu-bar `Mark`, `Stop`, and `Show Lutty` work while another app is frontmost.
  - [ ] Device loss mid-take, low-disk warning and stop, unplugged `Save To` volume blocking Record (with tappable link in readiness header), quit while recording or finalising, attachments and marks in Review, audio-only `voice.wav` waveform Review, and `Discard Take…` to the Bin with focus returning to the readiness header.
- **Layout Studio (Plan 89 / UX-111 / UX-112 / UX-113):**
  - [ ] Simple vs Studio toggle (`Customise Layout…` → UXP-4 mode bar → `Done` / `Esc`); drag with `⌘` snap bypass, 8-point resize with modifiers, image drop, canonical right-click menu with checkmarks and disabled reasons, `Tab` / arrow / `⌘D` / `⌫` without stealing focus, borders (`Frame`), text overlays, `Save Layout As…`, `Apply to All Scenes`, unified Undo/Redo matching the preview tray and History popover, and pixel parity with `composite frame`.
- **Composite, Regions & Stream (Plans 80 / 81 / 83 / UX-248 / UX-249):**
  - [ ] Composite: Route A multi-source playback, layout keys `1–5`, scene cuts, ducking, title cards (`⌘T`), pixel parity with `composite frame` / `composite run`; global `⌃⌥` cues with another app frontmost, Mission Control conflicts and failed-hotkey banner, Global Recording Cues editor; `Continue in Composite` and `Quick Export…`; shortcut scoping.
  - [ ] Composite suggestions & focus region: `Suggested` roles Accept/Accept All, audio sync success and no-shared-sound refusal + waveform drag nudge, `Suggest Scenes` dashed blocks + Accept All single undo, direct Focus Region rectangle drawing with 1.5× softness readout.
  - [ ] Regions (Plan 81): `composite_regions.py` on real Zoom, Teams, Meet, and OBS recordings; `New from One Recording…`, `Open in Composite`, drawing and resizing, `Apply To`, `Presenter`, `Use These Regions` on 16:9 and portrait; `Tidy`, `Presenter`, `Screen only`, and `Talking head` presets; 1.5× warnings; stretch markers; `Hide Others` Blur/Cover parity.
  - [ ] Stream (Plan 83 — record results in [plan 83](83-stream-NEXT.md)): meeting-app matrix (Zoom, Teams, Meet in Chrome and Safari, Slack) picking `"Lutty Stream"`, received size and frame rate, text readability on a second machine, audio routing, overlays, size change On Air, display arrangement, pointer guard, clamshell, sleep/wake, and quit while On Air.
- **Accessibility & narrow widths:**
  - [ ] Keyboard focus order and VoiceOver rotor walk through `readiness header → permission checklist → Sources → Save To → Layout → Record` at both standard and narrow window widths, and in both Near Black and Graphite themes.
