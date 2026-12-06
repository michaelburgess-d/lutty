# Keyframed Adjustments Over Time

> **UX overhaul follow-ons (6 Dec 2026):** [Plan 62](62-visual-nle-timeline-UI-NEXT.md) UX-081 retires double-click-to-delete on timeline shots (double-click never destroys; UXP-12). Keyframe interactions must not assume it.

Animate Picture sliders, style layer strength and masks, text overlays, and audio gain smoothly over video timelines using rational frame-accurate keyframes and easing presets. Keyframes live right next to every supported slider via a compact diamond toggle, surface on the timeline with both collapsed lane markers and an expandable Keyframe Lane, and evaluate identically in live preview, audio playback, frame grabs, and video export.

## Experience

Keep ⌥[ and ⌥] for keyframe navigation, ⌥K for the lane and ⌥⇧K for the selected parameter. The fallback for conflicting user overrides is the existing shortcut registry. Show master Gain as a labelled editable curve in the Keyframe Lane with a read-only line over the audio waveform. Plan 21’s music attenuation stays passive and plan 32’s transition shading stays behind both. Use plan 11’s existing focus parameter ID when both plans ship.

The shared timeline shows one video strip with shot labels and speed inside each segment, suggestions at source-mapped ticks, and transition controls at committed joins. Captions and Transcript open from the trailing menu and display timed cues in Text. The optional Keyframe Lane sits between video and audio. Use the same edited playhead and lane geometry. Keep Split/Delete and the trailing menu visible, and move contextual actions into that menu when width is limited. Selection determines ownership of Delete. Text fields and transcript selection take precedence when focused.

### Where it lives and why

Keyframing touches three surfaces that already exist in Lutty, adding zero top-level tabs:

1. **Inline diamond toggle on every keyframeable slider (Picture, Styles, Text, Audio inspectors).** Sits immediately beside the existing `SliderReset` button (`17×19 pt`) on video assets and is hidden on still photos so photo editing stays uncluttered. Clicking the diamond is the single obvious entry point: users never have to hunt for an "Enable Animation" mode in another panel.
2. **Summary diamonds on `TimelineEditor` and `AudioTimeline` (collapsed default).** When a video clip has keyframes, small 6 pt diamonds appear along the bottom edge of `TimelineEditor` (for Picture, Styles, Mask, and Text keyframes) and along the gain line of `AudioTimeline` (for Audio Gain keyframes). This shows at a glance where changes happen without adding height or interfering with cut selection.
3. **Collapsible dedicated Keyframe Lane (`KeyframeLaneView`) between `TimelineEditor` and `AudioTimeline`.** Clicking the diamond toggle in `TimelineEditor`'s leading rail (`◆` / `2` badge), double-clicking a summary diamond, or pressing `⌥K` expands a dedicated lane (`56 pt` single-track mode for the currently focused parameter, or `112 pt` multi-track list). Separating keyframe editing (select, drag, marquee-select, nudge, copy/paste, easing menu) into its own lane prevents gesture collisions with `TimelineEditor`'s existing click-to-select-segment and double-click-to-delete-segment interactions. `PreviewLayout` adds an optional `keyframeLaneHeight` parameter so the canvas, timeline, and filmstrip recalculate deterministically.

### Keyframeable parameters

Keyframing is available for video media only. Still photos keep static `Grade` values and hide keyframe controls.

| Domain | Parameters | Coordinate Space | Range / Units | Notes |
| --- | --- | --- | --- | --- |
| **Picture** (`PictureAdjustments`) | `exposure`, `brilliance`, `contrast`, `highlights`, `shadows`, `saturation`, `warmth`, `noiseReduction`, `sharpness`, `vignette` | Source time | Same as static slider ranges (`-4...4` EV, `-1...1`, `0...1`) | All 10 Picture sliders supported. |
| **Style Layer** (`StyleLayerDecision`) | `strength`, `maskOffsetX`, `maskOffsetY`, `maskFeather`, `textureGlow`, `textureGrain` | Source time | `strength: 0...1`, `maskOffsetX/Y: -1...1` (normalized frame width/height), `maskFeather: 0...0.25` (fraction of short edge), `texture: 0...1` | Mask position & feather transform the cached brush mask on GPU without duplicating stroke arrays. |
| **Text Overlay** (`TextOverlay`) | `position` (`positionX`, `positionY` paired), `opacity`, `scale` (`scaleX`, `scaleY` paired) | Edited time | `position: -0.5...1.5`, `opacity: 0...1`, `scale: 0.125...8.0` | Paired X/Y tracks share one Position diamond in `TextPanel` and move together when dragged on the canvas. |
| **Audio** (`AudioEdits`) | `gainDB` | Source time | `-24.0...12.0` dB (plus `-∞` / mute when `gainDB == -24`? No—strictly `-24...+12 dB`, or extended floor `-60 dB` for clean fade-to-silence: use `-60...12 dB` for animated gain envelope while keeping static slider `-24...12 dB` with a `"Fade to silence (-60 dB)"` preset) | Composes cleanly with `normalizeLoudness` and cut boundary fades. |

*Decision on audio fade-to-silence:* Static `AudioEdits.gainRange` stays `-24...12 dB` for backward compatibility, while animated `gainDB` keyframes permit `-60...12 dB` (with a visual tick at `-24 dB` and `-60 dB` treated as `-∞` smooth mute below `-59.5 dB`) so users can build true music ducking and fade-outs without needing a separate volume parameter.

