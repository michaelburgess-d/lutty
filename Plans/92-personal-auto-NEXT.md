# Personal Auto

Teach Auto your taste. After Auto runs and you nudge the result, **Make This My Auto** saves that nudge as an offset for the camera, and Auto adds it from then on. The aim is that Auto lands where you would have put it, so the minor tweak gets smaller each time.

The app and CLI now resolve camera-specific preferences from capture metadata, register `--camera-make` and `--camera-model`, preserve the applied offset on each grade, and exercise camera-tagged fixtures. Live Styles and Settings checks and suggestions remain open.

## Why

Auto is a neutral correction. Most people then make the same adjustment every time: a little warmer, a little less contrast, shadows up. Today that adjustment is repeated by hand on every item, or saved as a recipe that has to be remembered and applied.

## Experience

### Saving

1. Turn on Auto for an item and adjust Picture until it looks right.
2. Click **Make This My Auto** beside Auto in Styles.
3. A small sheet shows the offset that will be saved and what it applies to:

```
My Auto for iPhone 17 Pro · video
  Warmth      +0.12
  Contrast    −0.08
  Shadows     +0.15
[ ] Also use for all cameras without their own setting
                                   [Cancel]  [Save]
```

4. From then on, Auto on footage from that camera includes the offset.

### Seeing and changing it

- **In Styles**, Auto shows a small "+ mine" marker when an offset is included. Click it to switch the offset off for this item.
- **Settings › Tools › My Auto** lists each saved offset with its camera, kind and values, a strength slider (0–100%), and Remove.
- **Export and import** as JSON, so it can move between Macs.

### Suggesting

After the same direction of change has followed Auto on several items from one camera, Lutty offers it once, as a dismissible note in the Enhance bar: "You usually add warmth after Auto. Make this your Auto?" Nothing is saved without a click. This is stage 2.

## Design

### What an offset holds

A subset of `PictureAdjustments`: exposure, contrast, brilliance, black point, highlights, shadows, saturation, vibrance, warmth and tint. Sharpness, noise reduction, definition and vignette are left out by default because they depend on the picture more than on taste; the sheet can include them.

The offset is the difference between the item's current Picture values and the values Picture had when Auto was applied.

### Which offset applies

Most specific first:

1. camera make and model, plus kind (still or video);
2. input profile (for example S-Log3), plus kind;
3. the "all cameras" offset, if one was saved.

Use existing camera metadata. Fall back to input profile and kind if the camera is unknown.

### Edits must not change behind the user's back

Preview and export must render the same pixels, and an old edit must look the same next year. So the offset values are **copied into the item's edit** at the moment Auto is applied. Changing My Auto later does not alter items already edited.

- An item whose stored offset differs from the current My Auto shows "Update to current My Auto" in the Auto menu.
- Batch offers the same action for a selection, as one undoable step.

### Where it applies

The offset is added to Picture adjustments after Auto's own correction, in the same stage, so it behaves exactly as if the user had moved the sliders. The sliders themselves stay at their own values; the offset is shown separately so it is not confused with a manual change.

## Implementation

### New files

- `Sources/LuttyCore/AutoBias.swift` — `AutoBias` (the offset values), `AutoBiasKey` (camera, profile, kind), `AutoBiasStore` (lookup by specificity, JSON import and export), and `AutoBias.difference(from:to:)`.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/Grade.swift`, `StyleAuto.swift` | An optional `autoBias` on the grade, added to Picture after the Auto adjustment. |
| `Sources/LuttyApp/LibraryStore.swift` | `autoBias` on `LibrarySnapshot.Edit`. Optional, so older libraries load. |
| `Sources/LuttyApp/StylesPanel.swift` | The Make This My Auto button, the "+ mine" marker and the update action. |
| `Sources/LuttyApp/LuttySettings.swift`, `LuttySettingsPanel.swift` | The My Auto list under Tools. |
| `Sources/LuttyCore/PortableEditRecipe.swift` | The `auto` group carries the offset values, so a recipe reproduces the look elsewhere. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift` | The commands below. |

