# Open issues

This file lists what is still open. Delivered work is in [CHANGELOG.md](CHANGELOG.md).

## v2.4 trials · 29 December 2026

- [Mac studio trials](../Plans/roadmaps/v2.4.0.md#mac-studio-trials--29-december-2026) still need a handheld orbit around an object, independently measured room dimensions and larger asset trials. Review visible content before sharing. LAZ requires local LASzip or PDAL. The scene editor uses the study and supplied props. Splats remain experimental.

- [3D acceptance checks](../Plans/roadmaps/v2.4.0.md#lutty-3d-on-mac) cover the sample object and generated room. Verify physical dimensions separately. Object Capture needs supported hardware. GLB includes the base colour texture.

- [The ten scenario checks](../Plans/roadmaps/v2.4.0.md#implementation-checks--28-december-2026) distinguish generated trials from real camera, display and player checks. Keep the originals until you have reviewed the result.
- **RAW comparisons** use a reduced SDR preview. At 100% each preview pixel occupies one display pixel. Inspect the exported file for fine detail.
- **Draft recovery** requires the recipe attached to the draft and all contributing RAWs. Restore other missing files or relink them before replay.

## Serious faults found by the scenario investigation · 25 December 2026

All are described in [what to fix first](../Plans/scenarios/investigation.md), with the evidence. Each line goes when its fix reaches `main`.

- **Recording sync** — Preview can show a take with mismatched timing. Undo individual timing edits in Video and use Remove Passage in Composite. Imported Record takes block export and passage removal when overlapping streams drift apart. Independently assembled composites keep their warning.
- **Stalled storage** — A blocked filesystem call can outlive the CLI wait. Check the queue before retrying a publication. A stuck analysis can hold up later analysis in the same worker.
- **Drone clips:** Originals dragged out of Media still hold the location and serial number. Lutty now says so when you drag one out or show it in Finder.

## Hiding learners in a class recording · 25 December 2026

- **Hide Participants is an editing aid.** Only simulated classes were tested. Watch and listen before sharing, even with no open questions. See [Remove Regions](../Plans/12-remove-regions-NEXT.md) for the advanced v2.4 work.
- **Someone who fades in** over more than about 10 seconds can be missed.
- **Where a lot moves,** such as a film or a moving teacher, Lutty can't tell when someone appears. It asks you to watch that whole part, so if you show it without watching, a learner may show too.
- **What a shared screen shows** isn't checked once you choose Show Screen. A learner's name or face inside it stays.
- **Two people without names** who swap places in the same box may be taken for one.
- **A small name label or notice** that comes and goes over a shared screen in under two seconds can be missed.
- **The other tabs show the recording itself,** as does a second display. Hide Participants covers only what Composite draws. Exporting the recording on its own, saving or copying a frame from it, and sending it to Cloud AI are refused.
- **The recording itself can still be given away:** dragging it out of Media, Show in Finder, or passing on a project that holds a copy of it. A new project made from it starts with Hide Participants off, and the command line covers people only with `--project` or a Composite file.
- **Speed or cuts made in Video** can bring back a part that Composite had trimmed. The export then isn't refused for that part's open question, but the part stays covered.
- **Saving over the recording,** changing its date, or copying it to most USB sticks and memory cards, asks every question again, even when the picture is the same.
- **Taking back the improved draft's Hide Participants** turns it off, even after questions were answered.
- **A replaced screen** can't be used with Hide Participants, because nobody has looked for people in it. Lutty refuses the export and says what to do.
- **The sound isn't changed,** so learners can still be heard. The recording itself isn't changed either.
- **A screen of only code** may not be recognised. Add it with Add Section or `--add-section`. Films and moving teachers give more questions, and the teacher's picture can be cropped loosely.
- **Changing the project's type** to Reel or Photo & Video stops covering people.
- **Every video in Media is refused** while Hide Participants is on in a Composite project, even one the Composite doesn't use. On the command line, one covered file refuses these commands for the whole project.
- **A blurred title card** can still use a part of the recording that was taken out with Remove Passage or trimmed in Video.
- **Not seen in the open app yet:** the Privacy Check list with Show Screen and Me.

## Lutty Snap for iPhone (Plan 190) · 25 December 2026

- **Not tried on a phone:** speed, heat, colour, Photos access, gestures, large text, VoiceOver, the Action button and WhatsApp. `Scripts/snap/phone.py` is untested too.
- **Making a clip may be slow:** on a busy Mac, 15 seconds of 4K HDR took 20 seconds. The target is 5 on the phone. Snap starts early to hide some of it.
- **The trim screen** shows single frames and can't play the clip.
- **Looks from the Mac by AirDrop** aren't built.
- **A photo chosen with All Photos** when Photos access is refused isn't kept in Sent.

## Photos, iPhone and Copy for WhatsApp (Plan 191) · 25 December 2026

- **Photos and iPhone sources:** check on a real iPhone and Photos library. The list is in [Plan 191](../Plans/191-iphone-to-mac-NEXT.md).
- **HDR** of edited and slow-motion clips from Photos is unproven, and a ProRAW photo without a JPEG or HEIC can be imported but not opened.
- **Copy for WhatsApp** hasn't been pasted into WhatsApp itself.
- **`export run --copy`** leaves out Reel covers, and `export quick` after a run with mixed settings remembers only the first file's.

## Style & Send: files, carousel and Reel (Plan 149) · 25 December 2026

- **Slow to show on reopening:** tiles stayed empty for over six seconds after reopening a project, on a very busy Mac. Time it once on a quiet one.
- **Needs a person:** dragging a tile, its right-click menu, a single video, and a set of 300 files.
- **Not tested:** sending, Stop, Retry, quitting while a Reel is being prepared and switching project have no automated test. Speed with a large set or 4K clips is unknown.

## Repeated shots, Suggest Ten, Check Exposure and the Shared list · 25 December 2026

The [build 1402 checks](../Plans/roadmaps/v2.3.0.md#release-checks) used examples and a simulated Reel. Large shoots and physical cards still need testing.

- **Reels:** a clip with no spare footage ends off the beat. Steady, constant sound is scored on picture alone. Edit for Me encodes grades on the main thread, which may stall with many files.
- **Suggest Ten** hasn't been tried on a real shoot of about 200 photos.
- **Check Exposure** can count vivid colours in a RAW as lost.
- **Shared list:** when another file has its old place, a moved original is found only if it was shared after 25 December 2026 and is still on the same disk.
- **Clip Sequences** in Shared can reopen the retained film and its sequence. External subtitle files and other supporting assets still need to be kept separately.
- **No kept copy** is made when the card is already gone as the share is recorded, or for an original that was relinked without one. A file changed before its first copy loses the earlier version.
- **Undo after reopening a relinked item** leaves the list on the new place. A Relink choice isn't remembered if the project's drive is away.
- **A photo shared from the system's temporary folder** counts as the original while it exists.
- **`shared.json`** is limited to 8 MB.
- **Kept copies haven't been tested** with real cards, exFAT, FAT file times after a time-zone change, or a damaged list replaced during clean-up.

## Linked looks, colour changes and Remembered Tweaks (Plans 153, 151 and 92) · 25 December 2026

- **Still to check in the app** are the Remembered Tweaks chips and suggestions after learning from a shoot.
- **Remembered Tweaks**, found by reading the code and not reproduced:
  - Tweaks saved with "Use on this file now" still stop when Normalise Source is turned off.
  - Automation replays Auto Adjust and Enhance without them.
  - If the saved tweaks file is damaged, Auto Adjust and Enhance run without them and don't say so.
  - `lutty-cli --project` can't run `auto bias save-from`, and undoing `picture reset` there doesn't restore what it measures from.
  - After Update Remembered Tweaks, an Enhance chip can show as edited by hand.

## Collections (Plan 179) · 25 December 2026

- **Needs a person:** dragging, right-click menus, VoiceOver and Full Keyboard Access.
- **Automation doesn't record collection changes.** Undo and the command line cover them. Whether it should is the owner's decision.
- **Proof preview and search have not been opened in the app.**
- **Picture search in a collection is untested on real footage,** because no search model is installed here. It also loads the whole saved picture index into memory.
- **⌘Z on a relink** that changed a collection is proved by a test, not in the app.

## Shot volume (Plan 140) · 25 December 2026

- **Needs a person:** listening, hover, the cursor, ⌥-drag, Increase Contrast, VoiceOver, and that dragging while playing never restarts playback.
- **No test covers** undo within half a second, interrupted drags or switching clips during a drag.
- **Preview not compared:** exports of clips without shot volumes are identical to v2.2.0, but the preview was not compared.

## Live classes, drafts and callouts · 25 December 2026

- **Not tried on real hardware:** losing a camera or screen on air, changing displays, sleep and wake. By hand: attach slides in a new Live Stream project and press ⌘W, which should ask to save; on air, unplug the camera and plug it in; on air, sleep and wake the Mac.
- **Callouts** don't show in Composite thumbnails, which also show the original while comparing. One exactly at the trim start stays put when the trim is turned off. Selecting a scene doesn't clear a selected callout.
- **Remove Passage** can't cut a part that crosses a gap or freeze frame made in Video. It hasn't been looked at in the open app, and where the Level Dialogue button appears has no automated test.

## Level Dialogue, ducking and Composite sound (Plans 21 and 141) · 25 December 2026

- **Needs a person listening:** nobody has heard any of this yet. Noise taken for speech could dip the music.
- **Very loud mixes** can differ slightly between preview and export, because the preview limits each voice rather than the whole mix.
- **A long Composite voice** is read again after a trim, and the first export shows no progress while it is read.
- **The "crossfade shortened" note** may appear when another limit is the cause.
- **Pan law** for live mono voices is not settled.

## Snapshots, workflows and masks (Plans 123, 142 and 144) · 25 December 2026

- **Not tried in the app:** Composite Undo while recording, the mask bar, and ⌘Z after restoring a snapshot.
- **Snapshots:** undoing the first snapshot of an unedited file leaves an empty saved edit behind. The list can be out of date if a file is relinked while History is open.
- **Title cards:** a workflow recorded over an existing opening title card replays the card over the recording instead of moving it.
- **Masks:** a video track that starts late can still be reported as untracked.
- **`project consolidate --dry-run`** reads the manifest again during a relink.
- **Not covered by tests:** mask fixes for variable frame rate and late-starting clips, and relink fixes for Shot Match references and paired JPEGs.

## Relinking and checked exports (Plan 99) · 25 December 2026

- **MKV quick check:** doesn't decode the sound, and can take up to 35 seconds.
- **Late-start mask tracks made before this version** can show as not fully tracked until they are tracked again. Exports handle them.
- **Replacing a project on a disk that can't swap files:** a crash between the two renames leaves the old project as a hidden `.lutty-replaced-*.tmp` beside it. Nothing restores it yet.
- **Undoing a relink** can point another file's Shot Match at the wrong file if it already used the replacement. The picture stays the same until it is matched again.
- **Relinking many files at once** reads every edit once per file, so it is slow in a large project.
- **Collections** can't show a virtual copy's edits. They refuse it and say so.
- **Takes recorded as separate files:** ordinary timeline cuts still put one file out of step with the others. Transcript cuts refuse, unless the file was copied out of its take's folder.
- **Undoing Unlink Look** links the files again even if their looks have since been changed separately.
- **Export reports** are lost when Lutty closes. Reel and Composite exports have no Show Last Export Report, their banner doesn't mention warnings (Activity does), and a Composite exported to the same file again shows no message.
- **See Report** opens only after leaving full-screen preview.
- **`lutty-cli --project X export inspect JOB`** can't find the job; give it the file. Reel, Composite and cover exports leave the check out of their JSON.
- **Slow or sleeping disks** can pause the Export tab, which looks for its files while drawing.
- **A queued export of a virtual copy with `{name}` text** uses the new name if the copy is renamed before it renders.
- **Save Captions stays off** if every word's picture is cut, even when an L cut leaves words audible.
- **Stalled video decoder resources.** The video reader bounds the caller’s wait and queues cleanup behind the read. A permanently blocked AVFoundation call can still retain its decoder. Production export now times the video read separately from ongoing audio progress. Generated cancellation and timeout tests pass. Check the original intermittent stall on real media. After a test timeout check for a leftover `swiftpm-testing-helper`.
- **Transcript editing, virtual copies, following moved files and undo between commands** haven't been tried by a person in the app.
- **Very large photos** are decoded in full to check them, on the shared thread pool.
- **Reports** are lost when Lutty quits.
- **Needs a person:** Escape in the Activity popover, quitting and then cancelling, read-only projects, and originals on a disconnected disk.

## Replacing a passage and Drafts (Plan 167) · 25 December 2026

- **Replace Screen:** a replacement video moved in Finder isn't followed; use Relink. A replaced range left over a gap has no special handling.
- **Deleting a shot without closing the gap** under a Replace Voice range makes the export refuse, with a message. Restoring a snapshot from before a voice file was relinked can ask for the file again.
- **Replace Voice:** Captions over a replaced passage are refused: export the video, then transcribe that file. Reel and Composite exports refuse these clips: export the clip first.
- **Replace Voice recording** was tested with a generated source, not a real microphone.
- **Recording a take in Replace Voice** hasn't been tried in the running app. The rest of Replace Screen, Replace Voice and Drafts has.

## Clip Sequences, DJI drones and guides · 25 December 2026

- **Avata 2:** not checked with a real drone, by cable (internal storage and microSD) or card reader.
- **Dragging clips out** needs a manual check.
- **A Sony left on USB with its card in a reader** can make a card command wait up to 12 seconds. `--card` avoids it.
- **Clip edges:** transitions near a clip's edge get shorter. Clips in differing audio formats may differ slightly in loudness.
- **Title cards** may overlap the film's own opening text. Their preview shows stabilisation only if the film is already analysed.

## Shortcut guide (Plan 189) · 23 December 2026

These need a person:

- **VoiceOver:** open the guide with `?`, read the list, press `?` again and close it with Escape. Each step should be announced.
- **A keyboard that isn't US:** `?`, `⌃1`–`⌃3` and the keys on their badges.
- **`⌃1`–`⌃3` on a Mac that uses them to switch desktops:** macOS takes them first. Settings › Shortcuts can change them.
- **The feel of it:** looking up a key and pressing it straight from the guide.

## Found while reducing the tests · 22 December 2026

- **The Camera page's own "imported" mark has no test:** `CameraDesk.finish` is in the app target. The command line's path is tested.
- **Loudness inside a Reel dissolve** is only compared between live playback and export, never with a fixed value.
- **Blank style tiles, seen once:** on the first launch of the downloaded v2.1.0, the tiles on Styles stayed blank until the tab was left and opened again. They are now drawn at a higher priority (`StyleTile.swift`), which is the likely cause but isn't proven.
- **Deep blues at three extremes:** with Saturation and Black Point at their highest and Contrast at its lowest, neighbouring steps of a few deep blues swap brightness by up to 0.0008. The gamut limit in `StyleKernels.swift` clips a colour there on purpose, to keep its hue. Left as it is.
- **Posters and covers** never carry a location, even when it is asked for (`StillExport.swift`).
- **A slow microphone clock isn't corrected until it is half a second out:** a take records how fast each clock ran (`clockDriftPPM`, `clockRateRatio`), but nothing reads those values. When the sound falls 500 ms behind, or a buffer is lost, silence brings it back in step; until then it slips by up to that much. Composite is to correct it from the recorded speeds, once a 30-minute take on real equipment shows that they are right (`DECISIONS.md`).
- **A long Spot Heal stroke across strong edges looks wrong:** on the RX100 flower photo, a stroke from the window across the leaf to the pot copies from flower petals or leaf edges, and a strong contrast style still shows some blue at its end. Healing no longer makes colours far more vivid than either place (`RetouchKernels.healedColor`), but one source for the whole stroke (`resolveSpotHealOffset`) can't suit it. Choosing a source for each part of a long stroke would. Small spots are fine.
- **First tiles in Style & Send can still shift slightly:** a RAW with Camera RAW (linear) input and Auto on can change by up to 10 levels of 255 when the exact picture arrives. Other tiles keep their colours.
- **Quicker Cull steps, for a person to try:** Shift-click a range straight after marking, and stop on a photo with Auto on, which now arrives about 0.6 s after stopping.
- **Choosing on a real card is untested:** time to the first picture, scoring over the cable, fetching ahead, pulling the card out and Style Photos were only tried on a pretend one, in neither USB mode.
- **VoiceOver in Cull, Camera and Style & Send:** names, hints and keys were checked by script, not by a person.

## UX overhaul · 22 December 2026

Criteria are in [UX-CRITERIA.md](UX-CRITERIA.md).

**Known gaps**
- **Reels refuse retimed clips** — A clip with a speed change, freeze frame, Silent shot or changed frame rate can't join a Reel, in the export too. The app and CLI say why.
- **Slow motion looks less smooth in the viewer** — With Automatic, Frame Blending or Optical Flow, the viewer repeats source frames where Save Frame and the export make new ones between them. Nearest Frame matches everywhere.
- **Automation doesn't record Composite scene edits**, including title card edits.
- **Composite previews** play a clip's equaliser and noise edits only where the clip has a dissolve. For other clips the preview leaves out equaliser, limiter and gain above the file's own level; the export includes them. Composite exports ignore Normalise.
- **Brighten Face** lightens whole people unless the photo carries the camera's skin mask. A real face mask is new engine work.
- **Typing on the picture** doesn't cover mirrored cards or text parts placed on a Composite layout. Automatic correction, text replacement and Writing Tools are off while typing there.
- **Layout Studio handles** take the keyboard after a click only, because Tab cycles its parts.
- **A tutorial cut short by a crash** leaves its practice project on the Hub as unsaved work.
- **The CLI can't read an open project** — The app locks a project while editing, so read-only commands such as `media missing relink-folder --dry-run` get `E_PROJECT_LOCKED`. Shared reads need a change to the lock design.
- **A moved project opened read-only** shows the right links, but edits to files inside the package appear only once it is opened normally. SQLite may still make its own lock files beside it.
- **Small targets on an edited timeline** — Title and moment bars are 15–16 pt tall, effect chips 16 pt tall and cut buttons 16 pt wide, below the 24 pt in the criteria.
- **Quitting during a long media copy** waits for the copy to finish.
- **Volume for each shot** is planned separately ([Plan 140](../Plans/140-volume-for-each-shot-NEXT.md)).

**Not checked (nobody has clicked through the finished app)**
- **Focus and buttons:** the focus ring inside button styles, tooltips on disabled controls, controls dimmed twice, `⌃Return` on tiles, section-header popovers attached to a `Menu`, style previews on keyboard focus.
- **Values:** Return inside the speed popover (Done is the default button), focus after typing, "Black Point" with Auto and `↺` showing.
- **Timeline:** trimming in and out with linked audio, Escape mid-drag, bringing trimmed footage back, `B` held across both lanes, a shot about 30 pt wide, a trim beside a dissolve, Split Here's position, holding an arrow key on a shot edge (reloads the timeline at each step), and losing the key release while `B` is held.
- **Typing on the picture:** a wrapped, outlined title at Fit and 200%, `{date}` as one unit, Space, `B` and Delete while typing, each way to finish followed by one `⌘Z`, and all four card fields.
- **Reels:** Play on a new Reel, an edit while playing, scrubbing and looping, the Live chip when narrow, the skipped-frames notice, Full-Quality Preview, and how fast a draft Reel renders.
- **Projects:** `⌘W` with a panel in front, Space under Full Keyboard Access, Escape in Full Screen Preview, cancelling and quitting a tutorial, the Batch tutorial from start to finish.
- **Export and menu bar:** retrying and cancelling part of an export run, a read-only export folder, dropping several files on the menu bar icon with Enhance & Export, Share when the save panel stays open.
- **Failures:** the failure line, its popover and a fading result at narrow and wide widths; the Spending Limits sheet when the limits can't be read.
- **Speed:** scrolling dense lists and a long timeline.

**Needs hardware or hands**
- A camera or microphone unplugged mid-take; closing the output window on air; the notification fallback on an unsigned build; menu bar redraw rate in a long recording.
- Typing on the picture with Japanese input, dictation and the emoji picker.
- Changing the sound output device while a Reel plays live.
- The Composite preview's sound on a retimed clip with a dissolve, while playing, seeking, shuttling and changing speed.
- The menu bar popover's tooltips.

## Sony A7C II · 22 December 2026

Plans and evidence are in `Plans/sony-a7c2/`. How to run the camera checks: `Plans/sony-a7c2/camera-checks.md`.

**Not tested with the camera**

- Lutty's own receiver over a real network. The camera's side was tested with a separate test receiver, and Lutty's own setup and removal were tested on the camera by USB. The receiver itself has only had connections from this Mac.
- A phone that is locked, a hotspot that has gone to sleep, and a pause between photos longer than 4 minutes.
- `camera detect` with the camera in Mass Storage, USB Streaming and MTP.
- macOS's question about removable volumes, answered in the real app with Allow and with Don't Allow, and whether it is asked when no camera is connected. The real camera ran in an app started from T3 Code, which already had that access.
- Pulling the cable during a copy, ejecting while the card is being read, and sleep and wake.
- One photo having the same ID by USB, on the card and over Wi-Fi when the camera and Mac are in different time zones.
- Protected photos, and any clip with a real Shot Mark.
- Opening Lutty from the cable alone using Image Capture's "Connecting this camera opens" option (try before building a background helper).

**Built, but seen only with a simulated camera**

- Receiving on the Camera screen, touch focus, clips and sending a look from Shoot. The receiving screens ran with a pretend receiver, and the real one passed its own tests, but the two have not run together with a camera.
- Pasting into WhatsApp, Save to Photos, Share and Import, started from the Camera screen.
- Putting the camera's settings back on sleep and when the window closes, and closing the receiver on quit. The code that holds back sleep for up to 10 seconds has only been compiled.
- A real `.HIF` photo, above all one shot in HLG, whose colours are not tested.
- The notice when a camera is connected while a project is open, and the ⇧⌘K shortcut.

**Limits**

- If Lutty is killed or crashes while it holds the camera, the settings it changed stay changed. Seen on the camera with a forced stop. Quitting and leaving the Camera screen put them back.
- `Scripts/ui-capture/lutty_ui.py` separates files but not preferences, so a captured Lutty can change the real app's preferences. A pretend camera no longer does. Other features may.
- The crop shown on a proof in Shoot can differ slightly from the delivered file, which places it again on the full picture.
- Receiving is tied to one address of the Mac. When that changes, set it up again by USB.
- Turning receiving off leaves a "Lutty" entry without a password in the camera's server list. The camera cannot clear an entry over USB.
- The macOS firewall can block receiving. With it on, a connection to `camera receive` on this Mac's network address opened but got no answer, while the same build worked on loopback. Lutty was not in the firewall's list, so that is the likely cause, not a proven one. Someone has to press Allow, or add Lutty in System Settings › Network › Firewall › Options. Lutty has no Apple signing identity, so macOS may ask again after each update.
- Lutty puts the camera's settings back after a lost cable once the camera is connected again. If Lutty quits before that, the original values are lost. If a setting was changed on the camera in between, Lutty's older value replaces it.
- Received files must prove that they are complete. On 110 real JPEG, RAW and MP4 files from the camera the check accepted every whole one and refused all 330 cut copies. HEIF was tested with a made-up file only.
- Gyro stabilisation corrects turning, not travel. A long lens on a close subject while walking stays shaky.
- S&Q clips carry no motion data and use picture analysis.

**Slow test, not in camera code**

- `audioWaveformAndProductionExportUseEditedSound` reaches its 60 second limit, also on its own. Not compared with `main`. To be checked on the merged build.

**Clips that would settle open questions,** handheld, 10 to 15 seconds each: 24 to 35 mm walking with everything beyond 10 m, the same with Active SteadyShot, quick pans at 1/500 s, 70 mm or longer standing still, the camera held upright, and any clip with two or three Shot Marks.

## Performance overhaul · 22 December 2026 (Plan 125)

**Targets missed:** 26 of 39 CLI targets, and most of the app's. The numbers are in `Plans/125-performance-overhaul-NEXT.md`.

- **PNG stills** (`still.frame-24mp`, `frame-raw`, `preview-render`, `retouched-render`) — ImageIO compresses PNGs on one thread, and that is most of the time. A parallel writer took 24 MP frames from 1.77 s to 0.69 s, but was left out: pictures with a look or dithering came out one 8-bit level different in about 5% of values. Core Image's writer rounds images it doesn't know to be opaque in a way that no public render call reproduced.
- **Plain video export** (`video.export-1080p-60s`, and probably `4k10`) — ffmpeg needs 10.0 s for the same hardware transcode, and Lutty takes 9.6 to 9.8 s. The media engine is the limit.
- **Edited, cleaned-up and Composite exports, `unify.run`** — The export worker mostly waits for the GPU and encoder. In audio clean-up, RNNoise is the largest CPU cost.
- **Retouched export** — 1.6× against a 3.5× target. Core Image rebuilds the graph for the border-matched heal on every frame, which costs about 7 ms.
- **App** — The new design uses up most of what the performance work gained: slider drags keep the main thread about 69% busy (78% in v2.0.0, 55% before the merge), the first picture takes 0.9 s (0.7 s), and tab switches have about 25 ms more to build (more with VoiceOver on). Two places to start: `WorkspaceTray.toolsRow`, which `ViewThatFits` builds up to seven times to find one that fits, and `InspectorColumnLayout`, whose ZStack alignment walks the whole panel.
- **Normalise with Isolate Voice isn't repeatable** — Apple's voice isolation gives one of two slightly different results for the same sound, in v2.0.0 as well: about 0.02 dB apart in level. An export up to nearly three minutes long (48 kHz stereo) still writes exactly what it measured. A longer one isolates the voice again on each pass, so its level could be out by that much. Why it only shows with Normalise on isn't known.
- **Library and project commands, thumbnails, shots, moments, cull, stabilise, waveform and depth** — Between unchanged and 2.8× faster, below target. The remaining time wasn't broken down.

**Not checked**

- The new build wasn't inspected visually with `lutty_ui.py`. The UI benchmark drove every tab, selection, sliders and scrubbing without a failure.
- There is no LuttyApp test target, so these need a person at the app: a late Spot Heal result keeping the current selection, poster tiles after a rescan, the muted audio meter, and Composite scrubbing back and forth.
- Composite preview and Stream with repeated source frames have no direct comparison with the old build.

**Behaviour change, accepted by the owner:** Transition frames can differ from earlier versions by one source frame next to a cut or a gap in variable-frame-rate video. The export now picks the frame nearest in time, as the preview does.

**Found on the way, present before this work**

- `video.optical-flow-slow` doesn't produce the same frames twice, in the old build either (2 to 8 of 538 frames).

## Still open from earlier work · checked against the code 23 December 2026

**Fixable in code**

- **Shot Match hides contrast inside its tone curve** – The Contrast value stays at zero, so the match can't be adjusted from there (`ShotMatcher.swift`, `ShotMatch.swift`).
- **`lutty-cli` has no Info.plist**, so macOS has no usage text to show for camera and microphone (`Package.swift`).
- **Some MP4s tagged `hev1` may not open** – Only the MKV path retags to `hvc1` (`Matroska.swift`). Settle it with one such file.
- **Multi shows HDR as SDR** – Its cells are drawn as plain images (`MultiPreviewPlayback.swift`).
- **Shot detection finds hard cuts only**, not dissolves (`ShotDetection.swift`).

**Needs a person at the app**

- **Find Frames:** the four-way comparison, dragging on the timeline, pinned replacements, and an edited selection against the same one from the CLI (`FrameFinderController.swift`).
- **Project files:** double-click and Dock drop of a `.luttyproj`, drops on the Hub, and the Save As, Duplicate, Consolidate and Rename panels (`WorkspaceProject.swift`).
- **Workflow graph:** dragging, connecting and branching on the canvas (`WorkspaceWorkflowGraph.swift`).
- **Masks:** painting while zoomed, cropped or stabilised, Click pins, overlays, and the tracking bar (`SmartMaskOverlay.swift`).
- **Retouch:** cursor, source guides, moving and resizing spots, and Find Dust (`RetouchCanvas.swift`).
- **Speed ramps:** dragging points and hearing the result.
- **Multi:** sound, and whether the cells stay together over a long play (`MultiPreviewPlayback.swift`).
- **Shot Match comparison (`⌥V`):** the wipe handle, narrow windows and the reference picker (`ShotMatchControls.swift`).
- **Composite:** drawing regions on a single recording, and Layout Studio (`CompositeRegionsEditor.swift`).
- **Reels:** reordering by drag, blank card titles, and cuts against the beat by ear (`UnifyPanel.swift`).
- **Export:** an Export Set that partly fails, Share, Save to Photos, Quick Look, and Instagram safe zones over bright and dark footage (`ExportPanel.swift`).
- **Models:** download, cancel, resume and repair from Settings (`ModelsSettingsView.swift`).
- **Place names:** relaunching offline, then reconnecting (`MediaCatalogSection.swift`).
- **VoiceOver** in Media, Styles, Models, the Project Hub, Composite and the timeline.

**Needs hardware or real footage**

- **Meeting apps:** Lutty Stream in Zoom, Teams, Meet and Slack, watched on a second machine, including echo.
- **Virtual display:** sleep, closing the lid, display arrangement, and quitting on air.
- **Permissions on an ad hoc signed build:** first request, refusal, removal mid-take, and after an update.
- **Recording interrupted:** `kill -9`, sleep and quitting mid-take, then recovery; and closing the window or app being recorded.
- **Recording to an ExFAT drive**, and unplugging it (`RecordCaptureWriter.swift`).
- **Audio interfaces with more than two inputs, and surround output.**
- **An HDR display:** the viewer, and the Shot Match comparison (`Viewer.swift`).
- **iPhone clips in a Reel:** HLG colour, and clips with spatial sound (`UnifyMedia.swift`).
- **Real Portrait photos and Cinematic clips:** hair, skin and sky masks, depth, and focus data.
- **macOS 14 and 15:** model downloads, video processing fallbacks and screen recording.
- **Object tracking on crowds, traffic and small fast subjects** (`SmartMaskTracker.swift`).
- **Optical flow on HLG, PQ and log clips** (`FrameProcessing.swift`).
- **Cull scores and Moments** against real bursts and long clips someone has marked by hand (`CullAnalyzer.swift`).
- **Match Audio by ear**, on real speech and music.
- **Shot Match on real footage:** RAW, S-Log3, black and white references, and dark skin.

**Needs an owner decision**

- **Exports with several audio tracks:** an ordinary video export keeps every track that has sound. Keep them all, or only the main one (`VideoExport.swift`)?
- **Matte border:** a matte always draws its border, even when the picture already fits the frame. The original plan drew it only when the shapes differ (`ProductionExport.swift`).
- **Text search by meaning, and suggested styles:** built but off until the OpenCLIP model can be released. It has never been run on this Mac (`SemanticSearchController.swift`).
- **Where models download from:** the choice was Lutty's own GitHub releases, but they still come from Hugging Face (`ModelManifest.swift`).
- **Removing large objects:** on the Mac, through Cloud AI, or not at all.
- **Memory:** whether to state 16 GB as the minimum, with 8 GB working with limits.
- **Batch tiles:** whether they show each file's saved edits.
- **Signing with a Developer ID:** without one, macOS may ask for camera, microphone and screen permission again after each update ([Plan 94](../Plans/94-macos-platform-apis-NEXT.md)).
