# Transitions

Add Crossfade, Dip to Black, and Dip to White transitions at timeline joins between kept segments of a clip, paired with equal-power audio crossfades or dips. Transitions sit directly on cut joins in `TimelineEditor` with a draggable duration handle, rational frame-accurate timing, safe interaction with ripple and non-ripple deletes, full `EditHistory` undo, and pixel-identical linear-light rendering across live preview and export. Scope is explicitly the existing single-clip timeline (`TimelineEdits.swift`).

---

## Experience

The shared timeline shows one video strip with shot labels and speed inside each segment, suggestions at source-mapped ticks, and transition controls at committed joins. Captions and Transcript open from the trailing menu and display timed cues in Text. The optional Keyframe Lane sits between video and audio. Use the same edited playhead and lane geometry. Keep Split/Delete and the trailing menu visible, and move contextual actions into that menu when width is limited. Selection determines ownership of Delete. Text fields and transcript selection take precedence when focused.

### Where it lives and why

Transitions belong directly on the cut joins in `TimelineEditor.swift` rather than in a separate inspector tab:

1. **Timeline join badges (`TimelineEditor.swift`)** — Every join between two adjacent **kept** (using the public kept-segment projection) segments on the existing video lane gets a `14 × 29 pt` interactive hover hit target centered on the cut line. Hovering over an empty join reveals a subtle `+` transition badge; clicking it applies the default transition (`Crossfade`, `0.5 s` snapped to clip frame rate) or opens a compact inline popover if right-clicked.
2. **Active transition chip & duration handle (`TimelineEditor.swift`)** — Once placed, the transition renders as a sleek translucent bowtie/ribbon overlay spanning the transition window across the join, with left/right edge drag handles (`6 pt` hit width, `resizeLeftRight` cursor) to adjust duration smoothly in exact frame increments while displaying a live duration tooltip (`0.50 s · 15f`). Clicking the chip selects the transition and opens a compact anchored popover (`Crossfade` | `Dip to Black` | `Dip to White`, duration stepper/presets `0.25 s` / `0.5 s` / `1.0 s`, audio fade toggle, `Remove`).
3. **Timeline trailing menu (`Timeline Sections` `•••`) & segment context menu** — Exposes `Add Transition at Playhead (T)` (targets nearest kept join within `1.0 s`, or the join immediately after the active segment), `Apply Default Transition to All Cuts`, and `Clear All Transitions`.
4. **Audio timeline visual sync (`AudioTimeline.swift`)** — Displays matching subtle X-curve (crossfade) or V-curve (dip) fade overlays across the transition window on the stereo waveform lane so the user immediately sees video and audio transitions move together when dragging the duration handle.

No ML models or cloud services are used; everything is native AVFoundation, Metal/Core Image, and `AudioEditing` DSP running locally.

### Primary workflow (first click to export)

1. User splits a video clip in `TimelineEditor` (manually via `B`, or via Shot Detection from `Plans/30-shot-detection-and-per-shot-grading.md`) and optionally ripple-deletes an unwanted middle section.
2. User hovers over the join between `Segment 1` and `Segment 2`. A compact `+` join button appears centered on the cut line.
3. User clicks `+` (or presses `T` near the cut). A **Crossfade** (`0.5 s`, frame-snapped — e.g. `12 frames` at `24 fps`, `15 frames` at `30 fps`) is immediately applied across the join in one undoable transaction:
   - On `TimelineEditor`, a translucent crossfade ribbon spans the join with edge resize handles.
   - On `AudioTimeline`, a matching equal-power audio crossfade `X` curve appears over the exact same window.
   - If the user had ripple-deleted `>= 0.5 s` between the two segments, the crossfade pulls real source handles from the deleted gap so total edited duration stays unchanged. If fewer handles exist (e.g. a continuous split with no removed frames), the crossfade overlaps the adjacent segment tails/heads and notes `"Shortens clip by 0.50s"` inside the popover.
