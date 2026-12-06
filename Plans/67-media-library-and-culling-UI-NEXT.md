# Media Library, Selection and Culling

> **Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

Carries the Media tab, shared Media Selector, AI Generation sub-page, selection/filter clarity, and Batch Culling UI overhaul, taking the open UI slices of [plan 51](51-batch-culling-NEXT.md), [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md), [plan 54](54-moments-NEXT.md) and [plan 56](56-one-preview-area-and-custom-layout.md), and revising [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) §2 (O-15) and [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md) defaults (O-16).

---

## Why

Lutty's underlying media architecture is strong — one shared selection, one shared library filter, undoable Pick/Reject marks persisted in SQLite, capture-date grouping, version stacks, automatic Moments and zero-download Vision culling ([plan 55](55-selection-batch-and-workflows.md), [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md), [plan 51](51-batch-culling-NEXT.md), [plan 54](54-moments-NEXT.md)) — but the `tour-0.10.0` captures (`B-media`, `L-complex-state`) show that newcomers and regulars struggle to discover or trust it:

1. **Importing is hidden and the catalogue is buried last.** `Media` opens with six collapsed disclosures (`shots/video-media.png`, `shots/photo-media.png`), `Open Folder` and `Add Media Files` are icon-only inside `Library` next to unrelated `Full Screen` and `Quick Export` icons (`crops/video-media--expanded-p1--inspector.png`), and the `media.folder` catalogue grid sits at the very bottom below `Info`, `Moments` and `Examples`. Because bundled examples always load, an empty library never explains how to open a shoot.
2. **Current, Selected, Picked and Edited collide visually.** In the default Strip (`crops/tray-three-selected--tray.png`), current and selected files share blue outlines and ticks with no `Current` tag, no selection count and no edited marker (`crops/complex-video-media--tray.png`), while the inspector catalogue (`MediaTile`) uses a different encoding. In Cull, "Select 2 Picks for Batch" can silently shrink a larger selection without explanation (`crops/complex-cull--expanded-p1--inspector.png`).
3. **"One filter" looks like three filters with three Clears.** Advanced metadata filters live only on the Media tab (`crops/video-media--expanded-p1--inspector.png`) while silently narrowing Styles, Batch and Export; the tray filter popover (`shots/tray-filter-popover.png`) cannot show them, yet its Clear removes them unseen, and `MediaFilterControls` has a separate metadata-only Clear.
4. **Cull is hard to find, hard to operate with a mouse, and hard to trust.** `Browse | Cull` is an unlabelled icon switch (`shots/video-media-cull.png`), entering Cull leaves the Cull section collapsed, Cull filter pills AND silently on top of Search & Filter's Mark picker, Pick/Reject have no visible buttons anywhere on screen, bare 0–10 scores are unexplained, and bulk actions fire without a dry-run count while disabled actions give no reason.
5. **Defaults and scaling lag real shoots.** `Name` / `None` defaults bury Plan 53's capture-date organisation, video-only filters silently swallow stills, Strip lacks scale cues, Rows renders ~50 pt tiles with illegible names (`crops/tray-selector-rows--tray.png`), and burst stacks silently vanish outside Grid. Meanwhile, `Media | AI` opens six collapsed sections with no visible output destination or cost/account status (`shots/video-media-ai-generate-media.png`), and thumbnail context menus change shape across tray, catalogue and Cull.

---

## Patterns applied

This plan implements the shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md) without inventing local variants:

- [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) — stateful starting section (`media.folder` when a folder is open, Cull on entering Cull, Task + Prompt on entering AI), task-ordered sections, capture-date defaults, selector scaling hint.
- [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) — pinned `Open Folder…` and `Add Files…` above disclosures on Media; account/cost blocking link on AI Generation.
- [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied) — configuration header summaries (folder count, selection count, bundled examples, AI account/budget), edited dot on tray and inspector tiles, edited duration on tiles and Info.
- [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) — Cull is a visible library state (not a pointer-owning canvas mode, so no canvas mode bar; reflected in the info area).
- [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) — four distinct per-file state channels, one filter and one `Clear Filters` on every tab, explicit `x of y shown` denominators, point-of-use scope labels.
- [UXP-6 Status contract](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract) — live Identity, Scope (`3 selected · 12 of 240 shown · Filtered ✕`) and Cull progress (`Cull · 12 of 240 reviewed`) render in the **info area** under the inspector ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132); undoable mark and bulk-cull confirmations appear in the **preview tray's** last-command read-out (UX-131).
- [UXP-7 Reset and undo grammar](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar) — `Clear Filters` replaces `Reset Search & Filter`; bulk Cull actions confirm with Undo rather than modal prompts.
- [UXP-8 Glossary and copy style](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style) — en-GB spelling; `Score` (retiring `Interest` and `Quality`), `Pick / Reject / Unmarked`, `Clear Mark`, `Mark filter`, `Issue filter`, `Group by`, `Burst Grouping`, `Has Moments`, `Clear Suggested Moments`.
- [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable) — disabled reasons on Pick/Reject while loading marks, bulk Cull actions at zero, ungrouped burst menu items, analysis-dependent sorts/filters, and single-line still replacement for Moments.
- [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract) — one canonical thumbnail context menu across tray, catalogue, Grid and Cull with visible shortcuts (`Pick  P`, `Reject  X`, `Clear Mark  U`).
- [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs) — titled `Open Folder…` / `Add Files…` and titled `Browse` / `Cull` segments.
- [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) — visible Pick/Reject/Clear Mark buttons matching `P`/`X`/`U`, visible `Open in Picture` matching double-click, synchronised Compare Best zoom/pan.

---

## Decisions applied

All relevant owner decisions from TRIAGE §7 are settled and applied here:

- **O-1 (First-visit disclosure, revises [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md)):** One starting section opens by state on first visit and after `Reset UI` (`media.folder` when a user folder is open; `media.cull` when entering Cull; `Task` and `Prompt` when entering AI); subsequent user expand/collapse choices are remembered.
- **O-9 / UXP-11 (Labels over glyphs):** Controls that act on files or switch modes carry permanent text labels.
- **O-12 (en-GB spelling):** British spelling throughout (`Catalogue`, `Organise`, `Analyse`, `Analysed`, `Synchronised`, `Colour`, `Centre`, `Labelled`).
- **O-15 (Browse | Cull labels, revises [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) §2):** Restore text labels **Browse** and **Cull** alongside the existing Lutty icons in `CullModeSwitch`.
- **O-16 (Default sort and grouping, revises [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md)):** Newly opened folders with capture dates default to **Sort: Captured** and **Group by: Day** (or burst stacks when in Cull), falling back to **Name** / **None** when undated. UI default only; CLI `--sort` defaults do not change silently.
- **O-18 (Tooltip style):** Title Case control names, 1–2 sentence body naming effect and scope/reversibility, no `"Expands/Collapses this section."`.
- **O-21 (Reset arrows at default):** Keep every stateful header `↺` visible and dimmed at default with `"Nothing to reset"`.
- **OA-2 (Two-tray status contract):** Scope, filtered badge and Cull review progress live in the **info area** under the inspector ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132), not only on the selector edge, so they remain visible when the Media tray is hidden.
- **UX-037 Rows choice (settled preference from TRIAGE):** Retire `Rows` and keep **Strip** and **Grid** (fewer sizes, both legible; saved `rows` migrates to `strip` on load, CLI `rows` stays an alias for one release). If the owner later elects to keep `Rows`, apply the fallback spec in UX-037 (minimum tile width ~110 pt, title below image as in Strip).

