# 189 · Press ? to see every key

Requested by the owner on 23 December 2026, as the next plan after [188](188-pick-look-send-NEXT.md). Press `?` on any screen. Every control with a shortcut shows its key, and a panel lists every shortcut that works there. The keys are put in order first, because the guide will put every inconsistency on screen. The owner approved the key changes below on the same day.

## Built · 23 December 2026

Every part is built and tested. Compared with that morning's build, before this plan:

| Check | Before | After |
|---|---|---|
| Controls that state their key (UX criterion D1) | 45 of 68, 66% | 89 of 92, 97% |
| Changing tab, typical time | 0.118 s | 0.097 s |
| Main thread busy during a slider drag | 68–74% | 56% |

The three controls left are correct as they are. Previous and Next File on Batch and the Export tab's link to Crop have no key that works there. The guide was looked at on every tab, on the Project Hub, in a window of 1120 × 740, with the inspector on the right and hidden, in Full Screen Preview, on the Camera page and in Style & Send. The checks that need a person are in [OPEN_ISSUES](../Docs/OPEN_ISSUES.md), under "Shortcut guide".

## Where it stood before

Checked in the code and in a capture of the 23 December build, with an example video selected.

- **Lutty has many keys and shows few.** 151 of 194 commands have a default key. With a video selected, Media has about 64 of its own and 40 that work everywhere. The only full list is in Settings › Shortcuts, which has no view of "this screen".
- **The badges are nearly free.** `optionTooltip(…, action:)` already ties a control to its command and to a view with a known position. 27 to 31 controls on each main tab declare a key this way.
- **Covering the inspector costs little.** With sections as they open by default, at most 2 of those controls are in the inspector's body. The rest are on the rail, the tab header, the strip above the picture, the timeline and the status bar.
- **Some controls hide their key.** Snapping, Fit Timeline and both timeline zoom buttons never show one. Split and Delete lose theirs while disabled, because the reason replaces it. UX criterion D1 asks for 100%.
- **Some keys are in no list.** They are written into key handlers, so Settings, the palette and `shortcuts list` miss them. Examples are `⌘[` back to Composite, `S` and `⌘D` on a workflow step, `1`–`4` on the Project Hub, and `0` `1` `2` `Z` in Compare with Best.
- **`?` is free.** No command uses it. `⌘?` stays Help. `ShortcutRouter.shiftedSymbolChord` already recognises it on keyboards that type it with Shift.

## What it does

**`?` once: the guide.**

- A small key badge sits on the corner of every visible control that has a shortcut. The label stays readable, and a disabled control's badge is dimmed.
- A panel covers the inspector's body, on whichever side the inspector is. The tab header above it stays visible and usable. With the inspector hidden, on the Project Hub and in Full Screen Preview, the panel floats over that same edge. The picture never moves or resizes.

**`?` again:** the panel goes and the badges stay, now including the inspector's own controls. The panel's last line says so. **`?` a third time**, or `Esc` at any point, closes everything.

| Panel, top to bottom | Contents |
|---|---|
| Heading | "Shortcuts in Video", and a close button |
| **On this screen** | Keys for this tab, mode and selection, grouped as in Settings. The most specific group comes first, such as Crop while cropping |
| **Everywhere** | Keys that work across the app: tabs, project, undo, palette, layout |
| Foot | "Press ? again to see keys on the inspector", and **Customise…**, which opens Settings › Shortcuts |

- **Related keys share a row:** "Previous or next frame `,` `.`", "Trim start or end to playhead `Q` `W`", "Layouts 1 to 9". This is what keeps 64 commands readable.
- **Unavailable keys are dimmed and say why,** in the palette's words, such as "Needs a selected shot".
- **It isn't a mode to get stuck in.** Pressing a listed key or clicking a row runs the command and closes the guide. Clicking a control does what it always does, and closes it too. Changing tab keeps it open and shows the new tab's keys, so someone can tour the app.
- **It starts nothing and changes nothing.** Playback continues, and no edit or undo step is made.
- `?` types a question mark in a text field. It does nothing over a sheet, a popover or the palette.

**Finding `?` itself.**

- Help › Keyboard Shortcuts shows `?` and opens the guide. The present item, which opens Settings, becomes **Customise Shortcuts…**
- A small keyboard button joins the layout buttons in the status bar.
- The palette finds it by "shortcuts", "keys" and "cheat sheet".
- One status-bar tip, after the tour tip has gone: "Press ? to see the keys on this screen". Once dismissed or used, it never returns.

## The keys

### What a key may mean

**The current mode wins, then the tab, then the whole app.** Modes are Cull, Crop, Retouch, brushing, Composite, and a selection on the timeline or picture. Keys already depend on the tab, but nothing says which meaning wins, so 188 adds special cases for Cull (`yieldsToCull` and a first look at `.cull`). This rule replaces them.

| Kind of key | Rule |
|---|---|
| `⌘` keys, Space, `J` `K` `L`, `?`, `Esc` | The same job everywhere, except in a mode that clearly takes over, as Space does in Cull |
| Numbers | Choose from what this tab or mode offers: Cull's piles, Composite's layouts, a retouch brush's strength |
| Letters | May differ by tab. Use a free one before giving one a second meaning |
| Keys that delete or reject | Never do something harmless elsewhere, so a habit can't lose work |

