# Capture Metadata, Grouping and Clip Versions

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [67](67-media-library-and-culling-UI-NEXT.md) as UX-095. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns. O-16 makes the Media UI default for folders `Sort by: Capture Date`, `Group by: Day` ([plan 67](67-media-library-and-culling-UI-NEXT.md) UX-095). `lutty-cli media list` keeps its default sort. Unify's shared Captured and Day browser headers are UX-211 in [plan 68](68-unify-tab-UI-NEXT.md).

Read each file's capture date, location, duration, orientation and camera once, then sort, group and filter by them in Media, Batch and Unify. On top of that index, stack re-saved and trimmed copies of the same recording, and flag clips that are too short or accidental. This is the organising layer under [54 · Moments](54-moments-NEXT.md) and [70 · Unify Auto Edit and Parts](70-unify-auto-edit-and-parts.md).

The native reader, shared metadata cache, Media grouping and filters, Info disclosure, headers, badges, and Stage 3 place-name integration (saved-name store in `LibrarySnapshot.placeNames`, **Settings › Editing › Place Names**, Media `Group: Place`, Day/Event place subtitles and tooltips, Info `Place` row and inline prompts, saved-place search, and CLI `media places [--resolve] [--clear]`) are implemented.

**Milestone 1 (5 Dec 2026) implemented:** Automated duplicate and trim-range confirmation (`MediaVersionLocator` selecting primary non-spatial audio tracks via `AudioTrackSelection`, ShazamKit custom-catalogue matching with 50 ms `vDSP` RMS envelope cross-correlation fallback, three-frame `64×36` RGB8 verification, and `AnalysisCache` `media.version-confirm` caching), in-app clip-version stacks across Media, Batch, and the shared tray Grid (`MediaVersionsController`, `MediaStackTile`, `G`, stack & `Reject Flagged` undoable mark actions, `.trim` moments on keepers, `Versions` row in Info, and `Flag` filters), Batch & tray `Sort`/`Group` headers and select-all controls, Plan 94 Spotlight provisional folder metadata (`MDQuery`/`MDItem` concurrent with native backfill) + Quick Look thumbnails (`QLThumbnailGenerator`) + `⌘Y` Quick Look Original (`QLPreviewPanel` responder-chain controller), full CLI `media versions` (`--confirm`, `--reject-duplicates`, `--record-trim-moments`, `--overwrite`, `--dry-run`) and `media list --flag too-short|duplicate|accidental` parity, plus `Scripts/media_versions.py`. Unify browser grouping stays with the Unify thread; live GUI, macOS 14/15, and real-footage checks remain open in `OPEN_ISSUES.md`. [Development handoff](development-resume.md)

## Why

The reference case is a folder of 59 phone and drone clips (114 minutes, seven shooting days) copied to the Mac in one go. Today's two sort keys both fail on it:

- **Modified** gives the copy date. Every file shares one day.
- **Name** puts trimmed copies saved later, drone files and shared files out of shooting order.

The real capture date is in the QuickTime metadata of all 59 clips, and GPS is in 53 of them. The folder also holds five pairs with the same capture second, none byte-identical: one pair has equal length, four have different lengths (for example 37 s beside 13.7 min). A file hash finds none of them. Six clips are 0.3–2.2 s long.

The pairs were matched on metadata only. Whether the shorter file is a trim of the longer one has not been confirmed by comparing content; stage 3 starts with that check.

## Experience

### Where it lives

- **Media inspector (`MediaPanel.swift`).** The Sort picker gains Captured, Duration and Size. A new Group picker sits beside it. An Info disclosure shows the selected file's metadata.
- **Media grid (`Filmstrip.swift`).** Group headers, a duration badge on video tiles, and stack tiles for versions.
- **Batch and Unify browsers.** The same sort, group and filter values. The Unify browser is owned by the Unify thread; see Stages.
- **No new tab.** This is library plumbing with small controls.

### Primary workflow

1. Open a folder. Metadata loads off the main actor; tiles appear at once and re-sort when it arrives.
2. Choose **Sort: Captured** and **Group: Day**. The grid shows headers such as `23 January 2026 · 20 clips · 27 min`.
3. Click a header's checkbox to select the whole group, then send it to Batch or Unify.
4. Versions of one recording appear as a stack showing the keeper, with a count pill. Expand it to see the others.
5. Choose **Reject Flagged** to mark duplicates and too-short clips as Reject in one undoable step.

### Controls

