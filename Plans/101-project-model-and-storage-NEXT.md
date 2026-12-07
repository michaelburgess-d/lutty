# Plan 101 — Project Architecture, `.luttyproj` Package Format, Persistence & Migration

> **Status:** Approved (7 Dec 2026) — In Progress on `feature/per-project-architecture`. Architectural foundation for converting Lutty from a global multi-silo workspace into a per-project macOS app.
> **Baseline audited:** `origin/main` (`e946033`, Lutty v1.1.0 — post UI-NEXT Waves 1–6, Refactor Phases A–D, and Plans 13/15/40/50/90).
> **Series:** **101 (Foundation & Storage)** → [102 (Project Hub & Adaptive Navigation)](102-project-hub-and-adaptive-navigation-UI-NEXT.md) → [103 (Unified Project Export & History)](103-unified-project-export-and-history-UI-NEXT.md) → [104 (CLI `--project`, Automation & Parity)](104-project-cli-automation-and-parity-NEXT.md).

---

## 1. Diagnosis: Why Lutty Behaves Like Seven Disconnected Apps Today

An audit of `origin/main` (`e946033`) confirms that Lutty currently has **no project boundary**. `LuttyApp` instantiates one process-wide singleton `Workspace` inside `AppWorkspaceOwner` (`Sources/LuttyApp/LuttyApp.swift:12-20`) with a single `WindowGroup`, no `CFBundleDocumentTypes` or UTType declarations in `Scripts/build-app.sh`, and no project commands in `FileMenuCommands` (`Open Folder…`, `Add Media Files…`, `Import Styles…`, `Quick Export`, `Start/Stop Recording`, `Record Steps` only).

Inside that one window, **seven independent state silos** coexist simultaneously, with five separate undo stacks (`HistoryDocument` in `Sources/LuttyCore/WorkspaceSurface.swift`), six unrelated export triggers, and incompatible persistence rules:

| # | Silo / Surface | UI Home (`origin/main`) | State Owner & Media Pool | Disk Persistence Today | Undo Stack | Output / Export Path |
|---|---|---|---|---|---|---|
| 1 | **Single-file / Folder Edit** | `Media`, `Styles`, `Picture`, `Audio`, `Text`, `Export` | `Workspace.currentFolder`, `media: [URL]`, `selection: URL?`, `decisions: [URL: Grade]`, 30+ `@Published` export flags | **Global** `~/Library/Application Support/Lutty/library.sqlite` keyed by absolute file path. Editing the same clip for two deliverables overwrites one global record. Open folder, filters, selection & export settings are **not saved**. | `.edits` (`EditHistory`, memory-only) | `Export` tab (`ExportPanel` → `Workspace.export()`), `Quick Export` (`⇧⌘E`), Export Sets, Carousel Split, Reel Cover, Poster Frame |
| 2 | **Batch Delivery** | `Batch` (grouped with `Workflows`) | `Workspace.batchSelection`, `batchApplyKind`, `batchExportMode` (`.files` / `.exportSet` / `.carousel`), `batchPhotoPresetID`, `batchVideoPresetID`, `batchCarouselOptions` | **Session-only** (references global `UserExportPresets.json`, `ExportSets/sets.json`, `WorkflowStore` recipes). Independent preset & destination (`export-batch/` fixed) from the `Export` tab. | `.edits` | `Batch › Export` (`BatchPanel` → fixed `export-batch/` beside source) |
| 3 | **Compose › Unify (Reel)** | `Compose` (`Page.unify`, `composeSection == .unify`) | `UnifyWorkspace`: `selection: [URL]` (independent of `Workspace.selection` and `batchSelection`), `options: UnifyOptions`, `prepared: Prepared?` | **Lost on quit** unless manually saved via `⋯ › Save Reel Settings…` (`UnifyCommit.write` dumping `files.json` + `options.json` into a chosen folder). | `.reel` (`UnifyHistory`) | Pinned `Export Reel…` in `UnifyPanel` (`NSSavePanel` + separate `UnifyWorkspace.exports` queue). Ignored by the `Export` rail tab. |
| 4 | **Compose › Composite** | `Compose` (`Page.unify`, `composeSection == .composite`) | `CompositeWorkspace` (owned inside `RecordWorkspace.composite`): `CompositeProject` (sources, roles, offsets, Plan 81 regions, scenes, layouts, titles, audio, output) | Auto-saved into **`libraryGlobal.compositeProjects`** in global `library.sqlite` (capped at 12; `[0]` silently restores on launch regardless of open folder!), plus manual `⋯ › Save JSON… / Load JSON…`. | `.composite` (`CompositeHistory`) | Pinned `Export Video…` in `CompositePanel` (`NSSavePanel` + `CompositeRender.export`). Ignored by the `Export` rail tab. |
| 5 | **Record › Capture** | `Record` (`recordSection == .capture`) | `RecordWorkspace`: device picks, `layoutID`, custom parts/styles, attachments, `saveDirectory`, formats, takes & `review: RecordTakeSummary?` | Global `Application Support/Lutty/Record/{part-styles,user-layouts,capture-active-layout}.json` + `UserDefaults` + take folders (`session.json`, `.mov`, `.wav`, `pointer.ndjson`). | `.recordCapture` | Writes raw take folder; Review offers `Continue in Composite` and `Quick Export…`. |
| 6 | **Record › Stream** | `Record` (`recordSection == .stream`) | `StreamWorkspace` (shares `RecordWorkspace` layouts & attachments): virtual display mode, programme focus, `isOnAir`, `recordToo` | Global `UserDefaults` + shared `Record/` layout JSONs. | `.recordCapture` | Live `CGVirtualDisplay` / output window + optional `Record too` take folder. |
| 7 | **Workflows & AI Generation** | `Batch \| Workflows` and `Media \| Cull \| AI` | `AutomationWorkspace` (`draft: AutomationWorkflow` v18 DAG, `runScope`), `GenerationWorkspace` (`drafts`, `jobs`, `cleanupSource`, `activePreviewJob`) | Global `Application Support/Lutty/Automations/workflows.json` (+ `.lutty-workflow.json` export); Global `GenerationLedger` SQLite + `Application Support/Lutty/Generation/`. | `.workflowGraph` (5th stack!) | `Run Workflow` (including `.exportPreset` nodes) / generated outputs (`Add to Media`). |

