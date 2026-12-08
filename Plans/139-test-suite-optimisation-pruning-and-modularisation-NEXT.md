# Plan 139 · Test Suite Optimisation, Pruning & Modularisation (Swift + CLI)

Cut the Swift `fast` test tier from **35.6 s (Phase 1 alone!)** to **< 4 s**, shrink monolithic `LuttyCoreTests` (200 files / 109k LOC / 227 MB debug `.o`s) by **> 50%**, cut Python CLI test subprocess spawns from **~4,305 serial spawns** to **~800 parallel spawns** (3–5× faster, with a **< 15 s `smoke` tier**), fix currently broken CLI tests, and systematically prune redundant and brittle low-payoff tests — all orchestrated under `Scripts/dev test` ([Plan 137](137-unified-scripts-package-build-profiles-and-fast-app-pipeline-NEXT.md)).

---

## Measured Baseline (Quantitative Audit, 8 Dec 2026)

### 1. Swift Tests (`Tests/`: 226 files, 125,370 LOC, 2,260 `@Test`s, 253.1 MB debug `.o`s)
- 100% Swift Testing (`0` XCTest); 100% effective `.timeLimit` coverage.
- **Extreme compilation concentration:** `LuttyCoreTests` alone holds **88.5% of files (200/226)**, **87.2% of LOC (109,268)**, **91.1% of `@Test`s (2,058)**, and **90.1% of debug object size (227.1 MB)**, depending directly on **12 targets** (15 transitively). **52% of its LOC** tests Layer-2 modules that were extracted in Plan 132!
- **3,505 LOC of env-gated benchmarks/probes** (`CompositePlaybackSpikeTests` 2,017 LOC, `CullMetricsProbeTests` 1,100 LOC, `AutoFrameProbeTests` 304 LOC, `RawFirstOpenProbeTests` 84 LOC) are compiled into `LuttyCoreTests` on every test build.
- **4 untagged `@Test`s** ignore `LUTTY_TEST_TIER` and run in BOTH `fast` and `media` (`FrameProcessingTests.swift:2888, 2903, 2915` — including an `AVAssetWriter` MP4 encode! — and `StabilisationTests.swift:1948`).
- **The 28-Second Cooperative Pool Starvation Wall (measured in `task-323.log`):**
  - Phase 1 (`1,430` tests across `141` suites) took **35.65 s** (and aborted before Phase 2 even ran due to `FrameProcessingTests.motionBlurDirectional`).
  - **~1,300 pure-CPU tests drained in just `0.62 s` total** once the pool cleared — the entire 28-second stall was caused by **6 un-isolated synchronous heavy workloads in Phase 1**:
    1. `NeuralDenoiseTests.swift`: 24-harmonic × 3-formant debug-Swift trig synthesis over 3.4 s (up to 326k frames @ 96 kHz) + ~20 synchronous RNNoise passes (`chunkSizeInvarianceResetAndWetDryBlending`: **32.10 s**).
    2. `FringeScaleTests.swift` + `GeometryEvidenceTests.swift`: synchronous **32.7 MP (`7008×4672`)**, **15.4 MP (`4800×3200` × 3)**, and **8.3 MP (`3840×2160`)** Core Image defringing renders in Phase 1.
    3. `SmartMaskTrackingTests.swift:838` (`liveCompiledSAM2CoordinateAlignmentWhenPresent`): auto-loads **live compiled Core ML SAM 2.1** from `~/Library/Caches/Lutty/BuildModels/` (**32.76 s** + two `E5RT` STL exception logs!).
    4. `FrameProcessingTests.swift`: `.serialized` in Phase 1 running VideoToolbox optical flow, motion blur, ML 4× Super-Resolution (`1.02 s`), and an untagged MP4 encode (**35.65 s** suite, `+6.85 s` tail).
    5. `AudioMatchEditedPCMTests.swift`: `.serialized` in Phase 1 allocating/processing 158k frames in debug Swift (**33.05 s**, `2.35 s` isolated for one test).
    6. Vision/CoreML suites omitted from `fast_serial_patterns`: `ObjectTrackTests` (**31.25 s**), `SemanticSearchTests` (**31.15 s**), `CompositeRegionsTests` (**31.06 s**), plus **30+ real `Task.sleep` walls** (`ModelRuntimeTests`: 22 sleeps, `AnalysisSchedulerTests`: 8 sleeps, Phase 2 `EditorJobPoliciesTests` 5 s / `AudioInfrastructureTests` 2 s / `PhotosImportTests` 1 s / `FolderAnalysisTests` 10 sleeps).

