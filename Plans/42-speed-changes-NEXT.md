# Timeline Speed Changes, Freeze Frames & High-FPS Conform

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [62](62-visual-nle-timeline-UI-NEXT.md) as UX-085, 086. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Lutty turns video speed from a playback-only preview shuttle into real, non-destructive timeline edits that render identically in the viewer and every video export. Users can change constant speed per timeline segment, insert freeze frames at the playhead, conform 100/120/240 fps camera footage into native 1:1 slow motion at 24/25/30 fps, and shape optional smooth speed ramps—with pitch-preserved audio time-stretching, optical-flow or blended slow-motion synthesis (building on [`Plans/40-frame-processing-LATER.md`](40-frame-processing-LATER.md)), and synchronized text/caption retiming.

## Experience

The shared timeline shows one video strip with shot labels and speed inside each segment, suggestions at source-mapped ticks, and transition controls at committed joins. Captions and Transcript open from the trailing menu and display timed cues in Text. The optional Keyframe Lane sits between video and audio. Use the same edited playhead and lane geometry. Keep Split/Delete and the trailing menu visible, and move contextual actions into that menu when width is limited. Selection determines ownership of Delete. Text fields and transcript selection take precedence when focused.

### Where it lives and why

Lutty already has two distinct places for time: the **Transport bar** (`TransportView.swift`) for temporary playback review speed, and the **Timeline lane** (`TimelineEditor.swift`) directly beneath it for committed cut/delete edits. Real speed edits live **on the Timeline lane** so users never confuse temporary review speed (`J/K/L` or the transport shuttle) with a committed export edit.

