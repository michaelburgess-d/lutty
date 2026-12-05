# Video Frame Processing (`VTFrameProcessor`)

Lutty adds on-device temporal and ML video effects powered by Apple's VideoToolbox `VTFrameProcessor` framework: smooth optical-flow frame-rate conversion and super-resolution upscaling during export, plus temporal video denoising and synthetic motion blur in the Picture inspector. All processing runs locally on Apple silicon (with explicit Core ML or graceful-hide fallbacks on older macOS), renders identically between range previews and exports, and surfaces render-time estimates before encoding starts. Model downloads, caching, Settings › Models, and Jobs tray integration build on [`Plans/00-ml-foundation-NEXT.md`](00-ml-foundation-NEXT.md).

## Experience

### Where it lives and why

The four effects split cleanly along Lutty's existing mental model: **picture-look edits** live in **Picture** (where the user already adjusts noise reduction and sharpness), while **delivery transformations** live in **Export** (where the user already chooses frame size and preset constraints).

| Feature | Location | Rationale |
|---|---|---|
| Temporal video denoise | **Picture › Picture Controls › Tone and Detail** (inline `Spatial \| Temporal` mode toggle on the existing `Noise Reduction` row, video only) | Reuses the existing `Noise Reduction` slider (`PictureAdjustments.noiseReduction`) without adding a duplicate denoise slider; stills stay spatial automatically. |
| Synthetic motion blur | **Picture › Picture Controls › Motion** (new compact collapsible subsection below `Vignette`, video only) | High-shutter look repair is an artistic per-clip decision made while reviewing motion, not a delivery setting. |
| Smooth frame-rate conversion | **Export › Output Settings › Frame Processing** (shown when the preset or Custom target FPS differs from the source FPS, or when Custom target FPS is set) | Pairs directly with Lutty's cadence-preserving `FrameRate.resolve` policy so users choose between preserving cadence (drop/duplicate) and optical-flow synthesis at export time. |
| Enhance resolution (Super Resolution) | **Export › Output Settings › Frame Processing** (shown when `plan.width > crop.width` or `plan.height > crop.height`, e.g., 720p/1080p clip exported to `YouTube 4K` or a larger Custom `Long edge`) | Only relevant when upscaling; appears right where the user sees `Output frame: 3840 × 2160` and warnings. |
| Short-range FX preview | Viewer bottom-right pill (`Preview 2 s`) and `Picture` Motion header (`Live Frame FX` toggle) | Full-clip live playback of optical-flow/ML effects is too slow on many Macs; a 2-second loop around the playhead gives honest motion evaluation without stalling scrubbing. |

All controls display a subtle `On-device` badge in tooltips and panel footers so users never confuse them with cloud **AI Generation** (which uploads references and shows USD cost reviews).

### Primary workflow (Picture FX to upscaled smooth export)

1. The user opens a handheld 720p 25 fps high-shutter video clip (such as `Samples/Extra/Lavender-Rec709.mp4`) and switches to **Picture**.
2. Under **Tone and Detail**, the user raises **Noise Reduction** to `40%`. Because the selected asset is video, a compact segmented pill (`Spatial | Temporal`) appears inline on the `Noise Reduction` header row. Clicking **Temporal** switches video denoising from `CINoiseReduction` to `VTTemporalNoiseFilter`.
3. Under **Motion**, the user drags **Motion Blur** to `50%` (approx. 180° shutter feel). When the drag settles (200 ms debounce), Lutty decodes the local frame neighborhood off the main actor and updates the paused viewer frame in place.
4. To inspect motion quality rather than a single still, the user clicks **Preview 2 s** in the viewer pill (or presses the configurable shortcut). A short background task renders a 2-second loop centered on the playhead (`[t − 0.5 s, t + 1.5 s]`, clamped to clip bounds), registers in the **Jobs** tray, and plays back smoothly in the viewer with hold Compare Styles showing the unprocessed frame.
5. The user switches to **Export**, selects **YouTube 4K** (`3840 × 2160`), and picks `30 fps` (or a preset requiring conversion). Under **Output Settings › Frame Processing**:
   - **Frame rate** shows `25 → 30 fps` with a picker: `Preserve Cadence` (default) vs `Smooth (Optical Flow)`. The user chooses **Smooth (Optical Flow)**.
   - **Enhance Resolution** appears for supported video upscales and uses the same output slot as plan 52’s still card.
6. If the system asset is missing, show **Download Super Resolution model** inline in Output Settings and mirror progress through plan 00’s Jobs bridge. Apple publishes no byte count. Offer Standard Scaling if declined or unsupported.
7. Immediately below **Estimated size**, Lutty shows an on-device render estimate: `Est. render time ~1 min 45 s · On-device (VideoToolbox · 3.1× slower than standard)` and updates live if the user toggles any processor.
8. The user clicks **Export**. The export runs through `ExportPanel`'s queue and `BackgroundJobs` with per-frame progress (`Encoding 42% · Frame FX`) and clean cancellation.

### Secondary workflows

