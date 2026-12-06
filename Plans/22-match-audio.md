# Match Audio

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [73](73-audio-and-text-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md) as UX-074, 280. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Give a set of clips one consistent sound: comparable speech level, quieter ambience, the same rumble filter and noise reduction, and smooth joins. Match Audio measures every clip, solves for per-clip adjustments against a shared baseline, and applies them either as editable audio settings (Batch) or at plan time (Unify).

The shared profiler reads edited PCM, the solver produces resolved adjustments, and the shared audio chain applies the optional high-pass. Batch (`batch.audio`), Audio **Match to…** (`audio.match`), CLI (`audio profile`, `audio match`, recipe `highPassHz`), and set-level Automation v10 stored-value replay are now wired and verified with synthetic fast, media, and prototype CLI tests. Live listening on real footage, speech fallback on real footage, non-unit mid-run preroll checks, and live GUI sheet inspection remain open. [Development handoff](development-resume.md)

## Why

Clips shot on different days have different levels, wind and engine noise. Unify already normalises loudness, but per segment and to one target, which is the wrong baseline for mixed footage.

### What the code does today

- **Per-segment loudness.** `UnifyAudioMixer.loudnessGain` measures each playing segment's own window and moves it to `AudioLoudnessMeter.defaultTargetLUFS` (−16 LUFS) when `options.audio.normalize` is on, which is the default.
- **Joins.** Each segment's audio gets an equal-power fade of at least 30 ms at both ends, or the transition length when segments overlap.
- **All audio tracks are mixed.** `UnifyPCMReader` builds an `AVAssetReaderAudioMixOutput` over every audio track of the asset. iPhone clips in the reference folder carry a stereo AAC track and a 4-channel spatial track, so both are summed. The audible effect has not been tested.
- **Per-clip tools exist.** `AudioEdits` has gain, five EQ bands, noise reduction, voice isolation and `normalizeLoudness`.

### The problem with one target

Bringing a quiet open-water clip up to the same loudness as a clip with people talking raises its wind and engine hiss by the same amount. The noise floor then jumps at every cut, which is more noticeable than a level difference.

## Experience

### Where it lives

| Place | What it does |
|---|---|
| **Batch › Audio** | **Match Audio** writes per-clip gain, EQ and noise reduction to the selected clips as one undoable step. The values are ordinary audio settings and can be edited afterwards. |
| **Unify › Audio** | A **Match clips** option computed when the plan is made. Nothing is written to the library. |
| **Audio tab** | **Match to…** sets the current clip against a chosen reference clip. |

### Primary workflow (Batch)

1. Select the clips for a film and open Batch › Audio.
2. Click **Match Audio**. Lutty measures each clip and shows a table: clip, type (speech or ambience), measured loudness, noise floor and the proposed gain.
3. Adjust **Ambience level** if open-water clips sit too loud or too quiet, then **Apply**.
4. Play across clips. Undo restores every clip's previous audio settings in one step.

### Controls

| Control | Default | Range | Notes |
|---|---|---|---|
| Match | Levels and tone | Off, Levels, Levels and tone | Tone adds the shared rumble filter, noise reduction and small EQ moves. |
| Reference | Set median | Set median, or a chosen clip | A chosen clip becomes the baseline for level and tone. |
| Speech target | −16 LUFS | −24…−12 | Matches the existing default target. |
| Ambience level | 9 dB below speech | 0…18 dB | Ambience-only clips sit this far under the speech target. |
| Maximum boost | +12 dB | 0…+18 dB | Stops near-silent clips being lifted into noise. |
| Join length (Unify) | 0.15 s | 0.03…0.5 s | Audio crossfade at a hard picture cut. |

## How it works

### 1. Profile each clip

`AudioProfile` is measured on the clip's primary audio track over its edited timeline:

- integrated loudness, and loudness gated to speech bins when speech is present;
- noise floor, taken as the 10th percentile of short-term loudness;
- speech fraction, from the sound classes in [plan 54](54-moments-NEXT.md), or a simple voice-band activity measure until that exists;
- rumble ratio, the share of energy below about 120 Hz;
- level in each of the five existing EQ bands;
- true peak.

### 2. Classify

A clip is **speech** when its speech fraction passes a threshold, **ambience** when it has sound but little speech, and **silent** when it has no audio track or nothing audible.

### 3. Solve for the set

`AudioMatch.solve(_:options:)` is a pure function from profiles to adjustments:

1. **Level.** Speech clips move so their speech-gated loudness meets the speech target. Ambience clips move to the speech target minus the ambience level.
2. **Bound the gain.** Clamp to the maximum boost and to −18 dB.
3. **Hold the noise floor.** If a clip's floor after gain would exceed the set's median floor by more than 3 dB, reduce its gain or raise its noise reduction.
4. **Shared tone.** If a third or more of the clips have a high rumble ratio, apply the same high-pass to every clip, so the texture is consistent. Apply one noise-reduction amount across the set, raised only for clips over the floor limit.
5. **EQ.** Move each band towards the set median by at most 4 dB.

Each result is an `AudioMatchAdjustment`: `gainDB`, `highPassHz`, `noiseReduction`, band deltas and the class.

### 4. Apply

- **Batch** adds the adjustment to the clip's `AudioEdits` and turns off `normalizeLoudness` for those clips, since the match already set the level.
- **Unify** uses the adjustments in place of per-segment normalisation. Level is solved per clip, not per segment, so two excerpts of one clip keep their relative level.

### Primary audio track

A shared rule, used by profiling, moments and the Unify reader: use the first stereo or mono track, and ignore companion spatial tracks unless one is the only track. This fixes the summing described above. Whether the main export path has the same behaviour should be checked as part of this work.

