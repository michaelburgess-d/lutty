# Batch Culling

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [67](67-media-library-and-culling-UI-NEXT.md) as UX-092–094, 210, 282. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

**Status (5 Dec 2026):** Stages 1–4 and expert-review hardening are built and verified headlessly. Marks live in `LibrarySnapshot.marks` with single-owner writes via `WorkspaceMarks`, startup gating (`@Published libraryMarksLoaded` until `saveEnabled`), undo through `EditHistory`, and P/X/U on Media and Batch. `Sources/LuttyCore/ML/Cull/` has `CullAnalyzer` (`CullAnalysis` v2: noise-compensated sharpness on eye-landmark/top-decile ROIs + bounded `nativeROISharpness` tie-break helper, per-channel & face-ROI exposure, `VNDetectFaceRectanglesRequest` Rev 3 yaw/pitch blink gates on primary faces, multiplicative blur/exposure gates, macOS 14 heuristic utility fallback, `VideoFrameTimeline`/`GradeEngine.videoFrame` log/HDR decode, `InputProfile`-keyed `media.cull` + shared raw `Float32` `"LFP1"` `media.feature-print` batched 32-entry cache writes over lock-free `BEGIN DEFERRED` reads), `CullGrouper` (EXIF/QuickTime-only `captureDate`, Accelerate `cblas_sgemm` visual clustering + multi-probe LSH for `N > 5,000` with legacy `NSKeyedArchiver` fallback), `CullBrowsing`, and `CullActions`. Media › Cull (`CullController`, `CullInspectorControls`, `CullOverlayView`, `MediaStackTile`), `.analysis` Jobs, `AppExportScope.picked`, Batch `Cull Folder…`/badges, `media cull` CLI, `ui action cull-mode`, and the `Cull a Shoot` tutorial are built. Deferred follow-ups: `Quality`/`Group` `MediaSort` options, synchronized zoom/pan in Compare Best, wiring `nativeROISharpness` into live burst tie-breaking, and real-footage tuning / live GUI verification (recorded in `OPEN_ISSUES.md`).

Find the sharpest, best-exposed, eyes-open shots across a folder of photos or video clips, collapse near-duplicate bursts into stacks with an automatic "Best in Group" pick, and review rapidly with keyboard-first Pick/Reject flags (`P`/`X`/arrows) that feed directly into Batch and Export. Culling runs 100% on-device using Apple's Vision framework and Accelerate with zero model downloads required, and persists Pick/Reject flags durably in the Lutty library (`library.sqlite`).

## Experience

Cull is a Media mode and uses the shared search field from plan 50. Switching to Cull keeps the search and marks. Its single-key shortcuts act only in Cull mode and outside text entry. Outside the active culling comparison, the viewer returns to the normal presentation.

### Where it lives and why

- **Media tab (`Sources/LuttyApp/MediaPanel.swift`, `Filmstrip.swift`, `Viewer.swift`):** Culling happens immediately after opening a shoot folder, before styling or cropping. Placing a **Browse | Cull** mode switcher at the top of the Media inspector turns the existing viewer + grid/filmstrip into a fast review station without adding a new top-level rail tab.
- **Batch tab (`Sources/LuttyApp/BatchBrowser.swift`, `BatchPanel.swift`):** Adds a **Cull Folder…** button in the Batch toolbar (switches to Media in Cull mode) and displays quality badges and group stacks when filtering by Mark (`Picks`, `Rejects`, `Unmarked`).
- **Right-click menus & Keyboard (`MediaPanel.swift`, `Filmstrip.swift`, `BatchBrowser.swift`, `Shortcuts.swift`):** Existing `MediaMarkMenu` (`Pick`, `Reject`, `Unmarked`) gains default single-key shortcuts (`P`, `X`, `U`) and group actions (`Pick Best in Group`, `Reject Others in Group`).
- **Jobs tray (`BackgroundJobs.swift`):** Folder analysis registers as a single cancellable background job (kind `.analysis`, per `Plans/00-ml-foundation-NEXT.md`) so the user can begin pressing `P`/`X` on early shots while the rest of the folder finishes scoring.

### Primary workflow (first click to export)

