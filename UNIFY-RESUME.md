# Resume the Unify video generator

## Current release work

The v0.3.0 implementation and verification record is in [OPEN_ISSUES.md](OPEN_ISSUES.md). The sections below preserve the earlier recovery and closeout history. The original `lead/ux-fixes/` screenshots predate `d6c86bb`. The original playback checks observed player time and rate. Native pointer gestures, audio, panels and VoiceOver require separate evidence.

At the December 4 editor repair checkpoint, two fresh debug CLI processes and two fresh signed-release CLI processes produced identical canonical plans for Night Vibe, Before / After and Beat Sync. The frame at two seconds had identical decoded pixels between debug and release for all three styles. Source order, file paths, soundtrack and saved grades were held constant. See `debug-release-unify-parity.log` in the v0.3.0 verification backup. Native app-to-CLI parity is tracked separately.

Start with the recovered engine. The next implementation work is to expose it through four CLI commands and a macOS tab immediately before Batch. Both clients should turn the same ordered photos, videos and per-file edits into the same storyboard and one MP4.

## Starting point

The local branch `recovery/unify-core-20261203` contains commit `c07c9f1292201d0ae78eb8d9817c50a2b40c47ec` on base `85d5a35`. Its diff contains 11 files in `Sources/LuttyCore/Unify/` and two files in `Tests/LuttyCoreTests/`. It has an isolated checkout at `~/Library/Caches/lutty-unify-recovery-20261203`. The primary checkout also contained the same files as untracked work, alongside other active edits to the app, CLI and test harness. For integration in the primary checkout, compare those files with the recovery branch first. Preserve existing edits when modifying shared files.

The original recovery used these commands at the named commit. For current verification, follow AGENTS.md and run `Scripts/test.sh all --filter Unify` in the shared worktree.

```sh
git worktree add -b feature/unify ../lutty-unify c07c9f1292201d0ae78eb8d9817c50a2b40c47ec
cd ../lutty-unify
swift test --filter Unify
```

The original design and the exact core implementation brief are in the [parent conversation](../lutty-unify-recovery-20261203/unify-conversation.md) and [child conversation](../lutty-unify-recovery-20261203/core-conversation.md) on the recovery machine.

## Verified checkpoint on 4 December

In the isolated recovery checkout, all 32 Unify tests passed. The default full run exceeded a 45-second deadline. A process sample captured multiple media tests waiting in AVFoundation sample-buffer reads, including existing tests and the new Unify tests. Running `swift test --skip-build --no-parallel` explicitly passed all 114 tests in 17.716 seconds. That measurement used the test products already built at the recovery checkpoint. As a separate integration check, compare a bounded default run against the release base under the same load to narrow down the parallel stall. [Recovery record and logs](../lutty-unify-recovery-20261203/README.md)

## Plan 1 — CLI and first end-to-end export

- [x] Declare `unify styles`, `unify plan`, `unify frame` and `unify run` in `Sources/LuttyCLI/Contract.swift`. Route them through the existing dispatcher. Use `UnifyStyle.allCases` for the eleven IDs, titles, icons and recipes so help and capabilities agree with the app.
- [x] Implement a common input path for plan, frame and run. Accept ordered media and the existing manifest conventions in `BatchInput`. Decode partial `UnifyOptions` JSON with its own decoder and validation. Resolve each file's workspace decision through `Decision.grade(library:)`, including imported LUTs and input profile. Keep the input array stable throughout preparation, frame extraction and export because segment indices refer back to it.
- [x] Call `Unify.prepare(_:options:progress:)` and return its Codable plan, including duration, warnings, tempo and segments. Export a still via `Unify.frame` and the existing image encoder. Run `Unify.render` to a new MP4, reporting the actual result, dimensions, duration and audio. Preserve the CLI's versioned JSON envelope and error conventions.
- [x] Document syntax and a runnable mixed-media example in `CLI.md`. Extend `Scripts/test_cli.py` or its full-suite scenarios. Cover ordered paths, a partial options file, invalid options, saved grades, frame extraction, an existing output, a render with audio and Beat Sync's fallback. Assert that the MP4 decodes and its dimensions and duration agree with the plan.

**Handoff:** record the exact successful plan, frame and run invocations with a small fixture. These become the app parity case.

**Plan 1 done (4 December).** `Sources/LuttyCLI/UnifyCommands.swift` implements the four commands. `unify` is also a `view page` and `ui screenshot --page` value, listed before `batch`. The app agent owns the UI-action and shortcut mapping in `UIActions.swift`. `python3 Scripts/cli_unify.py fixture DIR --cli PATH` builds the parity fixture. It contains `bright.png` with a saved 1:1 crop, `clip.mp4` with a 440 Hz tone, `dark.jpg` with saved Warm and a 120 BPM `click-120.wav`, plus `order.txt` and options for Night Vibe, Before / After and Beat Sync. The script runs `unify plan`, `frame --time 2` and `run` for each and records `commands.sh` and `results/*.json`. The reference plans are 9 s with four segments for Night Vibe, 5 s with three segments and the "2 items have no edits" warning for Before / After, and 7 s with three beat-synced segments at about 120 BPM for Beat Sync. All are 960×540 at 24 fps with audio. For parity, the app should produce the same plan from the same order, saved grades and options. The CLI scenarios run with `python3 Scripts/test_cli.py --suite full --match unify`.

