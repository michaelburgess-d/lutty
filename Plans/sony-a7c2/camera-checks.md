# Checks with the camera

**Done on 22 December 2026**, on the merged code, by USB and without anyone at the camera: part 1 except the photos from the camera's own button, and the rows of part 4 marked Done. Hardware findings are summarised in [README.md](README.md) (full logs archived in git history).

Everything that still needs the real camera, to do once this work is on `main`. Allow about an hour, plus ten minutes of waiting. The parts are independent, so any one can be done alone. Record new hardware facts in [README.md](README.md) and remove what passed from `Docs/OPEN_ISSUES.md`.

Before starting:

- A charged battery, a card with a few GB free and the USB cable.
- `LUTTY_NATIVE_DEBUG=1 Scripts/dev build --config debug --product lutty-cli`, and the app.
- Nothing here deletes from the card. The checks add test photos and clips.

## 1. By cable, scripted (10 minutes)

```sh
Scripts/camera_check.py usb
```

The script says when to touch the camera. It checks detection, live view, photos from the Mac, photos from the camera's button, a log clip, a finished picture, a look sent and removed, and sending switched on and off. Last, it compares every setting with the start.

- Look at the two live frames it names. Both must be wide movie frames.
- Note the slowest copy. One RAW once took 29 seconds on a busy Mac. Run it again with a release build on a quiet Mac if any copy takes over 5 seconds.

## 2. As a disk, scripted (5 minutes)

```sh
Scripts/camera_check.py card
```

`camera detect` must find exactly one camera. macOS also lists the card as a second, nameless one, which Lutty must hide.

Then set the camera to **USB Streaming** and to **MTP** and run `lutty-cli camera detect` in each. It must name the mode and say what to change.

## 3. Over the hotspot, scripted (20 minutes)

```sh
Scripts/camera_check.py hotspot
```

**This is the most important one.** Lutty's own receiver has never had a photo from the real camera.

- macOS may ask whether to accept incoming connections. Allow it. If nothing arrives and nothing was asked, look in System Settings › Network › Firewall › Options.
- The script covers three photos, four taken while Lutty was not receiving, ten quiet minutes with the phone locked, and one photo cut off half way.
- Afterwards, set the camera to HEIF, take one photo and see that it arrives. Lutty checks that each file is complete, and has never seen a real HEIF. If the camera sends the same photo again and again, that check is wrong.
- Then take a clip with a Shot Mark and one without while receiving. Only the first should arrive.

## 4. In the app, by hand (15 minutes)

| Do | Expect |
|---|---|
| Start Lutty from Finder for the first time with the camera connected | macOS asks about files on a removable volume. Wait 15 seconds first: Lutty says that macOS is keeping the camera back. Choose Allow, and the camera appears |
| The same without a camera, on a Mac or account that was never asked | macOS asks nothing |
| Done. Start Lutty with the camera connected in Remote Shoot | The camera screen opens by itself |
| Connect the camera while Lutty is open with a project | A notice with a button. The project stays |
| Press **Camera** on the start page | It finds the camera |
| Pick a five-star photo, choose a look, press Return, paste into WhatsApp | The finished picture |
| Shoot: click in the picture, take a photo, record a clip, change the look | Focus moves there. The photo appears with the look. The clip is saved |
| Done, without a crop. Go back to the start page, open Camera, pick a photo and press ⌘O. Repeat with a Composite project open | A new project opens with the photo, its look and its crop |
| Done. Leave the camera screen, and quit Lutty from it | The camera's settings are back |
| Change ISO in Lutty, pull the cable, connect again, then leave | The ISO from before Lutty is back |
| Pull the cable while a clip is copied, then connect it again | A clear message, no broken file, and the copy works again |
| Mass Storage: eject the card in Finder while Lutty lists it | A clear message, no hang |
| Change ISO in Lutty, let the Mac sleep for a minute, wake it, then leave | It connects again by itself, and the old ISO is back |
| Switch the camera off while Lutty is open, then quit Lutty | It asks at most once, and quits |
| Open Shoot with no card, then put one in and take a photo | The photo appears |
| Open a `.HIF` in Lutty, also one shot in HLG | The colours match the camera |
| First time in Mass Storage | macOS may ask for access to removable disks. Refuse once and see that Lutty explains it |
| Set up receiving, unplug, press **Start Receiving**, take photos | They appear newest first and take looks like any other |
| The same photo by USB, from the card and over Wi-Fi | It shows once, and "new" agrees everywhere. Repeat with the Mac in another time zone |
| A protected photo | It can be filtered and copied |

## 5. Clips to film (10 minutes)

Hand-held, 10 to 15 seconds each, XAVC S, SteadyShot Standard unless noted. Then stabilise each in Lutty, with Smooth at 100%.

| Clip | What it settles |
|---|---|
| 24 to 35 mm, walking, everything beyond 10 m | How good motion-data stabilisation is without close objects |
| The same walk with Active SteadyShot | Whether Lutty must account for the camera's own crop |
| 24 to 35 mm at 1/500 s: quick pans, then roll the camera | Whether a correction for every row is worth building |
| 70 mm or longer, standing still, subject beyond 20 m | Whether the scale is right for long lenses |
| Camera held upright, 5 seconds each way round | Rotated clips, after the shared rotation fix |
| Two or three Shot Marks at noted times, one in the first 2 seconds | They appear in Moments at those times |
| S&Q, and one with a manual lens without contacts | Lutty falls back to picture analysis and says why |

## 6. Before the iPhone app

One question decides it: can the camera send to the iPhone itself? See the first step in [`iphone-app.md`](iphone-app.md).

## 7. Recovery and picture evidence

- For [Plan 99](../99-robustness-performance-and-code-quality-pass-NEXT.md), record the initial camera settings. Interrupt a transfer by cable loss, sleep and quit on separate takes. Compare card contents with complete local files after reconnect. Check for a missing or duplicate import and a partial file marked complete. Never overwrite a setting changed by the photographer while disconnected. Test a different attached camera before accepting a restoration.
- For [Plan 145](../145-stabilisation-NEXT.md), retain the unmodified clips from part 5 with focal length, orientation, SteadyShot mode and observed subject distance. Compare the same ranges with stabilisation off, picture-only and gyro-assisted. Note any reversed motion or distortion at frame edges.
- For [Plan 148](../148-raw-development-NEXT.md), collect paired RAW and JPEG, brackets and moving and static bursts under recorded conditions. Keep real HLG HEIF colour checks distinct from transfer-completeness checks. Record what was actually captured and what remains unavailable.

## 8. NEXT · Computational photography

1. Start on the card with lossless compressed L RAW, manual exposure, fixed ISO 100, aperture, focus and white balance. Shoot a window scene with Continuous Bracket, three frames at 2 EV intervals. Confirm shutter times differ by about 4× per step and ISO stays fixed. Repeat with an eight-frame equal-exposure burst. Compare tripod and handheld results in [Plan 148](../148-raw-development-NEXT.md).
2. Repeat tethered. Record advertised drive choices, readback, shutter events, file counts, order and timing. Check RAW+JPEG pairing, long exposures, card busy, failed focus, early release, cancellation and unplugging mid-burst. Confirm no stuck shutter, lost original or incomplete set reported as complete. Check settings against part 7.
3. Try Night and Automatic on a walking subject, a still interior and bright daylight. Record why the sequence changed and compare with Single. For Best moment, measure live-view gaps before, during and after capture. Check that a preview never replaces an ARW and that a missing interval is disclosed.
