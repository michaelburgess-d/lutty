# Robustness, Performance and Code Quality Pass

## First work on the merged app

**Built on 25 December 2026.** Relinking, from the app or CLI and in a Composite, is one step that can be undone. An interrupted relink finishes when the project next opens, and Save As can be cancelled. Every video and photo export is checked before it is delivered, with an optional full scan in Activity and as `export inspect`. Reel covers, GIF and WebP files are checked too. A file that is moved while its project is open keeps its edits, and Lutty follows it or offers to find it. Left: the Sony recovery checklist, which needs the camera, and items 1 and 3's checks in the real app.

Start these fixes now. The final audit below comes after the release features. Use the [current issues](../Docs/OPEN_ISSUES.md) as leads to reproduce against main, keeping confirmed defects separate from untested risks. Capture the build and fixture for each result.

### Save, move and recover a project

1. Exercise Save As with media during a folder scan and a copy. Capture a consistent manifest, edits and referenced Reel and Composite sources at one revision. Wait for the scan or explain the pending files. Stage, reopen and validate before replacing anything. Cancellation must leave the previous destination usable.
2. Reproduce moving a source used in a Reel and a Composite. Compare the app's `WorkspaceLibrary.applyRelink` with CLI relinking. Use a shared project operation to plan and commit a mapping of stable identities to verified files. Show ambiguous matches and collisions. Update bookmarks, marks, edits, Moments, History, every version and every composition reference together. Support undo and redo for a folder as one change. Refuse a stale plan. A different recording at the same path invalidates derived analysis.
3. Interrupt at each write boundary. Reopen, play and export both arrangements after moving the original folder offline. Verify source ranges and edits, beyond checking the missing-file list. Exercise a failed second mapping, a read-only project and a cancelled quit.
4. Run the [Sony recovery checklist](sony-a7c2/camera-checks.md). Preserve verified copies during cable loss, quit or sleep. Offer recovery for a changed camera setting only after checking device identity and its current value. Keep real hardware results separate from simulations.

### Inspect the delivered file

Extend existing preflight and job results. Keep warnings before encoding separate from evidence obtained by decoding the staged output. Provide quick checks for every job and an optional full scan. Use the resolved delivery plan as the expectation.

- **Quick** opens the file independently, checks dimensions, orientation, codec, colour tags, stream inventory, presentation start and end, and decodes the first and last expected pictures and audio where present. Account for edit lists, encoder priming, intended mutes, variable frame duration and still holds. Report sampled coverage.
- **Full** walks timestamps and decoded media with bounded memory. Compare joins and retimes against the source plan. Flag unexpected black, frozen or silent intervals with timecodes, measured loudness and true peaks. Compare against intentional gaps, title cards and fades. Include mask coverage findings from [144](144-masks-and-portraits-NEXT.md). A black frame alone is no proof of corruption.
- Block replacement on a failed structural check such as missing required audio or undecodable media. Preserve the old file and explain recovery. Treat content suspicions as reviewable warnings. Cancelling a full scan cannot mark a file verified. For destinations where staging is unavailable explain the checks that remain possible.
- Show **Inspect** in Jobs with a jump to the questionable interval. Expose the same findings via proposed `lutty-cli export inspect` JSON with check, severity, expected, actual, range, coverage and action. Omit paths and spoken text from diagnostics. Persist the report with the output revision so a later replacement cannot inherit a pass.

Extend existing CLI scenarios with a tiny known flash and tone, then deliberately drop a track, truncate a file and insert an unintended silent interval. The same check must accept an intentional pause. Check a cancelled scan, a failed replacement and app/CLI agreement. Run long scans as benchmarks. [141](141-edited-sources-and-sync-NEXT.md) owns playback equivalence and [142](142-automation-and-cli-NEXT.md) owns operation coverage.

## Final audit

Recheck build time, reliability and resource use after the selected features have landed. Revalidate the historical findings below before allocating work. Use [Plan 125](125-performance-overhaul-NEXT.md) for interaction budgets and [Plan 97](97-ui-polish-pass-NEXT.md) for the hands-on review.

## Entry conditions

- The feature plans chosen for the release are merged.
- Inventory the CLI, settings, interface and tutorial changes for this release.
- The full Swift suite and the CLI suite have each completed on `main` at least once.

## Part 1: Robustness

### Failure inventory

For each subsystem, list what can go wrong and what happens today. The pass covers at least:

| Area | Conditions to test |
|---|---|
| Files | Moved, renamed or deleted while open; read-only and network volumes; a full disk; very long paths; a folder of thousands of files |
| Media | Truncated or corrupt files; zero-length clips; variable frame rate; HLG, PQ and log; several audio tracks; rotated video; 8K; two-hour clips; unusual codecs |
| Imported styles | Malformed LUT, preset and CLF files; very large tables; hostile XML |
| Permissions | Camera, microphone, screen recording and Photos refused, or revoked while in use |
| Interruptions | Cancel at every stage; quit during export, render, recording and analysis; sleep and wake; a display or device unplugged |
| Resources | Low memory; low disk; thermal throttling; Low Power Mode |
| Concurrency | Two exports at once; analysis during playback; two app instances; the CLI and the app on the same library |
| Saved data | A damaged library; a library from an older version; a library from a newer version; relinked files |
| Network | Offline; slow; a failed model download or place lookup part-way |
| Long sessions | Hours of editing; hundreds of undo steps; a recording of an hour or more |

