# Visual NLE Timeline (Shared Component and Unify Integration)

Build a richer, shared **Visual NLE Timeline** component capable of rendering clips, cuts, filmstrip thumbnails, transitions, applied effect badges, overlays, retimes, and multi-track audio envelopes across every timeline-aware tab — and wire it into **Unify** so Unify displays its segments, transitions, title cards, applied effects, and audio curves on an interactive NLE timeline.

Owner request, 5 December 2026. Coordinates with [plan 30](30-shot-detection-and-per-shot-grading.md), [plan 32](32-transitions-LATER.md), [plan 42](42-speed-changes-NEXT.md), [plan 54](54-moments-NEXT.md), [plan 61](61-keyframes-LATER.md), [plan 70](70-unify-auto-edit-and-parts.md), [plan 71](71-unify-storyboard-tweaks.md), [plan 72](72-unify-comic-split-screen-NEXT.md), [plan 80](80-composite-NEXT.md), [TimelineEditor.swift](../Sources/LuttyApp/TimelineEditor.swift), [AudioTimeline.swift](../Sources/LuttyApp/AudioTimeline.swift), [MomentsLane.swift](../Sources/LuttyApp/MomentsLane.swift) and [UnifyBrowser.swift](../Sources/LuttyApp/UnifyBrowser.swift).

