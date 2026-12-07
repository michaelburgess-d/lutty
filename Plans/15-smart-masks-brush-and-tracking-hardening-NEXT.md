# Smart Masks, Brush & Motion Tracking Hardening (Three-Expert Audit)

> **Status (`-NEXT`, 7 Dec 2026):** **Implemented & verified headlessly across all 6 workstreams (A–F)** consolidating the three `gemini-4-neon-xhigh` expert audits (UX/HCI, Object Detection/CV, and Video Editor/Colorist) of Lutty's Smart Masks + Brush + Styling feature (`Plans/10-smart-masks-NEXT.md`, `Plans/33-style-controls-brushes-and-media-tray-NEXT.md`, `Plans/34-brush-layers-adjustments-UI-NEXT.md`, and `IDEAS.md`). Live GUI & real-footage checks remain open in `OPEN_ISSUES.md`.

## Goals

Fix every critical, major, and high-value polish defect across Smart Masks (`Subject`, `Person`, `Click`/`Object`, `Depth`, camera mattes), Style & Adjustment Brushes, `Refine with Brush`, video tracking, and export/portability—and ship the unified **Tracking Brush** (native-res ROI affine brush tracking) + **Smart Brush** (paint-to-snap ROI-cropped SAM 2.1) workflow from `IDEAS.md` without fragmenting the `Mask` picker.

## Workstreams & Strict File Ownership

All six workstreams own **disjoint files**. During parallel implementation, subagents are **edit-only** (no `swift build`, no `swift test`, no git changes, no doc edits); the coordinator builds once (`LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`), resolves any cross-workstream glue, runs focused tests, and updates docs.

---

### Workstream A — Core Detection, SAM 2.1, Video Tracking & `.lmask` Store
**Owned files:**
- `Sources/LuttyCore/SAM2MatteProvider.swift`
- `Sources/LuttyCore/SmartMaskEngine.swift`
- `Sources/LuttyCore/SmartMaskResolver.swift`
- `Sources/LuttyCore/MaskTrackStore.swift`
- `Sources/LuttyCore/SmartMaskTracker.swift`
- `Sources/LuttyCore/VisionSkinMasker.swift`
- `Sources/LuttyCore/ML/ModelRuntime.swift`
- `Tests/LuttyCoreTests/SmartMaskTrackingTests.swift`

