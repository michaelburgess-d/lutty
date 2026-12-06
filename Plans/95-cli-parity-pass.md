# CLI Parity Pass

> **UX overhaul follow-ons (6 Dec 2026):** The UI-NEXT plans add CLI touchpoints that this pass should track:
>
> - **Plan 69:** `picture retouch set ID --x --y`, `depth cinematic set|revert`.
> - **Plan 66:** `view layout` gains `side` and Compare fields, and an optional `ui action viewer-display`.
> - **Plan 67:** `media list --sort score|burst` aliases, and `view selector rows` kept as a deprecation alias.
> - **Plan 74:** consistent `skipped` counts in `automation apply` and `edit copy-from`, structured `model-missing` preflight errors, and `export batch --carousel --order`.
> - **Plan 57:** `settings set appearance.layout.side left|right`.
>
> Each plan lists its own CLI, Automation and undo implications per item.

Bring `lutty-cli` level with the app. Every edit a user can commit in a window should be possible from the command line, with the same names, the same results and the same undo. This pass finds what is missing or partial, fills it, and adds a check that stops the gap reopening.

The initial Picture slice adds standalone show, set and reset commands for the 14 Style Controls. They share the edit-recipe field decoder. Multi-item previews use a read-only workspace snapshot. Reset preserves crop, retouch, Auto and other fields. The CLI build and targeted checks passed, including a round trip, a two-item dry run without workspace or lock writes, and rejection of an unknown field. Text list, add, set and remove also passed the CLI tests, including playhead-based title timing and export pixel checks. Style layer list, add, set, move and remove can change the stack and stored brush strokes. Direct commands rendered the same pixels as the equivalent recipe. The first persistent history slice covers direct Picture control, Retouch, Text, style-layer and Audio edits. It supports scoped undo, undo through a sequence and redo across invocations, and preserves both stacks on workspace relink. Image-file masks, history for other commands and the full parity inventory remain open.

It is the first of five closing passes, run after the feature plans it covers have landed: **95 CLI**, [96 Settings](96-settings-and-configuration-pass-UI-NEXT.md), [97 UI polish](97-ui-polish-pass-LATER.md), [98 Help and tutorials](98-help-and-tutorials-pass-UI-NEXT.md), [99 Robustness, performance and code quality](99-robustness-performance-and-code-quality-pass-NEXT.md).

Direct crop and geometry commands now record scoped Picture history, and compound CLI edits (`edit reset`, `edit recipe`, `edit copy-from`, `edit enhance`, `look select/apply/remove`, `grade input/auto`, `style auto`, `auto bias update`, `automation apply`) record single sparse per-domain transactions matching the app's actions and conflict rules. Stage 1 is done. `Tests/Resources/cli-parity.json` lists 335 app-side items against 180 contract commands, and `CLI.md` has a summary table. `CLIParityTests` and the `cli_parity` CLI scenario report gaps; they fail only with `LUTTY_PARITY_STRICT=1`. `export quick` repeats the workspace's last `export run`. Remaining gaps include lock-free batch dry runs, job controls, `style layers mask --image`, and registering the per-shot `shots grade` commands. The stage 2 decisions are still open. [Development handoff](development-resume.md)

## Why

`AGENTS.md` sets the rule: anything a user commits must be undoable, recorded by Automation, and available from the CLI. The CLI is also how agents verify app behaviour, since they cannot launch the window. Today it has about 114 commands in 21 groups, and coverage is uneven.

### Gaps found on 4 December 2026

Checked against `Sources/LuttyCLI/Contract.swift`.

