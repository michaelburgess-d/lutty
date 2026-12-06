# Lutty UX review — triage

*6 Dec 2026. Built from twelve expert UX reviews of Lutty 0.10.0:*
- *A-shell, B-media, C-preview, D-timeline, E-styles, F-picture, G-audio-text, H-record-unify, I-batch-export, J-settings-help, K-language-menus and L-complex-state;*
- *the capture tour in `.build/ui-capture/tour-0.10.0/`;*
- *a scan of every `Plans/*-NEXT.md` plan and of `OPEN_ISSUES.md`;*
- *the owner's added requirements 1–6.*

*Read-only: no code, plans or other files were changed, and no git command, build or app launch was run.*

**Method.**
1. **Extraction and verification.** All 152 findings were extracted, one per block. Every critical finding, and every claim that looked surprising, was checked against the screenshots, crops, AX trees, menu dumps and `Sources/LuttyApp/` at `main` `0fae324`; the captures postdate every source file checked.
2. **Clustering.** Findings were clustered into merged items, one primary home per finding. A finding split across items is marked "(part: …)".
3. **The shared framework.** The recurring problems were turned into six principles and fifteen patterns (section 2), and every item points at the pattern it implements.
4. **Owner additions.** The owner's requirements 1–3 were added as items, and requirements 4–6 were applied: the plan and issue scan, `-UI-NEXT` naming and Plan 97's deferral.

**Two capture-tool limits** affected some evidence:
- The menu-bar dump is taken without refreshing the menus, so the "File items disabled" claims are a load-time artefact.
- Menu dumps drop ⇧ and ⌥, and they omit checkmark images, so picker checkmarks exist even though the dumps do not show them.

**Confidence labels:**
- `verified`: the evidence or code was examined.
- `plausible`: consistent with the evidence, but not individually checked.
- `disputed`: a claim was found partly wrong; the reason is given in the item.

**Contents:**
1. Executive summary
2. Shared UX principles and patterns
3. Themes
- Owner additions
4. Merged recommendations
5. Proposed plan changes
6. Suggested sequencing
7. Conflicts and decisions for the owner
8. Appendix: exclusions, captures wanted, hands-on checks
9. Plan file operations



---

## 1. Executive summary

- **Scope and result.**
  - **Inputs:** twelve expert reviews with 152 findings, plus a scan of every `-NEXT` plan and `OPEN_ISSUES.md`.
  - **Items:** 183 merged recommendations:
    - 130 from the reviews;
    - 4 owner additions;
    - 49 open UI items from plans and issues.
  - **By severity:** 40 critical, 98 major, 42 minor and 3 polish.
  - **Plans:** they are grouped into sixteen `-UI-NEXT` plans that form one dependency-ordered overhaul (section 5).
  - **Exclusions:** no review finding was excluded whole. 67 sub-claims or parts were excluded, as factually wrong, already implemented, visual-only, or an alternative not adopted (section 8.1), along with 129 plan or issue entries, mostly already built (section 8.2).
- **The core diagnosis is consistent across all twelve reports.** Lutty's engine and models are strong, but the interface teaches its *filing system* instead of the *job*:
  - every tab opens as a list of collapsed nouns above a void;
  - the everyday control is third and collapsed;
  - the expert surface comes first.

  The same problems recur on every tab:
  - **(T1)** vocabulary drift;
  - **(T3)** invisible applied state;
  - **(T4)** modes without visible exits;
  - **(T5)** unclear scope;
  - **(T6)** a status line that goes stale;
  - **(T7)** reset and undo grammar;
  - **(T8)** disabled controls with no reason;
  - **(T9)** incomplete menus;
  - **(T10)** icon-only controls and hidden gestures.

  So the fix is a shared framework, not twelve local fixes.
- **The framework** (section 2) has six principles and fifteen patterns. Every item points at one pattern. Each pattern is built once in the new foundations plan (`65-ux-foundations-UI-NEXT.md`, which also absorbs Plan 97's principles) and then applied tab by tab.
- **The five changes with the most effect:**
  1. **What's applied, everywhere** (UX-004, UX-132): header summaries, an Edits line, edited markers and edited thumbnails, plus the owner's new **info area** under the inspector. It shows identity, scope, applied edits, mode and progress.
  2. **One on-canvas mode bar with explicit entry** (UX-005, UX-057, UX-059): brush, crop and retouch become visible and escapable. Picture stops starting a crop silently and stops committing it on tab change.
  3. **A disclosure ladder and a primary action header** (UX-014, UX-015, with UX-047, UX-071, UX-077, UX-096, UX-109): each tab opens on its first useful action, and Record, Export, Unify and Workflows always show their verb and its consequence.
  4. **One glossary, including the five autos and the scope words** (UX-001, UX-002, UX-007): Style, Adjustments, Enhance / Auto Adjust / Normalise Source, Shot, Preview Speed vs Shot Speed, Current / Selected / Shown / Picked.
  5. **The split status trays with a last-command read-out** (UX-131, UX-006, UX-009): controls under the preview; Undo/Redo naming exactly what they reverse; stale hints gone; History scoped to the current file.
- **The biggest single-area gaps:**
  - no timeline trimming, and double-click deletes a shot (UX-080, UX-081);
  - no visible Compare (UX-029);
  - Enhance runs blind (UX-028);
  - "Zoom" means three things in Picture (UX-060);
  - Settings opens on 151 shortcuts with no search (UX-118, UX-119);
  - Help has no search or entry point from where the user is stuck (UX-127).
- **Owner additions are folded in:**
  - the split trays and the info area (UX-131, UX-132);
  - Settings and Help pinned to the bottom of the rail, with no divider (UX-133);
  - a left/right-biased layout setting with CLI and `view` parity (UX-134).

  Reviewer items that conflicted were adapted (OA-1 to OA-3).
- **Plan structure.**
  - **New plans:** seven (65 foundations, 66 transport and preview, 67 media and culling, 68 Unify, 69 Picture, 73 Audio and Text, 74 Export and Batch).
  - **Renamed to `-UI-NEXT`:** nine (34, 57, 58, 62, 63, 64, 93, 96, 98).
  - **Deferred:** Plan 97 becomes `97-ui-polish-pass-LATER.md`.
  - **File operations:** none were performed (section 9).
- **Constraints held throughout:**
  - **Look and feel:** no visual-language change. Purely visual parts were excluded.
  - **Parity:** every committed action stays undoable, recorded by Automation and available from the CLI. New CLI surface is flagged per item: for example trim, remove-cut and close-gap, `settings interface.layout.side`, and the `view layout` fields.
  - **Rendering:** mode bars, guides, compare and overlays never render into export.
- **Owner decisions are needed before building.** There are 30 in total (O-1 to O-24 and OA-1 to OA-6). The ones that most affect the build:
  - O-1: first-visit starting sections (revises Plan 57);
  - O-2: Shot vs Section;
  - O-3 and O-4: explicit crop, and no silent commit;
  - O-8: timeline badges (revises Plan 62);
  - O-9: transport text labels (revises Plan 56);
  - O-11: the safe-zone guide's home.

---

## 2. Shared UX principles and patterns

The twelve reports describe the same small set of problems tab after tab. The overhaul therefore starts from six principles. Fifteen reusable patterns put them into practice. Every merged item in section 4 names the pattern it implements. A tab-level item must use the shared pattern and must not invent a local variant. Where reviewers proposed different variants, the chosen one is stated with the reason.

The six principles follow, each with the patterns that apply it.

| Principle | Patterns |
|---|---|
| **I. Start with the job, not the filing system.** | UXP-1 Disclosure ladder · UXP-2 Primary action header · UXP-14 Learn in place |
| **II. Show the state.** What is applied, what is selected, what the preview is showing. | UXP-3 What's applied · UXP-6 Status line contract · UXP-13 Preview truth |
| **III. Modes are visible and escapable.** | UXP-4 Mode bar · UXP-12 Gesture grammar |
| **IV. Say what an action touches.** | UXP-5 Scope and target grammar · UXP-9 Explain the unavailable · UXP-15 Destination-first output |
| **V. One language.** | UXP-8 Glossary and copy style · UXP-10 Command and menu contract · UXP-11 Labels over glyphs |
| **VI. Nothing is lost.** | UXP-7 Reset and undo grammar |

These extend Plan 97's written principles 1–13; they do not replace them. They are the operational rules that Plan 97's "Principles to judge against" lacked.

### UXP-1 — Disclosure ladder (levels 0 / 1 / 2)
- **Definition.** Every tab has three levels.
  - **Level 0** is what a first-time visitor sees. One *starting section* is open: the section holding the tab's first useful action. The tab's primary action (UXP-2) is visible. Every other section shows a header with a summary (UXP-3).
  - **Level 1** appears after the first relevant action: the controls that action makes relevant, opened once by state. For example, Loudness's target appears after Normalise is turned on, and Apply shows "Apply to N" once there is a selection.
  - **Level 2** is one deliberate, *named* step away: a labelled button, disclosure or menu item, never only a hover, right-click or double-click.

  Rules that apply at every level:
  - Sections are ordered by **task frequency, with problem badges**, not by pipeline or feature. When something needs attention, the badge raises it to the top; an example is a source that looks mis-decoded.
  - Inside a section, Plan 97's order holds: what it is, then the automatic action, the main controls, the advanced disclosure and the reset.
  - **Opening a disclosure never enters a tool or mode** (see UXP-4).
  - The user's own open/closed choices are remembered after the first visit. **Reset UI** returns each tab to its starting section, not to everything collapsed.
  - Settings and Help are destination tabs, and each opens on a calm first page (UX-118, UX-127).
- **Problem solved.** Every tab opens as a table of contents above a black void, with the everyday control third or fourth and collapsed. The expert surface is often first: Shortcuts in Settings, Style Layers in Styles, Retouch and Depth before Geometry in Picture, Record buried in Workflows.
- **Variants reconciled.** Three variants were proposed:
  - A-shell proposes a "starting section" per tab.
  - H and I propose "stateful default-open, once".
  - J proposes changing defaults only on Settings and Help.

  They are synthesised: one starting section, chosen by state where state matters. Examples: Record's Permissions while not allowed, and Sources while empty. All three keep Plan 57's collapse controls. The synthesis reverses Plan 57's all-collapsed default for the *first* visit only (owner decision O-1).
- **Sources.** A-02, B-01, E-01, F-03, G-02, G-08, H-01, H-06, H-09, I-01, I-02, I-10, J-01, J-07, K (Level-0 map), with all twelve disclosure maps.
- **Adopted by.** Every rail tab, plus AI, Workflows and Updates.

### UXP-2 — Primary action header
- **Definition.** A tab whose job ends in a verb pins that verb above all disclosures. The verbs are Record, Export, Make Reel, Run Workflow, Apply to Selection and Import. The pin holds the primary button and one *consequence line* that is always current. Examples:
  - "Export · Feed 4:5 · Current file · Beside source, in export/"
  - "Ready · FaceTime Camera · Mic · No screen"

  When the action is blocked, the line states the reason as a link that opens and highlights the section that fixes it. The button never hides inside a collapsed section. The text is generated from the same plan the CLI reports, such as `export plan`, so app and CLI cannot disagree.
- **Problem solved.** The Record button sits inside a collapsed section. Export has two competing actions, and its scope and destination are at the bottom. Unify's export is split across top, bottom and a save dialog. Workflows hides its run scope in split-button menus.
- **Variants reconciled.** H pins the header at the top; I moves the delivery section up and puts a summary above the button. The **top pin** is chosen because it is the only placement that survives every expanded state.
- **Sources.** H-01, H-02, H-13, I-01, I-02, I-10, B-01 (Import).
- **Adopted by.** Record › Capture/Composite/Stream, Export, Batch, Unify, Workflows, and Media (Import, when the library is empty).

### UXP-3 — What's applied (applied-state summaries)
- **Definition.** Four coordinated read-outs come from one derived summary generator per tab. The generator reads the committed edit model the CLI also reports; nothing is stored, and every read-out updates on undo, redo and file switch.
  1. **Collapsed-header summary.** It sits in the header's existing `detail:` slot, in secondary type, as `value · value`, with no label prefix (the header already names the subject). Middle truncation, full text in the tooltip.
     - **Edit sections** (Picture, Audio, Text, Styles) are **blank at their default**, so a non-blank header means "changed here". This mirrors the enabled reset arrow.
     - **Configuration sections** (Export, Batch, Record, Unify, Settings) **always show their current value**, because they have no neutral state.
  2. **An Edits summary line** under the tab title on editing tabs. Example: "Teal & Amber · 2 brushes · 9:16 crop · 3 spots". Each segment jumps to its section. The same string appears in Export ("Exports this file with: …"), Multi captions and Batch rows.
  3. **An edited marker.** One dot on a rail icon when the current file has non-default state owned by that tab. The same dot, already the Media grid's `isEdited` dot, appears on tray thumbnails. Thumbnails render the graded and cropped result.
  4. **Timeline badges show differences, not repeats.** File-wide effects appear once at the lane head; per-shot badges show only per-shot edits (see UX-084).
- **Problem solved.** A heavily edited file is chrome-identical to a clean one on Media, Export, Batch, the rail and the filmstrip. Auditing a file means opening every section or reading History.
- **Variants reconciled.** Three header formats were proposed:
  - G leaves neutral sections blank but writes "Off" and "Flat";
  - H always shows a value with a "Style:" prefix;
  - I always shows plain values.

  The edit/configuration split above resolves all three: it keeps G's signal value where neutral exists and H/I's always-on value where it does not. Plan 34 B2 rule 2 ("each section header names its subject through `detail:`") is the existing idiom.
- **Sources.** A-04, D-05, D-12, E-05, E-06, F-11, G-01, H-06, H-14, I-01, J-05, J-07, L-01, L-04, L-05, L-07, L-08, L-11, L-12, L-13, B-10.
- **Adopted by.** Every inspector section, the rail, the tray selector, the timeline, Export, Batch and Multi preview.

### UXP-4 — Mode bar (explicit entry, visible exit)
- **Definition.** Any state in which a tool owns the pointer shows **one on-canvas mode bar**, top-centre in the existing overlay-pill style. The states are brush painting, retouch, the crop draft, text editing on canvas and the Record layout studio. Its content: "<Mode>: <target> · <state> — [secondary action] [Cancel] [Done/Apply ✓] (Esc)". Example: "Painting: Ethereal Brush · Paint · 5% — [Show mask] [Done] (Esc)".
  - **Mirrors, not replacements.** The bar mirrors the inspector's existing actions, including Plan 34's target bar and `Done`. The info area also mirrors the mode, with top precedence (UXP-6, UX-132).
  - **Survives layout changes.** The bar stays visible in Expand Preview and Full Screen, where the inspector is hidden.
  - **Locks conflicting actions.** While a mode is active, file-acting transport actions (Enhance, Clean Up, Save Frame) are disabled, each with a reason such as "Finish painting first — Done or Esc". Play is disabled too, unless painting during playback is supported.
  - **Explicit entry.** A mode is entered only by an explicit verb, such as Edit Crop (C), Paint on Picture (B) or Start Retouching. It is never entered by opening a section or switching tab.
  - **Leaving with a pending draft.** Leaving the tab or file while a draft is pending never commits silently. Either a draft stays pending and visible, or an explicit Apply / Discard / Keep editing choice appears. The owner picks one rule (O-4).
  - **Passive variant.** When the stage shows something other than the current file as edited, the same slot carries a passive *stage label* with no buttons: "Export preview · Feed 4:5 · 1080×1350 · padded", "Original" while holding Compare, "Multi · 3 files".
  - **Never rendered.** The bar never renders into Save Frame or export.
- **Problem solved.**
  - Brush mode persists across tabs and hides its only exit with the inspector.
  - Picture is always in crop editing, and leaving the tab silently commits.
  - Retouch is entered by opening a section, and doing so commits the crop.
  - Crop Apply/Cancel sit inside a collapsed section.
  - Export's letterbox looks like a bug.
- **Variants reconciled.** C and L propose a top-centre canvas pill; A proposes a passive label; E and Plan 34 rely on the inspector target bar; F proposes a status-line hint plus pinned Apply/Cancel. The **canvas pill is chosen**, because L showed that the inspector can be hidden (Expand Preview) while the mode stays live. The others are kept as mirrors.
- **Sources.** A-13, C-06, C-07, E-05, F-01, F-06, F-08, H-03, H-07, I-06, L-02, L-06, L-09, B-02 (Cull as a visible mode).
- **Adopted by.** Styles (brush), Picture (crop, retouch, geometry drag), Text (on-canvas edit), Record (layout studio), Export (passive label), Compare and Multi (passive labels).

### UXP-5 — Scope and target grammar
- **Definition.**
  - **Five scope words.** These are the only words that say which files an action touches, each with a live count:
    - **Current file**;
    - **Selected files (n)**;
    - **Shown files (x of y)**, files passing the filter;
    - **Picked files (n)**;
    - **Whole folder**.
  - **Labels name target and count.** Every action that can touch more than one file says so: "Apply to 3 selected files", "Find Moments in 3 selected videos", "Export which files: Selected files (3)". A zero-count option is disabled with a reason (UXP-9).
  - **One scope read-out.** It lives in the info area's Identity and Scope slots (UXP-6, UX-132): "Lavender · Rec.709 ● · 3 selected · 12 of 240 shown · Filtered ✕". The selector keeps a compact filter chip with **Clear Filters**, which always clears everything.
  - **Distinct visual channels for the four per-file states:**
    - current: caption tag and outline;
    - selected: tick plus count;
    - picked: flag;
    - edited: dot.
  - **Timeline actions name their object.** "Delete Shot 3", "Shot Speed — Shot 2 (2.00–4.40 s)". Escape clears the selection.
- **Problem solved.** Six vocabularies (Current, Selected, Filtered, Shown, Picked, Active) govern batch and export. Current, selected and picked share one blue encoding. One filter appears as three subsets with three Clears. Timeline buttons fall back silently to "section at playhead".
- **Variants reconciled.** K's words are adopted. "Shown" is chosen over "Filtered" and "Visible" (B, H and I already use Select Shown and Add All Shown). The read-out home is the info area under the inspector (A-12, adapted to the owner's split trays), not the selector edge (B-05), because the selector can be hidden.
- **Sources.** K-03, A-12, B-04, B-05, D-03, D-11, E-12, H-05, H-12, I-03, I-05, I-07, I-09, I-10, C-08, C-11, L-11, L-12.
- **Adopted by.** Media, the tray selector, Batch, Export, Workflows, Unify, Moments, Enhance, Paste Edits and the timeline.

### UXP-6 — Status contract (two trays, per the owner's requirement 1)
- **Definition.** The bottom bar splits at the preview/inspector boundary (UX-131, UX-132). Controls and state live in different trays, with one job per zone.
  - **Preview tray** (controls), under the preview column only:
    - **Left:** the Timeline and Media toggles. Show Inspector joins them while the inspector is hidden.
    - **Middle:** Undo and Redo, plus a **last-command read-out** that names what Undo will reverse ("Split at 0:02.4", "Applied Teal & Amber"). It uses the History label convention (UXP-7).
    - **Right:** Reset UI · Jobs · History · Reset Edits. The two resets are kept apart (UX-021).
  - **Info area** (state), under the inspector and rail column, in fixed slots:
    1. Identity: the current file, the edited dot and key facts.
    2. Scope: selected, shown and filtered (UXP-5).
    3. Applied: the compact Edits summary (UXP-3).
    4. Mode: mirrors the mode bar (UXP-4), plus Automation recording.
    5. Progress: background jobs.

    **Precedence when space is short:** Mode > Recovery/error > Progress > Applied > Identity/Scope.
  - **Rules for both trays.** Tool hints such as "Retouch: drag across blemishes…" never appear in either tray. They live in the tool's own section or mode bar, and nothing survives a tab switch unless it is still true. The model is implemented once, in the tray inputs, not at each call site. First-run tips (UX-129) get an explicit slot in the info area.
- **Problem solved.** The last writer wins and stays forever. The Retouch hint shows on Audio, Text, Batch, Settings, Help, Record and Unify. "Added a 2.0 s freeze frame" outlives later edits. "Media · 6 files" fuses a count with a toggle. The status line never names the file being edited.
- **Sources.** Owner requirement 1, A-08, A-12, L-09, C-04, C-08, D-07, D-12, H-07, H-08, J-10.
- **Adopted by.** The shell (UX-006, UX-131, UX-132), and every feature that posts status or progress (Enhance, timeline, Multi, Record, Jobs, onboarding).

### UXP-7 — Reset and undo grammar
- **Definition.**
  - **Verbs.**
    - **Reset** returns a value to its default.
    - **Clear** empties content: strokes, a search, filters.
    - **Remove** deletes an object: a layer or a text layer.
    - **Revert Edits** discards all edits on a file.
    - **Reset UI** restores the window.

    Each tooltip says what it restores, for example "Reset Warmth & Tint to 0. ⌘Z restores it." Group resets list their members.
  - **The ↺ glyph means "reset this edit to default" only.** View and filter resets use text ("Clear search").
  - **Every stateful section always shows its ↺**, dimmed at default with the tooltip "Nothing to reset". This is already implemented in `146323e`. It rejects the "hide at default" variant (E-10d, F-11) for spatial stability.
  - **One reset idiom per surface.** No in-body duplicates of the header ↺.
  - **Undo instead of confirm.** Destructive but undoable actions show a transient notice with Undo, such as "Replaced 3 layers — Undo". They do not open a dialog. Only non-undoable resets (Settings) confirm.
  - **One undo label convention.** Menu bar, status button and History rows all read "Undo <Action> · <target>", for example "Undo Paint · Ethereal Brush".
  - **History.** History defaults to the current file and states which file and tab an undo will act on.
- **Problem solved.**
  - There are 119 reset controls that rarely say what they restore.
  - RGB has two "Reset All RGB" items.
  - Reset Edits and Reset UI sit side by side.
  - Edit has two Undo pairs.
  - History mixes three files under duplicate labels, so Undo acts off-screen.
- **Sources.** K-13, K-09, A-09, A-11, C-02, E-04, E-10, G-12, H-05, I-08, J-13, L-03, L-07, D-07.
- **Adopted by.** Every tab, the preview tray (Undo/Redo read-out, resets), the menu bar and History.

### UXP-8 — Glossary and copy style
- **Definition.** One approved display term per concept. K's glossary is the seed (UX-001), amended by the decisions in section 7.
  - **Identifiers stay stable.** CLI command names, `lutty.*` ids and ShortcutAction names do not change. Retired words become palette synonyms. A scan flags retired terms in interface strings (Plan 97's glossary check).
  - **Spelling.** British spelling throughout, unless the owner decides otherwise (O-12).
  - **One tooltip style sheet** (UX-003):
    - Title Case for control names;
    - sentence case for the body;
    - the first sentence says what the control changes, the second its scope or reversibility;
    - at most two sentences;
    - section-header tooltips say what the section *does*, never "Expands this section".
- **Problem solved.**
  - Grading is called Style, Look, Styling, Recipe and Preset.
  - Five autos can't be told apart.
  - Time is sliced into Sections, Shots, Segments, Clips, Moments and Suggestions.
  - Labels are homonyms: Moments, Framing/Fill, Clean Up.
  - Settings is abbreviated "Keys | UI | Edit".
- **Sources.** K-01, K-02, K-04, K-11, K-12, K-14, K-15, E-02, E-03, D-04, H-15, J-03, J-14, F-02, F-07, G-06, C-03.
- **Adopted by.** All display strings, Help, CLI help text and the docs.

### UXP-9 — Explain the unavailable
- **Definition.** A disabled control or menu item always carries its reason. Inline, the reason is a caption or a parenthetical such as "(no moments yet)". In a menu, which can't show subtitles, it goes in the help tag and in the palette's disabled-reason string.
  - **One source of truth.** Reason and enabled state come from the same predicate, so they cannot drift.
  - **Blocking reasons link to the fix** (UXP-2).
  - **Hide-or-disable rule.** Keep a control visible and disabled when a user would reasonably look for it here; examples are Stabilisation on a still ("Video only", as already implemented) and pitch on a silent clip. Replace a whole group with one line when the object it acts on does not exist, for example a tray audio row on a file with no audio shows "No audio track" instead of four dead buttons.
- **Problem solved.** Disabled items never say why across menus, Styles overflow, Moments, Export scope, Workflows Manage, Text Font and Loudness target. Hide-versus-disable is inconsistent between tabs.
- **Variants reconciled.** D-11 hides; D-06, A-06 and A-11 disable. The rule above keeps both, for different cases.
- **Sources.** K-06, A-10, A-11, B-07, B-10, C-06, C-12, D-06, D-11, E-09, F-05, F-09, G-02, G-08, G-12, H-02, H-13, H-14, I-03, I-06, I-10.
- **Adopted by.** All tabs, menus and the palette.

### UXP-10 — Command and menu contract
- **Definition.**
  - **The macOS menu bar is the complete index.** Every command appears there with its shortcut. Settings… ⌘, sits in the app menu. A **Go** menu lists every destination and opens with **Command Palette… ⌘K**.
  - **In-app menus show** the item's shortcut and a ✓ on the current value.
  - **One canonical context menu per object kind**, in a stable order: thumbnail, layer, shot, text layer, Record part. It is generated from the same action list as the visible controls, so the two cannot drift. Every visible object has one.
  - **"⋯" overflow menus** hold secondary actions only. Save and rescue actions are never only in an overflow.
  - **Shortcut scopes are visible** wherever shortcuts are listed. Tab-number shortcuts follow the rail order.
- **Problem solved.** The palette appears in no menu. Undo is duplicated. Settings sits in "Lutty Tools". No in-app menu shows a shortcut. The same right-click gives three thumbnail menus. The timeline "⋯" is a grab-bag. 39 commands are unassigned, including Reset Edits and Save Frame.
- **Sources.** A-10, K-05, K-07, K-08, K-09, K-10, B-03, B-10, C-12, D-09, E-09, H-14, J-06, J-08, J-14, F-02.
- **Adopted by.** The menu bar, every context and overflow menu, the palette and Settings › Shortcuts.

### UXP-11 — Labels over glyphs
- **Definition.**
  - **Icon-only is allowed for a short list of universal glyphs:** play/pause, the eye, the row "⋯", the ↺ reset, close, and the rail icons (which gain labels per UX-017).
  - **Everything else is titled.** Controls that *act on the file* or *enter a mode* always carry a short text label: Enhance, Moments, Save Frame, Clean Up, Cull, Paint on Picture, Edit Crop, Apply to…
  - **View-only controls may stay icon-only**, but they must be grouped and their glyphs distinct.

  This generalises Plan 34 B2 rule 6 ("icon-only is allowed for three glyphs") to the whole app.
- **Problem solved.** Three "magic" glyphs, two diagonal expands, two identical resets and three grid glyphs sit in one row. Browse | Cull is an unlabelled switch. Voice choice is three wordless icons. Batch's Apply picker is icon-only.
- **Variants reconciled.** C-02 also proposed "label until first used, then icon-only". It is recorded as an option but not adopted, because adaptive chrome changes under the user. The rule touches Plan 56's owner decision "plain icons in a row" (O-9).
- **Sources.** C-01, C-02, A-01, A-07, B-02, E-12, G-04, I-08, I-09, H-15.
- **Adopted by.** The transport row, Media, Styles (Library and Recipes), Audio (Cleanup), Batch and the Record toolbar.

### UXP-12 — Gesture grammar
- **Definition.**
  - **One grammar for every direct-manipulation surface** (timeline, canvas, layout studio, storyboard, tiles):
    - click selects;
    - dragging the body moves it;
    - dragging an edge resizes or trims;
    - right-click opens the object's menu (UXP-10);
    - Delete deletes the *named* selected object;
    - double-click opens or zooms, and **never destroys**.
  - **Canvas click precedence:** active mode, then text layer, then playback. Click-to-play works the same on every tab.
  - **Every gesture has a visible equivalent** (button or menu item) and is taught once, in an empty-lane hint or tooltip. Moments' existing drag-resize is the model.
  - **Hidden modifier gestures are documented or retired.** Examples: plain scroll changing preview speed, and double-click versus single-click on style tiles.
- **Problem solved.** Double-click deletes a shot, right-click splits, and nothing on screen says so. Edges can't be dragged. Tiles replace, stack or set strength through gestures known only from a tooltip. The canvas has a delayed click-to-play on one tab only.
- **Sources.** D-01, D-02, D-10, C-10, E-04, B-03, G-09, H-04, H-12.
- **Adopted by.** The timeline, the preview canvas, the Styles tiles, the Record layout studio and the Unify storyboard.

### UXP-13 — Preview truth (view vs output)
- **Definition.**
  - **View controls never edit,** and edits are never disguised as view. Examples: Viewer zoom versus Crop Scale, and Preview Speed versus Shot Speed.
  - **There is a visible Compare control** (UX-029).
  - **Hover previews have no side effects.** Hovering a style, text preset or Unify template previews it on the user's own frame, with no undo step, no Automation record and the same renderer as export.
  - **Thumbnails reflect edits** (UXP-3).
  - **Stage labels say what the stage shows** (UXP-4, passive variant).
  - **Readouts state their basis.** Examples: "Fit" versus "100% (actual pixels)", and source versus output waveform.

  Preview and export continue to render the same pixels. Overlays, mode bars, guides and compare never render into export or Save Frame.
- **Problem solved.** "Zoom" means three things. Viewer 100% means "fit". There is no before/after. Style tiles show a sample scene. Text presets must be added before they can be judged. Two unlabelled waveforms disagree. The Export letterbox is unexplained.
- **Sources.** C-05, C-11, F-02, E-07, G-07, G-08, H-10, H-11, I-06, L-10, L-11, A-13.
- **Adopted by.** The preview, Styles, Text, Unify, Picture, Audio and Export.

### UXP-14 — Learn in place
- **Definition.**
  - **Empty states teach.** Every empty state says what belongs here and offers the first action or the matching tutorial. Example, the empty Moments lane: "Press M to mark a moment, or Find Moments".
  - **Sections link to help.** Each inspector section has a help link to its tutorial or reference.
  - **Timely tips.** TipKit tips appear once, at the moment a feature becomes useful, and can be switched off.
  - **First run.** A dismissible first-run checklist.
  - **One search index** serves the palette, Settings search and Help search (UX-126).
- **Problem solved.** There is no onboarding. Help holds tutorials only, with no search. Settings has no search. The default tooltip vanishes after one second. Gradual discovery depends on wandering.
- **Sources.** J-02, J-08, J-09, J-10, J-11, D-10, G-12, B-01, H-09, A-02.
- **Adopted by.** Help, Settings, the palette, and every empty lane, section and tab. Mostly delivered by Plans 98 and 93.

### UXP-15 — Destination-first output
- **Definition.**
  - **One "where is this going?" concept** links Picture's aspect choice, Export presets, safe-zone guides, Unify Format and Record output. Destinations are named the same everywhere: Original, Instagram Feed 4:5, Instagram Reel/Story 9:16, YouTube 16:9, Square post…
  - **Picture offers destinations before bare ratios.**
  - **No silent cross-tab changes.** Picture never silently changes the export preset, and Export never silently changes the crop.
  - **Export shows the relationship and the remedy:** "Using your saved 9:16 crop — Edit in Picture", or "Crop 9:16 meets preset 4:5: [Use Reel 9:16] [Pad] [Recrop]".
  - **Repeat-last actions name their payload,** for example "Quick Export: Feed 4:5".
- **Problem solved.**
  - Making a Reel takes three tabs: a 9:16 tile in Picture, a guide in Viewer, then a preset plus Framing/Fill in Export.
  - A 9:16 crop meets a Feed 4:5 preset with the watermark straddling the matte.
  - Quick Export invites mode errors.
- **Sources.** F-04, F-05, F-07, G-11, I-02, I-04, I-05, I-06, I-11, I-12, L-10, H-13.
- **Adopted by.** Picture, Export, Batch, Text (safe zones), Unify (Format) and Record (output format).

### Pattern dependencies

UXP-8 (glossary) and UXP-6 (status line) come first, because nearly every other pattern writes labels or status text. UXP-3, UXP-4, UXP-5, UXP-7 and UXP-9 are shared components. UXP-1, UXP-2 and UXP-11 are layout rules applied per tab. UXP-10, UXP-12, UXP-13, UXP-14 and UXP-15 are applied mostly within the per-area plans.

---

## 3. Themes

These are the cross-cutting problems as the reports describe them. Section 2 turns them into patterns. For each theme, the merged items that implement it are listed; item IDs refer to section 4.

### T1 — Vocabulary drift: one concept, many words; one word, many concepts
- **Reports:**
  - K, the lead report (grading has five names; there are five autos, six scope words and six names for slices of time);
  - E (Style, Look, Recipe, Custom Style, and four "Auto"s);
  - D (Section, Segment and Shot, with two "Shot 4"s);
  - H (Record and Unify naming);
  - J ("Keys | UI | Edit", and the Models/AI split);
  - C (Color vs Colour; Grab Frame);
  - F (three "zooms" and two guide systems);
  - G (Level vs Loudness; Mute vs Remove);
  - A (Expand Preview = Hide Inspector);
  - I (the "Record" collision in Workflows).
- **Pattern:** UXP-8.
- **Items:**
  - **Glossary, autos and tooltips:** UX-001, UX-002, UX-003.
  - **Layout and navigation:** UX-019, UX-120.
  - **Preview and timeline:** UX-027, UX-028, UX-033, UX-083, UX-085, UX-087.
  - **Editing tabs:** UX-052, UX-060, UX-065, UX-071, UX-073.
  - **Unify:** UX-042, UX-046.
  - **Workflows:** UX-108.

### T2 — Inverted progressive disclosure, and a first run with no first step
- **Reports:**
  - A (every tab opens as a table of contents above a void);
  - B (import is hidden and the catalogue comes last);
  - E (the looks are third and collapsed);
  - F (Retouch and Depth sit before Geometry, and Stabilisation is last);
  - G (Loudness is third and checkbox-gated; Text leads with fonts);
  - H (the Record button sits in a collapsed section; Unify's payoff is collapsed);
  - I (Export splits one decision over three sections; Workflows runs in reverse order);
  - J (Settings opens on 151 shortcuts; Help is two collapsed headings).
- **Patterns:** UXP-1, UXP-2.
- **Items:**
  - **Foundations:** UX-014, UX-015.
  - **Media and Unify:** UX-034, UX-037, UX-040, UX-041.
  - **Styles:** UX-047, UX-050, UX-055.
  - **Picture:** UX-061, UX-069.
  - **Audio and Text:** UX-071, UX-072, UX-074, UX-077, UX-078.
  - **Export, Workflows and Record:** UX-096, UX-097, UX-108, UX-109, UX-111, UX-114.
  - **Settings and Help:** UX-118, UX-127, UX-130.

### T3 — Invisible applied state: an edited file looks like a clean one
- **Reports:**
  - L, the lead report (no edit inventory; thumbnails and Info show the source);
  - A (collapsed rows say nothing);
  - D (per-shot chips repeat global effects);
  - E (header summaries are needed);
  - F (at rest, the tab can't say what changed);
  - G (six bare nouns);
  - H (collapsed headers say nothing);
  - I (no "what will export");
  - J (changed settings are invisible).
- **Pattern:** UXP-3.
- **Items:**
  - **Framework and shared views:** UX-004, UX-032, UX-035.
  - **Unify:** UX-046.
  - **Styles:** UX-049, UX-058.
  - **Picture:** UX-066, UX-068.
  - **Audio and timeline:** UX-070, UX-084, UX-090, UX-091.
  - **Export:** UX-096, UX-107.
  - **Settings:** UX-121, UX-122.

### T4 — Modes without visible entry or exit
- **Reports:**
  - L, the lead report: brush mode is a trap; Picture is permanently in crop editing.
  - C: brush mode is invisible on the canvas; crop Apply/Cancel are hidden.
  - F: opening the tab starts a modal crop, and leaving the tab commits it; opening Retouch commits the crop.
  - E: the Done exit lives in the target pill.
  - A: the stage is repurposed per tab without a label.
  - B: Cull is an unlabelled mode.
  - H: Capture opens as a layout studio.
- **Pattern:** UXP-4.
- **Items:**
  - **Foundations:** UX-005.
  - **Preview:** UX-031.
  - **Styles brush:** UX-057.
  - **Picture:** UX-059, UX-064, UX-066.
  - **Cull:** UX-092.
  - **Record:** UX-111.

### T5 — "Which files, which object?": scope and target are unclear
- **Reports:**
  - K, the lead report: six scope vocabularies.
  - B: current, selected and picked share one encoding; one filter appears as three subsets.
  - I: Export's Media scope duplicates Batch; Select All vs Select Shown.
  - L: four states with two borders; Multi doesn't show edits.
  - D: you can't tell what Split, Delete or Speed will act on.
  - A: nothing names the file being edited.
  - C: Multi entry and the current cell.
  - H: three "selections" in Record; Unify ordering.
- **Pattern:** UXP-5.
- **Items:**
  - **Foundations:** UX-006, UX-007.
  - **Preview and Media:** UX-032, UX-035, UX-036.
  - **Timeline:** UX-082.
  - **Export, Batch and Workflows:** UX-098, UX-100, UX-103, UX-104, UX-108.
  - **Record:** UX-113, UX-115.

### T6 — One status line, many writers, and stale messages
- **Reports:**
  - A, the lead report: four jobs, with the centre message leaking across tabs.
  - L: stale mode instructions on the wrong tabs.
  - C: the Enhance summary and the Multi hint.
  - D: freeze and edit confirmations.
  - H: recording state, and the Retouch hint on Record and Unify.
  - J: the first-run tip.
- **Pattern:** UXP-6.
- **Items:**
  - **Foundations:** UX-006.
  - **Transport, timeline and Unify:** UX-028, UX-043, UX-086.
  - **Record:** UX-116.
  - **First run:** UX-129.

### T7 — Reset, undo and history that don't say what they do
- **Reports:**
  - K: 119 reset controls; a duplicate Undo pair.
  - A: Reset Edits sits next to Reset UI.
  - E: overlapping resets, and RGB has two.
  - J: reset and recovery are duplicated or CLI-only.
  - L: History is illegible and acts off-screen.
  - G: text resets aren't explained.
  - C: duplicate reset glyphs in the transport.
  - H: two undos in Record.
- **Pattern:** UXP-7.
- **Items:**
  - **Foundations:** UX-008, UX-009, UX-016.
  - **Shell and Styles:** UX-021, UX-054.
  - **Picture and timeline:** UX-064, UX-086.
  - **Record:** UX-113.
  - **Settings:** UX-125.
- **Owner decisions:** O-14 and O-21.

### T8 — Disabled without a reason
- **Reports:**
  - K, the lead report: no disabled menu item says why.
  - B: Cull's bulk actions.
  - C: the Moments and Grab Frame menus.
  - D: the timeline menu.
  - E: the overflow menus.
  - F: per-ratio crops, and Stabilisation on stills.
  - G: the Loudness target and the Text font.
  - H: the Unify export.
  - I: zero-count scopes, and Workflows Manage.
- **Pattern:** UXP-9.
- **Items:**
  - **Foundations:** UX-010.
  - **Preview menus and Styles:** UX-033, UX-053.
  - **Picture:** UX-063, UX-067.
  - **Audio and Cull:** UX-075, UX-094.
  - **Record:** UX-110.

### T9 — Menus and keyboard are an incomplete second path
- **Reports:**
  - A, the lead report: the palette is in no menu, and Settings is in "Lutty Tools".
  - K: no shortcut is shown in any menu; three thumbnail menus; 39 commands unassigned.
  - B: Pick and Reject are keyboard-only.
  - D: the timeline "⋯" menu is a grab-bag.
  - E: saving hides in overflow menus.
  - J: the shortcut editor, and a Help menu with tutorials only.
  - H: Go-to items for Record and Unify.
  - F: no Zoom or Crop items in the menu bar.
- **Pattern:** UXP-10.
- **Items:**
  - **Foundations:** UX-011.
  - **Shell and Media:** UX-023, UX-024, UX-039.
  - **Styles:** UX-053.
  - **Timeline and Cull:** UX-088, UX-093.
  - **Settings and the palette:** UX-123, UX-126.

### T10 — Icon-only density and hidden gestures
- **Reports:**
  - C, the lead report: three magics, two expands, two resets and three grids; invisible canvas gestures.
  - A: an unlabelled rail; header switches that look like titles.
  - B: an icon-only Browse | Cull switch.
  - E: tile interactions live only in a tooltip.
  - G: three wordless Voice icons.
  - I: an icon-only Apply picker.
  - D: no trimming; double-click deletes and right-click splits.
  - H: Unify ordering; stage slots.
- **Patterns:** UXP-11, UXP-12.
- **Items:**
  - **Foundations:** UX-012, UX-013.
  - **Shell:** UX-017, UX-018, UX-022.
  - **Transport, canvas and Unify:** UX-025, UX-026, UX-030, UX-044.
  - **Styles:** UX-048, UX-056.
  - **Audio:** UX-073.
  - **Timeline:** UX-080, UX-081, UX-089.
  - **Cull and Record:** UX-092, UX-112.

### T11 — Preview truth: view vs output, before and after, previews on your own picture
- **Reports:**
  - C, the lead report: no visible compare; scrubber and speed confusion; no preview identity.
  - F: three zooms; Viewer 100% means fit.
  - E: style tiles show a sample scene.
  - G: two unlabelled waveforms; presets must be added to be judged.
  - H: Unify's Frame vs Draft vs stale.
  - I: no framing preview in Batch.
  - L: Multi doesn't show edits; Export frames are unlabelled.
- **Pattern:** UXP-13.
- **Items:**
  - **Foundations:** UX-016.
  - **Transport and preview:** UX-027, UX-029, UX-031.
  - **Styles and Unify:** UX-042, UX-043, UX-051.
  - **Picture:** UX-060, UX-069.
  - **Audio and Text:** UX-076, UX-077.
  - **Export:** UX-101.

### T12 — The output destination is a thread through three tabs
- **Reports:**
  - F, the lead report: fourteen ratios with no destinations; two guide systems.
  - I: Framing, Fill, Safe-Zone, Reel Cover and Carousel interlock; Quick Export mode errors.
  - L: a 9:16 crop meets a 4:5 preset.
  - G: the Safe-Zone Guide lives in four places.
  - H: Unify's Format sits at the bottom.
- **Pattern:** UXP-15.
- **Items:**
  - **Picture:** UX-062, UX-063, UX-065.
  - **Export and Batch:** UX-099, UX-101, UX-102, UX-105, UX-106, UX-107.
  - **Safe zones and Unify:** UX-117, UX-045.

### T13 — Learning happens by wandering
- **Reports:**
  - J, the lead report: no onboarding, no tips, no search in Settings or Help, a flat curriculum, and a developer changelog.
  - A: the palette is undiscoverable.
  - D: empty lanes don't teach.
  - G: tokens are undiscoverable.
  - H: Unify's empty state.
- **Pattern:** UXP-14.
- **Items:**
  - **Settings and the palette:** UX-119, UX-126.
  - **Help and first run:** UX-127, UX-128, UX-129, UX-130.
  - **Unify, Text and the timeline:** UX-041, UX-079, UX-089.

### T14 — Layout and chrome configuration (owner additions and plan backlog)
- **Sources:**
  - the owner's requirements 1–3;
  - A-shell-06 and A-shell-08;
  - plan56 open questions;
  - OPEN_ISSUES (resizable inspector; Go to Settings with the inspector hidden).
- **Patterns:** UXP-6, UXP-10.
- **Items:** UX-131 and UX-132 (split trays and the info area), UX-133 (rail), UX-134 (left/right bias), UX-288 (resizable inspector), UX-289 (Go to Settings never empty), UX-243 (compact timeline height), UX-252 (Show Viewer On… a second display).

### Plan and OPEN_ISSUES items by theme
The backlog items (UX-200 onwards) fall under the same themes:

| Theme | Items |
|---|---|
| T2 | UX-245, UX-256, UX-290 |
| T3 | UX-200, UX-201, UX-292 |
| T4 | UX-240, UX-247, UX-249, UX-253 |
| T5 | UX-242, UX-244, UX-246, UX-251, UX-286 |
| T6 | UX-204, UX-207, UX-208, UX-209, UX-254, UX-285 |
| T7 | UX-203, UX-248 |
| T8 | UX-212, UX-215, UX-250, UX-283 |
| T10 | UX-210, UX-282, UX-281 |
| T11 | UX-213, UX-241, UX-280, UX-291 |
| T13 | UX-218, UX-287 |
| Settings and models | UX-216, UX-217, UX-255, UX-284 |
| Cross-cutting quality | UX-202 (accessibility baseline), UX-205 (token and component guide), UX-206 (workflow targets), UX-214 (brush language) |

---

## Owner additions

The owner added requirements 1–3 after the reviews. Each one was checked against the twelve reports. Where an addition conflicts with a reviewer's recommendation, the owner's idea is kept, the reviewer's item is adapted (listed under each addition), and the conflict is recorded in section 7 (OA-1 to OA-4). The merged items use the same format as section 4 and are also listed there under their destination plans. Requirements 4–6 (the plan and OPEN_ISSUES scan, plan naming and Plan 97) are covered in section 4 (sources `planNN-…` and `OPEN_ISSUES#…`), section 5 and section 9, "Plan file operations".

**Effect on the shared patterns.** UXP-6, the status line contract, becomes a **two-tray contract**.
- The **preview tray** carries *controls*: toggles, Undo/Redo with the last-command read-out, resets, Jobs and History.
- The **info area** carries *state*: identity, selection, what's applied, mode and progress.

UXP-3 (what's applied), UXP-4 (mode mirror) and UXP-5 (scope read-out) now render into the info area. The precedence rules move with them, and the rest of UXP-6 is unchanged. The definitions in section 2 have been updated to match.

#### UX-131 — Split the status bar: a preview tray that ends at the preview's edge
- **Pattern:** UXP-6 Status line contract (two-tray form) · UXP-7 Reset and undo grammar
- **Sources:**
  - owner requirement 1;
  - related: A-shell-08 (part: zones), A-shell-09 (part: reset placement), A-shell-06 (part: toggle home), L-complex-state-03 (part: named Undo), L-complex-state-09 (part: staleness), C-preview-04 (part 3: post-run summary), D-timeline-07 and D-timeline-12 (part: confirmations);
  - plan58-experience-1 (lower-left status tray).
- **Severity:** major · **Effort:** M · **Confidence:** verified. Today `StatusLine` spans the full window width under both columns (`WorkspaceView.swift:68-75`, with three zones per `146323e`). The capture shows "Reset Edits · Reset UI · Jobs · History · Undo · Redo" at the far right, under the inspector (`shots/video-looks.png`).
- **Recommendation:**
  - **Layout.** The bottom bar is split at the preview/inspector boundary. The **preview tray** runs under the preview column only, ending at its right edge (its inner edge in left-bias mode, UX-134).
  - **Left zone:** the Timeline and Media eye toggles, unchanged in order and look.
  - **Middle zone:** Undo and Redo, flanked by a **last-command read-out** naming the step that Undo will reverse: "Split at 0:02.4", "Applied Teal & Amber", "Added freeze · Shot 3 · 2.0 s". It uses the History label convention from UX-009 ("Undo <Action> · <target>"), so read-out, menu and History rows say the same thing. It updates on undo and redo ("Undid: Split at 0:02.4") and is blank when history is empty.
  - **Right zone:** Reset Edits and Reset UI, then Jobs and History.
  - **Keeping the two resets apart** (the owner's placement, adapted for A-09's concern):
    1. Order the zone **Reset UI · Jobs · History · Reset Edits**, so the window reset and the file reset are not adjacent.
    2. Keep their distinct glyphs.
    3. After Reset Edits, the read-out says "Reverted edits on Lavender · Rec.709 — Undo restores", per UXP-7.
  - **Inspector toggle.** The Inspector toggle stays reachable when the inspector is hidden (see UX-132).
  - **Compact widths.** Below about 940 pt the read-out truncates first, then Undo/Redo become icon-only, as the current compact tiers do.
  - **The Automation recording badge,** which today spans the window under the columns, moves into the info area's mode slot.
- **Parity:**
  - Layout only. Undo, Redo and the two resets call the existing handlers, and CLI `ui action reset-ui|reset-edits|undo|redo` is unchanged.
  - The read-out is derived from `EditHistory` labels; it adds no new edit state.
  - `view layout` should report the split (`statusTrays: split`) for headless layout tests.
  - Move the tutorial anchors for the status items.
- **Extends:** Plan 58 §1 (status tray consolidation); Plan 57 §Status line; the `146323e` 3-zone status bar.
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-132 — The info area: a state tray under the inspector
- **Pattern:** UXP-3 What's applied · UXP-4 Mode bar (mirror) · UXP-5 Scope read-out · UXP-6
- **Sources:**
  - owner requirement 1;
  - A-shell-12 (current file and scope read-out), A-shell-04 (what's applied), A-shell-08 (centre precedence);
  - L-complex-state-01 (edit inventory), L-complex-state-09 (mode and staleness), L-complex-state-12 (state channels);
  - C-preview-11 (preview identity), C-preview-04 (part 3: Enhance summary);
  - B-media-04 and B-media-05 (selection count; "filtered" visibility);
  - H-record-unify-08 (recording state);
  - J-settings-help-10 (part: tip slot).
- **Severity:** major · **Effort:** M · **Confidence:** verified. The centre text today is "6 media files · 2 imported styles" or the last action (`shots/complex-video-styles-brush-painted.png`). The file name is suppressed (`WorkspaceView.swift:70`). Six non-Picture tabs show the stale Retouch hint (ACD digest, A-08).
- **Recommendation:** A second tray sits under the inspector and rail column and becomes the window's **info area**. It answers "what am I looking at, and what state is it in?" without opening anything. Its content comes in fixed slots, in this order, and each slot is omitted when empty:
  1. **Identity:** the current file's name, with the edited dot (UXP-3) and short facts: "Lavender · Rec.709 ● · 0:08 · 3840×2160 · HDR" for video, or "RX100 V · RAW · 5472×3648" for a still.
  2. **Scope:** "3 selected · 12 of 240 shown · Filtered ✕". Clear Filters is one click (UXP-5).
  3. **Applied:** the Edits summary line from UXP-3, compacted: "Teal & Amber · 2 brushes · 9:16 · −14 LUFS · 2 titles". Each segment is a link that opens its tab and section.
  4. **Mode:** the active mode, mirroring the canvas mode bar ("Painting · Ethereal Brush — Esc"), plus the Automation recording badge.
  5. **Progress:** background jobs, with a mini progress bar and count ("Exporting 2 of 5 · 40%"). Clicking opens Jobs.

  **Precedence and lifetimes.** Slots 4 and 5 take precedence when space is short. Recovery and error messages (missing media, write errors) temporarily replace the Applied slot with their action link. Tool hints are never shown here, and nothing persists across a tab switch unless it is still true; this fixes L-09 and A-08.

  **The library count** ("6 media files · 2 imported styles") moves to the Media tab's Library header (UXP-3 configuration summary).

  **When the inspector is hidden** (Expand Preview), the info area collapses into the preview tray's middle zone as one truncated line (Identity · Mode). A **Show Inspector** toggle appears beside the Timeline and Media toggles, so all three regions stay recoverable from one place, as A-06 asked.

  **Destination tabs.** On Settings and Help, the info area shows Identity only.
- **Parity:**
  - View only, derived from the same edit and selection model the CLI reports (`edit show`, `library selection`), so app and CLI cannot disagree.
  - No new edit fields, and nothing undoable.
  - The idle text currently asserted by tutorials or CLI scenarios must be updated.
- **Extends:** Plan 58; Plan 57 §Status line; Plan 97 principle 6 (now in 65); `146323e`.
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-133 — Rail: Settings and Help pinned to the bottom, with no divider bar
- **Pattern:** UXP-1 Disclosure ladder (grouping by position) · UXP-11 Labels over glyphs
- **Sources:**
  - owner requirement 2;
  - A-shell-01 (part: grouping), A-shell-03 (part: Settings and Help are app scope);
  - plan57-request-2 (the rail never moves; top-anchored).
- **Severity:** minor · **Effort:** S · **Confidence:** verified. `NavigationRail` today lists the nine editing tabs, then a `Divider()`, then Settings and Help, inside one `ScrollView` (`WorkspaceView.swift:310-321`), so Settings and Help sit just under Export rather than at the bottom (`shots/video-looks.png`).
- **Recommendation:**
  1. Remove the rail's horizontal `Divider()`.
  2. Split the rail into two stacks. The nine editing tabs stay top-anchored in the existing scroll area (Plan 57's "the rail never moves"). **Settings** and **Help** are pinned to the rail's bottom edge, outside the scroll area, so they keep a fixed place even when a short window makes the tabs scroll.
  3. This adapts A-shell-01, which proposed two more hairline dividers (Edit / Make / App). The owner removes dividers, so the App group is conveyed by its bottom position alone. The Edit (Media–Text) and Make (Record, Unify, Batch, Export) groups are conveyed by A-01's other two parts, which are kept:
     - a label under the selected tab;
     - all tab labels on rail hover, with the group captions "Edit" and "Make" shown *only* in that hover overlay;
     - optionally, a slightly larger gap between Text and Record, which is spacing rather than a bar (owner to confirm, OA-3).
  4. The tab order is unchanged, as are tutorial rail targets, `lutty.rail.*` identities and the tab-number shortcuts (UX-024).
- **Parity:** None (navigation). Re-check `tutorialRailTarget` and `TutorialAutoScroll` for Settings and Help, which now sit outside the scroll view.
- **Extends:** Plan 57 §Rail (2) and §Rail icons (7); Plan 97 §4 "Tab order and grouping on the rail" (now in 65).
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-134 — Left- or right-biased layout (an Interface setting)
- **Pattern:** UXP-6 (tray placement) · UXP-10 (command and menu contract) · none for the mirror itself
- **Sources:**
  - owner requirement 3;
  - related: A-shell-06 (one layout home), plan56-layout-preferences, ui-foundation-proposal slices C/D/E (layout policy, preference adapter, region hosts), plan96-section-structure (Interface/Appearance section).
- **Severity:** minor · **Effort:** M–L · **Confidence:** plausible. No side setting exists today; grep finds no inspector-side preference. The root is a fixed `HStack` of content, divider, then rail (`WorkspaceView.swift:42-50`). The UI foundation's `PreviewLayout`/`WorkspaceSurface` region hosts are the right single owner.
- **Recommendation:** Add **Settings › Interface › Layout › Side: Right (default) | Left**, mirrored in View ▸ "Inspector on Left/Right" and in the palette ("Move inspector to left").
  - **What swaps.** Only the *column order* changes: rail and inspector column versus the preview column. Right-biased is today's order (preview, inspector, rail at the far edge). Left-biased reads rail at the far left, then inspector, then preview. The rail stays on the outer edge in both modes.
  - **What does not mirror.**
    - Content inside each region keeps its reading order: inspector rows, slider labels, the transport row, timeline lane headers at the leading edge, and the media selector order.
    - The **preview tray** (UX-131) and **info area** (UX-132) follow their columns. The info area always sits under the inspector and rail, and the preview tray under the preview, keeping its internal left/middle/right zones. In left-bias, the preview tray's toggles stay at its leading edge, next to the info area.
  - **Popovers and menus** prefer to open away from the near window edge and toward the preview: the Enhance, filter, segment-speed, audio and Add-layer popovers, and inspector context menus. Inspector-anchored popovers flip their arrow edge.
  - **Title bar.** In left-bias, the rail's first icon clears the traffic-light buttons, using the existing full-screen chrome bleed rule.
  - **Media selector and timeline** stay under the preview, in the preview column. The selector's paging arrows and grid handle keep their positions relative to it.
  - **Tutorials, the capture tool and palette highlights** read frames from the region hosts, not fixed x positions.
  - **Expand Preview, Full Screen and Multi** are unaffected.
- **Parity:**
  - This is an app **preference**, outside edit history and Automation, like other layout preferences (UI foundation slice D).
  - **CLI:** `settings get|set interface.layout.side left|right` from the registry (Plan 96), and `view layout` reports `side: left|right`. `lutty-cli ui screenshot` honours it. The layout tests in `media_preview_layout` and `custom_layout` gain a left-biased case.
  - Capture-local layout overrides (`captureLayout`) must carry the side, so headless captures are deterministic.
- **Extends:** Plan 56 §Layout preferences; ui-foundation-proposal slices C, D and E; Plan 96 (registry row).
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md` (with a registry row in [96])

**Reviewer items adapted to the owner additions:**

| Item | Change |
|---|---|
| UX-006 (status line contract) | It now governs two trays: controls in the preview tray, state in the info area. Precedence moves into the info area slots (Mode > Recovery > Progress > Applied > Identity/Scope). The last-command read-out replaces the "last-action confirmation" slot. |
| UX-019 (layout vocabulary) | The Inspector toggle lives in the preview tray only while the inspector is hidden (UX-132). Otherwise, hiding the inspector is done from the tray button and the View menu. |
| UX-021 (separate Reset Edits from Reset UI) | A-09 preferred Reset UI at the left, beside the toggles. The owner keeps both resets at the right of the preview tray. The separation now comes from ordering (Reset UI · Jobs · History · Reset Edits), distinct glyphs and the read-out confirmation (OA-1). |
| UX-017 (rail grouping and labels) | The divider parts are replaced by bottom pinning (UX-133). Labels, the hover overlay and the group captions remain (OA-3). |
| UX-031 (preview identity) | Identity moves into the info area's slot 1. The canvas shows only the passive stage label (UXP-4), not a second identity overlay. |
| UX-004 (what's applied) | The Edits summary line also renders, compacted, in the info area's Applied slot. |

---

## 4. Merged recommendations

Items are grouped by destination plan, using the owner's `-UI-NEXT` naming (section 5). Item sources:
- **UX-001–130:** the twelve reviews.
- **UX-131–134:** the owner's additions. Their full text is in "Owner additions"; here they appear as one-line references.
- **UX-200–218:** open UI work found by scanning `-NEXT` plans 00–58 and 97.
- **UX-240–256:** open UI work found by scanning plans 59–99 and the UI foundation proposal.
- **UX-280–292:** open UI work found in `OPEN_ISSUES.md`.

An item's **Also from plans / OPEN_ISSUES** line credits plan and issue entries that duplicate it; they were merged in, not repeated as separate items. **Owner adaptation** lines show where a reviewer item was changed to fit an owner addition. Source IDs are written in full (for example A-shell-04) or shortened within a block (for example K-04 means K-language-menus-04).

### [65] `65-ux-foundations-UI-NEXT.md` — UX Foundations: Principles, Patterns and Glossary
*new; absorbs Plan 97's principles, glossary, component guide and verification method.* Items: 24.

#### UX-001 — Adopt one interface glossary and en-GB spelling
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** K-language-menus-01, K-language-menus-04, K-language-menus-14, K-language-menus-15, E-styles-03, H-record-unify-15, J-settings-help-14 (part: naming), J-settings-help-03 (part: Settings names into the glossary), D-timeline-04 (part: noun decision)
- **Also from plans / OPEN_ISSUES:** `plan54-media-surfaces`, `plan97-§2-words`, `plan83-display-size-safe-area`, `plan86-reel-cover-selection`, `plan93-risks-naming`
- **Severity:** major · **Effort:** L · **Confidence:** verified (two "Shot 4" labels at `ax/complex-video-timeline-edited.txt:52,56`; "Storyboard" heading in `ax/video-unify.txt`; retired "Style Controls" still shown at `PicturePanel.swift:113,119` and undo label "Change Input Style" at `Workspace.swift:1755`; switcher "Keys | UI | Edit" at `LuttySettingsPanel.swift:16-46`. K-04's "Section" as timeline unit and H-15's "Video" as output word are excluded per O-2 and O-7)
- **Recommendation:** Make the table below Plan 97's Deliverable 4: one approved display term per concept. (1) Scope is display strings only: rail, headings, buttons, menus, tooltips, undo and History labels, status text, palette titles, Help, tutorials, CLI help and human-readable CLI output, and README, DESIGN and CLI.md. Identifiers stay stable: `lutty.*` ids, ShortcutAction cases (`.detectShots`, `.openSegmentSpeed`), CLI commands and JSON fields (`segment`, `section`), Automation step names and persisted filter values. (2) Every retired word stays a permanent palette and Settings-search synonym (J-14). (3) Homonyms are qualified at the label (K-14): the "Has Moments" filter; "AI Clean Up" versus the audio "Cleanup"; "Audio Noise Reduction" in Unify; "Beat-sync any template" and "Wipe any template"; "Open in Record › Composite". (4) State words follow K-15. The menu bar uses checkmarked nouns. Icon-button tooltips state both the action and the state ("Hide Part (shown)"). The empty choices are Any, Off, None, Folder default and Preset default, and bare "Automatic" is retired where a basis can be named ("Match source"). (5) Extend Plan 97's glossary check to Swift strings, tutorials, Help and docs, with an allowlist, failing on new hits. (6) "Section" means inspector sections only (O-2). Term credits: D-04 for Shot, Freeze and Close Gap; E-03 for Adjustments, Custom Style, Conversion and Base Contrast; H-15 for Part, Content, Screen, Frame and layout labels without numbers. The Unify rows need the Unify thread's sign-off (O-7).
- **Parity:** Display only: no CLI command, id or Automation step is renamed. Human-readable CLI output may say "shot" (O-2) while JSON keeps `segment`. Flag that `timeline inspect` text and History labels change wording, so text-matching `cli_parity` fixtures need updating. Persisted sort, filter and mark values map by id. Tutorial step titles must pass `tutorial check` (Plan 98).
- **Extends:** Plan 97 §2 "Words" (line 64), Deliverable 4 (glossary) and Verification "Glossary check" (line 154); Plans 61/62 (mixed segment and section terms); Plans 70/71 (Part and Storyboard terms).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

**Amended glossary** (K's table, amended by O-2, O-6, O-7, O-10, O-12, O-19 and J's Settings names; retired words become palette synonyms)

| Concept | Display term | Retire | Basis |
|---|---|---|---|
| Named look (Styles tab) | **Style**; the stack is **Style Layers** | Look as a noun; "look adjustments" | K-01, E-03 |
| The sliders | **Adjustments** | Style Controls; "Picture" meaning the sliders | E-03 |
| Saved slider snapshot | **Custom Style** | — | E-03 |
| Saved source/input bundle | **Recipe** | Recipe for grading or output | K-01 |
| Output specification | **Preset** (Export and Batch only) | Preset for grading | K-01 |
| Unify prebuilt bundle | **Template** | Style (Unify section) | O-7, K-01 |
| Whether a template grades | **Grading** (section and picker: "Use the template's grading" / "Keep each file's edits") | Look (section), Styling | O-7, K-01 |
| Unify output | **Reel**; opening still **Reel Cover**; preset "Instagram Reel" | Storyboard (heading), "video" as the output noun, Poster for a video cover | O-7, K-14 |
| Reel options file | **Reel Settings** | Reel Recipe | K-01 |
| Unify inputs | **files** (Files, Trim Each File, File Audio, Longest File) | Clips, Clip trim, Clip audio | K-04 |
| Recorded edit sequence | **Workflow**; recording verb **Record Steps** | Automation in user text; Record Workflow | O-19 |
| File-wide one-press fix | **Enhance** | — | O-6 |
| Slider auto-set | **Auto Adjust**; per control **Auto <Control>** | bare Auto; "All Supported Controls" | O-6, K-02 |
| Pre-adjustment normalisation | **Normalise Source** | Source Auto; values Auto Color / Auto Tone | O-6, E-02 |
| Learned personal offsets | action **Remember My Tweaks**; value "Auto Adjust + my tweaks" | Make This My Auto, My Auto, "+ mine" (My Auto Adjust stays a synonym) | O-6 |
| Colour-input interpretation | **Input Profile** | Input (bare) | O-6 |
| Log conversion LUT / log curve | **Conversion** / **Base Contrast** | Input Style / Log Rendering | E-03 |
| Warmth and Tint pair | **Warmth & Tint** | Temperature; "color temperature" | K-02 |
| Editing target | **Whole Image** ("the whole picture" in prose) | "Picture" except for the Picture tab | K |
| Timeline piece | **Shot** ("Shot 3", "Shot 2 · detected"); **Delete Shot**, **Remove Cut**, **Detect Shots** | Section, Segment (ids keep segment/section) | O-2, D-04 |
| Held frame | **Freeze** ("Freeze · 2.0 s"), never numbered; command **Freeze Frame** | "Shot 4, Freeze Frame" | O-2, D-07 |
| Retime vs viewing rate | **Shot Speed** (exported) / **Preview Speed** (view) | Segment Speed; Playback speed | O-2, D-06, C-03 |
| Ripple delete | **Close Gap (Ripple)**; kept gap "Gap · 2.4 s" | bare Ripple | D-08 |
| Inspector group | **section** | "Expands/Collapses this section." as help | O-2 |
| Layout region | **Inspector**; **Hide Inspector / Show Inspector** | Expand Preview as a name for hiding (the button keeps its icon) | O-10 |
| Suggested highlight | **Moment**; **Clear Suggested Moments**; filter **Has Moments** | Suggestion; moment ranges | K-04, K-14 |
| Still from video | **Save Frame / Copy Frame** | Grab Frame | K-04 |
| Cull rank | **Score** (including Sort) | Interest | K-08 |
| User marks | **Pick / Reject / Unmarked**; action **Clear Mark**; **Mark filter** | "Unmarked" as an action | K-15 |
| Automatic quality flags | **Issue filter**: Sub-second / Duplicate / Blurry or Utility | Flag; Accidental; Too Short | K-08 |
| Which files | **Current file · Selected files (n) · Shown files (x of y) · Picked files (n) · Whole folder**; **Select Shown**; **Clear Filters** | Current/Selected/Filtered/Picked Media; Entire Folder; Active; Current Item; clip or item for the file | UXP-5, K-03 |
| Record layout object | **Part** (Hide Part, Part Order); slots **Content**, **Screen**; borders **Frame** | Layer (Record); Secondary; "Screen / Focus" | K-14, H-15 |
| Record sub-page | **Record › Composite** in menus | bare "Composite" in first-level menus | K-14 |
| Generative edit / audio fix | **AI Clean Up** / **Cleanup** (audio only) | Clean Up (bare) | K-14 |
| Audio level | **Loudness** | Level | G-02 |
| Shape mismatch | **Fill Frame (crop) / Fit Whole Picture / Blurred Backdrop / Matte Colour**; picker **When Shapes Differ** | Framing and Fill as bare picker names | K-14 |
| Viewer vs crop magnification | **Zoom to Fit / Actual Size** vs **Crop Scale** | Fit Preview (third synonym); Scale; "Zoom" for crop | K-14, F-02 |
| Stabilisation limit | **Max Crop-In** | Max Zoom | spec |
| Reset verbs | **Reset** (to default) · **Clear** (empty content) · **Remove** (delete object) · **Revert Edits** (whole file) · **Reset UI** (window) | Clear Match; Reset for emptying; Restore | UXP-7, K-13 |
| Empty choice | **Any** (filter) · **Off** (disabled) · **None** (no object) · **Folder default / Preset default** (inherit) | bare Automatic; None for Off | K-15 |
| Settings sections | **Interface · Editing · On-Device Models · AI Generation · Shortcuts** | Keys, UI, Edit, Models, AI; "UI Settings" | J-03, J-14 |
| Help items | **Last Tutorial**; **Search Shortcuts & Profile**; menu **Lutty Help** | Feedback; Search & Profile; Lutty Tutorials | J-08, J-14 |
| Spelling | en-GB: **Colour, Normalise, Centre, Stabilisation, Licences** (noun) | color, center, stabilize in display strings | O-12, K-12 |

#### UX-002 — Name the automatic tools apart (Enhance, Auto Adjust, Normalise Source, Remember My Tweaks, Input Profile)
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** K-language-menus-02, E-styles-02
- **Also from plans / OPEN_ISSUES:** `plan93-what-it-searches`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (AX tooltips for Source Auto ("…Adjustments Auto sets editable slider values instead"), Make This My Auto ("…adjusted Picture after Auto…") and Enhance; Auto Options at `StylesPanel.swift:489-503`; Source Auto picker at `StylesPanel.swift:324-327`. K's "My Auto Adjust" and E-02's bare "Auto" are superseded by O-6)
- **Recommendation:** Keep all five mechanisms and give each a name that states its scope (O-6). These are display strings only. (1) **Enhance** stays the file-wide one-press bundle in the transport. (2) Styles' "Auto" becomes **Auto Adjust**. Per-slider menu items read "Auto Contrast" and "Auto Warmth". In Auto Options, "All Supported Controls" becomes "Everything Auto Adjust Can Set" and "Temperature (Warmth & Tint)" becomes "Warmth & Tint", and "color temperature" leaves the tooltip. (3) "Source Auto" becomes **Normalise Source**, with values that state their effect: Folder Default / Exposure & White Balance / Colour Only / Tone Only / Off. This is K's set; E-02 proposed "On" for the second value. (4) "Make This My Auto" becomes the action **Remember My Tweaks**. The "+ mine" badge and the Auto Adjust value read "Auto Adjust + my tweaks", "Update to Current My Auto" becomes "Update Remembered Tweaks", and Settings › Editing's My Auto group becomes "Remembered Tweaks". (5) "Input" becomes **Input Profile** and gains a tooltip. (6) Each main tooltip gains one cross-reference sentence in the Source Auto pattern, for example "Enhance runs Normalise Source and loudness on the whole file; Auto Adjust only sets the sliders you see." (7) While normalisation is active, a line under Auto Adjust explains why the picture changed without slider movement: "Source normalised (+0.2 EV) — change in Source & Recipes" (reuse `StylesPanel.swift:337`). (8) My Auto notices that use "Picture" to mean the sliders (`WorkspacePersonalAuto.swift:342,384,389,403`) say "Adjustments" instead. Enhance's step names follow UX-028.
- **Parity:** CLI `grade auto` and `auto bias`, `AutoMode` values and stored per-folder values are unchanged. CLI.md needs one sentence mapping the UI names to the CLI terms (the coordinator applies it). Undo and History labels change wording only, for example "Remember My Tweaks" at `WorkspacePersonalAuto.swift:477`. README:64/66 and the tutorials need updating.
- **Extends:** Plan 97 §2 "Words"; Plan 90 (one-press Enhance, LATER); Plan 92 (personal auto, LATER); Plan 93 (palette synonyms: the mockup's "Make This My Auto" row).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-003 — Tooltip style sheet and teaching tooltips (section headers, scope pickers, duration)
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** K-language-menus-11, K-language-menus-12, J-settings-help-10 (part: tooltip duration)
- **Also from plans / OPEN_ISSUES:** `plan97-§2-words`, `plan97-§7-hover`, `plan98-in-place-help-tooltips`
- **Severity:** major · **Effort:** M · **Confidence:** verified (204 "Expands/Collapses this section." pairs in `ax/`; empty detail on Media scope and Mute Audio in `ax/00-launch.txt`; duration default 1.0 s at `SettingsRegistry.swift:351-359`. K-12's counts are plausible but were not recomputed. "Empty tooltip" here means `optionTooltip` still shows the title and shortcut and only the explanation is missing)
- **Recommendation:** Publish a one-page tooltip style sheet and sweep all 894 tooltips against it (O-18); it amends Plan 97's "sentence case; title plus one line" rule. (1) Form: the control name in Title Case, then a sentence-case body of at most two full sentences — what it changes (verb-first for actions, state-first for values), then its scope or reversibility: "Mutes this clip in the export. The source file is untouched." Use "…" only in titles of actions that open a dialog, never "..." ("Match To…"); spelling is en-GB (UX-001). (2) Section headers stop saying "Expands this section."; the tooltip becomes a one-line contents summary in rail style ("Stereo Track — mute, channels and the waveform."), with open or closed kept in the accessibility value. (3) Every picker and slider gets a body, in this order: Export Which Files, Framing, Fill, Grading, Input Profile, Sort, Group by; then the silent sliders (EQ bands, Denoise, Unify durations, Grading Strength, Record Opacity and Solid Border, Shot Speed, Texture) and icon buttons (Mute Audio must say it changes the export; Timeline ⋯; Fit Preview). (4) AI model blurbs become a details line, "provider · relative cost/speed · best for"; thumbnail tooltips lead with mark and score. (5) Fix the case pairs (Noise Reduction, End Card, Aspect Ratio, Reset Solid Border). (6) Raise the default display duration from 1.0 s to 3 s, as a registry default only. (7) Lint: the UI tour fails when an interactive control lacks a body outside an allowlist (swatches, font names), and each picker exposes one accessibility element, not a label plus a chevron.
- **Parity:** Tooltip bodies are also VoiceOver hints (`accessibilityHint(detail)`), so they must stay speakable. `tooltips.duration` is a setting, outside edit history, and existing overrides are untouched. No CLI change. CLI help text follows the same en-GB sweep.
- **Extends:** Plan 97 §2 "Words" (line 64, amended); Plan 98 "In-place help: Tooltips on every control" (line 86) and Verification "Tooltips" (line 132); Plan 96 audit row `tooltips.duration`.
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-004 — What's-applied framework: header summaries, Edits line, edited markers, edited thumbnails
- **Pattern:** UXP-3 What's applied
- **Sources:** A-shell-04, L-complex-state-01, J-settings-help-07 (part: summaries), L-complex-state-12 (part: edited marker)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`
- **Severity:** critical · **Effort:** L · **Confidence:** verified (bare headers in `ax/complex-video-picture-cropped.txt`; the edited dot is drawn only in the Media grid at `MediaPanel.swift:487` from `isEdited`, `WorkspaceLoading.swift:311`; tray tiles still read "0:08" after the edits in `complex-video-expanded-preview.png`)
- **Recommendation:** Build one derived summary generator per tab: it reads the committed edit model the CLI reports, stores nothing, and refreshes on undo, redo and file switch. It feeds four read-outs. (1) Collapsed-header summaries in the existing `detail:` slot, in secondary type, as `value · value` with no label prefix, middle-truncated with the full text in the tooltip. Edit sections are blank at default, so any text means "changed here": Crop & Framing "9:16 · 405 × 720", Retouch "4 spots", Text Layers "2", Equalizer "Voice · Modified", Loudness "−14 LUFS". Configuration sections always show their value: Selection "3 of 6", Export Presets "Instagram Feed 4:5", Appearance "Near Black", Tutorials "9 guides" (J-07). (2) An Edits line under the tab title on editing tabs, shown only when the file has edits: "3 style layers · Crop 9:16 · 2 text · Cuts + freeze · 1 moment". Each segment is a button that opens and highlights its section through the palette's jump path, and the same string appears in Export ("Exports this file with: …"), Multi captions and Batch rows. (3) One edited dot, on a rail icon when that tab owns non-default state for the current file and on tray thumbnails, reusing `isEdited`, with the tooltip "Edited". (4) Tray and Multi thumbnails render through crop and grade from the preview cache; video tiles show the edited duration ("0:10"); Media › Info splits Source and Edited rows ("8.0 s → 10.0 s"). Timeline badges follow UX-084.
- **Parity:** Summaries are derived and never stored, so undo, Automation and the CLI are untouched. Strings must agree with what the CLI reports (`export plan`, `timeline inspect`). Thumbnails reuse the preview render path, so preview still matches export.
- **Extends:** Plan 34 §B2 rule 2 (header `detail:` names its subject); Plan 97 principle 6 and §5; `DESIGN.md:91` ("a dot if a look or crop is stored"); Plan 55 (counts); Plan 62 §4 (timeline badges, see UX-084).
- **Owner adaptation:** The compact Edits line also renders in the info area's Applied slot (UX-132).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-005 — Shared on-canvas mode bar and mode rules
- **Pattern:** UXP-4 Mode bar
- **Sources:** C-preview-06 (part: bar), C-preview-07 (part: bar), L-complex-state-02 (part: pill and persistence rules), L-complex-state-06 (part: pill), A-shell-13 (part: stage label), F-picture-01 (part: mode rules), F-picture-08 (part: a disclosure never enters a tool), I-batch-export-06 (part: export-frame identity tag)
- **Also from plans / OPEN_ISSUES:** `plan14-experience`, `plan97-§7`, `plan81-regions-editor`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (AX stage "Brush in style" persists in `ax/complex-video-expanded-preview.txt`, where no `Done` exists; auto-entry and silent `finishCrop()` at `Workspace.swift:1245-1247`; opening Retouch enters the tool at `RetouchControls.swift:108` and commits the crop at `WorkspaceRetouch.swift:327`)
- **Recommendation:** Build one on-canvas mode bar, top-centre in the existing overlay-pill style, for every state where a tool owns the pointer: brush painting, retouch, the crop draft, on-canvas text editing and the Record layout studio. Its content is "<Mode>: <target> · <state> — [secondary] [Cancel] [Done/Apply ✓] (Esc)", for example "Painting: Ethereal Brush · Paint · 5% — [Show Mask] [Done] (Esc)" or "Cropping 9:16 ● — [Cancel] [Apply Crop] (⏎ · Esc)", where ● marks a draft that differs from the applied crop. Rules: (1) only an explicit verb enters a mode — Edit Crop (C), Paint on Picture (B), Start Retouching (H) — never opening a section or switching tab; (2) the bar stays visible in Expand Preview and Full Screen; (3) while a mode is active, actions that act on the file (Enhance, AI Clean Up, Save Frame, Style Library commits) are disabled with "Finish painting first — Done or Esc" or "Apply or cancel the crop first", and so is Play unless painting during playback is supported; (4) one mode at a time, and entering one hides the other's handles; (5) changing file ends a mode, since strokes are already committed one by one, but a pending crop or geometry draft is never committed silently: leaving offers Apply / Discard / Keep editing (O-4; the alternative is that the draft stays pending and visible); (6) the status line mirrors the mode at top precedence, and Plan 34's target bar and Done stay as mirrors; (7) a passive variant without buttons labels the stage: "Export frame · Feed 4:5 · 1080 × 1350 · padded" (from `exportPreviewPlan`), "Original" while Compare is held, "Multi · 3 files"; (8) the bar never renders into Save Frame or export.
- **Parity:** The bar is view state. Done, Apply and Cancel call the existing transactions (`finishCrop()` and `cancelCrop()`: undoable, recorded, CLI `edit crop`). Discard records no edit. Apply stays one undo step. Automation must not record attempts that the mode lock blocked. Add an export-exclusion test for the bar.
- **Extends:** Plan 34 (target bar, Done, B/Esc, locked Mask; live-GUI checklist item 5); Plan 56 (shared stage; overlays hidden while cropping); Plan 97 §7 "which mode owns the pointer" (line 119); `GEOMETRY-PLANS.md:136` (crop as an explicit mode).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-006 — Status line contract: zones, precedence, lifetimes, idle identity and scope
- **Pattern:** UXP-6 Status line contract
- **Sources:** A-shell-08, L-complex-state-09, A-shell-12, C-preview-04 (part 3: post-run summary channel), C-preview-08 (part 1: hint channel), D-timeline-07 (part: confirmations), J-settings-help-10 (part: tip slot)
- **Also from plans / OPEN_ISSUES:** `plan57-item6`, `plan58-risk1`, `plan97-§5`, `plan99-rules-errors`, `plan99-rules-cancellable`
- **Severity:** major · **Effort:** M · **Confidence:** verified (the Retouch hint appears in six non-Picture AX states; the freeze toast outlives a later Add Moment, `lutty_ui.py:600-616`; the file name is suppressed at `WorkspaceView.swift:70`)
- **Recommendation:** Implement the zones and their precedence once, in the StatusLine input (`WorkspaceView.swift:466`), not at each call site. Left: the Timeline, Media and Inspector toggles on every tab, in that order, plus Reset UI (UX-021); the "6 files" count leaves the Media toggle. Right: Reset Edits, Jobs, History, Undo, Redo. Centre: one slot where the highest item wins — (1) the active mode, mirroring the mode bar; (2) recovery or error; (3) background progress; (4) the last-action confirmation naming its Undo, worded from the same undo label as History ("Added a 2.0 s freeze frame after Shot 3 — ⌘Z undoes"; "Enhance: Colour applied · Audio OK — hold ` to compare, ⌘Z undoes all"; "Edits reverted for Lavender-Rec709 — ⌘Z restores them"), fading after about 6 s, at the next action, or on a tab or file change; (5) the one-time tip slot ("New here? Start the 2-minute tour", UX-129); (6) idle identity and scope, "Lavender-Rec709 ● · 3 selected · Filtered", which replaces "6 media files · 2 imported styles" (the styles count moves to Styles) and drops the file-name suppression at `WorkspaceView.swift:70`; with two or more files selected in Single preview, idle appends "— View Together". Tool hints such as "Retouch: drag across blemishes…" move to the tool's section or mode bar; as a minimum fix, clear them on tab switch. L-09's per-tab summaries for Export and Batch belong in the UXP-2 consequence line, so the two never duplicate each other. VoiceOver announcements follow the same order. At compact widths the file name truncates in the middle before any count is dropped.
- **Parity:** Status text is not recorded and the CLI does not report it. Tutorials that assert status strings must be updated. The confirmation text derives from the undo label, so app wording and History agree.
- **Extends:** Plan 57 §Status line; Plan 58 §1 (status tray, next-Undo note, line 23); Plan 97 §5; Plan 98 "First-run guide".
- **Owner adaptation:** (OA-2) This contract now governs **two trays**. UX-131, the preview tray, holds the controls; UX-132, the info area, holds the state. Read "status centre" and "idle" in this item as the info area's slots, and "last-action confirmation" as the preview tray's last-command read-out beside Undo and Redo. Reset UI stays on the right of the preview tray (OA-1).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-007 — Scope vocabulary with live counts at the point of action
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** K-language-menus-03 (pattern evidence from B-media-04, I-batch-export-03, L-complex-state-12, E-styles-12)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`, `plan97-§7`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the menu files match: `menus/video-export--expanded-p1--media-scope.txt` has no counts; three different Clear Selection tooltips in AX; the Media scope picker has an empty detail)
- **Recommendation:** Use five scope words in every menu, label, tooltip, status read-out and CLI help text: Current file · Selected files (n) · Shown files (x of y) · Picked files (n) · Whole folder. (1) Retire "…Media" as a count noun, along with "Filtered Media", "Entire Folder", "Active" and "Current Item": "Match All Selected to Active" becomes "Match Selected Files to Current File", "Match Current Item to This" becomes "Match Current File to This", and "Showing all media" becomes "Showing all files". (2) Every scope menu item shows a live count from the same source the action uses (`exportScopedURLs`, `selectedTargets`); an item with a count of zero is disabled with its reason: "Selected files (0) — select files in the tray or open Batch". (3) Labels at the point of action name the target and the count, and spell out Plan 55's rule where it applies: "Apply to 3 selected files" versus "Apply to current file only (not in selection)"; "Find Moments in 3 selected videos". (4) Clear Selection has one meaning, with the tooltip "Deselect every file, including files hidden by filters."; Unify's command becomes "Remove All from Reel". (5) Export's "Media scope" picker becomes "Export Which Files", with a tooltip in the Filter Media pattern: what the set is, and what stays unchanged. (6) "Filtered" survives only as a state badge in the idle read-out and the filter chip ("Filtered · 6 of 240 shown · Clear Filters"), never as a scope option. Keep "One Undo restores them." Per-area application: UX-035, UX-056, UX-098, UX-103, UX-104.
- **Parity:** Medium risk. Batch and Export scope is recorded by Automation and exposed as CLI `--scope current|selection|filtered|picked`. Change labels only, keep the enum and CLI values, and add counts as display text. CLI help adopts the same words. The Unify rename is a Unify UI label, so coordinate it with the Unify thread.
- **Extends:** Plan 55 (selection model; "counts say so"; the "Filtered · Clear" chip, line 32); Plan 97 §2 "Words".
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-008 — Reset grammar (Reset / Clear / Remove / Revert) and one reset-control rule
- **Pattern:** UXP-7 Reset and undo grammar
- **Sources:** K-language-menus-13, A-shell-11 (part: reset rule), E-styles-10 (part: rule), G-audio-text-12 (part: reset tooltips), J-settings-help-13 (part: one idiom per surface), C-preview-02 (part 3: standalone transport resets)
- **Severity:** major · **Effort:** M · **Confidence:** verified (the RGB doublet in AX and at `TonalRGBControls.swift:28-40`. Reset coverage: A-11 counted Picture 6/6, Audio 4/6, Unify 0/8, Batch 1/5 and Export 2/5, and grep still finds no `.resetAction(` in `UnifyPanel.swift`. "Nothing to reset" appears nowhere in LuttyApp. E-10(d)'s "hide arrows at default" is excluded per O-21)
- **Recommendation:** Adopt one reset grammar app-wide. (1) Verbs: Reset returns a value to its default, Clear empties content (strokes, search, filters), Remove deletes an object, Revert Edits discards a file's edits, and Reset UI restores the window. Renames: "Clear Match" becomes "Remove Match"; "Reset Background and Content" becomes "Clear Background and Content"; Text Layers' reset becomes "Remove All Text" (no confirmation; tooltip "Undo brings them back"); the Text Presets reset becomes "Reset Selected Text Style"; the Style Layers reset becomes "Remove All Layers"; Record's "Reset Layout" becomes "Reset to Presenter Template"; the Adjustments reset names its target ("Reset Adjustments (Whole Image)"). (2) Tooltips read "Reset <thing> to <target>.", followed by "Undo restores it." for edits; group resets list their members, as Reset Light does; Reset Detail covers the same members everywhere; Styles' per-slider ↺ stops showing the slider's own help. (3) The ↺ glyph means "reset this edit" and nothing else; view and filter resets use text ("Clear Search & Collection" on the Style Library header). (4) Every section that owns state shows ↺, dimmed at default with the tooltip "Nothing to reset" (O-21); close the coverage gaps and add the rule to `Scripts/test_section_inventory.py`, with documented exceptions such as Waveform. (5) One idiom per surface: no in-body duplicates of a header ↺ (Settings in UX-125, RGB in UX-054). (6) Delete the transport's standalone Reset Playhead and Reset Playback Speed icons: clicking the timecode (or pressing Home) returns to the start, clicking "1×" resets the speed, the slider's right-click reset stays, and Reset Playhead remains an accessibility action on the scrubber.
- **Parity:** Every reset stays one undoable, Automation-recorded action. No reset behaviour changes. The renames ("Remove Match", "Reset to Presenter Template", "Remove All Text") change display and History titles only; action ids and CLI names are kept. Tutorials that target the transport reset icons need re-anchoring.
- **Extends:** Plan 57 (Reset UI, sections, Collapse All); Plan 97 principle 5 and §5 ("destructive actions… simply undoable").
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-009 — Legible Undo and History: one Undo pair, named actions, current-file history
- **Pattern:** UXP-7 Reset and undo grammar
- **Sources:** L-complex-state-03, K-language-menus-09 (part: duplicate Undo), A-shell-10 (part 2)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#integration-after-v0210`, `plan64-section3D-history-document`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (History is a global stack: scope `v=All Edits` in `ax/complex-history.txt`; "Undo Edit / Redo Edit" have fixed titles at `UnifyAutomation.swift:163-166`. Correction: "Current File" is a new scope; today's options are All Edits, the tab's `EditScope` and Timeline, at `HistoryBar.swift:171-177`)
- **Recommendation:** Make undo say what it will do and where. (1) **One pair in the Edit menu.** One Undo/Redo pair, titled "Undo <Action> · <target>" ("Undo Paint · Ethereal Brush", "Undo Change Crop · Lavender-Rec709"), with Edit History… below it. Delete the fixed-title "Undo Edit / Redo Edit" items (`CompositeAwareHistoryMenuCommands`, `WorkspaceComposite.swift:206`). When a text field is first responder, the merged pair must still route to that field's own undo. (2) **Status buttons.** The status-line Undo and Redo buttons carry the same short label ("Undo Paint"), and the last-action confirmation (UX-006) uses the same string. (3) **Current File scope.** History gains a Current File scope as its default, built on `EditHistoryEntry.media` (`HistoryBar.swift:180-182`). All Edits and the existing per-tab scopes stay one click away and are remembered per session. (4) **Values in entries.** Each entry gets a second line with values: "Adjust Audio — Bass −12 dB · Pacific…", "Paint — Warm Brush, stroke 3", "Change Crop — 16:9 → 9:16". (5) Drags on one control merge into one entry; check the 650 ms coalescing against long drags. (6) Marks get a flag glyph and a "Marks" toggle in the scope menu. (7) The History header states where the next Undo will act: "Next Undo: Mark Pick · Sony-a7IV.ARW (Media)". Clicking an entry for another file first switches the preview to that file. (8) Remove the duplicate Undo/Redo row from the History popover, keeping one labelled pair. Unify's reel stack follows the same convention ("Undo Reel Change · Reorder").
- **Parity:** Labels come from the existing undo payloads. History scope is view state. Any coalescing change must keep one-Undo semantics identical for CLI `history` and workflow recording, so flag it for the `cli_parity` scenario. Text-field undo must keep working, because the system pair is responder-chain undo and the app's ⌘Z goes through the ShortcutAction monitor.
- **Extends:** Plan 58 §1 item 3 (History popover with a next-step note, line 23); Plan 97 §4 (menu bar); Plan 94 (macOS conventions).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-010 — Explain the unavailable: one disabled-reason predicate, and the hide-or-disable rule
- **Pattern:** UXP-9 Explain the unavailable
- **Sources:** K-language-menus-06, E-styles-09 (part: reasons), C-preview-12 (part), D-timeline-11 (part 3), D-timeline-06 (part 3), F-picture-09 (part), A-shell-10 (part 5)
- **Also from plans / OPEN_ISSUES:** `plan99-rules-errors`
- **Severity:** major · **Effort:** M · **Confidence:** verified (187 of 558 menu files contain `[disabled]`; Moments items are disabled with no reason in `menus/tray-menus--moments.txt`. Excluded: the separator "defects" (dump artefact), F-09's "omit Stabilisation" (O-20), D-06's pitch disable (already built at `SegmentSpeedPopover.swift:218`), and A-10's disabled-File evidence (capture artefact))
- **Recommendation:** Every disabled control and menu item carries its reason. One predicate per control returns both the enabled state and the reason, so they cannot drift, and the palette shows the same string. Inline, the reason is a caption or a parenthetical ("Keep Only Moments (no moments yet)"). Menus can't show subtitles, so there the reason goes in the item's help tag, in the parent control's tooltip ("Play Moments Only needs moments — run Find Moments first") and, where one cause blocks a whole group, in a single unselectable line at the top of the group ("No moments yet — Find Moments analyses sound and motion"). The wording is "<Item> — <what to do first>": "Paste Edits — copy edits first", "Save as Custom Style — move a slider first", "Remember My Tweaks — turn on Normalise Source, then tweak a slider". Extend the existing "Select files first." to the thumbnail, Moments and Adjustments ⋯ menus. Blocking reasons link to their fix (UXP-2). Never show a menu whose only item is disabled: the five one-item slider menus (Definition, Saturation, Noise Reduction, Sharpness, Vignette) keep only the visible ↺ until the slider leaves neutral, and empty groups are removed. Hide or disable (O-20): keep a control visible and disabled where users would look for it — Stabilisation on stills ("Video only", already built), Audio Pitch on a silent clip with "This clip has no audio track" as its reason, and "Retime overlays with clip" disabled with "No timed overlays" instead of appearing and vanishing. When the object a group acts on doesn't exist, replace the group with one line, so a silent clip's tray audio row reads "No audio track" instead of disabled Mute, Remove and Open Audio.
- **Parity:** Reason strings come from the enablement predicate. Automation must never record an explanatory no-op. Palette disabled rows reuse the same predicate (Plan 93: "Disabled rows stay visible with the reason").
- **Extends:** Plan 97 §5 (empty states and errors); Plan 93 Experience (disabled rows with reasons, line 31); Plan 34 §B2 rule 1 (one home per action).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-011 — Menu contract: shortcuts shown, current value marked, honest picker contents
- **Pattern:** UXP-10 Command and menu contract
- **Sources:** K-language-menus-05, K-language-menus-08
- **Also from plans / OPEN_ISSUES:** `plan97-§4`
- **Severity:** major · **Effort:** M · **Confidence:** disputed in part (the shortcut half is verified: no LuttyApp menu item uses `.keyboardShortcut` except sheet default and cancel actions, and Settings… shows no ⌘, at `LuttyApp.swift:59`. The current-value half is already implemented for `LuttyPicker` (`EditorControls.swift:280-286`), `BatchGroupedPresetPicker` (`ExportPresetViews.swift:652-656`) and the Auto Method menu (`StylesPanel.swift:507`); the dump can't show image checkmarks. Preset section headers already exist (`ExportPresetViews.swift:648`). Both parts are excluded. The Brush In duplicates and the Flag mismatch are verified)
- **Recommendation:** Finish the in-app menu contract. (1) **Shortcuts.** Every command item in every in-app menu shows its effective, user-remapped ShortcutAction binding in the trailing column, refreshed when the profile changes. Context-scoped keys appear only in menus where they fire: in the thumbnail menu Pick P, Reject X, Clear Mark U and Copy Edits ⇧⌘C; in Moments M and ⇧M; in the timeline Delete ⌫. ShortcutRouter handles unmodified single keys, so render those as trailing text, not as an NSMenu key equivalent that could take over routing. (2) **Current value.** Audit only the custom menus for ✓: Record part menus, `StyleContextMenus.swift` and `TextOverlayMenu.swift`. Consider native state checkmarks so that captures and VoiceOver see them. (3) **Honest contents.** Sort items use full phrases ("Capture Date", "File Size", and "Score" for Interest), and Sort and Group by get one-line tooltips. The Flag filter becomes the Issue filter, with "Sub-second / Duplicate / Blurry or Utility" matching its tooltip. The duplicate Brush In entries read "Warm · Built-in" and "Warm · Warm.cube". "Include Video Input Settings" leaves Apply's destination list and becomes a separated checkable item, "Also Copy Input Profile", or a checkbox beside Apply. The Record Layout picker drops its "1." numbering and shows the 1–9 and ⌃⌥ keys as trailing text, with the tooltip "Press 1–9 in Composite; ⌃⌥ cues while recording." (4) Every new menu follows this contract. The menu bar itself is UX-023.
- **Parity:** None for display. Renamed sort and flag options keep their persisted ids, and the CLI value names (for example `interest`) stay as aliases. No new commands.
- **Extends:** Plan 97 §4 (menu completeness; context menus in the same order); Plan 93 (shortcuts shown only in palette rows today); Plan 59 (preset lists); Plan 53 (sort and group).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-012 — Labels over glyphs: the icon-only policy
- **Pattern:** UXP-11 Labels over glyphs
- **Sources:** C-preview-02 (part: policy), E-styles-12 (part: policy), G-audio-text-04 (part: voice icons), I-batch-export-08 (part: icon picker), B-media-02 (part: label)
- **Also from plans / OPEN_ISSUES:** `plan97-§2-icons`
- **Severity:** major · **Effort:** S · **Confidence:** verified (`LuttySegments` has a titled variant at `EditorControls.swift:363-372` that the Cull switch doesn't use (`CullInspectorControls.swift:10-20`); Voice segments are icon-only at `AudioPanel.swift:250-258`; Apply's four segments have empty details. B-02's critical rating is carried by UX-092, where the Cull application lives. C-02's "label until first use" is excluded per O-9)
- **Recommendation:** Write one icon policy for the whole app, generalising Plan 34 §B2 rule 6. (1) Icon-only is allowed for a closed list of universal glyphs: play/pause, the eye, the row "⋯", the ↺ reset, close, and the rail icons (which gain labels in UX-017). (2) Every control that acts on the file or enters a mode carries a permanent short text label at every width: Enhance, Moments, Save Frame, AI Clean Up, Cull, Paint on Picture, Edit Crop, Start Retouching, Import, Apply To…. Compact layouts fold a labelled group into a menu before stripping text (C-01). (3) View-only controls may stay icon-only, but only when grouped and visually distinct: no two diagonal-arrow glyphs, no two identical resets, and no three grid glyphs in one row. Each symbol has one meaning; the sparkles family appears once. (4) Icon segmented controls switch to `LuttySegments`' titled variant (icon plus text): Browse | Cull (O-15); Off | Isolate Voice | Reduce Voice; and Batch Apply's Enhance | Copied Edits | Recipe | Workflow. (5) Add an inventory check: a control rendered icon-only outside the allowlist fails the UI tour. This touches Plan 56's owner decision "plain icons in a row" (O-9) and reverses Plan 58 §2's icon-only Browse | Cull (O-15). "Label until first use, then icon-only" is recorded as an option and not adopted, because chrome that adapts changes under the user. The per-tab work is in UX-026, UX-056, UX-073, UX-092 and UX-103.
- **Parity:** None. Labels are additive, and `ui action` names and accessibility identifiers are unchanged. Re-capture tutorial anchors after the transport changes width.
- **Extends:** Plan 34 §B2 rule 6; Plan 56 "Overlays in the preview" (line 104, owner decision); Plan 58 §2 (Browse | Cull icons); Plan 97 §2 "Icons" ("one symbol per meaning").
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-013 — Gesture grammar for direct manipulation
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** D-timeline-10 (part 3), C-preview-10 (part: click precedence), D-timeline-02 (part: rule)
- **Also from plans / OPEN_ISSUES:** `plan97-§7`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (on the timeline, double-click deletes and right-click splits, `WorkspaceTray.swift:309-327`; click-to-play is delayed and Media-only, `Viewer.swift:128-142`; plain scroll changes preview speed, `Viewer.swift:270-299`, a gesture C-10 missed)
- **Recommendation:** Adopt one gesture grammar for every surface the user manipulates directly — the timeline, the preview canvas, Style Library tiles, the Record layout studio and the Unify storyboard. Click selects; dragging the body moves; dragging an edge resizes or trims; right-click opens the object's canonical menu (UXP-10); Delete deletes the named selected object ("Delete Shot 2", "Delete Moment"); double-click opens or zooms and never destroys; Escape clears the selection. (1) Retire the timeline's destructive bindings: double-clicking a shot selects it and zooms to it, and right-click opens its menu (UX-081). If the old gestures survive at all, they move behind ⌥ and are listed in that menu. (2) Canvas click precedence is the active mode, then a text layer, then playback. Click-to-play works immediately on every tab where the pointer has no other job (Media, Styles outside brush, Audio, Text off a layer, Export, Batch), with a brief play/pause glyph in the centre and without today's double-click delay. So a double-click on the canvas no longer toggles Full Screen, which keeps its button and menu item (the alternative is to keep it on every tab with C-09's "Esc to return" pill). (3) Every gesture has a visible equivalent and is taught once, in an empty-lane hint or a tooltip. Moments' drag-resize (`MomentsLane.swift:438`) is the model, and shots that cannot move say "Shots stay in order; drag an edge to trim". (4) Hidden gestures are documented or retired: name scroll-to-change-Preview-Speed in the speed tooltip, or move it behind ⌥ if testing shows accidental changes; tile double-click and scroll become visible in UX-048.
- **Parity:** The same Automation and CLI actions sit underneath. Text and moment drags stay undoable and CLI-visible and respect Plan 61's retime rules. Freeing right-click removes Plan 61's conflict with its easing menu. Tutorials and Help that describe the old gestures need updating.
- **Extends:** Plan 62 (lanes; "Hovering an edge highlights trim handles"); Plan 42 (right-click segment menu, lines 15, 25); Plan 97 §4 (context menus on every segment) and §7 (which mode owns the pointer, line 119); Plan 60 (hover-probe rules).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-014 — Disclosure ladder: starting section, stateful default-open, frequency order
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** A-shell-02, J-settings-help-07 (part: default open)
- **Also from plans / OPEN_ISSUES:** `plan57-default-state`, `plan97-§2-layout`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`defaultExpanded = false` app-wide at `LuttySectionRegistry.swift:79`; Plan 57's all-collapsed default at line 55. A-02's claim that first launch expands everything on Media is unconfirmed: `00-launch` shows it, but no code cause was found)
- **Recommendation:** Apply the disclosure ladder to every tab, using the table below. (1) Level 0: on a tab's first visit and after Reset UI, exactly one starting section is open — the one holding the first useful action (O-1). Where state matters, state chooses it: Record opens Permissions while anything is not allowed, and Batch opens Selection while it is empty. The tab's primary action (UX-015) is pinned, and every other section shows a header with its summary (UX-004). (2) Level 1 opens once, by state, after the first relevant action, and after that follows the user. (3) Level 2 is one named step away: a labelled button, section or menu item, never only a hover, right-click or double-click. (4) Sections are ordered by how often the task comes up; a problem badge, such as a mis-decoded source or a blocked permission, raises its section to the top. (5) Opening a section never enters a tool (UX-005). (6) Persist "visited" per tab; the user's later open and closed choices win. Reset UI returns each tab to its starting state, not to all-collapsed, so update `Workspace.resetUIDetail`, the Reset UI tooltip and Plan 57's Default state. (7) Extend `LuttySectionRegistry` with a starting-section rule per tab; tutorial reveals, palette reveals and Enhance's "open the owner" still win, and `--expanded-pN` captures keep their meaning. (8) No welcome panel; empty inspector space stays empty or shows the rail's one-line description. The starting sections follow A-02, except where a later area finding chose differently: Audio opens Loudness (G-02), Unify opens Template under the pinned Reel finish line (H-09), and Settings opens Interface (J-01) rather than A-02's "none".
- **Parity:** Section state is an app preference: not undoable, not recorded by Automation, and kept app-only, as for CLI `ui action reset-ui` today. `Scripts/test_section_inventory.py` and the Expand All captures must be updated.
- **Extends:** Plan 57 §Default state (line 55), reversed for first visits only (O-1); Plan 97 §2 "Layout" (line 63) and §5 (empty states); Plan 34 (Styles order "Style Layers first", reversed for unedited files in UX-047).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

**Per-tab disclosure ladder** (synthesised from the twelve reports' disclosure maps)

| Tab | Level 0: starting section | Level 1: opened once by state | Level 2: one named step |
|---|---|---|---|
| Media | Library: Open Folder… / Add Files… / Import from Photos and the catalogue; Search & Filter closed | Own folder → catalogue by Capture Date, grouped by Day (O-16), "N of M shown"; first ⌘-click → Selection with count; entering Cull → Cull section with Pick / Clear Mark / Reject | More filters, burst grouping, Moments analysis, Info, Grid size; AI Generation (header switch; Task and Prompt open) |
| Styles | Style Library (Original ticked, the usage hint, tiles of this picture) | Style applied → Style Layers summary; Auto Adjust → Light and Colour groups and Method row; layer selected → Layer and Mask sections | RGB and Detail groups, per-slider Auto, Match To…, Source & Recipes internals, Shot Match |
| Picture | Crop & Framing, calm: destinations, Auto Frame, Edit Crop; no handles | Edit Crop → handles, "Keeping W × H", Crop Scale, guides, Apply/Cancel; destination other than Original → safe zone, Saved Crops | Perspective & Lens body, Start Retouching, Depth fine-tune, Stabilisation detail (disabled on stills: "Video only") |
| Audio | Loudness: Normalise, target, source LUFS, Trim | Normalise on → target picker and meter; Cleanup opened → Denoise anchors, worded Voice, Reduce Rumble; Equalizer → four task presets | Show Bands…, Edit Channels Separately, Match To… sheet, Waveform |
| Text | Text Presets: Titles / Text / Watermarks, previewed on hover; Font below | Layer added or selected → words editor, Font enabled, timing on video | Adjust Text… (colour, position, background, Start/End, Insert Token), safe-zone guide |
| Record | Permissions while anything is missing, else Sources; readiness header with ● Record pinned | Sources allowed → Save To summary, Background & Content, layout picker; after first take → Review | Customise Layout… (studio), advanced Formats, cue keys in Settings › Shortcuts |
| Unify | Template (four starter tiles); Reel finish line pinned, disabled with "Add media to export"; empty stage offers Add All Shown (n) | First file → storyboard, More Templates…, Titles, Format summary and orientation suggestion | Pacing, Transitions & Motion, Grading Strength, audio detail, Format detail, Workflows/Recipes behind Reel ⋯ |
| Batch | Selection while empty ("0 selected", Select Shown, Clear) | Selection made → "Apply to N", Photo/Video export summary, Make Reel | Export Set and Carousel modes, Match Audio sheet, Match To Still |
| Export | Export Presets (current kind, Social expanded); Export header pinned | After first export → Quick Export with named payload, Recent, queue; social preset → Framing group, safe zone follows | Custom format and codec, Export Set editing, saved-preset management, Post Notes, EXIF/GPS/DPI |
| Workflows | Record Steps (no workflow yet) | Steps exist → Workflow; saved → Run, with its scope | Import/Export, Manage, Graph view |
| Settings | Interface › Appearance, search visible | Last section restored; "Changed only" once an override exists | Other sections, Advanced disclosures, Export/Import Settings |
| Help | Start Here checklist and Tutorials (Video and Photo first) | Resume card, completion ticks, Last Tutorial after a completion | By-job groups, Reference, search results |
| Updates | What's New card (since last seen) | — | Release History |

#### UX-015 — Primary action header component
- **Pattern:** UXP-2 Primary action header
- **Sources:** H-record-unify-01 (part: component), I-batch-export-01 (part: summary line), H-record-unify-13 (part: finish line)
- **Also from plans / OPEN_ISSUES:** `plan97-§2-layout`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (no Record button in `ax/video-record.txt:89`; `revealed: record.phase != .idle` at `RecordPanel.swift:23`; Batch and Export headers set no `detail:` (`BatchPanel.swift:35-56`, `ExportPanel.swift:234-293`); Unify's Format comes last at `UnifyPanel.swift:21-31`)
- **Recommendation:** Build one shared header for every tab whose job ends in a verb. It is pinned under the tab masthead, above all sections, and holds the primary button plus one consequence line that is always current. It never sits inside a collapsed section, and the tab keeps no second copy of the button, so there is no Record button on the stage. Examples: Record "● Record ⌘↩" over "Ready · Take 1 · About 55 MB/min · Over 10 hours left"; Export "Export" over "Feed 4:5 · Current file · Beside source, in export/"; Unify "Export Reel…" over "1:04 · Landscape 1080p · MP4 (H.264) · Blurred backdrop", adding "Last: ~/Movies/Holiday.mp4" after the first export; Batch "Apply to 3 Selected Files"; Workflows "Run Workflow" over "3 steps · Selected files (3)"; Media "Open Folder…" while the library is empty. (1) When the action is blocked, the line gives the one blocking reason as a link that opens and highlights the section that fixes it ("Camera not allowed — Allow in Permissions", "Add media to export"), reusing `openInspectorSection` (`PaletteJump.swift:318`); the button stays visible and disabled (UXP-9). (2) The text comes from the same plan the CLI reports (`export plan`, the Unify plan, Record readiness), reusing strings already built for tooltips and skip notices, and refreshes on undo, redo, file change and selection change. (3) Details stay in the section below: elapsed time, warnings, recovery and queue rows. (4) The top pin is chosen over I-01's "move the delivery section up" because it is the only placement that survives every expanded state. The per-tab work is in UX-034, UX-045, UX-096, UX-097, UX-108, UX-109 and UX-110.
- **Parity:** No new commands. The buttons call `startRecording`, export, `unify run` and workflow run as today, and the consequence text reuses CLI plan output. Recording is not an edit. The header itself is view state.
- **Extends:** Plan 82's sketch (Record always visible in the stage footer); Plan 55 (Batch/Export sections); Plan 59 (presets); Plan 70 (Parts: "Exports 2 parts"); Plan 63 (workflow run).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-016 — Preview before commit, and an Undo notice instead of a confirm
- **Pattern:** UXP-13 Preview truth / UXP-7 Reset and undo grammar
- **Sources:** E-styles-04 (part c), G-audio-text-08 (part: hover preview), H-record-unify-10 (part: live thumbnails)
- **Also from plans / OPEN_ISSUES:** `plan97-§5`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (no "Replaced … Undo" notice exists in the code; a Text preset click adds a layer at once, `TextPanel.swift:301-319`; Unify tiles show icon and name only, `UnifyPanel.swift:189-226`. The Styles hover-preview delay setting exists (`stylePreviewDelay`, `Workspace.swift:612`))
- **Recommendation:** Let people judge before they commit, and replace confirmations with Undo. (1) **Previews.** Hover and keyboard focus preview without side effects on three surfaces: Style Library tiles, Text presets and Unify templates. The preview renders on the user's current frame through the same renderer as export (the text overlay renderer, the grade path). It honours the existing preview delay (0.5 s), changes neither playhead nor selection, creates no undo step and no Automation record, and ends on pointer exit, on Escape or on any commit. A click still commits as today. (2) **Tiles show the user's picture.** Unify template tiles use the first segment's still. Style Library tiles use the current frame, with the sample scene as a fallback while they render (O-13, UX-051). Thumbnails are cached and rendered off the main actor, since Plan 70 flags the planning cost. (3) **Undo, not dialogs.** Destructive but undoable actions never open a dialog. Instead they show a short-lived notice beside the control with an Undo button, mirrored as the status line's last-action confirmation. Examples: "Replaced 3 layers — Undo" when one tile click replaces a stack of two or more; "Removed all text — Undo". The notice's Undo is the ordinary one-step ⌘Z. (4) Only actions that cannot be undone, such as Settings resets, confirm, with a dialog naming the scope (UX-125).
- **Parity:** Hover previews create no undo step and no Automation record. They render as a temporary overlay through the export renderer, so preview matches export. The notice's Undo is the normal undo path. Recipes and the CLI (`text presets`, `--style`) are untouched.
- **Extends:** Plan 97 §5 ("Destructive actions use one confirmation pattern, or are simply undoable") and §7 (hover previews); Plan 34 §B2 rule 6; Plan 70 (Unify planning cost for thumbnails).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-200 — Show analysis state where the work is: one status chip and one inspector status row
- **Pattern:** UXP-6 Status contract (Progress slot) / UXP-3 What's applied
- **Sources:** plan00-exp§3 (`AnalysisStatusChip`, `AnalysisInspectorStatusRow`), plan00-secondary (Low Power / thermal pause chip on queued tiles)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in Sources/LuttyApp (no `AnalysisStatusChip` or `AnalysisInspectorStatusRow` symbol) and OPEN_ISSUES.md "On-device ML foundation" (only the download prompt, action button and On-Device badge are listed as ready)
- **Recommendation:** Build Plan 00's two analysis-state components once, and use them for every on-device analysis: Smart Mask tracking, Depth, Stabilisation, Cull, Moments, Shot Match batch and Versions. (1) **Inspector row.** One line at the top of the owning section, in its existing status position. It has five states, each with one action: "Analysing shots · 62% [×]", "Ready · Cached · 14 shots [Re-analyse]", "Outdated · Source changed [Re-analyse]", "Paused · Low Power Mode [Run Now]" and "Analysis failed · Corrupt audio [Retry]". Stabilisation, Smart Masks and Depth each have their own row today. Move them onto the shared row so wording, order and action placement match. (2) **Tile chip.** An 18 pt chip at a tile's top-trailing corner for analysing (a ring), paused, stale and failed. Show nothing when ready, unless the active mode filters by analysis (Cull, Moments). The tooltip names the feature: "Analysing · Moments · 45%". (3) The same model feeds the info area's Progress slot (UXP-6) and the Jobs row (UX-208), so the three can't disagree. (4) Keep the existing 500 ms delay before anything appears. Chips reuse existing badge styling.
- **Parity:** None (view only). Analysis runs are not edits and stay outside undo and Automation. CLI `analysis status` already reports these states, so use its state names as the model.
- **Extends:** Plan 00 §Experience 3 (Analysis progress chips); Plan 51 (Cull analysis header); Plan 54 (Moments progress); Plan 41 §States.
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-201 — One "where it runs" marker: On-Device or Cloud
- **Pattern:** UXP-8 Glossary and copy style / UXP-3 What's applied
- **Sources:** plan00-exp§2 (`OnDeviceBadge` / `CloudServiceBadge`)
- **Severity:** minor · **Effort:** S · **Confidence:** plan-sourced; status checked in Sources/LuttyApp (`OnDeviceBadge` is used only in StyleLayerMaskRow, DepthEffectsControls and ModelsSettingsView; there is no `CloudServiceBadge`; Stabilisation and Shot Match write their own captions, such as "On-device · Vision")
- **Recommendation:** Make where a feature runs one consistent fact. (1) Every on-device ML section shows the shared On-Device badge in the same header position: Smart Masks, Depth Effects, Stabilisation, Cull, Moments, Shot Match and Voice Isolation. It replaces one-off captions such as "On-device · Vision" and "On-device · Classical Oklab + Vision", and the engine name moves into the tooltip detail. (2) Add the Cloud badge, "Cloud · OpenRouter", to the AI Generation Task header and to the Review sheet. Its tooltip: "Sends your prompt and approved reference media to OpenRouter after cost review." (3) Badge copy follows the O-18 tooltip style and the glossary (UX-001). "On-Device" and "Cloud" are the only two words; never "local", "AI" or "ML" on its own. (4) Each row of the privacy page (UX-124) links to the surfaces that carry its badge. Use the existing capsule styling.
- **Parity:** None (labels only).
- **Extends:** Plan 00 §Experience 2; Plan 96 Privacy (UX-124).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-202 — An accessibility baseline that every UI plan must meet
- **Pattern:** none (cross-cutting; supports UXP-11 and UXP-12)
- **Sources:** plan97-§6, plan97-principle13, plan97-§7 (keyboard reach for timeline and lane handles)
- **Severity:** major · **Effort:** L · **Confidence:** plan-sourced; status checked in Sources/LuttyApp (391 `accessibilityLabel` uses; Reduce Motion is read only in OptionTooltip.swift; contrast and differentiate-without-colour are read in three files)
- **Recommendation:** Adopt Plan 97 §6 as an acceptance bar that each per-tab UI plan cites, rather than running a separate pass. (1) **Labels.** Every control has a label, a value where it has one, and a hint where the action isn't obvious. Sliders, segments and toggles expose `.isSelected` and the formatted value. Icon-only controls (allowed by UX-012) always carry a label and help text. Add a static check beside `test_section_inventory.py` that flags buttons and menus without labels. (2) **Keyboard.** Every pointer action has a keyboard path: timeline trims and lane handles, Moment ends, crop handles and Unify storyboard reorder step with the arrow keys when focused. Focus rings are visible. (3) **System settings.** Reduce Motion replaces animated transitions (popovers, the rail spotlight) with fades. Increase Contrast strengthens dividers and dimmed-at-default resets. Differentiate Without Colour adds glyphs wherever colour alone carries meaning: Pick and Reject tints, amber stale dots, cut ticks and Moment brackets. (4) **Targets.** Handles and chips get hit areas of at least 24 pt, even when drawn smaller. (5) VoiceOver and motion checks go on each plan's hands-on list. The default dark look is unchanged; contrast and motion changes apply only when the user's system setting asks for them.
- **Parity:** None (presentation). Keyboard paths reuse existing undoable commands, so Automation and the CLI are unaffected.
- **Extends:** Plan 97 §6 and §7; Plan 34 §D Invariants (Accessibility); Plan 33 (RGB spoken states).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-203 — One slider behaviour everywhere
- **Pattern:** UXP-7 Reset and undo grammar / UXP-12 Gesture grammar
- **Sources:** plan97-§7 (sliders: drag, scroll, type a value, reset, undo as one step), plan34-A7 (inconsistent reset targets and readout precision)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in Plan 34 §A7 (different reset targets, whole-percent readout that can't show 4.5%) and Sources/LuttyApp (`LuttyInlineSliderRow` exists beside tab-specific slider rows)
- **Recommendation:** Specify once what every value slider does, and make the shared row (`LuttyInlineSliderRow`) the only implementation. (1) Dragging changes the value live, and the whole drag is one undo step with a named label such as "Exposure", using the existing 650 ms coalescing. (2) Scrolling over the track nudges by one step, and ⇧ nudges by ten. The arrow keys do the same when the slider is focused, and Home and End go to the ends. (3) Double-clicking the readout lets you type an exact value with units. Return commits and Escape cancels. Out-of-range input clamps, and the field says so. (4) ↺ returns to the slider's documented default, and so does double-clicking the knob. Where a Setting defines the default, the slider uses the configured value, as Plan 34 did for brushes. ↺ stays dimmed at default (O-21). (5) Readouts show enough precision to display the default exactly (Plan 34 §A7: 4.5% must not read 5%). (6) Option-drag gives fine control. A slider that can't follow a rule, such as Shot Speed's log scale, documents the exception in the component guide (UX-205).
- **Parity:** Each gesture stays one undoable edit recorded by Automation, and typed values go through the same edit path. No CLI change.
- **Extends:** Plan 97 §7; Plan 34 §B2 rule 5 and §C3 (reset arrows return to configured defaults); Plan 33 (arrow-key increments).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-204 — Progress, empty, error and stale states follow one contract
- **Pattern:** UXP-14 Learn in place (empty states teach) / UXP-6 Status contract / UXP-9 Explain the unavailable
- **Sources:** plan97-§5 (feedback and states), plan00-exp§1 (download card states), plan41-states, plan10-states, plan31-states (stale rule)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in Plan 97 (not started) and Sources/LuttyApp (each feature writes its own failed and stale copy in StabilisationControls, StyleLayerMaskRow and DepthEffectsControls)
- **Recommendation:** Write the state contract into the component guide, then apply it tab by tab. (1) **Progress.** Anything that takes over 0.5 s shows progress in place, determinate when the total is known. Anything over about 3 s can be cancelled in place and in Jobs. The label names the work and the unit: "Tracking 42 / 240 frames". (2) **Empty.** Says what belongs here and offers the next action or tutorial (UXP-14). For example, the empty Moments lane reads "Press M to mark a moment, or Find Moments". (3) **Error.** One visual form: a warning glyph, the cause in plain words and one remedy button. For example: "Could not track camera motion reliably — [Retry] [Turn Off]". An error is never a dead end. (4) **Stale.** An amber dot, "Needs update" and one action. Past edits never change silently; this is Shot Match's existing rule, applied everywhere. (5) **Destructive.** Undoable, with a notice (UX-016), rather than a confirmation dialog. Irreversible file operations are the exception. Inventory the existing states in Stabilisation, Smart Masks, Depth, Cull, Moments, Shot Match and the model store, and align their wording to this grammar.
- **Parity:** None (copy and presentation). Remedy buttons call existing commands.
- **Extends:** Plan 97 §5; Plan 00 §"Empty, failure, offline, and slow-machine states"; Plans 10, 11 and 41 States tables; Plan 31 §Control states (Stale).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-205 — A token and component guide with a drift check, and no visible change
- **Pattern:** UXP-11 Labels over glyphs (one symbol per meaning)
- **Sources:** plan97-§2 (Tokens, Components, Icons), plan97-deliverables 3 and 6
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in Plan 97 "What the code shows today" (literal font sizes and radii). Not re-counted. The part of Plan 97 that adds new visual values is excluded (visual or theme work).
- **Recommendation:** Keep the look exactly as it is, and make it maintainable. (1) **Tokens.** Name the values already in use in `LuttyTheme`: spacing steps, radii, a caption font, success, warning and error colours, control heights and animation durations. Take each value from today's most common literal, so no screen changes. (2) **Components.** One implementation per kind: button, picker, segments (icon-only and titled), slider row, disclosure, list row, tile, badge, chip, sheet, status item and mode bar. List them in DESIGN.md with when-to-use rules and the patterns that use them, such as the UX-005 mode bar, the UX-015 primary action header and the UX-200 status row. (3) **Icons.** One SF Symbol per meaning, recorded in a table. ↺ means reset-to-default only (UXP-7), and there is one brush glyph (Plan 34 §A4 found two). (4) **Check.** A script flags font sizes, colours and radii set outside the theme, with an allowlist, so drift is caught. (5) Re-capture with `Scripts/ui-capture` and compare to prove nothing changed visually.
- **Parity:** None.
- **Extends:** Plan 97 §2 and Deliverables 3 and 6; Plan 57 "Not in scope" (shared components); `Plans/ui-foundation-proposal-NEXT.md`.
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-206 — End-to-end workflow targets as the acceptance test for each UI plan
- **Pattern:** UXP-1 Disclosure ladder / UXP-2 Primary action header
- **Sources:** plan97-§3 (workflows table), plan97-verification (workflow counts)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in Plan 97 (Stage 2 never run; this review's tour captures partly replace its atlas)
- **Recommendation:** Carry Plan 97's eleven end-to-end workflows into the foundations plan as measured acceptance tests. Each belongs to the UI plan for its surface:
  - Style one photo: [34], [69]
  - Fix and trim a clip: [62], [73]
  - Cull and batch a shoot: [67], [74]
  - Folder to film: [68]
  - Find the good part of a long clip: [62], [66]
  - Add a title and watermark: [73]
  - Apply one edit to many: [74]
  - Record a talk, Tidy a meeting recording and Present live: [64]
  - Set the app up: [96], [98]

  (1) For each workflow, record a target: the fewest clicks, key presses, tab changes and waits that could work. Record today's count beside it, walked on the current build with `Scripts/ui-capture` evidence and one hands-on pass. (2) A UI plan is done when its workflows meet their target, or it explains the gap. (3) Keep the counts in a table in plan 65, and walk each workflow again after each UI plan merges. (4) When closing a gap needs a structural change, such as tab order or control placement, get the owner's agreement one change at a time (Plan 97 risk).
- **Parity:** None (measurement).
- **Extends:** Plan 97 §3 and Verification ("Workflow counts").
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

#### UX-207 — System feedback for long jobs and snaps
- **Pattern:** UXP-6 Status contract / UXP-12 Gesture grammar
- **Sources:** plan97-§7 (small system feedback from Plan 94: trackpad tick, Dock progress, background notification)
- **Severity:** polish · **Effort:** M · **Confidence:** plan-sourced; status checked in Sources/LuttyApp (no use of `NSHapticFeedbackManager`, `NSDockTile` or `UNUserNotificationCenter`)
- **Recommendation:** (1) **Dock.** While an export, batch or long analysis runs, the Dock icon shows a progress bar and a badge with the number of active Jobs. Both clear on finish or cancel. (2) **Notification.** When a job of more than about 10 s finishes or fails while Lutty is in the background, post one notification per batch: "Exported 12 files to Exports/" with Show in Finder. A failure names its cause. A toggle in Settings › Interface controls this, on by default. Ask for notification permission at the first relevant moment, not at launch. (3) **Haptics.** A light trackpad tick (`NSHapticFeedbackManager`, alignment pattern) when a crop edge, straighten angle, slider detent at the default value, or timeline handle snaps to a guide, the playhead or a cut. One tick per snap and none during free movement. All three are view-only, and none of them fires in CLI or headless runs. Plan 58 (Jobs) shares the job-state source.
- **Parity:** None (view only). The notification toggle is a preference outside edit history.
- **Extends:** Plan 97 §7; Plan 94 (macOS platform APIs).
- **Destination:** [65] `65-ux-foundations-UI-NEXT.md`

### [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md` — Shell, Navigation and Layout
*renamed from 57-sections-reset-and-layout-fixes-NEXT.md; extended.* Items: 11.

#### UX-017 — Group and label the rail
- **Pattern:** UXP-11 Labels over glyphs · UXP-1 Disclosure ladder
- **Sources:** A-shell-01 (parts 1–2; part 3 excluded)
- **Also from plans / OPEN_ISSUES:** `plan97-§4`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`WorkspaceView.swift:310-321`: one divider, tabs in a `ScrollView`, glyph-only 31×30 buttons named only in the tooltip; part 3 excluded as already implemented, `ax/00-launch.txt:143`)
- **Recommendation:** Keep the rail's position, width, icons and order, and make its grouping and names visible. (1) Add two hairline dividers, styled like the existing Settings divider, to form three unnamed groups in today's order: this file (Media, Styles, Picture, Audio, Text), make (Record, Unify, Batch, Export) and app (Settings, Help). Do not reorder. Export stays last in its group, so muscle memory, tutorial targets and UX-024's tab numbers hold. The code comment already says Record "leads the lower group" (`WorkspaceView.swift:309`, Plan 82), but no divider draws it. (2) Always show the selected tab's name as a small caption under its icon. While the pointer is anywhere over the rail, show every caption: the rail widens as an overlay above the inspector, never resizing it, and retracts when the pointer leaves, with no animation under Reduce Motion. (3) Rail tooltips follow O-18: the Title Case name first, then the tab's job and scope, for example "Batch & Workflows — Apply edits to the selected files and export them." Header-switch destinations go in the first line (UX-018). The rail still scrolls at short heights, but the groups make the scroll position readable. The edited dot on rail icons is UX-004.
- **Parity:** none (navigation only). Page identities, `lutty.rail.*`, shortcuts, palette destinations and CLI `Page` names are unchanged. Re-check the `tutorialRailTarget` spotlights against the hover-widened rail.
- **Extends:** Plan 97 §4 Structure ("tab order and grouping on the rail, with Record added"); Plan 57 §Rail (2) and §Rail icons (7); Plan 82 (Record leads the lower group).
- **Owner adaptation:** (OA-3) The divider parts are replaced by the owner's rule: no divider bar, with Settings and Help pinned to the rail bottom (UX-133). The Edit/Make grouping is carried by the labels, the hover captions and at most a spacing gap.
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-018 — Make the header switches look switchable; one sub-page idiom
- **Pattern:** UXP-11 Labels over glyphs
- **Sources:** A-shell-03
- **Severity:** major · **Effort:** S · **Confidence:** verified (the header words exist as buttons only in AX, `ax/video-media.txt:5-6`; Settings shows "Keys | UI | Edit | Models | AI" while AX says Shortcuts/Interface/Editing/Models/AI, `ax/video-settings.txt:61-65`; the underline and hover pill are small affordance chrome within existing tokens, not theme work)
- **Recommendation:** Keep the header words, their positions and their display type, and use existing chrome to make the switch read as a switch. The inactive word gets the `LuttySegments` hover/press pill; the active word gets a persistent underline in the selected-rail accent. Rail tooltips name both destinations in their first line: "Media & AI", "Batch & Workflows", "Help & Updates". Make the header word-switch the only sub-page idiom inside the inspector. Settings already uses it, so its visible labels must match their accessibility names and UX-120's glossary (Shortcuts · Interface · Editing · On-Device Models · AI Generation), never "Keys | UI | Edit". There are two documented exceptions: Record's Capture | Composite | Stream switches the stage, not the inspector, and Media's Browse | Cull is a mode (UXP-4, UX-092), not a page. The header words are keyboard-reachable buttons with the selected trait. Each gets a Go-menu item (UX-023) and a shortcut (UX-024). Do not promote AI, Workflows or Updates to rail tabs: the rail has no room, and UX-017's grouping depends on its current length. UX-120's Settings names also mean "AI" no longer stands for both generation (Media) and the model list (Settings).
- **Parity:** none (navigation only). `lutty.section.generation/automation/updates`, CLI page names and tutorial targets are unchanged. The Settings rename goes through the glossary sweep (UX-001), and the old words stay as palette synonyms.
- **Extends:** Plan 57 §Help, AI Generation and Workflows in the inspector (9, 10); Plan 56 §Settings (the section control); Plan 97 §2 Words; Plan 96 (Settings names).
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-019 — One layout vocabulary, with the status line as its home
- **Pattern:** UXP-6 Status line contract · UXP-8 Glossary and copy style
- **Sources:** A-shell-06, C-preview-09, A-shell-07
- **Severity:** major · **Effort:** M · **Confidence:** verified (the View menu lists Hide Inspector, Hide Media Selector, Cycle Media Selector Size, Reset Layout and Reset UI, `menus/main-menu-bar.txt`, `LuttyApp.swift:72-74`; the Inspector status toggle appears only on tabs without preview controls, `ax/video-unify.txt:58` and the `StatusLine` comment in `WorkspaceView.swift`; Full Screen's exit is a 30×28 icon, `ax/tray-full-screen-preview.txt`)
- **Recommendation:** Apply O-10: the region is called the **Inspector** everywhere. (1) The status line's left zone is the layout home. Timeline, Media and Inspector toggles appear on every tab, always in that order, with Reset UI beside them (UX-021). Where a region can't show, its toggle is disabled with a reason, such as "No timeline for photos" or Plan 64's "Not used while setting up Capture". (2) The tray's Expand button keeps its icon and its `lutty.stage.expandPreview` identity. It gains the tooltip "Expand Preview — hides the inspector" and a clear pressed state while active, and the labelled status toggle ("Show Inspector") confirms the hidden state. (3) The View menu holds "Hide Inspector"/"Show Inspector", "Hide Timeline"/"Show Timeline", the checkmarked Media Selector ▸ Hidden/Strip/Rows/Grid submenu, then Expand Preview and Full Screen Preview under their tray names with shortcuts. Remove Reset Layout, Cycle Media Selector Size and Hide Media Selector. The CLI keeps `view layout-reset`, documented as the layout-only form. (4) Settings › Interface › Layout shows the same three toggles and the selector size, in the same order and words. (5) In Full Screen Preview, the exit button reads "Exit Full Screen". On entry, and whenever the pointer moves, the passive label "Full Screen Preview — Esc to return" shows in the mode-bar slot for about 2.5 s (UXP-4). Old phrases stay as palette synonyms. The alternative menu wording is C-09's "Expand Preview (Hide Inspector)" (O-10).
- **Parity:** Layout stays a non-undoable preference outside Automation. CLI `view` commands and `ui action` ids are unchanged. Re-point tutorials that target the Expand button or the View menu.
- **Extends:** Plan 56 §Collapse and hide, §Overlays in the preview; Plan 57 §Status line (5, 6) and §Full screen (8); Plan 58 §1; Plan 97 §2 Words.
- **Owner adaptation:** Status-line toggles now live in the preview tray. Show Inspector joins Timeline and Media there only while the inspector is hidden (UX-132).
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-020 — Give the tray a per-surface starting state
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** A-shell-05 (the Record part is coordinated with UX-115)
- **Also from plans / OPEN_ISSUES:** `plan33-media-toggle`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (shots `video-settings`, `video-help` and `video-record`, and `ax/photo-media.txt` vs `ax/photo-looks.txt`; Record routing is already specified in Plan 64 §3A)
- **Recommendation:** Keep one tray (Plan 56) and state its job on each surface. (1) Where the timeline does not act on what the stage shows (Settings and Help), the clip lanes start hidden. The surface supplies only a *starting* lanes state; once the user uses the Timeline toggle, their choice is global and sticky. Split, Delete, Freeze and Ripple never appear with nothing on stage to act on. The transport row stays, so the current file can still play. Record follows UX-115 and Plan 64's table (Capture `.none`, its Timeline toggle disabled with "Not used while setting up Capture", Composite keeping its lanes); this item does not design Record a second time. (2) Tooltips and status toggles name each band by what it does, not by its implementation: "Timeline — cuts, speed and moments of the current file", "Media selector — choose the current file; filters apply on every tab", and on Unify "Click to add to the reel; click again to remove". (3) Preview Styles for stills follows one rule. It is a property of a still in Single preview, shown on Media and Styles and hidden elsewhere, with the tooltip "Try styles on this photo. Shown on Media and Styles." Today it appears on Media only. Revisit the rule once UX-051's tiles render the user's frame. (4) Unify keeps its selector-only tray, with the "0 in the reel" count (UX-041).
- **Parity:** Layout preference only. `view layout` must report the *effective* lanes state per surface, and the starting-state rule must never overwrite the saved global `layout.lanes`. Regression-check playback identity across tab switches.
- **Extends:** Plan 56 §The left column, §Layout preferences and its owner decision (global layout); Plan 64 §3A (`TrayTransport` per Record context); Plan 58 §1.
- **Owner adaptation:** With left/right bias (UX-134), the tray stays under the preview column.
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-022 — Collapse All as a labelled button
- **Pattern:** UXP-11 Labels over glyphs
- **Sources:** A-shell-11 (part 1)
- **Severity:** minor · **Effort:** S · **Confidence:** verified (the control is a 22×16 chevron, `ax/video-media.txt:7`; A-11's other parts are in UX-008 (reset rule) and UX-049 (Whole Image chip))
- **Recommendation:** Keep the masthead, its artwork and its order. Replace the faint 22×16 direction chevron with a text button in the same trailing slot and secondary style. It reads **Collapse All** while any section on the tab is open and **Expand All** when every section is closed; Plan 57's behaviour is unchanged. The tooltip follows O-18: "Collapse All Sections — close every section on this tab. Reset UI reopens the starting section." On Settings it acts on the sections of the current Settings page. It leaves held-open sections alone: tutorial and palette `revealed:` targets, Record Permissions while something needs allowing, and a section whose tool is in a live mode. List it in the palette and the View menu (UX-023) as "Collapse All Sections" / "Expand All Sections". With UX-014's starting sections, this button is how experts get an all-collapsed tab in one click. A word reads better than a learned direction metaphor, and the button can be found without hovering.
- **Parity:** none (view state; section state is an app preference outside edit history).
- **Extends:** Plan 57 §Sections everywhere (Collapse All control).
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-023 — Complete the menu bar: app menu, Go menu, ⌘K, Help, View mirrors, Pick/Reject/Crop/Zoom
- **Pattern:** UXP-10 Command and menu contract
- **Sources:** A-shell-10, K-language-menus-09, J-settings-help-14 (part: Settings placement), J-settings-help-08 (part: Help menu), H-record-unify-14 (part 4), F-picture-02 (part: menu items), B-media-03 (part: Pick/Reject menu)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`, `plan97-§4`
- **Severity:** major · **Effort:** M · **Confidence:** verified (`LuttyApp.swift:41-63`: "Lutty Tools" holds Settings… with no ⌘,; Help is replaced by one item at `:77-79`; the duplicate Undo pair comes from `UnifyAutomation.swift:163-166`; there are no Go, palette, Record, Unify, Pick or Reject items. The "File items disabled" and duplicate-glyph claims are excluded as capture artefacts, `LuttyApp.swift:86-91`, `LuttyUICapture.m:65,220`)
- **Recommendation:** Make the menu bar the complete index (UXP-10), using existing handlers only. (1) **Lutty menu:** About, Settings… ⌘,, then Model Licences… and the two cache items. K-09's alternative moves the caches into Settings. (2) **Dissolve "Lutty Tools".** Quick Export moves to File and names its payload, for example "Quick Export: Feed 4:5" (UXP-15). File also gains Start/Stop Recording ⌘↩, enabled by `canToggleRecording`. Record Workflow becomes **Record Steps** (O-19). Copy Debug Info moves to Help. Keep a small Tools menu after View only if Workflows still needs one. (3) **Edit:** one Undo/Redo pair titled with the next action and its target, for example "Undo Paint · Ethereal Brush" (UXP-7), then Edit History…. When a text field has focus, the same items run and name the text undo ("Undo Typing"), so text editing keeps working. Delete "Undo Edit/Redo Edit". (4) **Go:** opens with Command Palette… ⌘K, then lists all 14 destinations (11 rail tabs plus AI, Workflows and Updates) with UX-024's shortcuts, generated from the `Page` registry. (5) **Media:** Pick P, Reject X, Clear Mark U, Cull Mode ⌥C, Edit Crop C, Zoom to Fit 1, Actual Size 2, Save Frame…, Copy Frame, Enhance E, Revert Edits. Single keys appear as trailing label text, because an unmodified `keyboardShortcut` can clash with `ShortcutRouter`. (6) **View:** as in UX-019, plus Collapse All Sections. (7) **Help:** Lutty Help ⌘?, which restores macOS Help search, then Tutorials, What's New, Keyboard Shortcuts… and a mirror of Command Palette…. (8) Each disabled item carries the palette's disabled-reason string as its help tag (UXP-9).
- **Parity:** Menus call the same handlers as the buttons, the palette and `ui action`, so Automation and the CLI are unaffected and command ids stay. Named undo needs undo labels for each stack (edit, reel, composite, record). First fix the capture tool (`[NSApp.mainMenu update]` before the dump, and keep the modifier masks), so a re-capture shows real enablement.
- **Extends:** Plan 97 §4 (menu bar completeness) and §2; Plan 93 (palette; its menu presence is new); Plan 98 (Help menu and What's New); Plan 94 (macOS conventions).
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-024 — Tab shortcuts follow the rail; assign the important unassigned commands
- **Pattern:** UXP-10 Command and menu contract
- **Sources:** K-language-menus-10 (parts 2–3; scope display and the "Current binding" tooltip are in UX-123)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#5-decisions-needed-for-the-feature-plans`, `OPEN_ISSUES#post-v070-place-names-and-capture-adapter`, `plan54-risks`, `plan00-shortcuts`
- **Severity:** major · **Effort:** M · **Confidence:** verified (`LuttyCore/Shortcuts.swift:449-464`: ⌘1 Media, ⌘2 Styles, ⌘3 Picture, ⌘4 Text, ⌘0 Audio, ⌘5 Export, ⌘6 Batch, ⌘7 AI Generation, and ⌘8 and ⌘9 both Workflows, `:246-248,461-462`; Record is ⇧⌘R, Unify ⇧⌘U and Help has none; Reset Edits, Save Frame and Show History have no default)
- **Recommendation:** (1) Realign the tab numbers to the rail order (UX-017) in one labelled migration: ⌘1 Media, ⌘2 Styles, ⌘3 Picture, ⌘4 Audio, ⌘5 Text, ⌘6 Record, ⌘7 Unify, ⌘8 Batch, ⌘9 Export. Settings keeps ⌘, and Help takes ⌘? (UX-023). Header sub-pages add one consistent modifier to their parent's key, for example ⌥⌘1 for AI and ⌥⌘8 for Workflows. K's alternative gives them ⇧⌘ letters. Delete the duplicate ⌘9 "Go to Workflows (Alternate)". For one release, keep ⇧⌘R, ⇧⌘U and the old numbers as hidden aliases wherever they don't collide. (2) Leave user-remapped profiles untouched. The factory profile names its scheme version, and the release notes carry an old → new table. Update tutorials, Help text and README key references in the same change. (3) Give default keys to the high-value visible commands that have none, checked by the existing scope-aware conflict checker (`ShortcutScope.canOverlap`). Assign at least Revert Edits, Save Frame, Copy Frame, Show History, Select Shown and Clear Selection; Shot Speed and Add Text are candidates. Each new default appears in the Go and Media menus (UX-023), in the control's tooltip and in Settings › Shortcuts. With numbers that follow the rail, a user who can see the rail can work out the shortcut without memorising it.
- **Parity:** CLI `ui action` names and `ShortcutAction` identifiers are unchanged; only the factory bindings move. Bindings are preferences outside edit history. Update the tutorials that assert keys. Plan 93's "⌘K is unbound today" is stale: `.commandPalette` defaults to ⌘K (`Shortcuts.swift:526`).
- **Extends:** Plan 96 (Settings › Shortcuts); Plan 93 §Why (the stale line); Plan 97 §4.
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-133 — Rail: Settings and Help pinned to the bottom, with no divider bar
- *Owner addition. The full item is in the "Owner additions" section above.* **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-134 — Left- or right-biased layout (an Interface setting)
- *Owner addition. The full item is in the "Owner additions" section above.* **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-288 — A resizable Inspector
- **Pattern:** none
- **Sources:** OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56 (Known gaps: "An inspector width the user can drag is not implemented")
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `WorkspaceView.swift:44` (the width comes only from `LuttyTheme.inspectorWidth(windowWidth:)`) and `Plans/56-one-preview-area-and-custom-layout.md:172` (left out because it changes every panel's layout tests)
- **Recommendation:** Make the divider between the preview column and the Inspector draggable from 300 to 520 pt, the range Plan 56 proposed. It snaps with a light detent to the two widths the panels are designed and tested for, 340 and 378 pt. Double-clicking the divider returns to automatic width, which is today's behaviour. On hover the divider shows the resize cursor, with the tooltip "Drag to resize the Inspector · double-click for automatic width". (1) The width is a layout preference. It goes through `LayoutPreferences` and the single `changeLayout` writer like the other regions, and Reset UI restores it. Automation captures and `ui screenshot` ignore it and use the automatic width, so captures stay comparable. (2) Below the minimum window width, automatic sizing takes over and the stored width is kept for later. (3) Panels stay designed for 340 pt; a wider Inspector only adds slider travel and room for labels. Dense grids such as the export presets may reflow to more columns only where they already adapt. (4) No new View menu item; Reset UI is the way back.
- **Parity:** None (view/navigation only). Keep it outside edit history and Automation. `view layout` should report `inspectorWidth` (null = automatic), and a `view layout --inspector-width N|auto` option should set it through the shared `LayoutPreferences` operations.
- **Extends:** Plans/56-one-preview-area-and-custom-layout.md (Open questions, line 172); Plans/57-sections-reset-and-layout-fixes-NEXT.md; UX-019
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

#### UX-289 — Going to Settings never shows an empty page
- **Pattern:** none
- **Sources:** OPEN_ISSUES#ui-foundation-review (Slice E owner question: "Go to Settings with the inspector hidden still shows an empty Settings page … Should Go to Settings show the inspector?")
- **Severity:** minor · **Effort:** S · **Confidence:** issue-sourced; status checked in `Plans/ui-foundation-proposal-NEXT.md` (tab jumps stay tab-only by design) and OPEN_ISSUES Slice E (status-line Inspector toggle removed on AI Generation and Workflows, kept on Unify)
- **Recommendation:** Answer the owner question with "yes, for tabs that live entirely in the Inspector". Sort tabs into two kinds. **Preview tabs** (Media, Styles, Picture, Audio, Text, Export, Record, Batch, Unify, AI Generation, Workflows, Help) keep the user's hidden-Inspector choice on Go to, as the UI foundation proposal specifies. **Inspector-only tabs**, today only Settings, reveal the Inspector on arrival and put back the previous hidden state on leaving. The same rule applies to the palette's "Go to Settings" entry and the Settings menu item (⌘,). If the user then hides the Inspector while on Settings, the canvas shows one centred line instead of a blank page: "Settings is shown in the Inspector — Show Inspector (⌥⌘I)". The line is a button. The rule lives in `WorkspaceNavigationReducer`, so the app and the CLI agree.
- **Parity:** None (view/navigation only). `ui action palette` and `view page settings` report the reveal in the existing `inspector` field. Nothing is recorded.
- **Extends:** Plans/ui-foundation-proposal-NEXT.md (tab jumps); Plans/57-sections-reset-and-layout-fixes-NEXT.md; UX-019
- **Destination:** [57] `57-sections-reset-and-layout-fixes-UI-NEXT.md`

### [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md` — Split Status Trays and Info Area
*renamed from 58-…-NEXT.md; extended.* Items: 7.

#### UX-021 — Separate Reset Edits from Reset UI
- **Pattern:** UXP-7 Reset and undo grammar
- **Sources:** A-shell-09, K-language-menus-09 (part: reset naming)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#ui-foundation-review`, `plan57-item5`, `plan58-§1`
- **Severity:** major · **Effort:** S · **Confidence:** verified (both buttons sit at the far right with Reset Edits first, `WorkspaceView.swift:531-544`, unchanged by `146323e`; the View menu has both Reset Layout and Reset UI, `LuttyApp.swift:72-74`)
- **Recommendation:** Separate the two by place, verb and glyph. (1) Move **Reset UI** to the left end of the status line, beside the region toggles. This is Plan 57 item 5's original spec and UXP-6's left zone. The edit actions stay on the right: Revert Edits, Jobs, History, Undo, Redo. (2) Rename the visible "Reset Edits" to **Revert Edits**, the UXP-7 verb for discarding all of a file's edits. Keep `lutty.status.reset-edits`, `ShortcutAction.resetEdits` and the CLI's `ui action reset-edits`, with "Reset Edits" as a palette synonym. (3) Under UXP-7 the ↺ glyph means only "reset this edit to its default". Reset UI therefore drops `arrow.counterclockwise` and becomes a text-led item with a layout glyph, while Revert Edits keeps its distinct `arrow.uturn.backward.circle`. (4) Each tooltip says what it restores. Revert Edits: "Revert Edits — discard every edit on <file>. ⌘Z restores them." Reset UI's tooltip is dynamic and lists what is hidden now: "Reset UI — show every region and reopen each tab's starting section. Currently hidden: Inspector, Timeline. Edits are not affected." (C-09(3)). (5) Both confirm in the status centre (UXP-6 slot 4): "Reverted edits on <file> — ⌘Z restores them" and "Layout reset". (6) The View menu keeps only Reset UI (O-10); K-09's name "Reset Window Layout" is the alternative. Update `Workspace.resetUIDetail` to say that Reset UI reopens each tab's starting section (O-1).
- **Parity:** Reset UI stays a non-undoable preference outside Automation. Revert Edits stays one undoable edit recorded by Automation. CLI `ui action reset-ui/reset-edits` is unchanged. Move the tutorial anchors.
- **Extends:** Plan 57 §Status line (5, 6); Plan 58 §1 (this replaces its Reset Edits-first order).
- **Owner adaptation:** (OA-1) The owner keeps both resets on the right of the preview tray, so part (1), moving Reset UI to the left, is replaced. They are separated by the order Reset UI · Jobs · History · Revert Edits, by distinct glyphs, and by the read-out confirmation (UX-131). Parts (2)–(6) stand.
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-131 — Split the status bar: a preview tray that ends at the preview's edge
- *Owner addition. The full item is in the "Owner additions" section above.* **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-132 — The info area: a state tray under the inspector
- *Owner addition. The full item is in the "Owner additions" section above.* **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-208 — Jobs can pause, resume and Run Now, and show why they wait
- **Pattern:** UXP-6 Status contract / UXP-9 Explain the unavailable
- **Sources:** plan00-exp "Where it lives" (Jobs tray with pause, resume and cancel), plan00-secondary (Low Power / thermal background run)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in OPEN_ISSUES.md "On-device ML foundation" ("Not done yet: … pause and resume wiring in the Jobs tray") and Sources/LuttyCore/ML/AnalysisScheduler.swift (the pause logic exists in core; the tray has no controls)
- **Recommendation:** The scheduler already pauses background analysis for Low Power Mode, heat and memory pressure. The Jobs popover must say so and let the user act. (1) Each Jobs row shows its state with a reason: "Paused · Low Power Mode", "Paused · Mac is warm" or "Paused · playing" (Cull and Moments pause during playback). Paused rows offer Run Now and Cancel; running rows offer Pause. (2) A group of paused jobs shows one header line: "3 analyses paused — Low Power Mode [Run All Now]". (3) When nothing is running but work is waiting, the Jobs status item's note reads "Jobs · 2 paused", so a paused queue never looks finished. (4) Model downloads offer Pause and Resume; resume data is already saved on cancel. (5) Tile chips and section rows show the same paused state (UX-200).
- **Parity:** None, because job control is not an edit. `analysis status` should report the pause reason. Add `analysis pause|resume` only if the CLI parity rules require it.
- **Extends:** Plan 00 §Where it lives (Jobs tray) and §Secondary workflows (thermal run); Plan 58 §1 (Jobs status item).
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-209 — Show the running version in the status bar
- **Pattern:** UXP-6 Status contract
- **Sources:** plan97-§5 (running app version at the bottom left of the status bar, read from the bundle)
- **Severity:** polish · **Effort:** S · **Confidence:** plan-sourced; status checked in Sources/LuttyApp (the version is read only in WorkspaceDebugInfo.swift:20; `StatusLine` in WorkspaceView.swift shows none)
- **Recommendation:** Plan 97 asks for the running app version at the bottom left of the status bar, read from the app bundle so it matches the installed release. Under the two-tray contract (UX-131, UX-132), the bottom left holds the preview tray's toggles. Make the version the last, lowest-precedence item of the info area instead: a muted "v0.10.0" from `CFBundleShortVersionString`, or "dev" with the short build number on debug builds. When space is short it is the first item to go, after Identity and Scope in UXP-6's precedence. Clicking it opens About and What's New (UX-130), and its tooltip gives version, build and channel. If the owner wants it strictly bottom left, put it at the far left of the preview tray, before the toggles; that is the noted alternative. Coordinate with the owner items UX-131 and UX-132.
- **Parity:** None.
- **Extends:** Plan 97 §5; Plan 58 §1 (status tray).
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-254 — Long jobs report beyond the window: Dock progress and a finish notice
- **Pattern:** UXP-6 Status line contract
- **Sources:** plan94-catalogue-adopted-in-other-plans (Haptics, Dock progress, notifications → 97), plan99-rules (every long operation is cancellable)
- **Severity:** minor · **Effort:** S · **Confidence:** plan-sourced; status checked in `Sources/LuttyApp/` (no `dockTile` or `UNUserNotification` use)
- **Recommendation:** Extend UX-006's background-progress channel outside the window, so a user who switches away during a long export, Batch run, Unify render, analysis or Composite export still knows where things stand. (1) **Dock progress.** While any job in the Jobs popover is running, the Dock icon shows one combined progress bar and a count badge ("3"). It clears when the queue empties, and shows a red badge ("!") when a job fails. This mirrors the Jobs item and never adds new state. (2) **Finish notice.** When the app is not frontmost and a job that ran longer than about 20 s finishes or fails, post one notification. Its text uses the status-line wording: "Exported 3 files — Feed 4:5 · Beside source, in export/". Actions are **Show in Finder** and, on failure, **Show Jobs**. (3) A single Settings row, **Notify When Long Jobs Finish** (on), in Interface. (4) Per Plan 94, check that notifications work on the ad hoc build; if they don't, ship Dock progress alone. Haptics stay out of scope (exclusions).
- **Parity:** None to edits (view and system feedback only). The new preference lives in the settings registry outside edit history, with `settings get/set`. Job state already comes from the Jobs model that CLI `jobs` reads.
- **Extends:** Plan 94 › Adopted in other plans (Dock progress, notifications); Plan 97 (now LATER).
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

#### UX-285 — Jobs: pause, resume, cancel and a way back to where each job started
- **Pattern:** UXP-6 Status contract
- **Sources:** OPEN_ISSUES#on-device-ml-foundation ("Not done yet: … pause and resume wiring in the Jobs tray, saving resume data at quit"); OPEN_ISSUES#one-selection-batch-and-workflows-plan-55 (part: "A running workflow can be cancelled only from Jobs"; the in-place Cancel is in UX-286); OPEN_ISSUES#one-press-enhance (part: Enhance on Open Jobs pause and cancellation)
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `BackgroundJobs.swift:65` (a `.paused` status exists, but there is no user Pause/Resume) and `BackgroundJobsTray.swift:9,125` (only model rows link back, through `openModels`)
- **Recommendation:** Give every row in the Jobs popover one contract: **name · scope · progress · actions**, for example "Model Download — SAM 2.1 Small · 41 of 94 MB", "Workflow — Night Look · 12 selected files · 3 of 12", "Analyse on Open — 34 of 240 shown files". (1) **Pause / Resume** on resumable work: model downloads, Analyse on Open, Find Moments, Cull analysis and smart-mask tracking. A row that paused itself says why: "Paused during playback", "Paused — on battery". (2) **Cancel** on every cancellable row, with the existing cancellation paths. (3) **Show** jumps to where the job started: Settings › On-Device Models, Workflows › Last Run, Batch › Apply, Media › Moments, Export queue. This generalises today's "Open Settings › Models" link. (4) The Jobs button in the preview tray (UXP-6) adds a small paused count beside the active count, and failures keep the orange highlight. (5) Model downloads save resume data at quit and show "Resume Download" on the next launch instead of starting again.
- **Parity:** Job control, not edits: no undo and no Automation record. `ui action jobs` reports `pausedCount` alongside the active and failed counts. `models fetch` already resumes from partial files, so the CLI behaviour matches.
- **Extends:** Plans/58-status-tray-media-chrome-and-missing-samples-NEXT.md; Plans/00-ml-foundation-NEXT.md (Jobs tray, pause/resume); UX-006
- **Destination:** [58] `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md`

### [66] `66-transport-and-preview-UI-NEXT.md` — Transport and Preview
*new; takes Plan 97 Stage B and the preview UI follow-ons of 56, 60, 90, 94.* Items: 10.

#### UX-025 — Group the transport row by consequence
- **Pattern:** UXP-11 Labels over glyphs
- **Sources:** C-preview-01
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`crops/tray-menus--tray.png` shows this order with one divider, before speed; `WorkspaceTray.swift:33,81`, `PreviewOverlays.swift:144`, `TransportView.swift:14`)
- **Recommendation:** Keep the one row and its glyphs, and split it into three groups with the existing divider and group gap, ordered by consequence (O-9, O-17). (a) **Playback:** Play, the scrubber, the time ("0:04.5 / 0:10.0") and Preview Speed (UX-027). (b) **Preview, view only, icon-only allowed:** Compare (UX-029), Single | Multi, the zoom readout (UX-030), Expand Preview and Full Screen Preview, with the group gap between Expand and Full Screen (A-07). (c) **Act on file, labelled, behind a divider:** Moments, Save Frame, Enhance and AI Clean Up (UX-026). Nothing that writes or edits sits between view toggles, and Enhance is no longer 30 px from Full Screen. Compact widths degrade in this order: first drop the duration from the time, then fold Moments, Save Frame and AI Clean Up into one labelled "Actions ▾" menu. Enhance always keeps its text label, and the scrubber never shrinks below `TimelineControl.comfortableWidth`. The standalone Reset Playhead and Reset Speed icons leave the row (UX-008), which frees the space for the labels. While a mode is active (UXP-4), group (c) is disabled with the mode's reason, such as "Finish painting first — Done or Esc". Behaviour, shortcuts and the CLI do not change.
- **Parity:** Arrangement only. Enhance, Moments, Save Frame and AI Clean Up keep their undo, Automation and CLI paths. Tutorial anchors move; re-capture the tray.
- **Extends:** Plan 56 §Overlays in the preview (the controls row; this touches the owner decision "plain icons in a row", O-9); Plan 97 §4 ("whether the Enhance bar … compete"); Plan 90 §Enhance control.
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-026 — Label the file-acting transport controls; remove duplicate glyphs
- **Pattern:** UXP-11 Labels over glyphs
- **Sources:** C-preview-02 (parts 1, 2, 4; part 3's resets are in UX-008; part 2's "label until first use" is excluded per O-9)
- **Severity:** major · **Effort:** S · **Confidence:** verified (Clean Up uses `sparkles`, `PreviewOverlays.swift:170`; Enhance uses `wand.and.rays`, `EnhanceControl.swift:34`; Moments uses a sparkle-in-box; Expand `arrow.left.and.right` vs Full Screen `arrow.up.left.and.arrow.down.right`, `PreviewFullscreen.swift:10`; the Profile Grid toggle reads `v=Compare`, `ax/tray-multi-preview.txt:35`)
- **Recommendation:** (1) Give the file-acting controls permanent short text labels beside their existing glyphs (UXP-11, O-9): **Moments**, **Save Frame** (the glossary term, was Grab Frame), **Enhance** and **AI Clean Up**. AI Clean Up is the glossary name for the generative tool, distinct from Audio's Cleanup section. With text beside them, the three "magic" glyphs no longer have to tell themselves apart. (2) Expand Preview and Full Screen Preview are view controls and stay icon-only (O-9). C-02's "icon and text until first use" is a noted option, not adopted. They must still be distinct and show their state. Expand looks pressed while the inspector is hidden, and its tooltip reads "Expand Preview — hides the inspector" (O-10). Full Screen's tooltip reads "Full Screen Preview — fills the screen with the picture. Esc returns." (3) Every tooltip in the row follows O-18: a Title Case name, then what it changes and its scope or reversibility. Examples: "Save Frame — save or copy this frame as an image", and "AI Clean Up — remove or replace things with generative AI; opens in AI with the selected media". (4) Multi's Profile Grid toggle stops switching between naming the destination and naming the current state. It moves into the Multi paging cluster as a segmented **Side by Side | Profile Grid** control (UX-032). The word "Compare" is dropped there, because UX-029 reserves it for before/after.
- **Parity:** none. Labels are additive and `ui action` names are unchanged. `view layout` keeps reporting the Multi mode under its existing field.
- **Extends:** Plan 56 §Overlays in the preview (owner decision "plain icons in a row", touched by O-9); Plan 86 (Profile Grid).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-027 — One precise scrubber; Preview Speed named apart from Shot Speed
- **Pattern:** UXP-13 Preview truth · UXP-8 Glossary and copy style
- **Sources:** C-preview-03, D-timeline-12 (part: clocks and timecode)
- **Severity:** major · **Effort:** M · **Confidence:** verified (the transport's 625×25 Playhead slider sits above the ruler, with a 3 px track at `TransportView.swift:88`; the "Playback speed" tooltip and unlabelled dotted stops are at `:169`; the timeline corner clock reads "00:04.47" while the transport reads "0:04.4 / 0:10.0", `ax/complex-video-timeline-zoomed.txt`)
- **Recommendation:** (1) Use one playhead story. The timeline ruler and video lane are the precise, snapping scrubber. The transport bar becomes a progress bar with coarse click-to-seek, and it loses its thumb styling so it no longer reads as the main tool. When lanes are hidden it becomes the full scrubber again. (2) Show one clock in one format: the transport reads "0:04.5 / 0:10.0", and the duplicate corner clock on the timeline goes. When the edited and source lengths differ, the duration reads "0:10.0 edited", with "0:08.0 source" on hover. (3) Rename "Playback speed" to **Preview Speed** in its tooltip, accessibility label, Settings row and History (glossary). The tooltip follows O-18: "Preview Speed — how fast the preview plays. Never exported; Shot Speed on the timeline changes the video." While hovering or dragging, the stop under the pointer shows its rate, and at full width the control carries the caption "1× preview". Clicking "1×" returns to normal speed, replacing the standalone reset (UX-008). (4) Multi's per-cell bars are covered by UX-032, and the timeline's own zoom readout ("Fit" / "180%") by UX-090. The result is one precise tool, one clock and two speeds that can't be confused, because only Shot Speed changes the export.
- **Parity:** `scrub(to:)` semantics are unchanged; keep the old `ui action` names as aliases. Preview Speed stays view state outside edit history. Shot Speed (exported) is untouched.
- **Extends:** Plan 62 (ruler, scrubbing, snapping); Plan 42 (speed changes); Plan 56 (the transport row).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-028 — Enhance front door: explain before the first run, consistent names, an after-run summary
- **Pattern:** UXP-13 Preview truth · UXP-8 Glossary and copy style
- **Sources:** C-preview-04, I-batch-export-08 (part b), G-audio-text-02 (part: Enhance note)
- **Also from plans / OPEN_ISSUES:** `plan97-§4`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the popover lists step names only, `ax/tray-enhance-popover.txt:28-32`, `EnhanceControl.swift:154-164`; `barTitle` gives "Color" / "Level & Frame" / "Audio", `WorkspaceEnhance.swift:12-17`; the chevron is 14×28; Batch's Apply › Enhance has an empty `h=`, `ax/video-batch--expanded-p1.txt:85-90`)
- **Recommendation:** Keep one-press `E` for regulars, and apply O-5. (1) The first Enhance press for each media kind (photo, video) opens the popover instead of running; earlier Enhance history counts as having seen it. The popover leads with outcome lines generated from the same step plan as `edit enhance --dry-run`: "Colour — Auto Adjust sets exposure and white balance", "Loudness — normalise to Social −14 LUFS (follows the export preset)", and "Level & Frame — off: straightens and crops. Turn on in Settings ›". Its Enhance button runs the steps, and later presses run directly. (2) Use one set of step names in the popover, the chips, Settings › Editing › Enhance, History and Batch: **Colour**, **Level & Frame** and **Loudness** (O-6, O-12), never "Color", "Audio" or "Source Auto". (3) After a run, the status centre shows a last-action confirmation (UXP-6 slot 4): "Enhanced: Colour applied · Loudness +8.0 dB — hold Compare to see the original, ⌘Z undoes all". Compare pulses once (UX-029). (4) Widen the chevron's hit area to 30 pt. (5) Batch › Apply › Enhance shows the live plan: "Will run: Colour · Loudness. Level & Frame is off. Change in Settings ›". (6) Audio › Loudness says "Turned on by Enhance" when Enhance set normalise, and its toggle uses the Loudness step's wording, so Plan 90 and the Audio panel say the same thing.
- **Parity:** Enhance stays one undo transaction (Plan 90), recorded by Automation, and `edit enhance` is unchanged. Opening the popover is not an edit. The per-kind "seen" flag is a preference outside edit history. The outcome lines must come from the same plan as `--dry-run`, so the app and the CLI can't disagree.
- **Extends:** Plan 90 §Enhance control, §Chips and Settings › Editing › Enhance; Plan 55 §Apply commits; Export exports (Batch Apply).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-029 — A visible hold-to-Compare control
- **Pattern:** UXP-13 Preview truth
- **Sources:** C-preview-05
- **Severity:** critical · **Effort:** M · **Confidence:** verified (no compare control appears in any AX dump; compare is shortcut-only, `WorkspaceShortcuts.swift:349-350`; Plan 60:81-83 assumes a viewer bar that doesn't exist)
- **Recommendation:** Add one press-and-hold **Compare** control at the leading end of the transport's Preview group (O-17). Plan 60's viewer bar adopts this place rather than a top-trailing bar. The control shows an icon with the short label "Compare". Its tooltip follows O-18: "Compare — hold to see the original. Hold ⇧ to see it before styles only. Shortcut: hold `." It works by mouse, trackpad and keyboard. For VoiceOver and keyboard-only users, its accessibility action latches Compare on until it is pressed again. While Compare is active, the passive stage label (UXP-4) reads "Original" or "Before Styles" in the mode-bar slot. When Enhance, Auto Adjust or a style change alters the file, the control pulses once (no motion under Reduce Motion), which teaches it at the moment it is useful. In Multi it applies to the current cell only. While a crop draft is open it is disabled with the reason "Finish the crop first — Apply or Esc". Neither Compare nor its label ever renders into Save Frame or export.
- **Parity:** none (view state; not undoable, not recorded). Add an export-exclusion test: Save Frame and export while Compare is held render the edited frame. CLI `view` may report the compare state.
- **Extends:** Plan 97 §7 Viewer ("zoom, pan, compare…"); Plan 60 §Controls (viewer pill, lines 81-83), adopting O-17's placement; Plan 90 (the compare key in its walkthrough); Plan 14 (retouch hold-to-compare).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-030 — Consistent, visible canvas gestures
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** C-preview-10 (plus the hidden scroll-to-change-speed gesture found in verification)
- **Severity:** major · **Effort:** M · **Confidence:** verified (click-to-play works only on Media and is deferred by `doubleClickInterval`, `Viewer.swift:128-142`; double-click → Full Screen exists only on Media, `Workspace.swift:323-326`; pinch zooms 1–8×, `Viewer.swift:260-264`; plain vertical scroll on video changes preview speed, `Viewer.swift:270-299`; the keyboard keys 1/2/0 exist, `README.md:72`)
- **Recommendation:** Apply UXP-12 to the canvas. (1) Click precedence is the same everywhere: active mode, then text layer, then playback. Where the pointer is otherwise idle (Media, Styles outside brush mode, Audio, Text away from a layer, Export, Batch), a click toggles play at once, with no double-click delay. A centred play/pause glyph shows for under 1 s to confirm it, static under Reduce Motion. (2) Retire canvas double-click → Full Screen. It causes the click delay and exists only on Media. Full Screen keeps its button, menu item and shortcut. The alternative is to keep it, with the same delay on every tab. (3) Retire plain vertical scroll → Preview Speed. It is a hidden mode change that trackpad scrolling triggers by accident. Speed stays on the Preview Speed control and `[`/`]`. If the gesture is kept, the Preview Speed tooltip and Help must name it. ⌘-scroll and pinch stay zoom. (4) Whenever zoom isn't Fit, show a zoom readout in the transport's Preview group (O-17, replacing C-10's readout at the canvas's bottom-leading corner). It reads, for example, "240%" and offers Zoom to Fit (1) and Actual Size (2); double-clicking it fits. Its meaning and wording follow UX-060 ("Fit" vs "100% (actual pixels)"). (5) Each gesture has a visible equivalent and is taught once, in Help's preview reference (UX-127).
- **Parity:** View state only (zoom, playback, preview speed). `view layout` may optionally report zoom. Test that text double-click-to-edit and mode-owned clicks still win.
- **Extends:** Plan 97 §7 Viewer; Plan 60 (viewer controls, hover-probe rules); Plan 56 §The preview: Single and Multi.
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-031 — Preview identity: what am I looking at?
- **Pattern:** UXP-13 Preview truth · UXP-4 Mode bar (passive variant)
- **Sources:** C-preview-11, A-shell-13 (part: Export stage label)
- **Severity:** major · **Effort:** S · **Confidence:** verified (the Info overlay is `hidden: true` by default, `LayoutPreferences.swift:87-90`; the still row is mostly empty in `complex-photo-*`; the filename shows only when the selector is collapsed, `TransportView.swift:23`; the Export letterbox carries no label in `video-export`)
- **Recommendation:** Define two identity roles, and add the passive stage label. (1) The status line's idle centre is the always-on identity and scope (UX-006). The canvas covers only layouts where that line or the selector is out of sight. In Full Screen Preview, show "filename · style" for about 2 s on each file change; in Expand Preview the status line is enough. C-11's alternative, showing the Info overlay by default for new installs, reverses Plan 56, so it is left to the owner. (2) For photos, the still row's leading space always shows "filename · 4032 × 3024 · Teal & Amber" instead of going empty. (3) Whenever the stage shows something other than plain Single preview of the edited file, a passive label shows in the mode-bar slot (UXP-4). Examples: "Export preview · Feed 4:5 · 1080 × 1350 · padded", "Original" while Compare is held, "Multi · 3 files", and "Frame preview" on Unify (UX-043). Record, Unify and Multi keep their existing self-labels, and Picture's crop label is UX-059. (4) UX-006 clears the Retouch hint from the status line on tab change. (5) On Text, unselected text layers show a faint outline on hover, so they read as clickable. None of these labels renders into export or Save Frame.
- **Parity:** none (view chrome; preference defaults unchanged; never rendered into output).
- **Extends:** Plan 56 §Overlays in the preview (Info hidden by default) and §The preview; Plan 57 item 1 (anchoring); Plan 97 §5.
- **Owner adaptation:** Identity text moves to the info area's slot 1 (UX-132). The canvas keeps only the passive stage label (UXP-4).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-032 — Multi preview: entry, fitted cells, per-file edits
- **Pattern:** UXP-5 Scope and target grammar · UXP-3 What's applied
- **Sources:** C-preview-08, L-complex-state-11
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`, `plan86-preview-controls-row`
- **Severity:** major · **Effort:** L · **Confidence:** plausible (`shots/tray-three-selected.png`, `tray-multi-preview.png` and `complex-multi-preview.png`; the fallback reason appears only in the note slot, `PreviewOverlays.swift:187-195,262-268`; whether that slot hides while the selector shows is unverified)
- **Recommendation:** (1) **Entry.** With two or more files selected in Single, the transport's note slot offers "3 selected — View Together (Multi)", which calls `setPreviewArrangement(.multi)`. It can be dismissed and shows once per selection. When Multi can't take effect on video, the reason appears as text in the same slot, not in a dimmed icon's tooltip. (2) **Cells.** Top-align the cells on a shared grid whose rows follow the dominant aspect, so landscape clips stack two high. Use the Profile Grid ratios as the default fit for mixed aspects, and centre each picture. Attach a caption bar under each image with the filename and its UXP-3 Edits string, for example "Sony… · Crop 1:1 · Watermark · Pick". (3) **Current file.** The current cell's caption reads "Current — the timeline and inspector edit this file", and the tray carries the same caption in Multi. The timecode tooltip says "Times are for <current file>; Play plays the page." (4) **Driving.** Clicking a cell or its caption makes that file current, with a hover outline. Per-cell bars become progress-only (C-08); L-11's alternative keeps per-cell scrubbing. The solo speaker grows to a 30×28 target and shows "Solo" when active. (5) **Controls.** Profile Grid leaves the transport for the Multi paging cluster as **Side by Side | Profile Grid**, shown only in Multi. "4 per page" is set from the paging control's menu as well as from Settings. Crop, brush and text still force Single, and the mode bar announces it.
- **Parity:** View-only. Keep the CLI `view layout` fields (`multiColumns`, per page) truthful, and keep Plan 56's bounded-renderer performance guard.
- **Extends:** Plan 56 §The preview: Single and Multi (line 98: Multi on Batch shows what Apply and Export will act on); Plan 86 (Profile Grid).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-033 — Moments and Save Frame menus speak plainly
- **Pattern:** UXP-9 Explain the unavailable · UXP-10 Command and menu contract
- **Sources:** C-preview-12
- **Also from plans / OPEN_ISSUES:** `plan86-reel-cover-selection`
- **Severity:** minor · **Effort:** S · **Confidence:** verified (`menus/tray-menus--moments.txt` has three of six items disabled; `menus/tray-menus--grab-frame.txt`; Play Moments Only and Keep Only Moments already share a group below a divider, so the ask is to separate Keep from Play; C-12's rename "Set as Cover Frame" is excluded per O-7)
- **Recommendation:** The Moments menu runs in this order: Find Moments (scoped per UXP-5 when files are selected, for example "Find Moments in 3 Selected Videos") and Add Moment at Playhead  M; a divider; Play Moments Only; a divider; then Keep Only Moments, which is destructive, alone in its group with Clear Suggested Moments (glossary). Disabled items keep their place and carry the reason in the label (UXP-9): "Play Moments Only (no moments yet)", "Keep Only Moments (no moments yet)". The parent tooltip explains the empty state: "Moments — find the lively parts of this clip. Press M during playback, or Find Moments to analyse sound and motion." Keep Only Moments' tooltip states the consequence: "Removes everything outside the moments. ⌘Z restores it." Every item shows its shortcut (UXP-10). The **Save Frame** menu (was Grab Frame) holds Save Frame…, Copy Frame, a divider, then Set as Reel Cover. Its tooltip reads "Use this frame as the reel cover, the opening still, when this clip is in a Unify reel." O-7 keeps the name "Reel Cover", which overrides C-12's "Set as Cover Frame". UX-088 removes the duplicate item from the timeline ⋯ menu (D-09).
- **Parity:** Menu text and order only. Automation must never record the explanatory no-op. The scoped Find Moments uses the existing `media moments` path.
- **Extends:** Plan 54 §Controls; Plan 97 §4 (menus).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

#### UX-252 — Show Viewer On… a second display
- **Pattern:** UXP-13 Preview truth
- **Sources:** plan94-the-viewer-on-a-second-screen
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in `Sources/LuttyApp/` (no "Show Viewer On"; the reusable `OutputWindow.swift` exists for Stream)
- **Recommendation:** Add Plan 94's second-screen viewer as a view command, built on Stream's full-screen output window. (1) **View › Show Viewer On ›** lists connected displays by name, including an AirPlay television when macOS presents it as a display, with a checkmark on the active one (UXP-10) and **Main Window Only** to stop. It is also a palette entry and an item in the transport's Preview (view) group menu (O-17). (2) The chosen display shows the graded picture full-screen, at Zoom to Fit, with no chrome. The main window keeps every control, and its own viewer stays live. (3) The status line's idle identity adds "· Viewer on LG TV", and unplugging the display returns to Main Window Only with a status confirmation. (4) Compare, Multi and overlays follow the main viewer's state. Safe-zone guides and the crop editor stay on the main screen only, so the TV shows what will export. (5) Disabled with a reason when only one display is connected: "Connect a display or AirPlay to a TV first" (UXP-9).
- **Parity:** None (view/navigation only). Not undoable or recorded. A `ui action viewer-display --value <name|off>` and its `view layout` field are optional, for testing.
- **Extends:** Plan 94 › The viewer on a second screen; Stage 8; Plan 83 (OutputWindow).
- **Destination:** [66] `66-transport-and-preview-UI-NEXT.md`

### [67] `67-media-library-and-culling-UI-NEXT.md` — Media Library, Selection and Culling
*new; takes the UI slices of 51, 53, 54, 56.* Items: 13.

#### UX-034 — Media opens on import and the catalogue
- **Pattern:** UXP-1 Disclosure ladder · UXP-2 Primary action header
- **Sources:** B-media-01
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the section order is at `MediaPanel.swift:64-110`; Open Folder and Add Media Files have no `showsTitle`; Full Screen and Quick Export share their row, `:87-92`; `media.folder` renders last, `:215`; the File-menu disabling in the capture is a load-time artefact)
- **Recommendation:** (1) Give Media a primary action header (UXP-2): two titled buttons, **Open Folder…** and **Add Files…** (`LuttyIconButton … showsTitle: true`), pinned directly under the Browse | Cull switch, above the sections. For the primary verb only, this overrides Plan 57's rule that action rows go inside a first section. Recent Folders, Import from Photos, Include Subfolders and Check Missing Media stay in Library. Remove Full Screen and Quick Export from the row: both already live in the transport and the File menu. (2) Move the `media.folder` catalogue directly after Search & Filter, before Selection, Info, Moments and Examples. When a user folder is open, the catalogue is Media's starting section, chosen by state (UXP-1), with the folder name and count in its collapsed header. (3) With no user folder open, that slot shows an empty state: "No folder open — Open Folder… or drag files here. Examples are below." (4) The Examples header reads "6 bundled examples". Offer Examples in Unify and Search defaults to off once a user folder has been opened, but stays on for first-run tutorials. At first launch, Search & Filter starts collapsed.
- **Parity:** none (layout and defaults; the Examples default is a preference). Re-point the tutorial targets for the Library buttons.
- **Extends:** Plan 57 §Sections everywhere (superseded here for the primary verb only); Plan 58 §1; Plan 55 §Layout rule.
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-035 — Distinct channels for current, selected, picked and edited
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** B-media-04, L-complex-state-12
- **Also from plans / OPEN_ISSUES:** `plan97-§7`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (in `crops/tray-three-selected--tray.png` the current file looks the same as the other two selected; `currentTag` is drawn only in Grid cells, `MediaSelector.swift:716`; `MediaSelector.swift` has no `isEdited`; Cull's "Select 2 Picks for Batch" shrinks the selection without explanation)
- **Recommendation:** Give each state one visual channel on every tile surface: Strip, Rows, Grid, the inspector's `MediaTile`, Batch and Unify (UXP-5). **Current** gets the Grid's existing "Current" caption tag plus its outline, now in Strip and Rows too. **Selected** gets ✓ plus a count. **Picked / Rejected** get the flag / ×. **Edited** gets the existing `isEdited` dot, now on tray tiles as well, read by VoiceOver as "Edited". Drop the second outline so each state has exactly one cue, and give the inspector's `MediaTile` the same encoding. No state relies on colour alone. Every collapsed Selection header shows its count ("3 of 6 shown") on Media and Batch; the live scope readout lives in the status line (UX-006/UX-007). Labels at the point of use state Plan 55's rule, drawing on `selectedTargets`: "Apply to 3 selected files" vs "Apply to current file only (not in selection)". Context menus say **Add to Selection** / **Remove from Selection**. In Cull, when the selection differs from the picks, say so inline: "3 selected (2 Picks + current file) — Select 2 Picks replaces the selection." Batch › Selection lists the selected files as compact rows, each with its Edits string (UXP-3). With nothing selected, its empty state offers **Select Current File** and **Select 2 Picks** rather than only disabling Apply.
- **Parity:** Presentation only. Selection stays outside undo and Automation, `LibrarySelection` is unchanged and the existing VoiceOver values are kept. The one-click select buttons call existing commands.
- **Extends:** Plan 55 §One selection; Plan 51 (batch culling); Plan 97 §6 (Differentiate Without Colour).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-036 — One filter, one Clear, visible on every tab
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** B-media-05
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`, `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`, `OPEN_ISSUES#playback-storyboard-and-controls`, `plan97-§2-layout`
- **Severity:** major · **Effort:** M · **Confidence:** verified (the tray popover offers only Search, kind, Mark, Sort and Group, `MediaSelector.swift:1005-1021`; the metadata Clear clears less, `MediaCatalogSection.swift:1062-1065`; the header says "Reset Search & Filter" and the tray says "Clear Filters")
- **Recommendation:** (1) Make the tray's filter popover the complete filter on every tab. Add a collapsed **More filters** group holding `MediaFilterControls` (orientation, length, flag, moments, and has audio, HDR or location). The group expands by itself when any of these filters is active. The inspector's Search & Filter mirrors the same controls in the same order. (2) Use one clear with one name and one scope: **Clear Filters** everywhere, always calling `clearAllMediaFilters`, which clears search, kind, mark and metadata and sets the Cull filter back to All. Delete the metadata-only Clear, and rename "Reset Search & Filter" to Clear Filters. (3) When any filter is active, Strip and Rows show the selector's compact filter chip, Plan 55's "Filtered · Clear", as "Filtered · 12 of 240 shown · Clear Filters", and the status line's idle scope says "Filtered" (UXP-5). (4) Title the popover "Filter Media  ⌘F". Give each picker that is not at "Any" or "All" the selected option surface, so active filters show at a glance. A filter that hides files on another tab can then always be seen and cleared from that tab. That removes the "files disappeared" failure, where a Media-only control silently narrowed Styles, Batch and Export.
- **Parity:** none (filters are view state and Automation doesn't record them). CLI `media filter` and `media list` already expose these fields.
- **Extends:** Plan 55 §One library filter (line 32, the tray chip); Plans 53 and 54 (inspector-only fields).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-037 — A selector that scales
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** B-media-06 (part 3's grab-pill visual excluded)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#8-editor-workflow-and-layout-requested-during-the-v030-cycle`
- **Severity:** major · **Effort:** M · **Confidence:** verified (Strip shows about 6 tiles, and its chevrons change the current file, `MediaSelector.swift:191`; Rows tiles are about 50 pt; Strip and Rows deliberately don't stack in Cull, `:63-66`; how Rows renders may be an artefact of the capture width)
- **Recommendation:** (1) When a folder with more than about 40 files is shown in Strip, offer once, inline in the selector: "240 files — Grid shows more at once [Switch to Grid]". Never switch automatically. (2) For Rows, either retire it and keep Strip and Grid (recommended: fewer sizes, Plan 97 principle 12) or fix it, with a minimum tile width of about 110 pt and the name below the image as in Strip. This is an owner choice, because Plans 55 and 58 keep three sizes. (3) The existing 7 pt drag edge at the top keeps its hit area, shows the resize cursor on hover, and switches between half and full height on double-click. (4) End the silent difference in stacking. Render burst stacks in Strip and Rows with the existing `MediaStackTile` count pill, which also removes the code's reason for unstacking ("so collapsed burst members don't vanish without stack UI"). Alternatively, state "5 stacks shown flat · Grid stacks bursts" in the chip. (5) Add a scroll-position cue and a **Reveal Current** action: clicking the Current tag or the selection count scrolls to the current file. The ‹ › chevrons keep changing the current file, with the tooltips "Previous File" and "Next File".
- **Parity:** Selector size is a layout preference with CLI parity (`view selector`). If Rows is retired, map a saved `rows` to `strip` on load, keep `rows` as a CLI alias for one release, and drop it from the View menu's submenu (UX-019).
- **Extends:** Plan 56 §The selector; Plan 58; Plan 51 (Grid stacks).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-038 — AI Generation: a visible destination and result
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** B-media-09
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#8-editor-workflow-and-layout-requested-during-the-v030-cycle`
- **Severity:** major · **Effort:** S · **Confidence:** plausible (Media | AI shows six collapsed sections; its header target is 38 pt vs 80 pt for Media; `LuttyDisclosure("Jobs", …)`, `GenerationPanel.swift:437`; destination copy exists only on the outputs view, `GenerationOutputs.swift:36`)
- **Recommendation:** (1) Entering AI opens its starting section (UXP-1): Task and Prompt expand, while Image Model, Review, Account and Generation Jobs stay collapsed with summaries. (2) Account and cost status lead the Task header's detail, for example "OpenRouter: not connected — Connect" or "Budget $4.20 left". A blocking state links to Account (UXP-2, UXP-9). (3) Say where results go, before and after a run. Review states "Saves to this job's folder and shows in Media", with the exact copy matched to where `GenerationWorkspace` really saves. A finished job offers **Show in Media**. (4) Rename the section "Jobs" to **Generation Jobs**, so it no longer clashes with the status line's Jobs. (5) Give the header word "AI" a hit target as wide as "Media"; UX-018 covers the switch's affordance. The transport's AI Clean Up (UX-026) opens this sub-page with the selected media, and its tooltip says so. A paid, account-gated feature then states its cost, its account state and where its output lands before the first click spends anything.
- **Parity:** none. Generation, cost review, undo and the CLI are unchanged. Check the copy against `GenerationPanel` behaviour.
- **Extends:** Plan 57 §Help, AI Generation and Workflows in the inspector (9, 10).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-039 — One canonical thumbnail menu
- **Pattern:** UXP-10 Command and menu contract
- **Sources:** B-media-10 (parts 1–3; the edited badge is in UX-035), K-language-menus-07 (parts 1–2; part 3 overlaps UX-088 and part 4 concerns the Record part menu)
- **Also from plans / OPEN_ISSUES:** `plan97-§4`
- **Severity:** major · **Effort:** M · **Confidence:** verified (the tray, catalogue and Cull menus differ, `menus/tray-menus--lavender-rec-709.txt` vs `menus/video-media--expanded-p2--lavender-rec-709.txt`; double-click jumps to Picture, `MediaPanel.swift:503`; Open in Composite is absent for RAW; macOS menus can't show a subtitle on disabled items)
- **Recommendation:** Generate one thumbnail menu for the tray, catalogue, Grid and Cull from the same action list as the visible controls (UXP-10), in a stable order. **Preview:** Show in Preview, Open in Picture, Quick Look Original, Open in Composite. **Selection:** Add to Selection / Remove from Selection. **Mark:** Pick  P, Reject  X, Clear Mark  U; in Cull, Pick Best and Reject Others are always present. **Edits:** Copy Edits, Paste Edits, Paste Special…, Same as Previous, Use as Match Reference, Match…. **Make:** Make Reel from Selection. Items that don't apply stay in place, disabled with the reason in the label (UXP-9): "Paste Edits (nothing copied)", "Make Reel (select 2 or more files)", "Open in Composite (not for RAW)", "Show in Preview (already shown)". Keep double-click → Picture, and add a matching menu item and tooltip. Add visible **Copy Edits / Paste Edits** buttons to Media › Selection, so the most-used menu-only actions have a visible home. Burst and version stacks get distinct pills: "⧉ 5 · ★ Best" vs "Versions 2". The same one-list rule applies to the Record part menu, generated from the inspector's option lists (K-07 part 4), and to the timeline menu (UX-088).
- **Parity:** Items invoke existing undoable actions. Keep the `editPasteTargets(clicked:)` semantics and every command id. Marks stay outside Automation by design (Plan 51).
- **Extends:** Plan 97 §4 (context menus with the same order of items); Plan 55 (Make Reel); Plans 53 and 51 (items added independently); Plan 89 (Record part menu).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-040 — Info and Moments sections earn their place
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** B-media-11
- **Severity:** minor · **Effort:** S · **Confidence:** plausible (Info leads with File Created; Moments repeats Find Moments and "press M"; Find in Folder acts on "the selected videos, or all visible videos")
- **Recommendation:** (1) Media › Moments becomes mainly the clip's results list (poster, time, reasons, and Keep / Dismiss per Plan 54), headed by one **Find Moments** button for the current clip. "Find in Folder" moves into that button's menu as explicitly scoped items: "Find Moments in 3 Selected Videos" and "Find Moments in 6 Shown Videos" (UXP-5). An item with a zero count is disabled with its reason. "Clear Suggested Moments" uses the glossary name. For a still, the section shrinks to one line, "Moments apply to video clips" (UXP-9's rule of replacing a group that has nothing to act on). (2) Info leads with what identifies the shot: Filename, Folder, Capture date (with offset and place), Camera and Dimensions. File Created and the technical rows follow, consistent with UX-095's Info order. (3) Both sections sit below the catalogue (UX-034), so they don't push the user's files further down. The transport's Moments menu stays the quick route (UX-033). The inspector section becomes the place to review and keep moments, instead of repeating the same Find button.
- **Parity:** Moments Keep / Dismiss is already undoable (timeline scope) and recorded. CLI `media moments` is unchanged.
- **Extends:** Plan 54 §Where it lives and §Media surfaces; Plan 53 (Captured first in Info).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-092 — A labelled Browse | Cull, where Cull replaces the filter
- **Pattern:** UXP-11 Labels over glyphs / UXP-4 Mode bar
- **Sources:** B-media-02
- **Also from plans / OPEN_ISSUES:** `plan58-§2`
- **Severity:** critical · **Effort:** S · **Confidence:** verified (`CullInspectorControls.swift:10-20` uses the symbol-only `LuttySegments` initialiser, which forces `showsTitle = false`, `EditorControls.swift:333`; the titled variant exists, `:363-372`; Cull pills filter on top of the Mark-filtered `visibleMedia`; the Cull row is labelled "Grouping", `:35`)
- **Recommendation:** (1) **Text labels** (O-15): titled **Browse** / **Cull** segments with the existing icons (342 pt fits). This supersedes Plan 58 §2's icon-only switch on learnability grounds. (2) **Cull is a visible state.** Entering Cull expands the Cull section once (UXP-1 Level 1). The status line's idle identity reads "Cull · 12 of 240 reviewed" (UXP-6). Cull is not a pointer-owning mode, so it gets no mode bar. (3) **One mark filter at a time.** In Cull, the Search & Filter Mark picker is hidden, leaving one disabled line: "Marks are filtered by the Cull pills above". The single underlying value is kept. (4) **Renames that end the "Group" collision:** the inspector's `Group` becomes **Group by**; the Cull `Grouping` row becomes **Burst Grouping**; the **Group Bursts** toggle stays. (5) **Explain an empty result.** When the combined filters give zero tiles, replace "No matching items." (`MediaFilterEmptyStatus`) with the active set and one action: "0 shown · Cull: Picks · Mark: Reject — Clear Filters". Clear Filters always clears everything, via `clearAllMediaFilters` (UXP-5).
- **Parity:** Filters are view state, with no undo or Automation impact. The CLI keeps `media cull list --filter` and `media list --mark`. The section inventory, `ui action cull-mode` and the tutorial `cull:enter` target must still resolve.
- **Extends:** Plan 51 §Exact controls (Browse / Cull mode switch row, "Grouping sensitivity", "Cull filter pills") and the §Media inspector mockup. Reverses Plan 58 §2 (O-15).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-093 — Visible Pick and Reject controls
- **Pattern:** UXP-12 Gesture grammar / UXP-10 Command and menu contract
- **Sources:** B-media-03
- **Severity:** critical · **Effort:** S · **Confidence:** verified (`CullInspectorControls.swift:152-191` has no per-file mark buttons; `MediaMarkMenu`, `WorkflowActions.swift:156-170`, shows no keys; `shots/video-media-cull.png` has no Pick or Reject button)
- **Recommendation:** Every gesture gets a visible equivalent (UXP-12). (1) In Cull, a three-button row sits at the top of the Cull section, using glossary words with the keys in the labels: **Reject (X) · Clear Mark (U) · Pick (P)**. The current mark shows as selected. The buttons call the same `markCurrent`/`markMedia` path, so they are undoable and respect Auto-Advance. Until `libraryMarksLoaded`, they are disabled with the reason "Loading marks…". (2) When the Cull section is collapsed or the inspector is hidden, the same three appear as chips in the Cull HUD beside the score. The HUD's existing mark chip and Compare Best button are the precedent. (3) **Menus show keys** (UXP-10): thumbnail context-menu items read `Pick  P`, `Reject  X`, `Clear Mark  U` in both Browse and Cull, and "Unmarked" becomes **Clear Mark**. P, X and U are unmodified keys routed by `ShortcutRouter`, so show them as label text rather than as an NSMenu key equivalent that could clash with routing. (4) In Browse, marking stays in the context menu and keys. Menu-bar Pick and Reject items are UX-023.
- **Parity:** It uses the existing undoable transaction (`WorkspaceMarks.applyMarkChanges`). Marks stay excluded from Automation by design (Plan 51), and CLI `media mark` is unchanged.
- **Extends:** Plan 51 §Exact controls (Mark Pick / Reject / Unmark row: HUD, menus, keyboard) and the §Viewer HUD mockup (`[🚩 Pick]` chip).
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-094 — Explain Cull scores, and preview bulk actions
- **Pattern:** UXP-9 Explain the unavailable
- **Sources:** B-media-07
- **Also from plans / OPEN_ISSUES:** `plan51-empty-states`
- **Severity:** major · **Effort:** M · **Confidence:** verified (the reject menu is `.disabled(!flagged)` with no reason, `CullInspectorControls.swift:168-191`; `CullGroupMenu` omits rather than disables Pick Best/Reject Others, `WorkflowActions.swift:181`; CLI `--dry-run` exists, `CullCommands.swift:254,306`). Auto-Pick's zero-groups caption already exists (`:161-164`) and is excluded.
- **Recommendation:** (1) **Explain the Score where it's shown.** The HUD chip tooltip and a Cull caption read: "Score 0–10: sharpness, exposure, faces and look. Higher is better; ★ is best in its burst." For the current file, list its signals as text under the Cull status ("Sharp · Well exposed · No faces"), from `CullAnalysis`. (2) **Scores on tiles in Cull:** small, bottom-left on Grid and inspector tiles; ★ plus an issue dot in Strip. Files not yet analysed show "…" while analysis runs, instead of nothing. (3) **Bulk actions state their count before they run:** `Auto-Pick Best in Groups (1 pick · 2 rejects)`, `Reject Blurry & Utility (3)`. The counts come from the same dry-run path the CLI uses. At zero, a caption says why ("No blurry or utility shots found", "Analysis still running", or the macOS 14 heuristic fallback when it applies), instead of an unexplained grey. After a run, the status shows "Rejected 3 blurry shots — ⌘Z restores them" (UXP-7). (4) **Hide-or-disable rule:** in Cull, Pick Best in Group and Reject Others in Group always appear in tile menus, disabled for ungrouped files with "Not in a burst group".
- **Parity:** Displayed counts must equal what the undoable transaction then does. Reuse `media cull auto-pick --dry-run` and `reject-flagged --dry-run` so the UI and CLI cannot diverge. No Automation change.
- **Extends:** Plan 51 §Composite Cull Score and Issue Thresholds, §Exact controls (Auto-Pick, Reject Flagged, Viewer Cull HUD) and §Empty, failure, slow-machine states.
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-095 — Sort and group defaults that surface the shoot; honest kind filters
- **Pattern:** UXP-1 Disclosure ladder / UXP-9 Explain the unavailable
- **Sources:** B-media-08
- **Also from plans / OPEN_ISSUES:** `plan54-media-surfaces`
- **Severity:** major · **Effort:** M · **Confidence:** verified (the defaults `MediaSort.name` and `MediaGroup.none` are at `Workspace.swift:391-392`; the Length tooltip admits "Stills… don't match"; the catalogue fails closed). "File Created first in Info" is plausible: the examples lack capture dates.
- **Recommendation:** (1) **Capture date first** (O-16, reversing Plan 53's Sort = Name). For a newly opened folder with capture dates, default to **Sort: Captured** and **Group by: Day**, falling back to Name / None. Explicit choices are remembered per folder. The Sort menu shows direction with a ✓ and a **Newest First** toggle, and its button reads "Captured ↑". (2) **Mark analysis dependencies.** Sorts and filters that need analysis (Score (was Interest), Moments, Flag = Accidental) read "(needs analysis)" until results exist (UXP-9). (3) **Make exclusion explicit.** When the library contains stills, Length, Moments and Has Audio get the caption "Videos only — stills hidden while set", and the count reads "12 of 240 shown" everywhere (UXP-5). While the catalogue is still reading, keep unknown files visible in an **Info Pending** group. If fail-closed must stay, show progress instead: "Reading capture info 40% — matches appear as it finishes". (4) **Info leads with what matters.** Capture date (with offset and place) comes first, then file name and folder, camera and dimensions. "File Created" is demoted, matching Plan 53's Info spec. For stills, the Moments analysis buttons are replaced by one line, "Moments apply to video clips" (UXP-9).
- **Parity:** CLI `media list --sort` defaults must not change silently: document that the new default is UI-only. Sort and Group are view preferences, outside edit history and Automation. The Info Pending group touches the catalogue engine and is the M-risk piece.
- **Extends:** Plan 53 §Controls (Sort default Name, Group default None, filter chips, Info row) and §Grouping rules (trailing "Undated" group); Plan 54 (Interest and Moments sorts); Plan 51's deferred Quality/Group sorts would join this menu. Info overlaps UX-040.
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-210 — Finish Cull's review tools: synced Compare Best, Score and Burst sorts, and Examples that follow Cull
- **Pattern:** UXP-12 Gesture grammar / UXP-5 Scope and target grammar
- **Sources:** plan51-deferred-1 (`Quality` and `Group` sort options), plan51-deferred-2 (synchronised zoom and pan in Compare Best), plan51-deferred-4 (the Examples grid bypasses Cull stacks and filtering)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in OPEN_ISSUES.md (Workstream C, "Deferred / out of scope for milestone 2") and MediaPanel.swift:37 and :178 (the sort cases; Examples come from `visibleExamples`)
- **Recommendation:** (1) **Compare Best (⌥Space).** Zoom and pan act on both panes together, as Plan 51's workflow promised, with one shared zoom readout. Z or a double-click zooms to 100% at the pointer in both panes. Holding ⌥ while dragging pans one side alone, to correct misalignment. (2) **Sorts.** Add the two deferred sort keys under glossary names. **Score** replaces "Quality", consistent with UX-095. **Burst** sorts best-first within each stack; it replaces "Group", which UX-092 retires because it clashes with Group by. Both read "(needs analysis)" until results exist (UXP-9). (3) **Examples.** The Examples grid on Media follows the same Cull stacks, pills and mark filter as the main grid. If it can't, it hides while Cull is on and shows one caption: "Examples aren't grouped in Cull". There is no third behaviour.
- **Parity:** Sort keys are view state outside undo. Add `media list --sort score|burst`, keeping `interest` as an alias of `score`. Compare is view only.
- **Extends:** Plan 51 §Secondary workflows (Compare Best) and Status (deferred follow-ups); Plan 53 §Controls (Sort); UX-095.
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

#### UX-282 — Cull: Compare Best that zooms together, Score and Stacks in the menus, Examples that obey Cull
- **Pattern:** UXP-12 Gesture grammar (with UXP-5 Scope and target grammar)
- **Sources:** OPEN_ISSUES#workstream-c-batch-culling-clip-organisation-moments-and-speed (Deferred for milestone 2: 1 `Quality` and `Group` options in `MediaSort`; 2 synchronised zoom/pan in `CompareBestView`; 4 the Examples grid bypasses Cull stacks and filtering)
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `CullOverlayView.swift:256–267` (two panes with no shared zoom), `LuttyCore/MediaGrouping.swift:6` (Sort has no quality or group case) and `MediaPanel.swift:178` (Examples now apply the mark filter; Cull stack bypass not re-verified)
- **Recommendation:** (1) **Compare Best moves together.** Both panes share one zoom and pan. Pinch, scroll-zoom, `1`/`2`/`0` and dragging act on both, and the Eye Loupe (`F`) centres both on the primary face. A small **Linked** toggle in the pane header (on by default) lets experts compare different regions. This is what Plan 51's spec already promises ("at synchronized zoom/pan"). (2) **Menus.** Sort gains **Score** (the Cull composite score, highest first). Until analysis exists it reads "Score (needs analysis)", per UX-095. Group gains **Stacks** (burst groups, matching the collapsible stack tiles). Plan 51 called these Quality and Group; display them with the glossary words (Score, not Quality or Interest) and keep the CLI's `--sort quality|group`. (3) **Examples follow Cull.** In Cull mode the Examples section uses the same stacks and filters as the catalogue. When the filter hides examples, its header says "3 hidden by the Cull filter".
- **Parity:** None (view/navigation only) for zoom linking. Sort and group are per-folder view preferences outside history. `media list --sort` should accept `score` as an alias next to `interest`, and `media cull list --sort quality|group` stays as it is.
- **Extends:** Plans/51-batch-culling-NEXT.md (line 33 synchronised zoom/pan; line 184 Quality and Group); UX-092, UX-094, UX-095
- **Destination:** [67] `67-media-library-and-culling-UI-NEXT.md`

### [34] `34-brush-layers-adjustments-UI-NEXT.md` — Styles Tab: Brush, Layers, Masks and Adjustments
*renamed from 34-brush-layers-adjustments-ui-overhaul-NEXT.md; extended; takes UI slices of 10, 31, 33.* Items: 15.

#### UX-047 — Styles opens on the Style Library; order by task
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** E-styles-01
- **Also from plans / OPEN_ISSUES:** `plan33-styles-order`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (order Layers → Adjustments → Library → Source at `StylesPanel.swift:40,101,183,295`; all sections closed via `LuttySectionRegistry.swift:79`; teaching line buried at `StyleLayerControls.swift:65`). E-01's per-file "open Library only while unedited" variant is excluded.
- **Recommendation:** Reorder Styles by task frequency (UXP-1), keeping the ids `styles.layers/controls/library/source` stable: (1) Style Library, (2) Adjustments, (3) Style Layers, with the conditional Layer and Mask sections directly beneath it, (4) Source, (5) Recipes (split out in UX-050). Style Library is the tab's starting section. It is open on the first visit and after Reset UI (O-1); after that, the user's own open/closed choices win. Level 0 is then the grid with Original ticked, above collapsed headers whose summaries say what is applied (UXP-3, for example Style Layers "1 layer · Warm 100%"). Move the teaching line from inside Style Layers to directly above the grid, corrected to "Click a style to use it on its own. Double-click to add it as a layer." Style Layers gets a real empty state instead: "No layers yet. Double-click a style, or use Add to brush a change onto part of the picture." The only exception to frequency order is a mis-decoded source: Source's problem badge and its line at the top of the tab (UX-050). This reverses Plan 34 §B1's "Style Layers first" for the common no-layers state. It also reverses the Plan 34 invariant that no section sets `defaultExpanded: true`: replace the global `defaultExpanded = false` with a per-tab starting-section entry, and have `Scripts/test_section_inventory.py` check exactly one per tab.
- **Parity:** None (view order and disclosure only). Re-check the tutorial `revealed:` targets on Layers, Adjustments and Library, and the palette's open-and-highlight paths.
- **Extends:** Plan 34 §B1 (mental-model table), §B4 wireframe 1a and §D Invariants (no `defaultExpanded: true`). Plan 97 §4 Structure. Plan 57 (all-collapsed default, reversed for the first visit by O-1).
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-048 — Make tile behaviour visible (replace, stack, brush, strength)
- **Pattern:** UXP-12 Gesture grammar / UXP-13 Preview truth
- **Sources:** E-styles-04
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the gesture model exists only in the tooltip at `StyleTile.swift:131-137`; the VoiceOver-only actions are at `:108`; there is no "Replaced … Undo" notice in code)
- **Recommendation:** Keep the gestures and give each one a visible equivalent (UXP-12). (1) The two-sentence hint stays permanently above the grid (UX-047). (2) On hover, a small verb bar runs along the tile's bottom edge in the existing badge style. On an unapplied tile it reads "Click: use alone · Double-click: add as layer"; on an applied tile, "Scroll: strength 60%". (3) On the selected or in-use tile, the bar carries two titled buttons, **Add as Layer** and **Brush In**. They mirror the VoiceOver actions and the right-click menu. (4) A single click that replaces a stack of two or more layers applies at once and shows the shared transient notice "Replaced 3 layers — Undo" (UXP-7, UX-016), never a confirmation. (5) The ⌥-click apply-to-selection modifier is documented in the tooltip and gets a menu twin in the tile's context menu, "Apply to Selected files (n)". (6) The tile tooltip follows O-18: the style name in Title Case, then "Click to use it alone; double-click to add it as a layer. ⌘Z undoes a replace." Hover previews stay free of side effects and respect the style-preview delay (UXP-13). Tile commits are locked while painting (UX-057).
- **Parity:** Undo and Automation are unchanged: the same `activateStyleTile` paths record the same events, and the notice's Undo calls the existing undo. The hover bar is view chrome and never renders into Save Frame or export. `editing.stylePreviewDelay` stays a preference outside edit history.
- **Extends:** Plan 34 §B2 rule 6 (everything else is titled). Plan 97 §5 (undo over confirm) and §7 (hover previews and tooltips).
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-049 — One Whole Image target, shown once
- **Pattern:** UXP-3 What's applied / UXP-4 Mode bar
- **Sources:** E-styles-05, A-shell-11 (part 3: Whole Image chip outside any section)
- **Severity:** major · **Effort:** M · **Confidence:** verified (the pill is an action-less AXGroup at `ax/video-looks--expanded-p1.txt:6`; the note sits in the Adjustments body at `StylesPanel.swift:116-119`; the bar's exits are at `:687-725`). A-11's move-into-header variant is not adopted (see the exclusions).
- **Recommendation:** Name the editing target once, and make it a real control. (1) Keep Plan 34's pinned target bar, but turn its "◐ Whole Image" pill into a menu button with the VoiceOver name "Editing target". It lists Whole Image, each adjustment layer, and the shot under the playhead when shots exist, with the current one ticked (UXP-10). Keep the id `lutty.styles.targetHeader`. (2) Show the bar only when there is a choice: once the file has an adjustment layer or shots, and always while painting, when it carries Done as the inspector's mirror of the mode bar (UX-057). At Level 0 the orphan chip disappears, which answers A-11. A-11's alternative, moving the chip into the Style Layers header, is not adopted, because the bar must stay pinned while the stack scrolls. (3) The Adjustments header stops repeating the target. It carries only its UXP-3 summary ("2 adjusted"), except in the shot case: "Shot 3 offsets". (4) Move the note "Style layers have no sliders of their own…" out of the Adjustments body and into the Layer section of a selected style layer: "This layer is a style. The sliders in Adjustments change the whole image." Binding behaviour is unchanged (Plan 34 §B2 rule 10).
- **Parity:** None (choosing a target is navigation). The new menu must not swallow the brush-mode Done exit.
- **Extends:** Plan 34 §A2, §B1 (the target bar changes from "Always" to "when there is a choice"), §B2 rules 2, 3 and 10, and §B4 wireframes 1a–2c.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-050 — Split Source & Recipes; surface input problems at the top
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** E-styles-06
- **Severity:** major · **Effort:** M · **Confidence:** verified (one disclosure at `StylesPanel.swift:295-346` passes no `detail:`; Input has an empty detail line, `ax/video-looks--expanded-p1.txt:200`; Recipes come from `RecipeControls.swift:20`)
- **Recommendation:** Split the section in two, using the existing idiom. (1) **Source** holds decoding and normalisation: Input Profile (O-6; RAW Rendering for stills), the conditional log and RAW pickers under their UX-001 names, Normalise Source, Remember My Tweaks, and "Use Settings for New Media". Decoding has no neutral state, so Source acts as a configuration section and always shows its value (UXP-3): "Display · Normalise: Folder Default", or for RAW "Camera RAW · +0.2 EV". (2) **Recipes** becomes its own last section with a new id (for example `styles.recipes`), and keeps its Batch instance. It holds no edit state, so it is a documented exception with no ↺ (UXP-7). (3) The problem badge (UXP-1) applies when the container says log or HDR but Input Profile is Display; the Apple Log detection already exists. The badge goes on the Source header, and one line is raised under the target bar at the top of the tab: "This clip looks like S-Log3. Set Input Profile in Source." Its **Fix in Source** button opens the section and focuses the picker, using the mechanism at `StylesPanel.swift:388`. (4) Input Profile and RAW Rendering get one-line tooltips in the O-18 style, for example "Input Profile — Tells Lutty how the file was recorded. Display means it needs no conversion." (5) Reset Source Settings keeps its scope (input, rendering and Normalise Source) and never touches recipes.
- **Parity:** Reset Source Settings stays one undoable step with the same scope. `LuttySectionRegistry` gains the new id, and the open state is migrated. The palette targets `sourceAuto`/`personalAuto` are retargeted; their ids are unchanged. The CLI is unaffected; CLI.md maps the UI names to `grade auto`/`auto bias` (UX-002).
- **Extends:** Plan 34 §B1 ("Style Library, Source & Recipes — Unchanged"; this is a deliberate exception). Plan 97 §4 Structure.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-051 — Library tiles show the user's picture, curated
- **Pattern:** UXP-13 Preview truth
- **Sources:** E-styles-07
- **Severity:** major · **Effort:** M · **Confidence:** verified (README.md:26 says "shared sample scene" and DESIGN.md:118 says "current frame"; `menus/video-looks--add-layer.txt` lists "Warm" and "Cool" twice with no qualifier). The tile source is owner decision O-13.
- **Recommendation:** Per O-13, Library tiles render the user's current frame at rest, or a clip's poster, as DESIGN.md specifies. The shared sample scene appears only as a fallback while a tile renders. Tiles reuse the existing per-generation re-render (`StyleTile.swift:85`) and the pause-during-playback rule (DESIGN.md:305). They render through the export renderer at thumbnail size, so each tile is an honest preview (UXP-13). A Library view option, "Tile Preview: This Picture / Sample Scene", keeps a fixed baseline for anyone who prefers it. It is a preference, not an edit. Curate the set: (1) Original stays first, with the readable qualifier "No style". (2) Duplicate names are qualified by kind at a readable size ("Warm — LUT file", "Warm — Built-in"), with the filename in the tooltip. The same qualifiers apply in Add › Brush In a Style. (3) Each built-in tile's tooltip leads with a one-line intent per O-18, for example "Soft, lifted shadows and pastel highlights." (4) Each collection (All Styles, Photo, Artistic, Cinematic, Custom) gets a one-line tooltip. The Custom collection's empty state stays the place that explains Save as Custom Style….
- **Parity:** Thumbnails are view-only and never stored. Preview/export parity is unaffected, because tiles use the export renderer. The Tile Preview option is a view preference outside edit history and Automation. Measure the GPU cost while scrubbing.
- **Extends:** No existing plan settles this. README.md:26 and DESIGN.md:118 need reconciling (coordinator doc edit). Plan 34 §B1 lists Style Library as "Unchanged".
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-052 — Auto Adjust method, Match to…, and per-slider Auto made visible
- **Pattern:** UXP-8 Glossary and copy style / UXP-10 Command and menu contract
- **Sources:** E-styles-08
- **Severity:** major · **Effort:** M · **Confidence:** verified (`menus/video-looks--expanded-p1--auto-options.txt` shows methods mixed with run actions and no ✓; "Subtle" is static text in the ax tree, ax:81; `ShotMatchControls.swift:122,221` shows "Classical Oklab + Vision")
- **Recommendation:** Apply O-6: the button is **Auto Adjust**, and each per-control run is "Auto <Control>". (1) Replace the orphan static text "Subtle" with a titled menu button, "Method: Subtle". It holds a ticked radio group with outcome subtitles: "Balanced — full correction", "Subtle — half of Balanced", "Levels — stretches blacks and whites". (2) The chevron menu then holds only the run actions, titled "Run Auto Adjust On": All Supported Controls, Exposure, Warmth, Brilliance, Tone, Vibrance. These are the slider names; the menu says "Temperature" today. The menu is also the visible equivalent of the right-click-only "Auto <Control>" (UXP-12), and each slider tooltip adds "Right-click for Auto <Control>." (3) After a run, one summary line replaces the closed "Why Auto Chose These Values" disclosure (`styles.autoNotes`): "Exposure +0.4 EV · Warmth −8 — Details". Details opens the notes, as Plan 97 principle 2 requires. (4) Match to… gets an O-18 tooltip: "Match to Reference — Makes this file's exposure and colour match a reference photo or frame. Runs on this Mac." Move "Classical Oklab + Vision" to Help. (5) When a Shot Match exists, Adjustments shows a reciprocal line: "Matched to Beach.jpg — Adjust".
- **Parity:** The method is the saved preference `editing.styleAuto.method`. Only its display changes, and it stays outside edit history. Auto Adjust runs stay single undoable steps recorded by Automation. All Supported Controls behaves identically for `style auto` and CLI `grade auto`. Undo and History labels follow the new names.
- **Extends:** Plan 97 Principles (2: automatic first). Plan 34 §B1 (the whole-image Auto and Match row). No plan covers the method row.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-053 — Saving and rescue actions out of overflow menus
- **Pattern:** UXP-10 Command and menu contract / UXP-9 Explain the unavailable
- **Sources:** E-styles-09
- **Severity:** major · **Effort:** M · **Confidence:** verified (`menus/video-looks--adjustment-actions.txt` is all disabled at neutral; Move… appears in both menus, `StylesPanel.swift:376,459`; Recipes are icon-only at `RecipeControls.swift:44,52`)
- **Recommendation:** Apply UXP-9 and UXP-10 across Styles. (1) Every disabled item carries its reason, derived from the same predicate as its enabled state; generalise the existing pattern at `StylesPanel.swift:482`. macOS menus can't put subtitles on disabled items, so the reason goes in the help tag and the palette's disabled reason, plus a short parenthetical where it fits. Examples: "Save as Custom Style… (move a slider first)"; "Selected files (select another file; this one is the source)"; "Remember My Tweaks (turn on Normalise Source, then move a slider)". Remember My Tweaks also states why it is greyed out on video. (2) Saving never lives only in an overflow menu. Once Adjustments is non-neutral, a titled **Save as Custom Style…** button appears at the foot of Adjustments (Level 1) and leaves the ⋯ menu, which keeps only secondary items. (3) Remove "Move Adjustments to Brush…" from Add, which is for new things (Plan 34 §B2 rule 1, one home per action). It stays in the Adjustments ⋯ menu. (4) Recipes gets titled controls at rest: **Save Recipe…** and a **Recipes** menu. (5) Until a recipe exists, Manage Recipes collapses to one sentence plus Save Recipe… and Import Recipe… buttons, modelled on the Custom collection's empty state: "Recipes save styles, adjustments, framing, audio and text together, to reuse or share."
- **Parity:** None (labels, placement and reasons only; the save paths are unchanged).
- **Extends:** Plan 34 §B2 rule 1 and §B3 (the rows for the Add menu and the Adjustments ⋯ "Adjustment Actions" are revised). Plan 97 §5 Feedback and states.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-054 — Styles resets: one per scope, no duplicates
- **Pattern:** UXP-7 Reset and undo grammar
- **Sources:** E-styles-10
- **Severity:** minor · **Effort:** S · **Confidence:** verified (`TonalRGBControls.swift:28,38` give "Reset All"/"Reset All RGB" inline; `:194,198` give the menu duplicate when the range is All; `PictureAdjustmentControls.swift:135` adds a third; `WorkspaceSectionResets.swift:45-55` shows Reset Style Layers clears the layers, base style and strength, not the sliders). Part (d), hiding resets at default, is excluded per O-21.
- **Recommendation:** Apply UXP-7 to Styles, keeping O-21's always-present ↺, dimmed at default, as implemented in `146323e`. (1) **RGB.** The inline buttons become **Reset This Range** and **Reset All Ranges**. The slider context menu shows "Reset All RGB" twice when the All range is selected; it becomes "Reset <Range> Range" (left out when the range is All) and "Reset All Ranges". The RGB group-header ↺ already resets every range, so drop the in-body Reset All Ranges button (one idiom per surface). Fix the group tooltip to list its members: "Resets All, Shadows, Midtones and Highlights RGB to neutral. ⌘Z restores it." (2) **Library.** The filter reset ("Reset Style Library Filters", `StylesPanel.swift:254`) becomes a text button, **Clear Search & Collection**, so ↺ means edit reset only. It is scoped to this instance through its title parameter. (3) **Scope words.** The Style Layers header reset becomes **Remove All Layers**, with the tooltip "Removes every style layer and the base style. ⌘Z restores them." That drops the wrong "and look adjustments". The Adjustments reset title becomes dynamic: "Reset Adjustments (Whole Image)" or "Reset Warm Brush", following `StylesPanel.swift:110`. (4) Remove "Reset Adjustments" from the Adjustments ⋯ menu, where it duplicates the header ↺.
- **Parity:** Every reset stays one undoable step, and undo labels follow the new titles. Clear Search & Collection is view state outside edit history.
- **Extends:** Plan 34 §B3 (Adjustments ⋯ contents). Plan 57 (section resets). The per-subheading resets of `146323e`.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-055 — Slider hierarchy: essentials first, tonal RGB one step away
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** E-styles-11
- **Also from plans / OPEN_ISSUES:** `plan33-styles-order`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (group ids confirmed at `LuttySectionRegistry.swift:110-113`; the expanded height of about 1,100 pt comes from the report and was not re-measured; per-group defaults need a registry extension because `defaultExpanded` is global)
- **Recommendation:** Tier the seventeen Adjustments sliders without hiding any. (1) On first run and after Reset UI, the Light and Colour groups are open and RGB and Detail are closed. Each closed group is one labelled step away, and its header carries its UXP-3 summary ("RGB — 2 adjusted"). Saved state wins after that. This needs the same per-entry default mechanism as UX-047's starting section. (2) While every value is neutral, one Learn-in-place tip sits under Auto Adjust (UXP-14, UX-129): "New to this? Try Auto Adjust, then Exposure and Warmth." It is dismissed for good after the first manual slider move. (3) Split "Exposure / ISO" by media kind. Stills keep EV plus the ISO readout. Video shows "Exposure" in EV only, which is how the CLI already treats it. (4) Audit what is actually true, then add one consistent keyboard line to every slider tooltip, for example "Arrow keys: 1% · Shift-arrow: 10% · Double-click resets". Today only RGB mentions arrow keys. (5) Spell the group "Colour" (O-12). Don't hide RGB behind a mode switch: it stays a disclosure in the same list.
- **Parity:** Group defaults are UI state, not edits, and apply to fresh settings only. The Exposure label split is display-only; the stored value and the CLI stay in EV.
- **Extends:** Plan 34 §B4 wireframe 1a (four groups) and §B2 rule 5 (slider geometry). No plan tiers the groups.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-056 — Label the Library and Recipes controls
- **Pattern:** UXP-11 Labels over glyphs / UXP-5 Scope and target grammar
- **Sources:** E-styles-12
- **Severity:** minor · **Effort:** S · **Confidence:** verified (`ax/video-looks--expanded-p1.txt:192-195`: the tooltips show the title and shortcut only; `menus/video-looks--expanded-p1--apply-to-other-media.txt` has no counts)
- **Recommendation:** Apply UXP-11 and UXP-5 at the Library's edges. (1) Title the two icon-only buttons **Import…** and **Apply to…**; the Search field shrinks slightly to make room. (2) Apply to… lists the shared scope words with live counts: "Selected files (3)", "Shown files (6 of 214)", "Whole folder (214)", plus "Picked files (n)" when any file is picked. A zero-count option is disabled with its reason (UXP-9). Counts refresh as the selection and filter change; DESIGN.md:123 already specifies count previews. (3) Move "Include Video Input Settings" below a divider as a checkable item, "Also Copy Input Profile" (O-6). (4) Tooltips in the O-18 style: Import… "Adds LUT files (.cube, .3dl) or Lightroom and darktable presets to the library."; Collection "Shows one group of styles."; Search "Filters styles by name." The Recipes buttons are covered in UX-053.
- **Parity:** Apply to… stays one undoable, Automation-recorded multi-file edit that the CLI can reach; only titles and counts change. Check that no Automation script or tutorial matches the old titles "Filtered Media" or "Entire Folder".
- **Extends:** Plan 34 §A4 and §B2 rule 6. Plan 97 §2 (component audit). DESIGN.md:123.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-057 — Brush mode: bounded, escapable, mask visible
- **Pattern:** UXP-4 Mode bar
- **Sources:** L-complex-state-02 (part: Styles application), C-preview-06 (part: mask default and transport lock), L-complex-state-04
- **Severity:** critical · **Effort:** M · **Confidence:** verified ("Brush in style" persists in `ax/complex-video-expanded-preview.txt` with no Done; `Mask overlay mode v=Off`; the Mask header reads "Brush · painting"). Plausible: whether brush mode itself causes the uncropped source framing, as opposed to Expand Preview, was not traced in code.
- **Recommendation:** Apply the shared mode bar (UX-005) to brush painting, and make the mask visible. (1) While painting, the top-centre bar reads "Painting: Ethereal Brush · Paint · 5% — [Show Mask] [Done] (Esc)". It survives Expand Preview and Full Screen, where the inspector's Done is hidden; the status line mirrors it (UXP-6), and the Mask footer reads "Done, B or Esc stops painting." (2) Painting ends on a file change and on leaving Styles. Strokes commit one at a time, so nothing is lost. (3) While painting, a tile click doesn't commit; the hover preview stays, and a click pulses the bar with "Finish painting to change styles". Enhance, AI Clean Up and Save Frame are disabled with the reason "Finish painting first — Done or Esc". So is Play, unless painting during playback is supported and tested. (4) Outline the delivered crop over the source, dimming outside it, labelled "9:16 crop". (5) The mask overlay defaults to Ruby while painting and returns to the user's choice on Done; ⇧⌥M is kept. (6) Masked layer rows and the Mask header show a 32×18 mask thumbnail, plus stroke text such as "Warm Brush · Brush · 3 strokes" or "not painted yet". The header keeps it while painting. (7) Each stroke flashes in the overlay colour while the pointer is down. Smart masks show coverage: "Subject · 38% of frame".
- **Parity:** Strokes stay undoable one at a time and recorded by Automation, so ending painting automatically loses nothing. The bar, crop outline, overlay and thumbnails are view-only: never in export, Save Frame or recipe serialisation. CLI `mask` commands are unchanged. Blocking tile commits is view gating.
- **Extends:** Plan 34 §B2 rules 4, 7 and 9, §B4 wireframe 2b and Live GUI checklist item 5. Plan 97 §7 ("which mode owns the pointer"). The shared bar is UX-005 (ux-foundations).
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-058 — One stack order, and a clear "sliders affect" target
- **Pattern:** UXP-3 What's applied
- **Sources:** L-complex-state-05
- **Also from plans / OPEN_ISSUES:** `plan31-risks`
- **Severity:** major · **Effort:** M · **Confidence:** verified for the opposite badge order (`shots/complex-video-styles-layers.png`: the list is top-first, the chips run Teal & Amber → Ethereal Brush → Adjustment Brush); plausible for silent retargeting and the in-use pill
- **Recommendation:** (1) Use one order everywhere. The layer list stays top-first, and so do the timeline's style badges, which per O-8 appear once at the lane head (UX-084). The same 1/2/3 numerals appear in both places. (2) New layers are named by content at creation: Brush In a Style gives "Warm Brush", and Move Adjustments to Brush gives "Exposure Brush", after its largest change. Saved names are never rewritten. (3) Adjustment-layer rows show a content summary in secondary type: "Exposure +0.4 · Contrast +30". (4) Auto Adjust and Match to… always act on the whole image, so they get their own row labelled "Whole image", separated by a rule from the target's sliders. The header carries the UXP-3 summary ("2 adjusted"), and the target is named once, by the target bar (UX-049). (L-05's header form "Warm Brush · 2 adjusted" would repeat the bar.) (5) Every in-use Library tile shows the pill Rich Contrast has today, "100% · Layer 2" or "Brush · Layer 1", replacing the 12 px brush badge.
- **Parity:** Badge order is view-only. Automatic naming happens only at creation, and must live in LuttyCore so that layers created from the CLI get the same names and Automation records them. Summaries are derived and never stored.
- **Extends:** Plan 34 §B2 rules 2 and 10, and §B4 wireframes 1b and 2a. Plan 62 §4 effect badges, as amended by O-8 (UX-084).
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-212 — Say why individual people can't be picked
- **Pattern:** UXP-9 Explain the unavailable
- **Sources:** plan10-risks (Vision's 4-person instance limit: "explain why individual chips are unavailable")
- **Severity:** minor · **Effort:** S · **Confidence:** plan-sourced; status checked in StyleLayerMaskRow.swift:815-830 (chips show only All and Person 1…N; there is no crowd explanation)
- **Recommendation:** When Person finds more than four people, Vision returns one combined matte and the chip strip silently doesn't appear. Put one caption in the strip's place: "More than 4 people — masking everyone. Use Click to pick one person." Add a **Use Click** button that switches the mask to Click on the current frame, or shows the inline model card if the model is missing. When exactly one person is found, the status detail reads "1 person" and no chips show. On video, if the number of people changes within a tracked segment, say "People count changes in this shot — chips use the first frame". The Mask section's header summary (UXP-3) reads "Person · all (crowd)".
- **Parity:** Switching to Click is an existing undoable mask change, recorded by Automation and available as `mask set --kind click`. No new CLI.
- **Extends:** Plan 10 §Risks (4-person limit); Plan 34 §B4 wireframe 3a.
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-213 — Shot Match reference picking: scrub to choose, warn about unusable frames, flag a shared Look
- **Pattern:** UXP-13 Preview truth / UXP-9 Explain the unavailable
- **Sources:** plan31-risks (near-black reference frame), plan31-followups (library picker hover-scrubbing, inline near-black warning), plan31-deferred (Imaging #14 shared-Look warning; Imaging #6.6 Skin-Aware re-solve without blocking)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in OPEN_ISSUES.md (Workstream B "UI / Plan 31 follow-ups" and "Deferred moderates") and ShotMatchControls.swift (the picker offers Frame at Playhead; no hover scrub and no near-black copy)
- **Recommendation:** (1) **Scrub to choose.** In the Match to… picker, hovering a video tile scrubs it, and clicking locks that frame. The chosen time shows under the tile: "Lavender · 0:03.1". (2) **Warn before matching to a bad frame.** If the reference frame is nearly black, clipped or flat, show inline: "This frame is nearly black — scrub to a representative frame". Video references default to the playhead, or to a non-black frame at 25%. (3) **Shared Look.** When Include Reference Grade is on and the target and reference already share the same creative Look, say: "Both use Warm Film — matching to the source avoids applying it twice [Match Source Instead]". (4) **Skin-Aware stays responsive.** Toggling it re-solves in the background from cached statistics. The card shows a small busy state and never blocks the sliders.
- **Parity:** Picking a reference and switching Graded or Source are existing undoable `.match` edits recorded by Automation. The warnings are view-only. CLI `grade match apply` should include the same warnings in its JSON.
- **Extends:** Plan 31 §Risks and Status ("Deferred to follow-up"); UX-052 (Match to… visibility).
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

#### UX-280 — Match to…: warn about weak references, scrub to choose, defaults in Settings
- **Pattern:** UXP-9 Explain the unavailable (with UXP-13 Preview truth)
- **Sources:** OPEN_ISSUES#workstream-b-shot-matching-plan-31 (UI / Plan 31 follow-ups: `Settings › Tools` Shot Match defaults, inline near-black reference warning, library picker hover-scrubbing; Imaging #14: warn when reference and target share the same creative Look; Imaging #6.6, part: Skin-Aware toggle re-solve without blocking)
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `Plans/31-shot-matching-NEXT.md:3,114` (listed as deferred) and `LuttySettingsPanel.swift:858` (the only Editing tool group is Brushes, and there are no Shot Match defaults)
- **Recommendation:** In `MatchReferencePickerPopover` and the Styles Match card: (1) **Warnings before commit.** If the chosen frame is near-black or heavily clipped, a caption under the thumbnail says "This frame is very dark, so the match may be weak. Pick another frame or Import Still Reference…". If Include Reference Grade is on and both shots already use the same creative Look, the caption says "Both shots already use Teal & Amber, so matching the grade would apply it twice." with a **Switch to Source Only** button. Never switch modes silently. The same predicate feeds a `warnings` array in `grade match apply --dry-run`. (2) **Hover-scrub.** Moving the pointer across a library tile scrubs its poster through the clip. A click picks the frame shown, labelled "Frame at 0:12.4". (3) **Skin-Aware.** Toggling it re-solves from cached statistics in the background. The card header reads "Updating match…" and the Inspector never blocks. (4) **Defaults.** Add Settings › Editing › Shot Match with "Default mode: Include Reference Grade | Source Only" and "Turn on Skin-Aware when faces are found" (default On). Plan 31 puts these under "Settings › Tools", but that section doesn't exist; use Editing per UX-120.
- **Parity:** The match is already one undoable Styles history entry and is recorded by Automation. Warnings are read-only. The two defaults are `SettingsRegistry` descriptors, kept outside edit history and reachable through `lutty-cli settings get/set`. The CLI dry run gains `warnings`.
- **Extends:** Plans/31-shot-matching-NEXT.md (Settings, line 114; deferred follow-ups in the status line); UX-052
- **Destination:** [34] `34-brush-layers-adjustments-UI-NEXT.md`

### [69] `69-picture-tab-UI-NEXT.md` — Picture Tab: Explicit Crop, Destinations and Task Order
*new; takes the UI slices of 11, 14, 41, 84.* Items: 15.

#### UX-059 — Crop is entered on purpose and never committed silently
- **Pattern:** UXP-4 Mode bar
- **Sources:** F-picture-01, L-complex-state-06, C-preview-07, A-shell-13 (part: Picture)
- **Severity:** critical · **Effort:** M · **Confidence:** verified (auto-entry at `Workspace.swift:1247,1334`; silent commit at `:1245`; resume after Retouch at `WorkspaceRetouch.swift:349`; Play commits at `WorkspacePlayback.swift:397-399`; Apply/Cancel only inside the expanded section, `PicturePanel.swift:296-310`; the "Crop area" stage label is identical whether cropped or not). F-01's status-line hint is replaced by the mode bar (see the exclusions).
- **Recommendation:** Per O-3, Picture opens calm: the delivered frame with no handles and no thirds grid. Remove the automatic entry on tab switch and when the source size arrives, and stop leaving Retouch from resuming a crop. (1) Crop editing starts only from **Edit Crop (9:16)** at the top of Crop & Framing (the starting section, O-1), the `C` key, or dragging a handle or the crop box. (2) While cropping, the shared mode bar (UX-005) reads "Cropping 9:16 — [Cancel] [Apply Crop ✓] (Return · Esc)" and survives Expand Preview. A Modified dot appears, and Apply gains emphasis, only when the draft differs from the applied crop. Crop & Framing stays open and scrolled into view for the draft, then returns to its earlier state. (3) Per O-4, leaving the tab or file with a changed draft never commits it silently. A sheet asks "Apply crop? [Apply] [Discard] [Keep Editing]". The alternative is that the draft stays pending and visible on return. (4) During a draft, Enhance, AI Clean Up and Save Frame are disabled with "Apply or cancel the crop first", which also ends the cancel-and-reopen flicker. Play previews the draft without committing it. (5) Crop handles and Retouch overlays never show at once. If the owner keeps auto-entry (O-3 fallback), the mode bar labels it.
- **Parity:** The draft → Apply transaction, its single undo step, the Automation `CropChange` record and the CLI crop commands are unchanged; only when a draft starts and ends changes. Tutorials that assume Picture opens in crop editing (the `applyCrop` target) need updating, and so does the README line "Opening Picture enters crop editing". The bar is view-only.
- **Extends:** GEOMETRY-PLANS.md Interface section (line 136 designs crop as an explicit mode toggled by `C`). Plan 56 (Picture forces Single, and Controls hide while cropping; with a calm Picture, Single is needed only during Edit Crop). Plan 97 §7.
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-060 — One meaning of zoom; viewer zoom always available
- **Pattern:** UXP-13 Preview truth / UXP-8 Glossary and copy style
- **Sources:** F-picture-02
- **Also from plans / OPEN_ISSUES:** `plan97-§7`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the readout formats fit as "100%" and the controls are disabled while cropping, `PicturePanel.swift:98-106`; the `2` key is guarded, `WorkspaceShortcuts.swift:644-656`; zoom is forced while cropping or brushing, `Viewer.swift:729`; "Max Zoom" also appears in the drift copy, `StabilisationControls.swift:455,457`)
- **Recommendation:** Separate the three "zooms": view controls never edit (UXP-13). (1) Viewer zoom leaves the Picture inspector and joins Compare in the transport's Preview (view) group on every tab (O-17). It offers Zoom to Fit, Actual Size and a compact slider. The readout states its basis ("Fit", "100% (actual pixels)", "240% of fit") and never shows a bare "100%" for fit. The tooltip follows O-18: "Zoom — Changes only what you see, never the exported picture. 1 Fit · 2 Actual Size · 0 toggles." (2) View zoom works while cropping. It magnifies the canvas, with handles in canvas coordinates. ⌘-scroll and ⌘-pinch zoom the view, while a plain pinch on the crop box resizes it, and the crop mode bar says so. Remove the crop guards on the slider, on the `2` key and on the forced fit. If that isn't feasible, keep the control enabled and have it explain "Apply or cancel the crop to zoom the view." (3) Geometry **Scale** becomes **Crop Scale**, moves into Crop & Framing, and reads "200% · 1920 × 1080 kept". (4) Stabilisation's **Max Zoom** becomes **Max Crop-In**, in the drift warnings too. (5) The rail tooltip drops "adjust the viewer zoom". Plan 60's viewer bar adopts the same place (O-17; the alternative is a viewer bar at top right).
- **Parity:** Viewer zoom stays view state, outside undo and Automation. Crop Scale and Max Crop-In keep their stored values, undo behaviour and CLI flags (`picture` scale, `picture stabilize --max-zoom`). Only display labels change, and CLI.md maps them. The palette target `viewerZoom` moves. The View-menu items Zoom to Fit and Actual Size are in UX-023.
- **Extends:** Plan 97 §7 ("Viewer: zoom, pan, compare…"). Plan 56 Controls row. Plan 60 Experience item 3 (the viewer bar, moved per O-17). Plan 41 (the Max Zoom label).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-061 — Order Picture by frequency
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** F-picture-03
- **Severity:** major · **Effort:** M · **Confidence:** verified (current order Crop → Retouch → Geometry → Depth → Viewer → Stabilisation at `LuttySectionRegistry.swift:117-129`; the Viewer section and its retired "Style Controls" signpost are at `PicturePanel.swift:94-130`). F-03's "Stabilisation second" conflicts with `146323e` and is kept here as an owner alternative.
- **Recommendation:** Order Picture by task frequency, keeping every section and its style (UXP-1). (1) **Crop & Framing** comes first and is the starting section on the first visit and after Reset UI (O-1). It now holds the destination strip and ratio grid (UX-062), Rotate/Flip, Straighten and Crop Scale (UX-064), and Guides (UX-065). (2) **Perspective & Lens** is promoted out of Geometry to its own section. (3) **Retouch**. (4) **Depth Effects**. (5) **Stabilisation** stays where `146323e` just put it: last, and visible but disabled on stills (O-20). F-03's alternative, Stabilisation second on video only, needs the owner, because `146323e` moved it last on purpose. (6) Remove the Viewer section. Zoom moves to the transport (UX-060) and the safe-zone guide to Crop & Framing › Guides (UX-065). The retired "Exposure, color and detail are Style Controls in Styles" signpost and its "Open Style Controls" button go. If testing shows people look for exposure here, bring it back as one line, "Exposure and colour are in Styles › Adjustments", with an **Open Adjustments** button. Closed headers show UXP-3 summaries, and their tooltips say what each section does (UXP-8). The tab then reads as a short list instead of four expanded pages.
- **Parity:** Section ids (`picture.crop`, `picture.geometry`, `picture.viewer`…) are persisted and targeted by the palette, tutorials and CLI `ui`. Keep them stable or migrate them in `SettingsMigration`. The palette targets `viewerZoom` and `safeZoneGuide` move with their controls. Reset Viewer (added in `146323e`) goes with its section; its two jobs become Zoom to Fit and the shared guide. No edit-model change.
- **Extends:** Plan 97 §2 (the same order inside every inspector). GEOMETRY-PLANS.md Implementation stages 3–4 (line 68: Rotate/Flip at the top of the crop section). Plan 84 placement table (the Picture › Viewer home moves).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-062 — Destinations before ratios
- **Pattern:** UXP-15 Destination-first output
- **Sources:** F-picture-04
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the grid follows declaration order, `Grade.swift:113-127`; friendly names appear only in tooltips, `PicturePanel.swift:4-22`). The part putting the guide into the ratio's undo step is excluded, because Plan 84:62 makes guides view-only.
- **Recommendation:** Lead with destinations, and keep all 14 ratios and the tile look. (1) A one-row destination strip sits above the grid, named as everywhere else and matching Export's Social & Messaging presets (UXP-15): **Original · Instagram Feed 4:5 · Instagram Reel/Story 9:16 · YouTube 16:9 · Square Post 1:1**. A pick makes one undoable ratio edit and loads that ratio's saved crop if there is one (UX-063). As a separate view-only change outside undo, it also switches the shared Safe-Zone Guide (UX-117) to that destination's guide. A caption states the cross-tab rule: "Export will offer the matching preset." Picture never changes the export preset silently. (2) Reorder the grid by shape. Original comes first, then portrait from tall to square to landscape (9:16, 2:3, 5:7, 3:4, 4:5, 1:1, 5:4, 4:3, 3:2, 16:9, 2:1, 2.39:1), and Custom last. Where it fits, the friendly name sits under the number ("4:5 · Social portrait", from `displayName`). Each ratio gets its own tooltip instead of one repeated sentence. (3) Swap Orientation gets a text label, **Swap** (UXP-11). (4) Settle Plan 87's open question, Feed 4:5 or 3:4, together with the strip. Per O-11 the guide's default stays Off. F-04's "default to Follow Export Preset when an Instagram preset is active" is the owner alternative.
- **Parity:** A destination pick is one undoable, Automation-recorded framing change, the same as tapping a ratio tile. The guide change stays view-only: not undoable and not recorded. `FrameCrop` raw values and CLI `--aspect` names are unchanged. A CLI destination alias is optional and would be a new option. Grid order is view-only.
- **Extends:** Plan 84 (guides; the Follow Export Preset resolver, line 49). Plan 87 (Instagram presets; the Feed 4:5 vs 3:4 question). Plan 59 presets. GEOMETRY-PLANS.md Approved additions.
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-063 — Show saved per-ratio crops up front
- **Pattern:** UXP-15 Destination-first output / UXP-9 Explain the unavailable
- **Sources:** F-picture-05
- **Severity:** major · **Effort:** M · **Confidence:** verified (an icon-only button, disabled for Original with no reason, `PicturePanel.swift:292-295`; the Saved Crops row renders only when non-empty, `:326-328`; the dot is specified but unshipped, GEOMETRY-PLANS.md:155). The part shrinking the button to icon-only is excluded.
- **Recommendation:** Finish the crop variants from GEOMETRY-PLANS so the feature is seen before it is used. (1) The icon-only bookmark becomes a titled button, **Save Crop for 9:16**. Once a variant exists it reads **Update Saved 9:16 Crop**; per UXP-11 it does not shrink to an icon as F-05 proposed. On Original it is disabled with the reason "Original always uses the full frame." (UXP-9). (2) The Saved Crops row shows whenever Crop & Framing is open. When empty, it reads: "No saved crops yet. Frame a ratio, then Save Crop for… Exports at that ratio will reuse it." (3) Ratio tiles that have a variant carry the planned dot, with the tooltip "Saved crop · Click to load it." (4) A save made during an unapplied draft says so inline, "Will be saved when you apply the crop.", instead of only in the status line (`WorkspaceFraming.swift:176`). (5) When a variant matches the preset, Export mirrors it: "Using your saved 9:16 crop — Edit in Picture", with a jump button (UXP-15; built with UX-107 in Plan 59). Keep the existing 2% matching rule (`Grade.swift:264`) and explain it in that line's tooltip.
- **Parity:** No model change. Variants already persist, undo as one history entry each, round-trip through recipes and the CLI, and feed Export's `aspect: set` path. Only labels and empty states change.
- **Extends:** GEOMETRY-PLANS.md:155 ("Crop variants per delivery aspect"; the dot is specified but unshipped). Plan 59/87 Export framing line (UX-107).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-064 — Group rotate, straighten and lens; one commit rule
- **Pattern:** UXP-1 Disclosure ladder / UXP-7 Reset and undo grammar
- **Sources:** F-picture-06
- **Severity:** major · **Effort:** M · **Confidence:** plausible (code matches: a geometry slider starts a crop draft, `PicturePanel.swift:449-452`; `applyFramingMutation` edits the draft while cropping, `WorkspaceFraming.swift:403`; the layout drifted from GEOMETRY-PLANS.md:68). The commit rule is O-14.
- **Recommendation:** Give framing one home and one commit rule. (1) Move Rotate and Flip, Straighten and Crop Scale into Crop & Framing, directly under the ratio grid, as GEOMETRY-PLANS stages 3–4 intended. They become one compact row, "Rotate ⟲ ⟳ · Flip ↔ ↕" (text group labels with icon pairs, UXP-11), plus two sliders. **Perspective & Lens** becomes the only advanced section (UX-061). (2) Per O-14, straighten, rotate, flip and lens edits apply live. Each gesture is one undo step, and a slider drag coalesces into one. Only the crop box is a draft with Apply. A geometry slider no longer starts a crop draft. During a draft, `applyFramingMutation` commits the geometry change and carries the draft rectangle along, so the crop stays a draft. F-06's alternative, draft-until-Apply for everything in Crop & Framing, is not adopted, because a rotate would then have to open a draft. (3) The first Straighten drag on each file shows "The crop shrinks to avoid empty corners." under the slider. (4) Anamorphic Stretch stays below Distortion. Its 1×–2× chips stay hidden until stretch ≠ 1 or the file declares non-square pixels, on stills and video alike.
- **Parity:** Rotate and Flip already commit live outside a draft. What changes is that inside a draft they become separate undo steps, and slider drags commit without Apply. History labels ("Rotate Right", "Straighten") and Automation's `CropChange` must record the same final values. Check tutorial step counts and mention the change in the release notes. CLI `picture` geometry commands are unchanged.
- **Extends:** GEOMETRY-PLANS.md Implementation stages 3–4 (line 68). Plan 97 §7 (sliders undo as one step).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-065 — One guides control with clear names
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** F-picture-07
- **Also from plans / OPEN_ISSUES:** `plan84-risks-visual-clutter`
- **Severity:** major · **Effort:** S · **Confidence:** verified (Overlay Guide exists only while cropping, `PicturePanel.swift:311`; "Safe Area" at `CropOverlay.swift:10`; Safe-Zone Guide sits in Viewer, `:109`; Plan 84 defaults it to Off)
- **Recommendation:** Put one **Guides** group in Crop & Framing, visible with or without a crop draft, with two rows. (1) **Composition Guide** (was Overlay Guide): Rule of Thirds / Golden Ratio / Grid / Diagonals / Crosshair / Broadcast Margins / Off. "Safe Area" is renamed **Broadcast Margins** so it can't be confused with Instagram safe zones. The choice can be made before a crop starts, and its lines draw while a crop draft is open, as now. (2) **Safe-Zone Guide** is the one shared control bound to one global value (O-11, UX-117). It is identical in name and choices to its mirrors in Text, Export › Framing and the View menu: Off / Follow Export Preset / Instagram Reel / Instagram Story / Instagram Grid Crop. Its default stays Off per Plan 84 (O-11); F-07's Follow default is the owner alternative. Tooltips in the O-18 style: "Safe-Zone Guide — Shows where Instagram's buttons and captions cover the picture, so titles and faces stay clear. View only; never exported." and "Composition Guide — Draws lines to help place the subject. View only." Ship this with UX-059: while crop still starts automatically, the composition row is visible only during the draft anyway.
- **Parity:** Both are view preferences: not undoable and not recorded (Plan 84:62). The `editing.crop.guide` slug and `ui action safe-zone-guide` stay. The Safe Area case keeps its stored id under the new display name.
- **Extends:** Plan 84 control table (lines 53–57, where the two pickers "layer cleanly"; this changes names and placement, not drawing) and its placement row (Picture › Viewer moves to Crop & Framing).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-066 — Retouch and Depth as explicit tools; a retouch list
- **Pattern:** UXP-4 Mode bar / UXP-3 What's applied
- **Sources:** F-picture-08, L-complex-state-07
- **Also from plans / OPEN_ISSUES:** `plan14-experience`
- **Severity:** major · **Effort:** M · **Confidence:** verified (opening the section enters the tool and settles the crop: `RetouchControls.swift:108-117`, `LuttySectionRegistry.swift:120-121`, `WorkspaceRetouch.swift:327,349`). L-07's list, eye, delete and count already exist (`RetouchControls.swift:102-105,665-812`) but render only while the tool is active, so that part is excluded as implemented.
- **Recommendation:** Keep Retouch and Depth Effects on Picture, disclosed in stages. Opening a disclosure never enters a tool (UXP-1, UXP-4). **Retouch.** (1) Expanding the section no longer calls `beginRetouch`. When the tool isn't active, the body is one line plus **Start Retouching** (`H`) and the edit list. (2) Starting with a changed crop draft uses the O-4 choice (Apply / Discard / Keep Editing). Done returns to the calm view, never to cropping. (3) While retouching, the mode bar reads "Retouching: Spot Healing · 4% — [Show Overlays] [Done] (Esc)". Pick Focus gets its own bar, "Picking Focus — click the subject (Esc)", instead of silently ending a crop (`Workspace.swift:1339`). (4) The existing "Retouch Layers (n)" list (eye, select, reorder, delete, Video Range) shows whenever the section is open. Rows gain a parameter summary ("Dodge · Midtones · 60%"), clicking a row centres its overlay, overlays carry matching numbers, and the header reads "6 edits". **Depth Effects.** (5) Lead with two task rows. **Background Blur** offers Off / Light / Strong (Blur 0 / 35 / 70% with Auto focus); "Light" avoids clashing with Auto Adjust's Subtle method. **Atmospheric Haze** is one Amount slider. Focus, Focus Range, Bokeh and the haze tuning go under the existing nested disclosures, opened by **Fine-Tune**. Analyse Shot/Clip appears only once blur or haze is above zero on a clip.
- **Parity:** Retouch strokes, list actions (each one undo and Automation step), depth keyframes, CLI `picture retouch …`/`depth …` and recipe versions are untouched. The Blur and Haze presets write ordinary slider values, so they stay undoable, recorded and reachable through the existing CLI depth options. The tutorial that expands Retouch, and the `H` shortcut, must land on Start Retouching. The mode bars are view-only.
- **Extends:** Plan 14 (retouch tools; the stroke and layer list in its RetouchControls file table has shipped). Plan 11 (Depth Effects). Plan 97 "Why" (a retouch mode is among the surfaces to review).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-067 — Photo and video show their real differences
- **Pattern:** UXP-9 Explain the unavailable
- **Sources:** F-picture-09
- **Severity:** major · **Effort:** S · **Confidence:** verified (Stabilisation is visible, disabled and shows "Video only", `StabilisationControls.swift:50-51,71`; RAW Lens Profile is the bottom checkbox, `PicturePanel.swift:424`). F-09's "omit Stabilisation on stills" is excluded per O-20, and its Retouch range is already implemented (`RetouchControls.swift:783-812`).
- **Recommendation:** Let photo and video show their real differences without forking the tab (UXP-9's hide-or-disable rule). (1) Stabilisation stays visible on stills, disabled with "Video only" (O-20, implemented in `146323e`). There it shows only its header, with the tooltip "Stabilisation works on video clips. Select a video to use it."; its ↺ stays dimmed (O-21). (2) On RAW files, RAW Lens Profile moves from the last checkbox in Perspective & Lens to the section's first line: "Lens Profile from This RAW File: On". It is on by default and re-develops the file, so it should be seen. (3) Video-only depth controls (Analyse Shot/Clip, Add Focus Keyframe) are left out on stills, because there is nothing for them to act on. On clips, Analyse is labelled by consequence: "Analyse Shot — faster, may flicker at cuts" and "Analyse Clip — steadier". (4) Anamorphic chips follow UX-064's rule. (5) On a clip, Retouch's existing per-edit Video Range (Full Clip / Use Playhead) is named in a one-time hint after the first stroke: "This edit applies to the whole clip. Change it in the edit's row." That gives the timing question a visible answer.
- **Parity:** None for edits. The palette and CLI targets for Stabilisation keep reporting "video only", and `picture stabilize` on a still still returns `E_MEDIA`. RAW Lens Profile keeps its value and undo behaviour; only its position changes.
- **Extends:** Plan 41 (its placement table says "hidden for stills", which `146323e` and O-20 supersede; needs a doc update). Plan 11 (video depth analysis). Plan 14 Stage 4 (timed strokes).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-068 — Picture at rest says what changed and what you'll get
- **Pattern:** UXP-3 What's applied
- **Sources:** F-picture-11
- **Severity:** major · **Effort:** S · **Confidence:** verified (Crop & Framing and Geometry pass no `detail:`, `PicturePanel.swift:56,71`; the pixel badge fades, `CropOverlay.swift:59`; the tier names are in `menus/video-picture--expanded-p1--auto-frame-options.txt`). "Hide reset icons at defaults" is excluded per O-21.
- **Recommendation:** Make the tab answer "what have I changed, and what will I get?" at rest. (1) Headers carry UXP-3 summaries, blank at default. Crop & Framing reads "9:16 · 1080 × 1920", adding "· Straightened 1.8°" when geometry is set. Perspective & Lens reads "Adjusted". Retouch reads "6 edits". Depth Effects names its effects ("Blur 35% · Haze") instead of "Active". Stabilisation keeps "112% zoom" and "Stale". The ↺ stays present, dimmed at default (O-21). (2) While cropping, Crop & Framing shows a persistent readout, "Keeping 1080 × 1920 of 3840 × 2160", instead of the badge that fades after 0.9 s. When the kept width is below the active export preset's, an inline note warns: "Below Instagram Reel's 1080 px width; export will upscale." (3) After Auto Frame, its one-line reason (`suggestion.reason`, `advice.summary`) stays pinned under the button with Apply and Undo until the draft settles, as GEOMETRY-PLANS.md:81 requires ("It says what it did"). The status line keeps its announcement for VoiceOver. (4) The Auto Frame split menu names outcomes: "Level, Frame and Compose", "Level Horizon Only", "Find Inner Frame Only", "Recompose Around Subject Only". The Edits summary line and the rail dot come from UX-004.
- **Parity:** None. The values are already computed, and summaries are derived, never stored. Auto Frame's Apply/Undo use the existing pending-suggestion undo. The upscale note reuses Plan 87's preflight rule.
- **Extends:** GEOMETRY-PLANS.md Auto Frame Principles (line 81). Plan 87 (upscale preflight, line 44). Plan 34 §B2 rule 2 (the header-detail idiom).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-069 — Stabilisation: settings before analysis, with a preview of the crop
- **Pattern:** UXP-1 Disclosure ladder / UXP-13 Preview truth
- **Sources:** F-picture-10
- **Severity:** major · **Effort:** M · **Confidence:** verified (the idle state is the Stabilise Video button plus "On-device · Vision", `StabilisationControls.swift:102-137`; the controls appear only when ready, `:219`; stabilisation is turned off during a crop draft, `Viewer.swift:722-725`; `defaultMaxZoom` = 1.25, `Stabilisation.swift:66`)
- **Recommendation:** Show the cost before analysis, and keep the preview truthful afterwards. (1) In the idle state, the ready-state controls show under **Stabilise Video**: Mode (Smooth | Tripod), Strength, Max Crop-In (UX-060) and Framing. They are readable but disabled, with one shared reason (UXP-9), and a line explains them: "Steadies handheld shake by zooming in up to 125% (Max Crop-In, adjustable after analysis). Smooth keeps pans; Tripod locks the frame." The figure comes from the real `defaultMaxZoom`. Analysis then enables the controls in place, so nothing jumps. This revises Plan 41's idle state ("a single compact button so unused clips keep the inspector clean"); the cost is small because Stabilisation sits last and collapsed. (2) During a crop draft on a stabilised clip, render the stabilised warp at the playhead instead of switching stabilisation off, so what you see while reframing is what you get. If that is too costly, label the cyan dashed rectangle on the canvas, "Stabilised area — framing outside it may show edges", and add a hold-to-preview **Preview Stabilised** button to the crop mode bar. (3) Keep the header summary ("112% zoom", "Stale") and the Stale/Reanalyse states exactly as they are. (4) Playing during a draft previews it without committing it (UX-059), replacing the commit at `WorkspacePlayback.swift:397-399`.
- **Parity:** Analysis stays a cancellable background job outside undo, while settings stay undoable ("Adjust Stabilisation", with coalescing keys), recorded by Automation and settable with `picture stabilize`. The `--max-zoom` flag keeps its name, and CLI.md maps it to Max Crop-In. Rendering the warp during the draft strengthens preview/export parity. The idle copy should say that analysis and settings are separate.
- **Extends:** Plan 41 §Exact controls (States table, `idle` row) and §Where it lives (the safe-area guide shown while `cropEditing`). GEOMETRY-PLANS.md:162 (stabilisation behaviour).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-117 — Safe-zone guide: one setting, one control, follows the destination
- **Pattern:** UXP-15 Destination-first output
- **Sources:** G-audio-text-11, F-picture-07 (part: platform guide home, name and default), I-batch-export-06 (part: Safe-Zone in Export Framing and its default), F-picture-04 (part: guide default)
- **Also from plans / OPEN_ISSUES:** `plan84-where-it-lives`, `plan84-controls-show-grid-crop`
- **Severity:** major · **Effort:** S · **Confidence:** verified (one binding, `safeZoneGuideBinding()` at `WorkspaceInstagram.swift:12`, stored in `layout.safeZoneGuide`, is used at `TextPanel.swift:72`, `PicturePanel.swift:109`, `ExportPanel.swift:252` and View › Safe-Zone Guides at `LuttyApp.swift:103`; CLI `view safe-zone`). F-04's critical rating belongs to the destination strip (UX-062), not to this part.
- **Recommendation:** Keep the guide as one global, view-only setting (Plan 84; O-11), shown as the same control, with the same name and values, wherever framing is decided: **Safe-Zone Guide: Off · Follow Export Preset · Instagram Reel · Instagram Story · Instagram Grid Crop**. It appears in three places. (1) Picture › Guides, beside the Composition row (UX-065), moved there from Viewer. (2) Export › Output Settings › Framing (UX-101). (3) Text, as a quiet row at the foot of Text Layers rather than the section's first control, so it no longer reads as a layer property. The View › Safe-Zone Guides menu and the palette mirror it. The tooltip on every copy reads: "Shows where Instagram's buttons and captions will cover your picture. One setting for every tab; never exported." When a guide is active, name it where it matters: Text Layers' header area reads "Guide: Instagram Reel — 1 layer may be covered", surfacing `safeZoneTextOverlaps` before it fires. Picture's destination strip (UX-062) may set the guide as view state beside the undoable ratio edit. The default stays **Off**, per Plan 84, unless the owner chooses Follow Export Preset (O-11). I-06's per-preset default and F-04/F-07's Follow default are that alternative. Re-point tutorial and palette anchors.
- **Parity:** It is a view preference: not undoable, not recorded by Automation, never rendered into export or Save Frame (Plan 84 › Behaviour rules). CLI `view safe-zone` and the storage are unchanged. No new options are added.
- **Extends:** Plan 84 › Experience › Controls (four placements, default Off) and Behaviour rules; placement isn't revisited there.
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-214 — Retouch uses the same brush language as the style brush
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** plan34-slice4 (Retouch row geometry and optional `editing.retouch.*` defaults, deferred), plan34-A8 (the brush units differ), plan34-owner-decision-1 (size unit)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in OPEN_ISSUES.md (Plan 34, "Deferred (Slice 4)") and RetouchControls.swift:285-292 (Retouch "Size" is the diameter as a share of the long edge) against Plan 34 §C1 (the style brush's "Size" is the radius as a share of the shorter side)
- **Recommendation:** Both brushes are labelled "Size" in percent, but they measure different things, so 5% is not the same brush. Retouch measures the diameter against the long edge; the style brush measures the radius against the shorter side. (1) Use one displayed meaning for both: **Size = diameter as a share of the picture's shorter side**, converted at the display layer only. Stored values and CLI fields keep their units, and each tooltip names its unit. (2) Use Plan 34's single-column order and row geometry (label 65 pt, readout 44 pt) in Retouch's tool options: Size, then Hardness, then Feather or Opacity where the tool has them. Retouch derives feather from hardness, so it doesn't show a separate Feather slider. (3) Add **Settings › Editing › Brushes › Retouch** defaults for size, hardness and opacity beside the style-brush defaults, with Restore Defaults and Plan 34's rebase rule (values the user hasn't moved follow the new default). (4) Both brushes draw the same outer and inner rings on the canvas.
- **Parity:** The conversion is display only. Stored strokes and the units of `picture retouch` and `style layers` in the CLI are unchanged, and CLI.md documents both. The new settings are preferences outside undo, registered in SettingsRegistry so `lutty-cli settings` reaches them.
- **Extends:** Plan 34 §B5 (Retouch adopts the row geometry), §C1 (reserved `editing.retouch.*`) and Slice 4; Plan 14.
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-253 — Cinematic Focus: shown only for Cinematic clips, with an explicit focus tool
- **Pattern:** UXP-9 Explain the unavailable / UXP-4 Mode bar
- **Sources:** plan94-cinematic-mode-video
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in `Sources/` (no `CNAssetInfo` use; Stage 7 waits on Plan 11's controls)
- **Recommendation:** When Plan 94 Stage 7 lands, put Cinematic focus beside Plan 11's depth controls and keep it out of the way for other clips. (1) **Presence.** Plan 94 says other clips never show the control. That fits UXP-9's hide rule, because the control can never apply to that file. Cinematic clips show a **Cinematic Focus** group at the top of Picture › Depth, with the header summary "Recorded focus · f/4.5" or "Edited focus · 3 changes". (2) **Focus tool.** Tapping a subject is a canvas gesture, so it is an explicit tool, not a stray click (UX-013). **Choose Focus Subject** enters it with the mode bar "Cinematic Focus: click a subject to focus from the playhead — [Done] (Esc)". (3) **Blur** is an Aperture slider with the recorded value marked on the track. (4) Focus changes appear as small markers on the video lane, and right-click removes one. (5) **Revert to Recorded Focus** follows the reset grammar (UXP-7). (6) A small "From camera" label, matching Plan 94's mattes marker, says the depth came from the iPhone.
- **Parity:** Focus edits render into export like any edit (preview equals export pixels), are undoable and recorded by Automation, and need CLI parity (`depth cinematic set …`, a new option to flag for Plan 95).
- **Extends:** Plan 94 › Cinematic-mode video; Plan 11 (depth controls).
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

#### UX-281 — Retouch: brush defaults in Settings, and spots you can move and resize
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** OPEN_ISSUES#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34 (Deferred Slice 4: Retouch row-geometry alignment and optional `editing.retouch.*` defaults); OPEN_ISSUES#spot-removal ("Direct drag-to-move and resize … remain open")
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `RetouchCanvas.swift:269–349` (only the donor handle drags; the spot itself can't move or resize), `LuttySettingsPanel.swift:858` (Brushes covers style brushes only) and Sources (no `editing.retouch` key)
- **Recommendation:** (1) **Defaults.** Split Settings › Editing › Brushes into **Style Brushes** (as today) and **Retouch Brushes**, with default Size, Hardness and Opacity for each tool family (Heal and Clone · Dodge, Burn and Sponge · Smooth, Blur and Sharpen). One **Restore Brush Defaults** resets both. New retouch sessions start from these values, and live Settings changes rebase only untouched parameters, as `StyleBrushDefaults` already does. (2) **One brush block.** `RetouchControls` uses the same single-column Size / Hardness / Feather or Opacity rows as `StyleBrushToolBlock`, in the same order and with the same slider travel, so switching from a Style brush to Retouch moves nothing. (3) **Direct spot editing.** Hovering a placed Spot Heal or Heal/Clone spot shows its ring with a centre handle and an edge handle. Dragging the centre moves the spot and dragging the edge resizes it; ⌥-drag still moves the donor. Arrow keys nudge a selected spot, ⇧ nudges 10 times as far, and Delete removes it. Each gesture is one undo step, such as "Move Spot 3" or "Resize Spot 3". Brush strokes stay non-editable.
- **Parity:** Moves and resizes commit through the existing retouch history and Automation v17 `retouchOperations`. `picture retouch set ID` already takes `--radius`; add `--x/--y` so the CLI can move a spot too. The Settings descriptors (`editing.retouch.*`, `affectsRendering: false`) are reachable through `lutty-cli settings` and stay outside edit history.
- **Extends:** Plans/14-retouch-brushes-NEXT.md; Plans/34-brush-layers-adjustments-ui-overhaul-NEXT.md (Slice 4); Plans/13-spot-removal-LATER.md; UX-066
- **Destination:** [69] `69-picture-tab-UI-NEXT.md`

### [73] `73-audio-and-text-UI-NEXT.md` — Audio and Text: Task-First Controls
*new; takes the UI slices of 22 and 84 (Text).* Items: 10.

#### UX-070 — Audio headers show state
- **Pattern:** UXP-3 What's applied
- **Sources:** G-audio-text-01
- **Severity:** major · **Effort:** S · **Confidence:** verified (`AudioPanel.swift:17-37` sets no `detail:`; `T/ax/complex-audio.txt:70` shows Equalizer collapsed and bare with Voice Boost and a −12 dB bass cut applied. G's neutral glosses "Off"/"Flat" were left out per UXP-3; see exclusions)
- **Recommendation:** Keep the Audio rows and add a UXP-3 header summary to each, in the existing secondary `detail:` slot, with no label prefix, generated from the same `AudioEdits` that already drives reset enablement. Audio sections are edit sections, so each header is **blank at default** and a non-blank header means "changed here". Formats: (1) **Loudness** (renamed from Level, UX-071): `Normalised · Social −14 LUFS · Trim +2.0 dB`, or `Gain −3.0 dB` when Normalise is off. (2) **Equalizer**: the preset name, `Speech Clearer · Modified` once a band moves (UX-072), or `Custom` with no preset. (3) **Cleanup**: `Denoise 50% · Isolate Voice · Rumble 80 Hz`. (4) The track header keeps its title (Stereo Track, Mono Track, Audio Removed) and gains `Muted` or `Left muted` only when not neutral. (5) **Match** stays blank, because its results show in Loudness, Equalizer and Cleanup. Rename its header from `Match` to `Match to Another Clip`. The button inside stays `Match to…` because it opens a sheet (O-18). (6) **Waveform** is a view section and never gets a summary. (7) The **Text Layers** header shows `2 layers`, and is blank when there are none. Header tooltips say what the section does (UX-003), never "Expands this section". The same generator feeds the Audio rail dot and the Edits line (UX-004).
- **Parity:** none (derived read-out, nothing stored). Summaries must update on undo, redo and file switch, and must read the same committed state the CLI reports. Renaming the header keeps the section id `audio.match`.
- **Extends:** no existing plan. It applies the Plan 34 B2 rule 2 `detail:` idiom and UX-004's framework.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-071 — Loudness first, in plain words
- **Pattern:** UXP-1 Disclosure ladder / UXP-8 Glossary and copy style
- **Sources:** G-audio-text-02
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#3-deferred-follow-on-work-from-the-review`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`AudioPanel.swift:172-200` puts Gain first and Normalize second, with Target, note and reading inside `if normalizeLoudness`; the dBTP copy is at `:209-210`; the AX `h=` is empty for Gain and Normalize)
- **Recommendation:** No processing change. (1) Rename the section from `Level` to **Loudness** (id `audio.level` kept) and make it Audio's **starting section** (O-1). Section order becomes Loudness, Cleanup, Equalizer, track, Match to Another Clip, Waveform. (2) **Normalise Loudness** comes first (O-12 spelling). **Target** is always visible, disabled with the reason "Turn on Normalise to choose a target" while Normalise is off, and shows `Automatic · Social · −14 LUFS`. (3) Show the measured reading whenever analysis exists: `Source −22.0 LUFS · would normalise +8.0 dB`, which becomes `normalising` once Normalise is on. Measure in the background, cancellably, and cache the result per file, so opening the tab never blocks. Show `Measuring…` meanwhile. (4) Gain moves below Normalise. Label it `Trim after normalising` when Normalise is on and `Gain` when it is off. (5) Tooltips (O-18): Normalise: "Makes this clip as loud as the target platform expects. Turn off to return to the source level." Gain: "Makes the whole clip louder or quieter. With Normalise on, this nudges the normalised result." (6) Replace the visible dBTP sentence with "Lutty checks the exported file so it doesn't distort." The dBTP figures move to the tooltip. (7) Keep the Automatic default, and keep the note naming the export preset it follows ("Automatic follows your export preset: Instagram Reel uses Social."). Enhance's outcome line uses the same words (UX-028).
- **Parity:** `AudioEdits` storage is unchanged, so recipes, Automation and the CLI loudness fields are untouched, and each toggle or slider gesture stays one undoable edit. Palette targets `.audioGain` and `.normalizeLoudness` stay, and `Level` becomes a palette synonym. Measurement is analysis, not an edit.
- **Extends:** no existing plan. Plan 90 One-Press Enhance uses the same normalise flag, so align its chip wording.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-072 — Equalizer: task presets first, bands one step away
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** G-audio-text-03, L-complex-state-13 (part: EQ preset provenance)
- **Severity:** major · **Effort:** M · **Confidence:** verified (every preset tooltip is "Apply this curve to both channels together", per `T/ax/complex-audio--expanded-p1.txt:81-90` and `AudioPanel.swift:139`; the tile reads `Voice` but AX says `Voice Boost`, `:129`; `AudioEQPreset.matches` needs exact gains, so no tile stays lit after a band moves; `AudioEQPreset.swift` has no bass-cut curve. L-13's optional waveform tint is excluded as visual-only)
- **Recommendation:** Use two levels inside the existing section. (1) The front row holds four task presets, each with a tooltip naming the problem it fixes: **Flat**; **Speech Clearer** (today's Podcast curve), "Lifts voices out of a muddy or boomy recording"; **Less Boomy** (a new bass-cut curve), "Cuts the low rumble and boom that makes rooms and cars sound muddy"; **Brighter** (today's Treble curve). (2) A labelled **Show Bands…** disclosure (Level 2) reveals the five band sliders, a **More Curves** menu, and an **Edit Channels Separately** toggle. More Curves holds Speech Boost (was Voice/Voice Boost), Bass Boost, the genre curves, W and V; it avoids "Preset", which is output-only in the glossary. The toggle defaults off (Both). Mono clips keep hiding it, and the `Mixed` readout stays inside the disclosure. (3) **Provenance.** Once a band moves away from the applied curve, its tile stays outlined and reads `Custom (from Speech Clearer)`, and the header reads `Speech Clearer · Modified` (UX-070). Exact matching can't recover the origin, so store an optional `eqPresetID` that preset-apply sets, band edits keep, and Reset or Flat clears. The fallback, with no schema change, is "nearest curve". (4) Palette and tutorial anchors to band sliders auto-expand Show Bands.
- **Parity:** It is the same `AudioEQPreset.apply` edit, and existing preset IDs are unchanged. **New:** a `lessBoomy` preset ID must join the CLI preset list and recipe schema. `eqPresetID`, if adopted, is a schema addition that must round-trip through recipes, `inspect` output and Automation. Show Bands' open state is a UI preference, outside edit history.
- **Extends:** no existing plan.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-073 — Cleanup in words, with reference points
- **Pattern:** UXP-11 Labels over glyphs / UXP-8 Glossary and copy style
- **Sources:** G-audio-text-04
- **Severity:** major · **Effort:** S · **Confidence:** verified (`AudioPanel.swift:250-258` uses an icon-only `LuttySegments`; AX `h=` is empty at `T/ax/complex-audio--expanded-p1.txt:120-121`; the titled icon+text variant already exists, `EditorControls.swift:363-372`)
- **Recommendation:** Voice is a file-acting control, so per UXP-11 its segments get visible text using the existing icon+text `LuttySegments` variant: **Off | Isolate Voice | Reduce Voice**. Tooltips (O-18): "Isolate Voice: keeps speech and removes steady background noise. Try it for talking in a noisy room." "Reduce Voice: lowers speech and keeps the surroundings." Denoise gets anchors under its track, **Gentle · Balanced · Strong** at about 25, 50 and 75%. Once Denoise is above 0, a one-line hint appears: "Start around 50%. Higher can make speech sound watery." The engine line (`Denoise: RNNoise · Voice: Apple Sound Isolation`) moves into the Cleanup header tooltip, or below the hint. Its AX sentence stays as is. The latency note keeps its current conditional placement. Inside Cleanup the order is Denoise, Voice, then Reduce Rumble (UX-074). The section keeps the name **Cleanup**, kept distinct from the generative **AI Clean Up** (glossary).
- **Parity:** none (`noiseReduction` and `voiceMode` are unchanged; labels only).
- **Extends:** no existing plan. Plan 21 (Stems, LATER) will add a section below Voice, so labelling Voice now sets the precedent.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-074 — The rumble and wind fix on its own
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** G-audio-text-05
- **Severity:** major · **Effort:** S · **Confidence:** verified (`AudioPanel.swift:260` shows the row only `if let highPassHz`; the comment at `:283` says "It has no slider: Match Audio chooses the cutoff"; Clear is an undoable `workspace.edit` at `:296-298`)
- **Recommendation:** Add a permanent **Reduce Rumble** toggle to Cleanup, below Voice. Its tooltip: "Cuts wind, handling and traffic rumble below the cutoff. Turn off or ⌘Z to restore." Turning it on writes a default cutoff, 80 Hz (pick the final value by listening to speech and to music), into the existing `highPassHz` field. Turning it off clears the field. The toggle replaces today's separate × Clear button, so there is one control. While the toggle is on (Level 1), a compact **Cutoff** slider or stepper (20–200 Hz) appears for experts. When Match sets a cutoff, the toggle shows as on with Match's value and a quiet caption, "Set by Match". The Cleanup header summary gains `Rumble 80 Hz` (UX-070), and **Reset Cleanup** keeps clearing it. Keep `Rumble Filter` and `High-pass` as palette synonyms so existing searches still land here.
- **Parity:** The CLI already accepts `highPassHz` (20–200 Hz) in edit recipes (`EditRecipe.swift:398-423`), and the edit goes through `workspace.edit`, so Automation records it. The toggle is one undo step, and the slider is one step per gesture.
- **Extends:** Plan 22 Match Audio owns the Match side (it keeps setting the cutoff). No plan covers the standalone control.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-075 — One mute, one remove, and a useful tray Audio control
- **Pattern:** UXP-10 Command and menu contract / UXP-9 Explain the unavailable
- **Sources:** G-audio-text-06, D-timeline-11
- **Severity:** major · **Effort:** M · **Confidence:** verified (the tray mute has `detail: ""` and an icon that reflects only `muted || removed`, `AudioTimeline.swift:112-131`; mute toggles `grade.audio.muted`, an exported edit, which answers D's open question; Mute and Remove are `.disabled`, not hidden, at `audioChannelCount == 0`; `openAudioTools` only sets `page = .audio`, `WorkspacePlayback.swift:14-17`; the `tray-audio-popover` capture now exists, so G's "missing capture" note is stale)
- **Recommendation:** (1) **One vocabulary.** The tray and the panel both say **Mute Audio**: the panel's `Mute Track` checkbox is renamed, and Mute Left / Mute Right move under a quiet **Channels** sub-row. The tooltip states the scope: "Silences this clip in preview and export. The source file keeps its audio." D's label "Mute in Export" is the alternative. (2) **Remove Audio Track** leaves the prime trash icon beside Delete Shot, so the tray no longer has two different-scope trash cans. It moves into the tray audio context menu (UXP-10), with the tooltip "Exports without an audio track. ⌘Z restores it." Restore stays in the panel. (3) **Three icon states:** plain speaker; speaker with the UXP-3 edited dot when any channel mute, Normalise, EQ or Cleanup is active; slashed when fully muted or removed. A muted waveform dims and reads `Muted`. (4) **Open Audio** opens the tab and reveals Loudness, reusing the palette-jump reveal. If a tray popover is built, it holds only Mute, Normalise and Target, and Denoise, with `More in Audio Tab…`. (5) **No audio track:** per UXP-9, the whole group is replaced by one line, `No audio track`. (6) "Reading audio…" shows progress ("Reading audio 40%…"). (7) Identify the unexplained end-of-clip triangles: either label them, or make them draggable with "Drag to fade out". (8) In Shot Speed, the pitch mode `Mute` reads **Silent**, with the tooltip "Silences this shot's audio only."
- **Parity:** State fields (`muted`, `leftMuted`, `rightMuted`, `removed`) are unchanged, and the badge is derived. Remove keeps its undoable edit and CLI field when moved to a menu. `Silent` is the same pitch-mode value under a new label. Per-shot mute and gain badges wait for Plan 61. Change `AudioTimelineLeadingControls` once and verify both the full and compact trays.
- **Extends:** Plan 62 (audio lane, `NLEAudioItem` effects); Plan 64 (tray rework); Plan 42 (pitch-mode control spec); Plan 61 (per-shot gain, later).
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-076 — Label the two waveforms
- **Pattern:** UXP-13 Preview truth
- **Sources:** G-audio-text-07
- **Severity:** major · **Effort:** M · **Confidence:** verified (the meters are post-processing while the scope and overview draw source peaks, `AudioVisualizer.swift:8`; the visualiser is `allowsHitTesting(false)`, `:43`; the timeline lane flat-lines on quiet surf audio in the captures)
- **Recommendation:** Every readout states its basis (UXP-13). (1) **Captions.** The timeline audio lane gets a small `Source` tag, with the help and AX text "Source waveform: the original recording, before Gain, Normalise and Cleanup." In the inspector's Waveform section, label the scope **Source Waveform** and the meter column **Output**. (2) **Feedback where the edit happens.** Put a compact copy of the existing two-bar output meter (about 13 pt) in Loudness, beside Gain/Trim. It is live during playback and rests at the last peak, so "did my +10 dB do anything?" is answered in the section where the change was made. The full visualiser stays in Waveform. (3) **Quiet clips stay visible.** Give the timeline lane a minimum visible amplitude, using the log-style scaling `AudioVisualizerCanvas.display` already uses (−48 dB floor). Then a quiet clip reads as quiet rather than as "no signal". A processed (post-edit) timeline waveform is not proposed. The `Source` caption keeps the lane honest instead.
- **Parity:** none (display only). Waveforms, meters and captions never render into export or Save Frame, and preview-versus-export pixels are untouched.
- **Extends:** Plan 62 (audio lane rendering, `waveformSamples`). Plan 60 Scopes is picture-only.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-077 — Text starts with the job (Title, Caption, Watermark), previewed
- **Pattern:** UXP-1 Disclosure ladder / UXP-13 Preview truth
- **Sources:** G-audio-text-08
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`TextPanel.swift:46` puts the font chips first; `:289` has `.disabled(overlay == nil)` with no reason; `:301-319` shows a tile click adding a layer at once; the subtitles at `:13-28` describe position only; font tooltips are PostScript names; the Styles hover preview this reuses exists, `StyleTile.swift:76-79`)
- **Recommendation:** Same tiles, same look, reordered and previewed. (1) Rename the section `Text Presets` to **Add Text** (id `text.presets` kept; "Preset" is output-only in the glossary) and make it Text's **starting section** (O-1). Its groups are **Titles**, **Captions & Labels** (was "Text") and **Watermarks**. (2) **Font** moves below the groups. It is enabled only with a selected layer; otherwise one dimmed line reads "Font — add or select text first" (UXP-9). Font tooltips show family names, not PostScript names. (3) Each tile gets a purpose subtitle, with position as the second clause: `Caption — one line, bottom centre`, `Subtitle — dialogue, bottom centre`, `Lower Third — name and role, bottom left`, `Date — capture date, top right`, `Signature — your name, bottom right`, `Copyright — © line, bottom right`, `Proof — large translucent marker`, `Black Card — title on black`, `End Card — closing credit on black`. (4) On pointer hover and on keyboard focus, preview the preset on the current frame with its real default words. This reuses the Styles hover-preview scheduling (UX-016) and is dismissed on leave. A click still adds the layer. (5) Photo and video panels stay identical except for timing chrome (UX-091).
- **Parity:** The hover preview has no side effects: no undo step and no Automation record. It renders as a transient overlay through the same overlay renderer, so preview matches export. Preset IDs, recipes and the CLI (`text presets`, `{"preset":"copyright"}`) are untouched. Re-point tutorial and palette anchors to the renamed section.
- **Extends:** Plan 97, the "Add a title and watermark" workflow (`97-ui-polish-pass-NEXT.md:79`), as acceptance criteria. No plan covers the reorder.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-078 — The words come first once a text layer exists
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** G-audio-text-09, L-complex-state-13 (part: placeholder text)
- **Severity:** critical · **Effort:** M · **Confidence:** verified for G-09 (`T/ax/complex-video-text-layers--expanded-p1.txt` has two layers and no AXTextField in the inspector; the duplicate placement row is at `TextPanel.swift:47,321-341`); plausible for L-13's placeholder pass-through into Export
- **Recommendation:** Keep the popover and menus, and fix the first ten seconds. (1) When a layer is selected (Level 1), an **inline editor** sits at the top of Text Layers, above the list. It holds the content field, **Size**, **Opacity**, three alignment buttons and **Insert Token** (UX-079). The content field uses the same resolved/raw token behaviour as the popover. **Adjust Text…** keeps colour, exact position, Canvas Scale, background, timing and Visible. (2) Right after Add, focus that field with the default words selected, so typing replaces them. (3) Remove the duplicate alignment/position icon row from Add Text. Alignment lives in the inline editor and the menus. (4) Double-clicking text in the preview focuses the inline field when the inspector is visible, and opens the popover when it is hidden (Expand Preview). (5) Replace the long guidance paragraph with one line: "Drag text in the preview to move it; drag a corner to resize. Right-click for more." (6) **Placeholder.** A preset-created layer whose words still equal the preset default shows a `Placeholder` tag in its row. Export preflight lists files that still contain placeholder text (UX-107). (7) The Safe-Zone Guide picker leaves the top of Text Layers; its home and binding are UX-117 (O-11).
- **Parity:** The inline field and the popover share one token state machine (`TextOverlayMenu.swift:329-443`) instead of forking it. Add and the later typing stay separate undo and Automation steps, as today. The Placeholder flag is derived (words compared with preset defaults), with no schema change. Optionally expose it as `placeholder: true` in CLI text output, so agents can check readiness (a new output field).
- **Extends:** Plan 97 "Add a title and watermark" workflow; Plan 59 via UX-107 (preflight). No plan covers the inline editor.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

#### UX-079 — Tokens discoverable; text resets explained
- **Pattern:** UXP-14 Learn in place / UXP-7 Reset and undo grammar
- **Sources:** G-audio-text-12
- **Severity:** minor · **Effort:** S · **Confidence:** verified (the two reset tooltips are in `T/ax/complex-video-text-layers--expanded-p1.txt:76,115` and `TextPanel.swift:65-67,98-100`; the Insert Token menu exists but no captured state mentions tokens)
- **Recommendation:** Copy only. (1) **Signpost tokens.** The Date tile subtitle becomes `Date — capture date · {date}, top right`. The empty Text Layers state reads: "Add a title, caption or watermark above. Text can fill in each file's date, place or name: use Insert Token while editing." **Insert Token** is a labelled button in the inline editor (UX-078), not only a popover menu. (2) **Resets per UXP-7.** The Text Layers header ↺ becomes **Remove All Text Layers**, with the tooltip "Removes every text layer from this file. ⌘Z brings them back." It gets no confirmation dialog and no ellipsis (O-18), because Undo exists. The Add Text ↺ becomes **Reset Text Style**: "Resets the selected layer's font, alignment and position to its preset. ⌘Z restores them." Audio's four reset tooltips list their members and end with the Undo clause, for example "Reset Loudness: Gain to 0 dB and Normalise off. ⌘Z restores it." Match and Waveform correctly have no ↺, because one is an action and the other a view. (3) The disabled Font row carries its reason line (UX-077).
- **Parity:** none (copy only). The Undo labels for these resets follow UX-009 ("Undo Remove All Text Layers").
- **Extends:** Plan 98 Help & Tutorials (token signposting strings). The grammar comes from UX-008.
- **Destination:** [73] `73-audio-and-text-UI-NEXT.md`

### [62] `62-visual-nle-timeline-UI-NEXT.md` — Visual NLE Timeline
*renamed from 62-visual-nle-timeline-NEXT.md; extended; takes UI slices of 30, 42, 54.* Items: 14.

#### UX-080 — Trim by dragging edges and cuts
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** D-timeline-01
- **Severity:** critical · **Effort:** L · **Confidence:** verified (`NLETimelineModel.swift:95` has `canTrim: false` for `.singleClipVideo`; `WorkspaceNLETimeline.swift` has no `onTrimEdge`; `NLETrimHandleView` is never shown in the tray; the Moments lane already drag-resizes, `MomentsLane.swift:438`)
- **Recommendation:** Finish Plan 62 Stage 2 for single clips before Stage 3. (1) Set `canTrim: true` for `.singleClipVideo` and route `trimEdge` to one undoable edit. Dragging an **interior cut** rolls the join: neighbours resize and the total stays constant. Dragging the **outer head or tail** trims the clip ends, with Close Gap (Ripple) deciding whether later material moves (UX-087). During the drag, a live tooltip reads "Shot 2 · 2.40 s → 2.12 s · −7 frames". Edges snap to the playhead, cuts and moments when Magnetic Snapping is on (UX-090). Hovering an edge shows the trim handle and the resize pointer. (2) **Remove Cut** heals a join: click the cut line and press Delete, or right-click and choose Remove Cut. It is distinct from Delete Shot. (3) **Nudge:** with a cut or edge selected and the timeline focused (UX-082), `,` / `.` move it one frame and ⇧ moves it five. With nothing selected, these keys keep stepping frames, and the edge tooltip states the active meaning. (4) The empty-lane hint (UXP-14) reads "Drag the ends to trim · Split (B) to cut · drag a cut to move it" and disappears after the first edit. Split and Delete keep working. Reorder stays off for single clips.
- **Parity:** Undo, Automation and the CLI are mandatory. **New CLI:** a trim command (segment, edge, delta) and `timeline remove-cut`. The edit must compose with Shot Speed, freezes, text and moment remapping and Plan 61's rational-time rules, and preview must match export. The nudge needs a `.timelineSelection` shortcut scope, because `,` and `.` already step frames (Plan 54 notes this).
- **Extends:** Plan 62 §Visual anatomy item 2 ("Hovering an edge highlights trim handles"), the `trimEdge` intent in §Design, and Stage 2 (marked implemented, but the flag is off).
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-081 — Safe, standard timeline gestures
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** D-timeline-02
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`WorkspaceTray.swift:309-318`: double-click calls `deleteTimelineSegment`; `:319-327`: right-click calls `splitTimeline(at:)`; neither is documented. D's fallback of keeping delete behind ⌥-double-click is excluded under UXP-12)
- **Recommendation:** Apply the UXP-12 grammar to the video lane. (1) **Double-click** a shot to select it and zoom the timeline to fit it; at minimum, select it and park the playhead at its start. Double-click never destroys. On a freeze, double-click opens its popover (UX-086). (2) **Right-click** a shot or join to open the canonical shot context menu (UXP-10), generated from the same action list as the toolbar and showing shortcuts: **Split Here (0:03.20)**, **Split at Playhead**, **Shot Speed…**, **Insert Freeze Frame**, **Delete Shot**, **Remove Cut** (on a join), and **Reset Shot Speed**. (3) Right-click on the empty lane or the ruler shows the clip-scope items: Detect Shots, Find Moments…, Reset N Cuts. (4) Delete stays on the toolbar and the Delete key, acting on the named selection (UX-082). (5) Teach the gestures once, in the empty-lane hint and the Split and Delete tooltips. Retire the old bindings outright, with no modifier variant, and update tutorials and Help.
- **Parity:** The menus call the same undoable, Automation-recorded, CLI-mirrored actions; there are no new actions. Freeing right-click removes the conflict with Plan 61's right-click easing menu.
- **Extends:** Plan 42 §Where it lives (right-clicking a segment opens Speed… and the context menu `Insert Freeze Frame`); Plan 97 line 93 (context menus on every segment). Plan 61 line 17 assumes "double-click-to-delete-segment" and must be updated.
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-082 — Every edit names its target
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** D-timeline-03
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the Delete tooltip is "Select a section, then click…", and Speed fell back to "Section at Playhead", `WorkspaceShortcuts.swift:529`; in `complex-video-timeline-edited` the playhead sits on the Shot 2|3 cut with no visible selection although the script pressed Shot 2; the popover names no shot)
- **Recommendation:** Use one selection model. (1) **A persistent selected treatment**, using the existing accent outline and title emphasis, that survives scrubbing. Clicking a shot selects it and moves the playhead to the click point. Ruler and transport scrubbing never clear the selection. (2) **Targeted controls name their target** (UXP-5): a dynamic tooltip "Delete Shot 2 (2.40 s)", the popover title "Shot Speed — Shot 2 (2.00–4.40 s)", and context-menu headers with the shot name and range. With no selection, Delete and Shot Speed are disabled with the reason "Select a shot first", instead of silently retargeting to the playhead shot. Split and Freeze act at the playhead by nature, and say so: "Split at Playhead (0:04.47)". (3) **Boundary rule:** a playhead exactly on a cut targets the incoming, right-hand shot (Plan 61's "incoming wins ties"). Hovering a targeted button highlights its target shot. (4) **A visible keyboard-focus ring** on the timeline makes Delete ownership clear. Escape clears the selection, then the focus. (5) The status confirmation names the target and the undo (UXP-6): "Deleted Shot 2 (2.40 s) — ⌘Z restores it."
- **Parity:** Selection is view state, not undoable. The enablement predicates for Delete and Shot Speed change, and must stay coherent for the Moments, Text and future Keyframe lanes. CLI targeting by segment ID or index is unchanged.
- **Extends:** Plan 62 §Design (`isSelected` on `NLEVideoItem`); Plan 61 (line 9 "Selection determines ownership of Delete"; line 159 "incoming winning ties").
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-083 — One name and unique numbering for timeline pieces
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** D-timeline-04
- **Severity:** major · **Effort:** S · **Confidence:** verified (AX lists both "Shot 4, Freeze Frame 6.81–8.81 s" and "Shot 4, Section 8.81–10.01 s", `ax/complex-video-timeline-edited.txt:52,56`; the menus say Section, Segment and Shot)
- **Recommendation:** Per O-2, **Shot** is the only user-facing noun for a timeline piece, and "Section" is reserved for inspector sections. K's proposal of "Section" is the alternative. Renames: Delete Section → **Delete Shot**; Segment Speed → **Shot Speed…**; the ⋯ menu "Timeline Sections" → **Timeline**; Reset Segment Speed → **Reset Shot Speed**; menu headers read "Shot 2 · 2.00–4.40 s". **A freeze is its own kind and never takes a shot number.** The bar reads "Freeze · 2.0 s", and AX, History and popovers say "Freeze after Shot 3, holds 6.81 s". The shot after a freeze takes the next shot number, which removes the duplicate "Shot 4". A detected origin is an adjective: "Shot 2 · detected". History labels follow suit: "Delete Shot 2", "Insert Freeze after Shot 3", "Set Shot Speed 2× · Shot 2". Old terms (section, segment, clip) stay as palette and Help search synonyms. Shot numbers come from one function shared by the lane, AX, History, the status line and the CLI's human-readable output, so they can't drift.
- **Parity:** Per O-2, CLI and Automation identifiers keep segment/section, and `ShortcutAction` names (`deleteSection`, `openSegmentSpeed`) are unchanged; only display names change. CLI human-readable output may say "shot"; JSON keys don't change. Update palette keywords, tutorials and Help.
- **Extends:** no existing plan. Plans 42, 61 and 62 mix the terms, and their text should adopt "Shot".
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-084 — Effect badges show differences, not repeats
- **Pattern:** UXP-3 What's applied
- **Sources:** D-timeline-05, L-complex-state-08
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#workstream-3c-visual-nle-timeline-plan-62-stages-12`, `plan62-visual-anatomy-4`
- **Severity:** major · **Effort:** M · **Confidence:** verified for the chips (`crops/complex-video-timeline-edited--tray.png` shows `STY STY ADJ MSK +2` repeated per shot, varying "Show N more…" counts, and two "Brush" pills when zoomed). D's "2× badge unreadable at Fit" is untested, because the capture never applied 2× (shot durations total 8 s plus a 2 s freeze). L-08's renumbering of freezes is overridden by O-2 (UX-083).
- **Recommendation:** Per O-8, keep the strip and change the policy. (1) **File-wide effects appear once**, as a leading cluster at the lane head: `Teal & Amber · Ethereal mask · Adjustment mask`. L-08's separate slim global-effects lane is the alternative. (2) **Per-shot badges show only per-shot differences**, ranked and never overflowed: time first (`2×`, `0.5×`, `Freeze`, the ramp sparkline), then shot grade or match, per-shot picture overrides and muted audio. An empty strip means "no difference from the file". (3) **No bare codes.** The minimum is an icon plus a two- or three-word label; otherwise badges group by category with counts ("Styles 2 · Mask · Crop"). At Fit, the lane head shows one `6 effects` chip, and any overflow is one lane-level `+3` that opens Style Layers. Labels are stable across zoom: zooming adds badges and never renames them. (4) Brushes are named by owner (`Ethereal mask`, `Adjustment mask`) everywhere, including AX. (5) Hover shows clickability (pointer and highlight). Click jumps to the owning section. **Bypass** sits in the badge's right-click menu (UXP-10), with ⌥-click as the accelerator. Keep VoiceOver "Show all N effects".
- **Parity:** Badges are projections. Bypass stays one undo step per layer. CLI `timeline inspect` keeps its badge list; optionally add `scope: file|shot` (a new output field). Unify and Composite don't inherit single-clip summarisation.
- **Extends:** Plan 62 §Visual anatomy item 4, "Visible Applied Effects Strip / Badges on Every Clip", which O-8 replaces; Stage 2 strip and overflow. Plan 30 (per-shot grading) is why file-wide and per-shot must differ.
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-085 — Shot Speed: a named popover tied to its shot
- **Pattern:** UXP-5 Scope and target grammar / UXP-8 Glossary and copy style
- **Sources:** D-timeline-06
- **Severity:** major · **Effort:** M · **Confidence:** verified (the popover title is "Segment Speed", `SegmentSpeedPopover.swift:113`; there are two resets, a slider ↺ and "Reset 1×" at `:331`; the AX slider reads `v=0` at 1×; the retime-overlays row is conditional, `:94-95`). Excluded: pitch disabled without audio is already built (`:218`). The "floats outside the window" observation may be a capture-compositing artefact.
- **Recommendation:** (1) **Two speeds, two names** (glossary). The transport control is **Preview Speed** (UX-027), and the timeline button is **Shot Speed**, with the tooltip "Changes how fast this shot plays in the exported video." (2) **Title with target and state:** "Shot Speed — Shot 2 (2.00–4.40 s) · 1×". An active ramp is named in the header ("Ramp: Pulse Slow-Mo") and on the shot badge. The Speed Ramp disclosure shows its state (`Speed Ramp · Off`) and pre-expands only when a ramp is active. (3) **Stable layout (UXP-9).** The Audio pitch row carries "No audio track" as its own disabled reason, instead of a separate note below it. **Retime overlays with clip** is always present, disabled with "No timed text" when inapplicable. The pitch value `Mute` reads **Silent** (UX-075). (4) **One reset:** keep **Reset to 1×** and remove the slider's duplicate ↺ (UXP-7, one idiom per surface). Fix the AX slider value to report the multiplier ("1.00×"). (5) The ⋯ menu's speed and ramp submenus collapse to one **Shot Speed…** item (UX-088). (6) Anchor the popover to the selected shot, falling back to the Shot Speed button.
- **Parity:** Retime actions, undo and the CLI are untouched. History reads "Set Shot Speed 2× · Shot 2". The AX value fix is accessibility only.
- **Extends:** Plan 42 §Anchored Segment Speed Popover and §Control specification (Speed button tooltip, retime-overlays row); Plan 62 §Visual anatomy item 4 (Time badges).
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-086 — Freeze frames: adjustable and removable
- **Pattern:** UXP-12 Gesture grammar / UXP-7 Reset and undo grammar
- **Sources:** D-timeline-07
- **Severity:** minor · **Effort:** S · **Confidence:** verified, but the premise is overstated, so it is downgraded from major. `FreezeFramePopover` (`SegmentSpeedPopover.swift:599-660`) already offers Hold Duration (0.1–60 s) and Remove. A new freeze is already selected on insert (`WorkspaceTimelineRetime.swift:372`). ⋯ already has "Remove Selected Freeze Frame" (`TimelineEditor.swift:365-368`). The default length is a preference (`timeline.freezeFrame.defaultSeconds`). The gap is discoverability, and the built parts are excluded.
- **Recommendation:** Advertise what exists. (1) **Name the way back.** The status after insert reads "Added Freeze · 2.0 s after Shot 3 — double-click it to change its length; Delete removes it" (UXP-6). It no longer says "Undo to remove it". (2) **The button tells the truth.** With a freeze selected, the Shot Speed button's title and tooltip become **Freeze Length…**, and double-clicking the freeze opens the same popover (UX-081). The popover is titled "Freeze · after Shot 3", and its button reads **Remove Freeze**. The Delete key on a selected freeze does the same. (3) **Remembered length.** The snowflake inserts the last-used length. Changing a freeze's Hold Duration writes the existing default-length preference, and the snowflake tooltip shows the current value ("Insert a 3.0 s freeze at the playhead (⇧F)"). In ⋯ and the context menu, one **Insert Freeze Frame** item with a length submenu replaces today's two entries. (4) **Label once.** The bar reads `Freeze · 2.0 s` instead of repeating 2.00s, with the held frame in the tooltip and AX ("holds 6.81 s"). The audio-lane span under it reads `Silent`. (5) Once UX-080 lands, dragging a freeze's edge changes its length.
- **Parity:** The remembered length is a preference, outside edit history. Automation records the explicit length (`insertFreezeFrame(seconds:)`), and CLI freeze-length parity is kept. History: "Insert Freeze after Shot 3", "Change Freeze Length", "Remove Freeze".
- **Extends:** Plan 42 §Freeze Frame Popover (built), §Shortcuts (`⇧F`) and §History labels ("Change Freeze Duration").
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-087 — Ripple explained; the consequence of Delete previewed
- **Pattern:** UXP-8 Glossary and copy style / UXP-13 Preview truth
- **Sources:** D-timeline-08
- **Severity:** major · **Effort:** M · **Confidence:** verified (the "Ripple" checkbox sits at the far right of the video lane, `TimelineEditor.swift:217`, far from Delete on the left; tooltip "Close the gap after deleting a section…"; Settings key `editing.timeline.rippleDelete`, `LuttySettings.swift:410`)
- **Recommendation:** (1) The default stays on. Rename the toggle **Close Gap (Ripple)** (glossary) and move it beside Delete Shot, at Level 1: it appears once there is a cut, when Delete becomes meaningful. Keep "Ripple" as a palette and shortcut keyword. (2) **The Delete tooltip previews the outcome:** "Delete Shot 2 and close the gap — everything after moves 2.40 s earlier", or, with the toggle off, "Delete Shot 2 and leave a 2.40 s black, silent gap". (3) **A retained gap looks like a gap.** It renders as an empty, hatched span labelled `Gap · 2.40 s`, selectable, with **Close Gap** on its context menu and on Delete. Today it looks like a bug. (4) **State overlay behaviour where the edit happens.** The same tooltip adds "Text and Moments after this point move with the footage" (Plan 61 remapping). The status confirmation names what moved: "Deleted Shot 2; later shots moved 2.40 s earlier — ⌘Z restores it."
- **Parity:** **New action:** Close Gap is undoable, needs a CLI command (for example `timeline close-gap`) and must be recorded by Automation. Ripple stays a preference, outside edit history. Gap rendering is view only and must match export (black, silent).
- **Extends:** Plan 42 §Timeline lane mockup (`[✓ Ripple]`); Plan 61 §Interaction with timeline edits, speed, and transitions (Retained Gap and Ripple Delete rows).
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-088 — Prune the timeline ⋯ menu
- **Pattern:** UXP-10 Command and menu contract
- **Sources:** D-timeline-09
- **Severity:** major · **Effort:** S · **Confidence:** verified (`menus/tray-menus--timeline-sections.txt` has about 25 items mixing shot, lane, clip and view scope, a third copy of Moments and Set as Reel Cover; Split and Delete are absent; five items are disabled without reasons; the button `h=` is empty)
- **Recommendation:** The ⋯ menu holds secondary, clip- and view-scope actions only (UXP-10). (1) Retitle it **Timeline** (UX-083), with the contents **Detect Shots**, **Find Moments…**, **Reset 3 Cuts** (with a live count; undoable, so no confirmation and no ellipsis per O-18) and **Magnetic Snapping** (✓ when on). Drop Zoom In/Out/Fit, which have buttons. (2) **Shot-scope items move** to the shot context menu and toolbar (UX-081): Split, Shot Speed…, Insert Freeze Frame, Delete Shot, Remove Cut. One **Shot Speed…** item replaces the Speed and Speed Ramp submenus. (3) **Moments live in exactly two places:** the transport Moments menu (workflow) and the Moments lane context menu (per moment). (4) Remove **Set as Reel Cover**; it stays in the Save Frame menu. (5) Disabled items carry their reason in parentheses ("Keep Only Moments (no moments yet)") or are hidden when meaningless, per UXP-9. (6) Show shortcuts for Split (B), Delete, Freeze (⇧F), Shot Speed and Detect Shots, with a ✓ on current toggles. (7) The button tooltip reads "More Timeline Actions: detect shots, find moments and reset cuts."
- **Parity:** none (no new actions). Palette and CLI names are unchanged, and the old menu paths become palette keywords.
- **Extends:** no existing plan. Plan 61 (line 9) would move contextual actions into this menu when width is limited; it must follow the secondary-only rule.
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-089 — Lanes with a stable layout and one interaction rule
- **Pattern:** UXP-12 Gesture grammar / UXP-14 Learn in place
- **Sources:** D-timeline-10
- **Also from plans / OPEN_ISSUES:** `plan62-stage4`
- **Severity:** major · **Effort:** M · **Confidence:** verified (in the edited capture the Moments and Text lanes insert above Video and push the edit buttons down, and audio buttons shrink from 32 to 26 pt; the right rails show "1 ‹ ›" and a bare "2"; "Aa Text" leaves for the Text tab; the Text lane is click-only, `WorkspaceNLETimeline.swift:183`)
- **Recommendation:** (1) **Stable positions.** Reserve lane-header space so the Video and Audio button rows never move when the Moments or Text lanes appear. Pin each button row to its own lane and animate lane height. (2) **One header grammar** for every lane: the name as text (Moments, Text, Video, Audio), a count with its noun ("1 moment", "2 titles"), and one **+** add action where it fits (**Add Moment**, **Add Text**). The add action stays in the timeline: it creates the object selected at the playhead, and the inspector follows. (3) **One gesture rule** (UXP-12) on every lane: click selects; drag the body to move (moments and text); drag an edge to resize; right-click opens the object's menu; Delete deletes the named object ("Delete Moment", "Delete Title 'Name'"). Video shots don't move, and the body tooltip says so: "Shots stay in order; drag an edge to trim." Text-lane specifics are in UX-091. (4) **The empty Moments lane teaches** (UXP-14): "Moments mark the parts to keep. Find Moments suggests them; M adds one around the playhead (2 s before, 3 s after)." This defines "Moment" before Keep Only Moments uses it. (5) Audio lane selection is out of scope.
- **Parity:** Add actions are existing undoable, Automation-recorded actions. Moment and text drags must stay undoable, CLI-visible and within Plan 61's remap rules. Reserving layout is view only. The future Keyframe Lane adopts the same rules.
- **Extends:** Plan 62 §Visual anatomy item 5 (Conditional Multi-Lane Visibility); Plan 54 §Timeline lane (click, drag-end and right-click model) and §Controls (`M`, default range); Plan 61 (Keyframe Lane).
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-090 — Timeline navigation chrome and the hidden-edits trace
- **Pattern:** UXP-3 What's applied
- **Sources:** D-timeline-12 (part: hit targets, Fit label, snapping, hidden-edits trace; the clocks and timecode part is in UX-027)
- **Also from plans / OPEN_ISSUES:** `plan62-visual-anatomy-1`
- **Severity:** minor · **Effort:** S · **Confidence:** verified (Zoom Out / Fit / Zoom In are 16×15 / 26×15 / 16×15 pt; Fit's value becomes "1.8×" when zoomed, `ax/complex-video-timeline-zoomed.txt:26`; joins are 1 pt wide). D's "Undo mislabel" sub-claim is excluded: the status line was stale, which UX-006 covers.
- **Recommendation:** (1) **Hit targets.** Enlarge the zoom, snap and join hit targets to normal tray control size. Glyphs stay unchanged, and joins get at least 8 pt of invisible padding either side. (2) **Fit always says "Fit".** The current magnification is adjacent static text ("180%"), not the button's value, so it can't be confused with a 1.8× Shot Speed. (3) **Snapping applies where people expect it.** Extend Magnetic Snapping to split, trim (UX-080) and moment edges, with the tooltip "Snaps the playhead and edits to cuts, moments, overlays and beats". If that's not done, rename it **Snap Playhead**. (4) **A hidden-edits trace.** When the timeline lanes are hidden but the clip has timeline edits, the shared tray keeps one line: "Timeline hidden · 3 cuts · 1 freeze · 10.0 s edited — Show". Show restores the lanes. It is not shown for photos. This is the timeline's applied-state read-out (UXP-3), so a user who hides the timeline and exports isn't surprised. Naming the same last action in History, Undo and the status line is UX-006 and UX-009.
- **Parity:** none for chrome and the trace (view and navigation only). Snapping during trims changes where an edit lands, but snapping is a preference, and the edits stay undoable.
- **Extends:** Plan 62 §Visual anatomy item 1 (zoom, Fit to View, magnetic snapping); Plan 64 (Timeline toggle routing under Record), so the trace lives in the shared tray.
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-091 — Titles on the timeline
- **Pattern:** UXP-3 What's applied / UXP-12 Gesture grammar
- **Sources:** G-audio-text-10, L-complex-state-13 (part: text timing and overlap)
- **Severity:** major · **Effort:** M · **Confidence:** plausible. A Text lane does exist when overlays exist (`SingleClipNLEAdapter.swift:285-296`, and D's edited capture). G's "titles don't appear on the timeline" is therefore disputed and excluded. Verified: the bars are click-only (`WorkspaceNLETimeline.swift:183`), overlapping bars share one row (`ax/complex-video-timeline-edited.txt:41-42`), and layer rows carry no timing.
- **Recommendation:** (1) **Rows show timing.** On video, each Text layer row shows its range in secondary text: `0:00–0:03`, or `Throughout`. Photos show nothing and have no Timing menu, as today. (2) **After adding a video title,** the inline editor (UX-078) reads "Shows 0:00–0:03 · from the playhead", with a one-tap **Show Throughout**, so it's clear that titles default to a few seconds while captions run throughout. (3) **Text bars follow UXP-12** (UX-089): drag the body to move, drag an edge to retime (reusing UX-080's edge handling), and right-click for the text layer menu (Start at Playhead, End at Playhead, Show Throughout, Adjust Text…, Remove). Delete removes "Title 'Name'". (4) **Overlaps stay legible.** Bars that overlap in time stack into two sub-rows, or into a "2 titles here" cluster that expands on selection or zoom. (5) **A spatial overlap warning** appears on the row when two visible overlays intersect on the frame at the playhead; clicking it opens Adjust Text… to nudge one.
- **Parity:** A text drag or retime is one undoable, Automation-recorded edit, exposed through the CLI's existing overlay start/end fields. Check that a text retime command exists, and add one if not. It must honour Plan 42's "Retime overlays with clip" and Plan 61's edited-time remap. Row timing and warnings are derived.
- **Extends:** Plan 62 §Visual anatomy (Text lane) and Stage 2; Plan 61 §Interaction with timeline edits (text overlays remap); Plan 42 §Overlay & caption retiming.
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-243 — Timeline height on small screens: compact lanes and Expand Timeline
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** plan62-risks-2 (visual density in a 340–420 pt tray), plan62-visual-anatomy-5 (narrow/compact height mode)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in `Plans/62` status line and `OPEN_ISSUES.md` Workstream 3C (compact mode is specified but its live check at 1120×740 is still open)
- **Recommendation:** Give the shared timeline two heights, chosen by the window and overridable by the user, so a 13-inch screen keeps a usable preview. (1) **Compact** is the default when the window is shorter than about 800 pt. Lanes drop to their minimum height: one-line Moments and Text lanes, a filmstrip one thumbnail tall, and a waveform without the gain envelope. Effect badges collapse to UX-084's lane-head summary. (2) **Standard** is today's height. (3) A labelled **Expand Timeline** button at the right end of the timeline toolbar toggles between them, as a view control with its tooltip "Taller lanes — the preview gets smaller". Double-clicking a lane header does the same. (4) When lanes are hidden entirely, UX-090's hidden-edits trace applies. (5) The choice is remembered per window size class as a layout preference, and Reset UI clears it. Lane order and positions stay stable across both heights (UX-089), so nothing moves under the pointer when the height changes.
- **Parity:** None (view/navigation only). The height is a `LayoutPreferences` value, reported by `view layout` as `timelineHeightClass` alongside the existing lanes flag. It is not in edit history or Automation.
- **Extends:** Plan 62 › Visual anatomy 5 and Risks 2; Plan 57 (tray geometry).
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

#### UX-283 — Suggested cuts: a sensitivity choice and a next step when none are found
- **Pattern:** UXP-9 Explain the unavailable
- **Sources:** OPEN_ISSUES#shot-detection ("Per-shot grades, dissolve and Vision scoring, sensitivity controls and optional model downloads remain open"; part: sensitivity only)
- **Severity:** minor · **Effort:** S · **Confidence:** issue-sourced; status checked in `ShotSuggestionViews.swift:87–130` (Detect, Accept and Dismiss only) against `CLI.md:139` (`shots detect --sensitivity low|balanced|high` already exists, so the app is behind the CLI)
- **Recommendation:** Build the review state Plan 30 specifies. (1) While suggestions are pending, a floating review pill above the timeline reads "4 cuts found · Accept All · Dismiss". Its ⋯ popover holds **Sensitivity: Low | Balanced | High** (default Balanced). Changing it re-thresholds the cached scores instantly, without rescanning, and the ticks update in place. (2) When nothing is found, an inline message replaces the silent empty result: "No shot changes found. Try High sensitivity or split by hand (B)", with a **High Sensitivity** link. (3) Accepting names its result in the shot vocabulary (O-2): "Split into 5 shots". The suggestions remain session-only and are never numbered as shots until accepted. The Timeline ⋯ menu keeps Detect Cuts and the Accept/Dismiss items, and the pill disappears when suggestions are cleared.
- **Parity:** Sensitivity is a session view parameter, so it is not undoable or recorded. Accepting is already one undoable timeline edit. The app's three levels map exactly onto the CLI's `--sensitivity`. Plan 30's Automation `detectShots(sensitivity:)` step should record the level used when detection runs inside a workflow.
- **Extends:** Plans/30-shot-detection-and-per-shot-grading.md (Ready state, lines 95 and 120); UX-082, UX-083
- **Destination:** [62] `62-visual-nle-timeline-UI-NEXT.md`

### [74] `74-export-and-batch-UI-NEXT.md` — Export and Batch
*new; takes the UI slices of 59, 85, 86, 87, 88.* Items: 16.

#### UX-096 — Batch and Export say what will happen before you open anything
- **Pattern:** UXP-2 Primary action header / UXP-3 What's applied
- **Sources:** I-batch-export-01
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#workstream-g-local-first-instagram-workflow-plans-8488`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (every header bare in `ax/video-batch.txt`, `ax/video-export.txt`; even `ax/complex-batch-selection--expanded-p1.txt` with 3 selected shows `Selection` without a count; `BatchPanel.swift:35-56` and `ExportPanel.swift:234-292` pass no `detail:`)
- **Recommendation:** Make collapsed Batch and Export answer "which files, which preset, where to?". (1) Header summaries in the existing `detail:` slot. These are configuration sections, so they always show a value (UXP-3): Batch › Selection "3 selected · 6 shown"; Apply "Enhance"; Audio "2 selected videos"; Batch › Export "Photos → Web Crisp 2048 · Videos → YouTube 1080p", or the Set or Carousel name; Export Presets "Instagram Feed 4:5"; Export Sets "Video + Vertical + Poster"; Output Settings "Current file · Beside source, in export/". Truncate in the middle; the full text goes in the tooltip. (2) Starting section (UXP-1, O-1): Batch opens Selection while the selection is empty, and Export opens Export Presets. Later choices are remembered; Reset UI returns here. (3) A pinned primary action header above every disclosure (UXP-2). On Export: **Export** + "Feed 4:5 · Current file · Beside source, in export/". On Batch: **Apply to 3** + "Enhance on 3 selected files", then a second line, "Export 3: Photos (1) → Web Crisp 2048 · Videos (2) → YouTube 1080p · export-batch/ beside each source", with its **Export 3** button. A blocked header gives its reason as a link to the fixing section ("Select files first — Selection"). All text comes from the same plan as CLI `export plan` (preset, jobs, skips), so app and CLI cannot disagree. Workflows is UX-108.
- **Parity:** None to edits: summaries and headers are read-only. Section open state is a UI preference outside edit history. Text reuses the `export plan` output, so CLI wording and app wording come from one source. Tutorial targets and section IDs are unchanged.
- **Extends:** Plan 59 › Experience › Where it lives (Export and Batch › Export surfaces); Plan 55 › Apply commits; Export exports (the section model). Neither plans summaries or a pinned header.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-097 — One export decision, one Export button
- **Pattern:** UXP-2 Primary action header
- **Sources:** I-batch-export-02
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`ExportPanel.swift:234-292` order: Presets → Sets → Output Settings with Safe-Zone :252, framing :254, scope :255, destination, privacy, Save as Preset → Post Notes → deliver; Export Set button is prominent on p1). I-02(b)'s placement is superseded by UXP-2 (see exclusions).
- **Recommendation:** Keep every section and both export actions, but put the single-preset path in task order with one unmissable button. (1) The prominent **Export** button lives in the pinned header (UX-096), so it is visible in every expanded state. **Quick Export** sits beside it at secondary weight, labelled with its payload (UX-105). This replaces I-02(b)'s "move the deliver section below Output Settings"; the top pin is the framework choice. The old `export.deliver` section is retired, and its palette and tutorial target points at the header. (2) The tab's order below the header becomes Export Presets → Output Settings → Export Sets → Post Notes → Export Queue. (3) Output Settings opens with the output frame/format readout, then **Export which files** (UX-098) and **Destination** (UX-102), then the Framing group (UX-101), then format details, privacy and Save as Preset (UX-106). (4) Export Sets is Level 2. It starts collapsed until the user has exported a set. Its first line says "Exports every preset in the set; the preset chosen above is not used", and its button reads **Export Set (3 outputs)** so it can't be mistaken for Export. (5) Don't merge the two actions. Tutorial targets (`exportScope`, `export`) and palette section jumps follow the move.
- **Parity:** No operation changes. `export run` and set export stay distinct in the app, Automation and the CLI. Section IDs are unchanged, and `export.deliver` stays an alias target.
- **Extends:** Plan 59 › Experience › Where it lives (Export inspector); no plan sets this order.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-098 — Export scope visible, with counts
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** I-batch-export-03
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`menus/video-export--expanded-p1--media-scope.txt` lists 4 rows without counts and with empty `h=`; enum labels are at `ExportPanel.swift:161-167`; the picker is at :255-264; counts source `exportScopedURLs(for:)` is at `WorkspaceInstagram.swift:20-27`)
- **Recommendation:** Rename "Media scope" to **Export which files**, move it to the top of Output Settings (UX-097), and make each row count itself using the UXP-5 words: **Current file** · **Selected files (3)** · **Shown files (4 of 6)** · **Picked files (2)**. I-03 proposed "Shown by filter"; the glossary's "Shown" wins. Whole folder is not offered, because the CLI has no such scope. Rows with a count of zero are disabled with an inline reason (UXP-9): "Selected files (0) — select files in the tray, or open Batch". Counts and the export both come from `exportScopedURLs(for:)`, so they cannot disagree. When the scope is not Current file: (1) the pinned consequence line names it: "Export · Feed 4:5 · Selected files (3) · Beside each source, in export/"; (2) a persistent line sits under the picker: "Exports 3 files with Feed 4:5. For separate photo and video presets, use Batch › Export.", with a **Go to Batch** jump; (3) the existing partial-skip notice moves directly under the picker. In Batch › Export the mirror line reads "Exports the selected files. To export one file with framing and captions, use the Export tab." The status line's idle scope read-out (UX-007) shows the same count.
- **Parity:** CLI `--scope current|selection|filtered|picked` is unchanged; only UI labels change. CLI human-readable output may adopt the same words. The scope is an existing export setting, so no new recorded state is added.
- **Extends:** Plan 55 › One selection / One library filter (left Export's scopes unlabelled); Plan 59 doesn't cover scope.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-099 — Presets distinguishable without hovering
- **Pattern:** UXP-15 Destination-first output
- **Sources:** I-batch-export-04
- **Also from plans / OPEN_ISSUES:** `plan59-risks-1`, `plan87-risks-1`
- **Severity:** major · **Effort:** M · **Confidence:** verified, partly implemented (`ax/video-export--expanded-p1.txt:73-78`: Reel and Shorts both read `1080 × 1920 · 60 fps`, Story `1080 × 1920 · MP4`, WhatsApp already `1280 px · ≤ 16 MB`; the already-shown parts are excluded)
- **Recommendation:** Lead each tile's second line with the attribute that tells neighbours apart, keeping the two-line tile and moving exact dimensions to the tooltip's first line: Instagram Reel "9:16 · up to 60 fps · HDR option", Instagram Story "9:16 · 30 fps · photo or video", Shorts / TikTok "9:16 · high bitrate", WhatsApp 480p "480p · longer clips · ≤16 MB", Web Email "≤500 KB", Print "300 DPI · auto orientation". Today Reel and Shorts are identical (`1080 × 1920 · 60 fps`), and that is the real confusion. Batch's grouped preset menus, which show names only, gain the same subtitle after each name. (1) A **Recent** row holds the last two presets used, including Quick Export's, and appears only after the first successful export (Level 1). It sits above Social & Messaging; I-04 put it atop Custom & Saved, but the top is where it saves the scroll. (2) Take Plan 59's open alternative for Print: one **Print (300 DPI)** tile plus a **Print Size** picker (4×6 | 5×7 | 8×10 | A4) in Output Settings, mapped to the four existing print preset IDs, which shortens the photo grid from 18 tiles to 15. (3) The existing category headers (Masters & HDR, Custom & Saved) stay as visible jump points, so the bottom groups are found without scrolling blind.
- **Parity:** Preset IDs, `export presets` JSON and Automation steps are unchanged. The Print Size picker writes the existing preset ID, which is what Automation records and the CLI accepts. Recent is a preference outside edit history.
- **Extends:** Plan 59 › Risks and open questions §1 (grid scrolling; compact Print Size picker); Plan 59 › Curated Photo Export Preset Library.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-100 — Photo | Video means the same thing in Batch and Export
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** I-batch-export-05
- **Also from plans / OPEN_ISSUES:** `plan59-where-it-lives`
- **Severity:** major · **Effort:** S · **Confidence:** verified, with nuance (default `batchExportMediaMode = .photo`, `Workspace.swift:1107`; auto-follow only for single-kind selections, `WorkspaceExportPresets.swift:381-389`; dual summary only when both counts > 0, `ExportPresetViews.swift:566`; `ax/complex-batch-selection--expanded-p1.txt` shows "1 photo · 2 videos" and the dual lines once mixed). The existing auto-follow and Poster Frame subtitle are noted as implemented.
- **Recommendation:** In Batch, show both live presets at all times instead of presenting them as alternatives. (1) Above the Photo | Video segments, show an always-visible two-line summary, "Photos → Web Crisp 2048" and "Videos → YouTube 1080p". It shows at 0 selected, and gains counts once there is a selection ("Photos (1) → …"). Clicking a line selects its segment. (2) Label the segments **Preset to edit:** in Batch. Export's switch stays an unlabelled filter that follows the current file, as built. (3) When the selection is empty, default the segment to the current file's kind; for a mixed selection, default to the majority kind. This extends the existing single-kind auto-follow rather than replacing it, and an explicit click still pins the choice. (4) Dual presets (Feed 4:5, Story, WhatsApp) carry "(photo + video)" once in Batch's grouped menu, so users learn that one choice covers both kinds. (5) Keep the "1 photo · 2 videos" count beside the segments, and keep the button's existing "Export 3" label with its tooltip "Queue 1 photo through … and 2 videos through …" (fix the "1 photos" plural). Poster Frame's subtitle already reads "JPEG / PNG still", so leave it. Export Set and Carousel modes keep their own summaries in the header (UX-096).
- **Parity:** No CLI change (`export batch` routing is unchanged). The segment and its default are UI state. `batchMixedSummary` is reused.
- **Extends:** Plan 59 › Experience › Where it lives (Batch › Export split, Stage 2); the default and the always-on summary aren't covered.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-101 — A framing contract and preview for Export and Batch
- **Pattern:** UXP-15 Destination-first output / UXP-13 Preview truth
- **Sources:** I-batch-export-06 (part: grouping, labels, Batch preview; not the safe-zone home, which is UX-117, nor the export-frame stage label, which is UX-005)
- **Severity:** major · **Effort:** M · **Confidence:** verified (`ExportPanel.swift:422-457`: Fill and its colour/matte rows exist only under Keep Crop, and Framing is removed entirely while `isCarouselSplitActive`; `shots/video-batch.png` shows the source full-bleed). I-06's "Batch breaks preview = export" is overstated: Batch previews the edit correctly, so it lacks a feature rather than rendering wrongly. The per-preset Safe-Zone default is excluded.
- **Recommendation:** Make Export's framing one visible contract and give Batch the same proof. (1) Group the framing controls under one **Framing** subheading in Output Settings, below scope and destination (UX-097), in this order: the shape picker, its backdrop options, the shared Safe-Zone Guide control (UX-117), then Carousel split (photos) or Reel Cover (video). (2) Merge Framing and Fill into one picker, **When shapes differ**, using the glossary values (UX-001): **Fill Frame (crop)** (was Crop to Preset), **Fit Whole Picture** (Keep Crop + Colour, with its colour well), **Blurred Backdrop** (Keep Crop + Blur) and **Matte Colour** (Keep Crop + Matte, with border width and colour). Each value gets a plain-outcome help line ("Solid bars", "Blurred copy of the picture", "Border frame"), and "Black pads a custom JPEG…" moves to Custom. (3) Controls never vanish without trace (UXP-9): while Carousel split owns framing, a disabled row reads "Framing is set by Carousel split". (4) **Edit Crop in Picture →** sits beside the picker and opens Picture's explicit crop entry (UX-059). (5) The Export preview carries UX-005's passive stage label ("Export preview · Feed 4:5 · 1080 × 1350 · padded"). (6) In Batch, whenever Batch › Export is open, the stage shows the current file's export frame through the same `exportPreviewPlan` path, labelled "Export preview · current file, 1 of 3 selected".
- **Parity:** The preview reuses `exportPreviewPlan` (`Viewer.swift`), with no second renderer. The merged picker relabels the existing `exportAspect`/`exportFill` values, so CLI flags and Automation steps are unchanged; CLI help text adopts the display words. Labels never render into export.
- **Extends:** Plan 87 (preflight; not grouping); Plan 85 › Controls (Carousel split); Plan 86 › Reel Cover selection & export; Plan 84 for the guide (UX-117).
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-102 — Destination visible, with an example filename
- **Pattern:** UXP-15 Destination-first output
- **Sources:** I-batch-export-07
- **Severity:** major · **Effort:** S · **Confidence:** verified (`ExportPanel.swift:527-553`: "Each source's export folder" and `.truncationMode(.head)`; `WorkspaceExport.swift:61-67`: `export/` vs `export-batch/` beside the source, and Documents only for bundled example files)
- **Recommendation:** Use one destination phrasing everywhere: Export, Batch, Quick Export's caption and the pinned consequence line (UX-096). Unify's export rows (UX-045) and Record's Save To (UX-114) should match. With no folder chosen, it reads "Beside each source, in export/" (Batch: "…in export-batch/"). With a folder chosen, it reads "Folder: Deliveries (…/Client A)", with the full path in the tooltip; this replaces the head-truncated absolute path. Bundled examples say why they differ: "Documents/export/ (examples live inside the app)". (1) Under Destination in both tabs, add one example line generated from the first job of `export plan`: "e.g. Pacific-Ocean-Stereo_feed-4x5.mp4". For multi-file scopes or Sets it reads "3 files, e.g. …". Follow it with the true collision rule, for example "Existing files are kept; new files get a suffix", wording confirmed against the export writer before shipping. (2) Batch gains an explicit read-only row, "Destination: export-batch/ beside each source (fixed for Batch)", so the missing Choose Folder stops reading as an oversight. A future folder choice would slot into that row and needs `export batch` CLI support. (3) Destination sits directly under Export which files at the top of Output Settings (UX-097).
- **Parity:** No behaviour change. The filename example must come from the real plan, including `user:` preset sanitisation, so it matches CLI output names. A Batch folder option would need a new `export batch` CLI flag.
- **Extends:** no existing plan
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-103 — One Apply-to-selection family
- **Pattern:** UXP-5 Scope and target grammar / UXP-11 Labels over glyphs
- **Sources:** I-batch-export-08 (parts a and c; part b, Enhance's live summary, is in UX-028)
- **Severity:** major · **Effort:** S · **Confidence:** verified (`ax/video-batch--expanded-p1.txt:85-90`: four segments with empty `h=`; `ax/complex-batch-selection--expanded-p1.txt:91`: "Apply to 3", tooltip "…One Undo restores them all")
- **Recommendation:** Make Batch's three committing sections read as one family, and label the picker. (1) Give the four Apply kinds permanent text labels (UXP-11 names this icon-only picker): **Enhance · Copied Edits · Recipe · Workflow**. Each gets a style-sheet tooltip (UX-003): "Enhance — auto-correct each file on its own", "Copied Edits — paste the edits you copied from one file", "Recipe — apply a saved edit snapshot", "Workflow — run recorded steps". (2) Add one orienting line at the top of Apply: "Commits edits to the selected files. One Undo reverses an Apply." Audio and Match open with "Also commits to the selected files, like Apply above." (3) The button names its target and count (UXP-5): **Apply to 3 selected files**, with "(1 hidden by filters)" appended when relevant, since the action includes hidden files. The disabled reason "Select files first." stays and becomes a link that opens Selection (UXP-9). (4) Enhance's "Will run: …" summary and its Settings jump appear here unchanged from UX-028. (5) Keep Match Audio and Match as separate sections. Folding Match into Apply as a fifth kind stays deferred to Plans 91/92. Never fold Audio: its sheet preview flow differs.
- **Parity:** Labels only. CLI `edit enhance`, `edit copy-from`, `edit recipe`, `automation apply`, Match Audio and Match stay separately addressable. One Undo per Apply and the Automation step kinds are unchanged, and any later fold must keep them.
- **Extends:** Plan 55 › Apply commits; Export exports (What picker; merge deferred to 91/92); Plan 91-copy-paste-edits.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-104 — Select All vs Select Shown, named
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** I-batch-export-09
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`
- **Severity:** minor · **Effort:** S · **Confidence:** plausible (AX tooltips cited: Select All "including files hidden by filters"; the hidden-count note renders only when hidden > 0, `BatchPanel.swift:78-139`; not re-opened). The label-on-first-use variant is excluded.
- **Recommendation:** Selection's count line and Current row already communicate scope well; extend them to the hidden-by-filter dimension. (1) Give the three icon buttons permanent short labels with counts: **Select All (12)**, **Select Shown (6)** and **Clear**. I-09 offered labels only on first use, but adaptive chrome is not adopted (UXP-11, O-9). Select All's tooltip keeps "including files hidden by filters". (2) While a filter is active, the count line reads "3 selected · 6 shown of 12", followed by "1 selected file is hidden by filters" when that applies, with **Clear Filters** beside it. Clear Filters always clears everything (UXP-5). (3) Add **Select Picks (2)** to the same row, enabled when picks exist. It uses the same Pick definition as `--scope picked` and Cull's "Select Picks for Batch", so users no longer round-trip through Media › Cull. (4) Move Sort and Group below a divider labelled **Arrange**, so membership controls sit together and display controls sit apart. Keyboard shortcuts and selection semantics are unchanged. The report's line "Select Shown is already there; add Picks only" is a drafting slip; only Select Picks is new.
- **Parity:** Selection is UI state, so undo is unaffected. CLI selection and scope semantics are unchanged. If Select Picks gets a palette entry, it needs a new ShortcutAction, left unassigned.
- **Extends:** Plan 55 › Apply commits; Export exports (Selection: Select All, Select Shown, Clear); Plan 51 (Cull's Select Picks hand-off).
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-105 — Quick Export shows its payload; Post Notes scoped
- **Pattern:** UXP-15 Destination-first output
- **Sources:** I-batch-export-11
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions`, `plan88-export-post-notes`
- **Severity:** major · **Effort:** S · **Confidence:** verified (`ExportPanel.swift:555-597`: equal-weight buttons, "Export using your last settings.", caption "Quick Export · Instagram Feed (4:5) · Beside source"; absent without `lastExport`, :563)
- **Recommendation:** Keep Quick Export's contract (CLI `export quick` repeats the last export exactly), but stop it posing as Export's equal. (1) Label the button with its payload (UXP-15): **Quick Export: Feed 4:5**, at secondary weight beside the prominent Export in the pinned header (UX-097). Its caption uses UX-102's destination string. The menu bar item Lutty Tools › Quick Export carries the same label. (2) When the visible preset, scope or destination differ from `lastExport`, show a warning line under the pair: "Quick Export repeats Feed 4:5 · Current file. Export uses the settings above (YouTube 4K)." Keep the shortcut. It stays absent until the first export, as today. (3) In Post Notes, show the Instagram counters (Caption 0 / 2,200, hashtag count, Alt Text 0 / 100) only for social presets. Other presets get plain Caption and Alt Text fields with no limits. The header summary (UX-096) reads "Caption · Alt text" when filled and is blank otherwise. (4) Add a scope line: "Notes are saved per file. With several files, each keeps its own notes and gets its own sidecar." (5) Post Notes moves to the bottom of the tab (UX-097), so notes never sit between the settings and the action.
- **Parity:** `export quick` semantics are unchanged; this is UI labelling only. Notes stay stored per asset. The menu item label changes but its command identifier does not.
- **Extends:** Plan 87 (Instagram caption and alt-text limits belong to social presets); no plan covers Quick Export labelling.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-106 — Custom and saved presets discoverable; Export Set skips named
- **Pattern:** UXP-15 Destination-first output
- **Sources:** I-batch-export-12
- **Also from plans / OPEN_ISSUES:** `plan59-stage3`
- **Severity:** minor · **Effort:** M · **Confidence:** plausible (duplicate Save button confirmed at `ExportPanel.swift:268-279`, the other cited at `ExportPresetViews.swift:201-213`; built-in Edit… tooltip "Customize a copy of this built-in set", `ax/video-export--expanded-p1.txt:97`)
- **Recommendation:** Unhide the expert path. (1) Saved-preset tiles get a visible **⋯** that opens the same Rename… / Delete menu as right-click (UXP-10: every visible object has its menu). Keep the right-click menu. (2) Keep one **Save Current Settings as Preset…** button, at the foot of Output Settings, since that is what it saves. Custom & Saved keeps a text link, "Save current settings as a preset ↓", that scrolls to it. (3) Choosing Custom Photo or Custom Video opens Output Settings once and prefixes its header "Custom — set format and size here". This opens a disclosure; it does not enter a mode. (4) Name Set skips instead of counting them: "Poster Frame will export. Skipped for photos: YouTube 1080p, Instagram Reel." (5) Filter the Set picker by the Photo | Video switch, with an **All sets** item as an escape. (6) Retitle built-in Edit… to **Copy & Edit…**, so the fork is chosen rather than discovered. (7) The Export Set button shows its member count (UX-097), and the Sets header summary names the chosen set (UX-096).
- **Parity:** The preset store (`ExportPresets.json`, `user:<slug>` IDs) and CLI `export presets save/rename/remove` are unchanged. Skip names come from the same compatibility check the queue uses.
- **Extends:** Plan 59 › Stages 3 (saved user presets) and Sets as built (`ExportSetsView.swift`); these fixes aren't planned.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-107 — Export reconciles crop, preset and text
- **Pattern:** UXP-15 Destination-first output / UXP-3 What's applied
- **Sources:** L-complex-state-10
- **Severity:** major · **Effort:** M · **Confidence:** verified (the 9:16 video and the 1:1 photo both export as Feed 4:5 in `complex-video-export`/`complex-photo-export`; the preflight string "Source aspect ratio is outside Instagram…" appears only on Output Settings p2). Automatic preselection and the padding hatch are excluded.
- **Recommendation:** At the moment of commitment, show how crop, preset and text interact, and offer the remedy rather than changing anything silently (UXP-15). (1) When the committed crop matches a preset's ratio, badge that tile **Matches your 9:16 crop**. When the chosen preset differs, show a line under Export Presets: "Crop 9:16 meets preset Feed 4:5 — [Use Reel 9:16] [Fit Whole Picture] [Edit Crop in Picture]". L-10's automatic preselection on first entry is not adopted: it is a silent cross-tab change, and its Automation semantics are undefined. It is left as an owner option. (2) Move Plan 87's preflight notes from page 2 of Output Settings into a compact strip directly under Export Presets. Repeat any blocker in the pinned consequence line (UXP-2). (3) Add a text-in-matte check: "Watermark sits in the padded area — it will move if you change framing", with a one-click **Re-anchor Text to Crop**. (4) Add two in-canvas legends to UX-005's passive Export stage label, in the existing hairline style: "Your crop 9:16" on the picture edge and "Fill" on the padding. They never render into export. (5) Above the header buttons, render UX-004's Edits line as "Exports this file with: 3 style layers · 9:16 crop · 2 text layers · edited timeline (10.0 s)". Each segment jumps to its tab.
- **Parity:** "Use Reel 9:16" is an ordinary preset choice, recorded like any export setting. Re-anchor Text is an ordinary undoable Text edit, recorded by Automation and visible through the CLI overlay commands. Preflight strings come from the shared `InstagramPreflight` validator, so they match CLI `export plan`. Legends never render.
- **Extends:** Plan 87 › Preflight checks (placement is new); Plan 59 (presets); preselection, legends and the text-in-matte check are not planned.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-215 — Check required models before Batch and Workflow runs
- **Pattern:** UXP-2 Primary action header / UXP-9 Explain the unavailable
- **Sources:** plan00-secondary (Batch and Automation preflight, "Download Required Models · 144 MB"), plan00-integration (`ModelPreflight`)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in Sources/LuttyApp and Sources/LuttyCore (no `ModelPreflight` and no "Download Required Models")
- **Recommendation:** Builds now bundle models up to 100 MB, including SAM 2.1 and Depth, so this mostly affects builds that opt out and future larger models such as Whisper. When it does happen, the failure comes late and silently. (1) Before a Batch export or a Workflow run starts, the summary line in the primary action header (UXP-2) lists missing models with their total size: "Needs Subject Masks model (94 MB) — [Download Required Models · 94 MB]". (2) If every file needs the missing model, the Export or Run button is disabled with that reason (UXP-9). If only some files need it, the button stays enabled and names what it will skip: "Export 8 of 12 — 4 need the model". (3) Offline, the line reads "Offline — connect to download, or remove the Click mask step". (4) The CLI runs the same preflight for `export batch` and `automation run`. It fails early with a structured model-missing error that names the `models fetch` command to run. The same component serves Workflows ([63]).
- **Parity:** Downloads are not edits. The CLI gains an early, structured failure; no new edit commands.
- **Extends:** Plan 00 §Secondary workflows and §Integration; Plan 59 (Batch and Export); Plan 63 (workflow runs).
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-250 — Batch preflight: aggregated counts and a per-file list
- **Pattern:** UXP-9 Explain the unavailable / UXP-15 Destination-first output
- **Sources:** plan87-where-it-lives (Batch › Export surfaces aggregated preflight counts before queueing), OPEN_ISSUES Workstream G Milestone 1 "Deferred"
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in `OPEN_ISSUES.md` Workstream G ("aggregated per-item batch preflight warning counts remain deferred")
- **Recommendation:** Batch today reports only media-kind skips. Add Plan 87's aggregated preflight, in the same strip that UX-107 adds to Export. (1) Under Batch › Export's preset choice, one line sums findings across the selection: "Preflight: 2 Stories over 60 s · 1 photo may exceed 8 MB · 3 skipped (stills, Reel preset)". Warnings and info use the existing severity icons. (2) The line expands into a per-file list (file name, finding, action), with **Show File** to make it current. Where a one-click remedy exists, it appears per row and as **Apply to All**: **Fit under 8 MB** for stills. (3) Blockers repeat in the pinned consequence line (UX-096) and disable Export with their reason ("All 3 selected files are stills — Instagram Reel needs video"). (4) Findings recompute when the selection or preset changes, and come from the same `InstagramPreflight` validator as Export.
- **Parity:** Read-only. The remedy toggle (Fit under 8 MB) is an existing export setting. Text comes from `export plan`'s `preflight` array per file, so CLI `export batch --dry-run` (or `export plan` per file) reports the same counts.
- **Extends:** Plan 87 › Where it lives (Batch); UX-107 (Export placement); UX-096 (consequence line).
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-251 — Carousel slide order visible and editable where the carousel is made
- **Pattern:** UXP-5 Scope and target grammar / UXP-12 Gesture grammar
- **Sources:** plan85-risks (slide order in Batch), plan86-profile-grid (drag to reorder, Grid Order, Reset to Library Order), plan85-batch-carousel-mode
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in `CarouselExportControls.swift:144` (order comes from library order, or from Profile Grid order behind a "Use Profile Grid Order" toggle)
- **Recommendation:** Instagram posts slides in the order exported, so show and edit that order in Batch › Export's Carousel mode instead of depending on a toggle that points to another view. (1) **Slide strip.** Carousel mode shows a numbered horizontal strip of the selected files (01, 02, 03 …), each cropped to the carousel frame, so the user sees order and framing at once. (2) **Reorder** by dragging in the strip; ⌥← and ⌥→ move the focused tile. (3) **Order source** as one labelled picker above the strip: **Library Order · Profile Grid Order · Custom**. Dragging switches it to Custom. **Reset to Library Order** sits beside it. This replaces the "Use Profile Grid Order" checkbox. (4) The consequence line names the order: "Carousel of 6 · Feed 4:5 · Custom order · 01_… to 06_…". (5) Profile Grid's own reorder (Plan 86) and this strip share one per-folder order, so changing either updates both, and both say so in their tooltip. (6) The 1-item and over-20 warnings stay beside the strip.
- **Parity:** Slide order is an export setting, not an edit. It is a per-folder preference shared with Profile Grid, not undoable, matching Plan 86's Grid Order. Export receives the explicit ordered list, which needs CLI `export batch --carousel --order FILE…` or an order file (flag for Plan 95 if absent).
- **Extends:** Plan 85 › Risks (slide order); Plan 86 › Profile Grid (drag to reorder); UX-103/UX-096.
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

#### UX-286 — Batch Apply runs: honest count, progress and Cancel in place, and a report for this run
- **Pattern:** UXP-5 Scope and target grammar (with UXP-2 Primary action header)
- **Sources:** OPEN_ISSUES#one-selection-batch-and-workflows-plan-55 (Open follow-ups: Recipe Apply busy state; Batch run report; Apply count for Copied Edits; Stale workflow choice; Workflow cancel, part: Cancel in place)
- **Severity:** major (wrong counts and a report from another run mislead about what changed) · **Effort:** M · **Confidence:** issue-sourced; status checked in `BatchPanel.swift:203` ("Apply to \(count)" counts the whole selection), `BatchPanel.swift:295` (only Enhance has an in-place Cancel) and `AutomationPanel.swift:639–644` (`batchWorkflowID` is kept)
- **Recommendation:** (1) **Count what will change.** "Apply Copied Edits to 4 files" excludes the copy source, with "(source skipped)" in the tooltip. Recipes and workflows count only eligible files, and skipped kinds are named ("2 stills skipped"). (2) **Progress and Cancel where the run started.** While a recipe (including Auto Frame analysis), Copied Edits or a workflow applies, the Apply button turns into progress, "Applying… 3 of 12", with **Cancel** beside it. Workflows › Run gets the same pair. As with Enhance Batch, Cancel commits nothing, and the status line confirms "Cancelled — no files changed". The run still appears in Jobs (UX-285). (3) **This run's report.** Batch › Apply › Workflow shows only the result of a run started there with the chosen workflow. A newer run from the Workflows page appears as a link instead: "Last run from Workflows: Night Look — Show". (4) **Stale choice.** If the chosen workflow is later saved with only Unify steps, Batch clears the choice and says "Night Look now has only Unify steps. Choose another workflow".
- **Parity:** The apply remains one undoable multi-file edit recorded by Automation. Cancel commits nothing and records nothing. `automation apply` and `edit copy-from` JSON should report a `skipped` count that matches the label. No new CLI options.
- **Extends:** Plans/55-selection-batch-and-workflows.md; Plans/63-visual-workflow-node-editor-NEXT.md (Run); UX-103, UX-108
- **Destination:** [74] `74-export-and-batch-UI-NEXT.md`

### [63] `63-visual-workflow-node-editor-UI-NEXT.md` — Visual Workflow Editor
*renamed from 63-visual-workflow-node-editor-NEXT.md; extended.* Items: 4.

#### UX-108 — Workflows in task order, with visible run scope
- **Pattern:** UXP-1 Disclosure ladder / UXP-2 Primary action header / UXP-5 Scope and target grammar
- **Sources:** I-batch-export-10 (plus the Workflows part of I-batch-export-01's evidence)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#workstream-3b-visual-workflow-node-editor-and-conditional-branching-plan-63`, `plan63-reconciliation-with-plan57`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`AutomationPanel.swift:22-40` order Workflow → Last Run → Library → Record → Save → Run; `menus/video-batch-workflows-…--manage-workflow.txt` all three items disabled without a reason; the Preview/Apply scope appears only in AX help)
- **Recommendation:** Reorder Workflows to task order, keeping section IDs, and show the run scope. (1) The order becomes **Workflow** (with Plan 63's List | Graph toggle) → **Record Steps** → **Save** → **Run** → **Library** → **Last Run**. (2) Starting section by state (UXP-1): an empty draft opens Record Steps, a draft with steps opens Workflow, a saved workflow chosen in Library opens Run. (3) One status line under the name replaces four repeated prerequisites: "No steps yet — press Record Steps, edit the current file on any tab, then Pause here." Save and Run disable with it as their reason. (4) Rename the verb per O-19: **Record Steps**, **Record Steps at Start**, **Record Unify Steps** (qualified "For reel order and style changes in Unify"), **Record Composite Steps**, and Lutty Tools › **Record Steps**. "Record Workflow" stays a palette synonym. (5) Run becomes the primary action header (UXP-2). An explicit scope picker, **Current file | Selected files (3) | Unify reel**, sits above side-by-side **Preview** (first, non-destructive) and **Apply**, replacing the chevrons, with the consequence line "Apply 'Warm Grade' · 5 steps · Selected files (3) · one Undo". (6) Use in Batch becomes a Save checkbox, "Also offer it in Batch › Apply". (7) Disabled Manage items say "Save the workflow to export or remove it." (8) Header summaries (UXP-3): Workflow "5 steps", Library "3 saved", Last Run "Preview · 3 files". Tutorial targets follow.
- **Parity:** Section IDs `workflows.*`, ShortcutAction identifiers and CLI `automation preview|apply --scope` are unchanged; the CLI already models the three scopes. "Record Steps" is a display label, with old labels kept as palette synonyms. Recording and undo semantics are unchanged.
- **Extends:** Plan 63 › Experience › Reconciliation with Plan 57 (List | Graph keeps the inspector sections) and Stages 2; do this before the Graph work. Plan 55 › Workflows (current grouping).
- **Destination:** [63] `63-visual-workflow-node-editor-UI-NEXT.md`

#### UX-240 — Graph view as an explicit mode, with one node grammar
- **Pattern:** UXP-4 Mode bar / UXP-12 Gesture grammar
- **Sources:** plan63-milestone2 (List | Graph, WorkflowNodeCanvas, WorkflowNodeInspector), plan63-reconciliation-with-plan57, plan63-risks-1
- **Severity:** major · **Effort:** L · **Confidence:** plan-sourced; status checked in `OPEN_ISSUES.md` Workstream 3B (Milestone 2 UI deferred, nothing built) and `Shortcuts.swift:495` (`b` is Split)
- **Recommendation:** Build Milestone 2's Graph view as a mode the user enters and leaves on purpose, so the stage swap never disorients. (1) **Entry.** The Workflow section header keeps **List | Graph** (List is the default). Choosing Graph swaps the stage for the canvas and shows the UXP-4 mode bar: "Workflow Graph: Warm Grade · 7 steps — [Tidy] [Fit] [List] (Esc)". Esc or List returns to the media preview. The choice is remembered per workflow as UI state. (2) **Inspector.** In Graph, the inspector's masthead reads "Step: Style · Warm" and shows that node's controls. With no node selected it shows **Add Step**, **Add If / Else**, **Add Switch**, **Add Filter**, **Add Merge** and **New from Template…**. (3) **Node card.** Icon, step name, a UXP-3 summary line ("Style: Warm · 75%") and a labelled **Skip** toggle (not an eye or power glyph, UXP-11). Skipped nodes dim and their wires dash. (4) **Gestures (UXP-12).** Click selects, drag moves, drag from a port wires, dropping on a wire inserts, and right-click opens the one node menu (Skip Step, Duplicate, Delete and Reconnect, Rename). (5) **Keys are scoped to the canvas.** Plan 63's `B` for bypass collides with Split, so use `S` (Skip) inside the canvas scope only, plus ⌘D and Delete. (6) **One undo.** The status line's Undo names graph edits ("Undo Delete Step · Denoise") from the workflow draft's stack.
- **Parity:** Graph edits are draft edits in the workflow editor's own undo stack, as Plan 63 specifies. Saved graphs round-trip through `automation graph set/inspect`. List | Graph and canvas pan and zoom are view state. Recording a workflow (Record Steps, UX-108) does not record graph editing itself.
- **Extends:** Plan 63 › Reconciliation with Plan 57; Visual Node-Based Graph Canvas; Stage 2. UX-108 places the toggle.
- **Destination:** [63] `63-visual-workflow-node-editor-UI-NEXT.md`

#### UX-241 — Conditions read as sentences and test against the current file
- **Pattern:** UXP-8 Glossary and copy style / UXP-13 Preview truth
- **Sources:** plan63-rich-condition-builder, plan63-flow-control-nodes, plan63-risks-2 (uncached metadata)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in `OPEN_ISSUES.md` Workstream 3B (`WorkflowConditionBuilder` not built; the Core predicates exist)
- **Recommendation:** Make the If / Else, Switch and Filter builders readable by someone who has never written a rule. (1) **Sentence rows.** Each predicate is a row that reads as a sentence: "[Orientation] [is] [Portrait]", "[Duration] [is under] [60 s]". The field menu is grouped by Plan 63's five categories (Media Kind & Format, Geometry & Timing, Metadata, Audio & Analysis, Edit State), using glossary words (Pick/Reject, Score, Moment, Style). (2) **Groups.** A group header reads "Match **all** of these" / "**any** of these" / "**none** of these", replacing raw All/Any/Not. (3) **Live test.** Under the rules, one line evaluates the current file: "This file: Landscape · 2:14 → False (goes to the False branch)". Each row shows its own ✓ or ✕. (4) **Cost shown.** Fields that need analysis or uncached metadata carry "Needs analysis" and an inline reason when unavailable (UXP-9), and say when a scan is running ("Reading 500 files… counts are partial"). (5) **Branch labels.** Ports read **True** / **False**, or for Switch, the case's own summary ("Portrait video") rather than "Case 1". (6) The node's card shows the sentence, middle-truncated, with the full text in the tooltip.
- **Parity:** Condition edits are draft edits (undoable in the workflow editor) and are saved in workflow v18 JSON. The sentence text is generated from the same `WorkflowCondition` that `automation graph inspect` and `automation dry-run` explain, so app and CLI wording match.
- **Extends:** Plan 63 › Rich Condition Builder; Flow Control nodes; Risks 2.
- **Destination:** [63] `63-visual-workflow-node-editor-UI-NEXT.md`

#### UX-242 — Preview Flow: counts on every branch, and a click selects those files
- **Pattern:** UXP-5 Scope and target grammar / UXP-13 Preview truth
- **Sources:** plan63-live-dry-run-flow-badges, plan63-stage3 (Batch graph view, per-branch exports)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in `OPEN_ISSUES.md` Workstream 3B (the CLI `automation dry-run` exists; the app badges and Batch graph are not built)
- **Recommendation:** Make the dry run the canvas's main way to answer "what will happen to my files?". (1) **Same scope as Run.** **Preview Flow** sits in the mode bar and uses UX-108's scope picker (Current file · Selected files (n) · Shown files (x of y)), so preview and run can't disagree. Its label carries the count: "Preview Flow (12 files)". (2) **Counts on wires.** After it runs, each wire shows "7" and each branch node shows "12 in → True 7 · False 5". Counts update as uncached files are read, with "partial" until done. Editing the graph marks counts stale (dimmed, with "Preview again"). (3) **Click a count to select.** Clicking a branch count makes those files the selection, and the status line confirms "Selected files (7) — True branch of 'Portrait?'". (4) **Focused file path.** The current file's route is highlighted end to end, and the inspector's live test (UX-241) agrees with it. (5) **Batch.** Batch › Pipeline gets the same Graph view, read-only, with per-branch Export nodes showing their preset ("Photos → Web Crisp 2048"). This feeds UX-096's consequence line: "Apply 'Sort by Shape' to 12: Portrait (7) → Reel · Landscape (5) → YouTube 4K".
- **Parity:** Preview Flow is non-destructive and records nothing. Counts come from `WorkflowGraphEvaluator.dryRun`, the same code as CLI `automation dry-run --scope`. Selecting a branch's files changes the shared selection, which is not an edit (Plan 55).
- **Extends:** Plan 63 › Live Dry-Run Flow Badges; Stage 3; Plan 55 (selection); UX-108 (run scope).
- **Destination:** [63] `63-visual-workflow-node-editor-UI-NEXT.md`

### [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md` — Record Tab
*renamed from 64-…-NEXT.md; extended; takes UI slices of 80, 81, 83, 89.* Items: 14.

#### UX-109 — The Record button is always visible
- **Pattern:** UXP-2 Primary action header
- **Sources:** H-record-unify-01
- **Also from plans / OPEN_ISSUES:** `plan83-going-on-air`
- **Severity:** critical · **Effort:** S · **Confidence:** verified (`ax/video-record.txt:89` shows `Record, Take 1 … v=Collapsed` with no `lutty.record.start`; `RecordPanel.swift:23-24` `revealed: record.phase != .idle`; the stage hint at `RecordStage.swift:180` names an invisible button)
- **Recommendation:** Take Record out of the disclosure. Pin a readiness header at the top of the Record › Capture inspector, in the existing header language. It holds a prominent **● Record** button (⌘↩) and one consequence line. The line reads either "Ready · Take 1 · About 55 MB/min · Over 10 hours left", or the single blocking reason from `recordUnavailableReason` as a link that opens and highlights the section that fixes it: "Allow camera access — Permissions", "Choose a camera — Sources", or "Not enough free disk space — Save To". While a required permission is missing, the permission checklist lives in this header (UX-110). The existing Record disclosure stays below for elapsed time, warnings, unfinished-take recovery and the Focus reminder. It is still held open while recording, and it opens by default until the first successful take. Don't add a second Record button on the stage: one home, always visible. The stage hint "Press Record (⌘↩) to start…" then names a control the user can see. While recording, the header swaps to **■ Stop** and **Mark** with elapsed time; after Stop it gives way to Review (UX-116). Composite and Stream adopt the same header with their own verbs once they are reviewed; they weren't captured in this tour.
- **Parity:** None. The `startRecording` action and shortcut are unchanged, recording is not an edit, and the `lutty.record.start` identifier moves with the button. The menu bar Start/Stop Recording ⌘↩ item is covered in UX-023.
- **Extends:** Plan 82 › Experience › Setup (its sketch had ● Record always visible in the stage footer; the built UI moved it).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-110 — Permissions as a readiness checklist
- **Pattern:** UXP-2 Primary action header / UXP-9 Explain the unavailable
- **Sources:** H-record-unify-02
- **Also from plans / OPEN_ISSUES:** `plan89-part-A3-tcc`, `plan94-rules-ask-permission-when-used`, `plan98-samples-record`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`RecordPanel.swift:597` `stream == .screen ? "Not allowed" : "Not asked"`; `ax/video-record.txt:110-124` shows Permissions last of nine sections, holding the Allow… buttons; the stage badge at `RecordStage.swift:301` isn't interactive)
- **Recommendation:** Put the problem, the fix and the explanation in one place. (1) Each stage badge becomes the fix. The camera circle becomes an **Allow Camera…** button, and the screen slot becomes **Allow Screen Recording…** or **Choose Screen…**, reusing `requestPermission` and `presentScreenPicker`. (2) The three permission rows move into the readiness header (UX-109) as a checklist, shown only while something required is ungranted: "Camera — Allow…", "Microphone — Allow…", "Screen — not needed until you choose one". Once everything is allowed, Permissions collapses to a status row (UX-114). (3) Use one vocabulary: **Not yet allowed** for `.notDetermined` on all three streams. The tooltip keeps "Lutty hasn't asked macOS yet". (4) In Sources, blocked pickers carry a suffix ("FaceTime HD Camera — Allow…"), and the silent mic meter is replaced by "Microphone not allowed yet". (5) Split the wall of text. The picker-versus-persistent-list sentence becomes a disabled header line in the Screen menu and the Screen tooltip. The ⌘Tab and privacy notes go into one **?** "About recording & privacy" popover in the header. (6) Pressing Record with permissions missing reveals the checklist and names the first missing item; it no longer just sets `startError` in a possibly collapsed section. The checklist also offers "No camera? Open the sample session" (Plan 98). Pause Live Preview and Refresh move out of Permissions (UX-113).
- **Parity:** No CLI change (`record plan` reports without recording). TCC behaviour must be checked by a person on real hardware, because agents can't grant permissions. These are labels and placement only.
- **Extends:** Plan 89 › Part A.3 (chips, deep links, relaunch notice are built; in-place fixes, ordering and one vocabulary are not); Plan 98 (Record tutorial fallback).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-111 — Simple capture first, layout studio on request
- **Pattern:** UXP-1 Disclosure ladder / UXP-4 Mode bar
- **Sources:** H-record-unify-03
- **Also from plans / OPEN_ISSUES:** `plan80-layout-tiles`, `plan89-part-B1-direct-canvas`
- **Severity:** major · **Effort:** M · **Confidence:** verified for the studio-first screen and the undisclosed separate files (`shots/video-record*.png`, `menus/video-record--menu.txt` ≈ 60 items). One premise is corrected: the code default layout is `presenter` ("1. Presenter"; `RecordWorkspace.swift:368,627`), not Presenter with Thumbnail, which was persisted state in the capture.
- **Recommendation:** Give Capture two levels that share one state. (1) **Simple** is the default until the user customises a layout or opens Composite. It shows the readiness header, Sources, a Save To summary and one **Layout** picker with three plain choices: **Camera only** (Camera layout), **Me + screen** (Presenter, the code default; H-03 proposed Presenter with Thumbnail, which needs Content), and **Screen only** (Screen layout). Below them, **More Layouts…** and **Customise Layout…** enter Studio. (2) In Simple the stage doesn't edit: no handles, Snap or Safe toggles. One line under the stage hint says: "Records camera, microphone and screen as separate synced files. This layout is your starting point in Composite — nothing is baked in." (3) Fresh setups pick the layout that matches the chosen sources: camera only gives the Camera layout. (4) **Studio** is today's toolbar, Layout Parts, Styles and canvas editing, exactly as built, entered explicitly. It shows the UXP-4 mode bar: "Layout Studio: Presenter · 4 parts — [Save Layout As…] [Done] (Esc)". Done returns to Simple and keeps the customised layout. (5) Layout names lose their numbers, with ⌃⌥n as trailing shortcut text (UX-001). "Simple/Studio" is a Record-specific term.
- **Parity:** No new recording semantics. Simple writes the same `layoutID` or custom layout that Studio and Composite share (`RecordWorkspace.swift:368` syncs Capture to Composite). The mode is a Record preference, and switching it pushes no layout undo step. Automation and the CLI see the existing layout choice.
- **Extends:** Plan 89 › Part B (Studio built with no simple entry); Plan 82 › Setup (its single Layout picker is effectively Simple).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-112 — Stage slots show empty, filled and blocked
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** H-record-unify-04
- **Also from plans / OPEN_ISSUES:** `plan89-part-B2-right-click-menu`
- **Severity:** major · **Effort:** M · **Confidence:** verified (`menus/video-record--expanded-p1--target.txt` = Camera / Secondary / Screen / Focus / Background, while the stage says `Content` and attachments say `Content 1/2`)
- **Recommendation:** Make each slot say what it holds and how to fill it, in the current placeholder styling. (1) Empty slots get an in-place action: Camera **Allow Camera…** (blocked) or **Choose Camera…** (empty); Screen **Choose Screen…**; Content **Add Video or Picture…**; Background **Add Background…**. Each opens the existing picker or file panel, or reveals its section. Blocked looks different from empty because of the permission wording (UX-110). (2) Filled slots show the source name as a small caption (device, window or app, file name), so the stage reads as a setup summary. (3) Use one noun: rename `Secondary` to **Content** in Layout Parts, menus and the part list, and use **Screen** rather than "Screen / Focus" outside Composite's focus cues. Record objects are **Parts** ("Hide Part", "Part Order"; UX-001). (4) Gesture grammar (UXP-12). In Simple (UX-111) the stage doesn't edit, so a slot is its own action button. In Studio, clicking selects the part, dragging moves it, edges resize it, and right-click opens the one canonical part menu (UXP-10); the empty-slot button stays inside empty slots. The in-slot button is the keyboard and VoiceOver equivalent of Plan 64's drag-to-slot, and should land with it or before it.
- **Parity:** Slot actions reuse existing bindings, so Automation stays one-to-one. Internal IDs keep `secondary`, and CLI `layout inspect` accepts both spellings during the transition.
- **Extends:** Plan 89 › Part B.1 (canvas selection); Plan 64 › 3B (drag-to-slot, `.recordAttachments`).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-113 — Layout controls in one place, with one undo
- **Pattern:** UXP-7 Reset and undo grammar
- **Sources:** H-record-unify-05
- **Also from plans / OPEN_ISSUES:** `plan64-section3D-history-document`, `plan89-part-B4-styles-section`, `plan89-part-A2-pause-preview`
- **Severity:** major · **Effort:** M · **Confidence:** verified (separate `LayoutUndoSnapshot` stack at `RecordWorkspace.swift:434-459`; `HistoryDocument.recordCapture` exists, but `Surface.historyDocument` returns only `.reel`/`.edits`)
- **Recommendation:** Give each verb one home, and the stage one selection and one history. (1) The layout picker lives only in Inspector › Layout; the toolbar menu becomes a read-only label that reveals that section, and is absent in Simple. (2) **Add Text** and **Add Image…** live only in the Studio toolbar, beside the canvas; Layout Parts keeps the part list and **Save Layout As…**. (3) One **Pause Live Preview** sits in the readiness header and stage banner, and both it and Refresh leave Permissions. Refresh happens automatically when the section is revealed, with a manual button only in the checklist state. (4) Delete the Styles **Target** picker, which let Styles edit a part other than the highlighted one. Styles always edits the canvas or Layout Parts selection, with the part name as the section detail (`selectedStyleDetail`) and the empty state "Select a part on the stage". (5) Keep each row's eye and lock buttons, and drop the per-row ↑/↓ (8×9 px); the Front/Up/Down/Back row, canvas drag and the part menu remain. (6) The toolbar's Undo and Redo become the status line's Undo for the `recordCapture` history document: one stack, with the same labels ("Undo Move Part · Camera", UXP-7).
- **Parity:** Underlying actions and section IDs stay; only duplicate surfaces go. Recorded workflows that clicked a removed duplicate must replay through the canonical action. Item (6) changes history architecture and must stay CLI-visible through the `recordCapture` document.
- **Extends:** Plan 89 › Part B (Studio toolbar, Styles section); Plan 64 › 3D (`historyDocument` returns `.recordCapture`).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-114 — Record inspector in task order
- **Pattern:** UXP-1 Disclosure ladder / UXP-3 What's applied
- **Sources:** H-record-unify-06
- **Also from plans / OPEN_ISSUES:** `plan96-owner-decisions-9`
- **Severity:** major · **Effort:** S · **Confidence:** verified (`RecordPanel.swift:23-80` order; `ax/video-record.txt:89-110`: details only on Record, Layout, Layout Parts and Styles; expanded ≈ 3400 px over 4 pages)
- **Recommendation:** Reorder the Capture inspector from gate to inputs to destination to decoration to plumbing, and give every header a current value, since these are configuration sections (UXP-3): (1) the readiness header with Record (UX-109/UX-110); (2) **Sources** "FaceTime Camera · Mic · No screen", which still opens by itself when no source is chosen; (3) **Save To** "Talk · Take 1 · Lutty Sessions"; (4) **Layout**, showing the Simple picker, with Studio sections following only in Studio (UX-111); (5) **Background and Content** "None" or "2 files"; (6) **Formats** "HEVC · 30 fps"; (7) **Permissions** "All allowed" or "2 to allow", collapsing to one status row once everything is granted. The starting section follows UXP-1: the permission checklist while not allowed, then Sources while empty. **Global cue keys (⌃⌥)** moves out of Formats into the "While recording" line under Record (UX-116), because it describes behaviour during the take, not a file format; its edit link points to Settings › Shortcuts. Reset actions and IDs are unchanged. If Plan 96 promotes Record defaults to Settings, Formats and Save To show "last used" with a Settings link rather than a duplicate editor; decide that at Plan 96 stage 2.
- **Parity:** Section IDs `record.*` must not change, because Automation and the palette use them. Summaries are read-only. The Settings promotion is a preference outside edit history.
- **Extends:** Plan 82 › Setup (field order sketch); Plan 96 (Record defaults as Settings candidates); no reorder planned.
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-115 — The tray follows the Record stage
- **Pattern:** UXP-1 Disclosure ladder / UXP-5 Scope and target grammar
- **Sources:** H-record-unify-07, A-shell-05 (part: Record)
- **Also from plans / OPEN_ISSUES:** `plan64-section3A`, `plan64-section3B2`, `plan64-section3D-transport-routing`
- **Severity:** major · **Effort:** M · **Confidence:** verified (`WorkspaceSurface.transport(video:)` gives `.stage → video ? .clip : .none`; `keepsPlayback` is true for Record; `TraySelectorRole(page:)` returns `.choose` except on Unify; `shots/video-record.png` shows the previous clip's tray and the leaked Retouch hint)
- **Recommendation:** Ship Plan 64 Stage 1's Capture slice first, so nothing under the Record stage acts on a file the user can't see. (1) Capture (idle through finalising) and Stream get `TrayTransport.none`: no transport, Moments, lanes or clip tools, and the stage gains the 132–156 pt. (2) Entering Record pauses the hidden clip player. (3) The status line's Timeline toggle is disabled with "Not used while setting up Capture" (UXP-9). A-05's per-surface "Timeline hidden" starting state applies to Settings and Help (UX-020), not to Capture, which has no lanes to show. Record keeps lanes in Composite. (4) The media selector takes Plan 64's `.recordAttachments` role. A click never silently changes the hidden current file. Instead it offers "Use as Background" or "Use as Content" in a popover, an armed slot, or drag-to-slot, with BG / Content badges. (5) Composite gets `.composite` (one transport; the status-line Timeline toggles `CompositeTimeline`), and Review gets `.recordReview` (UX-116). Neither stacks above a clip tray. (6) The status centre drops the leaked Retouch hint (UXP-6: hints clear on tab switch) and shows Record's own idle identity, "Record · Capture · Take 1". (7) Transport shortcuts on Capture explain themselves: "Only available while previewing media, Review or Composite".
- **Parity:** `PreviewLayout` is shared with `lutty-cli view layout`. Plan 64 §E's `--record-section`/`--record-phase` reporting and the parity tests must stay green. `historyDocument` returns `.recordCapture` on Capture (§D). Full Plan 64 adds CLI `record attach`.
- **Extends:** Plan 64 › 3A (TrayTransport table), 3B (`.recordAttachments`), 3D (shortcut routing, history document), 4 Stage 1; Plan 56 (one tray).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-116 — Show what happens while recording and after Stop
- **Pattern:** UXP-6 Status line contract
- **Sources:** H-record-unify-08
- **Also from plans / OPEN_ISSUES:** `plan64-section3A-review`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (code-cited: `RecordControlStrip.swift`, `RecordStage.swift:546`, `RecordPanel.swift:17,187`, `RecordReview.swift:8`; no recording or review state was captured)
- **Recommendation:** Preview the take's controls before the user commits. (1) In Simple mode's readiness area, add a "While recording" line: "A floating strip and menu-bar timer give you Mark and Stop in any app. ⌃⌥. stops." Beside it, a **Show Cue Keys** popover lists the active ⌃⌥ bindings, read from the user's `RecordGlobalCueProfile` rather than hard-coded, with "Edit in Settings › Shortcuts". It shows expanded until the first completed take, then as a collapsed row. It absorbs Formats › Global cue keys (UX-114). (2) While recording, the status centre shows the state with top precedence (UXP-6): "Recording · Take 1 · 02:14 — ⌘↩ or ⌃⌥. stops". (3) Review gets a heading: "Take 1 saved — camera and screen as separate synced files. Playing: Camera." The primary button names its consequence: **Continue in Composite — see them combined in your layout**. Quick Export stays secondary. Plan 82 intended Review to play the composed layout; if that is built, the heading becomes "Playing: your layout". This is an owner choice. (4) Review uses Plan 64's `.recordReview` tray transport (play, scrub, Camera | Screen, marks strip), which retires AVKit's inline bar. (5) After Discard or Record Another Take, focus and scroll return to the readiness header. The status line confirms "Take 1 moved to the Bin". Discard stays confirm-then-Bin, because a take isn't an undoable edit.
- **Parity:** No change to file formats. Recording is not an edit. The cue-key list reads the live profile. Plan 64's `.recordReview` appears in `view layout` as `trayTransport`.
- **Extends:** Plan 82 › Recording and Review (strip, cues and review are built; Review was meant to show the composition); Plan 64 › 3A (`.recordReview`); Plan 98 (Record a Talk tutorial). The setup preview line and Review heading are new.
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-246 — Composite sources come from the media selector, with roles shown
- **Pattern:** UXP-5 Scope and target grammar / UXP-12 Gesture grammar
- **Sources:** plan64-section3B1 (`.compositeSources`), plan64-section3B2 (Session Takes scope), plan64-stage2, plan64-section3C (selection sync)
- **Severity:** major · **Effort:** L · **Confidence:** plan-sourced; status checked in `Sources/LuttyCore/WorkspaceSurface.swift:104-106` (only `choose` and `storyboardMembership` roles) and `Record/CompositeStage.swift` (the 204 pt `sourcesBin` remains)
- **Recommendation:** In Record › Composite, make the shared selector the source bin, so clicks always visibly change Composite. (1) **Role badges.** Tiles already in the project show an accent ring and a role pill (Camera, Screen, Content, Background, Voice, Music, or Region for Plan 81 regions), using the glossary's full words; recorded takes carry a **Take** marker. (2) **Click grammar (UXP-12).** Clicking a tile that is not yet a source opens a small anchored menu, "Add as Camera · Screen · Content · Background · Voice · Music", with the inferred role first and marked "Suggested". It does not silently add. Clicking a source selects it in Composite and scrolls its track into view. Right-click adds **Remove from Composite**, **Change Role ›**, **Open Regions…** (video) and **Fix in Editor…** (UX-247). (3) **Drag to a slot** on the canvas assigns the role and scene slot in one undo step. (4) **Header.** "24 shown · 4 in Composite", an **In Composite** filter chip, and **Add Selected (3)**. (5) **Takes.** A **Library | Takes** switch in the selector header while Record is active lists this session's takes. (6) Retire the 204 pt Sources bin once Inspector › Sources covers offsets, gain, mute and removal. Selecting a source in either place highlights its tile.
- **Parity:** Adds and role changes are `HistoryDocument.composite` edits: undoable, recorded as Automation `composite` steps, and available as CLI `composite sources add-selection` (Plan 64 §E). The selector role, filter chip and Takes scope are view state reported by `view layout` (`selectorRole`).
- **Extends:** Plan 64 §3B, §3C, Stage 2; UX-115 covers Capture's `.recordAttachments` and the tray transports.
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-247 — Round trips between Composite and the editors: Fix in Editor and Back to Composite
- **Pattern:** UXP-4 Mode bar (return pill) / UXP-5 Scope and target grammar
- **Sources:** plan64-section3C (Grade / Trim Source…, ← Back to Composite, Compose Selected in Composite), plan64-section3D (palette actions)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in `Sources/LuttyApp/` (no "Back to Composite" or "Compose Selected"; "Open in Composite" exists at `MediaSelector.swift:906`, `MediaPanel.swift:516`)
- **Recommendation:** Let users fix a source in the ordinary tabs and come straight back, and start a Composite from a selection. (1) **Fix in Editor…** (Plan 64's "Grade / Trim Source…", renamed to name the outcome) on a source's menu, slot menu and Inspector › Sources row makes that file current, opens Styles (or Picture or Audio from a submenu), and shows a return pill in the mode-bar position: "Editing Camera source for 'Talk' — [Back to Composite]". The pill persists across tab switches until used or dismissed, and ⌘[ also returns. (2) On return, Composite refreshes the source's frames, and the status line confirms "Camera source updated — 2 edits". (3) **Compose Selected (3)…** in Media and Batch, with two or more files selected, opens Record › Composite with those files added. Each role is shown as "Suggested" (UX-248) and the best starter layout is applied, all in one undo step. With one video, **Open in Composite (Regions…)** stays as today. (4) Palette entries: "Back to Composite", "Add Selected Media to Composite", "Show Session Takes".
- **Parity:** Fix in Editor and Back are navigation only. Edits made in Styles are ordinary per-file edits. Compose Selected is one `HistoryDocument.composite` transaction, recorded by Automation, with CLI `composite sources add-selection` or `composite new --camera … --content …`.
- **Extends:** Plan 64 §3C and §3D; Plan 81 › Starting.
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-248 — Composite suggestions are reviewed, not applied: roles, sync and Suggest Scenes
- **Pattern:** UXP-13 Preview truth / UXP-7 Reset and undo grammar
- **Sources:** plan80-automatic-help (Sync, Roles, Camera framing, Suggest Scenes, Zoom on activity), plan80-suggestions-versus-commits, plan80-risks (sync without shared sound, manual nudge)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in `Record/CompositeWorkspace.swift` and `LuttyCore/Composite/` (no role inference, audio sync or Suggest Scenes yet; manual nudge buttons exist at `CompositePanel.swift:361-366`)
- **Recommendation:** As Plan 80's stages 2 and 5 land, give every automatic Composite result one review idiom, matching Moments. (1) **Roles.** A guessed role shows on the source row and tile as "Screen · Suggested", with **Accept** and a role menu; **Accept All Roles** sits in the Sources header. (2) **Sync.** After Sync, each source row shows "Synced by sound · +1.24 s" or "Couldn't sync — no shared sound. Nudge against the waveforms", and the waveforms align visibly in the timeline. The existing nudge buttons stay, and dragging a source's waveform horizontally becomes the direct-manipulation equivalent (UXP-12). Plan 80 forbids guessing: a failed sync never moves anything. (3) **Suggest Scenes** draws proposed cuts as dashed scene blocks on the scenes lane, with a review bar: "7 suggested scenes — [Accept All] [Clear Suggestions]". Each block's menu has Accept and Remove. (4) Accepting anything is one undo step named for what it did ("Undo Accept 7 Scenes"). Suggestions never enter history.
- **Parity:** Suggestions are not history (Plan 80). Accepting is a `HistoryDocument.composite` edit, recorded by Automation and available from CLI `composite suggest --roles|--scenes` and `composite sync [--dry-run]`.
- **Extends:** Plan 80 › Automatic help; Suggestions versus commits; Stages 2 and 5; Plan 54 (the Moments review pattern).
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-249 — Draw the focus region on the source, not only from presets
- **Pattern:** UXP-12 Gesture grammar / UXP-4 Mode bar
- **Sources:** plan80-zoom-within-a-source, plan89-part-B2 (Framing & Source › Zoom to Focus Region…), plan81-zooming-into-the-screen (1.5× flag)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in `Record/CompositePanel.swift:294-297` (focus region chosen from `CompositeFocusRegionPreset` only)
- **Recommendation:** Plan 80 sets the focus region "by dragging a rectangle on the source". Today it comes only from a preset picker. Add direct drawing. (1) **Zoom to Focus Region…** in the slot's right-click menu and the Scene section enters a mode with the UXP-4 bar: "Focus Region: Scene 4 · Screen — [Apply] [Cancel] (Esc)". The slot temporarily shows the whole source with the current region outlined. (2) Drag to draw or adjust the rectangle with the shared 8-point handles. ⇧ keeps the slot's aspect, which is the default, because a region of a different shape would letterbox. (3) A live readout shows "Enlarges 1.8× — may look soft" when the region exceeds Plan 81's 1.5× flag. (4) The presets stay as a menu in the bar (Whole, Centre, Top Left…). (5) Apply commits the region and its ease in/out as one undo step; Cancel leaves the scene unchanged.
- **Parity:** The region is a scene property, so Apply is a `HistoryDocument.composite` edit recorded by Automation. The CLI needs `composite scene set --focus-region x,y,w,h` if it doesn't exist yet (flag for Plan 95 parity).
- **Extends:** Plan 80 › Zoom within a source; Plan 89 › Right-click menu; Plan 81 › Resolution.
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-290 — Capture sources: the system screen picker first, microphone channels, HDR as a choice
- **Pattern:** UXP-1 Disclosure ladder (with UXP-9 Explain the unavailable)
- **Sources:** OPEN_ISSUES#record-capture-tab (Owner decisions open: 2 Capture-AV #4 10-bit/HDR camera default; 3 Capture-AV #5 `SCContentSharingPicker` UX; 4 Capture-AV #6C mic channel routing)
- **Severity:** major (a hard-coded mono microphone breaks two-input interfaces and dual-lav receivers) · **Effort:** M · **Confidence:** issue-sourced; status checked in `LuttyCore/Record/RecordPlan.swift:583` (`microphoneChannels = 1`) and `Record/RecordPanel.swift:253` ("Choose Screen…" first, with the full persistent list below a divider)
- **Recommendation:** Recommended answers to the three open owner decisions: (1) **Screen menu.** **Choose Screen…** (the system picker) stays first. While Screen Recording isn't granted, it is the only item. Once access is granted, up to three "Recent" targets follow it, and the full Displays / Windows / Apps list folds into an **All Screens and Windows ▸** submenu. This replaces both keeping the list fully visible and hiding it behind a fallback toggle. (2) **Microphone channels.** When the chosen device has two or more inputs, the microphone row shows "Channels: Mono — Mix (default) · Input 1 · Input 2 · Stereo". Single-input mics show nothing (UXP-9: no dead control). In Stereo, the meter splits into two bars. (3) **HDR camera.** When the camera can deliver 10-bit HDR, its row shows "HDR (HLG): Off | On", with the caption "Larger files; best for phones and HDR displays". Default Off (8-bit SDR), so takes match the Composite and export defaults. Values persist per device.
- **Parity:** These are capture setup choices outside edit history, like today's Sources, and they are stored in the take manifest. The CLI needs `record run --mic-channels mono|1|2|stereo --hdr on|off`, and `record devices` should list channel counts and HDR capability (it already needs real HAL formats, Capture-AV #14).
- **Extends:** Plans/82-record.md (Capture Setup); Plans/89-record-live-screen-share-and-layout-studio-NEXT.md; UX-110, UX-111, UX-114
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

#### UX-291 — Monitoring you can trust: live through the countdown, honest meters, audio-only Review
- **Pattern:** UXP-13 Preview truth
- **Sources:** OPEN_ISSUES#record-capture-tab (Owner decision 5, Capture-AV #7C/BP1: preview teardown before the countdown, with the unified Capture Source Hub deferred; Capture-AV #15: meter ballistics, peak-hold, clip latch, system-audio meter, and audio-only playback in `RecordReview` open for Capture UI polish)
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `Sources/LuttyApp` (no peak-hold or clip-latch code) and `Record/RecordReview.swift` (no audio-only path)
- **Recommendation:** (1) **Live through the countdown.** Camera and screen previews keep running through 3-2-1, so the framing seen at "1" is what records, and the hand-off to the writer has no black flash. This is Plan 82 Stage 3's Capture Source Hub. Until it lands, freeze the last preview frame under a "Starting…" label rather than going black. (2) **Meters.** Use standard ballistics (fast attack, about 300 ms release), a peak-hold tick held for 1.5 s, and a red clip latch that stays lit until clicked, with the tooltip "Clipped at 0:42 — lower the input level". When Mac audio is being captured, a second meter labelled **Mac audio** sits under the microphone meter. (3) **Audio-only takes.** Review plays a `voice.wav`-only take with a waveform, the shared transport and its marks on the waveform, instead of an empty stage.
- **Parity:** Monitoring only: nothing is undoable or recorded. `record run` JSON progress could add `peakDBFS` and `clipped` for headless runs. Review playback is view-only.
- **Extends:** Plans/82-record.md (Stage 3 Capture Source Hub); Plans/83-stream-NEXT.md; UX-116
- **Destination:** [64] `64-record-tray-media-and-timeline-integration-UI-NEXT.md`

### [68] `68-unify-tab-UI-NEXT.md` — Unify Tab
*new; Unify-thread sign-off; takes Unify UI from 62 Stage 3 and 72.* Items: 10.

#### UX-041 — Unify's first screen shows the path
- **Pattern:** UXP-1 Disclosure ladder · UXP-14 Learn in place
- **Sources:** H-record-unify-09
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#final-review-follow-up`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (`shots/video-unify.png`; `ax/video-unify.txt:3-5,29-43`; `UnifyPanel.swift:21-31` sets no `detail:`; the toolbar buttons are icon-only, `UnifyBrowser.swift:64-71`)
- **Recommendation:** Replace the empty black stage with a get-started state, and leave the true-empty-library state (Open a folder… / Go to Media) as it is. (1) Show one sentence, "Turn photos and videos into one finished reel.", above a ghost storyboard of 3–4 dimmed tiles with 1 2 3 badges and a transition glyph. (2) Offer two labelled buttons. **Add All Shown (6)** is the existing Add Visible in Order (`.selectVisible`), now with text and a count. **Choose a Template First** opens Template (O-7). (3) Today the instruction has three wordings. Replace them with one, used everywhere: "Or click files below to add them in play order — click again to remove." (4) The toolbar buttons carry text: "Add All Shown (6)" and "Clear Reel". On Unify, the selector header shows "0 in the reel", using the count string at `MediaSelector.swift:554`. "Reel" is O-7's output word, which overrides H-15's "video". (5) Pick the starting section by state (UXP-1): Template while the reel is empty. On the first add, reveal the Reel finish line and Template once per session, shrink the preview (already done), and swap the ghost strip for the real one. The Reel section stays visible but disabled, with the reason "Add media to export" (UXP-9). A one-time gloss reads "Reel — your finished video".
- **Parity:** none. It uses the existing `unify.add(visible)` and `unify.clear`. The tutorial target `reelAdd` must still anchor to the tray. Needs Unify-thread sign-off, because Plan 56 §Unify assigns the storyboard and its preview to that thread; no generator change.
- **Extends:** Plan 98 (Unify tutorial); Plans 70 and 71 (both assume a populated storyboard); Plan 56 §Unify.
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-042 — Unify templates previewed; overrides visible
- **Pattern:** UXP-13 Preview truth · UXP-3 What's applied
- **Sources:** H-record-unify-10 (part 2 needs the Unify thread)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#playback-storyboard-and-controls`
- **Severity:** major · **Effort:** M · **Confidence:** verified (11 tiles show a name only, with the detail only for the selected one; Before / After and Beat Sync appear both as tiles and as toggles; Use Defaults is conditional, `UnifyPanel.swift:189-226`, `ax/video-unify--expanded-p1.txt:48-52`)
- **Recommendation:** Keep the 11 recipes and the override engine. Rename the section **Template** and rename Look **Grading** (O-7). (1) Show four starter tiles first (Slideshow, Cinematic, Memories, Highlights), with live thumbnails from the reel's first shot and their existing `detail` sentence as a two-line caption. **More Templates…** expands the full grid in place. Hovering a tile previews it on the user's frame, with no undo step and no Automation record (UXP-13). Cache the thumbnails, because Plan 70 flags the main-actor cost of planning. Plan 72's twelfth template makes the starter set even more necessary. (2) Before / After and Beat Sync leave the grid and stay only as toggles that work with any template. (3) Show a persistent customised state. The Template header reads "Slideshow" or "Slideshow · Customised". Opening it lists the differences in words, for example "Photo duration 3 s (template: 5 s) · Transition: Cut (template: Dissolve)", above **Use Slideshow Defaults**. That button is always present and dimmed when nothing differs (O-21). (4) Grading holds the choice "Use the template's grading | Keep each file's edits", with Strength folded under it. H-10's alternative moves that choice under the template grid.
- **Parity:** **Flag.** Part (2) changes CLI and Automation semantics: `--style before-after|beat-sync` must map to Slideshow plus the toggle, with parity fixtures. That touches `Sources/LuttyCore/Unify/UnifyStyle.swift`, so it needs the Unify thread's sign-off. CLI `--style` keeps its identifier (UXP-8). Parts (1), (3) and (4) are UI-only, and undo is already covered by `HistoryDocument.reel`. Hover previews are never recorded.
- **Extends:** Plan 70 (planning cost); Plan 72 (twelfth template); Plan 71 §How tweaks interact with automatic planning.
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-043 — One Unify preview loop and one Play
- **Pattern:** UXP-13 Preview truth · UXP-6 Status line contract
- **Sources:** H-record-unify-11
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#playback-storyboard-and-controls`, `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`
- **Severity:** major · **Effort:** M · **Confidence:** verified (Frame | Draft appears only when `draftIsCurrent`, `UnifyBrowser.swift:292-294`; "Out of date" at `:371`; Render and Play Draft / Play Draft and the stale note sit in Reel, `UnifyPanel.swift:43-60`)
- **Recommendation:** Answer the user's one question, "am I seeing what I'll export?", with one Play and one status. (1) The tray is Unify's only transport. Reel's Render and Play Draft / Play Draft button goes, and Reel holds Export Reel… and the draft state. Tray Play always does the right thing: it plays a current draft, or renders and then plays, with progress shown on the Play button and in the status centre (UXP-6, background progress). (2) Remove Frame | Draft from the default path. Without a current draft, scrubbing shows frames under the passive stage label "Frame preview — press Play to watch it move" (UXP-4). Once a draft exists, scrubbing scrubs the draft. Experts keep "Show Frame Preview" in the storyboard's ⋯ menu. (3) In the storyboard header, plain causes replace the yellow "Out of date" and the note about implementation. While planning: "Updating…". On failure: "Couldn't update: <first warning>. Showing the previous version.", with Retry where possible. Keep the per-file issue rows. (4) The plan summary appears once, in the storyboard header. The Reel header detail carries length and state: "12 shots · 1:04 · Ready to export". (5) Play stays the render trigger, with no automatic render on every change. A shot click previews that shot (Plan 71's principle, brought forward). The same Play serves Plan 62's Storyboard | Timeline views.
- **Parity:** none (labels and placement; the draft machinery is unchanged). Needs Unify-thread sign-off, because the storyboard and the preview are that thread's surfaces.
- **Extends:** Plan 71 §Draft preview and §Selecting a segment; Plan 62 (Unify Storyboard | Timeline switcher); Plan 64 §2 (one transport and one timeline at a time).
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-044 — Unify ordering and removal by direct manipulation
- **Pattern:** UXP-12 Gesture grammar
- **Sources:** H-record-unify-12
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#playback-storyboard-and-controls`
- **Severity:** major · **Effort:** M · **Confidence:** verified (`draggable = order == .given`, `UnifyBrowser.swift:358`, used at `:483,519`; removal works only by clicking the file again in the tray, the context menu's "Remove from Video" at `:652,664`, or Clear)
- **Recommendation:** Apply UXP-12 to the storyboard. (1) Move the Order picker into the storyboard header, beside the summary, as a compact menu: "Order: As Selected ▾" (As Selected / Capture Date / Shuffle, plus Shuffle Again). Pacing keeps a mirror. (2) When Order isn't As Selected, tiles are visibly non-draggable: no lift and a not-allowed cursor. Their tooltip says "Set Order to As Selected to drag", with the picker one click away. (3) Make removal visible. A selected or hovered tile shows a ×, and Delete removes a focused tile on Unify. Both name the object, for example "Remove Shot 3 from Reel" (UXP-5, UXP-7), and both undo through reel history. Clicking the file again in the tray still removes it, and the context menu item is renamed **Remove from Reel**. Double-click opens the shot (Plan 71's shot section) and never removes it. (4) On badges, the large number is the play position, and the file title is the caption's first line. Grading and transition details move to the tooltip. Title and End cards are labelled, not numbered, so adding one never renumbers the shots, as O-2 does for freeze frames. (5) Files from other folders appear as tiles with a folder badge; the toolbar menu stays for removing them in bulk. Implement the Delete scope once, together with Plan 71's per-shot selection.
- **Parity:** The × and Delete use the existing undoable reel-history removal (`unify.remove`), so Automation records them as it does today. CLI removal follows Plan 71's `removed` override. Keep drag and drop, `EndDropZone` and Plan 70's excerpt grouping consistent. Needs Unify-thread sign-off.
- **Extends:** Plan 71 §Selecting a segment, §Tweaks and §CLI contract; Plan 70 §Storyboard reordering; Plan 62.
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-045 — Unify export as one finish line
- **Pattern:** UXP-2 Primary action header · UXP-15 Destination-first output
- **Sources:** H-record-unify-13
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#handoff-after-the-final-fixes`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (the section order at `UnifyPanel.swift:21-31` puts Format last; Save Reel Recipe… is disabled without a reason, `menus/video-unify--expanded-p1--unify-workflows.txt`; the status line's Undo already takes `historyReel`)
- **Recommendation:** Make Reel Unify's primary action header (UXP-2). It is pinned at the top and summarised when collapsed ("1:04 · Landscape 1080p · Ready"). It holds **Export Reel…** and one consequence line generated from the same `unify plan` the CLI reports: "Saves as MP4 (H.264) · Landscape 16:9 1080p · Blurred backdrop — Format". The Format link opens the Format section, which moves directly below Reel; no pickers are duplicated. When export is blocked, the line gives the reason as a link ("Add media to export"). After the first export, "Last: ~/Movies/Holiday.mp4 — Reveal" sits beside the button, and older export rows go to Jobs. Remove the section's own Undo/Redo pair (UXP-7), because the status line's Undo already acts on the reel. Demote the Unify Workflows menu (Record Steps per O-19, Apply Saved Workflow, Edit Workflows, Open Reel Recipe…, Save Reel Recipe…) to a ⋯ at the end of the Reel header row, with "Save Reel Recipe… (add media first)" when disabled. Name Format's canvases by orientation and destination (UXP-15), for example "Landscape 16:9 · YouTube" and "Instagram Reel 9:16" (O-7). In the storyboard's warning style, suggest an orientation, for example "5 of 7 clips are portrait — they'll sit over a blurred backdrop on Landscape. Switch to Instagram Reel 9:16?", with a one-click switch. This offers Plan 70's Auto canvas rule as a suggestion. Leave room for Plan 70's parts ("Exports 2 parts").
- **Parity:** CLI `unify run OUTPUT.mp4` naming is unchanged, and destination memory must respect background jobs. The canvas switch is one undoable option change recorded by Automation. Needs Unify-thread sign-off; Plan 70's Auto canvas rule is generator logic.
- **Extends:** Plan 70 §Parts, §Auto and its name-clash preflight; Plan 84 / 87 (Instagram Reel naming); Plan 59 (destination wording).
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-046 — Unify headers and menus show current values
- **Pattern:** UXP-3 What's applied · UXP-10 Command and menu contract
- **Sources:** H-record-unify-14 (parts 1–3; part 4 is in UX-023; part 2 is partly implemented; part 3 needs the Unify thread)
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#playback-storyboard-and-controls`
- **Severity:** minor · **Effort:** S · **Confidence:** verified (no `detail:` in `UnifyPanel.swift:21-31`; in the Record canvas menu, `RecordLayoutEditorCanvas.swift:700-830`, Fill / Fit / Flip already carry checkmark images at `:720-733` that the capture tool can't see, while Shape, the applied style, the borders, the shadow and the backdrop have none; Paste Part Style and Clear Visual Border are disabled without reasons, `:778-806`; the source rates this major in aggregate)
- **Recommendation:** (1) Every Unify section header shows its current effective value in the `detail:` slot. These are configuration sections, so they always show a value, with no label prefix (UXP-3), truncated in the middle with the full text in the tooltip. Reel: "1:04 · Ready". Template: "Slideshow · Customised". Pacing: "5 s photos · ≤12 s clips". Transitions and Motion: "Dissolve 0.8 s · Ken Burns". Grading: "Template grading · 100%". Titles and Captions: "None". Audio: "Keep · No soundtrack". Format: "Landscape 1080p · H.264". Values show the template default or the override, whichever is in effect. H-14's "Style:" prefixes are dropped per UXP-3. (2) In the Record canvas menu, add a ✓ to the current Shape, applied Built-in Style, Visual Border Frame, Solid Border, Soft Shadow and Backdrop (Fill / Fit / Flip already have one). Add reasons: "Paste Part Style (nothing copied)" and "Clear Visual Border (no border set)". Record's headers follow UX-114. (3) Bring the tooltips of Unify's sliders and pickers up to Record's standard: one sentence that leads with the consequence (O-18). For example, Longest clip: "Longer clips contribute their loudest N seconds; shorter clips play whole." The Unify thread must check each sentence against `UnifyPlanner`.
- **Parity:** none. Readouts and menu marks only, derived from the committed recipe the CLI reports. Part (3) depends on planner behaviour owned by the Unify thread.
- **Extends:** Plan 97 §2 (tooltip pattern); Plan 89 (Record layout studio menu); Plan 93.
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-211 — The Unify browser sorts and groups like Media, with Add Group in Order
- **Pattern:** UXP-5 Scope and target grammar
- **Sources:** plan53-stage6 (Batch and Unify browsers adopt the shared sort and group values; "Add Group in Order" for Unify)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in the Plan 53 status ("Unify browser grouping stays with the Unify thread") and Sources/LuttyApp (no "Add Group in Order")
- **Recommendation:** Needs the Unify thread's sign-off. (1) The Unify source browser adopts the Sort and Group values and headers that Media, Batch and the tray Grid already share, with Captured and Day as the default (O-16), so a shoot reads the same everywhere. (2) Group headers carry the same select-all checkbox and an **Add Group in Order** action. It appends the group's clips to the storyboard in capture order, as one undoable storyboard change, with the notice "Added 20 clips from 23 January · Undo". (3) Version stacks show only the keeper, and adding a stack adds its keeper. Rejected files are skipped, and the notice says so. (4) The Score and Moments sorts work here once clips are analysed.
- **Parity:** Add Group in Order is one undoable storyboard edit, recorded by Automation. The CLI equivalent is an ordered add through the existing `unify` storyboard commands; confirm the flag shape with the Unify thread.
- **Extends:** Plan 53 Stage 6; Plan 70 (Unify auto edit and Parts).
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-244 — Unify Storyboard | Timeline: one switch, a remembered choice, one selection
- **Pattern:** UXP-11 Labels over glyphs / UXP-5 Scope and target grammar
- **Sources:** plan62-stage3 (Storyboard | Timeline | Both toggle, UnifyTimelineAdapter), plan62-where-it-lives (Unify), plan62-risks-2
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in `Plans/62` status line (Stage 3 is owned by the Unify thread and not started). **Unify-thread sign-off required.**
- **Recommendation:** When the Unify thread wires the NLE timeline into Unify, present it as a second view of the same reel. (1) A labelled segmented control in Unify's toolbar: **Storyboard | Timeline**. Drop Plan 62's third option, "Both". Instead, Timeline keeps a one-row strip of storyboard thumbnails above the lanes when height allows, so there are two choices, not three. (2) Storyboard stays the default for first visits (O-1). The last choice is remembered as UI state, and Reset UI restores Storyboard. (3) One selection. Selecting a segment in either view selects it in the other and in the inspector. Reorder, remove and trim made in Timeline are the same undoable reel actions as in Storyboard (UX-044), named the same in History. (4) Transition joins and effect badges follow UX-084 and UX-089. Badges on Unify segments show only per-segment differences from the template (O-8). (5) On short windows Timeline uses the compact height (UX-243).
- **Parity:** The view switch is UI state. Reel edits made in Timeline are `HistoryDocument.reel` edits, recorded by `UnifyAutomation`, with CLI `unify timeline inspect` (Unify thread). Needs the Unify thread's sign-off (O-7).
- **Extends:** Plan 62 › Where it lives (Unify); Stage 3; Risks 2; Plan 71 (storyboard tweaks).
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-245 — Comic Split template: essentials first, a triptych card, honest short-list notes
- **Pattern:** UXP-1 Disclosure ladder / UXP-3 What's applied
- **Sources:** plan72-section3-panel-cut-layouts (17-control table), plan72-design-UI (Comic Split section, storyboard tiles, Wrap pill), plan72-worked-examples (1- and 2-clip warnings)
- **Severity:** major · **Effort:** M · **Confidence:** plan-sourced; status checked in `Sources/` (no `comicSplit` code; Plan 72 is not started). **Owned by the Unify thread; sign-off required.**
- **Recommendation:** Plan 72 puts about 17 controls in one Comic Split section. Ladder them so the template works with no tuning. (1) Under O-7, Comic Split is a **Template** tile, and its section opens when it is chosen. Its header summary reads "Marvel V-Cut · Black · 2.5 s / 3.5 s". (2) **Level 1:** Layout (five visual tiles), Border Colour chips, Triple Seconds and Solo Seconds. **Level 2 ("Panel Styling", collapsed):** Gutter Width, Slant, Hero Width, Outer Margin, Ink Outline, Corner Radius, Hero Shadow. **Level 2 ("Timing & Sound", collapsed):** Expand and Return transitions, Triple Audio, Subject Framing, Wrap Remainder. (3) Use plain labels: "Hero Width" (not "Center Width Bias"), "Wrap Remainder: Loop back to start · Drop extras · Play extras alone". (4) Storyboard cards show the mini-triptych with the hero marked, and wrapped cards carry a **Wrap** pill whose tooltip explains why clip a reappears. (5) Plan notes appear in the section, not only in plan JSON: with 2 clips, "Add a third clip for three different panels"; with 1, "Comic Split needs at least 2 clips" (UXP-9). (6) Portrait Orientation appears only when the canvas is portrait.
- **Parity:** Every option edit is a `UnifyWorkspace` undo step, recorded by `UnifyAutomation`, with the `--comic-*` CLI flags in Plan 72. Section open state is UI state. Unify-thread ownership applies to all of it.
- **Extends:** Plan 72 › Panel Cut Layouts & Comic Styling; Design › UI, Storyboard & Visual NLE Timeline Integration.
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

#### UX-292 — Unify storyboard cards report their own state
- **Pattern:** UXP-3 What's applied (with UXP-9 Explain the unavailable)
- **Sources:** OPEN_ISSUES#playback-storyboard-and-controls (surface frame extraction errors per item with Retry; Before/After legibility on short shots; posters checked against the outgoing transition; retained selections from earlier folders hard to find or remove)
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `UnifyBrowser.swift:210–229` (one storyboard-wide Retry, no per-card error state). Needs Unify-thread sign-off.
- **Recommendation:** (1) **Per-card problems.** A card whose frame can't be read shows a warning badge and the caption "Can't read this file. It may have moved or be offline", with **Retry** and **Remove from Reel** on the card. The rest of the storyboard keeps rendering. The storyboard-wide Retry stays for global failures such as a soundtrack issue. (2) **Before / After on short shots.** Hold the original for at least 0.5 s after the incoming transition before switching. Draw the "Before" and "After" labels on a dark scrim so they stay legible on bright frames. (3) **Honest posters.** Take each card's poster from its own shot after the outgoing transition, not from the previous shot's tail. (4) **Members from other folders.** Reel members outside the open folder carry a folder badge. The storyboard header says "2 from other folders — Show", which filters the storyboard to them; each has a visible × to remove it (UX-044).
- **Parity:** Remove from Reel undoes through reel history and is recorded like other reel edits. Retry is not an edit. `unify plan` should report a per-item `readError`, so the CLI explains the same failures.
- **Extends:** Plans/70-unify-auto-edit-and-parts.md; UNIFY-RESUME.md; UX-043, UX-044
- **Destination:** [68] `68-unify-tab-UI-NEXT.md`

### [96] `96-settings-and-configuration-pass-UI-NEXT.md` — Settings and Configuration
*renamed from 96-…-NEXT.md; extended.* Items: 13.

#### UX-118 — Settings opens on a calm, common section
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** J-settings-help-01
- **Severity:** critical · **Effort:** S · **Confidence:** verified (`settingsSection = .shortcuts` at `WorkspaceView.swift:17`; fallback to `.shortcuts` at `LuttySectionRegistry.swift:401`; enum order shortcuts, interface, editing, models, ai at `LuttySettingsPanel.swift:7-12`)
- **Recommendation:** Open Settings on a calm, common page (O-1). On the first visit and after Reset UI, both ⌘, and the rail land on Interface with Appearance expanded, because the theme swatches are the safest first setting. The search field (UX-119) is visible above the switcher. After that, remember the last Settings section as ordinary layout state, so returning users land where they left off. Reorder `SettingsSection.allCases` to Interface, Editing, On-Device Models, AI Generation, Shortcuts, which puts the 151-row key-binding editor last. Change the initial value (`WorkspaceView.swift:17`) and the registry fallback (`LuttySectionRegistry.swift:401`). No control moves. Keep the `settings.*` section ids and the enum raw values; otherwise saved collapse state is lost. Palette usage counts key off destination ids rather than order (`PaletteJump.swift:14`), so they are safe. This gives Settings a real starting page instead of A-02's "none". If Plan 96's thirteen-section structure lands, the same rule applies: land on Appearance, or on General if it holds the start-page and tooltip choices, and keep Keyboard last.
- **Parity:** None: navigation and view state, not undoable, not recorded by Automation. `view page settings` and palette destination ids are unchanged.
- **Extends:** Plan 96 "Settings screen structure" (lines 51–71), which proposes sections but not the landing page; Plan 57 §Default state.
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-119 — Search across Settings
- **Pattern:** UXP-14 Learn in place
- **Sources:** J-settings-help-02
- **Also from plans / OPEN_ISSUES:** `plan96-settings-screen-structure`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the only search fields are for shortcuts and AI models, `LuttySettingsPanel.swift:229,1068`; the registry has `summary` and `searchTerms`; CLI `settings list --search` exists, `LuttyCLI/Contract.swift:478`)
- **Recommendation:** Build Plan 96 Stage 3's search. (1) One field, pinned above the section switcher, with the placeholder "Search settings, e.g. tooltips". It filters the generated rows across all sections by title, summary and the registry's `searchTerms`, and results show breadcrumbs ("Editing › Place Names") and the current value. (2) Typing expands the sections that contain matches, reusing the shortcut search's expansion (`LuttySettingsPanel.swift:217-224`); clearing the field restores the earlier collapse state. (3) ⌘F focuses the field while Settings is open, using the existing Focus Search action. (4) Hand-built groups with no registry rows (On-Device Models, Remembered Tweaks, AI shelves) add jump entries so they can still be found. (5) The shortcut search and the AI model search stay as filters inside their sections, labelled "Filter shortcuts" and "Filter models", so nobody mistakes them for the Settings search. (6) No results: "No setting matches 'stabilise' — Search Help", linking to Help search (UX-127). (7) Matching and ranking come from the shared index (UX-126), so results equal `lutty-cli settings list --search QUERY`. Ship search before, or together with, any growth beyond five sections: Plan 96's thirteen sections without search would trade cryptic for overwhelming (J-03).
- **Parity:** Settings are not edits, so there is no undo or Automation. Search must match `settings list --search` through one shared matcher in LuttyCore.
- **Extends:** Plan 96 "Settings screen structure" ("A search field filters across sections", line 71) and Stage 3; Plan 93 "Settings: Opens Settings at that entry" (line 46).
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-120 — Readable Settings section names, and one AI home
- **Pattern:** UXP-8 Glossary and copy style
- **Sources:** J-settings-help-03
- **Also from plans / OPEN_ISSUES:** `plan96-settings-screen-structure`
- **Severity:** major · **Effort:** S · **Confidence:** verified (the visible words are "Keys|UI|Edit|Models|AI", the spoken titles differ, and palette titles differ again: `LuttySettingsPanel.swift:16-46`, `PaletteDestination.swift:115-119`)
- **Recommendation:** Show full section names in the existing switcher style, wrapping to two lines where needed: **Interface · Editing · On-Device Models · AI Generation · Shortcuts**, with Shortcuts last (UX-118). If the width won't allow it, use a vertical list of five rows (icon, full name, one-line detail) rather than abbreviations, and keep the one-line detail under the switcher (`LuttySettingsPanel.swift:112`). Change display strings only, keeping `SettingsSection` raw values and palette ids. In the same change, update the visible word, the VoiceOver title, the tooltip, `Page.detail` (`Page.swift:96`) and the palette titles ("Interface Settings", not "UI Settings"). The old words ("Keys", "UI", "Edit") stay as search synonyms. **One AI home.** The two AI sections split along a line users can predict: On-Device Models covers what runs on the Mac, and AI Generation covers the OpenRouter service. "AI" on its own always means AI Generation: Media's header switch keeps "AI" with the tooltip "AI Generation". Settings › AI Generation gains a connection row, "OpenRouter: Disconnected — Connect in AI Generation"; today the key lives only in `GenerationSheets.swift:120`. The Models banner is scoped: "These on-device models use the network only to download. AI Generation is separate — see Privacy." Finally, rename "Search & Profile" to "Search Shortcuts & Profile", or split it into a search field and a Profile menu.
- **Parity:** None, as long as ids are untouched. `view page settings` Automation names are unchanged. The palette keeps the old titles as synonyms.
- **Extends:** Plan 96 "Settings screen structure". Plan 96 proposes a different thirteen-section set (General … Advanced); if that lands it supersedes these names but keeps the rules: full names, Keyboard last, one meaning for "AI".
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-121 — Map every preference's homes
- **Pattern:** UXP-3 What's applied
- **Sources:** J-settings-help-04
- **Also from plans / OPEN_ISSUES:** `plan96-owner-decisions-2`, `plan96-owner-decisions-5`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (the taxonomy mismatch is confirmed: registry `SettingSection` values general/media/editing/…/advanced at `SettingsDescriptor.swift:4` against five UI sections; the inline Place Names button is at `MediaPanel.swift:573`)
- **Recommendation:** Show where each preference lives without moving controls out of context. (1) A duplicated preference keeps its inline home as primary. Its Settings row and search result show the current value, a scope label ("App", "This folder" or "This file") and a "Show Control" jump through `PaletteJumpModel`, which opens and highlights the inline control without committing anything. The cases are Layout (Settings › Interface, the View menu, the status toggles), Place Names (Settings › Editing, Media's "Turn On Place Names"), Enhance steps (Settings, the Enhance popover) and Remembered Tweaks (Styles, Settings). (2) Single-home inline preferences get a Settings link row: Close Gap (Ripple) on the timeline, the crop guide in Picture, SDR viewing in View, and the OpenRouter key in AI Generation. (3) Per-folder values (`input`, `auto` and `enhance` in `library.sqlite`) show both levels — "Enhance — This folder: Colour + Audio (app default: Colour)" — so a folder that behaves differently explains itself. (4) Generate the visible sections from the registry's `SettingSection`, or publish the mapping in code, so `settings list --section` names match what the app shows. (5) Move the misfits: "Export & Photos" out of Editing into an Export group, and Developer Mode out of Interface into Tools or Advanced.
- **Parity:** Jumps reuse `PaletteJumpModel`, and opening a control never commits an edit. If the CLI's section names change to match, keep the old names as aliases. Per-folder values are library data, not edits, and stay outside undo.
- **Extends:** Plan 96 Principles ("Is it better placed beside the feature… list it in Settings only as a link", line 23) and owner decisions 2, 5 and 9.
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-122 — Every registry setting visible; changed values marked
- **Pattern:** UXP-3 What's applied
- **Sources:** J-settings-help-05
- **Also from plans / OPEN_ISSUES:** `plan00-exp§4`, `plan96-owner-decisions-10`, `plan99-tools-metrickit`
- **Severity:** major · **Effort:** M · **Confidence:** verified (42 `SettingDescriptor(` entries; six sampled keys are referenced only in `LuttySettings.swift`, never in `LuttySettingsPanel.swift`; `isOverridden` at `LuttySettings.swift:457` drives only reset enablement)
- **Recommendation:** Make Settings complete and show what has changed, finishing Plan 96 Stages 3 and 4. (1) **Every descriptor is one row.** Today about half of the 42 descriptors have no row, among them `general.recentFolders.limit`, the preview, MKV and analysis cache sizes, `timeline.freezeFrame.defaultSeconds`, `text.title.defaultDurationSeconds`, `editing.history.maxEntries` and `editing.history.coalesceMs`, `editing.styleAuto.method`, `editing.crop.guide`, `editing.timeline.rippleDelete` and `appearance.viewer.*`. Tuning values go under one collapsed "Advanced" section per section. (2) **Changed and reset.** Each row shows a filled dot when overridden and has an inline reset for every row kind, pickers and toggles as well as sliders. The reset tooltip reads "Reset <setting> to <default>." (3) **Flags as text.** Registry flags appear as text on the row: "Needs restart", "Uses network", "Downloads a model". A row that needs a restart says so before the change is made. (4) **Changed only.** A "Changed only" toggle sits beside search once at least one override exists, mirroring `settings list --changed`, and collapsed section headers add "· 2 changed". (5) Inline-only values appear as link rows (UX-121). (6) **Order of work.** The unambiguous keys (caches, freeze-frame and title durations, recent folders, undo depth) ship now; the rest wait for Plan 96's owner decisions. This also makes existing copy true: the Freeze Frame tooltip quotes "2.0 s", which nothing in the app can change today.
- **Parity:** Settings are not edits and stay outside undo and Automation. Defaults that affect rendering are copied into the edit when used (Plan 96 rule, line 28), so saved edits still re-render the same and preview still matches export. Add the registry test "every descriptor appears exactly once in Settings".
- **Extends:** Plan 96 "The registry", Stages 3–4, and Verification "Generated UI" (line 265).
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-123 — A shortcut editor that teaches and shows scope
- **Pattern:** UXP-10 Command and menu contract
- **Sources:** J-settings-help-06, K-language-menus-10 (part: scopes)
- **Severity:** major · **Effort:** M · **Confidence:** plausible (conflicts resolve only after recording, consistent with `Shortcuts.swift:629`; scope separation is verified via `ShortcutScope.canOverlap` at `Shortcuts.swift:20-33`, which the conflict checker respects at `:629,677`. K-10's "silently shared keys" claim is excluded as wrong. The Global Recording Cues default was not checked)
- **Recommendation:** Make Settings › Shortcuts work as a reference as well as an editor. (1) Default view: groups collapsed, the search field visible rather than inside a section, and an "Assigned only" toggle that is on for the first visit, hiding the ~40 rows that read "—". (2) Each row shows its scope from `ShortcutScope` (Everywhere, Timeline, Brush & Retouch, Composite, Crop Editing), and rows that share a key across scopes are marked as intentional ("also: Composite Cut Scene in Composite"). (3) Replace "Shortcut options for X" tooltips with "Current binding: ⌘E. Click to record a new one." (4) Clicking the key pill records a new binding; ⋯ keeps Record Physical Key, Disable and Reset to Default, with one "About physical keys" note. A conflict shows inline in the row while recording, before the binding completes, instead of scrolling to Search & Profile (`LuttySettingsPanel.swift:252-260`). (5) "Find by pressing keys": pressing ⌘E lands on Quick Export. (6) Global Recording Cues are on by default only once Record has been used, otherwise off with a short explanation; both layout key sets sit under one heading, "Composite layouts — in Lutty / from any app while recording". (7) A printable HTML/PDF cheat sheet joins the JSON profile under Export…, generated from the action registry. Moving Pick Focus Point off F is optional and not needed for correctness; realigning tab numbers and assigning new default keys are in UX-024.
- **Parity:** Shortcuts are settings and stay outside undo and Automation. The profile JSON format is unchanged, and ShortcutAction and CLI action names are unchanged. Tutorials that quote keys need re-checking.
- **Extends:** Plan 96 "Settings screen structure" ("Keyboard: As today", line 66; this is new); Plan 98 "Reference documentation" (shortcut reference generated from the action registry, line 100); Plan 93 (shortcuts in palette rows).
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-124 — One privacy page
- **Pattern:** none
- **Sources:** J-settings-help-12
- **Also from plans / OPEN_ISSUES:** `OPEN_ISSUES#5-decisions-needed-for-the-feature-plans`, `plan00-privacy-copy`, `plan88-rules-and-privacy`, `plan94-rules-network`, `plan96-owner-decisions-4`, `plan96-privacy-section`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (privacy copy exists in four places: Place Names `LuttySettingsPanel.swift:947`, the Models banner, OpenRouter in `GenerationPanel.swift:128-172`, and the Photos note `:1032`; the registry flags `.usesNetwork` and `.requiresPermission` exist)
- **Recommendation:** Build Plan 96's Privacy section as an index, not a move. Settings gains a Privacy entry in its switcher, after AI Generation and before Shortcuts. It has one row per capability: Place names, AI Generation (OpenRouter), Model downloads, Camera, Microphone, Screen Recording, Photos, and Location on export once Plan 96's owner decision 4 settles it. Each row shows live state (Off, On, Not determined or Denied). Where a registry bool exists, the row holds the switch itself (for example `lookUpPlaceNames`). Otherwise it offers a "Show" jump to the owning control, or "Open System Settings" for system permissions. Each feature keeps its honest local explanation. The Models banner is scoped so it no longer reads as app-wide: "These on-device models use the network only to download. AI Generation is separate — see Privacy." Rows are generated from registry flags plus a permissions provider. A test fails any `.usesNetwork` descriptor that has no Privacy row. Permission state is read without prompting, and browsing Settings never triggers a permission request. The collapsed header summarises the state, for example "2 on · 1 not set".
- **Parity:** None: settings and system permission state, outside undo and Automation. Plan 96's Verification "Privacy defaults" (every network setting off on a fresh profile) still applies. `settings list --section privacy` should list the same rows.
- **Extends:** Plan 96 "Privacy section" (lines 108–116), section table row "Privacy" (line 65), and principle "Anything that sends data off the Mac is off by default and listed in one place" (line 29).
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-125 — Settings reset, export and recovery in one idiom
- **Pattern:** UXP-7 Reset and undo grammar
- **Sources:** J-settings-help-13
- **Also from plans / OPEN_ISSUES:** `plan96-settings-screen-structure`
- **Severity:** major · **Effort:** M · **Confidence:** verified (Reset All is `Button("Reset All", role: .destructive)` with no confirmation at `LuttySettingsPanel.swift:240-243`; in-body Restore buttons duplicate the section ↺ at `:646+695`, `:662+745` and `:654+820`; the Inspector toggle is at `:725-729`. J rated this minor, but major for the Inspector-hide trap)
- **Recommendation:** Give Settings one reset and recovery idiom, without ever making settings undoable. (1) **One reset.** Keep each section's ↺ and remove the duplicate Restore buttons in the bodies of Appearance, Layout, Tooltips and Enhance. (2) **Confirm what can't be undone.** Resets that clear more than one value (Reset All shortcuts, Reset cues, a section's Restore Defaults) confirm with a dialog naming the scope, with an "Export First…" button: "Reset all 151 shortcuts to their defaults? This can't be undone." Single-row resets don't confirm. (3) **Backup.** Settings Export… and Import… go in the Settings header menu, wrapping `settings export` and `settings import`. Import first shows the dry-run list of changes and unknown keys. Label it "All settings (shortcuts are exported separately)" until the profiles are unified. List the three backup stories (settings, shortcut profile, Remembered Tweaks) together. (4) **The Inspector trap.** Replace the Inspector show/hide toggle in Settings › Interface › Layout with a link row: "Inspector — hide with View › Hide Inspector (⌥⌘I)". Hiding the inspector from Settings hides Settings itself. The Timeline and Media toggles and the selector size stay. (5) A header note reads "Changes apply immediately. Edits to media are separate and undoable." Reset UI versus Reset Layout is settled in UX-021 (O-10).
- **Parity:** Settings stay outside undo and Automation. Import validates through the registry, as the CLI already does, and the round-trip test (export, reset all, import) must pass. The profile JSON formats are unchanged.
- **Extends:** Plan 96 Stage 5 (export and import), "Each section has Restore Defaults; each row has an inline reset" (line 71), and Verification "Round trip".
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-216 — On-Device Models: performance controls and update state
- **Pattern:** UXP-3 What's applied
- **Sources:** plan00-exp§4 (Compute Units picker, "Pause background analysis on Low Power Mode", "Remove older versions after upgrade"), plan00-exp§1 (`updateAvailable` state), plan00-status (Settings compute-unit and cache-limit controls not done)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in SettingsRegistry.swift (only `cache.analysis.maxMB` exists; no compute-unit or Low Power key) and OPEN_ISSUES.md ("Not done yet")
- **Recommendation:** Add a **Performance** group to Settings › On-Device Models (the UX-120 name), below Storage. Drive every row from the registry so that search (UX-119) and `lutty-cli settings` see them. (1) **Compute Units:** Automatic (default), CPU & Neural Engine, CPU & GPU or CPU Only, with the detail "Applies the next time a model loads." (2) **Pause background analysis on Low Power Mode:** on by default. (3) **Remove older model versions after update:** on by default. (4) The analysis-cache limit row belongs to UX-122. Show its live use beside it: "312 MB of 4 GB". (5) After a manifest version bump, model rows read "Update available · v2 (94 MB) [Update]", and offline use is never blocked. (6) Bind Plan 00's unbound "Open On-Device Models" command (see UX-024).
- **Parity:** These are preferences outside edit history. When the `LUTTY_ML_COMPUTE_UNITS` environment override is set, it wins, and the row says so.
- **Extends:** Plan 00 §Experience 4 and 1; Plan 96; UX-122.
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-217 — Shot Match defaults in Settings
- **Pattern:** UXP-3 What's applied
- **Sources:** plan31-settings ("Default Shot Match mode", "Auto-enable Skin-Aware when faces detected")
- **Severity:** polish · **Effort:** S · **Confidence:** plan-sourced; status checked in SettingsRegistry.swift (no Shot Match keys) and OPEN_ISSUES.md ("`Settings › Tools` Shot Match defaults", deferred)
- **Recommendation:** Plan 31 placed two defaults under "Settings › Tools", which no longer exists. Add them to Settings › Editing in a **Shot Match** group after Styles. **Match reference** offers "Include Reference Grade" (default) or "Source Only". **Skin-Aware when faces are found** is on by default. Both rows are registry-driven and searchable ("match", "reference", "skin"), and each has a one-sentence summary. The Match to… picker preselects the current default, and the Match Layer card's Graded/Source switch still controls each layer. Changing a default never alters existing matches.
- **Parity:** Preferences outside undo. CLI `grade match apply` reads the same keys as defaults when its flags are omitted.
- **Extends:** Plan 31 §Integration (Settings); Plan 96.
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-255 — Settings that seed new edits say so
- **Pattern:** UXP-13 Preview truth / UXP-8 Glossary and copy style
- **Sources:** plan96-principles ("Nothing that changes saved edits"), plan96-owner-decisions-1 (settings that affect rendered output)
- **Severity:** minor · **Effort:** S · **Confidence:** plan-sourced; status checked in `Plans/96` Stages (Stage 3, the generated screen, is not built; owner decision 1 is open)
- **Recommendation:** Plan 96 rules that a setting never changes how an existing edit renders. Rendering-related values (loudness target, Match Audio defaults, matte width and colour, default text font, freeze-frame and title durations) are copied into the edit when an action runs. Say that on the row, so users don't expect old work to change. (1) Each such registry entry carries an "Applies to new edits" flag, shown as row text in the same place as UX-122's "Needs restart": "Applies to new titles — existing titles keep their font." (2) Changing such a value shows a one-time inline note under the row: "Existing edits are unchanged. To update a file, change it in Text." The note includes a **Show Control** jump (UX-121). (3) The CLI `settings set` output adds `"appliesTo": "new-edits"`. (4) Settings that do change the view immediately (theme, tooltips, layout) carry no flag. This makes the preview-equals-export guarantee visible, not just tested.
- **Parity:** Settings stay outside edit history. The flag is registry metadata surfaced by `settings list/get`. Edits already capture the value used, per Plan 96 and Plan 92.
- **Extends:** Plan 96 › Principles; Owner decisions 1; UX-122 (row flags).
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-256 — A Start Page choice, so launch lands predictably
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** plan96-owner-decisions-6 (Start page: `LibrarySnapshot.page` exists but is ignored), plan96-settings-screen-structure (General: start page, what opens on launch)
- **Severity:** minor · **Effort:** S · **Confidence:** plan-sourced; status checked in `Plans/96` owner decisions (open) and the audit row "Start page | Library snapshot | Last page used"
- **Recommendation:** Resolve owner decision 6 with a visible choice rather than a hidden rule. (1) Add **Start Page** to Settings › Interface (General if that section is adopted): **Media (default) · Last Used Tab · Choose…**, where Choose lists the rail tabs. Media stays the default because it is UX-034's import-and-catalogue front door. (2) **Reopen Last Folder** (on) sits beside it. When off, launch opens Media's empty Open Folder state. (3) Record and Settings are never restored as a start page, even under Last Used. Record would reacquire devices on launch, so it falls back to Media with the status line hint "Record was open last time — Go › Record to return", using Record's tab shortcut from UX-024. (4) Launching with a file or folder passed in (Finder, CLI `open`) overrides the setting and opens the tab that fits the file. (5) The palette lists the setting.
- **Parity:** A registry preference (`general.startPage`, `general.reopenLastFolder`) with `settings get/set`, outside edit history. Not recorded by Automation.
- **Extends:** Plan 96 › Settings screen structure (General); Owner decisions 6; UX-034; UX-118.
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

#### UX-284 — On-Device Models settings finish the job: storage, compute policy, updates
- **Pattern:** UXP-3 What's applied (with UXP-9 Explain the unavailable)
- **Sources:** OPEN_ISSUES#on-device-ml-foundation ("Not done yet: Settings UI controls for compute-unit policy and analysis-cache limit … `ShortcutAction.openModels`"; update-available status deferred, eng #4e); OPEN_ISSUES#shared-analysis-cache ("Large payloads … and storage controls remain in Plan 00"; Empty Analysis Cache only in Lutty Tools)
- **Severity:** minor · **Effort:** M · **Confidence:** issue-sourced; status checked in `Sources/LuttyApp` (no compute-unit UI), `LuttyApp.swift:44` (Empty Analysis Cache only in the Lutty Tools menu) and `BackgroundJobsTray.swift:9` (`openModels` is only a Jobs-row callback, with no ShortcutAction)
- **Recommendation:** In Settings › On-Device Models (UX-120's name): (1) **Storage.** A summary row, "Models 143 MB · Analysis cache 1.2 GB of 4 GB", then a cache limit picker (1 / 2 / 4 / 8 GB / No limit) and **Empty Analysis Cache…**, mirrored from Lutty Tools. It confirms first, because emptying the cache can't be undone (UXP-7 allows a confirmation here). (2) **Performance.** "Run models on: Automatic (recommended) · Neural Engine · GPU · CPU only", with the caption "Automatic falls back when a model can't use the Neural Engine". It mirrors `LUTTY_ML_COMPUTE_UNITS`, and the environment variable wins when set, which the row says. (3) **Per-model status.** Each row reads Installed, **Update available** (after a manifest bump, with an **Update** button), or Damaged with **Repair**. An older install must never show as a verification failure. (4) Add an unbound `openModels` ShortcutAction, so the palette's "Models Settings", a Lutty Tools item and the Jobs link share one command.
- **Parity:** The new controls are `SettingsRegistry` descriptors, kept outside edit history and reachable through `lutty-cli settings`. `analysis clear`, `models fetch` and `models verify` exist; `models list` should add `updateAvailable`. Nothing touches the render, so preview/export parity is unaffected.
- **Extends:** Plans/00-ml-foundation-NEXT.md (storage controls, compute units); Plans/96-settings-and-configuration-pass-NEXT.md; UX-120, UX-122
- **Destination:** [96] `96-settings-and-configuration-pass-UI-NEXT.md`

### [93] `93-command-palette-UI-NEXT.md` — Command Palette and Shared Search
*renamed from 93-command-palette-NEXT.md; extended.* Items: 1.

#### UX-126 — One search index for the palette, Settings and Help
- **Pattern:** UXP-14 Learn in place
- **Sources:** J-settings-help-02 (part), J-settings-help-08 (part) (A-shell-10 part 4, the palette in the menus, is in UX-023)
- **Also from plans / OPEN_ISSUES:** `plan93-stage2`, `plan98-in-place-help-palette`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the palette has only five coarse Settings destinations, `PaletteDestination.swift:115-119`; no tutorial entries exist. Plan 93 line 11's "⌘K is unbound today" is stale: `.commandPalette` defaults to ⌘K at `Shortcuts.swift:526`)
- **Recommendation:** Build one index in LuttyCore (extending `PaletteIndex.swift`), generated from registries — ShortcutActions with their synonyms, `Page` destinations, `PaletteDestination` control anchors, every settings-registry row (title, summary, `searchTerms`), every tutorial (`TutorialGuide`) and help topic, What's New bullets, and every retired glossary word as a synonym (UX-001). Serve it to three front ends with one matcher and one ranking: prefix, then word start, then fuzzy, with ties broken by recent use. The ⌘K palette shows every kind. Settings search shows setting rows, with a footer such as "3 actions and 1 tutorial match — Open in Palette". Help search shows tutorials and topics first, then settings and actions. The palette's five Settings destinations become one entry per setting, which opens Settings at the row with the existing highlight. Tutorial entries ("stabilise" finds Stabilise Handheld Video) start the tutorial or open Help filtered to it. Disabled rows carry their UXP-9 reason. Help jumps never cancel a running tutorial or commit an edit; they reuse `openInspectorSection` (`PaletteJump.swift:318`). Correct Plan 93's stale "⌘K is unbound" line in the same change.
- **Parity:** Palette rows run the same handlers as shortcuts, so History and Automation need nothing new. `lutty-cli palette search QUERY` returns the new kinds (setting, tutorial, topic) with enabled state. `settings list --search` uses the same matcher, so app and CLI results agree. Starting a tutorial is run state, not an edit.
- **Extends:** Plan 93 Design ("One index, built from registries", line 58), the "What it searches" table (Settings row, line 46) and Stage 2; Plan 96 "The registry" ("The command palette… Every setting is a searchable entry", line 45); Plan 98 "Help in the palette" (line 92) and the Help page's "Search" (line 111).
- **Destination:** [93] `93-command-palette-UI-NEXT.md`

### [98] `98-help-and-tutorials-pass-UI-NEXT.md` — Help, Tutorials and Onboarding
*renamed from 98-…-NEXT.md; extended.* Items: 6.

#### UX-127 — Help that answers from where you are
- **Pattern:** UXP-14 Learn in place
- **Sources:** J-settings-help-08
- **Also from plans / OPEN_ISSUES:** `plan98-the-help-page`, `plan98-in-place-help-help-link`
- **Severity:** critical · **Effort:** M · **Confidence:** verified (the Help inspector is only the Tutorials and Feedback sections, `TutorialViews.swift:94-147`; `CommandGroup(replacing: .help)` removes the macOS Help search, `LuttyApp.swift:77-79`; no tutorial palette entries; no section has a help link)
- **Recommendation:** Build Plan 98's Help structure in the inspector idiom, shipping it with today's nine tutorials rather than waiting for all eighteen. (1) Sections, in order: Start Here (the first-run checklist, UX-129, plus Edit a Video and Style a Photo); By Job (Photos, Video, Sound, Many Files, Record and Present, Automate); Search Help (a field over the shared index, UX-126, covering tutorials, topics, settings and actions); Reference (Shortcuts opens Settings › Shortcuts filtered, Settings opens Settings search, Command Line opens the generated CLI reference). (2) Help opens calm, with Start Here and Tutorials expanded (UX-014) and one hint line: "Tip: ⌘K finds any control, setting or tutorial." (3) "Feedback" becomes "Last Tutorial" and stays hidden until a completion exists (the existing reveal at `TutorialViews.swift:142`), or its card moves into the coach (UX-128). (4) `LuttyDisclosure` headers gain an optional "?" help link app-wide, opening Help filtered to that section's tutorial or topic, and empty states link to their matching tutorial. (5) The Help menu returns with "Lutty Help ⌘?" (which restores macOS menu search), Tutorials, What's New and Keyboard Shortcuts; these are listed here and built in UX-023.
- **Parity:** Help jumps must not cancel a running tutorial or commit edits; they reuse `openInspectorSection`. `lutty-cli tutorial list --group NAME` (Plan 98) mirrors the By Job groups. Topic content is data, so it needs no Automation.
- **Extends:** Plan 98 "Three layers of help" (line 13), "The Help page" (lines 105–113), "A help link on each inspector section" (line 89) and "Help in the palette" (line 92).
- **Destination:** [98] `98-help-and-tutorials-pass-UI-NEXT.md`

#### UX-128 — A tutorial curriculum: order, progress, resume
- **Pattern:** UXP-14 Learn in place
- **Sources:** J-settings-help-09
- **Also from plans / OPEN_ISSUES:** `plan98-behaviour`
- **Severity:** major · **Effort:** M · **Confidence:** plausible (nine guides in a flat grid, `LuttyCore/TutorialGuide.swift:92-166`; fixed 94 pt cards at `TutorialViews.swift:124`; completion navigates to Help at `TutorialViews.swift:217-222`; the spotlight blocks other controls at `GuidedTutorials.swift:99-107`)
- **Recommendation:** Wrap the coach, which is already excellent, in a course. (1) **Order.** Cards run Start Here (Edit a Video, Style a Photo), then the By Job groups (UX-127). (2) **Length.** Show "~2 min · 6 steps" under each subtitle instead of only in the tooltip. Allow two-line titles, so the 94 pt card height grows and "Stabilise Handheld Video" and "Slow Motion & Freeze Frames" are no longer cut off. (3) **Progress.** Store a completion tick per guide as a setting (a set of guide ids). (4) **Resume.** Store the guide and step on Cancel, Pause or quit, and show "Resume: Edit a Video, step 4" at the top of Help and as a ⌘K entry. The callout gains Pause, which releases the spotlight's block on the window. (5) **Skip Step.** It sits beside "Step n of m" and Cancel, for steps that can't be completed (a missing model, a refused permission), and the recap lists skipped steps. Cancel confirms only when progress would be lost without Resume. (6) **Finish in place.** On completion, stay where you are: the coach card becomes the completion card (recap, Reveal Output, and a "Next: Fix the Sound" button), mirrored into Help › Last Tutorial, instead of jumping to Help.
- **Parity:** `tutorial verify` event files must still pass. Flag that Skip needs a "skipped" step outcome that `tutorial verify` and `tutorial check` accept. Pause, Resume and Skip are run state. Completion ticks and the resume point are settings, not Automation records.
- **Extends:** Plan 98 "Behaviour" ("A tutorial can be left and resumed", line 79; "offers a way past", line 81; "the next suggested tutorial", line 82) and "The Help page" (progress marks, line 113). Staying in place on completion and the Skip button are new.
- **Destination:** [98] `98-help-and-tutorials-pass-UI-NEXT.md`

#### UX-129 — First-run guide and timely tips
- **Pattern:** UXP-14 Learn in place
- **Sources:** J-settings-help-10
- **Also from plans / OPEN_ISSUES:** `plan94-catalogue-tipkit`, `plan98-in-place-help-first-run`
- **Severity:** major · **Effort:** M · **Confidence:** verified (`shots/00-launch.png` shows no welcome; grep finds no TipKit, firstLaunch or onboarding code in LuttyApp. The tooltip-duration part is carried by UX-003)
- **Recommendation:** Give first use a gentle slope. (1) A first-run checklist as Help › Start Here — Open a Folder → Try Enhance (E) → Export, each ticked when done. It is also shown once in the status line's tip slot (UX-006), as "New here? Start the 2-minute tour", until dismissed. The dismissal is stored as a setting, and the checklist stays reachable from Help. (2) On first launch, Media › Library says it is showing samples: "Practising on Lutty examples — Open Folder for yours", using the existing example detection. (3) Four to six one-time TipKit tips, each appearing at the moment its feature becomes useful: after the third Auto Adjust, Remember My Tweaks; on opening a second long clip, Find Moments; on the first Batch selection, Workflows; with two or more files selected, View Together (Multi); after a region is first hidden, the status-line toggles; and once, ⌘K. Each tip can be dismissed, and a global "Show Tips" switch sits in Settings › Interface beside Tooltips. (4) Tips and the checklist prompt never appear during a tutorial, while recording, or while a mode is active (gate on `tutorials.run == nil`, Record idle and no mode bar). Tips are Level-1 disclosures (UXP-1) and never open sections uninvited. The tooltip-duration change is in UX-003.
- **Parity:** None: settings and view state. Tip, checklist and dismissal state live in settings registry entries, outside undo and Automation. Tutorials must not be disturbed by tips.
- **Extends:** Plan 98 "In-place help": "Timely tips" (line 87) and "First-run guide" (line 90), and Stage 5.
- **Destination:** [98] `98-help-and-tutorials-pass-UI-NEXT.md`

#### UX-130 — What's New for users
- **Pattern:** UXP-1 Disclosure ladder
- **Sources:** J-settings-help-11
- **Also from plans / OPEN_ISSUES:** `plan98-in-place-help-whats-new`
- **Severity:** major · **Effort:** M · **Confidence:** verified (Updates leads with Unreleased and lists v0.9.0…v0.1.0, all collapsed; "Current" logic exists at `UpdatesPanel.swift:43-52`, but `CHANGELOG.md` has no 0.10.0 section, so no Current marker shows)
- **Recommendation:** Turn Updates into two layers built from the same changelog. (1) **What's New card at the top.** It covers the range of versions since the user last looked. It holds three to five benefit-led bullets, hand-picked with a `whatsNew` flag in the changelog parser. Each bullet has "Try It" (a palette jump to the feature) and "Tutorial" where one exists. The card is marked seen when viewed, and the last-seen version is a setting. (2) **Release History below**, collapsed. Current is pinned first. Unreleased is left out of release builds and kept in dev and capture builds. The technical bullets stay here, below the fold, and the changelog remains the only source of the copy, with nothing forked into Swift. (3) Help search (UX-126) filters the bullets. (4) **After an update.** The first launch offers "Updated to 0.11 — See What's New" once in the status line's tip slot, and the Help menu's What's New opens the card. (5) A release-script check fails when the bundle version has no CHANGELOG section, which is why 0.10.0 shows no Current marker.
- **Parity:** None. The seen marker is a setting. The changelog stays the single source for the app and the docs.
- **Extends:** Plan 98 "In-place help: What's New" (line 91) and Stage 5. Pinning Current, hiding Unreleased and the since-last-seen range are new.
- **Destination:** [98] `98-help-and-tutorials-pass-UI-NEXT.md`

#### UX-218 — Tutorials for Smart Masks and Depth Blur
- **Pattern:** UXP-14 Learn in place
- **Sources:** plan10-integration ("Mask a Subject" tutorial, `smartMasks`), plan11-integration and plan11-stage5 ("Depth Blur & Haze" guide)
- **Severity:** minor · **Effort:** M · **Confidence:** plan-sourced; status checked in Sources/LuttyCore/TutorialGuide.swift:92-95 (the guides are video, photo, batch, workflows, unify, cull, shot-match, stabilise and speed; none covers smart masks or depth)
- **Recommendation:** Add the two guides that Plans 10 and 11 specified, and place them in UX-128's curriculum under a By Job group, "Fix part of a picture". (1) **Mask a Subject** (`smartMasks`) on `Sony-RX100V-Flower.ARW`: add a layer, choose Subject, turn on Overlay, use Duplicate Layer with Inverted Mask, adjust both layers and export. (2) **Depth Blur & Haze** (`depth`) on the same RAW: expand Depth Effects, use Pick Focus on the flower, raise Blur, add Haze and export. Both use bundled models, so they work offline. On a build without the model, the coach anchors on the inline model card (Plan 00's tutorial anchors). Both must pass `tutorial verify`. A short **Retouch a Blemish** guide can follow later; Plan 14 has none.
- **Parity:** Tutorials only. Add `tutorial verify smartMasks|depth` scenarios to Scripts/test_cli.py, and update the tutorial list in its `preview_and_tutorial` scenario.
- **Extends:** Plan 10 §Integration; Plan 11 §Integration and Stage 5; Plan 98; UX-128.
- **Destination:** [98] `98-help-and-tutorials-pass-UI-NEXT.md`

#### UX-287 — Guided tutorials never touch the user's work, and recover from detours
- **Pattern:** UXP-14 Learn in place
- **Sources:** OPEN_ISSUES#help-tutorials-for-batch-workflows-and-unify (Open follow-ups: Reel not cleared; Unsaved draft; Pausing early; Untitled drafts; Dimmed Batch grid; Enhance steps unticked)
- **Severity:** major (a tutorial can save into the user's open draft and export the user's whole reel) · **Effort:** M · **Confidence:** issue-sourced; status checked in `AutomationWorkspace.swift:28,115` (drafts are still always "Untitled Workflow"; there is no "Tutorial Workflow" anywhere in Sources)
- **Recommendation:** (1) **Own draft.** Record a Workflow records into a draft named "Tutorial Workflow", reused on every re-run. An open, unsaved user draft is set aside untouched and restored when the tutorial ends or is cancelled. (2) **Own reel.** If the reel already has members, Make a Reel asks at its first step: "Your reel has 6 files. Start a tutorial reel instead? [Start Fresh] [Use My Reel]". Start Fresh stashes the user's reel and restores it afterwards (needs Unify-thread sign-off). (3) **Detours.** Steps that depend on recording advance only while recording on the sample. If recording is paused from Lutty Tools or stops on an error, the callout says "Recording paused — press Record Steps to continue" and the step waits. (4) **Right target.** On Batch, the select step targets the Batch grid instead of the tray, so the grid is no longer dimmed. (5) **Disabled targets explain themselves.** When a step's target is disabled, the callout repeats the UXP-9 reason: "Apply is off because every Enhance step is unticked. Tick one in Settings › Editing › Enhance."
- **Parity:** Stashing and restoring a draft or reel must not add undo entries or Automation records. Steps the tutorial teaches record as normal. `tutorial show` is unchanged; update the `preview_and_tutorial` CLI scenario for the new draft name.
- **Extends:** Plans/98-help-and-tutorials-pass-NEXT.md; Plans/55-selection-batch-and-workflows.md (tutorials); UX-128
- **Destination:** [98] `98-help-and-tutorials-pass-UI-NEXT.md`

---

## 5. Proposed plan changes

Following the owner's naming rule, every plan in the UX overhaul is a `NN-<name>-UI-NEXT.md` file:
- seven new plans (65–69, 73, 74);
- nine existing UI/UX plans that are renamed and extended (34, 57, 58, 62, 63, 64, 93, 96, 98).

Plan 97 has effectively been carried out by this review. It moves to the end of the Deferred list as `97-ui-polish-pass-LATER.md`, and its still-useful content moves into Plan 65 (section 9.3). Feature plans with only a minor UI slice keep their names; their open UI items now live in the UI plan that owns the tab or surface (section 9.4).

Item ranges below cover the 130 review items, the four owner items (UX-131–134) and the items found by scanning the plans and `OPEN_ISSUES.md` (UX-200 onwards). Section 4 has the full list per plan.

### 5.1 The UI-NEXT plan set

| Plan | Title | Status | Scope | Review items | Owner items | Plan and backlog items | Depends on |
|---|---|---|---|---|---|---|---|
| `65-ux-foundations-UI-NEXT.md` | UX Foundations: Principles, Patterns and Glossary | **new** | Plan 97's principles (1–13) plus the six principles and fifteen patterns of section 2; the glossary and tooltip style sheet; a component and token guide and the theme-literal check (from 97 §2 and deliverables 3, 4 and 6); shared components: summary generator, mode bar, status contract, scope words, disabled-reason helper, reset and undo grammar, menu contract, starting section, primary action header; the screen atlas and workflow step-count method (from 97 §1 and §3), reused for verification | UX-001–016 | — | see §4 [65] | ui-foundation-proposal (done) |
| `57-sections-reset-and-layout-fixes-UI-NEXT.md` | Shell, Navigation and Layout | rename + extend | Rail grouping, labels and pinning; header switches; layout vocabulary; tray per surface; Collapse All; menu bar; tab shortcuts; **left/right bias** | UX-017–020, 022–024 | UX-133, UX-134 | see §4 [57] | 65 stages 1, 2 and 7 |
| `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md` | Split Status Trays and Info Area | rename + extend | Preview tray (toggles, Undo/Redo with last-command read-out, resets, Jobs, History); info area (identity, scope, applied, mode, progress); reset separation | UX-021 | UX-131, UX-132 | see §4 [58] | 65 stages 2, 3 and 5 |
| `66-transport-and-preview-UI-NEXT.md` | Transport and Preview | **new** | Transport row grouping and labels; scrubber and Preview Speed; Enhance front door; hold-to-Compare; canvas gestures; stage identity; Multi preview; Moments and Save Frame menus. Takes the preview and transport UI follow-ons from 56, 90 and 60 | UX-025–033 | — | see §4 [66] | 65 stages 1, 4 and 7; 58 |
| `67-media-library-and-culling-UI-NEXT.md` | Media Library, Selection and Culling | **new** | Import and catalogue first; selection channels; one filter; a selector that scales; AI Generation destination; canonical thumbnail menu; Info and Moments; Cull mode; Pick/Reject; Cull scores; sort and group defaults. Takes the UI slices of 51, 53, 54 and 56 | UX-034–040, 092–095 | — | see §4 [67] | 65 stage 5; 58 (scope read-out) |
| `34-brush-layers-adjustments-UI-NEXT.md` | Styles Tab: Brush, Layers, Masks and Adjustments | rename + extend | Styles order and starting section; tile behaviour; target pill; Source & Recipes; Library previews; Auto and Match; overflow menus; resets; slider hierarchy; labels; brush mode; stack order | UX-047–058 | — | see §4 [34] | 65 stages 1, 3 and 4 |
| `69-picture-tab-UI-NEXT.md` | Picture Tab: Explicit Crop, Destinations and Task Order | **new** | Explicit crop mode with no silent commit; one meaning of zoom; frequency order; destinations; saved per-ratio crops; geometry commit rule; guides; Retouch and Depth as tools; photo vs video; summary at rest; Stabilisation settings before analysis; the safe-zone guide's single home. Takes the UI slices of 14, 41, 84 and 11 | UX-059–069, 117 | — | see §4 [69] | 65 stages 3 and 4; O-3, O-4, O-14, O-17 |
| `73-audio-and-text-UI-NEXT.md` | Audio and Text: Task-First Controls | **new** | Loudness first; EQ task presets; Cleanup in words; rumble and wind fix; one mute and one remove; labelled waveforms; Text by job with previews; the words first; tokens; resets | UX-070–079 | — | see §4 [73] | 65 stages 1, 3 and 6 |
| `62-visual-nle-timeline-UI-NEXT.md` | Visual NLE Timeline | rename + extend | Trimming; safe gestures; named targets; Shot naming; difference badges; Shot Speed; freeze; Ripple; "⋯" menu; lanes; navigation chrome; titles on the timeline. Takes the UI slices of 42 and 54 | UX-080–091 | — | see §4 [62] | 65 stages 1 and 7; O-2, O-8 |
| `74-export-and-batch-UI-NEXT.md` | Export and Batch | **new** | Primary action header and consequence line; one decision and one button; scope; preset legibility; Photo \| Video; framing contract; destination; Apply family; Quick Export; crop/preset reconciliation. Takes the UI slices of 59 and 85–88 | UX-096–107 | — | see §4 [74] | 65 stages 3, 5 and 8; 67 |
| `63-visual-workflow-node-editor-UI-NEXT.md` | Visual Workflow Editor | rename + extend | Task order, visible run scope, "Record Steps"; List stays the default view | UX-108 | — | see §4 [63] | 65 stage 8; 74 |
| `64-record-tray-media-and-timeline-integration-UI-NEXT.md` | Record Tab | rename + extend | Always-visible Record button; readiness checklist; simple capture first, studio on request; slot states; one home and one undo for layout; inspector order; tray follows the stage; recording and after-Stop feedback. Takes the UI slices of 80, 81, 83 and 89 | UX-109–116 | — | see §4 [64] | 65 stages 2 and 8 |
| `68-unify-tab-UI-NEXT.md` | Unify Tab | **new** (Unify-thread sign-off) | First screen shows the path; templates previewed; one preview loop; ordering and removal; one finish line; headers show values. Takes the Unify UI follow-ons from 62 Stage 3 and 72 | UX-041–046 | — | see §4 [68] | 62 Stage 3; Unify thread |
| `96-settings-and-configuration-pass-UI-NEXT.md` | Settings and Configuration | rename + extend | A calm first section; search; readable names; mapped homes; changed values; shortcut editor; Privacy page; reset idiom; the registry row for the layout side | UX-118–125 | (UX-134 row) | see §4 [96] | 65 stage 1 |
| `93-command-palette-UI-NEXT.md` | Command Palette and Shared Search | rename + extend | One index serving the palette, Settings search and Help search | UX-126 | — | see §4 [93] | 96 |
| `98-help-and-tutorials-pass-UI-NEXT.md` | Help, Tutorials and Onboarding | rename + extend | Help search and reference; in-context entry; curriculum and progress; first-run guide and tips; What's New | UX-127–130 | — | see §4 [98] | all of the above (documents the settled UI) |

### 5.2 Dependency order

```
Level 0   65 UX Foundations ── stages: 1 glossary/copy → 2 status contract → 3 summaries →
          4 mode bar → 5 scope + disabled reasons → 6 reset/undo → 7 menus/icons/gestures →
          8 starting section + primary action header
             │
Level 1   57 Shell & layout (incl. left/right bias) ── 58 Split trays & info area
             │                       (58 needs 65.2/65.3/65.5; 57 needs 65.1/65.7)
Level 2   66 Transport & preview   34 Styles   69 Picture   73 Audio & Text   62 Timeline
             (each needs 58 for status output; 69 needs O-3/O-4/O-14; 62 needs O-2/O-8)
Level 3   67 Media & culling ──► 74 Export & Batch ──► 63 Workflows        64 Record
Level 4   68 Unify (after 62 Stage 3, Unify thread)     96 Settings ──► 93 Palette index
Level 5   98 Help, tutorials & onboarding (What's New and the first-run guide may start after 57/58/96)
Deferred  97-ui-polish-pass-LATER (re-run as a full-app review after Level 5)
```

**Why this order:**
- Every plan writes labels and status text, so the glossary and the status contract come first.
- The split trays (58) are where the summary, scope and mode read-outs appear, so they land before the tabs that feed them.
- The left/right bias (57) changes the region hosts that 58 and every popover depend on. It is therefore built in Level 1, before the tabs add new popovers.
- Media scope (67) precedes Export and Batch (74), which display its counts.
- Unify waits for 62 Stage 3 and for the Unify thread.
- Help comes last, as Plan 98 intends.

**Running work in parallel** (`AGENTS.md`): at Level 2, at most two compiling agents at a time, for example 34 + 69 or 66 + 62. Plans 73 and 67 are the next pair.

---

## 6. Suggested sequencing

### 6.1 Quick wins (S effort, critical or major)
Ship these first, each within its destination plan. Most need only the glossary (65 stage 1) or nothing.

| # | Item | Severity | Plan |
|---|---|---|---|
| 1 | UX-006 slice: clear tool hints on tab switch (one-line precedence fix in the status input) | major | 65 |
| 2 | UX-109 The Record button is always visible | critical | 64 |
| 3 | UX-118 Settings opens on a calm, common section | critical | 96 |
| 4 | UX-092 A labelled Browse \| Cull, where Cull replaces the filter | critical | 67 |
| 5 | UX-093 Visible Pick and Reject controls | critical | 67 |
| 6 | UX-021 Separate Reset Edits from Reset UI (order, glyphs and read-out per OA-1) | major | 58 |
| 7 | UX-120 Readable Settings section names, and one AI home | major | 96 |
| 8 | UX-018 Header switches look switchable | major | 57 |
| 9 | UX-026 Label the file-acting transport controls; remove duplicate reset glyphs | major | 66 |
| 10 | UX-031 Preview identity and the Export stage label | major | 66 |
| 11 | UX-083 One name and unique numbering for timeline pieces (after O-2) | major | 62 |
| 12 | UX-088 Prune the timeline "⋯" menu | major | 62 |
| 13 | UX-070 Audio headers show state | major | 73 |
| 14 | UX-073 Cleanup in words, with reference points | major | 73 |
| 15 | UX-074 The rumble and wind fix on its own | major | 73 |
| 16 | UX-065 One guides control with clear names | major | 69 |
| 17 | UX-067 Photo and video show their real differences | major | 69 |
| 18 | UX-068 Picture at rest says what changed | major | 69 |
| 19 | UX-117 The safe-zone guide: one setting, one control | major | 69 |
| 20 | UX-038 AI Generation: a visible destination and result | major | 67 |
| 21 | UX-100 Photo \| Video means the same thing in Batch and Export | major | 74 |
| 22 | UX-102 Destination visible, with an example filename | major | 74 |
| 23 | UX-103 One Apply-to-selection family | major | 74 |
| 24 | UX-105 Quick Export shows its payload | major | 74 |
| 25 | UX-114 Record inspector in task order | major | 64 |
| 26 | UX-012 The icon-only policy (a written rule; unblocks 9 and 14) | major | 65 |

UX-133 (rail: Settings and Help at the bottom, no divider) is also S effort and can ship with this batch.

### 6.2 Foundations that unblock everything else
Build Plan 65's stages in this order:
1. Glossary, autos and tooltips: UX-001–003.
2. The status contract, together with Plan 58's split trays: UX-006, UX-131, UX-132.
3. The summary generator: UX-004.
4. The mode bar: UX-005, with UX-029's Original label.
5. Scope words and disabled-reason predicates: UX-007, UX-010.
6. Reset and undo grammar: UX-008, UX-009, UX-016.
7. Menu, icon and gesture contracts: UX-011–013.
8. Starting section and primary action header: UX-014, UX-015.

Plan 57's left/right bias (UX-134) and rail change (UX-133) land alongside stage 2, because they move the region hosts that the trays and popovers depend on. The rest of Plan 65 (UX-200–207: accessibility baseline, slider behaviour, states contract, token guide, workflow targets, system feedback) runs in parallel as non-blocking slices.

### 6.3 Then the rest, by level (section 5.2)
1. **The critical per-tab items**, as soon as their pattern exists:
   - UX-047 (Styles order);
   - UX-057 (brush mode);
   - UX-059, UX-060, UX-062 (Picture);
   - UX-071, UX-077, UX-078 (Audio and Text);
   - UX-080–082 (timeline);
   - UX-025, UX-028, UX-029 (transport);
   - UX-034, UX-035 (Media);
   - UX-096–098 (Export);
   - UX-108 (Workflows);
   - UX-110 (Record permissions);
   - UX-119, UX-126, UX-127 (search and Help).
2. **The remaining major items**, plan by plan in the section 5.2 order.
3. **Minor and polish items** last within each plan, and Unify (68) after Plan 62 Stage 3 with the Unify thread.
4. **Help and tutorials (98)** after everything else settles.
5. **Deferred Plan 97** re-runs the expert review on the finished overhaul.

---

## 7. Conflicts and decisions for the owner

Each decision lists its options neutrally. The option the triage assumed in section 4 is marked *(assumed)*, so that the items read consistently; any choice can be swapped without restructuring the plans. Decisions that reverse an earlier owner-approved plan are flagged **[revises plan N]**.

| # | Decision | Options | Raised by | Items affected |
|---|---|---|---|---|
| O-1 | **First-visit disclosure** [revises plan 57] | (a) One starting section open on the first visit and after Reset UI; later choices are remembered *(assumed)*. (b) Keep Plan 57's all-collapsed default, and fill the void with one line of help. (c) Change only Settings and Help (J-07). | A-02, J-07, E-01, G-02, H-01, H-09, I-01 | UX-014 and every per-tab ordering item |
| O-2 | **The noun for a piece of the timeline** | (a) **Shot** ("Shot 3", Shot Speed); a freeze is its own kind, never numbered; "section" stays for inspector sections *(assumed)*. (b) **Section** ("Section 3", Section Speed); "shot" stays for detection input. | D-04 and L-08 for (a); K-04 for (b) | UX-001, UX-083, UX-084, UX-085, CLI human-readable output |
| O-3 | **Picture crop entry** (changes README-documented behaviour) | (a) Picture opens calm; crop editing starts on Edit Crop, `C`, or dragging a handle *(assumed)*. (b) Keep auto-entry on opening the tab, but show the mode bar ("Crop editing — Return applies · Esc discards"). | A-13, F-01 and L-06 for (a); C-07 assumes (b) | UX-059, tutorials, CLI captures |
| O-4 | **A pending draft when leaving a tab or file** | (a) An explicit Apply / Discard / Keep editing choice when the draft has changed *(assumed)*. (b) The draft stays pending and visible (mode bar) until the user returns. (c) Today's silent commit. Ruled out, because it breaks "nothing is committed silently". | F-01, L-06 | UX-005, UX-059, UX-064 |
| O-5 | **Enhance's first press** | (a) The first press per media kind opens the popover with outcome lines; later presses run directly *(assumed)*. (b) Always run, and show an after-run summary only. | C-04 | UX-028 |
| O-6 | **Names of the automatic tools** | Enhance / **Auto Adjust** / **Normalise Source** / Input Profile are agreed. For the learned offset: (a) action "Remember My Tweaks", value "Auto Adjust + my tweaks" (E-02) *(assumed)*; (b) "My Auto Adjust" (K-02). | K-02, E-02, C-04 | UX-002, UX-028, UX-052 |
| O-7 | **Unify vocabulary** (Unify-thread sign-off needed) | Sections: (a) **Template** and **Grading** (K) *(assumed)*; (b) keep **Style**, with Look folded in as Strength (H). Output: (a) keep **Reel**, with the Instagram preset always "Instagram Reel" *(assumed)*; (b) rename to **Video** (H). | K-01, K-14, H-10, H-15 | UX-001, UX-042, UX-045, UX-046 |
| O-8 | **Effects on the timeline** [revises plan 62 §4] | (a) File-wide effects appear once at the lane head; per-shot badges show only differences *(assumed)*. (b) A separate global-effects lane (L-08). (c) Keep badges on every clip (Plan 62). | D-05, L-08 | UX-084 |
| O-9 | **Text labels in the transport** [revises plan 56's "plain icons in a row"] | (a) Permanent short labels on controls that act on the file or enter a mode; view controls stay icon-only *(assumed)*. (b) Labels until each control is first used, then icon-only (C-02). (c) Icon-only, with grouping alone. | C-01, C-02 | UX-012, UX-025, UX-026 |
| O-10 | **Layout vocabulary and View-menu pruning** | (a) The region is named "Inspector" everywhere: Hide/Show Inspector in the status line and View menu, with the tray tooltip "Expand Preview — hides the inspector". Remove Reset Layout, Cycle Media Selector Size and Hide Media Selector from the menu *(assumed; A-06)*. (b) Keep "Expand Preview (Hide Inspector)" as the visible name and keep the menu items (C-09). | A-06, C-09 | UX-019 |
| O-11 | **The home and default of the safe-zone guide** [revises plan 84's default] | (a) One global view setting, shown as the same control in Picture › Guides, Text and Export › Framing; default Off (Plan 84) *(assumed)*. (b) The same, but defaulting to "Follow export preset" (F-04c, F-07, I-06). (c) Remove it from Text altogether (G-11). | G-11, I-06, F-04, F-07 | UX-117, UX-062, UX-065, UX-101 |
| O-12 | **Spelling in display strings** | (a) British: Colour, Normalise, Centre, Stabilisation *(assumed; K)*. (b) American throughout. Today the app mixes them: "Color" in Enhance, "Licences" in menus. | K-12, C-04, E-03 | UX-001 and every string |
| O-13 | **Style Library tile previews** (README and DESIGN disagree) | (a) The user's current frame, with the sample scene as fallback while rendering *(assumed)*. (b) Keep the fixed sample scene, labelled as such. | E-07 | UX-051 |
| O-14 | **The commit rule for framing edits** | (a) Straighten, rotate and lens apply live, with one undo step per gesture; only the crop box is a draft with Apply *(assumed)*. (b) Every geometry edit is a draft until Apply. | F-06 | UX-064 |
| O-15 | **Browse \| Cull labels** [revises plan 58 §2] | (a) Text labels "Browse" and "Cull" *(assumed)*. (b) Keep Plan 58's icon segments, and add a visible mode name in the section header. | B-02 | UX-092 |
| O-16 | **Media's default sort and grouping** [revises plan 53] | (a) Capture date first, grouped by day or burst *(assumed)*. (b) Keep Sort = Name. | B-08 | UX-095 |
| O-17 | **Where Compare and zoom live** | (a) In the transport's Preview (view) group, with Plan 60's viewer bar adopting it *(assumed)*. (b) A top-right viewer bar, as Plan 60 assumes. | C-05, C-10, F-02 | UX-029, UX-030, UX-060 |
| O-18 | **Tooltip style** [amends plan 97 §2] | (a) Title Case control names; a body of one or two sentences (what it changes, then scope or reversibility); about 3 s display (K-12, J-10) *(assumed)*. (b) Plan 97's sentence case, one line of detail. | K-11, K-12, J-10 | UX-003 |
| O-19 | **Workflows' recording verb** | (a) "Record Steps" *(assumed)*. (b) "Capture Steps", or keep "Record". | I-10, H-15 | UX-108 |
| O-20 | **Unavailable sections on stills** | (a) Keep Stabilisation visible and disabled with "Video only", as implemented in `146323e` *(assumed)*. (b) Omit it on stills (F-09). | F-09 | UX-067, UX-010 |
| O-21 | **Reset arrows at default** | (a) Always shown, dimmed, with "Nothing to reset", as implemented in `146323e` *(assumed)*. (b) Hidden at default (E-10d, F-11). | A-11, E-10, F-11 | UX-008, UX-054 |
| O-22 | **Styles section order** [revises plan 34 B1] | (a) Style Library first, then Adjustments, Style Layers, and Source & Recipes, with a source-problem badge that raises Source when needed *(assumed)*. (b) Keep Plan 34's "the stack first" order, and open the Library by default. | E-01, E-06; plan33-styles-order (Plan 33 also put the Library below the adjustments) | UX-047, UX-050, UX-055 |
| O-23 | **Rail grouping and labels** (Plan 97 says changes to tab order or placement need the owner's agreement one by one) | (a) Two more dividers (Edit / Make / App), no reorder, label under the selected tab, all labels on hover *(assumed)*. (b) Dividers only. (c) No change. | A-01 | UX-017 |
| O-24 | **Changes to the Unify generator** | Removing two near-duplicate styles from the grid (H-10 part 2) changes how CLI `--style` reads, and planner-behaviour wording (H-14 part 3) touches `Sources/LuttyCore/Unify/`. The Unify thread decides. | H-10, H-14 | UX-042, UX-046 |


**Owner additions: conflicts with reviewers and decisions remaining.** Each owner idea is kept; how the reviewers' items were adapted is in "Owner additions".

| # | Owner addition vs reviewer view | Resolution | Still open |
|---|---|---|---|
| OA-1 | **Resets on the right of the preview tray** (owner) vs **Reset UI at the left, beside the toggles** (A-09; Plan 57 item 5's original spec; K-09). | Owner kept. The resets are separated by order (Reset UI · Jobs · History · Reset Edits), by glyph, and by a read-out confirmation (UX-021, UX-131). | Confirm that order, or keep them adjacent as the owner listed them. |
| OA-2 | **Two trays**, a preview tray plus an info area (owner) vs **one full-width status line with zones and precedence** (A-08, L-09; Plan 58 consolidation; `146323e`). | Owner kept. Reviewers' zone and precedence rules now apply per tray (UXP-6). | Where Show Inspector lives when the inspector is hidden: the preview tray (assumed, so all three regions are recoverable from one place, as A-06 asked) or the View menu only. |
| OA-3 | **No divider bar in the rail; Settings and Help at the bottom** (owner) vs **two more hairline dividers for Edit / Make / App** (A-01). | Owner kept. The App group is conveyed by bottom pinning. Edit/Make is shown by labels and hover captions, with no line (UX-133). | Whether a plain spacing gap between Text and Record is acceptable. It is not a bar, but it is a visual grouping cue. |
| OA-4 | **Left/right bias setting** (owner). No reviewer conflict. A-06's "one layout home" applies, so the side appears in Settings › Interface, the View menu and the palette (UX-134). | — | Default (Right assumed). Whether the rail always stays on the outer edge (assumed) or sits next to the preview. Whether the tray's internal zone order mirrors (assumed not). |
| OA-5 | **Naming rule** (`-UI-NEXT`): which existing plans count as "mainly UI/UX". | Renamed: 34, 57, 58, 62, 63, 64, 93, 96, 98. Kept as feature plans, with their UI items moved: 11, 14, 33, 41, 42, 51, 53, 54, 59, 72, 80–89, 90, 94, 99 (section 9). | Confirm 63 (Milestone 1 core is done; the remaining canvas work is UI), 93 (its Stage 1–2 core is shipped) and 96 (part registry and CLI) as UI plans. Confirm the new numbers 65–69, 73 and 74. |
| OA-6 | **Plan 97 → `97-ui-polish-pass-LATER.md`** (owner). | Its principles, glossary, component and token guide, atlas and workflow step counts, accessibility audit and interaction-detail checklist move to Plan 65 (section 9.3). The LATER file keeps only a short "re-run a full-app review after the UI-NEXT set lands" scope. | Whether the accessibility audit (97 §6) belongs in 65 (assumed) or in 99. |

**Other reviewer disagreements resolved by synthesis, with no owner choice needed:**
- **Mode bar placement.** The on-canvas pill is chosen over inspector-only, because the inspector can be hidden. The inspector target bar and the status line stay as mirrors (UXP-4).
- **Header summary format.** Edit sections are blank at default; configuration sections always show their value (UXP-3).
- **Hiding versus disabling.** Disable inside sections and menus; replace a whole group with one line only when its object does not exist (UXP-9).
- **Where the scope read-out lives.** In the status line, plus a filter chip in the selector (UXP-5).
- **The scrubber.** The transport bar becomes progress plus coarse seek, and the ruler is the precise scrubber. These were complementary proposals (C-03, D-12), now merged.
- **Placement of Reset UI.** The left of the status line, beside the region toggles. This was Plan 57's original spec; A-09 and K-09 agree.

---

## 8. Appendix

### 8.1 Excluded parts of review findings
No review finding was excluded whole; every exclusion is a sub-claim or part. There are 67 entries; where two writers recorded the same exclusion in different words, both lines are kept. The reasons are:
- factually wrong (often a capture artefact);
- already implemented in the current code (`main` at `0fae324`, which the captures match);
- purely visual;
- conflicts with a constraint;
- an alternative variant the coordinator did not adopt. These are kept as owner options in section 7, so they are recorded rather than lost.

- **K-language-menus-05 (part: ✓ on the current value in single-choice pickers)** — already implemented. `LuttyPicker` (`EditorControls.swift:280-286`), `BatchGroupedPresetPicker` (`ExportPresetViews.swift:652-656`) and the Auto Method menu (`StylesPanel.swift:507`) draw a checkmark image. The capture dump records only `NSMenuItem.state` (`LuttyUICapture.m:64`), so the checkmarks never appeared in `menus/*.txt`. UX-011 keeps only an audit of the custom menus (Record part menus, `StyleContextMenus.swift`, `TextOverlayMenu.swift`).
- **K-language-menus-08 (part: render photo-preset group titles as disabled headers)** — already implemented. They are SwiftUI `Section(...)` headers (`ExportPresetViews.swift:648`), which macOS draws as unselectable headers; the dump flattens them.
- **K-language-menus-06 (part 1, second half: separator defects in the auto-options, auto-frame-options, photo-preset and View › Safe-Zone Guides menus)** — factually wrong, most likely a capture artefact. These are SwiftUI `Section("Auto")`/`Section("Method")` headers (`StylesPanel.swift:492,504`) and `Section(category…)` (`ExportPresetViews.swift:648`), which the dump prints as plain items between separators. Re-check only if a rendered screenshot shows a defect.
- **K-language-menus-10 (part: "8 keys silently shared" / true collisions)** — factually wrong. Every listed pair (F, B, 1/2, [ ], ↩, ⌫) is scope-separated through `ShortcutScope.canOverlap` (`LuttyCore/Shortcuts.swift:20-33`), and the Settings conflict checker respects scopes (`:629,677`). Only the visibility of scope stands (UX-123). Moving Pick Focus Point to ⌥F is kept as optional, not required.
- **K-language-menus-04 (part: "Section" as the timeline unit; "Split into Sections at Cuts"; "Section Speed"; "Section 1 · 0.00–2.00 s")** — conflicts with coordinator decision O-2 (Shot; "Section" is reserved for inspector sections). The glossary in UX-001 uses Shot, Shot Speed and Freeze instead.
- **K-language-menus-02 (part: "My Auto" → "My Auto Adjust" as the visible name)** — conflicts with O-6: the action is Remember My Tweaks. "My Auto Adjust" is kept as a palette synonym (UX-002).
- **E-styles-02 (part a: keep the bare word "Auto" on the Adjustments button)** — conflicts with O-6, which names it Auto Adjust (UX-002).
- **H-record-unify-15 (part: Unify output word "video"; rename the Reel section to "Video")** — conflicts with O-7: the output stays Reel, with Reel Cover and "Instagram Reel" (UX-001 glossary).
- **E-styles-10 (part d: hide per-slider reset arrows until the slider is non-neutral, hovered or focused)** — conflicts with O-21: ↺ is always present and dimmed at default, as implemented in `146323e` with `resetAction(disabled:)` in `LuttyDisclosure.swift:82`. UX-054 excludes the same part.
- **F-picture-09 (part: omit Stabilisation entirely on stills)** — conflicts with O-20: Stabilisation stays visible and disabled with "Video only", already built at `StabilisationControls.swift:50-51,71`. UX-010 states the hide-or-disable rule.
- **D-timeline-06 (part 3, first half: disable Audio Pitch on clips with no audio track)** — already implemented: `.disabled(!workspace.hasAudioTrack)` at `SegmentSpeedPopover.swift:218`. UX-010 keeps only the ask that the no-audio note become the control's stated reason.
- **A-shell-10 (part 5 evidence: File menu items "disabled without a reason")** — factually wrong, a capture-timing artefact. Open Folder, Add Media and Import Styles are disabled only while `!workspace.loadedExamples` (`LuttyApp.swift:86-91`), and the menu bar was dumped without `[menu update]` (`LuttyUICapture.m:220`). The general rule (disabled menu items reuse palette reasons) stays in UX-010.
- **C-preview-02 (part 2: icon plus text until first use, then icon-only)** — conflicts with O-9: this is recorded as an option and not adopted, because adaptive chrome changes under the user (UX-012). It may also be excluded under UX-026.
- **A-shell-01 (part 3: scope wording in the Batch rail tooltip)** — already implemented. The Batch rail tooltip already reads "Apply edits to the selected files and export them. Also here, from the title: Workflows…" (`ax/00-launch.txt:143`).
- **A-shell-10 (part: "File items disabled without a reason")** — factually wrong; this is a capture artefact. Open Folder, Add Media and Import Styles are disabled only while `!workspace.loadedExamples` (`LuttyApp.swift:86-91`), and the main menu was dumped without `[menu update]` (`Scripts/ui-capture/LuttyUICapture.m:220`). The general rule, that disabled menu items reuse the palette's reasons, stays in UX-023.
- **K-language-menus-09 (part: File menu disabled, and the critical escalation that rests on it)** — factually wrong; the same capture artefact as above (`LuttyApp.swift:86-93`, `LuttyUICapture.m:220`).
- **K-language-menus-09 (part: duplicate ⌘z / ⌘h / ⌘w shortcuts on Redo, Hide Others and Close All)** — factually wrong; this is a capture artefact. `dumpMenu` prints ⌘ plus the key equivalent and ignores `keyEquivalentModifierMask` (`LuttyUICapture.m:65`).
- **A-shell-10 / K-language-menus-09 (part: delete the system Undo/Redo pair outright)** — conflicts with a constraint. The system pair is the responder-chain text-field undo, so deleting it would break undo in text fields. UX-023 instead keeps one visible pair that names and performs the text undo while a field has focus.
- **B-media-01 (part: File › Open Folder… / Add Media Files… shown `[disabled]`)** — factually wrong; the same load-time capture artefact (`LuttyApp.swift:86-91`).
- **C-preview-02 (part 2: Expand and Full Screen show icon + text "until each has been used once, then icon-only")** — conflicts with coordinator decision O-9 (UXP-11: adaptive chrome changes under the user). It is recorded as a noted option, and the controls stay icon-only.
- **C-preview-12 (part: rename "Set as Reel Cover" to "Set as Cover Frame")** — conflicts with coordinator decision O-7, which keeps "Reel Cover" as the name of the reel's opening still. UX-033 keeps the name, adds a tooltip, and mentions the rename as the alternative.
- **B-media-06 (part 3: a visible centred grab pill on the selector's drag edge)** — visual-only. The behaviour stays in UX-037: the existing hit area, a resize cursor on hover, and double-click to switch between half and full height.
- **H-record-unify-14 (part 2: checkmarks for Framing (Fill Slot / Fit Whole Source) and Flip Horizontal in the Record canvas menu)** — already implemented, as checkmark images at `Record/RecordLayoutEditorCanvas.swift:720-733`. The capture tool records only `NSMenuItem.state`, not item images, so the reported "0 ✓" is partly an artefact. The remaining checkmarks (Shape, Built-in Style, borders, shadow, backdrop) stay in UX-046.
- **E-styles-01 (part: Library opens by default only while the file is unedited)** — conflicts with a constraint: UXP-1 and O-1 use one global starting section per tab, then remember the user's choices. Section state is global (`LuttySectionRegistry.swift:79`), so a per-file default would make the panel change under the user. UX-047 mentions it as the variant not adopted.
- **E-styles-10 (part d: hide per-slider reset arrows until non-neutral)** — conflicts with a constraint: under O-21 the ↺ is always present and dimmed at default, as implemented in `146323e` (per-subheading `.resetAction`, `LuttyDisclosure.swift`).
- **A-shell-11 (part 3: move the Styles "Whole Image" chip into the Style Layers header)** — conflicts with a constraint: Plan 34 §B1 pins the target bar so it stays visible while the stack scrolls and carries the brush Done exit (`StylesPanel.swift:687-725`). UX-049 meets the concern another way: the bar shows only when there is a choice.
- **F-picture-01 (part: status-line hint "Cropping — drag handles · Return applies · Esc cancels")** — conflicts with the framework: under UXP-4 and UXP-6, tool hints live in the mode bar and the status line only mirrors the active mode. UX-059 puts the same text in the crop mode bar.
- **F-picture-03 (part: Stabilisation second in Picture, video only)** — conflicts with an implemented owner choice: `146323e` (CHANGELOG "Stabilisation at End of Picture") moved Stabilisation to the end on purpose, with `LuttySectionRegistry.swift:125`. UX-061 keeps it as an owner alternative.
- **F-picture-04 (part: ratio plus safe-zone guide in "one undoable framing step")** — conflicts with a constraint: Plan 84:62 makes guides view-only (not undoable, not recorded). UX-062 rephrases it as one undoable ratio edit plus a separate view-state change to the guide.
- **F-picture-05 (part a: the save button shrinks to icon-only once a variant exists)** — conflicts with UXP-11 and O-9, under which controls that act on the file keep a text label. UX-063 changes the label to "Update Saved 9:16 Crop" instead.
- **F-picture-09 (part: add a "Range: whole clip / from playhead" control to Retouch on video)** — already implemented: each retouch edit has a Video Range with Full Clip / Use Playhead (`RetouchControls.swift:783-812`, shipped in `51350bf`, before 0.10.0). UX-067 only adds a hint that points to it.
- **F-picture-11 (part: hide reset icons at defaults)** — conflicts with a constraint: O-21 keeps the dimmed ↺, as implemented in `146323e`.
- **L-complex-state-07 (part: an applied list with count, eye bypass, select and delete; "bypass needs a stored flag")** — already implemented: "Retouch Layers (n)" offers per-edit visibility (`RetouchStroke.visible`, `Retouch.swift:352`; undoable "Show/Hide Retouch Edit", `WorkspaceRetouch.swift:472-478`), select, reorder, delete, opacity and Video Range (`RetouchControls.swift:665-812`), plus a header count (`:102-105`). It renders only while the Retouch tool is active and the file has edits. The capture showing no rows on the "Dodge-retouched" clip is unexplained, so verify it with a new capture. UX-066 keeps the remaining work: the list visible without entering the tool, row parameter summaries, centring on click, numbered overlays and a worded header count.
- **G-audio-text-01 (part: neutral glosses `Cleanup · Off`, `Equalizer · Flat`, `Level · Normalize off · 0 dB`)** — conflicts with a constraint: UXP-3 says edit sections are blank at default. G's own cross-report note flags the inconsistency. UX-070 keeps the non-default summaries.
- **G-audio-text-01 (part: header text `Match to another clip…` with an ellipsis)** — conflicts with a constraint: O-18 reserves "…" for actions that open a dialog. Adapted in UX-070 to the header `Match to Another Clip`, with the button keeping `Match to…`.
- **G-audio-text-02 (part 3: "gate measurement on section expansion")** — conflicts with a constraint: O-1 makes Loudness the starting section, so it is open on the first visit. UX-071 replaces this with background, cancellable, cached measurement.
- **G-audio-text-06 (part: "the tray-audio-popover capture is missing")** — factually wrong (stale): `T/shots/tray-audio-popover.png` and `T/ax/tray-audio-popover.txt` exist (written 03:15, after the report). The recommendation stands.
- **G-audio-text-10 (part: premise "timed titles don't appear on the timeline")** — factually wrong: `SingleClipNLEAdapter.swift:285-296` builds a Text lane whenever text overlays exist, and D-timeline's edited capture shows it (`ax/complex-video-timeline-edited.txt:41-42`). The real gaps (click-only bars, overlap, no row timing) remain in UX-091.
- **L-complex-state-13 (part a: "optionally tint the processed waveform outline")** — visual-only, and it is optional in the source. Provenance is carried by the tile outline and header text in UX-072.
- **L-complex-state-13 (part a: "flags are derived" for EQ provenance)** — factually wrong for EQ: `AudioEQPreset.matches` needs exact gains, so the originating preset can't be derived after a band moves. UX-072 proposes a stored `eqPresetID`, or a nearest-curve fallback.
- **L-complex-state-08 (part 3: "renumber sections sequentially including freezes, Shot 1…5")** — conflicts with a constraint: O-2 says a freeze is never numbered as a shot (UX-083).
- **D-timeline-05 / L-complex-state-08 (part: "the 2× shot has no readable speed badge at Fit")** — disputed: the capture never applied 2×. Shot durations sum to 8 s plus a 2 s freeze, and the popover reads "2.40 s (from 2.40 s source)". The claim is untested, so it is not used as evidence in UX-084.
- **D-timeline-02 (part: "keep the old gestures behind ⌥-double-click")** — conflicts with a constraint: UXP-12 says double-click never destroys.
- **D-timeline-06 (part 3, first half: disable Audio Pitch on silent clips)** — already implemented: the pitch mode buttons are `.disabled(!workspace.hasAudioTrack)` (`SegmentSpeedPopover.swift:218`).
- **D-timeline-06 (part: "the popover floats outside the window")** — likely factually wrong: the screenshots are composites of all windows, so this is probably a capture artefact. The anchoring ask is kept in UX-085.
- **D-timeline-07 (part 1: select the new freeze on insert)** — already implemented: `selectedTimelineSegment = id` after insert (`WorkspaceTimelineRetime.swift:372`).
- **D-timeline-07 (part 1: Speed on a selected freeze shows "Freeze length" as its primary field, 0.1–10 s)** — already implemented: `FreezeFramePopover` (`SegmentSpeedPopover.swift:599-660`) shows Hold Duration (0.1–60 s) and Remove when a freeze is selected (`TimelineEditor.swift:437-438`). ⋯ also has "Remove Selected Freeze Frame" (`TimelineEditor.swift:365-368`).
- **D-timeline-07 (part: premise "insert-only, no visible way to adjust or remove")** — factually wrong (overstated): adjust and remove exist but are poorly signposted. UX-086 is downgraded from major to minor.
- **D-timeline-12 (part 5: "Undo mislabel", status "Added a 2.0 s freeze frame" vs "Undo Add Moment")** — factually wrong: the capture added two moments after the freeze (`lutty_ui.py:600-616`), so the Undo label is right and the status line is stale. That is covered by UX-006.
- **D-timeline-12 (part 2: one scrub story, timecode format, duplicate corner clock)** — not excluded, but moved to UX-027 per the cluster map. It is listed here so it isn't read as dropped.
- **D-timeline-11 (part 1: the label "Mute in Export")** — not adopted. G's "Mute Audio" with a scope-stating tooltip was chosen, because mute also silences preview. It is mentioned as the alternative in UX-075.
- **B-media-03 (part: the label "Unmark (U)")** — conflicts with a constraint: the glossary term is **Clear Mark**. Adapted in UX-093.
- **B-media-07 (part 3: a zero-state reason for Auto-Pick)** — already implemented: Auto-Pick shows "No burst groups detected" when there are no groups (`CullInspectorControls.swift:161-164`). The reason is still missing for Reject Flagged.
- **I-batch-export-02 (part b: move the deliver Export section below Output Settings)**: conflicts with a constraint. UXP-2 chooses a top-pinned primary action header, because it is the only placement that survives every expanded state. UX-097 pins Export at the top and retires the separate deliver section instead.
- **I-batch-export-04 (part: WhatsApp subtitle "Small file · ≤16 MB")**: already implemented. `ax/video-export--expanded-p1.txt:77` shows the tile value `1280 px · ≤ 16 MB`.
- **I-batch-export-04 (part: "up to 60 fps" on Reel and Shorts)**: already implemented. Both tiles already read `1080 × 1920 · 60 fps` (`ax/video-export--expanded-p1.txt:73,76`). The remaining problem is that they are now identical to each other, which UX-099 addresses.
- **I-batch-export-05 (part: Poster Frame subtitle "Still from video · JPEG/PNG")**: already implemented in substance. The tile value is `JPEG / PNG still` (`ax/video-export--expanded-p1.txt:86`).
- **I-batch-export-05 (part: Batch segment auto-follows the selection)**: already implemented for single-kind selections (`WorkspaceExportPresets.swift:381-389`). UX-100 extends it to the current file and to mixed majorities rather than re-specifying it.
- **I-batch-export-06 (part: "Batch has no framing preview, violating preview = export")**: factually wrong as framed. The constraint is that preview and export render the same pixels for the edit. Batch's preview shows the edit correctly; it just lacks an export-frame view. The Batch export-frame preview is kept as a feature in UX-101.
- **I-batch-export-06 (part: default Safe-Zone to Follow Export Preset for social presets)**: conflicts with a constraint. The guide is one global, view-only setting (`safeZoneGuideBinding()`, `WorkspaceInstagram.swift:12`; Plan 84 default Off; O-11), so a per-preset default would change the guide on every tab. UX-117 records it as the owner's Follow alternative.
- **I-batch-export-09 (part: text labels "on first use" only)**: conflicts with a constraint. UXP-11 and O-9 reject "label until first use", because adaptive chrome changes under the user. UX-104 uses permanent labels.
- **I-batch-export-09 (part: the command "Select Shown is already there; add Picks only")**: factually wrong drafting slip. Select Shown already exists, and only Select Picks is new.
- **L-complex-state-10 (part a: automatically preselect the crop-matching preset on first entry)**: conflicts with a constraint. UXP-15 rules out silent cross-tab changes, and the digest flags undefined Automation and CLI semantics for an automatic preset change. UX-107 keeps the badge plus a one-click remedy and notes preselection as an owner option.
- **L-complex-state-10 (part b: hatched padding)**: visual-only. The hatch is a drawing change. UX-107 keeps the substance, the in-canvas text legends "Your crop 9:16" and "Fill".
- **H-record-unify-03 (part: premise that the default layout is "2. Presenter with Thumbnail")**: factually wrong. The code default is `"presenter"` (`RecordWorkspace.swift:368,627`), and the captured layout was persisted or seeded state. The "Me + screen" choice is mapped to Presenter in UX-111, with Presenter with Thumbnail noted as H's alternative.
- **G-audio-text-11 (part: alternatively, remove the Safe-Zone picker from Text entirely)**: conflicts with a constraint. O-11 shows the same control in Picture, Text and Export. UX-117 keeps G's other option instead: a quiet row at the foot of Text Layers.
- **F-picture-07 (part: default Platform safe zones to Follow Export Preset)** and **F-picture-04 (part c: default the guide to Follow when an Instagram preset is active)**: conflict with a constraint. Plan 84 sets the default to Off deliberately (Plan 84 › Controls), and O-11 keeps Off unless the owner chooses Follow. Both are recorded as the owner alternative in UX-117. F-04's bundling of the guide into one undoable framing step is excluded by W3 under UX-062.

### 8.2 Excluded plan and OPEN_ISSUES entries
There are 129 entries. Most are already implemented, are engine or CLI work rather than UI, or are already owned by a feature plan. Each line names its source.

#### Plans 00–58 and 97 (51)
- **plan00 Stage 1 / Wave 1D / ≤ 100 MB bundling, inline download card, `ModelActionButton`, `OnDeviceBadge`, Settings › Models storage and Download All / Verify / Repair / Remove / Licences, Lutty Tools › Empty Analysis Cache and Model Licences…** — already implemented. Status line and OPEN_ISSUES "On-device ML foundation"; `LuttyApp.swift:44,47`; `ML/ModelDownloadViews.swift`.
- **plan00 background URLSession, resume data at quit, `ETag`/`If-Range`, macOS 14 compile checks, moving pins to Lutty release assets, `@Observable` row migration** — not UI (engine, networking, release).
- **plan00 analysis cache limit picker** — mapped to UX-122, because the registry key `cache.analysis.maxMB` exists without a row. It is not a new item.
- **plan10 Stages 1–3, Plan 94 camera mattes, overlay, pins, box, Fine Edges, tracking, cut banner, coverage bar, the viewer context menu, and Batch "Click mask is specific to source framing"** — already implemented. Status line; `BatchPanel.swift:196`; `StyleContextMenus.swift:53,198`.
- **plan10 Automatic Sky model** — not UI (deferred model choice with a licence and provenance question).
- **plan10 risk "Click follows brushEditing or stays cropped"** — already implemented. The pointer maps through `FrameTransformStack`. Alignment across crop and geometry is a hands-on check.
- **plan10 SAM 2.1 memory modules** — not UI (model conversion).
- **plan11 Depth Effects section, Pick Focus, Depth View, flat-scene hint, video focus keyframes, Depth Mask, Batch "Auto-focus foreground per file", `F` and `D` shortcuts** — already implemented. Milestone 3 status; `DepthEffectsControls.swift:165,200`; `BatchPanel.swift:188-189`.
- **plan11 Cinematic-mode video depth** — not UI (future Plan 94 engine work).
- **plan11 dataset-licence review, macOS 14 `.mlpackage` target, QUEUE B3/B4 linear-pass coordination** — not UI.
- **plan11 "Depth Blur & Haze" tutorial** — not excluded; it is part of UX-218.
- **plan14 Stages 1–4** (donor pick by right-click and ⌥-click, Sampled Area Indicator, live cursor preview, continuous strokes, Source Transform, 12 tools, Find Dust, timed video retouch, scoped shortcuts, and the edit list with visibility and reorder) — already implemented. Status line; `RetouchControls.swift:683-748`.
- **plan14 performance (`RetouchBakeCache`), Poisson healing, dirty-rect evaluation** — not UI.
- **plan14 Retouch row geometry and brush-unit alignment** — not excluded; it is part of UX-214 (from Plan 34 Slice 4).
- **plan31 Stages 1–4** (Match to…, Match Layer card, side-by-side and wipe reference view, Filmstrip and Batch actions, Import Still Reference…, tutorial) — already implemented. Status line; `ShotMatchControls.swift:204,334`.
- **plan31 Imaging #13.3–13.4** (contrast factorisation, lifted PCHIP endpoints) **and the Imaging #14 MAD and dark-frame outlier pooling** — not UI (colour engine). The shared-Look warning half of #14 is in UX-213.
- **plan31 Engineering #3 `SourceFingerprint` and `AutomationRunReport` fallback surfacing** — not UI as written: it is Automation report data and capability versioning. If it is later shown in Workflows › Last Run, it belongs in [63].
- **plan31 Imaging #1c, documenting the `rendersScene` split** — not UI (documentation).
- **plan33 Milestone 1** (adjustment brush layers, Move Adjustments to Brush…, Save as Custom Style…, 12-value tonal RGB, pinned target, grouped Styles inspector, Slice D media-tray affordances, Choose Media…, Show Media, empty-library Media · Add) — already implemented. Status line; OPEN_ISSUES "Workstream B2 (plan 33)".
- **plan33 paired Brush Size and Hardness sliders** — superseded by Plan 34 owner decision 4 (single column), which is implemented.
- **plan33 tray defaults per surface, and the Styles order with the library below the adjustments** — not excluded; mapped to UX-020, UX-047 (a conflict) and UX-055.
- **plan34 Slices 1–3 and the Slice 4 `[` / `]` routing** (brush defaults in Settings, chrome de-duplication, one-row target bar, Add menu, Layer and Mask sections, fixed Invert and Overlay row, `StyleBrushToolBlock`, Paint | Erase, Adjustments retitle) — already implemented. Status line; OPEN_ISSUES "Workstream 3D".
- **plan34 owner decision 1** (size is a radius) — already implemented as radius. The display-unit mismatch with Retouch is in UX-214.
- **plan34 owner decision 2** (new brush layers start from defaults) — already implemented (`beginBrushing(fresh:)`).
- **plan41 Milestone 2** (Picture › Stabilisation controls, header zoom detail, Reanalyse, Use Playhead, drift note, rolling-shutter tooltip, stale and failed states, CropOverlay safe-area guide, Jobs progress, tutorial) — already implemented. Status line; `StabilisationControls.swift:24-26,297,306,455`.
- **plan41 "hidden for stills"** — superseded by O-20 (visible and disabled, "Video only"), which is implemented in `146323e`. Plan text needs a doc update. UX-069 already notes this.
- **plan41 foreground-subject registration masking, adaptive zoom option, `VTFrameProcessor` activation** — not UI (engine).
- **plan42 Stages 1–6** (Segment Speed popover, Freeze Frame popover, ramp editor, High-FPS Conform chip, extreme-speed Auto → Mute hint, aligned 3-lane layout, tutorial) — already implemented. Status paragraph at line 380. Naming and interaction changes are in UX-085, UX-086 and UX-087; this plan adds only hands-on checks.
- **plan42 VFR conform, mixed pitch modes, transition handle clamping** — not UI.
- **plan51 Stages 1–4** (Browse | Cull, analysis job, stacks, sensitivity, Auto-Pick, Reject Flagged with an Eyes Closed option, HUD, Eye Loupe, Compare Best, Export Picks, Batch Cull Folder…, tutorial) — already implemented. Status line; `CullInspectorControls.swift:177`; `CullOverlayView.swift`.
- **plan51 deferred item 3, wiring `tieBreakNativeSharpness` into live ranking** — not UI (ranking engine).
- **plan51 real-footage threshold calibration** — not UI (Scripts and probe work).
- **plan53 Stages 1–5** (sort and group, headers, filters, Info, time zone shown in Info, place names, versions, Reject Flagged, Accidental flag, Batch and tray Sort/Group) — already implemented. Status lines 5 and 7; `MediaInfoSection.swift:217-222`.
- **plan53 place-lookup throttling, offshore points, language of names, identity collisions** — not UI (data limits). The default-off place setting is an owner decision that is already recorded.
- **plan53 Sort = Name default** — superseded by O-16 (UX-095).
- **plan54 Stages 0–5** (manual moments, the lane, Find Moments, heat strips, the Media › Moments section, Transport Moments menu, Play Moments Only, Keep Only Moments) — already implemented. Status paragraphs 1–3.
- **plan54 detector accuracy, ground truth, classifier labels, multi-track audio, cost** — not UI.
- **plan54 "too many suggestions" (per-clip cap and threshold)** — not UI as written; these are detector parameters. Lane clutter is covered by UX-089.
- **plan57 items 1–10 and Slices A–E** (picture anchor, fixed rail, everything in sections, Collapse All, Reset UI, status split, rail icon size, full screen to the top, Help / AI Generation / Workflows in the inspector) — already implemented. Status lines; OPEN_ISSUES "Sections, Reset UI and Help".
- **plan57 item 7, rail icon size (18 → 16 pt glyph)** — visual only, and implemented. Owner confirmation is a check.
- **plan57 all-collapsed default** — superseded by O-1 (mapped to UX-014).
- **plan58 §3 Missing Media fixes** (sample auto-rebind, stale a7IV pruning, per-item Remove, `media missing` CLI) — already implemented, and not UI-design work. `MediaPanel.swift:243,655`.
- **plan58 §1 status consolidation** — implemented, then rearranged by `146323e`'s 3-zone bar; superseded by the two-tray contract (UX-131, UX-132). Mapped to UX-021 and UX-006.
- **plan58 §2 icon-only Browse | Cull** — implemented, then reversed by O-15. Mapped to UX-092.
- **plan58 risk 2, one-click Undo and Redo without the rail arrows** — already implemented. Live Undo and Redo are in the status bar since `146323e`.
- **plan97 §2 Tokens, "extend the theme" with new colours and sizes** — visual or theme work. Only the no-visible-change tokenisation is kept (UX-205).
- **plan97 §2 Appearances, every screen correct in Near Black and Graphite** — visual or theme work. Kept as a hands-on check.
- **plan97 Deliverable 2, a findings list in OPEN_ISSUES.md** — superseded by this review (TRIAGE.md, UX-001 to UX-218).
- **plan97 "How the work is split" and Stages 1–7** — superseded by the UI-NEXT plan set and AGENTS.md.
- **plan97 risk, `LuttyApp.swift` at 3,700 lines** — already resolved. The file is 121 lines now.
- **plan97 §2 Words, sentence case for control names** — conflicts with O-18 (Title Case control names). Mapped to UX-003.

#### Plans 59–99 and the UI foundation proposal (42)
- **plan59 (Photo | Video switcher, categorised cards, adaptive Output Settings, DPI/GPS privacy, Save Preset…)**: already implemented. Workstream 3A Stages 1–3 are verified headlessly (`OPEN_ISSUES.md` 3A). Only live GUI checks remain (see checks). Refinements are in UX-099, UX-100 and UX-106.
- **plan62-stages1-2 (NLETimelineView, filmstrip, zoom ruler, magnetic snap, effect badges, click-to-jump)**: already implemented (Workstream 3C). UX design refinements are already in UX-080 to UX-091.
- **plan62-visual-anatomy-3 (transition bowties: click to edit kind, duration and curve; drag to resize)**: depends on Plan 32 (LATER). Single-clip joins are cuts until it lands, and UX-090 already covers join hit targets. Carry it into Plan 32 when that plan is scheduled.
- **plan62-not-in-scope (multi-track compositing)**: not UI work, and out of scope by plan.
- **plan63-milestone1 (WorkflowGraph core, DAG evaluator, v18 persistence, CLI dry-run)**: engine and CLI, already implemented.
- **plan63-risks-3 (coordination with Workstream E2)**: not UI.
- **plan64-section3E (CLI `view layout` fields, `composite sources add-selection`, `record attach`)**: CLI parity work. The parity notes in UX-115, UX-246 and UX-247 reference it.
- **plan64-section1 (audit of current disconnects)**: diagnosis, not a recommendation. The fixes are in UX-115, UX-116, UX-246 and UX-247.
- **plan72-design-1/2 (planner, geometry, compositor, audio mixer)**: engine, owned by the Unify thread. The UI is in UX-245.
- **plan72-design-border-colours (Crimson, Gold, Comic Cream swatches)**: purely visual content choices for the template, not UX structure.
- **plan80-stage0/1 (Route A preview, manual Composite, layout keys, title cards ⌘T)**: already implemented (`OPEN_ISSUES.md` D2 Milestone 1).
- **plan80-layout-tiles ("drawn with your own sources")**: already implemented (`CompositePanel.swift:152-154` `renderLayoutThumbnail`).
- **plan80-stage6 (background removal)**: model and engine work. Its UI is a role/slot option once built and follows UX-248's suggestion idiom.
- **plan80-design-rendering (shared Unify render core)**: engine, and needs the Unify thread.
- **plan81-stages1-3 (manual regions, detection, clean-up presets, Hide Others suggestion, 1.5× flags, Open in Composite)**: already implemented (`CompositeRegionsEditor.swift`: "Use These Regions" :559, "New from One Recording…" :867, "Low-Resolution Enlargement (> 1.5×)" :979, privacy suggestion :1337; `MediaSelector.swift:906`).
- **plan81-stage4 (active speaker by highlight border or mouth movement)**: detection engine. The UI is the existing Presenter star.
- **plan83-stages1-3 (Stream subtab, On Air, fallbacks, Connect to…, size-change warning, pointer guard toggle, safe-area guide)**: already implemented (`StreamPanel.swift:587-605` warning, :645 pointer guard). The compatibility matrix is a hands-on check.
- **plan83-virtual-camera / virtual microphone**: deferred by the owner (needs signing), and not UI.
- **plan84 (Safe-Zone Guide model, overlay, View menu, Text overlap hint, aspect-mismatch pill)**: already implemented (`SafeZoneGuide.swift:424` "9:16 guide on … crop"). Placement and default are already UX-117 (O-11).
- **plan84-not-in-scope (TikTok/Shorts safe zones)**: future feature, out of scope by plan.
- **plan85 (split panorama controls, seam overlay, slide stepping, count and resolution warnings, numbered names)**: already implemented (Milestone 2). Only slide order remains, in UX-251.
- **plan86 (Profile Grid, grid aspect, Reel Cover controls, cover export)**: already implemented (Milestone 3). Naming collisions are mapped to UX-032, UX-033 and UX-001.
- **plan87 (Reel/Story split, Feed 3:4, preflight engine, Fit under 8 MB, Reel HDR picker)**: already implemented (Milestone 1). Preflight placement is UX-107, and the Batch aggregate is UX-250.
- **plan87-not-in-scope (auto-trim Stories to 60 s)**: excluded by plan, because it would be a silent edit. Lutty warns instead.
- **plan88 (Share…, Share All, Save All to Photos, album setting, Post Notes, Copy Caption, sidecar)**: already implemented (Milestone 3). Scope is in UX-105, and privacy in UX-124.
- **plan89-stages1-3 (live screen preview, ⌘Tab continuity, occlusion badge, TCC relaunch, Layout Studio, borders, Part Styles)**: already implemented (`OPEN_ISSUES.md` D2 Milestone 2A; `RecordStage.swift:132`, `RecordStylesSection.swift:766-769`). Structure is in UX-111 to UX-113.
- **plan93-stages1-2 (palette, ranking, disabled rows with reasons, controls and Settings destinations)**: already implemented. The shared index is UX-126.
- **plan94-depth-and-mattes ("From camera" marker)**: already implemented with Plans 10 and 11 Milestone 2.
- **plan94-deferred-until-signed (App Intents, Finder Quick Actions, Photos editing extension)**: blocked by signing (owner rule). There is no UI work until then.
- **plan94-conditional (SpeechAnalyzer, Translation, Foundation Models)**: engine choices for Plan 20. The UI belongs to captions (Plan 20, LATER).
- **plan94-catalogue (haptics on snaps)**: tactile polish, left with Plan 97 (LATER). It is not a structural UX item. Dock progress and notifications are kept as UX-254.
- **plan94-probes**: measurement scripts, not UI.
- **plan96-stage2 (registry, migration, settings CLI)**: already implemented (Wave 1C).
- **plan96-candidates and constants audit (which values become settings)**: owner decisions on content, not UX structure. Row presentation is in UX-122 and UX-255.
- **plan96-owner-decisions-3, -7 and -8 (RAW preview cap range, custom export folder scan-skip, Voice Isolation quality)**: engine and parity choices. Any resulting row follows UX-122.
- **plan98-tutorials-to-write and step kinds, checker, samples, reference docs**: content authoring and tutorial-engine work owned by Plan 98. The UI structure is in UX-127 to UX-130.
- **plan99-performance and code quality (budgets, file splits, warnings, tests, Intel removal)**: not UI.
- **plan99-failure-inventory (files moved, renamed or deleted)**: the library-level recovery UI already exists (`MediaPanel.swift:242-262` Missing Media section with Check Missing Media and Clear Missing). The "file vanishes while open" behaviour is a robustness check (see checks).
- **plan99-risks (warning on 8 GB Macs)**: undecided by the owner, and a hardware-support statement rather than a UI pattern. Revisit when Plan 99 sets the memory floor.
- **ui-foundation-proposal slices A–G (palette reveal, shared picture placement, layout decision, preference writers, region hosts, shared controls, Enhance presentation)**: already implemented and verified headlessly (`OPEN_ISSUES.md` UI foundation review). They are engineering foundations with no intended appearance or behaviour change.
- **ui-foundation-proposal @Observable migration (Steps 1–3)**: performance and architecture, not UI. It stays an engineering item in Plan 99 or its own plan.
- **ui-foundation-proposal design tokens and component guide**: absorbed by Plan 65 per planset (already listed). Token values themselves are visual and theme work.

#### OPEN_ISSUES.md (36)
- **OPEN_ISSUES#8-editor-workflow-and-layout-requested-during-the-v030-cycle (all nine table rows)**: already implemented. Brushing keeps the stack and hover previews restore it (native stack and relaunch runs in the same section). The shared tray persists (`WorkspaceTray`, plan 56/57). Style Controls moved to Styles as Adjustments with finer travel near neutral (`PictureAdjustmentControls.swift:5`). Auto Adjust heuristics exist (`StyleAutoMethod`). Style row/tile menus are in `StyleContextMenus.swift` and text menus in `TextOverlayMenu.swift`. AI Generation and Workflows are in the Inspector (Slice E). Batch has the shared layout. Remaining native evidence is in the checks file.
- **OPEN_ISSUES#integration-after-v0210 (v0.3.0 UX review: overlapping filmstrip labels, crop-handle interference, unclear disconnected Generation controls, "Generation still needs the global tray")**: already implemented. The native capture recheck in §8 confirmed the fixes, and Slice E put Generation on the shared preview and tray.
- **OPEN_ISSUES#workstream-c-batch-culling-clip-organisation-moments-and-speed (owner question: does `media mark` get undo history)**: resolved. Milestone 1 made marks undoable in the app and CLI.
- **OPEN_ISSUES#implementation-order (Plan 93: "other sliders and options still need anchors")**: already implemented. Milestone 2B added exhaustive `PaletteDestination`/`PaletteJump` anchors across the tabs.
- **OPEN_ISSUES#smart-masks-plan-10-stage-1 (disabled Click mask "Coming with the Subject Masks model")**: already implemented. Milestone 2 shipped SAM 2.1 click prompts.
- **OPEN_ISSUES#ui-foundation-review (a palette jump reports success while the Inspector is hidden)**: already implemented. Slices A/B reveal the Inspector before the jump.
- **OPEN_ISSUES#ui-foundation-review (`LuttySettings.layout` publicly writable; Enhance reads saved steps from two places)**: code-only and already fixed (Slice F `private(set)`; the second has no runtime effect).
- **OPEN_ISSUES#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions (Share…: "Share Latest Export" palette entry)**: already implemented as `shareLastExport` (`LuttyCore/Shortcuts.swift:383`). The palette indexes every ShortcutAction. The status-message Share part is mapped to UX-105.
- **OPEN_ISSUES#playback-storyboard-and-controls (soundtrack selection beside the Beat Sync toggle)**: already implemented (`UnifyPanel.swift:247`: "The soundtrack is chosen here too").
- **OPEN_ISSUES#spot-removal (brush strokes, timed video spots, dust detection)**: already implemented by Plan 14 (Retouch brushes, timed Start/End, Find Dust). The drag-to-move/resize part became UX-281.
- **OPEN_ISSUES#2-expert-pass-on-auto-frame-geometry-and-picture-controls (Generation tint, Unify tone controls, matching-aspect padding, matte on TIFF, colour fill, Oklab saturation/vibrance)**: already implemented. The section's "Verified on the integrated build" paragraph confirms all of them.
- **OPEN_ISSUES#inspector-preview-controls-and-hideshow-pass-2026-12-04 (follow-up: sections and Collapse All everywhere, Reset UI, centring, steady rail, status split, full screen to top)**: already implemented in "Sections, Reset UI and Help" and plan 58. Only hands-on checks remain.
- **OPEN_ISSUES#3-deferred-follow-on-work-from-the-review (Colour pipeline; LUTs and presets; Audio true-peak, latency, crossfades, RNNoise, voice isolation; Video/HDR/export; Preview presentation, EDR surface, reverse playback, RAW first open, parity tests)**: not UI (engine and colour science). The per-preset loudness target's UI consequence is mapped to UX-071.
- **OPEN_ISSUES#2-expert-pass-on-auto-frame-geometry-and-picture-controls (owner decision: the matte always draws its border on opaque exports)**: export rendering behaviour, not UI. It stays an owner decision with GEOMETRY-PLANS.md. Any change must keep preview and export pixels identical.
- **OPEN_ISSUES#2-expert-pass-on-auto-frame-geometry-and-picture-controls (Geometry/lens and Auto Frame review to-dos)**: engine review and test tasks.
- **OPEN_ISSUES#workstream-b-shot-matching-plan-31 (Imaging #1c, #13 contrast factorisation, #14 MAD outlier pooling; Engineering #3 `SourceFingerprint`)**: engine. The UI parts of #14 (same-Look warning) and #6.6 (non-blocking Skin-Aware re-solve) went into UX-280.
- **OPEN_ISSUES#workstream-c-batch-culling-clip-organisation-moments-and-speed (Deferred 3: wire `tieBreakNativeSharpness` into live burst ranking; real-footage calibration)**: engine.
- **OPEN_ISSUES#record-capture-tab (Capture-AV #1 drift strategy A vs B; #13 `extraStreams`; #14 CLI polish; BP3 virtual-display pacing)**: engine, CLI or hardware.
- **OPEN_ISSUES#on-device-ml-foundation (macOS 14 download and compile checks, background URLSession, ETag/If-Range, Hugging Face redirect pinning, per-row `@Observable`, release bundling check, no app tests for formatters)**: engine, release or test.
- **OPEN_ISSUES#one-press-enhance (automatic denoise needs its noise-floor analyser)**: engine.
- **OPEN_ISSUES#one-selection-batch-and-workflows-plan-55 ("Saved recipes in the CLI": the CLI can't apply app recipes stored in UserDefaults)**: CLI parity, not UI. Route to Plan 95/96 (move recipes into the settings or library store).
- **OPEN_ISSUES#one-selection-batch-and-workflows-plan-55 (Leftover `Workspace.exportPreparation`; unused `TabAutomation.svg`)**: code housekeeping (`WorkspaceExport.swift:247`, `Sources/LuttyApp/Resources/TabAutomation.svg`).
- **OPEN_ISSUES#ui-foundation-review (Slice E follow-ups: generalise `SettingsCaptureProbe`, Help `needsFrame`, unused `showsInspector`, the `"record"` policy/host mismatch)**: capture tooling and code structure.
- **OPEN_ISSUES#source-changes-resource-usage-and-output (cache invalidation, main-actor planning cost, draft isolation, nominal fps in CLI output, exclusive publication, multi-track audio, HLG in Unify)**: engine or CLI (Unify thread).
- **OPEN_ISSUES#test-concurrency; OPEN_ISSUES#1-build-and-test-speed-top-priority; OPEN_ISSUES#4-documentation-not-yet-updated; OPEN_ISSUES#6-housekeeping; OPEN_ISSUES#9-final-whole-codebase-quality-sweeps; OPEN_ISSUES#aac-plan-and-encode-fixture; OPEN_ISSUES#apple-silicon-packaging**: build, test, docs, release or housekeeping.
- **OPEN_ISSUES#5-decisions-needed-for-the-feature-plans (decisions 8, 9, 11, 12, 14, 15)**: scope, render route, signing, virtual display, supported Macs, file split. None of them is a UI decision.
- **OPEN_ISSUES#moments-and-primary-audio-evidence; OPEN_ISSUES#spotlight-and-copied-edits (probe results); OPEN_ISSUES#explicit-hdr-input-and-capture-metadata (EDR measurement)**: probe and engine evidence. The UI checks from these sections are in the checks file.
- **OPEN_ISSUES#workstream-3b-visual-workflow-node-editor-and-conditional-branching-plan-63 (Milestone 2 `WorkflowNodeCanvas`, `WorkflowNodeInspector`, `WorkflowConditionBuilder`)**: feature build tracked by Plan 63 M2. The List | Graph placement is mapped to UX-108.
- **OPEN_ISSUES#record-capture-tab (Plan 80 Stages 2+: Composite timeline zoom, waveform peaks, ripple/roll, multi-scene layout tools; automatic cursor/activity zoom keyframes)**: feature work in Plan 80.
- **OPEN_ISSUES#personal-auto (Plan 92 Stage 2 suggestions)**: feature in Plan 92. Its naming ("Remember My Tweaks") is already in UX-002.
- **OPEN_ISSUES#shot-detection (per-shot grades, dissolve and Vision scoring, optional model downloads)**: feature work in Plan 30. Only the sensitivity UI became UX-283.
- **OPEN_ISSUES#workstream-3c-visual-nle-timeline-plan-62-stages-12 (editable transition bowties gated on Plan 32; Stage 3 Unify and Stage 4 Composite wiring)**: feature work. Plan 32, the Unify thread and Plan 64 own it.
- **OPEN_ISSUES#5-decisions-needed-for-the-feature-plans (decision 13: large object removal route)**: a feature decision for Plan 13 stage 4. Its UI follows whichever route is chosen.
- **OPEN_ISSUES#post-v070-place-names-and-capture-adapter (`MediaSectionHeader` tooltip hint read after the VoiceOver value)**: a possible accessibility bug, too small for an item. It is listed in the [67] checks as "fix if confirmed".
- **OPEN_ISSUES#inspector-preview-controls-and-hideshow-pass-2026-12-04 (clip row "may be about 50 pt too tight" at 820 pt)**: unconfirmed layout risk. It is listed in the [66] checks.
- **OPEN_ISSUES#8-editor-workflow-and-layout-requested-during-the-v030-cycle (inspector hit-testing and focus faults in the controls and text scenarios)**: dated to `44d7ffd` and unconfirmed since. It is listed in the [73] checks.

### 8.3 Captures wanted (merged from all twelve reports)

De-duplicated and grouped by area, with the requesting reports credited. Entries already answered by the existing captures or by verification are marked as such. The next capture run (`Scripts/ui-capture`) should take the open ones first.

### Captures wanted (merged from all twelve reports)

This list merges the "Captures wanted" sections of reports A to L and removes duplicates. Report letters in brackets credit the reports that asked for each capture. Each entry has a status:
- **Answered**: an existing capture or the digest verification already settles it.
- **Partly answered**: an existing capture covers some of the request; the remainder is listed.
- **Open**: nothing in `tour-0.10.0/` covers it.

Most requests concern states the tour never entered: work in progress, populated data, sheets, rendered menus, narrow windows and empty libraries. All entries refer to `Scripts/ui-capture/lutty_ui.py` states. Captures stay background-only and never take focus.

**Prerequisite: fix the capture tool before re-capturing any menu.** The main menu is dumped without `[NSApp.mainMenu update]` (`LuttyUICapture.m:220`, compared with `:239-240` for pop-ups), so its enablement is stale. Key equivalents are also printed without modifier masks (`:65`). [K; digests ACD/JKL]

#### Shell, menu bar and layout
- **Menu bar in a plain interactive state.** The state needs a folder open, no popover and nothing playing, with ⇧/⌥ glyphs kept. The goal is to confirm File enablement, the duplicate Undo pair and Redo / Hide Others / Close All. [A, K] **Partly answered.** The disabled File items (Open Folder…, Add Media Files…, Import Styles…) are a load-time artefact: they are `.disabled(!workspace.loadedExamples)` (`LuttyApp.swift:86-93`), and the same flag disables Copy Debug Info, Quick Export and Record Workflow in the dump. The duplicate ⌘z/⌘h/⌘w glyphs are a tool artefact. A re-capture after the tool fix is still needed for the glyphs and for the Edit menu's two Undo pairs.
- **Short and narrow windows** at minimum size (820×570) and about 960 pt wide. Check rail scrolling, status-line compact mode, masthead proportion, tray compression, the transport row's two `ViewThatFits` compact tiers, Picture tile wrapping, Styles inspector truncation, Record stage and Unify storyboard degradation, and Help/Settings at minimum size with default collapse. [A, C, E, F, H, J] **Open.** The tour is one 1710×1073 window.
- **Layout extremes.** Selector Grid at a large fraction; Multi at 4-, 6- and 9-up; Multi in Profile Grid style; native macOS full screen of the whole window, as distinct from `tray-full-screen-preview`. [A, C, L] **Partly answered.** `tray-selector-grid` and `tray-multi-preview` show the default sizes only.
- **In-progress chrome.** An export running (status progress and a populated Jobs popover), a background job, and a recovery or missing-media message in the status centre, to test status-line precedence (UX-006). [A] **Open.** `status-jobs` shows "No background jobs yet."
- **Hover states**, if capturable: the rail, the header-switch words, and the tray's Expand Preview and Full Screen buttons. [A] **Open.**
- **Inspector hidden with the media selector in Rows or Grid** on Record and Unify. [H] **Open.**

#### Empty and first-run states
- **First launch with an empty library and no bundled examples**, with no folder open. This includes the File menu, empty Media, no file selected on each tab, and the empty stage at full window (`WorkspaceStage.emptyStage`). [A, B, C, E, J, K] **Open.** The bundled examples mask every one of these.
- **Library edges.** Missing Media with items (Relink/Remove), the Recent Folders menu open, subfolders off and on. [B] **Open.**

#### Command palette
- **⌘K open.** Capture an empty query and the queries "warmth", "tooltips", "ffmpeg" and "stabilise tutorial", with disabled-reason rendering, duplicate labels as they read there, and the highlight after a Settings jump. [A, J, K] **Open.** No palette state was captured, yet several items rely on it (UX-126).

#### Rendered menus (images, not text dumps)
- **One rendered screenshot of each menu kind:** a value picker, the thumbnail context menu, a slider menu and the Record part menu. These confirm whether checkmarks, shortcuts and section headers are drawn but missing from the text dump. [K, H] **Open.** The `menus/` files are text only. The separator "defects" around SwiftUI `Section` headers are probably dump artefacts (digest JKL).
- **Menus for edited states.** None exist for complex states. Wanted: the layer-row ⋯ menu with three layers including a hidden one; the Adjustments ⋯ with a dirty adjustment layer; slider menus with every slider off neutral; Add › Move Adjustments to Brush… enabled; the History scope menu; the thumbnail menu on an edited or cropped file (Copy/Paste Edits, Reset); Paste Edits after a copy. [L, K, E] **Open.**
- **The same thumbnail right-clicked in Browse, Cull and tray/Grid with the same selection**, to separate mode differences from selection differences (UX-039). [K] **Open.**
- **Timeline object context menus** on a shot, a cut join, a moment, a text bar, a badge and the audio waveform, plus the timeline menus with Moments found and cuts present. [D, K] **Open.**
- **Styles tile right-click and layer-row ⋯ menus as rendered**, and the Move Adjustments to Brush sheet. [E] **Open.**

#### Preview and transport
- **Enhance after a run.** Chips in their Applied / OK / Off / Edited / Kept states, plus the running "Enhancing…" state on a long clip. [C] **Open.** Only the pre-run `tray-enhance-popover` exists.
- **Compare held** (`` ` `` and ⇧`` ` ``) on a graded clip and on the RAW still. [C] **Open.**
- **Zoomed and panned viewer** at about 300% off-centre, on video and on a still; Viewer at Actual Size with the pan cursor; Viewer during a crop draft with Zoom disabled. [C, F] **Open.**
- **Multi with mixed aspects** (vertical, landscape and still) and with more than four files (paging), plus Multi with 0 and 1 selected. Also Multi on the Batch tab, which is Plan 56's intent. [C, B, L] **Partly answered.** `complex-multi-preview` shows a graded video, a cropped photo and an audio clip at mixed aspects (used for L-11). Paging, 0/1 selected and Batch-tab Multi remain open.
- **Playing state** (Pause glyph, moving playhead, meters) and **Full Screen after the pointer idles** (does the chrome auto-hide?). [C] **Open.**

#### Timeline
- **Selection, hover and focus.** A selected shot, cut, moment and text bar; hover over an edge, join and badge, with trim handles and cursors; keyboard focus on the timeline. [D] **Open.**
- **Ripple states.** Delete with Ripple off, showing the retained gap; Delete with Ripple on, showing text and moments shifting. [D] **Open.**
- **Speed states at Fit.** 2× and 0.5× shots, each Speed Ramp preset, the ramp disclosure expanded, and Shot Speed opened on a selected freeze frame. [D] **Partly answered.** `complex-video-timeline-edited` and `complex-video-timeline-segment-speed` exist, but the digest notes that the 2× step failed in that capture, so badge legibility is unverified (UX-084).
- **An audio-led edit.** A stereo clip after cuts, speed changes and per-shot mute, plus the "Reading audio…" completion and failure paths. [D] **Open.**
- **Detect Shots suggestion ticks** (`ShotSuggestionTicks`) in unaccepted, accepted and dismissed states. [D] **Open.**
- **A long, dense timeline**: a 2–5 minute clip with many cuts, at Fit and zoomed, with playhead-follow while playing. [D] **Partly answered.** `complex-video-timeline-zoomed` covers a short clip only.
- **Timeline hidden with edits present**, and **timeline hidden with a photo current**, the fully silent edited-photo case. [D, L] **Open.** `status-timeline-hidden` has no edits.
- **Neighbours for the shared gesture rules**: the Record › Composite tray (Plan 64's duplicate timeline) and the Unify Timeline view (Plan 62 Stage 3). [D] **Open.**

#### Media, Cull and selection
- **Scale.** A 200+ file mixed, dated folder in Strip, Rows, Grid and the catalogue, with Day/Event headers, a mid-scroll position, and `MediaCatalogStatus` while reading. [B] **Open.**
- **Active-filter states.** A metadata filter viewed from Styles and Batch; a Cull + Mark conflict giving zero tiles; a search with no matches; a selection partly hidden by filters ("N hidden"). [B] **Open.**
- **Cull depth.** A burst stack collapsed and expanded in Grid and Strip; issue chips; Eye Loupe; Compare Best 2-up; analysis mid-run; Pick/Reject marks in Browse with dimming on and off. [B] **Partly answered.** `complex-cull` and `complex-selection-marks` show marks and picks. Bursts, Loupe, Compare Best and mid-run analysis remain open.
- **A Plan 53 version stack** (duplicate + trim) beside a burst stack. [B] **Open.**
- **Batch hand-off after Select Picks** (scope confirmation). [B] **Open.**
- **AI Generation** with no OpenRouter key, the cost review and a completed generation, plus Clean Up opened from the transport versus from the AI task. [B] **Open.**
- **Stills specifics.** The `photo-media` tray at full size, and the Moments/Length controls in a stills-only library. [B] **Partly answered.** `photo-media` exists as a full-window shot; there is no tray crop and no stills-only library.

#### Styles and brush
- **A style applied.** Layer rows, a selected layer with its Layer and Mask sections, and strength editing. [E] **Answered.** See `complex-*-styles-layers*`.
- **A hidden or bypassed layer** (eye off), with its timeline chip and library tile treatment, and a smart-mask layer under load. [E, L] **Open.**
- **Brush painting.** The target bar with Done, the brush tool block and Paint|Erase. [E, C] **Partly answered.** See `complex-*-styles-brush-*`. Still open: Erase, Invert, and the Overlay Ruby/Outline/Alpha modes; painting with a 9:16 crop already applied; brush in Full Screen Preview. [C, L]
- **An S-Log3 or Apple Log clip as the current file.** Input ≠ Display, the Input Style and Rendering pickers, and flat versus converted. [E] **Open.**
- **A RAW still with Lutty Scene**, showing the conditional Rendering picker. [E] **Open.**
- **After Auto Adjust.** Changed values, the measurement notes open, the "+ mine" badge, and the Remember My Tweaks review sheet. [E] **Open.**
- **After Match to….** The reference picker, the Shot Match card, compare/wipe (⌥V) and the fine-tune group. [E] **Open.**
- **Shot scope.** `ShotPictureScopeHeader`, "Shot N Offsets", and Auto Adjust resting with its reason. [E] **Open.**
- **Save flows.** The Save as Custom Style sheet, the Save Edit Recipe popover with group ticks, a populated Custom collection, and a selected Recipe with Apply. [E] **Open.**

#### Picture
- **A crop draft mid-edit** with Crop & Framing expanded and Retouch closed: a small off-centre crop with shade, the pixel badge, Apply/Cancel and Overlay Guide. Also a locked 9:16 crop on landscape video with Reel safe zones drawn, the moment after Return, Escape from a dirty draft, and the crop in Expand Preview. [F, C, L] **Partly answered.** `complex-*-picture-cropped` shows applied crops only. Nothing shows a draft.
- **Auto Frame** searching, with its suggestion applied, and declined, plus where each message appears. [F] **Open.**
- **The Custom ratio row, and Saved Crops with two variants** (is there any tile marker?). [F] **Open.**
- **Straighten mid-drag.** The alignment grid, the picture quad, and the crop shrinking. [F] **Open.**
- **Stabilisation** analysing, ready with a drift warning, stale and failed, plus cropping on a stabilised clip (the cyan area). [F] **Open.**
- **Depth.** Depth Map and Focus Band views, Pick Focus armed, and the model-download prompt. [F] **Open.**
- **Retouch.** On video with a timed stroke selected; the unavailable state; active on canvas (cursor and heal feedback); overlays at 100% and zoomed with several spots; Dodge/Burn overlays. [F, C, L] **Open.**
- **Graphite appearance** for Picture: handle visibility and guide contrast. [F] **Open.**

#### Audio and Text
- **The tray Audio popover.** [G] **Answered.** `tray-audio-popover` exists; it postdates G's report and confirms that the control only switches tabs. A stereo-clip variant is still useful.
- **`photo-audio`.** A still as the current file, showing "Select a video with audio." and the tray Audio button's enablement. [G] **Open.**
- **`video-audio` variants.** Normalise on (target, note, reading); a mono clip; no audio track; track removed (Restore); per-channel EQ with the Mixed readout; the rumble filter after Match; meters limiting or clipping mid-play. [G] **Partly answered.** `complex-audio` covers an EQ preset plus a bass cut.
- **The Audio Match To sheet open** (reference chosen, cards, the disabled state with no other video), and Batch › **Match Audio…** for comparing terminology. [G, I] **Open.**
- **Text with layers.** A selected title with its placement row, a token-issue row, the Adjust Text… popover (Insert Token, Timing), right-click menus on the overlay and on the row, drag/resize, an active Safe-Zone Guide with a covering warning, and two layers with the same name. [G, L] **Partly answered.** `complex-*-text-layers*` show layers present. The popover, the timed in/out editing that L-10 asked about, menus and the warning remain open.

#### Record
- **Live sources.** Camera and mic allowed and live (meter moving or clipping); a screen, window or app chosen with its live preview; the `Choose Screen…` system picker result. [H] **Open.**
- **Permission states.** Each permission Denied and Restricted, the "Restart Lutty to Apply" banner, and `.preparing` ("Checking permissions…"). [H] **Open.** TCC grants need a person.
- **The take lifecycle.** Countdown, then Recording (in-window stage, inspector Stop/Mark, floating strip and menu-bar item, each captured separately), Finalising, a device-loss fault, and cue feedback with a marks count. [H] **Open.** This is needed for UX-116.
- **Review.** A take with camera, screen and marks (player, Camera/Screen picker, Quick Export in progress); sound-only and failed takes; the Discard confirmation; unfinished-take recovery rows. [H] **Open.**
- **The Composite and Stream subtabs**, default and expanded, including Stream Off Air and On Air. [H, D] **Open.** Neither was captured.
- **Layout Studio in use.** A part selected with handles and snap guides, Safe margins, the rendered right-click menu, a text part and an image part selected, and the Save Layout / Save Style prompts. [H] **Open.**
- **Storage and attachments.** Low disk (warn and stop), a missing save volume, the Save To folder picker, Background and Content filled, and a second camera or Desk View. [H] **Open.**
- **Inspector crops** (`crops/*--inspector.png`) for every Record and Unify state. Only tray crops exist. [H] **Open.**

#### Unify
- **A populated storyboard.** Three or more files, a selected tile, the end drop zone, analysis and planning progress, warnings, and per-file issue rows. [H] **Open.**
- **The draft lifecycle.** Rendering, playing (Frame | Draft), stale after a change, and Beat Sync with and without a soundtrack. [H] **Open.**
- **Editorial states.** Title and end card editors, a soundtrack chosen (volume, duck, fade), Keep each file's edits, Fit-to-target, Order set to date or shuffle, and a portrait canvas. [H] **Open.**
- **The export lifecycle.** Save panel defaults, export rows in each state, and the Unify Workflows menu enabled. [H] **Open.**
- **The tutorial overlay** for `reelAdd`. [H] **Open.**

#### Batch, Export and Workflows
- **`photo-batch` and its expanded pages**, with a RAW still as the current file. [I] **Open.** The brief listed this state, but it wasn't captured.
- **Batch with a mixed, non-empty selection** in all three Batch › Export modes (Files, Export Set, Carousel), with one file hidden by a filter. [I] **Partly answered.** `complex-batch-selection` has 1 photo and 2 videos selected in Files mode and shows "1 photo · 2 videos", "Photos (1) → Web Crisp 2048" / "Videos (2) → YouTube 1080p" and "Export 3" (used for UX-100). The Export Set and Carousel modes and a hidden-by-filter member remain open.
- **Batch Apply with each kind.** Copied Edits after a copy, Recipe with group ticks, and Workflow with a saved workflow. [I] **Open.**
- **Export variants.** Custom Photo and Custom Video, a Print preset, Poster Frame, and scope set to Selected, Shown and Picked in turn. [I] **Partly answered.** `complex-*-export*` show edited files under Feed 4:5 (used for L-10). The variants remain open.
- **Export in flight.** The Export Queue populated (running; done with cover, sidecar and warnings; failed with Retry), a grouped Export Set card, and a Batch export of mixed edited and unedited files. [I, L] **Open.** No jobs were ever queued.
- **Workflows with content.** Recording in progress (badge, steps accumulating), a multi-step draft, a Library with 2–3 workflows, Last Run after Preview and after Apply, and the scope menus open. [I] **Open.** All captured workflow states are the empty draft.
- **Sheets.** Save Export Preset, Rename preset, the Export Set editor (new, and a built-in copy), Batch High-FPS Conform, and the tutorial's export variant. [I] **Open.**

#### Settings, Help and Updates
- **Settings › UI, Edit, Models and AI**, each selected, collapsed and fully expanded. Include the AI shelves (or what offline shows), Models mid-download and in Repair, My Auto with entries, and Place Names resolving. [J] **Open.** The expanded pass opened only Shortcuts.
- **Shortcuts.** Recording in progress, a conflict prompt, search-filtered groups, Global Cues with the master toggle off, and the conflict/scope presentation. [J, K] **Open.**
- **Tutorials.** A tutorial mid-step (spotlight and callout), waiting for an export, an export error, Find Control, and the completion reveal. [J] **Open.**
- **Updates and context.** Updates with a matching current version installed, and Help/Settings with a photo current (to confirm they don't depend on the file). [J] **Partly answered.** `video-help-updates-what-is-new-in-each-release` exists; the matching-version and photo-current states remain open.

#### History and edited-state reporting
- **History after many edits, including timeline edits.** Scroll to the oldest entries, show a Redo branch, and show History after Reset Edits, whose scope is unknown because the `WorkspaceView.swift:538` tooltip doesn't say. [L, D] **Partly answered.** `complex-history` shows the interleaved All Edits scope (used for UX-009). Scrolling, the Redo branch and Reset Edits remain open.
- **Keyboard and VoiceOver order** for the Record readiness → Sources → Record path and for Unify storyboard tiles. [H] **Open.**

### 8.4 Open hands-on GUI checks (carried by the owning UI plan)

These are verification tasks, not recommendations, collected from the `-NEXT` plans and `OPEN_ISSUES.md`. Agents cannot run them; each belongs on the hands-on checklist of the UI plan named.

#### From the plan scan (P1)
These checks are not recommendations. Each line names the source plan, the check, and the UI plan that should carry it. The full text is in OPEN_ISSUES.md under each plan's workstream. Agents can't do these; `Scripts/ui-capture` can screenshot layout states, but motion, focus and VoiceOver need a person.

| Plan | Check (compact) | Carry in |
|---|---|---|
| 00 | Settings › Models at 340/378 pt; VoiceOver on badge, progress and buttons; real download, cancel and resume | [96] |
| 00 | Download All plus Cancel All in Jobs; Open Settings › Models from a finished job; Model Licences… sheet over Settings | [96] / [58] |
| 00 | Offline state clears when the network returns; offline retries add no Jobs rows; Verify and Repair after damaging a weight | [96] |
| 00 | Tab switch during an inline download doesn't run the feature; cancel during "Optimising for this Mac…"; quit mid-download | [65] |
| 00 | Empty Analysis Cache menu on a running app | [57] |
| 10 | Mask picker, badge, status, Invert, Overlay and person chips fit the ~378 pt inspector | [34] |
| 10 | Ruby/Outline/Alpha overlays on stills and video; never in Compare or the Export preview | [34] |
| 10 | Undo and redo of mask choices, Invert, chips, coalesced Feather/Expand; Retry after a simulated failure | [34] |
| 10 | Multi-person chips on a group portrait; crowd (>4) fallback | [34] |
| 10 | SmartMaskOverlay pin and box alignment across crop, straighten, perspective, flip, rotate, zoom, Retina | [34] |
| 10 | First-use SAM card on unbundled builds vs instant start when bundled; Use Quick Subject fallback | [34] |
| 10 | iPhone Portrait HEIC: "From camera" badge, Hair/Skin/Sky mattes, orientation alignment | [34] |
| 10 | Tracking: Track Segment / Whole Clip progress, Jobs cancel, coverage bar click-to-seek, cut banner, Multi/Export parity | [34] / [62] |
| 10 | Workflow recording of a Subject mask step and replay onto another asset | [63] |
| 11 | Depth Effects inline card, Pick Focus reticle and focus band, Depth View modes, focus keyframe strip on video | [69] |
| 11 | Depth mask Near–Far dual slider and Pick Depth in Styles › Mask | [34] |
| 14 | Retouch cursor rings and live donor preview across zoom, pan, rotation, flips and Source Transform | [69] |
| 14 | Right-click and ⌥-click donor pick with no context menu on Heal/Clone; missing-donor pill; ⌃-click menu | [69] |
| 14 | 60 fps drag with 20+ strokes; Aligned vs Unaligned crosshair; Patch lasso; one undo step per stroke | [69] |
| 14 | Find Dust markers, dismiss badges, Accept All single undo, sensitivity sweep | [69] |
| 14 | Scoped keys: 1–9/0 opacity only in Retouch; [ ] and ⇧[ ⇧] on stills and video; Space play/pan; \ compare | [69] |
| 14 | Timed retouch on a stabilised clip stays locked across the Start/End boundary and matches export | [69] |
| 31 | Reference view (⌥V): HDR/EDR, narrow stage (<560 pt), wipe handle, badges near 0/100%, keyboard wipe, Graded↔Source | [34] / [66] |
| 31 | Match card and picker at 304 pt; multi-shot list; disabled Frame at Playhead on a gap; Import Still dismisses popover | [34] |
| 31 | Shot-scope gap refusal; slider pinning across cuts; ⌥V suppressed on Export/Text/Multi/Crop/Retouch/Brush; Escape priority | [34] |
| 31 | "Match Two Shots" tutorial end to end, including keyboard and VoiceOver | [98] |
| 33 | Pinned target bar visible while scrolling at 1280×820 and 820×570; ~160 pt slider travel; long names truncate | [34] |
| 33 | TonalRGB keyboard stepping and VoiceOver ("Shadows, selected, has adjustments"); ⌘K jumps into collapsed groups | [34] |
| 33 | Move Adjustments to Brush…, Save as Custom Style…, Rename… sheets; single ⌘Z restores stack | [34] |
| 33 | Tray toggle during playback and after a scrub via Media, Choose Media…, Show Media; state kept across tab round trips | [57] |
| 34 | Settings › Editing › Brushes 5/75/20, Restore, search "brush"; live rebasing while painting | [96] / [34] |
| 34 | 340 and 378 pt widths: no truncated fixed labels, 20-char layer name in the target bar | [34] |
| 34 | Invert and Overlay in the same place for every mask type (wireframes 1a–3b) | [34] |
| 34 | Done, B and Escape exit paint; Paint/Erase polarity notes; [ ] on style brush; Delete removes a layer; ⌘Z per action | [34] |
| 34 | VoiceOver reads "Editing target: …" and names every row action, menu and segment | [34] |
| 34 | Stepped slider tick marks in Settings; disclosure indentation in Layer, Mask and Adjustments | [65] |
| 41 | Stabilisation controls, live zoom readout, CropOverlay safe-area guide alignment, Jobs cancel, stale banner, VoiceOver | [69] |
| 41 | Real-footage 60 fps playback; rolling-shutter band count; VTOpticalFlow vs Vision timing | [69] (perf: 99) |
| 42 | Segment Speed and Freeze Frame popovers: outside-click dismiss, commit cadence, short-segment caption, Auto→Mute hint | [62] |
| 42 | Speed Ramp curve editor drag, point add/delete, presets, keyboard and Escape focus | [62] |
| 42 | 3-lane trailing column alignment as the High-FPS Conform chip appears, at narrow and wide widths | [62] |
| 42 | Live A/V smoothness on ramped, conformed and retimed MKV clips; optical flow vs frame blend on HDR/Log | [62] (perf: 99) |
| 42 | "Slow Motion & Freeze Frames" tutorial end to end | [98] |
| 51 | Browse | Cull switch (⌥C); HUD wrapping at ~431 pt preview / 340 pt inspector; Compare Best enter/exit | [67] |
| 51 | Eye Loupe (F) on RAW; reject dimming and pick/reject tints in Grid, Strip and Rows; VoiceOver labels | [67] |
| 51 | Early-launch mark persistence, ⌘Z/⇧⌘Z, History, relaunch and relink; memory release on mode exit | [67] |
| 53 | Version stack tiles (Keeper badge, Dup/Trim pills), MediaVersionsBar counts, Info Versions row, Flag: Accidental refresh | [67] |
| 53 | ⌘Y Quick Look Original toggle, responder chain across windows, ←/→ while open | [67] |
| 53 | Spotlight provisional → native ordering and Quick Look → poster upgrade on real and removable volumes | [67] |
| 54 | Heat-strip legibility on dark and bright posters in Grid and selector; tile tooltip summary | [67] |
| 54 | Media › Moments layout, progress and cancel, 500 ms Jobs delay, playback/export pause | [67] |
| 54 | Transport Moments menu; Return keeps a suggestion without hijacking Open in Picture or Commit Crop; Play Moments Only feel | [66] / [62] |
| 57 | Help shows preview and tray on the left; Feedback section opens on tutorial finish and clears on the next | [98] |
| 57 | AI Generation and Workflows never replace the preview area | [57] |
| 57 | Picture centred with Timeline and Media hidden (clip and still); on the controls row when either is shown; full screen centred | [57] |
| 57 | Rail first icon at the same y on every tab at three heights; rail icon size confirmed with the owner; tutorial rail highlight | [57] |
| 57 | Collapse All / Expand All on every tab; Reset UI state (now: starting sections per O-1) | [57] |
| 57 | Native full screen: rail and inspector reach the top with no black band | [57] |
| 58 | Status items without clipping at 960 and 1440 pt; Reset Edits enable/disable with selection; Undo restores edits | [58] |
| 58 | Rail height constant while jobs run and history grows | [57] |
| 58 | Browse | Cull switch renders and toggles (re-check after the O-15 relabel) | [67] |
| 97 | Every screen correct in Near Black and Graphite, at the smallest supported window | [65] |
| 97 | Keyboard-only and VoiceOver walk of each workflow in UX-206 | [65] |

#### From the plan scan (P2)
##### Backlog P2: open hands-on GUI checks (not recommendations)

Format: plan · check · plan that should carry it. Sources: plan Verification sections and `OPEN_ISSUES.md` "Live GUI checks still open".

**Export and Batch → [74]**
- 59 · Photo | Video switcher, categorised 2-column cards and Saved Presets: height and spacing in a 378 pt inspector · [74]
- 59 · Auto-follow photo↔video, manual pin, and the Switch to Photo/Video banner · [74]
- 59 · Photo vs Video Output Settings (DPI picker, Print orientation, colour space, EXIF/GPS toggles, 10-bit HEIF, TIFF compression, poster-frame, TargetSize modes) · [74]
- 87 · 11-tile preset grid balance in Export and Batch; Reel HDR picker and Fit under 8 MB toggle · [74]
- 85 · Carousel seam divider and badge alignment at 1× and Retina; anchor shifts; All / ‹ / › slide stepping · [74]
- 88 · NSSharingServicePicker from a row, Share All…, Quick Export Share…, shareLastExport · [74]
- 88 · Photos permission flow (addOnly vs named album readWrite, denial fallback); Save All to Photos on a Carousel group · [74]

**Preview, guides and Multi → [66] / [69] / [73]**
- 84 · Safe-zone overlay alignment during crop drag, zoom/pan, Text drag and Export Follow-preset switching; legibility on bright and dark footage · [69]
- 84 · View › Safe-Zone Guides menu, Settings › UI › Layout grid-crop toggle, Text overlap callout · [73]
- 86 · Profile Grid drag-to-reorder, 3:4/4:5/1:1 switching, selection border, scrolling with more than 18 items; Compare ↔ Profile Grid switch · [66]
- ui-foundation · Retina/1× window moves: pan does not jump, Export outline 2 pt, checkerboard alignment, no drift of crop, brush, retouch and text overlays · [66]
- ui-foundation · Palette jump to a control from native full screen mounts the inspector within 2.5 s; focus, highlight and announcement · [93]
- ui-foundation · Enhance: popover after run, spinner after about 500 ms, arrow target, chips, Enhance Again, Undo, VoiceOver on both targets · [66]

**Shell, tray and status → [57] / [58]**
- ui-foundation · Grid edge drag, keyboard and VoiceOver sizing; status-line Timeline/Media/Inspector toggles; View menu layout items; Settings › Layout rows · [57]
- ui-foundation · Tab switches across all 13 tabs keep selector scroll, focus and playback; both full-screen modes; Expand Preview recovery · [57]
- ui-foundation · Status line order and spacing, note collapse under 900 pt, History/Jobs popovers, Reset Edits enablement · [58]
- 99 · Current file deleted or moved while open; read-only and network volumes; full disk during export; sleep/wake mid-job; quit mid-export · [58] (robustness checklist stays in 99)

**Timeline → [62]**
- 62 · Filmstrip decoding and cancellation on long clips; legibility of titles, speed pills and badges at 1120×740 and 1440×900 · [62]
- 62 · 60 fps scrubbing, pinch zoom, ruler ticks, snap guides across all lanes, playhead accuracy · [62]
- 62 · Badge clicks focus the owning section; ⌥-click bypass with one Undo and Automation; +N overflow; single and double click on the upper body · [62]

**Workflows → [63]**
- 63 · None yet (Milestone 2 UI not built). At Milestone 2: port wiring, drop-on-wire, Skip, delete-and-heal, Tidy, and dry-run counts matching the evaluator · [63]

**Record, Composite and Stream → [64]**
- 64 · Switch Media ↔ Record subtabs with a clip loaded: no duplicate transport or timeline, hidden audio pauses, Timeline/Media toggles act on the visible region · [64]
- 64 · Drag selector tiles onto Composite and Capture slots; role badges; Grade/Trim Source round trip refreshes frames · [64]
- 80 · Route A multi-source playback, layout keys, scene cuts, ducking, title cards (⌘T); pixel parity with `composite frame/run` · [64]
- 80 · Global ⌃⌥ cue hotkeys with another app frontmost; Mission Control conflicts; failed-hotkey banner · [64]
- 81 · `composite_regions.py` on real Zoom, Teams, Meet and OBS recordings; New from One Recording…, Open in Composite, drawing and resizing, Apply To, Presenter, Use These Regions on 16:9 and portrait · [64]
- 81 · Tidy, Presenter, Screen only and Talking head presets; 1.5× warnings; stretch markers; Hide Others Blur/Cover parity · [64]
- 89 · Live screen preview for Display, Window, App and picker; Lutty windows excluded; Record handoff · [64]
- 89 · ⌘Tab continuity; occlusion and Pause Preview badge; TCC grant/revoke and Restart Lutty to Apply · [64]
- 89 · Layout Studio: drag with ⌘ bypass, 8-point resize with modifiers, image drop, right-click menu, Tab/arrow/⌘D/⌫ without stealing focus, borders, fonts, Save Layout As / Apply to All Scenes · [64]
- 82/89 · Permission prompts on ad hoc build; each source alone and together; camera handoff; mic meter stops when leaving Capture · [64]
- 83 · Meeting-app matrix (Zoom, Teams, Meet in Chrome and Safari, Slack): share picker, received size and frame rate, text readability, sound, overlays, size change on air · [64] (results recorded in 83)
- 83 · Display arrangement, pointer guard, clamshell, sleep/wake, quit while On Air · [64]

**Help and palette → [98] / [93]**
- 98 · A person completes each tutorial without outside help · [98]
- 93 · Palette takes keys from the viewer and returns focus where it was · [93]

#### From the OPEN_ISSUES scan (O)
These are verification tasks, not recommendations. Each line is: check summary (source heading slug). Near-duplicates are merged. "OI#" stands for `OPEN_ISSUES#`. Real-footage, hardware and OS-floor checks with no UI content are listed together at the end.

###### [57] 57-sections-reset-and-layout-fixes-UI-NEXT.md
- Rail: first icon at three window heights, top alignment on AI Generation, Workflows and Help, tutorial spotlight at the reduced icon size (OI#sections-reset-ui-and-help; OI#ui-foundation-review).
- Inspector header: 60 pt proportions and art in both themes, "Batch | Workflows" at 340 pt, Settings section words switching (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04).
- Collapse and expand every tab and Settings scope. Run Reset UI from the status line, menu and palette. Tutorial reveals and palette jumps still bring controls into view. Workflows Collapse All doesn't instantiate Generation (OI#sections-reset-ui-and-help; OI#ui-foundation-review).
- Switch across all 13 tabs: selector scroll, focus and playback survive. Preview full screen and native full screen: chrome bleed, backgrounds reaching the top, tray reservation, Inspector and chevron recovery. Narrow-window transport compression (OI#ui-foundation-review; OI#sections-reset-ui-and-help).
- Palette jumps with the Inspector hidden reveal it, and scroll, highlight, focus and VoiceOver land on lazy controls. A jump from native full screen lands within 2.5 s. ⌥⌘I or full-screen entry mid-jump cancels silently. A jump during an Automation capture leaves the layout unchanged. Go to Picture keeps the Inspector hidden (OI#ui-foundation-review).
- View menu (selector size, Cycle, Hide/Show, Inspector, lanes, Single/Multi, Show Info, Reset Overlay Positions, Reset Layout). Settings › Layout rows update live (OI#ui-foundation-review; OI#one-preview-area-and-a-custom-layout-plan-56).
- Selector: sizes from the menu, ⇧⌘M and ⌃⌘M. Grid edge drag with the 120 pt preview floor, keyboard and VoiceOver steps at short heights (spoken % matches, Increment at the cap does nothing), persistence after relaunch. ⌘F in every size and with the Inspector hidden (OI#one-preview-area-and-a-custom-layout-plan-56; OI#ui-foundation-review).
- Regions across tabs with stills, clips (with and without moments), an empty library and a library filtered to nothing: tray and selector stay anchored, still controls sit in one row, the moments lane appears only after the duration loads, narrow and short windows collapse cleanly (OI#ui-foundation-review).
- Inspector toggle on every tab including AI Generation, Workflows and Help. Tutorials that restore a hidden Inspector, lanes or selector (OI#one-preview-area-and-a-custom-layout-plan-56).

###### [58] 58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md
- 3-zone status bar alignment and responsive widths (compact notes below 1040 pt, icon-only Undo/Redo below 940 pt, toggle notes collapse below 900 pt). Live Undo/Redo across Edits (including a pending Auto Frame), Unify, Composite and the Capture Layout Studio (OI#record-crash-fix-3-zone-status-bar-picture-stabilisation--per-subheading-resets; OI#ui-foundation-review).
- Status order Reset Edits → Reset UI → History → Jobs → Timeline → Media → Inspector. History popover quick buttons and live tooltips. Jobs popover active count and orange failure highlight. Reset Edits enabled states (OI#ui-foundation-review).
- Timeline and Media toggles on a clip, a still and with no media. Inspector toggle only on Unify. Hidden Media returns as the strip. Reset UI status text (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#ui-foundation-review).
- Missing Media: auto-rebind, the Remove and Clear Missing popovers with and without saved edits, Check All Missing…, read-only library warning banner (OI#ui-foundation-review; OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).
- Jobs: Models routing after the EnvironmentObject removal. Download All with Cancel All. Open Settings › Models from a finished job. Repeated offline retries add no rows (OI#ui-foundation-review; OI#on-device-ml-foundation).

###### [65] 65-ux-foundations-UI-NEXT.md
- Per-subheading reset ↺ on every tab: placed before the chevron, hover state, dimmed at default, single-step Undo/Redo (OI#record-crash-fix-3-zone-status-bar-picture-stabilisation--per-subheading-resets).
- Form value columns line up in Media, Unify, Export and Settings. Pickers and icon menus work by keyboard and VoiceOver (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04).
- Selected and disabled states on preset tiles, segments, badges and selection rings with Increase Contrast and Differentiate Without Color (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#workstream-3c-visual-nle-timeline-plan-62-stages-12).
- Shared rows (`LuttyInlineSliderRow` mixed values, step rounding and reset; `LuttySetting*` rows) at 340 and 378 pt (OI#ui-foundation-review).

###### [66] 66-transport-and-preview-UI-NEXT.md
- Preview controls row at 820 pt, 1120 pt and wider with Multi paging; it may be about 50 pt too tight at 820. Still row on Media above the style carousel, on Batch and Settings, with no media and in full screen. Expand Preview state (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04).
- Picture placement: letterboxed clips and stills sit on the transport or controls row and centre when Timeline and Media are both hidden. Retina alignment of crop, brush, retouch, text and the Export outline. Moving between 2× and 1× displays: no 2× pan jump, 2 pt outline, aligned 12 pt checkerboard, no 1 px seams at any pan edge (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#sections-reset-ui-and-help; OI#ui-foundation-review).
- Overlays: Info overlay right-click Move To, Hide and Reset Position after a resize, plus the accessibility Hide. Clicks beside overlays still reach the canvas (OI#one-preview-area-and-a-custom-layout-plan-56; OI#ui-foundation-review).
- Enhance: borderless look, spinner after about 500 ms, popover opens with results and stays closed if the selection changes mid-run, chips, owner arrows, Enhance Settings… and Enhance Again, "Runs on…" updates live, Undo, compact width, VoiceOver, the Level & Frame migration (OI#ui-foundation-review; OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#one-press-enhance).
- Multi preview: 4 and 9 4K clips (performance, drift), joining during playback, reverse and 3×, solo and ⌥-click mix, audio edits heard, live edits in the current cell, Page Up/Down, back to Single, `ui screenshot` with Multi on (OI#one-preview-area-and-a-custom-layout-plan-56).
- Profile Grid: drag to reorder, 3:4/4:5/1:1, accent selection, scrolling with more than 18 items, switching between Compare and Profile Grid (OI#workstream-g-local-first-instagram-workflow-plans-8488).
- Viewer reference compare (⌥V): SDR and HDR on EDR, widths below 560 pt, wipe handle hover and keyboard, Graded ↔ Source atomicity, suppression in Compare modes and on Export, Text, Multi, Crop, Retouch and Brush (OI#workstream-b-shot-matching-plan-31).
- Transport Moments menu: Return keeps suggestions without hijacking Media open or Crop commit; Play Moments Only gap-skipping on retimed clips (OI#workstream-c-batch-culling-clip-organisation-moments-and-speed).
- Save Frame (Grab Frame) menu opening and disabled dimming. Play/Pause tutorial target alignment (OI#ui-foundation-review).

###### [67] 67-media-library-and-culling-UI-NEXT.md
- Cull: Browse | Cull switch (⌥C, icons, tooltips, VoiceOver value), narrow HUD wrapping, Compare Best (⌥Space, exits on Space), Eye Loupe (F, RAW tone mapping), reject dimming and mark tints in Grid, Strip and Rows, VoiceOver labels, marks after early launch, ⌘Z, relaunch and relink, memory released on 2,000-item folder switches (OI#workstream-c-batch-culling-clip-organisation-moments-and-speed; OI#ui-foundation-review).
- Version stacks: tiles (Keeper badge, Dup/Trim pills), MediaVersionsBar counts, the Info Versions row, live Flag: Accidental. ⌘Y Quick Look toggle and ←/→ stepping. Spotlight provisional ordering and Quick Look-to-poster upgrades on unindexed and removable volumes (OI#workstream-c-batch-culling-clip-organisation-moments-and-speed).
- Moments heat strip legibility on dark and bright tiles. Media › Moments progress and cancel, the 500 ms delayed Jobs entry, pause during playback and export (OI#workstream-c-batch-culling-clip-organisation-moments-and-speed).
- Analyse on Open: toggle, low-priority Jobs, automatic pause, immediate cancel, FolderWatcher settling slow copies, disabled cleanly on read-only folders, no network without opt-in. Enhance on Open: Jobs pause, cancel and reload (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions; OI#one-press-enhance).
- Place names: lookup fills Day/Event, Group: Place, tooltips, Info and search. Offline restore after relaunch, coordinate fallback and retry, Clear Saved Place Names, narrow two-line headers, VoiceOver. Fix if confirmed: the `MediaSectionHeader` hint reads after the value (OI#post-v070-place-names-and-capture-adapter; OI#v070-development-handoff).
- Shared tray: Media toggle, Choose Media… and Show Media during playback and after a scrub. Collapsed transport filename truncation at 820×570. Empty-library Media · Add. Selection, playhead, search and draft kept across tabs (OI#workstream-b2-custom-adjustment-brushes-tonal-rgb--media-tray-plan-33).
- Tiles and filter: Grid badges, context menu, ⌘/⇧-click, tray check badges, Filtered chip, selector icon column, filter popover, Clear from the right-click menu, the Grid filter icon focusing search, Info keyboard focus and scroll performance (OI#one-preview-area-and-a-custom-layout-plan-56; OI#one-selection-batch-and-workflows-plan-55; OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#explicit-hdr-input-and-capture-metadata).
- Copy Edits, Paste Edits and Paste Special: shortcuts, focus, controls, multi-selection undo/redo, cross-window paste, Automation recording (OI#spotlight-and-copied-edits).
- Library v2: migration with a timestamped backup, folders over 500 items stay responsive, cross-folder undo, quit and relaunch keep changes (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).
- AI Generation on the shared preview: job preview honours the picture anchor, the Clean Up source stays, a tray click returns to library media, Show Library Media / Preview Job, Multi drops to Single, the "1 of N" picker at 304 pt, VoiceOver timestamps, audio exclusivity, ⌘K style switches to Styles, Escape (OI#sections-reset-ui-and-help).

###### [34] 34-brush-layers-adjustments-UI-NEXT.md
- Settings › Editing › Brushes: 5% / 75% / 20% defaults, Restore, search "brush". New brushes start from the defaults. Live rebasing leaves sliders the user moved (OI#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34).
- Inspector at 340 and 378 pt (1280×820 and 820×570): the pinned target header stays visible while scrolling, no label truncation, a 20-character layer name middle-truncates, about 160 pt of slider travel (OI#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34; OI#workstream-b2-custom-adjustment-brushes-tonal-rgb--media-tray-plan-33).
- Invert and Overlay sit in the same position under Mask for every mask type. Disclosure indentation in Layer, Mask and Adjustments. Stepped slider ticks (OI#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34).
- Painting: Done, B and Escape exit. Paint/Erase polarity notes on normal, inverse and smart masks. [ ] sizes the brush on stills and video. Delete removes a layer. Undo Stroke, Fill and Clear (OI#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34).
- Keyboard and VoiceOver: "Editing target: …", row actions, ⋯ and Add menus, Paint | Erase, Tonal RGB announcements and arrow/Home/End stepping, ⌘K into collapsed groups, Vignette switching to Whole Image (OI#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34; OI#workstream-b2-custom-adjustment-brushes-tonal-rgb--media-tray-plan-33).
- Custom styles: the Move Adjustments to Brush…, Save as Custom Style… and Rename… sheets, Delete, snapshot independence, single-step ⌘Z (OI#workstream-b2-custom-adjustment-brushes-tonal-rgb--media-tray-plan-33).
- Smart masks M1: picker, badge, status, Invert, Overlay and person chips at 378 pt. Overlays never appear in Compare or Export. Undo of mask choices and Retry. Multi-person chips. Workflow recording of a Subject step. VoiceOver (OI#smart-masks-plan-10-stage-1).
- Smart masks M2: overlay alignment across geometry, zoom and Retina. First-use download card vs bundled models. iPhone Portrait camera mattes. Fine Edges and Refine with Brush. Track progress, Jobs cancel, coverage-bar seek and the cut banner (OI#milestone-2-plan-10-stages-23--plan-94-camera-mattes).
- Shot Match: card and picker at 304 pt, the multi-shot list, Frame at Playhead disabled on a gap, Skin-Aware caption, Import Still dismisses the popover, gap refusal and slider pinning during playback, Escape priority (OI#workstream-b-shot-matching-plan-31).
- Personal Auto live Styles interactions. Style hover preview redraws without chrome flicker, including after a .cube reload (OI#personal-auto; OI#ui-foundation-review).
- On-screen evidence for stacked brushing (the capture was black), row menus and slider gestures (OI#8-editor-workflow-and-layout-requested-during-the-v030-cycle).

###### [69] 69-picture-tab-UI-NEXT.md
- Stabilisation: at the bottom of Picture, disabled with "Video only" on photos. Controls, live zoom readout, dashed safe area and borrowed-margin feedback while dragging the crop, Jobs progress and cancel after 500 ms, stale-source banner with Reanalyse, VoiceOver (OI#record-crash-fix-3-zone-status-bar-picture-stabilisation--per-subheading-resets; OI#workstream-b2-video-stabilisation-plan-41).
- Retouch: cursor rings and donor preview aligned across zoom, rotation and flips. Right-click and ⌥-click donor picking, the missing-donor pill, the ⌃-click menu. 60 fps drags with 20+ strokes. Patch lasso. Find Dust markers and Accept All. Scoped keys (1–9/0, [ ], Space, \). Timed strokes on a stabilised clip (OI#workstream-b2-retouch-brushes--plan-31-shot-match-follow-up-plans-14--31).
- Spot placement after crop, turn, straighten and perspective. Zoom and pan, keyboard repeat, VoiceOver, save and reopen, live latency on RAW (OI#spot-removal).
- Per-shot Picture: Clip/Shot scope and chevrons across cuts, freezes and gaps (also retimed). Mid-drag latching with one undo per drag. Header at 340 and 378 pt. Timeline override pip contrast. VoiceOver and keyboard (OI#post-v070-place-names-and-capture-adapter).
- Safe-zone overlay alignment during crop drag, zoom and pan, text drag and the Export preview (Follow Export Preset). The View › Safe-Zone Guides checkmark. The 3:4 Grid Crop toggle (OI#workstream-g-local-first-instagram-workflow-plans-8488; OI#ui-foundation-review).
- Spot-check Geometry: brush, text and style layers stay registered after rotate, straighten and perspective (OI#2-expert-pass-on-auto-frame-geometry-and-picture-controls).

###### [73] 73-audio-and-text-UI-NEXT.md
- Token text: `TextOverlayEditor` opens on the resolved display without stealing focus, raw editing with Return/Space, Esc/Done/focus loss. Insert Token previews and single-step ⌘Z. Issue badges, callout contrast and the 3-line cap. `{index}` redraws on mark changes (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).
- Text Layers safe-zone overlap callout. Text selection chrome and text menus. Re-test the inspector hit-testing and focus faults seen at `44d7ffd` (OI#workstream-g-local-first-instagram-workflow-plans-8488; OI#8-editor-workflow-and-layout-requested-during-the-v030-cycle).
- Audio inline EQ, Gain and Denoise rows at 340 and 378 pt. Palette jump to Audio Gain with Level collapsed. Audio Match live GUI (OI#ui-foundation-review; OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#v070-development-handoff).

###### [62] 62-visual-nle-timeline-UI-NEXT.md
- Filmstrip tiles populate and cancel on long clips. Titles, speed pills and badges legible at 1120×740 and 1440×900 (OI#workstream-3c-visual-nle-timeline-plan-62-stages-12).
- Scrubbing, pinch-to-zoom, adaptive ruler, magnetic snap guides, playhead accuracy (OI#workstream-3c-visual-nle-timeline-plan-62-stages-12).
- Badge clicks focus their section. ⌥-click bypass with undo and Automation. +N overflow on narrow segments. Body click select, double-click delete, right-click split. VoiceOver across lanes, badges and ruler (OI#workstream-3c-visual-nle-timeline-plan-62-stages-12).
- Shot Speed and Freeze popovers: outside-click dismiss, commit cadence, max-rate caption, Auto → Mute hint. Speed Ramp curve editing and Escape. 3-lane trailing column with the High-FPS Conform chip. Timeline speed controls with VoiceOver. Playback smoothness on ramped, conformed and MKV clips (OI#workstream-c-batch-culling-clip-organisation-moments-and-speed; OI#implementation-order).
- Suggested cuts: pointer hits, Return and Delete on focused ticks, menu navigation, selection changes, Jobs cancel, VoiceOver (OI#shot-detection).

###### [74] 74-export-and-batch-UI-NEXT.md
- Export presets: Photo | Video switcher, 2-column cards in 378 pt, Saved presets section, auto-follow and pinning with the Switch to Photo/Video banner, adaptive Output Settings, Save/Rename/Delete/Undo Delete, detaching on change, persistence, Export Sets and ⌘K (OI#workstream-3a-photo--video-export-split-and-photo-presets-plan-59; OI#workstream-g-local-first-instagram-workflow-plans-8488).
- Batch › Export with single and mixed selections. Photo and Video Preset pickers, privacy toggles, queue names, VoiceOver (OI#workstream-3a-photo--video-export-split-and-photo-presets-plan-59).
- Instagram: Reel HDR picker and Fit under 8 MB. Carousel seams and badges at 1× and Retina, anchor shifts, slide focus. Alignment slider. Batch Carousel mode, frame, fill, preflight counts, grouped queue actions (OI#workstream-g-local-first-instagram-workflow-plans-8488).
- Share…: video and still from the button and the menu (AirDrop, Messages, Mail), cancel, absent on failed, cancelled, running or deleted rows, VoiceOver and tooltip, narrow row with Save to Photos, Share All…, Share Last Export (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions; OI#workstream-g-local-first-instagram-workflow-plans-8488).
- Photos permission flow and Save All to Photos. Reel Cover thumbnails and grid offset. Post Notes editing, counters and Copy Caption (OI#workstream-g-local-first-instagram-workflow-plans-8488).
- Export Sets: create, reorder, edit, delete with Undo, unreadable sets.json banner, grouped queue card, Cancel and Retry Failed, Quick Export replaying a set, Batch Export Set mode and shortcut, Poster Frame hides Audio and uses the playhead (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).
- Token exports: "Preparing export metadata…", "Already preparing an export.", cancel, Quick Export "Queued …" timing (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).
- Batch Apply and Export, the Enhance Batch button with cancel during analysis and undo (OI#one-selection-batch-and-workflows-plan-55; OI#one-press-enhance).

###### [63] 63-visual-workflow-node-editor-UI-NEXT.md
- Workflows at 304 pt: name field, 2-row step cards, Missing Clips picker. Last Run auto-expand, Notice badge, Library error note. The Lutty Tools record command and pause (OI#sections-reset-ui-and-help; OI#one-selection-batch-and-workflows-plan-55).

###### [64] 64-record-tray-media-and-timeline-integration-UI-NEXT.md
- Record opens with an existing saved Composite project without crashing (OI#record-crash-fix-3-zone-status-bar-picture-stabilisation--per-subheading-resets).
- Permissions on an ad hoc build: Allow…, Open Settings, Restart Lutty to Apply. The Choose Screen… flow with Lutty windows excluded (OI#record-capture-tab; OI#post-v070-place-names-and-capture-adapter).
- Sources alone and together (display, window, app). Lutty windows, the floating strip and the menu-bar item are absent from the recording. Live screen preview. Camera hand-off without "in use". Camera-slot messages (OI#record-capture-tab).
- Mic meter moves before recording and stops on leaving Capture. Preview pauses when inactive or covered, ⌘Tab continuity, Pause Preview (OI#record-capture-tab).
- Countdown: Esc and Cancel restore the preview, ⌘Return, ⌃1–⌃3, VoiceOver. Floating strip clicks without activating Lutty, Full Keyboard Access and VoiceOver, resizing. Menu-bar Mark, Stop and Show Lutty (OI#record-capture-tab).
- Device loss mid-take, low-disk warning and stop, an unplugged Save To blocking Record, quit while recording or finishing, attachments and marks in Review, Discard to the Bin (OI#record-capture-tab).
- Layout Studio: click, magnetic drag, resize, image drop, context menu, keys without stealing focus, borders, text overlays, Save Layout As…, Apply to All Scenes, Undo/Redo, pixel match with `composite frame` (OI#record-capture-tab).
- Composite: Route A playback, layout keys 1–5, title cards (⌘T), global ⌃⌥ cues and the conflict banner, the Global Recording Cues editor, Continue in Composite and Quick Export, shortcut scoping (OI#record-capture-tab).
- Regions: New from One Recording…, Open in Composite, drawing and Apply To, clean-up presets, warnings above 1.5×, Hide Others (OI#record-capture-tab).
- Stream: Zoom, Teams, Meet and Slack picking "Lutty Stream", readability on a second machine, audio routing, pointer guard, sleep and clamshell, quit while On Air (OI#record-capture-tab).

###### [93] 93-command-palette-UI-NEXT.md
- Focus restoration, hold and repeat, input methods, VoiceOver, nested panels, large folders, scrolling to lazy controls and highlight (OI#implementation-order).
- New synonyms (Mask Overlay, Invert Mask, Moments) and jumps to the new destinations at normal and narrow widths (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).

###### [96] 96-settings-and-configuration-pass-UI-NEXT.md
- Every section at 340–378 pt. Shortcut recording and conflicts in the one-column list. Registry-backed rows and overlay row alignment, the overlay VoiceOver label and tooltip (OI#one-preview-area-and-a-custom-layout-plan-56; OI#ui-foundation-review).
- Migration from UserDefaults. CLI `settings set/reset` reflected after relaunch. Restore … Defaults kept in sync with overrides.json. The Freeze Frame menu label follows its default. Live propagation (OI#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions).
- Settings › Models at 340 and 378 pt: VoiceOver, real download, cancel and resume, Verify and Repair, the Licences sheet, quitting during a download or "Optimising for this Mac…". Empty Analysis Cache on a running app (OI#on-device-ml-foundation; OI#shared-analysis-cache).
- Enhance › Restore Defaults and the step migration. Personal Auto settings (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#personal-auto).

###### [98] 98-help-and-tutorials-pass-UI-NEXT.md
- Batch, Workflows and Unify tutorials: tray highlight, Inspector scrolls to the target, pause badge clickable through the spotlight, cancel by X or Esc while recording, Unify draft render, save panel and completion card (OI#help-tutorials-for-batch-workflows-and-unify).
- Tutorials started with sections collapsed and after Collapse All or Reset UI. Help keeps the preview and tray. Feedback content clears for the next tutorial. Sample highlights in Strip and Grid, including Unify's reel-add step (OI#inspector-preview-controls-and-hideshow-pass-2026-12-04; OI#sections-reset-ui-and-help; OI#one-preview-area-and-a-custom-layout-plan-56).
- End to end: Match Two Shots (the popover stays open from step 4 to 5, keyboard and VoiceOver), Slow Motion & Freeze Frames, Cull a Shoot, Record a Workflow (OI#workstream-b-shot-matching-plan-31; OI#workstream-c-batch-culling-clip-organisation-moments-and-speed; OI#sections-reset-ui-and-help).

###### [68] 68-unify-tab-UI-NEXT.md (Unify thread)
- Populated storyboard gestures, audio and VoiceOver. Real drag drops (forward, back, onto last, trailing slot) with hover and cancel. Clearing card titles with the inline warning. First poster with a title card and after a restyle. The Frame/Draft switch during playback. Save dialog, quit and cancel, Reveal in Finder, quit confirmation (OI#playback-storyboard-and-controls; OI#final-review-follow-up; OI#handoff-after-the-final-fixes).

###### Not UI checks (real footage, hardware, OS floor): keep with the feature plans
- Real-footage accuracy and latency: Cull, Moments, version trims, Shot Match, stabilisation throughput, frame-synthesis strobing, Shot Detection (OI#workstream-c-batch-culling-clip-organisation-moments-and-speed; OI#workstream-b-shot-matching-plan-31; OI#workstream-b2-video-stabilisation-plan-41; OI#shot-detection).
- Record hardware: 30-minute drift soak, ExFAT, SIGKILL, sleep and quit recovery, more than 2-channel interfaces, TCC across re-signing (OI#record-capture-tab; OI#post-v070-place-names-and-capture-adapter).
- macOS 14/15 runtime, physical audio and EDR, Finder drops, real save and open panels (OI#after-the-v030-release; OI#v031-baseline; OI#on-device-ml-foundation).

---

## 9. Plan file operations (proposed, not performed)

Nothing below has been done. Every operation waits for the owner's approval. It is best done in one commit by the coordinator, using `git mv` so history follows each file.

### 9.1 Renames: existing UI/UX plans → `-UI-NEXT`

| # | From | To | Why it counts as UI |
|---|---|---|---|
| R1 | `34-brush-layers-adjustments-ui-overhaul-NEXT.md` | `34-brush-layers-adjustments-UI-NEXT.md` | Styles inspector IA; "ui-overhaul" is dropped because the suffix now says it |
| R2 | `57-sections-reset-and-layout-fixes-NEXT.md` | `57-sections-reset-and-layout-fixes-UI-NEXT.md` | Shell, sections and layout; gains rail, bias and menu-bar work |
| R3 | `58-status-tray-media-chrome-and-missing-samples-NEXT.md` | `58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md` | Status tray; gains the split trays and the info area. Its Missing Media part is done and stays recorded |
| R4 | `62-visual-nle-timeline-NEXT.md` | `62-visual-nle-timeline-UI-NEXT.md` | Its remaining Stages 3–4 are timeline UI |
| R5 | `63-visual-workflow-node-editor-NEXT.md` | `63-visual-workflow-node-editor-UI-NEXT.md` | Milestone 1 (core and CLI) is done; Milestone 2 is the canvas UI (OA-5) |
| R6 | `64-record-tray-media-and-timeline-integration-NEXT.md` | `64-record-tray-media-and-timeline-integration-UI-NEXT.md` | Record tray, selector and timeline integration |
| R7 | `93-command-palette-NEXT.md` | `93-command-palette-UI-NEXT.md` | Palette UI and the shared search index (OA-5) |
| R8 | `96-settings-and-configuration-pass-NEXT.md` | `96-settings-and-configuration-pass-UI-NEXT.md` | The Settings screen; the registry and CLI stay in scope (OA-5) |
| R9 | `98-help-and-tutorials-pass-NEXT.md` | `98-help-and-tutorials-pass-UI-NEXT.md` | In-app help, tutorials and onboarding |
| M1 | `97-ui-polish-pass-NEXT.md` | `97-ui-polish-pass-LATER.md` | Moved to the **end of the Deferred table**. The file is cut to a pointer (9.3) |

**Cross-links to update after the renames.** These files reference the old names (`grep -rl` over `Plans/`, `OPEN_ISSUES.md`, `README.md`, `DESIGN.md`, `CLI.md`, `AGENTS.md`, `Sources/` and `Scripts/`):

| Old file | Files referencing it |
|---|---|
| 57 | 8 |
| 97 | 6 |
| 96 | 5 |
| 98 | 5 |
| 62 | 3 |
| 93 | 3 |
| 34 | 2 |
| 58 | 2 |
| 63 | 1 |
| 64 | 1 |

Replace them mechanically, then re-run the doc link check if one exists.

### 9.2 New files (UI-NEXT)

| # | New file | Title | Seeded from |
|---|---|---|---|
| N1 | `65-ux-foundations-UI-NEXT.md` | UX Foundations: Principles, Patterns and Glossary | TRIAGE §2 (patterns), UX-001 glossary table, UX-014 ladder table, items [65], and the Plan 97 content in 9.3 |
| N2 | `66-transport-and-preview-UI-NEXT.md` | Transport and Preview | Items [66] |
| N3 | `67-media-library-and-culling-UI-NEXT.md` | Media Library, Selection and Culling | Items [67] |
| N4 | `68-unify-tab-UI-NEXT.md` | Unify Tab | Items [68], with a header stating that the Unify thread signs off (`UNIFY-RESUME.md`) |
| N5 | `69-picture-tab-UI-NEXT.md` | Picture Tab: Explicit Crop, Destinations and Task Order | Items [69] |
| N6 | `73-audio-and-text-UI-NEXT.md` | Audio and Text: Task-First Controls | Items [73] |
| N7 | `74-export-and-batch-UI-NEXT.md` | Export and Batch | Items [74] |

The numbers 65–69, 73 and 74 are unused today. They sit beside the existing UI plans (56–64) and before Unify (70–72); 73 and 74 follow the Unify block. If the owner prefers one contiguous block, the alternative is 65–71, but 70 and 71 are taken, so 73 and 74 is the nearest fit.

### 9.3 Plan 97: what moves where

| Plan 97 content | Goes to |
|---|---|
| Principles, Lutty's own 1–5, and general usability 6–13 | **65 §Principles**, as the top layer above the six principles and fifteen patterns. The mapping is in TRIAGE §2. |
| §1 Screen and state atlas | **65 §Verification**, as a method. The atlas exists as `tour-0.10.0` plus `Scripts/ui-capture`; the missing states are in Appendix 8.3. |
| §2 Tokens, Components and Icons | **65**, UX-205 (a token and component guide with a drift check, no visual change) and UX-012 (icon-only policy). |
| §2 Layout | Superseded by UXP-1 and UXP-2 (UX-014, UX-015). Browser search, sort and filter placement → UX-036 in **67**. |
| §2 Words | Superseded by UX-001 (glossary) and UX-003 (tooltip style, O-18). |
| §2 Appearances | A hands-on check in **65**. No redesign. |
| §3 Workflows table | **65**, UX-206. The eleven workflows become per-plan acceptance tests with target and actual step counts. |
| §4 Structure | Superseded by items: rail → UX-017 and UX-133 (57); menu bar → UX-023 (57); context menus → UX-011 (65) and UX-039 (67); the Enhance, Jobs, History and palette overlap → UX-028 (66), UX-131/132 (58) and UX-126 (93). |
| §5 Feedback and states | **65**, UX-204 (progress, empty, error and stale contract). The running version at the bottom left → UX-209 in **58**. |
| §6 Accessibility | **65**, UX-202 (accessibility baseline), OA-6. |
| §7 Interaction detail | **65**: UX-203 (one slider behaviour) and UX-207 (system feedback from Plan 94). Selection → UX-007 and UX-035. Viewer → UX-029, UX-030 and UX-060. |
| Deliverables, Verification and Risks | **65 §Process and §Verification**. Kept: "every finding is fixed or declined by the owner with a reason", "sequence, not drop", "structure changes need owner agreement one by one", "hands-on checklist is mandatory", the glossary scan and the theme-literal check. |
| How the work is split, Stages, the `LuttyApp.swift` risk | Dropped: replaced by `AGENTS.md` and the UI-NEXT order, and the file is now 121 lines. |
| What stays in `97-ui-polish-pass-LATER.md` | A short scope: "After the UI-NEXT set lands, re-run a full-app expert review against 65's principles and patterns, using the capture tool; findings feed new UI-NEXT items." Plus a link to this triage. |

### 9.4 Feature plans that keep their names (UI items moved out)

Each feature plan gets one line near its status, for example: "UI/UX follow-ons for this plan are tracked in [NN-…-UI-NEXT.md](…) as UX-…".

| Feature plan | UI items now in | Items |
|---|---|---|
| 00 ML foundation | 65, 58, 96 | UX-200, 201, 208, 216 |
| 10 Smart masks | 34, 98 | UX-212, 218 |
| 11 Depth effects | 69, 98 | UX-066 (part), 218 |
| 14 Retouch brushes | 69 | UX-066, 214, 281 |
| 22 Match audio (shipped) | 73, 34 | UX-074, 280 |
| 31 Shot matching | 34, 96 | UX-213, 217 |
| 33 Style controls, brushes and media tray | 34, 57 | UX-047, 055, 020 (map) |
| 41 Stabilisation | 69 | UX-069 |
| 42 Speed changes | 62 | UX-085, 086 |
| 51 Batch culling | 67 | UX-092–094, 210, 282 |
| 53 Capture metadata | 67 | UX-095 |
| 54 Moments | 62, 67 | UX-040, 089 (map) |
| 56 One preview area (shipped) | 57, 66 | UX-288, 032 |
| 59 Export presets | 74 | UX-096–107, 215, 250, 286 |
| 72 Unify comic split screen (Unify thread) | 68 | UX-245 |
| 80 / 81 / 83 Composite and Stream | 64 | UX-246–249, 290, 291 |
| 84 Instagram safe zones | 69 | UX-117 |
| 85–88 Instagram | 74 | UX-251 (and maps) |
| 89 Record layout studio | 64 | UX-111–113 |
| 90 One-press Enhance (LATER) | 66 | UX-028 |
| 94 macOS platform APIs | 65, 66, 58 | UX-207, 252, 254 |
| `ui-foundation-proposal-NEXT.md` | 65 | Component guide (UX-205) |

`ui-foundation-proposal-NEXT.md` is fully implemented. **Option:** rename it to `ui-foundation-proposal.md`, dropping `-NEXT` because it is done, or leave it as is. It is not part of the UI-NEXT set either way.

### 9.5 `Plans/README.md` index changes

1. **Next table.**
   - Rename the links and labels for R1–R9.
   - Add rows for N1–N7, each with user value, primary UI, dependencies and size from section 5.
   - Remove the Plan 97 row.
   - Add a lead paragraph: "The UI-NEXT plans (`*-UI-NEXT.md`) form one UX overhaul; build them in the order in TRIAGE §5.2, starting with 65."
2. **Deferred table.** Add `[97 · UI Polish Pass](97-ui-polish-pass-LATER.md)` as the **last row**: "Re-run a full-app UX review after the UI-NEXT set lands", Primary UI "all", Plan dependencies "65 and all UI-NEXT plans", Size M.
3. **Closing passes.** Update the order table:
   - 95 CLI parity → 96 Settings (UI-NEXT) → 98 Help (UI-NEXT) → 99 Robustness.
   - Note that 97 is deferred and its principles live in 65.
   - Update "Each pass leaves a check behind": the theme-literal scan moves to 65.
4. **Top bullets.** Update the UI foundation bullet to mention 65 as the next step, and the bullet listing "Plans 13–14, 34, …" to the new 34 filename.
5. **Shared UI and composition.**
   - Update the links to 62 and 59/74.
   - Rewrite the **Rail, Status Tray and Settings** bullet to describe the split trays (58), Settings and Help pinned to the bottom of the rail, the removed divider, and the left/right bias (57).
   - Rewrite the **Enhance control** bullet to point at 66.
6. **Recommended build waves.** Add a UI wave: 65 → 57/58 → 66/34/69/73/62 → 67/74/63/64 → 68/96/93 → 98.
7. **Owner decisions.** Add a pointer to TRIAGE §7 (O-1 to O-24, OA-1 to OA-6).

### 9.6 Other files to touch once approved (owner or coordinator only)
- **`OPEN_ISSUES.md`:** add a short "UX overhaul (TRIAGE)" heading that points to the UI-NEXT plans, and move the live GUI checks listed in Appendix 8.4 under their owning UI plans' headings, or leave them in place with a pointer.
- **`DESIGN.md`:** reserve sections for the glossary (UX-001), the patterns (TRIAGE §2) and the component guide (UX-205), filled when 65 lands.
- **`AGENTS.md`:** under "Repo conventions", add one line: "UI/UX work lives in `*-UI-NEXT.md` plans; read `65-ux-foundations-UI-NEXT.md` first."