**Checklist:**
- [x] **A1 (SAM 2.1 hover decode & embedding preservation):** Add `SAM2MatteProvider.cachedEncoding(forKey:)` and check it in `SmartMaskResolver.previewClickMatte` *before* decoding full-res RAW/video media; keep a small 2–4 frame `analysisInput` `CGImage` LRU; write completed `SAM2EncodedImage` into `embeddingLRU` inside the encode task completion even when a hover waiter cancels; avoid cancelling an in-flight same-frame encode; unify `imageCacheKey` format between `SmartMaskResolver` and `SmartMaskTracker`; route Vision `.subject`/`.person` and SAM `ImageEncoder` misses through `AnalysisScheduler`.
- [x] **A2 (SAM 2.1 Float32 logit upscaling & emptiness):** Bilinearly upsample `256×256` Float32 logits (`vImageScale_PlanarF`, `kvImageNoFlags`) to target resolution *before* applying sigmoid + soft deadzone clamping (`logit < -3.5 → 0`, `> +3.5 → 255`); fix `scores` 1D vs 2D indexing (`SAM2MatteProvider.swift:303`); update `SmartMatteResult.measure` foreground support check (`maxVal >= 128` or positive logit peak) so empty SAM masks accurately report `isEmpty == true`.
- [x] **A3 (Click video tracker overhaul):** Full-res tight bbox + interior positive point sampling (remove 18 px grid skip that drops <36 px objects like bees); robust foreground motion estimation (median/affine fit of interior surviving flow—never warp AABB corners or exterior negative points with background flow, regenerate negative points outside predicted frame-$t$ mask); guard against negative-only SAM re-prompts (require ≥1 positive point or valid predicted box); replace unwarped `maskIoU` with warp consistency/area-change ratio; add 5–10 frame occlusion grace window; support per-keyframe `(sourceTime, segmentID)` prompts and `scope == .clip`; include quantized `sourceTimeMilliseconds` in `TrackCacheParameters` for `.click`; apply light flow-gated temporal EMA on Click keyframes.
- [x] **A4 (Cut detector, Person ID persistence & VFR safety):** Replace `histogramL1 > 0.45 && lumaJump > 0.25` with spatial block color/histogram change (`OR` logic catching same-luminance cuts) + 1-frame flash suppression; isolate `VNGeneratePersonInstanceMaskRequest` in its own `do/catch` so >4-person errors never abort `VNGeneratePersonSegmentationRequest`; add `includeInstanceCount: Bool` and `.balanced` video quality; add greedy/Hungarian IoU matching against backward-warped previous mask when tracking `Person` subsets so `Person 1` stays locked across crossings; fix backward chunk `maxFrames: 64` VFR truncation; downscale to `analysisLongEdge` before `renderScene` and fuse `warpMask` + `temporalEMA`.
- [x] **A5 (`.lmask` cache poisoning, VFR tolerance, streaming save & memory pressure):** Include immutable pack content hash + rational PTS (`"\(key)@\(contentDigest)#\(ptsValue)/\(ptsScale)"`) in `MaskTrackHandle.frameWithTag` (eliminating index-shift cache poisoning on merge/re-track); compute VFR lookup tolerance from local bracketing intervals in the same `shotIndex`; stream `.lmask` chunks to staged `FileHandle` to avoid 2× RAM spikes; add memory-pressure callback registration on `ModelRuntime` and subscribe `SAM2MatteProvider.embeddingLRU` and `MaskTrackFrameCache`; rotate `VisionSkinMasker` forehead polygon by `face.roll`.
- [x] **A6 (Tests):** Add unit tests in `SmartMaskTrackingTests.swift` covering non-rectangular/small-object Click tracking, negative-only guard, `.lmask` merge cache invalidation, logit-space upsampling/emptiness, same-luminance cut + 1-frame flash, Person ID swap association, VFR backward chunking, and hover embedding reuse.

---

### Workstream B — Core Matte Math, GPU `Fine Edges`, Compositing, Polarity & Tracking Brush Engine
**Owned files:**
- `Sources/LuttyCore/SmartMask.swift`
- `Sources/LuttyCore/SmartMatteRefinement.swift`
- `Sources/LuttyCore/MaskEdgeRefinement.swift`
- `Sources/LuttyCore/StyleLayers.swift`
- `Sources/LuttyCore/Grade.swift`
- `Sources/LuttyCore/StyleTexture.swift`
- `Sources/LuttyCore/BrushMotionTracker.swift` *(new)*
- `Tests/LuttyCoreTests/SmartMaskTests.swift`
- `Tests/LuttyCoreTests/PictureLayerTests.swift`