4. User scrubs or presses `Space` across the join. `Viewer` plays a smooth linear-light crossfade at 60 fps (applying each shot's own per-shot grade independently before blending if Plan 30 overrides are present) alongside the equal-power stereo audio crossfade.
5. User drags either edge handle of the transition ribbon to widen it to `1.0 s` (`30f`), or clicks the ribbon to switch the type to **Dip to Black** or **Dip to White** (which fades down to black/white and back up centered on the cut without needing handles or shortening clip duration).
6. User exports via `Export`. `VideoExport` and `AudioPipe` render the identical linear-light video blend and equal-power audio curve frame-for-frame.

### Secondary workflows

- **Apply to all cuts at once:** On a clip split into 8 shots, user opens `Timeline Sections` (`•••`) → **Add Crossfade to All Joins** (or **Dip to Black on All Joins**), applying transitions to every kept-to-kept join in one undoable transaction.
- **Swap or remove via keyboard:** Clicking a transition chip focuses it (`ShortcutScope.timelineSelection`); pressing `Delete` / `⌫` removes the transition while preserving the cut and segments intact. Pressing `⌥T` cycles the selected transition through `Crossfade → Dip to Black → Dip to White`.
- **Editing grades while parked mid-transition:** User pauses the playhead at the 50% midpoint of a crossfade between `Shot 1` and `Shot 2` and drags `Exposure` or `Warmth` in `PicturePanel`. `Viewer` re-renders the transition live at 60 fps without rebuilding `AVPlayerItem`.
- **CLI-driven transitions:** A script splits a clip, removes a middle section, places a `0.75 s` crossfade on join 1 and a `0.5 s` dip-to-black on join 2 via `lutty-cli timeline transition set`, and exports headlessly.

### Exact controls, states, shortcuts, and mockups

#### Timeline strip with active transition & hovered empty join (`TimelineEditor.swift`)

```
+----------------------------------------------------------------------------------------------------+
| [✂] [⌫] | [==== Seg 1 ====][╳ 0.5s ╳][==== Seg 2 ====](+)[==== Seg 3 ====] | [Ripple] [•••]        |
|                             ^       ^                  ^                                           |
|                       drag handles (6pt)        hover join badge                                   |
|                                                                                                    |
| Audio:  | ~~~~~~~~~~~~~~~~\   /~~~~~~~~~~~~~~~~~~~~~~~~~~~|~~~~~~~~~~~~~~~~~  (AudioTimeline.swift)|
|                            \ /  (equal-power audio X-fade)                                         |
+----------------------------------------------------------------------------------------------------+
```

#### Transition popover (anchored above selected transition chip, `244 pt` wide)

```
+----------------------------------------+
| Transition                        [×]  |
| [ Crossfade | Dip Black | Dip White ]  |
|                                        |
| Duration    [ − ]  0.50 s (15f)  [ + ] |
|             [0.25s] [0.5s] [1.0s]      |
| [✓] Matching audio fade (equal-power)  |
| ⓘ Uses 0.50s handles (duration kept)   |
|                              [Remove]  |
+----------------------------------------+
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Shortcut (`Shortcuts.swift`) | Accessibility Name |
|---|---|---|---|---|---|
| Hover Join `+` Badge | Centered on any kept-to-kept join without a transition | Hidden until hover | `Add Crossfade at cut (T)` | `addTransition` (`T`, scope `.video`) | `"Add Transition at Cut <N>"` |
| Transition Ribbon Chip | Centered over join on `TimelineEditor` strip | — | `<Kind> · <duration>s (<frames>f) — click to edit, drag edges to resize` | `cycleTransitionKind` (`⌥T`, scope `.timelineSelection`) | `"<Kind> Transition, <duration> seconds"` |
| Left / Right Duration Handle | `6 pt` outer edges of transition chip | — | `Drag to resize transition duration` | — | `"Resize Transition Duration"` |
| Kind Segmented Control | Transition popover | `Crossfade` (configurable in Settings) | `Choose Crossfade, Dip to Black, or Dip to White` | — | `"Transition Type"` |
| Duration Stepper & Quick Chips | Transition popover (`0.10 s` min, `3.00 s` max, clamped to segment limits) | `0.50 s` (frame-snapped) | `Set transition duration in frames` | — | `"Transition Duration"` |
| `Matching audio fade` toggle | Transition popover | `On` | `Apply equal-power stereo audio crossfade or dip matching the video transition` | — | `"Matching Audio Fade"` |
| `Remove` | Transition popover footer / `⌫` when selected | — | `Remove transition and restore hard cut (⌫)` | `deleteSection` (`⌫` / `⌦`, scope `.timelineSelection` routes to transition when a transition is selected) | `"Remove Transition"` |

**Control states:**
- **Idle (no transition on join):** Subtle `1 pt` vertical cut seam; `+` pill fades in on hover (`120 ms`).
- **Selected / editing:** Accent border around transition ribbon, popover anchored above join; dragging handles updates ribbon width and audio curve live at 60 fps and commits one `EditHistory` entry on pointer up.
- **Clamped duration:** If an adjacent segment is short (e.g. `0.6 s`), the maximum transition duration clamps automatically to `min(3.0 s, floor(min(leftDuration, rightDuration) / 2))` (leaving `>= 1` non-transition frame on each side and never colliding with a neighboring join's transition). Handle drag stops cleanly at the clamp with a muted caption `"Max 0.30s (limited by adjacent segment)"`.
- **Disabled / hidden:** Joins adjacent to a `.gap` section (non-ripple deleted) never show a `+` transition badge because transitions only apply between two kept segments. Still images never show `TimelineEditor`.
- **Failed / invalid:** If a clip has no video track or duration `< 4` frames, transition controls stay disabled with tooltip `"Clip too short for transitions"`.

### Integration with History, Automation, Batch, Export, Tutorials, and Settings

- **History (`EditHistory.swift`):** Adding, resizing, changing kind, toggling audio fade, or removing transitions records a `.timeline` history entry (`"Add Crossfade"`, `"Resize Transition (0.80s)"`, `"Switch to Dip to Black"`, `"Remove Transition"`). Because transitions live inside `TimelineEdits`, undo/redo restores cuts, ripple deletes, and transitions atomically.
- **Automation (`AutomationWorkflow.swift`):** `TimelineEdits.AutomationChange` gains optional `transitions: [TimelineTransition]` (keyed by boundary timestamp) plus a batch-friendly `applyDefaultTransitionToAllJoins(kind:duration:)` action.
- **Batch (`BatchPanel.swift`):** No separate UI clutter; Automation steps that split and add transitions execute cleanly across a batch.
- **Portable Recipe (`PortableEditRecipe.swift`):** Transitions are timeline-structural (like cuts and deletes) and remain excluded from `PortableEditRecipe` (which transfers grades/audio/crop across unrelated clips).
- **Export (`VideoExport.swift`, `ProductionExport.swift`):** Uses the exact same A/B composition + linear-light `GradeEngine.renderTransition` + `AudioEditing` equal-power ramp pipeline as live preview.
- **Help Tutorials (`TutorialGuide.swift`):** Extends `TutorialGuide.video` (or adds a short `TutorialGuide.transitions` `"Smooth Cuts with Transitions"`) using `Samples/Extra/Lavender-Rec709.mp4`: split clip, ripple-delete a short middle beat, click `+` on the join, preview crossfade, export.
- **Settings (`LuttySettingsPanel.swift`):** Under `Settings › Tools`, adds `Default transition` (`Crossfade` | `Dip to Black` | `Dip to White`) and `Default transition duration` (`0.25 s` | `0.5 s` | `0.75 s` | `1.0 s`, default `0.5 s`).

### Interaction with ripple delete, non-ripple delete, and cuts (exact rules)

| User Action | Effect on Existing Transitions |
|---|---|
| **Non-ripple delete of segment $S$** (`disposition = .gap`) | Any transition attached to the left or right join of $S$ is **removed** automatically (logged inside the same undo step), because $S$ is now a silent black gap, not a kept segment. |
| **Ripple delete of segment $S$** (`disposition = .remove`) | Transitions on $S$'s left and right joins are removed; if both remaining neighbors $L$ and $R$ are kept segments, they now meet at a fresh clean hard-cut join (with $S$'s duration now available as real source handles for a new zero-shortening Crossfade!). |
| **Split inside a segment carrying a transition on an edge** | Existing transitions on the segment's outer joins remain attached; their durations are re-clamped against the newly shortened half-segment so two transitions can never overlap inside one segment. |
| **Drag duration handle** | Continuously re-clamps to `min(3.0 s, leftAvailableHalf, rightAvailableHalf)` where `availableHalf` respects any transition already present on the segment's *opposite* end (sum of left-half + right-half transitions on any segment `<= segment.duration - 2 frames`). |
| **Reset Cuts (`resetCuts`)** | Clears all sections and all transitions in one undoable `.timeline` step. |

### Latency targets

- Adding/changing/removing a transition (rebuilding A/B `AVMutableComposition` + `AVMutableAudioMix`): `< 40 ms` for clips under 10 minutes.
- Dragging duration handle in `TimelineEditor`: `60 fps` live UI feedback; `AVPlayerItem` composition rebuild debounced on pointer-up (with live `Viewer` preview scrubbing during drag).
- Real-time playback across a 4K 30 fps transition in `Viewer`: `< 12 ms` per composited frame on Apple Silicon (two linear-light passes + single Metal blend kernel).

---

## Model and platform

No ML models are required. Transitions are built strictly on native macOS 14+ Apple media frameworks and Lutty's existing Metal/Core Image render spine:

| Capability | Apple API / Module | Documentation URL | Minimum macOS | Notes |
|---|---|---|---|---|
| **A/B Track Timeline Assembly** | `AVMutableComposition`, `AVMutableCompositionTrack` (`AVFoundation`) | `https://developer.apple.com/documentation/avfoundation/avmutablecomposition` | macOS 14.0+ | Two alternating video tracks (A/B) and two alternating audio track sets (A/B) built only when `timeline.hasTransitions == true`; single-track path untouched otherwise. |
| **Synchronized Dual-Frame Preview** | `AVMutableVideoComposition` + custom `AVVideoCompositing` (`AVFoundation`) | `https://developer.apple.com/documentation/avfoundation/avvideocompositing` | macOS 14.0+ | Delivers synchronized `(pixelBufferA, pixelBufferB)` frames to `TransitionFrameMailbox` at exact rational `CMTime` for live GPU grading + linear blend in `Viewer`. |
| **Linear-Light Blending** | Core Image `CIColorKernel` / Metal (`StyleKernels.swift`) | `https://developer.apple.com/documentation/coreimage/cicolorkernel` | macOS 14.0+ | Blends graded Frame A and Frame B in working linear Rec.709 (or dip colour `0.0` / `1.0` linear) — avoids gamma-encoded/S-Log3 dark-band artifacts. |
| **Equal-Power Audio Fades** | `AVMutableAudioMix`, `AVMutableAudioMixInputParameters` (`AudioEditing.swift`) | `https://developer.apple.com/documentation/avfoundation/avmutableaudiomixinputparameters` | macOS 14.0+ | Extends existing `BoundaryFade` piecewise-linear ramp builder to 8-segment equal-power `cos(π/2·t)` / `sin(π/2·t)` curves across transition windows. |
| **Headless Export Pump** | `AVAssetReader` + dual `AVAssetReaderTrackOutput` (`VideoExport.swift`) + `AVAssetReaderAudioMixOutput` | `https://developer.apple.com/documentation/avfoundation/avassetreadertrackoutput` | macOS 14.0+ | Reads Track A and Track B frames directly in lockstep with rational output timestamps and feeds the exact same `GradeEngine.renderTransition` kernel. |

---

## Implementation

Resolve kept spans, gaps, per-segment speed and freezes first. Resolve joins and edited overlap windows second. A sample in a crossfade has two segment IDs, two source times and weights. Use that full mapping for picture, shot grades, masks and audio. The single-time UI and caption projection switch to the incoming side at the midpoint, with incoming winning ties. Use half-open rational ranges. Keep audio gains and picture/style keyframes source-timed per branch. Ordinary text overlays are edited-time items and remap by stable segment ID and source anchor on duration edits, in the same transaction. Captions persist source-timed tokens, reproject through the final mapping and omit deleted handles and remain hidden across gaps and silent freezes. Source-time analyses and shot boundaries remain immutable when speed or joins change.

### Rational time and handle math (`TimelineEdits.swift`)

The formulas below apply to unit-rate boundaries. For a retimed join, compute edited durations from `TimelineRetimingMap`. Set both handles to zero if either side has a non-unit rate or a ramp at the edge, so a crossfade consumes D edited time of overlap. A dip keeps duration. Clamp to available edited segment spans and the opposite join before committing. Joins adjacent to frozen or gap sections are ineligible. Revalidate an existing transition when speed changes, keeping the prior duration if eligible and clamping or removing it atomically with the speed edit. Both A/B audio branches apply their retime and source gain before equal-power mixing. Title and caption layers composite once after the blend.

Store transition time as rational CMTime and choose integer frame counts on the exact resolved FrameRate, including NTSC fractional rates. Use TimelineEdits.timeScale when exactly representable and keep the original timescale otherwise.

```swift
public struct TimelineTransition: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case crossfade
        case dipToBlack
        case dipToWhite
    }

    public let id: UUID
    /// UUID of the incoming (right-hand) Section at a kept-to-kept join.
    public var joinSectionID: UUID
    public var kind: Kind
    /// Rational duration snapped to integer frames on the resolved FrameRate grid.
    public var durationValue: Int64
    public var durationTimeScale: Int32
    public var audioFadeEnabled: Bool
}
```

**Exact placement for join between kept segment $A$ (`source [sA, eA]`) and kept segment $B$ (`source [sB, eB]`, where $e_A \le s_B$):**
Let frame duration be $\Delta = \text{frameDuration}$ (rational `CMTime`), and transition duration be $D = k \cdot \Delta$ ($k \ge 2$ frames), split into $D_{\text{out}} = \lfloor k/2 \rfloor \cdot \Delta$ and $D_{\text{in}} = (k - \lfloor k/2 \rfloor) \cdot \Delta$.

1. **Dip to Black / Dip to White (non-overlapping, duration-preserving):**
   - No handle pull and zero timeline shortening: edited join time $t_{\text{join}} = t_A + (e_A - s_A)$ stays unchanged.
   - Transition active window in edited time: $[t_{\text{join}} - D_{\text{out}},\, t_{\text{join}} + D_{\text{in}}]$.
   - Normalize elapsed time separately over each leg. Fade A into the dip colour with smoothstep over the outgoing leg. At the exact join draw the dip colour. Fade from that colour into B over the incoming leg. For a 15-frame dip, the join is after seven frames. Audio reaches silence at that same rational time.
   - Audio (when `audioFadeEnabled`): equal-power fade-out on A across $[t_{\text{join}} - D_{\text{out}}, t_{\text{join}}]$ and equal-power fade-in on B across $[t_{\text{join}}, t_{\text{join}} + D_{\text{in}}]$.
2. **Crossfade (handle-first, overlap-fallback, zero duplicated source frames):**
   - Available removed source between $A$ and $B$: $H = s_B - e_A \ge 0$.
   - Outgoing handle used: $h_{\text{out}} = \min(\lfloor H / 2 \rfloor_{\text{frame}}, D_{\text{out}})$.
   - Incoming handle used: $h_{\text{in}} = \min(\lfloor (H - h_{\text{out}}) \rfloor_{\text{frame}}, D_{\text{in}})$.
   - Overlap shortening: $\sigma = D - (h_{\text{out}} + h_{\text{in}}) \ge 0$.
   - Track A plays source $[s_A, e_A + h_{\text{out}}]$ at edited $[t_A,\, t_A + (e_A - s_A) + h_{\text{out}}]$.
   - Track B starts at edited time $t_{B,\text{start}} = t_A + (e_A - s_A) - \sigma - h_{\text{in}}$ with source $[s_B - h_{\text{in}},\, e_B]$.
   - Overlap window in edited time: $[t_{B,\text{start}},\, t_{B,\text{start}} + D]$ (exact length $D$).
   - Because $h_{\text{out}} + h_{\text{in}} \le s_B - e_A$, $e_A + h_{\text{out}} \le s_B - h_{\text{in}}$ always holds: Track A and Track B never overlap identical source frames.
   - Video blend: `mix(gradedLinearA, gradedLinearB, smoothstep(0, 1, p))` in working linear Rec.709.
   - Audio (when `audioFadeEnabled`): Track A equal-power ramp `1 → 0` (`cos(π/2·p)`) and Track B equal-power ramp `0 → 1` (`sin(π/2·p)`) across the exact overlap window $[t_{B,\text{start}},\, t_{B,\text{start}} + D]$ via 8-segment piecewise-linear `AVMutableAudioMixInputParameters` ramps.

### New files to add

| Target | File | Key Types & Responsibilities |
|---|---|---|
| `LuttyCore` | `Sources/LuttyCore/TimelineTransitions.swift` | `TimelineTransition`, `ResolvedTransition` (edited `CMTimeRange`, `kind`, `leftSegmentID`, `rightSegmentID`, `leftTrackIndex: 0\|1`, `rightTrackIndex: 0\|1`, `handleUsed: CMTime`, `timelineShortening: CMTime`, `audioFadeEnabled`), `TimelineEdits.resolvedTransitions(for:frameRate:)`, clamping & validation rules (`clampedDuration`, `sanitizedTransitions`), `TransitionLayout` (A/B track placement table). |
| `LuttyCore` | `Sources/LuttyCore/TransitionCompositor.swift` | `TransitionKernel` (`CIColorKernel` in working linear Rec.709 for Crossfade, Dip to Black, Dip to White), `GradeEngine.renderTransition(from:gradeA:to:gradeB:transition:progress:at:includeText:)`, `TransitionFrameMailbox` (lock-protected ring storing recent `(CMTime, CVPixelBuffer?, CVPixelBuffer?)` from `LuttyTransitionVideoCompositor`), `LuttyTransitionVideoCompositor: NSObject, AVVideoCompositing`. |
| `LuttyApp` | `Sources/LuttyApp/TimelineTransitionOverlay.swift` | Hover `+` join buttons, active transition bowtie ribbons, `6 pt` draggable edge duration handles with live frame tooltip, and `TransitionPopoverView`. |

### Existing files to modify (verified symbols)

| File | Changes |
|---|---|
| `Sources/LuttyCore/TimelineEdits.swift` | Add `public var transitions: [TimelineTransition]` (default `[]`) to `TimelineEdits`. Update `changesPlayback` to `sections.contains { $0.disposition != .keep } \|\| !transitions.isEmpty`. Update `segments(for:)` / `editedDuration(for:)` to subtract crossfade overlap shortenings $\sum \sigma_i$ in rational `CMTime`. Update `asset(from original: AVURLAsset)` to build **2 alternating video tracks (Track A / Track B)** and **2 alternating audio tracks per source audio track** when `!transitions.isEmpty` (falling back to the fast single-track path when `transitions.isEmpty`). Sanitize/re-clamp `transitions` inside `split`, `setDisposition` (delete/ripple), and `reset`. |
| `Sources/LuttyCore/AudioEditing.swift` | Extend `boundaryFades(for:)` to accept `resolvedTransitions: [ResolvedTransition]`: suppress the 8 ms anti-click `BoundaryFade` at joins that carry an active transition with `audioFadeEnabled == true`, and emit 8-segment equal-power `cos`/`sin` fade ramps on Track A and Track B across each transition window in `applyBoundaryFades` / `makeAudioMix`. |
| `Sources/LuttyCore/Grade.swift` | Expose `GradeEngine.renderTransition(from:gradeA:to:gradeB:kind:progress:at:includeText:)`, calling `render` up to working linear space for each side with its own resolved shot grade (from Plan 30) and blending via `TransitionKernel` before final display/output transform and text overlays. |
| `Sources/LuttyCore/StyleKernels.swift` | Register `luttyTransitionBlend` MSL `CIColorKernel` (Crossfade + Dip to Black + Dip to White with smoothstep curve). |
| `Sources/LuttyCore/VideoExport.swift` | Update `ExportVideoSource` and `ExportFrames`: when `timeline.hasTransitions`, attach two `AVAssetReaderTrackOutput`s (Track A and Track B) to the same `AVAssetReader`. For each output frame at rational `CMTime`, if `t` falls inside a `ResolvedTransition`, read both Track A and Track B frames for `t` and invoke `ProductionExport.renderTransition(...)`; otherwise read the single active track as today. |
| `Sources/LuttyCore/ProductionExport.swift` | Add `ProductionExport.renderTransition(...)` delegating to `GradeEngine.renderTransition(...)` with the same colour-space / HDR / crop / text pipeline as `ProductionExport.render(...)`. |
| `Sources/LuttyCore/Shortcuts.swift` | Add `addTransition` (`T`, scope `.video`) and `cycleTransitionKind` (`⌥T`, scope `.timelineSelection`) to `ShortcutAction`. |
| `Sources/LuttyCore/TutorialGuide.swift` | Add `TutorialGuide.transitions` and `TutorialAction.Kind` cases `.addTransition`, `.editTransition`. |
| `Sources/LuttyApp/LibraryStore.swift` | `TimelineEdits` is already encoded inside `LibrarySnapshot.Edit.timeline`; decode `transitions` as optional (`decodeIfPresent([TimelineTransition].self, forKey: .transitions) ?? []`) for 100% backward compatibility with existing `library.sqlite` files. |
| `Sources/LuttyApp/TimelineEditor.swift` | Mount `TimelineTransitionOverlay` over the `29 pt` segment strip, support transition selection state (`selectedTransitionID: UUID?`) alongside `selectedSectionID`, route `Delete` key to remove selected transition when active, and add `Add Crossfade to All Cuts` / `Clear All Transitions` to the `Timeline Sections` menu. |
| `Sources/LuttyApp/AudioTimeline.swift` | Draw subtle X-fade / dip envelope curves across each `ResolvedTransition.editedRange` over the stereo waveform. |
| `Sources/LuttyApp/Viewer.swift` | Extend `ViewerRenderFrame` with `.transition(a: CVPixelBuffer, b: CVPixelBuffer, progress: Double, kind: TimelineTransition.Kind, leftSegmentID: UUID, rightSegmentID: UUID)` so `Renderer` (`MTKViewDelegate`) renders live transitions with zero `AVPlayerItem` rebuild when grading sliders change. |
| `Sources/LuttyApp/LuttyApp.swift` | Attach `AVMutableVideoComposition` (`customVideoCompositorClass = LuttyTransitionVideoCompositor.self`) to `AVPlayerItem` when `timeline.hasTransitions`; read synchronized dual frames from `TransitionFrameMailbox` in `frame(using:hostTime:)`; add `setTransition`, `updateTransitionDuration`, `removeTransition`, `applyDefaultTransitionToAllJoins`, `clearTransitions`. |
| `Sources/LuttyCLI/Workspace.swift`, `UIActions.swift`, `Contract.swift` | Add `lutty-cli timeline transition` subcommands and UI actions (`add-transition`, `remove-transition`). |

### Concurrency, caching, and memory budgets

- **Zero overhead when unused:** Clips with `transitions.isEmpty` bypass A/B composition, `AVVideoCompositing`, and dual `AVAssetReaderTrackOutput` completely — zero regressions on existing playback/export paths.
- **Memory budget:**
  - Preview `TransitionFrameMailbox` retains at most 2 pairs of `CVPixelBuffer`s (`~32 MB` peak at 4K 10-bit BGRA/420f), flushed on seek, clip switch, or transition exit.
  - Export dual-track `AVAssetReader` keeps at most 1 lookahead sample buffer per track (`~16–32 MB` peak at 4K), released inside `autoreleasepool` every frame.
- **Rational time & text overlay consistency:** Because `editedDuration` and segment start times shift by $-\sigma$ when a handle-less Crossfade shortens the clip, `TimelineEdits.mapEditedToSource` and `TimelineEdits.mapSourceToEdited` account for $\sum \sigma_i$, and `EditHistory.MediaPatch.conflicts(with:)` already flags `.timeline` vs `.text` conflicts cleanly.

---

## CLI contract

```bash
# Add or update a transition at a kept-to-kept join (join index is 1-based, or pass --section-id <uuid>)
lutty-cli timeline transition set <media-path> \
  (--join <index> | --section-id <uuid> | --all) \
  --kind crossfade|dip-to-black|dip-to-white \
  [--duration <seconds>] \
  [--audio-fade true|false] \
  [--workspace <path>] [--json]

# Inspect resolved transitions (including exact frame counts, handle usage, and duration delta)
lutty-cli timeline transition list <media-path> [--workspace <path>] [--json]

# Remove one or all transitions
lutty-cli timeline transition remove <media-path> \
  (--join <index> | --section-id <uuid> | --all) \
  [--workspace <path>] [--json]

# UI parity actions (Sources/LuttyCLI/UIActions.swift)
lutty-cli ui action add-transition
lutty-cli ui action remove-transition
```

**Example JSON output (`lutty-cli timeline transition list`):**
```json
{
  "media": "/path/to/clip.mp4",
  "editedDurationSeconds": 11.5,
  "frameRate": { "numerator": 30000, "denominator": 1001 },
  "transitions": [
    {
      "id": "9E3B1D20-...",
      "joinIndex": 1,
      "joinSectionID": "4A2C8F11-...",
      "kind": "crossfade",
      "durationSeconds": 0.5005,
      "durationFrames": 15,
      "handleUsedSeconds": 0.5005,
      "timelineShorteningSeconds": 0.0,
      "editedStartSeconds": 3.7371,
      "editedEndSeconds": 4.2376,
      "audioFadeEnabled": true
    }
  ]
}
```

---

## Verification

### Unit tests (`Tests/LuttyCoreTests/`)

- `TimelineTransitionTests.swift`:
  - **Rational frame snapping:** Adding a `0.5 s` transition on `23.976`, `24`, `29.97`, `30`, and `60` fps clips produces exact integer frame durations at `CMTimeScale = 120_000` with zero drift across 20 sequential joins.
  - **Handle-pull vs overlap-shorten math:**
    - On a clip with a `1.0 s` ripple-deleted gap (`[0, 4]` keep, `[4, 5]` remove, `[5, 9]` keep), a `0.5 s` Crossfade uses `0.5 s` of handles, `timelineShortening == 0`, total `editedDuration == 8.0 s`, and Track A/B source ranges never overlap.
    - On a continuous split (`[0, 5]` keep, `[5, 10]` keep), a `0.5 s` Crossfade has `handleUsed == 0`, `timelineShortening == 0.5 s`, total `editedDuration == 9.5 s`, and Track A/B source ranges never overlap.
    - A `0.5 s` Dip to Black / Dip to White on either join has `timelineShortening == 0` and preserves exact edited duration.
  - **Delete & clamping invariants:**
    - Non-ripple deleting a segment removes transitions on both adjacent joins.
    - Ripple deleting a middle segment removes old transitions and leaves a clean kept-to-kept join.
    - Two transitions on opposite ends of a `1.0 s` segment clamp cleanly so their half-durations never overlap inside the segment.
  - **Linear-light blend & per-shot grade test:** Synthetic red Shot A (`(1, 0, 0)` linear) and green Shot B (`(0, 1, 0)` linear) at `progress = 0.5` produce linear `(0.5, 0.5, 0)` (no dark sRGB gamma dip), and Dip to Black at the cut produces exact `(0, 0, 0)` while Dip to White produces exact `(1, 1, 1)`.
  - **Audio crossfade energy test:** Using `Samples/Extra/Lavender-Stereo-Demo.mp4`, verify equal-power audio crossfade maintains constant RMS within `±0.5 dB` across the midpoint for decorrelated equal-level signals and produces zero clicks (no sample jump `> 0.05`) at transition start/end; verify Dip to Black with `audioFadeEnabled = true` drops RMS below `-60 dBFS` at the exact midpoint.
  - Test identical and opposite-polarity low-level signals before limiting. Equal-power gains produce +3.01 dB and cancellation respectively at midpoint. Check the sampled join colour, audio nadir and unchanged duration on three-frame and 15-frame dips.
  - **Preview vs Export parity:** Export `Samples/Extra/Lavender-Rec709.mp4` split with a `0.5 s` Crossfade and a `0.5 s` Dip to Black via `VideoExport`; verify decoded midpoint frames match `GradeEngine.renderTransition` within `<= 1/255` mean channel delta and exact expected output frame count.
  - **Persistence & History:** `LibrarySnapshot.Edit` backward compatibility (decoding snapshots with no `transitions` key) + full undo/redo across add, resize, kind change, ripple delete, and remove.

### Performance & UI verification

- **Performance:** Composition rebuild `< 40 ms`; 4K 30 fps transition frame render `< 12 ms`; export throughput regression `< 10%` on clips with transitions and `0%` on clips without transitions.
- **UI verification (`lutty-cli ui screenshot` & `view layout`):**
  - Verify `TimelineEditor` (`40 pt`) renders hover `+` badges and transition ribbons without clipping or shifting `AudioTimeline` (`58 pt`) or `Filmstrip`.
  - Verify `TransitionPopoverView` anchors cleanly above the join without overlapping `Viewer` transport controls.
  - Run `TutorialGuide.transitions` step verification.

---

## Stages

1. **Stage 1 — Transition data model, rational handle math & A/B composition:** Implement `TimelineTransitions.swift`, extend `TimelineEdits.swift` (`transitions`, `resolvedTransitions`, A/B video/audio `AVMutableComposition`, delete/split sanitization), extend `AudioEditing.swift` equal-power ramps, and add `TimelineTransitionTests.swift`.
2. **Stage 2 — Linear-light `TransitionCompositor` & dual-track `VideoExport` parity:** Add `TransitionCompositor.swift`, `luttyTransitionBlend` in `StyleKernels.swift`, `GradeEngine.renderTransition`, `ProductionExport.renderTransition`, and dual-track `ExportVideoSource` / `ExportFrames` in `VideoExport.swift`; verify preview/export pixel parity and audio RMS tests.
3. **Stage 3 — Live preview (`AVVideoCompositing` + `Viewer`) & CLI:** Wire `LuttyTransitionVideoCompositor` + `TransitionFrameMailbox` into `LuttyApp.swift` and `Viewer.swift` (zero-rebuild live grading on transition frames), add `LibrarySnapshot` & `EditHistory` integration, and ship `lutty-cli timeline transition set|list|remove`.
4. **Stage 4 — Timeline UI, Audio waveform sync, Shortcuts & Tutorial:** Build `TimelineTransitionOverlay.swift` (hover `+`, bowtie ribbon, `6 pt` duration handles, `TransitionPopoverView`), sync X/V fade curves in `AudioTimeline.swift`, add `Shortcuts` (`T`, `⌥T`), Settings defaults, and `TutorialGuide.transitions`.

---

## Risks and open questions

- **`AVVideoCompositing` frame timing vs `AVPlayerItemVideoOutput` latency:** `AVVideoCompositing` can run 1–2 frames ahead of `AVPlayerItemVideoOutput.copyPixelBuffer(forItemTime:)`. Mitigation: size `TransitionFrameMailbox` as a small 6-entry ring keyed by quantized `CMTime` (matching within `±0.5` frame duration) so `Viewer` always retrieves the exact pair for `itemTime`, falling back seamlessly to the compositor's output pixel buffer if a scrub misses the ring.
- **Dip to White luminance in HDR / EDR:** On HDR10 / P3 EDR timelines (`QUEUE.md` HDR/EDR viewer), dipping to SDR diffuse white (`1.0` linear, ~203 nits) is comfortable to the eye whereas dipping to peak HDR (`10.0+` linear, 1000+ nits) causes harsh viewer flash. Plan sets Dip to White target to **`1.0` diffuse white** in working linear space on both SDR and HDR timelines.
- **Variable Frame Rate (VFR) iPhone clips:** VFR clips can have uneven sample durations near joins. Mitigation: reuse `TimelineEdits.snapToVideoSample` and the clip's nominal `FrameRate` (from `QUEUE.md` frame-rate policy) when computing transition frame counts and clamping handles, ensuring `AVAssetReader` and `AVMutableComposition` never encounter zero-duration track segments.