- **No falling through.** If the command that wins can't run now, the key does nothing and the status bar says why. It never runs a different command from a lower level.
- **A command claims a key only where it works.** `P`, `X` and `U` work in Media and Batch, yet block those letters on every editing tab. They keep their meaning, and no other command takes `P`.
- **Settings follows the same rule.** Two commands clash only at the same level. When a tab or mode hides a wider command's key, Settings says so and allows it.

### What changes

| Command | Now | Becomes |
|---|---|---|
| Tabs, in sidebar order: Media, Styles, Video, Text, Record, Compose, Batch, Cloud AI, Export | `⌘1` `⌘2` `⌥⌘4` `⌘5` `⌘6` `⌘7` `⌘8` `⌥⌘1` `⌘9` | `⌘1` to `⌘9`. Each tab keeps its number when a project hides others |
| Pages inside a tab, such as Look, TouchUp and Frame, or Edit, Effects and Audio | Frame `⌘3`, Audio `⌘4`, Workflows `⌥⌘8`, Updates `⌥⌘?`, Record's own `⌃1`–`⌃3`. TouchUp and Effects have none | `⌃1` `⌃2` `⌃3` in header order, on every tab that has pages. `⌥C` stays for Cull |
| Fit or Actual Size | `0`, with `1` for Fit and `2` for Actual Size | `Z`. In Cull and on the Camera page, hold it to look closely, as 188 has it. Fit and Actual Size stay in the menu, without keys |
| Main button of the tab | `⌘Return` on Record only | `⌘Return` on Record, Batch, Cloud AI and Export. On Cloud AI it opens the cost review and never spends money. `⌘E` stays |
| Match to Reference | `⌥M` | `⌥R` |
| Mask overlay, in Styles | `⌥⇧M` | `O` |
| Move the shot's end by one frame | `⌥⇧,` `⌥⇧.` | `⌃⇧,` `⌃⇧.` The start keeps `⌃,` `⌃.`, so adding `⇧` means the end |
| Mute the microphone, in Record | none | `M` |
| Next retouch tool, in Retouch | none | `R` |
| Selected style off or on, in Styles | none, and it only turns off | `V`, both ways |

`M` then means moments on a video and mute in Record, and with `⌘` it sizes or hides the media tray. The other commands without a key stay that way: resets on purpose, and rare ones because `⌘K` finds them.

**No upgrade code.** Lutty has no users to migrate, so the old key scheme, its hidden aliases and the list that upgrades old profiles all go. One general rule stays: a key someone has customised wins over a default it clashes with, and the rest of their keys are kept.

## Rules for the build

1. **The guide shows only what the key would really do.** One key can mean several things: `[` is slower playback, a smaller retouch brush or a smaller style brush. The guide resolves each key as the key handler does, with the same scopes, and leaves out a key that another command would take.
2. **One list for every key.** Keys now written into handlers move to a small table of fixed keys, each with its title, place and key. The handler matches against that table, so the guide and the behaviour can't drift apart. They stay fixed, and don't become customisable commands here.
3. **Customised keys show as customised.** Badges and rows read the current profile. `?` is an ordinary command, `showShortcuts`, and can be changed too.
4. **Nothing runs until `?` is pressed.** Controls register a weak reference to their anchor, and nothing reads it while the guide is closed. All badges are drawn in one click-through child window, not one window each.
5. **Badges must not collide.** A pure layout function places each one inside the window, keeps it off its neighbours, and drops duplicates of one command that overlap. Controls scrolled out of view get none.
6. **Accessible.** The panel is a real list that VoiceOver reads with spoken key names. Opening and closing are announced. Badges are hidden from VoiceOver, because each control's hint already says its key. Badges appear even with tooltips turned off, and without animation under Reduce Motion.

## Work

[188](188-pick-look-send-NEXT.md) is changing keys now. Its part B owns `Shortcuts.swift` and `ShortcutRouter.swift`, part C owns the Camera page and part D adds the finishing screen. **A waits until 188's B and C are merged.** Until then only the new files for the badges (D below) can be started. 188's own keys stay as they are: `P` `5` `X` `U` `0`, `1` `2` `3`, Space and `Z`.

### A · The keys in order

- The three levels as one rule in `ShortcutProfile.matching` and `conflicts`, for the app and `ui action key`. Remove 188's special cases for Cull, and the old scheme code.
- The table above. The three page keys are new commands. `⌘Return` needs none: each tab's present command takes it on its own tab.
- The style key works both ways, as one undo step each time.
- Every text that names a key reads it from the profile, or is corrected: the tutorials, Settings' notes, `Docs/README.md`, `CLI.md` and `DESIGN.md`.

