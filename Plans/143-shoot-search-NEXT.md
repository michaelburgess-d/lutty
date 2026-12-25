# 143 · Search a whole shoot by picture, words and time

**NEXT · L.** Return a still or a playable range inside a clip. From one result jump to the original timestamp, inspect nearby frames, mark a Moment or add a reviewed selection to a Reel. Reuse Media search, Find Frames and the selected project's media list.

**Built.** `collection search` finds words in the subtitles of every film in a collection, and pictures when a search model is installed, and says what it covered. The Collections page runs the same search, and adds a match as one step to undo or shows it in the grid. A video is sampled every 2 seconds, up to 600 times, instead of 24. The same search reads words shown in photos and film frames on this Mac, with nothing to install, and remembers them for each file.

**Left:** samples for each shot, transcripts, and qualifying the picture search on real footage.

## Replace sparse video coverage

`SemanticIndexer.sampleTimes` currently caps a video at 24 samples. In a half-hour talk that gives a 72-second interval. Keep a cheap initial pass but show its coverage. Index representative frames per shot, adding samples on meaningful action, composition, slide or text changes and periodic samples across long static shots. Refine candidate ranges on demand. Retain actual presentation times. Benchmark log and HDR thumbnails with and without the normal input transform before choosing a model input.

## Index and retrieval

1. Extend `SemanticIndexStore` and existing analysis caches with source revision, track, interval, evidence type, extractor/model version, confidence and coverage. Share source evidence among [versions](123-edit-snapshots-and-virtual-copies-NEXT.md). Invalidate only affected data. Resume interrupted indexing and prioritise selected media over background work using [125](125-performance-overhaul-NEXT.md).
2. Join shot boundaries, motion, focus, composition, cull quality, timestamps, camera, location, marks and Moments. Add OCR with region, language and repeated-slide grouping. Import [source transcripts](20-captions-and-transcript-editing-NEXT.md), corrections and permitted live drafts. Project hits to surviving edited ranges. Show source-only matches separately.
3. Move optional visual text search beyond `LUTTY_SEMANTIC_MODEL_DIR` into Settings with model provenance, download size, storage, removal and offline status. Qualify retrieval before enabling it. Keep literal text, metadata, manual marks and Vision similarity usable without a download.
4. Intersect explicit filters first, then rank visual, dialogue and OCR hits. Honour quoted words. Collapse adjacent near-duplicates while retaining separate appearances. Explain each hit with time and evidence. Mark incomplete, unavailable and zero-result states separately. Never infer an action from a single frame without qualifying the match.
5. Expose index status, pause, clear, query and exact range resolution in CLI JSON. Keep transcripts, locations and OCR local to authorised project media. Exclude private presenter text. Omit dialogue from shared proof metadata by default. Search itself is transient. Committing a Moment or selection to an edit goes through normal History and Automation.

## Qualification

Build a labelled local set including a brief event between old sample times, two appearances of a slide, a spoken phrase, a portrait burst, S-Log3, rotated footage and a negative query. Compare current and proposed recall in the first five hits, first relevant rank, time error, index size, energy and cold/warm latency. Include 50 representative queries before tuning the visual threshold. Check model-free behaviour, resumption, deletion, relink and an edited range appearing twice. Reuse a result in Find Frames and confirm the same presentation timestamp in the CLI.

## Search a selection of films and photographs

Keep search project-scoped. Let a [collection](179-make-collection-NEXT.md) search its named sources together or restrict results to chosen films, camera folders or a time interval. Keep source names, exact frame times and subtitle-track identities alongside the selection. Reuse [Find Frames](frame-finder/implementation.md) for neighbouring samples. An offline subtitle can yield a dialogue match without pretending a frame is available.

1. Start with phrases, subtitle cues, time, Moments, reference images and existing smart picks. Group hits by film and shot. Show coverage and let the person expand an occurrence into neighbouring frames even before the other sources are indexed.
2. Add local evidence for palette, light, contrast, framing, negative space, subject position and repeated visual motifs. Offer **More like this**, **Similar composition** and **Find a facing image** using the current selection. Support likeness or deliberate contrast. Keep literal matches, measured features and inferred meaning distinguishable.
3. Rank within a shot for sharpness, exposure, visibility of a face or gesture and absence of a transition. Offer visually diverse alternatives across shots and films. A deliberately soft or dark photograph remains selectable. Give pins and explicit artist choices precedence over scores.
4. Return candidate IDs, evidence, search coverage and exact resolvable times to both app and CLI. Keep search text and dialogue private by default. Re-indexing cannot move a saved pick. A local model is optional for descriptive searches. Report unsupported concepts instead of inventing results.

Test a repeated subtitle in two films, a colour query against a monochrome reference, similar compositions with different palettes, a single-frame gesture, a missing track and a partially indexed source. Measure accepted picks and time to the first useful pair under [160](160-workflow-benchmarks-NEXT.md).
