# C: looking at the picture and cutting video

Auditor area C. Read-only; no builds, tests or app launches. Line numbers are for commit `d11253b` (sources identical to `59dd486`). Uncommitted source changes appeared in this worktree while I was writing, including a delete-target type and a zoom-scale type; I did not review them, so check C1, C3, C15 and others against the live code before starting. Captures come from two runs: `ux/before` (1710 × 1073 pt window) and the later `ux/base` (1440 × 900 pt). Paths starting `shots/` are in `ux/before`; those starting `base/` are in `ux/base/shots`. Point sizes are measured from them.

## 1. Verdict

The timeline engine is sound: trims, rolls, gaps, freezes and retimed titles are handled carefully, and most edits announce themselves with ⌘Z. The interface in front of it is weaker. The picture is drawn small in a large black area, trimming is blind, and "what is selected" means different things to the canvas, the timeline, the inspector and the Delete key. An editor from Final Cut, Resolve or CapCut will hit wrong results within a minute: arrows do nothing, `.` trims instead of stepping, and Delete can remove a shot when a title is highlighted. **The change that would help most is one selection model: one thing is selected, Delete acts on it, and the inspector shows it.**

## Job traces

One step is a click, key, drag or typed entry. "First visit" means the tab's starting section is open (`LuttySectionRegistry.swift:500-515`). The captures collapse sections first, so their all-closed panels are not what a new person sees.

| Job | Steps today | Threshold | Result |
|---|---|---|---|
| Delete the end of a clip | Click ruler → `B` → `Delete` = **3**. The right-hand part is selected after a split (`WorkspacePlayback.swift:321`, `TimelineEdits.swift:838-867`) | T5 ≤ 3 | Pass |
| Delete the start | Click → `B` → click left part → `Delete` = **4** | T5 ≤ 3 | Fail by 1 |
| Delete a middle section | Click → `B` → click → `B` → click middle → `Delete` = **6** | T5 ≤ 3 | Fail; "trim to playhead" or a range is missing |
| Trim an end | **1** drag, with no moving edge or picture until release. Usually then 1–2 corrections | n/a | Works, but blind (C6) |
| Add a title and change its words, Text tab | Text tab → preset tile → type = **3**. Words are focused and selected (`WorkspaceEditing.swift:93-107`) | T6 ≤ 3 | Pass on first visit; **4** if Add Text is closed |
| Same, from the timeline `Aa` button on the Video tab | `Aa` → double-click title on canvas → (click in field, inferred) → type = **3–4** | T6 ≤ 3 | Borderline (C18) |
| Speed up a section already split | Click shot → `S` → preset = **3** | n/a | Good. The Speed button is greyed out until the shot is clicked, even with only one shot (C12) |
| Fix quiet speech | Video tab → Audio → tick Normalise Loudness = **3** on first visit. Adding Isolate Voice or Speech Clearer takes **2** more each (open section, press) | n/a | Fine for a whole clip. Impossible for one quiet shot (C20) |

## What an experienced editor expects

