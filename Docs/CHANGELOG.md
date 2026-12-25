# Lutty Changelog

Release notes shown in **Help | Updates** and `lutty-cli updates`. Each bullet uses `- **Feature** — One-sentence plain-English description.`

## Unreleased

- **Shared originals are kept** — The Shared list keeps a copy of each original, so you can reopen a shared edit after the card or file is gone. See the space used and remove copies from the Project Hub. A shared virtual copy reopens as that copy. The command line asks for `--confirm` before deleting a copy that may be the last original.
- **Stuck exports stop** — An export that gets no further while measuring loudness ends with an error after 45 seconds, instead of waiting for ever.
- **All Sources records only the screen you chose** — With Screen set to None, Lutty records the camera and microphone and says no screen is chosen.
- **Slides stay with their project** — Switching projects clears attached slides and backgrounds, and Stream says when an overlay picture is missing.
- **Quick Export repeats your latest export** — It repeats the export you asked for last, even if an older one finishes later. When a file in a group fails, Activity says which.
- **Remembered tweaks stay** — Tweaks added by Auto Adjust or Enhance stay when you turn Normalise Source off, and the preview always shows them.
- **Smoother Reels** — A clip no longer freezes at its end on a slow beat, and the playhead stays with its shot when you reorder.
- **Moved originals are found** — The Shared list finds a file you moved on the same disk, even if another file took its place.
- **Style & Send shows tiles sooner** — Tiles appear before capture times are read, one notice covers files, slides and Reel, and holding ⌥← or ⌥→ is one undo step.
- **Clip Sequences** — Make Clip Sequence… turns a long video into numbered clips, with shapes, captions beside each clip and a chapter list.
- **Clip titles from what is said** — Suggest Titles names each clip in a Clip Sequence from its first sentence, using a saved transcript or subtitles, and keeps the titles you typed.
- **Title cards on clips** — Turn on Title Card to open each exported clip with its title, in a choice of five styles that fit every shape.
- **Contents file** — Save a table of your clips, their times and file names for Numbers or Excel.
- **Page styles in Collections** — Save a page set-up under a name and use it again, add credits, and find photos by the words in them.
- **DJI drones** — The Camera page recognises a DJI drone or its card and shows flight previews at once. Clips the drone already steadied aren't stabilised twice, and Lutty tells you when an original holds a location. `lutty-cli camera card` works with any recognised mounted card.
- **Two more whole-job tutorials** — Fly, Pick, Share takes a drone flight to WhatsApp, and Turn a Share into a Post makes a Reel from a clip you sent. Both work on sample clips.
- **Clearer guides** — Whole Jobs lead Help › By Job, and Media has a Guides menu. The last card says only what was done, the teaching guide skips a step already done, and Cancel leaves everything as it was.
- **Drafts on the Project Hub** — Agents can leave projects in a Drafts folder with what was asked and decided. Open, keep or discard them from the Project Hub, with Undo.
- **Replace Screen** — Replace the picture of a passage with another video and keep the sound and length.
- **Replace Voice** — Replace the sound of a passage with a file or a new recording. The rest of the clip's sound stays as it was. A take that is cut short is kept, and Match Audio, Level Dialogue and shot volume apply to the replaced words.
- **Virtual copy names** — Copies show as "photo-1.jpg · Warm" everywhere.
- **Transcribe** — Says when Dictation is off and opens the setting. It is disabled for clips without sound.
- **Exports that stop are retried** — A queued command-line export that stops making progress is tried once more, then fails and names the file and stage.
- **Choose the file to export** — `export run` and `export quick` take `--file`, and quick export works with a project.
- **Export check on the result card** — The card, Activity and export queue show what the check found, or say that the file wasn't checked. File > Show Last Export Report opens the latest report.
- **Rename virtual copies** — Rename a copy, or make one from a snapshot in History.
- **Save captions and transcripts** — Save captions (.vtt) or the words (.md) from Text > Transcript, matched to what is heard after your edits.
- **Export a course clip** — `lutty-cli export course` puts a clip, its captions, transcript and poster in a ts-builder course.
- **Reels with repeated shots** — Use one clip several times, each with its own part. Swap or duplicate a shot, keep whole Moments with Beat Sync, and put shots in the order they were filmed.
- **Suggest Ten** — Cull suggests ten good photos, without near copies.
- **Check Exposure** — See what is lost in bright and dark areas, and fix it where the file allows.
- **Shared list** — The Project Hub lists what you exported or copied, and reopens each one with the edit it was shared with.
- **Two cameras in the right order** — Style & Send, exports, carousels and new Reels follow the time each photo was taken.
- **Match Camera Clocks** — When one camera's clock was wrong, choose a photo or video of the same moment from each, and Lutty lines up the rest. Your files are not changed.
- **Show Area** — Paints the part of the picture that a colour changes.
- **Remove Passage** — Cuts a part out of every recording of a Composite take at once, and the layout moves with it.
- **Level Dialogue is easier to find** — It now appears in Audio and Video › Edit whenever a clip has more than one shot, without selecting a shot first.
- **Three guides for whole jobs** — Trim & Send a Clip, Snap & Send, and Teach on Zoom or Teams go from start to finish, with full Help pages and `lutty-cli help examples`. The teaching guide uses your own Live Stream project, keeps your choices and never goes on air by itself.
- **A stopped screen comes back** — Stream restarts a dropped screen feed once while on air. If it can't, Lutty removes the frozen picture, marks Screen not ready, and offers Restart Screen and Choose Screen.
- **Your class setup is remembered** — New Live Stream projects start on the layout you last taught with, and Choose Screen… opens your saved screens.
- **Live Stream and Composite changes are kept** — Closing a project with changed slides, layout or stream settings asks you to save.
- **Steadier live classes** — A lost camera's picture is removed, you're told once, and it comes back when the camera does. Lutty keeps the Mac awake on air, finishes a recording before the Mac sleeps, and pauses analysis while you're on air or recording.
- **Improved drafts keep your edits** — The draft remembers only what it changed, so you can turn parts off or compare with the original. It trims silence only when every voice is silent, and never crops the camera.
- **Callouts** — Add text, boxes and arrows to a Composite.
- **Copy for WhatsApp** — Press Shift-Command-E to export and copy in one step, then paste. Lutty warns you when a clip is over 16 MB. Instagram photos now fill the frame around the people in them.
- **Photos and iPhone on the Camera page** — Choose Photos or iPhone at the top to pick, style and send your newest photos and clips. Originals are never changed.
- **The newest picture comes first** — Camera opens on the newest picture, and 1 shows the five-star ones. `camera latest` takes the newest photo, and `--starred` the newest five-star one.
- **Photos and iPhone from the command line** — `photos list` and `photos fetch` copy the newest items, and `camera latest --from photos` or `--from iphone` finishes one with a look.
- **Transcript editing (first version)** — Transcribe a video on this Mac in Text › Transcript, then click words to cut them from picture and sound together. Suggested filler words and long pauses can be listened to before you cut. Each change is one Undo step. `lutty-cli transcript analyze|show|review|apply` does the same. A take recorded as separate camera and screen files can't be cut this way yet, and Lutty says why.
- **Virtual copies** — A second version of a photo or video with its own edit, without copying the file, in Photo & Video projects. Copies export under their own names, and Undo brings back a deleted one. `lutty-cli media copy list|create|delete`.
- **Files that moved are followed** — When a file is moved or renamed while its project is open, Lutty finds it with its edits, or offers Find File…. Edits are no longer moved to a file the project doesn't show.
- **Reel covers, GIF and WebP are checked** — After export, for size and frame count. `export inspect` checks GIF and WebP too.
- **Relinking updates everything** — Record attachments, snapshots and Shot Match references follow in the same Undo step. The command line matches `/private` paths, and names that differ only in capitals where the disk ignores case.
- **Safer project replacement and masks** — A failed Save As puts the old project back in one step. Video whose picture starts late no longer gets false mask warnings. Replaying Composite scenes with an opening title card shifts the recording and no longer covers it.
- **Undo says why** — When a step can't be taken back.
- **Command list for scripts** — `help --all --json` describes every command.
- **Exports from the command line say when they fail** — `lutty-cli export` returns an error if any file wasn't written, and still lists the ones that were. `export quick` repeats only an export that worked.
- **Undo works between commands in a project** — `lutty-cli --project X history undo` takes back an earlier command's edit, and refuses if you have changed the same thing in Lutty since.
- **Files, a carousel and a Reel in one press** — Style & Send now takes your five-star videos too, and makes separate files, numbered slides and a short Reel together.
- **Put files in order** — Drag files in Style & Send, or press ⌥← and ⌥→, to set the order of the carousel and Reel, and see each file as its slide or Reel shot.
- **Match Light** — Press M in Style & Send to give the other files the light of one. Each keeps its own look, and files from a different scene are left alone, with the reason.
- **Linked looks** — Link several files, and changing the look of one changes them all, until you unlink them.
- **Pick a colour and change it** — Click a colour in the picture to change its hue, saturation or brightness, see the area it covers, and draw a brightness curve in Light.
- **Auto remembers your tweaks** — Lutty can add your usual changes for each camera to Auto, and shows when it has. It suggests a tweak after five files from the same camera, and you can turn it off at any time.
- **Send to several places** — One export can go to more than one place, each in its own folder, with short names such as `photo-1__web.jpg`.
- **Volume for each shot** — Drag the line on the audio lane, or use the Shot Volume slider in Audio and Video › Edit. It sounds the same in the preview, the export, Reel and Composite.
- **Level Dialogue** — One press evens out speech across the shots of a video, and one Undo takes it back.
- **Music makes room for speech** — In Reel and Composite, music goes down when someone speaks and holds through short pauses, the same in the preview and the export. The Reel timeline shows the real curve.
- **Composite preview plays your edits** — Silenced parts stay silent, and Normalise Loudness now works in both the preview and the export, so projects that use it export at a different level than before.
- **Collections** — Keep an ordered set of photos and exact film frames in Media, give each film its own look, and export them as numbered stills with a contact sheet.
- **See a PDF proof before saving it** — Preview each page of a collection's proof, singly or as facing pages, with film credits if you want them and a warning for pictures too small to print well.
- **Search a collection** — Press ⌘F to find words in subtitles, or pictures if a search model is installed, and add a match with one click. Proofs and search work from `lutty-cli` too.
- **Picture search sees more of each video** — It now looks every 2 seconds, up to 600 times, so saved search indexes are rebuilt once.
- **Exports are checked** — Every photo and video is checked before it is delivered, and a faulty file never replaces a good one. Activity shows what was checked, and Inspect plays through the whole file.
- **Undo a relink** — Relinking a file or folder can be undone, and one that was interrupted finishes when the project next opens.
- **Find a missing file in a Composite** — Find File… relinks a source that has moved.
- **Cancel Save As** — Saving a copy can be cancelled, and it includes files that only a Reel or Composite uses.
- **Masks say where they stop** — Warnings say when in a clip the subject isn't found, and Next Mask Problem goes to each place. Exports, the timeline and the command line agree on where that is.
- **Snapshots** — Keep a named copy of a photo or video's edit in History, and go back to it whenever you like.
- **Read an open project** — `lutty-cli` can now read a project while it is open in Lutty, as it was last saved.
- **Workflows record Composite** — Scene and title card edits are now recorded, and Undo takes a recorded step back.
- **Lutty Snap for iPhone** — Written and building, but not yet tried on a phone.

