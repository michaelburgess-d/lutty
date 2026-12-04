# Unify follow-up work

## Playback, storyboard and controls

- Connect the storyboard timeline to draft playback. The time readout and selected tile should follow the player, the play control should reflect playback state, Space should toggle playback on Unify, and reaching the end should return to a useful still.
- Surface frame extraction errors per item with a retry action. Moving a file after analysis can leave the preview waiting for a frame.
- Make Before / After easier to read on short shots. Allow time to see the original after the incoming transition and keep both labels legible on bright backgrounds. Check posters against the outgoing transition so a short segment's thumbnail represents its own shot.
- Distinguish source order from timeline position when cards are present. Make full transition and look names available when storyboard captions truncate.
- Offer soundtrack selection beside the Beat Sync toggle. Revisit whether explicitly chosen comparison and beat-sync overrides should survive switching styles. Today the documented style-selection action restores recipe defaults.
- Connect the browser search field to the standard search shortcut. Make retained selections from earlier folders easier to find or remove. Repeated paths currently contribute a single source, following batch manifest conventions.
- Improve native capture readiness so a populated Unify library waits for visible posters. Exercise drag and drop, the native save dialog, quit/cancel, Reveal in Finder and VoiceOver in an external macOS UI session in addition to the in-process native-window checks.

## Source changes, resource usage and output

- Invalidate analysis and preview caches when media, a soundtrack or an imported LUT changes on disk at the same path. Prune obsolete grade revisions and their audio envelopes. Verify a shorter replacement clip and a new soundtrack beat grid on returning to the tab.
- Keep long-clip planning off the main actor and reduce the cost of the loudest-window search. Measure with a two-hour clip and a 600 s cap. Reduce storyboard rendering work when only pacing changes.
- Isolate draft directories across running app instances. Review undo/redo on the Unify tab so changes to a hidden editor grade cannot leave its storyboard stale.
- Present a nominal integer fps in CLI output when AVFoundation reports a value such as 29.999998 for 30 fps, while preserving genuine fractional rates.
- Check exclusive movie publication on removable and network volumes with different rename semantics. Exercise RAW lens correction with a supporting camera fixture and listen across cuts inside an edited clip.
- Evaluate long-reel storage estimates if a hard duration or source-count policy is needed. The current planner warns above 30 minutes.

## Test concurrency

- Investigate the default-parallel Swift test stall under macOS AVFoundation. The integrated run exceeded both 60 s and 240 s. Samples captured concurrent sample-buffer reads in the Beat Sync and loudness tests. All three passed when isolated and run serially. Keep the explicitly serial command as the reproducible full-suite check. Commands, timings and unfiltered log locations are in [UNIFY-RESUME.md](UNIFY-RESUME.md).

## Final review follow-up

- Exercise clearing and retyping both card titles in a native window, including whitespace and a narrow inspector. Confirm the inline warning wraps and the last valid plan and draft remain usable. Test what happens if the underlying title changes while a field is blank.
- Drive forward, backward, onto-last and trailing-slot drops with a real drag gesture. Check the hover highlight, cancelled gestures and provisional tiles. The recheck confirmed the ordering code and the visible end slot; the native driver invoked the reorder model directly.
- Capture the default first poster with an opening title card and after a restyle. Check the Frame/Draft switch itself during playback and listen for the pause. The first-photo preview and pausing from a storyboard click passed in the native window.
- Simplify the nearly duplicate empty-selection hints and verify the final shipped window against the screenshots in the closeout record.
