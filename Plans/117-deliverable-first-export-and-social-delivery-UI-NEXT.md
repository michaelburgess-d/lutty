# Plan 117 · Deliverable-First `Export` (`Files | Carousel | Sets`) & Unified Social Delivery

> **Status:** Approved by owner (7 Dec 2026, Decision 3A + live-config Quick Export `⇧⌘E`) — Ready for implementation (Wave 2B + Wave 3 shared shell wiring).
> **Scope:** `ExportPanel.swift`, `ExportPresetViews.swift`, `ExportSetsView.swift`, `CarouselExportControls.swift`, `CarouselSplitOverlay.swift`, `ReelCoverControls.swift`, `PostNotesSection.swift`, `ShareButton.swift`, `FrameProcessingControls.swift`, `ProfileGridView.swift`, `Project/ReelExportView.swift`, `Project/CompositeExportView.swift`, `Project/UnifiedExportQueueView.swift`, `WorkspaceExport*.swift`, `WorkspaceCarousel.swift`, `WorkspaceInstagram.swift`, `WorkspaceProfileAndNotes.swift`, `PreviewOverlays.swift`, `PreviewTopStrip.swift`, `CanvasModeBar.swift`, `WorkspaceStage.swift`, `Viewer.swift`, `TabArtwork.swift`, `TextPanel.swift` (inline guide button only), `PicturePanel.swift` (3:4 grid crop sync only), `WorkflowActions.swift`, `LuttyApp.swift`.
> **Depends on:** Plans 59, 65, 74, 84–88, 103, 114, 116.

---

## 1. Goal & Motivation

`ExportPanel.swift` currently stacks four nested axes (`Photo | Video` × `Scope` × `Presets | Carousel | Export Sets` × `Output Settings` = 144 combinations), producing live UI-vs-disk lies: `Carousel` ignores `Destination`, `Framing`, and `GPS`; `Export Sets` hides nothing in `Output Settings` while dropping `caption.txt` sidecars and Reel Covers; `Panorama Split` is buried two levels deep; `Photo | Video` sits above the pinned `Export` CTA and blocks single-file exports; and Social/Frame tools (`Safe-Zone Guides`, `Profile Grid`, `Grab Frame` vs `Reel Cover` vs `Poster Frame`, `Photos Album`, `Auto-copy caption`) are fragmented across 4+ surfaces with gaps in `.reel` and `.composite` projects.

This plan reduces `.mediaEdit` Export from **4 axes → 2 axes (`Deliverable × Scope`)**, eliminates every UI-vs-disk lie, unifies Carousel + Panorama Split, rescues orphaned multi-file `High-FPS Conform`, brings Social & Frame-Capture aids onto the stage and across all project kinds, and establishes a crisp boundary with Sibling B's Unified `Jobs`.

---

## 2. Detailed Specification

### 2.1 Deliverable-First Masthead (`Files | Carousel | Sets`) & Adaptive Presets
- **`.mediaEdit` Masthead (`TabArtwork.swift`, `WorkspacePane.swift`, `ExportPanel.swift`):**
  - Replace `Photo | Video` in `LuttyPaneMasthead` with **`Files | Carousel | Sets`** (`lutty.export.deliveryMode` bound to `workspace.batchExportMode`), matching every other tab's sub-page switcher (`Look | TouchUp | Frame`, `Batch | Workflows`).
  - Keep `.reel` (`"Export Reel"`) and `.composite` (`"Export Composite"`) single-deliverable mastheads.
- **Demote `Photo | Video` out of the masthead (Zero dead-end blockers!):**
  - In `Files` mode, inspect the scoped URLs (`exportScopedURLs(for: exportScope)`):
    - **Photos only:** auto-show Photo presets (no `"Switch to Photo"` blocker ever again!).
    - **Videos only:** auto-show Video presets.
    - **Mixed scope (photos + videos):** show the compact 2-row inline split selector (`Photos (N) → [Preset]` / `Videos (M) → [Preset]`) directly above the grid; clicking either row switches which preset grid is expanded below.
    - Keep an optional subtle `Photo | Video` browse toggle inside `Export Presets` only when no media is loaded.
- **Scope picker sits cleanly once at the top of each `.mediaEdit` sub-page** (`Files: Current file | Selected (N) | Shown (X of Y) | Picked (K)` via `FileScopeLabel`), with live counts and disabled reasons on zero-count scopes.

