# Unify Auto Edit and Parts

> **UX overhaul follow-ons (6 Dec 2026):** The Unify tab's UX is planned in [plan 68](68-unify-tab-UI-NEXT.md). That covers O-7 (Template and Grading sections; "Reel" kept; "Instagram Reel" preset), and the Unify thread signs off before implementation.

Let Unify start from an automatic edit: take several excerpts from each long clip using [moments](54-moments-NEXT.md), keep short clips whole, order by capture date, and split the result into parts of a chosen length. Add optional chapter cards per day or event, and use [Match Audio](22-match-audio.md) across the set.

> The Unify generator is owned by a separate thread (`AGENTS.md`, `UNIFY-RESUME.md`). This plan describes changes to `Sources/LuttyCore/Unify/` and the Unify tab for that thread to schedule. Nothing here should be built by another agent without its agreement.

## Why

Unify today takes one window from each clip and makes one movie.

- **One window per clip.** The planner builds one entry per item and picks the loudest window up to the clip cap. A 19-minute clip contributes one excerpt.
- **One output.** `targetSeconds` scales every duration to fit one length. There is no way to get several movies from one selection.
- **Manual start.** The browser has search and a kind filter. Selection order is click order, or capture date.

In the reference folder, six long clips hold two thirds of the footage, and the natural result is one film per trip, each a few minutes long.

## What the engine already supports

Checked in the code:

- `UnifyPlan.Segment` already carries `item`, `sourceStart` and `sourceDuration`, so several segments can point at one item.
- `UnifyAudioMixer` keys its streams by `segment.index`, not by item.
- `UnifyCompositor.init` validates each segment against its item independently.
- A picture card's backdrop uses the first segment of its item, which stays valid.

Not yet checked, and part of stage 1: what `UnifyCompositor.layers` is keyed by, the thumbnail cache in `UnifyWorkspace`, and the storyboard's drag reordering, which assumes one segment per selected file.

## Experience

### Auto

1. In the Unify browser, group by day ([plan 53](53-capture-metadata-and-clip-organisation-NEXT.md)) and click a group's **Add Group in Order**, or select files by hand.
2. Click **Auto**. Unify:
   - drops rejects, duplicates and too-short clips;
   - orders by capture date;
   - turns on moment excerpts;
   - picks the canvas from the majority orientation;
   - proposes a target length from the material.
3. The storyboard shows one tile per excerpt. Excerpts of one clip share a coloured edge and a `2/4` badge.
4. Everything Auto set is an ordinary option and can be changed. **Auto** is a starting point, not a mode.

If moments have not been analysed for some clips, Auto offers to run Find Moments first, and falls back to today's loudest window for clips without any.

### Parts

1. Set **Parts** to **By length** and choose about 10 minutes.
2. The storyboard splits into Part 1, Part 2 and so on, each with its own length and warnings.
3. **Export Video…** asks for one name and writes `Name – Part 1.mp4`, `Name – Part 2.mp4`. Parts render one after another as one job with overall progress.

### Controls

| Control | Placement | Default | States |
|---|---|---|---|
| Auto | Browser toolbar | — | Disabled with no selection |
| Excerpts | Inspector › Pacing | One per clip | One per clip (today), Moments |
| Keep short clips whole | Inspector › Pacing | On, 15 s | 5…60 s |
| Excerpts per clip | Inspector › Pacing | Up to 4 | 1…12 |
| Every clip appears | Inspector › Pacing | On | On, Off |
| Parts | Inspector › Output | One video | One video, By length, By group |
| Part length | Inspector › Output | 10 min | 1…60 min |
| Break at | Inspector › Output | Day | None, Day, Event |
| Chapters | Inspector › Cards | None | None, Day, Event |
| Match clips | Inspector › Audio | Off | Off, Levels, Levels and tone (plan 22) |

## Design

### Excerpts from moments

The engine stays pure: the caller resolves moments and passes them in.

