# Shot Detection and Per-Shot Grading

Detect cut and dissolve boundaries in video clips on-device using TransNetV2 (with an instant histogram and feature-difference fallback), surfacing them as non-destructive suggested split points on the timeline that can be accepted one by one or all at once. Once a clip is divided into segments, users can grade at the shot level: running Auto per shot instead of across the whole clip, and layering per-shot Style and Picture overrides on top of the clip base grade with full undo, export, and inspector shot-list support.

Hard-cut detection, accepted splits, and manual per-shot Picture grading app activation (`ShotPictureScopeHeader`, `PictureAdjustmentControls` `.shotDelta` mode, `WorkspaceShotGrading` coalesced drag/discrete reset, Single/Multi retimed + gap parity, timeline override pip, and Automation v9 replay) are now on `main` and verified headlessly. Live GUI verification, CLI activation, and Shot Auto, styles and transitions remain open. [Development handoff](development-resume.md)

---

## Experience

Detect Shots owns ⇧B. Previous and Next Suggested Cut are unassigned, leaving ⌥[ and ⌥] to keyframes. Plan 32’s committed join control takes priority over a suggestion at the same position. Share one Clip/Shot scope selector between Picture and Styles. Select the per-shot Match Layer using plan 31.

The shared timeline shows one video strip with shot labels and speed inside each segment, suggestions at source-mapped ticks, and transition controls at committed joins. Captions and Transcript open from the trailing menu and display timed cues in Text. The optional Keyframe Lane sits between video and audio. Use the same edited playhead and lane geometry. Keep Split/Delete and the trailing menu visible, and move contextual actions into that menu when width is limited. Selection determines ownership of Delete. Text fields and transcript selection take precedence when focused.

### Where it lives and why

Shot detection and per-shot grading belong directly where users already cut and grade video rather than in a separate mode or tab:

1. **Timeline bar (`TimelineEditor.swift`)** — The clip strip already houses `SplitAtPlayhead`, `Delete Section`, `Ripple`, and the `Timeline Sections` menu. Shot detection launches from a single sparkle-scissors icon button (`Detect Shots`) beside `SplitAtPlayhead` (and from the `Timeline Sections` menu). Suggested cuts render as dashed amber tick markers directly on the `29 pt` timeline strip with an inline compact review pill (`Accept All`, `Dismiss`) so users never leave the viewer. Once split, kept segments display a subtle top color bar (`3 pt`) and a tiny dot badge when a segment carries a per-shot override.
2. **Inspector scope pill (`StylesPanel.swift` and `PicturePanel.swift`)** — Whenever the loaded video has 2 or more kept segments, a compact segmented scope pill appears at the top of `InspectorSection("Style Adjustments")` and `PicturePanel`: `Clip` | `Shot N`. When `Clip` is active, edits modify the shared clip base grade as today. When `Shot N` is active (follows playhead or selected timeline segment), `Auto` computes statistics only over that shot's source range, and Style/Picture edits record sparse overrides layered on top of the clip grade.
3. **Shot List (`InspectorSection("Shots")` in `StylesPanel.swift`, collapsed by default until shots exist)** — Shows every kept segment as a compact row: color tag swatch, shot index & duration, override indicator (`Auto`, `Style`, `Picture`), inline `Auto` button, and a `Copy` / `Reset Shot` context menu. Clicking a row seeks the playhead to the shot's first frame and selects that segment in `TimelineEditor`.
4. **Right-click menus** — Right-clicking a suggested cut marker offers `Accept Split` and `Dismiss Suggestion`. Right-clicking a kept timeline segment adds `Grade This Shot`, `Auto Grade Shot`, `Shot Color Tag ▸`, `Copy Shot Overrides`, `Paste Shot Overrides`, and `Reset Shot Overrides` alongside existing `Split` / `Delete` actions.

On-device badge: Every shot-detection entry point displays a subtle lock/device caption (`On-device · Private`) in its tooltip and first-use prompt, explicitly distinguishing local Core ML analysis from cloud `AI Generation`.

### Primary workflow (first click to export)

1. User opens a multi-shot video clip (for example, a 3-minute edited vlog or camera reel) in `Styles` or `Picture`.
2. User clicks **Detect Shots** (`⇧B` or toolbar icon in `TimelineEditor`).
3. **First-use model prompt (if `transnetv2` is not yet cached in `ModelStore`):** An inline popover anchored to the `Detect Shots` button offers:
   - Primary button: `Download Shot Detection model · <manifest size>` (downloads via `ModelStore` from `Plans/00-ml-foundation-NEXT.md`, progress bar inline + mirrored in `BackgroundJobs` tray).
   - Secondary button: `Use Fast Heuristic Now` (runs immediately with zero download using the classical histogram/feature-difference detector).