### 2.2 Truthful Per-Deliverable Inspector Ladder (Zero Ignored Controls)
1. **`Files` sub-page:**
   - **Pinned Header (`ExportPrimaryActionHeader`):** `Export` / `Export N Files`, live `ProjectExportPlan` consequence line, clickable blocker, **Quick Export (`⇧⌘E`)** running the active project's live saved `ProjectExportConfiguration` (consistent across `.mediaEdit`, `.reel`, and `.composite`, while `lutty-cli export quick` keeps `lastExport` compatibility!), and a compact **`Share ▾` / Last Delivery** menu (`Share…`, `Save to Photos`, `Copy Caption`, `Reveal`).
   - **`Preset` (`export.presets`, open by default):** Recent + auto-filtered category grid + Saved User Presets + `Save Current Settings as Preset…`. (Checks promoted out of Presets to top-level `Preflight & Notes`!)
   - **`Destination & Framing` (`export.settings`, collapsed by default):**
     - `Destination` (`Project Exports folder` / `Beside source` / `Custom folder…`), synced to `export.json`, with live example filename from `export plan`.
     - `Framing` (`When shapes differ`, `Fill`/`Matte`, synced `Safe-Zone Guide` + `Show 3:4 Grid Crop`, and updated `"Edit Crop in Styles › Frame →"` link!).
     - `Reel Cover` *(shown when scoped media contains video)*: 9:16 + 3:4 thumbs, `Set to Playhead`, `Jump`, `Clear`, `Cover grid offset`, `Export Cover JPEG`, `Export Cover Only` (now routed through unified export queue so `Reveal`/`Share`/`Save to Photos` work!), plus **`Preview in Profile Grid →`**.
     - `Format & Frame Processing`: Photo/Video format controls, `TargetSizeControls`, `FFmpegControls`, `ExportFrameProcessingControls` — **rescuing orphaned multi-file `High-FPS Conform` (`workspace.batchConformHighFPS`) cleanly inside Frame Processing whenever video scope has high-FPS clips!**
     - **Consistent positive-polarity privacy toggles** across BOTH Photo and Video: **`Include Location (GPS)`** (fixing the inverted `"Strip Location (GPS)"` vs `"Include Location"` split!) + `Include Metadata`.
   - **`Preflight & Notes` (`export.preflight` + `export.notes`, auto-highlighted when warnings exist):**
     - Top-level `Preflight` checklist (crop reconciliation, `InstagramPreflight`, text-in-matte + `Re-anchor Text to Crop`, `Auto-track smart masks` for un-tracked video smart masks) — matching `.reel` and `.composite`.
     - `Post Notes` (Caption + Alt Text with contextual counters — Instagram 2,200/1,000 on Instagram presets, plain counter elsewhere — plus Plan 74 UX-105 per-file note when scope > 1, `Copy Caption`, `Write caption .txt sidecar`).
     - Inline **`Phone & Photos Handoff`** strip: `Photos Album` picker (`export.photosAlbum`) + `Copy caption after export` toggle (`export.copyCaptionAfterExport`), synced bidirectionally with `Settings › Editing › Export & Photos` and honoured across **`.mediaEdit`, `.reel`, and `.composite`**!
   - **`Recent Deliveries` (`export.queue`):** See §2.5 sibling boundary.

2. **`Carousel` sub-page (Unifies Multi-Slide Carousel & Panorama Split!):**
   - Distinct disclosure ID `export.carousel` (fixing collision with `export.presets`).
   - **Adaptive `Split Panorama | Multi-Slide` switcher:**
     - Single photo (`scope == .current` and still): defaults to **`Split Panorama`** (2–5 seamless slides, `CarouselSplitOverlay` active on canvas, alignment slider, `Feed 4:5 | Portrait 3:4 | Square 1:1`).
     - 2+ files: defaults to **`Multi-Slide`** (`Feed 4:5 | Portrait 3:4 | Square 1:1`, `When shapes differ` + fill/matte, `Slide order: Selection | Profile Grid` + **`Open Profile Grid →`** button, draggable numbered slide strip, `Number prefix 01_`).
     - Clear disabled reason if user tries `Split Panorama` on a video.
   - **Fix Carousel UI-vs-disk lies (`WorkspaceCarousel.swift`, `ProjectExportPlan.swift`):**
     - `enqueueBatchCarousel()` & `enqueueCarouselSplit()` honour `ProjectExportDestination` (`Exports/<Project>/<name>-carousel/` for saved projects, `export-carousel/` beside source for scratch/besideSource, or chosen custom folder).
     - Render ONLY truthful `Destination & Privacy` (`Destination` + **`Include Location (GPS)`** bound to `batchCarouselOptions.includeLocation`) + shared `Preflight & Notes` + `Phone & Photos Handoff` + `Recent Deliveries`. **Never render inapplicable single-preset Format Details, Reel Cover, or Frame Processing!**

3. **`Sets` sub-page (`Export Sets`):**
   - **`Export Set` (`export.sets`, open by default):** Set picker, `All sets` toggle, member summary chips (preset, dimensions, skipped count), `Edit…` / `Copy & Edit…`, `New Set…`.
   - **Fix Export Sets UI-vs-disk lies (`WorkspaceExportSets.swift`, `WorkspaceExport.swift`):**
     - Wire `writeCaptionSidecar` and `exportCover` through `enqueueExportSet()` and `handleCompletedExportHandoff()` so checked Post Notes sidecars and Reel Covers are actually written for Export Sets!
     - Render ONLY truthful `Destination & Handoff` (`Destination`, default `Include Location (GPS)`, `Write caption .txt sidecar`, `Export Reel Cover` when set contains Instagram Reel, `Photos Album`, `Copy caption after export`) + shared `Preflight & Notes` + `Recent Deliveries`. **Never render inapplicable single-preset Framing, Panorama Split, Format Details, or Frame Processing!**

