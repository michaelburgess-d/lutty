# UI capture

Screenshots of every Lutty tab, mode, section, popover and menu, taken in the background. The capture doesn't take focus from the person using the Mac and doesn't need Screen Recording permission. Use it for UX reviews, docs and before/after comparisons.

```sh
Scripts/ui-capture/lutty_ui.py tour --examples            # full tour of dist/Lutty.app
Scripts/ui-capture/lutty_ui.py tour --app dist/Lutty.app --out /path/to/out
Scripts/ui-capture/lutty_ui.py project-tour --app dist/Lutty.app --out /path/to/out
```

The output defaults to `.build/ui-capture/capture/`:

| Path | Contents |
|---|---|
| `MANIFEST.md`, `manifest.json` | one row per state: what it is, its screenshot and the menus recorded there |
| `shots/` | each state at 2x: the main window plus any popovers or sheets |
| `crops/` | full-resolution crops of the inspector column and of the tray, so small text stays readable |
| `ax/` | the accessibility tree for each state, with every control's tooltip (`h=`), value (`v=`) and frame |
| `menus/` | every context and pull-down menu, as text, with `[disabled]`, `[✓]` and shortcuts; `main-menu-bar.txt` |

Every shot is the normal window size, about the shape of the display. States ending `--expanded-pN` open every section and nested sub-section, then page through the inspector.

The tour covers:
- two passes, one with a video that has audio and one with a RAW photo;
- each pass visits every rail tab, every header section switch (Media | AI…) and every in-panel mode (Browse | Cull…);
- each of those is captured collapsed, then expanded and paged;
- every menu in the inspector;
- then the tray: transport, timeline, selector and status bar menus, the Filter, Enhance, Segment Speed, Audio, History and Jobs popovers, the selector sizes, three selected files, Multi preview, Expand Preview, the hidden timeline and selector, Full Screen Preview and Reset UI;
- then `guide`, the shortcut guide that `?` opens. On every rail tab it captures the guide with its panel (`guide-video`), then with only the badges (`guide-video-badges`). It does the same with the inspector on the other side, with the inspector hidden, in a 1120 × 740 window, in Full Screen Preview and on the Project Hub. `guide-closed` shows the window after a third press;
- then `complex`, which applies real edits through the UI and captures every tab in that state:
  - a style tile, a brushed style layer and an adjustment brush painted on the preview, with sliders moved;
  - a crop with crop editing and retouch strokes;
  - titles;
  - timeline cuts, speed, a freeze frame and moments;
  - an EQ preset;
  - picks and rejects, multi-selection, Multi preview, Cull, Batch and History.

Each step of `guide` and `complex` logs `ok` or `MISS`, so a UI change that breaks a step shows up straight away.

Captures use a 1440 × 900 window, the size [UX-CRITERIA.md](../../Docs/UX-CRITERIA.md) measures. Pass `--window 1120x740` for another size, or `--window default` to keep the size Lutty opens at.

Run part of the tour with `--passes`, for example `--passes complex`. `--append` adds to an existing `--out`, and `--photo-tabs media,looks` limits the photo pass. The Project Hub only shows on launch, so a tour with the `guide` pass starts Lutty twice. Leave `guide` out for a build from before the shortcut guide.

Use `project-tour` to capture the **Project Hub** in right- and left-bias layouts (`hub-right`, `hub-left`) plus all four project kinds and their Export tabs (`project-edit-media`, `project-edit-export`, `project-reel-compose`, `project-reel-export`, `project-composite-compose`, `project-composite-export`, `project-stream`). `launch` and `tour` also accept `--project PATH.luttyproj`, `--project-kind edit|reel|composite|stream`, `--capture-hub`, and `--examples`, and always pass `-ApplePersistenceIgnoreState YES` so repeated hidden launches never inherit stale window restoration state across ASLR addresses.

## Measuring a capture

`Scripts/ui-capture/ux_audit.py CAPTURE_DIR` counts click targets, spoken names, tooltips and contrast against [UX-CRITERIA.md](../../Docs/UX-CRITERIA.md). Save a result with `--json before.json`, then pass `--compare before.json` for a later capture of the same tour. `--list A3` prints every hit for a rule.

D1 looks at every control that runs a command with a default key, and counts those whose tooltip states the key ("Shortcut: …") in every state they appear in. The table `KEYED` in the script says which control runs which command. Add a line there when a command gets a new control. The guide's own panel doesn't count.

The colours and default keys come from this checkout. For a capture of an older build, pass that build's files:

```sh
git show main:Sources/LuttyCore/Shortcuts.swift > /tmp/Shortcuts.swift
Scripts/ui-capture/ux_audit.py CAPTURE_DIR --shortcuts /tmp/Shortcuts.swift --json before.json
Scripts/ui-capture/ux_audit.py NEW_CAPTURE_DIR --compare before.json --list D1
```

`--theme` does the same for `LuttyTheme.swift`. Compare captures made with the same `--passes`.

## Checking saved edits

`/usr/bin/python3 Scripts/ui-capture/check_saved_edits.py` opens projects in a hidden Lutty and checks that a file's edits survive opening, renaming, Copy Media In and one more edit. Run it after changing how projects open or save. It takes about two minutes and needs `dist/Lutty.app` and `dist/lutty-cli` from `Scripts/dev build --profile complete`.

## Driving it by hand

