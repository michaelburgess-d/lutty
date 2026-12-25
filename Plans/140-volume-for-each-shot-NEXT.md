# Volume for Each Shot

Give every shot on the timeline its own volume in dB, set by dragging a line on the audio lane or with a slider, and heard identically in preview and export. The owner accepted this plan and its recommended choices for work after the UX overhaul release ([DECISIONS §5](../DECISIONS.md)).

**Stages 1–3 are built** (25 December 2026, `stream/recording`). Left: listening, hover, cursor and VoiceOver checks by a person, and the checks this plan lists that need real footage.

Line numbers are from `experiment/ux-overhaul` at `7f12954` and will drift, so trust the names. The plan comes from reading the code; nothing was built or run. **[inferred]** marks a conclusion to confirm before relying on it.

## Why

A shot has only a speed-audio mode (`Sources/LuttyApp/AudioContextControls.swift`, `shotAudioControls`). If one shot is quiet, the person must change the whole video. This is step 2 of finding C20 in [audit C](ux-overhaul/audits/C-preview-video.md). Step 1, the "Clearer Speech" button, is separate work.

## Experience

**The line.** The audio lane shows a horizontal volume line for each shot, over the source waveform.

- It appears for the selected shot, for any shot not at 0 dB, and for the shot under the pointer.
- Dragging it up or down changes that shot's volume. The sound follows while playing, and a readout by the pointer shows `Shot 2 · +4.0 dB`.
- A faint line marks 0 dB during a drag. The drag catches gently at 0 dB.
- The grab area is 24 pt high. Inside it, a mostly vertical drag changes volume; a click or horizontal drag still scrubs.
- ⌥ or ⇧ makes the drag ten times finer. Double-click returns the shot to 0 dB. Escape cancels the drag.
- The compact lane doesn't show the line, as it hides the gain curve today. The slider does the same job there.
- The waveform keeps its shape. It is labelled "Source" and shows the original recording.

**The slider.** `Shot Volume` goes in the Timeline Audio card (Audio tab) and the shot's section in Video › Edit. It is one `LuttySlider` component used in both places, with a typed value, `↺` when changed, and two buttons: `Apply to All Shots` and `Reset All Shot Volumes`. Tooltip: "Changes this shot only. Gain changes the whole video."

**Keyboard.** Tab reaches the line of the selected shot, which shows the standard focus ring. ↑/↓ change it by 0.5 dB, ⇧ by 5 dB and ⌥ by 0.1 dB. Return or a digit types a value. There is no new global shortcut. The command palette gains `Set Shot Volume…`, `Apply Shot Volume to All Shots` and `Reset All Shot Volumes`.

**VoiceOver.** Each shot has an adjustable element: "Shot 2 volume", "plus 4 decibels", with a Reset action. A shot without sound is announced as "Silent".

**What happens to the volume when shots change**

| Action | Result |
|---|---|
| Split, insert freeze frame | Both sides keep the shot's volume, so the sound doesn't change. |
| Trim, roll, change speed, Reset Speed | Volume stays. |
| Remove Cut, same volume | Joins as today. |
| Remove Cut, different volumes | The joined shot keeps the left shot's volume and the notice says so: "Removed the cut. The shot uses Shot 1's volume, +4.0 dB — ⌘Z restores it." |
| Delete a shot, Reset Timeline | The volume goes with it. Undo restores it. |
| Copy and Paste Edits, recipes | Not included. Recipes carry no timeline data today (`Sources/LuttyCore/PortableEditRecipe.swift`), and shots don't correspond between clips. |

**Several shots.** The timeline selects one shot at a time (`selectedTimelineSegment`), so `Apply to All Shots` covers the common case as one undo step. Multi-selection is out of scope.

**Shots without sound.** Freeze frames and gaps have no line. A Silent shot keeps its stored volume, but its slider is disabled with the reason "This shot is Silent. Choose Keep Pitch or Varispeed to change its volume."

## Range, unit and mute

