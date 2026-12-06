# Sections, Reset UI, Shell and Layout Fixes

Every inspector tab becomes a stack of collapsible sections with a Collapse All control in its header. The status line gains Reset UI and puts its toggles on the left and its information on the right. The rail stays put on every tab, the picture centres when the tray below it is hidden, and full screen draws the right-hand side to the top of the screen.

**Status:**
- **Slices A–E (2026-12-05):** Implemented and verified headlessly on `ws2/f-ui-inspector-gen` after v0.6.0 and `a53e5bd`. Builds on [plan 56](56-one-preview-area-and-custom-layout.md) and the 2026-12-04 pass recorded in `OPEN_ISSUES.md` ("Inspector, preview controls and hide/show pass"). [Open issues](../OPEN_ISSUES.md#sections-reset-ui-and-help) records the hands-on GUI checks. Slice E (AI Generation and Workflows in the shared preview + inspector, retiring `WorkspaceSurface.fullPages` and `LuttyWorkspacePage`, merged **Jobs** and **Workflow** / **Last Run** sections, palette destinations, and capture readiness) was approved by the owner on 5 Dec 2026 after the [UI foundation proposal](ui-foundation-proposal-NEXT.md)'s region-host slice.
- **UX overhaul (v0.10.0 review, approved 6 Dec 2026):** Proposed — extends this plan with rail grouping/labels and bottom-pinned Settings & Help (`UX-017`, `UX-133`), switchable header titles (`UX-018`), one layout vocabulary (`UX-019`), per-surface tray starting state (`UX-020`), labelled Collapse All (`UX-022`), a complete menu bar (`UX-023`), rail-aligned tab shortcuts (`UX-024`), left- or right-biased layout (`UX-134`), a resizable Inspector (`UX-288`), and Settings auto-reveal (`UX-289`). See [UX overhaul (v0.10.0 review, 6 Dec 2026)](#ux-overhaul-v0100-review-6-dec-2026) below.

## Owner requests

1. **Centre the picture when the tray is hidden.** When the timeline lanes and the media selector are both hidden, the video or photo is centred in the preview area. Today the picture always sits on the canvas's bottom edge (`a53e5bd`).
2. **The rail never moves.** On AI Generation the rail's tab icons sit in the middle of the window, and on Unify and Help they jump down. They must be at the same place, top-anchored, on every tab.
3. **Everything in a section.** Every tab's inspector is organised into collapsible sections. Nothing sits outside one: Media and Unify have controls outside sections today. This is a design principle for every tab, the full pages (AI Generation, Workflows, Help) and Settings included.
4. **Collapse All / Expand All.** A chevron at the right end of the header's horizontal rule, under the tab art (the bottom right of the "Styles" header), collapses every section on the tab. A collapsed tab then shows only section titles. Pressing it again expands them all. *(Revised by `UX-022` below: replaced by a labelled `Collapse All` / `Expand All` button in the same slot.)*
5. **Reset UI.** A Reset UI button at the left end of the status line, before the Timeline and Media toggles. It restores the default layout: timeline, media selector and inspector shown, Single preview, default sizes and overlay. It also collapses every section on every tab. *(Revised by `O-1` and `OA-1`: Reset UI now reopens each tab's starting section per [plan 65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) rather than collapsing every section, and sits on the right of the preview tray as `Reset UI · Jobs · History · Revert Edits` per [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md).)*
6. **Status line split.** The hide/show toggles (and Reset UI) are on the left. The status information ("6 media files · 2 imported styles", recovery messages, export progress) is on the right, right-aligned. *(Superseded by the two-tray status contract in [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131` and `UX-132`.)*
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

*(Extended by [`UX-133`](#ux-133--rail-settings-and-help-pinned-to-the-bottom-with-no-divider-bar), [`UX-017`](#ux-017--group-and-label-the-rail) and [`UX-134`](#ux-134--left--or-right-biased-layout-an-interface-setting) below: remove the horizontal divider bar, pin Settings and Help to the bottom outside the scroll area, show the selected tab label and hover-overlay labels/group captions, and clear the traffic-light window buttons in left-bias mode.)*

### Sections everywhere (3, 4)

- **One section component.** `LuttyDisclosure`'s `.section` level is the only top-level container in an inspector panel. A small lint or test check enforces it: `MediaPanel`, `UnifyPanel`, `ExportPanel`, `AudioPanel`'s track header, `TextPanel` presets, Batch's Selection/Apply/Export and the full pages' inspectors put everything inside sections.
  - Top-of-panel action rows, such as Media's Open Folder / Add / Photos row, Unify's header and Generation's mode buttons, go into a first section such as "Library", "Reel" or "Task". They do not float above the sections.
  - Empty or status notes ("No audio track", "None selected") sit inside the section they describe.
- **Section registry.** Each tab knows its section ids, so Collapse All and Reset UI can act on them. Register ids as panels declare them (for example a `LuttySections` environment object per tab, or a static list per `Page`).
  - Sections driven by an `expanded:` binding from workspace state (Picture's Crop & Framing, tutorial-revealed sections) must also obey Collapse All.
  - `revealed:` still holds a section open while a tutorial step or palette jump targets it.
- **Collapse All control.** A chevron button at the trailing end of the masthead's divider. It is part of `LuttyPaneMasthead` / `WorkspacePane` and sits in the same place on every tab. *(Revised by [`UX-022`](#ux-022--collapse-all-as-a-labelled-button) below: replaced by a labelled `Collapse All` / `Expand All` text button.)*
  - It points down when any section on the tab is open (click collapses all) and right when all are collapsed (click expands all).
  - Tooltip and accessibility label: "Collapse All Sections" / "Expand All Sections".
  - Settings applies it per section of Keys / UI / Edit / AI. *(Settings section names updated per `UX-018` and [plan 96](96-settings-and-configuration-pass-UI-NEXT.md).)*
- **Default state.** All sections collapsed is the default and the Reset UI state. A tab never opened shows only its section titles. Tutorials, palette jumps and Enhance's "open the owner" continue to open the section they need. *(Revised by `O-1` and [plan 65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) `UX-014`: on a tab's first visit and after Reset UI, each tab opens its single starting section; later open/closed choices are remembered.)*

### Status line (5, 6)

*(Superseded by the two-tray status contract in [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131`, `UX-132`, and `UX-021` (`OA-1`, `OA-2`), and by `O-1` for Reset UI's section state. Historical specification preserved below.)*

Left to right:

1. **Reset UI**, using `arrow.counterclockwise` or similar and the same text style as the toggles.
2. The Timeline, Media and Inspector toggles.
3. A flexible gap.
4. The status text, right-aligned, then any export progress.

Reset UI:
- Sets `workspace.layout = .defaults`.
- Clears both saved section sets in `LuttySettings` and records "all collapsed" (see Default state; revised to starting sections by `O-1`).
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
- Collapse All and Expand All on every tab. After Reset UI every tab shows its starting section (revised from all-collapsed per `O-1`), and Timeline and Media are shown.
- Status line: see [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) for the split preview tray and info area checks.
- Rail icons at the new size; the tutorial rail highlight.
- Native full screen: rail and inspector reach the top of the screen with no black band.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

**Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

### Why

The v0.10.0 tour (`A-shell`, `C-preview`, `K-language-menus`, `L-complex-state`) found that while Lutty's shell is visually steady, its navigation and layout grammar are hard to learn without memorisation:

1. **Flat, unlabelled rail:** Eleven icon-only rail buttons mix three scopes — editing this file (Media–Text), making/delivering (Record, Unify, Batch, Export), and app chrome (Settings, Help) — with a single `Divider()` sitting just below Export inside one scroll area (`shots/00-launch.png`, `shots/video-looks.png`). Several glyphs read as near-neighbours at 16 pt.
2. **Invisible sub-page switches and mixed idioms:** `Media | AI`, `Batch | Workflows`, and `Help | Updates` look like two-word titles (`shots/video-media.png`, `shots/video-batch.png`), while Settings shows `Keys | UI | Edit | Models | AI` that disagrees with its accessibility labels (`ax/video-settings.txt:61-65`).
3. **Fragmented layout vocabulary and noisy View menu:** Hiding/showing regions uses three overlapping vocabularies (`Expand Preview`, `Hide Inspector`, `Reset Layout` vs `Reset UI`, `Cycle Media Selector Size` + `Hide Media Selector` + submenu in `menus/main-menu-bar.txt`). Full Screen Preview exits via a tiny 30 × 28 icon (`ax/tray-full-screen-preview.txt`).
4. **Silent tray changes across tabs and media kinds:** Settings, Help, and Record › Capture mount the full clip timeline lanes beneath unrelated stages (`shots/video-settings.png`, `shots/video-help.png`, `shots/video-record.png`), and the still `Preview Styles` shelf appears on Media only (`shots/photo-media.png` vs `shots/photo-looks.png`).
5. **Faint Collapse All control:** The masthead's `22 × 16` direction chevron (`ax/video-media.txt:7`) is the smallest, faintest element in the header and relies on an unlabelled direction metaphor.
6. **Incomplete menu bar and rail-fighting tab shortcuts:** `Settings…` sits inside a non-standard `Lutty Tools` menu without `⌘,`, `Edit` has duplicate Undo/Redo pairs, `Go` and `Command Palette… ⌘K` appear in no menu, Help has only one item (`LuttyApp.swift:42-93`), and tab shortcuts (`⌘0` Audio, `⌘4` Text, `⌘5` Export, `⌘6` Batch, `⌘8`/`⌘9` both Workflows) fight the rail order (`Shortcuts.swift:452-463`).
7. **Owner layout additions and backlog gaps:** Settings and Help belong pinned to the bottom of the rail with no divider bar (`UX-133`), users need a left- or right-biased layout option (`UX-134`), the Inspector divider is not yet draggable (`UX-288`), and navigating to Settings while the Inspector is hidden currently leaves an empty page (`UX-289`).

### Patterns applied

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — per-surface tray starting state (`UX-020`), bottom-pinned App group (`UX-133`), and `Reset UI` reopening each tab's starting section (`O-1`).
- **UXP-4 Mode bar** ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — passive Full Screen Preview entry/hover label (`UX-019`).
- **UXP-6 Status contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — preview tray as layout toggle home (`UX-019`) and two trays following their columns across right/left bias (`UX-134`).
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — one layout vocabulary (`Inspector`), Settings section names, `Record Steps`, `Revert Edits`, and O-18 tooltips (`UX-017`, `UX-018`, `UX-019`, `UX-022`, `UX-023`).
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — disabled layout toggles and disabled menu items carry their reason (`UX-019`, `UX-023`).
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — complete macOS menu bar, `Go` menu, `⌘K`, single-key trailing labels, and rail-ordered tab shortcuts (`UX-023`, `UX-024`, `UX-134`).
- **UXP-11 Labels over glyphs** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — rail selected/hover captions (`UX-017`, `UX-133`), switchable header titles (`UX-018`), and labelled `Collapse All` / `Expand All` button (`UX-022`).

### Decisions applied (settled)

- **O-1 (First-visit disclosure — revises plan 57 §Default state and §Status line):** On a tab's first visit and after `Reset UI`, each tab opens its single starting section ([plan 65](65-ux-foundations-UI-NEXT.md) `UX-014`); returning visits remember the user's open/closed choices. `Collapse All` (`UX-022`) gives experts an all-collapsed tab in one click.
- **O-10 (Layout vocabulary and View-menu pruning):** The region is named **Inspector** everywhere. `Hide Inspector` / `Show Inspector` in the View menu and preview tray (when hidden), with the tray button tooltip `"Expand Preview — hides the inspector"`. Remove `Reset Layout`, `Cycle Media Selector Size`, and `Hide Media Selector` from the View menu; keep CLI `view layout-reset`.
- **O-12 (Spelling):** British spelling (`Colour`, `Normalise`, `Centre`, `Stabilisation`, `Licences`) in all menus, tooltips and labels.
- **O-18 (Tooltip style):** Title Case control names; sentence-case body (1–2 sentences: what it changes, then scope or reversibility).
- **O-19 (Workflows recording verb):** Menu and command title become **Record Steps** (retiring `Record Workflow`).
- **O-23 / OA-3 (Rail grouping without divider bars — revises plan 57 §Rail):** Remove the horizontal `Divider()` bar from `NavigationRail`. Pin **Settings** and **Help** to the bottom outside the scroll area (`UX-133`). Convey the Edit/Make grouping through the selected-tab label, the hover-overlay labels and `Edit` / `Make` captions, and at most a plain spacing gap between `Text` and `Record` (no line).
- **OA-2 (Show Inspector recovery):** When the inspector is hidden, `Show Inspector` joins `Timeline` and `Media` in the preview tray ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-132`).
- **OA-4 (Left- or right-biased layout):** Default is **Right**. Only the column order swaps; the rail always stays on the outer edge; the preview tray and info area follow their columns without mirroring their internal zone order.

### Earlier sections revised by this overhaul

| Earlier Plan 57 section | What changes | Revised by |
|---|---|---|
| §Owner requests 4 & §Design › Collapse All control | Replace the `22 × 16` direction chevron with a labelled `Collapse All` / `Expand All` button in the same trailing masthead slot. | `UX-022` |
| §Owner requests 5 & §Design › Default state | First visit and `Reset UI` open each tab's single starting section instead of collapsing every section on every tab. | `O-1` ([65](65-ux-foundations-UI-NEXT.md) `UX-014`), `UX-022` |
| §Owner requests 5–6 & §Design › Status line | Full-width single status line is superseded by the split preview tray and info area; `Reset UI` moves to the right of the preview tray (`Reset UI · Jobs · History · Revert Edits`). | `OA-1`, `OA-2` ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131`, `UX-132`, `UX-021`) |
| §Design › Rail (2) | Remove the horizontal `Divider()`, pin Settings and Help to the bottom outside the scroll area, add selected-tab label and hover-overlay labels/group captions, and handle left-bias traffic-light clearance. | `UX-133`, `UX-017` (`O-23`/`OA-3`), `UX-134` |

### Items

#### UX-017 — Group and label the rail
- **Sources:** `A-shell-01` (parts 1–2; part 3 already implemented in `ax/00-launch.txt:143`); `plan97-§4`. Evidence: `shots/00-launch.png`, `shots/video-looks.png`, `ax/00-launch.txt` (`lutty.rail.media` … `lutty.rail.help`).
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) · UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)).
- **Severity:** critical · **Effort:** M.
- **Experience:**
  - Keep the rail's width (`LuttyTheme.railWidth`), icons, and exact tab order (`Media`, `Styles`, `Picture`, `Audio`, `Text`, `Record`, `Unify`, `Batch`, `Export`, plus bottom-pinned `Settings` and `Help` per `UX-133`). Do not reorder: `Export` stays last in Make so muscle memory, tutorial targets and `UX-024`'s tab numbers hold.
  - Apply **O-23 / OA-3**: no hairline divider bars anywhere in the rail. The App group (`Settings`, `Help`) is conveyed by bottom pinning (`UX-133`). Between `Text` and `Record` (where the code comment already notes Record "leads the lower group"), use at most a plain spacing gap (e.g., 14–16 pt instead of the standard 6 pt spacing) — never a line or bar.
  - **Selected-tab label:** Always show the selected tab's short name as a compact caption under its icon inside the rail width.
  - **Hover overlay:** While the pointer is anywhere over the rail, show every tab's caption and the group captions **`Edit`** (above Media–Text) and **`Make`** (above Record–Export) — shown *only* in the hover overlay. The rail widens as an overlay floating above the adjacent Inspector edge (extending inward toward the preview in both right-bias and left-bias modes, `UX-134`), never resizing the Inspector or reflowing the preview. Retract when the pointer leaves; disable slide animation under `Reduce Motion`.
  - **Rail tooltips (O-18):** Title Case name on line 1 — naming header-switch destinations up front (`Media & AI`, `Batch & Workflows`, `Help & Updates`) — followed by 1–2 sentences stating job and scope (e.g., `"Batch & Workflows — Apply edits to the selected files and export them, or record and run saved workflows."`).
  - Leave space on each rail icon for the single edited dot driven by [plan 65](65-ux-foundations-UI-NEXT.md) `UX-004`.
- **Code anchors:** `Sources/LuttyApp/WorkspaceView.swift` (`NavigationRail`, lines 305–353), `Sources/LuttyApp/RailIcon.swift` (`RailIcon`, lines 7–31), `Sources/LuttyApp/Page.swift` (`detail`, `railDetail`, lines 82–112).
- **CLI, Automation and undo:** Navigation only — no undo, no Automation recording, no CLI `Page` name changes. Keep `lutty.rail.<automationName>` identifiers, shortcuts, and palette destinations unchanged. Re-check `tutorialRailTarget` spotlights against both resting (selected caption) and hover-widened rail bounds.
- **Acceptance checks:**
  - Resting rail shows the selected tab's caption beneath its icon and zero horizontal divider lines.
  - Hovering anywhere on the rail overlays all 11 tab names plus `Edit` and `Make` group captions without shifting Inspector width by even 1 pt; `Reduce Motion` suppresses animation.
  - `Batch`, `Media`, and `Help` rail tooltips state both destinations on line 1 and state file/selection scope clearly.
  - First rail icon's `y` stays identical across every tab at short, medium and tall window heights.

#### UX-018 — Make the header switches look switchable; one sub-page idiom
- **Sources:** `A-shell-03`. Evidence: `shots/video-media.png`, `shots/video-batch.png`, `shots/video-help.png`, `shots/video-settings.png`, `ax/video-media.txt:5-6`, `ax/video-settings.txt:61-65`.
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) · UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)).
- **Severity:** major · **Effort:** S.
- **Experience:**
  - Keep the masthead words (`Media | AI`, `Batch | Workflows`, `Help | Updates`), their positions, and display typography, and make the switch unmistakably pressable using existing theme tokens:
    - Inactive word gains the `LuttySegments` hover/press surface pill (`LuttyTheme.optionSurface`) on pointer hover/press.
    - Active word gains a persistent underline in the selected-rail accent (`LuttyTheme.accent`), not only under `Differentiate Without Color`.
  - Make `LuttyWordSwitcher` the **only** sub-page idiom inside the Inspector. Align Settings' switcher visible labels to match their accessibility names and [plan 65](65-ux-foundations-UI-NEXT.md) `UX-001` / [plan 96](96-settings-and-configuration-pass-UI-NEXT.md) `UX-120`: **`Interface · Editing · On-Device Models · AI Generation · Shortcuts`** (retiring `"Keys | UI | Edit | Models | AI"` as visible labels; wrap/scroll cleanly at 340 pt or use compact full words that never collide `"AI"` between Media and Settings).
  - Document the two non-sub-page exceptions: `Record`'s `Capture | Composite | Stream` (switches the stage, not the inspector) and `Media`'s `Browse | Cull` (a mode switcher, UXP-4 / [plan 67](67-media-library-and-culling-UI-NEXT.md) `UX-092`).
  - Do not promote `AI`, `Workflows`, or `Updates` to rail tabs. Ensure every header word is keyboard-focusable with `.isSelected` on the active word, listed in the `Go` menu (`UX-023`), and reachable via shortcut (`UX-024`).
