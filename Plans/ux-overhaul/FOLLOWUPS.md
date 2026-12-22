# Follow-ups from finished streams

Work passed to a later wave. Delete a line when it is done.

## From 1A (design system)
- F5: visible Accept and Remove for suggested scenes (2C). Workflow nodes take keyboard focus (2B).
- F12: the reel timeline's lane ring uses `luttyFocusRing` (2C).
- F14, F32: 31 `minimumScaleFactor` calls remain; some shrink text under 11 pt, including `StyleTile` (2A, 2D).
- F15: the check misses dimming inside a conditional.
- F31: move the remaining hand-made × buttons to `LuttyCloseButton` (wave 3). Hand-written announcements move to `luttyAnnounce` (wave 3).
- E15: a progress row for "Analysing…" in the panels (2C).
- Check the 11 pt fit by capture: `StyleTile` qualifier, `WorkflowNodeCanvas` port labels, `CompositeTimeline` scene names, lane titles in `WorkspaceTray` and `UnifyTimeline`, `FrameFinderCandidateTray` "Src", `FrameFinderInspector` prefix column.
- Check by eye or by hand: focus ring inside button styles, tooltip on disabled controls, double dimming, ⌃Return on tiles, scrolling speed in dense lists.

## From 1C (projects)
- B4: "Adds bars" note on preset cards; start new projects from the last preset used (2B).
- "Includes location" can overstate a mixed batch: videos on most presets still leave it out (2B).
- Choosing a folder for a Reel or Talk project links it without adding its clips; several folders use only the first (2C).
- Practice projects from tutorials can appear as unsaved projects (2D).
- Merge with the performance branch: call its `ProjectSidecarWriter.shared.close(packageURL)` inside `Workspace.settlePendingProjectSaves()`, before the project moves to the Trash. It drops the queued save, waits for one in progress, and refuses later ones until the project is opened or saved again. Test: edit, quit at once, Don't Save, relaunch; the project must not come back.
- Owner: projects saved before now keep "include location" when they stored it, because the old default looks the same as a choice.
- Docs: CLI.md presets, location and `reopenLastProject`; DESIGN.md project lifecycle; DESIGN-GUIDE §5.3 proposal; README; OPEN_ISSUES.

## From 1B (value controls)
- Changing or reverting the Cinematic aperture records no undo step, though its tooltip promises ⌘Z (`WorkspaceDepth` ~425–442; was already so) (2A).
- Check by hand: Return inside the speed popover (Done is the default button), focus after typing, knob alignment on click, "Black Point" with Auto and ↺ showing.
- The capture tool finds sliders by the `AXSlider` role: confirm the rebuilt ones still have it.
- Docs: DESIGN-GUIDE §5.5 proposal, DESIGN.md slider notes.

## From 1E (live state)
- E42: `CompositeTimeline` colours and 24 pt redo markers (2C).
- Needs real hardware: unplugging a camera or microphone mid-take, closing the output window on air, notification fallback on an unsigned build, menu bar redraw rate in a long recording.
- Check by capture: top-strip width with both live pills, popover height, pills on the Hub and workflow graph.
- Docs: README (Stream focus key, Go On Air, Record while on air, Edit This Take), DESIGN.md, OPEN_ISSUES hardware checks.

## From 1D (picture, keys, timeline)
- `UnifyTimeline` ~968 and ~1141, `CompositeTimeline` ~869: call `workspace.toggleTimelineSnapping()` so the Clip menu's tick stays right (2C).
- "Compose › Composite" still appears in `WorkspaceShortcuts`, `ShortcutContext`, `LuttySectionRegistry`, `CanvasModeBar`, `RecordPanel` (2D).
- Home and End work on clip timelines only, not Reel or Composite (2C).
- Expand Preview forgets what it hid after a relaunch (2D).
- Check by hand: ⌘W with a panel in front, doubled File menu separators, Shot Speed with the timeline hidden, Space under Full Keyboard Access, Split Here position, Escape in Full Screen Preview, the "Follow Motion" wording in mask messages.
- Docs: CHANGELOG, DESIGN.md and DESIGN-GUIDE proposals (Fit, Clip menu, key list, Expand Preview, Delete), CLI.md, DECISIONS.md (reversed Plan 131 zoom default, once the owner agrees), AGENTS.md:25 (318 commands is out of date).

## From 1F (settings)
- Reset in Export with "Include" on can turn location on in an older project that left it out. Decide: Reset should probably keep "leave out" (2B).
- Workflow "Default" location ignores the setting for High-def image, Archival TIFF, HDR Still and High-def video (2B).
- Check by hand: the first video preset applies when the first video is selected.
- Docs: CLI.md, README, DESIGN.md, OPEN_ISSUES setting count, CHANGELOG.