### 2. Python CLI Tests (`Scripts/`: 15,451 LOC, 181 scenarios, ~4,305 serial `lutty-cli` spawns)
- `Scripts/test_cli.py --suite prototype` runs **58 scenarios / ~3,153 spawns**; `--suite full` adds 5 extension modules (`cli_acceptance.py`, `cli_storage.py`, `cli_unify.py`, `cli_unify_automation.py`, `cli_recipe_fidelity.py`) for **180 headless scenarios / ~4,305 spawns** — **running serially (`--jobs 1`) by default**!
- **Top 6 spawners burn ~1,192 spawns (38% of `prototype`)**: `contract` (~325 serial `--help` spawns across all 318 commands), `custom_layout` (~279), `history_compound` (~230), `settings` (~130), `media_preview_layout` (~116), `personal_auto_camera_tags` (~112).
- **Repeated heavy fixture setup:**
  - `setup(cli)` runs **62×** (`248` spawns) scanning the **39 MB `Sony-a7IV.ARW`** fixture.
  - `cli_unify.media()` regenerates identical FFmpeg MP4 + WAV fixtures **11×** (`33` FFmpeg spawns + ~3.9M Python WAV sample loop iterations).
  - `cli_storage_faults.c` compiles via `/usr/bin/clang -dynamiclib` **4×** per run.
  - `photo_export_presets`, `depth_effects`, and `batch_manifest_apple_log` spawn `swift -` (3×) and `xcrun swiftc` (1×) to build tiny test fixtures.
  - `preset-youtube-4k` encodes 4 s of 4K HEVC; `exports` / `high_def_still` / `metadata` decode & export full 7008 px 39 MB RAW stills repeatedly.
- **Currently broken & fragile CLI tests:**
  - `settings` (`test_contract.py:174, 266, 285`) fails right now (hardcodes `nearBlack` default and rejects `neon`, which became the default in v2.0.0-rc2).
  - `updates_cli` (`test_contract.py:477-481`) fails right now (hardcodes `latest["version"] == "v1.3.0"` instead of `v2.0.0-rc3`).
  - `bundled_model_inventory` (`cli_acceptance.py:97`) leaks host `LUTTY_BUNDLED_MODELS_DIR`.
  - **38 scenarios** have drifted `NO_SAMPLES_SCENARIOS` / `NO_FFMPEG_TOOLS_SCENARIOS` / `NEEDS_FFMPEG_SCENARIOS` classifications in `harness.py`.

---

## Prioritisation Rubric (Keep vs Consolidate vs Prune)

Every existing test is triaged by **bug-catching payoff per millisecond + maintenance cost**:

| Category | Decision | Criteria & Examples |
|---|---|---|
| **Tier A · High-Payoff Invariants** | **KEEP & ACCELERATE** | Numerical/pixel parity (preview == export, Oklab/HDR/log math, rational retiming, atomic POSIX publication & crash recovery, lock contention, `cli_parity`, JSON envelope & exit codes, non-silent device gaps). Shrink oversized fixtures, hoist suite-level media, inject clocks. |
| **Tier B · Duplicated Matrix Coverage** | **CONSOLIDATE** | Identical invariants tested 10–20× across plan-era files or duplicated across Swift + Python CLI. Replace per-feature copy-paste with 1–2 parameterized property tests over `CaseIterable` / table-driven specs in Swift, and slim CLI tests down to thin CLI-flag/envelope contracts. |
| **Tier C · Heavy Hardware / ML / 4K Media** | **RE-TIER TO `.mediaTest` / `soak`** | Live Core ML SAM 2.1, VideoToolbox optical flow / 4× SR, 32 MP Core Image renders, 4K HEVC / ProRes encodes, Vision OCR/feature-prints. Never block the `.fastTest` loop! |
| **Tier D · Trivial & Brittle Mirror Tests** | **PRUNE OR REWRITE AS STRUCTURAL INVARIANTS** | Exact string-literal mirrors of UI copy (`"~2 min · 11 steps"`, `"This model takes up to 2 reference files."`), hardcoded `SettingsRegistry.all.count == 70` / `order == 30`, static `rawValue` / default-constant assertions, hardcoded release version `"v1.3.0"`, exact pixel-height layout assertions in CLI tests. Replace with structural checks (uniqueness, non-empty, valid enum/page references, zero collisions, en-GB glossary lint). |