## v2.2.0 — 2026-12-23

- **Press ? to see every key** — Every control shows its shortcut, and a panel lists all the keys that work on the screen you are on. Press or click one to use it, and Esc to close.
- **Keys in order** — Tabs are ⌘1 to ⌘9 from top to bottom, and the pages inside a tab are ⌃1 to ⌃3. Z switches between fit and actual size, ⌘Return presses a tab's main button, and ⌥R matches to a reference.
- **A key never does something else by surprise** — When a shortcut can't be used now, Lutty says why instead of running a different command. Keys you have changed keep working when a default clashes with them.
- **More keys** — V switches the selected style off and on, O shows the mask, M mutes the microphone in Record, and R picks the next retouch tool.
- **Keys on their controls** — Tooltips now show the shortcut on every control that has one, even while it is disabled.
- **Style & Send** — Put one look, Auto and a crop on all your five-star photos at once, see each one as it will be sent, and export them with one button.
- **Crops keep people in the frame** — Crops in Style & Send are placed around faces and people, and Check shows the photos where one doesn't fit.
- **Exports keep the Mac awake** — The Mac no longer goes to sleep by itself during an export, and the display still can.
- **Pictures appear at once** — Stepping through photos shows the next one straight away, using the camera's own picture until the exact preview is ready.
- **Quicker steps in large folders** — Stepping through a folder of 1,000 photos in Cull is quicker, uses much less memory with RAW, and no longer skips RAW photos when you go fast.
- **Exports say when a file is missing** — If a photo or video was moved away before its turn, the export now says so instead of blaming the crop.
- **Camera stars** — Photos you gave five stars on the camera are already ★5 when you add them.
- **Faster Cull** — Three piles, bursts that count once, and one button to style your five-star photos.
- **Pick on the card** — Sort a card by keyboard with P and X, see each burst as its best picture, and open all your five-star photos with one press of Return.
- **RAW and JPEG together** — A RAW and its JPEG show as one picture, and both files are kept.
- **Relinked files stay in your Reel or Talk** — Relinking a missing file now updates the Reel or Composite that uses it, so it plays and exports again.
- **Recent Folders come back** — The list of recent folders is there again the next time you open Lutty.
- **Asks before leaving a copy unfinished** — Quitting while pictures are being copied from a camera now asks first, and copying a project's media waits until its files have loaded.
- **iPhone clips in a Reel** — A clip with spatial and stereo sound now plays only one of them, instead of both on top of each other.
- **Steadier Shot Match** — A black frame or a flash in a video no longer changes the match, and a workflow says when it had to use the recorded match because the reference was missing.
- **Steadier large shakes** — Stabilisation measures big jumps between frames correctly.
- **No black edge on Instagram exports** — A cropped photo that keeps its shape no longer gets a thin black line at one side.
- **Masks that find nothing say so** — A video export now warns when a mask found nothing to cover, as a photo export does.
- **Locations in more MP4s** — Lutty reads and keeps the location in MP4 files macOS can't read it from, when you ask for it.
- **More from the command line** — `shots grade` adjusts one shot, `media select --clear` clears the selection, and `auto bias clear` clears a file's remembered Auto. Repeat `--content` for each file, instead of using commas.
- **Older projects and styles** — Lutty no longer reads the library from version 1.1, or offers to bring in edits, styles, recipes and Talk projects saved before projects existed. Composite files and folders of Reel settings still open.
- **Healing across strong edges** — Spot Heal and the Healing Brush leave fewer vivid patches, such as deep blue, where a dark detail is copied from a brightly coloured area.
- **`project import`** — The command `project import-legacy` is now `project import`. It makes a project from a Composite file or a folder of Reel settings.

