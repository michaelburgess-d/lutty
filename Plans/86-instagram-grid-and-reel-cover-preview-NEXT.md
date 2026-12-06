# Instagram Profile Grid and Reel Cover Preview

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [74](74-export-and-batch-UI-NEXT.md) as UX-251. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Preview selected photos and clips as a 3-column Instagram profile grid to judge visual flow and colour cohesion before exporting, and pick a dedicated **Reel Cover** frame per video clip with both 9:16 and 3:4 profile-grid framing checks.

Builds on Multi preview ([plan 56](56-one-preview-area-and-custom-layout.md), [MultiPreview.swift](../Sources/LuttyApp/MultiPreview.swift), [MultiPreviewLayout.swift](../Sources/LuttyCore/MultiPreviewLayout.swift)), Grab Frame ([NEXT-FEATURES.md](../NEXT-FEATURES.md#quick-workflow-additions)) and `LibrarySnapshot` ([LibraryStore.swift](../Sources/LuttyApp/LibraryStore.swift)).

## Status

Milestone 3 implemented and verified headlessly on `ws2/g-instagram-workflow` (live GUI checks open in [OPEN_ISSUES.md](../OPEN_ISSUES.md)):
- **Core:** `ProfileGridLayout.swift` (`MultiPreviewStyle`, `ProfileGridAspect`, `ProfileGridLayout`), `ReelCover.swift` (`ReelCover`, timeline/cut resolution, `gridCropRect`, `exportCover`), `Grade.reelCover`, `EditHistory` `.reelCover`, `AutomationWorkflow` v13 (`ReelCoverChange`), `LayoutPreferences` (`multiStyle`, `profileGridAspect`), `Shortcuts`, `PaletteIndex`, `SettingsRegistry`, and un-letterboxed `MultiPreviewCell.Request` grid rendering.
- **App:** `ProfileGridView.swift`, `ReelCoverControls.swift`, `WorkspaceProfileAndNotes.swift`, Compare | Profile Grid switcher in `PreviewOverlays.swift`, `MultiPreview.swift` / `MultiPreviewPlayback.swift`, transport/timeline Set as Reel Cover menus, companion `<stem>__cover.jpg` export in `WorkspaceExport.swift`, and opt-in `Use Profile Grid order` in Batch Carousel.
- **CLI:** `edit reel-cover`, `export run --export-cover`, `view preview --style|--grid-aspect`, `view layout` Profile Grid fields, and `ui action profile-grid`.

## Why

Creators rarely post one photo or Reel in isolation. Two recurring problems happen right before export:

1. **Grid cohesion is invisible in a 2×2 or 2×3 comparison view.** Lutty's Multi preview fits each cell with `.scaledToFit()` and overlays filename pills and video scrub bars — ideal for comparing grades, but very different from Instagram's tight 3-column vertical grid where every post is centre-cropped to **3:4** (with legacy 4:5 or 1:1 expectations). Checking whether nine edits sit well together currently requires exporting them and loading a separate phone grid-planner app.
2. **A Reel's first frame is rarely its best cover.** Opening frames often fade in from black, show camera shake or miss the title card. Picking a Reel cover frame inside Lutty — and seeing how its 9:16 frame crops down to the 3:4 profile grid — lets the user grade, title and export both the Reel and its matching cover JPEG from the same source of truth.

## Experience

### Where it lives

- **Preview controls row (`PreviewOverlays.swift` / `MultiPreview.swift`).** When Multi preview is active (2+ selected items), adds a compact mode toggle: **Compare** (existing Multi preview) vs **Profile Grid** (3-column Instagram grid mockup).
- **Video transport / Timeline menu and Export inspector (`ExportPanel.swift`).** Adds **Set as Reel Cover** (captures the current edited playhead as the clip's cover frame), a compact **Reel Cover** preview thumbnail inside `Export › Output Settings` when a video is selected, and an **Export Cover Image** checkbox when exporting `Instagram Reel`.
- **No new rail tab.** Profile Grid is a presentation mode of Multi preview; Reel Cover lives inside existing video and Export controls.

### Profile Grid preview

```
┌───────────────────────────────────────────────┐
│  Profile Grid · 3:4   [3:4 | 4:5 | 1:1]       │
│  ┌──────────┐ ┌──────────┐ ┌──────────┐       │
│  │          │ │    ▶     │ │    ❐     │       │
│  │  Item 1  │ │  Reel 2  │ │  Item 3  │       │
│  │          │ │ (cover)  │ │          │       │
│  └──────────┘ └──────────┘ └──────────┘       │
│  ┌──────────┐ ┌──────────┐ ┌──────────┐       │
│  │          │ │          │ │          │       │
│  │  Item 4  │ │  Item 5  │ │  Item 6  │       │
│  │          │ │          │ │          │       │
│  └──────────┘ └──────────┘ └──────────┘       │
└───────────────────────────────────────────────┘
```

- **Exact 3-column geometry.** Always renders 3 columns with a tight 2 pt gutter, centred at phone-like width inside the preview area, and scrolls vertically for selections larger than 9 items (up to the current selection).
- **Tile framing.** Each tile renders its committed grade with `.scaledToFill()` cropped to the chosen grid aspect (`3:4` default, `4:5`, or `1:1`), matching how Instagram crops Feed posts and Reel covers on a profile.
- **Clean chrome.** No filename banners or video scrub bars over tiles; only a minimal corner glyph on video cells (`play.fill`) and an accent outline on the current file. Hovering shows the filename in a tooltip.
- **Drag to reorder preview.** Users can drag tiles to test different posting orders in the grid. Reordering updates an optional **Grid Order** preference for the current folder (and can optionally feed [plan 85](85-instagram-carousel-and-split-panorama-NEXT.md)'s Carousel order) without renaming any source files. A **Reset to Library Order** button clears the custom order.
- **Click to edit.** Clicking any tile makes it the current file so the user can tweak its look or warmth in the right inspector while watching the whole 3-column grid stay balanced.

### Reel Cover selection & export

1. Scrub a video to the desired poster moment (or a title frame).
2. Choose **Set as Reel Cover** (from the preview transport menu, timeline context menu, Command Palette `⌘K`, or `Export › Reel Cover`).
3. Lutty stores the cover time (in edited timeline seconds / rational source time) and an optional **Grid Crop Offset** (`−1.0` to `+1.0`, default `0` = centred) so the user can nudge the 3:4 profile-grid window up or down inside the 9:16 frame (matching Instagram's "Adjust profile grid preview" step).
4. In `Export › Output Settings` (for video), a small **Reel Cover** disclosure row shows the cover thumbnail side-by-side in **9:16** and **3:4 Grid** crop, with **Jump to Cover**, **Set to Playhead**, **Clear**, and **Export Cover JPEG** (`<stem>__cover.jpg`).
5. In **Profile Grid** preview, any clip with a committed Reel Cover automatically displays that cover frame at its chosen grid-crop offset instead of frame 0.

### Controls

| Control | Placement | Default | States |
|---|---|---|---|
| Multi View Mode | Preview controls (when Multi active) | Compare | Compare, Profile Grid |
| Grid Cell Aspect | Profile Grid header bar | 3:4 | 3:4 (current IG grid), 4:5, 1:1 |
| Reset Grid Order | Profile Grid header bar | Disabled until reordered | Restores library selection order |
| Set as Reel Cover | Transport menu, Timeline menu, `Export › Output Settings`, `⌘K` | Unset (uses frame 0) | Commits edited playhead time as cover frame |
| Cover Grid Offset | `Export › Output Settings` (when cover set) | 0% (centred) | Slider `−100%` to `+100%` vertically (or horizontally on landscape) |
| Export Cover Image | `Export › Output Settings` (video on IG Reel preset) | Off (On once cover is explicitly set) | Exports `<stem>__cover.jpg` alongside the MP4 |

## Design

### Core data model

1. **Profile Grid layout (`ProfileGridLayout.swift`).**
   - Pure layout struct in `LuttyCore` alongside `MultiPreviewLayout.swift`.
   - Computes 3-column cell frames for `aspect` (`3:4`, `4:5`, `1:1`), `gutter = 2`, maximum column width so the grid reads naturally on wide monitors, and maps grid-crop offsets into normalised `CGRect` windows inside any source aspect.
   - `PreviewLayout` / `LayoutPreferences` adds `multiStyle: MultiPreviewStyle` (`.compare` / `.profileGrid`, default `.compare`) and `profileGridAspect: ProfileGridAspect` (`.threeByFour`, `.fourByFive`, `.square`, default `.threeByFour`). Like Multi mode itself, these are view preferences (not undoable, not recorded by Automation).

2. **Reel Cover edit (`ReelCover.swift` on `Grade`).**
   ```swift
   public struct ReelCover: Equatable, Codable, Sendable {
       /// Position on the edited timeline (or nil if cleared).
       public var timeSeconds: Double
       /// Vertical shift of the profile-grid crop window inside the delivered frame (-1...1, 0 = centred).
       public var gridOffset: Double = 0
   }
   ```
   - Stored as `var reelCover: ReelCover? = nil` on `Grade` (and persisted in `LibrarySnapshot` as an optional field so older libraries load unchanged).
   - **Undoable & Automation-recorded.** Setting, adjusting offset, or clearing `reelCover` commits one edit transaction through `Workspace` (like `crop` or `moments`), supports Undo/Redo and CLI parity.
   - **Timeline edits resilience.** When cuts/ripples shorten the timeline, clamp `reelCover.timeSeconds` into the valid edited range `[0, editedDuration]` (or store source time mapped through `TimelineEdits` so a cut after the cover frame never shifts the chosen frame; if the cover's segment is deleted, warn and fall back to nearest surviving frame).
   - **Shared render parity.** Both the `ProfileGrid` cell thumbnail and the exported `<stem>__cover.jpg` decode the frame at `reelCover` through the exact same `Grab Frame` / `ProductionExport.renderPreview` pipeline (including style stack, Picture adjustments, crop and active `TextOverlay` layers at that timestamp).

### Unify coordination

- `Sources/LuttyCore/Unify/` is owned by the Unify thread. Do not edit Unify files in this plan; instead expose `ReelCover` and the cover-export helper in `LuttyCore` so the Unify thread can later adopt cover selection on assembled reels if desired.

## Implementation

### New files

- `Sources/LuttyCore/ReelCover.swift` — `ReelCover` model, source-time mapping through `TimelineEdits`, profile-grid crop rect solver (`gridCropRect(in:aspect:offset:)`), and clamping helpers.
- `Sources/LuttyCore/ProfileGridLayout.swift` — `MultiPreviewStyle`, `ProfileGridAspect`, 3-column geometry and ordering helpers.
- `Sources/LuttyApp/ProfileGridView.swift` — Scrollable 3-column Instagram grid view reusing `MultiPreviewModel` cells, clean chrome, drag-to-reorder and click-to-select.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/Grade.swift` | Add `public var reelCover: ReelCover? = nil` and include it in edit hashing/equality and `Reset Edits`. |
| `Sources/LuttyCore/PreviewLayout.swift` | Add `multiStyle` and `profileGridAspect` to `LayoutPreferences`. |
| `Sources/LuttyCore/Shortcuts.swift` | Add `.setReelCover` and `.toggleProfileGrid` actions (unassigned by default, palette keywords `"reel cover"`, `"thumbnail"`, `"profile grid"`, `"instagram grid"`). |
| `Sources/LuttyApp/LibraryStore.swift` | Persist optional `reelCover` on stored edits and optional `profileGridOrder: [String]?` (relative file paths) on `LibrarySnapshot`. |
| `Sources/LuttyApp/MultiPreview.swift`, `MultiPreviewPlayback.swift` | Switch between Compare and `ProfileGridView`; render video cell thumbnails at `grade.reelCover` time when set instead of `0 s`. |
| `Sources/LuttyApp/ExportPanel.swift`, `WorkspaceExport.swift` | Show Reel Cover preview + offset slider + **Export Cover Image** toggle; enqueue companion `<stem>__cover.jpg` write alongside Reel MP4 exports. |
| `Sources/LuttyCLI/WorkspaceOperation+Edit.swift`, `WorkspaceOperation+Export.swift`, `WorkspaceOperation+View.swift` | Add `edit reel-cover` command, `--export-cover` flag on `export run`, and `multiStyle`/`profileGridAspect` in `view layout`. |

## CLI contract

```sh
# Commit or clear a clip's Reel Cover frame
lutty-cli --workspace "$session" edit reel-cover --time 2.4 [--grid-offset -0.15]
lutty-cli --workspace "$session" edit reel-cover --clear

# Export Reel video plus companion 1080x1920 cover JPEG
lutty-cli --workspace "$session" export run out/ --preset instagram-reel --export-cover

# Inspect Profile Grid layout preferences
lutty-cli --workspace "$session" ui action profile-grid --value on
lutty-cli --workspace "$session" view layout
```

`edit reel-cover` returns `{ "timeSeconds": 2.4, "gridOffset": -0.15, "gridCropRect": [x, y, w, h] }`. `export run --export-cover` writes `<stem>__instagram-reel.mp4` and `<stem>__instagram-reel__cover.jpg`, reporting both paths in the JSON receipt.

## Verification

- **Unit tests (`ReelCoverTests`, `ProfileGridLayoutTests`, `.timeLimit`).**
  - Verify `gridCropRect` on 9:16 (`1080 × 1920`) for `3:4`, `4:5` and `1:1` at offsets `-1`, `0`, `+1`; assert the rect never leaves `[0, 1]`.
  - Verify `reelCover` survives a timeline cut outside its segment, clamps cleanly if its segment is deleted, and round-trips through `LibrarySnapshot` JSON with backwards compatibility when omitted.
  - Verify `ProfileGridLayout` computes exact 3-column rects and preserves custom reorder lists even when files are added/removed from the selection.
- **Cover parity test.** Generate a 64×114 two-second test clip with a distinct colour change at `1.0 s`; set `reelCover` to `1.2 s`, apply a style and title overlay, and run `export run --preset instagram-reel --export-cover`; assert cover JPEG pixels match `export frame --time 1.2` at the same dimensions.
- **CLI scenarios.** Test `edit reel-cover`, Undo/Redo restoring the prior cover, `edit reset` clearing it, and `export run --export-cover`.
- **GUI check.** Build `LuttyApp`; open 9 mixed stills/clips in Multi → Profile Grid, verify 3:4 / 4:5 / 1:1 switching, drag-reordering, live grade update on click, and Reel Cover thumbnail updates.

## Stages

1. **Reel Cover model, undo & companion JPEG export.** `ReelCover.swift`, `Grade.swift`, `LibraryStore.swift`, `WorkspaceExport.swift`, `ExportPanel.swift`, and CLI `edit reel-cover` / `--export-cover`.
2. **Profile Grid preview.** `ProfileGridLayout.swift`, `ProfileGridView.swift`, `MultiPreview.swift` integration (rendering clips at `reelCover`), 3:4/4:5/1:1 switch and drag-to-reorder.

Size: **M**.

## Not in scope

- Fetching a user's existing live posts from Instagram to populate the lower rows of the grid (purely local to the current Lutty selection/folder).
- Direct publishing of Reels or covers to Instagram.
- Editing Unify's storyboard cover directly (deferred to the Unify thread after stage 1 lands in `LuttyCore`).

## Risks and open questions

- **Multi preview performance with large grids.** A user may select 30+ files in Profile Grid mode. Only decode/render tiles within the visible scroll viewport (plus one row buffer) so memory and CPU stay bounded, matching `MultiPreviewModel`'s existing cell budget.
- **Custom grid order vs Batch Carousel order.** Keep custom grid order as an opt-in folder preference so it never surprises users who rely on Media Sort (Name / Captured) in Batch; offer an explicit `"Use Grid Order"` toggle in Batch Carousel if both plans are active.