- `UnifySource` gains `moments: [UnifyMoment]`, each `{start, end, score}` on the clip's **edited** timeline. The app and CLI map plan 54's source-time moments through `TimelineEdits.editedTime(forSourceTime:)` and drop any that fall in removed sections.
- `UnifyItem` carries them through analysis unchanged.
- With **Excerpts: Moments**, the planner builds candidate entries:
  - a clip no longer than the short-clip limit is one whole-clip candidate;
  - a longer clip contributes one candidate per moment, up to the per-clip limit, best score first;
  - a clip with no moments contributes today's loudest window.

### Fitting a target length

Uniform scaling stays for the final adjustment. Selection comes first:

1. If **Every clip appears** is on, take each clip's best candidate.
2. Add the remaining candidates in score order until the target is reached. Short whole clips get a small score bonus, since they were shot on purpose.
3. Put the chosen entries in order: item order, then source time within a clip.
4. Apply the existing scale to close the remaining gap, with the existing warning when the target cannot be reached.

With no target length, every candidate within the per-clip limit is used.

### Joins between excerpts of one clip

Two excerpts of one clip are a jump cut. Use a straight cut with a short dissolve of about four frames regardless of the style's transition, and do not repeat the clip's caption after its first excerpt.

### Parts

`Unify.planParts(items:options:)` returns `[UnifyPlan]`. It partitions the ordered entries before timing:

- **By length.** The number of parts is the total length divided by the part length, rounded up. Parts are balanced, so there is no short last part. A boundary moves to the nearest day or event break when one lies within 20% of the part length.
- **By group.** One part per day or event. A group longer than twice the part length is split by length.
- An excerpt is never split across parts.

Each part is planned as its own reel, with its own fades, beat sync and optional title card. Title text can include `{part}`, `{parts}`, `{date}` and `{place}`. The place comes from plan 53's saved names; Unify never looks one up itself, and `{place}` is left out when no name is saved.

Rendering reuses the single-movie path once per part:

- Every output name is checked before the first render starts, so a clash fails early.
- Each part is published exclusively, as today.
- Cancelling stops the current part and skips the rest. Finished parts stay.

### Chapters

A chapter card is a card segment inside one movie, placed before the first excerpt of each day or event. It needs a new segment kind, `chapter`, because `title` and `end` are assumed to be first and last. Its text comes from the group: date, place name when one is saved, and clip count if wanted.

### Auto

Auto is app and CLI logic over existing options, not engine behaviour:

- **Canvas.** Majority orientation by duration. Warn when a large share of clips is the other orientation, for example "18 portrait clips will be shown over a blurred fill."
- **Target length.** Suggest the sum of chosen moments, rounded, capped at 10 minutes per part.
- **Exclusions.** Rejects, and files flagged duplicate or too short by plan 53.

## Implementation

### Files to change (Unify thread)

| File | Change |
|---|---|
| `Sources/LuttyCore/Unify/UnifyItem.swift` | `UnifyMoment`; `moments` on `UnifySource` and `UnifyItem`. |
| `Sources/LuttyCore/Unify/UnifyOptions.swift` | `excerpts`, `shortClipSeconds`, `maxExcerptsPerClip`, `everyClipAppears`, `parts`, `chapters`. All optional with today's behaviour as the default, so existing option files decode. |
| `Sources/LuttyCore/Unify/UnifyPlanner.swift` | Candidate entries, selection before scaling, same-clip joins, `planParts`. |
| `Sources/LuttyCore/Unify/UnifyPlan.swift` | `Segment.Kind.chapter`; `excerpt` and `excerptCount` on a segment; `part` on a plan. |
| `Sources/LuttyCore/Unify/UnifyCompositor.swift`, `UnifyRender.swift` | Render chapter cards; audit per-item assumptions; render a list of plans. |
| `Sources/LuttyApp/UnifyWorkspace.swift`, `UnifyBrowser.swift`, `UnifyPanel.swift` | Auto, the new options, excerpt badges, part sections in the storyboard, multi-part export. |
| `Sources/LuttyCLI/UnifyCommands.swift`, `Contract.swift` | `--auto`; parts in results and outputs. |

