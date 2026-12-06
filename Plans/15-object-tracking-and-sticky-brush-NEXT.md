# Object Tracking and the Sticky Object Brush

Pick one object in a video — either by finding every object in the paused frame and clicking its bounding box, or by roughly brushing over it in **Sticky Object** mode — attach a Style Layer (creative look or adjustment brush) to that object, and have the effect follow the object as it moves, scales and turns across the shot. Detection, segmentation and tracking all run on-device, build directly on the Smart Masks in [`Plans/10-smart-masks-NEXT.md`](10-smart-masks-NEXT.md) (`SmartMask`, `SmartMaskEngine`, `MaskTrackStore` `.lmask` packs, `SmartMaskTracker`) and the model, cache and Jobs foundation in [`Plans/00-ml-foundation-NEXT.md`](00-ml-foundation-NEXT.md), and render identically in preview and export. Plan 10 answers "the subject / a person / where I clicked"; this plan answers "**that** car, **that** dog, **that** coffee cup — for the whole clip".

## Why this is not already Plan 10

Plan 10's `Subject`, `Person` and `Click` masks are frame semantics, not object identities. `Subject` takes every salient foreground instance together, `Person` caps at four people with no persistent identity across an occlusion, and `Click` propagates one prompted matte but offers no way to discover what objects exist, no bounding-box picker, no per-object track the user can inspect and correct, and no brush gesture that means "the object under this scribble". Object tracking adds exactly that layer — **detect → choose one instance → give it a persistent track → bind a layer to the track** — while reusing Plan 10's segmentation, refinement, `.lmask` storage and export parity wholesale. No second mask system is introduced: an object layer is a `.smart` Style Layer whose `SmartMaskConfig` carries a new `object` kind plus an `ObjectTrackRef`.

|  | Plan 10 (shipped) | This plan (15) |
|---|---|---|
| Question answered | "Foreground / people / this click point" | "This one named object, wherever it goes" |
| Discovery | None — user already knows the category | **Find Objects** enumerates instances as labelled boxes on the paused frame |
| Brush meaning | Paint / erase matte pixels directly | **Sticky Object**: the stroke is a prompt; segmentation snaps it to the underlying object |
| Video behaviour | Matte propagation until a cut | Persistent track with confidence, occlusion/lost states and correction keyframes |
| Identity | None | Stable `trackID` + editable name per layer, shown in the timeline coverage bar |

## Experience

### Where it lives and why

- **Styles › Style Layers › Mask** (`StyleLayerControls.swift` / `StyleLayerMaskRow.swift`): the compact Mask picker gains one value, **`Object`**, giving `Whole · Subject · Person · Click · Object · Depth · Brush` (Depth from [plan 11](11-depth-effects-NEXT.md)). Choosing what a look touches already lives here; an object is one more answer to the same question, so no new tab, rail item or mode is added. Both creative layers (`styleKey`) and adjustment-brush layers from [plan 33](33-style-controls-brushes-and-media-tray-NEXT.md) (`adjustments`) can bind to a track, which is what makes "warm only the red car" and "lift shadows only on that face's jacket" the same gesture.
- **Viewer overlay** (`SmartMaskOverlay` extended, mounted in `previewCanvas`): in Object mode the paused frame shows detection bounding boxes with labels; hovering a box previews its matte; the bound object's box and matte outline follow the playhead during scrub and playback. In Sticky Object mode the same canvas hosts the brush (`StyleBrushCanvas.swift`) with a distinct dashed prompt stroke.
- **Brush tool block** (`StyleBrushToolBlock.swift`, per [plan 34](34-brush-layers-adjustments-UI-NEXT.md)): the brush header gains a segmented `Paint | Sticky Object` control, visible on brush and smart-mask layers. `Paint` is today's behaviour and stays the default; `Sticky Object` reinterprets the next stroke as an object prompt. Putting the toggle on the brush itself — rather than only in the Mask picker — is the point of the feature: the user is already painting when they decide the paint should stick.
- **Timeline** (`TimelineEditor.swift`): reuses Plan 10's 4 pt mask-coverage band in the video strip, extended with per-track states — solid for tracked, hatched for occluded/lost, a diamond at each user correction keyframe, and a hard stop at cuts. No new lane is added ([plan 62](62-visual-nle-timeline-UI-NEXT.md) may surface tracks as badges later).
- **Viewer context menu** (Style Layer selected): `Find Objects`, `New Layer for Object…`, `Track Object`, `Correct Track Here`, alongside Plan 10's existing mask actions.

### Primary workflow A — Find Objects, click one, style follows it

