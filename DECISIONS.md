# Owner decisions

Standing decisions for Lutty. Read this before planning, coordinating or releasing. [`AGENTS.md`](AGENTS.md) covers building and testing.

- **Record new decisions here,** in the same commit as the work they affect. Don't keep them in agent memory.
- **Newest wins.** Edit the entry and its date. Finished instructions are removed. Git history keeps them.

## 1. Working together

- **Coordinator (2026-12-05).** Parallel work runs in T3 threads, each on its own branch. Only the coordinator merges to `main`, runs the wide tests, pushes and releases. Status to the owner is in plain English.
- **Four parallel streams (2026-12-25).** Opus 5.6 medium manages. Gemini Neon does the work (gemini-200, then gemini-80), and Opus 5.6 high stands in when both are out, so work never waits for a quota. Opus also does interface design and review. Speed comes first: focused tests, no waiting. Rules: [parallel-streams.md](Plans/parallel-streams.md).
- **At least 20 GB of disk stays free (2026-12-25).** Builds refuse to start below that.
- **Tools and models (2026-12-04).** Homebrew packages and model downloads need no permission. To match another app, such as darktable or RawTherapee, read its source from a shallow clone. Don't install it or run its scripts.
- **Reviews (2026-12-25).** One code review and one round of fixes per milestone, then merge. Minor findings go to [`OPEN_ISSUES.md`](Docs/OPEN_ISSUES.md). Faults that lose work, leak private data or give a wrong result are always fixed first. Opus reviews new or redesigned screens only. After a major milestone, a domain expert (video, colour, audio, macOS) and an engineering expert look for weak technique and missing big-picture issues. When the owner asks for a report's findings to be implemented, do all of them, or say which not and why.
- **No backwards compatibility yet (2026-12-22).** Saved projects, settings and command output from earlier versions don't need to keep working.
- **Tests (2026-12-25).** A time limit on the everyday tier replaces the limit of 720 tests. The rules on which tests are worth writing stay: see `AGENTS.md`.
- **Undo, Automation and the command line (2026-12-25)** are required for edits to media, timelines and projects, not for settings, camera control, live streaming or exports.
- **The repository and [release roadmaps](Plans/roadmaps/README.md) are public.** Pushing finished work to `main` is approved (2026-12-25). Keep out names, places, serial numbers and the owner's own media.

- **v2.4 Mac expansion (2026-12-29).** [M10–M16](Plans/roadmaps/v2.4.0-mac-studio.md) add file-based models, video, point clouds, scene editing, optimisation, publishing and agent workflows. Splat experiments run separately. Live acquisition and Snap remain in v2.5.
- **Offline website delivery (2026-12-29).** Offer portable HTML for objects and editable website folders with a local copy of Three.js. Preview before or after export on this Mac. Use the same loopback-only server in Lutty and the CLI. Keep phone and network sharing separate.
- **3D workspace (2026-12-29).** Keep 3D work inside Photo & Video projects. Start from Media selection and reopen from Collections. Use a contextual **3D** tab, keep processing in Activity and deliver through Export. Keep the experimental room separate. See the [interaction study](Plans/mockups/v2.4-lutty-3d.html).

## 2. Releases

- **v2.4.0 GitHub release (2027-01-01).** The owner approved publication after automated and app checks. Keep hardware and display trials as documented follow-up. Preserve unfinished work privately during the move to another Mac.