"First" is not enough on its own: in one of the 59 reference clips the spatial track came before the stereo one. The rule chooses by channel layout, not by position.

### Using the spatial track

Ignoring the spatial track is the safe start, but it may be the best source for a clean voice. Recent iPhones record it so the system can re-balance voice against surroundings afterwards. If macOS offers that mix to apps (to be confirmed by the probe in [plan 94](94-macos-platform-apis-NEXT.md)), Match Audio gains a **Voice focus** option for clips that have the track: it brings the speaker forward and lowers wind and engine noise before the levels are matched. Clips without the track are unaffected.

### Joins and beds

- **Joins.** Raise the minimum join from 30 ms to the join length when adjacent segments come from different clips. This is a crossfade under a hard picture cut.
- **Bed.** A continuous soundtrack with ducking, which Unify already supports, hides remaining differences best. A second, ambient bed taken from the set is a later stage.

## Implementation

### New files

- `Sources/LuttyCore/AudioProfile.swift` — the profile type and its measurement.
- `Sources/LuttyCore/AudioMatch.swift` — options, the solver and `AudioMatchAdjustment`.
- `Sources/LuttyCore/AudioTrackSelection.swift` — the primary-track rule.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/AudioEdits.swift` | Add `highPassHz: Double?`. Optional, so saved edits load. |
| `Sources/LuttyCore/AudioProcessing.swift`, `AudioEqualizer.swift` | Apply the high-pass in the shared chain so preview, export and Unify agree. |
| `Sources/LuttyApp/BatchPanel.swift`, `AudioPanel.swift` | The Match Audio sheet and **Match to…**. |
| `Sources/LuttyCore/Unify/UnifyOptions.swift` | `audio.match`, `audio.ambienceOffsetDB`, `audio.maxBoostDB`, `audio.joinSeconds`. Unify thread. |
| `Sources/LuttyCore/Unify/UnifyAudioMixer.swift`, `UnifyMedia.swift` | Use match adjustments, the primary-track rule and the join length. Unify thread. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift` | `audio profile` and `audio match`. |

Profiles are cached by source and edited timeline. If plan 00's `AnalysisCache` has landed, use feature ID `audio.profile`.

## CLI contract

```sh
lutty-cli --workspace "$session" audio profile [--file PATH | --scope SCOPE] [--track SPEC] [--no-cache]
lutty-cli --workspace "$session" audio match [--file PATH | --scope SCOPE] [--mode off|levels|tone] [--reference PATH] [--keep-reference]
          [--speech-target LUFS] [--ambience-offset DB] [--max-boost DB] [--track SPEC] [--dry-run] [--no-cache]
```

`audio profile` returns each clip's track selection, available tracks, snapshot token, and measurements/class without taking the workspace lock. `audio match --dry-run` runs read-only and lock-free and returns the solved adjustments without writing them. Unify takes the same values in its options JSON:

```json
{"audio": {"match": "tone", "ambienceOffsetDB": 9, "maxBoostDB": 12, "joinSeconds": 0.15}}
```

## Verification

- **Solver tests (`AudioMatchTests`).** Pure data: speech and ambience clips land at their targets, the boost limit holds, the floor rule lowers gain, the shared high-pass turns on at the one-third threshold, a chosen reference moves the baseline.
- **Profile tests.** One-second generated fixtures: steady pink noise classifies as ambience, noise modulated at syllable rate classifies as speech, a silent track as silent. Assert loudness within 0.5 LU of the known level.
- **Track selection.** A generated two-track file where the second track is a loud tone; assert it does not reach the profile or the Unify mix.
- **Parity.** One clip with a high-pass set renders the same audio in export and in a Unify segment.
- **Numbers on real footage.** `audio profile` prints the measurements, so no separate script is needed. Run it on real folders before fixing the defaults.
- **Listening.** A Unify draft across speech and ambience clips, with Match off and on. This check cannot be automated and should be recorded as done or not done.

## Stages

1. **Primary-track rule.** Fix track selection in the Unify reader and check the main export. Small, and worth doing before anything else is measured.
2. **Profile and CLI.** `AudioProfile`, `audio profile`, the cache.
3. **Solver and Batch.** `AudioMatch`, `audio match`, the Batch sheet, the high-pass field and its place in the chain.
4. **Unify.** The match option, per-clip gains and the join length.
5. **Voice focus from the spatial track.** Only if the probe confirms the system offers it.
6. **Ambient bed.** Optional, after listening tests show whether it is needed.

Size: **M**.

## Relation to other plans

- **[21 · Music Ducking and Stem Separation](21-music-ducking-and-stem-separation-LATER.md)** shapes music against speech inside one clip. Match Audio levels clips against each other. Both write to the same audio settings and should share the loudness measurement.
- **[54 · Moments](54-moments-NEXT.md)** supplies speech detection. Until it lands, the profile uses a simpler voice-band measure.
- **[70 · Unify Auto Edit and Parts](70-unify-auto-edit-and-parts.md)** uses the match so several excerpts of one clip keep a steady level.

## Risks and open questions

- **Speech detection quality.** A clip misread as speech is lifted too far, and the reverse. The boost limit and the floor rule bound the damage.
- **The ambience offset is a taste setting.** 9 dB is a starting value, not a measured one.
- **Noise reduction on ambience.** For water and nature footage the ambience is the content. Keep the shared amount low by default and never apply voice isolation automatically.
- **A new audio field affects parity.** `highPassHz` must go through the same chain as the existing EQ in preview, export and Unify, or the three will diverge.
- **Track selection may change existing output.** Clips that were summing two tracks will get quieter in Unify once the rule lands. Note it in the release notes.