4. Once analysis starts, the `Detect Shots` button turns into an inline progress ring with a cancel `×` button (and adds a cancellable `.analysis` job to `BackgroundJobs` for clips longer than 5 seconds).
5. When analysis finishes, dashed amber markers appear along the timeline strip at each detected cut (and shaded amber bands for gradual transitions/dissolves), and a compact review bar docks above the right end of the timeline strip: `8 cuts found · [Accept All] [Dismiss]`.
6. User clicks a suggested marker to jump the playhead to that frame and inspect it in `Viewer`. Clicking the marker's check popover (or pressing `Return` while a suggestion is focused) accepts that single cut into `TimelineEdits`; clicking `×` (or `Delete`) dismisses it. Clicking **Accept All** commits all remaining suggestions in one undoable `TimelineEdits` transaction.
7. With the clip split into shots, the `Clip | Shot 1` scope pill appears at the top of `Styles` and `Picture`, and the `Shots` inspector section populates.
8. User clicks **Auto All Shots** in the `Shots` header (or selects `Shot 2` and clicks **Auto** in `Style Adjustments`). `GradeEngine` samples frames only inside each shot's `[sourceStart, sourceEnd]` window and stores a per-shot `AutoAdjustment`.
9. On `Shot 3` (a darker indoor shot), user switches scope to `Shot 3`, adjusts `Exposure +0.45 EV`, `Warmth +8`, and adds a subtle `Cool` style override at `35%`. The `Shot 3` segment bar on the timeline gains an accent dot and tag stripe; playing across the cut from `Shot 2` to `Shot 3` switches grades seamlessly on the exact cut frame.
10. User opens `Export`, chooses any video preset, and exports. `ProductionExport` / `VideoExport` evaluates the exact same resolved shot grade per output frame timestamp.

### Secondary workflows

- **Manual splits + per-shot grading without ML detection:** User manually splits a clip with `B`, switches the inspector scope pill to `Shot 2`, and overrides exposure or look without ever running shot detection.
- **Per-shot Auto across a batch (`BatchPanel`):** User selects multiple multi-shot clips in `Batch`, opens `Automation` or clicks `Detect & Auto Shots` in Batch actions, queueing shot detection + accept-all + per-shot Auto across the selection in `BackgroundJobs`.
- **Re-applying a base look across all shots:** User keeps `Clip` scope selected and swaps the clip's base creative `Style` from `Warm` to `Rich Contrast`. Every shot inherits the new base look automatically while retaining its own per-shot exposure/WB deltas and shot-specific Auto.
- **CLI-driven cut sheet and per-shot grading:** A script runs `lutty-cli shots detect clip.mp4 --json`, filters boundaries by confidence, passes the chosen timestamps to `lutty-cli shots split clip.mp4 --at 1.25,3.75`, and runs `lutty-cli shots auto clip.mp4 --mode balanced` before headless export.

### Exact controls, states, shortcuts, and mockups

#### Timeline bar (`TimelineEditor.swift`)

```
+---------------------------------------------------------------------------------------------------+
| [✂] [✦] [⌫] | [==== Shot 1 ====]⋮[== Shot 2 ● ==]┆[===== Shot 3 =====] | [Ripple] [•••]          |
|              ^                  ^                ^                                                |
|         blue tag bar      accepted cut     suggested cut (amber dashed)                           |
|                                       +---------------------------------------+                   |
|                                       | 3 suggestions  [Accept All] [Dismiss] | (floating pill)   |
|                                       +---------------------------------------+                   |
+---------------------------------------------------------------------------------------------------+
```

#### Inspector `Styles` / `Picture` scope bar & `Shots` section (`~378 pt` width)