> **Status (`-UI-NEXT`, Workstream 3C — 5 Dec 2026):** **Stages 1–2 implemented and verified headlessly on `ws3/c-nle-timeline`** (`NLETimelineModel`, `SingleClipNLEAdapter` + Plan 14 `retouchOperations` support, `NLETimelineGeometry`, `NLETimelineView`, `NLEFilmstripCache`, `NLETimelineViewState`, `WorkspaceNLETimeline`, compact single-clip tray integration in `WorkspaceTray`/`TimelineEditor`/`AudioTimeline`/`MomentsLane`, `timeline inspect` CLI + strict parity, and `NLETimelineTests`; open live GUI checks tracked in [OPEN_ISSUES.md](../OPEN_ISSUES.md#workstream-3c-visual-nle-timeline-plan-62-stages-12)). Stage 3 (Unify wiring) remains owned by the separate Unify thread; Stage 4 (Composite wiring) waits for [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) / Workstream D2 Milestone 3.
> **UX overhaul (`-UI-NEXT`, appended below):** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026. Extends this plan with UX-080–UX-091, UX-243 and UX-283 (taking the timeline UI slices of plans 30, 42 and 54). Depends on [plan 65](65-ux-foundations-UI-NEXT.md) (stages 1, 3, 5, 6 and 7) and [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md). Applies O-2 and O-8 as settled.

> **Ownership note (`AGENTS.md`):** The Unify engine and tab (`Sources/LuttyCore/Unify/`, `UnifyBrowser.swift`, `UnifyPanel.swift`, `UnifyWorkspace.swift`) are owned by the Unify thread (`UNIFY-RESUME.md`). The shared NLE data model (`Sources/LuttyCore/Timeline/`) and shared SwiftUI NLE component (`Sources/LuttyApp/Timeline/`) live in shared modules, while Stage 3 (Unify adapter & wiring) is coordinated and landed with the Unify thread.

## Why

Today Lutty’s editing timeline is split across thin single-purpose strips (`MomentsLane`, `TimelineEditor`, `AudioTimeline`) that show basic blocks and waveforms, while **Unify** shows only a flat tile storyboard (`UnifyStoryboard` in `UnifyBrowser.swift:41`) where transitions, applied styles/effects, pan-and-zoom framing, chapter durations, and audio ducking are reduced to tiny 1-line captions. Making one visual NLE timeline component — and bringing it into **Unify**, per-clip editing, and **Record › Composite** — lets users see the whole edit at a glance and interact directly with cuts, transitions, and effects wherever a tab needs a timeline.

---

## Experience

### Where it lives

- **Unify (`UnifyBrowser.swift`):** Adds a compact **Storyboard | Timeline** (and split **Both**) switcher in Unify’s toolbar alongside selection summary and playback controls. In **Timeline** (or **Both**), `NLETimelineView` sits directly beneath `UnifyPreview`, scaled accurately in time across the full reel.
- **Single-clip tabs (`Media`, `Styles`, `Picture`, `Audio`, `Text`):** Upgrades the tray’s timeline lanes (`WorkspaceTray.swift` / `TimelineEditor.swift` / `AudioTimeline.swift` / `MomentsLane.swift`) to use `NLETimelineView`’s rich lane renderers while preserving existing shortcuts, Rational Playhead behavior, and [plan 56](56-one-preview-area-and-custom-layout.md)/[plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) layout geometry.
- **Record › Composite (`CompositeTimeline.swift`):** Reuses the same `NLETimelineView` tracks for Composite scenes, layout switches, focus regions, and synced multi-source audio waveforms.

### Visual anatomy

```text
+---------------------------------------------------------------------------------------------+
| [- Zoom +] [Fit] [Snapping]              00:14.12 / 01:02.00                  [Inspector]   |
|---------------------------------------------------------------------------------------------|
| Ruler    | 00:00       00:05       00:10   |   00:15       00:20       00:25       00:30    |
| Moments  |        ★ Hook               ● Peak                     ★ Quote                   |
| Text     |   [ "Day 1: Tokyo" ]                        [ Lower Third: Cafe ]                |
| Video    | [img|img|img  Style·Stab]><[img|img  Auto·1.5x]◇[TitleCard]><[img|img  Match·LUT]|
|          |   ^ clip thumbnails      ^ Crossfade 0.6s      ^ Dip 0.5s    ^ applied effects   |
| Clip Aud | ▁▂▄▆▅▃▂▁▂▃▅▆▄▂▁          ▁▃▅▇▅▃▁▂▃▂▁                         ▁▂▃▅▃▂▁▂▁▁        |
| Music    | ▃▃▃▁▁▁▁▁▁▁▁▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▁▁▁▁▁▁▁▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▁▁▁▁▁▁▁▁▃▃▃▃▃▃▃▃▃   |
+---------------------------------------------------------------------------------------------+
                                             ▲ playhead
```

Key visual capabilities (configurable per tab via `NLETimelineCapabilities`):

1. **Zoomable time ruler & precision scrubbing:** Horizontal zoom slider / pinch-to-zoom / `Fit to View`, tick marks adapting cleanly from 1-frame to 10-second intervals, sticky clip headers when zoomed in, magnetic snapping toggle (cuts, moments, beat markers, playhead).
2. **Proportional Video / Segment Lane with Filmstrip Thumbnails & Trim Handles:**
   - Each clip, shot, or Unify segment renders at true edited duration (`width = duration × pixelsPerSecond`) with tiled filmstrip thumbnails (or blurred still / chapter-card preview), title/filename, duration pill, and lock/accent state.
   - Hovering an edge highlights trim handles; Unify’s Storyboard Tweaks (Plan 71) and per-clip splits surface directly on the bars. *(Extended by [`UX-080`](#ux-080--trim-by-dragging-edges-and-cuts) to enable `canTrim: true`, edge/join trimming and Remove Cut for `.singleClipVideo`, and by O-2 / [`UX-083`](#ux-083--one-name-and-unique-numbering-for-timeline-pieces) to standardise the user-facing noun to **Shot**, with **Freeze** as its own unnumbered kind.)*
3. **Interactive Transitions at Joins (`><`, `◇`):**
   - Adjacent segments/cuts render an unmistakable visual transition bowtie/bridge spanning the overlap or dip window (`Cut`, `Crossfade`, `Dip to Black`, `Dissolve`, `Slide`/`Wipe`, `Beat Cut`), labelled with transition type icon and exact duration (e.g., `0.5s`).
   - Clicking a transition badge opens its editor (kind, duration, curve) in the inspector or quick popover; dragging its handle adjusts duration interactively with undo.
4. **Visible Applied Effects Strip / Badges on Every Clip:**
   > **Revised by the v0.10.0 UX overhaul (settled decision O-8 — [`UX-084`](#ux-084--effect-badges-show-differences-not-repeats)):** For single-clip editing, file-wide effects now appear **once at the lane head** (top-first, matching Style Layers), and per-shot badges show **only per-shot differences** (time first, never overflowed, no bare `STY`/`ADJ`/`MSK` codes). Unify and Composite keep per-segment effect strips.
   - Every clip/segment displays compact, scannable effect pills along its bottom edge showing what is active on that item/shot/segment (skipping inactive defaults so only real edits appear):
     - **Colour / Style:** Look/LUT name or style layer badge (swatch colour + name), Auto/Match indicator.
     - **Motion / Framing:** Pan & Zoom / Ken Burns arrow, Stabilisation badge, Smart Mask / Depth Effects badge, Crop / Auto Frame badge, Retouch count badge.
     - **Time:** Retime / Speed badge (`0.5×`, `2.0×`, `Freeze`, speed-ramp sparkline).
     - **Audio:** Voice Isolation / Denoise / Match Audio / Loudness / Ducking pill.
     - **Unify Comparison:** Before/After split badge.
   - Clicking any effect badge selects that segment and scrolls/opens the owning inspector section (or toggles bypass on `⌥`-click).
5. **Conditional Multi-Lane Visibility:** Each tab only asks for lanes it has:
   - Single-clip editor with simple trim hides empty Unify music lanes unless audio/moments/text overlays/keyframes exist.
   - Unify displays all populated lanes cleanly: Ruler, Beat/Tempo ticks (if beat-synced), Text / Title Cards, Video Segments + Transitions + Effect Badges, Clip Audio + Ducking, and Soundtrack / Music lane.
   - Narrow/compact height mode collapses lane heights gracefully so `WorkspaceTray` layout constraints remain fast and uncluttered.

---

## Design

### Pure Core Timeline Projection (`Sources/LuttyCore/Timeline/NLETimelineModel.swift`)

Decouple visual rendering completely from tab-specific internals by projecting any tab’s state into an immutable value snapshot `NLETimelineSnapshot`:

- **`NLETimelineSnapshot`**: `totalDuration`, `playheadTime`, `frameRate`, `beatGrid: [Double]?`, `lanes: [NLELane]`, `capabilities: NLETimelineCapabilities`.
- **`NLELane`** (`moments`, `overlays`, `video`, `audio`, `music`, `keyframes`, `scenes`): `id`, `title`, `heightClass`, `items: [NLETimelineItem]`, `joins: [NLETransitionItem]`.
- **`NLEVideoItem`**: `id`, `title`, `sourceURL`, `timeRange` (edited start..end), `sourceTimeRange`, `kind` (`.clip`, `.still`, `.chapterCard`, `.scene`), `thumbnailRequest`, `effects: [NLEEffectBadge]`, `speedSummary: NLESpeedSummary?`, `isSelected`, `isLocked`, `hasWarning`.
- **`NLEEffectBadge`**: `id`, `category` (`.style`, `.colour`, `.retouch`, `.mask`, `.depth`, `.framing`, `.stabilise`, `.retime`, `.audio`, `.motion`, `.transition`), `label`, `shortCode`, `detail`, `targetInspectorSection: String`, `isActive`, `isBypassed`.
- **`NLETransitionItem`**: `id`, `afterItemID`, `beforeItemID`, `joinTime`, `duration`, `kindTitle`, `icon`, `isEditable`.
- **`NLEOverlayItem`**: `id`, `title`, `timeRange`, `category` (`.textOverlay`, `.moment`, `.beat`, `.chapterCard`).
- **`NLEAudioItem`**: `id`, `title`, `timeRange`, `waveformSamples`, `gainEnvelope: [(Double, Double)]`, `fadeIn`, `fadeOut`, `ducked`, `effects: [NLEEffectBadge]`.
- **Action delegate protocol (`NLETimelineInteraction`):** Typed intent callbacks (`selectItem(id)`, `selectTransition(id)`, `selectEffectBadge(itemID, badge)`, `scrub(to:)`, `trimEdge(id, edge, delta)`, `resizeTransition(id, duration)`, `reorderItem(from, to)`, `splitAtPlayhead()`) routed to `Workspace`, `UnifyWorkspace`, or `RecordWorkspace` so Undo, Automation recording, and state ownership stay strictly with the owning workspace.

### Adapters

1. **`GradeTimelineAdapter` (`LuttyCore` + `LuttyApp`)**: Projects single-clip `Grade` (`look`, `technicalLook`, `picture`, `shotPictureOverrides`, `shotGrades`, `stabilisation`, `retouch`, `layerStyles`, `depth`, `audio`, `timelineEdits`, `textOverlays`, `moments`, `timelineTransitions` when Plan 32 lands) into `NLETimelineSnapshot`. Completely pure & unit-testable.
2. **`UnifyTimelineAdapter` (coordinated with Unify thread)**: Pure mapper from `UnifyPlan` + `UnifyOptions` into `NLETimelineSnapshot` — exposes every segment (including 3-panel [Comic Split](72-unify-comic-split-screen-NEXT.md) triptych bars and middle-expand transitions), chapter/title card, transition between adjacent segments, Ken Burns/pan-zoom effect, style/look override, comparison mode, and music soundtrack duck curve. Zero changes needed to Unify’s render engine to display accurately!
3. **`CompositeTimelineAdapter` (Plan 80 Stage 3+)**: Maps `CompositePlan` scenes, layout transitions, focus-region zoom envelopes, and synced audio tracks.

---

## Implementation

### New files

- `Sources/LuttyCore/Timeline/NLETimelineModel.swift` — `NLETimelineSnapshot`, `NLELane`, `NLEVideoItem`, `NLETransitionItem`, `NLEEffectBadge`, `NLEOverlayItem`, `NLEAudioItem`, `NLETimelineCapabilities`, and `GradeTimelineAdapter`.
- `Sources/LuttyApp/Timeline/NLETimelineView.swift` — Zoomable multi-lane Canvas + SwiftUI overlay NLE component (`NLETimelineRuler`, `NLEVideoLaneView`, `NLETransitionJoinView`, `NLEEffectBadgeStrip`, `NLEAudioLaneView`, shared hover/selection/drag state).
- `Sources/LuttyApp/Timeline/NLETimelineAdapters.swift` — `Workspace` binding adapter (plus Composite adapter hook).

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/TimelineEditor.swift`, `AudioTimeline.swift`, `MomentsLane.swift`, `WorkspaceTray.swift` | Adopt shared `NLETimelineView` / shared effect badge & transition join subviews while keeping keyboard & split/retime shortcuts working. |
| `Sources/LuttyApp/UnifyBrowser.swift`, `UnifyPanel.swift`, `UnifyWorkspace.swift` *(with Unify thread)* | Add **Storyboard \| Timeline \| Both** view toggle, wire `UnifyTimelineAdapter` from `UnifyPlan`, route click/trim/transition clicks to `UnifyWorkspace` undoable actions. |
| `Sources/LuttyCLI/Contract.swift` *(plus Unify CLI with Unify thread)* | Add `timeline inspect` (and `unify timeline inspect` with Unify thread) returning deterministic JSON of lanes, items, transitions, and effect badges. |

---

## CLI contract

```sh
lutty-cli --workspace "$session" timeline inspect
lutty-cli --workspace "$session" unify timeline inspect INPUTS... --options-file OPTIONS.json
```

Outputs `version`, `totalDuration`, `lanes`, `segments`, `transitions`, and active `effects` per item so tests and agents verify visual timeline contents deterministically without GUI inspection.

---

## Verification

- **Unit tests (`NLETimelineModelTests`, `.timeLimit`):**
  - Single-clip `GradeTimelineAdapter`: clip with a Style LUT, Retime (`2.0×`), Stabilisation, Smart Mask, 1 Retouch spot, and 1 Text overlay projects exact effect badges (with target inspector sections), non-overlapping time ranges, and hides inactive badges.
  - `UnifyTimelineAdapter`: 3-segment reel + 1 Title Card + 2 Crossfade/Dip transitions + Soundtrack ducking projects exact join times, transition kinds/durations, effect badges, and beat markers.
  - Geometry math tests: `pixelsPerSecond` zoom, pixel snapping on non-Retina/Retina scales, hit-testing transitions vs trim handles vs badges.
- **UI & build verification:**
  - `Scripts/build.sh all` and `Scripts/test.sh fast` pass.
  - Scrolling/zooming a 60-segment timeline stays smooth (rendered via thumbnail cache + SwiftUI `Canvas` for waveforms/rulers/envelopes so per-frame view count stays bounded).
  - Verify `unify` & single-clip `ui screenshot` captures show legible transition bowties and effect badges at 1120×740 and 1440×900.

---

## Stages

1. **Core NLE snapshot model & adapter tests:** `NLETimelineModel.swift`, `GradeTimelineAdapter`, zoom/coordinate math, `timeline inspect` CLI, and unit tests.
2. **Shared `NLETimelineView` & Single-clip tray integration:** `NLETimelineView.swift` with zoomable ruler, thumbnails, transition join handles, effect badges (click-to-jump), and waveform/envelope lanes; integrate into `WorkspaceTray` / `TimelineEditor`.
3. **Unify NLE timeline integration *(coordinated with Unify thread)*:** Pure `UnifyPlan -> NLETimelineSnapshot` adapter, **Storyboard | Timeline** toggle in `UnifyBrowser.swift`, direct transition/effect inspection & editing wired to `UnifyWorkspace` Undo, and `unify timeline inspect` CLI.
4. **Composite adoption:** Wire Plan 80 `CompositePlan` scenes, layout-switch transitions, focus-region zoom bars, and synced audio tracks into `NLETimelineView`.

Size: **L**.

---

## Not in scope

- Arbitrary multi-track compositing (N+1 picture-in-picture video tracks with per-track alpha blending outside Composite layouts; Composite remains layout/scene-driven per Plans 80/89).
- Replacing Unify’s existing tile storyboard outright — Storyboard remains available alongside the new NLE Timeline view.

---

## Risks and open questions

1. **Coordinating Unify changes cleanly:** Per `AGENTS.md`, `Sources/LuttyCore/Unify/` and Unify tabs belong to the Unify thread. Design Stage 3’s adapter purely against `UnifyPlan` public outputs so Unify’s internal planner needs zero invasive refactoring.
2. **Visual density in a 340–420 pt tray height:** Putting ruler + moments + text + video + effects + 2 audio lanes in the bottom tray can squeeze heights on a 13-inch MacBook Air. Support compact collapsed lane heights and optional **Expand Timeline** / **Storyboard | Timeline** toggle in Unify so preview space stays comfortable.
3. **Single-clip transitions dependency:** Rich per-clip join transitions inside Stage 2 surface cuts immediately and light up full crossfade/dip controls cleanly once [plan 32](32-transitions-LATER.md) lands.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

### Why

Stages 1–2 gave the single-clip tray the visual anatomy of an NLE timeline, but the v0.10.0 review (`D-timeline.md`, `L-complex-state.md`, evidence under `.build/ui-capture/tour-0.10.0/`, especially [`crops/complex-video-timeline-edited--tray.png`](../.build/ui-capture/tour-0.10.0/crops/complex-video-timeline-edited--tray.png) and `crops/complex-video-timeline-zoomed--tray.png`) found that it does not yet behave like one:

1. **No trimming in the single-clip tray.** `NLETimelineCapabilities.singleClipVideo` sets `canTrim: false` (`NLETimelineModel.swift:90-95`) and `WorkspaceNLETimeline.swift:66` omits `onTrimEdge`, so `NLETrimHandleView` never appears and users cannot drag outer ends, roll an interior cut, or heal a misplaced cut — forcing a Split-then-Delete workaround.
2. **Destructive, non-standard gestures.** `WorkspaceTray.swift:309-326` binds double-click to `deleteTimelineSegment` and right-click to `splitTimeline(at:)` with zero on-screen signifier, violating macOS conventions and Lutty's own Moments lane.
3. **Unclear targeting and three names for one object.** Selection, playhead-section and "section at playhead" are mixed (`WorkspaceShortcuts.swift:529`), `SegmentSpeedPopover` never names which shot it edits (`shots/complex-video-timeline-segment-speed.png`), the UI mixes `Section`, `Segment` and `Shot`, and AX labels both the freeze and the following shot `"Shot 4"` (`ax/complex-video-timeline-edited.txt:52,56`).
4. **Effect-badge clutter hiding real differences.** In `crops/complex-video-timeline-edited--tray.png`, every shot repeats the file's global style/mask stack until Fit zoom collapses it to `STY STY ADJ MSK +2`, while per-shot facts (`Freeze`, speed, shot grade) disappear into `+4` overflow and two brushes both read `"Brush"` when zoomed.
5. **Confusing speed, freeze, Ripple, and ⋯ menu sprawl.** `Segment Speed` collides with preview `Playback speed`; the freeze insert confirmation tells users `"Undo to remove it"` instead of pointing to `FreezeFramePopover` and `Delete`; `Ripple` sits at the far right with no preview of whether Delete closes the gap or leaves a black hole; and the `Timeline Sections` `⋯` menu bundles ~25 items duplicating Moments, Save Frame and toolbar buttons.
6. **Shifting lanes, click-only text bars, micro navigation chrome, and unfinished Plan 30/62 polish.** Conditional Moments/Text lanes push the Video/Audio button rows down (`crops/complex-video-timeline-edited--tray.png`); overlapping text overlays overdraw on one 12 pt row and jump tabs on click; Zoom/Fit/Snap buttons are sub-16 pt and Fit turns into `"1.8×"`; hiding the timeline hides all evidence of cuts/freezes; compact height (`Expand Timeline`) and Plan 30's cut-detection sensitivity review pill remain unfinished.

### Patterns applied

This overhaul implements the shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md):

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — `UX-087`, `UX-243`
- **UXP-3 What's applied** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — `UX-084`, `UX-090`, `UX-091`
- **UXP-5 Scope and target grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) — `UX-082`, `UX-085`
- **UXP-6 Status contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — `UX-082`, `UX-086`, `UX-087` (preview tray last-command readout and info area, [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md))
- **UXP-7 Reset and undo grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — `UX-085`, `UX-086`, `UX-088`
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — `UX-083`, `UX-085`, `UX-087`
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — `UX-082`, `UX-085`, `UX-088`, `UX-283`
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — `UX-081`, `UX-084`, `UX-088`
- **UXP-12 Gesture grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) — `UX-080`, `UX-081`, `UX-086`, `UX-089`, `UX-091`
- **UXP-13 Preview truth** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — `UX-087`
- **UXP-14 Learn in place** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — `UX-080`, `UX-089`

### Decisions applied (settled)

- **O-2 (Timeline noun):** **Shot** is the only user-facing noun for a piece of the edited timeline (`Shot 1`, `Shot 2 · detected`, `Delete Shot`, `Shot Speed…`, `Reset Shot Speed`, `Remove Cut`, `Detect Shots`). **Freeze** is its own kind and **never takes a shot number** (`Freeze · 2.0 s`, AX/History `"Freeze after Shot 3, holds 6.81 s"`). `"Section"` is reserved strictly for inspector sections. Code/CLI/Automation JSON identifiers keep `segment`/`section`; human-readable CLI output may say `"shot"`.
- **O-8 (Timeline effects — revises Plan 62 §Visual anatomy item 4):** File-wide effects appear **once at the lane head** (top-first, matching Style Layers per [plan 34](34-brush-layers-adjustments-UI-NEXT.md) `UX-058`), and per-shot badges show **only per-shot differences** (time badges first, never overflowed, no bare `STY`/`ADJ`/`MSK` codes). Unify and Composite do not inherit single-clip file-wide summarisation.
- **O-12 (Spelling):** British spelling in all display strings (**Colour**, **Normalise**, **Centre**, **Stabilisation**).
- **O-18 (Tooltip style sheet):** Title Case control names; 1–2 sentence-case sentences stating what changes, then scope or reversibility; no `...`, `…` only for dialog/sheet-opening actions.

---

### Items

#### UX-080 — Trim by dragging edges and cuts
- **Sources:** `D-timeline-01`
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) / UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** critical · **Effort:** L
- **Extends:** Plan 62 §Visual anatomy item 2, §Design (`trimEdge`), and Stage 2 (finish single-clip trim before Stage 3 Unify widens the gap).
- **Experience change:**
  - Enable `canTrim: true` in `NLETimelineCapabilities.singleClipVideo` and wire `onTrimEdge` in `WorkspaceNLETimeline.makeNLETimelineInteraction()`.
  - **Interior cut roll:** Dragging an interior cut line rolls the join — both adjacent shots resize while total duration stays constant.
  - **Outer head/tail trim:** Dragging the first shot's leading edge or the last shot's trailing edge trims clip ends, respecting `Close Gap (Ripple)` (`UX-087`) for whether later material shifts.
  - **Hover & drag feedback:** Hovering an edge shows `NLETrimHandleView` and the horizontal resize pointer; during drag, show a live tooltip `"Shot 2 · 2.40 s → 2.12 s · −7 frames"` and snap to playhead, cuts and moments when Magnetic Snapping is on (`UX-090`).
  - **Remove Cut (heal join):** Clicking a cut line selects the join; pressing `Delete` or right-clicking → **Remove Cut** heals the join cleanly, distinct from **Delete Shot**.
  - **Keyboard nudge:** With a cut or edge selected and the timeline focused (`UX-082`), `,` / `.` nudge by 1 frame and `⇧,` / `⇧.` nudge by 5 frames. With nothing selected, `,` / `.` continue to step frames; the edge tooltip states the active meaning.
  - **Empty-lane hint (UXP-14):** On an unedited clip, show `"Drag the ends to trim · Split (B) to cut · drag a cut to move it"` until the first edit. Keep Split + Delete working as today; keep `canReorder: false` for single clips.
- **Code anchors:** `Sources/LuttyCore/Timeline/NLETimelineModel.swift` (`singleClipVideo` at `:90`, `canTrim` at `:59`); `Sources/LuttyApp/Timeline/WorkspaceNLETimeline.swift` (`makeNLETimelineInteraction` at `:66`); `Sources/LuttyApp/Timeline/NLETimelineView.swift` (`NLETrimHandleView` at `:1592`); `Sources/LuttyCore/Timeline/` (rational-time trim & heal transaction); `Sources/LuttyApp/WorkspaceShortcuts.swift` (`.timelineSelection` scope for `,`/`.`); `Sources/LuttyCLI/` (`timeline trim`, `timeline remove-cut`).
- **CLI, Automation and undo implications:** Trim and Remove Cut must each be a single undoable, Automation-recorded edit with full CLI parity (**new CLI commands:** `timeline trim` taking segment, edge and delta, plus `timeline remove-cut`). Must compose cleanly with Shot Speed, freezes, text/moment remapping and Plan 61 rational-time rules, preserving preview == export parity.
- **Acceptance checks:**
  - Dragging outer ends trims head/tail and updates edited duration; dragging an interior cut rolls the join without altering total duration.
  - Selecting a cut and pressing `Delete` (or right-click → **Remove Cut**) heals the join in one undo step without removing footage.
  - `,` / `.` (and `⇧` for 5 frames) nudge a selected cut/edge while stepping frames normally when no edge is selected.
  - `timeline trim` and `timeline remove-cut` match app edits and pass `Scripts/test_cli.py`.

#### UX-081 — Safe, standard timeline gestures
- **Sources:** `D-timeline-02`
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) / UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract))
- **Severity:** critical · **Effort:** M
- **Extends:** Plan 42 §Where it lives; Plan 97 line 93 (context menus); updates Plan 61's assumption of double-click-to-delete.
- **Experience change:**
  - Retire bare double-click delete and bare right-click split outright (no modifier-key fallback under UXP-12).
  - **Double-click a shot:** selects the shot and zooms the timeline to fit it (minimum fallback: selects the shot and parks the playhead at its start). Double-click **never destroys**. Double-clicking a **Freeze** opens `FreezeFramePopover` (`UX-086`).
  - **Right-click a shot or cut join:** opens the canonical shot context menu (UXP-10), generated from the same action list as the toolbar and showing keyboard shortcuts:
    - **Split Here (`0:03.20`)**
    - **Split at Playhead** (`B`)
    - **Shot Speed…** (or **Freeze Length…** on a freeze)
    - **Insert Freeze Frame** (`⇧F`)
    - **Delete Shot** (`⌫`)
    - **Remove Cut** (when right-clicking a join)
    - **Reset Shot Speed**
  - **Right-click empty lane or ruler:** shows clip-scope actions (`Detect Shots`, `Find Moments…`, `Reset N Cuts`).
  - Keep **Delete** on the toolbar button and `Delete` key acting on the named selection (`UX-082`). Teach the gestures once in the empty-lane hint (`UX-080`) and Split/Delete tooltips.
- **Code anchors:** `Sources/LuttyApp/WorkspaceTray.swift` (`onBodyDoubleClick` at `:309`, `onBodySecondaryClick` at `:320`); `Sources/LuttyApp/Timeline/NLETimelineView.swift`; `Sources/LuttyApp/TimelineEditor.swift` (shared shot action list).
- **CLI, Automation and undo implications:** Context menus invoke existing undoable, Automation-recorded, CLI-mirrored actions; no new edit commands. Frees right-click cleanly for Plan 61's future Keyframe Lane easing menu. Update tutorials and Help references to old gestures (coordinated with [plan 98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Double-clicking a shot never deletes it; it selects and zooms/focuses the shot.
  - Right-clicking a shot, join, or empty lane opens the scoped context menu with shortcuts and checkmarks, never inserting an unexpected cut.

#### UX-082 — Every edit names its target
- **Sources:** `D-timeline-03`
- **Pattern:** UXP-5 Scope and target grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** critical · **Effort:** M
- **Extends:** Plan 62 §Design (`isSelected` on `NLEVideoItem`); Plan 61 (selection owns Delete; incoming wins ties).
- **Experience change:**
  - **Persistent selection:** A selected shot, cut, moment or text bar shows an unmistakable accent outline and title emphasis that **survives scrubbing**. Clicking a shot selects it and moves the playhead to the click point; scrubbing on the ruler or transport bar never clears the selection.
  - **Named targets on every control:**
    - Dynamic toolbar tooltips: `"Delete Shot 2 (2.40 s)"`, `"Split at Playhead (0:04.47)"`.
    - Popover title: `"Shot Speed — Shot 2 (2.00–4.40 s)"` (`UX-085`).
    - Context-menu header: `"Shot 2 · 2.00–4.40 s"`.
    - When nothing is selected, **Delete Shot** and **Shot Speed** disable with reason `"Select a shot first"` instead of silently retargeting to the playhead shot. Split and Freeze inherently act at the playhead and state the timestamp in their tooltips.
  - **Deterministic boundary rule:** When the playhead sits exactly on a cut, playhead-anchored targeting resolves to the incoming (right-hand) shot (Plan 61's "incoming wins ties"). Hovering any targeted button highlights its target shot in the lane.
  - **Keyboard focus ring:** Give the timeline a visible focus ring so `Delete` ownership (timeline object vs text field) is obvious; `Escape` clears selection first, then timeline focus.
  - **Status confirmation (UXP-6):** Confirm deletions and edits with target + undo: `"Deleted Shot 2 (2.40 s) — ⌘Z restores it."`
- **Code anchors:** `Sources/LuttyApp/Timeline/NLETimelineView.swift` (selection highlight, hover target highlight, focus ring); `Sources/LuttyApp/Timeline/WorkspaceNLETimeline.swift`; `Sources/LuttyApp/TimelineEditor.swift` (dynamic tooltips & enablement); `Sources/LuttyApp/WorkspaceShortcuts.swift` (`:529` fallback removal, `Escape` handling).
- **CLI, Automation and undo implications:** Selection and focus are view state (not undoable). Enablement predicates for `Delete` and `Shot Speed` must stay consistent across Video, Moments, Text and future Keyframe lanes. CLI segment targeting by ID/index is unchanged.
- **Acceptance checks:**
  - Clicking Shot 2 keeps its accent selection ring while scrubbing across Shot 1 and Shot 3 on the ruler.
  - With no shot selected, Delete and Shot Speed are disabled with `"Select a shot first"`; with Shot 2 selected, tooltips and popovers name `Shot 2` and its range.
  - Pressing `Escape` clears timeline selection, then focus.

#### UX-083 — One name and unique numbering for timeline pieces
- **Sources:** `D-timeline-04`
- **Pattern:** UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style))
- **Severity:** major · **Effort:** S
- **Applies:** Settled decision **O-2**.
- **Experience change:**
  - Standardise on **Shot** as the only user-facing noun for a timeline piece across lane labels, tooltips, AX labels, menus, popovers, History and status confirmations; reserve `"Section"` for inspector sections:
    - `Delete Section` → **Delete Shot**
    - `Segment Speed` → **Shot Speed…**
    - `Timeline Sections` (`⋯` menu) → **Timeline**
    - `Reset Segment Speed` → **Reset Shot Speed**
    - Menu headers → `"Shot 2 · 2.00–4.40 s"`
    - Detected-scene origin → adjective `"Shot 2 · detected"`
  - **Unnumbered freezes:** A freeze is its own kind and never consumes or duplicates a shot number. Bar label: `"Freeze · 2.0 s"`; AX, popovers and History: `"Freeze after Shot 3, holds 6.81 s"`. The shot following a freeze takes the next sequential shot number (`Shot 1, Shot 2, Shot 3, Freeze · 2.0 s, Shot 4`), eliminating the duplicate `"Shot 4"` seen in `ax/complex-video-timeline-edited.txt:52,56`.
  - Compute shot numbers and freeze labels from **one shared formatter** in `LuttyCore` used by the lane, AX, History, preview tray readout, and human-readable CLI output so names can never drift. Keep `"section"`, `"segment"` and `"clip"` as Command Palette and Help search synonyms.
- **Code anchors:** `Sources/LuttyCore/Timeline/NLETimelineModel.swift` & `SingleClipNLEAdapter.swift` (shared display-name formatter); `Sources/LuttyApp/TimelineEditor.swift` (`:115`, `:199`, `:219`); `Sources/LuttyApp/SegmentSpeedPopover.swift` (`:113`, `:599`); `Sources/LuttyApp/WorkspaceTimelineRetime.swift` (History labels); `Sources/LuttyApp/PaletteDestination.swift`.
- **CLI, Automation and undo implications:** Per O-2, CLI flags, JSON keys (`segment`, `section`), `ShortcutAction` cases (`.deleteSection`, `.openSegmentSpeed`) and Automation step names stay unchanged. Human-readable CLI output may say `"shot"`; update text-matching `cli_parity` fixtures if needed.
- **Acceptance checks:**
  - A timeline with 3 shots, a freeze, and a 4th shot labels them `Shot 1`, `Shot 2`, `Shot 3`, `Freeze · 2.0 s`, `Shot 4` identically in the lane, AX tree, popovers and History — no duplicate `"Shot 4"`.
  - No visible timeline label, tooltip or menu item uses `"Section"` or `"Segment"`.

#### UX-084 — Effect badges show differences, not repeats
- **Sources:** `D-timeline-05`, `L-complex-state-08`, `OPEN_ISSUES#workstream-3c-visual-nle-timeline-plan-62-stages-12`, `plan62-visual-anatomy-4`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) / UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract))
- **Severity:** major · **Effort:** M
- **Applies:** Settled decision **O-8** — **revises Plan 62 §Visual anatomy item 4** (`Visible Applied Effects Strip / Badges on Every Clip`). Coordinates with [plan 34](34-brush-layers-adjustments-UI-NEXT.md) `UX-058`.
- **Experience change:**
  - **File-wide effects once at the lane head:** Show whole-file effects (styles, file-wide masks, crop, global audio) once as a leading cluster at the Video lane head (ordered top-first with `1 / 2 / 3` numerals matching `Style Layers`, per `UX-058`), e.g. `Teal & Amber · Ethereal mask · Adjustment mask`. At Fit zoom when narrow, collapse the lane head to one `"6 effects"` chip with a single lane-level `+3` opening `Style Layers`.
  - **Per-shot badges show only differences:** Reserve each shot's bottom strip for per-shot state, ranked and never overflowed:
    1. Time first: `2×`, `0.5×`, `Freeze`, speed-ramp sparkline;
    2. Shot-specific grade / Shot Match;
    3. Per-shot picture overrides and per-shot muted audio.
    An empty per-shot strip now meaningfully communicates `"no difference from the file"`.
  - **No bare cryptic codes (`STY`, `ADJ`, `MSK`):** Minimum badge form is icon + 2–3-word distinctive label. When width is tight, group by category with counts (`"Styles 2 · Mask · Crop"`). Keep badge labels stable across zoom levels — zooming reveals more badges instead of renaming them.
  - **Name brushes by owner:** Render `"Ethereal mask"` and `"Adjustment mask"` everywhere (including AX), ending duplicate `"Brush"` pills seen in `crops/complex-video-timeline-zoomed--tray.png`.
  - **Discoverable click and bypass:** Show pointer + hover highlight on badges; click jumps to the owning inspector section; put **Bypass** in the badge's right-click context menu (UXP-10) while keeping `⌥`-click as the accelerator. Keep VoiceOver `"Show all N effects"`.
- **Code anchors:** `Sources/LuttyCore/Timeline/SingleClipNLEAdapter.swift` (`shortCode` at `:502-560`, file-wide vs per-shot scope split, owner-named masks); `Sources/LuttyCore/Timeline/NLETimelineModel.swift` (`NLEEffectBadge` optional `scope`); `Sources/LuttyApp/Timeline/NLETimelineView.swift` (`:1934` label selection, lane-head cluster, badge context menu).
- **CLI, Automation and undo implications:** Badges are derived projections; bypass remains one undoable step per layer recorded by Automation. CLI `timeline inspect` keeps its complete badge list and may add `scope: file | shot` as a non-breaking output field. Unify and Composite adapters do not inherit single-clip file-wide summarisation.
- **Acceptance checks:**
  - On the `complex-video-timeline-edited` state at Fit zoom, no shot displays `STY STY ADJ MSK +2`; file-wide effects appear once at the lane head, and the freeze/speed shot visibly displays its time badge without overflowing.
  - Zoomed view shows `"Ethereal mask"` and `"Adjustment mask"` (never two `"Brush"` pills).
  - Right-clicking any effect badge offers **Bypass**; clicking jumps to its inspector section.

#### UX-085 — Shot Speed: a named popover tied to its shot
- **Sources:** `D-timeline-06`
- **Pattern:** UXP-5 Scope and target grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) / UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style))
- **Severity:** major · **Effort:** M
- **Extends:** Plan 42 §Anchored Segment Speed Popover & §Control specification; coordinates with [plan 66](66-transport-and-preview-UI-NEXT.md) `UX-027` (Preview Speed) and [plan 73](73-audio-and-text-UI-NEXT.md) `UX-075` (Silent pitch mode).
- **Experience change:**
  - **Two speeds, two names:** Transport playback speed is **Preview Speed** (`UX-027`); the timeline control is **Shot Speed**, tooltip `"Changes how fast this shot plays in the exported video."`
  - **Target and state in the popover header:** Title reads `"Shot Speed — Shot 2 (2.00–4.40 s) · 1×"`. When a speed ramp is active, include it in the header (`"Ramp: Pulse Slow-Mo"`) and on the shot badge (`UX-084`), and pre-expand the `Speed Ramp` disclosure only when active; when inactive, its header reads `"Speed Ramp · Off"`.
  - **Stable layout (UXP-9):**
    - Audio pitch row carries `"No audio track"` as its own inline disabled reason rather than a separate hanging note below.
    - Rename pitch value `Mute` → **Silent**, tooltip `"Silences this shot's audio only."` (`UX-075`).
    - Keep **Retime overlays with clip** always present, disabled with reason `"No timed text"` when inapplicable, so popover geometry never jumps.
  - **One reset & accurate AX:** Keep **Reset to 1×** and remove the slider's duplicate `↺` (UXP-7). Fix the AX slider value so it reports the actual multiplier (`"1.00×"`) instead of `v=0`.
  - **Anchor & single menu entry:** Anchor the popover to the selected shot (falling back to the Shot Speed button). Collapse the `⋯` menu's Speed and Speed Ramp submenus to one **Shot Speed…** item (`UX-088`).
- **Code anchors:** `Sources/LuttyApp/SegmentSpeedPopover.swift` (`SegmentSpeedPopover` at `:7`, title at `:113`, `Retime overlays` at `:95`, `Reset 1×` at `:331`, AX value); `Sources/LuttyApp/TimelineEditor.swift` (button title/tooltip, anchor).
- **CLI, Automation and undo implications:** Retime edits, undo and CLI remain unchanged; History labels read `"Set Shot Speed 2× · Shot 2"`. AX value fix is accessibility only.
- **Acceptance checks:**
  - Opening Shot Speed on Shot 2 anchors to Shot 2 and titles the popover `"Shot Speed — Shot 2 (2.00–4.40 s) · 1×"`.
  - Only one reset (`Reset to 1×`) exists in the popover; AX reports `"1.00×"` / `"2.00×"`.
  - On a silent clip with no timed text, Audio pitch and Retime overlays remain visible, disabled with inline reasons.

#### UX-086 — Freeze frames: adjustable and removable
- **Sources:** `D-timeline-07`
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) / UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar))
- **Severity:** minor · **Effort:** S
- **Extends:** Plan 42 §Freeze Frame Popover (already built in `SegmentSpeedPopover.swift:599-660`), §Shortcuts (`⇧F`), §History labels.
- **Experience change:**
  - **Honest post-insert confirmation (UXP-6):** Change status confirmation after inserting a freeze from `"Added a 2.0 s freeze frame. Undo to remove it"` to `"Added Freeze · 2.0 s after Shot 3 — double-click it to change its length; Delete removes it"` (and once `UX-080` lands, mention dragging its edges).
  - **Context-aware button & popover:** When a freeze is selected, the Shot Speed button's title and tooltip change to **Freeze Length…**; clicking it or double-clicking the freeze (`UX-081`) opens `FreezeFramePopover` titled `"Freeze · after Shot 3"`, with its removal button reading **Remove Freeze**. Pressing `Delete` removes the selected freeze identically.
  - **Remembered length:** Clicking the snowflake inserts the last-used hold length (`timeline.freezeFrame.defaultSeconds`, default `2.0 s`). Changing Hold Duration in `FreezeFramePopover` updates that preference, and the snowflake tooltip reflects it live: `"Insert a 3.0 s freeze at the playhead (⇧F)"`. In `⋯` and context menus, replace the two duplicate entries with one **Insert Freeze Frame** item carrying a length submenu.
  - **Single duration label & silent audio span:** Render the bar once as `"Freeze · 2.0 s"` (dropping the doubled `2.00s … 2.00s`), with held-frame time in tooltip and AX (`"holds 6.81 s"`). Label the matching span in the audio lane `"Silent"`.
  - Once `UX-080` ships, dragging a freeze's edge adjusts its hold length directly.
