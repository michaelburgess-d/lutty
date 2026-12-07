# Plan 103 — Unified Project Export, Deliverable Clarity & Coherent Undo/History

> **Status:** Approved (7 Dec 2026) — In Progress on `feature/per-project-architecture`. Resolves the core ambiguity of what **Export** exports and unifies project queues and undo/redo semantics.
> **Depends on:** [Plan 101 — Project Model & Storage](101-project-model-and-storage-NEXT.md), [Plan 102 — Project Hub & Adaptive Navigation](102-project-hub-and-adaptive-navigation-UI-NEXT.md).
> **Follow-on:** [Plan 104 — CLI, Automation & Parity](104-project-cli-automation-and-parity-NEXT.md).
> **Baseline audited:** `origin/main` (`e946033`, Lutty v1.1.0).
> **Ownership note (`AGENTS.md` / `UNIFY-RESUME.md`):** `Sources/LuttyCore/Unify/` is owned by the Unify thread. This plan wraps public `UnifyCommit` / `UnifyOptions` / `UnifyWorkspace` APIs without modifying `Sources/LuttyCore/Unify/`; any optional deeper Unify core additions require Unify-thread sign-off.

---

## 1. Why: Six Competing Export Surfaces & Five Competing Undo Stacks

In Lutty v1.1.0 (`origin/main`), "Export" means **six different things** depending on which panel you happen to be looking at, and **none of them know about the others**:

1. **`Export` rail tab (`ExportPanel.swift` / `WorkspaceExport.swift`):** Exports `Workspace.selection` (or `Selected` / `Shown` / `Picked` files) through a single preset, Export Set, Carousel Split, Reel Cover, or Poster Frame. Completely ignores Unify, Composite, Record takes, and Batch's dual Photo+Video presets.
2. **`Batch › Export` (`BatchPanel.swift`):** Exports `batchSelection` with **separate independent state** (`batchExportMode`, `batchPhotoPresetID`, `batchVideoPresetID`, `batchCarouselOptions`, hardcoded `export-batch/` destination). Changing a preset or destination in `Export` does not affect `Batch › Export`, and vice versa.
3. **`Compose › Unify` (`UnifyPanel.swift` / `UnifyWorkspace.swift`):** Has its own pinned **`Export Reel…`** button, its own `NSSavePanel` destination prompt, its own `Format` section (`UnifyOptions.canvas/codec`), and its own `UnifyWorkspace.exports` queue — completely disconnected from the `Export` rail tab and `ExportQueue`!
4. **`Compose › Composite` (`CompositePanel.swift` / `CompositeWorkspace.swift`):** Has its own pinned **`Export Video…`** button, its own `NSSavePanel`, its own `Output` section (`CompositeOutputSettings`), and its own `CompositeWorkspace.exportVideo(...)` progress/cancel UI — again completely disconnected from the `Export` rail tab!
5. **`Record › Capture › Review` (`RecordReview.swift`):** Has its own **`Quick Export…`** for a single take.
6. **Menu bar `File › Quick Export` (`⇧⌘E`):** Replays `WorkflowStore.lastExport`, which ONLY knows about single-file/batch presets — never your active Reel or Composite!

Meanwhile, `HistoryDocument` (`Sources/LuttyCore/WorkspaceSurface.swift:129-140`) maintains **five independent undo stacks** (`.edits`, `.reel`, `.composite`, `.recordCapture`, `.workflowGraph`) whose active target silently flips as you switch tabs!

---

## 2. Core Contract: `Export` Always Exports the Active Project

With [Plan 101](101-project-model-and-storage-NEXT.md) and [Plan 102](102-project-hub-and-adaptive-navigation-UI-NEXT.md) enforcing **One Project = One `ProjectKind` = One Deliverable**, the **`Export` rail tab** becomes the **single, authoritative delivery surface for the active project**, backed by one persisted `<Project>.luttyproj/export.json` (`ProjectExportConfiguration`).

