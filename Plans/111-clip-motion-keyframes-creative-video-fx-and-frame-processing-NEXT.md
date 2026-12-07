# Plan 111 · Generic Keyframes, Clip Motion (`Ken Burns` / `Follow Subject`), Creative Video FX Spans & Plan 40 Consolidation

> **Status:** Approved by owner (7 Dec 2026 — Option A, full Tier 1) — Ready for implementation.
> **Scope:** `LuttyCore` (`Keyframes`, `ClipMotion`, `FrameTransformStack`, `VideoFX`, `VideoFXKernels`, `StyleLayers`, `VTFrameProcessorPipeline`, `Grade`, `VideoExport`, `PortableEditRecipe` v10, `AutomationWorkflow` v19, `EditHistory`), `LuttyTimeline`, `LuttyApp` (`VideoEffectsPanel`, `ClipMotionControls`, `VideoFXControls`, `NLEOverlayAndAudioLanes`, `Viewer`), `LuttyCLI`, tests.
> **Depends on:** Plans 15, 40, 41, 61 (design), 62, 109.
> **Boundary:** Zero edits to `Sources/LuttyCore/Unify/`.

---

## 1. Goal & Motivation

Lutty's colour and retouch engines are strong, but regular video editing lacks three creative essentials expected in a modern macOS video editor:
1. **Keyframed Clip Motion & Auto-Reframe:** Static clips have no way to animate scale, pan, rotation, or opacity over time — no Ken Burns zoom, no talking-head punch-in jump cuts, and no **Follow Subject** auto-reframe (even though `FrameTransformStack` already concatenates warps in a single resampling pass and `ObjectTracker` / `ClickROIVideoTracker` already compute normalized per-frame subject boxes!).
2. **Creative Video FX & Time-Ranged Adjustment Spans:** Users cannot apply rhythmic or stylized video effects (`Camera Shake`, `Zoom Pulse`, `Light Leak`, `Prism Split`, `Blur`, `VHS Retro`, `Glitch`, `Glow Pulse`, `Freeze-Frame Pop`) or scope a Look/FX treatment to an arbitrary `[start, end)` time range with smooth fade-in/out.
3. **Cohesive Plan 40 Frame Processing:** Optical Flow FRC, Motion Blur, Temporal Denoise, and Super Resolution are already built in `LuttyCore`, but their controls were scattered across `Styles › Look`, `Adjustments › Detail`, and `Export`, and `VideoExport` ran FRC and Motion Blur without sharing precomputed `VTOpticalFlow`.

This plan delivers all three with **zero double-resampling**, **60 fps GPU preview**, and **100% Preview == Export pixel parity**:

1. **Generic Keyframe Engine (`Keyframes.swift`):**
   - `KeyframeEasing`: `.linear`, `.easeIn`, `.easeOut`, `.easeInOut`, `.smooth` (monotonic Fritsch–Carlson cubic Hermite, preventing overshoot), `.hold`.
   - `Keyframe<Value>` (`id`, `time: Double`, `value`, `easing`) and `KeyframedTrack<Value>` with deterministic `evaluate(at: Double, defaultValue: Value) -> Value`, add/update/delete/retime helpers, and compact Codable encoding (omitted when empty).
2. **Clip Transform Motion & 1-Click Presets (`ClipMotion.swift` + `FrameTransformStack.swift`):**
   - `ClipMotion`: keyframed tracks for `scale` (`0.25...4.0`, default `1.0`), `panX` (`-1...1`), `panY` (`-1...1`), `rotation` (`-180...180°`), `opacity` (`0...1`), plus `autoEdgeClamp: Bool` (automatically raises minimum scale when needed so zooming/panning/shaking never reveals black edges).
   - **1-Click Motion Presets** (generate editable keyframes so the user can always inspect/tweak):
     - `kenBurnsIn` (1.00× → 1.15× smooth), `kenBurnsOut` (1.15× → 1.00× smooth)
     - `driftLeft`, `driftRight` (1.12× subtle horizontal drift)
     - `punchIn` (fast 0.15 s ease 1.00× → 1.24× at playhead for talking-head emphasis)
     - `dynamicZoom` (configurable start rect → end rect)
   - **`SubjectFollowSolver` (Follow Subject Auto-Reframe):** Consumes Lutty's existing `ObjectTrack` normalized boxes and runs a critically damped low-pass spring smoother + keyframe decimation to bake smooth `panX`/`panY`/`scale` keyframes that keep a moving subject framed cleanly in 9:16 or 16:9!
   - **Single-Pass Concatenation:** Fold evaluated `ClipMotionFrameTransform` (+ procedural `CameraShake` / `ZoomPulse` offsets) directly into `FrameTransformStack` alongside `StabilisationFrameWarp`, `PictureFraming`, and `Crop` — **one resampling pass**, keeping full sharpness and keeping `TextOverlay` and `Vignette` anchored to the final delivery frame!
