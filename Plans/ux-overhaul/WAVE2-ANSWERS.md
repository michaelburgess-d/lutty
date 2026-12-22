# Wave 2: coordinator's answers

Read this after your own plan and before editing. It overrides the plan where they differ. The start gate still applies: no edits until `.build/ux/GO` exists.

## Files without a clear owner

| File | Who may edit | Limits |
|---|---|---|
| `Workspace.swift` | 2B, 2C, 2D | Small local edits. Declare new state beside related state |
| `WorkspaceLoading.swift` | 2A: `isEdited` only. 2C: new-project folder loading. 2B: the rest | No restructuring |
| `WorkspaceProject.swift`, `ExportAppDelegate.swift`, `WorkspaceShortcuts.swift`, `TransportView.swift` | 2C for reels, talks and Cloud AI jobs. 2D for the rest | Keep edits local: the performance branch changes some of these. Don't alter closing, saving or quitting |
| `ProjectHubView` | 2C (passes every chosen folder, together with its `createProject` change) | |
| `LibrarySelectionCommands.swift`, `ProjectExportPlan.swift` | 2B | |
| `LuttyCLI/*`, `Tests/Resources/cli-parity.json` | Any stream, for its own commands | Parity must stay complete |
| `WorkspaceSectionResets.swift`, `FrameProcessingControls.swift` | 2A | Takes 2B's requests below |
| `LuttySectionRegistry`, `EditSummaryGenerator`, `CustomStyleStore`, `LocalMaskBrushPresets` | 2A | |
| `GuidedTutorials`, `TutorialGuide` | 2A for Styles steps, 2D for the rest | Named regions |

If a file changed since you read it, read it again. Never revert another stream's edit.

## 2A Styles