- **Samples (2026-12-27).** Store redistributable binary examples and test fixtures in Git LFS. Ship only the [example pack](Samples/README.md) and its credits in a separate verified ZIP. The installer reuses unchanged samples across versions. Keep test-only files, local downloads and personal media out of the pack.
- **Releases go to the network share, and to GitHub when the owner asks (2026-12-22).** Use `Scripts/dev release shared --version vX.Y.Z`, which publishes to `~/Shared/lutty` (the SMB share named `Shared`). Never publish to `/Users/Shared/Lutty` or another user’s Public folder. GitHub uses `Scripts/dev release github`. A release runs every command-line scenario.
- **v2.3.0 GitHub release (2026-12-27).** The owner approved publication after the automated and running-app checks. Defer WhatsApp paste, iPhone and drone imports and a real-microphone Replace Voice take to [owner follow-up](OPEN_ACTIONS.md#v230-mac-release). The [Mac release](Plans/roadmaps/v2.3.0.md) ends the feature freeze.

- **v2.5.0 · Lutty Snap & Spatial Capture (2026-12-29).** Keep guided phone scans, LiDAR, RoomPlan, Sony fusion, splats and full game capture here. Include iPhone quick sharing and starred Sony transfers in [25.7 and 25.8](Plans/roadmaps/v2.5.0.md#share-while-away-from-the-mac). A proven Sony wireless limitation can ship with Mac delivery. [Capture real spaces and objects](Plans/roadmaps/v2.5.0.md) for Three.js and similar engines. Deliver a usable textured mesh and independent gameplay geometry. Guide Game Environment capture and offer [three export presets](Plans/roadmaps/v2.5.0-spatial-scenes.md#export-presets). Default to Interactive Game for this mode. Gaussian splats remain optional. Preserve the observations needed for reconstruction in v2.4.0.
- **v2.4.0 · Computational Photography & Lutty 3D Foundations (2026-12-29).** Bring forward Mac spatial sessions, selection, object reconstruction, GLB and Three.js export, agent assistance and an experimental game export with three presets. Physical Sony acceptance is deferred to owner follow-up. Keep simulated and file-based checks. The [release scenarios](Plans/roadmaps/v2.4.0.md) define the approved scope after v2.3.0 ships. Include Sony capture, Mac Live Photo import, drafts on arrival, Shared history for clip exports, named chapters and agent-prepared shoots. Follow the [four stream assignments](Plans/parallel-streams.md). Use Astra 6.3 agents for the parallel kickoff.
- **Toolchain (2026-12-22).** Command Line Tools must match `release_toolchains` in `Scripts/lutty-dev.toml`, now 27.0 or 27.2. `Scripts/dev doctor` checks. Don't upgrade the dev Mac for this: use another linked Mac.

## 3. Macs

- The 16 GB development Mac uses Command Line Tools for Lutty and Xcode for Snap. Keep `xcode-select` on Command Line Tools. Use the 64 GB M2 Max for larger experiments. Each Mac serves its own `~/Shared`. Keep hostnames and service instructions in ignored `.lutty-machines.local.md` on the relevant machine.

## 4. Architecture

- **Core Image kernels move to a `.metallib` (approved 2026-12-05, not done).** Compile them with Apple's Metal Toolchain into a bundled `LuttyKernels.metallib`, compare pixel for pixel with `ColourRenderBoundaryTests`, then remove the `-DCI_SILENCE_GL_DEPRECATION` flag. The toolchain must be on the dev and release Macs first.
- **Settings** go through `SettingsRegistry`, and **the library** through `LibraryStore` in SQLite.
- **Clocks that drift in a recording (2026-12-23).** Composite is to correct each file with the clock speed its recording saves (`clockRateRatio`). Recorded files stay as they are. First record for 30 minutes on real equipment, to check that the saved speeds are right. The owner put this off. It is the first step of [Plan 141](Plans/141-edited-sources-and-sync-NEXT.md).
- **Transition exports use the source frame nearest in time,** as the preview does (2026-12-22).

## 5. What Lutty is for

- **Ten core scenarios (2026-12-25)** from the owner's own work refine its core: [`Plans/scenarios/`](Plans/scenarios/README.md). They exclude nothing. Each gets an excellent tutorial and full help, shipped with the capability.
- **Aim for the best workflow of any app:** quick and effective, without overwhelming anyone.
- **Opening one video, trimming and sharing it takes no extra steps,** sequence or mode. Multi-clip editing belongs in a separate tab.
- **Focus on finishing a shoot and finishing a recording.** Films, exact frames and photo books are not a priority (2026-12-25). What is built stays.
- **Keep specialist work separate.** Prefer simple selective adjustments, accurate automatic results and clear speech. Professional scopes, advanced mastering and broadcast tools wait. Full visual effects, general 3D modelling, game authoring and professional audio workstations are out of scope.
- **A plan is not approval** of an architecture, a model licence or a release.

## 6. How it behaves

- **Workflow preferences are settings (2026-12-22),** with the approved behaviour as the default, such as what happens on relaunch and Don't Save at quit.
- **Media opens fitted to the viewer.** Info in Media stays closed until it is opened.
- **Removing a file only hides it.** Its original, edits, marks and moments are kept, and come back with it. A file used in a Reel or Composite has to be taken out there first.
- **Opening a folder never removes something you added yourself.** It replaces only the previous folder's files.
- **Cinematic Focus stays hidden** until its controls change the preview and export.
- **Cloud AI starts with a US$20 monthly limit** when a key is added. It can be changed. Lutty never adds a limit to an existing setup.
- **Not decided:** how long tooltips stay, and always-saved projects. Leave both as they are.
- **Five stars is a pick (2026-12-23).** Lutty's pick and the camera's five stars are the same thing.
- **One rule for keys (2026-12-23).** The current mode wins, then the tab, then the whole app. `⌘` keys and playback keep one meaning, `P` is five stars, and a key that deletes or rejects never does something harmless elsewhere. Tabs are `⌘1` to `⌘9` in sidebar order, and pages inside a tab are `⌃1` to `⌃3`. `⌘Return` presses the tab's main button. `⌘[` (Back to Composite) can be changed. `?` shows every key.

## 7. Agents, sharing and teaching

- **Agents may leave drafts (2026-12-25).** A Drafts folder holds ordinary projects, each with one small file saying what was asked, what was decided and whether it is ready. No revisions or approval history. Agents never send, post or delete originals.
- **The Shared list keeps a copy of each original (2026-12-25),** and shows how much space the copies use. The list holds the newest 200 entries, and never drops an older one whose copy may be the only original left (coordinator's choice).
- **Assisted editing (2026-12-27).** Ship Hide Participants with an explicit warning about missed faces, names, notifications and unchanged audio. Keep existing Privacy Check decisions and raw-source protections. The editor reviews the finished recording before sharing. No one-hour proof or blanket export ban is required for v2.3.0. In v2.4.0 add [Remove Regions](Plans/12-remove-regions-NEXT.md) as an occasional advanced edit. Teams or Zoom normally stays off the recorded desktop.
- **Live zoom comes before the larger cursor (2026-12-25)** in Plan 119.

## 8. Camera, iPhone and drone

- **Computational photography (2026-12-27).** Put RAW exposure merging, burst noise reduction, handheld HDR and night photography, automatic improvement, Sony capture modes, best moments and moving photos, and HDR still delivery in v2.4.0. Start with the α7C II in [Plan 148](Plans/148-raw-development-NEXT.md).
- **Never make the owner join the camera's own Wi-Fi,** on the phone or the Mac. The camera joins a network the owner already uses: home Wi-Fi, or the iPhone's hotspot when out.
- **The newest photo comes first (2026-12-25),** ahead of five-star ones, which are one step away.
- **Lutty reacts when the camera is connected.** A card opens a fast pick, look and send page. Remote control opens a shooting page. Features come before transfer speed.
- **Lutty Snap, the iPhone app (2026-12-28),** handles iPhone photos and clips first, then the Sony's: [Plan 190](Plans/190-lutty-snap-iphone-NEXT.md). The owner's phone can be plugged in for testing. The paid Apple developer account is bought when the two-week trial starts, not before. **Scheduled for v2.5.0.**
- **Sony checks on the real camera** are listed in [`camera-checks.md`](Plans/sony-a7c2/camera-checks.md). Development doesn't wait for them.
- **DJI Avata 2 (2026-12-25).** Lutty only reads the drone, never writes to it or controls it, and never shows its serial number. Build [Plan 184](Plans/184-drone-footage-NEXT.md). Plans 185 and 186 wait, because the owner's clips need neither.

## 9. Find Frames

- One help command, `lutty-cli help frames`, that an agent can use without other instructions.
- Exact presentation times are kept, so a set can be made again.
- The film label is small and translucent, top right, with the title and a clock in whole seconds. Subtitles are larger, grey italics, bottom centre, with a black outline and no bar. Each font can be chosen.
- Each film can have its own look, with a second look across a book. Credits go on after both. Clean masters stay available.
- New frames match the brightness of their SDR source.
