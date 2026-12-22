# Lutty seams for deep Sony A7C II support

A map of the existing code for builders. It says where each planned feature plugs in, what a newcomer would break, and which tests cover the area.

**How this was made.** Read-only study of branch `experiment/sony-a7c2` at `59dd486`. Nothing was built or run. Line numbers were checked by script against that commit. Items marked **(unverified)** are inferences or need a spike.

**Paths.** Relative to `Sources/` unless they start with `Tests/`, `Scripts/`, `Docs/` or `Package.swift`.

## At a glance

| Planned feature | Best seam | Size of change to existing code |
|---|---|---|
| S-Log3 default input | `PreviewMedia.CameraLogTags.read`, `LuttyCore/PreviewMedia.swift:254` | One branch, plus a fix at `LuttyApp/WorkspaceLoading.swift:1438` |
| Clip and maker-note metadata | `MediaMetadataReader`, `LuttyCore/MediaMetadata.swift:307` and `:359` | New optional fields, cache revision bump |
| Verified card import | New code, then `Workspace.add` (`LuttyApp/WorkspaceLoading.swift:740`) | None to the importer; files are referenced in place |
| Shot marks to Moments | `Workspace.commitMoments`, `LuttyApp/WorkspaceEditing.swift:536` | None for a single clip |
| Look to camera `.cube` | `GradeEngine.render` over an identity grid, `LuttyCore/Grade.swift:414` | New file. No `.cube` writer exists |
| Live view through the look | `GradeEngine.videoFrame` then `render`, `LuttyCore/Video.swift:54` | Change `videoFrame` from internal to `package` |
| Gyro stabilisation | `StabilisationAnalyzer.analyzeUncached` call, `LuttyCore/StabilisationAnalyzer.swift:218` | One branch and a cache-key field |
| Per-row rolling-shutter warp | Not supported today | New kernel and matching point mapping |
| Focus point in Cull | `LuttyCore/ML/Cull/CullAnalyzer.swift:402` and `:1096` | Pass a region into `analyzeStill`, bump a version |
| Camera as Record source (USB Streaming) | Nothing: it should appear as an external `AVCaptureDevice` **(unverified)** | None |
| Camera as Record source (PTP live view) | `RecordCaptureBackendFactory`, `LuttyRecord/RecordAVCaptureAdapter.swift:136` | Inject a factory, relax one permission gate |

There is no ImageCaptureCore, CoreBluetooth, IOUSB, PTP or FTP code in the repository.

---

## 1. Media import and library

### How files enter the app

All entry points are on `Workspace` in `LuttyApp/WorkspaceLoading.swift`.

| Line | Function | Notes |
|---|---|---|
| 364 | `openFolder()` | Panel |
| 372 | `openFolder(_ url: URL, completion:)` | Needs an active project. Scans off the main actor |
| 505 | `rescanFolder` | |
| 509 | `dropFiles(_:) -> Bool` | |
| 712 | `importMedia()` | Panel |
| 734 | `addAndWait(_:styleOnly:preservingOrder:) async` | **Best call after a card import or tethered arrival when you need the result** |
| 740 | `add(_ urls:replaceMedia:styleOnly:preservingOrder:prepareMedia:completion:)` | Everything funnels here |
| 764 | `addFiles` (private) | |
| 837 | `finishAdd` (private) | Sets `media`, inherited defaults, camera tags (line 884), selection, folder jobs |

- Files are **referenced where they are**. There is no copy step and no checksum anywhere in the import path.
- `add` expands a dropped folder **one level only**. Adding a card root finds nothing. `openFolder` can recurse.
- `finishAdd` strips `enhance` and `analyzeOnOpen` from inherited defaults (872–880), so adding files does not trigger folder-wide work twice.
- The Photos picker is the one copy-in precedent: `PhotosImportStore` (`LuttyCore/PhotosImportStore.swift:7`), `stage(_:) throws -> StagedFile` (29) and `publish(_:suggestedTypes:) throws -> URL` (67). It copies to a hidden `.incoming` folder and then uses `renamex_np(RENAME_EXCL)`. It checks byte count, not content.

### Media scanning

`LuttyCore/Media.swift`: `MediaFiles.limit = 5_000` (4), `scan(_:recursive:) throws -> [URL]` (7), `isMedia` (39), `input(for:)` (43, bundled sample names only).

`LuttyCore/MediaFormats.swift:165` `videoExtensions`: mp4, mov, mkv, m4v. `:166` `stillExtensions`: jpg, heic, png, tiff, arw, jpeg, heif, tif.

Traps for Sony cards:

- **`.HIF` is not recognised.** A7C II HEIF stills use that extension, so they are silently skipped. Add `"hif"` at `LuttyCore/MediaFormats.swift:167`, then check that the still decoder and thumbnail paths identify by content **(unverified)**.
- A recursive scan of a card would also list camera proxies under `M4ROOT/SUB` as separate clips. The card reader must exclude them.
- `.XML`, `.BIM` and `.THM` files are ignored. An import must carry the sidecar XML with its clip, or later metadata reads lose it.
- The scan stops silently at 5,000 files.

### Building blocks for a verified import

| Where | What | Access |
|---|---|---|
| `LuttyCore/AtomicPublication.swift:251` | `UnifyFileSystem.copyExclusively(_:expected:to:io:) -> Result<UnifyFileIdentity, UnifyErrno>` | `package` |
| `LuttyCore/AtomicPublication.swift:518` | `AtomicPublication.publishExclusively(_:movie:to:using:) throws -> UnifyExclusivePublication` | `package` |
| `LuttyCore/AtomicPublication.swift:408` | `UnifyPrivateFolder`, a staging folder that cleans up safely | `package` |
| `LuttyFoundation/VolumeSpace.swift:11`, `:27` | `isUnmountedVolumePath`, `availableBytes` | |

**Trap:** `copyExclusively` hashes and re-reads **only when the destination is a network volume** (line 274). On a local disk it verifies nothing. A "verified import" must compute its own source digest and re-read the destination. It also writes straight to the final name, so use a staged hidden file and `publishExclusively` instead.

`package` access works from a new target in this package.

### FolderWatcher

`LuttyCore/FolderWatcher.swift` (505 lines).

```swift
init(folder:includeSubfolders:debounceInterval: = .milliseconds(250), settleInterval: = .milliseconds(150),
     maxSettleChecks: = 20, initialKnownURLs:onNewFiles: @escaping @Sendable ([URL]) -> Void)   // :70
func start() -> Bool   // :103
func stop()            // :194
func markKnown(_:)     // :229
```

