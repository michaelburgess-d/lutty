# Long-Form to Clip Sequence (Lesson to Clips)

Turn one long recording — a lesson, talk, podcast, meeting or event — into a numbered sequence of finished short clips in one pass: find the segments, trim them cleanly, put a title card on each, name them in sequence and export them ready to publish. Born as "lesson to clips" for e-learning, designed to be useful for any long-form source. Approved for `-NEXT` on 7 Dec 2026 as part of the live technical educator set (plans 118–124).

## Why

The valuable unit of a two-hour lesson is rarely the two hours. It is the twelve explainers, demos and answers inside it — each worth publishing on its own as a course module, a searchable help clip or a social short. Today making those means a dozen rounds of manual selecting, trimming, titling, naming and exporting in Batch. The analysis to find the segments mostly exists (Moments in [Plan 54](54-moments-NEXT.md), shots in [Plan 30](30-shot-detection-and-per-shot-grading.md), transcripts in [Plan 20](20-captions-and-transcript-editing-NEXT.md)); what is missing is the assembly line that turns segments into finished, consistently presented clips.

## Experience

### Where it lives

- **Batch › Clip Sequence** (and `Media` context menu `Make Clip Sequence…` on a single long file): one setup screen, one review list, one export run. In a Talk & Composite project it also appears in Composite as `Export as Clip Sequence…` over the composed timeline.

### From long file to publishable clips

1. **Choose how to split.** `By Moments` (Plan 54 interest ranges), `By Chapters/Markers` (timeline markers and Composite scenes), `By Transcript Topics` (Plan 20 paragraphs/pause structure), `By Silence` (speech-bounded segments), or `Manual In/Out list`. Combinations are allowed; the plan shows the resulting segment count and total duration before anything renders.
2. **Review the sequence.** A storyboard-style list (reusing the Visual NLE Timeline, [Plan 62](62-visual-nle-timeline-UI-NEXT.md)) shows each proposed clip with a poster frame, start/end, duration and its working title. Drag to reorder, uncheck to skip, split or merge rows, and nudge a clip's trim in place. Nothing here edits the source's own timeline — the sequence is its own document.
3. **Trim rules, applied uniformly.** Configurable head/tail handles (`keep 0.4 s before first word`), `Trim to first/last spoken word` (needs Plan 20), minimum clip length (shorter segments merge into a neighbour or are dropped, by rule), and a per-clip override wherever the rule gets it wrong.
4. **Auto title cards.** Each clip can open with a title card from a chosen Text preset. The title text resolves by fallback chain — marker/scene name → slide title by OCR (Vision text recognition on the poster frame) → first transcript sentence → `Clip N` — and is always editable in the review list. A matching end card (`Next: …` or a series outro) is optional. Title cards are ordinary committed Text overlays on the clip's export, not baked source edits.
5. **Sequence naming.** One filename pattern for the whole run with tokens — `{index:02} - {title}`, `{course}/{module}/{index} - {title}` — reusing the token machinery in `TextTokens`/export naming and the collision-safe allocator. The export plan shows every final filename before the run starts.
6. **Export set per clip.** Each clip can emit several deliverables at once via Export Sets: landscape master, vertical 9:16 (using the saved per-aspect crop), audio-only, caption sidecars (Plan 20). One failed clip never blocks the rest, and the queue groups results by clip with `Reveal`, `Share…` and `Save to Photos` like other exports.

### Course-shaped extras (optional toggles)

- Write a `clips.md`/`.csv` contents file beside the exports: number, title, duration, source timestamps — a ready-made module listing for an LMS page or video description.
- Emit YouTube-ready chapter text for the *original* long video from the same split, so the long and short forms stay consistent.

## Design

- A `ClipSequence` is a lightweight document (source identity + ordered ranges + titles + trim rules + export set) stored in the project beside the source's edit, referencing source time only. Rendering resolves each clip through the source's *existing* grade, timeline and audio edits first, then applies the clip's trim and cards — so improving the master grade and re-running updates every clip.
- Title detection is analysis, cached through the shared analysis store ([Plan 00](00-ml-foundation-NEXT.md)): transcript segmentation from Plan 20, OCR via Vision, Moments from Plan 54. Each detector is optional; the plan states which evidence each clip's title came from.
- Vertical variants reuse per-aspect crop variants and [Plan 72](72-unify-comic-split-screen-NEXT.md)/Unify framing where present; a subject-centred AutoFrame suggestion is offered per clip but never applied silently.

## Implementation

### New files

- `Sources/LuttyCore/ClipSequence.swift` — sequence model, split detectors' shared segment type, trim-rule resolution, title fallback chain and naming-pattern resolution (pure, unit-testable).
- `Sources/LuttyApp/ClipSequencePanel.swift` — setup, storyboard review list and export hand-off.

### Existing files to change

- `Sources/LuttyApp/BatchPanel.swift`, `MediaPanel.swift` — entry points.
- `Sources/LuttyCore/ProductionExport.swift`, `ExportSets.swift`, `ExportNames.swift` — grouped per-clip export plans and sequence tokens.
- `Sources/LuttyCore/Moments/` and the Plan 20 caption track — read-only segment/title inputs.
- `Sources/LuttyCLI/BatchInput.swift`, `Contract.swift` — CLI parity below.

## CLI contract

```sh
lutty-cli clips plan --file lesson.mp4 --split moments --titles auto
lutty-cli clips export --file lesson.mp4 --split markers --name "{index:02} - {title}" \
  --set landscape,vertical --title-card "Lesson Title" --out Clips/
lutty-cli clips chapters --file lesson.mp4 --split markers   # prints YouTube chapter text
```

`clips plan` is dry-run by design: it prints every clip's range, resolved title, trim result and final filenames without rendering.

## Verification

- Unit tests for trim rules (speech-bounded trims never cut a word; minimum-length merge cases), title fallback order and naming-pattern collisions (two identical titles still produce distinct filenames).
- A 10-minute generated lesson fixture (three topics, one silent drawing stretch, one off-topic aside) splits, titles and exports with durations matching the plan to the frame, and preview pixels matching export for card frames.
- Re-running after changing the source grade changes clip output but keeps ranges/titles; undo of the whole sequence creation is one History step.

## Stages

1. **Core sequence:** split by Moments/markers/manual, storyboard review, trim rules, sequence naming, grouped export.
2. **Titles:** auto title cards with the fallback chain (transcript and OCR), end cards, contents file and chapter-text output.
3. **Per-clip export sets:** vertical variants, audio-only and caption sidecars per clip; Composite timeline as a sequence source.

## Dependencies

[Plan 54](54-moments-NEXT.md), [Plan 20](20-captions-and-transcript-editing-NEXT.md) (speech trims, transcript titles, captions), [Plan 62](62-visual-nle-timeline-UI-NEXT.md) storyboard, [Plan 42](42-speed-changes-NEXT.md)/timeline mapping, Export Sets and Text presets. Works without Plan 20 in stage 1 with reduced title/trim evidence.

## Risks and open questions

- Automatic splits will sometimes cut mid-thought; the review list and dry-run plan are the product, not an afterthought, and no stage auto-exports unreviewed splits by default.
- Naming patterns must sanitise titles for the filesystem deterministically (same input → same filename on re-run) so re-exports overwrite predictably.