1. User opens a shoot folder (e.g., 180 RAW stills and 12 clips) in **Media** (`⌘1`).
2. User clicks **Cull** in the Media inspector mode switch (or presses `⌥C`).
3. Analysis starts automatically off the main actor using Apple Vision (`zero download`). A compact progress bar in the Cull header updates live (`Analyzing 64/192 · 14 groups`) and mirrors in the **Jobs** tray.
4. As scores arrive, near-duplicate bursts collapse into **Group Stacks** on the Media grid (`Filmstrip.swift` in `.grid` mode) and inspector grid, showing the top-ranked **★ Best** frame on top with a count pill (e.g. `5`).
5. User optionally clicks **Auto-Pick Best in Groups** to seed initial flags (each burst's highest-scoring shot becomes `.pick`, non-winners become `.reject`; undoable with `⌘Z` as one transaction) or **Reject Blurry & Utility** to hide screenshots, receipts, and out-of-focus frames.
6. User reviews in the main viewer using keyboard-first flow:
   - The subtle top-left viewer HUD shows `Score 8.6 · ★ Best in Group (1/5)` and only displays warning pills when an issue fires (`Blurry`, `Eyes closed`, `Overexposed`, `Underexposed`, `Utility`).
   - On portraits, a compact **Eye Loupe** strip (toggled with `F`, auto-shown when eyes-closed or soft-focus is detected on a face) shows 1:1 crops of up to 3 faces in the lower-right corner so focus and blinks are verifiable without zooming.
   - User presses `P` (Pick), `X` (Reject), or `U` (Unmark); with **Auto-Advance** enabled (default On in Cull mode), selection steps immediately to the next item (or next group stack). Left/Right arrows move freely; `⌥←`/`⌥→` step inside the current burst group.
7. User clicks **Select 38 Picks for Batch** (existing `workspace.selectPicksForBatch()` upgraded with live pick count) — or **Export 38 Picks…** (opens **Export** with `exportScope = .picked`) — and exports the final selects.

### Secondary workflows

- **Burst side-by-side comparison:** While viewing a frame in a burst group, pressing `⌥Space` (or clicking the **Compare Best** chip on the viewer HUD) toggles a 2-up split view comparing the current candidate against the group's `★ Best` frame at synchronized zoom/pan so the user can override the automatic pick with `P`.
- **Video take culling:** For clips in a folder, Lutty samples 5 representative frames (10%–90% of duration, applying S-Log3 base rendering for log footage) and scores sharpness, exposure, aesthetics, and face quality across the take; repeated takes of the same framing cluster into a burst stack so the user can pick the best take before cutting.
- **Batch-first review:** User opens **Batch** (`⌘6`), filters `Mark: Pick` (or clicks **Cull Folder…** to triage first), applies a saved recipe or automation workflow to the picks, and runs `Export Batch`.
- **CLI-driven automated cull:** A script runs `lutty-cli --workspace session.json media cull analyze` followed by `lutty-cli --workspace session.json media cull auto-pick`, then `lutty-cli --workspace session.json media cull reject-flagged --blurry --utility` and `lutty-cli --workspace session.json export batch --scope picked`.

### Exact controls, states, shortcuts, and mockups

#### Media inspector in Cull mode (`MediaPanel.swift`, ~378 pt wide)

```
┌────────────────────────────────────────────────────────┐
│ [📁] [+] [🕒]                      [⤢] [⚡] [↺]        │
│ [ Browse  |  ● Cull ]                [Stacks: On ▾]    │
│                                                        │
│ ┌────────────────────────────────────────────────────┐ │
│ │ Analyzed 192/192 · 28 groups · 11 flagged    [↻]   │ │
│ │ 38 Picks · 94 Rejects · 60 Unreviewed              │ │
│ └────────────────────────────────────────────────────┘ │
│ Filter: [All] [Unreviewed] [Picks] [Best] [Issues]     │
│ Sort:   Group ▾       Grouping: Tight | ● Normal | Loose│
│                                                        │
│ Quick actions (undoable):                              │
│ [ ★ Auto-Pick Best in Groups ]  [ ✕ Reject Flagged ]   │
│ ☑ Auto-advance on P / X          ☑ Show Eye Loupe      │
│                                                        │
│ [ 🚩 Select 38 Picks for Batch ]  [ ↗ Export Picks ]   │
│                                                        │
│ ┌──────────────────────┐ ┌──────────────────────┐      │
│ │ [thumb]    ★  [5] 🚩 │ │ [thumb]        ⚠Blur │      │
│ │ DSC04120 (+4)        │ │ DSC04125             │      │
│ └──────────────────────┘ └──────────────────────┘      │
└────────────────────────────────────────────────────────┘
```

#### Viewer HUD & Eye Loupe overlay (`Viewer.swift`, Cull mode only)

```
┌────────────────────────────────────────────────────────────────┐
│ [🚩 Pick] [8.6] [★ Best · 1 of 5] [⚠ Eyes closed]   [Compare]  │
│                                                                │
│                                                                │
│                        [ Main Photo / Clip ]                   │
│                                                                │
│                                            ┌───────┐ ┌───────┐ │
│                                            │ Face1 │ │ Face2 │ │
│                                            │ 1:1 ⚠ │ │ 1:1 ✓ │ │
│                                            └───────┘ └───────┘ │
└────────────────────────────────────────────────────────────────┘
```

| Control | Placement | Default | States | Shortcut | Tooltip (`OptionTooltip`) | Accessibility Name |
|---|---|---|---|---|---|---|
| Browse / Cull mode switch | Top of `MediaPanel` | `Browse` | `Browse`, `Cull` | `⌥C` (`.toggleCullMode`, scope `.media`) | `"Cull Mode"` · `"Review, group bursts, and pick your best shots with P and X."` | `"Media mode"` |
| Mark Pick / Reject / Unmark | Viewer HUD, tile context menus, keyboard | `.unmarked` | `.unmarked`, `.pick` (green flag), `.reject` (red xmark, dimmed tile) | `P` (`.markPick`), `X` (`.markReject`), `U` (`.clearMark`), scope `.asset` | `"Mark Pick"` / `"Mark Reject"` / `"Clear Mark"` | `"Mark Pick"` / `"Mark Reject"` / `"Clear Mark"` |
| Auto-Advance toggle | Cull inspector | `On` (in Cull mode only) | `On`, `Off` | — | `"Auto-Advance"` · `"Step to the next item immediately after pressing P or X."` | `"Auto-advance after marking"` |
| Stacks toggle | Cull inspector & Media Grid toolbar | `On` (in Cull mode) | `Grouped` (collapsed burst stacks), `Flat` | `G` (`.toggleGroupStacks`, scope `.media`) | `"Group Bursts"` · `"Stack near-duplicate shots and surface the best frame."` | `"Group burst stacks"` |
| Grouping sensitivity | Cull inspector (`LuttySegments`) | `Normal` (`d ≤ 0.45`) | `Tight` (`0.32`), `Normal` (`0.45`), `Loose` (`0.60`) | — | `"Burst Sensitivity"` · `"Adjust how tightly near-duplicate shots are grouped."` | `"Burst grouping sensitivity"` |
| Cull filter pills | Cull inspector | `All` | `All`, `Unreviewed`, `Picks`, `Rejects`, `Best in Group`, `Issues` | — | `"Filter Cull Results"` | `"Cull filter"` |
| Auto-Pick Best in Groups | Cull inspector | Enabled once ≥ 1 group exists | Idle, disabled (no groups), running | — | `"Auto-Pick Best in Groups"` · `"Marks the top-ranked shot in each burst as Pick and others as Reject. Undoable."` | `"Auto-pick best in groups"` |
| Reject Flagged | Cull inspector | Enabled when blurry/utility/eyes-closed items exist | Idle, menu: `Blurry & Utility` / `Blurry Only` / `Utility Only` / `Eyes Closed` | — | `"Reject Flagged"` · `"Marks shots with detected technical issues as Reject. Undoable."` | `"Reject flagged media"` |
| Viewer Cull HUD | Top-left of `Viewer` in Cull mode | Visible in Cull mode | Analysing (spinner), ready (score + issue chips), hidden (`I`) | `I` (`.toggleCullOverlay`, scope `.media`) | `"Toggle Quality Overlay"` | `"Cull quality overlay"` |
| Eye Loupe strip | Bottom-right of `Viewer` in Cull mode | Auto-visible when faces exist & toggle On | Hidden (no faces / off), 1–3 1:1 face crops with open/blink badge | `F` (`.toggleFaceLoupe`, scope `.media`) | `"Eye Loupe"` · `"Inspect faces at 100% to check eye focus and blinks."` | `"Face and eye loupe"` |
| Compare Best in Group | Viewer HUD trailing chip (shown for non-best burst members) | `Off` | `Off`, `2-Up` (side-by-side current vs group Best) | `⌥Space` (`.compareGroupBest`, scope `.media`) | `"Compare with Best"` · `"View this shot beside the top-ranked frame in its group."` | `"Compare with best in group"` |
| Select Picks for Batch / Export Picks | Cull inspector footer | Disabled when 0 picks | Shows live count (`"Select 38 Picks for Batch"`) | — | `"Select Picks for Batch"` · `"Open Batch with all picked items selected."` | `"Select picks for batch"` |

### Integration across Lutty

- **History (`EditHistory`):** Single-item marks (`P`/`X`/`U`) and bulk cull actions (`Auto-Pick Best in Groups`, `Reject Flagged`) record undoable transactions under `EditScope.media` (coalescing rapid single-item marks only if on the exact same item within 650 ms, so `⌘Z` cleanly undoes each accidental `X` or the entire bulk auto-pick in one step).
- **Library persistence (`LibraryStore`):** Pick/Reject flags move from `UserDefaults` (`WorkflowStore`) into `LibrarySnapshot.marks: [String: MediaMark]` persisted in `~/Library/Application Support/Lutty/library.sqlite` (migrating existing `UserDefaults` marks once on upgrade and keeping `WorkflowStore` as the live observable projection). Flags survive app restarts, folder re-opens, and file relinks (`relink(from:to:)`).
- **Automation (`AutomationWorkflow`):** Culling flags are selection/triage state, not per-pixel edits, so they are skipped during Automation recording (matching how navigation and hovering are skipped). Saved workflows replay cleanly on `--scope picked` in Batch.
- **Batch (`BatchBrowser`, `BatchPanel`):** `Select Picks for Batch` sets `workspace.batchSelection` to all `.pick` items and switches to `.batch`. `BatchBrowser` continues to filter by `MediaMark` and displays subtle `★` Best / warning icons on tiles when cull analysis is cached.
- **Export (`ExportPanel`):** Add `.picked = "Picked Media"` to `AppExportScope` (alongside `.current`, `.selected`, `.filtered`) matching CLI's existing `--scope picked` (`CLI.md`), so **Export Picks** works in one click from Media or Export.
- **Help tutorials (`TutorialGuide`):** Add a guided tutorial `Cull a Shoot` using the bundled `Samples/` + `Samples/Extra/` items (`tab:media` → `cull:enter` → `mark:pick` → `cull:select-picks`).
- **Settings (`LuttySettingsPanel.swift`):** Under **Settings › Models** (`Plans/00-ml-foundation-NEXT.md`), display `Batch Culling (Apple Vision)` as **Built-in · 0 MB** with macOS 15 Aesthetics status (`Available` on macOS 15+, `macOS 15+ required — using technical quality fallback` on macOS 14). Under **Settings › Keyboard Shortcuts**, expose `P`, `X`, `U`, `⌥C`, `G`, `F`, `I`, `⌥Space` in the `Media` group.

### Empty, failure, slow-machine states and "great" latency

- **Empty / single-item folder:** Cull mode still opens cleanly; burst grouping shows `"No burst groups detected"` and disables `Auto-Pick Best in Groups` while keeping sharpness, exposure, face, and aesthetics badges active.
- **macOS 14.x (Sonoma):** `VNCalculateImageAestheticsScoresRequest` is unavailable. Lutty uses the technical quality fallback formula seamlessly, hides the `Utility` filter chip, and shows one concise info tooltip (`"Aesthetics and utility detection require macOS 15 or later"`). No errors or dead buttons.
- **Corrupt / undecodable file:** Individual file failure marks that item `analysisFailed` with an inline warning icon and never stalls the folder job.
- **Slow / Intel / large 2,000-photo folder:** Analysis streams results per-item (updating visible viewport items first via priority queue — current selection and visible grid tiles analyze ahead of off-screen files!), uses embedded EXIF previews (`PreviewMedia.poster(longEdge: 1024)` instead of full RAW demosaic for stills — 10× faster on Sony ARW!), caps concurrent Vision handlers to 2, and caches results in `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`).
- **What "great" feels like:**
  - `P`/`X`/arrow keypress to next displayed image in Cull mode: **< 25 ms** (with 2-ahead prefetch in `RawPreviewCache` / poster cache).
  - Per-still Vision + technical analysis (at 1024 px embedded preview on Apple silicon): **~30–55 ms** (~20–30 stills/sec across 2 workers).
  - Burst clustering recomputation when dragging Tight/Normal/Loose sensitivity: **< 10 ms** for 2,000 items (pure vector distance on cached feature prints, zero re-inference).