## Plan 2 — App tab, storyboard and export

- [x] Add Unify before Batch in `Page` and the utility tab list in `LuttyApp.swift`. Wire the page switch, empty-library navigation, playback handling, tab artwork, shortcut action and CLI UI-action mapping. Preserve existing shortcut bindings. Check tab selection with and without a current editor image.
- [x] Build ordered multi-selection for photos alone, videos alone and mixed inputs. Snapshot each URL and its `resolvedGrade(for:)` on the workspace before launching analysis. Show a reorderable storyboard, total duration, per-segment timing and plan warnings. Invalidate stale previews when order, grades, soundtrack or options change.
- [x] Populate the style grid from `UnifyStyle.allCases`. The eleven choices are Slideshow, Screensaver, Day Vibe, Night Vibe, Party Vibe, Cinematic, Memories, Noir, Highlights, Before / After and Beat Sync. Use the recipe defaults. Expose photo duration, full or capped clips, fixed or audio trim, target length, transition, motion, canvas, framing, frame rate, ordering, captions, cards, styling strength, saved edits and audio controls.
- [x] Expose Before / After and Beat Sync as independent overrides as well as presets. Show the automatic enhancement warning for unedited comparison items. Show tempo or the fallback warning for missing or beatless music. Use the plan's beat and comparison data for the storyboard.
- [x] Prepare away from the main actor. Generate thumbnails with `Unify.frame`. For half-size draft playback, prepare with draft options so the plan dimensions match the render. Export the final plan through the background jobs UI with progress, cancellation, error and reveal-in-Finder actions. Keep preview files separate from the user's destination. Rendering already stages and publishes the movie exclusively.

**Handoff:** open the real tab, arrange two items, change a vibe, inspect a frame, play a draft, cancel one export and finish another. Record the exact inputs, order, options and output.

## Plan 3 — Integration and acceptance

- [ ] Reconcile shared edits in `LuttyApp.swift`, `UIActions.swift`, `WorkspaceOperation.swift` and the CLI tests before integrating. Share the same source grades, options and core API between both clients. Establish parity using the CLI fixture, including a saved crop or look.
- [x] Verify bright media becomes dark monochrome in Night Vibe, Before / After stays aligned through the wipe, Beat Sync follows a known click track and reports a useful fallback without one, and title/end cards and audio trim appear at the planned times. Check still-only, clip-only and mixed selections plus a cancelled export and a destination collision.
- [x] Run `swift build`, `swift test`, and `python3 Scripts/test_cli.py --suite full`. The CLI suite needs the verified RAW fixture from `Scripts/fetch-samples.sh`, ffprobe and ffmpeg. Build the app with `Scripts/build-app.sh` and exercise the visible workflow. Record command exit codes, test counts and the manual result.
- [x] At each handoff, save the code revision or diff, last completed check and first remaining action. If a full-suite run stalls, retain its unfiltered output and identify the unfinished test, then run that test alone with a deadline. Mark the full suite unresolved until there is a terminal result.

**Done when** both entry points produce a playable MP4 from the same mixed selection, their plans agree, the two added styles work through both entry points, and verification has a recorded outcome.

## Integration verification on 4 December

The feature branch started at `069f574c5b8bccf14f0fc62fe897a3993ccf59a0`, which includes the recovered engine, viewer, picture geometry and log rendering. Engine hardening landed in `07b9d1a`, the CLI in `b39f4c2`, and the native tab in `46e5a53`.

The verification evidence on the development Mac is under `~/Library/Caches/lutty-unify-verification-069f574/`. Logs include the unfiltered command output. The CLI fixture generator records its invocations in `parity-fixture/commands.sh`.