| Element | Location | Rationale |
|---|---|---|
| Segment speed badge & popover | **Timeline lane (`TimelineEditor.swift`)**: badge (`0.5×`, `2×`, `❄ 2.0s`, `Ramp`) directly on each segment pill; clicking the **Speed** button (`gauge.with.needle`) beside Split/Delete—or right-clicking a segment—opens an anchored **Segment Speed** popover | Keeps the timeline height compact (`PreviewLayout.videoLaneHeight`) with zero new top-level tabs; one click from selecting a cut segment. |
| Freeze Frame action | **Timeline lane** leading controls (`snowflake` icon beside Split/Delete) + segment context menu (`Insert Freeze Frame`) + shortcut (`⇧F`) | Instant one-click freeze at the playhead without leaving the viewer. |
| High-FPS Conform chip | Contextual pill in the **Timeline lane** trailing strip (appears automatically only when a video's native frame rate is ≥ 95 fps, e.g., `120 fps → Slow-Mo ▾`) | Surfaces the single most common action for 120/240 fps iPhone/Sony footage right when the clip opens; invisible on ordinary 24/30/60 fps clips. |
| Transport preview speed clarity | **Transport bar (`TransportView.swift`)**: tooltip clarifies `"Preview playback speed (not exported). Use the timeline Speed control to retime the clip."` | Eliminates the #1 ambiguity between review speed and exported speed. |
| Audio waveform sync | **Audio lane (`AudioTimeline.swift`)** | Waveform bins automatically stretch, compress, or go flat (silent) during freeze frames and muted high-speed segments, keeping visual A/V sync exact. |

### Primary workflow (slow-motion highlight + freeze frame to export)

1. The user opens a 30 fps action clip in **Media** (or any editing tab with the video lanes visible).
2. The user scrubs to `0:02.0`, presses `S` (or clicks **Split at Playhead**), scrubs to `0:04.0`, and splits again—isolating the 2-second highlight segment.
3. The user clicks the middle segment on `TimelineEditor.swift` to select it, then clicks the **Speed** icon (`gauge.with.needle`, or right-clicks the segment › **Speed…**).
4. The anchored **Segment Speed** popover opens above the segment. The user clicks the **0.5×** preset pill (or drags the speed slider).
   - Immediately, the middle segment doubles in width on the timeline (from `2.0 s` to `4.0 s`), displays a `0.5×` badge, the total clip duration updates in `TransportView.swift`, the stereo waveform in `AudioTimeline.swift` stretches to match, and any text overlays or captions anchored inside or after that segment remap cleanly in the same undoable transaction.
   - **Pitch preservation** defaults to **On** using offline time-pitch rendering to keep voices and ambience at their source pitch.
   - **Slow-Motion Frames** defaults to **Automatic** (`Frame Blend` during live playback, `Optical Flow` via `VTFrameRateConversionConfiguration` on export, or `Native 1:1` when conformed).
5. The user scrubs to the peak moment at `0:03.5` and clicks **Freeze Frame** (`⇧F`). Lutty splits the segment at that exact source frame and inserts a `2.0 s` freeze segment (`❄ 2.0s` pill, silent audio with automatic 8 ms fade-out/fade-in on the adjacent audio edges so there is no click). Clicking the freeze pill lets the user change its duration (`0.1–60 s`).
6. The user presses Space to review. Both video and pitch-preserved stereo audio play smoothly across `1× → 0.5× → 2.0s Freeze → 0.5× → 1×`.
7. The user exports via **Export**. `VideoExport.swift` encodes the retimed timeline with optical-flow slow-motion frames, frozen hold frames, synchronized text overlays, and pitch-preserved audio.

### Secondary workflows

- **High-frame-rate camera conform (120 / 240 fps → 24 / 30 fps):** The user drops a 120 fps Sony or iPhone slow-mo clip into Lutty. A compact chip `120 fps · Conform ▾` appears at the right edge of the timeline lane. Clicking **Conform to 30 fps (0.25×)** (or **24 fps · 0.20×** / **25 fps · 0.208×**) sets the clip's segment rate to the exact rational ratio `30/120 = 1/4`, displays `Native slow motion · 1:1 frames`, and sets the export default rate to `30 fps`. Every captured camera frame maps 1:1 to an output frame with zero frame drops and zero optical-flow artifacts.
- **Smooth speed ramp (power user):** Inside the **Segment Speed** popover, the user expands **Speed Ramp** and toggles it **On** (or picks a quick shape: `Ease In`, `Ease Out`, `Pulse Slow-Mo`). A compact 2–4 point curve editor appears inside the popover showing normalized segment time on X and rate (`0.25×–8×`) on Y. Dragging handles smoothly curves speed from `1×` down to `0.25×` and back to `1×` with no abrupt jump.
- **Timelapse speedup (4× / 8×):** Selecting a segment and choosing `4×` or `8×` automatically suggests muting audio above `4×` (`Mute audio above 4×`, checked by default, toggleable off if the user wants extreme time-stretched sound) and shows the shortened edited duration immediately.
- **Batch conform & CLI automation:** In **Batch**, a video-only toggle `Conform high-fps clips (≥ 100 fps) to [30 fps ▾]` applies 1:1 slow-mo conform automatically to all high-speed clips in a mixed shoot while leaving 24/30/60 fps clips untouched. In the CLI, `lutty-cli timeline split`, `timeline speed`, `timeline freeze`, and `timeline conform` build the exact same retimed `TimelineEdits` headlessly.

### Exact controls, states, shortcuts, and mockups

#### Timeline lane (`TimelineEditor.swift`)

```text
[✂] [🗑] [⏱] [❄] │ ▓▓ 1× ▓▓│▒▒▒▒ 0.5× ▒▒▒▒│❄ 2.0s│▓▓ 1× ▓▓ │ [120→30 ▾] [✓ Ripple] [⋯]
```

#### Anchored Segment Speed Popover (~292 pt wide, opens above selected segment)

```text
┌─ Segment Speed (0:02.0 – 0:06.0) ──────────┐
│ [0.25×] [0.5×] [0.75×] [1×] [1.5×] [2×] [4×]│
│ Speed                                0.50× │
│ ──────●────────────────────────────── [↺]  │
│ Duration: 4.00 s (from 2.00 s source)      │
│                                            │
│ Audio      [Keep Pitch | Varispeed | Mute] │
│ Slow-Mo    [Auto | Nearest | Blend | Flow] │
│            Auto: Optical Flow on export    │
│                                            │
│ ▸ Speed Ramp (Off)                         │
│   ┌──────────────────────────────────────┐ │  <- shown when expanded & On
│   │ 2×│           ●                      │ │
│   │ 1×●──────────/ \──────────●          │ │
│   │.25│         ●   ●                    │ │
│   │   [Ease In] [Ease Out] [Dip] [Reset] │ │
│   └──────────────────────────────────────┘ │
│                                            │
│ Overlays   [✓] Retime overlays with clip   │
│                                [Reset 1×]  │
└────────────────────────────────────────────┘
```

#### Freeze Frame Popover (opens when selecting a freeze segment)

```text
┌─ Freeze Frame (at 0:03.50 source) ─────────┐
│ Hold Duration                        2.0 s │
│ ────────●──────────────────────────── [↺]  │
│ Audio is silent during freeze frames.      │
│                      [Delete]  [Done]      │
└────────────────────────────────────────────┘
```

#### Control specification

| Control | Placement | Default | Range / Values | Tooltip (`OptionTooltip`) | Accessibility Name |
|---|---|---|---|---|---|
| Speed button | `TimelineEditor` leading bar | Idle (highlighted when selected segment ≠ `1×`) | Opens Segment Speed popover | `"Change the playback speed of the selected timeline section. Exported with the video."` | `"Segment speed"` |
| Freeze Frame button | `TimelineEditor` leading bar | Enabled when playhead is on a playable frame | Inserts 2.0 s freeze at playhead | `"Freeze the frame at the playhead for a set duration."` | `"Insert freeze frame"` |
| Speed presets | Segment Speed popover | `1×` | `0.25×`, `0.5×`, `0.75×`, `1×`, `1.5×`, `2×`, `4×` | `"Set constant speed for this section."` | `"Set speed to <rate> times"` |
| Speed slider / field | Segment Speed popover | `1.0×` | Logarithmic slider `0.1×–16×` (`SliderReset` to `1×`) + numeric input | `"Fine-tune segment speed from 0.1× slow motion to 16× timelapse."` | `"Segment speed multiplier"` |
| Audio pitch mode | Segment Speed popover | `Keep Pitch` (auto-switches to `Mute` when rate > `4×` or < `0.25×`, user overridable) | `Keep Pitch`, `Varispeed`, `Mute` | `"Keep Pitch preserves natural voices and music pitch. Varispeed shifts pitch with speed like tape."` | `"Retimed audio pitch mode"` |
| Slow-Mo frame method | Segment Speed popover (shown when effective speed < 1 and not 1:1 conformed) | `Auto` | `Auto`, `Nearest`, `Blend`, `Optical Flow` | `"How Lutty creates extra frames for slow motion. Auto uses Optical Flow on export and Blend in preview."` | `"Slow motion frame synthesis method"` |
| Speed Ramp toggle & curve | Segment Speed popover (collapsed by default) | `Off` | 2–6 control points `(sourceFraction: 0...1, rate: 0.1...16)` with monotonic cubic Hermite interpolation | `"Smoothly vary speed across this section instead of using a single constant rate."` | `"Enable speed ramp"` |
| High-FPS Conform menu | `TimelineEditor` trailing strip (only when source FPS ≥ 95) | Unconformed | `23.976 fps`, `24 fps`, `25 fps`, `29.97 fps`, `30 fps`, `Original (<fps>)` | `"Play every captured frame 1:1 at a standard rate for artifact-free slow motion."` | `"Conform high frame rate clip"` |
| Retime overlays checkbox | Segment Speed popover (shown when timed overlays/captions exist) | `On` | `Bool` | `"Keep timed text overlays and captions aligned with the retimed video."` | `"Retime overlays with clip"` |

#### States

| State | Visual treatment |
|---|---|
| `idle` (1× constant) | Standard segment fill; no speed badge. |
| `retimed` | Accent-tinted pill with crisp `0.5×` / `2×` badge (or `1:1 0.25×` when conformed); width reflects edited duration. |
| `freeze` | Subtle frost/blue-tinted segment pill with `❄ 2.0s` icon; waveform shows flat silence line across its span. |
| `ramp` | Segment pill shows a miniature inline sparkline curve representing speed over time; `Ramp` badge. |
| `preparing ramp audio` | When a continuous speed ramp changes on a clip with audio, offline `AVAudioUnitTimePitch` ramp audio renders off `@MainActor` (< 150 ms for a 5 s ramp) with a subtle inline spinner on the popover; playback uses the rendered audio buffer seamlessly. |
| `optical flow unavailable` | Offer Frame Blend or Nearest with the reason from plan 40. |

#### Shortcuts (`Shortcuts.swift`)

- `ShortcutAction.insertFreezeFrame`: default `⇧F` (group `.timeline`, scope `.video`).
- `ShortcutAction.openSegmentSpeed` is unassigned by default (group `.timeline`, scope `.timelineSelection`).
- `ShortcutAction.resetSegmentSpeed`: unassigned by default (group `.timeline`, scope `.timelineSelection`).

#### History, Automation, Batch, Export, Help tutorials, and Settings

- **History (`EditHistory.swift`):** All speed, freeze, conform, and ramp edits commit through the standard edit transaction path under `EditScope.timeline` (with labels `"Set Speed (0.5×)"`, `"Insert Freeze Frame"`, `"Conform to 30 fps"`, `"Edit Speed Ramp"`, `"Change Freeze Duration"`). When `"Retime overlays with clip"` adjusts `TextOverlay` timestamps simultaneously, both `grade.timeline` and `grade.textOverlays` commit in **one** transaction (`EditScope.timeline` or `.media`) so a single Cmd+Z reverts both atomically!
- **Automation (`AutomationWorkflow.swift`):** `TimelineEdits.AutomationChange` extends to record speed/pitch/method/freeze/ramp patches (`requiresVideo = true`, `requiresSourceDuration = true`). Replaying a "Conform 120→30" step checks source FPS compatibility during preflight.
- **Portable Recipes (`PortableEditRecipe.swift`):** Timeline cuts and per-segment speed edits remain clip-specific and are excluded from default recipes; high-fps conform is available as a Batch delivery option.
- **Batch (`BatchPanel.swift`):** Adds a video-only **High-FPS Conform** picker (`Keep Source`, `Conform ≥100 fps to 24 fps`, `Conform ≥100 fps to 30 fps`) so users can batch-process an entire card of 120 fps clips effortlessly.
- **Export (`ExportPanel.swift`):** `Output frame` and `Duration` reflect the **edited** retimed duration; `Estimated size` and target-size bitrate math (`DeliveryBudget`) use the retimed duration automatically. If a clip is conformed from 120→30 fps, `FrameRate.resolve` honors the conformed `30 fps` output rate instead of keeping 120 fps.
- **Help tutorials (`TutorialGuide.swift`):** Add guided tutorial tile `"Slow Motion & Freeze Frames"` (`speed`) using `Samples/Extra/Lavender-Stereo-Demo.mp4` (split, set 0.5× with Keep Pitch, insert freeze frame, export).
- **Settings (`LuttySettingsPanel.swift`):** No new settings section needed; shortcuts appear under **Settings › Keyboard Shortcuts › Timeline**.

### Empty, failure, and slow-machine states

- **Clip without audio:** Audio pitch controls show disabled subtitle `"This clip has no audio track."`
- **Extreme speed values:** Clamp user input strictly to `[0.1, 16.0]` (well inside Apple's `[1/32, 32]` audio time-pitch envelope). Guard against creating segments shorter than 1 output frame (`1 / fps`): if speeding up a tiny 0.05 s cut by 16× would collapse below 1 frame, clamp max rate for that segment and display `"Maximum speed for this short section is 1.5×."`
- **Preview performance on slow machines:** Live playback of optical-flow slow motion defaults to `Frame Blend` (or `VTLowLatencyFrameInterpolationConfiguration` on macOS 26+ when Live Frame FX is on), keeping playback at smooth 30/60 fps; full `VTFrameRateConversionConfiguration` optical flow runs on export and during `Preview 2 s` (`Plans/40-frame-processing-LATER.md`).
- **What "great" feels like:**
  - Changing speed or inserting a freeze frame updates the timeline, waveform, playhead, and `AVPlayerItem` in **< 80 ms** (preserving playhead position on the same source frame!).
  - Zero audio clicks or pops at speed boundaries, freeze edges, or ramps (enforced by 8 ms equal-power fades).
  - Text overlays and captions stay locked to the exact spoken words after retiming.

---

## Model and platform

Use plan 00’s SDK flags and plan 40’s capability adapter. AVFoundation and AVFAudio ship with macOS and add zero model bytes. Qualify pitch-preserving playback and offline rendering on the baseline. [AVAssetReaderAudioMixOutput](https://developer.apple.com/documentation/avfoundation/avassetreaderaudiomixoutput) · [AVPlayerItem audio pitch](https://developer.apple.com/documentation/avfoundation/avplayeritem/audiotimepitchalgorithm)

| Capability | Apple API / Component | Source URL | Licence | Min macOS | Fallback |
|---|---|---|---|---|---|
| **Constant-speed picture and audio** | Rational picture scheduling and an isolated offline `AVAudioUnitTimePitch` graph per audible run | [AVAudioUnitTimePitch](https://developer.apple.com/documentation/avfaudio/avaudiounittimepitch) · [Offline manual rendering](https://developer.apple.com/documentation/avfaudio/avaudioengine/enablemanualrenderingmode(_:format:maximumframecount:)) | System frameworks (AVFoundation and AVFAudio) | **macOS 14.0+** API target | Qualify the shared preview and export path before enabling retimes |
| **Speed-ramp continuous audio time-stretch** | `AVAudioEngine` offline manual rendering (`enableManualRenderingMode(.offline, ...)`) + `AVAudioUnitTimePitch` (`rate`: `1/32...32`, `overlap`: `8.0–16.0`) | [AVAudioUnitTimePitch](https://developer.apple.com/documentation/avfaudio/avaudiounittimepitch) · [enableManualRenderingMode](https://developer.apple.com/documentation/avfaudio/avaudioengine/enablemanualrenderingmode(_:format:maximumframecount:)) | System framework (AVFAudio) | **macOS 14.0+** (API since 10.10 / 10.13) | Qualify a bounded offline fallback before exposing ramp audio |
| **Slow-motion optical flow** | `VTFrameRateConversionConfiguration` / `VTLowLatencyFrameInterpolationConfiguration` (shared from `Plans/40-frame-processing-LATER.md`) | [VTFrameRateConversionConfiguration](https://developer.apple.com/documentation/videotoolbox/vtframerateconversionconfiguration) | System framework (VideoToolbox) | **macOS 15.4+** (low-latency **macOS 26.0+**) | Core Image `Frame Blend` |
| **Slow-motion frame blending** | Linear-light Core Image blend kernel (custom 5-line `CIColorKernel` blending `frameA` and `frameB` in linear Rec.709 light) | Built-in Core Image / Metal | System framework | **macOS 14.0+** | None needed (always available, < 0.5 ms/frame @ 4K) |

---

## Implementation

Resolve kept spans, gaps, per-segment speed and freezes first. Resolve joins and edited overlap windows second. A sample in a crossfade has two segment IDs, two source times and weights. Use that full mapping for picture, shot grades, masks and audio. The single-time UI and caption projection switch to the incoming side at the midpoint, with incoming winning ties. Use half-open rational ranges. Keep audio gains and picture/style keyframes source-timed per branch. Ordinary text overlays are edited-time items and remap by stable segment ID and source anchor on duration edits, in the same transaction. Captions persist source-timed tokens, reproject through the final mapping and omit deleted handles and remain hidden across gaps and silent freezes. Source-time analyses and shot boundaries remain immutable when speed or joins change.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs audio.retime, the backend ID and version, and parameters covering source track, sample rate, exact rate/ramp map, pitch mode and upstream input-mix hash. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Data model & rational time math (`TimelineEdits.swift`)

Building directly on the rational timeline time (`CMTime`) fix in `QUEUE.md`, extend `TimelineEdits.Section` without breaking existing saved workspaces or SQLite snapshots (all new fields decode with backward-compatible defaults: constant `1×`, keep pitch, auto frame method, non-freeze):

```swift
public enum SegmentAudioSpeedMode: String, Codable, Equatable, Sendable {
    case keepPitch   // AVAudioTimePitchAlgorithm.spectral / AVAudioUnitTimePitch
    case varispeed   // AVAudioTimePitchAlgorithm.varispeed
    case mute        // Silence segment audio (always used for freeze frames)
}

public enum SlowMotionMethod: String, Codable, Equatable, Sendable {
    case automatic   // 1:1 native if conformed; Optical Flow on export; Blend on preview
    case nearest     // Nearest source frame (duplication)
    case blend       // Linear-light weighted blend of adjacent frames
    case opticalFlow // VTFrameRateConversionConfiguration with explicit Frame Blend fallback
}

public struct SpeedRampPoint: Codable, Equatable, Sendable {
    public var sourceFraction: Double // strictly increasing in [0, 1], endpoints at 0 and 1
    public var rate: Double           // clamped to [0.1, 16.0]
}

public struct SpeedRamp: Codable, Equatable, Sendable {
    public var points: [SpeedRampPoint] // 2...6 points
    /// Closed-form or high-resolution monotonic LUT (256 samples) mapping
    /// sourceOffset -> editedOffset and inverse editedOffset -> (sourceOffset, instantaneousRate)
    /// via numerical Gauss-Legendre integration of dt_edited = du / r(u).
}
```

- **Section representation:**
  - Regular playable sections store optional rate numerator and denominator fields, interpreted as a `RationalRate`. The default 1× omits both fields. Ramps, audio mode and slow-motion method use optional fields with compatible defaults as their render paths land.
  - Store a freeze as a leading hold on a playable section at the freeze source time. Split the section first if needed. The hold stores an optional duration value and timescale plus a stable ID. The resolved mapping exposes a distinct freeze segment with zero source span and positive edited span. The stored section retains its existing disposition and unique source start, so sections keyed by source start remain distinguishable during Automation.
  - Older releases ignore these optional fields and play the existing cuts at 1×. Saving in an older release drops the retime fields. The library continues to decode.
- **Exact bidirectional time mapping:**
  - `TimelineSegment` gains `kind: Kind` (`.clip`, `.freeze`, `.gap`), `rate: Double`, `rationalRate: RationalRate?`, `ramp: SpeedRamp?`, `audioMode: SegmentAudioSpeedMode`, `slowMotionMethod: SlowMotionMethod`, `isConformed: Bool`, and `sourceTime(atEditedOffset:) -> (time: CMTime, instantaneousRate: Double)`.
  - For ordinary constant speed $r$: $\Delta t_{\text{edited}} = \Delta t_{\text{source}} / r$ (computed in rational `CMTime` using `CMTimeMultiplyByRatio` when `ramp == nil`).
  - For 1:1 conform, use the observed presentation sample index and target frame duration for the picture, audio mapping, title timing and export length. Source sample i starts at target frame i. A 119-sample VFR clip conformed to 30 fps has 119 output frames spanning 119/30 s.
  - For a freeze frame: every edited time in `[segment.start, segment.end]` maps to the exact `freezeSourceTime` with `instantaneousRate = 0`.
  - For a speed ramp: evaluate the monotonic piecewise cubic Hermite spline of $1/r(u)$ (using Fritsch-Carlson monotone tangents so rate never overshoots negative or zero!), integrate analytically per sub-interval (cubic polynomial integral is exact closed-form!), and invert via Newton-Raphson (≤ 5 iterations to $< 10^{-9}\text{ s}$ precision) for `sourceTime(at:)` and `editedTime(forSourceTime:)`.
- **Conformed frame rate:**
  - Add `public var conformedFrameRate: FrameRate?` on `TimelineEdits`. When set (e.g., 120 fps source conformed to `FrameRate.rate30`), `ExportVideoSource` and `ProductionExport.Configuration.resolve` treat `conformedFrameRate` as the effective source cadence (replacing `120 fps` with `30 fps` and mapping frames 1:1 with `regridsFrameRate = false`).

### Overlay & caption retiming (`TextOverlay.swift` & `Workspace`)

Use plan 32’s join eligibility and revalidation rules. Plan 20 regenerates edited cue positions from source-timed tokens; include affected cue status in the same edit transaction and preserve stored token anchors. With Retime Overlays enabled, remap the title endpoints and all its keys using the same source anchor. With it disabled, preserve their edited times. Test a 2–3 s title at half speed with keys at both ends, including save/replay and one Undo. Freeze evaluates source-time tracks at the held frame and carries no audio or caption. Keep segment Speed badges inside the video strip and Freeze in the leading controls or overflow menu. ⇧F belongs to Freeze. When plan 40 also processes export cadence, synthesize at most once at each output PTS using the already-resolved branch time.

When a timeline speed edit, freeze insertion, or conform transforms `oldTimeline` into `newTimeline`:
1. Compute `TimelineRetimingMap(from: oldTimeline, to: newTimeline, sourceDuration: sourceDuration)`.
2. For each timed `TextOverlay`:
   - If `start == nil && end == nil` (global watermark/title): leave unchanged.
   - Otherwise, map `start` and `end` through `oldTimeline.sourceTime(at:)` → `newTimeline.editedTime(forSourceTime:)`:
     - An overlay inside a `0.5×` slowed segment automatically stretches to `2×` duration, staying locked to the exact spoken dialogue or visual event!
     - An overlay after a `2.0 s` inserted freeze frame shifts forward by `+2.0 s`.
     - An overlay spanning a newly inserted freeze frame extends its `end` by `+2.0 s`.
     - If an overlay lay inside a deleted/gapped region, clamp to the nearest surviving boundary without inverting (`end > start`).
3. Commit both `grade.timeline` and the remapped `grade.textOverlays` in a single `EditHistory.record(...)` call so undo/redo is atomic.

### Preview & export rendering pipeline

#### 1. Video path (`LuttyApp.swift` preview & `VideoExport.swift` export)
- **Live Preview (`AVPlayerItem`):**
  - Constant-speed segments: `TimelineEdits.asset(from:)` builds an `AVMutableComposition` using `AVCompositionTrackSegment` with `sourceTimeRange` and scaled `targetTimeRange` (`sourceDuration / rate`).
  - Freeze frames: represented in `AVMutableComposition` as a single-frame scaled `AVCompositionTrackSegment` (mapping `[freezeFrame, freezeFrame + 1 frame]` to `freezeDuration`)—zero re-encoding, instant scrubbing, exact frame hold!
  - Speed-ramp video segments: subdivided into 1-frame-aligned micro-segments in `AVMutableComposition` (for smooth native `AVPlayer` playback) while `Viewer.swift` reads the exact source frame pair when `SlowMotionMethod == .blend` is active.
- **Export (`VideoExport.swift`):**
  - Replace the simple `ExportFrames` stepping cursor with `RetimedFrameScheduler`:
    - Iterates the exact output presentation timestamps $T_k = k \cdot \Delta T_{\text{out}}$ on the target rational `FrameRate` grid.
    - Maps each $T_k$ through the shared mapping to one or two `(segment, sourceTime, instantaneousRate, weight)` branches.
    - **Gap:** emits `(nil, T_k)` (black frame).
    - **Freeze:** caches the decoded `CVPixelBuffer` at `freezeSourceTime` once and re-emits it for every $T_k$ in the freeze span (zero redundant decode!).
    - **Conformed 1:1 slow-mo:** pops the next sequential decoded source frame directly (1:1 mapping, zero interpolation).
    - **Fast-forward (`rate > 1`):** emits the latest source sample at or before `sourceTime`. Compare on original-track timestamps so composition timestamp rounding cannot choose the previous frame at an exact boundary. Qualify the 7× off-grid join against preview. When motion blur from `Plans/40-frame-processing-LATER.md` is enabled, feed adjacent frames into `VTMotionBlur`.
    - **Slow-motion (`0 < rate < 1`, non-conformed):** holds `(prevFrame, nextFrame)` bracketing `sourceTime` with exact phase $\phi = (t_{\text{src}} - t_{\text{prev}}) / (t_{\text{next}} - t_{\text{prev}}) \in [0, 1]$:
      - `.nearest`: holds `prevFrame` until the next source sample begins, using the same sample choice as preview.
      - `.blend`: blends `prevFrame` and `nextFrame` by $\phi$ in linear light via Core Image.
      - `.opticalFlow` / `.automatic`: passes `(prevFrame, nextFrame, [Float(phi)])` to `Plans/40-frame-processing-LATER.md`'s `VTFrameRateConversionConfiguration` when eligible, otherwise uses the resolved Frame Blend path, resetting at segment/cut/freeze boundaries!
  - Note on interaction with `Plans/41-stabilisation-NEXT.md`: `RetimedFrameScheduler` passes exact `sourceTime` (`CMTime`) into `GradeEngine.render`, so stabilisation interpolates the smooth camera trajectory smoothly across slow-motion intermediate frames!

#### 2. Audio path (`AudioEditing.swift` & `AudioExportPipe.swift`)
- **Constant-speed segments:**
  - Round every absolute edited boundary to the output sample grid. Start and end each source run on that grid using its exact timeline mapping and the original track's time range. Merge adjacent source-contiguous runs at the same rate.
  - Render each audible run from its own bounded original-track reader through `AVAudioSourceNode`, `AVAudioUnitTimePitch` and the engine’s direct output node. The output count comes from the edited run length. Place track leads, gaps and holds as silence outside the pitch unit.
  - Both export and the preview ring consume the same interleaved PCM before volume, EQ, dynamics and delivery processing. The preview carrier provides edited timing for the audio tap. Qualify the carrier and supply silence when the ring has yet to fill a retimed slice.
  - Check transient position as well as duration and pitch. Compare reads after a seek with a sequential render. At a converted sample rate, align decoder pre-roll to the phase established at the original run start. Measure isolated run edges and qualify overlapping fades at rate changes before enabling edits.
- **Speed-ramp segments (variable rate within a segment):**
  - Implement `RampAudioRenderer` (`Sources/LuttyCore/SpeedRampAudio.swift`) using `AVAudioEngine` in offline manual rendering mode (`enableManualRenderingMode(.offline, format: float48kStereo, maximumFrameCount: 512)`) driving an `AVAudioPlayerNode` → `AVAudioUnitTimePitch` (with `overlap = 16.0` for both preview and export; `pitch = 0` for `.keepPitch` or linked pitch shift $1200 \log_2(\text{rate})$ cents for `.varispeed`).
  - Steps every 512 output frames, updating `timePitch.rate = Float(instantaneousRate)` smoothly along the ramp curve, writes a temporary PCM buffer/CAF cached in `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) for preview, and streams directly into `AudioPipe` during export—ensuring matching ramp audio using the same DSP settings and absolute source positions. Check a stereo transient across a rate change after latency compensation, with loudness measurement (`AudioEditing.measureLoudness`) and waveform bins (`AudioEditing.waveform`) operating on the retimed audio!

### New files to add

- `Sources/LuttyCore/SpeedChanges.swift`:
  - `RationalRate`, `SegmentAudioSpeedMode`, `SlowMotionMethod`, `SpeedRampPoint`, `SpeedRamp` (Fritsch-Carlson monotone Hermite curve + closed-form integration + Newton-Raphson inversion), `TimelineRetimingMap` (overlay/caption timestamp remapper), and `HighFPSConform` helper (detects ≥ 95 fps sources and offers exact rational target ratios).
- `Sources/LuttyCore/SpeedRampAudio.swift`:
  - `RampAudioRenderer` (`AVAudioEngine` offline manual rendering + `AVAudioUnitTimePitch`), producing click-free stereo PCM for variable-rate ramp segments, cached via `AnalysisCache` for live preview and waveform display.
- `Sources/LuttyApp/SegmentSpeedPopover.swift`:
  - SwiftUI popover for constant speed, presets, pitch/slow-mo selectors, freeze duration editor, and progressive-disclosure interactive Speed Ramp curve editor, plus the contextual High-FPS Conform chip for `TimelineEditor.swift`.

### Existing files to change

- `Sources/LuttyCore/TimelineEdits.swift`:
  - Extend `Section` and `TimelineSegment` with `kind` (`.clip`, `.freeze`, `.gap`), `rate`, `ramp`, `audioMode`, `slowMotionMethod`, and `conformedFrameRate`.
  - Add mutating operations: `setSpeed(segmentID:rate:audioMode:slowMotionMethod:sourceDuration:)`, `setSpeedRamp(segmentID:ramp:audioMode:slowMotionMethod:sourceDuration:)`, `insertFreezeFrame(at:duration:sourceDuration:)`, `setFreezeDuration(segmentID:duration:sourceDuration:)`, `conform(sourceFPS:to:sourceDuration:)`, and `resetSpeed(segmentID:)`.
  - Update `changesPlayback`, `segments(sourceDuration:)`, `sourceTime(at:sourceDuration:)`, `editedTime(forSourceTime:sourceDuration:)`, `split(at:sourceDuration:)` (splitting a ramped segment splits its ramp curve cleanly at the split fraction!), `delete(segmentID:sourceDuration:)`, `asset(from:)`, and `AutomationChange`.
- `Sources/LuttyCore/VideoExport.swift` & `Sources/LuttyCore/ProductionExport.swift`:
  - Integrate `RetimedFrameScheduler` (wiring linear-light frame blending and `Plans/40-frame-processing-LATER.md`'s optical-flow interpolator for slow motion).
  - Honor `timeline.conformedFrameRate` in `ExportVideoSource` and `ProductionExport.Configuration.resolve`.
  - Feed retimed constant-speed PCM through the shared sample source and its exact edited frame positions. Ramp audio follows after the constant-speed path passes parity.
- `Sources/LuttyCore/AudioEditing.swift`:
  - Share the retimed audio plan across the preview feed, waveform, loudness analysis and export. Apply fades and verified rate-change crossfades on the edited sample grid.
  - Keep the existing reader and AAC passthrough path for unretimed clips.
- `Sources/LuttyCore/EditHistory.swift`, `Sources/LuttyCore/AutomationWorkflow.swift`, `Sources/LuttyCore/Shortcuts.swift`, `Sources/LuttyCore/TutorialGuide.swift`:
  - Descriptive timeline history labels, atomic timeline + overlay transactions, `AutomationChange` speed/freeze/ramp serialization, shortcuts (`insertFreezeFrame`, `openSegmentSpeed`, `resetSegmentSpeed`), and `speed` tutorial.
- `Sources/LuttyApp/TimelineEditor.swift`, `Sources/LuttyApp/TransportView.swift`, `Sources/LuttyApp/AudioTimeline.swift`, `Sources/LuttyApp/BatchPanel.swift`, `Sources/LuttyApp/LuttyApp.swift`, `Sources/LuttyApp/LibraryStore.swift`:
  - Segment speed/freeze/ramp badges & popover triggers, High-FPS Conform chip, `Workspace` methods (`setSegmentSpeed`, `insertFreezeFrame`, `conformClip`, `setSpeedRamp`) with playhead preservation and overlay retiming, Batch conform option, and backward-compatible `LibrarySnapshot.Edit.timeline` persistence.

### Caching, concurrency, and memory budgets

- **Ramp audio cache:** Rendered PCM buffers for speed-ramp segments cache in `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) keyed by `(sourceIdentity, segmentSourceRange, rampPointsHash, audioMode)`. Typical 5-second stereo ramp @ 48 kHz 32-bit float = ~1.9 MB.
- **Freeze frame cache:** Export holds exactly 1 `CVPixelBuffer` per active freeze frame (~8–32 MB at 1080p–4K), released as soon as the scheduler moves past the freeze segment.
- **Concurrency:** `RampAudioRenderer` and `AudioEditing.waveform` run off `@MainActor` with cooperative cancellation so dragging the speed slider or ramp handles never blocks the UI thread; superseded rebuilds cancel immediately.

---

## CLI contract

Consistent with [`CLI.md`](../CLI.md):

```sh
# List segments with speed, kind, ramp, and source/edited ranges
lutty-cli --workspace "$session" timeline list

# Set constant speed on a segment (by ID or 0-based index)
lutty-cli --workspace "$session" timeline speed SEGMENT_ID 0.5 \
  --pitch keep --method optical-flow --retime-overlays

# Insert a 2.5-second freeze frame at edited time 1.2 s
lutty-cli --workspace "$session" timeline freeze 1.2 --duration 2.5

# Conform a 120/240 fps clip to 1:1 slow motion at 30 fps
lutty-cli --workspace "$session" timeline conform --fps 30

# Apply a speed ramp to a segment
lutty-cli --workspace "$session" timeline ramp SEGMENT_ID \
  --points '[{"sourceFraction":0,"rate":1},{"sourceFraction":0.3,"rate":0.25},{"sourceFraction":0.7,"rate":0.25},{"sourceFraction":1,"rate":1}]' \
  --pitch keep --method blend
```

- **Updated `timeline list` JSON:**
  ```json
  {
    "version": 1,
    "ok": true,
    "result": {
      "duration": 10.0,
      "sourceDuration": 8.008,
      "sourceFps": 29.97,
      "conformedFps": null,
      "segments": [
        {
          "id": "00000000-0000-0000-0000-000000000000",
          "kind": "clip",
          "start": 0.0,
          "end": 2.0,
          "sourceStart": 0.0,
          "sourceEnd": 2.0,
          "rate": 1.0,
          "audioMode": "keepPitch",
          "slowMotionMethod": "automatic",
          "ramp": null,
          "isGap": false
        },
        {
          "id": "…",
          "kind": "freeze",
          "start": 2.0,
          "end": 4.0,
          "sourceStart": 2.0,
          "sourceEnd": 2.0,
          "rate": 0.0,
          "audioMode": "mute",
          "slowMotionMethod": "nearest",
          "ramp": null,
          "isGap": false
        }
      ]
    }
  }
  ```
- **Batch conform flag:** `export batch --conform-high-fps 30` (values `off|23.976|24|25|29.97|30`).
- **UI actions:** Extend `WorkspaceInteraction` (`UIActions.swift`) with `timelineSpeed`, `timelineFreeze`, and `timelineConform` so `ui action sequence` tests speed + overlay retiming + undo/redo headlessly.

---

## Verification

### Unit & integration tests (`Tests/LuttyCoreTests/SpeedChangesTests.swift`)

- **Fixtures:**
  - `Samples/Extra/Lavender-Stereo-Demo.mp4` (stereo tones for pitch preservation & A/V sync checks) and `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4`.
  - `Samples/Media/SLog3-Cine-MovingChart.mp4` (moving bars for blend vs optical-flow slow-mo verification).
  - Generated synthetic 120 fps 1-second clip (120 numbered/color-coded frames) for 1:1 conform verification.
  - Generated synthetic 440 Hz sine-wave stereo video clip (4 s, 30 fps) for exact FFT pitch-preservation measurement!
- **Numeric acceptance thresholds:**
  - **Duration & rational timing:** Setting a 2.0 s segment to `0.5×` produces exported duration within **± 1 frame** of `4.0 s`; inserting a `2.5 s` freeze adds exactly `2.5 s` (± 1 frame); splitting a ramped segment preserves total edited duration to **< 1 ms** and keeps `sourceTime(editedTime(t)) == t` within **$10^{-6}\text{ s}$**.
  - **Pitch preservation (440 Hz sine fixture):** Exporting at `0.5×` and `2.0×` with `keepPitch` keeps the dominant FFT fundamental frequency within **± 2 Hz** of 440 Hz (ratio error < 0.5%), while `varispeed` shifts it to `220 Hz` / `880 Hz` (± 2 Hz).
  - **Click-free boundaries:** Maximum sample-to-sample step discontinuity at speed transitions and freeze-frame edges is **< 0.05** (verified with 8 ms equal-power boundary fades active).
  - **Freeze frame identity:** All exported frames inside a freeze segment match the frozen source frame with **PSNR ≥ 45 dB** (encoding loss only) and RMS audio level **< −80 dBFS** (pure silence).
  - **High-FPS 1:1 conform:** Conforming the 120-frame synthetic 120 fps clip to 30 fps yields exactly **120 unique frames** over **4.00 s** at 30 fps (`uniqueFrames == 120`, zero duplicates, zero dropped frames).
  - **Slow-motion synthesis:** On `SLog3-Cine-MovingChart.mp4` at `0.5×`, `.blend` mid-frames match the analytical 50/50 linear blend of neighbors (PSNR ≥ 40 dB), and `.opticalFlow` mid-frames place moving chart bars at the geometric midpoint between adjacent frames rather than ghosting two bars.
  - **Overlay & caption retiming + atomic undo:** A text overlay spanning edited `[2.0 s, 3.0 s]` moves to `[4.0 s, 6.0 s]` when `[0, 4.0 s]` is slowed to `0.5×`; one `EditHistory.perform(.undo)` restores both timeline speed and `[2.0 s, 3.0 s]` overlay timing identically.
- **Performance measurements:** Speed change rebuild (timeline + waveform + player item) completes in **< 100 ms** on `Lavender-Stereo-Demo.mp4`; 5-second speed ramp offline audio render completes in **< 200 ms**.
- **UI & tutorial checks:**
  - `view layout --width 1120 --height 740` confirms `TimelineEditor` height stays within `PreviewLayout.videoLaneHeight` with speed badges and High-FPS chip.
  - `ui screenshot --page media --file Samples/Extra/Lavender-Stereo-Demo.mp4` confirms segment speed badges, freeze pill, and aligned stretched waveform.
  - `tutorial verify speed` passes all steps.

---

## Stages

Stages 1–6 (Milestone 3) are implemented, independently `xhigh`-reviewed (`R1`–`R20` fixed + 7 regression test groups), and verified headlessly on `ws2/c-moments-clips-speed`: fractional constant rates and freeze holds, Fritsch-Carlson monotone cubic `SpeedRamp` splines wired through `TimelineTimeMap`, continuous `RampAudioRenderer` cached under `AnalysisCache` (`audio.retime`), `SlowMotionSynthesizer` (`extendedLinearSRGB` Frame Blend and macOS 15.4+ `VTFrameProcessor` `64RGBAHalf` optical flow on already-presented working-space frames) shared between preview and export, `HighFPSConform` 1:1 slow-motion mapping (timeline and `Batch → Conform High-FPS`), `TimelineRetimingMap` atomic overlay retiming, retimed Target-Size and MKV input/output delivery, the anchored **Segment Speed** popover + timeline Speed/Freeze controls and aligned 3-lane layout, `AutomationWorkflow` v15, `"Slow Motion & Freeze Frames"` (`speed`) guided tutorial, and `lutty-cli` (`timeline speed|ramp|conform|freeze`, `export batch --conform-high-fps`, `ui action`). Live GUI interactions and visual optical-flow inspection on real HDR/Log/high-FPS footage remain open in [Open issues](../OPEN_ISSUES.md).

1. **Stage 1 — Rational & Continuous Ramp Retiming Model (`SpeedChanges.swift`, `TimelineEdits.swift`):** Constant rational rates (`0.1×`–`16×`), leading freeze holds, `isConformed` per-section state, and 2–6 point Fritsch-Carlson monotone cubic `SpeedRamp` splines with exact source/edited mapping and `AutomationWorkflow` v15 serialization.
2. **Stage 2 — Constant-Speed, Ramp & Freeze Video/Audio Rendering:** Unified preview/export/stepped playback with per-run `AudioSpeedMode` (`keep` / `varispeed` / `mute`), `SlowMotionMethod`, and retimed Target-Size (with FPS step-down) & MKV input/output delivery.
3. **Stage 3 — Slow-Motion Frame Synthesis (`SlowMotionSynthesizer.swift`):** Shared linear-light `extendedLinearSRGB` Frame Blend and macOS 15.4+ `VTFrameProcessor` `64RGBAHalf` optical flow on already-presented working-space frames with automatic gap/freeze reset and Frame Blend fallback.
4. **Stage 4 — Continuous Speed-Ramp Audio (`SpeedRampAudio.swift`):** Offline `AVAudioEngine` + `AVAudioUnitTimePitch` renderer with clipped sub-range caching in `AnalysisCache` (`audio.retime`) and seamless seek parity (`< 1e-6`).
5. **Stage 5 — App UI (`SegmentSpeedPopover.swift`, `TimelineEditor.swift`):** Dedicated Speed and Freeze Frame timeline lane buttons, anchored Segment Speed popover with collapsible curve editor & auto-mute threshold, contextual High-FPS Conform chip, aligned 3-lane trailing column width, Batch High-FPS Conform, and atomic `TimelineRetimingMap` overlay retiming.
6. **Stage 6 — CLI Parity, `ui action` & Guided Tutorial:** `timeline speed|ramp|conform|freeze` (with `--pitch`, `--method`, `--retime-overlays`), `export batch --conform-high-fps`, `ui action timeline-*`, `CLIParityTests` (`cli-parity.json`), `Scripts/test_cli.py` (`speed_ramps_conform`), and `"Slow Motion & Freeze Frames"` (`speed`) tutorial.

---

## Risks and open questions

- **Mixed pitch modes:** Assign the requested pitch behaviour per run. Keep the preview carrier on the edited sample clock and use the PCM adapter for audible frames.
- **Audio pitch quality at extreme slow-mo (`0.1×–0.2×`):** Qualify speech and musical transients at the limits of the supported rate range. Mitigation: auto-switch `audioMode` to `.mute` when a user drags below `0.25×` or above `4×`, while still allowing manual override back to `Keep Pitch` or `Varispeed`.
- **Variable frame rate (VFR) high-fps footage:** Some phones record nominal 120 fps clips with occasional dropped/VFR intervals. During 1:1 conform, emit frames strictly in decoded presentation order at uniform `1 / targetFPS` steps (matching industry NLE "Interpret Footage" conform behavior) while flagging any dropped-frame telemetry in `media info` warnings.
- **Future video transitions (cross-dissolve, fade):** Reserving explicit transition handle clamping in Stage 1 ensures that when clip transitions are added later, a 0.5 s cross-dissolve into a `0.5×` segment consumes `0.25 s` of source media rather than `0.5 s`, avoiding frozen tail frames inside transitions.