The offsets are stored as app preferences, like shortcut overrides, not in a folder's edits.

## CLI contract

```sh
lutty-cli auto bias list
lutty-cli auto bias set JSON [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video] [--strength N]
lutty-cli auto bias remove [--camera-make MAKE] [--camera-model MODEL] [--profile PROFILE] [--kind still|video]
lutty-cli --workspace "$session" auto bias save-from [PATH]
lutty-cli --workspace "$session" auto bias update [--scope SCOPE]
```

`grade show` reports the item's stored offset under `autoBias`.

## Verification

- **Unit tests (`AutoBiasStoreTests`, `ShotGradingTests`).** The difference calculation; lookup by specificity; strength scaling; an item with a stored offset is unchanged when the store changes; `update` replaces it in one transaction.
- **Render.** A generated still rendered with Auto plus an offset equals the same still with Auto and the offset entered on the sliders.
- **Recipes.** A recipe with the `auto` group carries the offset and reproduces the render on another item.
- **CLI.** `auto bias save-from`, then `grade show` on a second item from the same camera after Auto.

## Stages

1. **Explicit save.** The button, the store, the stored copy on the edit, Settings list, CLI. Keyed by input profile and kind.
2. **Per camera, and suggestions.** Verify existing camera keys and add the one-time suggestion after repeated tweaks.

Size: **S–M**.

## Risks and open questions

- **One offset cannot suit every scene.** A warmth offset that suits daylight may be wrong indoors. The strength slider and the per-item switch are the escape hatches; test more specific suggestions in stage 3.
- **Hidden state.** An offset the user forgot about makes Auto look "off". The "+ mine" marker has to be visible wherever Auto is.
- **Stale stored offsets.** Old items keep the offset they were given. That is deliberate, but the update action must be easy to find.
- **Suggestion threshold.** How many repeats, and how consistent, before suggesting. Start with five items and the same sign on a slider each time.

## Stage 1 integration notes

The shared renderer accepts a validated saved offset on a Grade. Generated display and log frames matched the same Auto and slider settings byte for byte, and explicit Auto Off bypassed the offset. The focused run passed all 16 Personal Auto and Enhance tests. Styles and Settings support input-profile and media-kind preferences with saved, undoable per-item copies. Camera-specific keys subsequently landed. Verify the suggestion flow separately.

Keep the applied offset on the edit. The preferences store supplies a value when the user enables or updates Personal Auto. Rendering and export use the stored value and never read preferences. The shared picture adjustment path has to add the offset before splitting out the scene-stage controls, or RAW and log will differ from moving the same sliders.

Carry the offset as part of Auto in undo, Automation and portable recipes. A nullable change needs to distinguish leaving the offset alone from clearing it. Only recipes and workflows that carry an offset operation need an updated format version. Preserve the existing versions when no offset is present.

The offset calculation uses the slider values before and after the user's nudge. A Save action needs that baseline, even when Auto was inherited and the item already had manual adjustments. When the current item takes its newly saved offset, carry the nudge out of the manual fields in the same edit so the image keeps its appearance. Keep a tested rule for updating an item that already has an offset and for applying offsets near a slider limit.

## Stage 3 · Suggestions by light and subject

Start with a camera preference. Only if repeated accepted corrections differ by context, offer a narrower version such as “Warmer for indoor portraits on this camera”. Preview the change on several representative picks and a counterexample. Save only with explicit acceptance. Let people inspect, disable, forget or reset suggestions. Keep the evidence local and exclude rejected, undone, copied and automatically generated edits from learning.

Prefer a confirmed matching camera, kind and context over the camera default. Fall back to the existing order for ambiguous lighting or subject. Never stack offsets for overlapping rules. Record the chosen values and reason with the edit. Reapplying in [Finish Shoot](149-finish-shoot-NEXT.md) must preserve individual exceptions and snapshots.

Measure subsequent manual corrections on unseen photographs, with daylight, indoor portraits and untagged footage. Verify a rejected suggestion stays dismissed and changing preferences cannot alter an approved export or a past recipe.
