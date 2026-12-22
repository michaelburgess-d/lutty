# Area F: accessibility, interaction consistency and the design system

Criteria: A1–A10, F1–F5, I1–I6, R2–R6, W1–W5, D1. Read-only review of `experiment/ux-overhaul` at `59dd486`, plus the captures in `.build/ux/before` and `.build/ux/before-projects`.

"Inferred" marks anything reasoned from code that needs a person at the Mac to confirm. Paths are under `Sources/` unless they start with `.build` or `Scripts`. "DS" means `Sources/LuttyDesignSystem/`.

## 1. Verdict

The foundations are better than most apps': there is one theme file, one tooltip system, one mode pill, and the crop overlay is a model of VoiceOver support. They fail in the shared parts, so each failure repeats everywhere: `muted` text fails contrast on every surface, there are four slider behaviours, custom context menus can't be opened by keyboard or VoiceOver, and errors arrive as untyped grey status text. The key monitor also takes Space and the arrows before a focused control can use them. **The change that helps most is one slider interaction shared by `LuttySlider`, `LuttyInlineSliderRow` and `LuttyScrubberPill`**, because it corrects about 125 controls. Separately, one privacy defect should be fixed first: every new project exports GPS location by default (F1).

## 2. Findings

| ID | Title | Severity | Criteria | Size | Places one fix corrects |
|---|---|---|---|---|---|
| F1 | New projects export GPS location by default | Major | R2, W4 | S | Files, Carousel, Sets, Batch |
| F2 | Sliders behave four different ways | Major | I1, I3, A7 | L | ~125 controls |
| F3 | The key monitor takes Space and arrows from the focused control | Major | A7 | M | 19 focusable controls and custom buttons |
| F4 | `muted` text fails contrast everywhere | Major | A1 | S | 37 uses in 13 files |
| F5 | Custom context menus can't be opened by keyboard or VoiceOver | Major | A7, I5 | M | 10 menus |
| F6 | Errors are raw system text in an untyped status line | Major | R2, F5, A9 | L | ~245 candidate sites |
| F7 | Status, undo and banners aren't announced | Major | A7, F5 | M | Every status message and banner |
| F8 | Scrolling the inspector changes values | Major | I1, I2 | S | 17 pills, 23 slider rows |
| F9 | Timeline trims and ramp points can only be dragged | Major | A7, A3 | L | 9 drag surfaces |
| F10 | White text on red and tinted main buttons fails contrast | Major | A1 | S | 4 headers and every tinted button |
| F11 | Reset, dismiss and badge targets are under 24 pt | Major | A3 | M | Every slider and section reset |
| F12 | Focus is invisible or inconsistent | Major | A7 | M | 7 shared controls |
| F13 | The colour wheel is pointer-only, and resetting it adds a stray undo step | Major | A7, I1, I2 | M | 1 shared control |
| F14 | Information set below 11 pt | Major | A4 | M | ~75 text uses |
| F15 | Text dimmed with opacity fails contrast | Minor | A1 | S | ~12 failing sites |
| F16 | Reduce Motion is ignored by 17 animations | Minor | A8 | S | 17 sites |
| F17 | Two banner designs, and many banners can't be dismissed | Minor | I3, R4 | M | 3 components |
| F18 | Disabled controls without a reason, and unreadable disabled main buttons | Minor | R3, A1 | M | Pickers and every main action |
| F19 | VoiceOver meets pickers twice and hears doubled names | Minor | A5, A10 | S | Every `LuttyPicker` and `LuttySlider` |
| F20 | Tooltips never tell VoiceOver the shortcut | Minor | D1, W4 | S | 746 tooltips |
| F21 | State carried mainly by colour | Minor | A9 | M | Segments, tiles, swatches, timeline |
| F22 | Colours bypass the theme | Minor | I4 | M | ~45 sites |
| F23 | Escape doesn't leave Cull or a drilled mask; Tab is taken in Composite | Minor | A7, R6 | S | 3 modes |
| F24 | Style tiles: no preview on focus, and Stack is hover-only | Minor | A7, I5, I6 | M | All style tiles |
| F25 | Buttons and labels that don't say what they do | Minor | W1, W2, W3 | S | ~12 strings |
| F26 | Ambiguous repeated names | Minor | A10 | S | 4 groups |
| F27 | Status tints fail as text on their own pills | Minor | A1 | S | `LuttyStatusPill` |
| F28 | Raw `Slider` copies outside the design system | Minor | I1, I2, I3 | M | 8 sites |
| F29 | Checkboxes: small target, no hover, no disabled look | Minor | A3, F1 | S | Every checkbox |
| F30 | Two tooltip systems | Polish | W4, I3 | M | 270 `.help(` against 746 |
| F31 | Hand-made close buttons | Polish | I3, A3 | M | ~27 sites |
| F32 | Shrinking text drops below the size floor | Polish | A4 | S | 31 uses |