## v2.1.1 — 2026-12-23

- **Pictures sent to Cloud AI carry no hidden details** — A RAW photo sent as a reference kept its camera details, and its location if it had one, even with Strip Metadata on. Every picture is now sent without them.
- **Previews and frames leave out the location** — Pictures written by the command line's `look preview`, `look compare`, `view render`, `export preview`, `frames treat`, `frame` and short `export` commands kept the photo's location, camera and photographer. They no longer do. Normal exports already left the location out.
- **Covered regions are fully hidden** — Covering a region of a recording in Composite left its four corners showing, in the preview and in the exported movie. The cover now hides the whole region, so export again any movie that relied on it.
- **Long recordings keep the voice** — When a microphone's clock ran slightly slow, its recording stopped for the rest of the take once it was half a second behind. Lutty now adds a short silence to catch up, and carries on.
- **Exports survive sleep** — A video export that was running when the Mac went to sleep could fail as stalled when it woke. It now carries on.
- **Photos Lutty can't open stay new** — When Open in Lutty can't open any of the photos chosen on the Camera page, they now stay marked as new.
- **Missing folder settings are reported** — Making a new project from chosen files now says when the folder's default settings can't be read, instead of leaving them out.

## v2.1.0 — 2026-12-22

- **The picture fills the viewer** — Photos and clips open fitted to the viewer instead of at actual size, and Full Screen Preview fills the screen. Percentages always mean actual pixels, and pinch or ⌘-scroll zooms at the pointer. Choose the opening zoom in Settings.
- **Location left out of exports** — New projects and command-line exports no longer include where a photo was taken unless you ask for it with the setting or `--location include`. The export summary says when it is included. Projects you already have keep their choice.
- **Saved edits always load** — Opening a project whose files were added one by one showed the first file without its edits, and the next save replaced them. They now load before the file appears.
- **Discarding is safe** — Discarding an unsaved project, or choosing Don't Save, moves it to the Trash instead of deleting it. You can undo a discard, or choose in Settings to keep a copy to recover.
- **Back to your work** — Lutty reopens your last project. Hold ⌥ at launch for the Project Hub, or turn this off in Settings.
- **New Project Hub** — Start by dropping or choosing your photos and videos. Recent projects appear as pictures, and unfinished recordings are offered for recovery.
- **Original export preset** — New projects start by exporting the picture's own shape and size. Choose another starting preset, or your last used one, in Settings.
- **Clip menu** — Split, trim, speed, freeze frames, transitions, moments and timeline view now have a menu. Right-click a shot and choose Split Here to cut where you clicked.
- **Video keys** — Arrow keys step frames and move between cuts, Home and End go to the ends, and Q and W trim to the playhead. `,` and `.` always step one frame.
- **Save shortcuts** — ⇧⌘S is always Save Project As. Save Frame moves to ⌥⌘S, and project shortcuts can be changed in Settings.
- **Delete does what you expect** — It removes whatever you last clicked on the timeline: a title, an effect, a transition or a shot.
- **Compare keys fixed** — Hold ` for the original and ⇧` for the picture before styles, as the labels say.
- **One way to set a value** — Every slider, pill and the colour wheel drags, steps and resets the same way. Click a number to type a value, hold ⌥ or ⇧ for fine control, and double-click to reset. Scrolling a panel no longer changes values by accident.
- **One drag, one undo** — Dragging a transition, effect, motion control or shot edge is a single undo step, even when a trim reaches a title.
- **Recording and On Air are always visible** — Both show wherever you are in Lutty, and together in the menu bar.
- **Honest microphone state** — While you are on air, Lutty no longer says you are muted: your meeting app controls what the meeting hears.
- **Clear live problems** — Lutty won't go on air with a black picture, and offers a fix. A missing camera or microphone is named, and a recording that can't start says why.
- **Stop cue** — It ends the recording and keeps you on air. Press it again to go off air, or choose in Settings to end both.
- **Easier to read and reach** — Secondary text is brighter, words are at least 11 pt, small buttons are easier to click, and unavailable controls say why.
- **Keyboard and VoiceOver** — Keyboard focus has one clear outline, right-click menus open from the keyboard, and VoiceOver speaks shortcuts, warnings and failures.
- **A bigger picture for video** — Thumbnails take one slim row beside a video, and the side panel starts narrower. Full Strip brings the names back.
- **Trim what you can see** — Dragging a shot's edge moves it live, shades what will go, and shows the new first or last frame. Escape cancels, and edges snap to the playhead unless you hold ⌘.
- **Cut where you point** — Hold B for a cut line that follows the pointer, and click to cut there. A tap still cuts at the playhead.
- **Handles without a mouse** — Timeline, speed curve and canvas handles work with the arrow keys and VoiceOver. Hold ⇧ for bigger steps.
- **Type on the picture** — Double-click a title, or the words on a Composite title card, and type where they are drawn. Escape or a click away finishes, as one undo step.
- **Export on one page** — See the file you will get, its size and where it goes before you export. Find Frames is there for videos.
- **One export, one job** — Exporting many files shows one progress row, one message and one Finder window. A second export can start while the first prepares, and Export Picks applies only once.
- **Selection you can trust** — ⌘-clicking a second file now includes the one on screen, and paste, marks and styles say how many files will change. Full-size Cull marks only the file you are looking at.
- **Find moved files** — Locate Folder… finds missing files, checks they are the same ones, and lists each move for you to tick before relinking. The command line has `media missing relink-folder`.
- **Styles in working order** — Adjustments sit under the Style Library, Strength is at the top, and tiles are larger. Add Mask makes a mask in one press, with new Brighten Face and Background choices.
- **Depth Effects made simpler** — Background Blur and Haze are two clear groups. Cinematic Focus is hidden until it changes the picture.
- **Clearer Speech** — One click evens the level, isolates the voice and lifts the words.
- **More from ⌘K** — Change simple settings and set shortcuts without leaving the palette.
- **Hints where you point** — The status bar says what the mouse and keys do under the pointer. Drag along the filmstrip to scrub.
- **Cloud AI without surprises** — Saving a key no longer turns Cloud AI on, new setups suggest a US$20 monthly limit, and prices show before you ask for a quote. If your limits can't be read, nothing can be saved over them. Disconnect OpenRouter… asks before it deletes your key.
- **Reels that fit your media** — A new reel takes its shape from your files, in the app and the command line, and choosing a folder for a new Reel or Talk project adds its clips. Closing the project before it has done so no longer loses that.
- **Composite title cards** — Edit a card's words, background and length after adding it. Composite has fewer sections, and shows export results beside the Export button.
- **More you can undo** — Deleting a custom style or a saved workflow can be undone, and Reset Crop & Framing also clears straighten, rotate and flip. Retouched files now count as edited.
- **Menu bar acts on the right file** — Dropped files that can't be opened no longer let it enhance or export another file, and are named. Enhance & Export waits for every file to open and for Enhance to finish, and exports nothing if it doesn't. Share never offers an older export.
- **Choose what Enhance does** — Its steps are one list with checkboxes, and you can turn single corrections off afterwards.
- **One name for each thing** — The Media Tray, Folder & File Names, Background Blur and Haze are called the same everywhere, and History uses the names of the tabs you see.
- **Tutorials that finish** — The Batch tutorial can be completed, and practice projects no longer pile up as unsaved work.
- **Failures you can see** — When something fails, the status bar says what failed, what is safe and what to do next, and keeps it there until you dismiss it or it works. Before, many failures showed nothing. System wording is kept in Activity, under Details.
- **A damaged settings file is reported** — Settings says when its file can't be read, that nothing is being saved, and how to fix it.
- **Results you can see** — A finished action shows its result in the status bar for a few seconds, and every banner can be closed or says when it will clear.
- **A failed save never closes your project** — If Lutty can't save your last changes, closing or quitting asks first, and keeps the project open unless you choose to lose them.
- **Reels play at once** — Play starts a Reel straight from your shots, with its styles, trims, transitions and music, and changes appear while it plays. The Live chip says how it can differ from the export, and Full-Quality Preview renders it at full size.
- **Silent keeps your dissolves** — Setting one shot to Silent no longer removes the sound of every dissolve in that clip.
- **Frame sets side by side** — Exporting frames to a folder that already holds a set adds a numbered set beside it.
- **Safe-zone guides on every export preview** — Reel and Composite export previews now draw them.
- **Trimming keeps your transitions** — Trimming a shot or removing a cut no longer deletes the transitions on other cuts, and Q keeps the one into the shot.
- **Titles, effects and motion stay on their footage** — Trimming, deleting, closing gaps and changing speed now move all of them, and timed style layers and retouching too, and remove any whose footage has gone. Before, effects and motion stayed at their old times. A move that runs across a cut or freeze looks the same on both sides of it. In the command line, `--retime-overlays` does this for every edit but delete and reset.
- **One set of speed controls** — The popover and Video › Edit have the same speeds, ramps and names.
- **Normalised exports keep every sound** — With Normalise on, an export lost dissolve sound and audio set to start early or late at a cut. It now matches the preview, and the preview's level accounts for transitions too.
- **Dissolve sound in Composite** — A clip with a speed change now keeps its dissolve sound in a Composite, in the preview and the export.
- **Match Audio hears your edit** — It measures the sound you will export, with transitions, speed changes and Silent shots, instead of the clip without them.
- **Replace a saved frame plan** — Choosing Replace when saving a frame plan now replaces the file, and exporting only a contact sheet twice numbers the second one.
- **Exports keep what you pressed Export on** — Editing, or starting a second export, while Lutty prepares one no longer changes the first. A log clip exported as soon as it opens gets its camera's input.
- **Large video exports in HEVC** — Clips too large for H.264, such as open-gate 4:3 at 4K, now export as HEVC, and the export card says so first. A target file size is planned for HEVC too.
- **Missing files stay in your project** — Opening a project while a disk is disconnected no longer drops its files from the project when you save. Files added from elsewhere also stay when the linked folder is scanned again.
- **Remove from Project** — Take files out of a project from a tile's menu or Media › Selection. Originals and edits are kept, so ⌘Z, Put Back in Media › Library or adding a file again brings it back as it was. A file the Reel or Composite uses is not removed.
- **Files you add stay when you open another folder** — Only the previous folder's own files make way. The command line does the same with `media open`.
- **Move or rename a project freely** — Everything inside it, takes included, is found again. Renaming, copying and Save As wait until a recording, broadcast or export has finished.
- **Replacing a project is safe** — If making a project over an existing one fails, the existing project is put back.
- **Keep working during Save As** — Changes you make while Lutty copies a project are in the copy too.
- **Closing asks before it stops anything** — Lutty asks about unsaved work, recordings and exports first, and Cancel leaves them all running.
- **Read-only means read-only** — A project opened read-only is never written to, and the window says so.
- **Try a save again** — If Lutty can't save your work automatically, the message now has a Try Again button.
- **Camera** — Connect a Sony A7C II by USB and Lutty opens Camera, where you pick a photo, choose a look, press Return and paste it into WhatsApp.
- **Shoot from the Mac** — See the camera's live view, click to focus, change exposure and take photos or clips, and Lutty puts your settings back when you leave.
- **Photos over Wi-Fi** — After one setup by USB, the camera sends each new photo to your Mac over your Wi-Fi or your phone's hotspot. Lutty listens only after you press Start Receiving.
- **Your look in the camera** — Send a Lutty look to the camera and see it on the camera's screen while you record S-Log3.
- **Steadier Sony clips** — Stabilise uses the motion data a Sony camera records in its clips when it is there.
- **Shot Marks** — Marks you set on a Sony camera while filming appear as suggested moments.
- **Focus-aware Cull** — Cull judges Sony RAW photos by sharpness where the camera focused.
- **Sony HEIF photos** — Lutty opens the `.HIF` files a Sony camera records.
- **Private exports** — Exported photos no longer contain the camera's serial number, the lens's serial number or the camera's registered owner name. Artist and copyright credits stay.
- **Rotated clips are upright** — Video filmed with the camera on its side no longer comes out upside down in exports, saved frames and Composite. Clips are analysed again once for stabilisation, depth, masks and Cull.
- **Masks wait for the subject** — While a tracked subject is out of sight, its mask is no longer drawn in the last place it was seen.
- **Exports include your last heal** — Exporting, saving a frame or copying edits straight after a Spot Heal stroke no longer leaves it out.
- **Still treatments** — Find Frames matches SDR source brightness and compares film and book looks. Use `frames extract` for video or `frames treat` for existing JPEGs and PNGs. Both support two independent .cube LUTs or built-in styles.
- **Find Frames** — Find dialogue, times or marked Moments in videos, compare stills with smart picks and contact sheets, and replay selections from `lutty-cli help frames`. Capture consecutive frames or every Nth source frame and optionally add a fitted top-right film and time label with centred, outlined dialogue. Choose the fonts independently. Subtitle reading now includes UTF-16 with a BOM and a Windows-1252 fallback.
- **Go to Time** — Jump to an elapsed time from the Go menu or the transport time readout.
- **Smoother editing** — Dragging a slider leaves the window a little freer to respond, and autosave now writes projects in the background.
- **Faster video export** — Exports with retouching, or with a transition late in a long clip, take much less time.
- **Faster export queue** — `lutty-cli` works through a long queue of small files several times faster, and a queue continues after an interrupted run.
- **Faster command line** — `lutty-cli` opens, lists and edits large projects faster, and finds moments, culls photos and maps depth faster.

