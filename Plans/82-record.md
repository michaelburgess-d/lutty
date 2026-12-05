# Record

One **Record** tab holds everything for recording, compositing and presenting, in three subtabs:

| Subtab | What it does | Plan |
|---|---|---|
| **Capture** | Choose camera, microphone and screen, then record them as separate synced files | This plan |
| **Composite** | Arrange sources with layouts, switch between them, add title cards, export | [80](80-composite-NEXT.md), [81](81-composite-single-recording-NEXT.md) |
| **Stream** | Show the live composition on a virtual display for sharing into a call | [83](83-stream-NEXT.md) |

**Status (5 Dec 2026):** stage 1, review, **Record capture hardening**, and the **Plan 80 stage 0 preview spike** (Route A selected: one player per source + Core Image/Metal) are built and verified headlessly. Capture hardening covers `SCContentSharingPicker` ("Choose Screen…") default App flow with temporary window exclusion, per-stream real-time writer gates with `.dropWhenNotReady` backpressure, planner bitrates/profile levels/2 s GOP/6 s fragments, native `420v` pixel buffers + explicit NCLC tags (and macOS 14 Rec.709 alignment), live AVFoundation drift telemetry, archival WAV crystal-drift handling + ramped drop concealment, stateful `AVAudioConverter` normalization + embedded audio fault isolation, pure camera format scoring + horizon rotation (without `.medium` preview poisoning), RIFF WAV crash repair, `record session recover` CLI + App recovery UI, ExFAT exclusive publication + post-rename `FileIdentity` tracking, shared `RecordDiskSpace` (reusing `VolumeSpace`) + rolling observed write-rate guard, `willSleepNotification` + host-clock timing + off-main-actor workspace hygiene, and the `CompositeLayout` schema lock (top-left origin contract, `.bottomLeft` flip, integral pixel snapping, stable slot IDs, 9:16 portrait variants, optional border/shadow/mirror/anchor, validation). Manifest version 2 adds `layoutID`, `attachments` (optionally copied when the take finishes), `cues` (Mark), and optional additive NCLC/drift/dropped-frame/`embeddedAudioInterruption`/`pointerLogFileName` fields. The CLI has `record devices|plan|run|session show|session recover` and `composite layouts`. Real-hardware, TCC and live GUI checks are listed in [OPEN_ISSUES.md](../OPEN_ISSUES.md#record-capture-tab). **Next:** [Plan 89](89-record-live-screen-share-and-layout-studio-NEXT.md) fixes live screen-share compositing into the setup preview, keeps camera/screen preview active when Cmd-Tabbing off Lutty, and upgrades the layout canvas into an interactive Layout Studio with custom alpha visual borders & Styles; alongside Composite stage 1 (manual Composite and Capture hand-over on `LuttyCompositionCore`). [Development handoff](development-resume.md)

The owner chose this structure on 4 December 2026 and named the tab and the Composite and Stream subtabs. "Capture" is this plan's name for the first subtab and is easy to change.

The three subtabs share **one project**: the sources, the layout, the title cards and the output size. Pick a camera in Capture and it is the Camera source in Composite and Stream. Choose a layout in any of them and the others show it. The subtab bar sits at the top of the tab; a recording or a stream keeps running when you move between subtabs, and a small indicator on the bar shows which are active.

This plan covers the tab itself and the Capture subtab, which captures everything a talk or demo needs in one press: the webcam, the microphone and a chosen display or window, each as its own file in a session folder, together with the background and content videos you picked. The session opens in [Composite](80-composite-NEXT.md) already in sync, with roles set and a standard layout applied, so there is a watchable result seconds after you stop.

## Why

Composite needs separate streams. Getting them today means running a camera app and a screen recorder side by side, then finding and lining up the files. Recording inside Lutty removes both chores:

- **No sync step.** Every stream is stamped from one clock while recording, so offsets are known exactly.
- **No role guessing.** Lutty knows which file is the camera and which is the screen because it made them.
- **Switching can happen live.** Layout and focus keys pressed during recording are logged as cues and become scenes in Composite. Nothing is baked in, so every choice can be changed afterwards.

Lutty has no capture code today: no camera, microphone or screen recording APIs are used anywhere in the app.

[Plan 83](83-stream-NEXT.md) covers the Stream subtab, which shows the live composition on a virtual display for sharing into a call.

## Experience

### Where it lives

Record goes first in the lower rail group: **Record, Unify, Batch, AI Generation**. It is the only new rail entry; Composite and Stream are subtabs inside it. Proposed shortcut `⇧⌘R`, unbound today (`⌘R` rotates). `⌃1`, `⌃2` and `⌃3` switch subtabs while the tab is in front.

### Setup

```
┌──────────────────────────────────────┬───────────────────────────┐
│                                      │ Camera    [FaceTime HD ▾] │
│      Live preview of the standard    │ Microphone [MacBook Mic ▾]│
│      composition, with your camera   │   ▁▂▃▅▃▂▁  level          │
│      and screen in their slots       │ Screen    [Display 1 ▾]   │
│                                      │   ☑ System audio          │
│                                      │ Background [beach.mp4 ▾]  │
│                                      │ Content 1  [slides.mp4 ▾] │
│                                      │ Content 2  [demo.mov  ▾]  │
│                                      │ Layout     [Presenter ▾]  │
│                                      │ Save to    [~/Movies/… ▾] │
│  ● Record      00:00      58 min left│ Name       [Talk]  Take 1 │
└──────────────────────────────────────┴───────────────────────────┘
```

1. Choose a camera, a microphone, and what to record on screen: a display, one window, or one app.
2. Optionally add a background and any content videos or images. These are existing files; Record attaches them to the session.
3. Pick the standard layout. The preview shows it live, with your real camera and screen in place.
4. Choose where sessions are saved.

Any source can be set to None. Camera and microphone alone, or screen alone, are valid sessions.

### Recording

1. Press **Record** (`⌘Return`). A 3-second countdown runs, then all streams start together.
2. Present as normal in other apps. Lutty's own windows are left out of the screen recording.
3. A small control strip floats on screen, and a menu-bar item shows the elapsed time. Both have Stop and Mark.
4. Optional live cues, by global keys that work while another app is in front:

| Cue | Proposed key | Becomes in Composite |
|---|---|---|
| Layout 1–9 | `⌃⌥1`…`⌃⌥9` | A scene cut to that layout |
| Next focus | `⌃⌥Tab` | A scene cut changing the focus source |
| Start Content 1 / 2 | `⌃⌥[` / `⌃⌥]` | That content video placed to start at this moment |
| Mark | `⌃⌥M` | A moment at this time ([plan 54](54-moments-NEXT.md)) |
| Redo from here | `⌃⌥⌫` | A marker; Composite offers to cut back to the previous one |
| Stop | `⌃⌥.` | Ends the recording |

5. Press Stop. Files are finalised and the review screen appears.

Cues are optional. A recording with none simply opens in Composite with the standard layout throughout.

### Review

After stopping, the tab shows the standard composition playing: your layout, your recorded streams, your cues as scenes.

- **Continue in Composite** switches subtab to adjust it.
- **Quick Export** to render it as it stands.
- **Record Another Take** keeps the setup and increments the take number.
- **Reveal in Finder** shows the session folder.
- **Discard Take** moves the take to the Bin after confirmation.

### What is saved

```
Talk 2026-12-04/
  Take 1/
    camera.mov        webcam video with the microphone audio
    screen.mov        display or window, with system audio if chosen
    voice.wav         optional separate lossless microphone file
    session.json      the manifest
  Take 2/
    …
```

The manifest records each stream's file, role, start time on the shared clock, size and frame rate; the attached background and content files; the chosen layout; and every cue with its time. In stage 4, pointer positions during recording will write to an append-only sidecar file referenced by `pointerLogFileName` in `session.json` (keeping the manifest well below its 1 MB limit), so Composite's zoom-on-activity can use exact data instead of inferring it from pixels.

Background and content files are referenced where they are by default, with an option to copy them into the session folder so it is self-contained.

## Design

### Capture

| Stream | API | Notes |
|---|---|---|
| Screen | ScreenCaptureKit `SCStream` | Display, window or app. Excludes Lutty's windows. Delivers frames only when the screen changes, so timestamps are irregular. |
| System audio | The same `SCStream` with audio capture | Excludes Lutty's own sound. |
| One app's audio | Core Audio process taps, where the system has them | Record sound from the chosen app only, such as the slides or demo app, and leave out everything else. Falls back to system audio. See [plan 94](94-macos-platform-apis-NEXT.md). |
| Screen target picker | `SCContentSharingPicker` | The system picker; avoids repeated permission prompts on recent macOS. |
| Camera | `AVCaptureSession` with a video data output | Any system camera, including an iPhone used as a camera. An iPhone's Desk View appears as its own camera and can be added as a content source: an overhead view of the desk with no extra hardware. |
| System video effects | The system's own Center Stage, Portrait and Studio Light | Lutty shows which are active on the chosen camera and a button that opens the system's control for them. It does not reimplement them. |
| Microphone | `AVCaptureSession` audio data output | Any input device, with a level meter before recording. |
| Writing | One `AVAssetWriter` per file | Fragmented MOV, so a crash or power loss leaves playable files. |

Lutty targets macOS 14. The availability of each call, and whether a newer simpler recording API should be used when present, must be checked against the SDK before the capture code is written.

### One clock

Every sample buffer carries a presentation time from the host clock. Each writer starts its file at the first sample it receives and the manifest stores that time. Composite places each stream at its offset; no audio matching is needed. The cues and the pointer log use the same clock.

### Formats

| Setting | Default | Choices |
|---|---|---|
| Camera | Native size and rate, HEVC | H.264, ProRes |
| Screen | Native pixels capped at 4K on the long edge, 30 fps, HEVC | Full Retina size, 60 fps, H.264 |
| Microphone | AAC in `camera.mov` | Also write `voice.wav` at 48 kHz |
| Colour | Camera as delivered; screen in sRGB | — |

`camera.mov` carries the microphone audio so it is a usable clip on its own. When `voice.wav` is also written, the manifest marks the camera's audio as a duplicate so Composite does not play both.

### Live preview

The setup preview draws the chosen layout from live camera and screen frames at reduced size, using Composite's layout code. During recording the preview is off by default, because the user is presenting elsewhere; a small monitor window, excluded from capture, can be turned on.

### Controls while recording

- **Floating strip and menu-bar item.** Both are excluded from the screen recording. Neither needs an extra permission.
- **Global keys.** Registered as system hot keys, which do not need Accessibility permission. They are active only while recording.
- **Pointer log.** Pointer position is sampled about 30 times a second. Logging clicks as well may need a further permission; confirm before including it.

### Safety

- **Disk space.** Show the recording time left at the current bitrates. Warn at 10 minutes, stop cleanly at 1 minute.
- **Device loss.** If the camera or microphone disconnects, that stream ends and is marked in the manifest; the others continue. The strip shows the fault.
- **Quit and sleep.** Quitting during a recording asks first, then finalises files. Sleep is prevented while recording.
- **Switching tabs** does not stop a recording. The Jobs tray shows it.
- **Privacy.** Nothing leaves the Mac. The system's own camera, microphone and screen indicators stay visible.

### Handing over to Composite

`CompositeProject(session:)` builds a project from the manifest:

- sources with roles and offsets already set;
- the chosen layout as the starting scene;
- one scene per layout or focus cue;
- content videos placed at their start cues;
- Mark cues as moments on the camera source;
- the pointer log attached to the screen source.

This is a pure function from manifest to project, which is where most of the testing goes.

## Implementation

### New files

- `Sources/LuttyCore/Record/RecordSession.swift` — the manifest types, take naming, and reading and writing `session.json`.
- `Sources/LuttyCore/Record/RecordPlan.swift` — pure: turns chosen settings into the file list, formats and an estimated size per minute.
- `Sources/LuttyCore/Composite/CompositeProject+Session.swift` — manifest to project.
- `Sources/LuttyApp/Record/RecordCapture.swift` — the capture sessions and writers, behind a protocol so tests can feed synthetic buffers.
- `Sources/LuttyApp/Record/RecordWorkspace.swift`, `RecordPanel.swift`, `RecordControlStrip.swift`, `RecordReview.swift` — state, setup, the floating strip and menu-bar item, the review screen.
- `Sources/LuttyCLI/RecordCommands.swift`.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/LuttyApp.swift` | `Page.record`; add it first in `utilityTabs`. Group with other edits to this file. |
| `Sources/LuttyApp/Record/RecordWorkspace.swift` | A `RecordSection` of `capture`, `composite` and `stream`, the subtab bar, the shared project, and the activity indicators. |
| `Scripts/build-app.sh` | Add `NSCameraUsageDescription` and `NSMicrophoneUsageDescription` to the generated Info.plist. Only the Photos usage string is there today. |
| `Sources/LuttyApp/ExportAppDelegate.swift` | Include an active recording in the quit confirmation. |
| `Sources/LuttyApp/BackgroundJobs.swift` | A `.recording` job kind. |
| `Sources/LuttyCore/Shortcuts.swift` | `.recordTab`, `.startRecording`, and the global cue keys as a separate, user-editable set. |
| `Sources/LuttyApp/LuttySettings.swift` | Last-used devices, formats and the sessions folder. |
| `Sources/LuttyCLI/Contract.swift` | The commands below. |

## CLI contract

```sh
lutty-cli record devices
lutty-cli record plan [--camera ID] [--microphone ID] [--display ID | --window ID] [--system-audio] [--background PATH] [--content PATH...] [--layout NAME] --folder PATH [--name NAME]
lutty-cli record run [same flags] --duration SECONDS
lutty-cli record session show FOLDER
lutty-cli composite new PROJECT.json --session FOLDER
```

- `record devices` lists cameras, microphones, displays and windows with their IDs and formats.
- `record plan` reports the files that would be written, their formats and the estimated size per minute, without recording.
- `record run` records for a fixed time and returns the manifest. It needs the same system permissions as the app, granted to whatever runs the CLI.
- `record session show` validates and prints a manifest.

## Verification

- **Manifest tests (`RecordSessionTests`).** Round-trip `session.json`; take numbering; a manifest with a lost stream; an older manifest version.
- **Plan tests.** Settings resolve to the right files and formats; the size estimate scales with resolution and frame rate.
- **Session to project (`CompositeSessionTests`).** Pure data: offsets carry over exactly; each cue becomes the right scene at the right time; a content start cue places that source; Mark cues become moments; a session with no cues gives one scene.
- **Capture with synthetic sources.** Feed generated 64×36 video and tone buffers with known timestamps through the capture protocol. Assert each file decodes, the manifest offsets match the injected times within one frame, and files are playable after the writer is abandoned mid-recording. Give the suite a `.timeLimit`.
- **Real devices.** Camera, microphone and screen capture cannot run in automated tests or by agents. A manual checklist covers: each source alone and together, window and app capture, Lutty's windows absent from the recording, global keys while another app is in front, device unplugged mid-take, low disk, quit during recording, and a 30-minute take checked for drift between camera and screen.
- **CLI.** `record plan` and `record session show` in the CLI suite; `record run` only in a manual, permission-granted run.
- **App.** Build the `LuttyApp` target and capture `ui screenshot --page record`.

## Stages

1. **Record and save.** Device pickers, screen target, the three streams on one clock, fragmented writing, the session folder and manifest, the floating strip, disk and device safety, permissions strings, CLI `devices`, `plan` and `session show`.
2. **Hand-over and review.** Manifest to Composite project, the review screen with the standard composition, Quick Export, takes. Needs plan 80 stage 1.
3. **Live preview and attachments.** The setup preview in the chosen layout; background and content files in the session.
4. **Cues.** Global keys, the cue log, scenes and content starts from cues, Mark and Redo, the pointer log.
5. **Extras.** A notes window excluded from capture; a second camera, including Desk View; system video effect status; one app's audio; region capture.

Size: **L**. Stage 1 is **M** and is useful on its own as a multi-stream recorder.

## Dependencies

- **[80 · Composite](80-composite-NEXT.md)** stage 1 for the review and hand-over. Stage 1 of this plan does not need it.
- **[54 · Moments](54-moments-NEXT.md)** for Mark cues. Without it, marks are kept in the manifest only.
- **[22 · Match Audio](22-match-audio.md)** for the primary-track rule, which the duplicate-audio flag relies on.

## Risks and open questions

- **Permissions and ad hoc signing.** Lutty is signed ad hoc on each Mac. macOS ties camera, microphone and screen-recording permission to an app's signature, so each update is expected to ask for all three again. A stable Developer ID signature would stop that. This is the main reason to revisit signing, and it is an owner decision.
- **Screen recording prompts.** Recent macOS versions re-ask for screen recording permission periodically unless the system picker is used. Use the picker by default.
- **Irregular screen frame timing.** Screen capture delivers frames only on change. Files must keep real timestamps, and Composite and the per-file editor must handle them; the frame-rate policy work in the plans queue applies.
- **Drift.** Camera and screen share a clock, but audio devices run on their own. Check a long take for drift between microphone audio and camera video, and correct by timestamps, not by sample count.
- **Load.** Two hardware encodes plus a live composite preview should be comfortable on Apple silicon with 16 GB; an 8 GB Mac may struggle. Keep the preview off during recording by default and measure dropped frames in stage 1.
- **Global keys.** Chosen keys may clash with the app being demonstrated. They must be editable and easy to switch off.
- **Notifications.** A banner arriving mid-recording is captured. Lutty cannot turn on a Focus itself; the setup pane should remind the user.
- **Retina screen size.** A 5K display at full pixels produces very large files. The 4K cap is the default for that reason.