```
+--------------------------------------------------+
| Scope:  [ Clip ] [ Shot 2 · 00:04.12 ]    [Reset]|
| ⓘ Editing Shot 2 overrides (Clip base inherited) |
+--------------------------------------------------+
| ▾ Shots (4)            [Auto All] [Detect] [•••] |
| +----------------------------------------------+ |
| | ▌ 1  00:00.00  4.2s   Clip base              | |
| | ▌ 2  00:04.12  3.8s   Auto · Pic        [✦A] | |  <-- active (highlighted row)
| | ▌ 3  00:08.00  6.1s   Auto · Style      [✦A] | |
| | ▌ 4  00:14.04  2.9s   Clip base         [✦A] | |
| +----------------------------------------------+ |
+--------------------------------------------------+
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Shortcut (`Shortcuts.swift`) | Accessibility Name |
|---|---|---|---|---|---|
| `Detect Shots` | `TimelineEditor` leading cluster, beside Split, which calls `Workspace.splitTimeline()` (`16 pt` icon button, `sparkles.rectangle.stack`) | Idle | `Detect shot boundaries on-device (⇧B)` | `detectShots` (`⇧B`, scope `.video`) | `"Detect Shots"` |
| `Accept All` | Floating pill above `TimelineEditor` trailing edge (visible only when suggestions exist) | Hidden | `Split timeline at all detected shot boundaries` | `acceptAllShotSplits` (unbound by default) | `"Accept All Detected Cuts"` |
| `Dismiss` | Floating pill next to `Accept All` | Hidden | `Clear suggested shot boundaries without splitting` | — | `"Dismiss Detected Cuts"` |
| Suggested Cut Marker | Overlay tick on `TimelineEditor` strip at source frame | — | `Suggested cut at HH:MM:SS:FF (confidence 92%) — click to seek, double-click to accept` | `nextSuggestedCut` (unassigned), `previousSuggestedCut` (unassigned) | `"Suggested Cut at <timecode>"` |
| Scope Segmented Pill | Top of `StylesPanel` (`Style Adjustments`) and `PicturePanel` when `keptSegments.count > 1` | `Clip` (auto-stays `Clip` until user selects a shot or clicks `Shot N`) | `Switch between clip-wide base grade and active shot overrides` | `toggleGradeScope` (`⌥G`, scope `.video`) | `"Grade Scope"` |
| `Auto All` | `InspectorSection("Shots")` header trailing | Idle | `Compute per-shot Auto exposure and balance for every kept shot` | — | `"Auto Grade All Shots"` |
| Shot Row `[✦A]` | Inline trailing button in each `Shots` row | Off (`Auto` off) | `Run Auto balance on this shot only` | — | `"Auto Grade Shot <N>"` |
| `Reset Shot` | Scope header trailing (visible when `Shot N` has overrides) | Disabled when clean | `Clear overrides on this shot and inherit clip base grade` | — | `"Reset Shot Overrides"` |

**Control states:**
- **Idle:** `Detect Shots` icon is neutral secondary tint; no suggestion pill.
- **First-use download:** Inline popover under `Detect Shots` showing model name (`TransNetV2`), size (`~16 MB` FP16 or `~31 MB` FP32 — see Model section), `On-device · MIT License`, `Download & Detect`, and `Use Fast Heuristic`. Once downloading, popover collapses to an inline circular progress indicator on the button plus a row in `BackgroundJobs`.
- **Analysing:** `Detect Shots` shows determinate progress ring (`0%–100%`) and swaps icon to `xmark` on hover to cancel. Cached frames/results stream in progressively if desired, or appear together on completion.
- **Ready (suggestions pending):** Amber dashed ticks + floating review pill (`N cuts found · Accept All · Dismiss`). Sensitivity slider (`Low / Balanced / High`, default `Balanced` = threshold `0.50`) is tucked inside the review pill's `•••` popover so re-thresholding cached probabilities is instantaneous (`< 5 ms`) with zero re-inference.
- **Stale:** If the user edits or re-links the underlying media file (inode/mtime changes) or toggles `Ripple` delete across regions, suggested splits are mapped in source coordinates so non-removed suggestions remain valid; if the underlying file changes on disk, cached analysis invalidates automatically via `PreviewCache.Key` and shows a subtle `Re-detect` prompt.
- **Failed:** Inline banner in the timeline strip popover (`Shot detection failed: <reason>`) with `Retry` and `Use Fast Heuristic` buttons — never a modal alert or dead end.

### Integration with History, Automation, Batch, Export, Tutorials, and Settings

- **History (`EditHistory.swift`):**
  - Accepting one or all suggested splits records a single `.timeline` history entry (`"Accept Shot Split"` / `"Accept 8 Shot Splits"`).
  - Editing a shot override records a `.shotGrades` history entry (`"Shot 2 Exposure"`, `"Auto All Shots"`, `"Reset Shot 3"`).
  - Undo/Redo restores both splits and `shotGrades` atomically when a split or merge affects segment IDs.
- **Automation (`AutomationWorkflow.swift`):**
  - New optional `AutomationStep` operations: `detectShots(sensitivity:engine:acceptAll:)` and `autoPerShot(mode:)`.
  - Per-shot overrides are recorded by segment index when replaying onto clips of matching shot count, or skipped cleanly with a job log note if the target clip has fewer shots.
- **Batch (`BatchPanel.swift`):**
  - Adds a compact `Shots` row in `BatchPanel` (shown when selection contains ≥ 1 video): `Detect & Split` and `Auto Per Shot` buttons, executed asynchronously via `BackgroundJobs` with per-item progress.
- **Export (`VideoExport.swift`, `ProductionExport.swift`):**
  - Renders the exact resolved per-shot `Grade` at each output frame's edited `CMTime`. No separate export toggle is needed; per-shot grades are part of the clip's active grade.
- **Help Tutorials (`TutorialGuide.swift`, `GuidedTutorials.swift`):**
  - Add a new `TutorialGuide.multiShot` (`"Grade a Multi-Shot Clip"`, subtitle `"Detect cuts and balance each shot"`) using a bundled multi-shot test clip (or synthetic split of `Lavender-Rec709.mp4`), with `TutorialAction.Kind` cases `.detectShots`, `.acceptShotSplits`, `.selectShotScope`, and `.shotAuto`.
- **Settings (`LuttySettingsPanel.swift`):**
  - `Settings › Models` (defined in `Plans/00-ml-foundation-NEXT.md`) lists `TransNetV2 Shot Detector` with version, size, MIT license link, status (`Bundled` / `Downloaded` / `Not Downloaded`), and `Download` / `Remove`.
  - `Settings › Tools` adds `Default shot detector` (`TransNetV2 (On-device)` | `Fast Heuristic`) and `Minimum shot length` (`0.5 s` default).

### Empty, failure, and slow-machine states & latency targets

- **Single-shot clip (0 cuts found):** Inline toast above timeline strip: `No shot changes detected — try High sensitivity or split manually (B).` Includes a one-click `High Sensitivity` link that re-thresholds cached scores immediately.
- **Still image selected:** `Detect Shots` and `Shots` inspector section are completely hidden (not disabled clutter).
- **Offline / download failure:** Inline message offers `Use Fast Heuristic` so the user can always split clips offline.
- **Latency targets (Apple Silicon M1/M2/M3):**
  - Re-thresholding cached scores: `< 5 ms`.
  - Switching active shot / updating shot override slider: `< 16 ms` (60 fps viewer parity).
  - Per-shot `Auto` analysis (1 shot, 5 sampled frames): `< 180 ms`.
  - Full shot detection on 1080p 30 fps 60-second clip (1,800 frames): `< 1.5 s` with TransNetV2 Core ML on ANE/GPU (hardware decode + 48×27 resize + 36 inference windows); `< 0.8 s` with Fast Heuristic.
  - 10-minute 4K 30 fps clip (18,000 frames): `< 12 s` with progress reported every 50 frames in `BackgroundJobs`.

---

## Model and platform

Resolve the model by the plan 00 manifest ID. Use `ModelActionButton` and `InlineModelDownloadPrompt` for install through `ModelStore` and obtain inference leases through `ModelRuntime`. Derive the display name and exact bytes from the active manifest. Headless analysis uses installed assets unless the caller explicitly opts into a download.

### Optional model: TransNetV2

| Property | Detail |
|---|---|
| **Model** | TransNetV2 (Souček & Lokoč, *TransNet V2: An effective deep network architecture for fast shot transition detection*, ACM MM 2024 / arXiv:2008.04838) |
| **Primary Source URL** | `https://github.com/soCzech/TransNetV2` (Tracked TensorFlow weights and PyTorch reference implementation in `inference-pytorch/transnetv2_pytorch.py`) |
| **Verified License** | **MIT License** — verified directly from `https://raw.githubusercontent.com/soCzech/TransNetV2/master/LICENSE` (`Copyright (c) 2020 Tomáš Souček`, standard MIT grant, commercial use permitted). |
| **Weight Size estimates** | Generated PyTorch FP32 weights (`transnetv2-pytorch-weights.pth`): **30.5 MB** (~7.6M parameters). Converted Core ML `.mlpackage` (`mlprogram`): **~15.5 MB** in FP16, or **~30.5 MB** in FP32. |
| **Distribution** | One `transnetv2` ID, on-demand once cleared despite its small estimated size. Use the release manifest version. |
| **Input / Output** | Sliding 100-frame window (stride 50, keep central 50 frames `[25:75]`; pad start/end by repeating boundary frames). Input 1: `frames` `float32/float16` `[1, 100, 27, 48, 3]` RGB `0...255` (or refactored 4D layout). Input 2: `color_histograms` `float32` `[1, 100, 512]` (precomputed 8×8×8 RGB histograms per frame). Outputs: `single_frame_pred` `[1, 100, 1]` (hard cut probability) and `all_frame_pred` `[1, 100, 1]` (gradual transition probability). |
| **Compute Units** | `MLComputeUnits.all` (prefers ANE + GPU on Apple Silicon; falls back cleanly to GPU/CPU). |
| **Minimum macOS** | macOS 14.0 (`ct.target.macOS14`, `mlprogram`). |
| **Speed Estimate (Apple Silicon)** | *Estimate (unverified on hardware until Stage 1 benchmark):* ~8–18 ms per 100-frame window on M1/M2 ANE/GPU (~3,000–6,000 frames/s model throughput); end-to-end speed is governed by VideoToolbox hardware decode + downscale (`~1,200–2,000 frames/s` on 1080p H.264/HEVC). |