| Area | The app can | The CLI can | Gap |
|---|---|---|---|
| Picture adjustments | Set 14 sliders (exposure to vignette) | `picture show`, `picture set`, `picture reset`, and `edit recipe` | History for edits made through other commands |
| Text | Add, edit, move, style and delete overlays | `text presets`, `text list`, `text add`, `text set`, `text remove` | History for edits made through other commands |
| Style layers | Stack, reorder, enable, set strength, brush masks, glow, grain | `style layers list`, `add`, `set`, `move` and `remove`, including saved brush strokes | Image-file masks and history for edits made through other commands |
| History | Undo, redo, jump to an entry, scoped undo | `history list`, `undo` and `redo` across invocations for direct Picture controls, Retouch, Text, style layers, Audio, Timeline and Moments | Other edits |
| Settings | Tooltips, appearance, preview delay, tool paths | `shortcuts list/validate/export` only | Covered by plan 96 |
| Jobs | One tray for export, Unify, generation, Photos, automation | `export queue/wait/cancel/retry` | No view across job kinds |
| Quick Export | Repeat the last export setup | `export run --preset` | No "same as last time" |
| Batch | Select, apply recipe or settings, export | Scopes on other commands, `export batch` | Partial; no batch selection state |
| Photos | Import from Photos, Save to Photos | None | Probably stays app-only; see Exemptions |

Areas that look complete: workspace, media, marks, grades, crop and geometry, Auto Frame, recipes, timeline, transport, viewer, Unify, export, generation, automation, tutorials, shortcuts.

This table is a starting point from reading the contract, not a full audit. Stage 1 produces the full one.

### Commands promised by the new plans

Each plan added on 4 December defines its own commands. This pass confirms they shipped as written or records why not:

`media moments`, `media places`, `media versions`, `media list --sort/--group`, `audio profile`, `audio match`, `edit enhance`, `edit copy-from`, `auto bias`, `palette search`, `picture retouch`, `composite …`, `record …`, `stream …`, and the Unify options for excerpts, parts and overrides.

## Method

### 1. Build the parity inventory from code, not memory

List every way the app changes saved state:

- every `ShortcutAction`;
- every mutating method on the workspace that records history;
- every Automation step kind;
- every field of a saved edit (`LibrarySnapshot.Edit`) and every project type (Unify, Composite, Record).

For each, record the CLI command that does the same thing, or "none", or "partial" with what is missing. The output is a table in `CLI.md` and a data file the check below reads.

### 2. Decide each gap

Each row gets one of:

- **Add.** A new command or flag.
- **Extend.** An existing command gains a flag or a field in its result.
- **Exempt.** Not sensible from a command line. The reason is written down.

### 3. Hold one house style

New and existing commands are brought to the same rules:

- **Naming.** `noun verb` (`text add`, `history undo`), nouns matching the tab names users see.
- **Targets.** `--file PATH` for one item, `--scope current|selection|filtered|picked|all` for many.
- **Safety.** `--dry-run` on anything that changes more than one item.
- **Time.** Edited seconds, as `timeline` uses, with source seconds reported alongside where both exist.
- **Results.** The versioned JSON envelope, with stable field names and the changed state in the result.
- **Errors.** Existing `E_…` codes; a new code only for a new kind of failure.
- **History.** A CLI edit is one transaction, the same as its app equivalent.
- **Discovery.** Every command appears in `capabilities` and in `--help`.

### 4. Keep it from regressing

A test reads the inventory data and fails when:

- a `ShortcutAction` or Automation step kind has neither a command nor an exemption;
- a command in the contract is missing from `capabilities` or `CLI.md`;
- an exemption has no reason.

After this pass, adding an action without a CLI route breaks the build, so parity is kept by every later feature.

## Planned commands

Subject to the stage 1 audit.

