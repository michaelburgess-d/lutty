# Plan 104 — CLI `--project`, Automation Scoping, Verification & Rollout

> **Status:** Approved (7 Dec 2026) — In Progress on `feature/per-project-architecture`. Brings `lutty-cli`, `AutomationWorkflow`, `cli-parity.json`, test suites, and rollout sequencing into full parity with the per-project architecture.
> **Depends on:** [Plan 101](101-project-model-and-storage-NEXT.md), [Plan 102](102-project-hub-and-adaptive-navigation-UI-NEXT.md), [Plan 103](103-unified-project-export-and-history-UI-NEXT.md).
> **Baseline audited:** `origin/main` (`e946033`, Lutty v1.1.0).

---

## 1. Why

In Lutty v1.1.0 (`origin/main`), `lutty-cli` uses `--workspace FILE` (`Sources/LuttyCLI/Workspace.swift`), a standalone JSON file that `LuttyApp` **cannot open** — while `LuttyApp` stores everything in `~/Library/Application Support/Lutty/library.sqlite`, which `lutty-cli` **does not read**. Furthermore:
- Every committed user action in Lutty must stay available from the CLI and pass `LUTTY_PARITY_STRICT=1 Scripts/test_cli.py` (`AGENTS.md`, [Plan 95](95-cli-parity-pass.md)).
- `AutomationWorkflow` (`AutomationWorkspace.swift`) currently exposes all five `WorkflowRunScope` options (`current`, `selected`, `shown`, `unifyReel`, `compositeProject`) regardless of context, even when a project has no Unify reel or no Composite timeline.

With `.luttyproj` built in `LuttyCore` ([Plan 101](101-project-model-and-storage-NEXT.md)), **`LuttyApp` and `lutty-cli` can finally operate on the exact same project package on disk**, with `POSIXFileLock` preventing concurrent corruption!

---

## 2. First-Class `lutty-cli --project PATH.luttyproj`

### 2.1 Global Flag & Backward Compatibility
- Add global flag **`--project PATH.luttyproj`** alongside existing `--workspace FILE` in `Sources/LuttyCLI/LuttyCLI.swift`.
  - `--project` and `--workspace` are mutually exclusive (passing both exits with usage error).
  - **100% backward compatibility:** All existing `--workspace FILE` scripts and all 57+ existing `Scripts/test_cli.py` scenarios continue working untouched!
  - Under `--project PATH.luttyproj`, every existing state command (`media`, `look`, `picture`, `audio`, `text`, `timeline`, `mask`, `depth`, `retouch`, `shot`, `stabilisation`, `moment`, `cull`, `export`, `unify`, `composite`, `record`, `stream`, `automation`, `history`, `view`) reads and writes the project's `project.json`, `edits.sqlite`, kind sidecar (`unify.json` / `composite.json` / `record.json` / `batch.json`), and `export.json` under `.project.lock`!
  - Project-type guardrails apply identically in CLI: running `unify ...` against a `.composite` project returns a clear structured error (`E_PROJECT_KIND_MISMATCH`: *"Project ‘Q4 Demo’ is a Talk & Composite project. Convert it with `project kind set reel` or create a new Reel project."*).

### 2.2 New `project` Command Group

Every project lifecycle action in `LuttyApp` has an exact CLI counterpart:

| Command | Purpose |
|---|---|
| `lutty-cli project init PATH.luttyproj --kind edit\|reel\|composite\|stream [--name NAME] [--folder DIR] [--include-subfolders] [--media-mode referenced\|managed]` | Creates a new `.luttyproj` package on disk (atomic, fails if exists unless `--force`). |
| `lutty-cli --project P project info` | Emits structured JSON: `id`, `name`, `kind`, `schemaVersion`, `mediaStorageMode`, `linkedFolder`, `mediaCount`, `missingCount`, `visibleTabs`, `deliverable`, `exportPlan`, `diskUsageBytes`. |
| `lutty-cli --project P project rename NAME [--rename-package]` | Updates `manifest.name` (and optionally renames the `.luttyproj` directory). |
| `lutty-cli --project P project kind set edit\|reel\|composite\|stream` | Converts project type in place (preserving existing sidecar JSON files non-destructively; reports new visible tabs & export deliverable). |
| `lutty-cli --project P project tabs list` / `project tabs set [--enable TAB...] [--disable TAB...] [--reset]` | Inspects or updates optional tab overrides within `ProjectTabPolicy`. |
| `lutty-cli --project P project media add PATH...` / `project media remove PATH...` / `project media relink OLD NEW` / `project media status` | Manages project media references and reports resolution tier (`package` / `sibling` / `bookmark` / `absolute` / `missing`). |
| `lutty-cli --project P project consolidate [--include-styles] [--dry-run]` | Copies/clones referenced media (and optionally `.cube` styles) into `P/media/` and `P/styles/` for portable self-contained handoff. |
| `lutty-cli --project P project save-as DEST.luttyproj [--consolidate]` | Clones the project cleanly (checkpointing `edits.sqlite` WAL first) to `DEST.luttyproj`. |
| `lutty-cli --project P project spawn DEST.luttyproj --kind reel\|composite [--scope selected\|picked\|all] [--from-take ID]` | Mirrors app's *"Create Reel Project from Selected…"* / *"Open Take in New Composite Project…"* — creates a new project inheriting `edits.sqlite` rows for the chosen files! |
| `lutty-cli --project P project export [--plan] [--output PATH] [--destination DIR] [--overwrite]` | **The one unambiguous export command!** With `--plan`, prints the exact `ProjectExportPlan` JSON and consequence string shown in the app's `Export` tab. Without `--plan`, renders the project's primary deliverable (Media files/carousel/set, Unify reel, or Composite movie) using `export.json`! |
| `lutty-cli project import-legacy DEST.luttyproj --folder DIR [--kind edit\|reel]` / `project import-legacy DEST.luttyproj --composite-id UUID` | Migrates edits from global `~/Library/Application Support/Lutty/library.sqlite` or legacy `compositeProjects` into a fresh `.luttyproj` without modifying the legacy DB. |
| `lutty-cli project validate PATH.luttyproj` | Read-only integrity check (schema version, capabilities, `edits.sqlite` `PRAGMA integrity_check`, missing media, broken bookmarks, lock status). |

### 2.3 Cross-Process App ↔ CLI Cooperation
Because both `LuttyApp` and `lutty-cli` acquire `.project.lock` (`POSIXFileLock` in `LuttyFoundation`):
- `lutty-cli --project P ...` fails fast (or waits up to a bounded timeout) with a clear `E_PROJECT_LOCKED` message when `LuttyApp` currently holds a write lock on `P`, while read-only commands (`project info`, `project validate`, `project export --plan`) acquire a **shared read lock** so scripts can inspect an open project safely!
- When `LuttyApp` saves and closes a project, `lutty-cli --project P project export` renders byte-for-byte identical output using the exact same `edits.sqlite`, `unify.json` / `composite.json`, and `export.json`.

---

## 3. Automation & Workflows Scoping (`AutomationWorkspace` & `WorkflowGraph`)

### 3.1 Global Library vs Project-Local Workflows
- Reusable saved workflows remain in the **App-Global Library** (`~/Library/Application Support/Lutty/Automations/workflows.json`) so a user's favourite "Warm Instagram Grade + Export" workflow is available across every project.
- Projects can optionally embed project-specific workflows inside `<Project>.luttyproj/workflows/*.lutty-workflow.json` (and `project consolidate` copies any workflows referenced by `batch.json` into the package so a shared `.luttyproj` runs cleanly on another Mac!).

### 3.2 `WorkflowRunScope` Adapts to `ProjectKind`
Currently `WorkflowRunScope` (`Sources/LuttyApp/AutomationWorkspace.swift:26-41`) always lists all 5 scopes (`current`, `selected`, `shown`, `unifyReel`, `compositeProject`). Under Per-Project architecture:
- `.mediaEdit`: offers `Current file`, `Selected files (N)`, `Shown files (X of Y)` (hides `Unify Reel` and `Composite Project`!).
- `.reel`: offers `Reel (Unify)` + `Current source clip`, `Selected source clips (N)` (hides `Composite Project`).
- `.composite`: offers `Composite Project` + `Current source clip`, `Selected source clips (N)` (hides `Unify Reel`).
- `.stream`: Workflows hidden by default.
- Step recording (`Record Steps`) automatically records into the project's active domain without ambiguous cross-tab switching!

