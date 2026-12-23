# 148 · Better photographs in one pass

**NEXT.** Establish where the existing `CIRAWFilter` camera rendering and Lutty Scene treatment fall short. Keep Apple's decoder as the control. Choose changes by measured benefit on real photographs.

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

## DEFER · Multi-frame reconstruction

**Burst development.** Group related frames, choose a reference, align and reject local motion. Offer same-exposure noise averaging and bracketed highlight merging as separate operations. Show ghosting risks and allow reference-only fallback. Preserve every source and create a derived version with source IDs, alignment and settings. Check missing frames and motion before revisiting this alongside focus stacking and panorama stitching.
