# Audit B — getting files in, choosing among them, getting results out

Evidence base: unmodified `main` captures in `.build/ux/before/` and `.build/ux/before-projects/`, plus source reading. Nothing was built or run. Paths without a folder are in `Sources/LuttyApp/`. "Inferred" marks anything not seen directly in a capture or in code.

## 1. Verdict

The machinery is strong: batch edits are one undo step, skips are explained, culling hands over cleanly to export. The two weak points are the rules a person has to guess. Selecting files with ⌘-click leaves out the file on screen, so "copy this look to those 20" pastes onto the wrong file or none; and a new project exports a padded 4:5 Instagram file with GPS included, whatever the source is. Multi-file export then behaves as N separate exports, with N Finder activations and N toasts. **The one change that would help most is a single selection rule: the file on screen joins the selection when a multi-selection starts, and every command acts on that selection (B1, proposal 2).**

### Jobs traced (steps counted from code and captures, not timed)

| Job | Steps | Target | Result |
|---|---|---|---|
| (a) Open a folder, enhance one photo, export | Open Folder… (1) → choose and Open (2) → pick the photo if it isn't the first (0–1) → Enhance (1) → Export tab (1) → Export (1) = **6–7**; ⇧⌘E replaces the last two and gives **5–6** | T2 ≤ 5 | **Fails by mouse.** Counting the folder dialog as one step gives 5–6. The file is also a padded 4:5; choosing a better preset adds at least 2 (open Preset, click a tile, maybe scroll) |
| (b) Copy a look to 20 others, after selecting | ⇧⌘C, ⇧⌘V = 2 if the current file is in the selection. Tile right-click ▸ Copy Edits / Paste Edits = 4 clicks. Batch ▸ Copied Edits ≈ 5 | T3 ≤ 3 | **Passes on one route, fails on the natural one** (B1) |
| (c) Export again with the same settings | ⇧⌘E = 1. Mouse: Export tab → Export = 2 | T4 ≤ 2 | **Passes** |
| (d) Reject bad shots, export only picks | Media ▸ Cull (1–2), X or P per shot (auto-advances), Export N Picks… (1), Export (1) | — | **Good flow**, spoiled at the end by one Finder activation per file (B2) and a scope that stays on Picked (B19) |

## 2. Findings

| ID | Title | Severity | Criteria | Size |
|---|---|---|---|---|
| B1 | ⌘-click selection excludes the file on screen, so paste misses it | Major | T3, L5 | M |
| B2 | Exporting N files opens Finder, toasts and copies captions N times | Major | F5, T2 | M |
| B3 | GPS location is included by default on an Instagram export | Major | F5, L7 | S |
| B4 | Every new project defaults to a padded Instagram 4:5 | Major | T2, D3 | M |
| B5 | Files export card names the source, not the output | Major | F5, I3, guide §5.6 | M |
| B6 | Apply Edits to… silently widens its target to Shown or the whole folder | Major | W2, L5 | S |
| B7 | Export progress is at the bottom, one card per file, with no total | Major | F3, F5 | M |
| B8 | Batch's "Select files first." link does nothing | Major | R3 | S |
| B9 | Carousel card states an order the export won't use; one slide is exportable | Major | I3, R3, D2 | S |
| B10 | Sets shows another preset's filename, size and advice | Major | F5, D2 | M |
| B11 | Files export is about four screens long, nested three deep | Major | L4, L6 | M |
| B12 | Summaries and segments are truncated | Major | L2, D2 | S |
| B13 | Export blockers point to sections that don't exist | Major | R2, R3 | S |
| B14 | Media and Search & Filter don't say a filter is on | Major | D2, L5 | S |
| B15 | Marking from a tile's menu ignores the selection | Minor | I3 | S |
| B16 | Workflows shows three filled buttons | Minor | L1 | S |
| B17 | Remove Saved Workflow has no confirmation and no undo | Minor | R5 | S |
| B18 | A second export is refused while the first prepares | Minor | F4 | S–M |
| B19 | Export scope stays on Picked after Export Picks | Minor | L5 | S |
| B20 | A preflight warning is shown as a one-line code chip | Minor | L2, R2 | S |
| B21 | Icon-only buttons for unfamiliar actions | Minor | W2, D1 | S |
| B22 | Implementation terms in labels | Minor | W3 | S |
| B23 | Recently used presets vanish from their category | Minor | L4 | S |
| B24 | Large-folder hint returns on every launch | Minor | R4 | S |
| B25 | Small targets in the tray and tab headers | Minor | A3 | S |
| B26 | Relinking works one file at a time | Minor | R2 | M |
| B27 | Toast can't share or open the result | Minor | F5 | S |
| B28 | Stack badge covers the file name | Minor | L2 | S |
| B33 | Search field has no spoken name; matte slider speaks “0.04” | Minor | A5, A6 | S |
| B29 | The same control appears twice | Polish | I3 | S |
| B30 | Media opens almost empty; the Examples grid repeats the tray | Polish | D3 | S |
| B31 | "Cull" three times; "Folder Automation" is one checkbox | Polish | W1 | S |
| B32 | The strip's position bar looks like a scroller; edited and current marks are faint | Polish | L5, L7, A2 | S |