| Control | Placement | Default | States |
|---|---|---|---|
| Sort | Media inspector | Name | Name, Modified, Captured, Duration, Size. Interest and Moments are added by plan 54. |
| Group | Media inspector, beside Sort | None | None, Day, Event, Place, Camera, Orientation |
| Filter chips | Under search | All | Orientation (landscape, portrait, square), Length (under 15 s, 15 s–1 min, 1–5 min, over 5 min), Has audio, HDR, Has location |
| Group header | Grid | — | Title, clip count, total duration, select-all checkbox, collapse |
| Duration badge | Video tile, bottom right | On | `0:37`, `13:40` |
| Version stack | Grid tile | Stacked | Collapsed with count, expanded |
| Reject Flagged | Media inspector menu | Enabled when flags exist | Duplicates, Too short, Accidental, All |
| Info | Media inspector disclosure | Collapsed | Captured (local time and zone), duration, size, pixel size, frame rate, transfer, audio tracks, camera, place name, coordinates |
| Look up place names | Settings › Editing › Place Names | Off | On, Off; **Clear Saved Place Names** beside it |

The tile tooltip, which shows the filename today, adds one line: `23 Jan 2026 12:09 · 13:40 · 1.2 GB · iPhone · San Diego`.

### Grouping rules

- **Day** uses the capture date in the clip's own time zone, so a clip shot at 23:30 stays in its local day.
- **Event** walks clips in capture order and starts a new group when the gap exceeds 3 hours or the location moves more than 25 km. Both values are constants to tune on real folders.
- **Place** groups clips whose locations fall within 2 km of each other, whatever the date, and titles each group with its place name. Clips without a location go to a trailing "No location" group.
- **Files without a capture date** go to a trailing "Undated" group and sort by file creation date.
- **Group titles** use the date and time span, and add the place name when one is known: `23 January 2026 · San Diego · 20 clips · 27 min`.

### Place names

The owner decided on 4 December 2026 that Lutty should turn coordinates into place names, controlled by a setting.

- **Setting.** **Settings › Editing › Place Names › Look up place names**, with the detail "Sends each clip location, rounded to about 100 m, to Apple to get its name." Off on a fresh install. Choosing **Group: Place** or opening Info on a located clip while it is off shows an inline **Turn On Place Names** prompt (`"Turning this on sends each clip location, rounded to about 100 m, to Apple to get its name."`), so the option is found where it is useful.
- **What is sent.** Coordinates only, rounded to three decimal places. No filenames, dates or media.
- **One request per place, not per clip.** Locations are clustered first (the 2 km rule above), and each cluster's centre is looked up once. The reference folder has 53 located clips in roughly a dozen places.
- **Saved names.** Results are stored in the library keyed by the rounded coordinate, so reopening a folder makes no requests. **Clear Saved Place Names** removes them.
- **Pacing.** Requests run one at a time in the background, about one per second, and back off when Apple throttles them. Names fill in as they arrive.
- **Offline or failed.** The group shows its coordinates, such as `32.66° N, 117.33° W`, and retries on the next folder open.
- **Choosing the name.** Use the town or city; if there is none, the district or county; then the lake or sea name. A point offshore often has only a sea name, so when another clip in the same event has a town, the title reads `Pacific Ocean, near San Diego`.
- **Where names appear.** Group headers, the Place grouping, the tile tooltip, Info, and the Media search field, so typing a town finds its clips. Unify can use the name in captions and chapter cards ([plan 70](70-unify-auto-edit-and-parts.md)).

### Versions and duplicates

Two files are versions of one recording when they share the capture instant (to the second) and the camera make and model.

| Case | Test | Result |
|---|---|---|
| Duplicate | Durations within 0.1 s | Keep the earliest-written file; flag the rest `duplicate`. |
| Trim | Durations differ | The longest is the original. The shorter is a trim; locate its range inside the original. |
| Unknown | No capture metadata | No automatic stacking. Plan 51's visual near-duplicate grouping covers these. |

A located trim range is passed to plan 54 as a user-origin moment on the original, because it marks a part the owner already chose.

### Junk flags

- `tooShort`: duration under 1.0 s. Metadata only, so it ships in stage 1.
- `accidental`: camera pointing at the ground or covered. This needs frames, so it shares plan 51's analyser and ships later.

Flags never hide or delete anything. They feed the Reject Flagged action and a filter.

## Model and platform

Built-in frameworks only, no downloads.