- **Settling** (`evaluatePendingCandidates`, 370–469): a file is ready when two polls at least 150 ms apart return the same `UnifyFileFingerprint`. Zero-byte or unreadable files are dropped after 20 checks, about 3 seconds.
- **This does not prove a file is complete.** A Wi-Fi transfer that pauses longer than the settle interval is reported early, and a reported path is never reported again. Any receiver must write to a hidden temporary name and rename when done. Hidden files are skipped (269).
- **It only runs when Analyse on Open is on.** The app side is `LuttyApp/WorkspaceFolderAnalyze.swift`: `folderAnalyzeSetting` (70), `scheduleFolderAnalyze(urls:)` (100), `updateFolderWatcher()` (155), `handleWatchedFolderNewFiles` (195). Without that setting there is no watcher, and it is off during capture sessions.
- New files go to `add(arrivals, replaceMedia: false, preservingOrder: true)` (204), which keeps the selection and playhead.

**Advice:** a tether or wireless session knows exactly when a file lands, so it should call `addAndWait` itself. If the watcher also sees the file there is no duplicate, because `handleWatchedFolderNewFiles` skips files already in `media`.

### LibraryStore

- `LuttyProject/LibraryStore.swift` is an actor over `~/Library/Application Support/Lutty/library.sqlite`: `loadGlobalState` (44), `loadFolder` (48), `loadFiles` (52), `saveMutations` (72), `remapFilePaths` (98).
- `LuttyProject/LibraryModels.swift`: `LibraryCapability` (93), `LibraryPathKey` (146), `FolderSettings` (187), `MomentRecord` (470), `LibraryMutationBatch` (840) with `setEdit` (956), `setMoments` (980), `setMark` (1004), `setInheritedDefaults` (1026), `setFolderDefaults` (1055).
- The app never writes directly. It adds to `pendingLibraryMutations` and calls `scheduleLibraryWrite()`.
- Older builds refuse data they do not understand through `LibraryCapability.required(for:)` (116). New persisted edit fields need a new capability string.

### Proxies, versions, tags and ratings

- **Proxies: none for media.** Previews are memory and disk image caches (`PreviewCache`, `RawPreviewCache`), and `PreviewMedia.poster(from:longEdge:)` (`LuttyCore/PreviewMedia.swift:327`).
- **RAW+JPEG stacking: does not exist.** `MediaVersions.candidates(_:) -> [Stack]` (`LuttyCore/MediaVersions.swift:117`) stacks **videos only**, by capture date with a real UTC offset, make, model and duration. RAW and JPEG of one shot appear as two files. A pairing feature needs its own rule (same folder, same stem, same capture time) and touches Cull too.
- **Tags and star ratings: do not exist.** There is only `MediaMark` with `unmarked`, `pick` and `reject` (`LuttyCore/PortableEditRecipe.swift:36`). In-camera ratings can only become picks unless a ratings model is added.
- Marks go through `markMedia(_:urls:)` (`LuttyApp/WorkspaceMarks.swift:68`) and `applyMarkChanges(_:label:coalescingKey:)` (79). They are undoable and deliberately not recorded by Automation.

### Metadata: read, cache, display

- `MediaMetadata` (`LuttyCore/MediaMetadata.swift:6`) is `Codable`. Setters are internal, so **new fields must be filled inside LuttyCore**. Existing fields include `captureDate`, `utcOffsetSeconds`, `frameRate`, `transfer`, `make` and `model`. There is no lens, ISO, shutter, picture profile or maker-note field.
- `MediaMetadataReader`: `read(_:timeout:)` (62), `readCatalog` (154), `catalogKeys` (226), `readStill` (307), `readVideo` (348, 359).
- Sony clips usually show **no make or model** because `readVideo` looks only at QuickTime identifiers (377–378). This also blocks version stacking and camera grouping, both of which need them.
- The cache key uses feature `media.metadata` and a revision string (`rev1`) in `catalogKeys`. **Bump the revision when the derivation changes.** The key depends on the media file only, so an XML sidecar that arrives later does not refresh it.
- Display: `splitRows` and `rows` in `LuttyApp/MediaInfoSection.swift:234` and `:308`.

### CLI workspace

- `WorkspaceState` (`LuttyCLI/Workspace.swift:120`) holds `cameraLogTags` (126) and `momentsByFile` (138). Mutators: `setMoments` (366), `setMark` (383), `open` (432), `add` (441). `WorkspaceLock` (612) serialises access.
- `changeMedia()` (`LuttyCLI/WorkspaceOperation+Media.swift:307`) handles `media open`, `add` and `drop`, then refreshes camera tags (323).
- `mediaInfo` (5) and `mediaList` (22) print metadata. New metadata fields surface here.

### Tests

`Tests/LuttyCoreTests/`: `FolderAnalysisTests` (watcher), `StoragePublicationTests`, `PhotosImportTests`, `MediaMetadataTests`, `MediaGroupingTests`, `MediaVersionsTests`, `MediaVersionBrowsingTests`, `MediaMarkHistoryTests`. `Tests/LuttyProjectTests/`: `LibraryStoreTests`, `ProjectPackageStoreTests`. `Tests/LuttyFoundationTests/`: `VolumeSpaceTests`.

---

## 2. Input profile defaults

### Types

- `InputProfile` (`LuttyCore/Grade.swift:7`): `display`, `hlg`, `pq`, `slog3Cine`, `slog3Gamut3`, `appleLog`, `cameraRaw`. `isLog` (28), `supported(for:)` (54).
- `LogRendering` (`LuttyCore/Grade.swift:62`).
- The name "Decision" is the CLI's saved per-file edit. `Decision(file:)` takes its default input at `LuttyCLI/Workspace.swift:39`.

### Precedence

`PreviewMedia.defaultInput(for:inherited:detected:) -> InputProfile` (`LuttyCore/PreviewMedia.swift:144`):

1. A saved decision for the file. This is resolved earlier, by the caller.
2. The inherited input or folder default. **An explicit Display counts and wins over a tag.**
3. The camera tag from `CameraLogTags`.
4. Bundled sample file names.

Stills never become log. They use the inherited input or Display.

### CameraLogTags

`LuttyCore/PreviewMedia.swift:160`, a lock-protected singleton shared by app and CLI.

| Line | Member |
|---|---|
| 165 | `struct Record: Codable { profile: InputProfile?; revision: UnifyFileFingerprint? }` |
| 184 | `profile(for:) -> InputProfile??` (outer nil: not inspected; inner nil: no tag) |
| 195 | `record(_ profile:for:revision:) -> Bool` |
| 210 | `record(_ descriptions: [CMFormatDescription], for:revision:) -> InputProfile?` |
| 218 | `seed(_:for:)` |
| 229, 236 | `inspect(_:) async` for one or many files |
| 254 | `read(_:beforeRead:)` (private) |

