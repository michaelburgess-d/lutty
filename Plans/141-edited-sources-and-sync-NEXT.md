# 141 · Play and export the same edited source

**NEXT · L.** A clip should keep its picture, timing and sound when it moves from Video into Reel or Composite. No intermediate export and no new editing surface. Keep the existing project kinds, controls and output presets. [150](150-multi-clip-editor-DEFER.md) is a later consumer.

## First: check the recording clocks for 30 minutes

**Do this before anything else in this plan.** The owner deferred it on 23 December 2026. It needs a person, a real camera and a real microphone. The rest of the plan doesn't depend on the result, but correcting drift in Composite does.

1. Open **Record** in Lutty 2.1.1 or later. Choose the usual camera and microphone, and turn on **Separate Voice File**. Include the screen if it is part of the usual setup.
2. Record for 30 minutes. Clap loudly in view of the camera in the first minute, about every ten minutes, and in the last minute. The built-in camera needs about 2 GB.
3. Keep the whole take folder, with its `session.json`, and note where it is.

Then follow [the owner decision](../DECISIONS.md). Compare measured slope and offset to saved `clockRateRatio` and `clockDriftPPM` per stream. Confirm direction, units, timestamp domain, stability and whether gaps have already been filled. Record uncertainty and seek residuals. If the ratio is unreliable, repair measurement and repeat before enabling correction.

Once verified, map each stream to the session clock in Composite, leaving recorded files untouched. Treat dropouts and inserted silence as discontinuities, never as sustained rate changes. Apply the mapping once to video, audio resampling, cues, captions and pointer telemetry. Warn on insufficient evidence. Test fast and slow clocks, no drift, pause, missing buffers and nonzero starts. Proposed target is residual cue error within one output frame throughout the real take, without steps, doubled corrections or audible joins.

## Where the paths diverge

Trace one edited clip through `TimelineTimeMap`, `ProductionExport`, `RetimedPlaybackCarrier`, `UnifyMedia`, `CompositePlanner`, `CompositeEditedSoundPlayer` and `CompositionPCMMixer`. Record the resolved frame and sample times at each boundary. Current risks include Reel's retime refusal, repeated frames during optical-flow preview, transition-only edited sound in Composite, omitted normalisation and inaccurate gain above unity. Reproduce before changing each path.

## Delivery order

1. **Resolve one source.** Build an immutable description from source and version identity, edit revision, track selection, time map, transition handles, shot grades, masks, motion, audio edits and analysis revisions. Keep source time, edited time and placement time distinct. Resolve rational timestamps once, including both sides of a dissolve, frozen frames, gaps, J/L cuts and repeated source ranges. Consumers add layout, placement and bus levels. Keep the resolver below the app and CLI and independent of any one project kind.
2. **Fix sound first.** Route every edited Composite voice through the same processing decisions even without transitions. Account for [shot volumes](140-volume-for-each-shot-NEXT.md), EQ, noise reduction, mute, fades and limiter once. Resolve source normalisation on the edited source and programme loudness on the final bus if requested. Cache by all boundaries and processing inputs, including transitions. Display pending analysis. Report unsupported processing instead of silently bypassing it.
   **Written:** Composite's preview and export play the same edited sound, with a banner while it is prepared. Two differences remain: the final limiter can't run live, and a level over 100% goes through a limiter of its own in the preview.
3. **Reuse timing in Reel and playback.** Resolve motion interpolation and time pitch with the production path. Permit retimed segments once preview, duration, sound and export all agree. Show a labelled lower-quality preview when real-time interpolation misses budget, with accurate pause, step and full-quality playback. If an effect cannot be computed, surface the cause before committing. Preserve the existing nearest-frame decision at transitions.
4. **Make discrepancies inspectable.** Expose the source revision, selected streams, resolved frame times, processing and fallback reasons in CLI dry runs and preview diagnostics. Reuse the source edit for Undo, Automation and scripts. Keep diagnostic state out of saved edits.

## Acceptance

Use a tiny numbered variable-rate clip with tone bursts. Independently predict frame IDs and sample positions at cuts, a speed ramp, freeze, silence and dissolve. Compare pause, seek, playback, Save Frame, Reel, Composite and CLI output at the same edited times. Check pre-encode PCM and decoded audio separately. Repeat after trim, undo and reopen. Track any real-time approximation explicitly. Long hardware runs belong in the verification log, outside Swift tests.
