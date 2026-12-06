# Custom adjustment brushes, RGB controls and the media tray

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [34](34-brush-layers-adjustments-UI-NEXT.md), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) as UX-047, 055, 020. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

> **Status (`ws2/b-brushes-stabilise`):** Milestone 1 (custom adjustment brushes, Move Adjustments to Brush, Save as Custom Style, 12-value tonal RGB, pinned editing target & grouped Styles inspector, Slice D media-tray affordances, `PortableEditRecipe` v6, `AutomationWorkflow` v12, CLI `style layers add-adjustment|move-adjustments` + `style custom …`, and unit/media/CLI tests) is implemented, `xhigh`-reviewed (all 21 code/test findings resolved), and verified headlessly. Remaining live GUI checks (1280×820 & 820×570 layouts, VoiceOver/keyboard, and tray toggle during playback) are recorded in [`OPEN_ISSUES.md`](../OPEN_ISSUES.md).
>
> **See also:** [Plan 34 — Brush, Layers, Masks & Adjustments UI Overhaul](34-brush-layers-adjustments-UI-NEXT.md) documents the post-Milestone-1 UI/UX consolidation across Brush, Layers, Masks, and Adjustments and adds configurable Default Brush settings (`5%` size, `20%` feather, `75%` hardness).

**Design proposal.** An editor should be able to adjust exposure, paint that adjustment onto a face and tune its strength while keeping the picture and the editing target visible. Someone writing a Generation prompt should have room for the prompt and output modes, with a way to pick media exactly where a reference or cleanup source is needed.

## What the current layout costs

At 1280×820, a captured Styles inspector showed five full rows of library tiles before the first adjustment slider appeared below the window. The inspector is 340–378 points wide at all supported window widths. After padding, its controls have 304–342 points. Enlarging the window gives the extra width to the canvas.

On Generation with a clip, one reference and a connected service notice, the clip tray used 244 points of height and the pinned actions used 136. The scrolling page had 408 points. The driver measured just 8.5 visible points of the 59-point SVG row. These observations come from December 4 captures. All proposed sizes below are estimates until prototyped. In particular, the minimum-window layout was calculated from the source.

## A media toggle on every tab

Put **Show Media / Hide Media** at the bottom left in both states. Collapse the selector, lanes and full transport into a bar of about 30 points. In the captured Generation layout, hiding only the 112-point selector would give the page 520 points. Collapsing the full tray would give it about 622. The bar should retain the selected file’s name, play/pause and timecode while a clip is active. The editor can pause playback while the prompt has keyboard focus.

| Context | Proposed default | Picking media |
| --- | --- | --- |
| Media, Styles, Picture, Audio, Text and Export | Expanded. Share one preference across these six tabs. | Preserve the same selection, playhead and selector scroll position while switching tabs or toggling the tray. |
| Batch and Unify | Expanded. Remember a separate preference for each. | Show the selected count in the collapsed bar. An empty batch or storyboard offers **Show Media**. Expanding returns to the existing membership controls. |
| Generation, Automation, Workflows, Settings and Help | Collapsed. Share one preference for these page tabs. | **Choose Media…** in Generation opens the tray in place. References and Clean Up show the chosen source and frame time beside the action. Keep the tray open until the person closes it. |

Test the shared page preference against remembering Generation separately. Keep the open layout on the six editing tabs as the initial default. In the measured landscape example, picture size was limited by the width of the left column, so hiding the tray would add vertical space without enlarging the picture. With an empty library the toggle must still expose a way to add media.

## Styles without repeated scrolling

Pin the target at the top of the inspector, for example **Whole Image** or **Face · Brush Layer**. Directly underneath, show the compact layer order. Follow with **Light**, **Color**, **RGB**, **Detail**, **Style Library**, then **Source & Recipes**. Start with Light open, keep Exposure full width, and put Contrast, Highlights and Shadows within immediate reach. Keep brush size and hardness beside the active layer while painting. Give the library a direct entry point that opens it at its previous search and scroll position.

| Layout | What fits in the present inspector | Decision for the prototype |
| --- | --- | --- |
| Library above adjustments, full-width stacked rows | The library alone pushed every slider below the fold in the capture. Full-width tracks offer good fine control. | Keep a full-width track for Exposure. Move the library below the adjustments. |
| Two columns of tone sliders | With a 12-point gutter, each track has at most 146–165 points before allowing for the knob. Expanding the window does not increase that maximum. | Try paired short controls for linear brush settings. Use a single column for precision tone adjustments. |
| Compact single column with disclosures | An inline label and value leave roughly 164–202 points of track. Groups can collapse independently. | Use this layout first. Preserve arrow-key increments, indicate adjustments in closed groups and keep the editing target visible during scrolling. |

