# 182 · Advanced wide-gamut mastering

**DEFER · XL.** [Automatic colour](147-automatic-colour-NEXT.md) owns reference checks and fixes within the current pipeline. Revisit a second pipeline when those checks demonstrate visible losses that cannot be addressed there. Prototype a second working path before changing defaults. Keep the fast SDR workflow and the intended appearance of display-referred looks.

## Establish the loss

Trace `HDRColor.swift` from source primaries through `GamutProjection`, the SDR shoulder and HLG expansion. Highlight expansion cannot restore chroma projected onto Rec.709. Separate this effect from transfer decoding, peak limits, actual panel headroom and codec error. Compare against independently computed linear-light patches, photographed charts and real highlights.

## Stages

1. **Describe each boundary.** Record primaries, white point, transfer, range, reference white, precision and scene or display interpretation on decoded sources, intermediate buffers, looks, monitor and output. Distinguish genuine RAW/log scene data from display-referred PQ, HLG and finished SDR. Document handling of missing or conflicting tags and explicit overrides.
2. **Prototype offline.** Compare extended linear Rec.2020 and another suitable wide working space on the same corpus. Evaluate half-float precision, negative values, compositing, memory bandwidth and GPU cost. Specify where scene rendering, chromatic adaptation and display transforms occur. Carry wide colour until a defined boundary. Keep mixed SDR graphics and titles at a predictable white level.
3. **Audit tools in order.** Qualify exposure, white balance, tone, saturation, skin protection, masks, blur, blend, Shot Match and transitions. Give technical and creative LUTs declared input/output spaces, domains and shapers. Flag unknown assumptions and any irreversible Rec.709 operation. Offer a bypass comparison. Never silently apply a display LUT to scene-linear data.
4. **Proof destinations.** Use one edit to compare SDR Rec.709 video, sRGB and Display P3 stills, and HLG video on supported encoders. Apply output-specific gamut compression and tone mapping, tag the actual encoding and report clipping through [181](181-professional-scopes-DEFER.md). Simulate limited headroom explicitly. Keep output transforms separate from monitor adjustments.
5. **Integrate only after evidence.** Carry the chosen pipeline and output contract through versions, recipes, CLI, Automation, stills, Video, Reel and Composite. Recompute colour-dependent analyses when the working transform changes. Expose a project choice with explicit per-output overrides. Defer any default change until side-by-side review.

## Acceptance

Run neutral, saturated P3 and BT.2020, near-black, 203/1000-nit and over-peak patches through an identity grade. Measure linear error, hue and chroma retention, SDR colour difference and HDR luminance error before and after encoding. Set tolerances by precision and codec from the baseline before tuning. Verify distinct in-gamut samples stay distinct, SDR appearance remains within agreed tolerances and one output never changes another. Inspect actual tags with an independent decoder. Record display calibration, monitor mode and headroom for visual comparisons. A reference implementation, comparison report and recommendation precede production migration.
