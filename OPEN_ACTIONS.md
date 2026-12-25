# Waiting on the owner

Nothing here stops work. Agents carry on with what each row says happens meanwhile. Do them in any order, or not at all. Agents: add a row when something needs the owner, remove it when it is done, and don't ask again in chat.

## For Lutty Snap on the iPhone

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

Ten spare minutes with any of these helps. The full lists are in [OPEN_ISSUES](Docs/OPEN_ISSUES.md) and [FOLLOWUPS](Plans/ux-overhaul/FOLLOWUPS.md).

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
