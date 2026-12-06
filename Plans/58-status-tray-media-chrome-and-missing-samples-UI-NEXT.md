# Status Tray, Media Chrome and Missing Media Fixes

Consolidate **Reset Edits**, **History**, and **Jobs** into the lower-left status tray using `Reset UI`’s clean status-item look, switch the Media inspector’s **Browse | Cull** selector from standard UI buttons to Lutty icons, and fix the three persistent **Missing Media** errors (`Sony-a7IV.ARW`, `Lavender-Rec709.mp4`, `Lavender-SLog3-Cine-Derived.mp4`).

Owner feedback, 5 December 2026 (hands-on testing of `v0.8.0`). Initial plan implemented and verified headlessly on `ws2/f-ui-inspector-gen` (hands-on GUI checks open in [Open issues](../OPEN_ISSUES.md#plan-58--wave-2b-workstream-f2-5-dec-2026)). **Extended** — UX overhaul from the UX review of `v0.10.0` (228), approved 6 Dec 2026 (see [UX overhaul](#ux-overhaul-v0100-review-6-dec-2026) below, which revises §1’s single full-width status bar into the split preview tray and info area). Builds on [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [plan 65](65-ux-foundations-UI-NEXT.md), [plan 51](51-batch-culling-NEXT.md), [WorkspaceView.swift](../Sources/LuttyApp/WorkspaceView.swift), [HistoryBar.swift](../Sources/LuttyApp/HistoryBar.swift), [BackgroundJobsTray.swift](../Sources/LuttyApp/BackgroundJobsTray.swift), [CullInspectorControls.swift](../Sources/LuttyApp/CullInspectorControls.swift) and [WorkspaceLibrary.swift](../Sources/LuttyApp/WorkspaceLibrary.swift).

## Why

1. **Right rail clutter vs status tray discoverability.** Today `HistoryBar` (with Undo, Redo, and Reset Edits) and `BackgroundJobsButton` sit stacked at the bottom of the right-hand `NavigationRail` ([WorkspaceView.swift:312-326](../Sources/LuttyApp/WorkspaceView.swift#L312-L326)), `Reset Edits` is duplicated as an icon button inside `MediaPanel.swift:86`, and `StatusLine` ([WorkspaceView.swift:424-508](../Sources/LuttyApp/WorkspaceView.swift#L424-L508)) starts with `Reset UI`. Putting `Reset Edits`, `Reset UI`, `History`, and `Jobs` together on the lower-left status bar makes them immediately visible, consistent, and frees the rail to hold tab navigation only.
2. **Mismatched Browse | Cull control.** `CullModeSwitch` ([CullInspectorControls.swift:5-23](../Sources/LuttyApp/CullInspectorControls.swift#L5-L23)) uses a stock macOS `.segmented` `Picker` with text labels (`Text("Browse")`, `Text("Cull")`), which stands out as generic UI chrome next to Lutty’s icon-based `LuttySegments` (as used for `MediaKind` at [MediaPanel.swift:107](../Sources/LuttyApp/MediaPanel.swift#L107)) and `LuttyIconButton`.
3. **Persistent Missing Media for bundled/sample files.** Launching packaged Lutty builds after upgrades or prior dev sessions shows `Missing Media (3)` for `Sony-a7IV.ARW`, `Lavender-Rec709.mp4`, and `Lavender-SLog3-Cine-Derived.mp4` with no auto-rebind and no way to dismiss stale entries.

---

## Experience

### 1. Lower-left status tray consolidation

> **Revised by UX overhaul (6 Dec 2026):** Moving `History`, `Jobs`, and `Reset Edits` out of `NavigationRail` and `MediaPanel`, and adopting `StatusItem`’s unified look, stay in place. The single full-width bar, its item order, the adjacent `Reset Edits` / `Reset UI` placement and label, and the right-aligned free-form status/file-count area below are **superseded** by [UX-131](#ux-131--split-the-status-bar-a-preview-tray-that-ends-at-the-previews-edge), [UX-132](#ux-132--the-info-area-a-state-tray-under-the-inspector), and [UX-021](#ux-021--separate-revert-edits-from-reset-ui). See the [exact supersession table](#what-this-supersedes-from-1-lower-left-status-tray-consolidation) below.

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

> **Revised by `O-15` (6 Dec 2026):** Implemented as icon-only segments here; subsequently revised by `UX-092` in [plan 67](67-media-library-and-culling-UI-NEXT.md) to show short visible titles (**Browse** | **Cull**) alongside the Lutty segmented look (`UXP-11`, [plan 65](65-ux-foundations-UI-NEXT.md)).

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

1. **Window minimum width on 11-inch / narrow windows:** *(Superseded and resolved by [UX-131](#ux-131--split-the-status-bar-a-preview-tray-that-ends-at-the-previews-edge) and [UX-132](#ux-132--the-info-area-a-state-tray-under-the-inspector) below — splitting into preview tray and info area plus deterministic compact/priority drop rules keeps both trays legible down to minimum window width.)* Adding `Reset Edits`, `History`, and `Jobs` beside `Reset UI`, `Timeline`, and `Media` adds ~220 pt to the left cluster of `StatusLine`. Keep concise labels (`Reset Edits`, `Reset UI`, `History`, `Jobs`, `Timeline`, `Media`), compact icon-only fallback or tight spacing at narrow window widths (`< 980 pt`) so right-aligned status text never vanishes, and test at the minimum supported window size.
2. **Undo/Redo one-click ergonomics without rail arrows:** *(Resolved by [UX-131](#ux-131--split-the-status-bar-a-preview-tray-that-ends-at-the-previews-edge) below — Undo and Redo sit in the middle of the preview tray beside the live last-command read-out.)* Some users click the old Undo/Redo arrows directly instead of opening a popover. Keep `History` opening the popover on click *and* optionally show subtle secondary click / inline `↩︎ ↪︎` mini-buttons or keep `⌘Z` / `⇧⌘Z` + Edit menu prominently documented in the tooltip; confirm exact compact look during [plan 97](97-ui-polish-pass-LATER.md) / hands-on screenshot review.
3. **Shipping `Sony-a7IV.ARW` vs excluding it from default app samples:** Because `Sony-a7IV.ARW` is 40.7 MB, release builds deliberately ship `Sony-RX100V-Flower.ARW` (20.7 MB) instead. Auto-pruning unmodified missing `Samples/Media/Sony-a7IV.ARW` entries plus checking `LibraryStore` migration guarantees existing users see zero phantom missing-media alerts on upgrade.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

Status: **Proposed** — from the UX review of `v0.10.0` (228), approved 6 Dec 2026.

### Why

The `v0.10.0` UI tour (reports `A-shell`, `C-preview`, `K-language-menus`, `L-complex-state`) and owner review identified five linked problems in the single full-width status bar and the Jobs experience:

1. **A single bar tries to be both toolbar and readout, and drifts across columns.** After commit `146323e` moved the action cluster to the far right (`Reset Edits · Reset UI · Jobs · History · Undo · Redo`), actions that operate on the preview and timeline sit underneath the inspector while the centre zone is either completely blank (`01_media_browse`, `02_picture_clip`, `06_audio`, `09_export`) or stuck showing a stale tool hint from an earlier tab (`"Retouch: drag across blemishes…"` still visible on Text, `07_text`, `A-shell-08`, `L-09`), or generic library trivia (`"6 media files · 2 imported styles"`, `02_picture_still`, `A-shell-12`).
2. **Destructive and harmless resets still sit side by side under near-identical icons.** `Reset Edits` (`arrow.uturn.backward.circle`) and `Reset UI` (`arrow.counterclockwise`) sit immediately adjacent at `WorkspaceView.swift:534-544` (`A-shell-09`, `K-09`). One wipes colour/crop/retouch edits on the current file; the other restores hidden chrome. Putting them next to each other with near-identical counter-clockwise icons invites misclicks, and `"Reset"` is overloaded across both.
3. **Critical state has no permanent home.** Users editing a clip cannot glance at the chrome and confirm which file is open, its colour space or resolution, what edits are active, how many items are selected or filtered, or whether a mode/Automation recording is live (`A-shell-04`, `A-shell-12`, `C-preview-11`, `L-01`, `L-03`, `L-12`). Worse, `WorkspaceView.swift:70` explicitly suppresses the filename (`workspace.status == workspace.selection?.lastPathComponent ? "" : workspace.status`), leaving the centre empty on the main editing screens. Meanwhile, `AutomationRecordingBadge` (`WorkspaceView.swift:59-62`) renders as a separate full-width strip above the status bar rather than inside a consistent mode slot.
4. **Undo/Redo sit far from the canvas and lack immediate feedback.** Undo and Redo are tucked at the far right edge (`WorkspaceView.swift:555-560`), with no visible confirmation of what the last committed action was (`"Split at 0:02.4"`, `"Applied Teal & Amber"`) without opening History (`UX-131`, `L-03`).
5. **Background Jobs cannot be paused, inspected for why they are waiting, or traced back to where they started, and long runs give no off-window signal.** Thermal / Low Power Mode / playback pauses in `AnalysisScheduler` (`AnalysisScheduler.swift:216`) are invisible; `BackgroundJobsTray.swift` lacks Pause/Resume/Run Now and only routes back to Models (`openModels`) or a coarse tab switch (`openJobTarget`), with no Dock progress bar or completion notification for multi-minute exports or model downloads (`UX-208`, `UX-254`, `UX-285`).

### Patterns applied

This overhaul implements and conforms to the shared patterns defined in [plan 65 (`65-ux-foundations-UI-NEXT.md`)](65-ux-foundations-UI-NEXT.md):

- **UXP-3 Scope clarity** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — the info area’s Scope slot uses the canonical scope phrases (`Current file`, `Selected files (n)`, `Shown files (x of y)`, `Picked files (n)`, `Whole folder`) and surfaces active filters with a one-click `Clear Filters` trigger.
- **UXP-4 Mode bar** ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — the info area’s Mode slot mirrors whichever canvas mode bar is active (`Crop`, `Retouch`, `Split`, `Mask`, `Text`, `Compare`) alongside the Automation recording badge (`Record Steps`), so modes never leak across tabs.
- **UXP-5 Selection & context coherence** ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) — nothing persists in either tray across a tab or file switch unless it is still true; Identity and Applied update immediately with the selected file and never show stale tool hints.
- **UXP-6 Status & feedback** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — splits the bottom chrome into the **preview tray** (controls + live last-command read-out) and the **info area** (five fixed state slots + lowest-precedence version), plus Jobs pause/resume/source-jump and Dock/notification progress.
- **UXP-7 Destructive safety** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — separates **Revert Edits** from **Reset UI** with `Jobs` and `History` in between, gives them distinct icons and clear names, and confirms non-destructive reverts with `"Reverted edits on <file> — Undo restores"`.
- **UXP-9 Plain-language errors & recovery** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — paused jobs explain *why* they wait (`Low Power Mode`, `Mac is warm`, `playing`) with direct `Run Now` / `Pause` / `Resume` / `Cancel` buttons; recovery messages sit inside the info area with an actionable link.
- **UXP-11 Explicit labels over bare icons** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — `StatusItem` keeps visible labels at standard widths (`≥ 940 pt`), and `O-15` revises §2’s `Browse | Cull` control in [plan 67](67-media-library-and-culling-UI-NEXT.md) to show titled segments.

### Decisions applied

All settled decisions from TRIAGE §7 and the brief that govern this plan:

- **`OA-1` (Preview tray layout; overrides TRIAGE §7’s earlier Reset-UI-on-left bullet):** The preview tray ends at the preview column’s inner edge. **Left:** `Timeline` and `Media` toggles. **Middle:** `Undo` / `Redo` and the live **last-command read-out** (`"Split at 0:02.4"`, `"Applied Teal & Amber"`). **Right:** `Reset UI · Jobs · History · Revert Edits`. (`Reset UI` and `Revert Edits` stay on the right cluster, separated by `Jobs` and `History` rather than moving `Reset UI` to the left.)
- **`OA-2` (Inspector hidden / Expand Preview behaviour):** When the inspector is hidden, the info area folds into the preview tray (condensed `Identity · Mode` in the middle alongside or trading space with the last-command read-out) and a **Show Inspector** toggle joins `Timeline` and `Media` on the left of the preview tray so the user always has an on-canvas way back.
- **`OA-4` (Left/right workspace bias & tray alignment; coordinates with [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md#ux-134--left-biased-or-right-biased-workspace-layout)):** Each bottom tray belongs to its column: in right-bias mode (default), the preview tray sits on the left under the preview and the info area sits on the right under the inspector and rail; in left-bias mode (`appearance.layout.side = left`), the columns swap so the info area sits on the left under the rail and inspector and the preview tray sits on the right under the preview. Inside the preview tray itself, **Left / Middle / Right order does not mirror** (`Timeline · Media` stay left, `Undo · Redo + last command` stay middle, `Reset UI · Jobs · History · Revert Edits` stay right).
- **`O-1` & `O-10` (Layout vocabulary & reset):** `Reset UI` tooltip reflects `O-1` (first-visit starting section) and `O-10` canonical names (`Preview`, `Inspector`, `Timeline`, `Media Strip`, `Expand Preview`).
- **`O-12` (British spelling & `UX-001` glossary):** Use **Revert Edits** (keeping `"Reset Edits"` as a palette/help synonym and keeping CLI `reset-edits` & `lutty.status.reset-edits`), **Record Steps** for Automation recording, **Shot**, **Inspector**, **Colour**, **Normalise**, **Licences**.
- **`O-15` (Browse | Cull labels):** Recorded as a forward pointer in §2 above; executed in [plan 67](67-media-library-and-culling-UI-NEXT.md) (`UX-092`).
- **`O-18` (Inline jobs & per-job feedback):** Jobs tray rows (`UX-208`, `UX-285`) pair with inline section progress/pause rows (`UX-200` in [plan 65](65-ux-foundations-UI-NEXT.md)) and off-window Dock/notification reporting (`UX-254`).

### What this supersedes from §1 ("Lower-left status tray consolidation")

| Plan 58 §1 element (original / `146323e`) | Status | Replacement |
|---|---|---|
| Moving `History` & `Jobs` out of `NavigationRail` (`WorkspaceView.swift:312-326`) and removing duplicate `Reset Edits` in `MediaPanel.swift:86-89` | **Preserved** | Stays completed as recorded. |
| `StatusItem` visual token (`WorkspaceView.swift:583-600`: 12 pt glyph in 18 pt column, medium title, muted note, `.buttonStyle(.plain)`, Option tooltip, `lutty.status.*` IDs) | **Preserved** | Shared by all preview-tray items and compact info-area action chips. |
| Single full-width `StatusLine` spanning preview + inspector + rail (`WorkspaceView.swift:68-108`) | **Superseded** | Split at the preview/inspector divider into **Preview tray** (`UX-131`, under preview) and **Info area** (`UX-132`, under inspector + rail). Both swap columns with `appearance.layout.side` ([plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) `UX-134`, `OA-4`). |
| §1 item order (`Reset Edits · Reset UI · History · Jobs · Timeline · Media`) and `146323e` 3-zone order (`Timeline · Media` \| centre text \| `Reset Edits · Reset UI · Jobs · History · Undo · Redo`) | **Superseded** | Preview tray (`UX-131`, `OA-1`): **Left** `Timeline · Media` (+ `Show Inspector` when inspector is hidden, `OA-2`); **Middle** `Undo · Redo` + live **last-command read-out**; **Right** `Reset UI · Jobs · History · Revert Edits`. |
| Adjacent `Reset Edits` + `Reset UI` with near-identical icons and `"Reset Edits"` visible label (`WorkspaceView.swift:534-544`) | **Superseded** | Separated by `Jobs` and `History` (`UX-021`, `OA-1`); visible label renamed to **Revert Edits** (`UXP-7`, `UX-001`); distinct glyphs; dynamic `Reset UI` tooltip listing currently hidden regions; `Revert Edits` tooltip naming the current file and `⌘Z`. |
| `"Media · 6 files"` count note on the Media toggle, right-aligned free-form `workspace.status` / `"6 media files · 2 imported styles"`, and standalone full-width `AutomationRecordingBadge` (`WorkspaceView.swift:59-62, 70`) | **Superseded** | Library count moves to `Media › Library` header ([plan 67](67-media-library-and-culling-UI-NEXT.md)) and imported styles count moves to `Styles` ([plan 34](34-brush-layers-adjustments-UI-NEXT.md)). State moves into the **Info area**’s 5 fixed slots (`Identity`, `Scope`, `Applied`, `Mode` including Automation recording badge, `Progress`) + lowest-precedence version (`UX-132`, `UX-209`). Tool hints never appear in either tray. |
| Risks & Open Questions #1 (narrow-window clipping) and #2 (Undo/Redo ergonomics) | **Superseded / resolved** | Resolved by `UX-131`’s middle-zone Undo/Redo + deterministic width tiers (`< 940 pt`) and `UX-132`’s slot precedence + `OA-2` folded Expand Preview state. |
| §2 icon-only `Browse | Cull` segments (`CullInspectorControls.swift`) | **Revised in Plan 67** | Titled `Browse | Cull` Lutty segments (`O-15`, `UX-092` in [plan 67](67-media-library-and-culling-UI-NEXT.md)). |
| §3 Missing Media fixes (`WorkspaceLoading.swift`, `WorkspaceLibrary.swift`, `MediaPanel.swift:205-216`, `lutty-cli media missing`) | **Preserved** | Stays completed as recorded; hands-on GUI checks retained in the checklist below. |

### Layout sketch: Preview tray and Info area

#### 1. Right-bias layout (default: `appearance.layout.side = right`)

```text
┌──────────────────────────────────────────────────────────────────────┬───────────────────────────────┬────┐
│                                                                      │                               │ R  │
│                           Preview / Canvas                           │           Inspector           │ a  │
│                          ( + Timeline / Media Strip )                │        (scrolls freely)       │ i  │
│                                                                      │                               │ l  │
├──────────────────────────────────────────────────────────────────────┼───────────────────────────────┴────┤
│ PREVIEW TRAY (ends at preview's right edge)                          │ INFO AREA (under inspector + rail) │
│ [👁 Timeline] [👁 Media]  [↩ Undo][↪ Redo] Split at 0:02.4  [⊞ Reset UI][⚙ Jobs · 1][⏱ History][↺ Revert Edits] │ Lavender · Rec.709 ● · 0:08 · 4K · Look+2 · ● Rec · v0.10.0 │
└──────────────────────────────────────────────────────────────────────┴────────────────────────────────────┘
  ▲ Left                      ▲ Middle                                   ▲ Right                        ▲ Fixed slots (Identity · Scope · Applied · Mode · Progress · Version)
```

*(Note: on wide viewports the preview tray’s three zones sit cleanly on one single-line bar aligned with the preview column; the info area sits cleanly to its right under the inspector + rail, separated by the vertical column divider.)*

#### 2. Left-bias layout (`appearance.layout.side = left`, coordinated with Plan 57 `UX-134`)

```text
┌────┬───────────────────────────────┬──────────────────────────────────────────────────────────────────────┐
│ ◯◯◯│ (rail starts below traffic    │                                                                      │
│ R  │  lights)                      │                           Preview / Canvas                           │
│ a  │           Inspector           │                          ( + Timeline / Media Strip )                │
│ i  │        (scrolls freely)       │                                                                      │
│ l  │                               │                                                                      │
├────┴───────────────────────────────┼──────────────────────────────────────────────────────────────────────┤
│ INFO AREA (under rail + inspector) │ PREVIEW TRAY (ends at preview's left edge; internal order unchanged) │
│ Lavender · Rec.709 ● · 0:08 · 4K · Look+2 · v0.10.0 │ [👁 Timeline] [👁 Media]  [↩ Undo][↪ Redo] Applied Teal & Amber  [⊞ Reset UI][⚙ Jobs][⏱ History][↺ Revert Edits] │
└────────────────────────────────────┴──────────────────────────────────────────────────────────────────────┘
  ▲ Fixed slots under inspector+rail   ▲ Left                      ▲ Middle                                     ▲ Right
```

#### 3. Inspector hidden / Expand Preview (`OA-2`, applies to both right-bias and left-bias)

```text
┌──────────────────────────────────────────────────────────────────────────────────────────────────────┬────┐
│                                                                                                      │ R  │
│                                       Expanded Preview / Canvas                                      │ a  │
│                                                                                                      │ i  │
├──────────────────────────────────────────────────────────────────────────────────────────────────────┴────┤
│ PREVIEW TRAY (spans preview; info area folds in + Show Inspector joins left toggles)                      │
│ [👁 Timeline][👁 Media][◫ Show Inspector]  [↩][↪] Split at 0:02.4 · Lavender · ● Rec  [⊞ Reset UI][⚙ Jobs][⏱ History][↺ Revert Edits] │
└───────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Popovers (`History`, `Jobs`) open `.top` above the preview tray and nudge inward toward the preview centre so they never clip at either window edge in right-bias or left-bias layouts.

---

### Items

#### UX-021 — Separate Revert Edits from Reset UI

- **Sources:** `A-shell-09`, `K-09`, `OPEN_ISSUES#ui-foundation-review`, `plan57-item5`, `plan58-§1`, `OA-1`
- **Pattern:** `UXP-7` Destructive safety ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)), `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)), `UX-001` Glossary
- **Severity & effort:** Major · S
- **Experience change:**
  - **Separate on the right cluster (`OA-1`):** Within the preview tray’s right cluster (`UX-131`), order the four items as **`Reset UI · Jobs · History · Revert Edits`**. `Jobs` and `History` sit physically between the harmless layout reset and the edit-reverting action so a quick click on `Reset UI` can never accidentally wipe edits.
  - **Rename the visible label to `Revert Edits`:** Rename the status-bar button title (and Edit menu item label per `UX-001`) from `Reset Edits` to **`Revert Edits`** so `"Reset"` is not overloaded across two unrelated actions (`K-09`). Keep `"Reset Edits"` as a Command Palette search synonym so existing habits still find it.
  - **Distinct icons:** Give `Reset UI` a layout-restore glyph (`rectangle.3.group` or `macwindow.on.rectangle` / `arrow.counterclockwise.icloud`-free layout symbol, e.g. `rectangle.dashed.and.paperclip`-free clean `uiwindow.split.2x1` / `square.split.2x1`) so it is visually unmistakable from `Revert Edits`, which keeps `arrow.uturn.backward.circle`.
  - **Specific tooltips:**
    - `Reset UI` tooltip lists what is currently hidden or collapsed (e.g., `"Shows Timeline, Media Strip, and Inspector; restores starting sections (O-1). Does not change your edits."`, updating `Workspace.resetUIDetail`).
    - `Revert Edits` tooltip names the current file and reassures undoability: `"Revert edits on <filename> to its original look. Undo (⌘Z) restores them."` Disabled and dimmed when no file is selected or when the selected file has no edits to revert (or clearly indicates `"No edits to revert"` in tooltip).
  - **Undo confirmation:** Triggering `Revert Edits` writes `"Reverted edits on <filename> — Undo restores"` into the preview tray’s last-command read-out (`UX-131`). Triggering `Reset UI` writes `"Layout reset"` (a transient feedback message, not an undoable edit).
- **Code anchors:**
  - `Sources/LuttyApp/WorkspaceView.swift` (`StatusLine`, lines 534–544 — item order, labels, icons, tooltips)
  - `Sources/LuttyApp/WorkspaceResetUI.swift` (`Workspace.resetUIDetail`, lines 12–14 — dynamic hidden-region description)
  - `Sources/LuttyApp/LuttyApp.swift` (`Edit` menu `Reset Edits` → `Revert Edits`, lines 72–74)
  - `Sources/LuttyApp/CommandPalette.swift` (keep `"Reset Edits"` synonym mapped to `Revert Edits`)
  - `Sources/LuttyCore/Shortcuts.swift` (`ShortcutAction.resetEdits`, `ShortcutAction.resetUI` — keep raw IDs stable)
- **CLI, Automation & undo:**
  - `Revert Edits` remains undoable (`⌘Z`), recorded by Automation when recording, and available via `lutty-cli ui action reset-edits` (keep `reset-edits` working as the stable CLI verb and accessibility identifier `lutty.status.reset-edits`; optionally accept `revert-edits` as an alias).
  - `Reset UI` stays outside undo and outside Automation (`lutty-cli ui action reset-ui`, `lutty.status.reset-ui`).
- **Acceptance checks:**
  - Preview tray right cluster reads `Reset UI`, `Jobs`, `History`, `Revert Edits` in that exact order.
  - `Reset UI` and `Revert Edits` use distinct SF Symbols and never sit adjacent.
  - Hovering `Reset UI` while Timeline or Inspector is hidden names those hidden regions; clicking it leaves file edits untouched.
  - Clicking `Revert Edits` reverts edits on the selected file, prints `"Reverted edits on <filename> — Undo restores"` in the preview tray read-out, and pressing `⌘Z` restores the edits completely.

---

#### UX-131 — Split the status bar: a preview tray that ends at the preview's edge

- **Sources:** Owner addition 1, `OA-1`, `OA-2`, `OA-4`, `A-shell-06`, `A-shell-08`, `A-shell-09`, `L-03`, `L-09`, `C-preview-04`, `D-picture-07`, `D-picture-12`, `plan58-§1`
- **Pattern:** `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)), `UXP-7` Destructive safety ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar))
- **Severity & effort:** Major · M
- **Experience change:**
  - **Structural split:** Replace the single window-wide `StatusLine` at `WorkspaceView.swift:68-108` with two sibling bottom trays aligned strictly to the workspace columns:
    1. **`PreviewTray`** directly under the preview column (width matches the preview/canvas pane exactly, ending at the vertical divider between preview and inspector).
    2. **`InfoTray`** (`UX-132`) directly under the inspector + navigation rail column.
    When `appearance.layout.side` switches between `right` (default) and `left` ([plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md) `UX-134`, `OA-4`), `PreviewTray` and `InfoTray` swap columns with the preview and inspector, while **the internal Left / Middle / Right order inside `PreviewTray` stays fixed** (never mirrored).
  - **Three zones inside `PreviewTray` (`OA-1`):**
    1. **Left — Canvas toggles:** `Timeline` (clip/reel tabs only, or disabled with clear tooltip on stills) and `Media` (toggling the Media Strip without the old `"6 files"` count note — library count moves to Media per `UX-132`). When the inspector is hidden (Expand Preview, `OA-2`), a third toggle **`Show Inspector`** appears immediately after `Media` so the user can always bring the inspector back from the tray.
    2. **Middle — Undo/Redo + live last-command read-out:** Compact `Undo` (`↩`) and `Redo` (`↪`) buttons from `HistoryUndoRedoStatusItems` (`HistoryBar.swift:415-448`), followed immediately by a single-line **last-command read-out** showing the most recent committed action or undo/redo step (for example: `"Split at 0:02.4"`, `"Applied Teal & Amber"`, `"Undid: Split at 0:02.4"`, `"Reverted edits on Lavender — Undo restores"`).
       - Follows the active undo document (`workspace.historyDocument`: edits, Unify reel, Composite, Capture Layout Studio, or pending Auto Frame).
       - Blank when nothing has been committed yet in the current context; updates immediately on every edit, undo, redo, or revert.
       - Never shows static tool instructions (`"Retouch: drag across blemishes…"` belongs in the tool’s own mode bar, `UXP-4`, never here) and never shows library counts or generic `"Ready"` filler.
    3. **Right — Workspace actions:** `Reset UI · Jobs · History · Revert Edits` in that fixed order (`UX-021`, `OA-1`). `History` and `Jobs` popovers open `.top` above the preview tray and nudge toward the preview centre so they never clip off the left or right window edge.
  - **Responsive width tiers (measured on `PreviewTray` width, not total window width):**
    - Wide (`≥ 760 pt` preview tray width, e.g. 1280–1440 pt window): full labels on all items + Undo/Redo titles + full last-command read-out.
    - Medium (`600–759 pt` preview tray width): last-command read-out middle-truncates first; `Jobs` note shortens (`"1"` instead of `"1 active"`).
    - Compact (`< 600 pt` preview tray width, e.g. 960 pt window): Undo/Redo switch to icon-only (`showsTitle: false`) while keeping tooltips and accessibility labels; spacing tightens (`8 pt`); `Timeline`, `Media`, `Reset UI`, `Jobs`, `History`, `Revert Edits` remain clickable without clipping or overlapping.
  - **Full screen:** Both trays hide cleanly in full-screen presentation (`!regions.showsRail`), matching current behaviour.
- **Code anchors:**
  - `Sources/LuttyApp/WorkspaceView.swift` (`WorkspaceView.body`, lines 59–108; `StatusLine`, lines 466–577; `StatusItem`, lines 583–605)
  - `Sources/LuttyApp/HistoryBar.swift` (`HistoryStatusItem`, `HistoryUndoRedoStatusItems`, lines 332–448 — add `lastCommandSummary` read-out driven by `EditHistory`, `UnifyWorkspace`, `CompositeWorkspace`, `RecordWorkspace`)
  - `Sources/LuttyApp/WorkspaceLayout.swift` / `Sources/LuttyCore/PreviewLayout.swift` (`WorkspaceRegions`, `statusToggles(for:)`, adding `Show Inspector` toggle when `!regions.showsInspector`)
  - `Sources/LuttyApp/AutomationPanel.swift` (`AutomationRecordingBadge`, line 730 — moved out of `WorkspaceView.swift:59-62` into `InfoTray` Mode slot in `UX-132`)
  - `Sources/LuttyCore/TutorialGuide.swift` (verify `TutorialTarget` anchors for History, Jobs, Reset UI, Revert Edits, Timeline, Media still resolve inside `PreviewTray`)
- **CLI, Automation & undo:**
  - `lutty-cli view layout` reports `statusTrays: "split"` alongside `side: "right" | "left"` (coordinating with Plan 57 `UX-134`) and `inspectorShown: true | false`.
  - Keep all `lutty.status.*` accessibility identifiers stable (`lutty.status.timeline`, `lutty.status.media`, `lutty.status.inspector`, `lutty.status.undo`, `lutty.status.redo`, `lutty.status.last-command`, `lutty.status.reset-ui`, `lutty.status.jobs`, `lutty.status.history`, `lutty.status.reset-edits`).
  - Preview-tray toggles (`Timeline`, `Media`, `Show Inspector`) and `Reset UI` remain outside undo and Automation; `Undo`, `Redo`, and `Revert Edits` stay wired through `workspace.performHistory(_:)` and `workspace.resetCurrentEdits`.
- **Acceptance checks:**
  - At 1440×900 and 960×640, `PreviewTray`’s inner edge aligns within 1 pt of the vertical divider between preview and inspector in both right-bias and left-bias modes.
  - Left / Middle / Right order matches `OA-1` in both right-bias and left-bias modes (does not mirror).
  - Committing any edit, split, look, undo, redo, or revert updates the middle last-command read-out immediately across Picture, Unify, Audio/Text, Composite, and Capture Layout Studio.
  - Switching tabs never leaves a tool instruction from another tab in the tray.
  - Hiding the inspector (`Expand Preview`) reveals `Show Inspector` on the left of `PreviewTray` and folds essential state from `InfoTray` into the middle zone (`OA-2`).

---

#### UX-132 — The info area: a state tray under the inspector

- **Sources:** Owner addition 1, `OA-2`, `OA-4`, `A-shell-04`, `A-shell-08`, `A-shell-12`, `C-preview-04`, `C-preview-11`, `L-01`, `L-09`, `L-12`, `B-media-04`, `B-media-05`, `H-workflows-08`, `J-settings-10`
- **Pattern:** `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)), `UXP-3` Scope clarity ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)), `UXP-4` Mode bar ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)), `UXP-5` Selection & context coherence ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar))
- **Severity & effort:** Major · M
- **Experience change:**
  - **Placement:** `InfoTray` sits directly under the inspector + navigation rail column (on the right in default right-bias mode; on the left in left-bias mode per `OA-4`), matching `PreviewTray`’s exact height, surface tone, typography (`LuttyTheme.secondaryFont`), and hairline top divider.
  - **Five fixed slots (plus recovery override, lowest-precedence version `UX-209`, and first-run tip slot `UX-129`):** Empty slots are omitted rather than shown as dashes or placeholders. Items are separated by subtle middle dots (`·`).
    1. **Identity** — current file’s short name, colour/format badge, duration (for clips) or pixel dimensions, and HDR/RAW/stereo tag. Examples:
       - Clip: `Lavender · Rec.709 ● · 0:08 · 3840×2160 · HDR` (or `4K` when narrow)
       - Still: `RX100 V · RAW · 5472×3648`
       - Drops `WorkspaceView.swift:70`’s filename suppression so the active file name is always confirmed here. Clicking Identity reveals the file’s detail popover or focuses it in Media.
    2. **Scope** — shown whenever multi-selection or library filtering is active (`UXP-3`): e.g. `3 selected · 12 of 240 shown · Filtered ✕` (using canonical `UX-001` phrases: `Selected files (3)`, `Shown files (12 of 240)`, `Picked files (4)`). Clicking `Filtered ✕` runs one-click `Clear Filters` (`L-12`).
    3. **Applied** — compact live summary of active edits on the current file (e.g. `Teal & Amber · Crop · 2 masks · Audio`), where each token is a clickable jump link to the owning section in the inspector (`A-shell-04`, `L-01`). Omitted on an unedited file or when nothing is selected.
    4. **Mode** — mirrors any active canvas mode (`Crop`, `Retouch`, `Split`, `Mask`, `Text`, `Compare`) and houses the **Automation recording badge** (`● Recording · 4 steps` / `Record Steps`, moving `AutomationRecordingBadge` out of `WorkspaceView.swift:59-62` so it no longer adds an extra full-width chrome bar above the status line). Clicking the mode chip exits or focuses the active mode; clicking the recording badge opens the Automation recording controls.
    5. **Progress** — compact background-job mini progress bar + active/paused count (e.g. `[=== ] 2 jobs` or `2 paused`) when background work is running or paused; clicking opens the `Jobs` popover (`UX-208`, `UX-285`).
    - **Recovery / error override:** When a library/workflow recovery or write error (`workspace.libraryRecoveryMessage`, `workspace.workflow.recoveryMessage`, `workspace.libraryWriteError`, or missing-media/disk-full alerts from Plan 99) is active, it temporarily replaces the **Applied** slot with a concise warning and an action link (`Relink…`, `Details…`, `Dismiss`).
    - **Version (`UX-209`) & first-run tip (`UX-129`):** Version (`v0.10.0`) sits at the trailing end at lowest precedence. First-run tip (when enabled in Plan 98 `UX-129`) uses a dismissible slot that yields immediately to Mode, Recovery, or Progress.
  - **Strict precedence under narrow inspector widths:** When `InfoTray` cannot fit all populated slots on one line, slots compress or drop strictly in reverse priority order:
    `Mode` > `Recovery / error` > `Progress` > `Applied` > `Identity / Scope` > `Version`
    (Hovering a compressed info area shows the full multi-line tooltip with all active slots.)
  - **Tab-specific honesty (`UXP-5`):**
    - On `Settings` and `Help`, `InfoTray` shows **Identity** (if a file is open, muted) + **Mode** (if Automation recording is running) + **Version**, omitting `Scope` and `Applied` so unrelated edit summaries don’t clutter reference screens.
    - Nothing ever persists across a tab or file switch unless it is still true.
  - **What moves out of the status bar:**
    - Library file count (`"6 files"` / `"6 media files"`) moves to the **`Media › Library`** section header ([plan 67](67-media-library-and-culling-UI-NEXT.md)).
    - Imported styles count (`"2 imported styles"`) moves to the **`Picture › Styles`** section header ([plan 34](34-brush-layers-adjustments-UI-NEXT.md)).
    - Static tool hints (`"Retouch: drag across blemishes…"`) are deleted from `workspace.status` and live only inside each tool’s mode bar (`UXP-4`).
  - **Inspector hidden (`OA-2`):** When `Expand Preview` hides the inspector, `InfoTray` does not occupy its own column; instead, a condensed `Identity · Mode` (and any active `Recovery` warning) folds into `PreviewTray`’s middle zone beside the last-command read-out, while `Show Inspector` appears on `PreviewTray`’s left.
- **Code anchors:**
  - `Sources/LuttyApp/WorkspaceView.swift` (replace `AutomationRecordingBadge` banner at lines 59–62 and central `StatusLine` status/recovery block at lines 63–71, 513–530 with `InfoTray`)
  - `Sources/LuttyApp/InfoTray.swift` (new view + pure `InfoTrayModel` builder mapping `Workspace` state → the 5 slots + precedence truncation, testable headlessly)
  - `Sources/LuttyApp/AutomationPanel.swift` (`AutomationRecordingBadge`, line 730 — compact pill variant for the `Mode` slot)
  - `Sources/LuttyApp/WorkspaceStatus.swift` / call sites writing `"6 media files · 2 imported styles"` or tool hints into `workspace.status` (stop writing static hints/counts into the bottom bar)
- **CLI, Automation & undo:**
  - `lutty-cli view status` (or `view layout --json`) exposes the structured `infoArea` slots (`identity`, `scope`, `applied`, `mode`, `progress`, `recovery`, `version`) so automated tests and UI tours can assert exact state without scraping free text.
  - Clicking an `Applied` jump link or `Clear Filters` executes the same navigation/filter action available in the inspector (`Clear Filters` remains accessible via CLI `media filter clear`).
  - Pure display / navigation chrome stays outside undo and Automation; `Clear Filters` follows Media filter state rules.
- **Acceptance checks:**
  - On a selected clip in Picture, `InfoTray` displays `Identity` (name, colour tag, duration, resolution) and `Applied` (active edits) with zero filename suppression and zero `"6 media files · 2 imported styles"` trivia.
  - Filtering Media shows `Scope` (`x of y shown · Filtered ✕`); clicking `Filtered ✕` clears filters immediately.
  - Starting Automation recording shows the recording badge inside `InfoTray`’s `Mode` slot without shifting the window’s vertical height (no separate banner bar above the trays).
  - Switching from Retouch on Picture to Text never leaves a Retouch hint in either tray.
  - Narrowing the inspector drops `Version` first, then compacts `Identity/Scope` and `Applied`, while preserving `Mode`, `Recovery`, and `Progress`.
  - Hiding the inspector (`Expand Preview`) folds `Identity · Mode` into `PreviewTray` and reveals `Show Inspector`.

---

#### UX-208 — Jobs can pause, resume and Run Now, and show why they wait

- **Sources:** `plan00-exp`, `plan00-secondary`, `OPEN_ISSUES#on-device-ml-foundation`
- **Pattern:** `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)), `UXP-9` Plain-language errors & recovery ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity & effort:** Minor · M *(shares the Jobs row model and popover stage with [UX-285](#ux-285--jobs-pause-resume-cancel-and-a-way-back-to-where-each-job-started))*
- **Experience change:**
  - **Plain-language pause reasons in every Jobs row:** When `AnalysisScheduler` holds or throttles background analysis (or when the user pauses a job), the Jobs popover row displays the explicit state and cause instead of looking stalled:
    - `"Paused · Low Power Mode"`
    - `"Paused · Mac is warm"`
    - `"Paused · playing"` (paused while timeline playback is active)
    - `"Paused"` (user-paused)
  - **Per-row controls:**
    - Running rows show **`Pause`** (when resumable) and **`Cancel`**.
    - Paused rows show **`Run Now`** (overrides thermal/power/playback hold for this job, or resumes a user-paused job) and **`Cancel`**.
  - **Group header when multiple jobs wait on the same condition:** When two or more analyses are paused for the same system reason, show a single group header at the top of the paused group: e.g. `"3 analyses paused — Low Power Mode"` with a **`Run All Now`** button so the user does not have to click row by row.
  - **Preview-tray `Jobs` badge reflects paused state:** When jobs are paused (and none are actively running), the preview tray’s `Jobs` item shows **`Jobs · 2 paused`** (and `Jobs · 1 active · 2 paused` when mixed, shortening cleanly in compact mode), using a subtle secondary/amber indicator rather than looking idle or failed.
  - **Model downloads pause and resume cleanly:** Active model downloads in `BackgroundJobs` support **`Pause`** and **`Resume`** using saved `URLSessionDownloadTask` resume data (paired with `UX-285`’s quit-to-relaunch resume persistence).
  - **Inline echo on media tiles / sections:** Media tiles and inline section headers consume the same pause reason through `UX-200` ([plan 65](65-ux-foundations-UI-NEXT.md)), so a waiting analysis tile shows a small pause chip matching the Jobs tray.
- **Code anchors:**
  - `Sources/LuttyCore/AnalysisScheduler.swift` (line 216 — expose structured `PauseReason`: `.lowPowerMode`, `.thermalState`, `.playbackActive`, `.userPaused`, plus `runNow(jobID:)` and `runAllPausedNow()`)
  - `Sources/LuttyApp/BackgroundJobs.swift` (`BackgroundJob` state/status model, lines 58–68 — add `.paused(reason:)` state, `pause(_:)`, `resume(_:)`, `runNow(_:)`, `pausedCount`)
  - `Sources/LuttyApp/BackgroundJobsTray.swift` (`JobsStatusItem` & `BackgroundJobsTray`, lines 16–135 — paused badge note, group banner with `Run All Now`, per-row `Pause` / `Run Now` / `Cancel` controls)
  - `Sources/LuttyCore/ModelDownloader.swift` (or download coordinator — persist `resumeData` on `Pause`)
- **CLI, Automation & undo:**
  - `lutty-cli analysis status` reports structured `pauseReason` (`low-power-mode`, `thermal`, `playing`, `user`, or `none`) and paused job count; `lutty-cli analysis resume --all` / `run-now` mirrors `Run All Now`.
  - Background job scheduling is outside edit undo and Automation.
- **Acceptance checks:**
  - Simulated Low Power Mode, thermal throttling, and active playback each surface their exact plain-language pause label (`"Paused · Low Power Mode"`, `"Paused · Mac is warm"`, `"Paused · playing"`) in `BackgroundJobsTray` and in `lutty-cli analysis status`.
  - Clicking `Run Now` on a paused row or `Run All Now` on a paused group immediately transitions the job(s) to running.
  - Pausing and resuming a model download continues from existing bytes rather than restarting from 0%.
  - Preview-tray `Jobs` item shows `Jobs · <n> paused` when jobs are waiting and clears back to `Jobs` when idle.

---

#### UX-209 — Show the running version in the status bar

- **Sources:** `plan97-§5`
- **Pattern:** `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract))
- **Severity & effort:** Polish · S
- **Experience change:**
  - **Muted version token in `InfoTray`:** Display the running version at the trailing end of `InfoTray` (`UX-132`) in muted secondary text:
    - Release/packaged builds: **`v0.10.0`** (reading `CFBundleShortVersionString` via the shared bundle-version helper already used by `WorkspaceDebugInfo.swift:20` and `ReleaseChangelog.swift:265`).
    - Unpackaged / debug builds without a release version string: **`dev`** plus short build/SHA if available (e.g. `dev (228)`).
  - **Lowest layout precedence:** Under narrow inspector widths, the version token is the **first** item in `InfoTray` to hide (and stays hidden in the folded Expand Preview state `OA-2`), so it never crowds out Mode, Recovery, Progress, Applied, or Identity.
  - **Interactive:**
    - Hover tooltip shows full version, build number, and release channel (e.g. `"Lutty 0.10.0 (228) · Release — Click for What’s New & About"`).
    - Click opens **About / What’s New** (`UX-130` in [plan 98](98-help-and-tutorials-pass-UI-NEXT.md)), giving users a one-click jump to release notes and version copying.
- **Code anchors:**
  - `Sources/LuttyApp/InfoTray.swift` (trailing lowest-precedence `VersionStatusItem`, accessibility identifier `lutty.status.version`)
  - `Sources/LuttyApp/WorkspaceDebugInfo.swift` (line 20) & `Sources/LuttyCore/ReleaseChangelog.swift` (line 265) — share one `AppVersion.displayLabel` / `AppVersion.detailTooltip` helper so About, What’s New, Debug Info, and `InfoTray` never disagree.
- **CLI, Automation & undo:**
  - Exposed in `lutty-cli view layout --json` / `infoArea.version`, matching `lutty-cli --version`.
  - Pure display / opens Help/About; outside undo and Automation.
- **Acceptance checks:**
  - Packaged build shows `v<CFBundleShortVersionString>` (e.g. `v0.10.0`) at the trailing end of `InfoTray`; debug build shows `dev` + build.
  - Hovering displays version, build, and channel; clicking opens About / What’s New.
  - Narrowing the inspector drops the version label before hiding any other `InfoTray` slot.

---

#### UX-254 — Long jobs report beyond the window: Dock progress and a finish notice

- **Sources:** `plan94-catalogue`, `plan99-rules`
- **Pattern:** `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract))
- **Severity & effort:** Minor · S
- **Experience change:**
  - **macOS Dock tile progress & badge:** While one or more background jobs (exports, batch renders, model downloads, long analyses) are running in `BackgroundJobs`:
    - Draw a subtle, crisp combined progress bar along the bottom of `NSApp.dockTile` (`contentView` overlay over the Lutty app icon) reflecting aggregate job progress.
    - Set `dockTile.badgeLabel` to the active job count (e.g. `"3"`) while running, or `"!"` (with an amber/red visual cue in-app) if a job finished with an error while the user was away.
    - Clear both the Dock progress bar and badge automatically once all jobs finish and any failure has been acknowledged (or the app becomes active and the user views Jobs).
  - **System finish notification for long jobs (`> ~20 s`) when Lutty is not frontmost:**
    - When a job (or batch) whose elapsed runtime exceeds ~20 seconds finishes or fails while `!NSApp.isActive`, post a native `UNUserNotificationCenter` notification using the same plain-language wording as the status/Jobs line (e.g. `"Export finished — Lavender-Rec709.mp4"` or `"3 models downloaded"` or `"Export failed — Disk full"`).
    - Attach actionable notification buttons where applicable: **`Show in Finder`** (for completed file/folder exports) and **`Show Jobs`** (brings Lutty to front and opens the Jobs popover).
    - Request notification permission lazily on the first long job (never on cold launch) and degrade cleanly to Dock-only progress/badge without errors or prompts when running an ad hoc / unsigned dev build where `UNUserNotificationCenter` is unavailable.
  - **User preference in Settings › Interface:** Add **`Notify When Long Jobs Finish`** (key `appearance.notifications.longJobs`, default `true`) in `SettingsRegistry`, letting users opt out of macOS notifications while keeping Dock progress.
  - **No haptics:** Per `plan94-catalogue` / `plan99-rules`, do not add Force Touch / trackpad haptics.
- **Code anchors:**
  - `Sources/LuttyApp/BackgroundJobs.swift` (elapsed-time tracking per job, aggregate progress publisher, completion/failure event hook)
  - `Sources/LuttyApp/DockProgressReporter.swift` (new macOS AppKit helper managing `NSApp.dockTile` progress bar view, badge label, and clean teardown)
  - `Sources/LuttyApp/LongJobNotifier.swift` (new `UNUserNotificationCenter` wrapper with `> 20 s` + `!NSApp.isActive` guard, `Show in Finder` / `Show Jobs` actions, and ad hoc bundle safety guard)
  - `Sources/LuttyCore/SettingsRegistry.swift` & `Sources/LuttyApp/LuttySettingsPanel.swift` (register `appearance.notifications.longJobs` under Settings › Interface — coordinate registry table in [plan 96](96-settings-and-configuration-pass-UI-NEXT.md))
- **CLI, Automation & undo:**
  - `lutty-cli settings get appearance.notifications.longJobs` / `lutty-cli settings set appearance.notifications.longJobs true|false`.
  - Notification/Dock reporting is side-effect feedback only; outside undo and Automation.
- **Acceptance checks:**
  - Starting an export or download updates the Dock icon with a smooth progress bar and active count badge; cancelling or completing clears both cleanly.
  - A job finishing in `< 20 s` or while Lutty is frontmost never fires a system notification.
  - A job running `> 20 s` that finishes while another app is frontmost posts one plain-language notification when `appearance.notifications.longJobs` is `true` (and none when `false`); clicking `Show in Finder` reveals the output file and clicking `Show Jobs` activates Lutty and opens the Jobs tray.
  - Unsigned / ad hoc builds never crash or spam permission alerts when `UNUserNotificationCenter` is unavailable.

---

#### UX-285 — Jobs: pause, resume, cancel and a way back to where each job started

- **Sources:** `OPEN_ISSUES#on-device-ml-foundation`, `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`, `OPEN_ISSUES#one-press-enhance`
- **Pattern:** `UXP-6` Status & feedback ([plan 65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract))
- **Severity & effort:** Minor · M *(shares the Jobs row model and popover stage with [UX-208](#ux-208--jobs-can-pause-resume-and-run-now-and-show-why-they-wait))*
- **Experience change:**
  - **Consistent row contract across every job type:** Every row in `BackgroundJobsTray` follows one scannable layout: **`name · scope · progress · actions`** (e.g. `Smart-Mask Tracking · Lavender-Rec709.mp4 · 42% · [Pause] [Show] [✕]`). No job type renders an ad-hoc layout or omits scope.
  - **Pause & Resume on all resumable work:** Support `Pause` / `Resume` uniformly across:
    - Model downloads (`Download All` and single-model fetches),
    - Analyse on Open,
    - Find Moments,
    - Cull analysis,
    - Smart-mask tracking.
    Pairs with `UX-208` so self-paused jobs also show why they are waiting (`Low Power Mode`, `Mac is warm`, `playing`) with `Run Now`.
  - **Cancel on every cancellable row:** Every running or paused cancellable job has an explicit `Cancel` action (plus `Cancel All` when multiple jobs are active, keeping repeated offline retries from stacking duplicate rows).
  - **Generalised `Show` (jump back to source) action:** Replace the special-cased `openModels` closure at `BackgroundJobsTray.swift:9, 119-127` and the coarse tab switch in `WorkspaceView.swift:93-105` with a typed `BackgroundJob.SourceDestination` so clicking **`Show`** (or clicking a finished/failed row) jumps straight to the exact owning tab *and* section:
    - Model downloads → `Settings › On-Device Models`
    - Workflow runs → `Workflows › Last Run`
    - Batch operations → `Batch › Apply`
    - Find Moments / Cull analysis → `Media › Moments` (or `Media › Cull`)
    - Exports → `Export › Queue`
    - Smart-mask / Picture analysis → `Picture` (selecting the file & Mask/Enhance section)
    - Unify / Record / Composite jobs → owning tab + section (`Record › Composite`, etc.)
  - **Preview-tray `Jobs` button status:** Shows active count and paused count cleanly (`Jobs · 2`, `Jobs · 1 paused`, `Jobs · 1 · 2 paused`), retains the orange failure highlight when any job failed, and clears cleanly when dismissed.
  - **Persist download resume data across quit/relaunch:** If the user quits Lutty while a model download is running or paused, save its `resumeData` to disk so on next launch the Jobs tray (and `Settings › On-Device Models`) surfaces **`Resume Download`** instead of silently discarding hundreds of megabytes of progress.
- **Code anchors:**
  - `Sources/LuttyApp/BackgroundJobs.swift` (`BackgroundJob`, `BackgroundJob.SourceDestination` replacing `OpenTarget`, persisted download resume manifest)
  - `Sources/LuttyApp/BackgroundJobsTray.swift` (lines 9, 16–135 — unified `JobRow` with `name · scope · progress · actions`, generalised `openSource: (BackgroundJob.SourceDestination) -> Void`, paused count badge)
  - `Sources/LuttyApp/WorkspaceView.swift` (lines 93–106 — route `SourceDestination` to exact tab + section + file selection)
  - `Sources/LuttyCLI/UIActions.swift` & `Sources/LuttyCLI/ModelCommands.swift` (`ui action jobs` returns `pausedCount` and structured rows matching `models fetch`)
- **CLI, Automation & undo:**
  - `lutty-cli ui action jobs` (and `lutty-cli jobs status --json`) reports `activeCount`, `pausedCount`, `failedCount`, and per-job `id`, `name`, `scope`, `state`, `pauseReason`, `progress`, and `source`, matching `lutty-cli models fetch`.
  - Job pause/resume/cancel/show are workspace queue controls outside edit undo and Automation.
- **Acceptance checks:**
  - Every job kind in `BackgroundJobsTray` displays `name · scope · progress · actions` with working `Cancel` on cancellable rows and `Pause` / `Resume` on resumable rows.
  - Clicking `Show` on a model download, workflow run, batch apply, Moments scan, or export opens the exact owning tab and section (`Settings › On-Device Models`, `Workflows › Last Run`, `Batch › Apply`, `Media › Moments`, `Export › Queue`).
  - Quitting mid-download and relaunching offers `Resume Download` and completes from the saved bytes.
  - Repeated offline retries update the existing job row instead of adding duplicate rows.
  - `lutty-cli ui action jobs` reports `pausedCount` accurately and matches `models fetch`.

---

### Stages and dependencies

**Dependencies:**
- **Requires [plan 65 (`65-ux-foundations-UI-NEXT.md`)](65-ux-foundations-UI-NEXT.md) first** for `UX-001` glossary terms (`Revert Edits`, `Record Steps`, scope words), `UXP-4` mode bar state publisher, `UXP-6` status contract, and `UX-200` inline job status tokens.
- **Coordinates with [plan 57 (`57-sections-reset-and-layout-fixes-UI-NEXT.md`)](57-sections-reset-and-layout-fixes-UI-NEXT.md)** on `UX-134` (`appearance.layout.side` column swap aligning `PreviewTray` and `InfoTray` to their respective columns) and `O-1`/`O-10` (`Reset UI` wording & `Expand Preview`).
- **Coordinates with [plan 67](67-media-library-and-culling-UI-NEXT.md)** (library file count moving to `Media › Library` header; `O-15` `Browse | Cull` labels), **[plan 34](34-brush-layers-adjustments-UI-NEXT.md)** (imported styles count moving to `Picture › Styles`), **[plan 96](96-settings-and-configuration-pass-UI-NEXT.md)** (`appearance.notifications.longJobs` setting row), and **[plan 98](98-help-and-tutorials-pass-UI-NEXT.md)** (version click opening About / What’s New `UX-130`, first-run tip slot `UX-129`, and updated tutorial target anchors).

**Execution slices (quick wins first):**

1. **Slice 58A — Safe reset separation & version token (`UX-021`, `UX-209`) — quick win:**
   - Reorder right cluster to `Reset UI · Jobs · History · Revert Edits`, rename visible label to `Revert Edits` (keeping `"Reset Edits"` palette synonym & `lutty.status.reset-edits`), assign distinct `Reset UI` layout glyph, update `Workspace.resetUIDetail` to list hidden regions and `O-1` starting sections, and add shared `AppVersion` helper.
2. **Slice 58B — Split Preview tray & Info area (`UX-131`, `UX-132`):**
   - Split `StatusLine` into `PreviewTray` (under preview) and `InfoTray` (under inspector + rail), wired to `appearance.layout.side` (`OA-4`).
   - Move `Undo` / `Redo` + live last-command read-out to `PreviewTray` middle zone; add `Show Inspector` + folded `Identity · Mode` when inspector is hidden (`OA-2`).
   - Build pure `InfoTrayModel` with the 5 fixed slots (`Identity`, `Scope`, `Applied`, `Mode` including `AutomationRecordingBadge`, `Progress`), recovery override, lowest-precedence `Version`, and narrow-width precedence rules.
   - Remove filename suppression (`WorkspaceView.swift:70`), remove tool hints and library/style counts from `workspace.status`, and expose `statusTrays` + `infoArea` via `lutty-cli view layout`.
3. **Slice 58C — Unified Jobs pause/resume/Run Now & source jumps (`UX-208`, `UX-285`):**
   - Expose `AnalysisScheduler.PauseReason` and `runNow` / `runAllPausedNow`; add `paused` state, `SourceDestination`, and persisted download resume data to `BackgroundJobs`.
   - Update `BackgroundJobsTray` to the unified `name · scope · progress · actions` row, paused group header (`Run All Now`), generalised `Show` routing to exact tab + section, and `Jobs · <n> paused` preview-tray badge.
   - Update `lutty-cli analysis status` and `lutty-cli ui action jobs` with `pauseReason` and `pausedCount`.
4. **Slice 58D — Off-window long-job reporting (`UX-254`):**
   - Add `DockProgressReporter` (`NSApp.dockTile` progress bar + count / `"!"` badge) and `LongJobNotifier` (`> 20 s` & `!NSApp.isActive` `UNUserNotificationCenter` alert with `Show in Finder` / `Show Jobs` and ad hoc fallback).
   - Register `appearance.notifications.longJobs` (default `true`) in `SettingsRegistry` and Settings › Interface.

---

### Invariants

- **Look and feel unchanged:** Both `PreviewTray` and `InfoTray` use Lutty’s existing dark surface tokens, hairline dividers, `LuttyTheme.secondaryFont`, and `StatusItem` geometry; no glassmorphism, bright chrome, or extra vertical chrome rows (moving `AutomationRecordingBadge` into `InfoTray` actually recovers vertical preview space).
- **Preview and export render the same pixels:** Nothing in this plan touches rendering, colour pipeline, or export pixel output.
- **Chrome never renders into export:** Status trays, info slots, mode badges, and job indicators are purely window chrome and never affect rendered frames.
- **Undo, Automation, and CLI parity:** `Revert Edits`, `Undo`, and `Redo` remain undoable and Automation-recorded; layout toggles, `Reset UI`, and Jobs controls stay outside edit undo and Automation; every user-facing action remains scriptable through `lutty-cli`.
- **Stable automation identifiers:** `lutty.status.reset-edits`, `lutty.status.reset-ui`, `lutty.status.history`, `lutty.status.jobs`, `lutty.status.timeline`, `lutty.status.media` keep their IDs so existing tests and tutorials keep working, with additive IDs for `lutty.status.inspector`, `lutty.status.last-command`, `lutty.status.info-area`, and `lutty.status.version`.

---

### Verification

#### 1. Headless unit & CLI tests (`swift test` + `Scripts/test_cli.py`, `.timeLimit`)

- **`InfoTrayModelTests`:**
  - Verifies exact slot formatting for clips (HDR/Rec.709/duration/resolution), stills (RAW/dimensions), multi-selection + filter scope (`Clear Filters`), active edits (`Applied` tokens), active canvas mode + Automation recording (`Mode`), background job progress (`Progress`), and recovery message overriding `Applied`.
  - Verifies Settings and Help tabs emit Identity (muted) + Mode + Version only.
  - Verifies narrow-width truncation order drops `Version` first, then compacts `Identity/Scope`, then `Applied`, while preserving `Mode`, `Recovery`, and `Progress`.
  - Verifies folded Expand Preview summary (`OA-2`) emits `Identity · Mode` and `Show Inspector` toggle.
- **`PreviewTrayTests`:**
  - Verifies item order (`Timeline`, `Media` [+ `Show Inspector`] \| `Undo`, `Redo`, `lastCommand` \| `Reset UI`, `Jobs`, `History`, `Revert Edits`) stays identical across `side = right` and `side = left`.
  - Verifies `lastCommand` updates across `EditHistory`, `UnifyWorkspace`, `CompositeWorkspace`, `RecordWorkspace`, and pending Auto Frame, and shows `"Reverted edits on <file> — Undo restores"` after `Revert Edits`.
  - Verifies `Workspace.resetUIDetail` dynamically lists hidden regions and mentions `O-1` starting sections.
- **`BackgroundJobsPauseAndRoutingTests`:**
  - Verifies `AnalysisScheduler.PauseReason` mapping (`Low Power Mode`, `Mac is warm`, `playing`, `user`), `Run Now` / `Run All Now` transitions, `pausedCount` reporting, and no duplicate rows on repeated offline retries.
  - Verifies `BackgroundJob.SourceDestination` routes to exact tab + section (`Settings › On-Device Models`, `Workflows › Last Run`, `Batch › Apply`, `Media › Moments`, `Export › Queue`).
  - Verifies download `resumeData` persists across simulated quit/relaunch and surfaces `Resume Download`.
- **`LongJobNotifierTests`:**
  - Verifies `< 20 s` jobs and frontmost-app completions emit no notification; `> 20 s` background completions emit a notification only when `appearance.notifications.longJobs == true`; Dock progress and badge clear to `nil` when queue empties.
- **CLI parity (`Scripts/test_cli.py`):**
  - `lutty-cli view layout` reports `statusTrays: "split"` and `infoArea` slots.
  - `lutty-cli analysis status` reports `pauseReason`; `lutty-cli ui action jobs` reports `pausedCount`; `lutty-cli settings get/set appearance.notifications.longJobs` round-trips; existing `media missing list|relink|dismiss` and `ui action reset-edits` tests stay green.

#### 2. Visual tour comparison (`Scripts/ui-capture/lutty_ui.py`)

Capture before/after screenshots against `.build/ui-capture/tour-0.10.0/` for:
- `01_media_browse` (Media filtered + multi-select → Scope slot with `Filtered ✕`, no `"6 files"` on Media toggle)
- `02_picture_clip` and `02_picture_still` (Preview tray + Info area Identity/Applied/Version, no `"6 media files · 2 imported styles"`)
- `02_picture_clip_left_bias` (`appearance.layout.side = left` — Info area under left rail+inspector, Preview tray under right preview with unchanged internal order)
- `02_picture_expand_preview` (Inspector hidden — folded `Identity · Mode` + `Show Inspector` toggle on left of Preview tray)
- `02_picture_retouch_to_07_text` (verify no stale `"Retouch: drag across blemishes…"` leaks into Text)
- `04_automation_recording` (recording badge inside `InfoTray` `Mode` slot, no extra full-width banner row)
- `08_settings` and `10_help` (Identity + Version only in `InfoTray`)
- `11_jobs_paused_and_running` (Jobs popover showing `Paused · Low Power Mode` group header with `Run All Now`, unified `name · scope · progress · actions` rows, and `Show` buttons)
- `12_narrow_960` (960×640 window verifying compact Undo/Redo, clean truncation, zero clipping in both trays)

#### 3. Live GUI checklist

Includes the new overhaul checks plus all hands-on GUI checks assigned to Plan 58 from TRIAGE §8.4 (Plans 00, 58, 99, `ui-foundation`, and `OPEN_ISSUES`):

- [ ] **Split tray geometry & bias (`UX-131`, `UX-132`, `OA-4`):** At 1440×900 and 960×640, verify `PreviewTray` ends cleanly at the preview/inspector divider and `InfoTray` aligns under inspector + rail in both right-bias and left-bias modes; verify internal order of `PreviewTray` does not mirror in left-bias.
- [ ] **Responsive widths & no clipping (Plan 58, `ui-foundation`, `OPEN_ISSUES`):** Resize smoothly from 1440 pt down through 1040 pt, 940 pt, and 900 pt: verify compact notes (`< 1040 pt`), icon-only Undo/Redo (`< 940 pt`), toggle note collapse (`< 900 pt`), and `InfoTray` priority drop (`Version` drops first; `Mode`/`Recovery`/`Progress` survive) with zero overlap or clipping.
- [ ] **Preview tray order, tooltips & Undo/Redo (`UX-021`, `UX-131`, `OPEN_ISSUES`):** Verify left `Timeline · Media`, middle `Undo · Redo + last command`, right `Reset UI · Jobs · History · Revert Edits`; confirm live Undo/Redo and last-command read-out update across Edits (including pending Auto Frame), Unify, Composite, and Capture Layout Studio; confirm `Revert Edits` enables/disables properly with selection, shows `"Reverted edits on <file> — Undo restores"`, and `⌘Z` restores edits.
- [ ] **Reset UI & region toggles (`UX-021`, `OA-2`, `OPEN_ISSUES`):** Test `Timeline`, `Media`, and `Show Inspector` toggles on a clip, a still, and with no media selected; confirm hiding the inspector folds `Identity · Mode` into `PreviewTray` and reveals `Show Inspector`; confirm hidden `Media` returns as the bottom Media Strip; confirm `Reset UI` tooltip names currently hidden regions and resets layout without touching edits.
- [ ] **Info area honesty (`UX-132`, `UX-209`):** Confirm Identity shows file name, colour/format tag, duration/dimensions; confirm `Filtered ✕` clears Media filters in one click; confirm clicking an `Applied` token jumps to its inspector section; confirm `Automation` recording badge sits inside `Mode` without adding a vertical banner; confirm switching from Retouch to Text leaves zero stale hints; confirm clicking `v0.10.0` opens About / What’s New.
- [ ] **Jobs pause, resume, routing & Models (Plan 00, `UX-208`, `UX-285`, `OPEN_ISSUES`):** Trigger `Download All` and `Cancel All` in Jobs; test Pause/Resume on a download (including quit + relaunch → `Resume Download`); simulate Low Power Mode / active playback pause and verify `Paused · …` + `Run Now` / `Run All Now`; click `Show` on finished/active jobs to verify routing to `Settings › On-Device Models`, `Workflows › Last Run`, `Batch › Apply`, `Media › Moments`, and `Export › Queue`; verify `Model Licences…` opens cleanly over Settings; verify Jobs Models routing works after EnvironmentObject removal; verify Jobs button shows active count, paused count, and orange failure highlight; verify repeated offline retries add no duplicate rows.
- [ ] **Dock progress & long-job notification (`UX-254`):** Run a > 20 s export while another app is frontmost; verify Dock tile progress bar + count badge update and clear on completion, and one macOS finish notification appears with working `Show in Finder` / `Show Jobs`; toggle `Settings › Interface › Notify When Long Jobs Finish` off and verify notifications suppress while Dock progress continues.
- [ ] **Missing Media recovery (Plan 58, `OPEN_ISSUES`):** Verify bundled sample auto-rebind on launch, per-item Remove and Clear Missing popovers, `Check All Missing…`, and read-only library warning banner.
- [ ] **Robustness & recovery messages in Info area (Plan 99, §8.4):** Test deleting/moving the currently open file on disk, opening from a read-only or network volume, hitting full disk during export, sleeping/waking mid-job, and quitting mid-export — verify plain-language recovery messages with actionable links appear cleanly in `InfoTray` without crashing or wedging the status trays (full Plan 99 robustness checklist remains in Plan 99).
