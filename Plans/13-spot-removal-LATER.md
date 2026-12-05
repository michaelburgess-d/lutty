# Spot Removal

Click a blemish, a dust spot or a small distraction and it is gone. A heal brush in Picture fills the marked area from nearby picture, matched for brightness and colour. It works on stills first, then on fixed spots in video, with no download.

> **Promoted to `-NEXT`:** Stage 1 (circular Heal and Clone spots) is shipped; continuous Photoshop-style brush strokes (Right-click / Option-click donor pick, click-drag strokes, live source crosshair, Patch, Dodge/Burn, Sponge, Detail & Red-Eye tools) now continue in **[Plan 14 · Retouch Brushes and Tools](14-retouch-brushes-NEXT.md)**.

The first Stage 1 slice implements circular Heal and Clone in the shared renderer, including the source Auto sample path. The still CLI can list, add, adjust, remove and clear spots. History and version 7 Automation carry the edits. Generated pixel and CLI tests passed. Picture now has the Retouch disclosure, a zoomable canvas, source-handle dragging and registered shortcuts. The app builds. Pointer placement and accessibility still need a live check. Drawn strokes, timed video retouch and dust suggestions come later.

## Why

Spot removal is the main everyday photo task Lutty cannot do, so it is the one that still sends a photo to another app. The pieces to build on are there: `StyleBrushCanvas` already takes brush input over the viewer for style masks, and the AI Generation tab can do large cloud edits. What is missing is the small, instant, local fix.

## Experience

### Where it lives

**Picture › Retouch**, a disclosure beside Crop. Opening it enters retouch mode in the viewer, as opening Picture enters crop editing.

### Primary workflow

1. Open Picture › Retouch, or press `H`.
2. Click a spot. A circle marks it, and a second, linked circle shows where the fill came from. The spot disappears at once.
3. For a longer mark, drag along it.
4. If the fill is wrong, drag the source circle somewhere better, or press `/` to try the next-best source.
5. Scroll to change the brush size before clicking. `Delete` removes the selected spot.
6. Press `Return` or leave Retouch. Spots stay editable whenever Retouch is opened again.

### Controls

| Control | Default | Range | Notes |
|---|---|---|---|
| Mode | Heal | Heal, Clone | Heal matches tone and colour to the surroundings. Clone copies exactly. |
| Size | 2% of the long edge | 0.3–15% | Scroll, or `[` and `]` in retouch mode only. |
| Feather | 40% | 0–100% | Softness of the edge. |
| Opacity | 100% | 0–100% | |
| Show spots | On | On, Off | Hide the circles to judge the result. |
| Spots list | — | — | Each spot with a delete button, as text overlays have. |
| Find Dust | — | — | Stage 3. Suggests spots on skies and flat areas. |

`H` is unbound today. `[` and `]` change playback speed elsewhere, so they are scoped to retouch mode.

## How it works

### Choosing the source

For each spot, search a ring around it for the patch whose surroundings best match the spot's surroundings, comparing a border a few pixels wide around the masked area. Prefer nearer patches and avoid ones that overlap another spot. This is done once, when the spot is made, and the chosen offset is stored.

### Filling

- **Clone** copies the source patch through a feathered mask.
- **Heal** copies the source patch's texture and takes tone and colour from the destination's surroundings: the patch is shifted so its border matches the destination's border, then blended through the feathered mask. This hides differences in brightness between the two places.

Both are built from Core Image filters and one small kernel, so the same code serves the viewer, still export and video export.

### Where it sits in the pipeline

Spots are stored in source picture coordinates and applied to the neutral image, **before** Auto, Picture adjustments, styles and crop. So:

- changing the look or crop never moves or re-tints a spot;
- Auto analyses the cleaned picture;
- a spot on a RAW file uses developed data, not the embedded preview.

### Video

A spot on a clip is applied at the same place on every frame. That suits sensor dust, a mark on the lens and a fixed object in a locked-off shot. Each spot has an optional start and end time, like text overlays. Following a moving subject needs tracking and belongs with [plan 10](10-smart-masks-NEXT.md) and [plan 12](12-face-privacy-LATER.md); it is out of scope here.

### Larger removals

Patch healing handles marks up to a few percent of the frame. For a person or a car, the results will smear. Two later routes, both outside the first release:

- an on-device inpainting model, installed through [plan 00](00-ml-foundation-NEXT.md), once a model with a clear licence is chosen;
- sending the marked area to the existing AI Generation tab, with its cost review.

## Design

- **Data.** `RetouchSpot`: `id`, `mode`, a centre or a stroke path, `radius`, `feather`, `opacity`, `sourceOffset`, optional `start` and `end`. All positions are fractions of the source picture, as crops are.
- **Storage.** A `retouch` array on the grade, saved with the item's edit. Optional, so older libraries load.
- **History.** Adding, moving, resizing and deleting a spot are each one transaction under `EditScope.picture`. A drag is one edit.
- **Recipes and paste.** Spots are left out of recipes and of a plain paste, because they refer to one picture. Paste Special ([plan 91](91-copy-paste-edits.md)) offers "Retouch spots" for the sensor-dust case, where the same spots suit a whole shoot.
- **Performance.** Each spot touches a small region. Render only the spot's bounding area and composite it, so many spots stay cheap and video stays real-time for a handful of them.

## Implementation

### New files

- `Sources/LuttyCore/Retouch.swift` — `RetouchSpot`, the source search and the fill.
- `Sources/LuttyApp/RetouchCanvas.swift` — viewer interaction: click, drag, the linked circles and selection.
- `Sources/LuttyApp/RetouchControls.swift` — the Picture disclosure.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/Grade.swift` | `retouch` on the grade; apply it at the neutral stage for stills and video frames. |
| `Sources/LuttyApp/LibraryStore.swift` | `retouch` on `LibrarySnapshot.Edit`. |
| `Sources/LuttyApp/PicturePanel.swift`, `Viewer.swift` | Mount the disclosure and the canvas; retouch mode takes pointer priority, as crop does. |
| `Sources/LuttyCore/Shortcuts.swift` | `.retouch` (`H`), `.nextRetouchSource` (`/`), size keys scoped to retouch. |
| `Sources/LuttyCore/EditHistory.swift` | Retouch changes under `.picture`. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift` | The commands below. |

## CLI contract

```sh
lutty-cli --workspace "$session" picture retouch list
lutty-cli --workspace "$session" picture retouch add --x X --y Y --radius R [--mode heal|clone] [--feather F] [--source-x X --source-y Y] [--start S --end S]
lutty-cli --workspace "$session" picture retouch set ID [--x X --y Y] [--radius R] [--source-x X --source-y Y]
lutty-cli --workspace "$session" picture retouch remove ID
lutty-cli --workspace "$session" picture retouch clear
```

Positions and radius are fractions of the source picture. `add` without a source runs the search and reports the offset it chose.

## Verification

- **Fill tests (`RetouchTests`).** A generated 64×64 gradient with one dark dot: after a heal spot, the dot's area is within a small tolerance of the gradient. A two-tone image: a heal across the boundary keeps the destination's tone; a clone does not.
- **Source search.** With a deliberately bad patch nearby and a good one farther off, the search picks the good one. It never picks a patch overlapping another spot.
- **Pipeline order.** A spot's result is unchanged, in source coordinates, when the crop or look changes.
- **Parity.** The same still rendered through the viewer path and the export path matches with spots present.
- **Video.** A generated one-second clip with a fixed dot: the dot is absent in the first, middle and last exported frames, and present outside a spot's time range. Give the suite a `.timeLimit`.
- **History and CLI.** Undo and redo of add, move and delete; `picture retouch add` then `list`.

## Stages

1. **Stills.** The data, search, heal and clone, the Retouch disclosure, viewer interaction, history, CLI.
2. **Video.** The same spots on every frame, with a time range.
3. **Find Dust.** Suggested spots on flat regions, accepted or dismissed one by one or all at once.
4. **Large removals.** A model or the cloud route, after an owner decision.

Size: **M** for stages 1 and 2.

## Risks and open questions

- **Quality on texture.** Patch healing is convincing on skin, sky and walls, and weak on regular patterns and edges. The movable source circle is the user's fix.
- **Pipeline placement.** Applying at the neutral stage is right for consistency but means every preview of a retouched item pays for the spots before grading. Measure with twenty spots on a 24-megapixel still.
- **Log and HDR sources.** Matching tone in log-encoded values may behave differently from display values. Check heal on an S-Log3 frame and an HLG frame.
- **Retouch on a rotated or lens-corrected RAW.** Spot coordinates must be defined after orientation and lens correction, or they will move when correction is toggled.