**Checklist:**
- [x] **B1 (Exact `sourceTime`, uncovered-vs-empty & matte finishing controls):** Update `SmartMatte.resolvedImage(atEditedTime:sourceTime:timeline:)` (keeping backwards-compatible overload defaulting `sourceTime: CMTime? = nil`) to prefer exact decoded `sourceTime`; return `.none` for uncovered tracked segments/gaps without compositing static `layer.strokes`; add backward-compatible `cleanBlack: Double = 0`, `cleanWhite: Double = 0`, `temporalSmoothing: Double = 0`, `cutFadeFrames: Int = 0` to `SmartMaskRefinement` and optional `excludedSegments: [UUID] = []` on `SmartMaskConfig`; prune superseded identities in `SmartMatteSet`.
- [x] **B2 (Pre-invert brush compositing, HDR blend & paired parallel inversion):** Reorder mask pipeline to `Expand/Contract → Fine Edges → Clean Black/White → Feather → Brush Strokes → Invert` so `Duplicate Layer with Inverted Mask` is mathematically complementary (`Mask1 + Mask2 == 1`); upgrade `compositeBrushStrokes` to 16-bit grayscale output; extract shared `SmartMaskEvaluator` helper for render + CLI parity; replace `CIBlendWithMask` at `StyleLayers.swift:327` with `Self.maskedBlendKernel`; add paired parallel blending for adjacent complementary inverted smart-mask layers (`m * L1(I0) + (1-m) * L2(I0)`) to eliminate feathered seam fringing; memoize `coverage` per layer within a single `renderPicture` pass.
- [x] **B3 (GPU `Fine Edges`, circular morphology & consistent guide):** Replace square ($L_\infty$) `vImageMax/Min_Planar8` in `SmartMatteRefinement` with circular Euclidean Distance Transform (EDT) / circular morphology; implement GPU-native RGB guided filter (`MPSImageGuidedFilter` via `CIImageProcessorKernel`, falling back cleanly to 3-channel CPU guided filter only if Metal unavailable) with resolution-invariant radius proportional to `shortEdge`; pass consistent tone-mapped/neutral guide + exact `sourceTime` to both `applyStyleLayers` and `sceneBloom` (`StyleTexture.swift:303-305`); fix `Grade.swift:687-688` so `case .none:` passes an explicit zero (`black`) mask to `SmartMaskOverlayRenderer.apply` when `targetLayer.mask != .whole`.
- [x] **B4 (Motion-Tracked Brush & ROI-Cropped Smart Brush engine):** Add `BrushTrackKeyframe`, `BrushMotionTrack` (`sourceTime`, similarity/affine `(tx, ty, scale, rotation)`, `confidence`, `visible`), and optional backward-compatible fields on `StyleBrushStroke` (`sourceTime: Double?`, `segmentID: UUID?`) and `StyleLayerDecision` (`brushTrack: BrushMotionTrack?`); transform stroked polylines + scaled radius by `W(sourceTime)` in `StyleLayers.swift` (keeping 16-bit lossless resolution-independent rendering); implement `BrushMotionTracker.swift` (0 MB native-res ROI Kalman + `VNTrackObjectRequest` + pyramidal KLT/NCC template tracker producing `BrushMotionTrack`, plus `SmartBrushPromptExtractor` converting rough `+`/`−` scribbles into interior SAM 2.1 points + padded native-res ROI crop rect for small objects like bees).
- [x] **B5 (Tests):** Add unit tests in `SmartMaskTests.swift` and `PictureLayerTests.swift` covering pre-invert duplicate complementarity, cut-boundary stroke suppression, HDR `maskedBlendKernel` parity, empty-mask Ruby/Alpha overlay, circular morphology, GPU guided filter parity, and `BrushMotionTracker` + `SmartBrushPromptExtractor`.

---

### Workstream C — Export, Portability, Recipes, Shortcuts, NLE Badges & CLI Parity
**Owned files:**
- `Sources/LuttyCore/ProductionExport.swift`
- `Sources/LuttyCore/StillExport.swift`
- `Sources/LuttyCore/PortableEditRecipe.swift`
- `Sources/LuttyCore/EditHistory.swift`
- `Sources/LuttyCore/Shortcuts.swift`
- `Sources/LuttyCore/StyleStackEditing.swift`
- `Sources/LuttyCore/Timeline/SingleClipNLEAdapter.swift`
- `Sources/LuttyCLI/MaskCommands.swift`
- `Sources/LuttyCLI/StyleLayerCommands.swift`
- `Sources/LuttyApp/ExportPanel.swift`
- `Sources/LuttyApp/BatchPanel.swift`
- `Sources/LuttyApp/WorkspaceEditing.swift`
- `Tests/LuttyCoreTests/MaskPortabilityAndExportTests.swift` *(new)*