### F1 · New projects export GPS location by default
**Evidence.** `LuttyProject/ProjectExportConfiguration.swift:68` defaults `stripGPS` to `false`. Opening any project then runs `exportLocation = !settings.stripGPS` (`LuttyApp/Project/WorkspaceProject.swift:1604`, called at `:410`), and does the same for carousels at `:1605`. This overrides the preset, which defaults to leaving location out for everything but four master formats (`LuttyCore/ExportPresetCatalog.swift:157`, `:506`, `:522`, `:538`, `:656`). In `before/shots/video-export-carousel-export--expanded-p2.png` a fresh project shows **Include Location (GPS)** ticked. The checkbox's own tooltip says "Off by default for social privacy" (`LuttyApp/ExportPanel.swift:649`). The Files tab is also ticked, with Instagram Feed chosen (`before/ax/video-export--expanded-p2.txt:93`).
**Why it matters.** People post their home coordinates without choosing to, and the tooltip tells them the opposite.
**Fix.** Make the configuration's default `stripGPS: true`. For a configuration that has never been saved, take the value from the active preset. Existing projects have `false` stored whether or not anyone chose it, so treat a stored `false` with a social preset as unset once, and say so in the changelog. `LuttyCLI/ProjectCommands.swift:972` reads the same setting, so the CLI changes too. Add a test: new project + Instagram Feed → location is off.
**Risk.** Exports for people who relied on location being kept will change. High Definition and archival presets keep it.

### F2 · Sliders behave four different ways
**Evidence.** All in DS unless stated.

| | `LuttySlider` | `LuttyInlineSliderRow` | `LuttyScrubberPill` | `LuttyColourWheel` |
|---|---|---|---|---|
| Used | ~88 references, 24 files | 23, 10 files | 17 | 1 |
| Fine adjustment | None | ⌥ only, 0.1× | ⌥, 0.25×, value jumps if pressed mid-drag | 0.3×, jumps |
| Typed value | No | Double-click the readout only | No | No |
| Double-click reset | No, ↺ button only | Yes | Yes | Yes |
| Arrow keys | System default | Yes, ⇧ for ×10 | Written again at each call site | No |

Sources: `LuttySliders.swift:33-130`, `:170-720`; `LuttySpatialControls.swift:108-370`, `:375-560`. Pill arrow keys are duplicated at `LuttyApp/PictureAdjustmentControls.swift:364` and `TonalRGBControls.swift:179`. `LuttyApp/PicturePanel.swift:947` and `StabilisationControls.swift:487` patch arrows onto `LuttySlider` by hand. Invalid typed text is dropped silently (`LuttySliders.swift`, the `.invalid: break` case near `:688`). Three of the designs are visible at once across `before/shots/video-looks--expanded-p2.png`, `video-video-audio…--expanded-p1.png` and `video-settings--expanded-p2.png`.
**Why it matters.** What a person learns on Exposure doesn't work on Straighten. Nobody can type a value from the keyboard.
**Fix.** Add `LuttyValueInteraction` to DS, extracted from `LuttyInlineSliderRow`, which already has the relative drag mapper. It owns:
- drag, with ⌥ or ⇧ giving 0.1× measured from the moment the key goes down;
- double-click to reset;
- arrows for one step, ⇧ arrows for ten, Home and End for the limits;
- Return, or a digit, to open the value field; Return commits and Escape cancels;
- an invalid entry keeps the field open and says "Enter a number from −100 to 100";
- one `onEditingChanged(true/false)` pair per gesture, including keyboard and VoiceOver steps.

All three controls keep their look and use it. Delete the hand-written key handlers.
**Risk.** ⇧+arrow is ×10 today while ⇧+drag becomes fine. That matches I1, but state it in the tooltip. Test undo grouping.

### F3 · The key monitor takes Space and arrows from the focused control
**Evidence.** `WorkspaceShortcuts.handleKey` sees keys before SwiftUI. `ShortcutRouter.swift:35` lets a focused control keep Space, Return and arrows only when the first responder is an `NSControl`. SwiftUI `.focusable()` views and custom-styled buttons aren't (inferred). The code already carries four special cases for this: `shotMarkerFocused`, `momentMarkerFocused`, `styleLayerRowFocused` and `matchWipeHandleFocused` (`WorkspaceShortcuts.swift:92-104`). Everything else that is focusable has no exemption. Examples:
- Style tiles handle Space (`StyleTile.swift:179`), but Space is Play/Pause on any clip.
- The Compare control handles Space (`PreviewOverlays.swift:910`), with the same clash.
- While cropping, arrows move the crop rather than a focused custom slider row.
- On Media, arrows change file whatever has focus.

**Why it matters.** With Full Keyboard Access, pressing Space on a focused button may play the video instead (inferred). That blocks keyboard-only use of video projects.
**Fix.** Give focus first refusal. Add a DS modifier, `.luttyOwnsKeys([.space, .return, .arrows])`, which publishes the focused view's keys to a small `KeyFocusRegistry`. `ShortcutRouter.match` returns nil for those keys, unmodified or with ⇧. Apply it inside the shared slider, tile, button and segment components, then remove the four special cases. When Full Keyboard Access is on, always leave unmodified Space to the focused control.
**Risk.** Medium. After clicking a slider, Space would stop playing the clip. So leave Space out of the set for sliders, and claim it only for things that are pressed.

### F4 · `muted` text fails contrast everywhere
**Evidence.** `LuttyTheme.swift` sets `muted` to `#666C7A` in every theme. It measures 2.06–3.87 : 1. Visible in `before/shots/video-looks--expanded-p2.png`, where "0.0 EV" and every "0%" nearly vanish, and in the "1 REEL / 1 VIDEO / ON AIR" labels in `before-projects/shots/hub-left.png`. Uses include pill readouts (`LuttySpatialControls.swift:201`), hints (`VideoEditPanel.swift:815`), menu-bar text (`MenuBarPopoverView.swift`, 11 uses) and Find Frames (14 uses).
**Fix.** Make `muted` and `secondary` depend on the surface theme through `surfaceColor(obsidian:graphite:)`. `ux_audit.py` already reads that form. Neon and Near Black share the obsidian surfaces, so one column covers both.