Each condition ends as one of: handled and tested, handled with a known limit that is documented, or a defect to fix.

### Known hazards already recorded

Historical leads from earlier audits, to recheck against the current build:

- media tests hang on AVFoundation sample reads when run in parallel, and the same blocking pattern may exist in production code;
- replacing an existing file on a volume without an atomic swap has a race;
- two app instances share draft folders;
- caches are not invalidated when a file changes on disk at the same path;
- the limiter caps sample peaks, not true peaks;
- Unify mixes every audio track of a clip (found on 4 December).

### Rules to enforce

- **No blocking reads on async or main-actor code.** Decoding runs on dedicated queues.
- **Every long operation is cancellable** and leaves nothing behind when cancelled.
- **Every write is staged and then published,** as Unify's export already is. A failure leaves the old file intact.
- **The library is never left half-written.** Saves are atomic; a backup is kept before a format change; an unreadable library is preserved, not overwritten.
- **Every error reaches the user in one form,** with the cause and a next step, and is logged without file paths.
- **Untrusted files are parsed defensively:** size limits, bounded recursion, no external entity loading.
- **External tools are called with argument arrays,** never through a shell.

### Tools

- **A corpus of bad media,** generated by script: truncated, zero-length, odd rates and layouts.
- **Fault injection:** a small disk image to fill, a file removed mid-export, a permission revoked.
- **Soak scripts** that export, render and scrub repeatedly and report failures and memory growth. These are scripts that print numbers, not tests.
- **Sanitiser runs** of the core tests for threading and memory errors, where the toolchain supports them.
- **The existing profiler,** which already logs gaps in the interface's run loop, to find hangs.
- **System diagnostics.** MetricKit for hang and crash reports gathered on the Mac itself, kept local and shown under Settings › Tools; signposts around decoding, rendering and export so Instruments can show where time goes.

## Part 2: Performance

### Measure first

Nothing is optimised until it has a number and a budget. The app already has `--profiling`, which writes timed events for layout, decoding, rendering and presentation, and `cache benchmark` in the CLI.

Stage 1 records a baseline on two machines: the development Mac (M2 Max with 64 GB) and an available lower-spec Apple silicon Mac. Intel is not supported, by the owner's decision of 4 December 2026. An 8 GB Mac is measured as well, to learn what to warn about, not to set budgets.

### Budgets

Proposed targets; stage 1 confirms which are realistic.

| Interaction | Budget |
|---|---|
| Launch to a usable window | 1 s |
| Open a folder of 500 files to first tiles | 1 s; all tiles 5 s |
| Select an item to first image | 150 ms for a cached item; 1 s for a RAW first open |
| Slider drag | Every frame within one display refresh |
| Style hover preview | 100 ms after the delay |
| Scrub a 1080p clip | Frame shown within 100 ms |
| Play 1080p, 4K and 10-bit HLG | No dropped frames at 1× |
| Switch tab | 100 ms |
| Undo | 50 ms |
| Export 1080p H.264 | Faster than real time |
| Unify draft of a one-minute film | 15 s |
| Composite preview with three sources | No dropped frames at 30 fps |
| Stream on air at 1080p while recording | No dropped frames |
| Analysis in the background | No effect on playback or slider frames |
| Idle | No CPU use after 2 s of inactivity |
| Memory | Stays flat over a one-hour soak |

### Suspects already recorded

- RAW first open took 3.76 s on one camera file.
- The picture trails audio by about one refresh.
- Reverse and fast playback use a seek loop.
- Long-clip planning in Unify runs on the main actor.
- A no-op build takes 20 s.

### Method

1. Measure against each budget and rank the misses by how often users meet them.
2. For each miss, find the cause with the profiler before changing anything.
3. Fix, re-measure, and record the before and after.
4. Add the measurement to a performance script so it can be repeated at each release.

Automated tests assert only on small, stable measurements. Timings on real media stay in scripts.

## Part 3: Code quality

### Structure

- Review the existing workspace extensions and module boundaries before proposing further file splits.
- **Split other files over about 1,000 lines** where they hold separable parts: `StyleCLF.swift`, `VideoExport.swift`, `StyleLUT.swift`, `StylePresets.swift`, `ProductionExport.swift`, `WorkspaceOperation.swift`.
- **One of each thing.** Find duplicated logic and give it one home: the export writer and audio mixer shared by Unify and Composite; envelope and loudness measurement; capture-date reading; cache keys.
- **Clear layers.** Core has no interface code; the app and the CLI both go through the same core entry points.
- **Names match the interface.** Where code says one thing and the screen another ("looks" and Styles), settle on one.

### Hygiene