**Checklist:**
- [x] **C1 (Video/Batch/Still Export auto-track & progress):** Default `ProductionExport.Configuration.autoTrackMasks = true` for video export; wire `resolver.track(..., onProgress:)` and `depthResolver.analyze` progress into `ProductionExport.Progress`; re-resolve untracked semantic smart masks (`Subject`, `Person`, `Background`) at `posterSourceSeconds` in `ProductionExport.swift:1019-1034`; respect `config.excludedSegments` during auto-track; fix `StillExport.swift:283` (`layer.hasActiveContent`); expose `"Auto-track smart masks on export"` toggle in `ExportPanel` and `BatchPanel`.
- [x] **C2 (Copy/Paste, Recipes & Apply-to-Media portability):** In `PortableEditRecipe.swift:337-341`, omit static `.brush`/`.inverseBrush` layers when `copyingEdits == true` (never silently converting local brushes into `.whole` full-frame grades!) and strip clip-specific `sourceTime`, `trackedSegments`, `instances`, `brushTrack`, and refinement strokes consistently; route `Workspace.applyStyle(to:)` (`WorkspaceEditing.swift:270-294`) through portable sanitization so `"Apply to Selected/Filtered/Folder"` never copies stale clip timestamps/tracks/strokes.
- [x] **C3 (History labels, shortcuts, audition parity & NLE badges):** Add explicit `EditHistory` labels for brush strokes (`"Brush Stroke"`, `"Refine Mask Brush"`, `"Remove Last Stroke"`); assign non-conflicting default key for `.toggleBrush` (e.g., `K` in `.styles` scope, avoiding `.split` `B` in `.video`); fix `StyleStackEditing.audition` hover parity for brush/smart-mask layers; in `SingleClipNLEAdapter.swift`, fold mask icon/state directly into each layer's timeline badge instead of emitting anonymous duplicate `"Brush"` chips, dim unpainted 0-stroke `.brush` layers, and include filled `.inverseBrush` layers.
- [x] **C4 (CLI parity):** Align `MaskCommands.swift` with `SmartMaskEvaluator` empty-frame/invert parity; add `mask duplicate-inverted`, `mask track --force`, `mask track-brush`, and `--mask smart:<kind>` on `style layers add-adjustment` in `StyleLayerCommands.swift`.
- [x] **C5 (Tests):** Add `MaskPortabilityAndExportTests.swift` covering Copy/Paste brush omission, Apply-to-Media sanitization, `autoTrackMasks` default, poster-frame smart-mask re-resolution, and NLE badge deduplication.

---

### Workstream D — Viewer Direct Manipulation, Zoom/Pan Unlock & Interactive Timeline Coverage
**Owned files:**
- `Sources/LuttyApp/SmartMaskOverlay.swift`
- `Sources/LuttyApp/DepthFocusOverlay.swift`
- `Sources/LuttyApp/StyleBrushCanvas.swift`
- `Sources/LuttyApp/WorkspaceStage.swift`
- `Sources/LuttyApp/Viewer.swift`
- `Sources/LuttyApp/TimelineEditor.swift`
- `Sources/LuttyApp/WorkspaceTray.swift`