Try the primary task both with the library collapsed and with it previously opened. Measure whether a quick library button is enough before adding a permanent row of recent styles above the sliders.

## From slider settings to painted adjustments

An adjustment brush needs a layer that carries editable values and a mask. Lutty’s current renderer skips style layers without a style key. Add an adjustment layer kind alongside existing LUT and preset layers.

| Action | Immediate result | What is saved |
| --- | --- | --- |
| **New Adjustment Brush** | Select a new neutral layer, enter paint mode and show its local sliders and brush controls. | The layer’s values, strength and strokes belong to the current image. |
| **Move Adjustments to Brush…** | Show the settings eligible to move. In one edit, transfer them from Whole Image to the first adjustment stage below the creative stack. Start with an empty mask so painting reveals the effect. Offer **Fill** for someone who prefers to brush it out. | Undo restores the former global values and stack. A fully filled mask must reproduce the pre-move appearance for every setting the sheet offers. |
| **Save as Custom Style…** | Name a reusable snapshot in the Style Library. Applying it can affect a whole frame or start a fresh brush. | Save adjustment values and ranges. Keep strokes on the original image. Existing applications retain their values when a library entry changes. |

Keep **Edit Recipes** for transferring several edit groups, including crop and audio. A custom style is one reusable visual adjustment that can be painted or stacked. Reuse the existing serialization of adjustments where possible.

Whole-image controls run before creative layers. On Log and Lutty Scene RAW, Exposure, Warmth, Tint, Contrast, Highlights and Shadows can act before the rendering curve. Keep those settings global in the first Move implementation and list them in the sheet. A new local brush can still offer post-render controls with their processing order identified. Test transfers across legacy creative looks, masks, partial strength and mixed global settings. Where a fully filled layer cannot reproduce the original pixels, keep that combination global.

## Red shadows, red highlights and other RGB edits

Offer **RGB** beside the usual tone and colour controls for either the whole image or a brush layer. Use one labelled icon group for **All / Shadows / Midtones / Highlights** and three full-length rows for **Red**, **Green** and **Blue**. To warm the dark parts of a face, select its brush layer, choose **Shadows**, then raise **Red**. Choosing **Highlights** exposes a separate red value. A neutral dark patch also picks up red; targeting only already-red objects would require a hue selection.

Store all twelve values. Give ranges with adjustments a visible mark and a spoken state such as “Shadows, selected, has adjustments.” Label the active slider “Red, Shadows.” Support arrow keys, range reset and reset of the whole group. Changing targets, closing a group or switching ranges must retain values.

Prototype RGB after tone rendering with soft, overlapping luminance weights for shadows, midtones and highlights that sum to one. Equal adjustments across the three ranges should match one All-range adjustment. Tune strength and highlight behavior on SDR and HDR charts before fixing defaults. Test for smooth gradients and neutral output at zero.

## Acceptance

| At 1280×820 | At 820×570 |
| --- | --- |
| With two layers, reach the editing target and the main Light controls without scrolling. Set exposure, lower red highlights, move the settings to a brush, paint and return to Whole Image with at most one scroll and zero wrong-target edits. | Keep the target, active painted layer, brush size and hardness visible while painting. Retain about 160 points of inline slider travel and precise keyboard steps. |
| On Generation with a clip, reference and service notice, keep all three mode rows and Review Cost fully visible with the tray collapsed. | Keep the prompt, selected mode and Review Cost reachable. Show that the other options can scroll. |
| Toggle the tray during playback and after a verified nonzero scrub. Preserve selection, time, draft state and reference chips through a tab round trip. | Verify hit targets, keyboard traversal, VoiceOver expanded state and text truncation with a long layer or media name. |

Ship the tray preference and inspector arrangement independently of the grade format. Implement adjustment layers before brush transfer, tonal RGB and reusable custom styles. For committed edits verify undo/redo, save/reopen, older projects, Automation replay, CLI and Unify. Compare preview and decoded export inside and outside partial masks on SDR, Log, RAW and HDR sources.
