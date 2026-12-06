# Moments

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [62](62-visual-nle-timeline-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md) as UX-040, 089. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Mark the interesting parts of a clip as **moments**: a point with a range around it, a score and the reasons it was flagged. Add them by hand with one key, or let **Find Moments** suggest them from sound and motion. Moments show on the timeline, drive fast scrubbing, feed Media sorting, and give Unify a place to start an automatic edit.

Stage 1 has the source-time model and the CLI commands for listing, adding, adjusting, dismissing and removing manual moments. The workspace stores them beside the grade. The app library uses separate moment records with bookmarks so adding a moment cannot change grade defaults or render fingerprints. The shared journal supports atomic moment edits and can replay both grade and moment changes. The app timeline lane supports manual entry, navigation, bounds changes, dismissal and deletion. Those commits share undo and record ordered version 4 Automation operations. Keyboard, drag and VoiceOver behaviour in the running app still need verification.

Milestone 2 (Stages 2–5: automatic `SoundAnalysis` + 50 ms RMS loudness novelty and Vision registration/subject-motion/face/saliency detection, `AnalysisCache` / `AnalysisArtifactStore` signal caching, Media `Interest` & `Moments` sort/filter, video-tile heat strips & tooltips, **Media › Moments** inspector disclosure, `MomentsController` background jobs, Transport Moments menu, **Play Moments Only**, undoable **Keep Only Moments**, Automation v13 `momentsAction`, and `media moments analyze|keep-only` / `media list --sort interest|moments --moments` CLI parity) is now built, `xhigh`-reviewed (with findings `R1`–`R13` fixed), and verified headlessly on `ws2/c-moments-clips-speed`; live GUI checks and real-footage threshold calibration via `Scripts/moments_probe.py` remain open in `OPEN_ISSUES.md`.

Moments project through constant-speed sections and remain stored in source time. Holds interrupt the visible highlights. The app lane and `media moments` use the same sample-aligned sections as playback and export. A point or editable range must stay in playing footage. Version 4 Automation can add and adjust source-time moments on a retimed target.

## Why

In the reference folder, six clips of 5–19 minutes hold 76 of 114 minutes. Finding the good 20 seconds in a 19-minute clip by scrubbing is the slow part of the job, and it is slow in every editor workflow, not only Unify.

Unify's current pick is the loudest window in each clip. Loudness alone is a weak signal for outdoor footage: one long clip in the reference folder opens with two minutes of continuous loud audio, which is more likely engine noise than a highlight. What those bursts contain has not been checked.

## The model

- **Point and range.** A moment has a `time` and a `start…end` range, all in source time, so it survives cuts and re-ordering. The timeline maps it to edited time for display.
- **Score and reasons.** `score` is 0–1. `reasons` lists what triggered it: `speech`, `laughter`, `shout`, `motion`, `subject`, `faces`, `trim`, `manual`.
- **Origin.** `auto` (detector), `user` (added by hand) or `trim` (a trimmed copy located by [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md)).
- **State.** `suggested`, `kept` or `dismissed`.

### Suggestions are not edits

Lutty's rule is that anything a user commits is undoable, recorded by Automation and available from the CLI. Detector output is not a commit. So:

- **Suggested** moments live in the analysis cache. They can be recomputed and are never in history.
- **Kept, dismissed, adjusted and hand-added** moments are saved with the clip's edit and are undoable.
- **Dismissals persist.** A dismissed range is stored so a later analysis does not bring it back. A new suggestion overlapping a dismissed range by more than half is dropped.

Moments never change pixels or audio. They are stored beside the grade, not inside it, so adding one does not invalidate render caches or Unify's edit fingerprint.

### Range heuristic

A fixed 5 s is the fallback, not the rule.

