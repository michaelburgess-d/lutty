# Audit E — making new things

Area: project hub, Reel, Talk & Composite, Record, Live Stream, Menu Bar Companion, Cloud AI, Find Frames.

**How to read the evidence.** `[seen]` = I looked at the capture named. `[code]` = I read the lines cited; nobody has seen this state on screen in this audit. `[seen+code]` = both. *Inferred* marks a conclusion I drew from the code but could not observe. Paths are under `Sources/LuttyApp/` unless they start with `Sources/`. Captures are in `.build/ux/before-projects/shots/` unless a path is given.

## 1. Verdict

The machinery is strong: recording asks for permission, freezes, counts down and watches the disk; Cloud AI itemises what is sent and its maximum cost before sending. The weak part is **telling the truth about live state**: the app can say "Muted" to someone whose meeting can still hear them, show "Ready" over a black programme, and lose a menu-bar recording attempt without a word. First minutes are uneven, because each project kind has its own words, its own headline action and its own way of hiding errors. The one change that helps most is a single live-state indicator, shared by the window, the tray and the menu bar, that states recording, on air and microphone separately (proposal P1).

## 2. Findings

### Summary table

| ID | Severity | Area | Title | Criteria | Evidence | Size |
|---|---|---|---|---|---|---|
| E1 | Blocker | Live | "Muted" is shown on air, but the meeting still hears you | F1, R6, W1 | code | M |
| E2 | Blocker | Hub | Discard permanently deletes an unsaved project with no question or undo | R5 | code | S |
| E3 | Blocker | Menu bar | A failed Quick Capture says nothing where the person is looking | R2, F1 | code | M |
| E4 | Major | Live | The button that goes on air is labelled "On Air", above a card reading "Off Air" | W2, F1 | seen+code | S |
| E5 | Major | Live | You can go on air with a black programme while the panel says "Ready" | D4, R2, R3 | seen+code | M |
| E6 | Major | Live | On-air state disappears when you leave the Stream tab, and in the menu bar when also recording | R6 | code | M |
| E7 | Major | Live | Stream errors are hidden in a collapsed section | R2, R4 | code | S |
| E8 | Major | Live | "Edit in Capture" and "Configure Mic in Capture" lead to a tab this project does not have | T4, D3 | seen+code | L |
| E9 | Major | Live | Quitting while on air never asks | R5, I3 | code | S |
| E10 | Major | Record | Mute set while idle silences the next take, with almost no sign in the window | R6, F1 | code | S |
| E11 | Major | Record | A missing camera or microphone is silently replaced by the default | R2, D4 | code | M |
| E12 | Major | Record | Losing a source mid-take shows only a small yellow triangle | F1, R2, L5 | code | M |
| E13 | Major | Record | Unfinished takes are buried, and a failed recovery is shown with a tick | R2, F5, L5 | code | M |
| E14 | Major | Menu bar | "Record Too" can be switched on while on air, and does nothing | F1, R3 | code | S |
| E15 | Major | Shared | A blocked primary button is unreadable | A1, R3 | seen+code | S |
| E16 | Major | Reel | Play renders a draft first, and every edit throws it away | F1, F3, T1 | code | L |
| E17 | Major | Reel | One wait or error is repeated three or four times | L4, F2 | seen+code | M |
| E18 | Major | Reel | The product is called "Reel" and "Unify" at once | W1 | code | M |
| E19 | Major | Reel | A Reel starts as a landscape canvas | T1, D3 | seen+code | S |
| E20 | Major | Composite | The empty project has three filled buttons and no way to record | L1, D3, R1 | seen+code | M |
| E21 | Major | Composite | Export errors and notices appear only in the closed Output section | R2, F5 | code | S |
| E22 | Major | Composite | A title card's background and duration cannot be changed after it is added | T5, R5 | code | M |
| E23 | Major | Cloud AI | Failures are blue information notes with no next step | R2, L5 | seen+code | M |
| E24 | Major | Cloud AI | Price is not shown until you ask for a quote | D4 | seen+code | M |
| E25 | Major | Cloud AI | There is no spending limit by default, and the review sheet does not say so | D4 | code | M |
| E26 | Major | Cloud AI | Saving a key also switches Cloud AI on | D4, F1 | code | S |
| E27 | Major | Cloud AI | Edit asks for a file you have already selected | T2, R1 | seen+code | S |
| E28 | Major | Find Frames | The feature has no visible button | I5, D3 | code | S |
| E29 | Major | Find Frames | The inspector reads like a command reference | W3, L6, T1 | code | L |
| E30 | Major | Find Frames | Export is at the bottom of the scroll, not pinned | T7, I3 | code | M |
| E31 | Major | Find Frames | Visual Match reports a missing model the person cannot install | D4, R2, W3 | code | S–M |
| E32 | Major | All | Picker chevrons and small buttons are far below the target size | A3 | measured | M |
| E33 | Major | Menu bar | Popover text is 10–10.5 pt and buttons are 22 pt | A3, A4 | code | S |
| E34 | Minor | Live | The Sound summary implies Lutty sends your microphone | W1, F1 | seen+code | S |
| E35 | Minor | Live | The Stop cue ends the broadcast as well as the take | R5 | code | S |
| E36 | Minor | Live | Closing the output window ends the broadcast quietly | F1, R5 | code | S |
| E37 | Minor | Live | Tab is captured on the stage | A7 | code | S |
| E38 | Minor | Menu bar | On air is green here and red in the app; project kinds change name and colour | I4, W1 | code | S |
| E39 | Minor | Menu bar | One Option-click can go on air, and errors are silent | R2, R5 | code | S |
| E40 | Minor | Record | Notices beyond the first are hidden, and none can be dismissed | R4 | code | S |
| E41 | Minor | Record | Two overlapping "continue" routes after a take | D3, W2 | code | S |
| E42 | Minor | Record | Hard-coded colours for live state | I4 | code | S |
| E43 | Minor | Reel | Transition icons cover clip names; motion labels truncate | L2 | seen | S |
| E44 | Minor | Reel | Format is offered in three places | I1, L4 | seen+code | S |
| E45 | Minor | Reel | A failed export can sit in a closed section | R2 | code | S |
| E46 | Minor | Reel | A 3:4 grid-crop guide is offered for a 16:9 canvas | R3 | seen | S |
| E47 | Minor | Composite | Layout is chosen in three places; two reset buttons do the same thing | I1, W2 | seen+code | M |
| E48 | Minor | Composite | Accepting one suggested scene is right-click only | I5 | code | S |
| E49 | Minor | Composite | Opening Export marks the project as changed | F1 | seen | S |
| E50 | Minor | Composite | Each project kind cancels an export differently | I3 | code | S |
| E51 | Minor | Hub | The Live Stream card says "ON AIR" at rest | F1, W1 | seen | S |
| E52 | Minor | Hub | "Scratch", "package", "sidecar" and other internal words | W3 | code | S |
| E53 | Minor | Cloud AI | Money is shown to eight decimal places | W5 | seen+code | S |
| E54 | Minor | Cloud AI | The key sheet leads with a developer tool and no route to a key | W3, R1 | code | S |
| E55 | Minor | Cloud AI | Interrupted jobs need manual resuming; "Charge unresolved" is unexplained | R7, R2 | code | M |
| E56 | Minor | Cloud AI | Privacy says "Connected" without checking that a key exists | F1 | code | S |
| E57 | Minor | Find Frames | Its own disclosure and banner components, small dismiss buttons, no determinate progress | I3, A3, F3 | code | M |
| E58 | Minor | All | 19 controls have no tooltip and 7 only repeat their label | W4 | measured | S |
| E59 | Polish | Hub | Cards, Load Examples and the empty lower half feel unfinished | — | seen | S |
| E60 | Polish | All | Leftover wording: "Preflight", "stem", "Programme", "Show all 1 effects" | — | seen+code | S |

