# A: shell and first run

Paths are relative to the worktree. `B/` is `.build/ux/before/`, `P/` is `.build/ux/before-projects/`. "Code" means I read the lines cited. "Seen" means I looked at the capture named.

## 1. Verdict

The shell is thorough and mostly consistent, but it gives its space to chrome instead of the picture: a 720p clip fills about 13% of a 1710×1073 window. The first run offers four project types and an empty project before anyone sees a picture change. Saving is the weakest part: "Don't Save" doesn't do what it says, one click on "Discard" deletes a recovered project for good, and relaunching never returns to your work by default. Several commands share a shortcut or a name but do different things. **The one change that would help most: make the picture fill the stage by default (A1), then trim the lower chrome (S1).**

**A warning about the evidence.** The capture profile isn't a clean first launch. The app copied the Mac owner's real Lutty preferences into the capture profile: `.build/ui-capture/home/Library/Application Support/Lutty/Settings/overrides.json` has `migratedLegacyDefaults: true` and `appearance.theme: nearBlack`, while the capture script writes neither. So:
- The captures show **Near Black**, not the default **Neon** theme (`SettingsRegistry.swift:629-640`). Contrast figures from them don't cover the default theme.
- "1 changed" in Settings is an artefact. "Updated to 2.0.0-de…" in the status bar very probably is too (inferred: that tip needs an earlier saved version, `TimelyTips.swift:158-162`).
- The script's comment "first-launch defaults" is wrong. Fix this before the "after" captures by giving the capture app a preferences domain that is emptied on each run, or by setting the theme and first-run keys explicitly.

## 2. Findings

| ID | Title | Severity | Criteria | Size | Risk |
|---|---|---|---|---|---|
| A1 | The picture doesn't fill the stage by default | Major | L3 | S | Medium |
| A2 | "Discard" on a recovered project deletes it at once, for good | Blocker | R5 | S | Low |
| A3 | "Don't Save" at quit keeps the project, and it comes back | Major | R2, R5 | S | Medium |
| A4 | Relaunch never returns to your work by default | Major | R7 | S–M | Low |
| A5 | Start Page and Reopen Last Folder do nothing | Major | F1, D2 | S | Low |
| A6 | ⇧⌘S has three meanings | Major | D1, I3 | S | Low |
| A7 | ⌘O doesn't do what its menu item says | Major | D1 | S | Low |
| A8 | The Hub's main button leads to an empty project | Major | D3, T1 | M | Medium |
| A9 | Lower chrome keeps the stage below 45% at 1440×900 | Major | L3 | M | Medium |
| A10 | At the default window size, every top-strip label is hidden | Major | T7, L2 | M | Low |
| A11 | Composite's empty state sends people to an empty tray and blames a filter | Major | R1 | S | Low |
| A12 | The Stream button is named like a state | Major | W2, I3 | S | Low |
| A13 | Two filled accent buttons on Composite's first screen | Major | L1 | S | Low |
| A14 | Section headers sit 62 pt apart | Major | L8, L4 | S | Medium |
| A15 | "Collapse All" and other small text use the failing `muted` colour | Major | A1 | S | Low |
| A16 | The status-bar tip is cut to 132 pt beside empty space | Major | L2 | S | Low |
| A17 | The title says "Unsaved" before anything has changed | Major | W2 | S | Low |
| A18 | Status-bar toggles, undo and redo are 24 pt | Major | A3 | S | Low |
| A19 | The recovery banner can't be dismissed | Minor | R4, L1, W3 | S | Low |
| A20 | Reset UI acts at once, can't be undone, and looks like Compare | Minor | R5, A2 | S–M | Low |
| A21 | Project shortcuts are outside the Keys editor | Minor | D1, A7 | M | Medium |
| A22 | Old names remain in shortcuts, the palette and Settings | Minor | T8, W1 | S | Low |
| A23 | The Go menu is out of order and missing shortcuts | Minor | D1 | S | Low |
| A24 | The Quick Start checklist can't be finished with files or examples | Minor | D3 | S | Low |
| A25 | The tour offer never appears on the Hub | Minor | D3 | S | Low |
| A26 | Two kinds of "fit", three names | Minor | W1, I3 | S | Low |
| A27 | Search fields have no spoken name | Minor | A5 | S | Low |
| A28 | Revert shows a dot, not the edit count the guide asks for | Minor | L7 | M | Low |
| A29 | "Restore Near Black theme" is wrong | Minor | W4 | S | Low |
| A30 | The timeline tip covers the filmstrip | Minor | guide §5.4 | S | Low |
| A31 | File jargon on the Hub, in menus and in Project Settings | Minor | W3 | S | Low |
| A32 | The inspector resize strip is 6 pt wide | Minor | A3 | S | Low |
| A33 | The watermark footer costs 42 pt and cuts off content | Polish | L4 | S | Low |
| A34 | Masthead art reads as a smudge | Polish | – | S | Low |
| A35 | "Load Examples" sits out of line with its neighbours | Polish | L8 | S | None |
| A36 | The same thing is named or offered several times | Polish | I3 | M | Low |
| A37 | Command Palette: weak first list, bare "No matches." | Polish | T8, R1 | S | Low |
| A38 | Settings › Interface wording and grouping | Polish | W1, W3 | S | Low |
| A39 | Activity's compact badge reads "3p" or "2r" | Polish | W2 | S | None |