Files: `Shortcuts.swift`, `ShortcutContext.swift`, `ShortcutRouter.swift`, `WorkspaceShortcuts.swift`, `Page.swift`, `TabArtwork.swift`, `PreviewOverlays.swift`, `LuttySettingsPanel.swift`, `ShortcutCheatSheetExporter.swift`, `TutorialGuide.swift`, `PaletteCatalog.swift`, `PaletteIndex.swift`, the CLI's `UIActions.swift` and `cli-parity.json`.

### B · One true list

- `ShortcutGuide`, a pure function from `ShortcutContext`, profile and availability to sections and rows, with the shared-row families. Rule 1 lives here.
- The fixed-key table, and the handlers changed to use it. Cover the style brush and Composite playback, which the workspace handles outside the normal match, and Escape's meaning in each mode.
- `showShortcuts`, bound to `?`.
- `lutty-cli shortcuts list --page PAGE [--workspace FILE]` returns the same rows, including fixed keys. Settings' printed sheet lists the fixed keys too.

Files: new `ShortcutGuide.swift` and `FixedKeys.swift` in `Sources/LuttyCore/Interaction/`; `Shortcuts.swift`, `ShortcutContext.swift`, `WorkspaceShortcuts.swift`, `CullOverlayView.swift`, `ShortcutCheatSheetExporter.swift`, the CLI's `shortcuts list` and `cli-parity.json`.

### C · Every control knows its key

- Give a shortcut to each visible control that has a command but doesn't declare it. Begin with snapping, the timeline zoom buttons and Fit, then star and reject, Compare, Composite layouts, Find Objects and depth view.
- A disabled control keeps its key in the tooltip, beside the reason.
- `ux_audit.py` measures D1: for each command with a key and a visible control, that control states it. Save the figure before and after.

Files: `NLETimelineView.swift`, `NLETimelineViewTools.swift`, `PreviewOverlays.swift`, the panels concerned, `OptionTooltip.swift`, `LuttyAccessibilityKit.swift`, `Scripts/ui-capture/ux_audit.py`.

### D · Badges

- A key-cap view for badges and panel rows, from theme tokens, meeting the text contrast and size rules (A1, A4).
- The anchor registry, the layout function and the single overlay window. Redraw after a tab, section, selection, scroll or window change, and never on slider or playhead ticks.

Files: new `ShortcutBadges.swift` and `LuttyKeyCap.swift` in `LuttyDesignSystem`, a layout function beside `TooltipLayout.swift`, and the anchor in `OptionTooltip.swift`.

### E · Panel and ways in

- The panel, the three-press cycle, closing rules, Help menu, status-bar button, palette entry and tip.
- Opening it ends a held comparison and any style audition first, as the palette does.

Files: new `ShortcutGuidePanel.swift`, with small additions to `WorkspaceView.swift`, `WorkspaceShortcuts.swift`, `LuttyApp.swift` and `PaletteCatalog.swift`.

### F · Camera and finishing screens

- The Camera page has its own keys and covers the window. List them beside `DeskKey.command(on:)`, and show them with the same panel and badges. Its line of key hints stays.
- 188's finishing screen declares its keys the same way.

### Order

A, then B, then C and D side by side, then E, then F. C and D both need `OptionTooltip.swift`: C makes its small change there first, and D then owns the file. A, B and C are useful on their own: keys in order, correct lists, and no control hiding its key.

## Checks

- **Tests:** there are 717 of 720, and 188 may use the rest. Add cases to existing tests, not new functions. In `InteractionReducerTests`, every row the guide shows as available must resolve to its own command through `ShortcutProfile.matching` or the fixed-key table, for each tab and mode. In `ShortcutTests`, `?` collides with nothing, on the Camera page too, a mode's key beats the tab's, which beats the app's, and a winner that can't run lets nothing else run. A customised key survives loading when a default clashes with it. Break rule 1 and the order of levels on purpose, and see the tests fail.
- **Command line:** extend a `shortcuts` scenario with `--page`, with a customised profile. Update `test_automation_gen.py`, `test_contract.py` and `test_grading.py` where they name old keys.
- **Screens:** add the guide to the `lutty_ui.py` tour, for every tab, with the inspector on the left and right, hidden, at 1120 × 740 and in Full Screen Preview. A reviewer checks for collisions and covered labels.
- **By hand:** VoiceOver, a non-US keyboard, `⌃1`–`⌃3` on a Mac that uses them to switch desktops, and how it feels to look up a key and press it.
- **Docs:** changelog, Help, `CLI.md` and the design guide's section on tooltips.

## Done when

- The keys match the table above, and no key's meaning depends on a special case in the code.
- On every tab, on the Project Hub and on the Camera page, `?` shows every key that works there and none that doesn't.
- Every visible control whose command has a key shows it, on its badge and in its tooltip, even when disabled.
- A customised key appears correctly everywhere at once.
- Any listed key can be pressed straight from the guide, and `Esc` always closes it.
- With the guide closed, tab changes and slider drags are no slower than before.

## Not now

Holding `⌘` to show keys, which would flash on every `⌘` shortcut. Badges inside popovers and sheets. Search in the panel, since `⌘K` already finds commands and their keys. Mouse gestures such as `⌥`-drag. Default keys for the other commands without one.
