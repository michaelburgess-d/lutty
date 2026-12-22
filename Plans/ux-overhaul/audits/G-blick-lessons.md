# Blick: UX and workflow lessons for Lutty

Research date: 2026-12-22. Blick was at Beta 0.5.2. Many of its screenshots show earlier versions (0.0.7 to 0.4.1).

## Summary

- Blick is a keyboard-first video editor, not a photo or styling app. It has no presets, masks, culling, before/after or history panel. It is worth studying for its timeline, command palette, export and hints, and for little else.
- Lutty already matches or beats it in several of those areas, so the list below covers only gaps confirmed in Lutty's captures or source.
- The most valuable finding came from measuring Lutty alongside Blick. With the bundled examples, Lutty's picture covers **7% to 12.5% of the window**, although its stage covers 47%. The cause is a deliberate default that never enlarges small media.

### How to read the evidence

- **Seen**: visible in an image or video frame I looked at.
- **Claimed**: Blick's website, documentation or changelog says so. I did not run the app.
- **Inferred**: my reading of the evidence.

Blick images are in `images/` and are listed in `images/INDEX.md`. Lutty captures are in `.build/ux/before/shots/` and `.build/ux/before-projects/shots/`. Source paths are relative to `Sources/`.

---

## 1. What Blick is

**Claimed**
- A new non-linear video editor by Dihedron Software GmbH for Windows and macOS, with Linux to follow. It is written from scratch with its own interface toolkit.
- Main promises: immediate scrubbing without indexing, editing while a render runs, keyframe curves in the timeline, and a palette that reaches every action and setting.
- Paid, perpetual licences. Without one, everything works including export, but saved projects cannot be reopened.

**Inferred**
- It is aimed at experienced editors who work by keyboard. The held-key tools, dense timelines and technical labels all point that way.

### Core workflow

| Step | What happens | Evidence |
|---|---|---|
| 1. Start | Opens on a blank project; name it later | Seen: `videos_create-first`. Autosave is claimed |
| 2. Import | Drop files on the Media table or the timeline | Seen: `docs_media_overview`, `docs_media_drag` |
| 3. Place | A ghost shows where the clip will land | Seen: `docs_media_drag` |
| 4. Cut | Hold a key for knife, slip, range or ripple; release to leave | Seen: `docs_timeline_knife`, `_slip`, `_range`, `_ripple`. Hold and release behaviour is claimed |
| 5. Arrange | Move, scale and type directly on the canvas | Seen: `docs_monitor_overview`, `docs_monitor_text_edit` |
| 6. Adjust | Add effects from a searchable list to a stack of cards | Seen: `docs_effects_add_menu`, `docs_effects_overview` |
| 7. Animate | Keyframes and curves open inside the timeline | Seen: `docs_timeline_keyframe_graph` |
| 8. Render | Set format, render, keep editing | Seen: `docs_render_overview`, `docs_render_progress`, `videos_live-render` |
| 9. Finish | A summary offers Open and Show in folder | Seen: `docs_render_summary` |

---

## 2. Screen by screen

### Layout and picture size

Measured from the images, to the nearest few pixels.

| Screen | Picture share of window |
|---|---|
| Blick, default layout (`docs_overview`) | 9.4% |
| Blick, blank start (`videos_create-first`) | 10.2% |
| Blick, dense project (`videos_scrubbing`) | 13.9% |
| Blick, custom layout with no Media panel (`videos_live-render`) | 33% |
| Blick, full screen (`docs_monitor_fullscreen`) | 100% |
| Lutty, Pacific Ocean example (`video-looks.png`) | 7.1% |
| Lutty, Lavender example (`00-launch.png`) | 12.5% |
| Lutty, reel export (`project-reel-export.png`) | 43.9% |
| Lutty, the stage area itself (`video-looks.png`) | 47.3% |

Blick's picture is small because panels crowd it. Lutty's stage is large, but the picture does not use it.

### Area by area

