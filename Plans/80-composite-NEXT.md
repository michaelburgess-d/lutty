# Composite

**Composite** is a subtab of the [Record](82-record.md) tab, beside Capture and [Stream](83-stream-NEXT.md). It builds one video from several sources recorded together: a face-to-camera video, a desktop recording, slides or demo videos, a background, and one or more audio tracks. You choose a layout template, Lutty places the sources, and you switch layouts and focus along the timeline. Title cards are templated and filled in when inserted.

This plan covers several separate sources ("multi-source"). [Plan 81](81-composite-single-recording-NEXT.md) covers one pre-composited recording, such as a meeting export, treated as if it were several sources. [Plan 82](82-record.md) defines the Record tab and its Capture subtab, which creates the sources; a session recorded there opens here with roles, sync and scenes already set, so the sync and role guessing below are only needed for files made elsewhere.

## Scope guard

Composite is **scenes and layouts**, not a layer editor. A scene is a stretch of time with one layout and one assignment of sources to its slots. There is no free layer stack, no per-layer keyframing and no multi-track clip editing. Each source is still cut, cropped, graded and cleaned in the ordinary per-file tabs. That limit is what keeps this fast, and it is a deliberate choice: a general compositor is one of the things Lutty should not become.

## Concepts

| Term | Meaning |
|---|---|
| **Source** | One file with a role and a time offset. Its saved edits (crop, look, cuts, audio) apply, as they do in Unify. |
| **Role** | What a source is: Camera, Screen, Content, Background, Voice, Music. |
| **Layout** | A template: a set of slots on the canvas. |
| **Slot** | A place in a layout: a frame, a shape, a fit rule, and what it shows (Focus, Secondary, Camera, Background). |
| **Focus** | The content source currently being talked about. Layouts show it large; the others are Secondary. |
| **Scene** | A time range with a layout, a focus, and a transition in. |
| **Title card** | A scene with no sources, built from a card template and text fields. |

## Experience

### The tab

```
┌───────────┬──────────────────────────────────────┬──────────────┐
│ Sources   │                                      │ Layouts      │
│  ◉ Camera │            Canvas viewer             │ ▣ ▣ ▣ ▣      │
│  ▭ Screen │   (drag a slot to adjust it)         │ ▣ ▣ ▣ ▣      │
│  ▤ Slides │                                      │ Scene        │
│  ▨ Backgr.│                                      │ Source       │
│  ♪ Voice  │                                      │ Titles       │
├───────────┴──────────────────────────────────────┤ Audio        │
│ Scenes  │ Title │ Cam  │ Screen+cam   │ Slides+… │ Output       │
│ Camera  ▁▂▃▅▂▁▁▂▃▂▁ (waveform, shows sync)       │              │
│ Screen  ▁▁▂▂▁▁▃▂▁▁▁                              │              │
└──────────────────────────────────────────────────┴──────────────┘
```

Composite is the second subtab of Record: **Capture · Composite · Stream**. The three share one project, so sources, layouts and title cards set in one are the same in the others. Composite works equally on files that were never recorded in Lutty: drop them into the Sources bin.

### Primary workflow

1. Open Composite and drop in a camera video, a screen recording, a slide deck video and a background image.
2. Lutty guesses each source's role and lines them up in time by their sound. Each guess is shown on the source and can be changed.
3. Pick a layout tile. The tiles are drawn with your own sources, so you see the real result.
4. Press Play. While it plays, press `1`–`9` to switch layout and `Tab` to change the focus source. Each press makes a cut at the playhead, like a vision mixer.
5. Or click **Suggest Scenes** and review the cuts Lutty proposes.
6. Insert a title card at the start, type the title, and export.

### One lesson template

Offer a reusable **Lesson** template across Capture, Composite and Stream. It remembers the preferred camera and microphone, source roles, voice settings and title-card style. Start with three scene buttons, **Camera**, **Screen + Camera** and **Whiteboard**. Whiteboard points to the chosen iPad or whiteboard source and gives the writing the usable area of the frame.

