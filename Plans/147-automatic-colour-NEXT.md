# 147 · Reliable colour without setup

**NEXT.** Let the user choose the destination and see its expected appearance. Keep the current rendering as the baseline. Advanced mastering (Plan 182, deferred) is separate work.

## Work in order

1. Trace a camera JPEG, RAW, S-Log3, ordinary SDR movie, HLG and PQ through decoding, grade, preview and each supported output. Log the resolved input, transfer, primaries, range, reference white, look assumptions and actual file tags in an optional inspection report. Honour explicit input overrides. Flag ambiguous log and double conversions instead of guessing silently.
2. Select a tested transform from source and destination. Default to the familiar safe SDR result for SDR delivery. Preserve requested supported HDR output. Explain a conversion or unsupported choice beside the proof. Keep monitor headroom and display preferences separate from encoded pixels. Preserve [Find Frames](frame-finder/implementation.md) brightness choices and render credits only once.
3. Use the resolved transform in quick edits, Batch, Reel, Composite, book proofs and CLI. Show the chosen result with an optional original comparison and [clipping guidance](60-exposure-guidance-NEXT.md). Record overrides as edits. A change to one delivery must leave the others intact.
4. Check the current gamut projection and highlight mapping against independent patches and real references. Prioritise visible casts, lost highlights and incorrect levels or tags. Record known losses. Do not claim a wider output container restores colours already discarded.

## Acceptance

Compare decoded exports with their intended proof at matched size and viewing conditions. Check neutral ramps, saturated colours, skin, mixed SDR titles over HDR and source-matched film frames. Use lossless pixel comparisons where possible and documented codec-specific tolerances elsewhere. Confirm no extra setup for one photo or clip, identical app and CLI treatment, and no unexpected change across save and reopen. Record evidence in [160](160-workflow-benchmarks-NEXT.md).

## NEXT · HDR photographs

Use the [Plan 148](148-raw-development-NEXT.md) floating-point master for both an ordinary SDR photograph and an optional HDR still. Preserve bright detail through editing. Apply the destination tone mapping once. Show the SDR fallback on a display without HDR headroom and allow comparison on an HDR display.

Evaluate HEIF with an HDR gain map for compatible viewers. Verify the decoded SDR base and HDR rendition independently, including colour tags, reference white, highlight detail and skin tones. Compare app and CLI exports with each proof on SDR and HDR displays. Explain unsupported output and offer SDR explicitly. Keep this within the existing colour pipeline.