**Count: 3 Blocker, 30 Major, 25 Minor, 2 Polish (60).**

### Blockers

**E1 — "Muted" is shown on air, but the meeting still hears you.** `[code]`
- *Evidence:* `Record/RecordWorkspace.swift:3703` `setMicrophoneMuted` changes only the recording coordinator. `MenuBar/MenuBarCompanion.swift:535–544` still shows " On Air · Muted" and announces "microphone muted"; `MenuBar/MenuBarPopoverView.swift:546–554` shows a red "Muted" key. `Record/StreamPanel.swift` (Sound section) says the voice goes through the meeting app's own microphone, so Lutty is not in that path.
- *Why it matters:* someone presses Mute before saying something private, sees "Muted", and is heard by the whole call. It is the worst kind of wrong status.
- *Fix:* in `MenuBarCompanion`, drop the mute suffix from the On Air title and spoken label. In the popover, when on air and not recording, disable the key: label "Mic", tooltip "Your meeting app controls your microphone. Mute there." When recording as well, label it "Recording Mic" / "Recording Mic Off", tooltip "Silences your voice in the recording only. Your meeting can still hear you." Apply the same rule to the shortcut (`WorkspaceShortcuts.swift:526–530`) and the control strip.
- *Size:* M. *Risk:* low; a behaviour change for anyone pressing the shortcut on air, so show the reason as a notice.

**E2 — Discard permanently deletes an unsaved project.** `[code]`
- *Evidence:* `Project/ProjectHubView.swift:490–506` calls `onDiscard` directly, next to Restore; `Project/WorkspaceProject.swift:1692–1702`; `Sources/LuttyProject/ScratchProjectManager.swift:108–128` ends in `removeItem`, not the Bin. Its only warning is a tooltip.
- *Why it matters:* this banner appears after a crash, when the project is the only copy. One slip beside "Restore" destroys it.
- *Fix:* move it to the Bin (`FileManager.trashItem`) and ask first: "Move 'Untitled Reel' to the Bin?" / "It was never saved. Your original photos and videos are not affected." Buttons **Move to Bin**, **Cancel**. Rename the button to match. Keep `removeItem` for empty, automatic clean-up only. If the move fails, say so and keep the row.
- *Size:* S. *Risk:* low; `discardScratch` has other callers, so add a separate function.

**E3 — A failed Quick Capture says nothing where the person is looking.** `[code]`
- *Evidence:* `Record/RecordWorkspace.swift:3761–3788`: every failure sets `startError` and calls `onStatusNotice`. `startError` is drawn only at `Record/RecordPanel.swift:434`; the notice goes to the main window's status (`WorkspaceComposite.swift:58–62`). The menu bar is only refreshed.
- *Why it matters:* Quick Capture exists for when the window is hidden. The person presses it, starts talking, and finds later that nothing was recorded.
- *Fix:* add `lastStartFailure` to `MenuBarCompanion`. Show the `.warning` badge with title " Not Recording", and reopen the popover with a banner: the message, "Nothing was recorded.", and one action by cause (**Open System Settings**, **Choose Sources**, **Try Again**), dismissable. Play the system alert sound. Do the same when a start fails after the countdown (`:4123–4125`).
- *Size:* M. *Risk:* low.