Major 14, Minor 15, Polish 4, Blocker 0. For Polish items the criterion listed is the nearest one, not a failure.

### Major

**B1 — ⌘-click selection excludes the file on screen, so paste misses it** (T3, L5; size M; risk medium)
- Evidence: `WorkspaceLoading.swift:572-581` (⌘-click only toggles the clicked file; the current file is neither added nor changed). `EditClipboard.swift:176-178`: `editPasteTargets` is the selection only when the current file is in it, otherwise the current file alone. `EditClipboard.swift:224-225` then removes the copy's source.
- What happens: edit A, ⌘-click 20 others, ⇧⌘C, ⇧⌘V. Targets are {A}, minus the source A, so nothing is pasted, although 20 tiles are ticked. Worse: copy A, click B, ⌘-click C to F, paste. Only **B** changes, and B isn't ticked.
- The same rule means ⌘-clicking one other file leaves Multi Preview with one item, because `MultiPreviewPlayback.swift:12-14` uses only the selection and needs two. Export ▸ Selected files also leaves out the photo on screen.
- Why it matters: this is how people select in Finder, Photos and Lightroom. The failure looks as if copying is broken.
- Fix: in `chooseMedia`, when a ⌘-click starts a multi-selection (`batchSelection` empty) and a current file exists, add the current file first, then toggle the clicked one. In `editPasteTargets`, return `batchSelection` whenever it is non-empty, on every tab. If the current file isn't in it, name the target in the command: "Paste Edits to 20 Selected". Update the paste button's "current file only (not in selection)" tooltip and the `LibrarySelection` tests.
- Risk: it changes a documented rule ("a plain click never changes the selection" still holds). Check Batch, Cull and tutorial steps that expect the clicked file alone. No conflict found in `DECISIONS.md`.

**B2 — Exporting N files opens Finder, toasts and copies captions N times** (F5; size M; risk medium)
- Evidence (code only; the capture harness disables reveal): plain multi-file exports from `enqueueExports` (`WorkspaceExport.swift:942-1040`) and `exportMixedMediaEdit` (463-570) set no group ID. `handleCompletedExportHandoff` (1780-1886) therefore reaches its ungrouped branch once per file and calls `didCompleteExportHandoff` (1701-1740), which shows the toast, calls `activateFileViewerSelecting` and copies that file's caption. The reveal setting defaults to on (`LuttySettings.swift:895`).
- Why it matters: exporting 20 picks pulls Finder to the front 20 times while the person tries to keep working. The toast says "Saved" one file. Share holds only the last file. The clipboard ends with the last caption.
- Fix: give every multi-file export a `groupID` and a plain-files group type, and reuse the export-set branch, which already waits for `groupFinished`. One toast: "Exported 20 files to export/". One reveal, one Share with all outputs. Copy a caption only when every output shares it. When some fail: "Exported 18 of 20 — 2 failed", with Show Failed. The carousel branch also never hands off if any slide fails (`allSatisfy == .done`); use the same finished rule there.
- Risk: queue retention and retry work by `groupID`. Extend their tests.