Today the only detection is Apple Log: `GradeEngine.detectedLogProfile` (`LuttyCore/HDRColor.swift:107`, `:112`). The comment at line 106 says Sony S-Log3 is not tagged in the file. That is true of the format description, not of Sony's XML or in-file metadata.

### Exactly where S-Log3 / S-Gamut3.Cine detection plugs in

Three edits, all needed:

1. **`CameraLogTags.read`, `LuttyCore/PreviewMedia.swift:276–283`.** When `detectedLogProfile(track)` returns nil, ask the Sony reader. One change here reaches the viewer, export, batch, Unify, workflows, Cull, Moments, folder analysis and every CLI command.
2. **`adoptTaggedLogInput`, `LuttyApp/WorkspaceLoading.swift:1438`.** When the viewer opens a clip it calls `record(descriptions, for:)` at line 1440. For a Sony clip that records **nil and erases the tag found in step 1**. The input would flip to Display as the clip opens. Merge instead: do not let "no Apple Log tag" overwrite a known profile, or call the shared detector.
3. **The early return at `LuttyCore/PreviewMedia.swift:270`.** A record with a matching file revision is trusted for ever. CLI workspaces persist these records (`cameraLogTags`), so clips inspected before this feature, or before their XML arrived, stay undetected. Add a detector version (and, if the sidecar is used, its fingerprint) to `Record` as optional fields, and treat a missing version as stale.

The Sony reader must live in LuttyCore, because `CameraLogTags` cannot call upwards.

App helpers that already do the right thing: `inheritedInput(for:)`, `inputFollowsCameraTag`, `inspectCameraTags(_:refresh:)`, `whenCameraTagsKnown` and `cameraTagsChanged` (`LuttyApp/WorkspaceCameraTags.swift:13`, `:22`, `:37`, `:49`, `:60`). Grade lookup: `resolvedGrade(for:includingSelection:)` (`LuttyApp/WorkspaceLibrary.swift:687`), `folderDefaultGrade` (703), `savedGrade` (717). CLI: `refreshCameraLogTags()` (`LuttyCLI/CameraTagIngest.swift:25`) and `CameraTagIngest.prepare` (42).

### Invariants

- A default is not an edit. It adds no undo step, saved decision or Automation step.
- A tag never changes a clip the user has edited or a folder with an explicit default.
- `profile(for:)` and `defaultInput` never touch the disk. They run on the main actor.
- Tag reads run one file at a time, because parallel AVFoundation reads can stall. Keep the Sony read bounded: header and index only, not the whole file.
- The cache holds 2,048 records, first in first out.
- S-Log3 colour is computed on camera code values. `usesSonyCodeValues` (`LuttyCore/HDRColor.swift:77`) turns on the range fix in `videoFrame`. Setting the wrong Sony gamut is a visible colour error, so detect S-Gamut3 and S-Gamut3.Cine separately, and leave S-Log2 and other profiles undetected.

### Tests

`Tests/LuttyCoreTests/CameraLogDefaultsTests` (main one; runs in the serial phase), `PreviewAppTests`; `Tests/LuttyWorkflowTests/ColourPipelineTests`; `Tests/LuttyGenerationTests/ViewerParityTests`. Add a case for each of the three edits.

---

## 3. Looks

### Representation

`Grade` (`LuttyCore/Grade.swift:186`) is the whole edit. Its colour parts are `input`, `rendering`, `technicalLook`, `autoMode`, `autoAdjustment`, `autoBias`, `shotMatch`, `look: Cube?`, `strength`, `picture`, `styleLayers` and `layerStyles`. Its other parts are crop, geometry, stabilisation, text, timeline, audio and so on. The saved form is `PortableEditRecipe` (`LuttyCore/PortableEditRecipe.swift:42`).

`Cube` (`LuttyCore/StyleLUT.swift:74`) is a chain of operations (164), not a plain table. Key members: `load(file:library:)` (213), `init(file:library:)` (221), `evaluate` (408), `apply(to:strength:)` (426). `StyleTable` (516) is the raw table, with red varying fastest.

### Can a `.cube` be baked today?

**No.** There is a `.cube` reader but no writer, and no code that flattens a grade. The nearest helper is `PresetMath.bake3D(dimension: = 33, _:)` (`LuttyCore/StylePresetMath.swift:48`), which bakes a CPU closure.

Recommended approach, in a new `LuttyCore/LookBake.swift`:

1. Build an N³ `CIImage` of S-Log3 code values from float data, tagged `GradeEngine.rec709` so Core Image does not convert it. This matches what `videoFrame` produces at `LuttyCore/Video.swift:76–82`.
2. Copy the grade and strip everything that cannot be baked. Return the list of what was stripped so the UI and CLI can say so.
3. Call `GradeEngine.render(_:with:includeText: false)` and read back 32-bit float.
4. Write the `.cube` atomically, with clamping and the title Sony needs.

Rendering through the real engine keeps one source of colour truth. Lay the grid out so no spatial filter can mix neighbours, and add one test that compares baked output with a direct render within a stated tolerance.

### Colour path from S-Log3 to display

`GradeEngine.render` (`LuttyCore/Grade.swift:414`) calls `renderPicture` (715), which calls `renderPreStyleStage` (525).

1. `SonyColor.decode`: S-Log3 code to linear (`LuttyCore/StyleKernels.swift:6`). Gamut matrix to Rec.709 (`toRec709`, 33).
2. `GamutCompression` (44).
3. `SceneRendering` (87) and `SceneDevelopment` (194): exposure, white balance, auto terms and tone curve. `SceneDevelopment.reference` (286) is a CPU version to test against. GPU entry points are `normalize` (335), `sceneInput` (348) and `renderScene` (360).
4. Rec.709 display values. Looks and picture controls work on these.

A technical (input) LUT **replaces** steps 1–3.

### What can and cannot be baked

| Bakeable: a pure colour function | Not bakeable |
|---|---|
| Exposure, warmth, tint, contrast, brilliance, black point, highlights, shadows, saturation, vibrance | Noise reduction, definition, sharpness, temporal noise reduction, motion blur, vignette, depth |
| Tonal RGB (`LuttyCore/TonalRGB.swift:218`) | Texture, glow, halation, grain (`LuttyCore/StyleTexture.swift:99`, `:240`) |
| Creative looks (`LuttyCore/CreativeLooks.swift:60`), table LUTs, slider presets | Lens corrections, crop, geometry, stabilisation, motion, video effects, retouch, text |
| Whole-frame style layers, including blend modes | Layers with a mask or time range, smart masks |
| A technical LUT | Per-shot grades |
| A frozen `AutoAdjustment` | Auto, unless frozen first |