| Action | Final Cut / Resolve / CapCut habit | Lutty |
|---|---|---|
| `←` `→` | Step one frame | Nothing on Video, Text or Audio (previous/next media on the Media tab only) |
| `↑` `↓` | Previous / next edit | No such command |
| `Home` / `End` | Start / end | Nothing, though the tooltip promises Home |
| `,` `.` | Nudge, or frame step | Frame step, **except** when a shot is selected, when they trim its end |
| `⌘B` or `⌘\` | Split | `B` only. In Final Cut and Resolve, `B` picks the blade tool |
| Trim to playhead | `⌥[` `⌥]`, `Q` `W` in CapCut | None |
| `I` / `O` | Mark a range | None |
| `N` | Snapping on/off | Only in the gear menu and palette |
| `⌘+` `⌘−` `⇧Z` | Timeline zoom, fit | Buttons, gear menu and palette only |
| Drag a clip edge | Edge moves and the viewer shows the new frame | Only a text tooltip changes |
| Delete on a transition | Removes the transition, keeps the cut | Removes the cut, or refuses |
| Click the timecode | Type a time | Jumps to the start |
| Scroll-zoom in the viewer | Zooms towards the pointer | Zooms about the centre |
| `J` `K` `L`, Space, `M` | Shuttle, play, marker | Same. Good |

## 2. Findings

| ID | Title | Severity | Criteria | Size |
|---|---|---|---|---|
| C1 | "Fit" does not fit: small media sits in a sea of black | Major | L3 | M |
| C2 | One slider drag makes many undo steps in Transitions, Effects and Motion | Major | I2, F2 | M |
| C3 | Delete removes a shot when a title or effect is the thing you clicked | Major | L5, I3 | S |
| C4 | Inspector can show one shot and change the speed of another | Major | L5 | S |
| C5 | `,` and `.` trim the cut when a shot is selected | Major | A7, D1 | S |
| C6 | Trimming is blind, sticky and has almost invisible handles | Major | F1, F2, A3, A7 | L |
| C7 | The two Compare keys do the opposite of what every label says | Major | D1 | S |
| C8 | No menu holds any cutting command | Major | D1 | M |
| C9 | Standard navigation keys are missing, and "Home" is a false promise | Major | A7, D1 | M |
| C10 | Transport, timeline and media strip take a third of the window at all times | Major | L3 | L |
| C11 | Timeline tools are ten small unlabelled icons, three of them dead at launch | Major | A3, T7 | M |
| C12 | Clicking a shot does not open its controls, and a one-shot clip has no Speed | Major | T5, L5 | S |
| C13 | Ruler labels are 8.5 pt | Major | A4 | S |
| C14 | Delete on a transition removes the cut, or refuses | Minor | R5, W2 | S |
| C15 | Zoom uses two different meanings of "%" and misleading names | Minor | W2, W1 | S |
| C16 | Viewer zoom and pan ignore the pointer and the mouse wheel | Minor | A7 | S |
| C17 | Double-click on a video plays it as well | Minor | F1 | S |
| C18 | "Add Text" means three things, and loses the caret off the Text tab | Minor | T6, I3 | M |
| C19 | Transitions edits the first cut, not the one you are at | Minor | L5 | S |
| C20 | Quiet speech is spread over three sections and cannot be fixed per shot | Minor | D2 | M / L |
| C21 | Two playheads, three time formats | Minor | W5, L8 | S |
| C22 | Expand Preview is Hide Inspector again; full screen has no key | Minor | D1, I3 | S |
| C23 | Shot, Section and Segment are the same thing | Minor | W1, T8 | S |
| C24 | Close buttons of 16 to 22 pt | Minor | A3 | S |
| C25 | The tip and "Source" tag cover the content | Minor | guide §5.4 | S |
| C26 | Scrolling the inspector can change a shot's speed | Minor | F1 | S |
| C27 | "Reduce Voi…" is cut off in Audio | Minor | L2 | S |
| C28 | Dragging along the filmstrip does nothing | Minor | F1 | M |
| C31 | Video tab with a photo open is a dead end | Minor | R1 | S |
| C29 | Engineering words and an unclear crop figure | Polish | W3 | S |
| C30 | Audio headings have no icons; Edit and Effects do | Polish | L8 | S |

Totals: Blocker 0, Major 13, Minor 16, Polish 2.

### C1 · "Fit" does not fit
- **Evidence.** `shots/video-video.png`, `video-looks.png`, `video-text.png`: the 960 × 540 clip is drawn at 480 × 270 pt in a canvas about 1256 × 690 pt. That is about 7 % of the window. The measured L3 figure (51.8 %) counts the black stage, not the picture. Code: the default mode is "fit to actual" (`PreviewOverlays.swift:314-331`), and `fit()` calls it (`WorkspaceShortcuts.swift:1240`). View › Zoom to Fit has the tooltip "Fit the whole image inside the preview area" (`LuttyApp.swift:953-958`) and leaves the picture small. The real fit, `fitToViewport()`, is in the zoom menu as "Zoom to Fill Viewport", with no direct shortcut. `0` reaches it only from the default zoom.
- **It never grows.** The picture is still 480 × 270 pt with the timeline hidden (`base/status-timeline-hidden.png`), with Expand Preview on (`base/tray-expand-preview.png`) and in Full Screen Preview (`base/status-after-reset-ui.png`), where it covers about 10 % of the window. The full-screen tooltip says "Fills the screen with the picture" (`PreviewFullscreen.swift:13`). A large photo in the same window covers about 49 % (`base/photo-text.png`).
- **Why it matters.** People judge colour, focus and cuts by looking. All three "make it bigger" controls do nothing for small clips. The first thing they see is black.
- **Fix.** Make `.fit` the default in `ViewportStore` (`WorkspaceStores.swift:110-129`) and in `fit()`. Cap upscaling at 200 % of actual pixels for tiny images, and say so in the readout ("Fit · 200%"). Keep `2` for 100 %. Update `syncDefaultZoomIfNeeded`, the `!= .fitToActual` test in `Viewer.swift:218` and `minimumInteractiveZoom`. With fit, this clip would fill about 46 % of the larger window and 37 % at 1440 × 900 (calculated). In full screen, ignore the 200 % cap.
- **Risk.** Low to medium. Code comments cite Plan 131 as the reason for crisp 100 %, and guide §5.4 describes the readout. DECISIONS.md has nothing on it. **Proposed guide amendment:** "The picture fills the stage by default; 100 % is one key away."

### C2 · One drag makes many undo steps
- **Evidence (code).** `edit(_:scope:grade:)` sets `editIntent` (`WorkspaceEditing.swift:109-113`). When it is set, the history merge key is nil (`Workspace.swift:2125`). Without a key, `recordPatches` always appends a new entry (`EditHistory.swift:472-491`). These sliders write through `edit` on every tick and pass no `onEditingChanged`:
  - Transition Duration, Feather, Audio Crossfade and Audio Split (`TransitionInspectorView.swift:222, 279, 301, 338`)
  - the same two audio sliders in `AudioContextControls.swift:199, 222`
  - Video FX Intensity and Rate (`VideoFXControls.swift:228, 313`) via `updateVideoFXSpan`
  - Clip Motion sliders (`ClipMotionControls.swift:182, 193, 311`) via `setClipMotion`
- Transition sliders also call `stopTransport()` and `reloadTimeline` on every tick (`WorkspaceTimelineRetime.swift:429-444`), so the player is rebuilt during the drag.
- **Why it matters.** Drag Duration once, press ⌘Z, and it moves back 0.05 s. The history fills with "Set Dissolve Transition" and pushes out real edits. Automation records the same noise.
- **Fix.** Add a coalescing variant: `edit(_:scope:grade:mergeKey:)`, storing the key in `editIntent` and using it at `Workspace.swift:2125`. Pass `onEditingChanged: workspace.sliderEditing` from each slider above. For transitions, update the grade live but call `reloadTimeline` only on gesture end or after 120 ms without movement. Add a core test: ten `record` calls with one gesture give one entry.
- **Risk.** Medium. It touches history and Automation capture. Confirm by hand with one drag.

### C3 · Delete removes the wrong thing
- **Evidence (code).** Selecting a title bar sets `selectedTextOverlay` and leaves `selectedTimelineSegment` alone (`Timeline/WorkspaceNLETimeline.swift:402-411`). Selecting an effect does the same (`:367-376`). The title Delete scope exists only on the Text page (`ShortcutContext.swift:259`), while the shot scope is active on every other page (`:257`). Delete then removes `selectedTimelineSegment` (`WorkspaceShortcuts.swift:793-798`).
- **Result.** On the Video tab: split, so a shot is selected; click a title to highlight it; press Delete. The shot goes. With no shot selected, Delete does nothing. After clicking an effect, Delete also targets the shot.
- **Why it matters.** It is undoable and announced, but it breaks the oldest rule in editing.
- **Fix.** Clear the other selections in each `didSet` (`Workspace.swift:1123` and `:1898`, plus `selectedVideoFXID` and the transition pair), or better, use the single selection in Proposal 1. Activate `.overlaySelection` whenever a title is selected and lanes are shown. Add `deleteSelectedTimelineItem()`, which switches on the selection, and use it for both the key and the rail button.
- **Risk.** Low. Add reducer tests beside `InteractionReducerTests`.

### C4 · Inspector shows shot A, speed changes shot B
- **Evidence (code).** Shot & Speed prefers `videoEditDrillTarget` over the current selection (`VideoEditPanel.swift:512-519`). Clicking a shot on the filmstrip changes only `selectedTimelineSegment` (`WorkspaceTray.swift:927-940`). Speed commits to `selectedTimelineSegment` (`WorkspaceTimelineRetime.swift:85-92, 142-153`). The drill target is set to a shot by the Audio card's "Edit Cut in Video › Edit →" (`AudioContextControls.swift:117-128`) and by VoiceOver activation (`NLEVideoLaneView.swift:562`).
- **Result.** Follow that link for Shot 1, click Shot 2, press 2×. The panel still says Shot 1; Shot 2 speeds up. "Delete Shot" in the same panel deletes Shot 1.
- **Fix.** Make `resolvedSelectedSegment` use `selectedTimelineSegment` first. Set the drill target in `selectedTimelineSegment.didSet`. In `InlineShotSpeedEditor`, pass `segment.id` into `setTimelineSpeed` so shown and changed can never differ.
- **Risk.** Low.

### C5 · Frame-step keys trim
- **Evidence (code).** With a shot or cut selected, `,` and `.` call `nudgeSelectedTimelineEdge` (`WorkspaceShortcuts.swift:742-755`), always on the trailing edge (`WorkspaceNLETimeline.swift:510-522`). A plain click selects a shot, and so does a split. The commands are named "Previous Frame" and "Next Frame" (`Shortcuts.swift:292`).
- **Why it matters.** The natural move after a split is to step a frame to check it. That silently moves the cut, and the start edge has no key at all.
- **Fix.** `,` `.` always step. Add "Trim Start/End Earlier/Later by a Frame" as four named commands: `⌥⇧,` `⌥⇧.` for the end and `⌃,` `⌃.` for the start (check clashes; `⌥,` `⌥.` are moments). List them in the palette and the new menu (C8).
- **Risk.** Low. Mention it in the changelog for anyone who relies on it.

### C6 · Trimming is blind and sticky
- **Evidence (code).** `NLETrimHandleView` (`NLEVideoLaneView.swift:1183-1293`):
  - Dragging updates only a tooltip and a snap guide; the edit is committed in `onEnded` (`:1236-1266`). The edge does not move and the viewer does not show the new last frame.
  - The handle is 8 pt wide and its capsule has opacity 0 until hovered, even on the selected shot (`:1218-1223`).
  - Snapping excludes nothing (`:1286`), and item edges are targets (`NLETimelineModel.swift:1408-1409`). The edge therefore snaps to its own starting place. At 8 pt, on a 10-minute clip fitted to about 1,150 pt, that is a dead zone of about ±4 s (calculated).
  - Trims do not snap to the playhead (`WorkspaceTray.swift:522`, `includePlayhead: false`).
  - The tooltip is centred on the whole track (`:436-453`), so it is off screen when zoomed in (inferred).
  - There is no adjustable action for VoiceOver and no way to suspend snapping.
- **Why it matters.** Trimming is choosing a frame. You can't choose one you can't see.
- **Fix.**
  1. Publish `activeTrim(itemID, edge, delta)` from `NLETimelineViewState` and offset the item's edge while dragging, with a ghost of what is removed.
  2. During the drag, call the existing precise scrub so the viewer shows the edge frame. Restore the playhead on cancel (Esc).
  3. Drop the edge being dragged from its own targets, add the playhead, and suspend snapping while ⌘ is held.
  4. Put the tooltip at the edge, clamped to the visible area.
  5. Show both handles at rest on the selected shot, 12 pt wide, 3 pt capsule. Add `accessibilityAdjustableAction` by one frame.
- **Risk.** Medium to high for 1 and 2 (seek load while dragging); low for 3 to 5, which can ship first.

### C7 · Compare keys are swapped
- **Evidence (code).** `` ` `` is bound to `compareCreative` and `` ⇧` `` to `compareNormalized` (`Shortcuts.swift:569-570`). They set "creative" (before styles) and "normalized" (original) (`WorkspaceShortcuts.swift:779-780`). The button tooltip says "Hold to see the original. Hold ⇧ to see it before styles only. Shortcut: hold `` ` ``" (`PreviewOverlays.swift:905`), and its menu says "Compare to Original (hold `` ` ``)" and "Compare Before Styles (hold ⇧`` ` ``)" (`:977, 985`). The palette uses a third pair of names, "Compare Styles" and "Compare Input" (`Shortcuts.swift:303-304`).
- **Fix.** Swap the two default bindings, so the key matches the button. Rename the commands "Compare to Original" and "Compare Before Styles". Build the tooltip and menu text from the live shortcut, not from typed characters.
- **Risk.** Low. Saved custom bindings are unaffected. Check `Tests/Resources/cli-parity.json` and `UIActions.swift:1238`.