### 3.3 `CLIParity` & `Tests/Resources/cli-parity.json`
- Every new UI command (`New Project`, `Open Project`, `Save Project`, `Save Project As`, `Close Project`, `Project Settings`, `Consolidate Media`, `Change Project Type`, `Spawn Project`, `Export Project`) is registered in `Tests/Resources/cli-parity.json` mapped to its exact `lutty-cli project ...` command, keeping `LUTTY_PARITY_STRICT=1` at **0 mismatches across all 5 categories**.

---

## 4. Phased Delivery Roadmap & Parallel Workstream Plan

Following `AGENTS.md` (at most 2 compiling workstreams at a time, `LuttyCore` first, shared `.build`, serial/tiered tests):

```mermaid
flowchart LR
    W1["Wave 1 · Plan 101.1 (LuttyCore/Project: Model, PackageStore, PathResolver, LegacyImporter)"]
    W2A["Wave 2A · Plan 101.2-101.3 (App ProjectSessionStore, Library Injection, Teardown, File Menu, Info.plist)"]
    W2B["Wave 2B · Plan 103.1 + 104.1 (Core ProjectExportConfiguration + CLI --project & project commands)"]
    W3A["Wave 3A · Plan 102 (Project Hub UI, Adaptive Rail/Masthead, Project Settings, Tutorials, Capture flags)"]
    W3B["Wave 3B · Plan 103.2-103.4 (Unified Export Tab for Edit/Reel/Composite, Unified Queue, Coherent History)"]
    W4["Wave 4 · Plan 104.2 (Automation Scoping, Strict CLI Parity, Full E2E/Media/UI-Capture Pass, Docs)"]

    W1 --> W2A
    W1 --> W2B
    W2A --> W3A
    W2A --> W3B
    W2B --> W3B
    W3A --> W4
    W3B --> W4
```

### Workstream Summary & Size Estimates

| Wave | Plan Slice | Modules Touched | Size | Key Risk & Mitigation |
|---|---|---|---|---|
| **Wave 1** | 101.1 | `LuttyCore` only | M | **Risk:** Path remapping on moved projects corrupting `edits.sqlite` keys. **Mitigation:** Reuse `LibraryDatabase`'s transactional relink & write exhaustive temp-dir move tests before touching `LuttyApp`. |
| **Wave 2A** | 101.2 – 101.3 | `LuttyApp` lifecycle, `Scripts/build-app.sh` | L | **Risk:** Stale async tasks or `AVPlayer`/Capture leaks across Close/Switch Project. **Mitigation:** Deterministic `ProjectSessionStore` teardown checklist + explicit cancellation tests + memory-leak/ref-count assertions. |
| **Wave 2B** | 103.1, 104.1 | `LuttyCore`, `LuttyCLI` | M | **Risk:** Breaking existing `--workspace FILE` CLI tests. **Mitigation:** Keep `--workspace` path completely intact alongside `--project`, run full `Scripts/test_cli.py`. |
| **Wave 3A** | 102.1 – 102.3 | `LuttyApp` Hub & Navigation, `Scripts/ui-capture/` | M–L | **Risk:** Breaking existing capture tours, tutorials, or `⌘1`–`⌘9` muscle memory. **Mitigation:** Auto-scratch-project compatibility for `--capture-*` flags; disposable tutorial scratch projects; `Scripts/ui-capture` visual diff pass. |
| **Wave 3B** | 103.2 – 103.4 | `LuttyApp` Export, Batch, Unify, Composite, History | L | **Risk:** Touching `Sources/LuttyCore/Unify/` (owned by Unify thread). **Mitigation:** Strictly wrap public `UnifyCommit`/`UnifyOptions`/`UnifyWorkspace` APIs; flag any optional Unify core changes for Unify thread sign-off. |
| **Wave 4** | 104.2 | `LuttyApp` Automation, `Tests/`, `Scripts/test_cli.py`, Docs (`README.md`, `DESIGN.md`, `CLI.md`, `Plans/README.md`, `CHANGELOG.md`) | M | **Risk:** Parity or theme/a11y drift. **Mitigation:** Run every single automated gate in §5 below. |

---

## 5. Full Verification Matrix (End-of-Series Release Gate)

All commands run sequentially per `AGENTS.md` (checking `uptime` < 12, using default `.build` and `LUTTY_NATIVE_DEBUG=1`):

1. **Build:**
   - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh core`
   - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` — 0 errors, 0 warnings in `Sources/`.