## Model and platform

All culling signals use built-in Apple frameworks (Vision + Accelerate + Core Image) — **0 MB download, MIT/Apache third-party risk = none, 100% on-device**.

| Signal | API / Algorithm | Source URL | Licence | Min macOS | Compute | Speed Estimate (Apple Silicon) | Fallback |
|---|---|---|---|---|---|---|---|
| **Aesthetics & Utility** | `VNCalculateImageAestheticsScoresRequest` / `CalculateImageAestheticsScoresRequest` → `overallScore: Float` (`[-1, 1]`), `isUtility: Bool` | `https://developer.apple.com/documentation/vision/vncalculateimageaestheticsscoresrequest` · `https://developer.apple.com/documentation/vision/vnimageaestheticsscoresobservation` | Apple SDK (built-in) | **macOS 15.0+** | ANE | ~10–18 ms / image (1024 px) | On macOS 14.x: deterministic technical composite (sharpness + face quality + exposure balance); `isUtility = nil`. |
| **Face Capture Quality** | `VNDetectFaceCaptureQualityRequest` (`VNDetectFaceCaptureQualityRequestRevision3`) → `VNFaceObservation.faceCaptureQuality: Float?` (`[0, 1]`) | `https://developer.apple.com/documentation/vision/vndetectfacecapturequalityrequest` | Apple SDK (built-in) | **macOS 14.0+** (`Revision3`) | ANE | ~6–12 ms / image | Always available on Lutty's macOS 14+ target. |
| **Eyes-Closed / Blink** | `VNDetectFaceLandmarksRequest` (`VNDetectFaceLandmarksRequestRevision3`, `.constellation76Points`) → `leftEye` & `rightEye` `VNFaceLandmarkRegion2D` Eye Aspect Ratio (EAR) | `https://developer.apple.com/documentation/vision/vndetectfacelandmarksrequestrevision3` · `https://developer.apple.com/documentation/vision/vnfacelandmarks2d` | Apple SDK (built-in) | **macOS 10.15+** | ANE / CPU | ~5–10 ms / image (only run when ≥ 1 face detected) | Skipped cleanly when no faces or face height < 4% of frame / `|yaw| > 35°`. |
| **Near-Duplicate / Burst Feature Print** | `VNGenerateImageFeaturePrintRequest` (`VNGenerateImageFeaturePrintRequestRevision2`) → `VNFeaturePrintObservation.computeDistance(_:to:)` | `https://developer.apple.com/documentation/vision/vngenerateimagefeatureprintrequestrevision2` | Apple SDK (built-in) | **macOS 14.0+** (`Revision2`) | ANE | ~6–12 ms / image | Always available on macOS 14+. (If Plan 50 OpenCLIP embeddings exist, they are not required; Vision Revision 2 is primary so Culling never requires a download.) |
| **Sharpness / Blur** | Accelerate `vImage` Laplacian variance + Sobel gradient energy on 1024 px luminance (weighted 70% to primary face bounding box when faces exist, 30% frame-wide) | Apple Accelerate (`vImage`) | Apple SDK (built-in) | **macOS 14.0+** | CPU / AMX | ~2–4 ms / image | Always available. |
| **Exposure & Clipping** | `vImageHistogramCalculation_ARGB8888` 256-bin display-referred luminance histogram (with built-in S-Log3 `.standard` rendering for log clips) | Apple Accelerate (`vImage`) | Apple SDK (built-in) | **macOS 14.0+** | CPU | ~1–2 ms / image | Always available. |

