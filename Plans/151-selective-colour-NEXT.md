# 151 · Pick a colour and change it

**NEXT.** In Picture, choose **Pick colour**, sample the image or drag across a patch, then change Hue, Saturation or Brightness. Show the chosen swatch and a temporary highlight of affected pixels. Keep range width, feather and a simple tone curve under More. No graph editor or separate grading page.

## First delivery

1. Sample a small neighbourhood of the image entering the adjustment, excluding text and guides. Reject empty samples and explain when a neutral has no stable hue. Freeze the sample so changing hue cannot move the selection. Let a new click refine or replace it.
2. Weight nearby colours smoothly across hue wraparound. Protect greys and texture. Combine the range with a [local mask](144-masks-and-portraits-NEXT.md) to exclude similar colours elsewhere. A sampled jacket colour stays stable across frames. Tracking the jacket is a separate choice.
3. Add a small master brightness curve with draggable points, reset and keyboard adjustment. Use a predictable smooth interpolation without ringing. Save ordered corrections, reference colour space, range and strength. Show before/after and preserve one-step undo for a drag.
4. Expose the resolved parameters in the CLI, recipes and Automation. Batch reuses the chosen colour, never a source screen coordinate. Show items with no meaningful match in the proof. Share the same transform across stills, video and [linked looks](153-linked-looks-NEXT.md).

## Prove it

Darken a blue sky while protecting blue clothing. Shift foliage without changing a neutral chart. Check a red across the hue boundary, saturated edges and a noisy moving subject for flicker. Compare saved frames with the full-quality viewer and CLI, including a masked adjustment and an identity curve. Measure clicks and time to the intended change against the existing brush workflow.
