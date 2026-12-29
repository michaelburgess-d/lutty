# Parallel streams · 25 December 2026

**29 December 2026.** [v2.3.0 shipped on GitHub](roadmaps/v2.3.0.md). The v2.4.0 assignments below are next.

Four T3 threads each take one part of the [roadmap](README.md) in their own worktree. A coordinator thread assigns work, merges to `main` and watches the machine. Every stream manager and every delegate reads this file and [AGENTS.md](../AGENTS.md) first. Where the two differ, this file wins for these streams.

## After v2.3.0 · v2.4.0 assignments

Use the [release demonstrations](roadmaps/v2.4.0.md) in place of the December work queues. Each stream owns its tests, help and CLI support. Coordinate shared files before editing.

| Stream | Scenarios | Owns |
|---|---|---|
| Photographic quality | 24.1, 24.2, 24.5, 24.10, 24.15 | Local object reconstruction. RAW development, alignment, motion processing and SDR/HDR output. Supply a common renderer for imported and tethered frames. |
| Capture and Mac import | 24.4, 24.10, 24.13 | Spatial sessions and simulated camera acceptance. Sony control, transfers and paired Live Photo access on Mac. Hand off complete capture groups and timing. |
| Shoot and delivery | 24.3, 24.8, 24.9, 24.14, 24.16 | Coverage, masks, GLB and orbit viewer. Cull, burst controls, Style & Send, arrival drafts and Shared. Persist all contributing originals and edits. |
| Recording and protection | 24.11, 24.12, 24.17, 24.18 | Spatial CLI, privacy and experimental game presets. Chapters, advanced [Remove Regions](12-remove-regions-NEXT.md), recovery, Automation and end-to-end CLI replay. Check drafts against the same operations used in the app. |