- **dB, −24 to +12, default 0.** This matches `AudioEdits.gainRange` (`Sources/LuttyAudio/AudioEdits.swift:65`), so Gain and Shot Volume read the same way. The step is 0.5 dB, or 0.1 dB when fine.
- **+12 dB is enough to rescue a quiet shot.** Beyond that, noise dominates, and Gain can still add another 12.
- **No second mute.** Silent (`audioMode == .mute`) already mutes a shot. The bottom of the line is −24 dB, not off, so there is one way to silence a shot.

## Saved format

Add one optional field to each section in `TimelineEdits` (`Section`, `Sources/LuttyCore/TimelineEdits.swift:222`):

```json
{ "id": "…", "start": 4.0, "disposition": "keep", "gainDB": 4.0 }
```

- Leave it out at 0 dB. An absent, malformed or non-finite value reads as 0, following the section's existing `try?` rule. Clamp out-of-range values.
- A clip with no shot volumes has no field. Every new path must return early for it and give **bit-identical** audio.
- It lives on the section, not in a separate list like `ShotGrades`, so splits, trims and undo carry it with the shot.

No migration, version gate or schema change. The owner decided on 2026-12-22 that Lutty has no users yet, so older versions and existing projects don't matter.

## Design

### Where the volume sits

```text
decoded source → speed change → SHOT VOLUME + cut fades and crossfades
  → Denoise → Isolate Voice → high-pass → EQ → channel mutes
  → Gain × Normalise → noise expander → true-peak limiter
```

- **Before Normalise**, so loudness is measured on the balanced result. Raising one shot can make the others slightly quieter, because the whole video still meets its target.
- **Before cleanup and EQ**, because the crossfades happen there. By the time audio reaches the chain, two shots are already mixed and can't be scaled separately.
- **Clipping:** the chain is floating point, so only the final limiter needs to catch peaks (−1 dBTP, lower for low-rate AAC).

The expander acts on level, so a raised shot also raises its background noise. That is expected.

### `ShotLevels`

Add one pure type in `Sources/LuttyCore/ShotLevels.swift`, built from the snapped segments and the current gains. It gives the linear gain at any edited frame, the gain just before and after a join, and `apply(to:frames:start:rate:)`. `isActive` is false when every audible shot is at 0 dB.

**Clicks at cuts**

| Join | Handling |
|---|---|
| Dip fade (gap, retimed join) | The fade already reaches zero there, so the gain can step. |
| Crossfade or J/L cut | Each side uses its own shot's gain. The composition track follows the envelope; the `incoming` and `outgoing` handles in `applyCrossfades` (`Sources/LuttyCore/AudioEditing.swift`) are multiplied by the gain of the shot they came from. |
| Straight split (contiguous source, same speed and mode) | There is no fade today. Ramp the gain over 20 ms centred on the cut, shortened to fit very short shots. |

Don't break a `RetimedAudioPlan` run at a volume change. `spans(from:)` merges exact splits on purpose so that pitch processing doesn't restart (`Sources/LuttyCore/RetimedAudioPlan.swift:184`).

### One implementation for preview and export

Volume is applied in the source PCM, at the three places that already apply cut fades:

| Path | Where | Reaches |
|---|---|---|
| Normal speed | `AudioEditing.applyBoundaries`, with levels carried by `BoundaryPlan` | preview, its fallback, export, loudness, Match Audio |
| Retimed | next to `RetimedPCMCursor.applyFades`, with levels carried by `RetimedAudioPlan` | the same, plus cut clips in Composite |
| Reel | `UnifyPCMStream.faded`, with levels carried by `UnifyClip` | Reel mix and its loudness pass |

Traps found in the code:

1. **Volume must not count as retiming.** Leave it out of `Section.isRetimed` and `hasRetimeEdits`. The retimed path has no dissolve audio or J/L cuts, so they would vanish.
2. **A volume-only clip has no composition.** `asset(from:)` returns the original file when `changesPlayback` is false, and `boundaryPlan(for:)` returns `.empty`. Build levels from segments, not from the track, and make `BoundaryPlan.isEmpty` consider them.
3. **Export may copy the audio untouched.** `AudioTrackPlan.resolve` (`Sources/LuttyCore/AudioExportPipe.swift:42`) decides `passthrough` and `processes` from `timelineChangesPlayback`. Pass active levels too.
4. **The `prototype` preset takes another route** when `!changesPlayback` (`Sources/LuttyCLI/ExportRunner.swift:56`). Active levels must send it to `ProductionExport`.
5. **Composite drops the time map** when `!changesPlayback` (`Sources/LuttyComposite/CompositePlanner.swift:42`). Keep it when levels are active.
6. **Preview and export limit differently.** Export always limits. With otherwise neutral audio, preview limits only when it has crossfades, and never on the retimed path (`AudioPlayerTap.prepare`). Turn on `limitsAlways` whenever levels are active, and let `update` change it live.
7. **Boundary plans are cached, first caller wins.** `ProductionExport.swift:1141` warms `AudioCalibrationCache.boundaries` with no transitions, so `VideoExport.swift:300` gets that plan back. See Stage 0.

Make `transitions` and `levels` required arguments of `boundaryPlan`, with no defaults, so the compiler finds every caller.

### Live preview

- `PlaybackSession.update` takes the new levels and hands them to the taps in place, as Gain does. Don't call `reloadTimeline`, which stops playback.
- Move from the old to the new value over about 10 ms so that a drag doesn't click.
- Add levels to the `LoudnessAnalysis` match. With Normalise on, keep the last normalising gain during a drag and measure again on release. The retimed branch of `update` currently returns false without a matching analysis, which would rebuild the player audio on every tick.
- `snappedSegmentsTimelineKey` (`Sources/LuttyApp/WorkspaceShotGrading.swift`) must ignore volume, or each tick reloads the shot timing. The cached segments then hold old gains, so always read gains from `grade.timeline`.
- Audio is rendered slightly ahead of the player, so a change is heard a little late. **[inferred]** that this is acceptable. Measure it in Stage 2.

### Code that rebuilds sections

Each of these copies fields by hand and would silently lose the volume:

- `TimelineEdits.swift`: `Section` init, `==`, `encode` and `setDisposition`; `insertCut`; `keepOnly` (`SpanPiece` and its no-change check); `applyAutomationChange`; `canonicalCacheProjection` (the Match Audio cache key).
- `Sources/LuttyTimeline/SingleClipTimelineOperations.swift:744`: `TimelineDocument`, a private copy of the saved format used by every trim, roll and Remove Cut, in the app and the CLI.

`hasEdits` must include volume, so that Reset, "edited" state and Automation see a volume-only clip. `EditSummaryGenerator.timelineParts` would then call it "Cuts"; make it say "Shot volume".

## CLI contract

```sh
"$cli" --workspace "$session" timeline volume 1 4        # shot index or ID, dB
"$cli" --workspace "$session" timeline volume 1 0        # reset one shot
"$cli" --workspace "$session" timeline volume all -3     # every shot with sound
"$cli" --workspace "$session" --json timeline list       # segments now include "gainDB"
```

- Contract entry: `timeline volume ID|INDEX|all DB`, two arguments, next to `timeline speed` in `Contract.swift`.
- Out-of-range values, freeze frames, gaps and Silent shots fail with a usage error and change nothing.
- `timeline remove-cut` reports the kept volume when the two shots differed.
- Each new `Workspace` method needs an entry in `Tests/Resources/cli-parity.json`, so the 318 total rises. Update the count in `AGENTS.md` too.

**Undo.** One drag is one step. Follow `setTimelineAudioSplitOffset` (`WorkspaceTimelineRetime.swift:501`): `edit(…, scope: .timeline, mergeKey: "shotVolume.<id>")`, then `refreshAudioMix()`. Labels: `Set Shot Volume`, `Reset Shot Volume`, `Set Volume of All Shots`. Add the CLI names in `WorkspaceHistory.swift`.