### Major — Live Stream and live state

**E4 — "On Air" button above an "Off Air" card.** `[seen+code]` `project-stream.png`; `Record/StreamPanel.swift:346`.
- *Why:* at rest the biggest label on screen says you are live. When live, it says "Off Air". People will press it to check, and that broadcasts.
- *Fix:* `title: stream.isOnAir ? "Go Off Air" : "Go On Air"`. Make the same change in the menu bar key, palette, menus, Option-click and spoken names. State words "On Air" / "Off Air" then belong only to status.
- *Size:* S. *Risk:* tests or captures that match the label.

**E5 — You can go on air with a black programme.** `[seen+code]` `project-stream.png` shows "Ready · 1920×1080 · 30 fps" over an entirely black stage. The missing picture is partly a capture artefact (no camera permission), but the missing explanation is not. `Record/StreamWorkspace.swift:222–228` always says "Ready"; `goOnAir()` at `:317` checks neither permission nor sources.
- *Why:* the person learns about the black picture from the people in the meeting.
- *Fix:* add `readiness` to `StreamWorkspace`: camera allowed and present, screen chosen and allowed, output route available. Show it as a short checklist in the `PrimaryActionHeader` banner. If nothing in the current layout can produce a picture, block with "Allow the camera or choose a screen to go on air" and an action. If only one source is missing, allow it but say "Camera is off — people will see the screen only." Put the same message on the empty stage with its button.
- *Size:* M. *Risk:* do not block a layout that is deliberately a background or title card.

**E6 — On-air state disappears.** `[code]` The rail and other tabs have no on-air sign: I found no `isOnAir` use in `WorkspaceView`, and `StatusTrayModel.swift` ~433 and ~787 cover the Record page and recordings only. The live dot (`TabArtwork.swift:339`) belongs to the Record page's own title. `MenuBar/MenuBarCompanion.swift:484–507` returns before reaching the on-air branch when recording; the popover pill does the same (`MenuBarPopoverView.swift:160–178, 461–476`). Output continues after a tab change (`RecordMonitorPolicy`).
- *Why:* someone on air opens Media to find a file and forgets that the meeting still sees their screen.
- *Fix:* P1. At minimum, add a persistent red "On Air 12:04" pill to the top strip on every page, which opens Stream when clicked and offers **Go Off Air**. In the menu bar show "● 03:12 · On Air".
- *Size:* M. *Risk:* top-strip width; collapse to dot plus "On Air".

**E7 — Stream errors are hidden.** `[code]` `errorMessage` appears only inside the collapsible "Stream" section (`Record/StreamPanel.swift:402–407`) and has no dismiss. The fallback notice also appears as one truncated line (`:163–169`).
- *Fix:* move both to the `.banner` slot of `streamReadinessHeader` (`:352`), above the button, using the shared dismissable `LuttyBanner`. Text: what failed, "You are not on air.", next step.
- *Size:* S. *Risk:* none.

**E8 — "Edit in Capture" leads outside the project.** `[seen+code]` `Record/StreamPanel.swift:503–512, 738–746` set `record.section = .capture`, but `ProjectTabPolicy` never offers Capture in a Live Stream project, so the masthead then shows only "Stream". Source rows are read-only, and their ticks mean "selected", not "allowed".
- *Why:* choosing a camera is the first job in this project and it cannot be done here.
- *Fix:* P2. Reuse the source pickers from `RecordPanel` in the Stream Sources section and remove both buttons.
- *Size:* L. *Risk:* two views editing the same settings; keep `RecordWorkspace` as the only owner.

**E9 — Quitting while on air never asks.** `[code]` `ExportAppDelegate.swift:101, 145` go off air synchronously. Closing the project asks "Go Off Air and close this project?" (`Project/WorkspaceProject.swift:1261–1300`).
- *Fix:* before the other checks in `applicationShouldTerminate`: "You are on air. Quit Lutty?" / "People in your meeting will stop seeing your programme." **Go Off Air and Quit**, **Cancel**. Skip it for logout or shutdown if the system is already waiting.
- *Size:* S. *Risk:* must not stack on the recording alert; combine them when both are true.

### Major — Record and Menu Bar

**E10 — Mute carries into the next take.** `[code]` Mute can be set while idle and is applied to the new coordinator (`Record/RecordWorkspace.swift:4037, 4063`); it is reset only after a take or a failed start. In the window it shows only as a grey icon (`Record/RecordControlStrip.swift:100–105`).
- *Why:* a ten-minute talk recorded in silence cannot be recovered.
- *Fix:* add "Microphone is muted — your voice will not be recorded" with **Unmute** to the readiness notices and the countdown. During a take, show a labelled "Muted" chip in the strip and `RecordingStatusStage`. After 5 s of speech-level input while muted, say "You're muted" (best in class: Zoom, Meet).
- *Size:* S without speech detection. *Risk:* low. Detection must use the input level before the mute, which I have not checked is available.

**E11 — A missing device is silently replaced.** `[code]` `Record/RecordWorkspace.swift:3161–3180` falls back to the default; `sourcesDetail` (`Record/RecordPanel.swift:368–382`) says only "Mic".
- *Why:* the good microphone is unplugged, the laptop's is used, and nobody knows until playback.
- *Fix:* return the substitution from `resolve` and show a warning: "Shure MV7 isn't connected. Using MacBook Air Microphone." with **Choose Microphone**. Name the device in the section summary. Switch back when it reconnects, unless recording.
- *Size:* M. *Risk:* do not discard the saved choice.