Include the [v2.4 preservation checks](roadmaps/v2.4.0.md#preserve-inputs-for-v250) in these assignments. [Live spatial capture and Lutty Snap](roadmaps/v2.5.0.md) follow the Mac foundations.

## [M10–M16](roadmaps/v2.4.0-mac-studio.md)

Photographic quality owns M10 alignment and model quality. Capture and Mac import owns video, meshes and surveys. Shoot and delivery owns optimisation and publishing. Recording and protection owns scene interaction, privacy and replay. Coordinate shared workspace and release checks centrally.

## Earlier assignments · December backlog only

| Stream | Branch | Work, in order | Owns |
|---|---|---|---|
| **Shoot** | `stream/shoot` | [149](149-finish-shoot-NEXT.md) first version (Picks, Look, Share; optional Reel from existing Unify styles) → [153](153-linked-looks-NEXT.md) → [151](151-selective-colour-NEXT.md) | `LuttyApp/Finish`, `Camera`, `Cull*`, Styles and Picture panels, `ShotMatch*`, `LuttyUnify` |
| **Recording** | `stream/recording` | [140](140-volume-for-each-shot-NEXT.md) stages 1–3 → [21](21-clear-speech-NEXT.md) steps 1–2 → [141](141-edited-sources-and-sync-NEXT.md) "Fix sound first" → [178](178-finish-recording-NEXT.md) first delivery | `LuttyAudio`, `LuttyComposite`, `LuttyRecord`, `LuttyTimeline`, `TimelineEdits`, `Audio*` in Core and App, `Record` and Composite UI, audio code in `ProductionExport` |
| **Collections** | `stream/collections` | [179](179-make-collection-NEXT.md) first version → [Find Frames hand-off](frame-finder/implementation.md) → [180](180-book-proofs-NEXT.md) PDF proof → [143](143-shoot-search-NEXT.md) coverage and search across a collection | `LuttySemantic`, `LuttyApp/FrameFinder`, new collection code (its own module if that keeps builds small) |
| **Protect** | `stream/protect` | [99](99-robustness-performance-and-code-quality-pass-NEXT.md) "First work" (save, move, recover; then Inspect the delivered file) → [144](144-masks-and-portraits-NEXT.md) parts 1–2 → [142](142-automation-and-cli-NEXT.md) "Close the gaps" and open-project reads → [123](123-edit-snapshots-and-virtual-copies-NEXT.md) | `LuttyProject`, `LuttyWorkflow`, `SmartMask*`, `MaskTrackStore`, video and output code in `ProductionExport`, export jobs, `Workspace` save, open and relink |

Not in this round: the 30-minute recording check and the camera, drone and phone checks need the owner. Drift correction waits for that recording. 

**Scenario fixes come first** (25 December 2026). Numbers are from [what to fix first](scenarios/investigation.md):

| Stream | Fixes, in order |
|---|---|
| **Shoot** | 2 Copy for WhatsApp → 10 order by time taken → 12 Shared list → 14 Reels from whole Moments → 11 WhatsApp video, after the owner has tested the limit |
| **Recording** | 3 frozen screen → 4 remember the class setup → 5 no trouble in class → 6 cut a whole take → chapters for 15 |
| **Collections** | 7 iPhone photos, [Zoom advice](scenarios/investigation.md) in the teaching guide, then tutorials |
| **Protect** | 9 honest exports → 13 Drafts folder → 15 captions and Course Clip |

Don't merge 146 until a Reel can hold several shots from one recording, because that changes how Reels are saved.

**After the first list** (start these as soon as a delegate is free):

- **Shoot:** [92](92-personal-auto-NEXT.md) what is left → [146](146-intelligent-reels-NEXT.md)
- **Recording:** [154](154-teaching-annotations-NEXT.md) → [119](119-live-legibility-and-show-keys-NEXT.md)
- **Collections:** finish and merge what is written of [180](180-book-proofs-NEXT.md), [143](143-shoot-search-NEXT.md) and [121](121-lesson-to-clips-NEXT.md), and start no more film, frame or book work (owner, 25 December 2026). Then, side by side: **iPhone photos and clips into Lutty on the Mac** (write a short plan first; `lutty-cli` must reach Apple Photos too), and **tutorials and help** for the [core scenarios](scenarios/README.md#tutorials-and-help), only for what is already on `main`. Then the rest of [157](157-reusable-assets-NEXT.md).
- **Protect:** [20](20-captions-and-transcript-editing-NEXT.md) what is left, including saving captions as WebVTT and the transcript as Markdown (scenario S8) → [167](167-replace-a-passage-NEXT.md) → what is left of [123](123-edit-snapshots-and-virtual-copies-NEXT.md)

**Files everyone touches** (`Workspace.swift`, `WorkspaceView.swift`, `CommandPalette.swift`, `LuttyCLI.swift`, `WorkspaceHistory.swift`, `cli-parity.json`, `Package.swift`): add small local edits, put new code in new files, never reorganise. To change a file another stream owns in more than a few lines, message that stream's thread with the exact signature you need, then carry on with something else.

## Build the simplest version first

`DECISIONS.md` says to choose the simplest correct design, because Lutty has no users yet. The plans ask for far more. For a first version build saved project state, normal Undo, a plain CLI command and one bounded check.

**Leave out for now**, whatever the plan says: draft revisions and approval history (a simple Drafts folder is approved, see `DECISIONS.md` section 7), refusing or invalidating stale approvals, before/after proofs for every change, rules for redacting external manifests, comparing editions, MCP adapters, checkpoint and backup systems, benchmark shoots, labelled query sets and soak runs. Keep what protects against lost edits, overwritten files and wrong output.

## What the plans get wrong · checked 25 December 2026

- **140:** stage 0 is done. Transitions survive trims, and preview loudness includes them. The wait for the UX overhaul is over. Many audio and timeline files moved out of `LuttyCore`.
- **149:** Plan 188 (shipped, archived) is its first version: `LuttyApp/Finish`, `LuttyCore/Finish`, Cull piles, camera stars, RAW and JPEG pairs, crops around faces. Extend Style & Send. Don't build a second screen. What is left is matching by light and camera, carousel and Reel from the picks, and more than one destination.
- **99:** relinking already updates Reels and Composites (`LuttyProject/LibraryRelink.swift`), and copying media waits for files to load. Left: undoing a relink, relinking from Composite, interrupted and cancelled saves, and output inspection. Ignore its rules about older versions and format backups.
- **142:** shot grading, clearing the selection and clearing remembered Auto already work from the CLI. Some notes in `cli-parity.json` still say otherwise. Left: recording Composite scene and title edits, and reading an open project.
- **144:** an export already warns when a mask finds nothing at all (`MaskTrackStore.findsAnything`). Part 1 is only about masks missing for part of a clip.
- **123:** use `Sources/LuttyProject/` for storage, and `Sources/LuttyAppServices/MediaStackTile.swift`.
- **Find Frames:** the old `frame-finder/README.md` specification was archived. Use `lutty-cli help frames` and the code. Only "Planned hand-off to Collections" is still to build.

`Docs/DESIGN.md` lines 1–609 describe an early draft of the app. Don't rely on them, and search `Docs/CLI.md` rather than reading all of it.

## Who does what

- **Manager:** Claude Opus 5.6 medium on claude-100. It reads the code, decides the design, writes briefs, checks diffs, builds and commits. It makes small edits itself when a brief would take longer.
- **Implementation and research:** `delegate_task` to `antigravity_gemini_200` (gemini-200), model `gemini-4-neon`, `thought_level: high`. If it runs out of quota, use the same model on `antigravity` (gemini-80).
- **Code review:** the same model at `thought_level: xhigh`, once per milestone, on the whole milestone diff. One round of fixes, then merge.
- **UI design and UI review:** `delegate_task` to the configured Claude provider, model `claude-opus-5-6`, `effort: high`. One design brief before building a new surface, against `Docs/UX-CRITERIA.md` and `Docs/DESIGN-GUIDE.md`. Only for new or redesigned screens, one review of real screenshots. **Only the coordinator opens Lutty**, including the hidden `lutty_ui.py` copies, and only on a merged, tested build. It sends you the screenshots. Say in your report which screens you need.
- **If both Gemini accounts are out of quota, use Claude Opus 5.6 high** (`claude-opus-5-6`, `effort: high`) for writing and code review, so work never stops (owner, 25 December 2026). Keep it to one writer per stream, plus a review that is holding up a READY, because the managers share that account. Start new work on gemini-200 again as soon as it resets.

## Keep moving

- **Two delegates writing, always.** Each takes a different plan or stage, in its own worktree (`isolation: "worktree"`, based on your stream branch). They edit and commit on their own branch. They don't build, test or edit docs. When one finishes, start the next before you do anything else. Reviews come on top of these two.
- **The manager doesn't write features.** It writes briefs, merges finished branches, builds once for all of them, and fixes compile errors and small review findings. Anything over about 50 lines goes to a delegate.
- **Never idle.** While a delegate or build runs, write the next brief, read the next plan or check a diff. End your turn only when nothing else can be done until a delegate returns.
- **Decide, don't ask.** Take the plan's recommended choice, or the simplest one that fits `DECISIONS.md`, and note it in your report. Only a decision that is expensive to reverse goes to the coordinator, and work continues on something else meanwhile.
- **Plans can be out of date.** v2.2.0 already fixed some of what they describe. Check the code before building, and skip what is done.
- **Milestones are small:** something usable in roughly two to four hours, not the whole plan.

## Builds and tests

The Mac has 8 cores and 16 GB. `Scripts/dev` lets two builds or test runs go at a time across all worktrees and refuses to start below 20 GB free. "Waiting for a build slot" is normal, so do other work meanwhile.

- **Debug builds only.** Core work: `Scripts/dev build --profile core`. App work: `Scripts/dev build --profile dev`. Command line: `Scripts/dev build --config debug --target LuttyCLI`. They share their work with the tests. **Plain `Scripts/dev build` and `--profile complete` are release builds** and compile everything a second time, so leave those to the coordinator.
- Use the worktree's own `.build`. Never a second scratch path, and never `swift build` directly. Run builds in the background.
- **Batch the edits, then build once.** Read every error and fix them all before the next build. Two or three builds per batch is normal. Ten means you should stop and read the code.
- **Tests:** `Scripts/dev test all --filter '<Suites you touched>'` once per batch, and one CLI scenario with `Scripts/test_cli.py --tier full --match '<name>'`. Never the whole suite, media tier, full CLI tier, soak or benchmarks: the coordinator runs what is needed after merging. Kill a filtered run after 5 minutes.
- **Tests have a time limit, not a number limit** (owner, 25 December 2026). Write only tests that earn their place: see `AGENTS.md`. A new feature gets at most one CLI scenario.
- Before a milestone: `Scripts/dev check`.
- **Disk:** the coordinator clears build folders if space runs low. Remove exports, captures and temporary media as soon as you have looked at them.

## Merging

1. Commit on your branch as each batch works. Never push, and never touch `main` or another worktree.
2. At a milestone: review done, `git merge main` into your branch, app builds, focused tests and `Scripts/dev check` pass.
3. Send the coordinator thread one message: `READY TO MERGE: <branch> @ <sha>`, what a person can now do, the commands you ran and their results, choices you made, tests swapped, lines for `CHANGELOG.md`, `OPEN_ISSUES.md` and other shared docs, and anything unverified. Update only your own plan files yourself.
4. **Nothing is tested twice.** If your commit contains the current `main` and your checks ran on it, the coordinator takes it as it is and runs only parity and the CLI smoke tier. Otherwise, if it merges without conflicts and touches separate code, the coordinator builds once and runs a few tests where the two meet. So merge `main` just before your final checks.
5. **Start the next item straight away.** Don't wait for the merge. The coordinator merges that commit and tells you only if something broke or `main` moved in a way that matters to you.
