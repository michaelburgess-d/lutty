# Help, Tutorials and Onboarding

> **Status:** Proposed — extended from the UX review of v0.10.0 (228), approved 6 Dec 2026. Runs after [65 UX foundations](65-ux-foundations-UI-NEXT.md) and the rest of the `-UI-NEXT` overhaul settle (What's New and the first-run guide may start earlier, after [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) and [96](96-settings-and-configuration-pass-UI-NEXT.md)).

Write the guided tutorials, in-place help and written documentation for everything added since the first two tutorials, and extend the tutorial system so it can teach them. It runs after the interface is settled, so nothing is documented twice.

It is the closing documentation and learning pass, running after [65 UX foundations](65-ux-foundations-UI-NEXT.md) and the rest of the `-UI-NEXT` set ([97 UI polish](97-ui-polish-pass-LATER.md) is deferred, and its principles, glossary and component guide moved into plan 65) and before [99 Robustness, performance and code quality](99-robustness-performance-and-code-quality-pass-NEXT.md).

## Why

Lutty has a Help page with two guided tutorials: **Edit a Video** and **Style a Photo**. *(By v0.10.0 this had grown to nine flat tutorials; see the UX overhaul below.)* A tutorial is a list of steps, each tied to an action the user performs, and the CLI can list, show and verify them. The step kinds are few: open a tab, pick an example, play, scrub, split, style, crop, pick a preset, export.

That covers a fraction of the app now and far less after the planned work: Unify, Batch, Automation, AI Generation, audio, text, culling, moments, Enhance, Composite, Record and Stream have no tutorial. The written docs are also behind: `OPEN_ISSUES.md` section 4 lists changes not yet in `README.md`, `CLI.md` and `DESIGN.md`.

## Three layers of help

| Layer | Answers | Form |
|---|---|---|
| **In place** | "What does this control do?" | Tooltips, empty states, a help link on each inspector section |
| **Guided** | "How do I do this job?" | Step-by-step tutorials on real sample media |
| **Reference** | "What are all the options?" | `README.md`, `CLI.md`, the settings reference, shortcut list |

Good in-place help means fewer tutorials are needed. This pass does all three.

## Tutorials to write

Each teaches one job from start to finish, in under about three minutes, on bundled samples. *(Display terminology across all tutorials follows the [65 UX foundations](65-ux-foundations-UI-NEXT.md) UX-001/UX-002 glossary: Shot, Enhance, Auto Adjust, Normalise Source, Input Profile, Remember My Tweaks, Record Steps, Reel, etc.)*

| Tutorial | Teaches | Depends on |
|---|---|---|
| Edit a Video | Exists; review after polish | — |
| Style a Photo | Exists; review after polish | — |
| One-Key Enhance | Enhance, chips, compare, My Auto *(Remember My Tweaks)* | 90, 92 |
| Match a Set | Copy and paste edits, same as previous, recipes | 91 |
| Fix the Sound | Loudness, denoise, voice, match audio | 22 |
| Add Titles and a Watermark | Text presets, tokens, timing | — |
| Remove a Blemish | Retouch | 13 *(now 14)* |
| Cull a Shoot | Pick and reject, stacks, batch export | 51 |
| Organise a Folder | Sort, group by day and place, versions, junk | 53 |
| Find the Good Parts | Moments by hand and automatic, keep only moments | 54 |
| Folder to Film | Unify with Auto, tweak the storyboard *(Reel)*, parts | 70, 71 |
| Record a Talk | Capture sources, cues, review | 82 |
| Composite a Talk | Layouts, switching, title cards | 80 |
| Tidy a Meeting Recording | Regions, clean-up presets | 81 |
| Present Live | Stream size, on air, connect to a call | 83 |
| Repeat Your Work | Automation recording *(Record Steps)*, workflows, Batch | — |
| Find Anything | Command palette, shortcuts, settings | [93](93-command-palette-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md) |
| Generate with AI | Keys, budget, review cost | — |

A tutorial is written only when its feature has shipped. The list is the full set, not one release. *(See [UX-218](#ux-218--tutorials-for-smart-masks-and-depth-blur) below for the two bundled-model tutorials from plans 10 and 11.)*

## Extending the tutorial system

### More kinds of step

Today's fixed list of step kinds cannot describe the new features. Replace it with general kinds:

- **Do an action:** any named action from the action registry, so every shortcut and palette entry can be a step.
- **Use a control:** a named control reaches a value or a range ("set Warmth above 0").
- **Reach a state:** something becomes true ("two moments are kept", "one segment is locked").
- **Go somewhere:** a tab, a subtab or an inspector section.
- **Read:** an explanation with no action, sparingly.

The existing kinds become cases of these, so the two current tutorials keep working.

### Pointing at things

Steps highlight a control through the anchor system the tutorials already use, which marks about a dozen controls. [Plan 93](93-command-palette-UI-NEXT.md) and [plan 65](65-ux-foundations-UI-NEXT.md) (which absorbs deferred [plan 97](97-ui-polish-pass-LATER.md)) extend anchors to every control; this pass relies on that.

### Samples

- **Existing samples** cover stills and single clips.
- **A small folder set** for organising, moments and Unify: a few short clips with different dates, places and one duplicate, generated or CC0.
- **A sample session** for Composite and Stream: short camera, screen and slide clips with a manifest, so those tutorials work with no camera or permissions.
- **Record** needs real devices. Its tutorial asks for permission, explains each prompt, and offers the sample session if permission is refused or no camera exists.

All samples must be small and licensed for redistribution, like the current ones.

### Behaviour

- A tutorial can be left and resumed.
- It never changes the user's own files: it works on copies of samples *(extended to user drafts and reels in [UX-287](#ux-287--guided-tutorials-never-touch-the-users-work-and-recover-from-detours))*.
- A step that cannot be completed (a missing model, a refused permission) offers a way past, not a dead end *(implemented with Skip Step in [UX-128](#ux-128--a-tutorial-curriculum-order-progress-resume))*.
- Finishing shows what was learned and the next suggested tutorial *(updated to finish in place on the coach card in [UX-128](#ux-128--a-tutorial-curriculum-order-progress-resume))*.

## In-place help

- **Tooltips on every control.** A check lists controls without one. *(The tooltip style sheet, 3 s default display duration, and capture-tour lint live in [65](65-ux-foundations-UI-NEXT.md) UX-003.)*
- **Timely tips.** Short tips that introduce a feature once, at the moment it becomes useful, using the system's TipKit: after Auto *(Auto Adjust)* has been used a few times, point to Make This My Auto *(Remember My Tweaks)*; after a second long clip is opened, point to Find Moments. Each tip appears once, can be dismissed, and all can be switched off in Settings. *(Specified in [UX-129](#ux-129--first-run-guide-and-timely-tips).)*
- **Empty states** that say what belongs here and offer the first action or the matching tutorial.
- **A help link on each inspector section** that opens the tutorial or reference for it. *(Specified in [UX-127](#ux-127--help-that-answers-from-where-you-are).)*
- **First-run guide.** A short checklist on first launch: open a folder, try Enhance, export. Dismissible, and reachable again from Help. *(Specified in [UX-129](#ux-129--first-run-guide-and-timely-tips).)*
- **What's New.** After an update, a short list of new features with a link to each tutorial. *(Specified in [UX-130](#ux-130--whats-new-for-users).)*
- **Help in the palette.** Tutorials and help topics are palette entries, so typing a task name finds how to do it. *(Indexed in [93](93-command-palette-UI-NEXT.md) UX-126.)*

## Reference documentation

- **`README.md`.** A section per major feature, kept short, with the outstanding items from `OPEN_ISSUES.md` section 4.
- **`CLI.md`.** Regenerated command tables from [plan 95](95-cli-parity-pass.md), plus the outstanding items.
- **`DESIGN.md`.** The component guide and glossary from [plan 65](65-ux-foundations-UI-NEXT.md) (moved from deferred [plan 97](97-ui-polish-pass-LATER.md)), and the outstanding technical notes.
- **Settings reference.** Generated from the registry in [plan 96](96-settings-and-configuration-pass-UI-NEXT.md).
- **Shortcut reference.** Generated from the action registry.
- **Screenshots** for the docs captured with `lutty-cli ui screenshot`, so they can be refreshed when the interface changes.

Generated references are produced by a script, not written by hand, so they cannot drift.

## The Help page

Reorganise from a list of two into *(detailed in [UX-127](#ux-127--help-that-answers-from-where-you-are) and [UX-128](#ux-128--a-tutorial-curriculum-order-progress-resume))*:

- **Start here:** the first-run guide and the two basics.
- **By job:** tutorials grouped as Photos, Video, Sound, Many files, Record and present, Automate.
- **Search.**
- **Reference:** shortcuts, settings, command line.
- Progress marks on completed tutorials.

## CLI

The existing commands stay: `tutorial list`, `tutorial show GUIDE`, `tutorial verify GUIDE EVENTS.json`. Additions:

```sh
lutty-cli tutorial list [--group NAME] [--json]
lutty-cli tutorial check [GUIDE]
lutty-cli docs generate shortcuts|settings|commands OUTPUT
```

`tutorial check` confirms every step refers to an action, control and anchor that exists.

## Verification

- **Every tutorial verifies.** A recorded event file for each passes `tutorial verify`, in the CLI suite.
- **Every step resolves.** `tutorial check` passes for all guides; this is a fast test, so renaming a control breaks the build instead of a tutorial.
- **Coverage.** Every tab and subtab has at least one tutorial; a test fails otherwise.
- **Tooltips.** The check for controls without help reports none, or listed exceptions.
- **Docs.** Generated references match the registries; links in the docs resolve.
- **Hands-on.** A person follows each tutorial once in the built app and records whether it could be completed without outside help. Agents cannot do this.
- **Samples.** Each sample's licence and size recorded.

## How the work is split

1. **System first.** One agent extends the step kinds and the checker in `LuttyCore`, keeping the two existing tutorials passing.
2. **Samples.** One agent generates the folder set and the sample session with scripts.
3. **Tutorials in groups.** Tutorials are data, so several can be written at once without building; each agent owns a group. One builder verifies them together.
4. **In-place help** by screen, alongside or after [plan 65](65-ux-foundations-UI-NEXT.md) and the `-UI-NEXT` fixes (plan 97 is deferred).
5. **Reference docs.** Agents list the changes; the coordinator applies them once, as `AGENTS.md` requires for `README.md`, `DESIGN.md` and `CLI.md`.

## Stages

1. **Step kinds, checker and coverage test.**
2. **Samples.**
3. **Tutorials for features that exist today:** sound, text, Unify, Batch, Automation, AI Generation.
4. **Tutorials for the new features,** as each ships.
5. **In-place help, first-run guide and What's New.**
6. **Help page, palette entries and reference docs.**

Size: **M–L**.

## Risks and open questions

- **Tutorials rot.** Every interface change can break one. The checker and the coverage test are what keep them alive; without those this pass has to be repeated by hand.
- **Too many tutorials.** Eighteen is a lot to browse. Grouping by job and searching matter more than the count.
- **Permissions in Record and Stream.** The tutorial cannot grant them. The sample session is the fallback.
- **Sample size.** Video samples enlarge the download. Keep them tiny, or fetch them on first use as the RAW sample is fetched today.
- **Writing voice.** Many authors produce many styles. One short style guide, and one editing pass by a single reviewer at the end.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

### Why (review diagnosis)

The v0.10.0 review (`J-settings-help`, `K-language-menus`) found that Lutty's interactive tutorial coach (`GuidedTutorials.swift`, `TutorialViews.swift`) is unusually strong — spotlighting real controls on real samples and advancing when the user performs the action — but everything around it leaves users stranded:

- **Help opens as a near-empty panel:** only two collapsed disclosures (`Tutorials ›`, `Feedback ›`) above ~80% empty black space (`crops/video-help--inspector.png`, `ax/video-help.txt:63-66`). `"Feedback"` is misnamed and empty until a tutorial completes.
- **Tutorials only, no entry from where you are stuck:** there is no Help search, no Reference section, no `?` help links on inspector disclosures, no tutorial entries in `⌘K`, and `CommandGroup(replacing: .help)` removes the standard macOS Help search field (`LuttyApp.swift:77-79`, `menus/main-menu-bar.txt`).
- **Flat curriculum with no escape hatches:** nine guides sit in an unordered 2-column grid with truncated titles (`crops/video-help--expanded-p1--inspector.png`), no completion marks, no Pause/Resume, no Skip Step, and completion teleports the user away from their work to Help.
- **No first-run onboarding or timely tips:** `shots/00-launch.png` drops a newcomer into the full editor with zero guidance, unlabelled bundled examples, and no TipKit tips (while the 1.0 s tooltip timer is raised to 3.0 s in [65](65-ux-foundations-UI-NEXT.md) UX-003).
- **Updates is a developer changelog:** `crops/video-help-updates-what-is-new-in-each-release--inspector.png` leads with `"Unreleased"` ahead of `v0.9.0`, has no `"Current"` marker for 0.10.0, and offers no user-facing What's New summary or `"Try It"` bridge.
- **Tutorial safety gaps (`OPEN_ISSUES.md`):** Record a Workflow writes into the user's open `"Untitled Workflow"` draft, Make a Reel can export the user's existing reel, Batch targets a dimmed tray instead of the Batch grid, and detours/disabled targets leave the coach stuck.

The overhaul ships the Help structure, curriculum, onboarding, What's New, bundled-model tutorials and tutorial safety fixes without waiting for every long-tail tutorial to be authored.

### Patterns applied

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — Help opens calm with Start Here and Tutorials expanded; Last Tutorial stays hidden until a completion exists; What's New card sits above collapsed Release History.
- **UXP-6 Status contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — first-run prompt and post-update What's New notice appear once in the info area's explicit tip slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-132), never cluttering the preview tray or surviving a dismissal.
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — en-GB spelling and approved terms across Help, tutorials, What's New and generated docs (`Last Tutorial`, `Lutty Help`, `Record Steps`, `Reel`, `Remember My Tweaks`, `Auto Adjust`, `Normalise Source`, `Shot`).
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — when a tutorial step's target is disabled (e.g. all Enhance steps unticked) or paused, the callout repeats the exact UXP-9 reason and path to fix it.
- **UXP-14 Learn in place** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — Help search over the shared index ([93](93-command-palette-UI-NEXT.md) UX-126), per-section `?` help links, empty-state tutorial links, curriculum with progress/Pause/Resume/Skip, first-run checklist, TipKit timely tips, and Smart Masks / Depth Blur tutorials.

### Decisions applied (settled 6 Dec 2026)

- **O-1 (revises plan 57):** Help opens with **Start Here** and **Tutorials** expanded on first visit and after Reset UI; **Last Tutorial** stays hidden until a completion exists.
- **O-2 / O-3 / O-4 / O-6 / O-7 / O-12 / O-19:** All tutorial scripts, callouts, Help sections, What's New bullets and generated docs use the approved glossary (**Shot**, explicit Crop mode with no silent commit, **Enhance / Auto Adjust / Normalise Source / Input Profile / Remember My Tweaks**, **Template / Grading / Reel / Reel Cover / Files**, **Record Steps**, en-GB spelling).
- **O-18:** Tooltip style sheet and 3.0 s default duration are delivered by [65](65-ux-foundations-UI-NEXT.md) UX-003; Plan 98 pairs that with the tooltip coverage check, section `?` links, and TipKit timely tips.
- **OA-2:** First-run and post-update notices use the info area's explicit tip slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-132).
- **OA-5 / OA-6:** Plan 98 is renamed `98-help-and-tutorials-pass-UI-NEXT.md`; its former dependency on Plan 97 now points to [65 UX foundations](65-ux-foundations-UI-NEXT.md) (Plan 97 is deferred to [97-ui-polish-pass-LATER.md](97-ui-polish-pass-LATER.md)).

### Items

#### UX-127 — Help that answers from where you are
- **Sources:** J-settings-help-08; `plan98-the-help-page`, `plan98-in-place-help-help-link`
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** critical · **Effort:** M
- **Experience change:**
  - Reorganise the Help inspector (`TutorialPanel` in `TutorialViews.swift:94-147`) into four clear shelves now, shipping with today's tutorials rather than waiting for all eighteen:
    1. **Start Here** — the dismissible first-run checklist (UX-129) plus the two basics (**Edit a Video**, **Style a Photo**).
    2. **By Job** — tutorials grouped by job (**Photos**, **Video**, **Fix Part of a Picture**, **Sound**, **Many Files**, **Record and Present**, **Automate**; UX-128 & UX-218).
    3. **Search Help** — a search field backed by the shared `LuttyCore` index ([93](93-command-palette-UI-NEXT.md) UX-126), ranking tutorials, help topics and What's New entries first, then matching settings and actions.
    4. **Reference** — quick links to **Keyboard Shortcuts** (jumps to Settings › Shortcuts filtered), **Settings** (focuses Settings search), and **Command Line** (opens the generated CLI reference).
  - **Calm first open:** Help opens with **Start Here** and **Tutorials** expanded (O-1) plus one quiet hint line: `"Tip: ⌘K finds any control, setting or tutorial."`
  - **Retire "Feedback":** rename `"Feedback"` to **"Last Tutorial"** and hide the disclosure completely until a completion exists (using the existing reveal state at `TutorialViews.swift:142`, mirrored from UX-128's in-place completion card).
  - **In-context entry everywhere:** add an optional `?` help-link affordance to `LuttyDisclosure` headers app-wide (one optional parameter, existing chrome) that opens Help filtered to that section's tutorial or topic; ensure empty states link directly to their matching tutorial.
  - **Help menu bar:** restore standard macOS Help search alongside **Lutty Help (`⌘?`)**, **Tutorials**, **What's New**, and **Keyboard Shortcuts** (menu-bar construction coordinated with [57](57-sections-reset-and-layout-fixes-UI-NEXT.md) UX-023; replaces `CommandGroup(replacing: .help)` at `LuttyApp.swift:77-79`).
- **Code anchors:**
  - `Sources/LuttyApp/TutorialViews.swift:94-175` (`TutorialPanel`, `feedbackID`)
  - `Sources/LuttyApp/LuttyDisclosure.swift` (optional `?` help topic/action parameter)
  - `Sources/LuttyApp/LuttyApp.swift:77-79` (Help menu group)
  - `Sources/LuttyApp/PaletteJump.swift:318` (`openInspectorSection`)
  - `Sources/LuttyCore/PaletteIndex.swift` (shared Help search index, [93](93-command-palette-UI-NEXT.md) UX-126)
- **CLI, Automation and undo:** Help navigation and topic jumps are read-only view state — never undoable, never recorded by Automation, and **never cancel a running tutorial** (reusing `openInspectorSection`). `lutty-cli tutorial list --group NAME [--json]` mirrors the **By Job** groups.
- **Acceptance checks:**
  - Opening Help on first visit or after Reset UI shows Start Here and Tutorials expanded, Search Help visible, Reference visible, and `"Last Tutorial"` hidden when no tutorial has been completed.
  - Clicking `?` on any inspector section opens Help filtered to that section's topic/tutorial without cancelling an active tutorial or committing any edit.
  - Searching Help finds tutorials, topics, What's New bullets, settings and actions via the shared index.
  - macOS Help menu displays the standard search field plus Lutty Help (`⌘?`), Tutorials, What's New, and Keyboard Shortcuts.

#### UX-128 — A tutorial curriculum: order, progress, resume
- **Sources:** J-settings-help-09; `plan98-behaviour`
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - *Supersedes the earlier behaviour where finishing a tutorial force-navigated to Help's Feedback section (`TutorialViews.swift:217-222`).*
  - **Ordered curriculum:** present cards as **Start Here** (**Edit a Video**, **Style a Photo**) followed by the **By Job** groups (UX-127).
  - **Length & readable cards:** show `"~2 min · N steps"` directly beneath each card's subtitle (instead of hiding step count in the tooltip), and allow two-line card titles so the fixed `94 pt` card height (`TutorialViews.swift:124`) grows cleanly and `"Stabilise Handheld Video"` and `"Slow Motion & Freeze Frames"` no longer truncate.
  - **Completion progress:** persist completed guide IDs as a setting (`help.completedTutorials`, a `Set<String>` in the settings store, outside edit history) and render a completion tick on finished tutorial cards.
  - **Pause & Resume:** add a **Pause** button to `TutorialCoach`'s callout (`TutorialViews.swift:251-302`) that releases `TutorialSpotlight`'s blocking overlay (`GuidedTutorials.swift:99-107`) while saving `(guide, stepIndex)` as a setting (`help.resumeTutorial`). Cancelling or quitting mid-tutorial also preserves the resume point; surface **"Resume: Edit a Video, step 4"** at the top of Help and as a `⌘K` palette entry. Cancel only confirms when progress would be discarded without a resume point.
  - **Skip Step:** add a **Skip Step** button beside `"Step n of m"` and Cancel for steps a user already knows or cannot complete (missing model, refused permission). Record skipped step IDs in run state and note them in the completion recap.
  - **Finish in place:** on completion, keep the user on their current tab and file instead of force-navigating to Help (`TutorialViews.swift:217-222`). The coach callout transitions into an in-place completion card showing the recap, output filename + **Show Export in Finder**, and a clickable **"Next: <Suggested Tutorial>"** button, while mirroring the completion into Help › **Last Tutorial** silently.
- **Code anchors:**
  - `Sources/LuttyCore/TutorialGuide.swift:92-166` (`TutorialGuide`, group metadata, estimated duration, next suggested guide)
  - `Sources/LuttyApp/GuidedTutorials.swift:99-107,280-289` (spotlight blocking, run state, Pause/Resume/Skip, completion)
  - `Sources/LuttyApp/TutorialViews.swift:110-133,217-222,251-302` (cards height/two-line titles, completion navigation removal, coach callout buttons)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` / `LuttySettings.swift` (persisted completion ticks and resume point)
- **CLI, Automation and undo:** Pause, Resume and Skip are transient run state; completion ticks and resume coordinates are settings (outside undo and Automation). Extend `tutorial verify` and `tutorial check` in `LuttyCore` / `LuttyCLI` to accept a `"skipped"` step outcome while keeping all existing `tutorial verify` event files passing unchanged.
- **Acceptance checks:**
  - No tutorial card title truncates at 340 pt or 378 pt inspector widths; every card shows `"~N min · M steps"`.
  - Pausing a tutorial releases the spotlight immediately; quitting and relaunching surfaces `"Resume: <Guide>, step N"` atop Help and in `⌘K`, resuming on the exact step.
  - Skipping a step advances cleanly, passes `tutorial verify` with `"skipped"` events, and notes the skipped step in the recap.
  - Finishing a tutorial keeps the user on their current tab with the in-place completion card (Recap + Reveal + **Next** button), marks the guide ticked in Help, and populates **Last Tutorial** without teleporting.

#### UX-129 — First-run guide and timely tips
- **Sources:** J-settings-help-10; `plan94-catalogue-tipkit`, `plan98-in-place-help-first-run` *(tooltip-duration raise 1.0 s → 3.0 s is in [65](65-ux-foundations-UI-NEXT.md) UX-003)*
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) · UXP-6 Status contract ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - **First-run checklist (Help › Start Here):** a compact, dismissible 3-item checklist — **Open a Folder → Try Enhance (`E`) → Export** — ticking each item automatically as the user completes it. Surfaced once on first launch in the info area's explicit tip slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-132) as `"New here? Start the 2-minute tour"` until dismissed; always reachable again in Help › Start Here.
  - **Labelled bundled examples:** on first launch while the bundled examples are loaded (`shots/00-launch.png`), display one clear line in Media › Library: `"Practising on Lutty examples — Open Folder for yours"` (reusing existing bundled-example detection).
  - **Timely TipKit tips (4–6 one-time tips):** surface each tip once at the exact teachable moment, using Apple's `TipKit`:
    1. After the 3rd **Auto Adjust** → introduce **Remember My Tweaks**.
    2. On opening a 2nd long clip → introduce **Find Moments**.
    3. On the 1st Batch selection → introduce **Workflows**.
    4. With 2 or more files selected → introduce **View Together (Multi)**.
    5. After a region (Timeline, Media, or Inspector) is first hidden → point to the preview-tray toggles.
    6. Once, after initial editing → introduce the **`⌘K` Command Palette**.
  - **Global control & strict gating:** each tip is individually dismissible, and a registry-backed **"Show tips"** toggle (`appearance.tips.enabled`, default `true`) sits in **Settings › Interface** beside Tooltips ([96](96-settings-and-configuration-pass-UI-NEXT.md)). Tips and the first-run prompt **never appear** while a tutorial is running (`tutorials.run != nil`), while Record is active, or while an on-canvas mode bar (UXP-4) is open. Tips are Level-1 disclosures and never auto-expand inspector sections uninvited.
- **Code anchors:**
  - `Sources/LuttyApp/TutorialViews.swift` (Help › Start Here checklist)
  - `Sources/LuttyApp/MediaPanel.swift` (bundled-examples notice in Library)
  - `Sources/LuttyApp/WorkspaceView.swift` / info area tip slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-132)
  - New TipKit tips file in `Sources/LuttyApp/` (gated on `tutorials.run == nil`, Record idle, no active mode bar, and `appearance.tips.enabled`)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (`appearance.tips.enabled`, first-run checklist / dismissal state)
- **CLI, Automation and undo:** Settings and view state only — outside undo and Automation. Checklist completion, dismissal, and `appearance.tips.enabled` live in `SettingsRegistry` / `SettingsStore`. Capture sessions disable tips by default unless explicitly requested by a capture state.
- **Acceptance checks:**
  - Fresh profile shows the bundled-examples note in Media › Library and the single `"New here? Start the 2-minute tour"` prompt in the info area's tip slot; dismissing it persists across relaunch while keeping the checklist accessible in Help › Start Here.
  - Completing Open Folder, Enhance (`E`) and Export ticks off all three items automatically.
  - Turning off **Show tips** in Settings › Interface suppresses all TipKit tips immediately; starting any tutorial, recording, or active mode bar suppresses tips cleanly.

#### UX-130 — What's New for users
- **Sources:** J-settings-help-11; `plan98-in-place-help-whats-new`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Restructure **Help › Updates** (`UpdatesPanel.swift`) into two layers fed from the single `CHANGELOG.md` source (no copy forked into Swift):
    1. **What's New card (top):** covers all releases since the user's last-seen version (`help.lastSeenWhatsNewVersion` setting), presenting 3–5 benefit-led bullets selected via a `whatsNew` marker in `ReleaseChangelog` (`Sources/LuttyCore/ReleaseChangelog.swift`). Each bullet carries a **"Try It"** link (palette jump to the feature) and, where applicable, a **"Tutorial"** button. Viewing the card marks the current version as seen.
    2. **Release History (below, collapsed):** retains the full technical changelog disclosures for experts and CLI users, with **Current** pinned first and **Unreleased** suppressed in release builds (kept visible in dev and capture builds).
  - **Searchable:** Help search (UX-126) filters both What's New bullets and Release History entries.
  - **Post-update nudge:** on the first launch after a version bump, post `"Updated to <version> — See What's New"` once in the info area's tip slot ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) UX-132), and wire **Help › What's New** in the menu bar to open the card directly.
  - **Release-script guard:** add a check to the release/build verification script that fails if the app bundle's `CFBundleShortVersionString` has no matching release section in `CHANGELOG.md` (fixing why 0.10.0 showed no `Current` badge in `crops/video-help-updates-what-is-new-in-each-release--inspector.png`).
- **Code anchors:**
  - `Sources/LuttyCore/ReleaseChangelog.swift:17` (`ReleaseEntry`, `ReleaseChange` `whatsNew` metadata, optional destination/tutorial link metadata)
  - `Sources/LuttyApp/UpdatesPanel.swift:6-85` (What's New card, Current-first sorting, release-build Unreleased filter)
  - `Sources/LuttyCore/Settings/SettingsRegistry.swift` (`help.lastSeenWhatsNewVersion`)
  - `CHANGELOG.md` and release check script in `Scripts/`
- **CLI, Automation and undo:** Read-only changelog presentation; `help.lastSeenWhatsNewVersion` is a setting outside undo and Automation. `CHANGELOG.md` remains the single source of truth for both app and documentation.
- **Acceptance checks:**
  - When upgrading from e.g. 0.9.0 to 0.10.0, launch shows `"Updated to 0.10.0 — See What's New"` once in the info area; opening Updates shows the What's New card with working **Try It** and **Tutorial** jumps and marks 0.10.0 seen.
  - In release builds, **Current** appears first and **Unreleased** is omitted; in dev builds, **Unreleased** remains visible below or clearly marked.
  - The release check fails deterministically when `CFBundleShortVersionString` lacks a `CHANGELOG.md` entry.

#### UX-218 — Tutorials for Smart Masks and Depth Blur
- **Sources:** `plan10-integration` ("Mask a Subject", `smartMasks`), `plan11-integration` and `plan11-stage5` ("Depth Blur & Haze", `depth`)
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** minor · **Effort:** M
- **Experience change:**
  - Add two guided tutorials to `TutorialGuide` (`Sources/LuttyCore/TutorialGuide.swift:92-166`) placed under the UX-128 **By Job** group **"Fix Part of a Picture"**:
    1. **Mask a Subject** (`smartMasks`) on bundled sample `Sony-RX100V-Flower.ARW`: add a style layer, choose **Subject** mask, turn on **Overlay**, use **Duplicate Layer with Inverted Mask**, adjust both layers, and export.
    2. **Depth Blur & Haze** (`depth`) on `Sony-RX100V-Flower.ARW`: expand **Depth Effects**, use **Pick Focus** on the flower, raise **Blur**, add **Haze**, and export.
  - Both guides use bundled ≤ 100 MB on-device models (`sam2.1-small` / Vision Subject and `depth-anything-v2-small`), so they work offline out of the box. On an unbundled build where the model is not yet installed, the coach anchors on the inline model-download card (Plan 00's tutorial anchors) and offers **Skip Step** (UX-128) if offline.
  - *(A short **Retouch a Blemish** guide for Plan 14 can follow in the same group once authored.)*
- **Code anchors:**
  - `Sources/LuttyCore/TutorialGuide.swift:92-166` (new `.smartMasks` and `.depth` guides)
  - `Sources/LuttyApp/GuidedTutorials.swift` and `TutorialViews.swift` (step matchers and anchors on Mask / Depth Effects / inline model card)
  - `Scripts/test_cli.py` (`preview_and_tutorial` scenario + `tutorial verify smartMasks|depth`)
- **CLI, Automation and undo:** Tutorial data and step verification only. Add `tutorial verify smartMasks` and `tutorial verify depth` recorded-event checks to `Scripts/test_cli.py` and update `tutorial list` expectations.
- **Acceptance checks:**
  - `lutty-cli tutorial check smartMasks` and `lutty-cli tutorial check depth` pass with all anchors resolving.
  - `lutty-cli tutorial verify smartMasks` and `lutty-cli tutorial verify depth` pass in headless CLI tests.
  - Both guides appear under Help › **By Job › Fix Part of a Picture**, complete offline on bundled builds, and anchor cleanly on the inline model card when unbundled.

#### UX-287 — Guided tutorials never touch the user's work, and recover from detours
- **Sources:** `OPEN_ISSUES#help-tutorials-for-batch-workflows-and-unify` (Reel not cleared; Unsaved draft; Pausing early; Untitled drafts; Dimmed Batch grid; Enhance steps unticked)
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) · UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Make every tutorial safe for active user projects and resilient to interruptions or non-default settings:
    1. **Own workflow draft:** **Record a Workflow** records into a dedicated draft named `"Tutorial Workflow"`, reused on re-runs. If the user already has an open, unsaved workflow draft (`AutomationWorkspace.swift:28,115`), stash it untouched before the tutorial starts and restore it automatically when the tutorial finishes or is cancelled.
    2. **Own Unify reel:** if the Unify reel already contains files when **Make a Reel** begins, prompt at step 1: `"Your reel has N files. Start a tutorial reel instead? [Start Fresh] [Use My Reel]"`. Choosing **Start Fresh** stashes the user's reel and restores it when the tutorial ends or is cancelled *(coordinate stash hook with the Unify thread)*.
    3. **Recording detours:** steps that depend on workflow recording advance **only** while actively recording on the tutorial sample. If recording is paused from the menu bar or stops on an error, the callout displays `"Recording paused — press Record Steps to continue"` and waits cleanly instead of advancing or stalling silently.
    4. **Right Batch target:** on the **Edit Many at Once** (Batch) tutorial, anchor the selection step on the Batch grid rather than the media tray, so the Batch grid is no longer dimmed behind the spotlight.
    5. **Explain disabled targets:** whenever a step's target control is disabled, the coach callout surfaces the exact UXP-9 reason and remedy — e.g. `"Apply is off because every Enhance step is unticked. Tick one in Settings › Editing › Enhance."` (with a jump link that does not cancel the tutorial).
- **Code anchors:**
  - `Sources/LuttyApp/AutomationWorkspace.swift:28,115,447` (`"Tutorial Workflow"` draft name and user-draft stash/restore)
  - `Sources/LuttyApp/GuidedTutorials.swift` (stash/restore lifecycle on begin/finish/cancel, recording-pause detour detection, disabled-target reason display)
  - `Sources/LuttyApp/TutorialViews.swift` (Batch grid anchor, detour and disabled-reason callout banner)
  - `Sources/LuttyCore/TutorialGuide.swift` (Batch target id, Record Steps wording)
- **CLI, Automation and undo:** Stashing and restoring the user's workflow draft or Unify reel must **never** push undo entries or record Automation steps. The actions the tutorial teaches continue to record normally. `tutorial show` stays unchanged; update `Scripts/test_cli.py` `preview_and_tutorial` for `"Tutorial Workflow"`.
- **Acceptance checks:**
  - Starting **Record a Workflow** with an unsaved user draft edits `"Tutorial Workflow"` and restores the user's draft verbatim on completion or cancel, with zero stray undo/Automation entries.
  - Starting **Make a Reel** with a populated reel offers `[Start Fresh]` / `[Use My Reel]`; `[Start Fresh]` restores the original reel afterwards.
  - Pausing recording mid-tutorial shows `"Recording paused — press Record Steps to continue"` and resumes cleanly when re-enabled.
  - On **Edit Many at Once**, the Batch grid is spotlighted (not dimmed); with all Enhance steps unticked, the callout explains why Apply is disabled and links to Settings › Editing › Enhance.

### Stages (UX overhaul)

Dependencies: relies on [65 UX foundations](65-ux-foundations-UI-NEXT.md) (glossary, tooltip style sheet, disclosure ladder, disabled reasons), [58 Split Status Trays](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (info area tip slot), [96 Settings](96-settings-and-configuration-pass-UI-NEXT.md) (`appearance.tips.enabled`, Help settings, Settings search target), [93 Command Palette](93-command-palette-UI-NEXT.md) (shared search index), and the settled `-UI-NEXT` tabs before final tutorial/doc sign-off. Slices U1 and U4 (What's New, first-run checklist, tutorial safety) can start as soon as plans 57, 58 and 96 land.

| Slice | Items | Summary | Dependencies |
|---|---|---|---|
| **U1 · Help structure & Updates What's New** | UX-127, UX-130 | Reorganise Help into Start Here / By Job / Search Help / Reference; open Start Here + Tutorials by default; rename Feedback → Last Tutorial and hide when empty; add `?` help links on `LuttyDisclosure`; build Updates What's New card + Current-first Release History + release-script CHANGELOG check. | 65 Stage 1; 57 (Help menu UX-023); 58 (tip slot); 93 (shared index for Help search) |
| **U2 · Curriculum, progress, Pause/Resume/Skip & safety** | UX-128, UX-287 | Ordered By Job cards with duration/step count and two-line titles; persisted completion ticks; Pause/Resume and Skip Step (plus `tutorial verify` `"skipped"` support); in-place completion card with **Next** button; `"Tutorial Workflow"` draft stash, Unify reel stash prompt, recording detour recovery, Batch grid target, disabled-target reasons. | U1; Unify thread sign-off for reel stash |
| **U3 · Onboarding & timely tips** | UX-129 | First-run 3-step checklist + info-area tip-slot prompt; bundled-examples label in Media › Library; 4–6 TipKit timely tips gated against tutorials/Record/mode bars + `appearance.tips.enabled` toggle in Settings › Interface. | U1; 58 (tip slot); 96 (Settings toggle) |
| **U4 · New tutorials & reference docs sweep** | UX-218, plus original Plan 98 Stages 3–6 | Ship **Mask a Subject** (`smartMasks`) and **Depth Blur & Haze** (`depth`); update all existing tutorials and generated docs (`README.md`, `CLI.md`, `DESIGN.md`, settings/shortcuts references) once the rest of the `-UI-NEXT` overhaul settles. | U2; all other `-UI-NEXT` plans settled |

### Invariants

- **No change to look and feel:** keep Lutty's existing dark surfaces, `LuttyDisclosure` chrome, `TutorialSpotlight`, and callout styling in Near Black and Graphite.
- **Preview and export render identical pixels:** tutorials, Help topics, TipKit tips, and What's New never alter rendering pipelines.
- **Overlays never render into export:** tutorial spotlights, coach callouts, target highlights, and TipKit popovers never render into Save Frame or export.
- **User work is never modified by learning:** tutorials work on bundled sample copies and stash/restore any open user workflow draft or Unify reel without polluting undo history or Automation logs.
- **Zero interruptions during active work:** timely tips and onboarding prompts never appear during a running tutorial, while recording, or while an on-canvas mode bar is active.

### Verification (UX overhaul)

#### Headless tests
- **Tutorial checker & verification (`Scripts/test_cli.py`, `LuttyCore` tests):** `lutty-cli tutorial check` resolves every action, control and anchor for every guide (including `smartMasks` and `depth`); `lutty-cli tutorial verify` passes for all guides including recorded `"skipped"` outcomes; `lutty-cli tutorial list --group NAME --json` matches the By Job groups; `preview_and_tutorial` passes with `"Tutorial Workflow"`.
- **Coverage & tooltips:** automated coverage test confirms every tab/subtab has a tutorial or help topic; UI-tour lint confirms no interactive control ships without a tooltip body outside the allowlist ([65](65-ux-foundations-UI-NEXT.md) UX-003).
- **Changelog & release guard:** `ReleaseChangelog` tests parse `whatsNew` markers and pin Current first; release script fails if `CFBundleShortVersionString` is missing from `CHANGELOG.md`.
- **Settings & state isolation:** completion ticks, resume point, first-run dismissal, `help.lastSeenWhatsNewVersion` and `appearance.tips.enabled` persist cleanly outside `EditHistory` and Automation.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (`tour-0.10.0`) and after for these states (covering every Help/Updates/first-run capture requested in TRIAGE §8.3):
- `00-launch-first-run` (bundled examples with `"Practising on Lutty examples…"` and info-area `"New here? Start the 2-minute tour"` prompt) and `00-launch-empty-library` (no bundled examples, no folder open)
- `video-help` (default first open: Start Here + Tutorials expanded, Last Tutorial hidden, two-line titles unclipped, duration + step counts visible)
- `video-help-search-stabilise` (Help search filtered via shared index)
- `video-help-resume-and-progress` (completed tick marks + `"Resume: …"` banner)
- `video-help-tutorial-active` (mid-step spotlight + callout with Pause and Skip Step), `video-help-tutorial-waiting-export`, `video-help-tutorial-export-error`, `video-help-tutorial-find-control`, and `video-help-tutorial-complete-in-place` (in-place completion card with Next button)
- `video-help-updates-current` (What's New card + matching Current version pinned first + Unreleased omitted in release mode)
- `photo-help` (confirm file-independence with a photo current)
- `video-help-narrow-820x570` (minimum window size with default collapse)

#### Live GUI checklist (hands-on)
Includes all hands-on checks assigned to `[98]` in TRIAGE §8.4 plus the new UX overhaul flows:
- [ ] **Complete every tutorial without outside help (Plan 98):** walk each tutorial end to end in the built app and record any friction.
- [ ] **Match Two Shots (Plan 31):** complete end to end, verifying the Match popover stays open from step 4 to step 5, plus full keyboard and VoiceOver navigation.
- [ ] **Slow Motion & Freeze Frames (Plan 42) & Cull a Shoot (Plan 51):** complete both end to end.
- [ ] **Batch, Workflows & Unify tutorials (OPEN_ISSUES / UX-287):** verify Batch select highlights the Batch grid (not dimmed tray), Inspector scrolls to targets, pause badge is clickable through the spotlight, Cancel via `×` or `Esc` while recording restores the user's unsaved workflow draft cleanly (`"Tutorial Workflow"` used during run), Unify reel stash prompt (`Start Fresh` / `Use My Reel`) preserves and restores an existing reel, recording-pause detour shows `"Recording paused — press Record Steps to continue"`, Unify draft render, save panel, and disabled-target reason banner when Enhance steps are unticked.
- [ ] **Collapsed / Reset UI & sample highlights (Plan 56 / 57):** start tutorials with sections collapsed and after Collapse All or Reset UI; confirm Help keeps the preview and tray on the left; verify sample highlights in Strip and Grid (including Unify's `reelAdd` step); verify **Last Tutorial** (formerly Feedback) populates on finish and clears on the next tutorial.
- [ ] **Mask a Subject & Depth Blur & Haze (UX-218):** complete both guides offline on bundled models; verify inline model-card anchoring on an unbundled build.
- [ ] **Curriculum & in-place completion (UX-127, UX-128):** click `?` on inspector sections to jump to Help without cancelling a running tutorial; test **Pause** (spotlight releases), quit/relaunch **Resume** (exact step restored), **Skip Step** (noted in recap), and in-place completion card (**Recap + Show Export in Finder + Next button** without teleporting to Help).
- [ ] **First-run checklist, TipKit & What's New (UX-129, UX-130):** verify 3-step checklist auto-ticks and status-slot prompt dismisses cleanly; trigger each TipKit tip at its teachable moment and confirm zero tips appear during tutorials, recording, or active mode bars; verify **Settings › Interface › Show tips** disables them; verify What's New **Try It** and **Tutorial** links and seen-version persistence.