| Area | Seen in Blick | Comment |
|---|---|---|
| Density | High. Small text, tight rows, up to six areas visible | Works for experts; Lutty should stay calmer |
| Hierarchy | The focused panel has a coloured outline; tabs group Inspector, Effects and Render | Focus is clear, but no main action stands out except Render |
| Adjustments | Effect cards with values shown as filled bars. Later versions replaced thumb sliders with these | Same direction as Lutty's pills. Many values have no unit |
| Masks | None seen | Lutty is ahead |
| Presets | None for looks. Easing presets and a "LUT support" roadmap entry only | Lutty is ahead |
| Media | A text table with no thumbnails, search per column, usage counts and bins (`docs_media_table`) | Good for logging, poor for choosing pictures |
| Culling | None seen | Lutty is ahead |
| Export | Estimated maximum size and length before rendering; percentage, frames, elapsed and remaining during; summary after | Strongest area; see lessons 2 and 6 |
| History | Undo and redo, with the last step named in the status bar. "Undo tree" is on the roadmap | Lutty's History is ahead |
| Commands | One palette for actions and settings, with setting controls inside results | See lesson 3 |
| Hints | Status bar shows the hovered panel, mouse actions and the hovered button's key | See lesson 4 |
| Terminology | "Intrinsics", "Clip Handle", "Debug", "FLTP", "Bits per pixel" | Fails Lutty's W3 |
| Onboarding | None seen. The blank project gives no first step | Fails D3 |
| Empty states | One helpful line in the Inspector; Media, Monitor and Timeline are simply empty | Fails R1 |
| Keyboard | Every action can be rebound, up to three keys each; bindings can be searched by key (`docs_title_keybindings`) | Lutty already finds shortcuts by pressing keys |

---

## 3. Lessons for Lutty, ranked by user value

Sizes: S under 30 lines, M under 200, L more. They are estimates from reading the code, not from a build.

### 1. Let the picture fill the stage by default

- **Evidence:** the Monitor picture fits its panel in every Blick layout I saw (`docs_monitor_overview`, `videos_live-render`). Its changelog also says new clips now fill the frame by default, where they used to fit inside it. That is about clip placement, so it only supports the principle.
- **Principle:** the picture is the work. Unused stage around it is lost space.
- **Lutty today:** the examples open at 7.1% and 12.5% of the window (`video-looks.png`, `00-launch.png`). `ViewerZoomMode.fitToActual` is the default and never enlarges (`LuttyApp/WorkspaceStores.swift:110`, `LuttyApp/PreviewOverlays.swift:313`). By calculation, 1080p footage would cover about 28% of this window. Larger media already fills the stage.
- **Change:** open media at Fit, and keep Actual Size one key away (`2` today). Show "Fit" in the zoom readout. If softness is a worry, limit default enlargement to about 2× and label the readout, for example "Fit · 180%".
- **Result:** 16:9 media would cover about 46% of this window. I did not measure 1440×900, which is the size L3 specifies.
- **Criteria:** L3, T1. **Size:** S.
- **Risk:** medium. This reverses a deliberate choice, cited in the code as Plan 131. I found no owner decision on it in `DECISIONS.md`, so ask first. Enlarged video looks softer, and sharpness must still be judged at Actual Size.

### 2. Show time remaining for exports

- **Evidence:** `docs_render_progress` shows percentage, frames, elapsed and remaining time. Its documentation says the rest of the app stays usable during a render.
- **Principle:** a percentage alone does not tell someone whether to wait or carry on.
- **Lutty today:** export rows show a percentage, a bar and Cancel (`LuttyApp/Project/UnifiedExportQueueView.swift:139`). I found no time remaining in the export queue or Activity. Lutty does copy the edits into each job when it is queued (`LuttyApp/WorkspaceExport.swift:993`, `:1004`), so editing on is safe, but I saw nothing that says so.
- **Change:** show "42% · about 1 min left" once an estimate settles, in both the queue and Activity. Add one line to active jobs: "Uses your edits from when you clicked Export." If the file has changed since, offer Export Again.
- **Criteria:** F3, F4, F5, T4. **Size:** M; S for time remaining alone.
- **Risk:** low. Early estimates jump about, so hide them for the first few seconds.

