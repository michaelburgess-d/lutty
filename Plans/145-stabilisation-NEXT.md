# 145 · Validate and improve stabilisation

**NEXT · M–L.** Large-shake registration (`StabilisationAnalyzer.registerPair` shifted homography and translation fallback) is fixed and tested. A confident but wrong transform can still make footage worse, so validate harder cases before changing defaults.

1. Extend the motion benchmark with known translation, rotation, combined motion, low texture, repeated patterns, foreground movement and cuts. Log the estimate, confidence, residual image error and valid overlap.
2. In `StabilisationAnalyzer.registerPair`, compare Vision's transform with identity and the existing fallback at several scales. Evaluate robust residuals across distributed background regions. Reject low overlap and inconsistent forward/backward motion. Downweight moving foreground. Mark uncertain segments and avoid inventing corrections or smoothing across cuts.
3. Use [real Sony clips](sony-a7c2/camera-checks.md) to compare image-only, recorded gyro and combined estimates. Solve time alignment, orientation, focal length and existing in-camera corrections before fusion. Preserve intentional pans. Fall back to image analysis for S&Q or missing metadata. Evaluate a row-dependent rolling-shutter correction only with reliable readout timing.
4. Optimise the camera path and crop over each shot with bounds on zoom, acceleration and exposed edges. Show predicted crop loss, method and weak ranges. Keep strength and method editable and replayable in CLI and Automation. Share the solution through [141](141-edited-sources-and-sync-NEXT.md).

Report residual motion, pan distortion, edge loss, crop variation, processing time and blind side-by-side preference for walking, long lens, upright, fast pan and close foreground. Reject a candidate that confidently reverses known motion. Keep unvalidated camera modes optional. Recheck preview, paused frame and decoded export at edges and cuts.
