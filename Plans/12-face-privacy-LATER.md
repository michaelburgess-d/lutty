# Face Privacy & Redaction

Detect, track, and redact faces and manually selected regions across photos and video entirely on-device using Apple Vision, with an interactive Face Review Strip for per-person include/exclude decisions and one-click `"Blur faces on export"` integration on sharing presets and Batch exports. Face detection and tracking require zero model downloads on macOS 14+, run in a privacy-safe pipeline stage after grading and before text overlays, and guard against brief head-turn or occlusion leaks with bidirectional tracking and temporal hold padding.

## Experience

### Where it lives and why
- **Picture › Privacy** (`PicturePanel.swift`): A collapsible `InspectorSection(title: "Privacy", symbol: "eye.slash")` placed below `Depth Effects` (`Plans/11-depth-effects-NEXT.md`). Privacy redaction is a per-clip frame modification (not a color style), and placing it in **Picture** keeps the primary viewer and timeline visible while reviewing faces.
- **Export › Output Settings** (`ExportPanel.swift`): Adds a `Toggle("Blur faces on export", isOn: $workspace.exportBlurFaces)` directly alongside the existing `Toggle("Include Location", isOn: $workspace.exportLocation)` (line 206). When a sharing preset (`Instagram Feed`, `Instagram Story`, `YouTube 1080p`, `YouTube 4K`, `WhatsApp`, `WhatsApp 480p`) is active, a compact privacy pill summarizes the active state (`"3 faces redacted · 1 kept"` or `"Auto-blur all faces on export"` with a `Review Faces…` button that jumps straight to `Picture › Privacy`).
- **Batch** (`BatchPanel.swift`): Adds `Toggle("Blur faces on export", isOn: $workspace.batchBlurFaces)` right beside `Preset` and inside `sharedAdjustments`, allowing a user to batch-export a folder of family or street clips with automatic face redaction in one click.
- **Viewer overlay** (`PrivacyOverlay` mounted inside `previewCanvas` in `LuttyApp.swift`): When `Privacy` is expanded (or `Show Privacy Boxes` is enabled), displays crisp dashed outlines over every detected face — solid amber/red badge (`eye.slash`) for redacted people, subtle green outline (`eye`) for excluded/kept people — and lets the user click any face directly in the viewer to flip its redact/keep state or drag a manual redaction box/oval.
- **Video timeline indicator** (`TimelineEditor.swift`): Shows redaction coverage along the top edge of the cut strip plus small amber tick marks where a new face first appears or where tracking confidence dropped and deserves a quick check.

### Primary workflow (first click to export)
1. **Detect & redact in one click (0 MB download)**:
   - User opens a photo or video clip, switches to **Picture** (`⌘3`), expands **Privacy**, and clicks `Detect Faces`.
   - On a still, Apple Vision detects faces and face contours in **< 60 ms**; on video, Lutty detects faces on the current frame immediately and starts a background track across the clip (progress inline and in `BackgroundJobs`, cancellable).
   - **Privacy-first default**: Every detected face starts **Redacted** (`included = true`) so accidental publication of a bystander never happens by default.
2. **Review Strip (per-person include / exclude)**:
   - A horizontal **Face Review Strip** appears inside **Privacy** showing one square crop thumbnail per clustered person (`Person 1`, `Person 2`, `Person 3`…), sorted by screen time / size.
   - Each thumbnail carries a clear status badge: `Blur` (accent/redacted, default) or `Keep` (dimmed border with green checkmark).
   - **Hovering** a thumbnail highlights that person in the viewer (or jumps preview hover indicator if on screen).
   - **Clicking** a thumbnail toggles the reviewed continuous track between `Blur` and `Keep`. Across cuts, a suggested identity match requires separate confirmation for each track before Keep applies (with instant viewer update).
   - **Double-clicking** a thumbnail seeks the video playhead to the frame where that person is largest and clearest.
   - **Right-clicking** a thumbnail offers quick actions: `Keep Only This Person` (one-click "keep my subject, blur all bystanders"), `Redact Everyone Else`, `Jump to First Appearance`, `Jump to Low-Confidence Frames`, and `Split Track at Playhead` (in case Vision merged two people across a cut).
3. **Style & Manual Regions**:
   - User picks redaction `Style` (`Blur`, `Pixelate`, `Solid Fill`), tunes `Strength` (blur radius / mosaic block size), `Padding` (expands tight oval/box to cover ears/hairline/chin), and `Feather` (soft vs hard edge).
   - If a reflected face in a mirror, a steep profile turn, a name badge, or a screen was missed, user clicks `+ Add Region`, drags an oval or rectangle in the viewer, and (on video) clicks `Track Region` to follow it with `VNTrackObjectRequest`.