1. **Set up.** Choose the template and confirm the live preview and mic. For Zoom or Teams, Stream preflight shows the outgoing composition, active mic and the share target to choose in the meeting app.
2. **Teach.** Put the same three scene switches beside the live preview in Capture and Stream. Keep **Mark**, **Retake from Here**, and the mic and recording state visible while recording. Scene switches and markers use the existing cue log. Retake creates a review marker and preserves the source recording.
3. **Review and export.** Open the take at its marks in Composite with the same scenes and labels. Put **Trim**, **Clean Voice**, and **Add Title Card** within reach of the preview and selected scene. Export with the template's delivery settings.

Verify by recording a short camera introduction, a desktop demonstration and a whiteboard segment. Reopen the take and confirm scene switches and marks are in sync, the retake can be trimmed, and the voice and title settings carry through export. Repeat the scene switches in a live Zoom or Teams share and confirm that the outgoing composition matches the preview.

### Built-in layouts

| # | Layout | What it shows |
|---|---|---|
| 1 | Presenter | Background fills the frame. Focus sits in a large central panel with rounded corners and a shadow. Camera is a circle at top left. |
| 2 | Presenter with thumbnail | As Presenter, plus the Secondary source as a small square in a corner. |
| 3 | Side by side | Camera on one third, Focus on two thirds, over the Background. |
| 4 | Screen | Focus fills the frame. Camera is a small circle in a corner, or hidden. |
| 5 | Picture in picture | Focus fills the frame. Camera is a rounded rectangle at bottom right. |
| 6 | Camera | Camera fills the frame, for introductions and asides. |
| 7 | Camera with panel | Camera fills the frame. Focus is a panel on one side. |
| 8 | Two up | Focus and Secondary at equal size over the Background. |
| 9 | Title card | A card template and text. |

Any layout can be adjusted by dragging slots in the viewer and saved as a custom layout. A layout change inside one scene affects that scene; **Apply to All Scenes Using This Layout** spreads it.

### Slots

Each slot has a frame, a shape (rectangle, rounded, circle), a fit (fill or fit), a border, a shadow and an order. Slots use fractions of the canvas, so one layout works at 16:9, 9:16 and square, with a per-aspect variant where the default does not suit.

### Title cards and lower thirds

- A **card template** has a background (colour, gradient, image, video, a blurred frame of a source, or a map of where the clips were shot) and named text fields: title, subtitle, speaker, date. The map is a MapKit snapshot, uses the network, and sits behind the same Privacy switch as place names.
- Inserting a card asks for the text and makes a scene. Fields accept tokens such as `{date}`.
- A **lower third** is the same idea as an overlay on a scene: a name and role over the Camera for a few seconds.
- Both reuse the existing text rendering, fonts and presets from the Text tab.

### Automatic help

Every automatic result is a suggestion the user can see and change. None is hidden.

| What | How | Stage |
|---|---|---|
| **Sync** | Line sources up by matching their audio, by envelope correlation or a ShazamKit signature match, whichever [plan 94](94-macos-platform-apis-NEXT.md)'s probe shows to be more reliable. Fall back to capture time ([plan 53](53-capture-metadata-and-clip-organisation-NEXT.md)), then to a manual nudge against the waveforms. | 2 |
| **Roles** | A face filling much of the frame suggests Camera. Flat colour, sharp edges and a moving cursor suggest Screen. Long still periods with sudden full-frame changes suggest slides. A still image suggests Background. An audio-only file suggests Voice or Music. | 2 |
| **Camera framing** | Centre the camera's circle or panel on the face, and follow it smoothly, using the face cues Auto Frame already reads. | 2 |
| **Scene names** | Read the largest text on a slide or screen with Vision text recognition and use it as the scene's name in the lane, for example "Pricing" instead of "Scene 7". The same text makes scenes searchable. | 5 |
| **Suggest Scenes** | Screen activity (cursor movement, changing pixels) suggests Focus on the screen. A long still screen while speech continues suggests the Camera layout. A slide change suggests a cut. The opening suggests a title card then Camera. | 5 |
| **Zoom on activity** | Within a screen scene, zoom towards where the cursor and changes are, and ease back out. | 5 |
| **Background removal** | Cut the person out of the Camera source and place them over the Background with no circle or frame. | 6 |

