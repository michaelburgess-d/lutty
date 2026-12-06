# K — Language, menus, shortcuts and consistency

Review of Lutty 0.10.0 from the text captures in `.build/ui-capture/tour-0.10.0/`.
Material read: all 558 files in `menus/` (91 unique contents once byte-identical
`-1`/`-2` duplicates and repeated states are removed; 166 of the 558 are the two
Settings templates for shortcut and cue options), `menus/main-menu-bar.txt`, and
the `h=` tooltips across 148 `ax/*.txt` files (27,354 lines; 1,771 deduplicated
control + tooltip pairs, 894 distinct tooltip strings). One inspector crop was
viewed to confirm how pickers and slider resets render. No code was changed.

## Summary

Lutty's microcopy is often excellent at the sentence level — transport, filter
and Styles-slider tooltips explain scope, safety and undo in plain words — but
the *vocabulary* above the sentence level has grown one synonym per feature, so
the same concept changes name as the user crosses a tab, a menu or a tooltip.
Grading alone is called Style, Look, Styling, Recipe and Preset; automatic
correction is split across Enhance, Auto, Source Auto, My Auto and Input; and
the set of files an action will touch is named Current, Selected, Filtered,
Shown, Picked and Active in different places, which is the riskiest drift
because it governs batch and export. Menus compound the problem: none of the
in-app menus shows a keyboard shortcut or marks the current value, disabled
items never say why they are disabled, and the same right-click produces three
different thumbnail menus depending on mode. Shortcuts are extensive (151
commands) yet effectively invisible outside Settings, with 39 commands —
including Reset Edits and Save Frame — shipping unassigned and several keys
silently shared. Tooltips are the app's main teaching channel (median 9 words,
generally well written), but 204 section headers spend theirs on "Expands this
section.", every scope picker is silent exactly where its meaning is least
obvious, and per-slider reset buttons repeat the slider's help instead of
saying what a click restores. None of this needs a visual redesign: a fixed
glossary (proposed below), checkmarks and shortcuts in menus, explanatory
disabled states and a tooltip style sheet would make the existing interface
feel like one tool.

## Findings

### K-01 — Five words for one grading idea: Style, Look, Styling, Recipe, Preset

- **Severity**: major
- **Who it hurts**: newcomer and regular, on every grading task.
- **Evidence**: rail/heading "Styles" (`ax/00-launch.txt`, `lutty.rail.looks`);
  state names `video-looks*`; Unify has adjacent sections "Style" and "Look"
  with a picker labelled "Styling" whose value is "Apply the style's look"
  (`ax/video-unify--expanded-p1.txt`, `lutty.disclosure.unify.style` /
  `unify.look`); Unify "Style" templates are Slideshow, Day Vibe, Cinematic…
  (pacing + grade bundles), unrelated to Styles-tab styles (Rich Contrast,
  Teal & Amber…); "Save as Custom Style…", "Save as Recipe",
  "Source & Recipes", "Manage Recipes" → menu containing only
  "Import Recipe…" (`menus/*--manage-recipes.txt`); "Open Reel Recipe…" /
  "Save Reel Recipe…" (`menus/video-unify--expanded-p1--unify-workflows.txt`);
  "Export Presets", "Photo preset" (`menus/video-batch--expanded-p1--photo-preset.txt`);
  tooltip "Remove all style layers and look adjustments." (Reset Style Layers).
- **Problem**: consistency / recognition over recall. A user who learns "pick a
  Style" on the Styles tab meets a different "Style" (a slideshow template) on
  Unify, then a "Look" section inside the same tab, then must guess whether a
  saved look is a Custom Style, a Recipe or a Reel Recipe, and whether an
  export Preset can hold grading (it cannot be told from the names). Each word
  is defensible locally; together they prevent a stable mental model.
- **Recommendation**: fix one word per concept and rename only display strings
  (keep `lutty.*` identifiers and CLI command names stable). Styles-tab item =
  **Style**; Unify template section "Style" → **Template**; Unify "Look"
  section → **Grading**, picker "Styling" → **Grading** with values
  "Use the template's grading" / "Keep each file's edits"; saved source/input
  bundles keep **Recipe** but "Save as Custom Style…" (adjustments) stays the
  only way adjustments are saved, and "Reel Recipe" → **Reel Settings** so it
  stops colliding with source Recipes. Reserve **Preset** for export/output
  only. See Glossary.