*Note:* Speed numbers above are estimates based on Apple Silicon Vision benchmarks for 1024 px inputs and must be measured on target hardware in Verification.

### Composite Cull Score and Issue Thresholds

- **Normalized sub-scores** (all in `[0, 1]`):
  - `aestheticsNorm`: `(overallScore + 1.0) / 2.0` (macOS 15+).
  - `sharpnessNorm`: sigmoid-mapped Laplacian/Sobel energy relative to resolution (`isBlurry` when `< 0.28`, or face-region sharpness `< 0.30` when primary face height ≥ 8% of frame).
  - `exposureNorm`: `1.0 - max(clippedHighlightsPenalty, crushedShadowsPenalty, meanDeviationPenalty)`:
    - `isOverexposed` if `clippedHighlightsFraction (≥ 252/255) > 0.12` or `meanLuminance > 0.88`.
    - `isUnderexposed` if `crushedShadowsFraction (≤ 3/255) > 0.35` or `meanLuminance < 0.12`.
  - `faceNorm` (when faces present): mean of top-2 largest faces' `faceCaptureQuality`, penalized `−0.45` if any prominent frontal face (`height ≥ 0.04`, `|yaw| ≤ 35°`) has `eyesClosed` (EAR `< 0.16` for either eye or `< 0.19` for both eyes, with landmark `precisionEstimatesPerPoint` mean ≥ 0.4).
