# UX overhaul: plan

**Branch:** `experiment/ux-overhaul`. Nothing here is merged, pushed or released without the owner.
**Criteria:** [Docs/UX-CRITERIA.md](../../Docs/UX-CRITERIA.md). **Findings:** six audits and one competitor study in [audits/](audits/). Finding IDs (A1, F4…) are the letter of the report plus its number; `G1`–`G11` are the lessons in `G-blick-lessons.md`.
Every finding is in scope. A finding can only be closed as fixed, already fixed, wrong (with evidence), or waiting for the owner.

## How the work is split

Agents edit files they own in the shared checkout and don't build. The coordinator builds, tests, commits and captures.

### Wave 1: trust and foundations

| Stream | Findings | Owns |
|---|---|---|
| 1A Design system | F4 F5 F7 F10 F11 F12 F14 F15 F16 F18 F19 F20 F27 F29 F31 (component) E15 A15 A27 | `LuttyDesignSystem/*` except 1B's files; `LuttyApp/LuttyDisclosure.swift`; F15/F16 sites in files no other stream owns |
| 1B Value controls | F2 F8 F13 F28 D9 D10 D12 D34 D35 C26 B33 (matte value) | `LuttySliders`, `LuttySpatialControls`, `SliderReset`, `TonalRGBControls`, new `LuttyValueInteraction` (design system); `PictureAdjustmentControls`, `PicturePanel` (slider keys only), `StabilisationControls`, `DepthEffectsControls`, `SegmentSpeedPopover`, `VideoEditPanel`, `CarouselExportControls`, `ReelCoverControls`, `ReelExportView` |
| 1C Projects, privacy, Hub | A2 A3 A4 A5 A8 A17 A19 A24 A25 A31 A35 E2 E9 E51 E52 E59 F1 B3 B4 | `LuttyApp/Project/ProjectHubView`, `WorkspaceProject`, `ProjectSessionStore`, `ProjectSettingsSheet`; `LuttyProject/*`; `ExportAppDelegate`, `TimelyTips`, `TutorialViews`, `GuidedTutorials`, `WorkspaceResetUI`; `LuttySettings` (app and module); GPS defaults in `Workspace`, `WorkspaceExportPresets`, `ProductionExport`, `StillExport`, CLI |
| 1D Picture, keys, timeline | A1 A6 A7 A21 A22 A23 A26 A30 C1 C2 C3 C4 C5 C7 C8 C9 C12 C13 C14 C15 C16 C17 C19 C22 C23 F3 F23 G1 G5 (Split Here) | `PreviewOverlays`, `Viewer`, zoom in `WorkspaceStores`, `WorkspaceShortcuts`, `ShortcutRouter`, `LuttyCore/Shortcuts`, `Interaction/ShortcutContext`, `LuttyApp.swift` (menus), `CommandPalette`, `LuttyTimeline/*`, `LuttyTimelineUI/*`, `Timeline/WorkspaceNLETimeline`, `WorkspaceTimelineRetime`, `WorkspacePlayback`, `WorkspaceEditing`, `TimelineEditor`, `TransitionInspectorView`, `VideoFXControls`, `ClipMotionControls`, `TransportView`, `WorkspaceTray` (timeline controls only) |
| 1E Live state | E1 E3–E7 E8 E10–E14 E33–E42 A12 | `Record/Record*`, `Record/Stream*`, `MenuBar/*`, `LuttyRecord/*`, `LuttyRecordCaptureUI/*`, `ProjectTopStripPill` |

### Wave 2: workflow

| Stream | Findings |
|---|---|
| 2A Styles | D1–D8 D11 D13–D33 D36 F24, G8 (scope line) |
| 2B Media, batch, export | B1 B2 B5–B32, C28, G2 G6 G7 |
| 2C Reel, Composite, Cloud AI, Find Frames | E16–E31 E43–E50 E53–E58 E60 A11 A13 F26 (those panels) |
| 2D Shell, tray, settings | A9 A10 A14 A16 A18 A20 A28 A29 A32–A34 A36–A39, C10 C11 C18 C20 C21 C24 C25 C27 C29 C30, E32, F21 F22 F25 F26 F30 F32, G3 G4 G11 |

### Wave 3: pieces that cross every file

- C6 and G9: live trimming. F9: keyboard drag handles and trim commands. G5: held cut tool.
- F6 and F17: one notice pipeline, with a required dismissal rule. F31: remaining hand-made close buttons.
- G10: typing titles on the picture.
- Anything returned from waves 1 and 2, then an independent review, then its fixes.

## Shared component names

Stream 1A adds these first. Others may call them exactly as written.

| API (public, `LuttyDesignSystem`) | Meaning |
|---|---|
| `LuttyTheme.eyebrowFont` | 10 pt, uppercase group labels only. `microFont` becomes 11 pt |
| `View.luttyFocusRing(_ focused: Bool, cornerRadius: CGFloat)` | Neutral 1.5 pt ring |
| `luttyWithAnimation(_ animation: Animation?, _ body: () -> Result) rethrows -> Result` | Runs without animation under Reduce Motion |
| `View.luttyOwnsKeys(_ keys: LuttyOwnedKeys, focused: Bool)` | `LuttyOwnedKeys` is an `OptionSet`: `.space`, `.returnKey`, `.arrows`. Publishes to `KeyFocusRegistry.shared` |
| `KeyFocusRegistry.shared.owns(_ key: LuttyOwnedKeys) -> Bool` | Main actor. Read by `ShortcutRouter` |
| `disabledReason: String? = nil` on `LuttyPicker`, `LuttyTitleMenu`, `LuttyIconMenu` | Disables, dims, and replaces tooltip and spoken hint |
| `View.luttyDisabled(reason: String?)` | The same for any control; `nil` means enabled |
| `luttyAnnounce(_ message: String, urgent: Bool = false)` | VoiceOver announcement |

## Choices that change behaviour

Made on this branch so they can be tried. Each needs the owner's yes or no before a merge.

| Choice | Was | Now |
|---|---|---|
| Opening zoom | Never enlarges | Fits the stage, enlarging to at most one point per pixel |
| GPS location | Included unless turned off | Left out unless turned on, for new projects. Saved projects keep their setting |
| First export preset | Instagram 4:5 with padding | Original shape and size |
| Relaunch | Project Hub | Last project, with the Hub one click away |
| "Don't Save" at quit | Keeps a recoverable copy anyway | Moves the project to the Trash |
| Scrolling over a value control | Changes the value | Scrolls the panel, unless ⌥ is held or the control has focus |
| Compare keys | Opposite to their labels | Match their labels |
| `,` and `.` | Trim when a shot is selected | Always step one frame |
| Main button on red | White text | Dark text |
| `muted`, `secondary`, Graphite accent | See F4 | Lighter, to meet 4.5 : 1 |
| Tooltips | Fade after 3 seconds | Not changed: the owner chose this. F20 proposes that they stay |
| Always-saved projects (A, S3) | – | Not started: touches storage and migration |

## Progress

| Wave | State |
|---|---|
| Criteria, audits | Done |
| Wave 1 | In progress |
