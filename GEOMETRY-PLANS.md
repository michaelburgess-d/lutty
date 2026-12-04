# Picture geometry and Auto Frame

## Worktree implementation

Picture → Crop & Framing offers Auto Frame, with Level Only, Frame Only and Compose Only in Options. Review the crop draft, then press Return to keep it or Escape to discard it. Scale and pinch resize the crop. Stretch adjusts source proportions independently.

The first implementation measures coherent luminance steps along nearly horizontal and vertical lines, fits the straighten and perspective controls, and places crop boundaries just inside the measured edges. In composition mode it tries modest trims that retain high-contrast detail and favour centre or thirds placement. Detected faces constrain the crop. For clips it samples five positions across retained footage and requires at least 80% agreement. A uniform image can produce no suggestion.

The design below also describes follow-up work, including candidate cycling, model-assisted outpainting, stabilization and subject tracking. The larger fixture corpus and real-photo tuning are pending.


Status: scope approved on 3 December 2026, covering the geometry controls, Auto Frame, the vignette move and every item under [Approved additions](#approved-additions). The comparison below records the pre-implementation baseline on that date. The Worktree implementation section above records progress. It follows the conventions of [NEXT-FEATURES.md](NEXT-FEATURES.md): design decisions first, then stages, then the CLI contract and verification.

## December 3 baseline and approved target

At the baseline Lutty supported an axis-aligned crop. `Grade` stores a `FrameCrop` aspect and an optional normalized `cropRectangle` (`Grade.swift:78`), and `GradeEngine.render` cuts that rectangle out after the style layers (`Grade.swift:150`). There is no rotation, flip, straighten, perspective or stretch anywhere in the edit model. The only rotation Lutty applies is the source's own orientation tag.

The comparison below uses the crop screen in iPhone Photos as the reference. Apple's guide documents crop handles and pinch, aspect presets with a lock, Rotate, Flip, and a slider to straighten or tilt vertically or horizontally. It documents no automatic framing button and no stretch. [Apple crop, rotate, flip and straighten guide](https://support.apple.com/guide/iphone/crop-rotate-flip-straighten-photos-videos-iph0f3ebb1dd/ios)

| Control on a phone crop screen | December 3 baseline | Planned |
|---|---|---|
| Rotate by 90° | None | **Rotate Left** and **Rotate Right** buttons. Lossless for the picture. |
| Flip (mirror) | None | **Flip Horizontal** and **Flip Vertical** buttons. Lossless. |
| Straighten dial | None | **Straighten** slider, −45° to +45° in 0.1° steps, with a fine grid while dragging. |
| Vertical and horizontal perspective | None | **Vertical** and **Horizontal** sliders, −30° to +30° of virtual camera tilt and pan. |
| Pinch to scale under a fixed frame | Crop handles only | **Scale** slider and pinch in crop mode, both resizing the crop about its centre. |
| Stretch | None | **Stretch** slider, 0.50× to 2.00× width, with desqueeze chips for 1.33×, 1.5×, 1.8× and 2×. |
| Aspect presets with a portrait/landscape swap | Eleven fixed tiles | Kept. A quarter turn swaps a tile for its counterpart. See [custom ratios](#approved-additions). |
| Automatic framing | None | [**Auto Frame**](#auto-frame), which sets straighten, perspective and the crop in one press. |
| Reset | Per slider, plus Reset Edits | **Reset Geometry** returns every value in this table to its default and keeps the colour edits. |

## Geometry model

Add one value type to Core and one field to `Grade`. Missing fields decode to the defaults, so existing libraries, recipes and workflows keep rendering exactly as they do now.

| Field | Range and default | Meaning |
|---|---|---|
| `quarterTurns` | 0 to 3, default 0 | Clockwise 90° turns of the oriented source. |
| `flipHorizontal`, `flipVertical` | default false | Mirror before turning. |
| `stretch` | 0.5 to 2, default 1 | Width multiplier applied to the source pixels. Uniform scale is already expressed by the crop, so one number is enough. |
| `vertical`, `horizontal` | −30 to 30, default 0 | Degrees of rotation of a virtual camera about its horizontal and vertical axes. |
| `focalLength35` | optional | 35 mm-equivalent focal length used by the perspective sliders. Snapshotted from metadata the first time either slider moves, 28 mm when unknown. |
| `straighten` | −45 to 45, default 0 | Degrees of in-plane rotation. Positive turns the picture counter-clockwise, matching the lower-left coordinates the crop already uses. |

**One transform, one resample.** The fields compose in the order of the table into a single 3 × 3 homography: flips and turns, then stretch, then `K · R(horizontal, vertical) · K⁻¹` with `K` built from `focalLength35` and the frame centre, then the straighten rotation. Apply it once with `CIPerspectiveTransform`. When only turns and flips are set, use an exact integer affine transform so those stay lossless. Modelling perspective as a camera rotation, with a stored focal length, keeps rectified shapes at their true proportions and makes the render a pure function of the `Grade` and the oriented source size. Preview, playback, frame grab and export then agree without reading metadata again. Clamp the two perspective angles so no source corner passes 80° off the virtual axis, which matters for ultra-wide lenses.

**Canvas and crop.** The transformed frame is a convex quadrilateral, the *picture quad*. Its bounding box, moved to the origin, is the *canvas*. The crop rectangle stays normalized from the lower-left, now relative to the canvas. With identity geometry the canvas is the source, so every stored rectangle keeps its meaning. A crop is valid when all four corners lie inside the picture quad. Empty corners are never rendered. Two closed-form helpers in `CropGeometry` cover every caller:

- `largest(aspect:centre:in quad)` scales a rectangle about a centre until the first corner touches a quad side. `FrameCrop.rectangle(in:)` becomes this with the canvas centre, so a preset tile or the Original tile gives the largest centred crop that fits the rotated picture.
- `fit(_:in quad)` shrinks an existing rectangle about its centre, keeping its aspect. `CropGeometry.adjust` calls it after each drag, replacing the 0…1 clamps.

**Behaviour while a slider moves.** Hold the crop's centre on the same source pixel, keep its aspect, restore as much of its pre-gesture size as fits, and shrink the rest. Dragging Straighten out and back to zero therefore returns the original crop. This is the same picture a phone shows, described from the crop's side: the frame stays put and the image appears to zoom in as it turns.

**Quarter turns and flips** carry the crop rectangle with the picture. A turn replaces a locked aspect tile with its counterpart (3:4 ↔ 4:3, 2:3 ↔ 3:2, 9:16 ↔ 16:9). Tiles without one (4:5, 2:1, 2.39:1) become a free rectangle of the turned shape.

**Position in the pipeline.** Geometry runs where the crop runs now: after normalization, Auto, Picture adjustments, the look and the style layers, and before text.

- Brush masks are rasterized against the source extent (`StyleLayers.swift:104`), so strokes stay attached to the pixels they were painted on. `StyleBrushCanvas` must map pointer positions back through the inverse homography once the displayed picture is no longer the bare source.
- Auto colour analysis already measures the uncropped source and is unaffected.
- Text overlays use the cropped picture's coordinates (`TextOverlayLayout.swift:4`). They stay upright and keep their normalized position. A quarter turn changes the output shape, so verify their layout after one.
- Film grain and glow belong to a style layer (`StyleLayers.swift:110`) and will be resampled by a straighten or perspective edit. Measure whether that softening is visible before deciding to move texture after geometry.
- The vignette is centred on the source extent before the crop (`PictureAdjustments.swift:61`), so an off-centre crop already gets an off-centre vignette, and rotation makes this more obvious. **Approved change:** apply the vignette after geometry and crop so it is centred on the delivered frame, sized from that frame's shorter side. Existing edits that combine a vignette with a crop will render differently. That was accepted without a migration or a compatibility switch. Uncropped edits are unchanged.

## Implementation stages

1. **Add the model and a single framing plan.** Put `PictureGeometry` and a `FramingPlan` in `Crop.swift` or a new `Geometry.swift`. Given the oriented source size and a `Grade`, the plan returns the homography, the picture quad, the canvas, the crop in canvas pixels and the output size. Replace every direct use of `Grade.cropBounds(in:)` with it: `GradeEngine.render`, the playback render size (`Video.swift:61`), `ProductionExport.Configuration.resolve` (`ProductionExport.swift:407`), the gap frame in `FrameCapture.swift`, and the CLI display size (`WorkspaceOperation.swift:403`). The export preset's `aspect: set` trim takes a centred sub-rectangle of the crop, which is always valid because the picture quad is convex. Require byte-identical output for identity geometry before going further. Then move the vignette out of `adjustPicture` to a step after the crop, as approved above, and confirm that uncropped renders still match.
2. **Persist and replay it.** Extend the history value from `.crop(FrameCrop, CGRect?)` to carry the geometry (`EditHistory.swift:339`) with labels such as Rotate, Flip, Straighten, Adjust Perspective and Auto Frame, each a single transaction per gesture. Add the optional geometry to the recipe `crop` group (`PortableEditRecipe.swift:36`), the automation `CropChange` (`AutomationWorkflow.swift:117`), the app's `LibraryStore` record and the CLI workspace decision. Include it in the preview cache variant, which must carry the complete rendering recipe (`PreviewCache.swift:14`). Reset Edits and Reset Geometry clear it.
3. **Ship the lossless controls.** Add a row of icon buttons at the top of the Picture inspector's crop section: Rotate Left, Rotate Right, Flip Horizontal, Flip Vertical, Reset Geometry. Register each in `Shortcuts.swift`. Suggested defaults are ⌘R for Rotate Left and ⌥⌘R for Rotate Right, as in Photos on the Mac, with flips unassigned. Run the registry's collision check before committing to them. These work outside crop mode and commit immediately.
4. **Add Straighten and Scale.** Add a Geometry section between Crop Presets and Picture Controls using the existing slider and inline reset components. Draw the picture quad in `CropOverlay`, keep handles inside it through `fit`, and show a fine 8 × 8 grid while a geometry slider is held, returning to thirds on release. Scale is a view of the crop, 100% being the largest crop of the current aspect that fits, and stores nothing of its own. Pinch in crop mode drives the same value. Slider edits live in the crop draft, so Return applies and Escape discards them together with the rectangle.
5. **Add Vertical, Horizontal and Stretch.** Snapshot `focalLength35` from EXIF or the video track on first use. Show desqueeze chips beside Stretch. Stretch changes the canvas shape, so re-fit the crop with the same rule as a straighten.
6. **Carry it through video.** Apply the plan per frame in playback and in `VideoExport`, which currently scales the oriented frame to the export bounds before rendering (`VideoExport.swift:200`). Check the Metal preview path, scrubbing and the poster frame. A homography is one GPU pass in Core Image, so measure against the existing Picture timing probes and expect no visible cost.
7. **Add Auto Frame** as specified below, once every value it writes has a visible manual control.

## Auto Frame

One button in the Picture inspector that sets straighten, perspective, stretch and crop for the current asset. It first looks for a frame that is already inside the picture. If there is none, it composes a crop from the subject.

### Principles

- **It only writes visible values.** The result is ordinary `PictureGeometry` plus a crop rectangle. Every number it chose appears on a slider the user can then move. There is no hidden transform and no stored analysis mode.
- **It says what it did.** Each result carries a method and a short summary such as "Removed letterbox", "Framed on doorway edges" or "Straightened 1.8°, composed on subject". The edges it relied on flash over the picture for about 1.5 seconds.
- **It can decline.** If nothing clears the confidence threshold, or the best result is not clearly better than the current framing, Auto Frame explains the reason in the crop status and CLI result. For a clip, the reason can identify disagreement between sampled frames or a face the proposed crop would cut off. A decline records no edit.
- **It respects what the user set.** Quarter turns, flips and a manual stretch are kept. A locked aspect tile is honoured. Straighten, perspective and the crop rectangle are replaced.
- **It is deterministic and local.** The same file and settings give the same result. Analysis uses Core Image, Accelerate and on-device Vision requests. Vision supplies saliency maps and bounding boxes for faces, people and animals. Nobody is identified and nothing but the resulting numbers is saved. DESIGN.md lists facial recognition and semantic scene detection as non-goals, so reword that line when this ships to say detection boxes are used for framing only.

### Analysis inputs

Analyze the normalized picture before creative styles, so a monochrome look or a vignette cannot change the answer, with the user's turns, flips and stretch applied. Reuse the proxy rendering already in `StyleAuto.swift:148` at a 512-pixel long edge, plus a full-resolution refinement of any border position. Compute once per asset and cache by source identity:

- a luma edge map: Sobel gradient through vImage, non-maximum suppression, threshold at the larger of the 90th percentile and 0.04;
- line segments: a weighted Hough transform at 0.25° resolution within ±20° of horizontal and vertical, peak suppression, a walk along each peak to find its supported span, and a total-least-squares refit for sub-0.1° angles;
- a saliency map from `VNGenerateAttentionBasedSaliencyImageRequest`, object boxes from the objectness request, and face, human and animal rectangles;
- the horizon angle from `VNDetectHorizonRequest` and quadrilaterals from `VNDetectRectanglesRequest`.

A **hard edge** is a segment that is at least 35% as long as the picture's shorter side, has edge pixels along at least 80% of its span, has a luma step of at least 0.08 or a comparable colour step across it, and deviates from a straight line by no more than one proxy pixel. Its strength is length × support × min(1, step ÷ 0.25). An edge is **frame-like** when the band on one side holds little saliency and little texture, or is much darker, while the other side holds the subject. That side is its outside.

### Tiers

Run the tiers in order and stop at the first that produces a confident proposal. Tier 1 is the exception: it narrows the picture area and the later tiers continue inside it.

| Tier | Looks for | Result |
|---|---|---|
| 1. Borders | Letterbox or pillarbox bars, scan and screenshot margins, print borders. Rows or columns scanned inward from each side with near-zero variance and a constant value, ending in a sharp step, covering at least 1.5% of that side. Symmetric bars raise confidence. For video the bars must match in every sampled frame. | Crop to the active picture at exact pixel boundaries. No rotation. |
| 2. Closed frame | Four hard edges forming a convex quadrilateral: a window, doorway, screen, mirror, painting, page or slide. Candidates come from Vision's rectangles and from pairs of near-horizontal and near-vertical hard edges. Each candidate needs 60% edge support on every side measured on Lutty's own edge map, an area between 15% and 92% of the picture, and either 70% of the saliency or an interior clearly unlike its surround. | Solve straighten, vertical and horizontal so the four sides become axis-aligned, then crop just inside them. |
| 3. Partial frame | One to three frame-like hard edges: a wall or door jamb, a table edge, an arch, a foreground silhouette. | Straighten to the edges, correct converging pairs, snap those crop sides to the edges and let the composition scorer place the rest. |
| 4. Composition | No usable hard edge. | Level the horizon if there is one, then choose the best-scoring crop around the subject. |

**Solving a closed frame.** Fit straighten, vertical and horizontal by least squares with the focal length fixed from metadata. If the rectified sides are still more than 1.5° off axis, let the focal length vary between 18 and 200 mm. If that also fails, the shape is not a flat rectangle, so reject it and fall to tier 3. Stretch is used here only to snap the rectified shape to a named ratio it is already within 3% of. Auto Frame never applies a larger stretch, because a squeezed source cannot be told apart from an unusual subject by heuristics alone. Crop to the largest axis-aligned rectangle inside the rectified quad, inset by 0.4% of its short side so no sliver of the frame remains. Offer a second proposal that keeps the frame as a border of even thickness, which is the better choice for a doorway or window used as a compositional frame.

**Using a partial frame.** Straighten by the strength-weighted median deviation of the hard edges from their nearest axis, with a 0.3° dead band and a 10° limit, raised to 15° when three edges agree within 0.5°. When two frame-like edges on opposite sides converge by 1° to 12°, set Vertical or Horizontal to make them parallel. Each frame-like edge in the outer 45% of the picture on its side becomes that side of the crop, placed 0.4% inside the edge. If the constraint would cut a face or the main subject, or leave under 35% of the area, drop the weakest edge and retry.

**Composing without a frame.** Level with the Vision horizon when it is between 0.3° and 8°, otherwise with the line consensus used in tier 3, otherwise not at all. For converging verticals on buildings apply 80% of the correction, capped at 15°, since full correction tends to look stretched. Build the region of interest from faces expanded to head and shoulders, people, animals, salient objects, and the area holding 90% of the saliency. Enumerate crops over aspect, scale from 100% down to 50% of the linear size, and position, all inside the picture quad. With a locked tile only that aspect is tried. Otherwise try the source aspect and 3:2, 4:3, 1:1, 4:5 and 16:9 in the orientation that suits the subject. Integral images make a few thousand candidates cheap.

### Composition score

Every tier that has a free side or a locked aspect uses the same scorer. The weights are starting values to tune against the fixture set.

| Term | Measures | Weight |
|---|---|---|
| Subject kept | Share of saliency inside the crop. Faces and the primary object box must be wholly inside with a margin, as a hard constraint. | 0.30 |
| Clean boundary | Penalty for saliency or strong edges crossing the crop border, and for bright or saturated blobs touching it. | 0.20 |
| Placement | Distance of the subject centroid from the nearer of the centre and a thirds point. Eyes near the upper third line. A horizon on a third, not the middle. | 0.20 |
| Lead room | Space in the direction a face is turned, from the face observation's yaw. Headroom of 8% to 15%. | 0.10 |
| Balance | Visual mass centroid close to the vertical centre line or a third. | 0.05 |
| Area kept | Mild logarithmic preference for larger crops. | 0.10 |
| Aspect prior | Mild preference for the source aspect when no tile is locked. | 0.05 |

Apply the result only when it beats the current framing by a clear margin, initially 5% of the score, or when a tier 1 to 3 detection requires a change. Pressing the button again cycles through up to three ranked proposals, including the keep-the-frame alternate.

### Video

Sample the same five positions Auto colour uses, taken from retained timeline sections. A hard edge must appear in at least 80% of the samples within tolerance, which in practice means a locked-off camera. For moving footage use only border detection, a horizon whose angle agrees within 1° across samples, and a conservative crop around the union of the per-frame regions of interest. The result is one static frame for the whole clip. Following a moving subject is [separate work](#approved-additions).

### Interface and automation

- **Picture.** A prominent **Auto Frame** button heads the crop section, with a menu for **Level Only**, **Frame Only** and **Compose Only**. It enters crop editing with the proposal as the draft, animated over about 200 ms, so Return applies and Escape discards as usual. Suggested shortcut ⇧C beside the existing C, subject to the collision check. A tutorial step can cover it.
- **Batch and recipes.** A recipe stores numbers, which would stamp one photo's framing onto the next. Add an `autoFrame` option to the recipe `crop` group and an Automation step that re-runs the analysis for each asset, with the locked aspect as its parameter. Recording Auto Frame in Automation stores the step, with a choice to freeze the values instead.
- **Speed.** Under 150 ms for a still and under 1 s for a clip on Apple silicon, off the main actor and cancellable, so the button feels immediate.

## CLI contract and verification

- Add `picture rotate left|right|180`, `picture flip horizontal|vertical`, `picture straighten DEGREES`, `picture perspective [--vertical DEG] [--horizontal DEG]`, `picture stretch FACTOR`, and `picture geometry [reset]`, beside the existing `picture crop` and `picture nudge`. Decisions gain a `geometry` object. `picture crop --rect` validates against the picture quad and names the limiting side on failure.
- Add `picture auto-frame [--aspect ASPECT] [--mode auto|level|frame|compose] [--candidate N] [--dry-run]`. The JSON reports the tier, confidence, summary, the edges or quad used in normalized source coordinates, and the proposed geometry and rectangle. `--dry-run` changes nothing. Add `rotate-left`, `rotate-right`, `flip`, `straighten` and `auto-frame` to `ui action`.
- **Geometry tests.** Identity geometry renders the same bytes as today for stills, video frames and exports. Four quarter turns and a double flip return the source exactly. A rotated crop never samples outside the picture quad at any slider extreme, checked by rendering a source with a magenta surround. Straighten out and back restores the crop. A known homography applied to a checkerboard fixture is inverted by the matching slider values to within one pixel. Brush masks, text and export dimensions are checked after each control. Recipes, workflows and libraries written before this change load unchanged. An uncropped vignette renders the same bytes as before the move, and a cropped one is centred on the output frame to within a pixel.
- **Auto Frame fixtures.** Extend `Scripts/generate-samples.py` with synthetic cases that have known answers: a rectangle rotated by a known angle, a keystoned panel with a known homography, letterboxed and pillarboxed frames, a tilted horizon, an off-centre subject on a plain field, a single door-jamb edge, and a featureless frame that must return unchanged. Tolerances are ±0.3° for angles and ±1% of the side for crop edges. Add a small set of CC0 photographs with hand-marked acceptable crops and require an overlap of 0.75 with one of them. Tune the weights on that set and record the pass rate here.
- **Manual pass.** Check slider feel, the grid, the edge flash, proposal cycling, undo granularity and pinch scaling in the app. Confirm that a clip, a RAW and a Sony Log source each get a sensible result or a clear refusal.

## Approved additions

These were proposed alongside the geometry work and approved with it on 3 December 2026. Each is planned in the same form as the quick workflow additions in [NEXT-FEATURES.md](NEXT-FEATURES.md).

| Feature | Interaction and implementation | Acceptance checks |
|---|---|---|
| Custom ratio and orientation swap | Add 5:4 and 5:7 tiles and a **Custom** tile with a W:H field accepting ratios from 1:5 to 5:1. A **Swap** button exchanges portrait and landscape and re-fits the crop about its centre. Keep `FrameCrop` for the named tiles and store a custom ratio beside it on `Grade`, so stored recipes and the CLI's existing `--aspect` names keep working. `--aspect` also accepts any `W:H`. With these in place every tile has a quarter-turn counterpart. | Type 7:5 and drag a handle with the ratio held. Swap twice returns the same rectangle. Round-trip a custom ratio through a recipe, a workflow and the CLI. Old aspect names still parse. |
| Crop variants per delivery aspect | Keep one saved rectangle per aspect on the asset. Straighten, perspective and stretch stay shared, since they describe the picture. Selecting a tile recalls its rectangle and a dot marks tiles that have one. The export plan's `aspect: set` path uses the variant matching the preset's target aspect before falling back to today's centred trim (`ProductionExport.swift:408`). Auto Frame gains **Fill All Variants**, running the composition scorer once per aspect. | Export one asset to feed, story and YouTube presets and get three different framings. An asset without variants exports as it does now. Each variant edit is one history entry. Variants survive recipes and a reopened library. |
| Fill instead of black padding | Use the `fill` export setting used when a kept crop does not match the preset frame: `color`, which exists today for JPEG, `blur`, and `matte` with a border width. Implement it where the export composes the picture over its background (`ProductionExport.swift:209`). Blur is the same graded picture scaled to cover, blurred at 4% of the long edge and slightly darkened. Show the choice in the Export panel and in the export preview. | The preview matches the exported pixels for each fill. Transparent PNG is unaffected. Video blur is measured per frame and stays within the export time budget. The CLI accepts the setting through `--settings`. |
| More guides | A guide menu in crop mode: Thirds, Golden Ratio, Diagonals, Centre Cross and Off, drawn in `CropOverlay` beside the existing thirds. Add approximate safe-area overlays for 9:16 presets, kept as a dated data table and labelled approximate because platform interfaces change. Guides are a view preference and are never rendered into a frame grab or export. | The choice persists across launches. Guides follow the crop during a drag and switch to the fine grid while a geometry slider is held. Frame grabs and exports contain no guide pixels. `ui action` state reports the active guide. |
| Remaining tone sliders | Add Black Point, Vibrance, Tint and Definition to `PictureAdjustments` and the Picture panel. Implement the first three in the existing picture kernel (`PictureAdjustments.swift:72`) and Definition as wide-radius local contrast. The struct uses synthesized decoding today, so add a decoder that reads missing keys as zero, or older saved edits will fail to load. | Zero values render the same bytes as today. Each slider is monotonic on the chart fixture. Recipes, workflows and the CLI's Picture commands carry the new names. Inline reset works for each. |
| Stretch from metadata | When a file declares non-square pixels, offer that ratio as the Stretch default on first open, shown with a **From file** badge and no history entry. Read it from the track's format description and from FFprobe's sample aspect ratio for MKV. First establish with fixtures whether AVFoundation has already applied the ratio to the decoded frames, to avoid correcting twice. | A tagged anamorphic fixture opens at the right proportions. An untagged squeezed clip opens unchanged and is fixed with a desqueeze chip. No double correction on any fixture. Reset Geometry returns to the file's value. |
| Lens corrections | Add a Distortion slider to the Geometry section, plus optional vignetting and fringing removal. Distortion is a radial warp, so when it is non-zero apply it and the homography together in one warp kernel to keep a single resample. Enable Apple's RAW lens correction for ARW where the RAW filter reports support. Auto Frame analyzes the corrected picture, so straight lines are straight before it measures them. | A grid fixture with synthetic barrel distortion is straightened to within one pixel. Zero distortion keeps the existing render path and bytes. The crop stays inside the warped picture at both extremes. |
| Generative expand | An **Expand…** action in Picture that lets the crop extend beyond the picture, then sends the picture and the empty region to a model that supports outpainting through the existing AI Generation flow. Capability comes from the catalog. The request passes the normal cost review. The result is imported as a new asset in `generated/` and the original and its edits are untouched. | No request is sent without the cost review. With no capable model the action explains why and does nothing. The result has the target aspect and the original pixels are preserved inside it. Budget and job history record the spend. |
| Stabilization and tracked reframe | Add a framing track: crop keyframes over time, interpolated, replacing the single rectangle for clips that use it. **Follow Subject** builds the track by tracking the primary subject with Vision and smoothing the path under a maximum pan speed. **Stabilize** estimates frame-to-frame motion with Vision's image registration, smooths the camera path and compensates inside a margin, 10% by default. Both run as cancellable background jobs and cache per clip. Source times map through timeline cuts. | On a synthetic shaky fixture residual motion falls by at least 70%. The moving marker in the S-Log3 chart sample stays inside a 9:16 crop for the whole clip. Preview and export frames match. Scrubbing and reverse playback stay stable. A clip without a track behaves as it does now. |

A matte reserves a visible border even when the source and delivery aspects match. The TIFF master and its JPEG copy use the same framing. PNG and TIFF keep any transparency inside the picture. Export preview reports padding when the matte reserves that space.

## Suggested implementation order

1. The model, the framing plan and persistence, with identity output proven unchanged, then the vignette move.
2. Rotate and flip, then Straighten and Scale, then Vertical, Horizontal and Stretch. Custom ratios and the orientation swap go in with rotate, since they complete the quarter-turn rule. Guides go in with Straighten.
3. Video playback and export, with stretch from metadata.
4. Auto Frame tiers 1 and 4 first, since borders and composition cover most pictures, then tiers 2 and 3.
5. Crop variants and Fill All Variants, then fill options for padding.
6. The remaining tone sliders, which are independent of everything above and can ship at any point.
7. Lens corrections, then generative expand.
8. Stabilization and tracked reframe last. It is the largest item and builds on the framing plan, Auto Frame's subject analysis and the video path.