- **Code anchors:** `Sources/LuttyApp/TabArtwork.swift` (`LuttyPaneMasthead.sectionTitle`, `LuttyWordSwitcher`, `LuttySwitcherWord`, lines 82–108, 179–242), `Sources/LuttyApp/LuttySettingsPanel.swift` (`SettingsSection`, lines 7–47), `Sources/LuttyApp/Page.swift` (`sectionPages`, `sectionTitle`, `accessibilityTitle`, lines 37–61).
- **CLI, Automation and undo:** Navigation only. Keep `lutty.section.generation`, `lutty.section.automation`, `lutty.section.updates`, `lutty.settings.section.*`, CLI page names, and tutorial targets unchanged. Old Settings words (`Keys`, `UI`, `Edit`, `Models`) remain permanent palette and Settings-search synonyms ([plan 93](93-command-palette-UI-NEXT.md), [plan 96](96-settings-and-configuration-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - On `Media | AI`, `Batch | Workflows`, and `Help | Updates`, the active word has a persistent accent underline and hovering the inactive word shows the pill surface.
  - Settings visible switcher labels match their VoiceOver accessibility labels and glossary names at 340 pt and 378 pt without clipping.
  - Keyboard Tab focus reaches each header word and activates it with Space/Return.

#### UX-019 — One layout vocabulary, with the status line as its home
- **Sources:** `A-shell-06`, `C-preview-09`, `A-shell-07`. Evidence: `menus/main-menu-bar.txt`, `ax/video-unify.txt:58`, `ax/tray-expand-preview.txt`, `ax/tray-full-screen-preview.txt`, `shots/tray-expand-preview.png`, `shots/tray-full-screen-preview.png`.
- **Pattern:** UXP-6 Status contract ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) · UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) · UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) · UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)).
- **Severity:** major · **Effort:** M.
- **Experience:**
  - Apply **O-10**: name the side panel **Inspector** everywhere.
  - **Preview tray left zone (adapted per OA-2 / [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131`, `UX-132`):** `Timeline` and `Media` toggles sit on the left of the preview tray on every tab, in that fixed order. When the Inspector is hidden (via Expand Preview, View menu, or `⌥⌘I`), **`Show Inspector`** appears right beside `Timeline` and `Media` in the preview tray so all three regions are recoverable from one place. Where a region cannot show, its toggle stays visible and disabled with a clear reason (e.g., `"No timeline for photos"`, or [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md)'s `"Not used while setting up Capture"`).
  - **Tray Expand Preview & Full Screen buttons:** Order by degree left-to-right (`Expand Preview`, then `Full Screen Preview`), separated from edit controls by the transport group gap. `Expand Preview` keeps its icon and `lutty.stage.expandPreview` id, updates its tooltip to `"Expand Preview — hides the inspector"` (and when active, shows an unmistakable pressed/active fill).
  - **Full Screen Preview exit & passive label:** The exit button reads **`Exit Full Screen`** (labelled text button, not icon-only). On entering Full Screen Preview, and whenever the pointer moves, show the passive mode-bar label **`Full Screen Preview — Esc to return`** for ~2.5 s (UXP-4 passive variant; never renders into export or Save Frame).
  - **View menu pruning (O-10):** Keep `Hide Inspector` / `Show Inspector` (`⌥⌘I`), `Hide Timeline` / `Show Timeline` (`⌥⌘L`), the checkmarked `Media Selector ▸ Hidden / Strip / Rows / Grid` submenu, `Expand Preview` and `Full Screen Preview` under their tray names with shortcuts, `Inspector on Left` / `Inspector on Right` (`UX-134`), `Collapse All Sections` (`UX-022`), and `Reset UI`. **Remove** `Reset Layout`, `Cycle Media Selector Size`, and `Hide Media Selector` from the View menu. Keep old phrases (`Reset Layout`, `Hide Media Selector`, `Expand Preview`) as command-palette synonyms.
  - **Settings › Interface › Layout:** Mirror the exact same toggles (`Inspector`, `Timeline`, `Media Selector` size, plus `Side` from `UX-134`) in the same order and wording.
- **Code anchors:** `Sources/LuttyApp/WorkspaceView.swift` (`Workspace.statusToggles`, lines 399–458), `Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControls.expandButton`, `LayoutCommands`, lines 234–247, 397–422), `Sources/LuttyApp/MediaSelector.swift` (`MediaSelectorCommands`, line 1076), `Sources/LuttyApp/LuttyApp.swift` (lines 62–75), `Sources/LuttyApp/LuttySettingsPanel.swift` (Layout section).
- **CLI, Automation and undo:** Layout remains a non-undoable app preference outside Automation. CLI `view layout`, `view layout-reset` (documented as layout-only), and `ui action` ids stay unchanged. Re-point any tutorials referencing the pruned View menu items or Expand Preview wording.
- **Acceptance checks:**
  - View menu contains no `Reset Layout`, `Cycle Media Selector Size`, or `Hide Media Selector`; `Hide/Show Inspector`, `Hide/Show Timeline`, `Media Selector ▸`, `Expand Preview`, `Full Screen Preview`, and `Reset UI` all appear with shortcuts.
  - Hiding the Inspector causes `Show Inspector` to appear in the preview tray beside `Timeline` and `Media`, and gives the tray Expand button a visible active fill.
  - Full Screen Preview displays a labelled `Exit Full Screen` button and the passive `"Full Screen Preview — Esc to return"` pill for ~2.5 s on entry and pointer movement.
  - On a still photo, `Timeline` is disabled with tooltip `"No timeline for photos"`.

#### UX-020 — Give the tray a per-surface starting state
- **Sources:** `A-shell-05` (Record coordinated with [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) `UX-115`); `plan33-media-toggle`. Evidence: `shots/video-settings.png`, `shots/video-help.png`, `shots/video-record.png`, `shots/photo-media.png`, `shots/photo-looks.png`, `ax/photo-media.txt`, `ax/photo-looks.txt`.
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)).
- **Severity:** major · **Effort:** M.
- **Experience:**
  - Keep one shared tray anchored under the preview column (including in left-bias mode, `UX-134`), and make each band honest per surface:
    - **Settings and Help (destination tabs):** Clip timeline lanes start **hidden** on these surfaces so Split, Delete, Freeze, and Ripple never sit beneath Settings or Help by default. This is a *per-surface starting state* only: if the user explicitly clicks the `Timeline` toggle, their explicit choice stays global and sticky and never silently overwrites `LayoutPreferences.lanes` on mere tab switches. The transport row stays visible so the current file can still play.
    - **Record:** Follows [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) §3A / `UX-115` (`Capture` and `Stream` use `.none` with `Timeline` disabled `"Not used while setting up Capture"`; `Composite` hosts its lanes; `Review` hosts single-take transport). Do not design a competing Record rule here.
    - **Unify:** Keeps its selector-only tray, displaying the `"0 in the reel"` / `"N in the reel"` count ([plan 68](68-unify-tab-UI-NEXT.md) `UX-041`).
    - **Preview Styles shelf for stills (`PhotoStyleCarousel`):** Change `WorkspaceSurface.hasPhotoStyleShelf(page:)` from Media-only to a consistent rule: shown for a still in Single preview on **Media and Styles**, and hidden on all other tabs, with tooltip `"Try styles on this photo. Shown on Media and Styles."` (Revisit once [plan 34](34-brush-layers-adjustments-UI-NEXT.md) `UX-051` renders Style Library tiles with the user's own frame.)
    - **Band tooltips (UXP-8):** Describe each band by what it does:
      - Timeline toggle: `"Timeline — cuts, speed and moments of the current file."`
      - Media toggle: `"Media Selector — choose the current file; filters apply on every tab."` (and on Unify: `"Click to add to the reel; click again to remove."`).
- **Code anchors:** `Sources/LuttyCore/WorkspaceSurface.swift` (`hasPhotoStyleShelf`, `transport(video:)`, lines 49–60), `Sources/LuttyCore/PreviewLayout.swift` (`PreviewLayout.Regions`, lines 330–415), `Sources/LuttyApp/WorkspaceView.swift` (`WorkspaceColumnHost`, `statusToggles`, lines 247–298, 399–458).
- **CLI, Automation and undo:** Layout preference only (not undoable, not recorded by Automation). `lutty-cli view layout` must report the **effective** `lanes` visibility for the active surface without mutating the stored global `LayoutPreferences.lanes` when visiting Settings or Help. Regression-check continuous clip playback identity across tab switches.
- **Acceptance checks:**
  - Switching from Media (with video + lanes shown) to Settings or Help hides clip lanes while preserving playback; switching back to Styles restores clip lanes untouched.
  - Explicitly toggling `Timeline` on while on Settings applies cleanly and updates `view layout` effective lanes.
  - With a still selected in Single preview, `PhotoStyleCarousel` appears on both Media and Styles and stays hidden on Picture, Audio, Text, Export, Batch, Settings, and Help.

#### UX-022 — Collapse All as a labelled button
- **Sources:** `A-shell-11` (part 1; other parts live in [plan 65](65-ux-foundations-UI-NEXT.md) `UX-008` and [plan 34](34-brush-layers-adjustments-UI-NEXT.md) `UX-049`). Evidence: `ax/video-media.txt:7` (`lutty.inspector.allSections` 22 × 16 chevron).
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) · UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)).
- **Severity:** minor · **Effort:** S.
- **Experience:**
  - Keep `LuttyPaneMasthead`, its artwork, and its horizontal rule position.
  - Replace the faint `22 × 16` chevron (`LuttySectionsChevron`) with a compact labelled text button in the same trailing rule slot using secondary text style (opaque inspector-background pill behind the text so the horizontal rule breaks cleanly around it):
    - Reads **`Collapse All`** when any section on the tab (or current Settings page) is open.
    - Reads **`Expand All`** when every section on the tab (or current Settings page) is closed.
  - Keep Plan 57's exact section-scope behaviour, including leaving held-open sections open: tutorial/palette `revealed:` targets, Record `Permissions` while any permission needs allowing, and any section whose tool is currently in a live mode (UXP-4).
  - Tooltip (O-18, reflecting `O-1`): `"Collapse All Sections — Close every section on this tab. Reset UI reopens the starting section."` / `"Expand All Sections — Open every section on this tab."`
  - Expose `"Collapse All Sections"` / `"Expand All Sections"` in the View menu (`UX-023`) and command palette.
- **Code anchors:** `Sources/LuttyApp/TabArtwork.swift` (`LuttySectionsChevron`, lines 115–141), `Sources/LuttyApp/WorkspacePane.swift` (`WorkspaceInspectorHost.mastheadRule`, lines 100–108), `Sources/LuttyApp/WorkspaceResetUI.swift` (`setAllSections`, lines 26–31).
- **CLI, Automation and undo:** View/section preference only (outside edit history and Automation). Keep `lutty.inspector.allSections` accessibility identifier stable.
- **Acceptance checks:**
  - Every tab shows a readable `Collapse All` or `Expand All` text button at the trailing end of the masthead rule with no clipping at 300–520 pt inspector widths.
  - Clicking `Collapse All` collapses every non-held section and flips the label to `Expand All`; clicking `Expand All` expands every section and flips back.
  - Settings acts only on the active Settings sub-page.

#### UX-023 — Complete the menu bar: app menu, Go menu, ⌘K, Help, View mirrors, Pick/Reject/Crop/Zoom
- **Sources:** `A-shell-10`, `K-language-menus-09`, `J-settings-help-14` (Settings placement), `J-settings-help-08` (Help menu), `H-record-unify-14` (part 4), `F-picture-02` (menu items), `B-media-03` (Pick/Reject); `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`; `plan97-§4`. Evidence: `menus/main-menu-bar.txt`, `Sources/LuttyApp/LuttyApp.swift:41-94`, `Sources/LuttyApp/WorkspaceComposite.swift:206`.
- **Pattern:** UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) · UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) · UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)).
- **Severity:** major · **Effort:** M.
- **Experience:**
  - Make the macOS menu bar the complete index of existing handlers (no new features, no duplicate paths):
    1. **Lutty (app menu):** `About Lutty`, `Settings… ⌘,`, divider, `Model Licences…`, `Empty Preview Cache`, `Empty Analysis Cache` (and `Reveal Profiling Log` when profiling is active).
    2. **Dissolve `"Lutty Tools"`.** Move `Quick Export` to **File** and name its payload (e.g., `"Quick Export: Feed 4:5"`, UXP-15). Add `Start Recording ⌘↩` / `Stop Recording ⌘↩` to **File** (enabled by `canToggleRecording`). Rename `Record Workflow` to **`Record Steps`** (`O-19`). Move `Copy Debug Info` to **Help**. Retain a small **Tools** menu after View only if Workflows commands still require a home.
    3. **Edit menu:** One single **Undo / Redo** pair titled dynamically with the next action and target across all stacks (`edit`, `reel`, `composite`, `recordCapture`), e.g. `"Undo Paint · Ethereal Brush"` (UXP-7 / [plan 65](65-ux-foundations-UI-NEXT.md) `UX-009`), followed by `Edit History…`. When a text field has focus, the same items route to and name text undo (`"Undo Typing"`). Delete the duplicate fixed-title `"Undo Edit"` / `"Redo Edit"` items (`CompositeAwareHistoryMenuCommands`).
    4. **Go menu:** Opens with **`Command Palette… ⌘K`**, divider, then all **14 destinations** (11 rail tabs plus `AI Generation`, `Workflows`, and `Updates`) with their `UX-024` shortcuts, generated directly from the `Page` registry so it can never drift from the rail or palette.
    5. **Media menu:** `Pick`, `Reject`, `Clear Mark`, `Cull Mode ⌥C`, divider, `Edit Crop`, `Zoom to Fit`, `Actual Size`, divider, `Save Frame…`, `Copy Frame`, `Enhance`, divider, `Revert Edits`. Render unmodified single-key shortcuts (`P`, `X`, `U`, `C`, `1`, `2`, `E`) as trailing label text rather than `.keyboardShortcut` so they never hijack `ShortcutRouter` or text fields.
    6. **View menu:** As defined in `UX-019`, plus `Inspector on Left` / `Inspector on Right` (`UX-134`) and `Collapse All Sections` / `Expand All Sections` (`UX-022`).
    7. **Help menu:** Replace the single `"Lutty Tutorials"` override with **`Lutty Help ⌘?`** (restoring macOS native Help-menu search), `Tutorials`, `What's New`, `Keyboard Shortcuts…` (opens `Settings › Shortcuts`), `Command Palette… ⌘K`, divider, `Copy Debug Info`.
    8. **Disabled reasons (UXP-9):** Every disabled menu item carries the shared disabled-reason string (same predicate as the command palette) in `.help(...)`.
  - **Capture tool prerequisite:** Fix `Scripts/ui-capture/LuttyUICapture.m` to call `[NSApp.mainMenu update]` before dumping menus (line 220) and preserve `⇧`/`⌥`/`⌃` modifier masks (line 65) so menu captures show real enablement and accurate glyphs.
- **Code anchors:** `Sources/LuttyApp/LuttyApp.swift` (`.commands`, lines 41–94), `Sources/LuttyApp/WorkspaceComposite.swift` (`CompositeAwareHistoryMenuCommands`, line 206), `Sources/LuttyApp/PreviewOverlays.swift` (`LayoutCommands`, lines 397–422), `Sources/LuttyApp/MediaSelector.swift` (`MediaSelectorCommands`, line 1076), `Sources/LuttyApp/Page.swift`, `Scripts/ui-capture/LuttyUICapture.m` (lines 65, 220).
- **CLI, Automation and undo:** Every menu item calls the exact existing action handler used by buttons, the palette, and `ui action`, so Automation recording, undo semantics, and CLI commands are unchanged. Named Undo requires exposing concise undo labels on all four history stacks (`edit`, `reel`, `composite`, `recordCapture`).
- **Acceptance checks:**
  - `Lutty Tools` is gone; `Settings… ⌘,` is in the `Lutty` app menu; `Go` lists `Command Palette… ⌘K` and all 14 pages; `Edit` has exactly one Undo/Redo pair; `Help` exposes macOS Help search plus Tutorials, What's New, Keyboard Shortcuts…, and Command Palette….
  - Typing inside a text field keeps `⌘Z` / Edit ▸ Undo Typing working without triggering grade undo.
  - Re-capturing `menus/main-menu-bar.txt` after the `LuttyUICapture.m` fix shows live File enablement and distinct `⌘Z`/`⇧⌘Z` modifiers.

#### UX-024 — Tab shortcuts follow the rail; assign the important unassigned commands
- **Sources:** `K-language-menus-10` (parts 2–3; scope display and `"Current binding"` tooltips live in [plan 96](96-settings-and-configuration-pass-UI-NEXT.md) `UX-123`); `OPEN_ISSUES#5-decisions-needed-for-the-feature-plans`, `OPEN_ISSUES#post-v070-place-names-and-capture-adapter`, `plan54-risks`, `plan00-shortcuts`. Evidence: `Sources/LuttyCore/Shortcuts.swift:449-464, 526`.
- **Pattern:** UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)).
- **Severity:** major · **Effort:** M.
- **Experience:**
  - **Realign tab shortcuts to rail order** in one versioned factory-profile migration:
    - `⌘1` Media · `⌘2` Styles · `⌘3` Picture · `⌘4` Audio · `⌘5` Text · `⌘6` Record · `⌘7` Unify · `⌘8` Batch · `⌘9` Export.
    - `⌘,` Settings · `⌘?` Help.
    - Header sub-pages add `⌥` to their parent rail tab: `⌥⌘1` AI Generation, `⌥⌘8` Workflows, `⌥⌘?` (or `⌥⇧⌘?` if macOS reserves `⌥⌘?`) Updates.
    - Delete the duplicate `⌘9` `"Go to Workflows (Alternate)"` default (`ShortcutAction.workflowsTab` kept only as a legacy decode alias so saved profiles never fail to load).
    - Keep `⇧⌘R` (Record), `⇧⌘U` (Unify), and non-colliding old numbers as hidden compatibility aliases for one release.
  - **Migration safety:** Never overwrite user-remapped shortcut profiles. Tag the factory profile with a scheme version so Settings › Shortcuts Reset states the scheme, and include an old → new table in release notes. Update tutorials, Help, and `README.md` key references in the same change.
  - **Assign high-value unassigned defaults** (verified conflict-free by `ShortcutScope.canOverlap`):
    - Required: **Revert Edits** (`resetEdits`), **Save Frame**, **Copy Frame**, **Show History** (`showHistory`), **Select Shown**, **Clear Selection**.
    - Candidates (assign if clean under `ShortcutScope.canOverlap`): **Shot Speed** (open popover), **Add Text**.
    - Every new default appears automatically in the `Go` / `Media` / `Edit` menus (`UX-023`), its control tooltip, and `Settings › Shortcuts`.
  - Note: Plan 93's claim that `⌘K` is unbound is stale — `.commandPalette` already defaults to `⌘K` (`Shortcuts.swift:526`).