1. The user pauses a clip on a clear frame, opens **Styles** (`⌘2`), adds a layer (say `Teal & Amber`, or **New Adjustment Brush** with `Exposure +0.7`), and sets its **Mask** picker to **Object**.
2. Lutty immediately analyses the paused frame on-device (status row: `Finding objects…`, typically < 300 ms; see latency targets). The viewer draws one bounding box per detected instance, each labelled with the best available name and confidence — `Person 1 · 96%`, `Dog · 88%`, `Car · 91%`, `Object 4 · 74%` — and the inspector shows the same list as an **Object strip**: one thumbnail chip per instance, sorted by size, mirroring Plan 10's Person chips and [plan 12](12-face-privacy-LATER.md)'s Face Review Strip.
3. Hovering a box or chip previews that instance's matte as a translucent cyan highlight with a crisp outline, so the user can tell two overlapping objects apart before committing. **Clicking** a box or chip binds the layer to that object: Lutty segments it precisely (Vision instance matte, refined by SAM 2.1 when available), names the layer `Teal & Amber · Car` (editable), and flashes the matte outline for 400 ms as confirmation. Everything the layer does now applies only inside that matte.
4. Because the source is video, the mask status row offers `Current frame only · [Track Segment] [Track Whole Clip]` exactly as in Plan 10. **Track Segment** is the primary action. Tracking runs in the background (inline progress + Jobs tray, cancellable, playback stays usable) and the coverage band fills in as frames complete; scrubbing shows the box and matte riding the object.
5. If the object is occluded, leaves the frame, or the tracker's confidence collapses, the track enters **Lost** for that span instead of smearing the effect onto whatever replaced it: the coverage band hatches, the viewer shows a small `Object lost — click it to correct` badge when the playhead is inside the span, and the layer simply applies nothing there. When the object reappears and is re-identified with enough confidence, the track resumes and the band shows the join.
6. To fix drift, the user scrubs to a bad frame and clicks the object again (or chooses `Correct Track Here` and drags its box). That click becomes a **correction keyframe**: the matte is re-segmented at that frame and the track is re-propagated between the neighbouring keyframes, leaving verified spans untouched. Each correction is one undoable edit.
7. The user switches to **Export** (`⌘5`) and exports. Any untracked remainder of the clip is tracked during export preparation with a warning in the export plan (Plan 10 behaviour), and the rendered pixels match the preview frame-for-frame.

### Primary workflow B — Sticky Object brush

1. The user selects a Style Layer (Mask `Brush`, or any mask with **Refine with Brush** on) and sets the brush header to **Sticky Object**. The cursor gains a small magnet badge and the brush preview ring turns dashed, signalling that the stroke is now a prompt, not paint.
2. The user scribbles loosely over part of one object — a few strokes across a jumper, say. Partial coverage is fine and expected; the stroke does not need to fill or outline the object. `Erase` strokes in Sticky mode mean "not this", marking neighbouring objects or background to exclude.
3. On mouse-up, Lutty runs **single-object segmentation seeded only by that stroke**: the stroke's interior samples become positive prompts, erase samples and a ring just outside the stroke become negative prompts, and the stroke's bounding box (grown by 25%) becomes the box prompt and search region. Detection is deliberately *not* run over the whole frame — the brush has already said where to look, which keeps it fast and makes it work on objects the generic detector misses (an unlabelled prop, a logo, part of a larger object).
4. The resulting matte snaps to the object's real edges and is shown for acceptance in place: the layer's mask converts from raw brush strokes to an `Object` smart mask named after the best label found inside the region (`Object · 82%` if none). The original sticky stroke is kept in the edit as the object's seed prompt — deleting it deletes the object binding — while any later ordinary `Paint`/`Erase` strokes refine the tracked matte per-frame-region exactly as Plan 10 brush-over-smart-mask compositing already does.
5. On video the same `Track Segment / Track Whole Clip` offer appears, seeded from the brushed frame, and steps 5–7 of workflow A apply unchanged. On a still, the workflow ends at the snapped matte.

The two workflows are interchangeable views of one track: a track created from a box can be corrected with a sticky stroke at a later frame, and a sticky-created track appears in the Object strip alongside detected ones.

### Secondary workflows

- **One look per object**: right-click any detection box → `New Layer for Object…` creates a fresh layer pre-bound to that instance, so grading three cars differently is three clicks, not three trips through the Mask picker.
- **Everything except that object**: `Duplicate Layer with Inverted Mask` (Plan 10) on an object layer grades the world minus the tracked object — e.g. desaturate the street, keep the car in colour as it drives through.
- **Still photos**: Find Objects and Sticky Object work identically with tracking controls hidden; this is also the fastest way to mask one item among many similar ones (the middle flower, the left cup) where `Subject` would take all of them.
- **Re-track after timeline edits**: splitting, trimming or retiming ([plan 42](42-speed-changes-NEXT.md)) keeps tracks in source time via `TimelineTimeMap` (Plan 10 Stage 3 alignment); newly exposed source frames show as untracked in the coverage band with a one-click `Track` offer, never a silently wrong matte.
- **CLI / Automation**: a script lists objects on a frame, binds a layer to one by index, box or seed point, and tracks it headlessly (see CLI contract). Automation records the *seed* (box/point/stroke + frame time), not the pixels, so replay re-detects deterministically on the same source and warns — like Plan 10 `Click` prompts — when replayed onto different framing.