```mermaid
flowchart LR
    Proj["Active Project (ProjectKind)"]
    Proj -->|".mediaEdit"| MediaExp["Export Tab: Media Delivery (Current / Selected / Shown / Picked · Single, Split Photo+Video, Carousel, Export Set)"]
    Proj -->|".reel"| ReelExp["Export Tab: Reel Delivery (Unify Movie · Aspect, Codec, HDR, Audio, Preflight, Destination)"]
    Proj -->|".composite"| CompExp["Export Tab: Composite Delivery (Composite Movie · Size, FPS, Codec, HDR, Audio Mix, Preflight, Destination)"]
    Proj -->|".stream"| StreamOut["Live On Air (Export tab hidden; recorded takes offer Take Quick Export or Spawn Composite)"]

    MediaExp --> Queue["Unified ProjectExportQueue (Export › Queue + Jobs Tray + Share / Photos / Reveal)"]
    ReelExp --> Queue
    CompExp --> Queue
```

### 2.1 `ProjectExportConfiguration` (`Sources/LuttyCore/Project/ProjectExportConfiguration.swift`)

Persisted inside `<Project>.luttyproj/export.json` (schema version 1, lossless `unknownFields`):

```swift
public struct ProjectExportConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int = 1
    public var destination: ProjectExportDestination   // .projectExportsFolder | .besideSource | .customFolder(ProjectFolderRef)
    public var filenameTemplate: String?               // Optional custom stem / naming rule; defaults per kind
    public var mediaEdit: MediaEditExportSettings      // Scope, mode (.singleOrSplit, .exportSet, .carousel), photoPresetID, videoPresetID, framing, DPI, colour, metadata/GPS, carousel split, reel cover, post-notes sidecar
    public var reel: ReelExportSettings                // Mirrors/drives Unify output: destination filename, codec/HDR/canvas/fps summary, metadata, Share/Photos handoff
    public var composite: CompositeExportSettings      // Mirrors/drives Composite output: destination filename, container/codec/HDR/size/fps summary, metadata, Share/Photos handoff
    public var unknownFields: [String: LibraryJSONValue] = [:]
}
```

**Default Export Destination Rule (Consistent & Predictable):**
- **Saved `.luttyproj` project:** Defaults to `<project-parent>/Exports/<Project Name>/` (for `.mediaEdit`) or `<project-parent>/Exports/<Project Name>.mp4` (for `.reel` and `.composite`). Users can switch to `"Beside each source (export/)"` (for `.mediaEdit`) or `"Choose Folder…"` once per project — saved in `export.json`!
- **Scratch (unsaved) project opened from a folder:** Keeps existing Lutty behaviour (`<open-folder>/export/` or `Documents/export/` for bundled examples) so zero existing muscle memory breaks.

---

## 3. Per-Project-Type `Export` Tab Design

### 3.1 `Photo & Video` Project (`.mediaEdit`) — Reconciling `Export` & `Batch › Export`

Today, having both an `Export` tab (with `Selected files` scope!) AND a `Batch › Export` section (with its own separate Photo+Video presets, Carousel mode, and hardcoded `export-batch/` destination) is Lutty's single biggest source of export confusion.

**Unified Design (Owner Decision D-9):**
1. **`Export` tab owns ALL file delivery for `.mediaEdit` projects:**
   - **Pinned `PrimaryActionHeader` (`UXP-2`):** Always states exact target, count, presets, and destination:
     - Single file: **`Export`** · `"IMG_0042.ARW · Instagram Feed 4:5 · → Exports/Product Shoot/"`
     - Mixed selection: **`Export 12 Files`** · `"8 photos → Web Crisp 2048 · 4 videos → YouTube 1080p · → Exports/Product Shoot/"`
     - Carousel: **`Export Carousel (6 Slides)`** · `"Feed 4:5 · Profile Grid order · → Exports/Product Shoot/"`
     - Export Set: **`Export Set (9 Outputs)`** · `"Video + Vertical + Poster · 3 selected files"`
   - **Top Mode & Scope Control (first thing inside `Export`):**
     - **Export which files:** `Current file` | `Selected files (N)` | `Shown files (X of Y)` | `Picked files (K)` (live counts from `exportScopedURLs(for:)`, zero counts disabled with UXP-9 reason).
     - **Delivery format:** `Presets` | `Carousel` | `Export Sets`.
   - **Unified Photo + Video Preset Handling:**
     - When the chosen scope contains **only photos**, shows the **Photo** preset grid and Photo Output Settings (Plan 59).
     - When the chosen scope contains **only videos**, shows the **Video** preset grid and Video Output Settings.
     - When the chosen scope contains **both photos and videos** (e.g. `Selected files (12): 8 photos, 4 videos`), automatically surfaces the **two-line Photo → / Video → assignment summary** (from Plan 74 UX-100) right above `Photo | Video` segments so one `Export` tab delivers mixed shoots cleanly without needing a second export UI in `Batch`!
   - **Stage Preview Truth (`UXP-13`):** Shows the live pixel-exact `exportPreviewPlan` for the current file with passive stage label (`"Export preview · Feed 4:5 · 1080 × 1350 · padded"` or `"Export preview · 1 of 12 selected"`).
   - **Framing, Safe Zones, Carousel Split, Reel Cover, Post Notes & Preflight:** Stay cleanly in `Export › Output Settings` and `Export › Post Notes` (preserving 100% of Plans 59, 74, 84–88).
