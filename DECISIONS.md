# DECISIONS.md — owner decisions and working agreements

These are the owner's standing decisions for Lutty. Read this file before planning, orchestration or release work. `AGENTS.md` covers how to build and test.

- **This file replaces agent memory.** Record a new owner decision here, in the same commit as the work it affects. Don't keep decisions in per-agent memory files.
- **Newest wins.** When a decision changes, edit its entry in place and add the date.

## 1. Working agreements

- **Coordinator model (2026-12-05).** Parallel workstreams run as T3 threads, each on its own branch. A thread ends its turn with `READY TO MERGE: <branch> @ <sha>`. Only the coordinator merges to `main`, runs the integrated suites, pushes and releases. Keep the main chat to plain-English status.
- **Four parallel streams (2026-12-25).** The owner asked for threads managed by Opus 5.6 medium on claude-100, with Gemini Neon high for the work and xhigh for code review, and Opus 5.6 high for UI design and review. Speed of development comes first: focused tests only, no waiting, and more than 20 GB of disk kept free. In this round a thread messages the coordinator with `READY TO MERGE` and carries on, instead of ending its turn. Split and rules: [Plans/parallel-streams.md](Plans/parallel-streams.md).
- **Tools and models (2026-12-04).** Homebrew packages and ML model downloads need no permission. To match another app such as darktable or RawTherapee, read its source from a shallow clone. Don't install it or run its build scripts.
- **Correctness reviews (2026-12-16).** Review significant batches for correctness.
- **Expert reviews at milestones.** When a major milestone lands with several workstreams merged, run two big-picture reviews
  - a **domain expert** (video, colour, audio, ML, macOS media)
  - an **engineering expert**

  They look for features built without expert technique, inferior implementations and missing big-picture issues. Feed the findings back to the owning workstreams as work items, and record any left unaddressed in `Docs/OPEN_ISSUES.md`. Batch these at milestones, not per merge.
- **No backwards compatibility yet (2026-12-22).** Lutty is in development and has no users. Saved projects, libraries, settings and CLI output from earlier versions don't need to keep working. Choose the simplest correct design, and don't write migrations, compatibility shims or upgrade warnings.
- **The code that read old projects and styles is gone (2026-12-23).** The owner agreed to remove it. Lutty no longer reads the 1.1 library, or brings edits, marks, styles, recipes and Composite projects from the shared library into a project. `.composite.json` files and folders of Reel settings stay, because the app and the command line still write them.
- **Releases go to the network share, and to GitHub when the owner asks** (2026-12-22, for v2.1.0 and its follow-up). Publish to `~/Shared/lutty`, the SMB share named `Shared` (`smb://<dev-mac>/Shared` → `lutty`; check with `sharing -l`), using `Scripts/dev release shared --version vX.Y.Z`. Never publish to `/Users/Shared/Lutty` or to `~mjburgess/Public`. GitHub releases go through `Scripts/dev release github`.
- **A small set of Swift tests (2026-12-22).** The owner had the Swift tests cut from 2,995 to about 600, plus 10–20% for cases with a high pay-off. The limit is therefore 720. A new test has to earn its place: see "Which tests to write" in `AGENTS.md`. The command-line scenarios weren't cut, and a release runs all of them.
- **Release toolchain (2026-12-22).** The owner doesn't want to move the dev Mac to Command Line Tools 27.2 for releases. Releases can use 27.0 or 27.2, matched exactly against `release_toolchains` in `Scripts/lutty-dev.toml`. The earlier 27.2-only pin followed the Mac mini's installed version. If a release can't be built on the dev Mac, use another linked Mac such as mac01-mjb.

## 2. Architecture approvals (2026-12-05)

1. **`SettingsRegistry` Stage 2** (Plan 96): approved. It is typed and built from the existing `LuttySettings` fields, the standalone `UserDefaults`/`@AppStorage` keys and the unambiguous candidates, with CLI `settings` commands. The open questions stay open as additive descriptors.
2. **`LibraryStore` v2** (SQLite WAL, `PRAGMA user_version = 2`, refuses files that require unknown capabilities, `parent_dir`-indexed tables, folder-scoped loads, dirty-row `saveMutations`): approved, in `LuttyCore`.
3. **`Package.swift` target split** into AppKit, CLIKit, ML and Record targets in one coordinated freeze window: approved and done.
4. **Core Image kernels → `.metallib`** (Option A): approved, **not yet done**.
   - Compile the CIKL kernels with Apple's Metal Toolchain (`xcrun metal -fcikernel` / `metallib -cikernel`) into a bundled `LuttyKernels.metallib`.
   - Verify pixel-for-pixel against `ColourRenderBoundaryTests`.
   - Then remove the `-DCI_SILENCE_GL_DEPRECATION` unsafe flag.
   - The Metal Toolchain must be installed on the dev and release Macs when this starts.

5. **Clocks that drift apart in a recording (2026-12-23):** Composite is to correct each stream with the clock speed its recording already saves (`clockRateRatio`), and the files themselves stay as recorded. First record for 30 minutes on real equipment, to check that the saved speeds are right. **Deferred by the owner on 23 December 2026.** It is the first step of [Plan 141](Plans/141-edited-sources-and-sync-NEXT.md).