- Intel support is removed: arm64-only builds, no x86 code paths or fallbacks, and the docs say Apple silicon only.
- No compiler warnings.
- No dead code, unused files or stale flags.
- Every `TODO` and `FIXME` is resolved or moved to `OPEN_ISSUES.md`.
- Public core types have a one-line description.
- One error type per module, with user-facing text in one place.
- Swift's strict concurrency checks pass without suppressions that lack a written reason.

### Tests

- The suite is split into fast, media and soak tiers with a time limit on every suite.
- Measure the fast tier against a one-minute goal using the wrapper’s CPU and serial media phases.
- No test is skipped without a recorded reason; no test is known to fail intermittently.
- Cover high-impact failures using small generated data within the 720-test limit.
- Check viewer and export parity in existing parameterised cases or CLI scenarios.

### Dependencies and licences

- A list of every bundled third-party component and model with its licence, and the notices shipped in the app.
- FFmpeg remains optional and user-installed.

### Security and privacy

- A list of every place the app uses the network, with what is sent.
- Keys are only in the Keychain or read from gopass; none are logged.
- Logs and diagnostics contain no file paths, filenames or text content, as the profiler already ensures.

## Deliverables

1. A findings list in `OPEN_ISSUES.md`, each with file and line, a severity and the fix.
2. The bad-media corpus, fault-injection and soak scripts, and the performance script.
3. A performance report: baseline, budget and result for each interaction on each machine.
4. The fixes.
5. A release checklist that repeats the key measurements.

**Every finding is fixed, or declined by the owner with a reason.** The list is put in order, not shortened.

## How the work is split

Following `AGENTS.md`:

1. **Snapshot** the starting point on a branch.
2. **Audit in parallel.** Research agents that do not build, one per area: file and data safety; media handling; concurrency and cancellation; error handling; performance suspects; structure and duplication; tests; security and privacy. Each reports findings with file and line.
3. **Independent second review** of the high-severity findings, given the code and not the first reviewer's conclusion.
4. **The coordinator checks each finding against the code** before it goes on the list.
5. **Structure first.** File splits are done alone, one module at a time, with no behaviour change, and verified by the full suite.
6. **Fix in batches by module,** at most two agents that compile at a time, each owning its files.
7. **Measure and soak** by the coordinator only: the full serial Swift suite, the full CLI suite, the soak scripts and the performance script.

## Verification

- The full Swift suite and CLI suite pass on `main`, and the fast tier passes in parallel.
- Every row in the failure inventory has a test, a documented limit, or a fix with a test.
- The soak scripts run for an hour with no failure and flat memory.
- Every budget is met, or the miss is recorded with its cause and accepted by the owner.
- A clean build has no warnings; build and incremental build times are recorded against a full debug build of 178 s and incremental builds of 15 to 45 s.
- No source file in the app or core is over the agreed size without a recorded reason.
- A project saved by this build reopens intact. Unsupported data is preserved without attempting migration.
- A person completes a hands-on checklist for what cannot be automated: quitting mid-work, permissions revoked, devices unplugged, sleep and wake.

## Stages

1. **Baseline:** full test runs, build times, performance numbers, and the failure inventory.
2. **Audit and findings.**
3. **Structure:** file splits and shared code, with no behaviour change.
4. **Robustness fixes,** highest severity first.
5. **Performance fixes,** largest user-facing miss first.
6. **Hygiene, tests and licences.**
7. **Soak, final measurements, and the release checklist.**

Size: **L**.

## Risks and open questions

- **It can grow without limit.** The inventory, the budgets and the findings list define the scope. New ideas found along the way go on the list and are sequenced.
- **Refactoring can break behaviour.** Structural changes are separate commits with no functional change, each verified by the full suite and the parity tests.
- **Budgets may be unrealistic on older Macs.** Stage 1 sets them from measurement; some may differ by machine.
- **Memory, not chip, is the likely limit.** The supported set is Apple silicon from M1 Pro up. The heavy features (several video streams, on-device models, 4K) are bounded by memory more than by generation, so the floor is better stated as 16 GB, with a warning on 8 GB Macs.
- **Agents cannot observe the running app.** Hangs, dropped frames and feel are measured by scripts and the profiler, and confirmed by a person.
- **Unify belongs to another thread.** Findings there are handed over, not fixed across the boundary.

## Automatic recovery for the three journeys

Include this in the first recovery work. Keep a bounded local history of consistent project checkpoints at significant commits, before bulk apply and before replacement. Reuse the project writer. Include shot and version references, approvals, layout choices, title and caption corrections, collection order, required local assets and any new replacement takes. Distinguish a project checkpoint from a backup of original media. Never prune the last verified copy during a failed save.

Offer **Recover a copy** with timestamp, task and a short change summary. Open beside the current project and flag unavailable originals. Honour explicit Don't Save and project removal. Do not resurrect discarded drafts on relaunch. Expose the same inspect and restore-to-new-path operations to the CLI. Make retention and location visible and bounded.

Interrupt a group treatment, a replacement recording and a book reorder. Restore each and check pins, audio, exact frame choices and the last approved output revision. Simulate disk-full and an offline source. Never replace the current project during inspection or recovery.
