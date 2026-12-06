# UX Foundations: Principles, Patterns and Glossary

**Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

Establish the shared UX framework behind Lutty's entire `*-UI-NEXT` overhaul: Plan 97's thirteen design principles as the top standard, six operational principles, fifteen reusable interaction patterns (`UXP-1` to `UXP-15`), one en-GB interface glossary with palette synonyms, the per-tab disclosure ladder, twenty-four foundational items (`UX-001`–`UX-016` and `UX-200`–`UX-207`), and the verification, accessibility, token and workflow methods absorbed from [plan 97](97-ui-polish-pass-LATER.md).

Every other `*-UI-NEXT` plan depends on this document. Tab and feature plans implement these patterns rather than inventing local variants. Builds on the completed [UI foundation proposal](ui-foundation-proposal-NEXT.md).

## Why

Twelve independent expert UX reviews of Lutty `v0.10.0` (build 228) — covering the shell, Media, preview/transport, timeline, Styles, Picture, Audio & Text, Record & Unify, Batch & Export, Settings & Help, language & menus, and complex edited states (`A-shell.md` through `L-complex-state.md`, 152 findings), plus a scan of every `*-NEXT` plan and `OPEN_ISSUES.md` (183 merged recommendations in total: 40 critical, 98 major, 42 minor, 3 polish) — converge on one diagnosis:

> **Lutty's engine and on-device models are strong, but the interface teaches its *filing system* instead of the *job*.**
> - Every tab opens as a list of collapsed nouns above a black void (`shots/00-launch.png`, `shots/video-looks.png`, `shots/video-picture.png`).
> - The everyday control is third or fourth and collapsed.
> - The expert surface comes first — Shortcuts in Settings, Style Layers in Styles, Retouch and Depth ahead of Geometry in Picture, Record buried inside a collapsed section.

Across all twelve reports, the same fourteen cross-cutting problems recur on tab after tab (TRIAGE §3):