- **Code anchors:** `Sources/LuttyCore/Shortcuts.swift` (`ShortcutAction.defaults`, `ShortcutProfile`, `ShortcutScope.canOverlap`, lines 447–540), `Sources/LuttyCore/Interaction/ShortcutContext.swift` (`shortcutPages`), `Sources/LuttyApp/Page.swift` (`shortcut`, lines 137–155).
- **CLI, Automation and undo:** Shortcut bindings are app preferences outside edit history and Automation. `ShortcutAction` case names and CLI `ui action` names are unchanged. Update tutorials and CLI tests that assert specific tab shortcut chords.
- **Acceptance checks:**
  - `⌘1` through `⌘9` walk straight down the rail from `Media` to `Export` in order; `⌘,` opens Settings; `⌘?` opens Help; `⌥⌘1` and `⌥⌘8` open AI Generation and Workflows.
  - Unit tests pass `ShortcutScope.canOverlap` with zero unintended collisions across all 151+ actions, and verify legacy user profiles load untouched while fresh profiles receive the new scheme.
  - Revert Edits, Save Frame, Copy Frame, Show History, Select Shown, and Clear Selection all have non-empty defaults shown in menus and tooltips.

#### UX-133 — Rail: Settings and Help pinned to the bottom, with no divider bar
- **Sources:** Owner addition (requirement 2); `A-shell-01` (grouping), `A-shell-03` (app scope); `plan57-request-2`. Evidence: `shots/video-looks.png`, `Sources/LuttyApp/WorkspaceView.swift:310-325`.
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) · UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)).
- **Severity:** minor · **Effort:** S.
- **Experience:**
  - Remove `Divider().padding(.horizontal, 5)` from `NavigationRail` (`WorkspaceView.swift:318`). No horizontal divider bar appears anywhere in the rail (`O-23 / OA-3`).
  - Split `NavigationRail` into two vertical stacks inside the rail container:
    1. **Top-anchored `ScrollView`:** holds the nine Edit & Make tabs (`Media`, `Styles`, `Picture`, `Audio`, `Text`, plus optional plain spacing gap, then `Record`, `Unify`, `Batch`, `Export`). Keeps Plan 57's invariant that the first tab icon's `y` never moves across tabs or heights.
    2. **Bottom-pinned App group (outside the `ScrollView`):** holds **`Settings`** and **`Help`** pinned to the rail's bottom edge so they stay reachable at a fixed position even when a short window (`820 × 570`) scrolls the upper nine tabs.
  - Combines with `UX-017`: selected tab shows its caption; rail hover widens as an overlay showing all 11 labels plus `Edit` and `Make` group captions (and `App` stays self-evident by bottom placement).
  - Tab order, `lutty.rail.*` identifiers, and `UX-024` shortcuts are unchanged.
