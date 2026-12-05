# Lutty CLI contract

`lutty-cli help` prints the command grammar. `lutty-cli capabilities` returns the same command inventory and export preset definitions as JSON. The CLI and app use the same rendering engine. CLI workspaces store automation state in a user-specified JSON file. They are independent of the app’s session.

## Quick start

```sh
./Scripts/fetch-samples.sh
./Scripts/build-app.sh
cli="$PWD/dist/lutty-cli"
scratch=$(mktemp -d)
session="$scratch/session.json"

"$cli" --workspace "$session" workspace init
"$cli" --workspace "$session" media open Samples/Media
"$cli" --workspace "$session" look import Samples/Looks
"$cli" --workspace "$session" media select Samples/Media/SLog3-Cine-MovingChart.mp4
"$cli" --workspace "$session" grade input slog3-cine
"$cli" --workspace "$session" look preview Warm "$scratch/warm.png" --time 1.5
"$cli" --workspace "$session" look select Warm --strength 0.8
"$cli" --workspace "$session" look apply --scope filtered --dry-run
"$cli" --workspace "$session" look apply --scope filtered
"$cli" --workspace "$session" export run "$scratch/exports" --scope filtered
```

The original `frame SOURCE OUTPUT` and `export SOURCE OUTPUT` commands also work without a workspace. They accept `--lut FILE` and an optional `--input PROFILE` override. The older `--slog3` option is an alternative to `--input`. Without an override, both commands read the camera tag and apply the same media defaults as the viewer. The frame command also accepts `--time SECONDS`.

Use `--input hlg` or `--input pq` to interpret a video with a missing or incorrect transfer tag. In a workspace, use `grade input hlg` or `grade input pq`. Display input follows the frame's HLG or PQ tag when present. Input profiles are independent of the export setting `dynamicRange=hlg`.

## Automation protocol

Pass global options before the command. Each structured command writes one JSON object with `version: 1`, `ok`, and either `result` or `error`. The original direct commands print an output path unless prefixed by `--json`. Help prints text.

| Exit | Meaning |
|---|---|
| 0 | Command ran. A batch can include individual failed jobs. Check `result.failures` and each job's `status`. |
| 1 | Operational failure. Error codes include `E_MEDIA`, `E_LOOK`, `E_EXISTS`, `E_WORKSPACE`, `E_PLAYBACK`, `E_SCREENSHOT`, `E_PLACES`, `E_UNIFY`, `E_CANCELLED`, and `E_OPERATION`. |
| 2 | Invalid command, argument, or option. `error.code` is `E_USAGE`. |
| 3 | A recognized operation or option is pending. `error.code` is `E_NOT_IMPLEMENTED`, and `error.message` is the feature ID. |

Capability statuses are `ready`, `partial`, and `planned`. A partial command runs its supported options and returns exit 3 for the others. Pending requests leave workspace state untouched. Relative paths resolve against the caller’s working directory. Filenames with spaces are passed as one shell argument. The workspace lock serializes changes across same-workspace commands. Preview operations and export planning leave decisions unchanged.

Success payloads are stable for tests. `media list` includes `items`, `count`, and `current`. `grade show` returns the item decision. Render commands return an absolute `output`, dimensions, and the playback timestamp when applicable. `export plan` returns the preset, jobs, and skipped inputs. `export run` returns per-job results and a failure count. Queue cancellation may report `cancelling` until the worker has released the encoder and its temporary files. Use `export wait` to observe completion. If a destination fills up, jobs on that volume wait until the failed job is retried. A successful visual capture returns `output`, `page`, `window`, and `backend`.

## Design coverage

