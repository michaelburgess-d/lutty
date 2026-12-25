# Working on Lutty with agents

- **Owner decisions are in [`DECISIONS.md`](DECISIONS.md).** Read it before planning, coordinating or releasing. Record a new decision there, in the same commit as the work it affects, never in agent memory.
- **Open faults and untested work are in [`Docs/OPEN_ISSUES.md`](Docs/OPEN_ISSUES.md).** The four parallel threads also follow [`Plans/parallel-streams.md`](Plans/parallel-streams.md).
- **Lutty has no users yet.** Choose the simplest correct design. Write no migrations or compatibility code.
- **Some Macs have Apple's `sed`, `date` and `find`, not GNU's.** Write portable commands, or use Python.

## Build and test

Use `Scripts/dev` for everything. Never run `swift build` or `swift test` directly, and never pass `--scratch-path`. The script sets the right flags, locks the worktree, runs at most two builds at once on the Mac, refuses to start below 20 GB free, and stops hung tests. "Waiting for a build slot" is normal. Don't wait for a low load average.

```sh
Scripts/dev build --profile core     # LuttyCore, debug
Scripts/dev build --profile dev      # The app, debug: the everyday check
Scripts/dev check                    # Static checks, a few seconds
Scripts/dev test all --filter 'SuiteA|SuiteB'
Scripts/dev test --changed           # Tests affected by your changes
Scripts/dev test                     # The everyday tier
Scripts/dev test cli                 # Smoke tier of the command-line scenarios
Scripts/dev test cli --tier full --match '<name>'
Scripts/dev test parity              # App actions and commands agree
# Coordinator only
Scripts/dev build                    # RELEASE Lutty.app. Compiles everything a second time
Scripts/dev build --profile complete # Release app, lutty-cli and models
Scripts/dev test all
Scripts/dev test cli --tier full
Scripts/dev release shared --version vX.Y.Z
Scripts/dev release github vX.Y.Z
```

**Batch the work.** Read every file involved, make all the edits, build once, fix every error, then build again. Finish `LuttyCore` before the app and command line.

## Which tests to write

- **Write one for** lost work, a wrong picture or sound, a preview that differs from the export, privacy, money, and bugs that came back.
- **Don't write one for** default values, labels, simple JSON round trips, code that only passes values on, or anything the command-line scenarios prove.
- **Look for a home first.** Add a case (`@Test(arguments:)`) or a step to a test that covers the behaviour.
- **See it fail.** Break the code, check that the test catches it, then restore the code.
- **Never pass silently.** Use `.enabled(if:)` or `#require` when a sample or tool is missing.
- **Keep it fast.** Use tiny generated media, such as 64 × 36 pixels and one second. Give each suite a `.timeLimit`. Wait for events, never for a fixed time. Benchmarks and stress runs belong in `Scripts/`.
- **There is a time limit, not a number limit.** `Scripts/dev test` says when the everyday tier is over its limit. Then make slow tests faster, or move them to the media tier.

## Opening Lutty

**Only the coordinator opens Lutty,** hidden copies and UI benchmarks included, and only a finished, tested build. An unfinished copy once crashed twice on the owner's screen. Use [`Scripts/ui-capture`](Scripts/ui-capture/README.md), which never takes the focus. After a crash, fix the cause before opening it again. Everyone else checks with builds, tests and `lutty-cli`, and says so.

## Subagents

- **Brief them fully:** the goal, their files, what not to touch, the commands to run and what to report. Give each its own files, or its own worktree.
- **In a shared checkout** they don't commit, stash, reset or switch branches. In their own worktree they commit to their own branch.
- **They don't edit shared docs.** They list the lines needed, and the coordinator adds them.
- **They report** what is done, tested, skipped and unverified, and every file outside their own. Check a report against the code before passing it on.
- **Only the coordinator** merges to `main`, pushes and releases.

## What must stay true

- **Preview and export show the same picture and sound.**
- **Edits to media, timelines and projects** can be undone, are recorded by Automation where a recipe can hold them, and work from `lutty-cli`. Settings go through `lutty-cli settings`. Camera control, live streaming, exports and other actions that aren't edits need no Undo or Automation.
- **Living docs** are in `Docs/`, and plans for work not yet built are in [`Plans/`](Plans/README.md).
