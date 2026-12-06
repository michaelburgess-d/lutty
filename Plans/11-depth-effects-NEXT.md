# Depth Effects & Depth Masks

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [69](69-picture-tab-UI-NEXT.md), [98](98-help-and-tutorials-pass-UI-NEXT.md) as UX-066 (part), 218. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Estimate per-frame relative depth on-device with Depth Anything V2 Small (Apache-2.0) to power physically plausible Lens Blur (click-to-focus bokeh), Atmospheric Haze / Fog, and Depth Range Masks on any Style Layer. Depth-driven optical effects execute in scene-linear `RGBAh` light before the tone curve so specular highlights bloom naturally into circular bokeh discs and haze lifts shadows cleanly before LUTs and film grain. Video clips use per-shot affine depth alignment and optical-flow-guided temporal smoothing so focus planes and fog density stay rock-steady across pans and moving subjects. Model download, storage, caching, Jobs reporting, and `Settings › Models` reuse `Plans/00-ml-foundation-NEXT.md`; depth masks plug directly into the Mask picker defined in `Plans/10-smart-masks-NEXT.md`.

## Experience

### Where it lives and why
- **Picture › Depth Effects** (`PicturePanel.swift`): A new collapsible `InspectorSection(title: "Depth Effects", symbol: "camera.aperture")` placed directly below `Picture Controls`. Lens blur and atmospheric haze are camera/optical adjustments applied to the scene before creative styles, so they belong alongside exposure, contrast, sharpness, and vignette rather than in a separate top-level tab.
- **Styles › Style Layers › Mask shelf** (`StyleLayerControls.swift`): Adds a `Depth` option to the Mask picker introduced in `Plans/10-smart-masks-NEXT.md` (`Whole`, `Subject`, `Person`, `Click`, `Depth`, `Brush`). Users can warm only the foreground, cool distant mountains, or brighten a mid-ground subject using the exact same cached depth map with zero duplicate inference.
- **Viewer overlay** (`DepthFocusOverlay` mounted inside `previewCanvas` in `LuttyApp.swift`):
  - When **Pick Focus** is active in Lens Blur, hovering the viewer shows a live focus-plane preview band (soft cyan contour highlighting pixels at the cursor's depth) and a circular focus reticle; clicking locks focus to that depth.
  - When **Depth Overlay** (`D`) is toggled, displays a smooth perceptual depth map (`Turbo` / `Grayscale` / `Focus Band`) over the preview so the user can inspect focus falloff or `Near`–`Far` mask boundaries.
- **Video timeline indicator** (`TimelineEditor.swift`): Shares the 4 pt analysis coverage bar along the top of the cut strip when a depth effect or depth mask is enabled, showing analyzed shots, pending shots, and shot boundaries.

### Primary workflow (first click to export)
1. **Lens Blur (click-to-focus bokeh)**:
   - User opens a photo (e.g., `Sony-RX100V-Flower.ARW`) or video clip, switches to **Picture** (`⌘3`), and expands **Depth Effects**.
   - On first use before the depth model is installed, an inline download card appears inside **Depth Effects**: `"Download Depth Effects model · <manifest size>"` with `Download` (no modal detour). Progress displays inline and in `BackgroundJobs`.
   - Once ready, moving the `Lens Blur` slider above `0%` (or clicking `Pick Focus`) runs depth estimation on the current frame (~30–60 ms on Apple silicon). Focus defaults automatically to the central foreground salience peak (or user's clicked point) so the very first drag already sharpens the subject and softens the background.
   - Clicking `Pick Focus` activates the viewer reticle: moving the pointer highlights the matching depth band in real time; clicking sets `Focus` depth and pins a subtle fade-out reticle at that location.
   - User adjusts `Blur` (virtual aperture / blur radius), `Focus` (near-to-far focus distance), `Focus Range` (depth-of-field width), `Bokeh Highlights` (specular disc boost in scene-linear light), and `Aperture` (`Circular`, `7-Blade`, `9-Blade`, `Anamorphic`).
2. **Atmospheric Haze / Fog**:
   - In the same **Depth Effects** section, user turns up `Haze` (amount), dials `Start Distance` (keeps foreground crisp while fog settles into the midground/background), `Falloff` (gradual mist vs dense wall), and `Tint` (warm golden-hour light vs cool mountain mist).
   - Both Lens Blur and Atmospheric Haze can be active simultaneously: haze scatters light into the distance first, then lens blur defocuses out-of-focus planes naturally.
3. **Depth Mask on a Style Layer**:
   - User switches to **Styles** (`⌘2`), adds a layer (e.g., `Cool Background` or `Warm Foreground`), and clicks `Depth` on the Mask picker.
   - Because the depth map for the current frame is already cached in `DepthTrackStore`, the mask appears immediately (< 10 ms).
   - User drags the dual-handle **Near – Far** range slider (or clicks `Pick Depth` and clicks a region in the viewer to center the range on that plane), adjusts `Falloff` / `Invert`, and optionally refines with `Brush`.
4. **Video stabilization & Export**:
   - On video clips, enabling any depth effect or depth mask analyzes the current frame immediately and shows an inline bar: `Current frame · [Analyze Shot] [Analyze Whole Clip]`.
   - `Analyze Shot` runs per-frame depth + per-shot affine normalization + optical-flow temporal smoothing across the active shot/segment so bokeh focus and haze do not breathe or flicker.
   - Switching to **Export** (`⌘5`) renders the exact scene-linear haze, bokeh, and depth masks at full export resolution (automatically analyzing any uncached frames before encoding).

### Secondary workflows
- **Focus rack on video (optional keyframes)**: Clicking `Pick Focus` at two different timestamps on a clip lets power users keyframe `Focus` depth (linear/ease interpolation between timestamps) to pull focus smoothly from a foreground object to a background subject.
- **Batch**: Applying a recipe or workflow with `Lens Blur` (using `autoForeground` focus mode), `Atmospheric Haze`, or a `Depth` Style Layer mask computes each batch file's own depth map on export. Fixed-coordinate focus picks warn in Batch compatibility preview and offer `"Auto-focus foreground per file"`.
- **Automation**: Recording Lens Blur, Haze, or a Depth mask captures all numeric controls and focus mode (`autoForeground` vs normalized point/depth) in `AutomationStep`, replaying deterministically across shoots.
- **CLI-driven**: Headless pipelines run `depth analyze`, `depth blur`, `depth haze`, and `depth export` (16-bit depth PNG) or specify `picture.depth` in `edit recipe`.

### Exact controls, states, shortcuts, and mockups

```text
▼ Depth Effects                                      [Depth View ▾]
  On-device · Ready · Shot 00:00–00:08.00         [Analyze Clip]

  Lens Blur
  [ Pick Focus ]  Auto: Foreground · 0.24               [ Reset ]
  Blur             [━━━━━━━━━━●━━━━━━━━━]   45%  [↺]
  Focus            [━━━━●━━━━━━━━━━━━━━━]   24%  [↺]
  Focus Range      [━━━━━━●━━━━━━━━━━━━━]   20%  [↺]
  ▸ Bokeh Options
    Highlight Boost[━━━━━━━━●━━━━━━━━━━━]   35%  [↺]
    Aperture       [ Circular · 7-Blade · 9-Blade · Oval ]
    Edge Protect   [━━━━━━━━━━━━━━●━━━━━]   80%  [↺]

  Atmospheric Haze
  Haze             [━━━━━━●━━━━━━━━━━━━━]   30%  [↺]
  Start Distance   [━━━━━━━━●━━━━━━━━━━━]   40%  [↺]
  Falloff          [━━━━━━━━━━●━━━━━━━━━]   50%  [↺]
  Tint             [━━━━━━━━━━━●━━━━━━━━]  +12   [↺]   (Cool ↔ Warm)

  (First-use download state)
  ┌───────────────────────────────────────────────────┐
  │ Download Depth Effects model · <manifest size>   │
  │ 50 MB · Apache-2.0 · Runs on this Mac             │
  │ [ Download ]                                      │
  └───────────────────────────────────────────────────┘
```

In **Styles › Style Layers › Mask** (extending `Plans/10-smart-masks-NEXT.md`):
```text
Mask
  Mask [ Depth ▾ ]
  Near ───[═══════●━━━━━━━━━━━●════]─── Far   [ Pick Depth ]
          0.00    0.35        0.88      1.00
  Falloff          [━━━━━●━━━━━━━━━━━━━━]   18%  [↺]
  [ Invert ]   [✓] Fine Edges   [ ] Refine with Brush
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Accessibility name |
|---|---|---|---|---|
| `Depth View` menu (`Off`, `Focus Band`, `Depth Map`) | `Depth Effects` header trailing | `Off` | `"Preview the estimated depth map or in-focus plane."` | `"Depth overlay mode"` |
| `Pick Focus` button | `Lens Blur` top row | Inactive | `"Click any point in the image to focus on its depth."` | `"Pick focus point in viewer"` |
| `Blur` slider | `Lens Blur` | `0.0` (0%–100%) | `"Strength of out-of-focus lens blur."` | `"Lens blur strength"` |
| `Focus` slider | `Lens Blur` | `0.25` (or auto-foreground depth, 0% near – 100% far) | `"Distance of the sharp focus plane from near to far."` | `"Focus distance"` |
| `Focus Range` slider | `Lens Blur` | `0.15` (0%–100%) | `"Width of the depth band kept sharp around the focus plane."` | `"Depth of field range"` |
| `Highlight Boost` slider | `Bokeh Options` disclosure | `0.25` (0%–100%) | `"Emphasizes bright specular highlights inside bokeh discs."` | `"Bokeh highlight boost"` |
| `Aperture` picker | `Bokeh Options` disclosure | `Circular` | `"Shape of out-of-focus bokeh highlights."` | `"Lens aperture shape"` |
| `Edge Protect` slider | `Bokeh Options` disclosure | `0.80` (0%–100%) | `"Prevents background blur from bleeding across sharp foreground edges."` | `"Foreground edge protection"` |
| `Haze` slider | `Atmospheric Haze` | `0.0` (0%–100%) | `"Adds distance-based atmospheric fog in scene light."` | `"Atmospheric haze amount"` |
| `Start Distance` slider | `Atmospheric Haze` | `0.30` (0%–100%) | `"Depth where atmospheric haze begins to build."` | `"Haze start distance"` |
| `Falloff` slider | `Atmospheric Haze` | `0.50` (0%–100%) | `"Controls whether haze builds gradually or concentrates in the far distance."` | `"Haze falloff"` |
| `Tint` slider | `Atmospheric Haze` | `0.0` (−100 cool to +100 warm) | `"Color temperature of the scattered atmospheric light."` | `"Haze airlight tint"` |
| `Near`–`Far` dual slider + `Pick Depth` | `StyleLayerControls` when `Depth` mask active | `0.00`–`0.45` (foreground) | `"Select the depth range affected by this style layer."` | `"Depth mask near bound"` / `"Depth mask far bound"` |

**States:**
- **Idle**: `Blur == 0`, `Haze == 0`, no layer uses `Depth` mask → zero ML cost, zero GPU overhead.
- **First-use download**: Inline 50 MB download card with progress bar + Cancel (also tracked in `BackgroundJobs`).
- **Analysing (still / current frame)**: Inline spinner `"Estimating depth…"` (< 80 ms on M1–M4); sliders remain adjustable and render immediately once the map arrives.
- **Analysing (video)**: Determinate progress `"Stabilizing depth 84 / 240 frames"` + Cancel; current frame renders immediately while full shot stabilizes.
- **Ready**: `"On-device · Ready"` (still) or `"Stabilized · 00:00–00:08.00"` (video).
- **Flat / Low-depth warning**: If depth dynamic range is tiny (e.g., flat document or chart with $p_{95} - p_5 < 0.08$), display a subtle info hint `"Scene looks mostly flat — depth separation may be subtle"` without blocking controls.
- **Stale / Failed**: Source changed or out-of-memory fallback shows `"Depth needs refresh · [Re-analyze]"` or gracefully falls back to `CPU+GPU` / lower working depth resolution (384 px) with an informative status line.

**Shortcuts (`Shortcuts.swift`, `.picture` scope):**
- `pickFocusPoint` — default `F` (toggles viewer focus reticle when in Picture; `Esc` cancels).
- `toggleDepthOverlay` — default `D` (cycles `Off` ↔ last active depth overlay mode).

### History, Automation, Batch, Export, Tutorials, and Settings
- **History (`EditHistory`)**: Depth adjustments live inside `PictureAdjustments.depth: DepthAdjustments?` (or `nil` when defaults), so existing `Field.picture` diffing records undo steps automatically with 650 ms slider coalescing and clean labels (`"Lens Blur"`, `"Pick Focus"`, `"Atmospheric Haze"`, `"Depth Mask"`). Depth maps live in the analysis cache, never inside undo snapshots.
- **Automation (`AutomationWorkflow`)**: Add `.init("depth", \.depth)` to `AutomationStep.pictureFields`. Focus picks store both `focusDepth` and `focusMode` (`.manual`, `.autoForeground`, `.point(x, y)`), so automated workflows can choose `"Auto Foreground"` to work across varying compositions.
- **Batch (`BatchPanel`)**: Batch shared Picture settings and recipes carry `DepthAdjustments`; each file computes its own depth map during batch export.
- **Export (`ProductionExport`)**: Identical Metal bokeh & haze kernels run in preview and export, scaling blur radius proportionally to output resolution (`radiusPx = blurAmount * maxRadiusFraction * min(outputWidth, outputHeight)` with `maxRadiusFraction = 0.045`, so 100% blur looks identical at 1080p preview and 4K/24MP export). If a video clip has unanalyzed frames at export time, `ProductionExport.Plan.warnings` notes `"Depth map will be analyzed before encoding"` and runs stabilization automatically.
- **Help Tutorials (`TutorialGuide`)**: Add a short step or optional guide `"Depth Blur & Haze"` using bundled `Samples/Extra/Sony-RX100V-Flower.ARW` (clear foreground flower/pot vs distant foliage) so users experience click-to-focus bokeh on a real RAW photo.
- **Settings (`Settings › Models` from `Plans/00-ml-foundation-NEXT.md`)**: Lists `Depth Effects (Depth Anything V2 Small · 50 MB · Apache-2.0)` with Download / Verify / Remove actions and analysis cache size.

### Latency targets & slow-machine behaviour
- Still depth inference (`DepthAnythingV2SmallF16` at 518×396 on ANE): **< 50 ms** on M1–M4; **< 250 ms** on Intel Mac (GPU/CPU).
- Interactive slider drag (`Blur`, `Focus`, `Focus Range`, `Haze`, `Near`/`Far` mask) with cached depth map: **< 12 ms / frame** (60 fps smooth preview at viewer resolution via separable/layered Metal bokeh shader).
- Video depth analysis + temporal stabilization: **≥ 18 fps** on M1 Pro / M3+ (ANE depth + Vision optical flow pipelined across frames).
- On slow/Intel Macs during live slider drags, `Lens Blur` uses a fast 16-tap half-resolution bokeh preview while dragging and refines to the full 48-tap multi-layer scatter-gather bokeh on pointer-up and on export.

## Model and platform

Resolve the model by the plan 00 manifest ID. Use `ModelActionButton` and `InlineModelDownloadPrompt` for install through `ModelStore` and obtain inference leases through `ModelRuntime`. Derive the display name and exact bytes from the active manifest. Headless analysis uses installed assets unless the caller explicitly opts into a download.

Apache-2.0 applies to the upstream Small checkpoint and Apple’s conversion. Keep the FP16 artifact and check its macOS 14 spec by compiling and running it there. Treat Apple’s 518×396 benchmark as a fixed-shape result; use the artifact’s declared input dimensions and invert the documented resize transform before compositing the depth map. [Upstream licence and checkpoint table](https://github.com/DepthAnything/Depth-Anything-V2#license) · [Apple package and benchmarks](https://huggingface.co/apple/coreml-depth-anything-v2-small)

| Capability | Engine / Model | Primary Source | Licence | Size | Format & Conversion | Compute Units | Speed (Apple Silicon) | Min macOS | Fallback |
|---|---|---|---|---|---|---|---|---|---|
| **Monocular depth** | **Depth Anything V2 Small** (`apple/coreml-depth-anything-v2-small`, `DepthAnythingV2SmallF16.mlpackage`) | [Hugging Face `apple/coreml-depth-anything-v2-small`](https://huggingface.co/apple/coreml-depth-anything-v2-small) · Upstream [DepthAnything `Depth-Anything-V2-Small`](https://huggingface.co/depth-anything/Depth-Anything-V2-Small) & [GitHub](https://github.com/DepthAnything/Depth-Anything-V2) | **Apache-2.0** (verified in upstream README and HF model card: **Small ONLY**; Base/Large/Giant are CC-BY-NC-4.0 and strictly excluded) | **49.8 MB** FP16 (`DepthAnythingV2SmallF16.mlpackage`) | Official Apple Core ML `.mlpackage` FP16 (input shorter side 518 px, other side multiple of 14; benchmarked at 518×396 with `0.0089` Abs-Rel error vs PyTorch FP32 on 512 COCO 4:3 images) | `.all` (ANE + GPU) | **32.80 ms** on M1 Max (macOS 15.0), **24.58 ms** on M3 Max (macOS 15.0) — Apple published benchmarks on HF card *(verify macOS 14 ANE timing in Stage 1)* | macOS 14.0+ *(verify `.mlpackage` spec version; if Apple's prebuilt targets macOS 15, re-export Apache-2.0 PyTorch weights via `coremltools` with `minimum_deployment_target=ct.target.macOS14`)* | `.cpuAndGPU` if ANE unavailable; qualify FP16; palettization is outside the selected artifact |
| **Temporal flow alignment** | Apple Vision `VNGenerateOpticalFlowRequest` (Rev 2) | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vngenerateopticalflowrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision dense optical flow (`.medium` accuracy at 518 px scale) | ANE / GPU | ~8–15 ms / frame *(benchmark in Stage 3)* | macOS 13.0+ (Rev 2) | Unwarped per-shot affine median + bilateral temporal filter |

**Licence enforcement rule:**
- `ModelStore` manifest registers only `depth-anything-v2-small` for monocular depth (Apache-2.0, SHA-256 pinned). Base (97.5M), Large (335.3M), and Giant checkpoints are **CC-BY-NC-4.0** and must never be added to Lutty's catalog or conversion scripts.
- Note in **Risks** below regarding upstream synthetic/pseudo-label dataset provenance discussion (Depth-Anything-V2 GitHub Issue #320).

## Implementation

Keep generated mattes, depth maps, privacy tracks and tracker input in oriented, clean-aperture source coordinates. Warp generated masks, depth and privacy geometry with the same source-to-output transform as the picture, then crop. Viewer clicks invert that transform to create source prompts. Existing Brush and Inverse Brush strokes use the full source extent, as in the current brush canvas. Preserve that framing and legacy mask values. Add refinement strokes in source coordinates and project the finished matte with the picture. Changing crop, zoom or stabilisation invalidates derived render work while retaining source analysis.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs depth.map, the backend ID and version, and parameters covering neutral input profile, source PTS/range and temporal algorithm version; keep user effect controls out of raw map keys. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Scene-referred pipeline placement (`Grade.swift` & `StyleKernels.swift`)
Depth estimation and depth-driven effects sit at two distinct points in the pipeline:

```text
  Source (S-Log3 / RAW linear / Rec.709)
      │
      ├──► [Analysis tap (offline / cached)]
      │       Neutral Rec.709 preview (LogRendering.neutral, no style)
      │       → DepthAnythingV2Small (518×396) → Temporal Stabilizer → Guided Upsample
      │       → Cached normalized relative depth d ∈ [0, 1] (0 = near, 1 = far)
      │
      ▼
  1. Scene Linearization (RGBAh working space)
      • Built-in Log / RAW (`grade.rendersScene` + QUEUE.md B3/B4 linear spine):
          Sony/RAW linear RGB + white balance + exposure gains + gamut compression
      • Display / Rec.709 input (non-log or technical LUT):
          Inverse Rec.709 transfer (`from709`) into linear light for optical pass
      │
  2. Atmospheric Haze (in scene-linear RGBAh, BEFORE tone curve)
      • Beer-Lambert optical scattering:
          t(d) = exp(-beta * max(0, d - start)^falloff)
          L_out = L_scene * t(d) + L_airlight * (1 - t(d))
      • Airlight tint computed in linear Rec.709 scaled to scene white (1.0–1.5 linear)
      │
  3. Lens Blur / Bokeh (in scene-linear RGBAh, BEFORE tone curve)
      • Signed Circle of Confusion:
          CoC(d) = clamp((d - focus) / max(eps, 1 - focusRange), -1, 1) * maxRadiusPx
          (dead-zone of ±focusRange/2 around focus has CoC = 0)
      • High-dynamic-range speculars (> 1.0 linear) naturally expand into bright circular
        or polygonal bokeh discs, amplified softly by `highlightBoost` before tone mapping.
      • Foreground-over-background occlusion handling (2-layer gather: near field blurs over
        in-focus subject; background blur is weight-masked by foreground depth so background
        never bleeds onto sharp foreground edges).
      │
  4. Scene Tone Curve (`SceneRendering` / `displayRGB`) or Display Rec.709 re-encode
      │
  5. `adjustPicture` (noise reduction, display picture controls, sharpen, vignette)
      │
  6. `grade.look` + `applyStyleLayers`  ◄── Depth Style Layer Mask (`SmartMaskKind.depth`)
      • Uses the exact same cached depth map d ∈ [0, 1] with [near, far] soft window
      • `StyleTexture` film grain runs here / post-crop so bokeh & haze get authentic grain
      │
  7. Crop → `compositeText`
```

**Why this placement matters:**
1. **Depth inference input**: Depth Anything V2 was trained on sRGB/Rec.709 imagery. Feeding flat S-Log3 codes degrades edge precision in shadows and highlights. Always tap the neutral display-rendered frame (with `LogRendering.neutral` and no creative style) for inference.
2. **Optical effects in scene-linear light**: Running Lens Blur in Rec.709 gamma space produces dull, gray bokeh discs instead of bright glowing speculars, and running Haze after a high-contrast LUT creates harsh clipped gray fog instead of milky atmospheric lift. Putting both in linear `RGBAh` before `SceneRendering` (integrating cleanly with `QUEUE.md` B3/B4's scene-linear glow pass) yields physically plausible results, and placing film grain (`StyleTexture`) afterward ensures bokeh discs carry natural film texture instead of blurring the grain.
3. **Crop interaction**: Lens Blur and Haze run on the uncropped frame (or padded crop extent by `maxRadiusPx` during preview/export) so blur kernels never sample black borders at the crop edge.

### Temporal stability for video (`DepthStabilizer.swift`)
Depth Anything V2 outputs frame-relative inverse depth with arbitrary per-frame scale and shift. Naive per-frame min/max normalization causes visible focus breathing and haze pumping whenever a foreground object enters or leaves frame. Video stabilization runs per shot in three passes:

1. **Shot boundary segmentation**:
   - Split the clip at explicit `TimelineEdits` cuts and visual cuts (shared cut detector from `Plans/10-smart-masks-NEXT.md` / `Plans/30-shot-detection-and-per-shot-grading.md`). Depth normalization never bridges across a cut.
2. **Per-shot robust affine alignment**:
   - Anchor frame 0 of each shot using robust percentiles ($p_2$ = far, $p_{98}$ = near) mapped to $[0, 1]$ (stored as `d = 1 - normalizedInverseDepth` so `0 = near`, `1 = far`).
   - For each subsequent frame $t$, compute dense optical flow $F_{t-1 \to t}$ (`VNGenerateOpticalFlowRequest` Rev 2) and warp aligned depth $d'_{t-1}$ onto frame $t$.
   - Mask out occluded/high-error pixels (forward-backward flow check $> 2.5$ px or luminance warp mismatch $> 0.12$).
   - Solve weighted least-squares (Huber-reweighted, 3 iterations) for scale $a_t$ and shift $b_t$ minimizing $\sum w_i (a_t \cdot d_{\text{raw},t}(i) + b_t - \text{warp}(d'_{t-1})(i))^2$, with gentle regularization toward the shot's median scale/shift to prevent long-shot drift over 30+ seconds.
   - Smooth $(a_t, b_t)$ across time with a 7-frame Savitzky-Golay / Gaussian filter.
3. **Edge-preserving temporal EMA + Guided Upsampling**:
   - Blend aligned $d'_t$ with flow-warped $d'_{t-1}$:
     `alpha = baseAlpha (0.45) + (1 - baseAlpha) * motionWeight * colorDiffWeight`
     so static background stabilizes strongly (`alpha ≈ 0.45`) while fast-moving foreground edges react immediately without ghost trails (`alpha ≈ 0.95`).
   - At render time, upsample the cached 518 px depth map to working/export resolution using the fast luminance **Guided Filter** (`MaskEdgeRefinement.swift` from Plan 10, radius 6 px, $\epsilon = 10^{-3}$) so depth discontinuities snap tightly to hair, stems, and horizon lines.

### Core types and files to add (`Sources/LuttyCore/`)
1. **`DepthAdjustments.swift`**:
   - `public enum ApertureShape: String, Codable, CaseIterable, Sendable` — `circular`, `sevenBlade`, `nineBlade`, `oval`.
   - `public enum DepthFocusMode: String, Codable, CaseIterable, Sendable` — `autoForeground`, `manual`, `point`.
   - `public struct DepthFocusKeyframe: Codable, Equatable, Sendable` — `sourceTime: Double`, `focusDepth: Double`, `focusPoint: CGPoint?`.
   - `public struct LensBlurSettings: Codable, Equatable, Sendable` — `amount: Double = 0` (`0...1`), `focus: Double = 0.25` (`0...1`), `focusRange: Double = 0.15` (`0...1`), `highlightBoost: Double = 0.25` (`0...1`), `aperture: ApertureShape = .circular`, `edgeProtect: Double = 0.8` (`0...1`), `focusMode: DepthFocusMode = .autoForeground`, `focusPoint: CGPoint? = nil`, `keyframes: [DepthFocusKeyframe] = []`.
   - `public struct AtmosphericHazeSettings: Codable, Equatable, Sendable` — `amount: Double = 0` (`0...1`), `startDistance: Double = 0.3` (`0...1`), `falloff: Double = 0.5` (`0...1`), `tint: Double = 0` (`-1...1`).
   - `public struct DepthAdjustments: Codable, Equatable, Sendable` — `blur: LensBlurSettings`, `haze: AtmosphericHazeSettings`, `var isIdentity: Bool`.
   - `public struct DepthMaskRange: Codable, Equatable, Sendable` — `near: Double = 0`, `far: Double = 0.45`, `falloff: Double = 0.18` (attached to `SmartMaskConfig` when `kind == .depth`).
   - `public enum DepthOverlayMode: String, Codable, CaseIterable, Sendable` — `off`, `focusBand`, `depthMap`.
2. **`DepthEngine.swift`**:
   - Actor managing `DepthAnythingV2SmallF16.mlpackage` loaded through `ModelStore` (`Plans/00-ml-foundation-NEXT.md`), resizing to the artifact’s declared input shape and recording the inverse geometry, returning 16-bit normalized inverse-depth buffer (`Float16` / `UInt16`).
   - Automatic foreground focus estimator: computes depth histogram weighted by center-biased Gaussian + high-frequency sharpness to pick initial `focus` depth when `focusMode == .autoForeground`.
3. **`DepthStabilizer.swift`**:
   - Cancellable background task reporting progress to `BackgroundJobs`; executes the 3-pass per-shot affine alignment and flow-guided temporal EMA across a shot or clip.
4. **`DepthTrackStore.swift`**:
   - Integrates with `Plans/00-ml-foundation-NEXT.md` analysis cache.
   - Stores **16-bit (`UInt16`, linear `[0, 65535]`)** depth maps at inference resolution (518×396 ≈ 410 KB raw, ~140–210 KB LZ4 compressed) — 16-bit avoids the visible stair-stepping/banding that 8-bit depth causes in smooth bokeh transitions and gradual haze.
   - **Memory & disk budget**:
     - 60 s @ 30 fps (1,800 frames) ≈ 250–380 MB on disk (bounded by analysis cache LRU).
     - In-memory LRU cache: max **24 decoded `MTLTexture` (`r16Unorm`) frames (~10 MB RAM)** per active clip; hard cap **32 MB RAM**.
5. **`DepthKernels.swift`** + Metal shader `Sources/LuttyCore/Shaders/DepthEffects.metal`:
   - `atmosphericHazeKernel` (`CIColorKernel` / `CIKernel`): evaluates Beer-Lambert transmittance and tinted airlight in linear `RGBAh`.
   - `lensBlurKernel` (`CIImageProcessorKernel` backed by Metal compute shader):
     - Pass 1: Signed CoC calculation + min/max tile dilation (16×16 tiles) to fast-skip fully in-focus tiles and know max foreground blur radius per tile.
     - Pass 2: Two-layer Vogel-disk gather (16 taps interactive / 48 taps settled & export) with aperture-shape weight (`Circular`, `7-Blade`, `9-Blade`, `Oval` anamorphic squeeze `1.6:1`), scene-linear specular highlight weighting (`1 + highlightBoost * max(0, luma - 1.0)`), and depth-ordered foreground/background occlusion weighting scaled by `edgeProtect`.
     - Pass 3: Subtle 3×3 median/energy-preserving fill pass to eliminate undersampling gaps at large radii.
   - `depthRangeMaskKernel` (`CIColorKernel`): turns normalized `d ∈ [0, 1]` into a smoothstep `[near, far]` soft matte with `falloff`, feeding straight into `SmartMaskRefinement` and `CIBlendWithMask`.

### Files to change (existing types and functions)
- **`Sources/LuttyCore/PictureAdjustments.swift`**:
  - Add `public var depth: DepthAdjustments? = nil` (optional for seamless decode of existing SQLite edits & recipes; helper `effectiveDepth` returns defaults). Update `isIdentity` and `normalized()`.
- **`Sources/LuttyCore/SmartMask.swift`** & **`Sources/LuttyCore/StyleLayers.swift`** (from Plan 10):
  - Add `case depth` to `SmartMaskKind` and `public var depthRange: DepthMaskRange? = nil` to `SmartMaskConfig`.
  - Resolve `.depth` masks via `DepthTrackStore` → guided upsample → `depthRangeMaskKernel` → `SmartMaskRefinement` → optional brush strokes.
- **`Sources/LuttyCore/Grade.swift`** & **`Sources/LuttyCore/StyleKernels.swift`**:
  - Insert `applyDepthEffects(_:depthMap:settings:cropBounds:interactive:)` in scene-linear `RGBAh` immediately before the `SceneRendering` tone curve in `renderScene` (and via linearize → depth effects → re-encode on non-log inputs when `depth != nil && !depth.isIdentity`).
  - Keep `GradeEngine.render` zero-cost when `depth` is nil/identity.
- **`Sources/LuttyCore/ProductionExport.swift`**, **`VideoExport.swift`**, **`StillExport.swift`**:
  - Pre-analyze depth for export range when `grade.picture.depth` is active or any enabled layer has `smartMask?.kind == .depth`; always render with `interactive: false` (full 48-tap bokeh).
- **`Sources/LuttyCore/EditHistory.swift`**, **`AutomationWorkflow.swift`**, **`PortableEditRecipe.swift`**, **`Shortcuts.swift`**:
  - Add `depth` field to `AutomationStep.pictureFields`, validate bounds (`0...1`, `tint` `-1...1`), add `pickFocusPoint` (`F`) and `toggleDepthOverlay` (`D`) shortcuts.
- **`Sources/LuttyApp/PicturePanel.swift`**, **`StyleLayerControls.swift`**, **`Viewer.swift`**, **`LuttyApp.swift`**:
  - Add `InspectorSection(title: "Depth Effects", symbol: "camera.aperture")` in `PicturePanel.swift`.
  - Add `Depth` tile and dual-handle `Near`–`Far` range slider in `StyleLayerControls.swift`.
  - Mount `DepthFocusOverlay` in `LuttyApp.swift` (`previewCanvas`) and add `depthOverlay: DepthOverlayMode` + `depthRevision: UInt64` to `Viewer.Renderer.RenderKey`.

## CLI contract

Consistent with `CLI.md` (`version: 1`, `ok`, `result` / `error`):

```sh
# Analyze depth for a still or video clip (with temporal stabilization on video)
lutty-cli --workspace "$session" depth analyze [--scope frame|shot|clip] [--time 1.2]

# Configure Lens Blur in Picture adjustments
lutty-cli --workspace "$session" depth blur --amount 0.45 --focus 0.24 --range 0.20 \
  [--focus-point 0.50,0.42] [--focus-mode auto-foreground|manual|point] \
  [--highlight-boost 0.35] [--aperture circular|7-blade|9-blade|oval] [--edge-protect 0.8]

# Configure Atmospheric Haze in Picture adjustments
lutty-cli --workspace "$session" depth haze --amount 0.30 --start 0.40 --falloff 0.50 --tint 0.12

# Configure a Depth mask on a Style Layer (extends Plan 10's `mask set`)
lutty-cli --workspace "$session" mask set --layer 0 --kind depth --near 0.0 --far 0.45 --falloff 0.18

# Export a 16-bit grayscale depth PNG for inspection or external verification
lutty-cli --workspace "$session" depth export "$scratch/depth.png" [--time 1.2]

# Check depth cache status, shot ranges, and temporal stability metrics
lutty-cli --workspace "$session" depth status
```

`edit recipe` JSON extension:
```json
{
  "picture": {
    "depth": {
      "blur": {
        "amount": 0.45,
        "focus": 0.24,
        "focusRange": 0.20,
        "highlightBoost": 0.35,
        "aperture": "sevenBlade",
        "edgeProtect": 0.80,
        "focusMode": "autoForeground"
      },
      "haze": {
        "amount": 0.30,
        "startDistance": 0.40,
        "falloff": 0.50,
        "tint": 0.12
      }
    }
  }
}
```

Example `depth analyze` JSON result:
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "model": "depth-anything-v2-small-fp16",
    "framesAnalyzed": 240,
    "shots": [{ "start": 0.0, "end": 8.008, "temporalJitter": 0.008 }],
    "depthRange": { "p05": 0.09, "p95": 0.91 },
    "cacheBytes": 42810400,
    "elapsedMilliseconds": 8940
  }
}
```

## Verification

- **Unit tests (`Tests/LuttyCoreTests/DepthEffectsTests.swift`)**:
  - `DepthAdjustments` Codable round-trip, backwards-compatible decoding of pre-depth `PictureAdjustments` JSON, identity fast-path check, `AutomationStep` diff/replay, and `PortableEditRecipe` round-trip.
  - Synthetic scene-linear bokeh test: synthetic `RGBAh` image with two depth planes (`d = 0.1` foreground, `d = 0.9` background) containing a `10.0` linear specular point in the background; assert that `Blur = 0.6, Focus = 0.1` keeps foreground sharpness ≥ 98% (Laplacian variance), produces a bright circular disc with peak linear radiance > 1.5× an equivalent sRGB-blurred control, and keeps foreground-edge halo bleed < 2% of background intensity (`edgeProtect = 0.8`).
  - Synthetic Beer-Lambert haze test: monotonic transmittance curve vs depth, zero change for `d < startDistance`, warm vs cool `tint` shifts `R - B` with expected sign, no negative values or NaNs in `RGBAh`.
  - Depth mask test: `near = 0.0, far = 0.4` selects near plane (`matte > 0.95`) and excludes far plane (`matte < 0.05`) with smooth transition across `falloff`.
  - Temporal stabilizer test: synthetic 30-frame sequence with injected random per-frame affine scale (±15%) and shift (±0.12) noise; assert post-stabilization frame-to-frame depth MAD on static background drops by **≥ 80%** to **< 0.015**.
- **Real media integration tests (using bundled `Samples/`, gated when model installed)**:
  - `Samples/Extra/Sony-RX100V-Flower.ARW`: depth map places the foreground flower/red pot significantly closer than background foliage (`meanDepth(flower) + 0.25 < meanDepth(background)`); focusing on the flower keeps flower edge sharpness intact while reducing background Laplacian variance by ≥ 60%.
  - `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4`: atmospheric haze lifts distant cliffs/horizon more than foreground water (`deltaLuma(far) > 3 * deltaLuma(near)`).
  - `Samples/Extra/Lavender-SLog3-Cine-Derived.mp4` (240 frames): verify neutral-render input tap produces clean depth on S-Log3 footage, temporal jitter MAD < 0.02 across the shot, and preview-vs-export frame PSNR **≥ 42 dB** (identical kernels, no resolution mismatch).
- **Performance tests**:
  - Still inference latency on Apple silicon < 60 ms; interactive preview drag frame time < 16 ms; `DepthTrackStore` peak RAM ≤ 32 MB on 240-frame clip.
- **UI & layout checks**:
  - `lutty-cli ui inspect` and screenshot check of `PicturePanel` (`Depth Effects` expanded) at 378 pt inspector width (no text truncation or slider crowding), `StyleLayerControls` with the single-row Mask picker with Depth before Brush without overflow, and `DepthFocusOverlay` focus band rendering cleanly on light and dark footage.
  - Tutorial run verification if `"Depth Blur & Haze"` guide is added.

## Stages

1. **Stage 1 — Core depth inference & model integration**: Register `depth-anything-v2-small` (Apache-2.0) in `ModelStore` (`Plans/00-ml-foundation-NEXT.md`), build `DepthEngine` (with neutral-rendered log input tap) and `DepthTrackStore` (16-bit LZ4 cache), add `depth analyze|export|status` CLI commands, verify macOS 14 compatibility and ANE latency on `Sony-RX100V-Flower.ARW`.
2. **Stage 2 — Scene-linear Haze & Lens Blur kernels + still UI**: Implement `DepthAdjustments`, `DepthEffects.metal` (Beer-Lambert haze + two-layer Vogel-disk bokeh with foreground edge protection), wire into `Grade.swift` / `StyleKernels.swift` before `SceneRendering`, build `Picture › Depth Effects` UI, `Pick Focus` viewer reticle, `Depth View` overlay, and `depth blur|haze` CLI commands.
3. **Stage 3 — Depth Mask source for Style Layers**: Add `SmartMaskKind.depth`, `DepthMaskRange`, dual-handle `Near`–`Far` slider + `Pick Depth` in `StyleLayerControls.swift`, sharing `DepthTrackStore` and `MaskEdgeRefinement` with `Plans/10-smart-masks-NEXT.md`.
4. **Stage 4 — Video temporal stabilization & focus keyframes**: Build `DepthStabilizer` (shot boundary split, `VNGenerateOpticalFlowRequest` Rev 2 affine alignment, bilateral temporal EMA), depth coverage band within the video strip, optional `Focus` keyframes, and `ProductionExport` full-resolution video parity.
5. **Stage 5 — Batch, Automation, Tutorials & polish**: Wire `AutomationStep`, `PortableEditRecipe`, `BatchPanel` auto-foreground mode, shortcuts (`F`, `D`), optional Flower RAW tutorial guide, and performance/visual regression suite.

## Risks and open questions

- **Upstream training dataset licence debate (Depth Anything V2)**: While the `Depth-Anything-V2-Small` code and weights carry an explicit Apache-2.0 licence on GitHub and Hugging Face, an open community issue (`DepthAnything/Depth-Anything-V2#320`) raised questions about the licences of some synthetic/pseudo-labeled datasets used during training. Legal review before commercial release is recommended; keep the `DepthEngine` behind a narrow protocol so another Apache-2.0 / MIT monocular depth model can be swapped in via `ModelStore` with zero UI or shader changes.
- **macOS 14 `.mlpackage` deployment target**: Apple's prebuilt `apple/coreml-depth-anything-v2-small` was benchmarked on macOS 15.0; verify on macOS 14 in Stage 1 and, if needed, publish a Lutty-converted `DepthAnythingV2SmallF16` `.mlpackage` compiled with `coremltools` `minimum_deployment_target=ct.target.macOS14`.
- **Foreground haloing around hair and glass**: Monocular depth models sometimes blur thin strands of hair or misplace reflections in windows/glasses. Guided-filter upsampling + `Edge Protect` handle most hair edges, and users can dial `Edge Protect` or use a `Subject` mask layer (Plan 10) if a glass reflection needs manual override.
- **Coordination with `QUEUE.md` B3/B4**: `QUEUE.md` B3/B4 expands Lutty's scene-linear spine (`CIRAWFilter` linear output and scene-light glow before `SceneRendering`). Stage 2 should hook directly into that linear pass (running Atmospheric Haze → Lens Blur → Scene Glow → `SceneRendering`) rather than duplicating linearize/re-encode passes.
- Keep the shared one-row Mask picker at 378 pt. The menu lists Whole, Subject, Person, Click, Depth and Brush.

## Related additions (4 December 2026)

- [Plan 94](94-macos-platform-apis-NEXT.md) uses the depth map carried inside iPhone photos, and the recorded depth and focus of Cinematic-mode video, in place of estimated depth when a file has them.

> **Status (Milestone 3 on `ws2/a-ml-masks-depth`):** Implemented & verified (scene-linear Lens Blur & Atmospheric Haze via runtime-compiled `CIImageProcessorKernel` Metal compute in `DepthKernels.swift`, Depth Mask sharing `Grade.depthMap` in `StyleLayerMaskRow.swift`, `ImageIODepthProvider` camera auxiliary disparity/depth, streaming Vision Rev 2 + Huber WLS `DepthStabilizer` & chunked `.ldepth` v1 in `AnalysisArtifactStore`, `DepthFocusOverlay` via `FrameTransformStack`, video focus keyframes + timeline strip, `BatchPanel` auto-foreground override, `F`/`D` Picture shortcuts, `AutomationWorkflow` v16, `PortableEditRecipe` v8, `lutty-cli depth …` & `mask set --kind depth`). `TutorialGuide.swift` remains intentionally untouched per Milestone 3 scope; Cinematic-mode video depth remains future Plan 94 follow-up work.
