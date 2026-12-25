# Edit Snapshots and Virtual Copies

Keep several named, independent versions of one photo's or clip's edit — `Warm`, `Mono`, `Client v2`, `Vertical cut` — without duplicating the media file. A **snapshot** freezes the current edit under a name you can return to; a **virtual copy** turns a snapshot into a sibling item in Media that can be developed, compared and exported independently while still pointing at the same source file. Approved for `-NEXT` on 7 Dec 2026.

**Snapshots, first version built on 25 December 2026.** Take, restore and delete named snapshots in History or with `lutty-cli edit snapshot`. They are saved with the file's edit. Not built: previewing a snapshot before restoring it, the summary of what each contains, and sharing one as a recipe.

**Virtual copies, first version written on 25 December 2026.** Make, name and delete a copy from the file menu, the Edit menu, the Command Palette or with `lutty-cli media copy`. A copy sits after its file, starts with its edit and exports under its own name. It needs no new table: it is a saved edit under a path that stands for it (`VirtualCopyKey`), and the project’s list of files never names it. Only Photo & Video projects have copies. Not built: stacks and a badge, renaming, copies made from a snapshot, a Copy source in Compare, and copies in Reel, Composite and Automation.

## Why

Lutty has one edit per item. Trying a second direction (a monochrome pass, a tighter vertical edit of the same take, a client's requested variant) means overwriting the first, leaning on Undo as a versioning system, or saving a recipe and remembering to re-apply it. Recipes ([NEXT-FEATURES](../Docs/NEXT-FEATURES.md)) move settings between items but are not versions *of* an item: applying one replaces what you had. Photographers expect Lightroom-style virtual copies; video editors expect duplicate timelines. Lutty's per-project edit store (plans 101–104) makes this cheap: an edit is data, not pixels.

## Experience

### Snapshots

- `History` gains `Snapshot` at its top (and `Edit › Take Snapshot…`, Command Palette entry): name the current state (`Before client notes`) and it is pinned in the History list, visually distinct from ordinary steps. Clicking a snapshot previews it; `Restore` makes it the current edit as one undoable step — restoring never destroys later work, because the pre-restore state is itself snapshot-able and Undo crosses the restore.
- Snapshots survive relaunch and travel with the project (`.luttyproj`). They list name, date and a one-line summary of what's applied, reusing the What's Applied generator.

### Virtual copies

- `Media` tile menu and `Edit` menu gain `Create Virtual Copy`. The copy appears beside the original as a stack (reusing the version-stack UI from Plan 53, with a distinct `Copy` badge and editable name: `Lavender.mp4 · Mono`). Expanding the stack shows the original and its copies; each is a first-class item for editing, culling marks, Batch and Export.
- A copy starts from the original's current edit (or from any snapshot via `Create Virtual Copy from Snapshot…`) and then diverges freely. Deleting a copy deletes only edit data; the source file is untouched, and the delete is undoable.
- Copy/Paste Edits (Plan 91) and recipes treat a copy as an ordinary destination. `Compare` gains a `Copy` source so two versions can be hold-compared or shown in Multi preview side by side.

### Export and naming

- Exports from a copy default to the copy's name in the filename (`Lavender - Mono.mp4`) through the existing naming/token machinery, so originals and copies published to one folder never collide.
- Batch shows copies as their own selectable rows with the badge; `Select Picks` and filters treat picks per version, since the pick decision is about a *version* of the shot.

## Design

- The edit store keys edits by media identity today; this plan adds a version dimension: `(mediaIdentity, versionID)` where the original is the implicit first version. Give every new version a stable ID. Follow [the current format decision](../DECISIONS.md) without legacy decoding. Snapshots are stored full edit values (they are small Codable structs; masks reference their existing `.lmask`/analysis artifacts by identity, not by copy).
- Copying is therefore a metadata operation — no media bytes move, no analysis re-runs. Analyses keyed to the source (moments, cull scores, masks' source-time tracks) are shared read-only across versions; anything keyed to an edit belongs to the version.
- History is per version: each copy has its own undo journal. Snapshots taken on one version can be applied to another through the normal recipe path, which is also how a snapshot is shared between projects.
- PortableEditRecipe gains an optional `snapshotName`, so exporting a snapshot as a recipe and importing it elsewhere round-trips cleanly.

## Implementation

### New files

- `Sources/LuttyCore/EditVersions.swift` — `EditSnapshot` and `VirtualCopy` models, version-aware edit-store keys and resolution rules (pure model + store queries, unit-testable).

### Existing files to change

- `Sources/LuttyCore/LibraryStore/` and `Sources/LuttyCore/Project/` — version dimension on edit persistence; project package stores versions beside edits.
- `Sources/LuttyCore/EditHistory.swift` — snapshot entries and restore-as-transaction.
- `Sources/LuttyApp/HistoryBar.swift`, `MediaPanel.swift`, `MediaStackTile.swift`, `MediaSelector.swift` — snapshot UI, copy stacks and badges.
- `Sources/LuttyApp/BatchPanel.swift`, `ExportPanel.swift`, `Sources/LuttyCore/ExportNames.swift` — per-version rows and copy-aware default filenames.
- `Sources/LuttyCLI/EditRecipe.swift`, `Contract.swift` — CLI parity below.

## CLI contract

```sh
lutty-cli edit snapshot create --file PATH --name "Before client notes"
lutty-cli edit snapshot list --file PATH
lutty-cli edit snapshot restore --file PATH --name "Warm"
lutty-cli media copy create --file PATH --name "Mono" [--from-snapshot "Warm"]
lutty-cli media copy list --file PATH
```

## Verification

- Store round-trip: a newly imported item has exactly one version, the original; adding snapshots/copies and reopening preserves names, order and edits.
- Divergence test: edit a copy's grade and crop; the original's preview/export pixels are unchanged, and each version exports its own pixels and default filename.
- Restore is a single undoable transaction: snapshot → change → restore → Undo returns to the changed state.
- Sharing test: source-keyed analysis (a Moments range) is visible from both versions without re-running analysis; relocating the source file relinks every version at once.

## Stages

1. **Snapshots:** model, History UI, restore-as-transaction, CLI.
2. **Virtual copies:** version dimension in the store, Media stacks/badges, per-version History, Batch/Export rows and naming, CLI.

## Dependencies

Per-Project Architecture (plans 101–104) for the edit store this extends; Plan 53 stack UI; Plan 91 copy/paste semantics. No pipeline or renderer changes: a version renders through the exact same path as the single edit does today.

## Risks and open questions

- UI legibility is the main risk: three concepts (file versions from plan 53, edit versions here, History steps) must not blur. The copy badge and stack treatment need a hands-on check against plan 65's label rules before stage 2 ships.
- Decide the cap, if any, on snapshots per item in the UI (storage cost is trivial; list clutter is not). This plan assumes no hard cap, with snapshot deletion in the History list.

## Proofs, relinking and publication

Reference versions by stable ID in Batch, Reel, Composite and [Finish Shoot](149-finish-shoot-NEXT.md). Capture the exact revision when preparing a proof or export. If the version changes, require a refreshed proof before reusing approval. Prevent deletion of an in-use copy until the dependency is removed or explicitly reassigned. A rename never changes a reference.

Compare a single source as a landscape master, vertical edit and monochrome still where applicable. Offer synchronised playback or a wipe at the same source time, marking a missing range when the cuts differ. Show crop, colour and export differences. Keep analysis shared only when all inputs to it match. Check a changed mask prompt, relink, duplicate output name, undo of a batch and reopen with the original disk offline.