### Work and saving

**A2. "Discard" on a recovered project deletes it at once, for good** (Blocker)
- **Evidence (code):** `ProjectHubView.swift:493-506` calls `discardScratchProject` (`WorkspaceProject.swift:1692-1703`), which removes the package. There is no confirmation and no undo. The button sits next to Restore at the same compact size. The only warning is in the tooltip.
- **Why it matters:** this banner appears after a crash or a quit, when the project may be the only copy of the edits. A slip of a few points loses them.
- **Fix:** move the package to the Trash with `FileManager.trashItem`, and show an `UndoNotice` ("Moved 'Beach edit' to the Trash. Undo"). If the Trash fails, ask first: "Delete 'Beach edit'? Its edits can't be recovered. Your original photos and videos aren't affected." Rename the button "Move to Trash". `UndoNoticeCenter` already serves Styles (`StylesPanel.swift:103`), so the Hub needs the same `.undoNoticeBanner` host.
- **Risk:** low. Check the library store is closed before the move.

**A3. "Don't Save" at quit keeps the project, and it comes back** (Major)
- **Evidence (code):** the quit alert says "Your changes will be lost if you don't save them" (`ExportAppDelegate.swift:211`). "Don't Save" only returns `true` (line 222). `closeProjectForQuit` (`WorkspaceProject.swift:1249-1258`) then flushes and keeps the package. Close Project with the same answer does discard it (line 1229). At next launch the Hub should therefore offer to recover what the person chose to drop. I haven't seen the relaunch itself; that step is inferred.
- **Why it matters:** the message is untrue, and someone who meant to drop private footage edits hasn't.
- **Fix:** carry a `discardScratch` flag from the alert to `closeProjectForQuit(discardScratch:)` and use the same teardown as Close Project. If S3 is adopted, this alert goes away.
- **Risk:** medium. This path deletes data, so add a test that covers Save, Don't Save and Cancel.

**A4. Relaunch never returns to your work by default** (Major)
- **Evidence (code):** `interface.reopenLastProject` defaults to off (`LuttySettings.swift:863`), so `routeStartupProject` ends on the Hub (`WorkspaceProject.swift:84-92`). The comment there cites a plan ("Decision D-5"). I found no such entry in `DECISIONS.md`, so treat this as an earlier plan choice being changed and tell the owner.
- **Fix:** turn it on by default. Reopen the last project with its file and tab, including an unsaved one. Keep ⌥ at launch, or the setting, for the Hub. If the project can't be opened, land on the Hub and say why.
- **Risk:** low. Capture and command-line flags are handled earlier in the same function.

**A17. The title says "Unsaved" before anything has changed** (Major)
- **Evidence:** seen in `P/shots/project-edit-media.png` and `B/shots/video-batch.png`. Code: `ProjectSessionStore.swift:88-92` returns "Unsaved" for any untitled scratch project without checking `hasUserMutations`. Named projects do check it (line 94).
- **Why it matters:** the first words a new person reads are a warning about work they haven't done.
- **Fix:** apply the `hasUserMutations` check in both branches. Better, use "Not saved yet" only once there are edits.

