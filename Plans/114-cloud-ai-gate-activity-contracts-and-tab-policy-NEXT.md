# Plan 114 · Core Contracts: Cloud AI Gate, Activity Attachments, Tab Policy & Settings Registry

> **Status:** Approved by owner (7 Dec 2026 — Decisions **1B, 2A, 3A**) — Ready for Wave 1 implementation.
> **Scope:** `LuttyCore`, `LuttyGeneration`, and shared `LuttyApp` state/navigation seams (`Page`, `LuttySettings`, `BackgroundJobs`, `Workspace`, `WorkspaceLayout`, `TabArtwork` masthead basics) so Waves 2 & 3 compile cleanly in parallel with disjoint file ownership.
> **Depends on:** Plans 101–108.
> **Followed by:** Plans 115 & 116 (Wave 2 in parallel) and Plan 117 (Wave 3A & 3B in parallel).

---

## 1. Goal & Motivation

Lutty's Media Library, Cloud AI Generation, Background Queues, and Settings currently share fragmented contracts across `LuttyCore`, `LuttyGeneration`, and `LuttyApp`:

1. `ProjectTabPolicy` nests `.generation` under `"media"` (`Media | Cull | AI`), leaving no top-level Make-group rail identity for paid cloud synthesis/editing.
2. `SettingsRegistry` and `LuttySettings` have no master **`ai.cloud.enabled`** zero-egress switch, no persisted **`ai.generation.stripReferenceMetadata`** default, and still display `SettingsSection.models` as `"Plugins"` and `SettingsSection.ai` as `"AI Generation"` (colliding with on-device ML).
3. `GenerationLedger` computes rolling-period spend internally during `reserve(...)` without exposing a read API for `Settings › Cloud AI` or `GenerationReviewSheet`.
4. `BackgroundJobs` lacks typed attachment/action seams for Exports and Cloud AI, silently drops `.paused` transitions sent to `finish(...)` (leaving stopped AI jobs stuck as `.running` in Jobs, `InfoTray`, and Dock progress), and never exposes `clearFinished(in:)` or filter-targeted Activity notifications.
5. `WorkspaceSurface.TraySelectorRole.recordAttachments` is dead/unreachable (~250 lines in `MediaSelector.swift`), and `WorkspaceLayout` lacks a temporary per-visit tray reveal state for `Media` when `layout.selector == .hidden` (Decision **2A**).

---

## 2. Exact Changes & Contracts

### 2.1 `LuttyCore`
- **`Sources/LuttyCore/Project/ProjectTabPolicy.swift`:**
  - `ProjectTab.generation.displayTitle` → **`"Cloud AI"`**.
  - `ProjectTab.generation.railPageName` → **`"generation"`** (promoted out of `"media"` into its own top-level rail page!).
  - `visibleRailPages` order: `["media", "looks", "audio", "text", "record", "unify", "batch", "generation", "export", "settings", "help"]` (Decision **1B**: always-discoverable in `.mediaEdit`, `.reel`, `.composite`; default-off/optional in `.stream`).
  - `visibleTabsSummary`: include `ProjectTab.generation.displayTitle` (`"Cloud AI"`) when visible in Make group before `Export`.
  - `visibleSubtabs(forRailPage: "media")` now naturally returns only `[.media, .cull]` (or `[.media]` in `.composite` / `.stream`).
- **`Sources/LuttyCore/WorkspaceSurface.swift`:**
  - Remove unreachable `TraySelectorRole.recordAttachments` case (`TraySelectorRole(page:recordSection:)` maps `"record"` + `.composite` → `.compositeSources`, otherwise `.choose`).
  - Add optional `cullActive: Bool = false` parameter to `WorkspaceSurface.hasPhotoStyleShelf(page:media:arrangement:cullActive:)` so `PhotoStyleCarousel` is suppressed on stills during Cull (reclaiming 132 pt for the Cull loupe).
- **`Sources/LuttyCore/Settings/SettingsRegistry.swift`:**
  - Add **`ai.cloud.enabled`** (`.bool(false)`, section `.ai`, flags `[.usesNetwork]`, title `"Enable Cloud AI (OpenRouter)"`, detail explaining zero `openrouter.ai` network traffic while Off).
  - Add **`ai.generation.stripReferenceMetadata`** (`.bool(true)`, section `.ai`, title `"Strip Metadata from Uploaded References"`).
  - Update `uiSectionTitle(forID: "ai")` → **`"Cloud AI"`** (keep `"On-Device Models"` for `"models"`).
  - Update `uiSectionID(forKey:)` so `"media.placeNames."` keys map to **`"privacy"`** (matching canonical `Settings › Privacy`).
  - Keep aliases `"plugins"`, `"on-device-models"`, `"ai-generation"`, `"cloud-ai"`, `"cloud"`, `"keys"`, `"ui"`, `"edit"` resolving cleanly in `section(matchingAlias:)` and `descriptors(matchingSectionName:)`.
- **`Sources/LuttyCore/EditorLabels.swift`:**
  - Update `GenerationReviewBlocker.message` for `.disconnected` → `"Enable and connect OpenRouter in Settings › Cloud AI to review costs."` and `.needsOneSource` → `"Choose one photo or frame for Cloud Edit."`
- **`Sources/LuttyCore/PaletteDestination.swift` & `PaletteIndex.swift`:**
  - Add permanent synonyms for all retired terms (`"Plugins"`, `"Jobs"`, `"AI Clean Up"`, `"Clean Up"`, `"Folder Settings"`, `"Record Styles"`, `"Show in Finder"`, `"AI Generation"`) so Command Palette and Settings Search never regress.
  - Rename display titles for `"AI Generation"` → **`"Cloud AI"`**, `"AI Generation Jobs"` → **`"Activity › Cloud AI"`**, `"Background Jobs"` → **`"Activity"`**, `"AI Clean Up"` → **`"Cloud Edit"`**.