### Primary workflow

1. User opens a video clip in **Picture** (`⌘3`) and parks the playhead at `00:01.00`.
2. User clicks the hollow diamond (`◇`) beside the **Exposure** slider (or presses `K` while Exposure is focused). The diamond turns solid accent blue (`◆`), recording a keyframe at `00:01.00` with the current value (`0.00 EV`), and the **Exposure** track appears in the collapsed timeline summary (and in the Keyframe Lane if expanded).
3. User moves the playhead to `00:03.00` (using transport scrub, `.` / `,`, or `J`/`K`/`L`). The Exposure diamond shows an outlined animated indicator (`◈`) flanked by compact `<` and `>` jump buttons.
4. User drags **Exposure** to `+1.20 EV`. Because animation is active on Exposure, Lutty automatically inserts a second keyframe at `00:03.00` with the default **Ease In-Out** curve and turns the diamond solid (`◆`).
5. User scrubs between `00:01.00` and `00:03.00`: the slider thumb, numeric readout, viewer image, and live scopes smoothly follow the interpolated curve.
6. User opens the Keyframe Lane (`⌥K`), drags the `00:03.00` diamond to `00:02.15`, right-clicks it, and switches easing to **Ease Out** (or **Linear** / **Hold**).
7. User exports from **Export** (`⌘5`). Every exported video frame and audio buffer evaluates the exact same rational keyframe curves as live preview.

### Secondary workflows

- **Animating a painted mask across a moving subject:** In **Styles** (`⌘2`), user paints a brush mask on a style layer, enables the **Mask Position** diamond (`◇`) in `StyleLayerControls`, scrubs forward, and drags the mask overlay handle on the viewer (or nudges X/Y sliders) to track the subject across the shot. Clicking the **Mask Feather** diamond softens the mask edge mid-shot.
- **Lower-third text slide & fade:** In **Text** (`⌘4`), user adds a Text overlay spanning `00:02.00–00:07.00`, clicks the **Opacity** diamond at `00:02.00` (`0%`), steps forward 12 frames (`00:02.12`) and sets `100%`, and keyframes **Position** from `(0.50, 0.08)` to `(0.50, 0.14)` with **Ease Out**.
- **Audio ducking under speech:** In **Audio** (`⌘0`), user turns on the **Gain** diamond, drops keyframes around a voice segment (`0 dB → -14 dB → -14 dB → 0 dB`), and sees the gain envelope polyline drawn directly over the stereo waveform in `AudioTimeline` (dragging nodes in the expanded Keyframe Lane).
- **Automation & Batch reuse:** User starts **Automation** recording, applies an exposure fade-in (`0%` → `10%` of clip) and audio fade-out (`90%` → `100%` of clip), and saves the workflow. When applied to a batch of 10 clips of different lengths in **Batch** (`⌘6`), normalized-progress replay scales the fade points cleanly to each clip's duration.
- **CLI-driven animation:** Scripts add ramps via `lutty-cli keyframe set clip.mp4 --param picture.exposure --at 0.0 --value -1.0 --easing ease-in-out` and verify pixel/audio parity via `lutty-cli export frame` and `lutty-cli export video`.

### Controls, layout, defaults, and states

#### Inspector slider row (`SliderReset` + Keyframe toggle)

Static (animation off, video asset):
```
Exposure                                   0.00 EV
━━━━━━━━━━━━━━━━━━●━━━━━━━━━━━━━━━━━━  [◇] [↺]
```

Animated, playhead between keyframes (`◈` active curve) with prev/next jump:
```
Exposure                                  +0.64 EV
━━━━━━━━━━━━━━━━━━━━━━━━●━━━━━━━━━━━━ [< ◈ >] [↺]
```

Animated, playhead directly on a keyframe (`◆` filled accent `#72A6FF`):
```
Exposure                                  +1.20 EV
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━●━━━━━━ [< ◆ >] [↺]
```

Clicking `◆` while parked on a keyframe removes that keyframe (if it was the last keyframe on the track, animation turns off and the static value remains at the current value). Option-clicking the diamond clears all keyframes on that parameter (one undoable transaction).

#### Timeline lanes (collapsed summary vs expanded Keyframe Lane)

Collapsed (default height: `TimelineEditor` 40 pt + `AudioTimeline` 58 pt — unchanged):
```
┌─ Video [◆ 3] ┬──────────────────────────────────────────┬─ 00:04.12 ─┐
│  Cut lane    │ ████████████│███████████████████████████ │ [Split][⌫] │
│              │    ◆        │    ◆           ◆           │            │
├─ Audio ──────┼──────────────────────────────────────────┼────────────┤
│  Waveform    │ ▁▃▇▅▃──◆───────────◆──▅▇█▅▃▁▁▁▁▁▁▁▁▁▁▁  │  -6.0 dB   │
└──────────────┴──────────────────────────────────────────┴────────────┘
```

