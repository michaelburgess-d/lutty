# Plan 110 · Cut-Boundary Video Transitions, Audio Crossfades & J/L Cuts

> **Status:** Approved by owner (7 Dec 2026 — Option A, full Tier 1) — Ready for implementation.
> **Scope:** `LuttyCore` (`TimelineTransitions`, `TransitionCompositor`, `TransitionVideoCompositor`, `TimelineEdits`, `TimelineTimeMap`, `AudioEditing`, `VideoExport`, `AutomationWorkflow` v19), `LuttyTimeline`, `LuttyApp` (`WorkspacePlayback`, `Viewer`, `TransitionInspectorView`, `NLETransitionAndBadges`), `LuttyCLI`, tests.
> **Depends on:** Plans 32 (design), 42, 62, 109.
> **Boundary:** Zero edits to `Sources/LuttyCore/Unify/`.

---

## 1. Goal & Motivation

Single-clip video editing in Lutty currently supports **only hard cuts** (`NLETimelineCapabilities.singleClipVideo.canEditTransitions == false`), even though `TimelineTimeMap` already outputs 2-branch overlap samples, `NLETransitionJoinView` already draws transition bowties/handles on the timeline, and `AudioEditing.BoundaryCrossfade` already decodes source handles at ripple joins (hardcoded to a 20 ms de-click).

This plan adds a cohesive, linear-light HDR-safe **Cut-Boundary Transition & Audio J/L Cut engine** with **100% Preview == Export pixel and audio parity**:

1. **Curated 8-Transition Linear-Light HDR Set (`TimelineTransitionKind`):**
   - `dissolve` (**Cross Dissolve**) — linear-light blend (no dark sRGB mid-dip)
   - `dipBlack` (**Dip to Black**) & `dipWhite` (**Dip to White**)
   - `slide` (**Slide / Push** — 4 directions: left, right, up, down, smoothstep easing)
   - `wipe` (**Wipe** — 4 directions + soft feather)
   - `whipBlur` (**Whip Blur** — directional motion-blur push + crossfade)
   - `zoomCut` (**Zoom Cut** — outgoing punch-in / incoming settle + subtle radial blur)
   - `flash` (**Flash Cut** — warm/white highlight bloom decay)
   - `filmBurn` (**Film Burn** — procedural amber/red halation light-leak additive sweep)
2. **Handle-Clamped Overlap Geometry:**
   - Stored on `TimelineEdits.transitions: [TimelineTransition]`, keyed by incoming `Section.id` (keeping `Section` source-coordinate invariants intact; Codable backward-compatible with older files).
   - Pulls overlap frames from available source handles on outgoing tail and incoming head, clamped automatically to `min(requested, outgoingTailHandle, incomingHeadHandle, 0.45 * min(segA, segB))` — keeping cut timing and timed overlays aligned and reporting effective duration honestly when handles are short.
3. **Extended Audio Crossfades & J/L Cut Split Offsets:**
   - Extends `AudioEditing.BoundaryCrossfade` from fixed `0.010 s` de-click to user-configured constant-power (`cos`/`sin`) transition audio crossfade (`0.0...2.0 s`, defaulting to match video transition duration when linked).
   - Adds `audioSplitOffset: Double` (`-3.0...+3.0 s`, clamped to source handles) per cut join: negative values create a **J-Cut** (incoming audio enters before the picture cut), positive values create an **L-Cut** (outgoing audio trails over the incoming picture), using the exact same source-handle PCM decoding path for preview and export.
4. **100% Preview == Export Parity:**
   - **Shared `TransitionCompositor`:** Single Core Image / Metal compositing implementation in working linear RGBAh, invoked identically by `Viewer` (live preview) and `VideoExport` (file export). Each branch (`outgoing` and `incoming`) is graded independently with its own `pictureOwner` (`Section.id`) *before* transition compositing, and post-transition film grain runs once over the blended output.
   - **Live Preview (`AVVideoComposition` + `TransitionFrameMailbox`):** When `timeline.hasTransitions`, `TimelineEdits.asset(from:)` alternates kept segments across 2 composition video tracks (A & B) with overlapping ranges and attaches `TransitionVideoCompositor` (`AVVideoCompositing`), which passes both `CVPixelBuffer`s + progress + section IDs through a lock-free `TransitionFrameMailbox` to `Viewer.swift`. When `transitions.isEmpty`, the existing zero-overhead 1-track path is preserved unchanged.
   - **Export (`VideoExport.swift`):** Uses `TimelineTimeMap.samples(atEditedTime:)` 2-branch samples to decode A & B frames, grades each side with its section ID, and blends through the exact same `TransitionCompositor`.

