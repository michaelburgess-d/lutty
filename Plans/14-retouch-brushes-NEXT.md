# Photoshop-Style Retouch Brushes and Tools

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [69](69-picture-tab-UI-NEXT.md) as UX-066, 214, 281. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

**Status (5 Dec 2026):** Stages 1–4 implemented, independently `xhigh`-reviewed (all findings resolved), and verified headlessly on `ws2/b-brushes-stabilise` (live GUI checks open in [Open issues](../OPEN_ISSUES.md)). Ships `RetouchBrushEngine` + `RetouchDustDetector`, 12 retouch tools (including Right-click/`⌥`-click donor picking & live clipped donor overlay on Healing Brush/Clone Stamp, Source Transform, `RetouchBakeCache`, timed video retouch aligned via `FrameTransformStack`), `PortableEditRecipe` v9 (`.retouch`), `AutomationWorkflow` v17 (`retouchOperations`), scoped `.retouch` shortcuts, and `lutty-cli picture retouch add-stroke|add-brush|add-patch|find-dust`.

Upgrade **Picture › Retouch** from static click-only circles into a responsive, Photoshop-style local retouching studio: **Right-click** or **Option-click (`⌥`-click)** picks the donor sample point with a clear visual source indicator, **Left-click-drag** paints continuous strokes with synchronized dual-reticle feedback and live preview inside the cursor, and an expanded retouch brush suite (**Healing Brush**, **Spot Healing**, **Clone Stamp**, **Patch Tool**, **Dodge**, **Burn**, **Sponge**, **Detail/Smooth/Sharpen**, and **Red-Eye / Find Dust**).

Owner request, 5 December 2026 (hands-on testing of `v0.8.0`). Builds directly on [plan 13](13-spot-removal-LATER.md)’s Stage 1 foundation ([Retouch.swift](../Sources/LuttyCore/Retouch.swift), [RetouchCanvas.swift](../Sources/LuttyApp/RetouchCanvas.swift), [RetouchControls.swift](../Sources/LuttyApp/RetouchControls.swift), [WorkspaceRetouch.swift](../Sources/LuttyApp/WorkspaceRetouch.swift)).

## Why

Stage 1 shipped single-click circular Heal/Clone spots where every spot requires clicking first and dragging a handle afterwards (`RetouchCanvas.swift:221-240`). In real editing, users expect Photoshop’s immediate muscle memory:

1. **Right-click** or **Option-click (`⌥`-click)** sets the sample source right on the photo, visibly showing the sampled region.
2. **Left-click-drag** paints continuously along scratches, wrinkles, wires, or stray hairs while seeing both the brush footprint (with sampled texture alignment preview) and the synchronized moving source crosshair (`+`) in real time.
3. Beyond Heal and Clone, everyday portrait and photo finishing needs **Patch**, **Dodge & Burn** (Shadows/Midtones/Highlights), **Sponge** (saturation), **Blur/Sharpen/Skin Smooth/Clarity**, and **Red-Eye** — all non-destructive, undoable, and export-identical.

---

## Experience

### Photoshop-style interaction & visual feedback

1. Open **Picture › Retouch** or press `H`.
2. **Picking a donor source (Healing Brush & Clone Stamp):**
   - Holding `⌥` switches the cursor to a Photoshop-style circular target reticle (`+` inside ring).
   - **`⌥`-click** OR **Right-click** anywhere on the picture sets the **Active Donor Source** (no destructive edit yet, and no unwanted context menu stealing Right-click while a clone/heal brush is active — secondary actions sit in a compact inspector menu or `⌃`-click if desired).
   - Once picked, a persistent **Sampled Area Indicator** appears at the picked coordinates (precision crosshair + dashed ring matching current brush diameter & feather, labelled subtly or highlighted whenever hovering).
   - **Live Cursor Preview:** Moving the cursor over the destination shows the Photoshop-style brush circle (solid outer radius at diameter, inner dashed ring showing hardness/feather falloff) **plus an optional real-time Sample Overlay preview** clipped inside the brush ring at configurable preview opacity so the user sees textures align before clicking!
   - If the user clicks-drags to paint *without* having picked a source in Healing/Clone mode yet, show a subtle non-blocking cursor pill (`Option-click or Right-click to pick source`), or offer a **Spot Heal** mode that auto-picks cleanly.