---

## Items

### UX-034 — Media opens on import and the catalogue

- **Sources:** `B-media-01`, `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header)
- **Severity:** critical · **Effort:** M
- **Experience change:**
  1. Pin a UXP-2 primary action header directly under the `Browse | Cull` switch, above all disclosures: two titled buttons, **Open Folder…** and **Add Files…** (`LuttyIconButton … showsTitle: true`), using existing `openFolder` (`⌘O`) and `importMedia` shortcuts. For this primary verb pair only, this overrides Plan 57's rule that action rows sit inside a first disclosure.
  2. Keep **Recent Folders**, **Import from Photos**, **Include Subfolders**, **Enhance on Open**, **Analyse on Open** and **Check Missing Media** inside the `Library` disclosure. Remove **Full Screen** (`PreviewFullscreenButton`) and **Quick Export** from the Library toolbar row (`MediaPanel.swift:88-92`), as both live in the transport / File menu / Export header.
  3. Reorder Media inspector sections to: `Browse | Cull` → Primary action header (`Open Folder…` / `Add Files…`) → `[Cull]` (when in Cull) → `Library` → `Search & Filter` → **Folder Catalogue (`media.folder`)** → `Selection` → `Info` → `Moments` → `Examples` (and `Missing Media` raised to top with a problem badge whenever missing files exist).
  4. **Stateful starting section (O-1):** When a user folder is open, `media.folder` is Media's starting section (expanded by default), showing the folder name and live count in its header `detail:` (e.g. `Japan Trip · 240`, or `12 of 240` when filtered). `Library` header carries the library count summary moved out of the status line (UX-132, e.g. `240 files · 2 imported styles` or `6 examples`). `Search & Filter` starts collapsed on first launch.
  5. **Empty library state:** When no user folder is open, render a calm empty-state card in the catalogue slot: *"No folder open — Open Folder… or drag files here. Examples are below."* instead of presenting bundled examples as the user's library.
  6. **Examples disclosure:** Give the `Examples` header `detail: "6 bundled examples"`. Default `Offer Examples in Unify and Search` (`showExamples`) to `false` once a user folder has been opened, keeping it `true` for clean first-run tutorials.
- **Code anchors:**
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaPanel.body`, lines 63–230: `Library` toolbar lines 73–93, `media.examples` lines 185–199, `media.folder` lines 215–230)
  - `Sources/LuttyApp/LuttySectionRegistry.swift` (starting section policy per tab/state)
  - `Sources/LuttyApp/TutorialGuide.swift` (re-point Library button tutorial spotlight targets)
- **CLI, Automation and undo:** Layout and default preferences only. `openFolder`, `importMedia`, `media` CLI commands, undo history and Automation are unchanged. `showExamples` remains a preference outside edit history.
- **Acceptance checks:**
  - Opening Media with no user folder shows titled `Open Folder…` and `Add Files…` immediately below `Browse | Cull`, no `Full Screen` or `Quick Export` in Library, and the empty-state prompt above `Examples · 6 bundled examples`.
  - Opening a user folder expands `media.folder` immediately below `Search & Filter`, displays `<Folder> · <count>` in its header when collapsed, and flips `showExamples` off automatically (unless already explicitly set by the user).
  - `Reset UI` restores Media to its state-chosen starting section. Tutorial targets for `Open Folder…` / `Add Files…` resolve cleanly.

---

### UX-035 — Distinct channels for current, selected, picked and edited

- **Sources:** `B-media-04`, `L-complex-state-12`, `plan97-§7`
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)
- **Severity:** critical · **Effort:** M
- **Experience change:**
  1. **Four separate visual channels on every tile surface** — Strip, Grid, inspector `MediaTile`, Batch and Unify — with no state relying on colour alone:
     - **Current:** the Grid's existing `Current` caption tag (`currentTag`) plus its focus outline, extended to Strip and inspector `MediaTile`. Drop the second competing border outline so each state owns one cue.
     - **Selected:** the `✓` badge plus a live count in Selection headers and the info area.
     - **Picked / Rejected:** the green flag / red `×` (plus reject dimming when Cull dimming applies).
     - **Edited:** the existing `isEdited` dot (`MediaPanel.swift:487`), extended to tray selector tiles and Multi tiles, exposed to VoiceOver as `"Edited"`.
  2. **Collapsed Selection headers:** Both `Media › Selection` and `Batch › Selection` always show their count in `detail:` (e.g. `3 of 6 shown`, or `0 of 6 shown`). The live scope read-out (`3 selected · 12 of 240 shown · Filtered ✕`) sits permanently in the **info area** ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132), and a compact selection count chip in the selector mirrors it while the selector is visible.
  3. **Point-of-use scope labels (Plan 55 rule):** Wherever an action uses `selectedTargets` (whole selection if current is in it, else current alone), the control or menu label spells out the actual target: *"Apply to 3 selected files"* vs *"Apply to current file only (not in selection)"*. Context menus use **Add to Selection** / **Remove from Selection** uniformly across tray and inspector.
  4. **Cull picks-vs-selection clarity:** In Cull, whenever `batchSelection` differs from the Picked set, display an inline note beside the hand-off button: *"3 selected (2 Picks + current file) — Select 2 Picks replaces the selection."*
  5. **Batch › Selection audit rows & empty state:** Inside `Batch › Selection`, list selected files as compact rows carrying each file's UXP-3 Edits summary string (e.g. `Lavender-Rec709 · 3 style layers · Crop 9:16`). When nothing is selected, show one-click **Select Current File** and (when picks exist) **Select N Picks** buttons instead of only leaving Apply disabled. (Coordinates with [plan 74](74-export-and-batch-UI-NEXT.md) UX-104.)
