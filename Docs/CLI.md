# Lutty CLI contract

The complete command list and usage lines live in [commands.md](commands.md), generated from the `lutty-cli` command contract (`Sources/LuttyCLI/Contract.swift`). Run `Scripts/dev docs` to regenerate [commands.md](commands.md) after changing commands or to settle any merge conflict in it.

`lutty-cli help` prints the command grammar. `lutty-cli capabilities` returns the same command inventory, export preset definitions, `unifyStyles`, and runtime `frameProcessing` support as JSON. The CLI and app share the same rendering engine. CLI workspaces store automation state in a user-specified JSON file, independent of the app's session.

## Quick start

```sh
./Scripts/samples/fetch-samples.sh
./Scripts/dev build --profile complete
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

For a debug CLI binary without packaging `Lutty.app`, run `cli=$(./Scripts/dev build --profile cli --print-bin-path)`.

The direct `frame SOURCE OUTPUT` and `export SOURCE OUTPUT` commands work without a workspace. They accept `--lut FILE` and an optional `--input PROFILE` override (legacy flag `--slog3` is a video-only shorthand for `--input slog3-cine`, mutually exclusive with `--input`), and `frame` accepts `--time SECONDS`. Without an override, both read the camera tag and apply the viewer's media defaults.

Use `--input hlg` or `--input pq` (or `grade input hlg|pq` in a workspace) to interpret a video with a missing or incorrect transfer tag. Display input follows the frame's HLG or PQ tag when present. Input profiles are independent of export `dynamicRange=hlg`.

## Automation protocol

Pass global options (`--json`, `--workspace FILE`, `--project PATH.luttyproj`) before the command. Each structured command writes one JSON object with `version: 1`, `ok`, and either `result` or `error`. Direct `frame`/`export` commands print an output path unless prefixed with `--json`. Help prints text.

| Exit | Meaning |
|---|---|
| 0 | Command ran. A batch can include individual failed jobs; check `result.failures` and each job's `status`. |
| 1 | Operational failure (`E_MEDIA`, `E_LOOK`, `E_EXISTS`, `E_WORKSPACE`, `E_PLAYBACK`, `E_SCREENSHOT`, `E_PLACES`, `E_UNIFY`, `E_CANCELLED`, `E_OPERATION`, and domain codes listed below). Also when an export job failed, was cancelled or wrote no file, or its disk is paused because it was full: `result.outputs` still lists the files that were written. |
| 2 | Invalid command, argument, or option (`E_USAGE`). |
| 3 | Recognized operation or option is pending (`E_NOT_IMPLEMENTED`; `error.message` is the feature ID). |

- `help COMMAND` describes one command and `help --all` all of them, always as JSON: `id`, `usage`, `status`, `arguments` (`min`, `max`), `options` (`name`, `takesValue`, `repeatable`, `values`), `changes`, `dryRun` and `projectKinds`. `help --all` also lists every error code. `changes` is `none`, `edits` or `depends` (on the options or arguments). It covers projects, workspaces, settings, saved libraries and the camera, not output files: a command listed as `none` can still write or replace the file you name. The older `frame SOURCE OUTPUT` and `export SOURCE OUTPUT` aren't in the list.
- Capability statuses are `ready`, `partial`, and `planned`. Partial commands run supported options and return exit 3 for the rest. Pending requests leave workspace state untouched.
- Relative paths resolve against the caller's working directory unless noted (manifest and request-file paths resolve beside the file). Pass filenames with spaces as one shell argument.
- The workspace lock serializes mutations on the same workspace. Read-only commands also work on a project currently open in Lutty using what was last saved, returning a `note` saying so; mutating commands stop with `E_PROJECT_LOCKED`.
- Preview operations and export planning leave decisions unchanged. `debug info` omits local file paths.
- Stable payload fields: `media list` returns `items`, `count`, `current`; `grade show` returns the item decision; render commands return an absolute `output`, dimensions, and playback timestamp when applicable; `export plan` returns `preset`, `jobs`, `skipped`; `export run` returns per-job results and a failure count; visual captures return `output`, `page`, `window`, `backend`.
- Queue cancellation may report `cancelling` until the worker releases the encoder and temporary files; use `export wait` to observe completion. If a destination fills up, jobs on that volume pause until the failed job is retried.

## Find Frames

Run **`lutty-cli help frames`** (`frames --help`, `frames help`) for the complete agent workflow. `lutty-cli --json help frames` returns the guide, option names, local FFmpeg and semantic model availability, and supported modes. Leaf `--help` prints the usage from `capabilities`.

```sh
# Search offline and inspect surrounding dialogue
lutty-cli frames find --srt Film.en.srt --text "come home" --context 1

# Embedded subtitle streams (read before MKV preparation)
lutty-cli frames tracks Film.mkv
lutty-cli frames find Film.mkv --track 3 --text "come home"

# Dry-run picks, contact-sheet review, and replay from a saved plan
lutty-cli frames extract Film.mkv ./stills --srt Film.en.srt --cue-id 19 \
  --around 2.5 --count 5 --distribution normal --dry-run
lutty-cli frames extract Film.mkv ./stills --srt Film.en.srt --text "come home" \
  --all-matches --around 4 --pick diverse --count 3 \
  --sheet-only contact.jpg --save-plan picks.json
lutty-cli frames extract Film.mkv ./keepers --plan picks.json

# Exact times, random window, per-shot, consecutive/strided frame runs, credits, and Moments
lutty-cli frames extract Film.mp4 ./exact --at 62.125,00:02:03.500
lutty-cli frames extract Film.mp4 ./near --at 01:25 --around 3 --count 7 --random --seed 42
lutty-cli frames extract Film.mp4 ./story --from 60 --to 90 --pick per-shot --contact-sheet
lutty-cli frames extract Film.mp4 ./run --at 62.125 --count 8 --step-frames 1
lutty-cli frames extract Film.mkv ./stride --track 3 --cue-id 19 --anchor end --count 6 --step-frames 4
lutty-cli frames extract Film.mp4 ./credited --at 62.125 --credit-title 'Film (2026)' --credit-srt Film.en.srt
lutty-cli --project Film.luttyproj frames extract ./marked --moments kept --render edited