| Theme | Recurring failure across tabs | Primary pattern(s) |
|---|---|---|
| **T1 — Vocabulary drift** | One concept has many words (grading is Style, Look, Styling, Recipe and Preset; five autos cannot be told apart; time is sliced into Sections, Shots, Segments, Clips, Moments and Suggestions); one word means many concepts (`Zoom`, `Moments`, `Clean Up`, `Framing`/`Fill`, `Record`). | [UXP-8](#uxp-8-glossary-and-copy-style) |
| **T2 — Inverted progressive disclosure** | Every tab opens as a table of contents above a void with no clear first step; primary verbs hide inside collapsed disclosures (`Record`, `Export`, `Unify`, `Workflows`). | [UXP-1](#uxp-1-disclosure-ladder) · [UXP-2](#uxp-2-primary-action-header) |
| **T3 — Invisible applied state** | A heavily edited file is chrome-identical to a clean one on Media, Export, Batch, the rail and the filmstrip (`shots/complex-video-picture-cropped.png`). Auditing edits means opening every section or reading History. | [UXP-3](#uxp-3-whats-applied) |
| **T4 — Modes without visible entry or exit** | Brush mode persists across tabs and hides its exit when the inspector hides; Picture opens permanently in modal crop editing and silently commits on tab switch; opening Retouch silently commits the crop; Cull is an unlabelled mode. | [UXP-4](#uxp-4-mode-bar) |
| **T5 — Unclear scope and target** | Six scope vocabularies (`Current`, `Selected`, `Filtered`, `Shown`, `Picked`, `Active`) govern Batch and Export; current, selected and picked share one blue encoding; one filter appears as three subsets with three Clears; timeline actions fall back silently to the playhead. | [UXP-5](#uxp-5-scope-and-target-grammar) |
| **T6 — One status line, many writers, stale messages** | The last writer wins and stays forever: the Retouch hint leaks onto Audio, Text, Batch, Settings, Help, Record and Unify (`ax/complex-video-*.txt`); a freeze confirmation outlives later edits; the status line suppresses the current filename (`WorkspaceView.swift:70`). | [UXP-6](#uxp-6-status-contract) |
| **T7 — Reset, undo and history opacity** | 119 reset controls rarely name what they restore; RGB has two `Reset All RGB` controls; `Reset Edits` sits next to `Reset UI`; Edit has two Undo pairs; History mixes multiple files under duplicate labels so Undo acts off-screen. | [UXP-7](#uxp-7-reset-and-undo-grammar) |
| **T8 — Disabled without a reason** | 187 of 558 captured menus contain unexplained `[disabled]` items across Moments, Styles overflow, Export scope, Workflows Manage, Text Font and Loudness target; hide-vs-disable varies by tab. | [UXP-9](#uxp-9-explain-the-unavailable) |
| **T9 — Incomplete menus and keyboard path** | The Command Palette appears in no menu; `Settings…` lives in `Lutty Tools`; no in-app menu displays shortcuts; three different thumbnail context menus exist; 39 commands have no shortcut, including Revert Edits and Save Frame. | [UXP-10](#uxp-10-command-and-menu-contract) |
| **T10 — Icon-only density and hidden gestures** | Three "magic" glyphs, two diagonal expands, two identical resets and three grid glyphs crowd the transport row; `Browse | Cull` and Voice choices are wordless icons; double-click deletes a timeline shot and right-click splits with no on-screen cue. | [UXP-11](#uxp-11-labels-over-glyphs) · [UXP-12](#uxp-12-gesture-grammar) |
| **T11 — Preview truth** | `Zoom` means three things and Viewer `100%` means Fit; there is no visible Compare control; Style tiles show a sample scene; Text presets must be added before judging; two unlabelled audio waveforms disagree; Export letterboxing looks like a bug. | [UXP-13](#uxp-13-preview-truth) |
| **T12 — Output destination split across three tabs** | Making a Reel spans Picture (bare ratio tile), Viewer (guide), and Export (preset + Framing/Fill); a 9:16 crop meets a Feed 4:5 preset with watermarks straddling the matte; Quick Export invites mode errors. | [UXP-15](#uxp-15-destination-first-output) |
| **T13 — Learning by wandering** | No first-run guide, no search in Settings or Help, a flat tutorial list, a developer-facing changelog, and a 1.0 s tooltip timeout that vanishes mid-read. | [UXP-14](#uxp-14-learn-in-place) |
| **T14 — Layout and chrome configuration** | Owner additions and backlog: splitting the bottom bar into controls under the preview and state under the inspector (`UX-131`, `UX-132`), pinning Settings and Help to the bottom of a divider-free rail (`UX-133`), left/right layout bias (`UX-134`), resizable Inspector (`UX-288`), and Settings auto-reveal (`UX-289`). | [UXP-6](#uxp-6-status-contract) · [UXP-10](#uxp-10-command-and-menu-contract) |

Because these problems repeat on every surface, **the fix is a shared framework built once in Plan 65 and adopted tab by tab**, not twelve local patches. The five highest-leverage changes are:

1. **What's applied, everywhere** ([`UX-004`](#ux-004--whats-applied-framework-header-summaries-edits-line-edited-markers-edited-thumbnails), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-132`): header summaries, an Edits line, edited dots and edited thumbnails, plus the owner's **info area** under the inspector.
2. **One on-canvas mode bar with explicit entry** ([`UX-005`](#ux-005--shared-on-canvas-mode-bar-and-mode-rules), [34](34-brush-layers-adjustments-UI-NEXT.md) `UX-057`, [69](69-picture-tab-UI-NEXT.md) `UX-059`): brush, crop and retouch become visible and escapable, with no silent entry or silent commit.
3. **A disclosure ladder and primary action header** ([`UX-014`](#ux-014--disclosure-ladder-starting-section-stateful-default-open-frequency-order), [`UX-015`](#ux-015--primary-action-header-component)): every tab opens on its first useful action, and verb-ending tabs pin their button and live consequence line above all disclosures.
4. **One en-GB glossary, including the five autos and the five scope words** ([`UX-001`](#ux-001--adopt-one-interface-glossary-and-en-gb-spelling), [`UX-002`](#ux-002--name-the-automatic-tools-apart-enhance-auto-adjust-normalise-source-remember-my-tweaks-input-profile), [`UX-007`](#ux-007--scope-vocabulary-with-live-counts-at-the-point-of-action)).
5. **The split status trays with a named last-command read-out** ([`UX-006`](#ux-006--status-line-contract-zones-precedence-lifetimes-idle-identity-and-scope), [`UX-009`](#ux-009--legible-undo-and-history-one-undo-pair-named-actions-current-file-history), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131`–`UX-132`).

### Decisions applied (settled 6 Dec 2026)

All thirty triage decisions (`O-1`–`O-24` and `OA-1`–`OA-6`) are approved with their assumed options settled. Those that directly govern Plan 65's foundations are:

- **O-1 (revises plan 57):** One starting section open on first visit and after Reset UI; later open/closed choices are remembered.
- **O-2:** **Shot** is the timeline piece (`Shot 3`, `Shot Speed`); **Freeze** is its own unnumbered kind (`Freeze · 2.0 s`); **section** is reserved for inspector sections.
- **O-3 & O-4:** Picture opens calm; crop editing is entered explicitly (`Edit Crop`, `C`); leaving a tab or file with a changed draft prompts **Apply / Discard / Keep Editing** and never commits silently.
- **O-6:** Automatic tools are named **Enhance**, **Auto Adjust**, **Normalise Source**, **Input Profile**, and **Remember My Tweaks** (with value `Auto Adjust + my tweaks`).
- **O-7:** Unify uses **Template**, **Grading**, and **Reel** (subject to Unify-thread coordination on generator/CLI changes per O-24).
- **O-9 (revises plan 56) & O-15 (revises plan 58):** Controls that act on the file or enter a mode carry permanent short text labels; `Browse | Cull` and similar segmented controls use titled segments.
- **O-10:** The layout region is **Inspector** everywhere (`Hide Inspector` / `Show Inspector`).
- **O-12:** **British English** (`en-GB`) throughout all display strings: **Colour**, **Equaliser**, **Normalise**, **Centre**, **Stabilisation**, **Analyse**, **Reanalyse**, **Licences** (noun).
- **O-13:** Style Library tiles render the user's current frame (sample scene as fallback while rendering).
- **O-18 (amends plan 97 §2):** Title Case control names; 1–2 sentence-case body sentences stating what changes and scope/reversibility; ~3 s default display duration.
- **O-19:** Workflows' recording verb is **Record Steps**.
- **O-20:** Unavailable controls that users expect to find here stay visible and disabled with a reason (`Stabilisation` → `"Video only"` on stills); groups whose target object does not exist collapse to one explanatory line.
- **O-21:** Every stateful section always shows its `↺` reset arrow, dimmed at default with `"Nothing to reset"`.
- **OA-1 & OA-2 (supersedes TRIAGE §7's "Reset UI at the left" note):** Two split bottom trays — the **preview tray** ends at the preview's right edge (`Timeline · Media` on the left; `Undo / Redo` + last-command read-out in the middle; `Reset UI · Jobs · History · Revert Edits` on the right), and the **info area** sits under the inspector column.
- **OA-6:** Plan 97 is deferred to [97-ui-polish-pass-LATER.md](97-ui-polish-pass-LATER.md); its principles, atlas method, token/component/icon guide, workflow step counts, states contract, accessibility baseline, slider behaviour, system feedback and process rules live here in Plan 65.

---

## Principles

Findings and designs are judged against a two-layer standard, not taste. **Layer 1** carries [plan 97](97-ui-polish-pass-LATER.md)'s thirteen principles unchanged as the permanent design standard. **Layer 2** adds TRIAGE §2's six operational principles, mapping each onto Layer 1 and onto the reusable patterns (`UXP-1`–`UXP-15`) that enforce it in code.

### Layer 1: Plan 97 principles (1–13)

#### Lutty's own (1–5)
1. **One window, folder in, file out.** No step should need another app.
2. **Automatic first, then a small tweak.** Every automatic result shows what it did and offers the control that changes it, one step away.
3. **Everything in the right place.** A control lives with the thing it changes. The same kind of control is in the same position on every tab.
4. **Fast.** The common path has the fewest steps, a shortcut, and no waiting without feedback.
5. **Nothing is lost.** Every change can be undone; nothing destructive happens without a way back.

#### General usability (6–13)
6. **Show what is happening:** progress, background work, what is selected, what mode you are in.
7. **Speak the user's language:** one word per concept, plain labels, real units.
8. **Be consistent** within the app and with macOS conventions for menus, shortcuts, focus, drag and drop, and context menus.
9. **Prevent mistakes** before reporting them; when something fails, say what happened and offer the next step.
10. **Recognition over recall:** visible options, sensible defaults, recent choices.
11. **Serve beginners and experts:** discoverable by pointer, quick by keyboard.
12. **Leave out what is not needed.** Every control competes for attention.
13. **Usable by everyone:** keyboard only, VoiceOver, sufficient contrast, reduced motion, no meaning carried by colour alone.

### Layer 2: Operational principles mapped to Plan 97 and UXP-1–15

| Operational principle (TRIAGE §2) | Plan 97 principles enforced | Patterns that implement it |
|---|---|---|
| **I. Start with the job, not the filing system.** | 1, 2, 3, 4, 10, 11, 12 | [UXP-1 Disclosure ladder](#uxp-1-disclosure-ladder) · [UXP-2 Primary action header](#uxp-2-primary-action-header) · [UXP-14 Learn in place](#uxp-14-learn-in-place) |
| **II. Show the state.** What is applied, what is selected, what the preview is showing. | 2, 6, 10, 13 | [UXP-3 What's applied](#uxp-3-whats-applied) · [UXP-6 Status contract](#uxp-6-status-contract) · [UXP-13 Preview truth](#uxp-13-preview-truth) |
| **III. Modes are visible and escapable.** | 5, 6, 8, 9, 11 | [UXP-4 Mode bar](#uxp-4-mode-bar) · [UXP-12 Gesture grammar](#uxp-12-gesture-grammar) |
| **IV. Say what an action touches.** | 1, 3, 6, 9, 10 | [UXP-5 Scope and target grammar](#uxp-5-scope-and-target-grammar) · [UXP-9 Explain the unavailable](#uxp-9-explain-the-unavailable) · [UXP-15 Destination-first output](#uxp-15-destination-first-output) |
| **V. One language.** | 7, 8, 10, 11, 13 | [UXP-8 Glossary and copy style](#uxp-8-glossary-and-copy-style) · [UXP-10 Command and menu contract](#uxp-10-command-and-menu-contract) · [UXP-11 Labels over glyphs](#uxp-11-labels-over-glyphs) |
| **VI. Nothing is lost.** | 5, 8, 9 | [UXP-7 Reset and undo grammar](#uxp-7-reset-and-undo-grammar) |

Cross-cutting accessibility ([`UX-202`](#ux-202--an-accessibility-baseline-that-every-ui-plan-must-meet)) operationalises Principle 13 across all fifteen patterns.

## Patterns

Every `*-UI-NEXT` item references the shared pattern(s) it implements. A tab-level plan must adopt the shared component and rules defined here rather than inventing a local variant.

### UXP-1 Disclosure ladder

- **Definition and rules.** Every tab has three disclosure levels:
  - **Level 0** is what a first-time visitor sees. Exactly one *starting section* is open: the section holding the tab's first useful action. The tab's primary action ([UXP-2](#uxp-2-primary-action-header)) is visible and pinned. Every other section shows a collapsed header with its applied or configuration summary ([UXP-3](#uxp-3-whats-applied)).
  - **Level 1** appears after the first relevant action: the controls that action makes relevant, opened once by state. For example, Loudness's target appears after Normalise is turned on, and Batch Apply shows `"Apply to N"` once there is a selection.
  - **Level 2** is one deliberate, *named* step away: a labelled button, disclosure or menu item — never only a hover, right-click or double-click.
  - **Task-frequency order with problem badges.** Sections are ordered by task frequency, not by pipeline or feature. When something needs attention, a problem badge raises it to the top (for example, a mis-decoded source in Styles or a missing permission in Record).
  - **In-section order.** Inside a section, Plan 97's order holds: what it is, then the automatic action, the main controls, the advanced disclosure, and the reset.
  - **Never enters a mode.** Opening a disclosure never enters a tool or mode ([UXP-4](#uxp-4-mode-bar)).
  - **Remembered after first visit.** The user's own open/closed choices are remembered after the first visit. **Reset UI** returns each tab to its starting section, not to everything collapsed (revising Plan 57's all-collapsed default for first visits only, per `O-1`).
  - **Destination tabs.** Settings and Help are destination tabs; each opens on a calm first page (`Settings › Interface`, `Help › Start Here / Tutorials`).
- **Problem solved.** Every tab opens as a table of contents above a black void, with the everyday control third or fourth and collapsed. The expert surface comes first: Shortcuts in Settings, Style Layers in Styles, Retouch and Depth ahead of Geometry in Picture, Record buried inside a collapsed section.
- **Variants reconciled.** Three variants were proposed: A-shell proposed a "starting section" per tab; H and I proposed "stateful default-open, once"; J proposed changing defaults only on Settings and Help. They are synthesised: one starting section per tab, chosen by state where state matters (Record opens Permissions while access isn't granted, then Sources while empty; Batch opens Selection while empty), while keeping Plan 57's collapse controls (`O-1`).
- **Source reports.** `A-02`, `B-01`, `E-01`, `F-03`, `G-02`, `G-08`, `H-01`, `H-06`, `H-09`, `I-01`, `I-02`, `I-10`, `J-01`, `J-07`, `K` (Level-0 map), and all twelve disclosure maps.
- **Adopted by.** Every rail tab plus AI Generation, Workflows and Updates — implemented in [65](#ux-014--disclosure-ladder-starting-section-stateful-default-open-frequency-order) (`UX-014`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), [63](63-visual-workflow-node-editor-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md), and [98](98-help-and-tutorials-pass-UI-NEXT.md).

### UXP-2 Primary action header

- **Definition and rules.** A tab whose job ends in a verb pins that verb under the tab masthead, above all disclosures. The verbs are **Record**, **Export**, **Export Reel…**, **Run Workflow**, **Apply to Selection**, and **Open Folder… / Import** (while the library is empty).
  - The pinned header holds the primary button and one always-current **consequence line**. Examples:
    - `"Export"` over `"Feed 4:5 · Current file · Beside source, in export/"`
    - `"● Record ⌘↩"` over `"Ready · FaceTime Camera · Mic · No screen"`
  - **Actionable blocking reason.** When the action is blocked, the button stays visible and disabled ([UXP-9](#uxp-9-explain-the-unavailable)), and the consequence line states the one blocking reason as a clickable link that opens and highlights the section that fixes it (for example `"Camera not allowed — Allow in Permissions"`).
  - **Single home.** The button never hides inside a collapsed section, and the tab keeps no second duplicate copy of the primary button (for example, no second Record button on the stage).
  - **CLI parity.** The consequence text is generated from the same plan object the CLI reports (`export plan`, Unify plan, Record readiness), so app and CLI cannot disagree.
- **Problem solved.** The Record button hides inside a collapsed section; Export has two competing actions with scope and destination buried at the bottom; Unify's export is split across top, bottom and a save dialog; Workflows hides its run scope inside split-button menus.
- **Variants reconciled.** H pinned the header at the top; I moved the delivery section up with a summary above the button. The **top pin** is chosen because it is the only placement that survives every expanded state.
- **Source reports.** `H-01`, `H-02`, `H-13`, `I-01`, `I-02`, `I-10`, `B-01` (Import).
- **Adopted by.** Record (`Capture`, `Composite`, `Stream`), Export, Batch, Unify, Workflows, and Media (while empty) — implemented in [65](#ux-015--primary-action-header-component) (`UX-015`), [67](67-media-library-and-culling-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), and [63](63-visual-workflow-node-editor-UI-NEXT.md).

### UXP-3 What's applied

- **Definition and rules.** Four coordinated read-outs come from one derived summary generator per tab. The generator reads the committed edit model that the CLI also reports; nothing is stored, and every read-out refreshes on undo, redo and file switch:
  1. **Collapsed-header summary.** Rendered in the header's existing `detail:` slot in secondary type as `value · value`, with no label prefix (the header already names the subject). Uses middle truncation, with the full text in the tooltip.
     - **Edit sections** (Styles, Picture, Audio, Text) are **blank at their default**, so any non-blank header means `"changed here"`, mirroring the enabled `↺` reset arrow.
     - **Configuration sections** (Media, Export, Batch, Record, Unify, Settings, Help) **always show their current value**, because they have no neutral state.
  2. **Edits summary line.** Shown under the tab title on editing tabs (and compacted in the info area's Applied slot, [UXP-6](#uxp-6-status-contract)) only when the file has edits: `"Teal & Amber · 2 brushes · 9:16 crop · 3 spots"`. Each segment is a button that jumps to and highlights its section. The same string appears in Export (`"Exports this file with: …"`), Multi captions and Batch rows.
  3. **Edited marker.** One dot on a rail icon when the current file has non-default state owned by that tab. The same dot (reusing Media grid's `isEdited`) appears on tray thumbnails, with tooltip `"Edited"`. Thumbnails render the graded and cropped result through the preview cache.
  4. **Timeline difference badges.** On single-clip timelines, file-wide effects appear once at the lane head; per-shot badges show only per-shot differences ([62](62-visual-nle-timeline-UI-NEXT.md) `UX-084`, settled decision `O-8`).
- **Problem solved.** A heavily edited file is chrome-identical to a clean one on Media, Export, Batch, the rail and the filmstrip. Auditing edits requires opening every section or reading History.
- **Variants reconciled.** G left neutral sections blank but wrote `"Off"` and `"Flat"`; H always showed a value with a `"Style:"` prefix; I always showed plain values. The edit-vs-configuration split preserves G's high-signal silence where neutral exists and H/I's always-on value where it does not, building on Plan 34 §B2 rule 2 (`detail:` names its subject).
- **Source reports.** `A-04`, `B-10`, `D-05`, `D-12`, `E-05`, `E-06`, `F-11`, `G-01`, `H-06`, `H-14`, `I-01`, `J-05`, `J-07`, `L-01`, `L-04`, `L-05`, `L-07`, `L-08`, `L-11`, `L-12`, `L-13`.
- **Adopted by.** Every inspector section, the navigation rail, the tray selector, the timeline, Export, Batch, Multi preview and the info area — implemented in [65](#ux-004--whats-applied-framework-header-summaries-edits-line-edited-markers-edited-thumbnails) (`UX-004`, `UX-200`, `UX-201`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md), and [98](98-help-and-tutorials-pass-UI-NEXT.md).

### UXP-4 Mode bar

- **Definition and rules.** Any state in which a tool owns the pointer displays **one on-canvas mode bar**, top-centre in the existing overlay-pill style. Covered states: brush painting, retouch, crop draft, on-canvas text editing, Pick Focus / Cinematic Focus, and the Record layout studio.
  - **Format:** `"<Mode>: <target> · <state> — [secondary action] [Cancel] [Done/Apply ✓] (Esc)"`. Examples:
    - `"Painting: Ethereal Brush · Paint · 5% — [Show Mask] [Done] (Esc)"`
    - `"Cropping 9:16 ● — [Cancel] [Apply Crop] (⏎ · Esc)"` (`●` marks a modified draft)
  - **Mirrors, not replacements.** The bar mirrors the inspector's existing actions (including Plan 34's target bar and `Done`). The info area's Mode slot mirrors the active mode with top precedence ([UXP-6](#uxp-6-status-contract)).
  - **Survives layout changes.** Stays visible in Expand Preview (inspector hidden) and Full Screen, where the inspector exit is absent.
  - **Locks conflicting actions.** While a mode is active, file-acting transport controls (`Enhance`, `AI Clean Up`, `Save Frame`, Style Library commits) are disabled with a reason such as `"Finish painting first — Done or Esc"` or `"Apply or cancel the crop first"`. Playback is disabled too unless live playback during that mode is supported (for example, crop draft playback in `UX-059`).
  - **Explicit entry only.** A mode is entered only via an explicit verb (`Edit Crop` / `C`, `Paint on Picture` / `B`, `Start Retouching` / `H`), never by opening a disclosure or switching tab (`O-3`). Only one mode is active at a time; entering one hides any other mode's handles.
  - **No silent commit on leave (`O-4`).** Leaving a tab or switching file with a changed draft never commits silently: a prompt offers **Apply / Discard / Keep Editing**. Changing file ends already-committed per-stroke modes cleanly (such as brush painting).
  - **Passive stage-label variant.** When the stage shows something other than the current file as edited, the same top-centre slot carries a passive label with no buttons: `"Export frame · Feed 4:5 · 1080 × 1350 · padded"`, `"Original"` while holding Compare, `"Multi · 3 files"`.
  - **Never rendered.** Mode bars and passive stage labels never render into Save Frame or export.
- **Problem solved.** Brush mode persists across tabs and hides its exit when the inspector hides; Picture opens permanently in crop editing and silently commits on tab switch; opening Retouch silently commits the crop; crop Apply/Cancel hide inside a collapsed section; Export letterboxing looks like a bug.
- **Variants reconciled.** C and L proposed a top-centre canvas pill; A proposed a passive label; E and Plan 34 relied on the inspector target bar; F proposed a status-line hint plus pinned Apply/Cancel. The **canvas pill** is chosen because the inspector can be hidden while a mode remains active; the inspector bar and info-area Mode slot remain as mirrors.
- **Source reports.** `A-13`, `B-02` (Cull as a visible mode), `C-06`, `C-07`, `E-05`, `F-01`, `F-06`, `F-08`, `H-03`, `H-07`, `I-06`, `L-02`, `L-06`, `L-09`.
- **Adopted by.** Styles (brush), Picture (crop, retouch, Pick Focus, Cinematic Focus), Text (on-canvas edit), Record (layout studio and `Fix in Editor…` return pill), Export, Compare, Multi, and Full Screen (passive stage labels) — implemented in [65](#ux-005--shared-on-canvas-mode-bar-and-mode-rules) (`UX-005`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), and [74](74-export-and-batch-UI-NEXT.md).

### UXP-5 Scope and target grammar

- **Definition and rules.**
  - **Five approved scope words**, each carrying a live count at the point of action:
    1. **Current file**
    2. **Selected files (n)**
    3. **Shown files (x of y)** — files passing the active filter
    4. **Picked files (n)**
    5. **Whole folder**
  - **Action labels name target and count.** Every control that can act on more than one file says so: `"Apply to 3 selected files"`, `"Find Moments in 3 selected videos"`, `"Export Which Files: Selected files (3)"`. Any zero-count option is disabled with its reason ([UXP-9](#uxp-9-explain-the-unavailable)).
  - **One scope read-out.** Lives in the info area's Identity and Scope slots ([UXP-6](#uxp-6-status-contract)): `"Lavender · Rec.709 ● · 3 selected · 12 of 240 shown · Filtered ✕"`. The media selector keeps a compact filter chip with **Clear Filters**, which always clears every active filter.
  - **Four distinct per-file visual channels:**
    - *Current:* caption tag and outline;
    - *Selected:* tick plus count;
    - *Picked:* flag;
    - *Edited:* dot.
  - **Timeline actions name their object.** `"Delete Shot 3"`, `"Shot Speed — Shot 2 (2.00–4.40 s)"`. Escape clears selection.
- **Problem solved.** Six competing scope vocabularies (`Current`, `Selected`, `Filtered`, `Shown`, `Picked`, `Active`) govern Batch and Export; current, selected and picked share one blue encoding; one filter appears as three subsets with three Clears; timeline buttons fall back silently to whatever is at the playhead.
- **Variants reconciled.** K's vocabulary is adopted. `"Shown"` is chosen over `"Filtered"` and `"Visible"` (B, H and I already use `Select Shown` and `Add All Shown`). The read-out home is the info area under the inspector (adapted to the owner's split trays), not only the selector edge, because the selector can be hidden.
- **Source reports.** `K-03`, `A-12`, `B-04`, `B-05`, `C-08`, `C-11`, `D-03`, `D-11`, `E-12`, `H-05`, `H-12`, `I-03`, `I-05`, `I-07`, `I-09`, `I-10`, `L-11`, `L-12`.
- **Adopted by.** Media, the tray selector, Batch, Export, Workflows, Unify, Moments, Enhance, Paste Edits, Record and the timeline — implemented in [65](#ux-007--scope-vocabulary-with-live-counts-at-the-point-of-action) (`UX-007`), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), and [63](63-visual-workflow-node-editor-UI-NEXT.md).

### UXP-6 Status contract

- **Definition and rules (two split trays, settled decisions `OA-1` and `OA-2`).** The bottom bar splits at the preview/inspector column boundary. Controls and state live in separate trays with one job per zone:
  - **Preview tray (controls)** — runs under the preview column only and **ends at the preview's right edge** (its inner edge in left-biased layout, `UX-134`):
    - **Left:** **Timeline** and **Media** toggles. **Show Inspector** joins them while the inspector is hidden (Expand Preview), so all three layout regions remain recoverable from one place.
    - **Middle:** **Undo** and **Redo** plus the **last-command read-out**, naming the exact step Undo will reverse (`"Split at 0:02.4"`, `"Applied Teal & Amber"`, `"Added Freeze · 2.0 s after Shot 3"`), using the History label convention ([UXP-7](#uxp-7-reset-and-undo-grammar)). Updates on undo/redo (`"Undid: Split at 0:02.4"`) and is blank when history is empty.
    - **Right:** **`Reset UI · Jobs · History · Revert Edits`** (display rename of `Reset Edits` per [`UX-001`](#ux-001--adopt-one-interface-glossary-and-en-gb-spelling)), keeping the window reset and the file reset separated by Jobs and History, with distinct glyphs (`UX-021`).
    - *(Supersession note: TRIAGE §7's "Other reviewer disagreements" bullet placing `Reset UI` on the left beside the toggles is **superseded** by `OA-1` and must not be implemented.)*
  - **Info area (state)** — sits under the inspector and rail column, answering `"what am I looking at, and what state is it in?"` in five fixed slots (each omitted when empty):
    1. **Identity:** current filename, edited dot ([UXP-3](#uxp-3-whats-applied)) and key facts (`"Lavender · Rec.709 ● · 0:08 · 3840×2160 · HDR"` or `"RX100 V · RAW · 5472×3648"`).
    2. **Scope:** selection and filter counts (`"3 selected · 12 of 240 shown · Filtered ✕"`), with one-click `Clear Filters` ([UXP-5](#uxp-5-scope-and-target-grammar)).
    3. **Applied:** compact Edits summary line ([UXP-3](#uxp-3-whats-applied)), where each segment jumps to its tab and section.
    4. **Mode:** mirrors the active on-canvas mode bar ([UXP-4](#uxp-4-mode-bar)), plus the Automation recording badge.
    5. **Progress:** active background jobs with mini progress bar and count (`"Exporting 2 of 5 · 40%"`), clicking opens Jobs.
    - **Precedence when space is short:** `Mode > Recovery / error > Progress > Applied > Identity / Scope`. VoiceOver announcements follow the same order.
    - **Inspector hidden:** collapses into the preview tray's middle zone as a single truncated line (`Identity · Mode`).
    - **Destination tabs (Settings, Help):** shows Identity only.
    - **First-run tips** (`UX-129`) use an explicit, dismissible tip slot in the info area.
  - **Rules for both trays.** Tool hints (`"Retouch: drag across blemishes…"`) never appear in either tray — they live in the tool's own section or mode bar. Nothing survives a tab or file switch unless it is still true. The precedence and lifetime contract is enforced once in the tray inputs, never ad hoc at call sites.
- **Problem solved.** The last writer wins and stays forever: the Retouch hint leaks across Audio, Text, Batch, Settings, Help, Record and Unify; `"Added a 2.0 s freeze frame"` outlives later edits; `"Media · 6 files"` fuses a library count with a toggle; the status line suppresses the current file's name.
- **Variants reconciled.** Owner requirement 1 (`OA-1`, `OA-2`) supersedes A-08/L-09's single full-width bar and A-09's left-side `Reset UI`. Reviewers' zone, precedence, lifetime and reset-separation rules are preserved inside the two-tray geometry.
- **Source reports.** Owner requirement 1, `A-08`, `A-09`, `A-12`, `C-04`, `C-08`, `D-07`, `D-12`, `H-07`, `H-08`, `J-10`, `L-09`.
- **Adopted by.** The shell and every feature that posts status, progress or tips — implemented in [65](#ux-006--status-line-contract-zones-precedence-lifetimes-idle-identity-and-scope) (`UX-006`, `UX-200`, `UX-204`, `UX-207`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (`UX-131`, `UX-132`, `UX-021`, `UX-208`, `UX-209`, `UX-254`, `UX-285`), [66](66-transport-and-preview-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), and [98](98-help-and-tutorials-pass-UI-NEXT.md).

### UXP-7 Reset and undo grammar

- **Definition and rules.**
  - **Five unambiguous verbs:**
    - **Reset** — returns a value or group to its default.
    - **Clear** — empties content (brush strokes, a search field, active filters, a mark).
    - **Remove** — deletes an object (a style layer, a text layer, a match, a freeze).
    - **Revert Edits** — discards all edits on the current file.
    - **Reset UI** — restores window layout and each tab's starting section.
  - **Self-explanatory tooltips.** Every reset tooltip states what it restores and its reversibility (`"Reset Warmth & Tint to 0. ⌘Z restores it."`). Group resets list their members.
  - **`↺` glyph means "reset this edit to default" only.** View and filter resets use text (`"Clear Search & Collection"`).
  - **Always shown, dimmed at default (`O-21`).** Every stateful section always renders its `↺` header arrow, dimmed at default with tooltip `"Nothing to reset"` (already implemented in `146323e`; rejects the "hide at default" variant for spatial stability).
  - **One reset idiom per surface.** No in-body duplicates of a section header's `↺`.
  - **Undo notice instead of confirmation dialogs.** Destructive but undoable actions show a short-lived notice with an Undo button (`"Replaced 3 layers — Undo"`, `"Removed all text — Undo"`), never a modal confirmation. Only non-undoable resets (such as Settings resets or permanent file deletion) confirm.
  - **One undo label convention.** Menu bar, preview-tray Undo/Redo buttons, last-command read-out, and History rows all read `"Undo <Action> · <target>"` (for example `"Undo Paint · Ethereal Brush"`). One single Undo/Redo pair lives in the Edit menu.
  - **History defaults to Current File.** History names which file and tab the next Undo will act on (`"Next Undo: Mark Pick · Sony-a7IV.ARW (Media)"`); clicking an entry from another file switches preview to that file first.
- **Problem solved.** 119 reset controls rarely say what they restore; RGB has two `Reset All RGB` controls; `Reset Edits` and `Reset UI` sit side by side; Edit has two Undo pairs; History mixes multiple files under duplicate labels so Undo acts off-screen.
- **Variants reconciled.** Keeps `146323e`'s always-shown dimmed `↺` (`O-21`) over `E-10d`/`F-11`'s hide-at-default.
- **Source reports.** `K-09`, `K-13`, `A-09`, `A-11`, `C-02`, `D-07`, `E-04`, `E-10`, `G-12`, `H-05`, `I-08`, `J-13`, `L-03`, `L-07`.
- **Adopted by.** Every tab, the preview tray, the Edit menu and History — implemented in [65](#ux-008--reset-grammar-reset--clear--remove--revert-and-one-reset-control-rule) (`UX-008`, `UX-009`, `UX-016`, `UX-203`), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), and [96](96-settings-and-configuration-pass-UI-NEXT.md).

### UXP-8 Glossary and copy style

- **Definition and rules.**
  - **One approved display term per concept.** The [Glossary](#glossary-ux-001) (`UX-001`) is authoritative for every display string: rail, headings, buttons, menus, tooltips, undo/History labels, status text, palette titles, Help, tutorials, CLI help, human-readable CLI output, and docs (`README.md`, `DESIGN.md`, `CLI.md`).
  - **Identifiers stay stable.** CLI command names, `lutty.*` accessibility IDs, `ShortcutAction` enum cases, JSON fields (`segment`, `section`), Automation step names, and persisted filter values do **not** change. Every retired display term becomes a permanent Command Palette and Settings-search synonym. A static glossary check fails on new hits of retired terms in display strings.
  - **British English (`O-12`).** Use en-GB throughout all display strings: **Colour**, **Equaliser**, **Normalise**, **Centre**, **Stabilisation**, **Analyse**, **Reanalyse**, **Licences** (noun).
  - **One tooltip style sheet (`UX-003`, `O-18`):**
    - Title Case for control names;
    - Sentence case for the body;
    - At most two full sentences: sentence 1 states what the control changes (verb-first for actions, state-first for values); sentence 2 states its scope or reversibility;
    - Use `…` (Unicode ellipsis, never `...`) only on actions that open a dialog;
    - Section-header tooltips describe what the section *does* (`"Stereo Track — mute, channels and the waveform."`), never `"Expands this section."`;
    - Default display duration raised from `1.0 s` to `3.0 s`.
- **Problem solved.** Grading has five names (`Style`, `Look`, `Styling`, `Recipe`, `Preset`); five automatic tools cannot be told apart; time is sliced into six nouns; homonyms collide (`Moments`, `Framing/Fill`, `Clean Up`, `Zoom`, `Record`); Settings uses clipped abbreviations (`Keys | UI | Edit`); 204 section headers say `"Expands/Collapses this section."`.
- **Source reports.** `K-01`, `K-02`, `K-04`, `K-11`, `K-12`, `K-14`, `K-15`, `C-03`, `D-04`, `E-02`, `E-03`, `F-02`, `F-07`, `G-06`, `H-15`, `J-03`, `J-14`.
- **Adopted by.** Every display string, Help, tutorials, CLI help text and docs — implemented in [65](#ux-001--adopt-one-interface-glossary-and-en-gb-spelling) (`UX-001`, `UX-002`, `UX-003`, `UX-201`) and enforced across all fifteen other `*-UI-NEXT` plans.

### UXP-9 Explain the unavailable

- **Definition and rules.**
  - **Every disabled control or menu item carries its reason.** Inline, the reason is a caption or a parenthetical such as `"Keep Only Moments (no moments yet)"`. In a menu (which cannot render subtitles), the reason goes in the item's help tag, in the parent control's tooltip (`"Play Moments Only needs moments — run Find Moments first"`), and — when one cause blocks an entire group — in a single unselectable header line at the top of the group (`"No moments yet — Find Moments analyses sound and motion"`).
  - **One source of truth.** Enabled state and disabled reason come from the same predicate so they cannot drift; the Command Palette renders the exact same disabled-reason string.
  - **Blocking reasons link to the fix.** On primary action headers ([UXP-2](#uxp-2-primary-action-header)), the blocking reason is a clickable link that opens and highlights the section that resolves it.
  - **Hide-or-disable rule (`O-20`):**
    - Keep a control **visible and disabled** when a user would reasonably look for it there — for example, **Stabilisation** on a still (`"Video only"`, already implemented in `146323e`), Audio Pitch on a silent clip (`"This clip has no audio track"`), and `"Retime overlays with clip"` (`"No timed text"`).
    - Replace an **entire group with one explanatory line** when the object it acts on does not exist — for example, a tray audio row on a file with no audio track shows `"No audio track"` instead of four dead buttons.
  - **No dead single-item menus.** Never display a menu whose only item is disabled; empty groups are removed.
- **Problem solved.** Disabled controls never explain why across menus, Styles overflow, Moments, Export scope, Workflows Manage, Text Font and Loudness target; hide-versus-disable varies unpredictably between tabs.
- **Variants reconciled.** `D-11` hid unavailable controls; `D-06`, `A-06` and `A-11` disabled them. The rule above keeps both for their distinct cases (`O-20`).
- **Source reports.** `K-06`, `A-10`, `A-11`, `B-07`, `B-10`, `C-06`, `C-12`, `D-06`, `D-11`, `E-09`, `F-05`, `F-09`, `G-02`, `G-08`, `G-12`, `H-02`, `H-13`, `H-14`, `I-03`, `I-06`, `I-10`.
- **Adopted by.** All tabs, menus and the Command Palette — implemented in [65](#ux-010--explain-the-unavailable-one-disabled-reason-predicate-and-the-hide-or-disable-rule) (`UX-010`, `UX-204`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), [63](63-visual-workflow-node-editor-UI-NEXT.md), and [93](93-command-palette-UI-NEXT.md).

### UXP-10 Command and menu contract

- **Definition and rules.**
  - **The macOS menu bar is the complete index.** Every command appears in the menu bar with its effective shortcut. `Settings… ⌘,` sits in the app menu (`Lutty`). A **Go** menu lists every destination and opens with **Command Palette… ⌘K**.
  - **In-app menus show shortcuts and current values.** Every command item in every in-app menu displays its effective, user-remapped `ShortcutAction` binding in the trailing column (refreshed when the shortcut profile changes; unmodified single keys render as trailing text so `ShortcutRouter` keeps routing). Single-choice menus mark the current value with a `✓`.
  - **One canonical context menu per object kind**, in a stable order: thumbnail, style layer, timeline shot, text layer, Record part. Generated from the same action list as visible controls so the two cannot drift. Every visible object has one.
  - **`"⋯"` overflow menus hold secondary actions only.** Save and rescue actions never live exclusively inside an overflow menu.
  - **Shortcut scopes are visible** wherever shortcuts are listed. Tab-number shortcuts follow the rail order (`⌘1` Media … `⌘9` Export; `⌘,` Settings; `⌘?` Help).
- **Problem solved.** The Command Palette appears in no menu; `Settings…` lives in `Lutty Tools`; Edit duplicates Undo/Redo; no in-app menu displays shortcuts; right-clicking a thumbnail yields three different menus depending on location; the timeline `⋯` menu is a grab-bag; 39 commands have no shortcut (including Revert Edits and Save Frame).
- **Source reports.** `A-10`, `K-05`, `K-07`, `K-08`, `K-09`, `K-10`, `B-03`, `B-10`, `C-12`, `D-09`, `E-09`, `F-02`, `H-14`, `J-06`, `J-08`, `J-14`.
- **Adopted by.** The menu bar, every context and overflow menu, the Command Palette and Settings › Shortcuts — implemented in [65](#ux-011--menu-contract-shortcuts-shown-current-value-marked-honest-picker-contents) (`UX-011`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) (`UX-023`, `UX-024`, `UX-134`), [66](66-transport-and-preview-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md) (`UX-039`, `UX-093`), [34](34-brush-layers-adjustments-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md) (`UX-088`), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md) (`UX-123`), and [93](93-command-palette-UI-NEXT.md) (`UX-126`).

### UXP-11 Labels over glyphs

- **Definition and rules.**
  - **Closed icon-only allowlist.** Icon-only is permitted only for universal glyphs: play/pause, the eye toggle, row `"⋯"`, the `↺` reset-to-default arrow, close (`×`), and rail icons (which gain selected-tab and hover-overlay labels in `UX-017`/`UX-133`).
  - **File-acting and mode-entering controls are always titled (`O-9`).** Every control that acts on a file or enters a mode carries a permanent short text label at every width: **Enhance**, **Moments**, **Save Frame**, **AI Clean Up**, **Cull**, **Paint on Picture**, **Edit Crop**, **Start Retouching**, **Import**, **Apply To…**. Compact widths fold a labelled group into a menu before stripping text.
  - **View-only controls may stay icon-only**, provided they are grouped and their glyphs are visually distinct — no two diagonal-arrow glyphs, no two identical resets, no three grid glyphs in one row; the sparkles family appears once.
  - **Titled segmented controls (`O-15`).** Icon segmented controls use `LuttySegments`' titled variant (icon plus text): `Browse | Cull`, `Off | Isolate Voice | Reduce Voice`, and Batch Apply's `Enhance | Copied Edits | Recipe | Workflow`.
  - Generalises Plan 34 §B2 rule 6 across the whole app; enforced by a UI-tour icon-only inventory check.
- **Problem solved.** Three "magic" glyphs, two diagonal expands, two identical resets and three grid glyphs crowd the transport row; `Browse | Cull` is an unlabelled switch; Voice choice is three wordless icons; Batch's Apply picker is icon-only.
- **Variants reconciled.** `C-02` also proposed `"label until first used, then icon-only"`; rejected because chrome that mutates under the user breaks spatial memory (`O-9`, revising Plan 56's `"plain icons in a row"` and Plan 58 §2's icon-only `Browse | Cull`).
- **Source reports.** `C-01`, `C-02`, `A-01`, `A-07`, `B-02`, `E-12`, `G-04`, `H-15`, `I-08`, `I-09`.
- **Adopted by.** The transport row, shell/rail, Media, Styles (Library and Recipes), Picture, Audio (Cleanup), Batch and the Record toolbar — implemented in [65](#ux-012--labels-over-glyphs-the-icon-only-policy) (`UX-012`, `UX-205`), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), and [74](74-export-and-batch-UI-NEXT.md).

### UXP-12 Gesture grammar

- **Definition and rules.**
  - **One direct-manipulation grammar** across every interactive surface (timeline, preview canvas, Style Library tiles, Record layout studio, Unify storyboard):
    - **Click** selects;
    - **Drag body** moves (or, where objects stay ordered like video shots, teaches `"Shots stay in order; drag an edge to trim"`);
    - **Drag edge** resizes or trims;
    - **Right-click** opens the object's canonical context menu ([UXP-10](#uxp-10-command-and-menu-contract));
    - **Delete (`⌫`)** deletes the *named* selected object (`"Delete Shot 2"`, `"Delete Moment"`);
    - **Double-click** opens, focuses, or zooms — and **never destroys**;
    - **Escape** clears selection (or exits the active mode first).
  - **Canvas click precedence:** active mode → text layer → playback. Click-to-play works immediately and identically on every tab where the pointer has no other job (without today's double-click delay).
  - **Visible equivalent and once-taught cue.** Every gesture has a visible button or menu equivalent and is taught once in an empty-lane hint or tooltip. Moments' existing drag-resize (`MomentsLane.swift:438`) is the model.
  - **Hidden modifier gestures documented or retired.** Plain scroll changing Preview Speed (`Viewer.swift:270-299`) is named in the speed tooltip or moved behind `⌥`; Style tile double-click/scroll gestures become visible (`UX-048`).
- **Problem solved.** On the timeline, double-click deletes a shot, right-click splits, and nothing on screen says so; shot edges cannot be dragged to trim; Style tiles replace, stack or set strength via gestures hidden in tooltips; canvas click-to-play is delayed and works on one tab only.
- **Source reports.** `D-01`, `D-02`, `D-10`, `B-03`, `C-10`, `E-04`, `G-09`, `H-04`, `H-12`.
- **Adopted by.** The timeline, preview canvas, Styles tiles, Picture retouch/crop, Text overlays, Record layout studio and Unify storyboard — implemented in [65](#ux-013--gesture-grammar-for-direct-manipulation) (`UX-013`, `UX-203`, `UX-207`), [66](66-transport-and-preview-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), and [68](68-unify-tab-UI-NEXT.md).

### UXP-13 Preview truth

- **Definition and rules (view vs output).**
  - **View controls never edit, and edits are never disguised as view.** Viewer Zoom (`Zoom to Fit` / `Actual Size`) is cleanly separated from `Crop Scale` and `Max Crop-In`; `Preview Speed` (viewing rate) is separated from `Shot Speed` (exported retime).
  - **Visible Compare control.** A dedicated, always-discoverable hold-to-Compare control (`UX-029`) shows the unedited frame with a passive `"Original"` stage label ([UXP-4](#uxp-4-mode-bar)).
  - **Side-effect-free hover and focus previews.** Hovering or keyboard-focusing a Style tile, Text preset (`Add Text` tile) or Unify template previews it on the user's current frame through the same renderer as export — creating no undo step, no Automation record, and no playhead/selection change (`UX-016`).
  - **Thumbnails reflect edits** ([UXP-3](#uxp-3-whats-applied)); Style Library tiles show the user's current frame with the sample scene only as a rendering fallback (`O-13`).
  - **Stage labels name non-standard stage modes** ([UXP-4](#uxp-4-mode-bar) passive variant).
  - **Readouts state their basis.** `"Fit"` versus `"100% (actual pixels)"` (never formatting Fit as bare `"100%"`), and `"Source"` versus `"Output"` audio waveforms.
  - **Invariant:** Preview and export render the same pixels; mode bars, guides, compare labels and overlays never render into export or Save Frame.
- **Problem solved.** `"Zoom"` means three things; Viewer `100%` means Fit; there is no visible before/after control; Style tiles show a sample scene; Text presets must be added before judging; two unlabelled waveforms disagree; Export letterboxing looks like a render bug.
- **Source reports.** `A-13`, `C-05`, `C-11`, `E-07`, `F-02`, `G-07`, `G-08`, `H-10`, `H-11`, `I-06`, `L-10`, `L-11`.
- **Adopted by.** Preview/transport, Styles, Picture, Audio, Text, Record, Unify and Export — implemented in [65](#ux-016--preview-before-commit-and-an-undo-notice-instead-of-a-confirm) (`UX-016`), [66](66-transport-and-preview-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), and [74](74-export-and-batch-UI-NEXT.md).

### UXP-14 Learn in place

- **Definition and rules.**
  - **Empty states teach.** Every empty lane, list, section and tab explains what belongs there and offers the first action or matching tutorial (for example, the empty Moments lane: `"Moments mark the parts to keep. Find Moments suggests them; M adds one around the playhead (2 s before, 3 s after)."`).
  - **Sections link to help.** Each inspector section provides an in-context link to its tutorial or reference topic.
  - **Timely tips.** TipKit tips appear once at the moment a feature becomes relevant and can be turned off in Settings.
  - **First run.** A dismissible first-run checklist (`Start Here`) and a dedicated tip slot in the info area (`UX-129`).
  - **One shared search index** serves the Command Palette (`⌘K`), Settings search and Help search (`UX-126`), including all retired glossary terms as synonyms.
- **Problem solved.** There is no onboarding; Help holds tutorials only with no search; Settings has no search; the default tooltip vanishes after 1.0 s; feature discovery relies on aimless clicking.
- **Source reports.** `A-02`, `B-01`, `D-10`, `G-12`, `H-09`, `J-02`, `J-08`, `J-09`, `J-10`, `J-11`.
- **Adopted by.** Help, Settings, the Command Palette, and every empty lane, section and tab — implemented in [65](#ux-204--progress-empty-error-and-stale-states-follow-one-contract) (`UX-204`), [67](67-media-library-and-culling-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md), [93](93-command-palette-UI-NEXT.md), and [98](98-help-and-tutorials-pass-UI-NEXT.md).

### UXP-15 Destination-first output

- **Definition and rules.**
  - **One `"where is this going?"` vocabulary** links Picture's aspect choice, Export presets, Safe-Zone Guides, Unify Format and Record output. Destinations carry the same human names everywhere: **Original**, **Instagram Feed 4:5**, **Instagram Reel/Story 9:16**, **YouTube 16:9**, **Square post**, etc.
  - **Picture leads with destinations** before bare numeric ratios.
  - **No silent cross-tab mutation.** Picture never silently alters the Export preset, and Export never silently alters a saved crop.
  - **Explicit crop/preset reconciliation in Export.** Export always states the relationship and offers a one-click remedy: `"Using your saved 9:16 crop — Edit in Picture"`, or `"Crop 9:16 meets preset 4:5: [Use Reel 9:16] [Pad] [Recrop]"`.
  - **Repeat-last actions name their payload:** `"Quick Export: Feed 4:5"`.
  - **One global Safe-Zone Guide (`O-11`).** A single view-only setting (`Default: Off`), surfaced identically in Picture › Crop & Framing › Guides, Text, Export › Output Settings › Framing and the View menu.
- **Problem solved.** Making a Reel spans three tabs (bare 9:16 tile in Picture, guide in Viewer, preset plus Framing/Fill in Export); a 9:16 crop meets a Feed 4:5 preset with watermarks straddling the matte; Quick Export invites mode errors.
- **Source reports.** `F-04`, `F-05`, `F-07`, `G-11`, `H-13`, `I-02`, `I-04`, `I-05`, `I-06`, `I-11`, `I-12`, `L-10`.
- **Adopted by.** Picture, Export, Batch, Text (safe zones), Unify (Format) and Record (output format) — implemented in [69](69-picture-tab-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), and [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md).

### Pattern dependencies

[UXP-8](#uxp-8-glossary-and-copy-style) (glossary and copy style) and [UXP-6](#uxp-6-status-contract) (two-tray status contract) land first, because nearly every other pattern emits labels, tooltips, or status text. [UXP-3](#uxp-3-whats-applied), [UXP-4](#uxp-4-mode-bar), [UXP-5](#uxp-5-scope-and-target-grammar), [UXP-7](#uxp-7-reset-and-undo-grammar) and [UXP-9](#uxp-9-explain-the-unavailable) are shared SwiftUI/Core components built next in Plan 65. [UXP-1](#uxp-1-disclosure-ladder), [UXP-2](#uxp-2-primary-action-header) and [UXP-11](#uxp-11-labels-over-glyphs) are layout and labelling contracts enforced per tab. [UXP-10](#uxp-10-command-and-menu-contract), [UXP-12](#uxp-12-gesture-grammar), [UXP-13](#uxp-13-preview-truth), [UXP-14](#uxp-14-learn-in-place) and [UXP-15](#uxp-15-destination-first-output) are applied primarily within the owning area plans once Plan 65's helpers exist.

## Glossary (UX-001)

One approved display term per concept across every UI string (rail, headings, buttons, menus, tooltips, undo and History labels, status text, palette titles, Help, tutorials, CLI help, human-readable CLI output, and docs). **Identifiers stay stable:** CLI command names, `lutty.*` accessibility IDs, `ShortcutAction` enum cases (`.detectShots`, `.openSegmentSpeed`), JSON fields (`segment`, `section`), Automation step names, and persisted filter/sort values do not change. **British English (`O-12`)** applies throughout all display strings: **Equaliser**, **Colour**, **Normalise**, **Centre**, **Stabilisation**, **Analyse**, **Reanalyse**, and **Licences** (noun).

### Approved display terms

| Concept | Approved display term | Retire (display strings) | Basis |
|---|---|---|---|
| Named look (Styles tab) | **Style**; the stack is **Style Layers** | Look as a noun; "look adjustments" | K-01, E-03 |
| Grading sliders | **Adjustments** | Style Controls; "Picture" meaning sliders | E-03 |
| Saved slider snapshot | **Custom Style** | — | E-03 |
| Saved source/input bundle | **Recipe** | Recipe for grading or output | K-01 |
| Output specification | **Preset** (Export and Batch only) | Preset for grading, audio EQ, or text | K-01, G-08 |
| Unify prebuilt bundle | **Template** | Style (Unify section) | O-7, K-01 |
| Whether a Unify template grades | **Grading** (section & picker: `"Use the template's grading"` / `"Keep each file's edits"`) | Look (section), Styling | O-7, K-01 |
| Unify output | **Reel**; opening still **Reel Cover**; Instagram preset `"Instagram Reel"` | Storyboard (heading), `"video"` as output noun, Poster for video cover | O-7, K-14 |
| Unify options file | **Reel Settings** | Reel Recipe | K-01 |
| Unify inputs | **files** (`Files`, `Trim Each File`, `File Audio`, `Longest File`) | Clips, Clip trim, Clip audio | K-04 |
| Recorded edit sequence | **Workflow**; recording verb **Record Steps** | Automation in user text; Record Workflow | O-19 |
| File-wide one-press fix | **Enhance** | — | O-6 |
| Slider auto-set | **Auto Adjust**; per control **Auto \<Control\>** (`Auto Contrast`, `Auto Warmth`); `"Everything Auto Adjust Can Set"` | bare Auto; `"All Supported Controls"` | O-6, K-02 |
| Pre-adjustment normalisation | **Normalise Source** (values: `Folder Default` / `Exposure & White Balance` / `Colour Only` / `Tone Only` / `Off`) | Source Auto; Auto Color / Auto Tone | O-6, E-02 |
| Learned personal offsets | action **Remember My Tweaks**; value `"Auto Adjust + my tweaks"`; settings group **Remembered Tweaks** | Make This My Auto, My Auto, `"+ mine"` | O-6 |
| Colour-input interpretation | **Input Profile** | bare Input | O-6 |
| Log conversion LUT / log curve | **Conversion** / **Base Contrast** | Input Style / Log Rendering | E-03 |
| Warmth and Tint pair | **Warmth & Tint** | Temperature; "color temperature" | K-02 |
| Editing target | **Whole Image** (`"the whole picture"` in prose) | `"Picture"` except for the Picture tab | K |
| Timeline piece | **Shot** (`"Shot 3"`, `"Shot 2 · detected"`); **Delete Shot**, **Remove Cut**, **Detect Shots** | Section, Segment (IDs/JSON keep `segment`/`section`) | O-2, D-04 |
| Held frame | **Freeze** (`"Freeze · 2.0 s"`), its own unnumbered kind; command **Freeze Frame**; popover `"Freeze · after Shot 3"` | `"Shot 4, Freeze Frame"` | O-2, D-07 |
| Retime vs viewing rate | **Shot Speed** (exported) / **Preview Speed** (view-only) | Segment Speed; Playback speed | O-2, D-06, C-03 |
| Shot Speed pitch mode (silenced) | **Silent** (also labels the silent audio span under a Freeze) | `Mute` as a Shot Speed pitch value | UX-075, UX-085, UX-086 |
| Ripple delete | **Close Gap (Ripple)**; kept gap `"Gap · 2.4 s"` | bare Ripple | D-08 |
| Inspector group | **section** | `"Expands/Collapses this section."` as tooltip | O-2, UX-003 |
| Layout region | **Inspector**; **Hide Inspector / Show Inspector** | Expand Preview as the name for hiding (icon kept) | O-10 |
| Suggested highlight | **Moment**; **Clear Suggested Moments**; filter **Has Moments** | Suggestion; moment ranges | K-04, K-14 |
| Still from video | **Save Frame / Copy Frame** | Grab Frame | K-04 |
| Cull rank | **Score** (including Sort) | Interest | K-08 |
| User marks | **Pick / Reject / Unmarked**; action **Clear Mark**; **Mark filter** | `"Unmarked"` as an action | K-15 |
| Automatic quality flags | **Issue filter**: `Sub-second` / `Duplicate` / `Blurry or Utility` | Flag; Accidental; Too Short | K-08 |
| File scope (which files) | **Current file · Selected files (n) · Shown files (x of y) · Picked files (n) · Whole folder**; **Select Shown**; **Clear Filters** | Current/Selected/Filtered/Picked Media; Entire Folder; Active; Current Item; clip/item for file | UXP-5, K-03 |
| Record layout object & slots | **Part** (`Hide Part`, `Part Order`); slots **Content**, **Screen**; borders **Frame** | Layer (in Record); Secondary; `"Screen / Focus"` | K-14, H-15 |
| Record sub-page in menus | **Record › Composite** (in top-level menus) | bare `"Composite"` in top-level menus | K-14 |
| Generative edit vs audio fix | **AI Clean Up** (generative) / **Cleanup** (audio tab only) | bare Clean Up | K-14 |
| Audio level & EQ | **Loudness**; **Equaliser** (curves: **More Curves**, not Presets); **Mute Audio** | Level; Equalizer; Mute Track | G-02, O-12, UX-075 |
| Text starter section & groups | **Add Text** (groups: **Titles**, **Captions & Labels**, **Watermarks**) | Text Presets; `"Text"` as a subgroup inside Text | UX-077, K-01 |
| Shape mismatch in Export | **Fill Frame (crop) / Fit Whole Picture / Blurred Backdrop / Matte Colour**; picker **When Shapes Differ** | bare `Framing` and `Fill` picker names | K-14 |
| Viewer vs crop magnification | **Zoom to Fit / Actual Size** (view) vs **Crop Scale** (edit) | Fit Preview; Scale; `"Zoom"` for crop | K-14, F-02 |
| Stabilisation crop limit | **Max Crop-In** | Max Zoom | UX-060 |
| Guides | **Composition Guide** (`Broadcast Margins`) vs **Safe-Zone Guide** (one global view setting) | Overlay Guide; Safe Area | UX-065, UX-117 |
| Where processing runs | **On-Device** / **Cloud** (`Cloud · OpenRouter`) | bare `"local"`, `"AI"`, `"ML"`, `"On-device · Vision"` | UX-201 |
| Reset verbs | **Reset** (to default) · **Clear** (empty content) · **Remove** (delete object) · **Revert Edits** (whole file) · **Reset UI** (window & starting sections) | Reset Edits; Clear Match; Reset for emptying; Restore | UXP-7, K-13 |
| Empty / inherited choice | **Any** (filter) · **Off** (disabled) · **None** (no object) · **Folder default / Preset default** (inherit) · **Match source** | bare Automatic; None for Off | K-15 |
| Settings sections | **Interface · Editing · On-Device Models · AI Generation · Shortcuts** | Keys, UI, Edit, Models, AI; `"UI Settings"` | J-03, J-14 |
| Help items & menu | **Start Here**; **Last Tutorial**; **Search Shortcuts & Profile**; menu **Lutty Help** | Feedback; Search & Profile; Lutty Tutorials | J-08, J-14 |
| British English spelling | **Equaliser**, **Colour**, **Normalise**, **Centre**, **Stabilisation**, **Analyse**, **Reanalyse**, **Licences** (noun) | Equalizer, Color, Normalize, Center, Stabilization, Analyze, Licenses | O-12, K-12 |

### Retired terms and palette synonyms

Every retired term remains indexed permanently in the Command Palette (`⌘K`) and Settings search (`UX-001`, [93](93-command-palette-UI-NEXT.md) `UX-126`) so users migrating from earlier versions or other editors still reach the right control on the first keystroke:

| Retired or foreign term(s) | Maps to (approved term) | Target destination |
|---|---|---|
| `Look`, `Look adjustments`, `Style Controls`, `Picture controls` | **Style** / **Adjustments** | Styles › Style Library / Adjustments |
| `Source Auto`, `Auto Color`, `Auto Tone` | **Normalise Source** | Styles › Source & Recipes |
| `Auto` (bare), `All Supported Controls` | **Auto Adjust** | Styles › Adjustments |
| `Make This My Auto`, `My Auto`, `My Auto Adjust`, `+ mine` | **Remember My Tweaks** / **Remembered Tweaks** | Styles › Adjustments; Settings › Editing |
| `Input Style`, `Log Rendering`, `Input` (bare) | **Conversion** / **Base Contrast** / **Input Profile** | Styles › Source & Recipes |
| `Temperature`, `Color temperature` | **Warmth & Tint** | Styles › Adjustments › Colour |
| `Segment`, `Section` (timeline), `Segment Speed` | **Shot** / **Shot Speed** | Timeline |
| `Playback speed` | **Preview Speed** | Transport |
| `Mute` (in Shot Speed) | **Silent** | Timeline › Shot Speed › Audio Pitch |
| `Ripple` (bare) | **Close Gap (Ripple)** | Timeline |
| `Grab Frame` | **Save Frame** / **Copy Frame** | Transport / Media menu |
| `Suggestion`, `Moment ranges` | **Moment** / **Has Moments** | Moments lane / Media filter |
| `Interest` (sort), `Flag` (filter), `Accidental`, `Too Short` | **Score** / **Issue filter** (`Sub-second`, `Duplicate`, `Blurry or Utility`) | Media › Search & Filter / Cull |
| `Current Media`, `Selected Media`, `Filtered Media`, `Picked Media`, `Entire Folder`, `Active`, `Current Item` | **Current file** / **Selected files** / **Shown files** / **Picked files** / **Whole folder** | Export / Batch / Media scope |
| `Expand Preview` (as hide-inspector name), `Fit Preview` | **Hide Inspector** / **Zoom to Fit** | View menu / Transport |
| `Scale` (Geometry), `Max Zoom` (Stabilisation) | **Crop Scale** / **Max Crop-In** | Picture › Crop & Framing / Stabilisation |
| `Overlay Guide`, `Safe Area` | **Composition Guide** (`Broadcast Margins`) / **Safe-Zone Guide** | Picture › Guides / View menu |
| `Level` (Audio), `Equalizer`, `Mute Track`, `Remove Audio` (trash) | **Loudness** / **Equaliser** / **Mute Audio** | Audio tab / Timeline audio menu |
| `Text Presets` | **Add Text** | Text tab |
| `Reset Edits`, `Clear Match`, `Restore` | **Revert Edits** / **Remove Match** / **Reset** | Preview tray / Inspector resets |
| `Clean Up` (bare) | **AI Clean Up** (generative) / **Cleanup** (audio) | Transport / Media › AI / Audio › Cleanup |
| `Automation`, `Record Workflow` | **Workflow** / **Record Steps** | Batch › Workflows |
| `Storyboard` (Unify), `Reel Recipe`, `Look` / `Style` (Unify), `Clips` (Unify), `Poster` | **Reel** / **Reel Settings** / **Template** / **Grading** / **Files** / **Reel Cover** | Unify tab |
| `Layer` (Record), `Secondary`, `Screen / Focus` | **Part** / **Content** / **Screen** / **Frame** | Record › Capture / Composite |
| `Keys`, `UI`, `Edit`, `Models`, `AI`, `UI Settings` | **Shortcuts** / **Interface** / **Editing** / **On-Device Models** / **AI Generation** | Settings |
| `Lutty Tutorials`, `Feedback`, `Search & Profile` | **Lutty Help** / **Last Tutorial** / **Search Shortcuts & Profile** | Help tab & menu |
| `Color`, `Normalize`, `Center`, `Stabilize`, `Analyze`, `License` | **Colour**, **Normalise**, **Centre**, **Stabilisation**, **Analyse**, **Licences** | All UI & search queries |

---

## Disclosure ladder (UX-014)

Every tab follows the three-level [UXP-1 Disclosure ladder](#uxp-1-disclosure-ladder). On a tab's first visit and after **Reset UI** (`O-1`), exactly its **Level 0 starting section** opens; all other sections start collapsed with their [UXP-3](#uxp-3-whats-applied) summary. Later user open/closed choices are persisted per tab. Tutorial reveals, Command Palette jumps (`openInspectorSection`), Enhance's `"open the owner"`, and problem badges (for example, a mis-decoded source or missing permission) override the collapsed state when triggered.

| Tab | Level 0: starting section | Level 1: opened once by state | Level 2: one named step |
|---|---|---|---|
| **Media** | **Library**: `Open Folder…` / `Add Files…` / `Import from Photos` and the catalogue; `Search & Filter` closed | Own folder → catalogue sorted by Capture Date, grouped by Day (`O-16`), `"N of M shown"`; first `⌘`-click → **Selection** with count; entering Cull → **Cull** section with `Pick` / `Clear Mark` / `Reject` | More filters, burst grouping, Moments analysis, Info, Grid size; **AI Generation** (header switch; `Task` and `Prompt` open) |
| **Styles** | **Style Library** (`Original` ticked, concise usage hint, live tiles of the user's current frame) | Style applied → `Style Layers` header summary; `Auto Adjust` → `Light` and `Colour` groups and Method row; layer selected → `Layer` and `Mask` sections | `RGB` and `Detail` groups, per-slider Auto, `Match To…`, `Source & Recipes` internals, Shot Match |
| **Picture** | **Crop & Framing** (calm: destinations strip, `Auto Frame`, `Edit Crop`; no handles or grid) | `Edit Crop` (`C`) → handles, mode bar, `"Keeping W × H"`, `Crop Scale`, guides, Apply/Cancel; destination other than Original → Safe-Zone Guide, Saved Crops | `Perspective & Lens` body, `Start Retouching` (`H`), `Depth Effects` fine-tune, `Stabilisation` detail (disabled on stills: `"Video only"`) |
| **Audio** | **Loudness** (`Normalise`, target, source LUFS, `Trim`) | `Normalise` turned on → target picker and meter; `Cleanup` opened → Denoise anchors, titled Voice (`Off \| Isolate Voice \| Reduce Voice`), `Reduce Rumble`; `Equaliser` → four task curves | `Show Bands…`, `Edit Channels Separately`, `Match To…` sheet, `Waveform` |
| **Text** | **Add Text** (`Titles` / `Captions & Labels` / `Watermarks`, previewed on hover/focus; `Font` below, disabled with `"Font — add or select text first"` until a layer exists) | Layer added or selected → inline editor (`words` focused with default selected, `Size`, `Opacity`, alignment, `Insert Token`), `Font` enabled, timing on video | `Adjust Text…` (colour, exact position, background, Start/End), Safe-Zone Guide |
| **Record** | **Permissions** while any required access isn't granted, else **Sources** while empty; readiness header with `● Record ⌘↩` pinned above all sections | Sources allowed → `Save To` summary, `Background & Content`, layout picker; after first take → `Review` | `Customise Layout…` (Layout Studio), advanced `Formats`, cue keys in `Settings › Shortcuts` |
| **Unify** | **Template** (four starter tiles); pinned `Export Reel…` finish line (disabled with `"Add media to export"` while empty); empty stage offers `Add All Shown (n)` | First file added → storyboard, `More Templates…`, `Titles`, `Format` summary and orientation suggestion | `Pacing`, `Transitions & Motion`, `Grading Strength`, audio detail, `Format` detail, Workflows/Recipes behind `Reel ⋯` |
| **Batch** | **Selection** while empty (`"0 selected"`, `Select Shown`, `Clear`) | Selection made → `"Apply to N"`, `Photo \| Video` export summary, `Make Reel` | `Export Set` and `Carousel` modes, `Match Audio` sheet, `Match To Still` |
| **Export** | **Export Presets** (current media kind, `Social` expanded); `Export` primary action header pinned with live consequence line | After first export → `Quick Export` naming its payload (`"Quick Export: Feed 4:5"`), `Recent`, queue; social preset → `Framing` group | Custom format and codec, `Export Set` editing, saved-preset management, `Post Notes`, EXIF/GPS/DPI |
| **Workflows** | **Record Steps** (while no workflow exists) | Steps recorded → `Workflow`; saved workflows → `Run Workflow` pinned with live scope | `Import/Export`, `Manage`, Graph view |
| **Settings** | **Interface › Appearance**, with search box visible at the top | Last visited section restored; `"Changed only"` filter once any override exists | `Editing`, `On-Device Models`, `AI Generation`, `Shortcuts`, `Advanced` disclosures, Export/Import Settings |
| **Help** | **Start Here** first-run checklist and **Tutorials** (Video and Photo first) | Resume card, completion ticks, `Last Tutorial` after a completion | By-job groups, Reference, unified search results |
| **Updates** | **What's New** card (changes since last seen) | — | Release History |

## Items

All twenty-four items assigned to `[65]` (`UX-001`–`UX-016` from the v0.10.0 UX reviews, and `UX-200`–`UX-207` from the `-NEXT` plan and Plan 97 absorption scan).

### UX-001 — Adopt one interface glossary and en-GB spelling

- **Sources:** `K-language-menus-01`, `K-language-menus-04`, `K-language-menus-14`, `K-language-menus-15`, `E-styles-03`, `H-record-unify-15`, `J-settings-help-14` (part: naming), `J-settings-help-03` (part: Settings names), `D-timeline-04` (part: noun decision) · **Also from plans / OPEN_ISSUES:** `plan54-media-surfaces`, `plan97-§2-words`, `plan83-display-size-safe-area`, `plan86-reel-cover-selection`, `plan93-risks-naming` · **Evidence:** two `"Shot 4"` labels at `ax/complex-video-timeline-edited.txt:52,56`; `"Storyboard"` heading in `ax/video-unify.txt`; retired `"Style Controls"` at `PicturePanel.swift:113,119`; undo label `"Change Input Style"` at `Workspace.swift:1755`; `"Keys | UI | Edit"` at `LuttySettingsPanel.swift:16-46`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §2 "Words" and Deliverable 4; [Plan 62](62-visual-nle-timeline-UI-NEXT.md); [Plans 70/71](70-unify-auto-edit-and-parts.md).
- **Pattern:** [UXP-8 Glossary and copy style](#uxp-8-glossary-and-copy-style).
- **Severity:** major · **Effort:** L.
- **Experience change:**
  - Make the [Glossary](#glossary-ux-001) the single authority for every user-facing display string: rail, section headings, buttons, menus, tooltips, undo/History labels, status text, Command Palette titles, Help, tutorials, CLI help, human-readable CLI output, and docs (`README.md`, `DESIGN.md`, `CLI.md`).
  - Apply British English (`O-12`) everywhere in display strings: **Equaliser**, **Colour**, **Normalise**, **Centre**, **Stabilisation**, **Analyse**, **Reanalyse**, and **Licences** (noun).
  - Qualify homonyms at the label (`K-14`): `"Has Moments"` filter; `"AI Clean Up"` (generative) vs `"Cleanup"` (Audio tab); `"Audio Noise Reduction"` in Unify; `"Beat-sync any template"` / `"Wipe any template"`; `"Open in Record › Composite"`; `"Silent"` for the Shot Speed pitch mode and audio span under a Freeze; `"Add Text"` for Text's starting section (`Preset` stays output-only).
  - Standardise state words (`K-15`): checkmarked nouns in the menu bar; icon-button tooltips stating action and state (`"Hide Part (shown)"`); empty choices restricted to `Any`, `Off`, `None`, `Folder default`, `Preset default`, and `"Match source"` (retiring bare `"Automatic"` where a basis can be named).
  - Reserve `"section"` for inspector sections only (`O-2`); use **Shot** for timeline pieces and **Freeze** as its own unnumbered kind.
  - Register every retired term permanently in the Command Palette and Settings search synonyms table (see [Retired terms and palette synonyms](#retired-terms-and-palette-synonyms)).
  - Coordinate Unify rows (`Template`, `Grading`, `Reel`) with the Unify thread (`O-7`).
- **Code anchors:** `../Sources/LuttyApp/PicturePanel.swift` (retired `"Style Controls"` lines 113, 119), `../Sources/LuttyApp/Workspace.swift` (`"Change Input Style"` line 1755), `../Sources/LuttyApp/LuttySettingsPanel.swift` (`Keys | UI | Edit` lines 16–46), `../Sources/LuttyApp/CommandPalette.swift` (synonym registry), `../Sources/LuttyCore/TutorialGuide.swift`, `../Scripts/` (new glossary lint script).
- **CLI, Automation and undo:** Display strings only. Keep all `lutty.*` IDs, `ShortcutAction` enum cases (`.detectShots`, `.openSegmentSpeed`), CLI commands, JSON fields (`segment`, `section`), Automation step names, and persisted filter/sort/mark values unchanged. Human-readable CLI text (`timeline inspect`, CLI `--help`) adopts the glossary; update text-matching `cli_parity` fixtures and verify tutorial step titles pass `tutorial check` ([98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Glossary lint script scans Swift display strings, tutorials, Help, and docs with an explicit allowlist and fails on any new occurrence of a retired term or US spelling.
  - Searching any retired term in the Command Palette (`⌘K`) or Settings search resolves to its approved target.
  - No display string in the captured UI tour contains `"Style Controls"`, `"Source Auto"`, `"Grab Frame"`, `"Segment Speed"`, `"Equalizer"`, `"Color"`, or `"Normalize"`.

---

### UX-002 — Name the automatic tools apart (Enhance, Auto Adjust, Normalise Source, Remember My Tweaks, Input Profile)

- **Sources:** `K-language-menus-02`, `E-styles-02` · **Also from plans / OPEN_ISSUES:** `plan93-what-it-searches` · **Evidence:** AX tooltips for Source Auto, Make This My Auto and Enhance; Auto Options at `StylesPanel.swift:489-503`; Source Auto picker at `StylesPanel.swift:324-327`; `"Picture"` misnomer in `WorkspacePersonalAuto.swift:342,384,389,403`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §2; [Plan 90](90-one-press-enhance-LATER.md); [Plan 92](92-personal-auto-LATER.md); [Plan 93](93-command-palette-UI-NEXT.md).
- **Pattern:** [UXP-8 Glossary and copy style](#uxp-8-glossary-and-copy-style).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Keep all five automatic mechanisms intact, giving each a distinct scope-revealing display name (`O-6`):
    1. **Enhance** — stays the file-wide one-press bundle in the transport (step names follow [66](66-transport-and-preview-UI-NEXT.md) `UX-028`).
    2. **Auto Adjust** — replaces bare `"Auto"` in Styles. Per-slider items read `"Auto Contrast"`, `"Auto Warmth"`, etc. In Auto Options, `"All Supported Controls"` becomes `"Everything Auto Adjust Can Set"`, `"Temperature (Warmth & Tint)"` becomes `"Warmth & Tint"`, and `"color temperature"` leaves the tooltip.
    3. **Normalise Source** — replaces `"Source Auto"`, with effect-stating values: `Folder Default` / `Exposure & White Balance` / `Colour Only` / `Tone Only` / `Off`.
    4. **Remember My Tweaks** — replaces `"Make This My Auto"`. The `"+ mine"` badge and Auto Adjust value read `"Auto Adjust + my tweaks"`; `"Update to Current My Auto"` becomes `"Update Remembered Tweaks"`; `Settings › Editing`'s My Auto group becomes **Remembered Tweaks**.
    5. **Input Profile** — replaces bare `"Input"` and gains an O-18 tooltip.
  - Add one cross-reference sentence to each main tooltip, e.g. `"Enhance runs Normalise Source and loudness on the whole file; Auto Adjust only sets the sliders you see."`
  - While source normalisation is active, show a one-line readout under Auto Adjust explaining why the picture shifted without slider motion: `"Source normalised (+0.2 EV) — change in Source & Recipes"` (reusing `StylesPanel.swift:337`).
  - Update personal-auto notices in `WorkspacePersonalAuto.swift:342,384,389,403` to say `"Adjustments"` rather than `"Picture"`.
- **Code anchors:** `../Sources/LuttyApp/StylesPanel.swift` (Source Auto picker lines 324–327, normalisation note line 337, Auto Options lines 489–503), `../Sources/LuttyApp/PersonalAutoControls.swift`, `../Sources/LuttyApp/WorkspacePersonalAuto.swift` (notices lines 342, 384, 389, 403; undo label line 477), `../Sources/LuttyApp/EnhancePresentation.swift`, `../Sources/LuttyApp/CommandPalette.swift` (synonyms `"Make This My Auto"`, `"My Auto"`, `"My Auto Adjust"`, `"Source Auto"`).
- **CLI, Automation and undo:** Display strings only. CLI `grade auto`, `auto bias`, `AutoMode` enum values and stored per-folder settings do not change. Add one mapping sentence in `CLI.md` linking the five UI names to their CLI counterparts; update Undo/History labels (e.g. `"Remember My Tweaks"` at `WorkspacePersonalAuto.swift:477`), `README.md:64,66`, and tutorials.
- **Acceptance checks:**
  - All five tools render their approved names in Styles, Transport, Settings › Editing, History, and tooltips, with cross-referencing tooltips.
  - Activating Normalise Source displays `"Source normalised (…) — change in Source & Recipes"` beneath Auto Adjust.
  - Searching `"Source Auto"`, `"Make This My Auto"`, or `"My Auto"` in `⌘K` finds the renamed actions.

---

### UX-003 — Tooltip style sheet and teaching tooltips (section headers, scope pickers, duration)

- **Sources:** `K-language-menus-11`, `K-language-menus-12`, `J-settings-help-10` (part: tooltip duration) · **Also from plans / OPEN_ISSUES:** `plan97-§2-words`, `plan97-§7-hover`, `plan98-in-place-help-tooltips` · **Evidence:** 204 `"Expands/Collapses this section."` pairs in `ax/`; empty `detail` on Media scope and Mute Audio in `ax/00-launch.txt`; `1.0 s` default duration at `SettingsRegistry.swift:351-359`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §2 "Words" (amended by `O-18`); [Plan 98](98-help-and-tutorials-pass-UI-NEXT.md) "Tooltips on every control"; [Plan 96](96-settings-and-configuration-pass-UI-NEXT.md) (`tooltips.duration`).
- **Pattern:** [UXP-8 Glossary and copy style](#uxp-8-glossary-and-copy-style).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Publish a one-page tooltip style sheet in `DESIGN.md` and sweep all ~894 tooltips against `O-18`:
    1. **Form:** Control name in **Title Case**, followed by a **sentence-case** body of at most two full sentences — sentence 1 states what it changes (verb-first for actions, state-first for values), sentence 2 states its scope or reversibility (`"Mutes this clip in the export. The source file is untouched."`). Use Unicode `…` only on titles of actions opening a dialog (never `...`); apply en-GB spelling (`UX-001`).
    2. **Section headers:** Stop saying `"Expands/Collapses this section."`. Replace with a one-line contents summary (`"Stereo Track — mute, channels and the waveform."`), keeping expanded/collapsed state in the accessibility value.
    3. **Fill silent bodies (priority order):** first scope and output pickers (`Export Which Files`, `When Shapes Differ`, `Grading`, `Input Profile`, `Sort`, `Group by`); then silent sliders (EQ bands, Denoise, Unify durations, Grading Strength, Record Opacity/Frame, Shot Speed, Texture) and icon buttons (`Mute Audio` stating export scope, Timeline `⋯`, `Zoom to Fit`).
    4. **Structured blurbs:** AI model blurbs use `"provider · relative cost/speed · best for"`; media thumbnail tooltips lead with mark and Cull score.
    5. **Case fixes:** `Noise Reduction`, `End Card`, `Aspect Ratio`, `Reset Solid Border`.
    6. **Display duration:** Raise the `SettingsRegistry` default for `tooltips.duration` from `1.0 s` to `3.0 s` (leaving existing user overrides untouched).
    7. **Accessibility & lint:** Each picker exposes one combined accessibility element rather than a separate label and chevron; the UI tour fails when any interactive control outside an explicit allowlist (colour swatches, font names) has an empty tooltip body.
- **Code anchors:** `../Sources/LuttyApp/OptionTooltip.swift` (`OptionTooltip`), `../Sources/LuttyApp/LuttyDisclosure.swift` (section header tooltip), `../Sources/LuttyApp/EditorControls.swift` (`LuttyPicker` AX element grouping), `../Sources/LuttyCore/Settings/SettingsRegistry.swift` (`tooltips.duration` lines 351–359).
- **CLI, Automation and undo:** Tooltip bodies double as VoiceOver `accessibilityHint(detail)` and must stay natural when spoken. `tooltips.duration` is an app preference outside undo and Automation. No CLI command changes; CLI `--help` text follows the same en-GB sweep.
- **Acceptance checks:**
  - Zero occurrences of `"Expands this section"` or `"Collapses this section"` in `ax/` dumps from the UI tour.
  - UI tour tooltip lint reports zero unallowlisted controls missing a detail body, and every picker exposes a single combined AX element.
  - Fresh preferences default `tooltips.duration` to `3.0 s`; existing user overrides remain preserved.

---

### UX-004 — What's-applied framework: header summaries, Edits line, edited markers, edited thumbnails

- **Sources:** `A-shell-04`, `L-complex-state-01`, `J-settings-help-07` (part: summaries), `L-complex-state-12` (part: edited marker) · **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55` · **Evidence:** bare headers in `ax/complex-video-picture-cropped.txt`; edited dot drawn only in Media grid at `MediaPanel.swift:487` from `isEdited` (`WorkspaceLoading.swift:311`); tray tiles still reading `"0:08"` after edits in `shots/complex-video-expanded-preview.png`.
- **Extends:** [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B2 rule 2; [Plan 97](97-ui-polish-pass-LATER.md) principle 6; `DESIGN.md:91`; [Plan 62](62-visual-nle-timeline-UI-NEXT.md) (`UX-084`).
- **Owner adaptation:** The compact Edits summary line also renders inside the info area's Applied slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-132`).
- **Pattern:** [UXP-3 What's applied](#uxp-3-whats-applied).
- **Severity:** critical · **Effort:** L.
- **Experience change:**
  - Build one pure derived summary generator per tab reading the committed edit model (nothing persisted; recomputes automatically on undo, redo, and file switch) feeding four synchronised read-outs:
    1. **Collapsed-header summaries (`detail:` slot):** Secondary type, `value · value`, no label prefix, middle-truncated with full text in tooltip. **Edit sections** are blank at default (`Crop & Framing`: `"9:16 · 405 × 720"`, `Retouch`: `"4 spots"`, `Text Layers`: `"2"`, `Equaliser`: `"Voice · Modified"`, `Loudness`: `"−14 LUFS"`). **Configuration sections** always show their current value (`Selection`: `"3 of 6"`, `Export Presets`: `"Instagram Feed 4:5"`, `Appearance`: `"Near Black"`, `Tutorials`: `"9 guides"`).
    2. **Edits summary line:** Shown under the tab title on editing tabs (only when non-default) and compacted in the info area's Applied slot: `"3 style layers · Crop 9:16 · 2 text · Cuts + freeze · 1 moment"`. Each segment is a button invoking `openInspectorSection` (`PaletteJump.swift:318`) to open and highlight its owning section. The exact same string renders in Export (`"Exports this file with: …"`), Multi captions, and Batch rows.
    3. **Edited marker:** One dot on each rail icon whose tab owns non-default state for the current file, plus the existing `isEdited` dot on tray thumbnails (tooltip `"Edited"`).
    4. **Edited thumbnails and durations:** Tray and Multi thumbnails render through the current crop and grade via the preview cache; video tiles display edited duration (`"0:10"`); `Media › Info` splits Source and Edited rows (`"8.0 s → 10.0 s"`).
- **Code anchors:** `../Sources/LuttyApp/LuttyDisclosure.swift` (`detail:` slot), `../Sources/LuttyApp/RailIcon.swift` (edited dot), `../Sources/LuttyApp/MediaPanel.swift` (`isEdited` dot line 487), `../Sources/LuttyApp/MediaSelector.swift` (tray thumbnail cache & edited duration), `../Sources/LuttyApp/MediaInfoSection.swift` (Source vs Edited rows), `../Sources/LuttyApp/WorkspaceLoading.swift` (`isEdited` line 311), `../Sources/LuttyApp/PaletteJump.swift` (`openInspectorSection` line 318), plus a new shared `EditSummaryGenerator` in `../Sources/LuttyCore/`.
- **CLI, Automation and undo:** Purely derived view projection — never stored, never affects undo/Automation. Generated strings must agree with `export plan` and `timeline inspect` CLI output. Thumbnails share the preview render path so preview and export pixels remain identical.
- **Acceptance checks:**
  - Unit tests verify `EditSummaryGenerator` returns blank for neutral edit sections, exact `value · value` strings when modified, always-present strings for configuration sections, and updates immediately on undo/redo.
  - On a complex edited video, collapsed headers, rail dots, the Edits line, the info area's Applied slot, tray thumbnails, and Export's summary all show consistent edited state and durations.
  - Clicking any segment of the Edits line jumps to and highlights its owning section.

---

### UX-005 — Shared on-canvas mode bar and mode rules

- **Sources:** `C-preview-06` (part: bar), `C-preview-07` (part: bar), `L-complex-state-02`, `L-complex-state-06`, `A-shell-13` (part: stage label), `F-picture-01` (part: mode rules), `F-picture-08` (disclosure never enters a tool), `I-batch-export-06` (part: export-frame tag) · **Also from plans / OPEN_ISSUES:** `plan14-experience`, `plan97-§7`, `plan81-regions-editor` · **Evidence:** `"Brush in style"` persists in `ax/complex-video-expanded-preview.txt` with no `Done`; auto-entry and silent `finishCrop()` at `Workspace.swift:1245-1247`; opening Retouch enters tool at `RetouchControls.swift:108` and commits crop at `WorkspaceRetouch.swift:327`.
- **Extends:** [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) (target bar, `Done`, `B`/`Esc`); [Plan 56](56-one-preview-area-and-custom-layout.md); [Plan 97](97-ui-polish-pass-LATER.md) §7; `GEOMETRY-PLANS.md:136`.
- **Pattern:** [UXP-4 Mode bar](#uxp-4-mode-bar).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Build one reusable top-centre on-canvas mode bar component in the existing overlay-pill style for every pointer-owning mode: brush painting, retouch, crop draft, on-canvas text editing, Pick Focus / Cinematic Focus, and Record layout studio (plus the `Fix in Editor…` return pill).
  - **Active format:** `"<Mode>: <target> · <state> — [secondary] [Cancel] [Done/Apply ✓] (Esc)"`, e.g. `"Painting: Ethereal Brush · Paint · 5% — [Show Mask] [Done] (Esc)"` or `"Cropping 9:16 ● — [Cancel] [Apply Crop] (⏎ · Esc)"` (`●` indicates an unapplied change).
  - **Enforce eight shared mode rules:**
    1. Explicit verb entry only (`Edit Crop` / `C`, `Paint on Picture` / `B`, `Start Retouching` / `H`) — never opening a disclosure or switching tab (`O-3`).
    2. Survives Expand Preview (inspector hidden) and Full Screen.
    3. Locks conflicting file-acting transport controls (`Enhance`, `AI Clean Up`, `Save Frame`, Style Library commits) with a reason (`"Finish painting first — Done or Esc"`, `"Apply or cancel the crop first"`); disables Play unless the mode explicitly supports live playback.
    4. Strictly one mode active at a time; entering one hides another's handles.
    5. Switching file exits committed per-stroke modes cleanly; leaving a tab or file with a changed draft prompts **Apply / Discard / Keep Editing** and never commits silently (`O-4`).
    6. Mirrors into the info area's Mode slot at top precedence (`UX-132`); inspector target bar and `Done` remain as mirrors.
    7. **Passive stage-label variant** (no buttons) for non-default views: `"Export frame · Feed 4:5 · 1080 × 1350 · padded"` (from `exportPreviewPlan`), `"Original"` while holding Compare, `"Multi · 3 files"`.
    8. Never rendered into Save Frame or export.
- **Code anchors:** New `CanvasModeBar` view mounted in `../Sources/LuttyApp/PreviewOverlays.swift` / `../Sources/LuttyApp/WorkspaceStage.swift`; mode state coordination in `../Sources/LuttyApp/Workspace.swift` (lines 1245–1247), `../Sources/LuttyApp/WorkspaceFraming.swift`, `../Sources/LuttyApp/WorkspaceRetouch.swift` (line 327), `../Sources/LuttyApp/RetouchControls.swift` (line 108), `../Sources/LuttyApp/StyleBrushCanvas.swift`.
- **CLI, Automation and undo:** View state only. `Done`, `Apply`, and `Cancel` delegate to existing undoable transactions (`finishCrop()`, `cancelCrop()`, CLI `edit crop`); `Discard` writes no edit or undo entry. Automation must not record actions blocked by the mode lock. Add a headless render test asserting the mode bar never appears in exported frames or Save Frame output.
- **Acceptance checks:**
  - Entering Brush, Crop, or Retouch displays the top-centre mode bar in normal view, Expand Preview, and Full Screen; pressing `Esc` or clicking `Done`/`Cancel` exits cleanly.
  - Opening any collapsed disclosure or switching tabs never enters a tool mode.
  - While a mode is active, blocked transport buttons show their disabled reason; exported frames and Save Frame snapshots contain zero mode-bar pixels.

---

### UX-006 — Status line contract: zones, precedence, lifetimes, idle identity and scope

- **Sources:** `A-shell-08`, `L-complex-state-09`, `A-shell-12`, `C-preview-04` (part 3: post-run summary), `C-preview-08` (part 1: hint channel), `D-timeline-07` (part: confirmations), `J-settings-help-10` (part: tip slot) · **Also from plans / OPEN_ISSUES:** `plan57-item6`, `plan58-risk1`, `plan97-§5`, `plan99-rules-errors`, `plan99-rules-cancellable` · **Evidence:** Retouch hint appears in six non-Picture AX states; freeze toast outlives Add Moment (`lutty_ui.py:600-616`); filename suppressed at `WorkspaceView.swift:70`.
- **Extends:** [Plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md); [Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md); [Plan 97](97-ui-polish-pass-LATER.md) §5; [Plan 98](98-help-and-tutorials-pass-UI-NEXT.md).
- **Owner adaptation (`OA-1`, `OA-2`):** Governs **two split trays** implemented in [Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (`UX-131` preview tray, `UX-132` info area). Preview tray ends at the preview's right edge (`Timeline · Media` [+ `Show Inspector` when hidden] on the left; `Undo / Redo` + last-command read-out in the middle; `Reset UI · Jobs · History · Revert Edits` on the right). The info area sits under the inspector column with the five fixed state slots and precedence rules. TRIAGE §7's note placing `Reset UI` on the left is superseded.
- **Pattern:** [UXP-6 Status contract](#uxp-6-status-contract).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Define the single typed `StatusTrayModel` / `InfoAreaModel` input contract enforced centrally at the tray root (`WorkspaceView.swift:466`), eliminating ad-hoc status string writes:
    - **Quick-win slice (Stage 1/2):** Immediately clear any transient tool hint on tab switch and remove static tool instructions (`"Retouch: drag across blemishes…"`) from status outputs, moving them to the owning section or mode bar.
    - **Preview tray contract (`UX-131`):** Left toggles drop `"6 files"` from Media; middle `Undo / Redo` + last-command read-out derives directly from `EditHistory` (`"Added a 2.0 s freeze after Shot 3 — ⌘Z undoes"`, `"Enhance: Colour applied · Audio OK — hold ` to compare, ⌘Z undoes all"`, `"Reverted edits on Lavender-Rec709 — ⌘Z restores"`), fading transient notices after ~6 s, next action, or tab/file switch; right controls stay ordered `Reset UI · Jobs · History · Revert Edits`.
    - **Info area contract (`UX-132`):** Five fixed slots (Identity, Scope, Applied, Mode, Progress) plus the dismissible first-run tip slot (`UX-129`); drop filename suppression at `WorkspaceView.swift:70`; move `"6 media files · 2 imported styles"` to Media's Library header and Styles' header; append `"— View Together"` when 2+ files are selected in Single preview; enforce precedence `Mode > Recovery/error > Progress > Applied > Identity/Scope` when space is tight, middle-truncating the filename before dropping counts; mirror the exact same priority order for VoiceOver announcements.
- **Code anchors:** `../Sources/LuttyApp/WorkspaceView.swift` (filename suppression line 70, `StatusLine` line 466), `../Sources/LuttyApp/Workspace.swift` (status text setters), `../Sources/LuttyCore/EditHistory.swift` (last-command label source).
- **CLI, Automation and undo:** View state only; not recorded by Automation and not part of edit history. Update any tutorial assertions matching old idle strings; `view layout` reports `statusTrays: split` (wired in [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)).
- **Acceptance checks:**
  - Switching tabs after visiting Retouch, Freeze, or Enhance never leaves a stale hint or message in either tray.
  - Both trays render from the central model with strict precedence (`Mode > Recovery/error > Progress > Applied > Identity/Scope`), and middle-truncate the filename at narrow widths without clipping counts.
  - Preview tray right zone reads `Reset UI · Jobs · History · Revert Edits` (`OA-1`).

---

### UX-007 — Scope vocabulary with live counts at the point of action

- **Sources:** `K-language-menus-03` (evidence from `B-media-04`, `I-batch-export-03`, `L-complex-state-12`, `E-styles-12`) · **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`, `plan97-§7` · **Evidence:** `menus/video-export--expanded-p1--media-scope.txt` shows no counts; three different Clear Selection tooltips in `ax/`; Media scope picker has empty detail.
- **Extends:** [Plan 55](55-selection-batch-and-workflows.md) (selection model and `"Filtered · Clear"` chip); [Plan 97](97-ui-polish-pass-LATER.md) §2.
- **Pattern:** [UXP-5 Scope and target grammar](#uxp-5-scope-and-target-grammar).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Build a shared scope formatter (`FileScopeLabel`) emitting the five approved scope phrases with live counts computed from the exact target resolver (`exportScopedURLs`, `selectedTargets`):
    - **Current file**
    - **Selected files (n)**
    - **Shown files (x of y)**
    - **Picked files (n)**
    - **Whole folder**
  - Retire `… Media` as a count noun, `"Filtered Media"`, `"Entire Folder"`, `"Active"`, and `"Current Item"`: `"Match All Selected to Active"` → `"Match Selected Files to Current File"`, `"Match Current Item to This"` → `"Match Current File to This"`, `"Showing all media"` → `"Showing all files"`.
  - Disable any zero-count scope item with its reason (`"Selected files (0) — select files in the tray or open Batch"`).
  - Spell out Plan 55's rule at the point of action: `"Apply to 3 selected files"` vs `"Apply to current file only (not in selection)"`; `"Find Moments in 3 selected videos"`.
  - Give **Clear Selection** one meaning and tooltip everywhere (`"Deselect every file, including files hidden by filters."`); rename Unify's clear action to **Remove All from Reel** (coordinate with Unify thread).
  - Rename Export's `"Media scope"` picker to **Export Which Files** with an O-18 tooltip. Keep `"Filtered"` solely as a state badge (`"Filtered · 6 of 240 shown · Clear Filters"`), never as a scope choice. Keep `"One Undo restores them."`
- **Code anchors:** `../Sources/LuttyApp/ExportPanel.swift` (`exportScopedURLs`, scope picker), `../Sources/LuttyApp/BatchPanel.swift` (`selectedTargets`), `../Sources/LuttyApp/LibrarySelectionCommands.swift`, `../Sources/LuttyApp/MediaSelector.swift` (filter chip), `../Sources/LuttyApp/UnifyPanel.swift`, `../Sources/LuttyApp/StylesPanel.swift` (Match commands).
- **CLI, Automation and undo:** Display labels and live count suffixes only. Keep persisted scope enums, Automation step fields, and CLI flags (`--scope current|selection|filtered|picked`) stable; update CLI `--help` text to use the same five phrases.
- **Acceptance checks:**
  - Every scope picker and bulk-action button in Export, Batch, Workflows, Moments, and Styles displays live counts matching `exportScopedURLs` / `selectedTargets`.
  - Zero-count scopes are disabled with an actionable reason; `"Filtered Media"` and `"Entire Folder"` no longer appear in UI strings.

---

### UX-008 — Reset grammar (Reset / Clear / Remove / Revert) and one reset-control rule

- **Sources:** `K-language-menus-13`, `A-shell-11` (part: reset rule), `E-styles-10` (part: rule), `G-audio-text-12` (part: reset tooltips), `J-settings-help-13` (part: one idiom per surface), `C-preview-02` (part 3: standalone transport resets) · **Evidence:** RGB doublet in `ax/` and `TonalRGBControls.swift:28-40`; reset coverage gaps (Unify 0/8, Batch 1/5, Export 2/5, Audio 4/6; zero `.resetAction(` in `UnifyPanel.swift`); `"Nothing to reset"` missing across `LuttyApp`.
- **Extends:** [Plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md); [Plan 97](97-ui-polish-pass-LATER.md) principle 5 and §5.
- **Pattern:** [UXP-7 Reset and undo grammar](#uxp-7-reset-and-undo-grammar).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Enforce the five reset verbs across all tabs: **Reset** (return value to default), **Clear** (empty content: strokes, search, filters, mark), **Remove** (delete object), **Revert Edits** (discard file edits), **Reset UI** (restore window and starting sections).
  - Apply specific display renames: `"Clear Match"` → **Remove Match**; `"Reset Background and Content"` → **Clear Background and Content**; Text Layers reset → **Remove All Text Layers** (no confirmation; tooltip `"Removes every text layer from this file. ⌘Z brings them back."`); Add Text reset → **Reset Text Style**; Style Layers reset → **Remove All Layers**; Record `"Reset Layout"` → **Reset to Presenter Template**; Adjustments reset names its target (`"Reset Adjustments (Whole Image)"`).
  - Standardise reset tooltips: `"Reset <thing> to <target>. ⌘Z restores it."` Group resets enumerate their members (matching `Reset Light`); `Reset Detail` lists identical members everywhere; Styles' per-slider `↺` stops repeating the slider's own help text.
  - Restrict the `↺` glyph strictly to `"reset this edit to default"`; view and filter resets use text (`"Clear Search & Collection"`).
  - Keep `↺` always visible on every stateful section, dimmed at default with tooltip `"Nothing to reset"` (`O-21`); close coverage gaps across Audio, Export, Batch, and Unify and enforce via `Scripts/test_section_inventory.py` with documented view-only exceptions (such as Waveform and Match).
  - Enforce one reset idiom per surface: remove in-body duplicates of a section header's `↺` (Settings in [96](96-settings-and-configuration-pass-UI-NEXT.md) `UX-125`, RGB in [34](34-brush-layers-adjustments-UI-NEXT.md) `UX-054`).
  - Remove standalone `Reset Playhead` and `Reset Playback Speed` icons from the transport: clicking the timecode (or `Home`) returns to start, clicking `"1×"` resets Preview Speed, slider right-click reset stays, and `Reset Playhead` remains an AX action on the scrubber.
- **Code anchors:** `../Sources/LuttyApp/LuttyDisclosure.swift` (`LuttyDisclosureResetButton` line 224 — add `"Nothing to reset"` dimmed tooltip), `../Sources/LuttyApp/SliderReset.swift`, `../Sources/LuttyApp/WorkspaceSectionResets.swift`, `../Sources/LuttyApp/TonalRGBControls.swift` (lines 28–40), `../Sources/LuttyApp/TransportView.swift`, `../Sources/LuttyApp/UnifyPanel.swift`, `../Scripts/test_section_inventory.py`.
- **CLI, Automation and undo:** Every reset remains a single undoable, Automation-recorded action with identical behaviour. Display and History titles update to match the new verbs; action IDs and CLI commands stay unchanged. Re-anchor tutorials that targeted the removed transport reset icons ([98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - `Scripts/test_section_inventory.py` verifies every stateful section declares `.resetAction(` (outside documented read-only exceptions) and shows `"Nothing to reset"` when at default.
  - Zero duplicate in-body reset buttons exist on surfaces that have a section header `↺`; transport has no standalone playhead/speed reset icons.
  - Every edit reset tooltip states target value and `"⌘Z restores it."`.

---

### UX-009 — Legible Undo and History: one Undo pair, named actions, current-file history

- **Sources:** `L-complex-state-03`, `K-language-menus-09` (part: duplicate Undo), `A-shell-10` (part 2) · **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#integration-after-v0210`, `plan64-section3D-history-document` · **Evidence:** History defaults to global `v=All Edits` in `ax/complex-history.txt`; fixed-title `"Undo Edit / Redo Edit"` at `UnifyAutomation.swift:163-166` and `CompositeAwareHistoryMenuCommands` at `WorkspaceComposite.swift:206`; current scopes at `HistoryBar.swift:171-177`.
- **Extends:** [Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) §1 item 3; [Plan 97](97-ui-polish-pass-LATER.md) §4; [Plan 94](94-macos-platform-apis-NEXT.md).
- **Pattern:** [UXP-7 Reset and undo grammar](#uxp-7-reset-and-undo-grammar).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - **One Undo/Redo pair in the Edit menu:** Merge down to a single Undo/Redo pair titled `"Undo <Action> · <target>"` (`"Undo Paint · Ethereal Brush"`, `"Undo Change Crop · Lavender-Rec709"`), with `Edit History…` directly below. Delete the fixed-title `"Undo Edit / Redo Edit"` items (`CompositeAwareHistoryMenuCommands`, `WorkspaceComposite.swift:206`). When a text field is first responder, the merged pair still routes cleanly to that text field's own undo.
  - **Preview-tray buttons & read-out:** The preview tray's Undo/Redo buttons and last-command read-out ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-131`) pull directly from the same formatted action string (`"Undo Paint"`, `"Split at 0:02.4"`).
  - **Current File default scope in History:** Add **Current File** as History's default scope, filtering on `EditHistoryEntry.media` (`HistoryBar.swift:180-182`). Keep `All Edits`, per-tab `EditScope`, and `Timeline` one click away and remembered per session.
  - **Value detail on History rows:** Give each History entry a concise second line showing before/after or target values: `"Adjust Audio — Bass −12 dB · Pacific…"`, `"Paint — Warm Brush, stroke 3"`, `"Change Crop — 16:9 → 9:16"`.
  - **Coalescing check:** Audit the 650 ms drag coalescing window against long continuous drags so one pointer drag always produces one undo entry.
  - **Marks scope:** Give Pick/Reject/Clear Mark entries a flag glyph and add a **Marks** toggle in the History scope menu.
  - **Cross-file clarity:** The History popover header explicitly states where the next Undo will act: `"Next Undo: Mark Pick · Sony-a7IV.ARW (Media)"`. Clicking an entry belonging to another file switches the preview to that file before rewinding. Remove the duplicate Undo/Redo button row inside the History popover, keeping one labelled pair.
  - **Unify & Record stacks:** Follow the same convention (`"Undo Reel Change · Reorder"`, `"Undo Move Part · Camera"`).
- **Code anchors:** `../Sources/LuttyApp/HistoryBar.swift` (scopes lines 171–177, `EditHistoryEntry.media` lines 180–182), `../Sources/LuttyApp/LuttyApp.swift` (`CompositeAwareHistoryMenuCommands` line 84), `../Sources/LuttyApp/WorkspaceComposite.swift` (line 206), `../Sources/LuttyApp/UnifyAutomation.swift` (lines 163–166), `../Sources/LuttyCore/EditHistory.swift` (`EditScope`, entry formatting).
- **CLI, Automation and undo:** Formatting derives from existing undo payloads. History scope is pure view state. Any drag-coalescing adjustment must keep one-Undo semantics identical for CLI `history` and Automation workflow recording (verify with `cli_parity`). Text-field responder-chain undo must remain intact alongside `ShortcutAction` `⌘Z` routing.
- **Acceptance checks:**
  - Edit menu contains exactly one Undo/Redo pair whose titles update live (`"Undo <Action> · <target>"`), and typing inside a Text or Search field still undoes text edits via `⌘Z`.
  - Opening History defaults to `Current File`, displays the `"Next Undo: …"` header, shows second-line value details, and switches preview when clicking another file's entry under `All Edits`.
  - Preview tray read-out, Edit menu, and History top entry always show matching labels.

---

### UX-010 — Explain the unavailable: one disabled-reason predicate, and the hide-or-disable rule

- **Sources:** `K-language-menus-06`, `E-styles-09` (part: reasons), `C-preview-12` (part), `D-timeline-11` (part 3), `D-timeline-06` (part 3), `F-picture-09` (part), `A-shell-10` (part 5) · **Also from plans / OPEN_ISSUES:** `plan99-rules-errors` · **Evidence:** 187 of 558 captured menu files contain unexplained `[disabled]` items; Moments menu items disabled with no reason in `menus/tray-menus--moments.txt`; pitch disable already built at `SegmentSpeedPopover.swift:218`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §5; [Plan 93](93-command-palette-UI-NEXT.md) Experience (disabled palette rows with reasons); [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B2 rule 1.
- **Pattern:** [UXP-9 Explain the unavailable](#uxp-9-explain-the-unavailable).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Introduce a shared `Availability` / disabled-reason predicate helper returning `(isEnabled: Bool, disabledReason: String?)` so enabled state, inline captions, menu help tags, tooltips, and Command Palette disabled rows come from one source of truth and cannot drift.
  - **Wording grammar:** `"<Item> — <what to do first>"`, e.g.:
    - `"Paste Edits — copy edits first"`
    - `"Save as Custom Style — move a slider first"`
    - `"Remember My Tweaks — turn on Normalise Source, then tweak a slider"`
  - **Surface rendering:**
    - *Inline controls:* caption or parenthetical (`"Keep Only Moments (no moments yet)"`).
    - *Menus:* item help tag, parent control tooltip (`"Play Moments Only needs moments — run Find Moments first"`), and — when one cause blocks an entire group — a single unselectable header line at the top of the group (`"No moments yet — Find Moments analyses sound and motion"`). Extend the existing `"Select files first."` reason to thumbnail, Moments, and Adjustments `⋯` menus.
    - *Primary action headers:* clickable link jumping to the fixing section ([UXP-2](#uxp-2-primary-action-header)).
  - **Eliminate dead single-item menus:** The five one-item slider menus (`Definition`, `Saturation`, `Noise Reduction`, `Sharpness`, `Vignette`) show only the visible `↺` reset until the slider leaves neutral; remove empty menu groups.
  - **Apply the hide-or-disable rule (`O-20`):**
    - Keep controls visible and disabled when users reasonably look for them here: `Stabilisation` on stills (`"Video only"`, already built), `Audio Pitch` on a silent clip (`"This clip has no audio track"`), and `"Retime overlays with clip"` (`"No timed text"`).
    - Replace an entire group with one explanatory line when its target object does not exist: a silent clip's tray audio row shows `"No audio track"` instead of four disabled buttons.
- **Code anchors:** New `ActionAvailability` helper in `../Sources/LuttyApp/EditorControls.swift` (or `Availability.swift`); consumers in `../Sources/LuttyApp/CommandPalette.swift`, `../Sources/LuttyApp/MomentsInspector.swift`, `../Sources/LuttyApp/StyleContextMenus.swift`, `../Sources/LuttyApp/AudioTimeline.swift`, `../Sources/LuttyApp/SegmentSpeedPopover.swift` (line 218), `../Sources/LuttyApp/StabilisationControls.swift`.
- **CLI, Automation and undo:** Predicate is pure view/command gating. Automation must never record explanatory no-ops or blocked actions. Command Palette disabled rows consume the exact same `disabledReason` string.
- **Acceptance checks:**
  - Every disabled control and menu item across the UI tour carries a non-empty `disabledReason` (inline caption, menu help tag, or group header) generated by the same predicate that sets `.disabled(...)`.
  - No menu in the app renders with only a single disabled item.
  - Silent clips show a single `"No audio track"` line in the tray audio lane; stills keep Stabilisation visible and disabled with `"Video only"`.

---

### UX-011 — Menu contract: shortcuts shown, current value marked, honest picker contents

- **Sources:** `K-language-menus-05`, `K-language-menus-08` · **Also from plans / OPEN_ISSUES:** `plan97-§4` · **Evidence:** No LuttyApp in-app menu item displays `.keyboardShortcut` except sheet defaults/cancels; `Settings…` shows no `⌘,` at `LuttyApp.swift:59`; `LuttyPicker` (`EditorControls.swift:280-286`), `BatchGroupedPresetPicker` (`ExportPresetViews.swift:652-656`), and Auto Method (`StylesPanel.swift:507`) already draw image checkmarks; duplicate `Brush In` entries and `Flag` mismatch verified.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §4; [Plan 93](93-command-palette-UI-NEXT.md); [Plan 59](59-export-presets-NEXT.md); [Plan 53](53-capture-metadata-NEXT.md).
- **Pattern:** [UXP-10 Command and menu contract](#uxp-10-command-and-menu-contract).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **Shortcuts in every in-app menu:** Render every command item's effective, user-remapped `ShortcutAction` binding in the trailing column, automatically reflecting changes to the active shortcut profile. Show context-scoped keys only in menus where they fire: thumbnail menu (`Pick P`, `Reject X`, `Clear Mark U`, `Copy Edits ⇧⌘C`), Moments (`M`, `⇧M`), timeline (`Delete ⌫`). Because `ShortcutRouter` handles unmodified single keys, render those as trailing text rather than `NSMenu` key equivalents so menu interception cannot hijack routing.
  - **Current-value audit:** Audit custom menus not using `LuttyPicker` (`Record` part menus, `StyleContextMenus.swift`, `TextOverlayMenu.swift`) so every single-choice menu marks its active value with `✓`; prefer native `NSMenuItem.state` checkmarks where feasible so captures and VoiceOver detect them cleanly.
  - **Honest picker contents:**
    - `Sort` uses full phrases (`"Capture Date"`, `"File Size"`, `"Score"` instead of `"Interest"`), and `Sort` / `Group by` carry one-line O-18 tooltips.
    - `Flag` filter becomes **Issue** filter (`"Sub-second"`, `"Duplicate"`, `"Blurry or Utility"`), matching its tooltip.
    - Disambiguate duplicate `Brush In` entries: `"Warm · Built-in"` vs `"Warm · Warm.cube"`.
    - Move `"Include Video Input Settings"` out of Apply's destination list into a separated checkable item (**Also Copy Input Profile**) or checkbox beside Apply.
    - Drop `"1."` leading numbers from the Record Layout picker, displaying `1–9` and `⌃⌥` keys as trailing shortcut text with tooltip `"Press 1–9 in Composite; ⌃⌥ cues while recording."`
  - Every new context or overflow menu built by per-tab plans inherits this contract (the top macOS menu bar itself is [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) `UX-023`).
- **Code anchors:** `../Sources/LuttyApp/EditorControls.swift` (`LuttyPicker` lines 280–286, `LuttyIconMenu`), `../Sources/LuttyApp/ShortcutRouter.swift`, `../Sources/LuttyApp/StyleContextMenus.swift`, `../Sources/LuttyApp/TextOverlayMenu.swift`, `../Sources/LuttyApp/ExportPresetViews.swift` (lines 648–656), `../Sources/LuttyApp/MediaPanel.swift` (Sort / Issue filter), `../Sources/LuttyApp/BatchPanel.swift`, `../Sources/LuttyApp/Record/`.
- **CLI, Automation and undo:** Display only. Renamed Sort and Issue filter options keep their persisted raw IDs, and CLI value aliases (such as `interest`) remain supported.
- **Acceptance checks:**
  - Remapping a shortcut in Settings immediately updates the trailing shortcut text in every matching in-app menu.
  - Single-key shortcuts shown in menus do not steal keystrokes from text fields or `ShortcutRouter`.
  - Audited custom menus mark the active value with `✓`; Sort reads `Capture Date` / `File Size` / `Score`; duplicate `Brush In` entries are disambiguated; Record Layout picker has no leading `"1."` prefixes.

---

### UX-012 — Labels over glyphs: the icon-only policy

- **Sources:** `C-preview-02` (part: policy), `E-styles-12` (part: policy), `G-audio-text-04` (part: voice icons), `I-batch-export-08` (part: icon picker), `B-media-02` (part: label) · **Also from plans / OPEN_ISSUES:** `plan97-§2-icons` · **Evidence:** `LuttySegments` already has a titled variant at `EditorControls.swift:363-372` unused by `CullModeSwitch` (`CullInspectorControls.swift:10-20`); Voice segments icon-only at `AudioPanel.swift:250-258`; Batch Apply segments have empty details.
- **Extends:** [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B2 rule 6; [Plan 56](56-one-preview-area-and-custom-layout.md) (revised by `O-9`); [Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) §2 (revised by `O-15`); [Plan 97](97-ui-polish-pass-LATER.md) §2 "Icons".
- **Pattern:** [UXP-11 Labels over glyphs](#uxp-11-labels-over-glyphs).
- **Severity:** major · **Effort:** S *(quick win — unblocks [66](66-transport-and-preview-UI-NEXT.md) `UX-026` and [73](73-audio-and-text-UI-NEXT.md) `UX-073`)*.
- **Experience change:**
  - Codify the app-wide icon policy in `DESIGN.md` and enforce it in the UI tour:
    1. **Closed icon-only allowlist:** play/pause, eye toggle, row `"⋯"`, `↺` reset-to-default, close (`×`), and rail icons (which add selected-tab and hover-overlay labels in `UX-017`/`UX-133`).
    2. **Permanent short text labels (`O-9`):** Every file-acting or mode-entering control always carries a short text label at every width (`Enhance`, `Moments`, `Save Frame`, `AI Clean Up`, `Cull`, `Paint on Picture`, `Edit Crop`, `Start Retouching`, `Import`, `Apply To…`). Compact layouts fold labelled groups into a menu before dropping text. ("Label until first use" is explicitly rejected.)
    3. **Distinct view-only icons:** View-only controls may remain icon-only only when grouped and visually unique — no two diagonal-arrow expands, no two identical resets, no three grid glyphs in one row; the sparkles family appears once.
    4. **Titled `LuttySegments` (`O-15`):** Switch icon segmented controls to `LuttySegments`' titled variant: `Browse | Cull` (`UX-092`), `Off | Isolate Voice | Reduce Voice` (`UX-073`), and Batch Apply's `Enhance | Copied Edits | Recipe | Workflow` (`UX-103`).
    5. **Automated inventory check:** Any control rendered icon-only outside the explicit allowlist fails the UI-tour check.
- **Code anchors:** `../Sources/LuttyApp/EditorControls.swift` (`LuttySegments` titled variant lines 363–372, `LuttyIconButton`), `../Sources/LuttyApp/CullInspectorControls.swift` (lines 10–20), `../Sources/LuttyApp/AudioPanel.swift` (lines 250–258), `../Sources/LuttyApp/BatchPanel.swift`, `../Scripts/` (icon-only inventory check).
- **CLI, Automation and undo:** Purely presentation/labelling; `ui action` names and `lutty.*` accessibility identifiers stay unchanged. Re-capture tutorial spotlight anchors after transport buttons widen ([98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Icon-only policy and SF Symbol mapping table are published in `DESIGN.md`.
  - Automated UI-tour check passes with zero unallowlisted icon-only buttons or segments.
  - `Browse | Cull`, Voice isolation, and Batch Apply render with visible labels alongside their icons.

---

### UX-013 — Gesture grammar for direct manipulation

- **Sources:** `D-timeline-10` (part 3), `C-preview-10` (part: click precedence), `D-timeline-02` (part: rule) · **Also from plans / OPEN_ISSUES:** `plan97-§7` · **Evidence:** Timeline double-click deletes and right-click splits at `WorkspaceTray.swift:309-327`; delayed Media-only click-to-play at `Viewer.swift:128-142`; undocumented plain-scroll Preview Speed at `Viewer.swift:270-299`.
- **Extends:** [Plan 62](62-visual-nle-timeline-UI-NEXT.md); [Plan 42](42-speed-changes-NEXT.md); [Plan 97](97-ui-polish-pass-LATER.md) §4 & §7; [Plan 60](60-scopes-LATER.md).
- **Pattern:** [UXP-12 Gesture grammar](#uxp-12-gesture-grammar).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Standardise direct-manipulation bindings across all five surfaces (timeline, preview canvas, Style Library tiles, Record layout studio, Unify storyboard): **click** selects; **drag body** moves; **drag edge** resizes/trims; **right-click** opens the canonical context menu ([UXP-10](#uxp-10-command-and-menu-contract)); **Delete (`⌫`)** deletes the named selected object (`"Delete Shot 2"`, `"Delete Moment"`); **double-click** opens, focuses, or zooms and **never destroys**; **Escape** clears selection (or exits the active mode first).
  - **Retire destructive timeline bindings:** Double-clicking a shot selects and zooms to it; right-click opens its context menu ([62](62-visual-nle-timeline-UI-NEXT.md) `UX-081`). If legacy split/delete shortcuts survive at all, place them behind `⌥` and document them in that menu.
  - **Canvas click precedence:** Active mode → text layer → playback. Click-to-play fires immediately (no double-click wait) with a brief centre play/pause glyph on every tab where the pointer has no other job (`Media`, `Styles` outside brush, `Audio`, `Text` off a layer, `Export`, `Batch`). Remove double-click-to-Full-Screen on the canvas so click-to-play is instantaneous (Full Screen retains its button, menu item, and shortcut).
  - **Visible equivalent & once-taught hints:** Every gesture has a visible button or menu equivalent and a one-time hint (`MomentsLane.swift:438` drag-resize is the model; video shots state `"Shots stay in order; drag an edge to trim"`).
  - **Hidden gestures documented or moved:** Document scroll-to-change-Preview-Speed in the speed tooltip — or move it behind `⌥` if hands-on testing shows accidental speed changes (`Viewer.swift:270-299`); expose Style tile actions visibly ([34](34-brush-layers-adjustments-UI-NEXT.md) `UX-048`).
- **Code anchors:** `../Sources/LuttyApp/WorkspaceTray.swift` (timeline double-click/right-click lines 309–327), `../Sources/LuttyApp/Viewer.swift` (click-to-play lines 128–142, scroll speed lines 270–299), `../Sources/LuttyApp/EditorClicks.swift`, `../Sources/LuttyApp/MomentsLane.swift` (drag-resize model line 438), `../Sources/LuttyApp/TextCanvasInteraction.swift`, `../Sources/LuttyApp/StyleTilePointer.swift`.
- **CLI, Automation and undo:** All gestures dispatch through existing undoable, Automation-recorded workspace actions and CLI equivalents. Freeing right-click also eliminates Plan 61's future easing-menu conflict. Update tutorials and Help text describing the retired gestures ([98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Double-clicking a timeline shot selects/zooms and never deletes; right-clicking opens the shot context menu.
  - Single-clicking the video canvas plays/pauses immediately on Media, Styles (idle), Audio, Text (off-layer), Export, and Batch without a double-click lag.
  - Every direct-manipulation surface passes the grammar check (click selects, edge trims/resizes, right-click opens menu, Delete removes named selection, Esc clears).

---

### UX-014 — Disclosure ladder: starting section, stateful default-open, frequency order

- **Sources:** `A-shell-02`, `J-settings-help-07` (part: default open) · **Also from plans / OPEN_ISSUES:** `plan57-default-state`, `plan97-§2-layout` · **Evidence:** `defaultExpanded = false` app-wide at `LuttySectionRegistry.swift:79`; Plan 57 all-collapsed default.
- **Extends:** [Plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) §Default state (revised for first visits and Reset UI per `O-1`); [Plan 97](97-ui-polish-pass-LATER.md) §2 & §5; [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) (Styles order revised in `UX-047`).
- **Pattern:** [UXP-1 Disclosure ladder](#uxp-1-disclosure-ladder).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Extend `LuttySectionRegistry` with a per-tab starting-section rule implementing the [Disclosure ladder](#disclosure-ladder-ux-014) table (`O-1`):
    - **Level 0 (first visit & Reset UI):** Open exactly one starting section per tab — stateful where state matters: **Styles** opens **Style Library**; **Audio** opens **Loudness**; **Text** opens **Add Text**; **Record** opens **Permissions** while access isn't granted, then **Sources** while empty; **Batch** opens **Selection** while empty; **Unify** opens **Template**; **Settings** opens **Interface › Appearance**; **Help** opens **Start Here / Tutorials**. Every other section starts collapsed with its `UX-004` summary.
    - **Level 1 (opened once by state):** Trigger once after the first relevant user action (e.g. `Normalise` toggled on, first file added to Unify, first selection in Batch), then yield to user open/closed preference.
    - **Persistence & Reset UI:** Persist a `visitedTabs` set so subsequent visits respect the user's open/closed choices. Update `WorkspaceResetUI.swift` (`resetUIDetail`) and Reset UI's tooltip so Reset UI restores each tab to its starting section rather than all-collapsed. Keep `Collapse All` (`UX-022`) for users who want an all-collapsed tab.
    - **Overrides preserved:** Tutorial reveals, Command Palette jumps (`openInspectorSection`), Enhance's `"open the owner"`, problem badges (mis-decoded source, missing permission), and CLI `--expanded-pN` capture flags still take precedence.
    - **No welcome filler:** Unused inspector space below sections stays calm and uncluttered (or shows the tab's one-line rail description).
- **Code anchors:** `../Sources/LuttyApp/LuttySectionRegistry.swift` (`defaultExpanded` line 79, section order & starting-section resolver), `../Sources/LuttyApp/LuttyDisclosure.swift`, `../Sources/LuttyApp/WorkspaceResetUI.swift`, `../Sources/LuttyApp/LuttySettings.swift` (visited-tab persistence), `../Scripts/test_section_inventory.py`.
- **CLI, Automation and undo:** Section expansion state is an app preference (not undoable, not recorded by Automation, app-only like `ui action reset-ui`). Update `Scripts/test_section_inventory.py` and baseline Expand All captures to reflect starting sections.
- **Acceptance checks:**
  - Fresh launch and `Reset UI` open the exact Level 0 starting section for every one of the 13 tabs in the ladder table (including stateful Record Permissions → Sources and Batch Selection).
  - Closing or opening sections on a visited tab persists across tab switches and relaunch until `Reset UI` is run.
  - Opening any section never activates a pointer mode (`UX-005`).

---

### UX-015 — Primary action header component

- **Sources:** `H-record-unify-01` (part: component), `I-batch-export-01` (part: summary line), `H-record-unify-13` (part: finish line) · **Also from plans / OPEN_ISSUES:** `plan97-§2-layout` · **Evidence:** No Record button in `ax/video-record.txt:89`; `revealed: record.phase != .idle` at `RecordPanel.swift:23`; Batch and Export headers set no `detail:` (`BatchPanel.swift:35-56`, `ExportPanel.swift:234-293`); Unify Format at bottom (`UnifyPanel.swift:21-31`).
- **Extends:** [Plan 82](82-record-capture-tab-NEXT.md); [Plan 55](55-selection-batch-and-workflows.md); [Plan 59](59-export-presets-NEXT.md); [Plan 70](70-unify-auto-edit-and-parts.md); [Plan 63](63-visual-workflow-node-editor-UI-NEXT.md).
- **Pattern:** [UXP-2 Primary action header](#uxp-2-primary-action-header).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Build one reusable `PrimaryActionHeader` SwiftUI component pinned directly beneath the inspector tab masthead, above the scrolling disclosure list, for every verb-ending tab:
    - **Record:** `"● Record ⌘↩"` over `"Ready · Take 1 · About 55 MB/min · Over 10 hours left"`
    - **Export:** `"Export"` over `"Feed 4:5 · Current file · Beside source, in export/"`
    - **Unify:** `"Export Reel…"` over `"1:04 · Landscape 1080p · MP4 (H.264) · Blurred backdrop"` (appending `"Last: ~/Movies/Holiday.mp4"` after first export)
    - **Batch:** `"Apply to 3 Selected Files"` over scope/target summary
    - **Workflows:** `"Run Workflow"` over `"3 steps · Selected files (3)"`
    - **Media (empty library):** `"Open Folder…"` over `"Choose a folder of photos or videos to begin"`
  - **Actionable blocked state:** When prerequisites fail, the primary button remains visible and disabled ([UXP-9](#uxp-9-explain-the-unavailable)), and the consequence line turns into a clickable link invoking `openInspectorSection` (`PaletteJump.swift:318`) to open and highlight the fixing section (`"Camera not allowed — Allow in Permissions"`, `"Add media to export"`).
  - **No duplicates:** Remove duplicate primary buttons inside collapsed sections or on the stage (e.g. no second Record button on the stage).
  - **Live plan-derived copy:** Consequence text reads from the same plan structs the CLI prints (`export plan`, Unify plan, Record readiness) and refreshes on undo, redo, file change, and selection change. Operational details (elapsed time, warnings, recovery rows, export queue) remain in sections below.
- **Code anchors:** New `PrimaryActionHeader` in `../Sources/LuttyApp/EditorControls.swift` (or `PrimaryActionHeader.swift`); consumers in `../Sources/LuttyApp/Record/RecordPanel.swift` (line 23), `../Sources/LuttyApp/ExportPanel.swift` (lines 234–293), `../Sources/LuttyApp/BatchPanel.swift` (lines 35–56), `../Sources/LuttyApp/UnifyPanel.swift` (lines 21–31), `../Sources/LuttyApp/AutomationPanel.swift`, `../Sources/LuttyApp/MediaPanel.swift`, `../Sources/LuttyApp/PaletteJump.swift` (`openInspectorSection` line 318).
- **CLI, Automation and undo:** View wrapper around existing commands (`startRecording`, export, `unify run`, workflow run). Consequence line reuses CLI plan formatting so GUI and CLI never disagree.
- **Acceptance checks:**
  - `PrimaryActionHeader` stays pinned at the top of the inspector while scrolling expanded sections at both 340 pt and 378 pt widths.
  - Blocking reasons disable the primary button cleanly and clicking the consequence link opens and highlights the exact fixing section.
  - Consequence string matches `export plan` / Unify plan / Record readiness output.

---

### UX-016 — Preview before commit, and an Undo notice instead of a confirm

- **Sources:** `E-styles-04` (part c), `G-audio-text-08` (part: hover preview), `H-record-unify-10` (part: live thumbnails) · **Also from plans / OPEN_ISSUES:** `plan97-§5` · **Evidence:** No `"Replaced … Undo"` notice exists; Text preset click immediately adds a layer (`TextPanel.swift:301-319`); Unify template tiles show icon and name only (`UnifyPanel.swift:189-226`); `stylePreviewDelay` exists at `Workspace.swift:612` / `SettingsRegistry.swift:56`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §5 & §7; [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B2 rule 6; [Plan 70](70-unify-auto-edit-and-parts.md).
- **Pattern:** [UXP-13 Preview truth](#uxp-13-preview-truth) · [UXP-7 Reset and undo grammar](#uxp-7-reset-and-undo-grammar).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - **Shared hover & keyboard-focus preview scheduler:** Generalise Styles' `stylePreviewDelay` (`0.5 s` default) into one reusable non-destructive preview controller shared by three surfaces: **Style Library tiles**, **Add Text tiles**, and **Unify templates**.
    - Renders on the user's current frame through the exact export renderer (grade path, text overlay renderer).
    - Changes neither playhead nor selection, writes zero undo steps and zero Automation steps, and cancels cleanly on pointer exit, focus leave, `Esc`, or commit. Clicking still commits normally.
  - **User-frame thumbnails (`O-13`):** Style Library tiles render the user's current frame (falling back to the sample scene while rendering off the main actor, [34](34-brush-layers-adjustments-UI-NEXT.md) `UX-051`); Unify template tiles render the first file's still off the main actor.
  - **Inline Undo notice instead of modal confirm:** Build a shared transient `UndoNoticeBanner` for destructive-but-undoable actions (replacing confirmation dialogs): `"Replaced 3 layers — Undo"` (when one Style tile click replaces a 2+ layer stack), `"Removed all text — Undo"`. Clicking Undo triggers standard one-step `⌘Z`; mirrored in the preview tray's last-command read-out.
  - **Reserve confirmation dialogs for non-undoable actions only** (Settings resets in `UX-125`, permanent file/Bin deletions), naming the exact scope in the dialog.
- **Code anchors:** `../Sources/LuttyApp/StyleTile.swift` (hover preview scheduling), `../Sources/LuttyApp/StyleThumbnailRenderer.swift`, `../Sources/LuttyApp/Workspace.swift` (`stylePreviewDelay` line 612), `../Sources/LuttyApp/TextPanel.swift` (lines 301–319), `../Sources/LuttyApp/UnifyPanel.swift` (lines 189–226), `../Sources/LuttyCore/Settings/SettingsRegistry.swift` (`editing.stylePreviewDelay` line 56), plus new shared `HoverPreviewScheduler` and `UndoNoticeBanner` in `../Sources/LuttyApp/`.
- **CLI, Automation and undo:** Hover/focus previews never enter `EditHistory` or Automation and render through the export pipeline for pixel parity. `UndoNoticeBanner`'s Undo invokes the standard `EditHistory` undo path.
- **Acceptance checks:**
  - Hovering or keyboard-focusing a Style tile, Add Text tile, or Unify template previews on the current frame after `editing.stylePreviewDelay`, leaving `EditHistory` and Automation step counts unchanged on exit or `Esc`.
  - Replacing a multi-layer style stack or removing all text layers commits immediately without a modal alert and displays an inline `"… — Undo"` notice that restores prior state in one click.
  - Non-undoable Settings resets still prompt with a scope-naming confirmation dialog.

---

### UX-200 — Show analysis state where the work is: one status chip and one inspector status row

- **Sources:** `plan00-exp§3` (`AnalysisStatusChip`, `AnalysisInspectorStatusRow`), `plan00-secondary` (Low Power / thermal pause chip on queued tiles) · **Evidence:** No `AnalysisStatusChip` or `AnalysisInspectorStatusRow` symbol exists in `Sources/LuttyApp/`; `OPEN_ISSUES.md` "On-device ML foundation" lists only download prompt, action button and `OnDeviceBadge` as built; Stabilisation, Smart Masks and Depth each draw bespoke status rows.
- **Extends:** [Plan 00](00-on-device-ml-foundation-NEXT.md) §Experience 3; [Plan 51](51-batch-culling-NEXT.md); [Plan 54](54-moments-NEXT.md); [Plan 41](41-stabilisation-NEXT.md) §States.
- **Pattern:** [UXP-6 Status contract](#uxp-6-status-contract) (Progress slot) · [UXP-3 What's applied](#uxp-3-whats-applied).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Build Plan 00's two shared analysis-state views once and adopt them across every on-device analysis surface (Smart Mask tracking, Depth, Stabilisation, Cull, Moments, Shot Match batch, Versions):
    1. **`AnalysisInspectorStatusRow`:** Single line pinned at the top of the owning section with five standardised states, each exposing one clear action:
       - `"Analysing shots · 62% [×]"`
       - `"Ready · Cached · 14 shots [Re-analyse]"`
       - `"Outdated · Source changed [Re-analyse]"`
       - `"Paused · Low Power Mode [Run Now]"`
       - `"Analysis failed · Corrupt audio [Retry]"`
       Migrate Stabilisation, Smart Masks, and Depth off their bespoke rows onto `AnalysisInspectorStatusRow` so wording, order, and action placement match everywhere.
    2. **`AnalysisStatusChip`:** An 18 pt badge at a tile's top-trailing corner for *analysing* (progress ring), *paused*, *stale*, and *failed*. Hidden when ready unless the active mode filters by analysis (Cull, Moments). Tooltip names the feature (`"Analysing · Moments · 45%"`).
  - Drive `AnalysisInspectorStatusRow`, `AnalysisStatusChip`, the info area's Progress slot ([UXP-6](#uxp-6-status-contract)), and the Jobs row ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-208`) from the exact same model so none can disagree.
  - Keep the existing `500 ms` delay before progress chrome appears; reuse existing badge styling.
- **Code anchors:** New `AnalysisStatusChip` and `AnalysisInspectorStatusRow` in `../Sources/LuttyApp/ML/ModelDownloadViews.swift` (or `../Sources/LuttyApp/ML/AnalysisStatusViews.swift`); migrations in `../Sources/LuttyApp/StabilisationControls.swift`, `../Sources/LuttyApp/StyleLayerMaskRow.swift`, `../Sources/LuttyApp/DepthEffectsControls.swift`, `../Sources/LuttyApp/CullInspectorControls.swift`, `../Sources/LuttyApp/MomentsInspector.swift`, `../Sources/LuttyApp/MediaPanel.swift`.
- **CLI, Automation and undo:** View-only projection. Analysis runs are outside edit history and Automation. Use CLI `analysis status` state names directly as the backing model enum.
- **Acceptance checks:**
  - All seven on-device analysis surfaces render identical five-state rows via `AnalysisInspectorStatusRow` and tile badges via `AnalysisStatusChip`.
  - No progress chrome flashes for cached/sub-500 ms runs; Low Power pause shows `[Run Now]`; cancelling from the row or Jobs updates both immediately.

---

### UX-201 — One "where it runs" marker: On-Device or Cloud

- **Sources:** `plan00-exp§2` (`OnDeviceBadge` / `CloudServiceBadge`) · **Evidence:** `OnDeviceBadge` (`ML/ModelDownloadViews.swift:10`) is used only in `StyleLayerMaskRow`, `DepthEffectsControls`, and `ModelsSettingsView`; no `CloudServiceBadge` exists; Stabilisation and Shot Match write custom captions (`"On-device · Vision"`, `"On-device · Classical Oklab + Vision"`).
- **Extends:** [Plan 00](00-on-device-ml-foundation-NEXT.md) §Experience 2; [Plan 96](96-settings-and-configuration-pass-UI-NEXT.md) Privacy (`UX-124`).
- **Pattern:** [UXP-8 Glossary and copy style](#uxp-8-glossary-and-copy-style) · [UXP-3 What's applied](#uxp-3-whats-applied).
- **Severity:** minor · **Effort:** S.
- **Experience change:**
  - Place the shared **`OnDeviceBadge`** (`"On-Device"`) in the identical header slot on every on-device ML section: Smart Masks, Depth Effects, Stabilisation, Cull, Moments, Shot Match, and Voice Isolation. Retire ad-hoc captions (`"On-device · Vision"`, `"On-device · Classical Oklab + Vision"`), moving engine detail into the badge's O-18 tooltip.
  - Add **`CloudServiceBadge`** (`"Cloud · OpenRouter"`) to the AI Generation Task header and Review sheet, with tooltip: `"Sends your prompt and approved reference media to OpenRouter after cost review."`
  - Enforce the glossary rule: **`On-Device`** and **`Cloud`** are the only two terms for execution location — never bare `"local"`, `"AI"`, or `"ML"`.
  - Link each row on Settings › Privacy ([96](96-settings-and-configuration-pass-UI-NEXT.md) `UX-124`) to the surfaces carrying its badge. Keep existing capsule styling.
- **Code anchors:** `../Sources/LuttyApp/ML/ModelDownloadViews.swift` (`OnDeviceBadge` line 10; add `CloudServiceBadge`), `../Sources/LuttyApp/StabilisationControls.swift`, `../Sources/LuttyApp/ShotMatchControls.swift`, `../Sources/LuttyApp/AudioPanel.swift`, `../Sources/LuttyApp/CullInspectorControls.swift`, `../Sources/LuttyApp/MomentsInspector.swift`, `../Sources/LuttyApp/GenerationComposer.swift`, `../Sources/LuttyApp/GenerationSheets.swift`.
- **CLI, Automation and undo:** Display badges only; no CLI, undo, or Automation changes.
- **Acceptance checks:**
  - All seven on-device ML sections display `OnDeviceBadge` in the same header position; AI Generation Task and Review sheet display `CloudServiceBadge`.
  - Glossary scan finds zero `"On-device · Vision"` or bare `"local"` execution markers in inspector views.

---

### UX-202 — An accessibility baseline that every UI plan must meet

- **Sources:** `plan97-§6`, `plan97-principle13`, `plan97-§7` (keyboard reach for timeline and lane handles) · **Evidence:** `Sources/LuttyApp/` has ~391 `accessibilityLabel` uses; Reduce Motion is checked only in `OptionTooltip.swift`; Increase Contrast and Differentiate Without Colour are checked in only three files.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §6 & §7 (absorbed per settled decision `OA-6`); [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §D; [Plan 33](33-style-controls-brushes-and-media-tray-NEXT.md).
- **Pattern:** Cross-cutting quality bar supporting [UXP-11](#uxp-11-labels-over-glyphs) and [UXP-12](#uxp-12-gesture-grammar).
- **Severity:** major · **Effort:** L.
- **Experience change:**
  - Establish Plan 97 §6 as a binding acceptance bar cited by every `*-UI-NEXT` plan (`OA-6`):
    1. **Labels, values and hints:** Every interactive control has an `accessibilityLabel`, an `accessibilityValue` where stateful, and an `accessibilityHint` where non-obvious. Sliders, segments and toggles expose `.isSelected` and formatted values. Allowed icon-only controls (`UX-012`) always carry label and help text. Add a static accessibility lint script beside `Scripts/test_section_inventory.py` flagging unlabeled buttons, menus and pickers.
    2. **Full keyboard reach:** Every pointer-driven control has a keyboard equivalent — timeline trims and lane handles, Moment ends, crop handles, and Unify storyboard reorder all step with arrow keys when focused, with visible focus rings and logical tab order.
    3. **System accessibility preferences:**
       - *Reduce Motion:* replace spring/slide transitions (popovers, rail spotlight, lane animations) with short fades or instant updates.
       - *Increase Contrast:* strengthen hairline dividers, selection rings, and dimmed-at-default `↺` arrows.
       - *Differentiate Without Colour:* add explicit glyphs wherever colour alone conveys meaning (Pick/Reject tints, amber stale dots, cut ticks, Moment brackets, failure badges).
       - Default dark appearances (`Near Black` and `Graphite`) remain visually unchanged when system settings are off.
    4. **Hit targets:** All draggable handles, badges and chips expose at least a `24 × 24 pt` hit target even when drawn visually smaller.
    5. **Hands-on VoiceOver & motion verification:** Carried on every UI plan's live GUI checklist.
- **Code anchors:** `../Sources/LuttyApp/LuttySettings.swift` (`LuttyTheme` contrast/motion helpers), `../Sources/LuttyApp/OptionTooltip.swift` (existing Reduce Motion handling), `../Sources/LuttyApp/EditorControls.swift`, `../Sources/LuttyApp/LuttyDisclosure.swift`, `../Scripts/` (new static AX check beside `test_section_inventory.py`).
- **CLI, Automation and undo:** Presentation and keyboard-routing only; keyboard equivalents dispatch existing undoable, Automation-recorded actions.
- **Acceptance checks:**
  - Static AX lint flags zero unlabeled buttons/menus across `Sources/LuttyApp/`.
  - Headless contrast check confirms WCAG AA contrast on Near Black and Graphite surfaces (and enhanced borders under Increase Contrast).
  - Live GUI checklist completes a keyboard-only and VoiceOver walkthrough of every `UX-206` workflow with Reduce Motion, Increase Contrast, and Differentiate Without Colour verified.

---

### UX-203 — One slider behaviour everywhere

- **Sources:** `plan97-§7` (sliders: drag, scroll, type a value, reset, undo as one step), `plan34-A7` (inconsistent reset targets and readout precision) · **Evidence:** `LuttyInlineSliderRow` (`EditorControls.swift:575`) coexists with bespoke slider rows; Plan 34 §A7 documented whole-percent rounding hiding `4.5%` and inconsistent reset targets.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §7; [Plan 34](34-brush-layers-adjustments-UI-NEXT.md) §B2 rule 5 & §C3; [Plan 33](33-style-controls-brushes-and-media-tray-NEXT.md).
- **Pattern:** [UXP-7 Reset and undo grammar](#uxp-7-reset-and-undo-grammar) · [UXP-12 Gesture grammar](#uxp-12-gesture-grammar).
- **Severity:** minor · **Effort:** M.
- **Experience change:**
  - Make `LuttyInlineSliderRow` (`EditorControls.swift:575`) the single value-slider implementation across the entire app, enforcing six uniform rules:
    1. **Drag & single undo:** Dragging updates live and commits the entire drag as one undo step with a named label (`"Exposure"`), using the shared 650 ms coalescing window.
    2. **Scroll & keyboard nudges:** Scrolling over the track nudges by one step (`⇧` nudges by 10 steps); arrow keys do the same when focused; `Home` / `End` jump to bounds.
    3. **Direct numeric entry:** Double-clicking the numeric readout opens an inline text field accepting typed values with units (`Return` commits, `Esc` cancels; out-of-range values clamp with an inline cue).
    4. **Reset to documented/configured default:** Clicking `↺` or double-clicking the slider knob resets to the slider's documented default — or the user-configured Settings default where one exists (e.g. brush Size/Hardness/Opacity in Plan 34). `↺` stays visible and dimmed at default (`O-21`).
    5. **Honest readout precision:** Readouts always display enough decimal places to represent their exact default and step size (`4.5%` never rounds to `"5%"`).
    6. **Fine control & documented exceptions:** `⌥`-drag engages fine precision. Non-linear sliders that cannot follow a linear rule (such as Shot Speed's logarithmic scale) document their exception in the component guide (`UX-205`).
- **Code anchors:** `../Sources/LuttyApp/EditorControls.swift` (`LuttyInlineSliderRow` line 575), `../Sources/LuttyApp/SliderReset.swift`, `../Sources/LuttyApp/PictureAdjustmentControls.swift`, `../Sources/LuttyApp/AudioPanel.swift`, `../Sources/LuttyApp/TextPanel.swift`, `../Sources/LuttyApp/SegmentSpeedPopover.swift`.
- **CLI, Automation and undo:** Every drag, scroll, keyboard nudge, typed commit, and reset routes through the same undoable, Automation-recorded setter. No CLI change.
- **Acceptance checks:**
  - Unit tests verify readout precision (e.g. `4.5%`), clamping feedback, configured-default resets, and single-step undo coalescing on `LuttyInlineSliderRow`.
  - No bespoke slider row duplicates `LuttyInlineSliderRow` outside exceptions listed in `DESIGN.md`.

---

### UX-204 — Progress, empty, error and stale states follow one contract

- **Sources:** `plan97-§5`, `plan00-exp§1` (download card states), `plan41-states`, `plan10-states`, `plan31-states` (stale rule) · **Evidence:** Stabilisation, Smart Masks, and Depth each write custom failed and stale copy in `StabilisationControls.swift`, `StyleLayerMaskRow.swift`, and `DepthEffectsControls.swift`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §5; [Plan 00](00-on-device-ml-foundation-NEXT.md); [Plans 10, 11, 41](41-stabilisation-NEXT.md); [Plan 31](31-shot-matching-NEXT.md) (Stale rule).
- **Pattern:** [UXP-14 Learn in place](#uxp-14-learn-in-place) · [UXP-6 Status contract](#uxp-6-status-contract) · [UXP-9 Explain the unavailable](#uxp-9-explain-the-unavailable).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Codify a five-state UI contract in `DESIGN.md` and migrate Stabilisation, Smart Masks, Depth, Cull, Moments, Shot Match, and the model store onto shared state components:
    1. **Progress:** Any operation lasting > `0.5 s` shows inline progress (determinate whenever total work is known); anything > ~`3 s` is cancellable both in place and in Jobs. Labels name work and units (`"Tracking 42 / 240 frames"`).
    2. **Empty:** Always states what belongs here and offers the next action or matching tutorial ([UXP-14](#uxp-14-learn-in-place)), e.g. `"Press M to mark a moment, or Find Moments"`.
    3. **Error:** One consistent visual form: warning glyph + plain-language cause + at least one remedy button (`"Could not track camera motion reliably — [Retry] [Turn Off]"`). Never a dead end.
    4. **Stale:** Amber dot (paired with a glyph under Differentiate Without Colour) + `"Needs update"` + one explicit refresh action. Past edits never mutate silently (generalising Shot Match's rule app-wide).
    5. **Destructive:** Undoable actions commit with an inline Undo notice (`UX-016`) rather than a confirmation dialog; only irreversible file or preference resets confirm.
- **Code anchors:** New shared state views (`LuttyEmptyState`, `LuttyErrorBanner`, `LuttyStaleBanner`) in `../Sources/LuttyApp/EditorControls.swift`; migrations in `../Sources/LuttyApp/StabilisationControls.swift`, `../Sources/LuttyApp/StyleLayerMaskRow.swift`, `../Sources/LuttyApp/DepthEffectsControls.swift`, `../Sources/LuttyApp/ShotMatchControls.swift`, `../Sources/LuttyApp/ML/ModelDownloadViews.swift`.
- **CLI, Automation and undo:** Copy and presentation only; remedy buttons invoke existing workspace actions.
- **Acceptance checks:**
  - All seven inventoried ML/analysis surfaces adopt the five-state contract with no dead-end error strings and no silent stale recomputation.
  - Inline downloads respect tab switching (switching tabs during an inline download never auto-fires the feature; cancelling during `"Optimising for this Mac…"` and quitting mid-download clean up cleanly).

---

### UX-205 — A token and component guide with a drift check, and no visible change

- **Sources:** `plan97-§2` (Tokens, Components, Icons), `plan97-deliverables` 3 & 6 · **Evidence:** `LuttyTheme` (`LuttySettings.swift:751`) defines only four fonts and core surfaces; views set literal font sizes (`.font(.system(size: 9/10))`) and corner radii (`3`, `4`) directly; Plan 34 §A4 found two different brush glyphs.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §2 and Deliverables 3 & 6; [Plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md); [UI foundation proposal](ui-foundation-proposal-NEXT.md).
- **Pattern:** [UXP-11 Labels over glyphs](#uxp-11-labels-over-glyphs) (one SF Symbol per meaning).
- **Severity:** minor · **Effort:** M.
- **Experience change:**
  - Preserve Lutty's current visual look pixel-for-pixel while eliminating scattered style literals:
    1. **Tokens (`LuttyTheme`):** Name the exact values already in use across `LuttyApp` — spacing scale, corner radii, caption/micro fonts, semantic colours (success, warning, error), control heights, and animation durations — choosing today's most common literal for each token so no screen changes visually.
    2. **Component guide (`DESIGN.md`):** Document one canonical implementation per UI kind (`LuttyIconButton`, `LuttyPicker`, `LuttySegments` icon & titled, `LuttyInlineSliderRow`, `LuttyDisclosure`, `LuttyIconMenu`, list rows, tiles, badges, chips, sheets, `StatusItem`, `CanvasModeBar` (`UX-005`), `PrimaryActionHeader` (`UX-015`), `AnalysisInspectorStatusRow` (`UX-200`), `LuttyErrorBanner`/`LuttyStaleBanner` (`UX-204`)) with when-to-use rules and documented exceptions.
    3. **Icon registry (`DESIGN.md`):** Publish a one-SF-Symbol-per-meaning table (`↺` strictly for reset-to-default; single canonical brush symbol; single sparkles symbol for Enhance).
    4. **Drift check script:** Add a static check script (`Scripts/check_theme_literals.py`) scanning `Sources/LuttyApp/` for raw font sizes, literal colours, and raw corner radii outside an explicit allowlist, failing CI on new drift.
    5. **Visual regression proof:** Re-capture with `Scripts/ui-capture/lutty_ui.py` before/after token extraction and compare against `.build/ui-capture/tour-0.10.0` to verify zero unintended visual change.
- **Code anchors:** `../Sources/LuttyApp/LuttySettings.swift` (`enum LuttyTheme` line 751), `../Sources/LuttyApp/EditorControls.swift`, `../DESIGN.md`, `../Scripts/check_theme_literals.py` (new).
- **CLI, Automation and undo:** None (purely theme tokens, documentation, and static linting).
- **Acceptance checks:**
  - `Scripts/check_theme_literals.py` passes with zero unallowlisted raw font, colour, or radius literals.
  - `DESIGN.md` contains the complete token list, component guide, and SF Symbol table.
  - Visual diff of token-migration captures shows no unintended look-and-feel shift on Near Black or Graphite.

---

### UX-206 — End-to-end workflow targets as the acceptance test for each UI plan

- **Sources:** `plan97-§3` (workflows table), `plan97-verification` (workflow counts) · **Evidence:** Plan 97 Stage 2 was never run; `.build/ui-capture/tour-0.10.0` provides the baseline captures.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §3 & Verification.
- **Pattern:** [UXP-1 Disclosure ladder](#uxp-1-disclosure-ladder) · [UXP-2 Primary action header](#uxp-2-primary-action-header).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - Adopt Plan 97's eleven end-to-end workflows in [Absorbed from plan 97](#end-to-end-workflow-step-count-targets-ux-206) as measured acceptance tests owned by their respective `*-UI-NEXT` plans:
    - *Style one photo* → [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md)
    - *Fix and trim a clip* → [62](62-visual-nle-timeline-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md)
    - *Cull and batch a shoot* → [67](67-media-library-and-culling-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md)
    - *Folder to film* → [68](68-unify-tab-UI-NEXT.md)
    - *Find the good part of a long clip* → [62](62-visual-nle-timeline-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md)
    - *Add a title and watermark* → [73](73-audio-and-text-UI-NEXT.md)
    - *Apply one edit to many* → [74](74-export-and-batch-UI-NEXT.md)
    - *Record a talk*, *Tidy a meeting recording*, *Present live* → [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md)
    - *Set the app up* → [96](96-settings-and-configuration-pass-UI-NEXT.md), [98](98-help-and-tutorials-pass-UI-NEXT.md)
  - For each workflow, record a baseline count (clicks, key presses, tab changes, waits) on `v0.10.0` alongside the minimum-feasible **target**.
  - A UI plan is complete only when its workflows meet their targets (or explicitly justify any remaining gap). Any structural change needed to close a gap (tab order, control placement) requires owner agreement one change at a time.
  - Re-walk affected workflows after each UI plan merges and update the live table in Plan 65.
- **Code anchors:** `../Scripts/ui-capture/lutty_ui.py` (capture evidence), baseline `.build/ui-capture/tour-0.10.0/`.
- **CLI, Automation and undo:** Measurement and acceptance protocol only; no behaviour change.
- **Acceptance checks:**
  - All eleven workflows have recorded `v0.10.0` baseline counts and step-count targets before Level 2 tab plans land.
  - Every UI plan records its post-change workflow count and hands-on walk status before closing.

---

### UX-207 — System feedback for long jobs and snaps

- **Sources:** `plan97-§7` (small system feedback from Plan 94: trackpad tick, Dock progress, background notification) · **Evidence:** No use of `NSHapticFeedbackManager`, `NSDockTile`, or `UNUserNotificationCenter` exists in `Sources/LuttyApp/`.
- **Extends:** [Plan 97](97-ui-polish-pass-LATER.md) §7; [Plan 94](94-macos-platform-apis-NEXT.md); coordinates with [Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (`UX-254` Dock progress & finish notice).
- **Pattern:** [UXP-6 Status contract](#uxp-6-status-contract) · [UXP-12 Gesture grammar](#uxp-12-gesture-grammar).
- **Severity:** polish · **Effort:** M.
- **Experience change:**
  - Add three light, macOS-native system feedback signals (all strictly view-only; never triggered in CLI or headless capture runs):
    1. **Dock progress & badge:** While an export, batch, or long analysis runs, render a determinate progress bar on `NSApp.dockTile` and badge the active job count (shared with `BackgroundJobs` in [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-254`). Clear both immediately on completion or cancellation.
    2. **Background completion notification:** When a job taking > ~`10 s` finishes or fails while Lutty is inactive, post one `UNUserNotificationCenter` notification per batch (`"Exported 12 files to Exports/"` with `Show in Finder` action; failure names its cause). Controlled by a toggle in `Settings › Interface` (default **On**); request notification permission only on the first relevant job, never on app launch.
    3. **Snap haptics:** Fire a subtle `NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)` tick when a crop edge, straighten angle, slider detent at default, or timeline handle snaps to a guide, playhead, or cut — exactly one tick per snap and silent during free movement.
- **Code anchors:** `../Sources/LuttyApp/BackgroundJobs.swift` (shared job-state source), `../Sources/LuttyApp/ExportAppDelegate.swift` (`NSApp.dockTile`, `UNUserNotificationCenter`), `../Sources/LuttyApp/CropOverlay.swift`, `../Sources/LuttyApp/EditorControls.swift` (`LuttyInlineSliderRow` default detent), `../Sources/LuttyApp/Timeline/NLETimelineView.swift`, `../Sources/LuttyCore/Settings/SettingsRegistry.swift` (notification toggle).
- **CLI, Automation and undo:** View-only; notification toggle is an app preference outside edit history and Automation. Suppressed when running headless or via `lutty-cli`.
- **Acceptance checks:**
  - Running a multi-file export shows a live Dock progress bar and job badge that clear on finish or cancel, and posts a single macOS notification with `Show in Finder` when Lutty is backgrounded (>10 s).
  - Dragging a slider across its default detent, snapping a crop edge, or snapping a timeline handle fires exactly one alignment haptic tick per snap.
  - Headless tests and CLI commands never invoke `NSDockTile`, `UNUserNotificationCenter`, or `NSHapticFeedbackManager`.

---

## Absorbed from plan 97

Per settled decision `OA-6` and TRIAGE §9.3, [97-ui-polish-pass-LATER.md](97-ui-polish-pass-LATER.md) is deferred to the end of the Deferred table because the v0.10.0 twelve-report review already executed its audit. Everything still active from Plan 97 moves permanently into Plan 65 below; `97-ui-polish-pass-LATER.md` retains only a short scope to re-run a full-app expert review against Plan 65's principles and patterns once the entire `*-UI-NEXT` overhaul lands.

### 1. Screen and state atlas method (Plan 97 §1)

- **Capture harness:** `Scripts/ui-capture/lutty_ui.py` (`tour` + complex-state pass) replaces Plan 97's manual screenshot plan, capturing full-window PNGs (`shots/`), inspector/tray crops (`crops/`), accessibility trees (`ax/`), rendered menu dumps (`menus/`), and a `MANIFEST.md` index.
- **Baseline:** `.build/ui-capture/tour-0.10.0` (Lutty `v0.10.0` build 228) is the fixed before-overhaul baseline.
- **Coverage matrix:** Every tab and subtab in both appearances (`Near Black` and `Graphite`); empty, loading, populated, error, and background-working states; narrow, wide, and smallest supported window sizes; still, video, and mixed selections; and each inspector section expanded (`--expanded-pN`).
- **Remaining atlas states to capture during implementation** (from TRIAGE Appendix 8.3): Record `Review`, `Composite`, `Stream` (Off Air / On Air), Layout Studio with handles/snap guides, and inspector crops; populated Unify storyboard & draft lifecycle; `photo-batch`, mixed Batch `Export Set` & `Carousel`, Export Queue in flight, and populated Workflows; Settings `Interface`, `Editing`, `On-Device Models`, `AI Generation`, and Shortcuts recording/conflict states; active tutorial spotlight/callout and History scrolling/Redo branch.

### 2. Token, component and icon guide with drift check (Plan 97 §2, Deliverables 3 & 6 — `UX-205`)

- **No visual change:** `LuttyTheme` (`Sources/LuttyApp/LuttySettings.swift:751`) is extended with named tokens for spacing, radii, caption/micro fonts, semantic colours (`success`, `warning`, `error`), control heights, and animation timings derived strictly from today's most common literals so no screen changes look or feel.
- **Component & icon guide (`DESIGN.md`):** Documents the single approved implementation for every UI primitive (buttons, pickers, icon & titled segments, inline slider row, disclosures, menus, rows, tiles, badges, chips, sheets, `StatusItem`, `CanvasModeBar`, `PrimaryActionHeader`, `AnalysisInspectorStatusRow`, state banners) plus a one-SF-Symbol-per-meaning registry.
- **Drift check:** `Scripts/check_theme_literals.py` flags raw font sizes, colours, and corner radii outside an explicit allowlist.

### 3. End-to-end workflow step-count targets (Plan 97 §3 — `UX-206`)

Each `*-UI-NEXT` plan uses its assigned workflows as measured acceptance tests. Walk each end to end (counting clicks, key presses, tab changes, and waits, noting any hesitation) on `v0.10.0` for the baseline and again after the owning plan lands:

| # | Workflow | Starts | Ends | Owning UI plan(s) | Baseline (`0.10.0`) | Target | Post-overhaul |
|---|---|---|---|---|---|---|---|
| 1 | **Style one photo** | Open a RAW | Exported JPEG | [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 2 | **Fix and trim a clip** | Open a clip | Exported video with a cut, colour and clean sound | [62](62-visual-nle-timeline-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 3 | **Cull and batch a shoot** | Open a folder of 200 | Picks exported with one style | [67](67-media-library-and-culling-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 4 | **Folder to film** | Open a folder of clips | A Unify Reel, tweaked and exported | [68](68-unify-tab-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 5 | **Find the good part of a long clip** | Open a 20-minute clip | That part cut out and exported | [62](62-visual-nle-timeline-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 6 | **Add a title and watermark** | An edited clip | The same clip with text | [73](73-audio-and-text-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 7 | **Apply one edit to many** | One edited item | Twenty matching items | [74](74-export-and-batch-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 8 | **Record a talk** | Record tab | Composited export | [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 9 | **Tidy a meeting recording** | One Zoom export | A cleaned, re-laid-out video | [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 10 | **Present live** | Record tab | On air in a call | [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |
| 11 | **Set the app up** | First launch | Preferred settings and shortcuts | [96](96-settings-and-configuration-pass-UI-NEXT.md), [98](98-help-and-tutorials-pass-UI-NEXT.md) | *record on 0.10.0* | *min feasible* | *re-walk after merge* |

### 4. States contract (Plan 97 §5 — `UX-204`)

- **Progress:** Shown in place for work > `0.5 s` (determinate when total is known); cancellable in place and in Jobs for work > ~`3 s`; names the work and unit.
- **Empty:** States what belongs here and offers the first action or matching tutorial ([UXP-14](#uxp-14-learn-in-place)).
- **Error:** Warning glyph + plain cause + one or more remedy buttons; never a dead end.
- **Stale:** Amber dot (+ non-colour glyph under Differentiate Without Colour) + `"Needs update"` + explicit refresh action; past edits never mutate silently.
- **Destructive:** Undoable actions commit with an inline Undo notice ([`UX-016`](#ux-016--preview-before-commit-and-an-undo-notice-instead-of-a-confirm)); only irreversible actions confirm.
- *(Note: Plan 97 §5's running-version display in the status bar is tracked in [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-209`.)*

### 5. Accessibility baseline (Plan 97 §6 — `UX-202`, `OA-6`)

Stays permanently in Plan 65 (not deferred to Plan 99): every control has a label, value where stateful, and speakable hint; full keyboard reach with visible focus rings across timeline handles, moments, crop handles, and storyboard reorder; `Reduce Motion`, `Increase Contrast`, and `Differentiate Without Colour` honoured across shared theme and controls; minimum `24 × 24 pt` hit targets; static AX check in `Scripts/`; and mandatory keyboard-only + VoiceOver live GUI walk per workflow. Both `Near Black` and `Graphite` appearances are verified at the smallest supported window size with no visual redesign.

### 6. Slider behaviour (Plan 97 §7 — `UX-203`)

Single implementation (`LuttyInlineSliderRow`): live drag committed as one coalesced undo step, track scroll and arrow-key stepping (`⇧` = 10×, `Home`/`End` = bounds), double-click readout for exact numeric entry with units (`Return` commits, `Esc` cancels, out-of-range clamps with cue), `↺` and double-click knob reset to documented/configured default, `⌥`-drag for fine control, and readout precision sufficient to show the exact default.

### 7. System feedback (Plan 97 §7 / Plan 94 — `UX-207`)

View-only native macOS feedback suppressed in CLI/headless runs: Dock icon progress bar + active-job badge while long jobs run (coordinating with [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-254`), one `UNUserNotificationCenter` notice per batch when a >`10 s` job finishes or fails while backgrounded (with `Show in Finder` and a Settings › Interface toggle, default On), and a single `NSHapticFeedbackManager` alignment tick when crop edges, straighten angles, slider default detents, or timeline handles snap.

### 8. Process rules (Plan 97 Deliverables, Verification & Risks)

1. **Every finding is fixed, or declined by the owner with a reason.** Nothing is silently dropped during implementation.
2. **Sequence, not drop.** Scope is managed by ordering stages and waves so each slice can ship cleanly on its own — never by trimming quality bars or dropping accepted items.
3. **Structure changes need owner agreement, one by one.** Any change to tab order, rail structure, or primary control placement beyond the settled `O-1`–`O-24` / `OA-1`–`OA-6` decisions requires explicit owner sign-off.
4. **The hands-on checklist is mandatory.** Headless builds and static screenshots cannot judge motion, trackpad feel, focus rings, or VoiceOver; every plan's live GUI checklist is a required sign-off gate, not an optional extra.

---

## Adoption matrix

Which `*-UI-NEXT` plan adopts which shared pattern (`●` = primary implementer / defines shared component; `✓` = adopts shared pattern):

| Plan | UXP-1 Ladder | UXP-2 Action Hdr | UXP-3 Applied | UXP-4 Mode Bar | UXP-5 Scope | UXP-6 Status | UXP-7 Reset/Undo | UXP-8 Glossary | UXP-9 Unavail. | UXP-10 Menus | UXP-11 Labels | UXP-12 Gestures | UXP-13 Truth | UXP-14 Learn | UXP-15 Dest. |
|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| **[65 Foundations](65-ux-foundations-UI-NEXT.md)** | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● |
| **[57 Shell & Layout](57-sections-reset-and-layout-fixes-UI-NEXT.md)** | ✓ | — | ✓ | ✓ | — | ✓ | — | ✓ | ✓ | ✓ | ✓ | — | — | — | — |
| **[58 Split Status Trays](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)** | — | — | ✓ | ✓ | ✓ | ● | ✓ | ✓ | — | — | — | — | — | ✓ | — |
| **[66 Transport & Preview](66-transport-and-preview-UI-NEXT.md)** | — | — | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | — | — |
| **[67 Media & Culling](67-media-library-and-culling-UI-NEXT.md)** | ✓ | ✓ | ✓ | ✓ | ✓ | — | — | ✓ | ✓ | ✓ | ✓ | — | — | ✓ | — |
| **[34 Styles Tab](34-brush-layers-adjustments-UI-NEXT.md)** | ✓ | — | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | — | — |
| **[69 Picture Tab](69-picture-tab-UI-NEXT.md)** | ✓ | — | ✓ | ✓ | — | — | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ | — | ✓ |
| **[73 Audio & Text](73-audio-and-text-UI-NEXT.md)** | ✓ | — | ✓ | ✓ | — | — | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ | ✓ | ✓ |
| **[62 NLE Timeline](62-visual-nle-timeline-UI-NEXT.md)** | — | — | ✓ | — | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | — | ✓ | — | ✓ | — |
| **[74 Export & Batch](74-export-and-batch-UI-NEXT.md)** | ✓ | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ | — | ✓ | — | ✓ | — | ✓ |
| **[63 Workflows](63-visual-workflow-node-editor-UI-NEXT.md)** | ✓ | ✓ | — | — | ✓ | — | — | ✓ | ✓ | — | — | — | — | — | — |
| **[64 Record Tab](64-record-tray-media-and-timeline-integration-UI-NEXT.md)** | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| **[68 Unify Tab](68-unify-tab-UI-NEXT.md)** | ✓ | ✓ | ✓ | — | ✓ | ✓ | — | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ | ✓ |
| **[96 Settings](96-settings-and-configuration-pass-UI-NEXT.md)** | ✓ | — | ✓ | — | — | — | ✓ | ✓ | — | ✓ | — | — | — | ✓ | — |
| **[93 Command Palette](93-command-palette-UI-NEXT.md)** | — | — | — | — | — | — | — | ✓ | ✓ | ✓ | — | — | — | ✓ | — |
| **[98 Help & Tutorials](98-help-and-tutorials-pass-UI-NEXT.md)** | ✓ | — | ✓ | — | — | ✓ | — | ✓ | — | — | — | — | — | ● | — |

### Build order (dependency waves)

```text
Wave 0 (Foundations)    65 UX Foundations
                           ├── Stages 1–8 (blocking components & contracts)
                           └── Parallel quality slices (UX-200–UX-207)
                                  │
Wave 1 (Shell & Trays)  57 Shell & Layout (incl. left/right bias, rail)
                        58 Split Status Trays & Info Area
                                  │
Wave 2 (Core Editing)   66 Transport & Preview  ·  34 Styles  ·  69 Picture  ·  73 Audio & Text  ·  62 Timeline
                                  │
Wave 3 (Flow & Output)  67 Media & Culling ──► 74 Export & Batch ──► 63 Workflows     ·     64 Record
                                  │
Wave 4 (Meta & Unify)   68 Unify (after 62 Stage 3, Unify thread)   ·   96 Settings ──► 93 Command Palette Index
                                  │
Wave 5 (Docs & Guide)   98 Help, Tutorials & Onboarding (documents the settled interface)
                                  │
Deferred                97-ui-polish-pass-LATER (re-run full-app expert review after Wave 5)
```

Compact summary: **`65 → 57/58 → 66/34/69/73/62 → 67/74/63/64 → 68/96/93 → 98 → deferred 97`**.

Per `AGENTS.md`, run at most two compiling agents in parallel within any wave (for example `34 + 69`, then `66 + 62`, then `73 + 67`). Wave 1 (`57` and `58`) must land before Wave 2 so left/right region hosts and the split trays exist before tabs wire new summaries, popovers, and status outputs.

## Stages, Invariants and Verification

### Stages and slices

**Dependencies:** Builds on `ui-foundation-proposal-NEXT.md` (done). Blocks every other `*-UI-NEXT` plan (`57`, `58`, `66`, `34`, `69`, `73`, `62`, `67`, `74`, `63`, `64`, `68`, `96`, `93`, `98`).
**Size:** **XL** (8 blocking foundation stages + 2 immediate quick wins + 8 parallel quality slices).

#### Quick wins (ship first, S effort)

1. **`UX-006` hint-clear slice:** clear stale tool hints immediately on tab switch (one-line precedence fix in the status input so an inactive tab's hint never lingers over a newly opened tab).
2. **`UX-012` Icon-only policy:** publish the allowlist (`LuttyIconOnlyPolicy`) and lint rule so Wave 2 quick wins (`UX-026` transport file actions, `UX-074` rumble/wind fix) have an enforceable standard immediately.

#### Blocking stages (1–8, strictly ordered)

| Stage | Items | Deliverables | Unblocks |
|---|---|---|---|
| **Stage 1 — Glossary, autos & tooltips** | `UX-001`, `UX-002`, `UX-003` | Single en-GB display string catalogue (`LuttyGlossary`), the five canonical auto-tool names (`Enhance`, `Auto Adjust`, `Normalise Source`, `Input Profile`, `Remember My Tweaks`), `LuttyTooltip` component (`Title Case` + 1–2 sentences + ~3 s display), retired-terms & palette synonyms registry, and static glossary-scan script. | Every `*-UI-NEXT` plan (all new labels, headers, tooltips, and palette synonyms). |
| **Stage 2 — Status contract** | `UX-006` (paired with `[58]` `UX-131`/`UX-132` and `[57]` `UX-133`/`UX-134`) | `StatusTrayModel` defining the preview tray (left/middle/right zones, ending at preview's right edge) and the inspector info area, per-tray precedence ladders, and `Reset UI · Jobs · History · Revert Edits` slot ordering (`OA-1`, `OA-2`). | `58` (split trays), `57` (shell & left/right bias), and every tab that writes status or info-area lines. |
| **Stage 3 — Summary generator** | `UX-004` | Shared `EditSummaryGenerator` producing concise human summaries (`≤ 40` chars, blank at default for edit sections, always-shown value for configuration sections, `"·"` separator, `+N` overflow). | `58` (info area), `34`, `69`, `73`, `62`, `67`, `74`, `64`, `68`, `96`. |
| **Stage 4 — On-canvas mode bar** | `UX-005` (with `[66]` `UX-029` passive Original label) | Shared `CanvasModeBar` overlay component (top-centre pill, non-modal, one primary/Cancel/Done exit path, explicit Apply / Discard / Keep Editing prompt on dirty navigation per `O-4`, single active mode enforcement, export-exclusion guarantee). | `66` (Compare/Original), `34` (Paint/Mask), `69` (Crop, Retouch, Depth Pick), `67` (Cull/Compare Best), `73` (Text drag), `64` (Layout Studio/Regions). |
| **Stage 5 — Scope & disabled reasons** | `UX-007`, `UX-010` | Shared `FileScopeLabel` (`Current file` / `N selected` / `Current shot` / `N shots` / `All in library` + active-filter chip) and `ActionAvailability` / `.luttyDisabledReason(_:)` helper applying `UXP-9` (disable in-section/menu with plain reason; replace whole objectless group with one line). | `58`, `67`, `74`, `69`, `62`, `73`, `63`, `64`, `68`, `93`. |
| **Stage 6 — Reset, undo & preview grammar** | `UX-008`, `UX-009`, `UX-016` | Unified section/subheading reset `↺` (always visible, dimmed at default with `"Nothing to reset"`, placed before disclosure chevron, single-step Undo/Redo), standardised `EditHistory` action labels (`<Action> — <Target>` / `<Section> reset`), and `LivePreviewSession` contract (hover/live preview never pushes Undo; committed changes record one coalesced step; single first-run Undo notice). | `57`, `58`, `34`, `69`, `73`, `62`, `67`, `74`, `64`, `68`, `96`. |
| **Stage 7 — Menus, icons & gestures** | `UX-011`, `UX-012`, `UX-013` | `UXP-10` menu contract (≤ 8 items or grouped submenus, state checkmarks, disabled reasons, no silent no-ops), `UXP-11` icon-only audit enforcement, and `UXP-12` unified canvas gesture table (zoom/pan, `Space`, `\`, `Escape` priority stack, scroll/trackpad rules, right-click consistency). | `57`, `66`, `34`, `69`, `73`, `62`, `67`, `74`, `64`, `93`. |
| **Stage 8 — Disclosure ladder & primary action header** | `UX-014`, `UX-015` | Per-tab first-visit and post-`Reset UI` starting-section state machine (Table in §5: Styles → Style Library, Audio → Loudness, Text → Add Text, Record → Permissions then Sources; remembers user state thereafter per `O-1`), plus the shared `InspectorActionHeader` contract for tabs with a single primary verb. | `57`, `34`, `69`, `73`, `62`, `67`, `74`, `63`, `64`, `68`, `96`, `98`. |

#### Parallel non-blocking slices (`UX-200`–`UX-207`)

These run alongside Stages 1–8 and Wave 1–2 without blocking other plans from starting, but must all land before Wave 5 (`98 Help & Tutorials`) and before deferred `97-ui-polish-pass-LATER` re-runs:

- **Slice P1 (`UX-200`, `UX-201`):** Shared `AnalysisStatusView` (queued / downloading / optimising / analysing / ready / stale / failed + inline cancel & retry) and `ComputeOriginBadge` (`On-Device` / `Cloud` + privacy tooltip).
- **Slice P2 (`UX-202`):** Accessibility baseline (`OA-6`) — VoiceOver labels/values/hints on every shared control, full keyboard focus ring & tab order, Reduce Motion, Increase Contrast, Differentiate Without Colour, Dynamic Type sanity.
- **Slice P3 (`UX-203`):** Unified `LuttyInlineSliderRow` behaviour — click-to-type numeric entry, double-click reset, `⌥`-drag fine stepping, drag coalescing to one Undo step, mixed-value dash handling, stepped tick marks, subtle trackpad detent on zero/default.
- **Slice P4 (`UX-204`):** Shared visual states contract — hover, focus, pressed, selected, mixed, disabled, busy, stale, error tokens and non-colour differentiators across tiles, segments, badges, and selection rings.
- **Slice P5 (`UX-205`):** Token, component and icon guide (`LuttyTheme` documentation + `Scripts/check_theme_literals.py` drift check, zero visual change).
- **Slice P6 (`UX-206`, `UX-207`):** Workflow step-count target harness (11 end-to-end flows tracked against target caps) and system feedback policy (Dock badge/bounce, completion notifications, sound/haptic restraint, non-blocking inline banners vs modal alerts).

---

### Invariants

1. **Look and feel unchanged:** Near Black and Graphite themes, spacing rhythm, typography scale, dark chrome aesthetic, and `LuttyTheme` palette remain visually faithful; `UX-205` enforces drift checks without changing the visual design.
2. **Preview and export render the exact same pixels:** No foundation helper, summary, mode bar, or disclosure state may alter the Core Image / Metal / FFmpeg render graph.
3. **Overlays never leak into output:** Mode bars (`UXP-4`), safe-zone and framing guides, compare/Original labels, selection rings, hover previews (`UXP-13`), and inspector focus highlights are strictly viewer-layer overlays and must never render into Export, Batch, Unify output, or Save Frame.
4. **Full Undo, Automation and CLI parity:** Every committed action performed through a foundation control (`Revert Edits`, per-section `↺`, slider commit, mode-bar `Apply`) stays undoable in one clean step, records cleanly in Workflows/Automation when recording is active, and preserves CLI equivalence.
5. **Display strings vs stable identifiers:** Adopting en-GB spelling and the `UX-001` glossary changes user-visible UI copy, tooltips, Help, tutorials, and human-readable CLI summaries only. Persisted project JSON keys, preset identifiers, workflow step IDs, and existing CLI flag spellings remain backward-compatible (with en-GB CLI aliases where helpful, never breaking existing scripts).
6. **Zero silent commits and zero silent no-ops:** Navigating away from a dirty draft prompts Apply / Discard / Keep Editing (`O-4`); unavailable controls explain why (`UXP-9`); hover previews leave Undo history untouched (`UXP-13`).

---

### Verification

#### 1. Headless unit and contract tests

Run via `swift test` and the repo test scripts:

- **`EditSummaryGeneratorTests` (`UX-004`):** default edit sections return `nil`/blank; non-default edit sections format within `≤ 40` chars with `"·"` separators and `+N` overflow; configuration sections always return their active value; en-GB spelling verified.
- **`ActionAvailabilityTests` (`UX-010`, `UX-007`):** every disabled predicate produces a non-empty plain-English reason; `FileScopeLabel` covers single file, multi-selection, current shot, multiple shots, filtered library, and empty library.
- **`StatusTrayModelTests` (`UX-006`):** per-tray precedence (preview tray vs inspector info area); tool hints clear deterministically on tab switch; `Reset UI · Jobs · History · Revert Edits` zone assignment and Show Inspector recovery when inspector is hidden.
- **`DisclosureLadderTests` (`UX-014`):** first-visit starting section matches the §5 table for all 13 tabs (including Styles → Style Library, Audio → Loudness, Text → Add Text, Record → Permissions while not granted then Sources while empty); `Reset UI` restores starting sections; user collapse/expand choices persist across tab switches and relaunch.
- **`EditHistoryGrammarTests` (`UX-008`, `UX-009`, `UX-016`):** single-step Undo/Redo for section `↺`, coalesced slider drags, and mode-bar commits; zero Undo entries created during hover/live preview; history strings match `<Action> — <Target>`.
- **`CanvasModeBarTests` (`UX-005`, `UX-013`):** only one canvas mode active at a time; dirty-draft navigation triggers the Apply / Discard / Keep Editing gate; `Escape` priority stack resolves cleanly; export / Save Frame renders contain zero mode-bar or guide pixels.
- **`LuttyInlineSliderRowTests` (`UX-203`):** step rounding, numeric text entry clamping, double-click default reset, mixed-value sentinel preservation until edited.
- **Existing repo checks:** `Scripts/test_section_inventory.py` (updated for new starting-section defaults and section order) and `Scripts/test_cli.py` (confirming CLI flags and JSON schemas remain unbroken while human-readable labels honour the glossary).

#### 2. Glossary scan (`UX-001`)

Add and run a static check script (`Scripts/check_glossary.py`) across:
- `Sources/LuttyApp/` display strings, accessibility labels, tooltips, and menu titles;
- `Sources/LuttyCore/` user-facing display/error strings;
- `Resources/Tutorials/`, Help pages, and user-facing docs.

The script fails on:
- **US spellings in display strings:** `Color`, `Normalize`, `Center`, `Centered`, `Stabilization`, `Equalizer`, `Analyze`, `Reanalyze`, `License` / `Licenses` (outside a narrow allowlist for Swift/CoreImage/AppKit API identifiers, colour-space standards such as `sRGB`/`Display P3`, FFmpeg/CLI flags, and JSON keys);
- **Retired UI terms in display copy:** `Segment` / `Clip` (where `Shot` applies), `Level & Frame` / `Auto Level` / `Magic` (where the five canonical auto names apply), `Reset Edits` (must be `Revert Edits`), `Grab Frame` (must be `Save Frame`), `Expand Preview` as a menu title (must be `Hide Inspector` / `Show Inspector`), bare `Reset` where scope is ambiguous, `Auto-Mute` (must be `Silent`).
- **Palette synonym completeness check:** verifies every retired term in §4's synonym table maps to a live Command Palette entry so users searching old terms still find the renamed control.

#### 3. Theme-literal scan (`UX-205`)

Add and run `Scripts/check_theme_literals.py` across `Sources/LuttyApp/`:
- Flags raw `.font(.system(size: ...))`, literal `Color(red: ...)` / `Color(white: ...)` / hardcoded hex colours, raw `NSColor(...)`, and un-tokenised `.cornerRadius(...)` outside `LuttyTheme` and its explicit allowlist (for example image/LUT swatch previews, checkerboard alpha pattern, semantic film/histogram plot colours).
- Must pass with **zero unallowlisted hits** and verify zero visual drift against the baseline screenshots.

#### 4. Tooltip, icon-only and AX static checks (`UX-003`, `UX-012`, `UX-202`)

Run against the captured accessibility trees (`ax/*.json`) and static Swift inspection:
- Zero interactive controls without a non-empty `AXDescription` / accessibility label.
- Zero tooltip declarations with empty body strings or raw camelCase / internal symbol names.
- Zero icon-only buttons outside the `UX-012` allowlist without a visible text label.

#### 5. Capture-tool tour (`Scripts/ui-capture/lutty_ui.py`)

Run the standard tour plus the complex-state pass against a fresh build, comparing directly with baseline `.build/ui-capture/tour-0.10.0/`:
- **Themes:** Near Black and Graphite.
- **Window sizes:** minimum supported window (`820×570` / `960×640`), standard (`1280×820`), and wide (`1440×900+`), at both `340 pt` and `378 pt` inspector widths.
- **Affected states to capture and diff:**
  1. First-visit starting section open on all 13 tabs (`UX-014`), plus post-`Reset UI` state.
  2. Split trays (`UXP-6`): preview tray ending at preview's right edge with left toggles, middle Undo/Redo + last command, right `Reset UI · Jobs · History · Revert Edits`; inspector info area underneath the inspector column; hidden-inspector state showing `Show Inspector` recovery.
  3. Section headers with active `UX-004` summaries vs at-default blank headers, and per-subheading `↺` dimmed vs active.
  4. On-canvas mode bar (`UX-005`) in Crop, Brush, Retouch, and passive Original compare state, confirming no overlap with transport or trays.
  5. Disabled-control explanations (`UX-010`) on stills (e.g. Stabilisation `"Video only"`), empty library, and objectless menus.
  6. Complex-state pass (multi-edit clip + still, active Jobs, populated History, Analysis status cards `UX-200`, `On-Device` / `Cloud` badges `UX-201`).
  7. Remaining open atlas states from TRIAGE Appendix 8.3 (empty library, narrow inspector, modal sheets, popover open states).

#### 6. Live GUI checklist (mandatory hands-on sign-off)

Agents cannot verify live motion, trackpad feel, VoiceOver cadence, or real-time cancellation; a person must walk and check off every item below before Plan 65 is marked done (includes all hands-on checks assigned to `[65]` in TRIAGE Appendix 8.4):

- [ ] **Inline download interruption (Plan 00 / `UX-200`):** switch tabs during an inline model download and confirm the feature does not unexpectedly execute on return; cancel while the card reads `"Optimising for this Mac…"` and verify clean recovery; quit Lutty mid-download and verify clean state on relaunch.
- [ ] **Stepped sliders & disclosure indentation (Plan 34 / `UX-203`, `UX-205`):** verify stepped slider tick marks render crisply in Settings, and disclosure indentation aligns consistently across Layer, Mask and Adjustments.
- [ ] **Themes & minimum window (Plan 97 / `UX-204`, `UX-205`):** walk every screen in both **Near Black** and **Graphite** at the smallest supported window size; confirm no clipped labels, colliding tray items, or broken contrast.
- [ ] **Per-subheading reset `↺` on every tab (`UX-008`, `O-21`):** placed before the disclosure chevron, crisp hover state, dimmed at default with `"Nothing to reset"` tooltip, executes in a single Undo/Redo step with the `UX-009` history label.
- [ ] **Form alignment & keyboard/VoiceOver menus (`UX-202`, `UX-011`):** form value columns line up cleanly in Media, Unify, Export and Settings; pickers and icon menus open, navigate, announce disabled reasons, and dismiss cleanly by keyboard and VoiceOver.
- [ ] **Selected & disabled states under accessibility modes (`UX-202`, `UX-204`):** toggle macOS **Increase Contrast**, **Differentiate Without Colour**, and **Reduce Motion**; verify preset tiles, segments, badges, selection rings, and mode bars remain unmistakably distinguishable without relying on colour alone or motion.
- [ ] **Shared rows at narrow & standard inspector widths (`UX-203`, `UX-205`):** inspect `LuttyInlineSliderRow` (including mixed values, step rounding, click-to-type numeric entry, double-click reset, `⌥`-fine drag, single coalesced Undo step, and reset button) and `LuttySetting*` rows at both **340 pt** and **378 pt** inspector widths.
- [ ] **Status trays & tooltips (`UX-003`, `UX-006`, `OA-1`, `OA-2`):** confirm tool hints clear immediately on tab switch; confirm tooltips use Title Case, 1–2 plain sentences, and stay visible ~3 s; verify `Reset UI · Jobs · History · Revert Edits` separation and confirmation read-out.
- [ ] **Mode bar & dirty-draft safety (`UX-005`, `UX-013`, `UX-016`):** confirm hover/live preview creates zero Undo steps and shows the single first-run Undo notice once; confirm navigating away from a dirty draft prompts Apply / Discard / Keep Editing; confirm `Escape` exits in the documented priority order.
- [ ] **System feedback (`UX-207`):** verify long background job completion shows appropriate Dock/notification feedback without stealing focus or popping modal alerts mid-edit.
- [ ] **Workflow step-count & VoiceOver walk (Plan 97 / `UX-206`, `UX-202`):** walk all 11 end-to-end workflows in §7 using mouse, keyboard-only, and VoiceOver; verify each meets its step-count target and announces every state change cleanly.

