# One Preview Area and a Custom Layout

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md) as UX-288, 032. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Give Lutty one left-hand preview area that every tab shares, one media selector that can shrink, hide or grow into a grid, and a layout the user can arrange and that Lutty remembers. Move every setting into the right-hand inspector, as on every other tab.

Branch: `feature/lutty-more`, from `f48e1f2` on `feature/multi-asset-overhaul` ([plan 55](55-selection-batch-and-workflows.md)).

## Why

Plan 55 made "many files" one idea: one selection and one library filter. The screen still shows that idea in several places:

- **Two library views on Batch.** Batch's stage shows its own thumbnail grid (`BatchBrowser`) above the tray's selector (`Filmstrip`). Both list the same filtered library and change the same selection.
- **Filters in three places.** Batch's toolbar holds search, kind and mark. Media's inspector edits kind. Unify's browser keeps its own search and kind. On every other tab the tray can only show a "Filtered · Clear" chip.
- **A fixed layout.** The selector is always 112 pt. The clip lanes are always shown. The inspector can only be hidden by full-screen preview. The Clean Up and Full Screen buttons sit at a fixed corner of the preview.
- **Settings is a different kind of page.** Its controls are split between a main page and the inspector, and the shortcut table needs a wide page.
- **One file at a time.** When several files are selected, the preview still shows only the current file, so Batch cannot show what it will export and matching a look across files means clicking through them.

## The owner's questions

**1. Collapsible and arrangeable UI.** *Recommended, with a limit.* Every region collapses or hides: the inspector, the clip lanes, the selector and the inspector's sections. Overlays in the preview drag, lock and hide. Regions do not dock anywhere the user likes. **Where I disagree:** free docking (inspector on the left, floating panels) would make the layout unpredictable for tutorials, captures and the CLI's `view layout`, and would cost far more than it gives. Lutty keeps fixed regions (preview, tray, inspector, rail) that the user sizes, collapses and hides. Overlays snap to nine anchor points instead of free positions, so a layout is easy to describe, test and reset.

**2. The Batch media selector.** *Agreed.* Batch does not need a second library view. `BatchBrowser` and `BatchToolbar` go. The tray's selector grows into a grid instead, and the search, kind and mark filters move onto the selector, where every tab can reach them. Batch's stage becomes the shared preview (Single or Multi, below). Batch's inspector already holds Select All, Select Shown, Clear and Make Reel ([plan 55](55-selection-batch-and-workflows.md)).

**3. Settings in the inspector.** *Agreed.* Settings becomes an inspector tab. The left side shows the shared preview, which also lets theme and tooltip changes be seen on real content. The inspector has four sections: **Shortcuts | UI | Editing | AI**. Each section has collapsible subsections. **Where I differ slightly:** the owner suggested Shortcuts, UI and AI. Style preview timing, My Auto and the FFmpeg tool paths are editing tools rather than UI, so they get their own **Editing** section instead of crowding UI.

**4. Multi-preview.** *Agreed, with two limits.* The preview toggles between **Single** and **Multi**. Multi shows the selection as a grid of graded cells. Each cell has its own play button, scrub bar and audio band, and the tray's transport controls them all. **Where I disagree:**
- *Audio.* Only one cell is heard at a time (the current file, or a cell the user solos). Mixing several soundtracks is rarely useful. A cell's speaker button solos it, and Option-click on it mixes it in.
- *How many play.* Each live cell decodes its own video. Multi shows a page of 2, 4, 6 or 9 cells (4 by default) and pages through larger selections, rather than shrinking 40 files into tiles too small to judge.

**One left-hand preview area.** *Agreed.* With the selector able to grow into a grid and the preview able to show many files, the left column is one area on every tab: the preview above the tray. Full pages (AI Generation, Workflows and Help) keep their own page in that area because their main content is not media. Unify keeps its storyboard preview; see Unify below.

## Model

### The left column

The column stays **content above one tray**, built once in `WorkspaceView`, so the tray keeps its identity, scroll position and playhead on every tab.

