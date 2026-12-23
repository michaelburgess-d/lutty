# 150 · Multi-clip editing in a separate tab

**DEFER · XL.** [Owner decision](../DECISIONS.md). Keep Video focused on opening one clip, trimming, adjusting and sharing it. A general non-linear editor gets its own tab. **Sequence** is a working name. No part of this plan is a prerequisite for the priority roadmap.

## Boundary with existing workflows

| Surface | Job |
|---|---|
| Video | Quick editing of one source, including its current shot timeline, sound, titles and retiming. |
| Reel | Assemble an ordered storyboard manually or from an automatic proposal. |
| Composite | Arrange a recording, screen, camera and layouts on a shared clock. |
| Sequence | Deliberately build a multi-source edit with independent picture and audio placement. |

Only an explicit **New Sequence** or **Open in Sequence** enters the tab. Opening one video, dropping several files into Media, switching clips and Quick Export must never create a sequence, show a mode prompt or add track controls to Video. Keep single-clip shortcuts and timeline behaviour unchanged. Load the advanced timeline only on demand.

## Proposed experience

1. Select several clips or send the current edited clip to a new sequence. Preserve source edits, timing and sound without rendering intermediates. Place ranges in selection order and open a dedicated timeline with a source viewer, programme viewer and media bin. Returning to Video restores its selection, playhead and export settings.
2. Mark source In/Out, insert or overwrite, append, reorder, lift, ripple delete, roll, slip and slide. Show two-sided trim previews, snapped time and affected tracks. Support keyboard editing, accessible alternatives to dragging, range selection and markers.
3. Add stacked video, stills, B-roll, titles and separate audio tracks. Support linked selection, explicit unlink, sync offsets, J/L cuts, independent fades, track locking, mute and solo, compositing order and per-instance transforms. Make ripple scope, collisions and locked-track conflicts visible before committing.
4. Import an approved Reel as an independent editable sequence, retaining durations, handles, transitions and music. Report unsupported effects before conversion. Treat a Composite as a referenced arrangement initially. Keep angle recording and switching in [122](122-true-multicam-DEFER.md). Consider interchange and nested sequences only after the base editor is reliable.

## Model and delivery stages

- **Design study.** Decide project container, tab visibility, canvas and frame-rate defaults, source-version pinning and explicit refresh. Prototype a timeline with repeated use of one source and independent instance edits. No implicit edits back into the original. Avoid requiring other project types to load the sequence engine.
- **Assembly.** Store stable sequence, track, instance and source-version IDs. Separate source ranges from rational timeline placements. Reuse [141](141-edited-sources-and-sync-NEXT.md) and existing render, proxy and export paths. Add append, split, insert, reorder and ripple with deterministic conflict rules. Deliver save, reopen, undo, CLI, Automation and export together.
- **Precision editing.** Add trim modes, track targeting, linked audio and transitions. Validate handles, sync and locked tracks before an atomic edit. Preserve source-time grades, masks, captions and markers when trimming or retiming.
- **Layered delivery.** Add compositing, mix controls, sequence versions, Reel hand-off and background rendering. Export the sequence or a marked range through the existing output checks.

## Acceptance before adoption

Compare open → trim → share with the pre-Sequence build. Require zero extra actions, no sequence allocation, no new required setting and no measured regression beyond baseline noise. Check Video shortcuts and Quick Export after returning from Sequence. Confirm independent histories and unchanged source edits after moving or deleting an instance.

Assemble mixed frame rates, vertical and landscape clips, repeated ranges, a freeze, a dissolve, overlapping narration and a locked track. Verify exact boundary frames and sound after ripple, undo, relink, reopen and CLI replay. Reject a partial edit on conflict. Measure scrubbing and memory on a long proxy timeline separately. Revisit this plan only after the single-source contracts and project recovery work are proven.