- **Batch upscaling & rate conform:** In **Batch**, the user selects 12 clips of mixed 1080p/25 fps and 4K/30 fps footage, chooses `YouTube 4K`, enables **Smooth Frame Rate** and **Enhance Resolution**, and clicks **Export Batch**. The dry-run summary reports per-file actions: 1080p clips engage Super Resolution; 4K clips skip it automatically (`already at target size`); 25 fps clips engage FRC; 30 fps clips pass through untouched.
- **Automation recording & replay:** Turning on **Temporal Denoise** or setting **Motion Blur** in **Picture** records a typed `AutomationStep` (video-only). Replaying that workflow onto a still photo skips the video-only step with a clear preflight note (`Motion blur applies to video only`).
- **CLI headless pipeline:** A script inspects device support (`lutty-cli capabilities`), runs `export plan` to verify `frameProcessing` estimates and warnings, and runs `export run` with `--settings '{"frameRateMode":"optical-flow","targetFps":"60","enhanceResolution":true}'`.
- **Power user quality/speed tradeoff:** Under **Export › Output Settings › Frame Processing › Advanced** (collapsed disclosure), the user selects **Quality** (`Balanced` vs `High Quality`, mapping to `.normal` vs `.quality` prioritization) or disables precomputed optical-flow sharing for debugging.

### Exact controls, states, shortcuts, and mockups

#### Picture inspector (`PicturePanel.swift` / `PictureAdjustmentControls.swift`, ~378 pt wide)

```text
┌─ Picture Controls ─────────────────────────┐
│ Tone and Detail                        [↺] │
│ ...                                        │
│ Noise Reduction      [Spatial | Temporal]  │
│ ───────────●──────────────────── 40%  [↺]  │
│ Sharpness                                  │
│ ●───────────────────────────────  0%  [↺]  │
│ Vignette                                   │
│ ●───────────────────────────────  0%  [↺]  │
│                                            │
│ ▾ Motion (Video)                       [↺] │
│ Motion Blur                          50%   │
│ ──────────────●───────────────── [↺]       │
│ Approx. 180° shutter · On-device           │
│ [▶ Preview 2 s]   [Live Frame FX: Off ▾]   │
└────────────────────────────────────────────┘
```

#### Export inspector (`ExportPanel.swift`, Output Settings section)

```text
┌─ Output Settings ──────────────────────────┐
│ Output frame                   3840 × 2160 │
│ Output format                          MP4 │
│ Estimated size                    142.4 MB │
│ Est. render time     ~1m 45s · On-device   │
│   VideoToolbox: Super Res + Optical Flow   │
│                                            │
│ ▾ Frame Processing (On-device)             │
│ Frame rate (25 → 30 fps)                   │
│ [Preserve Cadence | Smooth (Optical Flow)] │
│                                            │
│ [✓] Enhance Resolution (720p → 4K)         │
│     VideoToolbox 4× · On-device            │
│   ┌──────────────────────────────────────┐ │  <- shown only when model absent
│   │ Super Resolution model needed        │ │
│   │ [Download Apple asset]   Settings › Mod… │ │
│   └──────────────────────────────────────┘ │
│ ▸ Advanced (Quality: Balanced)             │
└────────────────────────────────────────────┘
```

#### Control specification

| Control | Location | Default | Range / Values | Tooltip (`OptionTooltip`) | Accessibility Name |
|---|---|---|---|---|---|
| Denoise mode | `PictureAdjustmentControls` (`Noise Reduction` row, video only) | `Spatial` | `Spatial`, `Temporal` | `"Temporal compares neighboring frames to remove video noise without softening static detail. On-device."` | `"Noise reduction mode"` |
| Motion Blur slider | `PicturePanel` › Motion (video only) | `0%` | `0–100%` (step `1%`; `0` = off, `1–100` maps to `VTMotionBlurParameters.motionBlurStrength`) | `"Adds optical-flow motion blur to soften high-shutter footage. 50% approximates a 180° shutter. On-device."` | `"Motion blur"` |
| Preview 2 s button | `PicturePanel` › Motion & viewer pill | Idle | Button (toggles Cancel while rendering; plays loop when ready) | `"Render a 2-second loop around the playhead with active frame effects."` | `"Preview two seconds of frame effects"` |
| Live Frame FX toggle | `PicturePanel` › Motion | `Paused frame` | `Off`, `Paused frame`, `Live (Low-Latency)` (macOS 26+ only) | `"Controls when frame effects render in the viewer. Paused frame updates after you stop scrubbing."` | `"Frame effects preview mode"` |
| Frame Rate Mode | `ExportPanel` › Frame Processing | `Preserve Cadence` | `Preserve Cadence`, `Smooth (Optical Flow)` | `"Preserve Cadence keeps native timing with drop/repeat. Smooth synthesizes intermediate frames using optical flow. On-device."` | `"Export frame rate conversion mode"` |
| Target Frame Rate | `CustomExportControls` (video only) | `Source` | `Source`, `23.976`, `24`, `25`, `29.97`, `30`, `50`, `59.94`, `60` | `"Leave on Source to keep the clip's native cadence, or choose a target rate."` | `"Target frame rate"` |
| Enhance Resolution toggle | `ExportPanel` › Frame Processing (when upscaling) | `Off` | `Bool` | `"Uses on-device super resolution before final scaling instead of standard upscaling."` | `"Enhance resolution"` |
| Processing Quality | `ExportPanel` › Frame Processing › Advanced | `Balanced` | `Balanced`, `High Quality` | `"High Quality improves edge coherence on complex motion at roughly 1.6× render time."` | `"Frame processing quality"` |