| Token | canvas | chrome | panel | surface | elevated | popover |
|---|---|---|---|---|---|---|
| muted now, Neon and Near Black | 3.87 | 3.74 | 3.61 | 3.34 | 2.98 | 2.69 |
| **muted `#8E94A3`**, Neon and Near Black | 6.71 | 6.48 | 6.26 | 5.78 | 5.17 | 4.66 |
| muted now, Graphite | 3.56 | 3.34 | 3.09 | 2.73 | 2.33 | 2.06 |
| **muted `#A2A9BA`**, Graphite | 7.95 | 7.47 | 6.92 | 6.10 | 5.20 | 4.61 |
| secondary now `#9CA2B0`, Neon and Near Black | 7.96 | 7.69 | 7.43 | 6.86 | 6.13 | 5.53 |
| **secondary `#A9AFBC`**, Neon and Near Black | 9.26 | 8.94 | 8.64 | 7.98 | 7.13 | 6.43 |
| secondary now `#9CA2B0`, Graphite | 7.32 | 6.87 | 6.36 | 5.61 | 4.79 | **4.24** |
| **secondary `#B4BAC6`**, Graphite | 9.61 | 9.03 | 8.36 | 7.37 | 6.29 | 5.57 |

`secondary` has to rise too, or the two become indistinguishable. Primary already passes 7 : 1 everywhere (lowest is 9.61). One more token fails: the Graphite accent `#72A6FF` on popover, at 4.45. `#82B0FF` gives 8.56, 8.04, 7.45, 6.56, 5.60 and 4.96 in the same column order.
Add a unit test that computes every text token on every surface.
**Risk.** Low. The interface gets slightly brighter. This amends DESIGN-GUIDE §2.2; see "Proposed guide amendments".

### F5 · Custom context menus can't be opened by keyboard or VoiceOver
**Evidence.** The `luttyContextMenu` overlay is hidden from accessibility, and nothing in `Sources` implements "Show Menu" (`DS/LuttyNativeMenu.swift`, end of file). Ten menus use it: `NLETransitionAndBadges.swift:119`, `StyleLayerControls.swift:410`, `NLETimelineLayoutAndScroll.swift:254`, `MediaSelector.swift:1193` and `:1344`, `RecordLayoutEditorCanvas.swift:615`, `StyleTile.swift:137`, `CompositeTimeline.swift:475`, `WorkflowNodeCanvas.swift:788` and `:1533`.
**Fix.** Inside the modifier, add `.accessibilityAction(named: "Show Menu")`, which pops up the same `NSMenu` under the element. Also open it with ⌃Return when the view has focus. Then check that each menu's commands exist somewhere visible (I5). The timecode menu is fine, because Go to Time… is also in the menu bar and the palette.
**Risk.** Low.

### F6 · Errors are raw system text in an untyped status line
**Evidence.** `workspace.status` is a plain string (`Workspace.swift:1589`) shown in the tray's centre. It has no severity, icon or action, so a failure looks like information. Many sites assign `error.localizedDescription` alone: `Workspace.swift:2965`, `:3219`; `WorkspaceLoading.swift:498`, `:1198`, `:1383`; `WorkspaceMoments.swift:132-177`; `WorkspaceExport.swift:80`, `:588`, `:630`, `:1441`; `WorkspaceProfileAndNotes.swift:274`, `:291`, `:381`; `EditClipboard.swift:213-359`; `RecipeControls.swift:241-286`; `AutomationWorkspace.swift:516`, `:742`, `:774`, `:957`, `:971`, `:1010`. A search for the pattern gives 245 hits; not all of them reach people. The right pattern already exists at `WorkspaceAudioMatch.swift:324-326`: "Couldn't … Nothing was changed. …".
**Fix.** Add one entry point:
```swift
func report(_ error: Error, doing: String, unaffected: String, next: LuttyRemedy?)
```
It shows "Couldn't {doing}. {unaffected}. {plain reason}" as a `LuttyNotice` with error severity, an icon, an optional button and an announcement. Technical text goes behind **Details** in Activity. Convert the sites above first, then the rest.
**Risk.** Wording work across many files. The type change is small.

### F7 · Status, undo and banners aren't announced
**Evidence.** `reportWorkflowStatus` only sets a string (`WorkspaceEditing.swift:657`), and `setHistoryNotice` does the same (`:382-385`). So ⌘Z says nothing to a VoiceOver user. `LuttyBanner`, `LuttyErrorBanner` and `LuttyStaleBanner` don't announce when they appear (`DS/StateBanners.swift`). The slider limit cue is visual only. Elsewhere 44 announcements are posted by hand.
**Fix.** Add `LuttyAnnouncer.say(_:priority:)` to DS, with a 300 ms merge window. Call it from the status setter, from `setHistoryNotice` ("Undid Exposure"), and from the banners' `onAppear` for warnings and errors. Move the 44 hand-written posts onto it over time.
**Risk.** Too much speech. Progress text should announce only at the start and end.