Expanded Keyframe Lane (`56 pt` single-track or `112 pt` multi-track, slotted between Video and Audio):
```
┌─ Video [◆ 3] ┬──────────────────────────────────────────┬─ 00:04.12 ─┐
│  Cut lane    │ ████████████│███████████████████████████ │ [Split][⌫] │
├─ Keyframes ──┼──────────────────────────────────────────┼────────────┤
│ Exposure   ▾ │ ──◇━━━━━━━━━◆═══════════════◆────────── │ [Ease IO▾] │
│ Layer 1 Str  │ ──────◆━━━━━━━━━━━━━◆────────────────── │ [+◆] [×]   │
├─ Audio ──────┼──────────────────────────────────────────┼────────────┤
│  Waveform    │ ▁▃▇▅▃──◆───────────◆──▅▇█▅▃▁▁▁▁▁▁▁▁▁▁▁  │  -6.0 dB   │
└──────────────┴──────────────────────────────────────────┴────────────┘
```
(Diamonds on a selected track show a subtle sparkline/curve connecting them; selected diamonds highlight in `#72A6FF` with white outline; `Hold` segments render as flat step lines.)

#### Control inventory

| Control | Placement | Default | States | Shortcut (`ShortcutAction`) | Accessibility Name |
| --- | --- | --- | --- | --- | --- |
| Parameter Keyframe Toggle | Right of every keyframeable slider (video only) | Off (`◇`) | Off (`◇`), On Keyframe (`◆`), Interpolated (`◈`), Disabled on Gap | `toggleKeyframe` (`⌥⇧K`, scope `.video`) | `Keyframe <Parameter>` |
| Previous / Next Keyframe | Flanking `<` `>` next to active diamond & Keyframe Lane header | Hidden until animated | Enabled, Disabled (at first/last keyframe) | `previousKeyframe` (`⌥[`), `nextKeyframe` (`⌥]`) — scope `.video` | `Previous Keyframe`, `Next Keyframe` |
| Keyframe Lane Toggle | Leading rail badge on `TimelineEditor` (`◆ N`) | Collapsed | Collapsed, Expanded (1-track), Expanded (All tracks) | `toggleKeyframeLane` (`⌥K`, scope `.video`) | `Toggle Keyframe Lane` |
| Track Selector | Leading column of `KeyframeLaneView` | Active/last-edited track | Single track, All animated tracks (`N`) | None | `Keyframe Track Filter` |
| Easing Picker | Trailing rail of `KeyframeLaneView` & diamond right-click menu | `Ease In-Out` | `Ease In-Out`, `Linear`, `Ease In`, `Ease Out`, `Hold` | None | `Keyframe Easing` |
| Delete Selected Keyframes | Keyframe Lane trailing `×` / keyboard | Disabled | Enabled when ≥ 1 diamond selected | `deleteKeyframes` (`⌫` / `⌦`, scope `.keyframeSelection`) | `Delete Selected Keyframes` |
| Copy / Paste Keyframes | Diamond right-click menu & Edit menu | Standard | Copies selected diamonds preserving relative rational offsets | `⌘C` / `⌘V` when Keyframe Lane focused | `Copy Keyframes`, `Paste Keyframes` |

All shortcuts live in `Shortcuts.swift`, avoid conflicts with existing bindings (`[` / `]` are `slower`/`faster`, so `⌥[` / `⌥]` are free; `K` is `stop`, so `⌥K` / `⌥⇧K` are free), and use `ShortcutProfile.init(from:)` conflict guards.

#### Easing presets

| Preset | Identifier | Mathematical Curve ($u \in [0, 1]$) | Typical Use |
| --- | --- | --- | --- |
| **Ease In-Out** (default) | `easeInOut` | Cubic Bézier $(0.42, 0), (0.58, 1)$ | Smooth exposure ramps, mask moves, text slides |
| **Linear** | `linear` | $f(u) = u$ | Constant-speed pan, steady audio fade, technical ramps |
| **Ease In** | `easeIn` | Cubic Bézier $(0.42, 0), (1.0, 1)$ | Accelerating exit or build-up |
| **Ease Out** | `easeOut` | Cubic Bézier $(0, 0), (0.58, 1)$ | Decelerating arrival (lower-third settling into place) |
| **Hold** | `hold` | $f(u) = 0$ for $u < 1$, $1$ at $u = 1$ | Instant cut-to-grade or beat-synced snap |

#### Empty, gap, failure, and slow-machine states

- **Still photo selected:** Keyframe diamonds and the Keyframe Lane toggle are hidden; `grade.keyframes` is ignored (`evaluated(at:)` returns `self`).
- **Video with zero keyframes:** `TimelineEditor` shows a subtle muted `◇` button in its leading rail; expanding the lane shows `"Click ◇ beside any Picture, Style, Text, or Audio slider to animate over time."`
- **Playhead inside a retained gap:** Picture, Style, and Audio keyframe buttons and sliders disable with tooltip `"Playhead is in a removed gap"`; Text overlay keyframes remain editable if an overlay spans the gap.
- **Orphaned track (style layer or text overlay deleted):** Deleting a style layer or text overlay removes its associated tracks in the same `EditHistory` transaction, so Undo restores both the layer/overlay and all of its keyframes intact.
- **Slow machine / complex animated mask + 4K:** Animated mask position/feather uses GPU `CGAffineTransform` + separable `CIGaussianBlur` on the cached 1024 px mask bitmap (never re-running CPU stroke rasterization), and animated text opacity uses `CIColorMatrix` on the cached CoreText glyph bitmap. Scrubbing stays ≤ 16 ms per frame.

### Integration across Lutty

