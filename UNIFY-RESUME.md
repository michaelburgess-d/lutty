# Resume the Unify video generator

Start with the recovered engine. The next implementation work is to expose it through four CLI commands and a macOS tab immediately before Batch. Both clients should turn the same ordered photos, videos and per-file edits into the same storyboard and one MP4.

## Starting point

The local branch `recovery/unify-core-20261203` contains commit `c07c9f1292201d0ae78eb8d9817c50a2b40c47ec` on base `85d5a35`. Its diff contains 11 files in `Sources/LuttyCore/Unify/` and two files in `Tests/LuttyCoreTests/`. It has an isolated checkout at `~/Library/Caches/lutty-unify-recovery-20261203`. The primary checkout also contained the same files as untracked work, alongside other active edits to the app, CLI and test harness. For integration in the primary checkout, compare those files with the recovery branch first. Preserve existing edits when modifying shared files.

To resume in a fresh checkout using the recovered commit:

```sh
git worktree add -b feature/unify ../lutty-unify c07c9f1292201d0ae78eb8d9817c50a2b40c47ec
cd ../lutty-unify
swift test --filter Unify
```

The original design and the exact core implementation brief are in the [parent conversation](../lutty-unify-recovery-20261203/unify-conversation.md) and [child conversation](../lutty-unify-recovery-20261203/core-conversation.md) on the recovery machine.

## Verified checkpoint on 4 December

In the isolated recovery checkout, all 32 Unify tests passed. The default full run exceeded a 45-second deadline. A process sample captured multiple media tests waiting in AVFoundation sample-buffer reads, including existing tests and the new Unify tests. Running `swift test --skip-build --no-parallel` explicitly passed all 114 tests in 17.716 seconds. Use that command as the repeatable baseline. As a separate integration check, compare a bounded default run against the release base under the same load to narrow down the parallel stall. [Recovery record and logs](../lutty-unify-recovery-20261203/README.md)

## Plan 1 — CLI and first end-to-end export

- [x] Declare `unify styles`, `unify plan`, `unify frame` and `unify run` in `Sources/LuttyCLI/Contract.swift`. Route them through the existing dispatcher. Use `UnifyStyle.allCases` for the eleven IDs, titles, icons and recipes so help and capabilities agree with the app.
- [x] Implement a common input path for plan, frame and run. Accept ordered media and the existing manifest conventions in `BatchInput`. Decode partial `UnifyOptions` JSON with its own decoder and validation. Resolve each file's workspace decision through `Decision.grade(library:)`, including imported LUTs and input profile. Keep the input array stable throughout preparation, frame extraction and export because segment indices refer back to it.
- [x] Call `Unify.prepare(_:options:progress:)` and return its Codable plan, including duration, warnings, tempo and segments. Export a still via `Unify.frame` and the existing image encoder. Run `Unify.render` to a new MP4, reporting the actual result, dimensions, duration and audio. Preserve the CLI's versioned JSON envelope and error conventions.
- [x] Document syntax and a runnable mixed-media example in `CLI.md`. Extend `Scripts/test_cli.py` or its full-suite scenarios. Cover ordered paths, a partial options file, invalid options, saved grades, frame extraction, an existing output, a render with audio and Beat Sync's fallback. Assert that the MP4 decodes and its dimensions and duration agree with the plan.

**Handoff:** record the exact successful plan, frame and run invocations with a small fixture. These become the app parity case.

**Plan 1 done (4 December).** `Sources/LuttyCLI/UnifyCommands.swift` implements the four commands. `unify` is also a `view page` and `ui screenshot --page` value, listed before `batch`. The app agent owns the UI-action and shortcut mapping in `UIActions.swift`. `python3 Scripts/cli_unify.py fixture DIR --cli PATH` builds the parity fixture. It contains `bright.png` with a saved 1:1 crop, `clip.mp4` with a 440 Hz tone, `dark.jpg` with saved Warm and a 120 BPM `click-120.wav`, plus `order.txt` and options for Night Vibe, Before / After and Beat Sync. The script runs `unify plan`, `frame --time 2` and `run` for each and records `commands.sh` and `results/*.json`. The reference plans are 9 s with four segments for Night Vibe, 5 s with three segments and the "2 items have no edits" warning for Before / After, and 7 s with three beat-synced segments at about 120 BPM for Beat Sync. All are 960×540 at 24 fps with audio. For parity, the app should produce the same plan from the same order, saved grades and options. The CLI scenarios run with `python3 Scripts/test_cli.py --suite full --match unify`.

## Plan 2 — App tab, storyboard and export

- [ ] Add Unify before Batch in `Page` and the utility tab list in `LuttyApp.swift`. Wire the page switch, empty-library navigation, playback handling, tab artwork, shortcut action and CLI UI-action mapping. Preserve existing shortcut bindings. Check tab selection with and without a current editor image.
- [ ] Build ordered multi-selection for photos alone, videos alone and mixed inputs. Snapshot each URL and its `resolvedGrade(for:)` on the workspace before launching analysis. Show a reorderable storyboard, total duration, per-segment timing and plan warnings. Invalidate stale previews when order, grades, soundtrack or options change.
- [ ] Populate the style grid from `UnifyStyle.allCases`. The eleven choices are Slideshow, Screensaver, Day Vibe, Night Vibe, Party Vibe, Cinematic, Memories, Noir, Highlights, Before / After and Beat Sync. Use the recipe defaults. Expose photo duration, full or capped clips, fixed or audio trim, target length, transition, motion, canvas, framing, frame rate, ordering, captions, cards, styling strength, saved edits and audio controls.
- [ ] Expose Before / After and Beat Sync as independent overrides as well as presets. Show the automatic enhancement warning for unedited comparison items. Show tempo or the fallback warning for missing or beatless music. Use the plan's beat and comparison data for the storyboard.
- [ ] Prepare away from the main actor. Generate thumbnails with `Unify.frame`. For half-size draft playback, prepare with draft options so the plan dimensions match the render. Export the final plan through the background jobs UI with progress, cancellation, error and reveal-in-Finder actions. Keep preview files separate from the user's destination. Rendering already stages and publishes the movie exclusively.

**Handoff:** open the real tab, arrange two items, change a vibe, inspect a frame, play a draft, cancel one export and finish another. Record the exact inputs, order, options and output.

## Plan 3 — Integration and acceptance

- [ ] Reconcile shared edits in `LuttyApp.swift`, `UIActions.swift`, `WorkspaceOperation.swift` and the CLI tests before integrating. Share the same source grades, options and core API between both clients. Establish parity using the CLI fixture, including a saved crop or look.
- [ ] Verify bright media becomes dark monochrome in Night Vibe, Before / After stays aligned through the wipe, Beat Sync follows a known click track and reports a useful fallback without one, and title/end cards and audio trim appear at the planned times. Check still-only, clip-only and mixed selections plus a cancelled export and a destination collision.
- [ ] Run `swift build`, `swift test`, and `python3 Scripts/test_cli.py --suite full`. The CLI suite needs the verified RAW fixture from `Scripts/fetch-samples.sh`, ffprobe and ffmpeg. Build the app with `Scripts/build-app.sh` and exercise the visible workflow. Record command exit codes, test counts and the manual result.
- [ ] At each handoff, save the code revision or diff, last completed check and first remaining action. If a full-suite run stalls, retain its unfiltered output and identify the unfinished test, then run that test alone with a deadline. Mark the full suite unresolved until there is a terminal result.

**Done when** both entry points produce a playable MP4 from the same mixed selection, their plans agree, the two added styles work through both entry points, and verification has a recorded outcome.