### Consequences of the Current Model
1. **Unambiguous Export is impossible:** One window can simultaneously hold an open photo folder, a checked batch selection, a 12-clip Unify reel, a 4-source Composite timeline, and a recorded take — yet clicking the **Export** rail tab only looks at `Workspace.selection` / `batchSelection`.
2. **Cross-project edit bleed:** Because `library.sqlite` is global and path-keyed, grading `IMG_0042.ARW` for an Instagram Reel overwrites the grade used in a Print portfolio, and `libraryGlobal.compositeProjects[0]` resurfaces in unrelated sessions.
3. **No portability or clean save/load:** Unify reels vanish on restart; export settings, batch selections, open folder, and active project context are not saved; `lutty-cli --workspace FILE` uses a separate JSON file that `LuttyApp` cannot open.
4. **Overwhelming chrome on launch:** Every user lands on all 11 rail tabs regardless of whether they are grading one photo, cutting a reel, recording a talk, or streaming live.

---

## 2. Target Architecture: One Project = One Deliverable

Every open session in Lutty is a **Project** with an explicit **Project Type (`ProjectKind`)**, its own isolated persistence package (`.luttyproj`), a tailored set of visible tabs ([Plan 102](102-project-hub-and-adaptive-navigation-UI-NEXT.md)), and **one unambiguous primary deliverable** ([Plan 103](103-unified-project-export-and-history-UI-NEXT.md)).

```mermaid
flowchart TD
    Hub["Opening Project Hub (No Active Project)"]
    Hub --> NewEdit["Photo & Video Edit (.mediaEdit)"]
    Hub --> NewReel["Reel / Unify (.reel)"]
    Hub --> NewComp["Talk & Composite (.composite)"]
    Hub --> NewStream["Live Stream (.stream)"]
    Hub --> OpenProj["Open .luttyproj / Recent"]

    NewEdit --> Session["ProjectSession (Owned by Window)"]
    NewReel --> Session
    NewComp --> Session
    NewStream --> Session
    OpenProj --> Session

    Session --> Pkg["Project Package (.luttyproj folder bundle)"]
    Pkg --> Manifest["project.json (Manifest + Tab Policy + Media Refs)"]
    Pkg --> DB["edits.sqlite (Project-scoped LibraryStore v2 WAL)"]
    Pkg --> KindPayload["unify.json | composite.json | record.json | batch.json"]
    Pkg --> ExpCfg["export.json (Unified ProjectExportConfiguration)"]
    Pkg --> OptMedia["media/ & takes/ (Managed or Recorded Media)"]

    Session --> Global["App-Global Libraries (Shared Read/Write)"]
    Global --> Settings["SettingsStore & Shortcuts"]
    Global --> Models["ModelStore & Caches (Preview/Analysis/Semantic)"]
    Global --> Assets["Style Library, AutoBias, User Export Presets, Export Sets, Workflows"]
```

### 2.1 Canonical Project Types (`ProjectKind`)

Located in `Sources/LuttyCore/Project/ProjectKind.swift`:

| `ProjectKind` rawValue | Display Name | Primary Deliverable ("What Export produces") | Starting Tab | Default Visible Tabs | Hidden by Default |
|---|---|---|---|---|---|
| `mediaEdit` | **Photo & Video** | Edited photo(s) / video clip(s) — current file, selected files (Photo+Video split presets), Carousel, or Export Set | `Media` | `Media` (`Media \| Cull \| AI`), `Styles`, `Picture`, `Audio`, `Text`, `Batch` (`Batch \| Workflows`), `Export` | `Record`, `Compose` (`Unify` & `Composite`) |
| `reel` | **Reel** | **One assembled Unify movie** rendered from ordered project photos, clips & soundtrack (with live per-clip edits from Styles/Picture/Audio/Text) | `Compose` (`Unify`) *(or `Media` while empty)* | `Media` (`Media \| Cull \| AI`), `Styles`, `Picture`, `Audio`, `Text`, `Compose` (**Unify only**), `Export` (**Reel Export**) | `Record`, `Batch`, `Composite` |
| `composite` | **Talk & Composite** | **One multi-source Composite movie** arranged from recorded Capture takes and/or imported camera/screen/slide/audio sources (with live per-source grading/audio cleanup) | `Compose` (`Composite`) *(or `Record › Capture` when empty & recording-first)* | `Record` (**Capture only**), `Media` (`Media \| AI`), `Styles`, `Picture`, `Audio`, `Compose` (**Composite only**), `Export` (**Composite Export**) | `Text` *(optional toggle; Composite has native Titles & Layout text)*, `Unify`, `Batch`, `Stream` |
| `stream` | **Live Stream** | **Live virtual display programme feed** (`On Air`) for Zoom/Meet/Teams/Slack, plus optional recorded takes (`Record too`) | `Record` (`Stream`) | `Record` (**Stream only**), `Media` (`Media` — backgrounds, slides, overlays, takes) | `Styles`, `Picture`, `Audio`, `Text`, `Compose`, `Batch`, `Export` |

**Core Invariants:**
- **Zero conflicting deliverables inside one project:** A project never simultaneously owns both an active Unify Reel and an active Composite Timeline as competing export targets.
- **Per-clip editing still works inside composition projects:** In `.reel` and `.composite`, selecting a source clip and adjusting it in `Styles`, `Picture`, or `Audio` edits that clip inside the project's own `edits.sqlite` — immediately updating the Reel or Composite preview without affecting any other project!
- **Optional Tool Toggles & Safe Cross-Project Handover:**
  - `ProjectManifest.enabledOptionalTabs` lets users opt into non-conflicting helper tabs (e.g., enabling `Workflows`, `Text`, or `AI` inside `.composite`, or hiding `Audio`/`Text` in a pure-photo `.mediaEdit` project).
  - Turning a shoot into a Reel or a Stream take into a Composite uses **"Create New Project From…"** (e.g., *"Create Reel Project from 6 Selected Clips…"*, *"Open Take in New Composite Project…"*) which copies/inherits the relevant `edits.sqlite` rows cleanly into the new project!
  - Explicit **Change Project Type…** in `Project Settings` converts a project in place (preserving any existing sidecar JSON files on disk in case the user converts back, while making clear which deliverable `Export` now targets).

---

## 3. State Boundary: Per-Project vs App-Global

Every existing store in Lutty v1.1.0 is explicitly assigned to **Per-Project** or **App-Global** so nothing leaks between projects and nothing useful is needlessly duplicated.

