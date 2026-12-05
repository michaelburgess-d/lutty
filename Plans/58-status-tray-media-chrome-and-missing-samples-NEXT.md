# Status Tray, Media Chrome and Missing Media Fixes

Consolidate **Reset Edits**, **History**, and **Jobs** into the lower-left status tray using `Reset UI`’s clean status-item look, switch the Media inspector’s **Browse | Cull** selector from standard UI buttons to Lutty icons, and fix the three persistent **Missing Media** errors (`Sony-a7IV.ARW`, `Lavender-Rec709.mp4`, `Lavender-SLog3-Cine-Derived.mp4`).

Owner feedback, 5 December 2026 (hands-on testing of `v0.8.0`). Implemented and verified headlessly on `ws2/f-ui-inspector-gen` (hands-on GUI checks open in [Open issues](../OPEN_ISSUES.md#plan-58--wave-2b-workstream-f2-5-dec-2026)). Builds on [plan 57](57-sections-reset-and-layout-fixes-NEXT.md), [plan 51](51-batch-culling-NEXT.md), [WorkspaceView.swift](../Sources/LuttyApp/WorkspaceView.swift), [HistoryBar.swift](../Sources/LuttyApp/HistoryBar.swift), [BackgroundJobsTray.swift](../Sources/LuttyApp/BackgroundJobsTray.swift), [CullInspectorControls.swift](../Sources/LuttyApp/CullInspectorControls.swift) and [WorkspaceLibrary.swift](../Sources/LuttyApp/WorkspaceLibrary.swift).

## Why

1. **Right rail clutter vs status tray discoverability.** Today `HistoryBar` (with Undo, Redo, and Reset Edits) and `BackgroundJobsButton` sit stacked at the bottom of the right-hand `NavigationRail` ([WorkspaceView.swift:312-326](../Sources/LuttyApp/WorkspaceView.swift#L312-L326)), `Reset Edits` is duplicated as an icon button inside `MediaPanel.swift:86`, and `StatusLine` ([WorkspaceView.swift:424-508](../Sources/LuttyApp/WorkspaceView.swift#L424-L508)) starts with `Reset UI`. Putting `Reset Edits`, `Reset UI`, `History`, and `Jobs` together on the lower-left status bar makes them immediately visible, consistent, and frees the rail to hold tab navigation only.
2. **Mismatched Browse | Cull control.** `CullModeSwitch` ([CullInspectorControls.swift:5-23](../Sources/LuttyApp/CullInspectorControls.swift#L5-L23)) uses a stock macOS `.segmented` `Picker` with text labels (`Text("Browse")`, `Text("Cull")`), which stands out as generic UI chrome next to Lutty’s icon-based `LuttySegments` (as used for `MediaKind` at [MediaPanel.swift:107](../Sources/LuttyApp/MediaPanel.swift#L107)) and `LuttyIconButton`.
3. **Persistent Missing Media for bundled/sample files.** Launching packaged Lutty builds after upgrades or prior dev sessions shows `Missing Media (3)` for `Sony-a7IV.ARW`, `Lavender-Rec709.mp4`, and `Lavender-SLog3-Cine-Derived.mp4` with no auto-rebind and no way to dismiss stale entries.

---

## Experience

### 1. Lower-left status tray consolidation

Left-to-right order along `StatusLine` ([WorkspaceView.swift:432-461](../Sources/LuttyApp/WorkspaceView.swift#L432-L461)), all rendered with `StatusItem` (12 pt glyph in an 18 pt column, medium-weight title, optional muted note, `.buttonStyle(.plain)`, Option tooltip):

1. **`Reset Edits`** (`id: "reset-edits"`) — first item on the far left, styled identically to `Reset UI` (e.g., `arrow.uturn.backward.circle` or `arrow.counterclockwise` paired cleanly with `Reset UI`’s icon, tooltip explaining it restores the current item’s edits while staying undoable, `ShortcutAction.resetEdits`, disabled & dimmed when `workspace.selection == nil`).
2. **`Reset UI`** (`id: "reset-ui"`) — second item, unchanged behaviour (`workspace.resetUI`).
3. **`History`** (`id: "history"`, label `"History"`) — opens the Edit History popover anchored `.top` above the status bar (same content as `HistoryBar`: Undo/Redo buttons, scope picker, and clickable step list; optional subtle note/badge or tooltip showing the next Undo/Redo step). `⌘Z` / `⇧⌘Z` and the Edit menu still operate directly as before.
4. **`Jobs`** (`id: "jobs"`, label `"Jobs"`) — opens the Background Jobs popover anchored `.top` above the status bar (shows active badge/count note when running, e.g., `Jobs · 1 active`, and live failure highlight matching `BackgroundJobsButton`).
5. **Region toggles** — **Timeline**, **Media**, and (when applicable) **Inspector**, in their existing order.
6. **Right-aligned info** — workspace status summary, recovery messages, and active spinner.

```text
[ ↺ Reset Edits ]  [ ↺ Reset UI ]  [ ⏱ History ]  [ ⚙ Jobs · 1 ]  [ 👁 Timeline ]  [ 👁 Media · 6 files ]        Ready
```

What moves or cleans up:
- Remove `BackgroundJobsButton` and `HistoryBar` from the bottom of `NavigationRail` (`WorkspaceView.swift:312-326`), leaving only the tab icons so the rail layout never shifts regardless of undo/job state.
- Remove the duplicate `Reset Edits` button in `MediaPanel.swift:86-89` (`Library` toolbar), since `Reset Edits` now lives permanently at the bottom left across every tab.
- Update tutorial spotlight anchors (`TutorialTarget`) and palette/UI action identifiers so guided tutorials that previously highlighted rail History/Jobs target the new lower-left status items cleanly.

### 2. Media tab Browse / Cull icons

In [CullInspectorControls.swift:5-23](../Sources/LuttyApp/CullInspectorControls.swift#L5-L23) (`CullModeSwitch`), replace the text-button segmented picker (`Text("Browse")` / `Text("Cull")`) with Lutty’s icon-based dark segmented switcher (`LuttySegments` or matched `LuttyTheme.optionSurface` icon control) showing crisp symbols with hover tooltips and accessibility names:
- **Browse** icon (`square.grid.2x2` or `photo.on.rectangle.angled`, tooltip `"Browse"`, detail `"Browse and filter all media in the library."`)
- **Cull** icon (`checkmark.rectangle.stack`, tooltip `"Cull"` with `⌥C`, detail `"Review bursts, pick keepers (P), and reject weak shots (X)."`)

Keep `"lutty.media.mode"` accessibility identifier, `AccessibilityValue` (`"Browse"` / `"Cull"`), `⌥C` shortcut (`ShortcutAction.toggleCullMode`), and the `// section-inventory: header` contract in `MediaPanel.swift:57-58`.

### 3. Fix the three Missing Media issues

Why those exact three files appear in `Missing Media`:
1. **`Lavender-Rec709.mp4` and `Lavender-SLog3-Cine-Derived.mp4` after app bundle moves/upgrades:** `WorkspaceLoading.swift:41` calls `loadLibrary()` *before* `Bundle.main.resourceURL/Samples` is resolved (`WorkspaceLoading.swift:52-59`). Previously edited samples are saved in `LibrarySnapshot.edits` / `snapshot.momentsByFile` under their old app-bundle path (for example an earlier `Lutty.app/Contents/Resources/Samples/Extra/...` or build tree path). After replacing the `.app` bundle or launching a new version, those old paths no longer exist and minimal bookmark resolution fails, pushing both files into `missingFiles` ([WorkspaceLibrary.swift:32-62](../Sources/LuttyApp/WorkspaceLibrary.swift#L32-L62)) even though identical files live right inside the running app’s `Samples/Extra/`.
2. **`Sony-a7IV.ARW` missing in packaged builds:** `Scripts/build-app.sh:68-78` packages `Samples/Looks/*`, `Media/SLog3-Cine-MovingChart.mp4`, and `Extra/Lavender-Rec709.mp4`, `Extra/Lavender-SLog3-Cine-Derived.mp4`, `Extra/Lavender-Stereo-Demo.mp4`, `Extra/Pacific-Arena-Cove-Stereo.mp4`, and `Extra/Sony-RX100V-Flower.ARW` — but intentionally omits `Media/Sony-a7IV.ARW` (40.7 MB, fetched separately by `Scripts/fetch-samples.sh`). Any persisted library from a developer build or script test that touched `Samples/Media/Sony-a7IV.ARW` therefore shows it permanently as missing when opening the packaged `.app`.
3. **No Dismiss / Forget control:** `MediaPanel.swift:205-216` only offers `Relink` (`workspace.relink(url)`). Once an entry lands in `missingFiles`, there is no UI or CLI way to drop/forget a stale missing item.

Required fixes:
1. **Auto-rebind relocated sample & bundle paths in `loadLibrary()`:**
   - Index available bundled sample files (`Bundle.main.resourceURL/Samples/(Media|Extra)`) before resolving missing library paths in `WorkspaceLibrary.swift`.
   - When a missing path ends in `.../Contents/Resources/Samples/<subpath>` or `.../Samples/(Media|Extra)/<filename>` (a known Lutty sample path), first try matching it by relative subpath / filename against the active app’s bundled `Samples/` (and optional `--samples` folder), relinking its edits, moments, marks, and history silently before populating `missingFiles`.
2. **Handle unbundled `Sony-a7IV.ARW` cleanly:**
   - When a missing entry points to `*/Samples/Media/Sony-a7IV.ARW` and `Sony-a7IV.ARW` is not bundled in the running `.app` (nor present at a user-chosen folder), check whether the saved record is unmodified/sample-default vs user-edited:
     - If unmodified sample state (or if another bundled sample replaced it per owner preference), prune the stale unbundled sample entry cleanly instead of alerting the user to a missing developer fixture.
     - Additionally, align sample defaults, tutorials, and dev probes cleanly around the bundled sample set (`Sony-RX100V-Flower.ARW`, `Lavender-Rec709.mp4`, `Lavender-SLog3-Cine-Derived.mp4`, etc.) or optionally allow `Sony-a7IV.ARW` to resolve against a local repo/dev checkout path if present — preventing clean release installs from ever creating a phantom `Sony-a7IV.ARW` entry in `LibrarySnapshot`.
3. **Add Dismiss / Remove & Clear Missing in UI & CLI:**
   - In `MediaPanel.swift:205-216` (`Missing Media`), add a compact per-item **Remove** (`xmark`) `LuttyIconButton` beside **Relink** (`link`), plus a **Clear All** / **Dismiss** button in the section when `missingFiles.count > 1` (removing the orphaned snapshot entries via an undoable or confirmed action so stale files never linger forever).
   - Add `lutty-cli media missing list`, `lutty-cli media missing relink <missing> <replacement>`, and `lutty-cli media missing dismiss <path|--all>` to match UI actions.

---

## Implementation

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/WorkspaceView.swift` | Move `HistoryBar` popover trigger (`"History"`) and `BackgroundJobsButton` trigger (`"Jobs"`) into `StatusLine` alongside new first item `"Reset Edits"` (`id: "reset-edits"`); remove History/Jobs block from `NavigationRail`. |
| `Sources/LuttyApp/HistoryBar.swift` | Expose a reusable status-bar `HistoryStatusItem` / `History` popover (keeping Undo/Redo buttons, scope picker, step list, and Unify reel mode); retire bottom-rail arrow chrome. |
| `Sources/LuttyApp/BackgroundJobsTray.swift` | Expose a status-bar `JobsStatusItem` (`"Jobs"`) opening the jobs tray popover anchored `.top` with active badge/count note. |
| `Sources/LuttyApp/MediaPanel.swift` | Remove duplicate `Reset Edits` button in `Library` toolbar; add per-item Remove (`xmark`) and Clear Missing controls in `Missing Media`. |
| `Sources/LuttyApp/CullInspectorControls.swift` | Replace `Text("Browse")` / `Text("Cull")` segmented `Picker` with icon-based Lutty segmented control (`LuttySegments` or themed icon toggle). |
| `Sources/LuttyApp/WorkspaceLoading.swift`, `WorkspaceLibrary.swift` | Pass resolved sample folder into `loadLibrary()`; auto-rebind relocated `*/Contents/Resources/Samples/*` and sample paths; prune stale unmodified `Sony-a7IV.ARW` dev sample records; add `dismissMissingFile(_:)` / `clearMissingFiles()`. |
| `Sources/LuttyCore/Shortcuts.swift`, `TutorialGuide.swift` | Update History/Jobs/Reset Edits tutorial targets if pointing to the rail; confirm `.resetEdits` & `.toggleCullMode` shortcuts work identically. |
| `Sources/LuttyCLI/UIActions.swift`, `AdditionalCommands.swift` | Support `ui action history|jobs|reset-edits` parity and `media missing list|relink|dismiss`. |

---

## CLI contract

```sh
lutty-cli --workspace "$session" media missing list
lutty-cli --workspace "$session" media missing relink /old/path.mov /new/path.mov
lutty-cli --workspace "$session" media missing dismiss --all
lutty-cli ui action reset-edits
lutty-cli ui screenshot "$scratch/status-tray.png" --app dist/Lutty.app --page media
```

---

## Verification

- **Unit tests (`WorkspaceLibraryTests`, `.timeLimit`):**
  - Library snapshot containing stale `/Applications/OldLutty.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4` and `.../Lavender-SLog3-Cine-Derived.mp4` paths auto-rebinds to a temp bundle’s `Samples/Extra/` directory with `missingFiles == []` and preserves saved edits & moments.
  - Unmodified stale `*/Samples/Media/Sony-a7IV.ARW` entry when `Sony-a7IV.ARW` is absent prunes cleanly (`missingFiles == []`); genuine missing user files still appear in `missingFiles` and can be dismissed.
  - `dismissMissingFile` / `clearMissingFiles` updates `missingFiles` and persists cleanly in `LibrarySnapshot`.
- **UI & layout checks:**
  - Verify `StatusLine` item order (`Reset Edits`, `Reset UI`, `History`, `Jobs`, `Timeline`, `Media`) across narrow (960 pt) and wide (1440 pt) windows without clipping; verify `Reset Edits` enables/disables properly with selection and Undo restores edits.
  - Verify `NavigationRail` height & icon alignment remain constant when jobs run or undo history grows.
  - Verify `CullModeSwitch` renders crisp icons in dark theme matching `LuttySegments`, switches between Browse and Cull on click and `⌥C`, and passes `Scripts/test_section_inventory.py`.
- **CLI parity:** Run `Scripts/test_cli.py` scenarios for `media missing` and `ui action` checks plus `ui screenshot` inspection on Media and Editing tabs.

---

## Stages

1. **Missing Media fixes (App + Core + CLI):** Sample path auto-rebind in `loadLibrary()`, stale `Sony-a7IV.ARW` handling, Dismiss/Clear UI in `MediaPanel.swift`, CLI `media missing` commands, and unit tests.
2. **Media Browse/Cull icon switcher:** Update `CullModeSwitch` in `CullInspectorControls.swift` to Lutty icon chrome and verify accessibility + section inventory.
3. **Lower-left status tray consolidation:** Move `Reset Edits` (first), `History`, and `Jobs` into `StatusLine` in `WorkspaceView.swift`, remove rail/Media duplicates, update tutorial targets & CLI actions.

Size: **S–M**.

---

## Not in scope

- Redesigning the internal Edit History panel list model or Background Jobs task queue scheduler.
- Automatically scanning arbitrary user external hard drives on startup (beyond macOS security-scoped/minimal bookmark resolution + bundled `Samples/` matching).

---

## Risks and open questions

1. **Window minimum width on 11-inch / narrow windows:** Adding `Reset Edits`, `History`, and `Jobs` beside `Reset UI`, `Timeline`, and `Media` adds ~220 pt to the left cluster of `StatusLine`. Keep concise labels (`Reset Edits`, `Reset UI`, `History`, `Jobs`, `Timeline`, `Media`), compact icon-only fallback or tight spacing at narrow window widths (`< 980 pt`) so right-aligned status text never vanishes, and test at the minimum supported window size.
2. **Undo/Redo one-click ergonomics without rail arrows:** Some users click the old Undo/Redo arrows directly instead of opening a popover. Keep `History` opening the popover on click *and* optionally show subtle secondary click / inline `↩︎ ↪︎` mini-buttons or keep `⌘Z` / `⇧⌘Z` + Edit menu prominently documented in the tooltip; confirm exact compact look during Plan 97 / hands-on screenshot review.
3. **Shipping `Sony-a7IV.ARW` vs excluding it from default app samples:** Because `Sony-a7IV.ARW` is 40.7 MB, release builds deliberately ship `Sony-RX100V-Flower.ARW` (20.7 MB) instead. Auto-pruning unmodified missing `Samples/Media/Sony-a7IV.ARW` entries plus checking `LibraryStore` migration guarantees existing users see zero phantom missing-media alerts on upgrade.
