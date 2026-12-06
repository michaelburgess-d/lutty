# Triage brief: Lutty UX review

You are triaging twelve expert UX/HCI review reports on Lutty, a macOS photo and video editor. The owner will read your result before anything is turned into `-NEXT` plans. Your job is to merge, de-duplicate, verify and prioritise.

**Keep every good recommendation.** The owner explicitly asked for this. Merge duplicates into one item that credits every source and keeps the best details from each. Exclude an item only when one of these applies:
- it is factually wrong about the app (check the screenshots or the code);
- it conflicts with a constraint below;
- it is already implemented;
- it is purely visual or theme work.

List every excluded item with its reason in an appendix, so nothing is lost silently.

## Inputs

- **Reports:** `/Users/michael/repo/lutty/.build/ui-capture/reviews/*.md`, except `BRIEF.md`, `AREAS.md`, `TRIAGE-BRIEF.md` and `TRIAGE.md`. The reports are A-shell, B-media, C-preview, D-timeline, E-styles, F-picture, G-audio-text, H-record-unify, I-batch-export, J-settings-help, K-language-menus and L-complex-state.
- **Reviewer context:** `BRIEF.md` and `AREAS.md` in the same folder say what the reviewers were asked.
- **Evidence:** `/Users/michael/repo/lutty/.build/ui-capture/tour-0.10.0/`, with `MANIFEST.md`, `shots/`, `crops/`, `ax/` and `menus/`. Spot-check claims that look surprising, and every finding rated critical.
- **Repo:** `/Users/michael/repo/lutty`, read-only.
  - `Plans/README.md` and the plans it lists, especially `97-ui-polish-pass-NEXT.md`, `ui-foundation-proposal-NEXT.md`, `96-settings-and-configuration-pass-NEXT.md`, `98-help-and-tutorials-pass-NEXT.md`, `93-command-palette-NEXT.md`, `62-visual-nle-timeline-NEXT.md`, `56-*`, `57-*`, `58-*`, `59-*` and `34-*`.
  - `OPEN_ISSUES.md`, `DESIGN.md` and `README.md`.
  - `Sources/LuttyApp/`, to verify behaviour.

## Constraints a recommendation must respect

- **Look and feel:** keep the visual style the same: dark theme, typography, iconography, the inspector-and-rail layout idiom and the brand. Structure, behaviour, labels, ordering, defaults and disclosure may change.
- **Parity:** anything a user commits must stay undoable, recorded by Automation and available from the CLI. Flag recommendations with CLI or Automation implications.
- **Preview and export:** they must render the same pixels.

## Coherence across the overhaul

The owner wants the plans that come out of this to read as **one coherent UX overhaul**, not twelve local fixes. Before merging individual items, read all twelve reports and look for recurring patterns:
- the same problem appearing in different tabs, such as mode entry and exit, empty states, reset affordances, summaries in collapsed headers, icon-only controls, naming drift, hidden gestures, and selection versus the current file;
- the same solution proposed in different words;
- local recommendations that would contradict each other if built separately.

Turn those patterns into a small set of **shared UX principles and reusable patterns**. Examples: one disclosure model (levels 0, 1 and 2) used by every tab; one way to show "what is applied here"; one mode bar for brush, crop and retouch; one glossary; and one reset and undo grammar. Define each pattern once and point the per-tab items at it, so that a tab-level item implements a shared pattern rather than inventing its own. Where reviewers propose different variants of the same pattern, pick the strongest or synthesise one, and say why.

Shape the plan structure around this: foundations (patterns, glossary, disclosure model) that per-area plans depend on, then per-area work that applies them. Note the dependencies so the plans can be built in a sensible order.

## Output

Write `/Users/michael/repo/lutty/.build/ui-capture/reviews/TRIAGE.md` with these sections.

1. **Executive summary:** at most 10 bullets, covering the biggest cross-cutting themes and the 5 changes with the most effect.
2. **Shared UX principles and patterns:** the coherent framework derived from the recurring patterns. For each pattern give a short definition, the problem it solves, the reports it came from, and the tabs and areas that must adopt it.
3. **Themes:** cross-cutting patterns seen in several reports, for example vocabulary drift, the progressive disclosure model, mode visibility and the empty first run. For each, name the reports and list the merged items that implement it.
4. **Merged recommendations:** a table or numbered list in which every item has:
   - an ID (`UX-NNN`) and a title;
   - the shared pattern it implements, if any;
   - its source IDs (for example `E-styles-03, K-language-menus-07`);
   - severity: critical, major, minor or polish;
   - effort: S, M or L;
   - a confidence check: `verified` (you looked), `plausible`, or `disputed` (and why);
   - a one-paragraph recommendation that is concrete and buildable;
   - any CLI, Automation or undo implications;
   - the existing plan it extends, if any;
   - **a proposed destination:** an existing `-NEXT` plan to extend (name it) or a new plan (proposed filename and title).

   Group items by destination plan.
5. **Proposed plan changes:** for each existing `-NEXT` plan, the items to add. For each new plan you propose, give the filename, title, scope paragraph and item list. Prefer extending existing plans where they fit, and keep new plans coherent and few. Include a foundations plan for the shared patterns if one is needed, and show the dependency order between plans.
6. **Suggested sequencing:** quick wins first (S effort with major or critical severity), then foundations that unblock other items, such as a glossary or the disclosure model, then the rest.
7. **Conflicts and decisions for the owner:** places where reviewers disagree, or where a choice is the owner's to make. Present the options neutrally.
8. **Appendix: excluded items**, each with its reason. Also list "captures wanted" requests from the reports, merged.

**Rules.**
- **Read-only:** don't edit any file except `TRIAGE.md`. No git and no builds.
- **Final message:** your final message should contain the executive summary, the shared principles and patterns, the themes, a compact list of every merged item (ID, title, severity, effort, destination), the proposed plan changes, the owner decisions and the count of excluded items. Leave out the full paragraphs. Make it readable in a terminal.