### Exact controls, states, shortcuts, and mockups

```text
Mask  [ Object ▾ ]
  On-device · 6 objects found · Tracked 00:00–00:08.00   [Overlay ▾]

  Objects (click one to style it · ⇧-click adds a layer)
  ┌────────┐ ┌────────┐ ┌────────┐ ┌────────┐
  │ [crop] │ │ [crop] │ │ [crop] │ │ [crop] │  ▸
  │ Car ●  │ │Person 1│ │  Dog   │ │Object 4│
  └────────┘ └────────┘ └────────┘ └────────┘
   91% bound  96%        88%        74%

  [ Track Segment ] [ Track Whole Clip ]        [ Invert ]
  [ Correct Here… ] [ Re-track ]  [ Clear Object ]

  ▼ Refine Mask   (Feather / Expand / Fine Edges — Plan 10, unchanged)
    [ ] Refine with Brush     Brush: [ Paint | Sticky Object ]
```

Viewer, paused frame in Object mode:

```text
  ┌──────────────────────────────────────────────┐
  │        ┌─ Person 1 · 96% ─┐                  │
  │        │                  │    ┌─ Dog · 88% ─┐│
  │  ┌─ Car · 91% ────────┐   │    │             ││
  │  │  (bound: accent,   │   └────┘             ││
  │  │   matte on hover)  │                      ││
  │  └────────────────────┘          └───────────┘│
  └──────────────────────────────────────────────┘
```

| Control | Placement | Default | Tooltip (`OptionTooltip`) | Accessibility name |
|---|---|---|---|---|
| `Object` Mask picker value | `StyleLayerMaskRow` Mask picker | — | `"Style one detected or brushed object and follow it through the video. Runs on this Mac."` | `"Mask source: Object"` |
| `Find Objects` / `Re-find` | Mask status row (Object mode) + viewer context menu | Runs once on entering Object mode | `"Find the objects in this frame so you can pick one."` | `"Find objects in this frame"` |
| Detection box / Object strip chip | Viewer overlay + inspector strip | None bound | `"Click to apply this layer to <label> only."` | `"<label>, <confidence> percent, <bound or not bound>"` |
| `Paint \| Sticky Object` | Brush tool block header | `Paint` | `"Sticky Object treats your stroke as 'this object' and snaps the mask to its edges."` | `"Brush mode"` |
| `Track Segment` / `Track Whole Clip` / `Re-track` | Mask action row (video only) | Hidden on stills | `"Follow this object across frames until the next cut."` | `"Track object across video"` |
| `Correct Here…` | Mask action row + `Object lost` badge | Disabled until a track exists | `"Click the object on this frame to fix the track from here."` | `"Correct object track at playhead"` |
| `Clear Object` | Mask action row | Disabled until bound | `"Detach this layer from its object. The style stays; the mask returns to Whole Frame."` | `"Clear object mask"` |