## v2.0.0 — 2026-12-09

- **Start & Save a Project tutorial** — Start a Photo & Video project from the Project Hub, style a photo, save it as a `.luttyproj` package and reopen it. <!-- whats-new try:page:media tutorial:projects -->
- **Enhance in One Click tutorial** — Enhance a camera RAW with one click, switch a single correction off and on, and export the result. <!-- whats-new try:page:media tutorial:enhance -->
- **Stack Two Looks tutorial** — Layer a second style over the first and set each look's strength. <!-- whats-new try:page:looks tutorial:stack-looks -->
- **Remove Spots & Blemishes tutorial** — Heal a speck in TouchUp and check it with the section's Before/After compare. <!-- whats-new try:page:touchup tutorial:touch-up -->
- **Brighten Part of a Picture tutorial** — Paint a Brush mask and adjust exposure only inside it. <!-- whats-new try:page:looks tutorial:local-brush -->
- **Clean Up a Clip's Sound tutorial** — Reduce noise and rumble, normalise loudness, and export the cleaned clip. <!-- whats-new try:page:audio tutorial:audio-cleanup -->
- **Add a Title tutorial** — Add an opening title, edit its text, position and timing, and export the video. <!-- whats-new try:page:text tutorial:add-title -->
- **Add a Video Effect tutorial** — Add a light leak from the Video FX library and tune its intensity. <!-- whats-new try:page:video-effects tutorial:video-fx -->
- **Export Several Formats at Once tutorial** — Deliver one clip as several formats in a single export with Export Sets. <!-- whats-new try:page:export tutorial:export-sets -->
- **Find Similar Shots tutorial** — Rank your library by visual similarity to one clip, on-device. <!-- whats-new try:page:media tutorial:find-similar -->
- **Copy Edits to Other Files tutorial** — Copy one clip's edits and paste them onto a selection of clips. <!-- whats-new try:page:media tutorial:copy-edits -->
- **Adjust Light & Colour tutorial** — Run Auto Adjust on a RAW photo, fine-tune a Light and a Colour slider, compare before and after, and export. <!-- whats-new try:page:looks tutorial:adjust-photo -->
- **Save Your Own Style tutorial** — Turn your adjustments into a Custom Style and apply it to another file from the Style Library. <!-- whats-new try:page:looks tutorial:custom-style -->
- **Straighten & Fix the Lens tutorial** — Straighten a photo and correct its perspective and lens on Styles › Frame, compare, and export. <!-- whats-new try:page:picture tutorial:straighten-lens -->
- **Add a Transition tutorial** — Split a clip, blend the cut with a Cross Dissolve, set how long it lasts, and export. <!-- whats-new try:page:video tutorial:transitions -->
- **Animate with Ken Burns tutorial** — Give a clip a slow Ken Burns push-in from Video › Effects › Clip Motion, fine-tune a keyframe, and export. <!-- whats-new try:page:video-effects tutorial:clip-motion -->
- **Keep the Best Moment tutorial** — Mark the best part of a clip as a moment, cut the clip down to it with Keep Only Moments, and export. <!-- whats-new try:page:video tutorial:moments -->
- **Tutorial fixes** — Depth Blur & Haze now guides you to TouchUp, Stabilise Handheld Video and Smooth & Enhance Video to Video › Effects, and Edit a Video and Style a Photo to Styles › Frame, where those controls now live. Every tutorial is listed in Help › Tutorials, and What's New only links to tutorials listed there.
- **Export Sets fix** — Export now always uses the set shown in Export › Sets. Before, a set chosen for one kind of file (say a prints-only set for a photo) could still be used after switching to a video, while the panel showed a different set; a set picked from Show All is still kept.
- **Save Project folder fix** — Save Project no longer suggests a folder inside the app when a project holds only the bundled examples; it suggests `~/Documents/Lutty Projects` instead.

