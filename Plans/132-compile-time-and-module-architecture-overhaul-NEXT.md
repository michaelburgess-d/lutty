# Plan 132 · Compile Time & Module Architecture Overhaul (Tiers 1–3)

Cut clean release builds from **~392 s (6 m 32 s)** to **< 90 s**, incremental release builds from **~174 s** to **< 10 s**, and clean/incremental debug builds by **~2×** on Apple Silicon, without sacrificing runtime rendering/DSP performance or CLI/App parity.

## Measured Baseline (8 Dec 2026, Apple M4 Pro 12-core 8P+4E, 24 GB RAM, `84d63eb3`)

Codebase size: **422,127 lines of Swift** across 605 files, of which **86% (362,196 lines)** live in two monolith targets:
- `LuttyCore`: 274 files, 177,507 LOC (`13 MB` `.swiftmodule` deserialised by every file in `LuttyApp` and `LuttyCLI`)
- `LuttyApp`: 272 files, 184,689 LOC (50 `Workspace*.swift` extensions, 163 `@Published` properties in `Workspace.swift`)
- `LuttyCLI`: 59 files, 33,269 LOC
- Already-extracted Layer 2 modules: `LuttyFoundation` (9 files, 0.6 s release), `LuttyGeneration` (8 files, 2.9 s), `LuttyTimeline` (6 files, 3.7 s), `LuttyRecord` (14 files, 5.7 s)

### Release Build Breakdown (`Scripts/build-app.sh`, `392 s` total)
- `LuttyCore` (`-Owholemodule -g`): **~142 s** (60 s single-core WMO frontend + 82 s LLVM codegen)
- `LuttyApp` (`-Owholemodule -g`): **~174 s** (89 s single-core WMO frontend + 85 s LLVM codegen)
- `LuttyCLI` (`-Owholemodule -g`, 2nd sequential `swift build` invocation): **~52 s** (24 s single-core WMO frontend + 28 s LLVM codegen)
- **173 s (44%) spent single-threaded on 1 of 12 cores**; `dist/Lutty.app/Contents/MacOS/Lutty` is **112 MB** (only 46 MB `__TEXT`).

### Type-Checking Profile (`swiftc -typecheck -j8`)
- `LuttyCore`: 16.64 s wall (worst function: `CompositeAnalysis.dominantMargin` 127 ms)
- `LuttyApp`: 24.05 s wall (worst functions: `WorkflowNodeCanvas.nodeCard` 673 ms, `MediaStackTile.pill` 597 ms, `StyleLayerControls.row` 477 ms, `MediaSelector.gridTile` 475 ms)
- `LuttyCLI`: 2.15 s wall (worst function: `ModelCommands.list` 184 ms)

### Controlled Flag Benchmarks (Isolated `/tmp` compile vs Release `.swiftmodule`s)
- `LuttyCore`: `142 s` (WMO `-O -g`) → **`50.9 s`** (per-file `-O -gnone`, `-j10`) — **2.8× faster**
- `LuttyApp`: `174 s` (WMO `-O -g`) → **`71.1 s`** (per-file `-O -gnone`, `-j10`) — **2.45× faster**
- `LuttyCLI`: `51.2 s` (`30.0 MB` objs) → **`17.8 s`** (`12.8 MB` objs) — **2.9× faster**

---

## Tier 1 · Build Pipeline, Parallelism & Compiler Flags

1. **Per-file `-O` (`-no-whole-module-optimization`) in release** via `Package.swift` target `swiftSettings` (`.when(configuration: .release)`):
   - Eliminates the 60 s + 89 s + 24 s single-core WMO stalls on `LuttyCore`, `LuttyApp`, and `LuttyCLI`.
   - Enables true **incremental release builds** (1-file UI edit recompiles 1 file instead of all 272).
   - Preserves full per-file LLVM `-O` optimization on all code; hot extracted DSP/colour modules can opt back into WMO selectively without stalling the whole app.
2. **Single-invocation release build in `Scripts/build-app.sh`:**
   - Replace the two sequential `lutty_swift build ... --product Lutty` + `--product lutty-cli` calls with a single `lutty_swift build "${lutty_release_build_args[@]}"` so Swift Build plans once and compiles `LuttyApp` and `LuttyCLI` in parallel.