**E12 — Losing a source mid-take is too quiet.** `[code]` `Record/RecordWorkspace.swift:4372–4382`; the triangle with tooltip at `Record/RecordControlStrip.swift:106–111`; a warning badge in the menu bar.
- *Fix:* show a banner on the stage and in the popover: "Camera disconnected at 02:14. Screen and microphone are still recording." with **Stop Recording** and **Keep Recording**. Post an accessibility announcement and one alert sound (off if system sound is being recorded). Keep the event as a mark in Review.
- *Size:* M. *Risk:* the banner must stay out of the captured screen; `updatePickerWindowExclusion` suggests a route.

**E13 — Unfinished takes are buried.** `[code]` They appear only in a nested disclosure (`Record/RecordPanel.swift:492–514`), and the scan runs when Capture opens or its folder changes (`Record/RecordWorkspace.swift:3440, 896`). `recoveryNotice` always uses the information style with `checkmark.circle` (`RecordPanel.swift:467–469`), even for "Couldn't recover…" (`RecordWorkspace.swift:3056–3065`). Success offers no way to open the take.
- *Why:* after a crash the person sees no sign that their recording survived.
- *Fix:* scan at launch and show a hub banner beside recoverable projects: "A recording from 14:32 was interrupted. 6 min 10 s can be recovered." **Recover**, **Show in Finder**, **Not Now**. Give the notice a severity. After success: "Recovered 'Take 3'." **Open Take**.
- *Size:* M. *Risk:* scan off the main thread; the folder may be on a missing disk.

**E14 — "Record Too" does nothing on air.** `[code]` It is read only inside `goOnAir()` (`Record/StreamWorkspace.swift:348–360`). The inspector disables it on air (`Record/StreamPanel.swift:434`), but the menu bar does not (`MenuBar/MenuBarCompanion.swift:623–631, 666–674, 802–805`) and lights up "Record Too On".
- *Why:* the person believes the session is being recorded.
- *Fix:* best: on air, make the key **Start Recording**, starting a take alongside the stream. Minimum: disable it with "Go off air to change this." Rename the setting "Record while on air".
- *Size:* S for the minimum. *Risk:* starting mid-stream needs a test of shared camera sessions.

**E33 — Popover text and buttons are too small.** `[code]` `microFont` is 10 pt (`Sources/LuttyDesignSystem/LuttyTheme.swift:30`), the deck label font is 10.5 pt, and buttons are 22×22. No popover capture exists.
- *Fix:* 11 pt minimum for both tokens, 28 pt buttons, and tooltips and focus rings on the footer and pills.
- *Size:* S. *Risk:* deck labels may wrap; check at the widest label.

### Major — shared

**E15 — A blocked primary button is unreadable.** `[seen+code]` `project-reel-compose.png` (Export Reel) and `project-composite-compose.png` (Export Composite); `Sources/LuttyDesignSystem/PrimaryActionHeader.swift:186–210` keeps the prominent style and only disables it. The result is dark ink on dimmed blue.
- *Fix:* when `blockedReason != nil`, use the neutral filled style with primary text at ≥4.5:1 and no accent. Style the reason as plain secondary text; style it as a link only when it has an action. Progress ("Analysing 6 of 6…") gets a progress row, not a link.
- *Size:* S. *Risk:* shared by every pane, so check all captures. This also removes one accent from empty panes (E20).

**E32 — Targets below 24 pt.** `[measured]` `ux_audit.py` on the nine project states: 46 controls under 24 pt and 100 from 24 to 27 pt. The main group is a 7×10 pt chevron plus 17 pt text for each picker (Canvas, Codec, Dynamic range, Preset, Frame rate and Output mode). "Show all N effects" is 16 pt high.
- *Fix:* in the shared menu-picker style, make the whole field one 28 pt target and hide the inner chevron from accessibility. Give text links a 24 pt minimum height.
- *Size:* M. *Risk:* some measured sizes may be the accessibility element rather than the clickable area; confirm by hit test.

### Major — Reel

**E16 — Play is not play.** `[code]` `UnifyTimeline.swift:80–103` and `UnifyWorkspace.swift:1360–1450`: Play renders a half-size draft, then plays it; an edit invalidates the draft. A draft failure is a triangle with a tooltip (`UnifyTimeline.swift:58–64`).
- *Why:* pacing is judged by watching. CapCut and Final Cut play at once.
- *Fix, in two steps:* (1) Make it honest: label the button "Render Preview" when no draft exists, with determinate progress and Cancel; render automatically after about 1 s idle; show failures in the status strip with **Try Again**. (2) Build live playback on the approach Composite already uses in `CompositePlaybackEngine`, with transitions at reduced quality.
- *Size:* M for step 1, L for step 2. *Risk:* preview and export must match; keep the draft render as "Full-quality preview". Automatic rendering needs a battery and thermal limit.

**E17 — One message, three or four times.** `[seen+code]` "Analysing 6 of 6…" appears four times in `project-reel-compose.png`. A planning error appears on the stage (`staleOverlay`), in `UnifyStatusStrip` and in the inspector banner.
- *Fix:* one owner per message. Progress: the status strip, plus a short reason under Export. Errors: the inspector banner; the stage shows only "Preview is out of date". Let warnings in the strip wrap to two lines.
- *Size:* M. *Risk:* low.