## v2.0.0-rc3 — 2026-12-08

- **Lutty-Styled Menu Bar Popover & Stream Deck** — Replaced the native menu bar dropdown with an app-styled dark popover anchored to the calligraphic Lutty "L" status icon, featuring a drag-and-drop media zone (adding to the active project or creating a new Photo & Video project), a collapsible live mini-preview with Play/Pause and one-click Quick Export & Share, and a Stream Deck with live schematic layout template switching and capture controls. <!-- whats-new try:setting:record.menuBar.enabled -->
- **Section-Scoped Before/After & Export Finder Feedback** — Replaced the Compare eye icon with a before/after split icon, upgraded global Compare to bypass all edits, added per-section Before/After toggles beside collapsible chevrons across Look, TouchUp, Frame, Video Effects, Audio, and Text, and automatically reveal finished exports in Finder alongside a dismissible Export Complete toast banner. <!-- whats-new try:page:looks -->
- **Navigation Polish, Alignment & Cloud AI Sub-Tabs** — Swapped the status bar halves so Reset UI, Activity, and History sit beneath the rail/inspector, aligned Play, NLE Timeline, and Media Selector leading columns, moved Guides and Multi-Preview to the top strip beside Expand Preview, made Fit-to-Actual-Size the default zoom, added scroll-wheel video speed control, wrapped TouchUp Cloud Edit in a collapsible Use AI section, restructured Cloud AI into `Generate | Edit` sub-tabs (`Video` and `Image` sections), added bottom-right tab watermark badges, icons and tab-tinted underlines on every sub-tab, updated Video/Batch/Cloud AI/Settings colours, removed the stray top Adjustments header, and unified masthead font scaling across all tabs. <!-- whats-new try:page:generation -->

## v2.0.0-rc2 — 2026-12-07

- **Tonal Design System & Neon Default Theme** — Replaced heavy border cages and mouse-click focus rings with a 5-step tonal surface ramp, made the Neon theme the default (retaining Near Black and Graphite), centred the preview canvas, unified icon sizing, made Legacy Composite and timeline hints dismissable, and surfaced a labelled Revert button beside Enhance. <!-- whats-new try:setting:appearance.theme -->
- **Spatial Adjustments & Single-Row Settings** — Upgraded Adjustments to a 2-column scrubbable value-pill grid with an interactive 2D RGB Colour Balance wheel, streamlined Export Reel headers, and replaced wrapping Settings tabs with a single-row segmented track (`Interface · Edit · Models · AI · Privacy · Keys`). <!-- whats-new try:page:looks -->
- **Top-Aligned Tab Headers & Interactive Watermark Logo** — Removed the wordmark from the top of every tab so tab subtitles (`Media Cull`, `Look TouchUp Frame`, `Edit Effects Audio`) align flush at the top, and placed a 1.5× watermarked Lutty wordmark in the bottom-left of every tab that illuminates and sparkles on hover. <!-- whats-new try:page:media -->
- **Menu Bar Companion & Quick Capture** — Added a persistent macOS menu-bar icon with Quick Capture (`Record 'til Stop` `⌃⌥R`, `Record Desktop`, `Record All Sources`, `Record Frontmost Window`), live microphone mute and Stream layout/On Air controls, drag-and-drop file actions, Option-click shortcuts, Activity progress and Recent Exports handoff (Reveal, Share/AirDrop, Save to Photos, Copy Caption), clipboard image enhance, Recent/New projects, `Settings › Interface › Menu Bar Companion`, and `lutty-cli record quick` parity. <!-- whats-new try:setting:record.menuBar.enabled -->