**A19. The recovery banner can't be dismissed** (Minor)
- **Evidence (code):** `RecoverableScratchBannerView`, `ProjectHubView.swift:419-520`, has no dismiss action. Each row also has its own filled accent "Restore", next to the accent Start button. The wording is "Recover Unsaved Scratch Project" and "temporary scratch package".
- **Fix:** use `LuttyBanner` with a `×` that hides it until the next launch. Make Restore a tonal button. Text: "Pick up where you left off" / "2 projects weren't saved last time." Tooltip: "Reopen 'Beach edit' and keep editing."

**A20. Reset UI acts at once, can't be undone, and looks like Compare** (Minor)
- **Evidence:** seen in `B/shots/video-batch.png`: an unlabelled split-rectangle icon beside Activity, the same shape as Compare in the transport bar. Code: `WorkspaceResetUI.swift:62-69` resets the layout and every section's open state.
- **Fix:** remove it from the status bar and keep it in the View menu, the palette and Settings. Save the previous `LayoutPreferences` and section sets, and offer "Layout reset. Undo".

### Picture and layout

**A1. The picture doesn't fill the stage by default** (Major)
- **Evidence:** seen in `P/shots/project-edit-media.png`: a 1280×720 clip is drawn at about 640×360 pt in a stage about 1254×690 pt, or 12.6% of the window. In `B/shots/video-batch.png` the clip is about 480×270 pt, or 7%. Code: `ViewportZoomStore.zoomMode` starts as `.fitToActual` (`WorkspaceStores.swift:129`) and `fitToActualZoomFactor` is capped at `min(1, actual)` (`PreviewOverlays.swift:316-318`). On a Retina screen, a 1080p clip can't exceed 960×540 pt.
- **The tool misses this:** `ux_audit.py` reports L3 as 51.8% because it measures the stage, not the picture.
- **Why it matters:** the picture is what people judge. Phone clips and social exports are the common case, and they look like thumbnails. Lightroom, Photos and Final Cut all fit to the window by default.
- **Fix:** make `.fit` the initial mode, and use it in `fit()` and in the resets at `WorkspaceLoading.swift:1143` and `WorkspaceShortcuts.swift:1241`. Keep `2` for Actual Size. Show "Fit" in the readout, with the real scale in the tooltip. Change `ux_audit.py` to measure the picture rect.
- **Risk:** medium. This reverses a Plan 131 choice (it isn't in `DECISIONS.md`). Upscaling softens small clips, so the readout must stay honest. Check mask, crop and text overlays at zooms above 100%.

**A9. Lower chrome keeps the stage below 45% at 1440×900** (Major)
- **Evidence (calculated from code, not captured):** rail 56, inspector 396 at this width (`LayoutPreferences.automaticInspectorWidth`), strip 34, transport 34, timeline about 134, media strip 112, status bar about 35.

| Window | Stage | Stage share | Largest 16:9 picture |
|---|---|---|---|
| 1440×900 | 987×520 | 40% | 37% |
| 1280×800 | 827×420 | 34% | 31% |

- **Why it matters:** even with A1 fixed, L3 fails for every video.
- **Fix:** S1. A partial step is to use 368 pt for the automatic inspector below 1600 pt wide.
- **Note for the criterion:** a 16:9 picture can only just reach 45% at 1440×900 with a 368 pt inspector. I suggest stating L3 as 45% for the stage and 40% for a 16:9 picture.

**A10. At the default window size, every top-strip label is hidden** (Major)
- **Evidence (code):** the default window is 1120×740 (`LuttyApp.swift:35`), which leaves a column about 667 pt wide. `PreviewTopStrip.swift:315-320` hides labels below 880 (project), 820 (Guides), 780 (Add Media), 760 (Enhance and Revert) and 700 (Frame).
- **Why it matters:** the first window someone opens shows a row of unlabelled icons, including Enhance, the most useful button for a newcomer.
- **Fix:** hide labels by importance: Guides, then Frame, then Add Media, then the project name. Never hide Enhance. Raise the default window to 1440×900, limited to the screen's visible frame.

**A14. Section headers sit 62 pt apart** (Major)
- **Evidence:** seen in `B/crops/video-settings--inspector.png`: six headers fill 370 pt with nothing between them. Code: the stack spacing is 20 (`WorkspacePane.swift:215`, `LuttyTheme.sectionSpacing`), and each section adds 14 above its 28 pt header (`LuttyDisclosure.swift:265`). The gap is 34; guide §3 says 16–20.
- **Fix:** remove the extra 14 pt for collapsed sections and keep about 6 pt above an expanded one. Headers then repeat every 48 pt or so.
- **Risk:** medium, since it moves every inspector. Recapture all tabs.

**A33. The watermark footer costs 42 pt and cuts off content** (Polish)
- **Evidence:** seen in `B/crops/video-settings--expanded-p1--inspector.png`, where "Option-click icon" is sliced by the footer. Code: `WorkspacePane.swift:122-133`. The badge repeats the tab name already shown in the rail and masthead.
- **Fix (guide amendment, §5.6):** place the wordmark at the end of the scrolled content, and drop the tab badge.

**A34. Masthead art reads as a smudge** (Polish)
- **Evidence:** seen in the same crop as a dark patch left of Collapse All. Code: `TabArtwork` at 28% opacity in at most 72 pt (`TabArtwork.swift:32-44`).
- **Fix:** remove it from the masthead. Keep the "Tab Artwork" setting, which also controls the Hub and stage backdrops (`WorkspaceStage.swift:55`, `ProjectHubView.swift:46`).

**A30. The timeline tip covers the filmstrip** (Minor)
- **Evidence:** seen in `B/shots/video-batch.png`, "Drag ends to trim · B to split" over the last thumbnails. Text at `WorkspaceTray.swift:911-913`. Its `×` is about 16×16 pt.
- **Fix:** show it in the transport bar or the ruler row, with a 24 pt `×`. Hide it after the first trim or split, as guide §5.4 asks.

**A32. The inspector resize strip is 6 pt wide** (Minor)
- **Evidence (code):** `WorkspacePane.swift:225` and `:293`.
- **Fix:** keep the 1 pt line and widen the invisible area to 10–12 pt, mostly on the preview side so it doesn't cover the inspector's scroll bar.

### First run

**A8. The Hub's main button leads to an empty project** (Major)
- **Evidence:** seen in `P/shots/hub-left.png`. "Start Photo & Video" is the only accent button and opens an empty project, where Open Folder must then be pressed. "Load Examples", the only route to an instant result, is last and quietest. A strip reading "Export produces… Tools: Media · Styles · Video…" sits between the choice and the button. The lower 45% of the window is empty.
- **Why it matters:** T1 and T9 depend on this screen. Someone new must understand four project types before seeing a picture.
- **Fix:** S2. A smaller step: rename the button "Choose Photos & Videos…" and have it open the file panel, then create the project. Put "Start Empty" in its menu, and cut the "Tools" line.
- **Risk:** medium. Guide §5.3 names `Start …` as the CTA, so this is a guide amendment.

**A24. The Quick Start checklist can't be finished with files or examples** (Minor)
- **Evidence (code):** `checkFolderMilestone` needs `currentFolder != nil` (`TimelyTips.swift:516-519`).
- **Fix:** complete the step when `workspace.media` isn't empty, and rename it "Add photos or videos". Change its title in `TutorialViews.swift` too.

**A25. The tour offer never appears on the Hub** (Minor)
- **Evidence:** seen in `P/shots/hub-left.png`: the footer has only "No project open" and the version. Code: the Hub's status model isn't given a tip (`InfoTray.swift:125-139`). In a project, the tour has the lowest priority of the three tip kinds (`TimelyTips.swift:151-154`).
- **Fix:** until the tour is done or dismissed, show one quiet line under the Hub buttons: "New to Lutty? Take the 2-minute tour." with a `×`.

**A35. "Load Examples" sits out of line with its neighbours** (Polish)
- **Evidence:** seen in `P/shots/hub-left.png`; its AX frame is 32 pt high beside 36 pt buttons. Code: `ProjectHubView.swift:646` and `:668-677`.
- **Fix:** give all three the same height. A `minHeight` parameter on `LuttyIconButton` is enough.

**A31. File jargon on the Hub, in menus and in Project Settings** (Minor)
- **Evidence:** seen on the Hub: "Drop a .luttyproj package, folder, or media files anywhere here to begin." and "Saved .luttyproj projects". Code: "Flush pending edits and checkpoint the project database." (Save Project help, `LuttyApp.swift:560`); "Save the new project name to project.json" and "Sidecar JSON files are preserved." (`ProjectSettingsSheet.swift`).
- **Fix:** "Drop photos, videos, a folder or a Lutty project here." / "Projects you save appear here." / "Save this project now." / "Change the project's name." / "Nothing you've edited is deleted."

### Commands and shortcuts

**A6. ⇧⌘S has three meanings** (Major)
- **Evidence:** `B/menus/main-menu-bar.txt` lists ⇧⌘S on both Save Project As… and Save Frame to Exports. Code: the key monitor runs before the menus (`WorkspaceShortcuts.swift:373-381`). With a video in front, ⇧⌘S runs `.grabFrame`, which calls `saveCurrentFrame()` (`:909`). That is the action of a third item, "Save Frame As…" (`LuttyApp.swift:986`).
- **Why it matters:** someone pressing the standard Save As shortcut gets a frame-saving panel.
- **Fix:** leave ⇧⌘S to Save Project As. Give Save Frame ⌥⌘S after checking it is free in every scope, and have the shortcut and its menu item call the same function (`saveCurrentFrameToExports`).
- **Risk:** low. Custom key profiles must keep their own binding.

**A7. ⌘O doesn't do what its menu item says** (Major)
- **Evidence (code):** File › "Open Folder as Project…" shows ⌘O (`LuttyApp.swift:533-534`) and starts a new project. Pressing ⌘O runs `openFolder()` (`WorkspaceShortcuts.swift:645`), which adds the folder to the **current** project when one is open (`WorkspaceLoading.swift:364-370`).
- **Fix:** add File › "Open Folder…" (⌘O) that calls `openFolder()`, and leave "Open Folder as New Project…" without a shortcut.

**A21. Project shortcuts are outside the Keys editor** (Minor)
- **Evidence (code):** ⇧⌘N, ⇧⌘O, ⌘S, ⇧⌘S, ⌘W and ⌥⌘, are typed into `LuttyApp.swift:558-596` and again into `CommandPalette.swift:100-110`. `ShortcutChord.isReserved` (`Shortcuts.swift:95-99`) covers only a few plain ⌘ keys. Settings › Keys therefore can't show them, change them, or warn about a clash, which is how A6 got through.
- **Fix:** add these as `ShortcutAction` cases and have the menus, palette and top-strip pill read from the profile. Add a test that no two actions active together share a chord.

**A22. Old names remain in shortcuts, the palette and Settings** (Minor)
- **Evidence (code):** `Shortcuts.swift:257-263`: "Go to Styles › Frame", "Go to Unify", "Go to AI Generation". The palette labels reel styles "Unify" (`CommandPalette.swift:1698`). What's New says "Open Compose › Composite." (`UpdatesPanel.swift`). The visible names are Reel, Composite and Cloud AI. ⇧⌘M also still cycles through the retired Rows size (`Shortcuts.swift:667-672`); I haven't seen what that press looks like.
- **Fix:** "Go to Reel or Composite", "Go to Cloud AI", "Go to Frame"; palette label "Reel"; cycle Strip and Grid only. Keep the old words as search keywords.

**A23. The Go menu is out of order and missing shortcuts** (Minor)
- **Evidence:** `B/menus/main-menu-bar.txt`. The rail's tabs come first, then Settings and Help, then TouchUp, Frame, Effects, Audio, Workflows and Updates, away from their parent tabs. Settings and Help show no shortcut, though both have one. Video, TouchUp and Effects have none at all. File and Safe-Zone Guides have doubled separators.
- **Fix:** list each sub-page under its tab, in rail order. Show the existing shortcuts and add a Go to Video action. Remove the doubled separators.

**A26. Two kinds of "fit", three names** (Minor)
- **Evidence (code):** the Media menu's "Zoom to Fit" (`1`) calls `fit()`, which the viewer menu calls "Fit to Actual Size", next to "Zoom to Fill Viewport" and "Actual Size (100% pixels)" (`PreviewOverlays.swift:640-672`, `:1083-1106`).
- **Fix:** with A1 done, offer two: "Fit" (`1`) and "Actual Size" (`2`), in both menus.

**A37. Command Palette: weak first list, bare "No matches."** (Polish)
- **Evidence (code):** with no history, an empty search lists every command in title order (`CommandPalette.swift:354-366`). A failed search says only "No matches." (`:1637`). The list has no icons, though entries mix styles, tabs, settings and files.
- **Fix:** start with Open Folder, Enhance, Export, Undo and the tour. For no result: "Nothing matches 'xyz'. Search Help" with a link. Add an icon per kind.

### Dead or misleading controls

**A5. Start Page and Reopen Last Folder do nothing** (Major)
- **Evidence:** seen in `B/crops/video-settings--expanded-p1--inspector.png`, with Reopen Last Folder ticked. Code: startup skips both (`WorkspaceLoading.swift:224-227`). `resolveStartupPage` (`:254`) has no caller in `Sources/`, and `reopenLastFolder` is only read and written by the settings code.
- **Why it matters:** a ticked box that has no effect makes people doubt the rest of Settings.
- **Fix:** remove both rows, the note under them and `resolveStartupPage`. Keep the keys readable so old backups import. General's header summary should show the reopen choice instead of "Media". A4 covers what people want here.

**A11. Composite's empty state sends people to an empty tray and blames a filter** (Major)
- **Evidence:** seen in `P/shots/project-composite-compose.png`: "Click or drag media from the tray below" above a tray that says "No matching media." with a filter icon, in a project with no media and no filter. Code: `CompositeStage.swift:193`, `CompositeTimeline.swift:557`, `MediaSelector.swift:342`.
- **Fix:** when `workspace.media` is empty, the tray says "No media yet" with "Add Media…", and the stage says "Add a camera, screen or video file to start." Say "No matching media" only when a filter is on, always with Clear Filters.

**A12. The Stream button is named like a state** (Major)
- **Evidence:** seen in `P/shots/project-stream.png`: a filled button reading "On Air" above a line reading "Off Air". Code: `StreamPanel.swift:341-346`, and the same pair in `MenuBarPopoverView.swift:538`.
- **Why it matters:** this is the worst place in the app to be unsure whether you are live.
- **Fix:** "Go On Air" and "Stop Stream" (or "Go Off Air"). Leave the state line and the red pill as they are. The project's close alert already says "Go Off Air".

**A13. Two filled accent buttons on Composite's first screen** (Major)
- **Evidence:** seen in `P/shots/project-composite-compose.png`: "Add Source…" in the inspector and "Add Sources…" on the stage, plus a dimmed accent Export. Code: `CompositeStage.swift:200-201`.
- **Fix:** keep the accent on the stage button while the project is empty and make the inspector's tonal. Use one label, "Add Sources…", in both places and in Export's "Open Sources in Composite".

**A29. "Restore Near Black theme" is wrong** (Minor)
- **Evidence (code):** Reset Appearance's tooltip says it restores Near Black (`SettingsInterfaceSection.swift:71`). `resetAppearance` clears the override, and the default is Neon (`LuttySettings.swift:1161`, `:859`).
- **Fix:** "Restore the Neon theme, Tab Artwork and notification defaults", with the name read from the registry.

### Status bar, text and access

**A15. "Collapse All" and other small text use the failing `muted` colour** (Major)
- **Evidence:** seen in `B/crops/video-settings--inspector.png`. Code: `TabArtwork.swift:939` uses `muted` for an 11 pt button label on every tab. `LuttyBanner`'s `×` and the chevron on Add Media use it too. The audit tool measures the lowest `muted` contrast at 2.06:1.
- **Fix:** use `secondary` wherever the text or icon does something. This is in addition to the `muted` amendment already in `UX-CRITERIA.md`.

**A16. The status-bar tip is cut to 132 pt beside empty space** (Major)
- **Evidence:** seen in `B/shots/video-batch.png`, "Updated to 2.0.0-de…" with about 960 pt free to its right. Code: `maxWidth: compact ? 132 : nil` (`InfoTray.swift:637`, `:653`), and `trayRow` always passes `compactTip: true`. The message is an artefact in this capture, but every tip is cut the same way.
- **Fix:** pass `compactTip: false` in the first `ViewThatFits` choice and `true` in the fallbacks.

**A18. Status-bar toggles, undo and redo are 24 pt** (Major)
- **Evidence:** AX frames in `B/ax/00-launch.txt`. The bar is on every screen, and these are its most used controls.
- **Fix:** 28×28 targets with the same icons. The bar is about 35 pt high, so it doesn't need to grow. Guide §5.2 sets 24×24 for this row, so this is a guide amendment.

**A27. Search fields have no spoken name** (Minor)
- **Evidence:** `ux_audit.py --list A5` lists the Settings, Styles and Media search fields. Code: `LuttySearchField` passes only a placeholder to a plain `TextField` (`LuttyChromeKit.swift:102-120`).
- **Fix:** add `.accessibilityLabel(placeholder)` in `configuredField`. That fixes every search field at once. The unnamed 6 pt wide buttons in the same list appear to be system scroll-bar parts (inferred) and can be ignored.

**A28. Revert shows a dot, not the edit count the guide asks for** (Minor)
- **Evidence (code):** `StageRevertEditsButton`, `PreviewTopStrip.swift:541-546`. Its tooltip says "No edits to reset." where the menu says "No edits to revert."
- **Fix:** pass an edit count and show it in the amber badge from guide §5.4. Speak it: "Revert Edits, 3 edits". Use "revert" in both places.

**A36. The same thing is named or offered several times** (Polish)
- **Evidence:** seen in `P/shots/project-edit-media.png`: Media in the rail, masthead, watermark and status toggle; Open Folder and Add Files in the inspector as well as Add Media in the strip. In `P/shots/project-reel-compose.png`, "Analysing 6 of 6…" appears in four places. In the Composite capture, "Presenter with Thumbnail" appears four or five times. Hiding the inspector has four routes, including Expand Preview.
- **Fix:** show analysis progress once, on the stage, and let the disabled button's reason point to it. Remove Expand Preview from the strip, since the Inspector toggle does the same job. Drop the watermark badge (A33).

**A38. Settings › Interface wording and grouping** (Polish)
- **Evidence:** seen in `B/crops/video-settings--expanded-p1--inspector.png` and `-p2-`. Capitals are mixed ("Reopen last project on launch" beside "Reopen Last Folder"). Under Workspace Layout, "Side" and "Preview" don't say what they affect. "Hidden" is a tick box under each overlay, so ticking it turns the overlay off. The empty state says "No settings are currently overridden." The export item is titled "Export Settings… (All settings — shortcuts are exported separately)".
- **Fix:** sentence-style labels throughout: "Inspector side", "Preview layout", "Show info overlay" (ticked means shown), "You haven't changed any settings.", "Export Settings…" with the note in its tooltip.

**A39. Activity's compact badge reads "3p" or "2r"** (Polish)
- **Evidence (code):** `BackgroundJobsTray.swift:44-66`.
- **Fix:** in the narrow layout, show the number with a pause or download icon.

## 3. Structural proposals

**S1. One shelf under the picture instead of two** (fixes A9)

Today the timeline (about 134 pt) and the media strip (112 pt) are stacked. With a video open, show the timeline and shrink the media strip to one 56 pt row of thumbnails with no file names. Hovering or focusing the row shows names. A photo keeps the full strip and has no timeline.

```
┌────┬──────────────┬──────────────────────────────────────────┐
│rail│ inspector    │ Project ▾  Add Media ▾   Enhance  Revert │ 34
│ 56 │ 368          ├──────────────────────────────────────────┤
│    │              │                                          │
│    │              │                 PICTURE                  │ ~575
│    │              │                (fills stage)             │
│    │              ├──────────────────────────────────────────┤
│    │              │ ▶ ───●──────────  0:03 / 0:10   Compare  │ 34
│    │              │ timeline: picture + sound                │ ~134
│    │              │ ▢ ▢ ▣ ▢ ▢ ▢  media row                   │ 56
├────┴──────────────┴──────────────────────────────────────────┤
│ status                                                       │ 35
└──────────────────────────────────────────────────────────────┘
```
At 1440×900 the stage becomes about 1015×575 pt, or 45% of the window. Size L. Risk medium: resizing, Cull and Composite all rely on the current strip height.

**S2. A Hub that starts with the picture** (fixes A8, A25, A31, A35)

```
                         Lutty
              What would you like to work on?
 ┌──────────────────────────────────────────────────────────┐
 │        Drop photos or videos here                        │
 │   [ Choose Photos & Videos… ]    Try with Examples       │
 └──────────────────────────────────────────────────────────┘
   Make:  (•) Photo & Video   ( ) Reel   ( ) Composite   ( ) Stream

   Continue
   ▦ Beach edit   ▦ Interview   ▦ Launch reel      Open Project…

   New to Lutty? Take the 2-minute tour.                    ×
```
- Photo & Video stays selected, so nobody has to choose a type to begin. Changing the type changes the main button: "Choose Clips…", "Add Sources…", "Set Up Stream".
- Returning people see "Continue" at the top, with thumbnails, above the drop area.
- "Try with Examples" opens a graded example with Enhance ready to press, which gets T1 to two steps.
- Size L. It changes guide §5.3 (mode cards and the `Start …` button), so it needs the owner's agreement.

**S3. Projects that are always saved** (fixes A2, A3, A4, A17, A19)

Lutty already saves edits continuously and can recover them, but still talks as if work could be lost. Treat a new project as a normal project in a "Lutty Projects" folder from its first edit.
- No "Unsaved", no save question at quit, no recovery banner. Relaunch opens the last project.
- "Save Project As…" becomes "Move or Rename…". Deleting means moving to the Trash.
- Untitled projects with no edits are removed quietly, as now.

Size L. Risk medium to high: it touches storage and migration, and it changes the project lifecycle, so it needs an owner decision. Do A2–A4 first, since they are small and don't depend on it.

## 4. Keep

- The preview, transport and tray keep their place and state when tabs change.
- Disabled controls give a reason, through `ActionAvailability`, in menus, tooltips and the palette. A disabled Export links to what is missing.
- One Undo menu names the step, respects text fields, and covers reel, composite and media edits. History shows the file and the before and after values.
- Closing or quitting while recording, on air or exporting asks first, with a safe default.
- Edits save continuously. Recent projects show missing files and unmounted disks.
- Hub keyboard control: 1–4, arrow keys and Return.
- Settings: the single-row tabs, search across sections with breadcrumbs and a link to the palette, the "Changed only" filter, per-row and per-section reset, and the import preview.
- Keys: search by pressing a chord, conflict resolution in the row, and the exported cheat sheet.
- Help: resume a tutorial, and return to your own project after a practice one.
- Activity: plain pause reasons, filters, Cancel All. The export notice says where the file went and offers Show in Finder.
- Distinct status-bar icons, the centred picture, a strip with no divider bars, and inspector width that snaps and can be adjusted by VoiceOver.
- The rail's "Aa" is the `textformat` symbol the guide asks for, not raw text. It needs no change.

## 5. Not verified

**States not captured when I finished.** The Settings pages were the last usable captures. Help and the tray menus were logged but their images had been removed, and the photo, tray and complex passes were queued to run again once the Mac is unlocked (`.build/ux/when-unlocked.sh`):
- Help, Updates and the running tutorial.
- The whole photo, tray and complex passes: filter and Enhance popovers, timeline hidden, Expand Preview, full screen, after Reset UI, and the History popover.
- Settings sub-tabs other than Interface, which I read only in part, in code.

I reviewed Help, Updates, History, Activity, the export notice, the palette and the empty media stage from code only.

**Never seen in any capture:** the recovery banner, the quit and close alerts, the Project Settings sheet, the Command Palette on screen, and a true first launch in the Neon theme.

**Calculated only:** the 1440×900 and 1280×800 layouts, and the labels hidden at 1120×740.

**Needs a person:**
- Whether ⌘W closes the project when the window is active. The menu dump shows Close Project without a shortcut and a disabled system Close with ⌘W, but the capture window is never active.
- What comes back after "Don't Save" at quit and a relaunch (A3).
- Whether Stream's black stage explains itself once camera permission is given. The capture has no permission.
- Focus visibility, VoiceOver order and T9.
