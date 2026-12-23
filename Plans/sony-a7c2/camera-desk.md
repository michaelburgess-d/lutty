# Camera Desk: what Lutty does when the camera is connected

Requested by the owner on 2026-12-22: open in a dedicated mode when the camera is connected, a fast picker for mass storage, something suited to remote control, a way to detect the camera when the app is already open, and great results in few clicks.

## The target

**Plug in, press Return, paste into WhatsApp.** Two key presses from cable to a graded photo in a chat.

## Rules

1. **React, never hijack.** Lutty opens the desk by itself only when nothing is being edited: at launch, or on the Project Hub. With a project open it shows one small notice.
2. **Say what was found in useful words:** "Sony A7C II · 14 new · 3 starred", not "PTP device connected".
3. **The first screen is already a good answer.** The right photo is selected, the last look is on it, and the last destination is on the button.
4. **The card is read-only.** Nothing is ever deleted, rated or written on it.
5. **Sending to a person is the owner's own act.** Lutty copies, saves or opens the share menu. It never sends.
6. **Leaving is always one key** (Escape), and the camera's settings go back.

## How the camera can appear

| Camera's USB mode | How Lutty sees it | What opens |
|---|---|---|
| Remote Shoot (PC Remote) | ImageCaptureCore, accepts Sony commands | **Shoot**, with **Pick** one key away. This mode does both |
| Mass Storage, or the card in a reader | A mounted exFAT or FAT32 volume with Sony folders: `DCIM/###MSDCF`, `PRIVATE/M4ROOT` or `PRIVATE/SONY` | **Pick** |
| USB Streaming | An `AVCaptureDevice` made by Sony | A short panel: "Your camera is a webcam now", button **Open Record** with it selected |
| MTP | ImageCaptureCore, no Sony commands | A short panel that says which mode to choose, with the menu path |
| Nothing found | | The connect panel: what to check, and it carries on by itself once the camera appears |

Detection opens no session and sends no command, so it never disturbs the camera or another app that is using it. A session starts when the desk opens.

## When it reacts

| State of Lutty | On connect |
|---|---|
| Launched with the camera connected, normal launch | Opens the desk |
| On the Project Hub | Opens the desk |
| A project is open | Notice at the top: name, new and starred counts, **Open Camera**, close. It goes after 12 seconds. Never steals focus |
| Recording, streaming, exporting or in a full-screen preview | Nothing until that ends, then the notice |
| Launched by a capture, CLI, tutorial or `--project` route | Nothing |

Setting **When a camera connects**: Open Camera · Show a notice · Do nothing. The default is Open Camera, with the limits above. If the owner leaves the desk, the same connection does not open it again.

**While the app is open,** a Camera button is always available: on the Project Hub, in Go ▸ Camera, in the command palette, and with a shortcut. It opens the desk, which looks for the camera at once. That is the "detect" button. The rail shows a camera icon only while one is connected.

## Pick

```text
┌───────────────────────────────────────────────────────────┐
│ Pick | Shoot      A7C II · 58%        New 14  ★5 3  All    │
│                                                           │
│                 large preview, look applied               │
│                                                           │
│ ▢ ▢ ▣ ▢ ▢ ▢ ▢ ▢   filmstrip, newest first, by session     │
│ As shot  Last look  Favourites …   tiles of this photo    │
│ [x] Auto     Crop: None 4:5 9:16        [ Copy for WhatsApp ]▾ │
└───────────────────────────────────────────────────────────┘
```

- **What is shown first:** new five-star photos if there are any, else To Review, else All. The newest is selected. The filter chips show counts, and the choice is visible, never hidden.
- **"New"** means not yet delivered, imported or dismissed by Lutty. It is remembered on this Mac by name and capture time, so it survives a mode change.
- **Look tiles** show this photo. The last look used is already on. Choosing a tile applies to every picked photo.
- **Auto** is Lutty's existing automatic correction, measured per photo. It is on for RAW and log, off for camera JPEGs, and shows its state.
- **RAW+JPEG is one item.** Quick destinations use the JPEG, which arrives in under a second. **Open in Lutty** and **Import** take the RAW as well.
- **Clips** show a still, length and an S-Log3 badge. The look goes on the log correctly. Their destinations use the existing export presets.
- **Destinations,** and the last one used becomes the main button:

| Destination | Result |
|---|---|
| Copy for WhatsApp | Clean 1600 px JPEG on the clipboard, as an image and a file, ready for ⌘V |
| Copy for WhatsApp HD | The same at 4096 px |
| Instagram | 4:5 or 9:16, 1080 px wide, crop shown first |
| Share… | The macOS share menu, so AirDrop, Messages and Mail work |
| Save to Photos | Full size. iCloud Photos takes it to the iPhone |
| Import | Verified copy to the chosen folder |
| Open in Lutty | Import, then a project with the look and crop already set, everything undoable |

- **Clean files:** no location, serial numbers, owner name or maker notes. Capture time stays.
- **Several photos:** a pick is five stars. The solid button styles all of them in a project ([188](../188-pick-look-send-NEXT.md)). Shift extends a range for a quick copy, and the quiet button says "Copy 3 for WhatsApp".

Keys: ← → move · ⌥← ⌥→ inside a burst · P or 5 five stars · X reject · U or 0 clear · Space switch five stars · hold Z look closely · ⌘Z undo · ↑ ↓ look · A Auto · 1 2 3 piles (★5, To Review, All) · Return main button · ⌘C copy for WhatsApp · ⌘S import · ⌘O open in Lutty · Tab Pick/Shoot · Esc leave.

## Shoot

- **Live view fills the stage** with the camera's own look on it. Lutty does not add a log look on top, because the frames already carry the camera's monitoring look. A creative look chosen for photos is shown on live view as a preview, and the choice says so.
- **Click to focus.** Focus result, level and face boxes come from the frame.
- **One row of exposure controls:** mode, shutter, aperture, ISO, compensation, white balance. Values come from the camera's own list. Changes are put back on leaving, and the desk says so once.
- **Space or the shutter button takes the photo.** The graded proof appears in under a second and stays for two seconds, then live view returns. The proof joins the filmstrip and the full file replaces it when it lands.
- **The camera's own shutter button works the same way.** Hold the camera, watch the Mac.
- **Return delivers the latest shot** to the last destination, without leaving Shoot. That is shutter, Return, paste.
- **Video:** R records. An S-Log3 switch and **Send look to camera** sit together. Sending bakes the current look, says what cannot be carried, uses an empty slot and turns on monitoring.
- Battery, card space, heat and connection state are always visible, and a lost cable shows "Reconnecting…" without losing shots.

## Building it

| Part | Where | Owner |
|---|---|---|
| Watcher, card volumes, one roll for both sources, history of what is new | `LuttyCamera/Desk/` | Builder A |
| Clean quick delivery, look baking and share commands in the CLI | `LuttyCore/QuickDelivery.swift`, `LuttyCLI/CameraCommands.swift` | Builder A |
| Desk, notice, setting, menu, palette, shortcut | `LuttyApp/Camera/` | Builder B |

The shared interface is `Sources/LuttyCamera/Desk/CameraDeskInterface.swift` and the declarations in `Sources/LuttyCore/QuickDelivery.swift`.

## Opening Lutty from the cable alone

macOS can start an app when a camera connects: select the camera in Image Capture and use "Connecting this camera opens". Whether Lutty can be chosen there, and whether it works for this camera, is **not tested**. Try it before building a background helper.
