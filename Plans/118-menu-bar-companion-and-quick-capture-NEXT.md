# Menu Bar Companion and Quick Capture

Add a persistent Lutty icon to the macOS menu bar so recording, streaming and live-teaching controls are one click away without bringing the main window forward. This extends the recording-only menu-bar item in [Plan 82](82-record.md) (elapsed time, Stop and Mark while recording) into an always-available companion for quick capture and live sessions. Approved for `-NEXT` on 7 Dec 2026 as part of the live technical educator set (plans 118–124).

## Why

A live educator's hands are in Zoom, a terminal, an editor or slides — not in Lutty. Starting a capture today means switching to Lutty, opening Record, checking sources and pressing Record, which is exactly the window shuffle that ends up on the recording itself. The same friction applies mid-session: toggling Show Keys (plan 119), switching multicam angle (plan 122) or dropping a Mark should never require leaving the app being demonstrated.

## Experience

### Where it lives

- A single `NSStatusItem` in the macOS menu bar (top tray), showing Lutty's glyph. It is present while Lutty runs (stage 1); a login-item helper that keeps it present after Lutty quits is stage 3.
- The icon is excluded from every Lutty screen recording, exactly like the existing floating strip and recording menu-bar item in [Plan 82](82-record.md). Its menu never appears on the Stream virtual display ([Plan 83](83-stream-NEXT.md)).

### Menu contents

Idle state:

```text
● Record 'til Stop            ⌃⌥R
  Record Desktop
  Record All Sources
─────────────────────────────
  Go On Air (Lutty Stream)
─────────────────────────────
✓ Show Keys
  Legibility: Subtle        ▸
  Camera Angle: Face        ▸
  Live Captions
─────────────────────────────
  Open Last Session in Composite
  Open Lutty
  Settings…
```

- **Record 'til Stop** starts Capture immediately with the last-used sources, layout and session folder — no setup screen, no countdown unless one is configured. Recording runs until Stop in this menu, the floating strip, or the existing global keys.
- **Record Desktop** quick-captures the main display (plus the default microphone if one is set) to the sessions folder. **Record All Sources** captures every currently available camera, the chosen screen/display and the default microphone as separate synced files, ready for Composite and multicam (plan 122).
- While recording, the menu's top rows become `Stop Recording`, `Mark`, elapsed time and estimated time left (disk), mirroring Plan 82's safety rules. While on air, the top row becomes `Off Air`.
- **Show Keys**, **Legibility** profile submenu (`Off · Subtle · Classroom · Code Demo · Custom`), **Camera Angle** submenu and **Live Captions** are live-session toggles for plans 119, 122 and 124. Items whose feature has not landed are simply absent; the menu is built from the same action registry as the Command Palette ([Plan 93](93-command-palette-UI-NEXT.md)) so new toggles appear without new menu code.
- Every item shows its current state (checkmark or current value), following the menu contract in [Plan 65](65-ux-foundations-UI-NEXT.md). Items that cannot run say why inline (for example `Record All Sources — no camera found`) instead of being silently disabled.

### Settings

`Settings › Record › Menu Bar`: show/hide the icon, which quick actions appear, the sources used by `Record 'til Stop` and `Record All Sources`, and whether quick captures open Review afterwards or hand straight over to Composite.

## Design

- The companion is a thin command surface over `RecordWorkspace` and `StreamWorkspace`; it owns no capture state of its own. Quick Capture resolves a `RecordSession` configuration the same way `CompositeProject(session:)` already consumes one, so a menu-bar recording and a Record-tab recording produce identical session folders and manifests.
- `Record 'til Stop` persists its resolved source set after every successful Capture setup, so "last setup" is a stored value, not a guess. Device loss mid-recording follows Plan 82: that stream ends, the others continue, and the menu-bar icon shows the fault.
- No new permissions in stage 1: the status item needs none, and capture reuses the existing Camera, Microphone and Screen Recording grants with the Plan 89 TCC status flow. Stage 3's login-item helper (`SMAppService`) is gated on the Developer ID signing decision in [Plan 94](94-macos-platform-apis-NEXT.md); under ad hoc signing the helper would re-ask for permissions on every update.

## Implementation

### New files

