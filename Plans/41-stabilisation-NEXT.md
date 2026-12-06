# Video Stabilisation

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [69](69-picture-tab-UI-NEXT.md) as UX-069. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns. O-20 keeps Stabilisation visible but disabled on stills with "Video only", superseding "hidden for stills". UX-069 shows Strength, Mode and Max Crop-In with a crop preview before analysis runs.

> **Implementation Status:** **Milestone 2 implemented, `xhigh`-reviewed, and verified headlessly on `ws2/b-brushes-stabilise`.** Core data models (`Stabilisation.swift`), O(N) Voronoi-weighted VFR solver & exact inscribed zoom solver (`StabilisationSolver.swift`), Vision + rolling-shutter analyzer backed by `AnalysisArtifactStore` (`StabilisationAnalyzer.swift`), `FrameTransformStack` / `TimelineTimeMap` render & export integration, `ProductionExport` pre-encode auto-analysis + `< 85%` resolution warnings, `EditHistory`, `PortableEditRecipe` v7, `AutomationWorkflow` v14, `Picture › Stabilisation` inspector UI (`StabilisationControls.swift`, `WorkspaceStabilisation.swift`), `CropOverlay` pre-zoom safe-area guide, `StyleBrushCanvas` & Safe-Zone alignment, `picture stabilize` CLI, `ui action stabilize`, and `stabilise` tutorial are in place. Remaining live GUI / real-footage checks and optional `#if LUTTY_HAS_VT_FRAME_PROCESSOR` activation are tracked in [`OPEN_ISSUES.md`](../OPEN_ISSUES.md).

Lutty adds on-device video stabilisation that removes handheld camera shake and locks static shots with zero cloud uploads and no external model downloads. Motion analysis runs once per source clip via Apple's Vision framework, caches the compact per-frame trajectory through the shared analysis cache from [`Plans/00-ml-foundation-NEXT.md`](00-ml-foundation-NEXT.md), and lets the user adjust smoothing strength, Tripod lock, maximum zoom, and rolling-shutter reduction live at 60 fps in the viewer before exporting with identical pixel framing.

## Experience

### Where it lives and why

Stabilisation directly affects framing, crop margin, and zoom, so it lives in **Picture** right between **Crop Presets** and **Picture Controls** as a dedicated collapsible **Stabilisation** section (`InspectorSection`, video only).