### F8 · Scrolling the inspector changes values
**Evidence.** `LuttyScrubberPill` captures every click of an ordinary mouse wheel (`LuttySpatialControls.swift`, `discreteWheel`, near `:85`). `LuttyInlineSliderRow` captures a scroll that starts over its track, vertical included (`LuttySliders.swift:775-830`). DESIGN-GUIDE §5.5 asks for scroll nudging "without hijacking". The Adjustments grid fills the width of the panel, so the pointer is nearly always over a pill (`before/shots/video-looks--expanded-p2.png`).
**Why it matters.** Someone scrolling down to Detail silently changes Contrast.
**Fix.** Vertical scrolling always scrolls the panel. Values change with horizontal scrolling, or vertical scrolling with ⌥ held, or when the control already has focus. Do it once in the shared interaction from F2.
**Risk.** Low. It removes a shortcut some people may use, so mention it in the changelog.

### F9 · Timeline trims and ramp points can only be dragged
**Evidence.**
- Shot trim handles are 8 pt wide. They have a spoken name but no adjustable action and no focus (`NLEVideoLaneView.swift:1217-1267`).
- Overlay edge handles are 6 pt with no name at all (`NLEOverlayAndAudioLanes.swift:297-325`).
- Transition length is a 6 pt strip with no name (`NLETransitionAndBadges.swift:167-193`).
- Text keyframes can be selected but not moved (`NLEOverlayAndAudioLanes.swift:119-131`).
- Reordering tells VoiceOver to "Drag horizontally" (`NLEVideoLaneView.swift:510`). The reel also has Move Shot Earlier and Later buttons (`UnifyTimeline.swift:599`, `:610`), so only the hint is wrong: point it at them.
- Speed ramp points are 10 pt with no adjustable action, and points can only be added by clicking (`SegmentSpeedPopover.swift:717-760`).
- Composite source sync offset (`CompositeTimeline.swift:679`), waveform scrubbing in Record Review (`RecordReview.swift:196`) and resize handles on canvases (`LuttyResizeHandles`, 18 pt, no keyboard) are drag-only.
- The timeline ruler speaks its value but can't be adjusted (`NLETimelineRuler.swift:134-137`).

**Why it matters.** Trimming is a core video task. No keyboard command for it was found in `Shortcuts.swift`.
**Fix.**
1. Add **Trim Start to Playhead** and **Trim End to Playhead** commands (suggested `⌥[` and `⌥]`) to the menus, palette, CLI and Automation.
2. Add a DS modifier, `.luttyDragHandle(name:value:step:onStep:)`. It gives any handle a 24 pt hit area, a name, a spoken value, an adjustable action, focus and arrow keys. Apply it to the surfaces above.
3. Widen handles inward only where the clip is wide enough, so short clips can still be clicked.

**Risk.** Medium. Larger handles overlap on short clips.

### F10 · White text on red and tinted main buttons fails contrast
**Evidence.** `LuttyButtonStyle(tint:)` and `PrimaryActionHeader.prominentTint` force white text (`DS/EditorControls.swift:55`, `DS/PrimaryActionHeader.swift:197-203`). Used for Record (`RecordPanel.swift:242`), Off Air (`StreamPanel.swift:350`) and Cancel Export (`CompositePanel.swift:29`, `CompositeExportView.swift:34`).

| Text on tint | Neon | Near Black | Graphite |
|---|---|---|---|
| White on `live` | 3.48 | 3.91 | 3.47 |
| **`accentInk` on `live`** | 5.40 | 4.83 | 5.45 |
| White on `error` | 2.99 | 3.06 | 2.66 |
| **`accentInk` on `error`** | 6.29 | 6.19 | 7.11 |

**Fix.** Use `accentInk` for text and icons on every tinted main button, as untinted ones already do. The shortcut hint, now white at 72 %, becomes `accentInk` too. If the owner prefers white on red, add a `liveFill` token of `#D92B45`: white on it is 4.79.
**Risk.** Low. Dark text on red is a visible change.

### F11 · Reset, dismiss and badge targets are under 24 pt
**Evidence.** From `ux_audit.py`, after removing false hits: slider resets 17×19 to 22×24, "Dismiss timeline tip" 16×16 (`NLEVideoLaneView.swift:391`), Previous/Next File 21×30, "Select: …" badges 21×21, "Reveal Current" 113×18, "Inline Enhance Steps" 51×14, "Show all N effects" 44–91×14–16, search clear 20×20. Constantly used controls under 28 pt: Play 26×26, Undo and Redo 24×24, status toggles 24×24, timeline tools 26×24.
**Fix.** In DS, give `LuttyResetButton` and `sliderReset` a 24×24 minimum hit area. Do the same for `LuttyDisclosure`'s reset and compare buttons (near `:210`) and `LuttySearchField`'s clear button. The glyphs keep their size. Then fix the named sites. Take Play, Undo and Redo to 28×28.
**Risk.** Low. Slider readouts lose up to 7 pt of width.

### F12 · Focus is invisible or inconsistent
**Evidence.** DESIGN-GUIDE §4 specifies a neutral 1.5 pt ring. Only `LuttyScrubberPill` draws it, and only with Full Keyboard Access on, although clicking also focuses the pill and arrows then work. `LuttyInlineSliderRow` shows focus as a coloured title (`LuttySliders.swift:311`). The reel timeline draws an accent ring around the whole lane (`UnifyTimeline.swift:528-534`, visible in `before-projects/shots/project-reel-compose.png`). `LuttyListRow`, `LuttyRailCell`, `TrayIconButton`, `LargeIconButton`, `LuttyToggleStyle`, `LuttyLinkButtonStyle` and `LuttyPicker` don't follow the focus rule the other controls use.
**Fix.** Add `.luttyFocusRing(_ focused: Bool, cornerRadius:)` to DS: 1.5 pt, primary at 65 %, which measures 5.12–7.61 on every surface. Show it whenever a control that takes keys has focus. Apply it in the shared components and in the reel timeline.
**Risk.** Low. A ring after a click is new, so limit it to controls whose keys work.

