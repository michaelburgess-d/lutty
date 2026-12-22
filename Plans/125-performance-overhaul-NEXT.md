# 125 · Performance overhaul

Experimental branch `experiment/perf-overhaul`. The aim is a clear speed-up in the app and in every `lutty-cli` capability, without changing what either produces.

## Rules

- A change counts only when `Scripts/benchmarks/benchmark_perf_suite.py ab` shows it. The suite alternates the old and new binaries, so both see the same machine load.
- Output must match the baseline. The suite compares results (or decoded frames, within the baseline's own run-to-run variation) and reports any mismatch.
- Preview and export keep rendering the same pixels. File locking, atomic writes, `fsync` and validation stay as they are.

## Targets

CLI targets are required speed-ups over the frozen baseline, one per workload, in [`Scripts/benchmarks/perf-targets.json`](../Scripts/benchmarks/perf-targets.json). They range from no regression (startup) to 5× (a transition late in a clip).

| App measure (`benchmark_ui_perf.py`) | Target |
|---|---|
| Launch to first layout | 1.0 s or less |
| CPU while idle | under 5 ms per second |
| Switching tabs, to layout | 100 ms or less |
| Selecting a file already prepared | 150 ms or less |
| Slider change on the main thread | within one display refresh |
| Timeline scrub | 100 ms or less |
| Undo | 50 ms or less |

## Work

1. Baseline and tools: corpus, CLI suite, UI benchmark.
2. Export and picture engine; audio and Unify; Composite; CLI, projects and caches; analysis; app state; viewer and loading.
3. Measure, fix what missed its target, repeat.
4. Correctness review, docs, and a record of anything not reached in `Docs/OPEN_ISSUES.md`.

## Results

To be filled in from the final A/B run.

## Merging with other branches

- **`experiment/sony-a7c2`, camera tags.** Its `tag(of:descriptions:)` and `record(_ tag:for:)` replace `record(_ descriptions:for:revision:)`. Keep this branch's larger limit, `reserve(_:)`, batch `seed(_:)` and concurrent `inspect(_:)`. Reads must keep the Sony freshness test (file revision, `SonyClipInfo.currentDetectorVersion`, and the sidecar's fingerprint when `usesSidecar` is true). The persisted tag cache's revision string must include `SonyClipInfo.currentDetectorVersion`, and a sidecar that arrives later must invalidate the persisted record. Then run `CameraLogDefaultsTests`, `SonyFilesTests` and `MediaMetadataTests`.
- **`experiment/ux-overhaul`, project saves.** Its "Don't Save" and Discard move the project to the Trash. Close the background project writer for that URL before `trashItem`. Check: edit, quit at once, choose Don't Save, relaunch, and confirm that the project hasn't come back.
- Whoever merges second also re-checks `WorkspaceLoading`, `VideoEditPanel`, `TimelineEditor`, `VideoFXControls`, `LuttyApp`, `WorkspaceView`, `WorkspaceProject` and `StreamWorkspace`.
