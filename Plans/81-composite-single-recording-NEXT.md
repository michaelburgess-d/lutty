# Composite from a Single Recording

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) as UX-246–249. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Take one pre-composited recording, such as a Zoom, Teams or Meet export, or a screen recording with a webcam bubble already in it, and treat its parts as if they were separate sources. Mark the face region and the shared-screen region, and [Composite](80-composite-NEXT.md) can re-lay them out, zoom into the screen, add title cards and a new background, and crop away the meeting app's chrome.

## Why

Most recorded talks and demos arrive as one flat video. The layout is whatever the meeting app chose: a shared screen with a strip of small faces, black bars, name labels and toolbars. Making that presentable today means cropping to one region and losing the rest.

The idea here is small: a **region** of a recording is a source. Once regions exist, everything in plan 80 works on them unchanged.

## Experience

### Starting

- In Record › Composite, choose **New from One Recording** and pick the file.
- Or right-click a video in Media and choose **Open in Composite**.

### Primary workflow

1. Lutty analyses the recording and proposes regions, drawn as labelled rectangles over a frame: `Screen`, `Camera 1`, `Camera 2`.
2. Adjust any rectangle by dragging, delete wrong ones, or draw one by hand. Pick which face is the presenter.
3. If the recording's layout changes part-way (someone starts sharing), the timeline shows a marker there and each stretch has its own regions.
4. Click **Use These Regions**. The regions appear in the Sources bin as `Screen` and `Camera`, already in sync because they come from one file.
5. From here it is ordinary Composite: pick Presenter, add a background and a title card, switch layouts, export.

### Clean-up presets

One-click starting points, each just a set of ordinary Composite and per-file settings:

| Preset | What it does |
|---|---|
| **Tidy** | Crops to the shared screen and the presenter, drops chrome and other participants, trims silence at the start and end, cleans the voice. |
| **Presenter** | The Presenter layout: screen in a panel, presenter as a circle, a chosen background, an opening title card. |
| **Screen only** | The shared screen full-frame, with zoom on activity. |
| **Talking head** | The presenter's region full-frame, for stretches with no screen share. A warning notes the low resolution. |

### Regions panel

| Control | Notes |
|---|---|
| Detect Regions | Runs the analysis again. |
| Region list | Role, size in pixels, and the time range it applies to. |
| Role | Screen, Camera, Content, Ignore. |
| Presenter | Which Camera region is the main one. |
| Apply To | This stretch, or the whole recording. |
| Hide Others | Blur or cover regions marked Ignore if they remain visible in a layout. |

## How it works

### Virtual sources

A `CompositeSource` gains an optional `region`: a rectangle in the parent file, as fractions of its frame, with an optional time range. The compositor crops the parent's frame to the region before placing it in a slot. Nothing else in Composite needs to know the source is virtual.

Several regions of one file share one decode. The sync offset between them is zero by definition.

### Finding regions

On frames sampled every few seconds:

1. **Find panels.** Meeting layouts are rectangles separated by flat-colour gaps or black bars. Summing edges along rows and columns finds the gaps; the spaces between are candidate panels.
2. **Classify each panel.** A face inside a panel with camera-like texture suggests Camera. Flat colour, sharp edges and text suggest Screen. Thin strips with text suggest labels or toolbars, marked Ignore. Vision text recognition reads those strips: a name under a face labels that Camera region ("Camera · Priya"), and dense text across a panel confirms it is a shared screen.
3. **Keep what is stable.** A panel must appear in the same place across several samples to count.
4. **Split into stretches.** When the set of panels changes and stays changed, start a new stretch with its own regions.

Detection only proposes. The user confirms before anything is used, and hand-drawn regions always work.

### Who is the presenter

With several faces, the first release asks the user to pick, showing each face with the name read from its label where there is one. Later options, in order of reliability: the highlight border some meeting apps draw round the active speaker, then mouth movement from face landmarks. Sound cannot tell faces apart, because the recording has one mixed track.

### Resolution

A carved region is small. In a 1080p meeting recording a face tile may be about 320 pixels wide and the shared screen about 1,500.

- A face in a circle or small panel looks fine.
- A face full-frame will be soft. The Talking head preset warns, and offers enhancement once [plan 40](40-frame-processing-LATER.md) provides it.
- A screen region placed in a panel at 1080p needs little or no enlargement.

