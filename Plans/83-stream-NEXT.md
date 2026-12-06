# Stream

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) as UX-246–249, 290, 291. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

**Stream** is the third subtab of the [Record](82-record.md) tab. It puts the live composition on a **virtual display**: a screen that exists only inside the Mac, at a size you choose. In Zoom, Teams, Slack, Google Meet or any other app, you share that screen, and the audience sees exactly the frame you designed.

## Decision

On 4 December 2026 the owner chose the virtual display as the route for live output, in preference to a virtual camera. The reasons:

- **A fixed, chosen size.** The audience gets 1920 × 1080, or whatever is set, whatever the presenter's real screen is. No odd laptop resolutions, notches, menu bars or stray windows.
- **Apps treat a shared screen as the main content.** It is shown large and recorded as the presentation. A camera feed is a small tile, cropped to the app's shape.
- **It carries sound.** Every app researched has a share-sound option. A camera carries none.
- **Nothing to install or sign.** A virtual camera needs a system extension, a paid developer account, Developer ID signing and notarisation. A virtual display, as other tools build it, needs none of those.
- **It avoids the weakest app.** Whether Teams desktop on Mac lists virtual cameras is disputed. Sharing a screen is not.

The cost is one dependency on a system interface Apple does not document. The owner accepted that. The plan keeps two fallbacks that need no such interface, and records the virtual-camera research in case it is wanted later.

## Experience

### The subtab

```
 Capture   Composite   Stream ●
┌─────────────┬──────────────────────────────────────┬──────────────┐
│ Sources     │                                      │ Display      │
│  ◉ Camera ✓ │        Programme: exactly what       │  1920 × 1080 │
│  ▭ Screen ✓ │        is on the virtual display     │  30 fps      │
│  ▤ Slides ▶ │                                      │ Sound        │
│  ▨ Backgr.  │                                      │ Connect to…  │
├─────────────┴──────────────────────────────────────┤ ☐ Record too │
│ [1 Presenter] [2 +thumb] [4 Screen] [6 Camera] …   │              │
│ Focus: Screen ▸ Slides     ▶ Content 1  ▶ Content 2│  ● On Air    │
└────────────────────────────────────────────────────┴──────────────┘
```

Sources, layout and title cards are the project's, shared with Capture and Composite.

### Going on air

1. Set up sources and a layout in Capture or Composite.
2. In Stream, choose the display size and press **On Air**. A display named "Lutty Stream" appears to macOS with the composition filling it.
3. In the meeting app, share the screen called Lutty Stream. **Connect to…** gives the steps for each app.
4. Switch layout, change focus, and start content videos with the buttons or the same keys Capture uses for cues.
5. Tick **Record too** to save the raw streams and the cue log at the same time, so the session can be re-edited in Composite afterwards.
6. Press **Off Air**. The display is removed.

### Display size

| Preset | Size | Use |
|---|---|---|
| Full HD (default) | 1920 × 1080 | Most calls and recordings |
| HD | 1280 × 720 | Slow connections, older Macs |
| QHD | 2560 × 1440 | Detailed screen content |
| 4K | 3840 × 2160 | Local recording of the call; few apps send this much |
| Vertical | 1080 × 1920 | Portrait viewers |
| Square | 1080 × 1080 | |
| Custom | Any even width and height | |

- **One display pixel is one picture pixel.** The display is created without Retina doubling, so the audience gets the stated size exactly.
- **Frame rate** is 30 by default, with 60 as an option.
- **The size belongs to the project.** It is the same canvas Composite exports, so the live picture and the edited export match.
- **Layouts adapt.** Slots are fractions of the canvas, with per-shape variants where needed (plan 80).
- **Changing size while on air** removes and re-creates the display, which interrupts the share for a moment. Stream warns before doing it.
- **Safe-area guide.** An optional overlay in the programme view marks a margin, because meeting apps can draw their own controls or thumbnails over shared content.

### What is on the display

Only the composition. Lutty's output window covers the whole virtual display and sits above everything else there, so a menu bar, the Dock, or another app's window that ends up on that display is never seen by the audience.

The pointer can wander onto a display it cannot see. Lutty places the virtual display at a corner of the arrangement where it is hard to reach, and by default moves the pointer back if it enters. The pointer is not drawn in the composition unless it is part of the recorded screen source.

### Fallbacks

If the virtual display cannot be created on the running macOS, Stream says so and offers, in order:

1. **Full screen on a real display**, when a second monitor is connected. Dependable, and needs nothing special. The size is then that monitor's.
2. **Output window.** A clean window at the chosen size that the meeting app shares as a window. Whether each app still captures it when covered or on another Space must be tested.

### Sound

- Lutty plays the composition's sound (content videos, music) through the normal output. Turn on the meeting app's share-sound option to send it.
- Your voice reaches the call through the meeting app's own microphone setting, as usual. Lutty does not play the microphone through the speakers.

