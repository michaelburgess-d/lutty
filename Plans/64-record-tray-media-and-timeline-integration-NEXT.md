# Record, Composite & Stream: Shared Tray, Media Selector & Timeline Integration

> **Goal.** Make the **Record** tab (`Capture`, `Composite`, `Stream`) and the shared lower-left tray (**Transport**, **Timeline lanes**, **Media Selector**, **Status Tray**, and keyboard shortcuts) behave as one cohesive workspace, eliminating duplicate timelines/transports, silent off-screen media mutations, and dead or misrouted controls.

> **Owner decision (5 December 2026).** Queue this plan into `-NEXT` so `Capture`, `Composite` (including Plan 81 Single-Recording Regions), and `Stream` integrate directly with `MediaSelector`, `WorkspaceTray`, `PreviewLayout`, `ShortcutContext`, and the future shared Visual NLE Timeline ([plan 62](62-visual-nle-timeline-NEXT.md)).

> **Status (6 December 2026 — Workstream 3E, `ws3/e-record-tray-timeline`):** Stages 1–4 implemented, independently `xhigh`-reviewed (all 19 findings + 7 test gaps resolved), and verified headlessly (see `OPEN_ISSUES.md` for measured verification results and open live GUI checks). Design note: `WorkspaceSurface.historyDocument(page: "record", recordSection: .stream, recordPhase: .idle)` routes to `.recordCapture` (and `.edits` when non-idle) so attachment and layout edits made via `MediaSelector` or `StreamStage` drops undo/redo directly with `⌘Z`/`⇧⌘Z` against the shared `RecordWorkspace` undo stack.

## 1. Current Disconnects (Codebase Audit)

Per [plan 56](56-one-preview-area-and-custom-layout.md) and [plan 57](57-sections-reset-and-layout-fixes-NEXT.md), every rail tab renders its primary content above the single shared `WorkspaceTray` (`Sources/LuttyApp/WorkspaceTray.swift`) inside the left column. On `Record`, however, `WorkspaceSurface` and `PreviewLayout` still treat `record` identically to a still/video editing tab (`WorkspaceSurface.init(page: "record") -> .stage`), causing five structural mismatches:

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
4. **Preserve Plan 56 / Plan 57 invariance.** `MediaSelector` keeps its exact bottom position, edge size toggles (`Strip | Rows | Grid`), filter state, and Status Tray (`Reset`, `History`, `Jobs`, `Timeline`, `Media`) across all tab switches.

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