## 3. Development machines (2026-12-10)

- **Machines:**
  - **mac00** (`ssh mac00`, M2 Max, 64 GB) is the dev Mac.
  - **mjb-air** (8 cores, 16 GB, Apple's own command-line tools, no GNU) is also used for development, including the four streams of 25 December 2026.
  - **mjb.mini** (`ssh mjb.mini`) is the previous one.
  - Each Mac serves its own `~/Shared` over SMB.
- **On mac00 the default userland is bash + GNU.** There, every shell, and every agent started by T3, gets GNU `sed`, `find`, `date` and the rest first, through `~/.config/shell/env.sh`. Write GNU-style commands. Scripts that need BSD behaviour call `/usr/bin/<tool>` by absolute path. Homebrew `libtool` is deliberately not on PATH.
- **T3 runs as a system LaunchDaemon** (`/Library/LaunchDaemons/local.t3code.remote.plist`), wrapped in `launchctl asuser <uid> sudo -u remote`. In the plain system session, Codex breaks ("Failed to synchronize managed preferences", network blocked). Don't run `t3 service install`. Restart with `sudo launchctl kickstart -k system/local.t3code.remote`.

## 4. Find Frames (2026-12-16)

The owner requested implementation of Find Frames across Lutty and `lutty-cli`, including intelligent selection. Provide a single discoverable help command that an agent can use independently. Keep integration in Lutty. The corrected CLI name is `lutty-cli`.

Support a single still, a sequence of actual video frames and samples across an interval. The owner requested a compact translucent label in the top right, sized to its film title and whole-second clock. Place larger italic grey subtitles at the bottom centre with a black outline and no background bar. Both fonts are independently selectable. Retain exact presentation timestamps for replay.

The owner requested independent per-film photographic treatment and an optional second look across a book, with reversible overrides. Match SDR source brightness for new Find Frames extractions, retain managed sRGB replay for old plans, and apply credits after both looks. Keep clean masters available for grading proofs.

## 5. UX overhaul (2026-12-22)

The owner approved the behaviour changes listed in [Plans/ux-overhaul/PLAN.md](Plans/ux-overhaul/PLAN.md) ("Choices that change behaviour") and the guide amendments in [Docs/UX-CRITERIA.md](Docs/UX-CRITERIA.md): "yes to all -- but make relaunch behaviour, save-at-quit, etc. as configuration variables in the settings menu". The coordinator relayed the decision.

- **Workflow preferences are settings.** Relaunch behaviour and Don't Save at quit are user settings, with the approved behaviour as the default. Other choices that are preferences rather than fixes follow the same rule. All go through `SettingsRegistry`, so `lutty-cli settings` can read and set them.
- **This reverses the Plan 131 zoom default.** Media opens fitted to the viewer.
- **Cinematic Focus is hidden until it works.** Its aperture and subject controls change neither the preview nor the export, so the app doesn't show them. The code may stay for the later feature.
- **Cloud AI starts with a US$20 monthly limit.** It is the preselected value when someone adds a key; they can change it or choose No limit. The app never adds a limit to an existing setup without being asked.
- **Volume for each shot is separate work.** It gets its own plan, because it probably changes the saved project format and the audio renderer. The overhaul adds only the one-step "Clearer Speech" button. [Plan 140](Plans/140-volume-for-each-shot-NEXT.md) and its recommended choices are accepted, to be built after the overhaul and not in this release (relayed by the coordinator).
- **Removing a file only hides it.** It leaves the project's list and stays out when the folder is read again. Its original, edits, marks and moments are kept, and come back with it. The command is Remove from Project, the name `project media remove` and Remove from Reel already use. A file the Reel or Composite uses has to be taken out there first.
- **Opening a folder never removes something you added yourself.** Another folder replaces the previous folder's files, and keeps every file added one by one.
- **Info in Media stays closed** until it is opened.
- **Release scope** (relayed by the coordinator): all three rounds of the overhaul, the settings above, and fixes for trims that delete transitions and Normalise exports that lose sound edits. No other new features. Anything else found goes in `Docs/OPEN_ISSUES.md`, unless it loses work or gives wrong output.
- **Not decided:** how long tooltips stay (F20), and always-saved projects (A-structure S3). Leave both as they are.

## 6. Sony A7C II and sharing (2026-12-22)

Experimental work on `experiment/sony-a7c2`. Plan and research: [`Plans/sony-a7c2/`](Plans/sony-a7c2/README.md).

- **Lutty Snap handles iPhone photos and clips too (2026-12-25).** It is not only for the Sony. The iPhone part comes first, because it does not wait for the camera-to-phone test.
- **An iPhone app is in scope.** A small companion, working name Lutty Snap, fetches the newest camera photo, applies a Lutty look and opens the iOS share sheet. Xcode is on this Mac and the owner's phone can be plugged in for testing (2026-12-25). The paid Apple developer account is bought when the two-week trial starts, not before.
- **Never make the owner join the camera's own Wi-Fi,** on the phone or the Mac. It breaks the internet connection and the workflow. The camera joins a network the owner already uses: home Wi-Fi, or the iPhone's Personal Hotspot when out. Prove that route on the owner's camera before buying the account or building the app.
- **Five stars on the camera means "share this one".** The Camera page and Lutty Snap still offer the **newest photo first** (2026-12-25), because the owner has usually just taken it. Starred photos are one click away.
- **The main case is away from home with only the camera and phone.** Offer the same flow on the Mac when the laptop is open.
- **Camera checks wait until everything is on `main`.** Development does not stop for them. Each one is written down in [`camera-checks.md`](Plans/sony-a7c2/camera-checks.md).
- **Features before transfer speed.** Design for the current USB 2 cable.
- **Lutty reacts when the camera is connected.** It opens a dedicated camera mode at launch, a fast pick, look and send flow for mass storage, and a shooting mode for remote control. When the app is already open there is a way to detect the camera. Aim for great results in a few clicks. Design: [`Plans/sony-a7c2/camera-desk.md`](Plans/sony-a7c2/camera-desk.md).

## 7. Performance overhaul (2026-12-22)

**Transition exports use the source frame nearest in time**, as the preview does. Frames beside a cut, or a gap in variable-frame-rate video, can differ by one from earlier versions. The owner accepted this.

## 8. Editing workflows and roadmap (2026-12-23)

- **Keep quick single-video editing and sharing simple.** Multi-clip editing and advanced NLE work belong in a separate tab with their own [deferred plan](Plans/150-multi-clip-editor-DEFER.md). Opening, editing or sharing a single video must never require a sequence or an extra mode choice.
- Expand the existing plans and mark priority work `-NEXT`. The [roadmap](Plans/README.md) proposes the order and implementation details. This is a planning decision, not approval of individual architectures, model licences or release scope.
- **Core scenarios (2026-12-25).** Ten jobs from the owner's own work, in [`Plans/scenarios/`](Plans/scenarios/README.md), refine Lutty's core capabilities. They don't exclude other features. Each gets an excellent tutorial and full help, shipped with the capability.
- **Agents may leave drafts (2026-12-25).** A Drafts folder holds ordinary projects, each with one small file saying what was asked, what was decided and whether it is ready. No revisions or approval history. Agents still never send, post or delete originals.
- **The Shared list keeps a copy of each original (2026-12-25),** and shows how much space the copies use.
- **Tidied class recordings are held back (2026-12-25)** until hiding learners passes on a real recording.
- **Live zoom comes before the larger cursor (2026-12-25)** in Plan 119.
- **Films, exact frames and photo books are not a priority (2026-12-25).** This changes the place of Make Collection in the next entry. What is built stays.
- **Focus on three journeys.** Prioritise a quick first result and easy corrections in Finish Shoot, Finish Recording and Make Collection. Photos, Video, Reel, Record, Lessons and Collections describe activities. They do not require six permanent tabs. Keep automation, speed and reliable delivery common to all three.
- **Keep specialist workflows separate.** Prioritise simple selective adjustments, accurate automatic output and clear speech. Defer professional scopes, advanced mastering and broadcast infrastructure. Full VFX, 3D and professional audio workstations are outside Lutty's scope. The [roadmap](Plans/README.md) details the split.

- **Five stars is a pick (2026-12-23).** Lutty's pick and the camera's five stars are the same thing, and the app calls it five stars. Pictures starred on the camera come first and need no second choice. Build all of [Plan 188](Plans/188-pick-look-send-NEXT.md) now: pictures that appear at once for RAW and JPEG, choosing on the card, and one screen to style and send the picks.
- **Make shortcuts easy to discover (2026-12-23).** Pressing `?` shows the key on every control that has one, and a panel over the inspector lists every shortcut that works on that screen or across the app. Build [Plan 189](Plans/189-shortcut-guide-NEXT.md) next, straight after Plan 188 and before the recording clock check.
- **One rule for keys (2026-12-23).** The current mode wins, then the tab, then the whole app, so a letter may mean different things on different tabs. `⌘` keys and playback keep one meaning, `P` stays five stars, and a key that deletes or rejects never does something harmless elsewhere. Tabs are `⌘1`–`⌘9` in sidebar order, and pages inside a tab are `⌃1`–`⌃3`. Plan 189 lists every changed key.
  - `⌘Return` presses the tab's main button, so on Batch it applies the edits. Exporting a batch has no key of its own.
  - `⌘[` (Back to Composite) stays a command people can change, not a fixed key.
  - The large main button of a tab draws its own key, so the guide puts no badge on it.
- **Aim for the best workflow of any app:** quick and effective, without overwhelming anyone.

## 9. DJI Avata 2 (2026-12-23)

The owner has an Avata 2 and Goggles 3, and asked for the DJI work to be written up as `-NEXT` plans. Research and checks: [`Plans/dji-avata-2/`](Plans/dji-avata-2/README.md). The owner records the test clips later. As in section 8, this is a planning decision, not approval of release scope.