- **Code anchors:** `Sources/LuttyApp/SegmentSpeedPopover.swift` (`FreezeFramePopover` at `:599-660`); `Sources/LuttyApp/WorkspaceTimelineRetime.swift` (`insertFreezeFrame` at `:320`, `selectedFreezeFrame` at `:122`); `Sources/LuttyApp/TimelineEditor.swift` (`:366`); `Sources/LuttyApp/Timeline/NLETimelineView.swift` (bar label & audio silent span).
- **CLI, Automation and undo implications:** `timeline.freezeFrame.defaultSeconds` stays a preference outside edit history. Automation continues recording explicit length (`insertFreezeFrame(seconds:)`); CLI freeze-length parity is preserved. History labels: `"Insert Freeze after Shot 3"`, `"Change Freeze Length"`, `"Remove Freeze"`.
- **Acceptance checks:**
  - Inserting a freeze posts the updated confirmation naming double-click and Delete; double-clicking the freeze opens `"Freeze · after Shot 3"`.
  - Changing Hold Duration to `3.0 s` updates the snowflake tooltip to `"Insert a 3.0 s freeze at the playhead (⇧F)"`.
  - The freeze bar shows `"Freeze · 2.0 s"` once, and the audio lane beneath it displays `"Silent"`.

#### UX-087 — Ripple explained; the consequence of Delete previewed
- **Sources:** `D-timeline-08`
- **Pattern:** UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) / UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth))
- **Severity:** major · **Effort:** M
- **Extends:** Plan 42 §Timeline lane mockup (`[✓ Ripple]`); Plan 61 §Interaction with timeline edits (Retained Gap & Ripple Delete).
- **Experience change:**
  - **Name & placement (Level 1):** Keep default On. Rename the toggle to **Close Gap (Ripple)** (keeping `"Ripple"` as a Command Palette/shortcut keyword) and move it beside **Delete Shot**, shown at Level 1 once the clip has at least one cut (when Delete becomes meaningful).
  - **Dynamic Delete feedforward:** When a shot is selected, **Delete Shot**'s tooltip previews the armed outcome and overlay remapping:
    - Toggle on: `"Delete Shot 2 and close the gap — everything after moves 2.40 s earlier. Text and Moments after this point move with the footage."`
    - Toggle off: `"Delete Shot 2 and leave a 2.40 s black, silent gap."`
  - **First-class retained gaps:** Render a retained gap unmistakably as a selectable empty hatched span labelled `"Gap · 2.40 s"`, with **Close Gap** on its right-click context menu and on the `Delete` key so accidental gaps are recoverable without Undo archaeology.
  - **Post-delete confirmation (UXP-6):** `"Deleted Shot 2; later shots moved 2.40 s earlier — ⌘Z restores it."`