**B3 — GPS location is included by default on an Instagram export** (F5, L7; size S; risk low)
- Evidence: `video-export--expanded-p1…p4`, `video-export-carousel-export--expanded-p2` and `video-export-export-sets--expanded-p1` all show Include Location (GPS) ticked in an untouched project. `MediaEditExportSettings` defaults `stripGPS` to false (`Sources/LuttyProject/ProjectExportConfiguration.swift:68`). `Project/WorkspaceProject.swift:1604` applies it, overriding the live default of off (`Workspace.swift:1739`) and the preset's own `defaultIncludeLocation`. The carousel tooltip says "Off by default for social privacy" (`ExportPanel.swift:649`).
- Clicking the already selected tile flips it off (`WorkspaceExportPresets.swift:224-225`), so the state depends on history. It also makes the section's reset arrow show in an untouched project (`WorkspaceSectionResets.swift:494`).
- Why it matters: a person can publish the coordinates of their home while the app says it doesn't.
- Fix: default `stripGPS: true`. For a stored project with no `stripGPS` key, use the active preset's `defaultIncludeLocation`. When location is on and the file has coordinates, show "Includes location" as a chip on the export card.
- Risk: existing projects that stored an explicit `false` keep it; they can't be told apart from a deliberate choice. Say so in the changelog. Check that the CLI default agrees.

**B4 — Every new project defaults to a padded Instagram 4:5** (T2; size M; risk medium)
- Evidence: `video-export` shows a 16:9 clip with black bars and "Export preview · Instagram Feed (4:5) · 1080 × 1350 · padded". The preset default is `instagram-feed` in `ProjectExportConfiguration.swift`, applied by `WorkspaceProject.swift:1560-1604`. Settings are per project, so each new project starts there again.
- Why it matters: the likeliest first export is a full photo or clip. This gives a smaller picture with bars, which reads as a mistake.
- Fix: add an "Original" preset as the first tile for both kinds: same shape and size, JPEG for photos, H.264 or HEVC for video. Seed a new project from the last preset used per kind, app-wide, and fall back to Original. If the chosen preset pads or crops, say so on the card: "Adds bars — source is 16:9", with Crop to Fill beside it.
- Risk: tutorials, CLI parity and tests may assume `instagram-feed`. The default is a product choice, so ask the owner.

**B5 — Files export card names the source, not the output** (F5, I3, guide §5.6; size M; risk low)
- Evidence: `video-export` shows "Pacific-Arena-Cove-Stereo.mp4" and one chip. `video-export--expanded` shows the real name, `Pacific-Arena-Cove-Stereo__instagram-feed.mp4`, only inside Destination. `Sources/LuttyProject/ProjectExportPlan.swift` builds the line from `currentFileName`. `project-reel-export` already does it properly: output name, `1920×1080`, `30 fps`, `H.264 SDR`, `0:40`.
- `StructuredConsequenceCard` (`PrimaryActionHeader.swift:261-312`) draws the destination as plain text, though the guide calls it clickable. It splits a joined string on " · ", so a file name containing " · " breaks the card.
- Why it matters: the card is the last check before exporting, and it doesn't say what will be made.
- Fix: replace the joined string with a struct: `filename`, `destination`, `destinationURL`, `tokens`, `notice`. Fill it from `exportPreviewPlan`: output name, size, format, estimated file size where known. Make the destination a button that opens the folder, with Change… in its menu. For many files: "20 files", then "14 photos → Original JPEG" and "6 videos → 1080p H.264".
- Risk: the accessibility label and consequence tests use the joined string.

**B6 — Apply Edits to… silently widens its target** (W2, L5; size S; risk low)
- Evidence: `ApplyEditsToPopover.swift:150-161` builds Selected from `selectedTargets` minus the current file. `335-346` then falls back to Picked, else Shown, else the whole folder. With B1's selection the popover opens on every shown file rather than the 20 ticked ones, unless there are picks.
- Why it matters: the button does state its count, and undo works, but a person who has just selected 20 files doesn't expect 400.
- Fix: use `batchSelection` minus the current file for `.selected`. If it is empty, keep Selected chosen, disable Apply and say "Select files in the tray, or choose another group." Never pick a wider scope for the person.