**E18 — "Reel" and "Unify".** `[code]` The tab says "Reel". People still meet "Unify" in: `UnifyBrowser.swift:346, 357, 674, 734`; `UnifyTimeline.swift:310`; `UnifyWorkspace.swift:1376, 1582, 1657, 1671` (including job names and the default filename "… Unify.mp4"); `ReelExportView.swift:312`; `ExportAppDelegate.swift:174, 180`; `WorkspaceProject.swift:347`; `MediaPanel.swift:476–478`; `SettingsInterfaceSection.swift:150`; `WorkspaceView.swift:1378–1379`; `WorkspaceShortcuts.swift:1015, 1047`; `CommandPalette.swift:1019, 1698`; `UnifyAutomation.swift:28, 35, 97, 177, 179`; `AutomationWorkspace.swift:1731`; `LuttyApp.swift:676`; `WorkflowNodeInspector.swift:212–215`; `WorkspaceWorkflowGraph.swift:215`; `WorkspaceBatchEnhance.swift:487`; `TabArtwork.swift:286`.
- *Fix:* "Reel" everywhere a person reads it. Quit alert: "Stop rendering the reel preview and quit?" Keep "unify" as a hidden palette search word. Use one noun for items, "shot": change "Files: Capped length", "Longest file" and "Clip audio".
- *Size:* M. *Risk:* do not rename saved identifiers, workflow action keys or CLI verbs.

**E19 — A Reel starts landscape.** `[seen+code]` `UnifyOptions` defaults to landscape 1080 (~204); `project-reel-export.png` shows 1920×1080. A suggestion corrects it later.
- *Fix:* for a new Reel project, choose the canvas from the media: mostly vertical → 9:16; otherwise ask once in the empty state with three picture tiles, **Vertical 9:16**, **Square 1:1**, **Wide 16:9**, with Vertical preselected.
- *Size:* S. *Risk:* new projects only; never change saved ones.

### Major — Talk & Composite

**E20 — The first minute has three filled buttons and no Record.** `[seen+code]` `project-composite-compose.png`: disabled Export Composite, "+ Add Source…" and "Add Sources…". The same action has two names ("One Recording…", "New from One Recording…"). The hub promises "Record and combine…", but `Record/CompositeStage.swift:164–197` has no Record action. The tray says "No matching media." in an empty project. The 1–9, Tab, N and B hints appear before there is media, over an invented 3 s scene.
- *Fix:* the empty stage holds the only filled button: **Record a Talk**, then secondary **Add Recordings…** and **Split One Recording…**. Hide timeline, scene list and hints until there is a source. Tray text: "Recordings you add appear here." In `CompositePanel.swift:484`, make Add Source… secondary; do the same for Accept All Roles (`:510`) and the per-row Accept.
- *Size:* M. *Risk:* low; the Capture tab is on by default in this project kind (`ProjectTabPolicy.defaultTabs`), so **Record a Talk** has somewhere to go.

**E21 — Export results are hidden.** `[code]` `exportError` and `notice` are drawn at `Record/CompositePanel.swift:1078` inside Output, which opens only while exporting (`:186–190`). When a failure ends the export, the forced opening ends too (*inferred*: it may close at that moment).
- *Fix:* show both in the header banner: "Export stopped: the disk is full. Your project is unchanged." **Choose Another Folder**, **Try Again**. Success: "Saved 'Talk.mp4' to Movies." **Show in Finder**.
- *Size:* S. *Risk:* none.

**E22 — Title cards are half editable.** `[code]` After adding a card, only Title, Subtitle, Speaker and Date can be changed (`Record/CompositePanel.swift` ~790–815); background and duration exist only in the form that adds it.
- *Fix:* use one `TitleCardEditor` for adding and editing. Buttons: **Add at Start**, **Add at Playhead** (now "At Start", "At Playhead"). Use a colour well with hex as secondary, and an "Insert Date" button instead of typing `{date}`.
- *Size:* M. *Risk:* changing duration moves later scenes; keep it one undo step.

### Major — Cloud AI

**E23 — Failures look like information.** `[seen+code]` `.build/ux/before/shots/video-generation*.png` show a blue note, "OpenRouter returned an unexpected response." `GenerationWorkspace.swift:1144–1148` puts every error into `message`, which is drawn as `.info` (`GenerationPanel.swift:253–272`). Wording comes from `Sources/LuttyGeneration/GenerationTypes.swift:223–250` ("HTTP n", "Keychain (code)", "A defensible upper price is unavailable…").
- *Fix:* store a notice with severity and action. Examples: "Couldn't load models. OpenRouter didn't answer as expected. Nothing was sent or charged. **Try Again**"; "OpenRouter didn't accept your key. **Replace Key**"; "This model doesn't publish a maximum price for these settings, so Lutty won't send it. **Choose Another Model**". Put codes under "Details". Say "Nothing was charged" only when that is known.
- *Size:* M. *Risk:* unknown-charge cases must use E55's wording.

**E24 — No price before the quote.** `[seen+code]` Tiles show no price (`GenerationPanel.swift:1212–1247`), and six "GPT Image" tiles look alike. The review button is nearly invisible when disabled (see E15). The Edit tab says "Choose a Cloud Edit model." with no model control in view.
- *Fix:* add "from about $0.04 per image" or "about $0.35 for 5 s" to tiles, using the published rate for the current settings, or "Price shown before you send". Put the difference between similar models on the tile ("Fast", "Best quality", version). Sort by price. Show the running estimate beside **Review Cost…**. Make "Choose a model" open the picker.
- *Size:* M. *Risk:* label as an estimate; the review sheet stays the authority.