- **History (`EditHistory`):** Every keyframe add, move, delete, easing change, or slider auto-keyframe commits a normal `EditHistoryChange` (coalesced within 650 ms while dragging a slider or dragging a diamond on the timeline, matching `EditHistory.record(..., coalescingKey:)`). Selective undo uses the owning domain scope (`EditScope.picture`, `.styles`, `.text`, `.audio`, or `.timeline` for multi-domain drags) and registers conflict coupling with `.timeline` and the owning domain so selective undo cannot orphan a layer or desync a cut.
- **Automation (`AutomationWorkflow`):** Keyframe steps record as `AutomationStep.keyframes(...)` with a time-basis setting defaulting to **Normalized Progress (`0.0...1.0`)** of active clip duration (overrideable per step to **Fixed Seconds** or **Offset from End** in `AutomationPanel`). This makes recorded fade-ins, fade-outs, and ramps portable across clips of arbitrary duration.
- **Portable Edit Recipe (`PortableEditRecipe`):** Adds an optional `RecipeGroup.keyframes` group (omitted when `grade.keyframes.isEmpty` so existing recipes stay unchanged). Includes both rational timestamps and normalized progress metadata so recipes import cleanly onto same-length or different-length media.
- **Batch (`BatchPanel`):** Copying/applying a grade in Batch copies its `keyframes` (remapping normalized progress when target clip duration differs by > 1 frame, or keeping exact source times when matching the same source clip).
- **Export (`VideoExport`, `ProductionExport`, `FrameCapture`):** Full pixel- and sample-level parity; `FrameCapture` ("Save Frame" / "Copy Frame") evaluates `grade.evaluated(at:)` at the current playhead `CMTime`.
- **Help Tutorials (`TutorialGuide`):** Add `"animate-with-keyframes"` tutorial anchored to the Exposure diamond, Keyframe Lane, and Easing menu.
- **Settings (`LuttySettings` › Tools):** Add default easing preset (`Ease In-Out` default) and auto-expand Keyframe Lane on first keyframe (`true` default).

### Latency targets

- Evaluating 20 active animated tracks for one frame: **< 10 µs** CPU (binary search + closed-form cubic Bézier).
- Dragging a keyframe diamond or animated slider at 4K: **≤ 16 ms** viewer frame update (zero CPU stroke/glyph re-rasterization).
- Audio gain envelope evaluation per 512-sample tap callback: **< 15 µs** CPU, zero clicks/zipper noise.

## Model and platform

No machine learning models are used. Keyframes build on Apple's deterministic media timing and audio/GPU frameworks on macOS 14+:

| Component | Apple API | Source / Documentation | Availability & Notes |
| --- | --- | --- | --- |
| Rational time & frame alignment | `CoreMedia` `CMTime`, `CMTimeRange`, `CMTimeCompare`, `CMTimeConvertScale` | [`CMTime`](https://developer.apple.com/documentation/coremedia/cmtime) | macOS 14+. Uses exact 64-bit integer numerator + 32-bit timescale (e.g., `24000` for a 1001/24000 frame duration) aligned with the in-flight rational timeline baseline. Zero floating-point drift on 29.97/23.976 fps clips. |
| Live audio gain envelope | `MediaToolbox` `MTAudioProcessingTap` (already used by `AudioPlayerTap` in `AudioEditing.swift`) | [`MTAudioProcessingTap`](https://developer.apple.com/documentation/mediatoolbox/mtaudioprocessingtap) | macOS 14+. Tap process callback receives exact `CMTimeRange` for each buffer, allowing sample-accurate gain envelope evaluation shared directly with `VideoExport`'s `AudioPipe`. |
| GPU mask & text animation | Core Image `CGAffineTransform`, `CIGaussianBlur`, `CIColorMatrix` | [`CIImage`](https://developer.apple.com/documentation/coreimage/ciimage) | macOS 14+. Eliminates CPU rasterization when animating mask position/feather or text opacity/position/scale. |

## Implementation

Resolve kept spans, gaps, per-segment speed and freezes first. Resolve joins and edited overlap windows second. A sample in a crossfade has two segment IDs, two source times and weights. Use that full mapping for picture, shot grades, masks and audio. The single-time UI and caption projection switch to the incoming side at the midpoint, with incoming winning ties. Use half-open rational ranges. Keep audio gains and picture/style keyframes source-timed per branch. Ordinary text overlays are edited-time items and remap by stable segment ID and source anchor on duration edits, in the same transaction. Captions persist source-timed tokens, reproject through the final mapping and omit deleted handles and remain hidden across gaps and silent freezes. Source-time analyses and shot boundaries remain immutable when speed or joins change.

### Data model and rational storage (`Sources/LuttyCore/Keyframes.swift`)

```swift
public struct KeyframeTime: Codable, Hashable, Comparable, Sendable {
    public var value: Int64
    public var timescale: Int32

    public var cmTime: CMTime { CMTime(value: value, timescale: timescale) }
    public var seconds: Double { Double(value) / Double(timescale) }
    // Exact cross-multiplied Int128 comparison for Comparable; canonicalized on insert.
}

public enum KeyframeEasing: String, Codable, CaseIterable, Sendable {
    case easeInOut, linear, easeIn, easeOut, hold
}

public struct KeyframePoint: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var time: KeyframeTime
    public var value: Double
    public var easing: KeyframeEasing // applies to the outgoing segment [self, next]
}

public enum KeyframeTimeSpace: String, Codable, Sendable {
    case source // media-locked: Picture, StyleLayer, Audio
    case edited // timeline-locked: TextOverlay
}

public enum KeyframeParameter: Codable, Hashable, Sendable {
    case picture(PictureField)
    case styleLayer(id: UUID, field: StyleLayerField)
    case textOverlay(id: UUID, field: TextOverlayField)
    case audio(AudioField)

    public var timeSpace: KeyframeTimeSpace { ... }
    public var clampRange: ClosedRange<Double> { ... }
}

public struct KeyframeTrack: Codable, Equatable, Sendable {
    public var parameter: KeyframeParameter
    public var points: [KeyframePoint] // invariant: strictly ascending by `time`, deduplicated per frame
}

public struct KeyframeSet: Codable, Equatable, Sendable {
    public var tracks: [KeyframeTrack] = []
    public var isEmpty: Bool { tracks.isEmpty }
}
```

- **`Grade` (`Sources/LuttyCore/Grade.swift`):** Add `public var keyframes = KeyframeSet()` with backward-compatible `Codable` decoding (`decodeIfPresent` defaulting to `KeyframeSet()`).
- **Frame-grid snapping:** When adding/moving keyframes in the UI, `KeyframeTime` snaps to the asset's rational frame duration (e.g., `1001/24000`, `1/30`, `1001/60000`) using the `FrameRate` / rational timeline timescale (use the natural denominator or an exact common multiple; round-trip frames 1 and 3 at 24000/1001 fps) so two keyframes can never land 0.0001 s apart on the same video frame. Audio gain keyframes snap to `1/600` s (1.67 ms, or frame grid when Shift is not held) for tight ducking ramps.
- **Interpolation math (`KeyframeTrack.evaluate(at: KeyframeTime) -> Double`):**
  - Empty track: returns `nil` (caller keeps static `Grade` value).
  - `t <= points[0].time`: returns `points[0].value`.
  - `t >= points.last!.time`: returns `points.last!.value`.
  - Binary search finds segment `[a, b]` with $a.\text{time} \le t < b.\text{time}$.
  - Compute normalized $u = (t - a.\text{time}) / (b.\text{time} - a.\text{time})$ in `Double` using exact rational subtraction.
  - For `.hold`, return `a.value`; for `.linear`, return `a.value + (b.value - a.value) * u`; for `.easeInOut` / `.easeIn` / `.easeOut`, solve the 1D cubic Bézier $x(s) = u$ via 4 Newton-Raphson iterations (guaranteed monotonic since $x_1, x_2 \in [0, 1]$, error $< 10^{-7}$) and return $a.\text{value} + (b.\text{value} - a.\text{value}) \cdot y(s)$. Clamp final result to `parameter.clampRange`.

### Interaction with timeline edits, speed, and transitions

Because `TimelineEdits` maps `editedTime ↔ sourceTime` on rational `CMTime` boundaries, every timeline operation follows deterministic rules:

| Timeline Operation | Source-Time Tracks (`Picture`, `StyleLayer`, `Audio`) | Edited-Time Tracks (`TextOverlay`) |
| --- | --- | --- |
| **Split (`B`)** | No mutation needed. Keyframes stay anchored to exact source frames; zero jump across the split. | No mutation needed. Overlay spans edited time smoothly across the split. |
| **Ripple Delete** | Keyframes inside the deleted source range become dormant (kept in `KeyframeSet` so Undo or restoring cuts brings them back losslessly; omitted during export). Keyframes after the deleted range automatically shift earlier in edited time without modifying stored source timestamps. At the cut seam (`segment[i].end` → `segment[i+1].start`), each segment evaluates at its own `sourceTime`, so a curve passing across a removed middle section picks up at the exact source-time value of the incoming frame rather than warping the ramp speed. | If an overlay starts after the ripple-deleted edited range, its `start`/`end` and its `TextOverlay` keyframes shift earlier by the deleted duration in the same transaction; keyframes inside the deleted range clamp to the seam. |
| **Retained Gap (non-ripple delete)** | During a gap, `sourceTime(at:sourceDuration:)` is `nil`: video renders black and audio is silenced; picture/style/audio keyframes are not evaluated. | If a `TextOverlay` spans the gap, its keyframes continue evaluating on `editedTime` normally. |
| **Reset Cuts** | All dormant keyframes inside previously deleted ranges immediately reactivate at their original source frames. | Text keyframes stay valid on edited time. |
| **Playback Shuttle (`0.1×`–`8×`) & Reverse** | Preview evaluates `grade.evaluated(at: sourceTime, editedTime: editedTime)` per presented frame; reverse and variable-speed shuttle follow every curve accurately. | Same—evaluates at current `editedTime`. |
| **Clip Speed Change / Time-Remap (plan 42)** | Source-timed picture, mask and audio curves follow the footage. | With Retime Overlays on, remap title keys and endpoints together by their source anchor. With it off, keep both at their original edited times. |
| **Transitions (plan 32)** | During a transition overlap between outgoing segment $A$ and incoming segment $B$, `GradeEngine` evaluates $A$ at its outgoing handle's `sourceTime` and $B$ at its incoming handle's `sourceTime` independently, then composites the transition; audio gain envelopes evaluate independently per side before equal-power crossfade. | Text overlays render above the transition in edited time. |

### Evaluation, render parity, and GPU cache updates

1. **`Grade.evaluated(at sourceTime: CMTime?, editedTime: CMTime?) -> Grade`** (`Sources/LuttyCore/Keyframes.swift`):
   - Fast path: `if keyframes.isEmpty { return self }` (zero overhead for non-keyframed clips and all stills).
   - Returns a copy of `Grade` with evaluated `picture`, `styleLayers` (`strength`, `maskOffset`, `maskFeather`, `texture`), `textOverlays` (`position`, `opacity`, `scaleX`, `scaleY`), and `audio.gainDB` populated for that instant, and clears `keyframes` on the evaluated snapshot so downstream rendering stays pure.
2. **GPU mask transform & feather (`Sources/LuttyCore/StyleLayers.swift`):**
   - Add optional `maskOffsetX: Double?`, `maskOffsetY: Double?`, `maskFeather: Double?` to `StyleLayerDecision` (default `nil` = `0`, backward-compatible JSON).
   - Keep `StyleMaskCache` keyed strictly on `(layer.id, width, height, strokes)` so the CPU brush rasterization runs **once** and stays hot in cache during animated playback.
   - Apply `maskOffsetX`/`maskOffsetY` as a GPU `CGAffineTransform(translationX: dx * extent.width, y: dy * extent.height)` (clamping outside mask extent to `0.0` transparent black, not `.clampedToExtent()` edge-smear!) and apply `maskFeather > 0` via GPU `CIGaussianBlur` with `inputRadius = maskFeather * min(extent.width, extent.height)` cropped to `extent`.
3. **GPU text opacity (`Sources/LuttyCore/TextOverlay.swift`):**
   - Change `OverlayGlyphs.image(_:bounds:)` to rasterize CoreText glyphs at `overlay.color` with `opacity = 1.0` (removing `opacity` from `RasterKey`!).
   - In `GradeEngine.compositeText(...)`, multiply the cached glyph `CIImage` alpha by `overlay.opacity` using `CIColorMatrix` (`inputAVector: CIVector(x: 0, y: 0, z: 0, w: opacity)`). Animating text fade-in/fade-out then achieves 100% CoreText cache hits at 60 fps.
4. **Viewer, Frame Capture, and Video Export parity:**
   - `Viewer.swift`: `RenderKey` adds `evaluatedGradeHash` (or quantized `sourceTime`/`editedTime` when `!grade.keyframes.isEmpty`). `ViewerRenderFrame.image(using:)` calls `let resolved = grade.evaluated(at: sourceTime, editedTime: editedTime)` before `engine.render(source, with: resolved, at: editedSeconds)`.
   - `FrameCapture.swift`: calls `grade.evaluated(at: sourceTime, editedTime: editedTime)` before rendering.
   - `VideoExport.swift`: in `append(_:at:...)`, pass the exact rational `CMTime` `sourceTime` and `editedTime` into `grade.evaluated(at: sourceTime, editedTime: editedTime)` before `ProductionExport.render(...)`.
5. **Sample-accurate Audio Gain Envelope parity (`AudioProcessing.swift`, `AudioEditing.swift`, `VideoExport.swift`):**
   - Add `AudioGainEnvelope` (`Sendable` immutable snapshot of the sorted `audio.gainDB` keyframe track + timeline source-time mapping).
   - Evaluate the gain envelope on the absolute output sample clock before the true-peak limiter. Anchor smooth ramp subdivisions to fixed 64-sample boundaries and split again at every authored discontinuity. A Hold retains its previous gain through the sample before the change and uses the new value at the change. Callback boundaries never restart a ramp.
   - `AudioPlayerTap` (`AudioEditing.swift`) supplies the buffer's `CMTime` start from `MTAudioProcessingTap` + playback offset; `VideoExport.swift` `AudioPipe` supplies the exact export buffer `CMTime` start. Both run the identical `AudioProcessor` code path, guaranteeing preview/export parity and zero zipper artifacts.
   - Interaction with `normalizeLoudness`: loudness measurement measures the clip's integrated LUFS with static EQ/voice/channel settings (existing `AudioEdits.loudnessSource`), then applies the loudness offset *plus* the keyframed `gainDB` envelope so user-authored fades and ducking are preserved instead of fought by auto-normalization.

### Persistence, History, Automation, and Recipes

- **`Sources/LuttyApp/LibraryStore.swift` & `Sources/LuttyCLI/Workspace.swift`:** `Grade.keyframes` encodes automatically inside `LibrarySnapshot.Edit` JSON and CLI `Decision` JSON (`encodeIfPresent` / omitted when empty for zero churn on existing workspaces).
- **`Sources/LuttyCore/EditHistory.swift`:** Add `Field.keyframes` to `EditHistoryChange`. Map its `EditScope` by inspecting which parameter domains changed (`.picture`, `.styles`, `.text`, `.audio`, or `.timeline` if multiple). In `MediaPatch.conflicts`, mark `.keyframes` as conflicting with `.timeline` and with the same parameter domain's static field (`.picture`, `.styles`, `.text`, `.audio`).
- **`Sources/LuttyCore/AutomationWorkflow.swift`:** Add `AutomationKeyframeChange` supporting `.normalized` (default), `.absoluteSeconds`, and `.fromEndSeconds` time anchors.
- **`Sources/LuttyCore/PortableEditRecipe.swift`:** Add `RecipeGroup.keyframes` with `KeyframeRecipeTrack` storing both rational time and normalized progress.
- **`Sources/LuttyCore/PreviewLayout.swift`:** Add `keyframeLaneHeight: CGFloat = 0` parameter to `PreviewLayout.init(...)` so `videoControls = video ? Self.videoShelfHeight + keyframeLaneHeight : 0`.

### New UI files (`Sources/LuttyApp/`)

- **`KeyframeControls.swift`:** Reusable `KeyframeSliderRow` / `.keyframeControl(...)` modifier composing cleanly with `SliderReset.swift` (`◇` / `◆` / `◈` + `<` `>` jump buttons + Option-click clear).
- **`KeyframeLaneView.swift`:** Collapsible timeline lane matching `TimelineLaneLayout` (`leading: 70`, `trailing: 108`, `inset: 10`) and sharing `TimelineMarker` playhead geometry; supports drag, Shift-multi-select, marquee box select, frame snapping, curve preview line, right-click easing menu, and copy/paste.
- **`KeyframeSummaryOverlay.swift`:** Lightweight 6 pt diamond strip overlaid along the bottom of `TimelineEditor` and gain curve polyline overlaid on `AudioTimeline`.

## CLI contract

Consistent with `CLI.md` (`{ "version": 1, "ok": true, "result": ... }`):

- **`lutty-cli keyframe list <media> [--param <param-id>]`**
  Lists all keyframe tracks and points with both rational `{value, timescale}` and `seconds`.
- **`lutty-cli keyframe set <media> --param <param-id> --at <seconds|num/den> --value <number> [--easing ease-in-out|linear|ease-in|ease-out|hold] [--layer <uuid-or-index>] [--overlay <uuid-or-index>]`**
  Inserts or updates a keyframe on the specified parameter (e.g., `picture.exposure`, `style.strength`, `style.maskOffsetX`, `style.maskOffsetY`, `style.maskFeather`, `text.positionX`, `text.positionY`, `text.opacity`, `audio.gainDB`). Returns the updated track JSON:
  ```json
  {
    "version": 1,
    "ok": true,
    "result": {
      "media": "/abs/path/Lavender-Rec709.mp4",
      "parameter": "picture.exposure",
      "timeSpace": "source",
      "points": [
        { "id": "...", "time": { "value": 0, "timescale": 60000 }, "seconds": 0.0, "value": -1.0, "easing": "ease-in-out" },
        { "id": "...", "time": { "value": 120000, "timescale": 60000 }, "seconds": 2.0, "value": 0.5, "easing": "ease-in-out" }
      ]
    }
  }
  ```
- **`lutty-cli keyframe easing <media> --param <param-id> --at <seconds|num/den> --easing <preset>`**
- **`lutty-cli keyframe remove <media> --param <param-id> --at <seconds|num/den>`**
- **`lutty-cli keyframe clear <media> [--param <param-id>]`**
- **`lutty-cli keyframe evaluate <media> --at <edited-seconds|num/den>`**
  Returns the exact evaluated parameter dictionary at `editedTime` (resolving `TimelineEdits` source mapping), useful for headless regression scripts.
- **`lutty-cli edit recipe export|apply`** gains `--include keyframes` / `--keyframes-timing normalized|exact`.
- **`lutty-cli ui action`** additions:
  - `keyframes.toggle-lane`, `keyframes.toggle-at-playhead <param-id>`, `keyframes.next`, `keyframes.previous`, `keyframes.set-easing <preset>`, `keyframes.delete-selected`.
- **`lutty-cli view layout`** includes `keyframeLaneExpanded` and `keyframeLaneHeight`.

## Verification

### Unit and integration tests (`Tests/LuttyCoreTests/KeyframesTests.swift`)

1. **Rational `CMTime` arithmetic & Codable round-trip:** Verify 23.976 fps (`1001/24000`), 29.97 fps (`1001/30000`), and 60 fps (`1/60`) frame timestamps round-trip through JSON with zero drift and exact `Comparable` ordering across mixed timescales.
2. **Easing accuracy & monotonicity:** For all 5 presets (`linear`, `easeInOut`, `easeIn`, `easeOut`, `hold`), sample 100 points across `[0, 1]`. Assert exact endpoints `f(0) == a`, `f(1) == b`, strict monotonicity for non-Hold ascending/descending segments, a constant Hold interior until its right endpoint, `easeInOut(0.5) == (a + b) / 2 ± 1e-4`, and `hold(0.9999) == a`.
3. **Timeline edit interaction tests:**
   - *Split:* Split a clip mid-ramp; assert evaluated values at `cut - 1 frame`, `cut`, and `cut + 1 frame` match the unsplit clip to `< 1e-6`.
   - *Ripple delete:* Ripple-delete `[1.0s, 2.0s]` on a clip with exposure keyframes at `0.0s`, `1.5s`, `3.0s`; assert `editedTime = 1.0s` evaluates the incoming `sourceTime = 2.0s` seamlessly, and Undoing the ripple delete restores the `1.5s` keyframe intact.
   - *Retained gap:* Assert `sourceTime` is `nil` in gap, picture/audio keyframes suspend, and a spanning `TextOverlay` opacity ramp still evaluates across the gap.
4. **Preview-vs-export video parity (`Samples/Media/SLog3-Cine-MovingChart.mp4` & `Samples/Extra/Lavender-Rec709.mp4`):** Keyframe `picture.exposure` (`-1.0 → +1.0`), `style.strength` (`0.0 → 1.0`), `style.maskOffsetX` (`-0.2 → +0.2`), and `text.opacity` (`0.0 → 1.0`). Export video via `VideoExport` and render matching frames via `GradeEngine` (`ViewerRenderFrame` path) at 5 timestamps; assert mean pixel error matches the codec compression ceiling (PSNR **≥ 44 dB** for ProRes 422 / **≥ 38 dB** for HEVC, and bit-exact `< 1e-4` float error pre-encoder between `ViewerRenderFrame` and `ProductionExport.render`).
5. **Preview-vs-export audio parity (`Samples/Extra/Lavender-Stereo-Demo.mp4`):** Keyframe `audio.gainDB` (`0 dB → -18 dB → -60 dB → 0 dB`). Process through `AudioProcessor` using tap chunks of 63, 65 and 512 samples, including a Hold change inside a 64-sample interval, vs `VideoExport` `AudioPipe` chunks (4096 samples); assert output waveforms match within **-90 dBFS** max sample difference and check the gain immediately before and at the authored Hold change.
6. **GPU cache hit tests during animation:** Animate `style.maskOffsetX` and `style.maskFeather` across 30 frames and verify `StyleMaskCache` CPU `draw()` count stays at **1**; animate `text.opacity` across 30 frames and verify `OverlayGlyphs` CoreText rasterization count stays at **1**.
7. **History, Automation, and Recipe tests:** Verify selective undo/redo of Picture keyframes vs Timeline cuts triggers expected conflict rules; record a normalized-progress exposure + audio fade workflow and replay onto two clips of different lengths (e.g., 4 s and 10 s), verifying timestamps scale proportionally.
8. **Performance & UI layout tests:** Benchmark 10,000 evaluations of 20 animated tracks (< 0.01 ms per frame). Run `lutty-cli ui action keyframes.toggle-lane`, assert `view layout` reports valid non-zero `canvasHeight`, `keyframeLaneHeight`, and `filmstripHeight`, and capture `ui screenshot` fixtures for Picture slider diamonds and expanded Keyframe Lane.

## Stages

1. **Stage 1 — Core Rational Keyframes, Easing & Evaluation (`LuttyCore`, `LuttyCLI`):** Add `Keyframes.swift` (`KeyframeTime`, `KeyframeEasing`, `KeyframeTrack`, `KeyframeSet`, `Grade.evaluated(at:editedTime:)`), persistence in `Grade`/`LibraryStore`/`Decision`, CLI `keyframe` commands, and math/timeline unit tests.
2. **Stage 2 — Video Render, Mask/Text GPU Cache Optimization & Export Parity (`LuttyCore`, `LuttyApp`):** Add `maskOffsetX/Y`/`maskFeather` GPU transform/blur in `StyleLayers.swift`, GPU alpha modulation in `TextOverlay.swift`, wire `Grade.evaluated(at:editedTime:)` into `Viewer.swift`, `FrameCapture.swift`, and `VideoExport.swift`, and add pixel parity + cache hit tests.
3. **Stage 3 — Audio Gain Envelope Parity (`LuttyCore`):** Implement `AudioGainEnvelope` and 64-sample de-zippered sub-block ramping in `AudioProcessing.swift`, wire into `AudioPlayerTap` (`AudioEditing.swift`) and `AudioPipe` (`VideoExport.swift`), and verify sample-level parity on `Lavender-Stereo-Demo.mp4`.
4. **Stage 4 — Inspector Diamond Controls & Timeline Keyframe Lane UX (`LuttyApp`, `LuttyCore`):** Add `KeyframeControls.swift` next to `SliderReset` in `PicturePanel`, `StylesPanel`/`StyleLayerControls`, `TextPanel`, and `AudioPanel`; add summary diamonds to `TimelineEditor` / `AudioTimeline`, expandable `KeyframeLaneView`, `PreviewLayout` update, shortcuts, and `ui action` support.
5. **Stage 5 — History, Normalized Automation, Portable Recipes, Batch & Tutorial (`LuttyCore`, `LuttyApp`, `LuttyCLI`):** Wire `EditHistory` conflict coupling, normalized-progress `AutomationStep`, `PortableEditRecipe` `keyframes` group, Batch copy/remap, Settings defaults, and the `"animate-with-keyframes"` Help tutorial.

## Risks and open questions

- **Multi-parameter keyframe clutter in `PicturePanel`:** Adding a diamond button beside all 10 Picture sliders adds 19 pt per row (fitting cleanly in the 378 pt inspector without shrinking slider track usability below ~180 pt), but showing `< ◆ >` jump buttons on *every* row simultaneously would steal width. Solution: show only the single 17 pt `◇` button when static, and show `< ◆ >` inline only on rows that actually have ≥ 1 keyframe (shrinking the slider track by 28 pt only on animated rows).
- **Direct canvas dragging of animated `StyleLayer` masks:** Currently `StyleBrushCanvas` only paints/erases strokes. Animating `maskOffsetX`/`maskOffsetY` works immediately via compact X/Y sliders in `StyleLayerControls`; adding an optional `"Move Mask"` drag mode on `StyleBrushCanvas` (Stage 4 polish) makes visual tracking much faster and should reuse the same `StyleLayer` mask transform fields.
- **Custom cubic Bézier curve editor:** The five easing presets (`Ease In-Out`, `Linear`, `Ease In`, `Ease Out`, `Hold`) cover > 95% of Lutty's grading and simple motion needs without turning the timeline into an After Effects graph editor. Storing `easing` as a `Codable` enum allows adding an optional `.custom(x1:y1:x2:y2:)` case later with zero schema break if power users request custom handle curves.