2. **Static UI / Glossary / Inventory Checks:**
   - `python3 Scripts/check_theme_literals.py --check` — 0 HARD.
   - `python3 Scripts/check_accessibility.py --check` — 0 HARD.
   - `python3 Scripts/check_icon_only.py --check` — 0 HARD.
   - `python3 Scripts/check_glossary.py` — clean en-GB.
   - `python3 Scripts/test_section_inventory.py --self-test` — 0 problems.
   - `python3 -m json.tool Tests/Resources/cli-parity.json >/dev/null` — exit 0.
3. **Unit & Media Tests:**
   - `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` — 100% pass (new `ProjectStoreTests`, `ProjectPathResolverTests`, `ProjectTabPolicyTests`, `ProjectExportTests`, `LegacyImportTests`, all bounded with `.timeLimit` and synthetic 64×36 fixtures).
   - `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh media --filter 'Project|Export|Composite|Unify'` — verifies App/CLI rendered export parity across `.mediaEdit`, `.reel`, and `.composite` projects.
4. **CLI Parity & Integration:**
   - `LUTTY_NATIVE_DEBUG=1 LUTTY_PARITY_STRICT=1 python3 Scripts/test_cli.py --cli .build/debug/lutty-cli` — all existing scenarios + new `project_lifecycle`, `project_export_all_kinds`, `project_consolidate_and_move`, `project_legacy_import`, and strict `cli_parity` (0 mismatches).
5. **Visual / Headless UI Capture:**
   - `python3 Scripts/ui-capture/lutty_ui.py` capturing:
     - Project Hub (`--capture-hub`) in left-bias and right-bias layouts;
     - All 4 `ProjectKind` active shells showing tailored rail tabs & collapsed single-section mastheads;
     - Unified `Export` tab for `.mediaEdit` (single & mixed Photo+Video), `.reel`, and `.composite`;
     - `ProjectSettingsSheet` and `"← Back to Reel / Composite"` source-clip editing state.
6. **App Bundle & Finder Integration:**
   - `Scripts/build-app.sh` + `plutil -lint` on `Info.plist` confirming `.luttyproj` UTType & document-type registration; live GUI double-click `.luttyproj` in Finder check logged in `OPEN_ISSUES.md`.

---

## 6. Approved Owner Decisions Across Plans 101–104 (7 Dec 2026)

All 11 decisions below were approved by the owner on 7 Dec 2026:

| ID | Plan | Topic | Approved Choice |
|---|---|---|---|
| **D-1** | 101 | Save model for named `.luttyproj` | Continuous Auto-Save (WAL + debounced JSON) + explicit `⌘S` flush/checkpoint; Scratch projects prompt on Close/Quit. |
| **D-2** | 101 | Default save directory | Sibling of opened media folder (when folder-backed), else `~/Documents/Lutty Projects/`. |
| **D-3** | 101 | Primary `ProjectKind` set | 4 types: `Photo & Video`, `Reel`, `Talk & Composite`, `Live Stream` (+ optional helper tab toggles in `Project Settings`). |
| **D-4** | 101 | Capture takes location in saved projects | Inside `<Project>.luttyproj/takes/` by default (configurable in `Record › Save To`). |
| **D-5** | 101 | Startup behaviour | Open on Project Hub by default (with opt-in `Reopen last project` setting). |
| **D-6** | 102 | Inspector on Project Hub | Hidden on Home for calm full-canvas Hub (rail retains Home + bottom `Settings` / `Help`). |
| **D-7** | 102 | Rail label for `Compose` | Adapt label to `"Reel"` (`.reel`) and `"Composite"` (`.composite`). |
| **D-8** | 102 | Project Switcher placement | Leading slot of `PreviewTopStrip` + native titlebar/subtitle + `File` menu. |
| **D-9** | 103 | `Batch › Export` reconciliation | Merge all export settings into `Export` tab; keep a synced `"Export Selected (N)"` action card in `Batch`. |
| **D-10** | 103 | `Unify › Format` & `Composite › Output` | `Export` owns output format/codec/destination; `Compose` shows a compact summary row linking to `Export` (keeping canvas aspect switcher reachable while editing). |
| **D-11** | 103 | Reel & Composite export destination | Export straight to configured project destination folder (default `Exports/`), with opt-in `"Ask where to save each time"`. |