**E25 — No spending limit by default.** `[code]` `GenerationBudget` defaults to no limits (`GenerationTypes.swift:162–171`). The review sheet lists limits only when set.
- *Why:* the per-job review is good, but repeated jobs add up unseen.
- *Fix:* ask for a monthly limit when connecting a key, preselecting a modest amount such as US$20, with "No limit" as an explicit choice. In review, always show "This month: $3.20 of $20" or "No monthly limit set. **Set Limit…**". Name the maximum on the button: **Approve up to $0.42**. Retitle "Local period spend" to "Spent this month from Lutty".
- *Size:* M. *Risk:* the default amount is an owner decision. Existing users keep "no limit" with the note.

**E26 — Saving a key also turns Cloud AI on.** `[code]` `enableCloudAIIfNeeded` (`GenerationWorkspace.swift:261–265`, called at `:488, 507, 530`), followed by a key-usage request. The sheet mentions neither.
- *Fix:* say it at the button: **Save Key and Turn On Cloud AI**, with "Lutty will contact OpenRouter to check the key. No pictures are sent." Confirm: "Cloud AI is on. Turn it off in Settings › Privacy."
- *Size:* S. *Risk:* none.

**E27 — "Use Current File" for a file already selected.** `[seen+code]` `GenerationPanel.swift:443, 498–508`.
- *Fix:* load the selected file as the draft when Edit opens and no draft exists, naming it: "Editing IMG_2041.jpg". Follow later selection changes only until the person edits the prompt; then offer **Switch to This File**. Nothing is uploaded.
- *Size:* S. *Risk:* never replace a draft with work in it.

### Major — Find Frames (no captures exist)

The DECISIONS.md rules (output forms, labels, timestamps, treatments, clean masters) are not questioned here.

**E28 — No visible button.** `[code]` Entry points: menu (`LuttyApp.swift:1006`), timecode right-click (`TransportView.swift:81`), context menu (`WorkflowActions.swift:605`), palette (`CommandPalette.swift:1295`) and the Go to Time popover.
- *Fix:* add a **Find Frames** icon button to the video transport beside the timecode, and to the video Export pane as "Save still frames…". Hide both for photos.
- *Size:* S. *Risk:* transport width; put it in overflow when narrow.

**E29 — The inspector reads like a command reference.** `[code]` `FrameFinder/FrameFinderInspector.swift:267, 765, 1096–1167, 1346, 1505`: "LOCATE", "WINDOW & PICK", "DELIVER", Anchor, Pick Mode, Symmetric ±, σ, Seed "Roll", Smart Weights & Limit, Candidate Limit, Regex, "Ctx", manifest names, and a large "Copy CLI Command" under the export button. The tray uses "Keep 1/Row", "−1f/+1f" and "Src".
- *Fix:* P3. Words: Anchor → "Moment", Window → "Search around it", Pick Mode → "Which frames", Smart Weights → "What makes a good frame" with **Sharp**, **Matches words**, **Varied**, Candidate Limit → "Frames to check", Ctx → "Nearby frames", Src → "Original". Move seed, σ, regex, weights and Copy CLI Command to Advanced.
- *Size:* L. *Risk:* saved plans and CLI names must not change; this is presentation only.

**E30 — Export is not pinned.** `[code]` Export is at the end of the inspector's scroll (~1346–1520) and needs a destination first. Other panes pin the action at the top with `PrimaryActionHeader`.
- *Fix:* use `PrimaryActionHeader`: "Export 12 Frames", consequence "PNG · full size · Pictures/Lutty Frames", blocked reasons "Find frames first" / "Choose a folder". Preselect the last folder.
- *Size:* M. *Risk:* low.

**E31 — A missing model nobody can install.** `[code]` `Sources/LuttySemantic/FrameFinder.swift:106–108` says "OpenCLIP is not configured." The model can only be set through `LUTTY_SEMANTIC_MODEL_DIR` (`Sources/LuttySemantic/SemanticModel.swift:249–258`).
- *Fix:* now: "Matching by subject and composition. Descriptions like 'laughing at the camera' may be less accurate." Show it as a note, not a warning. Later: offer the model through the existing `InlineModelDownloadPrompt`.
- *Size:* S for wording, M for the download. *Risk:* licence and size of the model.

### Minor