## From Plan 140 (coordinator, before the wave 2 build)

- Trimming a shot or removing a cut deleted transitions on other cuts (`SingleClipTimelineOperations.TimelineDocument`). Fix and test written; not yet built.
- With Normalise on, an export lost dissolve sound and early or late audio at cuts (`AudioCalibrationCache`). Reproduced with the CLI from before the fix: sound set to start 0.2 s before a cut did so with Normalise off (881 Hz where 880 was expected) and not with it on (444 Hz, the outgoing shot). Fix and media test written; not yet built. Add a changelog line for each.
- Wave 3: preview measures loudness without transitions (`WorkspacePlayback.swift`, `MultiPreviewPlayback.swift`, `AudioPanel.swift`), so its level can differ slightly from the export's.

## From the round-one captures (coordinator)

- The capture stopped at `photo-batch`: the app left a command unanswered for 15 s after 110 states, with no crash report. Going from Text to Batch in a fresh app worked. Being repeated with a watcher that samples a stalled app. Result: the same video and photo passes then ran in full, 163 states in the same order, with no stall. The cause is unknown; the Mac was heavily loaded at the time. Watch for it in the final capture, which runs with the same watcher (`.build/ux/watch-tour.sh`).
- Measured after round one at 1440×900, 163 states against 163 comparable ones (the baseline also has 14 tray states): picture 36.3 % of the window for video (was 10.0–17.8 %) and 50.2 % for photos (unchanged). Lowest secondary contrast 5.57 (was 4.24), muted 4.61 (was 2.06).

## From 2A's wave 2 report (coordinator)

- Doc updates: DESIGN-GUIDE §5.5; DESIGN.md's Depth Effects row (`picture.depth.bokeh` is now `picture.depth.blur` and `picture.depth.haze`).
- Check on screen: section-header popovers attached to a `Menu`; style preview on keyboard focus in the grid; saving a mask's name when its header disappears; "Noise Reduction" at 368 pt; the Smart Masks tutorial, where choosing Subject completes two steps.
- Brighten Face lightens whole people unless the photo has a camera skin mask. A real face mask is new engine work: `Docs/OPEN_ISSUES.md`.
- Retouched files now count as edited, so old projects will show more edited marks. Changelog.

## From 2B's wave 2 report (coordinator)