**Checklist:**
- [x] **D1 (Stabilised overlay tracking & `SmartMaskOverlay` direct manipulation):** Observe `workspace.stabilisationSession` (`solutionRevision`) and `workspace.viewerRedraw` in both `SmartMaskOverlay` and `DepthFocusOverlay`; gate `SmartMaskOverlay` interaction on an explicit `Click` edit session (`workspace.clickMaskEditing`) with `Edit Selection / Done` lifecycle; support direct pin manipulation (12 pt hit-test, drag-to-reposition as one undo step, right-click/Delete single pin or toggle `+`/`−`), live `⌥` modifier tracking (`+` cyan vs `−` orange cursor & exclude hover preview), and **Smart Brush** scribble input mode (`workspace.clickInputMode == .smartBrush`, drawing a live `+`/`−` stroke trail and calling `workspace.commitSmartBrushStroke(...)` on mouse-up); fix `viewportRectToPromptBox` edge/grid sampling under rotation/perspective; dim/hide pins when playhead != prompt `sourceTime`.
- [x] **D2 (Unlock zoom/pan & crop continuity during brushing):** Remove `|| workspace.brushEditing` from `Viewer.swift:730, 825, 924` (and zoom/pan overrides) so brushing stays zoomed/cropped without jumping on `Done` or teleporting from `Click → Refine with Brush`; pass `viewportMapping: { workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale) }` into `StyleBrushCanvas` from `WorkspaceStage.swift` and project pointer coordinates & brush footprints through live `FrameTransformStack`; support Spacebar-drag pan + pinch/`⌘`-scroll zoom while painting; enforce universal polarity (`Paint` = cyan/reveals, `Erase` = orange/hides even on `.inverseBrush`).
- [x] **D3 (Interactive timeline coverage bar):** Remove `.allowsHitTesting(false)` from `SmartMaskTimelineCoverageBar` in `TimelineEditor.swift` / `WorkspaceTray.swift`; use a 6–8 pt hit band over the 4 pt visual strip with hover tooltip (`"<Layer Name> · Tracked N%"`), click on untracked dashed span to seek + prompt `Track Segment`, and click on amber cut tick to jump to the cut.

---

### Workstream E — Styles Inspector UX, Modal Unlock, Download Card & Mask Controls
**Owned files:**
- `Sources/LuttyApp/StyleBrushToolBlock.swift`
- `Sources/LuttyApp/StyleLayerMaskRow.swift`
- `Sources/LuttyApp/ML/ModelDownloadViews.swift`
- `Sources/LuttyApp/StyleLayerControls.swift`
- `Sources/LuttyApp/StylesPanel.swift`
- `Sources/LuttyApp/StyleTile.swift`
- `Sources/LuttyApp/StyleContextMenus.swift`
- `Sources/LuttyApp/PictureAdjustmentControls.swift`

**Checklist:**
- [x] **E1 (Eliminate modal disclosure lock-in — `IDEAS.md:7`):** Remove `revealed: brush.enabled, locked: brush.enabled` from `LuttyDisclosure("Mask", ...)` in `StyleBrushToolBlock.swift:321-322` and `revealed: brushBinding.wrappedValue` from `Refine Mask` in `StyleLayerMaskRow.swift:900-901` so disclosures always collapse freely while painting.
- [x] **E2 (Universal brush polarity, empty-brush guidance & video `Track Brush` UI):** Map UI `Paint` (reveals) / `Erase` (hides) consistently on `.inverseBrush` (transparently toggling internal `erases`, switching `Fill` to `Erase`, fixing idle CTA copy); retain stroke count in `maskSummary` while painting; show inline guidance on neutral `New Adjustment Brush`; read dynamic shortcut binding instead of hardcoded `"Press [ or ]"`; call `workspace.undoLastBrushStroke(for:)` on `Undo Stroke`; add video-only **`Track Brush`** (`Fixed in Frame | Follow Object`) row below `StyleBrushToolBlock` when strokes exist (plus static-stroke note under `Refine with Brush` on video).
- [x] **E3 (`StyleLayerMaskRow` & download card overhaul):** Add `Edit Selection / Done` toggle and `Point / Box | Smart Brush` 2-segment input toggle for `Click`/`Object` masks; add off-frame prompt banner (`"Prompts anchored at 00:00.00 · [Jump to Frame] [Re-anchor Here]"`); relabel untracked video status `"Static frame (00:02.10) · Track for motion"`; keep Mask picker showing `"Click (Download)"` while download card is open and unify `InlineModelDownloadPrompt` (`ModelDownloadViews.swift`) with a single optional `fallbackTitle`/`onFallback` button; add `.onHover` preview on `Person 1…4` chips + >4-person crowd caption with `Use Click` CTA (`UX-212`); convert `Edge Feather`, `Expand`, `Near`, `Far`, `Falloff` to `LuttyInlineSliderRow` and remove duplicate `"On-device · "` prefix next to `OnDeviceBadge()`; add `action: .invertMask` / `action: .toggleMaskOverlay` tooltips; expose `Clean Black/White` slider in `Refine Mask` and exclude `invert` from `canResetRefinement`.
- [x] **E4 (Tile safety, target bar scope, ISO readout & Mask Reuse menu):** Prevent destructive single-click tile commits (`StyleTile`, `Original`, `CustomStyleTile`) while actively brushing (pulsing the target bar with `"Finish painting (Done or Esc) to change styles"` and fixing lying Adjustment Brush tooltips); keep `Layer` collapsed by default on `New Adjustment Brush`; add explicit slider-scope cue on pinned target bar (`"Painting <Name> · Sliders: Whole Image"` vs `"Sliders: This Layer"`); drop `· ISO N` suffix on display-referred Adjustment Layer Exposure readout in `PictureAdjustmentControls.swift`; unify `"Click"` / `"Object"` naming across context menus (drop misleading `…`), add `"Reuse Mask from Layer…"` menu item, and complete viewer context menu actions.