### Connect to…

A menu with Zoom, Teams, Slack, Google Meet and "Other". Each gives the few steps for sharing Lutty Stream, including the settings that matter:

| App | Steps Stream will show | Source |
|---|---|---|
| Zoom | Share › Lutty Stream. Turn on **Optimize for video clip** when the layout has a moving face or video, and off for static slides. Tick share sound if content has audio. | Official |
| Teams | Share › Screen › Lutty Stream. Turn on **Include sound**; on Mac this needs the Teams audio driver. | Official |
| Google Meet | Present › Your entire screen › Lutty Stream. Tick **Also share system audio**. The browser needs screen recording permission in macOS. | Official |
| Slack huddles | Share screen › Lutty Stream. Click **Share system audio** if needed. | Official |
| All | If you are in the composition, turn your meeting camera off so you do not appear twice. | — |

## Research

Gathered on 4 December 2026. Sources are listed at the end.

### Virtual displays

- DeskPad and BetterDisplay both create a display with no physical screen, and macOS treats it as another monitor. DeskPad describes itself as "a virtual monitor for screen sharing"; BetterDisplay's guide says to select the virtual screen in the recording app. *Vendor documentation.*
- Several open-source projects say these tools use `CGVirtualDisplay`, a private CoreGraphics interface, and that Apple could change it in any release. One calls it stable for years. *Third-party project notes.* Neither DeskPad's nor BetterDisplay's own pages name the interface.
- One project notes that on macOS 26 a virtual display's mode cannot be changed after creation; it runs the first mode in its list. *Third-party project note.* Hence re-creating the display to change size.
- BetterDisplay notes that macOS can suppress notifications while a display is mirrored or shared, and that its virtual screens are not copy-protected connections, so protected video may refuse to play on one. *Vendor documentation.*
- **Not confirmed by any source:** whether creating a display needs an entitlement or a particular signature, and whether Zoom, Teams, Meet and Slack list one on current macOS. The spike settles both.

### Sharing a screen in each app

| App | Share options | Sound | Notes |
|---|---|---|---|
| Zoom | Screen, window | Available when sharing | "Optimize for video clip" is described for full-screen video. Zoom recommends 1080p or below and at least 1.5 Mbps, and says to turn it off for static content. |
| Teams | Screen, window (window stated explicitly only for the web) | "Include sound"; Mac needs the Teams audio driver | |
| Google Meet | Tab, window, entire screen | Tab by default; window and screen via "Also share system audio" | Browser needs screen recording permission on recent macOS. |
| Slack huddles | Screen, window or application | Optional "Share system audio" on desktop | Up to two people can share at once. |

All from the vendors' own help pages. **No vendor publishes a frame rate for shared content.** A figure of 30 frames per second for Zoom's video option appears only in third-party blogs. This is the main thing to measure.

### Virtual camera (deferred)

Kept for reference; not scheduled.

- macOS supports only Camera Extensions since 14.1. They appear in all camera apps, including Apple's. *Apple.* OBS 30 and later says its extension works in "all Mac applications". *OBS.*
- A camera extension is a system extension. It needs the app in `/Applications`, a one-time user approval, a restricted entitlement authorised by provisioning profiles for the app and the extension, and notarisation. *Apple session and Apple engineers on the forums.* Lutty's ad hoc signing cannot do this.
- Zoom, Slack, Meet in Chrome, Edge and Safari, FaceTime and Discord are reported to list such cameras after the app is fully quit and reopened or the tab reloaded. *Vendor blogs; Apple for its own apps.*
- Teams desktop on Mac is disputed: a vendor guide says it works, while user reports from 2024 and 2025 say OBS's camera was missing in the Teams app though present in Zoom and in Teams in Chrome. Microsoft has said nothing official.
- The app feeds the extension through a sink stream using the Core Media I/O C API. *Apple engineers on the forums.*

If a camera is wanted later, the live compositor built here is what would feed it; only the last step is new.

## Design

### The live compositor

The Capture preview becomes a full-size, real-time compositor: live camera and screen frames, playing content videos, the layout code from [Composite](80-composite-NEXT.md), at the project's size and frame rate. It produces one frame at a time and hands it to whichever outputs are active: the programme view, the output window on the virtual or real display, and nothing else. Recording still saves raw streams and cues, not the composite.

### The virtual display

