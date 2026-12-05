# On-Device ML Foundation

Lutty's on-device ML foundation provides one shared model manager (`ModelStore`), a content-keyed `AnalysisCache` shared between the GUI app and `lutty-cli`, a thermal- and battery-aware `AnalysisScheduler` wired into the existing Jobs tray, and reusable UI building blocks so every ML feature downloads models inline, runs privately on this Mac, and stays distinct from cloud AI Generation.

**Status (5 December 2026):** Stage 1 is complete and hardened (`ModelStore` atomic generation-suffixed `<version>-<uuid>` installs with legacy `active.json` fallback and orphaned-generation GC, off-actor cancellable `FileLockPool`, `F_FULLFSYNC` + directory sync, `Accept-Encoding: identity` + compressed-length guards, `VolumeSpace` + `LuttyLog.redactedPath`, off-main partial-aware preflight, `NWPathMonitor` deinit cleanup, `ExportAppDelegate` quit teardown, `requiresAppleSilicon: true`, `depth-anything-v2-small` `.heavy`, `OSAllocatedUnfairLock` conversions, `#if DEBUG` test hook, and `CLIError.partialFailure`). The inventory, `ModelStore`, pinned downloads of `sam2.1-small` and `depth-anything-v2-small`, and `models list|fetch|remove|verify` have landed. The Stage 3 analysis cache serves capture metadata and Stage 1 Smart Masks. Stage 5's first slice has landed: `ModelStoreController`, Settings › Models with Verify Installed and Licences & Acknowledgements, `InlineModelDownloadPrompt`, `ModelActionButton`, `OnDeviceBadge` and **Model Download** jobs. Wave 1D (`ModelRuntime`, `AnalysisScheduler`, and `AnalysisArtifactStore` SQLite `user_version = 2` side-store with `64 KiB` inline threshold / `512 MiB` artifact cap and cross-process `flock` `ArtifactLease`, plus `ModelStore` lease coordination & `E_MODEL_IN_USE`) has now landed and been verified in `LuttyCore`. This slice departs from the plan in three ways. The manifest is Swift code with notices in `ModelNotices.swift`. Files are pinned per file to Apple's Hugging Face revisions until Lutty release assets exist. The transport is an ephemeral URLSession with Range resume. **Owner policy update (5 December 2026):** bundle all ML models used by Lutty whose model footprint is **≤ 100 MB** directly inside the app and CLI distribution (`rnnoise` 2.85 MB, `depth-anything-v2-small` 49.82 MB, `sam2.1-small` 93.89 MB) so core features work out of the box and offline, keeping download-on-demand only for models `> 100 MB`. Next: Smart Masks Click (Stage 2) and Depth Effects (Plan 11) via `ModelRuntime` + `AnalysisScheduler` + `AnalysisArtifactStore`, `Scripts/fetch-models.sh` + `Scripts/build-app.sh` ≤ 100 MB model bundling, then Settings compute-unit and cache-limit controls and Jobs tray pause/resume wiring. See [OPEN_ISSUES](../OPEN_ISSUES.md#on-device-ml-foundation).

## Bundled Model Policy (≤ 100 MB)

**Owner decision (5 December 2026):** Every ML model actively used by the app ships bundled with `Lutty.app` and `lutty-cli` as long as the model's packaged footprint is **≤ 100 MB** (`100_000_000` decimal bytes per model). First-use downloads via `ModelStore` are reserved for models **> 100 MB** (such as Whisper Small at ~217 MB and Whisper Turbo at ~646 MB).

| Model ID | Feature(s) | Exact Payload in `ModelManifest.swift` | Policy (5 Dec 2026) | Distribution Route |
|---|---|---|---|---|
| `rnnoise` | Audio Denoise | `2,849,789` bytes (**2.85 MB**) | **Bundled** (`≤ 100 MB`) | Existing `Lutty_CRNNoise.bundle` inside `Lutty.app/Contents/Resources/` & beside `lutty-cli`. |
| `depth-anything-v2-small` | [Depth Effects](11-depth-effects-NEXT.md) | `49,819,122` bytes (**49.82 MB**) | **Bundled** (`≤ 100 MB`) | Fetched by `Scripts/fetch-models.sh`, compiled/packaged into `Lutty.app/Contents/Resources/Models/` & `dist/Lutty_Models.bundle`. |
| `sam2.1-small` | [Smart Masks](10-smart-masks-NEXT.md) | `93,893,011` bytes across 3 components (**93.89 MB**) | **Bundled** (`≤ 100 MB`) | Fetched by `Scripts/fetch-models.sh`, compiled/packaged into `Lutty.app/Contents/Resources/Models/` & `dist/Lutty_Models.bundle`. |
| Conditional future models `≤ 100 MB` | Shots ([30](30-shot-detection-and-per-shot-grading.md)), Stems ([21](21-music-ducking-and-stem-separation-LATER.md)) | TransNetV2 (~16 MB), SCNet Base (~34.5 MB) | **Bundled** once cleared & adopted (`≤ 100 MB`) | Added to `fetch-models.sh` + `build-app.sh` only when provenance gates pass. |
| Large models `> 100 MB` | Captions ([20](20-captions-and-transcript-editing-LATER.md)), Semantic Search ([50](50-semantic-search-and-style-suggestions-LATER.md)) | Whisper Small (~217 MB), Whisper Turbo (~646 MB), OpenCLIP (~131–150 MB) | **Download on demand** (`> 100 MB`) | Inline download prompt + `Settings › Models` + `lutty-cli models fetch`. |

### Implementation Requirements for ≤ 100 MB Bundling

1. **No large binary blobs in Git.** Keep large `.mlpackage` / `.mlmodelc` weights out of `Sources/` and Git history. Add `Scripts/fetch-models.sh` to download and SHA-256-verify all manifest models marked `≤ 100 MB` into a shared machine cache (`${LUTTY_BUILD_MODELS_CACHE:-$HOME/Library/Caches/Lutty/BuildModels}`), re-using verified files across incremental builds and worktrees.
2. **Release & app packaging (`Scripts/build-app.sh`).**
   - Default `LUTTY_BUNDLE_MODELS=1` for release builds (enforced by `release-to-lutty-share.sh`); allow `LUTTY_BUNDLE_MODELS=0` for quick headless developer smoke builds when specified.
   - Pre-compile `.mlpackage` components to `.mlmodelc` via `xcrun coremlcompiler compile` (or copy verified packages when `.mlmodelc` targets macOS 14+ compatibility) into `Lutty.app/Contents/Resources/Models/<modelID>/<version>/` and a sibling `dist/Lutty_Models.bundle` beside `lutty-cli` (matching how `Lutty_CRNNoise.bundle` ships today in [build-app.sh:63-64](../Scripts/build-app.sh#L63-L64)).
   - Enforce a **per-model `≤ 100 MB` (`100_000_000` bytes)** size check in `Scripts/build-app.sh` so an oversized `> 100 MB` checkpoint cannot silently inflate the `.app` zip.
   - Copy each bundled model's verbatim SPDX licence notice (`NOTICE.txt` / `COPYING`) alongside the bundle so `AcknowledgementsView` and offline installs always have complete attribution.
3. **`ModelStore` resolution & CLI parity.**
   - `ModelStore` resolves models in order: (a) bundled resource directory (`Bundle.main.resourceURL/Models/` or sibling `Lutty_Models.bundle` next to `lutty-cli`), then (b) user-managed `~/Library/Application Support/Lutty/Models/`, then (c) HTTPS download fallback (when running an unbundled dev binary).
   - Models loaded from the app/CLI bundle report `"delivery": "bundled"` and `Bundled in app` in `Settings › Models` and `lutty-cli models list`, work with **zero network access** and zero first-use download prompt, cannot be removed (`E_MODEL_NOT_REMOVABLE`), and pass `lutty-cli models verify` against their pinned digests / receipts.
   - Removing older user-downloaded copies on upgrade: if the running app bundles the same or newer version of `sam2.1-small` or `depth-anything-v2-small`, offer or run safe cleanup of redundant cached downloads in `~/Library/Application Support/Lutty/Models/` without breaking offline access.

## Experience

### Where it lives and why

The foundation has no dedicated top-level rail tab. It surfaces at the exact places the user is already looking:

- **Inline at any ML feature button** (inspector section, viewer toolbar, timeline lane, or filmstrip context menu): first-use download prompt, inline progress bar, and stale/failed retry controls. Never a modal detour to Settings.
- **On-device marker (`OnDeviceBadge`)**: placed in the header of every ML inspector section and inside every first-use download prompt so local features are visibly distinct from the **AI Generation** tab (which gains a contrasting `Cloud · OpenRouter` badge).
- **Filmstrip tiles (`Filmstrip.swift`) and inspector headers**: compact `AnalysisStatusChip` overlays show queued, running, paused, stale, and failed analysis states without blocking selection or scrubbing.
- **Jobs tray (`BackgroundJobsButton` / `BackgroundJobsTray.swift`)**: mirrors every active model download and multi-second analysis run alongside exports, Apple Photos imports, and cloud generation jobs, with pause/resume/cancel controls.
- **`Settings › Models` (`SettingsSection.models` in `LuttySettingsPanel.swift`)**: central inventory of bundled, downloaded, available, and system-framework models with disk usage, licence badges, compute-unit policy, cache limits, `Download All`, `Remove`, and `Licences & Acknowledgements…`.
- **Menu bar (`Lutty Tools` in `LuttyApp.swift`)**: adds `Empty Analysis Cache` directly below `Empty Preview Cache`, and `Model Licences…` opening `AcknowledgementsView`.

### Primary workflow: first-use download to result

1. User opens a photo or video in **Styles**, **Picture**, **Audio**, or **Media** and clicks an ML control whose model is not yet installed (for example, **Click** under Smart Masks, which requires `sam2.1-small`).
2. The button does not open a modal alert or switch tabs. Instead, an inline download card expands directly beneath the pressed control (inside the same 378 pt inspector column, or anchored as a compact non-modal popover if the button sits in a viewer toolbar or timeline lane).
3. The card displays the model name, exact download size, on-device marker, licence tag, and two buttons: **Download** (prominent) and **Cancel**.
4. User clicks **Download**:
   - `ModelStore` checks free disk space and network reachability before issuing any request.
   - The card switches in place to a determinate progress bar (`Downloading 42 / 94 MB · 11 s left`) with an inline cancel (`×`) button.
   - A matching `BackgroundJob` of kind `.modelDownload` appears immediately in the right-rail **Jobs** tray so the user can switch tabs or continue editing while it downloads.
5. When bytes finish streaming, `ModelStore` verifies SHA-256 (`Verifying…`) and compiles `.mlpackage` to `.mlmodelc` (`Optimising for this Mac…`), then installs atomically.
6. The moment installation succeeds, the inline card collapses and the originally requested feature action executes automatically (no second click). Subsequent uses start immediately with zero prompt.
7. Later, the user opens **Settings › Models** (`⌘,`, then **Models** segment) to inspect disk space, click a licence badge to read the verbatim Apache-2.0/MIT/BSD notice, switch compute units, or click **Remove** to reclaim space.

### Secondary workflows

- **Pre-fetching for offline / travel work ("Download All")**: Before boarding a flight, the user opens **Settings › Models** and clicks **Download All** (e.g. `Download All · <compatible download total>`). `ModelStore` queues every compatible, not-yet-installed downloadable model sequentially into the **Jobs** tray with per-model cancel and a single **Cancel All** action. Installed and bundled models work 100% offline thereafter with zero network activity.
- **CLI-driven provisioning and shared cache**: A headless pipeline or power user runs `lutty-cli models fetch sam2.1-small depth-anything-v2-small` and then runs feature CLI commands (e.g. shot detection or transcription). Both `lutty-cli` and `Lutty.app` read and write the same `~/Library/Application Support/Lutty/Models/` and `~/Library/Caches/Lutty/Analysis/` directories under file locks, so opening the same media in `Lutty.app` immediately hits the warm analysis cache.
- **Batch and Automation preflight**: When a user selects an Automation workflow or Batch preset that depends on an uninstalled model, the Batch/Automation preview strip lists the missing model(s) and total download size with one inline `Download Required Models · 144 MB` button before queueing exports.
- **Thermal / Low Power Mode background run**: User kicks off analysis across 60 clips in the filmstrip. The visible clip in the viewer always runs first (`.interactive` priority). If the Mac enters Low Power Mode or `.serious` thermal state, queued background tiles transition to `Paused · Low Power Mode` (or `Paused · Mac is warm`) in the Jobs tray and show a small pause chip on queued filmstrip tiles; the user can click **Run Anyway** in the Jobs tray or let Lutty resume automatically once the Mac cools or power mode changes.

### Exact controls, states, copy, and ASCII mockups

#### 1. Inline first-use download control (`ModelActionButton` / `InlineModelDownloadPrompt`)

States and exact copy:

| State | Visual & exact copy | Actions |
|---|---|---|
| `idle` (installed / bundled / system) | Standard `LuttyIconButton` or feature toggle; no download chrome. | Executes feature immediately. |
| `firstUsePrompt` (missing, online) | Expanded raised card (`LuttyTheme.raised`, 8 pt radius, 1 pt `LuttyTheme.divider` border) anchored under the button:<br>Title: `Download <Feature Model Name> model · <Size>` (e.g. `Download Subject Masks model · 94 MB`)<br>Caption: `[On-Device]` `Apache-2.0 · Saved locally; media never leaves this Mac.` | `Download` (prominent), `Cancel` (collapses card). |
| `downloading` | Determinate `ProgressView(value:)` + monospaced caption: `Downloading 42 / 94 MB · 11 s left` (or `Downloading 42 / 94 MB` before ETA stabilizes). | Inline `×` (`Cancel download`, saves resume data). |
| `verifying` / `compiling` | Indeterminate or stage bar: `Verifying checksum…` → `Optimising for this Mac…` | Inline `×` (`Cancel`). |
| `offline` (missing, no network) | Muted card with `wifi.slash` icon: `Offline — connect to download <Name> (<Size>).` | `Retry` (re-checks reachability), `Cancel`. |
| `lowDisk` | Orange warning icon: `Not enough free space. Need <Required>, <Available> free.` | `Settings › Models…`, `Cancel`. |
| `unsupportedOS` / `unsupportedHardware` | Info icon: `Requires macOS <Min> on Apple silicon.` (or fallback note if a classical/Vision fallback exists). | `Use Basic Mode` (when feature defines a fallback) or disabled. |
| `failed` | Red/orange `exclamationmark.triangle`: `<Actionable error>` (e.g. `Download interrupted at 42 MB.` or `Checksum mismatch — file discarded.`) | `Resume` (if resume data exists) or `Retry`, `Cancel`. |
| `updateAvailable` (installed older version) | Feature runs immediately with the installed version. A non-blocking subtle pill in `Settings › Models` (and optional inspector disclosure) reads `Update available · v<New> (<Size>)`. Never blocks offline work. | `Update` (in Settings › Models). |

ASCII mockup (378 pt inspector column):

```text
+----------------------------------------------------+
| Smart Masks                          [On-Device]   |
| Mask [ Click ▾ ]              |
| +------------------------------------------------+ |
| | Download Subject Masks model · 94 MB           | |
| | On-Device · Apache-2.0 · Runs locally on Mac   | |
| | [  Download  ]  [ Cancel ]                     | |
| +------------------------------------------------+ |
+----------------------------------------------------+

During download (same slot, no layout jump):
+----------------------------------------------------+
| Smart Masks                          [On-Device]   |
| Mask [ Click ▾ ]              |
| +------------------------------------------------+ |
| | Subject Masks model                        [x] | |
| | [==============>-----------] 54%               | |
| | Downloading 51 / 94 MB · 9 s left              | |
| +------------------------------------------------+ |
+----------------------------------------------------+
```

Accessibility:
- Prompt container: `accessibilityElement(children: .contain)`, label `"Download <Model Display Name>"`.
- Primary button: label `"Download <Model Display Name>, <Formatted Size>"`, hint `"Downloads model weights from a verified source. Runs on this Mac."`.
- Progress bar: `accessibilityLabel("<Model Display Name> download")`, `accessibilityValue("<Percent> percent, <Downloaded> of <Total>")`.
- Cancel button: `accessibilityLabel("Cancel <Model Display Name> download")`.

#### 2. On-device marker vs Cloud AI Generation marker (`OnDeviceBadge` / `CloudServiceBadge`)

| Marker | Placement | Visual | Exact copy & tooltip |
|---|---|---|---|
| `OnDeviceBadge` | Inspector header of every ML section, inline download prompt, `Settings › Models` header. | Capsule (`LuttyTheme.raised` fill, `LuttyTheme.divider` 1 pt stroke, `LuttyTheme.secondary` 11 pt medium text, `lock.shield` SF Symbol). | Label: `On-Device`<br>Tooltip title: `Runs on This Mac`<br>Tooltip detail: `Your photos, videos, and audio never leave this Mac. Network access is used only to download verified model files.` |
| `CloudServiceBadge` | Header of `GenerationPanel.swift` beside `AI Generation` title and in `GenerationReviewSheet`. | Capsule (`LuttyTheme.accent.opacity(0.14)` fill, `LuttyTheme.accent.opacity(0.55)` stroke, `LuttyTheme.accent` 11 pt medium text, `icloud` SF Symbol). | Label: `Cloud · OpenRouter`<br>Tooltip title: `Cloud Service`<br>Tooltip detail: `Sends your prompt and approved reference media to OpenRouter after cost review.` |

#### 3. Analysis progress chips (`AnalysisStatusChip`)

**Filmstrip tiles (`Filmstrip.swift`)**: overlaid at `.topTrailing` with 4 pt inset inside the clipped thumbnail `ZStack`, never covering the filename below:

```text
+--------------------+  +--------------------+  +--------------------+
|              ( 45%)|  |                [||]|  |                [ !]|
|   [ thumbnail ]    |  |   [ thumbnail ]    |  |   [ thumbnail ]    |
|                    |  |                    |  |                    |
| Clip_0142.MP4      |  | Clip_0143.MP4      |  | Clip_0144.MP4      |
+--------------------+  +--------------------+  +--------------------+
  Analysing (ring)        Paused (battery/hot)    Failed / Stale (!)
```

- `analysing`: 18 pt dark translucent capsule (`Color.black.opacity(0.75)`) with a 10 pt circular progress ring (`LuttyTheme.accent` stroke); tooltip shows `"Analysing · <Feature> · 45%"`.
- `paused`: 18 pt pill with `pause.fill` in `LuttyTheme.secondary`; tooltip shows `"Paused · Low Power Mode"` or `"Paused · Mac is warm"`.
- `stale`: 18 pt pill with `arrow.clockwise` in amber (`Color.orange`); shown only when the active tab uses that analysis and the source file or model version changed since caching; tooltip shows `"Analysis outdated — source or model changed."`.
- `failed`: 18 pt pill with `exclamationmark.triangle.fill` in red/orange; tooltip shows the concise error message.
- `ready`: no persistent clutter on idle filmstrip tiles unless the active feature specifically filters/annotates by analysis status (e.g., Search/Cull badges in their own feature plan).

**Inspector header / section strip (`AnalysisInspectorStatusRow`)**:

```text
Analysing:
+----------------------------------------------------+
| (o) Analysing shots · 62%                      [x] |
+----------------------------------------------------+

Ready (cached):
+----------------------------------------------------+
| [v] Ready · Cached · 14 shots          [Re-analyse]|
+----------------------------------------------------+

Stale (file modified or model upgraded):
+----------------------------------------------------+
| [!] Outdated · Source changed          [Re-analyse]|
+----------------------------------------------------+

Paused (Low Power Mode / Thermal):
+----------------------------------------------------+
| [||] Paused · Low Power Mode           [Run Now]   |
+----------------------------------------------------+

Failed:
+----------------------------------------------------+
| [!] Analysis failed · Corrupt audio    [Retry]     |
+----------------------------------------------------+
```

#### 4. `Settings › Models` (`LuttySettingsPanel.swift`)

`SettingsSection` expands from 3 to 4 segments: `Keyboard Shortcuts` (`keyboard`), `Tools` (`wrench.and.screwdriver`), `Models` (`cpu`), `Appearance` (`circle.lefthalf.filled`).

ASCII mockup (`LuttyWorkspaceSplit`, left `LuttyWorkspacePage` + right 378 pt inspector):

```text
+----------------------------------------------------------------+------------------------------------------+
| On-Device Models                                               | Settings                                 |
|                                                                | [kb] [tools] [*models*] [appearance]     |
| +------------------------------------------------------------+ |                                          |
| | [lock.shield] Private and on-device                        | | Storage                                  |
| | Your photos, videos, and audio never leave this Mac.       | | +--------------------------------------+ |
| | Network access is used only to download verified models.   | | | Downloaded models          144 MB    | |
| +------------------------------------------------------------+ | | Analysis cache       312 MB / 4 GB   | |
|                                                                | | | Available on volume        84.2 GB   | |
| DOWNLOADABLE MODELS (> 100 MB)                               | | +--------------------------------------+ |
| +------------------------------------------------------------+ | |                                          |
| | Speech Transcription (Whisper Small)    217 MB       [MIT]   | | [ Download All (> 100 MB) ]              |
| | Captions & Transcript · v3.0 · Not downloaded [ Download ] | | [ Verify Installed ]                     |
| +------------------------------------------------------------+ | [ Clear Analysis Cache ]                 |
| | Speech Transcription (Whisper Turbo)  ≈646 MB unpacked [MIT]   | | [ Licences & Acknowledgements… ]         |
| | Captions & Transcript · v3.0 · Not downloaded [ Download ] | |                                          |
| +------------------------------------------------------------+ | ---------------------------------------- |
|                                                                | Performance                              |
| BUILT-IN, BUNDLED (<= 100 MB) & APPLE FRAMEWORKS             | Compute Units   [ Automatic          v ] |
| +------------------------------------------------------------+ | Analysis Cache  [ 4 GB               v ] |
| | Voice Denoise (RNNoise v0.2)          2.85 MB [BSD-3-Cl.]   | | [x] Pause background analysis on Low     |
| | Audio Denoise · Bundled in app                             | |     Power Mode                           |
| +------------------------------------------------------------+ | [x] Remove older versions after upgrade  |
| | Depth Map (Depth Anything V2 Small)  49.8 MB [Apache-2.0]  | |                                          |
| | Depth Blur & Relight · Bundled in app                      | | ---------------------------------------- |
| +------------------------------------------------------------+ | On-Device Privacy                        |
| | Subject Masks (SAM 2.1 Small)        93.9 MB [Apache-2.0]  | | Models <= 100 MB ship bundled in Lutty.  |
| | Click & Tracked Masks · Bundled in app                     | | Larger models use pinned HTTPS + SHA-256.|
| +------------------------------------------------------------+ |                                          |
| | Apple Vision, Audio & VideoToolbox      OS   [macOS API]   | |                                          |
| | Subject, Person, OCR, Voice Isolation · macOS 14–26        | |                                          |
| +------------------------------------------------------------+ |                                          |
+----------------------------------------------------------------+------------------------------------------+
```

Controls in `Settings › Models`:
- **Model row licence badge** (e.g. `Apache-2.0`, `MIT`, `BSD-3-Clause`): button opening `AcknowledgementsView` scrolled directly to that model's notice.
- **Row primary action**: `Download` (idle), `Cancel` (downloading/compiling), `Update` (newer manifest version available, secondary `Remove`), `Remove` (installed; destructive confirmation inline popover `"Remove <Name> and free <Size>? Existing edits stay intact."` — never blocks if an analysis job is actively holding a lease, instead disables with tooltip `"In use by an active analysis job."`).
- **Download All**: calculates exact remaining bytes across all downloadable models supported by the current macOS/hardware; disabled when all supported models are installed or when offline.
- **Verify Installed**: runs SHA-256 / receipt integrity checks on all installed models and reports `"All N installed models verified."` or flags corrupted entries with a one-click `Repair` action.
- **Clear Analysis Cache**: clears `~/Library/Caches/Lutty/Analysis/` via `AnalysisCache.clear()`, keeping downloaded models and user edits untouched.
- **Compute Units picker**: `Automatic` (default; uses each model's manifest preference, typically `.all`), `CPU & Neural Engine`, `CPU & GPU`, `CPU Only`. Changes apply to newly loaded models and unload idle models so the next run picks up the preference.
- **Analysis Cache limit picker**: `1 GB`, `2 GB`, `4 GB` (default), `8 GB`, `16 GB`.
- **Pause background analysis on Low Power Mode** toggle: default `true`.
- **Remove older versions after upgrade** toggle: default `true`.

#### 5. `AcknowledgementsView` sheet

Modal sheet (`540 × 480 pt`, dark `LuttyTheme.inspector` surface) opened from `Settings › Models`, any model row licence badge, or `Lutty Tools → Model Licences…`:

```text
+---------------------------------------------------------------+
| Model Licences & Acknowledgements                       [Done]|
+---------------------------------------------------------------+
| Search notices…                                               |
|                                                               |
| > RNNoise v0.2 (Bundled)                        BSD-3-Clause  |
|   Copyright (c) 2017 Mozilla, 2018 Gregor Richards            |
|   https://github.com/xiph/rnnoise                             |
|                                                               |
| v SAM 2.1 Small (Installed · v2.1)               Apache-2.0   |
|   Copyright (c) Meta Platforms, Inc. / Apple Core ML port     |
|   https://github.com/facebookresearch/sam2                    |
|   +---------------------------------------------------------+ |
|   | Apache License, Version 2.0 ...                         | |
|   +---------------------------------------------------------+ |
|   [ Copy Notice ]                                             |
+---------------------------------------------------------------+
```

### Shortcuts, tooltips, and accessibility

- **Shortcuts (`Shortcuts.swift`)**: No new default global shortcut is consumed by the foundation (avoiding shortcut exhaustion). Opening Settings remains `⌘,` (`ShortcutAction.settingsTab`). A new optional unbound `ShortcutAction.openModels` (`"Open On-Device Models"`, group `.navigation`, scope `.global`, `defaults: []`) lets power users bind a key directly to `Settings › Models`.
- **Tooltips**: Every control uses `.optionTooltip(_:detail:placement:action:)`, respecting `LuttySettings.shared.tooltips`.
- **Accessibility**: All status chips and badges expose semantic labels and values; `OnDeviceBadge` combines icon + text into a single accessibility element (`"On-Device. Runs locally on this Mac."`); progress announcements throttle to avoid VoiceOver chatter.

### Integration with History, Automation, Batch, Export, Help tutorials, and Settings

- **History (`EditHistory.swift`)**: Model downloads and read-only analysis runs are **not** edits and do **not** pollute Undo/Redo history. When a feature turns analysis output into an edit (mask layer, timeline cuts, text captions), that feature commits through the existing `Workspace` edit transaction path.
- **Automation (`AutomationWorkflow.swift`) & Batch (`BatchPanel.swift`)**: The foundation exposes `ModelPreflight` (`missingModels(for: Set<ModelID>) -> [ModelDescriptor]`). Before replaying a workflow or starting a Batch run whose steps declare required ML models, preflight checks availability and surfaces missing models in the preview summary with a single inline download action.
- **Export (`ProductionExport.swift` / `VideoExport.swift`)**: Exports read from `AnalysisCache` first; if an export needs an uncached analysis result, it runs the analyser through `AnalysisScheduler` at `.interactive` priority and cancels cleanly if the export job is cancelled. Removing a model does **not** break already-baked edits whose masks/cuts/text are stored in the project edits, and warns cleanly if a live-evaluated model effect needs the model re-downloaded.
- **Help tutorials (`TutorialGuide.swift` / `GuidedTutorials.swift`)**: Tutorials that showcase ML features prefer bundled or Apple Vision models so they work offline without waiting on large downloads. The foundation registers `TutorialAnchor.settingsModels` and `TutorialAnchor.modelDownload(String)` so any future ML tutorial can anchor a coach bubble onto an inline download card or `Settings › Models`.
- **Settings (`LuttySettings.swift`)**: Persists `mlComputeUnits`, `analysisCacheLimitBytes`, `pauseAnalysisOnLowPowerMode`, and `pruneOldModelVersions` in `LuttySettings.StoredSettings` (backwards-compatible optional fields in `LuttyPreferences.v1`).

### Privacy copy (exact strings)

- **Settings › Models banner**:
  `Private and on-device. Your photos, videos, and audio never leave this Mac. Network access is used only to download verified model files.`
- **Inline download prompt caption**:
  `On-Device · <SPDX> · Runs locally on your Mac.`
- **`README.md` (new `## Privacy & On-Device ML` section)**:
  `All editing, audio restoration, and ML analysis features in Lutty run entirely on your Mac using Apple frameworks (Vision, VideoToolbox, AudioToolbox, Speech) and Core ML. No photos, videos, audio, transcripts, or embeddings are uploaded to any server. Network access is used only when you choose to download an optional on-device model (verified against a pinned HTTPS URL and SHA-256 checksum) or when you explicitly submit a paid job in AI Generation (OpenRouter), which is clearly marked as a cloud service and requires a cost review before sending anything.`

### Empty, failure, offline, and slow-machine states

- **No models downloaded yet**: `Settings › Models` never looks broken or empty—built-in RNNoise and Apple framework rows appear as `Built-in`, and downloadable models show clear feature tags and sizes.
- **Offline**: `NWPathMonitor` reports offline immediately; uninstalled features show the inline offline message without spinning; installed/bundled models run identically to online mode.
- **Interrupted download / app quit during download**: `URLSessionDownloadTask` resume data is saved on cancel or termination (`ExportAppDelegate.applicationShouldTerminate` saves resume data for active model downloads without blocking quit behind an export-style confirmation dialog, unless an export is also active). Re-clicking `Download` resumes from the last byte.
- **8 GB Mac**: `ModelRuntime` lowers the idle unload timeout from 120 s to 30 s and enforces strict single-heavy-model residency.
- **Latency targets ("what great feels like")**:
  - `ModelStore.status(for:)` and manifest lookup: `< 2 ms` (in-memory manifest + cached filesystem check).
  - `AnalysisCache.get(_:)`: `< 5 ms` median for metadata/JSON/mask payloads up to 2 MB.
  - First-use download prompt appears in `< 16 ms` (1 frame) after button click; zero main-thread blocking during download, SHA-256 verification, `.mlpackage` compilation, or model loading.
  - Jobs tray progress updates throttled to `≤ 10 Hz` and scoped to `BackgroundJobs` so editor canvas/video playback never redraws because of a progress tick.

---

## Model and platform

### Shared model catalogue

Use these IDs in model receipts, CLI and cache records. Publish enabled entries only when the feature and pinned artifacts ship. File weights and download archives have different byte counts. System frameworks have no Lutty-distributed weights.

| ID | Plans and source | Code and weights | Footprint and format | Minimum and fallback |
|---|---|---|---|---|
| `apple-vision` | 10–12, 31, 41, 50–51. [Apple Vision](https://developer.apple.com/documentation/vision) | Apple SDK and OS assets | 0 MB. System-managed compute. | macOS 14 baseline via `VN*`. Culling aesthetics gates on 15; technical scores on 14. |
| `apple-sound` | 21 and B7. [Sound Isolation](https://developer.apple.com/documentation/audiotoolbox/kaudiounitsubtype_ausoundisolation) · [Sound Analysis](https://developer.apple.com/documentation/soundanalysis/snclassifysoundrequest) | Apple SDK and OS assets | 0 MB. System-managed compute. | Voice isolation macOS 13+ and system sound classification 12+. Check component and format. Existing Audio tools on failure. |
| `apple-videotoolbox` | 40, 41, 42, 52. [VideoToolbox frame processing](https://developer.apple.com/documentation/videotoolbox/frame-processing) | Apple SDK and system-managed weights | Full-quality SR may require an Apple asset of unpublished size. System-managed compute. | v15.4 FRC, motion blur and optical flow. v26 low-latency effects, temporal denoise and general SR. Per-configuration gates. Blend/cadence, Vision flow, spatial denoise and Lanczos respectively. |
| `apple-speech` | 20. [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) · [SFSpeechRecognizer](https://developer.apple.com/documentation/speech/sfspeechrecognizer) | Apple SDK and system-managed weights | Locale assets of unpublished size. System-managed compute. | v26 SpeechAnalyzer/Transcriber plus locale and device support. On-device-only legacy recognizer on eligible v14+ systems or manual editing. |
| `rnnoise` | B7/B12, existing bundled component. [Xiph RNNoise](https://github.com/xiph/rnnoise) | BSD-3-Clause in the vendored Xiph code and generated model sources | 2,849,789 compressed bytes in the bundled rnnoise-model.lzfse resource. Native C SIMD. | macOS 14+, spectral fallback. |
| `sam2.1-small` | 10, **Subject Masks**. [Apple conversion and packages](https://huggingface.co/apple/coreml-sam2.1-small) · [Meta code](https://github.com/facebookresearch/sam2) · [Meta checkpoint](https://huggingface.co/facebook/sam2.1-hiera-small) | Apache-2.0 code and weights | ≈94 MB download. Three FP16 Core ML image components. `.all`. | Target macOS 14, verify published spec or re-export. Vision foreground instance when suitable, otherwise Brush. |
| `depth-anything-v2-small` | 11, **Depth Effects**. [Upstream checkpoints and terms](https://github.com/DepthAnything/Depth-Anything-V2#license) · [Apple package](https://huggingface.co/apple/coreml-depth-anything-v2-small) | Apache-2.0 code and Small weights | ≈49.8 MB download. Apple FP16 ML Program. `.all`. | Target macOS 14, verify or convert pinned source. Keep depth effects off until the map is available. |
| `whisper-large-v3-turbo-q4` | 20, **Speech Transcription**. [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) · [OpenAI licence](https://github.com/openai/whisper#license) · [Argmax artifacts](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/0f63a7800b00dd0226abd051b906c246e1907482) | MIT runtime, upstream weights and Argmax release | 645.7 MB unpacked at the pinned revision. Compiled Core ML components and local tokenizer. Verify actual quantization in receipt. ANE-eligible encoder and vendor decoder defaults. | macOS 14+ Apple silicon for Lutty. Apple Speech or manual edits on other machines. |
| `whisper-small-q` | 20, **Speech Translation (Small)** and Smaller Download. Same sources as Turbo. Required for English translation because Turbo lacks translation training. | MIT runtime and weights | 217.4 MB unpacked at the pinned revision. Compiled Core ML components and tokenizer. | macOS 14+ Apple silicon for Lutty. Source-language captions work independently. |
| `transnetv2` | 30, **Shot Detection**, conditional. [Author code and tracked TensorFlow checkpoint](https://github.com/soCzech/TransNetV2) · [PyTorch converter](https://github.com/soCzech/TransNetV2/tree/master/inference-pytorch) | Repo MIT includes tracked checkpoint files; confirm commercial release interpretation and data provenance | ≈15.5 MB FP16 Core ML, ≈30.5 MB FP32 estimate; on-demand exception to small-model bundle preference. `.all`. | Target macOS 14. Classical detector ships first. |
| `scnet-base` | 21, **Stem Separation**, conditional. [Author source](https://github.com/starrytong/SCNet) · [Weights grant](https://github.com/starrytong/SCNet/issues/35) · [Conversion reference](https://github.com/demixr/scnet-executorch) | MIT code and author-confirmed MIT checkpoint. Owner gate for MUSDB provenance. | ≈23–46 MB estimated, fixed-shape Core ML spectral model, `.cpuAndGPU`. | Target macOS 14 Apple silicon. Apple Voice/Residual where qualified or existing Audio controls. |
| `openclip-vit-b32` | 50, **Semantic Search**, conditional. [OpenCLIP](https://github.com/mlfoundations/open_clip/blob/main/LICENSE) · [LAION DataComp-XL weight card](https://huggingface.co/laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K) | MIT code and MIT checkpoint card; publisher describes deployed use as out of scope. Owner and in-domain validation gate. | ≈155 MB palettized target or ≈305 MB FP16. One ID with image, text and tokenizer artifacts. `.all` on Apple silicon. | Target macOS 14. Filename search and built-in Vision similarity. |

See the feature plans for latency targets and release tests. In particular, the planned conversions for TransNetV2, SCNet Base and OpenCLIP have no verified Lutty runtime measurements. Sky, licence plates, RIFE and Real-ESRGAN are evaluation candidates outside the enabled catalogue.

### Platform, compilation, and runtime conventions

Apple asset installs use the same inline component and `.modelDownload` Jobs bridge. Use the system framework’s asset API rather than fetching URLs through `ModelStore`. Display **Download <Feature Model Name> model** with **Apple system asset** when the platform publishes no size. Show indeterminate progress until a percentage is available. Cancel the request where Apple exposes cancellation, otherwise detach the subscriber and report that macOS may finish the install. `models fetch` is for Lutty downloadable entries. An explicit headless system-asset install requires the requesting feature’s opt-in.

Feature-specific cache wrappers encode or decode their payloads over `AnalysisCache`. Use `AnalysisCacheKey(source:featureID:modelID:modelVersion:parameters:schemaVersion:)` with `SourceFingerprint`. Pure deterministic paths use a stable local engine ID and algorithm version in the key without a model catalogue entry. Submit long analysis as `AnalysisJobRequest` through `AnalysisScheduler` and bridge via `workspace.ml`. Downloads appear immediately as `.modelDownload`; analysis over 500 ms appears as `.analysis`. Use `ModelActionButton` and `InlineModelDownloadPrompt` with the manifest’s name and bytes at point of use, `ModelStore` for install and `ModelRuntime.acquire(_:artifact:)` for runtime leases. Whole model versions can have multiple required components. Keep source analysis keyed independently of grade or timeline wherever the analysis samples the original source.


- **Deployment target**: macOS 14.0+ on Apple silicon (`Package.swift` `platforms: [.macOS(.v14)]`).
- **SDK and runtime availability.** `Package.swift` declares Swift tools 6.0 and macOS 14. `README.md` requires a Swift 6 toolchain and does not pin Xcode. Compile the baseline with plain `swift build`. In the app and CLI release build entry points, probe the selected `xcrun --sdk macosx` SDK and Swift imports before passing `-Xswiftc -DLUTTY_HAS_VT_FRAME_PROCESSOR` (SDK 15.4+) and `-Xswiftc -DLUTTY_HAS_MACOS26_ML` (SDK 26+). A new compiler alone does not prove SDK declarations exist. Wrap symbol references under the relevant flag, with a buildable baseline stub, and then use `#available` and runtime device, format, dimension or locale checks. VT wrappers use the 15.4 SDK’s `processorSupported` spelling in that build and the SDK 26+ `isSupported` spelling in the modern build. Keep both app and CLI targets on the same flags and test baseline/15.4/26+ builds. [Apple VideoToolbox API history](https://developer.apple.com/videos/play/wwdc2025/300/) · [Apple SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer)
- **Core ML async APIs**: Use `MLModel.compileModel(at:) async throws -> URL` (macOS 13.0+) and `MLModel.load(contentsOf:configuration:) async throws -> MLModel` (macOS 12.0+) off the main actor. Never call the deprecated synchronous `MLModel.compileModel(at:)` or load models on `@MainActor`.
- **No external Python runtime**: All model conversions (`.pth` / `.safetensors` → `.mlpackage`) happen offline via maintainer scripts in `Scripts/models/` and are published as pinned, SHA-256-verified archives (`.zip` or `.tar.gz`). End users never install Python or `coremltools`.

---

Lutty runs Core ML and Apple framework inference through the system SDK on macOS 14+. SQLite is the system SQLite library (public-domain source), and CryptoKit and Foundation provide checksums and transport. Converter environments are maintainer-only and pinned separately. Apple coremltools (BSD-3-Clause), PyTorch (BSD-style) and the reference TensorFlow converter for TransNetV2 (Apache-2.0) add no end-user footprint. Verify converter provenance and target `ct.target.macOS14`. ML Program support alone does not establish graph compatibility or ANE placement. [Apple Core ML](https://developer.apple.com/documentation/coreml) · [Apple ML Program conversion](https://apple.github.io/coremltools/docs-guides/source/convert-to-ml-program.html) · [coremltools licence](https://github.com/apple/coremltools/blob/main/LICENSE.txt) · [PyTorch licence](https://github.com/pytorch/pytorch/blob/main/LICENSE) · [TensorFlow licence](https://github.com/tensorflow/tensorflow/blob/master/LICENSE) · [SQLite copyright](https://sqlite.org/copyright.html)

## Implementation

### Files to add

| Target | Path | Key Types & Responsibilities |
|---|---|---|
| `LuttyCore` | `Sources/LuttyCore/ML/ModelManifest.swift` | `ModelID`, `ModelDescriptor`, `ModelArtifact`, `ModelWeightClass`, `ModelDelivery`, `ModelComputePreference`, `ModelManifest`, `ModelNotice` |
| `LuttyCore` | `Sources/LuttyCore/ML/ModelStore.swift` | `ModelStore` actor: status, paths, disk-space check, resumable download, SHA-256 verify, zip-slip-safe unpack, `MLModel.compileModel`, atomic install, upgrade/prune, remove, verify, file locking |
| `LuttyCore` | `Sources/LuttyCore/ML/ModelDownloadTransport.swift` | `ModelDownloadTransport` protocol, `URLSessionModelTransport` (GUI background `URLSession` + CLI standard `URLSession`, HTTPS-only + host allowlist + resume data persistence), `NetworkReachability` (`NWPathMonitor` wrapper) |
| `LuttyCore` | `Sources/LuttyCore/ML/ModelRuntime.swift` | `ModelRuntime` actor: on-demand `acquire(_:artifact:)` returning `ModelLease`, compute-unit resolution & fallback, one-heavy-model LRU eviction, idle timers, `DispatchSourceMemoryPressure` listener |
| `LuttyCore` | `Sources/LuttyCore/ML/ModelPreflight.swift` | `ModelPreflight`: computes missing models, total download bytes, and OS/hardware blockers for Batch and Automation workflows |
| `LuttyCore` | `Sources/LuttyCore/ML/AnalysisCache.swift` | `SourceFingerprint`, `AnalysisCache` (`AnalysisCacheKey`, `Entry`, `Stats`, `FeatureBreakdown`, `get`/`put`/`invalidate`/`clear`/`prune`, SQLite WAL index + atomic blob files) |
| `LuttyCore` | `Sources/LuttyCore/ML/AnalysisJob.swift` | `AnalysisJob`, `AnalysisPriority`, `AnalysisProgress`, `AnalysisState`, `AnalysisResultEnvelope`, `SystemResourceMonitor` (thermal + Low Power Mode), `AnalysisScheduler` actor (priority queue, coalescing, concurrency caps, pause/resume) |
| `LuttyCore` | `Sources/LuttyCore/Resources/models-manifest.json` | Pinned, versioned manifest for all bundled, downloadable, and OS-framework models |
| `LuttyCore` | `Sources/LuttyCore/Resources/Notices/*.txt` | Verbatim upstream licence and attribution text for every model (`rnnoise.txt`, `sam2.1.txt`, `depth-anything-v2-small.txt`, `whisper.txt`, `transnetv2.txt`, `scnet.txt`, `openclip.txt`) |
| `LuttyApp` | `Sources/LuttyApp/ML/ModelStoreController.swift` | `@MainActor final class ModelStoreController: ObservableObject` bridging `ModelStore`, `ModelRuntime`, `AnalysisScheduler`, and `BackgroundJobs` with ≤ 10 Hz progress throttling |
| `LuttyApp` | `Sources/LuttyApp/ML/ModelDownloadViews.swift` | `ModelActionButton`, `InlineModelDownloadPrompt`, `OnDeviceBadge`, `CloudServiceBadge`, `AnalysisStatusChip`, `AnalysisInspectorStatusRow` |
| `LuttyApp` | `Sources/LuttyApp/ML/ModelsSettingsView.swift` | `ModelsSettingsPage` + `ModelsSettingsInspector` for `Settings › Models`, plus `AcknowledgementsView` sheet |
| `LuttyCLI` | `Sources/LuttyCLI/ModelCommands.swift` | `ModelCommands` implementing `models list\|fetch\|remove\|verify` and `analysis status\|clear` |
| `Scripts` | `Scripts/models/README.md` + `Scripts/models/package-model.sh` | Maintainer-only reproducible packaging + SHA-256 manifest updater (not shipped in app) |

### Files to change (existing symbols verified)

| File | Exact Changes |
|---|---|
| `Package.swift` | Add `resources: [.process("Resources")]` to `.target(name: "LuttyCore", ...)` so `Bundle.module` carries `models-manifest.json` and `Notices/` for both `Lutty`, `lutty-cli`, and `swift test`. |
| `Sources/LuttyApp/BackgroundJobs.swift` | Add `BackgroundJob.Kind.modelDownload = "Model Download"` (symbol `"arrow.down.circle"`) and `.analysis = "On-Device Analysis"` (symbol `"cpu"`). Add `pause(_:detail:resume:)`, `resume(_:)` methods and `resumable: Bool` on `BackgroundJob`. Update `State.isActive` (or introduce `isOngoing`) so `.paused` jobs remain in the Active section with a Resume + Cancel action rather than moving to Recent. |
| `Sources/LuttyApp/BackgroundJobsTray.swift` | Render `Resume` / `Run Now` button (`play.fill`) alongside `Cancel` (`xmark`) when `entry.state == .paused && entry.resumable`. |
| `Sources/LuttyApp/LuttySettings.swift` | Add optional fields to `StoredSettings`: `mlComputeUnits: ModelComputePreference?`, `analysisCacheLimitBytes: Int64?`, `pauseAnalysisOnLowPowerMode: Bool?`, `pruneOldModelVersions: Bool?`, with `@Published` properties that forward to `ModelRuntime`, `AnalysisCache`, and `AnalysisScheduler`. |
| `Sources/LuttyApp/LuttySettingsPanel.swift` | Add `case models = "Models"` (icon `"cpu"`) to `SettingsSection`; wire `.models` in `LuttySettingsPanel` to `ModelsSettingsPage` and `ModelsSettingsInspector`. |
| `Sources/LuttyApp/LuttyApp.swift` | Own `let ml = ModelStoreController(jobs: jobs)` on `Workspace`; map `.modelDownload` and `.analysis` in `backgroundJobsButton` to open `Settings › Models` or current tab; add `Empty Analysis Cache` and `Model Licences…` to `CommandMenu("Lutty Tools")`; include installed model IDs/versions and analysis cache size (no user paths) in `copyDebugInfo()`. |
| `Sources/LuttyApp/ExportAppDelegate.swift` | In `applicationWillTerminate`, flush/save resume data for any active `ModelStore` downloads and cancel in-flight analysis tasks cleanly without blocking quit. |
| `Sources/LuttyApp/Filmstrip.swift` | Overlay `AnalysisStatusChip` at `.topTrailing` of `tile(_:height:thumbnailWidth:)` driven by `workspace.ml.tileState(for: url)` (isolated per-tile observer so unrelated tiles do not redraw). |
| `Sources/LuttyApp/GenerationPanel.swift` | Add `CloudServiceBadge()` next to the `AI Generation` header in `LuttyWorkspacePage` and inside `GenerationReviewSheet` (`GenerationSheets.swift`). |
| `Sources/LuttyCore/Shortcuts.swift` | Add `ShortcutAction.openModels` (`.navigation`, `.global`, `defaults: []`, `worksWhileTyping: true`). |
| `Sources/LuttyCore/TutorialGuide.swift` | Reserve `TutorialAction.Kind` / anchor hooks for `settingsModels` and `modelDownload` if needed by downstream feature plans. |
| `Sources/LuttyCLI/Contract.swift` & `Sources/LuttyCLI/LuttyCLI.swift` | Register and dispatch `models list`, `models fetch`, `models remove`, `models verify`, `analysis status`, `analysis clear` without requiring `--workspace`; add `models` to `AdditionalCommands.debugInfo`. |
| `Scripts/build-app.sh` & `release.sh` | Copy `Lutty_LuttyCore.bundle` resources into `Lutty.app/Contents/Resources/`; compile any bundled `.mlpackage` with `xcrun coremlcompiler compile` into `Contents/Resources/Models/`; enforce ≤ 25 MB bundled-model size budget; verify `codesign --verify --deep --strict`. |
| `README.md` & `CLI.md` | Add the `## Privacy & On-Device ML` section and document `models` and `analysis` CLI commands. |

---

### Detailed subsystem designs

#### 1. `ModelStore` and manifest format

**Manifest location and loading**:
- Canonical manifest lives at `Sources/LuttyCore/Resources/models-manifest.json`, compiled into `LuttyCore`'s SwiftPM resource bundle (`Bundle.module`) so `Lutty.app`, `lutty-cli`, and `LuttyCoreTests` all read the exact same pinned manifest without network fetches.
- In packaged app bundles (`Scripts/build-app.sh`), `Lutty_LuttyCore.bundle` is copied into `Lutty.app/Contents/Resources/`; `ModelManifest.loadDefault()` checks `Bundle.main` first, then `Bundle.module`.
- Manifests are **version-pinned to the Lutty release**. Lutty never fetches an unsigned remote manifest at startup.

**Manifest JSON schema (`models-manifest.json`)**:

```json
{
  "schemaVersion": 1,
  "allowedHosts": [
    "github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com"
  ],
  "models": [
    {
      "id": "sam2.1-small",
      "version": "2.1.0",
      "displayName": "Subject Masks (SAM 2.1 Small)",
      "shortName": "Subject Masks",
      "features": ["smart-masks"],
      "delivery": "download",
      "weightClass": "heavy",
      "estimatedWorkingSetMB": 420,
      "minMacOS": "14.0",
      "requiresAppleSilicon": false,
      "defaultComputeUnits": "all",
      "license": {
        "spdx": "Apache-2.0",
        "copyright": "Meta Platforms, Inc. (Core ML export by Apple)",
        "noticeFile": "Notices/sam2.1.txt",
        "upstreamURL": "https://github.com/facebookresearch/sam2"
      },
      "artifacts": [
        {
          "name": "ImageEncoder",
          "url": "https://github.com/michaelburgess-d/lutty/releases/download/models-v1/sam2.1-small-image-encoder-fp16.mlpackage.zip",
          "sha256": "<64-hex-chars>",
          "downloadBytes": 85458944,
          "installedBytes": 86100000,
          "format": "mlpackageZip"
        },
        {
          "name": "PromptEncoder",
          "url": "https://github.com/michaelburgess-d/lutty/releases/download/models-v1/sam2.1-small-prompt-encoder-fp16.mlpackage.zip",
          "sha256": "<64-hex-chars>",
          "downloadBytes": 2222981,
          "installedBytes": 2300000,
          "format": "mlpackageZip"
        },
        {
          "name": "MaskDecoder",
          "url": "https://github.com/michaelburgess-d/lutty/releases/download/models-v1/sam2.1-small-mask-decoder-fp16.mlpackage.zip",
          "sha256": "<64-hex-chars>",
          "downloadBytes": 10800332,
          "installedBytes": 11000000,
          "format": "mlpackageZip"
        }
      ]
    }
  ]
}
```

Supported `delivery` values:
- `"bundled"` — shipped inside `Lutty.app/Contents/Resources/Models/<id>/<version>/` (the existing RNNoise resource ships in `Lutty_CRNNoise.bundle` with the app and CLI). Policy: **only models `< ~20 MB` compiled**, with a **hard total bundled ML ceiling of `25 MB`** across the entire app bundle.
- `"download"` — downloaded on first use or via `Settings › Models` / `lutty-cli models fetch`.
- `"system"` — OS-provided Apple framework (`apple-vision`, `apple-sound`, `apple-videotoolbox`, `apple-speech`); shown in `Settings › Models` for transparency with macOS/hardware availability status, never downloaded by `ModelStore`.

Supported `artifact.format` values:
- `"mlpackageZip"` — zipped `.mlpackage`; verified by SHA-256, extracted to staging, compiled via `MLModel.compileModel(at:)` into `.mlmodelc`, then staging `.mlpackage` deleted.
- `"mlmodelcZip"` — pre-compiled `.mlmodelc` archive (e.g. WhisperKit); verified by SHA-256 and extracted directly to `compiled/`.
- `"rawFile"` — companion asset such as SentencePiece/Gemma tokenizer (`tokenizer.model` / `tokenizer.json`) or vocabulary JSON; verified by SHA-256 and placed directly in `assets/`.

**On-disk directory layout**:

```text
~/Library/Application Support/Lutty/Models/          (override: LUTTY_MODELS_DIR)
├── .lock                                             (POSIX flock for store-wide mutations)
├── .downloads/
│   ├── sam2.1-small-2.1.0-ImageEncoder.partial
│   └── sam2.1-small-2.1.0-ImageEncoder.resumeData
├── .staging/
│   └── sam2.1-small-2.1.0-<uuid>/
└── sam2.1-small/
    ├── .lock                                         (per-model POSIX flock)
    ├── active.json                                   ({"version":"2.1.0"})
    └── 2.1.0/
        ├── receipt.json                              (manifest version, archive SHA-256s,
        │                                              compiled tree SHA-256s, macOS build,
        │                                              installedAt, installedBytes)
        ├── compiled/
        │   ├── ImageEncoder.mlmodelc/
        │   ├── PromptEncoder.mlmodelc/
        │   └── MaskDecoder.mlmodelc/
        └── assets/                                   (optional tokenizers/configs)
```

**Download, verification, compilation, and atomic install pipeline**:
1. **Preflight**:
   - Check `ProcessInfo.processInfo.operatingSystemVersion` vs `minMacOS` and `requiresAppleSilicon` (`#if arch(arm64)`). Fail with `.unsupportedPlatform` if incompatible.
   - Check reachability (`NWPathMonitor` + `LUTTY_OFFLINE=1` env override). Fail with `.offline` immediately rather than timing out.
   - Query `volumeAvailableCapacityForImportantUsageKey` on the `Models` directory volume. Require `max(2.5 × totalDownloadBytes, totalDownloadBytes + totalInstalledBytes) + 256 MiB` free headroom (covers archive + extracted `.mlpackage` + compiled `.mlmodelc` simultaneously during staging). Fail early with `.insufficientDiskSpace(required:available:)`.
2. **Download (`ModelDownloadTransport`)**:
   - **GUI app**: uses `URLSessionConfiguration.background(withIdentifier: "com.michaelburgess-d.lutty.models")` with `sessionSendsLaunchEvents = false`, `isDiscretionary = false` for user-triggered downloads (`true` optional only if explicitly flagged background), `waitsForConnectivity = false` (so offline fails fast and clearly).
   - **CLI**: uses `URLSessionConfiguration.ephemeral` (no persistent cookies/caches) with HTTP `Range` resume against `.partial` files so `lutty-cli` does not depend on `nsurlsessiond` background wakeups.
   - **URL security**: Every initial URL and every HTTP redirect (`urlSession(_:task:willPerformHTTPRedirection:...)`) MUST use `https://` and match `manifest.allowedHosts`. Any downgrade to `http://` or redirect to an unlisted host cancels the task with `.untrustedHost`.
   - **Resume**: On user cancel or transient network failure, save `URLSessionDownloadTask.cancel(byProducingResumeData:)` to `.downloads/<id>-<version>-<artifact>.resumeData` (mode `0o600`). Next download attempt passes the resume data; on HTTP 416 or `ETag` mismatch, discard resume data and restart cleanly from byte 0.
3. **SHA-256 verification**:
   - Stream downloaded file in 1 MiB chunks through `CryptoKit.SHA256` off the main actor. Compare lowercase hex digest against `artifact.sha256` using constant-time comparison. On mismatch, delete the file and resume data immediately and throw `.checksumMismatch`.
4. **Safe extraction**:
   - Extract zip archives using `ditto` or Swift/libarchive into `.staging/<id>-<version>-<uuid>/` after inspecting entries to reject absolute paths, `..` traversal components, symlinks pointing outside the staging root, or special device files (`O_NOFOLLOW` hygiene matching `PreviewCache.swift`).
5. **Core ML compilation & caching**:
   - For each `.mlpackage` artifact, call `try await MLModel.compileModel(at: stagedPackageURL)`.
   - Move the returned temporary `.mlmodelc` directory into `.staging/.../compiled/<artifact.name>.mlmodelc` and delete the staging `.mlpackage` and zip archive immediately so peak disk footprint shrinks back down to the compiled size.
   - Compute a deterministic manifest hash of all regular files inside `compiled/` and `assets/` (sorted relative path + SHA-256) and write `receipt.json` including `macOSVersion`, `architecture`, `archiveDigests`, and `treeDigest`.
6. **Atomic install & versioning**:
   - Acquire per-model `flock` (`<Models>/<id>/.lock`).
   - Atomically `rename(2)` staging directory into `<Models>/<id>/<version>/` and atomically write `active.json` (`.tmp` + `rename`).
   - If an older version directory exists and `pruneOldModelVersions` is `true` (default), remove the older directory once no active `ModelLease` references it (deferred cleanup on `ModelRuntime` release if currently in use) and call `AnalysisCache.invalidate(modelID: id, exceptVersion: version)`.
   - If the app upgrades its manifest to version `N+1` while version `N` is already installed on disk, `ModelStore` reports status `.installedWithUpdateAvailable(installed: N, available: N+1)` and retains a trusted descriptor for each supported installed version, including its component digests. It continues serving version `N` so offline/existing users never break until they opt to update.
7. **Verification (`verify`)**:
   - Recomputes the `treeDigest` over `<id>/<version>/compiled/` and `assets/`, compares against `receipt.json`, and checks that `receipt.json`'s `archiveDigests` match the trusted, release-bundled descriptor for the installed version. Detects partial writes, manual tampering, or disk corruption.

---

#### 2. `ModelRuntime`: compute units and memory management

```swift
public enum ModelWeightClass: String, Codable, Sendable {
    case light   // < 50 MB working set (e.g. RNNoise, Depth P6, Real-ESRGAN general-x4v3)
    case medium  // 50–150 MB working set (e.g. Depth F16, TransNetV2)
    case heavy   // >= 150 MB working set (e.g. SAM 2.1, Whisper, SCNet, SigLIP 2, Real-ESRGAN x4plus)
}

public enum ModelComputePreference: String, CaseIterable, Codable, Sendable {
    case automatic           // use ModelDescriptor.defaultComputeUnits
    case cpuAndNeuralEngine  // MLComputeUnits.cpuAndNeuralEngine
    case cpuAndGPU           // MLComputeUnits.cpuAndGPU
    case cpuOnly             // MLComputeUnits.cpuOnly
}

public final class ModelLease: @unchecked Sendable {
    public let modelID: ModelID
    public let version: String
    public let models: [String: MLModel]       // keyed by artifact.name
    public let assetsDirectory: URL
    public let computeUnits: MLComputeUnits
    // deinit / explicit release() notifies ModelRuntime actor to decrement leaseCount
}
```

**Memory management rules**:
1. **Load on demand**: Zero Core ML models load at app launch. First call to `ModelRuntime.shared.acquire(id)` loads from compiled `.mlmodelc` via `MLModel.load(contentsOf:configuration:) async`.
2. **One heavy model resident at a time**:
   - Before loading a `.heavy` model, `ModelRuntime` evicts every currently loaded `.heavy` model with `leaseCount == 0` (LRU order).
   - If another `.heavy` model has `leaseCount > 0` (currently executing inference), `AnalysisScheduler` serializes heavy jobs so two heavy models are never simultaneously resident (keeping peak ML working set bounded below ~1.2 GB even on 8 GB Macs).
   - `.light` models and bundled engines and Apple Vision requests can run alongside one `.heavy` model.
3. **Host-RAM-aware budgets**:
   - Inspect `ProcessInfo.processInfo.physicalMemory`:
     - `≤ 8 GB`: max 1 `.heavy` OR 1 `.medium` model resident; idle unload after `30 s`; reject `whisper-large-v3-turbo` full FP16 (prefer `whisper-large-v3-turbo-q4` or `whisper-small-q`).
     - `16 GB`: max 1 `.heavy` + 1 `.medium` resident; idle unload `.heavy` after `120 s`, `.medium` after `300 s`.
     - `≥ 32 GB`: max 1 `.heavy` + 2 `.medium` resident (still 1 heavy by default to keep unified memory free for 10-bit/4K Metal textures); idle unload `.heavy` after `180 s`.
4. **System memory pressure**:
   - `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: ...)` registered when `ModelRuntime` initializes.
   - On `.warning`: immediately release all loaded `MLModel` instances with `leaseCount == 0` and log a `LuttyProfiler` event.
   - On `.critical`: release all unleased models AND notify `AnalysisScheduler` to pause `.background` and `.selection` jobs until pressure clears.
5. **Compute-unit fallback chain**:
   - Resolve requested `MLComputeUnits` from `LuttySettings.mlComputeUnits` (or `LUTTY_ML_COMPUTE_UNITS` env override) falling back to `ModelDescriptor.defaultComputeUnits`.
   - If `MLModel.load(contentsOf:configuration:)` throws for `.all` or `.cpuAndNeuralEngine` (e.g., an unsupported op or `MLE5Engine` error on a specific OS/GPU), automatically retry `.cpuAndGPU`, then `.cpuOnly`, caching the working fallback for the session and recording a diagnostic note in `LuttyProfiler` / `debug info`.

---

#### 3. `AnalysisCache`: keying, storage, eviction, invalidation, app + CLI sharing

**Storage location**:
- Default: `~/Library/Caches/Lutty/Analysis/` (parallel to `PreviewCache`'s `~/Library/Caches/Lutty/Previews/`).
- Override: `LUTTY_ANALYSIS_CACHE_DIR` environment variable (and initializer parameter `directory: URL` for isolated unit tests).
- Excluded from Time Machine backups automatically because it resides in `~/Library/Caches/`.

**Keying (`AnalysisCacheKey`)**:
Reuses the exact `PreviewCache.Key` source-identity convention:

```swift
public struct SourceFingerprint: Hashable, Codable, Sendable {
    public let path: String             // standardized resolved path
    public let volumeID: String         // FileAttributeKey.systemNumber
    public let inode: String            // FileAttributeKey.systemFileNumber
    public let byteSize: Int64          // FileAttributeKey.size
    public let modifiedAt: Double       // modificationDate.timeIntervalSinceReferenceDate

    public init(url: URL) throws        // matches PreviewCache.Key(source:...)
}

public struct AnalysisCacheKey: Hashable, Sendable {
    public let digest: String           // 64-char lowercase SHA-256 hex
    public let featureID: String        // e.g. "masks.foreground", "depth.map", "shots.transnet"
    public let modelID: String          // e.g. "sam2.1-small" or "apple-vision"
    public let modelVersion: String     // e.g. "2.1.0" or "macOS-15.2-rev1"
    public let schemaVersion: Int       // payload format version per feature

    public init(
        source: SourceFingerprint,
        featureID: String,
        modelID: String,
        modelVersion: String,
        parameters: some Encodable,     // encoded with JSONEncoder(.sortedKeys)
        schemaVersion: Int
    ) throws
}
```

**On-disk hybrid layout (SQLite WAL index + atomic blob files)**:

```text
~/Library/Caches/Lutty/Analysis/
├── index.sqlite          (SQLite3 WAL, SQLITE_OPEN_FULLMUTEX, busy_timeout 5000 ms)
├── index.sqlite-wal
├── index.sqlite-shm
└── blobs/
    └── <digest[0..<2]>/
        └── <digest>.luttyanalysis    (mode 0o600, written via .tmp-<uuid> + rename(2))
```

SQLite schema (`PRAGMA user_version = 1`):

```sql
CREATE TABLE IF NOT EXISTS entries (
    digest           TEXT PRIMARY KEY,
    feature_id       TEXT NOT NULL,
    model_id         TEXT NOT NULL,
    model_version    TEXT NOT NULL,
    schema_version   INTEGER NOT NULL,
    source_path      TEXT NOT NULL,
    source_inode     TEXT NOT NULL,
    source_mtime     REAL NOT NULL,
    byte_size        INTEGER NOT NULL,
    created_at       REAL NOT NULL,
    last_accessed_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_entries_lru     ON entries(last_accessed_at ASC);
CREATE INDEX IF NOT EXISTS idx_entries_model   ON entries(model_id, model_version);
CREATE INDEX IF NOT EXISTS idx_entries_feature ON entries(feature_id);
```

**Operations & multi-process sharing (App + CLI)**:
- Both `Lutty.app` and `lutty-cli` open `index.sqlite` with `PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;` and `sqlite3_busy_timeout(connection, 5000)`.
- **Read (`get(_ key:)`)**: look up `digest` in `entries`; verify blob exists and open with `O_RDONLY | O_NOFOLLOW | O_CLOEXEC` (same symlink protection as `PreviewCache.readRegularFile`); update `last_accessed_at` asynchronously (coalesced) and return `Data?`. If the SQLite row exists but the blob file is missing (e.g., OS cache purge), delete the stale row and return `nil`.
- **Publish and reclaim.** Give each published generation an immutable blob path. Serialize writers and eviction per key across processes. A reader acquires a shared lease and revalidates the indexed generation before opening any component. Queued exports keep the lease through completion. Eviction takes an exclusive lease, deletes the matching index generation transactionally, then unlinks only its owned generation. If the budget cannot admit a write while readers hold leases, leave the active payloads intact and report the space requirement.
- **Typed convenience helpers**: `get<T: Decodable>(_ type: T.Type, for key:)` and `put<T: Encodable>(_ value: T, for key:)` using binary property list or compressed JSON (`NSData.CompressionAlgorithm.lzfse`) for structured payloads (transcripts, shot lists, embeddings), plus raw `Data` for binary masks/depth float16 buffers.
- **Invalidation**:
  - Source edited externally → `SourceFingerprint` changes → automatic cache miss (no stale data ever returned).
  - Model upgraded (`2.1.0` → `2.2.0`) → `modelVersion` in key changes → automatic cache miss; `ModelStore` also calls `AnalysisCache.invalidate(modelID:exceptVersion:)` to reclaim space from the superseded version's cached outputs immediately.
  - Model removed → `Settings › Models` keeps cached analysis results until `Clear Analysis Cache` or LRU eviction (so already-computed transcripts/shots remain usable offline), unless the user runs `lutty-cli analysis clear --model <id>`.
  - Feature schema bumped → `schemaVersion` changes → automatic miss; `prune` sweeps orphaned blobs without a SQLite row.
- **Default limit**: `4 GiB` (`AnalysisCache.defaultByteLimit = 4 * 1024 * 1024 * 1024`), configurable in `Settings › Models`.

---

#### 4. `AnalysisJob`, `AnalysisScheduler`, and `BackgroundJobs` integration

**Core job abstraction (`Sources/LuttyCore/ML/AnalysisJob.swift`)**:

```swift
public enum AnalysisPriority: Int, Comparable, Sendable {
    case background = 0   // filmstrip prefetch, library-wide scan
    case selection  = 1   // multi-selected items / batch queue
    case interactive = 2  // currently visible asset / user clicked button now

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct AnalysisProgress: Equatable, Sendable {
    public let fraction: Double?   // nil = indeterminate
    public let stage: String       // e.g. "Decoding frames", "Detecting shots"
    public let detail: String?     // e.g. "Frame 120 / 300"
}

public enum AnalysisPauseReason: String, Equatable, Sendable {
    case lowPowerMode = "Low Power Mode"
    case thermalSerious = "Mac is warm"
    case thermalCritical = "Waiting for Mac to cool"
    case memoryPressure = "Low memory"
}

public struct AnalysisJobRequest: Sendable {
    public let id: UUID
    public let cacheKey: AnalysisCacheKey
    public let title: String                    // e.g. "Detect Shots · Clip_0142.MP4"
    public let featureID: String
    public let sourceURL: URL
    public let modelID: ModelID?
    public let weightClass: ModelWeightClass
    public var priority: AnalysisPriority
    public let showInJobsTrayAfter: Duration    // default .milliseconds(500) so instant <0.5s runs don't flash the tray
}
```

**Scheduler behaviour (`AnalysisScheduler` actor)**:
1. **Cache short-circuit**: Before enqueueing, checks `AnalysisCache.get(request.cacheKey)`. On hit, returns cached payload immediately (`< 5 ms`) without touching `ModelRuntime` or `BackgroundJobs`.
2. **Coalescing**: Maintains `inFlight: [String: RunningEntry]` keyed by `request.cacheKey.digest`. If a caller submits a job whose `digest` is already queued or running:
   - Escalates the existing job's priority to `max(existing.priority, request.priority)`.
   - Appends a new subscriber handle (`handleID = UUID()`) awaiting the same result.
   - Cancelling one subscriber removes only that subscriber; the underlying `Task` cancels only when `subscribers.isEmpty`.
3. **Priority & visible-asset boost**:
   - Queue pops highest `AnalysisPriority`, breaking ties by most-recently-boosted (LIFO for interactive/scrubbing, FIFO for batch).
   - `Workspace.chooseMedia(_:)` calls `AnalysisScheduler.shared.boost(sourceURL: url)`, promoting any queued jobs for the newly visible asset to `.interactive`.
4. **Concurrency caps**:
   - At most **1** `.heavy` job running at a time (matching `ModelRuntime`).
   - At most **2** `.light`/`.medium` jobs concurrently (or **1** on ≤ 8 GB RAM).
   - All work executes on a detached utility/user-initiated cooperative task—never on `@MainActor`.
5. **Power & thermal awareness (`SystemResourceMonitor`)**:
   - Subscribes to `Notification.Name.NSProcessInfoPowerStateDidChange` and `ProcessInfo.thermalStateDidChangeNotification`.
   - Policy table:

| Condition | `.background` & `.selection` jobs | `.interactive` jobs | Jobs tray state & detail |
|---|---|---|---|
| `.nominal` / `.fair`, normal power | Run | Run | `Running` |
| Low Power Mode enabled *(when pref enabled)* | **Pause** (checkpoint between frames/items) | Run | `Paused · Low Power Mode` (`[Run Now]`) |
| `thermalState == .serious` | **Pause** | Run (max 1 concurrent) | `Paused · Mac is warm` (`[Run Now]`) |
| `thermalState == .critical` | **Pause** | **Pause** after current frame | `Paused · Waiting for Mac to cool` (`[Run Now]`) |
| Memory pressure `.critical` | **Pause** | Run after unleased models unload | `Paused · Low memory` (`[Run Now]`) |

   - **Hysteresis**: Automatic resume waits `15 seconds` after thermal state drops back to `.fair`/`.nominal` (or immediately when Low Power Mode is turned off, or immediately if the user clicks **Run Now** to set a per-job override).
   - **Checkpointing**: Long video/audio jobs call `try await context.checkpoint()` between chunks/frames; if paused, `checkpoint()` suspends cleanly on an `AsyncContinuation` (releasing the GPU/ANE and optionally releasing `ModelLease` if paused > 10 s) until resumed or cancelled.
6. **Jobs tray integration (`ModelStoreController` → `BackgroundJobs`)**:
   - Sub-500 ms analysis runs never clutter the Jobs tray; if a job exceeds `showInJobsTrayAfter` (500 ms), `ModelStoreController` registers it via `jobs.start(...)` with kind `.analysis`.
   - Model downloads always register immediately with kind `.modelDownload`.
   - Progress updates coalesce in `ModelStoreController` at `≤ 10 Hz` (every 100 ms) so `BackgroundJobs.updateFraction(_:fraction:detail:)` never causes frame drops during video playback.
   - Cancelling from the Jobs tray invokes the scheduler/store cancellation callback; paused jobs show both `Resume` (`Run Now`) and `Cancel`.

---

#### 5. Licence, attribution, and `release.sh` / signing implications

- **Bundled notices**: Every model in `models-manifest.json` has a mandatory non-empty `license.noticeFile` pointing to a committed UTF-8 text file in `Sources/LuttyCore/Resources/Notices/`. A unit test (`ModelManifestTests`) fails CI if any manifest entry lacks a notice file or valid SPDX identifier.
- **No non-commercial models in default manifest**: `ModelManifestTests` asserts an explicit allowlist of commercial-permissive SPDX identifiers (`MIT`, `Apache-2.0`, `BSD-2-Clause`, `BSD-3-Clause`, `ISC`, `CC0-1.0`, `Apple-SDK`). Adding a `CC-BY-NC-*` or `apple-amlr` model fails tests immediately.
- **Build & release pipeline (`Scripts/build-app.sh` and `release.sh`)**:
  1. **Resource bundling**: Copy `Lutty_LuttyCore.bundle` from `$binaries` into `$bundle/Contents/Resources/` so `models-manifest.json` and `Notices/` are always sealed inside `Lutty.app`.
  2. **Ahead-of-time compilation of bundled Core ML models**: Any model marked `delivery: "bundled"` with a `.mlpackage` source in `Resources/BundledModels/` is pre-compiled during `build-app.sh` via `xcrun coremlcompiler compile <model>.mlpackage "$bundle/Contents/Resources/Models/<id>/<version>/"`. This guarantees zero first-launch compilation lag and keeps `Lutty.app` strictly read-only at runtime.
  3. **Hard size guard**: `build-app.sh` measures `du -sk "$bundle/Contents/Resources/Models"` and exits non-zero if bundled ML assets exceed `25600 KB` (25 MB), preventing accidental bloat of `Lutty.app.zip`.
  4. **Universal binary check**: `release.sh` already verifies `lipo -verify_arch arm64` and `x86_64` on `Contents/MacOS/Lutty` (which links `CRNNoise`). `.mlmodelc` files are architecture-neutral protobuf/espresso/weight files; no per-arch duplication is needed.
  5. **Code signing & notarisation**:
     - Current ad-hoc signing (`codesign --force --sign - "$bundle"` in `build-app.sh` and `install.sh`) and `codesign --verify --deep --strict` seal every file under `Contents/Resources/` into `Contents/_CodeSignature/CodeResources`.
     - Because `.mlmodelc` contains no Mach-O binaries, future Developer ID signing (`codesign --options runtime --timestamp --sign "Developer ID Application: ..."`) and `xcrun notarytool submit` accept bundled `.mlmodelc` directories directly as signed resources—provided file permissions are normalized (`0644` files / `0755` dirs), no stray symlinks or `.DS_Store` files are copied, and **nothing ever writes into `Lutty.app/Contents/Resources/` at runtime**.
     - Downloaded models and compiled caches live exclusively in `~/Library/Application Support/Lutty/Models/` and `~/Library/Caches/Lutty/Analysis/`, leaving the app bundle signature intact across all downloads, upgrades, and removals.

---

## CLI contract

All foundation commands run **without `--workspace`** (matching `shortcuts list`, `export formats`, and `generate models`), emit the standard `{"version":1,"ok":true,"result":...}` envelope, and follow `CLI.md` exit codes (`0` ok, `1` operational error, `2` usage `E_USAGE`, `3` planned).

### Commands registered in `Sources/LuttyCLI/Contract.swift`

```text
models list [--status installed|available|bundled|system|all] [--feature FEATURE]
models fetch [ID...] [--all] [--force] [--compute-units auto|ane|gpu|cpu]
models remove [ID...] [--unused]
models verify [ID...]
analysis status [--feature FEATURE]
analysis clear [--feature FEATURE] [--model ID] [--older-than DAYS]
```

### Environment overrides (for CI, scripting, and offline testing)

| Variable | Effect |
|---|---|
| `LUTTY_MODELS_DIR` | Overrides `~/Library/Application Support/Lutty/Models` |
| `LUTTY_ANALYSIS_CACHE_DIR` | Overrides `~/Library/Caches/Lutty/Analysis` |
| `LUTTY_ML_COMPUTE_UNITS` | Overrides compute units (`auto`, `ane`, `gpu`, `cpu`) |
| `LUTTY_OFFLINE=1` | Forces offline mode (blocks all model network fetches immediately) |

### JSON response schemas

#### `lutty-cli models list`

```json
{
  "version": 1,
  "ok": true,
  "result": {
    "modelsDirectory": "/Users/michael/Library/Application Support/Lutty/Models",
    "totalInstalledBytes": 145231872,
    "computeUnits": "automatic",
    "models": [
      {
        "id": "sam2.1-small",
        "version": "2.1.0",
        "installedVersion": "2.1.0",
        "displayName": "Subject Masks (SAM 2.1 Small)",
        "features": ["smart-masks"],
        "delivery": "download",
        "status": "installed",
        "supported": true,
        "unsupportedReason": null,
        "weightClass": "heavy",
        "downloadBytes": 98482257,
        "installedBytes": 99400000,
        "minMacOS": "14.0",
        "requiresAppleSilicon": false,
        "license": {
          "spdx": "Apache-2.0",
          "copyright": "Meta Platforms, Inc. (Core ML export by Apple)",
          "upstreamURL": "https://github.com/facebookresearch/sam2"
        }
      }
    ]
  }
}
```

Valid `status` values: `"installed"`, `"updateAvailable"`, `"notDownloaded"`, `"bundled"`, `"system"`, `"unsupported"`.

#### `lutty-cli models fetch sam2.1-small` (or `--all`)

Requires either one or more `ID` arguments or `--all` (otherwise exit `2` `E_USAGE`). Downloads, verifies SHA-256, compiles `.mlpackage` → `.mlmodelc`, and installs atomically. Progress lines are never mixed into stdout JSON (optional human progress may write to stderr only when stderr is a TTY).

```json
{
  "version": 1,
  "ok": true,
  "result": {
    "fetched": [
      {
        "id": "sam2.1-small",
        "version": "2.1.0",
        "action": "installed",
        "downloadedBytes": 98482257,
        "installedBytes": 99400000,
        "compileMilliseconds": 1420,
        "path": "/Users/michael/Library/Application Support/Lutty/Models/sam2.1-small/2.1.0"
      }
    ],
    "skipped": [],
    "failures": []
  }
}
```

`action` is `"installed"`, `"upgraded"`, or `"alreadyInstalled"` (unless `--force` re-downloads and recompiles).

#### `lutty-cli models remove sam2.1-small` (or `--unused`)

`--unused` removes only superseded old versions left behind after upgrades. Attempting to remove a `"bundled"` or `"system"` model returns exit `1` with `E_MODEL_NOT_REMOVABLE`.

```json
{
  "version": 1,
  "ok": true,
  "result": {
    "removed": [
      { "id": "sam2.1-small", "version": "2.1.0", "freedBytes": 99400000 }
    ],
    "freedBytes": 99400000
  }
}
```

#### `lutty-cli models verify [ID...]`

Omitted IDs verify all installed models. Exits `0` if all pass (`"valid": true`), or `1` (`E_MODEL_CHECKSUM`) if any installed model fails integrity verification.

```json
{
  "version": 1,
  "ok": true,
  "result": {
    "valid": true,
    "checked": [
      {
        "id": "sam2.1-small",
        "version": "2.1.0",
        "valid": true,
        "reason": null
      }
    ]
  }
}
```

#### `lutty-cli analysis status [--feature FEATURE]`

```json
{
  "version": 1,
  "ok": true,
  "result": {
    "directory": "/Users/michael/Library/Caches/Lutty/Analysis",
    "entries": 48,
    "bytes": 327155712,
    "limitBytes": 4294967296,
    "byFeature": [
      { "feature": "masks.foreground", "entries": 22, "bytes": 198400000 },
      { "feature": "depth.map", "entries": 14, "bytes": 115200000 },
      { "feature": "shots.transnet", "entries": 12, "bytes": 13555712 }
    ],
    "byModel": [
      { "modelID": "sam2.1-small", "version": "2.1.0", "entries": 22, "bytes": 198400000 }
    ]
  }
}
```

#### `lutty-cli analysis clear [--feature FEATURE] [--model ID] [--older-than DAYS]`

```json
{
  "version": 1,
  "ok": true,
  "result": {
    "removedEntries": 12,
    "freedBytes": 13555712,
    "remainingEntries": 36,
    "remainingBytes": 313600000
  }
}
```

### Error codes

| Code | Exit | Meaning |
|---|---|---|
| `E_MODEL_MISSING` | 1 | A required, supported model or system asset is unavailable locally. Include the exact fetch command or Apple asset action. |
| `E_MODEL_NOT_FOUND` | 1 | Unknown model ID in `fetch`, `remove`, or `verify`. |
| `E_MODEL_NOT_REMOVABLE` | 1 | Tried to remove a bundled or OS-framework model. |
| `E_MODEL_CHECKSUM` | 1 | SHA-256 verification failed during download or `verify`. |
| `E_MODEL_OFFLINE` | 1 | Network unavailable or `LUTTY_OFFLINE=1` during `fetch`. |
| `E_MODEL_UNSUPPORTED` | 1 | Model requires a newer macOS version or Apple silicon. |
| `E_MODEL_UNTRUSTED_HOST` | 1 | Download or redirect pointed outside manifest `allowedHosts` or non-HTTPS. |
| `E_DISK_SPACE` | 1 | Insufficient free space on the destination volume. |
| `E_ANALYSIS_CACHE` | 1 | Cache corruption or I/O failure. |

---

## Verification

### Unit tests (`Tests/LuttyCoreTests/`)

1. **`ModelManifestTests.swift`**:
   - Loads bundled `models-manifest.json` via `Bundle.module`; asserts unique IDs, valid semver versions, non-empty HTTPS URLs on `allowedHosts`, 64-char hex SHA-256 digests, valid SPDX allowlist (rejects `CC-BY-NC-*` / `apple-amlr`), and that every `noticeFile` exists and is non-empty UTF-8 text.
2. **`ModelStoreTests.swift`** (using isolated temp directory + custom `MockModelDownloadTransport` serving tiny valid Core ML `.mlmodel`/`.mlpackage` fixture zips < 50 KB):
   - Happy path: download → SHA-256 verify → `MLModel.compileModel` → atomic install → `receipt.json` → `verify` passes → `remove` frees all files.
   - Corrupted archive: single-bit flip fails with `E_MODEL_CHECKSUM`, leaves zero artifacts in `<Models>/<id>/`, and deletes partial/resume files.
   - Resumable download: simulated network drop at 50% saves `.resumeData`; second call resumes from offset and completes with valid SHA-256.
   - Zip-slip & symlink attack: archive containing `../escape.txt` or a symlink outside staging fails safely without writing outside staging.
   - Host allowlist & HTTPS enforcement: redirect to `http://` or unlisted host fails with `E_MODEL_UNTRUSTED_HOST`.
   - Disk-space check: injected low-space volume stub fails before initiating download with exact required vs available bytes.
   - Offline check: offline reachability stub fails immediately (`< 50 ms`) with `E_MODEL_OFFLINE`; already-installed models still load and run offline.
   - Upgrade & rollback safety: installing `v2.0` while `v1.0` exists keeps `v1.0` intact if `v2.0` fails mid-download; on success, switches `active.json` atomically and prunes `v1.0` when `pruneOldModelVersions == true`.
   - Concurrent app + CLI lock test: two simultaneous `fetch` tasks for the same model serialize cleanly via `flock` without corrupting `active.json`.
3. **`ModelRuntimeTests.swift`**:
   - Load-on-demand verified (0 loaded models at init).
   - One-heavy-model policy: acquiring heavy model B unloads idle heavy model A; active lease on A prevents eviction until released.
   - Memory-pressure simulation triggers immediate unload of unleased models.
   - Compute-unit fallback chain resolves `.cpuAndNeuralEngine` → `.cpuAndGPU` → `.cpuOnly` on simulated load failure.
4. **`AnalysisCacheTests.swift`** (using bundled `Samples/Extra/Sony-RX100V-Flower.ARW` and `Samples/Extra/Lavender-Rec709.mp4` copied into temp dir):
   - Round-trip `put` / `get` for binary and `Codable` payloads; warm hit median `< 5 ms` over 50 iterations.
   - Touching or modifying source file changes `SourceFingerprint` → cache miss.
   - Bumping `modelVersion` or changing parameters → cache miss.
   - `invalidate(modelID:exceptVersion:)` removes only superseded version rows and unlinks their blob files.
   - LRU eviction: writing payloads past `byteLimit` evicts oldest accessed entries while preserving pinned keys and staying `≤ byteLimit`. In a second process, prune between two reads of a leased three-part payload. Both reads must succeed. Pause reclamation after the index delete, republish the key and verify the replacement is still readable. Verify and open v1 offline after installing the v2 manifest, then change a v1 component and require a verification error.
   - Multi-connection WAL concurrency: two separate `AnalysisCache` instances (simulating `Lutty.app` + `lutty-cli`) read/write concurrently without `SQLITE_BUSY` failures.
5. **`AnalysisSchedulerTests.swift`**:
   - Priority ordering: `.interactive` job submitted after 5 queued `.background` jobs runs next; `boost(sourceURL:)` promotes a queued job ahead of others.
   - Coalescing: 3 concurrent callers requesting the same `AnalysisCacheKey` trigger exactly 1 execution; cancelling 1 caller does not cancel the run; cancelling all 3 cancels the underlying task cleanly.
   - Thermal & battery awareness: toggling Low Power Mode or `.serious` thermal state pauses queued/checkpointed `.background` jobs with exact `AnalysisPauseReason`, keeps `.interactive` single-asset jobs running, and auto-resumes after hysteresis (configurable to 50 ms in tests). `.critical` pauses all jobs.

### CLI acceptance & UI verification

- **CLI suite (`Scripts/test_cli.py`)**: Add an `ml-foundation` test group using temp `LUTTY_MODELS_DIR` and `LUTTY_ANALYSIS_CACHE_DIR` plus a local fixture server/transport:
  - `lutty-cli models list` returns valid JSON schema with bundled `rnnoise` and Apple frameworks.
  - `lutty-cli models fetch sam2.1-small` for an uninstalled catalog entry with `LUTTY_OFFLINE=1` returns exit `1` and `E_MODEL_OFFLINE`.
  - `lutty-cli models fetch nonexistent` returns exit `1` and `E_MODEL_NOT_FOUND`.
  - `lutty-cli models remove rnnoise` returns exit `1` and `E_MODEL_NOT_REMOVABLE`.
  - `lutty-cli analysis status` and `lutty-cli analysis clear` return zeroed/accurate counts and reflect entries written by another process.
- **UI & visual checks**:
  - `lutty-cli ui screenshot "$scratch/settings-models.png" --app dist/Lutty.app --page settings` (extended with `--settings-section models` or `ui action`) to inspect `Settings › Models` layout, dark surfaces, contrast, and 378 pt inspector alignment.
  - `lutty-cli ui screenshot "$scratch/generation-cloud.png" --app dist/Lutty.app --page generation` to verify `Cloud · OpenRouter` badge legibility.
  - `lutty-cli view layout --width 1120 --height 740` verifies filmstrip tile dimensions accommodate the 18 pt `AnalysisStatusChip` overlay without clipping titles.
- **Release script check**: Run `Scripts/fetch-models.sh` and `Scripts/build-app.sh` and verify `Lutty_CRNNoise.bundle`, `Lutty_Models.bundle` (beside `lutty-cli`), and `Lutty.app/Contents/Resources/Models/` (`sam2.1-small` 93.89 MB, `depth-anything-v2-small` 49.82 MB) are present, every bundled model passes the per-model `≤ 100 MB` (`100_000_000` bytes) guard and SHA-256 receipt check, and `codesign --verify --deep --strict dist/Lutty.app` succeeds.

---

## Stages

Each stage is PR-sized, independently testable, and shippable without waiting on downstream ML features:

1. **Stage 1 — Manifest, licences, model inventory and CLI**:
   Start with a compiled model manifest, bundled RNNoise verification and the native engines already in use. Share the RNNoise resource lookup and shipped notice with the denoiser. Expose `models list` and `models verify` with manifest and integrity tests. Add the download transport, `ModelStore`, `models fetch` and `models remove` alongside the first qualified downloadable artifact. Put its notice and published archive pins into the catalogue.
2. **Stage 2 — Core ML compilation cache & `ModelRuntime`**:
   Add `ModelRuntime.swift` (on-demand loading, `ModelLease`, one-heavy-model LRU eviction, compute-unit selection/fallback, memory pressure source) and `ModelRuntimeTests`.
3. **Stage 3 — `AnalysisCache` and CLI `analysis` commands**:
   Small inline SQLite payloads keyed by `SourceFingerprint` now serve capture metadata. The app provides **Empty Analysis Cache** and the CLI provides `analysis status|clear`. Catalog reads validate source revisions and commit complete records in batches. Focused tests cover cancellation, clearing, and concurrent access. Add atomic blob publication, leases and model-version invalidation when a consumer needs large or multi-part payloads.
4. **Stage 4 — `AnalysisScheduler`, Thermal/Battery Monitor, and Jobs Tray integration**:
   Add `AnalysisJob.swift` (`AnalysisScheduler`, `SystemResourceMonitor`, coalescing, priority boost), extend `BackgroundJobs.swift` / `BackgroundJobsTray.swift` with `.modelDownload`, `.analysis`, and paused-job Resume UI, add `ModelPreflight.swift`, and `AnalysisSchedulerTests`.
5. **Stage 5 — Shared SwiftUI UX Building Blocks, `Settings › Models`, and `AcknowledgementsView`**:
   Add `ModelStoreController.swift`, `ModelDownloadViews.swift` (`ModelActionButton`, `InlineModelDownloadPrompt`, `OnDeviceBadge`, `CloudServiceBadge`, `AnalysisStatusChip`, `AnalysisInspectorStatusRow`), `ModelsSettingsView.swift`, `AcknowledgementsView`, `SettingsSection.models` in `LuttySettingsPanel.swift`, `Filmstrip.swift` tile overlay, `GenerationPanel.swift` cloud badge, `LuttySettings.swift` preferences, and `ExportAppDelegate.swift` shutdown hook.
6. **Stage 6 — Build/Release Packaging, ≤ 100 MB Bundling Guard, Acceptance Tests, and Docs**:
   Add `Scripts/fetch-models.sh`, update `Scripts/build-app.sh` (bundle `≤ 100 MB` models via AOT `coremlcompiler` + per-model `100_000_000` byte guard + notices, with `LUTTY_BUNDLE_MODELS=1` default for releases), wire `ModelStore` bundled-model precedence + redundant download GC, verify release signing/verification, add CLI acceptance tests in `Scripts/test_cli.py`, and update `README.md` (Privacy & On-Device ML) and `CLI.md`.

---

## Risks and open questions

1. **Hosting & CDN durability for pinned model archives**:
   Publish versioned model archives as Lutty GitHub Release assets with pinned SHA-256 digests. The upstream sources in the inventory establish provenance. Runtime downloads use the release assets.
2. **Checkpoint release decisions.** Plans 21, 30 and 50 describe the source rights and approval gates for SCNet Base, TransNetV2 and the DataComp-XL OpenCLIP checkpoint. Keep them out of Download All until their gates pass. Demucs checkpoints are excluded by the author’s scientific-use terms. [Demucs maintainer](https://github.com/facebookresearch/demucs/issues/327) · [MUSDB18-HQ terms](https://zenodo.org/records/3338373)
3. **Build flags and runtime qualification.** Verify each SDK probe and platform fallback. The current local environment exposes CLT Swift 6.4 with SDK 27. Project documentation pins neither a full Xcode version nor a specific SDK. Build and hardware qualification on the older SDKs remains an implementation gate.
4. **Manifest bytes and notices.** Generate exact archive sizes, version and hashes from the pinned artifacts. The catalogue and index estimate download planning totals. Keep Apple-managed assets separate.
5. **Core ML `MLE5Engine` edge cases on macOS 14**:
   Certain converted transformer models have exhibited memory leaks or numerical drift on early macOS 14 `MLE5Engine` builds when running on ANE. **Mitigation**: `ModelRuntime` supports per-model `defaultComputeUnits` overrides in `models-manifest.json`, automatic `.all` → `.cpuAndGPU` → `.cpuOnly` fallback on load failure, and a user-facing `Compute Units` override in `Settings › Models`.