- `Sources/LuttyApp/MenuBar/MenuBarCompanion.swift` — `NSStatusItem` lifecycle, state-driven icon/label (Idle, Recording, Countdown, Stream On Air, Activity progress, Fault), drag-and-drop/Option-click handlers, and freshly built native `NSMenu` covering Quick Capture, Stream controls (`Layout 1–9`, `Cycle Focus`, `Pointer Guard`, `Record Too`, live `Mute Microphone`), extensible Live Session toggles, Activity & Recent Exports (`Reveal in Finder`, `Share…`, `Save to Photos`, `Copy Caption`), Quick Actions (`One-Press Enhance`, `Quick Export`, `Grab Graded Frame`, `Import & Enhance Clipboard Image`, `Run Workflow`, `Apply Recipe / Custom Style`), Recent/New `.luttyproj` Projects, and Open Last Session in Composite/Review.
- `Sources/LuttyApp/MenuBar/MenuBarDropTargetView.swift` — AppKit `NSStatusBarButton` overlay registering `.fileURL` drops with hover highlight and routing Option-click vs normal menu click.
- `Sources/LuttyRecord/QuickCapture.swift` — resolving `'til Stop` / `Desktop` / `All Sources` / `Frontmost Window` source sets into a `RecordPlan` without silent device substitution (pure, testable without hardware; lives in `LuttyRecord` alongside `RecordPlan.swift`).

### Existing files to change

- `Sources/LuttyApp/LuttyApp.swift`, `Sources/LuttyApp/ExportAppDelegate.swift` — install `MenuBarCompanion` at launch behind `SystemFeedbackEnvironment.isInteractiveApp` and tear down cleanly on quit; add `showMainWindow()` / `openMainWindowHandler` so `Open Lutty` works even after `⌘W`.
- `Sources/LuttyApp/Record/RecordWorkspace.swift`, `Sources/LuttyApp/Record/RecordControlStrip.swift`, `Sources/LuttyRecord/RecordLiveCaptureCoordinator.swift` — share start/stop/mark/redo/mute/elapsed state with the menu bar companion, eliminate the duplicate `NSStatusItem` from `RecordControlStrip`, and add live thread-safe microphone muting.
- `Sources/LuttyApp/SettingsInterfaceSection.swift`, `Sources/LuttyApp/LuttySettings.swift`, `Sources/LuttyApp/LuttySettingsPanel.swift`, `Sources/LuttyApp/LuttySectionRegistry.swift`, `Sources/LuttyApp/PaletteJump.swift`, `Sources/LuttyApp/SettingsSearchView.swift` — `Settings › Interface › Menu Bar Companion` (`settings.interface.menuBar`) for `record.menuBar.enabled`, `record.menuBar.afterCapture`, `record.menuBar.countdown`, `record.menuBar.dropAction`, and `record.menuBar.optionClickAction`.
- `Sources/LuttyCore/Settings/SettingsRegistry.swift`, `Sources/LuttyCore/Shortcuts.swift`, `Sources/LuttyCore/PaletteIndex.swift`, `Sources/LuttyCore/Interaction/ShortcutContext.swift`, `Sources/LuttyApp/WorkspaceShortcuts.swift`, `Sources/LuttyApp/CommandPalette.swift` — bindable actions (`quickCaptureLast` `⌃⌥R`, `quickCaptureDesktop`, `quickCaptureAllSources`, `quickCaptureWindow`, `toggleRecordMicrophoneMute`) and Command Palette parity.

## CLI contract

Menu-bar presence is a GUI affordance, but the actions behind it are not GUI-only, per the CLI parity rule:

```sh
lutty-cli record quick --mode last|desktop|all|window [--folder PATH] [--name NAME] [--duration SECONDS] [--plan-only]
lutty-cli record quick status [--folder PATH]
lutty-cli settings get record.menuBar.enabled
```

`record quick` prints the resolved source set before starting (dry-run with `--plan-only`), so a script can prove which devices `All Sources` will use today.

## Verification

- Unit tests for `QuickCapture` resolution: no camera, camera unplugged since last setup, two displays, no microphone — each resolves or fails with an actionable reason, never a silent substitution.
- A quick capture and an equivalent Record-tab capture produce byte-identical session manifests (modulo timestamps).
- Screen recordings made while the status item is installed contain no trace of the icon or its menu; Stream output likewise.
- Hands-on: start `Record 'til Stop` from the menu bar while Zoom is frontmost, drop a Mark, toggle Show Keys, stop from the menu, and confirm Review opens on the finished session.

## Stages

1. **In-app companion:** status item, three quick captures, Stop/Mark/elapsed while recording, On Air toggle.
2. **Live-session toggles:** Show Keys, Legibility profiles, Camera Angle, Live Captions as plans 119, 122 and 124 land.
3. **Login-item helper:** companion survives Lutty quitting and can launch a capture cold. Blocked on the signing decision (Plan 94).

## Dependencies

[Plan 82](82-record.md) Capture and the existing recording menu-bar item; [Plan 83](83-stream-NEXT.md) for On Air; [Plan 93](93-command-palette-UI-NEXT.md) action registry. Toggle rows light up with plans 119, 122 and 124.

## Risks and open questions

- Menu-bar space is scarce on notched laptops; hiding the icon must be one Settings toggle, and the icon must never be the only way to reach a command.
- Quick Capture trusts stored device IDs. Confirm the stale-device behaviour (skip with a fault row vs refuse to start) with the owner; this plan assumes record-what-exists and report the gap in the manifest, matching Plan 82's device-loss rule.
