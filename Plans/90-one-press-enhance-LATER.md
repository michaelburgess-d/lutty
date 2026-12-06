# One-Press Enhance

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [66](66-transport-and-preview-UI-NEXT.md) as UX-028. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns. O-5: Enhance's first press per media kind opens the popover to explain and confirm; later presses run directly. Step names are en-GB: Colour, Level & Frame, Loudness.

One key runs every automatic correction that suits the current photo or clip, then shows a chip for each result. Click a chip to switch that correction off, or open it to make the small tweak. Enhance is the front door to autos that already exist in separate tabs.

## Why

The autos exist but are spread out: Auto colour and tone in Styles, Auto Frame in Picture (`⇧C`), loudness and denoise in Audio. Getting a clip to "good" takes a visit to three tabs. As stabilisation, moments and captions land, the walk gets longer.

## Experience

### Where it lives

- **Enhance control.** A small labelled **Enhance** button with an arrow in the preview controls below the preview, on every editing tab (Media, Styles, Picture, Audio, Text and Export). The arrow opens a popover that says what Enhance does and holds the results and step ticks. (Revised 2026-12-04, owner: the earlier Enhance bar at the top of four inspectors moved each tab's title and content and was unclear, so it was removed.)
- **Shortcut.** `E`, which is unbound today (`⌘E` is Quick Export).
- **Batch.** An **Enhance** button for the selection.
- **Media.** An optional per-folder **Enhance on open** setting, beside the existing folder Auto default.

### Primary workflow

1. Select a clip and press `E`.
2. When the button was clicked, its popover opens with a chip for each result: `Colour` `Level −1.8°` `Audio −16 LUFS`. With `E` the button's icon turns the accent colour instead, and the arrow shows the chips.
3. The picture and sound update. Press the compare key (grave accent) to see the original.
4. Click `Level` to switch it off, or click its arrow to jump to Auto Frame in Picture with the crop open.
5. `⌘Z` once undoes the whole Enhance.

### Chips

| State | Looks like | Meaning |
|---|---|---|
| Applied | Filled, with a short result | The step changed something. |
| Nothing to fix | Dim, "OK" | The step ran and found the item already fine. |
| Off | Outline | The user switched it off for this item. |
| Unavailable | Hidden | The step does not apply (audio on a still) or its feature is not installed. |
| Running | Spinner | Shown only if the step takes over 500 ms. |

Each chip has an arrow that opens the tab and control that owns the setting.

### Steps

| Step | Applies to | Uses | Skips when |
|---|---|---|---|
| Colour and tone | Stills, video | Existing Auto (`AutoMode.auto`) | Auto is already on |
| Level and frame | Stills, video | Existing Auto Frame (`VNDetectHorizonRequest`, faces) | Tilt under 0.3° and no crop suggested |
| Audio clean-up | Video with audio | Existing loudness normalise and denoise | Loudness within 1 LU of target and noise floor low |
| Stabilise | Video | [Plan 41](41-stabilisation-NEXT.md) | Measured shake below a threshold |
| Moments | Video over 60 s | [Plan 54](54-moments-NEXT.md) | Already analysed |
| Captions | Video with speech | [Plan 20](20-captions-and-transcript-editing-LATER.md) | Off by default; needs a model |

The first three exist today and make up stage 1. The others join as their plans land.

### Choosing the steps

**Settings › Editing › Enhance** lists the steps with a tick and a one-line explanation each, separately for stills and video, and has Restore Defaults. The Enhance popover shows which steps run and links there. That choice is a preference, not part of any edit. The defaults are Colour and Audio (`EnhanceStep.defaultSteps`): Level & Frame straightens and crops, so it is opt-in (owner, 2026-12-04). Choices saved before then lose Level & Frame once. The CLI uses the same defaults when `--steps` is omitted. A step that needs a download is never ticked by default.

## Design

- **Reuses saved edit fields.** A chip's state is read from the edit itself: Auto on, a geometry change from Auto Frame, loudness normalise on. Enhance only sets existing fields, and paired preferences hold the Frame and Audio opt-outs and the record of an Enhance on Open attempt.
- **"Off" must persist.** Switching a chip off sets the underlying field to its off value (for Auto, the existing explicit Off) so a later Enhance or folder default does not turn it back on without being asked.
- **One transaction.** Enhance collects every step's change and commits them together. Toggling a chip later is its own transaction.
- **Analysis runs off the main actor**, in parallel where the steps are independent, and applies in a fixed order: colour, frame, audio, then the later steps.
- **Personal Auto.** When [plan 92](92-personal-auto-LATER.md) is in place, the Colour step includes the user's saved offset.

## Implementation

### New files

- `Sources/LuttyCore/Enhance.swift` — `EnhanceStep`, `EnhanceOutcome` (state, summary text, the change), and `Enhance.run(_:steps:)`, which calls the existing analysers and returns the combined change.
- `Sources/LuttyApp/EnhanceControl.swift` — the button, its popover, the chips and the step ticks.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/WorkflowActions.swift` | `enhanceCurrent()`, `enhanceSelection()`, chip toggles. |
| `Sources/LuttyApp/PreviewOverlays.swift` | Mount `EnhanceControl` in the preview controls. |
| `Sources/LuttyApp/BatchPanel.swift` | The Enhance button. |
| `Sources/LuttyCore/Shortcuts.swift` | `.enhance` with default `E`, scope `.asset`. |
| `Sources/LuttyApp/LuttySettings.swift`, `LibraryStore.swift` | The step preference; `enhance` on `FolderSettings` for Enhance on open. |
| `Sources/LuttyCore/AutomationWorkflow.swift` | An Enhance step that records which steps ran. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift` | The command below. |

## CLI contract

```sh
lutty-cli --workspace "$session" edit enhance [--steps colour,frame,audio] [--scope SCOPE] [--dry-run]
```

The result lists each step with `state` (`applied`, `ok`, `off`, `unavailable`), a `summary` and the fields it changed. `--dry-run` reports without saving.

## Verification

- **Unit tests (`EnhanceTests`).** With stub analysers: outcomes combine into one change, a step with nothing to fix reports `ok` and changes nothing, an item with Auto explicitly off is left alone, steps apply in the fixed order.
- **Media tests.** A generated 64×36 tilted-horizon still gets a level change; a quiet one-second tone gets a loudness gain. Give the suite a `.timeLimit`.
- **History.** One undo restores every field; a chip toggle is a separate entry.
- **CLI.** `edit enhance --dry-run` on a still and a clip.
- **App.** Build the `LuttyApp` target and capture `ui screenshot --page picture` with the bar filled.

## Stages

1. **Three existing steps.** `Enhance`, the bar, the shortcut, undo, CLI.
2. **Batch and folders.** Enhance for a selection, Enhance on open, the Automation step.
3. **Later steps.** Stabilise, moments and captions as their plans land.

Size: **M**. Stage 1 is **S–M**.

## Stage 1 status

The current-item runner combines Auto colour and tone, Auto Frame and loudness normalization in one edit. It uses Auto framing for stills and Level for video. It preserves manual framing and gain, and leaves loudness alone within 1 LU of the target. The app uses the preview target for this check. The CLI checks Automatic against Podcast and keeps Automatic in the proposed edit.

The bar and `E` share that runner. Colour's explicit Off is saved. Frame and Audio Off restore the original fields using per-file receipts. Their opt-outs are saved separately. Stage 1 recordings captured the resolved fields. Automatic denoise still needs a noise-floor analyzer. Long clips can delay the compound commit while loudness is measured.

## Stage 2 status

Enhance Batch runs on the current Batch membership, including hidden items. It honours the still and video step preferences and uses the Batch export target for the loudness check. Analysis is cancellable and the shared history records one compound edit. The debug app and CLI built, and 28 focused Swift tests and the scoped CLI scenario passed. Running the Batch button and its controls in the app still needs a hands-on check.

**Enhance on Open** queues unedited media in an opted-in folder. It records attempted steps by source revision and keeps the actual edits together in one undo transaction. New version 6 workflow steps run the selected analyses for each target and respect that target's saved opt-outs. Running the Media switch, pausing a job, and recording and toggling chips in the app still need hands-on checks.

## Risks and open questions

- **Auto Frame on video.** Levelling crops the frame. For clips, a small tilt threshold may still be too eager; consider a higher threshold for video.
- **Speed.** Enhance should feel instant on a still. If loudness measurement on a long clip takes seconds, the audio chip must fill in later without blocking the picture.
- **Trust.** If one step is often wrong, people stop pressing the key. The per-step menu and the "nothing to fix" thresholds are the controls; tune them on real folders.