### F13 · The colour wheel is pointer-only, and resetting it adds a stray undo step
**Evidence.** `LuttySpatialControls.swift:375-560` has no focus, keys or adjustable action. The R, G and B pills are a partial alternative. Its drag starts at zero distance, so the first click of a double-click moves the puck and commits. Undoing the reset then lands on an accidental tint.
**Fix.** Start the drag at 2 pt, and treat a single click as "move here" only after the double-click interval. Make it focusable: arrows move the puck 1 %, ⇧ 10 %, Delete resets. Add spoken "Warmer, Cooler, Greener, Pinker" actions and speak the value as hue and strength.
**Risk.** Low.

### F14 · Information set below 11 pt
**Evidence.** `microFont` is 10 pt and `miniGlyphFont` 8.5 pt. They appear on about 180 lines, and about 75 of those are words. Examples: style qualifiers (`StyleTile.swift:311`), "Scroll over speed area to adjust" (`VideoEditPanel.swift:813`, `SegmentSpeedPopover.swift:337`), Find Frames values (`FrameFinderInspector.swift:1574-1840`), Composite track labels (`CompositeTimeline.swift:368-910`), workflow node status (`WorkflowNodeCanvas.swift:749-1770`) and menu-bar rows (`MenuBarPopoverView.swift:406-1272`).
**Fix.** Set `microFont` to 11 pt. Add `eyebrowFont` (10 pt) for uppercase group labels only. Allow `miniGlyphFont` on images only, and add a rule to `Scripts/dev check` that rejects either small font on a `Text`.
**Risk.** Medium. Dense canvases may truncate, so check the workflow nodes and Composite timeline by capture.

### F15 · Text dimmed with opacity fails contrast
**Evidence.** Current ratios on panel (Neon and Near Black / Graphite):

| Style | Ratio | Sites |
|---|---|---|
| `secondary` 65 % | 3.78 / 3.49 | "No timed text" `SegmentSpeedPopover.swift:264`, `:874`; `VideoEditPanel.swift:975`; `WorkspaceTray.swift:364`; `UnifyBrowser.swift:482` |
| `secondary` 60 % | 3.41 / 3.19 | `MultiPreview.swift:401` |
| `secondary` 50 % | 2.72 / 2.63 | `StreamPanel.swift:534`, `:580`; `UnifyBrowser.swift:468` |
| `secondary` 45 % | ~2.4 | `UnifyBrowser.swift:456` |
| `primary` 45 % | 4.13 / 4.00 | `DeveloperLabels.swift:59` |

`LuttyChromeKit.swift:233` uses 85 %, which fails only on Graphite's surface level (4.48). Some of these may be decorative glyphs; each needs a look when fixed.
**Fix.** Replace with `muted` once F4 lands. Even with the new `secondary`, 65 % gives 4.24 and 4.35 on panel, so remove the opacity rather than tune it. Add a static check for `.secondary.opacity(` and `.muted.opacity(` on text.

### F16 · Reduce Motion is ignored by 17 animations
**Evidence.** None of these files mentions Reduce Motion: `LuttyDisclosure.swift:316`, `:339` (every section); `MediaSelector.swift:417`, `:1529`; `WorkspacePane.swift:204`; `TutorialViews.swift:305`; `BatchAudioMatchSheet.swift:296`; `BackgroundJobsTray.swift:407`, `:464`; `MenuBarPopoverView.swift:81`, `:88` (an endless pulse), `:308`, `:765`, `:1005`; `FrameFinderInspector.swift:1882`; `ModelsSettingsView.swift:446`, `:796`. Fades at `PaletteJump.swift:234`, `:494` and `ModelDownloadViews.swift:455` are acceptable, and level meters are essential.
**Fix.** Add `luttyWithAnimation(_:_:)` to DS. It reads the system setting and runs the change without animation when it is on. Replace the 17 calls. With Reduce Motion on, the menu-bar pulse becomes a steady dot. Add a static check for bare `withAnimation(`.

### F17 · Two banner designs, and many banners can't be dismissed
**Evidence.** `LuttyBanner` is a quiet surface with a 3 pt bar. `LuttyErrorBanner` and `LuttyStaleBanner` are tinted, outlined boxes with no way to dismiss them (`DS/StateBanners.swift:253` on), against DESIGN-GUIDE §1. `LuttyStaleBanner` and `UndoNoticeBanner` use an accent-filled button, so a second main action competes with the tab's own. About 75 banners exist, and about 15 sites pass a dismiss action.
**Fix.** Fold all three into `LuttyBanner(severity:remedy:dismissal:)`. `dismissal` is required: `.dismiss(key:)` is remembered, and `.whileTrue(reason)` is for conditions that clear themselves. The compiler then finds every banner. Banner buttons are always quiet.
**Risk.** R4 says 100 % can be dismissed. A blocking condition shouldn't be hideable, so the criterion should allow banners that clear themselves.

