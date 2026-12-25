# 21 · Clear speech and automatic music balance

**NEXT.** Start with the existing Clearer Speech control in Video and reuse it in [Finish Recording](178-finish-recording-NEXT.md). One action previews a conservative mix. Listen to the same short passage before and after at matched playback volume. Offer a strength control, Reset and an optional detail view. Show which track is being treated. If speech is uncertain, suggest a passage to audition and leave the original alone.

Use existing processing and separate music tracks. Do not require a transcription, model download or [stem separation](183-stem-separation-DEFER.md). Keep recording, live monitoring and the meeting application's microphone routing untouched.

## Steps

**Steps 1 and 2 are written.** Music follows speech in Video, Reel and Composite, and **Level Dialogue** sets the shot volumes in one undoable step. Protecting music or applause by hand, and a list of clipped sections, are left out until someone needs them.

1. Build a speech activity envelope from the chosen dialogue source, with manual protection for music or applause. Apply attack, hold and release to the music bus in edited time. Allow independent audio crossfade lengths and equal-power or linear fades without moving the picture cut. Constrain overlaps to available audio handles and explain any shortening.
2. Offer **Level dialogue** with before/after loudness, gain limits, true-peak headroom and a list of unusually quiet or clipped sections. Measure speech only, avoiding gain boosts in silence. Present editable suggestions using [140](140-volume-for-each-shot-NEXT.md) where appropriate. Keep dialogue levelling separate from final programme normalisation.
3. Evaluate a selected room-tone sample, conservative noise reduction and dereverberation against current Clearer Speech. Include dry/wet audition and a bypass. Compare speech clarity, pumping and consonant loss on real rooms before exposing experimental processing.
4. Save approved fades, ducking parameters and level decisions with the mix. Record them for Automation. Add CLI analysis, preview and apply, including source IDs and measured ranges. Share the resolved curves through [141](141-edited-sources-and-sync-NEXT.md). A separate soundtrack must not be ducked again by a stem operation.

Check a quiet speaker followed by loud music, a breath, a deliberate pause and overlapping speech. Compare exact envelope boundaries on seek, trim and speed change. Report decoded loudness and true peaks via [99](99-robustness-performance-and-code-quality-pass-NEXT.md).