**Trap: Auto is on by default for log clips.** `AutoMode.folderDefault` resolves to Auto for log video and ARW (`LuttyCore/StyleAuto.swift:23`). The adjustment is measured from each clip's own pixels, so "the look" a user sees on one clip includes a correction made for that clip. The render only applies Auto when `grade.autoAdjustment` is set (`LuttyCore/Grade.swift:544`), so a careless bake would silently lose it. Choose one: bake with Auto off (the right default for a reusable camera LUT), or offer to freeze the current clip's correction. Shot Match has the same problem.

### Rendering a live-view frame

```swift
// LuttyCore/Video.swift:54 — internal today; make it `package`
func videoFrame(_ pixels: CVPixelBuffer, orientation: CGAffineTransform, input: InputProfile) -> CIImage
// LuttyCore/Grade.swift:414
public func render(_ image: CIImage, with grade: Grade, at: Double? = nil, includeText: Bool = true, ...) -> CIImage
```

Then `engine.context.render(_:to:bounds:colorSpace:)` into an IOSurface-backed buffer. Reuse one `GradeEngine`; its context settings are at `LuttyCore/Grade.swift:365`.

PTP live view is JPEG. Decode with `CIImage(data:)` and use `.display`. If the camera sends S-Log3 codes without its own display assist, force `[.colorSpace: GradeEngine.rec709]` and use `.slog3Cine`. Which one the camera sends must be tested on hardware **(unverified)**. Rendering a log look over an already display-rendered image would double the transform.

**Cost: an estimate, not a measurement.** At about 1024×680, the graph should take a few milliseconds of GPU time, and JPEG decode and USB transfer will probably dominate. The nearest evidence is a composite playback benchmark that held 30 fps at 1080p and 4K with three or four sources, in `Docs/OPEN_ISSUES.md:490`. Strip spatial effects from the live grade, or pre-bake the look to a `Cube` once per change for a predictable cost. The baker gives you that for free. Never call Auto analysis per frame.

### Tests

`Tests/LuttyCoreTests/`: `LUTImportTests`, `LUTModelTests`, `CreativeLookTests`, `GradeTests`, `StyleReloadTests`, `PresetColourSemanticsTests`. `Tests/LuttyWorkflowTests/ColourPipelineTests`.

---

## 4. Stabilisation

### Data model (`LuttyCore/Stabilisation.swift`)

- `StabilisationSettings` (9): persisted. Fields: enabled, mode (smooth or tripod), strength, max zoom, framing, rolling shutter, tripod reference. New fields need `decodeIfPresent` and conditional encoding.
- `StabilisationMotionTrack` (185): cached, never saved in projects. Its initialiser (330) takes `sourceDimensions`, `sourceDuration`, `frameTimestamps`, `deltas`, `shearSlopes`, `sceneCuts` and `reliableFrameRatio`.
- `FrameMotionDelta` (222): build it with `fromHomography(_:sourceDimensions:confidence:isTranslationalFallback:isSceneCut:)` (293). `Delta[i]` maps frame i−1 to frame i.
- `StabilisationSolution` (366): `warp(atSourceTime:)` (442). Transient, cleared from undo, recipes and workflows.

**Coordinates:** oriented, clean-aperture source pixels, origin at lower left, y up. Sony gyro axes, sensor readout direction and the clip's rotation flag must all be converted to this first.

### Algorithm

1. `StabilisationAnalyzer` (`LuttyCore/StabilisationAnalyzer.swift:17`) registers neighbouring frames with Vision at 640 px (`registerPair`, 608) and can estimate shear from strips (`measureRollingShutterShear`, 708).
2. `StabilisationSolver.solve(track:settings:grade:timeMap:sourceExtent:)` (`LuttyCore/StabilisationSolver.swift:12`) is pure maths and takes milliseconds. It splits at cuts (138), smooths each segment (271) and works out the zoom needed to hide edges (`BoundaryProbe`, 639).
3. The result is one homography, one shear value and one zoom per frame.

### Where gyro plugs in

**At the call to `Self.analyzeUncached`, `LuttyCore/StabilisationAnalyzer.swift:218`** (defined at 372). If the clip has usable gyro data, build a `StabilisationMotionTrack` from it and return that. For a rotation R between frames and intrinsics K, the delta is K·R·K⁻¹.

Every consumer uses `StabilisationAnalyzer.shared` or its task-local `override` (19), so the viewer, export, Auto and the CLI all follow. Consumers: `LuttyApp/WorkspaceStabilisation.swift:745`, `:785`, `:875`; `LuttyCore/ProductionExport.swift:728`, `:1321`; `LuttyCLI/StabilisationCommands.swift:31`.

Things to get right:

- **Cache keys.** `CacheParameters` (42) and `cacheKey` (265, 299) must include the motion source. Otherwise an old Vision track is returned for a gyro clip. `cachedTrack` (132) probes the same keys and needs the same change.
- **Smooth mode ignores perspective.** The solver uses only shift, rotation and scale (`LuttyCore/StabilisationSolver.swift:324–332`). Full matrices are used only in Tripod (337). Yaw and pitch therefore become plain shifts, and most of the benefit of gyro is lost at wide angles. Real 3D smoothing needs a new solver path that smooths orientation and outputs full homographies. The warp type already accepts them.
- **Lens data.** K needs focal length in pixels for the recorded crop: Super 35, Active SteadyShot, 4K60 crop, clear image zoom. Without it, fall back to Vision.
- **In-body stabilisation.** The sensor moves while the gyro records body motion. If the clip was shot with SteadyShot on, gyro alone will over-correct **(unverified; depends on what the metadata includes)**. Detect this and fall back.
- **Time alignment.** Track timestamps are source presentation times. Gyro samples need mapping to mid-exposure.

### Can the renderer apply a per-row warp?

**No.** `StabilisationFrameWarp` (`LuttyCore/FrameTransformStack.swift:7`) carries one homography and one `rollingShutterShear`. The shear is folded into a single 3×3 matrix. Both kernels, `stabiliseKernel` (767) and `combinedWarpKernel` (781), take only three matrix rows.

A true per-row correction needs:

- a per-row table (for example a 1×N float image) read by **both** kernels;
- matching changes to `sourceToStabilised` (230), `stabilisedToSource` (252) and `checkedStabilisedToSource` (435), because masks, retouch, depth and text map points through them;
- a correct region-of-interest callback, and the solver's edge probe;
- the fallback path in `applyStabilisation` (460).

Ship gyro as per-frame transforms plus the existing shear value first. Treat per-row warp as a separate change.

Preview and export both use `renderPicture` (`LuttyCore/Grade.swift:791`). Keep it that way.

### Tests

`Tests/LuttyWorkflowTests/StabilisationTests` (serial), `Tests/LuttyCoreTests/FrameTransformStackTests`, `GeometryTests`. Gyro maths can be tested with synthetic rotations and no video.

---

## 5. Moments and Cull

### Moments model (`LuttyCore/Moments/Moment.swift`)