3. **Strip release DWARF bloat (`-debug-info-format none` + `strip -x`):**
   - Add `-debug-info-format none` to `lutty_release_build_args` in `Scripts/build-common.sh` (cuts `.o` sizes ~2.5× and shrinks `Lutty.app` binary from ~112 MB to ~45–55 MB, speeding up linking, ad-hoc signing, zipping, and SMB transfer).
4. **Scale `--jobs` to hardware (`Scripts/build-common.sh`):**
   - Replace hardcoded `--jobs 4` with a deterministic default (`LUTTY_BUILD_JOBS`, defaulting to `8` on ≥12-core Macs, `4` on ≤8-core Macs), consistent across `build.sh`, `test.sh`, and `build-app.sh` so SwiftPM flag sets never churn.
   - Verify `Scripts/build.sh`, `Scripts/test.sh`, and `Scripts/build-app.sh` stay compatible with `LUTTY_NATIVE_DEBUG=1` and Swift Build.

## Tier 2 · Structural Module Splits (`LuttyCore` & `LuttyApp`)

Break the two 270-file monoliths along clean, acyclic DAG boundaries so modules at the same layer compile in parallel, `.swiftmodule` sizes drop from 13 MB to ~1–3 MB each, and edits in one domain stop cascading recompiles across unrelated files.

### `LuttyCore` Extractions (exact DAG confirmed by dependency audit)
- Extract cohesive sub-modules as Layer 2 / Layer 1.5 targets (preserving `public`/`package` APIs via `@_exported import` where appropriate so downstream callers require minimal churn, or clean explicit imports):
  - **`LuttyUnify`** (`Sources/LuttyCore/Unify/`, 16 files, ~5.8k LOC)
  - **`LuttyComposite`** (`Sources/LuttyCore/Composite/` + `Composition/`, 16 files, ~15.5k LOC)
  - **`LuttyML`** (`Sources/LuttyCore/ML/` + vision/mask/depth trackers if acyclic, ~18–25k LOC)
  - **`LuttyProject`** (`Sources/LuttyCore/Project/` + `LibraryStore/` + `Settings/`, if acyclic, ~12k LOC)
- Keep `LuttyCoreTests` and all CLI/App targets passing with zero behavioral regressions.

### `LuttyApp` Extractions (exact DAG confirmed by dependency audit)
- Extract stable, low-churn UI foundations and isolated feature UI modules as SwiftPM library targets imported by `LuttyApp`:
  - **`LuttyDesignSystem`** (pure theme tokens, chrome primitives, disclosures, sliders, flow layout, large icon buttons, artwork — zero `Workspace` dependency, compiled once and cached across feature edits)
  - Additional acyclic UI feature modules identified by the dependency audit (e.g., `LuttyTimelineUI`, `LuttyWorkflowsUI`, `LuttyRecordUI` where cleanly separable without circular `Workspace` references).
- Ensure static scripts (`test_section_inventory.py`, `check_theme_literals.py`, `check_accessibility.py`, `check_icon_only.py`, `check_glossary.py`) scan any new UI module directories seamlessly and pass with **0 hard violations**.

## Tier 3 · SwiftUI Codegen & Type-Check Hotspot Refactors

Break down the heaviest SwiftUI `.o` codegen & type-check files into focused, dedicated `struct` subviews (reducing deep nested `ModifiedContent<TupleView<...>>` generic trees and keeping `0 @State` in all UI targets):
1. `MediaSelector.swift` (6.0 MB release `.o`, 8.9 MB debug `.o`; `gridTile` 475 ms, `stripTile` 181 ms)
2. `WorkflowNodeCanvas.swift` (2.6 MB release `.o`; `nodeCard` 673 ms — slowest function in repo)
3. `MediaStackTile.swift` (`pill` 597 ms) & `StyleLayerControls.swift` (`row` 477 ms)
4. `StylesPanel.swift` (3.3 MB release `.o`), `ProjectHubView.swift` (2.7 MB release `.o`), `CullOverlayView.swift` (`FaceLoupeStrip.body` 380 ms), `WorkspaceView.swift` (`body` 360 ms)
5. `PreviewOverlays.swift` (`CompareControl.body` 296 ms), `CommandPalette.swift` (`row` 283 ms), `CropOverlay.swift` (`body` 267 ms)

## Verification & Measured After Results (8 Dec 2026, `plan-132-compile-speed`)

