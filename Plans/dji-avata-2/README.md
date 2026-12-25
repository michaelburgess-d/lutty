# DJI Avata 2 and Goggles 3

Researched on 23 December 2026 from documentation and source code. The drone has since been [measured](hardware-log.md), and those results win over this page. **The goggles have not been tried.**

## Goal

Plug in the drone, pick a flight, and get a steady, well-graded clip in a few clicks. Later, show the pilot's view live in a recording.

## Plans

| Plan | What the owner gets | Waits for |
|---|---|---|
| [184 · Drone footage](../184-drone-footage-NEXT.md) | Lutty recognises the drone or its card, and a clip is a few steps from WhatsApp | Nothing. **Build this one** |
| [185 · D-Log M colour](../185-dlog-m-colour-NEXT.md) | Flat clips open with natural colour | Deferred. The owner's clips aren't flat |
| [186 · Flight stabilisation](../186-flight-stabilisation-NEXT.md) | Smooth footage from the drone's own motion data | Deferred. The owner's clips have no motion data |
| [187 · Goggles live view](../187-goggles-live-view-NEXT.md) | The pilot's view as a source in Record | Check 4 |

187 is independent of the others.

## Rules

- **Never control the aircraft.** Lutty sends nothing that could affect flight, and changes no camera setting.
- **The drone's storage is read-only,** as with the Sony.
- **The goggles stay the pilot's only display.** Lutty's picture is for an audience.
- **No rooting and no modified firmware.**
- **Clips can hold the flight path, home area and serial number.** Shared files leave them out unless the owner asks.

## What exists

| Route | Finding | Decision |
|---|---|---|
| DJI SDKs | DJI's [compatibility table](https://support.dji.com/help/content?customId=01700000763&documentType=&lang=en&paperDocType=ARTICLE&re=US&spaceId=17) says No for the Avata 2. [Mobile SDK 5.21](https://github.com/dji-sdk/Mobile-SDK-Android-V5/blob/dev-sdk-main/README_EN.md) is for Android and lists neither the drone nor the goggles | Not possible |
| Drone by USB, or its microSD card | The [manual](https://dl.djicdn.com/downloads/DJI_Avata_2/UM/20250108/DJI_Avata_2_User_Manual_v1.0_en.pdf) (page 61) says internal storage and the card can be read with the drone switched off | 184 |
| Data inside the clips | [ExifTool](https://exiftool.org/TagNames/DJI.html) lists position, altitude, ISO, shutter, white balance and drone attitude. [Gyroflow](https://docs.gyroflow.xyz/app/getting-started/supported-cameras/dji) reads camera orientation and a lens profile | 184 and 186 |
| Goggles 3 by USB | An independent [Mac viewer](https://github.com/knpuma/goggle-3-liveview) receives live H.264 video | 187 |
| Live stream from the DJI Fly phone app | [Custom RTMP address](https://terasor.com/articles/dji-fly-custom-rtmp-setup), at 1080p or 720p. Reported limits are 2 Mbps on iPhone and 5 Mbps on Android | Fallback for 187 |
| QuickTransfer (Bluetooth, then the drone's own Wi-Fi) | [Reverse-engineered](https://github.com/KonradIT/osmosis), but proven only on the Mavic 3. It takes the Mac off its network and disconnects the goggles | Skip. USB does the same job |
| Remote camera control | No supported route found from a Mac by USB, Wi-Fi or Bluetooth | Skip |
| Rooting the goggles | [G3AR](https://github.com/hambats/g3ar) draws into the pilot's view this way | Ruled out |

## Facts that shape the design

- **Video:** H.264 or H.265 MP4, up to 4K and 130 Mbps, in 16:9 or 4:3, without sound. Colour is Standard or D-Log M, and both are 10-bit in H.265. **Photos are JPEG only.**
- **Storage:** 46 GB internal, plus a microSD card formatted as exFAT.
- **Lens:** 155° field of view, 12 mm equivalent, f/2.8. This is too wide for a flat, whole-frame stabilising warp.
- **Motion data is recorded only with stabilisation off and the field of view set to Wide.** This has to be chosen before flying.
- **Goggles 3:** USB 2.0. They share live view with one device at a time.

## Sources to build on

| Source | Revision read | Licence | Use |
|---|---|---|---|
| [telemetry-parser](https://github.com/AdrianEddy/telemetry-parser) (`src/dji`) | `b39b32a` | MIT or Apache 2.0 | Layout and timing of the motion data |
| [Gyroflow](https://github.com/gyroflow/gyroflow) | Not read | GPL 3.0 | A reference result to compare with. Copy no code |
| [goggle-3-liveview](https://github.com/knpuma/goggle-3-liveview) (`Multi/`) | `52087a4` | MIT for `Multi/`. The current unified app is AGPL 3.0 | USB and video protocol. Read `Multi/` only |
| [dlogm-dctl](https://github.com/jens-krause/dlogm-dctl) | `5515531` | MIT | Method for measuring D-Log M, not its numbers |
