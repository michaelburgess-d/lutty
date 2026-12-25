# 184 · Recognise drone footage

**NEXT · M, about three days.** Plug in the Avata 2, pick a flight, open it, trim it and send it, without Finder. Serves [S9](scenarios/README.md#s9--a-flight-becomes-a-clip). The facts are in the [hardware log](dji-avata-2/hardware-log.md). Build it after the iPhone sources on the Camera page (191), which change the same files.

**Built.** All six parts of the first version, tested with invented cards of tiny files.

**Left:** try it with a real Avata 2, by cable with both storages and with its card in a reader. The location notice doesn't appear for Avata 2 clips yet, because their position is in the `djmd` track (see Later).

## First version

1. **Recognise it.** `CardVolumeSource.looksLikeCard` accepts only Sony folders today. Give each maker a small description: how to recognise it, and what it can do. DJI is `DCIM/DJI_` followed by three digits, on a cable or in a card reader. By cable, name it "DJI Avata 2" from the vendor and product numbers. **Never read, show or log the USB product name,** because it holds the serial number. Join the internal storage and the microSD card in one list. Keep refusing unknown makers.
2. **Show flights at once.** Use the JPEG inside the MP4, then the `.LRF`, then the video. Take the time from inside the MP4, not from the file name. Never list or copy `.LRF` files.
3. **Fit the Camera page to a drone.** Hide Shoot, camera stars, camera settings and the Sony connection steps. Decide this from what the source can do, not from "is it the camera", so iPhone and drone share the rule. For a clip, `Return` means **Open in Lutty**, which copies and checks the original first. Today it can export a whole flight, or open Style & Send, which has no trimmer.
4. **Don't stabilise twice.** When the MP4 comment says `EIS:RS` or `EIS:HS`, say "Already stabilised by the drone. Doing it again crops the picture and can add wobble." Keep the button, but not as the main one. Enhance leaves it alone.
5. **The command line.** `camera card list` and `camera card pull` work only with a Sony in its own USB mode. Make them work with any recognised card.
6. **Say when an original holds a location,** when it is dragged out of Media. Exports already leave it out.

Copy for WhatsApp, 30 fps for WhatsApp and fair Moments for silent clips are being done on `stream/shoot`. They matter as much as this plan.

## Later, if the owner flies more

- Playing the `.LRF` on the Camera page before copying.
- A bounded reader for the `djmd` track, for position in Places, ISO and shutter. The checked field numbers are in the log.

**Not included:** wireless transfer, flight maps, speed or altitude overlays, and deleting from the drone.

**Done when** the owner goes from cable to a trimmed clip on the clipboard in 6 steps without Finder, the serial number appears nowhere in Lutty or its output, and Sony cards still work by cable and reader. Test with an invented card made of tiny files, including a damaged MP4.
