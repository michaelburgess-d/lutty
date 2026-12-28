# Lutty Snap: the iPhone app (plan only)

Sony transfer is [v2.5.0 scenario 25.8](../roadmaps/v2.5.0.md#share-while-away-from-the-mac). Verify it on the actual phone and camera.

**Wider scope (owner, 25 December 2026):** the app also styles, trims and shares photos and clips taken on the iPhone itself, and that part comes first. It needs no camera connection, so the gate below holds up only the Sony part. The rest of this plan still describes the Sony part. See [S1 to S3](../scenarios/README.md).

## Goal

Out with a camera and an iPhone, no laptop: press the shutter, pick up the phone, and share a photo with your look on it in a few taps. Nothing to plug in, and the phone never leaves its own network.

## Route

The iPhone's Personal Hotspot is on. The camera joins it as it would join any Wi-Fi, and sends each JPEG to the phone as it is taken. The app is the receiver.

Ruled out by the owner: joining the camera's own Wi-Fi. Tried and rejected: Sony's Creators' App.

| Fact | State |
|---|---|
| The camera joins the owner's hotspot and stays usable by USB | Seen |
| Camera to a Mac on that hotspot: about 2 seconds after the shutter, 5.9 MB in 0.5 seconds | Measured |
| The camera keeps photos while the receiver is away and sends them when it returns. Four arrived within 4 seconds | Measured |
| Lutty can write the camera's server entry by USB, so nobody types an address or password | Built and tested on the camera |
| The camera can reach the iPhone itself, rather than another device on the hotspot | **Not tested. This decides the app** |
| iPhones usually have the address `172.20.10.1` on their own hotspot | Commonly reported. If it holds, the camera needs setting up only once |

## What the app does

1. Open it, or press the Action button. It starts receiving and shows the newest photo as it lands.
2. Swipe through your looks. The last one used is already on.
3. Tap **Share**: WhatsApp, Instagram, Messages, AirDrop or Save to Photos, from the system's own share sheet.

Five-star photos come first when the camera sends a rating. The camera sends a photo right after it is taken, so stars given later do not arrive. The newest photo is therefore the normal case.

## Limits to design around

- iOS stops an app soon after it leaves the screen. Photos wait in the camera and arrive when the app is opened again. Do not promise delivery to a locked phone.
- The hotspot can sleep when no device uses it. How the camera recovers from that is not tested.
- FTP has no encryption. The hotspot's own password protects the transfer.

## Building it

- Its own folder and Xcode project, outside `Scripts/dev build`, so the Mac release tools do not change.
- Reuse `LuttyCamera/Receiver`. It uses Network.framework, but `LocalAddress` reads the Mac's network settings and needs an iPhone version.
- Looks are baked to a `.cube` by the Mac and drawn with Core Image. The full grading engine is not needed on the phone.
- A free Apple account can install the app for 7 days at a time. The paid account (US$99 a year) removes that limit. The hotspot route does not need the special Wi-Fi permission that the rejected route did.

## Order of work

1. **Gate:** a page of throwaway code on the iPhone that accepts one connection. Point the camera's server entry at the phone and take a photo. If it does not arrive, stop and rethink.
2. Receive in the foreground, show the photo, share it. No looks.
3. Looks, sent from the Mac.
4. Action button, Save to Photos, and a second server entry so that the camera can switch between Mac and phone.