### 3. Change settings inside the command palette

- **Evidence:** `docs_title_palette` has a working slider in the result row. `docs_title_palette_choice` opens a second page when a command needs a choice.
- **Principle:** if someone has found the setting, let them change it there.
- **Lutty today:** the palette finds settings, but choosing one closes it and jumps to the Settings page (`LuttyApp/CommandPalette.swift:505`, `:649`). It already explains why a command is unavailable; Blick hides such commands, so keep Lutty's way.
- **Change:** show a toggle, menu or value control in the row for simple settings. `LuttySettings/SettingsRegistry.swift` already holds each setting's type, limits and choices. Return changes the value; ⌘Return opens the setting in place. Start with on/off and choice settings.
- **Criteria:** T8, D1, A7. **Size:** M.
- **Risk:** medium. Arrow keys must still move between results, and VoiceOver must speak the value.

### 4. Show what the mouse and keys do here

- **Evidence:** `docs_status_hints` lists the mouse actions for the hovered panel. `docs_status_tooltip` describes the hovered button with its key. Hints change with the active tool.
- **Principle:** teach at the pointer, at the moment of use, without a tour.
- **Lutty today:** the timeline has one hint, "Drag ends to trim · B to split", which is hidden for good once dismissed (`LuttyApp/WorkspaceTray.swift:913`). Six one-time tips exist (`LuttyApp/TimelyTips.swift`). The status bar shows the file name and an update notice (`video-video.png`).
- **Change:** when the information area has nothing more important to show, use it for up to three short hints about the hovered region. Over the timeline: "Drag an end to trim · B split". Over a slider: "⌥ fine · Double-click to reset". Put it below progress and errors in the existing order (`LuttyApp/StatusTrayModel.swift:96`), and follow the current tips setting.
- **Criteria:** D1, R6, A7. **Size:** M.
- **Risk:** medium. Constantly changing text distracts. Wait about half a second, never animate it, and keep it at 4.5:1 contrast; Blick's looks too faint.

### 5. Cut where the pointer is

- **Evidence:** `docs_timeline_knife` draws the cut line at the pointer, across the clip and its linked audio, before the click. The chip lights while the key is held.
- **Principle:** aim, see the result, then act.
- **Lutty today:** every split uses the playhead (`LuttyApp/WorkspacePlayback.swift:296`). That includes the right-click menu, which cuts at the playhead rather than where the person clicked (`LuttyApp/TimelineEditor.swift:476`). The scissors are disabled at the start of the clip (`video-video.png`).
- **Change:** first, add "Split Here" to the right-click menu, using the clicked time; `splitTimeline(at:)` already accepts one. Then make a held `B` show a cut line across video and audio, with click to cut and release to leave. A tap on `B` keeps splitting at the playhead.
- **Criteria:** T5, R6, F1. **Size:** S for the menu item, M for the held tool.
- **Risk:** low for the menu. Medium for the held key: only the two compare actions support holding today (`LuttyCore/Shortcuts.swift:473`), and tap must stay instant.

### 6. Estimate the file size for every export

- **Evidence:** `docs_render_overview` shows estimated maximum size and length beside the file name. Its documentation says free disk space is checked at the start.
- **Principle:** answer "will this be small enough to send?" before the wait.
- **Lutty today:** an estimate appears only when a preset has a size target, or for WhatsApp video (`LuttyCore/ProductionExport.swift:2460`, `:2580`). Instagram Feed video shows frame and format but no size (`video-export--expanded-p2.png`). The reel summary shows size in pixels, rate, codec and length, but no file size (`project-reel-export.png`).
- **Change:** when the video bitrate is known, estimate from bitrate × length plus audio. Show "about 14 MB" in the summary card under Export, not inside a section. Where the bitrate is not known, show nothing rather than guess.
- **Criteria:** F5, T7, D2. **Size:** M.
- **Risk:** low. Say "about" or "up to", and compare estimates with real exports before shipping.

### 7. Say what will be pasted before pasting

