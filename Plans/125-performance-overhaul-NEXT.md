# 125 · Performance overhaul

The original performance branch merged for v2.1.0. Start with the [next pass on the merged interface](#next-pass-on-the-merged-interface). The earlier targets and results below are the baseline.

## Rules

- A change counts only when `Scripts/benchmarks/benchmark_perf_suite.py ab` shows it. The suite alternates the old and new binaries, so both see the same machine load.
- Output must match the baseline. The suite compares results (or decoded frames, within the baseline's own run-to-run variation) and reports any mismatch.
- Preview and export keep rendering the same pixels. File locking, atomic writes, `fsync` and validation stay as they are.

## Targets

CLI targets are required speed-ups over the frozen baseline, one per workload, in [`Scripts/benchmarks/perf-targets.json`](../Scripts/benchmarks/perf-targets.json). They range from no regression (startup) to 5× (a transition late in a clip).

| App measure (`benchmark_ui_perf.py`) | Target |
|---|---|
| Launch to first layout | 0.5 s or less |
| Main-thread stall during launch | 250 ms or less |
| CPU while idle | under 5 ms per second |
| Switching tabs, to layout | 45 ms median, none over 100 ms |
| Selecting a file | 150 ms or less |
| Main thread busy during a slider drag | 20% or less |
| Main thread busy while scrubbing | 30% or less |
| Timeline scrub, to picture | 100 ms or less |
| Undo | 50 ms or less |

## Work

1. Baseline and tools: corpus, CLI suite, UI benchmark.
2. Export and picture engine; audio and Unify; Composite; CLI, projects and caches; analysis; app state; viewer and loading.
3. Measure, fix what missed its target, repeat.
4. Correctness review, docs, and a record of anything not reached in `Docs/OPEN_ISSUES.md`.

## Results on the merged build (v2.1.0)

Release builds on the same Mac, 22 December 2026, 19:32 to 20:28, with nothing else building during the timed runs. These replace the earlier figures below.

### CLI

13 of 39 targets met. Old is `59dd486`, new is `955cd58`.

| Workload | Old | New | Speed | Target | Met |
|---|---|---|---|---|---|
| `cli.startup.help` | 8 ms | 8 ms | 1.00× | 0.95× | yes |
| `cli.startup.usage-error` | 11 ms | 11 ms | 0.99× | 0.95× | yes |
| `cli.capabilities` | 178 ms | 29 ms | 6.13× | 3× | yes |
| `cli.settings.list` | 11 ms | 11 ms | 0.97× | 0.95× | yes |
| `library.open-1000` | 71 ms | 40 ms | 1.78× | 1.5× | yes |
| `library.list-1000` | 224 ms | 99 ms | 2.26× | 3× | |
| `library.edit-20-commands` | 473 ms | 346 ms | 1.37× | 1.6× | |
| `project.add-1000` | 258 ms | 122 ms | 2.12× | 2× | yes |
| `project.info-1000` | 100 ms | 57 ms | 1.78× | 2× | |
| `project.list-200-videos` | 95 ms | 37 ms | 2.58× | 3× | |
| `project.mark-with-40-styles` | 77 ms | 19 ms | 4.05× | 3× | yes |
| `still.frame-24mp` | 879 ms | 884 ms | 0.99× | 1.5× | |
| `still.frame-raw` | 1.07 s | 1.07 s | 1.00× | 1.3× | |
| `still.preview-render` | 186 ms | 179 ms | 1.04× | 1.3× | |
| `still.style-thumbnails` | 294 ms | 327 ms | 0.90× | 2× | |
| `still.batch-export-24x24mp` | 1.53 s | 1.29 s | 1.19× | 1.5× | |
| `still.queue-300-tiny` | 10.31 s | 1.10 s | 9.37× | 4× | yes |
| `still.retouched-render` | 528 ms | 395 ms | 1.34× | 2× | |
| `video.export-1080p-60s` | 9.63 s | 9.63 s | 1.00× | 1.5× | |
| `video.export-1080p-12s-edited` | 2.44 s | 2.30 s | 1.06× | 1.4× | |
| `video.export-12s-clean-audio` | 3.25 s | 2.91 s | 1.12× | 1.6× | |
| `video.export-12s-retouched` | 8.59 s | 3.13 s | 2.74× | 3.5× | |
| `video.export-far-transition` | 7.33 s | 1.68 s | 4.37× | 5× | |
| `video.export-4k10-10s` | 5.96 s | 5.95 s | 1.00× | 1.3× | |
| `video.frame-grab` | 234 ms | 234 ms | 1.00× | 1.3× | |
| `video.frames-extract-24` | 2.65 s | 1.04 s | 2.55× | 1.8× | yes |
| `analysis.shots-60s` | 3.56 s | 2.81 s | 1.27× | 2× | |
| `analysis.moments-60s` | 4.95 s | 3.21 s | 1.54× | 2× | |
| `analysis.cull-120` | 1.77 s | 1.48 s | 1.20× | 1.5× | |
| `analysis.stabilise-8s` | 1.51 s | 914 ms | 1.65× | 1.5× | yes |
| `audio.waveform-60s` | 168 ms | 169 ms | 1.00× | 1.3× | |
| `audio.profile-60s` | 262 ms | 170 ms | 1.54× | 1.3× | yes |
| `analysis.depth-8s` | 32.99 s | 26.91 s | 1.23× | 1.6× | |
| `analysis.mask-subject-8s` | 12.42 s | 7.01 s | 1.77× | 1.6× | yes |
| `unify.plan` | 627 ms | 406 ms | 1.54× | 1.8× | |
| `unify.run` | 7.36 s | 7.03 s | 1.05× | 1.8× | |
| `composite.run-12s` | 2.04 s | 2.01 s | 1.02× | 1.5× | |
| `composite.run-styled-60s` | 12.00 s | 8.90 s | 1.35× | 2.5× | |
| `composite.frame-late` | 2.44 s | 391 ms | 6.23× | 4× | yes |

### App

Mean of two runs each. "Performance branch" is `80bcbea`, before the new design was merged.

| Measure | v2.0.0 | Performance branch | v2.1.0 |
|---|---|---|---|
| Launch to first layout | 565 ms | 662 ms | 694 ms |
| Launch to first picture | 706 ms | 807 ms | 910 ms |
| Tab switch, median | 70 ms | 66 ms | 107 ms |
| Main thread busy, slider drag | 78 % | 55 % | 69 % |
| Main thread busy, scrubbing | 76 % | 75 % | 72 % |
| Memory | 170 MB | 179 MB | 322 MB |

- The new design uses up most of what the performance work gained in the app. Slider drags are still slightly freer than in v2.0.0.
- The tab figure overstates what a click costs. The benchmark presses tabs through accessibility. Profiles of Looks show 68 ms more per press than the performance branch: 29 ms finding the focused control and 13 ms updating the accessibility tree, both only for accessibility clients, and 25 ms building and laying out fuller panels.
- Memory includes that RAW photo, which only the v2.1.0 runs opened. File selection can't be compared for the same reason. The benchmark finds the bundled RAW photo in v2.1.0 but not in the earlier builds. The same videos load in about 110 to 140 ms, against 77 to 98 ms on the performance branch.

### Output

23 cases against v2.0.0: 21 bit-exact. `video.optical-flow-slow` also varies between two runs of the old build. `video.audio-voice` (Normalise with Isolate Voice) differs. On speech the level is the same and the difference is 50 dB below the voice. Either setting alone is bit-exact.

## Results before merging

Baseline `59dd486` against `585f3de`, both release builds on an 8-core M3 with 16 GB. Other work was running on the Mac, so treat differences under about 10% as noise. The coordinator repeats both suites on the merged build before the release.

### CLI

One A/B run on 22 December 2026, finished at 14:31. Another build was running from about 14:20, so the last workloads in the run are the least certain. 12 of 39 targets were met. Reasons for the misses are in `Docs/OPEN_ISSUES.md`.

Targets met:

| Workload | Before | After | Speed | Target |
|---|---|---|---|---|
| `cli.startup.help` | 23 ms | 22 ms | 1.07× | 0.95× |
| `cli.startup.usage-error` | 25 ms | 26 ms | 0.97× | 0.95× |
| `cli.capabilities` | 306 ms | 56 ms | 5.47× | 3× |
| `cli.settings.list` | 27 ms | 26 ms | 1.05× | 0.95× |
| `library.open-1000` | 140 ms | 84 ms | 1.66× | 1.5× |
| `project.mark-with-40-styles` | 93 ms | 22 ms | 4.27× | 3× |
| `still.queue-300-tiny` | 16.6 s | 1.94 s | 8.56× | 4× |
| `video.export-far-transition` | 9.86 s | 1.88 s | 5.26× | 5× |
| `video.frames-extract-24` | 2.62 s | 1.14 s | 2.30× | 1.8× |
| `audio.profile-60s` | 458 ms | 321 ms | 1.43× | 1.3× |
| `analysis.mask-subject-8s` | 15.6 s | 9.00 s | 1.74× | 1.6× |
| `composite.frame-late` | 2.46 s | 611 ms | 4.02× | 4× |

Targets missed:

| Workload | Before | After | Speed | Target |
|---|---|---|---|---|
| `library.list-1000` | 489 ms | 238 ms | 2.06× | 3× |
| `library.edit-20-commands` | 908 ms | 660 ms | 1.38× | 1.6× |
| `project.add-1000` | 455 ms | 303 ms | 1.50× | 2× |
| `project.info-1000` | 179 ms | 92 ms | 1.94× | 2× |
| `project.list-200-videos` | 131 ms | 47 ms | 2.77× | 3× |
| `still.frame-24mp` | 983 ms | 986 ms | 1.00× | 1.5× |
| `still.frame-raw` | 1.51 s | 1.70 s | 0.89× | 1.3× |
| `still.preview-render` | 311 ms | 306 ms | 1.02× | 1.3× |
| `still.style-thumbnails` | 546 ms | 577 ms | 0.95× | 2× |
| `still.batch-export-24x24mp` | 2.10 s | 1.58 s | 1.32× | 1.5× |
| `still.retouched-render` | 1.77 s | 1.17 s | 1.51× | 2× |
| `video.export-1080p-60s` | 9.61 s | 9.80 s | 0.98× | 1.5× |
| `video.export-1080p-12s-edited` | 2.47 s | 2.30 s | 1.07× | 1.4× |
| `video.export-12s-clean-audio` | 3.76 s | 3.19 s | 1.18× | 1.6× |
| `video.export-12s-retouched` | 14.8 s | 9.09 s | 1.63× | 3.5× |
| `video.export-4k10-10s` | 6.19 s | 6.45 s | 0.96× | 1.3× |
| `video.frame-grab` | 273 ms | 277 ms | 0.99× | 1.3× |
| `analysis.shots-60s` | 5.49 s | 5.42 s | 1.01× | 2× |
| `analysis.moments-60s` | 4.80 s | 3.32 s | 1.45× | 2× |
| `analysis.cull-120` | 3.02 s | 2.39 s | 1.26× | 1.5× |
| `analysis.stabilise-8s` | 2.42 s | 2.03 s | 1.19× | 1.5× |
| `audio.waveform-60s` | 239 ms | 236 ms | 1.01× | 1.3× |
| `analysis.depth-8s` | 63.8 s | 40.9 s | 1.56× | 1.6× |
| `unify.plan` | 768 ms | 481 ms | 1.60× | 1.8× |
| `unify.run` | 8.32 s | 7.83 s | 1.06× | 1.8× |
| `composite.run-12s` | 3.97 s | 4.27 s | 0.93× | 1.5× |
| `composite.run-styled-60s` | 25.0 s | 20.2 s | 1.24× | 2.5× |

### App

Four old/new pairs with the example project, 16:03 to 16:16 on 22 December 2026. Values are the median of the four runs, with the first pair in brackets because it was the only one taken on a quiet machine (load 2 to 3).

| Measure | Before | After | Target | |
|---|---|---|---|---|
| Launch to first layout | 827 ms (623) | 651 ms (631) | 500 ms | missed; no gain on a quiet machine |
| Main-thread stall during launch | 549 ms (601) | 430 ms (239) | 250 ms | met only on a quiet machine |
| Idle CPU, per second | 4 ms (5) | 4 ms (5) | under 5 ms | borderline; unchanged |
| Tab switch, median | 99 ms (73) | 89 ms (64) | 45 ms | missed |
| Selecting a file | 142 ms (134) | 168 ms (135) | 150 ms | met when quiet; unchanged |
| Main thread busy, slider drag | 60% (72%) | 41% (41%) | 20% | missed, improved |
| Main thread busy, scrubbing | 62% (52%) | 35% (34%) | 30% | narrowly missed, improved |
| Scrub to picture | 34 ms (34) | 40 ms (23) | 100 ms | met before and after |
| Undo | not measured | not measured | 50 ms | unknown |

With 1,000 photos (two pairs, 16:18 to 16:25, load 5 to 8), the main thread was busy for 43% of a slider drag instead of 71%, and a tab switch took 167 ms instead of 205 ms. Launch, selection and memory showed no dependable change.

Slider figures from before 16:03 understate the new build. Synthetic drags didn't report the mouse button as held, so the app treated each one as finished. `LuttyUICapture.m` now reports it.

### Output

`compare_outputs.py` covers 23 cases. 21 are bit-exact, `video.audio-voice` is within one 24-bit audio step, and `video.optical-flow-slow` varies between two runs of the old build as well. The A/B run flagged `composite.run-styled-60s`. Nine lossless frames across that Composite are bit-exact, and across two exports from each build, old against new differs no more than old against old (median 45.2 and 45.5 dB against 45.4 dB). The flag was encoder variation.

### Commands

```sh
python3 Scripts/benchmarks/benchmark_perf_suite.py ab --before .build/perf-baseline/lutty-cli --after NEW/lutty-cli --out OUT --targets Scripts/benchmarks/perf-targets.json
python3 Scripts/benchmarks/compare_outputs.py --before .build/perf-baseline/lutty-cli --after NEW/lutty-cli
python3 Scripts/benchmarks/benchmark_ui_perf.py --app NEW/Lutty.app --out ui.json --runs 3 [--library .build/perf-corpus/Library1000.luttyproj]
```

## Merging with other branches

- **`experiment/sony-a7c2`, camera tags.** Its `tag(of:descriptions:)` and `record(_ tag:for:)` replace `record(_ descriptions:for:revision:)`. Keep this branch's larger limit, `reserve(_:)`, batch `seed(_:)` and concurrent `inspect(_:)`. Reads must keep the Sony freshness test (file revision, `SonyClipInfo.currentDetectorVersion`, and the sidecar's fingerprint when `usesSidecar` is true). The persisted tag cache's revision string must include `SonyClipInfo.currentDetectorVersion`, and a sidecar that arrives later must invalidate the persisted record. Then run `CameraLogDefaultsTests`, `SonyFilesTests` and `MediaMetadataTests`.
- **`experiment/ux-overhaul`, project saves.** Its "Don't Save" and Discard move the project to the Trash. Close the background project writer for that URL before `trashItem`. Check: edit, quit at once, choose Don't Save, relaunch, and confirm that the project hasn't come back.
- Whoever merges second also re-checks `WorkspaceLoading`, `VideoEditPanel`, `TimelineEditor`, `VideoFXControls`, `LuttyApp`, `WorkspaceView`, `WorkspaceProject` and `StreamWorkspace`.

## Next pass on the merged interface

Use the v2.1.0 results above. Repeat the same media on both builds, including the same RAW file. Keep accessibility measurements and ordinary interaction timings separate. Record median and p95 time to first picture and final grade, dropped frames, main-thread time, peak memory and cache bytes for cold and warm runs. Retain the targets at the top of this plan.

1. Profile repeated construction in `WorkspaceTray.toolsRow` and layout in `InspectorColumnLayout`. Isolate high-frequency playhead and slider changes from unrelated panels. Reuse recent inspector state with bounded eviction. Check focus and VoiceOver as well as time.
2. Show an embedded RAW preview labelled as provisional, then replace it with the graded frame for the same selection and revision. Prefetch adjacent items in navigation order. Cancel stale tasks and cap memory. Never show the previous selection as the new one.
3. Use adaptive preview resolution during drags. Prioritise the visible frame and sound over thumbnails, indexing and model work. On release or pause, refine to the delivery transform and exact time. Scopes and saved frames request the accurate result.
4. Offer automatic proxies only for sources measured to miss playback budgets. Store the mapping from proxy frames to original timestamps, orientation and colour interpretation. Invalidate on source replacement. A missing original must prevent final export from a proxy. Make space use, cancellation and removal visible in Settings and the CLI.

Drive a rapid A–B–A selection, a 1,000-item folder, 4K log and variable-rate scrubbing, and a Reel draft during indexing. Compare settled frames and exported samples with proxies disabled. Publish misses and causes. Prioritise time to picture over further plain transcode optimisation.