3. **Continuous Stroke Painting (`click-drag`):**
   - Left-click-drag lays down a smooth catmull/dab polyline stroke rendered on GPU **live while dragging** (zero wait until mouse-up).
   - A **synchronized moving source crosshair (`+`)** tracks across the canvas in real time as the brush moves:
     - **Aligned (default):** offset locked between initial destination press and picked donor source across multiple strokes.
     - **Unaligned:** resets back to the picked donor point at the start of every new stroke.
     - **Source Transform (optional disclosure):** Source Scale (e.g. `80%–125%`), Rotation (`-180°…+180°`), Flip Horizontal/Vertical for architectural/symmetry cloning.
   - Drag finishes as **one undoable EditHistory stroke** (`EditScope.picture`) under `Grade.retouch` / `retouchOperations`.
4. **Shortcuts:**
   - `[` / `]` decrease / increase brush Size (`⌥`+scroll or scroll also resizes smoothly).
   - `⇧[` / `⇧]` decrease / increase Hardness (inverse of Feather).
   - `1`–`9`, `0` set brush Opacity (`10%`–`100%`) while in Retouch mode (scoped cleanly when `retouch` pointer mode is active so global `1`/`2`/`0` zoom keys wait for a Retouch modifier or focus scope per `Shortcuts.swift`).
   - `X` or `/` cycles auto-source candidates (Spot Heal) or resets alignment; `Space`-drag temporarily pans even while zoomed in; `\` or hold Compare toggles clean before/after; `Delete` deletes selected stroke/patch; `Return` exits Retouch cleanly.

```text
  Donor Source (⌥-click or Right-click)          Active Brush Stroke (Click-Drag)
       ╭ . . . ╮                                     ╭──────╮
      .    +    .  <── synchronized crosshair       │░▒▒▓▓ │ <── outer size + inner hardness
       ╰ . . . ╯       tracks drag delta live ─────▶│░▒▓▓▓ │     (optional texture alignment preview)
                                                     ╰──────╯
