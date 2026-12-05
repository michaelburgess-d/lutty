# UI Polish Pass

A deep review of the whole interface once the new features exist: every screen, every state and the common workflows end to end, judged against written principles. It produces a findings list and fixes all of it, so the app feels like one tool designed at once and not a set of tabs added over time.

It is the third closing pass, after [95 CLI parity](95-cli-parity-pass.md) and [96 Settings](96-settings-and-configuration-pass-NEXT.md), and before [98 Help and tutorials](98-help-and-tutorials-pass-NEXT.md), which documents the interface this pass settles.

## Why

Lutty's aim is very fast editing in one place, with everything where you expect it, and automatic results followed by small tweaks. Each feature plan designs its own screen. Nothing yet checks the whole: whether the same thing is called the same name everywhere, looks the same, and takes the fewest steps.

The plans added on 4 December widen the surface a great deal: a Record tab with three subtabs, moments on the timeline, an Enhance bar, a command palette, grouping and stacks in Media, a retouch mode, and a settings screen that grows from three sections to about a dozen.

### What the code shows today

- **A small theme exists.** `LuttyTheme` defines four fonts (body 15, secondary 13, section 16, title 23), surface colours for two appearances (Near Black and Graphite), primary, secondary and accent colours, and two layout sizes.
- **It is not used everywhere.** Views set fonts directly in places, for example `.font(.system(size: 10))` and `.font(.system(size: 9))` on tiles and storyboard captions, and corner radii of 3 and 4 appear as literals.
- **Shared controls exist:** `LuttyIconButton`, `LuttyPicker`, `LuttySegments`, `LuttyIconMenu` and `OptionTooltip`.
- **Accessibility is partial.** There are about 95 accessibility labels across the app, and almost no handling of Reduce Motion or Increase Contrast.
- **Screens can be captured without a person.** `lutty-cli ui screenshot --page …` and the CLI's visual suite write an image of each tab.

These are observations from reading and searching the code, not a review. Stage 1 is the review.

## Principles to judge against

Written down first, so findings are judgements against a standard and not taste.

### Lutty's own

1. **One window, folder in, file out.** No step should need another app.
2. **Automatic first, then a small tweak.** Every automatic result shows what it did and offers the control that changes it, one step away.
3. **Everything in the right place.** A control lives with the thing it changes. The same kind of control is in the same position on every tab.
4. **Fast.** The common path has the fewest steps, a shortcut, and no waiting without feedback.
5. **Nothing is lost.** Every change can be undone; nothing destructive happens without a way back.

### General usability

6. **Show what is happening:** progress, background work, what is selected, what mode you are in.
7. **Speak the user's language:** one word per concept, plain labels, real units.
8. **Be consistent** within the app and with macOS conventions for menus, shortcuts, focus, drag and drop, and context menus.
9. **Prevent mistakes** before reporting them; when something fails, say what happened and offer the next step.
10. **Recognition over recall:** visible options, sensible defaults, recent choices.
11. **Serve beginners and experts:** discoverable by pointer, quick by keyboard.
12. **Leave out what is not needed.** Every control competes for attention.
13. **Usable by everyone:** keyboard only, VoiceOver, sufficient contrast, reduced motion, no meaning carried by colour alone.

## What is reviewed

### 1. Screen and state atlas

Capture every page and subtab in every meaningful state, in both appearances:

- empty, loading, populated, error, and working in the background;
- narrow and wide windows, and the smallest supported size;
- still, video and mixed selections;
- each inspector section open.

The atlas is a folder of images with an index. It is the evidence for the review and the baseline for comparing afterwards.

### 2. Consistency

- **Tokens.** Find every font, colour, spacing, radius and control size set outside the theme. Extend the theme with what is missing: a spacing scale, radii, a caption font, colours for success, warning and error, control heights, and animation timings.
- **Components.** List every button, picker, slider, toggle, menu, disclosure, list row, tile, badge, chip and sheet. Each kind should have one implementation. Replace one-offs.
- **Layout.** The same order inside every inspector: what it is, automatic action, main controls, advanced disclosure, reset. The same placement for search, sort and filters in every browser (Media, Batch, Unify, Record sources).
- **Words.** A glossary of terms with the single approved name for each ("Styles" in the interface where code says looks; Pick and Reject; Moments; Composite). Sentence case. One tooltip pattern: title, then one line of detail.
- **Icons.** One symbol per meaning, used everywhere it appears.
- **Appearances.** Every screen correct in Near Black and Graphite.

### 3. Workflows

Walk each end to end, counting clicks, key presses, tab changes and waits, and noting every hesitation:

| Workflow | Starts | Ends |
|---|---|---|
| Style one photo | Open a RAW | Exported JPEG |
| Fix and trim a clip | Open a clip | Exported video with a cut, colour and clean sound |
| Cull and batch a shoot | Open a folder of 200 | Picks exported with one look |
| Folder to film | Open a folder of clips | A Unify film, tweaked and exported |
| Find the good part of a long clip | Open a 20-minute clip | That part cut out and exported |
| Add a title and watermark | An edited clip | The same clip with text |
| Apply one edit to many | One edited item | Twenty matching items |
| Record a talk | Record tab | Composited export |
| Tidy a meeting recording | One Zoom export | A cleaned, re-laid-out video |
| Present live | Record tab | On air in a call |
| Set the app up | First launch | Preferred settings and shortcuts |