- **Code anchors:** `Sources/LuttyApp/TimelineEditor.swift` (`Ripple` toggle at `:217-218`, Delete tooltip); `Sources/LuttyApp/LuttySettings.swift` (`editing.timeline.rippleDelete` at `:410`); `Sources/LuttyApp/Timeline/NLETimelineView.swift` (hatched gap view & context menu); `Sources/LuttyCore/Timeline/` (`closeGap` edit); `Sources/LuttyCLI/` (`timeline close-gap`).
- **CLI, Automation and undo implications:** **New undoable action:** `Close Gap` must be recorded by Automation and exposed via CLI (`timeline close-gap`). `editing.timeline.rippleDelete` remains a preference outside edit history. Hatched gap styling is view-only; playback and export render black + silence identically.
- **Acceptance checks:**
  - On an uncut clip, `Close Gap (Ripple)` stays hidden; after the first cut it appears beside `Delete Shot`.
  - Toggling `Close Gap (Ripple)` immediately updates `Delete Shot`'s tooltip to preview shift vs black gap.
  - Deleting with toggle off renders a hatched selectable `Gap · 2.40 s`; right-clicking → **Close Gap** or pressing `Delete` closes it in one undoable step.

#### UX-088 — Prune the timeline ⋯ menu
- **Sources:** `D-timeline-09`
- **Pattern:** UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** major · **Effort:** S
- **Extends:** Plan 61 (which must obey this secondary-only rule for narrow-width overflow). Coordinates with [plan 66](66-transport-and-preview-UI-NEXT.md) `UX-033` (Moments & Save Frame menus).
- **Experience change:**
  - Retitle the `⋯` menu from `"Timeline Sections"` to **Timeline** (`UX-083`) and restrict it to secondary clip- and view-scope actions:
    - **Detect Shots**
    - **Find Moments…**
    - **Reset N Cuts** (live count, e.g. `"Reset 3 Cuts"`; undoable, so no confirmation and no `…` per O-18; disabled with `"(no cuts yet)"` when 0)
    - **Magnetic Snapping** (`✓` when on)
  - Remove all duplicates:
    - Drop Zoom In / Zoom Out / Fit (visible toolbar buttons exist).
    - Move shot-scope items (`Split`, `Shot Speed…`, `Insert Freeze Frame`, `Delete Shot`, `Remove Cut`) to the toolbar and shot context menu (`UX-081`), collapsing Speed and Speed Ramp submenus to one **Shot Speed…** item (`UX-085`).
    - Remove the third copy of Moments actions (Moments live in the transport Moments menu and the Moments lane context menu only).
    - Remove **Set as Reel Cover** (lives in Save Frame menu, `UX-033`).
  - Show shortcuts for Split (`B`), Delete, Freeze (`⇧F`), Shot Speed and Detect Shots, plus `✓` on toggles and UXP-9 parenthetical reasons on disabled items.
  - Add an O-18 tooltip on the `⋯` button: `"More Timeline Actions: detect shots, find moments and reset cuts."`