| Store / State | Current Location (`origin/main`) | New Scope | New Location / Behaviour |
|---|---|---|---|
| Per-file grades, crops, geometry, retouch, masks, depth, stabilisation, shot grades, text, timeline, audio, reelCover, marks, moments, enhance prefs, post notes, folder defaults | Global `~/Library/Application Support/Lutty/library.sqlite` (`LibraryStore.shared`) | **Per-Project** | `<Project>.luttyproj/edits.sqlite` via project-owned `LibraryStore(file:)` instance! Reuses 100% of v2 WAL `LibraryDatabase`. |
| Profile Grid drag order (`profileGridOrder`) | Global `libraryGlobal.profileGridOrder` | **Per-Project** | `edits.sqlite` (`library_meta`) or `project.json` inside `.luttyproj`. |
| Open folder, `includeSubfolders`, explicit added files, media list, active selection, `batchSelection`, media sort/group/kind/filters | Session-only on `Workspace` | **Per-Project** | `project.json` (`linkedFolder`, `mediaItems`, `viewState`) + `batch.json` (`selectedMediaIDs`). |
| Unify reel (`UnifyCommit`: ordered files + `UnifyOptions` + storyboard/NLE state) | Session-only on `UnifyWorkspace` (manual folder dump) | **Per-Project** | `<Project>.luttyproj/unify.json` (auto-persisted with project!). |
| Composite project (`CompositeProject`: sources, regions, scenes, layouts, titles, audio, output) | Global `libraryGlobal.compositeProjects` (capped at 12) | **Per-Project** | `<Project>.luttyproj/composite.json` (auto-persisted with project!). |
| Record Capture setup (chosen layout, custom layout edits, attachment slot refs, format settings, take index) | Global `Application Support/Lutty/Record/capture-active-layout.json` + `UserDefaults` | **Per-Project** *(device hardware preferences remain App-Global fallback)* | `<Project>.luttyproj/record.json` + takes saved inside `<Project>.luttyproj/takes/<take-id>/` (or custom take folder referenced relatively). |
| Stream setup (display preset, programme layout, overlays, `recordToo`) | Global `UserDefaults` | **Per-Project** | `<Project>.luttyproj/record.json` (`stream` section). |
| Export settings (active preset/set/carousel/destination/framing/DPI/metadata/codec/filename) | Session-only `@Published` fields on `Workspace` + `UnifyOptions` + `CompositeOutputSettings` + `WorkflowStore.lastExport` | **Per-Project** | `<Project>.luttyproj/export.json` (`ProjectExportConfiguration`). |
| Batch Apply state (`batchApplyKind`, selected workflow/recipe, Audio Match target) | Session-only on `Workspace` / `WorkflowStore` | **Per-Project** | `<Project>.luttyproj/batch.json`. |
| Project-local workflows & custom styles (optional snapshots) | Global only | **App-Global + Optional Project Copy** | Projects reference global IDs by default; `Consolidate / Make Self-Contained` embeds referenced `.cube` files, `CustomAdjustmentStyle` entries, and workflows into `<Project>.luttyproj/styles/` and `workflows/`. |
| User Settings (`SettingsStore`, `LuttySettings`, layout side, shortcuts, brush defaults, privacy, compute units) | `UserDefaults` / `SettingsStore.shared` | **App-Global** | Unchanged. |
| On-device ML Models (`ModelStore`), `PreviewCache`, `AnalysisCache` / `AnalysisArtifactStore` (`.lmask`, `.ldepth`, `.ltrack`), `SemanticIndexStore` | `Application Support/Lutty/Models`, `Caches/Lutty/` | **App-Global (Content-Addressed Cache)** | Shared safely across projects (keyed by file fingerprint + analysis revision). Optional archive toggle can pack `.lmask`/`.ldepth`/`.ltrack` blobs into `.luttyproj/analysis/` on Archive Export. |
| Style Library (imported `.cube` paths), `CustomAdjustmentStyle` library, `AutoBiasStore` (Personal Auto), `UserExportPresetStore`, `ExportSetsStore`, `Automations/workflows.json`, `WorkflowStore.recipes`, `PlaceNameStore`, `Record/` reusable part-styles & user-layouts | `Application Support/Lutty/...` | **App-Global Libraries** | Unchanged — reusable across all projects. |
| AI Generation credentials, model shelves & global ledger (`GenerationLedger`) | `Application Support/Lutty/Generation/` | **App-Global** *(outputs added to a project become `mediaItems` in that project, optionally copied into `media/generated/`)* | Unchanged credentials/ledger; project tracks generated files belonging to it in `project.json`. |
| Recent Projects list | New (extends `recentFolders`) | **App-Global** | `~/Library/Application Support/Lutty/recent-projects.json` (security-scoped bookmarks + cached kind/name/modified/thumbnail metadata). |

---

## 4. The `.luttyproj` Package Format (File in Finder, Folder on Disk)

Lutty registers `.luttyproj` as a **macOS Directory Package** (`UTType`: `com.michaelburgess-d.lutty.project`, conforming to `com.apple.package` and `public.directory`).

- **In Finder:** Displays as a single clickable Lutty Project document icon; double-clicking opens it directly in Lutty; moving/copying/AirDropping moves the entire project atomically.
- **In Terminal, Git, and CLI:** It is a plain directory containing human-readable JSON files and a standard SQLite WAL database (`lutty-cli --project MyShoot.luttyproj ...`).

### 4.1 Directory Layout

```text
SummerTrip.luttyproj/
├── project.json          # Canonical ProjectManifest (schemaVersion = 1, pretty-printed sorted JSON)
├── edits.sqlite          # Project-scoped LibraryStore (v2 WAL schema: media_edits, media_marks, media_moments, media_post_notes, folder_defaults, etc.)
├── edits.sqlite-wal      # Transient SQLite WAL (checkpointed & truncated on save/close/quit)
├── edits.sqlite-shm      # Transient SQLite SHM
├── export.json           # Unified ProjectExportConfiguration for this project's kind
├── unify.json            # Present for .reel (and preserved if converted): UnifyCommit + NLE tweaks
├── composite.json        # Present for .composite (and preserved if converted): CompositeProject (v1)
├── record.json           # Present for .composite / .stream: capture layout overrides, attachments, takes manifest, stream settings
├── batch.json            # Present for .mediaEdit: selection IDs, batch apply settings, pinned workflow IDs
├── thumbnail.jpg         # Lightweight ≤ 480 px poster updated on save/close for instant Project Hub cards & Quick Look
├── styles/               # Optional embedded .cube / custom styles (populated by Consolidate / Self-Contained mode)
├── workflows/            # Optional project-local .lutty-workflow.json files
├── media/                # Optional managed media copies (when mediaStorageMode == .managed or Consolidated)
├── takes/                # Recorded Capture / Stream takes (each <take-id>/session.json + camera.mov + screen.mov + voice.wav + pointer.ndjson)
└── .project.lock         # POSIXFileLock (LuttyFoundation) — single-writer cross-process guard shared by LuttyApp and lutty-cli
```

