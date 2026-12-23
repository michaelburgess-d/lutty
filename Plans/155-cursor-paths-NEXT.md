# 155 · Correct a recorded cursor movement

**NEXT.** Select a passage in Composite and choose **Smooth pointer**. Show the recorded and proposed paths, then offer **Keep**, **Redraw** or **Reset**. Use this after capture. Live feedback stays in [119](119-live-legibility-and-show-keys-NEXT.md).

- Preserve the recorded log. Store overrides as timed points in screen-source coordinates. Smooth tremor, remove detours and change speed within a selected interval without moving the underlying picture or sound. Keep meaningful stops, drag endpoints and real click targets fixed by default.
- Let the author move a click marker, replace a path between two points or add an illustrative path over a still. Mark added movements clearly in the editor and manifest. A drawn click never executes an action. Warn if it conflicts with what the recording shows.
- Offer size, contrast and emphasis per theme. Use cursor replacement only when recorded separately. For a cursor embedded in pixels offer highlight or magnifier instead. Never draw a duplicate. Missing telemetry should disable only the affected tools.
- Map overrides through screen resize, crop, zoom, trim and retime using [141](141-edited-sources-and-sync-NEXT.md). Recompute affected focus suggestions, keeping pinned camera moves. Expose the exact edit ranges in CLI and Automation. Undo returns the original path.

Test a curved drag, a stationary selection, a display-scale change, missing samples and a screenshot demonstration. At normal and slowed playback verify target positions, unchanged sound duration, click alignment, unchanged frames outside the interval and parity after export and reopen.