- **Code anchors:** `Sources/LuttyApp/TimelineEditor.swift` (`Timeline Sections` `LuttyIconMenu` at `:219-390`); `Sources/LuttyApp/ShotSuggestionViews.swift` (`ShotSuggestionMenuItems` at `:88`).
- **CLI, Automation and undo implications:** Menu pruning only; no new or removed actions. Keep Command Palette and CLI names unchanged and retain old menu paths as palette search keywords.
- **Acceptance checks:**
  - The `Timeline` `⋯` menu holds only clip/view-scope items (no Speed submenus, no Moments workflow copy, no `Set as Reel Cover`, no Zoom duplicates).
  - The `⋯` button exposes its tooltip, and every disabled item shows a parenthetical reason.

#### UX-089 — Lanes with a stable layout and one interaction rule
- **Sources:** `D-timeline-10`, `plan62-stage4`
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) / UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** major · **Effort:** M
- **Extends:** Plan 62 §Visual anatomy item 5 (Conditional Multi-Lane Visibility); Plan 54 §Timeline lane; sets the interaction contract for Plan 61's future Keyframe Lane.
- **Experience change:**
  - **Stable layout:** Reserve lane-header geometry and pin each button row to its owning lane so Video and Audio edit buttons never shift vertically or shrink (32 pt → 26 pt) when Moments or Text lanes appear; animate lane height smoothly.
  - **Unified lane-header grammar:** Every lane header shows:
    - Lane name as text (`Moments`, `Text`, `Video`, `Audio`),
    - Count with its noun on the right (`"1 moment"`, `"2 titles"` — replacing bare `"1 ‹ ›"` and `"2"`),
    - One `+` add button where adding makes sense (**Add Moment**, **Add Text**) that creates the object selected at the playhead and updates the inspector in place instead of jumping tabs.
  - **One gesture rule (UXP-12) across all lanes:** Click selects; drag body moves (Moments and Text — video shots stay ordered, with body-drag refusal tooltip `"Shots stay in order; drag an edge to trim"`); drag edge resizes/trims; right-click opens the object's context menu; `Delete` deletes the named selected object (`"Delete Moment"`, `"Delete Title 'Name'"`). Audio lane selection remains out of scope.
  - **Empty Moments lane teaches (UXP-14):** `"Moments mark the parts to keep. Find Moments suggests them; M adds one around the playhead (2 s before, 3 s after)."`