**B7 — Export progress is at the bottom, one card per file, with no total** (F3, F5; size M; risk low)
- Evidence: `ExportPanel.swift:496-512` puts Recent Deliveries after the export sections and Post Notes. In `UnifiedExportQueueView.swift` each active ungrouped job gets its own card and Cancel. No exporting state was captured, so the appearance is inferred.
- Why it matters: after pressing Export nothing changes near the button, and cancelling 20 files takes 20 clicks.
- Fix: while a group from B2 runs, replace the button with "Exporting 3 of 20 · 40%", a bar and Cancel All, as Batch already does (`BatchPanel.swift`, progress row). Then show "Exported 20 files" with Show in Finder and Share in the same place. Keep the full history in Activity. Let error text wrap fully instead of stopping at two lines.

**B8 — Batch's "Select files first." link does nothing** (R3; size S; risk low)
- Evidence: `video-batch` shows the underlined link. The empty-scope blocker has no section ID, and its action (`BatchPanel.swift:245-254`) handles only a collapsed tray, or Shown with cull filters. With the default Selected scope and a visible tray, no branch runs. The same sentence is repeated under Apply, and "→ Export Selected (0)" is enabled.
- Fix: for Selected, make the blocker two real actions: "Select Shown (6)" and "Use Shown Files". For Picked: "Open Cull". Remove the repeated note, and hide the export link at zero.

**B9 — Carousel card states an order the export won't use; one slide is exportable** (I3, R3; size S; risk low)
- Evidence: `video-export-carousel-export--expanded-p1` shows the chip "Profile Grid order" while Slide order reads "Library Order". The chip reads the stored flag, which defaults to true (`ProjectExportConfiguration.swift:71`, `ProjectExportPlan.swift:269`). The picker and the export use `effectiveBatchCarouselOrderMode` (`WorkspaceCarousel.swift:390-396`), which falls back to library order when there is no custom grid. When the flag is false, the chip says "Selection order", a third name.
- In the same capture the button is live and reads "Export Carousel (1 Slides)" while an amber note far below says "Carousels need at least 2 items."
- Fix: pass the effective mode's title into the plan. Block below two slides: "Add at least one more file", with a Use Shown Files action. Fix the plurals: "Export Carousel (6 Slides)", "Export Set (1 Output)". Replace the "4:5" headline with the subfolder name.

**B10 — Sets shows another preset's filename, size and advice** (F5, D2; size M; risk low)
- Evidence: `video-export-export-sets--expanded-p1`. The set is YouTube 1080p, Reel and Poster Frame, yet the example reads `…__instagram-feed.mp4`, the stage says "Video + Vertical + Poster · 1080 × 1350" (a 4:5 frame that none of the three outputs has) and preflight quotes Instagram loudness. `WorkspaceExport.swift:2283-2287` takes the size from the Files preset's preview plan.
- Why it matters: the preview promises a shape that won't be made.
- Fix: list the outputs in the section, one row each: name, size, format. Clicking a row previews that output; default to the first. Build the example name and preflight from the set's own members.

**B11 — Files export is about four screens long, nested three deep** (L4, L6; size M; risk medium)
- Evidence: `video-export--expanded-p1…p4`; `ExportPanel.swift:528-607`. Destination & Framing ▸ Format & Frame Processing ▸ Frame Processing is three levels, and the GPS choice sits inside the second. Reel Cover appears for a Feed 4:5 export because the only test is "is a video". Post Notes shows for every preset.
- Fix: see proposal 1. As a first step: show Reel Cover and "Show 3:4 Grid Crop on Reel" only for Reel presets; show Post Notes only for social presets; move privacy out of Format to sit beside Destination; flatten Frame Processing into rows.