- `Moment` (5). Origin: auto, user, trim. State: suggested, kept, dismissed. Reason (14): speech, laughter, shout, motion, subject, faces, trim, manual.
- `init(...) throws` (28): start ≥ 0, start ≤ time < end, score 0–1, all in **source** time.
- `Moment.manual(...)` (101) takes **edited** time. Do not use it for shot marks, which are in source time.
- `ClipMoments` (167): `upsert(_:) throws` (178) rejects suggested moments. `resolve(committed:suggested:)` (206).

### Inserting shot marks

One clip:

```swift
var next = workspace.clipMoments(for: url)               // LuttyApp/WorkspaceLibrary.swift:788
try next.upsert(Moment(id: stableID, sourceTime: t, sourceStart: a, sourceEnd: b,
                       origin: .user, score: 1, reasons: [.manual], state: .kept, label: "Shot Mark 1"))
workspace.commitMoments(next, for: url, label: "Import Shot Marks")   // LuttyApp/WorkspaceEditing.swift:536
```

That gives undo, Automation capture, the library write and the UI refresh.

Many clips in one undo step: build an array of `EditHistoryChange(media:before:after:beforeMoments:afterMoments:)` (`LuttyCore/EditHistory.swift:16`) with `before == after`, and call `applyGradeChanges(_:grades: [:], label:scope: .timeline, moments:)` (`LuttyApp/WorkspaceEditing.swift:501`).

Traps:

- **Derive the ID from the file and mark time.** Otherwise reading a clip twice duplicates its marks, and dismissed marks come back.
- **Do not add a new `Origin` or `Reason` case lightly.** They are strict string enums. An older build cannot decode a library containing an unknown case. Use `.user` and `.manual` with a label.
- **Decide whether shot marks are defaults or edits.** If they appear on import without the user asking, they should not add undo steps. The cleaner reading is an explicit "Import Shot Marks" command, or suggestions the user keeps.
- **Automation replays absolute times.** Capture (`LuttyCore/Moments/MomentAutomation.swift:123`) records the moments themselves, so replaying on another clip adds the first clip's times. To mean "import this clip's own marks", add a case to `AutomationWorkflow.MomentsAction` (`LuttyWorkflow/AutomationWorkflow.swift:40`), raise `currentVersion` (38, now 19), and record it with `captureMomentsAction` (`LuttyApp/AutomationWorkspace.swift:594`). Use `recordAutomation: false` on the underlying change.

CLI: `LuttyCLI/MomentCommands.swift:32`. A new mutating command must be listed in `LuttyCLI/WorkspaceHistory.swift:574`, or CLI undo ignores it.

### Focus point in Cull

- `CullAnalyzer.analyzeStill(_:captureDate:engine:)` (`LuttyCore/ML/Cull/CullAnalyzer.swift:684`) has the file URL but passes only pixels to `analyzeCGImageSync` (708). Read the focus point here and pass it down.
- Sharpness is mixed at 1096–1102: 70% face and 30% frame, or frame only. **Add the focus area here** when there is no face, or when the focus point is off the face. `regionSharpness` (1892) measures a region.
- `preferredSharpnessROI(for:)` (402) picks the 1:1 crop for burst tie-breaks. It returns nil, meaning centre, when there is no face. Using the focus point there is the smallest useful change.
- Scoring: `CullScoring` (`LuttyCore/ML/Cull/CullMetrics.swift:254`), `isBlurry` (348), `compositeScore` (561).

Traps: any score change must raise `CullAnalysis.currentVersion` (95, now 2), which is part of the cache key. New stored fields must be optional. Regions use Vision coordinates, normalised with origin at **lower left**. Sony's point is top left in sensor orientation, so apply the EXIF orientation too.

### Tests

`Tests/LuttyCoreTests/`: `ClipMomentsTests`, `MomentDetectorTests`, `MomentAnalyzerMediaTests`, `EditHistoryTests`, `BatchCullingTests`, `CullBrowsingTests`. `Tests/LuttyWorkflowTests/MomentAutomationTests`.

---

## 6. Record and Stream

### Discovery and formats (`LuttyRecord/RecordCaptureDevices.swift`)

- `RecordCaptureDeviceDescriptor` (94), protocol `RecordCaptureDeviceDiscovering { func devices(for:) }` (161), `SystemRecordCaptureDeviceDiscovery` (379).
- Format choice: `RecordCameraFormatScorer.selectBestNativeFormat` (225) and `selectBestMatchingFormat`.
- The app hard-codes the system discovery at `LuttyApp/Record/RecordWorkspace.swift:1189` and refreshes at 3165. The CLI creates its own in `LuttyCLI/RecordCommands.swift:49`.

**Camera as a webcam:** in USB Streaming mode the A7C II is a standard USB video and audio device, so it should appear with no new code. Check this on hardware first. It may remove the need for a second source type.

### A source that is not an `AVCaptureDevice`

```swift
// LuttyRecord/RecordAVCaptureAdapter.swift
public enum RecordCaptureStreamEvent                       // :100  .videoFrame(pixelBuffer:presentationTime:duration:clockMapper:), .audioBuffer, .fault
public protocol RecordCaptureStreamBackend: AnyObject, Sendable   // :120  prepare(onEvent:), start(), stop()
public protocol RecordCaptureBackendFactory: Sendable      // :136  makeCameraBackend(deviceID:config:), makeMicrophoneBackend
```

`RecordLiveCaptureCoordinator.init(avBackendFactory:...)` (`LuttyRecord/RecordLiveCaptureCoordinator.swift:238`) already accepts a factory. Steps:

1. Write a factory that handles IDs with a prefix such as `sony-ptp:` and passes all others to `SystemRecordCaptureBackendFactory` (149).
2. Pass it at `LuttyApp/Record/RecordWorkspace.swift:4033` and in the CLI's `executeLiveCapture` (`LuttyCLI/RecordCommands.swift:249`).
3. Append the device to the discovery results.
4. Relax the permission gate. `start` (410) requires AVFoundation camera permission for any camera stream (425–435), even one that never touches AVFoundation. `RecordMonitorInput.cameraAuthorized` in `refreshMonitors()` (`LuttyApp/Record/RecordWorkspace.swift:3477`) has the same assumption.
5. Provide presentation times on the host clock, and copy or retain buffers safely.

PTP live view is low resolution. It suits framing, not recording.

### Live look preview

Today **no look is applied anywhere in Record or Stream**.

