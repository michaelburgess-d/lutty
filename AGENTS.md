# Working on Lutty with agents

Read this before starting work, and before starting subagents. It sets out how to build, test and split work without overloading the machine. The rules come from real failures: seven agents building at once took load to about 300 on 8 cores, single test runs hung for more than 10 minutes, and provider quotas ran out mid-task. Open verification items live in `Docs/OPEN_ISSUES.md`.

**Owner decisions live in [`DECISIONS.md`](DECISIONS.md).** That covers working agreements, release rules and architecture approvals. Read it before planning or orchestrating work. Record new owner decisions there, in the same commit as the work they affect. Never use per-agent memory files for them. The shell is bash with GNU userland first (`sed -i`, `date -d`, `find -printf`), so write GNU-style commands.

## Building and testing

For stable incremental debug builds on CLT 27.0, prefix the wrappers below with `LUTTY_NATIVE_DEBUG=1`. It selects the deprecated native SwiftPM backend for debug only. Keep the same selection throughout a development cycle. Release builds use Swift Build.

The repo builds with Command Line Tools and no Xcode. That needs one workaround: Swift Testing's macro plugin must be passed explicitly.

The wrappers pass the same four-job limit and Swift Testing plugin path to builds and tests. Changing compiler flags between commands can force SwiftPM to recompile unchanged targets. RNNoise weights ship as a separate compressed resource.

```sh
# Unified developer CLI (Plans 137–139; defaults in Scripts/lutty-dev.toml, local overrides in .lutty-dev.local.toml)
Scripts/dev build                       # Default `fast` profile: Lutty.app ONLY (no lutty-cli, ~5-6s incremental)
Scripts/dev build --profile complete    # Lutty.app + lutty-cli + Lutty_Models.bundle
Scripts/dev build --profile core        # LuttyCore library only
Scripts/dev check                       # All 8 static checkers in one shared-lexer pass (~1s)
Scripts/dev test                        # Default Swift `fast` tier (11 modular targets; never builds lutty-cli)
Scripts/dev test --changed              # Only build & run Swift test targets affected by git diff
Scripts/dev test all --filter 'GeometryTests|PictureControlsTests'
Scripts/dev test cli                    # Default `smoke` tier (13 scenarios, <5s, zero Samples/FFmpeg; builds lutty-cli on demand)
Scripts/dev test parity                 # Strict 323/323 CLI parity check
# Coordinator only
Scripts/dev test media
Scripts/dev test all
Scripts/dev test cli --tier full        # All headless CLI scenarios (parallel --jobs 4)
Scripts/dev release shared --version vX.Y.Z  # Locked atomic ~/Shared/lutty publish + auto verification
Scripts/dev release github vX.Y.Z       # Every test + atomic gh release create (Lutty.app only)
```

All build, static check, test, model, and release workflows go through `Scripts/dev` (`Scripts/lutty_dev/`).

- **Use the worktree's default `.build` folder.** Don't pass `--scratch-path` to a private folder. When two processes use the same `.build`, SwiftPM makes the second wait, which serialises builds for free. The build and test wrappers share a worktree lock. A private folder per agent forces a full 3–8 minute build for each one, all at the same time.
- **Cap `--jobs`.** `FLAGS` uses `--jobs 4` on this 8-core machine. Don't change it per command, because that changes the flag set too. Wait for other builds instead.
- **Build slots and disk.** `Scripts/dev` runs at most two builds or test runs at once across all worktrees on a Mac (`LUTTY_BUILD_SLOTS`), and refuses to start with less than 25 GB free (`LUTTY_MIN_FREE_GB`).
- **Run the whole suite serially.** Parallel runs can hang on AVFoundation reads; serial runs of the same tests finish in seconds. Unfiltered `Scripts/test.sh fast` automatically splits pure-CPU suites (parallel, phase 1) from AVFoundation/media/serial suites (serial, phase 2), and `LUTTY_SERIAL_TESTS=1` forces a single serial pass. Only the coordinator runs the whole suite or `Scripts/test_cli.py`.
- **Stop anything that runs too long.** Give up on a filtered test run after 5 minutes. A test using a full core for minutes is hung or doing too much: kill it, find the test, and bound it or move it to a script.
- **Don't wait for a low load average.** The build slots above already limit how much runs at once. Just start the build.
- **Rebuild only what changed.** Workspace code is split across Workspace.swift and its extensions in LuttyApp. Group related changes before rebuilding the app.

On the 12-core Mac mini, the coordinator can start with two independent four-job build slots in separate worktrees, with the default `.build` in each. Keep tests serial inside each suite and use measured load and completion times to adjust the slots. Build releases on any Mac whose Command Line Tools match an entry in `release_toolchains` in `Scripts/lutty-dev.toml`. `Scripts/dev doctor` reports whether this one does. [Development handoff](Plans/development-resume.md)

## Batching development

Compile and test cycles are the expensive part. Do more thinking and editing per cycle.