#### Proposed Core ML conversion path (critical engineering details)

Converting `transnetv2_pytorch.py` directly with `coremltools` hits two known pitfalls that must be handled in the offline conversion script (`Scripts/convert_transnetv2.py`, run during model packaging):

1. **5D `Conv3d` / `BatchNorm3d` → mathematically identical 4D refactor:** Core ML `mlprogram` LLVM lowering can crash or fall off ANE on 5D `nn.BatchNorm3d` and 5D dilated `Conv3d`. Because the published pretrained weights use `separable=True`, every DDCNN block consists exclusively of `1×3×3` spatial convolutions, `3×1×1` temporal dilated convolutions (`dilation ∈ {1, 2, 4, 8}`), and `(1, 2, 2)` average pooling. Refactoring each separable 3D op into equivalent 4D `Conv2d` / `BatchNorm2d` / `AvgPool2d` (reshaping `[B, C, T, H, W]` ↔ `[B*T, C, H, W]` for spatial ops and `[B, C, T, H*W]` for temporal ops) and folding eval `BatchNorm` into conv weights preserves **100% weight parity without retraining** and gives Core ML a graph to qualify for device placement.
2. **Move `ColorHistograms` out of the Core ML graph:** PyTorch TransNetV2 computes a 512-bin `uint8` `one_hot` RGB histogram inside `forward()`. `one_hot` over `int` tensors forces CPU fallback inside Core ML. Compute the 8×8×8 RGB histogram in Swift using `Accelerate`/tight loop on the 48×27 frame buffer (1,296 pixels/frame — `< 0.02 ms/frame`) and pass `[1, 100, 512]` as a second model input.
3. **FP16 parity gate:** Export with `coremltools >= 7.0` (`convert_to="mlprogram"`, `compute_precision=ct.precision.FLOAT16`). Compare predictions against PyTorch CPU reference (note: PyTorch MPS has known `Conv3d` drift; always use CPU as ground truth) on 5 diverse test clips. If max probability drift exceeds `0.02` or cut F1 drops by `> 0.5%`, switch `compute_precision=ct.precision.FLOAT32` (`~30.5 MB`).

### Classical fallback (zero download, always available)

When TransNetV2 is not downloaded, offline, or disabled in Settings:
- **Stage 1 (Fast pass):** Hardware-decoded frames downscaled to `64×36` via `VTDecompressionSession` / `AVAssetReader` + `vImageScale_ARGB8888`. Compute a 256-bin Oklab/HSV histogram per frame (`L` 4 bins × `a` 8 bins × `b` 8 bins) and mean luminance. Compute adjacent-frame Bhattacharyya distance `d(t)` and adaptive local z-score over a ±15-frame sliding window (`(d(t) - median) / (1.4826 * MAD)`).
- **Stage 2 (Candidate verification):** On frames exceeding the adaptive spike threshold (typically `< 2%` of frames), optionally verify with Apple Vision `VNGenerateImageFeaturePrintRequest` (`macOS 10.15+`, Revision 2 on `macOS 14+`; `https://developer.apple.com/documentation/vision/vngenerateimagefeatureprintrequest`) to reject camera flashes, strobe lights, and rapid whip-pans that change histograms without changing scene structure.
- **Dissolve heuristic:** Detect sustained elevated inter-frame distance over `8–45` frames where the boundary frames (`t - w` vs `t + w`) diverge strongly in feature-print distance.

