# Instagram Carousel Export and Split Panoramas

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [74](74-export-and-batch-UI-NEXT.md) as UX-251. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Export a multi-item selection as an ordered, aspect-matched Instagram carousel, and slice a single wide still into 2–5 seamless 4:5 or 3:4 carousel slides with one shared grade.

Builds on Lutty's shared selection ([plan 55](55-selection-batch-and-workflows.md)), existing `ProductionExport.FillMode` matte/color/blur framing in [ProductionExport.swift](../Sources/LuttyCore/ProductionExport.swift), [ExportPanel.swift](../Sources/LuttyApp/ExportPanel.swift) and [BatchPanel.swift](../Sources/LuttyApp/BatchPanel.swift).

## Status

Milestone 2 implemented and verified headlessly on `ws2/g-instagram-workflow` (live GUI visual checks open in [OPEN_ISSUES.md](../OPEN_ISSUES.md)):
- **Core:** `CarouselExport.swift` (`CarouselFrame`, `CarouselSplitPlan`, `CarouselBatchOptions`, `CarouselBatchPlan`), `ExportNames.swift` (`numberedPrefix`, `allocateNumbered`, `allocateDirectory`), `ProductionExport.swift` (`carouselSplit`, `carouselSlides`/`carouselAlign`, `runCarouselSplitVerified`), and single-pass unified strip rendering in `StillExport.swift` (`renderQuantizedStill`, `writeCarouselSplit`, shared `encodeStillImage`).
- **App:** `CarouselSplitOverlay.swift` (mounted in `WorkspaceStage.swift`), `CarouselExportControls.swift` (`CarouselSplitControls` in `export.settings`, `BatchCarouselExportControls` in `batch.export`, `CarouselQueueGroupRow` in `export.queue`), and `WorkspaceCarousel.swift` / `WorkspaceExport.swift`.
- **CLI:** First-class `export split` and `export carousel` (with lock-free `--dry-run`) plus `--carousel-slides`/`--carousel-align` on `export plan`/`run`/`preview` and `--carousel`/`--carousel-frame`/`--number-prefix` on `export batch`.

## Why

Instagram carousels have two strict visual quirks that make regular batch export tedious:

1. **Every slide in a carousel inherits the first slide's aspect ratio.** If slide 1 is 4:5 portrait and slide 2 is 3:2 landscape, Instagram aggressively crops slide 2 unless the creator pads it with a matching matte or crops every slide to the same ratio. Lutty already has `ExportAspect` (`Keep Crop` / `Crop to Preset`) and `ProductionExport.FillMode` (`.color`, `.blur`, `.matte` with configurable border width and colour), but **Batch › Export** does not expose them together with numbered carousel ordering or carousel-specific validation.
2. **Seamless panoramic carousels** (one wide photo or diptych spanning 2–5 swipeable 4:5 or 3:4 slides) are one of the most popular photographer formats on Instagram. Doing this today requires cropping manually into exact fractional sub-rectangles and exporting each tile separately.

## Experience

### Where it lives

- **Batch › Export (`BatchPanel.swift`).** Adds a **Carousel** mode alongside standard Batch export (inside the existing `batch.export` section). Keeps selection order (or drag-reordered carousel order), unified aspect/fill/matte framing, numbered filenames (`01_…`, `02_…`) and carousel limit warnings.
- **Export › Output Settings (`ExportPanel.swift`).** For a still image with an Instagram feed preset (`Instagram Feed` 4:5 or `Instagram Feed 3:4`), adds a compact **Split into Carousel Slides** disclosure/control (`Off`, `2`, `3`, `4`, `5` slides) with a live vertical seam overlay in the preview showing exactly where each slide cuts.
- **Viewer (`Viewer.swift`).** When Split Carousel is active on the Export tab (or when previewing a carousel slide), shows subtle numbered vertical cut lines (`1 | 2 | 3`) over the picture and lets the user step left/right through the resulting slides.
- **No new rail tab.** Everything sits inside existing `Batch` and `Export` sections.

### Primary workflows