| Checkpoint | Result |
| --- | --- |
| Native workflow | The disposable test build ran the real AppKit/SwiftUI window in an isolated capture session. In-process mouse events selected Unify with and without a current editor image, selected three media tiles, changed styles, and played a draft. The driver invoked the storyboard move/inspect actions and the export and cancel handlers. It verified playback advanced, cancellation left the destination empty, and a second export completed. See `lead-app-clicks.log` and `lead/clicks/`. |
| Storyboard parity | In order, `bright.png` (saved square crop), `clip.mp4`, `dark.jpg` (saved Warm look). The app and CLI produced equal complete full-resolution plan JSON for Before / After (120 frames), Beat Sync (168 frames, 120.1 BPM), and Night Vibe (216 frames). See `lead-parity-1.log`. |
| Mixed-media inspection | The full Night Vibe movie was 1920×1080 at 24 fps with audio. A separate Cinematic export used the bundled Sony flower RAW and Lavender stereo clip, with opening and end cards. FFmpeg decoded its 180 H.264 frames and stereo 48 kHz AAC. Both streams lasted 7.5 seconds. See `lead-nature.log`, `lead/nature-contact.jpg`, and `lead/nature-probe.json`. |
| Swift tests during integration | 245 passed explicitly serially with concurrent feature edits present (`test-full-serial-1.log`). Apple Swift 6.4 on this machine intermittently fails to discover TestingMacros when building tests. Passing `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` made the test target build. |
| Default concurrency investigation | Release reference `85d5a35` passed 82 tests in 11.5 s. The integrated default run exceeded 60 s under concurrent build load. Its unfiltered output and a process sample are in `lead-default-60-retry.log` and `lead-default-sample.txt`. The mixed log-clip test passed alone within 8 s. The two runs had different suite sizes and machine load. |

### Integrated checks before independent review

The integrated implementation includes `9b89783` (picture/audio parity) and `90ab5e2` (acceptance and documentation corrections). The CLI tests had three stale expectations present on `069f574`. The Instagram fixtures keep the source's 24 fps, and 8-bit black timeline-gap captures can contain pixel values of 1 from dithering. The corrected assertions pass on both revisions.

| Command | Terminal result |
| --- | --- |
| `swift test --scratch-path /tmp/lutty-unify-sol-build --jobs 4 --no-parallel -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib` | Exit 0, 246 tests passed in 346.334 s. See `lead-integrated-serial-plugin.log`. The focused runs passed 47 Unify tests and 25 audio tests. |
| `bash Scripts/fetch-samples.sh`; `python3 Scripts/test_cli.py --suite full --cli /tmp/lutty-unify-sol-build/debug/lutty-cli` | RAW checksum OK. Exit 0, 109 passed, 0 pending, 0 failed. See `lead-cli-acceptance-2.log`. |
| `bash Scripts/build-app.sh`; `codesign --verify --deep --strict dist/Lutty.app` | Both exited 0. The first build hit its 500 s deadline during SwiftPM lock contention. The retry completed packaging in `lead-release-app-2.log`. |
| `dist/lutty-cli --json ui screenshot "$evidence/lead/packaged-unify.png" --app dist/Lutty.app --page unify --file Samples/Extra/Sony-RX100V-Flower.ARW --backend content` | Exit 0. The release window displayed the Unify browser, inspector, style tiles and tab artwork. See `lead-packaged-ui.log`. |

Repeating the mouse-driven app test against the integrated sources produced the finished MP4 and a playing draft, and cancellation again left the destination empty (`lead-app-integrated.log`). The equal-settings Night Vibe movie contained 216 frames and 9 seconds of stereo audio in both clients. The second Beat Sync plan comparison found the same cut frames with a small difference in the raw tempo estimate (120.09837 vs 120.09685 BPM). That reproduction is retained in `lead-integrated-plans.log` for the polish pass.

The extended default-concurrency run exceeded 240 s. A process sample taken near the deadline captured both Beat Sync end-to-end tests and the existing loudness-normalization test inside AVFoundation sample reads (`lead-default-long-sample.txt`). All three passed in a bounded, explicitly serial filtered rerun (`lead-stalled-tests-isolated.log`). The default-parallel suite remains unresolved on this machine. The serial suite has a terminal passing result.

The release performance check used the default Slideshow recipe and a manifest of 20 distinct photo paths. It rendered 2,544 frames of 1920×1080 H.264, 84.8 s at 30 fps, in 57.39 s wall time during concurrent verification (`lead-slideshow-perf.log`). The recovery run's timing came from a different revision and machine load.

### Final polish and handoff

- `9a9757d` fixes the initial black preview, draft audio when switching to a frame, transient blank card text, and forward/end storyboard drops. The fresh Fable UX review found no blockers on those four fixes. Native window evidence verifies the first poster and the player pausing when a storyboard tile is clicked. Card editing and drag feedback were accepted from source. See `lead-ux-fixes-drive.log` and `lead/ux-fixes/`.
- `819db17` moves beat analysis to native-rate decode with streaming resampling and aligned FFT buffers. Nine focused beat, resampling and soundtrack tests passed. Repeating exact app/CLI parity on fresh binaries remains open.
- `d6c86bb` covers quit cleanup, exclusive publication, replacement authorization and early validation of soundtracks. Eight focused safety tests passed. The full serial and CLI counts above precede the final fixes.
- The feature integration includes main through `364673d`. The combined open-issues file retains main's build-speed priorities and lists outstanding native checks, final suite reruns, and the independent code recheck. See [OPEN_ISSUES.md](OPEN_ISSUES.md).

The coordinator built the combined main and Unify sources once with `swift build --jobs 4`. It exited 0 in 22.08 s (`merge-package.log`).