---

## Implementation

Resolve kept spans, gaps, per-segment speed and freezes first. Resolve joins and edited overlap windows second. A sample in a crossfade has two segment IDs, two source times and weights. Use that full mapping for picture, shot grades, masks and audio. The single-time UI and caption projection switch to the incoming side at the midpoint, with incoming winning ties. Use half-open rational ranges. Keep audio gains and picture/style keyframes source-timed per branch. Ordinary text overlays are edited-time items and remap by stable segment ID and source anchor on duration edits, in the same transaction. Captions persist source-timed tokens, reproject through the final mapping and omit deleted handles and remain hidden across gaps and silent freezes. Source-time analyses and shot boundaries remain immutable when speed or joins change.

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs shots.transnet and shots.heuristic, the backend ID and version, and parameters covering rational sampled cadence and neutral input transform; keep thresholds in a separate projection of cached scores. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### New files to add

| Target | File | Key Types & Responsibilities |
|---|---|---|
| `LuttyCore` | `Sources/LuttyCore/ShotDetection.swift` | `ShotBoundary` (`id`, `sourceTime: CMTime`, `kind: .cut \| .dissolve`, `dissolveRange: CMTimeRange?`, `confidence: Float`), `ShotDetectionResult`, `ShotDetectionOptions` (`engine: .transNetV2 \| .heuristic`, `sensitivity: .low \| .balanced \| .high`, `minimumShotSeconds: Double`), `ShotDetector` actor orchestrating video decode, windowing, Core ML / heuristic inference, and `AnalysisCache` lookup. |
| `LuttyCore` | `Sources/LuttyCore/TransNetV2Engine.swift` | Core ML wrapper around `MLModel` loaded from `ModelStore` (`id: "transnetv2"`), 48×27 RGB + 512-bin histogram builder, 100-frame stride-50 windowing, peak-picking into `ShotBoundary` list. |
| `LuttyCore` | `Sources/LuttyCore/HeuristicShotEngine.swift` | Zero-download `vImage` histogram + adaptive MAD z-score detector + `VNGenerateImageFeaturePrintRequest` candidate verifier. |
| `LuttyCore` | `Sources/LuttyCore/ShotGrading.swift` | `ShotGradeOverride`, `ShotColorTag` (8 muted editorial colors: slate, blue, teal, green, amber, coral, violet, rose), `ShotPictureDelta`, `Grade.resolvedGrade(at: CMTime, segmentID: UUID?) -> Grade`, `Grade.resolvedGrade(forSegmentID: UUID) -> Grade`. |
| `LuttyApp` | `Sources/LuttyApp/ShotListSection.swift` | `ShotListSection` (`InspectorSection("Shots")`), `GradeScopeHeader` (`Clip | Shot N` pill), shot row controls, color tag picker, and context menu. |
| `LuttyApp` | `Sources/LuttyApp/ShotDetectionUI.swift` | `SuggestedSplitOverlay` (amber dashed ticks & dissolve bands on `TimelineEditor`), `ShotDetectionReviewBar` (`Accept All`, `Dismiss`, sensitivity popover), first-use `ModelDownloadPrompt` inline popover. |

### Existing files to modify (verified symbols)

