# 144 · Reliable tracking and selective portrait adjustments

**NEXT · L.** First prevent an export from silently losing an adjustment. Then make tracking repairable and add precise portrait regions. Keep the existing Smart Mask, object keyframe and brush workflows.

**Parts 1 and 2, first version built on 25 December 2026.** Exports, the timeline's mask bar and `mask status` say when in a clip a tracked mask finds nothing, and Next Mask Problem goes to each one so it can be corrected. Not built: markers for uncertain tracking, and finding a subject again by itself.

## 1. Detect missing coverage

Measure actual foreground area per tracked frame before compression in `SmartMaskTracker`. Retain a small range summary with the track in `MaskTrackStore`. Separate processed time, usable foreground, expected absence and unknown coverage. A frame count cannot establish that a subject was found. Handle inversion, disabled layers, user exclusions and a person leaving the frame. Recompute old cache entries when evidence is unavailable.

Use this evidence in `ProductionExport` after automatic tracking, existing-track reuse and partial reanalysis. Check only intervals used by the edit, including both sides of transitions. Report layer, affected source and edited ranges and the applied fallback in the viewer, Batch, CLI and [output checks](99-robustness-performance-and-code-quality-pass-NEXT.md). Offer inspect, repair or explicit acceptance. A future privacy redaction must fail closed on uncertain coverage.

## 2. Repair a track

Combine flow round-trip agreement, area/position changes, appearance consistency, cuts and occlusion into review markers. Show the matte and timeline ranges with next/previous problem navigation. Permit positive and negative points, brush fixes and a new reference frame. Re-identify cautiously after occlusion. Stop on ambiguous identity or a cut. Recompute between neighbouring trusted anchors, leaving manual corrections intact. Save prompts, anchor times and model identity as edits. Cache derived frames separately. Undo, Automation and CLI must reproduce the same anchor changes and report stale analyses.

## 3. Portrait regions

Evaluate local face parsing against camera skin mattes and existing person masks. Start with selectable facial skin, then eyes, irises, lips, teeth, hair, clothing and background. Distinguish multiple people within the shot without creating a permanent identity database. Preserve texture and allow brush refinement. If no face region is reliable, explain why and offer a labelled whole-person alternative. Never apply Brighten Face to a whole body silently. Share reliable regions with Shot Match, scopes, culling and Enhance.

## Evidence to ship

Use a generated empty track with nonzero frames, then a subject entering, occluding and leaving. Confirm the missing-layer warning fires before and after cache reuse. Compare corrections against hand-labelled boundaries, identity swaps, temporal jitter, false alarms and leakage beyond the face on varied lighting, skin tones, glasses and hair. Check that rendering outside a repaired span stays unchanged and that the same mask reaches export after undo and replay.

## 4. Combine a few simple selections

In the existing mask row start with Subject, Sky, Skin, Eyes, Hair, Landscape, Brush or Gradient. Prefer reliable available camera mattes. Offer local estimates only where qualified. Label unsupported regions and retain manual brushes. A dragged linear or radial gradient has on-image handles for width, direction and feather.

Offer **Add**, **Subtract** and **Intersect** on a selected mask. Include [sampled colour](151-selective-colour-NEXT.md), brightness range and depth as refinements. Represent the ordered steps with stable IDs, source-space coordinates and explicit inversion. Show one editable list with a matte preview and one reset. The first step defines the mask. For soft weights use maximum for union, multiplication for intersection and multiplication by the complement for subtraction. Test feathered boundaries and repeated steps.

Try “sky minus branches, brightest parts only”. Keep a brush correction while changing the colour range. Reproject after crop, rotation and stabilisation. Validate final combined coverage as well as each tracked input. Preserve operations in Undo, CLI and Automation. Never reuse a particular person's tracked pixels on a different source.
