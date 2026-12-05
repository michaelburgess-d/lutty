# Command Palette

Press `⌘K`, type a few letters, and run any action, open any tab, apply any style or preset, or jump to any setting. The palette makes every feature reachable from one place without knowing which tab it lives in.

The Stage 1 palette uses the existing workspace key router and a window overlay. It searches the action registry and existing media and preset lists. File matching runs off the UI thread after two characters. The headless CLI can inspect rankings and run supported actions through its existing interaction handlers. Stage 2 completes both parts of the palette index: exhaustive 2–4 natural synonyms for every `ShortcutAction` and 55 shared control and Settings `PaletteDestination` anchors across Media (including Moments and per-folder toggles), Styles, Picture, Audio, Text, Export, Batch, AI Generation, Workflows, and Settings with automatic section expansion and highlight.

## Why

Lutty has a growing set of actions, many without a shortcut. `ShortcutAction` names each command and provides its scope and category. The CLI's `ui action` runs supported actions by name.

`⌘K` is unbound today. Plain `K` stops playback and is unaffected.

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
| Settings | Settings entries | Opens Settings at that entry |
| Media | Files in the current folder, by name | Selects it |
| Recent folders | The library's recent folders | Opens it |

Later plans add their own entries without changes to the palette: Find Moments, Enhance, Copy Edits, Composite layouts.

### Jumping to a control

"Warmth" opens Style Controls in Styles and briefly highlights the Warmth slider. Stage 2 covers 55 control and Settings destinations across all 14 Style Controls, Style Layers, Tonal RGB, Shot Match, Source Auto, My Auto, Crop Presets, Auto Frame, Crop Scale, Straighten, Perspective, Lens Correction, Viewer Zoom, Safe-Zone Guide, Audio Equalizer/Gain/Loudness/Cleanup/Match, Text Presets/Layers, Media Enhance/Analyse on Open/Filters/Sort/Group/Moments, Export Presets/Sets/Settings/Queue, Batch Apply/Export, AI Generation Jobs, Workflow Steps/Last Run, and the five Settings sections. The app reuses the tutorial anchors and leaves the current tutorial step in place.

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

Size: **S** for stage 1, **M** with stage 2.

## Risks and open questions

- **Focus.** The palette must take keys cleanly from the viewer and return focus where it was. The shortcut router already scopes keys; the palette adds one more state to it.
- **Too many results.** A folder with thousands of files would drown actions. Media entries appear only after two typed characters and rank below actions.
- **Naming.** Search is only as good as the titles and keywords. Each action should carry two or three synonyms ("cut" for Split, "trim" for Delete Section).