### 4.2 `project.json` Schema (`ProjectManifest`, Version 1)

Follows `LibraryModels.swift`'s strict forward-compatibility rules (unknown keys preserved via `LibraryJSONValue`, capability gating via `requiredCapabilities`, atomic `0o700` dir / `0o600` file writes, `O_NOFOLLOW` symlink rejection):

```swift
public struct ProjectManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var kind: ProjectKind
    public var createdAt: Date
    public var modifiedAt: Date
    public var mediaStorageMode: MediaStorageMode      // .referenced | .managed
    public var linkedFolder: ProjectFolderRef?          // Optional watched folder backing the project
    public var mediaItems: [ProjectMediaRef]            // Explicit & discovered media references
    public var includesExamples: Bool                   // True if bundled samples were loaded into this project
    public var tabPolicy: ProjectTabOverrides           // Optional user show/hide overrides within kind constraints
    public var viewState: ProjectViewState              // Last active page, selected media ID, sort/group/filter
    public var requiredCapabilities: Set<String>        // Forward-compat gate matching LibraryCapability discipline
    public var unknownFields: [String: LibraryJSONValue]
}
```

### 4.3 Resilient Media Path Resolution (`ProjectPathResolver`)

Originals remain untouched in place by default (`mediaStorageMode = .referenced`), preserving Lutty's read-only camera card guarantee (`DESIGN.md`). Each `ProjectMediaRef` stores:
- `id: UUID` (stable project-local media identifier)
- `packageRelativePath: String?` (e.g., `media/IMG_0042.ARW` or `takes/2026-12-07_0912/camera.mov`)
- `siblingRelativePath: String?` (relative to `packageURL.deletingLastPathComponent()`, e.g., `../Footage/IMG_0042.ARW` — so moving a folder that contains both `Footage/` and `Edit.luttyproj` keeps every link intact!)
- `absolutePath: String` (canonical standardized path fallback)
- `bookmarkData: Data?` (macOS security-scoped bookmark; handles Finder moves/renames on the same volume)
- `fingerprint: UnifyFileFingerprint?` (inode/size/mtime/volume identity for verification and relinking)

