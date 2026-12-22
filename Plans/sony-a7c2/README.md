# Sony A7C II integration (experiment)

Branch `experiment/sony-a7c2`. Research is in [`research/`](research/). [`hardware-log.md`](research/hardware-log.md) records what the real camera did, and wins over every other report.

## Goal

Make the camera and Lutty behave like one tool: shoot through your own look, have pictures arrive already graded, and get a good photo to a friend in seconds.

## Principles

- **No Sony SDK.** Apple's ImageCaptureCore carries every command we need. Nothing to install or license.
- **Never surprise the photographer.** Every session records the settings it changes and puts them back. The card is read-only: no delete, format, firmware, reset or settings-restore command exists in the code.
- **Read back every write.** The camera answers OK to writes it ignores.
- **Every device sits behind a protocol with a fake**, so tests never need the camera.
- **Sending to another person is always the owner's tap.**

## Features

| # | Feature | What the owner gets | Needs |
|---|---|---|---|
| 1 | **Look round trip** | Send a Lutty look to a camera slot, monitor S-Log3 through it, and have the clip open in Lutty as S-Log3 with the same look | Look baking, LUT upload, log detection |
| 2 | **Shoot** | Live view on the Mac through the current look, click to focus, exposure controls, and a graded proof right after the shutter with the RAW following | PTP session, live view, capture queue |
| 3 | **Selects** | Browse the card in Remote Shooting mode, filter by star rating, protect or Shot Mark, and copy only those, verified | Contents list, verified copy |
| 4 | **Snap and Share** | Shutter to WhatsApp, Instagram or iPhone Photos in as few taps as possible, away from home | `research/snap-and-share.md` |
| 5 | **Wireless arrival** | Photos and proxies land in Lutty by Wi-Fi as they are shot | FTP receiver |
| 6 | **Camera knowledge** | Shot Marks become Moments, focus point informs Cull, gyro data drives stabilisation | `research/media-and-metadata.md` |
| 7 | **Bluetooth trigger** | Start and stop the camera with Lutty's own recording | CoreBluetooth |
| 8 | **Match exposure** | Nudge ISO, shutter and white balance until live view matches a reference frame | 2 |

## Modules

- `LuttyCamera` depends on `LuttyFoundation` only. It holds PTP, sessions, card access, the wireless receiver and Bluetooth, and knows nothing about grades.
- `LuttyCore/Sony` reads Sony files. `LuttyCore/LookBake.swift` turns a grade into a `.cube`.
- `LuttyApp/Camera` and `LuttyCLI/CameraCommands.swift` connect the two.

## Status

All research is done. The `LuttyCamera` module and shared hooks are in place. Nothing below is done until this table says so.

| Step | State |
|---|---|
| Module scaffold | In place |
| PTP session, live view, capture, selects, LUT upload, CLI | Built and tested on the camera. Every setting came back in a before and after comparison |
| Look baking, S-Log3 detection, embedded look, metadata | Built. A baked look was seen in the camera's live view and matched Lutty's own |
| Camera Desk: the Mac reacts to the camera, pick, look, send, shoot ([design](camera-desk.md)) | Being built |
| Photos to the Mac over the iPhone's hotspot | The route works on the camera with a test receiver. Lutty's own receiver is built and tested on this Mac only. Joining the camera's own Wi-Fi is ruled out |
| Shot Marks to Moments, focus-aware Cull, gyro stabilisation | Built. Stabilisation compared with the picture method on three clips. Shot Marks tested on made-up clips only |
| iPhone app (Lutty Snap): newest photo, look, share | [Plan only](iphone-app.md) |
| Bluetooth trigger, match exposure | Not started |

## Merging with `experiment/perf-overhaul`

Both branches change `PreviewMedia.swift` (`CameraLogTags`), `WorkspaceLoading.swift` (near `adoptTaggedLogInput`) and possibly `CullAnalyzer.swift`.

- Keep this branch's `tag(of:descriptions:)` and `record(_ tag:for:)`, and that branch's `reserve`, batch `seed`, concurrent `inspect` and larger cache.
- A cached tag is current only if the file revision, `SonyClipInfo.currentDetectorVersion` and any sidecar fingerprint all match. That branch's persisted cache must include the detector version in its revision string, or old "no log tag" results come back.
- After merging, run `CameraLogDefaultsTests`, `SonyFilesTests` and `MediaMetadataTests`.