- **Code anchors:** `Sources/LuttyApp/WorkspaceView.swift` (`NavigationRail`, lines 305–353), `Sources/LuttyApp/RailIcon.swift`.
- **CLI, Automation and undo:** Navigation only (no undo, no Automation, no CLI page changes). Re-check `tutorialRailTarget` and `TutorialAutoScroll` for `.settings` and `.help` because they now live outside the rail `ScrollView` and should never trigger scroll-into-view.
- **Acceptance checks:**
  - At `820 × 570`, `1120 × 740`, and `1710 × 1073`, no horizontal divider renders in the rail; `Settings` and `Help` remain pinned at the bottom edge while the upper 9 tabs scroll independently when height is tight.
  - Tutorial spotlight targeting `Settings` or `Help` frames the bottom-pinned icons accurately.

#### UX-134 — Left- or right-biased layout (an Interface setting)
- **Sources:** Owner addition (requirement 3); `A-shell-06` (one layout home); `plan56-layout-preferences`; `ui-foundation-proposal` slices C/D/E; `plan96-section-structure`. Evidence: `Sources/LuttyApp/WorkspaceView.swift:42-51`, `Sources/LuttyApp/WorkspacePane.swift:122-150`.
- **Pattern:** UXP-6 Status contract ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) · UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)).
- **Severity:** minor · **Effort:** M–L.
- **Experience:**
  - Add **`Settings › Interface › Layout › Side: Right (default) | Left`** (registry key `appearance.layout.side`, coordinated with [plan 96](96-settings-and-configuration-pass-UI-NEXT.md)), mirrored in **View ▸ `Inspector on Left` / `Inspector on Right`** and the command palette (`"Move inspector to left"` / `"Move inspector to right"`).
  - **What swaps (OA-4 settled):** Only the **column order** swaps, and the **rail always stays on the outer window edge**:
    - **Right-biased (default):** `[ Preview + Tray ] | [ Inspector ] | [ Rail ]`
    - **Left-biased:** `[ Rail ] | [ Inspector ] | [ Preview + Tray ]`
  - **What does NOT mirror:**
    - Internal reading order inside every region stays left-to-right: inspector rows, slider labels, masthead layout, transport row, timeline lane headers on the leading edge, media selector order, and selector paging/grid handle positions relative to the preview column.
    - The **preview tray** ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131`) and **info area** (`UX-132`) follow their owning columns and keep their internal left/middle/right zone order (`Timeline · Media` stays on the leading edge of the preview tray, adjacent to the info area in left-bias).
  - **Popovers, tooltips and menus:** Open away from the near outer window edge and **toward the preview**:
    - Rail tooltips flip `.left` (right-bias) ↔ `.right` (left-bias); rail hover-overlay expands inward over the Inspector edge in both modes.
    - Inspector-anchored popovers (`Add layer`, `Filter`, `Match`, `Audio`, `Enhancement`, context menus) flip their preferred arrow edge toward the preview column.
  - **Title bar & traffic-light clearance (left-bias):** In left-bias mode (windowed, non-fullscreen), inset the rail's top padding so the rail's first icon clears the macOS traffic-light window buttons while the rail background and 1 pt divider still extend cleanly under the title-bar area using the existing `workspaceChromeBleed` pattern. In native full screen, the top chrome bleed reaches the top edge as in right-bias.
  - **Region-host driven frames:** Tutorials (`TutorialCoach`), palette highlights (`PaletteHighlight`), `WorkspaceTray` positioning, and `Scripts/ui-capture` crops read frames from the region hosts (`WorkspaceColumnHost`, `WorkspaceInspectorHost`, `NavigationRail`) rather than assuming `x == 0` for preview or right-side for inspector.
  - **Expand Preview, Full Screen Preview, and Multi:** Work identically in both sides; when the Inspector hides in left-bias, the preview column expands left up to the rail divider and the info area folds into the preview tray (`UX-132`).

  **Layout and two-tray alignment in both biases:**

  ```text
  RIGHT-BIASED (default)
  ┌──────────────────────────────────────────────────────┬───────────────────────┬────┐
  │ [● ● ●]                                              │ Lutty*                │ ▣  │
  │                                                      │ Styles                │ ✦  │
  │                    Preview Stage                     ├──────── Collapse All ─┤ ◫  │
  │                                                      │ ▸ Style Library       │ ∿  │
  │                                                      │ ▸ Adjustments         │ T  │
  ├──────────────────────────────────────────────────────┤ ▸ Style Layers        │    │
  │ Transport · Timeline Lanes · Media Selector          │ ▸ Source & Recipes    │ ◉  │
  │                                                      │                       │ ▤  │
  │                                                      │                       │ ❐  │
  │                                                      │                       │ ↥  │
  │                                                      │                       │    │
  │                                                      │                       │ ⚙  │
  │                                                      │                       │ ?  │
  ├──────────────────────────────────────────────────────┼───────────────────────┴────┤
  │ [👁 Timeline  👁 Media]  [↶ ↷ Applied Teal…]  [Reset UI · Jobs · History · Revert] │ Lavender ● · 3 sel · Teal & Amber · v0.10 │
  └──────────────────────────────────────────────────────┴────────────────────────────┘
  ◄─────────────────── Preview Tray ────────────────────►◄──────── Info Area ─────────►

  LEFT-BIASED (Settings › Interface › Layout › Side: Left)
  ┌────┬───────────────────────┬──────────────────────────────────────────────────────┐
  │● ● ●   (traffic-light gap) │                                                      │
  │ ▣  │ Lutty*                │                                                      │
  │ ✦  │ Styles                │                    Preview Stage                     │
  │ ◫  ├──────── Collapse All ─┤                                                      │
  │ ∿  │ ▸ Style Library       │                                                      │
  │ T  │ ▸ Adjustments         │                                                      │
  │    │ ▸ Style Layers        ├──────────────────────────────────────────────────────┤
  │ ◉  │ ▸ Source & Recipes    │ Transport · Timeline Lanes · Media Selector          │
  │ ▤  │                       │                                                      │
  │ ❐  │                       │                                                      │
  │ ↥  │                       │                                                      │
  │    │                       │                                                      │
  │ ⚙  │                       │                                                      │
  │ ?  │                       │                                                      │
  ├────┴───────────────────────┼──────────────────────────────────────────────────────┤
  │ Lavender ● · 3 sel · Teal & Amber · v0.10 │ [👁 Timeline  👁 Media]  [↶ ↷ Applied Teal…]  [Reset UI · Jobs · History · Revert] │
  └────────────────────────────┴──────────────────────────────────────────────────────┘
  ◄──────── Info Area ─────────►◄─────────────────── Preview Tray ────────────────────►
  ```

- **Code anchors:** `Sources/LuttyCore/LayoutPreferences.swift` (`LayoutSide: String, Codable, CaseIterable, Sendable` `.right` / `.left`, `LayoutPreferences.side`), `Sources/LuttyCore/PreviewLayout.swift`, `Sources/LuttyCore/SettingsRegistry.swift` (`appearance.layout.side`), `Sources/LuttyApp/WorkspaceView.swift` (`WorkspaceView.body`, `workspaceContent`, `NavigationRail`, lines 38–173, 305–353), `Sources/LuttyApp/WorkspacePane.swift` (`LuttyWorkspaceSplit`, `WorkspaceInspectorHost`, lines 47–150), `Sources/LuttyCLI/Workspace.swift` (`view layout`).
- **CLI, Automation and undo:** App preference outside edit history and Automation, persisted through `SettingsRegistry` / `LayoutPreferenceAdapter`.
  - CLI: `lutty-cli settings get appearance.layout.side` and `lutty-cli settings set appearance.layout.side left|right`.
  - `lutty-cli view layout` reports `side: "right" | "left"`.
  - `lutty-cli ui screenshot` and `captureLayout` honour and carry `side` for deterministic captures.
  - Extend `media_preview_layout` and `custom_layout` CLI scenarios with a `side: left` case.
- **Acceptance checks:**
  - Switching `Side` between `Right` and `Left` immediately swaps column order while preserving playback, playhead, scroll position, selection, and open sections.
  - In `Left` mode, the rail sits on the outer left edge, its first icon clears the window traffic lights cleanly, rail tooltips open to the right, and inspector popovers open toward the preview.
  - Both trays stay aligned to the exact preview/inspector boundary in both modes and when resizing the Inspector (`UX-288`).
  - `settings set appearance.layout.side left` updates `view layout` (`side: left`) and is reflected by `ui screenshot`.

#### UX-288 — A resizable Inspector
- **Sources:** `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56` ("An inspector width the user can drag is not implemented"); `Plans/56-one-preview-area-and-custom-layout.md:172`. Evidence: `Sources/LuttyApp/WorkspaceView.swift:44` (`LuttyTheme.inspectorWidth(windowWidth:)`).
- **Pattern:** None (layout preference; follows `UX-019` and `UX-134`).
- **Severity:** minor · **Effort:** M.
- **Experience:**
  - Make the 1 pt divider between the preview column and the Inspector draggable across **`300–520 pt`** (the range Plan 56 proposed), using an invisible ~6 pt hit strip centred on the divider.
  - **Detents & reset:** Snap with a light detent at the two design/test widths (**`340 pt`** and **`378 pt`**). Double-clicking the divider returns to **automatic width** (today's `LuttyTheme.inspectorWidth(windowWidth:)`).
  - **Hover affordance:** Show the horizontal resize cursor (`NSCursor.resizeLeftRight`) and tooltip `"Drag to resize the Inspector · double-click for automatic width"`.
  - **Persistence & small windows:** Store custom width as `inspectorWidth: Double?` (`nil` = automatic) inside `LayoutPreferences`, written through the single `changeLayout` adapter. `Reset UI` resets it to `nil` (automatic). Below the minimum window width where custom width would squeeze the preview below its floor, automatic sizing takes over temporarily while keeping the user's stored preference for when the window widens again.
  - **Panel reflow:** Panels stay designed for 340 pt; widening adds slider travel and label room, and grids that already adapt (e.g., export preset tiles) reflow cleanly.
  - **Left-bias compatibility:** Drag direction mirrors naturally when `side == .left` (dragging right widens the Inspector, dragging left narrows it), and the split boundary between preview tray and info area tracks the dragged width live.
  - No new View menu item; double-click and `Reset UI` are the ways back.
- **Code anchors:** `Sources/LuttyCore/LayoutPreferences.swift` (`inspectorWidth: Double?`), `Sources/LuttyCore/PreviewLayout.swift`, `Sources/LuttyApp/WorkspacePane.swift` (`WorkspaceInspectorHost`, `LuttyWorkspaceSplit`, lines 47–150), `Sources/LuttyApp/WorkspaceView.swift` (line 44), `Sources/LuttyApp/LuttySettings.swift` (`LuttyTheme.inspectorWidth`, line 773), `Sources/LuttyCLI/Workspace.swift` (`view layout`).
- **CLI, Automation and undo:** Layout preference outside edit history and Automation. `view layout` reports `inspectorWidth` (`null` = automatic) and `view layout --inspector-width <N|auto>` sets it through `LayoutPreferences`. Automation captures and `ui screenshot` ignore stored user `inspectorWidth` and use automatic width unless explicitly passed via capture layout, keeping visual diffs deterministic.
- **Acceptance checks:**
  - Dragging the divider resizes the Inspector smoothly between 300 and 520 pt with detents at 340 and 378 pt; the split boundary between the preview tray and info area moves in lockstep.
  - Double-clicking the divider or pressing `Reset UI` restores automatic width.
  - Shrinking the window below minimum width falls back to automatic sizing without erasing the stored width.

#### UX-289 — Going to Settings never shows an empty page
- **Sources:** `OPEN_ISSUES#ui-foundation-review` (Slice E owner question: "Go to Settings with the inspector hidden still shows an empty Settings page… Should Go to Settings show the inspector?"). Evidence: `Plans/ui-foundation-proposal-NEXT.md`, `Sources/LuttyCore/Interaction/WorkspaceNavigationReducer.swift`.
- **Pattern:** None (navigation rule; coordinates with `UX-019`).
- **Severity:** minor · **Effort:** S.
- **Experience:**
  - Classify tabs into two kinds inside `WorkspaceNavigationReducer`:
    - **Preview tabs** (Media, Styles, Picture, Audio, Text, Export, Record, Batch, Unify, AI Generation, Workflows, Help, Updates): preserve the user's hidden-Inspector choice on Go to, as the UI foundation proposal specifies.
    - **Inspector-only tabs** (currently `Settings`): automatically reveal the Inspector on arrival (via rail click, `⌘,`, Go menu, or command palette `"Go to Settings"`) and restore the user's previous hidden-Inspector state when navigating away to a Preview tab.
  - If the user explicitly hides the Inspector *while already on Settings* (`⌥⌘I` or View ▸ Hide Inspector), show one centred interactive line on the canvas instead of a blank void: **`Settings is shown in the Inspector — Show Inspector (⌥⌘I)`** (the line is a clickable button wired to show the Inspector).
