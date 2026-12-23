# 184 · Recognise drone footage

**NEXT · M.** Plug in the Avata 2, or put its card in a reader, and pick clips in Camera Desk as with the Sony. Clips already open in Lutty as ordinary files. This plan removes the search for the right folder and reads what the drone recorded about each clip. [Research](dji-avata-2/README.md).

1. **Settle the layout first** with [check 1](dji-avata-2/camera-checks.md). Folder names, extra files and the number of volumes are unknown. Save an invented folder tree with tiny generated files as the test card.
2. **Recognise the card.** `CardVolumeSource.looksLikeCard` accepts only Sony folders today. Move the Sony rules in `CameraSources` and `VolumeRoll` into a small description per maker: how to recognise a card, where photos and clips are, and which files belong together. Add DJI beside it. Keep refusing unknown makers. Show "DJI Avata 2" when connected by cable, and join internal storage and microSD in one list.
3. **Fit Pick to a drone.** There is no Shoot mode, star rating or RAW, so hide those controls. Preview from the small proxy file if there is one, and never list proxies as clips. Copying, verification, "new" and read-only access work as they do now.
4. **Read the clip's data.** Add `LuttyCore/DJI/` with a bounded reader for the `djmd` track, sharing the MP4 code in `LuttyCore/Sony`. Take the camera model, ISO, shutter, white balance, stabilisation mode, position and altitude. Published descriptions disagree on some field numbers, so compare each value with what the goggles showed. Fill `MediaMetadata`, so filters, Places and `lutty-cli` work without special cases. An unreadable or unknown track means missing values, never a failed import.
5. **Protect the location.** Exports and quick delivery leave out position and serial number by default. Say so when the owner shares an original file, because the original still holds them.

**Not included:** wireless transfer, flight maps, speed or altitude overlays, and deleting from the drone.

**Done when** the owner can go from cable to a copied, verified clip without opening Finder, a clip appears in the right place in Places, and an exported file has been searched for coordinates and the serial number. Recheck Sony cards by cable and reader. Test the reader with cut-off and damaged tracks.