- **One file owns it.** `VirtualDisplay.swift` creates and removes the display behind `StreamDisplayProvider` (`StreamFormat.swift`). Everything else asks for a display or fallback route without touching runtime CoreGraphics internals.
- **Pure-Swift runtime lookup.** Uses `NSClassFromString` / Objective-C runtime IMPs (`Unmanaged<AnyObject>` retained ownership) strictly inside `VirtualDisplay.swift` and `StreamVirtualDisplayProbe` — zero private framework links and zero `CVirtualDisplay` C target or `Package.swift` changes. Each size/rate pair uses a deterministic `serialNum` so macOS 26 WindowServer never restores a stale cached mode across re-creation. If runtime lookup or bounds confirmation fails, Stream falls back cleanly without crashing.
- **Created only while on air**, at one fixed mode, non-Retina (`hiDPI = 0`), with the chosen size and rate.
- **Excluded from Capture.** The virtual display never appears in the list of screens to record, which also prevents a feedback loop.
- **Lutty does not capture it.** Lutty draws the picture itself, so it needs no screen recording permission for Stream. That permission is only needed in Capture, for recording a real screen as a source.

Because it relies on an undocumented interface, Lutty could not go on the Mac App Store with this feature. It is distributed outside the store today.

### Timing

The compositor runs from the display's refresh. Late source frames repeat the previous frame; the output never stalls waiting for a source.

## Implementation

### New files

- `Sources/LuttyApp/Record/LiveCompositor.swift` — full-size real-time composition and delivery to outputs.
- `Sources/LuttyApp/Record/StreamPanel.swift`, `StreamWorkspace.swift` — the subtab, programme view, switching controls and On Air state.
- `Sources/LuttyApp/Record/OutputWindow.swift` — the borderless window that fills a display, and the windowed fallback.
- `Sources/LuttyApp/Record/VirtualDisplay.swift` — pure-Swift ObjC runtime `CGVirtualDisplay` creation, per-mode serials, corner placement, teardown, and multi-monitor `StreamPointerGuard`.
- `Sources/LuttyCore/Record/StreamFormat.swift` — size presets, custom even validation, Connect to… guides, `StreamDisplayPlacement`, `StreamOutputRouter`, `StreamVirtualDisplayExclusion`, `StreamVirtualDisplayProbe`, and `StreamFrameDeliveryHub`.
- `Sources/LuttyCLI/StreamCommands.swift` — `stream sizes`, `stream status`, and `stream help APP`.

### Existing files changed

| File | Change |
|---|---|
| `Sources/LuttyApp/Record/RecordWorkspace.swift`, `RecordStage.swift`, `RecordPanel.swift`, `CompositeWorkspace.swift` | The Stream subtab, shared canvas size/rate sync, red On Air dot on the subtab bar, `Record too` instant start/stop & `onVideoFrame` taps, cue routing. |
| `Sources/LuttyCore/Record/RecordScreenCaptureAdapter.swift` | Exclude Lutty's virtual display from Capture display & app lists and filter resolution. |
| `Sources/LuttyCore/Record/RecordMonitorPolicy.swift`, `RecordCameraPreview.swift`, `RecordScreenPreview.swift` | Keep live camera/screen feeds running across app switches while On Air (including `.review` after stopping a take) and forward zero-copy frames up to 4K/60fps. |
| `Sources/LuttyApp/ExportAppDelegate.swift` | Going off air synchronously and cleanly on quit so the virtual display is always removed. |
| `Sources/LuttyCLI/Contract.swift`, `LuttyCLI.swift`, `UIActions.swift`, `Workspace.swift` | The `stream` CLI commands and `ui action stream.*` controls + Command Palette jump. |

## CLI contract

```sh
lutty-cli stream sizes
lutty-cli stream status
lutty-cli stream help APP
```

`stream sizes` lists the presets. `stream status` reports whether a virtual display can be created on this Mac, whether one exists, and its size. `stream help` prints the steps for one app from the same data the app shows. Going on air is an app action, reachable through `ui action`.

## Verification

- **Unit tests.** Size presets and custom-size validation; Connect to… steps as data; with a fake display provider, the fallback order when creation fails; the compositor delivers each frame once to each active output.
- **Display check script.** `Scripts/stream_check.py` goes on air through `ui action`, lists the displays macOS reports, and prints the virtual display's size, scale and rate. A measurement, not a test.
- **Compatibility matrix, by hand.** For Zoom, Teams desktop, Teams in Chrome, Slack, and Meet in Chrome and Safari:
  - does Lutty Stream appear in the share picker;
  - size and frame rate received, measured on a second machine;
  - is small text in a screen layout readable;
  - motion with the app's video option on and off;
  - does shared sound carry Lutty's audio;
  - what the app overlays on the shared picture;
  - behaviour when the size is changed on air.

  Results go into this plan as a table with app and macOS versions and dates, and are repeated on each major macOS release.
- **App.** Build the `LuttyApp` target and capture `ui screenshot --page record --section stream`.

## Stages

