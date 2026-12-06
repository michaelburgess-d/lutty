# Help and Tutorials Pass

Write guided tutorials, in-place help and reference documentation for the shipped workflows. This is the final user-facing **Next** deliverable. Start the guides after the Next features land and UI polish settles their controls.

It is the fourth closing pass, after [97 UI polish](97-ui-polish-pass-NEXT.md) and before [99 Robustness, performance and code quality](99-robustness-performance-and-code-quality-pass-NEXT.md).

## Why

Lutty documents five guided tutorials: **Edit a Video**, **Style a Photo**, **Edit Many at Once**, **Record a Workflow**, and **Make a Reel**. A tutorial is a list of steps, each tied to an action the user performs, and the CLI can list, show and verify them. Confirm the guide inventory at the start of the pass.

The shipped guides cover basic editing, Batch, Workflows and Unify. The next guides should teach complete jobs with the final controls. `OPEN_ISSUES.md` section 4 tracks outstanding reference updates.

## Three layers of help

| Layer | Answers | Form |
|---|---|---|
| **In place** | "What does this control do?" | Tooltips, empty states, a help link on each inspector section |
| **Guided** | "How do I do this job?" | Step-by-step tutorials on real sample media |
| **Reference** | "What are all the options?" | `README.md`, `CLI.md`, the settings reference, shortcut list |

Good in-place help means fewer tutorials are needed. This pass does all three.

## Final Next tutorials

Use bundled samples and aim for about three minutes per guide. Teach the action where the user is working, with a pointer to its tab or pane when that helps them find it again. Prioritise **From Travel Shoot to Finished Picks**, **Make an Instagram Reel**, and **Record and Finish a Lesson**.

| Tutorial | Walkthrough | Completion |
|---|---|---|
| **From Travel Shoot to Finished Picks** | Group a mixed shoot by day, cull it, enhance and crop one photo, and apply a consistent look to the picks. Extend **Edit Many at Once** where the steps overlap. | Export the picked photos. |
| **Make an Instagram Reel** | Find useful ranges, assemble a short vertical reel, adjust framing, choose a cover, and use Export Sets where supported. Extend **Make a Reel** where the steps overlap. | Export the reel and chosen cover using the shipped delivery controls. |
| **Make the Subject Pop** | Select a subject with Smart Masks, adjust the subject and background, and hold Original to judge the result. Link to in-place tips for Depth Effects and tonal RGB. | Compare the finished edit with the original. |
| **Fix a Handheld Clip** | Trim a shaky clip, stabilise it, check the crop, and match exposure and colour to a reference. If high-frame-rate conform ships, add a short separate exercise on footage that shows its effect. | Preview and export the corrected clip. |
| **Record and Finish a Lesson** | Use the Lesson template with Camera, Screen + Camera and Whiteboard. Follow a mark to trim a retake, clean the voice, and add a title card. Supply a bundled take for the editing steps. | Export a finished lesson. |
| **Rehearse Before Going Live** | Open the same Lesson template in Stream, check the mic and outgoing picture, switch scenes, and identify the Zoom or Teams share target. | Complete preflight without a live audience. |

Use short in-place tips for the Command Palette, Export Sets, Analyse on Open and individual controls. Keep a whiteboard pacing and silence speed-up guide with the [deferred feature](43-whiteboard-pacing-LATER.md).

## Additional tutorial coverage

Each teaches one job from start to finish, in under about three minutes, on bundled samples.