1. Start at the score peak.
2. Grow outward while the score stays above 40% of the peak.
3. Bias earlier: a sound-triggered moment gets 2 s before and 3 s after by default, because the thing people react to happens before the reaction.
4. Clamp to 2–12 s. Merge moments closer than 1.5 s.
5. Snap each end to the nearest speech gap within 0.75 s, so it does not cut a word.
6. Never extend into a removed timeline section.

Clips of 15 s or less are treated as deliberate: when they pass the score threshold they get one whole-clip moment instead of excerpts.

All constants are starting values to tune in stage 0.

### Clip summary

Each clip gets `interest` (its best score, lifted slightly by count), `momentCount`, `interestingSeconds` and the union of reasons. Sorting, filtering and the tile display read the summary.

## Experience

### Where it lives

| Place | What it shows |
|---|---|
| Transport (`TransportView.swift`) | A Moments menu button: Find Moments, Add Moment at Playhead, Play Moments Only, Keep Only Moments, Clear Suggestions |
| Timeline (`TimelineEditor.swift`) | A moments lane above the section strip, on the same time scale |
| Media inspector (`MediaPanel.swift`) | A Moments disclosure listing each moment; **Find Moments in Folder**; Interest and Moments sort keys; a Has Moments filter |
| Media tiles (`Filmstrip.swift`) | A thin heat strip under the poster and one tooltip line |
| Jobs tray | One cancellable job per analysis run |
| Unify | Reads resolved moments; see [plan 70](70-unify-auto-edit-and-parts.md) |

### Primary workflow

1. Open a long clip. Press **⇧M** or choose **Find Moments**. Suggestions appear on the lane as they are found.
2. Press the next-moment key to jump between them. Each press plays from the range start.
3. Press **Return** on a moment to keep it, **Delete** to dismiss it, or drag an end to adjust it. Adjusting keeps it.
4. While playing, press **M** to drop your own moment at the playhead.
5. Choose **Keep Only Moments** to cut the clip down to them, or leave the clip whole and let Unify use them.

### Timeline lane

```
moments   ┌──┐      ╔════╗            ┌───┐   ⚑
sections  ███████████████████░░░░████████████████
          0:00                               13:40
```

- Hollow bracket: suggested. Filled: kept. Flag: added by hand. Dismissed moments are hidden.
- Hover shows `0:42–0:47 · speech, laughter · 0.81`.
- Click jumps and selects. Drag an end to resize. Right-click offers Keep, Dismiss, Cut to This Moment and Delete.
- The lane sits above the section strip, so it does not collide with plan 30's suggested-cut ticks inside the strip.

### Controls

| Control | Default shortcut | Notes |
|---|---|---|
| Add Moment at Playhead | `M` | Works during playback. Uses the default range. |
| Find Moments | `⇧M` | Current clip. Runs in the background after 500 ms. |
| Previous / Next Moment | `⌥,` / `⌥.` | Comma and period already step frames. |
| Keep / Dismiss | `Return` / `Delete` | Only while a moment is selected. |
| Play Moments Only | — | Transport toggle; playback skips between ranges. |
| Keep Only Moments | — | One undoable timeline edit. Uses kept moments, or all suggestions when none are kept. |
| Find Moments in Folder | — | Media inspector; visible or selected videos. |

`M` alone is unbound today (`[`, `]` and `B` are taken). Confirm every default against `Shortcuts.swift` and plan 51's Media keys before binding.

### Media surfaces

- **Sort:** Interest, Moments.
- **Filter:** Has moments, No moments, Not analysed.
- **Tile:** a 3 pt heat strip of score along the clip, and a tooltip line such as `3 moments · speech, laughter · 0:42 of 13:40`.
- **Inspector list:** poster, time, length, reasons, score, with Keep and Dismiss per row. Click a row to jump.

### History, Automation and CLI

- Keep, dismiss, adjust, add, delete and Keep Only Moments are transactions under `EditScope.timeline`.
- Automation records Find Moments and Keep Only Moments as steps with their parameters, so a workflow can run them on other clips. It records hand-placed moments the way it records a timeline split.
- Navigation and Play Moments Only are not recorded.