### C8 · No menu for cutting
- **Evidence.** `ux/before/menus/main-menu-bar.txt` has no split, shot, freeze, speed, trim, snapping or moment item. Code agrees: the menu bar has File, Edit, View, Go, Media, Window and Help additions only (`LuttyApp.swift:36-73`). Split, Delete Shot, Shot Speed, Freeze, Detect Shots, Add Moment, Close Gap, Snapping and Add Text appear in none of them.
- **Why it matters.** Mac users learn an app and its keys from the menu bar, and Help › Search looks there too.
- **Fix.** Add `CommandMenu("Clip")` with a `ClipMenuCommands` view, using `MenuShortcutHelper.singleKeyTitle` as the Media menu does: Split at Playhead · Trim Start to Playhead · Trim End to Playhead · Delete Shot — Shot Speed… · Insert Freeze Frame · Add Transition ▸ — Add Title · Add Moment · Find Moments · Detect Shots — Snapping ✓ · Close Gap After Delete ✓ · Fit Timeline · Reset Cuts. Disabled items give their reason via `ActionAvailability`.
- **Risk.** Low. Single-key equivalents must stay display-only (`LuttyApp.swift:347-350`).

### C9 · Missing keys, false promise
- **Evidence (code).** `TransportView.swift:37` says "Click to return to start (Home)". No action is bound to Home. Arrow keys belong to the Media scope only. There is no previous/next edit, trim to playhead, or timeline zoom key (see the habits table).
- **Fix.** New actions in `Shortcuts.swift`: `goToStart` Home, `goToEnd` End, `previousEdit` ↑, `nextEdit` ↓, `trimStartToPlayhead` Q, `trimEndToPlayhead` W, `toggleSnapping` N, `timelineZoomIn/Out` ⌘= ⌘−, `timelineFit` ⇧Z. Add ← → as second bindings for frame step in the `.video` scope outside the Media tab, ⇧← ⇧→ for ten frames, and ⌘B as a second binding for Split. Trim to playhead brings "delete the start" to 2 steps, and a middle section to 4 (click, `B`, click, `Q`).
- **Risk.** Medium. Check clashes with sliders and focused controls (arrows must still nudge a focused slider), Media navigation and `ShortcutRouter`. Every new command needs CLI parity.