**Automation.** Add an optional `levelChanges` list to `TimelineEdits.AutomationChange`, keyed by the shot's exact source start and end, like `RetimeChange`. Record only values that differ after splits have inherited theirs. Workflows using it become **version 20** (`AutomationWorkflow.swift`, `currentVersion` is 19), with the usual "mislabelled" check. Other workflows keep their version.

## Verification

Use generated clips: 64×36, 1–2 s, a 1 kHz tone at 48 kHz, two or three shots, with a `.timeLimit` on each suite.

| Test | Proves |
|---|---|
| `ShotLevelsTests` (new, no media) | Steps, 20 ms ramps, very short shots, handle gains, same result for any buffer size. |
| `TimelineEditsTests` | Old JSON decodes and re-encodes unchanged; bad values read as 0; split, freeze, keep-only, speed and reset follow the table above. |
| `NLETimelineTests` | Trim, roll and Remove Cut keep volume **and transitions**. |
| `RetimedAudioExportTests`, `AudioDeliveryMediaTests` | Preview PCM equals lossless export PCM within the tolerance those suites already use, for: volume only, a straight split, a dissolve, a J cut and a 2× shot. |
| Same suites | All volumes at 0 dB give bit-identical samples to a clip without the field. |
| Same suites | A +12 dB shot stays under the ceiling in preview and export with neutral audio settings. |
| `AudioDeliveryMediaTests` | With Normalise on, the export meets its target and keeps the set difference between shots. |
| Click check | The largest sample-to-sample step at a straight split with a 12 dB change is no more than that of the louder tone alone, plus a small tolerance. |
| `LuttyUnifyTests`, `LuttyCompositeTests` | A volume-only source clip sounds the same there as in its own export. |
| `SpeedChangesTests` | Automation records, replays and versions the change. |
| `Scripts/cli_tests/test_timeline_audio.py` | The commands above, undo, errors, and measured level in an exported file. |

```sh
Scripts/dev test --filter 'ShotLevelsTests|TimelineEditsTests|NLETimelineTests'
Scripts/dev test cli && Scripts/dev test parity
# Coordinator only
Scripts/dev test media
Scripts/dev test cli --tier full
```

Check the line, focus ring and slider with `Scripts/ui-capture/lutty_ui.py`, at the smallest window width and with increased contrast. Dragging, VoiceOver and listening need a person.

## Stages

Each stage can ship alone.

### Stage 0: fix two bugs this work depends on (S)

**Status, 2026-12-22:** both export and trim fixes are written on `experiment/ux-overhaul`, with tests, as part of the UX overhaul. The first bug was reproduced with `lutty-cli`: trimming shot 1 removed a dissolve on another cut. Still open: preview measures loudness without transitions (`AudioEditing.measureLoudness(for: PlaybackSource…)`), so its Normalise gain can differ slightly from the export's.

Both come from reading the code. Write a failing test for each first; if one doesn't fail, drop that fix.

1. **Trim and Remove Cut appear to delete transitions.** `TimelineDocument` has no `transitions` field, and neither the app nor the operation puts them back.
2. **Normalised exports appear to lose dissolve audio and J/L cuts**, because of the cached boundary plan (trap 7). Preview measures loudness without transitions too.

*Files:* `SingleClipTimelineOperations.swift`, `AudioEditing.swift`, `AudioExportPipe.swift`, `ProductionExport.swift`. *Risk:* low, but normalised exports with transitions will change, so add a changelog note. *Accept:* both tests pass; exports without transitions are unchanged.

### Stage 1: sound, saving and CLI (L)

`ShotLevels`, the saved field, all three audio paths, Automation and the CLI. Preview and export ship together because they must match. The app plays and exports CLI-set volumes, but has no control yet.