**B12 — Summaries and segments are truncated** (L2; size S; risk low)
- Evidence, all captured: "Fit Whol…s/export/", "Loudness normalisat…ets about −14 LUFS.", "Documents…rt-carousel/", "Documents/export/ (e…ples live inside the app)"; segments "Copied Ed…" (`video-batch--expanded-p1`) and "Nor…" (`video-media-cull…--expanded-p2`).
- Fix: section summaries carry one short fact: "export/ · padded", "1 note". Preflight: "1 note" or "2 warnings", never the sentence. Batch segments: "Enhance | Look | Match | Copied" (check against the existing names). Burst Grouping: a menu instead of segments.

**B13 — Export blockers point to sections that don't exist** (R2, R3; size S; risk low)
- Evidence: `WorkspaceExport.swift:2133, 2139, 2142` and `FrameProcessingControls.swift:189, 196` say "Output Settings"; the section is "Destination & Framing". Line 734 says "Choose Current file under Export which files"; the control is labelled "Files". "Select files first" opens the settings section, but the Files menu is above it. `VideoEffectsPanel.swift:182` and `ExportPresetViews.swift:93, 130` use the old name too.
- Fix: state the action, not the address: "Select files in the tray", "Choose Current file to split a panorama", "Set a target size". Send file-scope blockers to the Files menu. Add a test that every named section exists in `LuttySectionRegistry`.

**B14 — Search & Filter doesn't say a filter is on** (D2, L5; size S; risk low)
- Evidence: `video-media` shows no summary on that header, and `MediaPanel.swift:295` passes no `detail`. The tray does show a Filtered chip, but the tray can be hidden.
- Fix: `detail`: "Photos · Picks · 12 of 240", or "Off". Add Clear in the header when active.

### Minor