# Film and book looks, or treating an existing still
lutty-cli frames extract Film.mp4 ./stills --at 62.125 --style restored --strength 0.7 --book-style editorial --book-strength 0.55
lutty-cli frames treat original.jpg treated.jpg --still-colour video --lut Film.cube --strength 0.3 --book-lut Book.cube --book-strength 0.4
```

- **Search:** Accepts SRT/WebVTT sidecars in UTF-8 or BOM-marked UTF-16 (Windows-1252 fallback emits a warning). `--srt DIRECTORY` searches immediate subtitle files in path order. Embedded tracks (`--track`) and MKV need FFmpeg and ffprobe. `--text` is case-insensitive literal matching (`--regex` or `--adjacent` optional). `--cue` is the printed cue number; `--cue-id` is the file-order ID (use it when cue numbers repeat). No hits succeeds with an empty list. Extraction requires at least one target, and an explicit 1-based `--match N` or `--all-matches` when multiple cues match.
- **Timing:** Times accept seconds, `MM:SS.sss`, or `HH:MM:SS.sss`. Single points pick the nearest real frame. Intervals are end-exclusive; `--count` defaults to `1` for exact points or `best`, `5` per interval, and all for `per-shot`. `--around 2.5` spans 2.5 s on each side (5 s total); alternatively use `--before S`, `--after S`, `--during-cue`, or `--from`/`--to`. Positive `--subtitle-offset` moves cues later. `--anchor start|middle|end` defaults to `middle`, and `--offset S` shifts the anchor. `--moments kept` uses source points unless `--moment-ranges` samples their spans. Uniform spacing uses bin midpoints; `normal` uses truncated quantiles with σ = width/6 unless `--sigma` is given (both reproducible). `--random --seed N` draws seeded samples.
- **Sequences:** `--step-frames N --count K` starts at the nearest presentation sample and steps by N source frames even on VFR footage. `K` includes the first frame and must be `1–200`; short runs stop at video end with a warning. Requires a readable-timestamp source and excludes edited output, time windows, and smart ranking.
- **Credits & subtitles:** Off by default. `--credit-title` draws a compact top-right label fitted to the text with whole-second elapsed time (edited time for `--render edited`; the plan retains frame precision). Dialogue from `--credit-subtitle`, `--credit-srt`, or `--credit-track` uses the line active at the resolved source frame (with `--subtitle-offset`) in bottom-centre light grey italic with a dark outline and no bar, wrapping up to 2 lines before truncating; silent frames stay clean with subtitles alone. Fonts default to Charter (`--credit-font`, `--subtitle-font`); `--credit-scale` runs `0.75–1.5` (default `1`). Credits render even without `--include-text`. Plan replay requires the same subtitle file revision.
- **Render & colour:** Omit `VIDEO` in a project/workspace to use the current video. `--render` defaults to `source`; `edited` applies the grade and uses edited timeline times while subtitle/Moment anchors stay source-relative (keep smart searches within a continuous shot on edited ranges). `--include-frame-fx` enables paused temporal FX. `--still-colour auto` preserves decoded display values on ordinary SDR Rec.709 and untagged display video, while edited, log, HDR, and other tagged spaces keep managed conversion (`srgb` forces managed conversion; `video` explicitly matches SDR video; both write sRGB; older plans keep their original conversion). `frames treat` accepts JPEG/PNG, defaults to `srgb`, and requires a new output path (use `video` once on an older colour-managed SDR extraction; leave ordinary photos and matched stills at default). Each look layer takes a display-referred `.cube` file or style (`original`, `restored` moderate contrast, `print` shadow lift/separation, `rich` deeper colour, `editorial` restrained shared curve); layers default off, strengths run `0–1` (default `1`), applied colour → film → book → credits. Plans verify LUT content on replay.
- **Ranking:** Omit time selectors to rank the whole video. `--pick` modes: `sample` (default), `best` (quality), `diverse` (variety), `per-shot` (cuts), `portrait` (faces), `cinematic` (aesthetics), `reaction` (face/timing heuristic; cannot reliably identify a listener), `storyboard` (coverage), `visual`, and `personal`. `--reference FILE` matches a still; `--favourites DIR --pick personal` ranks against liked stills. `--visual` uses a local OpenCLIP model (configured like semantic media search); without it, falls back to Apple Vision English subject labels and face size with a warning (no checkpoint is bundled or downloaded). `--limit` defaults to `600` candidates per target (max `1200`). Weights (`--quality`, `--relevance`, `--diversity`, `--proximity`) run `0–1`.
- **Files & results:** `--format png|jpeg` chooses still format; `--contact-sheet` writes `contact-sheet.jpg`, `--sheet PATH` names a custom sheet, and `--sheet-only PATH` skips individual stills. Existing directories get numbered sets (`frames-2.json`, `-2` filenames, `setNumber`). `frames.json` and `--save-plan` store replayable plans (omit unwanted entries from `picks` before replay; dialogue is omitted unless `--include-text` is passed; keep plans private as they may contain paths and search terms). Replay checks source and edit identity, regenerates safe filenames, and refuses overwrites (`E_EXISTS` on existing sheet/plan paths). `--dry-run` writes nothing (caches may warm). `result.picks` carries requested time, render time, source seconds, rational render timestamp (`value`, `timescale`), 0-based target `groups`, filename, and optional ranking evidence; multiple groups can share one image.

## Collections

Named, ordered choices of photos and exact film frames saved in a Photo & Video or Reel project. Every command requires `--project` and files already in the project; editing a collection never alters files, their edits, or other collections.

```sh
lutty-cli --project Book.luttyproj collection create "Autumn Book"
lutty-cli --project Book.luttyproj collection add "Autumn Book" cover.jpg garden.jpg
lutty-cli --project Book.luttyproj collection add "Autumn Book" Film.mov --at 62.125,00:02:03.500
lutty-cli --project Book.luttyproj collection add "Autumn Book" Film.mkv --plan picks.json --picks 1,3
lutty-cli --project Book.luttyproj collection move "Autumn Book" 5 --to 1
lutty-cli --project Book.luttyproj collection look "Autumn Book" --source Film.mov --style print --strength 0.6
lutty-cli --project Book.luttyproj collection undo
lutty-cli --project Book.luttyproj collection export "Autumn Book" ./book --contact-sheet
```

- Names are case-insensitive and unique per project. `collection show` reports each file as `ready`, `missing`, or `changed`.
- `collection add` appends (or inserts at `--position N`), skips pictures already present (`alreadyThere`) unless `--repeat` is passed, and defaults photos to project edits and film frames to original unless `--edits` overrides (a saved plan keeps its own choice).
- `PICTURE` is a 1-based position or an ID from `collection show`. Pinned pictures keep their position when others move. `collection set --focus X,Y|centre` is the part of a picture to keep when a proof page is filled (0 to 1 from the top left). Notes are never exported.
- `collection look` applies a whole-collection look; `--source` sets a per-file look underneath; `--picture` overrides specific pictures on `--layer film|collection`. `--strength` alone adjusts the current look; `--clear` returns to the shared look or none.
- `collection source` switches all of a file's pictures between edited and original (`--edits`), sets a film's credit (`--title`), or accepts a replaced film (`--accept`, only when every chosen frame stays at the exact same timestamp).
- `collection search` searches sibling and embedded subtitles, words shown on screen (skip with `--no-text`), and pictures when a search model is installed, returning `seconds` for `collection add --at` (none for photos) and `coverage` (tracks read, `textInterval`, `pictureInterval`, and unsearched items).
- `collection undo`/`redo` persist with the project.
- `collection export` writes numbered full-size stills without overwriting; missing or changed files stop export unless `--skip-missing` is set (listed in `omitted`).
- `collection page` saves how the PDF proof is laid out (paper, orientation, one picture, pairs or a contact sheet, whole or filled, margin, captions, credits). `collection proof` writes that review PDF (not print-ready; at first A4 landscape, 15 mm margins, one whole picture per page); the same options change one run only. `lowResolution` flags pages with a picture under 150 ppi, and `lowResolutionPictures` names them.
- `collection style` keeps named page styles outside any project, with page setup and credit type but never file names, titles, dialogue, or notes. `style apply` is one undo step; a missing font stops it unless `--font` names an installed one. `LUTTY_PAGE_STYLES_PATH` or `LUTTY_PAGE_STYLES_DIR` moves the styles.

## 3D objects in Photo & Video

Use a local project and a fresh output path. The example assumes the [spatial fixtures](../Samples/Spatial.md) are present. Read the session UUID from the first response. Inspect before committing to reconstruction.

```sh
lutty-cli project init Dice.luttyproj --kind edit --folder .build/spatial-fixtures/dice
lutty-cli --project Dice.luttyproj spatial prepare .build/spatial-fixtures/dice --name Dice
lutty-cli --project Dice.luttyproj spatial inspect "$SESSION"
lutty-cli --project Dice.luttyproj spatial recipe "$SESSION" choices.json
lutty-cli --project Dice.luttyproj spatial reconstruct "$SESSION"
lutty-cli --project Dice.luttyproj spatial export "$SESSION" Dice.glb --preset glb
lutty-cli --project Dice.luttyproj spatial export "$SESSION" Dice.html --preset html
lutty-cli --project Dice.luttyproj spatial export "$SESSION" Website --preset website
lutty-cli --project Dice.luttyproj spatial room Study --preset game
```

- If photos are omitted, prepare uses the selection. Use view UUIDs with `spatial select` and `spatial group`. Inspect reports missing files, included views and linked camera positions after reconstruction. Input analysis estimates overlap from thumbnails. Check uncertain views by hand.
- `spatial set SESSION --width-metres NUMBER` sets export scale along X. Use `unknown` to clear it. `--mask on|off` changes the next reconstruction. Edits support `history undo` and `history redo`. Exported files remain on disk.
- Use `spatial replay choices.json FOLDER` to analyse matching filenames in a new session. Add `--reconstruct` to build it. Recipes and explicit relinking require unique basenames. Review that the files are the intended originals. These JSON recipes are specific to 3D.
- Reconstruction uses Apple Object Capture. Progress goes to stderr. Ctrl-C cancels. `--resume` reuses a completed artifact or rebuilds from saved views. Inspect surfaces and scale before delivery.
- Use `lutty-cli help spatial` for the full inventory. Room presets are `game`, `exploration` and `assets`. The [app guide](README.md#make-a-3d-object-from-photographs) covers viewer controls and network requirements.

### Work with video, models and surveys

Run these examples with a Photo & Video project. Choose new output paths. See [command options](commands.md) for transforms, lighting, crop and filter settings.

```sh
lutty-cli --project Shoot.luttyproj spatial video orbit.mov --samples 48
lutty-cli --project Shoot.luttyproj spatial mesh-inspect object.glb
lutty-cli --project Shoot.luttyproj spatial mesh-export object.glb mobile.glb --preset mobile --lod 1
lutty-cli --project Shoot.luttyproj spatial survey-preview scan.laz depth.png --depth
lutty-cli --project Shoot.luttyproj spatial survey-measure scan.laz 0 10
lutty-cli --project Shoot.luttyproj spatial level-set chair --finish oak
lutty-cli --project Shoot.luttyproj spatial level-export Study --preset game
lutty-cli --project Shoot.luttyproj spatial gallery-zip Tour.zip object.glb mobile.glb --guide guide.json
```

Use identical filters for inspection and measurement. Point indices start at zero and distances use source coordinates. LAZ needs local LASzip or PDAL. Use `spatial level-undo`, `level-redo`, `level-recipe` and `level-replay` for scene edits. For model recipes, use `automation validate choices.json` and `automation apply choices.json --file MOVIE_OR_FOLDER` with the project. Validation alone does not check the media.

Use `spatial review-local SESSION` for suggestions or `spatial review-export SESSION evidence.json` to keep the report. Only `spatial review-handoff SESSION previews.json VIEW... --consent` packages JPEGs for external review. Choose 1–16 included view IDs. Check visible information before sharing. No service receives the file automatically.

## Preview a website

Double-click portable HTML to open it offline. For a Lutty website folder or a generated Game or Exploration site, run one of the following.

```sh
lutty-cli preview ./Website
lutty-cli preview ./Website --port 8080 --no-open
```

The command opens the default browser unless you pass `--no-open`. Read `result.url` from the JSON response for the full local address. Use Control-C to stop. The server binds only to 127.0.0.1, chooses an available port by default and serves a snapshot of the known Lutty site files. Restart after editing. The CLI also accepts a portable HTML file. No project or internet connection is required.

## Clip sequences

A clip sequence turns one long video in a Photo & Video or Reel project into numbered short clips. It is saved in the project and never changes the video. Every command requires `--project`.

```sh
lutty-cli --project Lesson.luttyproj clips find Lesson.mp4 --split silence --lead-in 0.4 --lead-out 0.4 --min-length 2 --short merge
lutty-cli --project Lesson.luttyproj clips set Lesson.mp4 1 --title "Introduction" --start 0.5 --end 18
lutty-cli --project Lesson.luttyproj clips export Lesson.mp4 ./clips --name "{index:02} - {title}" --dry-run
```

- A clip is named by its position from 1 or its ID. Times are seconds in the original video. `clips merge` joins a clip to the next only when they follow each other in the video.
- `clips undo`/`redo` cover every clip change in the project and persist with it.
- `clips titles` gives each clip without a typed title one from its first sentence, from a saved transcript, then subtitles. It never transcribes; with neither it fails `E_NO_SPEECH`. `noSpeech` lists clips in which nothing is said, and `clips show` marks these titles `titleSuggested`.
- `clips options` saves the name pattern, shapes, captions and title card; the same options on `clips export` apply to that run only.
- `--title-card on` opens each titled clip with its title for 2.5 s (half the clip if under 5 s) without changing length, sound or captions. `--title-style` takes `opening-title` (default), `editorial-title`, `chapter-title`, `black-card` or `color-card`.
- `clips export` uses the video's own grade, cuts, speed changes, text and sound, writes an `.srt` beside each video with captions on, and never replaces files. Names can use `{index}`, `{index:02}`, `{title}`, `{source}`, and `{shape}`; with several shapes and no `{shape}`, names end in the shape. A shape the preset can't make is a `problem` and the others go ahead; a `note` says when `original` gets bars.
- Shared records the finished videos from a Clip Sequence export, even if a later clip fails. Reopen the entry to make an independent project from the film and saved sequence. Keep external subtitles and other supporting files available. A dry run adds no entry.
- `clips chapters` prints or writes a chapter list for the whole edited film, starting at `0:00`, and warns about fewer than three chapters, chapters under 10 seconds, and clips that start in the same second (only the first is kept).
- `clips contents` lists or writes a CSV of the included clips: number, title, start, end, length, and the file names of a first export into an empty folder. It never overwrites.

## Media, culling, moments, and search

- **Workspace & folders:** `media open` replaces the previous folder's files while keeping files added individually (`media add`/`drop`). Opening a folder with `workspace defaults --enhance on` runs Enhance on newly opened items; `workspace defaults --analyze on|off` (stored per folder, excluded from per-file `inheritedDefaults`) runs unlocked cache-backed metadata, cull, and moment signal analysis on `media open`/`add`/`drop` without network calls or model downloads, emitting `"analysis"` in JSON (`newlyAnalyzedCount: 0` when cached).
- **RAW + JPEG pairs:** A RAW and its camera JPEG/HEIF count as one picture named by the RAW (`pair` names the sibling; marks cover both). `media pair both` splits them; `media pair one` rejoins them. A JPEG with its own edits stays listed separately.
- **Stars & marks:** `media list` reports `stars` (5 for a pick, otherwise camera stars) and `cameraStars`. Camera stars are read once when a photo enters the workspace (5 stars makes it a pick); clearing a mark later is remembered without modifying the file. `media mark 5` aliases `pick`. `media select --clear` clears selection while keeping the current file.
- **Info & metadata:** `media info` reports container, tracks, decoder availability, conversion warnings, flags (which leave user marks untouched), oriented dimensions, transfer, audio tracks, camera make/model, coordinates, saved `place`, byte size, `fileCreated`, `captured` (UTC ISO 8601), `utcOffset` (seconds), `captureTimeAssumesLocalZone` (true when a zone-less timestamp used local time), and `cameraStabilisation` when the camera already steadied the clip (`picture stabilize` then adds a `note`, and `edit enhance` leaves stabilisation off).
- **Listing & filtering:** `media list` runs lock-free on a workspace snapshot and applies its flags only to the current call (unlike `media filter`, which saves workspace filter state); all filter flags must match before grouping, and items with unknown metadata fail filters on that field. Sort rules: `captured` oldest first (undated last); `duration`/`size` largest first; `score`/`burst`/`interest`/`moments` (cached lock-free, no decoding) highest first (missing/zero last); `stars` highest first. `--group` returns a `groups` array (title, item count, duration, items); `--group day` uses stored capture offset when present. `--search` also matches saved place names (never raw coordinates) offline. Duration bounds (`--min-seconds`, `--max-seconds`) are inclusive. Flags: `too-short` (< 1 s), `duplicate` (non-keeper version-stack duplicates), `accidental` (blurry/utility from Cull).
- **Places:** Plain `media places` is lock-free with zero disk or network I/O, grouping located items into 2 km clusters. `--resolve` sends only cluster centres rounded to 3 decimal places, paces lookups, and saves names. Passing both `--resolve` and `--clear` fails lock-free with `E_USAGE`.
- **Clip versions:** `media versions` groups native videos with matching camera make, model, and UTC capture second; within 0.1 s of the longest clip, earliest `fileCreated` wins `keeper`. Plain, `--confirm`, and `--dry-run` are lock-free and write nothing. `--confirm` uses primary non-spatial audio (ShazamKit custom catalogue with 50 ms RMS cross-correlation fallback) plus three-frame 64×36 visual checks. `--reject-duplicates` marks confirmed duplicates `reject` (skipping already-marked items unless `--overwrite`) in `.media` history; `--record-trim-moments` appends deduplicated `.trim` moments on the keeper in `.timeline` history. Combining both fails with `E_USAGE`. Use `Scripts/probes/media_versions.py` to inspect real folders.
- **Missing media:** `media missing list` reports `hasEdits`, `hasMoments`, `hasMark`, and `suggestedSample`. `media missing relink` relinks orphan decisions, moments, marks, and enhance records while preserving redo history. `relink-folder` matches missing files uniquely by filename plus recorded size and modified time (or parent folder name if unrecorded), reporting `relinked`, `notFound`, `unclear`, and `skipped`. `dismiss` clears orphaned history and `cameraLogTags` and refuses paths that still exist on disk.
- **Search & similarity:** Filename search works offline without models. `media similar` defaults to cached Apple Vision feature prints. Semantic search and `style suggest` stay inert unless `LUTTY_SEMANTIC_MODEL_DIR` points to a local model directory (otherwise semantic queries fail `E_MODEL_MISSING` and hybrid returns filename results with `"semantic": "unavailable"`). No semantic model ships or downloads.
- **Moments:** `media moments analyze` writes SoundAnalysis/loudness and Vision signals lock-free to `AnalysisCache`. `media moments add` uses edited timeline seconds and defaults to `[t-2s, t+3s]` clipped to continuous visible footage (ranges must lie within playing footage). `list` runs lock-free, combines committed moments with cached suggestions (Sony Shot Marks appear as `user`-origin suggestions without analysis), and reports source times, visible fragments after cuts, and clip `interest`. `media moments set ID` updates a committed moment or promotes/dismisses a cached suggested moment by its deterministic ID. Moments preserve source timestamps across speed changes; a hold splits a crossing moment into two fragments. `keep-only` ripple-deletes outside active moments while preserving segment speeds (`--state auto`, the default, keeps committed `kept` moments if any exist, else suggested moments; `--dry-run` warms cold caches lock-free; live commits `.timeline` history).

### Culling a shoot

```sh
"$cli" --workspace "$session" media cull analyze --scope all
"$cli" --workspace "$session" media cull brackets
"$cli" --workspace "$session" media cull groups --sensitivity normal
"$cli" --workspace "$session" media cull list --filter issues --sort quality
"$cli" --workspace "$session" media cull auto-pick --dry-run
"$cli" --workspace "$session" media cull reject-flagged --blurry --utility
"$cli" --workspace "$session" export batch --scope picked --recipe-file editorial.json
```

- `media cull groups` reports Best Moment reasons. Use `media cull auto-pick --keep FILE` to override the choice for one burst. Review faces and camera ratings before accepting a suggestion.
- `media cull brackets` inspects the full import for isolated, consecutive Sony ARWs shot within two seconds at fixed aperture, ISO and focal length. The `brackets` array lists three exposures about two stops apart, ordered short, reference and long. Each entry in `cleanBursts` lists 3–8 equal exposures in capture order. `nightBursts` needs at least two short frames and longer frames at 2–8 times their shutter duration, with 3–8 frames total. Missing or inconsistent metadata can prevent a suggestion.
- `media cull proof MEMBER OUTPUT.png` accepts any original path from these lists. Choose a new output file. The SDR comparison shows the single reference on the left and the merge on the right, each at most 1536 pixels on its longest edge. Both normally use the same display curve. Use `--enhanced` to apply tone, white balance, vibrance and noise analysis to the left frame. The right half and saved merge recipe are unaffected. The proof ignores existing edits and leaves the workspace and originals unchanged.
- `media cull develop MEMBER OUTPUT.tiff` develops the full-size merge as a new 16-bit sRGB TIFF. Choose a new `.heic` path for 10-bit HDR in Rec. 2100 PQ. Both formats omit source metadata. The local JSON receipt identifies the mode, reference, contributing paths, dimensions, source orientation, shutter times and alignment offsets in upright pixels. Import the TIFF as a separate picture to edit it. Keep the RAWs to repeat the merge. An exported picture alone cannot reconstruct its inputs.
- Add `--reference PATH` to choose another source, or `--portrait on` to widen protection around motion in Night. Night requires a short reference. HDR keeps middle-exposure brightness. Save the comparison instructions with `media cull proof MEMBER proof.png --save-recipe burst.json`. Pass `--recipe burst.json` to `proof` or `develop` after reopening or moving the folder. Keep filenames unchanged and import every source. Lutty checks original bytes before replay. The recipe stores filenames, exposure times and hashes. Keep it private.
- All modes use native macOS RAW development, shared white balance and translation alignment refined to 1/16 pixel. Movement and uncovered borders retain the reference. JSON reports the mode, reference path, input paths, shutter times and the number of pixels protected against possible movement. Noise can also trigger this protection. HDR defaults to the middle exposure and also reports measured ratios, offsets, recovered highlights and unresolved clipping. Clean selects a sharp reference and averages consistent samples. Unreliable alignment, unconfirmed HDR ratios or insufficient evidence of noise reduction in Clean stop the command before it writes a file.
- `media cull analyze` scores stills and videos (5 frames between 10% and 90% length using resolved input profiles) on-device into `AnalysisCache` (`media.cull` and `media.feature-print`) without mutating the workspace, flagging `blurry`, `eyesClosed`, `overexposed`, `underexposed`, and `utility`. On macOS 15+, neural aesthetics and utility detection run; on macOS 14, `aestheticsAvailable` is `false` and utility detection falls back to heuristics.
- `media cull list` and `groups` analyse uncached items first. Default sort `pile` matches the Cull UI: in `review`/`unreviewed`, 1–4 camera-star items come first and weak ones last; bursts collapse to one entry with `members` and are omitted once any member has 5 stars. Bursts group visually similar items taken within 60 s.
- `auto-pick` gives each unsettled burst's best item 5 stars (leaving settled bursts alone unless `--overwrite`, which clears other 5-star items in the burst) and reports `pickCount`, `clearedCount`, `changedCount`.
- `reject-flagged` defaults to `--blurry --utility` when no issue flags are given (closed eyes require `--eyes-closed`), skips already-marked items unless `--overwrite`, and records one `media` history entry.

## Grading, styles, masks, depth, and retouch

- **Styles & LUT import:** `style` and `look` are compatible groups. Imports support built-in looks, 1D/3D `.cube` (including 1D shaper + 3D table, per-stage ranges, domain bounds, video-range flags), 16-bit 3DL, Hald PNG up to level 12, CLF/CTF (LUT1D, LUT3D, Matrix, Range, Log, Exponent, ASC_CDL, plus CTF Gamma sampled into a 3D table), and supported XMP, PP3, and darktable fields. Import results report ramp analysis, suggested role, warnings, and approximated operations. Technical LUTs accept `.cube`, 3DL, Hald, and CLF/CTF via `look import --role input --gamut PROFILE` and apply via `grade input PROFILE --lut LOOK`. Valid `grade input` profiles: `display`, `hlg`, `pq`, `slog3-cine`, `slog3-gamut3`, `apple-log` (log and HLG/PQ profiles require video), and `camera-raw` (scene rendering for Sony RAW stills). `--rendering` defaults to `standard` and is preserved when omitted. Valid `grade auto` modes: `off`, `default`, `auto`, `color`, `tone`.
- **Looks & linking:** `look preview` does not commit. `look compare creative` bypasses the creative slot; `normalized` also bypasses Auto. Look strengths run `0–1`. `look apply` keeps each target's crop (`--include-input` also copies video input profiles). `look link` keeps looks synced across linked files; restoring a snapshot with another look unlinks the file.
- **Picture, selective colour & Auto Style:** `picture set` updates only supplied fields; `picture reset` keeps non-picture edits. `picture curve` takes 2–8 ordered points in `0–1`. `picture colour add|list|set|remove` manages up to 8 selective-colour shifts sampled via `--at X,Y` (normalized `0–1`, optional `--time` on video) or 6-digit `--colour HEX` (rejects nearly grey with `E_COLOUR`); `--hue`/`--saturation`/`--brightness` run `-1…1`, `--range` `0.05–1` (default `0.35`), `--feather` `0–1` (default `0.5`), and `set`/`remove` accept unique UUID prefixes. `style auto`: `subtle` applies half the `balanced` estimate; `levels` uses median, tonal extremes, and brightest unclipped colours.
- **Style layers & custom styles:** Layer indices are 0-based; a base look set by `look select` stays reported as `baseLook`. `style layers add-adjustment --preset` accepts `dodge`, `burn`, `spongeSaturate`, `spongeDesaturate`, `clarity`, `sharpen`, or `soften`. `style layers set` merges supplied fields; hybrid layers combine `adjustments`, `styleKey`, `texture` (including `halation`, glow, grain) under one `strength` slider (rejecting `vignette` and `depth` inside a layer). Tonal `rgb` accepts partial updates (`all|shadows|midtones|highlights` × `red|green|blue` in `−1…1`, or `null` to reset). `move-adjustments` moves eligible global picture controls into an index-0 adjustment layer while keeping scene-light controls, `vignette`, and active `autoBias`/`shotGrades` global for pixel parity. `style custom` shares `~/Library/Application Support/Lutty/Custom Styles/styles.json`; applying copies values into an independent layer (renaming/deleting the library entry leaves applied layers unchanged) and preserves local masks in `only`/`stack`.
- **Smart masks:** `--layer` takes a 0-based index or layer UUID; `--time` is edited seconds (defaulting to transport time). `mask objects` returns indexed boxes (`index`, `label`, `confidence`, `box`). `person` accepts up to 4 people (`--person 1,2`) and prefers camera auxiliary mattes (`origin: "camera"`) on compatible stills; `hair`/`skin`/`sky` read camera mattes directly without running a model; `object` binds via `--object INDEX`, `--box X,Y,W,H`, or `--seed-point X,Y` (normalized `0–1`); `depth` reuses camera or Depth Anything V2 depth (`--near`/`--far`/`--falloff` `0–1`, `near <= far`, defaults `0`, `0.45`, `0.18`). Refinement: `--feather` `0–1`, `--expand` `-0.5–0.5`. `mask click` (SAM 2.1 Small) uses normalized top-left coordinates and up to 14 prompt tokens (`--points` semicolon-separated `X,Y,+|-`). `mask correct` adds a correction keyframe to a video `object` mask and re-tracks bounded spans around `--time`. `mask track` writes chunked LZ4 `.lmask` packs (plus `objects.track` for object masks) in `AnalysisArtifactStore`, aligned through `TimelineTimeMap` and `FrameTransformStack`, stopping at timeline and visual cuts (`mask status` reports `missing` ranges without running analysis). `mask track-brush` motion-tracks a painted brush layer; `mask duplicate-inverted` duplicates any masked layer with its inverted mask. `mask export` rejects timeline gaps, reports `uncovered` on untracked frames, and applies Fine Edges and brush refinement unless `--raw`. Export warns when a smart mask is empty or stops at an untracked cut/segment (when auto-tracking is off). Brush masks in recipes accept `whole`, `brush`, `inverseBrush` (`erases: true` restores on inverseBrush) with normalized lower-left coordinates and stroke `feather` `0–1` (1 = one brush radius soft edge).
- **Depth effects:** Uses ImageIO `"From camera"` disparity/depth on compatible stills or `depth-anything-v2-small` + optical-flow `.ldepth` stabilization on video. `depth status` is read-only. `depth analyze` defaults `--scope` to `shot` on video (`frame` on stills); `--force` re-analyzes. `depth blur` ranges: `--amount`/`--focus`/`--range`/`--highlight-boost`/`--edge-protect` `0–1` (`--focus` auto-sets `manual`; `--focus-point X,Y` uses normalized top-left `0–1` and auto-sets `point`; keyframed focus travels in `edit recipe`). `depth haze` ranges: `--amount`/`--start`/`--falloff` `0–1`, `--tint` `-1–1`. `depth export` requires a new `.png` path (`E_EXISTS` if present) and writes 16-bit grayscale PNG (`0` = near, `65535` = far).
- **Crop, Auto Frame & stabilisation:** Crop rectangles use normalized lower-left coordinates. `picture auto-frame` reports decline reasons in `summary`; video requires agreement across sampled retained footage; `--mode shape` picks the largest crop of that shape keeping faces/people. `picture stabilize` is video-only (`E_MEDIA` on stills); `--status` is read-only; `motion.source` is `camera` when Sony motion data was used (always correcting rolling shutter) else `picture` with `motion.note`; `clampedFrames` counts frames clamped by `--max-zoom`.
- **Retouch:** `picture retouch add`, `add-stroke`, `add-brush`, and `add-patch` work on both stills and videos (normalized lower-left source coordinates; `--feather`/`--opacity`/`--hardness`/`--flow`/`--strength` `0–1`; `--start`/`--end` are video-only). `add` auto-picks a nearby donor patch unless `--source-x`/`--source-y` are given (`E_RETOUCH_SOURCE` if none fits); `add-stroke` (`spot-heal|heal|clone`; `spot-heal` persists resolved `sourceOffset`) and `add-brush` (`dodge|burn|sponge|smooth|sharpen|blur|clarity|red-eye`; rejects `--source-x`/`--source-y`) take `--points` as JSON `[x,y]`/`[x,y,pressure]`/`{x,y,pressure?}` arrays; `add-patch` takes `--contour` `[x,y]`/`{x,y}` vertices. `find-dust` is read-only without `--accept`. `set` merges supplied fields and rejects flags inapplicable to the operation kind (missing IDs fail `E_RETOUCH`). Retouch renders before Auto, optical corrections, and framing, aligned through `FrameTransformStack` on stabilised video.
- **Shot matching:**
  ```sh
  "$cli" --workspace "$session" grade match apply --reference hero.arw --file clip.mp4 --reference-mode light
  "$cli" --workspace "$session" grade match set --file clip.mp4 --exposure 0.25 --strength 0.8
  ```
  Defaults come from `editing.shotMatch.*`; omitting both `--skin-aware` and `--no-skin-aware` auto-enables when Vision detects faces. Stats cache under `shots.match-stats` (live `apply` warms unlocked before locking; `--dry-run` is lock-free and cache-free). Explicit `--reference-time` in a non-ripple gap fails `E_SHOT_MATCH`. `--reference-mode light` measures before looks, matches only exposure/white balance, caps at 100% strength, and puts different-scene targets in `skipped`. `grade match set` accepts full effective ranges (`exposure` `-4…4` EV, `warmth`/`tint` `-2…2`, `contrast` `-1…1`) without mid-range clamping. `show` is lock-free.
- **Personal Auto (`auto bias`):** `--strength` scales `0–1` (`0` mutes the matched key without falling back). Normalized `(make, model)` keys stay isolated from make-only/model-only keys. `save-from` is lock-free unless `--apply-here` moves slider tweaks into Auto as one undo step (`--include-fallback` also writes a generic fallback). Existing edits stay untouched until `auto bias update` (skipped files in `skipped`/`skippedCount`) or recipe/workflow replay. `clear` removes the offset from one file without changing preferences. `picture.autoTweaks` stores tweaks added to sliders when Normalise Source is off.
- **Enhance:** `edit enhance` defaults to disjoint `tone`, `whiteBalance`, `vibrance`, plus `audio` on video. Optional steps (`denoise` and `perspective` for stills, `clarity`, `level` horizon-only, `audioClean`, `stabilise`) run only when listed in `--steps` (legacy aliases: `colour` → `tone,whiteBalance,vibrance`; `frame` → `level`). Automatic loudness checks use Podcast (−16 LUFS) while saving Automatic to follow export targets. `--off`/`--on` record per-file opt-outs without changing edits. `--unedited` applies Enhance-on-Open eligibility (each step attempted once per file revision).

## Recipes, snapshots, text, and history

```sh
"$cli" --workspace "$session" recipe save 'Editorial' editorial.json --groups styles,picture,crop
"$cli" --workspace "$session" edit recipe --recipe-file editorial.json --groups picture --scope selection
"$cli" --workspace "$session" edit recipe '{"look":"warm","auto":true,"crop":"4:5"}' --scope picked
"$cli" --workspace "$session" export batch OUTPUT --preset instagram-feed --aspect set --scope picked
```

- **Recipes:** `recipe save` without `OUTPUT` stores in the shared app library (`~/Library/Application Support/Lutty/Recipes/`); add `--groups crop --auto-frame` to analyze each target on apply. Recipes identify imported LUTs/styles by content fingerprint (replay requires matching contents; import external styles first). Recipe groups: `styles`, `picture`, `crop`, `auto`, `match`, `audio`, `text`, `retouch` (excluded from default copy/paste; untimed spots/ops apply to stills, all retouch applies to videos, timed spots/ops skip stills), and `source` (v10: input profile, log rendering, technical LUT).
- **Recipe versions:** v1 base; v2 creative slot or external preset LUT; v3 text/watermarks or copy-specific crop/Auto; v4 Personal Auto offset; v5 smart masks or Shot Match (`match`); v6 adjustment brush layers or tonal RGB; v7 video stabilisation (skips stills silently); v8 Depth Effects/Masks; v9 retouch spots/brushes/patches; v10 transitions, Clip Motion, Video FX, animated/backed text, or `source` group.
- **Recipe JSON rules:** Omitted fields keep existing settings; empty layer/overlay arrays clear them. Picture accepts `blackPoint`, `vibrance`, `tint`, `definition`, and video-only `temporalNoiseReduction` (`Bool`) and `motionBlur` (`0–1`, warned and ignored on stills). `"auto"` accepts `true|false|auto|color|tone|off|default`; `"crop"` accepts `original` or a ratio like `"4:5"` (framed around people). `styleLayers` stack in order (`{"styleLayers":[{"styleKey":"warm","strength":0.25},{"styleKey":"mono","strength":0.65}]}`, `"enabled": false` bypasses). `textOverlays` can start from a preset (`{"textOverlays":[{"preset":"copyright","content":"© Studio"}]}`). A crop recipe without stored variants keeps the target's per-aspect variants.
- **Copy & reset:** `edit copy-from` defaults to Styles, Picture, and Auto (omitting brush masks; re-measuring Auto per target), refits crop aspects per target, copies audio video-to-video, and reports per-item `applied`/`skipped` and top-level `skipped`. `edit reset` clears edits and `reelCover`, preserves `postNotes` and snapshots, and restores capture default input with Auto off.
- **Snapshots:** Saved with the file's edit, follow relinks, survive `edit reset`; restoring replaces the whole edit as one undo step.
- **Text overlays:** Normalized lower-left positions; `scaleX`/`scaleY` `0.125–8` (default `1`); `background` takes `{red, green, blue, alpha}` in `0–1` (omit for transparent); `--backing-opacity`/`--shadow-opacity` `0–1`, `--stroke-width` `0–50` px, `--enter-animation`/`--exit-animation` (`none`, `fade`, `slide-up`, `slide-down`, `slide-left`, `slide-right`, `pop`, `blur-reveal`, `typewriter`) with durations `0–10` s. Text content is capped at 16,384 UTF-8 bytes and font names at 512 bytes; missing IDs fail `E_TEXT`. Video titles without a range start at the playhead for up to `text.title.defaultDurationSeconds` (default 3 s, edited seconds). `text set` merges supplied fields keeping overlay ID and stack order (`none`/`null` clears hex colours or `start`/`end`). Tokens expand at render time (stored raw): `{date}` (`yyyy-MM-dd`), `{time}` (`HH:mm`), `{date:PATTERN}`/`{time:PATTERN}` (UTS #35, ≤ 64 chars, ≥ 1 field symbol, `'...'` literals and `''` apostrophes), `{place}` (saved name, never coordinates), `{name}` (stem), `{title}`, `{camera}`, `{index}` (1-based in filtered list). Escape braces with `{{`/`}}`. Capture timezone is used when present, else local; unknown/invalid/empty tokens (including `{date}` on undated or MKV media) render empty. Queued exports freeze resolved text at enqueue time. `text list` returns raw `overlays`, `resolved` (`{id, text, issues, placeholder}`), and `safeZoneOverlaps`.
- **History:** Keeps the latest 100 edit entries and 500 mark entries; `workspace relink` is undoable and rewrites both undo and redo references. Read-only calls, dry runs, and no-ops never touch history; missing/invalid undo/redo fails `E_HISTORY`. Compound commands record one entry with scope (`media`, `styles`, `picture`, `text`, `audio`, `timeline`, `batch`): `media` (`edit reset`, single-file `edit enhance`, `media mark`, mark-writing `media cull`), `styles` (`look` including `look remove` with its cleared references, `grade`, `style auto`, `style layers`, `style custom apply`, `auto bias update/clear`, single-file `edit enhance --off/--on`), `batch` (`edit recipe`, `edit copy-from`, multi-file `edit enhance`, `automation apply`), `picture` (crop/geometry/retouch/depth), `text` (text overlays), `audio` (audio edits/match), `timeline` (timeline/moments/shots). Scoped undo refuses if a later edit modified overlapping fields (e.g. a later `edit reset`, timed text after timeline edit, or `look remove` of a style undo would restore); marks never conflict with edits.

## Timeline, shots, motion, FX, and audio

```sh
"$cli" --workspace "$session" timeline split 1.2
"$cli" --workspace "$session" timeline transition set 0 --kind dissolve --duration 0.4 --audio-crossfade 0.4 --audio-split -0.6
"$cli" --workspace "$session" motion preset ken-burns-in
"$cli" --workspace "$session" motion keyframe set scale --at 1.5 --value 1.18 --easing smooth
"$cli" --workspace "$session" fx add camera-shake --intensity 0.55 --start 1.0 --end 3.5 --fade-in 0.2 --fade-out 0.3 --rate 1.2
"$cli" --workspace "$session" audio set '{"voiceMode":"isolate","normalizeLoudness":true}' --scope current
"$cli" --workspace "$session" audio set '{"lowMidDB":2,"leftEQ":{"bassDB":4},"rightEQ":{"highMidDB":-3}}'
```

- **Timeline:** All times are edited seconds; splits snap to nearest video sample timestamp. `timeline inspect` is read-only. `trim` trims head/tail, rolls interior cuts, or resizes freezes; `remove-cut` heals a cut without deleting footage (returning `keptGainDB` and `message` if shot volumes differed); `close-gap` ignores `rippleDelete`; `--keep-gap` retains black video and silence.
- **Speed, ramps, conform & freeze:** Segment target is a UUID or 0-based `timeline list` index. Speed rates run `0.1×–16×` (`1` resets). Ramps take 2–6 monotone cubic points (`sourceFraction` 0 to 1, rates `0.1–16`) or a preset. `conform` rejects ratios outside `0.1×–16×` (e.g. `240 → 23.976`). `freeze` defaults to 2 s and returns `freezeID`. Pass `--retime-overlays` to keep titles, FX, motion keyframes, and timed style/retouch layers on their footage (`delete`/`reset` always do; overlays whose footage is removed are deleted, and one undo restores all). Slow-motion synthesis: `nearest`, linear `blend` (`extendedLinearSRGB`), or macOS 15.4+ `optical-flow` (`auto` picks Optical Flow when supported else Blend); `varispeed` is Change Pitch in the app. Retimed MOV/MP4/MKV exports use the selected audio mode (`keep` pitch-preserved default, `varispeed`, or `mute`), output silence during holds, and support target-size delivery (including automatic FPS step-down). Transport steps retimed clips on the output frame grid.
- **Shot volume & dialogue:** `timeline volume` takes `-24…12` dB (`0` resets; `all 0` also resets Silent shots; fails `E_USAGE` on freeze, gap, Silent shot, or out-of-range). `timeline level-dialogue` adjusts speech across shots by at most ±9 dB as one undo step.
- **Shots:** `shots detect` works without a workspace and caches in `shots.heuristic` (`--no-cache` bypasses). `shots split` snaps to nearby frames, skips existing cuts and non-playing times, and preserves edited clock, rates, and holds. `shots grade` indices are 1-based; deltas add to the whole clip's Picture values (`null`/`0` clears one control; `reset` leaves Shot Match alone).
- **Transitions, motion & FX:** J/L `--audio-split` runs `-3.0…+3.0` s in linear light. Clip Motion edge-clamp concatenates into `FrameTransformStack`.
- **Audio:** `audio waveform` uses edited time (retimed PCM; holds and gaps are flat). Normalized `loudnessTarget`: `social` (−14 LUFS), `podcast` (−16 LUFS), `broadcast` (−23 LUFS), or `automatic`/`null` (Social for YouTube/Instagram/WhatsApp, Podcast elsewhere). `audio preset clearer-speech` normalizes, isolates voice, and applies speech EQ (rejects `--channel`); task presets are `flat`, `podcast` (Speech), `lessboomy` (Less Boomy) and `treble` (Brighter), with `voice`, `bass` and the music curves beside them, and `audio show` reports `eqPresetID` when active bands match. Audio cleanup runs locally. EQ bands (`bassDB`, `lowMidDB`, `midDB`, `highMidDB`, `trebleDB`) apply to both channels unless overridden in `leftEQ`/`rightEQ` (`null` inherits); `highPassHz` is `20–200` Hz or `null`. `audio profile` and `audio match --dry-run` are lock-free and measure edited sound including transitions, speed changes, and Silent shots. Ambiguous multi-track clips fail closed until `--track` specifies a track ID or JSON `{pathOrBasename: trackID}` map. `--keep-reference` requires `--reference` (enforced automatically when the reference is outside `--scope`). Applying `audio match` revalidates source revisions and snapshots before committing one `audio` history entry (no-op leaves history unchanged).

### Replacing a passage

- `picture replace list|set|remove` replaces the picture of a passage on an SDR clip and keeps its sound, length, crop, looks and text. `--start` and `--end` snap to frames. It refuses HDR, missing or unreadable videos, and ranges that overlap a transition.
- `audio replace list|set|remove` replaces the sound of a passage on a mono or stereo clip with one audio track. Nothing outside the range changes. It refuses ranges touching transitions, J/L cuts, gaps, frozen frames or changed speed. `--project` copies the file into the package; `--workspace` leaves it in place.

## Viewer, transport, shortcuts, settings, and UI automation

- **Viewer & layout:** Page aliases: `styles`/`looks`, `touchup`, `picture`, `video` (Video › Edit), `video-effects` (Video › Effects), `automation`/`workflows`, `help`, `updates`/`changelog`. Zoom accepts `fit`, `actual`, `toggle`, or `1–8`; pan is viewport pixels (positive Y up). Layout is a setting (not undoable, not recorded by Automation). Grid `--fraction` runs `0.2–0.8` (default `0.45`, ≥ 160 pt grid, ≥ 120 pt preview). `--inspector-width` is `300–520` or `auto`. `view gallery filmstrip|grid` aliases `view selector strip|rows`. Multi preview requires ≥ 2 selected files on stage tabs (falls back to Single when current isn't selected or on Picture with a current file), showing filtered selected files first then hidden selected ones; pages are 1-based. `view overlay` accepts `info` only (`controls` is `E_USAGE`), with 9 `--anchor` values: `topLeading`, `top`, `topTrailing`, `leading`, `center`, `trailing`, `bottomLeading`, `bottom`, `bottomTrailing`. `view layout --record-section`/`--record-phase` require `--page record` or active `record` page (`capture` idle/countdown/recording/finalising and `stream` report `trayTransport: "none"`, `selectorRole: "recordAttachments"`, `lanesHeight: 0`; `capture` `review` reports `trayTransport: "recordReview"`, `lanesHeight: 44`; `composite` reports `trayTransport: "composite"`, `selectorRole: "compositeSources"`, `lanesHeight: 122`; Unify uses `storyboardMembership`); `timelineHeightClass` is `compact` when height < 800 else `standard`; `pictureAnchor` is `bottom` when lanes or Media Tray show else `center` (shared by `view render`); `settings`/`help`/`updates` start with clip lanes hidden without mutating stored preferences, and `view page settings` temporarily reveals a hidden inspector and restores hidden state on leaving. `lastExport.preset` is only consulted when `safeZoneGuide` is `follow-export-preset`. `view layout-reset` restores all defaults (`side: left`, `multiStyle: compare`, `profileGridAspect: 3:4`, `safeZoneGuide: off`, `showReelGridCrop: true`, `inspectorWidth: auto`).
- **Transport:** Step uses track sample timestamps. Positive rates include `0.1×` and `0.33×`; reverse and `4×`/`8×` fall back to stepped playback when needed.
- **Shortcuts & palette:** `shortcuts list/validate/export` run without a workspace. `shortcuts list --page PAGE` (including `hub`) returns the shortcut guide's `onThisScreen` and `everywhere` rows (including `fixed` and `unavailable` reasons). `palette search` works with or without `--workspace` (with `--workspace`, includes media, imported styles, and recent folders).
- **Settings:** All `settings` commands run without a workspace, store overrides in `~/Library/Application Support/Lutty/Settings/overrides.json` (`LUTTY_SETTINGS_DIR` overrides), never alter rendered pixels of saved edits, refuse corrupt/oversized/future-version files (`E_IO` without overwriting), and `settings import` rejects files > 1 MiB or non-regular files (reporting `changes` and `unknownKeys`). Valid `--section` values: `general`, `media`, `editing`, `audio`, `export`, `record`, `unify`, `models`, `ai`, `privacy`, `keyboard`, `tools`, `appearance`, `advanced` (plus UI tab aliases such as `interface`, `edit`, `shortcuts`). Setting a key back to its default removes the override. `settings export` refuses existing paths (`E_EXISTS`).
- **UI automation & screenshots:** `ui action` runs against an isolated workspace model without opening the app or modifying the workspace file. `sequence` runs a JSON array of `{"action":…,"value":…}` steps. Unavailable palette runs return `E_UI`; control/settings palette jumps open the inspector and exit fullscreen when on the active page. Outside Cull mode, Cull-only keys (`1`/`2`/`3`/`G`/`F`/`I`/`⌥Space`/`⌥←`/`⌥→`) fail with `"Only in Cull mode"`. `ui screenshot` opens a native test window; `--generation-mode svg` opens Image (headless `generate` still accepts `--kind svg`). `view render` writes only the viewport without opening a window.

### Virtual copies

`media copy list|create|rename|delete` keeps second versions of a file, each with its own edit, in a Photo & Video project. `media copy create --name Mono --file PATH` starts one from the file's edit; without `--name` it is called Copy 1, Copy 2 and so on. The reply gives each copy a `file`. Use that wherever a command takes a file of the project, such as `picture set --file`, `media select` or `export`. A copy exports as `NAME - Mono`. `media copy delete --name Mono --file PATH` deletes the copy and its edit, never the file. `--from-snapshot NAME` starts the copy from that snapshot's edit, and takes its name if `--name` is left out. `media copy rename --name NAME --to NEW_NAME` refuses a name that another copy of the file has.

### Transcript editing

`transcript analyze [--file PATH] [--language auto|BCP47] [--engine auto|apple] [--force]` transcribes a video on this Mac and keeps the result. `transcript show [--after TOKEN_ID] [--limit N]` lists the words with their times in the file and in the edited video. `transcript review fillers|pauses|selection [--min-pause SEC] [--from ID] [--through ID]` suggests cuts and changes nothing. Save its JSON, then `transcript apply REVIEW_PATH --ids ID,ID [--accept-estimated]` makes the chosen cuts as one undo step. A review is refused once the timeline or the transcript has changed, and so is one file of a take that was recorded as separate files.

`transcript export --format vtt|markdown --output PATH` saves captions or the transcript, with the words and times heard in the edited video. Nothing is saved when the sound is muted or removed, or no words are left.

## Export, batch, carousels, and post notes

If `--export-cover` makes no progress for a minute, Lutty retries the cover once. A second stall returns `E_EXPORT` and leaves the video in place. If publication stalls for ten minutes, a synchronous export stops waiting and reports the job. Check `export queue` before retrying. The worker can still finish moving the file.


`export run --copy` puts the finished files on the clipboard and returns `copied` and `copiedFiles`. It can't be used with `--enqueue`, and copies nothing if any export failed. Instagram photo presets fill the frame (`--aspect set`) unless `--aspect`, `fill` or `fillColor` is given. The `whatsapp` preset accepts 24, 25 or 30 fps, and a clip over 16 MB comes with a warning.

`--enqueue` returns at once with no outputs. `export quick` uses an export's settings only once a file has been written.

A queued export that makes no progress is retried once, then fails with the file and stage. The limit is 60 seconds for stages that report progress, and 10 minutes for preparation, analysis and stills. Mac sleep doesn't count.

`--file PATH` on `export run` and `export quick` exports one file, or virtual copy, without changing which is current. With `--project`, `export quick` repeats that project's last export. `export inspect JOB` returns `files[]` with `index`, `output`, `changedSinceExport` and `report` for each file.

`export course MEDIA_FOLDER --id ID --title TITLE` exports a transcribed clip to a ts-builder media folder as `ID.mp4`, `ID.vtt`, `ID.md` and `ID.png`, updates its `media.toml` entry, and returns the line for the lesson. It never replaces an entry or file that isn't its own. The files hold no location, serial number, recording date or look name.

```sh
"$cli" --workspace "$session" export batch "$scratch/out" \
  --files-from assets.json --recipe-file recipe.json --settings-file settings.json --dry-run