- **Code anchors:** `Sources/LuttyCore/Interaction/WorkspaceNavigationReducer.swift` (`WorkspaceNavigationState`, `WorkspaceNavigationReducer.reduce`, lines 128–257), `Sources/LuttyCore/WorkspaceSurface.swift`, `Sources/LuttyApp/WorkspaceView.swift`.
- **CLI, Automation and undo:** View/navigation state only; nothing undoable or recorded by Automation. `ui action palette` and `view page settings` report the temporary reveal in the existing `inspector` field of `view layout`.
- **Acceptance checks:**
  - Hide the Inspector on Media (`⌥⌘I`), press `⌘,` → Settings opens with the Inspector visible; press `⌘1` → returns to Media with the Inspector hidden again.
  - Hide the Inspector while on Settings → canvas shows the clickable `"Settings is shown in the Inspector — Show Inspector (⌥⌘I)"` recovery button; clicking it reveals Settings immediately.
  - Core unit tests in `WorkspaceNavigationReducerTests` verify round-trip reveal/restore and explicit hide-on-Settings behaviour.

### Stages and dependencies

**Dependencies:** Requires [plan 65](65-ux-foundations-UI-NEXT.md) stages 1 (glossary/copy/tooltips), 2 (status contract), and 7 (menu/icon contract). Lands in Level 1 alongside [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) — specifically, Slice F2 (`UX-134` left/right bias and `UX-133` rail pinning) lands alongside Plan 65 stage 2 because it owns the region hosts that Plan 58's split trays and every tab's popovers anchor to. Coordinates the `appearance.layout.side` registry row with [plan 96](96-settings-and-configuration-pass-UI-NEXT.md).