## v2.0.0-rc1 — 2026-12-07

- **Unified Video Editing Tab & Drill-In Timeline** — Edit video in a dedicated drill-in workspace with live transitions, animated text, keyframed ClipMotion and VideoFX, and a shared NLE timeline adapter so preview and export stay pixel-identical. <!-- whats-new try:page:timeline -->
- **Media Browser, Cull Deck & Cloud AI Tab** — Browse your whole library from one Media browser with a dedicated Cull deck, and hand off to an opt-in Cloud AI tab with zero-egress safeguards and a clean TouchUp handoff. <!-- whats-new try:page:media -->
- **Apply Across Files, Cleaner Batch & Workflows, Deliverable-First Export** — Apply edits across many files from one control, run cleaner Batch and Workflows, and export by deliverable with social delivery presets, poster frames, and carousel modes. <!-- whats-new try:page:export -->
- **App-Wide Styles & Recipes, Unified Activity & Settings** — Share custom styles and recipes across the whole app with Recipe v10 sources and honest AutoBias, watch background jobs in one Activity centre, and find everything faster in reorganised Settings with full CLI parity.

## v1.3.0 — 2026-12-07

- **Unified Styles Tab (`Look | TouchUp | Frame`)** — Consolidated the separate Styles and Picture rail tabs into one Styles tab with Look, TouchUp, and Frame masthead sub-tabs and a single unified Canvas Mode Bar with inline brush controls. <!-- whats-new try:page:looks -->
- **Multi-LUT Base Stacking & Non-Destructive Styles Palette** — Added an inline Active Looks stack right beneath the Styles Palette with per-LUT strength sliders, reorder, visibility, and hover `+ Stack` controls, while keeping single-click palette selection non-destructive to Local Masks. <!-- whats-new try:page:looks -->
- **Hybrid Local Masks, Drill-In Inspector & Unified `+ Add Mask`** — Lifted the hybrid-layer restriction so any Local Mask can combine Style, Adjustments, and Texture under one Strength slider, introduced a calm Whole Picture ↔ Mask drill-in view with a 5-choice `+ Add Mask` chooser (`Subject`, `Select Object`, `Brush`, `Depth`, `People & Sky`) and one `Follow Motion` video tracking toggle, and retired the duplicate Object Tracking section. <!-- whats-new try:page:looks -->
- **Clean 3-Mode TouchUp & Migrated Brush Presets** — Migrated Dodge, Burn, Sponge, Clarity, Sharpen, and Soften into 1-click editable Local Mask Brush Presets in Look (with `lutty-cli style layers add-adjustment --preset` parity), focused TouchUp Retouch on three pixel-repair modes (`Remove`, `Clone & Repair` with plain-English Blend Texture vs Exact Copy, and `Skin & Eyes`) with collapsible grouped edit history, and paired Retouch with Depth Effects alongside a dedicated Frame sub-tab for Crop, Perspective, and Stabilisation. <!-- whats-new try:page:touchup -->

## v1.2.1 — 2026-12-07

- **Reliable Frame-0 Auto-Tracking & Live Preview Progress** — Fixed auto-tracking bailing out if playback/scrubbing moved before initial mask resolution finished, added anchor-relative luminance appearance gating so tracking follows objects that leap between stalks (like the bee on frame 0 of Lavender-Rec709), prevented background refreshes from overwriting tracked video masks, auto-started tracking when applying a style to an untracked object, and added a live tracking progress pill directly on the video preview.
- **Streamlined Object Tracking UI** — Simplified Styles › Object Tracking to a clean 4-row workspace (adaptive status/progress bar, Style picker with 4 quick chips, Strength, and Object vs Background toggle), tucked advanced edge/selection tools under More, and hid duplicate Layer, Mask, and target header bars while editing a tracked object.

## v1.2.0 — 2026-12-07

- **Per-Project Workspace & `.luttyproj` Packages** — Organise every shoot, reel, composite programme, or live stream inside its own portable `.luttyproj` project package with Continuous Auto-Save, `⌘S` checkpoints, Finder/Dock opening, safe rename, media consolidation, and untitled Scratch sessions that only prompt when modified. <!-- whats-new try:page:media -->
- **Opening Project Hub & Adaptive Navigation** — Start from a calm opening Project Hub with four project types (Photo & Video, Reel, Talk & Composite, and Live Stream), Load Examples, and Recent Projects, showing only the tabs relevant to your project alongside optional helper toggles in Project Settings (`⌥⌘,`) and an opt-in reopen-last-project setting. <!-- whats-new try:setting:interface.reopenLastProject -->
- **Unified Project-Aware Export & Coherent History** — Configure and export your active project's deliverable (edited photos/clips, carousels, export sets, one finished Reel, or one Composite video) from a single pinned Export tab and unified Export Queue with read-only deliverable previews, matching timelines, and coherent domain-prefixed Undo/Redo and History across every tab. <!-- whats-new try:page:export -->
- **Full CLI `--project` & Automation Parity** — Create, inspect, rename, re-type, consolidate, spawn, validate, and export `.luttyproj` packages directly from `lutty-cli --project PATH.luttyproj` (`project init|info|rename|kind set|tabs|media|consolidate|save-as|spawn|export|import-legacy|validate`) with project-scoped Workflows and strict 296-command parity.

## v1.1.4 — 2026-12-07

- **Dedicated Object Tracking Section in Styles** — Replaced the scattered multi-panel mask workflow with a first-class Object Tracking section right under Style Library featuring one-click Pick Object on Preview, live tracked-object list with matte thumbnails, inline Style picker and quick chips (Mono, Stark Mono, Warm, Vibrant), Object vs Background target switch, video tracking controls, and collapsible Refine Edges. <!-- whats-new try:page:looks -->

## v1.1.3 — 2026-12-07

- **Clean Out-of-Frame Object Tracking Exit** — Clear tracked Click masks cleanly when a moving subject flies out of frame instead of coasting a stale silhouette onto empty background, while continuing to watch for re-entry.

## v1.1.2 — 2026-12-07

- **One-Click Object Style & Automatic Full-Clip Video Tracking** — Click Select Object in Style Library, click any moving object (such as the bee in the lavender example clip) to isolate and automatically track it across the entire video, then hover and click any style tile (like Mono) to style just that tracked object without wiping your layers. <!-- whats-new try:page:looks -->
- **ROI-Zoomed SAM 2.1 & Appearance Re-Acquisition Tracker** — Tracks small, fast-moving objects across cluttered backgrounds and brief occlusions by combining Vision box tracking, O(1) foreground-vs-background colour appearance re-acquisition, and zoomed native-resolution SAM 2.1 keyframes.

