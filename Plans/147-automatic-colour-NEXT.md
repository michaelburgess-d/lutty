# 147 · Reliable colour without setup

**NEXT.** Let the user choose the destination and see its expected appearance. Keep the current rendering as the baseline. [Advanced mastering](182-advanced-mastering-DEFER.md) has a separate research plan.

## Work in order

1. Trace a camera JPEG, RAW, S-Log3, ordinary SDR movie, HLG and PQ through decoding, grade, preview and each supported output. Log the resolved input, transfer, primaries, range, reference white, look assumptions and actual file tags in an optional inspection report. Honour explicit input overrides. Flag ambiguous log and double conversions instead of guessing silently.
2. Select a tested transform from source and destination. Default to the familiar safe SDR result for SDR delivery. Preserve requested supported HDR output. Explain a conversion or unsupported choice beside the proof. Keep monitor headroom and display preferences separate from encoded pixels. Preserve [Find Frames](frame-finder/implementation.md) brightness choices and render credits only once.
3. Use the resolved transform in quick edits, Batch, Reel, Composite, book proofs and CLI. Show the chosen result with an optional original comparison and [clipping guidance](60-exposure-guidance-NEXT.md). Record overrides as edits. A change to one delivery must leave the others intact.
4. Check the current gamut projection and highlight mapping against independent patches and real references. Prioritise visible casts, lost highlights and incorrect levels or tags. Record known losses. Do not claim a wider output container restores colours already discarded.

## Acceptance

Compare decoded exports with their intended proof at matched size and viewing conditions. Check neutral ramps, saturated colours, skin, mixed SDR titles over HDR and source-matched film frames. Use lossless pixel comparisons where possible and documented codec-specific tolerances elsewhere. Confirm no extra setup for one photo or clip, identical app and CLI treatment, and no unexpected change across save and reopen. Record evidence in [160](160-workflow-benchmarks-NEXT.md).
