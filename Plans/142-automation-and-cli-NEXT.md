# 142 · Make edits reproducible in the app, CLI and Automation

**NEXT · L.** A script should be able to inspect an open shoot, propose changes, show proofs and apply the reviewed set without guessing what the app saved. Start with the existing command registry, Automation steps and project writer.

**Close the gaps, first version built on 25 December 2026.** `lutty-cli` reads a project that is open in Lutty as it was last saved and says so in a `note`, instead of refusing. Workflows record Composite scene and title card edits. Four parity notes that were out of date are corrected. Still refused while the project is open: anything that writes, and exports. `help COMMAND` and `help --all` give each command’s arguments, options, project kinds and whether it changes anything saved, and `help --all` also lists every error code. Not built: argument units, ranges and result formats in that list, and the read, propose, approve and apply steps.

## Close the gaps

1. Reconcile the [inventory](../Tests/Resources/cli-parity.json) with actual behaviour. Group partial entries by operation and recheck exemptions. An inventory row can describe the same gap as several other rows. Verify by dispatching the command against a disposable project, checking saved decisions and rendering a result. Keep command/documentation coverage distinct from edit parity.
2. Wire the dormant `ShotGradingCommands` through registration, read-only classification, dispatch, timeline mutations, preview and export. Cover selection clearing, remembered Auto reset and recording of Composite layout and title edits. Check each compound operation's undo and redo. Add a failing check for newly unmapped committed edits, with reasons for genuine UI-only actions.
3. Publish a machine-readable capability inventory from the same descriptors as Help. Include argument types, ranges, units, defaults, project kinds, prerequisites, mutation scope, dry-run support, result schema and stable error codes. Test examples against the actual command parser.

## Read, propose, approve, apply

- Give the active writer a way to publish a consistent immutable read snapshot with a revision. Include pending edits only when captured coherently. Identify whether a reader sees saved or current state. Never bypass the exclusive writer lock or copy a live SQLite file piecemeal. Fail clearly if a snapshot cannot be made.
- A dry run resolves the selection to ordered source/version IDs. Return the base revision, affected fields, missing resources, warnings, output paths and collisions. Produce optional local contact sheets and before/after proofs with explicit destination and time. Mark stale plans on source, model, edit or selection changes.
- Route apply through the sole writer. Recheck the revision and expected effects, then commit the reviewed mutations in one undoable transaction. Roll back partial edits on error. Treat publication as a distinct staged action with per-file results. Never imply that Undo retracts a shared file. Expose [inspection reports](99-robustness-performance-and-code-quality-pass-NEXT.md).
- Once the CLI contract is stable, prototype an optional local MCP adapter for capabilities, search, planning, proof, approved apply and inspection. Use the same handlers and project scope. Start read-only. Explicitly distinguish editing, exporting and external sharing. No generic shell or arbitrary file interface.

## Acceptance

Extend CLI scenarios for an open project, stale plan after GUI edit, changed media, interrupted apply, duplicate submission and undo after reopen where history is persisted. Replay an equivalent app recording into a clean project. Compare the resulting edit, rendered frame and level. Check no edits, selection changes or output writes during a dry run apart from explicitly requested proof files. Show a clear conflict instead of silently applying a different selection.

## One review pattern across the three journeys

Use existing project commands for individual edits. The three guided entry points should present the same sequence of operations in Help and the app. Keep a concrete example for each under `lutty-cli help`. An optional adapter must not be required to run them.

| Workflow | Proof before apply | What stays fixed on regeneration |
|---|---|---|
| [Finish Shoot](149-finish-shoot-NEXT.md) | Contact sheet, disputed picks, crop variants and Reel timing | Keepers, local look exceptions and pinned ranges |
| [Finish Recording](178-finish-recording-NEXT.md) | Playable joins, approved words, chapter times and private-content warnings | Protected speech, replacement takes and approved layouts |
| [Make Collection](179-make-collection-NEXT.md) | Facing pages, exact frame times and delivery list | Selected frames, pinned pairs and per-placement overrides |

Round-trip one approved draft through app and CLI per journey. Compare published content with the reviewed revision. Reopening an approved draft must not require rerunning inference. Reject a changed dependency that cannot reproduce it. Replaying a saved edit must never arm capture or trigger external sharing.
