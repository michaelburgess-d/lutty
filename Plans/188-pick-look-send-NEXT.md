# 188 · Pick, Look, Send

Requested by the owner on 23 December 2026. Plug in the camera with 1,000 or more photos, choose, style and crop them, and export good copies quickly. This is the first useful version of [Finish Shoot](149-finish-shoot-NEXT.md), and moves the picture-loading part of [125](125-performance-overhaul-NEXT.md) to the front.

## Where it stood

Measured on an 8-core M3 MacBook Air with 1,000 RAWs (40 MB) and 1,000 JPEGs (14.6 MB, 33 megapixels), all copies of one photo on the internal drive.

| Step | RAW | JPEG | Target |
|---|---|---|---|
| Next photo appears | 0.012–0.022 s | 0.014–0.022 s | under 0.05 s |
| Never shown at about 3 a second | none | none | none |
| Main thread busy for each step, 3 to 6 a second | 0.05 s | 0.05–0.06 s | under 0.05 s, about met |
| The same, at one step every 1.2 s | 0.12 s | 0.10 s | under 0.05 s, **missed** |
| Memory | 553 MB, was about 2.4 GB | 632 MB | |
| 42 starred photos from the card to Style & Send | 2.5 s | not measured | |
| Export those 42 at 2048 px | 20 s | not measured | |

**The main thread:** earlier figures were too high, because the benchmark pressed buttons through accessibility, which roughly doubles the work. It now presses the keys. Stepping slowly costs more because Auto and the details arrive during the pause, after the photo is on screen. Going lower means splitting up what the views watch ([125](125-performance-overhaul-NEXT.md)). With VoiceOver on, a step takes about 0.10 to 0.18 s.

Seen working on a pretend card: opening on ★5, Style, crop, the large view, one photo in the editor and back, leaving one out, undo, and export. Marks were still there after quitting, and the card's files did not change.

Seen working in a folder of RAW files: Cull's inspector, hold Z, a window of 1120 × 740, Check with a missing file, Stop, an export where one file failed, Retry, and Share.

**Left to do:**
- The real camera, as listed under Done when.
- VoiceOver used by a person. The names, hints and keys it reads were checked by script.
- Tiles with Camera RAW (linear) input and Auto on can still shift by up to 10 levels of 255 when the exact picture arrives.

## Done when

- The table's targets are met for RAW and for JPEG, or the miss and its cause are written down.
- A pretend card with 1,000 photos and 42 stars goes from opening to exported files with Return twice.
- Leaving and coming back keeps every choice. Pulling the card out loses none.
- Preview and export match, undo works on every change, and nothing on the card changes.
- Still to check with the real camera: time to the first picture, scoring over the cable, and fetching ahead, in both USB modes.

## Later

Matching by light and camera, linked looks, carousels and Reels from the picks, stars written into copied files, and a second destination in one go. These stay in 149 and 153.
