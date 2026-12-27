# 191 · iPhone photos and clips into Lutty on the Mac

**NEXT. Stages 1 to 3 are built; the owner's checks on real equipment are left.** The newest photos and clips from Apple Photos, or from an iPhone on a cable, appear in Lutty without exporting them first, and `lutty-cli` can fetch them too. It serves [S1 to S5 and S10](scenarios/README.md). The phone app is a separate job, [Lutty Snap](190-lutty-snap-iphone-NEXT.md).

## What is built, and what is left

- Built: the choice of Camera, Photos or iPhone on the Camera page, which remembers the last one; `photos list`, `photos fetch` and `camera latest --from`. The page opens on the newest picture, for the Sony too, and `1` shows the five-star ones. Opening Camera and pressing `⌘C` is two steps, or three when the source has to be changed.
- Left for the owner: the list under Checks. Nothing here has been tried with a real iPhone or a real Photos library.
- A ProRAW photo without a JPEG or HEIC can be imported but not opened, because Lutty's RAW reader is for Sony files.
- Edited and slow-motion clips are exported by Photos as HEVC. Whether HDR survives that is not proven.
- Folders by day use the Mac's time zone.
- From a terminal that declares no reason for reading Photos, the command says so and ends. Starting the app in the background to read Photos is not built.

## What the owner does

Open **Camera**, choose **Photos** or **iPhone**, and the newest picture is on screen. `⌘C` copies it with the last look, ready to paste into WhatsApp. For a set, give five stars to the good ones and send them, or add them to the project, as with the Sony's card today.

| Proposed target | |
|---|---|
| Camera opened to the newest photo, if it is already on this Mac | ≤ 1 s |
| Newest photo to the clipboard with a look | ≤ 3 steps, ≤ 5 s |
| First screen of small pictures from a connected iPhone | ≤ 3 s |

## Design: two more rolls for the Camera page

The Camera page and `camera latest` read pictures through one interface, `CameraRoll`: list newest first, small picture, files, checked copy. Stars, looks, cropping, sending and "new since last time" sit on top. So write two rolls and leave the rest alone.

**`PhotosRoll`, for Apple Photos (PhotoKit)**
- Lutty can only add to Photos today. Reading needs full access, so ask when Photos is first chosen, never at launch, and say why. If it is refused, offer System Settings and the existing Import from Photos… picker.
- Take the **current** version, so Portrait blur and edits made in Photos are kept. Quick sharing uses the Live Photo still. For [v2.4.0 scenario 24.10](release-2.4-NEXT.md), fetch the matching motion resource on request when available. Keep the pair together and explain missing motion. Leave out screenshots, screen recordings and hidden items.
- One item can be fetched by its iCloud identifier (`PHCloudIdentifier`), which is the same on the phone and the Mac. Lutty Snap's [stage 4](190-lutty-snap-iphone-NEXT.md) needs that to open a shared photo here with its look and trim.
- Something that is only in iCloud shows its small picture. It is downloaded only when chosen, with progress and Cancel.

**`PhoneRoll`, for an iPhone on a cable (ImageCaptureCore)**
- The Sony code already sees iPhones and ignores them. Sony commands must still never reach a phone, so this is a separate path that only lists and downloads.
- Ask for originals (HEIC and HEVC), not converted copies. A locked or untrusted phone says "Unlock your iPhone and tap Trust".
- Photos that iCloud has moved off the phone can't be read this way. Say so, and suggest Photos.

**For both**
- Originals are never changed, starred or deleted. Stars stay in Lutty, as they do for a card.
- An iPhone is often plugged in only to charge, so connecting one **never opens Camera by itself** and shows no notice.
- A picture reached both ways counts once, because its identity comes from its name and capture time.
- Temporary copies use the Camera page's private cache and its limit. Adding to a project copies the file into the owner's usual folder, because a project must not depend on Photos.

## Command line

```sh
lutty-cli photos list [--from photos|iphone] [--kind photo|clip|any] [--count N] [--since DATE] [--new]
lutty-cli photos fetch DIR [the same options] [--id ID]…      # Copies the files, changes nothing
lutty-cli camera latest DIR --from photos|iphone [today's options]   # Finished with a look, ready to send
```

**The risk is permission.** macOS gives Photos access to the program that started the command, not to `lutty-cli`. That program must also declare a reason in its own `Info.plist`, or macOS can stop the command. On this Mac Ghostty declares one, but Terminal and T3 Code do not, so an agent in T3 Code would probably be stopped. The cable route needs no Photos permission.

If the check in stage 0 confirms that, the command starts Lutty's own app in the background to read Photos, so the owner allows Lutty once and every terminal and agent works. Until the owner has allowed it, the command says so and exits. It never waits for a dialog that nobody can see.

## Stages

0. **Prove permission.** Try a 30-line reader from Ghostty and from an agent, then through the app. This decides the paragraph above.
1. **Photos.** `PhotosRoll`, the choice of source on the Camera page, `photos list` and `photos fetch`, and `camera latest --from photos`.
2. **iPhone on a cable.** `PhoneRoll`, behind the same choice and commands.
3. **Clips.** Check that choosing one opens it ready to trim (S2) and that HDR looks right.

**Leave out for now:** albums, search, people, writing stars back to Photos, watching for new items in the background (S10), and wireless iPhones.

## Files

New: `Sources/LuttyCamera/Photos/PhotosRoll.swift`, `PhoneRoll.swift`, `Sources/LuttyCLI/PhotosCommands.swift`. Small edits: `CameraDesk.swift` and `CameraDeskView.swift` (choice of source), `CameraDeskCommands.swift` (`--from`), `PrivacySettingsView.swift`, `Scripts/lutty_dev/bundle.py` (the reason macOS shows for reading Photos).

The Camera page is also used by the Protect and Shoot streams, so tell the coordinator before the first edit there.

## Checks

- One new command-line scenario, using a made-up roll in place of Photos and the phone: newest first, `--new`, `--kind`, a refused permission, and an item that has to be downloaded. No new Swift test; the shared parts are covered by the card tests.
- By the owner, on real equipment: Portrait, an edited photo, a Live Photo, 48 megapixels, 4K HDR, an iCloud-only item with and without internet, a locked phone, and unplugging during a copy.

## Done when

- The owner takes a photo, and it is in WhatsApp from the Mac in three steps once it has reached Photos.
- "Fetch today's photos from my phone" works for an agent, with no picker.
- iPhone and Sony photos can be put in one project, in the order they were taken.
- The iPhone version of the **Snap & Send** tutorial covers it.
