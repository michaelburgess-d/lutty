# 148 · Better photographs in one pass

**NEXT.** Establish where the existing `CIRAWFilter` camera rendering and Lutty Scene treatment fall short. Keep Apple's decoder as the control. Choose changes by measured benefit on real photographs.

Apply the [v2.4 preservation checks](roadmaps/v2.4.0.md#preserve-inputs-for-v250) before merging. Preserve parallax between viewpoints for [spatial reconstruction](roadmaps/v2.5.0-spatial-scenes.md).

## Reference set first

Use authorised originals with recorded body, lens, ISO, exposure, lighting and camera settings. Include Sony ARW and matching camera JPEG, a measured chart in daylight and tungsten, saturated LEDs, skin, hair, foliage, fabric, deep shadows, clipped channels, fine detail at the corners and aligned and moving bursts. Keep private images local. Record permitted reuse, hashes, settings and crop locations. Use a small development subset and separate held-out shoots.

Compare against available Lightroom, Capture One and DxO exports at matched exposure, size, output profile and sharpening. Record versions and settings. Distinguish defaults from manually matched treatments. Mark unavailable comparisons unmeasured. Assess blind crops and print or display size alongside quantitative results.

## Independent experiments

1. **Noise and detail.** Compare the current decoder settings, an early linear denoiser and a true sensor-domain path only if raw samples are available. Place reduction before sharpening. Measure noise in flat areas, detail retention, false texture, edge halos and colour speckle.
2. **Highlights.** Estimate clipped channels from intact neighbours and channel ratios before the display curve. Compare with a bracketed lower exposure. Detect fully clipped regions and label unrecoverable detail. Reject coloured edges and invented structure.
3. **Camera and lens profiles.** Fit restrained camera transforms from chart measurements, validate on separate lighting and real subjects, then compare centre and corner distortion, vignetting and fringe correction. Avoid doubling embedded lens corrections. Keep physical calibration separate from Personal Auto preferences.
4. **Straighten and correct perspective.** Use existing geometry controls to propose a horizon or vertical correction from consistent lines. Preview the resulting crop. Keep deliberate angles, uncertain scenes and destructive crops unchanged unless accepted.

## User experience

Add qualified corrections to Enhance with a short summary, a before/after crop and individual bypasses. Reuse existing adjustments and keep every correction reversible from the picture. Do not make camera calibration or a new decoder prerequisites for a visible improvement. Compare actual delivery sizes as well as fine detail.

## Delivery

Report colour error, noise, edge detail, ghosting, time, peak memory and preference by scene. Select only treatments with a repeatable advantage. Offer before/after at 100%, opt-in controls and clear eligibility reasons. Apply through the same full-resolution development path in export, CLI, Automation and Batch. Cache by all inputs and profile versions. Verify undo, cancellation, relinking and proof-to-export agreement with [147](147-automatic-colour-NEXT.md).

## NEXT · One editable photograph from a burst

Start with α7C II ARWs from a card or folder. The same operations work on tethered files once they arrive. Remote control and a new decoder are independent of the first result.

### First comparison · 28 December 2026

Use `media cull brackets` and [`media cull proof`](../Docs/CLI.md#culling-a-shoot) on a separate import. The proof uses native RAW decoding, locks white balance to the middle exposure and checks brightness ratios after alignment. Each input is limited to 1536 pixels on its longest edge. Registration searches whole-pixel translations up to 32 proof pixels, or a sixth of the corresponding dimension if smaller, then refines translation to 1/16 pixel. The two halves share an SDR display curve unless Enhance is enabled for the single RAW. Reported clipping uses a nominal linear white threshold and can differ from sensor clipping.

For Clean, the same proof command locks white balance to the first capture, selects a sharp reference by edge strength and averages consistent linear samples. Moving edges and uncovered borders stay on the reference. Check that a reduction in local variation preserves fine texture on genuine eight-frame bursts. Measure performance at high ISO and compare the selected reference with a manual choice.

For a repeatable local trial, run `python3 Scripts/benchmarks/benchmark_raw_burst.py /card/DSC01001.ARW /private/output` with a member of a complete import and a new output directory. Pass `--cli` to choose a tested binary. Keep the outputs private. The trial times the plain and enhanced comparisons, TIFF and HEIC, uses ffmpeg to verify identical merged pixels when toggling Enhance, checks source and reference agreement, compares original hashes and verifies the workspace. Judge image quality separately on the intended displays.

Next, run a real stationary bracket and a handheld repeat with a moving subject. Verify that the expected offsets and ratios agree with measured values and inspect colour edges, shadow detail and remaining double images. Keep the proof experimental until real camera results justify the thresholds. Subpixel alignment, parallax, full-resolution tiling, persistent versions and HDR delivery remain open.

### Work in order

1. **Recover highlights and shadows.** Start with three tripod exposures at −2, 0 and +2 EV. Match frames by actual exposure time at fixed ISO and aperture, regardless of capture order. Use the normal frame as the starting reference. Take bright detail from shorter exposures and clean shadows from longer ones. Weight by signal quality and exclude clipped channels. Mark detail missing in every frame as unrecoverable.
2. **Reduce noise.** Align a same-exposure burst (try eight frames), reject outliers and average consistent samples before sharpening. Check shadow noise and fine texture against the sharpest single RAW. No highlight recovery claim for pixels clipped throughout.
3. **Handheld HDR.** Choose a sharp, well-exposed reference for the subject, preferring a short exposure when movement warrants it. Align camera movement first, then local changes at several scales. Check edges, occlusions, parallax and motion after exposure normalisation. Use the reference alone wherever alignment is uncertain. Show the affected regions and common crop, allow another reference or the original alone.
4. **Suggest improvements on import and in Cull.** Extend burst grouping with capture times, camera, lens, framing and exposure patterns. Count RAW and JPEG companions once. Offer manual selection when metadata is missing. Reject incompatible sets and explain incomplete brackets, movement or negligible benefit. See [Finish Shoot](149-finish-shoot-NEXT.md).
5. **Capture on the Sony.** Add the [shooting modes](sony-a7c2/README.md) and [hardware checks](sony-a7c2/camera-checks.md). Keep imported sets usable even when the camera cannot select a drive mode remotely.
6. **Night and Automatic.** Adapt exposure time and count to light, highlight risk, camera shake and subject motion. Combine short sharp frames with longer exposures only where they add clean detail. Limit total capture time, show progress and keep the best usable original on interruption. Compare against both an equal-exposure burst and one longer exposure.
7. **Best moment and moving photos.** Reuse the reference picker and motion estimates for [scrubbing, expression selection and long-exposure effects](149-finish-shoot-NEXT.md). Keep timing and audio separate from RAW reconstruction.

### Shared development and proof

- In LuttyCore, measure the existing camera RAW path against an exposure ramp. Lock white balance, lens treatment and colour transforms across frames. Verify linear exposure ratios and retained headroom before merging. If the decoder clips or equalises frames, resolve that before accepting HDR results.
- Merge in floating-point scene-linear colour before the look, tone curve and sharpening. Tile full-size processing with overlap and bound memory on a 16 GB Mac. Check seams and compare any Metal implementation with a small reference render. Send the same master to [SDR and HDR proofs and exports](147-automatic-colour-NEXT.md).
- Save a derived version with ordered source IDs, reference, exposures, alignment, motion decisions, crop, settings and algorithm version. Preserve all originals. Reopen and relink deterministically, report missing inputs and never silently rebuild from fewer frames. Cover Undo, Automation, Batch and lutty-cli through the same operation.
- Use tiny generated exposure ramps, translated texture and a moving edge to catch lost highlights, noise regressions and double images. Compare held-out window portraits, night streets, interiors, foliage and landscapes with the best single RAW at matched brightness. Record benefit, failures, time and peak memory. Check faces, fingers and leaves at 100% and at delivery size. Verify cancellation and preview/export agreement.

References for the experiments include [Sony continuous bracketing](https://helpguide.sony.net/ilc/2360/v1/en/contents/0407_drivemode_cont_bracket.html) and [HDR+ with bracketing](https://research.google/blog/hdr-with-bracketing-on-pixel-phones/).