---

### Workstream F — App Workspace State, Stabilised Transform, Multi-Shot Prompts, Shortcuts & Resets
**Owned files:**
- `Sources/LuttyApp/WorkspaceSmartMasks.swift`
- `Sources/LuttyApp/WorkspaceBrushes.swift`
- `Sources/LuttyApp/Workspace.swift`
- `Sources/LuttyApp/WorkspaceShortcuts.swift`
- `Sources/LuttyApp/WorkspaceSectionResets.swift`

**Checklist:**
- [x] **F1 (Stabilised transform stack & speed-ramp coverage):** Pass `stabilisation: currentStabilisationWarp(for: sourceExtent, bypassForCropOrCompare: true)` into `FrameTransformStack` inside `Workspace.smartMaskTransformStack` (`WorkspaceSmartMasks.swift:318-343`); fix `smartMaskCoverageSpans` (`line 414-424`) to map tracked ranges through `timeline.timeMap` on speed-ramped segments; fix `runSmartMaskResolution` (`line 1744-1745`) to compare `LayerTag(layer:)` instead of full `StyleLayerDecision` equality.
- [x] **F2 (Click session, direct pin editing, Smart Brush & multi-shot keyframes):** Add `clickMaskEditing: Bool` and `clickInputMode: SmartMaskClickInputMode` (`.pointOrBox` | `.smartBrush`) on `SmartMaskSession` / `Workspace`; pass `positive: !exclude` in `updateClickHoverPreview(normalizedPoint:positive:)`; add `moveSmartMaskPrompt`, `removeSmartMaskPrompt`, `toggleSmartMaskPromptPolarity`, `commitSmartBrushStroke(points:positive:to:)`, `jumpToSmartMaskAnchor(for:)`, `reanchorSmartMaskHere(for:)`, and `hoverPersonInstance(_:for:)`; partition Click prompts by `(sourceTime, segmentID)` and make `Re-track Here` enter prompt-pick mode on the new segment without wiping Shot 1's track; persist `"Continue Without Mask"` into `config.excludedSegments`; add `reuseSmartMask(from:to:)` and `trackBrushLayer(_:scope:)`.
- [x] **F3 (Brush lifecycle, tab-switch exit, zoom preservation & undo fidelity):** Auto-exit `styleBrush.enabled = false` in `Workspace.page.didSet` when leaving `.looks` (`Workspace.swift:1262-1308`); open `styles.mask` once (never locked) when entering paint mode; auto-enable `.ruby` overlay on entering paint mode for an empty Adjustment Brush; update `fittedCanvasFrame` (`Workspace.swift:678-688`) to respect live `zoom`/`pan`; add `brushTileGuardNotice` pulse state when a user clicks a tile while painting; label `addStroke` explicitly (`"Brush Stroke"` / `"Refine Mask Brush"`), add `undoLastBrushStroke(for:)` using real undo when top history entry is a stroke on that layer, and coalesce layer `Name` edits in `continuousEditKey`.
- [x] **F4 (Shortcuts & Reset scope leak):** In `WorkspaceSectionResets.swift:115-119`, preserve `let wasInverted = smart.refinement.invert` inside `resetSmartMaskRefinement`; in `WorkspaceShortcuts.swift`, route `canPerformShortcut` through `displayedStyleLayer(withID:)`, require `layer.mask != .whole` for `.toggleMaskOverlay`/`.invertMask`, route `Shift+[` / `Shift+]` to style brush hardness, make `Esc` exit `clickMaskEditing` as well as `brushEditing`, and wire `.toggleBrush`.