## Model and platform

Built-in frameworks only, no downloads. Label names must be read from the frameworks at runtime, not assumed.

| Signal | API | Use |
|---|---|---|
| Sound classes | SoundAnalysis `SNClassifySoundRequest(classifierIdentifier: .version1)` | Speech, laughter and shouting as positives; engine and wind as negatives. Check `knownClassifications` for the exact labels. |
| Loudness novelty | The 50 ms RMS envelope Unify already computes (`UnifyActivity`) | Level relative to a rolling 20 s median, not absolute level. |
| Camera steadiness | Vision `VNTranslationalImageRegistrationRequest` between sampled frames | Penalise whip pans and shake. |
| Subject motion | Frame difference after removing the registered camera shift | Something moving in a steady frame. |
| Subject presence | Vision saliency, face rectangles, `VNClassifyImageRequest` | Faces and salient subjects. Whether the classifier's labels cover the footage's subjects must be checked. |
| Owner evidence | Trim ranges from plan 53; hand-added moments; kept timeline sections | Highest weight. |

Frames are sampled at about 2 per second at 256 px on the long edge, through the same neutral render used for posters so HLG and log clips are judged on a normal picture. Audio analysis reads one primary audio track; iPhone clips carry a stereo track and a 4-channel spatial track, and summing them would distort the levels (see [plan 22](22-match-audio.md)).

The score is a weighted sum per 0.5 s bin. Peaks above a threshold become moments, capped at one per 20 s of clip plus the top three.

## Implementation

### New files

- `Sources/LuttyCore/Moments/Moment.swift` — `Moment`, `ClipMoments` (committed moments and dismissed ranges), `ClipInterest`, and `resolve(committed:suggested:)`.
- `Sources/LuttyCore/Moments/MomentSignals.swift` — per-bin signal tracks and their cache payload.
- `Sources/LuttyCore/Moments/MomentDetector.swift` — pure scoring and range building from signals. No media access.
- `Sources/LuttyCore/Moments/MomentAnalyzer.swift` — reads audio and frames and produces signals.
- `Sources/LuttyApp/MomentsController.swift` — observable state, analysis tasks, Jobs entries.
- `Sources/LuttyApp/MomentsLane.swift`, `MomentsInspector.swift` — the lane and the list.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/LibraryStore.swift` | Store optional moment records and bookmarks by file path, beside the grade records. Older libraries load without the field. |
| `Sources/LuttyCore/EditHistory.swift` | A moments change alongside grade changes under `.timeline`. |
| `Sources/LuttyApp/TimelineEditor.swift` | Mount `MomentsLane` in the existing `GeometryReader`; raise `PreviewLayout.videoLaneHeight` when a clip has moments. |
| `Sources/LuttyApp/TransportView.swift` | The Moments menu button and the Play Moments Only state. |
| `Sources/LuttyCore/Shortcuts.swift` | `addMoment`, `findMoments`, `previousMoment`, `nextMoment`, `keepMoment`, `dismissMoment`. |
| `Sources/LuttyApp/MediaPanel.swift`, `Filmstrip.swift` | Sort keys, filter, heat strip, tooltip line, inspector disclosure. |
| `Sources/LuttyCore/AutomationWorkflow.swift` | Find Moments and Keep Only Moments steps. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift`, `UIActions.swift` | The commands below and matching UI actions. |

### Caching

Signals are the expensive part and are keyed by source only, so changing weights or range constants re-scores without decoding again. Plan 00's `AnalysisCache` is not in the codebase yet. If it has landed, use feature IDs `moments.signals.audio` and `moments.signals.visual`. If not, stage 2 adds a small file cache in Application Support with the same key shape and moves to `AnalysisCache` later.

Analysis pauses during playback and export.

## CLI contract