2. **What happens to the `Batch` tab?**
   - `Batch` becomes crisp, single-purpose **Batch Editing & Workflows**:
     - `Selection` (with counts & quick pickers)
     - `Apply` (`Enhance` / `Copied Edits` / `Recipe` / `Workflow`)
     - `Audio Match` (Plan 22)
     - `Shot Match` (Plan 31)
   - At the top/bottom of `Batch`, a single clean **Export Selected** summary card mirrors the active `ProjectExportConfiguration` (e.g., `"Ready to export 12 selected files · Photos → Web Crisp 2048 · Videos → YouTube 1080p"`) with **`Export 12 Files`** (running the exact same `workspace.exportProject(scopeOverride: .selected)`) and **`Configure in Export →`**!
   - **Result:** ZERO duplicated preset state (`batchPhotoPresetID` / `batchVideoPresetID` / `batchCarouselOptions` merge into `ProjectExportConfiguration.mediaEdit`!). One source of truth!

### 3.2 `Reel` Project (`.reel`) — `Export` Exports the Unify Reel

When `project.kind == .reel`:
- **Stage Canvas on the `Export` tab:** Shows the **Unify Reel preview** (current storyboard frame or rendered draft player with aspect-ratio framing and safe-zone overlay — NOT a stray unrelated single photo from `Workspace.selection`!).
- **Passive Stage Label:** `"Reel Export preview · 1080 × 1920 · 9:16 · 0:34 (11 shots)"`.
- **Pinned `PrimaryActionHeader`:**
  - Button: **`Export Reel`**
  - Consequence line: `"Summer Trip.mp4 · 1080×1920 · 30 fps · H.264 SDR · 0:34 · → Exports/"`
  - Blocked reasons (clickable links): `"Add at least one photo or clip — Open Reel"` / `"Fix unreadable clip — Open Reel"`.
- **Inspector Sections on `Export` (all reading/writing `unify.options` + `export.json`):**
  1. **Reel Format** (`export.reel.format` — canvas/aspect destination preset, resolution, FPS, codec H.264/HEVC, SDR/HLG dynamic range, fill mode — *the exact same model fields currently in `unify.format`!*).
  2. **Output & Destination** (`export.reel.destination` — filename, output folder defaulting to `<project-parent>/Exports/`, collision policy, metadata privacy, live example path `"e.g. Summer-Trip.mp4"`).
  3. **Preflight & Summary** (`export.reel.preflight` — shot count, total duration, soundtrack status, estimated file size, platform checks such as Instagram Reel length / HLG compatibility, missing ML models).
  4. **Post Notes** (`export.postNotes` — project-level caption & alt text for the finished Reel, with `Write caption .txt sidecar` option).
  5. **Export Queue** (`export.queue` — unified queue with live progress, Cancel, `Reveal in Finder`, `Share…`, `Save to Photos`).