3. **Curated 9-Effect Creative Video FX Pack + Time-Ranged FX & Style Spans (`VideoFX.swift`, `VideoFXKernels.swift`, `StyleLayers.swift`):**
   - `VideoFXKind`:
     1. `cameraShake` — deterministic multi-harmonic Perlin/sine handheld x/y/rotation micro-warp (folded into `FrameTransformStack`)
     2. `zoomPulse` — rhythmic or single-hit scale pulse (folded into `FrameTransformStack`)
     3. `lightLeak` — procedural warm/cool film-burn light-leak additive screen glow
     4. `prismSplit` — radial/directional chromatic RGB channel separation
     5. `blur` — Gaussian / Directional / Radial time-ranged blur (great behind titles or focus transitions)
     6. `vhsRetro` — subtle chroma bleed, scanlines, tracking jitter, and grain
     7. `glitch` — deterministic seeded horizontal band slice & RGB shift
     8. `glowPulse` — time-ranged dreamy bloom/halation pulse reusing `StyleTexture.applyBloom`
     9. `freezePop` — macro preset combining `TimelineEdits` Hold + optional B&W/vignette/zoom-pop FX span + flash frame
   - Each `VideoFXSpan` carries `id`, `kind`, `enabled`, `intensity` (`0...1`, optionally keyframed via `intensityTrack`), `speed`/`frequency`, `seed`, `startTime: Double?`, `endTime: Double?`, `fadeIn: Double`, `fadeOut: Double` — giving smooth `[start, end)` ramp envelopes!
   - Extend `StyleLayerDecision` with optional backward-compatible `startTime: Double?`, `endTime: Double?`, `fadeIn: Double`, `fadeOut: Double`, and `blendMode` (`.normal`, `.screen`, `.overlay`, `.softLight`, `.add`) so any Look/Adjustment layer can also act as a time-ranged adjustment span!
   - All creative shaders run in working linear RGBAh with pre-compiled lazy CI kernels bounded strictly to `extent` (< 4 ms GPU time at 4K on Apple Silicon).
4. **Plan 40 Shared `VTOpticalFlow` & Unified `Video › Effects` Surface:**
   - Add shared optical-flow pass reuse in `VTFrameProcessorPipeline` so `VideoExport` computes `VTOpticalFlow` once when both Frame Rate Conversion and Motion Blur are active.
   - Surface all 4 sections cleanly inside `Video › Effects` (`VideoFXControls`, `ClipMotionControls`, `StabilisationControls`, `FrameProcessingControls`) in task-frequency order, and render FX spans & unified keyframe diamonds (`◆`) directly on the NLE timeline's FX/KF lane!

---

## 2. File Ownership & Key APIs

### 2.1 Core Engine (Wave 1B)
- **`Sources/LuttyCore/Keyframes.swift` (new):** `KeyframeEasing`, `Keyframe`, `KeyframedTrack`, smooth Hermite interpolation, time remapping.
- **`Sources/LuttyCore/ClipMotion.swift` (new):** `ClipMotion`, `ClipMotionPreset`, `ClipMotionSample`, `SubjectFollowSolver`.
- **`Sources/LuttyCore/FrameTransformStack.swift`:** Accept optional `ClipMotionSample` (scale/pan/rotation + autoEdgeClamp) concatenated into the single transform pass.
- **`Sources/LuttyCore/VideoFX.swift` & `Sources/LuttyCore/VideoFXKernels.swift` (new):** `VideoFXKind`, `VideoFXSpan`, envelope evaluation, and all 9 deterministic linear-light CI/Metal shaders.
- **`Sources/LuttyCore/StyleLayers.swift`:** Optional `startTime`, `endTime`, `fadeIn`, `fadeOut`, `blendMode` + envelope multiplier evaluated at `time`.
- **`Sources/LuttyCore/VTFrameProcessorPipeline.swift`:** Shared optical-flow flow-reuse helper for combined FRC + Motion Blur.
- **`Tests/LuttyCoreTests/KeyframesAndMotionTests.swift` & `VideoFXTests.swift` (new):** Deterministic evaluation, easing, edge-clamp, `SubjectFollowSolver`, FX envelope & shader pixel verification.

### 2.2 Integration, Timeline, Inspector & CLI (Waves 2, 3A, 3B, 4B)
- **Wave 2:** Wire `clipMotion`, `videoFX`, and `Grade.evaluated(at:sourceTime:)` into `Grade.swift`, `ProductionExport.swift`, `VideoExport.swift`; bump `PortableEditRecipe` → `v10` & `AutomationWorkflow` → `v19`; add `EditHistory.Field.motion` & `.videoFX` with `.timeline` conflict coupling; add `NLEOverlayItem.Category.fxSpan` + unified `.keyframes` lane in `SingleClipNLEAdapter.swift` + `.motion`/`.temporalDenoise` badge categories.
- **Wave 3A:** Add `hasAnimatedGrade` cache-key support in `Viewer.swift` so animated motion/FX/text always render live at 60 fps.
- **Wave 3B:** Add `MotionCommands.swift`, `VideoFXCommands.swift`, CLI contract entries, and automated 64×36 Preview == Export pixel-parity tests (`VideoFXParityTests.swift`).
- **Wave 4B:** Build `VideoEffectsPanel.swift`, `ClipMotionControls.swift`, `VideoFXControls.swift`, wire FX span drag/trim & keyframe diamonds in `NLEOverlayAndAudioLanes.swift` and `WorkspaceNLETimeline.swift`.