### Before vs After Summary (Apple M4 Pro 12-core 8P+4E, 24 GB RAM)

| Metric | Before (`84d63eb3`) | After (Tiers 1 + 2 + 3) | Improvement |
|---|---:|---:|---:|
| **Clean release compile (`Lutty` + `lutty-cli`)** | `391.7 s` (`340.3 s` + `51.5 s`) | **`173.3 s`** (`147.2 s` + `26.1 s`) | **2.26× faster** (`-218 s`) |
| **1-file incremental release (`LuttyApp`)** | `~174 s` (full WMO recompile) | **`4.72 s`** | **36.9× faster** |
| **1-file incremental full `build-app.sh` (compile + ML bundle + strip + sign)** | `~230 s` | **`8.27 s`** | **~28× faster** |
| **1-file incremental release (`lutty-cli`)** | `51.5 s` | **`2.40 s`** | **21.5× faster** |
| **1-file incremental debug (`LuttyApp`)** | `15–45 s` | **`5.60 s`** | **3–8× faster** |
| **Release `Lutty` executable size** | `112 MB` | **`49 MB`** | **-56%** |
| **Release `lutty-cli` executable size** | `47 MB` | **`27 MB`** | **-43%** |
| **`LuttyCore.swiftmodule` size** | `13 MB` | **`6.9 MB`** | **-47%** |
| **`MediaSelector.swift.o` (debug)** | `8.9 MB` | **`5.7 MB`** | **-36%** |
| **SwiftPM library/executable targets** | 7 targets (`86%` in 2 monoliths) | **21 targets** (`LuttyCore`: 274 → 186 files / `-63.7k` LOC; `LuttyApp`: 272 → 215 files / `-23.9k` LOC) | Parallel DAG across 14 extracted modules |

### Implemented Module Graph (14 New Library Targets)
- **Layer 0.5 (below `LuttyCore`, re-exported via `FoundationExports.swift`):** `LuttyAudio` (12 files, 5.5k LOC), `LuttySettings` (4 files, 2.6k LOC), `LuttyMLRuntime` (8 files, 10.1k LOC). Dropped direct `CRNNoise` dependency from `LuttyCore`.
- **Layer 2 (above `LuttyCore`):** `LuttySemantic` (8 files, 3.7k LOC), `LuttyUnify` (17 files, 5.7k LOC, with generic POSIX `AtomicPublication.swift` kept in `LuttyCore`), `LuttyComposite` (15 files, 15.1k LOC), `LuttyProject` (16 files, 9.6k LOC), `LuttyWorkflow` (10 files, 11.6k LOC).
- **Layer 2.5 (UI libraries below `LuttyApp`, re-exported via `UIModuleExports.swift`):** `LuttyDesignSystem` (28 files, 6.7k LOC), `LuttyAppServices` (12 files, 4.3k LOC), `LuttyTimelineUI` (10 files, 5.6k LOC), `LuttyRecordCaptureUI` (8 files, 3.8k LOC), `LuttyWorkflowUI` (2 files, 1.8k LOC), `LuttyMLUI` (2 files, 1.8k LOC).

### Verification Gates Passed
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` — **0 errors, 0 warnings**
- `LUTTY_VERSION=2.0.0-rc2 LUTTY_BUILD_NUMBER=517 ./Scripts/build-app.sh` — **PASS** (`dist/Lutty.app` 49 MB, `dist/lutty-cli` 27 MB, strict ad-hoc `codesign` & `CHANGELOG.md` verified)
- `python3 Scripts/test_section_inventory.py --self-test` — **205 registered ids, 206 used, 0 problems** (9/9 self-tests caught)
- `check_theme_literals.py --check --self-test`, `check_accessibility.py --check --self-test`, `check_icon_only.py --check --self-test` — **0 hard violations** across all 277 UI files in `LuttyApp` + 6 extracted UI targets
- Zero `@State` declarations across `LuttyApp` and all 6 extracted UI targets
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` — **1,429 / 1,430 tests passed across 140 / 141 suites** (sole pre-existing failure: `FrameProcessingTests.frcMidpoint` VideoToolbox FRC check)
- `LUTTY_NATIVE_DEBUG=1 LUTTY_PARITY_STRICT=1 Scripts/test_cli.py --match 'cli_parity|record_cli'` — **`cli_parity` PASS (`318/318`, 0 mismatches)**, **`record_cli` PASS**
