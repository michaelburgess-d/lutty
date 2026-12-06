# Whiteboard Pacing

Shorten instructional recordings by speeding up stretches of handwriting or drawing and keeping explanations at their original pace. Build on the shared timeline and constant-speed edits in [Plan 42](42-speed-changes-NEXT.md).

## Editing a whiteboard recording

1. Open an iPad whiteboard recording or a recorded whiteboard scene. Select a range on the timeline and choose **Keep Narration**, **Speed Up Drawing**, or **Cut** beside it.
2. Default to the original pace. **Speed Up Drawing** offers a few constant-speed presets and shows the resulting duration on the range. **Cut** uses the existing ripple setting.
3. Preview across the affected joins and adjust the range or speed in place. Each committed edit supports Undo, Automation and the CLI through the shared timeline.

When narration overlaps drawing, keep the original pace by default and flag the overlap for review. Explore recording replacement narration over a selected range separately, after the basic workflow is proven.

## Detect and speed up silence

1. Choose **Speed Up Silence** from the timeline controls or the relevant inspector pane. Scan the **Whole Clip** or **Between In and Out Points**. Use the selected narration track, show which track is being scanned, and ask for a track if there is no clear choice. A clip with no usable audio still supports manual pacing.
2. Mark candidate silences on the timeline. Use a minimum silence length and an adjustable threshold so room noise can count as silence while short pauses and breaths can retain their original pacing. Leave a short margin around speech. Quiet audio alone does not establish that drawing is happening, so let the editor preview, adjust, or skip individual candidates.
3. Choose one speed for the accepted ranges, such as **2×**, **4×**, or **8×**, or enter a supported custom rate. Show the projected duration and time saved before applying. Keep scanned ranges inside the chosen scope and preserve any existing speed edits unless the editor explicitly chooses to replace them.
4. Apply the accepted ranges as one undoable edit through the shared timeline. Keep speech and unselected ranges at their existing pace. Automation records the accepted ranges and rate. The CLI supports scanning and applying reviewed results.

## Acceptance check

Use a ten-minute whiteboard lesson with alternating drawing and explanation, plus one passage with both at once. Speed up drawing-only spans in a few edits, preview every join, and export. The narration stays intelligible at its original pace, the overlapping passage stays intact by default, and the rendered timing matches the preview.

Scan the same lesson once as a whole clip and once between points that fall inside two quiet stretches. Confirm that the bounded scan clips both candidates to the marked range and leaves everything outside it alone. Test quiet speech, room noise, an existing speed edit and a clip without audio. Skip one candidate, apply the rest at a chosen rate, and confirm that a single Undo restores the previous edit, the displayed duration agrees with export, and no spoken words are accelerated in the fixture.