- **Evidence:** `docs_clipboard_buffers` shows the type and count in each numbered buffer. `docs_effects_overview` shows a count on Paste.
- **Principle:** a clipboard is invisible, so describe it.
- **Lutty today:** Batch and Paste Edits Special name the source file (`LuttyApp/BatchPanel.swift:686`, `LuttyApp/RecipeControls.swift:316`). The ordinary Paste Edits command does not (`LuttyApp/EditClipboard.swift:381`). The Media button gives the number of targets, but not the source.
- **Change:** use one label everywhere: "Paste Edits from Lavender onto 3 Files". Name the edit groups in the tooltip. Skip numbered buffers; recipes already cover reuse.
- **Criteria:** T3, D1. **Size:** S.
- **Risk:** low. Shorten long file names in the middle.

### 8. Name what the controls will change

- **Evidence:** the Effects header names its clip (`docs_effects_overview`). With several clips selected, the Inspector gives the count and names the main one, which also has a heavier border (`docs_inspector_multiple`).
- **Principle:** never make people work out what a slider will change.
- **Lutty today:** the Look inspector has no file name at the top (`video-looks.png`). The name is at the bottom of the window, and the selection count is above the filmstrip. Shots do have their own scope header (`LuttyApp/StylesPanel.swift:613`).
- **Change:** add one quiet line under the Styles, Video and Text tabs: "Pacific Ocean", "Pacific Ocean · Shot 2", or "Pacific Ocean · 3 selected, changes this file only". Where edits do reach the whole selection, say that instead.
- **Criteria:** L5, T3, W1. **Size:** M.
- **Risk:** low, but it uses about 20 points of height. Check each control's real scope before writing the text.

### 9. Preview a trim while dragging

- **Evidence:** `docs_timeline_trim` and `docs_timeline_ripple` light the edges that will move, including linked audio. Text, colour and media all show a ghost first (`docs_timeline_text_mode`, `docs_media_drag`).
- **Principle:** show the result during the gesture, not after it.
- **Lutty today:** dragging a trim handle updates a tooltip and snap guide, then applies the trim on release (`LuttyTimelineUI/NLEVideoLaneView.swift:1247`, `:1263`). From the code, the clip edge and picture do not follow. I could not watch it happen.
- **Change:** shade the part to be removed, on both video and audio, and show the new first or last frame on the stage. Keep a single undo step on release.
- **Criteria:** F1, F2, I2. **Size:** M.
- **Risk:** medium. Decoding frames during a drag can stutter, so reuse filmstrip frames first.

### 10. Type titles on the picture

- **Evidence:** `docs_monitor_text_edit` and `videos_text-editing` show the text being edited in place on the canvas.
- **Principle:** change the thing itself, where it is.
- **Lutty today:** adding text already selects its words in the inspector, ready to type (`LuttyApp/WorkspaceEditing.swift:93`), so T6 is probably met. Double-clicking text on the picture opens its adjustments instead of a cursor (`LuttyApp/TextCanvasInteraction.swift:23`).
- **Change:** double-click to type on the picture. Escape or a click outside finishes, as one undo step. Date and place tokens should appear as single units.
- **Criteria:** T6, I2, R6. **Size:** L.
- **Risk:** high. The editor must match the rendered text through zoom, rotation and tokens. Do it after the others.

### 11. Set a shortcut from the palette

- **Evidence:** palette results without a shortcut have a "+" that assigns one (`videos_command-palette-settings`).
- **Principle:** offer the shortcut when someone has just searched for the command.
- **Lutty today:** rows show existing shortcuts, but setting one means going to Settings › Keys. Its recorder and conflict checks can be reused (`LuttyApp/SettingsKeyRecorders.swift`).
- **Change:** add "Set Shortcut…" to the selected row, with the same conflict message as Settings.
- **Criteria:** D1, A7. **Size:** M.
- **Risk:** low. Build it with lesson 3.

### Suggested order

