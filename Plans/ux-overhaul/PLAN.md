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

Each stream also closes the lines in [FOLLOWUPS.md](FOLLOWUPS.md) marked with its name, and in its own files: raw `.help(` becomes the shared tooltip (F30), hand-made × buttons become `LuttyCloseButton` (F31), shrinking text keeps an 11 pt floor (F32), colours come from the theme (F22), state isn't shown by colour alone (F21), and picker arrows and small buttons meet A3 (E32).

| Stream | Findings | Owns (in `LuttyApp` unless stated) |
|---|---|---|
| 2A Styles | D1–D8 D11 D13–D33 D36 F24 G8 | `Style*`, `Look*`, `Suggested*`, `AddMask*`, `AdjustmentBrush*`, `Retouch*`, `TouchUpPanel`, `PicturePanel`, `PictureAdjustmentControls`, `CropOverlay`, `Depth*`, `Enhance*`, `ShotMatch*`, `ShotPictureControls`, `SectionCompare`, `PersonalAuto*`, `PhotoStyleCarousel`, `Frame*Controls`, `SmartMaskOverlay`, `CanvasModeBar`, `SemanticSearchController`, `Workspace{Styles,Enhance,SmartMasks,Brushes,Retouch,Framing,Depth,ShotMatch,ShotGrading,SectionResets,PersonalAuto}` |
| 2B Media, batch, export | B1 B2 B4 (rest) B5–B32 C28 G2 G6 G7 | `Media*`, `Cull*`, `Batch*`, `ApplyEditsToPopover`, `EditClipboard`, `RecipeControls`, `Automation*`, `Workflow*`, `Workflows/*`, `Export*`, `Carousel*`, `PostNotesSection`, `Photos*`, `MultiPreview*`, `BackgroundJobsTray`, `Project/UnifiedExportQueueView`, `Workspace{Export*,Carousel,Library,Marks,Cull,Folder*,Instagram,Batch*,Versions,WorkflowGraph}`, `LuttyWorkflow*`, export types in `LuttyCore` |
| 2C Reel, Composite, Cloud AI, Find Frames | E16–E31 E42 (rest) E43–E50 E53–E58 E60 A11 A13 F26 | `Unify*`, `ReelCoverControls`, `Project/{ReelExportView,CompositeExportView}`, `Record/Composite*`, `WorkspaceComposite`, `Generation*`, `FrameFinder/*`, `ML/*`, `LuttyGeneration`, `LuttyComposite`, `LuttyUnify`, `LuttySemantic`, `LuttyMLUI` |
| 2D Shell, tray, settings, video, text, audio | A9 A10 A14 A16 A18 A20 A28 A29 A32–A34 A36–A39 C10 C11 C18 C20 C21 C24 C25 C27 C29 C30 C31 F25 G3 G4 G11 | `Workspace{Tray,Pane,View,Layout,Stage,ResetUI,Editing,Playback}`, `PreviewTopStrip`, `PreviewTray`, `PreviewOverlays`, `InfoTray`, `StatusTrayModel`, `HistoryBar`, `TabArtwork`, `LuttyDisclosure`, `Text*`, `Audio*`, `Video*`, `Moments*`, `Transition*`, `Timeline*`, `SegmentSpeedPopover`, `LuttySettings*`, `Settings*`, `PrivacySettingsView`, `CommandPalette`, `PaletteJump`, `UpdatesPanel`, `Tutorial*`, `TimelyTips`, `LuttyApp.swift`, `LuttyTimelineUI`, `LuttyDesignSystem`, `PreviewLayout` in `LuttyCore` |

Wave 1's Record, Live Stream, menu bar and Hub files have no owner in wave 2: 2D takes small edits there. The slim media row (A9, C10) is a new file from 2D; 2B keeps `MediaSelector`.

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

Approved by the owner on 2026-12-22 (see `DECISIONS.md` §5), except the last two rows, which weren't put to them. Those that are preferences become settings: see "Settings for these choices".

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
| ⇧⌘S and ⌥⌘S | ⇧⌘S meant Save Project As or Save Frame, depending on the file | ⇧⌘S is Save Project As only; Save Frame is ⌥⌘S |
| Arrow keys on a video | No timeline meaning | ← → step a frame (⇧ for ten), ↑ ↓ move between cuts, Home and End go to the ends |
| New editing keys | – | Q and W trim to the playhead, N toggles snapping, ⌘B splits, ⇧Z fits the timeline |
| ⌘W | Closed the window | Closes the project |
| Stop cue on air | Ended the recording and the broadcast | Ends the recording only |
| Option-click on the menu bar icon | Could go on air | Can only go off air |
| Expand Preview | Hid the inspector | Also hides the timeline and media strip |
| Main button on red | White text | Dark text |
| `muted`, `secondary`, Graphite accent | See F4 | Lighter, to meet 4.5 : 1 |
| Tooltips | Fade after 3 seconds | Not changed: the owner chose this. F20 proposes that they stay |
| Always-saved projects (A, S3) | – | Not started: touches storage and migration |

### Settings for these choices

Stream 1F, after wave 1 compiles. The default is always the approved behaviour.

| Setting | Values (default first) |
|---|---|
| When Lutty opens | Reopen the last project · Show the Project Hub |
| Don't Save | Move the project to the Trash · Keep a copy to recover |
| Media opens at | Fit · Actual size, never enlarged |
| Location in exports, for new projects | Leave out · Include |
| First export preset, for new projects | Original · Last used · any photo or video preset |
| Scrolling over a value control | Scrolls the panel · Changes the value |
| Stop cue while on air | Ends the recording only · Also ends the broadcast |
| Expand Preview hides | Inspector, timeline and media strip · Inspector only |

Not settings, because they are fixes: contrast, text sizes, Compare keys, `,` and `.`, what Delete acts on, Option-click never going on air. Shortcuts are already editable in Keys.

## Progress

| Wave | State |
|---|---|
| Criteria, audits | Done |
| Wave 1 and settings (1A–1F) | Done: builds, fast tests, parity and CLI smoke tests pass; app opens |
| Wave 2 (2A–2D) | Done, `c5b05b1`: builds; fast tests, parity and CLI smoke pass. The media tests' failures are in [OPEN_ISSUES.md](../../Docs/OPEN_ISSUES.md) |
| Wave 3 (3A–3D) | Done |
| Independent review | Done: every finding fixed, the last two sets in `9930b15` and `52cec44` |

## Measured result

`Scripts/ui-capture/ux_audit.py`, on the 166 screens that both the first and last captures have, at 1440 × 900. The last capture shows the app at `01f1458`; the commits after it change behaviour and wording, not layout.

| Measure | Before | After |
|---|---|---|
| Picture's share of the window at launch | 17.8 % | 44.5 % |
| Picture's share, styling a video | 10.0 % | 40.0 % |
| Picture's share, styling a photo | 50.2 % | 50.9 % |
| Lowest contrast, secondary text | 4.24 | 5.57 |
| Lowest contrast, muted text | 2.06 | 4.61 |
| Targets under 24 pt | 68 | 4 |
| Targets 24–27 pt | 165 | 189 |
| Pickers VoiceOver reads twice | 55 | 0 |
| Same name and identifier twice on one screen | 29 | 8 |
| Controls with no spoken name | 8 | 2 |
| Controls with no tooltip | 91 | 7 |
| Disabled controls that don't say why | 1 | 0 |

The last capture has 64 more screens, most with an edited clip on the timeline, which the first one never showed. They add 21 targets under 24 pt: title and moment bars 15–16 pt tall, effect chips 16 pt tall, and cut buttons 16 pt wide.
