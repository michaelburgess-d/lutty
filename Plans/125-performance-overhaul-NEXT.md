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

## Results on the merged build (v2.1.0)

Release builds on the same Mac, 22 December 2026, with nothing else building during the timed runs. This is the baseline for the next pass.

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

### Commands

```sh
python3 Scripts/benchmarks/benchmark_perf_suite.py ab --before .build/perf-baseline/lutty-cli --after NEW/lutty-cli --out OUT --targets Scripts/benchmarks/perf-targets.json
python3 Scripts/benchmarks/compare_outputs.py --before .build/perf-baseline/lutty-cli --after NEW/lutty-cli
python3 Scripts/benchmarks/benchmark_ui_perf.py --app NEW/Lutty.app --out ui.json --runs 3 [--library .build/perf-corpus/Library1000.luttyproj]
```

## Next pass on the merged interface

Use the v2.1.0 results above. Repeat the same media on both builds, including the same RAW file. Keep accessibility measurements and ordinary interaction timings separate. Record median and p95 time to first picture and final grade, dropped frames, main-thread time, peak memory and cache bytes for cold and warm runs. Retain the targets at the top of this plan. (Provisional embedded RAW previews and adjacent-item prefetching shipped in v2.2.0.)

1. Profile repeated construction in `WorkspaceTray.toolsRow` and layout in `InspectorColumnLayout`. Isolate high-frequency playhead and slider changes from unrelated panels, and narrow view observation (stepping through photos at 1.2 s per step still keeps the main thread busy 0.10–0.12 s, and 0.10–0.18 s with VoiceOver, against a 0.05 s target). Reuse recent inspector state with bounded eviction. Check focus and VoiceOver as well as time.
2. Use adaptive preview resolution during drags. Prioritise the visible frame and sound over thumbnails, indexing and model work. On release or pause, refine to the delivery transform and exact time. Scopes and saved frames request the accurate result.
3. Offer automatic proxies only for sources measured to miss playback budgets. Store the mapping from proxy frames to original timestamps, orientation and colour interpretation. Invalidate on source replacement. A missing original must prevent final export from a proxy. Make space use, cancellation and removal visible in Settings and the CLI.

Drive a rapid A–B–A selection, a 1,000-item folder, 4K log and variable-rate scrubbing, and a Reel draft during indexing. Compare settled frames and exported samples with proxies disabled. Publish misses and causes. Prioritise time to picture over further plain transcode optimisation.