| Data | API | Notes |
|---|---|---|
| First answer for a whole folder | Spotlight metadata (`MDItem`): content creation date, duration, pixel size, codecs, latitude and longitude | Already indexed by macOS, so sorting works at once. It can be missing on external or excluded volumes and does not keep the capture time zone, so each file is then confirmed in the background by the rows below. See [plan 94](94-macos-platform-apis-NEXT.md). |
| Instant tiles | `QLThumbnailGenerator` | The system's cached thumbnail is shown until Lutty's own poster is ready. `⌘Y` previews the original with Quick Look; Space stays play and pause. |
| Video capture date | `AVAsset.load(.metadata)` with `AVMetadataIdentifier.quickTimeMetadataCreationDate`, then `.creationDate` | Keep the UTC offset from the QuickTime string. Fall back to file creation date. |
| Video location | `quickTimeMetadataLocationISO6709` | Parse latitude and longitude. |
| Camera | `quickTimeMetadataMake`, `quickTimeMetadataModel` | |
| Tracks | `loadTracks`, natural size, preferred transform, nominal frame rate, format descriptions | Orientation after the transform; transfer function for the HDR flag; audio track count and channel layout. |
| Still date, GPS, camera | ImageIO EXIF, TIFF and GPS dictionaries | `Unify.stillDate` already reads the date. |
| Trim offset | Cross-correlate 50 ms RMS envelopes of the two audio tracks, or match a ShazamKit signature of the short clip against the long one | Stage 4's script runs both on real pairs and the better one is kept. Confirm with three sampled frames. Silent clips skip this and stay unlocated. |
| Place name | Core Location `CLGeocoder.reverseGeocodeLocation`; MapKit's reverse-geocoding request on macOS 26 and later | Needs a network connection but no location permission. `CLPlacemark` supplies `locality`, `subAdministrativeArea`, `inlandWater` and `ocean`. |

The exact metadata identifiers should be confirmed against one iPhone, one drone and one shared clip before the reader is finalised. Lutty targets macOS 14, so the geocoder is chosen by an availability check; confirm in the SDK which call is current and which is deprecated before writing it.

## Implementation

### New files

- `Sources/LuttyCore/MediaMetadata.swift` — `MediaMetadata` (Codable, Sendable) with `captureDate`, `utcOffsetSeconds`, `latitude`, `longitude`, `duration`, `pixelSize`, `orientation`, `frameRate`, `transfer`, `audioTracks`, `make`, `model`, `fileSize`, plus `MediaMetadataReader.read(_:)`.
- `Sources/LuttyCore/MediaGrouping.swift` — pure functions: `sort(_:by:)`, `group(_:by:)`, `versions(_:)`, `flags(_:)`. No media access, so tests need no fixtures.
- `Sources/LuttyCore/MediaVersionLocator.swift` — finds a trim's range inside its original.
- `Sources/LuttyCore/MediaPlaces.swift` — coordinate rounding and clustering, name selection from a placemark's fields, and a `PlaceNameResolver` protocol. The pure parts take plain values so they test without a network.
- `Sources/LuttyApp/PlaceNameStore.swift` — the Core Location resolver, the paced request queue and the saved names.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/MediaPanel.swift` | Extend `MediaSort`; add `MediaGroup`, filter chips, Info disclosure, Reject Flagged menu. |
| `Sources/LuttyApp/LuttyApp.swift` | `filteredMedia(_:)` sorts through `MediaGrouping`. Add a metadata dictionary loaded on folder open and `invalidateMediaLists()` when it fills. Group these edits; this file is expensive to recompile. |
| `Sources/LuttyApp/Filmstrip.swift` | Group headers in the grid, duration badge, stack tile, tooltip line. |
| `Sources/LuttyApp/BatchBrowser.swift` | Same sort and group values. |
| `Sources/LuttyApp/LuttySettings.swift`, `LuttySettingsPanel.swift` | The `lookUpPlaceNames` setting under Settings › Editing › Place Names and **Clear Saved Place Names**. |
| `Sources/LuttyApp/LibraryStore.swift` | Add `var placeNames: [String: String]? = nil` to `LibrarySnapshot`, keyed by rounded coordinate. Optional, so older libraries load. |
| `Sources/LuttyCore/Unify/UnifyAnalysis.swift` | Replace the private `stillDate` and `videoDate` with `MediaMetadataReader`. Unify thread. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift` | New sort, group and filter values; `media info` fields; `media versions`. |

### Storage

Reading metadata does no decoding, so stage 1 keeps it in memory and reads it again on each folder open. If plan 00's `AnalysisCache` has landed, store it under feature ID `media.metadata` keyed by `SourceFingerprint`. Trim offsets do need the cache, because locating one decodes audio.