- **Content.** The shared preview on the editing tabs, Batch and Settings. The storyboard on Unify. A page on AI Generation, Workflows and Help.
- **Tray.** The transport slot, then the selector. The selector's top edge is a drag handle when it shows the grid.

`WorkspaceSurface` moves `settings` from `fullPages` to the preview pages. Settings is not an editing tab, so it has no full-screen preview or canvas tools.

### Layout preferences

Layout is a **setting, not an edit**. It is not undoable, not recorded by Automation and not part of a workspace's edits. It is stored per user with the other preferences (`LuttyPreferences.v1`). The CLI keeps its own copy in its view state, as it already does for the page and gallery, so `view layout` can report every layout and tests can set one.

`LuttyCore.LayoutPreferences` (Codable; missing keys decode to defaults):

| Field | Values | Default | Effect |
|---|---|---|---|
| `selector` | `hidden`, `strip`, `rows`, `grid` | `strip` | Selector height: 0, 112, 112, or a share of the column. |
| `gridFraction` | 0.2–0.8 | 0.45 | The grid's share of the column. The preview keeps at least 120 pt. |
| `lanes` | on, off | on | Off shows the transport row without the moments, video and audio lanes. |
| `inspector` | on, off | on | Off hides the inspector. The rail stays. |
| `arrangement` | `single`, `multi` | `single` | The preview mode. |
| `multiPerPage` | 2, 4, 6, 9 | 4 | Cells per Multi page. |
| `overlays` | per overlay: anchor, hidden | see below | Where the preview's overlays sit. Lock was retired on 2026-12-04. |

- `PreviewGallery` maps onto `selector`: `filmstrip` is `strip` and `grid` is `rows`. The app migrates the old `LuttyPreviewGallery` default. `view gallery` and the `toggle-media-grid` UI action keep working.
- The selector size and arrangement are **global**, not per tab. The selector keeps its place when switching tabs, which plan 55's tests rely on. The owner chose this.
- Full-screen preview still hides the inspector, rail and tray, whatever the preferences.
- **Reset Layout** (Settings › UI › Layout, the View menu and `view layout-reset`) restores every default.

`PreviewLayout` takes `LayoutPreferences` and keeps its existing fields. It adds the selector size, the grid height and whether lanes show. The CLI layout report adds `selector`, `lanes`, `previewArrangement` and, in Multi, `multiColumns`, `multiRows`, `multiCells`, `multiPage` and `multiPages`.

### The selector

The tray's selector has four sizes, chosen from a size control at its left edge, the View menu, shortcuts and the CLI:

- **Hidden.** No selector. The **Media** toggle at the left of the status line, or the shortcut, hides it and brings the strip back. The lanes hide and show the same way with the **Timeline** toggle beside it. (Revised 2026-12-04, owner: first a separate Show Media bar, then moved into the status line so there is one status bar. The selector's size, hide and filter controls are one vertical icon column at its left edge, not a menu.)
- **Strip.** One row (today's filmstrip).
- **Rows.** Two compact rows (today's "grid").
- **Grid.** A vertical grid that takes `gridFraction` of the column. Drag its top edge to resize it. The preview shrinks but keeps at least 120 pt.

**Filters live on the selector.** In Strip and Rows a filter button at the left edge opens a popover with search, kind and mark. The "Filtered · Clear" chip stays. In Grid a header row shows search, kind and mark, the count ("40 shown · 12 selected (3 hidden by filters)"), Select Shown and Clear Selection. These are the controls from `BatchToolbar`, moved. Focus Search (⌘F) focuses the selector's search field, opening the popover if needed.

The grid's tiles gain what `BatchBrowser`'s tiles had: the mark glyph, the Current tag and Make Reel from Selection in the context menu. Clicks follow plan 55: a click previews, Command-click or the check toggles, Shift-click adds a range.

Media's inspector keeps its catalogue for now, because it groups by day, event and camera. Once the selector grid can show those groups, the catalogue is a third library view and should go (see Open questions).

### The preview: Single and Multi

The preview has a **Single | Multi** control in its controls overlay, a View menu command, a shortcut and `view preview single|multi`.

**Single** is today's viewer.

**Multi** shows the selection, in library order, as a grid of cells for the current page:

- Each cell renders that file's committed edits with the same `GradeEngine` path as export, at cell size. Preview and export still show the same pixels. Text overlays, crops and style layers are included.
- Each video cell has a play button, a thin scrub bar and an audio band. Stills show the picture.
- The tray's transport controls every cell on the page. Play plays all, and Seek moves every video to the same time from its start. A clip shorter than the playhead holds its last frame. A cell's own play button plays only that cell.
- Clicking a cell makes its file current. The inspector edits the current file, and the tray's lanes show its timeline. The current cell has an outline.
- Audio follows the current file. A cell's speaker button solos that cell; Option-click mixes it in.
- Fewer than two selected files shows Single, with a note in the controls overlay. Crop, brush and text editing need one canvas, so starting one switches to Single until it ends.
- Pages: arrows in the controls overlay, and Page Up and Page Down while the preview has focus.

Multi is a view. It changes no edits and records nothing in Automation.

**Per tab.** On the editing tabs and Settings, Multi compares the selection while one file is edited. On Batch it shows what Apply and Export will act on, which answers plan 55's "graded tiles" question. Unify is described below.

### Overlays in the preview

Overlays are preview chrome, not content:

- **Controls:** no longer an overlay (owner, 2026-12-04). Single | Multi, Enhance ([plan 90](90-one-press-enhance-LATER.md)), Clean Up, Expand Preview (the inspector toggle, moved off the rail) and Full Screen sit as plain icons in a row below the preview, on the right: in a clip's transport row, or in their own 34 pt row.
- **Info:** the current file's name, size, time code and style. Hidden by default.

Text overlays and crop handles are edits and are not affected. Scopes ([plan 60](60-scopes-LATER.md)) will join this list.

A right-click on an overlay offers **Move To** (the nine anchors), **Hide** and **Reset Position**. (Revised 2026-12-04, owner: the drag grip and its Lock option were removed. The grip read as stray chrome and its padlock looked out of place.) A hidden overlay comes back from Settings › UI › Layout, the View menu or the preview's context menu. While cropping, the Controls overlay still hides, as it does today, so it never covers crop handles.

### Collapse and hide

| Part | How | Where it is remembered |
|---|---|---|
| Inspector | View menu, shortcut, a button at the top of the rail | `layout.inspector` |
| Clip lanes | A disclosure at the end of the transport row | `layout.lanes` |
| Selector | Its size control (Hidden, Strip, Rows or Grid) | `layout.selector` |
| Inspector sections | A shared `LuttyDisclosure`, adopted panel by panel | Settings' collapsed set (app only) |
| Overlays | Right-click menu, Settings, View menu | `layout.overlays` |

The rail never hides; it is how every tab is reached. The status line already hides when it has nothing to say.

### Settings

Settings is an inspector tab. The left side shows the shared preview and tray. The inspector has a section control, **Shortcuts | UI | Editing | AI**, and collapsible subsections:

- **Shortcuts:** search and the profile menu (Import, Export, Reset All) at the top, then one collapsible group per `ShortcutAction.Group`. Groups start collapsed. A search expands the matching groups. Rows are one column: name, chord badge, then the options menu. Conflict and message notices stay above the groups.
- **UI:** Appearance (theme and Tab Artwork), Tooltips (visibility, delay and duration, with the hover preview), and Layout (selector size, lanes, inspector, arrangement, cells per page, overlays and Reset Layout).
- **Editing:** Styles (style preview delay), My Auto and Media Tools (FFmpeg and FFprobe).
- **AI:** model search, then one collapsible group each for Video, Image and Clean Up models. AI Generation's Choose Models opens this section.

**Developer mode** (Settings › UI › Developer) is an app preference and is off by default. When it is on, each major component shows its code name in small, faint small caps at its top-right corner, such as `WorkspaceStage`, `WorkspaceTray`, `MediaPanel` or `Viewer`. The label is the Swift type that draws the component, so a search finds it. Labels ignore clicks, are hidden from VoiceOver and are never drawn in automation captures. Where a type name is unclear, the type is renamed; for example, `Filmstrip` becomes `MediaSelector` in stage 3.

The shortcut scopes on Settings stay global only, so typing in a settings field never triggers an editing shortcut.

### Unify

Unify's storyboard preview and storyboard belong to the Unify thread and stay as they are. This plan makes two small changes, which will be noted for that thread:

- The Unify browser's own search and kind fields go. The selector's filter is the one filter on every tab, including Unify. This settles plan 55's open question.
- The selector's sizes, including Grid, apply on Unify. Its clicks still add or remove reel sources.

Proposed for the Unify thread: make the storyboard preview a Single or Multi preview of the reel's sources, and the storyboard a lane in the tray like the clip lanes. Lutty would then have one preview area everywhere except the full pages.

## CLI

- `view selector hidden|strip|rows|grid [--fraction F]`, `view lanes on|off`, `view inspector on|off`, `view preview single|multi [--per-page 2|4|6|9] [--page N]`, `view overlay controls|info [--anchor A] [--hidden on|off]` and `view layout-reset`.
- `view gallery filmstrip|grid` stays as an alias for `view selector strip|rows`.
- `view layout` reports the new fields. Every combination of selector size, lanes, inspector and arrangement is covered by core tests of `PreviewLayout` and `MultiPreviewLayout`, and the CLI scenarios check representative layouts on every tab.
- `ui action` gains `set-selector`, `toggle-lanes`, `toggle-inspector`, `set-arrangement` and `multi-page`, so captures and tutorials can drive them.

## Stages

1. **Settings in the inspector.** `LuttySettingsPanel`, the settings parts of `GenerationModelShelf`, `LuttyDisclosure`, routing in `WorkspaceView`, and `WorkspaceSurface`. CLI tests now expect Settings as a stage.
2. **Layout preferences in core and the CLI.** `LayoutPreferences`, `PreviewLayout`, `MultiPreviewLayout`, the CLI's view state and commands, `view layout` and tests. No app changes.
3. **The selector** (after merging the tutorial work from `feature/multi-asset-overhaul`). Sizes, the grid and its drag handle, filters on the selector, and tile features from `BatchBrowser`. Remove `BatchBrowser` and `BatchToolbar` from the Batch stage, and Unify's duplicate filter fields. Store `LayoutPreferences` in `LuttySettings` and migrate the gallery default.
4. **Collapse, hide and overlays.** Inspector and lanes toggles, the overlay system, View menu commands and shortcuts, Settings › UI › Layout, and adopting `LuttyDisclosure` in the main panels.
5. **Multi-preview.** A bounded cell renderer, cell players under the shared transport, solo audio and paging.
6. **Docs and checks.** README, DESIGN, CLI.md and `Plans/README.md`, with unverified GUI checks recorded in `OPEN_ISSUES.md`.

## Status

All six stages are implemented on `feature/lutty-more`. They are built, unit-tested and covered by the CLI suite. The hands-on GUI checks are listed in `OPEN_ISSUES.md`. Two decisions were made during review: Picture with a current file shows Single, because it crops one file, and a current file that is not selected is shown alone, so the file being edited is always visible.

## Owner decisions

- The selector size and the Single | Multi arrangement are **global**, not remembered per tab (owner, 2026-12-04). The selector never moves when switching tabs. On Batch the user expands it with one click or a shortcut.

## Open questions

- **Media's catalogue.** Once the selector grid can group by day, event and camera, Media's inspector catalogue duplicates it. The proposal is to remove it and keep sort, group, import and Info in Media's inspector.
- **Inspector width.** A draggable inspector edge (300–520 pt) would help on large displays. It is left out because it changes every panel's layout tests.
- **Multi during export.** Multi cells decode alongside export. If export slows noticeably, cells pause while an export runs.