| File | Changes |
|---|---|
| `Sources/LuttyCore/Grade.swift` | Add `public var shotGrades: [UUID: ShotGradeOverride]` (default `[:]`) to `Grade`. Update `GradeEngine.render(_ image: CIImage, with grade: Grade, at time: Double? = nil, includeText: Bool = true)` to resolve `let activeGrade = grade.resolved(at: time)` before running auto, picture, and creative style layers (preserving clip-level `input`, `rendering`, `technicalLook`, and `crop`). Add `GradeEngine.analyze(source:with:range:scope:)(source:segment:with:)` and `GradeEngine.analyzeAllShots(source:with:progress:)`. |
| `Sources/LuttyCore/StyleAuto.swift` | Add `case shot` to `AutoAdjustment.Scope`. Extend `GradeEngine.analyze(source:with:)` with an overload `analyze(source:with:range: CMTimeRange?, scope: AutoAdjustment.Scope)` that samples 3–5 evenly spaced frames strictly inside `range` (inset 10% from shot boundaries to avoid transition/motion blur) and feeds the existing `measureFrameSamples` + `autoAdjustment(...)` pipeline. |
| `Sources/LuttyCore/TimelineEdits.swift` | Add `applySplits(at sourceTimes: [CMTime], sourceDuration: CMTime) -> TimelineEdits` (batch-inserts sorted frame-snapped splits in one pass, deduplicating cuts within `minimumShotSeconds`). Preserve `Section.id` UUIDs stably across splits: the left portion retains the original `Section.id` and the right portion receives a new UUID (with optional `splitClonesOverride` helper so splitting a graded shot can inherit its override instead of losing it). |
| `Sources/LuttyCore/EditHistory.swift` | Add `case shotGrades` to `MediaPatch.Field` and `EditScope` support (routing `.shotGrades` under `.styles`/`.picture` undo grouping as appropriate). Update `MediaPatch.conflicts(with:)` so `.timeline` conflicts with `.shotGrades` (since deleting/merging sections changes segment IDs). |
| `Sources/LuttyCore/AutomationWorkflow.swift` | Add `ShotAutomationAction` (`detectAndSplit`, `autoPerShot`) and optional `shotGrades` diffing to `AutomationStep`. |
| `Sources/LuttyCore/PortableEditRecipe.swift` | Keep `PortableEditRecipe` clip-level by default; add optional `RecipeGroup.shotGrades` (off by default in export recipe picker so single-clip recipes stay portable, opt-in when copying between identical multi-shot timelines). |
| `Sources/LuttyCore/Shortcuts.swift` | Add `detectShots`, `acceptAllShotSplits`, `nextSuggestedCut`, `previousSuggestedCut`, `toggleGradeScope` to `ShortcutAction` under `.timeline` / `.styles` groups. |
| `Sources/LuttyCore/TutorialGuide.swift` | Add `TutorialGuide.multiShot` and `TutorialAction.Kind` cases `.detectShots`, `.acceptShotSplits`, `.selectShotScope`, `.shotAuto`. |
| `Sources/LuttyApp/LibraryStore.swift` | Add `var shotGrades: [UUID: ShotGradeOverride]?` to `LibrarySnapshot.Edit` (optional with `nil` default so existing `library.sqlite` databases decode without migration). |
| `Sources/LuttyApp/TimelineEditor.swift` | Add `Detect Shots` button next to `SplitAtPlayhead`, render `SuggestedSplitOverlay`, render `3 pt` top `ShotColorTag` bar and override indicator dot on each kept segment, wire segment right-click menu items, and dock `ShotDetectionReviewBar`. |
| `Sources/LuttyApp/StylesPanel.swift` & `PicturePanel.swift` | Insert `GradeScopeHeader` above adjustments when `keptSegments.count > 1`; route slider/Auto/style-layer mutations through `Workspace` to either clip base or active `ShotGradeOverride`; add `ShotListSection` to `StylesPanel`. |
| `Sources/LuttyApp/LuttyApp.swift` | Add transient per-media state `suggestedShots: [UUID: ShotDetectionResult]` (not persisted to SQLite until accepted), `gradeScope: GradeEditScope` (`.clip` \| `.shot(UUID)`), `detectShots(for:)`, `acceptSuggestedSplit(_:)`, `acceptAllSuggestedSplits()`, `autoGradeShot(_:)`, `autoGradeAllShots()`. Update `Workspace.edit(...)` to persist `shotGrades`. |
| `Sources/LuttyApp/BatchPanel.swift` | Add video-selection `Detect & Split` and `Auto Per Shot` actions backed by `BackgroundJobs`. |
| `Sources/LuttyApp/BackgroundJobs.swift` | Use `.analysis` job kind from `Plans/00-ml-foundation-NEXT.md` for shot detection and batch per-shot Auto. |
| `Sources/LuttyCLI/Workspace.swift`, `UIActions.swift`, `Contract.swift` | Mirror `shotGrades` on CLI `Decision`, expose `shots` subcommand and UI actions (`detect-shots`, `accept-shot-splits`, `select-shot`, `shot-auto`). |

### Data model and override resolution semantics

```swift
public struct ShotGradeOverride: Codable, Equatable, Sendable {
    public var label: String?
    public var colorTag: ShotColorTag?
    public var autoMode: AutoStyleMode?            // nil = inherit clip autoMode
    public var autoAdjustment: AutoAdjustment?     // computed over shot source range
    public var pictureDelta: ShotPictureDelta?     // additive deltas on top of clip PictureAdjustments
    public var styleLayersOverride: [StyleLayerDecision]? // nil = inherit clip styleLayers; non-nil replaces stack
    public var lookOverride: String?               // optional single-look override key
    public var lookStrengthOverride: Double?       // optional strength override
}
```

**Why additive deltas for Picture, replacement for Auto and Style Layers:**
- `PictureAdjustments` sliders (`exposure`, `contrast`, `highlights`, `shadows`, `warmth`, `tint`, `vibrance`, `saturation`, `sharpness`, `vignette`) are continuous offsets centered at `0`. Storing `ShotPictureDelta` additively means changing the clip's global `Exposure` by `+0.2 EV` shifts every shot together while preserving each shot's trim (`Shot 2` stays `+0.45 EV` relative to the clip). Clamping happens once after summing clip + shot delta.
- `AutoAdjustment` replaces the clip's `AutoAdjustment` for that shot because a shot's exposure/WB anchor is a direct measurement of that shot's pixels, not a delta over a whole-clip average.
- `styleLayersOverride` defaults to `nil` (inherits clip `styleLayers` cleanly). When a user adds, edits, or disables a creative style in `Shot N` scope, `styleLayersOverride` clones the clip's `styleLayers` on copy-on-write so per-shot creative look tweaks are completely independent and reversible via `Reset Shot`.
- **Pipeline placement:** `GradeEngine.render(_ image: CIImage, with grade: Grade, at time: Double?, includeText: Bool)` resolves the segment via binary search `TimelineSegment.containing(time, in: segments)` (`O(log N)` — microseconds even for 500 shots), merges `ShotGradeOverride` into an effective `Grade`, and runs the exact existing render graph. Preview (`Viewer.swift`) and export (`VideoExport.swift` / `ProductionExport.swift`) share this single code path, guaranteeing pixel-identical output.
- **Interaction with transitions (`Plans/32-transitions-LATER.md`):** During a transition between Shot A and Shot B, `TransitionComposer` calls `GradeEngine.render` independently on Frame A with `grade.resolvedGrade(forSegmentID: shotA.id)` and Frame B with `grade.resolvedGrade(forSegmentID: shotB.id)` before blending, preventing abrupt grade pops mid-dissolve.