### C10 · The tray takes a third of the window
- **Evidence.** `shots/video-video.png`: transport 34 + timeline 132 + media strip 112 = 278 pt, plus top strip and status bar, title bar included, about 383 of 1073 pt. Heights are fixed (`PreviewLayout.swift:66-75`) and there is no divider. Titles, moments and keyframe lanes, and the Multi, shots and hidden-edit banners, add more and push the picture up (`WorkspaceTray.swift`). At 1440 × 900 the canvas is about 986 × 517 pt (`base/video-video.png`), so even with C1 fixed a 16:9 picture gets about 37 % of the window, under the 45 % in L3 (calculated). Choosing Multi with one file adds a row reading "Select two or more files for Multi" under the transport, repeating the message already in the middle of the stage (`base/tray-multi-preview.png`).
- **Why it matters.** While cutting one clip, the strip of other clips is the least useful 112 pt on screen.
- **Fix.** See Proposal 2. Smallest first step: on Video and Text, collapse the media strip to a 28 pt row ("4 of 6 · Pacific Ocean ‹ ›") unless opened, remembered per tab. Overlay banners on the tray instead of adding height, and drop the Multi row while the stage shows the same message.
- **Risk.** Medium. Hiding the strip by default changes a familiar layout; ask the owner.

### C11 · Ten small unlabelled icons
- **Evidence.** `shots/video-video.png` and `ax/video-video.txt`: two columns of 26 × 24 pt cells (`LuttyChromeKit.swift:285`). At launch the playhead is at 0, so Split, Delete and Speed are all grey. Snowflake, sparkles and gauge do not say Freeze, Moment and Speed. Tools for time (Split) sit among view controls (zoom) and track controls (mute).
- **Why it matters.** The first three editing buttons a person sees are dead, and these are used constantly, so A3 asks for 28 pt.
- **Fix.** Move editing tools to a labelled row above the ruler: `✂ Split  🗑 Delete  ◔ Speed  ❄ Freeze  | T Title  ✦ Moment`, then on the right `Snap  − ▭ +  ⚙`. Use `LuttyIconButton(showsTitle:)`, 28 pt high, dropping titles first when narrow. The rail keeps Mute only, beside the audio lane. Space comes from removing the duplicate progress bar (C21).
- **Risk.** Low to medium. Move the `tutorialTarget` modifiers and accessibility identifiers with the buttons. Compose and Composite have their own rails and should follow the same pattern.