- `RecordCameraPreview` (`LuttyRecordCaptureUI/RecordCameraPreview.swift:17`) shows a raw `AVCaptureVideoPreviewLayer`. `start(deviceID:)` (118) accepts only an `AVCaptureDevice` ID. `setFrameTap(_:)` (107) delivers pixel buffers.
- `LiveCompositor` (`LuttyRecordCaptureUI/LiveCompositor.swift:52`) is the better base. `ingestCameraPixelBuffer(_:)` (761) accepts buffers from any thread and any source. `LiveCompositorSurfaceView` (1187) displays the result.
- To add a look: put a prepared grade in `RenderConfiguration` (54), and in `buildSlotImages` (1024) replace `normalizedImage` (1123) for the camera with `videoFrame` + `render`.

Decide whether the look is preview-only or burned into recordings. Recording must stay clean by default, with the look saved as an edit.

### Tests

`Tests/LuttyRecordTests/`: `RecordAVCaptureAdapterTests`, `RecordLiveCaptureSyncTests` (both use fake factories; copy these), `RecordPlanTests`, `QuickCaptureTests`, `RecordMonitorPolicyTests`, `StreamTests`. `LiveCompositor` and system discovery have no direct tests.

---

## 7. App structure

### Pages

`enum Page` (`LuttyApp/Page.swift:12`) has many exhaustive switches in one file: `railPage` (35), labels, icon, detail, keywords, `automationName` (363), `goMenuGroups` (379), shortcut and rail accent (419). The compiler finds those.

**The compiler does not find these:**

- `WorkspaceSurface.stagePages` and `allPages` (`LuttyCore/WorkspaceSurface.swift:17`, `:26`)
- `goMenuGroups`
- `ProjectTab` (`LuttyProject/ProjectTabPolicy.swift:15`) and `defaultTabs(for:)` (147)
- `PREFIXES` in `Scripts/lutty_dev/checks/section_inventory.py:29`
- `ViewState.pages` in the CLI (`LuttyCLI/Workspace.swift:235`)
- `Tests/LuttyCoreTests/WorkspaceStageTests.swift:11`, which asserts exactly 17 pages, plus lists in `InteractionReducerTests`, `LayoutPreferencesTests` and `EditorJobPoliciesTests` (all LuttyCoreTests), `PreviewLayoutTests` (LuttyTimelineTests), `WorkspaceNavigationReducerTests` (LuttyUnifyTests) and `ProjectModelAndExportTests` (LuttyProjectTests)

Views: `editorControls` (`LuttyApp/WorkspaceView.swift:493`) picks the inspector. `WorkspaceColumnHost` (916) picks the stage. Header word switchers such as Media | Cull and Capture | Stream are in `LuttyApp/TabArtwork.swift:67`, `:76`, `:336`.

### Smallest clean way to add a Camera surface

**Do not put it under Record.** Record tabs are hidden in Photo & Video and Reel projects: `recordCapture` appears only in Composite projects and `recordStream` only in Stream projects (`LuttyProject/ProjectTabPolicy.swift:147–160`). Import and tethering are needed exactly where Record is missing. Adding a `RecordSection` case (`LuttyCore/WorkspaceSurface.swift:186`) also touches about 33 files.

**Phase 1: a section in Media.** Add a "Camera" disclosure to `LuttyApp/MediaPanel.swift` (follow `cullSection`, 173), registered as `media.camera`. Import from card, read shot marks and connection state live here. It needs no page, policy or tab change.

**Phase 2: a Camera page, only when tethering and live view need a full stage.** Add `Page.camera` as a third word beside Media | Cull with `railPage == .media`, its own stage and inspector, and `ProjectTab.camera` in the Photo & Video, Reel and Composite defaults.

The inspector pattern to copy is `LuttyApp/Record/RecordPanel.swift`: one `PrimaryActionHeader` with a blocked reason, then disclosures.

### Registering a section

`LuttyApp/LuttySectionRegistry.swift`: scope (30), entry (51), `entries` (150), the Media list (154), `page(for:)` (467), `startingSectionIDs` (500).

- Every `LuttyDisclosure(_:id:...)` (`LuttyApp/LuttyDisclosure.swift:350`) must be registered with the same ID and level. IDs never change once shipped.
- Top-level views in a panel must be sections, or carry the comment `// section-inventory: header`.

### Palette, settings and shortcuts

- **Palette:** a case in `PaletteDestination` (`LuttyCore/PaletteDestination.swift:2`), then its section in `LuttyApp/PaletteJump.swift:10` and `:50`. Control entries: `LuttyCore/Interaction/PaletteCatalog.swift:218`. Help topics: `LuttyCore/PaletteIndex.swift:17`. `Tests/LuttyCoreTests/PaletteIndexTests` rejects duplicate titles, aliases and synonyms.
- **Settings:** a `SettingDescriptor` (`LuttySettings/SettingsDescriptor.swift:295`) in `SettingsRegistry.all` (`LuttySettings/SettingsRegistry.swift:6`) gives the CLI `settings` commands, palette and settings search. `uiSectionID(forKey:)` (947) maps the key to one of six UI tabs, a number the design guide fixes. Add a `camera.` rule there; wireless receiver settings belong in Privacy. An app row also needs a published property in `LuttyApp/LuttySettings.swift` and a row in a settings section. Test: `Tests/LuttyUnifyTests/SettingsRegistryTests`, plus a count in `Scripts/cli_tests/test_contract.py`.
- **Shortcuts:** `ShortcutAction` (`LuttyCore/Shortcuts.swift:113`), with `group` (200), title, scope and default key. Handlers: `performShortcut` (`LuttyApp/WorkspaceShortcuts.swift:594`). Each case needs a `shortcutAction` entry in `Tests/Resources/cli-parity.json`. Test: `Tests/LuttyUnifyTests/ShortcutTests`.

### Background jobs

`LuttyAppServices/BackgroundJobs.swift`: `Kind` (128), `start(...) -> UUID` (522), `startDelayed(after:...)` (596). Use `startDelayed` with kind `.media` for imports. It hides jobs that finish quickly, and it gives progress, cancel and pause. A long-lived tether session should follow `.recording`, which runs until stopped. A good example with cancellation is `LuttyApp/WorkspaceStabilisation.swift:814–897`.

### Design rules most likely to be broken

One solid primary button per pane. No 1-point outlines. Theme colours and radii only. Spacing of 4, 8, 12 or 16–20. Labels must fit at 368 points wide. Numbers use `.monospacedDigit()`. Warnings are dismissable banners. See `Docs/DESIGN-GUIDE.md`.

---

## 8. CLI

### Declaring a family

1. New file `LuttyCLI/CameraCommands.swift`, following `LuttyCLI/FrameHelp.swift:5` (declarations and help) and `LuttyCLI/FrameCommands.swift:11` (`run`).
2. `Command.all` (`LuttyCLI/Contract.swift:45`) starts `FrameCommands.commands + [`. Add `CameraCommands.commands +`. This is a one-line edit.
3. Dispatch in `LuttyCLI/LuttyCLI.swift`, beside `record ` (210).
4. Project mode in `LuttyCLI/ProjectWorkspaceBridge.swift`, beside `record ` (707). Device commands need no workspace. Commands that add media use `runWithTempWorkspace(..., mutating: true)`.
5. Classify mutating commands in `LuttyCLI/WorkspaceHistory.swift:566–576`, or they are not undoable.