```sh
Scripts/ui-capture/lutty_ui.py launch                     # hidden instance, own home folder
Scripts/ui-capture/lutty_ui.py list 'lutty\.rail\.'      # find controls (regex over the AX label)
Scripts/ui-capture/lutty_ui.py press 'lutty.rail.audio'
Scripts/ui-capture/lutty_ui.py menu '\|Timeline Sections\|'
Scripts/ui-capture/lutty_ui.py snap audio-tab
Scripts/ui-capture/lutty_ui.py stop
```

To make edits from your own scripts, `import lutty_ui` and use a `Session`:
- `press`, `perform` (custom AX actions such as `Select: …`), `menu` and `pick(menu_regex, "Sub > Item")`; `pick` chooses a menu item without the menu showing, and a trailing `*` matches a title prefix. `pick_main("View > Item")` does the same for the menu bar;
- `cmd("key 44 ? shift")`, which presses a key: its key code, its character, then any modifiers, and `down` or `up` for half a press, which holds it;
- `nudge(slider_regex, steps)`, since SwiftUI sliders only take AXIncrement and AXDecrement;
- `click_in` and `drag_in(element_regex, [(fx, fy), …])`, which send synthetic mouse events to that instance only, for brushes, rulers and canvases. Your real mouse isn't involved. Pass `interval_ms` to `drag_in` to pace the points like a real drag (`pdrag` in the command list). Without it they are posted at once, which hides slow redraws.

An AX label reads `role|title|description|identifier|h=help|v=value|@x,y wxh`. Most Lutty controls have a `lutty.*` identifier, which makes the most stable match.

## How it works

`lutty_ui.py` launches a second Lutty with `open -n -g -j`. `LuttyUICapture.m` is injected into it through `DYLD_INSERT_LIBRARIES`. The instance uses `CFFIXED_USER_HOME=.build/ui-capture/home`, and runs a copy of the app with its own bundle identifier (`com.michaelburgess-d.lutty.uicapture`) and preferences emptied on each run. Together these keep it away from your library, settings, preferences and Cloud AI key. `--examples` loads the bundled examples; without it the app opens on the Project Hub.

The injected library:
- **Captures:** the app screenshots its own windows. Doing so needs no TCC permission.
- **Parks the window:** it sits at desktop level, behind every normal window, with only a 1-point sliver touching the left edge of the main display. A window on no display stops drawing video and Metal layers, which is why `LUTTY_UI_CAPTURE_PARK=offscreen` gives blank previews.
- **Never activates:** `NSApplication`/`NSRunningApplication` activation calls do nothing.
- **Never shows a menu:** a menu that opens grabs the keyboard and mouse even in a background app. `NSMenu` context menus, `NSPopUpButtonCell` menus and SwiftUI pull-down menus (`NSCocoaMenuImpl popUpMenu:…`) are written to text and dismissed before they display. If `raw/snap.log` shows `WARNING: a real menu began tracking`, a new pop-up path needs an interceptor.
- **Never uses a connected camera:** Lutty starts with `LUTTY_CAMERA=simulated-none`, so a real camera's picture can't end up in a capture. Set `LUTTY_CAMERA` yourself to capture the Camera screen with a pretend one. `LUTTY_PHOTOS` (`refused`, `limited`, `not-asked`), `LUTTY_STATE_DIR` (a folder with a prepared Shared list) and `LUTTY_TRANSCRIPT_FIXTURE` (a JSON file of words, debug builds only) are passed on too. Don't press Transcribe without the fixture: it can ask for permission.
- **Never starts a device:** camera and microphone report "not determined", so Record never switches on a device or raises a prompt. `LUTTY_UI_CAPTURE_ALLOW_DEVICES=1` turns this off.
- **Accepts first clicks:** every view accepts the first mouse. Otherwise AppKit would swallow each synthetic click in the never-active window as an activation click.
- **Holds the button:** `NSEvent.pressedMouseButtons` reports the synthetic button instead of the real mouse, so a drag behaves like a real one.
- **Presses keys:** Lutty's shortcuts only work in the key window, and this window never is one. While `key` sends its key, the main window says that it is, and `NSApp.mainWindow` returns it, which page shortcuts check.
- **Looks past click-through windows:** the shortcut guide draws its badges in a clear window over the main one. Screenshots include it. Clicks, keys, `escape`, `frame` and `scroll` skip any window that ignores the mouse.
- **Takes commands:** commands arrive in `raw/cmd` (`snap`, `scroll`, `frame`, `unhide`, `escape`, `closepopovers`, `mainmenu`, `windows`, `pick`, `click`, `drag`, `pdrag`, `key`, `repeat`). Every command logs `done <command>` to `raw/snap.log`.

`lutty-ax.swift` drives the UI through Accessibility actions (`AXPress`, `AXShowMenu` and custom actions such as `Select: …`). These don't activate the app.

## Requirements and limits

- **Unlocked screen:** windows render blank while the Mac is locked, so the tool stops with a message. `tour --append --passes …` continues an earlier capture.
- **Pillow:** screenshots need the `pillow` Python package.
- **Permissions:** the app that runs the script, such as Terminal or T3 Code, needs Accessibility permission. It doesn't need Screen Recording.
- **Hardened runtime:** a Lutty.app signed with the hardened runtime ignores `DYLD_INSERT_LIBRARIES`. Ad-hoc release builds and dev builds aren't hardened.
- **Unsafe controls:** the tour presses only controls that are safe to press. It never presses anything that opens an Open/Save panel, starts a recording, export or generation, or asks for a permission. Those would surface on the user's screen or change files. If you extend the tour, keep to that rule.
- **Tooltips:** hover tooltips aren't captured as images, but their text appears in `ax/` as `h=`.