### 2.2 `LuttyGeneration`
- **`Sources/LuttyGeneration/GenerationLedger.swift` & `GenerationService.swift`:**
  - Add `func periodSpendUSD(periodDays: Int, referenceDate: Date = Date()) throws -> Decimal` on `GenerationLedger` and expose `public func periodSpendUSD() throws -> Decimal` (plus `public func budgetSnapshot() throws -> (budget: GenerationBudget, periodSpendUSD: Decimal)`) on `GenerationService` using the exact same rolling-window query as `reserve(...)`.

### 2.3 Shared `LuttyApp` State & Seams
- **`Sources/LuttyApp/LuttySettings.swift`:**
  - Add `@Published var cloudAIEnabled: Bool` synced to `SettingsStore` key `"ai.cloud.enabled"` (default `false`; non-destructive one-time migration sets `true` ONLY when an OpenRouter key already exists on upgrade, never on fresh installs).
  - Add `@Published var stripGenerationReferenceMetadata: Bool` synced to `"ai.generation.stripReferenceMetadata"` (default `true`).
- **`Sources/LuttyApp/Page.swift`:**
  - `Page.generation.railPage` → **`.generation`** (un-nested from `.media`).
  - `Page.media.sectionPages` → `[]` (Cull is a sub-mode handled inside `Media | Cull` masthead; `.generation` is its own rail page).
  - `Page.generation.railLabel` → **`"Cloud AI"`**, `sectionTitle` → **`"Cloud AI"`**, `icon` → **`"cloud"`** (distinct from local `Find Moments` / `Load Examples` `sparkles.rectangle.stack`), `railTooltipTitle` → **`"Cloud AI"`**, `detail` / `railDetail` explicitly state paid OpenRouter cloud synthesis & Cloud Edit.
  - `Page.media.railTooltipTitle` → **`"Media & Cull"`** (adaptive `"Media"` when Cull is hidden), `railDetail` strictly local library + culling.
  - `Page.touchUp.detail` fix stale `"dodge and burn"` copy (Plan 108 moved Dodge/Burn to `Styles › Look` brush presets).
  - `Page.goMenuGroups`: move `.generation` into Make group (`[.record, .unify, .batch, .generation, .export]`), leaving header sub-pages `[.touchUp, .picture, .automation, .updates]`.
- **`Sources/LuttyApp/BackgroundJobs.swift`:**
  - Add `enum ActivityFilter: String, CaseIterable, Identifiable, Sendable { case all, active, exports, cloudAI, analysis }` with matching logic per `BackgroundJob.Kind` and `State`.
  - Add `struct ActivityAttachment: Equatable, Sendable` (optional typed metadata: `byteSize: Int64?`, `warningCount: Int`, `costLabel: String?`, `resultCount: Int`, `isReadyDownload: Bool`, `isUnresolvedCharge: Bool`, `canRetry: Bool`, `canSaveToPhotos: Bool`, `hasCaption: Bool`, `secondaryURLs: [URL]`) and `struct ActivityRowActions` (optional closures: `onReveal`, `onShare`, `onSaveToPhotos`, `onCopyPath`, `onCopyCaption`, `onRetry`, `onShowRemaining`, `onDownload`, `onPreview`, `onShowInMedia`, `onDismiss`) stored by job `UUID` alongside existing handlers.
  - Add `func markPaused(_ id: UUID, reason: AnalysisScheduler.PauseReason? = .userPaused, detail: String? = nil, resumable: Bool = true, onResume: (() -> Void)? = nil)` so `GenerationWorkspace` transitions remote/stopped jobs cleanly to `.paused` instead of silently no-oping in `finish(...)`.
  - Allow `keepRecent` / upsert helpers to preserve `.paused` / `.ready` Cloud AI entries properly with `ActivityAttachment` + `ActivityRowActions`.
  - Add `func clearFinished(in filter: ActivityFilter)` and `func dismiss(_ id: UUID)` and `func requestShowActivity(filter: ActivityFilter? = nil)` posting `showJobsRequestedNotification` with optional `userInfo["filter"]`.
  - Update `BackgroundJob.Kind.generation.symbol` → `"cloud"` and `SourceDestination.generation.displayName` → `"Cloud AI"`.
- **`Sources/LuttyApp/Workspace.swift` & `WorkspaceLayout.swift`:**
  - Add `@Published var mediaVisitRevealedTray: Bool = false` and `@Published var mediaVisitManuallyHidTray: Bool = false` (Decision **2A**: entering `page == .media` when `layout.selector == .hidden` temporarily sets `mediaVisitRevealedTray = true` without writing to `layout.selector`; toggling Media tray off while on `Media` clears `mediaVisitRevealedTray` and sets `mediaVisitManuallyHidTray = true`; leaving `Media` resets both flags).
  - Update `Workspace.columnRegions` and `Workspace.photoStyleShelf` computation to respect `mediaVisitRevealedTray` and `cull.isCullMode` (`cullActive: cull.isCullMode`).
  - Update `Workspace.openCleanup(at:)` → enforce `activeTabPolicy.isVisible(.generation)` (fixing the `ProjectTabPolicy` bypass bug!) and expose `func openCloudEdit(at editedTime: Double)` as the clean entry point for `Styles › TouchUp`.

---

## 3. Verification Gates

- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'ProjectTabPolicy|SettingsRegistry|WorkspaceSurface|PaletteIndex|GenerationLedger|BackgroundJobs'`
