# Resume Lutty development on the Mac mini

Use the `v0.7.0` tag as the release baseline and update from `origin/main` before assigning new work. The Mac mini checkout is `~/repo/lutty`. The SSH alias is `mjb.mini`. Both debug and release builds are now verified and pinned to `mjb.mini` (Apple silicon, 12 cores, 24 GiB of memory, CLT 27.2, Apple Swift 6.4.2.1.9, and SDK build `26B118`).

## Picking up the work

1. Read [AGENTS.md](../AGENTS.md) and the current [open issues](../OPEN_ISSUES.md), then pull `main` with a fast-forward. Leave the primary checkout clean and use a T3 worktree for each independent development batch.
2. Use the default `.build` folder in each worktree and `LUTTY_NATIVE_DEBUG=1` for debug builds. Coordinate separate builders on the mini, with four jobs per wrapper and tests serial within each suite. Start with two independent build slots and measure elapsed time and load. Keep one coordinator for the integrated suites, merges and releases.
3. The private handoff archive is in `~/repo/lutty-resume-v0.7.0` on the mini. Verify it with `shasum -a 256 -c SHA256SUMS` from that directory. `HANDOFF.txt` names the exact patch bases. Import archived commits or apply a patch to a separate worktree only when resuming its feature.

## Interface and command line

- Reset UI, scoped Collapse All and Expand All, picture anchoring, the smaller steady rail, and Help beside the shared preview are on main. Start with the live layout, tutorial, VoiceOver and fullscreen checks in [OPEN_ISSUES.md](../OPEN_ISSUES.md#sections-reset-ui-and-help).
- The owner approved the [UI foundation proposal](ui-foundation-proposal-NEXT.md) and moving AI Generation and Workflows into the inspector (plan 57 slice E) on 5 Dec 2026. Workstream F owns the app shell while it implements them.
- Crop and geometry CLI edits now have scoped persistent undo and redo. Pick up the remaining dry-run behavior and compound edit history in [CLI parity](95-cli-parity-pass.md). Schedule shared command registration and Workspace dispatch one owner at a time.

## Media and picture

- [Places](53-capture-metadata-and-clip-organisation-NEXT.md) now has app Settings/Media wiring, `LibrarySnapshot.placeNames` persistence, and explicit CLI (`media places [--resolve] [--clear]`, `--group place`, saved-place `--search`, `media info` `place`), with lookup off by default and only 3-decimal rounded coordinates sent on opt-in or `--resolve`. Live Apple lookups, saved names after restart/offline reuse, offline retry, and GUI/VoiceOver layout checks remain open. Stacks and trim ranges are later.
- [Personal Auto](92-personal-auto-LATER.md) now has camera-aware preference lookup in the app and CLI (`--camera-make` and `--camera-model` registration, metadata-backed `grade auto` / `auto bias save-from` / `auto bias update` dispatch, and camera-tagged fixture coverage on `main`), while retaining the offset on each edit. Check Styles and Settings live. Suggestions remain a separate step.
- [Per-shot picture](30-shot-detection-and-per-shot-grading.md) now has app-side manual per-shot Picture activation (`ShotPictureScopeHeader`, `PictureAdjustmentControls` `.shotDelta`, `WorkspaceShotGrading` coalesced drag/discrete reset, actor-safe snapped ownership across Single/Multi preview, capture, freeze/gaps, export, and timeline override pip) verified headlessly on `main`. Live GUI checks (Single/Multi stepping, drag/undo coalescing, inspector layout/tooltips, timeline pip contrast, VoiceOver/keyboard) remain open before enabling the CLI; Shot Auto, styles and transitions come later. (`~/repo/lutty-resume-v0.7.0/per-shot-app-partial.patch` stayed untouched on disk.)

## Audio and recording

- [Match Audio](22-match-audio.md) has the edited-PCM profiler, the solver, high-pass in the shared processing chain, read-only preview and atomic single-undo batch transaction, Batch (`batch.audio` / **Match Audio…**), Audio **Match to…** (`audio.match`, keeping the reference unchanged), fail-closed primary-track selection with explicit override, CLI (`audio profile`, `audio match`, `highPassHz` in recipes), and version 10 Automation set-level replay storing solved values without re-profiling, all verified with synthetic fast, media, and prototype CLI checks. Live listening, the speech fallback on real footage, non-unit mid-run preroll, and live GUI sheet inspection still need checks.
- [Capture](82-record.md) now has take manifests, sample-fed writers with embedded system audio muxing, recovery, deadline handling, the camera/microphone AVFoundation adapter (`RecordCaptureClock`, `RecordCaptureDevices`, `RecordAVCaptureAdapter`), the macOS 14+ ScreenCaptureKit adapter (`RecordScreenCaptureAdapter`), and the live multi-stream host-clock coordinator (`RecordLiveCaptureCoordinator`) verified by synthetic and media tests (`RecordScreenCaptureAdapterTests`, `RecordLiveCaptureSyncTests`). Follow with Composite handover and Record UI/CLI. Real-hardware ScreenCaptureKit targets, TCC permissions, mid-take target closure/disconnect, long-take clock drift, and recovery after sleep or abrupt process termination remain open.
- Unify stays with its owning workstream. Coordinate any shared playback, source selection or routing changes before touching its files.