| Area | Commands and behavior |
|---|---|
| Workspace | `workspace init/status/defaults/recent/relink` manages independent automation sessions, remembered folders, defaults for newly discovered media, and relinking. |
| Media | `media open/add/drop/list/filter/select/move/info/versions/poster/places/missing` opens folders, handles mixed drops, scopes selection, writes embedded still previews or video posters, inspects or confirms version stacks, resolves place names, and inspects, relinks, or dismisses missing media. |
| Styles | `look import/list/inspect/remove/select/preview/compare/thumbnails/apply` supports built-in looks, 1D and 3D cubes, 3DL, Hald PNG, and the supported XMP, PP3, and darktable fields. Use `style` or the compatible `look` command group. |
| Grades | `grade show/input/auto/analyze` handles Display, either S-Log3 gamut, Auto, Auto Color, and Auto Tone. Import a technical LUT with `look import PATH --role input --gamut PROFILE`, then apply it with `grade input PROFILE --lut LOOK`. `grade input PROFILE --rendering neutral\|standard\|punchy` sets the base contrast of the built-in S-Log3 rendering. It defaults to `standard` and is kept when the option is omitted. |
| Style Controls | `picture show [--file PATH]` returns the current values. `picture set '{"warmth":0.2}'` changes the supplied controls. `picture reset` clears the controls while preserving other edits. Set and reset accept an optional `--file PATH` or `--scope SCOPE` and support `--dry-run`. |
| Crop | `picture crop --aspect W:H` locks a ratio. `--rect X,Y,W,H` places a rectangle in normalized lower-left canvas coordinates. `picture nudge` moves an edge. `picture variant save|select|delete|list [ASPECT]` keeps a separate crop for each aspect ratio. |
| Geometry | `picture rotate`, `flip`, `straighten`, `perspective`, `stretch`, `distortion`, `lens` and `swap-orientation` edit framing. `picture geometry reset` clears the corrections. |
| Style Controls | `style methods` lists the automatic methods. `style auto --method balanced --controls exposure,warmth,tint --dry-run` measures the current frame and reports reasons. Omit `--dry-run` to commit. Use `--time SECONDS` on video or `--scope` for multiple files. Subtle applies half the Balanced estimate. Levels uses the median, tonal extremes and brightest unclipped colours. |
| Retouch | `picture retouch list`, `add`, `set ID`, `remove ID` and `clear` edit circular spots on stills. Use `--file PATH` to target another workspace item. |
| Auto Frame | `picture auto-frame --dry-run` returns a proposed decision and its reason. When Auto Frame declines, `summary` gives the reason from the analysis. Omit the flag to save the edit. Use `--mode level`, `frame` or `compose` to select a heuristic. Video analysis samples retained footage and requires agreement across samples. In simulated UI actions an Auto Frame suggestion stays in the crop draft until Return applies it or Escape discards it. Recording an unchanged suggestion preserves its mode and shape so each replay target gets its own analysis. |
| Recipes | `recipe save NAME OUTPUT` captures portable edit groups. Add `--groups crop --auto-frame` to analyze each target when applying the recipe. `edit recipe` applies either the portable file or a legacy JSON edit object. `edit reel-cover` sets or clears a video clip's undoable Reel Cover frame and 3:4 grid offset. `edit reset` clears edits (including `reelCover`, while preserving `postNotes`) and restores the capture's default input interpretation with Auto off. |
| Timeline | `timeline list/split/speed/freeze/delete/reset` uses edited seconds. Delete a section by ID. Add `--keep-gap` to retain black video and silence. |
| Viewer | `view page/status/zoom/pan/render` and `view safe-zone`. Use `unify` for the Unify tab, `record` (with optional `--section capture|composite|stream`) for the Record tab, `styles` or the compatible `looks` identifier for Styles, `automation` (or its alias `workflows`) for the Workflows page, `help` for tutorials, or `updates` (or its alias `changelog`) for release notes. `view fullscreen on|off|toggle` changes the preview presentation. `view layout --width POINTS --height POINTS [--preset ID]` reports the canvas, transport, and active safe-zone positions for the supplied preview area. Zoom accepts fit, actual, toggle, or a factor from 1 to 8. Pan is in viewport pixels, with positive Y up. |
| Release changelog | `updates list` and `updates show VERSION` read `CHANGELOG.md` and return concise per-release bullet summaries for Help \| Updates (`VERSION` accepts `latest`, `v0.9.0`, `0.9.0`, or `unreleased`). |
| Transport | `transport status/seek/scrub/step/speed/play/pause`. Seek and scrub report the decoded timestamp and scrub can write an image. Step uses track sample timestamps. Playback returns observed times for a bounded interval. Positive rates include 0.1× and 0.33×. Reverse and 4×/8× use stepped playback when the player cannot deliver frames directly. |
| Record & Composite | `record devices/plan/run/session show/session recover` and `composite layouts/new/source/scene/audio/output/plan/frame/run` manage multi-stream recording, Capture → Composite handover, scenes/layouts/title cards, and multi-source export. See [Record and Composite](#record-and-composite). |
| Unify | `unify styles/plan/frame/run` packages ordered photos and videos into one MP4 with a style ("vibe"), pacing, transitions, cards, captions and an audio mix. See [Unify videos](#unify-videos). |
| Export | `export presets/preset/sets/plan/preflight/run/split/carousel/quick/batch/frame/preview/queue/wait/cancel/retry` and `notes get/set/clear`. Named presets support full-length output and retain audio when present. Use `--enqueue` to start an asynchronous queue. `export quick [--scope SCOPE] [--dry-run | --enqueue]` repeats this workspace’s last `export run` (including Export Sets): its preset or members, aspect, location choices, settings and folder. It never changes what it repeats. It fails with `E_EXPORT` if there is no earlier export or the folder can’t be written. `--dry-run` returns the plan without taking the workspace lock. The legacy `prototype` preset writes a full-size JPEG or the first three seconds of silent H.264 video. |
| Diagnostics | `cache stats/clear/benchmark` and `debug info` inspect the preview cache, measure latency, and write diagnostics without local file paths. |
| UI automation | `ui action ACTION --value JSON` checks typed interactions against an isolated workspace model without launching the app. `fullscreen` takes a JSON string of `on`, `off`, or `toggle`. `open-cleanup` reports the selected file and the source-frame time when the playhead is over video. `ui screenshot` opens a native test window. Add `--preview-fullscreen` or `--cleanup` with `--file`, or use `--tutorial video` to capture the first guided step. |

`look preview` does not commit an edit. `look compare creative` bypasses the creative slot. `look compare normalized` also bypasses Auto. Look strengths are fractions from 0 to 1. `look apply` and export commands accept `--scope current|selection|filtered`. Applying a look keeps each target's crop. `--include-input` extends the operation to video input profiles. `--dry-run` returns the target paths and the input profiles that would change.

`view layout` reports the page surface, tray top and height, transport role, selector role and media selector position. It accepts window dimensions in points. Unify routes transport to the storyboard. The selector role is `choose` on every page except Unify: a click shows the file, and the check badge changes the one selection. Unify's role is `storyboardMembership`. `view selector hidden|strip|rows|grid [--fraction F]` sizes the tray's media selector: hidden (no height; `selectorCollapsed` is true and `mediaSelectorTop` is omitted), one row, two compact rows, or a grid. The grid takes F of the column (0.2–0.8, default 0.45), at least 160 points, and the preview keeps at least 120 points. `view gallery filmstrip|grid` is an alias for `view selector strip|rows`. `view lanes on|off|toggle` shows or hides a clip's moments, video and audio lanes; the transport row stays. `view inspector on|off|toggle` shows or hides the inspector; the rail always shows. `view preview single|multi [--per-page 2|4|6|9] [--page N] [--style compare|profile-grid] [--grid-aspect 3:4|4:5|1:1]` chooses the preview arrangement, style (`compare` or 3-column `profile-grid`), and Profile Grid aspect (`3:4`, `4:5`, or `1:1`). Multi needs at least two selected files and applies on every preview (`stage`) tab — the editing tabs, Batch, AI Generation, Workflows, Settings and Help. It falls back to Single when the current file is not selected, and on Picture while a file is current, because Picture crops one file at a time. It shows the selected files the filter shows, in that order, then the ones it hides, a page of cells at a time. Pages are numbered from 1. `view layout` also reports `showsPreviewControls`, `previewControlsHeight` (34 for the controls' own row under a still or empty preview, 0 when a clip's transport row holds them), `previewControlsTop` and `lanesCollapsed`. `view overlay info [--anchor ANCHOR] [--hidden on|off]` places the Info overlay; the preview controls are no longer an overlay, so `controls` is a usage error. It places it at one of nine anchors: `topLeading`, `top`, `topTrailing`, `leading`, `center`, `trailing`, `bottomLeading`, `bottom` or `bottomTrailing`. `view layout-reset` restores every layout default (including `multiStyle` to `compare` and `profileGridAspect` to `3:4`). Layout is a setting, not an edit: it is not undoable and Automation does not record it. Each of these commands returns the view state.

`view layout` also reports `selector`, `gridFraction` (Grid only), `lanes`, `previewArrangement`, `multiPerPage`, `multiStyle`, `profileGridAspect`, `overlays`, `safeZoneGuide`, `safeZoneResolved`, `safeZoneActive` and `showReelGridCrop` (plus `safeRect`, `excludedRects` and optional `gridCropRect` and `squareCropRect` when active). When Multi shows, it reports `multiColumns`, `multiRows`, `multiCells` (`[x, y, width, height]` per cell in the preview area), `multiPage`, `multiPages` and `multiFiles`, and in `profileGrid` style reports `profileGridColumns`, `profileGridRows`, `profileGridCells`, `profileGridFiles` and `profileGridContentHeight`. With lanes off it omits `timelineTop`, `audioLaneTop` and `momentsLaneTop`. `showsInspector` follows the inspector setting. AI Generation (`generation`), Workflows (`automation`), Settings, and Help are `stage` surfaces showing the preview beside their inspectors (only Unify uses `storyboard`; full-page surfaces are retired). `pictureAnchor` reports `bottom` when the timeline lanes or media selector show and `center` when both are hidden or the preview is full screen. `view render` uses the same anchor when rendering into a viewport. `view safe-zone off|follow-export-preset|instagram-reel|instagram-story|instagram-grid-crop [--grid-crop on|off]` sets the view-only Instagram safe-zone framing guide and optional 3:4 profile-grid crop inside Reel; `--preset ID` in `view layout` validates `ID` against known export presets, and `lastExport.preset` is only consulted when `safeZoneGuide` is `follow-export-preset`. `view layout-reset` and `ui action reset-ui` reset `safeZoneGuide` back to `off` (and `showReelGridCrop` to `true`, `multiStyle` to `compare`, and `profileGridAspect` to `3:4`). `ui action reset-ui` restores the CLI workspace's layout defaults. Inspector section state is stored by the app. `ui action` also accepts `reset-edits`, `history [--value on|off|toggle|null]` (reporting `document` and undo/redo availability, including Unify reel history), `jobs [--value on|off|toggle|null]` (reporting active counts across `waiting`, `rendering`, `publishing`, and `cancelling`, plus failed job counts), `set-selector` (value: a size), `toggle-lanes`, `toggle-inspector`, `set-arrangement` (value: `single` or `multi`), `multi-page` (value: a page number, `next` or `previous`), `profile-grid --value on|off|toggle|3:4|4:5|1:1` (returning `multiStyle` and `profileGridAspect` in the state snapshot), and `safe-zone-guide --value GUIDE` (returning `safeZoneGuide` in the state snapshot). The ⇧⌘M, ⌃⌘M, ⌥⌘I and ⌥⌘L shortcuts make the same changes through `ui action key`. Settings registry keys under `settings list|get|set|reset` also include `export.photosAlbum`, `export.copyCaptionAfterExport`, `appearance.layout.multiStyle`, and `appearance.layout.profileGridAspect`. `ui action preview-single-click` checks pause, and `ui action preview-double-click` checks the Media viewer’s full-screen toggle. Use `view page record --section capture|composite|stream` or `ui screenshot --page record --section capture|composite|stream` to switch Record subtabs (`capture`, `composite`, or `stream`). Use `view page audio` or `ui screenshot --page audio` to target the Audio workspace. `view page workflows` is an alias for `automation`, the merged Workflows page.

Use `ui screenshot --generation-mode video` or `--generation-mode image` to capture an AI composer. Use `--cleanup` with `--file` to capture Clean Up. Older screenshot scripts that request `--generation-mode svg` open Image. The headless `generate` commands still accept `--kind svg`.

Picture recipes accept `blackPoint`, `vibrance`, `tint` and `definition` under `picture`. For example, `{"picture":{"blackPoint":0.1,"vibrance":0.2}}` changes those two controls.

Style discovery and import recognise CLF and CTF process lists. Supported nodes include LUT1D, LUT3D, Matrix, Range, Log, Exponent and ASC_CDL, plus Gamma in CTF. Lutty samples the result into a 3D table bounded by the input domain. Cube imports support a 1D shaper followed by a 3D table, per-stage input ranges, domain bounds, and input/output video-range flags. Style import also supports 16-bit 3DL and Hald images up to level 12.

In `edit recipe` JSON, a style layer's `mask` can be `whole`, `brush`, or `inverseBrush`. Inverse Brush starts with the style across the frame and removes it along each stroke. Set `erases: true` on an inverse stroke to restore the style. Each stroke can include an optional `feather` from 0 to 1. A value of 1 adds a soft edge one brush radius wide, and omitted feather keeps the recorded radius and hardness.

Export presets are `instagram-feed` (4:5 `1080 × 1350`, photo or video, up to 30 fps), `instagram-portrait` (3:4 `1080 × 1440`, photo-only sRGB JPEG), `instagram-reel` (9:16 `1080 × 1920`, video-only, SDR H.264 default or opt-in `dynamicRange=hlg` with `codec=hevc-10bit`, up to 60 fps), `instagram-story` (9:16 `1080 × 1920`, photo or video, up to 30 fps, 60 s duration warning), `youtube-1080p`, `youtube-4k`, `whatsapp`, `whatsapp-480p`, `high-def-image`, `high-def-video`, `poster-frame`, and `custom`, plus `prototype`. `poster-frame` exports an edited still frame as JPEG or PNG with `format`, `longEdge`, `aspect`, `quality`/`jpegQuality`, and `time` in edited seconds (defaulting to the edited midpoint for video, matching `export preview`; video `poster-frame` does not copy video track GPS metadata into the still). Instagram presets `instagram-feed`, `instagram-portrait` and `instagram-story` accept `autoFit8MB` (`on`/`off`) regardless of media type (applied to stills without an explicit `targetBytes` via `DeliveryBudget` at a 7.8 MB safety target under Instagram's 8 MB upload ceiling, and ignored cleanly on videos for mixed-media scopes and Quick Export). Plans accept `--aspect keep|set`, `--location include|omit`, and a JSON object via `--settings`. `export plan` includes structured `"preflight"` notices (`code`, `severity`, `message`) inside `details[*].plan`, and `export preflight [DIRECTORY] [--preset ID] [--scope SCOPE] [--aspect keep|set] [--location include|omit] [--settings JSON]` runs a read-only preflight summary returning `preset`, `items`, `warningCount`, `infoCount`, `blockedCount` and `skipped`. The full preset contract includes codec, dimensions, frame rate, audio, quality, bitrate, aspect, and metadata behavior described in [DESIGN.md](DESIGN.md). `--settings` is intended for overrides such as `{"codec":"hevc-10bit"}` and custom sizing such as `{"codec":"hevc","longEdge":480}`. Outputs use a preset suffix and receive a numeric suffix if a file already exists.

Export Sets are managed without a workspace using `export sets list`, `export sets show NAME`, `export sets save NAME --preset ID... [--aspect keep|set] [--location include|omit] [--settings JSON]`, and `export sets remove NAME`. Custom sets are saved to `sets.json` v1 (`LUTTY_EXPORT_SETS_DIR` or `~/Library/Application Support/Lutty/ExportSets/sets.json`), preserve unrecognized future-preset entries verbatim, and refuse corrupt, oversized, or future-version files with `E_EXPORT` without clobbering disk state. Built-in sets are `Video + Vertical + Poster` and `Social Photo Pack`; the legacy `prototype` preset is excluded from Export Sets. `export plan`, `export run`, `export batch`, and `automation run` accept repeatable `--preset ID` flags or `--set NAME` (mutually exclusive; multi-preset runs default to `--aspect set`, resolve each preset's saved `cropVariants` falling back to the current crop, isolate per-member failures so sibling outputs still complete, avoid filename collisions, and report group and set metadata).

`export formats` reports the available still formats and video container/codec pairs without a workspace.

Use `export split [DIRECTORY] [--preset ID] [--slides N] [--align X] [--location include|omit] [--settings JSON] [--dry-run | --enqueue]` to slice the current still on `instagram-feed` (default, 4:5 `1080 × 1350`) or `instagram-portrait` (3:4 `1080 × 1440`) into `2–5` seamless numbered slides (`01_…`, `02_…`) from a single unified strip render (`--slides` defaults to the aspect-matched recommendation; `--align` shifts `-1...1` along the overflow axis; `--dry-run` runs lock-free against a snapshot; `--enqueue` runs asynchronously via the export queue). `export plan`, `export run`, and `export preview` also accept `--carousel-slides N` and `--carousel-align X` (or `carouselSlides`/`carouselAlign` in `--settings`).

Use `export carousel [DIRECTORY] [--scope SCOPE | --files-from PATH] [--frame 4:5|3:4|1:1] [--preset ID] [--aspect keep|set] [--fill color|blur|matte] [--matte-width F] [--matte-color HEX] [--fill-color HEX] [--number-prefix on|off] [--location include|omit] [--settings JSON | --settings-file PATH] [--recipe JSON | --recipe-file PATH | --workflow-file PATH | --workflow NAME_OR_ID] [--library PATH] [--groups LIST] [--write-caption] [--dry-run | --enqueue]` to export an ordered, aspect-matched numbered carousel (`4:5` Feed `1080 × 1350`, `3:4` Portrait `1080 × 1440` photo-only, or `1:1` Square `1080 × 1080`) reusing `FillMode` (`matte` default with `0.04` white border, `color`, or `blur`), warning on `1` or `> 20` slides, skipping videos on `3:4`, mapping `autoFit8MB` on `--frame 1:1` stills to the 7.8 MB JPEG `targetBytes` budget, rejecting `carouselSlides` and `carouselAlign`, and supporting lock-free `--dry-run` and non-mutating recipe/workflow replay. `export batch` also accepts `--carousel`, `--carousel-frame 4:5|3:4|1:1`, `--number-prefix on|off`, and `--write-caption`.

Use `edit reel-cover [--time SECONDS] [--grid-offset X] [--clear] [--file PATH]` to commit, nudge (`-1...1`), or clear a video clip's undoable Reel Cover frame (`timeSeconds`, `gridOffset`, `gridCropRect`, `cleared`; recorded in Automation v13 and cleared by `edit reset`), and pass `--export-cover` on `export run` to write a companion `<stem>__cover.jpg` (reported in `coverOutput`).

Use `notes get [--file PATH]` (lock-free snapshot read), `notes set [--caption TEXT] [--alt-text TEXT] [--file PATH]`, and `notes clear [--file PATH]` to read, edit, and clear per-asset Post Notes (`caption`, `altText`, `isEmpty`, and live Instagram `metrics`: `characterCount`, `remainingCharacters`, `hashtagCount`, `foldsBeforeEnd`, `altTextCount`); notes edits record undo/redo history and stay intact across `edit reset`, and passing `--write-caption` on `export run`, `export split`, `export carousel`, or `export batch` writes collision-safe UTF-8 `.txt` sidecars when non-empty (reported in `captionSidecar` / `captionSidecars`). `media info` reports the detected container, tracks, decoder availability, and conversion warnings. Custom still exports accept `format` values `jpeg`, `png`, and `tiff`. PNG preserves alpha and padding. JPEG accepts `quality` and a six-digit RGB `jpegBackground` for transparent pixels. Custom video exports select the container and codec independently, for example `--settings '{"container":"mkv","codec":"h265","longEdge":1920}'`. Use MP4, MOV, or MKV with H.264 or HEVC, or MOV with ProRes. MKV needs local FFmpeg and FFprobe. Set `LUTTY_FFMPEG` and `LUTTY_FFPROBE` to absolute paths to override automatic discovery.

For native media, `media info` also includes capture metadata when available. `captured` is a UTC ISO 8601 timestamp and `utcOffset` is the source’s stored offset in seconds when supplied. `captureTimeAssumesLocalZone` indicates that a zone-less date string was interpreted in the Mac’s current time zone. `fileCreated` is the separate filesystem timestamp. Other fields include oriented dimensions, transfer, audio-track details, camera make and model, coordinates, optional saved `place`, and byte size.

Use `media list --sort captured|duration|size|interest|moments` for a metadata-ordered or moment-ordered list. Captured order is oldest first with undated items last. Duration and size sort largest first. Interest and moments sort highest clip interest or active moment count first, with missing or zero-score items last. `--group day|event|place|camera|orientation` adds a `groups` array with each group’s title, item count, duration in seconds, and items. Day grouping uses the stored capture offset when available. When saved place names exist, `--search` also matches them (never raw coordinates) without network calls. These list options apply to the current call.

Use `media places [--resolve] [--clear]` to inspect, resolve, or clear saved place names for located items in the workspace. Without flags, `media places` runs lock-free against a workspace snapshot with zero disk writes and zero network requests, returning each 2 km cluster (`key`, rounded `latitude` and `longitude`, resolved `name` or coordinate fallback, optional `savedName`, `count`, and `items`) plus `unlocatedCount`, `savedCount`, and `requestsAttempted`. Explicit `--resolve` sends only cluster-centre coordinates rounded to three decimal places, paces lookups, and saves resolved names in the workspace. `--clear` removes saved place names from the workspace. Passing both `--resolve` and `--clear` fails lock-free with `E_USAGE` (exit 2).

Filter a list with `--orientation landscape|portrait|square`, `--min-seconds N`, `--max-seconds N`, `--has-audio`, `--hdr`, `--has-location`, or `--moments has-moments|no-moments|not-analyzed`. Duration bounds are inclusive. Use `--flag too-short|duplicate|accidental` to find clips shorter than one second (`too-short`), non-keeper version-stack duplicates (`duplicate`, evaluated across all native workspace videos and honouring cached confirmation status), or blurry/utility shots (`accidental`, using Cull analysis). `--moments` reads cached moment signals and committed moments lock-free to filter for videos with active moments, analysed videos without moments, or unanalysed videos. `media list` runs lock-free against a workspace snapshot. All supplied conditions must match before grouping. An item with unknown metadata cannot satisfy a condition on that field. `media info` includes the clip’s flags, which leave its mark as set by the user.

Use `media versions [--confirm] [--reject-duplicates] [--record-trim-moments] [--overwrite] [--dry-run]` to inspect or act on clip-version stacks across native videos in the workspace. Each stack reports a `keeper`, `members` with `duplicate-candidate`, `trim-candidate`, `duplicate`, or `trim` relations, `evidence`, and (when confirmed) `range` (`start`, `end`), `audioCorrelation`, and `frameMeanDiff`. Clips need matching camera make, camera model and known UTC capture second; within 0.1 seconds of the longest duration, the earliest file creation date determines the keeper when available. Plain `media versions`, `--confirm`, and any `--dry-run` invocation read a workspace snapshot lock-free without writing the cache or workspace. `--confirm` confirms equal-duration duplicates and locates trimmed excerpt bounds using primary non-spatial audio track selection (ShazamKit custom catalogue with 50 ms RMS envelope cross-correlation fallback) plus three-frame `64×36` visual verification. `--reject-duplicates` (with optional `--overwrite`) warms the cache unlocked, takes the workspace lock, marks confirmed duplicate members `reject`, and records undoable `.media` history (`history undo --scope media`). `--record-trim-moments` warms the cache unlocked, appends deduplicated `.trim` moments onto each keeper clip, and records undoable `.timeline` history (`history undo --scope timeline`). Passing both `--reject-duplicates` and `--record-trim-moments` fails lock-free with `E_USAGE` (exit 2). `Scripts/media_versions.py` runs `media versions --confirm` in a temporary workspace to inspect real folders.

Use `media moments analyze [--scope all|filtered|selection|current] [--force] [--dump-signals PATH]` to extract SoundAnalysis/loudness audio and Vision camera-motion/subject/face/saliency visual signals for workspace videos lock-free into `AnalysisCache`, reporting active suggestions (excluding already-kept moments) and optionally writing raw per-bin signals to `--dump-signals`. Use `media moments add SECONDS [--start S] [--end S] [--label TEXT]` to add a moment to the current video. Times are on the edited timeline. If you omit the bounds, the range starts two seconds before the point and ends three seconds after it, clipped to continuous visible footage. `media moments list [--file PATH] [--state suggested|kept|dismissed|all]` runs lock-free, combines committed moments with cached automatic suggestions, reports both original source times and the fragments still visible after cuts, and includes a clip `interest` summary. Use `media moments set ID` with `--start`, `--end` or `--state kept|dismissed` to update a committed moment or promote/dismiss a cached suggested moment by its deterministic ID, and `media moments remove ID` to delete a committed moment. Use `media moments keep-only [--file PATH] [--state auto|kept|all] [--dry-run]` to ripple-delete footage outside active moments while preserving section speed rates; `--dry-run` runs lock-free (warming cold caches when needed to match live execution), while a live run records undoable `.timeline` history (`history undo --scope timeline`).

Use `media missing list` to inspect missing workspace media paths along with `hasEdits`, `hasMoments`, `hasMark`, and an optional `suggestedSample` when a bundled sample matches. Use `media missing relink MISSING REPLACEMENT` to relink a missing path (including orphan decision, moment, mark, or enhance records into `files` while preserving pending redo history). Use `media missing dismiss [PATH] [--all]` to remove missing-media entries and clear orphaned history and `cameraLogTags` references; dismissing a path that still exists on disk fails without modifying the workspace.

Moments retain their source timestamps through speed changes. A hold divides a crossing moment into two visible fragments. Add or adjust a range within playing footage. Use `history undo --scope timeline` and `history redo` for direct moment commands.

Production preset settings accept `fill` values `color`, `blur`, and `matte`. For a matte, `matteWidth` is a fraction of the shorter output edge from 0 to 0.2 (default 0.04). `matteColor` is a six-digit RGB colour (default white). For example, pass `--settings '{"fill":"matte","matteWidth":0.05,"matteColor":"242424"}'`.

Timeline splits snap to the nearest video sample timestamp. Video plans preserve rational preset frame rates. Check plan warnings for crop trimming to even dimensions and text font substitutions.

MKV playback can create a prepared MOV in the macOS cache directory. MKV export temporarily holds both a native video and the remuxed result on the destination volume.

For a target-size export, pass a byte cap in the production preset settings, for example `--settings '{"targetBytes":100000000,"audioMode":"mono","audioKbps":64}'`. Video settings accept `audioMode` values `automatic`, `stereo`, `mono`, and `none`. Use `audioKbps` to set the AAC rate per audio track. If the exact bitrate is unavailable, the encoder uses the highest supported rate within the budget. If the reader or writer refuses the selected passthrough route, export reports a setup error. Passthrough requires neutral audio edits, an unchanged playback timeline, full duration and automatic channel selection. AAC also needs a known source bitrate within the target. Linear PCM can pass through to a MOV master without an AAC target. Target-size plans report the source-to-target ratio, estimated video size, planned dimensions and frame rate, and a quality-loss category. Target-size photos use JPEG. Select PNG with a pixel dimension to constrain a lossless image. A completed job reports the measured file size in `metadata.actualBytes`.

For scene rendering of a Sony RAW still, use `grade input camera-raw`. Video generation frame references with no explicit input inherit the media default, including a detected Apple Log tag. They accept `tint`, with zero as the default for older requests. A style layer can include `halation` beside glow and grain. Look-import results expose ramp analysis, a suggested role, warnings and approximated preset operations. Input styles accept 3DL and Hald tables as well as cube and CLF/CTF files.

Export settings accept `fillColor` for colour fill and `matteColor` and `matteWidth` for borders. A matte sets `padding` even when source and output aspects match. Supported plans accept `dynamicRange=hlg` for HDR video, `colorSpace=display-p3` for stills, `bitDepth=16` for PNG, and `viewing=bt1886` for still viewing. Set `codec=h264` to select eight-bit SDR on YouTube presets.

### Edit and batch examples

Use `timeline speed ID|INDEX RATE` with a segment UUID or its zero-based index in `timeline list`. Rates accept decimals and fractions from 0.1× to 16×. A rate of `1` restores normal speed. Use `timeline freeze SECONDS [--duration SECONDS]` to hold a source frame at an edited time. The default hold is two seconds. The result includes `freezeID`, which you can pass to `timeline delete`. The list reports `kind`, `rate`, and the source and edited bounds of each section. Transport steps retimed clips on the output frame grid.

Retimed MOV and MP4 exports use pitch-preserved audio and silence during holds. Timed text stays at its edited timestamp. Target-size delivery and MKV input or output are unavailable for retimed export.

`shots detect PATH` scans a native video locally for hard cuts. It can run without a workspace. Each boundary includes the source timestamp as seconds and as an integer value and timescale. The confidence is a heuristic score. Use `--sensitivity low|balanced|high` and `--min-shot-seconds N` to filter findings. The reusable scores are stored in the local `shots.heuristic` analysis cache. Pass `--no-cache` to skip cache reads and writes.

`shots split PATH --from-detect` applies the detected source timestamps in one workspace edit. Use `--at SECONDS,...` instead to snap specified source times to nearby frames. Existing cuts and times outside playing footage are reported as skips. The split preserves the edited clock, rates, and holds. Use `history undo --scope timeline` to undo the group.

In a headless `ui action sequence`, run `detect-shots` and `accept-shot-splits` to inspect the same steps as the Timeline menu. Pass `"value":null` for these actions in a sequence. A Shift-B key event also runs detection.

```sh
"$cli" --workspace "$session" timeline split 1.2
"$cli" --workspace "$session" timeline list
"$cli" --workspace "$session" edit recipe '{"picture":{"exposure":0.5,"contrast":0.1}}'
"$cli" --workspace "$session" edit recipe '{"textOverlays":[{"kind":"watermark","content":"Studio","position":[0.84,0.10]}]}'
"$cli" --workspace "$session" export batch --scope filtered --recipe '{"look":"mono","picture":{"saturation":-0.15}}'
```

Recipe fields that are omitted retain their existing settings. A Picture recipe changes only the adjustments present in that object. Provide an empty layer or overlay array to clear it. Brush points use normalized coordinates with the origin at the lower left. Text positions use the same convention within the output frame. A text overlay accepts `scaleX` and `scaleY` multipliers from 0.125 to 8. Each axis defaults to 1 when omitted. Set a title's `background` to an object with `red`, `green`, `blue`, and `alpha` components from 0 to 1 for a colored card, or omit it for a transparent title. Video overlay times are seconds on the edited timeline.

When the directory is omitted, `export run` saves to `export/` beside each source and `export batch` saves to `export-batch/`. A batch recipe applies to its output jobs and leaves the items’ saved edits intact. For full-length single video exports, choose a production preset such as `--preset custom`.

If a queue worker exits during publication, the next worker verifies the recorded file identity and size. A confirmed rename can complete the job. An occupied path without matching proof is preserved and reported for inspection. A staging or delivery error caused by insufficient space or quota pauses affected jobs. A bounded `export wait` reads committed queue snapshots while the writer works.

For larger batches, pass a UTF-8 file manifest with `--files-from PATH`. It accepts a JSON array, one path per line, or NUL-separated paths. Relative entries resolve beside the manifest. Use `--files-from -` to read stdin and resolve relative entries from the current directory. A manifest can reference media outside the workspace. Export planning, batch export and Automation read the camera input tag for manifest-only clips. An explicit saved or folder input still takes precedence. Repeating a path queues it once. Missing or incompatible input paths appear in `skipped`. Alternatively, `--scope all` addresses every registered item. Use `--recipe-file` and `--settings-file` to reuse JSON inputs.

```sh
"$cli" --workspace "$session" export batch "$scratch/out" \
  --files-from assets.json --recipe-file recipe.json --settings-file settings.json --dry-run
"$cli" --workspace "$session" export batch "$scratch/out" \
  --files-from assets.json --recipe-file recipe.json --settings-file settings.json --enqueue
"$cli" --workspace "$session" export wait JOB_ID_1 JOB_ID_2 --seconds 180
```

A dry run resolves jobs and estimates without creating files. Omit `--enqueue` to wait for all jobs in one command. Use `lutty-cli text presets` to list text preset IDs. In a recipe, `{"textOverlays":[{"preset":"copyright","content":"© Studio"}]}` starts with the built-in preset and overrides the text. To stack styles, give each entry its own strength. For example, `{"styleLayers":[{"styleKey":"warm","strength":0.25},{"styleKey":"mono","strength":0.65}]}` applies Warm first and Mono second. Set `"enabled":false` to keep a style in the stack while bypassing it.

### Shot matching

```sh
"$cli" --workspace "$session" grade match apply --reference hero.arw --file clip.mp4 [--reference-time 2.5] [--reference-mode graded|source] [--shot 2] [--strength 1] [--tone-strength 1] [--color-strength 1] [--skin-aware|--no-skin-aware] [--skin-protection 0.65] [--dry-run] [--no-cache]
"$cli" --workspace "$session" grade match show [--file PATH] [--shot ID|INDEX]
"$cli" --workspace "$session" grade match set [--file PATH | --scope SCOPE] [--shot ID|INDEX] [--strength N] [--tone-strength N] [--color-strength N] [--exposure EV] [--warmth N] [--tint N] [--contrast N] [--skin-aware|--no-skin-aware] [--skin-protection N] [--enabled true|false] [--dry-run]
"$cli" --workspace "$session" grade match remove [--file PATH | --scope SCOPE] [--shot ID|INDEX] [--dry-run]
```

`grade match apply` matches the exposure, white balance, tone and colour of each target (or one shot with `--shot`) to a reference still or video frame and stores an editable Shot Match layer. Omitting both `--skin-aware` and `--no-skin-aware` uses auto mode (enables Skin-Aware when Vision detects faces in target or reference). Frame statistics cache under `shots.match-stats` (`--no-cache` skips it); real `grade match apply` runs pre-warm `AnalysisCache` unlocked before taking the workspace lock, while `--dry-run` resolves camera log tags in memory without locking or writing to `AnalysisCache`. Explicit `--reference-time` values in a non-ripple timeline gap fail with `E_SHOT_MATCH`. The JSON lists the computed exposure, warmth, tint, contrast, tone curve and 2×2 chroma matrix per target. Warmth, tint and contrast use the same normalized −1…1 scale as `picture set`; `grade match set` sets fine-tuned effective values directly across the full effective ranges (warmth and tint −2…2; exposure −4…4 EV; contrast −1…1) without mid-range clamping, and `remove` clears the layer. `show` reads without locking the workspace. Each change is one Styles history entry, `grade show` includes `shotMatch`, and recipes carry it in the `match` group (recipe version 5, used only when a match is present).

Automation v11 `.resolveWhenAvailable` steps re-solve `.graded` references against the saved workspace reference grade across `automation preview`, `automation apply`, `automation run`, and `export batch --workflow`, falling back to the recorded layer when no reference grade is available or the reference cannot be read. In a headless session, `ui action open-match-picker` opens Styles with the inspector revealed and reports `matchPicker: true`; `ui action toggle-match-reference` reports `matchReference: "side-by-side"` when the current file has a match. Shortcut keys `⌥M` and `⌥V` respect selection, Shot-scope gap/busy gating, and viewer compare availability, while Escape ends an active `matchReference` comparison when not editing text, cropping, or on suppressed tabs. The guided tutorial id is `shot-match`.

### Reuse recipes, pick media, and grab frames

```sh
"$cli" --workspace "$session" recipe save 'Editorial' editorial.json --groups styles,picture,crop
"$cli" --workspace "$session" edit recipe --recipe-file editorial.json --groups picture --scope selection
"$cli" --workspace "$session" media mark pick --scope current
"$cli" --workspace "$session" media list --mark pick
"$cli" --workspace "$session" export batch --scope picked --recipe-file editorial.json
"$cli" --workspace "$session" export frame "$scratch/frame.png" --time 2.5
```

### Cull a shoot

```sh
"$cli" --workspace "$session" media cull analyze --scope all
"$cli" --workspace "$session" media cull groups --sensitivity normal
"$cli" --workspace "$session" media cull list --filter issues --sort quality
"$cli" --workspace "$session" media cull auto-pick --dry-run
"$cli" --workspace "$session" media cull reject-flagged --blurry --utility
"$cli" --workspace "$session" export batch --scope picked --recipe-file editorial.json
```

`media cull analyze [--scope all|filtered|selection] [--force]` scores stills and videos on the device with Apple Vision and Accelerate: noise-compensated sharpness, per-channel and face-aware exposure, face capture quality, closed eyes and, on macOS 15 or later, neural aesthetics and utility detection (screenshots, receipts, documents), with a heuristic utility fallback on macOS 14. Videos are scored from five frames between 10% and 90% of their length using Lutty's video decoder and each clip's resolved input profile (including container log tags and HDR tone mapping). Results go to the analysis cache under `media.cull` and shared raw vectors under `media.feature-print` (see `analysis status|clear`), keyed by source and resolved input profile, and leave the workspace untouched. `aestheticsAvailable` is `false` on macOS 14, where the score uses sharpness, faces, exposure and heuristic utility detection.

`media cull list [--filter all|unreviewed|picks|rejects|best|issues] [--sort quality|group|name]` and `media cull groups [--sensitivity tight|normal|loose]` report scores, issues (`blurry`, `eyesClosed`, `overexposed`, `underexposed`, `utility`) and near-duplicate burst groups with each group's best item. Both analyse uncached items first. Groups join items taken within 60 seconds of each other that look alike.

`media cull auto-pick [--sensitivity …] [--overwrite] [--dry-run]` marks each group's best item `pick` and the rest `reject`. `media cull reject-flagged [--blurry] [--utility] [--eyes-closed] [--exposure] [--overwrite] [--dry-run]` marks flagged items `reject`; with no issue flags it uses `--blurry --utility`, and closed eyes count only with `--eyes-closed`. Without `--overwrite`, items that already have a mark keep it. Each command records one `media` history entry; `history undo --scope media` reverses it. `--dry-run` lists the changes and writes nothing.

In headless `ui action`, `cull-mode --value on|off|toggle` switches Cull mode on the Media page and loads cached `media.cull` results without running Vision. In Cull mode, `key` handles ⌥C (Cull mode), G (burst stacks), F (Eye Loupe), I (quality overlay), ⌥Space (compare with the burst's best) and ⌥← and ⌥→ (step within a burst); outside Cull mode those keys are declined with "Only in Cull mode". P, X and U then move `current` to the next item under the active filter. The state reports `cull` and `marks`. The `cull` tutorial steps are `tab:media`, `cull:enter`, `mark:pick` and `cull:select-picks`.

The app’s Edit Recipes menu reads and writes the same versioned file. Portable recipes can include `styles`, `picture`, `crop`, `auto`, `match`, `audio` and `text` groups. When importing a recipe that references an external style, first import the LUT or style file. Recipes identify imported styles by a content fingerprint so renaming the style file keeps it usable. A recipe with a creative look in its own slot or a preset with an external LUT uses version 2. The recipe records the content fingerprint of each referenced preset LUT, and replay requires the same contents. Recipes with Text and Watermarks or the copy-specific crop and Auto behavior use version 3. A recipe with a stored Personal Auto offset in its Auto group uses version 4. A recipe with smart masks on style layers or a Shot Match layer (`match` group) uses version 5. A recipe with custom adjustment brush layers or tonal-range RGB uses version 6. Recipes without these versioned fields use version 1. Use `--groups` to apply selected edit groups. A crop recipe with no stored variants preserves the target’s per-aspect crops. The `picked` scope selects marked media in the current workspace.

`edit copy-from PATH` copies saved edits from one item in the workspace to the current item. Use `--scope selection`, `filtered`, `picked` or `all` for multiple targets. A plain copy applies Styles, Picture and Auto, with brush masks omitted and Auto measured per target. Use `--groups crop,audio,text` to choose other groups. Crop carries the aspect and refits on each target. Audio copies between video items. Each item reports `applied` and `skipped` groups. Use `--dry-run` to see the same list before saving changes.

`edit enhance` runs Colour and loudness normalization for the current item by default. Auto Frame (`frame`) straightens and crops, so it runs only when named: use `--steps colour,frame,audio` to choose steps. The `E` key in `ui action` and Enhance on Open use the same defaults. Use `--file PATH` for one registered source, or `--scope selection`, `filtered`, `picked` or `all` for multiple sources. Each result lists the steps in execution order, with a state (`applied`, `ok`, `off` or `unavailable`), a summary and the changed fields. With `--dry-run`, the command returns the proposed decisions without saving the workspace. An Automatic loudness target uses Podcast (−16 LUFS) for the CLI check. When it enables normalization, the saved decision still follows the export target.

For existing items, `edit enhance --off frame,audio` saves steps to skip on later runs. Use `--on` to clear those choices. These flags preserve the current framing and audio settings. For `colour`, they set the saved Source Auto mode. Both flags support the usual scopes and `--dry-run`. On an open folder, `workspace defaults --enhance on` opts into Enhance on the next `media open`. Use `edit enhance --unedited` to run the same eligibility rule on demand. Each step is attempted once per file revision. `--dry-run` leaves both edits and attempt records untouched.

`auto bias list` shows Personal Auto preferences. Set one with `auto bias set '{"warmth":0.12}' [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video]`. Optional `--strength` scales the offset from 0 to 1 (`0` mutes the matched key without falling back to a less-specific rule). Use the matching camera, profile and kind with `auto bias remove`; normalized `(make, model)` keys stay isolated from make-only or model-only keys. Enable Auto with `grade auto auto` before adjusting Picture controls, then use lock-free `auto bias save-from [PATH]` to save the nudge without modifying or locking the workspace; when capture metadata includes camera tags, it stores a camera-and-kind key. Personal Auto resolves capture metadata and copies the matching offset when Auto is enabled (`grade auto`) and keeps existing edits unchanged until you run `auto bias update [--scope SCOPE]` or apply an offset from a workflow or recipe. Use `grade show` to read the saved `autoBias`.

`export frame` saves a full-resolution graded video frame to a JPG or PNG at the requested edited time. Omit `--time` to use the saved playhead. `shortcuts list [--profile PATH]` shows the effective shortcuts. `shortcuts validate PATH` reports invalid bindings or conflicts. `shortcuts export OUTPUT [--profile PATH]` writes a portable profile using the defaults or an explicit input file. All three run without a workspace.

`settings list [--section NAME] [--changed] [--search QUERY]` lists settings from the typed registry, optionally filtered by section (`general`, `media`, `editing`, `audio`, `export`, `record`, `unify`, `models`, `ai`, `privacy`, `keyboard`, `tools`, `appearance`, `advanced`), overridden entries (`--changed`), or search query (`--search`). `settings get KEY` inspects one setting's effective value, default, type, bounds/choices, flags, and override state. `settings set KEY VALUE` validates and writes an override (removing the override when set back to the default). `settings reset [KEY | --section NAME | --all]` restores defaults for one key, one section, or all settings. `settings export OUTPUT` writes a new versioned overrides-only JSON file (`E_EXISTS` if the output path already exists). `settings import PATH [--dry-run]` validates and merges overrides from a regular settings JSON file up to 1 MiB, listing `changes` and `unknownKeys` without modifying state on `--dry-run`. All six run without a workspace, store overrides at `~/Library/Application Support/Lutty/Settings/overrides.json` (or `LUTTY_SETTINGS_DIR`), refuse corrupt, oversized, or future-version files without overwriting them, and never alter rendered pixels of saved edits.

`ui action key --profile PATH --value '{"key":"p","command":true}'` resolves a binding with the app’s shortcut registry. A `sequence` action runs a JSON array of `{"action":"…","value":…}` objects on one headless session. It supports style clicks, reset, overlay deletion, timeline cuts and deletions, and undo or redo. Read the result’s `history` sequence numbers to select an entry. These simulations return the resulting state to the caller and leave the workspace file untouched.

`picture retouch add --x 0.35 --y 0.5 --radius 0.01` heals a spot from a nearby patch. Coordinates are fractions of the oriented source from the lower left. Radius is 0.0015–0.075 of the long edge. Use `--mode clone` to copy the source directly, `--source-x` and `--source-y` together to specify its centre, and `--feather` or `--opacity` in 0–1 to change the blend. `picture retouch set ID` accepts the same options and keeps the existing settings you omit. Spots are stored with the edit and rendered before Auto and framing.

Use `text list`, `text add`, `text set ID JSON` and `text remove ID` for saved overlays. Each accepts `--file PATH`. Add can start from a `text presets` ID and override content, normalized lower-left position and timing. A video title with no explicit range starts at the current playhead and runs for up to three seconds. Set merges the supplied fields, keeping the overlay ID and stack order. Use `null` for `start` or `end` to clear that bound. Video times are edited seconds.

Overlay content can contain tokens, which are filled in for each item when it is rendered: `{date}` (`yyyy-MM-dd`), `{time}` (`HH:mm`), `{date:PATTERN}` and `{time:PATTERN}` (a valid UTS #35 date/time pattern of up to 64 characters with at least one field symbol; single-quoted literals `'...'` and escaped apostrophes `''` are supported), `{place}` (the saved place name, never coordinates), `{name}` (the file name without its extension), `{camera}` and `{index}` (the 1-based position in the filtered media list, including saved-place search filters). Write `{{` and `}}` for literal braces. Dates and times use the capture time zone when the file records one, otherwise the local time zone. An unknown token, an invalid date/time pattern, or a token with no value, such as `{place}` on an item with no saved place or `{date}` on undated or MKV media, renders as nothing. `text add` and `text set` store the content unchanged, so recipes, history and Automation keep the tokens. `text list` returns the raw `overlays` and a read-only `resolved` array of `{id, text, issues}` for the item (plus `"safeZoneOverlaps"` when an active safe-zone guide overlaps the overlay). `view render`, `look preview`, `look thumbnails` and exports render the same resolved text; queued exports keep the values they had when queued, so a retry renders the same text.

Use `style layers list`, `style layers add LOOK`, `style layers add-adjustment [--name NAME] [--mask whole|brush|inverseBrush] [--strength N] [--at INDEX] [--adjustments JSON]`, `style layers move-adjustments [--controls LIST] [--fill] [--name NAME]`, `style layers set ID JSON`, `style layers move ID INDEX` and `style layers remove ID` to edit the saved style stack for the current or specified `--file PATH`. Add accepts `--strength` and `--at`, and layer indices start at zero. Set merges supplied fields, including strength, enablement, texture, mask mode, brush strokes and `adjustments`. Adjustment layers reject `vignette` and cannot be combined with a `styleKey` or `texture`. `style layers move-adjustments` transfers eligible global `picture` controls into an adjustment layer at index zero below the creative stack (promoting a non-scene-gain legacy look, keeping scene-light controls, `vignette`, active `autoBias` / `shotGrades` controls, and earlier/coupled stages global for filled-mask pixel parity). Use `style custom list`, `style custom save NAME [--layer ID] [--file PATH]`, `style custom apply TARGET [--mode only|stack|brush|brush-out] [--file PATH]`, `style custom rename TARGET NAME` and `style custom delete TARGET` to manage reusable custom adjustment snapshots (applying copies values into an independent layer so renaming or deleting the library entry leaves applied layers unchanged). `picture set`, `edit recipe` and `style layers set` also accept partial tonal `rgb` updates (`all`, `shadows`, `midtones`, `highlights` × `red`, `green`, `blue` in `−1…1`, or `null` to reset). Automation workflows carrying adjustment layers or tonal RGB use version 12, and portable recipes use version 6. A base look set through `look select` remains in place and is reported as `baseLook`.

Use `mask set`, `mask click`, `mask track`, `mask clear`, `mask status` and `mask export` to give a style layer a smart mask. Pass `--layer` with a zero-based index or layer UUID, and optionally `--file PATH`. `mask set --layer LAYER --kind whole|subject|person|click|brush|hair|skin|sky` selects the mask mode: Subject and Person run on-device Apple Vision segmentation (accepting `--person 1,2` for up to four detected people), while on stills with ImageIO auxiliary portrait/semantic mattes, `person` prefers the camera matte (`"origin": "camera"`) and `hair`, `skin`, and `sky` read those camera mattes directly without running a model. Refinement options include `--invert`, `--feather 0…1`, `--expand -0.5…0.5`, `--fine-edges on|off` (guided-filter edge refinement), and `--time SECONDS` in edited-timeline seconds (defaulting to the transport time). `mask click --layer LAYER [--point X,Y,+|-] [--points LIST] [--box X,Y,W,H] [--clear-prompts] [--invert] [--feather N] [--expand N] [--fine-edges on|off] [--time SECONDS]` runs on-device SAM 2.1 Small (`sam2.1-small`) using normalized top-left coordinates (up to 14 prompt tokens; `--point` is repeatable, `--points` uses semicolon-separated `X,Y,+|-`, `--box` takes `X,Y,W,H`), and `mask set --kind click` accepts the same prompt flags. `mask track --layer LAYER [--scope segment|clip] [--time SECONDS]` tracks Subject, Person, or Click masks across video frames into chunked LZ4 `.lmask` packs stored in `AnalysisArtifactStore`, aligned through `TimelineTimeMap` and `FrameTransformStack`, stopping cleanly at timeline cuts and detected visual scene cuts and reporting `framesTracked`, `cutsDetected`, `coverage`, and `cacheBytes`. Each command reports the model, `origin`, `prompts`, instance count, coverage, whether the mask is empty, cache status, and `sourceTime`, and records changes in history under styles. `mask status --layer LAYER` reports settings, cache status, `origin`, `prompts`, `tracked`, `trackedFrames`, `cutsDetected`, `cacheBytes`, `availableCameraMattes`, `instanceCount`, `coverage`, `matteCoverage`, `empty`, `model`, and `sourceTime` without running analysis. `mask export --layer LAYER OUTPUT.png [--time SECONDS] [--raw]` maps `--time` through `TimelineEdits` (rejecting gaps), samples tracked `.lmask` frames when tracked, applies `Fine Edges` and brush refinement unless `--raw`, and reports `tracked` and `origin`. `mask clear` returns the layer to the whole frame. Mattes cache in `AnalysisCache` (`masks.foreground`, `masks.person`, `masks.click`, `masks.camera.*`) and tracked `.lmask` packs in `AnalysisArtifactStore`. Export warns when a smart mask is empty or stops at an untracked cut/segment (when auto-tracking is off). `style layers set` and `edit recipe` accept a `smartMask` object, and `ui action` accepts `mask-select`, `mask-overlay`, and `mask-click`. Automation workflows that set smart masks use version 11, and recipes that carry them use version 5.

Use `history list` to read the workspace journal and its sequence numbers. The journal records direct Picture control, crop and geometry, Retouch, Text, style-layer, Audio, Timeline, `media mark` and mark-writing `media cull` commands. It also records compound edits, each as one entry covering every file it changed: `edit reset`, `edit recipe`, `edit copy-from`, `edit enhance`, `look select`, `look apply`, `look remove` (both the removed style-library entry and any cleared decision references), `grade input`, `grade auto`, `style auto`, `style layers add-adjustment`, `style layers move-adjustments`, `style custom apply`, `auto bias update`, and `automation apply`, including its moment changes. A compound entry has a `label` matching the app action. Its scope is `media` for `edit reset` and single-file `edit enhance`; `styles` for the `look`, `grade`, `style auto`, `style layers …`, `style custom apply`, `auto bias update` and single-file `edit enhance --off`/`--on` entries; and `batch` for `edit recipe`, `edit copy-from`, non-`current` `--scope` `edit enhance` runs (including `--off`/`--on`) and `automation apply`. Crop and geometry edits use the Picture scope; marks use `media`. Read-only forms, no-ops and dry runs leave the journal and the redo stack alone. Use `history undo`, optionally with `--scope styles|picture|text|audio|timeline|media|batch` or `--to SEQUENCE`, and `history redo`. A scoped undo is refused while a later edit to the same file changes overlapping fields, such as a later `edit reset`, a timed text overlay after a timeline edit, or a later `look remove` removing a style that the undo would restore; undo that edit first. Marks never conflict with edits. Affected fields and moments must still match the saved edit before a transaction applies. The journal keeps the latest 100 edit entries and 500 mark entries. `workspace relink` moves both undo and redo references to the replacement path.

`palette search QUERY [--limit N]` ranks commands with their shortcuts and availability. Use `--workspace FILE` to include media, imported styles and recent folders. `ui action palette --value '{"query":"Go to Picture","run":0}'` runs the result at a zero-based index within the headless session. An unavailable result returns its reason as `E_UI`. Control and Settings results return a `paletteDestination` and the destination page without setting a value. They also show the inspector (`inspector` is true in the returned state) and leave full screen when the destination is on the open page. Go to tab results leave the inspector as it is. Use `export run` to write a preset export to disk.

### OpenRouter generation

Generation commands use `OPENROUTER_API_KEY` by default and share Lutty’s local job history and spending limits. Set `LUTTY_OPENROUTER_KEY_SOURCE=gopass` to read directly from `lutty/openrouter-api-key`, then `openrouter/api-key` if the first entry is missing. This setting gives gopass precedence over the environment key. `generate key-status` displays the remote key limit and usage OpenRouter makes available. `generate budget` displays or changes the local per-job cap and rolling budget. Use `LUTTY_GENERATION_DIR` for an isolated ledger in automation.

```sh
"$cli" generate models --kind image
"$cli" generate budget --per-job-usd 0.50 --period-usd 5 --period-days 30
"$cli" generate plan request.json
"$cli" generate submit request.json --max-cost-usd 0.50
"$cli" generate jobs
"$cli" generate status JOB_ID
"$cli" generate wait JOB_ID
"$cli" --workspace "$session" generate download JOB_ID --import
```

The request JSON requires `modelID`, `kind` (`image`, `video`, or `svg`) and `prompt`. Optional fields include `provider`, `outputFormat`, `resolution`, `aspectRatio`, `duration` in seconds, `quality`, `generateAudio`, `stripReferenceMetadata`, `outputDirectory`, and `references`. A reference is an object such as `{"file":"reference.png","role":"reference"}`. Use `first_frame` or `last_frame` where the selected video model supports those roles. Relative reference and destination paths resolve beside the request file. If omitted, the destination is `generated/` in the workspace folder or in Lutty’s application data. Reference metadata stripping defaults to enabled.

A video-frame reference records `seconds`, `input`, `rendering`, `technicalLUT`, `exposure`, `warmth` and `tint`. When a CLI request file omits `input`, Lutty resolves the source media profile. Previously stored reference objects decode a missing input as Display. The default rendering is Standard, with no technical LUT and zero exposure, warmth and tint.

A plan makes no paid generation request. It returns the provider, approved price bound when available, and quote expiry. A submission requires an explicit positive maximum dollar amount and checks both local caps. The returned local job UUID is used for status, waiting, and downloads. `generate status` reads local history without a key. With a key, it can refresh remote state. `--import` adds editable files from a completed download to the specified CLI workspace. SVG jobs can return an editable PNG derivative alongside the original.

For image cleanup, choose a model that accepts image references. To clean up one video frame, supply a reference such as `{"file":"clip.mp4","role":"reference","videoFrame":{"seconds":2.5,"input":"slog3Cine"}}`. The time is measured on the source clip. The JSON input values for video are `display`, `slog3Cine`, `slog3Gamut3` and `appleLog`. The corresponding CLI profile arguments are `display`, `slog3-cine`, `slog3-gamut3` and `apple-log`. Lutty sends a metadata-free JPEG with the selected input profile applied.

For full-clip cleanup, use model `black-forest-labs/flux-video-edit`, kind `video`, and one reference such as `{"file":"clip.mp4","role":"source_video"}`. The source MP4 must be at most 15 seconds and 50 MiB. Lutty prices the job from the source duration and sends the full source file after approval, including its audio and embedded metadata. The provider returns a separate video. [OpenRouter FLUX Video Edit](https://openrouter.ai/black-forest-labs/flux-video-edit)

Use `generate cleanup` to build the same request directly from a file.

```sh
"$cli" generate cleanup photo.ARW --target photo --model bytedance-seed/seedream-4.5
"$cli" generate cleanup clip.mp4 --target frame --model bytedance-seed/seedream-4.5 --time 2.5 --input slog3-cine --mode color
"$cli" --workspace "$session" generate cleanup clip.mp4 --target clip --model black-forest-labs/flux-video-edit --mode custom --prompt "Remove the dust speck in the upper-right corner."
```

These commands return a quote. Add `--max-cost-usd AMOUNT` to authorize submission through the same budget checks as `generate submit`. The default mode is `denoise`. Use `--mode color` for color restoration or give `--prompt TEXT` to supply your own instructions.

### Audio editing

Use these commands with a workspace that has a video selected.

```sh
"$cli" --workspace "$session" audio show
"$cli" --workspace "$session" audio set '{"voiceMode":"isolate","normalizeLoudness":true}' --scope current
"$cli" --workspace "$session" audio set '{"lowMidDB":2,"leftEQ":{"bassDB":4},"rightEQ":{"highMidDB":-3}}'
"$cli" audio presets
"$cli" --workspace "$session" audio preset voice --channel both
"$cli" --workspace "$session" audio waveform --bins 128
"$cli" --workspace "$session" audio profile [--file PATH | --scope SCOPE] [--track SPEC] [--no-cache]
"$cli" --workspace "$session" audio match [--file PATH | --scope SCOPE] [--mode off|levels|tone] [--reference PATH] [--keep-reference] [--speech-target LUFS] [--ambience-offset DB] [--max-boost DB] [--track SPEC] [--dry-run] [--no-cache]
```

Waveform bins use edited time. For stored speed changes and holds, the waveform reads the retimed PCM and keeps holds and gaps flat.

With Normalize enabled, `loudnessTarget` accepts `social` (−14 LUFS), `podcast` (−16 LUFS) and `broadcast` (−23 LUFS). Set it to `automatic` or `null` to follow the export preset. Automatic chooses Social for YouTube, Instagram and WhatsApp, and Podcast elsewhere. The production export plan includes the resolved `loudnessTarget` when normalization is enabled.

The EQ bands are `bassDB`, `lowMidDB`, `midDB`, `highMidDB`, and `trebleDB`. A top-level band writes to both channels. Nested `leftEQ` and `rightEQ` values override individual channels. Set an override to `null` to inherit the shared gain. `highPassHz` accepts values from `20` to `200` Hz (or `null` to clear). Audio edits also travel with portable recipes through the `audio` group. Audio cleanup runs locally.

`audio profile` and `audio match --dry-run` run read-only without taking the workspace lock. `--track SPEC` accepts a positive integer track ID or a JSON object mapping clip paths or basenames to track IDs when automatic primary-track selection finds ambiguous multi-track audio (selection fails closed rather than guessing). `--keep-reference` requires `--reference` and leaves the reference clip's edits unchanged; when `--reference` points outside the target scope, keeping the reference unchanged is enforced automatically. Applying `audio match` revalidates source revisions and snapshots before committing a single `.audio` history entry (no-op runs leave history unchanged).

### Record and Composite

`record` commands and workspace-free `composite` commands need no workspace. Pass `--workspace FILE` to `composite plan`, `composite frame`, or `composite run` to apply saved per-file Lutty edits (input profile, crop, geometry, grade/look, timeline, and audio) from that workspace to each source.

```sh
"$cli" record devices
"$cli" record plan [--camera ID] [--microphone ID] [--display ID | --window ID | --app BUNDLEID [--display ID]] [--system-audio] [--voice-wav] [--background PATH] [--content PATH,...] [--copy-attachments] [--layout ID] [--screen-fps 30|60] [--full-retina] [--pointer-log] [--hide-cursor] [--camera-codec hevc|h264|prores] [--screen-codec hevc|h264|prores] --folder PATH [--name NAME]
"$cli" record run [same options as record plan] --duration SECONDS
"$cli" record session show FOLDER
"$cli" record session recover FOLDER
"$cli" composite layouts [--project PROJECT.json]
"$cli" composite new PROJECT.json [--session FOLDER] [--camera PATH] [--screen PATH] [--content PATH,...] [--background PATH] [--voice PATH] [--music PATH] [--layout ID] [--width N] [--height N] [--fps FPS] [--name NAME] [--force]
"$cli" composite source PROJECT.json --action add|update|remove [--id ID] [--path PATH] [--role ROLE] [--label LABEL] [--offset SECONDS] [--gain GAIN] [--mute true|false] [--input-profile PROFILE]
"$cli" composite scene PROJECT.json --action add|update|remove|cut|focus|title-card|cut-redo [--id ID] [--time SECONDS] [--duration SECONDS] [--layout ID] [--focus ID] [--secondary ID] [--name NAME] [--transition cut|crossfade] [--transition-seconds SECONDS] [--title TEXT] [--subtitle TEXT] [--speaker TEXT] [--date TEXT] [--background-hex HEX] [--redo-id ID]
"$cli" composite audio PROJECT.json [--primary-voice ID] [--music-duck-db DB] [--fade-in SECONDS] [--fade-out SECONDS] [--ceiling-db DB]
"$cli" composite output PROJECT.json [--width N] [--height N] [--fps FPS] [--container mp4|mov] [--codec h264|hevc|hevc10|prores|prores-hq] [--dynamic-range sdr|hlg] [--bitrate BPS] [--audio-codec aac|pcm24] [--end-policy hold|background] [--half-scale-preview true|false]
"$cli" [--workspace "$session"] composite plan PROJECT.json [--workflow WORKFLOW [--saved] [--library PATH]]
"$cli" [--workspace "$session"] composite frame OUTPUT.png PROJECT.json [--time SECONDS] [--workflow WORKFLOW [--saved] [--library PATH]] [--force]
"$cli" [--workspace "$session"] composite run OUTPUT.mp4 PROJECT.json [--workflow WORKFLOW [--saved] [--library PATH]] [--force]
```

`record devices` lists cameras with their active size and frame rate, microphones, permission status and, when screen recording is allowed, the displays, windows (in pixels) and apps that can be captured. It never asks for permission; without screen access it reports `screen.unavailable`. `record plan` reports the session folder, the next take, each file with its format and an estimated size per minute, the attachments and any warnings (including an unmounted destination `/Volumes/<name>`), and writes nothing. Separate several content files with commas. Pair `--app BUNDLEID` with `--display ID` to target one app on a specific display (`--window` cannot combine with `--display` or `--app`). Pass `--pointer-log` to record a 30 Hz monotonic `pointer.ndjson` telemetry sidecar alongside `session.json`, and `--hide-cursor` to suppress OS cursor baking in the screen video. An unknown `--layout` is `E_USAGE`.

`record run` records one take with the permissions already granted to whatever runs the CLI, and prints the finished `session.json`. It fails with `E_PERMISSION` if a chosen source is not allowed and `E_IO` if the destination volume is not mounted. It keeps the Mac awake, stops cleanly on Ctrl-C or SIGTERM, stops when free disk space falls to about one minute of recording, and exits with `E_RECORD` if every source fails. `camera.mov` carries the microphone; `--voice-wav` also writes a lossless `voice.wav`, marked as a duplicate. If the camera stops mid-take without `voice.wav`, the microphone continues in a new `voice.wav`.

`record session show` validates a take folder and prints its manifest (version 2: streams, `layoutID`, `attachments`, `cues`, and `pointerLogFileName`) with a summary. `record session recover` recovers an `in-progress` take folder (repairing unfinalized RIFF WAV headers and verifying stream playability), atomically updates `session.json` to `partially-recovered` or `failed`, and prints the same `{folder, manifest, validation}` payload. A missing folder is `E_IO`; a malformed manifest is `E_INVALID`; an already-finalized or actively locked take is `E_RECORD`.

`composite layouts` lists the nine built-in layouts with their numbers, stable slot IDs, normalized top-left frames and portrait aspect variants (and includes any custom layouts when `--project PROJECT.json` is passed). `composite new` creates a `CompositeProject` JSON either manually from source paths (`--camera`, `--screen`, `--content`, `--background`, `--voice`, `--music`) or via Capture handover (`--session FOLDER`, preserving exact monotonic clock offsets, duplicate camera-audio suppression when `voice.wav` is present, attachments, layout/focus/content-start/mark/redo cues, and `pointerLogFileName`). `composite source`, `composite scene`, `composite audio`, and `composite output` update the project file atomically (including scene cuts, focus cycling, title cards, Redo cut-backs, primary voice, music ducking, canvas size, codec, and HLG/SDR delivery). `composite plan` resolves deterministic scene slots, source sample ranges, and audio ducking envelopes; `composite frame` writes an atomic PNG via the shared `CompositeRenderer`; `composite run` renders video and mixed PCM audio atomically through `CompositionExportPipeline` (sharing exact pixels with live Route A preview). Both `composite frame` and `composite run` refuse existing files unless `--force` is passed. Pass `--workflow` (with optional `--saved` and `--library`) to apply v12 `composite` Automation steps during `plan`, `frame`, or `run`.

### Saved automation workflows

List and inspect workflows saved in Lutty, or export one to a portable JSON file. Saved workflows are read from `~/Library/Application Support/Lutty/Automations/workflows.json` by default. Use `--library PATH` to read a separate library. Select a workflow by its ID or name. Use an ID if multiple workflows share the name.

```sh
"$cli" automation list
"$cli" automation inspect "Studio Lighting"
"$cli" automation export "Studio Lighting" workflow.json
"$cli" automation validate workflow.json
"$cli" --workspace "$session" automation preview workflow.json --files-from assets.json
"$cli" --workspace "$session" automation apply "Studio Lighting" --saved --file portrait.jpg
"$cli" --workspace "$session" automation run workflow.json exports/ --scope picked --dry-run
"$cli" --workspace "$session" automation run "Studio Lighting" exports/ --saved --files-from assets.json --enqueue
"$cli" --workspace "$session" export wait JOB_ID
```

`validate`, `preview`, `apply`, and `run` take a portable workflow file. Add `--saved` to use a saved name or ID instead. Preview is read-only and reports compatibility for each path. Apply saves the group of edits when all chosen assets are registered in the workspace and compatible. Choose one of `--scope`, `--file`, or `--files-from` to set the targets. Preview and apply default to the current asset.

`automation run` uses the export queue and keeps workflow edits on the export snapshots. The app's Batch applies a workflow first and then exports committed edits; only the CLI applies a workflow or recipe at export time. It defaults to the workspace selection and can also render files from outside the workspace via a manifest or `--file`. The command waits for exports by default and also accepts repeatable `--preset ID` or `--set NAME` to export a multi-output set. Use `--dry-run` for output plans and per-file errors or `--enqueue` to return job IDs immediately. Batch commands still support `--workflow-file PATH` and can use `--workflow NAME_OR_ID` for saved workflows. Choose one transformation per Batch request.

Workflows that record the external LUTs used by a preset use version 3. Replay checks those fingerprints and reports a missing or changed dependency. Other workflows with reel edits use version 2. The `unify` list stores style selection, style defaults, named option changes and explicit media selections. Grade-only workflows without those dependency records retain version 1. Use `unify plan`, `unify frame` or `unify run` with `--workflow` to apply the reel steps. Use `unify recipe DIRECTORY` to save the file list and options together. An occupied recipe reports `E_EXISTS`; an I/O failure reports `E_IO`. If a save is interrupted during publication, the error identifies the recovery directory. The simulated Unify page supports `ui action unify` and reel undo and redo. Grade-only entry points report `E_AUTOMATION` for a reel-only workflow.

Workflows with moment operations use version 4. Each step applies its timeline edits first, then adds, updates or removes moments by ID. Range operations require the point to be on visible footage and clip the ends to the surrounding continuous footage. Repeated adds and updates or removals of absent IDs count as skips. Preview and apply report the resulting moments and `skippedMomentOperations` for each compatible clip. Export and Unify render commands evaluate those operations for the current run and report `unsavedMomentSteps`. Applying a workflow saves its grade and moment changes together.

Workflows that change a Personal Auto offset use version 5. In a step, an omitted `autoBias` preserves the item's offset, `null` clears it, and an object of Picture offsets replaces it. Version 4 recipes use the same field semantics in the Auto group. Version 6 workflows can include an `enhance` request with `steps` and an optional `automaticLoudnessTarget`. The step reruns those analyses for each source and honours saved opt-outs. When omitted, the target for the Automatic check is Podcast. Version 7 records a retouch step with the spot arrays before and after the edit. Replay requires a still with the recorded starting spots or the completed result. Portable recipes preserve the target’s spots.

Version 8 records timeline speed changes, freeze frames and cut timestamps that require precision beyond the legacy clock. The workflow applies cuts first, then updates speed and hold fields on matching source intervals. An interval ending at the original clip's end extends to the target clip's end. Cut-only workflows on the legacy clock retain their existing format.

Version 10 adds set-level `audioMatch` steps (`AutomationAudioMatchStep`) that replay stored `AudioEdits` decisions directly without re-profiling audio or reading PCM. Targets map deterministically in three tiers (`sourcePath`, `relativePath`, then unique `fileName`), failing closed on ambiguous collisions and honoring per-step `missingTargetPolicy` (`fail` or `skipMissing`). Workflows containing `audioMatch` steps require video targets (`requiresVideo`); versions 1 through 9 omit `audioMatch`.

Version 11 adds clip-level and per-shot `shotMatch` steps (`ShotMatchAutomation`). Replay applies the recorded Shot Match layer by default, so the reference file is not needed; `resolveWhenAvailable` re-solves against the reference when it is readable, keeps fine-tune offsets, and falls back to the recorded layer otherwise. Workflows without a match step keep their earlier version.

Version 12 adds `composite` steps (`AutomationCompositeStep`) recording committed Composite layout switches (with optional playhead timestamp), output settings, audio settings, and title card insertions (including `shiftTimeline`). Use `composite plan`, `composite frame`, or `composite run` with `--workflow` (or run from Workflows in the app) to replay them deterministically; workflows without `composite` steps keep their earlier version.

### Unify videos

```sh
"$cli" unify styles
"$cli" [--workspace "$session"] unify plan [PATH...] [--files-from PATH | --scope SCOPE] [--style STYLE] [--options JSON | --options-file PATH]
"$cli" [--workspace "$session"] unify frame OUTPUT.png [PATH...] [--time SECONDS] [same input and option flags]
"$cli" [--workspace "$session"] unify run OUTPUT.mp4 [PATH...] [same input and option flags]
```

`unify styles` lists the eleven styles with their IDs, titles, SF Symbol icons, descriptions and recipe defaults. The list also includes canvases, transitions, motions, other option values and the default options. The IDs are `slideshow`, `screensaver`, `day-vibe`, `night-vibe`, `party-vibe`, `cinematic`, `memories`, `noir`, `highlights`, `before-after` and `beat-sync`. `capabilities` reports the same IDs under `unifyStyles`. The app's style grid uses the same definitions.

Choose the media in one of three ways. List paths in the order they should play, pass a manifest with `--files-from`, or use `--scope current|selection|filtered|picked|all` with a workspace. Manifests follow the batch conventions. They accept a JSON array, lines or NUL-separated paths, relative entries resolve beside the manifest, and `-` reads stdin. Repeated paths are kept once in both cases. Every input must exist and be a supported photo or video. If any input is missing or unsupported, the command fails with `E_MEDIA` without dropping it, because plan segments refer to inputs by position. The `inputs` array in each result gives that order, and `segment.item` indexes it.

With `--workspace`, each file uses its saved decision, including imported looks and LUTs, input profile, Auto, crop, picture, text, timeline and audio edits. Files without a saved decision use the workspace defaults. Without a workspace, each file uses the default interpretation for its type. Unify commands only read the workspace. They never change it.

Options are a partial JSON object. Omitted fields take the defaults, and fields left `null` or omitted use the style's recipe. Unknown keys, wrong types and values out of range fail with `E_USAGE` and a specific message. `--style` overrides the `style` field. A relative `audio.soundtrack` in an `--options-file` resolves beside that file. Inline options resolve it from the current directory. Fields:

| Field | Values (default) |
|---|---|
| `style` | A style ID (`slideshow`). |
| `canvas` | `landscape-1080` (default), `landscape-4k`, `portrait-1080`, `square-1080`, `portrait-4x5`. |
| `fps`, `framing`, `codec`, `draft` | `24`, `25`, `30` (default) or `60`. `blur-fill` (default), `fill` or `fit`. `h264` (default) or `hevc`. `draft: true` renders at half size and a lower bitrate. |
| `photoSeconds`, `maxClipSeconds`, `fullClips` | Seconds per photo (0.5–60), clip cap (1–600), or `fullClips: true` to never cap. |
| `trim` | `{"mode":"none|fixed|audio","startSeconds":0,"endSeconds":0}`. `fixed` removes seconds from each clip's start and end. `audio` removes leading and trailing silence. |
| `transition`, `transitionSeconds`, `motion` | `cut`, `dissolve`, `fade-black`, `slide`, `flash`. Use 0–5 seconds. `none`, `gentle`, `drift`, `push`, `punch`. |
| `order`, `seed` | `given` (default), `date` or `shuffle`. A shuffle is repeatable for the same `seed`. |
| `styling`, `vibeStrength` | `vibe` (default) replaces each item's look with the style's look over its crop and picture edits. `keep-edits` uses each saved grade as it is. Strength ranges from 0 to 1. |
| `beforeAfter`, `beatSync` | Turn on the Before / After wipe or beat-synchronized cuts for any style. |
| `title`, `endCard` | `{"title":"…","subtitle":"…","seconds":3,"background":"black|picture"}`. |
| `captions` | `none` (default), `date`, `name`. |
| `targetSeconds` | Fit the total length (2–7200). Highlights defaults to 30. |
| `audio` | `{"clipAudio":"style|keep|mute","normalize":true,"noiseReduction":0.25,"soundtrack":"music.m4a","soundtrackVolume":0.8,"duck":true,"fadeOutSeconds":2}`. |

`unify plan` analyzes the media and returns `inputs`, the resolved `options`, the `plan`, per-file `items` and the analyzed `soundtrack`. Its `duration` is the soundtrack loop period, measured from time zero to the last audio track’s end. It can be shorter than the video container. Beat Sync repeats beats on that same period. The plan includes its size, fps, duration, frame count, audio, tempo, whether Beat Sync was applied and warnings. Its segments include timing, transitions, source ranges, looks, motion, comparison timing and beat counts. `items` report each file's size after cropping, duration, audio, brightness, capture date, whether it has edits, and its first and last audible times. `summary` repeats the key plan fields. Plan warnings never fail the command. For example, Beat Sync without a soundtrack, or a soundtrack with no steady beat, uses regular pacing and reports why.

A saved Unify commit contains `files.json` and `options.json`. Replay it with `unify run output.mp4 --files-from files.json --options-file options.json`. Media reports round `fps` to the nearest integer within 0.001 fps or to three decimals otherwise. When rounding changes the value, `measuredFps` holds the original rate.

`unify frame` writes the composed canvas at a timeline time to a new JPG or PNG. Without `--time`, it uses the middle of the first segment. `unify run` renders the plan to a new `.mp4`. It waits until the movie is finished, then reads back the actual width, height, duration, fps, frame count, audio and file size. The result also includes the plan it rendered. Both commands fail with `E_EXISTS` if the output path exists, including a dangling symlink. They check before analysis and again when publishing. Lutty stages the encode in an owner-private directory, using local temporary space for destinations such as ExFAT. It first attempts an exclusive rename. On volumes that lack it, Lutty creates the destination exclusively and copies the movie, then checks its identity. An interrupted copy may leave a visible partial file. The error identifies the path to inspect. Cancellation before a file is published or retained returns `E_CANCELLED`. Analysis and rendering failures use `E_UNIFY`.

A mixed example with saved edits, a partial options file and a soundtrack:

```sh
cat > "$scratch/unify.json" <<'JSON'
{"style":"night-vibe","draft":true,"fps":24,"photoSeconds":2.5,"maxClipSeconds":2.5,
 "title":{"title":"Unify parity","seconds":1.5},
 "audio":{"soundtrack":"click-120.wav","clipAudio":"keep"}}
JSON
cp Samples/Media/SLog3-Cine-MovingChart.mp4 "$scratch/chart.mp4"
python3 -c 'import sys; sys.path.insert(0, "Scripts"); import cli_unify, pathlib; cli_unify.click_track(pathlib.Path(sys.argv[1]))' "$scratch/click-120.wav"
"$cli" --workspace "$session" media add "$scratch/chart.mp4"
"$cli" --workspace "$session" media select "$scratch/chart.mp4"
"$cli" --workspace "$session" grade input slog3-cine
"$cli" --workspace "$session" unify plan Samples/Media/Sony-a7IV.ARW "$scratch/chart.mp4" --options-file "$scratch/unify.json"
"$cli" --workspace "$session" unify frame "$scratch/unify.png" Samples/Media/Sony-a7IV.ARW "$scratch/chart.mp4" --options-file "$scratch/unify.json" --time 3
"$cli" --workspace "$session" unify run "$scratch/unify.mp4" Samples/Media/Sony-a7IV.ARW "$scratch/chart.mp4" --options-file "$scratch/unify.json"
```

#### Parity fixture

`Scripts/cli_unify.py fixture DIRECTORY` creates a small, reusable mixed selection with FFmpeg and runs the exact parity commands. The fixture includes `bright.png` with a saved 1:1 crop, `clip.mp4` with a 3-second 440 Hz stereo tone, `dark.jpg` with the saved Warm look, and `click-120.wav` at 120 BPM. It also writes `order.txt` and partial options files for Night Vibe, Before / After and Beat Sync, then saves the grades in `workspace.json`. The script records the exact commands in `commands.sh` and each JSON result in `results/`. It checks every rendered MP4 against its plan. Use the same ordered files, saved grades and options in the app, then compare its plan with `results/plan-*.json`.

```sh
python3 Scripts/cli_unify.py fixture "$scratch/unify-fixture" --cli "$cli"
fixture="$scratch/unify-fixture"
"$cli" --json --workspace "$fixture/workspace.json" unify plan --files-from "$fixture/order.txt" --options-file "$fixture/options-night-vibe.json"
"$cli" --json --workspace "$fixture/workspace.json" unify frame "$fixture/out/night-vibe.png" --files-from "$fixture/order.txt" --options-file "$fixture/options-night-vibe.json" --time 2
"$cli" --json --workspace "$fixture/workspace.json" unify run "$fixture/out/night-vibe.mp4" --files-from "$fixture/order.txt" --options-file "$fixture/options-night-vibe.json"
```

## Parity inventory

Plan 95 checks that every committed app edit is also available from the CLI. The full inventory is in `Tests/Resources/cli-parity.json`. It lists 335 app-side items (shortcut actions, `ui action` entries, workspace methods that record history, Automation step kinds, saved-edit fields and project types) against the 180 contract commands. Each row has a status (covered, partial or none), whether the CLI records undo history, and a proposed decision. Exemptions are proposals until the owner confirms them. Summary as of 5 December 2026:

| Area | App action | CLI | Status | Decision |
|---|---|---|---|---|
| Workspace | Open folder, recent folders, defaults, relink, reset layout | `workspace init/status/defaults/recent/relink`, `view layout-reset` | Covered; Enhance on open records no history | Extend (`media open` history) |
| Media and selection | Open, add, drop, list, sort, group, filter, info, poster, places, versions, select, move | `media …` | Partial: no `media select --clear` or `--scope`; dropping a style records no history | Extend |
| Marks and culling | Pick, reject, clear; cull scores, groups, auto-pick | `media mark`, `media cull analyze/list/groups/auto-pick/reject-flagged` | Partial: `media mark` has no `--dry-run` | Extend |
| Moments | Find moments, add, adjust, keep or dismiss, play moments only, keep only moments, remove | `media moments analyze/list/add/set/remove/keep-only` | Partial: `set` has no `--label` | Extend |
| Styles and layers | Import, inspect, remove, select, apply; custom adjustment brushes, tonal RGB, custom style library, layer stack, brush and smart masks | `look …`, `style layers …`, `style custom …`, `mask …` | Partial: `look apply --dry-run` takes the lock; smart masks via `mask …`; no image-file masks | Extend |
| Grades and My Auto | Input, Auto modes, My Auto save, update, clear | `grade show/input/auto/analyze`, `auto bias …` | Partial: no per-item clear; `auto bias update` has no `--dry-run` | Add `auto bias clear`; extend |
| Picture and Auto Style | 14 controls, reset, Auto Style | `picture show/set/reset`, `style methods/auto` | Partial: `style auto --dry-run` takes the lock | Extend |
| Per-shot grading | Per-shot Picture changes and resets | `ShotGradingCommands.swift` exists but is not registered | None | Add (register `shots grade …`) |
| Crop and geometry | Crop, nudge, Auto Frame, rotate, flip, straighten, perspective, stretch, distortion, lens, variants | `picture …` | Partial: scoped geometry has no `--dry-run`; `auto-frame --dry-run` takes the lock | Extend |
| Retouch | Add, adjust, remove, clear | `picture retouch …` | Covered | — |
| Text | Add, edit, move, remove | `text …` | Covered | — |
| Timeline and shots | Split, speed, freeze, delete, reset, detect and split shots | `timeline …`, `shots detect/split` | Covered | — |
| Audio | Settings, presets, waveform, profile, Match Audio | `audio …` | Partial: `audio set/preset` have no `--dry-run` with `--scope` | Extend |
| Recipes, copy and Enhance | Save and apply recipes, copy edits, Enhance, Reel Cover, reset all edits | `recipe save`, `edit recipe/copy-from/enhance/reel-cover/reset` | Partial: `edit recipe` has no `--dry-run` | Extend |
| History | Undo, redo, scoped undo, list | `history list/undo/redo` | Partial: dropping a style file (`media drop`) and Enhance on open (`media open`) are not recorded | Extend |
| Automation | List, inspect, export, validate, preview, apply, run | `automation …` | Partial: `automation run --dry-run` takes the lock | Extend |
| Viewer and transport | Pages, layout, zoom, pan, playback | `view …`, `transport …`, `palette search`, `shortcuts …`, `tutorial …` | Covered; focus, hover scrub and clipboard actions are app-only | Exempt (app-only) |
| Export | Presets, plan, run, split, carousel, batch, frame, preview, queue, Quick Export, Post Notes, cover export | `export …`, `notes get/set/clear` | Partial: `export batch --dry-run` takes the lock | Extend |
| Jobs | One view across export, generation, Automation, Unify, Photos and media | `export queue/wait/cancel/retry`, `generate jobs/status/wait` | Partial: no view across kinds | Add `jobs list/cancel` |
| AI Generation | Models, plan, submit, jobs, download, budget | `generate …` | Covered | — |
| Unify | Styles, plan, frame, run, recipe | `unify …` | Covered | — |
| Record, Composite, Stream | Capture devices, plan, record, cues, pointer log, review handover; Composite projects, scenes, title cards, audio, output, plan, frame, export | `record devices/plan/run/session show/session recover`, `composite layouts/new/source/scene/audio/output/plan/frame/run`, `view page record --section` | Partial: Capture and Composite Stage 1 covered; Stream (`recordStreamTab`) not built yet | Add Stream in plan 83; Stream on-air hardware action exempt |
| Apple Photos | Import from Photos, Save to Photos | None | None | Exempt (system picker and app permission) |

## On-device model inventory

`models list`, `models fetch`, `models remove` and `models verify` work without a workspace. List filters include `--status installed|available|bundled|system|all` and `--feature denoise|auto-frame|voice-isolation|smart-masks|depth-effects`. Each entry reports its delivery and runtime availability. Core ML models `≤ 100 MB` (`sam2.1-small` at 93.89 MB for Smart Masks and `depth-anything-v2-small` at 49.82 MB for Depth Effects) ship bundled in release builds (`Lutty.app/Contents/Resources/Models/` and sibling `Lutty_Models.bundle`) alongside the bundled `rnnoise` denoiser (2.85 MB). When loaded from the bundle, `models list` reports `"delivery": "bundled"`, `"status": "bundled"`, `"bundledBytes"`, and top-level `totalBundledBytes`, works offline with zero network access, and is included by `--status bundled` (`--status installed` lists only user-installed downloads). The RNNoise entry also reports its pinned version, compressed size, SHA-256 and licence.

In unbundled developer builds, downloadable entries report `status` (`notInstalled`, `partial`, `installed` or `corrupt`), the pinned and installed versions, `downloadBytes`, `installedBytes`, `partialBytes`, components, platform support and licence. The result also gives the store directory and `totalInstalledBytes`, `totalBundledBytes`, `totalPartialBytes` and `totalStagingBytes`. Unbundled downloads are fetched file by file from Apple's Core ML conversions on Hugging Face at pinned commit revisions; every file is checked against its pinned size and SHA-256 before it is assembled and compiled for this Mac. Set `LUTTY_BUNDLED_MODELS_DIR` to point to another bundled models directory, or set it to `none` or `off` to disable bundled lookup and force download-only behaviour.

`models fetch ID... | --all [--force]` downloads, verifies, compiles and installs missing models, skipping bundled and system models (reporting `reason: "bundled"` for bundled Core ML packages). Progress goes to standard error. An interrupted download resumes from the partial file on the next fetch. `--all` skips models this Mac can't run. The result lists `fetched` (with `action`, `downloadedBytes`, `installedBytes`, `compileMilliseconds` and `path`), `skipped` and `failures`. When any model fails, the command exits 1 with the error envelope and still includes the full result. `models remove ID... | --all` deletes installed downloads and reports `removed`, `skipped` (reason `notInstalled`) and `freedBytes`; explicit removal of bundled or macOS system models is refused (`E_MODEL_NOT_REMOVABLE`), active leased models refuse removal (`E_MODEL_IN_USE`), and `--all` skips bundled entries.

`models verify [ID...]` validates bundled entries (including all bundled Core ML models against their install `receipt.json` and pinned manifest digests) and installed downloads by default, and reports requested system engines as skipped. For a download or bundled Core ML package it recomputes the compiled model digest recorded at install and checks the recorded file digests against the pinned manifest. Every selected model is checked; `valid` is false when any check fails, and the command then exits 1 with the full result.

The user store lives in `~/Library/Application Support/Lutty/Models`, shared with the app under file locks. Set `LUTTY_MODELS_DIR` to use another directory, or `LUTTY_OFFLINE=1` to refuse downloads. Model errors use `E_MODEL_NOT_FOUND`, `E_MODEL_MISSING`, `E_MODEL_CHECKSUM`, `E_MODEL_RUNTIME`, `E_MODEL_NOT_REMOVABLE`, `E_MODEL_IN_USE`, `E_MODEL_OFFLINE`, `E_MODEL_UNSUPPORTED`, `E_MODEL_UNTRUSTED_HOST`, `E_MODEL_UNSAFE_PATH` and `E_DISK_SPACE`.

`analysis status [--feature FEATURE]` reports the shared cache’s row count, payload bytes and byte limit. `analysis clear [--feature FEATURE]` removes cached records and returns the number removed. Both commands work without a workspace. Use `--feature media.metadata` for capture metadata. The default directory is `~/Library/Caches/Lutty/Analysis`. Set `LUTTY_ANALYSIS_CACHE_DIR` to another directory or to `off`. Storage errors in these commands use `E_ANALYSIS_CACHE`.

## Guided tutorials and updates

```sh
dist/lutty-cli tutorial list
dist/lutty-cli tutorial show video
dist/lutty-cli tutorial verify video events.json
dist/lutty-cli updates list
dist/lutty-cli updates show latest
```

`tutorial show` returns the numbered steps, exact action IDs, and completion recap used by Help in the app. Guide IDs are `video`, `photo`, `batch`, `workflows`, `unify`, `cull` and `shot-match`. Steps that work on bundled examples list their base names in `samples`.

`updates list` summarizes each release section from `CHANGELOG.md` (with `version`, optional `date`/`displayDate`, `isUnreleased`, and `changeCount`). `updates show VERSION` accepts `latest` (first released version), `v0.9.0` or `0.9.0`, or `unreleased`, and returns its concise change titles and summaries as shown under **Help | Updates**. These commands run without a workspace or a visible app window.

`tutorial verify` reads a JSON array of observed action IDs, such as `["tab:media", "example:video", "play"]` or, for Batch, `["tab:batch", "select:2", "apply-kind:Enhance", "apply"]`. Count steps such as `select:2` and `reel-add:3` record that the selection or reel holds that many of the step's samples. Only the action expected at the current step advances the sequence. The result gives the completed step count, ignored event count, next step when pending, and completion status. Send the final `export` event after the output is ready to match the app’s completion behavior. These commands run without a workspace or a visible app window.

## Tests

Requires the bundled video and LUTs, the checksum-verified Sony RAW fixture, and FFmpeg tools. The scripts use fresh temporary workspaces. Direct command tests and batch tests inspect actual media outputs.

```sh
./Scripts/fetch-samples.sh
swift test
python3 Scripts/test_cli.py --suite prototype
python3 Scripts/test_cli.py --suite full
python3 Scripts/test_cli.py --suite full --match unify
```

The prototype suite checks the basic workflow and output collisions. The full suite checks the design, including complete exports, queue control, style formats, and headless interactions. Any pending or failed case makes the full suite exit nonzero.

Native visual tests are opt-in because they open Lutty windows on the desktop. The headless suites do not launch the app. With the app bundled, run one screenshot or the visual suite when you want to use the desktop for testing.

```sh
dist/lutty-cli ui screenshot "$scratch/looks.png" \
  --app dist/Lutty.app --page looks --file Samples/Media/Sony-a7IV.ARW --look Samples/Looks/Warm.cube
python3 Scripts/test_cli.py --suite visual
python3 Scripts/test_cli.py --suite full --with-ui
```

The visual suite captures each tab and a second grade for comparison. It writes its PNGs to `dist/cli-visual/`. The `content` backend captures the app content with the rendered viewer frame. The `window` backend captures the macOS window and uses Screen Recording permission. `auto` selects the backend from the current permission state. Native gestures remain separate acceptance cases. The `view render` command writes only the media viewport and runs without opening a window.
