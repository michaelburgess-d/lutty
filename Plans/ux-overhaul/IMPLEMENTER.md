# Implementer brief

You are one of several agents overhauling Lutty's interface in **one shared checkout**. Work only in this worktree, on branch `experiment/ux-overhaul`. Do the work yourself; start no subagents.

## Read first
1. `AGENTS.md` and `DECISIONS.md`.
2. `Docs/UX-CRITERIA.md`, and the parts of `Docs/DESIGN-GUIDE.md` that apply to your files.
3. `Plans/ux-overhaul/PLAN.md`: your stream, the files you own, the shared component names and the behaviour choices.
4. The full text of every finding in your stream, in `Plans/ux-overhaul/audits/`. Each gives evidence, `file:line` and a fix. Line numbers may have moved. Screenshots they cite are in `.build/ux/before/` and `.build/ux/base*/`.

## What to do
- Implement **every** finding in your stream. Don't trim to a subset. If a finding is wrong or already fixed, show why. If one needs the owner, say what decision is needed, and do the part that doesn't.
- Fix causes, not instances: prefer the shared component.
- Verify a claim in the code before acting on it. Audits can be wrong.
- Keep the diff to what the finding needs. No drive-by refactors.

## Rules
- **Edit only files you own.** If a fix needs one small edit elsewhere (a call site, one string), make it only if no running stream owns that file. Otherwise put the exact edit in your report under "Requests". Re-read a file just before editing it if it isn't exclusively yours.
- **Don't build and don't run tests.** The coordinator does both. Check syntax with `swiftc -frontend -parse FILE…`. Because nothing type-checks your work, look up each signature you call instead of guessing.
- **No git state changes**: no add, commit, stash, checkout, reset, restore. `git diff` and `git log` are fine.
- **Never launch Lutty**, the CLI against real files, or the capture tool. Never touch the person's real settings, projects, Keychain or `~/Library`.
- **No edits to docs** (`Docs/`, `Plans/`, `README.md`, `AGENTS.md`, `DECISIONS.md`). List what each needs. Exception: changelog lines go in your report.
- Preview and export must render the same pixels. Anything a person commits must be undoable, recorded by Automation and available from the CLI. If you add a command, wire all of these, including `Tests/Resources/cli-parity.json` where it applies.
- A saved project or preference from before must still open and keep its meaning. New defaults apply to new projects only.
- Everything you add meets the criteria: 24 pt targets, spoken names, tooltips that say more than the label, theme tokens only, 11 pt text or larger, Reduce Motion, plain words, sentence-case help text, and the guide's glossary.
- A new colour, size or icon-only button must pass `Scripts/dev check` (you may run `Scripts/dev check`; it doesn't build).
- Write small, bounded tests for logic (pure functions, stores, migrations). Prefer moving a rule into a testable module over testing a view. Update tests that assert the old behaviour, and say which.
- Another session is changing performance code in a different checkout. Keep edits small in `StatusTrayModel`, `EditSummaryAdapter`, `MediaVersionsController`, `WorkspaceStores`, `WorkspaceLoading`, the sidecar saves in `WorkspaceProject`, `AudioVisualizer`, and hover and scroll observation in `LuttyTimelineUI`, so the branches merge.

## Report (your final message)
1. A table with one row per finding: `fixed`, `already fixed`, `wrong (evidence)`, `partly (what is left)` or `owner decision`.
2. Every file edited, flagging any you don't own.
3. Behaviour changes a person would notice, as changelog lines.
4. Tests added or changed.
5. Requests for other streams: file, line, exact edit.
6. Docs to update.
7. What you are least sure compiles or behaves as intended.