```

### Expanded Retouch Brush & Tool Suite

| Tool / Brush | Sampling Mode | What it does | Key Controls |
|---|---|---|---|
| **Spot Healing Brush** | Automatic nearby search (default) or stroke-band search | One-click blemishes, dust spots, sensor specks, phone wires, stray scratches via stroke path. | Size, Hardness, Diffusion/Blend Mode (Normal, Replace), Opacity |
| **Healing Brush** | Right-click / `⌥`-click manual donor | Paints continuous strokes copying donor texture while seamlessly matching destination luminance & colour. | Size, Hardness, Aligned, Sample Source, Diffusion, Opacity, Flow |
| **Clone Stamp** | Right-click / `⌥`-click manual donor | Exact pixel copy through feathered brush dabs (edges, hair, repeating brick/foliage). | Size, Hardness, Opacity, Flow, Aligned, Source Scale/Rotate/Flip |
| **Patch Tool** | Freehand lasso / polygon + drag to donor | Draw around a larger distraction, drag the marquee onto clean sky/skin/ground with live healed preview, release to apply. | Mode (Content/Source → Dest or Dest → Source), Feather, Diffusion |
| **Dodge Brush** | Direct paint (no donor) | Brighten/lift local exposure subtly along strokes. | Size, Hardness, Range (`Shadows`, `Midtones`, `Highlights`), Exposure (`1–100%`), Protect Tones |
| **Burn Brush** | Direct paint (no donor) | Darken/deepen local exposure locally along strokes. | Size, Hardness, Range (`Shadows`, `Midtones`, `Highlights`), Exposure (`1–100%`), Protect Tones |
| **Sponge Brush** | Direct paint (no donor) | Boost (`Saturate`) or tame (`Desaturate`) colour locally with Vibrance skin-tone protection. | Size, Hardness, Mode (`Saturate`, `Desaturate`), Flow |
| **Detail Brush** | Direct paint (no donor) | Local **Smooth** (frequency/bilateral skin smooth), **Sharpen** (eyes/detail pop), **Blur** (distraction soften), or **Clarity** (micro-contrast). | Sub-mode (`Smooth`, `Sharpen`, `Blur`, `Clarity`), Size, Hardness, Strength |
| **Red-Eye Brush** | Single click / small dab | Detects saturated crimson pupil pixels inside the circle and desaturates/darkens natural pupil luminance. | Pupil Size, Darken Amount |
| **Find Dust** | Automated scan | Flags low-frequency sensor dust spots on flat sky/studio tones for 1-click accept/dismiss (Plan 13 Stage 3). | Sensitivity, Accept All |

---

## Design

### Data model (`Sources/LuttyCore/Retouch.swift` + `RetouchBrushEngine.swift`)

Keep full backwards compatibility with `Grade.retouch: [RetouchSpot]` while adding general continuous retouch operations:

- **Unified operation list or additive `RetouchOperation` array (`Grade.retouchOperations: [RetouchOperation]`):**
  - Supports `.spot(RetouchSpot)` (v1 circular spots migrate/render identically) and `.stroke(RetouchStroke)` / `.patch(RetouchPatch)` / `.adjustmentBrush(RetouchAdjustmentStroke)`.
  - **`RetouchStroke`**: `id`, `tool` (`spotHeal`, `heal`, `clone`, `dodge`, `burn`, `sponge`, `smooth`, `sharpen`, `blur`, `clarity`, `redEye`), `points: [RetouchPoint]` (x, y, pressure/radius multiplier), `radius`, `hardness` (`1 - feather`), `spacing` (default `0.15 * radius`), `opacity`, `flow`, `aligned`, `sourceOrigin: CGPoint?` / `sourceOffset: CGPoint?`, `sourceScale`, `sourceRotation`, `toneRange` (`shadows | midtones | highlights`), `polarity` (`saturate | desaturate`), `strength`, `visible: Bool`, `start: Double?`, `end: Double?`.
  - **`RetouchPatch`**: `id`, `contour: [CGPoint]` (source-normalised closed polygon), `sourceOffset: CGPoint`, `feather`, `opacity`, `visible`.
- **Pipeline order & preview/export parity:**
  - All retouch operations live in oriented source coordinates (`0...1` from lower-left after RAW lens/orientation), applied through one shared Core Image / Metal kernel (`RetouchBrushEngine`) in `GradeEngine` so **viewer preview, interactive drag buffer, still export, and video export render the exact same pixels**.
  - Interactive painting caches the unretouched neutral source + completed prior operations into an intermediate tile/texture so dragging only evaluates the active stroke’s bounding dirty rect (`< 4 ms` per dab on Apple silicon).
  - Multi-band / Poisson border-matched healing (`Heal` / `Patch`) improves seamlessly over Stage 1’s single-level offset on skin, skies, gradients, and curved edges.
- **Edit History, Automation & Paste Special:**
  - Every completed stroke/patch, toggle, opacity tweak, reorder, or delete commits cleanly under `EditScope.picture`.
  - Bump `AutomationWorkflow` support if stroke operations record into workflows; keep Paste Special selective copy for `"Retouch spots & strokes"` (`Plan 91`).

---

## Implementation

### New files

- `Sources/LuttyCore/RetouchBrushEngine.swift` — Dab spacing interpolator, Clone/Heal/Patch/Dodge/Burn/Sponge/Detail/Red-Eye Core Image & Metal shaders, incremental dirty-rect stroke cache.
- `Sources/LuttyApp/RetouchOverlayCursor.swift` — Photoshop-style brush reticle, inner hardness ring, live donor texture cursor preview, synchronized source crosshair (`+`), Right-click / `⌥`-click sample state, and Patch lasso overlay.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/Retouch.swift`, `Grade.swift` | Add `RetouchStroke`, `RetouchPatch`, `RetouchToolKind`, `retouchOperations` on `Grade` (backwards-compatible with `retouch: [RetouchSpot]`). |
| `Sources/LuttyCore/Shortcuts.swift` | Add retouch tool switching, alignment toggle, compare hold, and scoped hardness/opacity adjustments without conflicting with global zoom keys. |
| `Sources/LuttyApp/RetouchCanvas.swift` | Implement Right-click & `⌥`-click donor pick, synchronized moving donor crosshair, continuous drag dab accumulation, Space-to-pan, and live GPU stroke feedback. |
| `Sources/LuttyApp/RetouchControls.swift`, `WorkspaceRetouch.swift` | Tool selector palette (Spot Heal, Heal, Clone, Patch, Dodge, Burn, Sponge, Detail, Red-Eye), Photoshop-style tool options bar (Size, Hardness, Flow, Opacity, Aligned, Range, Show Source Overlay), and stroke/layer list (visibility, opacity, reorder, delete). |
| `Sources/LuttyApp/LibraryStore.swift` | Persist `retouchOperations` in `LibrarySnapshot.Edit` safely. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation*.swift` | Extend `picture retouch` CLI commands with stroke/patch/brush tools and keep existing spot commands 100% compatible. |

---

## CLI contract

```sh
lutty-cli --workspace "$session" picture retouch list
lutty-cli --workspace "$session" picture retouch add --x 0.5 --y 0.5 --radius 0.02 --mode heal
lutty-cli --workspace "$session" picture retouch add-stroke --tool heal --points '[[0.3,0.4],[0.35,0.42],[0.4,0.41]]' --source-x 0.25 --source-y 0.3 --radius 0.02 --hardness 0.6 --aligned
lutty-cli --workspace "$session" picture retouch add-brush --tool dodge --range midtones --strength 0.3 --points '[[0.5,0.5],[0.55,0.52]]' --radius 0.04
lutty-cli --workspace "$session" picture retouch set ID [--opacity 0.7] [--visible true|false]
lutty-cli --workspace "$session" picture retouch remove ID
lutty-cli --workspace "$session" picture retouch clear
```

---

## Verification

- **Unit & Pixel tests (`RetouchBrushesTests`, `.timeLimit`):**
  - Stroke spacing & catmull dab placement produce smooth continuous coverage with zero gaps along diagonal drags.
  - Heal vs Clone stroke test on a 64×64 smooth gradient: Clone preserves exact donor patch tone; Heal preserves donor high-frequency detail while adapting to destination smooth luminance/colour.
  - Dodge / Burn (Shadows/Midtones/Highlights) modifies pixel luminance asymmetrically according to tone range without clipping; Sponge modifies chroma proportionally; Red-Eye neutralises crimson pupils while leaving neutral skin untouched.
  - Aligned vs Non-Aligned source offset math over two consecutive strokes verifies exact synchronized source coordinates.
  - **Viewer vs Export parity:** Exported still PNG and viewer snapshot of a photo with Heal stroke, Clone stroke, Dodge, and Patch match pixel-for-pixel within rounding tolerance.
- **Interaction tests:** Mapped canvas pointer unit tests verify Right-click (`rightMouseDown`) and `⌥`+Left-click (`mouseDown` with `.option`) set `activeDonorSource` without adding a stroke, and Left-click-drag emits a single undoable stroke.
- **CLI parity:** Run `Scripts/test_cli.py` retouch scenarios (`add-stroke`, `add-brush`, `list`, `set`, `remove`, `clear`) and verify legacy `picture retouch add` spot scenarios still pass.

---

## Stages

1. **Photoshop Source Pick & Continuous Heal / Clone Strokes:** Right-click & `⌥`-click donor pick with visible sampled reticle + live cursor sample preview + synchronized source crosshair during Left-click-drag; `RetouchStroke` & `RetouchBrushEngine` incremental preview + full viewer/export parity.
2. **Patch Tool, Dodge, Burn & Sponge Brushes:** Freehand lasso Patch drag-to-sample + tone-targeted Dodge/Burn + Sponge brushes + layer/stroke inspector controls.
3. **Detail Brushes (Smooth/Sharpen/Blur/Clarity), Red-Eye & Find Dust:** Frequency-aware Smooth/Clarity/Sharpen, Red-Eye pupil neutraliser, and Plan 13 Stage 3 Find Dust suggestions.
4. **Timed Video Retouch & Cache:** Optional `start`/`end` time ranges on strokes/spots for static sensor dust & locked-off video shots.

Size: **L**.

---

## Not in scope

- Diffusion-based generative object removal (that stays in cloud **AI Generation** / future opt-in ML inpainting).
- Automated optical-flow deforming mesh tracking of moving objects across video frames (tracked redaction belongs to [plan 12](12-face-privacy-LATER.md)).

---

## Risks and open questions

1. **Right-click behavior expectations:** On macOS trackpads, two-finger tap emits `rightMouseDown`. Making **both Right-click and `⌥`-click** pick the donor source satisfies Photoshop muscle memory and one-handed trackpad use. If the user wants a Retouch context menu later (e.g., to switch tools or delete a spot), keep it on `⌃`-click on a stroke or when a non-sampling brush (Dodge/Burn) is selected, and document the shortcut clearly in tooltips and `Help`.
2. **Shortcut scope (`1`–`9`/`0`, `[`, `]`):** Global `1`, `2`, and `0` zoom keys and `[`/`]` playback speed keys already exist (`Plans/README.md`). Gate Retouch brush opacity/size shortcuts strictly when the Retouch canvas tool is active (just as `13-spot-removal-LATER.md` scopes `[`/`]`), and double-check conflicts in `Shortcuts.swift`.
3. **Performance with 30+ strokes on 24–60 MP RAWs:** Bake completed static retouch strokes into an invalidated cached neutral buffer (`RetouchBakeCache`) keyed by source fingerprint + stroke list hash so viewer pan/zoom and slider grading stay 60–120 fps.