### C12 · Clicking a shot does not show its controls
- **Evidence (code).** A filmstrip click never sets the drill target or opens `video.shot` (`WorkspaceTray.swift:927-940`), and Shot & Speed is closed by default. The section only opens when "drilled" (`VideoEditPanel.swift:41-44, 466-471`). Titles, effects and cuts do open theirs. `speedTarget` needs an explicit selection (`WorkspaceTimelineRetime.swift:85-92`), so Speed is greyed out on an uncut clip.
- **Fix.** In `onBodySingleClick`, set `videoEditDrillTarget = .shot(id)` when the page is Video. In `speedTarget`, use the only playable shot if there is exactly one. This keeps the UX-082 rule, because nothing is ambiguous.
- **Risk.** Low.

### C13 · 8.5 pt ruler labels
- **Evidence.** `NLETimelineRuler.swift:250` uses 8.5 pt in compact form (what the tray uses) and 9.5 pt otherwise. Visible in `shots/video-video.png`.
- **Fix.** 11 pt monospaced digits, and widen the minimum tick spacing so labels don't collide. The ruler is 26 pt high, so they fit.
- **Risk.** Low.

### C14 · Delete on a transition
- **Evidence (code).** With a transition selected, Delete calls `removeTimelineCut` (`WorkspaceShortcuts.swift:793-795`), which joins the two shots and takes the transition with it. If footage between them was deleted it refuses: "This cut cannot be removed because footage between the shots was deleted or retimed" (`WorkspaceNLETimeline.swift:524-538`). So a dissolve between two such shots can't be deleted by key at all.
- **Fix.** If the selected join has a transition, call `clearTimelineTransition`. If it is a plain cut, keep today's behaviour. Give transition bridges a context menu too: Edit Transition…, Remove Transition, Remove Cut (`NLETransitionAndBadges.swift`; `durationJoinView` has none).
- **Risk.** Low.