- All the files you listed are yours, within the table above.
- **Cinematic Focus: hide it (owner decision, `DECISIONS.md` §5).** Remove every way in: the section, the link in `VideoEffectsPanel.swift:189` (2D's file; your edit is allowed there), the canvas mode and overlay, tips, tutorials, palette and search entries. Keep the model code behind one constant with a comment that points to the decision. A clip must never be able to enter the picking mode. If the CLI has a command for it, report it; don't remove it. This also closes the "aperture records no undo step" line in FOLLOWUPS.
- Auto Adjust keeps its name; make its grouping and help text clearer.
- From 2B:
  - `WorkspaceSectionResets.swift:494, 526`: Reset may turn location off but must never turn it on, whatever the default is. `isExportOutputSettingsDefault` must agree, so Reset doesn't stay enabled with nothing left to do.
  - `FrameProcessingControls.swift:189, 196`: stop saying "Output Settings".
  - Style labels show how many files they will change, using 2B's rule in `LibrarySelection`. Use it once it compiles; don't write a second one.

## 2B Media, batch, export

1. **P, X and U:** your recommendation. In the full-size Cull view, marks act on the file on screen. Everywhere else the selection wins. A plain click never changes the selection, so when a mark key changes more than one file, the status message must give the count and say how to undo. Add a test for 20 selected files with a different file on screen.
2. **Export card:** your recommendation. New file of yours, with the header's existing accessory slot.
3. **Files:** see the table.
4. **Workflow "Default" location: don't save null, and don't add a key.** An older Lutty reads null as "include location", which could put GPS data in exports without telling anyone. It rejects files with unknown keys. Keep `WorkflowExportTarget.encode` as it is. For the presets in `includedLocationBeforeOptIn`, make the node inspector write and show an explicit choice, starting at Leave out, so what the person sees is what gets saved.
5. **Reel grid crop (D26, from 2A):** the toggle at `ExportHandoffStrip.swift:217` is yours.
6. Existing tests that assert the old rule or wording may change, but list each one in your report with the reason. Don't loosen an assertion to make it pass.

## 2C Reel, Composite, Cloud AI, Find Frames

- From 2B: caption wording at `ReelExportView.swift:666` and `CompositeExportView.swift:555`. 2B's report gives the shared wording.
- **Cloud AI monthly limit: US$20, preselected in the key sheet (owner decision, `DECISIONS.md` §5).** "No limit" stays one click away. This replaces your "nothing preselected". Someone who already has a key and no limit keeps no limit; show them that plainly, with a button to set one. Put the 20 in one named constant, use it in Settings too, and test both cases.
- The small shared-file edits you asked for are allowed, within the table above.
- **Canvas for a new Reel (E19):** follow the audit, not a fixed 9:16. Mostly vertical media gives 9:16. Otherwise the empty state asks once, with Vertical preselected.
- **Preparing Reel previews when idle:** build it on by default, with the limits you listed, and add a setting through `SettingsRegistry`: "Prepare Reel previews while idle", on or off. With it off, Play still prepares only what it needs.
- **Reel preview (E16):** do it last in your Reel work, so the rest can ship if it isn't sound. Keep the whole-reel draft path until tests show the pieces match it: same frames at shot boundaries, transitions and overlays, and sound in sync. Bound the cache size and clear it with the project. If that can't be shown, keep the draft path as the default and say so.
- **Cloud AI key sheet:** saving a key doesn't turn Cloud AI on, but put the switch in the same sheet, off, so it is one visit. People who already have Cloud AI on stay on.
- **Unfinished jobs at launch:** only when Cloud AI is on and the ledger has some. Status checks only, never anything that can be charged. Tests use a fake transport, never the network or Keychain.
- **E49:** fix the part you found, and report the check still needed in the app.
- Use 2D's shared "running, with Cancel" state in `PrimaryActionHeader` once it compiles.
- `UnifyTimeline` and `CompositeTimeline` follow 2D's tool-row pattern. 2D's report names it; until then leave the tool rows alone.
- F25 wording in `FrameTreatmentControls` is yours.

## 2D Shell

- From 2A:
  - Revert's shared default at `WorkspaceEditing.swift:63`.
  - `PaletteJump` ids `styles.mask.controls` and `styles.mask.style`.
  - The Reset UI symbol at `PreviewTray.swift:438`.
  - Timeline badge wording.
  - `EditingScopeLine` on Video and Text.
- From 2B:
  - C28: a drag handler for filmstrip scrubbing in `NLEVideoLaneView.swift`, kept local because the performance branch edits the timeline too.
  - `PaletteJump.swift:583`: use 2B's one-time export scope once it exists.
  - Check tutorial steps that expect only the clicked file to change, or that point at the quick export button.
  - A saved setting for dismissing the large-folder hint (B24).
- From 2C:
  - `PrivacySettingsView` (E56): new wording, and don't show "Connected" for a key that hasn't been checked.
  - `SettingsEditingAndAISections`: 2C's notice and limit wording.
  - `LuttyTimelineUI`: icons and label lines for E43.
  - `PrimaryActionHeader`: one shared "running, with Cancel" state. **Do this first**, with the tool-row pattern, because 2B and 2C wait for both.
  - "Unify" becomes "Reel" in visible text in the palette, `WorkspaceView`, `LuttyApp` and `TabArtwork`. Ids, setting keys and CLI names stay.
- **Layout plan:** approved: 368 pt automatic inspector and the 48 pt row, with "Full strip for video" as a remembered setting. A width the person has set themselves stays. Add a test that keeps the stage at 45% or more and the 16:9 picture at 40% or more at 1440×900, because the margin is thin. No label may be cut off at 368 pt; the capture will check this.
- **Moved controls:** Reset UI and Expand Preview must stay easy to find: menu, palette and shortcut.
- **C20:** build the one "Clearer Speech" button. A level for each shot isn't built; the owner has made it separate work with its own plan.

## Extra requests

- **To 2B, from 2D:** the "Row" choice in `MediaSelectorEdgeColumn`, with the thumbnail helper made non-private. The A39 badge in `BackgroundJobsTray`. F25 wording in Export files.
- **To 2B, from 2C:** empty-tray text in `MediaSelector`. "Reel" for "Unify" in `MediaPanel`, `AutomationWorkspace`, workflow and batch files. A Find Frames button in the video Export pane.
- **To 2A, from 2D:** report the name and signature of `EditingScopeLine`. F25 wording in `Style*`. "Compose › Composite" in `CanvasModeBar`.

## Everyone

- New setting keys: the stream that adds one also adds its registry entry, CLI access and test.
- If something you need from another stream isn't there yet, finish your other work first. If it's still missing, report it and don't build a second version.

## Seen in the round-one app (`.build/ux/r1-projects/shots/`)

These are the current look, so use them instead of the old captures. A full set is being written to `.build/ux/r1/`.

| Seen | Who |
|---|---|
| `project-stream`: "Allow Camera" appears three times (header, Sources, stage). Keep it in the header and on the stage; the Sources row states the fact only | 2D |
| `project-stream`: two filled blue buttons at once ("Choose Screen…" and "Allow Camera"). One filled button per view | 2D |
| `project-stream`: a white outline round the whole stage with no keyboard use. Show the focus ring only for keyboard focus | 2D |
| `project-stream`: the page, a section and the tab are all called "Stream", and "6 Camera" reads as six cameras. Name the scene clearly | 2D |
| `project-edit-media`: Library has an icon-only button alone on the right, with large gaps. Label it and join it to the group | 2B |
| `project-edit-export`: the Export button doesn't say what it will do; the card repeats only "Original Size". Covered by your step 3 | 2B |
| `project-edit-media`, `-export`: the small header artwork beside the tab titles (`TabArtwork`) is so faint and cropped that it looks like a smudge. It was there before round one. Drop it where the header has tabs; keep the larger artwork at the foot of the panel | 2D |
| `project-edit-media`: the timeline tools are ten unnamed icons in a tight block. Covered by A28 | 2D |