#### States

| State | Visual treatment |
|---|---|
| `idle` | Controls active; `Preview 2 s` ready; no Jobs entry. |
| `first-use download` | Inline banner directly beneath the toggled control (`"Download <Model> · <size>"`, Cancel button while fetching, live progress bar mirroring `BackgroundJobs`). Never blocks other tabs. |
| `rendering preview` | `Preview 2 s` turns into a compact progress ring + `Cancel` button; Jobs tray shows `Frame FX Preview · 45%`. |
| `ready` | Viewer plays cached 2-second loop with subtle `FX Preview (2.0 s)` badge and `Exit` (`⎋`) button; holding Compare Styles shows dry frames. |
| `stale` | Changing any grade, crop, timeline cut, or motion slider invalidates the 2-second preview immediately, returning the viewer to normal scrubbing and changing the pill to `Refresh 2 s`. |
| `failed` | Inline orange warning (`Label(..., systemImage: "exclamationmark.triangle")`) naming the cause (e.g., unsupported pixel dimensions, cancelled download, disk space) with a direct fallback action (`Use Standard Scaling` or `Retry`). |

#### Shortcuts (`Shortcuts.swift`)

- Add `ShortcutAction.previewFrameEffects` (`"Preview Frame Effects (2 s)"`, group `.viewer`, scope `.video`, default unassigned to avoid collisions; user-bindable in **Settings › Keyboard Shortcuts**).
- Add `ShortcutAction.toggleFrameEffectsPreview` (`"Toggle Live Frame FX"`, group `.picture`, scope `.video`, default unassigned).
- Existing `compareCreative` / `compareNormalized` automatically bypass `motionBlur` and `temporalDenoise` while held.

#### History, Automation, Batch, Help tutorials, and Settings

- **History (`EditHistory.swift`):** `temporalDenoise` and `motionBlur` live under `EditScope.picture` (labels `"Enable Temporal Denoise"`, `"Disable Temporal Denoise"`, `"Adjust Motion Blur"` with slider coalescing key `"picture.motionBlur"`). Export-only choices (`frameRateMode`, `enhanceResolution`, `targetFps`) are export settings (not grade history), matching `CustomExportSettings`.
- **Automation (`AutomationWorkflow.swift`):** `AutomationStep` records `picture.temporalDenoise` and `picture.motionBlur` with `requiresVideo == true`.
- **Batch (`BatchPanel.swift`):** Exposes the same `Frame Processing` disclosure inside Batch export settings; applies only to video items where applicable (upscale or rate change).
- **Help tutorials (`TutorialGuide.swift`):** Add an optional follow-on tutorial tile (`"Smooth & Enhance Video"`, ID `frame-fx`) using `Samples/Extra/Lavender-Rec709.mp4`, stepping through Motion Blur, Preview 2 s, and `YouTube 4K` + Enhance Resolution.
- **Settings › Models** reports Apple VideoToolbox under `apple-videotoolbox`. Apple owns asset storage; use plan 00’s inline prompt and Jobs bridge.

### Empty, failure, and slow-machine states

- **Still selected:** Video-only controls (`Temporal` mode pill, `Motion` subsection, `Frame Processing` in Export) are hidden completely so photo editing stays uncluttered.
- **Unsupported macOS or Intel Mac:**
  - `Motion Blur` is hidden when the shared Motion Blur capability check fails.
  - `Temporal` denoise switch is disabled with tooltip `"Requires macOS 26 on Apple silicon. Using Spatial noise reduction."` on macOS < 26.
  - When native optical flow is unavailable, offer Frame Blend or Preserve Cadence and report the resolved engine in the export plan.
  - On macOS 14/15, unsupported geometry or pixel buffers, offer Standard Scaling. Retain an explicit saved Enhance request and require fallback selection before export.
- **Slow machine / thermal throttling:** Render estimates are calibrated per device on the first frame processed (and cached by chip + resolution). If an export with Frame FX is estimated to take > 5 minutes, the estimate row highlights in amber with a one-click `Switch to Balanced` or `Disable Frame FX` suggestion.
- **What "great" feels like:**
  - Paused single-frame preview updates within **≤ 250 ms** on M1/M2/M3/M4 at 1080p.
  - 2-second preview loop renders in **≤ 3 s** for 1080p Motion Blur / Temporal Denoise, **≤ 5 s** with 2× Super Resolution.
  - Scrubbing never stutters: Frame FX decode runs on a cancelled-on-supersede background task, while immediate scrubbing shows standard graded frames until the playhead settles.
  - Zero dead ends: every unavailable API or missing model explains why in one line and offers an immediate local fallback.

---

## Model and platform

### Apple VideoToolbox `VTFrameProcessor` API matrix