### Storyboard reordering

Today, dragging a storyboard segment reorders the selection, one segment per file. With excerpts, dragging any excerpt moves its whole clip, and excerpts keep source order inside the clip. Reordering single excerpts is out of scope.

## CLI contract

Options JSON:

```json
{"excerpts": "moments", "shortClipSeconds": 15, "maxExcerptsPerClip": 4, "everyClipAppears": true,
 "parts": {"mode": "length", "seconds": 600, "breakAt": "day"},
 "chapters": "day"}
```

- `unify plan` reads moments from the workspace for each file. Without a workspace there are none, and each clip falls back to its loudest window.
- `unify plan --auto` applies the Auto choices and reports them under `auto`.
- With parts, `unify plan` returns `parts`, an array of plans, plus a `summary` with the part count and total length. `plan` remains the first part, for older callers.
- `unify run OUTPUT.mp4` with parts writes `OUTPUT-part-01.mp4`, `OUTPUT-part-02.mp4` and returns one result per file. It fails with `E_EXISTS` before rendering if any of the names is taken.

## Verification

- **Planner tests (`UnifyPlannerTests`).** Pure data, no media: a clip with three moments gives three segments in source order; a short clip stays whole; a clip without moments uses the loudest window; selection meets a target within the existing tolerance; the per-clip limit holds; the default options give exactly today's plans.
- **Parts tests.** Balanced part lengths, a boundary snapping to a day break, an excerpt never split, one part per group.
- **Parity.** Extend `Scripts/cli_unify.py` with a fixture that has saved moments, and compare app and CLI plans as the existing fixtures do.
- **Render.** One small multi-excerpt reel and one two-part run on generated one-second clips. Assert that each file decodes and matches its plan's duration. Give the suite a `.timeLimit`.
- **CLI.** A name clash on part 2 fails before part 1 is written. Cancelling during part 2 leaves part 1 in place.
- **Performance.** Measure plan time and render time for a ten-minute part from long 10-bit HEVC sources. The only recorded figure is 84.8 s of 1080p from photos in 57 s.

## Stages

1. **Excerpts.** Moments on sources, candidate entries, selection, same-clip joins, the per-item audit, CLI options.
2. **Auto.** Exclusions, ordering, canvas choice, the browser button and `--auto`.
3. **Parts.** `planParts`, multi-part export and CLI output naming.
4. **Chapters.** The new segment kind and its cards.
5. **Match Audio.** Hook up plan 22's option.

Size: **L**. Stage 1 is **M**.

## Dependencies

- **[54 · Moments](54-moments-NEXT.md)** for the excerpts. Stage 1 can be built and tested with hand-added moments before any detector exists.
- **[53 · Capture Metadata](53-capture-metadata-and-clip-organisation-NEXT.md)** for day and event groups, duplicates and the too-short flag.
- **[22 · Match Audio](22-match-audio.md)** for stage 5.

## Risks and open questions

- **HDR sources.** 55 of the 59 reference clips are HLG. Explicit HLG input transforms are still open in `OPEN_ISSUES.md`, and Unify writes SDR. How these clips look through Unify today has not been checked and should be, before this plan is relied on for phone footage.
- **Long-clip cost.** `OPEN_ISSUES.md` already lists the loudest-window search and main-actor planning as costs for long clips. Excerpts add more candidates per clip.
- **Jump cuts.** Several excerpts from one static shot can look like a glitch. The per-clip limit and a minimum gap between chosen moments are the controls; both need tuning on real footage.
- **A new segment kind changes the plan format.** Parity fixtures and any saved plans need regenerating.
- **Plan shape for parts.** Returning both `plan` and `parts` keeps older callers working but duplicates data. The Unify thread should decide whether to version the result instead.
- **Selection versus scaling.** With a target, selection can drop a clip the user added by hand when **Every clip appears** is off. The storyboard should list what was left out.