### F18 · Disabled controls without a reason, and unreadable disabled main buttons
**Evidence.**
- Audio **Target** is dimmed when Normalise Loudness is off, with no reason (`AudioPanel.swift:285`; seen in `before/shots/video-video-audio…--expanded-p1.png`).
- Settings **Grid share** likewise (`SettingsInterfaceSection.swift:329`; `video-settings--expanded-p2.png`).
- `LuttyPicker`, `LuttyTitleMenu` and `LuttyIconMenu` have no way to state a reason.
- Out-of-range speed presets are disabled while their tooltip still says "Set constant shot speed" (`SegmentSpeedPopover.swift:308-314`).
- Disabled main buttons are dimmed as a whole, so "Export Composite", "Export Reel" and "Enhance" read at about 2.5–2.8 : 1 (`project-composite-compose.png`, `project-reel-compose.png`, `video-batch.png`). WCAG exempts disabled controls, but people still need to read what they can't do yet.

**Fix.** Add `disabledReason: String?` to the shared controls. It disables, dims, replaces the tooltip and sets the VoiceOver hint in one step. Text: "Turn on Normalise Loudness to choose a target." and "Choose the Grid media selector to set its share." Give disabled main buttons an `elevated` fill with `secondary` text: 7.13 on obsidian and 6.29 on Graphite with the F4 values.

### F19 · VoiceOver meets pickers twice and hears doubled names
**Evidence.** Each `LuttyPicker` appears as two menu buttons with the same name, one for the words and one for the arrows ("Save to" ×2 in 12 states). `LuttySlider` joins its title and accessibility title: "Scale, Clip motion scale" (`LuttySliders.swift:33-130`). Search fields have no spoken name: Styles, Media and Settings (`before/ax`). In `TonalRGBControls`, "selected" is spoken twice, and a button reading "Reset All" is spoken as "Reset This Range".
**Fix.** In DS: hide the picker's arrows and combine its label; use one name in `LuttySlider`; add `.accessibilityLabel(placeholder)` in `LuttySearchField` (corrects 11 fields); drop the extra "selected" value; make the RGB button's spoken and visible names match, as "Reset All Ranges" or "Reset Shadows".

### F20 · Tooltips never tell VoiceOver the shortcut
**Evidence.** `optionTooltip` passes only the detail to accessibility (`DS/OptionTooltip.swift`). Text is capped at three lines, and slider tooltips are longer ("Drag or scroll pill (⌥ fine) · Arrow keys: 1% · Double-click resets.", `PictureAdjustmentControls.swift:387-399`). By default tooltips fade after 3 seconds (`video-settings--expanded-p2.png`).
**Fix.** Append the shortcut in words ("Shortcut: Shift B") to the hint. Move the repeated drag/arrow/reset sentence into Help, since F2 makes it true of every slider. WCAG 1.4.13 wants hover text to stay until dismissed, so default to staying while the pointer rests.
**Risk.** The 3-second default was a deliberate choice recorded in `Docs/OPEN_ISSUES.md:122`, so the owner should decide that part.

### F21 · State carried mainly by colour
**Evidence.**
- A selected segment differs by a 1.08–1.30 : 1 fill step on obsidian, weight and text colour.
- A selected style tile's outline changes colour, plus 0.5–1 pt of width; swatches are the same.
- Single-lane timeline sections show selected, retimed and normal as 85, 52 and 36 % of one blue (`TimelineEditor.swift:120-125`).
- Workflow ports differ by hue alone apart from labels when there are several (`WorkflowNodeCanvas.swift:1168-1180`).
- The unsaved project marker is an amber dot, visible in most captures. Not checked for a spoken value.

Eleven files read the Differentiate Without Colour setting; these don't.
**Fix.** Put the 2 pt underline already used by tabs and by the Settings segments on the shared segment control at all times, not only under the setting. Add a tick to selected tiles and swatches when either setting is on. Give selected timeline sections a 2 pt primary outline.

### F22 · Colours bypass the theme
**Evidence.** System accent: `MediaSelector.swift:985`, `CropOverlay.swift:349`, `TimelineEditor.swift:124`. These follow the person's macOS accent, so a pink system accent gives pink timeline sections. Raw `Color.` hues: 23 lines, including `SmartMaskOverlay.swift:829-866`, `CropOverlay.swift:357-376`, `CanvasModeBar.swift:271`, `TutorialViews.swift:959-1181`, `CompositeTimeline.swift:493-511`, `TimelineEditor.swift:930-1053`, `RecordReview.swift:175`, `:435`. Raw `.orange`, `.red` or `.yellow` text: 23 lines, including `RecordControlStrip.swift:97`, `:108` and `AdjustmentBrushSheets.swift:125-384`.
**Fix.** Use `LuttyTheme.accent`, `warning`, `error` and `live`. Add `guide` (cyan, over pictures) and `marker` (yellow) for overlays that must stand out from the picture. Extend `theme_literals` to catch `Color.<hue>`, `.foregroundStyle(.<hue>)` and `Color.accentColor`, which it misses today.

### F23 · Escape doesn't leave Cull or a drilled mask; Tab is taken in Composite
**Evidence.** The Escape chain (`WorkspaceShortcuts.swift:122-203`) has no case for Cull mode or for `stylesDrilledMaskID`. Cull is entered with ⌥C and leaves by ⌥C or its tab. In `before/shots/video-media-cull….png` the picture shows the marking buttons with no way out beside them. While a composite plays, Tab changes the programme's focus instead of moving keyboard focus (`WorkspaceShortcuts.swift:248-262`), so a keyboard user can't reach a control during playback. `N` already does the same job.
**Fix.** Add both cases at the end of the chain, after brushes and pickers, so Escape steps out one level at a time. Add **Done (Esc)** to the Cull bar. With Full Keyboard Access on, leave Tab alone in Composite.