| ID | Evidence and why | Fix | Size · risk |
|---|---|---|---|
| E34 | `[seen+code]` `project-stream.png`: Sound summary reads "MacBook Air Microphone"; `StreamPanel.swift:688–770` ticks jobs that are not done. | Summary "Voice: your meeting app". Use numbered steps, and a tick only for a verified state. | S · none |
| E35 | `[code]` `StreamWorkspace.swift:666–673`: the global Stop cue also goes off air, so stopping a take drops the meeting. | When both run, Stop ends the recording only. Going off air has its own shortcut. Say which in the tooltip. | S · changes a habit; add to the changelog |
| E36 | `[code]` `OutputWindow.swift` and `StreamWorkspace.swift:427–437`: closing the output window goes off air and leaves only a caption. | Show "You're off air. The output window was closed." with **Go On Air Again** in the banner, window and menu bar. | S · low |
| E37 | `[code]` `StreamPanel.swift:179–193`: Tab is taken on stage, so keyboard users cannot leave. | Use another key for Cycle Focus, or let Escape release focus and Control-Tab leave. | S · shortcut change |
| E38 | `[code]` On air is the `success` colour in the popover and Live red in the app. Kinds are "Composite"/"Stream" there; tints differ from `ProjectKind.accentColor` (`ProjectTopStripPill.swift:6–17`). "Unmounted" and "Missing" mean one thing. | Use the `live` token, `ProjectKind` title and colour. Use "Not available". Rename the "Stream Deck" section "Live controls" (it is an Elgato product name). | S · none |
| E39 | `[code]` `MenuBarCompanion.swift:1134–1156`: Option-click can go on air at once; failures are silent. The key reads "Off Air" while live (`:537–544`). | Option-click should only stop. To start, open the popover with **Go On Air** focused. Route errors as in E3. | S · power users; offer a setting |
| E40 | `[code]` `RecordPanel.swift:477–490`: only the first notice is shown; the rest sit under "More Notices". | Show all errors, collapse only information, sort by severity and make each dismissable. | S · none |
| E41 | `[code]` `RecordReview.swift:594–631`: "Continue in Composite" and "Create Talk & Composite Project…" overlap. | Show one: **Edit This Take** (adds to the open project, or creates one). Put the other in its menu. | S · low |
| E42 | `[code]` `RecordReview.swift`, `RecordControlStrip.swift` and `CompositeTimeline.swift` use `.red`, `.yellow`, `.orange` and `.cyan`. | Theme tokens `live`, `warning`, `info`. Enlarge redo markers to a 24 pt target. | S · none |
| E43 | `[seen]` `project-reel-export.png`: transition icons cover names and durations. `project-reel-compose.png`: "Dissolve 0.8…tle Ken Burns". | Put transitions in the gap between shots. Use "Dissolve 0.8 s" on one line and "Gentle Ken Burns" on the next. | S · tile height |
| E44 | `[seen+code]` Format section, "Configure…" and "Full Export Settings →". | Compose keeps only canvas shape. Format becomes one summary line that opens Export. | S · low |
| E45 | `[code]` `UnifyPanel.swift:177–179`: `revealsReel` covers an active export but not `.failed`. | Add `.failed`, and show the error in the header banner. Also fix the "No exports yet — Format" link: "Choose format". | S · none |
| E46 | `[seen]` `project-reel-export.png`: "Show 3:4 Grid Crop on Reel" on a 16:9 canvas. "Reel Cover — Frame 0". | Show it for 9:16 only. Label "Cover: 0:00.0". | S · none |
| E47 | `[seen+code]` Scene picker, Layout grid and Studio toolbar all choose the layout. Reset Layout and Reset Layout Parts both call `resetStudioLayoutToTemplate()` (`CompositePanel.swift:161–165, 200–204`). | Put layout in the selected scene's section only. Keep one reset, "Reset Scene Layout". Merge Layout Parts and Part Styling. | M · nine sections become about six |
| E48 | `[code]` `CompositeTimeline.swift:457–482`: only right-click accepts or removes one suggestion. | Show ✓ and × on the selected suggestion, with Return and Delete. | S · none |
| E49 | `[seen]` `project-composite-export.png`: the unsaved dot appears after opening Export. Cause not traced. | Do not record derived defaults as edits when a pane appears. | S · confirm the cause |
| E50 | `[code]` Composite swaps Export for a red "Cancel Export"; Reel does it another way. | One running state in `PrimaryActionHeader`: bar, percentage, time left, neutral **Cancel**. | S · shared component |
| E51 | `[seen]` `hub-right.png`, `hub-left.png`: "ON AIR" badge on the resting card; "Present a live programme feed to a virtual display". | Badge "LIVE". Text: "Show your camera and screen together in Zoom, Teams or Meet." Use `secondary`, not `muted`, on badges. | S · none |
| E52 | `[code]` "Scratch", ".luttyproj package", "Project Notice", "Legacy Composite", "sidecar files", "Promote this temporary scratch project" (`ProjectHubView.swift`; `ProjectSettingsSheet` 302, 400, 419); "pointer.ndjson" (`RecordPanel.swift:1004`); "manifest"; "Window Occluded" (`RecordStage.swift:682, 914`). | "Unsaved project", "project file", the actual problem as the title, "Older Talk project", "edit files saved next to your media", "Save Project…", "pointer movements", "recording details", "The window is covered or minimised". | S · none |
| E53 | `[seen+code]` `GenerationSheets.swift:6–8` allows 2–8 decimals, so balances show eight. | Two decimals from $0.01 up; "less than $0.01" below. Exact value in Details. | S · round a maximum up, never down |
| E54 | `[code]` `GenerationSheets.swift:128–252`: "From gopass" is prominent, with file paths. No link to get a key. | Lead with the key field and **Get a Key from OpenRouter**. Put gopass under "Other ways". Say "Stored in your Mac's keychain." | S · opens a browser only on press |
| E55 | `[code]` After relaunch, paid jobs show "Not monitored" and need **Resume Monitoring**. Finished results may need a manual Download. "Charge unresolved" has no explanation. | Resume checking on launch when Cloud AI is on; show "Checking 2 cloud jobs". Text: "We couldn't confirm whether OpenRouter charged for this. **Check on OpenRouter**". | M · contacts OpenRouter at launch; respect the off switch |
| E56 | `[code]` `PrivacySettingsView.swift` ~205–208 shows "Connected · Keychain" from the source without `hasCredential`. "Not Determined" and "pinned HTTPS URLs" are system terms. | Check for the key: "No key saved" / "Key saved". Use "Not asked yet", "Off" and "Downloaded from Lutty's fixed list". | S · none |
| E57 | `[code]` `FrameFinderInspector.swift:182, 1873`: private `quietBanner` and `FrameFinderDisclosureBox`; 20×20 dismiss buttons; spinner only; 10 pt muted text. | Shared `LuttyBanner` and `LuttyDisclosure`, 24 pt minimum, "Saving 4 of 12" with Cancel. | M · do it with E29 |
| E58 | `[measured]` No tooltip on 19 controls, including Background, Screen, Content, Camera, Add Sources…, New from One Recording…, Preset, Frame rate and Output mode. Seven shot buttons repeat their label. Two controls have no name (`hub-left`, 16×16; `project-edit-export`, 6×169). | Add the consequence ("Sets how smooth movement looks. Meetings rarely show more than 30 fps."). Name both controls. | S · none |