- **Synchronisation with `Compose` (`UnifyPanel`):**
  - `UnifyPanel`'s pinned header keeps a convenient **`Export Reel`** button whose consequence line reads from the **exact same `ProjectExportConfiguration`** (with a `Configure…` link jumping straight to the `Export` tab!). It no longer pops an unrelated `NSSavePanel` every time unless `"Ask where to save every time"` is enabled in Output & Destination!
  - An explicit secondary menu item inside `Export › ⋯` (`"Export Current Source Clip Only…"`) allows exporting one raw graded clip if ever needed, clearly distinguished from the project deliverable.

### 3.3 `Talk & Composite` Project (`.composite`) — `Export` Exports the Composite Video

When `project.kind == .composite`:
- **Stage Canvas on the `Export` tab:** Shows the **Composite programme canvas** (`CompositeStage` frame/player at exact output aspect & resolution with safe-zone overlay).
- **Passive Stage Label:** `"Composite Export preview · 1920 × 1080 · 30 fps · 14:22 (8 scenes)"`.
- **Pinned `PrimaryActionHeader`:**
  - Button: **`Export Composite`**
  - Consequence line: `"Q4-Demo.mp4 · 1920×1080 · 30 fps · H.264 SDR · 14:22 · → Exports/"`
  - Blocked reasons (clickable links): `"Add at least one source — Open Sources"` / `"Missing source file — Relink"`.
- **Inspector Sections on `Export` (all reading/writing `composite.project.output` + `export.json`):**
  1. **Video & Audio Output** (`export.composite.output` — resolution preset 1080p/4K/Vertical, frame rate, container MP4/MOV, codec H.264/HEVC/ProRes, dynamic range SDR/HLG, loudness target summary).
  2. **Output & Destination** (`export.composite.destination` — filename, destination folder defaulting to `<project-parent>/Exports/`, live example path, collision rule).
  3. **Preflight & Summary** (`export.composite.preflight` — scene count, active sources & sync status, duration, estimated size, missing ML models e.g. background removal / RNNoise).
  4. **Post Notes** (`export.postNotes` — video description / chapter timestamps derived from Composite scene titles!).
  5. **Export Queue** (`export.queue` — unified queue with live progress, Cancel, `Reveal in Finder`, `Share…`, `Save to Photos`).
- **Synchronisation with `Compose` (`CompositePanel`):**
  - `CompositePanel`'s pinned header triggers the exact same unified `workspace.exportProject()` pipeline, and `CompositePanel`'s `Output` section either becomes a compact summary linking to `Export` (`"1920×1080 · 30 fps · H.264 — Configure in Export →"`) or edits the exact same `composite.project.output` binding.
  - Legacy `Save JSON…` / `Load JSON…` moves out of `CompositePanel › Output` into `File › Export Composite JSON…` / `File › Open Project…` so users aren't confused between `.luttyproj` and `.composite.json`.

### 3.4 `Live Stream` Project (`.stream`)
- The `Export` rail tab is **hidden** (per [Plan 102](102-project-hub-and-adaptive-navigation-UI-NEXT.md)) because the project's deliverable is the live **On Air** programme feed.
- If `Record too` captures a recording take, the post-stream Review banner offers two crystal-clear actions:
  1. **`Create Talk & Composite Project from Take…`** (opens a new `.composite` project pre-populated with the recorded streams & layout cues).
  2. **`Save / Quick Export Take…`** (exports the raw take directly).

---

## 4. Unified Export Queue & `Quick Export` (`⇧⌘E`)

### 4.1 One Queue to Rule Them All (`ProjectExportQueue`)
Currently, `Workspace.exportJobs`, `UnifyWorkspace.exports`, and `CompositeWorkspace.isExporting/exportProgress/lastExportURL` are three separate implementations with three different progress rows, three different Finder reveal buttons, and inconsistent Share / Save to Photos support.

We unify them into **`ProjectExportJob`** (tracked in `Workspace.exportJobs` and mirrored to `BackgroundJobs` + `DockProgressReporter`):
- `kind: ProjectExportJobKind` (`.still`, `.video`, `.carousel`, `.exportSet`, `.reel`, `.composite`, `.captureTake`)
- Uniform lifecycle: `.waiting` → `.preparing` → `.rendering(fraction)` → `.writing` → `.completed(outputs: [URL])` | `.cancelled` | `.failed(message, remaining: URL?)`
- Every completed job in `Export › Export Queue` gets:
  - **`Reveal in Finder`**
  - **`Share…`** (`ShareButton` / `NSSharingServicePicker`, Plan 88)
  - **`Save to Photos`** (PhotoKit album handoff, Plan 88)
  - **`Copy Caption`** (when Post Notes are set)