### F24 · Style tiles: no preview on focus, and Stack is hover-only
**Evidence.** `HoverPreviewScheduler`'s documentation promises previews on hover and focus, but `StyleTile.swift:178-183` handles only activation. **+ Stack** appears only under the pointer. VoiceOver has an action for it; the keyboard has none.
**Fix.** Start the preview after the same delay when a tile gains focus, and restore on blur. Show **+ Stack** on focus, and accept ⇧Return. Teach it in the tile's tooltip.

### F25 · Buttons and labels that don't say what they do

| Now | Change to | Where |
|---|---|---|
| **On Air** / **Off Air** as buttons, above a card reading "Off Air" (`project-stream.png`) | **Go On Air** / **Go Off Air** | `StreamPanel.swift:346`, `MenuBarPopoverView.swift:538` |
| Export Carousel (1 Slides) | Export Carousel (1 Slide) | seen in `video-export-carousel-export--expanded-p2.png`; also check `WorkspaceExport.swift:2176` |
| Show all 1 effects | Show 1 effect | `NLEVideoLaneView.swift:1144` |
| Write caption .txt sidecar | Save caption as a text file | `ExportPanel.swift`; tooltip has "UTF-8 \<stem>.txt sidecar" |
| Phone & Photos Handoff | Photos and Phone | Post Notes |
| Rolling period, "source-over", "Depth Anything V2 map with no recomputation" | Describe the result | tooltips in `before/ax` |
| "Auto" alone | Auto Adjust, or what it sets | `FrameTreatmentControls.swift:30`, `:84`; `StyleAuto.swift:16-18` |
| Auto Color | Auto Colour | `StyleAuto.swift:16-18` |
| Input Style | Input Profile | `StyleLUT.swift:402`, `StyleLUTAnalysis.swift:158-171` |
| Style Controls, Log Rendering in undo names | Adjustments, Input Profile | `EditHistory.swift:59`, `:101` |
| "Analysing 6 of 6…" underlined like a link (`project-reel-compose.png`) | Plain text unless it opens something | `PrimaryActionHeader` blocked reason |

Check first whether the `EditHistory` strings are stored as keys. Most of the 53 glossary warnings are CLI flags and messages, not the interface.

### F26 · Ambiguous repeated names
**Evidence.** Cloud AI has two "Choose Models" and two "Refresh Models", for video and for images. Cull has two "All". Every join in a reel is "Dissolve transition". Library files appear as both tile and row with the same name.
**Fix.** "Choose Video Models" and "Choose Image Models"; "All Marks" and "All Files"; "Dissolve between Lavender and Pacific Ocean, 0.8 seconds". Make the library badge part of its tile.

### F27 · Status tints fail as text on their own pills
**Evidence.** `LuttyStatusPill` writes the tint on 14 % of itself. `live` on panel, surface and elevated: Neon 4.77, 4.37, 3.93; Near Black 4.26, 3.89, 3.48; Graphite 3.99, 3.52, 3.06. `error` on elevated: 4.36, 4.21, 3.71. On Graphite elevated, the accent is 3.95 and looks 3.93.
**Fix.** Write pill text in `primary` and keep the tint for the icon, dot and fill. On `live` and `error` fills, primary measures at least 8.7 up to elevated and 7.9 on popover. The icon also stops colour being the only signal.

### F28 · Raw `Slider` copies outside the design system
**Evidence.** `DepthEffectsControls.swift:232`, `SegmentSpeedPopover.swift:319`, `VideoEditPanel.swift:795`, `CarouselExportControls.swift:143`, `:269`, `ReelExportView.swift:768`, `ReelCoverControls.swift:134`, `RecordReview.swift:291`. Matte border sets no spoken value (`CarouselExportControls.swift:269`). The alignment sliders at `CarouselExportControls.swift:143` and `ReelExportView.swift:768` don't report when editing starts and ends. The speed slider exists twice, line for line.
**Fix.** After F2, replace all eight. Add a logarithmic scale option for speed, and share one `SpeedSlider`.

### F29 · Checkboxes: small target, no hover, no disabled look
**Evidence.** `LuttyToggleStyle` is as tall as its text, 15–17 pt in the captures. It has no hover or disabled state of its own.
**Fix.** In DS: `minHeight: 24`, a `surface` fill on hover, `disabledOpacity` when disabled.

### F30 · Two tooltip systems
270 `.help(` calls sit beside 746 `.optionTooltip(`. Native ones have a different look and delay, and ignore the Tooltips setting. Section headers use both (`LuttyDisclosure`). Make `optionTooltip` the default and allow `.help` only where the custom one can't attach (canvas overlays, menus).

### F31 · Hand-made close buttons
About 27 places draw their own ×, from 16×16 to 24×24, in different colours. Add `LuttyCloseButton(label:)`: 24×24, `secondary`, a tooltip and a spoken name such as "Dismiss tip". This also corrects several F11 targets.

### F32 · Shrinking text drops below the size floor
31 `minimumScaleFactor` uses go as low as 0.7 (`TextPanel.swift:773`, `PicturePanel.swift:467`, `TimelineEditor.swift:49`). An 11 pt label at 0.7 is 7.7 pt. Use truncation with the full text in the tooltip, two lines, or a limit of `11 / size`.

### Proposed guide amendments
DESIGN-GUIDE.md is locked, so these need the owner's approval.

