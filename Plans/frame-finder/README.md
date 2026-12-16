# Find Frames

**Design and scope · 16 December 2026.** See the [implementation plan](implementation.md) and [shipped command syntax](../../Docs/CLI.md). Lutty already has [single-frame commands](../../Docs/CLI.md), a [Frame menu](../../Sources/LuttyApp/WorkflowActions.swift) and [Moments](../../Sources/LuttyCore/Moments/Moment.swift).

Start with the line you remember. See every time it occurs, compare the pictures just before and after it, and keep the stills you want. A time, a subtitle cue and a marked Moment should lead to the same frame picker. The picker should also work headlessly on a single file without creating a project.

## Why a strip of five

I tried the [720p MKV and English SRT of *Sintel*](https://durian.blender.org/download/). Searching for “Scales” found seven of 26 cues. Cue 19 runs from 05:38.750 to 05:42.000. Its midpoint, 05:40.375, gives a wide rooftop shot. Looking either side reveals a different choice of pictures.

| Five picks over the same five seconds | Actual source timestamps | What the frames show |
|---|---|---|
| Uniform | 05:38.375, 05:39.375, 05:40.375, 05:41.375, 05:42.375 | A close-up, three wide shots, then a different close-up |
| Normal | 05:39.292, 05:39.958, 05:40.375, 05:40.792, 05:41.458 | One close-up, then four wide shots |

**Default to uniform.** The two frames outside the subtitle are especially useful here. Offer Normal to concentrate on the delivery, and **During cue** to stay inside the line. Keep an exact, single-frame option one click away.

The standalone concept uses precomputed views of all 26 cues. It previews commands, restricts Time to cue midpoints and holds exact marks in memory. The full-size examples were decoded with FFmpeg. Five uniform PNGs matched the decoded RGB bytes from a video-only MP4 remux. This experiment does not verify Lutty rendering or arbitrary MKV support.

## CLI first

Use a new structured `frames` group. Preserve `frame SOURCE OUTPUT --time SECONDS` and `export frame OUTPUT` as they are. In the following examples paths are relative to the directory containing the movie and subtitles.

```sh
# Search the sidecar alone, even if the movie is offline.
lutty-cli frames find --srt Sintel.en.srt --text Scales --context 1

# Extract the five pictures in the first row above.
lutty-cli frames extract Sintel.mkv ./stills \
  --srt Sintel.en.srt --cue 19 --around 2.5 --count 5 --distribution uniform

# A single command for the same search across every occurrence.
lutty-cli frames extract Sintel.mkv ./matches \
  --srt Sintel.en.srt --text Scales --all-matches \
  --around 2.5 --count 5 --distribution normal --dry-run

# Sample a reaction just after a line, or stay within the line.
lutty-cli frames extract Sintel.mkv ./reaction \
  --srt Sintel.en.srt --cue 19 --anchor end --before 0 --after 2 --count 5
lutty-cli frames extract Sintel.mkv ./during \
  --srt Sintel.en.srt --cue 19 --during-cue --count 3

# Use an exact point, a range, or a list of precise picks.
lutty-cli frames extract interview.mp4 ./near --at 00:12:34.500 --around 3 --count 9
lutty-cli frames extract interview.mp4 ./overview --from 60 --to 120 --count 12
lutty-cli frames extract interview.mp4 ./keepers --at 62.125,00:01:07.000,72.25

# Read kept Moments on the current project video. Sample around each marked point.
lutty-cli --project Film.luttyproj frames extract ./review \
  --moments kept --around 1 --count 5 --render edited
```

### Find

- `find` returns cue number, stable file-order ID, original start and end, adjusted times, display text and optional neighbouring cues. Include match count and warnings in the existing versioned JSON envelope. Keep stdout machine-readable and progress on stderr. No video preparation for an external SRT search.
- Default to literal, case-insensitive Unicode text. Join wrapped lines, collapse whitespace and ignore formatting tags for matching. Preserve original text for display. Add `--regex` explicitly. Match once per cue. Allow phrases split over adjacent cues, with one combined interval and both IDs.
- `--cue 19` selects the printed SRT number. Where numbers repeat, require the file-order ID via `--cue-id`. `--match 2` selects the second chronological hit. If a query matches several cues, require an occurrence or `--all-matches` before writing. Finding nothing returns an empty list. Extraction with no targets returns a clear error and writes nothing.
- Accept UTF-8 with optional BOM, CRLF, multiline text and comma or dot milliseconds. Warn with line numbers for malformed ranges. Never renumber following cues silently. Keep overlapping cues distinct.
- Prefer explicit `--srt`. Offer same-name sidecars and a language picker in the UI. Apply `--subtitle-offset 0.750` to move all cues 750 ms later, before locating points. `--offset` moves an individual target after choosing start, middle or end. Show both adjustments and leave the SRT unchanged.

### Plan and write

| Question | Proposed rule |
|---|---|
| How many? | `--count` is **per point or range**. A bare point gives one frame. An explicit window or range defaults to five. Reject a count above one without an interval. Show the total before export. Seven hits × five gives 35 requests. |
| Where? | Accept seconds, `MM:SS.mmm` or `HH:MM:SS.mmm`. These are elapsed times. A cue defaults to its midpoint. `--anchor start\|middle\|end` changes it. `--around 2.5` means 2.5 seconds **on each side**. Asymmetric before/after, a bounded range and During cue are mutually exclusive alternatives. |
| How are picks spaced? | Uniform uses the middle of each of N equal time bins. Normal uses the same evenly spaced probabilities, mapped through a normal distribution truncated to the interval. Its centre is the point, or the midpoint for a range. Default σ is the full requested width divided by six. Offer `--sigma` in seconds. An odd count includes the centre for symmetric windows. |
| What about random samples? | Keep default results repeatable. Offer `--random --seed 42` for actual random draws from either distribution. Store the seed and algorithm version. Display and export in time order. |
| What if there are too few frames? | Intersect the window with available footage before sampling. Report any clipping. Choose distinct presentation timestamps inside the half-open interval, nearest first with earlier ties. Resolve collisions with the closest unused frame. If only three exist, write three and explain the shortfall. Never manufacture frames. Reject a bare point outside the film. |
| Do overlapping searches produce copies? | Reuse a file for identical resolved frame and render settings, keeping all contributing hits in the manifest. Preserve different times even when the pictures look alike. A future “visually distinct” option should be explicit. |
| What gets written? | Full-resolution PNG by default, JPEG by choice. Use a safe stem, cue ID if applicable, sequence number and sortable timestamp. Avoid dialogue in filenames. Write a versioned `frames.json` with source identity, track, cue IDs, requested and actual rational times, render settings, omissions and paths. Include dialogue only on request. Refuse collisions by default. |

`--dry-run` reports hits, candidate times, expected outputs and conflicts without writing files. Label estimates if exact decoding is still required. Add `--sheet-only preview.jpg` for a cheap labelled contact sheet, one row per match, then `--save-plan picks.json` and `--plan picks.json` for exact replay. Check source identity and edit revision before replay. Store actual selected times after manual changes. Keep written files separate from project undo.

## In the Mac app

Open **Frame › Find Frames…** or choose **Find Frames** from the command palette. A temporary inspector replaces the current inspector and restores it on close. Leave ordinary Save Frame, Copy, Reel Cover and the transport time readout’s click-to-start behaviour intact. Add **Go to Time…** to the transport’s contextual menu.

1. **Locate.** Switch between **Subtitles**, **Time** and **Moments**. Drop an SRT onto the inspector. A result row shows its timestamp and highlighted words. Arrow through results to preview them. Return seeks to the chosen anchor. Show the adjacent lines on expansion. Shift-select rows or choose **All 7 matches** for batch work. A cue search never creates a caption overlay.
2. **Mark.** Press **M** over visible footage to keep a Moment using the existing command. Use the existing previous/next Moment shortcuts. Select **Point** or **Whole range** in Moments. Default to the exact marked point, independently of the Moment’s usual two seconds before and three after. **Add Moment** explicitly persists a mark. Browsing hits leaves the edit untouched.
3. **Set the window.** Offer **Exact**, **Around**, **During cue** or **Range** as applicable. Show count, before/after, Uniform or Normal and a small ruler. Shade the subtitle duration and draw actual picks as ticks, with a taller playhead. Let users drag endpoints. Keep σ, seed and sync offset in a disclosure. Never obscure the image with permanent captions.
4. **Review.** Replace the media selector temporarily with candidate thumbnails. Click a tile to inspect it, use the checkbox to include it, and step by real frames to fine-tune it. Offer **Replace with playhead**. Preserve reviewed rows when changing search. For several cues, expand into a contact sheet with one row per cue. Offer **Keep one per row** for building a collection. Regenerating a reviewed row should preserve pinned picks or ask before replacing them.
5. **Deliver.** Show **Export 12 stills…** with the actual unique count. Offer PNG/JPEG, destination, a labelled contact sheet and **Copy CLI Command**. Copy the recipe when untouched, or exact times or a saved plan after review. Run as a cancellable Job and offer Reveal in Finder. Search text, cue shading and time labels stay out of clean stills.

Use the [design guide](../../Docs/DESIGN-GUIDE.md) with one primary action, tabular timecodes, the centred viewer and tonal selection. Keep text input shortcuts local. Give each thumbnail a VoiceOver description with cue, exact time and inclusion state. Focus, checkmarks and playhead height must work without colour.

## Integration and delivery

1. **Start with file paths.** Build one shared cue parser, sampler and frame resolver in LuttyCore. Ship `frames find` and `frames extract` with external SRT, time/range selectors, both deterministic distributions, preview planning and a manifest. Reuse the existing input interpretation and still renderer. Sort requests and decode nearby frames together. Keep a prepared MKV alive throughout the job. Avoid launching a process per pick.
2. **Add review and project support.** Wire the inspector, the existing Moments model and the contact sheet to the same plan. Source time is the clock for SRT and standalone files. For edited rendering, project source anchors through the timeline and label both clocks. Time entry in Edited mode uses edited time. Report deleted anchors, gaps, ambiguous mappings and unsupported render paths. Offer Source explicitly. Never silently substitute another shot. Preview the same grade, crop, overlays and Frame FX settings that will be exported. Committed marks and saved project choices need Undo, Automation and CLI parity.
3. **Then expand search.** Read embedded text subtitle streams from the original container before [MKV preparation](../../Sources/LuttyCore/Matroska.swift), which omits them. The tested MKV has ten subtitle streams. Its English cue 1 ends at 01:49.220 while the separate SRT ends at 01:50.500. Show the selected track and avoid merging sources. Support WebVTT and folder-wide searches. Later add transcript cues from [Plan 20](../20-captions-and-transcript-editing-NEXT.md). Treat bitmap subtitles, OCR, automatic sync drift correction and SMPTE/drop-frame input as separate work.

**Acceptance checks.** Use tiny generated constant- and variable-rate clips with known frames. Cover duplicate cue numbers, a clipped window at zero, end-exclusive ranges, repeated hits, seeded replay, a missing MKV tool, cut-away marks, collisions and cancellation. Verify the UI and CLI resolve the same timestamps and compare exported pixels at identical settings. Keep the large film as an optional manual check.

*Experiment credit.* *Sintel* © copyright Blender Foundation | durian.blender.org. [Project downloads](https://durian.blender.org/download/) · [Sharing terms](https://durian.blender.org/sharing/) · [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The experiment uses extracted frames, cropped thumbnails and the English sidecar. No film assets are required in the repository.