Query each configuration and its source/destination pixel-buffer attributes before allocation. On SDK 26+, use `isSupported`. The 15.4 SDK wrapper uses `processorSupported` for frame rate conversion, flow and motion blur. Use the completion method or its async overlay with concrete `*Parameters` and provided destination frames. [Apple frame processing](https://developer.apple.com/documentation/videotoolbox/frame-processing) · [Apple session example](https://developer.apple.com/videos/play/wwdc2025/300/)

Verified from Apple Developer Documentation ([Frame processing](https://developer.apple.com/documentation/videotoolbox/frame-processing), [VTFrameProcessor](https://developer.apple.com/documentation/videotoolbox/vtframeprocessor), WWDC25 Session 300 [*Enhancing your app with machine learning-based video effects*](https://developer.apple.com/videos/play/wwdc2025/300/)):

| Effect | Configuration & Parameters Classes | Min macOS | Constraints & Notes | Runtime Support Check |
|---|---|---|---|---|
| **Core Session** | `VTFrameProcessor`, `VTFrameProcessorConfiguration`, `VTFrameProcessorFrame`, `VTFrameProcessorParameters` | **macOS 15.4+** | Lifecycle: `startSession(configuration:)`, `process(parameters:)` (completion or its async overlay), `endSession()`. | Per-configuration `isSupported` |
| **Frame Rate Conversion** | `VTFrameRateConversionConfiguration`, `VTFrameRateConversionParameters` | **macOS 15.4+** | `interpolationPhase: [Float]` in `(0, 1)`; `usePrecomputedFlow: Bool`; `qualityPrioritization` (`.normal`, `.quality`); `revision`. | `VTFrameRateConversionConfiguration.isSupported` |
| **Motion Blur** | `VTMotionBlurConfiguration`, `VTMotionBlurParameters` | **macOS 15.4+** | `motionBlurStrength: Int` (`1...100`, default `50`); optional `previousFrame`/`nextFrame` & precomputed flow; max width **8192 px** on macOS. | `VTMotionBlurConfiguration.isSupported` |
| **Optical Flow** | `VTOpticalFlowConfiguration`, `VTOpticalFlowParameters`, `VTFrameProcessorOpticalFlow` | **macOS 15.4+** | Bidirectional `forwardFlow` & `backwardFlow` buffers; max width **8192 px** on macOS; pass into FRC, Motion Blur, or SR when `usePrecomputedFlow == true`. | `VTOpticalFlowConfiguration.isSupported` |
| **Super Resolution** | `VTSuperResolutionScalerConfiguration`, `VTSuperResolutionScalerParameters` | **macOS 26.0+** | `scaleFactor: Int` (`supportedScaleFactors`), `inputType: .video \| .image`. Max input on macOS: **1920 × 1080** (video), **1920 × 1920** (image). On-demand ML asset: check `configurationModelStatus` / `configurationModelPercentageAvailable` and call `downloadConfigurationModel(completionHandler:)`. | `VTSuperResolutionScalerConfiguration.isSupported` |
| **Temporal Noise Filter** | `VTTemporalNoiseFilterConfiguration`, `VTTemporalNoiseFilterParameters` | **macOS 26.0+** | `filterStrength: Float` (`0.0...1.0`; changes flush the queue), `hasDiscontinuity: Bool`, `previousFrames`/`nextFrames` (at least 1 ref; optimal counts in `previousFrameCount`/`nextFrameCount`). | `VTTemporalNoiseFilterConfiguration.isSupported` |
| **Low-Latency Frame Interpolation** | `VTLowLatencyFrameInterpolationConfiguration`, `VTLowLatencyFrameInterpolationParameters` | **macOS 26.0+** | Uniform `numberOfInterpolatedFrames` ($2^x - 1$ phases) or combined `spatialScaleFactor` (2× + 1 interpolated frame). Used for live low-latency preview. | `VTLowLatencyFrameInterpolationConfiguration.isSupported` |
| **Low-Latency Super Resolution** | `VTLowLatencySuperResolutionScalerConfiguration`, `VTLowLatencySuperResolutionScalerParameters` | **macOS 26.0+** | `scaleFactor: Float`, queried via `supportedScaleFactors(frameWidth:frameHeight:)`. Used for live low-latency preview; call `startSession` off main thread. | `VTLowLatencySuperResolutionScalerConfiguration.isSupported` |

**Apple API licence & hardware:** System framework (part of macOS SDK, zero redistribution overhead, zero app bundle size). Hardware acceleration runs on Apple silicon GPU/ANE; Intel Macs report `isSupported == false` (verified indirectly from Apple documentation's runtime `isSupported` gating; exact Intel return values per configuration were not tested on Intel hardware and must be checked at runtime via `isSupported`).

### Local fallbacks and deferred checkpoints

| Role | Model | Source URL | Licence (verified) | Size & Format | Core ML Conversion Path | Compute Units | Speed Estimate (Apple silicon) | Min macOS |
|---|---|---|---|---|---|---|---|---|
| **Frame rate fallback** | Frame Blend and Preserve Cadence | [Core Image](https://developer.apple.com/documentation/coreimage) | Apple SDK | 0 MB | Linear-light two-frame blend or drop/repeat | GPU | Measure in Stage 1 | macOS 14+ |
| **Super-resolution fallback** | Standard Scaling | [Lanczos](https://developer.apple.com/documentation/coreimage/cilanczosscaletransform) | Apple SDK | 0 MB | B10 scaling path | GPU | Measure in Stage 1 | macOS 14+ |
| **Motion Blur fallback** | None (hidden) | — | — | 0 MB | Hide control when `!VTMotionBlurConfiguration.isSupported` (macOS < 15.4 / Intel). | — | — | **macOS 15.4+** |
| **Temporal Denoise fallback** | Spatial `CINoiseReduction` | Built-in Core Image | System framework | 0 MB | Existing `GradeEngine.adjustPicture` spatial denoise path. | GPU | < 2 ms/frame | **macOS 14.0+** |

*Unverified items flagged for engineering verification:*
- Exact disk download size of Apple's on-demand `VTSuperResolutionScalerConfiguration` system model (not published in Apple docs; these properties report percentage and status).
- Exact per-frame throughput of `VTFrameProcessor` sessions on M1 vs M4 Max at 1080p and 4K (must be benchmarked during the preview estimator stage to calibrate the pre-export time estimator).
- Whether `VTSuperResolutionScalerConfiguration` accepts 10-bit PQ/HLG buffers directly alongside SDR Rec.709 (verify against `supportedPixelFormats` and color-space attachment behavior on macOS 26).

---

## Implementation

Run temporal denoise and motion blur within a source continuity window, then normalize and apply plan 41’s common stabilisation geometry. Each projected transition branch resolves plan 42’s source sample once, including interpolation if needed. Composite branches before output enhancement and render text/captions once over the final delivery-size picture. Plan 52 supplies the still branch of this output slot.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs video.frame-fx-preview, the backend ID and version, and parameters covering source PTS window, resolved backend, crop, grade, timeline and delivery hashes. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Pipeline placement

Frame processing splits across **two explicit stages** around `GradeEngine.render` in `VideoExport.swift` so temporal algorithms see clean camera-cadence pixels while Super Resolution sees display-referred, cropped pixels, and typography is never blurred or hallucinated:

```text
AVAssetReader (source frames, native cadence)
  │
  ├─► [1. Pre-Grade Temporal Stage (source resolution, native cadence)]
  │     ├─ VTTemporalNoiseFilter (if temporalDenoise && noiseReduction > 0)
  │     │    • Sets hasDiscontinuity = true after timeline cuts/gaps
  │     ├─ VTOpticalFlow (shared once if BOTH Motion Blur & FRC are active)
  │     ├─ VTMotionBlur (if motionBlur > 0; resets across cuts/gaps)
  │     └─ VTFrameRateConversion / Frame Blend (if frameRateMode == .opticalFlow
  │          or slow-mo interpolation from Plans/42-speed-changes-NEXT.md)
  │          • Synthesizes frames on exact rational target FrameRate grid
  │          • Never interpolates across timeline cuts or gaps
  │
  ├─► [2. Grade & Crop Stage (ProductionExport.render / GradeEngine.render)]
  │     ├─ Orientation & clean-aperture normalization
  │     ├─ Scene input normalization, plan 41 geometry and projected maps
  │     ├─ Scene depth effects, tone, Auto, Looks, Style Layers and crop
  │     └─ Privacy per branch, then optional transition blend
  │
  ├─► [3. Post-Grade Spatial Enhance Stage (only if enhanceResolution && upscaling)]
  │     ├─ VTSuperResolutionScaler (macOS 26+, crop ≤ 1920×1080, integer scaleFactor)
  │     └─ CILanczosScaleTransform to exact (plan.width × plan.height) + background/fit
  │
  └─► [4. Typography & Encode Stage]
        ├─ Delivery-scale grain and GradeEngine.compositeText, including captions
        └─ AVAssetWriterInputPixelBufferAdaptor (Rec.709 / HEVC 10-bit / ProRes)
```

**Why this order is non-negotiable:**
1. **Temporal Denoise before grading/sharpening:** `CISharpenLuminance` and contrast curves amplify sensor noise; denoising first at source cadence yields cleaner output and feeds cleaner inputs to optical flow.
2. **Motion Blur & FRC before crop/letterbox/text:** Optical flow needs real motion edges and must not smudge static letterbox bars or title cards.
3. **Grade and crop before Super Resolution.** Use the configured display-referred input and qualify HDR separately. Query actual input dimensions and pixel formats before selecting the engine.
4. **Shared Optical Flow:** When both `Motion Blur` and `Frame Rate Conversion` are active on macOS 15.4+, run `VTOpticalFlowConfiguration` once per adjacent pair `(frame[i], frame[i+1])` and pass the resulting `VTFrameProcessorOpticalFlow` into both `VTMotionBlurParameters` and `VTFrameRateConversionParameters` (`usePrecomputedFlow: true`), saving ~35–45% GPU time.

### New files to add

- `Sources/LuttyCore/FrameProcessing.swift`:
  - `FrameProcessingCapabilities` (runtime probe of `VTFrameProcessor` configs + Core ML availability, `Sendable` struct returned to UI and CLI).
  - `ExportFrameProcessing` (`Codable, Equatable, Sendable`): `frameRateMode: FrameRateConversionMode` (`.cadence`, `.opticalFlow`), `targetFrameRate: FrameRate?`, `enhanceResolution: Bool`, `quality: FrameProcessingQuality` (`.balanced`, `.highQuality`).
  - `FrameProcessingEstimate` (`Codable, Sendable`): `estimatedSeconds: Double`, `speedMultiplier: Double`, `activeProcessors: [String]`, `backends: [String]`, `missingModels: [String]`.
- `Sources/LuttyCore/VTFrameProcessorPipeline.swift`:
  - `@available(macOS 15.4, *)` actor/class wrappers for `VTFrameProcessor` sessions (`TemporalDenoiseStage`, `OpticalFlowStage`, `MotionBlurStage`, `FrameRateConversionStage`, and `@available(macOS 26.0, *)` `SuperResolutionStage` + low-latency preview helpers).
  - Pixel-buffer pool allocator honoring `configuration.sourcePixelBufferAttributes` / `destinationPixelBufferAttributes` and propagating `CVBuffer` color attachments (`kCVImageBufferColorPrimariesKey`, transfer function, YCbCr matrix).
- `Sources/LuttyCore/FrameFXPreviewRenderer.swift`:
  - Renders a bounded 2-second loop (or single paused frame neighborhood) into an in-memory ring buffer / temporary cache entry via `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`), respecting cancellation.
- `Sources/LuttyApp/FrameProcessingControls.swift`:
  - SwiftUI controls for `PicturePanel` Motion subsection, `ExportPanel` Frame Processing disclosure, inline model download banner, and viewer `FX Preview` pill.

### Existing files to change

- `Sources/LuttyCore/PictureAdjustments.swift`:
  - Add `public var temporalNoiseReduction: Bool = false` and `public var motionBlur: Double = 0.0` (clamped `0...1`) with backward-compatible `init(from decoder:)` defaulting omitted keys to `false` / `0.0`.
  - In `GradeEngine.adjustPicture(_:with:)`, accept `skipSpatialNoiseReduction: Bool = false` (set `true` when `VTTemporalNoiseFilter` already processed the frame).
- `Sources/LuttyCore/ProductionExport.swift`:
  - Extend `ProductionExport.Plan` with `frameProcessing: ExportFrameProcessing?` and `frameProcessingEstimate: FrameProcessingEstimate?` (optional for backward-compatible JSON).
  - Extend `ProductionExport.Configuration` allowed settings keys (for all video presets and `custom`) with `frameRateMode`, `targetFps`, `enhanceResolution`, `frameProcessingQuality`.
  - Add `ProductionExport.renderGradedFrame(...)` helper (steps 2 and 4 split cleanly around optional step 3 super resolution) so `VideoExport.swift` and `FrameFXPreviewRenderer.swift` share one render graph.
- `Sources/LuttyCore/VideoExport.swift`:
  - Replace/extend `ExportFrames` cursor in `ExportVideoSource.write(...)` with a sliding-window frame feeder (`FrameWindowFeeder`) supplying `(previousFrames, current, nextFrames, isDiscontinuity)` at source cadence, feeding into the pre-grade `VTFrameProcessorPipeline` / `CoreMLFrameFallback`, and invoking post-grade Super Resolution before `compositeText` and `AVAssetWriterInputPixelBufferAdaptor`.
  - Report stage-aware progress (`ProductionExport.Progress.encoding(fraction)` plus detail string for `BackgroundJobs`).
- `Sources/LuttyCore/EditHistory.swift`:
  - Update `EditHistoryChange.inferredLabel` for `.picture` changes to distinguish `"Enable Temporal Denoise"`, `"Disable Temporal Denoise"`, and `"Adjust Motion Blur"` when only those fields changed.
- `Sources/LuttyCore/AutomationWorkflow.swift`:
  - Extend `AutomationStep.pictureFields` to include `motionBlur` (`0...1`) and add `temporalNoiseReduction: Bool?` to `AutomationStep`, setting `requiresVideo = true` whenever either is present.
- `Sources/LuttyCore/PortableEditRecipe.swift`:
  - No breaking schema change: `PictureAdjustments` already serializes inside the `picture` group; `temporalNoiseReduction` and `motionBlur` travel cleanly and are ignored when applied to stills.
- `Sources/LuttyCore/Shortcuts.swift`:
  - Add `.previewFrameEffects` and `.toggleFrameEffectsPreview`.
- `Sources/LuttyApp/LibraryStore.swift`:
  - `LibrarySnapshot.Edit.picture` already stores `PictureAdjustments`; new fields decode with defaults on existing SQLite snapshots.
- `Sources/LuttyApp/PictureAdjustmentControls.swift` & `Sources/LuttyApp/PicturePanel.swift`:
  - Pass `isVideo: Bool` into `PictureAdjustmentControls`; render inline `Spatial | Temporal` picker on `Noise Reduction` and `Motion` section below `Vignette`.
- `Sources/LuttyApp/ExportPanel.swift`, `Sources/LuttyApp/CustomExportControls.swift`, `Sources/LuttyApp/BatchPanel.swift`, `Sources/LuttyApp/LuttyApp.swift`:
  - Add `exportFrameProcessing` state, live `FrameProcessingEstimate` display, target FPS picker in `CustomExportControls`, inline download trigger, and `BackgroundJobs` registration for `Preview 2 s` and Apple model downloads.
- `Sources/LuttyApp/Viewer.swift`:
  - Support playing the cached 2-second `FrameFXPreview` frame ring when active, and rendering paused single-frame FX output when settled.

### Caching, concurrency, and memory budgets

- **Caching:** Paused single-frame FX results and 2-second preview loops cache via `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) keyed by `(sourceIdentity, timelineHash, gradePreFXHash, fxParamsHash, startTime, duration)`. Evicted under the shared cache byte cap.
- **Concurrency:** `VTFrameProcessor` sessions are single-threaded stateful pipelines; each export or preview job owns an isolated actor-confined `VTFrameProcessorPipeline` running off `@MainActor`. Cancellation checks run between every frame; `endSession()` executes in `defer` to release Metal/ANE allocations immediately.
- **Memory budget:**
  - Sliding reference window keeps at most `max(previousFrameCount, 1) + 1 + max(nextFrameCount, 1)` `CVPixelBuffer`s resident (typically 3–5 frames: ~30–80 MB at 1080p, ~120–240 MB at 4K 10-bit).
  - Pre-allocate bounded `CVPixelBufferPool`s (`kCVPixelBufferPoolMinimumBufferCountKey: 4`, recycling buffers immediately after `AVAssetWriter` append).
  - Only **one** `VTFrameProcessor` export job runs concurrently per `ExportQueue` to avoid ANE/GPU memory thrashing; queued jobs wait cleanly in `BackgroundJobs`.

---

## CLI contract

Consistent with [`CLI.md`](../CLI.md):

1. **Capability inspection (`lutty-cli capabilities`):**
   Adds a top-level `frameProcessing` object reporting runtime hardware/OS support:
   ```json
   "frameProcessing": {
     "frameRateConversion": { "backend": "videotoolbox", "available": true, "minMacOS": "15.4" },
     "motionBlur": { "backend": "videotoolbox", "available": true, "minMacOS": "15.4" },
     "superResolution": { "backend": "standard-scaling", "available": false, "modelId": "apple-videotoolbox", "assetStatus": "unsupported" },
     "temporalDenoise": { "backend": "spatial-fallback", "available": false, "minMacOS": "26.0" }
   }
   ```
2. **Picture recipe fields (`edit recipe`):**
   Extends the `picture` object with `"temporalNoiseReduction": true` and `"motionBlur": 0.5` (0–1). Validates range (`E_USAGE` on invalid values); silently ignores on stills with a warning in `result.warnings`.
3. **Export settings (`export plan`, `export run`, `export batch`):**
   Extends `--settings` JSON:
   - `"frameRateMode": "cadence" | "optical-flow"` (default `"cadence"`)
   - `"targetFps": 23.976 | 24 | 25 | 29.97 | 30 | 50 | 59.94 | 60` (optional override; allowed on `custom` and video delivery presets when within preset `acceptedRates`)
   - `"enhanceResolution": true | false` (default `false`)
   - `"frameProcessingQuality": "balanced" | "high"` (default `"balanced"`)
   - `"allowModelDownload": true | false` (default `false` in CLI so headless scripts never trigger unexpected network traffic; returns `E_MODEL_MISSING` with an Apple asset install or Standard Scaling hint unless the JSON setting is enabled or the asset is ready).
4. **Plan output (`export plan`):**
   Adds `frameProcessing` and `frameProcessingEstimate` to `Plan` JSON:
   ```json
   "frameProcessing": {
     "frameRateMode": "optical-flow",
     "targetFrameRate": { "numerator": 30, "denominator": 1 },
     "enhanceResolution": true,
     "quality": "balanced"
   },
   "frameProcessingEstimate": {
     "estimatedSeconds": 105.0,
     "speedMultiplier": 3.1,
     "activeProcessors": ["motionBlur", "frameRateConversion", "superResolution"],
     "backends": ["videotoolbox"],
     "missingModels": []
   }
   ```
5. **Preview frame & clip check (`export frame` / `export preview`):**
   - `export frame OUTPUT --time 1.5 --include-frame-fx` decodes the local neighborhood and renders with `temporalDenoise` / `motionBlur` applied.
   - `export preview OUTPUT --time 1.5 --duration 2.0 --settings '...'` writes a 2-second preview MP4 exercising the exact same `FrameFXPreviewRenderer` path as the app.

---

## Verification

### Unit & integration tests (`Tests/LuttyCoreTests/FrameProcessingTests.swift`)

- **Fixtures:** `Samples/Extra/Lavender-Rec709.mp4` (1280 × 720, 29.97 fps, 240 frames), `Samples/Media/SLog3-Cine-MovingChart.mp4` (synthetic moving chart, ideal for motion-blur and FRC verification), and generated short clips (25 fps ramp clip, noisy synthetic clip with known Gaussian noise $\sigma = 0.06$, two-scene clip with a hard cut at `t = 1.0 s`).
- **Numeric acceptance thresholds:**
  - **FRC timing accuracy:** 25 fps → 30 fps and 24 fps → 60 fps exports produce exact expected frame counts ($\pm 1$ frame), monotonic PTS on the rational target grid (`FrameRate`), audio/video duration drift **≤ 15 ms**, and **zero cross-cut morphing** (frame immediately before and after a hard cut has PSNR ≥ 35 dB against the clean source cut frames, no ghosting blend).
  - **Super Resolution quality:** Upscaling a 2× downscaled version of `Lavender-Rec709.mp4` back to 1280 × 720 achieves higher PSNR/SSIM than Lanczos baseline by **≥ +0.5 dB PSNR** (or ≥ +0.01 SSIM) on edge detail, with exact even output dimensions and zero tile-seam energy spike (max border-gradient ratio < 1.15 after native processing).
  - **Temporal Denoise:** On a synthetic clip with additive Gaussian noise ($\sigma = 0.06$) and slow pan, temporal denoise at `filterStrength = 0.5` reduces static-region noise variance by **≥ 40%** while preserving moving-edge sharpness better than spatial `CINoiseReduction` at matched noise floor, and resets cleanly on `hasDiscontinuity = true` (zero ghosting across cuts).
  - **Motion Blur:** On `SLog3-Cine-MovingChart.mp4`, `motionBlur = 0.5` increases directional blur along the known motion vector of moving bars while leaving stationary border markers unchanged (SSIM ≥ 0.99 on static regions).
  - **Preview vs export parity:** `FrameFXPreviewRenderer` frame at `t = 1.5 s` matches the corresponding frame in a full `ProductionExport.run` output within **PSNR ≥ 42 dB** (allowing only final H.264/HEVC compression difference).
  - **Text sharpness:** Text overlays remain identical pixel-for-pixel against an unblurred text reference even when `motionBlur = 1.0` and `enhanceResolution = true`.
- **Performance measurements:** Benchmark harness recording ms/frame and peak RSS for 1080p and 4K inputs across each active processor; verify paused preview latency **≤ 250 ms** at 1080p and peak RSS delta **≤ 450 MB** at 4K.
- **UI & tutorial checks:**
  - `ui screenshot --page picture --file Samples/Extra/Lavender-Rec709.mp4` confirms `Spatial | Temporal` pill and `Motion` section render cleanly within the 378 pt inspector without clipping; `ui screenshot --page picture --file Samples/Media/Sony-a7IV.ARW` confirms video-only controls stay hidden.
  - `ui screenshot --page export --file Samples/Extra/Lavender-Rec709.mp4` with `YouTube 4K` selected confirms `Frame Processing` disclosure and render-time estimate.
  - `tutorial verify frame-fx` passes all action steps.

---

## Stages

1. **Stage 1 — Core types, capability probing, and settings plumbing:** Add `FrameProcessing.swift`, extend `PictureAdjustments`, `ProductionExport.Plan`/`.Configuration`, `EditHistory`, `AutomationWorkflow`, `LibrarySnapshot`, and `lutty-cli capabilities`. Zero visual change when effects are off; full round-trip persistence tests.
2. **Stage 2 — VideoToolbox `VTFrameProcessor` pipeline (macOS 15.4+ FRC, Motion Blur, Optical Flow):** Implement `VTFrameProcessorPipeline.swift` and `FrameWindowFeeder` in `VideoExport.swift`, including shared precomputed optical flow and cut/gap discontinuity handling. Verify 25→30 / 24→60 exports and motion blur on `SLog3-Cine-MovingChart.mp4` and `Lavender-Rec709.mp4`.
3. **Stage 3 — macOS 26+ Super Resolution & Temporal Noise Filter + Apple model download:** Wire `VTSuperResolutionScalerConfiguration` (including `configurationModelStatus` / `downloadConfigurationModel`) and `VTTemporalNoiseFilterConfiguration` behind `#available(macOS 26, *)`, split `ProductionExport.render` around post-grade upscaling, and expose status in `Settings › Models`.
4. **Stage 4 — Preview renderer, render-time estimator, and App UI:** Implement `FrameFXPreviewRenderer.swift`, per-device throughput calibration for `FrameProcessingEstimate`, `FrameProcessingControls.swift` in `PicturePanel`/`ExportPanel`/`BatchPanel`, viewer `Preview 2 s` loop, and `BackgroundJobs` integration.
5. **Stage 5 — CLI export preview, visual checks, and tutorial:** Add `export preview`, `--include-frame-fx` on `export frame`, `frame-fx` tutorial in `TutorialGuide.swift`, and run full unit + visual regression suite.

---

## Risks and open questions

**Third-party checkpoints are evaluation only.** Practical-RIFE v4.25 has MIT source and externally linked PyTorch checkpoints. The repository licence does not separately identify the downloadable weights. A fixed-shape IFNet export (roughly 23 MB FP32 or 12 MB FP16) would need an explicit checkpoint grant and a working macOS 14 conversion for flow warping and arbitrary-phase parity. Real-ESRGAN has BSD-3-Clause source and unresolved authoritative checkpoint redistribution and training-data terms. The compact `realesr-general-x4v3` variant is roughly 5 MB FP32 or 2.4 MB FP16, with a possible 256 px tile path from PyTorch to Core ML. Revisit after clearance and video flicker, HDR and seam validation. [RIFE code, licence and weights links](https://github.com/hzwer/Practical-RIFE) · [Official Real-ESRGAN weights](https://github.com/xinntao/Real-ESRGAN/releases) · [Checkpoint terms question](https://github.com/xinntao/Real-ESRGAN/issues/677)

- Use plan 00’s SDK-probed compile flags and configuration-specific runtime gates.
- **10-bit / HDR pixel format compatibility:** Confirm on macOS 26 hardware whether `VTSuperResolutionScalerConfiguration` and `VTTemporalNoiseFilterConfiguration` natively accept `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` with Rec.2020/HLG attachments (from the in-flight HDR work in `QUEUE.md`), or whether SDR/HDR color-space conversion is needed around the processor.
- **VFR (variable frame rate) phone footage:** iPhone clips often have variable frame durations. `FrameWindowFeeder` must compute `interpolationPhase` from actual rational `CMSampleBuffer` presentation timestamps (`(targetPTS - prevPTS) / (nextPTS - prevPTS)`), never assuming constant `1 / nominalFPS`, and clamp out-of-order/duplicate PTS safely.