1. **`.compositeSources` (`Record › Composite`)**
   - **Smart Click Behavior:**
     - If `url` is **not yet in** `composite.project.sources`: clicking the tile adds it with smart role inference (video → `.screen` if none else `.camera`; still image → `.background` if none else `.slides`; audio-only → `.audio`) and focuses it (`composite.selectedSourceID`), or if the user holds `⌥` / clicks the tile's `+ Role` badge, opens the role menu immediately.
     - If `url` **is already in** `composite.project.sources`: clicking selects that source in `Composite` (`composite.selectedSourceID`, scrolling/highlighting its timeline track and slot in the inspector and scrolling `MediaSelector` when clicked in Reverse).
     - `⌘`-click (or clicking the active role/check pill) toggles membership or opens a quick `Change Role / Remove` menu rather than silently mutating `workspace.selection`.
   - **Visual Badges & Feedback:**
     - Accent border when `url` is an active source in `composite.project.sources`.
     - Compact top-left pill badge showing assigned role (`Cam`, `Screen`, `Slides`, `BG`, `Audio`, or `Region` for Plan 81 single-recording virtual regions).
     - If `url` is a session take directory or recorded stream inside `Record`'s session folder, show a subtle `Take` indicator.
   - **Drag-and-Drop & Slot Drop Targets:**
     - Every `MediaSelector` tile exposes `.onDrag` vending its `NSItemProvider(object: url as NSURL)`.
     - `RecordLayoutEditorCanvas` / `CompositeStage` highlight individual slot outlines on hover (`RecordLayoutSlot`) so dropping a file onto a **Screen**, **Camera**, **Background**, or **Overlay** slot both adds the source with that matching role/assignment and updates the active scene immediately (undoable in `HistoryDocument.composite`).
   - **Context Menu Additions (`.compositeSources`):**
     - `Add to Composite as ▸` (`Camera`, `Screen`, `Slides`, `Background`, `Audio`, `Overlay`)
     - `Assign to Selected Layout Slot` (when a slot is selected on canvas)
     - `Open as Single-Recording Composite (Regions…)` (Plan 81 integration when `url` is a video)
     - `Remove from Composite` (when present)
     - `Grade / Trim Source in Editor…` (see Section C)
   - **Grid Header (`MediaSelector.gridHeader`):**
     - Summary reads `"<N> shown · <M> in Composite"` (matching Unify's `"<N> shown · <K> in the video"`).
     - Add an `In Composite` filter chip and an `Add Selected` button (for adding any `batchSelection` brought over from `Media`/`Batch`) plus `Open Regions…` when one video is selected.
   - **Retire Redundant Permanent Left Sidebar (`CompositeStage.sourcesBin`):**
     - Remove the `204 pt` permanent left `sourcesBin` column in `CompositeStage` once `MediaSelector` (`.compositeSources`) + `CompositeSourcesSection` (`Inspector › Sources`, `record.composite.sources`) cover adding, browsing, role-switching, offsets, gain, mute/solo, and removal — reclaiming `204 pt` of horizontal canvas width for the Studio preview!

2. **`.recordAttachments` (`Record › Capture` & `Record › Stream`)**
   - **Clear Non-Silent Click Behavior:**
     - Clicking a library thumbnail in `Capture` or `Stream` **never** silently mutates off-screen `workspace.selection`.
     - If the user has an attachment target armed (e.g., clicked `Pick from Media…` beside `Background` or `Content` in `Inspector › Attachments`) or drops a tile onto a slot in `RecordLayoutPreview`, assign immediately with visual slot highlight (undoable in `HistoryDocument.recordCapture`).
     - Otherwise, clicking a tile opens a lightweight inline slot-assignment popover anchored to the tile: `Set as Background`, `Set as Content`, `Add as Image Overlay` (Plan 89 part), `Open Take in Review` (if it's a recorded take), or `Open in Composite`.
   - **Visual Badges:**
     - Tiles currently bound in `Capture` / `Stream` display crisp role badges (`BG`, `Content`, `Overlay`, or `Take`).
   - **Session Takes Scope in `MediaSelector`:**
     - Add a lightweight segmented scope chip inside the selector header/popover when `Record` is active (`Library | Takes`), or surface current-session takes alongside library files, so newly finished takes (`Camera`, `Screen`, `Audio`, `Take`) can be browsed, dragged into `Composite`, or reopened in `Review` without leaving `Lutty`.

### C. Bidirectional Selection & Cross-Tab Round-Trip Workflows
- **Composite → `MediaSelector` sync:** Selecting a source in `Composite` (`Inspector › Sources` or clicking a slot on canvas) highlights and auto-scrolls to the matching tile in `MediaSelector` (when visible).
- **`Media` / `Batch` → `Composite` handoff:**
  - When 2 or more files are selected in `Media`/`Batch`, add a context/action affordance **"Compose Selected in Record › Composite…"** that switches to `.record` (`.composite`), imports the selection into `composite.project.sources`, infers initial roles, and fits the best starter template.
  - When 1 video is selected, **"Open in Composite (Regions…)"** remains synced with Plan 81.
- **Composite → Grade / Trim Source → Back to Composite:**
  - Because Lutty intentionally keeps per-file color/audio/retouch/speed/trim editing in `Styles` / `Picture` / `Audio`, choosing **Grade / Trim Source…** on any Composite source sets `workspace.selection = sourceURL`, opens `Styles` or `Picture`, and shows a compact dismissible return pill (`"← Back to Composite"`) in the status/controls row so the user can bounce straight back after tweaking exposure or trim handles.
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
  - Ensure `CompositeTimeline` slots cleanly behind [plan 62](62-visual-nle-timeline-NEXT.md)'s unified `NLETimelineModel` when Plan 62 lands.
- **Stage 4 — CLI Parity, Strict Check & End-to-End Verification:**
  - Update `Sources/LuttyCLI` (`view layout`, `composite sources add-selection`, `record attach`), `Tests/Resources/cli-parity.json`, `Scripts/test_cli.py`, and docs (`CLI.md`, `DESIGN.md`).
  - Verify `python3 Scripts/test_section_inventory.py --self-test` (`0 problems`), `Scripts/build.sh all`, `Scripts/test.sh fast`, `Scripts/test.sh media`, and `LUTTY_PARITY_STRICT=1 Scripts/test_cli.py`.

## 5. Verification Checklist

- **Headless:**
  - `PreviewLayout` / `WorkspaceSurface` tests verify `.record` (`capture`, `capture-review`, `composite`, `stream`) transport, timeline height, and `TraySelectorRole` transitions across all window sizes.
  - Strict `cli_parity` (`0` mismatches) and new `Scripts/test_cli.py` cases for `view layout` on Record subtabs, `composite sources add-selection`, and `record attach`.
- **Live GUI (at merge / Plan 97):**
  - Switch between `Media`, `Styles`, `Record › Capture`, `Record › Capture › Review`, `Record › Composite`, and `Record › Stream` while a clip is loaded: confirm zero duplicate timelines/transports, hidden clip audio pauses automatically, and the Status Tray `Timeline` & `Media` buttons control the visible region cleanly.
  - Drag thumbnails from `MediaSelector` onto `CompositeStage` and `Capture` layout slots, verify role badges appear on tiles immediately, jump to `Styles` via `Grade / Trim Source…`, tweak exposure, click `← Back to Composite`, and confirm updated frames render live.