```sh
lutty-cli --workspace "$session" media moments analyze [--scope SCOPE] [--force] [--dump-signals PATH]
lutty-cli --workspace "$session" media moments list [--file PATH] [--state suggested|kept|dismissed|all]
lutty-cli --workspace "$session" media moments add SECONDS [--start S] [--end S] [--label TEXT]
lutty-cli --workspace "$session" media moments set ID [--start S] [--end S] [--state kept|dismissed]
lutty-cli --workspace "$session" media moments remove ID
lutty-cli --workspace "$session" media moments keep-only [--state kept|all]
lutty-cli --workspace "$session" media list --sort interest|moments
```

Times are edited seconds, matching `timeline`. Results report both edited and source times:

```json
{"id": "…", "time": 44.2, "start": 42.0, "end": 47.1, "sourceStart": 42.0, "sourceEnd": 47.1,
 "score": 0.81, "reasons": ["speech", "laughter"], "origin": "auto", "state": "suggested"}
```

## Verification

- **Stage 0 probe.** `Scripts/moments_probe.py` runs `media moments analyze --dump-signals` on a folder and prints, per clip, the suggested ranges, their reasons and the suggestions per minute. Where plan 53 has located a trimmed copy, it prints whether a suggestion overlaps that range by at least half. The reference folder has four such pairs. This is an accuracy sweep, so it is a script, not a test.
- **Unit tests (`MomentDetectorTests`).** Synthetic signal arrays: a single peak gives the asymmetric default range, two close peaks merge, a long plateau clamps at 12 s, ends snap to a speech gap, a dismissed range suppresses a matching suggestion, a short clip gets one whole-clip moment.
- **Persistence and history (`MomentsStoreTests`).** Round-trip through `LibrarySnapshot`, an older snapshot without the field, undo and redo of keep, dismiss, adjust and Keep Only Moments.
- **Analyser.** A generated two-second clip with a tone burst at a known time; assert a loudness-novelty peak there. Give the suite a `.timeLimit`.
- **CLI.** `media moments add`, `list`, `keep-only`, then `timeline list` shows the expected sections.
- **App.** Build the `LuttyApp` target and capture `ui screenshot --page media` with a clip that has moments.

## Stages

0. **Probe.** The signal dump and the script, run on real folders. Decide weights and thresholds here. If audio signals do not separate chosen ranges from the rest, stop and rethink before building auto-detection UI.
1. **Manual moments.** Model, persistence, history, `M` at the playhead, the lane, navigation and the CLI. Useful with no detector.
2. **Audio detection.** Sound classes and loudness novelty, Find Moments, the Jobs entry, suggestions on the lane.
3. **Visual signals.** Steadiness, subject motion and presence.
4. **Media surfaces.** Sort, filter, heat strip, tooltip, inspector list, Find Moments in Folder.
5. **Scrub and cut.** Play Moments Only and Keep Only Moments.

Size: **L**. Stage 1 is **M** on its own.

## Risks and open questions

- **The detector is unproven.** Nothing here has been run on real footage. Small or distant subjects may not register in saliency or motion, and wind can mask speech.
- **Ground truth is thin.** Four trimmed pairs are a start, not a benchmark. Hand-added moments from real use should feed the probe over time.
- **Classifier labels.** The sound and image label sets must be read at runtime. If the needed classes are missing, the audio path falls back to loudness novelty plus speech detection.
- **Multi-track audio.** Confirm which track SoundAnalysis reads from a multi-track file. If it cannot be chosen, decode the primary track and feed a stream analyser.
- **Cost.** Sampling frames from two hours of 10-bit HEVC has not been measured. The audio pass is cheap; the visual pass may need to be opt-in per folder.
- **Too many suggestions.** A lane full of brackets is worse than none. The per-clip cap and the threshold are the main controls.
- **Shortcuts.** Plan 51 claims several single keys in Media. Settle the two plans' keys together.
