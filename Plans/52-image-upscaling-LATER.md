# Still Image Upscaling ("Enhance")

Enlarge tight crops and small still exports cleanly by 2× or 4× on-device using Apple VideoToolbox on qualified macOS 26+ systems, with a Strength blend against Lanczos to tame neural artefacts and a live split-screen Before/After preview in the viewer. Enhance appears automatically in Export and Picture whenever a crop or output dimension would upscale, works identically across preview, Export, Batch, Automation, and `lutty-cli`, and uses overlapping tile-based processing so peak memory stays bounded even on large outputs.

## Experience

**Enhance Resolution** is one output slot. Plan 52 supplies the still card and Picture shortcut to that setting. Plan 40 supplies the video card inside Frame Processing. Use the labelled still curtain control in the viewer.

### Where it lives and why

- **Export inspector (`Sources/LuttyApp/ExportPanel.swift` → `Output Settings`):** The exact moment most users discover they need upscaling is when `Output frame` exceeds the cropped source resolution (e.g., cropping a 33 MP RAW down to 720×900 and exporting to `Instagram Feed` 1080×1350, or entering `Long edge: 4000` in `Custom`). An inline **Enhance Resolution** block appears right beneath `Output frame` whenever a still export would upscale — and stays available in collapsed form for `High-def image` and `Custom` so users can also explicitly request 2×/4× enlargement on any still.
- **Picture inspector (`Sources/LuttyApp/PicturePanel.swift`):** After applying a tight crop on a still (cropped long edge < 1600 px or < 40% of source), a compact **Enhance** row appears at the bottom of `Picture Controls` so users can inspect 2×/4× enlargement and tune Strength in the viewer before reaching Export.
- **Viewer (`Sources/LuttyApp/Viewer.swift`):** When Enhance is enabled on the current still, a subtle bottom-center pill offers a draggable **Before / After** split curtain (`Lanczos` | `Enhanced 2× · 85%`) and hold-to-compare shortcut (`\`), rendering the visible ROI through the exact same pipeline as export.
- **Batch inspector (`Sources/LuttyApp/BatchPanel.swift`):** Adds a shared **Enhance stills** control (`Each file’s setting`, `Auto when upscaling`, `2×`, `4×`, `Off`) + Strength slider for batch-exporting mixed or still folders.
- **Settings › Models** shows Apple-managed availability through `apple-videotoolbox` from plan 00.

### Primary workflow (first click to export)

1. User opens `Sony-a7IV.ARW` in **Picture** (`⌘3`), applies a tight 4:5 crop (cropped region `640 × 800`), adjusts exposure/contrast, and applies a creative style.
2. User opens **Export** (`⌘5`) and picks **Instagram Feed** (`1080 × 1350`).
3. Under `Output Settings`, `Output frame` reads `1080 × 1350 · Upscaling 1.69× from 640 × 800`. Directly below, the **Enhance Resolution** card appears with an **Enhance** toggle (`Off` by default — Lutty never alters pixels with neural synthesis without opt-in).
4. User flips **Enhance** on.
   - **First use** runs immediately for the qualified low-latency scaler. Prompt inline through plan 00 for a missing full-quality Apple asset. On unsupported devices offer Standard Scaling.
5. Once ready, **Scale** defaults to **Auto** (`2×` chosen because `1.69× ≤ 2.0×`, then Lanczos-downscaled to exact `1080 × 1350`), and **Strength** defaults to `85%`.
6. The viewer switches to show the enhanced still at the current zoom (or offers **Inspect 1:1** to jump to 100% zoom). User drags the **Before / After** vertical curtain across a textured edge to compare `Lanczos` vs `Enhanced 2×` and pulls **Strength** down to `70%` to keep skin texture natural.
7. User clicks **Export** (or `⌘E` Quick Export). Export renders the tiled upscale off the main actor with per-tile progress in the **Jobs** tray (`BackgroundJobs`) and writes the final file.

### Secondary workflows

- **Explicit 2× / 4× enlargement for print or Photo Master:** User crops a small still to `1200 × 800`, opens **Picture** (or **Export › High-def image**), enables **Enhance**, and selects **2×** (`2400 × 1600`) or **4×** (`4800 × 3200`) to write a high-resolution 16-bit TIFF + JPEG master.
- **Batch export of mixed crops:** User selects 40 picked stills in **Batch** (`⌘6`), sets **Preset** to `Instagram Feed` and **Enhance stills** to `Auto when upscaling` (`Strength 80%`). Only stills whose crop is smaller than `1080 × 1350` run neural upscaling; full-size stills downscale normally via Lanczos without extra compute.
- **Automation & Recipes:** Enabling Enhance (`2×`, `Strength 75%`) on a still is recorded in `AutomationWorkflow` and saved in `PortableEditRecipe` (inside the `picture` group, or a dedicated `enhance` group) so a "Tight Crop Print" workflow replays consistently across a shoot.
- **CLI-driven enlargement:** `lutty-cli --workspace session.json picture enhance --mode 2x --strength 0.8` followed by `lutty-cli --workspace session.json export run out/ --preset high-def-image`.

### Exact controls, states, shortcuts, and mockups

#### Export inspector (`ExportPanel.swift` → `Output Settings`, ~378 pt wide)

```
┌────────────────────────────────────────────────────────┐
│ ▾ Output Settings                                      │
│ Output frame                               1080 × 1350 │
│ Upscaling 1.69× from 640 × 800                         │
│ ┌────────────────────────────────────────────────────┐ │
│ │ Enhance Resolution                         [● ON ] │ │
│ │ Scale:    [ ● Auto (2×) |  2×  |  4× ]             │ │
│ │ Strength  ━━━━━━━━━━━━━●━━━  85%              [↺]  │ │
│ │ Blends neural detail with Lanczos to reduce halos. │ │
│ │ [ ◫ Before / After ]  [ 1:1 Inspect ]              │ │
│ └────────────────────────────────────────────────────┘ │
│ (First use, before download):                          │
│ ┌────────────────────────────────────────────────────┐ │
│ │ Enhance Resolution · On-device                     │ │
│ │ Download Super Resolution model      [Download]     │ │
│ └────────────────────────────────────────────────────┘ │
│ Output format                          JPEG            │
│ Framing                                Keep Crop ▾     │
└────────────────────────────────────────────────────────┘
```

#### Viewer Before / After Split Curtain (`Viewer.swift`, when Enhance is On)

```
┌────────────────────────────────────────────────────────────────┐
│   Lanczos                      ┃   Enhanced 2× · 85%           │
│                                ┃                               │
│         [ Lanczos side ]       ┃      [ Enhanced side ]        │
│                               (┃)  ← draggable handle          │
│                                ┃                               │
│              [ ◫ Split: On ]  [ Hold \ Compare ]  [ 100% ]     │
└────────────────────────────────────────────────────────────────┘
```

| Control | Placement | Default | States | Shortcut | Tooltip (`OptionTooltip`) | Accessibility Name |
|---|---|---|---|---|---|---|
| Enhance toggle | `ExportPanel` (`Output Settings`) & `PicturePanel` (`Picture Controls`), stills only | `Off` (`mode == .off`) | `Off`, first-use download prompt, downloading (`%` + Cancel), previewing (spinner), ready, failed (`Retry` / Lanczos fallback) | — | `"Enhance Resolution"` · `"Upscale tight crops and small stills on this Mac using neural super resolution."` | `"Enhance still resolution"` |
| Scale segments | Inside Enhance card | `Auto` (picks `2×` for ratio ≤ 2.0, `4×` for > 2.0; in Picture defaults to `2×`) | `Auto`, `2×`, `4×` (`4×` disabled with warning if output exceeds 120 MP pixel budget) | — | `"Upscale Factor"` · `"Choose 2×, 4×, or let Lutty pick from the export size."` | `"Enhance scale factor"` |
| Strength slider | Inside Enhance card, with inline `SliderReset` | `0.85` (`85%`, range `0...1`) | Live 60 fps blend in viewer (re-uses cached super-res + Lanczos buffers!) | — | `"Enhance Strength"` · `"Blends neural super resolution (100%) with Lanczos (0%) to control artefacts."` | `"Enhance strength"` |
| Before / After split toggle | Viewer bottom pill & Enhance card | `Off` (or `On` when user clicks `Before / After`) | `Off`, `Split` (draggable divider, default 50%), `Hold Compare` (shows pure Lanczos) | — | `"Compare Enhance"` · `"Compare neural upscale against Lanczos."` | `"Before and after enhance split"` |
| Batch Enhance picker | `BatchPanel` shared adjustments (when stills present) | `Each file’s setting` | `Each file’s setting`, `Auto when upscaling`, `2×`, `4×`, `Off` + Strength slider | — | `"Batch Enhance"` · `"Apply still super resolution across selected photos. Videos are skipped."` | `"Batch enhance stills"` |

### Integration across Lutty

- **History (`EditHistory`):** `Grade.upscale` (`StillUpscaleSettings`) is tracked as a dedicated `.upscale` field mapped to `EditScope.picture`, so toggling Enhance, changing `2×`/`4×`, or dragging `Strength` is undoable (`"Enable Enhance 2×"`, `"Adjust Enhance Strength"`) and coalesces slider drags within 650 ms.
- **Automation (`AutomationWorkflow`):** `AutomationStep` records `upscale` changes cleanly (`requiresVideo == false`; when replayed on a video clip, preflight warns/skips the still-only upscale step cleanly without failing unrelated grade steps).
- **Portable Recipes (`PortableEditRecipe`):** Saved inside the `picture` recipe group (backwards-compatible optional `upscale: StillUpscaleSettings?` field) so existing v1 recipes decode with `upscale = nil`.
- **Batch (`BatchPanel`):** Supports per-file `Grade.upscale` or batch-wide override (`Auto when upscaling`, `2×`, `4×`, `Off`), affecting only stills (`GradeEngine.isStill`).
- **Export (`ExportPanel`, `ProductionExport`, `StillExport`):** `ProductionExport.Plan` reports `upscaleApplied`, `upscaleScale`, `upscaleBackend`, and warns if the requested 4× output is clamped by the 120 MP still pixel budget (`120_000_000` pixels in `ProductionExport.swift:773`). `QuickExportConfiguration` preserves Enhance settings.
- **Help tutorials (`TutorialGuide`):** Optional follow-on tutorial or step note in `Style a Photo` showing tight crop + Enhance.
- **Settings › Models** shows Apple-managed availability through `apple-videotoolbox` from plan 00.

### Empty, failure, slow-machine states and "great" latency

- **Video selected:** Enhance controls are hidden for video assets (the export slot renders the plan 40 video card when eligible).
- **Target size smaller than crop (downscaling) with `Auto`:** Card stays collapsed to a single quiet toggle (`Enhance: Off · Source is larger than output`) so it never wastes compute on downscales unless the user explicitly chooses `2×`/`4×` for `High-def image` / `Custom`.
- **Pixel budget exceeded (> 120 MP):** E.g., 4× on a full 33 MP Sony a7 IV RAW would be 528 MP; Lutty disables `4×` (and shows `"4× exceeds the 120 MP still export limit — crop first or use 2×"`) rather than failing mid-export.
- **Model missing / offline / OOM / Core ML failure:** Viewer and export show a clear inline error (`"Enhance unavailable — exporting with Lanczos or Retry"`) and never corrupt or lose an export.
- **Slow / Intel machines:** Tile progress updates smoothly in the Jobs tray (`Tile 12 of 36`); viewer Enhance only renders the **currently visible viewport tile neighborhood** (typically 2–6 tiles = < 0.8 s) rather than upscaling off-screen pixels, and cancels immediately when the user pans, zooms, or drags a Picture slider.
- **What "great" feels like:**
  - Dragging the **Strength** slider or **Before / After** split curtain once the tile cache is warm: **60 fps (< 16 ms)** (pure Metal/Core Image linear blend).
  - Viewer ROI preview (visible 1024×1024 region at 2×) on M1–M4: **< 600 ms**.
  - Measure 2× and 4× on M1 and current hardware. Record first-session latency and throughput separately.

## Model and platform

Use plan 00’s macOS 26 SDK flag and runtime checks and share plan 40’s VideoToolbox wrapper. Apple manages the weights and publishes no download size. Qualify the configured formats on actual HDR/SDR pixels before exposing Enhance.

### Older systems and deferred Core ML backend

Use standard Lanczos scaling on macOS 14/15, Intel, or unsupported Apple configurations. A saved neural request requires explicit confirmation of Standard Scaling before delivery.

Real-ESRGAN source is BSD-3-Clause. The official releases provide `RealESRGAN_x2plus` and `RealESRGAN_x4plus` at about 67 MB FP32 each. The repository does not separately grant rights to redistribute those weights, the checkpoint issue is unresolved, and the training sources need review. The compact `realesr-general-x4v3` shares the rights question and is a video candidate in plan 40. If cleared, evaluate `x4plus` first. A pinned PyTorch/coremltools conversion to a macOS 14 FP16 ML Program could use fixed 256 px input tiles, producing 1024 px output tiles and a roughly 33 MB artifact. Use `.all` on Apple silicon and check placement and seams. Deliver 2× by Lanczos reduction of the 4× result if it passes quality and latency tests. Register a model through plan 00 only after those gates. [Source licence](https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE) · [Official weights](https://github.com/xinntao/Real-ESRGAN/releases) · [Checkpoint terms](https://github.com/xinntao/Real-ESRGAN/issues/677) · [Training description](https://github.com/xinntao/Real-ESRGAN/blob/master/docs/Training.md) · [Lanczos](https://developer.apple.com/documentation/coreimage/cilanczosscaletransform)

### Native Apple backend (macOS 26+ Apple silicon): `VTFrameProcessor` Super Resolution

| Property | Value |
|---|---|
| **Apple APIs** | 1. `VTSuperResolutionScalerConfiguration` (`inputType: .image`, `qualityPrioritization: .normal`) — `https://developer.apple.com/documentation/videotoolbox/vtsuperresolutionscalerconfiguration`<br>2. `VTLowLatencySuperResolutionScalerConfiguration` — `https://developer.apple.com/documentation/videotoolbox/vtlowlatencysuperresolutionscalerconfiguration` |
| **Availability** | **macOS 26.0+** (`#available(macOS 26, *)`), runtime-checked via `.isSupported` (Apple silicon). |
| **Capabilities and limits** | Apple documents up to 1920 × 1920 for full-quality image input on macOS. Query `supportedScaleFactors`, pixel-buffer attributes and model status before allocation. Query low-latency factors by input size using `supportedScaleFactors(frameWidth:frameHeight:)`. Check results on-device. The full-quality scaler can require an Apple system asset. |
| **Selection policy** | Use the low-latency scaler for 2× when the size-specific query returns 2.0 and the pixel format is qualified. Prefer full-quality `.image` for 4× when supported. Otherwise use the qualified low-latency configuration if its query returns 4.0. Offer Standard Scaling on unsupported configurations. |

## Implementation

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs still.upscale-preview, the backend ID and version, and parameters covering source fingerprint, grade/crop, tile ROI, dimensions, profile and OS backend version. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Architectural decision: Upscale AFTER crop & tonal/color grade, BEFORE grain/texture and text

**Decision:** Place super-resolution **between tonal/color grading and finishing effects (sharpness, film grain/halation, text overlays)**, operating on the **cropped, full-resolution developed still** — never on the 2400 px preview proxy and never on raw linear sensor data.

```
Full-res Source (RAW CIRAWFilter scaleFactor=1.0 or JPEG/PNG/TIFF)
  │
  ▼  1. Crop to plan.normalizedCrop (+24 px context halo)
  │     (avoids wasting 10–40× compute on discarded pixels)
  ▼  2. RAW linear/scene development + Auto + CINoiseReduction
  │     + Picture tone/color (exposure, contrast, shadows, highlights, warmth, saturation, vignette)
  │     + Look & Style Layers (color/tone only — NO grain/halation texture yet)
  │
  ▼  3. Super-Resolution Stage (when Enhance is enabled):
  │     • Display-referred sRGB/Rec.709 [0, 1] RGB (preserves wide-gamut P3 chroma via
  │       luma-detail / chroma-safe clamping if exporting P3)
  │     • Qualified tiled VTFrameProcessor or standard Lanczos
  │     • Matched Lanczos upscale to same 2×/4× grid
  │     • Artefact blend: out = mix(lanczos, superRes, strength)
  │     • If target dimensions != exact 2×/4× (e.g., 1.69×), supersample down to exact
  │       plan.width × plan.height via PreviewMedia.downscale (CILanczosScaleTransform)
  │
  ▼  4. Post-Upscale Finishing (at final output resolution):
        • picture.sharpness (CISharpenLuminance, scaled to output longEdge — prevents
          unsharp-mask ringing from being amplified by sharpening and scaling)
        • StyleTexture (film grain & halation — grain stays fine at output size instead of
          being smoothed or turned into wormy GAN artefacts)
        • compositeText (vector-crisp text overlays at exact plan.width × plan.height)
        • ExportDither.apply8Bit (for JPEG/PNG)
```

**Why this placement beats alternatives:**
1. Develop RAW and grade first, then convert into the processor’s qualified input format. If exact delivery gamut or headroom cannot round-trip, offer Standard Scaling.
2. Add grain and rasterize text after scaling so grain size and glyph edges stay correct at delivery resolution.
3. **Why after `CINoiseReduction` and before `CISharpenLuminance`?** Denoising *before* super-resolution gives the network clean edges; deferring `CISharpenLuminance` until *after* super-resolution prevents pre-sharpening halos from being exaggerated 4×.
4. Crop before processing to bound tile count. Preserve a 24 px source halo at crop and tile boundaries, then clip the assembled output to the requested extent.

### Tiled processing and memory control

- **Tile geometry:** Input tile `256 × 256` px, overlap `16 px` on each interior edge (effective stride `224 × 224` px), reflection-padded (`kCIImageEdgeClamp` / mirror pad) at image boundaries so edge pixels never darken.
- **Seam feathering:** Each output tile (`512 × 512` at 2× or `1024 × 1024` at 4×) multiplies its `32 px` (2×) or `64 px` (4×) overlap band by a 2D separable raised-cosine (`0.5 - 0.5 * cos(π * t)`) weight mask and accumulates into a preallocated tiled RGBA16F (`vImage_Buffer` / `MTLTexture`) destination buffer, normalized by accumulated weights. Maximum seam discontinuity is `< 0.5 / 255`.
- **Memory ceiling:** Each tile runs inside `autoreleasepool` with reused `CVPixelBuffer` / `MLMultiArray` scratch buffers (`256×256` input + `1024×1024` output = ~12 MB scratch). Peak working memory during a 4096×4096 4× export stays **< 350 MB** (model ~120 MB + output RGBA16F buffer 128 MB + Core Image intermediates ~80 MB).
- **Cancellation & progress:** Between every tile, check `try Task.checkCancellation()` and report `tileIndex / totalTiles` to `ProductionExport.Progress` → `BackgroundJobs`.

### New files to add

**`Sources/LuttyCore/ML/Upscale/`:**
- `StillUpscaleSettings.swift` — `Codable`, `Equatable`, `Sendable` struct on `Grade`:
  ```swift
  public struct StillUpscaleSettings: Codable, Equatable, Sendable {
      public enum Mode: String, CaseIterable, Codable, Sendable { case off, auto, x2, x4 }
      public var mode: Mode = .off
      public var strength: Double = 0.85 // 0...1 blend between Lanczos (0) and neural SR (1)
  }
  ```
- `UpscaleTileDriver.swift` — Generic overlapping tile splitter, reflection padder, raised-cosine Hann blender, cancellation & progress reporter, and Lanczos strength-blend compositor (`CIColorKernel` / `CIDissolveTransition` in linear/display-matched space).
- `VTSuperResolutionUpscaler.swift` — `#available(macOS 26, *)` wrapper around `VTFrameProcessor` (`VTLowLatencySuperResolutionScalerConfiguration` for 2×/4× and `VTSuperResolutionScalerConfiguration` for high-quality 4× with `.image` inputType and `RGhA` buffers), reporting availability and system model status.
- `StillUpscaler.swift` — Facade selecting the backend (qualified `VTSuperResolutionUpscaler` vs Lanczos), resolving `.auto` scale (`ratio <= 1.02` → skip, `ratio <= 2.05` → `2×`, `else` → `4×`), caching viewer ROI enhanced tiles in `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) keyed by `SourceFingerprint` + pre-upscale grade hash + ROI rect + scale, and exposing both full-image export and viewport-ROI preview entry points.

**`Sources/LuttyApp/`:**
- `EnhanceControlsView.swift` — Reusable SwiftUI card (`Enhance` toggle, `Auto | 2× | 4×` segment picker, `Strength` slider with `SliderReset`, plan 00’s inline Apple asset prompt, and `Before / After` button) shared between `ExportPanel` and `PicturePanel`.
- `EnhanceSplitOverlay.swift` — Draggable vertical Before/After split curtain and bottom pill (`Lanczos` | `Enhanced 2× · 85%`) mounted inside `Viewer.swift`.

### Existing files to change

| File | Changes |
|---|---|
| `Sources/LuttyCore/Grade.swift` | Add `public var upscale = StillUpscaleSettings()` to `Grade`; add `renderPreUpscale(_:with:)` and `renderPostUpscale(_:with:outputSize:)` helpers on `GradeEngine` so `render(...)` stays source-compatible for video and non-upscaled stills while `StillExport` and `Viewer` cleanly split before/after upscaling. |
| `Sources/LuttyCore/ProductionExport.swift` | Add `upscaleMode`, `upscaleScale`, `upscaleRatio`, `upscaleBackend` fields to `ProductionExport.Plan`; accept optional `"upscale": "off|auto|2x|4x"` and `"upscaleStrength": "0.85"` in `Configuration` settings (for still presets and `custom`); when `grade.upscale.mode == .x2` or `.x4` and no `fixedSize`/`longEdge` is set (e.g. `high-def-image` or `custom` blank longEdge), scale `size` by 2× or 4× and enforce the 120 MP pixel budget; add `.upscaling(Double)` case to `ProductionExport.Progress`. |
| `Sources/LuttyCore/StillExport.swift` | Make `writeStill` async (called from `ProductionExport.run`) so when `plan.upscaleScale != nil`, it runs `renderPreUpscale` → `StillUpscaler.upscale(...)` (streaming `.upscaling(fraction)` progress) → `renderPostUpscale` → `ExportDither.apply8Bit` → `CGImageDestinationFinalize`. |
| `Sources/LuttyCore/EditHistory.swift` | Include `grade.upscale` in `Field.picture` (or dedicated `Field.upscale` under `EditScope.picture`) with descriptive labels `"Enable Enhance 2×"`, `"Disable Enhance"`, `"Adjust Enhance Strength"`. |
| `Sources/LuttyCore/AutomationWorkflow.swift` & `PortableEditRecipe.swift` | Add optional `upscale: StillUpscaleSettings?` to `AutomationStep` and `PortableEditRecipe` (`picture` group); keep `requiresVideo == false` and skip silently on video targets with compatibility note. |
| `Sources/LuttyApp/LibraryStore.swift` | Add `var upscale: StillUpscaleSettings? = nil` to `LibrarySnapshot.Edit` (backwards-compatible optional Codable field). |
| `Sources/LuttyApp/ExportPanel.swift` | Show `Upscaling N.NN× from W × H` subtitle under `Output frame` when `plan.upscaleRatio > 1.02`, and embed `EnhanceControlsView` for stills. |
| `Sources/LuttyApp/PicturePanel.swift` | Embed compact collapsible `EnhanceControlsView` at the bottom of `Picture Controls` for stills (auto-expanded when a tight crop is applied). |
| `Sources/LuttyApp/BatchPanel.swift` & `LuttyApp.swift` | Add `batchUpscaleMode` and `batchUpscaleStrength` to `Workspace` and `BatchPanel` shared adjustments; apply to still export jobs in `enqueueExports`; preserve upscale settings in `QuickExportConfiguration`. |
| `Sources/LuttyApp/Viewer.swift` | For stills with `grade.upscale.mode != .off`, trigger debounced (200 ms) off-main-actor ROI upscale via `StillUpscaler`, cache both the neural output and matched Lanczos output so dragging `Strength` or the `EnhanceSplitOverlay` curtain renders at 60 fps in Metal/Core Image. |
| `Sources/LuttyCLI/Workspace.swift`, `Contract.swift`, `WorkspaceOperation.swift` | Add `upscale: StillUpscaleSettings?` to `Decision`; accept `--upscale off|auto|2x|4x` and `--upscale-strength 0..1` on `picture enhance`, `export plan/run/batch`, and `edit recipe`. |

## CLI contract

Follow `CLI.md` and plan 00’s Apple system-asset handling.

```sh
lutty-cli --workspace "$session" picture enhance --mode auto|2x|4x|off [--strength 0.85]
lutty-cli --workspace "$session" edit recipe '{"upscale":{"mode":"2x","strength":0.8}}'
lutty-cli --workspace "$session" export plan out/ --preset instagram-feed --settings '{"upscale":"auto","upscaleStrength":"0.85"}'
lutty-cli --workspace "$session" export run out/ --preset high-def-image --settings '{"upscale":"2x","upscaleStrength":"0.85"}'
lutty-cli --workspace "$session" export batch out/ --scope picked --preset instagram-feed --settings '{"upscale":"auto","upscaleStrength":"0.8"}'
```

**JSON output (`export plan`):**
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "preset": "instagram-feed",
    "jobs": [
      {
        "file": "/abs/path/Sony-a7IV.ARW",
        "output": "/abs/path/out/Sony-a7IV__instagram-feed.jpg",
        "width": 1080,
        "height": 1350,
        "crop": [2400, 1500, 640, 800],
        "upscale": {
          "enabled": true,
          "requestedMode": "auto",
          "modelScale": 2,
          "effectiveRatio": 1.6875,
          "strength": 0.85,
          "backend": "vt-low-latency-super-resolution"
        },
        "warnings": []
      }
    ],
    "skipped": []
  }
}
```

If an explicit neural request needs a supported Apple asset, return `E_MODEL_MISSING` and identify the Apple install action. If the platform or dimensions are unsupported, report `E_MODEL_UNSUPPORTED` and the Standard Scaling setting. Mixed-batch video jobs report `"upscale": null`.

## Verification

- **Unit tests (`Tests/LuttyCoreTests/ImageUpscalingTests.swift`):**
  - **Tile seam accuracy:** Upscale a synthetic 600×500 diagonal-line and smooth-gradient fixture through `UpscaleTileDriver` (using an identity/exact-2× mock tile kernel) and assert max absolute error across all tile boundaries is `< 1e-4` (zero visible grid seams).
  - **Strength blend boundaries:** Assert `strength == 0.0` matches pure Lanczos bit-for-bit (PSNR > 70 dB), `strength == 1.0` matches pure neural output, and `strength == 0.5` equals exact midpoint pixelwise.
  - **Pipeline ordering (grain & text crispness):** Export a cropped `Samples/Extra/Sony-RX100V-Flower.ARW` at 2× with a `TextOverlay` and film grain enabled; verify text edge contrast gradient at output resolution matches native vector text (not 2× blurred) and output dimensions match `2 × crop` exactly.
  - **RAW full-res guarantee:** Verify `StillExport` develops `Samples/Media/Sony-a7IV.ARW` at `scaleFactor = 1.0` (native 7008×4672) before cropping, never upscaling the 2400 px preview cache.
  - **Pixel budget guard:** Assert requesting 4× on uncropped `Sony-a7IV.ARW` (528 MP > 120 MP limit) throws a clear plan error, while 2× on a 1600×1200 crop succeeds.
  - **Undo, Recipe, Automation & Batch:** Round-trip `StillUpscaleSettings` through `EditHistory` undo/redo, `PortableEditRecipe`, `AutomationWorkflow`, `LibrarySnapshot`, and mixed still+video Batch export.
- **Performance & memory measurements:**
  - Peak RSS during 1024×1024 → 4096×4096 tiled 4× export stays **< 400 MB** delta over baseline.
  - Cancellation mid-export terminates within **1 tile (< 250 ms)** and removes staging files cleanly.
  - Viewer Strength slider drag with cached tiles runs at **< 16 ms/frame**.
- **UI & CLI checks:**
  - `lutty-cli ui screenshot --page export` with a tightly cropped `Sony-RX100V-Flower.ARW` showing the `Enhance Resolution` card and `Upscaling N×` note.
  - `lutty-cli ui screenshot --page picture` showing the Before/After split curtain overlay on the viewer.
  - `lutty-cli export run` parity check: pixel difference between viewer ROI enhanced frame and exported still crop at matching resolution has max channel delta ≤ 2/255 (dithering tolerance).

## Stages

1. **Stage 1 — Still upscale settings and standard scaling:** Implement `StillUpscaleSettings`, shared output sizing, and `UpscaleTileDriver` seam and blend tests. Verify Lanczos on macOS 14/15.
2. **Stage 2 — Upscaler backends (macOS 26 `VTSuperResolutionUpscaler`) & Export pipeline:** Split `GradeEngine` pre/post-upscale hooks, wire `ProductionExport.writeStill` and `ProductionExport.Plan` (including 120 MP budget & per-tile progress), add CLI support (`picture enhance`, `export plan/run/batch`).
3. **Stage 3 — Export, Picture, Batch UI, and Viewer Before/After split:** Add `EnhanceControlsView` to `ExportPanel` and `PicturePanel`, `EnhanceSplitOverlay` + debounced ROI preview in `Viewer.swift`, Batch shared controls in `BatchPanel`, and `\` shortcut in `Shortcuts.swift`.
4. **Stage 4 — History, Recipes, Automation, and Library persistence:** Persist `Grade.upscale` in `LibraryStore`, record in `EditHistory`, `AutomationWorkflow`, and `PortableEditRecipe`, and add full parity + performance tests.

## Risks and open questions

- **P3 / 16-bit output.** Enable the native scaler only for qualified format and colour-space pairs. Use Lanczos for an unqualified extended-range path.
- **`VTFrameProcessor` macOS 26 model download UX:** `VTSuperResolutionScalerConfiguration` manages its own Apple-hosted model download outside `ModelStore`. Surface its `configurationModelPercentageAvailable` progress through the same inline prompt and `BackgroundJobs` tray so users never see two different download UIs.