- **B15 — Marking from a tile's menu ignores the selection.** `WorkflowActions.swift:356` marks `[url]` only, while Paste Edits in the same menu uses the whole selection. Fix: use `editPasteTargets(clicked:)` and title it "Reject 20 Files". Add Export…, Show in Finder and Remove from Library (none found in the lines read). Size S, risk low (marks undo).
- **B16 — Workflows shows three filled buttons.** `video-batch-workflows…--expanded-p1`; Record Steps and Save are `prominent: true` in `AutomationPanel.swift:1086, 1136`, beside the pinned Apply. Fix: only one is filled at a time. With no steps, Record Steps; otherwise Apply. Save is plain. Size S, risk low.
- **B17 — Remove Saved Workflow has no confirmation and no undo.** `AutomationPanel.swift:1154` calls `AutomationWorkspace.swift:935-944` directly. No undo found there. Fix: reuse the preset delete's Undo row. Size S, risk low.
- **B18 — A second export is refused while the first prepares.** "Already preparing an export." appears only as status text (`WorkspaceExport.swift:465, 947`; `WorkspaceCarousel.swift:284`). Fix: queue it. If that is too much, disable Export and say "Preparing the last export…". Size S–M, risk medium.
- **B19 — Export scope stays on Picked after Export Picks.** `WorkspaceCull.swift:133` sets it for good, so the next single-photo export sends every pick. The button does show the count. Fix: treat a hand-off as one use and restore the previous scope after the export, or when the person leaves Export. Batch's hand-off (`BatchPanel.swift:948`) needs the same. Size S, risk low.
- **B20 — A preflight warning is shown as a one-line code chip.** `exportHeaderConsequenceLine` (`WorkspaceExport.swift:2069-2078`) joins the sentence on with " · ", so the card draws it in monospaced, one-line, truncating text. Fix: the `notice` field from B5, drawn as a wrapped amber line. Size S, risk low.
- **B21 — Icon-only buttons for unfamiliar actions.** The bolt next to Export; the flag and checklist in Selection (`MediaPanel.swift:587, 590`); a lone photo icon on an empty Library row (`project-edit-media`, `PhotosWorkspace.swift:317`). The bolt runs the same export as the button in Files mode (`WorkspaceExport.swift:396-414`). Fix: remove the bolt (keep ⇧⌘E and show it in the Export tooltip). Use the labels "Select Picks", "Select Shown" and "Import from Photos…", the last beside Open Folder…. Size S, risk low; the bolt is also a tutorial or palette target to check.
- **B22 — Implementation terms in labels.** "Write caption .txt sidecar" (`ExportPanel.swift:681`, `PostNotesSection.swift:168`, `ReelExportView.swift:666`, `CompositeExportView.swift:555`) → "Save caption as a text file". "On-device VideoToolbox Super Resolution available…" (`FrameProcessingControls.swift:1218, 1221`) → "Super Resolution available". "Quality (0.1–1)" (`ExportPresetViews.swift:268`) → a 10–100 % slider. "Reject Blurry & Utility" (`CullInspectorControls.swift:283`) → name what Utility covers, for example "Reject Blurry & Screenshots" (the exact coverage of that check was not confirmed); its result message says "blurry" even when utility shots were rejected (`WorkspaceCull.swift:61-63`). "0 / 2,200 · 0 #" → "0 of 2,200 characters · 0 hashtags". Size S, risk low.
- **B23 — Recently used presets vanish from their category.** `ExportPresetViews.swift:55-75` filters recent IDs out, so the grid rearranges after each export. Fix: keep every tile in its place and let Recent duplicate up to two. Size S, risk low.
- **B24 — Large-folder hint returns on every launch.** The dismissal lives in view state (`MediaSelector.swift:164, 243, 2645`). Fix: store it in settings, with the other dismissed tips. Size S, risk low.
- **B25 — Small targets.** From the audit script: Expand burst stack 92×19, Dismiss timeline tip 16×16, Inline Enhance Steps 51×14. From code: strip arrows 21×30, Clear Similar 20×20, preset "⋯" 22×22. Fix: 28 pt for constant controls, 24 pt elsewhere, by padding the hit area. Size S, risk low.
- **B26 — Relinking works one file at a time.** `WorkspaceLibrary.swift:1099-1106` opens a panel for one file. The open panel has no message naming the missing file and no type filter, so a wrong type is refused afterwards (line 1115). `MissingMediaResolver` relinks some moved files by itself; how it behaves after a whole folder moves wasn't tested. Fix: "Locate Folder…", matching the rest by name; title the panel "Find IMG_1234.jpg" and filter by kind. Size M, risk medium.
- **B27 — Toast can't share or open the result.** `ExportSuccessBanner.swift` offers only Show in Finder, for 8 seconds; Share is inside Post Notes (`ExportHandoffStrip.swift`). Fix: add Share and Open, and keep the toast while the pointer is over it. Size S, risk low.
- **B28 — Stack badge covers the file name.** "Lavender · S-Log3" in `video-media-cull…`. The gold best-shot star also stays on thumbnails in Export and Batch (`MediaSelector.swift:824`), with no meaning there. Fix: put the count on the picture's lower left; show the star only in Cull. Size S, risk low.
- **B33 — Two controls VoiceOver can't describe.** In `ax/video-media--expanded-p1.txt` line 20 the Media search field has no title, description or identifier (its placeholder may still be spoken; check with VoiceOver). In `ax/video-export-carousel-export--expanded-p1.txt` line 31 Matte border speaks 0.04, while the screen says 4%. Fix: set the search field's accessibility label from its placeholder in `LuttySearchField`; add `.accessibilityValue("4 per cent")` to the slider at `CarouselExportControls.swift:269`. Size S, risk low.

### Polish

