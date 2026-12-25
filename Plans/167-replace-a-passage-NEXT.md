# 167 · Replace narration or a demonstration

**NEXT.** Select a sentence or range in a lesson. Choose **Voice only**, **Screen only** or **Both**. Play context, count in, record a new take, compare the joins and choose Keep, Retry or Cancel. Offer an ordinary voiceover in a gap as well. No multi-clip editor required.

**Voice only, first version written on 25 December 2026.** In Audio, choose a passage, record a take or choose a sound file, listen to it in place, then Keep, Retry or Cancel. A take that doesn't fit says by how much and never changes speed. `lutty-cli audio replace` does the same with an existing file. Not built: replacing the screen, a count-in, matching the level or room tone of the speech around it, and an explicit ripple.

## Cut once, reuse the work

- Start with voiceover and replacement narration. Check the microphone, prevent monitor feedback, retain a little room tone, offer short fades and match neighbouring speech level using [21](21-clear-speech-NEXT.md). Keep the original available until explicit acceptance.
- For a changed interface, locate occurrences using OCR or a transcript search. Play the existing narration privately while recording the replacement demonstration. Preserve unaffected sound, layout, introductions and ending. Offer manual alignment to words and visible actions.
- Default to retaining the selected interval. If the new take does not fit, show the difference and offer trim, retry or an explicit ripple with affected chapters shown. Never silently accelerate speech. Use [141](141-edited-sources-and-sync-NEXT.md) to remap cues. Recheck anchors, clicks, captions and screen crops locally.
- Keep replacement files as independent sources with stable IDs. Store the selected take and range in the edit. Undo restores the old passage. Update the relevant transcript, summary and affected clip exports only. Restore approvals only when the underlying revision matches.

Provide CLI plan, audition and apply for an existing replacement file. Automation records the edit and source requirements without activating a microphone. Exercise shorter and longer takes, interrupted recording, a changed button position, missing replacement media, undo and relink. Verify unchanged timing outside a fixed replacement, audible joins and complete chapters after a ripple.
