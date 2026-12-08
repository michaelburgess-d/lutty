# Plan 137 · Unified `Scripts/lutty_dev` Package, Build Profiles & Fast Default App Pipeline

Replace the 68 scattered Shell/Python scripts under `Scripts/` (30,978 LOC) with one cohesive, typed Python package (`Scripts/lutty_dev/`) behind a single CLI entrypoint (`Scripts/dev`, also runnable as `python3 -m Scripts.lutty_dev`), making a **`fast` `Lutty.app`-only build** the default developer path (no `lutty-cli`, cached resources, ~3–6 s incremental turnaround) and unifying static checks into one shared-lexer pass (~1.5 s vs 6.8 s).

Paired with [Plan 138](138-unified-release-github-and-shared-publishing-pipeline-NEXT.md) (Release, `~/Shared/lutty`, and GitHub `gh` pipeline) and [Plan 139](139-test-suite-optimisation-pruning-and-modularisation-NEXT.md) (Swift & CLI test suite optimisation and pruning).

---

## Why (Measured Problems Today)

Audit of `/Users/remote/repo/lutty/Scripts/` + `release.sh` (8 Dec 2026):

1. **`Scripts/build-app.sh` wastes huge I/O & CPU on every local rebuild:**
   - **Always builds `lutty-cli` (59 files / 33k LOC)** + duplicates `Lutty_CRNNoise.bundle` and `Lutty_Models.bundle` (137 MB), even when iterating strictly on `Lutty.app`.
   - **Triple-copies and double-SHA-256-hashes 137 MB of Core ML models (~411 MB written + ~280 MB hashed)** on every run when `LUTTY_BUNDLE_MODELS=1`: `fetch-models.sh` hashes raw `.mlpackage` files (~144 MB), `bundle_models.py` re-invokes `fetch-models.sh --print-json`, copies 137 MB into `$scratch/staged-models`, hashes all 137 MB again for `receipt.json` (with a fresh timestamp!), then `rm -rf` + `ditto` writes 137 MB into `Lutty.app` AND another 137 MB into `dist/Lutty_Models.bundle`.
   - **Re-copies 34 MB of `Samples/`** (9 files) after `rm -rf` on every run with zero mtime/hash check.
   - **Re-renders all 16 SVGs (25 `rsvg-convert` calls + 1 `iconutil`)** on every run even when zero SVGs changed.
   - **Runs an extra SwiftPM `--show-bin-path` invocation** before building, rewrites `Info.plist`, clears `_CodeSignature`, re-signs all 289 MB, and re-hashes all 289 MB a second time via `codesign --verify --deep --strict`.
2. **Static checkers duplicate lexing 4× and scan the same 281 UI files 5× sequentially (`6.80 s` total):**
   - `check_accessibility.py` (0.86 s), `check_icon_only.py` (0.61 s), `check_theme_literals.py` (0.86 s), and `test_section_inventory.py` (1.77 s) each contain copy-pasted copies of `mask()`, `match()`, `split_top_level_args()`, and `UI_DIRS`.
   - `check_glossary.py` (2.66 s) parses every Swift file **twice** (`len(literals(text))` followed by `problems_in_file` calling `literals(text)` again) and its `SCAN_DIRS` omitted **9 of the 14 modules extracted in Plan 132** (`LuttyAudio`, `LuttySettings`, `LuttyMLRuntime`, `LuttySemantic`, `LuttyUnify`, `LuttyComposite`, `LuttyProject`, `LuttyWorkflow`, `LuttyCLI`).
3. **Target-list and helper drift across scripts:**
   - `Scripts/build.sh` still only recognises 8 legacy targets — missing all 14 Plan 132 targets. `Scripts/benchmark-build.sh` is missing 8 of them.
   - `LUTTY_NATIVE_DEBUG` marker detection is duplicated in `build-common.sh` and `composite_playback.py`; deadline/process-group killer + load-average guards are duplicated across `autoframe-level-accuracy.sh`, `cull-metrics-probe.sh`, and `benchmark-build.sh`; Swift helper compile/cache boilerplate is duplicated 4× across `probe_{auxiliary,cinematic,spatial_audio,text}.py`.