#### 1. Multi-item Carousel from Batch
1. User selects 2–20 photos and/or clips in the media selector (or picks via plan 51).
2. In **Batch › Export**, user switches **Mode** from `Files` to `Carousel`.
3. User chooses the shared carousel frame (`4:5 Feed · 1080 × 1350`, `3:4 Portrait · 1080 × 1440`, or `1:1 Square · 1080 × 1080`) and framing (`Crop to Fit` or `Keep Crop` with `Matte`, `Color`, or `Blur` fill — reusing Lutty's existing `FillMode`, matte width and matte colour).
4. Optional **Border style** preview lets the user inspect all slides in **Multi** preview (or step through them in a swipe strip) before exporting.
5. Clicking **Export Carousel** writes numbered files into one subfolder (e.g., `export-carousel/<name>/01_<stem>.jpg`, `02_<stem>.mp4`, …) as a single grouped export job in the Export Queue, with **Reveal Folder in Finder** and batch **Save to Photos** (see [plan 88](88-instagram-phone-handoff-NEXT.md)).

#### 2. Seamless Split Panorama from Export
1. User grades a wide landscape or panoramic photo (e.g., 3:2, 16:9, 2:1 or stitched panorama).
2. In **Export**, user picks `Instagram Feed` (4:5) or `Instagram Feed 3:4` and sets **Carousel Split** to `2` or `3` slides (Lutty suggests the best slide count from the cropped aspect ratio, e.g., `2` for 3:2, `3` for 2.4:1).
3. The viewer draws crisp seam lines dividing the cropped frame into exact equal-width `4:5` (or `3:4`) tiles, plus an optional **Vertical Framing** shift (`−100%` to `+100%`) if the crop is taller than the panoramic strip, or **Horizontal Framing** if wider.
4. Clicking **Export** renders the graded image **once** at full target strip resolution (`N × 1080` × `1350` or `N × 1080` × `1440`), applies dithering/gamut mapping once across the strip so there is **zero tonal or grain seam** between adjacent tiles, and writes `01_<stem>.jpg`, `02_<stem>.jpg`, … into a subfolder.

### Controls

| Control | Placement | Default | States |
|---|---|---|---|
| Batch Export Mode | Batch › Export | Files | Files, Carousel |
| Carousel Frame | Batch › Export (Carousel mode) | 4:5 Feed (1080 × 1350) | 4:5 Feed, 3:4 Portrait (1080 × 1440), 1:1 Square (1080 × 1080) |
| Carousel Framing | Batch › Export (Carousel mode) | Keep Crop + Matte | Keep Crop (Color / Blur / Matte + width & colour) or Crop to Fit |
| Number Prefix | Batch › Export (Carousel mode) | On (`01_`, `02_`, …) | On, Off |
| Carousel Split | Export › Output Settings (still + IG feed preset) | Off | Off, 2, 3, 4, 5 slides |
| Split Alignment | Export › Output Settings (when Split > Off) | Centre | Drag or slider along the overflow axis (horizontal if wider than `N × slideAspect`, vertical if taller) |
| Seam Preview | Viewer (when Split active) | On | Non-interactive hairline vertical dividers with slide badges (`1`, `2`, `3`) |

### Rules and limits

- **Slide count guidance.** Instagram carousels accept up to 20 items (10 on some older flows). Warn in preflight if the Batch selection has 1 item (`"Carousels need at least 2 items"`) or exceeds 20 items (`"Selection has 24 items; Instagram carousels support up to 20 per post. All 24 will export."`).
- **Seamless split parity.** Split-panorama rendering must apply creative styles, **grain**, **vignette**, **glow** and **8-bit TPDF dithering** on the **unified `N × width` strip** before slicing into tiles, so film grain and vignette gradients never jump at a slide boundary.
- **Minimum resolution warning.** If the source crop cannot supply at least `85%` of `N × 1080` pixels across, surface a warning in `ProductionExport.Plan.warnings` (and link to plan 52's Enhance Resolution if available).
- **Text overlays on split panoramas.** Text overlays render on the unified strip before slicing, so a wide title can intentionally span across slides 1 and 2 — and the seam overlay shows exactly where letters cross the fold.
- **No silent edits to library items.** Batch Carousel framing (matte/fill/fit) is an export-time delivery configuration (identical to `ExportPanel`'s existing FillMode) and never overwrites each item's committed crop in the library.

## Design

### Core model (`CarouselExport.swift`)

```swift
public struct CarouselSplitPlan: Equatable, Codable, Sendable {
    public let slideCount: Int          // 2...5
    public let slideWidth: Int          // e.g. 1080
    public let slideHeight: Int         // e.g. 1350 or 1440
    public let stripRect: CGRect        // Sub-rect in cropped source space covered by the N-slide strip
    public let tileRects: [CGRect]      // Exact pixel rects in the rendered strip (each slideWidth x slideHeight)
    public let alignment: Double        // -1...1 along the overflow axis
    public let warnings: [String]
}
```

- **Pure geometry (`CarouselSplitPlan.resolve`).** Given cropped source pixel size, `slideCount` (`2...5`), target slide dimensions (`1080 × 1350` or `1080 × 1440`) and `alignment` (`-1...1`):
  - Computes the maximum rectangle inside the cropped source matching aspect `(slideCount * slideWidth) / slideHeight`.
  - Shifts it along the unused axis by `alignment`.
  - Produces `N` contiguous, gap-free integer `tileRects` of exact size `slideWidth × slideHeight` inside the rendered `(N * slideWidth) × slideHeight` strip.
  - Emits warnings if upscaling exceeds `1.15×` or if `slideCount` is outside `2...5`.
- **Single-pass still render (`StillExport.swift`).**
  - Renders the strip through `ProductionExport.renderPreview` at `(slideCount * slideWidth) × slideHeight` with the strip sub-crop, applies viewing transform, gamut mapping to sRGB, and `ExportDither.apply8Bit`, then slices `CGImage.cropping(to:)` for each tile and writes numbered JPEGs (`01_<name>.jpg`, `02_<name>.jpg`, …) using `ExportNames` and atomic staging.
- **Multi-item Batch carousel planner (`CarouselBatchPlan`).**
  - Takes an ordered `[URL]` selection, a shared preset (`instagram-feed`, `instagram-portrait`, or `1:1` custom), framing (`keep`/`set`), fill (`color`/`blur`/`matte` + width/colour) and destination subfolder.
  - Produces an ordered array of standard `ProductionExport.Plan` entries with zero-padded two-digit prefixes (`01_`, `02_`, …) so alphabetical order on disk, AirDrop and Apple Photos import order match slide order.
  - Reuses the existing export queue (`WorkspaceExport.swift`) and progress reporting; cancelling the group cancels remaining slides cleanly.

### Preview and export parity

- `Viewer.swift` reads the exact `CarouselSplitPlan.stripRect` and `tileRects` to draw the crop mask and vertical seam lines on the Export tab when Split > Off, guaranteeing the slide cuts match the exported JPEGs pixel-for-pixel.
- `ProductionExport.renderPreview` is used for both single-file preview and split-strip rendering.

## Implementation

### New files

- `Sources/LuttyCore/CarouselExport.swift` — `CarouselSplitPlan`, `CarouselBatchOptions`, slide-count recommendation helper, numbered filename allocator integration, and validation/warnings.
- `Sources/LuttyApp/CarouselSplitOverlay.swift` — Draws dimmed unused strip margins (if any), crisp vertical seam lines and slide number badges (`1`, `2`, `3`) over the fitted frame in `Viewer.swift`.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/StillExport.swift` | Add `writeCarouselSplit(_:from:toDirectory:split:plan:grade:engine:includeLocation:)` rendering the strip once and writing numbered JPEGs atomically. |
| `Sources/LuttyCore/ProductionExport.swift` | Accept optional `carouselSlides` (`2...5`) and `carouselAlign` (`-1...1`) settings on `instagram-feed` and `instagram-portrait` still exports; surface `carouselSplit: CarouselSplitPlan?` on `Plan`. |
| `Sources/LuttyCore/ExportNames.swift` | Add numbered-prefix helper (`01_`, `02_`, …) that preserves collision safety. |
| `Sources/LuttyApp/ExportPanel.swift` | Add Split into Carousel Slides controls inside `Output Settings` for stills on Instagram feed presets; group split outputs neatly in the Export Queue. |
| `Sources/LuttyApp/BatchPanel.swift` | Add `Files` / `Carousel` mode toggle inside `batch.export`, exposing shared frame aspect, `Keep Crop` / `Crop to Fit`, and `FillMode` (matte/color/blur) controls. |
| `Sources/LuttyApp/WorkspaceExport.swift` | Enqueue split-panorama jobs and grouped Batch carousel jobs; add **Reveal Carousel Folder** action. |
| `Sources/LuttyApp/Viewer.swift` | Mount `CarouselSplitOverlay` when on Export with Split active. |
| `Sources/LuttyCLI/WorkspaceOperation+Export.swift` | Support `--carousel-slides N --carousel-align X` on `export plan` / `export run` and `--carousel` on `export batch`. |

## CLI contract

```sh
# Seamless panoramic split of a single still
lutty-cli --workspace "$session" export plan out/ --preset instagram-feed \
  --settings '{"carouselSlides":"3","carouselAlign":"0"}'
lutty-cli --workspace "$session" export run out/ --preset instagram-feed \
  --settings '{"carouselSlides":"3","carouselAlign":"0"}'

# Ordered multi-item carousel from selection
lutty-cli --workspace "$session" export batch out/ --scope selection \
  --preset instagram-feed --carousel --aspect keep \
  --settings '{"fill":"matte","matteWidth":"0.06","matteColor":"ffffff"}'
```

`export plan` reports `"carouselSplit": {"slideCount": 3, "slideWidth": 1080, "slideHeight": 1350, "outputs": ["01_...", "02_...", "03_..."]}` and any resolution/count warnings. `export batch --carousel` returns the ordered output array with zero-padded filenames and any count warnings (> 20 items).

## Verification

- **Unit tests (`CarouselExportTests`, `.timeLimit`).**
  - Verify `CarouselSplitPlan.resolve` for 2, 3, 4 and 5 slides on wide (3:1), standard (3:2) and tall (4:5) inputs; assert exact tile dimensions, contiguous coverage with zero gaps/overlap, and alignment bounds (`-1`, `0`, `+1`).
  - Verify low-resolution upscaling warning triggers below 85% target width.
  - Verify Batch carousel warnings for 1 item and > 20 items, and deterministic `01_`…`20_` naming without collisions.
- **Seamlessness pixel test.** Generate a 192×90 gradient still with vignette and film grain enabled; export a 3-slide split carousel; assert adjacent boundary columns (`tile[0].rightEdge` vs `tile[1].leftEdge`) match the unified rendered strip bit-for-bit with zero brightness or grain step.
- **Mixed Batch carousel test.** Run `export batch --carousel` on a tiny generated 64×36 landscape still + 36×64 portrait clip with `fill=matte`; verify both outputs share exact `1080 × 1350` dimensions and numbered prefixes.
- **GUI check.** Build `LuttyApp`; verify seam overlay alignment in Export, alignment slider dragging, and Batch Carousel controls inside `batch.export`.

## Stages

1. **Split-panorama core & still export.** `CarouselExport.swift`, `StillExport.swift` single-pass strip writer, CLI `carouselSlides` support and pixel-continuity tests.
2. **Split-panorama UI & seam overlay.** `ExportPanel.swift` controls and `CarouselSplitOverlay.swift` in `Viewer.swift`.
3. **Batch Carousel mode.** `BatchPanel.swift` Carousel mode (reusing `FillMode`), `WorkspaceExport.swift` grouped folder export, and CLI `export batch --carousel`.

Size: **M**.

## Not in scope

- Direct publishing of carousels to Instagram via Meta's API.
- Multi-photo collage templates (free-form scrapbook layouts with overlapping stickers/frames).
- Splitting video clips horizontally into multi-slide panoramic video carousels (stills only for panoramic split; multi-item Batch carousels support mixed photos and videos).

## Risks and open questions

- **Memory on 5-slide high-res stills.** A 5-slide 3:4 strip is `5400 × 1440` (~7.8 MP, ~31 MB RGBA8), well within Lutty's 120 MP still pixel budget and Apple silicon memory. Keep `slideCount` capped at 5.
- **Slide order in Batch.** Today `BatchPanel` exports in library order (`LibrarySelection.ordered`). If users want custom slide order without renaming files, decide whether to reuse Unify's numbered selection order or add a small drag-to-reorder list inside `Batch › Export (Carousel)` (stage 3b / follow-on, shared with [plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md)'s profile grid reorder).