`Command.init(_ usage:_ arguments:values:flags:repeatable:status:nameWords:)` (4–22). Undeclared options are rejected. `status: "ready"` appears in `capabilities` (`LuttyCLI/LuttyCLI.swift:58`).

### Output and long-running work

- One JSON object per run: `{"ok", "result" | "error", "version": 1}` from `emit` (128). **There is no streaming output.** Tether progress needs either a final summary or a new, agreed event format. Agree this before building.
- Copy `recordRun` (`LuttyCLI/RecordCommands.swift:240`) and `executeLiveCapture` (249) for sessions. It handles Ctrl-C and SIGTERM with dispatch sources (297–323), supports `--duration`, and returns a valid result after a clean stop.
- **Never hold `WorkspaceLock` during device or network work.** Do the slow work first, then lock and commit. The pattern is in `LuttyCLI/LuttyCLI.swift:349–365`.
- Errors: `CLIError.usage` exits 2, `.pending` exits 3, `.failed(code, message)` exits 1.

### Parity

`Tests/Resources/cli-parity.json` has 497 entries and 322 commands. (`AGENTS.md` still says 318.) A new command must appear in all three: `capabilities`, this file's `commands`, and `Docs/CLI.md`. New shortcuts, workspace methods, edit fields and Automation steps need entries too. Checked by `Tests/LuttyWorkflowTests/CLIParityTests` and `cli_parity` in `Scripts/cli_tests/test_contract.py`.

Subagents do not edit docs, so **a builder's new command fails strict parity until the coordinator edits `Docs/CLI.md`**. Plan for that.

### Scenarios to extend

Add `Scripts/cli_tests/test_camera.py` and import it in `Scripts/cli_tests/__init__.py`. Decorate with `@scenario(name=, tier=, needs_samples=, needs_ffmpeg=, tags=)`. Suggested cases:

- import from a synthetic card folder: verify, skip duplicates, resume, exclude proxies;
- S-Log3 default from a fixture XML, a folder default overriding it, and an old record being re-read;
- look export to `.cube`, read back by the existing reader;
- shot marks add, undo, and a second import with no duplicates.

Use the `full` tier. `Scripts/cli_tests/test_harness_meta.py` limits smoke to 10–16 scenarios, and 14 are registered now (`AGENTS.md` still says 13), so there is room for two. Also extend `test_media.py`, `test_contract.py` and `test_record_composite.py`.

---

## 9. Conventions

### Commit, undo and Automation

- Go through `applyGradeChanges`, `commitMoments` or `applyMarkChanges`. Never assign to `decisions` directly.
- Edits are undoable, recorded by Automation and available in the CLI. Imports, detected defaults and Record setup are not edits.
- Preview and export must produce the same pixels.
- Owner decisions go in `DECISIONS.md`, in the same commit as the work. Only the coordinator commits and edits docs.

### Static checks (`Scripts/dev check`, code in `Scripts/lutty_dev/checks/`)

| Check | Rejects |
|---|---|
| `accessibility` | Controls without a label; empty or boilerplate tooltips |
| `icon_only` | Icon-only buttons whose symbol is not on a closed list |
| `theme_literals` | Raw colours and corner radii outside `LuttyTheme` |
| `glossary` | Retired terms, bare "Auto" or "Input", and US spellings in display text, in **every** module (use Colour, Centre, Stabilisation, Analyse) |
| `section_inventory` | Unregistered, wrongly nested or wrongly prefixed disclosures |
| `code_hygiene` | SwiftUI `@State` (use `@StateObject`: Command Line Tools lack the macro plugin), `defaultExpanded: true`, invalid plists |

The changelog is a separate check.

### Module layering (`Package.swift`)

`LuttyFoundation`, then `LuttyAudio`, `LuttySettings` and `LuttyMLRuntime`, then `LuttyCore`, then features such as `LuttyRecord` (117), then UI libraries (122–191), then `LuttyApp` (193) and `LuttyCLI` (218).

**`LuttyCamera` belongs beside `LuttyRecord`**, inserted after line 120, depending on `LuttyFoundation` and `LuttyCore` only. Add it to the app (195–212) and CLI (220–231) dependency lists, and add `LuttyCameraTests` after line 317.

### Plugin ID

Add `.camera = "lutty.plugin.camera"` at `LuttyFoundation/LuttyPlugin.swift:18–20`. Copy `LuttyRecord/RecordPlugin.swift`. Register it in `LuttyApp/BuiltInPlugins.swift:8` and `LuttyCLI/BuiltInPlugins.swift:8`. `Tests/LuttyWorkflowTests/BuiltInPluginsTests.swift:9–21` lists plugins by hand and does not read either file, so it will not fail when you add one. Extend it, including the expected order, the `.mediaCapture` list and the CLI count of 3.

### Info.plist (`Scripts/lutty_dev/bundle.py`, `render_info_plist`, 65–120)

Present: photo library, camera (84), microphone (85). Missing:

- `NSBluetoothAlwaysUsageDescription`. Without it, macOS terminates an app that uses CoreBluetooth.
- `NSLocalNetworkUsageDescription`, plus `NSBonjourServices` if the receiver advertises itself.
- `NSRemovableVolumesUsageDescription`, for card access.

Signing is ad hoc by default, so macOS may ask for permissions again after each rebuild. `lutty-cli` is a bare executable without an Info.plist, so Bluetooth and network permission may be charged to the terminal app, or fail **(unverified; needs a spike before promising a CLI Bluetooth trigger)**. Test: `Scripts/lutty_dev/tests/test_bundle_cache.py`.

### Changelog

Under `## Unreleased` in `Docs/CHANGELOG.md`, one line each: `- **Feature** — One-sentence plain-English description.` An optional comment, `<!-- whats-new try:page:media -->`, links it in the app. `Tests/LuttyCoreTests/ReleaseChangelogTests` parses the real file and rejects empty releases and entries.

### Swift tests

- Some files, such as `GradeTests`, hold free test functions with no suite. Match the style of the file you extend.
- Swift Testing, `@Suite(.fastTest, .timeLimit(.minutes(1)))`. Use `.mediaTest` for real media. Tags are in `Tests/LuttyFoundationTestSupport/TestTiers.swift`.
- Each test target has a `TestSupportExports.swift`. Fixtures are in `Tests/LuttyTestSupport`.
- Keep media at 64×36 and one second. Generate Sony XML and binary fixtures in code, and never commit real footage containing GPS or serial numbers.
- A suite that uses AVFoundation, Vision, sockets or semaphores should be added to `FAST_SERIAL_PATTERNS` (`Scripts/lutty_dev/test.py:26`). Otherwise it runs in the parallel phase and may hang.