### Zoom within a source

A scene can show part of a source instead of all of it: a **focus region**, with an eased move in and out. This is how "zoom into this part of the screen" works. It is a property of the scene, set by dragging a rectangle on the source, and is the one place Composite animates anything.

### Audio

- Choose the **primary voice**: the camera's microphone, a separate recording, or the screen recording's audio.
- Other source audio is off by default, with a level per source.
- Music ducks under the voice, as Unify's soundtrack does.
- [Match Audio](22-match-audio.md) and the existing voice isolation and denoise apply per source.

## Design

### Project

A `CompositeProject` is a saved document: sources with roles and offsets, layouts in use, scenes, card templates and text, audio choices and output settings. It is stored in the library, exportable as JSON, and has its own undo history in the Composite subtab.

It follows Unify's three-step shape, so the app and CLI share one engine:

1. `Composite.analyze(project)` measures sources: size, duration, audio envelope, faces, activity.
2. `Composite.plan(project, analysis)` is pure and returns a `CompositePlan`: for every scene, each slot's source, source time mapping, frame, shape and transition.
3. `Composite.frame(plan, at:)` and `Composite.render(plan, to:)` draw it.

### Time

There is one master clock. Each source has an offset on it. A scene shows whatever each of its sources has at that master time; a source that has ended shows its last frame or its slot is left to the Background, per a project setting. Per-file cuts on a source are respected through the existing timeline mapping.

### Rendering

Export can follow Unify's approach: pull frames per source, composite with Core Image, write with `AVAssetWriter`, and mix audio from PCM. The Unify writer, PCM reader and mixer are private to `Sources/LuttyCore/Unify/` today. Either extract a shared core for both features, or give Composite its own smaller copy first. That choice needs the Unify thread.

### Live preview

Switching by key while playing needs real-time preview of several videos at once, which Unify does not have (it renders a draft). Two routes:

- **Several synced players.** One `AVPlayer` per visible source, each with a video output, driven from one clock and composited each refresh. This matches how the main viewer already works (an `AVPlayerItemVideoOutput` feeding Core Image).
- **One composition with a custom compositor.** All sources as tracks of one `AVMutableComposition`, with an `AVVideoCompositing` class drawing the layout. One player, and the same compositor can serve export.

Stage 0 is a spike to choose between them on real files: a 4K screen recording, a 1080p HLG camera clip and a video background, playing together.

### Suggestions versus commits

As with [moments](54-moments-NEXT.md), detector output is a suggestion and is not in history. Accepting a suggested scene, role or sync offset is a commit and is undoable.

## Implementation

### New files