Each gets a target: the fewest steps that could work. The gap between target and actual is a finding.

### 4. Structure

- Tab order and grouping on the rail, with Record added.
- What belongs on a tab, in an inspector section, in a menu, or only in the palette.
- **Menu bar completeness:** every action appears in a menu with its shortcut.
- **Context menus:** present on every tile, segment, layer and overlay, with the same order of items.
- Whether the Enhance bar, Jobs, History and the palette overlap or compete.

### 5. Feedback and states

- Every action that takes over half a second shows progress, and can be cancelled if it takes over a few seconds.
- Every empty state says what goes here and offers the next action.
- Every error names the cause and a remedy, in the same visual form.
- Destructive actions use one confirmation pattern, or are simply undoable.
- Background work is visible in Jobs and never silent.
- Show the running app's version at the bottom left of the status bar. Read it from the app bundle so it matches the installed release.

### 6. Accessibility

- Every control has a label, a value where it has one, and a hint where the action is not obvious.
- Full keyboard reach: tab order, focus rings, no pointer-only actions.
- Contrast measured for text and controls on every surface in both appearances.
- Reduce Motion, Increase Contrast and Differentiate Without Colour respected.
- Hit targets large enough; timeline and lane handles reachable by keyboard.

### 7. Interaction detail

- Sliders: drag, scroll, type a value, reset, undo as one step. The same on every slider.
- Selection: click, shift, command, select all, and what "current" means with several selected.
- Drag and drop: what can be dropped where, with a visible target.
- Hover previews and tooltips: timing and when they dismiss.
- Viewer: zoom, pan, compare, full screen, and which mode owns the pointer.
- Small system feedback from [plan 94](94-macos-platform-apis-NEXT.md): a trackpad tick when a crop, slider or timeline handle snaps; export and render progress on the Dock icon; a notification when a long job finishes while Lutty is in the background.

Latency itself (how long a slider frame or a scrub takes) is measured in [plan 99](99-robustness-performance-and-code-quality-pass-NEXT.md). This pass records where slowness is felt.

## Deliverables

1. **The atlas**, before and after.
2. **A findings list** in `OPEN_ISSUES.md`: each finding with the screen, the principle it breaks, a severity, and the fix.
3. **An extended theme and a component guide** in `DESIGN.md`.
4. **A glossary** of interface terms.
5. **The fixes.**
6. **A check** that flags fonts, colours and radii set outside the theme, so drift is caught later.

**Every finding is fixed, or declined by the owner with a reason.** Findings are put in order, not cut for size.

## How the work is split

Following `AGENTS.md`:

1. **Capture.** The coordinator builds the app once and captures the atlas.
2. **Review.** Research agents that do not build, each given the principles, the atlas and one area: consistency; workflows; accessibility; structure and states. A second, independent reviewer per area, given the screens and not the first reviewer's conclusions.
3. **Merge.** The coordinator checks findings against the code, removes duplicates, and orders them.
4. **Theme and components first.** One agent extends the theme and shared controls, so later fixes have something to use.
5. **Fix by screen.** At most two agents that compile at a time, each owning one screen's files. `LuttyApp.swift` is touched only when needed and in grouped edits.
6. **Re-capture and compare.**

Agents cannot launch the app or judge motion, focus behaviour or VoiceOver. Those items go on a checklist for a person, and are recorded as done or not done.

## Verification

- **Atlas comparison.** Every changed screen is re-captured; unintended changes elsewhere are caught by the visual suite.
- **Theme check.** The scan for literals outside the theme reports none, or only listed exceptions.
- **Workflow counts.** Each workflow is walked again and its step count recorded against its target.
- **Accessibility audit.** Labels present on every control (checked in code); contrast figures recorded; the keyboard and VoiceOver checklist completed by a person.
- **Glossary check.** A scan for retired terms in interface strings.
- **No behaviour change.** The Swift and CLI suites pass unchanged; this pass alters presentation, not results.

## Stages

1. **Principles and atlas.**
2. **Review and findings.**
3. **Theme, components and glossary.**
4. **Fixes: consistency,** screen by screen.
5. **Fixes: workflows and structure.**
6. **Fixes: states and accessibility.**
7. **Re-capture, re-walk, and the hands-on checklist.**

Size: **L**.

## Risks and open questions

- **Scope.** A whole-app review finds a lot. The rule is to sequence, not to drop. Stages 4 to 6 can each ship alone.
- **Churn against feature work.** Polishing a screen that is still being built wastes effort, which is why this runs after the features.
- **Structure changes move things people have learned.** Changes to tab order or control placement need the owner's agreement, one by one.
- **Reviews by reading images miss motion and feel.** The hands-on checklist is part of the pass, not an optional extra.
- **`LuttyApp.swift`.** Much page code lives in one 3,700-line file. Splitting it is plan 99's job, but doing that split first would make this pass cheaper. Decide the order.