- **Composite score** (displayed as `0.0–10.0` in UI):
  - **macOS 15+ (with faces):** `0.35 * aestheticsNorm + 0.25 * sharpnessNorm + 0.30 * faceNorm + 0.10 * exposureNorm` (multiplied by `0.35` if `isUtility == true`).
  - **macOS 15+ (no faces):** `0.50 * aestheticsNorm + 0.35 * sharpnessNorm + 0.15 * exposureNorm` (multiplied by `0.35` if `isUtility == true`).
  - **macOS 14 fallback (with faces):** `0.35 * sharpnessNorm + 0.45 * faceNorm + 0.20 * exposureNorm`.
  - **macOS 14 fallback (no faces):** `0.65 * sharpnessNorm + 0.35 * exposureNorm`.

## Implementation

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs media.cull and media.feature-print, the backend ID and version, and parameters covering source sample positions, neutral input profile, Vision revisions and scoring schema. Share compatible feature prints with plan 50. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### New files to add

**`Sources/LuttyCore/ML/Cull/`:**
- `CullMetrics.swift` — `Codable`, `Sendable` value types:
  - `CullAnalysis` (`version: Int`, `aestheticsScore: Float?`, `isUtility: Bool?`, `sharpnessScore: Float`, `faceSharpnessScore: Float?`, `isBlurry: Bool`, `clippedHighlights: Float`, `crushedShadows: Float`, `meanLuminance: Float`, `isOverexposed: Bool`, `isUnderexposed: Bool`, `faces: [CullFace]`, `compositeScore: Float`, `featurePrintData: Data?`, `captureDate: Date?`).
  - `CullFace` (`boundingBox: CGRect`, `captureQuality: Float?`, `leftEyeEAR: Float?`, `rightEyeEAR: Float?`, `eyesClosed: Bool`, `yawDegrees: Float?`).
  - `CullIssue` (`blurry`, `eyesClosed`, `overexposed`, `underexposed`, `utility`) and `CullSensitivity` (`tight`, `normal`, `loose`).