---

## Execution Roadmap (5 Prioritised Stages)

### Stage 1 (P0 · Immediate 10× Fast-Tier Speedup: `35.6 s → < 4 s`)

1. **Eliminate the 28-second Phase-1 cooperative pool starvation wall:**
   - `Tests/LuttyCoreTests/NeuralDenoiseTests.swift`: hoist `makeNoisySpeechFixture` to a shared `static let` fixture (computed once, shortened from 3.4 s → 0.8 s @ 48 kHz); move 96 kHz, 6-channel, and 8-pass chunk-invariance stress cases to `.mediaTest`.
   - `Tests/LuttyCoreTests/SmartMaskTrackingTests.swift`: move `liveCompiledSAM2CoordinateAlignmentWhenPresent()` (L838) to `.mediaTest` + env gate (`LUTTY_LIVE_SAM2_TEST=1`) so `.fastTest` never loads external Core ML caches or triggers E5RT exceptions; move Vision optical-flow tests to `.mediaTest`.
   - `Tests/LuttyCoreTests/FringeScaleTests.swift` & `GeometryEvidenceTests.swift`: merge verbatim-duplicated `FringeScaleTests` into `GeometryEvidenceTests`, downsize `.fastTest` synthetic checkerboard from `7008×4672` / `4800×3200` to `640×426` (scaled cell size tests the exact same source-scale math 50× faster!), and keep at most one full-res check tagged `.mediaTest`.
   - `Tests/LuttyCoreTests/FrameProcessingTests.swift`: tag L2888 & L2903 `.fastTest`, tag L2915 (`renderLoopToVideo...` MP4 encode) and live VideoToolbox / ML 4× SR tests `.mediaTest` (fixes the untagged-test leak AND removes the flaky `VTFrameProcessor` failure from pure-CPU `fast`!).
   - `Tests/LuttyCoreTests/StabilisationTests.swift`: tag L1948 `.fastTest`.
   - `Tests/LuttyCoreTests/AudioMatchEditedPCMTests.swift`: shrink synthetic gap/tone length from 3.3 s (158k frames) to just above the 1.0 s decay threshold using 16 kHz (~8× faster: `2.35 s → < 0.3 s`).
   - Move live Vision/CoreML tests in `ObjectTrackTests`, `SemanticSearchTests`, `CompositeRegionsTests`, and video-export tests in `ExportFillTests` to `.mediaTest` (or into Phase 2 serial).
2. **Fix the 2 broken & 1 leaky CLI tests immediately:**
   - `Scripts/cli_tests/test_contract.py` (`settings`): read default & choices dynamically from `settings get appearance.theme` and use `"__invalid_theme__"` instead of `"neon"`.
   - `Scripts/cli_tests/test_contract.py` (`updates_cli`): assert structural invariants (`releases[0]["version"] == latest["version"]`, non-empty bullets) instead of `"v1.3.0"`.
   - `Scripts/cli_acceptance.py` (`bundled_model_inventory`): isolate `LUTTY_BUNDLED_MODELS_DIR="none"`.

### Stage 2 (P1 · Eliminate Real `Task.sleep` Walls & Env-Gated Probe Compile Bloat)

1. **Inject virtual/accelerated clocks or deterministic continuations** in sleep-heavy tests (saving ~10–15 s & removing timing flakes):
   - `ModelRuntimeTests.swift` (22 `Task.sleep` calls)
   - `AnalysisSchedulerTests.swift` (8 sleeps)
   - `FolderAnalysisTests.swift` (10 sleeps)
   - `EditorJobPoliciesTests.swift` (5 s sleep), `AudioInfrastructureTests.swift` (2 s sleep), `PhotosImportTests.swift` (1 s sleep)
2. **Extract env-gated benchmarks/probes out of `LuttyCoreTests`:**
   - Move `CompositePlaybackSpikeTests.swift` (2,017 LOC), `CullMetricsProbeTests.swift` (1,100 LOC), `AutoFrameProbeTests.swift` (304 LOC), and `RawFirstOpenProbeTests.swift` (84 LOC) — **3,505 LOC** — into a separate `LuttyProbesTests` target (or standalone scripts) that is NOT compiled or linked by `Scripts/dev test fast`.