- **Code anchors:** `Sources/LuttyApp/Timeline/NLETimelineView.swift` (lane headers, unified gesture modifiers); `Sources/LuttyApp/MomentsLane.swift` (`:438` drag-resize model, empty hint); `Sources/LuttyApp/Timeline/WorkspaceNLETimeline.swift` (`:183` click-only text jump); `Sources/LuttyApp/WorkspaceTray.swift`.
- **CLI, Automation and undo implications:** Add Moment / Add Text and moment/text drags call existing undoable, Automation-recorded, CLI-visible edits honouring Plan 61 remap rules. Lane height/header reservation is view-only. Plan 61's future Keyframe Lane inherits the exact same grammar.
- **Acceptance checks:**
  - Adding the first moment or title does not shift or shrink the Video or Audio toolbar rows.
  - Clicking `+` on Text adds a title selected at the playhead without switching away from the current tab.
  - Right-rail counts always include nouns (`"1 moment"`, `"2 titles"`).

#### UX-090 — Timeline navigation chrome and the hidden-edits trace
- **Sources:** `D-timeline-12` (hit targets, Fit label, snapping, hidden-edits trace; clocks and timecode live in [plan 66](66-transport-and-preview-UI-NEXT.md) `UX-027`)
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity:** minor · **Effort:** S
- **Extends:** Plan 62 §Visual anatomy item 1; coordinates with [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) (shared tray Timeline toggle) and [plan 66](66-transport-and-preview-UI-NEXT.md) `UX-027`.
- **Experience change:**
  - **Comfortable hit targets:** Enlarge Zoom Out, Fit, Zoom In and Magnetic Snapping hit areas from 15–16 pt to standard tray button size (glyph sizes unchanged; padding grows). Give cut joins at least `8 pt` of invisible hit padding on each side while keeping the visual cut line 1 pt.
  - **Fit always says `"Fit"`:** Display the current zoom magnification as adjacent static percentage text (`"180%"`) instead of replacing the `Fit` button's label with `"1.8×"` (eliminating confusion with Shot Speed multipliers).
  - **Honest Magnetic Snapping:** Extend snapping to splits, trim edges (`UX-080`) and moment/text edges, with tooltip `"Snaps the playhead and edits to cuts, moments, overlays and beats."` (If edge snapping is staged later, temporarily label it **Snap Playhead** until wired.)
  - **Hidden-edits trace (UXP-3):** When the user hides timeline lanes via the preview tray's `Timeline` toggle on a video clip that has timeline edits, keep one compact trace line in the shared tray: `"Timeline hidden · 3 cuts · 1 freeze · 10.0 s edited — Show"`, where **Show** restores the lanes. Omit this line for photos and for unedited videos.