Each region shows its pixel size, and a layout that enlarges a region more than about 1.5 times is flagged.

### Zooming into the screen

This is plan 80's focus region, applied to the Screen region. Zoom on activity follows the cursor and changing pixels inside it. Because the region is already a crop, zooming further enlarges fewer real pixels; the same 1.5-times flag applies.

### Privacy

Other participants' faces and names are often in the frame. Marking their regions Ignore removes them from layouts that do not show the whole recording. Where they would still be visible, **Hide Others** covers or blurs them, reusing [plan 12](12-face-privacy-LATER.md)'s blur.

## Implementation

### New files

- `Sources/LuttyCore/Composite/CompositeRegions.swift` — panel finding, classification, stability and stretches. The geometry is pure and takes sampled measurements, so it tests without media.
- `Sources/LuttyApp/CompositeRegionsEditor.swift` — rectangles over the viewer, the regions list, the stretch markers.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/Composite/CompositeProject.swift` | `region` and its time range on a source. |
| `Sources/LuttyCore/Composite/CompositeRenderer.swift` | Crop to the region before placing; share one decode between regions of a file. |
| `Sources/LuttyCore/Composite/CompositeAnalysis.swift` | Run region detection; skip audio sync for regions of one file. |
| `Sources/LuttyApp/CompositeWorkspace.swift`, `CompositePanel.swift` | New from One Recording, the clean-up presets, the resolution flags. |
| `Sources/LuttyApp/MediaPanel.swift`, `Filmstrip.swift` | Open in Composite in the context menu. |
| `Sources/LuttyCLI/CompositeCommands.swift` | The commands below. |

## CLI contract

```sh
lutty-cli composite regions detect RECORDING [--samples N]
lutty-cli composite new PROJECT.json --recording PATH [--preset tidy|presenter|screen-only|talking-head] [--regions-file PATH]
lutty-cli composite regions list PROJECT.json
lutty-cli composite regions set PROJECT.json ID [--x X --y Y --width W --height H] [--role screen|camera|content|ignore] [--start S --end S]
```

`regions detect` returns the proposed stretches, each with its regions: role, rectangle, pixel size and a confidence. A regions file in the same shape can be passed to `composite new`, so a detection can be reviewed or edited before use.

## Verification

- **Geometry tests (`CompositeRegionsTests`).** Synthetic layouts as rectangle lists and edge profiles: a screen with a right-hand strip of three tiles; a two-by-two gallery; a single full-frame speaker; a letterboxed share. Assert the panels found, their roles from stub classifications, and the stability rule.
- **Stretches.** A sequence that changes layout at a known sample yields two stretches with the right boundary.
- **Render.** A generated 64×36 clip with a coloured block in one corner: a region over the block, placed in a slot, yields that colour at the slot's centre. Give the suite a `.timeLimit`.
- **Real recordings.** `Scripts/composite_regions.py` runs `composite regions detect` on a folder of recordings and writes one annotated frame per stretch, for checking by eye. Detection quality is judged on real exports from each meeting app, not in unit tests.
- **Parity.** A project with regions gives equal plans in the app and CLI.

## Stages

1. **Manual regions.** Draw rectangles, assign roles, use them as sources, the resolution flags, CLI. Needs plan 80 stage 1.
2. **Detection.** Panels, roles and stretches for the common layouts; the review step.
3. **Clean-up presets and Hide Others.**
4. **Active speaker.** Highlight border, then mouth movement.

Size: **M** on top of plan 80. Stage 1 is **S–M**.

## Risks and open questions

- **Meeting apps change their layouts.** Detection relies on general structure, not on any one app's design, and must fail to "draw it yourself" gracefully.
- **Dark themes and full-bleed shares.** Panels without visible gaps will not be found by edge profiles. Face detection gives a fallback for camera tiles; the screen is then "everything else".
- **Low resolution is a hard limit.** No layout can make a 320-pixel face sharp at full frame. The flags and warnings should set expectations early.
- **Recording consent and privacy.** Recordings contain other people. Hide Others should be suggested whenever regions are marked Ignore and the chosen layout still shows them.
- **Moving tiles.** Some apps reorder tiles as people speak. Stretches handle a change that lasts; rapid reshuffling needs tracking by face, which is out of scope for the first release.
