# Copy and Paste Edits

Copy the edits from one photo or clip and paste them onto one or many others, or press one key to apply the previous item's edits to the current one. This is the quick, unnamed counterpart to saved recipes.

## Why

Recipes and Batch already move edits between files, but both need a name or a trip to another tab. No copy, paste or "same as previous" action exists in the app today. In a shoot where twenty frames share the same light, one key per frame is the fastest route.

## Experience

| Action | Default shortcut | What it does |
|---|---|---|
| Copy Edits | `⇧⌘C` | Copies the current item's edits. |
| Paste Edits | `⇧⌘V` | Pastes the default groups onto every selected item. |
| Paste Edits Special… | `⌥⇧⌘V` | Shows the groups with a tick each, and what each would replace. |
| Same as Previous | `⌘D` | Applies the edits of the item you edited last to the current selection. |

All four are unbound today. They also appear in the Edit menu, the Media tile context menu and the Batch toolbar.

### What is pasted

The groups are the existing recipe groups, plus one new one:

| Group | In a plain paste | Notes |
|---|---|---|
| Style Layers | Yes | Layer order, strength and enabled state. Brush masks are left out, since they are tied to one picture. |
| Picture Adjustments | Yes | |
| Auto | Yes | The mode, not the measured values; each target is analysed itself. |
| Crop | No | Offered in Paste Special. Pasted as the aspect choice, re-fitted per item. |
| Audio | No | Offered in Paste Special. Skipped on stills. |
| Text and watermarks | No | New group. Offered in Paste Special; the common case is one watermark across a set. |

Timeline cuts, moments and retouch spots are never pasted, because they refer to positions in one specific file.

### Behaviour

- **One undo.** Pasting onto any number of items is one transaction.
- **Feedback.** A brief note names what happened: "Pasted Styles and Picture onto 12 items."
- **Mixed selections.** Groups that do not apply to an item are skipped for that item and counted in the note.
- **Missing styles.** A copied edit that uses an imported LUT pastes by the style's content fingerprint, as recipes do. Within one library the style is always present.
- **Previous.** "Previous" means the item whose edits were most recently changed, other than the current one. It is shown in the menu item's title: "Same as IMG_1872".
- **Across windows.** The copy is also placed on the system pasteboard as recipe JSON under a Lutty type, so it pastes into another Lutty window and can be pasted as text into a file.

## Implementation

Copying builds a `PortableEditRecipe` from the current item, which is the same structure that Save as Recipe and `export batch --recipe-file` already use. Pasting applies it through the existing recipe path with a chosen set of `RecipeGroup` values.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/PortableEditRecipe.swift` | Add `RecipeGroup.text`. Recipes are versioned JSON; older files without the group still load. |
| `Sources/LuttyApp/WorkflowActions.swift` | `copyEdits()`, `pasteEdits(groups:)`, `applyPreviousEdits()`, and tracking of the last edited item. |
| `Sources/LuttyApp/RecipeControls.swift` | The Paste Special sheet, reusing the recipe group preview. |
| `Sources/LuttyCore/Shortcuts.swift` | `.copyEdits`, `.pasteEdits`, `.pasteEditsSpecial`, `.sameAsPrevious`. |
| `Sources/LuttyApp/MediaPanel.swift`, `Filmstrip.swift`, `BatchBrowser.swift` | Context menu items. |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift` | The command below. |

No new files are needed.

## CLI contract

```sh
lutty-cli --workspace "$session" edit copy-from PATH [--groups styles,picture,auto,crop,audio,text] [--scope SCOPE] [--dry-run]
```

This applies the saved edits of `PATH` to the scope in one step. It is the CLI form of copy then paste. The result lists each target and the groups applied or skipped.

## Verification

- **Unit tests.** Copy from an edited item and paste onto three others: default groups apply, crop and audio do not; Paste Special with crop re-fits per aspect; a still target skips audio; brush masks are not carried.
- **History.** One undo restores all targets; redo re-applies.
- **Previous.** After editing A then selecting B, Same as Previous uses A; after then editing B and selecting C, it uses B.
- **Recipe format.** A recipe saved before the `text` group loads and applies unchanged.
- **CLI.** `edit copy-from` with `--dry-run` and with `--groups text` for a watermark across a folder.

## Stages

1. **Copy, Paste, Same as Previous** with the existing groups, shortcuts, menus and CLI.
2. **Paste Special** and the `text` group.

Size: **S**.

## Risks and open questions

- **`⌘D`.** Unbound in Lutty today. Some users expect it to mean Deselect or Duplicate; confirm the choice.
- **Pasting crop.** A pasted rectangle rarely suits another frame. Pasting the aspect choice and re-fitting is the proposal; pasting the exact rectangle could be a Paste Special option.
- **Auto values.** Pasting the Auto mode re-analyses each target, so results differ between items by design. If the user wanted identical numbers, they should paste Picture with Auto off; the note should make clear which happened.
