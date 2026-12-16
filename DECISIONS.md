# DECISIONS.md — owner decisions and working agreements

These are the owner's standing decisions for Lutty. Read this file before planning, orchestration or release work. `AGENTS.md` covers how to build and test.

- **This file replaces agent memory.** Record a new owner decision here, in the same commit as the work it affects. Don't keep decisions in per-agent memory files.
- **Newest wins.** When a decision changes, edit its entry in place and add the date.

## 1. Working agreements

- **Coordinator model (2026-12-05).** Parallel workstreams run as T3 threads, each on its own branch. A thread ends its turn with `READY TO MERGE: <branch> @ <sha>`. Only the coordinator merges to `main`, runs the integrated suites, pushes and releases. Keep the main chat to plain-English status.
- **Model routing (2026-12-05).** Development, including UI/UX, runs on Gemini 4 Neon (T3 Antigravity provider). Significant batches get a correctness review from the current reviewer model (Opus 5.5 xhigh, or Gemini 4 Neon `thought_level: xhigh` when Opus is out of quota). Don't review every batch.
- **Expert reviews at milestones.** When a major milestone lands with several workstreams merged, run two big-picture reviews with Gemini 4 Neon `thought_level: xhigh`:
  - a **domain expert** (video, colour, audio, ML, macOS media)
  - an **engineering expert**

  They look for features built without expert technique, inferior implementations and missing big-picture issues. Feed the findings back to the owning workstreams as work items, and record any left unaddressed in `Docs/OPEN_ISSUES.md`. Batch these at milestones, not per merge.
- **Releases go only to the network share.** Publish to `~/Shared/lutty`, the SMB share named `Shared` (`smb://<dev-mac>/Shared` → `lutty`; check with `sharing -l`), using `Scripts/dev release shared vX.Y.Z`. Never publish to `/Users/Shared/Lutty` or to `~mjburgess/Public`. GitHub releases go through `Scripts/dev release github`.

## 2. Architecture approvals (2026-12-05)

1. **`SettingsRegistry` Stage 2** (Plan 96): approved. It is typed and built from the existing `LuttySettings` fields, the standalone `UserDefaults`/`@AppStorage` keys and the unambiguous candidates, with CLI `settings` commands. The open questions stay open as additive descriptors.
2. **`LibraryStore` v2** (SQLite WAL, `PRAGMA user_version = 2`, refuses files that require unknown capabilities, `parent_dir`-indexed tables, folder-scoped loads, dirty-row `saveMutations`): approved, in `LuttyCore`.
3. **`Package.swift` target split** into AppKit, CLIKit, ML and Record targets in one coordinated freeze window: approved and done.
4. **Core Image kernels → `.metallib`** (Option A): approved, **not yet done**.
   - Compile the CIKL kernels with Apple's Metal Toolchain (`xcrun metal -fcikernel` / `metallib -cikernel`) into a bundled `LuttyKernels.metallib`.
   - Verify pixel-for-pixel against `ColourRenderBoundaryTests`.
   - Then remove the `-DCI_SILENCE_GL_DEPRECATION` unsafe flag.
   - The Metal Toolchain must be installed on the dev and release Macs when this starts.

## 3. Development machines (2026-12-10)

- **Machines:**
  - **mac00** (`ssh mac00`, M2 Max, 64 GB) is the dev Mac.
  - **mjb.mini** (`ssh mjb.mini`) is the previous one.
  - Each Mac serves its own `~/Shared` over SMB.
- **Default userland is bash + GNU.** On mac00, every shell, and every agent started by T3, gets GNU `sed`, `find`, `date` and the rest first, through `~/.config/shell/env.sh`. Write GNU-style commands. Scripts that need BSD behaviour call `/usr/bin/<tool>` by absolute path. Homebrew `libtool` is deliberately not on PATH.
- **T3 runs as a system LaunchDaemon** (`/Library/LaunchDaemons/local.t3code.remote.plist`), wrapped in `launchctl asuser <uid> sudo -u remote`. In the plain system session, Codex breaks ("Failed to synchronize managed preferences", network blocked). Don't run `t3 service install`. Restart with `sudo launchctl kickstart -k system/local.t3code.remote`.
- **Agent accounts** (T3 provider display names): claude-200, claude-100, codex-100, gemini-200 and gemini-80. Each Antigravity instance keeps its own login inside T3 (sign in from T3 Settings), so don't build HOME-shadowing wrappers for T3.

## 4. Find Frames (2026-12-16)

The owner requested implementation of Find Frames across Lutty and `lutty-cli`, including intelligent selection. Provide a single discoverable help command that an agent can use independently. Keep integration in Lutty. The corrected CLI name is `lutty-cli`. Astra 6.3 subagents are authorised for Find Frames development if needed.

Support a single still, a sequence of actual video frames and samples across an interval. The owner requested a compact translucent label in the top right, sized to its film title and whole-second clock. Place larger italic grey subtitles at the bottom centre with a black outline and no background bar. Both fonts are independently selectable. Retain exact presentation timestamps for replay.

The owner requested independent per-film photographic treatment and an optional second look across a book, with reversible overrides. Match SDR source brightness for new Find Frames extractions, retain managed sRGB replay for old plans, and apply credits after both looks. Keep clean masters available for grading proofs.