| Element | Location | Rationale |
|---|---|---|
| Stabilisation controls | **Picture › Stabilisation** (collapsible `InspectorSection`, video only; hidden for stills) | Keeps framing and crop-margin decisions together where the user already sees `Crop Presets` and `Edit Crop`. |
| Safe-area margin guide | **Viewer (`CropOverlay.swift`)** while `cropEditing == true` and stabilisation is enabled | Shows a subtle dashed rectangle indicating the margin stabilisation borrows around the user's crop, so the user understands why extra zoom is 0% (or N%). |
| Active indicator & compare | Viewer transport/compare (`compareCreative` / `\` hold) + `Stabilisation` section header pill (`112% zoom`) | Lets the user toggle before/after instantly during playback and spot the effective zoom cost at a glance. |
| Analysis progress | Inline progress bar inside **Picture › Stabilisation** AND a cancellable entry in the **Jobs** tray (`BackgroundJobs`, `.media` kind) | Short clips (< 15 s) finish in 1–2 seconds right in place; longer 4K clips stay cancellable in the Jobs tray while the user edits other tabs. |

### Primary workflow (handheld clip to smooth export)

1. The user opens a handheld clip (e.g., `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4`) and opens the **Picture** tab.
2. Under **Stabilisation**, the user clicks **Stabilise Video** (a single primary toggle/action button; no pre-flight modal).
3. Lutty checks the shared `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) for this clip's source identity. On a cold cache, inline progress appears (`Analysing motion · 38%` with a **Cancel** button) and registers in the **Jobs** tray. Analysis runs off `@MainActor` on downsampled 640 px luma frames at ~150–300 fps on Apple silicon.
4. Once analysis completes (~1–2 s for an 8 s clip), **Stabilisation** transitions immediately to **Ready** and enables **Smooth** mode at `50%` strength and `125%` max zoom. The viewer immediately plays back smoothly at 60 fps with zero re-encoding.
5. The inspector displays the live framing readout right beneath the controls:
   `Zoom: 109% · Effective 1762 × 991` (or `Extra zoom: 0% · Using crop margin` when the user's existing crop already supplies enough border slack).
6. The user drags **Strength** from `50%` to `75%` or switches **Mode** from **Smooth** to **Tripod**. Because the raw source trajectory is cached, solving the smoothed camera path and minimum crop-to-fill zoom takes **< 2 ms**, so both the viewer framing and the zoom readout update continuously during the drag.
7. If the clip has a shaky 1-second intro where the user lifted the camera, the user cuts and deletes that intro on the timeline (`TimelineEditor.swift`). Lutty re-solves the path over the remaining timeline segments instantaneously—without re-running Vision analysis—and the zoom readout drops immediately (e.g. from `124%` to `107%`).
8. The user exports via **Export** (`YouTube 1080p`, `Instagram Story`, etc.). `VideoExport.swift` applies the exact same per-frame warp at the exact source `CMTime` before crop and scaling.

### Secondary workflows

- **Tripod lock on a static handheld shot:** The user selects **Tripod** mode and scrubs to the best-framed moment, then clicks **Lock to Current Frame**. Every frame in that timeline segment aligns to the chosen reference pose. If camera drift exceeds the `Max Zoom` budget, Lutty softly clamps distant frames and shows an amber note (`Drift exceeds 125% zoom on 0:04.2–0:06.0; raise Max Zoom or trim clip`).
- **Borrowing margin from a 9:16 or 1:1 crop:** A user filming 16:9 handheld footage selects **9:16** (`FrameCrop.vertical`) in **Crop Presets** and enables **Stabilisation**. Because the horizontal crop already leaves ample pixels left and right, Lutty solves crop-to-fill against the user's `normalizedCrop` rectangle rather than the full 16:9 frame—displaying `Extra zoom: 102% (reusing crop margin)` instead of needlessly zooming into the cropped output.
- **Batch stabilisation:** In **Batch**, the user attaches a saved **Automation** workflow containing a `Stabilise (Smooth 50%)` step and exports a folder of 20 handheld clips. Each clip analyzes its own motion off the main actor (caching the result in `AnalysisCache`), solves its own path, and exports; stills in the same batch skip the step with a clean preflight notice.
- **CLI-driven workflow:** A script runs `lutty-cli picture stabilize --mode smooth --strength 0.6 --max-zoom 1.25 --rolling-shutter low` to analyze, cache, and inspect the solved `minimumZoom` and `effectiveSize` JSON before queueing `export run`.

### Exact controls, states, shortcuts, and mockups

#### Picture inspector (`PicturePanel.swift`, ~378 pt wide)

```text
┌─ ▾ Stabilisation ─────────── [109% zoom] ──┐
│ [✓] Enable Stabilisation        [Reanalyse]│
│                                            │
│ Mode         [  Smooth  |   Tripod   ]     │
│                                            │
│ Strength                             50%   │
│ ───────────────●─────────────────── [↺]    │
│                                            │
│ Max Zoom                            125%   │
│ ───────────────●─────────────────── [↺]    │
│                                            │
│ Framing      [Crop to Fill | Fit (Border)] │
│                                            │
│ ▸ Rolling Shutter & Lock                   │
│   Rolling Shutter  [Off | Low | Med | High]│
│   Tripod Ref       [0:01.4] [Use Playhead] │  <- shown in Tripod mode
│                                            │
│ Zoom: 109% · 1762 × 991 effective          │
│ On-device · Cached                         │
└────────────────────────────────────────────┘
```

*Analysing state (inline, replaces controls while running):*
```text
┌─ ▾ Stabilisation ──────────────────────────┐
│ Analysing camera motion… 62%      [Cancel] │
│ ████████████████████░░░░░░░░░░░░           │
│ On-device · Vision registration            │
└────────────────────────────────────────────┘
```

#### Control specification

| Control | Placement | Default | Range / Values | Tooltip (`OptionTooltip`) | Accessibility Name |
|---|---|---|---|---|---|
| Enable Stabilisation | Section top row | `Off` | `Bool` (first enable starts analysis if uncached) | `"Smooths handheld camera shake on-device using Vision motion analysis."` | `"Enable video stabilisation"` |
| Mode picker | Below toggle | `Smooth` | `Smooth`, `Tripod` | `"Smooth dampens hand shake while keeping pans and tilts. Tripod locks the frame to a single reference pose."` | `"Stabilisation mode"` |
| Strength slider | Smooth mode | `50%` | `0–100%` (step `1%`; hidden in Tripod mode) | `"Controls how aggressively camera movement is smoothed. Higher values require more zoom."` | `"Stabilisation strength"` |
| Max Zoom slider | Below Strength | `125%` | `105–150%` (step `1%`, `SliderReset` to `125%`) | `"Limits how far Lutty zooms in to hide warped edges. Extreme bumps softly relax instead of adding black bars."` | `"Maximum stabilisation zoom"` |
| Framing picker | Below Max Zoom | `Crop to Fill` | `Crop to Fill`, `Keep Full Frame` (debug/diagnostic border view) | `"Crop to Fill zooms in by the minimum needed to hide black edges. Keep Full Frame shows raw warp edges."` | `"Stabilisation framing"` |
| Rolling Shutter | Collapsed `Rolling Shutter & Lock` disclosure | `Off` | `Off`, `Low`, `Medium`, `High` | `"Reduces diagonal CMOS skew (jello) from fast horizontal shake. Re-runs optical-flow strip analysis when turned on."` | `"Rolling shutter reduction"` |
| Use Playhead (Tripod Ref) | Shown when Mode == `Tripod` | First frame of segment | Button capturing current source frame timestamp | `"Lock this timeline segment to the camera framing at the current playhead."` | `"Lock tripod to current frame"` |
| Reanalyse button | Header trailing (visible when Ready or Stale) | — | Button | `"Recompute motion analysis for this clip."` | `"Reanalyse camera motion"` |

#### States

| State | Visual treatment |
|---|---|
| `idle` | Single compact button `Stabilise Video` (with subtitle `On-device · Vision`) so unused clips keep the inspector clean. |
| `analysing` | Inline progress bar (`0–100%`), `Cancel` button, mirrored in **Jobs** tray. Playback remains usable while analysing. |
| `ready` | Full controls unlocked, live zoom readout (`Zoom: 109% · 1762 × 991`), green/neutral `Cached` footer. |
| `stale` | Triggered only if the underlying file's inode/mtime changes on disk (relinked source). Shows amber banner `Source clip changed · Reanalyse needed` with one-click `Reanalyse`; until reanalysed, passes frames through unwarped rather than applying mismatched transforms. Note: timeline cuts, crop changes, and speed edits NEVER make the analysis stale—only the solver re-runs (< 2 ms). |
| `failed` | Shown if motion tracking fails across > 60% of frames (e.g., blank screen, extreme strobe, corrupt video) or is cancelled. Displays `Could not track camera motion reliably` with `Retry` or `Disable` action. |

#### Shortcuts (`Shortcuts.swift`)

- Add `ShortcutAction.toggleStabilisation` (`"Toggle Video Stabilisation"`, group `.picture`, scope `.video`, default unassigned).
- Holding `compareCreative` / `compareNormalized` temporarily bypasses stabilisation in the viewer so the user can verify shake reduction directly.

#### History, Automation, Batch, Export, Help tutorials, and Settings

- **History (`EditHistory.swift`):** Stored on `Grade.stabilisation` under `EditScope.picture` (labels: `"Enable Stabilisation"`, `"Disable Stabilisation"`, `"Adjust Stabilisation"` with slider coalescing keys `"picture.stabilisation.strength"` and `"picture.stabilisation.maxZoom"`). Toggling enable after analysis records one transaction; cancelling analysis records nothing.
- **Automation (`AutomationWorkflow.swift`):** `AutomationStep` captures the `StabilisationSettings` parameters (never the raw per-clip motion track). On replay to another video, Lutty automatically runs motion analysis for the target clip during `apply` or Batch export. `requiresVideo == true`.
- **Portable Recipes** add one optional `stabilisation` field to the Picture group. Persist settings and omit source trajectories so each target analyses its own motion.
- **Batch (`BatchPanel.swift`):** Applying a recipe or workflow with stabilisation runs per-clip Vision analysis inside the Batch job pipeline (reporting `Analysing motion…` then `Encoding…` in `BackgroundJobs`).
- **Export (`ExportPanel.swift`):** If stabilisation forces effective resolution below 85% of the export preset's dimensions (e.g., `130%` zoom on a 1080p clip exported to 1080p), `ProductionExport.Plan.warnings` notes `"Stabilisation zooms to 130% (effective 1476 × 830); consider Enhance Resolution or lowering Strength."`
- **Help tutorials (`TutorialGuide.swift`):** Add guided tutorial tile `"Stabilise Handheld Video"` (`stabilise`) using `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4`.
- **Settings (`LuttySettingsPanel.swift`):** No model downloads needed (Apple Vision is built-in); analysis cache disk usage is included under the shared Analysis Cache total in **Settings › Models** (per `Plans/00-ml-foundation-NEXT.md`).

### Empty, failure, and slow-machine states

- **Still selected:** The **Stabilisation** section is hidden completely.
- **Unanalysed clip during export:** If a user pastes a recipe with `stabilisation.enabled == true` onto a new clip and hits Export immediately, `VideoExport.swift` runs motion analysis transparently as phase 1 of the export job (`Analysing motion 0–25%`, `Encoding 25–100%`) and persists the trajectory to `AnalysisCache`.
- **Low-texture / whip-pan segments:** Frames whose homographic registration produces an ill-conditioned matrix ($\det(H) \notin [0.6, 1.6]$ or corner excursion $> 35\%$ of frame diagonal) automatically fall back to `VNTranslationalImageRegistrationRequest`, and if that also has low confidence, emit a zero-motion identity delta with `confidence = 0` so the smoother smoothly holds instead of snapping wildly.
- **What "great" feels like:**
  - Analysis speed: **≥ 120 fps** on M1/M2/M3/M4 at 1080p (an 8-second 30 fps clip analyzes in **< 2 s**; a 60-second 4K clip analyzes in **< 12 s**).
  - Parameter drag latency: **< 2 ms** to re-solve path + zoom for a 10-minute clip; **60 fps** live playback in `Viewer.swift` with zero dropped frames.
  - Zero black borders ever in `Crop to Fill` mode, verified mathematically on all 4 corners of every frame.

---

## Model and platform

Use plan 00’s SDK 15.4 flag and plan 40’s optical-flow capability adapter. Vision registration and flow are the macOS 14 baseline; use the shared source motion path across shots, retimes and transitions. [VideoToolbox flow](https://developer.apple.com/documentation/videotoolbox/vtopticalflowconfiguration) · [Vision optical flow](https://developer.apple.com/documentation/vision/vngenerateopticalflowrequest)

| Component | Apple API | Source URL | Licence | Size | Compute Units | Speed Estimate (Apple silicon) | Min macOS | Fallback |
|---|---|---|---|---|---|---|---|---|
| **Primary Motion Registration** | `VNHomographicImageRegistrationRequest` & `VNTranslationalImageRegistrationRequest` (plus stateful `VNTrackHomographicImageRegistrationRequest` / `VNTrackTranslationalImageRegistrationRequest` for sequential decode) | [VNHomographicImageRegistrationRequest](https://developer.apple.com/documentation/vision/vnhomographicimageregistrationrequest) · [VNTranslationalImageRegistrationRequest](https://developer.apple.com/documentation/vision/vntranslationalimageregistrationrequest) · [VNTrackHomographicImageRegistrationRequest](https://developer.apple.com/documentation/vision/vntrackhomographicimageregistrationrequest) | System framework (Apple Vision) | 0 MB (built into macOS) | ANE / GPU / CPU (Vision managed) | ~3–6 ms/frame at 640 px working width (~160–300 fps) *(unverified exact M1–M4 spread; benchmark in Stage 1)* | **macOS 14.0+** (`VN*ImageRegistrationRequest` is 10.13+; `VNTrack*` is 14.0+) | Pairwise `VNTranslationalImageRegistrationRequest` if homography is degenerate on a frame |
| **Rolling-Shutter Strip Flow (Primary, macOS 15.4+)** | `VTOpticalFlowConfiguration` (`VTFrameProcessor`) | [VTOpticalFlowConfiguration](https://developer.apple.com/documentation/videotoolbox/vtopticalflowconfiguration) | System framework (Apple VideoToolbox) | 0 MB | GPU / ANE | ~4–8 ms/frame at 640 px working width | **macOS 15.4+** (Apple silicon) | `VNGenerateOpticalFlowRequest` (macOS 14.0+) |
| **Rolling-Shutter Strip Flow (Fallback, macOS 14.0+)** | `VNGenerateOpticalFlowRequest` (`.medium` computation accuracy, Revision 2) / `VNTrackOpticalFlowRequest` | [VNGenerateOpticalFlowRequest](https://developer.apple.com/documentation/vision/vngenerateopticalflowrequest) · [VNTrackOpticalFlowRequest](https://developer.apple.com/documentation/vision/vntrackopticalflowrequest) | System framework (Apple Vision) | 0 MB | GPU / ANE | ~6–12 ms/frame at 640 px working width | **macOS 14.0+** (Revision 2 is 13.0+) | Disable rolling-shutter strip warp if optical flow fails on a frame (keep global transform) |
| **Frame Warping (Preview & Export)** | Core Image `CIPerspectiveTransform` / `CGAffineTransform` + custom Metal `CIWarpKernel` for rolling-shutter horizontal shear | Built-in Core Image + Metal | System framework | 0 MB | Metal GPU | < 0.8 ms/frame @ 4K | **macOS 14.0+** | None needed (always available) |

*Unverified items flagged for engineering verification:*
- Exact throughput comparison between `VNTrackHomographicImageRegistrationRequest` (stateful) vs pairwise `VNHomographicImageRegistrationRequest` on Apple silicon at 640 px working width; verify memory reuse and accuracy on real handheld footage in Stage 1.
- Exact rolling-shutter scanline readout fraction varies by camera (e.g., ~10 ms on Sony a7 IV 4K30 vs ~25 ms on older sensors); validate whether 8 or 12 horizontal bands give the cleanest shear fit without introducing wave artifacts on moving foreground subjects.

---

## Implementation

Keep generated mattes, depth maps, privacy tracks and tracker input in oriented, clean-aperture source coordinates. Warp generated masks, depth and privacy geometry with the same source-to-output transform as the picture, then crop. Viewer clicks invert that transform to create source prompts. Existing Brush and Inverse Brush strokes use the full source extent, as in the current brush canvas. Preserve that framing and legacy mask values. Add refinement strokes in source coordinates and project the finished matte with the picture. Changing crop, zoom or stabilisation invalidates derived render work while retaining source analysis.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs stabilisation.motion, the backend ID and version, and parameters covering source PTS and analyzer/revision and strip mode; solve the grade’s crop and zoom from the shared raw trajectory. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Motion analysis, smoothing math, and crop-to-fill geometry

1. **Decoding & Normalization:**
   - Decode the source video sequentially via `AVAssetReaderTrackOutput` (luma-only or `32BGRA` downscaled via Metal/Core Image to 640 px long edge, oriented by `preferredTransform` and cropped to `CVImageBufferGetCleanRect` so analysis coordinates match `GradeEngine.render`'s oriented source frame).
   - Record every frame's exact rational presentation timestamp (`CMTimeValue` + `CMTimeScale`) directly from `CMSampleBuffer.presentationTimeStamp`.
2. **Pairwise Registration & Decomposition:**
   - Between consecutive source frames $F_{i-1}$ and $F_i$, run `VNHomographicImageRegistrationRequest` (yielding `VNImageHomographicAlignmentObservation.warpTransform`: `simd_float3x3`).
   - Validate conditioning: check $0.6 \le \det(H) \le 1.6$ and corner displacement $\le 0.35$. If invalid, fall back to `VNTranslationalImageRegistrationRequest` (`alignmentTransform`: `CGAffineTransform`).
   - Decompose the frame-to-frame warp into 4-DOF similarity components $(\Delta x, \Delta y, \Delta \theta, \Delta \ln s)$ plus optional residual perspective tilt $(p_x, p_y)$ for Tripod mode, and compute a **hard scene-cut score** (histogram / SAD jump + registration failure) so internal scene edits inside a pre-edited video never smear across the cut.
   - If `rollingShutter != .off`, compute dense optical flow at 640 px (`VTOpticalFlowConfiguration` on macOS 15.4+ or `VNGenerateOpticalFlowRequest` on macOS 14+), divide the frame vertically into $K = 8$ horizontal strips, take the robust median horizontal flow $u_k$ per strip (rejecting moving foreground objects via MAD outlier filtering), subtract global translation $u_{\text{global}}$, and fit a linear vertical shear slope $\alpha_i$ (pixels of horizontal skew per normalized $y \in [-0.5, 0.5]$).
3. **Path Partitioning & Smoothing Solver (`StabilisationSolver`):**
   - Partition the cached source frame array by the union of:
     - Active `TimelineEdits` playable segments (mapped via rational `CMTime` source intervals—deleted/trimmed regions and gaps are excluded from both smoothing and zoom calculation!), and
     - Detected internal hard scene cuts.
   - Within each contiguous segment $[a, b]$:
     - Set the first pose to identity. With column vectors, let Δ[i] transform the previous source frame into the current frame and compose C[i] = Δ[i] × C[i−1]. Express all smoothed poses in this common coordinate system before deriving a warp.
     - **Smooth mode:** Compute smoothed target trajectory $\tilde{C}[i]$ using a zero-phase Gaussian-weighted Savitzky-Golay / symmetric Gaussian smoother (with reflected boundary padding so segment endpoints don't lag) whose temporal radius scales monotonically with `strength` ($r = 0.10\text{ s}$ at 10% up to $1.8\text{ s}$ at 100%, converted to sample radius using actual frame timestamps so VFR clips smooth consistently in real seconds!). Corrective delta is $E[i] = \tilde{C}[i] C[i]^{-1}$.
     - **Tripod mode:** Choose reference frame $r \in [a, b]$ (user's `tripodReferenceTime` mapped to nearest source frame in segment, defaulting to $a$). Corrective delta is $E[i] = C[r] C[i]^{-1}$ (using full homography when well-conditioned, falling back to similarity if drift grows large).
   - Validate a rotation followed by translation and their inverse sequence. Check intermediate corner positions and closure at the original corners.
4. **Crop-to-Fill & User-Crop Margin Reuse (`Crop.swift` integration):**
   - Let $R_{\text{user}} = \text{grade.normalizedCrop(for: sourceSize)}$ in `[0, 1] × [0, 1]`.
   - For each frame $i$, map the four corners of the full source frame $[0,1]^2$ through the corrective transform $M_i$ (and rolling-shutter shear if active) to obtain the valid warped source polygon $P_i$ (convex quadrilateral).
   - Compute the largest uniform scale $s_i \le 1$ centered at $R_{\text{user}}$'s center such that the scaled rectangle $R_{\text{user}}(s_i)$ lies strictly inside $P_i$ (exact 4-half-plane linear inequality check—16 dot products per frame, < 1 µs/frame).
   - Required extra zoom for frame $i$ is $z_i = 1 / s_i$. Note that if $R_{\text{user}}$ is smaller than $[0,1]^2$ (e.g., a 9:16 crop on 16:9 video or a 10% user crop), $R_{\text{user}}$ can shift/rotate inside $[0,1]^2$ using existing margin, so $z_i = 1.00$ until the warped edge actually crosses $R_{\text{user}}$!
   - **Soft Border Clamping under `maxZoom`:** If $\max_i z_i > Z_{\max}$ (e.g., `1.25`), binary-search a smooth per-frame damping weight $w_i \in [0, 1]$ (temporally smoothed with a short 0.25 s Gaussian so clamping never causes a sudden jerk!) such that applying $w_i \cdot E[i]$ satisfies $z_i \le Z_{\max}$ for every frame $i$.
   - The segment's final constant zoom is $Z_{\text{seg}} = \min(Z_{\max}, \max_i z_i)$ (a constant zoom per segment avoids distracting "breathing" zoom changes mid-shot!). Record `minimumZoom = Z_seg` and `effectiveSize = (cropPixels.width / Z_seg, cropPixels.height / Z_seg)`.
5. **Render Pipeline Placement (`GradeEngine.render` & `ProductionExport.render`):**
   - After source-domain temporal denoise and motion blur, normalize the oriented source into its scene working space and apply stabilisation with the shared full-source-to-output transform before crop, vignette and text. Use the same transform for generated mattes, depth and privacy regions.
   - At render time $t_{\text{src}}$ (exact source `CMTime`, interpolating smoothly between adjacent source frames when slow-motion/FRC from `Plans/42-speed-changes-NEXT.md` samples between source frames!):
     - Apply optional rolling-shutter `CIWarpKernel` (`rollingShutterShear` horizontal offset $x' = x - \alpha(t) \cdot (y - 0.5)$).
     - Apply `CIPerspectiveTransform` (or `CGAffineTransform` with Lanczos/bicubic sampling via `clampedToExtent()` only as safety guard; valid pixels stay strictly inside bounds thanks to $Z_{\text{seg}}$).
     - Scale around $R_{\text{user}}$'s center by $Z_{\text{seg}}$, then crop to `cropBounds`.

### New files to add

- `Sources/LuttyCore/Stabilisation.swift`:
  - `StabilisationSettings` (`Codable, Equatable, Sendable`): `enabled: Bool = false`, `mode: Mode` (`.smooth`, `.tripod`), `strength: Double = 0.5`, `maxZoom: Double = 1.25`, `framing: Framing` (`.cropToFill`, `.keepFullFrame`), `rollingShutter: RollingShutterLevel` (`.off`, `.low`, `.medium`, `.high`), `tripodReferenceSourceTime: Double? = nil`.
  - `StabilisationMotionTrack` (`Codable, Sendable`): versioned binary/JSON-serializable per-source frame table (`frameTimestamps: [RationalTime]`, `deltas: [FrameMotionDelta]`, `shearSlopes: [Float]?`, `sceneCuts: [Int]`, `sourceDimensions: CGSize`).
  - `StabilisationSolution` (`Sendable`): solved per-frame corrective transforms, `minimumZoom: Double`, `effectiveSize: CGSize`, `clampedFrameCount: Int`, `safeAreaNormalizedRect: CGRect`, and `transform(atSourceTime: CMTime) -> StabilisationFrameTransform` (with smooth cubic interpolation for fractional slow-mo times).
- `Sources/LuttyCore/StabilisationAnalyzer.swift`:
  - Off-main-actor actor executing sequential decode + Vision registration (`VNHomographicImageRegistrationRequest` / `VNTranslationalImageRegistrationRequest`) + optional rolling-shutter strip flow, with cancellation and progress callback (`@Sendable (Double) async -> Void`), backed by `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`).
- `Sources/LuttyCore/StabilisationSolver.swift`:
  - Pure, deterministic Swift math module (no Vision/AVFoundation dependency, blazing fast to unit-test): path integration, Gaussian smoother, Tripod lock, exact 4-corner inscribed-rectangle zoom solver against `CropGeometry`, and soft border clamping.
- `Sources/LuttyApp/StabilisationControls.swift`:
  - SwiftUI `InspectorSection` for `PicturePanel.swift`, inline analysis progress, zoom/effective-resolution readout, and `CropOverlay.swift` safe-area dashed border.

### Existing files to change

- `Sources/LuttyCore/Grade.swift`:
  - Add `public var stabilisation = StabilisationSettings()` and non-persisted runtime handle `public var stabilisationSolution: StabilisationSolution?` (resolved lazily from cache/solver before render, mirroring `autoAdjustment: AutoAdjustment?`).
  - In `GradeEngine.render(_:with:at:includeText:)`, apply `applyStabilisation(...)` at `sourceTime` right before vignette/crop when `grade.stabilisation.enabled` and `grade.stabilisationSolution != nil`.
- `Sources/LuttyCore/GradeEngine` / `Sources/LuttyCore/VideoExport.swift` / `Sources/LuttyCore/ProductionExport.swift`:
  - Pass exact source `CMTime` (mapped from edited time via `TimelineEdits`) to `GradeEngine.render` so stabilisation aligns frame-accurately even across ripple cuts, gaps, and speed edits.
  - In `ProductionExport.run`, if `grade.stabilisation.enabled && grade.stabilisationSolution == nil`, invoke `StabilisationAnalyzer` + `StabilisationSolver` before encoding and report analysis progress.
  - In `ProductionExport.plan`, if cached track exists, compute exact `minimumZoom` and attach low-effective-resolution warning when `effectiveWidth < 0.85 * plan.width`.
- `Sources/LuttyCore/EditHistory.swift`:
  - Add `stabilisation` to `EditHistoryChange.Field` (mapped to `EditScope.picture`), with descriptive labels and slider coalescing.
- `Sources/LuttyCore/AutomationWorkflow.swift` & `Sources/LuttyCore/PortableEditRecipe.swift`:
  - Record/replay `StabilisationSettings` (`requiresVideo = true`); serialize inside `PortableEditRecipe` under the `picture` group.
- `Sources/LuttyCore/Shortcuts.swift`:
  - Add `.toggleStabilisation`.
- `Sources/LuttyApp/LibraryStore.swift`:
  - Add `var stabilisation: StabilisationSettings? = nil` to `LibrarySnapshot.Edit` (backward compatible).
- `Sources/LuttyApp/PicturePanel.swift`, `Sources/LuttyApp/CropOverlay.swift`, `Sources/LuttyApp/LuttyApp.swift`, `Sources/LuttyApp/Viewer.swift`:
  - Embed `StabilisationControls`, manage cancellable analysis task wired to `BackgroundJobs`, re-solve immediately on any `grade.stabilisation`, `grade.timeline`, or `grade.crop`/`cropRectangle` edit, and render the dashed safe-area guide inside `CropOverlay`.

### Caching, concurrency, and memory budgets

- **Analysis Cache (`Plans/00-ml-foundation-NEXT.md`):** Use the shared raw-motion key above. A 1-minute 30 fps clip (1,800 frames × ~36 bytes/frame) is **~65 KB** serialized—negligible disk footprint, instant load (< 1 ms) on reopen.
- **Concurrency:** `StabilisationAnalyzer` runs on a detached cooperative task with `Task.checkCancellation()` every frame; `StabilisationSolver` runs synchronously or on a lightweight actor in < 2 ms; `Viewer` reads an immutable `Sendable` `StabilisationSolution` snapshot with zero locking on the render thread.
- **Memory budget:** Analyzer keeps only 2 downsampled 640 px buffers (`previous` and `current`, < 3 MB total) resident at a time, wrapped in `autoreleasepool` per frame. Peak RSS increase during analysis of a 4K clip: **< 120 MB**.

---

## CLI contract

Consistent with [`CLI.md`](../CLI.md):

```sh
# Analyse and enable stabilisation on the current video
lutty-cli --workspace "$session" picture stabilize \
  --mode smooth --strength 0.6 --max-zoom 1.25 --rolling-shutter off

# Tripod lock to a specific edited time
lutty-cli --workspace "$session" picture stabilize \
  --mode tripod --reference-time 1.5 --max-zoom 1.30

# Inspect solved zoom and cache state without changing edits
lutty-cli --workspace "$session" picture stabilize --status

# Disable stabilisation
lutty-cli --workspace "$session" picture stabilize --off
```

- **JSON output (`picture stabilize`):**
  ```json
  {
    "version": 1,
    "ok": true,
    "result": {
      "file": "/abs/path/clip.mp4",
      "cached": false,
      "analysisMilliseconds": 1420.5,
      "settings": {
        "enabled": true,
        "mode": "smooth",
        "strength": 0.6,
        "maxZoom": 1.25,
        "framing": "crop-to-fill",
        "rollingShutter": "off",
        "tripodReferenceSourceTime": null
      },
      "solution": {
        "frameCount": 240,
        "segmentCount": 1,
        "minimumZoom": 1.09,
        "effectiveWidth": 1174,
        "effectiveHeight": 661,
        "clampedFrames": 0
      }
    }
  }
  ```
- **Recipe & Batch integration:** `edit recipe '{"stabilisation":{"enabled":true,"mode":"smooth","strength":0.5,"maxZoom":1.25}}'` and `export batch --recipe-file ...` accept the same `stabilisation` object. Running `picture stabilize` on a still returns exit 1 with `E_MEDIA` (`"Stabilisation requires a video clip."`).
- **UI actions:** `ui action stabilize --value '{"enabled":true,"mode":"smooth","strength":0.5}'` tests state transitions and `EditHistory` recording headlessly.

---

## Verification

### Unit & integration tests (`Tests/LuttyCoreTests/StabilisationTests.swift`)

- **Synthetic ground-truth fixture (deterministic, generated in test):** Render a 90-frame 1280 × 720 textured checkerboard/chart video with known sinusoidal handheld jitter ($x(t) = 18\sin(2\pi \cdot 3.5t)$ px, $y(t) = 12\cos(2\pi \cdot 4.2t)$ px, $\theta(t) = 1.8^\circ \sin(2\pi \cdot 2.8t)$) plus a slow intentional pan ($+2$ px/frame), and a second fixture with known horizontal rolling-shutter skew ($\alpha = 14\text{ px/height}$).
- **Bundled fixtures:** `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4` and `Samples/Extra/Lavender-Rec709.mp4`.
- **Numeric acceptance thresholds:**
  - **Shake attenuation (Smooth 70%):** Residual high-frequency (> 1.5 Hz) translation RMS drops by **≥ 75%** and rotation RMS drops by **≥ 70%**, while preserving the slow intentional pan within **≤ 5% endpoint drift**.
  - **Tripod lock accuracy:** On a jittered static synthetic clip, Tripod mode reduces inter-frame corner jitter to **≤ 1.5 px RMS** across all 90 frames.
  - **Zero black border invariant:** On every exported frame across Smooth, Tripod, rotated video, and custom crops (`1:1`, `9:16`, free crop), all 4 corner pixels and edge rows stay strictly inside the valid transformed source polygon (`blackBorderPixels == 0`).
  - **Crop-margin reuse:** Applying a `1:1` center crop on a 16:9 clip with ±20 px horizontal jitter reports `minimumZoom <= 1.02` (borrowing existing horizontal margin instead of zooming 108%).
  - **Timeline cut recalculation:** Deleting a 1-second violent bump at the start of a clip reduces `solution.minimumZoom` by **≥ 0.08** without triggering a second Vision analysis (`cacheHit == true`).
  - **Rolling shutter:** On the synthetic skew fixture, `rollingShutter = .medium` reduces vertical-edge slant error by **≥ 50%**.
  - **Preview vs export parity:** Rendered preview frame (`GradeEngine.render`) and exported frame (`ProductionExport.run`) at the same edited time match within **PSNR ≥ 42 dB**.
- **Performance measurements:** Assert analysis throughput **≥ 100 fps** on 720p `Lavender-Rec709.mp4` on Apple silicon, solver execution **< 5 ms** for a 18,000-frame synthetic track (10 min @ 30 fps), and cache reload **< 5 ms**.
- **UI & tutorial checks:**
  - `ui screenshot --page picture --file Samples/Extra/Pacific-Arena-Cove-Stereo.mp4` confirms Stabilisation controls and zoom readout layout, and with `cropEditing` active confirms the dashed safe-area guide in `CropOverlay`.
  - `tutorial verify stabilise` passes all steps.

---

## Stages

1. **Stage 1 — Data model, `StabilisationSolver`, and synthetic math tests:** Add `Stabilisation.swift` and `StabilisationSolver.swift` (Gaussian smoothing, Tripod lock, exact 4-corner crop-to-fill zoom solver, crop-margin reuse, soft border clamping, timeline segment partitioning). Verify all math invariants purely in Swift tests.
2. **Stage 2 — Vision `StabilisationAnalyzer` + `AnalysisCache` integration:** Implement `StabilisationAnalyzer.swift` using `VNHomographicImageRegistrationRequest` with translational fallback, scene-cut detection, cancellation, progress reporting, and `AnalysisCache` persistence (`Plans/00-ml-foundation-NEXT.md`).
3. **Stage 3 — `GradeEngine` & `VideoExport` rendering pipeline:** Wire `StabilisationSolution` into `GradeEngine.render`, `Viewer.swift`, `VideoExport.swift`, and `ProductionExport.swift` using exact rational source `CMTime` mapping; verify preview/export parity and zero black borders.
4. **Stage 4 — Rolling-shutter strip shear estimation & Metal `CIWarpKernel`:** Add horizontal-band optical flow (`VTOpticalFlowConfiguration` / `VNGenerateOpticalFlowRequest`), MAD outlier rejection, linear shear fit, and `CIWarpKernel` pre-warp.
5. **Stage 5 — App UI, `CropOverlay` safe-area guide, History, Automation, and Recipes:** Build `StabilisationControls.swift`, connect `BackgroundJobs`, `EditHistory`, `AutomationWorkflow`, `PortableEditRecipe`, `LibrarySnapshot`, and `BatchPanel`.
6. **Stage 6 — CLI contract & guided tutorial:** Implement `picture stabilize`, `edit recipe` support, `ui action stabilize`, and `stabilise` tutorial in `TutorialGuide.swift`.

---

## Risks and open questions

- **Large moving foreground objects fooling global registration:** Vision's `VNHomographicImageRegistrationRequest` registers dominant visual content; if a person walks directly across 70% of the lens, registration can briefly track the person rather than the background. Mitigation: detect sudden registration velocity spikes against neighbors and clamp/blend confidence; future enhancement could mask foreground subjects using the subject mask from `Plans/00-ml-foundation-NEXT.md` / Vision segmentation before registration.
- **Extreme rolling-shutter wobble on ultra-wide lenses:** Linear vertical-strip horizontal shear corrects diagonal pan skew cleanly but cannot fix non-rigid 3D parallax wobble or vertical focal-length breathing. Document this clearly in the tooltip (`"Best for horizontal pan jello; severe lens wobble may need lower strength."`) and keep `Rolling Shutter` off by default.
- **Brush parity.** Transform the existing source-space brush matte with the same source-to-output geometry. Check preview and export at large stabilisation offsets and with legacy inverse masks.
- **Non-uniform zoom vs constant-per-segment zoom:** Constant zoom per timeline segment prevents distracting breathing zoom changes, at the cost of sizing the whole segment to its worst un-clamped bump. Soft border clamping (`maxZoom`) solves the outlier-bump case well; evaluate during Stage 1 testing whether a slow adaptive zoom option (like iMovie/Final Cut "InertiaCam") is ever needed.