- **Effort**: M. Risk: tutorials, Help text and CLI help strings must be
  swept in the same change; recorded Automation names must not change.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md` (its principle 7 is
  "one word per concept"); the specific renames above are not itemised there.

### K-02 — Five "autos" the user cannot tell apart: Enhance, Auto, Source Auto, My Auto, Input

- **Severity**: critical
- **Who it hurts**: newcomer and regular, on the most common task (fix my
  picture).
- **Evidence**: transport "Enhance" — "Runs automatic corrections on this file
  in one step. Choose them in Settings › Editing › Enhance." (`ax/00-launch.txt`);
  Styles "Auto" — "Set exposure, color temperature, brilliance and tone…
  using the Subtle method." plus "Auto Options" menu with "All Supported
  Controls", "Tone (Exposure, Contrast, Highlights, Shadows, Black Point,
  Brilliance)", "Temperature (Warmth & Tint)", "Method / Balanced / Subtle /
  Levels" (`menus/*--auto-options.txt`); "Source Auto" — "Normalize the
  source's exposure and white balance before Adjustments. Adjustments Auto
  sets editable slider values instead."; "Make This My Auto" — "Save how you
  adjusted Picture after Auto…" (capitalised "Picture" reads as the Picture
  tab, though the button lives under Source & Recipes); "Input" menu
  (Display / HLG / PQ / S-Log3…) with no tooltip; per-slider "Auto Contrast",
  "Auto Warmth"… in slider menus. A third automatic path, "Clean Up"
  (AI prompt edit), sits beside Enhance in the transport.
- **Problem**: mapping and error prevention. Five controls promise
  automatic fixing with different scopes, different editability and different
  undo behaviour, distinguished only by tooltip prose. The one tooltip that
  does contrast two of them (Source Auto vs Adjustments Auto) proves users are
  expected to hold the distinction in memory; "color temperature" in the Auto
  tooltip vs sliders named Warmth/Tint vs menu item "Temperature (Warmth &
  Tint)" gives one control pair three names. A newcomer cannot predict what
  Enhance will change, whether Auto already ran via Source Auto, or why
  sliders moved.
- **Recommendation**: keep the mechanisms, differentiate the names by scope:
  Enhance (whole-file bundle, transport) stays; Styles "Auto" →
  **Auto Adjust**; "Source Auto" → **Normalise Source** (values Folder
  Default / Exposure & White Balance / Colour Only / Tone Only / Off, so the
  value states the effect); "My Auto" → **My Auto Adjust** everywhere
  (button, menu "Update to Current My Auto", Settings); "Input" picker label
  → **Input Profile**. In the Auto Options menu, replace "All Supported
  Controls" with "Everything Auto Adjust Can Set" and "Temperature (Warmth &
  Tint)" with "Warmth & Tint". Add one cross-reference sentence to each of the
  three main tooltips in the existing Source Auto pattern ("Enhance also…;
  Auto Adjust only…").
- **Effort**: M. Risk: low if display-only; Settings › Editing section names
  and Help tutorials need the same sweep; undo/CLI unchanged.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md` (naming), with
  feature context in `Plans/90-one-press-enhance-LATER.md` and
  `Plans/92-personal-auto-LATER.md`; the disambiguation itself is not planned.

### K-03 — "Which files will this touch?" has six vocabularies, and Clear Selection has three meanings

- **Severity**: critical
- **Who it hurts**: regular and expert most (Batch, Export, Apply), newcomer
  in the media selector; risk is acting on the wrong set.
- **Evidence**: scope menu "Current Media / Selected Media / Filtered Media /
  Picked Media" (`menus/*--media-scope.txt`) on a picker labelled
  "Media scope" with no tooltip; Apply tooltip says "the selected files, the
  files shown or the whole folder" while its menu says "Selected Media /
  Filtered Media / Entire Folder" (`menus/*--apply-to-other-media.txt`);
  commands "Select Shown" ("Add every file shown to the selection."),
  "Select Picks", "Select All" ("…including files hidden by filters");
  "Match All Selected to Active" vs thumbnail menu "Match Current Item to
  This" — Active, Current and Item name the same referent that elsewhere is
  "current file", "current clip", "this file", "this item", "this picture";
  "Clear Selection" means deselect files (Media), deselect including
  filter-hidden files (tooltip variant), and "Remove every photo and video
  from the video" (Unify); filter value reads "Showing all media" while the
  scope word is "Filtered".
- **Problem**: consistency and error prevention at the point of commitment.
  Shown vs Filtered are the same set under two names; Selected vs Picked are
  different sets with similar names; Current vs Selected differ (preview vs
  ticks) but "Current Media" sounds like a set. Users must re-derive the
  target set from prose on every Batch/Export, and a misread applies edits or
  exports at folder scale. Reusing "Clear Selection" for "empty the reel" in
  Unify actively misleads.
- **Recommendation**: adopt four scope words everywhere (menus, tooltips,
  status text, CLI help): **Current file**, **Selected files**, **Files
  shown by the filter** (short form "Shown files" in menus), **Picked
  files**; plus **Whole folder** where offered. Retire "…Media" as a count
  noun in scope menus, "Filtered Media", "Entire Folder", "Active" and
  "Current Item"; rename Unify's command to **Remove All from Reel**. Show a
  live count in each scope menu item ("Selected files (3)"), reusing the
  existing "Apply to 3" pattern. Give the Media scope picker the Filter
  Media tooltip pattern (what the set is, what does not change).
- **Effort**: M. Risk: medium — Batch/Export scope is recorded by Automation
  and exposed in the CLI; change labels only, keep scope enum values, and add
  counts as display text. Undo copy ("One Undo restores them") is already good
  and should be kept.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md` (naming) and
  `Plans/55-selection-batch-and-workflows.md` (selection model); a single
  scope vocabulary is not itemised.

### K-04 — Time is sliced into Sections, Shots, Segments, Clips, Moments and Suggestions

- **Severity**: major
- **Who it hurts**: newcomer learning to trim; regular moving between Media,
  timeline and Unify.
- **Evidence**: timeline objects are "Section 0.00–8.01 s" (tooltip repeats
  the label verbatim) while inspector collapsibles are also "sections"
  ("Closes every section on Media."); after shot detection the same objects
  become "Shot 1, Section 0.00–2.00 s"; the speed control is "Segment Speed"
  but its tooltip acts on "this section", its slider is "Speed, Segment
  speed" and its menu header is "Speed (Section at Playhead)"; Unify "Clips /
  Clip trim / Clip audio / Longest clip" mean whole source files, while
  transport tooltips call the current video "the current clip"; Moments are
  "suggestions" only in "Clear Suggestions", "kept moments" in
  "Keep Only Moments" and "moment ranges" in the Moments tooltip; still-frame
  actions are "Grab Frame" (button), "Save Frame… / Copy Frame" (its menu and
  shortcuts) and "Freeze Frame" (a different, timeline feature).
- **Problem**: one word per concept in both directions. "Section" names two
  unrelated things in the same window, "Segment" appears only inside the speed
  feature's name, and "Clip" means a whole file in Unify but the playing video
  in the transport. Grab/Save/Freeze Frame are three near-identical names for
  export-a-still vs hold-a-frame.
- **Recommendation**: timeline unit = **Section** everywhere ("Detect Shots"
  → "Split into Sections at Cuts" in menus, keeping the shortcut name stable
  internally if needed; "Shot 1, Section…" → "Section 1 · 0.00–2.00 s");
  rename the feature "Segment Speed" → **Section Speed** (button, popover,
  menu, shortcuts list display name); inspector word stays "section" only in
  "Collapse All Sections" tooltips — change those to "Closes every group on
  Media." or drop them (see K-11) so Section belongs to the timeline. In
  Unify, rename filed under Glossary: "Clips" → **Files**, "Clip trim" →
  **Trim each file**, "Clip audio" → **File audio**, "Longest clip" →
  **Longest file**. Rename transport button "Grab Frame" → **Save Frame**
  to match its menu, and "Clear Suggestions" → **Clear Suggested Moments**.
- **Effort**: M. Risk: "Detect Shots" and "Segment Speed" are ShortcutAction
  and likely CLI names; keep IDs, change display titles, and keep old titles
  as command-palette synonyms (plan 93 already supports synonyms).
- **Already planned?**: `Plans/62-visual-nle-timeline-NEXT.md` and
  `Plans/97-ui-polish-pass-NEXT.md`; no glossary decision recorded.

### K-05 — No in-app menu shows its shortcut or its current value

- **Severity**: major
- **Who it hurts**: newcomer (cannot learn), regular/expert (cannot speed up),
  on every menu.
- **Evidence**: of 558 menu files, only `menus/main-menu-bar.txt` contains
  `⌘` or `[✓]`; the 90 other unique menu contents show neither. Examples:
  thumbnail menus omit `P`/`X`/`⇧⌘C` for Pick/Reject/Copy Edits; Moments and
  Timeline Sections menus omit `M`/`⇧M`/`⌫`; every value picker (Sort,
  Safe-Zone Guide, Media scope, Canvas…) opens with no item marked current,
  although the closed picker does show its value (`v=` in `ax/`, e.g.
  Styling `v=Apply the style's look`). The View menu in the menu bar does
  mark "Strip [✓]", "Off [✓]", "Single [✓]", proving the convention exists.
- **Problem**: visibility of system status and recognition over recall.
  macOS menus are the standard place users learn shortcuts and confirm state;
  Lutty's custom menus teach neither, so its large shortcut system (K-10) is
  undiscoverable and every picker forces the user to remember the value they
  saw before clicking. This single gap does more damage to learnability than
  any individual label.
- **Recommendation**: render the existing `ShortcutAction` binding at the
  right edge of every command item that has one (the data already exists —
  Settings lists "Current binding: …" for 151 commands), and mark the current
  value with `✓` in every single-choice menu, including Record part menus and
  export preset lists. Where a command's binding is context-scoped, show it
  only in menus where it fires. No layout change beyond the standard menu
  trailing column.
- **Effort**: M (one menu-item component change). Risk: low; must read the
  effective (user-remapped) binding, and refresh when profiles change.
- **Already planned?**: no. `Plans/93-command-palette-NEXT.md` shows
  shortcuts in palette rows, which helps search but does not fix menus.

### K-06 — Disabled menu items never say why; several menus are effectively empty

- **Severity**: major
- **Who it hurts**: newcomer, constantly in the empty state (exactly what the
  tour captures); regular whenever selection/clipboard/history is empty.
- **Evidence**: 187 of 558 menu files contain `[disabled]`. Most frequent
  across states: "Unmarked [disabled]", "Paste Edits [disabled]",
  "Paste Edits Special… [disabled]", "Same as Previous [disabled]" (40 files
  each); every Styles slider menu shows "Reset … [disabled]" in the untouched
  state, and five sliders (Definition, Saturation, Noise Reduction,
  Sharpness, Vignette) have a one-item menu whose only item is disabled;
  "Move Adjustments to Brush… [disabled]" appears in both Add and
  Adjustments ⋯; RGB slider menus list "Reset All RGB [disabled]" **twice**
  (`menus/*--blue-all-blue-all.txt` and siblings) — a plain duplication bug;
  separator defects in 4 unique menus (leading, trailing and double `----`
  in `*--auto-options.txt`, `*--auto-frame-options.txt`,
  `*--photo-preset.txt`, and inside View ▸ Safe-Zone Guides in the menu bar).
  By contrast, visible buttons sometimes explain themselves well:
  "Make Reel from Selection" tooltip "Select files first.", Undo "No edits to
  undo." — but menus have no equivalent.
- **Problem**: error prevention and feedback. A disabled item without a
  reason reads as "broken" to a newcomer; a menu whose only action is
  disabled teaches users that right-clicking is pointless. The duplicated
  "Reset All RGB" and stray separators signal unreviewed menu construction
  (likely empty groups rendered unconditionally).
- **Recommendation**: (1) Fix the duplicate "Reset All RGB" line and suppress
  empty groups/separators at menu construction. (2) Adopt a rule: an item
  that is commonly disabled carries its reason in the parent control's
  tooltip and, where the menu framework allows, as a non-selectable reason
  line ("Paste Edits — copy edits first") instead of a bare disabled row;
  at minimum extend the existing "Select files first." pattern to the
  buttons that own these menus (thumbnail owner, Moments button, adjustment
  ⋯). (3) For single-item disabled menus, don't present a menu: keep the
  visible ↺ button (already present) as the only reset affordance until the
  slider leaves neutral, then enable both.
- **Effort**: S for (1), M for (2)–(3). Risk: reason strings must stay in
  sync with enablement logic; no CLI/undo impact.
- **Already planned?**: no.

### K-07 — The same right-click gives three thumbnail menus; two "everything" menus duplicate their toolbars with drift

- **Severity**: major
- **Who it hurts**: newcomer and regular; muscle memory never forms.
- **Evidence**: thumbnail/filmstrip right-click has three distinct contents:
  Browse (`menus/video-media--expanded-p2--lavender-rec-709.txt`: Select /
  marks / Quick Look / Open in Composite / copy-paste edits), Cull (adds
  "Pick Best in Group / Reject Others in Group"), and tray states
  (`menus/tray-menus--lavender-rec-709.txt`, `tray-three-selected--*.txt`:
  adds "Make Reel from Selection", "Show in Preview", "Use as Match
  Reference", "Match Current Item to This", "Match All Selected to This",
  reordered). "Open in Composite" is present for videos, absent (not
  disabled) for the RAW still. In Media Browse there is no visible
  Paste Edits control in `ax/` — Paste Edits, Paste Edits Special… and Same
  as Previous exist only in this menu and as shortcuts. The 44-line
  "Timeline Sections" menu (`menus/tray-menus--timeline-sections.txt`)
  re-lists the whole Moments menu verbatim, plus Grab Frame's "Set as Reel
  Cover", plus toolbar actions (Segment Speed, Freeze, zoom, snapping) and
  menu-only extras (speed values, ramps, Detect Shots, Reset All Cuts).
  The 104-line Record part menu (`menus/video-record--menu.txt`) mirrors
  inspector pickers with different words: inspector Shape "Rounded /
  Ellipse / Pill" vs menu "Rounded (Small 4%)… / Oval / Ellipse / Capsule /
  Pill"; objects are "parts" here ("Hide Part", "Reset Part to Template")
  but the row buttons' tooltip says "Hide Layer". The good pattern already
  exists: Text layer menus state "The same actions appear when you
  right-click this layer or its text in the preview."
- **Problem**: consistency and Hick's law. Mode-dependent menus punish
  recognition: an item's presence and position depend on invisible mode, and
  whole-menu duplication (Moments inside Timeline Sections) makes both menus
  longer and their ownership unclear. Mirror-with-drift (Record) forces
  relearning the same choices under new names.
- **Recommendation**: one canonical thumbnail menu with stable order —
  Preview (Show in Preview / Quick Look Original / Open in Composite),
  Mark (Pick / Reject / Unmarked; group actions in Cull), Edits (Copy /
  Paste / Paste Special… / Same as Previous / Match…), Reel (Make Reel from
  Selection) — disabling rather than removing inapplicable items, with K-06
  reasons. Add visible Copy/Paste Edits buttons to Media's Selection group
  so the menu mirrors chrome instead of hiding commands. Split "Timeline
  Sections": keep section commands (speed, freeze, reset cuts) and replace
  the embedded Moments block with one "Moments ▸" submenu pointing to the
  same items; remove "Set as Reel Cover" (it belongs to Grab Frame).
  Generate Record part-menu shape/border/backdrop items from the same option
  lists (and labels) as the inspector pickers; keep percentages only in the
  menu if space requires, but with identical leading words.
- **Effort**: M–L. Risk: menu order changes are muscle-memory breaking once,
  then stable; all commands keep IDs for Automation/CLI.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md` (consistency with
  macOS context-menu conventions is its principle 8); `Plans/62-visual-nle-timeline-NEXT.md`
  for the timeline menu. No canonical-menu decision recorded.

### K-08 — Inside pickers: unexplained sort keys, a filter that contradicts its tooltip, and look-alike duplicates

- **Severity**: major
- **Who it hurts**: newcomer organising media; regular choosing styles/presets.
- **Evidence**: Sort menu "Name / Modified / Captured / Duration / Size /
  Interest / Moments" with no tooltip on the Sort picker and no explanation
  of "Interest" anywhere in `ax/`; Group "None / Day / Event / Place /
  Camera / Orientation"; Flag filter options "Any / Too Short / Duplicate /
  Accidental" vs its tooltip "Filter to sub-second clips, version
  duplicates, or blurry/utility shots." ("Accidental" ≠ blurry/utility in
  plain reading); Add-layer "Brush In a Style" submenu lists 21 styles
  ending "… Bleach Bypass / Cool / Warm" where Cool and Warm already appeared
  — the Style Library distinguishes them as "Warm (Built-in)" vs
  "Warm (Warm.cube)" but this menu does not; photo-preset menu uses group
  titles ("Social & Messaging", "Print (300 DPI)", "Masters & HDR") as
  plain items between double separators; "Apply to Other Media" mixes three
  destinations with a fourth toggle item "Include Video Input Settings";
  Record Layout picker numbers items "1. Presenter … 9. Title Card"
  (the numbers are also their `1`–`9` shortcuts and cue keys, unstated).
- **Problem**: mapping and recognition. Users sort by an undefined "Interest",
  filter by a word ("Accidental") whose meaning only the tooltip's different
  wording hints at, and cannot distinguish two identically named styles that
  will paint different results. A toggle inside a destination menu violates
  the menu's own contract (pick one → action runs): does choosing "Filtered
  Media" also need the fourth item set first?
- **Recommendation**: rename Sort items to full phrases with direction where
  ambiguous ("Capture Date", "File Size", "Cull Score" for Interest — or
  keep "Interest" only if Cull renames its score to match — pick one, see
  Glossary) and give Sort/Group pickers one-line tooltips. Align Flag:
  either options "Sub-second / Duplicate / Blurry or Utility" or tooltip
  uses "accidental shots" — one wording, both places. Append source suffixes
  in Brush-In ("Warm · Built-in", "Warm · Warm.cube") reusing library
  labels. Render preset group titles as disabled headers. Move "Include
  Video Input Settings" out of the destination menu into a checkbox beside
  the Apply button (or a clearly separated checkable item with `✓` state).
  Keep layout numbers but add the tooltip "Press 1–9 in Composite; ⌃⌥ cues
  while recording." to the Layout picker.
- **Effort**: S–M. Risk: sort/flag renames must keep persisted filter values
  mapped; display-only otherwise.
- **Already planned?**: `Plans/59-photo-and-video-export-presets-NEXT.md`
  (preset lists) and `Plans/97-ui-polish-pass-NEXT.md`; specifics not itemised.

### K-09 — The macOS menu bar duplicates Undo, hides Settings in "Lutty Tools", and (as captured) disables all of File

- **Severity**: major
- **Who it hurts**: every Mac user who starts from the menu bar; newcomer
  looking for Open/Settings/Help.
- **Evidence**: `menus/main-menu-bar.txt`. File: "Open Folder… [disabled] /
  Add Media Files… [disabled] / Import Styles… [disabled]" in the captured
  state, while equivalent inspector buttons exist. Edit: "Undo / Redo" plus
  separate "Undo Edit [disabled] / Redo Edit [disabled]" plus "Edit History"
  — two undo vocabularies with no stated difference (Unify's Undo tooltip
  reveals there really are separate stacks: "Grade edits are undone on their
  own tabs."). "Lutty Tools" (non-standard title) mixes "Empty Preview
  Cache / Empty Analysis Cache / Model Licences… / Copy Debug Info
  [disabled]" with "Quick Export [disabled] / AI Generation / Workflows /
  Record Workflow [disabled] / Settings…" — navigation, export and debug in
  one menu, and Settings… away from the standard Lutty-menu position
  (`⌘,` exists as "Go to Settings" but the menu item shows no shortcut).
  View mixes state language: "Hide Media Selector" (one-way verb) alongside
  the "Media Selector ▸ Hidden/Strip/Rows/Grid" submenu, "Hide Inspector",
  "Hide Timeline Lanes", then two globals "Reset Layout / Reset UI" whose
  difference the menu does not state. Help contains a single item, "Lutty
  Tutorials" (no shortcut reference). As recorded, Redo, Hide Others and
  Close All show the same `⌘z`/`⌘h`/`⌘w` as their neighbours and the Emoji
  line is truncated — this looks like `⇧`/`⌥` glyphs dropped by capture, so
  verify in the running app before treating those three as bugs; the
  structural items above are not glyph artefacts.
- **Problem**: consistency with platform conventions (Apple HIG: app menu
  holds Settings; Edit holds one Undo/Redo pair that names its action).
  Users cannot tell which Undo applies, where Settings lives, or why File is
  dead. "Reset Layout" vs "Reset UI" is exactly the kind of near-synonym
  pair that makes people avoid both.
- **Recommendation**: move "Settings… ⌘," into the Lutty menu; rename
  "Lutty Tools" contents into their homes — caches/licences/debug to
  Settings (they already have sections), navigation items out (rail + `⌘K`
  cover them), leaving at most a standard Tools menu for Quick Export and
  Workflows if needed. Collapse Edit to one Undo/Redo pair whose titles
  name the action and stack ("Undo Style Change", "Undo Reel Change") and
  keep "Edit History…" as the overview; delete "Undo Edit/Redo Edit".
  In View, make toggles stateful labels ("Show Inspector" when hidden) or
  checkmarked items, remove the redundant "Hide Media Selector" (the
  submenu's Hidden covers it), and keep one of Reset Layout/Reset UI in the
  menu with the survivor renamed to state its scope ("Reset Window Layout").
  Add "Keyboard Shortcuts…" to Help (opens Settings › Shortcuts). Re-capture
  the menu bar in a plain state to confirm File enablement (see Captures
  wanted); if File really disables with a folder open, treat as critical.
- **Effort**: M. Risk: menu restructure must keep command IDs for the
  palette/CLI; naming undo actions needs undo-manager labels per stack.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md` (macOS menu/shortcut
  conventions) and `Plans/94-macos-platform-apis-NEXT.md`; no menu-bar
  inventory recorded.

### K-10 — 151 shortcuts: 39 unassigned, 8 keys silently shared, and tab numbers that fight the rail

- **Severity**: major
- **Who it hurts**: regular/expert building speed; newcomer who never
  discovers there is anything to learn.
- **Evidence**: Settings › Shortcuts tooltips (`ax/video-settings--expanded-p1.txt`)
  list 151 commands: 112 assigned, 39 "Unassigned", including Reset Edits,
  Save Frame, Copy Frame, Segment Speed (open), Reset Cuts, Reset Geometry,
  Add Text/Title/Watermark, Clear Selection, Select Shown, Show History.
  Shared keys with no scope stated: `F` = Toggle Eye Loupe and Pick Focus
  Point; `B` = Split at Playhead and Composite Cut Scene; `1`/`2` = Zoom to
  Fit/Actual Size and Composite Layout 1/2; `[`/`]` = Decrease/Increase
  Playback Speed and Retouch Size (brush tooltips say "Press [ or ] to
  resize" without scoping); `↩` = Open in Picture and Apply Crop;
  `⌫/⌦` serves Delete Section, Dismiss Moment and Delete Overlay.
  Tab keys: `⌘1` Media, `⌘2` Styles, `⌘3` Picture, `⌘4` Text, then Audio —
  fourth on the rail — is `⌘0`; Export `⌘5` precedes Batch `⌘6` although
  the rail order is Batch then Export; `⌘7` goes to AI Generation (a
  Media sub-view, not a rail tab); Workflows gets both `⌘8` and `⌘9`
  ("Go to Workflows (Alternate)"); Record (`⇧⌘R`), Unify (`⇧⌘U`) and Help
  (none) sit outside the number scheme. Single-letter commands (`E` Enhance,
  `P`/`X`/`U` marks, `C` crop, `H` retouch…) are mentioned in only a handful
  of tooltips; menus show none (K-05). Each Settings row's
  "Shortcut options for X" button tooltip merely repeats "X".
- **Problem**: learnability and mode errors. Most sharing is presumably
  contextual (timeline vs Composite vs brush focus), but nothing tells the
  user the scope, so `[` during playback-plus-retouch is a guess; `F`'s two
  owners both live around Picture inspection and read as a true collision.
  Number keys that contradict rail order cannot be learned by position, and
  spending two of nine numbers on one destination (Workflows) while Audio
  is exiled to `⌘0` wastes the scheme. Unassigned high-value commands
  (Reset Edits beside Reset UI; Save Frame beside its menu) leave visible
  buttons mouse-only.
- **Recommendation**: (1) In Settings, group the 151 commands by stated scope
  ("Everywhere / Timeline / Brush & Retouch / Composite / Crop Editing")
  and flag same-key rows across scopes as intentional ("also: … in
  Timeline"); resolve the `F` pair (e.g. Eye Loupe stays `F`, Pick Focus
  Point becomes `⇧F`-free alternative such as `⌥F` — Freeze Frame holds
  `⇧F`). (2) Realign numbers to rail order in one labelled migration:
  `⌘1` Media, `⌘2` Styles, `⌘3` Picture, `⌘4` Audio, `⌘5` Text, `⌘6`
  Record, `⌘7` Unify, `⌘8` Batch, `⌘9` Export; `⌘,` Settings unchanged;
  AI Generation and Workflows keep `⇧⌘` letters as sub-views. Preserve
  user-remapped profiles untouched; factory-reset labels must name the new
  scheme version. (3) Assign defaults to the visible-button commands:
  Reset Edits, Save Frame, Show History, Select Shown at minimum, choosing
  keys that do not collide in their scope. (4) Replace "Shortcut options
  for X" tooltips ("X") with the same "Current binding: …" sentence the
  Record buttons already use.
- **Effort**: M. Risk: changing defaults affects existing users and
  tutorials; ship with release-note table and keep old keys working for
  one release where free. CLI action names unchanged.
- **Already planned?**: `Plans/96-settings-and-configuration-pass-NEXT.md`
  (Settings), `Plans/93-command-palette-NEXT.md` (note: its "`⌘K` is
  unbound today" is stale — capture shows Command Palette bound to `⌘K`).

### K-11 — Tooltips: section headers describe the chrome, and scope pickers say nothing

- **Severity**: major
- **Who it hurts**: newcomer, on first contact with every tab.
- **Evidence**: across the deduplicated set, 204 control+tooltip pairs are
  section headers reading "Expands this section." / "Collapses this
  section." (e.g. Library, Stereo Track, Look, Titles and Captions), while
  the header itself (title + chevron + `v=Expanded`) already shows that.
  Every value picker whose choice changes *scope or output* has `h=` empty:
  Media scope, Framing (Export), Fill, Set, DPI, Carousel split, Canvas,
  Codec, Frame rate, Clips/Clip trim, Styling, Collection, Input, Sort,
  Group, Mark, Orientation — whereas comparable pickers that got prose are
  models of clarity (RAW Rendering, Source Auto, Blend Mode, Length:
  "Each band includes its lower edge…"). Slider coverage falls off a cliff
  by tab: Styles/Picture sliders each carry a one-sentence explanation,
  while Audio EQ (Bass…Gain, Denoise), Unify (Photo duration, Longest clip,
  Transition length, Style Strength), Record (Opacity, Solid border),
  Section Speed and layer Texture (Glow, Halation, Film Grain, Layer
  Strength) have none; three icon buttons are also silent where neighbours
  speak (Mute Audio, Timeline Sections, Fit Preview — all `h=` empty in
  `ax/00-launch.txt`). Each picker is also exposed as two AXMenuButtons
  (label + 6×9 chevron), doubling entries without adding information.
- **Problem**: progressive disclosure inverted. Hover help is spent where
  the control is already self-evident (a disclosure header) and withheld
  where the consequence is invisible (will Framing crop my export? does
  Media scope include filter-hidden files? what is Halation?). Because
  tooltips are, per the brief, "often the only explanation a control has",
  these gaps are documentation gaps.
- **Recommendation**: reallocate, don't just add. (1) Replace section-header
  tooltips with a one-line contents summary in rail style ("Stereo Track —
  mute, channels and the waveform."), or remove them; keep the state in the
  accessibility value. (2) Require a tooltip for every picker/slider using
  the existing house pattern — what it changes + scope + reversibility
  (copy the Filter Media / Remove Audio Track shape). Prioritise in order:
  Media scope, Framing, Fill, Styling, Input Profile, Sort, then the silent
  sliders and the three silent icon buttons (Mute Audio must also say
  preview-only vs export, as Remove Audio Track already does). (3) Add a
  lint-style capture check: fail the UI tour if an interactive control
  ships with empty `h=` outside an allowlist (style swatches, font names).
- **Effort**: M (writing, not engineering). Risk: tooltip text is also
  VoiceOver help — keep sentences speakable; no behaviour change.
- **Already planned?**: `Plans/98-help-and-tutorials-pass-NEXT.md` (learn as
  you go) and `Plans/97-ui-polish-pass-NEXT.md`; no tooltip-coverage rule
  recorded.

### K-12 — Tooltip voice: two genres, two Englishes, drifting capitals

- **Severity**: minor
- **Who it hurts**: everyone, as low-grade distrust; VoiceOver users most.
- **Evidence**: 894 distinct tooltips, median 9 words (mean 52 chars), but
  bimodal: 97 deduplicated controls have 1–2-word tooltips ("Reset
  Playhead", font names, "Bottom center") while thumbnails (162–201 chars,
  filename + click instructions + dimensions), export presets (spec
  strings) and AI model entries (180–238 chars of vendor copy ending
  "...", e.g. Seedream/GPT Image entries in
  `ax/photo-media-ai-generate-media--expanded-p1.txt`) run long; 643 end
  with a full stop, 251 without. Spelling mixes: "color/colors" (11
  tooltips) vs "colour" (9), "centre/centred" vs "Bottom center",
  "Stabilisation" (command name) vs "Stabilize depth…" (tooltip verb),
  "licences", menu "Centre Horizontally". Label case drifts within single
  panels: "Media scope" beside "Safe-Zone Guide", "Noise Reduction"
  (Styles) vs "Noise reduction" (Unify), "End Card" vs "End card",
  "Segment Speed" vs "Segment speed", "Reset Solid border"; the visible
  button reads "Match to..." (three full stops, inspector crop) while
  menus use "…". Imperative ("Show only the current file."), third-person
  ("Closes every section…", "Runs automatic corrections…") and noun-phrase
  tooltips alternate without a pattern tied to control type.
- **Problem**: consistency. Individually trivial, collectively they make
  careful users re-read and make the app feel assembled from parts; the
  truncated AI blurbs are the worst offenders because they occupy the help
  channel with marketing text that answers no task question (cost, speed,
  privacy, when to choose it).
- **Recommendation**: publish a one-page tooltip style sheet and sweep:
  sentence case for picker/slider labels (keep Title Case for buttons,
  sections and proper names — then fix the five case-variant pairs to one
  side); pick en-GB (the majority for distinctive words: colour, centre,
  stabilisation, licences) and convert the US outliers; tooltips are full
  sentences ending with a full stop, verb-first for actions ("Show…"),
  state-first for values; `…` only, never "...". Cap help tooltips at two
  sentences; move AI model descriptions to a details line showing
  provider · relative cost/speed · best for, with full text behind an info
  affordance instead of truncation. Keep thumbnail tooltips but lead with
  the state the user needs (mark/score) before file metadata.
- **Effort**: S–M. Risk: none behavioural; en-GB choice should match
  README/CLI docs in the same sweep.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md` (its "small theme
  not used everywhere" finding is the visual twin of this textual one).

### K-13 — Reset is everywhere (119 controls) but rarely says what it restores

- **Severity**: major
- **Who it hurts**: newcomer afraid to experiment; regular trying to get
  back to neutral.
- **Evidence**: 119 distinct Reset/Clear/Restore controls. Four verbs do
  overlapping work: Reset (sliders, Edits, UI), Clear (Mask, Match, Notes,
  Selection — see K-03), Restore (only inside tooltips: "Restore factory
  shortcuts…", "Restore the original edit settings."), Remove (Clear Match's
  tooltip starts "Remove the…"). Per-slider reset is a visible 17×19 ↺
  (inspector crop confirmed) but in Styles its tooltip is the *slider's*
  help ("Reset Contrast" → "Change the separation between dark and light
  tones.") with no mention of resetting, the target value or undo; in
  Audio/Unify the same button's tooltip is verbatim ("Reset Bass"). Group
  resets are better ("Reset Light" lists its six sliders; "Reset
  Equalizer" → "to 0 dB") but inconsistent doublets exist: "Reset All"
  ("Reset Red, Green and Blue for All.") beside "Reset All RGB" with two
  different tooltips in different states ("Reset Shadows, Midtones and
  Highlights RGB balances." vs "Reset all tonal RGB ranges back to
  neutral."), and "Reset Detail" covers 3 sliders in one place, 4
  (adding Vignette) in another. "Reset Layout" means window layout in View
  but "Return to the default Presenter layout" in Record. The exemplar is
  Reset UI (218 chars: what returns, what stays) and Reset Edits ("Undo can
  restore your edits.") — most resets say neither.
- **Problem**: error prevention / freedom to explore. Reset is the safety
  net that makes a deep editor feel safe; if its target ("neutral? zero?
  template? factory?") and reversibility are unstated, users either avoid
  it or fear it. The mirrored menu entries are disabled at neutral (good),
  but the visible ↺ gives no equivalent state language in text.
- **Recommendation**: one reset grammar: button `↺`, tooltip "Reset
  <thing> to <target>." (+ "Undo restores it." where the reset is an edit),
  group resets list members as Reset Light does. Reserve **Reset** for
  values returning to a default, **Clear** for emptying content (mask
  strokes, notes, search), **Remove** for deleting objects — then rename
  "Clear Match" → "Remove Match", "Reset Background and Content" (tooltip
  "Clear background…") → "Clear Background and Content". Disambiguate the
  pairs: "Reset All" → "Reset All Ranges (R·G·B)" wording per Glossary, one
  tooltip; make Reset Detail's membership identical everywhere; Record's
  "Reset Layout" → "Reset to Presenter Template". Keep menu Reset disabled
  at neutral (K-06) and dim ↺ identically.
- **Effort**: M. Risk: tooltip-only for most; two renames touch Help/CLI
  display names. Every reset must remain a single undoable, recorded action
  — no change proposed there.
- **Already planned?**: `Plans/57-sections-reset-and-layout-fixes-NEXT.md`
  shipped Reset UI/sections; a cross-app reset grammar is not recorded.
  `Plans/97-ui-polish-pass-NEXT.md` principle 5 ("Nothing is lost") applies.

### K-14 — One label, several controls: Moments, Beat Sync, Noise Reduction, Framing/Fill/Fit, Part/Layer, Composite/Reel

- **Severity**: major
- **Who it hurts**: regular moving across tabs; anyone using search, the
  palette or VoiceOver rotor, where labels collide exactly.
- **Evidence**: "Moments" is a transport menu (find/play/keep), a Media
  filter ("Has Moments / Not Analysed"), a Sort key and an inspector
  section — same label, four behaviours. In Unify's Style section, "Beat
  Sync" is both a template button and a checkbox ("Works with any style."),
  and "Before / After" (template) sits above "Before / After wipe"
  (checkbox). "Noise Reduction" is an image slider in Styles ("Smooth grain
  and color noise.") and, as "Noise reduction", an audio slider in Unify
  next to "Even out loudness". "Clean Up" (AI prompt edit, transport) vs
  Audio "Cleanup" section / "voice cleanup" (rail tooltip) vs "Reset Audio
  Cleanup". "Framing" has four option sets (Export: Keep Crop/Crop to
  Preset; Record: Fill Slot/Fit Whole Source; Unify: Blurred backdrop/Fill
  and crop/Black bars; Picture: Crop & Framing); "Fill" is an Export picker
  (Color/Blur/Matte), part of Unify/Record values, and "Fill Mask"/"Fill
  Canvas" actions; "Fit" spans Fit Timeline, Fit Preview, Fit to Target
  Size, Fit under 8 MB, Zoom to Fit. Record objects are "parts" in menus,
  "layers" in their own buttons' tooltips ("Hide Layer"), "Layer Order" in
  the part menu. "Composite" is a Record sub-tab, a thumbnail-menu verb
  ("Open in Composite"), and 11 shortcut names ("Composite Layout 1…");
  Unify's output is a "reel" ("Unify reel", "Reel Recipe", "Make Reel"),
  its cover a "Reel Cover", its section a "Storyboard" (heading), while an
  export set is "Video + Vertical + Poster".
- **Problem**: homonymy — the mirror of K-01. Identical labels break
  search/palette disambiguation, break spoken references ("turn on Beat
  Sync" — which one?), and make tooltips carry the full burden of
  distinction. Framing/Fill/Fit are the worst: near-identical verbs for the
  central "my picture doesn't match the output shape" problem, redefined
  per tab.
- **Recommendation**: qualify every homonym at the label, not the tooltip:
  filter "Moments" → "Has Moments" (matching its values); Unify checkboxes
  → "Beat-sync any template" / "Wipe any template" (or fold them into the
  templates and delete the checkboxes if behaviour allows — owner's call,
  but not both names); Unify audio slider → "Audio noise reduction";
  transport "Clean Up" → "AI Clean Up" (its tooltip already says "Open AI
  Clean Up"); pick one shape verb set for output framing (see Glossary:
  **Fill frame (crop)** / **Fit whole picture** / **Blurred backdrop** /
  **Matte colour**) and use it verbatim in Export, Unify and Record, with
  the picker labelled "When shapes differ" in Export/Unify instead of bare
  "Framing/Fill" pairs; Record objects are **Parts** everywhere ("Hide
  Part", "Part Order"); "Open in Composite" → "Open in Record › Composite";
  choose **Reel** for the Unify output and rename "Storyboard" heading to
  "Reel" (tooltips already say "Unify reel"), keeping "Poster" only for
  exported stills.
- **Effort**: M. Risk: label changes affect palette ranking — keep old
  labels as synonyms (plan 93). No behaviour change.
- **Already planned?**: `Plans/97-ui-polish-pass-NEXT.md`;
  `Plans/70-unify-auto-edit-and-parts.md` / `Plans/71-unify-storyboard-tweaks.md`
  own the Part/Storyboard terms and should record the decision.

### K-15 — State words are improvised: Hide/Show toggles and seven ways to say "nothing/inherit"

- **Severity**: minor
- **Who it hurts**: newcomer reading menus literally; VoiceOver users.
- **Evidence**: toggle conventions vary by control: menu bar "Hide
  Inspector / Hide Timeline Lanes / Hide Media Selector" (verb never
  flips in the capture; state shown only by submenu `✓` where present);
  Magnetic Snapping tooltip states action ("Click to turn off.", `v=On`);
  Expand Preview has two state-specific tooltips (good); Record row buttons
  describe state in the name ("Show", "Unlock") but action in the tooltip
  ("Hide Layer", "Lock Position") on 8–13 pt icon targets. Null/inherit
  values across menus: Any (filters), All (Mark filter), None (Group,
  Captions, Clip trim), Off (Safe-Zone Guide, Carousel), Automatic (audio),
  Folder Default (Source Auto), Preset Default (DPI), "Style default
  (keep)" (Clip audio), "Follow Export Preset" (safe zones) — at least
  four distinct meanings (don't filter / disable feature / inherit from
  folder / inherit from preset-template) wearing interchangeable words;
  "Unmarked" doubles as a filter value and a (disabled) mark action.
- **Problem**: visibility of system status in miniature. A menu that only
  ever says "Hide X" forces the user to know whether X is currently shown;
  "None" for Group vs "Off" for guides vs "Any" for Flag makes the
  do-nothing choice the hardest to recognise consistently.
- **Recommendation**: toggles either flip their label (Hide ↔ Show) or keep
  a noun label with `✓`/state value — pick per surface and apply uniformly
  (menu bar: checkmarked nouns; icon buttons: tooltip "Hide Part (shown)" /
  "Show Part (hidden)" stating both). Standardise nulls: **Any** = don't
  filter; **Off** = feature disabled; **None** = no object chosen
  (Captions, Backdrop); **Preset default** / **Folder default** = inherit
  (always with the source named, as now — keep these two, they are the good
  pattern); retire bare "Automatic" where the basis can be named ("Match
  source"). Rename the mark action "Unmarked" → "Clear Mark" (its shortcut
  is already named Clear Mark, `U`).
- **Effort**: S. Risk: persisted filter values map by ID, not label.
- **Already planned?**: no (within `Plans/97-ui-polish-pass-NEXT.md` scope).

## Glossary

Preferred terms for display strings (rail, headings, buttons, menus,
tooltips, Help, CLI help). Identifiers (`lutty.rail.looks`,
ShortcutAction/CLI names) stay stable; retired words become command-palette
synonyms so search keeps working. British spelling throughout: colour,
centre, stabilisation, licences (noun).

| Concept | Preferred term | Retire / avoid (as captured) |
|---|---|---|
| Named grading (Styles tab) | **Style**; stack = **Style Layers** | Look as noun ("look adjustments"); `looks` in user text |
| Unify prebuilt bundle | **Template** (section) | Style (Unify section) |
| Whether template grades files | **Grading** (section + picker) | Look (section); Styling; "the style's look" |
| Saved input/source bundle | **Recipe** | Reel Recipe for reel options → **Reel Settings** |
| Output specification | **Preset** (Export/Batch only) | Preset for grading or recorder looks |
| Recorded edit sequence | **Workflow** | Automation in user text |
| File-wide one-step fixes | **Enhance** | — (keep; scope in tooltip) |
| Slider auto-set | **Auto Adjust**; per-control **Auto <Control>** | bare Auto (button); "All Supported Controls" |
| Pre-adjustment normalisation | **Normalise Source** | Source Auto; "Auto Color / Auto Tone" as values |
| Learned offsets | **My Auto Adjust** | My Auto |
| Colour-input interpretation | **Input Profile** | Input (bare); Source (alone) |
| Warmth + Tint pair | **Warmth & Tint** | Temperature; color temperature in labels |
| File in preview | **current file** | current clip / item / picture; Active; This |
| Ticked files | **selected files** (+ count) | Selected Media |
| Files passing the filter | **shown files** ("files shown by the filter") | Filtered Media; Shown (bare noun) |
| Pick-marked files | **picked files** | Picked Media |
| Whole-folder target | **whole folder** | Entire Folder |
| User mark values | **Pick / Reject / Unmarked**; action **Clear Mark** | Mark as the picker name → **Mark filter**; "Unmarked" as action |
| Auto quality flag filter | **Issue filter**: Sub-second / Duplicate / Blurry or Utility | Flag; Accidental; Too Short (or align tooltip instead — one wording) |
| Cull numeric rank | **Score** everywhere, incl. Sort | Interest |
| Timeline unit | **Section**; speed feature **Section Speed** | Segment; Shot as unit name (keep "shots" only for detection input) |
| Suggested highlight range | **Moment**; clear = **Clear Suggested Moments** | Suggestion alone; "moment ranges" |
| Still from video | **Save Frame / Copy Frame**; hold = **Freeze Frame** | Grab Frame |
| Unify output | **Reel**; its opening still **Reel Cover** | Storyboard (heading); Poster for video cover |
| Unify inputs | **files** (Files / Trim each file / File audio) | Clips / Clip trim / Clip audio / Longest clip |
| Shape mismatch handling | **Fill frame (crop)** / **Fit whole picture** / **Blurred backdrop** / **Matte colour** | Framing + Fill as two bare picker names with per-tab values |
| Viewer magnification | **Zoom to Fit / Actual Size** | Fit Preview as third synonym (tooltip must distinguish) |
| Record layout object | **Part** (Hide Part, Part Order, Part Style) | Layer for Record objects |
| AI prompt editing | **AI Clean Up** | Clean Up (bare); Cleanup for non-audio |
| Audio clean-up section | **Cleanup** (audio only) | Clean Up for audio |
| Reset verbs | **Reset** = to default; **Clear** = empty content; **Remove** = delete object | Clear Match; Reset for emptying |
| Null / inherit | **Any** (filter) · **Off** (disabled) · **None** (no object) · **Folder/Preset default** (inherit) | bare Automatic; None for Off |
| Inspector groups | **sections** (keep) | "Expands/Collapses this section." as help text |

Two deliberate non-changes: **Preset** and **Recipe** both survive, but for
disjoint domains (output vs source), stated once in Help and in each Save
dialog's title; **Whole Image** survives as the editing-target name but
tooltips should say "the whole picture" in prose and never use "Picture"
(capitalised) to mean anything but the Picture tab (see "Make This My Auto"
in K-02).

## Progressive disclosure map

Language and menus disclose in three levels; today most depth is visible at
once in menus while the explanations hide in tooltips. Rebalance so names
teach before hovers are needed.

- **Level 0 — first launch, no hover**: rail labels + section titles alone
  should answer "where do I grade / crop / export?"; scope pickers show
  value + count ("Selected files (3)"); menus show `✓` for current value
  and the everyday shortcuts (`P`, `X`, `Space`, `⌘K`); disabled items that
  block the first task carry a reason; Enhance / Auto Adjust /
  Normalise Source are distinguishable by name without tooltips.
- **Level 1 — after the first relevant action**: tooltips give scope/undo/
  safety sentences (already the house strength — extend to pickers per
  K-11); context menus mirror visible controls plus one-step extras
  (per-control Auto, Match to This) in stable positions; single-letter and
  scoped shortcuts appear in their menus; My Auto Adjust, Recipes and
  Paste Special… are introduced by name only after the base action exists
  (e.g. My Auto Options enabled-with-reason, not present-but-dead).
- **Level 2 — one deliberate step away**: Settings › Shortcuts remapping
  (with scope groups and collision notes), shortcut profiles, global cue
  keys, cache/debug tools, workflow recording, input-profile and RAW
  internals. Level-2 vocabulary (Composite, cue, profile) must not leak
  unqualified into Level-0 menus — qualify ("Record › Composite") or
  rename per Glossary.

## Quick wins

1. Delete the duplicated "Reset All RGB [disabled]" line in RGB slider
   menus and suppress leading/trailing/double separators (4 menus). (S)
2. Suffix the duplicate Brush-In styles: "Warm · Built-in" /
   "Warm · Warm.cube", "Cool · …" (labels already exist in the library). (S)
3. Align Flag wording: make options match the tooltip (or vice versa). (S)
4. Add `✓` current-value marks to all single-choice menus; the closed
   pickers already track the value. (S–M)
5. Show existing shortcut bindings in menu items (data lives in
   ShortcutAction; Settings already renders it). (M, highest leverage)
6. Write the six missing scope tooltips (Media scope, Framing, Fill,
   Styling→Grading, Input Profile, Mute Audio) using the Filter Media
   sentence shape. (S)
7. Rename Unify sections Style→Template, Look→Grading and picker
   Styling→Grading (display strings only). (S)
8. Rename mark action "Unmarked" → "Clear Mark" to match its `U` shortcut
   name. (S)
9. Move "Settings… ⌘," into the Lutty menu and add Help ▸
   "Keyboard Shortcuts…". (S)
10. Fix the five capitalisation pairs (Media scope, Noise reduction,
    End card, Segment speed, Aspect ratio) and "Match to..." → "Match
    to…". (S)

## Captures wanted

- Menu bar captured in a plain state (folder open, no popover/sheet,
  nothing playing) to confirm whether File ▸ Open Folder…/Add Media
  Files…/Import Styles… enable, and with `⇧`/`⌥` glyphs preserved to
  confirm Redo/Hide Others/Close All shortcuts (K-09).
- One *rendered* screenshot (not text) of each menu kind — value picker,
  thumbnail context menu, slider menu, Record part menu — to confirm
  whether current-value checkmarks/shortcuts are drawn but absent from the
  text dump (K-05). Menus are currently recorded as text only.
- The same thumbnail right-clicked in Browse, Cull and tray/Grid with the
  *same* selection, to separate mode differences from selection differences
  in K-07.
- Styles with every slider off neutral and a style layer selected, so
  slider menus, Adjustment Actions and Add (Move Adjustments to Brush…)
  can be reviewed enabled; likewise Moments found/cuts present for the
  timeline menus, and edits copied for Paste Edits (all disabled in the
  empty tour states).
- Settings › Shortcuts scrolled to show conflict/scope presentation (if
  any exists beyond the per-row "Current binding" tooltip), and the
  command palette (`⌘K`) open, to check how duplicate labels read there.
- A first-run state with no folder open (File menu + empty Media) to judge
  empty-state language, which the bundled-examples tour cannot show.

---

*Method note: menu counts are over the 558 captured files; "unique" means
byte-identical contents merged (91 remain). Tooltip counts dedupe by
(role, description, identifier, tooltip) across all 148 `ax/` files;
SwiftUI exposes each picker as two menu-buttons (label + chevron), so
picker counts appear doubled in raw listings — findings are stated per
control, not per AX node. Shortcut bindings are read from the
"Record a shortcut for X. Current binding: …" tooltips in
`ax/video-settings--expanded-p1.txt` (factory profile).*