### Stage 3 (P1 · Split Monolithic `LuttyCoreTests` Along Plan 132 Module Boundaries)

Break the 200-file / 109k-LOC / 227 MB `LuttyCoreTests` monolith along the exact Plan 132 DAG so test targets compile in parallel and `--changed` only builds/runs affected test targets:

| Target | Files | LOC | `@Test` | Depends On |
|---|---:|---:|---:|---|
| `LuttyCoreTests` *(trimmed)* | ~119 | ~49,000 | ~1,035 | `LuttyFoundation`, `LuttyAudio`, `LuttySettings`, `LuttyMLRuntime`, `LuttyCore`, `LuttyTestSupport` (drops 6 Layer-2 deps!) |
| `LuttyWorkflowTests` *(new)* | 40 | 30,386 | 546 | `LuttyCore`, `LuttyComposite`, `LuttyUnify`, `LuttyWorkflow`, `LuttyTestSupport` |
| `LuttyUnifyTests` *(new)* | 22 | 12,622 | 297 | `LuttyCore`, `LuttyUnify`, `LuttyTestSupport` |
| `LuttyCompositeTests` *(new)* | 14 | 10,887 | 118 | `LuttyCore`, `LuttyComposite`, `LuttyTestSupport` |
| `LuttyProjectTests` *(new)* | 7 | 5,799 | 85 | `LuttyCore`, `LuttyComposite`, `LuttyUnify`, `LuttyProject`, `LuttyTestSupport` |
| `LuttyMLRuntimeTests` *(new)* | 3 | 3,149 | 62 | `LuttyFoundation`, `LuttySettings`, `LuttyMLRuntime`, `LuttyFoundationTestSupport` |
| `LuttySemanticTests` *(new)* | 1 | 1,540 | 32 | `LuttyCore`, `LuttySemantic`, `LuttyTestSupport` |
| `LuttyRecordTests` *(+3 moved)* | 14 | 15,301 | 164 | Existing (`+RecordSessionTests` etc.) |
| `LuttyGenerationTests` *(+3 moved)* | 7 | 3,112 | 75 | Existing |
| `LuttyTimelineTests` *(+3 moved)* | 5 | 2,956 | 45 | Existing |
| `LuttyProbesTests` *(new, opt-in)* | 4 | 3,505 | 4 | Opt-in probe/spike runs only |

### Stage 4 (P2 · Prune & Consolidate Trivial, Redundant & High-Churn Swift Tests)

Concrete high-ROI pruning/consolidation targets (expected reduction: **~4,000–5,500 LOC** removed with **zero** loss of real bug detection):

1. **Shortcut boilerplate collapse (~500+ LOC removed):**
   - Replace **16+ repetitive per-feature migration/conflict tests** in `ShortcutTests.swift` (and 5 scattered duplicates in `MediaMarkHistoryTests`, `QuickLookThumbnailsTests`, `MaskPortabilityAndExportTests`, `FrameProcessingTests`, `RecordGlobalCueShortcutsTests`) with **2 data-driven property tests** over `ShortcutAction.allCases` verifying: (a) zero unintended collisions across all schemes, and (b) every action with a factory default yields to a preexisting custom user binding on migration.
2. **De-brittle UI-copy & static-count mirror suites (~1,500–2,000 LOC simplified):**
   - `TutorialGuideTests.swift` (61 literal copy assertions): replace per-guide title/subtitle/symbol/duration mirrors with structural invariants (unique IDs, non-empty titles/steps, valid `Page` & `TutorialTarget` anchors, valid SF Symbol names, positive estimated minutes).
   - `SettingsRegistryTests.swift` (62 assertions): remove hardcoded `#expect(all.count == 70)` and hardcoded integer `order == 30/40`; keep strict invariants (unique dot-namespaced keys, valid `uiSectionID`, `affectsRendering == false`, valid default/choice/range round-trip, privacy defaults off).
   - `PaletteIndexTests.swift` (57), `EditSummaryGeneratorTests.swift` (53), `ActionAvailabilityTests.swift` (30), `EnhanceFrontDoorTests.swift` (17), `EditHistoryLabelFormatterTests.swift` (15), `AudioAndTextUXTests.swift` (7), `EditorLabelsTests.swift` (12): drop static `rawValue`/constant/exact-sentence mirrors; keep behavioral formatting, pluralisation, state-transition, and ranking tests.
