# Find Frames implementation

Owner request · 16 December 2026. For the shipped interface and CLI, see `lutty-cli help frames` and the code (the old pre-ship specification was archived).

1. **Source and timing** — in LuttyCore parse SRT and WebVTT, enumerate embedded streams from the original file, support a query, cue IDs, adjacent-line matching and sync, resolve time points, ranges and Moments. Use one prepared video timeline, nearest actual timestamps, bounded clipped windows, deterministic quantiles and seeded sampling. Map source versus edited clocks explicitly.
2. **Smart picks** — in LuttySemantic analyse bounded candidate sets with local Apple Vision, sharpness, exposure, face quality and shot changes. Support best, diverse, per-shot, portrait, cinematic, reaction, storyboard, visual match, reference and personal favourites. Offer optional text embeddings from a configured local encoder. Cache analysis for whole-film search. Keep reasons and scores. No checkpoint redistribution or automatic downloads.
3. **Delivery** — use a shared render and plan API with PNG/JPEG, labelled contact sheets, source/edit fingerprints, dry runs, saved selections, replay, collision checks, cancellation and a machine-readable manifest.
4. **CLI** — standalone and project/workspace paths, versioned JSON, capabilities, command help and a self-contained lutty-cli help frames guide. Cover prerequisites, search and selection, safe previews, examples, output schemas, troubleshooting and exit semantics.
5. **Viewer** — Frame menu, palette and transport entry, search, timeline controls, marks, review, precise replacement, smart ranking, export and Copy CLI. Reuse Moments for undoable edits. Use the same frame plan and renderer as CLI.
6. **Verification** — bounded generated fixtures, wrapper builds, static checks, CLI tests, review, MKV exercise including cue 19 of Sintel, help walkthrough and docs. Record any unverified paths in Docs/OPEN_ISSUES.md.

## Verification record

The debug macOS app and CLI were packaged together. The focused Swift run passed 31 tests. The two CLI scenarios exercise search, preview, extraction, replay, Moments, embedded MKV tracks and variable presentation timestamps. The CLI smoke run passed all 14 scenarios and strict parity covered 321 commands.

On the 720p Sintel MKV, track discovery found ten text streams. Searching the English SRT for “Scales” produced seven rows of five frames. Replaying cue 19 produced the same five timestamps as the saved normal sample. A local “close-up” query returned three frames with face-size evidence without OpenCLIP. See [open verification](../../Docs/OPEN_ISSUES.md) for the remaining manual checks.

## Planned hand-off to Collections

Keep the current single-film picker and standalone CLI usable independently. Add **Add to Collection** to a checked strip, individual frame, saved selection and contact sheet. Transfer source identity, exact rational presentation time, track, cue and offset, colour interpretation, look references and crop. Avoid rasterising credits or re-extracting at rounded seconds. Preserve existing replay choices.

[Project search](../143-shoot-search-NEXT.md) finds candidates across films. [Make Collection](../179-make-collection-NEXT.md) owns curation. [Book proofs](../180-book-proofs-NEXT.md) owns layout and delivery. Keep `lutty-cli help frames` self-contained and include a worked selection-to-book example with the proposed commands when they ship. Check direct extraction and a collection master before added treatments agree at the identical sample.