- **Quit Confirmation (`ExportAppDelegate`):** Reads ONE unified active-export list instead of stitching together `workspace.exportJobs` + `UnifyWorkspace.loaded?.hasActiveExportWork` + `RecordWorkspace.loaded?.composite.isExporting`!

### 4.2 Unambiguous `Quick Export` (`⇧⌘E`)
`File › Quick Export` and `PreviewTopStrip` / `Export` Quick Export always act on the **active project's primary deliverable** using its saved `ProjectExportConfiguration`:
- In `.mediaEdit`: **`Quick Export: Feed 4:5 (Current file)`** (or last used scope/preset in this project).
- In `.reel`: **`Quick Export: Reel (Summer Trip · 1080×1920)`**.
- In `.composite`: **`Quick Export: Composite (Q4 Demo · 1080p)`**.
- In `.stream`: Disabled with UXP-9 tooltip `"Live Stream projects present On Air; use Record too to capture a take."`.
- Never reuses a stale preset from a completely different project opened yesterday!

---

## 5. Coherent Per-Project Undo / Redo & History

With one project per window, Undo/Redo becomes dramatically clearer:

### 5.1 Active History Domains by `ProjectKind`
| `ProjectKind` | Possible `HistoryDocument` Domains | Undo/Redo Label Convention (`UXP-7`) |
|---|---|---|
| `.mediaEdit` | `.edits` (plus `.workflowGraph` while editing a workflow node graph) | `"Undo Adjust Exposure · IMG_0042.ARW"` / `"Undo Connect Wire · Workflow"` |
| `.reel` | `.reel` on `Compose`; `.edits` on source-clip tabs (`Styles`/`Picture`/`Audio`/`Text`) | `"Undo Reel: Reorder Media"` vs `"Undo Clip (Beach.mov): Apply Warm Look"` |
| `.composite` | `.composite` on `Compose`; `.recordCapture` on `Record › Capture`; `.edits` on source-clip tabs | `"Undo Composite: Add Scene"` vs `"Undo Capture Layout: Move Camera"` vs `"Undo Clip (Cam.mov): Denoise"` |
| `.stream` | `.recordCapture` | `"Undo Stream Layout: Resize Overlay"` |

### 5.2 Unified History Popover (`HistoryStatusItem`)
- In composition projects (`.reel` and `.composite`), the History popover shows a clean 2-tab pill at the top (**`Project (Reel)` | `Current Clip`** or **`Project (Composite)` | `Current Clip`**) so the user can see and scrub both composition edits and source-clip edits without thinking one vanished when changing tabs!
- **Project Switch Safety:** Switching or closing a project resets all in-memory undo stacks cleanly (`EditHistory`, `UnifyHistory`, `CompositeHistory`, `RecordCaptureHistory`, `WorkflowGraphUndoStack`) so pressing `⌘Z` after opening Project B can **never** mutate a file from Project A!

---

## 6. Staged Implementation Plan & File Ownership