Ordered quick wins first, then structural layout work:

1. **Slice F1 — Quick wins (S effort):** `UX-133` (rail: bottom-pinned Settings & Help, no divider), `UX-018` (switchable header titles + Settings section labels), `UX-022` (labelled `Collapse All` / `Expand All` button), `UX-289` (Settings inspector auto-reveal & empty-state recovery button).
2. **Slice F2 — Left/right bias & resizable Inspector (M–L effort, lands with Plan 65.2 & Plan 58):** `UX-134` (`appearance.layout.side` in `LayoutPreferences`, `WorkspaceView`, `LuttyWorkspaceSplit`, popover edge flipping, traffic-light clearance, CLI `settings`/`view layout`) and `UX-288` (draggable Inspector divider 300–520 pt with 340/378 pt detents).
3. **Slice F3 — Rail labels & layout/tray coherence (M effort):** `UX-017` (selected-tab rail caption + hover-overlay labels and `Edit`/`Make` captions), `UX-019` (unified `Inspector` vocabulary, pruned View menu, Full Screen exit label & passive pill), `UX-020` (per-surface starting lanes on Settings/Help and Media+Styles still style shelf).
4. **Slice F4 — Menu bar & rail-aligned shortcuts (M effort):** `LuttyUICapture.m` menu dump fix, `UX-023` (complete menu bar: app menu, dissolved Lutty Tools, single Undo/Redo, Go menu with `⌘K` and 14 destinations, Media menu, Help menu), and `UX-024` (rail-aligned `⌘1`–`⌘9` migration + newly assigned defaults).