4. **Sharing Preset / Export**:
   - User switches to **Export** (`⌘5`), selects e.g. `Instagram Story` or `WhatsApp`.
   - `Output Settings` shows `Blur faces on export` enabled (reflecting the clip's privacy edits, or auto-detecting if turned on directly in Export), plus a gentle reminder if `Include Location` is still on (`"Location metadata is still enabled"` with a one-click `Turn Off` link).
   - Clicking `Export` renders redaction directly into the exported image/video frames (never as reversible metadata), so the encoder receives the reviewed masked pixels.

### Secondary workflows
- **One-click "Share safely" straight from Export (no Picture detour)**: User opens a clip, goes straight to **Export** (`⌘5`), picks `WhatsApp` or `Instagram Feed`, toggles `Blur faces on export` on, and clicks `Export`. Lutty detects and tracks all faces during export preparation and blurs them automatically; `Export Queue` confirms `"Exported · 4 faces blurred"`.
- **Keep family / blur strangers on a street clip**: User clicks `Detect Faces`, right-clicks their partner's thumbnail in the Review Strip, chooses `Keep Only This Person`, scrubs any amber low-confidence ticks on the timeline, and exports.
- **Batch privacy export**: User selects 30 clips/photos in **Batch** (`⌘6`), turns on `Blur faces on export`, picks `Instagram Feed`, and clicks `Export Batch`. Each file with existing per-face exclusions honors them; untouched files redact all detected faces automatically.
- **CLI-driven**: Headless scripts run `privacy detect`, `privacy exclude --person 1`, `privacy set --style pixelate`, or pass `--settings '{"blurFaces":"true"}'` to `export run` / `batch`.

### Exact controls, states, shortcuts, and mockups

```text
▼ Privacy                                             [Boxes: On]
  [ Detect Faces ]  [ + Add Region ]             [ Clear All ]
  On-device · Tracked 240/240 frames · 3 redacted, 1 kept

  Review Strip (click to toggle Keep / Blur · right-click for more)
  ┌────────┐ ┌────────┐ ┌────────┐ ┌────────┐
  │ [face] │ │ [face] │ │ [face] │ │ [face] │  ▸
  │  Keep  │ │  Blur  │ │  Blur  │ │  Blur  │
  │   ✓    │ │  [⊘]   │ │  [⊘]   │ │  [⊘]   │
  └────────┘ └────────┘ └────────┘ └────────┘
   Person 1   Person 2   Person 3   Person 4
   00:00–08s  00:01–06s  00:03–08s  00:04–05s

  Style      [ Blur  |  Pixelate  |  Solid ]
  Strength   [━━━━━━━━━━━━━━━●━━━━]   75%  [↺]
  Padding    [━━━━━━━●━━━━━━━━━━━━]  +18%  [↺]
  Feather    [━━━━━●━━━━━━━━━━━━━━]   20%  [↺]
  Shape      [ Oval  |  Rounded Box ]

```

In **Export › Output Settings** (`ExportPanel.swift`, beside `Include Location`):
```text
  [✓] Include Location
  [✓] Blur faces on export          3 redacted · 1 kept  [Review…]
      ⓘ Location metadata is still included. [Strip Location]
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Accessibility name |
|---|---|---|---|---|
| `Detect Faces` button | `Privacy` top row | Ready | `"Find and track faces on this Mac so you can blur or keep each person."` | `"Detect faces for privacy"` |
| `+ Add Region` button | `Privacy` top row | Ready | `"Draw a custom oval or box to redact anything else (profiles, screens, plates)."` | `"Add manual privacy region"` |
| `Boxes` toggle | `Privacy` header trailing | `On` while `Privacy` open | `"Show outlines around detected faces in the viewer."` | `"Show privacy detection boxes"` |
| Review Strip thumbnail | Horizontal scroll strip | All detected faces set to `Blur` | `"Click to switch between Blur and Keep. Double-click to jump to this person."` | `"Person <N>, <Blur or Keep>, <time range>"` |
| `Style` segmented picker | Below Review Strip | `Blur` | `"Choose how redacted regions are obscured."` | `"Privacy redaction style"` |
| `Strength` slider | Below `Style` | `0.75` (25%–100% floor so redaction stays unreadable) | `"Blur intensity or pixel block size."` | `"Redaction strength"` |
| `Padding` slider | Below `Strength` | `0.18` (0%–60%) | `"Expand each mask around the face contour for safer coverage."` | `"Privacy mask padding"` |
| `Feather` slider | Below `Padding` | `0.20` (0%–50%, disabled for `Pixelate`) | `"Soften the outer edge of blurred or solid masks."` | `"Privacy mask feather"` |
| `Shape` picker | Below `Feather` | `Oval` (faces) / `Rounded Box` (plates) | `"Use a tight face oval or a rounded rectangle."` | `"Privacy mask shape"` |
| `Blur faces on export` toggle | `ExportPanel` `Output Settings` & `BatchPanel` | `false` (auto-reflects `true` when active clip has Privacy enabled; configurable per sharing preset in Settings) | `"Automatically detect and blur faces when exporting."` | `"Blur faces on export"` |

**States:**
- **Idle**: Privacy disabled; zero Vision/Core ML work on load.
- **Detecting / Tracking**: Inline determinate progress bar (`"Tracking faces 112 / 240 frames"`) + Cancel (mirrored in `BackgroundJobs`). Faces appear in the Review Strip progressively as they are discovered.
- **Ready**: `"On-device · 3 redacted, 1 kept"` (still) or `"Tracked 00:00–00:08.00 · 3 redacted, 1 kept"` (video).
- **No faces found**: `"No faces detected in this clip. Use + Add Region to blur an area manually."` (Never blocks export.)
- **Low-confidence warning**: If a tracked person hits steep profile/occlusion where Vision confidence drops, show an amber badge on that person's thumbnail (`"2 uncertain frames"`) and amber ticks on the timeline so the user can inspect and verify zero leaks before exporting.
- **Stale**: If source media changes or timeline trims expose unanalyzed frames, shows `"Needs re-track before export · [Update Tracks]"`.

**Shortcuts (`Shortcuts.swift`, `.picture` scope):**
- `togglePrivacyOverlay` — unassigned (toggles face bounding-box outlines when in Picture).
- `addPrivacyRegion` — no bare-key default (available in Shortcuts customization to avoid clashing with crop/zoom keys).

### History, Automation, Batch, Export, Tutorials, and Settings
- **History (`EditHistory`)**: Privacy edits live on `Grade.privacy: PrivacyEdits?` (or `LibrarySnapshot.Edit.privacy`), recorded under a new `.picture` sub-field `Field.privacy` so toggling a person (`"Keep Person 1"`, `"Blur Person 2"`), adding a manual region (`"Add Privacy Region"`), and adjusting `Strength`/`Padding` undo/redo cleanly without re-running face detection (tracks remain cached in `PrivacyTrackStore`).
- **Automation (`AutomationWorkflow`)**: Add `.init("privacy", \.privacy)` capturing `enabled`, `style`, `strength`, `padding`, `feather`, `shape` (stripping file-specific person IDs and manual regions on cross-file replay so replaying `"Social Privacy Blur"` runs fresh face detection on every clip).
- **Batch (`BatchPanel`)**: `batchBlurFaces` applies the user's default privacy style to every file in the batch (respecting per-file Review Strip exclusions if a file was already reviewed in Picture).
- **Export (`ProductionExport`)**:
  - `ExportTarget` sharing presets (`instagram-feed`, `instagram-story`, `youtube-1080p`, `youtube-4k`, `whatsapp`, `whatsapp-480p`) expose a user preference in **Settings › Export** (`"Default Blur Faces on sharing presets"` — off by default so existing exports never surprise users, opt-in once for users who always publish anonymized street/family footage).
  - If `exportBlurFaces` is true and a clip has unanalyzed frames, `ProductionExport.Plan.warnings` reports `"Faces will be detected and blurred before encoding"` and executes tracking prior to encoding.
  - Export refuses to silently skip redaction if detection fails: if a clip has `privacy.enabled == true` or `exportBlurFaces == true` and Vision throws an unexpected error, export aborts with a clear privacy-safety error rather than writing an unredacted file.
- **Help Tutorials (`TutorialGuide`)**: Add a short tutorial entry once a CC0 portrait/video sample is bundled (`"Blur Faces for Sharing"`, symbol `"eye.slash"`).
- **Settings › Models** shows the built-in `apple-vision` entry from plan 00.

### Latency targets & slow-machine behaviour
- Still face detection + landmarks (`VNDetectFaceRectanglesRequest` + `VNDetectFaceLandmarksRequest`): **< 50 ms** on M1–M4; **< 180 ms** on Intel Mac.
- Video face detection + tracking throughput (keyframe detect every 5 frames + `VNTrackObjectRequest` between keyframes at 720p analysis scale): **≥ 40 fps** on M1–M4 (a 10 s 30 fps clip tracks in ~7 seconds); **≥ 15 fps** on Intel Mac.
- Viewer rendering overhead of `Blur` / `Pixelate` / `Solid Fill` per frame: **< 2 ms** (GPU Core Image kernels).
- On slow machines or long clips (> 2 min), tracking runs at 640 px analysis short edge with keyframe interval adaptive (every 6–8 frames on low-motion spans, tightening to every 2 frames when face velocity > 3% frame width/frame).

## Model and platform

| Capability | Engine / Model | Primary Source | Licence | Size | Format & Conversion | Compute Units | Speed (Apple Silicon) | Min macOS | Fallback |
|---|---|---|---|---|---|---|---|---|---|
| **Face detection** | Apple Vision `VNDetectFaceRectanglesRequest` (Rev 3) | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vndetectfacerectanglesrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision (`VNFaceObservation` with `boundingBox`, `roll`, `yaw`, `pitch`) | ANE / GPU (configured via `setComputeDevice(_:for:)`, avoiding deprecated `usesCPUOnly`) | ~8–20 ms / frame *(benchmark in Stage 1)* | macOS 12.0+ (Rev 3) / Lutty min macOS 14.0+ | Multi-scale rotated pass (±30° roll) if initial pass misses tilted faces |
| **Tight face oval** | Apple Vision `VNDetectFaceLandmarksRequest` (Rev 3) | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vndetectfacelandmarksrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision (`inputFaceObservations`, returns `faceContour` polygon) | ANE / GPU | ~5–12 ms / frame (only on keyframes with faces) | macOS 10.15+ (Rev 3) | Rotated ellipse fitted to `VNFaceObservation.boundingBox` + `roll` when face is too small (< 32 px) for landmarks |
| **Video object tracking** | Apple Vision `VNTrackObjectRequest` (Rev 2) + `VNSequenceRequestHandler` | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vntrackobjectrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision (`.accurate` tracking level) | ANE / GPU | ~2–6 ms / tracked box / frame *(benchmark in Stage 2)* | macOS 10.15+ (Rev 2) | Optical-flow / Kalman box prediction across brief occlusions |
| **Person re-identification (Review Strip clustering)** | Apple Vision `VNGenerateImageFeaturePrintRequest` | [Apple Developer Docs](https://developer.apple.com/documentation/vision/vngenerateimagefeatureprintrequest) | System framework (Apple SDK) | 0 MB (built-in) | Native Vision (cosine/Euclidean distance on aligned face crops) | ANE / GPU | ~4–10 ms per unique track | macOS 10.15+ | Spatial IoU + color histogram clustering |

Automatic plate detection is an optional follow-up requiring the owner’s approval. The initial release covers plates via **Add Region** and tracking.

## Implementation

Keep generated mattes, depth maps, privacy tracks and tracker input in oriented, clean-aperture source coordinates. Warp generated masks, depth and privacy geometry with the same source-to-output transform as the picture, then crop. Viewer clicks invert that transform to create source prompts. Existing Brush and Inverse Brush strokes use the full source extent, as in the current brush canvas. Preserve that framing and legacy mask values. Add refinement strokes in source coordinates and project the finished matte with the picture. Changing crop, zoom or stabilisation invalidates derived render work while retaining source analysis.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs privacy.tracks, the backend ID and version, and parameters covering source PTS/range and Vision and tracking revisions; retain user exclusions in edits. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### Render pipeline placement (`Grade.swift` & `ProductionExport.swift`)
```text
  Source Frame
      │
      ├──► [Analysis tap (offline / cached)]
      │       Neutral Rec.709 preview (LogRendering.neutral) for S-Log3/RAW inputs
      │       → Vision Face Detection / Landmarks / Tracking
      │       → Cached per-frame tracks in PrivacyTrackStore
      │
      ▼
  1. Scene rendering / Normalize + Auto
  2. Depth effects (Plan 11, scene-linear)
  3. `adjustPicture` (noise reduction, picture controls, sharpen, vignette)
  4. `grade.look` + `applyStyleLayers` (creative LUTs & smart masks)
      │
  5. ► PRIVACY REDACTION (`applyPrivacyRedaction`, full source coordinates) ◄
      • Runs AFTER creative color & sharpen so LUTs/contrast/sharpen can never
        partially invert blur or reveal pixelation edges.
      • Runs BEFORE crop so a face straddling the crop edge is still detected and
        redacted cleanly without edge leaks.
      • Runs BEFORE `compositeText` so captions, subtitles, and watermarks stay crisp.
      │
  6. Crop to `crop` & translate to origin
  7. `compositeText`
  8. Downscale / Export encoder (unblurred source pixels never leave step 5)
```

### Video tracking & anti-leak design (`FacePrivacyTracker.swift`)
A single missed frame in a 30 fps clip creates a visible flash of an unblurred face. Sampling can miss an appearance entirely between detections. Show which spans were sampled. Before unattended privacy export, run detection on every delivered frame and flag coverage errors for review. Successful detection can still miss faces. Tracking uses four layers:
1. **Bidirectional keyframe detection + tracking**:
   - Run `VNDetectFaceRectanglesRequest` (Rev 3) on keyframes every 5 frames (and on every detected shot-cut boundary from `TimelineEdits` / histogram cut detector) + `VNDetectFaceLandmarksRequest` (Rev 3) on detected faces for `faceContour` ovals.
   - Run `VNTrackObjectRequest` (Rev 2, `.accurate`) forward and backward between keyframes; fuse forward/backward boxes by confidence-weighted average, taking the **union bounding box** when forward and backward diverge slightly so the face stays covered.
   - Adaptive keyframe density: if any face moves > 3% of frame width between frames or `yaw` exceeds `±45°`, automatically step down keyframe interval to every 2 frames on that span.
2. **Temporal hold padding (anti-flash)**:
   - When a face track disappears mid-shot (not at a shot cut and not exiting a frame border within 4% margin), hold the last Kalman-extrapolated mask for **±3 frames** (100 ms at 30 fps) with `isLowConfidence = true` and flag a timeline review tick. This covers brief blink-speed head turns, passing hands, or motion blur.
3. **Person clustering across occlusions & cuts**:
   - Extract an aligned 128×128 face crop from the highest-sharpness, most-frontal (`|yaw|` minimal) frame of each tracklet.
   - Compute `VNGenerateImageFeaturePrintRequest` feature print per tracklet and cluster tracklets with feature distance below threshold (`0.55`, calibrated in Stage 2) into a single `PrivacyPerson` entry in the Review Strip.
   - Store the best crop thumbnail in the analysis cache for instant Review Strip rendering.
4. **Irreversible-grade redaction kernels (`PrivacyRedaction.swift`)**:
   - **Blur**: Scale Gaussian sigma to each face's own size (`sigma = max(12.0, faceShortEdgePx * (0.14 + 0.22 * strength))`), clamped to region bounds before `CIGaussianBlur` and composited with the padded feathered oval/rounded-rect mask. Scaling to face size guarantees a close-up 600 px face gets strong blur while a distant 50 px face doesn't bleed across the whole street.
   - **Pixelate**: `CIPixellate` with `inputScale = max(6.0, faceShortEdgePx / lerp(8.0, 3.5, strength))` (yielding ~4–8 coarse blocks across the face width regardless of resolution) and slight random phase jitter (`±0.25` block) per track so multi-frame super-resolution attacks across video frames cannot reconstruct facial details.
   - **Solid Fill**: Flat neutral dark/mid charcoal (`#1C1C1E`) or user-picked swatch inside the padded oval/rounded-rect mask.

### Core types and files to add (`Sources/LuttyCore/`)
1. **`PrivacyEdits.swift`**:
   - `public enum PrivacyRedactionStyle: String, Codable, CaseIterable, Sendable` — `blur`, `pixelate`, `solid`.
   - `public enum PrivacyRegionShape: String, Codable, CaseIterable, Sendable` — `oval`, `roundedBox`.
   - `public enum PrivacyEntityKind: String, Codable, CaseIterable, Sendable` — `face`, `manual`.
   - `public struct PrivacyEntityDecision: Codable, Equatable, Identifiable, Sendable` — `id: UUID`, `kind: PrivacyEntityKind`, `label: String` (`"Person 1"`), `redacted: Bool = true`, `styleOverride: PrivacyRedactionStyle? = nil`, `firstSeenTime: Double`, `lastSeenTime: Double`, `lowConfidenceTimes: [Double]`.
   - `public struct ManualPrivacyRegion: Codable, Equatable, Identifiable, Sendable` — `id: UUID`, `shape: PrivacyRegionShape`, `normalizedRect: CGRect`, `roll: Double = 0`, `anchorTime: Double?`, `tracked: Bool = false`, `startTime: Double?`, `endTime: Double?`.
   - `public struct PrivacyEdits: Codable, Equatable, Sendable` — `enabled: Bool = false`, `style: PrivacyRedactionStyle = .blur`, `strength: Double = 0.75`, `padding: Double = 0.18`, `feather: Double = 0.20`, `shape: PrivacyRegionShape = .oval`, `entities: [PrivacyEntityDecision] = []`, `manualRegions: [ManualPrivacyRegion] = []`, `var isIdentity: Bool`.
2. **`FacePrivacyDetector.swift`**:
   - Actor running `VNDetectFaceRectanglesRequest` (Rev 3), `VNDetectFaceLandmarksRequest` (Rev 3), `VNGenerateImageFeaturePrintRequest`.
   - Neutral-rendered Rec.709 tap for S-Log3 / RAW inputs so low-contrast log skin tones still detect reliably.
3. **`FacePrivacyTracker.swift`**:
   - Cancellable background tracker implementing bidirectional `VNTrackObjectRequest` (Rev 2), adaptive keyframe re-detection, shot-cut awareness, ±3-frame occlusion hold, and feature-print clustering into `[PrivacyEntityDecision]`.
   - Also tracks `ManualPrivacyRegion` boxes via `VNTrackObjectRequest`.
4. **`PrivacyTrackStore.swift`**:
   - Integrates with `Plans/00-ml-foundation-NEXT.md` analysis cache.
   - Very lightweight storage: per-frame face and manual tracks are vector geometry (`[FrameObservation]` containing `entityID`, normalized `CGRect`, `roll`, optional 12-point contour polygon, `confidence`), NOT per-frame bitmaps!
   - **Memory & disk budget**:
     - 10 faces × 1,800 frames (60 s @ 30 fps) ≈ **1.2 MB** raw JSON/binary (~250 KB LZ4 compressed) — orders of magnitude smaller than bitmap masks.
     - Review Strip thumbnails: 128×128 JPEG (~8 KB each, max 64 people cached ≈ 512 KB RAM).
5. **`PrivacyRedaction.swift`**:
   - Core Image compositor `applyPrivacyRedaction(_:observations:edits:extent:)` rendering resolution-independent ovals/rounded rects (`CIImage` vector rasterization via `CGContext` cached per-frame mask or SDF `CIColorKernel` for sub-millisecond GPU speed with zero CPU allocations), applying `Blur`, `Pixelate` (with per-track phase offset), or `Solid Fill`.
   - Using an analytic signed-distance-field (SDF) Metal `CIColorKernel` for rotated ovals and rounded boxes (evaluating up to 32 active regions per frame in one GPU pass) avoids CPU bitmap rasterization completely and scales identically to 4K/8K exports.

### Files to change (existing types and functions)
- **`Sources/LuttyCore/Grade.swift`**:
  - Add `public var privacy: PrivacyEdits? = nil` to `Grade` (optional so existing persisted grades decode cleanly).
  - Invoke `applyPrivacyRedaction(...)` right after `applyStyleLayers` and before `cropped(to: crop)` / `compositeText`.
- **`Sources/LuttyCore/ProductionExport.swift`**, **`VideoExport.swift`**, **`StillExport.swift`**:
  - Add `public var blurFaces: Bool = false` to `ExportSettings` / `ProductionExport.Request`.
  - During export preparation, if `grade.privacy?.enabled == true || request.blurFaces`:
    - Ensure `PrivacyTrackStore` has tracks for the exported frame range (auto-detecting and redacting all detected faces if the clip has no `PrivacyEdits` yet).
    - Fail closed (abort export with explicit error) if detection/tracking fails while privacy redaction is requested.
- **`Sources/LuttyCore/EditHistory.swift`**, **`AutomationWorkflow.swift`**, **`PortableEditRecipe.swift`**, **`Shortcuts.swift`**:
  - Add `Field.privacy` in `EditHistory.swift` with labels (`"Detect Faces"`, `"Keep Person"`, `"Blur Person"`, `"Add Privacy Region"`, `"Privacy Style"`).
  - Add `privacy` to `AutomationStep` and `RecipeGroup.privacy` to `PortableEditRecipe` (stripping source-specific entity IDs and manual regions when saving a portable recipe).
  - Add `togglePrivacyOverlay` with no default to `Shortcuts.swift`.
- **`Sources/LuttyApp/LibraryStore.swift`**:
  - Add `public var privacy: PrivacyEdits? = nil` to `LibrarySnapshot.Edit`.
- **`Sources/LuttyApp/PicturePanel.swift`**, **`ExportPanel.swift`**, **`BatchPanel.swift`**, **`Viewer.swift`**, **`LuttyApp.swift`**, **`TimelineEditor.swift`**:
  - Add `InspectorSection(title: "Privacy", symbol: "eye.slash")` with the interactive `FaceReviewStrip` in `PicturePanel.swift`.
  - Add `Toggle("Blur faces on export", ...)` and sharing-preset privacy status pill beside `Include Location` in `ExportPanel.swift`.
  - Add `Toggle("Blur faces on export", ...)` in `BatchPanel.swift`.
  - Mount `PrivacyOverlay` in `LuttyApp.swift` (`previewCanvas`) for click-to-toggle faces and dragging manual regions; update `Viewer.Renderer.RenderKey` with `showPrivacyBoxes: Bool` and `privacyRevision: UInt64`.

## CLI contract

Consistent with `CLI.md` (`version: 1`, `ok`, `result` / `error`):

```sh
# Detect faces (with tracking for video)
lutty-cli --workspace "$session" privacy detect [--time 0.0]

# Inspect detected people and manual regions, counts, time spans, and low-confidence warnings
lutty-cli --workspace "$session" privacy status

# Include (blur) or exclude (keep) specific people by 1-based index or UUID
lutty-cli --workspace "$session" privacy exclude --person 1
lutty-cli --workspace "$session" privacy include --person 2,3
lutty-cli --workspace "$session" privacy keep-only --person 1

# Configure redaction style and mask geometry
lutty-cli --workspace "$session" privacy set --style blur|pixelate|solid \
  --strength 0.75 --padding 0.18 --feather 0.20 --shape oval|rounded-box

# Add or remove a manual redaction region (normalized x,y,w,h; optional track on video)
lutty-cli --workspace "$session" privacy region add --rect 0.62,0.40,0.12,0.08 \
  --shape rounded-box [--time 1.2] [--track]
lutty-cli --workspace "$session" privacy region clear

# Export with automatic face blurring enabled via export settings (matches ExportPanel toggle)
lutty-cli --workspace "$session" export run --preset instagram-story \
  --settings '{"blurFaces":"true","includeLocation":"false"}' "$scratch/story.mp4"
```

`edit recipe` JSON extension:
```json
{
  "privacy": {
    "enabled": true,
    "style": "blur",
    "strength": 0.75,
    "padding": 0.18,
    "feather": 0.20,
    "shape": "oval"
  }
}
```

Example `privacy status` JSON result:
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "enabled": true,
    "style": "blur",
    "framesTracked": 240,
    "entities": [
      {
        "index": 1,
        "id": "A1B2C3D4-...",
        "kind": "face",
        "label": "Person 1",
        "redacted": false,
        "firstSeen": 0.0,
        "lastSeen": 8.0,
        "lowConfidenceFrames": 0
      },
      {
        "index": 2,
        "id": "E5F6A7B8-...",
        "kind": "face",
        "label": "Person 2",
        "redacted": true,
        "firstSeen": 1.12,
        "lastSeen": 6.45,
        "lowConfidenceFrames": 2
      }
    ],
    "manualRegions": 0
  }
}
```

## Verification

- **Unit tests (`Tests/LuttyCoreTests/FacePrivacyTests.swift`)**:
  - `PrivacyEdits` Codable round-trip, backwards-compatible decoding of existing `LibrarySnapshot.Edit` JSON without `privacy`, `EditHistory` diff/undo labels, `AutomationStep` and `PortableEditRecipe` stripping of source-specific entity IDs.
  - SDF redaction kernel tests: verify `Blur`, `Pixelate`, and `Solid Fill` modify pixels inside the padded oval/box, leave pixels outside `padding + feather` untouched (`maxDelta < 1e-4`), and reduce high-frequency detail (Laplacian variance) inside a redacted synthetic checkerboard face region by **≥ 95%** for `Blur` (`strength = 0.75`) and produce ≤ 8 discrete luminance clusters across width for `Pixelate`.
  - Pipeline order test: verify a `TextOverlay` placed over a blurred region stays 100% sharp (`PSNR ≥ 50 dB` on text strokes vs unblurred control) while the face underneath is blurred, and that applying a high-contrast `StyleLayer` cannot recover detail inside a redacted face.
  - Insert a face only on the middle frame of a five-frame gap. Verify the decoded export redacts that ROI or the job explicitly stops for review. Mark one of two similar people on opposite sides of a cut Keep and verify the second stays blurred until reviewed.
  - Fail-closed export test: inject a mock failing detector while `blurFaces = true` and verify `ProductionExport` aborts with an error instead of writing an unblurred file.
- **Real media & fixture tests**:
  - Note: Existing bundled `Samples/` (`Sony-a7IV.ARW`, `SLog3-Cine-MovingChart.mp4`, `Sony-RX100V-Flower.ARW`, `Lavender-*.mp4`, `Pacific-Arena-Cove-Stereo.mp4`) contain zero human faces or vehicle licence plates.
  - Stage 1 adds two tiny CC0 / public-domain test fixtures under `Tests/Fixtures/Privacy/` (total < 1.5 MB):
    1. `two-people-portrait.jpg` (CC0 still with 2 clearly visible faces) — assert Vision detects exactly 2 faces, `keep-only --person 1` leaves Person 1 untouched (`PSNR ≥ 48 dB` on Person 1 ROI) and redacts Person 2 (`Laplacian variance drop ≥ 95%`), and `export frame` matches viewer preview (`PSNR ≥ 45 dB`).
    2. `walking-faces-3s.mp4` (CC0 3 s 720p clip with moving people) — assert frame-level recall **≥ 99%** on visible frontal/three-quarter faces (zero multi-frame unblurred flashes), Review Strip clusters into expected person count without fragmentation, and video export matches preview frames.
  - Regression test on bundled `Samples/Extra/Sony-RX100V-Flower.ARW` and `Samples/Media/SLog3-Cine-MovingChart.mp4`: verify zero false-positive face detections (`entities.count == 0`).
- **Performance tests**:
  - Still face detection < 60 ms on Apple silicon; 240-frame 720p video tracking ≥ 35 fps; `PrivacyTrackStore` RAM usage < 5 MB; redaction render pass < 3 ms/frame.
- **UI & layout checks**:
  - `lutty-cli ui inspect` and screenshot audit of `Picture › Privacy` (with 5 Review Strip thumbnails horizontally scrollable at 378 pt inspector width), `Export › Output Settings` (`Blur faces on export` + location warning), `BatchPanel`, and `PrivacyOverlay` boxes in the viewer.

## Stages

1. **Stage 1 — Vision still face detection & SDF redaction core**: Build `PrivacyEdits`, `FacePrivacyDetector` (`VNDetectFaceRectanglesRequest` Rev 3 + `VNDetectFaceLandmarksRequest` Rev 3 + neutral log tap), GPU SDF `PrivacyRedaction` (`Blur`, `Pixelate`, `Solid Fill`), wire into `Grade.swift` after `applyStyleLayers` and before crop/`compositeText`, add CC0 still fixture and `privacy detect|set|include|exclude|status` CLI commands.
2. **Stage 2 — Video tracking & person clustering**: Build `FacePrivacyTracker` (bidirectional `VNTrackObjectRequest` Rev 2, adaptive keyframes, shot-cut boundaries, ±3-frame occlusion hold, `VNGenerateImageFeaturePrintRequest` clustering) and `PrivacyTrackStore`, add CC0 video fixture and zero-flash recall tests.
3. **Stage 3 — Picture › Privacy UI, Review Strip & manual regions**: Build `PicturePanel` `Privacy` section, horizontal `FaceReviewStrip` (hover highlight, click toggle, double-click seek, right-click `Keep Only This Person`), `PrivacyOverlay` (viewer click-to-toggle + drag manual box/oval with tracking), timeline low-confidence ticks, `EditHistory`, and `LibraryStore` persistence.
4. **Stage 4 — Export presets, Batch & Automation integration**: Add `Blur faces on export` to `ExportPanel` (beside `Include Location`, with sharing-preset status pill & location metadata hint), `BatchPanel`, `ProductionExport` fail-closed auto-redaction, `AutomationWorkflow`, `PortableEditRecipe`, and `Settings › Export` preset default preference.

## Risks and open questions

**Optional later plate detection.** The community Topurrra card declares Apache-2.0 for its weights and reports RT-DETRv2 R18 COCO pretraining with roughly 3,000 Open Images V7 plate images for fine-tuning. Open Images documents CC BY 4.0 annotations, CC BY 2.0 image listings, and the need to check each image’s licence. The fine-tuning image manifest and held-out evaluation split are unpublished. The card’s roughly 79 MB ONNX graph and claimed hit rate establish an evaluation candidate. A fixed RGB 640×640 ONNX-to-PyTorch-to-Core ML export could be about 40 MB FP16, subject to macOS 14 graph and parity tests. Tech and data review found no qualified off-the-shelf replacement: Roboflow’s RF-DETR base is published separately from third-party plate fine-tunes. Reopen only with complete provenance or an internally trained checkpoint on cleared images, and validate recall over plate sizes, jurisdictions, motion and occlusion before exposing review-only suggestions. V1 has no model entry, flag or automatic plate promise. [Topurrra card](https://huggingface.co/Topurrra/rtdetr-license-plate-detection-onnx) · [PekingU base model](https://huggingface.co/PekingU/rtdetr_v2_r18vd) · [Open Images terms](https://storage.googleapis.com/openimages/web/download_v7.html) · [Roboflow RF-DETR](https://github.com/roboflow/rf-detr)

- **Steep profile / heavily occluded faces in video**: `VNDetectFaceRectanglesRequest` reliably detects frontal and three-quarter faces but can drop near-90° profiles or faces behind sunglasses/masks. Bidirectional `VNTrackObjectRequest` + ±3-frame hold covers short turns; longer side-profile walks rely on the timeline low-confidence indicator and manual `+ Add Region` with object tracking.
- **Feature-print person clustering across lighting/angle changes**: `VNGenerateImageFeaturePrintRequest` is a general visual embedding rather than a dedicated ArcFace biometric ID model (intentionally chosen to avoid shipping biometric face-recognition weights and to keep 0 MB download). Two shots of the same person under radically different lighting may occasionally appear as two Review Strip tiles (`Person 1` and `Person 3`), which is safe (both default to `Blur`) and mitigated by `Merge Selected` / `Split Track` context actions.
- **Privacy expectation vs preview performance**: Never offer a "fast skip" toggle that disables redaction on export, and ensure cached video thumbnails or `PreviewCache` entries reflect active privacy edits whenever `Privacy` is enabled (include `privacy.hash` in `PreviewCache.Key` so unredacted thumbnails are not served after redaction is turned on).
- **Audio/Speech PII out of scope**: This plan redacts visual faces (and optional licence plates) only; spoken names or audio bleeping belong in a separate audio feature if ever needed.