| Stage | Owned Files | Deliverables |
|---|---|---|
| **103.1 — Core `ProjectExportConfiguration` & Plan Projection** | `Sources/LuttyCore/Project/ProjectExportConfiguration.swift` (new), `Sources/LuttyCore/Project/ProjectExportPlan.swift` (new) | Codable `export.json` model, default destination resolver (`Exports/<ProjectName>/` vs beside source), unified `ProjectExportPlan` summary generator (shared by App header consequence line & CLI `project export --plan`!). |
| **103.2 — Reconcile `.mediaEdit` Export & Batch Export** | `Sources/LuttyApp/ExportPanel.swift`, `Sources/LuttyApp/ExportPresetViews.swift`, `Sources/LuttyApp/WorkspaceExport.swift`, `Sources/LuttyApp/WorkspaceExportPresets.swift`, `Sources/LuttyApp/BatchPanel.swift`, `Sources/LuttyApp/Workspace.swift` | Merge `batchPhotoPresetID` / `batchVideoPresetID` / `batchCarouselOptions` into `ProjectExportConfiguration.mediaEdit`; add mixed Photo+Video split preset UI directly in `Export` when scope contains both kinds; replace duplicate `Batch › Export` configuration with a live synced summary card + `Export Selected` / `Configure in Export →` buttons. |
| **103.3 — Reel & Composite Export inside `ExportPanel` + Unified Queue** | `Sources/LuttyApp/Project/ReelExportView.swift` (new), `Sources/LuttyApp/Project/CompositeExportView.swift` (new), `Sources/LuttyApp/ExportPanel.swift`, `Sources/LuttyApp/WorkspaceStage.swift`, `Sources/LuttyApp/UnifyPanel.swift`, `Sources/LuttyApp/UnifyWorkspace.swift`, `Sources/LuttyApp/Record/CompositePanel.swift`, `Sources/LuttyApp/Record/CompositeWorkspace.swift`, `Sources/LuttyApp/ExportAppDelegate.swift`, `Sources/LuttyApp/LuttySectionRegistry.swift` | Route `ExportPanel` and `Export` stage preview by `ProjectKind` (`.mediaEdit` / `.reel` / `.composite`); unify `UnifyWorkspace.exports` and `CompositeWorkspace` export jobs into `ProjectExportQueue` with `Share…` / `Save to Photos` / `Reveal`; update `Quick Export` (`⇧⌘E`) to target the active project's primary deliverable; sync `UnifyPanel` / `CompositePanel` pinned headers to `workspace.exportProject()`. |
| **103.4 — Coherent Project Undo/History** | `Sources/LuttyApp/HistoryBar.swift`, `Sources/LuttyApp/PreviewTray.swift`, `Sources/LuttyApp/WorkspaceEditing.swift`, `Sources/LuttyApp/LuttyApp.swift` (`UnifiedHistoryMenuCommands`) | Prefix cross-domain Undo labels clearly (`Reel:`, `Composite:`, `Clip (<name>):`), add `Project | Current Clip` toggle in History popover for `.reel`/`.composite`, enforce full history reset on project close/switch. |

---

## 7. Verification Gates

- `python3 Scripts/check_theme_literals.py --check`, `check_accessibility.py --check`, `check_icon_only.py --check`, `test_section_inventory.py --self-test` — all 0 problems / 0 HARD.
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` — 0 errors, 0 `Sources/` warnings.
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'ProjectExport|PhotoExportPresets|Composite|Unify|History'` — 100% pass, verifying:
  - `export.json` round-trip across all 3 exportable `ProjectKind`s.
  - `ProjectExportPlan` consequence line matches across App and CLI for `.mediaEdit` (single, mixed split, carousel, set), `.reel`, and `.composite`.
  - Changing Photo/Video preset in `Export` reflects immediately in `Batch`'s synced Export card (single source of truth).
  - Switching projects clears undo stacks so `⌘Z` never affects a previously closed project.
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh media --filter 'ProjectExport|ProductionExport|CompositeRender|UnifyRender'` — verifies end-to-end rendered pixel/audio parity for each `ProjectKind`'s export path.

---

## 8. Approved Owner Decisions (7 Dec 2026)

| ID | Decision | Approved Choice |
|---|---|---|
| **D-9** | **`Batch › Export` vs unified `Export` tab in `.mediaEdit` projects** | **Merge all export configuration into `Export` tab** (supporting Current / Selected with Photo+Video split / Carousel / Export Sets); keep a compact synced **"Export Selected (N)"** action card in `Batch` with `Configure in Export →`. |
| **D-10** | **`Unify › Format` and `Composite › Output` sections once `Export` owns delivery** | **Keep `Export` as the single home for output format, codec & destination**, replacing `Unify › Format` and `Composite › Output` with compact live-summary rows linking to `Export` (plus keeping aspect-ratio canvas switch accessible while editing Compose). |
| **D-11** | **Destination prompt behaviour for Reel & Composite exports** | **Export straight to the configured destination folder** (default `<project-parent>/Exports/<ProjectName>.mp4`, matching Photo/Video `Export` — with an optional `"Ask where to save each time"` checkbox). |