### C15 · Two meanings of "%"
- **Evidence (code).** The readout "100%" means actual pixels, "Fit" means zoom 1.0, and any other value is a percentage *of fit* (`PreviewOverlays.swift:368-376`). The menu mixes "Actual Size (100% pixels)", "200% of fit" and "Fit to Actual Size". Going from 100 % to 200 % is therefore not a doubling.
- **Fix.** Percentages always mean actual pixels: `zoom / actualPixelsZoomFactor`. Menu: Fit (1), 100% (2), 200%, 400%. Drop "Fit to Actual Size" and "Zoom to Fill Viewport".
- **Risk.** Low. Do it with C1. Keep the CLI's zoom values stable or document the change.

### C16 · Zoom and pan
- **Evidence (code).** `Viewer.swift:370-388`: pinch and ⌘-scroll change `zoom` with no regard to the pointer. Panning needs a trackpad or a drag, and only works above fit.
- **Fix.** Adjust `pan` so the image point under the pointer stays put, in one helper used by both. Let a mouse wheel pan vertically when zoomed (⇧ for horizontal). Clamp pan so the picture can't leave the stage.
- **Risk.** Low.

### C17 · Double-click plays
- **Evidence (code).** The first mouse-up of any click toggles playback (`Viewer.swift:229-248`). The second click resets zoom, or on Export opens settings (`:205-221`). A double-click therefore also starts or stops the video.
- **Fix.** On `clickCount == 2`, undo the toggle from the first click before acting. That keeps the instant click-to-play response. For video, let double-click switch between Fit and 100 %, as it does for photos.
- **Risk.** Low.

### C18 · Three meanings of "Add Text"
- **Evidence (code).** `T` adds a centred caption and works only on the Text tab (`WorkspaceShortcuts.swift:904`). The timeline's "Add Text" adds an opening title, and its tooltip lists no key (`TimelineEditor.swift:318-330`). The Text tab's "Add Text" is a section of 17 presets (`shots/video-text--expanded-p1.png`). The focus request that selects the new words is consumed only by `TextPanel` (`TextPanel.swift:40, 188`), so from the Video tab nothing is ready to type into. "Edit on Canvas" moves and resizes text; it does not edit words.
- **Fix.** One command, "Add Title", key `T`, active wherever a video or photo is open. It adds the opening title at the playhead and opens the word editor in place: the canvas popover (`ViewerTextAdjustPopover`, `Viewer.swift:408`) with `focusRequest` passed through. Rename the preset section "Presets" and the canvas mode "Move on Canvas". Result: `T`, type = 2 steps from any tab.
- **Risk.** Medium. `T` must not fire while typing.

### C19 · Transitions edits the first cut
- **Evidence (code).** With no cut selected, `resolvedSelectedJoin` returns `joins.first` (`TransitionInspectorView.swift:371-377`). In a clip with ten cuts, opening the section and pressing Dissolve changes Cut 1, wherever the playhead is. A cut's own button shows only on hover, as a 1 pt line (`NLETransitionAndBadges.swift:85-112`).
- **Fix.** Fall back to the cut nearest the playhead, and highlight it on the timeline while the section is open. Show a small "+" at each cut on the selected shot.
- **Risk.** Low.

### C20 · Quiet speech
- **Evidence.** `shots/video-video-audio-…--expanded-p1.png`: Normalise is in Loudness, Isolate Voice and Denoise in Cleanup, Speech Clearer in Equaliser. A shot has only a speed-audio mode (`AudioContextControls.swift:153-186`). There is no gain per shot and no level line on the waveform.
- **Why it matters.** "I can't hear them" is one problem. A new user has to know it is loudness, noise and tone.
- **Fix, step 1 (M).** At the top of Audio, a "Clearer Speech" button that turns on Normalise, Isolate Voice and Speech Clearer in one undo step, with a line saying what it set. Disable with a reason when there is no audio.
- **Fix, step 2 (L).** Gain per shot in `TimelineEdits`, shown as a draggable level line on the waveform. New capability; needs export parity and CLI.
- **Risk.** Step 1 low, step 2 high.

