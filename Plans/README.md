# Lutty Active Plans

Active upcoming and deferred feature plans. Completed and superseded plans are kept locally in `Plans/archive/` (gitignored).

See [`Docs/CHANGELOG.md`](../Docs/CHANGELOG.md) for shipped features and [`Docs/OPEN_ISSUES.md`](../Docs/OPEN_ISSUES.md) for open verification items.

## In development

- [125 · Performance overhaul](125-performance-overhaul-NEXT.md) — measured speed-ups across the app and CLI, on `experiment/perf-overhaul`.
- [Find Frames](frame-finder/implementation.md) — search subtitles, timecodes and Moments, review nearby frames and extract stills from the CLI or viewer.
- [UX overhaul](ux-overhaul/PLAN.md) — criteria, audits and staged fixes on `experiment/ux-overhaul`.

- [Sony A7C II](sony-a7c2/README.md) — shoot, pick, grade and share from a connected camera, and receive its photos over a hotspot. Next: [checks with the camera](sony-a7c2/camera-checks.md) and the [iPhone app plan](sony-a7c2/iphone-app.md).

## Upcoming (`-NEXT`)

| Plan | Summary | Size |
|---|---|---|
| [20 · Captions and Transcript Editing](20-captions-and-transcript-editing-NEXT.md) | On-device speech transcription, styled captions, and transcript-driven video cuts (foundation for Plans 121 and 124). | L |
| [72 · Unify Comic Split-Screen](72-unify-comic-split-screen-NEXT.md) | 3-panel comic / split-screen reel layout inside Unify. | M |
| [94 · macOS Platform APIs](94-macos-platform-apis-NEXT.md) | Remaining macOS system integrations and signing-gated platform capabilities. | M |
| [99 · Robustness, Performance & Code Quality Pass](99-robustness-performance-and-code-quality-pass-NEXT.md) | Final closing sweep across reliability, performance, and code quality. | L |
| [119 · Live Legibility and Show Keys](119-live-legibility-and-show-keys-NEXT.md) | Profile-driven screen-share legibility overlays (cursor amplification, click ripples, spotlight, follow-cursor zoom, shortcut-only Show Keys). | L |
| [121 · Long-Form to Clip Sequence](121-lesson-to-clips-NEXT.md) | Split long talks/lessons into numbered clip sequences with auto title cards and per-clip export sets. | M |
| [122 · True Multicam](122-true-multicam-NEXT.md) | Record 2–4 synced ISO webcams on one clock with live Stream switching and Composite angle re-cuts. | L |
| [123 · Edit Snapshots and Virtual Copies](123-edit-snapshots-and-virtual-copies-NEXT.md) | Named pinned History snapshots and lightweight virtual copies in Media without duplicating files. | S–M |
| [124 · Live Transcription and Live Captions](124-live-transcription-and-live-captions-NEXT.md) | On-device live caption bar in Stream, searchable presenter transcript, and time-stamped live sidecar. | M–L |
| [140 · Volume for Each Shot](140-volume-for-each-shot-NEXT.md) | A volume in dB for each shot, dragged on the timeline waveform, with matching preview and export, CLI and Automation. Accepted; to be built after the UX overhaul's release. | L |

## Deferred (`-LATER` / `-DEFERRED`)

| Plan | Summary | Size |
|---|---|---|
| [12 · Face Privacy](12-face-privacy-LATER.md) | Blur faces or tracked manual regions before sharing. | M |
| [21 · Music Ducking and Stem Separation](21-music-ducking-and-stem-separation-LATER.md) | Reduce music under speech or audition separated audio stems. | L |
| [32 · Transitions](32-transitions-LATER.md) | Extended transition styles and custom curve follow-ons beyond Plan 110 cut transitions. | L |
| [43 · Whiteboard Pacing](43-whiteboard-pacing-LATER.md) | Speed up static drawing/whiteboard pauses automatically. | M |
| [52 · Still Image Upscaling](52-image-upscaling-LATER.md) | Upscale cropped stills at delivery size with VideoToolbox / Lanczos comparison. | M |
| [60 · Scopes](60-scopes-LATER.md) | Waveform, parade, and vectorscope monitoring dock with optional pop-out. | M |
| [61 · Keyframes](61-keyframes-LATER.md) | Extended general-purpose keyframe lane authoring beyond Plan 111 ClipMotion/FX keyframes. | L |
| [92 · Personal Auto](92-personal-auto-LATER.md) | Additional per-camera Auto learning follow-ons. | S–M |
| [97 · UI Polish Pass](97-ui-polish-pass-LATER.md) | Full-app visual polish sweep via `Scripts/ui-capture/lutty_ui.py tour`. | M |
| [120 · Browser Source and Chrome Tab Capture](120-browser-source-and-tab-capture-DEFERRED.md) | First-class browser tab capture source (`WKWebView` vs Chrome extension route TBD). | M–L |