- Closed: workflow node focus (2B half of F5), both 2B lines under 1C, both 2B lines under 1F.
- Doc updates: CLI.md (a carousel needs two files; "Library order"; relink-folder is done), DESIGN and DESIGN-GUIDE (selection rule, one-page Export, export run), README (Locate Folder…), CHANGELOG (2B's ten lines).
- Owner: should "Remove from Library" forget a file's edits, or only hide the file? Not built. Should Info in Media start open?
- Relinking can't be undone, for one file or a folder. The summary beforehand is the safeguard: `Docs/OPEN_ISSUES.md`.
- Check on screen: Cull bar at narrow widths, stack count on the picture, the edge column at 112 pt, retrying and cancelling part of an export run.

## From 2D's wave 2 report (coordinator)

- Closed: practice projects appearing as unsaved; Expand Preview forgetting what it hid; "Compose › Composite" wording; 2D's part of F14/F32.
- Reviewed and tightened: a tutorial project goes to the Trash without a question only while it holds nothing but Lutty's samples. That now includes the reel's own clips and music (`Workspace.isPracticeProject`).
- Doc updates: CLI.md (`--video`, `audio preset clearer-speech`), README:84 ("Edit on Canvas", the scissors, "Frame Processing"), DESIGN and DESIGN-GUIDE (status bar notices and hints, tool row, slim media row, theme colours, palette keys, practice projects).
- Dead code to remove after the performance branch merges: `TimelineEditor`, `TimelineEditorLeadingControls`, `AudioTimeline`, the progress slot in `InfoTray`. `ClipTimelineTools` should then use its `playheadInsideClip`.
- After a crash during a tutorial, its project still appears as unsaved: `Docs/OPEN_ISSUES.md`.
- Check on screen: hints beside the version label, labels at 368 pt, recording a shortcut in the palette, cancelling and quitting a tutorial, the Batch tutorial from start to finish.

## From 2C's wave 2 report (coordinator)

- Closed: 1A suggested scenes, reel focus ring and the "Analysing…" row; 1C folder clips; 1E E42; 1D snapping, Home and End.
- **E16, second half, not built:** playing a reel shot by shot. The whole-reel preview stays the default, with progress, Cancel and an idle-preparation setting. Decide after the wave 2 tests: wave 3 or `Docs/OPEN_ISSUES.md`.
- Doc updates: CLI.md (title card options `--background-bottom-hex`, `--background-image`, `--background-source`, `--ripple`; reworded generation errors), DESIGN (Find Frames layout, Composite sections, Cloud AI setup), CHANGELOG.
- For `Docs/OPEN_ISSUES.md`: the safe-zone guide isn't drawn on the Reel or Composite export preview though its control is there; Automation doesn't record Composite scene edits; Composite can't relink a missing file although an export message suggests it; exporting frames twice to one folder fails because `frames.json` exists.
- Check on screen: E49 (open Export on a saved talk; no unsaved dot), the Find Frames button in a narrow window.


## From the round-two captures and media tests (coordinator)

- Lutty never drew `workspace.status`, on `main` either, so many failures showed nothing. 3B is fixing it.
- Media tests on `c5b05b1`: 5 of 2,478 failed. My own new test wrote over its source (fixed). One needs `Sony-a7IV.ARW`, which this checkout doesn't have. Three are being compared with `main`: `loudnessNormalizationMeasuresAfterEQAndHandlesIsolatedPeak` (passed on an earlier run of the same code), `retimedSpeedAndFreezeMediaParityAcrossPreviewMultiCaptureAndExport`, `translatingSquareOcclusionMarksLostGapRejectsDistractorAndResumes`.
- For `Docs/OPEN_ISSUES.md`: a Reel refuses a clip that has a speed change, hold or Silent shot, in the export too.

## From 3A's wave 3 report (coordinator)

- Doc updates: CHANGELOG (3A's nine lines); DESIGN-GUIDE (`luttyDragHandle`, handles grow inward to 24 pt, Escape and ⌘ during drags); README (hold B, arrow keys on handles, Escape while trimming).
- For the review: Layout Studio's handles take the keyboard only after a click, because Tab cycles its parts; holding an arrow key on a shot edge reloads the timeline at each step; a lost key release could leave the cutting tool out until Escape.
- Check on screen: trimming in and out with linked audio, Escape mid-drag, bringing trimmed footage back, B held across both lanes, a shot about 30 pt wide, a trim beside a dissolve.

## From 3D's wave 3 report (coordinator)

- Doc updates: CHANGELOG (3D's seven lines); README:88 (double-click types; Adjust Text is in the menu); DESIGN and DESIGN-GUIDE (typing mode and its bar).
- For `Docs/OPEN_ISSUES.md`: typing on the picture doesn't cover mirrored cards or text parts placed on a Composite layout; automatic correction, text replacement and Writing Tools are off while typing on the picture.
- Merging with 585f3de: only `PreviewOverlays.viewerZoomScale` conflicts. Keep our `shown = …` line and their `ignoringSliderTicks { grade }.normalizedCrop(for:)`.
- Check on screen: a wrapped, outlined title at Fit and 200 %; `{date}` as one unit; Japanese input, emoji, spelling; Space, B and Delete while typing; each way to finish, then one ⌘Z; all four card fields; words don't move when typing starts.

## From 3B's wave 3 report (coordinator)

- Remove `centreStatusText` and `trayText` once the performance branch is merged.
- Two elements with no spoken name (16×16 in `00-launch`, 17×11 in photo settings), and names listed twice for tiles: judge in the next capture.
- Merging with 585f3de: 3B's report lists each conflict and how to resolve it. Afterwards run `Scripts/dev check --only raw_errors`.
- Doc updates: AGENTS.md (7 static checkers); DESIGN-GUIDE (`report` and `succeeded`, one banner with a dismissal rule, when `.help` is allowed, `luttyAnnounce(group:)`).
- Check on screen: failure line, its popover and a fading result at narrow and wide widths; read-only export folder; an unplayable file in Full Screen Preview; menu bar and timeline tooltips; scrolling a long timeline.

## From 3C's wave 3 report (coordinator)

- Fix, wrong output: Composite drops the dissolve sound of a retimed clip (`CompositionPCMMixer`, about line 680); Match Audio measures loudness without transitions.
- Fix: saving a frame plan over an existing file fails after Replace is confirmed; exporting only a contact sheet twice fails the second time in the app.
- Measure draft render speed against real time.
- Merging with 585f3de: 3C's report lists each conflict and how to resolve it.
- Doc updates: CLI.md:106 (numbered frame sets, `setNumber`); README:103 (numbered sets, Reel playback); OPEN_ISSUES (Reels refuse retimed clips).
- Check on screen: Play on a new Reel, an edit while playing, scrubbing and looping, the Live chip when narrow, skipped-frames notice, Full-Quality Preview states, safe-zone guides, a retimed clip in a Reel, a second frame set, a Composite with a missing source.
