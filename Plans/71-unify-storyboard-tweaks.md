# Unify Storyboard Tweaks

> **UX overhaul follow-ons (6 Dec 2026):** [Plan 68](68-unify-tab-UI-NEXT.md) UX-044 hands double-click on a storyboard card to this plan's tweak editor. UX-244 drops the third "Both" view in favour of a two-way `Storyboard | Timeline` switch. The Unify thread signs off.

After Unify makes a cut, adjust it without starting again: slide or trim one segment, swap an excerpt for another moment from the same clip, lock a segment so replanning leaves it alone, remove one, or change one transition. The Unify project is saved, so the work survives quitting.

> The Unify generator is owned by a separate thread (`AGENTS.md`, `UNIFY-RESUME.md`). This plan is a proposal for that thread to schedule.

## Why

Unify is automatic end to end. That is its strength until the result is nearly right. Today the only controls are global options and reordering, so one badly chosen window means changing a setting that moves every other segment too. [Plan 70](70-unify-auto-edit-and-parts.md) makes the automatic cut more ambitious, which makes a per-segment tweak more necessary.

Two things in the current code shape this plan:

- **Planning is pure.** `Unify.plan(items:options:soundtrack:)` gives the same plan for the same inputs. Tweaks therefore have to be inputs to the planner, not edits to its output.
- **The project does not appear to be saved.** `UnifyWorkspace` holds the selection and options in memory, and a search found no persistence for them. This should be confirmed; if so, saving the project is the first stage, because tweaks that vanish on quit are not worth making.

## Experience

### Selecting a segment

Click a storyboard tile. The inspector shows a **Segment** section above the global options:

```
Segment 7 · IMG_1872 · excerpt 2 of 4                    🔒
┌──────────────────────────────────────────────────────┐
│ ▁▂▁▁▃▇▅▂▁▁▁▂▁▁▁▁▃▂▁▁▁▁▁▁▁▂▁▁▁  ⌃moments              │
│        ┗━━━━━━━┛                                     │
└──────────────────────────────────────────────────────┘
In 3:12.4   Out 3:18.0   Length 5.6 s
Transition in: [Style default ▾]     Sound: [On ▾]
[Swap…]  [Remove]  [Reset]
```

- The strip is the whole source clip with its audio level, and ticks for its moments ([plan 54](54-moments-NEXT.md)).
- The bracket is this segment's range.

### Tweaks

| Tweak | How | Effect on planning |
|---|---|---|
| Slip | Drag the bracket | Same length, different part of the clip. |
| Trim | Drag one end | Changes the segment's length. |
| Swap | Click another moment tick, or **Swap…** for a list | Uses that moment instead. |
| Lock | The lock toggle; set automatically by slip, trim and swap | The segment keeps its range and length when the target length, style or order changes. |
| Remove | **Remove**, or `Delete` | Drops this excerpt. The clip's other excerpts stay. |
| Transition | The picker | Overrides the style's transition into this segment. |
| Photo length | A duration field, for photos | Holds this photo for a set time. |
| Sound | On, Off | Mutes this segment's clip audio. |
| Reset | **Reset** | Removes every tweak on this segment. |

Keys, active only on the Unify tab with a segment selected: `,` and `.` slip by one frame, `⇧,` and `⇧.` trim the end, `⌥L` toggles the lock. Comma and period step frames elsewhere, and plain `L` is shuttle forward, so these need their own scope.

### How tweaks interact with automatic planning

- **Fitting a target length.** Locked segments keep their length. The remaining length is shared among unlocked segments. If the locked segments alone exceed the target, the existing "cannot be reached" warning says so.
- **Beat Sync.** A locked segment's cut still snaps to the nearest beat, moving its out point by at most half a beat. A trimmed segment's length is then approximate, and the inspector shows the snapped value.
- **Reordering** moves a segment's whole clip, as plan 70 describes. Locks travel with it.
- **Changing style** keeps tweaks. A badge on the style grid counts them, with **Clear All Tweaks** beside it.

### When a tweak no longer fits

If the source file changes, a per-file cut removes the tweaked range, or a swapped-to moment is deleted, the tweak is dropped and the plan warns: "1 adjustment on IMG_1872 no longer applies." The storyboard marks that segment.

## Design

### Tweaks are planner inputs

`UnifyOptions` gains `overrides: [UnifyOverride]`. Each override names a segment by a stable key and carries the changes:

- **Key.** The source path plus an anchor: the moment's ID for a moment excerpt, or `window` for a clip's single automatic window, or `photo`. Segment index is not used, because indices change when anything is added or removed.
- **Fields.** `range` (start and end on the clip's edited timeline), `locked`, `removed`, `transition`, `seconds` (photos), `muted`.

The planner applies overrides when it builds its entries, before timing, so everything downstream (transitions, beat sync, rendering) works as it does now. A plan made with the same sources, options and overrides is identical, in the app and the CLI.

Each plan segment reports its `key` and whether it is `locked`, so the app and CLI can address it.

### Saving the project

A Unify project is the ordered selection, the options (with overrides) and the soundtrack reference. It is saved in the library and restored when the tab opens. Named projects, so one folder can hold several films, are a later step.

### Undo

Tweaks need undo. `OPEN_ISSUES.md` already lists undo and redo on the Unify tab as needing review. This plan adds a history for the Unify project itself (selection, options, overrides), separate from per-file edit history, with `⌘Z` acting on it while the Unify tab is frontmost.

### Draft preview

A tweak invalidates the draft, as any option change does today. Re-rendering a half-size draft of a long film after each nudge is slow, so the Segment section previews the tweaked segment alone, in place, and the full draft re-renders on request.

## Implementation (Unify thread)

| File | Change |
|---|---|
| `Sources/LuttyCore/Unify/UnifyOptions.swift` | `UnifyOverride` and `overrides`. Optional, so existing option files decode. |
| `Sources/LuttyCore/Unify/UnifyPlanner.swift` | Apply overrides to entries; exempt locked entries from scaling; report dropped overrides as warnings. |
| `Sources/LuttyCore/Unify/UnifyPlan.swift` | `key` and `locked` on `Segment`. |
| `Sources/LuttyApp/UnifyWorkspace.swift` | Project save and restore; project history; per-segment preview. |
| `Sources/LuttyApp/UnifyPanel.swift`, `UnifyBrowser.swift` | The Segment section, the source strip, lock and tweak badges. |
| `Sources/LuttyApp/LibraryStore.swift` | A saved Unify project in the snapshot. |
| `Sources/LuttyCLI/UnifyCommands.swift` | Overrides in the options JSON; `key` in plan output. |

## CLI contract

```json
{"overrides": [
  {"source": "/abs/IMG_1872.mov", "anchor": "moment:6F2A…", "range": [192.4, 198.0], "locked": true},
  {"source": "/abs/IMG_1873.mov", "anchor": "window", "removed": true},
  {"source": "/abs/IMG_1890.mov", "anchor": "window", "transition": "cut"}
]}
```

`unify plan` returns each segment's `key` and `locked`, and lists dropped overrides under `warnings`. An override naming an unknown source fails with `E_UNIFY`, because it is a mistake in the request, not a stale tweak.

## Verification

- **Planner tests.** A range override moves one segment and no other; a locked segment keeps its length under a new target; locks alone exceeding the target give the warning; a removed override drops one excerpt; a stale override is dropped with a warning; the same inputs give the same plan.
- **Beat Sync.** A locked segment's cut moves by at most half a beat.
- **Parity.** A fixture with overrides gives equal plans in the app and CLI, extending `Scripts/cli_unify.py`.
- **Persistence.** Selection, options and overrides survive a restart; an older library without a project loads.
- **History.** Undo and redo of each tweak on the Unify tab, without touching per-file edits.
- **App.** Build the `LuttyApp` target and capture the Unify tab with a segment selected.

## Stages

1. **Save the project.** Selection, options and soundtrack restored on launch.
2. **Overrides in the engine.** Keys, range, lock, remove; planner and CLI.
3. **Segment inspector.** The strip, slip, trim, lock, remove, reset, per-segment preview, project undo.
4. **Swap and the rest.** Moment ticks and swap (after plan 54), per-segment transition, photo length and sound.

Size: **M**.

## Risks and open questions

- **Stable keys.** A clip's automatic window has no identity of its own; `window` works only while a clip has one. With plan 70's several excerpts, keys come from moments. A clip with excerpts but no moment IDs needs a rule.
- **Locks and automatic fitting pull against each other.** Many locks leave the planner little room. The storyboard should show how much of the film is locked.
- **Two histories.** Per-file edits and the Unify project each have undo. Which one `⌘Z` acts on must be obvious from the tab in front.
- **Scope.** This is not a timeline editor. There are no free-floating clips, no overlapping tracks and no per-segment grading here; those stay with the per-file editor.