### Polish

- **E59 — Hub finish.** `[seen]` `hub-right.png`: Load Examples is shorter than its neighbours and misaligned, and the lower half is empty. Match heights to 28 pt. Fill the space with recent projects as picture tiles, or centre the group when there are none. *S, no risk.*
- **E60 — Leftover wording.** `[seen+code]` "Preflight & Summary" → "Before You Export". "Filename stem" → "File name". The stage pill in `project-reel-export.png` repeats the summary, so remove it. The tab and its first section share a name ("Reel"/"Reel", "Stream"/"Stream"). "Show all 1 effects" → "Show 1 effect". "Me + screen" and "Presenter" should be one name. "-2×" and "-1s" need a true minus and a space ("−1 s"). *S, no risk.*

## 3. Structural proposals

**P1 — One live-state indicator everywhere** (solves E1, E6, E12, E38; supports E3, E10, E14). A single `LiveState` value drives the top strip, tray and menu bar.

```
Top strip, every page:  [● REC 03:12 | Mic on]  [◉ ON AIR 12:04 | Zoom window]
On air only:                                    [◉ ON AIR 12:04 | Voice: meeting app]
Click → popover:  Camera ✓   Screen ✓   Recording mic: On [Turn Off]
                  [Stop Recording]   [Go Off Air]
Menu bar:         ● 03:12 · On Air
```

Rules: recording and on air are always separate; "muted" always names what is muted; every indicator offers its own exit. The Zoom name is illustrative: show it only if Lutty knows the share target, otherwise "Output window".

**P2 — Live Stream as a complete project** (solves E5, E7, E8, E34).

```
┌ Go On Air ──────────────────────────────┐
│ ✓ Camera  FaceTime HD                   │
│ ! Screen  Not chosen   [Choose Screen]  │
│ ✓ Output  Lutty Output window           │
└─────────────────────────────────────────┘
Sources   camera ▾  screen ▾  (editable here)
Layout    one place only
In your meeting   1 Share "Lutty Output"  2 Use your meeting mic
Options ▸ preset, frame rate, record while on air
```

**P3 — Find Frames in three plain steps** (solves E29, E30, E57), keeping every owner-approved output.

```
[ Export 12 Frames ]   PNG · full size · Pictures/Lutty Frames
1 Where    ( At a time | At a word or subtitle | Looks like… )
2 Which    ( One frame | A sequence | Every … s )    search ± 2 s
3 Save as  look: Original / Edited / Both    labels ☐ time ☐ subtitle
Advanced ▸ scoring, seed, frames to check, regex, Copy CLI Command
```

Guide amendment suggested alongside these: *"A button that starts or stops a live state names the action (Go On Air). Status words (On Air, Muted) are used only for state that Lutty has verified, and say what they apply to."*

## 4. Keep

- **Recording start** `[code]`: permission → frozen frame → 3-2-1 → start (`RecordWorkspace.swift:3826–3889`); disk warnings and safe stop (`:4436–4482`); sleep handling; quitting while recording asks.
- **Discarding a take** `[code]` asks and uses the Bin. It is the model for E2.
- **Cloud AI review sheet** `[code]`: provider, model, files sent, estimate and approved maximum. "Nothing leaves this Mac until approved" is exactly right.
- **On-device model downloads** `[code]`: size, offline, low-disk and resume states said before the press.
- **Reel** `[seen+code]`: template preview on hover, Add All Shown, recovery row for failed files, live section summaries, undoable Clear.
- **Hub** `[seen+code]`: four clear kinds with number keys; reasons when a recent project is unavailable.
- **Hand-offs** `[code]`: "Create Reel Project from N Selected…" and "Consolidate Media into Project…".
- **Go Off Air question when closing a project** `[code]`; extend it to Quit (E9).
- **Find Frames candidate tray** `[code]` asks before replacing reviewed choices.

## 5. Not verified

**Baseline capture was incomplete when I finished.** The log's last line was "tray pass".
- I did not see any complex-project states.
- `tray-menus.png` is entirely white, so it shows nothing about the tray.
- The photo pass did not find its RAW thumbnail and logged that it was using the current file. I saw no separate photo captures.

**States with no capture, so findings are from code only:** Record Capture, countdown, recording and Review; on-air live state; menu bar and popover; Find Frames; Cloud AI set-up, key, budget and review sheets; model download prompts; unfinished-take and unsaved-project banners; Composite with media; Reel while drafting or after a failure.

**Needs a check on a real Mac before or during the fix**
- E1: join a test call, mute in Lutty, and confirm the call still hears you.
- E5: the black stage was captured without camera permission. Check what appears with permission and no camera.
- E12: how visible the triangle is, and whether a new banner would be recorded.
- E21: whether Output closes when an export fails.
- E32: measured sizes come from accessibility frames, not hit tests.
- E49: what marks the project as changed.

**Possible capture effects I did not report as faults:** dimmed title bar, window never key, missing camera and microphone permission.

**Privacy note for the coordinator.** The Cloud AI captures were made with a real OpenRouter key and show its balance. Do not commit or publish `.build/ux/before/shots/video-generation*.png`, and run later captures with no key.

I ran no builds or tests and did not launch the app. The only file I wrote is this report.