---

## Cross-Workstream Shared Swift API Contracts

All 6 workstreams MUST adhere to these exact public/internal signatures so the combined build compiles cleanly:

1. **`ModelRuntime` memory pressure (Workstream A defines, A & B subscribe):**
   - `public static func addMemoryPressureObserver(_ handler: @escaping @Sendable (DispatchSource.MemoryPressureEvent) -> Void)` (or non-isolated static registration on `ModelRuntime` invoked inside `handleMemoryPressure`).
2. **`SmartMask` / `SmartMaskRefinement` / `SmartMatte` (Workstream B defines, A/C/E/F consume):**
   - `SmartMaskRefinement`: keeps existing properties (`feather`, `expand`, `fineEdges`, `invert`), adds defaulted properties: `public var cleanBlack: Double = 0`, `public var cleanWhite: Double = 0`, `public var temporalSmoothing: Double = 0`, `public var cutFadeFrames: Int = 0` (backward-compatible `Codable`).
   - `SmartMaskConfig`: adds defaulted `public var excludedSegments: [UUID] = []` (backward-compatible `Codable`).
   - `SmartMatte.resolvedImage`: keep existing `resolvedImage(atEditedTime: Double?, timeline: TimelineEdits)` forwarding to `resolvedImage(atEditedTime: Double?, sourceTime: CMTime?, timeline: TimelineEdits) -> (image: CGImage, cacheTag: String)?`.
   - `SmartMaskEvaluator` (in `MaskEdgeRefinement.swift`): shared static helper evaluating smart matte + refinement + brush + invert consistently for `StyleLayers` and `MaskCommands`.
3. **`BrushMotionTrack` & `BrushMotionTracker` (Workstream B defines, C/E/F consume):**
   - `public struct BrushTrackKeyframe: Codable, Hashable, Sendable { public var sourceTime: Double; public var tx: Double; public var ty: Double; public var scale: Double; public var rotation: Double; public var confidence: Double; public var visible: Bool }`
   - `public struct BrushMotionTrack: Codable, Hashable, Sendable { public var anchorTime: Double; public var anchorBounds: CGRect; public var keyframes: [BrushTrackKeyframe]; public var trackedRanges: [ClosedRange<Double>] }` (or `[SmartMaskTimeRange]` matching existing `Codable` time ranges in `SmartMask.swift` — prefer existing `SmartMaskTimeRange`!).
   - `StyleLayerDecision`: adds defaulted `public var brushTrack: BrushMotionTrack? = nil` (backward-compatible `Codable`).
   - `StyleBrushStroke`: adds defaulted `public var sourceTime: Double? = nil`, `public var segmentID: UUID? = nil` (backward-compatible `Codable`).
   - `public enum BrushMotionTracker`: `public static func trackBrush(strokes: [StyleBrushStroke], anchorTime: Double, source: URL, timeline: TimelineEdits, scope: SmartMaskTrackScope, onProgress: (@Sendable (Double) -> Void)?) async throws -> BrushMotionTrack`
   - `public enum SmartBrushPromptExtractor`: `public static func extractPrompts(fromNormalizedPoints points: [CGPoint], positive: Bool, sourceTime: Double?, segmentID: UUID?, maxPoints: Int) -> [SmartMaskPrompt]` and `public static func roiCropRect(for prompts: [SmartMaskPrompt], imageSize: CGSize) -> CGRect?`.