---

## 2. File Ownership & Key APIs

### 2.1 Core Model & Compositor (Wave 1A)
- **`Sources/LuttyCore/TimelineTransitions.swift` (new):**
  - `TimelineTransitionKind`, `TransitionDirection` (`left`, `right`, `up`, `down`), `TimelineTransition` (`incomingSectionID: UUID`, `kind`, `duration: Double`, `direction`, `feather: Double`, `audioCrossfadeDuration: Double?`, `audioSplitOffset: Double`).
  - Handle availability and effective-duration clamp helpers.
- **`Sources/LuttyCore/TransitionCompositor.swift` (new):**
  - `TransitionCompositor.composite(outgoing: CIImage, incoming: CIImage, transition: TimelineTransition, progress: Double, canvasExtent: CGRect) -> CIImage` — deterministic linear-light RGBAh Core Image / Metal shaders bounded strictly to `canvasExtent`.
- **`Sources/LuttyCore/TimelineEdits.swift`:**
  - Add `public var transitions: [TimelineTransition] = []`, `public var hasTransitions: Bool`, lookup/set/clear/prune mutators (auto-pruning transitions when an incoming section is deleted or split), and `AutomationChange` cases (`setTransition`, `clearTransition`, `setAudioSplitOffset`).
- **`Sources/LuttyCore/TimelineTimeMap.swift`:**
  - Resolve active `TimelineTransition` overlaps in `samples(atEditedTime:)` returning weighted 2-branch samples `(outgoing, incoming, transition, progress)` and keeping handle-pull timing consistent across retimed/ramped sections.
- **`Sources/LuttyCore/AudioEditing.swift`:**
  - Extend `BoundaryCrossfade` planning and PCM splice rendering to honor per-join `audioCrossfadeDuration` and `audioSplitOffset` (J/L cuts) with automatic handle clamping and equal-power curves.
- **`Tests/LuttyCoreTests/TimelineTransitionTests.swift` (new):**
  - Unit tests covering Codable round-trip, handle clamping, J/L audio offset math, 2-branch `TimelineTimeMap` sampling, and pixel tests for all 8 transition kinds at `progress = 0.0, 0.5, 1.0`.

### 2.2 Pipeline Integration, Live Preview & UI (Waves 2, 3A, 3B, 4A, 4B)
- **`Sources/LuttyCore/TransitionVideoCompositor.swift` (Wave 2):** `AVVideoCompositing` custom compositor + lock-free `TransitionFrameMailbox` + dual-track A/B `AVMutableComposition` builder helper.
- **`Sources/LuttyCore/VideoExport.swift` & `AutomationWorkflow.swift` (Wave 2):** Dual-branch decode & `TransitionCompositor` blend in `VideoExport`, `AutomationWorkflow` v19 transition steps.
- **`Sources/LuttyTimeline/NLETimelineModel.swift` & `SingleClipNLEAdapter.swift` (Wave 2):** Flip `NLETimelineCapabilities.singleClipVideo.canEditTransitions = true`, emit `NLETransitionItem` joins with effective duration & J/L offset metadata.
- **`Sources/LuttyApp/WorkspacePlayback.swift` & `Viewer.swift` (Wave 3A):** Wire A/B `AVVideoComposition` + mailbox into live playback and dual-branch grading in `Viewer`.
- **`Sources/LuttyApp/TransitionInspectorView.swift` (new, Wave 4A) & `NLETransitionAndBadges.swift` (Wave 4B):** Clickable cut-join bowties drilling into `Video › Edit` (`← Clip · Cut A → B`), 8-transition grid, Duration slider, Audio Crossfade & J/L Cut offset slider, plus visual J/L audio overlap indicator on the Audio lane.
- **`Sources/LuttyCLI/WorkspaceOperation+Timeline.swift` & `Contract.swift` (Wave 3B):** `timeline transition set/clear`, `timeline audio-split set`, and synthetic 64×36 Preview == Export pixel-parity tests.