- **Code anchors:** `Sources/LuttyApp/Timeline/NLETimelineView.swift` (zoom/Fit/snap toolbar, join hit-testing); `Sources/LuttyApp/WorkspaceTray.swift` (hidden-edits trace when lanes collapsed).
- **CLI, Automation and undo implications:** View and navigation only. Snapping preference is outside edit history; snapped edits remain normal undoable edits.
- **Acceptance checks:**
  - Zoom/Fit/Snap buttons meet standard tray hit height; `Fit` still reads `"Fit"` at 180% zoom alongside static `"180%"` text.
  - Hiding the timeline on an edited video displays `"Timeline hidden · N cuts · … — Show"` and clicking **Show** restores lanes; hiding on a photo or unedited clip shows no trace.

#### UX-091 — Titles on the timeline
- **Sources:** `G-audio-text-10`, `L-complex-state-13` (text timing and overlap)
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) / UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar))
- **Severity:** major · **Effort:** M
- **Extends:** Plan 62 §Visual anatomy (Text lane) & Stage 2; Plan 42 §Overlay & caption retiming; Plan 61 §Interaction with timeline edits. Coordinates with [plan 73](73-audio-and-text-UI-NEXT.md) `UX-078` (Text inline editor).
- **Experience change:**
  - **Timing in Text Layers rows:** On video, show each text layer's timing right-aligned in secondary text (`"0:00–0:03"` or `"Throughout"`). On photos, show nothing and omit Timing controls as today.
  - **Post-add timing strip in inline editor:** Immediately after adding a video title, display `"Shows 0:00–0:03 · from the playhead"` with a one-tap **Show Throughout** button in the inline editor (`UX-078`).
  - **Direct manipulation on Text lane bars (UXP-12):** Upgrade `NLETimelineView` Text bars from click-only tab jumps to full UXP-12 objects: drag body to move in time, drag leading/trailing edge to retime (sharing `UX-080`'s edge-trim handles and snap), right-click for the text layer context menu (`Start at Playhead`, `End at Playhead`, `Show Throughout`, `Adjust Text…`, `Remove`), and `Delete` to remove (`"Delete Title 'Name'"`).
  - **Temporal overlap legibility:** Stack overlapping text bars into sub-rows (up to 2) or a `"2 titles here"` cluster that expands on selection or zoom — never overdraw two full-width bars on one 12 pt strip (`ax/complex-video-timeline-edited.txt:41-42`).
  - **Spatial overlap warning:** When two visible text overlays intersect on the preview frame at the playhead, show an overlap warning glyph on the row; clicking it opens `Adjust Text…` to nudge position.
- **Code anchors:** `Sources/LuttyCore/Timeline/SingleClipNLEAdapter.swift` (`textOverlays` at `:286`); `Sources/LuttyApp/Timeline/WorkspaceNLETimeline.swift` (`:185-205` text bar interaction); `Sources/LuttyApp/Timeline/NLETimelineView.swift` (Text lane sub-rows, drag-move & edge-retime); `Sources/LuttyApp/TextPanel.swift` (row timing caption, inline timing strip, spatial overlap warning); `Sources/LuttyApp/TextOverlayMenu.swift`.
- **CLI, Automation and undo implications:** Dragging or retiming a text bar is one undoable, Automation-recorded edit mapping to existing overlay `start`/`end` fields. Verify a CLI text-retime command exists and add one if missing. Must honour Plan 42 `"Retime overlays with clip"` and Plan 61 edited-time remapping. Timing captions and overlap warnings are derived.
- **Acceptance checks:**
  - Two overlapping video titles stack cleanly in the Text lane with both titles legible; dragging a bar's body or edge updates its in/out times with one `⌘Z` undo step.
  - Text Layers rows on video display `0:00–0:03` or `Throughout`; photo rows show no timing chrome.
  - Two spatially overlapping watermarks at the playhead display the overlap warning glyph on the row.

#### UX-243 — Timeline height on small screens: compact lanes and Expand Timeline
- **Sources:** `plan62-risks-2`, `plan62-visual-anatomy-5`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity:** minor · **Effort:** M
- **Extends:** Plan 62 §Visual anatomy item 5 and §Risks item 2; Plan 57 (tray geometry).
- **Experience change:**
  - Provide two timeline height classes — **Compact** and **Standard** — chosen automatically by window height and overridable by the user:
    1. **Compact** (default when window height `< 800 pt`): one-line Moments and Text lanes, single-row filmstrip height, compact audio waveform without gain envelope, and effect badges collapsed to `UX-084`'s lane-head summary.
    2. **Standard** (default at `≥ 800 pt`): full lane heights.
  - Add a labelled **Expand Timeline** toggle button at the right end of the timeline toolbar (tooltip `"Taller lanes — the preview gets smaller"`). Double-clicking any lane header toggles the same state.
  - Persist the user's height choice per window size class in `LayoutPreferences`; `Reset UI` restores the automatic default.
  - Keep lane order and toolbar positions stable across both heights (`UX-089`), and preserve `UX-090`'s hidden-edits trace when lanes are hidden altogether.
- **Code anchors:** `Sources/LuttyCore/Timeline/NLETimelineModel.swift` (`heightClass`); `Sources/LuttyApp/Timeline/NLETimelineView.swift` (`Expand Timeline` toggle, compact lane heights); `Sources/LuttyApp/LayoutPreferences.swift` (or settings layout store); `Sources/LuttyCLI/` (`view layout` JSON `timelineHeightClass`).
- **CLI, Automation and undo implications:** View/layout preference only (outside edit history and Automation). Expose `timelineHeightClass` in `lutty-cli view layout` alongside the existing lanes visibility flag.
- **Acceptance checks:**
  - At `1120×740` (height < 800 pt), the timeline defaults to Compact so the preview keeps comfortable vertical space; clicking **Expand Timeline** or double-clicking a lane header switches cleanly to Standard.
  - `Reset UI` resets the height override; `view layout` reports `timelineHeightClass`.

#### UX-283 — Suggested cuts: a sensitivity choice and a next step when none are found
- **Sources:** `OPEN_ISSUES#shot-detection` (sensitivity controls), Plan 30 Ready state
- **Pattern:** UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** minor · **Effort:** S
- **Extends:** Plan 30 (`30-shot-detection-and-per-shot-grading.md:95,120`), `UX-082`, `UX-083`.
- **Experience change:**
  - **Pending suggestions review pill:** While detected shot suggestions are pending, display a floating review pill above the timeline: `"4 cuts found · Accept All · Dismiss"`, with a `⋯` popover holding **Sensitivity: Low | Balanced | High** (default `Balanced`, matching `CLI.md:139` `shots detect --sensitivity low|balanced|high`). Changing sensitivity re-thresholds cached scores immediately without rescanning, updating `ShotSuggestionTicks` in place.
  - **Empty-result guidance (UXP-9):** When detection finds zero cuts, replace silence with an inline message: `"No shot changes found. Try High sensitivity or split by hand (B)"` with a clickable **High Sensitivity** link that re-thresholds immediately.
  - **Shot vocabulary on accept (O-2):** Confirm acceptance with `"Split into 5 shots"`. Keep suggestions session-only and never number them as shots until accepted. Keep `Detect Shots` plus Accept/Dismiss in the `Timeline ⋯` menu (`UX-088`); hide the pill once suggestions are accepted or dismissed.
- **Code anchors:** `Sources/LuttyApp/ShotSuggestionViews.swift` (`ShotSuggestionTicks` at `:6`, `ShotSuggestionMenuItems` at `:88-130`); `Sources/LuttyApp/WorkspaceShotDetection.swift` (cached-score re-thresholding); `Sources/LuttyCore/Automation/` (`detectShots(sensitivity:)`).
- **CLI, Automation and undo implications:** Sensitivity is a session view parameter (not undoable). Accepting remains one undoable timeline edit. The three sensitivity levels map 1:1 to `lutty-cli shots detect --sensitivity low|balanced|high`. Plan 30's Automation `detectShots(sensitivity:)` step records the chosen sensitivity when run in a workflow.
- **Acceptance checks:**
  - Running `Detect Shots` raises `"N cuts found · Accept All · Dismiss"`; changing `Low | Balanced | High` updates amber ticks instantaneously without re-running analysis.
  - Running on a static clip shows `"No shot changes found. Try High sensitivity or split by hand (B)"` with a working **High Sensitivity** link.
  - Accepting announces `"Split into N+1 shots"` and dismisses the pill.

---

### Stages and dependencies (UX overhaul)

Depends on **[plan 65](65-ux-foundations-UI-NEXT.md)** (stages 1 glossary/tooltips, 3 summary/badge policy, 5 scope/disabled reasons, 6 reset/undo, 7 menu/gesture contracts) and **[plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)** (preview tray & info area). Coordinates with **[plan 66](66-transport-and-preview-UI-NEXT.md)** (`UX-027` clocks/Preview Speed, `UX-033` Moments/Save Frame), **[plan 34](34-brush-layers-adjustments-UI-NEXT.md)** (`UX-058` stack order), and **[plan 73](73-audio-and-text-UI-NEXT.md)** (`UX-075` audio mute/Silent, `UX-078` Text inline editor). All single-clip stages (2B–2E) should land before Stage 3 (Unify) so Unify inherits the clean grammar.

1. **Stage 2B — Quick wins (naming, menus, freeze discoverability, nav chrome, cut sensitivity):** `UX-083`, `UX-088`, `UX-086`, `UX-090`, `UX-283`. Low-risk copy, menu pruning, hit-target padding, `Fit` label, hidden-edits trace, and sensitivity review pill.
2. **Stage 2C — Selection, safe gestures, difference badges, Shot Speed & Ripple:** `UX-081`, `UX-082`, `UX-084`, `UX-085`, `UX-087`. Replaces destructive double/right-click with UXP-12 gestures + shot context menu, enforces named targets and persistent selection, applies O-8 lane-head/per-shot badge policy, updates Shot Speed popover, and adds `Close Gap (Ripple)` + hatched retained gaps (`timeline close-gap`).
3. **Stage 2D — Stable lanes, draggable titles & compact height:** `UX-089`, `UX-091`, `UX-243`. Pins Video/Audio button rows, standardises lane headers and `+` add actions, upgrades Text lane bars to draggable/resizable sub-rows with row timing and overlap warnings, and adds Compact/Standard `Expand Timeline`.
4. **Stage 2E — Direct-manipulation trimming & Remove Cut:** `UX-080`. Enables `canTrim: true` for `.singleClipVideo`, implements edge trims, interior cut rolls, Remove Cut join healing, `,`/`.` frame nudging (`.timelineSelection` scope), and CLI `timeline trim` + `timeline remove-cut`.
5. **Stages 3–4 (unchanged):** Stage 3 Unify NLE timeline (owned by Unify thread) and Stage 4 Composite adoption (after [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md)).

---

### Invariants (UX overhaul)

- **Look and feel unchanged:** Dark timeline surface, filmstrip framing, waveform styling and typography remain intact.
- **Preview == export pixels and timing:** Every trim, roll, Remove Cut, Close Gap, speed change, freeze and text retime operates on the rational time model so preview and export match to the frame.
- **Chrome never renders into export:** Hover trim handles, snap guides, focus rings, hatched gap styling, cut-suggestion review pills, effect badges and the hidden-edits trace never appear in Save Frame or export.
- **Single-clip vs multi-source isolation:** File-wide lane-head badge summarisation (`UX-084`) applies to single-clip editing only; Unify and Composite retain per-segment badge rendering.
- **Unify ownership respected:** No edits to `Sources/LuttyCore/Unify/`, `UnifyBrowser.swift`, `UnifyPanel.swift` or `UnifyWorkspace.swift` outside Unify-thread coordination.

---

### Verification (UX overhaul)

#### Headless tests
- `NLETimelineTests` extended for:
  - shared Shot/Freeze display-name formatter (no duplicate `"Shot 4"`, `UX-083`),
  - file-wide vs per-shot effect badge separation, top-first style order, owner-named masks, and never-overflowed time badges (`UX-084`),
  - rational-time outer-end trim, interior cut roll, Remove Cut join healing, and Close Gap (`UX-080`, `UX-087`),
  - overlapping Text lane sub-row layout and text drag/retime remapping (`UX-091`),
  - cut-suggestion cached-score re-thresholding across `low`/`balanced`/`high` (`UX-283`),
  - compact vs standard `timelineHeightClass` layout persistence (`UX-243`).
- `Scripts/test_cli.py`: `timeline inspect` (including optional `scope` field), `timeline trim`, `timeline remove-cut`, `timeline close-gap`, text retime command, `shots detect --sensitivity`, `view layout`, and `cli_parity`.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (`tour-0.10.0`) and after captures for:
- Existing states: `00-launch`, `complex-video-timeline-edited` (specifically `crops/complex-video-timeline-edited--tray.png`), `complex-video-timeline-zoomed`, `complex-video-timeline-segment-speed`, `tray-segment-speed`, `tray-menus`, `status-timeline-hidden`.
- New states required from Appendix 8.3:
  - selected shot, cut, moment and text bar; hover over an edge, join and badge with trim handles; timeline keyboard focus ring;
  - Delete with `Close Gap (Ripple)` off (showing hatched `Gap · 2.40 s`) and on (showing text/moments shifting);
  - 2× and 0.5× shots at Fit zoom (verifying readable time badges without overflow), active Speed Ramp disclosure expanded, and `FreezeFramePopover` opened on a selected freeze;
  - stereo clip after cuts, speed changes and per-shot `Silent` pitch mode;
  - `ShotSuggestionTicks` + review pill in pending, sensitivity-changed, and empty (`"No shot changes found"`) states;
  - timeline hidden on an edited clip (showing the hidden-edits trace) vs hidden on a photo;
  - Compact vs Standard height at `1120×740` and `820×570`;
  - rendered object context menus on a shot, join, moment, text bar and effect badge.

#### Live GUI checklist (owner hands-on, including Appendix 8.4 checks carried by Plan 62)
1. **Direct trimming & Remove Cut (`UX-080`):** Hover outer ends and interior joins to confirm trim handles and resize pointer; drag ends to trim and interior cuts to roll with live delta tooltip and magnetic snapping; select a cut and press `Delete` or right-click → `Remove Cut` to heal; nudge a selected cut with `,`/`.` and `⇧,`/`⇧.`.
2. **Safe gestures & named targets (`UX-081`, `UX-082`, `UX-083`):** Double-click a shot (selects/zooms, never deletes); right-click a shot, join and empty lane (canonical context menu with shortcuts); scrub ruler while a shot is selected (accent outline persists); confirm `Shot 1, Shot 2, Shot 3, Freeze · 2.0 s, Shot 4` numbering with no duplicate `Shot 4`; test `Escape` clearing selection then focus.
3. **Difference badges (`UX-084`):** On a multi-layer edited clip at Fit and zoomed widths, confirm file-wide effects show once at the lane head (matching Style Layers `1/2/3` order), no `STY STY ADJ MSK` codes appear, brushes name their owner (`Ethereal mask`, `Adjustment mask`), time badges (`2×`, `Freeze`) never overflow, badge clicks focus the owning section, and right-click **Bypass** + `⌥`-click bypass work with one `⌘Z` and Automation.
4. **Shot Speed, Freeze & Ripple (`UX-085`, `UX-086`, `UX-087`, `UX-088`):** Verify `Shot Speed — Shot 2 (…)` header, single `Reset to 1×`, AX multiplier readout, `Silent` pitch label, and stable disabled `Retime overlays` row; verify double-clicking a freeze opens `Freeze · after Shot 3`, changing Hold Duration updates the snowflake tooltip, and audio lane under freeze reads `Silent`; test `Close Gap (Ripple)` next to `Delete Shot`, dynamic Delete tooltip, hatched `Gap · 2.40 s` and **Close Gap**; inspect pruned `Timeline ⋯` menu.
5. **Lanes, Titles, Navigation & Compact Height (`UX-089`, `UX-090`, `UX-091`, `UX-243`):** Add a moment and a title and confirm Video/Audio button rows do not move or shrink; drag/resize overlapping Text lane bars across sub-rows; verify `Fit` always says `"Fit"` beside static `"180%"` text and comfortable hit targets; hide timeline on an edited video to verify `"Timeline hidden · … — Show"`; resize to `1120×740` to verify Compact default and `Expand Timeline` toggle.
6. **Plan 62 Stage 2 carryover checks (Appendix 8.4):**
   - Filmstrip decoding and cancellation on long clips; legibility of titles, speed pills and badges at `1120×740` and `1440×900`.
   - 60 fps scrubbing, pinch-to-zoom, adaptive ruler ticks, magnetic snap guides across all lanes, playhead accuracy, and VoiceOver across lanes, badges and ruler.
7. **Plan 42 carryover checks (Appendix 8.4):**
   - Shot Speed and Freeze popovers: outside-click dismiss, commit cadence, short-segment/max-rate caption, Auto → Silent hint; Speed Ramp curve editor drag, point add/delete, presets, keyboard and Escape focus.
   - 3-lane trailing column alignment as the High-FPS Conform chip appears at narrow and wide widths; timeline speed controls with VoiceOver; live A/V smoothness on ramped, conformed and retimed MKV clips.
8. **Plan 30 & Plan 54 & Plan 10 carryover checks (Appendix 8.4 + `UX-283`):**
   - Suggested cuts: review pill (`Low | Balanced | High` instant re-thresholding, empty-result guidance), pointer hits, `Return` and `Delete` on focused ticks (without hijacking Open in Picture or Commit Crop), menu navigation, selection changes, Jobs cancel, VoiceOver.
   - Smart-mask video tracking coverage bar click-to-seek and cut banner on the timeline (shared with [plan 34](34-brush-layers-adjustments-UI-NEXT.md)).