```sh
lutty-cli --workspace "$session" picture show [--file PATH]
lutty-cli --workspace "$session" picture set JSON [--scope SCOPE]
lutty-cli --workspace "$session" picture reset [--scope SCOPE]

lutty-cli --workspace "$session" text list
lutty-cli --workspace "$session" text add [--preset NAME] [--content TEXT] [--x X --y Y] [--start S --end S]
lutty-cli --workspace "$session" text set ID JSON
lutty-cli --workspace "$session" text remove ID

lutty-cli --workspace "$session" style layers list
lutty-cli --workspace "$session" style layers add LOOK [--strength N] [--at INDEX]
lutty-cli --workspace "$session" style layers set ID JSON
lutty-cli --workspace "$session" style layers move ID INDEX
lutty-cli --workspace "$session" style layers remove ID
lutty-cli --workspace "$session" style layers mask ID [--image PATH | --clear] [--invert] [--feather N]

lutty-cli --workspace "$session" history list
lutty-cli --workspace "$session" history undo [--scope EDIT_SCOPE] [--to SEQUENCE]
lutty-cli --workspace "$session" history redo

lutty-cli jobs list [--kind KIND]
lutty-cli jobs cancel ID
lutty-cli --workspace "$session" export quick [--scope SCOPE]
```

`picture set` takes the same keys the recipe format uses, so nothing new is invented. A brush mask is given as a greyscale image, since a stroke cannot be typed.

## Exemptions expected

To be confirmed in stage 2, each with its reason recorded:

- **Apple Photos import and save.** They use the system picker and Photos permission tied to the app.
- **Purely visual state.** Tooltips, hover previews, window layout.
- **Live capture.** `record run` exists, but device permission belongs to whatever runs it; plan 82 documents the limit.
- **Going on air.** Stream is an app action reached through `ui action`.

## Verification

- **The parity test** described above, in the fast test tier.
- **One scenario per new command** in `Scripts/test_cli.py`: run it, read the state back, undo it, read again.
- **App and CLI agree.** For picture, text and layers, the same change made through `ui action` and through the new command gives the same saved edit and the same rendered frame.
- **Round trips.** `picture show` output fed to `picture set` on another file reproduces the look.
- **Docs.** `CLI.md` regenerated from the contract where it lists commands; the outstanding `CLI.md` items in `OPEN_ISSUES.md` section 4 are cleared in the same pass.
- **Build and test** with the shared flags in `AGENTS.md`. Only the coordinator runs the full CLI suite.

## How the work is split

Following `AGENTS.md`:

1. **Audit.** One research agent reads the contract, the action registry and the workspace model and writes the inventory. No building.
2. **Decide.** The coordinator and owner mark each row add, extend or exempt.
3. **Build in command groups.** At most two agents that compile at a time, each owning one group's files: for example `text` and `history`, then `style layers` and `picture`. `Contract.swift` and `WorkspaceOperation.swift` are shared, so each agent gets a named region and the coordinator merges.
4. **Docs once.** Agents list `CLI.md` changes in their reports; the coordinator applies them.

## Stages

1. **Inventory.** The table, the data file, and the parity test in report-only mode.
2. **Decisions.** Add, extend or exempt for every row.
3. **Core gaps.** Picture, text, style layers, history.
4. **Remaining gaps.** Jobs, quick export, batch state, and anything the inventory finds.
5. **New-plan commands.** Confirm or complete each promised command.
6. **Lock.** Turn the parity test on as a failing check. Regenerate `CLI.md`.

Size: **M–L**, depending on what stage 1 finds.

## Risks and open questions

- **The inventory may be larger than the table above.** It was made from the contract alone. Budget for more rows.
- **`WorkspaceOperation.swift` is over 1,000 lines** and every group touches it. Split it by command group first, or agents will collide. *Done:* the dispatch switch stays in `WorkspaceOperation.swift`; helpers live in `WorkspaceOperation+Media/Looks/Edits/View/Timeline/Export.swift`.
- **App and CLI use different state.** The CLI works on a workspace file and the app on its library. Parity means the same edit model and results, not the same storage; the pass should not try to merge them.
- **Brush masks as images** lose stroke history. Acceptable for automation; noted in the docs.
- **Exemptions can become an escape hatch.** Each needs the owner's agreement, not just a written reason.