### 2.3 Unified Stage Aids, Safe Zones, Profile Grid & Frame Capture
1. **Stage HUD `Guides` popover (`PreviewOverlays.swift`, `PreviewTopStrip.swift`):**
   - Add a compact **`Guides`** button in the stage HUD alongside `Multi` and `Compare`: one click sets `Safe-Zone Guide` (`Off | Follow Export Preset | Instagram Reel | Instagram Story | Instagram Grid Crop`), toggles `Show 3:4 Grid Crop on Reel`, or jumps to **`Profile Grid Preview`**. Accessible from `Styles › Frame`, `Text`, `Compose`, and `Export` across all project kinds.
   - Add an inline `Show Safe-Zone Guide` button right inside `TextPanel.swift`'s `safeZoneOverlapCallout` warning banner.
   - Add `Show 3:4 Grid Crop on Reel` beside `Safe-Zone Guide` in `PicturePanel.swift` (`Styles › Frame`) and `Export › Framing` (including `.reel` and `.composite`!).
2. **Profile Grid Elevation (`ProfileGridView.swift`, `CarouselExportControls.swift`, `ReelCoverControls.swift`, `WorkspaceProfileAndNotes.swift`):**
   - Direct **`Preview in Profile Grid →`** buttons in `Export › Carousel` (beside `Slide order: Profile Grid`), `Export › Reel Cover` (beside 3:4 grid offset), and the stage `Guides` popover.
   - Support previewing a single photo's **Panorama Split** virtual slides in Profile Grid when Split Panorama is active.
3. **Unified Video Frame & Cover Capture (`PreviewTopStrip.swift`, `WorkflowActions.swift`, `ExportPanel.swift`, `ReelExportView.swift`, `WorkspaceProfileAndNotes.swift`):**
   - Upgrade icon-only `camera` button in `StagePreviewTopStrip` to a clearly labelled **`Frame ▾`** menu (`UXP-11`) with:
     1. `Save Frame to Exports` (writes graded PNG/JPEG directly to `ProjectExportDestination` and logs it in `Recent Deliveries` for instant `Share…` / `Save to Photos` / `Reveal`; `Save Frame As…` keeps `NSSavePanel`)
     2. `Copy Graded Frame`
     3. `Set Playhead as Reel Cover` (fix false Unify tooltip at `WorkflowActions.swift:520-524`!)
   - Route `exportReelCoverOnly()` through `exportJobs` / unified delivery list so covers get full `Reveal` / `Share` / `Save to Photos` handoff.
   - On `poster-frame` preset, add `Frame source: Playhead | Reel Cover` when `grade.reelCover != nil`.
   - Add `Reel Cover` controls to `ReelExportView.swift` (backed by Plan 114's `ReelExportSettings` fields) and wire `Safe-Zone Guide` + inline `Phone & Photos Handoff` (`Photos album` + `Copy caption after export`) + unified `didCompleteExportHandoff` into both `ReelExportView.swift` and `CompositeExportView.swift` (with canvas-aware Post Notes counters in `ReelExportView`!).
4. **Single Authoritative `ExportPreviewStageLabel` (`PreviewOverlays.swift`, `CanvasModeBar.swift`, `WorkspaceStage.swift`, `Viewer.swift`):**
   - Collapse the 3 competing Export preview stage pill builders into ONE authoritative `ExportPreviewStageLabel` rendered through `PreviewOverlays.resolvedStagePill()`.
   - Delete dead `BatchFilesExportControls`, `BatchExportSetControls`, `BatchFrameProcessingControls`, and `batchExportPreviewActive`.
   - Update all stale `"Edit Crop in Picture"` / `"Open in Picture"` strings (`ExportPanel.swift`, `WorkflowActions.swift`) to `"Styles › Frame"`.

### 2.4 Quick Export (`⇧⌘E`) Consistency (`WorkspaceExport.swift`, `LuttyApp.swift`)
- Make `quickExportActiveProject()` (`⇧⌘E` in `File › Quick Export` and pinned header button) consistently execute the active project's live saved `ProjectExportConfiguration` across `.mediaEdit`, `.reel`, and `.composite` (labelling the menu `"Quick Export: <live summary> ⇧⌘E"` so it never silently flips meaning after the first run), while keeping `lutty-cli export quick` (`lastExport`) 100% backwards-compatible.

### 2.5 Clean Boundary with Sibling B's Unified `Jobs`
- Do **not** touch `BackgroundJobs.swift` or `BackgroundJobsTray.swift`.
- `Export › Recent Deliveries` (`UnifiedExportQueueView.swift`) owns post-export handoff (`Reveal`, `Share…`, `Save to Photos`, `Copy Caption`, `Retry`, cover/sidecar receipts) and consumes a clean projection helper (`workspace.recentExportDeliveries`) so Sibling B can swap the underlying job ledger cleanly without breaking Export handoff.
- Unify post-export handoff side-effects (`writeCaptionSidecar`, `copyCaptionAfterExport`, `lastShareableExportOutputs`) behind one shared helper called by `.mediaEdit`, `.carousel`, `.exportSet`, `.reel`, `.composite`, `.reelCover`, and `.frameCapture`.