### C21 · Two playheads, three time formats
- **Evidence.** `shots/video-video.png`: a 3 pt progress bar directly above the ruler shows the same position on a shorter track, so the two never line up. It has no thumb but can be dragged (`TransportView.swift:112-150`). Time reads `0:00.0` in the transport and `00:00` or hundredths on the ruler; frames are shown nowhere. Clicking the timecode jumps to the start, while "Go to Time…" is a Control-click item there (`:58-84`; also in the Go menu).
- **Fix.** Drop the bar whenever lanes are shown. Centre `⏮ ◀ ▶ ▶ ⏭` with the timecode. Use one format, `0:00:12` as minutes, seconds, frames, in both places. Click the timecode to open Go to Time; Home and ⏮ go to the start.
- **Risk.** Low. Move the `.scrub` tutorial target to the ruler.

### C22 · Expand Preview, full screen
- **Evidence (code).** "Expand Preview" is literally `!layout.inspector` and sits beside "Hide Inspector" in the same menu (`PreviewOverlays.swift:1474-1493`). Full Screen Preview has no shortcut (`:1495`).
- **Fix.** Make Expand Preview hide the inspector, media strip and timeline together, and restore them on the second press. Give it `⌥⌘F` and give full screen `⌃⌘F`, the usual Mac key (`⇧⌘F` is taken by Find Similar, `⇧F` by Freeze).
- **Risk.** Low.

### C23 · Shot, Section, Segment
- **Evidence (code).** Undo says "Split Section" and "Delete Section" (`WorkspacePlayback.swift:319, 342`), the button says "Delete Shot 2" (`TimelineEditor.swift:195-203`), and the key and palette use Delete Section. "Toggle Ripple Delete" in the palette is "Close Gap (Ripple)" in the inspector and gear menu, which clashes with the one-off "Close Gap" button for a retained gap.
- **Fix.** "Shot" everywhere a person reads it. Call the setting "Close Gap After Delete". Leave automation identifiers alone.
- **Risk.** Low. History label tests and recorded workflows may match strings.

### C24 · Tiny close buttons
- **Evidence (code).** Timeline tip 16 × 16 (`NLEVideoLaneView.swift:390`), Multi offer 18 × 18 (`PreviewOverlays.swift:1230`), effect row 22 × 22 (`VideoFXControls.swift:179`), moments lane 22 × 20 (`MomentsLane.swift:854`). Across this area, keyframe diamonds are 26 × 24.
- **Fix.** Keep the glyphs and make the hit area 24 × 24, or 28 for keyframe diamonds.
- **Risk.** None.

### C25 · Tip covers the filmstrip
- **Evidence.** `shots/video-video.png`: "Drag ends to trim · B to split" sits over the last fifth of the filmstrip, next to the very end it tells you to drag. "Source" covers the waveform's end. Guide §5.4 says tips belong in quiet chrome and never over thumbnails, and should go after first use.
- **Fix.** Put the tip in the tool row (C11), and dismiss it on the first trim or split. Move "Source" to the waveform tooltip or the Audio heading.
- **Risk.** None.

### C26 · Scrolling changes speed
- **Evidence (code).** `SpeedScrollWheelOverlay` takes any scroll that begins over the speed area (`SegmentSpeedPopover.swift:32-110`) and commits after 180 ms (`VideoEditPanel.swift:821, 1037`). The same overlay is used inside the scrolling inspector. A swipe to scroll the panel that starts there retimes the shot.
- **Fix.** Keep it in the popover. In the inspector, require ⌥ or remove it, and drop the "Scroll over speed area" note, which is set in 10 pt.
- **Risk.** Low.

### C27 · "Reduce Voi…"
- **Evidence.** `shots/video-video-audio-…--expanded-p1.png`, Cleanup.
- **Fix.** Give the control a visible "Voice" label and shorten the choices to Off · Isolate · Reduce.
- **Risk.** None.

### C28 · Dragging on the filmstrip
- **Evidence (code).** Shots on the Video tab can't be reordered (`canReorder: false`, `NLETimelineModel.swift:98`), and their body handles clicks only (`NLEVideoLaneView.swift:505-566`). Dragging across does nothing and says nothing.
- **Fix.** Make a body drag scrub, which is safe and useful. If reordering within a clip is never planned, say "To reorder shots, make a reel" in the shot's context menu.
- **Risk.** Low.

### C31 · Video tab with a photo
- **Evidence.** `base/photo-video.png`: "Video editing applies to video clips. Select a video to edit its timeline." and an otherwise empty panel. There is no button. The project holds five videos.
- **Fix.** Add actions to the empty states in `VideoEditPanel`, `VideoEffectsPanel` and `AudioPanel`: "Go to Next Video" when the project has one, and "Make a Reel from Photos…" otherwise.
- **Risk.** None.