"$cli" --workspace "$session" export batch "$scratch/out" \
  --files-from assets.json --recipe-file recipe.json --settings-file settings.json --enqueue
"$cli" --workspace "$session" export wait JOB_ID_1 JOB_ID_2 --seconds 180
```

- **Destinations & naming:** Omitting `DIRECTORY` writes to `export/` beside each source (`export-batch/` for `export batch`). Outputs append the preset suffix (`user-<slug>` for user presets, `:` sanitized to `-`) and a numeric suffix on collision. A batch recipe/workflow applies only to output jobs without changing saved workspace edits.
- **Manifests (`--files-from`):** UTF-8 JSON array, newline-separated, or NUL-separated paths (≤ 16 MiB; `-` reads stdin resolving relative paths from CWD; file manifests resolve relative paths beside the manifest). Can reference files outside the workspace (reading camera tags when no saved/folder input exists). Duplicates queue once; missing/unsupported paths appear in `skipped`. Option JSON files (`--recipe-file`, `--settings-file`) are capped at 4 MiB.
- **Built-in Photo presets (19):** `original` (full size/shape, photo or video; new-project default), `instagram-feed` (1080×1350 sRGB JPEG q 0.85, photo/video), `instagram-portrait` (3:4 1080×1440 photo), `instagram-square` (1:1 1080×1080 photo), `instagram-story` (9:16 1080×1920 photo/video), `whatsapp` (1600 px JPEG q 0.82 photo; 1280 px ≤ 16 MB H.264 MP4 video), `social-wide` (2048 px sRGB JPEG q 0.88), `web-2048` (2048 px 72 DPI JPEG q 0.88), `web-email` (1280 px 72 DPI JPEG auto-fit ≤ 500 KB), `portfolio-4k` (3840 px Display P3 JPEG q 0.92 or HEIF), `png-alpha` (8/16-bit Display P3 transparent PNG), `print-4x6` (1800×1200), `print-5x7` (2100×1500), `print-8x10` (3000×2400), `print-a4` (3508×2480; all 300 DPI JPEG/TIFF with `orientation=auto|landscape|portrait`), `high-def-image` (16-bit Deflate TIFF + JPEG q 0.95), `archival-tiff` (8/16-bit Display P3 TIFF, `compression=lzw|none|deflate`, default `lzw`), `hdr-heif` (10-bit Display P3 HLG HEIF, requires `colorSpace=display-p3`, writes `EXIF ColorSpace = 0xFFFF`), `custom-photo`.
- **Built-in Video presets (12):** `instagram-reel` (9:16 1080×1920 video-only, SDR H.264 default or `dynamicRange=hlg` + `codec=hevc-10bit`, up to 60 fps), `vertical-hd`, `youtube-1080p`, `youtube-4k` (`codec=h264` selects 8-bit SDR), `whatsapp-480p`, `high-def-video`, `poster-frame` (edited still JPEG/PNG, defaults to edited midpoint, omits video GPS), `custom-video` (`maxLongEdge` never enlarges), legacy `custom`, and `prototype` (full-size JPEG or first 3 s silent H.264; rejects `--dpi`/privacy flags and excluded from Export Sets). Video exceeding H.264 limits (> 4096 px side or > 36,864 macroblocks) automatically switches to HEVC.
- **Privacy, DPI, target size & settings JSON:** `export formats` runs without a workspace; `export preflight` is read-only (returning `preset`, `items`, `warningCount`, `infoCount`, `blockedCount`, `skipped`), and `export plan` includes `preflight` notices (`details[*].plan`) plus warnings for crop trimming to even dimensions and font substitutions. Every built-in preset omits location by default (`--location include` or `settings set export.location include` opts in). `--strip-gps` is mutually exclusive with `--location include`. `--dpi` runs `1–2400` (written to JPEG JFIF/EXIF, TIFF, PNG `pHYs`, and HEIF density properties). Settings JSON accepts `fill` (`color|blur|matte`), `fillColor`, `matteWidth` (fraction of shorter output edge, `0–0.2`, default `0.04`), `matteColor` (6-digit hex, default white; matte adds padding even when aspects match), `format` (`jpeg|heif|png|tiff`), `jpegBackground`, `bitDepth` (`8|16`, or `10` with `hdr=on` on `custom-photo` HEIF), `colorSpace` (`srgb|display-p3|adobe-rgb|prophoto-rgb`), `viewing=bt1886`, `dynamicRange=hlg`, `autoFit8MB` (`on|off` on Instagram still presets → 7.8 MB target), `container` (`mp4|mov|mkv`), `codec` (`h264|h265|hevc|prores`; MKV needs FFmpeg/ffprobe, overridable via `LUTTY_FFMPEG`/`LUTTY_FFPROBE`), `targetBytes` (photos use JPEG; use PNG + dimension for lossless; plans report source-to-target ratio, estimated size, dimensions/fps, and quality-loss category; completed jobs report `metadata.actualBytes`), `audioMode` (`automatic|stereo|mono|none`), `audioKbps` (uses highest supported rate within budget when exact rate is unavailable), and Frame FX (`frameRateMode=cadence|optical-flow`, `targetFps`, `enhanceResolution`, `frameProcessingQuality=balanced|high`, `allowModelDownload` defaulting `false`). Audio passthrough requires neutral audio edits, unchanged timeline, full duration, and `automatic` channels (AAC also needs known source bitrate within target; LPCM passes through to MOV; refused passthrough reports a setup error). `export plan`/`run`/`preview` also accept `--carousel-slides`/`--carousel-align` (`carouselSlides`/`carouselAlign`).
- **User presets & Export Sets:** Both work without a workspace. User presets live in `~/Library/Application Support/Lutty/ExportPresets.json` (`LUTTY_EXPORT_PRESETS_PATH`/`LUTTY_EXPORT_PRESETS_DIR`) under `user:<slug>` IDs (`stripGPS`/`includeMetadata` are rejected inside `--settings`; use CLI flags). Export Sets live in `~/Library/Application Support/Lutty/ExportSets/sets.json` (`LUTTY_EXPORT_SETS_DIR`; built-ins: `Video + Vertical + Poster`, `Social Photo Pack`; preserves unknown future presets; refuses corrupt/oversized/future files with `E_EXPORT`). Repeatable `--preset` and `--set` are mutually exclusive, default to `--aspect set` using per-preset `cropVariants`, and isolate per-member failures. `export batch --photo-preset`/`--video-preset` are mutually exclusive with `--preset`/`--set`/`--carousel`; `export batch` and `export carousel` accept at most one recipe or workflow (`--recipe`/`--recipe-file`/`--workflow`/`--workflow-file`).
- **Quick export, split, carousel, cover & notes:** `export quick` repeats the workspace's last `export run` unchanged (fails `E_EXPORT` if none or unwritable; `--dry-run` lock-free). `export split` slices one still into 2–5 numbered slides (`01_…`) from one unified strip render on `instagram-feed` (default) or `instagram-portrait` (`--slides` defaults to the aspect-matched recommendation; `--align` `-1…1`, `--dry-run` lock-free). `export carousel` needs ≥ 2 files, defaults to `matte` (`0.04` white), warns on > 20 slides, skips videos on `3:4`, maps `autoFit8MB` on `--frame 1:1` stills to the 7.8 MB JPEG budget, and rejects `carouselSlides`/`carouselAlign`. `export batch --conform-high-fps` conforms ≥ 95 fps clips 1:1 and remaps timed text on the export copy. `edit reel-cover` sets/clears the cover frame (`--grid-offset` `-1…1`, Automation v13); `export run --export-cover` writes `<stem>__cover.jpg`. `notes get` is lock-free and returns Instagram `metrics` (`characterCount`, `remainingCharacters`, `hashtagCount`, `foldsBeforeEnd`, `altTextCount`); `notes set`/`clear` are undoable and survive `edit reset`; `--write-caption` writes collision-safe UTF-8 `.txt` sidecars when non-empty.
- **Frames, previews, delivery checks & MKV:** `export frame` defaults `--time` to the saved playhead (`--include-frame-fx` enables temporal FX). `export preview` defaults to a 2.0 s loop. Every export is verified before delivery (`export inspect` runs the same check—quick check covers size, colour, length, and loudness; `--full` scans for black/frozen/silent parts up to `--seconds`); a faulty file never replaces an existing one. Interrupted queue publications verify identity/size before completing and never overwrite an unverified occupied path; a bounded `export wait` reads committed queue snapshots while the writer works. MKV playback may cache a prepared MOV in macOS caches; MKV export temporarily holds both native and remuxed files on the destination volume.

## OpenRouter generation

Uses `OPENROUTER_API_KEY` by default and shares Lutty's local job ledger and spending caps. Set `LUTTY_OPENROUTER_KEY_SOURCE=gopass` to read `lutty/openrouter-api-key` then `openrouter/api-key` (taking precedence over the env var). Set `LUTTY_GENERATION_DIR` to isolate the ledger.

```sh
"$cli" generate models --kind image
"$cli" generate budget --per-job-usd 0.50 --period-usd 5 --period-days 30
"$cli" generate plan request.json
"$cli" generate submit request.json --max-cost-usd 0.50
"$cli" generate jobs
"$cli" generate status JOB_ID
"$cli" generate wait JOB_ID
"$cli" --workspace "$session" generate download JOB_ID --import
"$cli" generate cleanup photo.ARW --target photo --model bytedance-seed/seedream-4.5
"$cli" generate cleanup clip.mp4 --target frame --model bytedance-seed/seedream-4.5 --time 2.5 --input slog3-cine --mode color
"$cli" --workspace "$session" generate cleanup clip.mp4 --target clip --model black-forest-labs/flux-video-edit --mode custom --prompt "Remove the dust speck in the upper-right corner."
```

- **Request JSON:** Required: `modelID`, `kind` (`image`, `video`, `svg`), `prompt`. Optional: `provider`, `outputFormat`, `resolution`, `aspectRatio`, `duration` (seconds), `quality`, `generateAudio`, `stripReferenceMetadata` (default `true`), `outputDirectory`, `references`. Relative reference and destination paths resolve beside the request file (default destination: `generated/` in the workspace folder or app data).
- **References:** `{"file":"reference.png","role":"reference"}` (or `first_frame`/`last_frame` where supported). Video-frame references add `"videoFrame":{"seconds":2.5,"input":"slog3Cine"}` (source clip seconds; optional `rendering` default `standard`, `technicalLUT`, `exposure`, `warmth`, `tint` all default `0`; omitting `input` in CLI requests resolves the media default including Apple Log; previously stored objects decode missing `input` as Display; JSON input values are `display`, `slog3Cine`, `slog3Gamut3`, `appleLog`, corresponding to CLI `--input` values `display`, `slog3-cine`, `slog3-gamut3`, `apple-log`). Lutty sends a metadata-free JPEG.
- **Full-clip cleanup:** Model `black-forest-labs/flux-video-edit`, kind `video`, one `role: "source_video"` MP4 ≤ 15 s and ≤ 50 MiB. Sends the full file including audio and embedded metadata after approval.
- **Quotes & limits:** `generate plan` (returning provider, approved price bound when available, and quote expiry) and `generate cleanup` (without `--max-cost-usd`) make no paid request. Submission requires a positive `--max-cost-usd` and enforces both local per-job and rolling caps. `generate cleanup` defaults `--mode` to `denoise`. `generate status` reads local history offline and refreshes remotely when a key is present. `generate download --import` adds editable files to the workspace. SVG jobs can return an editable PNG derivative alongside the SVG.

## Record, Composite, and Stream

`record`, `stream`, and workspace-free `composite` commands require no workspace. Pass `--workspace FILE` to `stream status` to include saved Stream settings, or to `composite plan|frame|run` to apply saved per-file Lutty edits to each source.

- **Record devices & planning:** `record devices` never prompts for permissions (`screen.unavailable` when denied). `record plan` writes nothing and warns on unmounted `/Volumes/<name>`. `--window` cannot combine with `--display` or `--app`; pair `--app` with `--display` to scope one display. `--pointer-log` writes a 30 Hz monotonic `pointer.ndjson` sidecar. Unknown `--layout` is `E_USAGE`.
- **Screen preview & TCC:** `record screen-preview --check` is non-prompting; `--out` scales within `3840×2160` and refuses existing paths without `--force`. Live capture fails fast with `E_PERMISSION` when denied. `lutty-cli` uses the calling terminal's TCC grant (`tccScope: "cli-host-process"`); run `Scripts/probes/record-tcc-check.sh` to inspect both CLI and `Lutty.app` Screen Recording signatures.
- **Recording & recovery:** `record run` fails `E_PERMISSION` if a source is denied, `E_IO` if the destination volume is unmounted, keeps the Mac awake, stops when free disk space reaches ~1 minute of recording, and exits `E_RECORD` if all sources fail. First Ctrl-C/SIGTERM stops cleanly; second stops immediately (repairable with `record session recover`). `camera.mov` carries mic audio (`--voice-wav` adds a duplicate lossless `voice.wav`; if the camera stops mid-take without `--voice-wav`, audio continues in a new `voice.wav`). `record session show` validates a take folder and prints its v2 manifest (`streams`, `layoutID`, `attachments`, `cues`, `pointerLogFileName`). `record session recover` repairs `in-progress` takes (including unfinalized WAV headers) and marks `session.json` `partially-recovered` or `failed` (`E_IO` missing, `E_INVALID` malformed, `E_RECORD` finalized or locked).
- **Quick capture & attachments:** `record quick` resolves saved Record preferences without silent device substitution (`--plan-only` fails `E_PERMISSION`/`E_DEVICE` without prompting or writing; omitting it requires `--duration`). With Screen set to None, `--mode all` records no screen and lists it in `gaps`. `record quick status` always exits 0 without prompting and reports `record.menuBar.*` settings and per-mode availability. `record attach` requires `--workspace` (omitting `--file` uses the active selection; `content` or legacy alias `secondary` fills `content1` then `content2`; `overlay` is still-only; `--clear` clears one slot, `--slot clear` clears all) and records undoable history.
- **Cut a whole take:** `composite scene PROJECT.json --action remove-range --start S --end S` cuts every recording together. `composite plan` returns `warnings`, for example when camera and screen were cut differently in Video.
- For a standalone video, `timeline covers` lists covers and `timeline covers JSON` replaces the array. Pass inline JSON with `id`, `start`, `end`, `style`, `enabled` and `points`. Each point has `seconds`, `x`, `y`, `width` and `height` directly on the point. Use source seconds and fractions of the original frame from the top left. A solid box obscures text. Blur may leave it readable. Use `--track ID --from SECONDS` for movement and check the result manually.
- `composite chapter list Lesson.json --captions Lesson.vtt` writes a separate WebVTT file from the primary voice. It uses the source offset, cuts and speed changes on the lesson timeline. Choose a new file and review speech recognition before sharing. For replaced or partially muted speech, transcribe the finished movie instead.
- `composite chapter list Lesson.json --suggest` proposes names from surviving speech. Review them before renaming a mark. `composite cover set Lesson.json covers.json` replaces the complete list of region covers. Each cover has an `id`, `sourceID`, `start` and `end` in source seconds, `style` (`solid` or `blur`), `enabled` and `points`. Each point has `seconds` and a `rect` with top-left `x`, `y`, `width` and `height` as fractions of the source. Use `--track ID --from SECONDS` to follow a region. Check uncertain frames and the final movie. Audio stays unchanged and blurred text may remain readable.
- **Named chapters** — Add a recording mark with `composite chapter add Lesson.json --time 90 --name "Demonstration"`. Use `composite chapter list Lesson.json` for export times and the timestamp list. Use `rename` or `remove` with the mark ID to change it. Composite MP4 and MOV exports include chapters by default. Pass `--no-chapters` to `composite run` to omit them.
- **Composite layouts, regions & scenes:** Nine built-in layouts (plus custom layouts when `--project` is passed). `composite layout` commands accept either a `CompositeProject` JSON or standalone `CompositeLayout` JSON (`TARGET`), supporting normalized top-left frames, solid/image visual borders (PNG/WebP/SVG/PDF alpha cutouts), token-enabled text parts (`{date}`, `{time}`, `{title}`, `{camera}`, `{name}`, `{place}`, `{index}`, custom `--font-path`), unified Z-order, and `--emit-workflow` (Automation v12). `composite regions detect` samples `1–120` frames (default `8`) and scores active speakers (highlight border primary, mouth movement secondary); inspect visual results with `Scripts/probes/composite_regions.py`. `composite new --recording` (`--regions-file` is mutually exclusive with `--samples`) creates synced zero-offset virtual sources sharing one decoder. `composite regions set` uses normalized `0–1` boxes, converts between `screen`/`camera`/`content` and `ignore` with single-recording audio rebalancing (the `tidy` preset includes silence trim and voice cleanup), and reports `> 1.5×` `resolutionWarnings` and `privacySuggestionActive`. The app calls this Hide Participants. When enabled, `privacyReviewNote` reminds you to watch and listen even if `privacyIssues` is empty. With `--hide-others cover`, everything stays covered until it is answered: `composite plan`, `composite new` and `composite regions list` return the open questions as `privacyIssues`, and exports are refused while any are left. Answer one with `composite regions set PROJECT.json ISSUE_ID --review keep-covered|show-screen`, or all with `keep-all-covered`. `show-screen` needs an issue ID, or `--start` and `--end`. A regions file you write yourself counts as unchecked unless each of its `checkedRanges` has the `fileRevision` that `composite regions detect` gives. `--presenter true` on a camera shows only that camera, and only in its own question; add `--review show-screen` to show the screen beside it. A question that says someone could appear unnoticed asks you to watch that whole part first. `--add-section` adds a part that detection missed. In `composite scene`, `--background-hex` + `--background-bottom-hex` makes a title-card gradient; `--ripple` with `--duration` shifts later scenes, and without it extending past the next scene start is refused. `composite sources add-selection` requires `--workspace`, infers source roles, picks a starter layout when `--fit-layout` is passed or the project is empty, skips duplicates, and records atomic undoable history covering both workspace and `PROJECT.json` (undo removes a newly created file). `composite frame`/`run` refuse existing outputs unless `--force` is passed.
- **Drafts and callouts:** `composite annotation list|add|edit|remove` manages text, boxes and arrows. `composite draft` makes the same changes for `--session`, `--recording` and an existing project. `--disable` also turns a change off in a saved draft. `--emit-workflow` writes nothing when nothing changed.
- **Lesson themes:** `composite theme save|apply|list|show|rename|remove` reuses a lesson's look in another. A theme holds layouts, images, fonts (by name), colours, the title-card style and a still background. Scenes with their own layout are kept. `LUTTY_LESSON_THEMES_PATH` and `LUTTY_LESSON_THEMES_DIR` move where themes are stored.
- **Stream:** `stream sizes` lists 7 virtual-display presets (default Full HD `1920×1080`), 30/60 fps, and custom even-dimension bounds `320–7680`. `stream status` checks `CGVirtualDisplay` availability, aggregates Lutty's `0x4C54` vendor ID across processes, and reports fallback order (`virtual-display`, `real-display`, `output-window`). Probe live virtual displays with `Scripts/probes/stream_check.py --probe-virtual-display`.

## Camera

Works with a Sony A7C II (`ILCE-7CM2`) over USB (Setup › USB › USB Connection Mode: **Remote Shoot** enables all commands; **Mass Storage** enables `camera detect`, `camera latest` and `camera card`). A DJI drone on a cable, and a Sony or DJI card in a reader, work with the same three. Run `camera help` for setting names.

```sh
lutty-cli --json camera detect
lutty-cli camera latest ~/Desktop --look warm
lutty-cli camera card pull ~/Pictures/Selects --date 2026-12-22 --min-rating 5
lutty-cli camera receive setup
lutty-cli camera receive ~/Pictures/Arrivals --seconds 3600
```

- Lutty restores every camera setting it changed on exit except those reporting `"kept": true` (`camera set`, `camera looks …`, `camera receive setup`/`off`). No command deletes files or formats a card. Every command except `camera receive DIR` and `camera help` accepts `--timeout SECONDS` (default `20`, range `0.1–600`).
- `camera detect` lists connected cameras, drones and cards without opening them, with the mounted `volumes` of each.
- `camera card` reads a camera in Remote Shoot first, then a mounted card; `--card VOLUME` names one when there are several. A filter the card can't answer, such as stars on a drone, gives `E_CARD`. A drone's `.LRF` previews are never listed. When two storages hold the same file name, select it by its `path`.
- `camera capture DIR --sequence hdr` takes three exposures on a connected Sony. Use Single drive, a card, photo mode and FTP off. For HDR, Clean and Night choose manual exposure, RAW and fixed ISO. The command checks shutter choices before starting and attempts to restore the shutter after the sequence. Check the body after an interruption. Modes include `single`, `hdr`, `hdr5`, `clean`, `night`, `best-moment` and `auto`. Five-frame HDR is capture only. Auto selects Clean for manual RAW at ISO 1600 or higher and Single otherwise. Keep the capture manifest with the originals.
- `camera status` never prints the serial number. `camera live` frames already have the camera's look (don't apply a log LUT). `camera shoot --watch` collects shutter-button shots; `--no-focus` switches to manual focus temporarily. `camera focus` uses `0–1` coordinates from the top left.
- Lutty marks (`camera card mark`) live on this Mac, override camera stars without touching the card (`camera` resets to card stars), and count as `5` (pick) or `0` (reject/cleared) for `--min-rating`.
- `camera latest` picks the newest photos (`--starred` the newest five-star ones, or `E_NO_PHOTO` when there are none; `chosen` reports which; `--new` skips previously delivered), excludes rejects, and strips location, serial number, and owner name.
- `camera looks bake` lists un-bakeable effects (such as vignette) in `leftOut`; the monitor look changes the camera screen and live view while S-Log3 recordings stay S-Log3.
- `camera receive setup` needs USB once on the target Wi-Fi/hotspot, uses one free entry of the camera's 9 FTP server slots, and switches FTP on (JPEG of new photos + Shot-Marked clips; returns `previousServer`). `camera receive DIR` listens only while running, on one address/login, append-only (incomplete files refused so the camera retries); traffic is unencrypted (use a trusted network). While FTP is on, the camera hides its USB card until `camera receive off` restores previous settings. Re-run setup if the Mac's IP changes (`camera receive status` checks this); macOS Firewall warnings are reported on start.
- Error codes: `E_NO_CAMERA`, `E_CAMERA_BUSY`, `E_DISCONNECTED`, `E_CAMERA_SETTING`, `E_CAMERA_IGNORED`, `E_SHUTTER`, `E_RECORDING`, `E_CARD`, `E_LOOK`, `E_CAMERA`, `E_NO_PHOTO`, `E_NOT_SET_UP`, `E_NETWORK`, `E_PORT`.
- Simulation without hardware: set `LUTTY_CAMERA` to `simulated`, `simulated:/folder`, `simulated-storage:/path`, `simulated-drone:/path`, `simulated-cards:/path1:/path2`, `simulated-streaming`, `simulated-transfer`, `simulated-blocked`, or `simulated-none` (any other value means no camera).

### Photos and iPhone

`photos …` lists and copies the newest photos and clips from Apple Photos, or from an iPhone on a cable. It never changes, stars or deletes an original.

```sh
lutty-cli photos list --kind photo --count 10
lutty-cli photos fetch ~/Pictures/Selects --new --count 5 --manifest
lutty-cli photos motion ~/Pictures/Selects/IMG_1234.MOV --seconds 1 --key ~/Pictures/Key.png
lutty-cli photos motion ~/Pictures/Selects/IMG_1234.MOV --playback bounce --long-exposure ~/Pictures/Trails.png
lutty-cli camera latest ~/Desktop --from iphone --look warm
```

| Area | Commands |
|---|---|
| List | `photos list [--from photos\|iphone] [--kind photo\|clip\|any] [--count N] [--since YYYY-MM-DD] [--new]` gives each item's ID, name, kind, time and whether it is new. For Photos, `inCloud` says that the file must be downloaded first. |
| Copy | `photos fetch DIR [--from photos\|iphone] [--kind photo\|clip\|any] [--count N] [--since YYYY-MM-DD] [--new] [--id ID]...` copies the newest item, or the ones named by `--id`. `--new` skips what Lutty has already delivered or copied. |

Photos gives the edited version of a photo and the still of a Live Photo. Screenshots, screen recordings and hidden items are left out. Over a cable, a HEIC screenshot cannot be recognised.

macOS gives access to Photos to the app that started the command, such as the terminal. If that app gives no reason for reading Photos, macOS refuses and the command ends with `E_PHOTOS_ACCESS`. Use `--from iphone`, or choose Photos on the Camera page.

Without a terminal, these commands never wait for the permission question: until access has been given, they end at once with `E_PHOTOS_ACCESS`. If macOS shares only selected photos, `photos list` says `"access": "limited"`.

`camera latest --from photos|iphone` uses the HEIC or JPEG beside a RAW file from another maker, such as ProRAW DNG. If there is only such a RAW file, it stops before copying. `photos fetch` copies it.

Errors specific to these commands: `E_PHOTOS_ACCESS`, `E_PHOTOS`, `E_NO_IPHONE`, `E_IPHONE_LOCKED` and `E_IPHONE`. They can also give `E_NO_PHOTO` and `E_DISCONNECTED`.

With any `LUTTY_CAMERA` value, a made-up roll stands in for Photos and the iPhone. `LUTTY_PHOTOS=refused` makes Photos refuse access and the iPhone locked.

## Saved automation workflows

Saved workflows live in `~/Library/Application Support/Lutty/Automations/workflows.json` (`--library PATH` overrides). Select by ID or name (use ID when names collide).

```sh
"$cli" automation list
"$cli" automation inspect "Studio Lighting"
"$cli" automation export "Studio Lighting" workflow.json
"$cli" automation validate workflow.json
"$cli" automation graph templates
"$cli" automation graph inspect workflow.json
"$cli" automation graph set workflow.json updated.json --node-id UUID --enabled false --tidy
"$cli" --workspace "$session" automation dry-run workflow.json --scope selected
"$cli" --workspace "$session" automation preview workflow.json --files-from assets.json
"$cli" --workspace "$session" automation apply "Studio Lighting" --saved --file portrait.jpg
"$cli" --workspace "$session" automation run workflow.json exports/ --scope picked --dry-run
"$cli" --workspace "$session" automation run "Studio Lighting" exports/ --saved --files-from assets.json --enqueue
"$cli" --workspace "$session" export wait JOB_ID
```

- `validate`, `preview`, `apply`, and `run` take a workflow file (or a saved name/ID with `--saved`). `preview` is read-only; `apply` commits only when all chosen workspace assets are compatible (both default to the current asset). `automation run` defaults to the workspace selection, waits by default, applies workflow edits only to export snapshots (unlike the app's Batch, which commits first), and fails early with a structured `model-missing` error (`missingModels`, `totalDownloadBytes`, `fetchCommand`, `isOffline`) if a required ML model is uninstalled.
- **Workflow versions (minimal version written for features used):**
  - **v1:** Grade-only workflows.
  - **v2:** Reel (`unify`) steps. Grade-only entry points fail `E_AUTOMATION` on reel-only workflows.
  - **v3:** External preset LUT fingerprints (replay fails if missing/changed).
  - **v4:** Moment operations (applied after timeline edits; points must lie on visible footage; duplicate adds/absent updates count in `skippedMomentOperations`; export/Unify report `unsavedMomentSteps`).
  - **v5:** Personal Auto `autoBias` (omitted preserves, `null` clears, object replaces).
  - **v6:** `enhance` steps (honouring per-file opt-outs; default automatic loudness target Podcast).
  - **v7:** Retouch spots (before/after arrays; replay requires matching start or already-applied result on stills).
  - **v8:** High-precision timeline speeds, freezes, and cuts (cuts apply first; end-reaching intervals extend to target end).
  - **v9:** Per-shot Picture changes (`shotGrades`).
  - **v10:** Set-level `audioMatch` steps (video-only, `requiresVideo`; replays stored `AudioEdits` without PCM analysis; deterministic target match `sourcePath` → `relativePath` → unique `fileName`, failing closed on ambiguity; `missingTargetPolicy`: `fail|skipMissing`).
  - **v11:** Smart masks and `shotMatch` steps (replay applies the recorded layer by default without needing the reference file; `resolveWhenAvailable` re-solves `.graded` references when readable, keeps fine-tune offsets, else falls back with `warnings`).
  - **v12:** Adjustment layers, tonal RGB, and `composite` steps (layout switches, output/audio settings, title cards with `shiftTimeline`, regions/cleanup presets).
  - **v13:** Automatic Moments (`findMoments`, `keepOnlyMoments`) and `reelCover`.
  - **v14:** Video `stabilisation`.
  - **v15:** Speed ramps, audio pitch modes, slow-motion synthesis methods, high-FPS conform.
  - **v16:** Depth Effects (`depth`) and Depth Masks.
  - **v17:** Retouch brushes, patches, and timed video retouch (`retouchOperations`).
  - **v18:** Visual DAG `graph` (`input`, `step`, `ifElse`, `switchRoute`, `filter`, `merge`, `exportPreset`, `unify`, `audioMatch`, `composite`; `All`/`Any`/`Not` conditions). `automation graph inspect` auto-converts linear v1–v17 chains with deterministic UUIDs and reports `nodeSentences`/`portLabels`. `automation dry-run` is lock-free with zero pixel/Vision/SoundAnalysis decoding (`--scope selected` aliases `selection`). `automation graph set` refuses existing outputs. `automation preview`/`apply` execute each item's taken branch (leaving `.filter`-dropped items untouched, gating `.audioMatch` on visited enabled nodes, and checking video-only steps per branch). `automation run` snapshots mid-chain `.exportPreset` grades, routes per-branch `.exportPreset` nodes when no CLI `--preset`/`--set` override is passed, and emits `graphSummary`, `workflowFiltered`, and `workflowSkipped`. `export batch` and `export carousel` (`--workflow` / `--workflow-file`) evaluate v18 graphs/filters and emit `graphSummary` while keeping batch/carousel preset selection. `unify plan|frame|run|recipe --workflow` supports linear-equivalent v18 graphs and fails closed (`E_AUTOMATION`) on branched graphs.
  - **v19:** Transitions, Clip Motion, Video FX, time-ranged layers, and animated/backed text overlays.
  - **v20:** Per-shot volume changes and Composite scene/title card edits.

## Unify videos

Packages ordered photos and videos into one MP4 with a style ("vibe"), pacing, transitions, cards, captions, and audio mix.

- **Styles (11):** `slideshow`, `screensaver`, `day-vibe`, `night-vibe`, `party-vibe`, `cinematic`, `memories`, `noir`, `highlights`, `before-after`, `beat-sync` (also in `capabilities.unifyStyles`).
- **Inputs:** Supply ordered paths, `--files-from` (same manifest rules as `export batch`), or `--scope` with `--workspace`. Duplicates are kept once; any missing or unsupported input fails `E_MEDIA` without dropping it (segments index `inputs` by position). With `--workspace`, Unify reads saved edits (never mutating the workspace); without it, each file uses media defaults.
- **Options JSON:** Partial object; omitted/`null` fields use the style recipe; unknown keys or out-of-range values fail `E_USAGE`. `--style` overrides `style`. Relative `audio.soundtrack` resolves beside `--options-file` (or CWD for inline JSON).

| Field | Values (default) |
|---|---|
| `style` | Style ID (`slideshow`). |
| `canvas` | `landscape-1080` (default), `landscape-4k`, `portrait-1080`, `square-1080`, `portrait-4x5`. |
| `fps`, `framing`, `codec`, `draft` | `24`, `25`, `30` (default), `60`; `blur-fill` (default), `fill`, `fit`; `h264` (default), `hevc`; `draft: true` = half size, lower bitrate. |
| `photoSeconds`, `maxClipSeconds`, `fullClips` | `0.5–60` s, `1–600` s, or `fullClips: true` (uncapped). |
| `trim` | `{"mode":"none|fixed|audio","startSeconds":0,"endSeconds":0}` (`fixed` trims `startSeconds`/`endSeconds` off each clip; `audio` trims leading/trailing silence). |
| `transition`, `transitionSeconds`, `motion` | `cut`, `dissolve`, `fade-black`, `slide`, `flash` (`0–5` s); `none`, `gentle`, `drift`, `push`, `punch`. |
| `order`, `seed` | `given` (default), `date`, `shuffle` (repeatable for same `seed`). |
| `styling`, `vibeStrength` | `vibe` (default) replaces look over crop/picture edits; `keep-edits` keeps saved grades. Strength `0–1`. |
| `beforeAfter`, `beatSync` | Enable Before/After wipe or beat-synced cuts for any style. |
| `title`, `endCard` | `{"title":"…","subtitle":"…","seconds":3,"background":"black|picture"}`. |
| `captions` | `none` (default), `date`, `name`. |
| `targetSeconds` | Total length `2–7200` s (`highlights` defaults to `30`). |
| `audio` | `{"clipAudio":"style|keep|mute","normalize":true,"noiseReduction":0.25,"soundtrack":"music.m4a","soundtrackVolume":0.8,"duck":true,"fadeOutSeconds":2}`. |

- **Plan, frame & run:** `unify plan` warnings (e.g. Beat Sync without steady beats) never fail the command. Soundtrack `duration` is the loop period from 0 to audio end (Beat Sync repeats on that period). `fps` rounds to integer within `0.001` else 3 decimals (`measuredFps` holds the raw rate when rounded). `unify frame` defaults `--time` to the midpoint of the first segment. `unify run` waits until finished and reads back actual width, height, duration, fps, frame count, audio, and file size. `unify frame`/`run` fail `E_EXISTS` on existing outputs (including dangling symlinks), stage in an owner-private temp dir (falling back to exclusive create + copy + verify on volumes like ExFAT, naming any visible partial file on interrupted copy), report `E_CANCELLED` on cancel, and `E_UNIFY` on analysis/render errors. `unify recipe DIRECTORY` saves `files.json` and `options.json` (replay with `unify run output.mp4 --files-from files.json --options-file options.json`; fails `E_EXISTS`/`E_IO`, naming recovery dir if interrupted).

```sh
cat > "$scratch/unify.json" <<'JSON'
{"style":"night-vibe","draft":true,"fps":24,"photoSeconds":2.5,"maxClipSeconds":2.5,
 "title":{"title":"Unify parity","seconds":1.5},
 "audio":{"soundtrack":"click-120.wav","clipAudio":"keep"}}