- `Sources/LuttyCore/Composite/CompositeProject.swift` — project, source, role, scene, card and output types.
- `Sources/LuttyCore/Composite/CompositeLayout.swift` — layouts, slots, the built-in set, per-aspect variants.
- `Sources/LuttyCore/Composite/CompositeAnalysis.swift` — source measurement, audio sync, role guesses, activity.
- `Sources/LuttyCore/Composite/CompositePlanner.swift` — the pure planner.
- `Sources/LuttyCore/Composite/CompositeRenderer.swift`, `CompositeRender.swift` — frame drawing and export.
- `Sources/LuttyApp/CompositeWorkspace.swift`, `CompositeBrowser.swift`, `CompositePanel.swift`, `CompositeTimeline.swift` — state, sources bin, inspector, scenes lane.
- `Sources/LuttyCLI/CompositeCommands.swift`.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/Record/RecordWorkspace.swift` | Host Composite as a section of the Record tab (plan 82 adds `Page.record` and the subtab bar). Composite adds no rail entry of its own. |
| `Sources/LuttyCore/Shortcuts.swift` | A `composite` scope for layout keys `1`–`9`, `Tab` and cut. Plain `1`, `2` and `0` are zoom keys elsewhere, so the scope matters. |
| `Sources/LuttyApp/LibraryStore.swift` | Saved Composite projects. |
| `Sources/LuttyApp/BackgroundJobs.swift` | A `.composite` job kind. |
| `Sources/LuttyCLI/Contract.swift`, `UIActions.swift` | Commands, `view page record --section composite`, UI actions. |

## CLI contract

```sh
lutty-cli composite layouts
lutty-cli composite new PROJECT.json [--camera PATH] [--screen PATH] [--content PATH...] [--background PATH] [--voice PATH] [--music PATH]
lutty-cli composite new PROJECT.json --session FOLDER
lutty-cli composite sync PROJECT.json [--method audio|capture-time] [--dry-run]
lutty-cli composite suggest PROJECT.json [--scenes] [--roles]
lutty-cli composite plan PROJECT.json
lutty-cli composite frame OUTPUT.png PROJECT.json [--time SECONDS]
lutty-cli composite run OUTPUT.mp4 PROJECT.json
```

The project file is the document the app saves. `composite plan` returns the scenes with each slot's source, source time and frame. `frame` and `run` follow Unify's conventions for existing outputs, staging and cancellation. With `--workspace`, each source uses its saved edits.

## Verification

- **Planner tests.** Pure data: a scene resolves each slot to the right source and time under an offset; a source that has ended follows the project rule; a layout resolves to the right frames at 16:9, 9:16 and square; a focus region maps to the right source rectangle; the same project gives the same plan.
- **Sync tests.** Two generated clips sharing a click track at a known offset are aligned within one frame. A pair with no shared sound reports that it could not sync, and does not guess.
- **Role tests.** With stub analysis values, the classifier's choices and its "unsure" case.
- **Render.** Generated 64×36 one-second sources through Presenter: the camera circle's centre pixel comes from the camera source, a panel pixel from the screen, a corner pixel from the background. Give the suite a `.timeLimit`.
- **Parity.** The same project gives equal plans in the app and CLI.
- **Performance script.** `Scripts/composite_playback.py` prints dropped frames for the stage 0 spike files. A measurement, not a test.
- **App.** Build the `LuttyApp` target and capture `ui screenshot --page record --section composite`.

## Stages

0. **Spike.** Real-time preview of three sources by both routes. Choose one.
1. **Manual Composite.** Project, sources with roles set by hand, manual offsets, the built-in layouts, the scenes lane with key switching, export, CLI.
2. **Sync, roles and camera framing.** The first automatic helpers.
3. **Title cards and lower thirds.**
4. **Custom layouts.** Slot dragging, saved layouts, per-aspect variants.
5. **Suggest Scenes and zoom on activity.**
6. **Background removal.** With [plan 10](10-smart-masks-NEXT.md)'s person mask.

Size: **L**, the largest plan in the set. Stage 1 alone is **L**; it delivers a usable tab with no automation.

## Dependencies

- **[53](53-capture-metadata-and-clip-organisation-NEXT.md)** for capture times as a sync fallback.
- **[54](54-moments-NEXT.md)** shares the activity and speech signals used by Suggest Scenes.
- **[22](22-match-audio.md)** and **[21](21-music-ducking-and-stem-separation-LATER.md)** for audio.
- **[10](10-smart-masks-NEXT.md)** for background removal.
- **[32](32-transitions-LATER.md)** for transition definitions shared with the per-file editor.

## Risks and open questions

- **Real-time preview is the main risk.** Three or four simultaneous decodes with compositing may not hold frame rate on older Macs. A fallback is to preview sources at reduced size and switch to full size on pause.
- **Screen recordings are large and often variable frame rate.** The existing frame-rate policy work applies; check a long 4K or 5K recording early.
- **Sync without shared sound.** A silent screen recording has nothing to match. Capture time is only as good as the two clocks; the manual nudge has to be easy.
- **Colour.** Sources may mix HLG camera footage with sRGB screen recordings. They must meet in one working space before compositing; explicit HLG input is still open in `OPEN_ISSUES.md`.
- **Shared render core.** Extracting Unify's writer and mixer is the clean route but touches code another thread owns.
- **Scope creep.** Requests for per-slot effects, animation and extra tracks will come. The scope guard at the top is the answer; new needs should become layouts or scene properties, or be declined.
