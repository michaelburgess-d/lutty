# Command Palette and Shared Search

> **Status:** Stages 1–2 implemented (workspace key router, window overlay, action/preset/media providers, 2–4 natural synonyms per `ShortcutAction`, 55 shared control and Settings `PaletteDestination` anchors). Extended with the UX overhaul from the v0.10.0 (228) review, approved 6 Dec 2026 — see [UX overhaul (v0.10.0 review, 6 Dec 2026)](#ux-overhaul-v0100-review-6-dec-2026) below, which adds Stage 3 (one shared search index across the palette, Settings search and Help search).

Press `⌘K`, type a few letters, and run any action, open any tab, apply any style or preset, or jump to any setting. The palette makes every feature reachable from one place without knowing which tab it lives in.

The Stage 1 palette uses the existing workspace key router and a window overlay. It searches the action registry and existing media and preset lists. File matching runs off the UI thread after two characters. The headless CLI can inspect rankings and run supported actions through its existing interaction handlers. Stage 2 completes both parts of the palette index: exhaustive 2–4 natural synonyms for every `ShortcutAction` and 55 shared control and Settings `PaletteDestination` anchors across Media (including Moments and per-folder toggles), Styles, Picture, Audio, Text, Export, Batch, AI Generation, Workflows, and Settings with automatic section expansion and highlight.

## Why

Lutty has a growing set of actions, many without a shortcut. `ShortcutAction` names each command and provides its scope and category. The CLI's `ui action` runs supported actions by name.

`⌘K` opens the palette (`.commandPalette` in `Sources/LuttyCore/Shortcuts.swift`, bound in Stage 1; plain `K` stops playback and is unaffected).

## Experience

```
┌──────────────────────────────────────────────────────┐
│ ⌘K  warm                                             │
├──────────────────────────────────────────────────────┤
│ Style      Warm                              apply   │
│ Style      Warm Film                         apply   │
│ Picture    Warmth                            go to   │
│ Action     Make This My Auto                         │
│ Preset     WhatsApp 480p                     export  │
└──────────────────────────────────────────────────────┘
```

*(Display titles follow the [65 UX foundations](65-ux-foundations-UI-NEXT.md) UX-001/UX-002 glossary — e.g. `Remember My Tweaks` replaces `Make This My Auto` while keeping the old phrase as a permanent synonym.)*

- **Open** with `⌘K` from anywhere outside a text field. `Escape` closes it.
- **Type** to filter. Matching is fuzzy on the title and on a few keywords per entry.
- **Return** runs the top result. Arrow keys move. `⌘Return` runs it and keeps the palette open, for applying several things in a row.
- **Each row** shows its kind, title, shortcut if it has one, and what Return will do.
- **Disabled rows stay visible** with the reason: "Split at Playhead — needs a video". This teaches what exists.
- **With nothing typed**, the palette shows recent commands, then the ones used most.

### What it searches

| Kind | Source | Return does |
|---|---|---|
| Actions | Every `ShortcutAction` | Runs it through the same path as its shortcut |
| Tabs | `Page` | Opens the tab |
| Styles | The style catalogue and imported styles | Applies it to the current item |
| Recipes | Saved recipes | Applies it |
| Export presets | Named presets | Exports the current item with it |
| Text presets | Title, caption and watermark presets | Adds the overlay |
| Unify styles | `UnifyStyle.allCases` | Opens Unify with that style |
| Controls | Named sliders and options | Opens the tab and highlights the control |
| Settings | Settings entries *(extended to one entry per `SettingsRegistry` descriptor in [UX-126](#ux-126--one-search-index-for-the-palette-settings-and-help))* | Opens Settings at that entry |
| Media | Files in the current folder, by name | Selects it |
| Recent folders | The library's recent folders | Opens it |

Later plans add their own entries without changes to the palette: Find Moments, Enhance, Copy Edits, Composite layouts *(and tutorials, help topics and What's New entries in [UX-126](#ux-126--one-search-index-for-the-palette-settings-and-help))*.

### Jumping to a control

"Warmth" opens Style Controls in Styles and briefly highlights the Warmth slider. Stage 2 covers 55 control and Settings destinations across all 14 Style Controls, Style Layers, Tonal RGB, Shot Match, Source Auto, My Auto, Crop Presets, Auto Frame, Crop Scale, Straighten, Perspective, Lens Correction, Viewer Zoom, Safe-Zone Guide, Audio Equaliser/Gain/Loudness/Cleanup/Match, Text Presets/Layers, Media Enhance/Analyse on Open/Filters/Sort/Group/Moments, Export Presets/Sets/Settings/Queue, Batch Apply/Export, AI Generation Jobs, Workflow Steps/Last Run, and the five Settings sections. The app reuses the tutorial anchors and leaves the current tutorial step in place.

## Design

- **One index, built from registries.** Entries are generated from the existing lists, not written by hand, so a new action or style appears in the palette automatically.
- **Same execution path.** A palette action calls the same handler as its shortcut. History, Automation recording and enablement rules need no separate handling.
- **Ranking.** Exact prefix, then word-start matches, then fuzzy; ties broken by recent use, then by how often it has been used. Usage counts are a local preference.
- **Scope.** Enablement uses the same scope check as shortcuts, so the palette never offers something the shortcut would refuse.

## Implementation

### New files

- `Sources/LuttyCore/PaletteIndex.swift` — `PaletteEntry`, the fuzzy matcher and ranking. Pure, so it tests without the app.
- `Sources/LuttyApp/CommandPalette.swift` — the panel, key handling and entry providers for each kind.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/Shortcuts.swift` | `.commandPalette` with default `⌘K`, scope `.global`. Optional keywords per action. |
| `Sources/LuttyApp/ShortcutRouter.swift` | Open the palette; do not route keys to the workspace while it is open. |
| `Sources/LuttyApp/LuttyApp.swift` | Present the panel; one small edit, grouped with other changes to this file. |
| `Sources/LuttyApp/GuidedTutorials.swift`, `TutorialViews.swift` | Generalise the control anchor so the palette can highlight one. |
| `Sources/LuttyApp/LuttySettings.swift` | Recent and usage counts. |

## CLI contract

The palette is an app surface, so the CLI gets only what testing needs:

```sh
lutty-cli palette search QUERY [--limit N]
lutty-cli --workspace "$session" ui action palette --value '{"query":"warm","run":0}'
```

`palette search` returns the ranked entries with kind, title, action and enabled state. The `ui action` form runs a result on a headless session, as other UI actions do.

## Verification

- **Unit tests (`PaletteIndexTests`).** Prefix beats fuzzy; word starts match ("mta" finds "Make This My Auto"); recent use breaks ties; every `ShortcutAction` has an entry; no two entries share an identifier.
- **Enablement.** With a still selected, video-only actions are listed as disabled with a reason.
- **Parity.** Running an action from the palette produces the same workspace state as its `ui action key` equivalent.
- **App.** Build the `LuttyApp` target and capture the palette open over the Media tab.

## Stages

1. **Actions, tabs, styles, recipes, presets, media, folders.** Index, panel, ranking, shortcut.
2. **Controls and settings.** Anchors on every slider and option, and the highlight.
3. **Shared search index across palette, Settings and Help.** See [UX overhaul (v0.10.0 review, 6 Dec 2026)](#ux-overhaul-v0100-review-6-dec-2026) below.

Size: **S** for stage 1, **M** with stage 2, **M** for stage 3.

## Risks and open questions

- **Focus.** The palette must take keys cleanly from the viewer and return focus where it was. The shortcut router already scopes keys; the palette adds one more state to it.
- **Too many results.** A folder with thousands of files would drown actions. Media entries appear only after two typed characters and rank below actions.
- **Naming.** Search is only as good as the titles and keywords. Each action should carry two or three synonyms ("cut" for Split, "trim" for Delete Section).

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

### Why (review diagnosis)

The v0.10.0 review (`J-settings-help`, `K-language-menus`) found that the command palette already has a clean pure-Swift matcher (`Sources/LuttyCore/PaletteIndex.swift`) and jump router (`Sources/LuttyApp/PaletteJump.swift`), but three search surfaces still live apart and stop short of their promises:

- The palette exposes only five coarse Settings section destinations (`PaletteDestination.swift:115-119`), landing on the section switcher (`PaletteJump.swift:93`) rather than opening Settings at a specific setting row as Plan 93 promises.
- No tutorials, help topics, or What's New entries are indexed in the palette at all, so searching `"stabilise tutorial"` or `"how to match shots"` returns nothing useful.
- Settings has no cross-section search (only local shortcut and AI-model filters), and Help has no search field at all.

The fix is one shared search index in `LuttyCore` that feeds the `⌘K` palette, Settings search ([96](96-settings-and-configuration-pass-UI-NEXT.md) UX-119), Help search ([98](98-help-and-tutorials-pass-UI-NEXT.md) UX-127, UX-130), and the CLI (`palette search` and `settings list --search`) from the same registries, matcher, synonyms and ranking.

### Patterns applied

- **UXP-14 Learn in place** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — one shared index across the palette, Settings search and Help search; tutorials and help topics discoverable from `⌘K`.
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — updated display titles using the UX-001/UX-002 glossary with every retired term retained as a permanent synonym.
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — disabled palette rows carry the exact unavailable reason from the shared capability predicate.
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — palette reachable from the new **Go › Command Palette… `⌘K`** menu item (built in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-023) and aligned with Settings section names.

### Decisions applied (settled 6 Dec 2026)

- **O-2 / O-6 / O-7 / O-10 / O-12 / O-19:** Palette display titles adopt the approved glossary (**Shot**, **Shot Speed**, **Preview Speed**, **Close Gap (Ripple)**, **Auto Adjust**, **Normalise Source**, **Remember My Tweaks**, **Input Profile**, **Adjustments**, **Template**, **Grading**, **Reel**, **Record Steps**, **Hide/Show Inspector**, en-GB spelling), while keeping every retired word (`Section`, `Segment Speed`, `Look`, `Style Controls`, `Source Auto`, `My Auto`, `Make This My Auto`, `Storyboard`, `Grab Frame`, `Expand Preview`, `Keys`, `UI`, `Edit`, `Feedback`, `Ripple`, `Interest`, US spellings) as permanent search synonyms.
- **OA-4:** Includes `"Move inspector to left"` / `"Move inspector to right"` and the `appearance.layout.side` setting row in the index.
- **OA-5:** Plan 93 is renamed `93-command-palette-UI-NEXT.md`.

### Items

#### UX-126 — One search index for the palette, Settings and Help
- **Sources:** J-settings-help-02 (part), J-settings-help-08 (part); `plan93-stage2`, `plan98-in-place-help-palette` *(menu-bar entry `Go › Command Palette… ⌘K` is in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-023)*
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** critical · **Effort:** M
- **Experience change:**
  - **One index in `LuttyCore`:** extend `PaletteIndex` and `PaletteEntry.Kind` (`Sources/LuttyCore/PaletteIndex.swift:4-6`) with `tutorial`, `helpTopic`, and `whatsNew` kinds (and expand `.setting` from 5 section entries to one entry per `SettingsRegistry` descriptor plus jump entries for non-registry groups like On-Device Models, Remembered Tweaks and AI shelves). Build all entries directly from registries:
    - `ShortcutAction.allCases` with synonyms;
    - `Page` destinations;
    - `PaletteDestination` control anchors (updated to UX-001 glossary titles, e.g. `Adjustments`, `Normalise Source`, `Remember My Tweaks`, `Normalise Loudness`, `Interface Settings`, `On-Device Models Settings`, `AI Generation Settings`, `Privacy Settings`, `Shortcuts`);
    - every `SettingDescriptor` in `SettingsRegistry.all` (using `title`, `summary`, `searchTerms`, section breadcrumb, and flags);
    - every `TutorialGuide` in `TutorialGuide.allCases` (title, subtitle, group, recap keywords) plus Help reference topics;
    - `ReleaseChangelog` What's New bullets (for [98](98-help-and-tutorials-pass-UI-NEXT.md) UX-130);
    - every retired glossary term from [65](65-ux-foundations-UI-NEXT.md) UX-001 as a permanent synonym;
    - styles, recipes, export presets, text presets, Unify templates, media files (after 2 characters, ranked below actions), and recent folders.
  - **One matcher and ranking:** serve the same pure `LuttyCore` matcher and tie-breaker (`exactTitle` → `titlePrefix` → `wordStart` → `fuzzy`, broken by recent use then frequency) to three surfaces:
    1. **`⌘K` Command Palette:** shows all entry kinds, with disabled rows carrying their UXP-9 reason.
    2. **Settings search** ([96](96-settings-and-configuration-pass-UI-NEXT.md) UX-119): filters `.setting` entries (plus non-registry Settings group jumps), and displays a footer count of non-setting matches from the same query (`"3 actions and 1 tutorial match — Open in Palette"`), or `"No setting matches '<query>' — Search Help"` when empty.
    3. **Help search** ([98](98-help-and-tutorials-pass-UI-NEXT.md) UX-127, UX-130): shows `.tutorial`, `.helpTopic`, and `.whatsNew` matches first, followed by matching `.setting` and `.action` entries.
  - **Per-setting palette jumps:** choosing any `.setting` row in `⌘K` switches to Settings, selects the owning `SettingsSection`, auto-expands the row's disclosure (including any collapsed **Advanced** disclosure), scrolls to the exact setting row, and shows the existing highlight pulse via `PaletteJumpModel` — replacing the coarse five-section jump.
  - **Tutorial & help jumps:** choosing a `.tutorial` entry (e.g. searching `"stabilise"` → **Stabilise Handheld Video**) starts the tutorial or opens Help filtered to it; choosing a `.helpTopic` or `.whatsNew` entry opens Help/Updates scrolled to that item. Help jumps reuse `openInspectorSection` (`PaletteJump.swift:318`) and **never cancel a running tutorial or commit an edit**.
  - **Keep stale copy fixed:** the stale `"⌘K is unbound today"` sentence in this plan is corrected above.
- **Code anchors:**
  - `Sources/LuttyCore/PaletteIndex.swift:3-113` (`PaletteEntry.Kind`, `PaletteEntry`, `PaletteIndex.search`, `IndexedEntry.match`)
  - `Sources/LuttyCore/PaletteDestination.swift:25,59-143` (Settings destinations, glossary titles, `unavailableReason`, `synonyms`)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (`SettingsRegistry.all`, `SettingDescriptor`)
  - `Sources/LuttyCore/TutorialGuide.swift` (`TutorialGuide.allCases`)
  - `Sources/LuttyCore/ReleaseChangelog.swift` (`ReleaseEntry`, `ReleaseChange`)
  - `Sources/LuttyCore/Shortcuts.swift:526` (`ShortcutAction.commandPalette`)
  - `Sources/LuttyApp/CommandPalette.swift:550-685` (entry providers, panel presentation, `LuttyCommandPaletteUsage`)
  - `Sources/LuttyApp/PaletteJump.swift:12-25,93,318` (`settingsSection`, scroll container, `openInspectorSection`, per-setting row anchor)
  - `Sources/LuttyApp/LuttySettingsPanel.swift` (per-setting anchors and Settings search consumer)
  - `Sources/LuttyApp/TutorialViews.swift` & `UpdatesPanel.swift` (Help search consumer)
  - `Sources/LuttyCLI/` (`palette search`, `settings list --search`)
- **CLI, Automation and undo:**
  - Palette actions execute through the same handlers as shortcuts, so undo (`EditHistory`), Automation recording and enablement rules need no separate paths.
  - Starting a tutorial or jumping to Settings/Help is run/view state, never an edit and never recorded by Automation.
  - `lutty-cli palette search QUERY [--limit N]` returns the new kinds (`setting` per key, `tutorial`, `helpTopic`, `whatsNew`) with `enabled` and `disabledReason`.
  - `lutty-cli settings list --search QUERY` delegates to the same `LuttyCore` matcher so app Settings search and CLI return identical ordered results.
- **Acceptance checks:**
  - Searching `"tooltips"` or `"ffmpeg"` or `"freeze frame"` in `⌘K` lists the specific setting row; pressing Return opens Settings, switches to the owning section, expands the disclosure, scrolls to the row, and highlights it.
  - Searching `"stabilise"` or `"match shots"` in `⌘K` surfaces the corresponding tutorial entry and never cancels an already-running tutorial on a Help topic jump.
  - Searching retired glossary words (`"Make This My Auto"`, `"Source Auto"`, `"Style Controls"`, `"Grab Frame"`, `"Segment Speed"`, `"UI Settings"`, `"Feedback"`, `"color"`) finds the renamed entry with zero dead queries.
  - `PaletteIndexTests` verifies unique entry IDs across all kinds, deterministic ranking across all three surface filters, and exact parity between `lutty-cli settings list --search` and the Settings-filtered `PaletteIndex`.
  - Disabled rows carry their exact UXP-9 reason in both `⌘K` and `lutty-cli palette search`.

### Stages (UX overhaul)

Dependencies: requires [65 UX foundations](65-ux-foundations-UI-NEXT.md) Stage 1 (UX-001 glossary & synonym table) and [96 Settings](96-settings-and-configuration-pass-UI-NEXT.md) (registry descriptors and per-row anchors); feeds [96](96-settings-and-configuration-pass-UI-NEXT.md) UX-119 (Settings search) and [98](98-help-and-tutorials-pass-UI-NEXT.md) UX-127 / UX-130 (Help & What's New search).

| Slice | Items | Summary | Dependencies |
|---|---|---|---|
| **3A · Shared `LuttyCore` index & CLI parity** | UX-126 (core) | Add `.tutorial`, `.helpTopic`, `.whatsNew` kinds and per-`SettingDescriptor` provider to `PaletteIndex`; wire UX-001 glossary titles and retired-term synonyms; share the matcher with `lutty-cli settings list --search` and `lutty-cli palette search`; add `PaletteIndexTests`. | 65 Stage 1; 96 descriptors |
| **3B · Per-setting anchors & jump routing** | UX-126 (Settings & Help jumps) | Attach per-setting row anchors in `LuttySettingsPanel`, extend `PaletteJumpModel` to open the section + expand any collapsed/Advanced disclosure + highlight the exact row, and wire Help/tutorial jumps without cancelling active tutorials. | 3A; 96 Slice U2 |
| **3C · Front-end consumers (Settings search & Help search)** | UX-126 (UI surfaces) | Connect Settings search (UX-119) with cross-kind palette footer and Help fallback, and Help search (UX-127, UX-130) with tutorials/topics/What's New ranked ahead of settings/actions. | 3B; 96 Slice U2; 98 Slice U1 |

### Invariants

- **No change to look and feel:** keep the existing `⌘K` floating panel styling, row layout, typography, and highlight pulse in Near Black and Graphite.
- **Preview and export render identical pixels:** search, jumps, and highlights are purely view/navigation state and never alter render output.
- **Overlays never render into export:** the palette panel and target highlight rings never appear in Save Frame or export.
- **Same execution path:** running any action from `⌘K` calls the exact handler used by its shortcut and CLI `ui action`, preserving undo, Automation, and scope checks.

### Verification (UX overhaul)

#### Headless tests
- **`PaletteIndexTests`:** unique IDs across all kinds (including all `SettingsRegistry.all` keys and `TutorialGuide.allCases`); ranking order (`exactTitle` > `titlePrefix` > `wordStart` > `fuzzy`, recent-use tie-break); surface filters (Palette all-kinds, Settings-only with non-setting counts, Help-first ordering); retired glossary synonym resolution; disabled-reason presence for scoped actions.
- **CLI parity (`Scripts/test_cli.py`):** `lutty-cli palette search` returns per-setting, tutorial, and topic entries with `enabled`/`disabledReason`; `lutty-cli settings list --search QUERY` matches the Settings-filtered `PaletteIndex` order.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (none existed in `tour-0.10.0`) and after for these states (from TRIAGE §8.3):
- `palette-empty` (`⌘K` open with empty query showing recent/frequent commands)
- `palette-query-warmth` (disambiguated style/control/action results)
- `palette-query-tooltips` and `palette-query-ffmpeg` (per-setting entries with breadcrumbs)
- `palette-query-stabilise-tutorial` (tutorial + video action + disabled-reason state when a photo is selected)
- `palette-after-setting-jump` (Settings opened, disclosure auto-expanded, target setting row highlighted)
- `palette-narrow-820x570` (palette and post-jump highlight at minimum window width)

#### Live GUI checklist (hands-on)
Includes all hands-on checks assigned to `[93]` in TRIAGE §8.4 plus the shared-index flows:
- [ ] **Focus & key routing:** `⌘K` takes keys cleanly from the viewer, inspector, and nested panels, and `Escape` or action execution returns focus where it was; test key hold/repeat, input methods (dead keys / IME), and VoiceOver announcement of rows and disabled reasons.
- [ ] **Large folders & lazy scrolling:** test `⌘K` on a large folder (media entries appear only after 2 characters off the UI thread without stalling typing); jumping to lazy or collapsed controls and per-setting rows (including inside collapsed **Advanced** groups) scrolls smoothly and highlights the row.
- [ ] **Jump from native full screen (ui-foundation):** invoking a palette jump to a control or setting from native full screen mounts the inspector within 2.5 s with focus, highlight and VoiceOver announcement.
- [ ] **Synonyms & narrow widths:** verify new synonyms (`Mask Overlay`, `Invert Mask`, `Moments`, plus retired glossary terms like `Make This My Auto`, `Source Auto`, `Grab Frame`, `UI Settings`) and jumps to per-setting, tutorial, and control destinations at both standard and narrow (820×570) widths.
- [ ] **Three-surface parity:** verify the same query produces consistent rankings in `⌘K`, Settings search, and Help search; clicking `"Open in Palette"` or `"Search Help"` carries the query cleanly; jumping to a Help topic while a tutorial is running never cancels the tutorial.
