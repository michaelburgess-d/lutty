# Settings and Configuration Pass

Find the behaviour that is fixed in code but that people would reasonably want to change, and bring it to the Settings screen in an organised way. Build one registry of settings that drives the Settings screen, the CLI, the command palette and the documentation, so a setting is defined once.

It is the second closing pass, after [95 CLI parity](95-cli-parity-pass.md) and before [97 UI polish](97-ui-polish-pass-NEXT.md).

## Why

Settings today has three sections: Keyboard, Tools and Appearance. Stored preferences are few: tooltip timing, appearance (Near Black or Graphite), the Art toggle, style preview delay, shortcut overrides and the FFmpeg tool paths. Everything else is a constant in code or a per-feature default.

The plans added on 4 December introduce many values described as "a starting value to tune": moment ranges, grouping distances, audio targets, recording formats, stream sizes. Without a pass like this they stay buried, or each feature grows its own corner of preferences in its own style.

## Principles

A setting has a cost: one more thing to read, test and support. So each candidate must pass a test before it is exposed.

| Question | If no |
|---|---|
| Would two reasonable users want different values? | Keep it a constant. |
| Is the effect visible and explainable in one sentence? | Keep it a constant. |
| Is every allowed value safe? | Narrow the range, or keep it a constant. |
| Does it belong to the app, not to one photo or project? | It is an edit or a project option, not a setting. |
| Is it better placed beside the feature it affects? | Put it inline, and list it in Settings only as a link. |

Three more rules:

- **Good defaults first.** A setting is not a substitute for choosing the right default.
- **Nothing that changes saved edits.** A setting may change what a new action does. It must never change how an existing edit renders, or preview and export stop agreeing with the past. Values that affect rendering are copied into the edit when used, as plan 92 does for Personal Auto.
- **Anything that sends data off the Mac is off by default and listed in one place.**

## The registry

One typed list in `LuttyCore`, each entry with:

- a stable key, such as `media.placeNames.enabled`;
- a type, a default, and a range or set of choices;
- a title and a one-sentence description;
- its section and order;
- whether it needs a restart, a download or the network.

The registry drives:

- **The Settings screen.** Rows are generated from entries, so every setting has the same layout, reset control and help text.
- **The CLI.** `settings list/get/set/reset`, with validation from the same ranges.
- **The command palette** ([plan 93](93-command-palette-NEXT.md)). Every setting is a searchable entry.
- **Export and import.** One JSON file of overrides, like shortcut profiles.
- **Documentation.** A generated reference table.

Only overrides are stored, so a later release can change a default for everyone who has not touched it. Existing preferences are migrated once.

## Settings screen structure

Proposed sections, replacing the current three:

| Section | Holds |
|---|---|
| General | Start page, what opens on launch, recent folders, confirmation prompts |
| Media | Sorting and grouping defaults, version stacks, junk thresholds, analyse on open, place names |
| Editing | Auto default, Enhance steps, My Auto, moments, history grouping, ripple default |
| Audio | Loudness target, match defaults, denoise default, primary-track rule |
| Export | Default preset, destination folders and naming, export sets, after-export actions |
| Record | Devices, formats, sessions folder, countdown, cue keys, stream size and rate |
| Unify | Default style, canvas, frame rate, excerpt and part defaults |
| Models | On-device models and analysis cache (plan 00 owns the content) |
| Privacy | Everything that can use the network or a system permission, in one list |
| Keyboard | As today |
| Tools | FFmpeg paths, caches, profiling, diagnostics |
| Appearance | Theme, Art, tooltips, preview delays |
| Advanced | Tuning values most people should leave alone, behind one disclosure |

A search field filters across sections. Each section has **Restore Defaults**; each row has an inline reset, as sliders already do.

## Candidates

A seed list. Stage 1 produces the real one by auditing the code.

### Already in code as constants