**States** (extending Plan 10's mask states, same status-row grammar per [plan 65](65-ux-foundations-UI-NEXT.md)):

- **No object yet**: Object mode chosen, detection not run or frame changed — `Find Objects` is the primary action; the layer applies nothing rather than falling back to the whole frame.
- **Detecting**: inline spinner `Finding objects…`; previous boxes stay visible but dimmed until replaced; scrubbing cancels and re-targets detection to the new paused frame.
- **Objects found, none bound**: boxes + strip shown; status reads `6 objects found — click one`.
- **Bound, current frame only**: matte on the seed frame; `Track Segment` promoted.
- **Tracking**: determinate progress `Tracking Car · 142 / 240 frames` inline and in Jobs; finished frames are immediately scrubbable.
- **Tracked**: `Tracked 00:00–00:08.00 · 2 corrections`.
- **Lost / occluded span**: hatched coverage, viewer badge inside the span, layer inactive there; one click on the reappeared object resumes the track.
- **Stale**: source, crop-independent timeline or seed changed — amber dot, `Needs update`, one-click `Re-track`; the last good mattes keep rendering until replaced.
- **Nothing found**: `No objects found in this frame — try Sticky Object brush, Click, or another frame.` Never a dead end.

**Shortcuts (`Shortcuts.swift`, `.styles` scope):** `findObjects` (default unassigned, user-bindable; candidate `⇧⌥O` if free at implementation), `toggleStickyBrush` (hold-to-preview semantics avoided — a plain toggle, default unassigned), `correctObjectTrack` (default unassigned). Plan 10's `toggleMaskOverlay` (`M`) and `invertMask` (`⇧I`) apply to object mattes unchanged; `[` / `]` resize the sticky brush as they do the paint brush.

### History, Automation, Batch, Export, Tutorials, and Settings

- **History (`EditHistory`)**: binding (`"Mask Car on Layer 1"`), sticky strokes (`"Stick Brush to Object"`), corrections (`"Correct Object Track"`) and tracking-scope choices record under `.styles` with Plan 10's coalescing; tracked matte pixels stay outside undo snapshots in the analysis cache, so undo is instant.
- **Automation (`AutomationWorkflow`)**: `smartMask` already serialises through `AutomationStep.styleFields`; the object seed (kind, source time, box/points/sticky stroke, label) rides along and is validated like `Click` prompts. Replay onto the same source re-segments and re-tracks; replay onto different media warns in `automation preview` (`"Object mask is specific to source framing"`) and offers `Subject` substitution, matching Plan 10 Batch behaviour.
- **Batch (`BatchPanel`)**: object tracks are never copied between files. A recipe carrying one is flagged per-file in the compatibility preview; the user may skip the layer or map it to `Subject`/`Person` for the batch, as with `Click` today.
- **Export (`ProductionExport`)**: identical contract to Plan 10 — preview and export share one matte resolver; untracked ranges are tracked during export preparation with a `ProductionExport.Plan.warnings` entry (`"Layer 1 object 'Car' will be tracked before encoding"`); Lost spans export as no-op for that layer, never as a frozen last matte.
- **Help Tutorials (`TutorialGuide`)**: add a tile `objectTracking` (`"Follow an Object"`, symbol `"scope"`) on a bundled clip with a moving subject, covering Find Objects → bind → Track Segment → one correction → export.
- **Settings**: no new Settings section. Detection confidence floor and the `≤ 100 MB` bundling rule follow [plan 00](00-ml-foundation-NEXT.md) / [plan 96](96-settings-and-configuration-pass-UI-NEXT.md); any optional detector model appears in `Settings › Models` like every other model.

### Latency targets & slow-machine behaviour

- Find Objects on a paused 1080p frame: **< 300 ms** on M1–M4 (Vision instance requests + thumbnails); box hover matte preview **< 50 ms** from the cached instance matte, SAM-refined matte **< 250 ms** on click.
- Sticky stroke → snapped matte: **< 300 ms** at 1080p working resolution (single-region SAM/Vision, no full-frame detection).
- Tracking throughput: **≥ 8 fps** at 1080p on M1 Pro+ (Plan 10's SAM-keyframe + flow-warp rate); the status row shows an elapsed/remaining estimate before `Track Whole Clip` on clips over 60 s and defaults the offer to `Track Segment`.
- Scrubbing during tracking never blocks: untracked frames under the playhead render without the layer and gain it live as their mattes land. On thermal pressure the `AnalysisScheduler` pauses tracking before it ever drops preview frames (plan 00 policy).

## Model and platform

Resolve every model by its plan 00 manifest ID through `ModelStore` / `ModelRuntime`, derive display names and byte counts from the active manifest, and never trigger a download from headless analysis unless the caller opts in. The feature is designed to ship with **zero new bundled bytes**: discovery uses system Vision requests and precision uses the already-bundled `sam2.1-small` (93.89 MB, Apache-2.0, plan 10). A labelled generic detector is an explicitly gated Stage 4 evaluation, not a dependency — boxes are useful with `Object N` labels alone.

| Capability | Engine | Licence | New bytes | Min macOS | Fallback |
|---|---|---|---|---|---|
| Enumerate instances with mattes | Vision `VNGenerateForegroundInstanceMaskRequest` (+ `VNGeneratePersonInstanceMaskRequest` for people) | System framework | 0 MB | 14.0 | Sticky Object / Click still work |
| Labelled boxes where Vision knows them | Vision `VNDetectFaceRectanglesRequest`, `VNDetectHumanRectanglesRequest`, `VNRecognizeAnimalsRequest`, `VNDetectRectanglesRequest` | System framework | 0 MB | 14.0 | Unlabelled `Object N` + thumbnail chip |
| Precise matte for the chosen instance / sticky region | SAM 2.1 Small (`sam2.1-small`, plan 10) seeded by box + sampled ± points | Apache-2.0 | 0 MB (already bundled) | 14.0 | Raw Vision instance matte + guided-filter `Fine Edges` |
| Box tracking between mattes | Vision `VNTrackObjectRequest` (Rev 2) | System framework | 0 MB | 14.0 | Flow-warped box from matte bounds |
| Matte propagation | Plan 10 hybrid: SAM keyframes + `VNGenerateOpticalFlowRequest` Rev 2 warp + guided filter | System framework / Apache-2.0 | 0 MB | 14.0 | Per-frame re-detection + nearest-instance match |
| *(Stage 4, gated)* open-vocabulary labels ("red car", "coffee cup") | Candidate detector **to be selected** only after licence, provenance, size (≤ 100 MB to bundle) and on-device accuracy gates in plan 00 pass | TBD — no checkpoint is approved by this plan | TBD | 14.0 | Feature ships complete without it |

Detection results from the Vision requests are merged into one instance list by matte/box IoU (≥ 0.5 merges, keeping the most specific label: `Person` > `Face` > `Animal` > `Object`), so the user never sees the same thing twice under two names. All analysis runs on the neutral log-rendered frame for S-Log3/log sources, as Plan 10's `SmartMaskEngine` already does; masks are stored in oriented clean-aperture source coordinates and warped with the picture through crop, stabilisation ([plan 41](41-stabilisation-NEXT.md)) and retiming, so changing geometry never invalidates a track.

**Known ceiling, stated plainly:** Apple's Core ML SAM 2.1 omits the video memory modules (Plan 10, Risks), so identity through long full occlusions relies on re-detection + appearance matching and will sometimes need a one-click correction. The UI is built around that honesty — Lost spans and correction keyframes are first-class, not error states.

## Implementation

Use plan 00's `AnalysisCacheKey` with `SourceFingerprint`, feature IDs `objects.detection`, `objects.matte` and `objects.track`, the backend ID and version, and parameters covering oriented source PTS, seed prompts (canonicalised like `SmartMaskPrompt.Canonical`), detector revisions, SAM receipt and tracker version. Feature wrappers use `AnalysisCache` / `AnalysisArtifactStore` for payloads and `AnalysisScheduler` through `workspace.ml` for cancellable work, with Jobs progress after 500 ms. Per-frame mattes reuse `MaskTrackStore`'s chunked LZ4 `.lmask` v1 packs unchanged — an object track is a named, confidence-annotated view over the same storage Plan 10 already proves in export.

### Core types and files to add (`Sources/LuttyCore/`)

1. **`ObjectTrack.swift`**:
   - `public struct DetectedObject: Codable, Hashable, Sendable, Identifiable` — `id` (stable within one detection pass), `label: String` (`"Car"`, `"Person 1"`, `"Object 4"`), `confidence: Double` (`0...1`), `box: CGRect` (normalised oriented source space, top-left origin, matching `SmartMaskPrompt`), `sourceTime: Double?`, `instanceIndex: Int?` (Vision instance identity where available).
   - `public enum ObjectSeedKind: String, Codable, Sendable` — `detectedBox`, `stickyStroke`, `correction` (how each keyframe anchor was created; drives Automation replay and history labels).
   - `public struct ObjectKeyframe: Codable, Hashable, Sendable` — `sourceTime: Double`, `seed: ObjectSeedKind`, `prompts: [SmartMaskPrompt]`, `stickyStrokes: [StyleBrushStroke]` (empty unless seeded by brush), `box: CGRect`.
   - `public struct ObjectTrackRef: Codable, Hashable, Sendable` — `trackID: UUID`, `name: String` (user-editable, defaults to the detection label), `label: String`, `keyframes: [ObjectKeyframe]` (≥ 1, sorted by `sourceTime`, capped at 256), `scope: MaskTrackScope`. Validation mirrors `SmartMaskConfig`: finite normalised geometry, prompt tokens within `SmartMaskPrompt.maximumTokens`, stroke point caps from `StyleLayers`.
   - `public enum ObjectTrackState` (runtime, non-persisted): `unbound`, `seeded`, `tracking(progress)`, `tracked(coverage)`, `lost(range)`, `stale` — computed by the resolver from `.lmask` coverage + confidence sidecar, never stored in the recipe.
2. **`ObjectDetectionEngine.swift`** (actor, beside `SmartMaskEngine.swift`):
   - `detect(in: CGImage, at sourceTime: Double?) async throws -> [DetectedObject]` — runs the Vision instance/label requests above on one neutral-rendered frame, merges overlaps by IoU, sorts by area, and returns boxes plus lazily-resolved instance mattes (hover preview must not force SAM on every instance).
   - `segment(object: DetectedObject, in: CGImage) async throws -> CIImage` and `segmentSticky(strokes: [StyleBrushStroke], eraseStrokes: [StyleBrushStroke], in: CGImage) async throws -> (matte: CIImage, box: CGRect, prompts: [SmartMaskPrompt])` — the sticky path samples stroke centrelines (≤ 8 positive points, spread by arc length), builds negatives from erase strokes + a dilated ring outside the stroke bounds (≤ 4 points), grows the stroke bbox by 25% as the box prompt, and calls the existing `SAM2MatteProvider` / Vision instance fallback. Detection over the full frame is *not* run on this path.
   - All Vision calls follow Plan 10's macOS 14 conventions (`VNImageRequestHandler`, `setComputeDevice(_:for:)`).
3. **`ObjectTracker.swift`** (builds on `SmartMaskTracker.swift`, does not fork it):
   - Extends the hybrid propagator with a per-frame confidence record (`tracked | occluded | lost | cut`, `matteIoU`, `flowValidFraction`) stored as a small sidecar next to the `.lmask` pack in `AnalysisArtifactStore`, keyed identically.
   - Propagation between keyframes: `VNTrackObjectRequest` carries the box every frame; SAM re-prompts on Plan 10's keyframe rule (every 3 frames or warped-vs-previous IoU < 0.88); forward–backward flow consistency drops occluded prompt points. If box confidence < 0.3 or valid flow < 20% for 5 consecutive frames, the span is marked **Lost** and propagation stops smearing; re-detection every 15 frames inside a Lost span looks for a reappearing instance whose matte/appearance matches the last good keyframe (IoU ≥ 0.3 with the flow-predicted box, or user correction) before resuming.
   - Cuts stop the track exactly as Plan 10 (`MaskCutDetector` + `TimelineEdits` boundaries); a track never crosses a cut silently — the user re-seeds or confirms `Continue Track Here` on the new shot, which appends a correction keyframe.
   - Correction re-propagation is bounded to the interval between the neighbouring keyframes, so fixing second 6 never re-runs seconds 0–5.

### Files to change (existing types and functions)

- **`Sources/LuttyCore/SmartMask.swift`**: add `SmartMaskKind.object` (`"object"`, title `"Object"`, feature ID `objects.matte`, included in `isSupported`) and `public var objectTrack: ObjectTrackRef? = nil` on `SmartMaskConfig` (optional → existing persisted JSON decodes untouched; `PortableEditRecipe` keeps the seed keyframes and drops nothing, since seeds are the portable part).
- **`Sources/LuttyCore/SmartMaskResolver.swift` / `SmartMaskEngine.swift`**: resolve `.object` by looking up the track's `.lmask` matte at the requested source time (nearest frame, Lost/cut spans resolve to `nil` = layer inactive); stills resolve the seed keyframe matte through `ObjectDetectionEngine`. Refinement (`feather`/`expand`/`fineEdges`/`invert`) and brush-over-matte compositing then run exactly as for every other smart kind.
- **`Sources/LuttyCore/StyleLayers.swift`**: no new `StyleMaskMode` case — `mask == .smart` with `smartMask.kind == .object` is the binding, so history diffing, `GradeEngine.applyStyleLayers` and export need no new branches beyond the resolver.
- **`Sources/LuttyCore/EditHistory.swift`**: specific inferred labels (`"Mask Object"`, `"Stick Brush to Object"`, `"Correct Object Track"`, `"Track Object"`) when only `objectTrack` changed.
- **`Sources/LuttyCore/AutomationWorkflow.swift` & `PortableEditRecipe.swift`**: `smartMask` already flows through `styleFields`; add bounds validation for `ObjectTrackRef` (keyframe/prompt/stroke caps) and the Batch/Automation framing warning above. Recipe and Automation format versions bump per the owning plans' conventions at implementation time.
- **`Sources/LuttyCore/Shortcuts.swift`**: add `findObjects`, `toggleStickyBrush`, `correctObjectTrack` in the `.styles` group/scope (unassigned defaults; guarded decode for older profiles like plan 50's `findSimilar`).
- **`Sources/LuttyApp/StyleLayerMaskRow.swift`**, **`WorkspaceSmartMasks.swift`**, **`SmartMaskOverlay.swift`**, **`StyleBrushCanvas.swift`**, **`StyleBrushToolBlock.swift`**, **`WorkspaceBrushes.swift`**, **`Viewer.swift`**, **`TimelineEditor.swift`**:
  - Mask picker gains `Object`; the status/action rows, Object strip (chips cropped via the existing thumbnail path) and states above live in the mask row, following [plan 34](34-brush-layers-adjustments-UI-NEXT.md)'s compact layer-list + focused-settings layout and [plan 65](65-ux-foundations-UI-NEXT.md) status/scope grammar — no new card chrome.
  - `SmartMaskOverlay` draws detection boxes/labels, the bound box, hover matte and the Lost badge through `FrameTransformStack` so boxes stay glued through crop/zoom/stabilisation preview transforms; pointer hits invert the same transform into source coordinates (Plan 10 rule).
  - `StyleBrushCanvas` gains the sticky stroke style (dashed, magnet cursor) and hands completed strokes to `segmentSticky` instead of appending paint strokes when Sticky Object is active; Escape during a sticky stroke cancels back to `Paint` without touching the edit.
  - `Viewer.Renderer.RenderKey` already keys on `maskRevision`; object detection results and track-state changes bump the same revision.
  - `TimelineEditor`'s coverage band reads the confidence sidecar for hatching and correction diamonds; clicking a Lost span seeks there and arms `Correct Here…`.
- **`Sources/LuttyCore/LibraryStore/LibraryStore.swift`**: no migration — `styleLayers` (with `smartMask.objectTrack`) already persist in `library.sqlite`; detection results and `.lmask` packs stay in the analysis cache, rebuildable from seeds.

### Memory and cache budgets

Identical ceilings to Plan 10 unless noted: `.lmask` at ≤ 1024 px long edge, LZ4 ≈ 35–80 KB/frame, 32-frame decode ring (~19 MB) and 64 MB RAM cap across active smart layers — object tracks share that cap rather than adding their own, so three tracked objects evict LRU frames instead of tripling memory. The confidence sidecar is < 100 KB per minute of video. Detection thumbnails reuse the preview cache at chip size; no full-resolution crops are retained.

## CLI contract

Consistent with `CLI.md` (`version: 1`, `ok`, `result` / `error`, exit codes `0`/`1`/`2`/`3`), extending Plan 10's `mask` family rather than adding a parallel one:

```sh
# List objects detected on one frame (boxes, labels, confidence)
lutty-cli --workspace "$session" mask objects [--time 1.2] [--min-confidence 0.5]

# Bind a layer to an object: by detection index from `mask objects`, by box, or by sticky seed point
lutty-cli --workspace "$session" mask set --layer 0 --kind object \
  (--object 2 | --box 0.2,0.2,0.6,0.7 | --seed-point 0.52,0.48) \
  [--name "Red Car"] [--invert] [--feather 0.15] [--expand 0.04] [--fine-edges on|off] [--time 1.2]

# Add a correction keyframe at a later frame and re-propagate between neighbours
lutty-cli --workspace "$session" mask correct --layer 0 --time 6.0 (--object 1 | --box 0.3,0.25,0.55,0.65 | --seed-point 0.4,0.4)

# Track, inspect (coverage, Lost spans, corrections) and export a matte — Plan 10 verbs, object-aware output
lutty-cli --workspace "$session" mask track  --layer 0 [--scope segment|clip]
lutty-cli --workspace "$session" mask status --layer 0
lutty-cli --workspace "$session" mask export --layer 0 "$scratch/matte.png" [--time 1.2]
lutty-cli --workspace "$session" mask clear  --layer 0
```

`mask objects` result:

```json
{
  "version": 1, "ok": true,
  "result": {
    "time": 1.2, "model": "apple.vision.foreground-instance-mask",
    "objects": [
      { "index": 0, "label": "Car", "confidence": 0.91, "box": { "x": 0.08, "y": 0.42, "width": 0.52, "height": 0.38 } },
      { "index": 1, "label": "Person 1", "confidence": 0.96, "box": { "x": 0.62, "y": 0.18, "width": 0.2, "height": 0.64 } }
    ]
  }
}
```

`mask status` on an object layer additionally reports `"objectTrack": { "name": "Car", "keyframes": [1.2, 6.0], "coverage": [{ "start": 0.0, "end": 8.008 }], "lost": [{ "start": 3.4, "end": 4.1 }] }`. `edit recipe` carries the binding inside `styleLayers[].smartMask` as `{ "kind": "object", "objectTrack": { "name": "Car", "keyframes": [ … ] }, "refinement": { … } }`. Requesting `--kind object` with no resolvable seed returns `E_USAGE`; a seed that segments to an empty matte returns `E_ANALYSIS_EMPTY` with a sticky/Click hint. `ui action` additions: `mask-objects` (run detection), `mask-object-select` (`{"index":0}`), `mask-sticky` (`{"points":[[0.4,0.5],[0.45,0.52]]}`) for headless GUI verification.

## Verification

Tests follow `AGENTS.md`: tiny generated media (64×36, ~1 s synthetic clips) in the fast suite with a `.timeLimit` per suite; real-footage quality sweeps belong in a `Scripts/` probe that prints numbers, not in tests.

- **Unit tests (`Tests/LuttyCoreTests/ObjectTrackTests.swift`)**:
  - Codable round-trip of `StyleLayerDecision` / `SmartMaskConfig` with and without `objectTrack`; pre-plan JSON decodes with `objectTrack == nil`; invalid geometry/prompt-overflow seeds are rejected.
  - Sticky prompt derivation: a synthetic stroke yields ≤ 8 spread positives inside the stroke bounds, negatives outside the 25%-grown box, and a box prompt within `SmartMaskPrompt.maximumTokens`.
  - Detection merge: overlapping synthetic instance/label pairs (IoU ≥ 0.5) collapse to one `DetectedObject` keeping the most specific label.
  - Tracker state machine on a generated clip (bright square translating across a dark background, then 10 occluded frames behind a bar, then reappearing): coverage marks the occluded span Lost, no matte pixels land on the occluder, and the track resumes within 3 frames of reappearance *or* stays Lost awaiting correction — never silently binds to a second distractor square.
  - Correction bounding: correcting at `t = 6 s` re-propagates only between the neighbouring keyframes (assert via tracker frame counters), and a single Undo removes the correction and its mattes.
  - Cut behaviour: two-scene synthetic clip stops the track at the cut (Plan 10 `MaskCutDetector` fixture reused); exporting across the cut renders the layer inactive after it.
- **Bundled-sample acceptance** (gated on the bundled `sam2.1-small` like Plan 10's fixtures):
  - `Samples/Extra/Lavender-Rec709.mp4` — bind the lavender foreground via Sticky Object and via Find Objects; both seeds must produce mattes with mutual IoU ≥ 0.85 on the seed frame.
  - A bundled clip with a moving subject (final fixture chosen at implementation from `Samples/Extra/`): after `Track Segment`, sampled-frame mattes contain the object's known seed point at ≥ 90% of non-Lost frames, and preview-vs-export frames match at PSNR ≥ 48 dB (Plan 10 parity bar).
  - Still `Samples/Extra/Sony-RX100V-Flower.ARW`: Find Objects returns the flower/pot as a distinct instance from background objects; binding it changes only its pixels (outside-matte pixels within ±1/255 of the unlayered render).
- **Performance**: benchmark rows added to the Plan 10 harness — detection median/p95 < 300 ms, sticky snap < 300 ms, tracking ≥ 8 fps at 1080p, three simultaneous object layers stay within the shared 64 MB matte RAM cap.
- **UI & tutorial checks**: `lutty-cli ui screenshot --page looks` in Object mode (boxes/strip fit the ~378 pt inspector, no truncation), `ui action mask-objects` + `mask-sticky` headless state checks, and `tutorial verify objectTracking`. Live-GUI items (hover feel, box label legibility at small window sizes, VoiceOver on the Object strip) are recorded in `OPEN_ISSUES.md` at implementation, per repo convention that agents verify headlessly.

## Stages

1. **Stage 1 — Detect and bind on stills + seed frame**: `ObjectTrack.swift`, `ObjectDetectionEngine` (Vision enumeration + merge), `SmartMaskKind.object` + `SmartMaskConfig.objectTrack`, resolver for a single frame, Mask picker `Object` value, boxes/Object strip/hover preview, `mask objects` + `mask set --kind object` CLI. A still photo is fully shippable at the end of this stage.
2. **Stage 2 — Sticky Object brush**: `Paint | Sticky Object` brush mode, `segmentSticky` prompt derivation, stroke-to-object conversion with seed retention, sticky correction of existing tracks on one frame, `mask-sticky` UI action + tests.
3. **Stage 3 — Video object tracking**: `ObjectTracker` confidence sidecar over `SmartMaskTracker`, Lost/occlusion handling and re-detection, correction keyframes with bounded re-propagation, timeline coverage hatching/diamonds, `mask correct`, export-preparation tracking + warnings.
4. **Stage 4 — Parity and polish**: Automation/Batch framing warnings, `New Layer for Object…`, Help tutorial, shortcuts registration, performance harness rows. Separately and only if wanted: the gated labelled-detector evaluation (licence/provenance/size/accuracy per plan 00) — the feature must already feel complete without it.

Dependencies: [00](00-ml-foundation-NEXT.md) (models/cache/scheduler) and [10](10-smart-masks-NEXT.md) Stages 1–3 (both landed) are hard prerequisites; [33](33-style-controls-brushes-and-media-tray-NEXT.md) adjustment-brush layers and [34](34-brush-layers-adjustments-UI-NEXT.md) brush UI are the surfaces it binds to; [30](30-shot-detection-and-per-shot-grading.md) cuts, [41](41-stabilisation-NEXT.md) geometry and [42](42-speed-changes-NEXT.md) retiming are consumed through Plan 10's existing source-time/source-coordinate contracts, not re-implemented. [Plan 12](12-face-privacy-LATER.md)'s manual `Track Region` and any future Retouch ([plan 14](14-retouch-brushes-NEXT.md)) "follow this spot" behaviour should reuse `ObjectTracker` when they are built, rather than growing parallel trackers. Size: **L** (multi-stage, but each stage lands behind the existing `.smart` mask path).

## Risks and open questions

- **Identity switches between look-alikes**: two similar objects crossing can swap the track. Mitigation is conservative resumption (Lost beats wrong), matte-IoU continuity checks, and cheap corrections — but the owner should try the Stage 3 build on crowd/traffic footage before any "track everything" promises are made in Help copy.
- **What counts as an object**: Vision foreground instances favour salient whole objects; parts (a wheel, a sleeve) and flat regions (a poster on a wall) may only be reachable via Sticky Object, whose SAM seeding can also *grow* a part-seed into the whole object. Whether sticky segmentation should prefer the part or the whole when both fit the stroke (SAM returns candidate masks at multiple granularities) needs a prototype decision in Stage 2 — proposal: prefer the *smallest* candidate that covers ≥ 90% of positive stroke samples, since the brush already indicated extent.
- **Multiple objects on one layer**: v1 binds one layer to one track (⇧-click creates additional layers). A multi-object union on one layer is a small data change (`[ObjectTrackRef]`) but muddies correction and naming; defer until real use asks for it.
- **Label quality without a detector model**: `Object 4` is honest but plain. The Stage 4 gated evaluation decides whether open-vocabulary labels earn their bytes; thumbnail chips mean the feature never depends on getting names right.
- **Long-clip cache growth**: unchanged from Plan 10 (`.lmask` LRU under the plan 00 analysis-cache budget); three hour-long tracked objects will evict each other's oldest mattes and re-track on demand at export — acceptable, but the export-plan warning must say so with an estimate.
- **Interaction with Depth mask ordering**: inserting `Object` into the Mask picker must keep [plan 11](11-depth-effects-NEXT.md)'s `Depth`-before-`Brush` rule and Plan 34's compact row from wrapping at 378 pt — verify in Stage 1 screenshots at both supported window sizes.