- `CullAnalyzer.swift` — Actor running single-item analysis on stills and videos:
  - Decodes stills at 1024 px long edge via `PreviewMedia.poster(from:longEdge: 1024)` (avoiding full RAW demosaic while preserving orientation and color). For video clips, extracts 5 evenly spaced frames (10%, 30%, 50%, 70%, 90%) via `AVAssetImageGenerator`, applying `GradeEngine.renderScene` if `MediaFiles.input(for:)` is log, then aggregates top-2 frame scores and keeps the highest-scoring frame's feature print.
  - Batches Vision requests in a single `VNImageRequestHandler.perform([...])` call per image (`VNGenerateImageFeaturePrintRequest` Rev 2, `VNDetectFaceCaptureQualityRequest` Rev 3, and `#available(macOS 15, *) VNCalculateImageAestheticsScoresRequest`) so Vision shares the internal image pyramid; runs `VNDetectFaceLandmarksRequest` Rev 3 (`constellation76Points`) only when faces are found.
  - Computes `vImage` sharpness and exposure histogram directly on the decoded `CGImage` buffer.
  - Reads/writes results through `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) keyed using the shared cull analysis key above.
- `CullGrouper.swift` — Pure, deterministic burst/near-duplicate clustering:
  - Sorts items by `captureDate` (EXIF `DateTimeOriginal` / QuickTime creation date, falling back to file mtime).
  - Performs bounded-window single-linkage clustering (within ±60 s capture window, plus an optional visual-only pass for files without timestamps) using `VNFeaturePrintObservation.computeDistance(_:to:)` against `CullSensitivity` threshold (`0.32` / `0.45` / `0.60`), capping max cluster diameter (`1.25 × threshold`) so chains don't over-merge dissimilar frames.
  - Produces `[CullGroup]` (`id`, `members: [URL]`, `bestURL: URL`, `memberScores: [URL: Float]`) where `bestURL` is the highest `compositeScore` member.

**`Sources/LuttyApp/`:**
- `CullController.swift` — `@MainActor` observable controller owned by `Workspace`: manages `isCullMode`, `cullFilter`, `stacksEnabled`, `sensitivity`, `autoAdvance`, `showOverlay`, `showFaceLoupe`, `compareWithBest`, `expandedGroups: Set<UUID>`, live per-URL `CullAnalysis` dictionary, computed `[CullGroup]`, priority-ordered analysis task + `BackgroundJobs` entry, and 2-ahead prefetching.
- `CullOverlayView.swift` — Viewer HUD pill bar, 1:1 `FaceLoupeStrip` (cropped from the already-decoded viewer/preview image), and 2-up `CompareBestOverlay` when comparing against the group's Best frame.
- `CullInspectorControls.swift` — Cull header, progress, filter pills, sensitivity picker, quick undoable actions (`Auto-Pick Best in Groups`, `Reject Flagged`), and `Select Picks for Batch` / `Export Picks` footer used inside `MediaPanel.swift`.

### Existing files to change

| File | Changes |
|---|---|
| `Sources/LuttyApp/LibraryStore.swift` | Add `var marks: [String: MediaMark]? = nil` to `LibrarySnapshot` (backwards-compatible optional JSON field in `library.sqlite`). |
| `Sources/LuttyApp/WorkflowStore.swift` | Sync `marks` with `LibraryStore` on load/save (one-time migration from `UserDefaults` `lutty.workflow.v1` into `LibrarySnapshot.marks`), expose bulk `applyMarks(_ changes: [URL: MediaMark])` returning previous values for Undo. |
| `Sources/LuttyCore/EditHistory.swift` | Support undoable mark transactions (`EditHistoryMarkChange(media: URL, before: MediaMark, after: MediaMark)`) alongside grade transactions under `EditScope.media`, so `⌘Z`/`⇧⌘Z` and History panel undo/redo single `P`/`X`/`U` presses and bulk `Auto-Pick Best in Groups` / `Reject Flagged`. |
| `Sources/LuttyCore/Shortcuts.swift` | Assign default chords: `.markPick` → `P`, `.markReject` → `X`, `.clearMark` → `U`; add `.toggleCullMode` (`⌥C`, `.media`), `.toggleGroupStacks` (`G`, `.media`), `.toggleFaceLoupe` (`F`, `.media`), `.toggleCullOverlay` (`I`, `.media`), `.compareGroupBest` (`⌥Space`, `.media`), `.previousInGroup` (`⌥←`, `.media`), `.nextInGroup` (`⌥→`, `.media`). Guard new defaults in `ShortcutProfile.init(from:)` so user overrides win. |
| `Sources/LuttyApp/WorkflowActions.swift` | Update `markCurrent(_:)` to record an undoable mark transaction, persist to `LibraryStore`, and advance selection when `cull.isCullMode && cull.autoAdvance`. Add `autoPickBestInGroups()`, `rejectFlagged(_:)`, and `exportPicks()`. |
| `Sources/LuttyApp/MediaPanel.swift` | Add `Browse | Cull` mode switcher, embed `CullInspectorControls` when in Cull mode, add `Quality` and `Group` to `MediaSort`, render collapsible group stack tiles with `★` Best badge, stack count badge, and warning pill. |
| `Sources/LuttyApp/Filmstrip.swift` | In `grid(_:)` (and optionally filmstrip), render burst stacks with stacked-card edge styling, count badge, inline expand/collapse toggle, `★` Best icon, and Pick/Reject flag indicator; add `Pick Best in Group` / `Reject Others in Group` to tile `.contextMenu`. |
| `Sources/LuttyApp/Viewer.swift` | Mount `CullOverlayView` above the Metal canvas when `workspace.page == .media && workspace.cull.isCullMode`; support 2-up comparison rendering when `workspace.cull.compareWithBest` is active. |
| `Sources/LuttyApp/ExportPanel.swift` & `LuttyApp.swift` | Add `case picked = "Picked Media"` to `AppExportScope` so `Export Picks` works identically to CLI `--scope picked`; wire `cull: CullController` onto `Workspace` and pause background analysis during active video playback/export. |
| `Sources/LuttyApp/BatchBrowser.swift` | Add **Cull Folder…** toolbar button and show cached `★` / warning pills on `AssetTile`. |
| `Sources/LuttyCore/TutorialGuide.swift` | Add `.cull` tutorial guide (`Cull a Shoot`) with actions `cull:enter`, `mark:pick`, `cull:select-picks`. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift`, `UIActions.swift` | Add `media cull analyze|list|groups|auto-pick|reject-flagged` CLI commands and `cull-mode` / `mark` UI actions. |

