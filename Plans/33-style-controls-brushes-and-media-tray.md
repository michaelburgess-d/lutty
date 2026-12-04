# Custom adjustment brushes, RGB controls and the media tray

**Design proposal for review.** A first-time user should be able to adjust exposure, paint that adjustment onto a face, and fine-tune its strength while keeping the image and the affected layer in view. A person writing a Generation prompt should have the full height of the workspace and a clear way to pick a reference when needed.

## Media tray

Try a single **Show Media / Hide Media** button anchored at the lower left of the workspace on every tab. Keep that button reachable when the tray is closed. Use the same existing media selector for picking a reference, a cleanup source, a Batch member or a Unify source. Its accessible name and expanded state should communicate what pressing it will do.

| Context | Initial proposal | What to check |
| --- | --- | --- |
| Generation prompt | Start collapsed. Show the selected source by name and thumbnail next to the action that uses it. | Opening the page with a video already selected should leave the prompt, output modes and Review Cost in view. |
| Generation references and Clean Up | **Choose Media…** opens the tray in place. Show the chosen clip or still and, for frame cleanup, the chosen time. Keep an explicit close button. | Opening and closing the picker must retain the prompt, mode, references and chosen frame. Video and SVG retain their existing reference capabilities. |
| Editing, Batch and Unify | Start with their existing tray visible. Remember an explicit change per tab. | Opening the tray on Generation must preserve its visibility elsewhere, selection, order, scroll and playhead. Verify that a person can still pause playback when the selector is hidden. |

Compare collapsing only the selector against collapsing the selector, lanes and transport together. The first option keeps playback controls visible. The second frees more space on Generation and at the minimum window size. Test a compact transport with the collapsed tray before choosing a default for clip-editing tabs.

## Styles inspector

The current inspector opens **Style Layers**, **Style Library** and **Style Controls** as separate sections, with the library above the adjustments. The proposed ordering below is a workflow hypothesis. Measure it with actual editing tasks.

| Layout to compare | Where the common tasks live | Main tradeoff |
| --- | --- | --- |
| One column with disclosures | Put the editing target and common adjustments first. Put the searchable library behind a disclosure. Expand brush settings when painting. | Long slider tracks support precise adjustments. Expanded sections still compete for height. |
| Two columns | Pair related controls when the inspector is wide enough for a label, value and useful drag range in each column. Fall back to one column when space is tight. | More controls fit above the fold. Short tracks and a crowded keyboard focus order can slow fine edits. |
| Compact target and control groups | Keep **Whole Image** or the selected layer visible above a **Tone & Color / RGB** switch. Keep the stack one action away and show a compact layer list while painting. | Switching groups adds a click but preserves slider width. The active target and any adjustments in a hidden group must remain obvious. |

Start the comparison with Exposure, Contrast, Highlights, Shadows and Saturation in the first group. Put less frequently changed controls behind a disclosure. Let people close the library while grading and return to the same library search and scroll position. Prototype a hybrid of grouped controls and width-dependent columns as well as the one-column baseline.

## Painting slider settings

- **New Adjustment Brush** creates an editable local adjustment layer with an empty mask and starts painting. Name the active target above its sliders. Show the same Tone & Color and RGB controls for the whole image and the layer.
- For someone who has already adjusted the whole image, prototype **Move Adjustments to Brush…**. Show which settings will move, leave unrelated settings intact and transfer them in one undoable edit. The formerly global effect should then appear only where painted. Do not silently apply the same exposure twice.
- **Save as Custom Style…** stores the adjustment values as a named entry in the Style Library. Keep the brush strokes with the image. Applying that style on another image can cover the whole frame or start a fresh brush layer. Specify what happens to existing layers when someone later edits a saved style.
- Distinguish global scene controls from post-render layer adjustments. On RAW, Log and HDR sources, moving a curve across a tone transform can change the result even under a fully painted mask. Compare full-mask pixels with the original global adjustment and establish supported transfer semantics before offering the move action.

## RGB by tonal range

In the **RGB** group, try a row of labelled tonal-range buttons for **All**, **Shadows**, **Midtones** and **Highlights**, with three sliders underneath for **Red**, **Green** and **Blue**. For example, choose **Shadows** and raise **Red** to add red to dark parts of the image. This targets a tonal range, including neutral dark pixels. Selecting only objects that are already red would require a separate hue selection.

Use icons with accessible text, keyboard selection and a visible indication of stored changes in each range. Switching ranges or returning to Tone & Color must preserve the values. Specify the luminance space, soft overlap between ranges, reset behavior, gamut handling and pipeline order. Test neutral ramps and saturated patches for sudden colour changes at range boundaries.

## Evaluation and implementation

At 820×570, 1280×820 and a wider inspector, try raising exposure, lowering red in highlights, moving an adjustment to a brush, returning to whole-image grading, applying a saved style and attaching a clip on Generation. Count scroll gestures, section switches and wrong-target edits. Check keyboard-only operation, VoiceOver names, slider precision and the visibility of layer order. The primary editing sequence at 1280×820 should require no scrolling back and forth.

Implement the tray preference separately from the grade format. For custom adjustments, define versioned layer values and neutral defaults for old projects, then verify save/reopen, undo/redo, Automation, CLI and Unify rendering. Compare preview and decoded export inside and outside the painted area. Exercise masks, layer strength and RGB ranges on SDR, Log, RAW and HDR sources. These are planning and acceptance criteria for a future implementation.
