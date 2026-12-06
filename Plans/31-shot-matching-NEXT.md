# Shot Matching

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [34](34-brush-layers-adjustments-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md) as UX-213, 217. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

**Status (5 Dec 2026):** Stages 1–4 plus M1 core fixes, M2 UI review fixes, expert imaging/concurrency fixes, `xhigh` milestone review polish, and Milestone 3 follow-up (Imaging #5.1 HLG/PQ `sourceIsHDR` transfer threading across `ShotMatcher`, `ShotMatchKernel` GPU/CPU, preview, capture, composite & export with `statsRevision = 4`; Imaging #4.3–4.4 optional 3-zone Oklab `L` split-toning MKL & widened `[-2.0, 2.0]` WB solver basis with `±4.0` delta) are implemented and verified headlessly on `ws2/b-brushes-stabilise`. Ships `rendersScene` scene-light EV/WB + post-`renderScene` Oklab/MKL split, trace-scaled 2×2 MKL (`0.0...2.2` eigenvalue floor), exposure-invariant `chroma / L` post-WB skin protection, neutral-cue WB, `Sendable` `ShotMatcher` with single `PreparedShotMatchReference` and unlocked CLI cache warm (`shots.match-stats`, `statsRevision = 4`), representative interior video preview, still-only `Import Still Reference…`, widened fine-tune delta ranges, per-shot attachment, Styles card, HDR/SDR viewer reference comparison, Filmstrip/Batch actions, shortcuts (`⌥M`, `⌥V`), `shot-match` tutorial, recipe v5 `match` group, Automation v11 (including `.resolveWhenAvailable` fallback across preview/apply/run/batch), and CLI `grade match apply|show|set|remove`. Deferred to follow-up (`OPEN_ISSUES.md`): contrast factorization & lifted PCHIP endpoints, `.graded` shared-Look warning & MAD video outlier pooling, async UI `Skin-Aware` toggle re-solve, `SourceFingerprint`/report fallback surfacing, `Settings › Tools` Shot Match defaults, and live GUI/real-footage checks.

Match the exposure, white balance, tone, and colour palette of any photo, video clip, or individual shot to a reference frame picked from another clip, a still image, or another frame in the same clip. The correction is computed on-device in scene-referred linear RGB and Oklab space using decoupled tone matching, chromatic adaptation, Monge-Kantorovich Linear (MKL) colour transfer, and optional Vision face-region skin weighting, and is stored as an editable, strength-controlled layer rather than an opaque baked LUT. Users see a side-by-side reference view in the viewer while adjusting the match, and can apply "Match All Selected to This" directly from the Filmstrip or Batch panel.

---

## Experience

**Match to…** sits beside Auto in Styles and applies to the Clip or Shot scope from plan 30. During side-by-side matching, Scopes samples the active picture and can show the matching reference as a ghost trace through plan 60’s shared reference slot. Finishing Match clears the temporary reference and restores any manually pinned scopes reference. Viewer monitoring state never changes Match Layer or its cache key.

### Where it lives and why

Shot matching sits inside the creative grading flow where users already manage Auto and style layers, plus one-click entry points in the Filmstrip and Batch panel for multi-clip matching:

1. **Styles inspector (`StylesPanel.swift` → `InspectorSection("Style Adjustments")` and `StyleLayerControls.swift`)** — A compact **Match to…** button sits directly beside the `Auto` row in `Style Adjustments`. When a match is active, it appears as a first-class, collapsible **Match Layer** card right above the creative `StyleLayerControls` stack (with its own enable toggle, thumbnail of the reference frame, overall `Strength` slider, and progressive disclosure for `Tone`, `Color`, `Exposure`, `Warmth`, `Tint`, and `Skin-Aware`). When per-shot scope (`Shot N`, from `Plans/30-shot-detection-and-per-shot-grading.md`) is active, **Match to…** matches only that shot and attaches the Match Layer to `ShotGradeOverride`.
2. **Viewer side-by-side reference mode (`Viewer.swift`)** — Entering Match mode (or toggling the reference eye button on an active Match Layer) splits `Viewer` into a clean side-by-side comparison: **Reference** on the left (frozen at the chosen reference frame, rendered with the reference's own current grade by default, or ungraded source via a toggle) and **Current (Live)** on the right, updating at 60 fps as the user drags `Strength`, `Tone`, `Color`, `Exposure`, `Warmth`, `Tint`, or `Skin-Aware`. Clicking `Done` (or pressing `Escape`) returns `Viewer` to single-frame mode while keeping the Match Layer active.
3. **Filmstrip context menu (`Filmstrip.swift`)** — Right-clicking any thumbnail in `Filmstrip` exposes:
   - `Use as Match Reference` (sets this item's current frame as the reference and opens the Match picker/target).
   - `Match Current Item to This` (immediately computes and applies a Match Layer on the currently active viewer item using the clicked item as reference).
   - `Match All Selected to This` (visible when `selectedMedia.count >= 2`; matches every other selected photo/clip to the right-clicked hero item).
4. **Batch panel (`BatchPanel.swift` and `BatchBrowser.swift`)** — Adds a compact **Match** action row in `BatchPanel` (`Pick Reference…` / `Match All Selected to Active`) so users working through a shoot can pick one hero frame and normalize 50 clips or stills in one background job.

On-device badge: Tooltips and the Match picker subtitle note `On-device · Classical Oklab + Vision` (zero cloud upload, zero model download).

### Primary workflow (first click to export)

1. User opens a clip (or selects `Shot 2` on a split clip, or opens a still photo) in `Styles`.
2. User clicks **Match to…** (`⌥M`) beside `Auto` in `StylesPanel`.
3. A compact **Pick Reference** popover anchored to the button offers three sources:
   - **From Library / Filmstrip** — click any photo or clip thumbnail in the filmstrip (hover scrubs video thumbnails so the user can pick an exact frame; clicking locks that frame).
   - **Frame in This Clip** — opens an inline scrub bar (or uses a `Capture Frame` action at the current playhead / another shot's representative frame) for matching `Shot 2` to `Shot 1` inside the same video.
   - **Import Still Reference…** — standard macOS file picker (`NSOpenPanel`) for an external JPEG/PNG/TIFF/HEIF/RAW frame (stored by bookmark + downscaled `384 px` reference statistics + preview thumbnail so matching survives if the external file moves).
4. As soon as the reference frame is chosen (`< 80 ms` on Apple Silicon):
   - `Viewer` transitions into **Side-by-Side Reference** mode (`Reference` left, `Current` right).
   - `ShotMatcher` analyzes the reference frame (rendered with its active grade so you match the *look*, with a `Match Raw Source` toggle if the user wants camera-matching before looks) and the target frame/shot in scene-referred linear RGB + Oklab, plus Vision face regions when `Skin-Aware` is enabled (default: **On** when a face is detected in either frame, **Off** automatically when no faces are present).
   - A **Match Layer** appears in `StylesPanel` with computed editable parameters (`Strength 100%`, `Tone 100%`, `Color 100%`, plus decomposed `Exposure EV`, `Warmth`, `Tint`, `Contrast`, and `Skin Protection`).
5. User fine-tunes the result live while looking at the side-by-side viewer: dials `Strength` down to `75%`, nudges `Exposure` by `-0.10 EV`, or increases `Skin Protection` if a strong teal background cast slightly pulled skin hue. Every slider has an inline `SliderReset` returning that slider to the computed match value (and a `Recompute` icon if the target frame or reference grade changes).
6. User clicks **Done** (or presses `Escape` / clicks the reference-split toggle in `Viewer`) to exit side-by-side mode. The Match Layer remains active, toggleable, undoable, and non-destructive.
7. User exports via `Export` or `Batch`. `GradeEngine.render` executes the exact same `CIColorKernel` for preview and export.

### Secondary workflows

- **"Match All Selected to This" (Filmstrip / Batch):** User grades one hero frame (clip or photo), selects 20 other photos/clips in `Filmstrip` or `BatchBrowser`, right-clicks the hero thumbnail, and chooses **Match All Selected to This**. A cancellable job runs in `BackgroundJobs`, computing an individual `ShotMatchLayer` for each target item (using each target video's representative 5-frame sample or each still's pixels) against the hero frame. One undo step (`EditScope.batch`) reverts the entire batch match.
- **Same-clip shot-to-shot matching (paired with Plan 30):** On a split multi-shot clip, user selects `Shot 3` in the `Shots` list, clicks **Match to… → Shot 1 (This Clip)**, and matches `Shot 3`'s exposure/WB/colour to `Shot 1`. The Match Layer attaches to `Shot 3`'s `ShotGradeOverride` without touching `Shot 1` or `Shot 2`.
- **Match before creative style vs match to graded hero:** User grades Clip A with `Warm` at 60%, then matches Clip B to Clip A with `Include Reference Grade` enabled (default) to match the finished look, OR unchecks `Include Reference Grade` to match camera exposure/WB first and then share the same `Warm` layer across both clips.
- **CLI batch matching:** A script runs `lutty-cli match apply target1.arw target2.arw --reference hero.arw --strength 0.85 --skin-aware --workspace ./session` followed by headless export.

### Exact controls, states, shortcuts, and mockups

#### Viewer side-by-side reference mode (`Viewer.swift`)

```
+-------------------------------------------------------------------------------+
|  [ Ref: DSC0412.ARW (Graded ▾) ]    [ ◫ Side-by-Side | ◧ Wipe ]    [ Done ⎋ ] |
+---------------------------------------+---------------------------------------+
|                                       |                                       |
|           REFERENCE FRAME             |            CURRENT (LIVE)             |
|        (frozen at 00:03.14)           |       Match 85% · Skin-Aware ✓        |
|                                       |                                       |
+---------------------------------------+---------------------------------------+
```

#### Styles inspector Match Layer card (`StylesPanel.swift`, `~378 pt` width)

```
+--------------------------------------------------+
| Auto        [ Balanced ▾ ]  [ Match to… ]        |
+--------------------------------------------------+
| ▾ [✓] Shot Match   [thumb] DSC0412  [◫] [↻] [×] |
|   Strength      ━━━━━━━━━━●━━   85%        [↺]  |
|   Tone Match    ━━━━━━━━━━━━●  100%        [↺]  |
|   Color Match   ━━━━━━━━━●━━━   80%        [↺]  |
|   Skin-Aware    [✓] Protect  ━━━●━━  65%   [↺]  |
|   ▸ Fine-Tune (EV +0.32 · Warm +6 · Tint -2)     |
|     Exposure    ━━━━━━━●━━━━━  +0.32 EV    [↺]  |
|     Warmth      ━━━━━━━●━━━━━  +6          [↺]  |
|     Tint        ━━━━━●━━━━━━━  -2          [↺]  |
|     Contrast    ━━━━━━●━━━━━━  +4          [↺]  |
+--------------------------------------------------+
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Shortcut (`Shortcuts.swift`) | Accessibility Name |
|---|---|---|---|---|---|
| `Match to…` | `StylesPanel` `Style Adjustments`, beside `Auto` | Idle | `Match exposure, white balance, and colour to a reference frame (⌥M)` | `matchToReference` (`⌥M`, scope `.asset`) | `"Match to Reference"` |
| Match Layer Enable `[✓]` | Leading checkbox on Match Layer card | Enabled when present | `Toggle Shot Match layer on or off` | — | `"Enable Shot Match"` |
| Side-by-Side Toggle `[◫]` | Match Layer card header & `Viewer` top overlay | On during match pick, Off after `Done` | `Compare current item side-by-side with match reference (⌥V)` | `toggleMatchReference` (`⌥V`, scope `.asset`) | `"Toggle Match Reference View"` |
| Reference Mode (`Graded` / `Source`) | `Viewer` top-left pill & Match Layer `•••` menu | `Graded` | `Match to the reference's graded look or its ungraded camera image` | — | `"Match Reference Grade Mode"` |
| `Strength` | Match Layer primary slider (`0%…150%`, `100%` default) | `100%` | `Overall blend of the computed match correction` | — | `"Match Strength"` |
| `Tone Match` | Match Layer slider (`0%…100%`) | `100%` | `Blend exposure and tonal curve transfer independently of colour` | — | `"Match Tone Strength"` |
| `Color Match` | Match Layer slider (`0%…100%`) | `100%` | `Blend white balance and Oklab colour transfer independently of tone` | — | `"Match Color Strength"` |
| `Skin-Aware` | Checkbox + `Protect` slider (`0%…100%`) | Auto-On (`65%`) if faces found, else Off | `Use detected face regions to align or protect skin tones` | — | `"Skin-Aware Match"` |
| `Fine-Tune` disclosure | Collapsed by default inside Match Layer | Collapsed | `Edit the computed exposure, warmth, tint, and contrast offsets directly` | — | `"Fine-Tune Match Parameters"` |
| `Recompute` `[↻]` | Match Layer header | Idle (highlighted amber if stale) | `Recompute match using the latest reference grade and current frame` | — | `"Recompute Shot Match"` |
| `Match All Selected to This` | `Filmstrip` context menu & `BatchPanel` | Hidden unless ≥ 2 selected | `Match every selected item to this reference frame` | — | `"Match All Selected to This"` |

**Control states:**
- **Idle:** `Match to…` button shown; no Match Layer card until a match is created.
- **First-use download:** None required — classical Oklab MKL + Apple Vision runs with zero downloads on macOS 14+. (If an optional neural model is ever added in a later stage, it uses `ModelStore`'s inline popover.)
- **Analysing:** Single-item match completes in `< 80 ms` (inline spinner only if > 150 ms, e.g. slow network volume); batch match (`> 3` items) shows progress in `BackgroundJobs` tray with cancel button.
- **Ready:** Match Layer card displays reference thumbnail, source label, and sliders.
- **Stale:** If the reference item's grade changes (when `referenceMode == .graded`), the `Recompute` `[↻]` icon displays a small amber dot with tooltip `"Reference grade changed — click to update match"`. The existing match parameters stay intact until the user chooses to recompute (never silently shifting past edits).
- **Failed:** If the reference file is unreadable or corrupt, show inline warning `"Could not read reference frame"` with `Pick Another Reference…` button.

### Integration with History, Automation, Batch, Export, Tutorials, and Settings

- **History (`EditHistory.swift`):** Applying, editing, toggling, recomputing, or removing a Match Layer records a `.match` field entry (`"Match to DSC0412.ARW"`, `"Match Strength"`, `"Remove Shot Match"`). Batch matching records one `EditScope.batch` transaction.
- **Automation (`AutomationWorkflow.swift`):** `AutomationStep` supports `matchToReference(referenceURL:frameTime:options:)` so a recorded workflow can match incoming clips to a pinned reference still or hero clip.
- **Batch (`BatchPanel.swift`):** Adds `Match All Selected to Active` and `Match Selected to Reference Still…` actions, plus `Clear Match` for selected items.
- **Portable Recipe (`PortableEditRecipe.swift`):** Adds `RecipeGroup.match` (enabled when a Match Layer exists). Because the correction is stored as explicit numeric parameters (`exposureEV`, `wbGains`, 5-knot tone curve, Oklab 2×2 chroma transform + offset, strengths) rather than requiring the reference file at render time, a recipe containing a Match Layer renders identically even if the original reference image is no longer on disk.
- **Export (`VideoExport.swift`, `ProductionExport.swift`):** Executes the identical Core Image kernel in `GradeEngine.render`. Zero extra setup.
- **Help Tutorials (`TutorialGuide.swift`):** Adds `TutorialGuide.shotMatch` (`"Match Two Shots"`, subtitle `"Align colour and exposure to a reference"`) using `Samples/Extra/Lavender-Rec709.mp4` and `Samples/Extra/Sony-RX100V-Flower.ARW`, with `TutorialAction.Kind` cases `.openMatchPicker`, `.selectMatchReference`, `.adjustMatchStrength`.
- **Settings (`LuttySettingsPanel.swift`):** Under `Settings › Tools`, adds `Default Shot Match mode` (`Include Reference Grade` | `Source Only`) and `Auto-enable Skin-Aware when faces detected` (default: On).

### Empty, failure, and slow-machine states & latency targets

- **Single item in library:** `From Library` shows `"Add another photo or clip, or match to another frame in this clip / import a still reference"` — never a dead end.
- **No faces detected:** `Skin-Aware` checkbox remains available (switching to Oklab skin-hue prior protection even without a detected face) and labels itself `Skin-Aware (hue prior · no face detected)` so behavior is transparent.
- **Extreme mismatch (e.g. dark night shot matched to bright snow):** Exposure shift is clamped to `±3.5 EV`, tone curve slopes are monotonically bounded `[0.35, 2.8]`, and MKL matrix singular values are regularized (`ε = 0.002`) and clamped to `[0.45, 2.2]` with Ottosson gamut compression so matching never clips into neon banding or inverted tones.
- **Latency targets (Apple Silicon M1/M2/M3):**
  - Reference + target analysis (256–384 px proxy + Vision face detection + Oklab MKL solve): `< 80 ms` for stills, `< 180 ms` for 5-frame video sample.
  - Real-time slider scrubbing (`Strength`, `Tone`, `Color`, `Exposure`, `Warmth`, `Tint`, `Skin Protection`) in side-by-side viewer: `< 8 ms` per frame (60+ fps, zero re-analysis — all sliders modify GPU kernel uniforms directly).
  - Batch match of 20 stills: `< 1.8 s` concurrent (bounded to 4 tasks).

---

## Model and platform

### Classical colour transfer + Apple Vision (shipped v1 engine, zero download)

| Component | Algorithm / API | Source / Citation | License | Size & Platform | Speed (Apple Silicon) |
|---|---|---|---|---|---|
| **Working Colour Space** | Scene-referred linear Rec.709 (from `QUEUE.md` colour spine) + **Oklab** (`L, a, b`) with Ottosson gamut clipping | Björn Ottosson, *A perceptual color space for image processing* (2020), `https://bottosson.github.io/posts/oklab/` | Public domain / MIT (`https://bottosson.github.io/posts/oklab/#license`) | Pure Swift + Metal/Core Image kernel (`0 B` model download), macOS 14+ | `< 0.5 ms` GPU render pass |
| **Exposure & Tone Curve** | Robust log-luminance trimmed-mean EV match (`5%–95%` quantile window excluding saturated highlights) + 7-knot monotonic PCHIP (Fritsch-Carlson) tone spline on Oklab `L` quantiles | Classical numerical analysis (Fritsch & Carlson 1980) | Built-in Swift (`0 B`) | macOS 14+ | `< 3 ms` CPU |
| **White Balance** | Chromaticity neutral-weighted + skin-anchored Bradford LMS gain estimation, decomposed into Lutty's `warmth` / `tint` parameters | Classical chromatic adaptation (Bradford matrix) | Built-in Swift (`0 B`) | macOS 14+ | `< 2 ms` CPU |
| **Chroma Transfer** | **MKL (Monge-Kantorovich Linear) Optimal Transport** in Oklab `(a, b)` chroma (2×2 closed-form covariance transport + mean shift, regularized by `ε I`), decoupled from `L` so exposure/tone sliders stay orthogonal to colour transfer | Pitié & Kokaram, *The Linear Monge-Kantorovich Linear Colour Mapping for Example-Based Colour Transfer*, IET CVMP 2007 (`https://github.com/frcs/colour-transfer`) | Paper equations, Lutty Swift implementation | Pure Swift + `Accelerate` (`0 B`), macOS 14+ | `< 2 ms` CPU |
| **Skin Region Detection** | Apple Vision `VNDetectFaceRectanglesRequest` (`VNDetectFaceRectanglesRequestRevision3`, macOS 12+) chained into `VNDetectFaceLandmarksRequest` (`VNDetectFaceLandmarksRequestRevision3`, `.constellation76Points`, macOS 10.15+) | Apple Developer Docs: `https://developer.apple.com/documentation/vision/vndetectfacerectanglesrequest` and `https://developer.apple.com/documentation/vision/vndetectfacelandmarksrequest` | Apple system framework (built into macOS) | `0 B` download, macOS 14+, ANE/GPU accelerated | `~12–25 ms` per 384 px proxy frame |

**Fallback when Vision detects no faces or fails:** Automatically falls back to a smooth Oklab skin-hue prior mask centered at `h ∈ [25°, 65°]`, `C ∈ [0.03, 0.16]`, `L ∈ [0.25, 0.85]` so the `Skin-Aware` slider remains functional and predictable on hands, necks, or distant subjects.

### Learned methods considered

The selected engine computes editable exposure, white balance, tonal and chroma parameters. NLUT and learned LUT predictors output a baked mapping or target generic enhancement. Neither fits the editable reference matching contract. Keep them outside the model catalogue. Use the MKL paper’s equations and write the Swift implementation in Lutty, with no copied reference program required. [NLUT](https://github.com/semchan/NLUT) · [Image-Adaptive 3D LUT](https://github.com/HuiZeng/Image-Adaptive-3DLUT) · [MKL reference](https://github.com/frcs/colour-transfer)

## Implementation

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs shots.match-stats, the backend ID and version, and parameters covering source PTS or sample span, reference tap, grade hash as applicable and stats revision. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### New files to add

| Target | File | Key Types & Responsibilities |
|---|---|---|
| `LuttyCore` | `Sources/LuttyCore/ShotMatch.swift` | `ShotMatchLayer` (serializable editable layer), `ShotMatchReference` (media path/bookmark, frame time, `referenceMode: .graded \| .source`, tiny base64/cached preview hash, `sourceSummary`), `ShotMatchParameters` (computed baseline + user deltas for `exposureEV`, `warmth`, `tint`, `contrast`, 7-knot `toneCurveL`, Oklab 2×2 MKL matrix `m00, m01, m10, m11` + `meanSrcAB` / `meanRefAB`, `skinCenterLab`, `skinWeight`), `ShotMatchOptions`. |
| `LuttyCore` | `Sources/LuttyCore/ShotMatcher.swift` | `ShotMatcher` actor: extracts 384 px scene-referred linear proxy frames (1 frame for still/specific timestamp, up to 5 frames for clip/shot), runs `VisionSkinMasker`, solves Exposure EV → Bradford WB → PCHIP `L` curve → regularized 2×2 Oklab MKL → skin-weighted correction, returns `ShotMatchLayer`. |
| `LuttyCore` | `Sources/LuttyCore/VisionSkinMasker.swift` | Wraps `VNDetectFaceRectanglesRequest` + `VNDetectFaceLandmarksRequest` (76-point constellation) to rasterize a soft face-skin weight mask (face contour polygon minus eyes, eyebrows, and inner lips) on the 384 px proxy buffer, plus Oklab hue-prior fallback. |
| `LuttyCore` | `Sources/LuttyCore/ShotMatchKernel.swift` | Core Image `CIColorKernel` (`luttyShotMatch`) compiled from MSL in `StyleKernels.swift` / bundle: applies `exposureEV`, Bradford WB (`warmth`/`tint`), 7-knot monotonic `L` tone curve (`toneStrength`), Oklab 2×2 MKL chroma transform (`colorStrength`), soft skin-hue protection blend (`skinProtection`), overall `strength`, and Ottosson Oklab gamut soft-clip in one single GPU pass. |
| `LuttyApp` | `Sources/LuttyApp/ShotMatchControls.swift` | `MatchLayerCard` (collapsible card in `StylesPanel`), `MatchReferencePickerPopover` (Library / This Clip / Import Still), `MatchBatchControls` (compact row in `BatchPanel`). |
| `LuttyApp` | `Sources/LuttyApp/ViewerReferenceOverlay.swift` | Side-by-side (`◫`) and draggable split-wipe (`◧`) reference comparison overlay inside `Viewer.swift`, header pill (`Ref: <name>`, `Graded/Source`, `Done`). |

### Existing files to modify (verified symbols)

| File | Changes |
|---|---|
| `Sources/LuttyCore/Grade.swift` | Add `public var shotMatch: ShotMatchLayer?` to `Grade` (and `public var shotMatch: ShotMatchLayer?` on `ShotGradeOverride` from Plan 30 so per-shot matches override clip-level matches cleanly). In `GradeEngine.render(_:with:at:includeText:)`, insert `applyShotMatch(image, layer: activeGrade.shotMatch)` directly after `AutoAdjustment` / technical log-to-linear normalization and before `PictureAdjustments` and creative `styleLayers`. |
| `Sources/LuttyCore/StyleKernels.swift` | Register `shotMatch` MSL `CIColorKernel` alongside existing Oklab/colour kernels. |
| `Sources/LuttyCore/EditHistory.swift` | Add `case match` to `MediaPatch.Field`. |
| `Sources/LuttyCore/AutomationWorkflow.swift` | Add optional `match: ShotMatchAutomation?` (`referenceURL`, `frameTime`, `options`) to `AutomationStep`. |
| `Sources/LuttyCore/PortableEditRecipe.swift` | Add `case match` to `RecipeGroup` and `var shotMatch: ShotMatchLayer?` to `PortableEditRecipe` (omitted when `nil` to keep v1 JSON compatible). |
| `Sources/LuttyCore/Shortcuts.swift` | Add `matchToReference` (`⌥M`) and `toggleMatchReference` (`⌥V`) to `ShortcutAction`. |
| `Sources/LuttyCore/TutorialGuide.swift` | Add `TutorialGuide.shotMatch` and `TutorialAction.Kind` cases `.openMatchPicker`, `.selectMatchReference`, `.adjustMatchStrength`. |
| `Sources/LuttyApp/LibraryStore.swift` | Add `var shotMatch: ShotMatchLayer?` to `LibrarySnapshot.Edit` (optional, default `nil`). |
| `Sources/LuttyApp/StylesPanel.swift` | Add `Match to…` button beside `Auto`; render `MatchLayerCard` above `StyleLayerControls` when `shotMatch != nil` (scoped to active `Clip` or `Shot N`). |
| `Sources/LuttyApp/Viewer.swift` | Add `referenceImage: CIImage?` and `referenceCompareMode: ReferenceCompareMode` (`.off`, `.sideBySide`, `.wipe(Double)`) to `Viewer` / `Renderer` (`MTKViewDelegate`). Render reference image in left half (or left of wipe handle) with matching colour management/EDR pipeline and live graded target image in right half. |
| `Sources/LuttyApp/Filmstrip.swift` | Add right-click context menu actions `Use as Match Reference`, `Match Current Item to This`, and `Match All Selected to This`. |
| `Sources/LuttyApp/BatchPanel.swift` | Add `MatchBatchControls` (`Match All Selected to Active`, `Match to Still…`, `Clear Match`). |
| `Sources/LuttyApp/LuttyApp.swift` | Add `matchReferenceSession` state (active reference image/metadata, `isComparingReference`, `pickMatchReferenceMode`), `computeAndApplyMatch(target:reference:options:)`, `matchSelectedMedia(to:)`, `recomputeMatch()`. |
| `Sources/LuttyCLI/Workspace.swift`, `UIActions.swift`, `Contract.swift` | Mirror `shotMatch` on CLI `Decision`, add `lutty-cli match` subcommands and UI actions (`open-match-picker`, `toggle-match-reference`). |

### Mathematical details of the editable Match Layer

1. **Pixel sampling (both Reference and Target):** Render a `384 px` max-dimension proxy through `GradeEngine` up to the insertion point:
   - Target is always sampled *after* input normalization (`InputProfile` / `CIRAWFilter` / `technicalLook`) and *before* `shotMatch` / creative looks (with `Auto` optionally included if enabled).
   - Reference is sampled *with* its full grade (when `referenceMode == .graded`, default) or after normalization only (when `referenceMode == .source`).
2. **Decomposition into independent editable parameters:**
   - **Step A — Exposure EV:** Compute weighted log2 luminance median `Y_med` (excluding pixels `< 0.005` or `> 0.92` linear). `computedExposureEV = clamp(log2(Y_ref / Y_tgt), -3.5, 3.5)`. Apply exposure to target proxy before Step B.
   - **Step B — White Balance (`warmth`, `tint`):** Compute neutral-weighted (low Oklab chroma `C < 0.06`) plus face-skin-weighted (if faces exist in both) mean LMS chromaticity ratio; project onto Lutty's `warmth` (`-100...100`) and `tint` (`-100...100`) basis so the user can edit them directly in the `Fine-Tune` disclosure. Apply WB to target proxy before Step C.
   - **Step C — Tone Curve (`toneCurveL`):** Compute 7 quantiles (`p = [0.02, 0.10, 0.25, 0.50, 0.75, 0.90, 0.98]`) of Oklab `L` on both target and reference; fit a monotonic PCHIP spline `f_L(L)` with slope bounded to `[0.35, 2.8]`, modulated by `toneStrength` (`L' = mix(L, f_L(L), toneStrength)`). Also derive an editable `contrast` offset slider applied around mid-grey (`L = 0.5`).
   - **Step D — Oklab MKL Chroma Transfer:** Compute 2×2 sample covariance matrices $\Sigma_u, \Sigma_v$ and means $\mu_u, \mu_v$ of `(a, b)` in Oklab (weighted `2.5×` on detected face skin when `skinAware` is on and both frames have faces; or down-weighted on face skin when `skinAware` is on and only target has a face so background matching doesn't push skin off-axis). Solve closed-form regularized 2×2 MKL:
     $$T = (\Sigma_u + \varepsilon I)^{-1/2} \left( (\Sigma_u + \varepsilon I)^{1/2} (\Sigma_v + \varepsilon I) (\Sigma_u + \varepsilon I)^{1/2} \right)^{1/2} (\Sigma_u + \varepsilon I)^{-1/2}$$
     with $\varepsilon = 0.002$ and eigenvalues of $T$ clamped to `[0.45, 2.2]`.
   - **Step E — Skin Protection & Overall Strength:** At render time in `luttyShotMatch`, compute soft skin affinity $w_{\text{skin}}(L, a, b) \in [0, 1]$ around the reference/natural skin locus; attenuate hue rotation by `(1 - skinProtection * w_skin)` and blend the combined transform by `strength` (`0...1.5`), followed by Ottosson Oklab gamut soft-clip.
3. **Why this beats a baked LUT:** Every single knob (`Strength`, `Tone`, `Color`, `Exposure`, `Warmth`, `Tint`, `Contrast`, `Skin Protection`) is live-editable in `< 8 ms` with zero LUT regeneration, serializes to `< 600 bytes` of JSON, works cleanly in HDR/EDR extended linear range without `[0, 1]` LUT domain clipping, and exports identically across SDR and HDR presets.

### Caching, concurrency, and memory budgets

- **Analysis cache (`AnalysisCache` in `Plans/00-ml-foundation-NEXT.md`):** Cache per-frame `(OklabStats, FaceSkinSummary)` using the shared stats key above. Re-matching multiple targets against the same reference reuses the reference's cached stats and face mask (`0 ms` repeat work).
- **Concurrency:** `ShotMatcher` runs off the main actor; batch matching uses a `TaskGroup` capped at `min(4, ProcessInfo.processInfo.activeProcessorCount)` concurrent tasks so memory stays bounded.
- **Memory budget:** Each 384 px float32 RGBA proxy is `~2.3 MB`; 4 concurrent batch tasks stay under `< 25 MB` peak RSS. Reference preview texture held by `Viewer` during side-by-side mode is capped to viewer backing size (`<= 2560 px`, `~20 MB` GPU texture) and released immediately when leaving side-by-side mode.

---

## CLI contract

```bash
# Match one or more targets to a reference still or video frame
lutty-cli match apply <target-path>... \
  --reference <ref-path> \
  [--reference-time <seconds>] \
  [--reference-mode graded|source] \
  [--target-shot <index-or-uuid>] \
  [--strength <0..1.5>] \
  [--tone-strength <0..1>] \
  [--color-strength <0..1>] \
  [--skin-aware | --no-skin-aware] \
  [--skin-protection <0..1>] \
  [--workspace <path>] [--json]

# Inspect or tweak an existing Match Layer
lutty-cli match inspect <target-path> [--target-shot <index-or-uuid>] [--workspace <path>] [--json]
lutty-cli match update <target-path> [--target-shot <index-or-uuid>] \
  [--strength <0..1.5>] [--tone-strength <0..1>] [--color-strength <0..1>] \
  [--exposure <ev>] [--warmth <v>] [--tint <v>] [--contrast <v>] \
  [--skin-protection <0..1>] [--enabled true|false] \
  [--workspace <path>] [--json]
lutty-cli match remove <target-path> [--target-shot <index-or-uuid>] [--workspace <path>] [--json]

# UI parity actions (Sources/LuttyCLI/UIActions.swift)
lutty-cli ui action open-match-picker
lutty-cli ui action toggle-match-reference
```

**Example JSON output (`lutty-cli match apply`):**
```json
{
  "reference": {
    "path": "/path/to/hero.arw",
    "mode": "graded",
    "facesDetected": 1
  },
  "results": [
    {
      "target": "/path/to/clip.mp4",
      "shotID": null,
      "facesDetected": 1,
      "computed": {
        "exposureEV": 0.42,
        "warmth": 7.5,
        "tint": -1.8,
        "mklMatrix": [1.04, -0.03, -0.02, 0.96]
      },
      "strength": 1.0,
      "toneStrength": 1.0,
      "colorStrength": 1.0,
      "skinAware": true,
      "skinProtection": 0.65,
      "elapsedMs": 46
    }
  ]
}
```

---

## Verification

### Unit tests (`Tests/LuttyCoreTests/`)

- `ShotMatchTests.swift`:
  - **Self-match identity test:** Matching `Samples/Media/Sony-a7IV.ARW` or a frame of `Samples/Extra/Lavender-Rec709.mp4` to itself produces `|exposureEV| < 0.02`, `|warmth| < 0.5`, `|tint| < 0.5`, `‖T - I‖_F < 0.02`, and rendered image differs by `< 0.5/255` mean channel error.
  - **Known perturbation recovery test:** Take `Samples/Extra/Sony-RX100V-Flower.ARW`, synthesize a shifted target (`-1.2 EV`, `+18 warmth`, `0.7×` saturation), run `ShotMatcher` against the unshifted original, and verify rendered output recovers mean Oklab `ΔE` within `< 0.025` (compared to `> 0.14` before match) and `exposureEV` within `±0.12 EV` of `+1.2 EV`.
  - **Cross-profile match test:** Match a frame of `Samples/Extra/Lavender-SLog3-Cine-Derived.mp4` (with S-Log3 input profile) to `Samples/Extra/Lavender-Rec709.mp4` and verify post-match median Oklab `ΔE` drops by `>= 60%`.
  - **Strength=0 identity & monotonic blend test:** Verify `strength = 0.0` is bit-identical to `shotMatch = nil`, and `ΔE(strength)` decreases monotonically from `0.0` to `1.0`.
  - **Skin-aware preservation test:** Synthetic portrait patch (skin-hue face region + strongly shifted cyan/magenta background) verifies `skinAware = true` keeps face-region hue within `±4°` of reference skin hue vs `> 12°` drift without skin weighting.
  - **Persistence & recipe round-trip:** `LibrarySnapshot.Edit`, `EditHistory` undo/redo, and `PortableEditRecipe` round-trip `ShotMatchLayer` cleanly without requiring the reference file on disk during render.
  - **Preview vs Export parity:** Headless still/video export matches `GradeEngine.render` within `<= 1/255` mean channel delta.

### Performance & UI verification

- **Latency benchmarks:** Single still match `< 80 ms`; 5-frame video clip match `< 180 ms`; 20-still batch match `< 1.8 s`; single GPU render frame `< 8 ms`.
- **UI verification (`lutty-cli ui screenshot` & `view layout`):**
  - Verify `Viewer` side-by-side overlay splits cleanly at `50/50` with readable `Reference` / `Current` badges and `Done` button, and leaves zero layout shift on `TimelineEditor` or `Filmstrip`.
  - Verify `MatchLayerCard` fits cleanly inside the `378 pt` `StylesPanel` both collapsed and with `Fine-Tune` expanded.
  - Run `TutorialGuide.shotMatch` automated progression check.

---

## Stages

1. **Stage 1 — Core solver & GPU kernel:** Implement `ShotMatch.swift`, `VisionSkinMasker.swift`, `ShotMatcher.swift`, `ShotMatchKernel.swift`, integrate `applyShotMatch` into `GradeEngine.render` and `StyleKernels.swift`, and ship unit tests (`ShotMatchTests.swift`).
2. **Stage 2 — Persistence, History, Recipe & CLI:** Wire `shotMatch` into `LibrarySnapshot.Edit`, `EditHistory.MediaPatch.Field.match`, `PortableEditRecipe`, `AutomationStep`, and `lutty-cli match apply|inspect|update|remove`.
3. **Stage 3 — Styles inspector card & Viewer side-by-side overlay:** Build `MatchLayerCard`, `MatchReferencePickerPopover` (Library / This Clip / Import Still), and `ViewerReferenceOverlay` (side-by-side + split wipe) with `Shortcuts` (`⌥M`, `⌥V`).
4. **Stage 4 — Batch & Filmstrip "Match All Selected to This", Per-Shot integration & Tutorial:** Add `Filmstrip` context menu actions, `BatchPanel` controls, `BackgroundJobs` batch runner, per-shot scope binding (Plan 30), and `TutorialGuide.shotMatch`.

---

## Risks and open questions

- **Matching HDR / EDR reference to SDR target (or vice versa):** If the reference is HDR/P3 and the target is Rec.709 SDR, luminance quantiles above `1.0` linear could pull exposure too high. Mitigation: normalize luminance statistics within the display-referred `[0, 1]` diffuse-white region (clipping speculars `> 1.0` out of median EV estimation) while preserving extended linear headroom in the render kernel.
- **Reference frame from a heavily clipped or dark video frame:** If the user clicks a video thumbnail in `Filmstrip` whose poster frame happens to be a black fade-in, matching to black would fail. Mitigation: warn inline (`"Selected reference frame is nearly black — scrub to choose a representative frame"`) and default Filmstrip clicks on videos to the clip's current playhead or 25% non-black representative frame.
- **Exact placement relative to `Auto` and `PictureAdjustments`:** Running `ShotMatchLayer` after `Auto` and before `PictureAdjustments` & creative `styleLayers` means users can still apply a shared creative LUT on top of matched clips and fine-tune global `Picture` controls afterward. Confirm during Stage 3 testing that users intuitively understand why `Fine-Tune` inside `Match` is distinct from `Picture` sliders (mitigated by clear label `"Match Fine-Tune"` and inline reset back to computed match values).