### Caching, concurrency, and memory budgets

- **Caching:** Per-item `CullAnalysis` (including serialized `VNFeaturePrintObservation` ~8 KB for Rev 2) is cached in `AnalysisCache` (`Plans/00-ml-foundation-NEXT.md`) keyed using the shared cull analysis key above. Re-opening an already-analyzed 500-photo folder loads scores and recomputes burst groups in **< 100 ms**.
- **Concurrency:** `CullAnalyzer` runs at `.userInitiated` for the currently selected item + 2 adjacent items, and `.utility` (max concurrency 2) for the rest of the folder. Automatically pauses while `workspace.playing || workspace.exporting`.
- **Memory budget:** Each image decodes at 1024 px (`~4 MB` transient inside `autoreleasepool`). Cached in-memory `CullAnalysis` + `VNFeaturePrintObservation` for 2,000 items ≈ **18 MB**.

## CLI contract

Consistent with `CLI.md` (existing `media mark pick|reject|unmarked`, `media list --mark pick`, and `export batch --scope picked` remain unchanged and interoperate with these new commands):

```sh
lutty-cli --workspace "$session" media cull analyze [--scope all|filtered|selection] [--force]
lutty-cli --workspace "$session" media cull list [--filter all|unreviewed|picks|rejects|best|issues] [--sort quality|group|name]
lutty-cli --workspace "$session" media cull groups [--sensitivity tight|normal|loose]
lutty-cli --workspace "$session" media cull auto-pick [--sensitivity tight|normal|loose] [--overwrite] [--dry-run]
lutty-cli --workspace "$session" media cull reject-flagged [--blurry] [--utility] [--eyes-closed] [--exposure] [--overwrite] [--dry-run]
```

**JSON output (`media cull groups`):**
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "aestheticsAvailable": true,
    "sensitivity": "normal",
    "groupCount": 2,
    "groups": [
      {
        "id": "group-1",
        "best": "/abs/path/DSC04120.ARW",
        "members": [
          {
            "file": "/abs/path/DSC04120.ARW",
            "mark": "pick",
            "compositeScore": 0.86,
            "aestheticsScore": 0.72,
            "isUtility": false,
            "sharpnessScore": 0.91,
            "eyesClosed": false,
            "issues": []
          },
          {
            "file": "/abs/path/DSC04121.ARW",
            "mark": "reject",
            "compositeScore": 0.41,
            "aestheticsScore": 0.34,
            "isUtility": false,
            "sharpnessScore": 0.22,
            "eyesClosed": false,
            "issues": ["blurry"]
          }
        ]
      }
    ]
  }
}
```

## Verification

- **Unit tests (`Tests/LuttyCoreTests/BatchCullingTests.swift`):**
  - **Sharpness & Blur:** Apply `CIGaussianBlur(radius: 6.0)` to `Samples/Extra/Sony-RX100V-Flower.ARW`; verify sharp original scores `sharpnessScore ≥ 0.65` (`isBlurry == false`) and blurred copy scores `sharpnessScore ≤ 0.25` (`isBlurry == true`).
  - **Exposure:** Render `+3.5 EV` and `−3.5 EV` copies of `Samples/Media/Sony-a7IV.ARW`; verify `isOverexposed == true` and `isUnderexposed == true` respectively, while normal exposure has neither flag.
  - **Eye Aspect Ratio (EAR):** Synthetic landmark geometry tests verifying open eyes (`EAR ≈ 0.30` → `eyesClosed == false`), closed eyes (`EAR ≈ 0.10` → `eyesClosed == true`), extreme yaw (`|yaw| = 50°` → ignored), and tiny background faces (`height = 0.02` → ignored).
  - **Burst grouping (`CullGrouper`):** Feed `Lavender-Rec709.mp4`, `Lavender-SLog3-Cine-Derived.mp4`, and `Pacific-Arena-Cove-Stereo.mp4` (plus a synthetic blurred duplicate of `Sony-RX100V-Flower.ARW`); verify the two Lavender clips group together separate from Pacific Cove, and the sharp Flower still beats its blurred duplicate as `bestURL`.
  - **Aesthetics (`#available(macOS 15, *)`):** Verify `VNCalculateImageAestheticsScoresRequest` returns finite `overallScore` in `[-1, 1]` on `Sony-RX100V-Flower.ARW` and flags a synthetic black-text-on-white receipt/document fixture as `isUtility == true` (skipping cleanly on macOS 14 with fallback verification).
  - **Library persistence & Undo:** Verify marks round-trip through `LibraryStore` (`library.sqlite`), migrate legacy `WorkflowStore` `UserDefaults` marks once without data loss, and undo/redo both single `P`/`X` presses and bulk `autoPickBestInGroups()`.