---

## Proposed Package Skeleton (`Scripts/lutty_dev/`)

Standard library Python 3 only (zero third-party pip dependencies, runs with `/usr/bin/python3` on macOS 14+):

```text
Scripts/
  dev                            # Executable shim (`#!/usr/bin/env python3` -> lutty_dev.cli:main)
  lutty_dev/
    __init__.py
    __main__.py                  # Enables `python3 -m Scripts.lutty_dev ...`
    cli.py                       # Argparse command tree: build, check, test, release, clean, bench, probe, doctor
    config.py                    # Layered config: built-in defaults -> lutty-dev.toml -> .lutty-dev.local.toml -> LUTTY_* env -> CLI flags
    profiles.py                  # Named build profiles: fast (default), dev, complete, cli, core, release, shared, github
    lock.py                      # Single worktree flock (`.swiftpm/lutty-build.lock`) + load-average guard + bounded subprocess runner
    toolchain.py                 # CLT / Swift / SDK detection, pinned release toolchain check, Testing.framework discovery
    swiftpm.py                   # Unified SwiftPM driver (native vs swiftbuild, jobs scaling, ld warning filter, deterministic bin-path lookup, `--changed` affected-target graph)
    bundle.py                    # Incremental in-place `Lutty.app` packager (content-hashed stamps for artwork, samples, models, Info.plist, codesign)
    artwork.py                   # Hash-cached `rsvg-convert` + `iconutil` pipeline (`.build/artwork-cache/<hash>/`)
    models.py                    # Unified model manifest parser, fetcher & Core ML compiler/stager (replaces fetch-models.sh + bundle_models.py split)
    checks/
      __init__.py                # Single-walk runner (reads & masks each Swift file ONCE, dispatches all checks)
      swift_lexer.py             # Single source of truth for `mask()`, `match()`, `literals()`, `split_top_level_args()`, dynamic `Package.swift` target discovery
      accessibility.py           # Ported from check_accessibility.py
      icon_only.py               # Ported from check_icon_only.py
      theme_literals.py          # Ported from check_theme_literals.py
      glossary.py                # Ported from check_glossary.py (single parse pass, all 21 modules)
      section_inventory.py       # Ported from test_section_inventory.py
      changelog.py               # Ported from check_release_changelog.py
      code_hygiene.py            # Fast built-in checks: 0 `@State` in UI targets, 0 `defaultExpanded: true`, `plutil -lint`
    test.py                      # Unified Swift Testing + CLI test orchestrator (see Plan 139)
    release.py                   # Local release, `~/Shared/lutty`, and GitHub `gh` publisher (see Plan 138)
    shared.py                    # Atomic staging & verification for `~/Shared/lutty` (see Plan 138)
    probes.py                    # Shared bounded runner & cached Swift probe compiler for Plan 94 / perf probes
  # Backward-compatible thin shims (kept working for existing docs, agents, and scripts):
  build.sh                       # Delegates to `Scripts/dev build ...`
  build-app.sh                   # Delegates to `Scripts/dev build --profile complete|fast ...`
  test.sh                        # Delegates to `Scripts/dev test ...`
  test_cli.py                    # Delegates to `Scripts/dev test cli ...`
  check_*.py / test_section_inventory.py  # Thin 5-line shims delegating to `Scripts/dev check <name>`
