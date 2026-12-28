# 190 · Lutty Snap for iPhone photos and clips

**v2.5.0. Written, not yet on a phone.** Style, trim and share what the iPhone just took, without a Mac. This is the first part of Lutty Snap (owner, 25 December 2026) and serves [S1, S2 and S3](scenarios/README.md). Photos sent by the Sony come later and have [their own plan](sony-a7c2/iphone-app.md).

For [v2.5](roadmaps/v2.5.0.md#share-while-away-from-the-mac), check spatial observation capture separately from quick sharing. [Scan mode](roadmaps/v2.5.0-spatial-scenes.md) belongs to v2.5.

## What the owner does

**A photo:** press the Action button. The newest photo is already on screen with the last look on it. Tap **Share**, tap the person, tap **Send**.

**A clip:** the same, with a handle at each end of the clip to drag before Share.

That is no more taps than sharing the original from the Camera app: thumbnail, Share, person, Send. The gain is the look, the trim and the clean file.

| | Target |
|---|---|
| Action button to the newest photo, styled | ≤ 1 s |
| Changing the look | Follows the finger |
| Share tapped to share sheet, photo | ≤ 1 s |
| The same, 15 seconds of 4K HDR | ≤ 5 s |
| Whole job, photo | ≤ 10 s, and no more than 2 taps beyond sharing the original |
| Whole job, clip | ≤ 20 s of work |

All are proposals, to be measured on the owner's phone.

## One screen

- **The picture** fills the screen. Swipe across it to change the look. Hold to see the original.
- **Recent** is a strip of the last 30 or so photos and clips, newest first. Screenshots and Snap's own results are left out. **All Photos** opens the system picker for anything older.
- **Look**: its name and strength. Auto is one switch. Look, strength and Auto stay as they were last time, separately for photos and clips.
- **Shape**: Original, 4:5 or 9:16. A crop is placed around faces and people, and can be dragged. It goes back to Original for the next item.
- **Trim**, on clips only: a handle at each end, and the picture shows the frame under the finger. Sound on or off.
- **Share** is the one main button. **Save to Photos** is beside it, and adds a copy.

No projects, tabs, albums or accounts. Undo covers every change to the item on screen.

**Leave out:** a camera, joining clips, text, masks, retouching, separate controls for light and colour, and posting by itself. The Mac does the careful work.

## Design

### Use Lutty's own renderer

The earlier plan was to bake looks into `.cube` files on the Mac. That doesn't work for this part:

- `LookBake` only makes tables for S-Log3. iPhone photos are finished pictures, and need another kind.
- A table can't hold Auto, grain, glow or a vignette, so the phone and the Mac would differ.

`QuickDelivery` already does most of the photo job: it opens a photo, applies a grade, crops around faces, and writes a 1600 px JPEG with only a short list of safe tags. So **build `LuttyCore` for iOS and call it**.

**It builds.** On 25 December 2026 `LuttyCore` and the four modules below it compiled against iOS rules with small changes to 14 files: eight missing `import CoreAudio` lines, two home folder calls, and `#if os(macOS)` around FFmpeg, Spotlight and the folder watcher. This used Mac Catalyst, which runs on the Mac, so it doesn't prove that a phone draws the same picture. `Scripts/snap/phone.py` settles that once a phone is connected: the phone draws every look, Auto, crop and trim itself, and the results are compared with the Mac's.

**Speed is the open risk.** On a busy Mac on 25 December, a 37-megapixel photo took about 1 s to make and 15 seconds of 4K HDR took 20 s, against 5 s wanted. So Snap starts making the file 0.7 s after the last change, and Share uses it. A look's first use took up to 4 s, and the looks strip gets that over with when an item opens.

**If it won't build in reasonable time,** move the still renderer, looks, Auto and crop into a smaller module that both apps use. Don't write a second renderer.

### Getting the picture

- **Full access to Photos is needed.** With limited access, iOS shows an app only the items the owner chose, so the newest one would be missing. Snap explains this once, before iOS asks. If the owner refuses, All Photos still works.
- Ask for the **current** version, so Portrait blur and edits made in Photos are kept.
- A Live Photo shares its key still by default. For [v2.5.0 scenario 25.7](roadmaps/v2.5.0.md#share-while-away-from-the-mac), offer playback and choosing a different key frame without changing the original or adding a step to quick sharing.
- Something that is only in iCloud shows its small version at once, and downloads with progress. The strip never downloads by itself.
- Snap never changes or deletes an original. iOS would also ask for permission each time, which would spoil the send.

### Sending

- Photos go out as sRGB JPEG, with the sizes and quality of the Mac's WhatsApp and Instagram targets.
- Clips go out as SDR H.264 MP4 from the `whatsapp` preset: 1280 px, aiming for 16 MB. That limit is unproven. Check it by sending real clips before keeping it, because WhatsApp has added HD sending since.
- HDR is converted by the renderer. The result must not look dull or blown out beside the original.
- No location, serial number or owner name is in the file, for photos and clips.
- Snap makes no network connections of its own.
- The system share sheet does the sending. Snap learns whether sharing finished, never who it went to.

### Looks from the Mac

Lutty's built-in looks come with the app. The owner's own arrive as one file by AirDrop: **Send Looks to iPhone** in Lutty, or `lutty-cli`, in the existing portable recipe format. Anything the phone can't draw, such as a mask, is named when the file opens. Sending again replaces the set.

### Finding it again

Snap remembers the last 200 items shared, with their look, shape and trim, in **Sent**. Opening one restores it all from the original in Photos. This is how a WhatsApp photo becomes an Instagram post on Tuesday, and it needs no Mac.

## Stages

Each stage ends with something the owner can use or decide on.

**0. Prove it.** Throwaway code, two questions:
1. Does `LuttyCore` build for iOS and draw one look on one iPhone photo as the Mac does? The main risk is its Core Image kernels, which are written as text. Apple deprecated that in iOS 12, and whether iOS still runs all of them needs a real phone. Run all of about 72 of them on the phone, because one look can pass while others fail. If any fail, bring forward the compiled kernels already approved in `DECISIONS.md` section 4.
2. How long does a 15-second 4K HDR clip take on the phone, and how hot does it get?

**1. Snap and send.** Newest photo, looks, Auto, strength, Share, Save to Photos. Opening from the Action button, using an App Shortcut. Record what was shared from here on, so that items from the trial can be found again when **Sent** arrives in stage 3.

**2. Trim and send.** Clips, trim handles, sound switch.

**The owner then uses it for two weeks.** Continue only if they reach for it instead of the Photos share button.

**3. The Instagram version.** Shapes, dragging the crop, Sent, looks from the Mac.

**4. Onto the Mac.** An item shared from the phone opens in Lutty with its look and trim. Likely route: Snap writes a small file to iCloud Drive that names the original, and Lutty fetches it from Photos. This needs the paid account, and Lutty has no way to read Photos by itself today. Plan 191 covers bringing iPhone photos into Lutty on the Mac, so build on it.

The Sony part starts after the two-week trial, if it goes well. It adds one more source to the same screen. If the camera can't send to the phone, the fallback is sending from the Mac.

**Only if use shows the need:** opening Snap from the share menu in Photos. Developers report that iOS stops such extensions at about 120 MB of memory, which is tight for a 48-megapixel photo.

## What it needs from the owner

| Need | When | Recommendation |
|---|---|---|
| **Xcode** | Stage 0 | Done on 25 December: 27.3 on this Mac, without simulators |
| **The phone, plugged into that Mac** | Stage 0 | A few minutes, with Developer Mode switched on |
| **Paid Apple account,** US$99 a year | Before the two weeks of real use | Not before. A free account is enough for stages 0 to 2, but the app stops working after 7 days and has to be installed again |
| **Ten photos and five clips** of the usual kind | Stage 0 | Include Portrait, Live, night, and 4K HDR. They stay out of the repository |

## Building it

- `iPhone/LuttySnap/`, with its own Xcode project that uses the Lutty package by path. `Scripts/dev build` and the Mac release tools stay as they are. Leave `xcode-select` on Command Line Tools and set `DEVELOPER_DIR` for iPhone builds only.
- iOS 26 or later. There is one user, with one new phone.
- `Package.swift` needs an iOS platform and a library product for `LuttyCore`. Mac-only code goes behind `#if os(macOS)`. Four streams share that file, so agree the edit with the coordinator first, and check that the Mac output is unchanged.
- Agents build and check it with `Scripts/snap` ([how](../iPhone/LuttySnap/README.md)). No simulator is installed, to save disk space. Speed, colour, the Action button and WhatsApp need the real phone.
- Colours, type and names come from the [design guide](../Docs/DESIGN-GUIDE.md), laid out for one thumb.

## Checks

- **Same picture:** the same file and look, rendered on the Mac and the phone, differ by no more than 2 levels of 255 at any sampled point, or the cause is written down. Compare HDR photos and HDR clips too.
- **Private:** search a shared photo and a shared clip for coordinates, serial numbers and the owner's name.
- **Awkward input:** Portrait, Live, 48 megapixels, a sideways clip, slow motion, Dolby Vision, an item only in iCloud with no signal, a photo the phone is still processing, and full storage.
- **Interrupted:** a call, a locked phone or another app during an export. Coming back finds the same item and choices.
- **Everyone:** VoiceOver, large text, and every swipe has a button.
- **Bounded tests only** for crop, trim times, private tags and the Sent list. Tests have a time limit, not a number limit.

## Done when

- In 20 real shares, at least 19 work first time and meet the targets above.
- The owner uses it instead of the Photos share button.
- A photo sent on Saturday becomes an Instagram post on Tuesday in 6 steps or fewer, with no choice made again. The cover and caption are added on the Mac or in Instagram, not in Snap.
- A short guide inside Snap covers the photo, the clip, setting the Action button and what to do if Photos access was refused. Lutty's **Snap & Send** tutorial links to it.

## Sources

Read on 25 December 2026: Apple on [free and paid accounts](https://developer.apple.com/support/compare-memberships/), [limited Photos access](https://developer.apple.com/documentation/photokit/delivering-an-enhanced-privacy-experience-in-your-photos-app), [asking before changing Photos](https://developer.apple.com/documentation/photokit/requesting-changes-to-the-photo-library), [kernels written as text](https://developer.apple.com/documentation/coreimage/cicolorkernel/init(source:)) and [how an App Intent opens an app](https://developer.apple.com/documentation/appintents/intentmodes); developer reports of the [120 MB limit](https://developer.apple.com/forums/thread/115259); WhatsApp on [HD photos and videos](https://faq.whatsapp.com/759301289012856/). Earlier Sony notes are in [sony-a7c2/README.md](sony-a7c2/README.md) and [iphone-app.md](sony-a7c2/iphone-app.md).
