# Open issues

This file tracks the v0.3.0 backlog and its verification. The numbered sections preserve the original requests and acceptance criteria. The execution record identifies measured results and outstanding release checks.

## v0.7.0 development handoff

- Live interface checks still cover preview overlays, rail alignment and fullscreen chrome, collapsing and revealing inspector sections, tutorial Feedback and Reset UI. The owner approved the AI Generation and Workflows layout and the wider UI refactor on 5 Dec 2026, and workstream F is implementing them. See [Sections, Reset UI and Help](#sections-reset-ui-and-help).
- Place names now have Media, Settings (`Settings › Editing › Place Names`) and CLI (`media places [--resolve] [--clear]`) wiring verified against stubs/fixtures; live Apple lookups on supported macOS versions, saved names after restart/offline reuse, offline fallback retry, clear flow, and GUI/VoiceOver checks remain open. Personal Auto now has camera-tagged CLI registration (`--camera-make`, `--camera-model`), metadata-backed dispatch (`grade auto`, `auto bias save-from`, `auto bias update`), and camera-tagged fixture coverage verified on `main`; live Styles and Settings checks and Stage 2 suggestions remain open. Per-shot Picture app activation (`ShotPictureScopeHeader`, `.shotDelta` sliders, coalesced drag/reset, Single/Multi retimed & gap parity, timeline override pip) is now verified headlessly on `main`, while live GUI checks and CLI activation remain open.
- Audio Match now has Batch (`batch.audio` / **Match Audio…**), Audio **Match to…** (`audio.match`), CLI (`audio profile`, `audio match`, `highPassHz` in recipes), and Automation v10 stored-value replay wired and verified with synthetic fast, media, and prototype CLI tests on `main`; real-footage live listening, speech fallback on real footage, non-unit-speed subrange/preroll checks, and live GUI verification remain open. Capture now has its camera/microphone AVFoundation adapter, macOS 14+ ScreenCaptureKit adapter, embedded system audio MOV muxing, and `RecordLiveCaptureCoordinator` multi-stream sync verified with synthetic fast/media tests on `main`; Record UI/CLI (see [Record capture tab](#record-capture-tab)); Composite handover and real-hardware permission/TCC, target closure/disconnect, long-take drift, sleep and abrupt-termination recovery checks remain open.
- Continue on the Mac mini using the [development handoff](Plans/development-resume.md). Both debug builds/tests and the pinned release toolchain now target `mjb.mini`'s CLT 27.2 / Swift 6.4.2.1.9 / SDK `26B118` setup.

### Workstream E: CLI parity, probes, settings registry and workflow additions

- **`WorkspaceOperation.swift` split (Plan 95 prerequisite)**: `Sources/LuttyCLI/WorkspaceOperation.swift` now keeps the struct, `run()` and the dispatch switch (295 lines); helpers moved verbatim into `WorkspaceOperation+Media/Looks/Edits/View/Timeline/Export.swift`. Behaviour-neutral: the normalised line multiset matches the original apart from imports, extension wrappers and `private` dropped where a member is now used across files. Verified on `mjb.mini`: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` passed with no warnings in `LuttyCLI`; `python3 Scripts/test_section_inventory.py --self-test` passed; `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` passed 1,077 tests in 89 suites (95.8 s); `Scripts/test_cli.py --match media|view|export|edit` passed 3 + 3 + 1 + 1 scenarios. No live GUI checks needed.

- **Plan 94 probes**: all six probe scripts exist. Results and what is still open are recorded with the Plan 94 Spotlight results below.
- **Plan 96 constants audit**: written into the plan. It has 10 owner decisions open. The registry will start from the existing settings and the uncontroversial candidates.
- **Plan 95 parity inventory, report-only check and `export quick`**: `Tests/Resources/cli-parity.json` has 330 entries and 168 commands. In report-only mode, `CLIParityTests` found 0 shortcut actions or Automation steps missing from the inventory, and 10 uncovered items with no command: per-shot grading (the commands exist but aren't registered), Composite and Record projects, `clearSelection` and per-item My Auto clear. `export quick` replays the workspace's `lastExport`, which `export run` writes. `QuickExportConfiguration` now lives in LuttyCore with unchanged Codable keys. Verified: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` passed; after a rebase on local `main` at c144391, `Scripts/test.sh fast` passed 1,082 tests in 91 suites (122.3 s, load about 5); section inventory passed (84 ids, 0 problems) and its self-test passed; `test_cli.py --match` passed for export (2, three repeated runs during the review fixes), cli_parity, media (3), view (3), edit and contract (2). `export quick --dry-run` now emits typed JSON values and shares destination validation with the app via `QuickExportValidation`. Owner decisions open: whether `media mark` gets undo history (the app keeps marks outside history), the 12 proposed exemptions, and an optional `auto bias save-from --apply-here`.
- **Share…**: finished export rows, including Quick Export's, offer **Share…** beside Show in Finder and Save to Photos, and in the row's context menu. It shares only the finished file via AppKit `NSSharingServicePicker` with a click-time file-existence check and a basename-only alert if missing. Waiting, rendering, failed and cancelled rows offer nothing, and neither does a finished row whose file has gone. Verified only by building `LuttyApp`. Live GUI checks still open:
  1. Share a finished video and a finished still from the button and from the context menu. Check that AirDrop, Messages and Mail are listed.
  2. Cancel the sheet and confirm nothing changes.
  3. Confirm failed, cancelled and running rows show no Share…, and that it disappears after the output file is deleted.
  4. Check that VoiceOver reads "Share" and that the tooltip appears.
  5. Check that the button row fits a narrow panel with Save to Photos shown.
  Quick Export has no result view of its own: it only shows a status message and adds a normal export row, so Share… is reached from that row. A Share action in the status message, and a "Share Latest Export" palette entry beside `revealOutput`, remain possible follow-ups.

### Workstream C: Batch Culling, clip organisation, Moments and Speed

- **Batch Culling milestone 1 (plan 51 stages 1–2, CLI)** verified on `mjb.mini` after rebasing on local `main` (`6d6d331`): `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (21.6 s, 0 errors); `python3 Scripts/test_section_inventory.py` and `--self-test` (84 registered ids, 84 used, 0 problems; mutations caught); full `Scripts/test.sh fast` (1,102 tests in 93 suites passed in 130.5 s, load about 6.5); `Scripts/test.sh fast --filter 'BatchCulling|MediaMarkHistory|EditHistory|Shortcut|LibraryReference|CLIParity'` (50 tests in 6 suites passed); `Scripts/test.sh media --filter 'BatchCulling|MediaMarkHistory|EditHistory|ShotGrading|LibraryReference|AudioEditing'` (59 tests in 6 suites passed in 14.8 s); `python3 Scripts/test_cli.py --match 'contract|cull|history|mark|moments'` (before the rebase) and again after it with `cli_parity|export_quick` added (8 passed: contract, generation_contract, manual_moments, automation_moments, crop_geometry_history, cli_parity, export_quick, cull). `media mark` now records undoable `media` history in the CLI journal and the app, which settles the plan 95 owner question about marks and history; the `cli-parity.json` reasons that mention it can be updated.
- **Open for culling:**
  1. Measure `CullAnalyzer` on real stills and clips (`LUTTY_CULL_PROBE=1 LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'BatchCullingTests/probeSamplesDirectoryPerformance'` after `Scripts/fetch-samples.sh`) against the plan's targets: median under 60 ms per still and warm cache reload under 5 ms.
  2. Tune the sharpness mapping, the blur and exposure thresholds and the blink EAR gates on real footage and real portraits, including squinting and sunglasses. The current tests use generated images.
  3. Burst grouping on real clips (the two Lavender clips should group, Pacific Cove should not) and log rendering for video samples are unverified on footage.
  4. Live GUI checks: P/X/U on Media and Batch (and not on other pages), the status message, ⌘Z/⇧⌘Z and the History panel for single, coalesced and bulk marks, and marks surviving relaunch and relink after the move from UserDefaults.
  5. Stage 3 (Cull mode UI, stacks, HUD, loupe, compare, `AppExportScope.picked`, Batch badges, a `.analysis` job kind) and the `Cull a Shoot` tutorial are not built yet.

### Record capture tab

Workstream D, branch `ws/d-record-composite-stream`, milestone 1: [plan 82](Plans/82-record.md) stage 1 plus the review screen.

- **Verification on `mjb.mini` (CLT 27.2 / Swift 6.4.2 / SDK `26B118`), after rebasing onto local `main` `1c033b7`**:
  - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`: passed in `60.0s`, 0 errors, 0 Swift warnings in branch files.
  - `python3 Scripts/test_section_inventory.py` and `--self-test`: `95 registered ids, 95 used, 0 problems`; 7/7 seeded mistakes caught.
  - Full `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast`: `1131` tests in `95` suites passed (`142.9s` test time, `229s` wall clock).
  - `Scripts/test.sh media --filter 'Record|CompositeLayout'`: `77` tests in `14` suites passed, of which `18` are media tests that ran in this tier.
  - `Scripts/test_cli.py --suite prototype --match 'contract|record_cli|cli_parity|cull|media_preview_layout|custom_layout|export_quick'`: `8 passed, 0 pending, 0 failed`. In report-only mode, `cli_parity` still lists the five `media cull …` commands from `main` as missing from `cli-parity.json`. That gap was already on `main`, so strict mode would fail until the culling owner adds them. The `markPick`, `markReject` and `clearMark` entries still say `not-recorded`.
  - 1-minute load stayed between `4.3` and `12.3`; the peak was just after the build, and tests waited for it to drop below 12.
- **Record hardening & Composite stage 0 (`mjb.mini`, CLT 27.2 / Swift 6.4.2 / SDK `26B118`, rebased onto `origin/main` `6285380`):**
  - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`: passed in `24.15s` (0 errors, 0 Swift warnings).
  - `python3 Scripts/test_section_inventory.py --self-test`: passed (`99 registered ids, 99 used, 0 problems`; 7/7 seeded mistakes caught).
  - Full `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast`: passed (`49s` wall clock; Phase 1 parallel CPU `733 tests in 64 suites` in `28.933s`, Phase 2 serial media `532 tests in 44 suites` in `17.854s`; `1,056` executed test cases passed, `211` media/opt-in cases skipped).
  - `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh media --filter 'Record|CompositeLayout'`: passed (`115 tests in 14 suites` in `7.432s`, executing `15/15` `RecordCaptureWriterTests` in `3.332s` and `17/17` `RecordLiveCaptureSyncMediaTests` in `4.098s`; remaining fast/unrelated cases skipped by tier/filter).
  - `LUTTY_NATIVE_DEBUG=1 python3 Scripts/test_cli.py --suite prototype --match 'contract|record_cli|cli_parity|export_quick'`: `5 passed, 0 pending, 0 failed` (`contract`, `generation_contract`, `cli_parity`, `export_quick`, `record_cli`). `cli_parity` (`capabilities=181, json=176`) reports `0` CLI-doc or JSON mismatches; only the 5 pre-existing `media cull …` commands on `main` remain in `inCapabilitiesNotInJSON`.
  - 1-minute load stayed between `3.29` and `6.02` throughout verification.
  - **VolumeSpace note:** `RecordDiskSpace` delegates unmounted-volume / dangling-symlink / ancestor traversal to `VolumeSpace.isUnmountedVolumePath` and `VolumeSpace.nearestExistingAncestor`, while retaining its `statfs` stale-directory guard, `.volumeAvailableCapacityKey` (intentionally avoiding `.volumeAvailableCapacityForImportantUsageKey` APFS purgeable snapshot space during sustained high-bitrate capture), and POSIX `statvfs` fallback for ExFAT/FAT32/SMB volumes.
  - **Composite stage 0 preview spike (`9b6227b` -> `9b6227b` rebased):** Route A (one `AVPlayer` per source + Core Image/Metal `CompositeSpikeRenderer`) selected over Route B (`AVMutableComposition` + `AVVideoCompositing`). Headless synthetic benchmarks (1080p and 4K, 3 and 4 sources): Route A held 30 fps with 0% dropped frames, 5–27 ms p95 layout switches, ≤ 0.14 ms inter-source sync, and exact pre-encode pixel parity (1.1/255 mean RGB8 post-H.264 diff vs 2.0 limit); Route B failed layout-switch latency (50–83 ms p95, 0.7–1.3% drops). Keep optional half-scale preview setting for 8 GB Macs in Stage 1 (`LUTTY_NATIVE_DEBUG=1 Scripts/composite_playback.py`).
  - **Owner decisions open (with verification verdicts from `capture-av-verification.md`):**
    1. **Capture-AV #1B–C (`CONFIRMED`, critical — drift strategy):** Archival `voice.wav` + persisted `(clockDriftPPM, clockRateRatio)` + smooth 2 ms ramped true-drop concealment shipped now (zero mid-speech slow-drift clicks); owner to decide after the 30-minute real-hardware soak whether standalone `camera.mov` / `voice.wav` also require real-time host-clock ASRC (Option A) or archival WAV + Composite offline retime (Option B).
    2. **Capture-AV #4 (`CONFIRMED`, major — 10-bit/HDR camera default):** Native `420v` 8-bit SDR + explicit NCLC tags (and automatic HEVC `Main10` when 10-bit buffers arrive) shipped; owner to decide whether Continuity Camera / HDR devices default to 10-bit `x420` HLG capture under HEVC or stay 8-bit SDR with an opt-in HDR toggle.
    3. **Capture-AV #5 (`CONFIRMED`, critical — `SCContentSharingPicker` UX):** **"Choose Screen…"** per-session picker shipped at the top of the Screen menu as the default App flow (with temporary `window.sharingType = .none` self-exclusion), keeping the persistent Displays/Windows/Apps list below a divider as fallback; owner to confirm whether to keep the persistent list visible when TCC is granted or fold it behind a fallback toggle.
    4. **Capture-AV #6C (`CONFIRMED`, major — mic channel routing):** Hardcoded mono mic (`microphoneChannels = 1`) breaks 2-input USB interfaces & split-track dual-lav receivers; owner to decide whether to add a Microphone Channel Mode selector (`Mono — Mix`, `Input 1`, `Input 2`, `Stereo`) in Capture Setup & CLI now or defer until after Composite Stage 1.
    5. **Capture-AV #7C / BP1 (`CONFIRMED` / `PARTLY RIGHT`, major — Unified Capture Source Hub):** Preview teardown before countdown remains for now (after removing `.medium` preset poisoning and adding `RecordCameraFormatScorer`); owner to confirm deferring unified Capture Source Hub (`Preview → Countdown → Record → Stream`) to Plan 82 Stage 3 / Plan 83.
  - **Minor / deferred / cross-workstream items (with verdicts):**
    - **Capture-AV #13 remainder (`CONFIRMED`, minor):** Additive NCLC, drift, dropped-frame, and `pointerLogFileName` sidecar fields landed; 3-slot `RecordStreams` rigidity (`extraStreams`) deferred to Stage 5; cursor-baking toggle (`showsCursor = false` when pointer log is active) deferred to Stage 4.
    - **Capture-AV #14 (`CONFIRMED`, minor — CLI polish):** `--content` comma-splitting (needs repeatable options in `Contract.swift`), real Core Audio HAL mic formats in `record devices`, immediate `SIG_DFL` restore on double-SIGINT, returning finalized manifest/`takeDirectory` on `.allStreamsFaulted`, `kCMIOHardwarePropertyRunLoop = NULL`, and embedded `__TEXT,__info_plist` for `lutty-cli` remain open for a CLI polish pass.
    - **Capture-AV #15 (`CONFIRMED`, minor — metering & audio-only Review):** Meter ballistics / peak-hold / clip-latch, system-audio meter display, optional `vDSP`, and `voice.wav` / audio-only playback in `RecordReview` remain open for Capture UI polish.
    - **Capture-AV #16 (`PARTLY RIGHT`, minor — `Share…` / `export quick`):** Handled centrally / Workstream E (outside Workstream D).
    - **Capture-AV BP3 (`CONFIRMED` / `NEEDS HARDWARE`, major for Plan 83):** `CGVirtualDisplay` VSync pacing & Stream + "Record too" audio-feedback / `excludesCurrentProcessAudio` traps deferred to Plan 83 Stage 0 spike.
  - **Hardening live checks still needed (hardware, TCC, GUI — Capture-AV BP4 + hardening):**
    1. **30-minute real-hardware soak:** USB mic + Continuity Camera (including portrait horizon rotation via `RotationCoordinator` & HDR) + 4K/5K Retina screen + static slide stretches + mid-take Bluetooth A2DP↔HFP switch; inspect persisted `clockDriftPPM`/`clockRateRatio`, lip-sync, NCLC `colr` atoms, actual MB/min vs `RecordPlan` bitrate/CQP, and rolling observed write-rate disk guard.
    2. **`SCContentSharingPicker` on ad hoc signed build (macOS 14 & 15+):** **"Choose Screen…"** without persistent Screen Recording TCC, display/window/app name display, Lutty window exclusion (`sharingType = .none`, including mid-recording new Lutty windows) + `ui screenshot` restored on stop/cancel, system audio (`capturesAudio = true`) consent behavior, and stale filter recovery on **Record Another Take**.
    3. **Real ExFAT external SSD:** create take (`O_CREAT | O_EXCL` fallback), checkpoint (`FileIdentity` post-rename re-stat), finalize, and test unmounted `/Volumes/<name>` guard in App & CLI.
    4. **Real `SIGKILL` + Sleep + Quit lifecycle:** `kill -9` mid-take + Apple Menu / lid-close sleep (`NSWorkspace.willSleepNotification`, during both `.starting` and `.recording`) + `⌘Q` during `.starting`/`recording`/`finalising` (`finishForQuit()`), then recover via App Recovery UI and `lutty-cli record session recover FOLDER` (verifying MOVs + repaired RIFF WAV play cleanly, and macOS 14 `AVAudioFile` close race is resolved).
    5. **Camera preview native format & >2-channel audio interface:** Confirm FaceTime & USB UVC cameras hold native HD format without `.medium` 480×360 downgrade and transition cleanly into recording; check >2-channel USB HAL audio interface input.
    6. **Composite Stage 0 real-footage check & headless CLI unplug:** Measure Stage 0 Route A on real 4K VFR screen + 1080p HLG camera + audio + display vsync; test `lutty-cli record run` USB unplug mid-take and double Ctrl-C.
- **Not done yet** (milestone 1 baseline; `RecordScreenChoice.application.displayID` now resolved in hardening):
  - Composite hand-over, Quick Export of the composed take and the composed review all need [plan 80](Plans/80-composite-NEXT.md) stage 1. **Continue in Composite** is shown disabled.
  - Global cue keys and the pointer log (stage 4).
  - Settings › Keys needs a note that ⌃1–⌃3 can clash with Mission Control's Switch to Desktop shortcuts.
  - The camera and microphone usage strings in `Scripts/build-app.sh` still say "Capture workspace".
- **Live checks still needed (hardware, TCC, GUI)**:
  1. Camera, microphone and screen permission prompts on an ad hoc signed build, including Allow… / Open Settings and reopening after granting screen access.
  2. Each source alone and together: display, window (including a window on a secondary Retina display) and app capture. Check Lutty's windows, the floating strip and the menu-bar item are absent from the recording.
  3. The camera preview hands the camera to the recording without a "device in use" error and comes back after Record Another Take. The camera-slot message when the camera is in use or disconnected.
  4. The mic meter moves before recording and stops (system mic indicator off) when leaving Capture or switching apps. The preview pauses when Lutty is inactive or covered.
  5. Countdown: Esc and Cancel during the permission prompt and the countdown restore the preview. ⌘Return starts and stops. ⌃1–⌃3 switch subtabs. VoiceOver announces the countdown.
  6. Floating strip: clicks work without activating Lutty, Full Keyboard Access and VoiceOver reach its buttons, and it resizes for faults and mark counts. The menu-bar time updates and Mark / Stop / Show Lutty work.
  7. Unplug the camera mid-take without `voice.wav`: the microphone continues in a fallback `voice.wav`. Unplug the only source: the take ends with "Every source stopped".
  8. Low disk: warning at 10 minutes and a clean stop at 1 minute. Save To on an unplugged drive blocks Record.
  9. Quit while recording ("Stop recording and quit?") and while finishing ("Lutty is finishing the recording…"); files are finalised.
  10. Attachments copied into `attachments/` when the take finishes, marks in `session.json`, the review lists layout, attachments and marks, and Discard moves the take to the Bin.
  11. `lutty-cli record run` with granted permissions, including Ctrl-C mid-take and a 30-minute drift check between camera, microphone and screen.

### Post-v0.7.0 place names and Capture adapter

- **Integrated verification on Mac mini (`mjb.mini`, CLT 27.2 / Swift 6.4.2 / SDK `26B118`)**:
  - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`: passed in `25.85s` with zero errors and zero Swift warnings (`load 1.69 -> 2.10`).
  - `python3 Scripts/test_section_inventory.py` and `--self-test`: passed (`82 registered ids, 82 used, 0 problems`, `7/7` self-test mutations caught).
  - `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh all`: ran `1,021` tests across `83` suites in `405.264s` (`7m38s` wall-clock) — `1,011` passed, `7` standard opt-in/hardware tests skipped (`autoFrameProbe`, `autoFrameLevelAccuracy`, `repeatedRippleDeleteExportWithAudioCompletes`, `productionPublicationOnExFAT`, `measureRawTimeToFirstImage`, `unifyExFATPublishesNewAndRedirectsAuthorizedReplacement`, `referenceFixturesMatchViewerAndExport`), and `3` pre-existing `Unify` AAC soundtrack determinism tests failed (`18` issues: `unifyMixedNativeRatesProduceExactPCMAndPlans`, `unifySoundtrackAnalysisIsRepeatable`, `unifySoundtrackLoopsOnItsAudiblePeriodWhenPictureOutlastsSound`, ~1e-9 / 1e-11 float differences on AAC decode). Re-running those 3 tests against unmodified `v0.7.0` (`fc905768b03bdd71d8f8b50bc99f66d78fb064ef`) reproduced the exact same `3` failures / `18` issues (`19.829s`), flagged here for the `Unify` owner with zero `Unify` edits made.
  - `LUTTY_NATIVE_DEBUG=1 python3 Scripts/test_cli.py --suite full --cli "$CLI_BIN"` (headless, without `--with-ui`): passed `145` scenarios, `0` pending, `0` failed in `3m15.52s` (`load 1.38 -> 1.73`), including `contract`, `generation_contract`, and `media_places`. Across parallel 2-slot 4-job worktree builds, 1-minute load stayed between `0.96` and `2.88` with no throttling needed.
- **Remaining manual place-name checks**:
  1. Enable **Settings › Editing › Place Names › Look up place names** on a folder with located clips (including offshore/ocean + town pairs and multi-clip clusters); verify paced 2 km cluster requests populate Day/Event subtitles, `Group: Place`, tile tooltips, Info `Place` row, and Media search live.
  2. Quit and relaunch `Lutty.app`, reopen the same folder offline, and verify saved names restore immediately from `LibrarySnapshot.placeNames` with zero network calls.
  3. Reopen with lookup enabled and network off to verify coordinate fallback (`32.66° N, 117.33° W`), then reconnect and reopen to confirm retry succeeds.
  4. Verify **Clear Saved Place Names**, narrow (`340–378 pt`) Day/Event two-line headers and `PlaceNameLookupPrompt` cards inside `Search & Filter` and `Info`, and VoiceOver inspection (noting `MediaSectionHeader` tooltip accessibility hint currently reads count/duration after VoiceOver value if future UI polish separates them).
- **Capture ScreenCaptureKit & live sync verification (`mjb.mini`, CLT 27.2 / Swift 6.4.2 / SDK `26B118`)**: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (`2.28s`, 0 errors, 0 Swift warnings), fast tests `RecordScreenCaptureAdapterTests|RecordLiveCaptureSyncFastTests|RecordAVCaptureAdapterTests|RecordSessionTests` (`25` tests in `4` suites passed in `1.622s`), and media tests `RecordLiveCaptureSyncMediaTests|RecordCaptureWriterTests` (`13` tests in `2` suites passed in `1.385s`).
- **Remaining manual Capture checks**:
  1. **Real ScreenCaptureKit targets & exclusion**: Live display capture (verifying Lutty's own windows and process audio are excluded via `excludeCurrentProcess` / `excludesCurrentProcessAudio`), independent window capture (including mid-take window resize with `scalesToFit = true`), and single-application capture on macOS 14+ and macOS 15+.
  2. **Real TCC screen-recording & camera/mic permission flows**: Verify `CGPreflightScreenCaptureAccess()` non-prompting check, `CGRequestScreenCaptureAccess()` first-run prompt, re-prompt behavior across ad hoc signature rebuilds, and denial/revocation mid-take (`SCStreamError` `-3801`, `-3817` user Stop Sharing button, and raw `-3821` system-stopped stream on macOS 15+).
  3. **Real mid-take target closure & device loss**: Closing a captured window or quitting a captured app mid-take (`-3804`/`-3805`/`-3806`/`-3815` -> `.targetClosed`) and unplugging USB camera/microphone while surviving streams continue and finalize cleanly.
  4. **Long-take multi-stream A/V/screen clock drift**: 30-minute real-hardware take recording camera + microphone + screen + embedded system audio simultaneously, verifying `clockDriftSnapshot()` readings and checking playback sync between `camera.mov`, `voice.wav`, and `screen.mov` (including static-screen idle stretches with continuous system audio).
  5. **Abrupt process termination / sleep on real hardware**: `SIGKILL` mid-recording and macOS system sleep during live capture followed by `RecordCaptureWriter.recoverUnfinishedTake(at:)` verification on real fragmented MOV/WAV files, plus upcoming Composite handover and Record UI/CLI work.
- **Per-shot Picture app activation verification (`mjb.mini`, CLT 27.2 / Swift 6.4.2 / SDK `26B118`)**: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (`4.97s`, 0 errors, 0 Swift warnings), `python3 Scripts/test_section_inventory.py --self-test` (`82 registered ids, 82 used, 0 problems`, `7/7` caught), fast tests `ShotGradingTests|EditHistoryTests|TimelineEditsTests|AutomationWorkflowTests` (`36 passed, 3 media-tier skipped, 0 failed` in `0.069s`, including `14/14` `ShotGradingTests` and `11/11` `EditHistoryTests`), and media tests `ShotGradingMediaParityTests|TimelineEditsTests|AutomationWorkflowTests` (`8 passed, 11 fast-tier skipped, 0 failed` in `1.818s`, including `5/5` `ShotGradingMediaParityTests`).
- **Remaining manual Per-shot Picture live GUI checks**:
  1. **Single & Multi preview stepping & playback**: Switch `Clip` / `Shot` scope, step with Previous/Next Shot chevrons across cuts, freeze frames, and removed gaps (unretimed and retimed `0.5×`/`2×` timelines), verifying live slider readouts match pixels and Multi audio stays synced/muted.
  2. **Mid-drag scale latching & coalesced Undo/Automation**: Drag widened (`> ±1` / `> ±4 EV`) and unipolar (`Definition`, `Noise Reduction`, `Sharpness`, `Vignette` `-1...1`) sliders continuously across boundaries; verify single Undo step per drag, discrete step per slider/Shot/All reset, and no vertical stack reflow when adding the first override on a clean shot.
  3. **Narrow (`340 pt`) vs standard (`378 pt`) inspector layout & tooltips**: Inspect `ShotPictureScopeHeader` (`Clip` | `Shot N`, chevrons, single-line status, separated `Reset Shot` / `Reset All (N)`), `autoRow`, and scope-aware tooltips (`PersonalAutoBadge` hidden in Shot scope).
  4. **Timeline pip & selection contrast**: Check the 4 pt override dot (`7 pt` halo, `width >= 12`) on selected segments, freeze segments, speed badges, and narrow segments, plus Increase Contrast / Differentiate Without Color modes.
  5. **VoiceOver & keyboard navigation**: Verify `.isSelected`, `"Style Controls Scope"` container, `"Previous Shot"` / `"Next Shot"` announcements, `Reset All Shots` label precedence, and keyboard navigation (`Tab`/arrows/`Shift+arrow`/`Home`/`End`), plus upcoming CLI activation (`⌥G` scope shortcut decision and `Shot Auto`/styles/transitions).
- **Post-v0.7.0 Match Audio verification**: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (0 errors, 0 Swift warnings); `python3 Scripts/test_section_inventory.py --self-test` (`84 registered ids, 84 used, 0 problems`, 7/7 caught); `Scripts/test.sh fast --filter 'AudioMatch|BatchAudioMatch|AudioTrackSelection|AutomationAudioMatch|AutomationWorkflow'` (`68 passed, 10 skipped, 0 failed` across 7 suites); `Scripts/test.sh media --filter 'AudioMatchEditedPCMTests|AudioMatchProfilerTests'` (`8 passed, 6 skipped, 0 failed` across 2 suites); `Scripts/test_cli.py --suite prototype --match 'contract|audio_editing|audio_match'` (`4 passed, 0 pending, 0 failed`).
- **Post-merge integrated verification on `main`**: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (0 errors, 0 Swift warnings); `python3 Scripts/test_section_inventory.py --self-test` (`84 registered ids, 84 used, 0 problems`, 7/7 caught); full `Scripts/test.sh fast` (`1077` reported tests across `89` suites passed in `85.078s`: `891` case passes, `187` skipped, `0` failed); `Scripts/test.sh media --filter 'Record|ShotGrading|AudioMatch|TimelineEdits|AutomationWorkflow'` (`142` reported tests across `20` suites passed in `18.660s`: `31` case passes, `112` skipped, `0` failed); `Scripts/test_cli.py --suite full` (`147 passed, 0 pending, 0 failed`). Pre-existing `v0.7.0` Unify AAC determinism failures on CLT 27.2 / SDK `26B118` remain tracked separately above (`Sources/LuttyCore/Unify/` untouched).
- **Boundary confirmations**: `~/repo/lutty-resume-v0.7.0/per-shot-app-partial.patch` stayed untouched on disk while clean per-shot app activation landed via isolated worktree; `Sources/LuttyCore/Unify/` and `Unify` tabs/CLI were left untouched; AI Generation / Workflows layout and the wider UI architecture refactor were paused at that point (approved on 5 Dec 2026 afterwards).

## After the v0.3.0 release

Published `main` and tag `v0.3.0` both point to `e428d24fa39149f317099e8e03dbdf7568bbfaa7`. The archived release receipts in `v030-after-0210.Av7Kfv/release-v030.mGUvAZ/` record a passing serial Swift run with 660 tests reported across 42 suites, seven skipped, and 432.961 seconds of test time. The packaged CLI passed 124 scenarios, including the native content captures. The downloaded app passed strict signature verification and the archive passed its checksum. See `refs.txt`, `swift-full.log`, `cli-full.log`, `package.log` and `public-verification.log`. [Public v0.3.0 release](https://github.com/michaelburgess-d/lutty/releases/tag/v0.3.0)

The packaged captures verify rendered content. Earlier instrumented runs verified grouped-title navigation, keyboard exposure changes, layer menus, text resize and the offline quote and cancellation flow with posted events. Preserve the eight-tab right rail and the **Media | AI** and **Batch | Workflows** titles ([plan 55](Plans/55-selection-batch-and-workflows.md) merged Repeat into Workflows). Physical exposure and Unify Frame slider drags, Finder drops and real save/open panel interactions still need hands-on checks. Physical audio output, HDR/EDR display observation, installation on macOS 14 and physical full-volume behavior also need hardware checks. The published Intel slice was inspected on Apple silicon. Running it on Intel was outside that coverage, and the owner has since chosen Apple silicon for future releases.

### v0.3.1 baseline

GitHub `main` and `v0.3.1` were verified at `adb68547874a68be709e7247c5c0050cd2f28c06`. The arm64 package for macOS 14 or later passed 91 focused Swift tests, 18 packaged CLI scenarios, and isolated fresh install and upgrade checks. The downloaded archive matched the verified checksum and ad hoc signature. Live input, VoiceOver and physical audio checks remain open. [v0.3.1 release](https://github.com/michaelburgess-d/lutty/releases/tag/v0.3.1)

The release script now prints a quoted `open` command for the verified app under `dist/releases/`. An isolated script check with a spaced path verified that the signed app and checksum remain available after both successful and failed upload attempts.

### AAC plan-and-encode fixture

Build and test speed remains the first priority. The archived test-performance brief identified three costly AAC fixtures. Re-ranking the published commit's `swift-full.log` gives 53.694 seconds for `releaseEvidenceDeliveriesMeetTargetAndDecodedCeiling`, 46.134 for `aacDeliveriesMeetTheirDecodedTruePeakCeiling` and 40.206 for `aacPlanAndEncodeAgreement`. Together they took 140.034 seconds, or 32.3% of the run. This log measures whole tests. It leaves the cost of individual encoding, decoding and metering phases open.

1. Try 0.8-second tones (24 frames at 30 fps) at the two source calls in [`aacPlanAndEncodeAgreement`](Tests/LuttyCoreTests/ExportPipelineTests.swift#L9). Scope the experiment to that test. Retain the accepted and rejected plans, AAC and HE-AAC configurations, both source sample rates, channel counts, and nonempty byte-identical passthrough. Confirm the shortened outputs decode audible PCM through the expected duration with valid first and last packets. Keep the existing delivery ceiling and independent decoded-audio checks in their current tier.
2. Use one builder and the worktree's default `.build`. Check load before building, use the native debug backend throughout and run `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh media --filter aacPlanAndEncodeAgreement` serially. Separate the first cold build from timing, then take three focused timings of each variant with a five-minute bound per invocation. Record fixture and build times separately. Keep the shorter fixture if coverage holds and the median improves repeatably.
3. Keep production FIR optimization as a separate experiment. Existing HLG/PQ reference and HLG delivery tests already cover encoded transfer and output behavior. The next product priority is explicit HLG input for phone footage, starting with the shared ingest and preview/export paths. Unify work needs coordination with its owning thread.

The 0.8-second fixture passed all three focused runs with the same checks as the three 2.0-second runs, including decoded duration and non-silent audio near both ends. Median fixture time fell from 43.042 to 17.850 seconds, a 58.5% reduction. Initial test-product recompiles took 4.75 and 5.65 seconds. Native debug no-op builds during these samples took 0.19–0.47 seconds. Logs are under `.build/post-release-timings/` in this worktree. Full-suite timings above remain the release baseline.

### Apple-silicon packaging

The package and release scripts now target arm64 for future releases. The installer checks the hardware before touching `/Applications`, and the release benchmark reports the `release-arm64` graph. Bash syntax checks and the existing isolated installer recovery fixture passed, including fresh install, upgrade, checksum refusal, interrupted staging and directory collision. A private package built successfully. The app passed strict signature verification, both executables contain only arm64 and declare macOS 14.0, and the bundled RNNoise asset and notice match their recorded digests. The product-cache probe used mocked build products. Installer checks from a translated shell, on physical Intel and on macOS 14 remain separate.

The private arm64 package installed successfully into a temporary Applications directory both from scratch and over a copy of the v0.3.0 app. The installer used the packaged archive and checksum through a local download substitute. The installed version, exact architecture, signature and staging cleanup passed in both cases. The packaged CLI also passed the new HLG and capture-info scenarios. These checks did not use the system Applications directory or publish a release.

### Explicit HDR input and capture metadata

Explicit **HLG / Rec.2020** and **PQ / Rec.2020** input use the same transfer decision for source decode and HDR highlight restoration. Display continues to follow each frame’s tag. The initial 42 focused Swift tests passed, covering generated HDR vectors, tagged and explicit input, shared frame decode and SDR delivery agreement, capture metadata and the AAC fixture. The follow-up ran 55 filtered Swift tests, including the forced PQ decode, viewer eligibility and shared grouping. A follow-up with a tagged, 10-bit HLG phone clip matched the explicit HLG setting pixel for pixel in both a decoded PNG capture and the first decoded frame of a native SDR H.264 delivery. Native EDR input switching and saturated samples with missing matrix tags still need measurement.

Plan 53 now has a deadline-bound native metadata reader, an on-demand **Info** disclosure for the selected item, and additive `media info` fields. Both the Media inspector and the CLI support capture-date, duration and size ordering, day, event, camera and orientation grouping, and orientation, duration, audio, HDR and location filters. The CLI scenarios verify captured order, undated fallback, combined filters before grouping and unchanged default order. Group headers select filtered items and collapse their tiles. Plan 55 makes this selection available in Batch. Video tiles show available duration and add capture and camera facts to their tooltips. Default-order badge reads use the local cache and start after tile changes settle, in batches of eight without an initial folder-wide read. Reopening a folder revalidates badge metadata. The app built, 38 focused serial Swift tests and five CLI scenarios passed, and the header symbols resolved on the current macOS. Actual keyboard focus, VoiceOver, narrow layout and scroll performance still need hands-on checks. A second build passed 39 focused Swift tests and five CLI checks after adding `--flag too-short` and capture Info flags. An exact one-second clip and a still did not match the filter. Flags leave existing marks as set by the user.

### On-device ML foundation

The first Plan 00 implementation slice inventories and verifies the bundled RNNoise resource and reports the native engines already in use. It shares the runtime resource finder and the existing licence notice.

The debug app and CLI built with the shared resource lookup. The 31-case focused run included model integrity, media grouping, capture metadata, frame-rate policy and RNNoise processing. The CLI command contract, model inventory, metadata info and grouping scenarios passed. A copied CLI with the packaged bundle verified RNNoise, reported Vision as system-managed and refused a same-size change to the compressed weights. A copied CLI without the bundle reported the missing weights.

The model store slice adds the first two downloadable models: SAM 2.1 Small for Smart Masks (93,893,011 bytes) and Depth Anything V2 Small for Depth Effects (49,819,122 bytes). No Lutty release assets exist yet, so each file of Apple's Core ML conversion is pinned to a Hugging Face commit revision with its exact size and SHA-256. Requests are HTTPS only, to `huggingface.co`, and redirects only to `hf.co` hosts. `ModelStore` downloads with Range resume and hashes each file again as it copies it into staging. It compiles each package for this Mac and installs it atomically with a receipt and the Apache-2.0 notice. Per-model and store-wide file locks let the app and CLI share the store. Interrupted staging is swept after an hour. The CLI gained `models fetch` and `models remove`, `models list` reports downloads and disk use, and `models verify` checks installed downloads. **Settings → Models** shows storage, downloads, Verify Installed, Repair, Remove, Download All and Licences & Acknowledgements, also reachable from **Lutty Tools → Model Licences…**. Downloads appear in the Jobs tray as **Model Download**. `InlineModelDownloadPrompt`, `ModelActionButton` and `OnDeviceBadge` are ready for Smart Masks Click and Depth Effects.

After rebasing onto `main` at `57dd13f`, `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` passed and `Scripts/test.sh fast` passed 1,159 tests in 96 suites. The section inventory self-test passed with 99 ids and no problems. The `models_store` and report-only `cli_parity` CLI scenarios passed. The models commands are in the parity inventory. Strict parity fails only on the five `media cull` commands that `main` has not yet added to `Tests/Resources/cli-parity.json`. The 32 `ModelStoreTests` and `ModelManifestTests` cases use stubbed transports and a `URLProtocol` stub; none touch the network. Two live CLI runs fetched Depth Anything V2 Small into a scratch store. Each was interrupted once and resumed from its partial file to the exact pinned total. Core ML compiled the model in 115–134 ms on macOS 26.6 (Apple silicon). `models verify` and `models remove` then passed. SAM 2.1 Small has not been fetched live yet.

Still open for models:
- Hands-on GUI checks. **Settings → Models** layout at 340 and 378 pt, VoiceOver on the badge, progress and buttons, and a real download, cancel and resume from Settings. Also Download All with Cancel All in the Jobs tray, **Open Settings › Models** from a finished job, **Model Licences…** opening the sheet over Settings, and clearing the offline state when the network returns. Also Verify Installed and Repair after damaging a weight file, repeated offline retries adding no Jobs rows, switching tabs during an inline download without the feature action running, and cancelling during **Optimising for this Mac…**.
- Per-task URLSession delegate callbacks were checked only on macOS 26. Run one download on macOS 14.
- Update-available status and trusted descriptors for older installed versions are deferred until the first manifest bump. Until then, an older install would fail verification after a manifest change.
- Not done yet: `ModelRuntime` (stage 2), compute-unit and analysis-cache-limit settings, pause and resume in the Jobs tray, saving resume data at quit, background URLSession, `ShortcutAction.openModels` (`PaletteDestination.modelsSettings` / "Models Settings" is now wired in the Command Palette), and moving the pins to Lutty release assets once published.
- There are no app-side tests for the size and time formatter or the progress throttle, because the package has no app test target.

### Shared analysis cache

Capture-date sorting, grouping and filtering now use a shared on-disk cache in the app and CLI. The first consumer stores small records in SQLite. Records expire by source fingerprint and reader version. A clear from Lutty Tools or `analysis clear` takes effect across processes and prevents reads already in flight from restoring cleared entries. The cache requires a private directory. `analysis status` reports counts and storage use.

The debug app and CLI built, and 32 focused serial Swift tests passed across cache integrity, capture metadata and grouping. Four CLI scenarios passed, including two processes sharing the database, clearing one feature and running with the cache disabled. A 120-file generated folder (60 PNGs and 60 MOVs) produced identical catalog output in three paired runs. Median elapsed CLI time was 47 ms with the cache disabled, 157 ms for the first scan writing the cache and 33 ms for a repeat scan. Logs and the timing script are under `.build/post-release-timings/`. The 59-file native camera reference folder also returned identical order and day groups across three paired runs. Its medians were 92.9 ms disabled, 213.9 ms first scan and 24.1 ms repeat scan. A limit check with 5,000 generated 64 × 36 PNGs returned identical order in all three scans and stayed below the catalog deadline. Elapsed times were 0.350 s disabled, 2.955 s on the first cached scan and 0.627 s on repeat. This small-file case shows that cache overhead can exceed the avoided ImageIO work. Network and removable volumes still need measurement. A cold folder can reach the 20-second catalog deadline. Complete records written before that deadline can be reused by the next scan. The batched implementation commits up to 32 complete records at once, can commit a partial batch while reads are still running, and reuses the prepared statements in repeat scans. Three paired runs returned identical outputs and cache row counts. First-scan medians fell from 141.3 to 62.9 ms for 120 mixed files and from 2.570 to 1.402 s for 5,000 tiny PNGs. Repeat medians fell from 30.3 to 25.8 ms and from 0.640 to 0.477 s. The revised 5,000-PNG scan with the cache disabled took 0.357 s. The app and CLI built, 37 focused Swift tests passed, and four CLI cases passed including concurrent readers. Paired measurements are in `.build/post-release-timings/cache-batch-paired.log`. The follow-up captures the clear generation before fingerprinting and cancels cache writers at the catalog deadline. The combined 44-test run covered both boundaries and the concurrent CLI case passed again. The final paired timings again showed faster first and repeat scans at both sizes. Cache-off remained faster for tiny PNGs. The revised CLI reopened all 59 cached camera records from the baseline with identical day groups and no row or byte count changes. Logs are `.build/post-release-timings/cache-batch-fenced-paired.log` and `.build/post-release-timings/cache-batch-cross-version.log`.

Large payloads, shared leases, model-version invalidation and storage controls remain in Plan 00. Test the **Empty Analysis Cache** menu on a running app during the next hands-on pass.

### Moments and primary audio evidence

Plan 54's first audio probe inventoried 59 source clips totalling 114.22 minutes. Fifty-five have separate 2-channel and 4-channel audio tracks. In one of those clips the 4-channel track comes first and FFprobe reports it as the default. The probe chose one mono or stereo source track and read 9,443 SoundAnalysis windows across nine clips totalling 78.81 minutes. The installed classifier reports 303 labels, including speech, laughter, wind and engine sound.

Four shorter copies matched audio from longer recordings at offsets of 0.0, 8.7, 28.7 and 651.3 seconds. Correlations were 0.945–1.000. At least half of a proposed five-second window overlapped a matching trim in three of four cases for absolute loudness, four of four for loudness relative to the nearby median, and three of four for the initial classifier blend. Relative loudness ranked the long trim's first match tenth. The classifier blend produced fewer candidates, with a median 1.68 per minute across the nine clips, and missed that long trim. This experiment leaves visual signals and listener-labelled false positives open. Keep detector thresholds out of the product until those checks are available. `Scripts/moments_probe.py` reproduced the first run, including all four overlaps and classifier-window counts. It anonymizes clip IDs by default. The generated report and private baseline logs are under `.build/post-release-timings/moments-probe/`.

The ShazamKit custom-catalogue probe located the same four trimmed copies. Its offsets differed from the 100 ms audio-envelope estimates by at most 17.6 ms. Three frames per pair, decoded at the estimated positions and reduced to 64 × 36, had mean RGB8 differences from 1.45 to 6.71 across the four pairs. This adds image evidence for those candidates. Lutty’s native metadata independently found five same-second groups with known matching camera make and model in the 59-clip folder. Four pairs differ in duration and correspond to the tested trims. The remaining pair has equal duration and differs in file bytes. Three sampled decoded frames matched exactly after reduction to 64 × 36, and the primary audio signatures aligned within 0.1 ms. `media versions` now reports those five metadata-based candidate stacks, and a generated fixture verifies how a group with a duplicate and a trim picks its keeper. Both invocations left the workspace unchanged and created neither a lock nor a cache. The app and CLI built, and the combined cache and versions run passed 44 focused Swift tests and seven CLI checks. App stacks, automated trim-range confirmation and marking remain in Plan 53. `Scripts/probe_shazam.swift` accepts single-track audio for the reference and excerpt. Its macOS 14 deployment target compiled, and the four local matches were run on macOS 26.6.2. Actual execution on macOS 14/15 and behaviour on noisy or unrelated clips remain open.

For Plan 22, a generated movie with a four-channel track before a stereo track produced two separate stereo tracks in a native MOV export. The export check confirms track separation under the current delivery defaults. It leaves audible duplication, iPhone spatial export and the Unify primary-track change open with the Unify owner.

### Spotlight and copied edits

On macOS 26.6.2, the Plan 94 Spotlight probe found dates, durations, sizes, codecs and pixel dimensions for every video in the 59-file reference folder. It found coordinates for 53 videos and no camera make or model. The indexed capture dates matched native reads on all 59 clips and produced the same order. An in-process Core Services pass took 58.0, 21.7 and 21.8 ms. `Scripts/probe_spotlight.py` reports field coverage without including private values. Actual fallback on unindexed or removable media, macOS 14/15 runtime checks, and the app's provisional ordering remain open.

The remaining four Plan 94 probes now exist, run on macOS 26.6.2 with the 27.2 SDK. Each compiles a small Swift helper into `.build/probes/`, prints what is available on this Mac, and anonymises file names. No real iPhone Portrait photos, Cinematic clips or spatial-audio clips are on this Mac, so three of the probes were checked on the bundled samples, plus throwaway synthetic files for the positive paths.
- `Scripts/probe_text.py` read five frames of a 20.5-second, 1560 × 972 screen recording. Accurate mode took 378 ms a frame on average (283–298 ms warm) and found 36–69 lines a frame. Fast mode took 58 ms a frame (48–51 ms warm), with lower confidence on small interface text. `RecognizeDocumentsRequest` took 318–363 ms on one frame and returned a title, paragraphs and a table.
- `Scripts/probe_auxiliary.py` found no depth or mattes in the three bundled photos (144 ms). A synthetic HEIC confirmed that it reports a disparity map and a portrait matte with their sizes.
- `Scripts/probe_cinematic.py` reported the four bundled clips as not Cinematic (32 ms). `CNObjectTracker` is supported on this Mac.
- `Scripts/probe_spatial_audio.py` listed tracks, channel layouts and the default track for the four bundled clips (48 ms). A synthetic MOV with a quad track and a stereo track confirmed that it reports track order, layouts and the default track correctly. The system spatial mix is available on this Mac (macOS 26).
- Still open: runs on real Portrait photos, Cinematic clips (focus events) and spatial-audio clips from the 59-clip reference folder; recordings with slides and name labels; and runs on macOS 14 and 15.

Plan 91 now shares the portable recipe path for Copy Edits, Paste Edits, Paste Special, Same as Previous and the CLI's `edit copy-from`. Clipboard copies omit brush masks, and Crop carries the aspect. Version 3 covers Text and Watermarks and copied Crop or Auto semantics. The app and CLI built, and the CLI verified plain and special groups, mixed-media Audio skips, retained target cuts, and a dry run that wrote neither the workspace nor a lock. The app excludes the copied source from same-process paste targets, keeps Batch actions on the Batch selection, and presents Paste Special in the requesting window. App shortcuts, focus, Paste Special controls, multi-selection undo/redo, cross-window paste and Automation recording still need hands-on checks.

### Implementation order

1. Compare the AAC fixtures, then qualify explicit HLG input. Prepare the already approved Apple-silicon packaging change independently of the Swift build. Treat v0.3.0 and its universal assets as the published baseline.
2. Use the shared timeline, frame-rate and source-geometry contracts for plans 00, 30, 32, 41, 42 and 61. In parallel, start the folder-to-film prerequisites with plan 53's metadata reader and the plan 54 probe. Keep geocoding, automatic moments and Unify integration behind their respective dependencies.
3. Stage the independent editing workflows from plans 91, 93, 90, 92 and 13. Route committed changes through the existing undo, Automation and CLI contracts. Verify each feature against the installed macOS floor and preserve the shipped grouped titles during UI changes.
4. Keep capture and composition work (80–83) and optional models in separately verified slices. Record device, permissions, OS and provenance checks with the relevant slice. Run CLI parity, Settings, UI, help and robustness passes (95–99) once the contracts those passes cover have landed.

The timeline foundation already stores exact source-cut numerators and timescales alongside legacy seconds, and production presets have rational frame rates. Focused tests now verify rejection of malformed stored ratios and preserve valid fractional cadence. Plan 42 starts by sharing the existing 1× mapping across its callers. Store future freezes as optional holds on playable sections to preserve the library schema and the source-start keys used by Automation.

The rational timeline model now stores constant speed and a leading hold with optional keys. A legacy record retains its original keys. Malformed optional rate and hold fields recover independently, and a colliding hold ID is cleared. The model maps from the incoming segment at a join and returns a held sample to the playing segment on inverse lookup. Composition, frame capture, direct export, CLI playback and frame stepping explicitly reject retimed content while picture and audio rendering are being qualified. The app and CLI built, 77 focused serial tests and five CLI scenarios passed, and an independent 13,895-case arithmetic probe matched every representable reference value without rounding.

The 1× timeline map now serves lookup, split, stepping, composition placement and frame capture. A focused 26-test serial run passed, including the trailing-ripple capture boundary, the AAC fixture and metadata filters. The CLI timeline cuts, capture ordering and filtering, and contract scenarios passed.

Three headless AVFoundation probes used a generated one-second clip with 30 frames and a 440 Hz mono tone. The scaled compositions kept 30 video samples with adjusted timestamps at both 2× and 0.5×. A cadence-preserving export therefore needs an explicit output frame grid. Spectral audio kept a dominant 440 Hz, but on 2× the readbacks ended at 0.512–0.543 seconds for the 0.500-second composition. On 0.5× they ended around 1.971–1.972 seconds for the 2.000-second composition. Setting the reader's time range to the composition duration still produced a mismatch in a follow-up. The 1× control delivered exactly 48,000 PCM frames at 48 kHz. Use the edited range to trim or pad audio and verify interior joins and live playback before enabling speed edits. Probe code and logs are in `.build/post-release-timings/retime-probe/`.

A three-section probe then used one-second 330, 550 and 880 Hz source sections, scaling only the middle one. At 1× the tone changes aligned with both predicted joins. With the middle section at 0.5×, spectral playback kept the outgoing tone dominant through the window centred 80 ms after the first join, even though the decoded total was only two PCM frames long. With the middle section at 2×, the second join still showed outgoing tone in windows centred 50 and 60 ms later, and the total was three frames long. These results warrant segment-level audio isolation and sample-grid placement. Trimming the composition's output length alone leaves audible material past a join.

Decoding the middle section in its own composition removed the adjacent tones but exposed a repeatable dropout at 2×. In the 10 ms window centred 0.100 seconds into an otherwise steady 550 Hz tone, spectral output had RMS 0.000136 versus 0.088 in the 1× control. Time-domain output in that window dropped to 0.017. The standalone `AVAudioUnitTimePitch` offline probe retained the 550 Hz tone at both 0.5× and 2× with no internal dropouts in 5 ms windows. It produced up to 15 ms of active tail past the requested length. That makes the offline unit a candidate for rendering each section to an exact sample range. A follow-up with distinct tones on every channel confirmed mono, stereo, quad and 5.1 decoding at both speeds. The multichannel test needed a direct offline output-node connection. Routing through the engine’s default mixer dropped channels after stereo, even at 1×. Verify real speech, channel-labelled exports, seeking and live preview before selecting the production path.

A pull-based offline follow-up used reusable input buffers and requested at most 512 frames at a time. A generated 90-second PCM mono source produced exactly 8,640,000 frames at 0.5× and 2,160,000 frames at 2× at 48 kHz. Pull timestamps were continuous. Peak resident memory of the standalone process rounded to 17.8 MB for both the one-second source and the 90-second source. This verifies bounded pull behaviour on the current macOS for the test source. A standalone AVAssetReader follow-up streamed 47,760 samples from an interior source range with PCM and AAC input. Both supplied every requested source sample and rendered exactly 95,520 samples at 0.5× and 23,880 at 2×. The middle section’s tone was dominant in every rendered block. A delayed-track test found a 125 ms source lead began audibly about 18 ms early at 0.5× and 9 ms early at 2× when the lead went through the pitch unit. Place those silent spans outside the graph. The off-main burst probe produced bit-identical repeat output at all seven tested rates on the current macOS. In the same probe, 1× onset aligned and 0.25× onset arrived 42–46 ms early. At 2× offsets ranged from about 8 ms early to 8 ms late across bursts. Total frame counts and pitch agree independently of transient timing. Qualify onset timing, consecutive run resets, seek pre-roll, carrier tap timing and 1× source placement before activation. The same qualification covers rate-change crossfades and real speech. Varying overlap across the native range reduced some deviations without removing them. At overlap 32 the 0.25× bursts were still about 35 ms early, while 2× onset was 6–8 ms late. See `.build/post-release-timings/retime-probe/pull-burst-onsets.log`. Wiring the graph into preview and export, then verifying live tap and seek behaviour, remain open. See `.build/post-release-timings/retime-probe/pull-asset-range.log` and `.build/post-release-timings/retime-probe/pull-time-pitch-long.log`.

The guarded audio components now share a sample plan and streamed PCM cursor. The core build and 31 focused serial tests passed. Coverage includes exact track leads, gaps and holds, same-rate split continuity, stereo, quad and 5.1 pitch, run isolation, bounded seek pre-roll, and matching output from the processed export adapter and preview feed from frame zero. A generated PCM fixture also verifies that the native reader stays within the selected interval. The preview feed test exercises the adapter before the playback ring. AudioPipe, the playback carrier and the production render path still need integration.

The guarded retimed audio writer, loudness estimator and AAC calibration now read from the same edited sample grid. The serial 42-test run passed. The generated half-speed fixture sends exactly 92,160 PCM frames at 48 kHz to the AAC writer, with a silent leading hold. Decoded AAC fell within the duration and loudness tolerances. The existing unretimed AAC plan-and-encode check also passed. The guarded native video writer also passed a combined generated fixture. It preserved 13 expected frame indices and timestamps, snapped two cuts around a ripple deletion, wrote an exact 25/16-second movie and decoded silent AAC during the hold with audible windows on both sides. The internal route accepts ordinary native delivery. Target-size delivery and audio truncation remain unqualified. The subsequent 25-test run verified the exact planned 29.99 fps cadence, black output through an internal source edit gap, held picture order, and retimed PCM through the tap client after a seek. The tap muted holds, gaps, underruns and unsupported slices. The assembled native carrier passed an AVAssetReader test with the replacing mix at sequential and nonzero starts. Priming the ring at the requested start resolved the initial silent seek window. Muted headless AVPlayer seeks matched the 13 decoded export frames around the snapped ripple cut and hold. Waveform bins now use the same retimed PCM, and the new CLI case verified that a hold stays flat while playback still reports the public guard. The app and CLI built. Five focused Swift tests and four CLI scenarios passed. Running the feature through the app, sustained A/V playback, physical multichannel output and macOS 14 runtime remain open.

A 44.1 kHz fixture exposed another seek requirement when delivering at 48 kHz. Both reader output types converted the rates and began at the requested frame. They returned 16 fewer frames at the tail of a 23,765-frame interval, which the cursor can fill with silence. Starting the reader on an arbitrary seek frame changed the generated PCM compared with a sequential read. With the decoder start aligned to the original run’s resampler phase and a short pre-roll, the 14,003 shared interior WAV frames matched exactly. The AAC read still differed at a maximum absolute sample value of about 0.000002. Keep source decode phase stable when wiring seeks and qualify other rates and channel layouts. See `.build/post-release-timings/retime-probe/resample-seek-aligned.log`.

A headless player probe matched all fourteen sampled indices around 0.5× and 2× picture joins. On the same source map it matched 63 consecutive positions around a two-second hold. A 120 fps-to-30 fps conform fixture showed all 120 distinct frames in order. An AVAssetReader-driven pre-effects tap on an unscaled carrier with repeated source ranges and a one-second empty edit reported continuous 48 kHz frame ranges. Its frame ranges began exactly at tested starts 0, 60,125 and 168,000 and ended at 240,000. These probe receipts are under `.build/post-release-timings/retime-probe/`. They leave production export rendering and live viewer and audio-device checks open.

An off-grid join probe at 7× and 7/3× matched the exact source frame at all 44 headless preview positions. Selecting the latest scaled AVAssetReader sample at or before the output tick picked source frame 43 instead of 44 at the 7× output frame 32. For retimed export, select against the original sample timestamps using the rational timeline map. Keep the indexed fixture as an export parity case. See `.build/post-release-timings/retime-probe/picture-off-grid-reader.log`.

The retimed picture cursor now walks the exact output grid and selects by original decoded PTS. It reuses the held buffer, emits black for gaps and leading offsets, and keeps two source pictures in memory. In the combined verification, 49 focused serial tests passed. The tests include the 7× regression, a generated native 12-frame clip, viewer playback, runs with fractional PCM cuts, and exact source mapping at the seek pre-roll point. Preview retirement now stops the pitch graph on its renderer’s thread before handing off decoder cancellation. A standalone graph probe reproduced a process-aborting AVFAudio error for an out-of-range sample rate. The pitch component now rejects that rate before creating the graph and checks both pitch buses before connecting. Graph startup was also exercised for 1, 2, 4 and 6 channels across five sample rates on the current macOS. The layout and live playback checks remain open on the supported OS floor.

The generated native picture test now loads a saved cut and snaps it through the same helper as the composition. The resampled PCM seek test covers the phase-aligned decoder start described above. The latest combined run passed 71 focused serial Swift tests.

Constant speed and freeze frames now have Timeline menu controls, the Shift-F shortcut and CLI commands with persistent undo and redo. Automation records rate and hold edits in version 8 while retaining legacy cut-only workflow encoding. The app and CLI built. Seventy-seven focused serial Swift tests passed, including the production writer's exact frame order and duration, matching frame captures and headless AVPlayer seeks, silent holds, the replacing mix after a seek, and a trailing gap on a video-only carrier. Five CLI scenarios passed, including interval holds, export planning, frame stepping, stale journal refusal, and undo across invocations. Verify sustained A/V playback, real speech transients, physical quad and 5.1 output, the Timeline controls and VoiceOver, and macOS 14 runtime separately. Conform, ramps, interpolation, overlay retiming, retimed target-size and MKV delivery remain open.

A targeted activation review found six edge cases. The fixes preserve the edited length of a non-ripple gap, freeze the displayed frame near a cut, remove holds through ordinary Delete, preserve a primary video's uncovered tail as black, and use the output tick for retimed captures and overlays. Version 8 replay rejects a resulting retimed MKV grade and can still clear existing retime fields. The follow-up app and CLI build passed with 66 focused Swift tests and five CLI scenarios. An additional media run verified a three-second picture-only prototype and plan-time refusal of target-size and MKV output. The Shift-F headless test records one undoable hold and preserves the workspace file.

Plan 93 has a shared search index, an app overlay and headless CLI tests for ranking, disabled results, navigation parity, style history and workspace preservation. The app and CLI built. The CLI scenario passed with the bundled portrait fixture. The palette suppresses repeating open, close and run keys, announces selection and refusals, keeps media results stable during Command-Return, and shares a background index across searches. Preset exports use the same budget and tutorial checks as the Export panel. The review was static. Verify focus restoration, hold and repeat behavior, input methods, VoiceOver, nested panels and large flat and recursive folders in a running app. The first Stage 2 slice provides 26 control and Settings destinations. The app target built, nine focused Swift tests passed, and the headless palette and contract scenarios passed. Check scrolling to lazy controls, VoiceOver announcements and the highlight in the running app. Other sliders and options still need anchors.

Plan 54 has a committed source-time moment model with exact storage, stable IDs, default ranges, and projections that preserve gaps and ripple-cut fragments. The CLI persists manual moments with each clip and supports list, add, set and remove. The three-word command dispatcher preserves existing aliases. The CLI contract, palette and manual-moments scenarios passed, including range adjustment, dismissal, removal and a source point that survives a timeline split. App and CLI snapshots store moments beside the grade records. The CLI preserves and upgrades workspaces with earlier embedded moment records, and keeps moments on relink. The app stores moment bookmarks independently of grades. The shared edit journal now replays moment-only and compound edits and validates both parts before applying a transaction. The app builds with the journal and storage wiring. All 27 focused Swift tests passed, along with the CLI contract, palette and manual-moments scenarios. The moments lane now sits above the section strip. Add, resize, dismiss and remove flow through shared undo and Automation. Version 4 replay preserves source-time points, reports skipped operations, and checks all selected assets before committing edits. The app and CLI built, 60 focused Swift tests passed, and seven targeted CLI scenarios passed, including replay on older workflows, atomic failure and temporary export. A separate CLI check confirmed the selector stays anchored and moments-only replay leaves the Unify plan unchanged. The replay review added source-revision checks before Apply, strict version 4 step decoding, temporary preview reporting, and separate grade and moment step counts for reel recipes. Focused tests cover a late failing target, an unchanged Unify plan, and headless Add Moment, undo, redo and dismissal. Live input and VoiceOver checks, automatic detection, Media sorting and Keep Only Moments remain open.

Plan 95's first Picture commands expose the existing Style Controls as `picture show`, `picture set` and `picture reset`. The CLI round-tripped all 14 values, previewed a change across two items without writing a workspace or lock, refused an unknown field, and retained crop and Auto when resetting. The CLI build and the Picture, Retouch and two contract scenarios passed. Text list, add, set and remove also passed direct tests for preset payloads, playhead-based title timing, persistence, clearing a time bound, read-only listing and exported pixels. The style-layer CLI now lists, adds, changes, moves and removes layers, with stored brush strokes. Its direct commands and the equivalent recipes produced identical decoded pixels. The regional layer, Picture, Text, contract and public retime-guard scenarios also passed. A durable CLI history now covers the direct Picture control, Retouch, Text, style-layer and Audio commands. It groups multi-file edits, supports scoped undo and undo through a sequence, and checks all affected fields before writing. Seven scenarios passed, including a multi-file undo across invocations, unrelated Text preservation, a stale-edit refusal and redo invalidation on a new edit. The follow-up also verified Audio gain undo and redo, plus redo and undo after a RAW file is relinked. History for other mutations, image-file masks and the wider parity inventory remain open.

Manual moments project through speed changes using snapped sections in the app and CLI. Holds split a visible highlight into two fragments. Add and adjust require continuous playing footage. The CLI journal now records moment changes independently of grade fields and retains the entries on relink. The app and CLI built, 29 focused Swift tests passed, and four CLI scenarios passed, covering retimed fragments, saved source time, range replay, external workspace preservation during headless key handling, and moment undo and redo.

### Shot Detection

The native hard-cut detector returns exact source timestamps. The app and CLI built, 36 focused Swift tests passed, and nine CLI scenarios passed including a read-only detect, cache parity, and one undoable split across a retimed clip. A headless Shift-B test also detects and accepts two cuts in one undoable timeline edit without changing the workspace file.

On three bundled Rec.709 and S-Log3 clips of 8–11 seconds, median uncached scans took 0.47–0.53 s and warm lookups took 15–16 ms. A 60-second 1080p montage of real sample footage and held frames returned only the two known cuts at 20 s and 40 s across all runs. Median uncached time was 4.79 s, cold cache population took 5.32 s, and median warm time was 17 ms. Peak process RSS was 40.2 MB. The uncached run exceeded the plan's 0.8 s target. On the same clip, AVFoundation read 1,800 unscaled 8-bit YUV frames in 0.67 s. Reader-side scaling to 64×36 took 2.56 s, and unscaled decode plus vImage proxy scaling took 2.33 s. These probe times exclude cut scoring. The detector still uses its original neutral proxy path. Qualification remains open for labelled real VFR and HDR footage, low light, whip-pans and 4K, plus macOS 14. [Benchmark script](Scripts/benchmark_shots.py)

The Timeline now displays session-only suggestions on the edited clock, offers single or grouped acceptance, and shows cancellable scans in Jobs after 500 ms. The app and CLI built, 34 focused Swift tests passed, and five CLI scenarios passed, including exact detection and grouped splits on a generated VFR fixture and single-step undo of headless acceptance. The tests cover Shift-B profile migration. Check real pointer hits, Return and Delete on focused ticks, menu navigation, selection changes, Jobs cancellation and VoiceOver in the running app. Per-shot grades, dissolve and Vision scoring, sensitivity controls and optional model downloads remain open.

### Spot Removal

Plan 13 now has a shared circular Heal and Clone renderer, deterministic donor search, and saved spots in the app library and CLI workspace. Retouch edits invalidate Auto so it measures the cleaned source. The CLI supports list, add, set, remove and clear. History and version 7 Automation record the spot change, and portable recipes preserve the target’s spots. The app and CLI built. All 63 focused Swift tests passed, including scoped shortcuts and preservation of existing bindings. The CLI verified exact clone pixels against the donor, unchanged pixels outside the spot, exported pixel agreement, read-only listing, refusal without a workspace write, and Automation preview and apply. A two-item replay with an unusable donor failed atomically. A generated 24-megapixel still with twenty circular heals took 0.29–0.82 s for a 2400 px headless preview and 1.16–1.52 s for a full-size PNG across three runs per output. Peak process RSS stayed at or below 252 MiB. Compare live viewer latency, zoomed RAW development and varied texture on a running app. Picture now has circular spot placement, donor dragging, Next Source, deletion and registered shortcuts. The targeted input review prompted fixes for activation clicks, rapid placement, selection settings and hit-testing outside the crop. Check pointer placement after crop, turn, straighten and perspective, zoom and pan, keyboard repeat and edit focus, VoiceOver and save/reopen on a running app. The viewer limits new spots to the delivered crop and searches the preview image. RAW lens correction can move the underlying source pixels. Direct drag-to-move and resize, brush strokes, timed video spots, dust detection and optional copying remain open.

### One-Press Enhance

Plan 90 Stage 1 adds the shared Enhance bar in Media, Styles, Picture and Audio, its `E` shortcut and `edit enhance`. Each run applies the selected Colour, Auto Frame and Loudness steps in one undoable edit. The CLI reports dry-run decisions without writing a workspace or creating its lock. Existing manual framing, gain, tone and white balance take precedence. Clip framing uses Level, and loudness changes only outside the 1 LU deadband. A run preserves a changed crop draft, rechecks the source revision and drops outcomes whose inputs changed during analysis. Compound Automation records the applied fields using the existing workflow format.

The native app target and CLI built. All 41 focused Swift tests passed, including compound Automation replay. The Enhance, contract and palette CLI scenarios passed. The generated tilted still and quiet clip passed through the live analysers. Headless keyboard coverage includes one Enhance history entry and its undo and redo. Real keyboard focus, chip clicks, VoiceOver and loudness on physical playback still need app checks. Colour’s explicit Off is saved. Frame and Audio opt-outs now persist outside the grade. Longer clips can delay the commit while loudness is measured. Automatic denoise still needs its noise-floor analyzer.

Enhance Batch runs the enabled steps on folder members in Batch order, including members hidden by a filter. It uses the Batch export target for Automatic loudness. One edit covers the changed files. A change to the membership cancels the run, and a replaced source prevents the whole commit. The app and CLI built. A focused serial run passed 28 Swift tests, including the multi-asset journal checks. The headless CLI selection check also passed with a hidden member, a preserved Off and an untouched unselected item. The AppKit Batch button, cancellation during analysis and physical undo still need hands-on checks.

Enhance on Open uses a per-folder preference and tries each eligible step once per source revision. The CLI verifies saved opt-outs, relink, repeat attempts and a dry run without a workspace write. Version 6 workflows analyze each target and keep older frozen-field recordings readable. Physical input and Jobs pause, cancellation and reload checks remain open.

### Personal Auto

The renderer uses each grade's stored offset. Generated display and log frames matched equivalent manual slider changes byte for byte. Source Auto can copy the matching profile and media-kind preference, and settings support changes to strength, removal and JSON transfer. Workflow version 5 and recipe version 4 carry the offset without changing how legacy files replay. Camera-specific CLI registration (`--camera-make` / `--camera-model`), strict `(make, model)` isolation, `--strength 0` muting without fallback leakage, and metadata-backed `grade auto`, lock-free `auto bias save-from`, and scoped `auto bias update` dispatch are now landed on `main`. On `mjb.mini` (CLT 27.2 / Swift 6.4.2 / SDK `26B118`), `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (`32.75s`) and `Scripts/build.sh cli` (`0.54s`) built with zero errors and zero Swift warnings, focused `AutoBiasTests|AutoBiasStoreTests|AutoBiasPersistenceTests` passed `17` tests in `3` suites (`0.098s`), and `Scripts/test_cli.py --suite prototype` passed `24` scenarios (`0` pending, `0` failed, `38s`), including `contract`, `generation_contract`, `personal_auto_preferences`, and `personal_auto_camera_tags`. Live Styles and Settings interactions and Plan 92 Stage 2 suggestions remain open.

### One selection, Batch and Workflows (plan 55)

Merge `a0ee853` integrates `feature/multi-asset-overhaul` on the development branch and implements [plan 55](Plans/55-selection-batch-and-workflows.md):
- one app-wide selection;
- one library filter;
- Batch's Selection / Apply / Export inspector, where Apply commits edits and Export renders committed edits;
- Make Reel from Selection;
- one Workflows page under **Batch | Workflows**;
- a Lutty Tools record and pause command.

The overhaul also adds Batch, Workflows and Unify Help tutorials. The integration build passed and the full headless CLI run passed 141 scenarios. After the preview activation and guard checks were finalized, the app and CLI built again, 46 focused Swift tests passed, and nine focused CLI scenarios passed. Hands-on checks remain for the tray check badges, the Filtered chip, Batch’s Apply and Export, tutorial navigation, the Workflows layout, and the Lutty Tools record command.

The pre-merge LUT test expected an obsolete phrase. The test now checks that the warning identifies the transform and advises choosing the camera log profile and Input Style. The updated retime test checks that legacy composition and direct export still refuse retime and that native frame capture refuses retimed MKV. The native export parity suite covers supported capture.

The merged shortcut registry checks shared-selection bindings on every tab. If an older profile used the same explicit chord on two previously separate pages, the page-specific binding takes precedence. Saved CLI workspaces on the old `workflows` page open the merged Workflows page.

Open follow-ups:
- **Unify reel shortcuts.** Clear Selection and Select Shown clear or fill the Unify reel on Unify (`WorkspaceShortcuts.swift`). Give them reel-specific titles, or make them act on the selection there. This needs the Unify thread.
- **Recipe Apply busy state.** A recipe with Auto Frame applied from Batch has no progress, cancel or busy state. The old export-time pre-pass had them.
- **Batch run report.** Under Apply → Workflow it can show results from a run started on the Workflows page with another workflow.
- **Apply count for Copied Edits.** "Apply to N" counts the copy source, which paste skips.
- **Stale workflow choice.** `batchWorkflowID` is kept when the chosen workflow is later saved with only Unify steps.
- **"Selected Media" titles.** Some shortcut titles and reasons still say this when they mean the current file, such as "Open Selected Media in Picture".
- **Workflow cancel.** A running workflow can be cancelled only from Jobs.
- **Unify browser.** Its own filters remain. Proposed for the Unify thread: use the shared library filter and selection badges.
- **Saved recipes in the CLI.** The CLI cannot apply the app's saved recipes by name, because they live in UserDefaults.
- **Leftover state.** `Workspace.exportPreparation` is no longer set but is still read by Export and Folder Enhance.
- **Tab art.** `TabAutomation.svg` is unused.
- **Graded Batch tiles.** Decide whether Batch tiles should show each file's committed look.

### Help tutorials for Batch, Workflows and Unify

Three guided tutorials, **Edit Many at Once**, **Record a Workflow** and **Make a Reel**, are on `feature/multi-asset-overhaul`. Their steps were checked by reading the code. The build, the Tutorial and LibrarySelection tests, and the CLI `preview_and_tutorial` scenario pass.

Hands-on checks remain:
- The tray highlight on the select steps.
- The inspector scrolling to Record, Save, Apply, Preset and the Memories tile.
- The pause badge, clickable through the spotlight on Styles.
- Cancelling by X or Esc while recording.
- The Unify draft render, save panel and completion card.

Open follow-ups:
- **Reel not cleared.** Make a Reel adds its samples to whatever reel exists and exports it whole. Ask before starting, or highlight only missing samples. This needs the Unify thread.
- **Unsaved draft.** If an unsaved Workflows draft with steps is open, the tutorial records into it and saves it. Confirm at start, or keep a separate tutorial draft.
- **Pausing early.** If recording is paused early from Lutty Tools, or stops on an error, the Warm step still advances but records nothing, and Save stays disabled. Count the style step only while recording on the sample, and have the callout say "Start recording again" when not.
- **Untitled drafts.** Each Workflows re-run saves another "Untitled Workflow". Name the draft "Tutorial Workflow" and reuse it.
- **Dimmed Batch grid.** During the select step the grid is dimmed because the target is the tray. Mark the grid as the target on Batch.
- **Enhance steps unticked.** If every Enhance step is unticked, Apply is disabled with a reason the callout doesn't repeat.

### One preview area and a custom layout (plan 56)

[Plan 56](Plans/56-one-preview-area-and-custom-layout.md) is implemented on `feature/lutty-more`:

- Settings is an inspector tab with Shortcuts, UI, Editing and AI sections and saved collapsible subsections.
- Developer mode labels each major component with its type name.
- The selector is `MediaSelector`, with Hidden, Strip, Rows and Grid sizes and the library filter on it. Batch's separate grid and toolbar are gone, and Unify uses the shared filter.
- The inspector and lanes can be hidden (⌥⌘I, ⌥⌘L). The selector shortcuts are ⇧⌘M (cycle sizes) and ⌃⌘M (hide or show).
- The preview's Controls and Info overlays sit at one of nine anchors and can be hidden. (Since 2026-12-04 they move from a right-click menu; the grip and Lock are gone.)
- The Multi preview shows graded cells driven by the tray's transport.

A read-only review found ten issues, and nine were fixed. The tenth, a repeated missing-style warning, cannot happen, because `StyleFileRevisions` reports each disappearance once.

**Verified.**
- The debug app, CLI and core build.
- The fast tier ran 858 tests, and only `LUTModelTests.gradeWarnsAboutDoubledAndMismatchedLogTransforms` failed. That test expects the warning text "input is display", which `Grade.lutWarnings` never produces. Neither file changed on this branch, so the failure predates this work.
- New suites: `LayoutPreferencesTests`, `MultiPreviewCellTests` (a paused cell matches `ProductionExport.render` within 2/255), and new shortcut tests.
- `Scripts/test_cli.py --suite full` passed 138 scenarios, including `custom_layout`.

**Needs hands-on checks.** Agents could not launch the app, so none of the following has been tried in the GUI:

- **Selector.** Sizes from the menu, ⇧⌘M, ⌃⌘M and the View menu. Dragging the Grid edge, including the 120 pt preview floor and persistence after relaunch. ⌘F in Strip, Grid, Hidden, on Unify, and on Media and Styles with the inspector hidden.
- **Tiles and tutorials.** Grid tile badges, context menu, and Command- and Shift-click. Tutorial sample highlights and the tray spotlight in Strip and Grid, including Unify's reel-add step.
- **Inspector and lanes.** The inspector toggle on every tab, including AI Generation, Workflows and Help. Tutorials that bring back a hidden inspector, lanes or selector.
- **Overlays.** Right-click Move To, Hide and Reset Position, after a window resize as well. Right-clicking a button inside the Controls overlay shows the same menu. Clicks beside the overlays still reaching the canvas (play and pause, text editing, crop handles).
- **Multi preview.**
  - Performance and drift with 4 and with 9 4K clips.
  - Joining a page or Multi during playback; play pressed during a seek; reverse play and 3×.
  - Audio: solo, Option-click mix, and audio edits heard in cells (EQ, Denoise, Normalize Loudness).
  - Live edits appearing in the current cell, Play Page, Page Up and Page Down.
  - Switching back to Single.
  - `ui screenshot` with Multi on and with a non-default saved layout. Captures should show the default layout and leave preferences unchanged.
- **Settings.** Every section at the 340–378 pt inspector width, shortcut recording and conflicts in the one-column list, and Settings › UI › Layout including Reset Layout.

**Known gaps.**
- Multi cells show HDR as SDR. While playing, a cell grades a reduced copy of its source; paused frames are exact. MKV cells remux each file.
- The preview's right-click menu has no "Show Overlays" item, because the Viewer's `menu(for:)` already handles right-click for text. Hidden overlays come back from the View menu and Settings.
- An inspector width the user can drag is not implemented (see the plan's Open questions).
- Media's inspector catalogue still duplicates the selector grid. Removing it waits for the grid to group by day, event and camera.
- For the Unify thread: Unify's browser lost its own search and kind fields. `unify.browserQuery` and `browserKind` remain in `UnifyWorkspace` but nothing uses them. The reel browser now follows the shared filter, including mark and metadata filters, and the library's sort order. The storyboard preview could become a Single or Multi preview of the reel's sources.

### Inspector, preview controls and hide/show pass (2026-12-04)

Owner decisions on 2026-12-04, in two rounds:
- **Inspector header.** Every tab uses one 60 pt header: the wordmark above the title on the left, and larger tab art on the right. The title is at the same place on every tab.
- **Settings sections.** Settings switches sections with the words "Keys | UI | Edit | AI", in the same style as "Media | AI".
- **Forms.** Labels sit at the leading edge and values in one trailing column.
- **Subtitles.** Every subtitle is a collapsible section with a hairline under it, never above.
- **Surfaces.** Option surfaces are flat and dark: a hairline when unselected, an accent outline when selected.
- **Preview controls.** The controls left the overlay system. Single | Multi, Enhance, Clean Up, Expand Preview (the inspector toggle, moved off the rail) and Full Screen sit as plain icons below the preview, on the right.
- **Lock.** The overlay grip and Lock are gone. The Info overlay moves from its right-click menu.
- **Hide and show.** Fixed Timeline and Media toggles (and Inspector on tabs without preview controls) at the left end of the always-visible status line hide and show those regions. Their eye shows the state. The lanes have no gutter. The selector's left column holds only Strip/Rows/Grid and the filter.
- **Picture placement.** A picture shorter than the preview sits on the canvas's bottom edge, against the transport. Transport-row icons are 15 pt, and Grab Frame is a plain icon like the rest.
- **Enhance.** Its corrections are chosen in Settings › Editing › Enhance. Level & Frame, which crops, is off by default in the app and the CLI.
- **Build output.** The build shows no compiler or linker warnings. The deprecated Core Image kernel language is kept on purpose and silenced with `CI_SILENCE_GL_DEPRECATION` for LuttyCore only. The build wrapper drops only the two linker lines about missing `$(PLATFORM_DIR)/Developer` search paths, which the Command Line Tools cause.

**Verified.**
- The debug core, app and CLI build, and the release build prints no warnings.
- The fast tier passed 908 tests.
- `Scripts/test_cli.py --suite full` passed 142 scenarios, including `custom_layout`, `media_preview_layout` and `one_press_enhance`.

**Follow-up.** The owner's 2026-12-05 feedback on this pass is planned in [plan 57](Plans/57-sections-reset-and-layout-fixes-NEXT.md): sections and Collapse All everywhere, Reset UI, centring the picture when the tray is hidden, a steady and smaller rail, the status line split, and full screen reaching the top.

**Needs hands-on checks** (the GUI was not launched):
- **Header.**
  - Proportions and art strength on every tab, in both themes.
  - "Batch | Workflows" at 340 pt, where the art narrows.
  - The Settings words switching sections.
- **Forms and sections.**
  - Value columns line up in Media, Unify, Export and Settings.
  - Pickers and icon menus open, including keyboard focus and VoiceOver.
  - Run a tutorial through Unify, Batch and Workflows with their sections collapsed first.
  - A palette jump to Audio Gain with Level collapsed.
- **Surfaces.** Selected and disabled states on export preset tiles and segments, with Increase Contrast and Differentiate Without Color.
- **Preview controls.**
  - The clip row at window widths 820, 1120 and wider, with Multi paging. At 820 it may be about 50 pt too tight.
  - The still row on Media above the style carousel, on Batch and Settings, with no media, and in full screen.
  - Enhance: its borderless look, spinner, popover and chips.
  - Expand Preview's state.
- **Hide and show.**
  - The status line's Timeline and Media toggles on a clip, a still and with no media, and Inspector on Unify and Help.
  - The selector's icon column in Strip, Rows and Grid, and the Grid resize handle.
  - The filter popover, Clear from the right-click menu, and Grid's filter icon focusing search.
- **Picture placement.** A letterboxed clip and still sit on the transport or controls row. Check crop handles, the style brush and text overlays line up with the picture, and the Export tab's frame.
- **Info overlay.** Its right-click menu.
- **Enhance steps.** The one-time migration that removes Level & Frame from step choices saved before this change.

### Sections, Reset UI and Help

The implementation covers picture anchoring, the steady rail, the status line and Reset UI, inspector sections, and Help beside the shared preview. The interface change reduces all rail icons, including Help and Export. Confirm that interpretation and sizing in the running app. The owner approved moving AI Generation and Workflows into the inspector on 5 Dec 2026. [Plan 57](Plans/57-sections-reset-and-layout-fixes-NEXT.md)

**Headless verification.** The app and CLI built. The fast tier passed with 914 tests reported, including 169 tier skips. All 143 full CLI scenarios passed. The section inventory matched 81 registered sections and detected all seven planted errors.

**Needs hands-on checks**

- Hide both Timeline and Media on a still and a clip. Check centring with both hidden, bottom alignment with either visible, and Retina alignment of crop, brush, text, retouch and the Export outline.
- Check the rail's first icon at three window heights, the tutorial spotlight at the reduced size, status-line wrapping, and whether native fullscreen backgrounds and dividers reach the top.
- Collapse and expand each tab and Settings scope. Reset UI from the status line, menu and palette. Check that tutorial reveals and palette navigation still bring their controls into view.
- Confirm Help keeps the preview and tray visible. Complete a tutorial with output and the recap-only workflow tutorial after using Collapse All or Reset UI. Check that Feedback opens with the expected content and clears at the start of another tutorial.

### UI foundation review

At `a53e5bd`, source review found that a command palette jump to an inspector control can report success while the inspector is hidden. The target never mounts in that state. The CLI reports the destination without checking visibility. The proposed fix will verify destination and visibility headlessly, then check scroll, focus, highlight and the accessibility announcement on a mounted target. [UI foundation proposal](Plans/ui-foundation-proposal-NEXT.md)

The review also identified repeated picture placement math and separate app and CLI region decisions. Plan 57 uses the placement finding and tracks the hands-on layout checks. The owner approved the broader refactor on 5 Dec 2026.

**Slices A and B (workstream F, 5 Dec 2026).** Command palette control and Settings jumps, Enhance's settings link and its owner links now show a hidden inspector through the existing layout setter before asking for the anchor. Go to tab jumps leave it as it is. Hiding the inspector or entering full-screen preview during a jump cancels it without an announcement. The CLI `ui action palette` shows the inspector the same way and reports it in the existing `inspector` field. `PictureFit` is the one presentation fit: the viewport transform, crop and brush frames, retouch mapping, text overlay, Lanczos viewer path and Export outline all use it. The Lanczos path no longer misplaces a translated extent, and the Export delivery frame is exact on its limiting side. `ProductionExport.fittedRect` stays separate because it rounds render margins to whole pixels.

*Headless verification:* `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (0 errors, 0 Swift warnings); `test_section_inventory.py --self-test` (84 registered, 84 used, 0 problems, 7/7 caught); `Scripts/test.sh fast` (1079 tests in 89 suites: 892 passed, 187 skipped, 0 failed); `test.sh media --filter 'ViewerParityTests|ColourRenderBoundaryTests'` passed; CLI `command_palette`, `custom_layout`, `media_preview_layout`, `preview_and_tutorial`, `transport`, `grade_and_view` and `one_press_enhance` passed. A review pass found no correctness bugs; its test-strength findings were fixed and rechecked with the focused filters.

*Needs hands-on checks (inspector hidden first):*
- Palette jumps to a lazily mounted Style slider, Crop Presets and a Settings section (Keyboard Shortcuts, AI): the inspector appears, and scroll, highlight, focus and the VoiceOver announcement land on the control.
- Enhance's settings link, and each owner link (Colour, Frame, Audio; Frame starts crop).
- A palette jump to a control on the open tab from native full screen: the inspector mounts after the exit animation, within the 2.5 s jump limit.
- Press ⌥⌘I, or enter full-screen preview, while a jump is in flight: no highlight and no announcement follow.
- A jump during an Automation capture leaves the saved layout unchanged.
- Go to Picture leaves the inspector hidden.
- Retina alignment of crop, brush, retouch, text and the Export outline (already listed under Sections, Reset UI and Help).

**Slice G (workstream F, 5 Dec 2026).** The Enhance control and its popover read one `EnhancePresentation` value: availability and its reason, run state and spinner, chips, the per-file notice and the step choices. They invoke the existing Workspace commands through it, so a run is still one scoped, undoable edit that Automation records. `EnhancePreferences` owns the stored step keys, whose strings are unchanged. No appearance or behaviour change is intended. There is no app test target, so the value has no unit test. Headless: build, `EnhanceAutomationTests` and related suites (39 tests in 4 suites), and CLI `one_press_enhance`, `automation_enhance` and `command_palette` passed.

*Needs hands-on checks:* Press Enhance and confirm the popover opens with results when the run ends, and stays closed if the selection changes mid-run. On a slow file, the spinner appears after about 500 ms. The arrow target opens the popover. Chip toggles, owner arrows, Enhance Settings… and Enhance Again all work. Changing the steps in Settings updates "Runs on…" live. Run Enhance, then Undo. Check compact width and VoiceOver labels on both targets.

**Slice D (workstream F, 5 Dec 2026).** Layout preference changes go through shared `LayoutPreferences` operations in Core (`LayoutRegion` visibility, selector size and cycle, grid fraction and the drag and step sizing, arrangement, cells per page, overlays and reset), with table tests. The CLI's `view` commands and UI actions use them, with unchanged responses. In the app, `Workspace.layout` is read-only. Its one writer, `changeLayout`, normalizes each change and writes once, only when the value changed, to the capture's own copy during a capture and otherwise to the saved settings. The status line, menus, shortcuts, Settings, overlays, selector sizing, tutorial start and palette reveals all go through it. Workstream B's media-tray toggle should add a `LayoutRegion` case and use the same operations. The one intended behaviour change is the grid's accessibility increment and decrement: they now start from the displayed height and stop at the same bounds as dragging. Headless: build, section inventory (84/84, 7/7), `Scripts/test.sh fast` (1092 tests in 89 suites: 905 passed, 187 skipped, 0 failed), and CLI `custom_layout`, `media_preview_layout`, `command_palette`, `transport`, `preview_and_tutorial`, `one_press_enhance` and `automation_enhance` passed. A Gemini 4 Neon extra-high review (standing in for Fable until 9 Dec) found one bug: at a clamped display bound, the grid's accessibility increment could lower the stored share (and decrement raise it). Stepping now moves only in the requested direction. Its other findings are also fixed: VoiceOver now speaks the displayed grid share; the Settings layout adapter holds a snapshot and weak references, so Settings redraws during captures; the Enhance control and popover now take an `EnhancePresentation` value from `PreviewControls` instead of observing Workspace; Reset UI calls `resetLayout()`. Still open: `LuttySettings.layout` is publicly writable, which needs a slice F edit to narrow; Enhance's unavailable reason and step choices read the saved steps from two places, with no effect at runtime.

*Needs hands-on checks:* Drag the grid edge and use the keyboard and VoiceOver steps at normal and short window heights, including the top limit; the spoken percentage matches the screen. Status-line Timeline, Media and Inspector toggles, with hidden Media returning as the strip. The View menu's selector size, Cycle, Hide/Show, inspector, lanes, Single/Multi, Show Info, Reset Overlay Positions and Reset Layout. Each Settings › Layout row updates at once, including the grid share slider and its reset. Info overlay Move To, Hide, Reset Position and the accessibility Hide. The search shortcut, a palette jump, a tutorial start and a tutorial completion each show what they need. Reset UI still says "Layout reset". During an Automation capture, layout changes leave the saved layout untouched, and Settings › Layout redraws as they happen. In a short window where the preview's minimum height caps the grid, VoiceOver's percentage matches the screen, and Increment at the cap changes nothing. With the Enhance popover open, a run's spinner and chips update in place, chip toggles work, and a Settings step change updates "Runs on…".

**Slice C (workstream F, 5 Dec 2026).** Column layout resolution is unified in `LuttyCore.PreviewLayout`: `PreviewLayout.Inputs` resolves to bounds-independent `PreviewLayout.Regions` (surface, selector role, transport, controls placement, rail/inspector/lanes/selector/style shelf visibility, moment readiness, picture anchor), and `PreviewLayout` composes `regions` directly to compute measured heights, lane offsets (`lanesTop`, `momentsLaneTop`, `timelineTop`, `audioLaneTop`), `showsTray`, and `columnWidth(in:inspectorWidth:dividerWidth:)`. App (`Workspace`, `WorkspaceMoments`, `WorkspaceView`, `WorkspaceTray`, `WorkspaceStage`, `PreviewOverlays`, `Page`) and CLI (`WorkspaceOperation+View`, `WorkspaceState.multiPreview`) pass their own facts (loaded duration readiness, library presence, column width) instead of rebuilding layout decisions. A Gemini 4 Neon extra-high review found no app or CLI regressions and confirmed all 44 captured `view layout` snapshots were byte-identical; its findings were addressed: `PreviewLayout` stores `regions` directly instead of duplicating 16 fields and adds `showsTray`; `Workspace.pictureAnchor` (called per frame in `Viewer.draw`) and non-ready `columnLayoutInputs` skip `clipMoments`; `WorkspaceView.body` evaluates `columnRegions` once instead of three times; `showsTraySelector` avoids `trayMedia`/`unifyVisibleMedia` allocation and breaks the latent recursion trap; unused `Workspace.previewLayout(in:)` and `Workspace.trayTransport` were removed; remaining call sites use `WorkspaceSurface.resolved(page:)` and `columnRegions`; Core tests add literal coordinate and tiny-column collapse assertions. Note for Slice E / Workstream D coordination: `"record"` stays in `WorkspaceSurface.previewPages` (`controlsPlacement == .standaloneRow`) while `RecordStage` does not mount `PreviewControlsRow`; settle before Slice E moves `PreviewControlsRow` into a single left-column owner. Headless: `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (0 errors, 0 Swift warnings); `python3 Scripts/test_section_inventory.py --self-test` (99/99, 0 problems, 7/7 caught); `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` (1,180 tests in 96 suites: 988 passed, 193 skipped, 0 failed); CLI `media_preview_layout`, `custom_layout`, `command_palette`, `transport`, `preview_and_tutorial`, `grade_and_view`, `automation_moments`, `manual_moments` and `one_press_enhance` passed (9/9); 44/44 `view layout` snapshots byte-identical.

*Needs hands-on checks:* Switch across Media, Styles, Picture, Audio, Text, Export, Record, Unify, Batch, Generation, Workflows, Settings and Help with stills, clips (with and without moments), empty library, and filtered-to-empty library: verify tray and selector stay anchored, still controls sit in one row below the canvas, clip controls share the transport row, moments lane appears only after clip duration loads and disappears when lanes hide, fullscreen hides rail/inspector/selector/style shelf and centres the picture, and very narrow/short windows collapse selector and style shelf cleanly.

**Expert-review viewer & geometry pass (Imaging #12, #16, #5b; Engineering #2 design note — workstream F, 5 Dec 2026).** `PictureFit` now floors raster dimensions (`>= 1`), snaps fitted sizes and combined pan+origin clamps to whole device pixels, derives `transform` (`scaleX`/`scaleY`) from the integer `frame`, guards against intermediate finite overflow, simplifies `deliveryFrame` onto `PictureFit`, and projects device pixels into SwiftUI points via `PictureFit.projected(to:)`. `GradeEngine.viewport` clamps edges, transforms, and crops to `fit.frame` within `fit.viewSize`; `ViewerRenderFrame.placeDownscaled` passes exact integer `fit.scaleX`/`fit.scaleY`/`fit.frame.size` and integer origin; Export Preview scales its 2 pt outline and 12 pt checkerboard by `ViewerRenderFrame.backingScale` and aligns the checkerboard origin to `frame.origin`. In the app, `Workspace.pan` is stored in logical view points (deleting `RetouchSession.backingScale = 2` and async `reportBacking()`), `Viewer.swift` converts points to drawable pixels for `PictureFit`, `ViewerResolution`, `RenderKey`, and `lastPan`, and Crop, Style Brush, Retouch, and Text overlays align to `MTKView`'s pixel-snapped fit via `@Observable ViewerMetrics` (matching `pointSize` + `backingScale` with owner-scoped dismantle cleanup and `@Environment(\.displayScale)` fallback). For Imaging #5 (second half), `ViewerSurface.preparedForComposite` and `compositeOutput` (gated on `extendedDynamicRange && compositeIsHDR`) convert HDR and SDR halves into common extended-linear light before compositing so Workstream B can wire `referenceIsHDR` and `Viewer.configureSurface` cleanly on rebase. Added the incremental `@Observable` `Workspace` migration design note to [UI foundation proposal](Plans/ui-foundation-proposal-NEXT.md#incremental-observable-migration-of-workspace); the `LuttyAppKit`/`LuttyAppTests` `Package.swift` target split is held for the coordinated Wave 3 window. A Gemini 4 Neon extra-high review found 7 issues (non-EDR `compositeIsHDR` guard, `ViewerMetrics` backing-scale match + owner-scoped dismantle cleanup, unpremultiplied SDR clamp verification — confirmed empirically that Core Image's `CIColorClamp` natively unpremultiplies and an extra wrapper double-divides alpha — checkerboard `frame.origin` alignment, fractional-size cropping consistency, extreme-finite overflow guards, and stronger tests); all were addressed and re-verified after rebasing onto `origin/main` (`2d01b95`, Wave 1B `FrameTransformStack` / `TimelineTimeMap` and split fast tests). Headless (`33458a1`): `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (0 errors, 0 Swift warnings); `python3 Scripts/test_section_inventory.py --self-test` (99/99, 0 problems, 7/7 caught); `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'FrameTransformStackTests|ColourRenderBoundaryTests|ViewerParityTests'` (37 tests in 2 suites + 12 top-level: 34 passed, 3 skipped, 0 failed); `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` (Phase 1 parallel: 712 tests in 61 suites — 677 passed, 35 skipped, 0 failed in 48.607 s; Phase 2 serial: 506 tests in 44 suites — 348 passed, 158 skipped, 0 failed in 19.763 s); `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh media --filter 'ColourRenderBoundaryTests|ViewerParityTests'` (32 tests in 1 suite: 2 media tests executed & passed, 30 skipped, 0 failed); serial CLI `grade_and_view`, `media_preview_layout`, `custom_layout`, `export` (2), `crop_geometry_history`, `command_palette`, `transport`, `preview_and_tutorial`, and `one_press_enhance` passed (10/10).

*Needs hands-on checks:* Move a zoomed/panned Lutty window between a 2× Retina display and a 1× external display (verify pan position does not jump 2×, Export Preview outline stays 2 pt wide, transparency checkerboard stays 12 pt aligned to the delivery frame's corner on letterboxed/pillarboxed frames, and Crop/Style Brush/Retouch/Text overlays stay pixel-aligned with zero 0.5–1 px drift). Check odd split widths and zoomed panning to all four edges for zero 1 px dark seams, outline bleed, or black edge gaps. Enter Retouch on a 1× display and verify immediate 1:1 pan/cursor alignment without any initial 2× jump.

**Slice E (workstream F, 5 Dec 2026).** Consolidated the workspace shell's region hosts across `WorkspacePane.swift`, `WorkspaceView.swift`, `WorkspaceStage.swift`, and `WorkspaceTray.swift`: replaced the four scattered layout environment keys (`workspaceTrayInset`, `workspaceShowsInspector`, `workspaceStyleShelfHeight`, `workspacePreviewControlsHeight`) with a single `WorkspaceLayoutContext` (`layout` + single-reservation `trayReserved`), extracted `WorkspaceInspectorHost` (1 pt divider with safe-area bleed, masthead, section-tracker chevron rule, and auto-scrolling disclosure stack) as the single inspector host shared by `LuttyWorkspaceSplit` across stage, storyboard, and full-page adapters, added `WorkspaceColumnHost` as the single left-column owner above the persistent tray (`WorkspaceStage`, `UnifyBrowser`, or `RecordStage`, plus standalone `PreviewControlsRow` and Media `PhotoStyleCarousel` on shared-preview tabs), simplified `WorkspaceStage` to `previewCanvas`, and consolidated the shell's three `SettingsCaptureProbe` sites in `WorkspaceView`. `WorkspaceTray` keeps its single persistent identity outside `switch layout.surface`, and `WorkspaceStage`/`Viewer` keep their identity across all nine shared-preview tabs. A Gemini 4 Neon extra-high review found zero regressions across view identity, `LuttySectionTracker` lifecycle, single tray reservation, capture readiness, and accessibility/devLabel hierarchy; noted follow-ups for Plan 57 Slice E (generalizing `SettingsCaptureProbe` + fixing pre-existing Help `needsFrame` in `WorkspaceCapture.swift`, simplifying unused `LuttyWorkspaceSplit.showsInspector`, and updating three doc comments) and Workstream D coordination (pre-existing `"record"` policy/host mismatch in `WorkspaceSurface.previewPages`). Headless (`d89f80a`): `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` (0 errors, 0 Swift warnings); `python3 Scripts/test_section_inventory.py --self-test` (99/99, 0 problems, 7/7 caught); `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` (Phase 1 parallel: 720 tests in 63 suites — 682 passed, 38 skipped, 0 failed in 38.534 s; Phase 2 serial: 506 tests in 44 suites — 348 passed, 158 skipped, 0 failed in 17.245 s; 1,226 total); serial CLI `media_preview_layout`, `custom_layout`, `command_palette`, `transport`, `preview_and_tutorial`, `grade_and_view`, `one_press_enhance`, `automation_moments`, and `manual_moments` passed (9/9).

*Needs hands-on checks:* Switch across all 13 tabs (including AI Generation, Workflows, Unify, Record, Batch, Settings, and Help) and confirm media selector scroll position, keyboard focus, and video playback survive tab switches; enter and exit both preview full screen and native window full screen (verifying chrome bleed, tray reservation, and inspector toggle/section chevron recovery); hide and restore the inspector on full pages (`AI Generation`, `Workflows`) and shared-preview tabs; check shelf order (canvas → standalone controls row → Media photo style shelf → tray) and narrow-window transport compression.

*Owner question:* Go to Settings with the inspector hidden still shows an empty Settings page, because tab jumps stay tab-only, as the proposal specifies. Should Go to Settings show the inspector?

## v0.3.0 execution record

The release worktree starts at fetched `origin/main` revision `2f27d598`. Use the signed universal app, checksum and installer produced from the verified main commit for v0.3.0.

### Integration after v0.2.10

The feature worktree applied the prepared recipe and input, storyboard and draft, and scratch-recovery changes over `daf3dca2`. The installer changes were already in that base. The worktree then advanced to `1f63978`, the published v2.0.11 navigation correction. Working-tree snapshots, binary hashes and logs are in `v030-after-0210.Av7Kfv/` under the issue-verification archive. [Lutty v2.0.11 release](https://github.com/michaelburgess-d/lutty/releases/tag/v2.0.11)

- The integrated native debug app and CLI built. The targeted Swift runs passed 60 fast and nine media checks, including recipe lock contention, verified draft cleanup, poster seek parity and `loudnessNormalizationMeasuresAfterEQAndHandlesIsolatedPeak` with its original thresholds. The accelerated reader now primes a bounded ring before its first callback.
- The poster benchmark made 1,006 requests with one validation of 1,000 segments, 10,037 boundary probes and 2,010 picture candidates. The 1,000-clip mix produced 391 blocks with 2,781 probes and 1,391 clip candidates. See `fast-final.log` and `media-final.log`.
- Targeted CLI checks passed for recipe input and cancellation, manifest Apple Log, queue recovery and waiting through a scratch retry. On temporary ExFAT and HFS+ volumes with injected ENOSPC and EDQUOT, jobs for two destinations sharing scratch waited together while an independent destination completed. The installer fixture passed offline interrupted-install, provenance, and lease tests. A signed macOS 14 installation and physical full-volume testing remain separate checks.
- On the v2.0.11 base with the pending changes, an injected AAC calibration ENOSPC paused only its HFS+ staging volume. The independent local job completed, and a retry released the pause and completed both AAC jobs. See `combined-aac-scratch-final.log`.
- A two-second synthetic AAC export published successfully and reported a 28.5 LU shortfall in the CLI receipt and the app's completed job, background job and status. Independent decoding measured −42.5 LUFS against a −14 LUFS reference. The native warning assertions passed before the harness lost focus during its quit step.
- Before the navigation fast-forward, all 125 CLI scenarios passed. Four independently decoded AAC deliveries landed within 0.1 LU of target and met their respective true-peak ceilings. See `cli-full-pre-navigation.log` and `decoded-aac-matrix.log`.
- Reversible app instrumentation verified all 14 persistence scenarios across the initial run and focused reruns. The folder-scan cases exposed a Swift access conflict while copying defaults into the library snapshot. The fix passed both scan cases with the newer tray winning and AppKit receiving input during the injected delay. The hooks were removed byte-for-byte and the rebuilt app lacks the driver marker. These runs used posted events and substituted panel results.

On the v2.0.11 code before the requested pane redesign, all 660 serial Swift tests passed in 447.839 s. The instrumented native run confirmed the grouped title clicks, distinct style-library and layer-row menus, text corner resize, the still tray on all pages and disconnected Generation. The offline options fixture showed US$0.20 at four seconds and US$0.40 at eight seconds. Cancelling both quotes left the job ledger empty and reached no credential source. The motion-tray rerun used a longer clip and passed 139 checks, including continuous playback across Styles, Batch and AI Generation and CLI plan parity.

Exposure title and arrow-key adjustments and reset passed. Posted knob drags never started AppKit tracking. On Unify, Cmd-Z restored the previous card without changing picture history. The Edit menu still offered a disabled generic Undo item, and the enabled Frame-mode slider recorded no binding writes from the posted drag. The empty tray checks reached all pages, but the simulated drop did not finish. Physical pointer, Finder drop, device output and final packaged qualification remain open.

The redesigned panes passed 46 native debug checks in `pane-verification.Gydy6b/results/debug-20261204-080449/`. Posted clicks verified Batch's preview and membership selection, Command-click and Shift ranges, the membership badge, Workflows' step browser and opening a saved workflow in Repeat. AI Generation displayed the local still and job strip at both window sizes, and a historical SVG job opened its saved PNG. The offline fixture verified the six-model limit, custom and empty lists, and a US$0.20 quote that was cancelled without submission or credential access. The rebuilt app passed the driver-marker check after hook removal. The same candidate passed 63 targeted Swift tests in `ui-panes-fast-final.log`, including SVG publication. Physical input, generated video playback and the signed package remain unverified for these panes.

| Area | Latest verified result | Outstanding |
| --- | --- | --- |
| Build and packaging | Stable debug no-ops measured under 1.25 s. The universal installer rehearsal passed on Apple silicon. Both binary slices and the packaged RNNoise resource passed inspection. | Final signed package and published download. This host cannot execute the Intel slice. |
| Geometry and colour | The 81-case level sweep completed. Decoded crop, brush and text registration passed. Original Sony RAWs, the photographed ColorChecker and limited-range Sony video passed preview/export comparisons. | Native HDR and SDR viewer scenarios passed 14 and eight checks. Recheck the final package. |
| Audio | The repair measures the delivered channel layout and sample rate. The package built and 14 selected tests passed, including loudness correction, native AAC output and limiter tests. | Live AVPlayer can return silent audio on every callback. Repair preview, surround layout, mono EQ and AAC cancellation, then repeat package qualification. |
| Export and Unify | APFS and ExFAT file-preservation checks passed, including an actual disk-full queue interruption. Repeated CLI runs reproduced plans and decoded frames for three styles. | The quit-confirmation changes passed independent review. Recheck the follow-up for uncertain swaps and finish the native interactions. |
| Editor | Signed captures cover every tab. GPU drawable samples verified the painted mask, undo and relaunch. The real quote sheet opened and cancelled with an offline catalog. | Inspector row menus, slider gestures and the connected Generation notice need native rechecks after integration. |
| Release | The earlier full CLI checkpoint passed 113 scenarios. Independent final code reviews began at `5153047` with a manifest of all 372 tracked files. | Record findings, fixes and rechecks, complete the integrated suites, then publish the verified release. |

The package built from the code at `8588b15` passed strict signing. Thirteen end-to-end CLI checks confirmed Apple Log first use, an explicit Display override, folder defaults and same-path replacement. On a mounted loopback SMB2 share, Unify exported its movie and the second attempt preserved it. The ordinary queue rendered two decodable movies under distinct names and preserved the first checksum. The 66-test camera, interruption, publication and editor selection passed in 1.665 s. See `camera-first-use.log`, `packaged-smb-wusrgzdw/result.json` and `camera-smb-final-tests.log`.

All 15 signed-package content captures succeeded, covering all 13 tabs, two Generation modes and a still. Inspection shows a decoded Batch frame, visible text selection handles, loaded style thumbnails and the Generation action row above the tray. The earlier 1280×820 Generation capture clipped the third mode row. In the `9b4604c` signed package all three rows, the selected SVG mode and Review Cost are visible together; Styles opens with Style Layers above its library. Each capture used a separate window and a disconnected catalog. Fixture-catalog references and same-window gestures need separate evidence. See `state-editor-capture-7t_9c_b9/`. See `rendered-editor-captures-5nyp3qvh/`.

The built CLI at `7260074` measured a 3.8 s soundtrack loop in a 5 s movie with two native-rate audio tracks. Two fresh processes produced identical plans. Across two loop boundaries, 18 planned beats followed the decoded clicks in a 9.708 s MP4 with 1.26 ms maximum variation around the measured 11.88 ms analysis offset. All 15 focused Swift cases passed in 41.535 s, including per-track ripple boundaries, staggered sample rates, first-block failures and cancellation. The existing CLI Beat Sync scenario also passed. See `cli-loop-edges-zxlhj29r/summary.json`, `soundtrack-integrated-tests.log` and `soundtrack-cli-regression.log`.

Independent review closed soundtrack loop drift after decoding all 20 clicks. A second fixture with every audio track starting at 0.400 s retained its leading silence and reproduced the same onset at frame 19,202 of each of three 48 kHz passes. See `finding-3-independent-recheck-1559922.md` and `all-tracks-late-x5xxvb4c/result.json`.

At `f650cb6` Lutty collects recovery locations throughout the quit confirmation and checks the identity of a displaced file before reporting its location. All 37 focused cases passed. A separate timing test retained failures from before and after confirmation through history trimming. See `quit-recovery-final-tests.log` and `quit-timing-coverage/result.txt`.

A fresh independent review closed the quit-confirmation timing, displaced-file reporting and late-name collision findings at `f650cb6`. The follow-up patch removes the second swap if staging contains an unverified item. It preserves that item, the published movie and any occupied sibling, and reports recovery. The integrated package built and 55 selected tests passed in 1.400 s. The new regression reproduced a false success on the baseline. See `final-quit-recovery-recheck.md`, `unify-ambiguous-swap-recovery/` and `ambiguous-swap-final-tests.log`.

The packaged CLI exercised Balanced, Subtle and Levels on neutral, underexposed, warm and backlit scenes. On the dark fixture they selected +1.85, +0.95 and +2.00 EV respectively. Applying a single automatic control preserved the other stored settings. See `packaged-style-auto-x1nbcs2l/summary.json`.

At `570d5e9` the package built and all 35 selected colour, optical, viewer and Auto Frame tests passed in 8.657 s. The near-blue ramp's largest measured adjacent step fell from 0.044 to 0.006. Applying the source-relative optical radius reduced the 1200-pixel preview/export fringe discrepancy from 0.37 to 0.03. Unify stills receive full-size grading; current style cards omit the optical correction. The real clip CLI returned the face-protection reason on a dry run. See `visual-scale-final-tests.log`, `visual-gamut-fringe-autoframe/REPORT.md` and `decline-reason-sfAlYy/result.json`.

The five-reference camera check passed again after the optical change, including the photographed chart (mean difference 0.001351) and limited-range Sony original (maximum difference 0). The 11 selected tests passed in 24.291 s; the workspace access guard reports zero external uses across all 127 checked members. Importing an 8.24 MB, 65-point cube took 32 ms while populating the cache and 17–18 ms in fresh processes reading that cache. See `visual-final-raw-references.log`, `visual-final-access-guard.log` and `lut-import-benchmark-9SX0S4/result.json`.

The two native v3 smoke runs used a distinct hit rectangle for each media tile and verified state changes from posted clicks. In the connected offline Generation fixture, the real quote sheet opened and cancelled, the job ledger stayed empty, and all three rows fit with a clip selected. A separate run with a simulated service error displayed two banners and pushed SVG below the visible area at 1280×820. This is a distinct state from the signed disconnected capture above. See `native-combined-v3-bin-aicd2Z/editor/debug-20261204-051914/evidence/`.

At `53f73ec` the five editor and playback fixes built and passed 177 tests. Native checks confirm that the combined service-error banner leaves all three Generation rows visible with a clip selected. Independent review verified prompt retention, the Video reference chip, SVG mode and the quote sheet. Cancel left the jobs database empty. The later Batch run command-clicked a second file into the batch while keeping the preview selection. The first paused seek used a low-level player call that left the displayed time at zero, so that run does not verify a nonzero time across all 13 tabs.

The integrated CLI at `5153047` exported the same four 44.1 kHz dual-mono fixtures used for the baseline. FFmpeg measured −14.0 LUFS and −1.3 dBTP for both Social outputs, −16.0 LUFS and −2.1 dBTP for stereo Podcast, and −23.1 LUFS and −2.1 dBTP for mono Broadcast. All four decoded files met their ceilings and landed within 0.1 LU of target. See `decoded-audio-delivery/integrated-audio-sdy86liu/summary.json`.

The Unify playback run reached the final poster and the next Play began at 0.133 s. The driver failed to locate the scrub slider. Both native HDR surface scenarios passed, including the first switch to SDR. With identical source paths in both runs, all three native plans matched exactly across the debug app, optimized app and their respective CLI binaries. The media SHA-256 values were checked before and after the second run. See `native-editor-unify-final-bin-fJ11tg/unify/compare-debug-20261204-053610-vs-release-20261204-053835.json`.

The native stack run passed 41 checks and its relaunch passed 11. A posted brush stroke changed the sampled centre from RGB (128,127,94) to (115,115,115). All three outside samples retained their prior values. Undo restored the unpainted samples. Relaunch preserved the stroke geometry, layer order and sampled drawable pixels. Pointer exit restored the committed grade without a history or Automation entry. After changing and restoring three imported styles, rereading each saved drawable at its own picture coordinates reproduced both original samples exactly. See `native-editor-unify-final-bin-fJ11tg/editor/debug-20261204-053254/` and `fable-connected-generation-tray-recheck.md`.

<details>
<summary>Earlier checkpoints and measurements, in execution order</summary>

| Item | Evidence so far | Verification still required |
| --- | --- | --- |
| 1a.1, 4–7 build measurements and tooling | `Scripts/benchmark-build.sh debug --clean --profile` measured clean Core/App/CLI/CoreTests at 32.46/50.09/35.08/48.63 seconds. Repeated Core builds took 31.02 and 0.74 seconds. CLT 27.0 can change its internal TOOLCHAINS identifier despite identical flags. Universal packaging measured 136.85 seconds cold and 1.81 seconds cached before the resource change. Core-only Geometry/Picture coverage passed 56 tests. | Recheck packaged resources and compare after the source split and weights change. Keep CLT pinned to Swift 6.4.0.34.1 / SDK 26A425. Verified opt-in LUTTY_NATIVE_DEBUG=1: eight no-op Core builds took 0.45–1.24 s, six no-op core-test builds took 0.45–0.51 s, and touching GeometryTests.swift recompiled it in 2.65 s with RNNoise reused. The default backend still awaits the upstream toolchain fix. |
| 1a.2 workspace split | The integrated split compiles. A scan of 127 widened members found zero uses outside workspace files. Core and full package builds completed in 9.65 and 26.28 seconds respectively. | Compare incremental rebuild timings and exercise the app. |
| 1a.3 RNNoise packaging | The proposed 2,849,789-byte compressed asset has SHA-256 `38d0e081c55abbe17916057a96a7b3e5bd49cc5a968189e52abe3794dbecb0b8`. The source patch applies cleanly. | Independent arm64 probes matched PCM and VAD over 60 frames. The integrated fallback sanitizes non-finite delayed samples at positive amount. Two fallback tests passed in a fresh relocated bundle without weights across mono/stereo and 44.1/48 kHz. The signed arm64 app and relocated CLI both returned a non-null RNNoise state at runtime with the expected bundle and license. Final universal packaging and Intel execution remain outstanding. |
| 1b test tiers | Integrated fast tier passed 234 tests and skipped 63 in 49.973 seconds of test execution (73.46 seconds including compilation). | The full serial run completed in 112.570 seconds with six assertions failing across three Auto Frame tests. Media-only and final integrated checks remain pending. The four-case parallel baseline passed in 28.1 seconds; the historical stall was intermittent. |

The signed arm64 release-configuration checkpoint captured seven native windows for Media, Styles, Picture, Text, Audio, Export and Generation. Each successful capture has an `editor-release-*.json` receipt and matching PNG in the verification backup. They cover the shared edit tray, Text Layers and generation layout in `72a1956`. Pointer menus, the remaining global tray work and later Style Controls still need verification.

Audio checkpoint `8b8818b` builds. Its focused 25-test run exposed two failing cases: true-peak overshoot of about 0.04 dB at the low ceiling, and the three-target loudness fixture exceeding its one-minute limit and expecting a sample peak above 0.8. See `audio-focused-2.log`. Retain these as release checks.

Unify publication checkpoint `24035c7` builds. On the disposable ExFAT volume it wrote a decodable 2.2-second 960×540 H.264 movie with AAC, then incorrectly reported that the file had been replaced. The open descriptor's inode changed at first allocation and remained stable after fsync and close. The source and destination checks need to account for that change. Staging cleanup on that volume also needs a recheck. See `exfat-r2-new.log`, `exfat-r2-unconfirmed-probe.json` and `exfat-r2-identity-probe.txt`.

The four focused Auto Frame checks passed on `ec2eee2`, including both original sharp-border regressions, the head containment suite and the new square-border suite. The shared 37-test run finished in 5.630 seconds. Eight assertions about leftover staging files still failed in Unify publication tests (`geometry-publication-checkpoint.log`). On the seven checkpoint captures the independent UX review found the transport, timeline and filmstrip aligned across all six editing tabs. Generation still needs the global tray. The review also found overlapping filmstrip labels, crop-handle interference and unclear generation controls when disconnected. One-window navigation and the text menus still need interaction evidence.

The integrated editor, viewer, Style Controls and HDR changes build together. The 64-case focused run finished in 4.742 seconds. Two failures remain: the HDR reference-white anchor differs by 0.00171 in linear light, and the generated aperture fixture retained a 0.583 red signal above its 0.12 limit (`editor-color-and-playback-tests.log`). On the Sony a7 IV RAW the three-run medians were 233.3 ms direct, 226.0 ms to fill the preview cache, 5.9 ms for a cache hit and 76.9 ms for the full-resolution region (`raw-first-open.log`).

On `e80753f` the common tray builds on all 13 pages, 12 layout and text hit-testing tests passed, and the `media_preview_layout` and `grade_and_view` CLI scenarios passed. The latter exercises both legacy style aliases and the new automatic adjustment commands. A CLI dry run measured only exposure and warmth on a real video frame. The temporary Unify gesture driver compiled and launched on its earlier checkpoint, but its in-process accessibility lookup returned just one group and missed the tab. Its 14-second parity attempt is recorded as failed. The driver was removed and the rebuilt debug binary passed the absence check.

The signed arm64 package captured all 13 tabs with a video selected. Each page in `global-tray-captures/` has a PNG and successful content-capture receipt. These are individual windows. The single-window switching and input checks remain open.

Colour, LUT and workflow checkpoints `201c8eb`, `beaed3d` and `aeec7ad` build together. In the 91-test selection, 90 passed and four luminance-order assertions failed in the remaining test (`colour-preset-workflow-tests.log`). The integrated CLI selected the expected 4,500-second start for a 600-second highlight in a two-hour source in 35.08 seconds end to end (`integrated-two-hour-window.log`). The measured search alone took 1.40 ms. Unify publication revision `958c8dc` incorporates the separate APFS writer-ownership and ExFAT descriptor-identity fixes. The standalone probe confirmed replacement and redirection. Packaged verification is in progress.

The serial `aeec7ad` build ran 470 Swift tests in 199.465 seconds, reporting 21 assertions across 12 cases. Six cases concerned staging cleanup before the `958c8dc` fix. The other six covered audio peaks and loudness, the HDR white anchor, clean-aperture pixels, colour-ramp luminance and the YouTube codec expectation. The YouTube test now explicitly requests H.264 for its compatibility path, and CLI acceptance checks require HEVC for the default. Per-case results are in `wave3-test-outcomes.json` with the full transcript in `integrated-wave3-full.log`.

Unify publication at `958c8dc` passed 32 focused cases in 1.096 seconds. The signed arm64 CLI wrote a decodable 2.2-second H.264/AAC movie to a mounted ExFAT image and returned `E_EXISTS` on the second attempt. The original checksum held. The independent review accepted the APFS cleanup and ExFAT false-failure repairs. It found remaining work on draft-file ownership, cancellation during a long copy and reporting partial outputs. First-chunk soundtrack validation now reads from the same PCM stream used for mixing. Twenty-four focused editor and soundtrack cases passed.

The full CLI run before the latest repairs had 107 passes and six failures. Five reproduced scenarios passed against the packaged R3 build with the updated YouTube expectations. The sixth exposed a genuine workflow bug: replay cleared draft quality and doubled both frame dimensions. Commit `5e5a697` preserves the caller's quality choice. All four Unify Automation CLI scenarios then passed. The optional comparison against original Sony RAWs and the bundled Rec.709 video found one remaining a7 IV preview difference (mean 0.02448, limit 0.02). See `camera-fixtures-codec.log`. A fresh-process import of a 6.59 MB, 65-point cube took 0.188 s on cold cache fill and 0.056 s on the first disk-cache hit (`lut-cache-timing.json`).

The December 4 debug and signed-release CLI checkpoints reproduced all three canonical reference plans across four fresh processes per style. Their decoded RGBA frames at 2 s matched exactly for Night Vibe, Before / After and Beat Sync. The evidence is in `debug-release-unify-parity.log`. A host capability check found no mounted network filesystem and Intel execution returned “Bad CPU type in executable”. The universal package can still be checked for its Intel slice on this host.

The full integrated CLI suite then passed **113 scenarios with zero pending and zero failures** against the binary built at `5e5a697`. It covers the two YouTube presets, the new Unify workflow grades and rendering, missing and cancelled outputs, global layout, and style aliases. See `post-workflow-full-cli.log`. The native source revision has since advanced, so this checkpoint still needs a final-candidate rerun.

Draft ownership and interrupted-copy reporting are integrated at `e8ac8c0`. The standalone filesystems checks exercised APFS and ExFAT, including a competing file at the destination. An interrupted exclusive copy identifies the path to inspect. The ordinary export and queue adopted exclusive publication in `66daab6`. The integrated publication run reported 51 tests in 2.307 s and passed, with the mounted-volume test gated for a separate run (`dec04-publication-integrated.log`). A packaged filesystem check and fresh independent review are pending.

The HDR fix in `dda75da` keeps the original 0.0001 reference-white tolerance. A decoded off-centre aperture with a neutral border distinguishes framing errors from subsampled colour bleed. In `3271ea1`, the cached RAW preview develops at twice the preview size before a Lanczos reduction. The standalone a7 IV comparison went from 0.0229 mean error to 0.0088, at an additional 30–60 ms per cold open. The fixture manifest identifies both original Sony RAW files and the graded-video derivative by checksum. A cleared Sony camera-original video and a photographed reference chart are outstanding. The integrated 33-test viewer run passed in 22.476 s (`dec04-viewer-integrated.log`). The a7 IV mean fell from 0.02448 to 0.009397 (0.002790 after a two-pixel blur). The RX100 V mean was 0.000863 and the Arena Cove decoded video matched exactly. The original HDR white anchor, off-centre clean aperture, exported ProRes comparison, EDR-light and BT.1886 pixel tests all passed.

The stable native debug backend rebuilt the split app in 2.50 s after touching WorkspaceLoading.swift. Unchanged runs on either side took 0.44 and 0.46 s. The post-split `loadVideo` frontend timing was 38.09 ms versus 33.34 ms in the earlier whole-file Swift Build profile. Auto Frame’s edge scan fell from 2252.86 ms to 21.82 ms across those profiles. Logs are in `post-split-WlftYE/`. The real default CLI build entry passed both contract cases. With the improved RAW develop the a7 IV first-open medians were 255.0 ms direct, 285.1 ms to populate the cache, 6.6 ms on a hit and 92.6 ms for the full-resolution region.

The packaged ordinary CLI queue exported twice to mounted ExFAT, preserved the first movie’s checksum and published the second with a new name. The direct production test decoded its ExFAT export and passed in 0.263 s. Queue crash recovery also passed. Receipts are in `ordinary-exfat-WAdQPB/`, `ordinary-exfat-swift.log` and `ordinary-queue-recovery.log`. Independent review at `3c96c95` accepted the observed publication and deterministic mixed-rate analysis paths. Its remaining findings cover repeated draft cleanup, ordinary export cancellation reporting, the loop period of soundtracks whose picture outlasts audio and two replacement errors whose cause can be lost during cancellation.

Style reload and the corrected lightness regression passed the 61-test run at `d1b697b` (`style-reload-integrated.log`). It covers technical and creative LUT replacement in decoded exports and preserves the loaded revision when a file disappears or becomes unreadable. Native app refresh remains under verification. The near-blue extreme-control ramp still shows an abrupt green-channel change between adjacent samples (`visual-luminance-lut-hot-reload-report.md`).

All four additional geometry regressions at `33d98df` passed in 8.196 s. The generated clip showed a face in one sampled frame across a cut and refused a crop that lost it. The 1280×720 single-GOP analysis took 1.366 s. Five in-process cancellations returned within 15 ms. Both decoded ProRes geometry variants kept the brush, reference marker and caption within the test tolerances. The reduced RAW fringe test also passed. Small style thumbnail and Unify still corrections remain under investigation (`geometry-evidence-integrated.log`).

The packaged CLI encountered real ENOSPC on ExFAT with 49,152 bytes free. The volume paused, the original 145,256-byte movie decoded and retained its SHA-256, and the failed job named its zero-length destination. Sixteen focused checks passed following `4fc6c56`, including partial writes that retained bytes. Receipts are in `verified-disk-full-al8ycg0w/` and `partial-errno-focused.log`.

The native editor driver v2 launched a key window and clicked two tabs. Eight smoke assertions passed in 5.2 s. The selector click landed on an empty part of the filmstrip while the expected file was already selected. File selection and continuity across populated tabs still need a click that changes the selection in one window. See `native-driver-v2/runs/debug-20261204-044647/` and `fable-ux-native-recheck/REVIEW.md`.

The universal checkpoint at `c4b2d00` passed strict signing checks, contained both arm64 and x86_64 executables, and included the compressed RNNoise model and its licence. A local rehearsal of the installer verified a fresh install, a checksum refusal that preserved the prior installation, and an update. It used a local download and private Applications directory. See `universal-major-checkpoint/verification.json` and `installer-rehearsal-JxqL7b/result.txt`.

The opt-in five-file comparison passed in 16.938 s. The limited-range Sony a7S camera-original clip matched exactly and the Sony a7R IV photograph of a physical ColorChecker had mean preview/export error 0.001351. Both are fetched into the ignored build folder. The FFmpeg sample is for local testing and its redistribution rights remain unverified. See `recovery-and-camera-integrated.log`.

The full Swift checkpoint built at `9ee1da2` ran 515 tests in 252.676 s. Two audio cases failed with five assertions, including one timeout. A separate decoded AAC check reproduced a three-LU mono delivery shortfall with two targets. See `current-suites-o5bYLe/swift.log` and `decoded-audio-delivery/before-audio-repair-47r4l1w9/summary.json`.

</details>

## 1. Build and test speed (top priority)

Slow builds and slow, hanging test runs have been the biggest drag on this project. Several agents stalled for 10 minutes or more and the machine was overloaded. Fix both before more feature work, and measure before and after each change.

### 1a. Build and compilation

#### What we know

- **Builds cost minutes.** Full debug builds took 3–8 minutes depending on load: 178 s for one agent alone, and about 510 s while several agents built at once. A universal release build took 103 s. Incremental builds after small edits took 15–45 s.
- **Scratch folders defeat incremental reuse.** Each agent used its own `--scratch-path`, so every agent paid for a full build, and with several running, load reached about 300 on 8 cores.
- **One very large app file.** `LuttyApp.swift` has 3,683 lines. Any edit to it recompiles a large part of the app target, and long SwiftUI bodies are slow to type-check. Other large files are `StyleCLF.swift` (1,922), `VideoExport.swift` (1,359), `StyleLUT.swift`, `StylePresets.swift`, `ProductionExport.swift` and `WorkspaceOperation.swift` (each about 1,000).
- **A 15 MB C file.** `Sources/CRNNoise/src/rnnoise_data.c` holds the RNNoise model weights and is compiled in every fresh build folder.
- **Tests build the app.** The test target depends on `LuttyCore`, but `swift test` also builds the `LuttyApp` and `LuttyCLI` executables.
- **Toolchain gaps.** The build runs on Command Line Tools without Xcode: Swift Testing macros need the plugin-path workaround, and the linker warns that `/Library/Developer/CommandLineTools/Developer/Library/Frameworks` is missing.

#### Measured: changing build flags recompiles everything, including the 15 MB C file

On 4 December the same unchanged tree was built several times in one shared build folder, and the commands were timed:

| Build | `rnnoise_data.c` recompiled | Time |
|---|---|---|
| `swift build`, right after a test build | yes | 16 s |
| `swift build` again, same flags | no | 0.2 s |
| `swift build --build-tests -Xswiftc -plugin-path …` | no (Swift rebuilt) | 23 s |
| `swift build` again, without the plugin flags | yes | 53 s |
| `swift build -Xswiftc -plugin-path …`, after the build above | yes | 14 s |
| the same command again | no | 20 s |

- **Cause: the flag set changed between commands.** `swift test` needs `-Xswiftc -plugin-path …` for the macro workaround, and plain `swift build` was run without it. SwiftPM treats a different flag set as a different build configuration, so each switch recompiles the whole package, including the unchanged 15 MB `rnnoise_data.c`. The previous `AGENTS.md` commands made this happen every time someone built and then tested.
- **Separate build folders made it worse.** Every agent with its own `--scratch-path` compiled everything, including the C file, from nothing.
- **A no-op build still took 20 s** with the plugin flags and nothing changed. Investigate why: possibly plugin or test-discovery steps that rerun, or a file that is regenerated on each build.
- **Fix:**
  1. Every build and test command in a worktree must pass exactly the same flags. Put them in one wrapper (`Scripts/build.sh` / `Scripts/test.sh`); `AGENTS.md` now uses one shared flag set.
  2. Better, remove the need for `-Xswiftc` by fixing the toolchain (full Xcode or a pinned toolchain).
  3. Move the RNNoise weights out of C source, as below, so a rebuild never recompiles 15 MB.

#### Investigation and fixes

1. **Measure first.** Record clean and incremental build times per target. Find slow type-checking with `-Xfrontend -debug-time-function-bodies` and `-Xfrontend -warn-long-function-bodies=200`, and per-file times with `-driver-time-compilation`. Commit the numbers and the script that produces them.
2. **Split `LuttyApp.swift`.** Move the workspace model, media loading, playback and audio tap, and each page's view code into separate files. Break long SwiftUI `body` expressions and give explicit types where the checker is slow.
3. **Isolate RNNoise weights.** Ship the weights as a compressed resource loaded at runtime instead of a 15 MB C array. This also shrinks the universal binary. Alternatively keep `CRNNoise` in its own pre-built product so it is rarely recompiled.
4. **Build only what is needed.** Add a test-only path that skips the app and CLI executables, for example `swift build --target LuttyCoreTests`, or by splitting the package. Consider splitting `LuttyCore` into smaller modules (colour/LUT, media/export, audio, generation) so an edit rebuilds one module, not all 48 files.
5. **One shared build folder per worktree.** Never use per-agent scratch folders. Serialise builds with a lock in the wrapper script, and cap `--jobs` to leave cores free.
6. **Toolchain.** Decide whether to require full Xcode, which fixes the Testing macro plugin and the framework search path, or to keep Command Line Tools and bake the workarounds into the scripts. Pin the version (this is also decision 1 in section 5).
7. **Release builds.** Check whether `release.sh` builds each architecture from scratch; cache where possible.

### 1b. Testing approach

The test suite regularly runs far longer than it should, and agents have stalled on it.

#### What goes wrong

- **Parallel runs hang.** Media tests wait forever on AVFoundation sample-buffer reads when the suite runs in parallel. The same 114 tests passed in 17.7 s with `swift test --no-parallel` (see `UNIFY-RESUME.md`). The likely cause is async tests making blocking AVFoundation calls on the Swift concurrency cooperative pool, which starves the pool until it deadlocks. This is not yet confirmed.
- **No time limits.** A hung test runs until whoever started it gives up. One Auto Frame run went past 10 minutes on a single core.
- **Heavy work in the default suite.** Real-video exports, repeated-export stress runs and Vision accuracy sweeps run every time.
- **Workaround needed on every run.** With Command Line Tools, Swift Testing's `TestingMacros` plugin is not found. Every `swift test` needs `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
- **One full build per agent.** Each agent compiled the whole package in its own scratch folder, so several agents meant several full builds competing for 8 cores. Load reached about 300.
- **Merged main has never had a full run.** The full test suite and `Scripts/test_cli.py` have not completed on `main` since the merge. The last full run stopped after 116 tests had passed, none had failed, and the rest had not finished.

#### Plan

1. **One entry point.** Add `Scripts/test.sh` with `fast`, `media` and `all` modes. It passes the plugin path, runs serially by default and caps `--jobs`. Agents, CI and people all use it.
2. **Time limits.** Give every suite a `.timeLimit` trait: a few seconds for unit suites and about one minute for media suites. A hang then fails quickly and names the test.
3. **Tiers.**
   - **fast** (default): logic and numeric tests on small generated images and buffers. Target under one minute.
   - **media**: tests that decode or encode video, run Vision, or use the bundled camera samples. Mark them with a `media` tag and enable them only in `media` and `all` modes.
   - **soak/accuracy**: repeated-export stress runs, Auto Frame accuracy sweeps and benchmarks. Move them to scripts that print numbers; they are not tests.
4. **Small fixtures.** Generate tiny clips (about 64×36, one second, with known code values) for most media tests. Keep the real 1080p, 4K and RAW samples for the few tests that need them.
5. **Fix the hang.** Move blocking `AVAssetReader` reads out of async test bodies, and out of production code where it shares the pattern, onto dedicated queues. Then turn parallel runs back on.
6. **Agent rules.** One shared build folder per worktree; `test.sh fast` while iterating; only the coordinator runs `media` or `all`; at most two or three agents building at once.

Checkpoint CLI verification against the integrated debug binary: `python3 Scripts/test_cli.py --suite full --cli .build/debug/lutty-cli` passed 109 scenarios with zero pending and zero failures (140.12 s). The Sony a7 IV fixture passed its SHA-256 check. Repeat on the release candidate after remaining changes.

## 2. Expert pass on Auto Frame, geometry and Picture controls

This pass ran on branch `worktree-expert-pass` and is merged into `main` in `d0c77a9`.

- **Picture controls and export fill:** done (55 tests pass). Open items from that pass:
  - **Owner decision:** a matte now always draws its border on opaque exports, not only when the crop and preset frame differ. This differs from `GEOMETRY-PLANS.md`. Confirm or revert.
  - The video-frame reference sent to AI Generation carries exposure and warmth but not tint (`LuttyApp.swift` ~547, `GenerationCommands.swift` ~184, `GenerationTypes.swift`).
  - Unify's adjustable list omits Black Point, Vibrance, Tint and Definition (`UnifyStyle.swift` ~307). This belongs to the Unify thread.
  - CLI `export preview` reports `padding` from aspect only, so it says false for a matte on a matching frame (`WorkspaceOperation.swift` ~882).
  - In `high-def-image`, the JPEG copy gets a matte and the TIFF master does not.
  - Video colour fill is always black, with no colour choice.
  - Saturation still uses an encoded-RGB luma mix. Moving it to Oklab would match Vibrance.
  - Vibrance has no skin-tone protection.
  - **Verified on the integrated build.** Generation Tint, all four Unify tone controls, matching-aspect padding, transparent TIFF/PNG matte borders and selectable colour fill have passing regressions. The matte always reserves its border, including on matching frames. The Oklab Saturation and Vibrance changes pass neutral and skin-protection tests. The corrected luminance-order test passed on the integrated Oklab kernel. The near-blue gamut transition remains under investigation.

- **Geometry and lens: stopped before it reported.** Its edits are merged because the package builds, but nobody has reviewed them and its tests have not been run since. Changed: `Geometry.swift`, `GeometryTests.swift` (+604), `StyleBrushCanvas.swift`, `CropOverlay.swift`, the geometry section of `PicturePanel.swift`, `Viewer.swift`, and geometry CLI commands in `WorkspaceOperation.swift` and `UIActions.swift`. To do:
  - Review the diff against `2e04959`.
  - Run `GeometryTests`. The integrated serial run exercised the embedded lens profile on the Sony RX100 V Flower RAW. It verified a measurable pixel difference on toggling correction and separate cached developments (0.661 s).
  - Confirm brush masks, text and style layers stay registered after rotate, straighten and perspective.
  - Check resampling edges and lens maths.
  - Check preview/export parity.
  - Check undo, automation replay and CLI parity.
- **Auto Frame checkpoint (217d102).** The nine-scene level sweep completed all 81 cases. The 63 reference-scene analyses yielded 45 detections (44 within ±0.3°, worst 0.4°) and 18 abstentions. There were zero false corrections on directionless or upright scenes. Results are in `level-wave2/summary.json` under the v030 issue verification backup. The asymmetric panel, single-boundary crop and nonempty head fixture failed at that checkpoint and subsequently passed at `ec2eee2`. Per-target replay, cancellation, back-facing head protection and cross-sample head protection passed focused tests.
- **Auto Frame at the original handoff.** Its edits are merged because the package builds, but nobody has reviewed them. `AutoFrame.swift` grew by about 1,000 lines. To do:
  - Review the rewrite.
  - Run the Auto Frame tests with a time limit.
  - Record level-detection accuracy at known tilts. `Tests/LuttyCoreTests/AutoFrameProbeTests.swift` is a measurement harness that runs only when `LUTTY_AUTOFRAME_PROBE` points to an output folder; one earlier run took more than 10 minutes. Turn it into a script, or keep it gated.
  - Check abstention when there is no reference line, and that faces and heads are never cropped.
  - Check video sampling cost and cancellation.
  - Check recipe and automation application per target.

## 3. Deferred follow-on work from the review

These were planned after the first fixes and deferred when the work was wrapped up. The original review reports are in `/Users/michael/repo/lutty-backups/log-rendering-20261204-0116/reviews/`.

### Colour pipeline

- **Single scene-referred spine.**
  - Develop RAW into the scene path as linear/extended output from `CIRAWFilter`.
  - For log and RAW sources, map Contrast, Highlights and Shadows onto the scene curve's exponent, shoulder and toe.
  - Use Oklab/OkLCh for saturation and look chroma. Vibrance already uses Oklab.
  - Replace RGB-luma mixes and hard clamps with gamut-aware soft clipping.
  - Extend the CPU reference to the full kernel, including the Auto terms.
- **Texture.** Apply grain after the crop so a crop does not enlarge it. Add a red-orange halation variant of glow. For log sources, compute glow on scene light before the curve.

### LUTs and presets

- **LUT model.**
  - Carry shaper, domain, range and encoding on every LUT.
  - On import, probe a neutral ramp to tell creative looks from log-to-display LUTs, and flag tables that are non-monotonic or clip.
  - In the app, suggest an input style and warn about a doubled log transform.
  - Allow `.3dl` and Hald files as technical LUTs.
  - Add a binary parse cache, and soft-clip or extrapolate values beyond the LUT domain.
- **Preset fidelity.** Implement from `preset-spec.md` (backed up under `lutty-backups/.../briefs/`) and its test vectors:
  - Lightroom Colour Grading/split toning, Whites/Blacks and B&W mix.
  - RawTherapee white balance, B&W and Lab basics.
  - darktable scene-referred exposure before display rendering.
- **Known limits that remain:**
  - Absolute RAW white balance in Lightroom presets is skipped.
  - RawTherapee HSV Equalizer is unsupported. See the type 3 curve update below.
  - Lightroom HSL and darktable colour balance are approximations.
  - Adobe's Highlights, Shadows, Clarity and Dehaze are undocumented local operators.
  - CLF/CTF is baked to a sampled 3D LUT bounded by its input domain.

**Verified on the integrated build.** The LUT model, neutral-ramp diagnostics, technical 3DL and Hald imports, and binary parse cache passed the focused LUT suite. The Lightroom, RawTherapee and darktable fidelity suites passed, including TV-4, TV-5 and TV-6 cases for the supported operators. Type 3 RawTherapee curves are now supported. Approximated and skipped preset operations are reported separately. The integrated hot-reload tests also covered replacement and deletion of a LUT used by an open grade. The native viewer refresh remains a separate check.

### Audio

- **True-peak limiting.** The limiter caps sample peaks; a clap reached +1.7 dBTP. Add a 4× oversampled true-peak limiter.
- **Loudness targets per preset.** Social −14 LUFS, podcast −16, broadcast −23. Ceiling −1 dBTP, or −2 at low AAC rates. Loudness Normalize currently targets −16 LUFS.
- **Latency.** The limiter's 1.5 ms look-ahead delay is not compensated.
- **Crossfades.** Joins use 8 ms fades; true overlapping crossfades need a change to the single-track timeline composition.
- **RNNoise is vendored but not connected.** `AudioNeuralDenoise` (CRNNoise, BSD-3) has 25 passing tests but is not wired into Denoise. Connect it, keeping the current adaptive expander as a fallback.
- **Voice isolation.** Use Apple's `AUSoundIsolation` for Voice Isolate and Reduce.
- **CRNNoise packaging.** Update the vendor README's SSE2 wording to describe the compiler-selected x86 SIMD baseline with runtime dispatch disabled. Optionally share one compressed model asset to shrink the 7.35 MB universal footprint.

### Video, HDR and export

- **HDR and wide gamut.**
  - Explicit HLG and PQ input transforms.
  - An Apple Log input profile.
  - HLG export (HEVC Main10, 2020/HLG/2020).
  - 10-bit output by default where platforms accept it.
  - Display P3 stills, 16-bit PNG and gamut mapping.
  - An optional BT.1886 viewing transform.
- **Export polish.**
  - Add Rendering to the export metadata keyword.
  - Raise the YouTube 4K 50/60 fps bitrate to at least about 53 Mbps.
  - Base target-size planning on content complexity (a constant-quality probe).
  - The Picture pass added Lanczos to still and fit paths; check video downscaling separately.
- **MKV cache.** A single oversized prepared MOV can stay available for the current request and is evicted on the next access to a different entry.

**Verified on the integrated build.** The encoded HLG/PQ reference-white comparison, HLG output round trip, P3 profile and 16-bit PNG, YouTube ten-bit default and high-frame-rate bitrates, and content-complexity ranking and target-size planning passed. Explicit YouTube H.264 delivery also passed with audio and the full timeline. The original SDR reference-white anchor passed after deriving the shoulder knee from the reference white and peak. Native EDR display observation is pending.

### Preview and viewer

- **Presentation.**
  - A 10-bit or EDR viewer surface (`rgba16Float`).
  - Display-link target timestamps; the picture trails audio by about one refresh.
  - `CIRenderDestination` with a lazy drawable.
  - Full-resolution rendering of the visible region at 100% zoom and above.
  - Viewer clean-aperture and natural-size parity with export.
- **Reverse and fast playback.** Use native reverse when `canPlayReverse` is true, otherwise a GOP ring buffer. Today it is a seek loop.
- **RAW first open.** Filling the developed-RAW cache took 3.76 s on the a7 IV file. Check whether time to first image regressed compared with before the cache.
- **Parity tests.** Render the same frame through the viewer path and the export path and diff them. Add real-camera reference fixtures, such as a tv-range Sony original and a colour chart.

## 4. Documentation not yet updated

The README update was checked against PictureAdjustments, AudioEditing, AudioLoudness and AudioProcessing on the v0.3.0 branch. Recheck its descriptions when the colour and audio follow-on changes land.

- **README.md** (documented for the integrated baseline)
  - Picture: Black Point, Vibrance, Tint and Definition.
  - Exposure, warmth and tint act on scene light for log clips.
  - Grain is animated in video and deterministic in stills.
  - Glow is highlight bloom.
  - The vignette is centred on the delivered frame.
  - Behaviour of Loudness Normalize (−16 LUFS target plus a manual trim), the limiter, and the output meters versus the source waveform.
  - Mono mute behaviour.
- **CLI.md** (integrated baseline fields, formats and export behaviour documented)
  - Rational preset frame rates, even-crop trimming and font-substitution warnings in export plans.
  - Nearest-sample splitting.
  - AAC bitrate rounding and passthrough eligibility.
  - Generation frame-reference fields and their legacy defaults.
  - CLF/CTF import and discovery: supported nodes and bake-domain limits.
  - `.cube` shaper and range variants, 16-bit `.3dl` and Hald level 12.
  - Export `fill`, `matteWidth` and `matteColor`.
  - The four new Picture recipe keys.
- **DESIGN.md**
  - The finite log shoulder and hue-preserving curve.
  - CoreMedia709 as the working/display space.
  - The 2400 px detail reference for sharpening, denoise and definition.
  - Camera-code normalisation (`code/1023`) versus limited-range IRE (`(code − 64)/876`).
  - The shared poster decode path and the 10 GiB prepared-MOV cache budget.
  - On-demand paused rendering and the resident RAW preview cache.
  - The export watchdog and the scope of 8-bit dither.
  - The single Picture kernel: Black Point toe, Oklab Vibrance, Tint on scene light.
- **GEOMETRY-PLANS.md:** the matte behaviour change, if confirmed.

## 5. Decisions needed for the feature plans

See `Plans/README.md` for detail.

Resolved for v0.3.0, with reversible decisions for the future feature plans:

1. **Toolchain.** Use Command Line Tools 27.0 with the compiler and SDK build pinned by the release wrapper. The measured universal build passed signature and architecture checks.
2. **Model host.** Use versioned assets on the existing Lutty GitHub Releases repository, with a per-asset SHA-256 in the corresponding shipped manifest. The existing v0.2.0 release confirmed that this repository serves versioned assets. The host choice does not publish any model.
3. **Music separation.** Exclude SCNet and HTDemucs checkpoints from v0.3.0 distribution. Revisit with documented commercial redistribution and training-data provenance.
4. **Shot detection.** Exclude the TransNetV2 checkpoint from v0.3.0 distribution. Retain classical shot detection in the feature plan.
5. **Semantic search.** Exclude OpenCLIP checkpoints from v0.3.0 distribution. Retain the filename and Vision paths in the feature plan.
6. **Sky and licence plates.** Keep the prompted selection and manual tracked redaction fallbacks in the feature plans. Defer automatic models until their provenance and in-domain accuracy are verified.

No SCNet, HTDemucs, TransNetV2 or OpenCLIP checkpoint is declared in the baseline package. These choices settle the release decisions listed here. The numbered feature plans describe future implementations.

7. **Place names (plan 53): default state.** Decided on 4 December: Lutty looks up place names from clip coordinates, behind a setting. Still to decide whether the setting starts on or off; the plan starts it off.
8. **Folder-to-film plans and the Unify thread.** Plans 70, 71 and parts of 22 change Unify. Agree their scope and order with the Unify thread before any of it is built.
9. **Composite render route (plan 80).** After the stage 0 spike, choose between several synced players and one composition with a custom compositor. Decide whether Composite shares an export core extracted from Unify.
10. **New default shortcuts.** Plans added on 4 December propose new keys, listed in `Plans/README.md` under Shared UI. Confirm them together, with plan 51's single-key Media shortcuts.
11. **App signing (plan 82).** Lutty is signed ad hoc. macOS ties camera, microphone and screen-recording permission to the signature, so each update is expected to prompt again. Decide whether to sign with a stable Developer ID before Record ships. Live output no longer forces this: the owner chose a virtual display over a virtual camera on 4 December, and the camera is deferred. Signing would also unlock the items deferred in plan 94 (App Intents, Finder Quick Actions, a Photos editing extension) and the virtual camera.
12. **Virtual display (plan 83): decided.** Stream uses the undocumented system interface that virtual-display tools rely on, with real-display and window fallbacks. Still to do: the stage 0 spike on each supported macOS.
13. **Large object removal (plan 13 stage 4).** On-device model, the cloud AI Generation route, or neither.
14. **Supported Macs: decided on 4 December 2026.** Intel support is removed; Lutty is Apple silicon only. The owner's working set is M1 Pro, M2 Pro, M3, M4 and later, and is open to a higher floor if a good reason appears. None has been found: nothing planned needs hardware newer than M1. Memory matters more than chip generation, so the recommendation is to state the floor as 16 GB and treat 8 GB Macs as "works, with limits". Plan 99 measures on the development Mac (M3, 16 GB) and an M1 Pro.
15. **When to split `LuttyApp.swift`.** Before the UI polish pass (plan 97), which makes that pass cheaper, or in the final pass (plan 99).

## 6. Housekeeping

- **Apple silicon planning references.** Release packaging now builds arm64 only. Update remaining Intel fallbacks and benchmarks in Plans 00, 10, 11, 40, 50, 51 and 52 as each plan is implemented.
- Backups of the pre-merge work are in `/Users/michael/repo/lutty-backups/`. Keep them until `main` has passed a full test run.
- The merged `geometry-plans` worktree was backed up, compared and removed. Its branch was retained. See `merged-geometry-worktree-FNChYL/`. Two running CLI processes still use the merged `log-rendering` tree. It remains in place until those processes exit. The main checkout’s untracked `.claude/` is preserved.
- The recovery worktree `~/Library/Caches/lutty-unify-recovery-20261203` (branch `recovery/unify-core-20261203`) is merged into `main` through `c07c9f1`. The Unify thread owns its clean-up.

## 7. Unify generator

### Playback, storyboard and controls

The first playback/recovery implementation builds in the whole package (19.07 s). The signed arm64 release-configuration checkpoint at 81e314b produced a native content capture with seven populated picker posters (checkpoint-unify.png in the v030-issue-verification backup). Populated storyboard, gesture/audio and VoiceOver checks remain open. The coordinator process lacks macOS Accessibility, event-posting and Screen Recording access.

- Connect the storyboard timeline to draft playback. The time readout and selected tile should follow the player, the play control should reflect playback state, Space should toggle playback on Unify, and reaching the end should return to a useful still.
- Surface frame extraction errors per item with a retry action. Moving a file after analysis can leave the preview waiting for a frame.
- Make Before / After easier to read on short shots. Allow time to see the original after the incoming transition and keep both labels legible on bright backgrounds. Check posters against the outgoing transition so a short segment's thumbnail represents its own shot.
- Distinguish source order from timeline position when cards are present. Make full transition and look names available when storyboard captions truncate.
- Offer soundtrack selection beside the Beat Sync toggle. Revisit whether explicitly chosen comparison and beat-sync overrides should survive switching styles. Today the documented style-selection action restores recipe defaults.
- Connect the browser search field to the standard search shortcut. Make retained selections from earlier folders easier to find or remove. Repeated paths currently contribute a single source, following batch manifest conventions.
- Improve native capture readiness so a populated Unify library waits for visible posters. Exercise drag and drop, the native save dialog, quit/cancel, Reveal in Finder and VoiceOver in an external macOS UI session in addition to the in-process native-window checks.

### Source changes, resource usage and output

- Invalidate analysis and preview caches when media, a soundtrack or an imported LUT changes on disk at the same path. Prune obsolete grade revisions and their audio envelopes. Verify a shorter replacement clip and a new soundtrack beat grid on returning to the tab.
- Keep long-clip planning off the main actor and reduce the cost of the loudest-window search. Measure with a two-hour clip and a 600 s cap. Reduce storyboard rendering work when only pacing changes.
- Isolate draft directories across running app instances. Review undo/redo on the Unify tab so changes to a hidden editor grade cannot leave its storyboard stale.
- Present a nominal integer fps in CLI output when AVFoundation reports a value such as 29.999998 for 30 fps, while preserving genuine fractional rates.
- Check exclusive movie publication on removable and network volumes with different rename semantics. Exercise RAW lens correction with a supporting camera fixture and listen across cuts inside an edited clip.
- **Long-reel storage evaluated.** At the writer’s configured H.264 rate and stereo AAC rate, a 30-minute 1080p reel targets approximately 2.29 GB and 4K targets 9.04 GB, before container overhead. A local staging file and a destination copy may coexist during publication. Actual usage varies with the encoder and the filesystem. Keep the existing 30-minute warning and the two-hour target-length range. No additional source-count cap is needed for this release.
- Check clips with more than one audio track. `UnifyPCMReader` mixes every audio track through `AVAssetReaderAudioMixOutput` (`UnifyMedia.swift` ~126), and recent iPhone clips carry a stereo track plus a 4-channel spatial track. Found by reading the code on 4 December; the audible effect is untested. `Plans/22-match-audio.md` proposes a primary-track rule.
- Check how HLG phone clips render through Unify. 55 of 59 clips in the reference folder for `Plans/70-unify-auto-edit-and-parts.md` are HLG, and their rendering in Unify still needs a dedicated check.

### Test concurrency

- Investigate the default-parallel Swift test stall under macOS AVFoundation. The integrated run exceeded both 60 s and 240 s. Samples captured concurrent sample-buffer reads in the Beat Sync and loudness tests. All three passed when isolated and run serially. Keep the explicitly serial command as the reproducible full-suite check. Commands, timings and unfiltered log locations are in [UNIFY-RESUME.md](UNIFY-RESUME.md).

**Filesystem evidence.** A disposable 64 MiB ExFAT disk image was mounted for the arm64 checkpoint. Exclusive rename rejected an occupied name with EEXIST, and both exclusive rename to a free name and atomic swap returned ENOTSUP. Hard links also returned ENOTSUP. The end-to-end CLI movie export to a free name failed with an unsupported-operation error. Ordinary APFS results do not qualify ExFAT; verification on a network share is also still pending. Evidence is in `exfat-new-name.log`, `exfat-probe.log` and `exfat-exclusive.json` in the verification backup.

On the packaged December 4 checkpoint, an ordinary production render and two queue publications succeeded on ExFAT, including decoded video and preservation of the first output. A separate mounted loopback SMB2 share reproduced a genuine failure: the encoder reported that its staging movie had changed, and a hidden staging directory survived. Its backing files and mounted CLI receipt are in `loopback-smb-u1ul9H/`. A saved file on a same-host network share exercises SMB semantics. Hardware disconnection and a separate NAS remain unverified.

### Final review follow-up

- Exercise clearing and retyping both card titles in a native window, including whitespace and a narrow inspector. Confirm the inline warning wraps and the last valid plan and draft remain usable. Test what happens if the underlying title changes while a field is blank.
- Drive forward, backward, onto-last and trailing-slot drops with a real drag gesture. Check the hover highlight, cancelled gestures and provisional tiles. The recheck confirmed the ordering code and the visible end slot; the native driver invoked the reorder model directly.
- Capture the default first poster with an opening title card and after a restyle. Check the Frame/Draft switch itself during playback and listen for the pause. The first-photo preview and pausing from a storyboard click passed in the native window.
- Simplify the nearly duplicate empty-selection hints and verify the final shipped window against the screenshots in the closeout record.

### Handoff after the final fixes

- Regenerate the native and CLI Beat Sync fixture outputs using binaries containing `819db17`. Repeat the exact plan comparison across debug and release; the nine focused tests passed. The repeatability test alone also passed on the old code, though the new resampler and FFT-alignment tests cover both causes. Check multi-track soundtracks with different native sample rates and investigate the same AVFoundation conversion pattern in clip analysis and audio mixing.
- Run the full serial Swift and CLI suites on the final merged revision. The last full runs (246 Swift tests, 109 CLI scenarios) preceded the last UX, beat-analysis, export-safety and concurrent main changes. Repeat the two existing Beat Sync fallback and tempo tests after soundtrack validation changed. Regenerate the release app bundle and evidence from that revision.
- Verify the native quit confirmation, waiting for draft and export cancellation, save-panel replacement authorization and protected input handling in the running app. Eight focused safety tests passed for `d6c86bb`. Check the final committed tests against the tested snapshot and obtain an independent code recheck of the export and beat-analysis fixes.
- Exercise replacement on filesystems without atomic swap. The identity-check/rename fallback has a race window. Review the state shown when the destination changes mid-render and a completed movie is redirected to another name, and the wording when only a draft is active at quit.
- Review redundant input protection and the cost of validating the soundtrack on every plan when addressing cache invalidation.
- **Completed:** inspected and removed the disposable Beat Sync worktrees `iso` and `iso-old` at `9a9757d`. Their native-rate/FFT and repeatability-test changes are preserved as binary-capable patches in `/Users/michael/repo/lutty-backups/v030-issue-verification/`. Both patches passed reverse application checks against their original trees. Neither tree had untracked or ignored files, and both directories were verified absent after removal.

## 8. Editor workflow and layout requested during the v0.3.0 cycle

| Issue | Acceptance check |
| --- | --- |
| Brushing with a style clears preselected styles. | Stack two distinguishable looks, brush with a third and inspect the pixels inside and outside the mask. Existing layers retain their order, strengths and masks through brushing, undo, save and reopen. |
| Hover previews appear to replace the selected stack. | Audition a tile over an existing stack. Keep the current grade and masked layers visible, avoid doubling a look already in the stack, and restore the exact committed state on pointer exit. Hover creates no history or Automation entry. |
| The tray beneath the preview changes between tabs. | Use one shared left-hand workspace component for the preview, transport, timeline and media selector. Switching tabs preserves their location, media selection and playhead. Check still, video and empty states, including how tabs with their own working surface fit the shared layout. |
| Move Picture Controls to Styles and rename them Style Controls. | Leave crop and geometry accessible in Picture. Give the adjustment sliders finer control near neutral while preserving the full range, saved values, reset and numeric precision. Verify small movements and keyboard adjustments. |
| Add automatic Style Controls. | Provide a default and selectable alternative heuristics for exposure, temperature, brilliance and other supported controls. Test neutral, underexposed, backlit and warm scenes. Show editable results and support undo, Automation and CLI replay. |
| Move Style Adjustments into context menus. | Right-click a style in the library or a specific row in Style Layers to reach the same adjustment actions for that target. Keep the layer list visible and preserve other layers. |
| Move Text Adjustments into context menus. | Right-click text directly in the preview or its row in Text Layers to edit the same overlay. Verify target selection with multiple overlays and preserve direct positioning and resizing. |
| Put AI Generation controls in the standard right inspector. | Show generated files and job history on the left. Verify Video, Image and Clean Up, the six-model limit and custom choices in Settings, reference handling and cost review with cancellation. Keep historical SVG results and CLI SVG generation available. |
| Give Batch, Workflows and Repeat the same inspector layout. | Use the left Batch browser to preview assets and choose a batch independently. Verify filter and range selection, including selected items hidden by a filter. Browse saved steps or the Repeat draft and run results on the left, and check the corresponding actions in the inspector. |

These items require implementation, native evidence and independent UX review before closeout.

**Native capture recheck.** The independent UX reviewer confirmed five fixes on the signed December 4 editor package: the scroller clears filmstrip labels, all eight crop handles are clear of preview buttons, duplicate style names show their origin, Generation has one connection action, and the disconnected mode rows explain how to load models. The common tray aligns on the ten captured clip pages. Filmstrip filenames truncate more often in the narrower tiles, and Review Cost requires scrolling when a clip is selected. Text selection chrome, Batch video, style thumbnail readiness and connected Generation remain native acceptance checks. The review and crops are in `fable-ux-recheck/REVIEW.md`.

The native stack and relaunch scenarios passed 27 and seven checks. Posted pointer events opened style menus and painted a third layer over two existing looks. Four sample points in an export render confirmed the mask changed pixels inside the stroke and preserved the reference render outside. The capture showed a black preview, so the on-screen result remains unverified. Undo and redo restored the stroke count. After relaunch, layer IDs, strengths, order, mask kinds and stroke counts matched. Pointer hover preserved the stack, avoided doubling, and restored the committed style layers on exit. Hover during painting used a direct handler call. The populated tab, empty drop, row-menu, slider and Generation scenarios require fresh input evidence. See `native-driver-v2/runs/debug-20261204-044709/SUMMARY.md` and `fable-ux-native-recheck/REVIEW.md`.

The same-window native run at `44d7ffd` scrubbed to 1.0 s and retained that value on all 13 pages. Batch Command-click changed membership and preserved the preview. All 42 LUT reload checks passed, including the restored drawable samples. The controls and text scenarios still exposed inspector hit-testing and focus faults. With a reference, a clip and a connected service notice, only 8.5 of the SVG row’s 59 points were visible. The play-while-switching assertion compared playback against a stale read after an internal seek. Its subsequent samples advanced steadily. The verification driver now resets with the normal scrub entry point. See `native-editor-followthrough-Zvuguv/results/debug-20261204-054920/`.

## 9. Final whole-codebase quality sweeps

Run these sweeps on the integrated release candidate after the preceding implementation work and before merging, pushing and publishing v0.3.0.

The review baseline is `5153047`. The Unify, publication, CLI and tooling review covered 77 of the 372 tracked paths. Its coverage records match their Git blobs. It confirmed the ambiguous-swap repair and reported 16 findings. The highest priority is an Apple Log clip introduced by a batch manifest in a fresh workspace receiving the Display input. The remaining items concern HLG bitrate budgeting, queue and recipe recovery, error propagation, CLI cancellation and wait deadlines, stalled writers, long-reel lookup cost, draft ledgers, shared file publication, the build wrappers and interrupted installation. Findings F1–F16 each have a reproduction or source trace and a completion check in `quality-sweep-coverage/5153047442259a17375434c30f1dcec1be550197/review-unify-and-publication/report.md`.

The other three reviews recorded 54 audio/vendor, 93 native app and 148 picture/media/workflow/documentation paths. All 372 path and blob pairs matched the inventory. The four reports identify 67 findings at this checkpoint. Audio findings include a real AVPlayer returning zero frames on every oversized pull, incorrect named surround mapping, ineffective mono EQ and an unbounded AAC calibration cancellation path. The native app review identified three ways to lose saved work during restore, quit and relink. Media findings include Generation accepting an unrelated destination file, dropped MKV leases and divergent crop recipes. The picture and workflow review reports targeted close reading of its largest files. Detailed line-by-line inspection and independent rechecks remain open. The per-finding acceptance checks are in the corresponding `review-*/` reports beside the inventory.

On the optimized build the four decoded AAC cases met their peak ceilings and landed within 0.1 LU of target in 3.08 s overall. Two 24-second mono Social exports took 1.59 and 1.72 s with calibration, compared with 0.93 and 0.98 s on the earlier build. These timings cover a single fixture on Apple silicon. The four concurrent reader cases passed in 25.5 s. See `audio-timed-package-uhNtKu/`.

The full Swift run at that revision exercised 556 tests. One test still required the former error type for an occupied destination. The actual error carried errno EEXIST and the attempted URL. All 113 CLI scenarios passed. At `1e392ad`, the updated Swift regression passed in 0.546 s after the package built. It checks the collision type, path, errno and original movie bytes and identity. See `integrated-candidate-5153047-iPxgQc/` and `unify-collision-contract/media.log`.

The next full checkpoint at `f4ca4b6` passed all 556 Swift tests in 395.034 seconds and all 113 CLI scenarios. See `post-collision-suites-9Je3PZ/`. These runs precede the quality-sweep repairs.

A follow-up manual review inspected all 7,315 lines of the eight preset and LUT files at the pinned review baseline. Its 14 additional findings include a PP3 diagnostic that can terminate import and omitted highlight compression at zero exposure. The 63 coverage intervals and individual acceptance checks are in `manual-preset-detail/` under the review inventory. Repair and verification remain in progress.

The integrated package built with the delivery, publication, editor, persistence, Unify, audio and recipe fixes through `38697c1`. The first 21 recipe, legacy style and editor policy tests passed. Offline installer and build-wrapper checks exercised lock contention, interrupted upgrades, executable selection and packaging without the optional 33 MP RAW. See `quality-recipe-audio-build-R9tJNY/` and `quality-shared-build-pDQuzH/installer-check.log`.

The manual colour and roadmap audits closed their assigned reading ranges at the baseline: 4,904 lines across 11 render-related blobs and 6,315 lines across 22 planning blobs. All intervals matched the Git objects. The colour audit reported eight product findings and two incomplete pixel assertions. Their runtime qualification is pending. Five documentation inconsistencies and 16 future design findings are addressed in the planning files at `c0209ca` and `dbfe6e8`. These include faces visible only between detection samples and cross-process cache reclamation. Both apply to proposed features.

The integrated quality checks passed 92 fast policy tests, 14 media/pixel tests, 27 Generation tests, 13 reel tests, six media audio-routing tests, 14 audio lifecycle tests and four written-audio tests. All four new recipe CLI cases passed after fixing two fixture setup errors. The occupied-file, queue recovery, manifest-only Apple Log and 14 CLI Unify scenarios passed. See `quality-recipe-audio-build-R9tJNY/verification.log` and `recipe-cli-rerun.log`. Following the LUT merge, all 47 selected preset/CLF tests passed in 4.248 s at `fbb06b2`. See `quality-preset-integrated-YFnvii/fast2.log`.

At `8cec80a`, native tests confirmed the 13-tab tray and playback sequence (132 passes), the connected Generation composer and cost sheet (51 passes), and the Keep/Stop choices with process exit during active draft and export work (12 and 13 passes). Posted right-clicks opened the Style Layers and Text Layers row menus. A distinct library-tile locator is needed for the duplicate-style submenu. The slider drag and keyboard update remain unverified. Four sampled handle centres were white in the text window composite and coloured in the underlying Metal drawable. Unify card Undo and storyboard slider interaction still require native evidence. See `quality-native-retry-S8e0ze/`, including `text-corner-check.json`.

The independent F1–F16 recheck at `dbfe6e8` accepted the manifest-only Apple Log fix and the verified-publication recovery path. Release remains open for preserving a readable recipe on volumes without exclusive rename, cancelling tag inspection and named-file input, and proving installer staging ownership. It also identified a main-thread wait for a recipe lock, repeated plan validation for uncached posters, a draft left after a failed ledger write, and local scratch exhaustion affecting multiple destination volumes. See `independent-quality-publication-recheck/report.md`.

1. Independent Codex `gpt-6.2-astra` reviewers at high reasoning effort review all tracked code, including the app, core, CLI, vendored integration, tests, build scripts, installer and release tooling. Record the reviewed commit and coverage by path.
2. Run an architecture sweep for duplicated responsibilities, unnecessary complexity, unsuitable implementation choices and inconsistent contracts across modules. Run a detailed sweep for local duplication, correctness, error and cancellation handling, resource lifetime, performance and gaps in verification.
3. Record each finding with its location, impact and verification criterion. Implement every confirmed finding. Assign changes with UX or UI implications, including visual and audio behavior, to `claudeAgent` `claude-opus-5-5`. Assign all other implementation to Codex `gpt-6.2-sol` at high reasoning effort. Split mixed findings by responsibility.
4. Integrate the fixes, record the fixing commits and test evidence, and obtain fresh independent Astra high rechecks. Use Fable UX review with native app evidence for experience changes. Repeat review and repair for remaining findings, then run the final serial Swift suite, full CLI suite and packaged release checks on the candidate to be published.
