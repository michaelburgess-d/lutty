# Smart Masks for Style Layers

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [34](34-brush-layers-adjustments-UI-NEXT.md), [98](98-help-and-tutorials-pass-UI-NEXT.md) as UX-212, 218. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Select subjects, people or clicked objects, including sky with a prompt as a mask on a Style Layer, refine the result with the existing brush and edge controls, and track the mask cleanly across video cuts. All segmentation and tracking run on-device using Apple Vision and Core ML (never uploading media, distinct from cloud AI Generation), sharing the `ModelStore`, analysis cache, Jobs tray, and Settings › Models defined in `Plans/00-ml-foundation-NEXT.md`. Preview and export render the same masks pixel-for-pixel.

**Status (5 December 2026):** Stages 1, 2, and 3 plus Plan 94 ImageIO camera mattes are implemented and verified headlessly on `ws2/a-ml-masks-depth`: Stage 1 (`SmartMask`, `SmartMaskEngine`, `SmartMaskResolver`, `SmartMatteRefinement`, SwiftUI mask controls & overlays), Stage 2 (`SAM2MatteProvider` via `ModelRuntime` and `AnalysisScheduler`, `SmartMaskOverlay` hover preview / `+` & `−` pins / box drag via `FrameTransformStack`, `MaskEdgeRefinement` guided-filter `Fine Edges` + brush-over-smart-mask compositing), Stage 3 (`MaskTrackStore` chunked LZ4 `.lmask` v1 packs in `AnalysisArtifactStore`, `SmartMaskTracker` streaming optical-flow propagation aligned through `TimelineTimeMap` & cut detection, `TimelineEditor` 4 pt coverage bar, cut-boundary banner `Re-track Here` / `Continue Without Mask`), Plan 94 `ImageIOMatteProvider` (`cameraHair`, `cameraSkin`, `cameraSky`, portrait matte preference with `"From camera"` badge), shortcuts (`⇧⌥M` / `⇧I`), context menus (`Duplicate Layer with Inverted Mask` and viewer actions), CLI (`mask set|click|track|clear|status|export`, `ui action mask-click`), Automation v11, Portable Recipe v5, and all `xhigh` milestone review hardening. Live GUI checks remain open in [OPEN_ISSUES](../OPEN_ISSUES.md#smart-masks-plan-10-stage-1).

## Experience

When opening a legacy inverse brush, present Brush with Invert selected. Preserve legacy .inverseBrush decoding. Keep automated source selection independent of brush refinement.

The Mask picker occupies one compact row in `StyleLayerControls`, with Whole, Subject, Person, Click and Brush in that order. Plan 11 inserts Depth immediately before Brush. Show the selected mode in the closed picker. Brush is also available under Refine Mask while a generated mask is selected. No coverage lane is added; draw tracking coverage as a thin band within the existing video strip.

### Where it lives and why
- **Styles › Style Adjustments › Style Layers** (`StyleLayerControls.swift`): Smart Masks extend the selected layer's existing `Mask` section rather than adding a new tab or mode. A user grading a photo or clip is already in Styles choosing a look for a layer; choosing what that look touches belongs right beneath `Style` and `Strength`.
- **Viewer overlay** (`StyleBrushCanvas.swift` / new `SmartMaskOverlay` mounted inside `previewCanvas` in `LuttyApp.swift`): Displays live hover-to-preview candidate highlights in `Click` mode, prompt pins (`+` / `−`) and box outlines, optional mask overlay tint (`Ruby`, `Outline`, `Alpha`), and brush strokes when refining.
- **Video timeline indicator** (`TimelineEditor.swift`): When the selected layer uses a tracked smart mask on a video clip, a thin 4 pt coverage bar renders along the top edge of the cut strip showing tracked segments (accent fill), untracked segments (dim dashed), and cut boundaries where re-tracking is needed. Clicking an untracked segment seeks there and offers `Track Segment`.
- **Context menu on the viewer** (when a Style Layer is selected in Styles): Quick actions `Mask Subject`, `Mask Person`, `Select Object…`, `Invert Mask`, and `Show Mask Overlay`.

### Primary workflow (first click to export)
1. User opens a photo or video in **Media**, switches to **Styles** (`⌘2`), and adds or selects a layer in **Style Layers** (for example, `Layer 2` with `Warm` or `Rich Contrast`).
2. In the layer's **Mask** row, the user sees a single compact Mask picker: `Whole`, `Subject`, `Person`, `Click`, `Brush`. (A `Depth` option joins this picker in `Plans/11-depth-effects-NEXT.md`.)
3. **One-click photo mask (`Subject` or `Person`)**:
   - Clicking `Subject` or `Person` runs Apple Vision immediately (0 MB download). Within ~150 ms on Apple silicon, the layer's style restricts to the detected mask and briefly flashes a subtle 400 ms cyan outline so the user confirms what was selected.
   - If `Person` detects 2–4 individuals (`VNGeneratePersonInstanceMaskRequest`), an inline chip strip (`All`, `Person 1`, `Person 2`, …) appears below the row; hovering a chip highlights that person on the viewer, clicking toggles them in or out.
4. **Click-to-select (`Click`)**:
   - On first use before the SAM 2.1 model is installed, an inline download card appears right under the mask row: `"Download Subject Masks model · <manifest size>"` with `Download` and `Use Quick Subject` buttons (no modal detour). Progress displays inline and in the Jobs tray (`BackgroundJobs`).
   - Once ready, Lutty computes the current frame's SAM 2.1 image embedding once (~120 ms on Apple silicon) and enters interactive selection mode in the viewer.
   - **Hovering the viewer** runs the lightweight prompt encoder + mask decoder (~15 ms) at the debounced pointer position (60 ms debounce) and draws a translucent cyan highlight + crisp 1.5 px border over whatever object a click would select.
   - **Click** commits a positive point (`+`, cyan pin). **Option-click** adds an exclude point (`−`, orange pin). **Click-drag** draws a bounding box prompt. Each edit commits through the undo transaction path.
5. **Refine & brush**:
   - Expanding **Refine Mask** exposes `Invert`, `Feather`, `Expand`, `Hair / Fine Edges` (guided filter matte refinement), and `Overlay` (`Off`, `Ruby`, `Outline`, `Alpha`).
   - Toggling **Refine with Brush** activates `StyleBrushCanvas` on top of the smart mask: painting adds to the mask, `Erase` subtracts from it, reusing existing `StyleBrushStroke` storage and `Undo Stroke`.
6. **Track through video**:
   - On video, generating any smart mask produces the mask for the current frame first so the user sees immediate feedback, then displays an inline bar: `Current frame only · [Track Segment] [Track Whole Clip]`.
   - Clicking `Track Segment` (default primary action) tracks forward and backward within the current `TimelineSegment` / visual shot, streaming progress in place and in the Jobs tray. Playback remains usable; tracked frames render live as they complete.
   - If a clip has a timeline cut or visual scene change (`TimelineEdits` split or histogram cut), tracking stops cleanly at the boundary instead of smearing the mask across the cut. Seeking past the cut shows an inline banner in the mask section: `Mask stops at cut 00:04.12 · [Re-track Here] [Continue Without Mask]`.
7. **Export**:
   - Switching to **Export** (`⌘5`) and exporting renders the exact cached per-frame masks (computing any uncached frames on demand before encoding), matching the viewer pixel-for-pixel at full export resolution.

### Secondary workflows
- **Batch**: In **Batch** (`⌘6`), applying a recipe or saved workflow containing a semantic smart mask (`Subject`, `Person`) automatically computes each target file's own Subject/Person mask on export (never copying pixel masks from another file). Recipes with `Click` prompts flag `"Click mask is specific to source framing"` in Batch compatibility preview and either skip the click mask or let the user map it to `Subject`.
- **Automation**: Recording a `Subject` or `Person` mask captures the semantic mode and refinement parameters (`invert`, `feather`, `expand`, `edgeRefinement`) in `AutomationStep`, so replaying `"Warm Subject"` on 20 portraits computes fresh masks for each portrait automatically.
- **CLI-driven**: Headless pipelines run `mask analyze`, `mask set`, and `edit recipe` to build multi-layer masked grades (e.g., warm subject + desaturated background) and render via `export run` or `export frame` with full JSON diagnostics.
- **Power user**: Hold `M` (or toggle via shortcut `toggleMaskOverlay`) to inspect the matte in `Ruby` (red rubylith) or `Alpha` (grayscale) while adjusting `Feather` and `Expand`; press `[` / `]` while brush-refining to resize brush; right-click a layer in **Style Layers** and choose `Duplicate Layer with Inverted Mask` to grade foreground and background with two complementary layers in one click.

### Exact controls, states, shortcuts, and mockups

```text
Style Layers                                            [+]
  [eye]  Layer 2 · Warm Subject                          [icon] [trash]
  [eye]  Layer 1 · Warm Subject                      [icon] [trash]
────────────────────────────────────────────────────────────────────
[ Layer 1 · Warm Subject                   ] [↑] [↓]
Style    [ Warm                                    ▾ ]
Strength [━━━━━━━━━━━━━━━●━━━━━━━━]  75%  [↺]
▸ Texture

Mask
│ Mask [ Whole ▾ ]                           │
  On-device · Ready · Tracked 00:00–00:04.12     [Overlay ▾]
  [ Track Whole Clip ]  [ Re-track ]             [ Invert ]

  ▼ Refine Mask
    Feather        [━━━━●━━━━━━━━━━━]   15%  [↺]
    Expand         [━━━━━━━━●━━━━━━━]   +4%  [↺]
    [✓] Fine Edges (hair & foliage)
    [ ] Refine with Brush

  (When Click is active — prompt points)
    3 points (+2 / −1) · Click to add, ⌥-click to exclude
    [ Undo Point ]  [ Clear Points ]

  (First-use download state for Click)
  ┌───────────────────────────────────────────────────┐
  │ Download Subject Masks model (SAM 2.1 Small)    │
  │ 94 MB · Apache-2.0 · Runs on this Mac             │
  │ [ Download ]                 [ Use Subject ]      │
  └───────────────────────────────────────────────────┘
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Accessibility name |
|---|---|---|---|---|
| Mask picker (`Whole`, `Subject`, `Person`, `Click`, `Brush`) | `StyleLayerControls` below `Texture` | `Whole` | `"Choose what this style layer affects. Smart masks run on this Mac."` | `"Mask source: <Mode>"` |
| Person instance chips (`All`, `Person 1`…) | Below the picker when `Person` finds ≥2 people | `All` | `"Include or exclude individual people detected in this frame."` | `"Mask person <N>"` |
| `Overlay` menu (`Off`, `Ruby`, `Outline`, `Alpha`) | Mask status row trailing | `Off` (`Outline` during Click) | `"Show the mask area over the preview."` | `"Mask overlay mode"` |
| `Invert` toggle button | Mask action row | `false` | `"Apply this layer outside the selected area."` | `"Invert mask"` |
| `Track Segment` / `Track Whole Clip` / `Re-track` | Mask action row (video only) | Hidden on stills | `"Track this mask across frames until the next cut."` | `"Track mask across video"` |
| `Feather` slider | `Refine Mask` disclosure | `0.0` (0%–100%) | `"Soften the transition at the mask edge."` | `"Mask feather"` |
| `Expand` slider | `Refine Mask` disclosure | `0.0` (−50% to +50%) | `"Grow or shrink the mask boundary."` | `"Expand or contract mask"` |
| `Fine Edges` toggle | `Refine Mask` disclosure | `true` for Subject/Person, `false` for Brush | `"Refine hair, fur, and foliage edges against the image."` | `"Refine fine mask edges"` |
| `Refine with Brush` toggle | `Refine Mask` disclosure | `false` | `"Paint to add or erase areas on top of the smart mask."` | `"Refine smart mask with brush"` |
| `Undo Point` / `Clear Points` | Below Refine Mask when `Click` active | Disabled when empty | `"Remove the last click or box prompt."` | `"Undo mask prompt"` / `"Clear mask prompts"` |

**States:**
- **Idle**: `Whole` selected; no ML work runs.
- **First-use download**: Inline download card on `Click`; shows numeric progress bar + Cancel button in place and in `BackgroundJobs`.
- **Analysing (still / current frame)**: Inline spinner + `"Finding subject…"` in status row; viewer remains interactive; previous mask (if any) stays visible until replaced.
- **Analysing (video tracking)**: Determinate progress bar (`"Tracking 42 / 240 frames"`) + Cancel button in mask status row and `BackgroundJobs`; tracked frames immediately show on the timeline coverage bar and viewer.
- **Ready**: `"On-device · Ready"` (still) or `"Tracked 00:00–00:08.00"` (video).
- **Stale**: Triggered if source file changes or timeline edits expose previously untracked frames; shows amber dot + `"Needs update"` + one-click `Re-track`.
- **Failed / Empty**: E.g., `"No person found in this frame"` — keeps layer intact (applies nothing rather than hiding the whole frame), suggests `Try Click Selection` or `Switch to Brush`, never leaves a dead end.

**Shortcuts (`Shortcuts.swift`, `.styles` scope):**
- `toggleMaskOverlay` — default `M` (toggles last non-off overlay mode vs `Off`; holding `Shift+M` peeks `Alpha`).
- `invertMask` — default `⇧I` (in `.styles` scope, no conflict with global `⇧⌘I` `importMedia`).
- `undoMaskPrompt` — reuses `.undoStroke` when `Click` is active and brush refinement is off.

### History, Automation, Batch, Export, Tutorials, and Settings
- **History (`EditHistory`)**: Mask source changes (`"Mask Subject on Layer 1"`), prompt additions (`"Add Mask Point"`), brush refinements (`"Refine Mask Brush"`), and refinement slider drags (coalesced with 650 ms window) record under `.styles` scope. Cached mask bitmaps live outside undo snapshots (keyed by content hash in the analysis cache), so undo/redo is instant and never duplicates megabytes of mask data.
- **Automation (`AutomationWorkflow`)**: `StyleLayerDecision`'s new `smartMask` config is added to `AutomationStep.styleFields`. Semantic masks (`subject`, `person`) replay cleanly across arbitrary media; `click` prompts serialize normalized points/boxes and warn during `automation preview` if applied to a different source.
- **Batch (`BatchPanel`)**: Compatible recipes/workflows with semantic masks run per-file mask inference inside the batch export worker before rendering frames, reporting progress in `BackgroundJobs`.
- **Export (`ProductionExport`)**: Preview and export invoke the same mask compositor. If a video layer has an untracked segment at export time, Export shows a warning in `ProductionExport.Plan.warnings` (`"Layer 1 smart mask will be tracked before encoding"`) and tracks automatically during export preparation.
- **Help Tutorials (`TutorialGuide`)**: Add a third tutorial tile `smartMasks` (`"Mask a Subject"`, symbol `"person.crop.rectangle"`, bundled `Pacific-Arena-Cove-Stereo.mp4` or `Sony-RX100V-Flower.ARW`) walking through adding a layer, clicking `Subject`, toggling `Overlay`, inverting onto a second layer, and exporting.
- **Settings › Models** lists **Subject Masks**, ID `sam2.1-small`, through plan 00.

### Latency targets & slow-machine behaviour
- Vision `Subject` / `Person` still mask: **< 150 ms** on M1–M4; **< 600 ms** on Intel Mac (CPU/GPU fallback).
- SAM 2.1 `ImageEncoder`: **< 220 ms** once per frame on M1–M4; interactive `PromptEncoder + MaskDecoder` hover/click: **< 25 ms**.
- Video tracking throughput: **≥ 15 fps** for Vision `Subject`/`Person`; **≥ 8 fps** for SAM 2.1 `Click` tracking on M1 Pro+ (using keyframe SAM + optical-flow propagation).
- On slow/Intel Macs (or clips > 60 s), show estimated tracking duration before long runs and default to `Track Segment` rather than auto-tracking an entire 10-minute clip.

## Model and platform

Resolve the model by the plan 00 manifest ID. Use `ModelActionButton` and `InlineModelDownloadPrompt` for install through `ModelStore` and obtain inference leases through `ModelRuntime`. Derive the display name and exact bytes from the active manifest. Headless analysis uses installed assets unless the caller explicitly opts into a download.

Apple published the three FP16 packages and links its Hugging Face conversion fork. Meta explicitly licenses the code and checkpoint under Apache-2.0. Verify the exact macOS 14 deployment spec and prompt tensors before release; if needed rebuild from the pinned Meta checkpoint with the linked exporter and a macOS 14 Core ML target. [Apple model and converter](https://huggingface.co/apple/coreml-sam2.1-small) · [Package tree](https://huggingface.co/apple/coreml-sam2.1-small/tree/main) · [Meta checkpoint](https://huggingface.co/facebook/sam2.1-hiera-small) · [Meta source](https://github.com/facebookresearch/sam2)

| Capability | Engine / Model | Primary Source | Licence | Size | Format & Conversion | Compute Units | Speed (Apple Silicon) | Min macOS | Fallback |
|---|---|---|---|---|---|---|---|---|---|
| **Subject** | Apple Vision `VNGenerateForegroundInstanceMaskRequest` | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vngenerateforegroundinstancemaskrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision | ANE / GPU (auto via `VNRequest` stage API) | ~30–80 ms / frame *(unverified exact M1–M4 timing; benchmark in Stage 1)* | macOS 14.0+ | N/A (deployment target is macOS 14+) |
| **Person (individual)** | Apple Vision `VNGeneratePersonInstanceMaskRequest` | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vngeneratepersoninstancemaskrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision (up to 4 instances) | ANE / GPU | ~35–90 ms / frame *(benchmark in Stage 1)* | macOS 14.0+ | Falls back to `VNGeneratePersonSegmentationRequest` when >4 people or single matte requested |
| **Person (all / fast video)** | Apple Vision `VNGeneratePersonSegmentationRequest` | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vngeneratepersonsegmentationrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision (`.accurate` stills / `.balanced` video) | ANE / GPU | ~15–40 ms / frame *(benchmark in Stage 1)* | macOS 12.0+ | `.fast` quality level on Intel / thermal throttle |
| **Click / Box selection** | Apple Core ML **SAM 2.1 Small** (`apple/coreml-sam2.1-small`) | [Hugging Face `apple/coreml-sam2.1-small`](https://huggingface.co/apple/coreml-sam2.1-small) · Upstream [Meta `facebookresearch/sam2`](https://github.com/facebookresearch/sam2) | **Apache-2.0** (verified in `facebookresearch/sam2` `LICENSE` & `facebook/sam2.1-hiera-small`) | **93.9 MB** total FP16 (`ImageEncoder` 81.3 MB + `PromptEncoder` 2.1 MB + `MaskDecoder` 10.2 MB in weight blobs; package metadata adds overhead) | Official Core ML `.mlpackage` FP16 (1024×1024 input, 256×256 low-res mask output) | `.all` (ANE + GPU) | ~120–200 ms encoder once/frame; ~15–25 ms prompt+decoder *(unverified exact macOS 14 M1/M3 timing; verify in Stage 2)* | macOS 14.0+ | Vision foreground instance click where it contains the prompt; otherwise Brush |
| **Video propagation & cut detection** | Apple Vision `VNGenerateOpticalFlowRequest` (Rev 2) + `VNTrackObjectRequest` (Rev 2) | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vngenerateopticalflowrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision | ANE / GPU | ~8–20 ms / frame | macOS 13.0+ (Rev 2) / macOS 11.0+ | Bounding-box IoU + frame-by-frame re-prompting |

**Verified SAM 2.1 video-memory limitation:**
- Apple's official `apple/coreml-sam2.1-small` release includes only the three image-segmentation submodels (`ImageEncoder`, `PromptEncoder`, `MaskDecoder`) and does **not** include SAM 2.1's `MemoryEncoder` or `MemoryAttention` modules (confirmed via `huggingface/sam2-studio` Issue #25).
- Therefore, Stage 3 implements **hybrid video propagation** for `Click` masks: sample 3–5 interior positive points + 2–4 exterior negative points + bounding box from frame $t$'s mask, warp points forward/backward via `VNGenerateOpticalFlowRequest` (with forward-backward consistency check to drop occluded points), and run SAM 2.1 on keyframes (every 3 frames or on large motion) with optical-flow mask warp + guided-filter edge snap on intermediate frames.

## Implementation

Keep generated mattes, depth maps, privacy tracks and tracker input in oriented, clean-aperture source coordinates. Warp generated masks, depth and privacy geometry with the same source-to-output transform as the picture, then crop. Viewer clicks invert that transform to create source prompts. Existing Brush and Inverse Brush strokes use the full source extent, as in the current brush canvas. Preserve that framing and legacy mask values. Add refinement strokes in source coordinates and project the finished matte with the picture. Changing crop, zoom or stabilisation invalidates derived render work while retaining source analysis.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs masks.foreground, masks.person and masks.click, the backend ID and version, and parameters covering oriented source PTS/range, prompts, Vision revision or SAM receipt, and refinement algorithm version. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Core types and files to add (`Sources/LuttyCore/`)
1. **`SmartMask.swift`**:
   - `public enum SmartMaskKind: String, Codable, CaseIterable, Sendable` — `subject`, `person`, `click` (and `depth` added in `Plans/11-depth-effects-NEXT.md`).
   - `public struct SmartMaskPrompt: Codable, Hashable, Sendable` — `id: UUID`, `kind: Kind` (`.point(x: Double, y: Double, positive: Bool)` | `.box(CGRect)`), `sourceTime: Double?` (source-timeline seconds for video keyframes; `nil` for stills), `segmentID: UUID?`.
   - `public struct SmartMaskRefinement: Codable, Equatable, Sendable` — `invert: Bool = false`, `feather: Double = 0` (`0...1`), `expand: Double = 0` (`-0.5...0.5`), `fineEdges: Bool = true`.
   - `public struct SmartMaskConfig: Codable, Equatable, Sendable` — `kind: SmartMaskKind`, `personInstances: [Int]?` (`nil` = all people; non-empty = selected 1-based instance indices), `prompts: [SmartMaskPrompt]`, `refinement: SmartMaskRefinement`, `trackedSegments: [UUID]` (video `TimelineSegment` IDs tracked), `modelVersion: String?`.
   - `public enum MaskOverlayMode: String, Codable, CaseIterable, Sendable` — `off`, `ruby`, `outline`, `alpha`.
2. **`SmartMaskEngine.swift`**:
   - Actor `SmartMaskEngine` coordinating Vision requests (`VNGenerateForegroundInstanceMaskRequest`, `VNGeneratePersonInstanceMaskRequest`, `VNGeneratePersonSegmentationRequest`), and SAM 2.1 Core ML (`ImageEncoder` embedding LRU cache of 4 frames + `PromptEncoder` + `MaskDecoder`).
   - All Vision calls use `VNImageRequestHandler` on macOS 14+ (not macOS 15-only Swift struct APIs) and configure compute devices via `VNRequest.setComputeDevice(_:for:)` rather than deprecated `usesCPUOnly`.
   - Input normalization: for S-Log3 clips (`grade.input.isLog`), feeds a neutral-rendered Rec.709 preview frame (`renderScene` with `LogRendering.neutral`, no creative style) into Vision/Core ML so segmentation never sees flat log contrast.
3. **`MaskEdgeRefinement.swift`**:
   - Fast Metal/Core Image **Guided Filter** (`CIKernel` / separable box-filter implementation using source luminance as guide image, radius 4–8 px at working resolution, $\epsilon = 10^{-3}$) to sharpen coarse 256×256 (SAM) mattes onto fine hair, branches, and horizon lines.
   - Morphological `Expand / Contract` via `CIMorphologyMaximum` / `CIMorphologyMinimum` (radius scaled to working resolution) and `Feather` via `CIGaussianBlur` clamped to extent.
4. **`MaskTrackStore.swift`**:
   - Integrates with the shared analysis cache from `Plans/00-ml-foundation-NEXT.md`.
   - Still mask storage: single 8-bit grayscale (`L8`) PNG/LZ4 blob at max 1024 px long edge, keyed by `(sourceIdentity, modelID, modelVersion, maskParamsHash)`.
   - Video mask pack (`.lmask`): chunked indexed file storing per-frame `L8` masks (max 1024 px long edge, LZ4-compressed via Apple `Compression` framework) indexed by rational frame timestamp (`CMTimeValue` + `CMTimeScale`) and `shotID`.
   - **Memory budget**:
     - Raw 1024×576 `L8` frame = ~590 KB; LZ4 compressed ≈ 35–80 KB.
     - 60 s @ 30 fps (1,800 frames) ≈ 63–144 MB on disk (bounded by the analysis cache LRU budget in `Plans/00-ml-foundation-NEXT.md`).
     - In-memory LRU ring cache in `MaskTrackStore`: max **32 decoded `CGImage`/`MTLTexture` frames (~19 MB RAM)** per active clip; hard cap **64 MB RAM** across all active smart-mask layers.
5. **`SmartMaskTracker.swift`**:
   - Runs off the main actor, cancellable via `Task.checkCancellation()`, reporting frame progress to `BackgroundJobs`.
   - Shot/cut detector: combines explicit `TimelineEdits` section boundaries with visual cut detection (downsampled 64×36 RGB histogram L1 distance > 0.45 and mean absolute luma jump > 0.25) so a single un-split clip with camera cuts still triggers clean stop-at-cut behavior.
   - Per-mode video strategy:
     - `Subject`, `Person`: direct per-frame Vision inference + lightweight temporal EMA smoothing (0.25 blend with flow-warped previous frame on low-motion pixels to eliminate edge chatter).
     - `Click`: SAM 2.1 at prompt keyframe → bidirectional propagation using `VNGenerateOpticalFlowRequest` (Rev 2) to warp interior positive/negative sample points and bounding box → SAM 2.1 re-prompt on keyframes (every 3 frames or whenever IoU between flow-warped mask and previous mask < 0.88), optical-flow warp + guided filter in between. If optical-flow confidence collapses (< 20% valid points), stops and marks a cut/occlusion boundary.

### Files to change (existing types and functions)
- **`Sources/LuttyCore/StyleLayers.swift`**:
  - Add `case smart` to `StyleMaskMode` (keeping `whole`, `brush`, `inverseBrush` untouched for full backwards compatibility).
  - Add `public var smartMask: SmartMaskConfig? = nil` to `StyleLayerDecision` (optional so existing persisted JSON decodes without migration).
  - Update `GradeEngine.applyStyleLayers(_:layers:at:cropBounds:resolve:)` to accept an optional `maskResolver: ((StyleLayerDecision, CGRect, Double?) -> CIImage?)? = nil` parameter (source-compatible default `nil`).
  - Compositing order for a `.smart` layer:
    1. Fetch raw soft matte from `maskResolver` (cached still matte or nearest-timestamp video frame matte at `sourceTime`).
    2. Apply `SmartMaskRefinement` (`fineEdges` guided filter → `expand` → `feather` → `invert`).
    3. Replay brush strokes in authoring order over the smart matte. With coverage c and current value m, paint gives m + c × (1 − m) and erase gives m × (1 − c). Undo restores the matte before the last stroke.
    4. Blend via existing `CIBlendWithMask`.
- **`Sources/LuttyCore/Grade.swift`**:
  - Add optional `maskContext: SmartMaskContext? = nil` (non-Codable runtime handle holding cache lookups, ignored by `Equatable` history comparisons or tracked via revision counter) or pass through `GradeEngine.render(_:with:at:includeText:maskProvider:)`.
- **`Sources/LuttyCore/ProductionExport.swift`**, **`VideoExport.swift`**, **`StillExport.swift`**:
  - Before encoding frames, ensure all enabled `.smart` layers have populated masks for the export's frame range (running `SmartMaskEngine` / `SmartMaskTracker` with `ProductionExport.Progress` updates).
  - Pass the `SmartMaskContext` into `engine.render` inside `ExportVideoSource.append(...)` and `ProductionExport.renderPreview(...)` so still export, video export, and viewer preview execute identical Core Image graphs.
- **`Sources/LuttyCore/EditHistory.swift`**:
  - No schema break: `Field.styles` already compares `[StyleLayerDecision]`, which includes `smartMask`. Enhance `EditHistoryChange.inferredLabel` to return specific labels like `"Mask Subject"`, `"Edit Smart Mask"`, `"Refine Mask"`.
- **`Sources/LuttyCore/AutomationWorkflow.swift`** & **`PortableEditRecipe.swift`**:
  - Add `.init("smartMask", \.smartMask)` to `AutomationStep.styleFields`.
  - Validate `SmartMaskRefinement` bounds (`feather` in `0...1`, `expand` in `-0.5...0.5`, prompt count ≤ 64).
  - `PortableEditRecipe` already stores `[StyleLayerDecision]`; when saving a portable recipe, strip video-specific `trackedSegments` and keep semantic mask config (`subject`, `person`, refinement).
- **`Sources/LuttyCore/Shortcuts.swift`**:
  - Add `toggleMaskOverlay` (`M`), `invertMask` (`⇧I`) to `ShortcutAction` under `.styles` group/scope.
- **`Sources/LuttyApp/StyleLayerControls.swift`**, **`StyleBrushCanvas.swift`**, **`Viewer.swift`**, **`LuttyApp.swift`**, **`LibraryStore.swift`**, **`TimelineEditor.swift`**:
  - `LibrarySnapshot.Edit` already persists `styleLayers: [StyleLayerDecision]?` — adding `smartMask` automatically persists in SQLite (`library.sqlite`).
  - `Viewer.Renderer.RenderKey` adds `maskOverlay: MaskOverlayMode` and `maskRevision: UInt64` (plus hover preview mask ID) so overlay toggles and completed tracking frames trigger redraws without rebuilding unrelated state.
  - `ViewerRenderFrame.image(using:)` optionally composites the `MaskOverlayMode` visualization (`Ruby` 45% red tint outside or inside selection, `Outline` Sobel edge stroke, `Alpha` grayscale matte) in preview only (never in export).
  - `LuttyApp.swift` (`previewCanvas`) mounts `SmartMaskOverlay` alongside `StyleBrushCanvas` when the selected layer is in `Click` mode and brush refinement is off.

## CLI contract

Consistent with `CLI.md` (`version: 1`, `ok`, `result` / `error`, exit codes `0`/`1`/`2`/`3`):

```sh
# Analyze / generate a smart mask on a layer (stills or video current frame)
lutty-cli --workspace "$session" mask set --layer 0 --kind subject|person|click \
  [--person 1,2] [--point 0.52,0.48,+] [--point 0.10,0.80,-] [--box 0.2,0.2,0.6,0.7] \
  [--invert] [--feather 0.15] [--expand 0.04] [--fine-edges on|off] [--time 1.2]

# Track a video layer mask across the current segment or entire clip
lutty-cli --workspace "$session" mask track --layer 0 [--scope segment|clip] [--time 1.2]

# Inspect mask status, tracked ranges, detected cuts, and cache usage
lutty-cli --workspace "$session" mask status --layer 0

# Render a grayscale mask matte PNG for inspection or external verification
lutty-cli --workspace "$session" mask export --layer 0 "$scratch/matte.png" [--time 1.2]

# Clear smart mask back to whole frame
lutty-cli --workspace "$session" mask clear --layer 0
```

`edit recipe` JSON extension (inside `styleLayers[]`):
```json
{
  "styleLayers": [
    {
      "name": "Warm Subject",
      "styleKey": "warm",
      "strength": 0.75,
      "mask": "smart",
      "smartMask": {
        "kind": "subject",
        "refinement": { "invert": false, "feather": 0.1, "expand": 0.02, "fineEdges": true }
      }
    }
  ]
}
```

Example `mask track` JSON result:
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "layerIndex": 0,
    "kind": "subject",
    "model": "apple.vision.foreground-instance-mask",
    "framesTracked": 240,
    "cutsDetected": [4.12],
    "coverage": [{ "start": 0.0, "end": 8.008 }],
    "cacheBytes": 12480320,
    "elapsedMilliseconds": 4120
  }
}
```

`ui action` additions: `mask-select` (`{"kind":"subject"}`), `mask-click` (`{"x":0.5,"y":0.5,"positive":true}`), `mask-overlay` (`{"mode":"ruby"}`).

## Verification

- **Unit tests (`Tests/LuttyCoreTests/SmartMaskTests.swift`)**:
  - Codable round-trip of `StyleLayerDecision` with and without `smartMask` (verifies backward compatibility with legacy workspace/recipe JSON).
  - Refinement pipeline math: `invert` flips `0 ↔ 1` within `±1/255`; `expand > 0` strictly increases mask area, `expand < 0` strictly decreases area; `feather > 0` produces smooth intermediate alphas `(0, 1)` along edges.
  - Brush add/subtract compositing over a smart matte preserves untouched matte pixels within `±1/255`. Erase then repaint an interior pixel, reverse the order, and check the two different results and single-stroke Undo.
  - `MaskTrackStore` LZ4 round-trip exactness (byte-identical `L8` frame decode), LRU eviction keeps RAM ≤ 64 MB under a 1,000-frame synthetic stream.
  - Visual cut detector triggers on synthetic hard cut (frame switch between two distinct scenes) and does not false-trigger on smooth panning in `Samples/Extra/Lavender-Rec709.mp4`.
  - `EditHistory` undo/redo, `AutomationWorkflow` capture/replay, and `PortableEditRecipe` round-trip.
- **Bundled sample fixtures & numeric acceptance thresholds**:
  - `Samples/Extra/Sony-RX100V-Flower.ARW`: `Subject` mask covers the flower/pot region (foreground area 12%–65% of frame, non-empty, mean center-region alpha > 0.7).
  - `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4`: prompt the sky with Click and refine the horizon with Brush; check same-frame matte parity in preview and export.
  - `Samples/Extra/Lavender-SLog3-Cine-Derived.mp4`: verifies log-normalized input feeds Vision cleanly and preview-vs-export rendered PNGs match with PSNR ≥ 48 dB (accounting only for 8-bit dither/codec quantization when comparing still vs MP4 frame).
  - `Samples/Media/Sony-a7IV.ARW`: SAM 2.1 `Click` prompt test (gated behind model presence in `ModelStore` or mock provider in CI) produces non-empty mask containing the clicked coordinate (`alpha(x, y) ≥ 0.8`).
- **Performance measurements**:
  - Benchmark test recording median/p95 latency on Apple silicon for Vision Subject (< 150 ms), SAM 2.1 prompt decode (< 25 ms), and viewer draw time staying < 8 ms/frame while playing a tracked 720p clip.
- **UI & tutorial checks**:
  - `lutty-cli ui screenshot --page looks --file Samples/Extra/Sony-RX100V-Flower.ARW` verifying the compact Mask picker fits within the ~378 pt inspector without horizontal truncation or wrapping bugs.
  - `lutty-cli tutorial verify smartMasks events.json` passing all steps.

## Stages

1. **Stage 1 — Core mask model, Vision `Subject`/`Person`, on stills**: Add `SmartMask.swift`, `SmartMaskEngine.swift` (Vision), `MaskEdgeRefinement.swift`, `StyleLayers.swift` integration, `StyleLayerControls.swift` Mask picker, overlay display, `EditHistory`, and still export parity.
2. **Stage 2 — SAM 2.1 `Click`/box selection & hover preview**: Integrate `apple/coreml-sam2.1-small` via `ModelStore` (inline download UI + Jobs tray), `SmartMaskOverlay` hover highlight + `+`/`−` pins + box drag, brush refinement on top of smart masks.
3. **Stage 3 — Video tracking, cut detection, and `MaskTrackStore`**: Per-frame LZ4 cache with 64 MB RAM ring cap, Vision video tracking, SAM 2.1 optical-flow hybrid propagation, `TimelineEditor` coverage bar, cut-boundary re-track prompt, and `VideoExport` parity.
4. **Stage 4 — Automation, Batch, Recipes, CLI, and Tutorial**: `AutomationWorkflow` + `PortableEditRecipe` + Batch per-file semantic masking, `lutty-cli mask` commands, `ui action` coverage, `smartMasks` Help tutorial.

## Risks and open questions

**Automatic Sky is deferred.** Twistlabs is a community converter whose MIT card names the original U²-Net-small ncnn model. The original author released a roughly 2 MB demo and documents building and cloud errors. The exact training set and its terms, reproducible conversion provenance, and the 2.5 MB Core ML package’s macOS 14 compatibility are unverified. The larger ONNX/Core ML community ports share the provenance question. Revisit one automatic model only if the owner wants one and the weight lineage and sky-negative accuracy pass. Use Click with SAM or Brush for sky in the initial release. [Twistlabs model card](https://huggingface.co/twistlabs/fotometis-sky) · [Original author’s demo and licence](https://github.com/xiongzhu666/Sky-Segmentation-and-Post-processing) · [Full-size ONNX](https://huggingface.co/JianyuanWang/skyseg) · [Community Core ML port](https://huggingface.co/melmass/skyseg-coreml)

- **SAM 2.1 video memory modules**: Apple's official Core ML conversion omits `MemoryEncoder` and `MemoryAttention`; community conversions have reported ANE fallback slowdowns. Stage 3's Vision optical-flow + keyframe SAM 2.1 re-prompting de-risks shipping video click-tracking without waiting on custom memory-attention conversion, though fast occlusions/re-entries are weaker until Stage 5 lands.
- **Vision `VNGeneratePersonInstanceMaskRequest` 4-person limit**: In crowd scenes (> 4 people), the API caps individual instances at 4; the UI must cleanly fall back to `VNGeneratePersonSegmentationRequest` (`All People`) and explain why individual chips are unavailable when > 4 people are detected.
- **Interaction with `Crop`**: Masks are computed and stored in full uncropped source coordinates (matching `StyleBrushStroke`). When `Click` selection or `Refine with Brush` is active, `Viewer.Renderer` should keep the same uncropped fit behavior (`workspace.brushEditing` in `Viewer.swift`) or transform pointer coordinates cleanly through the active crop rectangle — decide whether `Click` follows `brushEditing` (uncropped view) or stays cropped (recommended: stay cropped so the user clicks what they see, mapping pointer coords through `grade.cropBounds` into full-frame normalized coords).

## Related additions (4 December 2026)

- [Plan 94](94-macos-platform-apis-NEXT.md) adds masks carried inside iPhone photos (person, hair, skin, sky) as ready-made choices in the Mask picker, used before any model runs.