1. **Quick wins:** 7, "Split Here" from 5, and time remaining from 2.
2. **After an owner decision:** 1.
3. **Next:** 6, 8 and 4.
4. **Together, as palette work:** 3 and 11.
5. **Later:** 9, the held cut tool from 5, then 10.

---

## 4. Already covered in Lutty

These looked like lessons until I checked the code. Don't rebuild them.

- Find a shortcut by pressing it, and see conflicts (`LuttyApp/LuttySettingsPanel.swift:836`).
- Give reasons for unavailable palette commands (`LuttyApp/CommandPalette.swift:1717`).
- Keep existing files by adding a suffix (`LuttyApp/WorkspaceExport.swift:1918`).
- Say when an export has finished, with Show in Finder (`LuttyApp/ExportSuccessBanner.swift`).
- Show effect badges on clips, magnetic snapping and hover time on the ruler.
- Restore unsaved projects from the Project Hub (`LuttyApp/Project/ProjectHubView.swift:353`).
- Offer a clear first step and useful empty states (`hub-left.png`, `project-composite-compose.png`).

## 5. What Blick does worse, or would be wrong for Lutty

| Blick | Why not for Lutty |
|---|---|
| Picture at 9% to 14% in its standard layouts | Colour and detail cannot be judged at that size (L3) |
| Bright orange, red and green beside the picture, and a green box around it | Strong colour nearby affects how people judge colour |
| Media as a text table without thumbnails | People choose photos by eye |
| Fully free docking, tabs and windows | Adds setup and lost panels. Lutty's fixed areas are easier to learn |
| Long context menus, some with more than 15 entries | Hard to scan, and hidden from people who never right-click (I5) |
| Technical labels and debug entries | Fails W3 |
| Values without units | Fails W5 |
| With several clips selected, an added effect goes only to the last one (claimed) | A likely surprise. State the scope or apply to all |
| Held keys as the main way to reach tools | Hard for some people. Any held tool needs a click alternative (A7) |
| No first-run guidance | Fails D3 |
| Rewinding a render | Useful for long timelines, but Lutty's exports are mostly short and queued. High cost, low value |
| Saved projects locked without a licence | Holds people's own work back |

## 6. Problems noticed in Lutty along the way

- **Two commands share ⇧⌘S:** Save Project As and Save Frame to Exports (`.build/ux/before/menus/main-menu-bar.txt:30` and `:140`; `LuttyApp/LuttyApp.swift:564`; `LuttyCore/Shortcuts.swift:598`). I did not test which one runs.
- **Two filled buttons in one pane:** Add Mask and Save Recipe (`video-looks--expanded-p2.png`). Add Mask also appears twice in its own section (L1).
- **Shortened labels:** "Nor…" for burst grouping (`video-media-cull-review-bursts-and-pick-keepers--expanded-p1.png`) and "Copied Ed…" in Batch (`video-batch--expanded-p1.png`) (L2).

## 7. What I could not establish

- **How Blick feels.** Speed, smoothness and shortcut comfort are claims. The brief ruled out running the app.
- **Its accessibility.** Nothing on the site shows VoiceOver support. Contrast remarks are by eye, not measured.
- **The current look of every screen.** Many images come from older versions.
- **Some meanings.** The yellow dot in the Media table is not explained in the pages I read, and I could not tell whether roadmap items such as thumbnails have shipped.
- **Pages not opened:** the licence page (excluded by the site's robots file), legal and old-version download pages, German pages, the forum, social accounts and the YouTube release video. `sitemap.xml` does not exist.
- **Not read closely:** the scripting reference.
- **Lutty in motion.** I used still captures and source code only. I did not build or run it, and looked at 20 of its captures rather than all of them. Exports in progress, multi-selection and trimming were not captured in what I viewed.

## 8. Coverage

- **Images:** 128 downloaded, 128 viewed. 118 show the product or its output, 9 are blog drawings or charts, and 1 is a video poster. Most were viewed on near-full-size contact sheets.
- **Videos:** 19 demo clips downloaded. I viewed six still frames from each, not the full playback.
- **Text:** the home, documentation (interface part), changelog, pricing, blog, about, download and student pages.
