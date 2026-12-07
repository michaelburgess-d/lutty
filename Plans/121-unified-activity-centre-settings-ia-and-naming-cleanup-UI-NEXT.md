# Plan 121 · Unified `Activity` Centre, Settings IA Overhaul & App-Wide Naming Collision Cleanup

> **Status:** Approved by owner (7 Dec 2026 — Decision **3A**) — Wave 3 (3A + 3B parallel worktrees + Coordinator final integration).
> **Scope:** Unified `Activity` popover & Export slim-link plumbing (3A), Settings 2-row tab bar / consolidated Cloud AI & Privacy / Project Settings / Record & app-wide naming collisions (3B), and shell/registry/palette/test integration (Coordinator).
> **Depends on:** Plans 118, 119, 120.

---

## 1. Goal & Motivation

Users currently monitor background work in three separate places (`Jobs`, `Export Queue`, `Generation Jobs`), confront a `"Plugins"` Settings tab with zero plugins and 3-way label drift, hit duplicate `Privacy` vs `Record › Permissions` and `Editing › Place Names`, and encounter active section-name collisions (`Record › Styles` vs `Styles` rail tab, `Record › Frame` vs `Styles › Frame`, `Clean Up` 3×, `Folder Settings` vs `Project Settings`).

This plan implements **Decision 3A**:

### Wave 3A — Unified `Activity` Centre & Export Slim-Link Plumbing
1. **Replace Tray `Jobs` with `Activity` (`BackgroundJobsTray.swift`, `PreviewTray.swift`, `InfoTray.swift`, `StatusTrayModel.swift`):**
   - Keep accessibility ID `lutty.status.jobs` (with `Activity` visible label) and `"Jobs"` palette synonym.
   - 400 pt popover with aggregate progress header (`Cancel All`, `Clear Finished`), 5 calm filter pills (**`All` · `Active` · `Exports` · `Cloud AI` · `Analysis`** — hiding zero-count badges), pre-selecting the requested filter when opened from Export (`Exports`) or Cloud AI (`Cloud AI`).
   - Render contextual row actions from `ActivityAttachment` + `ActivityRowActions`:
     - **Exports:** inline `Reveal in Finder`, `Share…`, `Retry`, `⋯` (`Save to Photos`, `Copy Path`, `Copy Caption`, `Show in Export`, `Dismiss`), byte size & warnings.
     - **Cloud AI:** `Stop Monitoring` / `Resume Monitoring`, prominent `Download` for `.ready`, cost pill, `Preview in Cloud AI`, `Show in Media`, `Reveal in Finder`.
     - **Analysis / Models:** existing `Pause` / `Resume` / `Run Now` / `Resume Download` / `Show` / `Cancel` + `PausedGroupBanner`.
2. **System Feedback Alignment (`DockProgressReporter.swift`, `LongJobNotifier.swift`):**
   - `LongJobNotifier` uses **`Reveal in Finder`** (harmonised from `"Show in Finder"`) and **`Show Activity`** (from `"Show Jobs"`), now working across all exports & Cloud AI jobs via wired `outputURL`.
   - `InfoTray` Progress slot surfaces `"X active"`, `"X ready"` (for `.ready` Cloud AI downloads), or `"X paused"`, opening `Activity` on click.
3. **Wire Export `outputURL` + `ActivityRowActions` & Slim Export Queue (`WorkspaceExport.swift`, `WorkspaceExportSets.swift`, `UnifyWorkspace.swift`, `Record/CompositeWorkspace.swift`, `Project/UnifiedExportQueueView.swift`, `ExportSetsView.swift`):**
   - Pass `outputURL`, `ActivityAttachment`, and `ActivityRowActions` (`Reveal`, `Share…`, `Save to Photos`, `Copy Path`, `Copy Caption`, `Retry`, `Dismiss`) into `jobs.finish(...)` / `jobs.start(...)` across Media, Export Sets, Reel, and Composite exports.
   - Collapse `UnifiedExportQueueView` into a clean **"Latest Export"** summary strip (active progress OR most recent completed/failed item with inline `Reveal in Finder` / `Share…` / `Retry`) + **`All Exports (N) →`** button opening `Activity › Exports` (preserving `export.queue`, `export.reel.queue`, `export.composite.queue` disclosure IDs cleanly for the sibling Export/Batch thread).
   - Standardise `"Show in Finder"` → **`Reveal in Finder`** in `ExportSetsView.swift`.

### Wave 3B — Settings IA Overhaul, Project Settings & App-Wide Naming Collision Cleanup
1. **2-Row Non-Clipped Settings Switcher (`LuttySettingsPanel.swift`, `LuttySettingsRows.swift`, `SettingsSearchView.swift`):**
   - Enable `wraps: true` on Settings' `LuttyWordSwitcher` (fulfilling Plan 96 `UX-120`) with full clear labels:
     > **`Interface` · `Editing` · `Models` · `Cloud AI` · `Privacy` · `Shortcuts`**
   - Retire `"Plugins"` everywhere — including fixing the 5 error blockers in `WorkspaceExport.swift` (Wave 3A or Coordinator), `BatchPanel.swift`, `AutomationPanel.swift`, and `ModelDownloadViews.swift` (`"on-device model in Settings › On-Device Models"`).