- **Performance measurements:**
  - `CullAnalyzer` on 50 stills (including bundled Sony ARW): median < 60 ms/still on Apple silicon; warm `AnalysisCache` reload < 5 ms total.
  - `CullGrouper` sensitivity change across 1,000 cached feature prints: < 15 ms.
- **UI & tutorial checks:**
  - `lutty-cli ui screenshot --page media` in Cull mode showing quality HUD, burst stack badge, and Pick/Reject indicators.
  - `lutty-cli ui action sequence` testing `key: "p"` → `key: "x"` → `history: undo` and verifying `marks` state.
  - `lutty-cli tutorial verify cull events.json` passing with 0 ignored events.

## Stages

1. **Stage 1 — Library mark persistence and undoable marking:** Move `MediaMark` persistence into `LibraryStore` (`library.sqlite`) with one-time `WorkflowStore` migration, wire undoable mark transactions into `EditHistory`, and bind default `P`/`X`/`U` shortcuts in `Shortcuts.swift`.
2. **Stage 2 — `CullAnalyzer` and `CullGrouper` in `LuttyCore`:** Implement Vision aesthetics (`#available(macOS 15, *)` + macOS 14 fallback), face capture quality + EAR blink detector, `vImage` sharpness/exposure, Vision Revision 2 feature-print burst clustering, `AnalysisCache` integration, and unit tests.
3. **Stage 3 — Cull Mode UI in Media & Export/Batch handoff:** Add `Browse | Cull` switcher, `CullInspectorControls`, burst stacks in `MediaPanel` & `Filmstrip`, viewer HUD + `FaceLoupeStrip` + 2-up Best compare, `AppExportScope.picked`, and `BatchBrowser` integration.
4. **Stage 4 — CLI parity and tutorial:** Add `media cull` CLI commands, headless `ui action` support, and the `Cull a Shoot` guided tutorial.

## Risks and open questions

- **macOS 14 vs macOS 15 quality gap:** On macOS 14 Sonoma, `VNCalculateImageAestheticsScoresRequest` (`isUtility` + neural aesthetics) is unavailable; the technical fallback still reliably catches blur, bad exposure, blinks, and burst duplicates, but cannot flag sharp screenshots/receipts as utility images.
- **Eye-blink false positives on smiling / squinting subjects:** Eye Aspect Ratio thresholds (`< 0.16`) can occasionally flag happy squinted eyes or dark sunglasses. Mitigation: show `Eyes closed` as a yellow advisory badge + automatically open the 1:1 Eye Loupe so the user decides visually, and exclude `eyesClosed` from the default `Reject Blurry & Utility` button unless the user explicitly picks `Reject Eyes Closed`.
- **RAW embedded thumbnail sharpness vs full sensor:** Most modern cameras (including Sony a7 IV and RX100 V) embed a 1616×1080 or full-size JPEG preview inside `.ARW`, which is fast and accurate for blur detection. For rare RAW formats with tiny 160×120 embedded thumbnails, `CullAnalyzer` must detect `max(w, h) < 640` and fall back to a `CIRAWFilter` half-scale decode so sharpness checks don't false-flag.
- **Large burst folders without EXIF timestamps (e.g., downloaded JPEGs):** When files lack `DateTimeOriginal`, time-windowed grouping falls back to visual-only clustering; cap pairwise comparisons at `O(N log N)` using L2-normalized coarse bucketing if `N > 1,500` so UI responsiveness never degrades.