### Caching, concurrency, and memory budgets

- **Cache payload.** It stores the raw per-frame `(singlePred: [Float16], allPred: [Float16])` arrays plus source frame timestamps (~4 bytes/frame = ~72 KB for a 10-minute 30 fps clip). Re-running with a different sensitivity threshold reads the cached probability vector in `< 5 ms` without touching the video decoder or Core ML.
- **Concurrency:** `ShotDetector` runs as a Swift `actor` backed by a detached cooperative `Task` with `Task.checkCancellation()` checked every 50-frame hop. Video decode uses a streaming `AVAssetReader` (`kCVPixelFormatType_32BGRA`, downscaled via `vImage` into a reused ring buffer of 100 `48×27` frames).
- **Memory budget:** Peak memory during TransNetV2 inference is bounded to `< 60 MB` regardless of clip duration (100-frame ring buffer = `100 × 48 × 27 × 4 B ≈ 518 KB` + Core ML model weights `~16–31 MB` + single active `CVPixelBuffer`).

---

## CLI contract

Consistent with `CLI.md`, all commands return structured JSON with `--json` (default for programmatic usage) and non-zero exit codes on invalid inputs.

```bash
# Detect shots (uses cached analysis unless --no-cache; respects ModelStore)
lutty-cli shots detect <media-path> \
  [--engine auto|transnetv2|heuristic] \
  [--sensitivity low|balanced|high] \
  [--min-shot-seconds 0.5] \
  [--no-cache] [--json]

# Apply detected (or explicit) splits to a clip in the workspace
lutty-cli shots split <media-path> \
  [--from-detect] [--sensitivity balanced] \
  [--at <seconds>[,<seconds>...]] \
  [--workspace <path>] [--json]

# Compute per-shot Auto on one shot or all shots
lutty-cli shots auto <media-path> \
  [--shot <index-or-uuid> | --all] \
  [--mode balanced|highlight-safe|clean-neutral] \
  [--workspace <path>] [--json]

# Inspect, override, or reset per-shot grades
lutty-cli shots list <media-path> [--workspace <path>] [--json]
lutty-cli shots set <media-path> --shot <index-or-uuid> \
  [--exposure <ev>] [--contrast <v>] [--warmth <v>] [--tint <v>] \
  [--look <name>] [--look-strength <0..1>] [--tag <color>] [--label <text>] \
  [--workspace <path>] [--json]
lutty-cli shots reset <media-path> (--shot <index-or-uuid> | --all) \
  [--workspace <path>] [--json]

# UI parity actions (Sources/LuttyCLI/UIActions.swift)
lutty-cli ui action detect-shots
lutty-cli ui action accept-shot-splits
lutty-cli ui action select-shot --value <index>
lutty-cli ui action shot-auto
```

**Example JSON output (`lutty-cli shots detect`):**
```json
{
  "media": "/path/to/clip.mp4",
  "engine": "transnetv2",
  "modelVersion": "1.0",
  "cached": false,
  "durationSeconds": 18.4,
  "frameRate": { "numerator": 30000, "denominator": 1001 },
  "boundaries": [
    {
      "index": 1,
      "sourceTimeSeconds": 4.2042,
      "sourceTimeValue": 504504,
      "sourceTimeScale": 120000,
      "frame": 126,
      "kind": "cut",
      "confidence": 0.94
    }
  ]
}
```

---

## Verification

### Unit tests (`Tests/LuttyCoreTests/`)

- `ShotDetectionTests.swift`:
  - Synthetic fixture built in-test by concatenating 4 distinct color/pattern segments from `Samples/Extra/Lavender-Rec709.mp4` and `Samples/Media/SLog3-Cine-MovingChart.mp4` (3 hard cuts + 1 12-frame dissolve).
  - Heuristic engine acceptance: recalls `>= 3/3` hard cuts within `±2 frames`, `0` false positives on static or smooth-pan segments.
  - TransNetV2 Core ML engine (gated when model present in test cache): recalls `3/3` hard cuts within `±1 frame` and detects the dissolve window within `±3 frames`; F1 delta vs PyTorch CPU reference `< 0.5%`.
  - Sensitivity re-thresholding test: toggling `low` / `balanced` / `high` returns updated boundaries in `< 5 ms` without invoking decoder.
  - Cancellation test: cancelling `ShotDetector` mid-clip exits cleanly within `< 100 ms` with no leaked `AVAssetReader`.
- `ShotGradingTests.swift`:
  - `Grade.resolvedGrade(at:segmentID:)` returns clip base when no override exists, additive `PictureAdjustments` delta + shot `AutoAdjustment` inside overridden shot, and reverts cleanly on the exact frame of the next shot.
  - `GradeEngine.analyze(source:with:range:scope:)` on a two-shot synthetic clip (dark shot + bright shot) produces exposure stops differing by `> 1.0 EV` between shots, whereas clip-wide `analyze` averages them.
  - `EditHistory` undo/redo round-trip for accept-all splits + per-shot Auto + shot override + reset shot.
  - `LibrarySnapshot.Edit` backward-compatibility test: decoding a v1 snapshot JSON without `shotGrades` succeeds cleanly with `shotGrades == nil`.
  - Preview vs Export pixel parity: frame rendered via `GradeEngine.render(..., at: t)` matches decoded frame from `VideoExport` at the same timestamp within `<= 1/255` mean channel delta.