*Files:* new `ShotLevels.swift`; `TimelineEdits.swift`, `AudioEditing.swift`, `RetimedAudioPlan.swift`, `RetimedAudioStream.swift`, `AudioExportPipe.swift`, `VideoExport.swift`, `ProductionExport.swift`, `AudioProcessing.swift`, `AudioMatchEditedPCM.swift`, `Enhance.swift` (it measures loudness too), `SingleClipTimelineOperations.swift`, `UnifyMedia.swift`, `UnifyPCMStream.swift`, `CompositePlanner.swift`, `AutomationWorkflow.swift`, `EditSummaryGenerator.swift`; in the app, `WorkspacePlayback.swift`, `MultiPreviewPlayback.swift` and `AudioPanel.swift`; the CLI files. *Risk:* high; a missed path makes preview and export differ. *Accept:* every non-UI test above passes, and clips without shot volumes are bit-identical.

### Stage 2: slider and live sound (M)

The shared `Shot Volume` control, live updates, apply to all, reset all, palette entries, Remove Cut notice.

*Files:* `AudioContextControls.swift`, `VideoEditPanel.swift`, `WorkspaceTimelineRetime.swift`, `WorkspacePlayback.swift`, `WorkspaceShotGrading.swift`, `Timeline/WorkspaceNLETimeline.swift`, `cli-parity.json`. *Risk:* medium, in playback during a drag. *Accept:* playback doesn't stop or click during a drag; a change is heard within 250 ms; one drag is one undo step; keyboard and VoiceOver work. If 250 ms can't be met, rebuild the tap at the playhead on release, as J/L offsets do today.

### Stage 3: the line on the timeline (M)

*Files:* `NLETimelineModel.swift` (per-shot volume spans on `NLEAudioItem` and a change callback with began/changed/ended/cancelled), `SingleClipNLEAdapter.swift`, `NLEOverlayAndAudioLanes.swift`, `WorkspaceTray.swift`, and `timeline inspect` in `WorkspaceOperation+Timeline.swift`. Reuse the height mapping in `normalizedGainHeight` and its inverse, and replace the hard-coded yellow with a theme token. *Risk:* medium; the drag competes with scrubbing. *Accept:* scrubbing, the right-click menu and J/L pills work as before; Escape restores the value; the line and slider always agree; Reel and Composite lanes look unchanged.

Update `Docs/CLI.md`, `Docs/CHANGELOG.md`, `Docs/DESIGN.md` and `Plans/README.md` with the stage that changes them.

## Dependencies

- The UX overhaul is editing the audio and timeline panels. Start Stages 2 and 3 after those changes land.
- "Clearer Speech" sets whole-clip audio only, so it doesn't conflict.

## Out of scope

- Volume changes within a shot (keyframes or fade handles).
- Selecting several shots at once.
- Automatic levelling of shots, although Stage 1 makes it possible.
- Shot volume for clips inside Reel's own timeline, or for Composite tracks. Both only play back the source clip's shot volumes.
- Fixing Silent. It forces the retimed path today, so it appears to drop dissolve audio and J/L cuts **[inferred]**, and it forgets a Varispeed choice. Worth its own issue.

## Risks and open questions

**Biggest risk:** the audio is built in many places, and one missed path makes preview and export differ. Required arguments and the parity tests are the protection.

Decided by the owner on 2026-12-22. Build it after the UX overhaul's release.

1. When joined shots have different volumes, keep the left one and say so.
2. The line shows only shot volume. Today's curve also includes Gain, which no longer appears on the lane.
3. The range is −24 to +12 dB, and Silent is the only mute.

## Integration with the revised roadmap

Use [141](141-edited-sources-and-sync-NEXT.md) for the shared source mix. Keep the accepted shot gain placement and manual dB values authoritative. Pass them through Reel and Composite once. [21](21-clear-speech-NEXT.md) owns optional dialogue levelling, music and independent fades. It must never overwrite a user's shot settings without an explicit reviewed edit.

Extend the dissolve check to compare the midpoint of two known tones at different gains with the expected level computed from the fade law. Matching two renderers alone can miss a shared error. Repeat with no transition, a J/L cut, a silent shot, a seek and undo. Verify measured PCM against the reference before encoding and decoded levels within codec tolerance.
