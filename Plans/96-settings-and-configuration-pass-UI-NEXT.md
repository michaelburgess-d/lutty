# Settings and Configuration

> **Status:** Stages 1–2 done (Stage 1 audit, typed `SettingsRegistry`, overrides-only v2 `SettingsStore`, non-destructive migration, CLI `settings` commands). Extended with the UX overhaul from the v0.10.0 (228) review, approved 6 Dec 2026 — see [UX overhaul (v0.10.0 review, 6 Dec 2026)](#ux-overhaul-v0100-review-6-dec-2026) below, which drives Stages 3–5.

Find the behaviour that is fixed in code but that people would reasonably want to change, and bring it to the Settings screen in an organised way. Build one registry of settings that drives the Settings screen, the CLI, the command palette and the documentation, so a setting is defined once.

It is the second closing pass, after [95 CLI parity](95-cli-parity-pass.md) and building on [65 UX foundations](65-ux-foundations-UI-NEXT.md) ([97 UI polish](97-ui-polish-pass-LATER.md) is deferred, with its principles, glossary and component guide absorbed into plan 65).

## Why

Settings today has three sections: Keyboard, Tools and Appearance. Stored preferences are few: tooltip timing, appearance (Near Black or Graphite), the Art toggle, style preview delay, shortcut overrides and the FFmpeg tool paths. Everything else is a constant in code or a per-feature default.

The plans added on 4 December introduce many values described as "a starting value to tune": moment ranges, grouping distances, audio targets, recording formats, stream sizes. Without a pass like this they stay buried, or each feature grows its own corner of preferences in its own style.

## Principles

A setting has a cost: one more thing to read, test and support. So each candidate must pass a test before it is exposed.

| Question | If no |
|---|---|
| Would two reasonable users want different values? | Keep it a constant. |
| Is the effect visible and explainable in one sentence? | Keep it a constant. |
| Is every allowed value safe? | Narrow the range, or keep it a constant. |
| Does it belong to the app, not to one photo or project? | It is an edit or a project option, not a setting. |
| Is it better placed beside the feature it affects? | Put it inline, and list it in Settings only as a link. |

Three more rules:

- **Good defaults first.** A setting is not a substitute for choosing the right default.
- **Nothing that changes saved edits.** A setting may change what a new action does. It must never change how an existing edit renders, or preview and export stop agreeing with the past. Values that affect rendering are copied into the edit when used, as plan 92 does for Personal Auto. *(Surfaced directly on each qualifying row in [UX-255](#ux-255--settings-that-seed-new-edits-say-so) below.)*
- **Anything that sends data off the Mac is off by default and listed in one place.**

## The registry

One typed list in `LuttyCore`, each entry with:

- a stable key, such as `media.placeNames.enabled`;
- a type, a default, and a range or set of choices;
- a title and a one-sentence description;
- its section and order;
- whether it needs a restart, a download or the network.

The registry drives:

- **The Settings screen.** Rows are generated from entries, so every setting has the same layout, reset control and help text.
- **The CLI.** `settings list/get/set/reset`, with validation from the same ranges.
- **The command palette** ([plan 93](93-command-palette-UI-NEXT.md)). Every setting is a searchable entry.
- **Export and import.** One JSON file of overrides, like shortcut profiles.
- **Documentation.** A generated reference table.

Only overrides are stored, so a later release can change a default for everyone who has not touched it. Existing preferences are migrated once.

## Settings screen structure

Proposed sections, replacing the current three *(extended by [UX-118](#ux-118--settings-opens-on-a-calm-common-section), [UX-119](#ux-119--search-across-settings), [UX-120](#ux-120--readable-settings-section-names-and-one-ai-home) and [UX-124](#ux-124--one-privacy-page) below: Settings lands on Interface › Appearance, keeps full names rather than abbreviations, places Shortcuts last, and ships search before or alongside any growth beyond five sections)*:

| Section | Holds |
|---|---|
| General | Start page, what opens on launch, recent folders, confirmation prompts |
| Media | Sorting and grouping defaults, version stacks, junk thresholds, analyse on open, place names |
| Editing | Auto default, Enhance steps, My Auto, moments, history grouping, ripple default |
| Audio | Loudness target, match defaults, denoise default, primary-track rule |
| Export | Default preset, destination folders and naming, export sets, after-export actions |
| Record | Devices, formats, sessions folder, countdown, cue keys, stream size and rate |
| Unify | Default style, canvas, frame rate, excerpt and part defaults |
| Models | On-device models and analysis cache (plan 00 owns the content) |
| Privacy | Everything that can use the network or a system permission, in one list |
| Keyboard | As today *(superseded by [UX-123](#ux-123--a-shortcut-editor-that-teaches-and-shows-scope) below: reference-first layout, scope labels, inline conflicts, find-by-key and printable cheat sheet)* |
| Tools | FFmpeg paths, caches, profiling, diagnostics |
| Appearance | Theme, Art, tooltips, preview delays |
| Advanced | Tuning values most people should leave alone, behind one disclosure |

A search field filters across sections. Each section has **Restore Defaults** *(unified into the single header ↺ reset idiom with confirmation in [UX-125](#ux-125--settings-reset-export-and-recovery-in-one-idiom))*; each row has an inline reset, as sliders already do.

## Candidates

A seed list. Stage 1 produces the real one by auditing the code.

### Already in code as constants

| Value | Where | Today |
|---|---|---|
| Loudness target | `AudioLoudnessMeter.defaultTargetLUFS` | −16 LUFS. `OPEN_ISSUES.md` also asks for per-preset targets. |
| Export folder names | Export and Batch | `export/` and `export-batch/` beside the source |
| Prepared-video cache budget | MKV preparation | 10 GiB |
| Auto analysis proxy size | Auto | 256 px long edge |
| Start page | Library snapshot | Last page used |
| Ripple delete | Timeline | On |
| Playback speed stops | Transport | 0.1× to 3× |
| Unify pacing floors and audio-trim padding | `UnifyPlanner` | Fixed constants (Unify thread) |

Most of the last four will fail the test above and stay constants. They are listed so the decision is made on purpose.

### From the plans added on 4 December

| Plan | Values |
|---|---|
| 53 | Place names on or off; event gap (3 h) and distance (25 km); place cluster radius (2 km); too-short threshold (1 s); stack versions |
| 54 | Default moment range (2 s before, 3 s after), length limits (2–12 s), suggestions per minute, short-clip limit (15 s), signals to use |
| 22 | Speech target, ambience offset (9 dB), maximum boost (12 dB), join length (0.15 s) |
| 90 | Which Enhance steps run for stills and for video; Enhance on open |
| 92 | My Auto offsets and strength |
| 93 | Palette: include media, result count |
| 13 | Default brush size and feather |
| 82 | Camera, microphone and screen formats; sessions folder; countdown; separate voice file; cue keys |
| 83 | Stream size and rate; pointer guard; safe-area guide |
| 70, 71 | Excerpts per clip, part length, break rule (Unify thread) |
| 00 | Compute preference, cache limit, pause on Low Power Mode |

### Privacy section

One list of everything that leaves the Mac or needs a system permission, each with its current state and a switch:

- place-name lookup (plan 53);
- AI Generation through OpenRouter;
- model downloads (plan 00);
- camera, microphone and screen recording (plan 82);
- Photos access.

## Constants audit

Stage 1 audit, read-only, on `main` at e346d0d plus the `WorkspaceOperation` split. It covers `Sources/LuttyCore` (excluding `Unify/`), `Sources/LuttyApp` and `Sources/LuttyCLI`. Line numbers are as of that commit. Nothing here is decided: recommendations are proposals, and the questions at the end need the owner.

### Existing settings inventory

#### `LuttySettings` fields (JSON in `UserDefaults` key `LuttyPreferences.v1`)

| Key / field | Type | Default | Defined | Where read | In Settings UI? |
|---|---|---|---|---|---|
| `tooltips.visibility` | `timed` / `whileHovered` / `off` | `.timed` | `LuttyApp/LuttySettings.swift:20` | `OptionTooltip.swift:108,139` | Yes — UI › Tooltips |
| `tooltips.delay` | `Double` s | `0.3` | `LuttyApp/LuttySettings.swift:21` | `OptionTooltip.swift:132` | Yes — UI › Tooltips |
| `tooltips.duration` | `Double` s | `1.0` | `LuttyApp/LuttySettings.swift:22` | `OptionTooltip.swift:140` | Yes — UI › Tooltips |
| `appearance` | `nearBlack` / `graphite` | `.nearBlack` | `LuttyApp/LuttySettings.swift:26-31` | `LuttySettings.swift:242` (`LuttyTheme`) | Yes — UI › Appearance |
| `shortcuts` | `ShortcutProfile` | default profile | `LuttyApp/LuttySettings.swift:41` | `ShortcutRouter.swift:26`, `CommandPalette.swift:456`, others | Yes — Shortcuts |
| `showArt` | `Bool` | `true` | `LuttyApp/LuttySettings.swift:42` | `TabArtwork.swift:24` | Yes — UI › Appearance |
| `stylePreviewDelay` | `Double` s, `0...2` | `0.5` | `LuttyApp/LuttySettings.swift:36` | `Workspace.swift:612` | Yes — Editing › Styles |
| `tooltipTimingVersion` | `Int?` | `nil` | `LuttyApp/LuttySettings.swift:44` | itself | No (migration flag) |
| `ffmpegPath` / `ffprobePath` | `String?` | `nil` (auto) | `LuttyApp/LuttySettings.swift:45-46` | `LuttyCore/Matroska.swift:38-39` | Yes — Editing › Media Tools |
| `collapsedSections` / `expandedSections` | `Set<String>` | `[]` | `LuttyApp/LuttySettings.swift:48-49` | `LuttyDisclosure.swift:41`, `MediaPanel.swift:121` | No (UI state; View › Reset UI) |
| `sectionStateVersion` | `Int?` | `nil` | `LuttyApp/LuttySettings.swift:55` | itself | No (migration flag) |
| `developerMode` | `Bool` | `false` | `LuttyApp/LuttySettings.swift:50` | `DeveloperLabels.swift:31` | Yes — UI › Developer |
| `lookUpPlaceNames` | `Bool` | `false` | `LuttyApp/LuttySettings.swift:57` | `Workspace.swift:1089`, `MediaPanel.swift:104` | Yes — Editing › Place Names |
| `layout` (`selector`, `gridFraction`, `lanes`, `inspector`, `arrangement`, `multiPerPage`, `overlays`) | `LayoutPreferences` | `.strip`, `0.45`, `true`, `true`, `.single`, `4`, info overlay hidden | `LuttyApp/LuttySettings.swift:53`; `LuttyCore/LayoutPreferences.swift:112-146` | `Workspace.swift:56,1082` | Yes — UI › Layout, View menu |

#### Standalone `@AppStorage` / `UserDefaults` keys

| Key | Type | Default | Defined | In Settings UI? |
|---|---|---|---|---|
| `LuttyEnhanceStepsStill` / `LuttyEnhanceStepsVideo` | CSV of `EnhanceStep` | `[.colour]` / `[.colour, .audio]` | `LuttyApp/WorkspaceEnhance.swift:62`, `LuttyCore/Enhance.swift:10` | Yes — Editing › Enhance |
| `LuttyEnhanceFramingOptIn` | `Bool` | `false` | `WorkspaceEnhance.swift:63` | No (migration flag) |
| `LuttyGenerationModelShelves.v1` | JSON | Automatic | `GenerationModelShelf.swift:49` | Yes — AI |
| `LuttyOpenRouterCredentialSource` | `disconnected` / `keychain` / `gopass` | `disconnected` | `GenerationWorkspace.swift:50` | No — AI Generation › API Key sheet |
| `LuttyGenerationMode` | `video` / `image` | `image` | `GenerationWorkspace.swift:42` | No — composer |
| `LuttyStyleAutoMethod` | `StyleAutoMethod` | `.balanced` | `WorkspaceStyles.swift:205` | No — Styles › Auto menu |
| `LuttyCropGuide` | `CropGuideOverlay` | `.thirds` | `Workspace.swift:949` | No — Picture › Crop & Framing |
| `rippleDelete` | `Bool` | `true` | `WorkspacePlayback.swift:158` | No — Timeline toolbar |
| `LuttyViewerSurface` | `auto` / `sdr` / `10bit` / `8bit` | `auto` | `LuttyCore/ViewerPresentation.swift:62` | No (hidden `defaults write`) |
| `LuttyViewingTransform` | `standard` / `bt1886` | `standard` | `ViewerPresentation.swift:129` | No — View › SDR Viewing |
| `LuttyStyleLayerSettingsExpanded` | `Bool` | `false` | `StyleContextMenus.swift:18` | No (disclosure state) |
| `LuttyCommandPaletteUsage` | JSON, cap 200 | empty | `CommandPalette.swift:250` | No (ranking data) |
| `lutty.workflow.v1` | JSON (`marks`, `recipes`, `lastExport`) | empty | `WorkflowStore.swift:28` | No |
| `LuttyPreviewGallery` and 12 `Lutty…Show…` keys | legacy | — | `LuttySettings.swift:92-99,119` | No (one-time migrations) |

Other preference stores: My Auto offsets in `~/Library/Application Support/Lutty/Auto Bias/offsets.json` (`AutoBiasStore.swift:121`); the AI Generation budget in `Generation/jobs.sqlite`; per-folder `input`, `auto`, `enhance`, recent folders, place names and `page` in `library.sqlite` (`LibraryStore.swift:5-73`).

### Fixed values worth exposing

| Value | Current | Where | Who and why | Recommendation | Proposed key |
|---|---|---|---|---|---|
| Preview disk cache | 2 GiB | `PreviewCache.swift:9` | small SSDs, big libraries | Setting | `cache.preview.maxMB` |
| MKV prepared-video cache | 10 GiB | `Matroska.swift:398` | MKV editors, tight disks | Setting | `cache.mkv.maxMB` |
| Analysis cache | 4 GiB | `ML/AnalysisCache.swift:86` | cache footprint | Setting | `cache.analysis.maxMB` |
| LUT parse cache, disk / memory | 512 / 256 MiB | `StyleLUTCache.swift:57` | large LUT libraries, 8 GB Macs | Advanced | `cache.lut.diskMaxMB`, `cache.lut.memoryMaxMB` |
| Reverse playback buffer | 96 MiB / 90 frames | `ReverseFrameBuffer.swift:28-29` | 4K reverse scrubbing vs RAM | Advanced | `playback.reverseBuffer.maxMB` |
| Export subfolder names | `export`, `export-batch` | `WorkspaceExport.swift:48`, `WorkspaceOperation+Export.swift:153` | studio naming conventions | Setting | `export.single.folderName`, `export.batch.folderName` |
| Default export presets | `.instagramFeed` / batch `.custom` | `Workspace.swift:728,755` | video-first or print users | Setting | `export.defaultPreset`, `export.batch.defaultPreset` |
| Custom export long edge | 1920 px | `Workspace.swift:762` | full-res or 4K by default | Setting | `export.custom.defaultLongEdge` |
| High-Def codec / range | `prores` / `.sdr` | `Workspace.swift:759-760` | HEVC masters, HLG shooters | Setting | `export.highDef.defaultCodec`, `export.highDef.defaultDynamicRange` |
| Include location on export | auto on for High-Def only | `Workspace.swift:730` | privacy or archive | Setting (see question 4) | `export.includeLocation` |
| Matte width / colour | 4 %, `ffffff` | `ProductionExport.swift:678-679` | house border style | Setting | `export.matte.defaultWidth`, `export.matte.defaultColor` |
| Export concurrency | 1 video + 2 stills | `WorkspaceExport.swift:237,255` | big Macs vs laptops | Advanced | `export.concurrency.maxStills` |
| Video export stall timeout | 45 s | `VideoExport.swift:190` | slow NAS, 8K | Advanced | `export.video.stallTimeoutSeconds` |
| Frame grab format | PNG | `WorkflowActions.swift:36` | quick sharing as JPEG | Setting | `export.frameGrab.defaultFormat` |
| Loudness target | −16 LUFS; −14 for social presets | `AudioLoudness.swift:17`, `ProductionExport.swift:323` | broadcast −23, YouTube −14 | Setting | `audio.loudness.defaultTarget`, `audio.loudness.presetTarget` |
| Match Audio mode | Levels and Tone | `AudioMatch.swift:219` | level-only users | Setting | `audio.match.defaultMode` |
| Match Audio speech target / ambience offset / max boost | −16 LUFS / 9 dB / +12 dB | `AudioMatch.swift:175-177` | dialogue standards, B-roll balance, noisy mics | Setting | `audio.match.speechTargetLUFS`, `.ambienceOffsetDB`, `.maxBoostDB` |
| Match Audio high-pass, EQ delta, floor tolerance, thresholds | 80 Hz, 4 dB, 3 dB, 0.35 / 0.15 | `AudioMatch.swift:178-181`, `AudioMatchProfile.swift:103` | audio engineers | Advanced | `audio.match.highPassHz`, … |
| Freeze-frame duration | 2 s | `WorkspaceTimelineRetime.swift:25` | reel editors | Setting | `timeline.freezeFrame.defaultSeconds` |
| Manual moment lead / trail | 2 s / 3 s | `Moments/Moment.swift:226-227` | reaction clips vs tight highlights | Setting | `moments.defaultLeadSeconds`, `moments.defaultTrailSeconds` |
| Title duration on video | 3 s | `WorkspaceEditing.swift:86` | lower thirds vs titles | Setting | `text.title.defaultDurationSeconds` |
| Text overlay font | Helvetica Neue | `TextOverlay.swift:49` | brand typeface | Setting | `text.defaultFont` |
| Shot detection sensitivity / min shot | `.balanced` / 0.5 s | `ShotDetection.swift:34-35` | action vs handheld | Setting | `shots.detection.sensitivity`, `shots.detection.minShotSeconds` |
| Shot detection timeout | 120 s | `ShotDetection.swift:43` | hour-long clips | Advanced | `shots.detection.timeoutSeconds` |
| Start page | Media | `Workspace.swift:838` | reopen last page | Setting (question 6) | `general.startPage` |
| Show bundled examples | `true` | `Workspace.swift:243` | regular users | Setting | `general.showExamples` |
| Recent folders | 10 | `WorkspaceLoading.swift:182` | many projects, or privacy | Setting | `general.recentFolders.limit` |
| Scan subfolders | `false` | `Workspace.swift:268` | camera card layouts | Setting | `media.scan.includeSubfolders` |
| Folder scan cap | 5,000 files | `Media.swift:4` | archives, network drives | Advanced | `media.scan.maxFiles` |
| Media sort / group | name / none | `Workspace.swift:258-259` | browse by date or event | Setting (question 5) | `media.defaultSort`, `media.defaultGroup` |
| Event gap / distance | 3 h / 25 km | `MediaGrouping.swift:281-282` | travel, weddings | Setting | `media.events.gapHours`, `media.events.distanceKm` |
| Place cluster radius | 2 km | `MediaPlaces.swift:26` | city vs road trip | Setting | `media.places.clusterRadiusKm` |
| "Too short" clip flag | < 1 s | `MediaMetadata.swift:48` | culling taste | Setting | `media.junk.tooShortSeconds` |
| Undo depth / coalescing | 100 / 650 ms | `EditHistory.swift:141,161` | long grading sessions | Setting / Advanced | `editing.history.maxEntries`, `editing.history.coalesceMs` |
| Retouch brush defaults | heal, 2 %, feather 0.4 | `WorkspaceRetouch.swift:11-16` | dust vs object cleanup | Setting | `editing.retouch.defaultDiameter`, `.defaultFeather` |
| Style brush defaults | radius 0.045, hardness 0.8 | `StyleLayerControls.swift:6-8` | soft masks | Setting | `editing.styleBrush.defaultRadius`, `.defaultHardness` |
| Palette limits | 60 results, 20 media, 2-char min | `CommandPalette.swift:40-43` | exclude media | Advanced | `palette.maxResults`, `palette.includeMedia` |
| Thumbnail size | 160 px app / 320 px poster | `WorkspaceLoading.swift:296`, `PreviewMedia.swift:307` | Retina grid | Advanced | `preview.thumbnail.longEdge` |
| Poster memory cache | 256 entries | `PreviewCache.swift:366` | high-RAM Macs | Advanced | `cache.posters.maxEntries` |
| RAW preview cap | 2400 px | `Grade.swift:315` | 5K/6K displays vs older Macs | Advanced (question 3) | `preview.raw.longEdge` |
| Multi-preview cap / renders | 2048 px / 3 | `MultiPreviewCells.swift:55`, `MultiPreviewPlayback.swift:177` | GPU and thermal load | Advanced | `preview.multi.maxLongEdge`, `.maxConcurrentRenders` |
| Metadata timeouts / workers | 5 s file, 20 s batch, 4 | `MediaMetadata.swift:62,128,158` | slow NAS | Advanced | `media.metadata.timeoutSeconds` |
| Generation output folder | App Support `Generation/generated` | `Generation/GenerationService.swift:27` | save into project | Setting | `generation.outputDirectory` |
| Generation timeouts | 900 s poll, 120/360 s HTTP | `GenerationService.swift:143`, `GenerationTransport.swift:40` | long video jobs | Advanced | `generation.timeoutSeconds` |
| Record formats | H.264, 48 kHz mono mic, 192 kbps AAC system audio | `Record/RecordCaptureWriter.swift:58-126` | HEVC/ProRes, stereo mic | Setting (after Record UI) | `record.video.codec`, `record.audio.*` |
| Record screen | 3840 px, 30 fps, cursor on, system audio off | `Record/RecordScreenCaptureAdapter.swift:256-259` | 60 fps screencasts | Setting (after Record UI) | `record.screen.*` |
| Record operation timeout | 15 s | `Record/RecordLiveCaptureCoordinator.swift:92` | slow capture cards | Advanced | `record.operationTimeoutSeconds` |

### Keep fixed

- **Auto colour and Auto Frame analysis proxies and sample positions** (`StyleAuto.swift:161,229`, `AutoFrame.swift:432,719,1060`): calibrated; changing them silently changes results across machines.
- **RAW preview oversampling of 2** (`PreviewMedia.swift:79`): calibrated so reduced RAW previews match export sharpness; preview/export parity depends on it.
- **True-peak ceilings and BS.1770-4 coefficients** (`AudioTruePeak.swift:6-10`, `AudioLoudness.swift:41-83`): safety floors and a published standard.
- **10 ms boundary crossfade** (`AudioEditing.swift:589`): changing it alters the rendered audio of saved edits.
- **Playback speed stops** (`PlaybackRates.swift:2`): bounded by what AVPlayer plays reliably.
- **Timeline timescale 120,000** (`TimelineEdits.swift:214`): exact frame arithmetic for every common rate.
- **Place rounding and geocoder pacing** (`MediaPlaces.swift:88,387-391`): a privacy contract and a cache key; pacing avoids throttling.
- **Autosave and publish debounces** (`WorkspaceLibrary.swift:267`, `MediaCatalogSection.swift:310`): internal I/O detail.
- **Retouch spot cap and radius bounds** (`Retouch.swift:12-13`): Core Image safety limits.
- **Job history retention** (`EditorJobPolicies.swift:40`, `BackgroundJobs.swift:52`): housekeeping.
- **Content-complexity probe calibration** (`ContentComplexity.swift:17-21`): changing it invalidates the reference table for target-size export.
- **Generation payload caps, TTLs and host allowlist** (`Generation/GenerationMedia.swift:10-12`, `GenerationTransport.swift:222`): security and provider limits.
- **RNNoise 48 kHz and Voice Isolation frame limit** (`AudioNeuralDenoise.swift:52`, `AudioVoiceIsolation.swift:12`): hard DSP constraints.
- **Platform preset specs** (`ProductionExport.swift:857-895`): fixed by the platforms; Custom covers the rest.
- **Version-stacking tolerance 0.1 s** (`MediaVersions.swift:67`): wider values misclassify trims.

### Owner decisions needed

1. **Settings that affect rendered output** (`audio.loudness.*`, `audio.match.*`, `export.matte.*`, `text.defaultFont`). The registry rule is that changing a setting never alters saved edits. Confirm that each of these is copied into the edit or job when an action runs, and say which belong in Settings and which stay inline beside the feature. *(Row-level "Applies to new edits" labelling is specified in [UX-255](#ux-255--settings-that-seed-new-edits-say-so).)*
2. **Inline and hidden display preferences** (`LuttyViewerSurface`, `LuttyViewingTransform`, `rippleDelete`, `LuttyCropGuide`, `LuttyStyleAutoMethod`). Which become registry rows, which stay inline only (linked from Settings), and should the viewer surface become a visible Advanced setting? *(Link-row mapping is specified in [UX-121](#ux-121--map-every-preferences-homes).)*
3. **RAW preview cap.** `RawPreviewCache.isReducedPreview` (`PreviewMedia.swift:38`) compares against `GradeEngine.rawPreviewLongEdge`. If this becomes a setting, what range is allowed (for example 1200–4800), and does oversampling stay locked?
4. **Location on export.** Today choosing a High-Def preset turns location on and any other preset turns it off (`Workspace.swift:730`). Keep that, or replace it with an explicit privacy setting (default off) that presets never override? *(Once settled, appears in Privacy under [UX-124](#ux-124--one-privacy-page).)*
5. **Global vs per-folder.** Folders already store `input`, `auto` and `enhance`. Add global defaults that folders override? Are sort, group and include-subfolders global, per-folder, or global with folder override? *(Dual-level display in Settings is specified in [UX-121](#ux-121--map-every-preferences-homes).)*
6. **Start page.** `LibrarySnapshot.page` exists but is ignored. Always Media, remember the last page, or a choice? *(Resolved by [UX-256](#ux-256--a-start-page-choice-so-launch-lands-predictably): Start Page choice defaulting to Media, plus Reopen Last Folder.)*
7. **Custom export folder names.** The recursive scan skips `lutty export`, `export` and `export-batch` (`Media.swift:5`). If the names become settings, should custom names be skipped too?
8. **Voice Isolation quality** (`AudioVoiceIsolation.swift:65,75`). Keep the standard voice model for cross-version parity, or offer High Quality on macOS 15+ as an opt-in recorded in `AudioEdits`?
9. **Where Match Audio and Record defaults live.** Settings › Audio, inline with "remember last used", or basic in Settings and tuning in Advanced? Record waits for its UI either way.
10. **Advanced section visibility.** A disclosure in Settings, gated behind Developer mode, or CLI only in release builds? *(Settled as a collapsed Advanced disclosure per section in [UX-122](#ux-122--every-registry-setting-visible-changed-values-marked).)*

Until these are answered, stage 2 builds the registry with the existing settings and keys above, and adds only the unambiguous candidates (cache sizes, freeze-frame and title durations, recent folders, undo depth) as entries whose defaults equal today's values.

## CLI contract

```sh
lutty-cli settings list [--section NAME] [--changed]
lutty-cli settings get KEY
lutty-cli settings set KEY VALUE
lutty-cli settings reset [KEY | --section NAME | --all]
lutty-cli settings export OUTPUT
lutty-cli settings import PATH [--dry-run]
```

`set` validates against the registry and reports the old and new value. `import --dry-run` lists what would change and any unknown keys.

## Verification

- **Registry tests.** Every key is unique, has a default inside its range, a title and a description. Every stored preference in the old format migrates to a key.
- **Generated UI.** Every registry entry appears exactly once in Settings; no Settings row exists without an entry.
- **Round trip.** Export, reset all, import: the same values return.
- **No effect on old edits.** Render a saved edit, change every rendering-related setting, render again: identical.
- **Privacy defaults.** On a fresh profile, every network-using setting is off.
- **CLI.** `settings set` with an out-of-range value fails with a clear error; `settings list --changed` shows only overrides.
- **App.** Build the `LuttyApp` target and capture each Settings section.

## How the work is split

1. **Audit.** Research agents, one per module, list constants and hard-coded behaviour with file and line, and a recommendation against the principles. No building.
2. **Decide.** The owner reviews the list. Every candidate ends as a setting, an inline option, or a constant with a recorded reason.
3. **Registry and CLI** in `LuttyCore` and `LuttyCLI`, one agent.
4. **Settings screen** generated from the registry, one agent, owning `LuttySettings.swift` and `LuttySettingsPanel.swift`.
5. **Adopt** the registry feature by feature, in small batches, replacing constants with reads.

## Stages

1. **Audit and decisions.** Audit done (see [Constants audit](#constants-audit)); the owner decisions listed there are open.
2. **Registry, migration and CLI.** Done (Wave 1C): typed `SettingsRegistry` and overrides-only v2 `SettingsStore` in `Sources/LuttyCore/Settings/` (35 descriptors covering existing `LuttySettings` fields, bridged standalone `UserDefaults` keys, and unambiguous Stage 2 defaults), one-time non-destructive `SettingsMigration`, `LuttySettings` & App/CLI consumer wiring, 6 `settings` CLI commands (`list`, `get`, `set`, `reset`, `export`, `import`), and `SettingsRegistryTests` closing-pass completeness/render-parity checks. All 10 owner decisions remain open as additive descriptors for Stages 3–4.
3. **Generated Settings screen** with sections, search and resets.
4. **Adoption** across features.
5. **Privacy section, export and import, generated reference.**

Size: **M**.

## Risks and open questions

- **Settings sprawl.** The principles are the guard. A list of a hundred sliders would defeat the app's aim of being fast and obvious.
- **Hidden render changes.** The rule about never changing saved edits must be checked by a test, not trusted.
- **Unify values** belong to the Unify thread. This pass proposes; that thread decides.
- **Per-folder versus global.** Some values already exist per folder (input, Auto). The registry needs a clear rule for which level wins: folder over global.
- **Advanced section.** Useful for tuning during development; decide before release whether it ships visible.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

### Why (review diagnosis)

The v0.10.0 review (`J-settings-help`, `K-language-menus`) found strong configuration foundations — a typed `SettingsRegistry` with titles, summaries and `searchTerms`, CLI parity, per-group resets, and safe network defaults — paired with an inverted surface: Settings opens on its most expert page (151 shortcuts, `crops/video-settings--inspector.png`, `shots/video-settings.png`), hides behind cryptic abbreviations (`Keys | UI | Edit | Models | AI`), offers no search across settings, leaves roughly half of the 42 registry descriptors invisible in the app, does not mark overridden values, scatters privacy state across four tabs, duplicates reset buttons while leaving destructive Reset All unconfirmed, and lets the user hide the inspector from inside Settings itself.

The overhaul turns Stages 3–5 into a calm, searchable, registry-complete Settings screen with one privacy index, a reference-first shortcut editor, clear scope/home mapping, and the registry row for the owner's left/right layout bias (`appearance.layout.side`).

### Patterns applied

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — calm landing on Interface › Appearance, last section remembered thereafter, Start Page choice.
- **UXP-3 What's applied** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — collapsed configuration headers always show current values (and override counts), overridden dots on rows, "Changed only" filter, preference home/scope mapping, On-Device Models storage/performance/update state, Shot Match defaults.
- **UXP-7 Reset and undo grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — single header ↺ reset idiom, inline per-row resets on every control kind, confirmation dialogs on multi-value non-undoable resets, Export/Import in-app.
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — full section names, en-GB spelling (`Colour`, `Normalise`, `Centre`, `Stabilisation`, `Licences`), glossary terms (`Remembered Tweaks`, `Auto Adjust`, `Normalise Source`, `Close Gap (Ripple)`), row flags.
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — environment-variable overrides (`LUTTY_ML_COMPUTE_UNITS`), offline/permission states, disabled resets explained.
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — scope-aware shortcut editor, inline conflict resolution, find-by-key, printable cheat sheet, `openModels` command.
- **UXP-13 Preview truth** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — "Applies to new edits" row flags making the no-silent-re-render guarantee visible.
- **UXP-14 Learn in place** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — cross-section Settings search backed by the shared index ([93](93-command-palette-UI-NEXT.md)).

### Decisions applied (settled 6 Dec 2026)

- **O-1 (revises plan 57):** Settings opens on Interface with Appearance expanded on first visit and after Reset UI; the user's last Settings section is remembered thereafter.
- **O-6:** Automatic tool names in Settings › Editing are **Enhance**, **Auto Adjust**, **Normalise Source**, **Input Profile** and **Remembered Tweaks** (action **Remember My Tweaks**).
- **O-10:** The inspector region is called **Inspector** everywhere; the Inspector show/hide toggle leaves Settings › Interface › Layout in favour of a link row pointing to `View › Hide Inspector (⌥⌘I)`.
- **O-12:** British spelling throughout display strings (`Colour`, `Normalise`, `Centre`, `Stabilisation`, `Licences`).
- **O-18:** Tooltip style sheet and 3.0 s default duration (`appearance.tooltips.duration`, raised from 1.0 s in coordination with [65](65-ux-foundations-UI-NEXT.md) UX-003; existing user overrides are untouched).
- **O-21:** Header ↺ reset buttons are always shown, dimmed at default with tooltip "Nothing to reset".
- **OA-4:** Left/right layout bias (`appearance.layout.side`) defaults to **Right**; rail stays on the outer edge; tray internal zone order does not mirror. Settings › Interface › Layout exposes it alongside the View menu and command palette (shell layout implementation is in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md)).
- **OA-5 / OA-6:** Plan 96 is renamed `-UI-NEXT` (keeping registry and CLI in scope); Plan 97 is deferred to [97-ui-polish-pass-LATER.md](97-ui-polish-pass-LATER.md) and its foundations live in [65](65-ux-foundations-UI-NEXT.md).

### Items

#### UX-118 — Settings opens on a calm, common section
- **Sources:** J-settings-help-01
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity:** critical · **Effort:** S
- **Experience change:**
  - On first visit and after **Reset UI**, both `⌘,` and the rail Settings icon open **Interface** with **Appearance** expanded (`crops/video-settings--inspector.png` currently opens on collapsed `Keys` / Shortcuts). The Settings search field (UX-119) is visible above the switcher.
  - Collapsed Settings disclosures show current-value details in `detail:` per UXP-3 (e.g. `Appearance — Near Black`, `Tooltips — Timed`).
  - After the first visit, Settings remembers the last opened `SettingsSection` as ordinary layout state so returning users land where they left off.
  - Reorder `SettingsSection.allCases` to **Interface · Editing · On-Device Models · AI Generation · Privacy · Shortcuts** (putting the 151-row shortcut editor last; Privacy added in UX-124). Keep every `settings.*` section id and enum raw value unchanged so persisted collapse state and palette usage counts (`PaletteJump.swift:14`) remain intact.
  - If the fuller section set from the earlier table is later adopted, keep the same rule: land on Appearance (or General if it holds theme/start-page/tooltips), and keep Shortcuts last.
- **Code anchors:**
  - `Sources/LuttyApp/WorkspaceView.swift:17` (`@Published var settingsSection = SettingsSection.shortcuts` → `.interface`, plus persistence)
  - `Sources/LuttyApp/LuttySectionRegistry.swift:79,401` (local first-open default for `settings.interface.appearance`, fallback `.shortcuts` → `.interface`)
  - `Sources/LuttyApp/LuttySettingsPanel.swift:7-47` (`SettingsSection` case order)
  - `Sources/LuttyApp/PaletteJump.swift:12-25` (destination ids untouched)
- **CLI, Automation and undo:** View/navigation state only — not undoable, not recorded by Automation. `view page settings` and palette destination ids stay unchanged.
- **Acceptance checks:**
  - Fresh profile and post-Reset-UI visit to Settings (`⌘,` and rail click) both land on **Interface** with **Appearance** expanded and search visible.
  - Switching to **Editing**, leaving Settings, and returning lands on **Editing**.
  - `SettingsSection.allCases.last == .shortcuts`, and existing `settings.*` collapsed/expanded ids migrate cleanly.

#### UX-119 — Search across Settings
- **Sources:** J-settings-help-02; `plan96-settings-screen-structure`
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** critical · **Effort:** M
- **Experience change:**
  - Pin one search field above the section switcher in `LuttySettingsPanel` with placeholder `"Search settings, e.g. tooltips"`.
  - Filtering searches across all sections using `SettingDescriptor.title`, `summary`, `searchTerms` and retired glossary synonyms via the shared `LuttyCore` search index ([93](93-command-palette-UI-NEXT.md) UX-126), so results match `lutty-cli settings list --search QUERY`.
  - Each result displays a section breadcrumb (e.g. `Editing › Place Names`) and its current value. Typing auto-expands disclosures containing matches (reusing `LuttySettingsPanel.swift:217-224`); clearing the field restores the prior collapse state.
  - Pressing `⌘F` while Settings is active focuses this search field (reusing the existing Focus Search action).
  - Non-registry hand-built groups (**On-Device Models**, **Remembered Tweaks**, **AI shelves**) register search jump entries so they remain findable.
  - A footer shows cross-surface matches from the shared index (`"3 actions and 1 tutorial match — Open in Palette"`). When no setting matches, show `"No setting matches '<query>' — Search Help"` linking to Help search ([98](98-help-and-tutorials-pass-UI-NEXT.md) UX-127).
  - Keep the existing shortcut search and AI model search as section-local filters explicitly labelled `"Filter shortcuts"` and `"Filter models"`.
  - Ship Settings search before, or together with, any expansion beyond five/six top-level sections.
- **Code anchors:**
  - `Sources/LuttyApp/LuttySettingsPanel.swift:97-124,217-245,1066-1073` (top-level layout, shortcut search auto-expand, AI model search)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (`SettingDescriptor.title`, `summary`, `searchTerms`)
  - `Sources/LuttyCore/PaletteIndex.swift` (shared matcher, [93](93-command-palette-UI-NEXT.md) UX-126)
  - `Sources/LuttyCLI/Contract.swift:478` (`settings list --search`)
- **CLI, Automation and undo:** Search is view state (no undo, no Automation). Must share the exact matcher/ranking in `LuttyCore` with `lutty-cli settings list --search QUERY` and `palette search`.
- **Acceptance checks:**
  - Typing `"tooltips"`, `"ffmpeg"`, `"place names"`, `"cache"` or `"lufs"` from any Settings section surfaces the matching row with breadcrumb and current value.
  - Clearing search restores the pre-search disclosure state.
  - `⌘F` focuses the Settings search field; `"stabilise"` yields the `"Search Help"` fallback link; CLI `settings list --search` returns the same setting set in the same order.

#### UX-120 — Readable Settings section names, and one AI home
- **Sources:** J-settings-help-03, J-settings-help-14 (part); `plan96-settings-screen-structure`
- **Pattern:** UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style))
- **Severity:** major · **Effort:** S
- **Experience change:**
  - Replace the abbreviated switcher words (`Keys | UI | Edit | Models | AI` in `crops/video-settings--inspector.png`) with full, consistent display names across the switcher, VoiceOver titles, tooltips, `Page.detail` (`Page.swift:96`) and command-palette titles: **Interface · Editing · On-Device Models · AI Generation · Privacy · Shortcuts** (with Shortcuts last per UX-118 and Privacy added in UX-124).
  - Wrap the switcher to two lines within the 340–378 pt inspector (or, if wrapping cannot keep labels clean at 340 pt, use a compact vertical list of icon + full name + one-line `detail`). Keep the one-line `section.detail` description directly under the switcher (`LuttySettingsPanel.swift:112`).
  - Keep `SettingsSection` raw values, `lutty.settings.section.*` identifiers, and palette destination ids unchanged; retain `"Keys"`, `"UI"`, `"Edit"`, `"UI Settings"`, `"Editing Settings"`, `"Models"`, `"AI"` as permanent search synonyms.
  - **One AI home:** On-Device Models owns local Core ML models and cache; AI Generation owns OpenRouter and remote model shelves. Bare `"AI"` in Media's header switch keeps tooltip `"AI Generation"`. Add a connection status row at the top of Settings › AI Generation: `"OpenRouter: Disconnected — Connect in AI Generation"` (linking to `GenerationSheets.swift:120` when disconnected, or showing the active credential source when connected). Scope the Models privacy banner (`ModelsSettingsView.swift:54-56`) to `"These on-device models use the network only to download. AI Generation is separate — see Privacy."`
  - Rename `"Search & Profile"` to `"Search Shortcuts & Profile"` (or split into the visible search field + Profile menu in UX-123).
- **Code anchors:**
  - `Sources/LuttyApp/LuttySettingsPanel.swift:7-47,101-116,160` (`SettingsSection`, `LuttyWordSwitcher`, `"Search & Profile"`)
  - `Sources/LuttyApp/Page.swift:96` (Settings rail tooltip)
  - `Sources/LuttyCore/PaletteDestination.swift:115-119` (Settings palette titles and synonyms)
  - `Sources/LuttyApp/ML/ModelsSettingsView.swift:49-67` (`privacyBanner`)
  - `Sources/LuttyApp/GenerationSheets.swift:120` (OpenRouter credential sheet)
- **CLI, Automation and undo:** Display strings only; `view page settings`, Automation ids, and `SettingsSection` raw values stay unchanged.
- **Acceptance checks:**
  - No abbreviated switcher words (`Keys`, `UI`, `Edit`) remain anywhere in the switcher, VoiceOver labels, tooltips, or palette titles.
  - At 340 pt and 378 pt inspector widths, all section names render without truncation or overlap.
  - Settings › AI Generation displays live OpenRouter connection state and links to the credential sheet; Models banner explicitly distinguishes On-Device Models from AI Generation.

#### UX-121 — Map every preference's homes
- **Sources:** J-settings-help-04; `plan96-owner-decisions-2`, `plan96-owner-decisions-5`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Establish one visible mapping rule so users always know where a preference lives and what scope it affects, without removing convenient inline controls:
    1. **Duplicated preferences** keep their inline control primary; their Settings row (and search result) shows current value + scope label (`App`, `This folder`, or `This file`) + a **Show Control** jump using `PaletteJumpModel` (`PaletteJump.swift`) that opens and highlights the inline control without committing any edit. Covers: Layout (Settings › Interface, View menu, preview-tray toggles), Place Names (Settings › Editing, Media's `"Turn On Place Names"` at `MediaPanel.swift:573`), Enhance steps (Settings › Editing, preview Enhance popover), and Remembered Tweaks (Styles, Settings › Editing).
    2. **Inline-only preferences** appear in Settings as read-only link rows showing current value, scope, and **Show Control**: Close Gap (Ripple) on the timeline, Crop Overlay Guide in Picture, SDR Viewing Transform in View, and OpenRouter API Key in AI Generation.
    3. **Per-folder overrides** (`input`, `auto`, `enhance` in `library.sqlite`) display both levels when a folder is open: e.g. `"Enhance — This folder: Colour + Audio (app default: Colour)"`, explaining why the current folder behaves differently.
    4. **Reconcile UI and registry taxonomies:** publish one explicit mapping in code between `SettingSection` (`SettingsDescriptor.swift:4`) and the visible `SettingsSection` tabs so `lutty-cli settings list --section` names match what the app displays (keeping previous CLI section names as aliases).
    5. **Relocate two misfits:** move `"Export & Photos"` out of Editing into an Export group (within Editing › Export or top-level Export if expanded), and move **Developer Mode** out of Interface into Tools / Advanced (matching `SettingsRegistry.swift:287`, where `tools.developerMode` already sits in `.tools`).
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsDescriptor.swift:4-58` (`SettingSection`)
  - `Sources/LuttyApp/LuttySettingsPanel.swift:640-1050` (Interface, Editing, Layout, Place Names, Export & Photos, Developer Mode)
  - `Sources/LuttyApp/PaletteJump.swift` (`PaletteJumpModel`)
  - `Sources/LuttyApp/MediaPanel.swift:573`, `Sources/LuttyApp/EnhanceControl.swift:184`, `Sources/LuttyApp/PersonalAutoControls.swift:143`
- **CLI, Automation and undo:** Jumps reuse `PaletteJumpModel` and never commit edits or enter undo/Automation. Per-folder values remain library metadata outside edit history. CLI `settings list --section` accepts both the visible section names and historical aliases.
- **Acceptance checks:**
  - Every inline-only and duplicated preference listed above shows its current value, scope label, and working **Show Control** jump in Settings and Settings search.
  - Opening a folder with a per-folder Enhance override displays both `"This folder"` and `"app default"` in Settings.
  - Developer Mode no longer appears under Interface; Export & Photos no longer mixes into general Editing controls.

#### UX-122 — Every registry setting visible; changed values marked
- **Sources:** J-settings-help-05; `plan00-exp§4`, `plan96-owner-decisions-10`, `plan99-tools-metrickit`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Finish Plan 96 Stages 3 and 4 by generating Settings rows directly from `SettingsRegistry.all` so every descriptor appears **exactly once** (either as an editable row or as a UX-121 link row for inline-only preferences). Brings the previously CLI-only descriptors into the app, including `general.recentFolders.limit`, `cache.preview.maxMB`, `cache.mkv.maxMB`, `cache.analysis.maxMB`, `timeline.freezeFrame.defaultSeconds`, `text.title.defaultDurationSeconds`, `editing.history.maxEntries`, `editing.history.coalesceMs`, `editing.styleAuto.method`, `editing.crop.guide`, `editing.timeline.rippleDelete`, `ai.openRouter.credentialSource`, `ai.generation.defaultMode`, `appearance.layout.multiStyle`, `appearance.layout.profileGridAspect`, and `appearance.viewer.*`.
  - Group descriptors flagged `.advanced` under one collapsed **Advanced** disclosure at the bottom of their owning section (settling owner decision 10).
  - **Changed indicators & per-row resets:** every generated row (toggles, pickers, text fields, and sliders alike) shows a filled accent dot when `settings.isOverridden(key)` is true and an inline `↺` reset button with tooltip `"Reset <setting> to <default>."` (dimmed with `"Nothing to reset"` at default, per UXP-7 / O-21).
  - **Registry flags rendered as text:** display `.needsRestart` (`"Needs restart"`), `.usesNetwork` (`"Uses network"`), `.downloadsModel` (`"Downloads a model"`) and UX-255's `"Applies to new edits"` directly on the row **before** the user changes the value.
  - **"Changed only" filter:** show a `"Changed only"` toggle beside the Settings search field once at least one override exists (mirroring `lutty-cli settings list --changed`), and append `"· N changed"` to collapsed section headers that hold overrides.
  - Ship all unambiguous descriptors now (caches, freeze-frame and title durations, recent folders, undo depth, plus new descriptors from UX-134, UX-216, UX-217, UX-256, UX-284); remaining open owner decisions from the Stage 1 audit continue to add descriptors incrementally without changing the generator.
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (all `SettingDescriptor` entries)
  - `Sources/LuttyCore/Settings/SettingsDescriptor.swift` (`SettingFlags`)
  - `Sources/LuttyApp/LuttySettings.swift:457` (`isOverridden`)
  - `Sources/LuttyApp/LuttySettingsPanel.swift`, `Sources/LuttyApp/EditorControls.swift:628-705` (`LuttySetting*Row`)
- **CLI, Automation and undo:** Settings remain outside undo and Automation. Rendering-affecting defaults follow the copy-into-edit invariant (UX-255). Enforce Plan 96's completeness test: every `SettingsRegistry.all` descriptor maps to exactly one Settings UI row or link row, and no hand-built Settings control duplicates a registry key.
- **Acceptance checks:**
  - Unit/registry coverage test verifies 1-to-1 mapping between `SettingsRegistry.all` and Settings UI rows.
  - Changing any picker, toggle, or slider displays the overridden dot, enables its inline `↺` reset, increments the collapsed header's `"· N changed"` count, and appears under `"Changed only"`.
  - Changing `timeline.freezeFrame.defaultSeconds` updates the Freeze Frame tooltip/menu label live and matches `lutty-cli settings list --changed`.
  - Rows flagged `.needsRestart` (such as `editing.history.maxEntries` and `cache.analysis.maxMB`) show `"Needs restart"` prior to editing.

#### UX-123 — A shortcut editor that teaches and shows scope
- **Sources:** J-settings-help-06, K-language-menus-10 (part: scopes)
- **Pattern:** UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - *Supersedes the earlier table line `Keyboard | As today`.*
  - **Reference-first default:** groups start collapsed; the `"Filter shortcuts"` field is always visible at the top of Settings › Shortcuts (promoted out of `"Search & Profile"`), paired with an **"Assigned only"** toggle that defaults **on** for first visit so the ~40 unassigned `"—"` rows stay out of the way until requested.
  - **Visible scopes:** every row displays its `ShortcutScope` badge/caption (**Everywhere**, **Timeline**, **Brush & Retouch**, **Composite**, **Crop Editing**). Rows sharing a key across non-overlapping scopes (`ShortcutScope.canOverlap`) state that the reuse is intentional (e.g. `"Also: Composite Cut Scene in Composite"`).
  - **Tooltips & recording:** replace the unhelpful `"Shortcut options for X"` tooltips (`"X"`) with `"Current binding: ⌘E. Click to record a new one."` Clicking the key pill records directly; the row `⋯` keeps **Record Physical Key…**, **Disable** and **Reset to Default**, with a single `"About physical keys"` note in the profile header.
  - **Inline conflict resolution:** when a recorded chord collides in the same or overlapping scope, show the conflict and **Replace Binding / Cancel** inline **on the active row** before committing, instead of jumping to Search & Profile (`LuttySettingsPanel.swift:252-260`).
  - **"Find by pressing keys":** add a reverse-lookup button next to `"Filter shortcuts"` — click it, press e.g. `⌘E`, and filter/jump straight to **Quick Export**.
  - **Global Recording Cues:** default **Off** until the user has used Record (with a short explanatory note when off); visually group in-app `1–9` and global `⌃⌥1–9` layout keys under one `"Composite layouts — in Lutty / from any app while recording"` heading so the dual sets read as deliberate.
  - **Printable cheat sheet:** extend **Export…** in the profile menu to export a clean HTML/PDF keyboard cheat sheet alongside the existing JSON shortcut profile, generated from the action registry. *(Realigning tab-number defaults and assigning new default keys for unassigned visible buttons belong to [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-024.)*
- **Code anchors:**
  - `Sources/LuttyApp/LuttySettingsPanel.swift:152-265` (`shortcutsSection`, `pendingConflict`, shortcut groups, Global Recording Cues)
  - `Sources/LuttyCore/Shortcuts.swift:20-33,629,677` (`ShortcutScope.canOverlap`, conflict validation)
- **CLI, Automation and undo:** Shortcut bindings remain settings outside undo and Automation. Profile JSON schema, `ShortcutAction` raw values, and CLI action names stay unchanged. Re-check tutorials in [98](98-help-and-tutorials-pass-UI-NEXT.md) where default keys are cited.
- **Acceptance checks:**
  - Opening Shortcuts shows the filter field, `"Assigned only"` on, and collapsed groups with binding counts.
  - Recording a conflicting chord shows the conflict inline on that row without scrolling away; resolving updates immediately.
  - `"Find by pressing keys"` + `⌘E` locates **Quick Export**; non-overlapping shared keys (`B`, `1`/`2`, `[`/`]`) display their scope and `"Also: …"` note.
  - Exporting a cheat sheet writes a readable HTML/PDF listing grouped by scope; JSON export/import continues to round-trip cleanly.

#### UX-124 — One privacy page
- **Sources:** J-settings-help-12; `OPEN_ISSUES#5-decisions-needed-for-the-feature-plans`, `plan00-privacy-copy`, `plan88-rules-and-privacy`, `plan94-rules-network`, `plan96-owner-decisions-4`, `plan96-privacy-section`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) · UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Add **Privacy** as an index section in the Settings switcher, placed after **AI Generation** and before **Shortcuts**.
  - List every capability that can use the network or a macOS system permission in one place:
    1. **Place names** (`media.placeNames.enabled` — inline toggle + rounded-coordinate summary)
    2. **AI Generation (OpenRouter)** (`ai.openRouter.credentialSource` — live state + **Show** jump to AI Generation)
    3. **On-Device Model downloads** (live state + **Show** jump to On-Device Models)
    4. **Camera**, **Microphone**, **Screen Recording** (live TCC status: `Allowed`, `Not determined`, `Denied`, `Restricted` + **Open System Settings** link)
    5. **Photos** (live PhotoKit status + `export.photosAlbum` link)
    6. **Location on export** (added automatically once owner decision 4 settles `export.includeLocation`)
  - Each capability keeps its honest local explanation on its own screen; Privacy indexes them without moving controls away from their features.
  - Generate network/permission rows from `SettingsRegistry.privacyDescriptors` (`SettingsRegistry.swift:548`) plus a read-only system-permissions provider. Browsing Privacy **reads live TCC state without ever triggering a macOS permission prompt**.
  - Scope the Models privacy banner (`ModelsSettingsView.swift:54-56`) as specified in UX-120.
  - Collapsed Privacy header/summary reports live status (e.g. `"Off · 2 permissions not set"` or `"2 on · 1 not set"`).
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift:547-551` (`privacyDescriptors`)
  - `Sources/LuttyApp/LuttySettingsPanel.swift:7-47,939-967,1032` (`SettingsSection`, Place Names, Photos note)
  - `Sources/LuttyApp/ML/ModelsSettingsView.swift:49-67` (`privacyBanner`)
  - `Sources/LuttyApp/GenerationPanel.swift:128-172`, `Sources/LuttyApp/GenerationSheets.swift:86`
- **CLI, Automation and undo:** Settings and read-only system permission status — outside undo and Automation. `lutty-cli settings list --section privacy` reports the same registry rows. Add a unit test failing if any `.usesNetwork` or `.requiresPermission` descriptor is absent from Privacy; retain Plan 96's fresh-profile privacy test (every network-using setting defaults to off).
- **Acceptance checks:**
  - Opening Settings › Privacy lists all network and permission capabilities with live state and triggers zero TCC permission prompts.
  - Toggling **Look up place names** in Privacy stays in sync with Settings › Editing and Media.
  - Adding a mock `.usesNetwork` descriptor without Privacy inclusion fails the registry test.

#### UX-125 — Settings reset, export and recovery in one idiom
- **Sources:** J-settings-help-13; `plan96-settings-screen-structure`
- **Pattern:** UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - **One reset idiom:** keep each section's header `↺` reset button (consistent app-wide per UXP-7) and remove the duplicate in-body **Restore** buttons in Appearance (`LuttySettingsPanel.swift:646+695`), Layout (`:662+745`), Tooltips (`:654+820`) and Enhance (`EnhanceControl.swift`).
  - **Confirm non-undoable multi-value resets:** any reset that clears more than one preference (**Reset All** shortcuts at `LuttySettingsPanel.swift:240-243`, **Reset All Cues**, section **Restore Defaults**) presents a confirmation dialog naming its scope with an **"Export First…"** button (e.g. `"Reset all 151 shortcuts to their defaults? This can't be undone."`). Single-row inline resets remain one-click with no dialog.
  - **In-app Settings Export… and Import…:** add **Export Settings…** and **Import Settings…** to the Settings header menu, wrapping the same `SettingsStore` logic as `lutty-cli settings export` / `import`. Import runs the dry-run preview first, listing every key that would change and any unknown keys before applying. Label the action `"All settings (shortcuts are exported separately)"` until profiles unify, and surface links to all three backup tools (Settings, Shortcut Profile, Remembered Tweaks) together in that menu.
  - **Remove the Inspector-hide trap:** replace the Show/Hide Inspector toggle in Settings › Interface › Layout (`LuttySettingsPanel.swift:725-729`, which hid Settings itself and relied on a warning caption) with a link row: `"Inspector — hide with View › Hide Inspector (⌥⌘I)"`. Keep the Timeline and Media toggles and selector-size controls.
  - **One-line mental model:** show a quiet header caption in Settings: `"Changes apply immediately. Edits to media are separate and undoable."` *(Reset UI versus Reset Layout in menus/tray is settled in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-019 and [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-021.)*
- **Code anchors:**
  - `Sources/LuttyApp/LuttySettingsPanel.swift:240-243,646-825` (Reset All shortcuts, Appearance/Layout/Tooltips duplicate restores, Inspector toggle)
  - `Sources/LuttyApp/EnhanceControl.swift:184` (duplicate Enhance Restore button)
  - `Sources/LuttyCore/Settings/SettingsStore.swift` (export / dry-run import)
- **CLI, Automation and undo:** Settings stay outside undo and Automation by design. In-app import validates through the same `SettingsRegistry` rules as `lutty-cli settings import --dry-run`. Profile JSON schemas remain unchanged.
- **Acceptance checks:**
  - No Settings section renders both a header `↺` and an in-body Restore button.
  - Clicking **Reset All** shortcuts shows the confirmation dialog with scope and `"Export First…"`.
  - Exporting settings from the UI, resetting overrides, and importing back restores every overridden value (matching the CLI round-trip test), with dry-run changes displayed before commit.
  - Settings › Interface › Layout no longer allows hiding the inspector from inside Settings.

#### UX-134 (registry row) — Left- or right-biased layout (`appearance.layout.side`)
- **Sources:** Owner requirement 3 (OA-4); related A-shell-06, `plan56-layout-preferences`, `ui-foundation-proposal` slices C–E
- **Pattern:** UXP-6 Status contract ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) · UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract))
- **Severity:** minor · **Effort:** S (registry row and Settings UI; shell/region-host implementation is M–L in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md))
- **Experience change:**
  - Add the canonical registry descriptor **`appearance.layout.side`** to `SettingsRegistry.all`:
    - **Key:** `appearance.layout.side`
    - **Kind:** `.choice([SettingChoice(value: "right", title: "Right"), SettingChoice(value: "left", title: "Left")])`
    - **Default:** `.string("right")`
    - **Section:** `.appearance` (surfaced in **Settings › Interface › Layout › Side: Right (default) | Left**, alongside the existing `appearance.layout.*` rows)
    - **Title:** `"Inspector and rail side"` (or `"Layout side"`)
    - **Summary:** `"Places the inspector and navigation rail on the right or left side of the preview. The rail stays on the outer edge."`
    - **Search terms:** `["layout", "side", "left", "right", "inspector", "rail", "bias", "handedness", "sidebar"]`
  - Expose it in **Settings › Interface › Layout** as a two-choice picker (`Right | Left`), staying in live sync with `View › Inspector on Left/Right` and the command palette (`"Move inspector to left"`, `"Move inspector to right"`) implemented in [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-134.
  - Include `side` in `LayoutPreferences` and `LayoutPreferenceAdapter` so capture-local layout overrides (`captureLayout`) remain deterministic.
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift:361-487` (layout descriptors; add `appearance.layout.side`)
  - `Sources/LuttyCore/LayoutPreferences.swift` (`LayoutPreferences.side`)
  - `Sources/LuttyApp/LuttySettings.swift`, `Sources/LuttyApp/LuttySettingsPanel.swift:703-751` (Settings › Interface › Layout row)
  - Shell host swap, View menu mirror and popover edge flipping: owned by [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-134.
- **CLI, Automation and undo:** App layout preference outside edit history and Automation. CLI supports `lutty-cli settings get appearance.layout.side` and `lutty-cli settings set appearance.layout.side left|right`; `view layout` reports `side: left|right` and `lutty-cli ui screenshot` honours it (wired with [57](57-sections-reset-and-layout-fixes-UI-NEXT.md)).
- **Acceptance checks:**
  - `SettingsRegistry.descriptor(for: "appearance.layout.side")` exists, defaults to `"right"`, accepts only `"left"` and `"right"`, and rejects invalid values in `lutty-cli settings set`.
  - Toggling `Side` in Settings › Interface › Layout updates the workspace immediately and stays in sync with `View › Inspector on Left/Right` and `overrides.json`.
  - Settings export/import round-trips `appearance.layout.side`.

#### UX-216 — On-Device Models: performance controls and update state
- **Sources:** `plan00-exp§4` (Compute Units picker, Low Power Mode pause, remove older versions), `plan00-exp§1` (`updateAvailable` state), `plan00-status`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity:** minor · **Effort:** M
- **Experience change:**
  - *(Coordinated with [UX-284](#ux-284--on-device-models-settings-finish-the-job-storage-compute-policy-updates) below — both govern the same Performance, Storage and per-model update UI in `ModelsSettingsView.swift` and share one set of registry descriptors.)*
  - Add a **Performance** disclosure to **Settings › On-Device Models** below **Storage**, backed by `SettingsRegistry` descriptors so Settings search (UX-119) and `lutty-cli settings` see them:
    1. **Compute Units** (`models.computeUnits`, default `"automatic"`): **Automatic (recommended) · CPU & Neural Engine · CPU & GPU · CPU Only**, with detail `"Applies the next time a model loads. Automatic falls back when a model can't use the Neural Engine."` When `LUTTY_ML_COMPUTE_UNITS` is set in the environment, it wins and the row states that override explicitly.
    2. **Pause background analysis on Low Power Mode** (`models.pauseOnLowPowerMode`, default `true`).
    3. **Remove older model versions after update** (`models.removeOlderVersionsAfterUpdate`, default `true`).
  - Beside the `cache.analysis.maxMB` limit row (surfaced via UX-122), display live usage: e.g. `"312 MB of 4 GB"`.
  - After a manifest version bump, installed model rows display `"Update available · v2 (94 MB) [Update]"`; offline use of the installed version is never blocked and an older install never renders as a verification failure.
  - Add the unbound `ShortcutAction.openModels` command so palette, menu and Jobs share one action (paired with [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-024 and UX-284).
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift:198-210` (`.models` descriptors)
  - `Sources/LuttyApp/ML/ModelsSettingsView.swift:21-120` (Storage, new Performance disclosure, model rows)
  - `Sources/LuttyCore/Shortcuts.swift` (`ShortcutAction.openModels`)
- **CLI, Automation and undo:** Preferences outside edit history and Automation. `lutty-cli settings get|set` controls all three keys; `LUTTY_ML_COMPUTE_UNITS` environment override takes precedence and is reported in the UI row.
- **Acceptance checks:**
  - Performance disclosure renders in Settings › On-Device Models with all three registry-backed controls, each searchable from Settings search and `⌘K`.
  - Setting `LUTTY_ML_COMPUTE_UNITS` displays the environment-override notice on the Compute Units row.
  - A manifest bump shows `"Update available"` with an **Update** button while keeping offline execution working.

#### UX-217 — Shot Match defaults in Settings
- **Sources:** `plan31-settings` ("Default Shot Match mode", "Auto-enable Skin-Aware when faces detected"); `OPEN_ISSUES.md`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity:** polish · **Effort:** S
- **Experience change:**
  - Plan 31 originally placed two Shot Match defaults under `"Settings › Tools"`, which no longer exists. Place them in **Settings › Editing** inside a **Shot Match** group after Styles:
    1. **Match reference** (`editing.shotMatch.defaultReferenceMode`): **Include Reference Grade (default) | Source Only**.
    2. **Skin-Aware when faces are found** (`editing.shotMatch.autoSkinAware`): **On (default) | Off**.
  - Both rows are registry-driven with one-sentence summaries, search terms (`"match"`, `"reference"`, `"skin"`, `"shot"`), and the UX-255 `"Applies to new matches"` note.
  - The **Match to…** picker preselects the configured defaults; the Match Layer card's Graded/Source toggle still overrides per layer. Changing either default never alters existing matches.
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (new `editing.shotMatch.*` descriptors)
  - `Sources/LuttyApp/LuttySettingsPanel.swift` (Editing › Shot Match group)
  - `Sources/LuttyApp/StylesPanel.swift` / Shot Match picker and `Sources/LuttyCLI/` (`grade match apply`)
- **CLI, Automation and undo:** Preferences outside undo and Automation. `lutty-cli grade match apply` reads `editing.shotMatch.*` as defaults when its flags are omitted. Existing saved Shot Match layers keep their recorded parameters.
- **Acceptance checks:**
  - Changing either Shot Match default updates new **Match to…** picker sessions and CLI invocations without explicit flags, while leaving existing matched shots unchanged.
  - Searching `"match"`, `"reference"` or `"skin"` in Settings or `⌘K` locates both rows.

#### UX-255 — Settings that seed new edits say so
- **Sources:** `plan96-principles` ("Nothing that changes saved edits"), `plan96-owner-decisions-1`
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) · UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style))
- **Severity:** minor · **Effort:** S
- **Experience change:**
  - Make Plan 96's render-parity guarantee visible to users on every setting whose value seeds new edits rather than altering saved ones (loudness target, Match Audio defaults, matte width and colour, default text font, freeze-frame and title durations, brush defaults, Shot Match defaults):
    1. Add an `.appliesToNewEdits` flag (plus optional owning-tab copy) on `SettingDescriptor`, rendered on the row alongside UX-122's `"Needs restart"` flag: e.g. `"Applies to new titles — existing titles keep their font."`
    2. When the user changes such a setting, show a one-time inline confirmation note under the row: `"Existing edits are unchanged. To update a file, change it in Text."` with a **Show Control** jump (UX-121).
    3. View-only settings that apply immediately (theme, tooltips, layout) carry no flag.
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsDescriptor.swift` (`SettingFlags.appliesToNewEdits`)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (tag all edit-seeding descriptors)
  - `Sources/LuttyApp/EditorControls.swift:628-705` / `LuttySettingsPanel.swift` (row flag badge and one-time inline note)
  - `Sources/LuttyCLI/` (`settings list/get/set` JSON output)
- **CLI, Automation and undo:** Metadata only; settings stay outside undo and Automation. `lutty-cli settings set` / `get` / `list` includes `"appliesTo": "new-edits"` for flagged descriptors.
- **Acceptance checks:**
  - Every edit-seeding descriptor carries `.appliesToNewEdits` and displays its `"Applies to new…"` row text before editing and the one-time inline note with **Show Control** on change.
  - `lutty-cli settings set text.title.defaultDurationSeconds 4` reports `"appliesTo": "new-edits"`.
  - Render-parity test confirms modifying every `.appliesToNewEdits` setting produces identical rendered pixels/audio for saved edits.

#### UX-256 — A Start Page choice, so launch lands predictably
- **Sources:** `plan96-owner-decisions-6` (`LibrarySnapshot.page` exists but is ignored), `plan96-settings-screen-structure` (General)
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity:** minor · **Effort:** S
- **Experience change:**
  - Resolve Plan 96 owner decision 6 with two explicit preferences in **Settings › Interface** (or **General** if that section is adopted):
    1. **Start Page** (`general.startPage`): **Media (default) · Last Used Tab · Choose…** (listing the rail tabs). Media stays the default as Lutty's import-and-catalogue front door ([67](67-media-library-and-culling-UI-NEXT.md) UX-034).
    2. **Reopen Last Folder** (`general.reopenLastFolder`, default `true`). When off, launch opens Media's empty Open Folder state.
  - **Safe exclusions:** **Record** and **Settings** are never restored as a start page, even under `Last Used Tab` (Record would reacquire capture devices unexpectedly on launch). When Record was last open, launch lands on Media and posts a quiet hint in the info area's tip slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-132): `"Record was open last time — Go › Record to return"` showing Record's tab shortcut ([57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-024).
  - Launching with a file or folder passed in (Finder Open With, CLI `open`) overrides Start Page and opens the fitting tab.
  - Both descriptors are searchable in Settings and `⌘K`.
- **Code anchors:**
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (`general.startPage`, `general.reopenLastFolder`)
  - `Sources/LuttyApp/Workspace.swift:838`, `Sources/LuttyApp/WorkspaceLoading.swift` (startup routing & `LibrarySnapshot.page`)
  - `Sources/LuttyApp/LuttySettingsPanel.swift` (Interface / General rows)
- **CLI, Automation and undo:** Preferences outside edit history and Automation. Exposed via `lutty-cli settings get|set general.startPage` and `general.reopenLastFolder`.
- **Acceptance checks:**
  - Default launch opens Media with the last folder reopened.
  - Setting `general.startPage` to `lastUsed` restores e.g. Styles or Picture on relaunch, but falls back to Media with the Record hint when Record was last active.
  - Setting `general.reopenLastFolder` to `false` opens the empty Open Folder state on relaunch.
  - Opening a file via Finder or CLI overrides `general.startPage`.

#### UX-284 — On-Device Models settings finish the job: storage, compute policy, updates
- **Sources:** `OPEN_ISSUES#on-device-ml-foundation`, `OPEN_ISSUES#shared-analysis-cache`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) · UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** minor · **Effort:** M
- **Experience change:**
  - *(Implemented together with [UX-216](#ux-216--on-device-models-performance-controls-and-update-state) as one cohesive On-Device Models view in `ModelsSettingsView.swift`.)*
  - **Storage (`settings.models.storage`):** show a combined summary row (`"Models 143 MB · Analysis cache 1.2 GB of 4 GB"`), a cache-limit picker backed by `cache.analysis.maxMB` (**1 GB · 2 GB · 4 GB (default) · 8 GB · No limit**), and an **Empty Analysis Cache…** button mirrored from the menu bar (`LuttyApp.swift:44`). Clicking **Empty Analysis Cache…** confirms before clearing because cache deletion is not undoable (UXP-7).
  - **Performance:** expose the `models.computeUnits` picker from UX-216 (**Automatic (recommended) · CPU & Neural Engine · CPU & GPU · CPU Only**), explaining automatic fallback and showing when `LUTTY_ML_COMPUTE_UNITS` overrides it, alongside Low Power Mode pause and auto-removal of older model versions.
  - **Per-model status:** each model row renders clear state — **Installed**, **Update available** (with **Update** button after a manifest bump; an older install never reports as a verification failure), or **Damaged** (with **Repair** button).
  - **Unified command:** add unbound `ShortcutAction.openModels` so the command palette (`"On-Device Models Settings"`), menu item, and `BackgroundJobsTray.swift:9` `openModels` callback share one command path.
- **Code anchors:**
  - `Sources/LuttyApp/ML/ModelsSettingsView.swift:25-120` (Storage, Performance, per-model rows)
  - `Sources/LuttyApp/LuttyApp.swift:44` (Empty Analysis Cache menu item)
  - `Sources/LuttyApp/BackgroundJobsTray.swift:9,125` (`openModels`)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift:200` (`cache.analysis.maxMB`, `models.*`)
  - `Sources/LuttyCore/Shortcuts.swift` (`ShortcutAction.openModels`)
  - `Sources/LuttyCLI/` (`models list` JSON `updateAvailable` field)
- **CLI, Automation and undo:** Registry preferences outside undo and Automation. `analysis clear`, `models fetch` and `models verify` already exist; `lutty-cli models list` adds an `updateAvailable` boolean per model. No render behaviour changes, so preview/export parity is preserved.
- **Acceptance checks:**
  - Storage displays both models and live analysis cache usage, changes `cache.analysis.maxMB` via the picker, and confirms before emptying the analysis cache.
  - `lutty-cli models list --json` includes `updateAvailable`; older installed models never fail `models verify` as damaged.
  - `ShortcutAction.openModels` opens Settings › On-Device Models from the palette, Jobs tray, and menus through one action.

### Stages (UX overhaul)

Dependencies: requires [65 UX foundations](65-ux-foundations-UI-NEXT.md) Stage 1 (glossary, copy style and tooltip duration default); feeds [93 Command Palette](93-command-palette-UI-NEXT.md) (shared search index and per-setting palette destinations) and [57 Shell & Layout](57-sections-reset-and-layout-fixes-UI-NEXT.md) (registry row for `appearance.layout.side`).

| Slice | Items | Summary | Dependencies |
|---|---|---|---|
| **U1 · Quick wins & landing** | UX-118, UX-120, UX-134 (registry row) | Land on Interface › Appearance, reorder switcher (Shortcuts last), full section names, one AI home + Models banner scoping, add `appearance.layout.side` descriptor + Settings › Interface › Layout row. | 65 Stage 1 (glossary) |
| **U2 · Generated registry screen & search** | UX-119, UX-122, UX-121, UX-255, UX-256, UX-217 | Pinned Settings search (`⌘F`, breadcrumbs, auto-expand/restore, shared `LuttyCore` matcher), 1-to-1 registry row generation, overridden dots, `"Changed only"`, `"Applies to new edits"` flags, preference home/scope link rows, Start Page and Shot Match defaults. | U1; 93 shared matcher (can land together) |
| **U3 · Privacy, resets & recovery** | UX-124, UX-125 | Privacy index section (zero-prompt live TCC read, `.usesNetwork`/`.requiresPermission` coverage test), single header ↺ reset idiom, multi-reset confirmations with `"Export First…"`, in-app Settings Export/Import with dry-run preview, Inspector link row removing self-hide trap. | U2 |
| **U4 · Shortcut editor & On-Device Models completion** | UX-123, UX-216, UX-284 | Reference-first Shortcuts (visible filter, Assigned-only default, scope badges, inline conflicts, find-by-key, Global Cues default, HTML/PDF cheat sheet); On-Device Models Storage + Performance + `updateAvailable` + `ShortcutAction.openModels`. | U2; 57 (UX-024 tab-key realignment coordinates with Shortcuts) |

### Invariants

- **No change to look and feel:** keep Lutty's existing dark surfaces, typography, `LuttyDisclosure` chrome, `LuttyWordSwitcher`, and `LuttySetting*Row` styling in both Near Black and Graphite.
- **Preview and export render identical pixels:** changing any Settings row never silently alters how a saved edit renders; edit-seeding defaults are copied into the edit when used and carry the `.appliesToNewEdits` flag.
- **Overlays never render into export:** Settings highlights, palette focus rings and mode/info overlays never appear in Save Frame or export.
- **Settings stay outside edit history:** no Settings change pushes to `EditHistory` or records into an Automation workflow.
- **Privacy defaults stay off:** on a fresh profile, every `.usesNetwork` descriptor defaults to off and browsing Settings never triggers a system permission prompt.

### Verification (UX overhaul)

#### Headless tests
- **Registry completeness & parity:** every descriptor in `SettingsRegistry.all` appears exactly once in Settings (row or link row); every `.usesNetwork` / `.requiresPermission` descriptor appears in Privacy; `appearance.layout.side`, `models.*`, `editing.shotMatch.*`, `general.startPage` and `general.reopenLastFolder` validate ranges and reject bad values in `lutty-cli settings set`.
- **Search parity:** `lutty-cli settings list --search QUERY` and the app Settings search return identical ordered setting matches via the shared `LuttyCore` matcher ([93](93-command-palette-UI-NEXT.md) UX-126).
- **Render parity:** render a saved edit, mutate every `.appliesToNewEdits` setting, re-render — pixel and audio hashes remain identical.
- **Round trip:** `settings export` → `settings reset --all` → `settings import --dry-run` / `import` restores identical overrides, including `appearance.layout.side`.
- **Shortcuts & models:** `ShortcutScope.canOverlap` conflict tests; `lutty-cli models list --json` emits `updateAvailable`; older installed models pass `models verify`.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (`tour-0.10.0`) and after for these states (covering every Settings capture requested in TRIAGE §8.3):
- `video-settings` (first open / post-Reset-UI: Interface selected, Appearance expanded, search visible, full section names)
- `video-settings-interface--expanded`, `video-settings-editing--expanded`, `video-settings-models--expanded`, `video-settings-ai--expanded`, `video-settings-privacy--expanded`, `video-settings-shortcuts--expanded` (all six sections collapsed and expanded, inspector crops at 340 pt and 378 pt)
- `video-settings-search-tooltips`, `video-settings-search-ffmpeg`, `video-settings-changed-only` (search with breadcrumbs, overridden dots, `"Changed only"` active)
- `video-settings-shortcuts-recording`, `video-settings-shortcuts-conflict`, `video-settings-shortcuts-cues-off` (recording state, inline row conflict, Global Cues off)
- `video-settings-models-repair` / `models-offline` / `models-update-available`, `video-settings-ai-offline`, `video-settings-editing-remembered-tweaks`, `video-settings-editing-place-names`
- `photo-settings` (confirm file-independence on a photo current)
- `video-settings-narrow-820x570` (minimum window size with default collapse)
- `video-settings-layout-left` (with `appearance.layout.side = left` in coordination with [57](57-sections-reset-and-layout-fixes-UI-NEXT.md))

#### Live GUI checklist (hands-on)
Includes all hands-on checks assigned to `[96]` in TRIAGE §8.4 plus the new UX overhaul flows:
- [ ] **First visit & Reset UI:** fresh profile and post-Reset-UI visits (`⌘,` and rail) open **Interface** with **Appearance** expanded; last-used section restores on return; full section names fit at 340 pt and 378 pt without clipping.
- [ ] **Settings search & Changed only:** `⌘F` focuses search; typing expands matching disclosures with breadcrumbs and clearing restores prior collapse state; `"Changed only"` appears after overriding any row and hides untouched rows; zero-match query links to Help search.
- [ ] **Settings › On-Device Models (Plan 00):** at 340 pt and 378 pt, check VoiceOver on badge, progress and buttons; real model download, cancel and resume; **Download All** plus **Cancel All** in Jobs; **Open Settings › On-Device Models** from a finished job; **Model Licences…** sheet over Settings; offline state clears when the network returns and offline retries add no Jobs rows; **Verify Installed** and **Repair** after damaging a weight; quitting during a download or `"Optimising for this Mac…"`; **Empty Analysis Cache…** confirmation on a running app; `LUTTY_ML_COMPUTE_UNITS` override notice.
- [ ] **Settings › Editing › Brushes (Plan 34):** `5%` / `75%` / `20%` defaults, header `↺` reset, search `"brush"`, live rebasing while painting.
- [ ] **Settings › Editing › Enhance & Remembered Tweaks:** Enhance header `↺` reset and step migration; Remembered Tweaks management; Shot Match defaults preselect in **Match to…** without altering existing matches.
- [ ] **Settings › Shortcuts:** shortcut recording and inline conflict resolution in the one-column list; Assigned-only default; `"Find by pressing keys"`; Global Cues off-by-default before first Record use; HTML/PDF cheat-sheet export and JSON profile round trip.
- [ ] **Settings › Privacy:** open Privacy on a fresh macOS TCC state and verify zero permission dialogs fire; live statuses update after changing a permission in System Settings; Models banner distinguishes On-Device Models from AI Generation.
- [ ] **Resets, recovery & Inspector trap:** no duplicate in-body Restore buttons; **Reset All** shortcuts confirms with `"Export First…"`; **Export Settings… / Import Settings…** shows dry-run diff and round-trips; Inspector row links to `View › Hide Inspector (⌥⌘I)` without hiding Settings; header note states changes apply immediately.
- [ ] **Registry & CLI propagation (Plan 56 / ui-foundation / Workstream E):** migration from legacy `UserDefaults`; CLI `settings set` / `reset` reflected after relaunch; header resets stay in sync with `overrides.json`; Freeze Frame menu label follows `timeline.freezeFrame.defaultSeconds`; registry-backed rows and overlay row alignment, overlay VoiceOver label and tooltip; `appearance.layout.side` swaps layout live and syncs with View menu.
