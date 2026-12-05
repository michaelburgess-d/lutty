# Sections, Reset UI and Layout Fixes

Every inspector tab becomes a stack of collapsible sections with a Collapse All control in its header. The status line gains Reset UI and puts its toggles on the left and its information on the right. The rail stays put on every tab, the picture centres when the tray below it is hidden, and full screen draws the right-hand side to the top of the screen.

Owner feedback, 2026-12-05, after v0.6.0 and `a53e5bd`. Builds on [plan 56](56-one-preview-area-and-custom-layout.md) and the 2026-12-04 pass recorded in `OPEN_ISSUES.md` ("Inspector, preview controls and hide/show pass").

The picture placement, chrome, sections, Help, and Slice E (AI Generation and Workflows in the shared preview + inspector, retiring `WorkspaceSurface.fullPages` and `LuttyWorkspacePage`, merged **Jobs** and **Workflow** / **Last Run** sections, palette destinations, and capture readiness) are now implemented and verified headlessly on `ws2/f-ui-inspector-gen`. [Open issues](../OPEN_ISSUES.md#sections-reset-ui-and-help) records the hands-on GUI checks. Slice E was approved by the owner on 5 Dec 2026 to proceed as recommended after the [UI foundation proposal](ui-foundation-proposal-NEXT.md)'s region-host slice.

## Owner requests

1. **Centre the picture when the tray is hidden.** When the timeline lanes and the media selector are both hidden, the video or photo is centred in the preview area. Today the picture always sits on the canvas's bottom edge (`a53e5bd`).
2. **The rail never moves.** On AI Generation the rail's tab icons sit in the middle of the window, and on Unify and Help they jump down. They must be at the same place, top-anchored, on every tab.
3. **Everything in a section.** Every tab's inspector is organised into collapsible sections. Nothing sits outside one: Media and Unify have controls outside sections today. This is a design principle for every tab, the full pages (AI Generation, Workflows, Help) and Settings included.
4. **Collapse All / Expand All.** A chevron at the right end of the header's horizontal rule, under the tab art (the bottom right of the "Styles" header), collapses every section on the tab. A collapsed tab then shows only section titles. Pressing it again expands them all.
5. **Reset UI.** A Reset UI button at the left end of the status line, before the Timeline and Media toggles. It restores the default layout: timeline, media selector and inspector shown, Single preview, default sizes and overlay. It also collapses every section on every tab.
6. **Status line split.** The hide/show toggles (and Reset UI) are on the left. The status information ("6 media files · 2 imported styles", recovery messages, export progress) is on the right, right-aligned.
7. **Smaller rail icons.** The rail's icons, Help and Export among them, are too large. Drop the glyph by 2 pt (18 to 16 pt). Size the buttons to about 85% of today's 36 × 35 pt (about 31 × 30 pt). *Interpretation:* "the help and export icon menus" read as the rail, which the screenshot shows. All rail icons shrink together so the rail stays consistent. Confirm with the owner on the first screenshot.
8. **Full screen reaches the top.** In native full screen the inspector's and rail's dividers and backgrounds stop short of the top of the screen. A black band shows above them. They must run to the top edge, like the preview.
9. **Help never uses the preview area.** Help shows "Guided Tutorials", its intro and the completion message ("Well done. You finished Make a Reel.", the recap and Show Export in Finder) in the left-hand area (`TutorialPanel`'s `LuttyWorkspacePage`). That area must show the shared preview and tray, as on the editing tabs, and all of Help's content goes in its inspector. When a tutorial finishes, a **Feedback** section in Help's inspector expands and holds the completion message, recap and Show Export in Finder.
10. **No tab uses the preview area for its own page** (owner principle, 2026-12-05). The owner believed Help was the last one. **AI Generation** (its output browser, `GenerationOutputBrowser`) and **Workflows** (the workflow editor, `AutomationPanel`'s `LuttyWorkspacePage`) still do. They are the three `WorkspaceSurface.fullPages`.

## Design

### Picture placement (1)

- One rule, in one place. **Bottom** when the tray below the canvas shows a region: the clip's lanes, or the media selector (any size but Hidden). **Centred** otherwise: both hidden, no media, or full screen.
- Horizontal placement is always centred. Zoom and pan are unchanged.
- Put the rule in core next to the layout model, for example a `PreviewLayout.pictureAnchor` (`.bottom` / `.center`). `GradeEngine.viewportTransform` takes the anchor as a parameter rather than hard-coding bottom.
- The anchor must reach every place that fits the picture today. Those places are:
  - `GradeEngine.viewportTransform`
  - `Workspace.fittedCanvasFrame` / `fittedSourceFrame`, used by the crop overlay and style brush
  - the Export frame in `ViewerPresentation`
  - the text-overlay transform in `Viewer.swift`
  - `RetouchViewMapping`

  Consolidate these into one fitting helper while doing it. The UI architecture review queued in lutty-work flags this duplication.
- `view layout` reports `pictureAnchor`, and `view render` uses it, so CLI renders match the app.

### Rail (2)

`NavigationRail` puts its tabs in a `ScrollView` whose content frame has `minHeight` = the rail height but no alignment, so the stack is centred vertically. Its height also differs by tab (full pages versus split pages), so the icons move. Top-anchor the stack (`alignment: .top`) and give the rail the same height on every tab. Check AI Generation, Workflows, Unify, Help and Settings at several window heights; the first tab icon's y must be identical.

### Sections everywhere (3, 4)

- **One section component.** `LuttyDisclosure`'s `.section` level is the only top-level container in an inspector panel. A small lint or test check enforces it: `MediaPanel`, `UnifyPanel`, `ExportPanel`, `AudioPanel`'s track header, `TextPanel` presets, Batch's Selection/Apply/Export and the full pages' inspectors put everything inside sections.
  - Top-of-panel action rows, such as Media's Open Folder / Add / Photos row, Unify's header and Generation's mode buttons, go into a first section such as "Library", "Reel" or "Task". They do not float above the sections.
  - Empty or status notes ("No audio track", "None selected") sit inside the section they describe.
- **Section registry.** Each tab knows its section ids, so Collapse All and Reset UI can act on them. Register ids as panels declare them (for example a `LuttySections` environment object per tab, or a static list per `Page`).
  - Sections driven by an `expanded:` binding from workspace state (Picture's Crop & Framing, tutorial-revealed sections) must also obey Collapse All.
  - `revealed:` still holds a section open while a tutorial step or palette jump targets it.
- **Collapse All control.** A chevron button at the trailing end of the masthead's divider. It is part of `LuttyPaneMasthead` / `WorkspacePane` and sits in the same place on every tab.
  - It points down when any section on the tab is open (click collapses all) and right when all are collapsed (click expands all).
  - Tooltip and accessibility label: "Collapse All Sections" / "Expand All Sections".
  - Settings applies it per section of Keys / UI / Edit / AI.
- **Default state.** All sections collapsed is the default and the Reset UI state. A tab never opened shows only its section titles. Tutorials, palette jumps and Enhance's "open the owner" continue to open the section they need.

### Status line (5, 6)

Left to right:

1. **Reset UI**, using `arrow.counterclockwise` or similar and the same text style as the toggles.
2. The Timeline, Media and Inspector toggles.
3. A flexible gap.
4. The status text, right-aligned, then any export progress.

Reset UI:
- Sets `workspace.layout = .defaults`.
- Clears both saved section sets in `LuttySettings` and records "all collapsed" (see Default state).
- Leaves edits, the selection, shortcuts, theme and other preferences alone.
- Is not undoable and is not recorded by Automation, as a layout preference.
- Has a tooltip that says exactly what it resets. A confirmation is not needed, but it shows a status message ("Layout reset").
- Is available from View ▸ Reset UI and the command palette, and as `ui action reset-ui` in the CLI (the CLI resets its own view layout; section state is app-only, as plan 56 records). `view layout-reset` stays as the CLI's layout-only reset.

### Rail icons (7)

`RailIcon`: glyph 18 to 16 pt (compact 14 to 12 pt), frame 36 × 35 to about 31 × 30 pt, keeping the selected background's corner radius proportional. Re-check the tutorial rail spotlight and `HistoryBar`/Jobs icons for alignment, and that the rail width (`LuttyTheme.railWidth`) still centres them.

### Full screen (8)

In native full screen (`workspace.nativeFullscreen`) the inspector column, its divider, the rail and its divider extend under the top safe area, as the preview already does (`ignoresSafeArea(.container, edges: .top)` in `WorkspaceView`).
- Apply the same to the inspector pane background, the rail background and the 1 pt dividers, rather than to the whole stack, so the masthead's content still starts below the menu-bar reveal area.
- Check both preview full screen and native window full screen.

### Help, AI Generation and Workflows in the inspector (9, 10)

- **Retire the full-page surface.** `WorkspaceSurface.fullPages` empties. Help, AI Generation and Workflows become preview pages: the shared preview and tray on the left, all controls in sections in the inspector.
  - Update `WorkspaceSurface`, `PreviewLayout`'s surfaces and the CLI `view layout` surface report and its scenarios.
  - Update the tutorials' targets, which today point at full-page controls.
  - Expand Preview and the preview controls then work on these tabs too, and the status line's separate Inspector toggle is no longer needed.
- **Help.** Inspector sections, in order:
  - **Tutorials:** the existing picker, plus the intro text that sits on the left today.
  - **Feedback:** collapsed and empty until a tutorial finishes. Then it expands (even after Collapse All or Reset UI) and holds "Well done. You finished …", the recap, the output's name and Show Export in Finder. Starting another tutorial clears it.
  - **About exports:** the note that tutorials write new files and never overwrite the samples. It may fold into Tutorials.
- **AI Generation.** The preview shows the selected job's result (image or video) like any media, with a placeholder while a job runs. The saved-jobs list becomes a **Jobs** section in the inspector, beside the existing Task, Prompt/Model, Account and Jobs controls (merge the two job lists). Clean Up's source keeps showing in the preview.
- **Workflows.** The preview shows the workflow's current source file. The workflow being edited (name, steps, last run's results) becomes inspector sections: **Workflow** (name and steps, with the existing insertion point and reorder), **Last Run**, then the existing Library, Record, Save and Run.
- **Parity.** Automation recording, the CLI's automation and generation commands, and captures are unaffected, because only presentation moves. Re-check tutorials (Record a Workflow), the command palette's destinations on these tabs, and `ui screenshot` for each tab.

## Slices

Each slice is independently shippable. The UI slices go to the UI/UX route. Build with the AGENTS.md wrappers, at most two compiling agents at once.

| Slice | Items | Owned files (main ones) | Verification |
|---|---|---|---|
| A · Layout model | 1 | `Sources/LuttyCore/PreviewLayout.swift`, `Grade.swift` (`viewportTransform`), `ViewerPresentation.swift`; `Workspace.swift` fitting; `Viewer.swift` text transform; `RetouchCanvas.swift`; CLI `view layout`/`view render`; `LayoutPreferencesTests`, `ColourRenderBoundaryTests`, `Scripts/test_cli.py` layout scenarios | Core tests for both anchors in every tray state; CLI `pictureAnchor`; crop/brush/text overlays line up (off-screen render or mapping tests) |
| B · Chrome | 2, 5, 6, 7, 8 | `WorkspaceView.swift` (`NavigationRail`, `StatusLine`, `statusToggles`, safe-area), `RailIcon.swift`, `WorkspacePane.swift` (inspector background), `LuttyApp.swift` (View ▸ Reset UI), palette action, CLI `ui action reset-ui` | Build; rail icon y identical on every tab (log or test the frame); CLI scenario for `reset-ui` |
| C · Sections | 3, 4 | `LuttyDisclosure.swift`, `TabArtwork.swift` (masthead chevron), a section registry, and every inspector panel file (Media, Styles, Picture, Audio, Text, Export, Unify, Batch, Workflows, AI Generation, Help, Settings) | Build; a check that no panel has content outside a section; Collapse All then Expand All restores; tutorials and palette jumps still open their section |

| D · Help in the inspector | 9 | `TutorialViews.swift` (`TutorialPanel`), `GuidedTutorials.swift` (completion → Feedback), `WorkspaceSurface.swift`/`WorkspaceView.swift` routing for Help, CLI surface report and scenarios | Build; finishing each tutorial in the CLI tutorial scenarios still verifies; the Feedback section opens on completion; the left side is the preview |
| E · AI Generation and Workflows in the inspector | 10 | `GenerationPanel.swift`, `GenerationOutputs.swift`, `GenerationWorkspace.swift` (selection to preview), `AutomationPanel.swift`, `AutomationWorkspace.swift`, routing, CLI surface and scenarios | Build; generation and automation CLI scenarios; tutorials; palette jumps; captures |

Run D before E. D is small and closes the owner's direct report. E is larger and uses the components from the [UI foundation proposal](ui-foundation-proposal-NEXT.md) (approved 5 Dec 2026). The owner approved E's design, as described under "Help, AI Generation and Workflows in the inspector", on 5 Dec 2026.

Slice C touches every panel, so run it as one agent, or split by panel group with disjoint files. B and C both touch the masthead area: B owns `WorkspacePane.swift`, C owns `TabArtwork.swift`. A and B can run in parallel. C's Reset UI hook (collapse every section) lands after B adds the button.

## Not in scope

The UI foundation refactor proposed by the queued UI architecture review. These slices should use and extend shared components (`LuttyDisclosure`, one fitting helper, one status-item style) rather than add new one-off ones, so that refactor gets easier rather than harder.

## Hands-on checks (GUI)

- Help: the preview and tray show on the left. Finish a tutorial and the Feedback section opens with the recap and Show Export in Finder. Start another tutorial and Feedback clears.
- AI Generation and Workflows (after E): no tab replaces the preview area with its own page.

- Hide both Timeline and Media on a clip and on a still: the picture is centred. Show either: it sits on the transport or controls row. Full screen: centred.
- The rail's first icon is at the same y on every tab, at three window heights.
- Collapse All and Expand All on every tab. After Reset UI every tab shows only section titles, and Timeline and Media are shown.
- Status line: Reset UI and toggles on the left, status text on the right, at narrow and wide windows.
- Rail icons at the new size; the tutorial rail highlight.
- Native full screen: rail and inspector reach the top of the screen with no black band.