- **Code anchors:**
  - `Sources/LuttyApp/MediaSelector.swift` (`currentTag` at line 716, strip/grid cell rendering, status chip)
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaTile` at lines 397–510, `isEdited` dot at line 487, `media.selection` at lines 164–172)
  - `Sources/LuttyApp/CullInspectorControls.swift` (Select Picks hand-off copy)
  - `Sources/LuttyApp/BatchPanel.swift` (`selectionSection` at lines 78–116)
  - `Sources/LuttyApp/WorkspaceLoading.swift` (`isEdited` at line 311)
- **CLI, Automation and undo:** Presentation only. `LibrarySelection` semantics are unchanged; selection stays outside edit history and Automation. Existing VoiceOver values (`Current`, `Selected`, `Pick`/`Reject`) are preserved and extended with `Edited`.
- **Acceptance checks:**
  - With 3 files selected and a 4th (or 1 of the 3) current, `crops/tray-three-selected--tray.png` unambiguously distinguishes Current (`Current` tag + outline), Selected (`✓`), Picked (flag) and Edited (dot) in Strip, Grid and inspector catalogue, including under macOS Differentiate Without Colour.
  - Collapsed `Media › Selection` and `Batch › Selection` headers display `3 of 6 shown`.
  - In Cull with 3 selected and 2 Picks, the inline sentence explains that `Select 2 Picks` replaces the selection.

---

### UX-036 — One filter, one Clear, visible on every tab

- **Sources:** `B-media-05`, `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`, `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`, `OPEN_ISSUES#playback-storyboard-and-controls`, `plan97-§2-layout`
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-7 Reset and undo grammar](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Complete tray filter popover on every tab:** Extend `SelectorFilterPopover` (`MediaSelector.swift:1029`) with a collapsed **More filters** disclosure holding `MediaFilterControls` (Orientation, Length, Issue/Flag, Has Moments, Has Audio, HDR, Has Location) in the exact same order as `Media › Search & Filter`. Auto-expand **More filters** whenever any metadata filter inside it is active.
  2. **One Clear, one name, one scope:** Rename `Reset Search & Filter` (`MediaPanel.swift:147`) to **Clear Filters** everywhere, always calling `clearAllMediaFilters()` (`WorkspaceCull.swift:92`), which clears search text, kind, mark, all metadata filters and resets the Cull filter back to `All`. Delete the metadata-only `Clear` button inside `MediaFilterControls` (`MediaCatalogSection.swift:1062-1065`).
  3. **Always-visible Filtered chip:** Whenever any filter (including metadata or Cull pills) hides files, display Plan 55's compact chip inside Strip as well as Grid: `Filtered · 12 of 240 shown · Clear Filters`, and mirror `Filtered ✕` in the **info area** scope slot ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132).
  4. **Popover title & active picker styling:** Title the popover **`Filter Media  ⌘F`**. Apply Lutty's selected option surface (`optionSurface(selected: true)`) to every filter picker not at `Any` or `All` so active constraints pop out at a glance.
- **Code anchors:**
  - `Sources/LuttyApp/MediaSelector.swift` (`SelectorFilterFields` at line 996, `SelectorFilterPopover` at line 1029, Strip filter chip)
  - `Sources/LuttyApp/MediaCatalogSection.swift` (`MediaFilterControls` at lines 1041–1075, metadata-only Clear at lines 1062–1065)
  - `Sources/LuttyApp/MediaPanel.swift` (`media.filter` disclosure and `.resetAction` at lines 113–151)
  - `Sources/LuttyApp/WorkspaceCull.swift` (`clearAllMediaFilters` at line 92)
  - `Sources/LuttyApp/Workspace.swift` (`clearLibraryFilters` at line 496)
- **CLI, Automation and undo:** Filters are view state; no undo or Automation changes. CLI `media filter` and `media list` already expose all fields.
- **Acceptance checks:**
  - Setting `Orientation: Portrait` or `HDR` on Media and switching to Styles, Batch or Export displays `Filtered · X of Y shown · Clear Filters` in both the info area and the tray chip; opening the tray filter popover auto-expands `More filters` showing the active filter, and clicking `Clear Filters` clears every filter including Cull pills.
  - No metadata-only Clear button or `"Reset Search & Filter"` string remains anywhere in the UI.

---

### UX-037 — A selector that scales

- **Sources:** `B-media-06` (grab-pill visual excluded per TRIAGE §8.1), `OPEN_ISSUES#8-editor-workflow-and-layout-requested-during-the-v030-cycle`
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Large-folder hint in Strip:** When a folder with more than ~40 files is open while the selector is in `Strip`, show a one-time, dismissible inline hint in the selector bar: *"240 files — Grid shows more at once [Switch to Grid]"*. Never switch selector size automatically.
  2. **Retire `Rows` (or fix if retained):** Adopt TRIAGE's recommendation to retire `Rows` and keep **Strip** and **Grid** (eliminating illegible ~50 pt tiles where names truncate to `So…AW`). Map persisted `rows` preference cleanly to `strip` on load, remove `Rows` from the View menu's selector submenu ([plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md), UX-019), and keep `rows` as a CLI alias for one release. *(Fallback if the owner asks to keep `Rows`: enforce a minimum tile width of ~110 pt with the filename below the thumbnail as in Strip.)*
  3. **Grid resize interaction:** Keep the existing 7 pt top drag edge hit area (no visual grab-pill chrome change), show the vertical resize cursor on hover, and toggle between half and full allowed Grid height on double-click (preserving the 120 pt preview height floor).
  4. **End silent unstacking in Strip:** Render burst stacks in Strip using the existing `MediaStackTile` count pill (removing the `stacksEnabled: size == .grid ? nil : false` override in `MediaSelector.swift:62-66` so collapsed burst members never change visibility when toggling Strip ↔ Grid). If any view mode cannot display stacks, state *"5 stacks shown flat · Grid stacks bursts"* in the selector status chip instead of unstacking silently.
  5. **Scroll position cue & Reveal Current:** Show a subtle scroll indicator in Strip and make clicking the `Current` tag or selection chip scroll the current file into view (**Reveal Current**). Keep the `‹` / `›` chevrons changing the current file, with clear tooltips `"Previous File"` and `"Next File"` (per UX-003).
- **Code anchors:**
  - `Sources/LuttyApp/MediaSelector.swift` (lines 19–195: `stacksEnabled` override lines 62–66, chevrons line 191, drag edge, Strip/Grid cells)
  - `Sources/LuttyApp/MediaStackTile.swift` (`MediaStackTile` at line 34)
  - `Sources/LuttyCLI/` (`view selector` command alias for `rows`)
- **CLI, Automation and undo:** Selector size is a layout preference outside undo and Automation. `lutty-cli view selector strip|grid` preserves `rows` as an accepted alias mapped to `strip` for one release.
- **Acceptance checks:**
  - Opening a 200+ file folder in Strip shows the one-time `[Switch to Grid]` banner; dismissing or switching does not re-show it for that session.
  - Burst stacks show the same stack count pill and item count in Strip as in Grid (no silent count jump on toggling Strip ↔ Grid).
  - Clicking the selection/current chip scrolls an off-screen current file back into the Strip/Grid viewport.
  - Double-clicking the Grid top drag edge toggles half/full Grid height while honouring the 120 pt preview floor.

---

### UX-038 — AI Generation: a visible destination and result

- **Sources:** `B-media-09`, `OPEN_ISSUES#8-editor-workflow-and-layout-requested-during-the-v030-cycle`
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major · **Effort:** S
- **Experience change:**
  1. **Stateful starting sections (O-1):** Entering `Media | AI` expands **Task** and **Prompt** by default while **Image Model**, **Review**, **Account** and **Generation Jobs** stay collapsed with live UXP-3 summaries in their `detail:` slots.
  2. **Account & budget visibility up front:** Put account and cost status in the `Task` header `detail:` (e.g. `"OpenRouter: not connected"` or `"Budget £/$… left"` matching currency), with a blocking link that opens and highlights **Account** when disconnected or over budget (UXP-2, UXP-9).
  3. **Explicit destination before and after a run:** In `Review`, state exactly where outputs land — matching `GenerationWorkspace`'s real storage behaviour (`GenerationOutputs.swift:36`: *"Download saves it to this job’s folder on this Mac"* — verify exact behaviour and state *"Saves to this job’s folder and shows in Media"* or *"Saves to this job’s folder; click Show in Media to import"* truthfully). On every completed job, offer a **Show in Media** action alongside **Reveal in Finder**.
  4. **Rename section to avoid collision:** Rename `LuttyDisclosure("Jobs", ...)` (`GenerationPanel.swift:437`) to **Generation Jobs** so it cannot be confused with the preview tray's **Jobs** popover.
  5. **Equal header target:** Give the `AI` word in the `Media | AI` header switch a hit target as wide as `Media` (coordinating with [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-018). The transport's **AI Clean Up** button ([plan 66](66-transport-and-preview-UI-NEXT.md), UX-026) opens `Media | AI` in Clean Up task mode for the selected/current file, and its tooltip says so.
- **Code anchors:**
  - `Sources/LuttyApp/GenerationPanel.swift` (`GenerationPanel` at line 10, `Jobs` disclosure at line 437)
  - `Sources/LuttyApp/GenerationOutputs.swift` (`GenerationStagePreview` at lines 13–60)
  - `Sources/LuttyApp/LuttySectionRegistry.swift` (starting sections for AI sub-page)
- **CLI, Automation and undo:** Display, disclosure defaults and navigation only. Generation cost review, job execution, undo and CLI generation commands are unchanged.
- **Acceptance checks:**
  - Switching to `Media | AI` opens `Task` and `Prompt` automatically, displays account/budget state in `Task`'s header, and names the Jobs section `Generation Jobs`.
  - `Review` states the exact output folder destination before submission, and a completed job exposes `Show in Media`.
  - `AI` header switch hit area matches `Media`'s width.

---

### UX-039 — One canonical thumbnail menu

- **Sources:** `B-media-10` (parts 1–3; edited dot in UX-035), `K-language-menus-07` (parts 1–2), `plan97-§4`
- **Pattern:** [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Single shared thumbnail menu generator:** Build one canonical context menu used identically across tray Strip, tray Grid, inspector catalogue (`MediaTile`), Batch tiles and Cull tiles, in a fixed group order:
     - **Preview:** `Show in Preview`, `Open in Picture`, `Quick Look Original  ⌘Y`, `Open in Record › Composite`
     - **Selection:** `Add to Selection` / `Remove from Selection`
     - **Mark:** `Pick  P`, `Reject  X`, `Clear Mark  U` (and in Cull, `Pick Best in Group` and `Reject Others in Group` always present)
     - **Edits:** `Copy Edits  ⇧⌘C`, `Paste Edits  ⇧⌘V`, `Paste Special…  ⌥⇧⌘V`, `Same as Previous  ⌘D`, `Use as Match Reference`, `Match Current File to This`
     - **Make:** `Make Reel from Selection`
  2. **Stable shape with disabled reasons (UXP-9):** Unavailable items stay in place, disabled with their reason in the label (since macOS menus cannot show subtitles on disabled rows): `"Show in Preview (already shown)"`, `"Open in Record › Composite (not for RAW)"` / `"(video only)"`, `"Paste Edits (nothing copied)"`, `"Make Reel from Selection (select 2 or more files)"`, `"Pick Best in Group (not in a burst group)"`.
  3. **Signpost double-click:** Keep double-click on `MediaTile` jumping to `Picture` (`MediaPanel.swift:503`), add the matching `Open in Picture` menu item, and document double-click in the tile tooltip.
  4. **Visible clipboard home:** Add visible **Copy Edits** and **Paste Edits** buttons to `Media › Selection` so the most-used edit-clipboard actions are not menu-only.
  5. **Distinct stack pills:** Give burst stacks and Plan 53 version stacks visually distinct pills — burst: `⧉ 5 · ★ Best`; version: `Versions 2` (with `Trim` / `Duplicate` pill on members) — never the same bare count badge for both.
  *(Note: The same canonical-menu rule applies to Record parts in [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) and timeline objects in [plan 62](62-visual-nle-timeline-UI-NEXT.md), UX-088.)*
- **Code anchors:**
  - `Sources/LuttyApp/MediaSelector.swift` (tray context menu, lines 900–960)
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaTile` context menu and double-click at line 503, `selectionControls`)
  - `Sources/LuttyApp/WorkflowActions.swift` (`MediaMarkMenu` lines 156–170, `CullGroupMenu` lines 175–195)
  - `Sources/LuttyApp/MediaVersionsUI.swift` (`MediaVersionsMenu` line 40, `MediaVersionsBar` line 87)
  - `Sources/LuttyApp/EditClipboard.swift` (`editPasteTargets(clicked:)` at line 179)
  - `Sources/LuttyApp/MediaStackTile.swift` (`MediaStackTile` at line 34)
- **CLI, Automation and undo:** Menu items invoke existing undoable actions (`editPasteTargets(clicked:)`, mark transactions, copy/paste). Command identifiers and CLI parity are unchanged; marks stay excluded from Automation (Plan 51).
- **Acceptance checks:**
  - Right-clicking the same file in tray Strip, tray Grid, inspector catalogue and Cull produces the same group order and labels, with unavailable actions disabled + reason rather than silently omitted.
  - `Media › Selection` displays working `Copy Edits` and `Paste Edits` buttons.
  - Burst stack pills (`⧉ N · ★ Best`) and version stack pills (`Versions N`) are visually distinct side by side.

---

### UX-040 — Info and Moments sections earn their place

- **Sources:** `B-media-11`
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** minor · **Effort:** S
- **Experience change:**
  1. **Media › Moments:** Focus the section on the current clip's results list (poster, timestamp, reasons, and Keep / Dismiss per Plan 54), headed by one **Find Moments** button for the current clip. Move `Find in Folder` into that button's menu with explicit UXP-5 scoped items: **Find Moments in N Selected Videos** and **Find Moments in M Shown Videos** (zero-count items disabled with reason). Rename clearing action to **Clear Suggested Moments** (UX-001).
  2. **Stills replacement (UXP-9):** When the current file is a still, replace the Moments controls inside `Media › Moments` with one calm line: `"Moments apply to video clips"`.
  3. **Info order:** Lead `Media › Info` with what identifies the shot — **Capture date** (with UTC offset and place name when known), **Filename** and **Folder**, **Camera**, **Dimensions** and **Duration** (splitting Source vs Edited rows per UX-004, e.g. `8.0 s → 10.0 s`) — demoting `File Created` and technical codec rows below. Matches UX-095.
  4. **Section placement:** Both `Info` and `Moments` sit below the folder catalogue (UX-034) so they never push user files below the fold. The transport's Moments menu ([plan 66](66-transport-and-preview-UI-NEXT.md), UX-033) remains the quick route.
- **Code anchors:**
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaInfoSection` line 174, `MomentsInspectorSection` line 176)
  - `Sources/LuttyApp/MediaCatalogSection.swift` (`MediaInfoSection` implementation)
  - `Sources/LuttyApp/MomentsInspectorSection.swift` (or Moments view file in `Sources/LuttyApp/`)
- **CLI, Automation and undo:** Moments Keep / Dismiss stay undoable (timeline scope) and recorded by Automation. CLI `media moments` is unchanged.
- **Acceptance checks:**
  - On a video clip, `Media › Moments` shows one `Find Moments` button whose menu lists live counts for Selected Videos and Shown Videos, and `Clear Suggested Moments` uses the glossary term.
  - On a still, `Media › Moments` shows only `"Moments apply to video clips"`.
  - `Media › Info` leads with Capture date (when stored), Filename, Folder, Camera and Dimensions, with Source → Edited rows for edited clips.

---

### UX-092 — A labelled Browse | Cull, where Cull replaces the filter

- **Sources:** `B-media-02`, `plan58-§2`
- **Pattern:** [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs) · [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)
- **Severity:** critical · **Effort:** S
- **Experience change:**
  1. **Text labels on `Browse | Cull` (O-15, revises [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) §2):** Switch `CullModeSwitch` (`CullInspectorControls.swift:5-23`) from the icon-only `LuttySegments` initialiser to the titled `LuttySegments` variant (`EditorControls.swift:363-372`), displaying **Browse** and **Cull** alongside their existing Lutty icons (`square.grid.2x2` / `checkmark.rectangle.stack`). Keep `"lutty.media.mode"`, `⌥C` (`.toggleCullMode`) and the `// section-inventory: header` contract.
  2. **Cull is a visible state:** Entering Cull automatically expands `media.cull` once (UXP-1 Level 1). The **info area's** idle identity reads `"Cull · 12 of 240 reviewed"` (UXP-6, UX-132). Because Cull does not hijack canvas pointer gestures, it does not display a canvas mode bar.
  3. **One mark filter at a time:** While Cull is active, hide Search & Filter's `Mark` picker and display one disabled line in its place: *"Marks are filtered by the Cull pills above."* Keep the single underlying mark-filter state so there is no hidden AND-ing between Cull pills and Browse's Mark filter.
  4. **End the three-way `"Group"` collision (UX-001):** Rename Search & Filter's `Group` picker to **Group by**; rename Cull's sensitivity row `Grouping` (`CullInspectorControls.swift:35`) to **Burst Grouping**; keep the **Group Bursts** toggle unchanged.
  5. **Explain empty filter results:** Replace the bare `"No matching items."` in `MediaFilterEmptyStatus` (`MediaCatalogSection.swift:1077`) with the active filter recipe and a one-click reset: e.g. *"0 shown · Cull: Picks · Orientation: Portrait — [Clear Filters]"*, calling `clearAllMediaFilters()`.
- **Code anchors:**
  - `Sources/LuttyApp/CullInspectorControls.swift` (`CullModeSwitch` lines 5–23, `CullInspectorControls` line 28, `Grouping` label line 35)
  - `Sources/LuttyApp/EditorControls.swift` (titled `LuttySegments` initialiser lines 363–372)
  - `Sources/LuttyApp/MediaPanel.swift` (`media.cull` lines 66–72, `Group` and `Mark` pickers lines 129–146)
  - `Sources/LuttyApp/MediaCatalogSection.swift` (`MediaFilterEmptyStatus` line 1077)
  - `Sources/LuttyApp/CullController.swift` (`tiles(for:)`)
- **CLI, Automation and undo:** Filters are view state; no undo or Automation changes. CLI `media cull list --filter` and `media list --mark` remain unchanged. Section inventory (`Scripts/test_section_inventory.py`), `ui action cull-mode` and tutorial target `cull:enter` must continue to resolve.
- **Acceptance checks:**
  - `CullModeSwitch` visibly renders both icon and text (`Browse` | `Cull`) in the 340–378 pt inspector without clipping.
  - Clicking `Cull` (or pressing `⌥C`) expands `media.cull` once, updates the info area to `Cull · X of Y reviewed`, and replaces Search & Filter's `Mark` picker with the explanatory line.
  - An impossible filter combination shows the active filter chips/names and a working `Clear Filters` button that restores all items.

---

### UX-093 — Visible Pick and Reject controls

- **Sources:** `B-media-03`
- **Pattern:** [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) · [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)
- **Severity:** critical · **Effort:** S
- **Experience change:**
  1. **Top marking row in Cull:** Place a three-button marking row at the top of `CullInspectorControls` using glossary terms with the shortcut keys in the labels: **Reject (X)** · **Clear Mark (U)** · **Pick (P)**. Highlight the active mark as selected. Each button calls `markCurrent` / `markMedia` so marks stay undoable and respect `Auto-Advance`. While `!workspace.libraryMarksLoaded`, disable all three with the reason `"Loading marks…"` (UXP-9).
  2. **HUD fallback when inspector/section is collapsed:** When `media.cull` is collapsed or the inspector is hidden (Expand Preview / Full Screen), show the same three clickable chips (**Reject (X)** · **Clear Mark (U)** · **Pick (P)**) in `CullOverlayView`'s viewer HUD beside the score chip, matching the existing `Compare Best` chip style.
  3. **Keys in context menus (UXP-10):** In `MediaMarkMenu` (`WorkflowActions.swift:156-170`), label items **`Pick  P`**, **`Reject  X`**, and **`Clear Mark  U`** (retiring `"Unmarked"` as an action label, UX-001) in both Browse and Cull. Show `P`, `X`, `U` as label text rather than `NSMenu` key equivalents so unmodified single-key routing via `ShortcutRouter` is not disrupted.
  4. **Browse remains uncluttered:** In Browse, marking stays in the context menu, menu bar (UX-023) and keyboard (`P`/`X`/`U`).
- **Code anchors:**
  - `Sources/LuttyApp/CullInspectorControls.swift` (`CullInspectorControls`, top row above lines 152–191)
  - `Sources/LuttyApp/CullOverlayView.swift` (`CullOverlayView` HUD, lines 8–120)
  - `Sources/LuttyApp/WorkflowActions.swift` (`markCurrent` line 29, `MediaMarkMenu` lines 156–170)
  - `Sources/LuttyApp/WorkspaceMarks.swift` (`markMedia` line 67, `applyMarkChanges` line 78)
- **CLI, Automation and undo:** Uses the existing undoable `WorkspaceMarks.applyMarkChanges` transaction (recorded in Edit History with `⌘Z` / `⇧⌘Z` and preview tray read-out). Marks stay excluded from Automation by design (Plan 51). CLI `media mark` is unchanged.
- **Acceptance checks:**
  - In Cull, clicking `Pick (P)`, `Reject (X)` or `Clear Mark (U)` marks the current file, respects `Auto-Advance`, updates the selected state, and undoes cleanly with `⌘Z`.
  - Collapsing `media.cull` or hiding the inspector surfaces clickable `Reject (X)` / `Clear Mark (U)` / `Pick (P)` chips in the Cull HUD.
  - Right-clicking any thumbnail in Browse or Cull displays `Pick  P`, `Reject  X` and `Clear Mark  U`.

---

### UX-094 — Explain Cull scores, and preview bulk actions

- **Sources:** `B-media-07`, `plan51-empty-states`
- **Pattern:** [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable) · [UXP-7 Reset and undo grammar](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Explain the 0–10 Score in place:** Add the explanation to the Cull HUD score chip tooltip and as a concise caption in `CullInspectorControls`: *"Score 0–10: sharpness, exposure, faces and look. Higher is better; ★ is best in its burst."* Beneath the Cull status summary, list the current file's fired signals from `CullAnalysis` in plain text (e.g. `"Sharp · Well exposed · No faces"` or `"Blurry · Eyes closed"`).
  2. **Per-tile scores and pending state in Cull:** Show the score in small bottom-left type on Grid and inspector tiles while in Cull (mirroring duration at bottom-right); in Strip, show `★` and an issue dot. While `cull.progress.running`, tiles not yet analysed show a subtle `"…"` pending badge instead of looking silently empty.
  3. **Dry-run counts on bulk actions:** Compute pre-flight counts through the same dry-run logic CLI uses (`media cull auto-pick --dry-run` / `reject-flagged --dry-run`) and show them directly in the button labels: **`Auto-Pick Best in Groups (1 pick · 2 rejects)`** and **`Reject Blurry & Utility (3)`**. At zero, disable with an explicit inline caption stating why (*"No blurry or utility shots found"*, *"Analysis still running…"*, or the macOS 14 technical-fallback note when applicable) instead of unexplained grey. (Auto-Pick's existing zero-groups caption at `CullInspectorControls.swift:161-164` is preserved.)
  4. **Post-run Undo confirmation (UXP-7):** After a bulk Cull action runs, confirm in the preview tray read-out: *"Rejected 3 blurry shots — ⌘Z restores them"*.
  5. **Stable group menu shape:** In Cull, `CullGroupMenu` (`WorkflowActions.swift:175`) always shows `Pick Best in Group` and `Reject Others in Group`, disabled with `"Not in a burst group"` for ungrouped files (consistent with UX-039).
- **Code anchors:**
  - `Sources/LuttyApp/CullInspectorControls.swift` (status summary, bulk buttons lines 152–191)
  - `Sources/LuttyApp/CullOverlayView.swift` (HUD score chip tooltip)
  - `Sources/LuttyApp/MediaSelector.swift`, `Sources/LuttyApp/MediaPanel.swift` (Cull tile score / `"…"` pending badge)
  - `Sources/LuttyApp/WorkflowActions.swift` (`CullGroupMenu` line 175)
  - `Sources/LuttyCore/ML/Cull/` (`CullActions`, `CullAnalysis`) & `Sources/LuttyCLI/CullCommands.swift` (shared dry-run logic, lines 254, 306)
- **CLI, Automation and undo:** Displayed dry-run counts must equal the exact items mutated by the undoable transaction, sharing one helper with `media cull auto-pick --dry-run` and `reject-flagged --dry-run` so app and CLI cannot diverge. Marks remain excluded from Automation.
- **Acceptance checks:**
  - Bulk button counts match `lutty-cli media cull auto-pick --dry-run` and `reject-flagged --dry-run` identically on the same folder.
  - Running `Reject Blurry & Utility (3)` marks those 3 items as Reject in one undo step and posts `"Rejected 3 blurry shots — ⌘Z restores them"`.
  - Unanalysed tiles display `"…"` while analysis runs; analysed Grid/inspector tiles show their score bottom-left; zero-count bulk buttons explain why they are disabled.

---

### UX-095 — Sort and group defaults that surface the shoot; honest kind filters

- **Sources:** `B-media-08`, `plan54-media-surfaces`
- **Pattern:** [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Capture-date defaults (O-16, revises [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md) §Controls):** When opening a folder whose files contain capture dates, default the UI to **Sort: Captured** and **Group by: Day** (and burst stacks when in Cull), falling back to **Name** / **None** when no capture dates exist. Remember the user's explicit sort/group choice per folder.
  2. **Visible sort direction:** Add a **Newest First** toggle and checkmark inside the Sort menu, and show direction in the picker button value (e.g. `Captured ↑` / `Captured ↓`).
  3. **Annotate analysis-dependent options (UXP-9):** Sort and filter options that depend on uncomputed analysis — `Score` (formerly `Interest`), `Moments`, and `Issue: Accidental` — append `"(needs analysis)"` until results exist, then drop the suffix automatically.
  4. **Honest mixed-media exclusion & catalogue reading state:** When the library contains stills, add a caption under video-only filters (`Length`, `Has Moments`, `Has Audio`): *"Videos only — stills hidden while set"*, and always display the full denominator (`12 of 240 shown`, UXP-5). While `MediaCatalog` is still reading metadata, keep files whose metadata is not yet known visible under a trailing **Info Pending** group rather than silently dropping them (or, if a specific filter requires fail-closed exclusion, show live progress in the empty state: *"Reading capture info 40% — matches appear as it finishes"*).
  5. **Info order & stills Moments note:** Align `Media › Info` with UX-040 (Capture date + offset + place first, then Filename, Folder, Camera, Dimensions, Source → Edited duration, with `File Created` demoted below) and replace Moments analysis buttons on stills with `"Moments apply to video clips"`.
- **Code anchors:**
  - `Sources/LuttyApp/Workspace.swift` (`mediaSort` / `mediaGroup` defaults at lines 391–392)
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaSort` lines 35–38, Sort/Group pickers lines 126–131)
  - `Sources/LuttyApp/MediaCatalogSection.swift` (`MediaGroup` line 5, `MediaFilterControls` line 1041, `MediaFilterEmptyStatus` line 1077, `MediaInfoSection`)
  - `Sources/LuttyCore/MediaGrouping.swift` (`MediaGrouping` line 4)
- **CLI, Automation and undo:** Sort and Group are view preferences outside edit history and Automation. **Important CLI parity note:** CLI `media list --sort` defaults stay unchanged so scripts do not break; document explicitly in `CLI.md` that Captured/Day is a UI folder-open default.
- **Acceptance checks:**
  - Opening a dated camera/phone folder defaults Sort to `Captured ↑` and Group by to `Day`; opening an undated folder (e.g. bundled examples without capture dates) falls back to `Name` / `None`.
  - Toggling `Newest First` reverses order and flips `↑` ↔ `↓`.
  - In a mixed photo + video folder, `Length`, `Has Moments` and `Has Audio` display `"Videos only — stills hidden while set"`, and unanalysed `Score` / `Moments` sorts read `"(needs analysis)"`.

---

### UX-210 — Finish Cull's review tools: synced Compare Best, Score and Burst sorts, and Examples that follow Cull

- **Sources:** `plan51-deferred-1` (`Quality` and `Group` sort options), `plan51-deferred-2` (synchronised zoom and pan in Compare Best), `plan51-deferred-4` (Examples grid bypassing Cull stacks and filtering)
- **Pattern:** [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)
- **Severity:** minor · **Effort:** M
- **Experience change:** *(Reconciled with UX-282 below, which came from the `OPEN_ISSUES.md` scan of the same Plan 51 Milestone 2 follow-ups.)*
  1. **Synchronised Compare Best (`⌥Space`):** Zoom and pan act on both panes in `CompareBestView` together with one shared zoom readout. `Z` or double-click zooms both panes to 100% centred on the pointer. Holding `⌥` while dragging pans one pane independently to correct burst misalignment (paired with UX-282's `Linked` header toggle and `1`/`2`/`0` + `F` Eye Loupe centring).
  2. **Glossary-named Cull sort keys:** Add **Score** (highest first, replacing both Plan 51's `Quality` and Plan 54's `Interest` per UX-001) and **Burst** (best-first within each burst stack, replacing `Group` which collides with `Group by` per UX-092) to `MediaSort`. Both read `"(needs analysis)"` until Cull results exist (UXP-9, UX-095).
  3. **Examples obey Cull:** Route `visibleExamples` (`MediaPanel.swift:178`) through the same Cull stacks, Cull filter pills and mark filter as the folder catalogue. If Examples cannot be burst-grouped in a given state, hide the grid while Cull is active and display one clear caption (`"Examples aren't grouped in Cull"` — never a silent partial bypass).
- **Code anchors:**
  - `Sources/LuttyApp/CullOverlayView.swift` (`CompareBestView` lines 249–320)
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaSort` lines 35–38, `visibleExamples` line 178)
  - `Sources/LuttyCore/MediaGrouping.swift` (`MediaGrouping` line 4)
- **CLI, Automation and undo:** View state only, outside edit history and Automation. Add `media list --sort score|burst` while keeping `interest` as an alias of `score` and preserving `media cull list --sort quality|group`.
- **Acceptance checks:**
  - In `Compare Best`, double-clicking or pressing `Z` zooms both panes to 100% at the same coordinates; `⌥`-dragging shifts only the dragged pane.
  - `Sort` menu includes `Score` and `Burst` (each showing `"(needs analysis)"` before analysis completes).
  - Entering Cull applies Cull filters and stacks consistently to Examples with no silent bypass.

---

### UX-282 — Cull: Compare Best that zooms together, Score and Stacks in the menus, Examples that obey Cull

- **Sources:** `OPEN_ISSUES#workstream-c-batch-culling-clip-organisation-moments-and-speed` (Deferred for milestone 2: 1 `Quality`/`Group` in `MediaSort`, 2 synchronised zoom/pan in `CompareBestView`, 4 Examples bypassing Cull stacks and filtering)
- **Pattern:** [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) · [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)
- **Severity:** minor · **Effort:** M
- **Experience change:** *(Completes and extends UX-210 on the same three Plan 51 follow-ups; implement both together in Stage 4.)*
  1. **Compare Best linked controls:** Share one zoom and pan state across both panes of `CompareBestView` for pinch, scroll-zoom, `1` / `2` / `0` and drag gestures; toggling Eye Loupe (`F`) centres both panes on the primary face. Add a small **Linked** toggle in the Compare Best pane header (default `On`) so reviewers can uncouple the two panes for offset comparisons without holding a modifier.
  2. **`Score` in Sort and `Stacks` in Group by:** Expose **Score** in `Sort` (`"Score (needs analysis)"` until Cull analysis exists, retiring `Quality` / `Interest` in display text) and **Stacks** in `Group by` (`MediaGroup`, grouping by burst stack so it aligns cleanly with `MediaStackTile` and complements UX-210's `Burst` sort key).
  3. **Examples hidden-count header in Cull:** When Cull filtering hides bundled examples inside the `Examples` section, update its header `detail:` to say `"3 hidden by the Cull filter"` (instead of silently dropping tiles without explanation).
- **Code anchors:**
  - `Sources/LuttyApp/CullOverlayView.swift` (`CompareBestView` lines 249–270)
  - `Sources/LuttyCore/MediaGrouping.swift` (`MediaGrouping` line 4)
  - `Sources/LuttyApp/MediaCatalogSection.swift` (`MediaGroup` line 5)
  - `Sources/LuttyApp/MediaPanel.swift` (`MediaSort` line 35, `visibleExamples` line 178, `media.examples` header line 185)
- **CLI, Automation and undo:** Compare Best zoom linking is view state. Sort and Group are per-folder view preferences outside edit history. `media list --sort` accepts `score` alongside `interest`, and `media cull list --sort quality|group` stays backwards-compatible.
- **Acceptance checks:**
  - In `Compare Best`, pinch, `1`/`2`/`0` and drag move both panes together with `Linked` on; toggling `Linked` off (or `⌥`-dragging per UX-210) pans independently; pressing `F` centres both on the primary face.
  - `Group by` offers `Stacks` and groups burst members cleanly; `Examples` reports `"N hidden by the Cull filter"` when Cull pills hide example tiles.

---

## Stages and dependencies

### Dependencies

- **Requires first:** [plan 65](65-ux-foundations-UI-NEXT.md) Stage 1 (UX-001 glossary, UX-003 tooltips), Stage 3 (UX-004 summaries & edited markers), Stage 5 (UX-007 scope words, UX-010 disabled reasons), Stage 7 (UX-011 menu contract, UX-012 labels over glyphs), and Stage 8 (UX-014 starting sections, UX-015 primary action header); [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (UX-131/132 info area for Scope and Cull identity); [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) (UX-018 header switches, UX-019 View menu if `Rows` is retired).
- **Unblocks:** [plan 74](74-export-and-batch-UI-NEXT.md) (Batch and Export consume Media's scope counts, selection channels and `Clear Filters`).

### Stages

1. **Stage 1 — Quick wins (S effort, critical/major):**
   - `UX-092`: Titled `Browse | Cull` (O-15), Cull auto-expand, hide duplicate Mark picker in Cull, `Group by` / `Burst Grouping` renames, active-recipe empty state.
   - `UX-093`: Visible `Reject (X)` · `Clear Mark (U)` · `Pick (P)` buttons in Cull and HUD, keys in mark menus.
   - `UX-038`: AI Generation starting sections (`Task` + `Prompt`), account/budget header, explicit output destination, rename to `Generation Jobs`, equal `AI` header target.
   - `UX-040`: Info field order, scoped `Find Moments` menu, still replacement line.
2. **Stage 2 — Import-first IA, state channels and unified filter:**
   - `UX-034`: Pinned `Open Folder…` / `Add Files…` header, move `media.folder` above Selection/Info/Moments/Examples, empty-library card, `showExamples` default.
   - `UX-035`: Four distinct channels across Strip/Grid/inspector/Batch, Selection header counts, Cull picks-vs-selection note, Batch Selection audit rows & empty-state buttons.
   - `UX-036`: Complete tray filter popover (`More filters`), one `Clear Filters`, Strip `Filtered · x of y shown` chip, active picker styling.
3. **Stage 3 — Scaling, canonical menus, Cull transparency and capture-date defaults:**
   - `UX-037`: Large-folder Grid hint, retire `Rows` (with migration/CLI alias), Strip burst stacks, Reveal Current & scroll cue, Grid double-click resize.
   - `UX-039`: Canonical thumbnail menu with disabled reasons, `Media › Selection` Copy/Paste buttons, distinct burst vs version stack pills.
   - `UX-094`: Score explanation + sub-signals, tile scores & `"…"` pending badges, dry-run bulk counts shared with CLI, Undo confirmation.
   - `UX-095`: Capture-date / Day defaults (O-16), Sort direction toggle (`↑`/`↓`), `"(needs analysis)"` annotations, honest still-exclusion captions and `Info Pending` group.
4. **Stage 4 — Cull review completion (Plan 51 Milestone 2 UI follow-ups):**
   - `UX-210` & `UX-282`: Synchronised `Compare Best` (`Linked` toggle, `⌥`-drag, `1`/`2`/`0`, `Z`/double-click, `F` face centre), `Score` / `Burst` sorts and `Group by: Stacks`, Examples obeying Cull with hidden-count header.

Size: **L**.

---

## Invariants

- **Look and feel unchanged:** Keep Lutty's dark theme (`Near Black` and `Graphite`), `LuttyDisclosure`, `LuttySegments`, `LuttyIconButton`, typography and spacing tokens ([plan 65](65-ux-foundations-UI-NEXT.md), UX-205).
- **Preview and export render the same pixels:** Tile badges, Cull HUD, Eye Loupe, Compare Best chrome and selection rings are presentation-only and never alter rendered frames or enter Save Frame / export.
- **Undo, Automation and CLI parity:** Marks (`P`/`X`/`U`) and bulk Cull actions remain single-step undoable transactions outside Automation; filters, sort, group and selection remain view state outside undo; bulk dry-run counts and scope counts derive from the same Core/CLI functions.

---

## Verification

### Headless tests

- **Unit tests:**
  - `MediaGroupingTests` / `MediaSortTests`: verify UI-only Captured/Day folder-open default on dated vs undated folders, Sort direction (`ascending`/`descending`), `Score` / `Burst` sort keys, `Stacks` grouping, and `Info Pending` handling while `MediaCatalog` is reading.
  - `CullActionsTests`: assert UI bulk-button dry-run counts equal `CullActions` execution counts and `lutty-cli media cull auto-pick --dry-run` / `reject-flagged --dry-run`.
  - `MediaFilterTests`: verify `clearAllMediaFilters()` clears search, kind, mark, metadata filters and Cull pills in one call; verify Cull hides Browse's Mark picker without dropping persisted filter state.
  - `SelectorPreferenceTests`: verify saved `rows` migrates cleanly to `strip` on load.
- **CLI parity & inventory checks:**
  - `Scripts/test_cli.py`: `media mark`, `media cull`, `media list --sort score|burst|interest`, `media filter`, `view selector rows` alias.
  - `Scripts/test_section_inventory.py` and Plan 65's glossary/tooltip lint pass on all Media, Cull and AI Generation controls.

### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)

Compare before (`tour-0.10.0`) and after on these states (including the open captures from TRIAGE §8.3):

1. `video-media` and `photo-media` (empty user folder vs open dated folder): confirm pinned `Open Folder…` / `Add Files…`, `Browse | Cull` labels, `media.folder` position and empty-state copy.
2. `video-media-empty-library` (no user folder, no examples): empty-state prompt and catalogue slot.
3. `video-media-scale-200` (200+ mixed dated files in Strip and Grid): Day headers, large-folder `[Switch to Grid]` hint, scroll cue and `MediaCatalogStatus` / `Info Pending` mid-read.
4. `tray-three-selected` and `complex-selection-marks`: four distinct visual channels (`Current` tag, `✓`, flag/×, edited dot) across Strip, Grid and inspector `MediaTile`.
5. `tray-filter-popover` and `active-metadata-filter-on-styles-and-batch`: `More filters` expanded, Strip `Filtered · x of y shown · Clear Filters` chip, info-area `Filtered ✕`, Cull + filter empty state.
6. `video-media-cull`, `complex-cull` and `cull-burst-and-version-stacks`: expanded `media.cull`, visible `Reject (X) · Clear Mark (U) · Pick (P)` buttons, HUD fallback when collapsed, tile scores and `"…"` pending badge, burst stack pill (`⧉ 5 · ★ Best`) next to Plan 53 version stack pill (`Versions 2`), Compare Best 2-up with `Linked` toggle, Eye Loupe.
7. `video-media-ai-generate-media`: `Task` + `Prompt` open, account/budget header, `Review` destination copy, `Generation Jobs` heading, completed job with `Show in Media`.
8. Rendered thumbnail context menus on the same file across tray Strip, tray Grid, inspector catalogue and Cull (verifying identical order, keys and disabled reasons).
9. `photo-media-stills-only`: stills-only library showing `Videos only — stills hidden while set` and `Moments apply to video clips`.

### Live GUI checklist (hands-on verification)

Includes every hands-on check assigned to `[67]` from TRIAGE §8.4 (Plans 51, 53, 54, 58 and `OPEN_ISSUES.md`):

- [ ] **Browse | Cull & Cull HUD (Plans 51, 58, UX-092, UX-093):** `Browse | Cull` text + icons render cleanly at 340–378 pt; `⌥C` toggles; entering Cull expands `media.cull`; `Reject (X) · Clear Mark (U) · Pick (P)` work in inspector and in collapsed-inspector HUD; HUD wraps cleanly at ~431 pt preview / 340 pt inspector.
- [ ] **Compare Best & Eye Loupe (Plan 51, UX-210, UX-282):** `⌥Space` enters Compare Best and `Space` exits cleanly; zoom/pan stay synchronised across pinch, scroll, `1`/`2`/`0`, `Z`/double-click; `Linked` toggle and `⌥`-drag pan independently; Eye Loupe (`F`) renders accurate RAW tone mapping and centres both Compare Best panes on the primary face.
- [ ] **Marks, dimming & memory (Plan 51):** Reject dimming and pick/reject tints match across Grid, Strip and inspector tiles; VoiceOver reads Current, Selected, Mark and Edited distinctly; marks survive early-launch gating, `⌘Z`/`⇧⌘Z`, History, relaunch and relink; switching away from a 2,000-item folder releases Cull memory cleanly.
- [ ] **Version stacks & Quick Look (Plan 53, UX-039):** Version stack tiles show Keeper badge and `Dup`/`Trim` pills distinct from burst stacks; `MediaVersionsBar` counts, Info `Versions` row and live `Flag: Accidental` refresh; `⌘Y` toggles Quick Look Original cleanly across windows with `←`/`→` stepping; Spotlight provisional → native ordering and Quick Look → poster upgrades work on unindexed and removable volumes.
- [ ] **Moments & Analyse/Enhance on Open (Plan 54, UX-040):** Heat-strip legibility on dark and bright posters in Grid and selector; `Media › Moments` progress, cancel, 500 ms delayed Jobs entry, and automatic pause during playback/export; Analyse on Open and Enhance on Open respect low-priority Jobs, automatic pause, immediate cancel, `FolderWatcher` slow-copy settling, read-only folder disablement, and zero network without opt-in.
- [ ] **Place names (Plan 53):** Lookup populates Day/Event headers, `Group by: Place`, tooltips, Info and search; offline restore after relaunch, coordinate fallback + retry, `Clear Saved Place Names`, narrow two-line headers, VoiceOver (confirm `MediaSectionHeader` hint ordering).
- [ ] **Shared tray, tiles & filters (Plans 33, 55, 56, UX-035–037):** Media toggle, `Choose Media…` and `Show Media` keep playback, scrub position, selection and search across tab switches; collapsed transport filename truncates cleanly at 820×570; `⌘`/`⇧`-click, tray check badges, `Filtered` chip, filter popover `More filters`, `Clear Filters` from right-click, Grid filter icon focusing `⌘F`, Info keyboard focus and large-folder scroll performance all stay smooth.
- [ ] **Copy/Paste Edits & Library v2:** `Copy Edits`, `Paste Edits` and `Paste Special` shortcuts, focus, `Media › Selection` buttons, multi-selection undo/redo, cross-window paste and Automation recording; Library v2 migration backup, >500-item responsiveness, cross-folder undo and quit/relaunch persistence.
- [ ] **AI Generation on shared preview (Plan 57, UX-038):** Job preview honours picture anchor, Clean Up source stays intact, tray click returns to library media, `Show Library Media` / `Preview Job`, Multi drops to Single, `"1 of N"` picker fits at 304 pt, VoiceOver timestamps, audio exclusivity, `⌘K` style switches to Styles, Escape closes cleanly.