Marks stay where they are. Plan 51 stage 1 moves them into the library and makes them undoable; Reject Flagged depends on that, or does the same work if it lands first.

## CLI contract

```sh
lutty-cli --workspace "$session" media list --sort name|modified|captured|duration|size [--group day|event|camera|orientation]
lutty-cli --workspace "$session" media filter [--orientation landscape|portrait|square] [--min-seconds N] [--max-seconds N] [--flag duplicate|too-short|accidental]
lutty-cli --workspace "$session" media info [PATH]
lutty-cli --workspace "$session" media versions [--reject-duplicates] [--dry-run]
lutty-cli --workspace "$session" media places [--resolve] [--clear]
```

`--group` also accepts `place`. `media places` lists each place with its coordinates, clip count and saved name. It makes network requests only with `--resolve`, so no other command sends coordinates anywhere. `--clear` removes the saved names.

`media info` adds `captured`, `utcOffset`, `duration`, `width`, `height`, `orientation`, `fps`, `transfer`, `audioTracks`, `make`, `model`, `latitude`, `longitude`, `place`, `bytes` and `flags`. With `--group`, `media list` adds a `groups` array of `{title, count, seconds, items}`. `media versions` returns stacks of `{keeper, members: [{file, relation, range}]}`.

## Verification

- **Unit tests (`MediaGroupingTests`).** Sort stability, day grouping across a UTC offset, event splitting on gap and distance, undated files last, duplicate versus trim classification, the too-short flag. Pure data, no media.
- **Reader tests (`MediaMetadataTests`).** Generate 64×36 one-second clips with `AVAssetWriter`, writing creation date, location, make and model. Give the suite a `.timeLimit`.
- **Locator.** A generated clip and a trimmed copy of it; assert the located offset within one envelope bin.
- **Place tests (`MediaPlacesTests`).** Pure data with a stub resolver: clustering at the 2 km rule, rounding to three decimals, one request per cluster, name choice for town, county-only and sea-only placemarks, the "near" form, saved names making no second request, and no request at all while the setting is off. Tests never call Apple's service.
- **Place lookup by hand.** With the setting on, open a folder with located clips, confirm names appear and survive a restart, then confirm nothing is requested with the network off.
- **CLI.** `media list --sort captured --group day` against generated clips with three dates.
- **Script.** `Scripts/media_versions.py` prints every stack found in a folder with the located range and the correlation score, for checking real footage by eye.

## Stages

1. **Reader, sort and CLI.** `MediaMetadata` with Spotlight as the first answer and the file as confirmation, system thumbnails for instant tiles, the new sort keys, `media info` fields, the too-short flag and the duration badge.
2. **Grouping and filters.** Group picker, headers, filter chips, tooltip line, Info disclosure.
3. **Place names.** The setting, clustering, the paced resolver, saved names, Group: Place, names in headers, tooltip, Info and search, and `media places`.
4. **Versions.** Run the script on real folders first. Then identity stacks, the trim locator, stack tiles and Reject Flagged.
5. **Accidental flag.** After plan 51's analyser exists.
6. **Batch and Unify browsers.** Adopt the shared sort and group values; add "Add Group in Order" to Unify.

Size: **M**. Stages 1 and 2 are **S** together.

## Risks and open questions

- **Place lookup limits.** Apple throttles reverse geocoding and does not publish a fixed allowance. Clustering and saved names keep the count low; a folder with hundreds of distinct places would still fill in slowly.
- **Offshore and remote points.** Some coordinates return only a sea name, or nothing. The "near" form and the coordinate fallback cover these; how often they occur on real folders is unknown.
- **Names depend on the Mac's language.** Saved names are in the language used at lookup time. Clearing the saved names is the way to refresh them.
- **Default state.** The setting starts off because it sends data off the Mac. If the owner would rather it start on, that is a one-line change.
- **Time zones.** A clip with no stored offset uses the Mac's current zone, which is wrong for travel footage. Show the zone in Info so the assumption is visible.
- **Identity collisions.** Two phones of the same model starting in the same second would be stacked. Duration and file size make this unlikely; the stack is only a view until the user rejects something.
- **Trim location is unproven.** The method assumes audio survives the trim unchanged. Silent clips and re-encoded copies may not locate.
- **Large folders.** The CLI accepts 5,000 paths. Measure the read time at that size before deciding whether stage 1 needs the cache.