1. **Read, then plan the whole change.** Before compiling, read every file the change touches and decide the full edit set: signatures, call sites and tests.
2. **Make all related edits, then build once.** Don't build after each small edit. Group edits by module, and finish all `LuttyCore` work before moving to the app or CLI.
3. **Compile the smallest target that proves the change.** Use `swift build --target LuttyCore` for core work, a full build only when app or CLI code changed, and focused `--filter` tests last.
4. **Fix all compiler errors in one pass.** Read the whole error list, fix every error, then rebuild.
5. **Write tests that are small and bounded.**
   - Use tiny generated images and clips, such as 64×36 pixels and one second, rather than the bundled 1080p, 4K or RAW samples, unless the test needs real footage.
   - Give each suite a `.timeLimit`.
   - Use LUTTY_EXPORT_SOAK=1 with the media tier to opt into the repeated export test. Stress runs, accuracy sweeps and benchmarks belong in `Scripts/` and print numbers. They are not tests.
6. **Don't busy-wait.** If the build is broken by someone else's in-progress code, wait a few minutes before retrying. Don't loop rebuilds.

## Which tests to write

The owner cut the Swift tests from 2,995 to about 700, and 720 is the limit. Most of what went repeated another test or restated the code.

- **Write one for** lost work, a wrong picture or sound, a preview that differs from the export, privacy, money, and bugs that came back.
- **Don't write one for** default values, labels, simple JSON round trips, code that only passes values on, or anything the command-line scenarios already prove.
- **Look for a home first.** Add a case (`@Test(arguments:)`) or a step to the test that already covers the behaviour.
- **See it fail.** Break the code on purpose and check that the test catches it, then restore the code.
- **No silent passes.** A test must not return early, skip its check or compare something with itself. If a sample or tool is missing, use `.enabled(if:)` or `#require`.
- **No fixed waits.** Wait for the event itself, with a limit.

## Using subagents

Subagents are worth it for independent work: separate areas, separate files, or research and review that doesn't compile. They cost tokens, CPU and coordination time, so use as few as the work needs.

### Before starting any

- **Write a brief that stands alone.** The agent sees nothing else. Include:
  - the goal;
  - the files it owns;
  - what it must not touch;
  - the build and test commands from this file;
  - what to report.

  Point to reports and specs on disk rather than retyping them.
- **Give each agent its own files.** In a shared file, allow only small local edits in a named region. Never let two agents restructure the same file.
- **Snapshot before big parallel work.** Commit the starting point on a branch, or save `git diff` and the untracked files to a backup folder outside temp storage. Cancelled or failed agents leave edits behind, and you need a known baseline to separate them from earlier work.

### While they run

- **At most three agents that compile at a time, and usually two.** Research, review and planning agents that don't build can run alongside them.
- **One builder is often better.** When several agents' changes must compile together, let them edit and have one agent, or the coordinator, build and test once.
- **No git state changes from subagents.** No commit, stash, checkout, reset or add. Only the coordinator commits, and only when the owner asks.
- **No doc edits from subagents.** Each lists the doc changes it needs in its report, and the coordinator applies them once. This avoids conflicts in `README.md`, `Docs/README.md`, `Docs/DESIGN.md` and `Docs/CLI.md`.
- **No GUI.** Agents can't launch the app. Verify app changes by building the `LuttyApp` target, and say so in the report.

### When things go wrong

- **Interrupted work** — Check what changed against the original baseline and verify any partial edits before continuing.
- **CPU starvation:** stop the extra agents and kill their build processes. Their edits stay on disk; resume them later with a takeover brief, two at a time.
- **Stopping gracefully:** first ask the agents to wrap up: no new fixes, leave files compiling, report unfixed findings with file:line. If they keep working, stop them. Then build once yourself and record anything unverified in `OPEN_ISSUES.md`.

### Reports

Each agent's final message should give:
1. Each item as done and verified, fixed, newly implemented, or skipped (with the reason).
2. Every file edited, flagging edits outside its owned files.
3. User-visible behaviour changes.
4. Tests added, with the exact build and test commands and results.
5. Doc updates needed.

The coordinator checks reports against the code before relaying them, and records anything not done in `OPEN_ISSUES.md`.

## Repo conventions that matter to agents

- `main` is the integration branch. Do large efforts in a worktree under `.claude/worktrees/` on their own branch, and merge when done.
- Living documentation lives in `Docs/` (`Docs/README.md`, `Docs/CLI.md`, `Docs/CHANGELOG.md`, `Docs/DESIGN.md`, `Docs/DESIGN-GUIDE.md`, `Docs/OPEN_ISSUES.md`).
- Active plans for upcoming features are in `Plans/`, indexed in `Plans/README.md` (completed plans are archived locally in gitignored `Plans/archive/`).
- To see the app, use `Scripts/ui-capture/lutty_ui.py` (see its README). It screenshots a hidden, isolated Lutty instance with every tab, section, popover and menu, without taking focus or needing Screen Recording. Agents still can't click through the GUI any other way.
- Preview and export must render the same pixels. Anything a user commits must be undoable, recorded by Automation, and available from the CLI.