- **B29 — The same control appears twice.** Two ways to save a preset (`ExportPresetViews.swift:93`, `ExportPanel.swift:587-596`; the second's icon is blank in the capture). The caption-file toggle twice in Sets (`…export-sets--expanded-p2`). Custom Folder and Choose Folder…. Steps… and Change in Settings in Batch. Mark buttons on both the stage and the Cull section. Keep one of each; for marks, keep the stage. Size S.
- **B30 — Media opens almost empty.** `video-media`: five closed headings, and the Examples grid repeats the tray's six tiles. Fix: open Search & Filter by default, show Info for the current file, and reduce Examples to its toggle while examples are loaded. Size S.
- **B31 — Naming.** Media ▸ Cull ▸ Cull: call the section "Review". "Folder Automation" holds Include Subfolders in this capture, plus two toggles in code (`MediaPanel.swift:279-292`): call it "When Opening a Folder". Size S.
- **B32 — Tray marks.** The strip's thin position bar looks like a scroller but can't be dragged (`MediaSelector.swift:444`): make it work or remove it. The edited mark is a 5 pt dot (1158-1163, 1308-1313): use the small sliders icon other photo apps use. Give the current file a stronger mark than a border. Size S.

## 3. Structural proposals

**1. Export as one short page** (B4, B5, B7, B11, B12). The same skeleton for Files, Carousel, Sets and Reel.

```
[ Export 20 Files                                ]   ← becomes progress + Cancel All
  IMG_0412.jpg  and 19 more            export/ ▸     ← click opens the folder
  14 photos · Original JPEG    6 videos · 1080p H.264
  ⚠ 3 files will have bars added        Crop to Fill
Files        Selected files (20)  ▾
Preset       [Original] [Last used] [Feed 4:5] [Reel]   All Presets…
Save to      Beside each file · export/  ▾    ☐ Include location
▸ Size, format and framing             same as preset
▸ Caption and hand-off                 (social presets only)
```

**2. One selection rule with an action bar** (B1, B6, B8, B15). Two or more selected files replace the "N selected" chip in the tray with a bar that names its target. The bar is the same on every tab.

```
20 selected   Copy look from IMG_0412 ▸   Pick   Reject   Export 20…   Clear
```

T3 becomes one click after selecting. Scope menus stay for Picked and Shown.

**3. An export is one thing, however many files** (B2, B7, B18, B27). One group record per press of Export, holding the files, progress, outputs and failures. The button area, toast, Finder reveal, Share, Dock progress and Activity all read that record. Carousels and sets already work roughly this way; plain files should join them.

## 4. Keep

- Batch edits and marks as one undo step, with messages that give counts and reasons for skips.
- Cull: P / X / U with auto-advance, previewed Auto-pick counts, and the direct "Export N Picks…" hand-off.
- A mixed photo and video scope splitting into two presets by itself.
- Scope menus with live counts, and disabled items that say why ("mark files as Pick first").
- The tray's Filtered chip, Clear Filters, and the warning when selected files are hidden by a filter.
- Existing files are never overwritten, and the panel says so.
- ⇧⌘E from any tab, one-click preflight fixes, Undo after deleting a preset, VoiceOver announcement on completion.
- The Reel export card: the model for B5.
- Info's Reading, Failed and Empty messages; confirmation before clearing missing media that has saved edits.

## 5. Not verified

- **States not captured when this was finished:** the whole photo pass, every usable tray state (grid, hidden, filter popover, three selected, Multi Preview, Expand Preview) and the complex photo and video passes. Findings about the tray menu, Multi Preview and photo exports rest on code alone.
- **The first baseline run failed at the photo pass.** `.build/ux/before.log` recorded no "Sony RX100 V · RAW" thumbnail and no photo states, and the next capture (`tray-menus.png`) was a blank white image when viewed. That file and `video-help.png` were gone from `shots/` minutes later, and a rerun of the photo, tray and complex passes was queued behind `.build/ux/when-unlocked.sh`. This report uses none of the rerun's captures.
- **Never captured:** exporting, finished, failed and disk-full states; the success toast; missing media; an empty folder; scan progress on a large folder. B2 and B7 need one real 5-file export to confirm how they feel.
- **Skimmed, not read in full:** `WorkflowNodeCanvas.swift`, `WorkflowNodeInspector.swift`, `Sources/LuttyWorkflowUI/`, `MediaVersionsController.swift`, `CullController.swift`, `MultiPreviewPlayback.swift`. No claim is made about the graph editor.
- Step counts come from code and captures; nobody timed them or watched a person.
- Whether GPS reaches the file was checked as far as the export settings (`WorkspaceExport.swift:1073-1076`), not in an exported file.
- The default preset (B4) and the wider use of the selection (B1) are product choices. No conflicting entry was found in `DECISIONS.md`, but the owner should confirm both.