| Tutorial | Teaches | Depends on |
|---|---|---|
| Edit a Video | Exists; review after polish | — |
| Style a Photo | Exists; review after polish | — |
| One-Key Enhance | Enhance, chips, compare, My Auto | 90, 92 |
| Match a Set | Copy and paste edits, same as previous, recipes | 91 |
| Fix the Sound | Loudness, denoise, voice, match audio | 22 |
| Add Titles and a Watermark | Text presets, tokens, timing | — |
| Remove a Blemish | Retouch | 13 |
| Cull a Shoot | Pick and reject, stacks, batch export | 51 |
| Organise a Folder | Sort, group by day and place, versions, junk | 53 |
| Find the Good Parts | Moments by hand and automatic, keep only moments | 54 |
| Folder to Film | Unify with Auto, tweak the storyboard, parts | 70, 71 |
| Record a Talk | Capture sources, cues, review | 82 |
| Composite a Talk | Layouts, switching, title cards | 80 |
| Tidy a Meeting Recording | Regions, clean-up presets | 81 |
| Present Live | Stream size, on air, connect to a call | 83 |
| Repeat Your Work | Automation recording, workflows, Batch | — |
| Find Anything | Command palette, shortcuts, settings | 93, 96 |
| Generate with AI | Keys, budget, review cost | — |

A tutorial is written only when its feature has shipped. The list is the full set, not one release.

## Extending the tutorial system

### More kinds of step

Today's fixed list of step kinds cannot describe the new features. Replace it with general kinds:

- **Do an action:** any named action from the action registry, so every shortcut and palette entry can be a step.
- **Use a control:** a named control reaches a value or a range ("set Warmth above 0").
- **Reach a state:** something becomes true ("two moments are kept", "one segment is locked").
- **Go somewhere:** a tab, a subtab or an inspector section.
- **Read:** an explanation with no action, sparingly.

The existing kinds become cases of these, so the current tutorials keep working.

### Pointing at things

Steps highlight a control through the anchor system the tutorials already use, which marks about a dozen controls. Plans 93 and 97 extend anchors to every control; this pass relies on that.

### Samples

- **Existing samples** cover stills and single clips.
- **A small folder set** for organising, moments and Unify: a few short clips with different dates, places and one duplicate, generated or CC0.
- **A sample session** for Composite and Stream: short camera, screen and slide clips with a manifest, so those tutorials work with no camera or permissions.
- **Record** needs real devices. Its tutorial asks for permission, explains each prompt, and offers the sample session if permission is refused or no camera exists.

All samples must be small and licensed for redistribution, like the current ones.

### Behaviour

- A tutorial can be left and resumed.
- It never changes the user's own files: it works on copies of samples.
- A step that cannot be completed (a missing model, a refused permission) offers a way past, not a dead end.
- Finishing shows what was learned and the next suggested tutorial.

## In-place help

- **Tooltips on every control.** A check lists controls without one.
- **Timely tips.** Short tips that introduce a feature once, at the moment it becomes useful, using the system's TipKit: after Auto has been used a few times, point to Make This My Auto; after a second long clip is opened, point to Find Moments. Each tip appears once, can be dismissed, and all can be switched off in Settings.
- **Empty states** that say what belongs here and offer the first action or the matching tutorial.
- **A help link on each inspector section** that opens the tutorial or reference for it.
- **First-run guide.** A short checklist on first launch: open a folder, try Enhance, export. Dismissible, and reachable again from Help.
- **What's New.** After an update, a short list of new features with a link to each tutorial.
- **Help in the palette.** Tutorials and help topics are palette entries, so typing a task name finds how to do it.

## Reference documentation

- **`README.md`.** A section per major feature, kept short, with the outstanding items from `OPEN_ISSUES.md` section 4.
- **`CLI.md`.** Regenerated command tables from plan 95, plus the outstanding items.
- **`DESIGN.md`.** The component guide and glossary from plan 97, and the outstanding technical notes.
- **Settings reference.** Generated from the registry in plan 96.
- **Shortcut reference.** Generated from the action registry.
- **Screenshots** for the docs captured with `lutty-cli ui screenshot`, so they can be refreshed when the interface changes.

Generated references are produced by a script, not written by hand, so they cannot drift.

## The Help page

Organise the guides into:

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
4. **In-place help** by screen, alongside or after plan 97's fixes.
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