---

## 10. Recommended module layout

```
Sources/LuttyCore/Sony/            Pure file readers. No devices, network or UI.
  SonyClipXML.swift                Sidecar XML: gamma, gamut, lens, shot marks
  SonyInFileMetadata.swift         In-file metadata and gyro samples, bounded reads
  SonyMakerNote.swift              Focus point, picture profile, lens
  SonyClipInfo.swift               One Codable result with a detector version
  SonyGyroTrack.swift              Gyro samples -> StabilisationMotionTrack
Sources/LuttyCore/LookBake.swift   Grade -> .cube, with a report of stripped parts

Sources/LuttyCamera/               New. Depends on LuttyFoundation and LuttyCore.
  CameraPlugin.swift
  Card/                            Card discovery, import plan, verified copy, resume log
  Transport/                       PTP transport protocol, ImageCaptureCore backend, fake backend
  Tether/                          Session state, commands, live-view frames
  Receiver/                        Wireless receiver: hidden temp file, then rename
  Remote/                          Bluetooth shutter
Tests/LuttyCameraTests/

Sources/LuttyCLI/CameraCommands.swift
Sources/LuttyApp/Camera/           Workspace object, panel, stage, Record adapter
```

Reasons:

- **Readers must be in LuttyCore.** `CameraLogTags`, `MediaMetadataReader`, `StabilisationAnalyzer` and `CullAnalyzer` all live there and cannot depend on a higher module.
- **`LuttyCamera` should not depend on `LuttyRecord`.** Have it emit its own frame type. Add a small generic "external frames" backend to `LuttyRecord`, which the app and CLI connect in a few lines.
- **Put every device behind a protocol with a fake.** Otherwise nothing in tethering, Bluetooth or the receiver can be tested without the camera.
- Skip a `LuttyCameraUI` target until the surface is large enough to slow app builds.

## 11. Ownership split

### Step 0: one scaffold commit by the coordinator

Do all shared-file edits first, with stubs, so builders rarely meet.

| Shared file | Edit |
|---|---|
| `Package.swift` | `LuttyCamera` target, its tests, two dependency entries |
| `LuttyFoundation/LuttyPlugin.swift` | `.camera` ID |
| `LuttyApp/BuiltInPlugins.swift`, `LuttyCLI/BuiltInPlugins.swift` | One import and one line each |
| `Tests/LuttyWorkflowTests/BuiltInPluginsTests.swift` | Updated expectations |
| `LuttyCLI/Contract.swift:45` | `CameraCommands.commands +` |
| `LuttyCLI/LuttyCLI.swift:210`, `LuttyCLI/ProjectWorkspaceBridge.swift:707` | One dispatch branch each |
| `Scripts/lutty_dev/bundle.py` | Usage descriptions |
| `Scripts/cli_tests/__init__.py` | Import `test_camera` |
| `LuttyCore/Video.swift:54` | `videoFrame` becomes `package` |
| `LuttyApp/LuttySectionRegistry.swift:154`, `LuttyApp/MediaPanel.swift` | Empty `media.camera` section |

Also freeze two interfaces in this commit: `SonyClipInfo` (used by A, B and C) and the camera session protocol with its live-view frame type (used by B and C).

### Builders

| | A: Core | B: Camera | C: Surface |
|---|---|---|---|
| **Goal** | File intelligence and pixels | Devices, import, CLI | App UI |
| **Owns** | `LuttyCore/Sony/`, `LookBake.swift`, `PreviewMedia.swift`, `MediaMetadata.swift`, `MediaFormats.swift`, `Stabilisation*.swift`, `ML/Cull/`, matching LuttyCoreTests and `StabilisationTests` | `LuttyCamera/`, `Tests/LuttyCameraTests/`, `LuttyCLI/CameraCommands.swift`, `Scripts/cli_tests/test_camera.py`, the external backend in `LuttyRecord` and its test | `LuttyApp/Camera/`, `MediaPanel.swift`, `MediaInfoSection.swift`, `WorkspaceLoading.swift` (`adoptTaggedLogInput` only), `Record/RecordWorkspace.swift`, `LiveCompositor.swift`, page, palette and shortcut files |
| **Order** | 1. S-Log3 detection 2. metadata 3. shot-mark parsing 4. look bake 5. focus point 6. gyro | 1. verified import 2. PTP transport and fake 3. tether 4. receiver 5. Bluetooth | 1. import UI 2. shot-mark commit 3. live view 4. Record source |

- With **two builders**, B also takes C's work after its first two items. A stays independent throughout.
- A and C must land the S-Log3 change **together**: the detector without the `adoptTaggedLogInput` fix flips the input when a clip opens. Simplest is to lend that one function to A.
- Two builders compile at most, each in its own worktree with the default `.build`. C can start against fakes.

### Files that stay shared

| File | Who adds | Rule |
|---|---|---|
| `Tests/Resources/cli-parity.json` | B, C | Append only; the coordinator resolves conflicts |
| `LuttySettings/SettingsRegistry.swift` | B, C | One `camera.` block, owned by B; C asks for keys |
| `LuttyCLI/WorkspaceHistory.swift:574` | B | One line per mutating command |
| `LuttyWorkflow/AutomationWorkflow.swift` | C | Only if shot-mark import becomes a workflow step; raises the version |
| `LuttyCore/Shortcuts.swift` | C | One group |
| `Scripts/lutty_dev/checks/section_inventory.py` | C | Only with a Camera page |
| `Scripts/lutty_dev/test.py:26` | A, B | Append serial suites |
| `Docs/CLI.md`, `Docs/CHANGELOG.md`, `Docs/DESIGN.md`, `DECISIONS.md` | Coordinator | Builders list the changes they need |

## 12. Spikes to run before committing to designs

1. Does the camera appear in Record in USB Streaming mode, and at what formats?
2. Is PTP live view display-rendered or S-Log3 when a log profile is active?
3. Which clips carry gyro data, and what do they record with SteadyShot on?
4. Does macOS's own camera service hold the USB device when Lutty tries to open a PTP session?
5. Can `lutty-cli` get Bluetooth and local-network permission without an Info.plist?
6. Do ImageIO and the thumbnail paths open `.HIF` once the extension is allowed?

## 13. Decisions for the owner

- Should shot marks appear automatically as suggestions, or through an explicit import command?
- Should a camera LUT leave Auto out, or offer to include the current clip's correction?
- Are star ratings worth a new data model, or do in-camera ratings map to picks?
- Should RAW+JPEG pairs stack, given that nothing does so today?
- What should a long-running CLI command print while it runs?
