# Settings and Configuration Pass

Find the behaviour that is fixed in code but that people would reasonably want to change, and bring it to the Settings screen in an organised way. Build one registry of settings that drives the Settings screen, the CLI, the command palette and the documentation, so a setting is defined once.

It is the second closing pass, after [95 CLI parity](95-cli-parity-pass.md) and before [97 UI polish](97-ui-polish-pass-NEXT.md).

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
- **Nothing that changes saved edits.** A setting may change what a new action does. It must never change how an existing edit renders, or preview and export stop agreeing with the past. Values that affect rendering are copied into the edit when used, as plan 92 does for Personal Auto.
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
- **The command palette** ([plan 93](93-command-palette-NEXT.md)). Every setting is a searchable entry.
- **Export and import.** One JSON file of overrides, like shortcut profiles.
- **Documentation.** A generated reference table.

Only overrides are stored, so a later release can change a default for everyone who has not touched it. Existing preferences are migrated once.

## Settings screen structure

Proposed sections, replacing the current three:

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
| Keyboard | As today |
| Tools | FFmpeg paths, caches, profiling, diagnostics |
| Appearance | Theme, Art, tooltips, preview delays |
| Advanced | Tuning values most people should leave alone, behind one disclosure |

A search field filters across sections. Each section has **Restore Defaults**; each row has an inline reset, as sliders already do.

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
| `tooltips.delay` | `Double` s | `0.3` | `LuttySettings.swift:21` | `OptionTooltip.swift:132` | Yes — UI › Tooltips |
| `tooltips.duration` | `Double` s | `1.0` | `LuttySettings.swift:22` | `OptionTooltip.swift:140` | Yes — UI › Tooltips |
| `appearance` | `nearBlack` / `graphite` | `.nearBlack` | `LuttySettings.swift:26-31` | `LuttySettings.swift:242` (`LuttyTheme`) | Yes — UI › Appearance |
| `shortcuts` | `ShortcutProfile` | default profile | `LuttySettings.swift:41` | `ShortcutRouter.swift:26`, `CommandPalette.swift:456`, others | Yes — Shortcuts |
| `showArt` | `Bool` | `true` | `LuttySettings.swift:42` | `TabArtwork.swift:24` | Yes — UI › Appearance |
| `stylePreviewDelay` | `Double` s, `0...2` | `0.5` | `LuttySettings.swift:36` | `Workspace.swift:612` | Yes — Editing › Styles |
| `tooltipTimingVersion` | `Int?` | `nil` | `LuttySettings.swift:44` | itself | No (migration flag) |
| `ffmpegPath` / `ffprobePath` | `String?` | `nil` (auto) | `LuttySettings.swift:45-46` | `LuttyCore/Matroska.swift:38-39` | Yes — Editing › Media Tools |
| `collapsedSections` / `expandedSections` | `Set<String>` | `[]` | `LuttySettings.swift:48-49` | `LuttyDisclosure.swift:41`, `MediaPanel.swift:121` | No (UI state; View › Reset UI) |
| `sectionStateVersion` | `Int?` | `nil` | `LuttySettings.swift:55` | itself | No (migration flag) |
| `developerMode` | `Bool` | `false` | `LuttySettings.swift:50` | `DeveloperLabels.swift:31` | Yes — UI › Developer |
| `lookUpPlaceNames` | `Bool` | `false` | `LuttySettings.swift:57` | `Workspace.swift:1089`, `MediaPanel.swift:104` | Yes — Editing › Place Names |
| `layout` (`selector`, `gridFraction`, `lanes`, `inspector`, `arrangement`, `multiPerPage`, `overlays`) | `LayoutPreferences` | `.strip`, `0.45`, `true`, `true`, `.single`, `4`, info overlay hidden | `LuttySettings.swift:53`; `LuttyCore/LayoutPreferences.swift:112-146` | `Workspace.swift:56,1082` | Yes — UI › Layout, View menu |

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

1. **Settings that affect rendered output** (`audio.loudness.*`, `audio.match.*`, `export.matte.*`, `text.defaultFont`). The registry rule is that changing a setting never alters saved edits. Confirm that each of these is copied into the edit or job when an action runs, and say which belong in Settings and which stay inline beside the feature.
2. **Inline and hidden display preferences** (`LuttyViewerSurface`, `LuttyViewingTransform`, `rippleDelete`, `LuttyCropGuide`, `LuttyStyleAutoMethod`). Which become registry rows, which stay inline only (linked from Settings), and should the viewer surface become a visible Advanced setting?
3. **RAW preview cap.** `RawPreviewCache.isReducedPreview` (`PreviewMedia.swift:38`) compares against `GradeEngine.rawPreviewLongEdge`. If this becomes a setting, what range is allowed (for example 1200–4800), and does oversampling stay locked?
4. **Location on export.** Today choosing a High-Def preset turns location on and any other preset turns it off (`Workspace.swift:730`). Keep that, or replace it with an explicit privacy setting (default off) that presets never override?
5. **Global vs per-folder.** Folders already store `input`, `auto` and `enhance`. Add global defaults that folders override? Are sort, group and include-subfolders global, per-folder, or global with folder override?
6. **Start page.** `LibrarySnapshot.page` exists but is ignored. Always Media, remember the last page, or a choice?
7. **Custom export folder names.** The recursive scan skips `lutty export`, `export` and `export-batch` (`Media.swift:5`). If the names become settings, should custom names be skipped too?
8. **Voice Isolation quality** (`AudioVoiceIsolation.swift:65,75`). Keep the standard voice model for cross-version parity, or offer High Quality on macOS 15+ as an opt-in recorded in `AudioEdits`?
9. **Where Match Audio and Record defaults live.** Settings › Audio, inline with "remember last used", or basic in Settings and tuning in Advanced? Record waits for its UI either way.
10. **Advanced section visibility.** A disclosure in Settings, gated behind Developer mode, or CLI only in release builds?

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