**Resolution order on project open:**
1. `packageRelativePath` (if present and exists inside package, rejecting `..` escape / symlinks outside package).
2. `siblingRelativePath` (resolved relative to package's parent directory, verified against fingerprint or existence).
3. `bookmarkData` (resolved without UI; if stale, updated silently on next save).
4. `absolutePath` (skipping unmounted volumes via `VolumeSpace.isUnmountedVolumePath`).
5. Unresolved → surfaced cleanly in `Media › Missing Media` with one-click `Locate…` / `Locate Folder…` (which batch-relinks all sibling missing files in the moved folder!).

**Path Keying inside `edits.sqlite`:**
- `edits.sqlite` keeps `LibraryDatabase`'s proven normalized path keys for runtime speed, and `ProjectPackageStore` runs a fast path-remapping pass on open whenever a `ProjectMediaRef` resolves to a new location (e.g., after moving `Shoot/` + `Shoot.luttyproj` to another Mac!), reusing `LibraryDatabase`'s existing relink primitives so zero grades, marks, moments, or post notes are ever lost!

### 4.4 Consolidate / Self-Contained Archive (`File › Consolidate Media into Project…`)
- Optional explicit command (or toggle when creating a project via `Save As…` / `Create Project…`).
- Copies (using APFS clonefile `copyItem` where on the same volume for near-zero disk overhead!) all referenced media, soundtrack files, Composite attachments, and imported `.cube` LUTs into `media/` and `styles/`, rewrites `packageRelativePath`, and verifies fingerprints before committing `project.json`.
- Recorded takes from `Record › Capture` and `Record › Stream (Record too)` default to saving inside `<Project>.luttyproj/takes/` for saved projects (or user's configured Recordings folder for scratch projects, automatically moved/linked when saving the scratch project!).

---

## 5. Project Lifecycle: Scratch Projects, Save/Load, Teardown & Legacy Migration

### 5.1 Zero-Friction Start: Scratch (Untitled) Projects
Users should never hit a mandatory Save dialog just to drop a photo onto Lutty or click `Load Examples`.
- Starting a project without choosing a destination creates a **Scratch Project** backed by `~/Library/Application Support/Lutty/Scratch/<uuid>.luttyproj/`.
- It behaves identically to a saved project (isolated `edits.sqlite`, adaptive tabs, unified Export), with `isScratch == true` and window title `"Untitled Photo & Video — Unsaved"` (or `"<FolderName> — Unsaved"` when opened via `Open Folder`).
- **Saving a Scratch Project (`⌘S` / `Save Project…`):** Opens `NSSavePanel` (`<name>.luttyproj`), checkpoints `edits.sqlite` WAL, atomically moves/copies the scratch package to the chosen URL, sets `isScratch = false`, updates `NSWindow.representedURL`, and adds to Recent Projects.
- **Closing/Switching/Quitting a Scratch Project:**
  - If untouched (`!hasUserMutations`, e.g., opened examples just to browse): discards scratch bundle cleanly with no alert.
  - If edited: native alert — **"Do you want to save changes to ‘Untitled Reel’?"** with **Save…** (`⌘S`), **Don't Save**, and **Cancel**.
- **Crash Recovery:** On next launch, any non-empty abandoned Scratch packages with mutations (whose `.project.lock` is not held by a running process) appear in a subtle recovery banner on the Project Hub: *"Restore unsaved project ‘Untitled Reel’ from 09:14?"* with **Restore** / **Discard**.

### 5.2 Save Model for Named `.luttyproj` Packages (Owner Decision D-1)
- **Recommended (Option A — Continuous Auto-Save + Explicit Save/Checkpoint):**
  - Once saved to `<name>.luttyproj`, mutations persist continuously via debounced SQLite WAL + atomic JSON writes (matching Lutty's existing `scheduleLibraryWrite()` cadence), so a crash or power loss never loses edits.
  - `⌘S` (**Save**) flushes pending mutations immediately, checkpoints the WAL, refreshes `thumbnail.jpg`, and writes a clean `modifiedAt` stamp (showing `"Saved"` briefly in the status tray).
  - `⇧⌘S` (**Save As…**) clones the package to a new `.luttyproj` path (optionally consolidating media) and switches to it.
  - `File › Duplicate Project…` creates an independent copy on disk.
  - `File › Close Project` (`⌘W` when a project is open) flushes, stops players/recorders/jobs, checkpoints & closes `edits.sqlite`, releases `.project.lock`, and returns smoothly to the Project Hub.
- **Alternative (Option B — Explicit Dirty Save with Revert to Saved):**
  - Stages edits in a session copy inside `Scratch/` and only commits back to `<name>.luttyproj` on `⌘S`, enabling `File › Revert to Saved`. Higher disk churn for large `edits.sqlite` and takes, and breaks live CLI+App inspection unless saved. *(Documented in §8 for owner confirmation.)*

### 5.3 Clean Session Teardown & Hardware Release (`ProjectSession`)
Today, `Workspace` holds dozens of long-lived subsystems (`AVPlayer`, `CompositePlaybackEngine`, `RecordLiveCaptureCoordinator`, `StreamWorkspace.VirtualDisplay`, `FolderWatcher`, `CullController`, `MomentsController`, `BackgroundJobs`, `LibraryStore.shared`).
Switching or closing a project MUST execute a deterministic **Teardown Pipeline** (`Workspace.closeCurrentProject()`):
1. Check active blockers: recording in progress, stream On Air, or active exports/renders — prompt user cleanly (reusing `ExportAppDelegate`'s confirmation logic!).
2. Cancel pending async tasks (`folderScan`, `missingReconcileTask`, `folderEnhance`, `folderAnalyze`, `refreshTask`, `thumbnailTask`, `autoTask`, `smartMaskTask`, `depthTask`, `stabilisationTask`, `exportPreview`).
3. Pause & detach players (`AVPlayer`, `MultiPreview`, `UnifyWorkspace.player`, `CompositePlaybackEngine`, `RecordReviewPlaybackController`), stop `FolderWatcher`, tear down live Capture preview & Stream `VirtualDisplay`.
4. Flush all pending project mutations (`edits.sqlite`, `project.json`, kind sidecar JSON, `export.json`), update `thumbnail.jpg`, run `projectLibraryStore.checkpointAndClose()`, and release `.project.lock`.
5. Reset in-memory `Workspace` project state (or swap the `ProjectSession` instance cleanly) and return to `ProjectHub` or mount the newly opened project!

### 5.4 Refactoring `Workspace` Without Breaking v1.1.0 Performance Optimizations
In v1.1.0 (`origin/main`), `Workspace` was heavily optimized in Refactor Phases A–D (isolated `@Observable` stores: `LayoutStore`, `EnhanceStore`, `StylePreviewStore`, `ViewportZoomStore`, `ExportProgressStore`, `SearchFilterStore`, `WorkspaceStartupStore`, plus `AppWorkspaceOwner`).
To preserve zero redraw regressions:
- Introduce **`ProjectSessionStore`** (`@MainActor @Observable` in `Sources/LuttyApp/Project/ProjectSessionStore.swift`) owning `activeProject: ActiveProject?` (id, URL, manifest, `isScratch`, `saveState`, `tabPolicy`, `packageStore`, `libraryStore: LibraryStore`), `recentProjects: [RecentProjectEntry]`, and `recoverableScratchProjects: [ScratchProjectSummary]`.
- Replace hardcoded `LibraryStore.shared` calls in `WorkspaceLibrary.swift` with `activeLibraryStore: LibraryStore` (pointing to the active project's `edits.sqlite`).
- Keep `LibraryStore.shared` strictly for **legacy read-only import** and **global migration**.
- Scope `UnifyWorkspace`, `CompositeWorkspace`, `RecordWorkspace`, `StreamWorkspace` initialization and reset hooks directly to `ProjectSessionStore` transitions (`mountProject(_:)` / `teardownProject()`).

### 5.5 Non-Destructive Legacy Migration (v1.1.0 → Per-Project)
Existing Lutty users have valuable edits in `~/Library/Application Support/Lutty/library.sqlite` and saved projects in `libraryGlobal.compositeProjects`:
1. **Global `library.sqlite` is NEVER deleted or overwritten** by migration — it stays intact as a read-only legacy store.
2. **Legacy Folder Edits Import:** When a user chooses `Open Folder as Project…` (or opens a folder from `Recent Folders`), `LegacyLibraryImporter` checks global `library.sqlite` (read-only) for edits/marks/moments/postNotes/folderDefaults matching files in that folder. If found, it seeds the new project's `edits.sqlite` (with a clear banner: *"Imported existing Lutty edits for 14 files into this project"* + one-click *"Start Fresh (Discard Imported Edits)"* option).
3. **Legacy Composite Projects Import:** On first launch after upgrade, if `libraryGlobal.compositeProjects` is non-empty, the Project Hub shows a dismissible banner: *"Found N saved Composite project(s) from an earlier version — Import as `.luttyproj`?"* creating clean `<name>.luttyproj` packages in `~/Documents/Lutty Projects/` (or a user-chosen folder).
4. **Legacy Unify Settings & Composite JSON Open:** `File › Open Project…` also accepts legacy `.composite.json` files and Unify recipe folders (`files.json` + `options.json`), importing them cleanly into a new `.composite` or `.reel` scratch project!

### 5.6 macOS System Integration (`Info.plist`, Finder, Dock, File Menu)
- **`Scripts/build-app.sh` (`Info.plist`):** Add `CFBundleDocumentTypes` (Editor role, `LSItemContentTypes: [com.michaelburgess-d.lutty.project]`, `LSTypeIsPackage: true`) and `UTExportedTypeDeclarations` (`com.michaelburgess-d.lutty.project`, conforming to `com.apple.package`, extension `luttyproj`).
- **`ExportAppDelegate` (`Sources/LuttyApp/ExportAppDelegate.swift`):** Implement `application(_:open urls:)` so double-clicking a `.luttyproj` in Finder or dropping it onto the Dock icon opens that project cleanly (prompting to save/close any unsaved scratch project first).
- **Window Title & Proxy Icon:** Set `window.title = project.displayName`, `window.subtitle = project.kind.displayName` (macOS 14+ native subtitle!), `window.representedURL = project.packageURL` (for saved projects, giving native Finder path popover & drag proxy icon for free!), and `window.isDocumentEdited = project.hasUnsavedChanges`.
- **`File` Menu (`FileMenuCommands` in `Sources/LuttyApp/LuttyApp.swift`):**
  - `New Project…` (`⇧⌘N`) — opens Project Hub / New Project sheet
  - `Open Project…` (`⇧⌘O`) — opens `.luttyproj` (and legacy `.composite.json`)
  - `Open Recent` submenu — recent `.luttyproj` projects + `Clear Menu`
  - `Open Folder as Project…` (`⌘O`)
  - `Add Media Files…` (`⌘I` — disabled when no project is open, or starts scratch project)
  - `Import Styles…`
  - Divider
  - `Save Project` (`⌘S`) / `Save Project As…` (`⇧⌘S`) / `Duplicate Project…` / `Consolidate Media into Project…`
  - `Project Settings…` (`⌥⌘,`) — rename, change type, toggle optional tabs, view storage mode & disk size
  - `Close Project` (`⌘W` when project is open; returns to Project Hub)

### 5.7 Multi-Window Roadmap (Staged Prudently)
- **Phase 1 (Plans 101–104):** One active project per app window with instant, leak-free `Close / Switch Project` and clean `ProjectSessionStore` isolation. Avoids any singleton entanglement while keeping Capture/Stream hardware ownership rock-solid.
- **Phase 2 (Follow-on):** Per-window `Workspace` instances inside `WindowGroup(id: "project", for: URL.self)` (dropping the singleton `AppWorkspaceOwner`) + a `HardwareSessionLease` actor in `LuttyRecord` so at most one window owns active Capture/Stream hardware at a time (with a clear banner *"Camera & Stream are active in ‘Keynote Talk’ — Take Over"* in any second window).

---

## 6. Staged Implementation Plan & File Ownership

Designed for safe parallel/sequential work per `AGENTS.md` (≤ 2 compiling agents, `LuttyCore` before `LuttyApp`):

| Stage | Module & Owned Files | Key Deliverables |
|---|---|---|
| **101.1 — Core Project Model & Package Store** | `Sources/LuttyCore/Project/` (new: `ProjectKind.swift`, `ProjectTabPolicy.swift`, `ProjectManifest.swift`, `ProjectMediaRef.swift`, `ProjectPathResolver.swift`, `ProjectPackageStore.swift`, `RecentProjectsStore.swift`, `LegacyLibraryImporter.swift`) | `ProjectKind`, `ProjectManifest` v1 (forward-compat `unknownFields` + `requiredCapabilities`), atomic `.luttyproj` read/write with `POSIXFileLock`, `LibraryStore(file:)` mounting, path resolver + relink, `Consolidate`, `RecentProjectsStore`, legacy importer. Unit tests in `Tests/LuttyCoreTests/ProjectStoreTests.swift`. |
| **101.2 — Workspace Project Lifecycle & Library Injection** | `Sources/LuttyApp/Project/ProjectSessionStore.swift`, `Workspace.swift`, `WorkspaceLibrary.swift`, `WorkspaceLoading.swift`, `WorkspaceComposite.swift`, `UnifyWorkspace.swift`, `Record/RecordWorkspace.swift`, `Record/StreamWorkspace.swift` | Replace `LibraryStore.shared` in `WorkspaceLibrary` with project-scoped `activeLibraryStore`; wire `unify.json`, `composite.json`, `record.json`, `batch.json` load/auto-save; implement deterministic `mountProject(_:)` / `closeCurrentProject()` teardown; scratch project lifecycle & crash recovery. |
| **101.3 — macOS Document Integration & File Menu** | `Scripts/build-app.sh`, `Sources/LuttyApp/ExportAppDelegate.swift`, `Sources/LuttyApp/LuttyApp.swift`, `Sources/LuttyApp/WorkspaceView.swift` (window title / `representedURL` / dirty dot) | UTType `.luttyproj` registration, Finder double-click / Dock drop open, native titlebar + proxy icon, complete `File` menu (`New`, `Open`, `Recent`, `Save`, `Save As`, `Duplicate`, `Consolidate`, `Project Settings`, `Close`), quit handling for unsaved scratch projects. |

---

## 7. Verification Gates

- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh core` and `Scripts/build.sh all` — 0 errors, 0 warnings in `Sources/`.
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'ProjectStore|LibraryStore'` — covers:
  - `.luttyproj` atomic create/read/write, corrupt-JSON refusal, symlink escape refusal, forward-compat unknown keys & capability rejection, `POSIXFileLock` busy contention.
  - Project isolation: editing the same media URL in Project A and Project B keeps completely independent grades/marks/moments/postNotes in each project's `edits.sqlite`.
  - Moved-folder resilience: moving a parent directory containing `Media/` + `Edit.luttyproj` resolves every `siblingRelativePath` and remaps `edits.sqlite` cleanly without missing media.
  - Consolidate Media: copies/clones media & styles into package and opens cleanly even after original folder is removed.
  - Scratch project creation, promotion to named `.luttyproj`, untouched auto-discard, and abandoned crash recovery.
  - Legacy import: imports edits from a synthetic v2 global `library.sqlite` and `compositeProjects` without mutating the legacy DB.
- Verify packaged `.app` (`Scripts/build-app.sh`) has valid `CFBundleDocumentTypes` + `UTExportedTypeDeclarations` via `plutil -lint` and `mdls` / LaunchServices check.

---

## 8. Approved Owner Decisions (7 Dec 2026)

All recommended options below are **approved**:

| ID | Decision | Approved Choice |
|---|---|---|
| **D-1** | **Save model for named `.luttyproj` packages** | **Continuous Auto-Save + explicit `⌘S` flush/checkpoint** (matches SQLite WAL, zero crash loss; Scratch projects prompt on Close/Quit; `Save As…` / `Duplicate` for branching). |
| **D-2** | **Default folder for `New Project…` / `Save Project…`** | Sibling of opened media folder when folder-backed, falling back to `~/Documents/Lutty Projects/` (created on first save; `NSSavePanel` remembers last chosen directory). |
| **D-3** | **Project Types set** | **4 primary types:** `Photo & Video`, `Reel`, `Talk & Composite`, `Live Stream` (with optional helper tab toggles in `Project Settings`). |
| **D-4** | **Default media storage for `Record › Capture` takes inside a saved `.luttyproj`** | Store takes inside `<Project>.luttyproj/takes/` so a Talk & Composite project is self-contained by default (with option in `Record › Save To` to use an external directory). |
| **D-5** | **Auto-reopen last project on launch** | **Off by default** — always open cleanly on the Project Hub with the last project first in Recent Projects (plus an opt-in `Settings › Interface › Reopen last project on launch` toggle). |
