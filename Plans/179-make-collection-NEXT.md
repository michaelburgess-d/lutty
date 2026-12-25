# 179 · Make Collection

**NEXT.** Choose photographs, film frames or both. See them together, make a sequence and generate a proof. Open a focused Collections workspace from Media or Find Frames. One still, a sequence or a contact sheet can still be exported directly.

**Built.** Collections are saved in the project with their own undo. The Collections page in Media and `collection …` gather photos and exact film frames, reorder, pin, rate, note and step them, and give each film, picture and collection its own look. Numbered stills, a contact sheet and a PDF proof come out in order. A missing or changed file is never used silently.

**Left:** crops and Fill, side-by-side comparison, a facing-page preview, suggested sequences, section breaks, copying looks back to the project, and collection steps in Automation.

**When `stream/protect` is on main:** write the collections file in `ProjectSidecars.writeFinishingMoves` too, include files that only a collection names in `filesNamedBySidecars`, and check that `ProjectPathRemap.updated` still covers collections.

## First useful version

1. **Gather.** Create a named collection from selected photos, checked frame picks or a saved extraction manifest. Add more films and photographs later. Reuse [Find Frames](frame-finder/implementation.md) and [143](143-shoot-search-NEXT.md). A manual selection works without indexing or inference.
2. **Choose.** Show a contact sheet, an ordered strip and an optional facing-page preview. Rate, annotate, reorder, pin or remove individual placements. Step through actual adjacent frames without losing the opening choice. Compare two candidates side by side. A change to one placement leaves all others alone unless explicitly applied together.
3. **Treat.** Give each film an independent photographic treatment. Allow photos to retain their project version or a collection-specific treatment. Offer one optional look across the book using [153](153-linked-looks-NEXT.md). Compare source, film and final appearances. Per-placement overrides of either look are reversible. Keep edits inside the collection unless explicitly copied back.
4. **Sequence.** Start with manual order. Offer a proposed order by chronology, recurring motif, palette, visual rhythm or deliberate contrast. For a facing page show a small set of alternatives and reasons. Keep pinned positions, facing pairs, section breaks and intentional repeats. Regenerate only the selected span. Explain incompatible pins instead of dropping a choice.
5. **Proof.** Send the current order and exact revisions to [180](180-book-proofs-NEXT.md). Return directly to the offending frame or page from any warning. Save and resume with no need to rerun search.

## Project and edit contract

A project owns named collections. An entry references a source revision and version or a film track and exact presentation timestamp. A placement has its own stable ID, order, crop, overrides, rating, optional note and credit preferences. Reuse an entry on multiple pages without duplicating the original. Store cue ID, timing offset and relevant track revision explicitly. Retain the edited-to-source mapping for picks from an edited timeline.

Keep thumbnails disposable. An offline original may display a marked proxy. Block affected full-resolution deliveries until the source is restored or the placement is explicitly omitted. Validate a relink against the source and actual selected frame. Never substitute another edition of a film or a nearby sample silently. Removing a placement preserves the source and other uses. Show dependencies before removing referenced project media.

Group each accepted edit into a single undoable action. Recipes may carry treatment or sequencing rules. Exact choices require matching sources. Extend [142](142-automation-and-cli-NEXT.md) with proposed `collection create|add|list|suggest|apply|proof|export`. Support dry runs, exact pick IDs, ordered JSON, pinned pairs, proposed changes and stale-revision rejection. Exclude private notes and dialogue from external manifests by default.

## Acceptance

Make a collection from two variable-rate films and a photograph. Include duplicate cue numbers, two frames within one displayed second, a deliberate repeat and one independent override. Reorder around a pinned spread, replace one frame, undo, reopen, move a film and relink it. Verify the actual frame samples, order, independent treatments, notes and proof after CLI replay. Ensure edits to a collection never rewrite the source film, original photo or an earlier approved book.