```

Auxiliary scripts outside core dev/CI workflows (`probe_*.py`, `benchmark_*.py`, `eval-openclip.py`, `convert-openclip-coreml.py`, `moments_probe.py`, `composite_*.py`) can move cleanly into `Scripts/probes/` and `Scripts/benchmarks/` (accessible via `Scripts/dev probe <name>` / `Scripts/dev bench <name>`).

---

## Build Profiles & Configuration Options

### Profiles (`Scripts/dev build [PROFILE]` — default profile: **`fast`**)

| Profile | Default? | Products Built | SwiftPM Mode | Models (`137 MB`) | Samples & Artwork | Changelog Check | Signing | Target Turnaround (1-file UI edit) |
|---|:-:|---|---|---|---|---|---|---|
| **`fast`** | **Yes (default)** | **`Lutty` ONLY** (NO `lutty-cli`, NO `Lutty_Models.bundle`) | Native release arm64 (`-debug-info-format none`, per-target `-no-whole-module-optimization -incremental`); or `--debug` for `-Onone` | **Cached in-place** via `.models-stamp` (skip fetch/compile/copy when unchanged); `--no-models` omits entirely | **Cached in-place** via `.samples-stamp` & `.artwork-cache/<sha256>` (skip 25× `rsvg-convert` + 34 MB copy) | Skipped (`--check-changelog` opts in) | Ad-hoc (`-`), skip redundant `--verify --deep --strict` pass | **~4–6 s** (vs 8.3 s today / 230 s pre-Plan 132) |
| **`dev`** | — | Debug target(s): `app` (default), `core`, `cli`, `all`, or any of the 21 `Package.swift` target names, or `--changed` | Native debug (`LUTTY_NATIVE_DEBUG=1` default) | N/A | N/A | N/A | Linker ad-hoc | **~3–5 s** |
| **`complete`** | — | **`Lutty` + `lutty-cli`** | Native release arm64 (`-debug-info-format none`, `strip -x`) | Cached in-place into `Lutty.app` + `dist/Lutty_Models.bundle` | Cached in-place | Optional | Ad-hoc or `--sign-identity` + `--verify --deep --strict` | **~6–10 s** |
| **`cli`** | — | **`lutty-cli` ONLY** | Debug (`--debug`, default for CLI tests) or release (`--release`) | Only if `--models` | N/A | N/A | Linker / ad-hoc | **~2–3 s** |
| **`core`** | — | `LuttyCore` (plus Layer 0.5 deps) | Native debug | N/A | N/A | N/A | N/A | **~2–4 s** |
| **`release` / `shared` / `github`** | — | Managed by `Scripts/dev release` — see [Plan 138](138-unified-release-github-and-shared-publishing-pipeline-NEXT.md) | Pinned CLT, clean tree, full verify | Full verified | Full verified | **Fail-fast preflight** | Full `--verify --deep --strict` | Clean/cached release |

### Configuration Layering & CLI Flags

Precedence (lowest → highest):
1. Built-in defaults in `Scripts/lutty_dev/config.py`
2. Checked-in repo defaults in `lutty-dev.toml` (optional, committed)
3. Developer-local overrides in `.lutty-dev.local.toml` (gitignored — e.g. personal `--sign-identity`, preferred `--shared-dir`, `--no-models` for fast local hacking)
4. Environment variables (`LUTTY_BUILD_JOBS`, `LUTTY_BUNDLE_MODELS`, `LUTTY_CODESIGN_IDENTITY`, `LUTTY_VERSION`, `LUTTY_BUILD_NUMBER`, `LUTTY_NATIVE_DEBUG`, `LUTTY_OUTPUT_DIR`)
5. CLI flags

Core `Scripts/dev build` flags:
- `--profile fast|dev|complete|cli|core` (default: `fast`)
- `--config release|debug` (overrides profile default, e.g. `Scripts/dev build --config debug` builds a fast debug `Lutty.app`!)
- `--target NAME` (repeatable; supports all 21 targets dynamically read from `Package.swift`, plus `--changed` using `git diff` → reverse dependency closure)
- `--with-cli` / `--no-cli` (default `--no-cli` in `fast`, `--with-cli` in `complete`)
- `--models` / `--no-models` (default `--models` cached in-place; `--no-models` drops bundle from 289 MB → 152 MB for ultra-fast local iteration)
- `--strip` / `--no-strip` (default `--strip` in release)
- `--debug-info none|dwarf` (default `none` in release, `dwarf` in debug)
- `--jobs N` (default: `10` on ≥12 cores, `4` on ≤8 cores)
- `--backend native|swiftbuild` (default: `native`, preserving `.build/.buildSystem_debug` safety)
- `--sign-identity ID` (default: `-`), `--verify-sign` / `--no-verify-sign`
- `--version SEMVER` (default: latest release in `CHANGELOG.md` + `-dev` for `fast` builds instead of misleading `0.1.0`!)
- `--build-number N` (default: `git rev-list --count HEAD`)
- `--out DIR` (default: `dist`)
- `--open` (launch `dist/Lutty.app` after build), `--print-bin-path`, `--clean`, `--dry-run`, `--json`

---

## Unified Static Checker (`Scripts/dev check`)

```sh
Scripts/dev check                          # Runs all static checks in 1 shared-parse pass (~1.5 s)
Scripts/dev check --strict                 # Treats candidates / glossary warnings as failures
Scripts/dev check --only theme,ax,sections # Run subset
Scripts/dev check --changed                # Scan only git-modified Swift files (sub-200 ms!)
Scripts/dev check --self-test              # Runs every checker's built-in unit self-test suite
```

Key architectural improvements:
1. **Dynamic target discovery from `Package.swift`:** `UI_DIRS` and `ALL_SOURCE_DIRS` are derived once in `swift_lexer.py` (or declared in one place and asserted against `Package.swift`), eliminating `check_glossary.py`-style module drift forever.
2. **Single file read & single `mask()` pass:** Reads each of the ~281 UI Swift files once into an in-memory `SwiftFileSnapshot(path, text, masked, literals, line_offsets)` and runs `accessibility`, `icon_only`, `theme_literals`, `section_inventory`, `glossary`, and `code_hygiene` (`@State`, `defaultExpanded: true`) against the shared snapshot.
3. **Fixes `check_glossary.py` double-parsing** (`2.66 s → < 0.6 s`) and adds the 9 missing Plan 132 modules to glossary scanning.
4. **Structured summary & `--json` output** for agent/CI consumption.

---

## Incremental Packaging Cache Design (`bundle.py`, `artwork.py`, `models.py`)

To drop `Scripts/dev build` (default `fast`) from ~8.3 s (and ~15+ s with model/sample copies) to **~4–6 s** for a 1-file UI edit:
1. **Artwork cache (`.build/artwork-cache/<sha256>/`):** Compute SHA-256 over the sorted `(filename, bytes)` of `Sources/LuttyApp/Resources/*.svg`. If `.build/artwork-cache/<sha256>` exists, skip all 25 `rsvg-convert` calls and `iconutil`. Inside `Lutty.app/Contents/Resources/.artwork-stamp`, if the stamp already equals `<sha256>`, skip copying completely.
2. **Samples stamp (`Contents/Resources/Samples/.samples-stamp`):** Hash `(relpath, size, mtime_ns)` of the 9 bundled `Samples/` files; only copy changed files instead of `rm -rf` + copying 34 MB.
3. **Models stamp (`Contents/Resources/Models/.models-stamp`):** Merge `fetch-models.sh` and `bundle_models.py` into `lutty_dev/models.py` (keeping `fetch-models.sh` as a thin shim). Hash `ModelManifest.swift` + `ModelNotices.swift` + macOS build version + `models.py`; when `Lutty.app/Contents/Resources/Models/.models-stamp` matches, skip **both** `fetch-models` (~144 MB hash) **and** `bundle_models` (137 MB copy + 137 MB hash) **and** `ditto`! Also eliminate the non-deterministic `installedAt` churn when staging into the compiled cache.
4. **Deterministic bin-path lookup:** Resolve `.build/arm64-apple-macosx/{debug,release}` directly when present instead of spawning a preliminary `swift build --show-bin-path`.
5. **Fast ad-hoc signing in `fast` profile:** Skip the redundant second-pass `codesign --verify --deep --strict` (which re-hashes all 289 MB) in `fast` mode; keep full `--verify --deep --strict` mandatory in `complete`, `release`, `shared`, and `github`.

---

## Implementation Stages

1. **Stage 1 — Core Package Skeleton & Config (`lutty_dev/{cli,config,profiles,lock,toolchain,swiftpm}.py` + `Scripts/dev`):**
   - Port locking, toolchain pinning, dynamic `--jobs`, native/swiftbuild handling, and dynamic 21-target discovery from `Package.swift`.
   - Convert `Scripts/build.sh` into a thin backward-compatible shim.
2. **Stage 2 — Fast Incremental App Packager (`bundle.py`, `artwork.py`, `models.py`):**
   - Implement `fast` (default, `Lutty.app`-only, no `lutty-cli`), `complete`, and `cli` profiles with hash-stamped artwork/samples/models caching and `--no-models`.
   - Convert `Scripts/build-app.sh` and `Scripts/fetch-models.sh` into shims.
3. **Stage 3 — Unified Single-Pass Static Checkers (`lutty_dev/checks/*`):**
   - Consolidate the 4 copy-pasted lexers into `swift_lexer.py`, port all 6 checkers + `code_hygiene`, fix `glossary` double-parse and missing Plan 132 modules, keep all `--self-test` suites passing, and convert `Scripts/check_*.py` / `test_section_inventory.py` into thin shims.
4. **Stage 4 — Test & Release Integration + Auxiliary Cleanup:**
   - Wire `Scripts/dev test` ([Plan 139](139-test-suite-optimisation-pruning-and-modularisation-NEXT.md)) and `Scripts/dev release` ([Plan 138](138-unified-release-github-and-shared-publishing-pipeline-NEXT.md)).
   - Add `Scripts/dev doctor` (checks CLT version, `rsvg-convert`, `ffmpeg`, `gh` auth, `Samples/` presence, stale `.build/` state) and tidy probes/benchmarks under `Scripts/probes/` & `Scripts/benchmarks/`.

## Verification

- Every existing shim (`Scripts/build.sh`, `Scripts/build-app.sh`, `Scripts/test.sh`, `Scripts/test_cli.py`, `Scripts/check_*.py`, `Scripts/test_section_inventory.py`) passes existing arguments and self-tests identically.
- `Scripts/dev build` (no args) builds ONLY `Lutty` (`dist/Lutty.app`), does NOT compile or link `lutty-cli`, and completes a 1-file UI rebuild in **≤ 6 s** (≤ 4 s with `--no-models`).
- `Scripts/dev check --self-test` passes 100% of self-tests and completes a full repo scan in **≤ 2.0 s** (down from 6.80 s).
- Unit tests for `Scripts/lutty_dev` (`python3 -m unittest discover Scripts/lutty_dev/tests`) verify config precedence, profile resolution, stamp invalidation, affected-target `--changed` mapping, and `swift_lexer` edge cases.

---

## Measured Results (`plan-137-139-dev-and-tests`, 8 Dec 2026)

- **Default `fast` build (`./Scripts/dev build`):** builds **`dist/Lutty.app` ONLY** (`dist/lutty-cli` verified absent).
  - No-op rebuild: **`5.12 s`** (`3.59 s` SwiftPM + `1.53 s` stamp-cached bundle verification).
  - 1-file incremental `LuttyApp` rebuild (`MenuBarCompanion.swift`): **`5.88 s`** (`4.81 s` compile+link + **`1.07 s`** in-place stamp-cached packaging & ad-hoc sign, down from ~45–60 s).
- **Unified static checkers (`./Scripts/dev check --summary`):** all 6 checkers (`accessibility`, `icon_only`, `theme_literals`, `glossary`, `section_inventory`, `code_hygiene`) across all 654 Swift files in **`1.01 s`** (down from `6.80 s` baseline — **`6.7×` speedup**), 0 hard violations; all 7 `--self-test` suites pass.
- **Unit tests:** `45/45` `Scripts/lutty_dev/tests` pass under macOS `/usr/bin/python3` (3.9.6) with zero third-party dependencies.