## v1.1.1 — 2026-12-07

- **Motion-Tracked Brush & Smart Brush Selection** — Track painted Style and Adjustment Brushes across moving video subjects with a zero-download native-resolution motion tracker, or scribble directly inside Click selection to snap SAM 2.1 masks to small and fast-moving objects. <!-- whats-new try:page:looks -->
- **Zoomed, Stabilised Masking & Unlocked Inspector Panels** — Keep active zoom, pan, and crop while brushing or refining masks (with Spacebar-drag panning and universal Paint-to-reveal / Erase-to-hide polarity), align Click and Depth overlays through video stabilisation, and freely collapse Mask and Refine Mask sections while painting.
- **GPU Fine Edges, Cleaner Inverted Masks & Safer Video Export** — Moved Fine Edges guided filtering onto the GPU with circular Expand/Contract and Clean Black/White controls, made Duplicate Layer with Inverted Mask cleanly complementary without feathered edge fringes, defaulted video export to auto-track smart masks with live progress, and stopped Copy/Paste from promoting local brush layers to whole-frame grades.
- **Direct Pin Editing, Interactive Timeline Coverage & Stronger Video Tracking** — Drag, toggle, or delete individual Click pins with live Option-exclude previews, click untracked timeline coverage spans or cut ticks to jump straight there, keep Person masks locked to the same person across crossings, and eliminate stale cache frames on multi-shot re-tracks.

## v1.1.0 — 2026-12-07

- **Object Tracking & Sticky Object Brush** — Detect individual objects on a frame, bind a style or adjustment layer with one click or a loose Sticky Object brush stroke, and track that object across video shots with correction keyframes and honest Lost spans. <!-- whats-new try:page:looks tutorial:objectTracking -->
- **On-Device Video Frame Processing** — Add VideoToolbox temporal noise reduction, synthetic motion blur, 2-second loop previews, smooth optical-flow frame-rate conversion, super-resolution upscaling, and calibrated render-time estimates in Styles, Export, and Batch. <!-- whats-new try:page:export tutorial:frame-fx -->
- **Find Similar Media** — Right-click any photo or clip (or press ⇧⌘F) to rank visually similar shots in your library on-device with Vision feature prints and jump straight to the closest match. <!-- whats-new try:page:media -->
- **Timed Video Spot Removal & Cleaner Dust Detection** — Confine spot heals to chosen video time ranges that stay aligned through stabilisation, and let Find Dust automatically skip already-retouched specks. <!-- whats-new try:page:picture -->
- **Shared Enhance Plan Lines & Audio Loudness Mirror** — Preview every step Enhance will apply consistently across the popover and CLI, with Audio Loudness reflecting when Enhance enabled it. <!-- whats-new try:page:audio -->
- **Post-Merge UI/UX Unification, Theme & Accessibility Polish** — Replaced hidden horizontal scrolling, raw native pickers, and overflowing button rows with unified Lutty controls and wrapping layouts, eliminated all 72 hard theme-literal violations, added section resets and disabled-action explanations, and completed en-GB copy and VoiceOver/tooltip coverage across every tab.

## v1.0.0-rc3 — 2026-12-07

- **Left-Aligned Workspace & Universal Inspector Toggle** — Defaulted the workspace to the left-aligned layout, fixed navigation-rail horizontal shifts when switching tabs, centred opening-stage actions, and placed the Inspector show/hide toggle first in the status tray on every tab.
- **Direct Preview Top Bar & Streamlined Timeline Controls** — Replaced the preview Actions dropdown with direct icon buttons, promoted Detect Shots, Find Moments, Reset Edits, Expand Preview, and Full Screen Preview to the preview top bar, replaced timeline Edit menus with compact rail icons, moved Fit Timeline and Magnetic Snapping into the Timeline Settings popup, and removed the Open Audio rail button.
- **Unified Unify Playbar, NLE Timeline & Template Artwork** — Replaced Unify's custom slider with the shared playbar and multi-lane visual timeline (filmstrips, beat grid, transitions, drag-to-reorder, clip audio, and soundtrack tracks) and added expressive miniature artwork for all eleven Unify templates. <!-- whats-new try:page:unify -->
- **Disjoint Enhance Options Without Auto-Framing** — Removed compositional auto-framing from Enhance and split one-click corrections into eight independent, editable steps across Tone & Exposure, White Balance, Vibrance, Clarity & Detail, Level Horizon, Loudness, Audio Clean-Up, and Stabilise Video. <!-- whats-new try:page:settings -->
- **Depth Blur Focus, Visual Crop Grid & Direct Record Canvas Editing** — Fixed Depth Blur locking onto sky/distant backgrounds instead of foreground subjects, promoted the visual aspect-ratio icon grid to the top of Crop & Framing while clearing stale crop overlays, and restored direct click, drag, and resize layout editing on the Record preview. <!-- whats-new try:page:picture -->

## v1.0.0-rc2 — 2026-12-07

- **Smoother Live Playback & Recording** — Isolated live audio level meters, recording timers, Unify draft playback, and Composite scrubbers so background redraws no longer interrupt the workspace during editing or capture. <!-- whats-new try:page:record -->
- **Safer Background Analysis & Concurrency** — Eliminated background pause deadlocks, tightened single-flight cancellation for Smart Masks, Depth, and Stabilisation, and synchronised cross-process settings and export presets between the app and command line.
- **Stronger App & Command-Line Parity** — Unified Shot Match reference diagnostics, Composite source and region actions, retouch dust healing, export preflight messages, and Depth Blur/Haze undo history across the desktop app and CLI. <!-- whats-new try:page:styles -->
- **Modular Core & Feature-Plugin Architecture** — Separated foundation primitives, AI Generation, Visual Timeline, and Record & Stream capture into clean compile-time feature modules on top of the media core, alongside faster modular builds and parallel CLI test runs.

## v1.0.0-rc1 — 2026-12-06