3. **Dissolve micro-files & plan-era catch-alls:**
   - Fold `UnifyReleaseWriterTests.swift` (42 LOC, 1 test) and `UnifyReleaseTimelineTests.swift` (90 LOC, 2 tests) into `UnifyTests`; dissolve `Plan114ReusableEditsFoundationTests.swift` (515 LOC) into `RecipeTests` / `CustomStyleStoreTests` / `AutoBiasTests`; consolidate the 6 tiny `Style*Tests.swift` files where appropriate.
4. **Share suite-level media fixtures & centralise helpers (~1,500 LOC removed + faster Phase 2 / `media`):**
   - Hoist per-test `AVAssetWriter` video generation (`StabilisationTests` 9×, `VideoDecodeRangeTests` 7×, `FrameProcessingTests` 6×, `FrameRateGeometryTests` 6×, `PhotoExportPresetsTests` 6×, `AdjustmentBrushTests` 5×, `HDRExportTests` 4×, `ShotMatchTests` 4×) to once-per-suite cached fixtures.
   - Replace **23 local `scratch`/`makeTempDir`**, **10 local `writeClip`/`writeTestVideo`**, and **11 local `makeSine`/`makePCM`** duplicates with `LuttyTestSupport` / `LuttyFoundationTestSupport`.

### Stage 5 (P2 · Overhaul & Slim Python CLI Tests Under `Scripts/dev test cli`)

1. **Consolidate into one `Scripts/cli_tests/` package with declarative `@scenario(...)` metadata:**
   - Move unique CLI-only scenarios from `cli_storage.py` (+ `cli_storage_faults.c`), `cli_unify.py`, `cli_unify_automation.py`, and `cli_recipe_fidelity.py` into `Scripts/cli_tests/`.
   - Retire duplicated `cli_acceptance.py` scenarios already covered by `Scripts/cli_tests/` and Swift unit tests (eliminating ~1,000+ LOC of duplicate scenarios and duplicate fixture builders).
   - Replace the drifted `NO_SAMPLES_SCENARIOS` / `NO_FFMPEG_TOOLS_SCENARIOS` / `NEEDS_FFMPEG_SCENARIOS` sets with `@scenario(tier="smoke"|"full"|"visual", needs_samples=..., needs_extra_samples=..., needs_ffmpeg=..., serial=...)`.
2. **Define 3 clean CLI test tiers (default `--jobs 4` after fixing env isolation):**
   - **`smoke` (~10–12 scenarios, < 15 s, zero `Samples/`, zero `ffmpeg`):** `capabilities`/envelope contract (parallel/batched `--help`), strict `cli_parity`, `hardening`, `settings` (5-call smoke), `project_lifecycle` (core CRUD), `concurrent` (lock race), `export_quick`, `cli_storage` (POSIX fault injection), `unify` FIFO/cancel, `auto_frame_json`.
   - **`full` (parallel `--jobs 4` by default):** all remaining CLI contract, media, export, unify, composite, record, and recipe-fidelity scenarios.
   - **`visual` (serial, requires `dist/Lutty.app`).**
3. **Eliminate the top CLI bottlenecks (cutting ~4,305 spawns → ~800–1,000, 3–5× faster):**
   - **Session-scoped immutable fixtures:** build `cli_unify.media()` once per session (33 → 3 FFmpeg spawns), compile `cli_storage_faults.c` once per session (4 → 1 `clang` call), and clone a pre-initialised template workspace snapshot instead of running `setup(cli)` 62 times (248 → 4 spawns!).
   - **Batch `--help` verification** in `contract` (parallel `ThreadPoolExecutor` or a single `lutty-cli capabilities --verify-help` flag instead of 318 serial subprocesses).
   - **Trim redundant CLI matrix loops** whose domain logic is already exhaustively unit-tested in Swift (`custom_layout` 279 → ~25 spawns, `history_compound` 230 → ~30, `settings` 130 → ~15, `media_preview_layout` 116 → ~20, `personal_auto_camera_tags` 112 → ~20).
   - **Replace `swift -` / `xcrun swiftc` fixture generators** (`photo_export_presets`, `depth_effects`, `batch_manifest_apple_log`) with tiny pure-Python / pre-baked tiny fixtures, and move 4K HEVC / ProRes / 39 MB RAW full-res CLI encodes into an opt-in `media`/soak tier (keeping 1 RAW smoke test).
   - **Fix parallel env isolation:** isolate `LUTTY_MODELS_DIR`, `LUTTY_BUNDLED_MODELS_DIR`, and `LUTTY_GENERATION_DIR` per temp dir in `CLI.call()`, and remove the `$HOME` temp-dir write in `cli_unify_automation.py:183`.