4. **`Workspace` ↔ `SmartMaskOverlay` / `StyleBrushCanvas` / `Inspector` (Workstream F defines, D & E consume):**
   - `enum SmartMaskClickInputMode: String, CaseIterable, Equatable { case pointOrBox, smartBrush }`
   - On `Workspace` (in `WorkspaceSmartMasks.swift` / `WorkspaceBrushes.swift`):
     - `var clickMaskEditing: Bool` (read/write, default `true` when first entering Click with 0 prompts, toggled via `setClickMaskEditing(_:)` / `Esc`)
     - `var clickInputMode: SmartMaskClickInputMode`
     - `func updateClickHoverPreview(normalizedPoint: CGPoint, positive: Bool = true)`
     - `func moveSmartMaskPrompt(id: UUID, to point: CGPoint, in layerID: UUID)`
     - `func removeSmartMaskPrompt(id: UUID, from layerID: UUID)`
     - `func toggleSmartMaskPromptPolarity(id: UUID, in layerID: UUID)`
     - `func commitSmartBrushStroke(normalizedPoints: [CGPoint], positive: Bool, to layerID: UUID)`
     - `func jumpToSmartMaskAnchor(for layerID: UUID)`
     - `func reanchorSmartMaskHere(for layerID: UUID)`
     - `func hoverPersonInstance(_ index: Int?, for layerID: UUID)`
     - `func reuseSmartMask(from sourceLayerID: UUID, to targetLayerID: UUID)`
     - `func trackBrushLayer(_ layerID: UUID, scope: SmartMaskTrackScope = .segment)`
     - `func clearBrushTrack(for layerID: UUID)`
     - `func undoLastBrushStroke(for layerID: UUID)`
     - `func notifyBrushTileBlocked()` / `var brushTileGuardNotice: String?`
     - `func seekToSmartMaskTime(_ editedTime: Double, promptTrack: Bool = false)` (for interactive timeline coverage bar clicks in Workstream D).
5. **`StyleBrushCanvas` (Workstream D defines & calls from `WorkspaceStage.swift`):**
   - Accepts `viewportMapping: () -> SmartMaskViewportMapping?` (with default `{ nil }`) to project pointer coordinates and cursor footprints through the live zoomed/cropped/stabilised `FrameTransformStack`.
   - `removesStyle` respects universal polarity (`Paint` = cyan/reveals, `Erase` = orange/hides) and maps `.inverseBrush` internal `stroke.erases` transparently.

## Verification Results (7 Dec 2026)

1. `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` — **passed** (0 errors, 0 warnings across `LuttyFoundation`, `LuttyCore`, `LuttyTimeline`, `LuttyCLI`, `LuttyApp`).
2. `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh all --filter 'SmartMaskTests|SmartMaskTrackingTests|PictureLayerTests|StyleBrushDefaultsTests|StyleSlotEditingTests|MaskPortabilityAndExportTests|CopyEditsRecipeTests|SectionResetTests|ShortcutTests|NLETimelineTests'` — **130/130 tests passed in 10 suites** (`4.42s`, including `SmartMaskTrackingMediaTests`).
3. `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` — **827/827 tests passed in 66 suites** (`38.09s`, 0 failures).
4. `OPEN_ISSUES.md`, `CLI.md`, and `Tests/Resources/cli-parity.json` updated; remaining live GUI & real-footage checks tracked in `OPEN_ISSUES.md`.