JSON
cp Samples/Media/SLog3-Cine-MovingChart.mp4 "$scratch/chart.mp4"
python3 -c 'import sys, pathlib; sys.path.insert(0, "Scripts"); from cli_tests.fixtures import write_click_track_wav; write_click_track_wav(pathlib.Path(sys.argv[1]))' "$scratch/click-120.wav"
"$cli" --workspace "$session" media add "$scratch/chart.mp4"
"$cli" --workspace "$session" media select "$scratch/chart.mp4"
"$cli" --workspace "$session" grade input slog3-cine
"$cli" --workspace "$session" unify plan Samples/Media/Sony-a7IV.ARW "$scratch/chart.mp4" --options-file "$scratch/unify.json"
"$cli" --workspace "$session" unify frame "$scratch/unify.png" Samples/Media/Sony-a7IV.ARW "$scratch/chart.mp4" --options-file "$scratch/unify.json" --time 3
"$cli" --workspace "$session" unify run "$scratch/unify.mp4" Samples/Media/Sony-a7IV.ARW "$scratch/chart.mp4" --options-file "$scratch/unify.json"
```

To build a reusable FFmpeg parity fixture (with `commands.sh` and `results/plan-*.json` for comparing against the app):

```sh
python3 -c 'import sys; sys.path.insert(0, "Scripts"); from cli_tests.test_unify import build_parity_fixture; build_parity_fixture(sys.argv[1], sys.argv[2])' "$scratch/unify-fixture" "$cli"
```

## On-device models and analysis cache

`models` and `analysis` commands work without a workspace.

- **Bundled vs downloaded models:** `models list --feature` filters by `denoise`, `auto-frame`, `batch-culling`, `shot-match`, `voice-isolation`, `frame-processing`, `smart-masks`, or `depth-effects`. Core ML models ≤ 100 MB (`sam2.1-small` 93.89 MB, `depth-anything-v2-small` 49.82 MB) ship bundled in release builds (`Lutty.app/Contents/Resources/Models/` and `Lutty_Models.bundle`) alongside `rnnoise` (2.85 MB), reporting `"delivery": "bundled"`, `"status": "bundled"`, and working offline (`--status installed` lists user downloads only). In unbundled dev builds, downloads fetch pinned Hugging Face Core ML revisions verified by size and SHA-256 and compile locally; `models fetch` writes progress to stderr, resumes interrupted downloads from partial files, skips bundled/system models (`reason: "bundled"`), and with `--all` skips models unsupported on this Mac.
- **Paths & overrides:** User store: `~/Library/Application Support/Lutty/Models` (`LUTTY_MODELS_DIR` overrides). Override bundled lookup with `LUTTY_BUNDLED_MODELS_DIR` (or `none`/`off` to force download mode). Set `LUTTY_OFFLINE=1` to refuse downloads.
- **Failures & locks:** `models fetch`/`verify` exit 1 on any failure while still returning the full JSON result. `models remove` refuses bundled/system models (`E_MODEL_NOT_REMOVABLE`) and active leased models (`E_MODEL_IN_USE`); `--all` skips bundled models. Model error codes: `E_MODEL_NOT_FOUND`, `E_MODEL_MISSING`, `E_MODEL_CHECKSUM`, `E_MODEL_RUNTIME`, `E_MODEL_NOT_REMOVABLE`, `E_MODEL_IN_USE`, `E_MODEL_OFFLINE`, `E_MODEL_UNSUPPORTED`, `E_MODEL_UNTRUSTED_HOST`, `E_MODEL_UNSAFE_PATH`, `E_DISK_SPACE`.
- **Analysis cache:** Stored in `~/Library/Caches/Lutty/Analysis` (`LUTTY_ANALYSIS_CACHE_DIR` overrides, or `off` to disable; errors use `E_ANALYSIS_CACHE`). `--feature` filters cache keys such as `media.metadata`, `media.cull`, `media.feature-print`, `shots.heuristic`, `shots.match-stats`, and `masks.*`. `analysis status` reports row count, bytes, limit, and scheduler pause state (`low-power-mode`, `thermal`, `memory-pressure`, `playing`, `user`, `none`); `analysis resume` (requiring `JOB_ID`, `--all`, or `--reason`, including `memory-pressure`) and `analysis run-now` (with no arguments, resumes all paused jobs) override those holds.

## Projects (`.luttyproj`)

Pass `--project PATH.luttyproj` as a global option (mutually exclusive with `--workspace`) to operate directly on a Lutty project package under its own advisory lock (`POSIXFileLock`). All standard workspace commands run against the package's isolated `edits.sqlite` and sidecars (`unify.json`, `composite.json`, `record.json`, `export.json`). Project errors exit 1 with `E_PROJECT`.

```sh
dist/lutty-cli project init ~/Projects/Autumn.luttyproj --kind edit --name "Autumn" --folder ~/Pictures/Autumn
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project info
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project rename "Autumn Trip" --rename-package
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project kind set reel
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project tabs list
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project tabs set --enable workflows
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project media add ~/Pictures/clip1.mp4
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project media remove ~/Pictures/clip1.mp4
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project media relink /old/clip.mp4 /new/clip.mp4
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project media status
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project consolidate --include-styles --dry-run
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project save-as ~/Projects/Autumn-Copy.luttyproj --consolidate
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project spawn ~/Projects/Autumn-Reel.luttyproj --kind reel --scope picked
dist/lutty-cli --project ~/Projects/Autumn.luttyproj project export --plan
dist/lutty-cli project import ~/Projects/Talk.luttyproj --composite-json ~/Movies/talk.composite.json
dist/lutty-cli project validate ~/Projects/Autumn.luttyproj
```

- **Direct commands (no `--project`):** `project init`, `project import`, and `project validate`. A new or spawned Reel (or switching kind to `reel`, or adding the first media to an empty untouched Reel) sets its shape from its media: `9:16` when most are upright, `16:9` when most are wide, and `9:16` when tied or empty.
- **Project-scoped commands (require `--project`):**
  - `project rename --rename-package` renames the `.luttyproj` directory without overwriting an existing package.
  - `project kind set` preserves all sidecars and edits non-destructively. `project tabs set` respects per-kind tab policy (`audio` is kept as an alias for the unified `video` rail group).
  - `project media remove` hides files from the project without deleting originals or edits (re-reading the linked folder keeps them hidden; re-adding restores their edits; `project media status` lists them in `removed`). Refuses files used by Composite (`E_MEDIA`), and files used by Reel unless `--from-reel` removes them from both.
  - `project consolidate` copies referenced media (and styles with `--include-styles`) into `<Project>.luttyproj/media/` and remaps paths across `edits.sqlite` and sidecars.
  - `project export` exports the project's canonical deliverable (`--plan` is lock-free; returns `E_PROJECT` on `.stream` projects).
- **Related settings keys:** `interface.reopenLastProject` (default `true`; `false` opens Project Hub), `general.dontSave` (`trash|keepCopy`), `general.scrollOverControls` (`panel|value`), `appearance.viewer.openingZoom` (`fit|actualSize`), `appearance.layout.expandPreviewHides` (`everything|inspector`), `appearance.layout.fullStripForVideo` (default `false`, slim row for videos), `export.location` (`omit|include`), `export.newProject.photoPreset` / `videoPreset` (`original`, `lastUsed`, or preset ID), `record.stopCue.onAir` (`recording|recordingAndBroadcast`), `timeline.reelPreviewsWhileIdle` (default `true`).

### Undo between commands

Undo and redo steps are saved in the project's `cli-history.json` (100 steps, 4 MiB; the oldest go first). They belong to that project only: Save As leaves them behind, and renaming the package, changing its kind, removing media, relinking, consolidating, or files being found in a new place clears them. If the same edit was changed in Lutty since, `history undo` refuses with `E_HISTORY`. Relinks, Record attachments and Composite steps that write another file aren't kept.

## Drafts

Drafts are ordinary `.luttyproj` packages in `<Lutty Projects>/Drafts/` (or `$LUTTY_PROJECTS_DIR/Drafts/`). Each has a `draft.json` saying what was asked, what was decided and whether it is ready. Edit one with the usual `--project PATH.luttyproj` commands. `project save-as` leaves `draft.json` out.

- `draft prepare --from FOLDER --shoot --with SECOND_FOLDER --offset 2 --reel` combines a shoot, applying a two-second correction to the second source. Use `--dry-run` to inspect the choice. Keep source folders connected until preparation finishes.
- `draft shoot NAME --asked TEXT --decided TEXT --pick PATH` prepares a local editable draft. Repeat `--pick` in carousel order and use `--alternative PATH` for reserves. Link each original using `--source 1=PATH` for the first developed picture, and so on. The number counts from one. Use `--recipe 1=burst.json` to attach the saved development recipe to pick 1. The linked originals must match the recipe. Keep the developed files and all linked originals.
- `draft replay DRAFT --replace PICK --with ALTERNATIVE --warmth 0.15` creates a separate draft. Replacement and warmth are optional. Replay uses existing developed pictures and stops for missing inputs. Use `draft replay DRAFT --recover-missing DIR` to develop missing TIFF or HEIC files into an existing folder. Recovery requires the stored recipe and matching hashes for every linked RAW. It creates new names, reports them in `recovered` and leaves the old draft alone. Restore other missing inputs first. Both commands leave delivery to the editor.
- `draft create NAME --asked TEXT` creates a draft. `--kind` is `edit` unless you set it. `--media-mode managed` copies the media into the package.
- `draft list` lists every draft without changing any. It gives a preview picture path, `busy: true` when another program is writing to the draft, and `problem` for a damaged one.
- `draft update DRAFT` changes what was asked or decided, or whether the draft is ready.
- `draft keep DRAFT` moves it into `<Lutty Projects>/` under a free name and adds it to recent projects.
- `draft discard DRAFT` moves it to the Trash. If it holds media that may be the only copy, it refuses without `--confirm`.
- `draft undo [PATH]` puts the last kept or discarded draft, or the one at `PATH`, back into `Drafts/`.

### Prepare a photo draft on arrival

The Mac app watches only sources you enable in Camera settings. To prepare one draft manually, preview the selection first.

```sh
lutty-cli draft prepare --from "$HOME/Pictures/Shoot" --dry-run
lutty-cli draft prepare --from "$HOME/Pictures/Shoot"
lutty-cli draft prepare --list
```

Use a folder path, `card`, `iphone` or `photos` with `--from`. If several volumes are mounted, add `--card VOLUME` to choose one. Lutty selects up to ten new five-star stills, or the newest eligible still when none has five stars. Use `--limit N` to lower the maximum. Each run works on one source. Use `draft prepare --forget ID` to remove an item from the arrival record without deleting the photo or its draft.

## Tutorials, updates, and generated docs

These commands run without a workspace or visible app window:

- `tutorial list` filters by Help › By Job groups (`start-here`, `whole-jobs`, `photos`, `video`, `fix-part`, `many-files`, `automate`). `tutorial show` returns numbered steps, action IDs, estimated duration, next suggested guide, completion recap, and bundled `samples` base names. `tutorial verify` reads a JSON array of action IDs (such as count steps `select:2`/`reel-add:3`) or `"skipped"`; only the expected next action (or `"skipped"`) advances the sequence, returning completed/skipped/ignored counts, next step, and completion status (send the final `export` event after output is ready). `tutorial check` validates actions, pages, and bundled `samples` metadata.
- `updates list` and `updates show VERSION` (`latest`, `vX.Y.Z`, `X.Y.Z`, or `unreleased`) read `Docs/CHANGELOG.md`.
- `docs generate shortcuts|settings|commands [OUTPUT]` renders Markdown from `ShortcutAction`, `SettingsRegistry`, or `Command.all` (writing `OUTPUT` or returning inline `markdown` JSON). Run `Scripts/dev docs` to regenerate [commands.md](commands.md) and settle any merge conflict in it.
- `help examples` prints worked commands for whole jobs. Name one to see only that: `help trim-and-send`, `help snap-and-send`, `help teach-live`, `help fly-pick-share`, `help share-to-post`, `help day-out-to-post` or `help one-video-many-clips`.

## Tests

Headless CLI tests do not open Lutty. Full CLI scenarios require the Git LFS samples, including the CC0 Sony RAW fixture, and FFmpeg/ffprobe.

```sh
./Scripts/samples/fetch-samples.sh
./Scripts/dev test                         # Swift fast tier
./Scripts/dev test parity                  # Docs/commands.md + cli-parity.json entries check
./Scripts/dev test cli                     # CLI smoke tier (no Samples or FFmpeg)
./Scripts/dev test cli --tier full         # All headless CLI scenarios
./Scripts/dev test cli --tier full --match unify
```

Native visual tests are opt-in because they open Lutty windows on the desktop and write PNGs to `dist/cli-visual/`:

```sh
dist/lutty-cli ui screenshot "$scratch/looks.png" \
  --app dist/Lutty.app --page looks --file Samples/Media/Sony-a7IV.ARW --look Samples/Looks/Warm.cube
./Scripts/dev test cli --tier visual
./Scripts/dev test cli --tier full --with-ui
```

`--backend content` captures app content with the rendered viewer frame; `window` captures the macOS window (requires Screen Recording permission); `auto` chooses based on permission state.