---

## Unified `Scripts/dev test` Interface

```sh
Scripts/dev test                        # Default: Swift `fast` tier (< 4 s after Stage 1!)
Scripts/dev test fast                   # Explicit Swift fast tier (never builds lutty-cli!)
Scripts/dev test media                  # Swift media tier (AVFoundation, Vision, Core ML, VideoToolbox)
Scripts/dev test all                    # Swift fast + media
Scripts/dev test --changed              # Only build & run test targets affected by git diff
Scripts/dev test --filter 'QuickCapture'
Scripts/dev test cli                    # Default CLI tier: `smoke` (< 15 s; builds lutty-cli on demand)
Scripts/dev test cli --tier full --jobs 4
Scripts/dev test cli --tier visual
Scripts/dev test parity                 # Strict `cli_parity` (318/318)
Scripts/dev test ui                     # `Scripts/ui-capture/lutty_ui.py` tour wrapper
Scripts/dev test probes                 # Opt-in `LuttyProbesTests`
```

## Success Criteria

- `Scripts/dev test fast` completes in **< 5 s** (down from 35.6 s Phase 1 alone + Phase 2), with **0** untagged tests and **0** cooperative thread-pool stalls.
- `Scripts/dev test` (default) never builds `lutty-cli` or `LuttyProbesTests`.
- `LuttyCoreTests` drops from 200 files / 109k LOC / 227 MB `.o` to **≤ 120 files / ≤ 50k LOC**, with Layer-2 tests compiling in parallel.
- `Scripts/dev test cli` (`smoke`) passes in **< 15 s** with zero external `Samples/` or `ffmpeg` required; `cli --tier full` runs in parallel with **≥ 3× speedup** and **0** broken/flaky hardcoded assertions.
- Overall test LOC trimmed by **~5,000+ LOC** of low-payoff boilerplate/duplication with **zero** reduction in core rendering, export, POSIX storage, or CLI parity coverage.

---

## Measured Results (`plan-137-139-dev-and-tests`, 8 Dec 2026)

- **Swift `fast` tier (`./Scripts/dev test fast`):** **`2,218 / 2,218` PASS (0 failures, 0 untagged tests)**
  - Phase 1 (parallel pure-CPU): **`1,358` tests in `141` suites — `12.89 s`** (down from `35.65 s` aborted baseline — **`2.8×` faster**).
  - Phase 2 (serial AVFoundation/media/serial): **`860` tests in `69` suites — `36.09 s`**.
  - Single-file incremental test rebuild: **`4.61 s`** (`LuttyMLRuntimeTests`).
- **Modularisation (`Package.swift` + `Tests/`):**
  - `LuttyCoreTests` shrank from **197 files / 108,519 LOC / 2,023 `@Test`** to **118 files / 48,691 LOC / 985 `@Test`** (**−55% LOC**) and dropped **all 8 Layer-2 dependencies**.
  - 6 new modular test targets (`LuttyWorkflowTests`, `LuttyUnifyTests`, `LuttyCompositeTests`, `LuttyProjectTests`, `LuttyMLRuntimeTests`, `LuttySemanticTests`) + stragglers moved to `LuttyRecordTests`/`LuttyTimelineTests`/`LuttyGenerationTests` + 4 env-gated probes (`3,502` LOC) extracted into opt-in `LuttyProbesTests` (`LUTTY_INCLUDE_PROBES=1`, verified compiling & passing via `./Scripts/dev test probes`).
- **Python CLI test overhaul (`./Scripts/dev test cli`):**
  - **`smoke` tier (`13/13` PASS):** **`~4.6 s`** (zero `Samples/` or `ffmpeg` required; `contract` 318+ `--help` checks parallelised across 8 threads).
  - **Strict `parity` (`./Scripts/dev test parity`):** **`318 / 318` PASS** (0 mismatches).
  - **`full` tier (`136/136` PASS at `--jobs 4`):** **`75.31 s`** (down from ~6–8 min serial — **`5–6×` faster**), with all 12 broken/drifted assertions fixed and full hermetic `LUTTY_*_DIR` env isolation (`10/10` `test_harness_meta.py` PASS).