| Value | Where | Today |
|---|---|---|
| Loudness target | `AudioLoudnessMeter.defaultTargetLUFS` | −16 LUFS. `OPEN_ISSUES.md` also asks for per-preset targets. |
| Export folder names | Export and Batch | `export/` and `export-batch/` beside the source |
| Prepared-video cache budget | MKV preparation | 10 GiB |
| Auto analysis proxy size | Auto | 256 px long edge |
| Start page | Library snapshot | Last page used |
| Ripple delete | Timeline | On |
| Playback speed stops | Transport | 0.1× to 3× |
| Unify pacing floors and audio-trim padding | `UnifyPlanner` | Fixed constants (Unify thread) |

Most of the last four will fail the test above and stay constants. They are listed so the decision is made on purpose.

### From the plans added on 4 December

| Plan | Values |
|---|---|
| 53 | Place names on or off; event gap (3 h) and distance (25 km); place cluster radius (2 km); too-short threshold (1 s); stack versions |
| 54 | Default moment range (2 s before, 3 s after), length limits (2–12 s), suggestions per minute, short-clip limit (15 s), signals to use |
| 22 | Speech target, ambience offset (9 dB), maximum boost (12 dB), join length (0.15 s) |
| 90 | Which Enhance steps run for stills and for video; Enhance on open |
| 92 | My Auto offsets and strength |
| 93 | Palette: include media, result count |
| 13 | Default brush size and feather |
| 82 | Camera, microphone and screen formats; sessions folder; countdown; separate voice file; cue keys |
| 83 | Stream size and rate; pointer guard; safe-area guide |
| 70, 71 | Excerpts per clip, part length, break rule (Unify thread) |
| 00 | Compute preference, cache limit, pause on Low Power Mode |

### Privacy section

One list of everything that leaves the Mac or needs a system permission, each with its current state and a switch:

- place-name lookup (plan 53);
- AI Generation through OpenRouter;
- model downloads (plan 00);
- camera, microphone and screen recording (plan 82);
- Photos access.

## CLI contract

```sh
lutty-cli settings list [--section NAME] [--changed]
lutty-cli settings get KEY
lutty-cli settings set KEY VALUE
lutty-cli settings reset [KEY | --section NAME | --all]
lutty-cli settings export OUTPUT
lutty-cli settings import PATH [--dry-run]
```

`set` validates against the registry and reports the old and new value. `import --dry-run` lists what would change and any unknown keys.

## Verification

- **Registry tests.** Every key is unique, has a default inside its range, a title and a description. Every stored preference in the old format migrates to a key.
- **Generated UI.** Every registry entry appears exactly once in Settings; no Settings row exists without an entry.
- **Round trip.** Export, reset all, import: the same values return.
- **No effect on old edits.** Render a saved edit, change every rendering-related setting, render again: identical.
- **Privacy defaults.** On a fresh profile, every network-using setting is off.
- **CLI.** `settings set` with an out-of-range value fails with a clear error; `settings list --changed` shows only overrides.
- **App.** Build the `LuttyApp` target and capture each Settings section.

## How the work is split

1. **Audit.** Research agents, one per module, list constants and hard-coded behaviour with file and line, and a recommendation against the principles. No building.
2. **Decide.** The owner reviews the list. Every candidate ends as a setting, an inline option, or a constant with a recorded reason.
3. **Registry and CLI** in `LuttyCore` and `LuttyCLI`, one agent.
4. **Settings screen** generated from the registry, one agent, owning `LuttySettings.swift` and `LuttySettingsPanel.swift`.
5. **Adopt** the registry feature by feature, in small batches, replacing constants with reads.

## Stages

1. **Audit and decisions.**
2. **Registry, migration and CLI.**
3. **Generated Settings screen** with sections, search and resets.
4. **Adoption** across features.
5. **Privacy section, export and import, generated reference.**

Size: **M**.

## Risks and open questions

- **Settings sprawl.** The principles are the guard. A list of a hundred sliders would defeat the app's aim of being fast and obvious.
- **Hidden render changes.** The rule about never changing saved edits must be checked by a test, not trusted.
- **Unify values** belong to the Unify thread. This pass proposes; that thread decides.
- **Per-folder versus global.** Some values already exist per folder (input, Auto). The registry needs a clear rule for which level wins: folder over global.
- **Advanced section.** Useful for tuning during development; decide before release whether it ships visible.