### Invariants

- **No look-and-feel redesign:** Keep Lutty's dark canvas, inspector/rail surfaces (`LuttyTheme.canvas`, `.inspector`, `.rail`, `.divider`, `.accent`), masthead artwork, and typography unchanged.
- **Preview and export render the same pixels:** Layout side, resizable Inspector width, rail hover overlays, and per-surface starting tray states never alter rendered image/video pixels or crop/transform geometry.
- **No chrome in exports:** Passive mode-bar labels (`"Full Screen Preview — Esc to return"`), hover overlays, resize handles, and tutorial highlights never render into `Save Frame` or export.
- **Preference isolation:** Layout side, Inspector width, section open/closed state, and shortcuts remain outside edit history and Automation recording.

### Verification

#### Headless & CLI tests
- `LayoutPreferencesTests` & `PreviewLayoutTests`: `side` (`right` / `left`), `inspectorWidth` (`nil`, clamped `300...520`, fallback below min window width), per-surface effective `lanes` on Settings/Help without mutating saved `lanes`, `hasPhotoStyleShelf` on Media and Styles.
- `WorkspaceNavigationReducerTests`: `UX-289` Settings reveal/restore round trip and explicit hide on Settings.
- `ShortcutTests`: `UX-024` rail-aligned `⌘1`–`⌘9`, `⌘,`, `⌘?`, `⌥⌘1`/`⌥⌘8`, zero unintended collisions via `ShortcutScope.canOverlap`, legacy user profile preservation.
- `Scripts/test_cli.py`: `media_preview_layout` and `custom_layout` scenarios covering `settings set appearance.layout.side left`, `view layout` reporting `side`, `inspectorWidth`, effective `lanes`, and `ui action reset-ui`.
- `Scripts/test_section_inventory.py`: updated for `O-1` starting sections and `UX-022`.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (`tour-0.10.0`) and after on:
- `00-launch`, `video-media`, `video-looks`, `video-batch`, `video-settings`, `video-help`, `photo-media`, `photo-looks` (rail bottom pinning, no divider, selected caption, header switch underlines, `Collapse All` label, Settings/Help lanes starting hidden, still style shelf on both Media and Styles);
- `menus/main-menu-bar.txt` after the `LuttyUICapture.m` fix (app menu `Settings… ⌘,`, no `Lutty Tools`, single Undo/Redo, `Go` menu with `⌘K`, pruned `View` menu, `Media` menu, `Help` menu);
- `tray-expand-preview`, `tray-full-screen-preview` (`Exit Full Screen` label, passive Esc pill, `Show Inspector` in preview tray);
- New states (from TRIAGE §8.3): short/narrow windows (`820 × 570`, `960 pt` wide) verifying rail scroll with pinned Settings/Help; `side: left` captures (`video-looks-left`, `video-settings-left`, `tray-expand-preview-left`); resizable Inspector at `300 pt`, `378 pt`, and `520 pt`; Settings with Inspector hidden showing the recovery line; hover states (rail overlay, header-switch inactive pill) where capturable.

