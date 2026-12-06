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
3. **Put the action on the thing it changes.** Give frequent actions an obvious control where the user is working. Keep a discoverable home in the relevant tab or inspector pane as well, so users can see what the app offers. Use the same action name, icon and state in both places. The same kind of control is in the same position on every tab.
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

### Focused control placement review

Run a **Fable 5.2 UI review at medium reasoning effort** as a targeted Next task. Give the reviewer current native captures and realistic tasks for photo review and cropping, clip trimming and retiming, reel assembly, and teaching with a recording or live scene. Use mockups or plan layouts for unbuilt screens and identify those as proposals in the findings.

Look for actions people reach for repeatedly while looking at a specific image, timeline range, reel card or live preview. Recommend where to put each local control and where it should also appear in its tab or inspector pane. Default to unobtrusive, recognisable icons with concise tooltips and accessible names. Include shortcuts in tooltips where available. Reserve visibly labelled buttons for a key action in the tab or when the icon's meaning is unclear. Keep the icon visible in the relevant state so the user can find it before hovering. Use selection, focus or editing mode to reveal less frequent local controls. Check normal and narrow layouts, keyboard and VoiceOver access, and space for the picture and timeline.

#### Workflow changes to review

1. **Make the target easy to read.** Clearly distinguish the previewed file, picks, Batch selection and reel membership using existing selection indicators and familiar icons. Use a single compact count beside Batch actions when hidden selections matter, such as **12 selected · 3 hidden**, with **Show Selected** within reach. Put the full action and scope in the tooltip or accessible description. Keep the scope apparent with the Selection section collapsed.
2. **Keep common actions near their targets.** Review the click, double-click and hover behaviour of style tiles. Make adding to or replacing the look explicit in the active tile or layer controls where the distinction matters. Put Crop by the image, Trim by the selected range, and Mark by the live preview. Keep the matching controls discoverable in their panes and keep local control positions steady during an edit.
3. **Keep photo review moving.** Make Pick, Enhance, Crop and Next Unreviewed reachable from the preview or tray and by keyboard. Preserve the tray position and filter while moving through the shoot. Put review progress in one existing status area, with a compact count when useful.
4. **Restore the working context.** When a folder or project reopens, restore the last item, playhead, filter and selection where possible. Use a single resume affordance when a specific next step helps, such as returning to a lesson's retake mark. In an active crop or similar edit, keep the target and Apply or Cancel easy to recognise.
5. **Show feedback once, near the action.** Reuse Enhance result chips and the Jobs state. Show meaningful changes, pending work and Undo in one result area. On export completion, offer Reveal and Share beside the result. Reserve prominent interruptions for decisions such as a missing mic before recording.
6. **Keep live controls steady.** Use the same scene order and positions for Mark and Retake from Here across Capture and Stream. Distinguish microphone, recording and On Air states with icons and accessible names. Show a short status label wherever a mistaken reading could affect the session. Bring the marks into view when opening the recording for review.

For each finding, record the task, the current steps, the proposed local and pane entry points, what loses space or moves into disclosure, and the expected improvement. Include representative before and proposed layouts. Carry the findings into the full polish pass and verify the implemented changes against the same tasks.

Ask the reviewer to finish ten travel photos, add three ranges to a reel, and return to an interrupted lesson review and find the retake. At each step, check whether the active item and action scope are apparent, whether the next control has an obvious home, and whether a tooltip or visible label is needed to explain it. Repeat at the narrow window width.

#### Preview, status bar and media selector

Apply these changes to the shared layout from Plans 56 and 57:

- **Preview Info.** Right-click anywhere on the preview background or image to open a preview menu with **Show Info** or **Hide Info**. Keep overlay-specific actions on the Info box and text-specific actions on a text overlay. Add an **Info** visibility icon immediately before **Timeline** in the status tray. Both entry points share the saved Info visibility setting, including when the box is hidden.
- **Inspector.** Put an always-available show/hide control at the far right of the status bar. It uses the same action and preference as **Expand Preview**, the View menu and the shortcut. Use the status bar as the on-screen home for this control on every tab, including when the inspector is hidden.
- **Quick Actions.** Move **Enhance** and **Clean Up** out of the preview controls. Give them a compact **Quick Actions** section in Media, with the existing Enhance shortcut and result controls and the existing Clean Up handoff to Generation. Keep this section scoped to actions on the current item. The placement decision supersedes the preview-button placement in Plan 90.
- **Selection.** Move Media's **Select Picks**, **Select Shown** and **Clear Selection** controls to the shared media selector, with its selection count and filter controls. Reuse selector controls already present in Grid, and keep the same commands reachable in Strip. Preserve the shared selection, including how filtering affects visible and selected counts. Keep Clear Filters beside the filter itself.
- **Strip and Grid.** Remove Rows as a selectable layout. Restore old Rows preferences as Strip, and update layout cycling, shortcuts, CLI behaviour and Help to reflect Strip and Grid. Use the scissors and audio controls in the row above as the reference for the selector icons' weight, size and hit targets. Align the two rows and check both layouts at narrow widths.
- **Menu audit.** Inventory menus and popovers across the app. When a menu holds a few straightforward actions, try compact inline icons with tooltips at the target and check that they fit without crowding. Use preview context menus for canvas options and keep menus or popovers for genuinely configurable groups, long lists and complex choices. Preserve the menu-bar and keyboard paths for the same actions.

Run the [playback response investigation](99-robustness-performance-and-code-quality-pass-NEXT.md#playback-response-investigation) as an early Next performance item so the player improvements can be measured separately from layout changes.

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
- **Context menus:** use the menu audit above to decide where a context menu helps. Keep related actions ordered consistently.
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