2. **Single Source of Truth in `Settings › Cloud AI` & Canonical `Settings › Privacy` (`SettingsEditingAndAISections.swift`, `PrivacySettingsView.swift`, `SettingsInterfaceSection.swift`, `ML/ModelsSettingsView.swift`):**
   - **`Settings › Cloud AI`:** Consolidate **`Cloud Access & Account`** (`settings.ai.account` — master `Enable Cloud AI (OpenRouter)` toggle + OpenRouter Keychain/gopass credentials via `GenerationKeySheet` + `Check Balance` / `Disconnect`), **`Spending Limits & Usage`** (`settings.ai.budget` — per-job cap, rolling-period cap & days, live local rolling spend vs cap bar + remote credit balance), **`Defaults`** (`settings.ai.defaults` — default mode, `Strip metadata from uploaded references` toggle, search/refresh), and Model Shelves (`Video Models`, `Image Models`, `Cloud Edit Models` — zero network calls when Cloud AI is off).
   - **`Settings › Privacy`:** Add live `Cloud AI (OpenRouter)` toggle + status row jumping *inside* Settings to `Settings › Cloud AI` (never ejecting the user out of Settings!); move **`Clear Saved Place Names`** under the `Place Names` toggle here and remove the duplicate `Place Names` section from `Settings › Editing`; add Screen Recording relaunch guidance when `screenRecordingRequiresRestart` is true.
   - **`Settings › Editing`:** Remove duplicate `Place Names` disclosure; fold `Media Tools` (FFmpeg/FFprobe paths) into `Editing › Advanced` (retiring standalone `settings.editing.mediaTools` clutter while keeping Settings Search routing cleanly).
   - **`Settings › Interface › Advanced`:** Rename `settings.ui.layout` → **`Workspace Layout`** and add a quiet `"Analysis cache → On-Device Models"` cross-link.
3. **`ProjectSettingsSheet.swift` (`⌥⌘,`) Scope Clarity:**
   - Add header subtitle: *"Applies to this project only. App-wide preferences are in Lutty Settings (⌘,)."*
   - Under `Storage & Media`, show **Linked Folder** (`Include Subfolders`, `Enhance on Open`, `Analyse on Open`) when a folder is linked, plus a read-only **Default Export Destination** summary row with jump link.
   - Update Cloud AI tab tooltip copy (`"cloud image and video generation and Cloud Edit"`).
4. **Record & App-Wide Naming Collision Cleanup (Preserving All Persisted Section IDs!):**
   - `RecordPanel.swift`: Hide `Record › Permissions` (`record.permissions`) once `needsPermission == false && !screenRecordingRequiresRestart` (showing a compact conditional inline banner with `Allow…` / `Restart Lutty` + `Privacy Settings…` link only when action is required). Rename `record.styles` → **`Part Styling`**.
   - `RecordStylesSection.swift`: Rename `"Saved Styles"` → **`Saved Part Styles`** and `record.styles.frame` → **`Visual Border`**.
   - `CompositePanel.swift`: Rename `record.composite.styles` → **`Part Styling`** and `record.composite.layouts` → **`Layout`**.
   - `CompositeRegionsEditor.swift`: Rename `record.composite.regions.presets` → **`Quick Layouts`**.
   - `StreamPanel.swift`: Rename `record.stream.display` → **`Output Display`**.
   - `StylesPanel.swift`: Rename `styles.source` → **`Input Profile`** (Plan 65 `O-6`) and `styles.library.display` → **`Thumbnail View`**.

### Coordinator Integration Pass (Post-Merge)
- Update `WorkspaceView.swift` (add `.generation` to `NavigationRail.makeTabs`, wire `Activity` deep links and `Cloud AI` Settings jumps), `LuttySectionRegistry.swift` (sync added/retired/conditional section entries & starting sections), `PaletteJump.swift`, `CommandPalette.swift`, `LuttyApp.swift` (menus), `Scripts/test_section_inventory.py`, `Scripts/ui-capture/lutty_ui.py`.
- Run all 5 static checks + full build + fast test suite + targeted tests.

---

## 2. File Ownership Split

- **Wave 3A (Activity Centre & Export Plumbing):** `BackgroundJobsTray.swift`, `PreviewTray.swift`, `InfoTray.swift`, `StatusTrayModel.swift`, `DockProgressReporter.swift`, `LongJobNotifier.swift`, `WorkspaceExport.swift`, `WorkspaceExportSets.swift`, `UnifyWorkspace.swift`, `Record/CompositeWorkspace.swift`, `Project/UnifiedExportQueueView.swift`, `ExportSetsView.swift`.
- **Wave 3B (Settings IA, Project Settings & Naming):** `LuttySettingsPanel.swift`, `LuttySettingsRows.swift`, `SettingsInterfaceSection.swift`, `SettingsEditingAndAISections.swift`, `SettingsSearchView.swift`, `PrivacySettingsView.swift`, `ML/ModelsSettingsView.swift`, `ML/ModelDownloadViews.swift`, `Project/ProjectSettingsSheet.swift`, `BatchPanel.swift`, `AutomationPanel.swift`, `Record/RecordPanel.swift`, `Record/RecordStylesSection.swift`, `Record/CompositePanel.swift`, `Record/CompositeRegionsEditor.swift`, `Record/StreamPanel.swift`, `StylesPanel.swift`.
- **Coordinator Final Integration:** `WorkspaceView.swift`, `LuttySectionRegistry.swift`, `PaletteJump.swift`, `CommandPalette.swift`, `LuttyApp.swift`, `Scripts/test_section_inventory.py`, `Scripts/ui-capture/lutty_ui.py`, tests, docs.

---

## 3. Compliance & Verification Gates

- `python3 Scripts/check_glossary.py`
- `python3 Scripts/check_theme_literals.py --check`
- `python3 Scripts/check_icon_only.py --check`
- `python3 Scripts/check_accessibility.py --check`
- `python3 Scripts/test_section_inventory.py --self-test`
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast`