#### Live GUI checklist (including TRIAGE §8.4 hands-on checks for [57])
- **Rail & pinning (`UX-017`, `UX-133`, Plan 57/58 checks):** First icon's `y` is identical on every tab (including AI Generation, Workflows, Help, Settings) at three window heights (`570`, `740`, `1073`); no horizontal divider bar; Settings and Help stay pinned at the bottom when the upper 9 tabs scroll; selected tab shows its label; hovering the rail widens it as an overlay showing all 11 labels plus `Edit` and `Make` without resizing the Inspector (and without animation under Reduce Motion); rail height stays constant while jobs run and history grows; tutorial spotlight lands cleanly on the reduced icons and on bottom-pinned Settings/Help.
- **Left/right bias (`UX-134`):** Toggle `Settings › Interface › Layout › Side` and `View ▸ Inspector on Left/Right` live; rail stays on the outer edge; in Left mode the rail's first icon clears the window traffic lights; rail tooltips and inspector popovers open toward the preview; playback, scroll, selection, and open sections survive the flip; native full screen bleeds backgrounds and dividers to the top edge with no black band in both biases.
- **Resizable Inspector (`UX-288`):** Drag divider 300–520 pt in both Right and Left modes; feel 340 and 378 pt detents; double-click returns to automatic width; narrow window falls back to automatic without losing stored width; preview tray / info area split moves in lockstep.
- **Header switches & masthead (`UX-018`, `UX-022`):** 60 pt masthead proportions and art in Near Black and Graphite; `Media | AI`, `Batch | Workflows`, `Help | Updates` show persistent active underline and hover pill on inactive word; Settings shows full glossary names cleanly at 340 pt; `Collapse All` / `Expand All` labelled button works on every tab and Settings sub-page, respects held-open sections, and Workflows Collapse All does not instantiate Generation.
- **Layout vocabulary, Full Screen & Settings reveal (`UX-019`, `UX-289`):** View menu matches pruned O-10 set; Settings › Interface › Layout rows update live; Full Screen Preview shows labelled `Exit Full Screen` and passive `"Full Screen Preview — Esc to return"` pill on entry and mouse move; `Reset UI` restores layout and opens each tab's starting section (`O-1`); Go to Settings with Inspector hidden reveals it and restores hidden state on leaving; hiding Inspector on Settings shows the clickable recovery line.
- **Menu bar & shortcuts (`UX-023`, `UX-024`, Plan 00 check):** Walk Lutty, File, Edit, Go, Media, View, Help menus; verify `Empty Analysis Cache` on a running app; verify single Undo/Redo naming across edit/reel/composite/record and text-field typing; verify `⌘1`–`⌘9` follow rail order, `⌘,` opens Settings, `⌘?` opens Help Search, `⌘K` opens Command Palette, and new defaults (Revert Edits, Save Frame, Copy Frame, Show History, Select Shown, Clear Selection) fire without colliding.
- **Shared tray, selector & tab continuity (Plan 33, 56, 57, ui-foundation checks):** Switch across all 13/14 tabs keeping selector scroll, focus, and playback; picture centres with Timeline and Media hidden (clip and still) and sits on the controls row when either is shown; tray toggle during playback and after a scrub via Media / Choose Media… / Show Media survives tab round trips; AI Generation and Workflows never replace the preview area; Grid edge drag respects 120 pt preview floor with matching keyboard/VoiceOver percentages and persistence after relaunch; `⌘F` works in every selector size and with Inspector hidden; palette jumps with Inspector hidden reveal it and land within 2.5 s from native full screen, cancelling cleanly on `⌥⌘I` or full-screen entry and leaving layout untouched during Automation captures.
