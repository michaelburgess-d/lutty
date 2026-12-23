# True Multicam

Record two or more cameras of the same person or scene — a face cam, an overhead desk cam, a side angle, a close-up of hands or hardware — as separate synced files, switch between angles live while streaming or recording, and re-cut the angle choices afterwards in Composite without re-syncing anything. This is true multicam (one angle fills the frame at a time), distinct from Composite layouts, which show several sources at once. Originally approved for the educator set. Deferred in the revised schedule until [Plan 141](141-edited-sources-and-sync-NEXT.md) proves single-camera recording sync, discontinuity recovery and matching Composite sound. Then measure drift separately for every angle and test disconnecting one camera without interrupting the others. Angle switching stays in Composite and does not require Plan 150.

## Why

A technical educator's classic setup is already multicam: face camera for talking, overhead camera for the whiteboard notepad, cables, soldering or a device in hand, maybe a wider room shot. Plan 82 Capture chooses **a** camera. The workaround — separate recordings aligned by eye, or living with one angle — either costs editing time or loses the close-up at the exact moment it teaches. USB webcams, Continuity Camera and spare phones make the hardware trivial; the missing piece is synced multi-camera capture and angle editing in one place.

## Experience

### Setup (Capture)

- `Record › Capture › Cameras` becomes a list: add 2–4 cameras, name each angle (`Face`, `Overhead`, `Side`, `Close-up`), reorder them, and choose the starting angle. Each row shows a live thumbnail, format and frame-rate choice, and per-camera exposure/focus lock where the device supports it.
- One **master audio** source (the chosen microphone) is the angle-independent soundtrack, exactly as today. Camera microphones are ignored unless explicitly added as scratch sync audio.
- Before recording, Capture shows a **bandwidth and load readout**: combined USB/encode load at the chosen formats, with a plain warning and a one-click step-down (`Use 1080p on Overhead`) when the combination is likely to drop frames on this Mac. Nothing fails silently at minute 40 of a lesson.

### Recording and streaming

- Every camera records its own file (`camera-face.mov`, `camera-overhead.mov`, …) on the shared session clock, plus the screen and microphone streams as in Plan 82, so all material stays re-editable in Composite.
- **Angle switching** is a live act, not an edit commitment: number keys, the floating strip, global `⌃⌥` cue keys and the menu-bar `Camera Angle` submenu (Plan 118) cut the programme picture (Stream output and the "switched" preview) to that angle. Each switch is logged as a timed cue in the session manifest.
- In Stream, angles appear as switchable inputs to the camera slot of the current layout, so a `Slides + Camera` layout can cut its camera corner from Face to Overhead mid-explanation while the slides stay put.
- Optional **auto-switch assist** (off by default): cut to the angle with the most motion (hands moving under the overhead cam) or to Face when speech starts after silence. It proposes by switching only in Preview until accepted, or stays fully off — automatic switching is never the default.

### Editing (Composite)

- A multicam session opens in Composite as a **multicam group**: the timeline shows one programme track where each segment carries its angle name, and clicking a segment (or pressing its number key with the playhead parked) swaps that segment's angle — same timing, same audio, different camera file. The logged live switches are simply the starting cut.
- The angle strip shows all angles' thumbnails at the playhead together (the angle viewer), so choosing is visual. Swaps are ordinary undoable Composite edits and render identically in preview and export.
- Imported files can form an ad-hoc multicam group too: select 2+ camera files and `Group as Multicam…` aligns them by audio waveform correlation (falling back to a manual nudge control), after which the same angle editing applies.

## Design

- Capture generalises Plan 82's single camera stream to N camera streams on the existing shared-clock session: one `AVCaptureSession` per device (or a multi-cam session where devices allow), each with its own writer, all stamped against the same host clock so alignment is by construction, not by later correlation. Per-stream start offsets go in the manifest as today.
- The programme picture is a switching decision over already-synced streams, recorded as timed angle cues in `RecordSession`; `CompositeProject(session:)` converts cues into the programme track's initial segments — the same pure manifest-to-project conversion Plan 82 uses for layout cues.
- Live switching in `LiveCompositor` is a source-selection change on the camera slot, so Stream, Capture preview and Composite preview all show the same programme picture.
- Frame drops are per-stream and recorded in the manifest; a dropped or disconnected angle freezes its last frame in preview, is marked in the angle viewer, and never stalls the other streams (Plan 82's device-loss rule, per camera).

## Implementation

### New files

- `Sources/LuttyCore/Record/MulticamGroup.swift` — angle list, angle-cue model, programme-track construction and audio-correlation alignment for imported groups (pure alignment math over PCM envelopes).
- `Sources/LuttyApp/Record/MulticamAngleViewer.swift` — multi-angle thumbnails at the playhead and swap interactions in Composite.

### Existing files to change

- `Sources/LuttyApp/Record/RecordWorkspace.swift`, `RecordPanel.swift`, `RecordCameraPreview.swift` — multi-camera device management, per-camera writers and previews, load readout.
- `Sources/LuttyCore/Record/RecordSession.swift` — per-angle streams and angle cues in the manifest.
- `Sources/LuttyApp/Record/LiveCompositor.swift`, `CompositeWorkspace.swift`, `CompositeStage.swift`, `CompositeTimeline.swift` — camera-slot angle selection, programme track and angle editing.
- `Sources/LuttyCore/Composite/CompositeProject+Session.swift` — multicam session → programme track.

## CLI contract

```sh
lutty-cli record devices                      # lists every camera with stable IDs
lutty-cli record plan --camera ID:Face --camera ID:Overhead --microphone ID --folder PATH
lutty-cli composite multicam group --files a.mov,b.mov --align audio
lutty-cli composite multicam set-angle --at 92.5 --angle Overhead
```

## Verification

- Two-camera fixture (generated device stubs plus one real-camera soak): both files' shared-clock offsets stay within one frame over a 30-minute take, and a clap/flash sync event lands on the same edited time in every angle.
- Angle swaps in Composite change only the programme picture — audio samples and segment boundaries are byte-identical before and after a swap.
- Imported-group alignment: two files with a known 1.37 s offset align to within one frame by waveform correlation; a silent file falls back to manual nudge with the reason stated.
- Load readout: choosing three 4K cameras on the test Mac warns before recording, and the suggested step-down records a full take with zero dropped frames in the manifest.

## Stages

1. **Multi-camera ISO capture:** 2–4 synced camera files, named angles, load readout, manifest support; Composite shows the angles as ordinary sources.
2. **Programme track and angle editing:** live angle cues, angle viewer, swap editing in Composite, imported-group alignment.
3. **Live Stream angle switching** from strip/menu bar/global keys, plus the optional auto-switch assist (preview-only until accepted).

## Dependencies

Plan 82 Capture/session clock, Plan 80 Composite, Plan 83 live compositor, Plan 118 angle menu. Plan 89's per-permission flow is unchanged (one Camera grant covers all devices).

## Risks and open questions

- USB bus contention with several uncompressed/high-rate webcams is the main hardware risk; the load readout and honest dropped-frame manifest are release gates, and MJPEG/format guidance belongs in Help.
- Continuity Camera and iPhone desk-view produce a second "camera" that is really a crop of the first; treat it as an ordinary angle unless testing shows it needs special handling.
- Cap the supported angle count by measurement, not by optimism: ship 4 if the soak passes, fewer if it does not, and say so in the UI.