### C29 · Wording
- **Evidence.** `shots/video-video-effects-…--expanded-p2.png`, `…-p1.png`:
  - "crops in up to 125%" is the maximum zoom, not the crop (`StabilisationControls.swift:149, 168`). Say "zooms in by up to 25%".
  - "Keep Inside Frame (Edge Clamp)": drop the bracket.
  - "Cadence", "Frame Processing", "Live FX: Paused frame", "Retime text overlays", "FX span": prefer "Match source", "Motion & Noise", "Preview: when paused", "Keep titles in step", "effect".
- **Risk.** None.

### C30 · Audio headings
- **Evidence.** Audio sections have no icons; Edit and Effects sections do (same captures).
- **Fix.** Add `systemImage` to the six `LuttyDisclosure` calls in `AudioPanel.swift`.
- **Risk.** None.

## 3. Structural proposals

**1 · One selection.** Replace `selectedTimelineSegment`, `selectedTextOverlay`, `selectedVideoFXID`, `selectedTransitionSectionID`, `selectedMomentID` and `videoEditDrillTarget` with one `TimelineSelection` enum: none, shot, cut, transition, title, effect, moment. Delete, Esc, the tool row, the inspector and the canvas outline all read it. Fixes C3, C4, C12, C14 and C19 at the root. The small fixes above can ship first.

**2 · Picture first.** On Video and Text:

```
┌ inspector ┬────────────────────────────────────────────┐
│ Shot 2    │                                            │
│ Speed 1×  │              picture, fitted               │
│ …         │                                            │
│           ├──────────── ⏮ ◀ ▶ ▶ ⏭  0:03:12 / 0:10:18 ──┤ 34
│           │ ✂ Split  🗑 Delete  ◔ Speed  ❄ Freeze  T Title   Snap − + ⚙ │ 30
│           │ ruler · titles · shots · audio             │ ↕ drag to resize
│           ├ ‹ 4 of 6 · Pacific Ocean ›        Show ▴ ──┤ 28
└───────────┴────────────────────────────────────────────┘
```

A draggable divider above the transport sets the timeline height and is remembered. Media and Styles keep the full strip. This row costs 30 pt and collapsing the strip returns 84 pt, so the picture gains about 54 pt.

**3 · Live trimming and a standard keymap.** C5, C6, C8 and C9 together: edges that move, the viewer showing the edge frame, trim to playhead, and a Clip menu that teaches the keys. Offer a "Final Cut style" shortcut profile later, not now.

## 4. Keep

- Black, centred stage with no chrome over the picture; instant click-to-play with a brief glyph.
- Split selects the right-hand part, so "cut and drop the end" is 3 steps.
- Deletes, trims and rolls name the shot and mention ⌘Z.
- Right-click never cuts and double-click never deletes.
- Disabled tools explain themselves ("Split the clip before deleting a shot").
- Ripple on by default, and titles follow retimed footage.
- J/K/L, Space and M. Zooming the timeline keeps its anchor.
- "Timeline hidden · 3 cuts · Show" so hidden edits aren't forgotten.
- Loudness: plain targets, automatic from the export preset, with measured level and projected gain.
- Section headers that summarise what is set.
- Play Across Cut.

## 5. Not verified

- **States not seen: any clip with real edits.** Both runs ended without them. In `ux/base`, the complex pass logged MISS for titles, split, 2× speed, freeze and moments (`base.log`), because the app was in Full Screen Preview by then: `complex-video-text-layers.png` shows full screen with no text. `status-after-reset-ui.png` is also full screen, while `tray-full-screen-preview.png` is not, so the driver is probably one step out. Those three file names are misleading. I can't say whether Reset UI itself fails to leave full screen; check by hand.
- So findings about split clips, selected shots, transitions, titles, effects, moments and the speed popover come from code only: C2 to C7, C9, C12, C14 to C19, C23, C26 and C28.
- Seen but not studied: photo Styles, Export, Batch and Settings states, which belong to other areas. I looked at the photo Text and Video states only.
- `ux/before-projects`: I looked at the Reel's Compose view only.
- C2: that one drag gives many history entries, by dragging once and opening History.
- C3 and C4: by hand, with the two sequences given.
- C6: how fast the viewer can follow an edge on 4K, HEVC and RAW footage.
- C18: whether the canvas popover puts the caret in the words by itself.
- Nothing was checked at 1280 × 800.
- External viewer output, guides on a second screen, real trackpad and mouse feel, VoiceOver order, and Reduce Motion.
- Proposed shortcuts were checked against the defaults I read, not against saved custom profiles or macOS global keys.
