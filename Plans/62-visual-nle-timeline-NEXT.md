# Visual NLE Timeline (Shared Component and Unify Integration)

Build a richer, shared **Visual NLE Timeline** component capable of rendering clips, cuts, filmstrip thumbnails, transitions, applied effect badges, overlays, retimes, and multi-track audio envelopes across every timeline-aware tab — and wire it into **Unify** so Unify displays its segments, transitions, title cards, applied effects, and audio curves on an interactive NLE timeline.

Owner request, 5 December 2026. Coordinates with [plan 30](30-shot-detection-and-per-shot-grading.md), [plan 32](32-transitions-LATER.md), [plan 42](42-speed-changes-NEXT.md), [plan 54](54-moments-NEXT.md), [plan 61](61-keyframes-LATER.md), [plan 70](70-unify-auto-edit-and-parts.md), [plan 71](71-unify-storyboard-tweaks.md), [plan 72](72-unify-comic-split-screen-NEXT.md), [plan 80](80-composite-NEXT.md), [TimelineEditor.swift](../Sources/LuttyApp/TimelineEditor.swift), [AudioTimeline.swift](../Sources/LuttyApp/AudioTimeline.swift), [MomentsLane.swift](../Sources/LuttyApp/MomentsLane.swift) and [UnifyBrowser.swift](../Sources/LuttyApp/UnifyBrowser.swift).

> **Status (Workstream 3C — 5 Dec 2026):** **Stages 1–2 implemented and verified headlessly on `ws3/c-nle-timeline`** (`NLETimelineModel`, `SingleClipNLEAdapter` + Plan 14 `retouchOperations` support, `NLETimelineGeometry`, `NLETimelineView`, `NLEFilmstripCache`, `NLETimelineViewState`, `WorkspaceNLETimeline`, compact single-clip tray integration in `WorkspaceTray`/`TimelineEditor`/`AudioTimeline`/`MomentsLane`, `timeline inspect` CLI + strict parity, and `NLETimelineTests`; open live GUI checks tracked in [OPEN_ISSUES.md](../OPEN_ISSUES.md#workstream-3c-visual-nle-timeline-plan-62-stages-12)). Stage 3 (Unify wiring) remains owned by the separate Unify thread; Stage 4 (Composite wiring) waits for Plan 64 / Workstream D2 Milestone 3.

> **Ownership note (`AGENTS.md`):** The Unify engine and tab (`Sources/LuttyCore/Unify/`, `UnifyBrowser.swift`, `UnifyPanel.swift`, `UnifyWorkspace.swift`) are owned by the Unify thread (`UNIFY-RESUME.md`). The shared NLE data model (`Sources/LuttyCore/Timeline/`) and shared SwiftUI NLE component (`Sources/LuttyApp/Timeline/`) live in shared modules, while Stage 3 (Unify adapter & wiring) is coordinated and landed with the Unify thread.

## Why

Today Lutty’s editing timeline is split across thin single-purpose strips (`MomentsLane`, `TimelineEditor`, `AudioTimeline`) that show basic blocks and waveforms, while **Unify** shows only a flat tile storyboard (`UnifyStoryboard` in `UnifyBrowser.swift:41`) where transitions, applied styles/effects, pan-and-zoom framing, chapter durations, and audio ducking are reduced to tiny 1-line captions. Making one visual NLE timeline component — and bringing it into **Unify**, per-clip editing, and **Record › Composite** — lets users see the whole edit at a glance and interact directly with cuts, transitions, and effects wherever a tab needs a timeline.

---

## Experience

### Where it lives

- **Unify (`UnifyBrowser.swift`):** Adds a compact **Storyboard | Timeline** (and split **Both**) switcher in Unify’s toolbar alongside selection summary and playback controls. In **Timeline** (or **Both**), `NLETimelineView` sits directly beneath `UnifyPreview`, scaled accurately in time across the full reel.
- **Single-clip tabs (`Media`, `Styles`, `Picture`, `Audio`, `Text`):** Upgrades the tray’s timeline lanes (`WorkspaceTray.swift` / `TimelineEditor.swift` / `AudioTimeline.swift` / `MomentsLane.swift`) to use `NLETimelineView`’s rich lane renderers while preserving existing shortcuts, Rational Playhead behavior, and Plan 56/57 layout geometry.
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
| Music    | ▃▃▃▁▁▁▁▁▁▁▁▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▁▁▁▁▁▁▁▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▃▁▁▁▁▁▁▁▁▃▃▃▃▃▃▃▃▃   |
+---------------------------------------------------------------------------------------------+
                                             ▲ playhead
```

Key visual capabilities (configurable per tab via `NLETimelineCapabilities`):

1. **Zoomable time ruler & precision scrubbing:** Horizontal zoom slider / pinch-to-zoom / `Fit to View`, tick marks adapting cleanly from 1-frame to 10-second intervals, sticky clip headers when zoomed in, magnetic snapping toggle (cuts, moments, beat markers, playhead).
2. **Proportional Video / Segment Lane with Filmstrip Thumbnails & Trim Handles:**
   - Each clip, shot, or Unify segment renders at true edited duration (`width = duration × pixelsPerSecond`) with tiled filmstrip thumbnails (or blurred still / chapter-card preview), title/filename, duration pill, and lock/accent state.
   - Hovering an edge highlights trim handles; Unify’s Storyboard Tweaks (Plan 71) and per-clip splits surface directly on the bars.
3. **Interactive Transitions at Joins (`><`, `◇`):**
   - Adjacent segments/cuts render an unmistakable visual transition bowtie/bridge spanning the overlap or dip window (`Cut`, `Crossfade`, `Dip to Black`, `Dissolve`, `Slide`/`Wipe`, `Beat Cut`), labelled with transition type icon and exact duration (e.g., `0.5s`).
   - Clicking a transition badge opens its editor (kind, duration, curve) in the inspector or quick popover; dragging its handle adjusts duration interactively with undo.
4. **Visible Applied Effects Strip / Badges on Every Clip:**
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