0. **Spike (passed on `mjb.mini`, macOS 26 / CLT 27.2, ad-hoc build):** Confirmed pure-Swift `NSClassFromString("CGVirtualDisplay")` works without entitlements or a C target, with balanced `Unmanaged` retain counts and per-mode `serialNum` creating `1920×1080 @ 30 Hz` (`scale = 1.0`) and disappearing cleanly on release (`Scripts/stream_check.py --probe-virtual-display`).
1. **Stream (implemented & verified headlessly):** The live compositor (`LiveCompositor.swift`), subtab & Programme UI (`StreamPanel.swift`/`StreamStage`, `StreamWorkspace.swift`), pure-Swift virtual display (`VirtualDisplay.swift`) with real-display and output-window fallbacks (`OutputWindow.swift`), Connect to… guides, CLI (`stream sizes|status|help`), and `StreamTests` / `stream_cli` tests.
2. **Live switching and Record too (implemented & verified headlessly):** Layout (`1`–`9`), focus (`Tab`), Content audio/video playback, `⌃⌥` cues, and simultaneous raw capture (`Record too` with instant start, `.starting` teardown, `.review` live video continuity, and `onVideoFrame` taps).
3. **Matrix and polish (safe-area guide landed; manual matrix checks open in `OPEN_ISSUES.md`):** Preview-only 5%/10% safe-area guide overlay is implemented; live Zoom, Teams, Google Meet, and Slack huddles compatibility measurements and macOS display arrangement checks remain open for interactive testing on a desktop GUI session.

Not scheduled: a virtual camera, and a virtual microphone for the mixed sound.

Size: **L**. With the spike passed, stage 1 is **M**.

## Dependencies

- **[82 · Record](82-record.md)** for the tab, capture, the shared project and cue keys.
- **[80 · Composite](80-composite-NEXT.md)** for layouts and the compositing code.

## Risks and open questions

- **The interface is undocumented.** Apple could change or remove it. It is isolated, checked at run time, and backed by two fallbacks. Each macOS beta should be checked early.
- **Frame rate of shared screens.** Meeting apps favour sharpness over motion for shared content unless told otherwise. A layout with a moving face may look choppy without the app's video option. The matrix measures it and Connect to… must name the option.
- **The pointer and stray windows.** The cover window hides anything on the display; the pointer guard is a convenience and should be switchable, since some users arrange displays deliberately.
- **Display arrangement side effects.** Adding a display can make macOS move windows or change the main display for some users. The spike should note what happens when the display appears and disappears.
- **Appearing twice.** If the composition includes the camera and the meeting camera is also on, the presenter is shown twice. Connect to… says to turn the meeting camera off.
- **Load.** Capturing, compositing at full size, the meeting app's own encoding and optional recording together are heavy. Measure on an older Apple silicon Mac; HD is the lighter preset.
- **Protected video.** Content that requires a copy-protected display may refuse to play on a virtual one. This affects only protected sources.

## Sources

- DeskPad: https://github.com/Stengo/DeskPad
- BetterDisplay guide: https://betterdisplay.pro/guide/faq/virtual-streaming/ and https://betterdisplay.pro/guide/faq/recording/
- Open-source notes on the virtual display interface: https://github.com/pacifistazero/vdisplay and https://github.com/andrewtheguy/vdisplay
- Zoom, "Optimizing a shared video in full screen": https://support.zoom.com/hc/en/article?id=zm_kb&sysparm_article=KB0068426
- Microsoft, sharing sound in Teams: https://support.microsoft.com/en-us/office/share-sound-from-your-computer-in-microsoft-teams-meetings-or-live-events-dddede9f-e3d0-4330-873a-fa061a0d8e3b
- Google Meet, presenting: https://support.google.com/meet/answer/9308856
- Slack, huddles: https://slack.com/help/articles/4402059015315-Use-huddles-in-Slack
- Apple, "Create camera extensions with Core Media IO" (WWDC 2022): https://developer.apple.com/videos/play/wwdc2022/10022/
- Apple Support, cameras after macOS Sonoma 14.1: https://support.apple.com/en-us/108387
- Apple Developer Forums, sending frames to a camera extension: https://developer.apple.com/forums/thread/706184
- Apple Developer Forums, signing and the install entitlement: https://developer.apple.com/forums/thread/736838
- OBS, virtual camera troubleshooting: https://obsproject.com/kb/virtual-camera-troubleshooting
- Microsoft Q&A, virtual camera on Mac Teams (2025): https://learn.microsoft.com/en-us/answers/questions/5599941/how-do-i-get-my-virtual-camera-to-work-on-mac-team
- Microsoft Q&A, Teams Mac app and virtual cameras (2024): https://learn.microsoft.com/en-us/answers/questions/4443414/when-will-you-fix-the-macos-teams-app-to-use-virtu
- CamLoop guides (vendor): https://camloop.app/blog/teams-virtual-camera-mac and https://camloop.app/blog/google-meet-virtual-camera-mac
