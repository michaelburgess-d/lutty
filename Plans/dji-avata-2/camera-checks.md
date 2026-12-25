# Checks with the drone and goggles

**Check 1 is mostly done:** see the [hardware log](hardware-log.md). Checks 2 and 3 are only needed if [185](../185-dlog-m-colour-NEXT.md) or [186](../186-flight-stabilisation-NEXT.md) is taken up again, and need no new code. Check 4 needs the small test program from [187](../187-goggles-live-view-NEXT.md). Record results in the hardware log.

Keep real clips out of the repository: they can contain the home location and serial numbers.

## 1. Drone by USB (5 minutes, no flight)

Connect the drone to the Mac with a data cable, **switched off**. Then repeat with it switched on.

- Which volumes appear, with what names, and whether internal storage and the microSD card are separate.
- Folder and file names, and any extra files beside the clips, such as `.LRF` or `.SRT`.
- The USB vendor and product numbers.
- The same card in a card reader.

## 2. Clips to film (one battery)

10 to 15 seconds each, with some gentle turns and tilts. Use 4K 16:9 at 50 or 60 fps unless noted.

| Clip | Field of view | Stabilisation | Colour | What it settles |
|---|---|---|---|---|
| A | Wide | Off | D-Log M | Motion data, and the main case for 185 and 186 |
| B | Wide | Off | Standard | Whether the file says which colour mode was used |
| C | Wide | RockSteady | D-Log M | What is missing when the drone stabilises, and a result to compare with |
| D | Wide | Off | D-Log M, 4:3 | Lens data in the taller format |
| E | Wide | Off | Standard, highest frame rate | Timing at high frame rates |
| F | Normal ("standard" in the manual) | Off | Standard | That Lutty explains why there is no motion data |

Also useful: one recording long enough to be split into two files, and one JPEG photo.

## 3. Colour chart (20 minutes, no flight)

Only when 185 reaches its second step. On the ground, in steady light, with a colour chart and fixed ISO and white balance: film the chart in D-Log M at each full stop of shutter speed, from clearly too dark to clearly too bright. Then film it once in Standard. Switch the drone off between takes if it gets hot.

## 4. Goggles live view (15 minutes, propellers off)

On Goggles 3:

1. Settings › About › **OTG Wired Connection**.
2. Push the 5D button backward and turn on **Share Liveview to Mobile Device via Wi-Fi**. Despite the name, the viewer's authors say the video then arrives by USB.
3. Connect the goggles to the Mac with a data cable.

Run the test program from [187](../187-goggles-live-view-NEXT.md) and note:

- Whether video arrives at all, first with the goggles alone, then with the drone on.
- Picture size, frame rate and data rate, and whether the on-screen flight information is in the picture.
- Delay: film a running stopwatch and the Mac's screen in one phone picture.
- Whether the goggles' own picture stutters while sharing. **If it does, 187 stops here.**
- What happens after pulling the cable, and after switching the drone off and on.
- The goggles' firmware version.