### Performance & UI verification

- **Benchmark:** Run `lutty-cli shots detect` on a 60 s 1080p clip (M-series Mac); verify `< 1.5 s` (TransNetV2) and `< 0.8 s` (heuristic), peak RSS `< 60 MB` delta.
- **UI verification (`lutty-cli ui screenshot` & `view layout`):**
  - Verify `TimelineEditor` height stays within `40 pt` (floating suggestion review pill does not clip or overlap `AudioTimeline`).
  - Verify `StylesPanel` (`378 pt`) shows `Clip | Shot N` scope pill and `Shots` list cleanly without horizontal overflow or truncated labels.
  - Run `TutorialGuide.multiShot` step progression test verifying every `TutorialAction` advances cleanly.

---

## Stages

The native hard-cut detector and source-time split transaction are implemented. `shots detect` reads the first video track on the serial media queue and caches candidate timestamps and scores under `shots.heuristic`. `shots split` commits one undoable edit and keeps the speed and hold mapping. Exact source cuts beyond the legacy clock use workflow version 8. Generated fixtures verified hard cuts, NTSC and VFR timestamps, flashes, gradual changes, continuous motion, cache parity and cancellation. The Timeline menu and Shift-B run native detection and display suggested cuts on the edited clock. Accepting one or all records one edit. Labelled footage, timings and remaining physical checks are tracked in [Open issues](../OPEN_ISSUES.md). Dissolve detection, Vision verification and per-shot grades remain open.

1. **Stage 1 — Classical detector and shared analysis:** Implement `ShotDetection.swift`, `HeuristicShotEngine.swift` and the shared cache and Jobs route.
2. **Stage 2 — Timeline suggestions UI & batch split transaction:** Add `TimelineEdits.applySplits`, `TimelineEditor` `Detect Shots` button, dashed amber markers, `Accept All` / `Dismiss` review pill, and CLI `shots detect` / `shots split`.
3. **Stage 3 — Per-shot grading core & render/export parity:** Add `ShotGradeOverride`, `AutoAdjustment.Scope.shot`, `GradeEngine.analyze(source:with:range:scope:)`, `Grade.resolvedGrade(at:segmentID:)`, `EditHistory` `.shotGrades` field + conflict rules, `LibrarySnapshot.Edit` persistence, and CLI `shots auto|list|set|reset`.
4. **Stage 4 — Inspector UI, colored timeline segments, Batch, Automation & Tutorial:** Add `GradeScopeHeader` in `StylesPanel` and `PicturePanel`, `ShotListSection`, colored segment stripes & context menus in `TimelineEditor`, `BatchPanel` video actions, `AutomationStep` support, `Shortcuts`, and `TutorialGuide.multiShot`.

5. **Stage 5 — Optional TransNetV2.** After the checkpoint gate, convert the upstream TensorFlow weights to PyTorch, validate the 4D refactor against the upstream CPU path, and publish the Core ML artifact and manifest ID. Add the inline download and model selection in the existing Detect Shots control.

---

## Risks and open questions

The research authors track a TensorFlow checkpoint in their MIT repository. Read that grant with the pinned tree and training provenance before redistributing a converted model. The PyTorch checkpoint is a generated artifact from the author’s converter, and its quoted 30.5 MB size and Core ML FP16 performance are estimates. Run the upstream TensorFlow and PyTorch reference tests first. Keep the classical detector as the initial release and TransNetV2 disabled in the catalogue until provenance and parity pass. [Repository licence](https://github.com/soCzech/TransNetV2/blob/master/LICENSE) · [Tracked checkpoint](https://github.com/soCzech/TransNetV2/tree/master/inference/transnetv2-weights) · [Author’s conversion path](https://github.com/soCzech/TransNetV2/tree/master/inference-pytorch) · [Training sources](https://github.com/soCzech/TransNetV2#replicate-the-work)

- **FP16 vs FP32 precision on TransNetV2 ANE:** Until Stage 5 validates the 4D-refactored Core ML conversion against PyTorch CPU, we do not know whether FP16 (`~15.5 MB`) preserves cut recall on dark/low-contrast log footage (e.g. S-Log3). Mitigation: run parity suite on S-Log3 + Rec.709 clips in Stage 5; if FP16 drifts, ship FP32 (`~30.5 MB`) or mixed precision (keep temporal convs FP32) via `ModelStore`.
- **Log footage contrast before shot detection:** Un-normalized S-Log3 footage is flat and low-contrast, which can dampen classical histogram differences and slightly shift TransNetV2 probabilities trained on sRGB YouTube/ClipShots data. Mitigation: apply a lightweight Rec.709/gamma preview curve (using the clip's active `InputProfile` or fast `pow(x, 1/2.2)` LUT when `InputProfile.isLog`) to the `48×27` / `64×36` analysis proxy frames.
- **Splitting or merging a shot that already has overrides:** When a user splits `Shot 2` manually, should `Shot 2B` inherit `Shot 2`'s override or revert to clip base? Plan chooses **inherit on split** (cloning `ShotGradeOverride` onto the new segment UUID) so splitting a graded shot never causes a visual jump; merging/deleting reverts cleanly via `EditHistory`.
- **Re-detecting shots on an already-split clip:** Re-running `Detect Shots` should suppress suggestions that fall within `±3 frames` of an existing `TimelineEdits` cut so users do not see duplicate markers.
