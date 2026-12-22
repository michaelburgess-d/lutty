# Snap and share: shutter to WhatsApp, Instagram or iPhone Photos

> **Superseded in part (2026-12-22).** The owner ruled out joining the camera's own Wi-Fi, on the phone or the Mac. Read every recommendation below that relies on it as rejected. The route to prove is the camera joining home Wi-Fi or the iPhone's Personal Hotspot. Sony documents both: Creators' App works through a shared access point while the phone keeps its internet, and Transfer & Tagging supports this body over Personal Hotspot.
> **Tried by the owner the same day.** The camera joined the iPhone's hotspot, and USB remote control kept working meanwhile. Creators' App then failed as a route: it connected by Bluetooth, was very slow, and switched the camera's Wi-Fi connection off. Do not build on it or recommend it. Camera FTP over the hotspot, without that app, is still untested.

Sony A7C II (ILCE-7CM2, firmware 2.01) to iPhone 18 Pro Max. Desk research, 22 December 2026. Nothing here was tried on the owner's camera, phone, accounts or network.

The main case is **away from home with only the camera and phone in hand**. A laptop is usually nearby, but in a bag, lid closed and asleep. A home Mac is optional.

**How claims are marked**

- **Confirmed** has a link, and the source page was read.
- **Measured elsewhere** is a figure someone else logged on a real 7CM2 with firmware 2.01, in the [shutter-bridge][sb] project. It has not been repeated on this camera.
- **Second-hand** comes from a search summary or a user report that could not be read in full.
- **Inferred** is reasoning from the above.
- **Unknown** needs a test. All of them are collected in [section 10](#10-what-to-try-on-the-real-phone-and-camera).

## 1. The answer

1. **Today, with nothing built:** use Sony's Creators' App, set up properly, plus one iPhone Shortcut on the Action button that shares the newest camera photo. About 8 actions and 30 to 45 seconds (Inferred).
2. **Build:** a small native iPhone app, working name **Lutty Snap**. Press the Action button. The app wakes the camera's Wi-Fi over Bluetooth, joins it, fetches the newest JPEG, applies the owner's Lutty look and opens the share sheet. About 3 to 4 actions and 18 to 25 seconds from cold, or a few seconds while still connected (Inferred from measured parts).
3. **Build its camera code first inside `LuttyCamera` on the Mac.** That needs no Xcode and no paid account. It also gives the laptop-open route as a by-product.
4. **Pay for the Apple developer account when the iPhone app starts, not before.** It is worth it. Joining the camera's Wi-Fi from an app needs a permission that free accounts do not get.
5. **Do not build the home relay.** It has the most parts, it fails when the iPhone hotspot sleeps, and it is no faster than the phone app.

Two facts decide most of this:

- **Creators' App has no automatic background transfer on this body.** The app compatibility table lists one for some cameras, but not for the 7CM2 ([archived Sony table][compat], Confirmed). A hands-on test also found no automatic upload ([DPReview][dpr], Confirmed).
- **The slow part is joining Wi-Fi, not copying.** Sony's app takes about 16 seconds for each connection ([DPReview][dpr], Confirmed). The camera answered shutter-bridge's app 15.3 to 18.8 seconds after Start ([backlog, section 8][sbb], Measured elsewhere). A 2.5 MB JPEG then takes well under a second at 10 MB/s or more.

So no route found gives "press the shutter and it is on the phone" to a pocketed iPhone away from home without a server. The realistic goal is **one press on the phone, then choose the person, then Send**.

## 2. Comparison

Actions are button presses and taps after the shutter, including choosing the person and pressing Send. Seconds run from the moment the owner starts sharing to the picture sitting in WhatsApp ready to send. They are Inferred unless stated. Setup for each route happens once.

| Rank | Route | Actions | Seconds | Reliability | Setup | Works away from home | What must be built |
|---|---|---|---|---|---|---|---|
| **Phone only** | | | | | | | |
| 1 | **Lutty Snap iPhone app** | 3 to 4 | 18 to 25 cold, 2 to 5 while connected | Medium-high. The join works on this body, but relies on undocumented Sony commands | Pair once, allow 4 permissions | Yes | iPhone app and shared camera core |
| 2 | **Creators' App, plus a Shortcut** | About 8 | 30 to 45 cold | Medium. Official, but owners report first-try failures and drops when switching apps | 20 minutes | Yes | Nothing |
| 3 | Alpha Lume ($3.99) | About 7 | 25 to 40 | Unknown on this body. Its maker lists the 7CM2 but has not verified it | 5 minutes | Yes | Nothing |
| 4 | Sony Transfer & Tagging, camera FTP to the phone | About 6 | 5 to 15 while the app is open | Poor for occasional shots. The app must stay in front, and the hotspot must stay awake | 30 minutes | Yes | Nothing |
| 5 | USB-C cable to iPhone, Photos import | About 9 | 15 to 25 | High | Carry a cable | Yes | Nothing |
| **Laptop open** | | | | | | | |
| 1 | **USB cable to Lutty, then WhatsApp for Mac** | 3 to 5 | 3 to 8 once plugged in | High | Carry a cable | Yes, once the laptop is out | "Share latest" panel in Lutty |
| 2 | Camera FTP to Lutty over the phone's hotspot | 3 to 4 | 5 to 15 once connected | Medium. Depends on the hotspot passing traffic between two devices | 20 to 30 minutes | Yes, once the laptop is out | FTP receiver |
| 3 | Laptop wakes and joins the camera's Wi-Fi | 4 to 5 | 20 to 30 | Medium. The laptop loses its Wi-Fi internet while joined | Pair once | Yes, once the laptop is out | Mac Wi-Fi join |
| 4 | Laptop result to iPhone by iCloud Photos | 5 to 7 | 3 seconds to hours | Poor as a fast route, good as a backup | Low | Yes | Little. Lutty already saves to Photos |
| **Home relay** | | | | | | | |
| 1 | Camera FTP over the hotspot to a server, Lutty at home, notification, share | 3 to 4 | 6 to 15 when connected, otherwise minutes or not at all | Low. Hotspot sleep, phone network and home connection all have to work | Half a day, plus upkeep | Yes | FTPS server, relay, web app, notifications |
| 2 | Creators' Cloud automatic upload | 6 or more | Minutes | Low for this job. It runs only when the camera is switched on near a known network | 30 minutes | Partly | Nothing |

## 3. What the camera and Sony's apps can do

### Creators' App

| Question | Answer |
|---|---|
| Send one picture from the camera? | Yes. Playback, Send to Smartphone button, **This Image**. Then open Creators' App and tap **OK** ([Sony][select], Confirmed) |
| Keep shooting while it sends? | Yes. Shooting and menus still work ([Sony][select], Confirmed) |
| Camera in a bag, switched off? | Yes, with **Cnct. while Power OFF** on. It drains the battery slowly. Switching the camera on ends that connection ([Sony][off], Confirmed) |
| Import only new pictures? | Yes, with **differential import**, but only after you tap Import ([Sony][import], Confirmed) |
| Default size sent from the camera? | **2M**, not the original ([Sony][select], Confirmed) |
| Where do pictures land? | In Photos, in a "Creators' App" or "CA_IMAGES" album ([Sony][import], Confirmed) |
| Can it stay connected? | Yes. A setting keeps the link after closing the app, and pictures then arrive almost at once ([DPReview][dpr], Confirmed). How long iOS holds that link is Unknown |
| Same Wi-Fi network as the phone? | Supported. The phone keeps its internet ([Sony][ap], Confirmed). Whether the iPhone's own hotspot counts as that network is Unknown |

What owners say:

- The app has 3.9 out of 5 from 2.7K ratings in the US store. Complaints include "Switching between apps, even momentarily, drops the WiFi connection" and "camera never connects on the first attempt" ([App Store][castore], Confirmed as reports).
- One 7CM2 owner reports 8 months without a transfer problem, at 3 to 5 small pictures a second ([forum][dprforum], Second-hand).

### Creators' Cloud

It is not a quick-share route. Automatic upload runs when the camera is turned off and on near a known access point, starts about a minute after power-on, and sends **every** picture on the card the first time ([Sony][cloud], Confirmed).

### Camera FTP

The camera is an FTP client. It can send every still as it is shot, or only protected ones. **Protect Only** needs firmware 2.00 or later. Unsent pictures wait in a queue and go when the connection returns. A custom key can send the displayed picture ([Sony FTP guide][ftp], Confirmed).

Sony's **Transfer & Tagging** app turns the iPhone into the FTP server and supports the 7CM2 over Personal Hotspot. Sony says to keep the app in the foreground on iOS. The hotspot can also drop after inactivity, and the documented cure is to toggle the hotspot and power-cycle the camera ([Sony][tt], [FAQ][ttfaq], Confirmed). It suits an event with the phone in hand, not one photo for a friend.

### The Bluetooth and Wi-Fi route that apps can use

The camera advertises over Bluetooth whether on, asleep or off. A paired app writes one byte, the camera switches on its own Wi-Fi network, and standard picture-transfer commands work at `192.168.122.1`, port 15740. [`wireless-and-on-camera.md`](wireless-and-on-camera.md) has the recipe. Timings on a real 7CM2 with an iPhone ([backlog, section 8][sbb], Measured elsewhere):

| Step | Time |
|---|---|
| Camera Wi-Fi up after the Bluetooth write | 0.8 to 2.5 s |
| iPhone joined, including iOS's question | 7.4 to 10.6 s |
| Start to camera answering | 15.3 to 18.8 s |
| Start to first file, including listing the whole card | 25 to 43 s |
| Camera Wi-Fi stays on with nobody joined | 50 s |
| Copy speed | 5 to 18 MB/s |

Three useful details from the same source:

- **iOS asks to join only the first time, if the app keeps the saved network.** After the app removes it, iOS asks again.
- **The phone's internet stays on mobile data while joined.** So WhatsApp should send without disconnecting from the camera (Inferred).
- **Joining works only with the app in front.** Copying can continue in the background or with the phone locked, inside an iOS continued task.

The 7CM2 needs **PC Remote** off for this route ([Sony][import], Confirmed).

### Not recommended

Modified camera firmware can add features, but its own project warns of bricking ([a7c2-tools][tools], Confirmed). Do not use it for this.

## 4. The closed laptop

**A closed, sleeping MacBook in a bag is not part of any fast route.**

| It cannot | It can |
|---|---|
| Receive FTP from the camera | Catch up with iCloud Photos after it wakes |
| Hold a Bluetooth or Wi-Fi link to the camera | Copy the card later, with the full RAW files |
| Run Lutty, or send a notification to the phone | Show the shared photo's RAW next to the version that was sent, if Lutty records it |

On this Mac, `pmset -g custom` shows network wake off on battery, on when plugged in. Apple documents limited background activity during sleep, not running normal apps ([Apple][powernap], Confirmed). Keeping it awake with a tool while closed in a bag risks heat and a flat battery. Do not design for it.

The laptop-open routes below start only when the owner chooses to take the laptop out.

## 5. Getting a finished photo from a Mac to the iPhone

| Way | Verdict |
|---|---|
| **AirDrop from Lutty's Share button** | Best quick route when both are present. The code exists in `ShareButton.swift`. Whether the owner's own iPhone accepts without a tap is Unknown |
| **Universal Clipboard** | Good for one picture: Copy on the Mac, Paste in WhatsApp on the phone. Needs the same Apple Account, Bluetooth, Wi-Fi and Handoff, and works only for a short time ([Apple][clip], Confirmed). Lutty has no Copy Image action yet |
| **iCloud Photos** | Good archive, poor messenger. Reports range from seconds to hours (Second-hand). `PhotosWorkspace.swift` already saves to a named album |
| Shared album | Slower again, and Apple reduces the size. Not useful here (Inferred) |
| iMessage to yourself | Works through the share sheet, but needs a tap on the Mac. Do not script Messages |
| Shortcuts on the phone | Can start from the Action button. A new photo in the library is not a trigger found in this research, so it cannot replace a notification |
| Home-screen web app | Needs no paid account. Useful only if a server already holds the photo |

**The web app in detail.** Web notifications work once the site is on the Home Screen and the owner grants permission by tapping ([WebKit][webpush], Confirmed). Sharing a file from the page needs a tap, and browsers reject the call without one ([W3C][webshare], Confirmed). So the shortest path is: notification, open, Share, person, Send. It must be served over HTTPS. Tailscale can give a private machine a valid certificate, or publish it with [Funnel][funnel]. It cannot reach the camera over Bluetooth or join its Wi-Fi, so it does nothing for the phone-only case.

## 6. The home relay, and why it ranks last

The path is camera, iPhone hotspot, mobile internet, server, Lutty at home, notification, phone.

- **Speed.** With everything connected, a 2.5 MB JPEG takes perhaps 6 to 15 seconds in total (Inferred). A 15 MB full-size JPEG can take a minute on a hotspot ([Photomitra][photomitra], Confirmed as a guide's figure for the A7 IV).
- **Data.** About 400 small JPEGs per GB, or 70 full-size ones (same guide).
- **Hotspot sleep.** iOS disconnects other makers' devices after 90 seconds without traffic ([Apple][hotspot90], Confirmed). Reconnecting may mean opening the hotspot screen on the phone. This removes the main benefit.
- **The camera cannot run Tailscale or any VPN.** It needs a server it can reach on the public internet. Many home connections cannot offer that, so it usually means a small rented server.
- **FTP and firewalls.** The camera supports plain FTP and explicit FTPS, active and passive ([Sony][ftp], Confirmed). Passive mode needs a fixed range of extra open ports. Tailscale Funnel carries only TLS on ports 443, 8443 and 10000 ([Tailscale][funnel], Confirmed), so it cannot carry this.
- **Security.** Never use plain FTP on the internet. It would need FTPS with the certificate loaded on the camera, a long unique password, an upload-only folder, no listing or delete, and rate limits.

Keep it only as a later option for someone who shoots all day with the phone plugged in. An FTP receiver on the laptop or home Mac over a **local** network is still useful, and is covered in the wireless report.

## 7. The iPhone app, and whether to pay Apple

### What each account allows

| | No app, or free account | Paid account (US$99 a year) |
|---|---|---|
| Shortcuts and a home-screen web app | Yes | Yes |
| Put your own app on your phone | Yes, but it expires after **7 days**. Three apps per device ([Apple][members], Confirmed) | Yes, for about a year, or 90 days per build through TestFlight |
| **Join the camera's Wi-Fi from the app** | **No.** The Hotspot capability is not offered to free accounts ([Apple][caps], Confirmed) | Yes |
| Push notifications, iCloud, Time Sensitive alerts | No ([Apple][caps], Confirmed) | Yes |
| Bluetooth, background Bluetooth, local notifications, share sheet | Yes (Inferred from the same table) | Yes |

With a free account the owner would have to open Settings and pick the camera's network by hand each time, and reinstall the app every week. That is the annoyance this project is meant to remove.

**Verdict: worth paying for, when stage 3 below starts.** It is the only way to reach one press. If the owner decides never to pay, stop at Creators' App plus the Shortcut and the Mac routes. Do not ship a free-account version.

### What building it needs

- **Xcode 27.** This Mac has only Command Line Tools. Xcode 27.3 needs macOS 26.6 or later ([Apple][xcodereq], Confirmed). This Mac runs 26.6.2, with about 52 GB free. That should fit Xcode and one iOS platform, but with little to spare (Inferred).
- Keep `xcode-select` on Command Line Tools and set `DEVELOPER_DIR` only for the iPhone build, so Lutty's pinned Mac release tools do not change.
- **Or build in the cloud.** shutter-bridge builds on GitHub's macOS runners and sends to TestFlight ([its CI notes][sbci], Confirmed). This avoids installing Xcode, but each try is slower and it still needs the paid account.
- The app would be for the owner's own phone, through direct install or TestFlight. App Store release is a separate decision.

### iOS limits that shape the design

| Limit | Effect |
|---|---|
| The join call fails if the app is not in front ([Apple][hserr], Confirmed) | A pocketed phone cannot join and fetch by itself. The owner must press something |
| Bluetooth wakes give an app only about 10 seconds ([Apple][ble], Confirmed) | Enough for a "camera is nearby" note, not a transfer |
| A continued task must start from the owner's action while the app is in front (iOS 26, Second-hand) | Good for "keep connected for a while", but iOS may end it |
| Local Network permission is asked at first connection | Explain it during setup |
| An app closed by swiping up is not restarted for Bluetooth, except in some cases on iOS 26 with AccessorySetupKit ([TN3115][tn3115], Confirmed) | Tell the owner not to swipe it away |
| Wi-Fi Aware would allow better background links | This camera does not support it |

### How far to trust the undocumented Sony protocol

- **Bluetooth wake, join and copy:** proven on this exact model and firmware by another developer over many runs. It also failed sometimes. One join failed for no known reason and worked on the next try.
- **A commercial app does the same.** [Alpha Lume][lume] sells this approach. It was tested on an α7C and ZV-E10 II, not the 7CM2, and says iOS asks to join for each session.
- **Sony could break it in a firmware update.** Freeze the firmware the owner is happy with, and test an update before a trip.
- **Copy facts, not code.** shutter-bridge has no licence, and SonyCompanion's is unclear.

### USB-C to the iPhone

Apple's ImageCaptureCore also works on iPhone. shutter-bridge measured 25 to 39 MB/s, but listing a 391-file card took 65 seconds through Apple's own listing. It is a good fallback in the app later. It is not the main route, because the owner does not want to plug in.

## 8. The last step into each app

**Sending to another person is always the owner's own tap.** WhatsApp's terms forbid "auto-messaging" and unauthorised automated use ([WhatsApp terms][waterms], Confirmed). Unofficial WhatsApp clients, web-session libraries, scripted clicks and Accessibility control of WhatsApp or Instagram are **excluded**. They can cost the owner the account.

| App | On iPhone | On Mac |
|---|---|---|
| **WhatsApp** | Share sheet. Recent chats often appear in the top row, so it is one tap on the person and one on Send. This is the supported route | Paste or drag into the chat, then press Send. A WhatsApp item in the Mac share menu is Unknown |
| **Instagram Story** | `instagram-stories://share` with the picture on the pasteboard. Needs a free Facebook App ID ([Meta][igstory], Confirmed) | No official route. Send to the phone first |
| **Instagram feed** | Share sheet, or Apple's document hand-off with a JPEG ([Meta][igfeed], Confirmed) | instagram.com upload, by hand |
| **Photos** | Save with add-only permission | `PhotosWorkspace.swift`, then iCloud |
| Messages, Telegram, Signal, Mail | Share sheet | `ShareButton.swift` |

Do not use `instagram://library?LocalIdentifier=`. It is undocumented. WhatsApp's `wa.me` links carry text only, not pictures (Inferred).

**Picture quality**

- WhatsApp's standard setting re-encodes to about 1600 px on the long edge. Lutty's `whatsapp` preset is already 1600 px, sRGB JPEG, quality 0.82, so little more is lost (Second-hand and Inferred).
- For better quality, set WhatsApp to HD: Settings, Storage and data, Media upload quality. Then send at 4096 px. Reports on the exact HD size disagree.
- Sending as a **Document** keeps the original, but shows as a file.
- For Instagram, use the existing 1080 × 1350, 1080 × 1440 and 1080 × 1920 presets.

## 9. Which photo, and what to do to it

### Choosing

1. **Default: the newest picture.** No flag, no menu. That covers "I just took this".
2. **Several candidates:** the app shows the last 12 thumbnails, with the newest selected. Swipe or tap to change.
3. **Picked on the camera: five stars means "share this".** Assign **Add Rating** to a custom key. It then rates the last shot while still shooting ([Sony][rating], Confirmed). [`hardware-log.md`](hardware-log.md) shows the camera's newer card list returns rating and protect flags over USB.
4. **Best of burst:** group by time, then use Lutty's `CullGrouper` choice on the Mac. On the phone, start with the sharpest face. This is stage 4, not the first version.

Use stars rather than Protect. Protect also stops deletion in the camera, so it leaves clean-up work. Protect is right only for the FTP route, because that is the flag Sony's **Protect Only** setting understands.

Whether the phone's Wi-Fi route offers the newer list, and so the rating, is **Unknown**. If it does not, the app fetches the newest and lets the owner choose from thumbnails.

### Look

- **With nothing built:** the camera's own Creative Look is already in the JPEG. Custom Looks hold adjusted versions ([Sony][clook], Confirmed).
- **In the app:** export a Lutty look as a `.cube` file and apply it with Core Image. The README already plans look baking. A cube carries overall colour only. It does not carry grain, masks or local work.
- Bake a version made for **finished JPEGs**, not for RAW or S-Log3. Applying the wrong kind gives heavy contrast.
- Provide a strength slider and "None". Remember the last choice.

### Crop

| Destination | Crop | Size |
|---|---|---|
| WhatsApp, Messages | None | 1600 px, or 4096 px for HD |
| Instagram feed | 4:5 or 3:4, centred on the face or subject | 1080 px wide |
| Instagram Story | 9:16. Fit with a soft background if the crop would cut the subject | 1080 × 1920 |
| Photos | None | Full size |

Always show the crop before sharing.

### Privacy

- Location is in the picture only if Creators' App **Location Information Linkage** is on ([Sony][location], Confirmed). Leave it off, or strip it when sharing.
- Turn **Write Serial Number** off on the camera ([Sony][serial], Confirmed).
- The app should write a clean file: no GPS, serial numbers, owner name or maker notes. Keep the capture time and orientation.
- **Gap in Lutty today.** `StillExport.swift` drops maker notes and can strip GPS, but copies the rest of the Exif block when metadata is included. A small synthetic test showed body and lens serial tags sit in that block. Remove `BodySerialNumber`, `LensSerialNumber` and `CameraOwnerName` for share presets, or export those with no metadata.

## 10. What to try on the real phone and camera

Do the first five before writing any iPhone code. Tests 1 to 3 cost at most $3.99.

| # | Test | Decides |
|---|---|---|
| 1 | Set up section 11(a). Share 20 pictures over a day outdoors. Note seconds and any failure | Whether Sony's app is already good enough |
| 2 | Turn on the Creators' App setting that stays connected. Lock the phone, use WhatsApp, come back after 1, 5 and 15 minutes | How often the 16-second join is needed |
| 3 | Try Alpha Lume ($3.99) 20 times. Note the join question and failures | Whether the Bluetooth route works on this camera before paying $99 |
| 4 | Put the camera on the iPhone's hotspot and use Creators' App's access-point mode | Whether pictures can arrive with no network change |
| 5 | Put the camera and laptop on the hotspot and send FTP to the laptop | Whether iOS 27 passes traffic between two hotspot devices |
| 6 | Connect USB in Remote Shoot mode, unplug, then use the phone route | Whether the two endpoints work without a menu change |
| 7 | From the Mac, over the camera's Wi-Fi with PC Remote off, call `0x923B` with its documented parameters only | Whether rating and a fast "newest file" list work on the phone route |
| 8 | Shoot while a phone or Mac is connected by Wi-Fi | Whether the camera stays usable when connected |
| 9 | Leave the saved camera network in iOS and walk around | Whether iOS rejoins by itself, and whether it harms normal Wi-Fi use |
| 10 | Send a WhatsApp photo while the phone is on the camera's Wi-Fi | Whether mobile data really carries it |
| 11 | With **Cnct. while Power OFF** on, leave the camera overnight | Real battery cost |
| 12 | Look at one JPEG's Exif with Write Serial Number on, then off | What needs stripping |
| 13 | AirDrop from the Mac to the owner's own locked and unlocked iPhone | Whether a tap is needed |
| 14 | Drag, paste and share a picture into WhatsApp for Mac | Which button Lutty should show |
| 15 | Send the same photo at 1600 px and at 4096 px HD, then compare what arrives | Preset sizes |

## 11. Recommendations

### (a) Best setup today, with nothing built

**On the camera, once**

1. MENU → Shooting → Image Quality/Rec → **JPEG/HEIF Switch** → JPEG.
2. MENU → Shooting → Image Quality/Rec → **File Format** → RAW & JPEG.
3. MENU → Shooting → Image Quality/Rec → **JPEG Image Size** → S. This is 3504 × 2336, ample for WhatsApp and Instagram. The RAW keeps full resolution.
4. MENU → Exposure/Color → Color/Tone → **Creative Look** → pick the look you want on shared photos.
5. MENU → Shooting → File → **Write Serial Number** → Off.
6. MENU → Network → Cnct./PC Remote → **PC Remote Function** → PC Remote → Off.
7. MENU → Network → Cnct./PC Remote → **Smartphone Connection**. Follow the screens, and pair from inside Creators' App.
8. MENU → Network → Cnct./PC Remote → **Select on Cam & Send** → Size of Sending Image → **Original**, and RAW+J/H Send Target → **JPEG & HEIF**.
9. MENU → Network → Cnct./PC Remote → **Cnct. while Power OFF** → On, if you want to fetch pictures with the camera in the bag. Check the battery cost first.
10. Optional: in Custom Key/Dial Set., assign **Add Rating** with five stars to a spare button.

**On the iPhone, once**

1. Install Creators' App. In iOS Settings allow Bluetooth, Local Network, **All Photos** and Precise Location. Sony asks for the last two ([Sony][connect], Confirmed).
2. In Creators' App, choose to use the Wi-Fi connection from next time when it asks. Turn on the setting that keeps the camera connected after closing the app.
3. In Cameras → Others → **Differential import settings**, turn on differential import.
4. If you use a VPN and the connection fails, pause the VPN. Sony lists it as a cause ([Sony][connect], Confirmed).
5. In WhatsApp, set Media upload quality to HD if you want it.
6. In Shortcuts, make **Share camera photo**. Names may differ slightly in iOS 27:
   - Find Photos: Album is "Creators' App", or "CA_IMAGES", whichever exists. Sort by creation date, latest first. Limit 1.
   - Convert Image: JPEG, with Preserve Metadata off.
   - Share.
7. Settings → **Action Button** → Shortcut → Share camera photo.

**Each time**

1. On the camera: Playback, Send to Smartphone button, **This Image**.
2. On the phone: open Creators' App and tap **OK**. Wait for the picture.
3. Hold the Action button. Tap the person, then **Send**.

If the first try fails, close and reopen Creators' App once, then switch the camera off and on. With the camera in the bag, open Cameras → **Import** on the phone instead.

**With the laptop open today:** connect the USB cable, choose Image Transfer, copy the photo, export it with Lutty's WhatsApp preset, and drag it into WhatsApp for Mac.

### (b) The best thing to build now

**One flow, two endpoints:** the same "newest photo, my look, share" step on the phone and on the laptop.

```text
                 LuttyCamera (shared Swift, no UI)
        PTP commands | card list | Bluetooth wake | fake camera
              /                                   \
   iPhone: Lutty Snap                      Mac: Lutty
   Bluetooth wake + join Wi-Fi             USB cable first, FTP later
   look, crop, clean file                  existing export presets
   iOS share sheet                         Copy, Share, Save to Photos
```

**Components**

| Part | Where | Notes |
|---|---|---|
| Camera commands and card list | `Sources/LuttyCamera` | Pure Swift with a transport protocol. One transport for ImageCaptureCore (USB), one for TCP port 15740 |
| Bluetooth wake | `Sources/LuttyCamera` | CoreBluetooth on both systems. Follow the notification order in the wireless report |
| Wi-Fi join | iPhone app only | `NEHotspotConfiguration`, with `joinOnce = false` so it can reconnect without asking |
| Share recipe | A small shared type | Look file, strength, crop, size, quality, metadata rule. Written as JSON so the CLI can use it |
| Share renderer | Shared if it compiles for iOS, otherwise app-local | Core Image: orientation, look, crop, resize, sRGB JPEG, no metadata |
| Share latest on the Mac | `MenuBarCompanion.swift`, `ShareButton.swift`, `ExportHandoffStrip.swift` | Buttons: **Copy photo**, **Share**, **Save to Photos**. Copy photo is new |
| CLI | `CameraCommands.swift` | For example `camera share-latest --preset whatsapp OUT`. It writes a file and never sends |
| iPhone app | New top-level folder with its own Xcode project | Keep it out of the `Scripts/dev build` path |

`LuttyCore` has no AppKit imports, but it has never been compiled for iOS. Do not make the first version depend on it. Use the baked cube.

**What the owner sees on the phone**

1. Hold the Action button, or tap a Lock Screen control. The app opens and starts connecting at once.
2. The newest photo appears with the look applied. The last 12 sit beneath it.
3. Tap **Share**. Pick the person. Tap **Send**.

A setting can open the share sheet as soon as the photo arrives, which saves a tap. Save every shared photo to Photos by default, so a failure in WhatsApp loses nothing.

**States**

| State | Shown | Next |
|---|---|---|
| Not paired | Pairing steps | Finding camera |
| Finding camera | "Looking for your camera" | Waking Wi-Fi. After 6 s, "Is Bluetooth on?" |
| Waking Wi-Fi | "Waking the camera" | Joining |
| Joining | "Joining the camera's Wi-Fi" | Opening. Retry once on failure |
| Opening | "Connecting" | Fetching |
| Fetching | Thumbnail, then the photo | Ready |
| Ready | Photo, look, crop, Share | Connected, idle |
| Connected, idle | "Connected" and a countdown | Leave after 3 minutes, or when the app closes with no transfer |

**Fetching the newest file.** Open the session, get the list of file handles, and ask for details from the highest handle backwards until a JPEG appears. Do not list the whole card. That is why the first file took shutter-bridge up to 43 seconds. Try the newer `0x923B` list only after test 7 passes. Never send guessed parameters, because one froze another Sony body. If only a RAW exists, use its embedded preview.

**When things fail**

| Failure | What the app does |
|---|---|
| Camera not found | Checks Bluetooth, then says to turn the camera on once |
| Wi-Fi comes up, but the join fails | Reads the camera's Wi-Fi state, wakes it again if needed, joins once more. After two failures it shows the network name and a Settings button |
| `apply` returns, but there is no connection | Waits for `192.168.122.1`, not just the call's result. iOS can report success wrongly |
| Owner declines the join question | Stops and explains. No repeat prompts |
| App put in the background while joining | Holds, and continues on return |
| Connection lost while copying | Keeps the part file, reconnects, resumes |
| PC Remote is on | Names the exact camera menu to change |
| Creators' App is holding the camera | Asks the owner to close it |
| Newest photo already shared | Shows it with a "Shared" mark. No second save |
| No WhatsApp in the sheet | Photo is already in Photos |

**Test plan**

| Can be proven on the Mac now | Needs the iPhone |
|---|---|
| Packets, card list, resume and errors, against a fake camera | The join question, and how often it returns |
| Newest JPEG over USB, and its time | Real join time on this phone |
| Bluetooth wake from the Mac, with the camera's Wi-Fi seen to appear | Action button to first picture |
| The same commands over the camera's Wi-Fi, after joining by hand | Lock, background and app switching |
| Look, crop, size and no private metadata, using 64 × 36 test pictures | WhatsApp, Instagram and Photos in the share sheet |
| Copy, share and save buttons on the Mac | Mobile data while joined |

Run the camera checks as a script that prints times, not as unit tests. Use USB first. Wi-Fi tests on the Mac drop its network, so run them at a planned time.

**Target for accepting the phone app:** 20 shares outdoors, at least 19 successful without touching Settings or the camera, with a middle time under 25 seconds from the Action button to the share sheet. If it does not beat Creators' App clearly, stop.

### Build order

| Stage | What | Needs from the owner | Stop if |
|---|---|---|---|
| **0** | Section 11(a), then tests 1 to 5 | Half an hour of setup and one outing | Creators' App already feels fine |
| **1** | Camera core on the Mac over USB. **Share latest**, Copy photo, private metadata removal. This is laptop-open, route 1 | A USB cable in the bag | |
| **2** | Bluetooth wake and Wi-Fi fetch from the Mac command line. Look baking for JPEGs | Camera for one session | The wake or fetch is unreliable on this camera |
| **3** | **Lutty Snap**, first version: newest photo, one look, share, save | US$99 a year, and Xcode or cloud builds | The target above is missed |
| **4** | Stay-connected sessions, star picks, crops, Story hand-off | A free Facebook App ID, for Stories only | |
| **5** | FTP receiver in Lutty for laptop or home use on a local network | Camera FTP settings | Test 5 fails for the hotspot case |

The phone route ranks first for value. Stages 1 and 2 come before it because they build and prove the exact code the phone needs, without Xcode or money. They also deliver the laptop route on the way.

### (c) The most ambitious version

**A session, not a transfer.** The owner presses the Action button once when going out.

- The phone stays joined to the camera inside a continued task. Each new five-star shot is fetched, given the look and saved.
- A Live Activity shows the last picture. One tap opens the share sheet with the right crop.
- Bursts arrive as one best pick, with the others behind it.
- Looks made in Lutty on the Mac reach the phone through iCloud. The phone records which photo was shared, with which look and crop. When the card reaches Lutty, the RAW opens already matched to the shared version.
- When the laptop is open, it offers the same photo in the menu bar.
- A gentle "camera nearby, 14 new photos" note appears at home.

**What makes this uncertain:** iOS can end a continued task at any time, and did so in two of shutter-bridge's runs. The camera's battery cost with Wi-Fi held on is not measured. Shooting while joined is not tested on this camera. Treat it as a mode for an event, with the one-press route always there underneath.

## 12. What the owner has to decide

1. **Pay US$99 a year for the Apple developer account?** Recommended, but only at stage 3, after tests 1 to 3.
2. **Install Xcode on this Mac, or build in the cloud?** Recommended: install it on whichever Mac has the most free space. Local builds make phone testing much quicker.
3. **Is a second app in scope for Lutty?** Lutty is Mac only today. This belongs in `DECISIONS.md`.
4. **Shoot RAW & JPEG with small JPEGs?** This makes every route faster. The cost is a little card space, and in-camera JPEGs that are not full size.
5. **Five stars means "share this"?** Recommended over Protect.
6. **Save every shared photo to Photos automatically?** Recommended.

[sb]: https://github.com/UbiquitousBear/shutter-bridge
[sbb]: https://github.com/UbiquitousBear/shutter-bridge/blob/main/docs/iteration-3-4-backlog.md
[sbci]: https://github.com/UbiquitousBear/shutter-bridge/blob/main/docs/ci.md
[compat]: https://web.archive.org/web/20260207013215/https://www.sony.com/electronics/support/articles/CCCA03001
[dpr]: https://dpreview.com/articles/5685365997/sony-creators-app-tested-how-well-does-it-actually-work
[dprforum]: https://www.dpreview.com/forums/threads/sony-creators-app-tested-how-well-does-it-actually-work.4840905/
[castore]: https://apps.apple.com/us/app/creators-app/id1616622856
[select]: https://helpguide.sony.net/ilc/2360/v1/en/contents/201h_transfer_select_on_camera.html
[off]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0703_connect_while_power_off.html
[rating]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0506M_rating.html
[serial]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0601P_write_serial_number.html
[location]: https://helpguide.sony.net/ilc/2360/v1/en/contents/202h_smartphone_location_info.html
[clook]: https://helpguide.sony.net/ilc/2360/v1/en/contents/0411B_creative_look.html
[import]: https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_import_from_camera.html
[connect]: https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_connect_camera.html
[ap]: https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_ap_connect.html
[cloud]: https://helpguide.sony.net/di-app/ca/v1/en/contents/CA_direct_upload.html
[ftp]: https://helpguide.sony.net/di/ftp_2360/v1/en/index.html
[tt]: https://support.d-imaging.sony.co.jp/app/transfer/en/instruction/21_ftp.php
[ttfaq]: https://support.d-imaging.sony.co.jp/app/transfer/en/faqs/
[tools]: https://github.com/QAQLeonard/a7c2-tools
[lume]: https://alphalume.app/sony-alpha-photo-transfer-iphone/
[photomitra]: https://photomitra.com/guides/camera-ftp/sony-a7-iv
[powernap]: https://support.apple.com/en-gb/guide/mac-help/mchle41a6ccd/mac
[clip]: https://support.apple.com/en-us/102430
[webpush]: https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/
[webshare]: https://www.w3.org/TR/web-share/
[funnel]: https://tailscale.com/kb/1223/funnel
[hotspot90]: https://support.apple.com/en-gb/guide/platform-support/sup025284ac0/26/web/26
[members]: https://developer.apple.com/support/compare-memberships/
[caps]: https://developer.apple.com/help/account/reference/supported-capabilities-ios/
[xcodereq]: https://developer.apple.com/xcode/system-requirements/
[hserr]: https://developer.apple.com/documentation/networkextension/nehotspotconfigurationerror
[ble]: https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html
[tn3115]: https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules
[waterms]: https://www.whatsapp.com/legal/terms-of-service
[igstory]: https://developers.facebook.com/docs/instagram-platform/sharing-to-stories/
[igfeed]: https://developers.facebook.com/docs/instagram-platform/sharing-to-feed/