| Rule | Change |
|---|---|
| §2.2 `muted` and `secondary` | The values in F4, separate for Graphite. This makes the open amendment in `Docs/UX-CRITERIA.md` concrete |
| §2.2 Graphite accent | `#82B0FF`, for popover text |
| Tinted main buttons | Dark text, not white (F10) |
| Status pills | Primary text, tint on icon and fill (F27) |
| §4 focus | One ring, shown whenever the control's keys work, not only under Full Keyboard Access |
| Type scale | 11 pt floor for words, with a 10 pt eyebrow exception (F14) |

I found no finding here that reverses a decision in `DECISIONS.md`.

### `ux_audit.py` and capture tool: false positives to fix
The latest run read 57 states and 627 controls.

| Rule | Hits | What is wrong | Fix |
|---|---|---|---|
| A5 | 23 | Only 3 are real (the search fields). 6 pt wide buttons are scroll bar parts, 16×16 are window buttons, and one 17×11 in Settings is probably a stepper or scroll part | Dump `AXSubrole`; skip children of `AXScrollBar` |
| A6 | 32 | Nearly all false: the dump reads the raw number, never `AXValueDescription`, where SwiftUI puts "0.0 dB" | Read `AXValueDescription` first in `lutty-ax.swift` |
| A3 | 172 under 24 pt | Pickers are measured by their words (17 pt) and arrows (7×10), not their 30 pt surface | Merge same-name neighbours and use the parent's frame |
| A10 | 18 | The same picker pairs. They are real for VoiceOver (F19), but one defect, not many | Report as one finding |
| W4, none | 137 | Section headers explain themselves; scroll bars; style tiles lose their hint to `accessibilityRepresentation` | Exempt `lutty.disclosure.*` and scroll bars |
| W4, repeats | 4 | Timeline shots and blocked-reason links are fine | Exempt `*.blockedReason` |
| R3 | 2 | Both are the audio Target picker: one real problem | Merge pairs |

- The photo pass didn't select the photo: `before.log` says "no \|Sony RX100 V · RAW\| thumbnail; using the current file". The backslashes suggest the pattern was escaped twice, so no photo states exist.
- `before/shots/tray-menus.png` is blank white.
- `Scripts/dev check` passes. Its seven accessibility candidates include two real problems (ramp points in F9, workflow canvas), and the six theme-literal candidates are computed sizes.

## 3. Structural proposals

**One value control.**
```
Straighten                         2.4°  ↺
━━━━━━━━━━━━━━━●━━━━━━━━━━━━━━━━━
drag · ⌥/⇧ fine · double-click reset · ← → step · Return types
```
Three looks (full width, inline, pill), one `LuttyValueInteraction` underneath. It delivers F2, F8 and most of F12, F13 and F28.

**One notice pipeline.**
```
report / notify ──► LuttyNotice(severity, title, detail, remedy, dismissal)
                      ├─ tray line, with an icon for its severity
                      ├─ banner, when it belongs to a section
                      ├─ Activity, with technical details
                      └─ VoiceOver announcement
```
It replaces the status string, the last-command notice, three banner types and 44 hand-written announcements (F6, F7, F17).

**Keys belong to focus first.**
```
key ► text field ► focused Lutty control's claimed keys ► mode (Esc) ► shortcuts
```
One registry replaces four flags and the `NSControl` test (F3, F12, F23).

**Suggested order:** F1; then F4, F10, F27, F29, F11, F16 and F19, which are small and in the design system; then F2 with F8; then F3, F5 and F12; then F6, F7 and F17; then the rest.

## 4. Keep

- **`CropOverlay`:** adjustable handles, named actions and spoken limits. It is the pattern for F9.
- **`CanvasModeBar`:** every mode using it shows its name, Done, Cancel and (Esc), and respects Reduce Motion and Increase Contrast.
- **Compare:** focusable, latches from the keyboard, announces, leaves on Escape and explains why it is disabled.
- **`UndoNoticeBanner`** and the moments lane, whose markers have keys, spoken values and move actions.
- **Confirmations:** all the alerts I read name what will be lost, use specific buttons ("Stop Recording and Quit") and offer Export First… before settings are reset. No R5 problem found in them.
- **Blocked-reason links** under main buttons ("Add at least one source — Open Sources").
- **Theme tokens and static checks.** They are why most of these fixes are single edits.

## 5. Not verified

- **States not seen:** all photo states (the pass failed), all tray popovers and menus (the pass was still running and its one image is blank), and any complex state such as active masks, brushes, dialogs, recording or on-air. The photo-only tools were judged from code.
- **Screenshots I opened:** 14 in all. Launch, Text, Cloud AI, Help, Effects, TouchUp and Frame I know only from their accessibility dumps and code.
- **Themes:** captures show one theme. Neon and Graphite results are computed from tokens, not seen.
- **Needs a person:** F3's effect on Space with Full Keyboard Access, real VoiceOver reading order, focus rings, the feel of F8 with a mouse wheel, Reduce Motion and Increase Contrast at runtime. The capture's window is never focused.
- **F2, I6:** I didn't trace each slider to the picture for live updates, or check every hover preview for a clean restore.
- **F3, F4 criteria** (progress, cancelling and blocking): only sampled, so there are no findings rather than a pass.
- **Counts:** the 245 error sites, ~75 small-text uses, ~75 banners and ~15 dismiss actions come from searches, not from reading each one.
- **Not read closely:** drag handling in `SmartMaskOverlay`, `StyleBrushCanvas`, `AudioTimeline` and `CompositeRegionsEditor`. They have no adjustable actions, but some may have numeric fields elsewhere.
