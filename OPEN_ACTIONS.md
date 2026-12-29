# Waiting on the owner

The owner deferred the four [Mac release](Plans/roadmaps/v2.3.0.md) checks until after publication on 27 December 2026. Agents keep working meanwhile. Add new requests here and don't ask again in chat.

## v2.3.0 Mac release

Record the build and outcome for each check. Keep personal media out of the repository.

- [ ] **WhatsApp** — Copy a photo and a clip in Lutty and paste them into WhatsApp. Check the picture and playback before sending. The size experiment below is separate.
- [ ] **iPhone** — Import a photo and a clip from the connected phone on the Mac Camera page. Open both and check playback. This needs no Lutty Snap installation.
- [ ] **Drone** — Import an Avata 2 clip from the drone or its card. Check the preview and playback.
- [ ] **Replace Voice** — Record a replacement with a real microphone. Listen across both joins in the preview and exported clip.

## v2.4.0 Sony follow-up

Deferred on 29 December 2026. These checks do not gate v2.4.0.

- [ ] Test the [physical α7C II](Plans/sony-a7c2/camera-checks.md) for one-press capture, focus, dial settings, disconnection, cancellation, restoration and verified transfers.
- [ ] Compare real brackets, moving people and night bursts against single RAW, Sony JPEG and phone results in the [field trial](Plans/roadmaps/v2.4.0.md#release-trial).

## For Lutty Snap on the iPhone · v2.5.0

| Do | Takes | Then | Meanwhile |
|---|---|---|---|
| **Plug the iPhone into this Mac**, unlock it, tap Trust, and switch on Settings › Privacy & Security › Developer Mode (it restarts) | 5 min | Snap goes on your phone, and the real speed, colour and heat can be measured | Built and checked on the Mac only |
| **Sign in to Xcode with your Apple account:** Xcode › Settings › Accounts. Free is enough | 2 min | Apple allows the install. It stops working after 7 days and then has to be installed again | As above |
| **Put ten photos and five clips in `~/Pictures/Snap Test`:** Portrait, Live, night, 4K HDR, slow motion | 5 min | Colour and awkward files are checked on your own pictures. They stay out of the repository | Lutty's own sample files are used |
| **Set the Action button** to Shortcut › Open Newest, once Snap is on the phone | 1 min | One press to the newest photo | Open Snap from its icon |
| **Pay for the Apple Developer Program,** US$99 a year. Only if you like Snap after a week or so | 10 min | No more reinstalling every 7 days. It also gives Lutty on the Mac a proper signature, so macOS stops asking for the camera and microphone after each update | The free account |

## With your equipment

| Do | Takes | Settles |
|---|---|---|
| **Send yourself clips of about 15, 40, 70 and 100 MB in WhatsApp** | 10 min | WhatsApp's real limit, and so how sharp clips can be. Lutty aims for 16 MB until then |
| **Record 30 minutes** with your real camera and microphone, clapping at the start and end | 35 min | Whether sound and picture stay together. Correcting drift waits for this |
| **Join a Zoom or Teams call from a second device** while Lutty Stream is the camera | 15 min | What students see and hear, including echo |
| **Run the Sony checks,** above all sending photos over the phone's hotspot: [camera-checks](Plans/sony-a7c2/camera-checks.md) | 1 hour | Lutty's receiver has never had a photo from the real camera |
| **Film the drone clips:** [camera-checks](Plans/dji-avata-2/camera-checks.md), parts 1 and 2 | One battery | Colour, stabilisation and lens correction for the Avata 2 |
| **Listen to Level Dialogue and ducking** on one of your lessons | 10 min | Whether the voice sounds natural. Nobody has heard it yet |

## By hand in Lutty

Ten spare minutes with any of these helps. The full list is in [OPEN_ISSUES](Docs/OPEN_ISSUES.md).

- Drag things around in Style & Send, Collections and the timeline.
- Turn on VoiceOver and try Cull, Style & Send and the shortcut guide.

## Decisions

Until you say otherwise, the last column stands.

| Question | For now |
|---|---|
| Should an ordinary video export keep every audio track, or only the main one? | Every track |
| Should a matte draw its border even when the picture already fills the frame? | Yes |
| Should Automation record changes to collections? | No. Undo and the command line cover them |
| Where should models download from? | Hugging Face |
| Search by meaning and suggested styles: release them? | Off, until the model can be released |
| Removing large objects: on the Mac, through Cloud AI, or not at all? | Not at all |
| State 16 GB of memory as the minimum? | Not stated |
| Should Batch tiles show each file's saved edits? | As now |