- **Redesigned Workspace & Navigation Rail** — Navigate every editing and creation tab from a permanent labelled side rail with tab-coloured section subheadings, unified masthead subtabs, and a clean preview top strip with quick Add Media and Load Examples access. <!-- whats-new try:page:media -->
- **Calm, Progressive Inspectors Across Every Tab** — Start each tab collapsed to a single obvious starting section without header `?` or inactive reset clutter, tucking secondary framing, mask, filter, export, and capture options into nested groups.
- **Split Preview Tray & Info Area** — Keep show/hide toggles, live Undo/Redo readouts, file details, edit summaries, and background jobs cleanly aligned beneath their own columns.
- **Direct Visual Timeline Editing** — Trim clip edges, roll cuts, close gaps, adjust shot speed, and drag text overlay lanes directly on a calmer timeline with labelled speed and edit menus. <!-- whats-new try:control:timeline tutorial:speed -->
- **Streamlined Picture, Audio & Text Inspectors** — Frame everyday crops quickly with Destinations and Straighten up front, paint with unified brush sizes, start Audio with loudness and four task-based equaliser presets, and preview job-grouped Text presets on hover.
- **Compose › Unify Reel Overhaul** — Build reels faster with starter template tiles, hover previews, single-button draft playback, per-card error recovery, and one-click Instagram 9:16 framing. <!-- whats-new try:page:unify tutorial:unify -->
- **Overhauled Settings, Privacy & Shortcuts** — Search all settings with ⌘F, filter changed options, check macOS permissions in a read-only Privacy view, manage on-device model storage and performance, and export a printable shortcut cheat sheet. <!-- whats-new try:page:settings -->
- **Shared Command Palette Search** — Press ⌘K to jump straight to any control, setting, tutorial, help topic, or release highlight, even when searching by older feature names.
- **In-Place Help, Tutorials & What’s New** — Learn on bundled examples with Pause, Resume, Skip Step, Smart Masks and Depth Blur guides, a compact Quick Start checklist, and a What’s New card that keeps your work untouched. <!-- whats-new try:page:help tutorial:smart-masks -->
- **Smarter Media, Culling, Batch, Workflows & Record** — Default libraries to capture date, preview Cull and Batch actions with model preflight checks, record steps cleanly into workflows, isolate microphone channels, and capture HDR hardware video.

## v0.10.0 — 2026-12-06

- **Shared Record, Composite & Stream Workspace** — Manage camera captures, multicam composites, and live streams with a shared media tray and zoomable timeline.
- **Photo & Video Export Split** — Choose from 18 curated photo presets alongside video formats, with DPI, metadata privacy, and reusable custom presets.
- **Visual Multi-Lane Timeline** — Scrub filmstrip thumbnails with magnetic snapping and clickable badges that jump straight to active effects.
- **Visual Workflow Graph Editor** — Build branching workflows with If/Else, Switch, Filter, and Merge nodes on an interactive canvas with live preview counts.
- **Live Streaming & Virtual Display** — Go On Air onto a virtual display for video calls with live layout switching, safe-area guides, and simultaneous recording.
- **Single-Recording Regions & Interactive Layout Studio** — Carve screen and camera regions out of one meeting recording and arrange custom frames directly on the canvas.
- **Per-Section Resets & Global Recording Cues** — Reset any single inspector section with one click and trigger layout or mark cues across apps with global shortcuts.
- **Built-In Release Notes** — Read concise release summaries directly inside **Help | Updates** or from the command line.

## v0.9.0 — 2026-12-05

- **Custom Adjustment Brushes** — Paint local edits with named brush layers alongside style stacks and masks.
- **Tonal-Range RGB Controls** — Balance reds, greens, and blues independently across shadows, midtones, and highlights.
- **Instagram Presets & Safe-Zone Guides** — Export Feed, Reel, and Story formats with preflight checks and on-canvas framing guides.
- **Clip Stacks, Spotlight & Quick Look** — Group trimmed clip versions neatly, search media via Spotlight metadata, and preview files with Quick Look.
- **Inspector-Integrated AI Generation & Workflows** — Review AI generation outputs and workflow previews directly on the main stage.
- **Typed Settings & CLI Parity** — Configure preferences consistently from both the Settings panel and the command line.

## v0.8.0 — 2026-12-05

- **Shot Match** — Match colour and exposure to a reference photo or video frame with a side-by-side comparison and strength slider.
- **Smart Masks** — Isolate subjects and people automatically on-device inside style layers.
- **Batch Culling** — Group near-duplicate bursts automatically, inspect faces with the Face Loupe, and pick the sharpest shots.
- **Dynamic Text Tokens** — Insert clip, camera, date, and place metadata directly into titles and captions.
- **Retina Preview & macOS Share** — Render crisp device-pixel previews with unified HDR/SDR comparison and share exports through macOS Share.
- **Compound CLI History & Capture Recovery** — Group multi-step command-line edits into single undoable actions and protect recordings against interruptions.

## v0.7.0 — 2026-12-05

- **Collapsible Inspector Sections & Reset UI** — Collapse or expand inspector sections together and restore the default workspace layout in one click.
- **Help Beside the Preview** — Browse guided tutorials while keeping your preview and media tray visible on the left.
- **Synchronised Capture Recovery** — Save take manifests automatically so interrupted camera, microphone, and screen recordings can be recovered.
- **Audio Match & Per-Shot Picture** — Match dialogue tone across files and adjust per-shot framing without splitting the timeline.
- **Remembered Camera Tweaks & Place Names** — Save personal auto adjustments per camera and group libraries by opt-in local place names.

## v0.6.0 — 2026-12-04

- **Unified Inspector Masthead** — Give every tab a consistent header, clear section dividers, and neatly aligned controls.
- **Plain-Word Settings Switcher** — Jump between Settings sections with a clean single-row text switcher.
- **Compact Region Hiding** — Hide or restore Media, Timeline, and Inspector panes smoothly without leaving empty gaps.

## v0.5.0 — 2026-12-04

- **Multi Preview Grid** — Compare up to nine graded files side by side with synchronised playback and per-cell audio soloing.
- **Expandable Media Selector** — Browse libraries as a compact strip or a resizable grid with shared filters across tabs.
- **Shared Selection Across Tabs** — Carry one selection seamlessly across Media, Batch, and Workflows.
- **Movable Info Overlay** — Place or hide the file info overlay in any corner, edge, or centre of the viewer.

## v0.3.1 — 2026-12-04

- **Command Palette (⌘K)** — Find and run any tab, action, style, recipe, export preset, or recent folder from the keyboard.
- **One-Press Enhance (E)** — Improve picture, colour, framing, and audio in one press with undoable result chips.
- **Copy, Paste & Paste Special** — Transfer chosen edit groups between files in seconds.
- **Remember My Tweaks** — Save personal adjustments on top of automatic grading for consistent results across shoots.
- **Timeline Moments (M)** — Mark favourite ranges on the timeline to review, keep, or automate later.

## v0.3.0 — 2026-12-04

- **Grouped Tab Switchers** — Switch cleanly between related tabs from the inspector header and side rail.
- **Log Input & SDR Viewing** — Grade S-Log3 and Apple Log footage in scene light with standard or BT.1886 SDR previewing.
- **AI Generation Model Shelf** — Browse curated image and video models, refine prompts, and inspect results in one place.
- **macOS Photos Integration** — Import media from Photos and save finished exports straight back to an album.

## v0.2.0 — 2026-12-03

- **Audio Tab & 5-Band Equaliser** — Shape stereo audio with a 5-band equaliser, loudness presets, and a live visualiser.
- **Still Photo Style Carousel** — Audition creative looks directly below still photos in Media.
- **Guided Tutorials & AI Clean Up** — Learn with step-by-step tutorials in Help and remove distractions with AI Clean Up.
- **gopass Credential Support** — Load OpenRouter API keys securely from `gopass`.

## v0.1.0 — 2026-12-03

- **Initial macOS Release** — Edit photos and videos across Media, Styles, Picture, Text, Timeline, Unify, Batch, Workflows, and Export, with companion command-line tools.
