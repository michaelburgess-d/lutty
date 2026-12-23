# 188 · Pick, Look, Send

Requested by the owner on 23 December 2026. Plug in the camera with 1,000 or more photos, choose, style and crop them, and export good copies quickly. This is the first useful version of [Finish Shoot](149-finish-shoot-NEXT.md), and moves the picture-loading part of [125](125-performance-overhaul-NEXT.md) to the front.

## Where it stood

Measured on an 8-core M3 MacBook Air with 1,000 RAWs (40 MB) and 1,000 JPEGs (14.6 MB, 33 megapixels), all copies of one photo on the internal drive.

| Step | RAW | JPEG | Target |
|---|---|---|---|
| Next photo appears | 0.2–0.35 s | 0.2–0.35 s | under 0.05 s, at most 0.1 s |
| Photos never shown at about 3 a second | 13 of 16 | 3 of 16 | none |
| Main thread busy for each step | about 0.2 s | about 0.2 s | under 0.05 s |
| Score and group 1,000 | 38 s | 66 s | not slower |
| Export 250 at 2048 px, two at a time | about 170 s | about 55 s | not slower |

The camera's own picture inside a RAW decodes in 6 ms at 1616 px. A 14.6 MB JPEG takes 44 ms at that size, and its built-in preview far less.

## Five stars is a pick

- A pick **is** a five-star picture, on the camera and in Lutty. The app says "Five Stars" and shows ★5. There is no second word for it. Internally the mark stays `pick`.
- Stars given on the camera count at once. Five stars arrive as picks. One to four are shown and used for order, and are never changed.
- A choice made in Lutty wins over the camera's stars, and is remembered. Nothing is written to the card.
- **Keys, the same everywhere:** `P` or `5` gives five stars and moves on. `X` rejects and moves on. `U` or `0` clears. `Space` switches five stars and stays. `←` `→` move, `⌥←` `⌥→` step inside a burst, hold `Z` to look closely at the eyes or the focus point.

## Starred photos go first

The fast way through is to star on the camera and not choose again:

1. **They are the opening pile.** A card with new five-star photos opens on **★5**, with "42 five-star photos are ready". The solid button already says **Style 42 Photos**, so plugging in and pressing Return is enough.
2. **They load first.** Their pictures, scores and files are fetched before anything else. Files are fetched ahead into Lutty's private cache while the person looks, so the hand-over has little left to copy.
3. **They settle their bursts.** Once one picture in a burst has five stars the rest of it is not asked about. It is not rejected either, and stays under All.
4. **The rest is sorted by what is worth seeing.** To Review starts with four, three, two and one-star pictures, then everything else in order with each burst shown as its best picture, then the blurred and badly exposed ones. Nothing at or just after the picture in view moves while scores arrive.

`PickOrder` in `LuttyFoundation` is the one definition of these rules, for the card, Cull and the command line.

## Three steps

One picture of progress across the top: **Pick › Look › Send**. One solid button on each screen, always on Return.

**Pick.** The Camera page, straight from the card. Piles **★5 · To Review · All** on `1` `2` `3`. Scores stay hidden. A small label says what is wrong when something is: "Eyes closed", "Blurred". Quick sharing of the picture in view stays one key (`⌘C`), and is the solid button while there are no picks to style.

**Look and Send, on one screen.** A grid of the picks with the last look, Auto and crop already on. Choosing a look, Auto or a crop changes every picture, or only the selected ones. Crops keep people in the frame. Pictures worth a second look are gathered under **Check 3**. The last destination and size are on the solid button, **Export 42**. Opening a picture goes to the ordinary editor and back. Every change is an ordinary edit with undo.

Cull, for a folder that is already on the Mac, uses the same words, keys, order and hand-over.

## Work

Each part has its own files. Tests: at most one new test function for each part, and cases added to existing ones. The limit is 720.

### A · Pictures appear at once

- Show the camera's built-in picture straight away for RAW, JPEG and HEIF, then replace it with the exact one for the same file. A provisional picture never feeds scopes, saved frames, Auto, zoom or face crops, and never outlives its selection.
- Keep reduced previews of large JPEG and HEIF files as well as RAW, inside the same memory limit. Zooming in still uses every pixel. The settled preview matches the export as closely as before.
- Get several pictures ahead ready in the direction of travel, one behind, in Cull's order when Cull is open. Cancel what is no longer near.
- Find and remove the main-thread work done on every step.
- `Scripts/benchmarks/benchmark_picking.py` repeats the measurements above.

Files: `WorkspaceLoading.swift`, `RawPreviewStore.swift`, `PreviewMedia.swift`, the Previews section of `CullController.swift`, and what profiling points to in the tray and inspector.

### B · Five stars and bursts in a project

- Read camera stars once, when a file is new to a project, and store them. Five stars and no mark become a pick. Clearing it later sticks.
- Cull uses `PickOrder`, the piles, words and keys above, and hands over with **Style 42 Photos**.
- A RAW and JPEG of one shot are one picture in Media, Cull, counts, Batch and Export. The RAW is the one edited. A mark covers both.
- The command line lists stars, sorts and filters by them, and marks with `5`.

Files: `MediaMarks.swift`, `CullBrowsing.swift`, `CullGrouper.swift` (actions), `LuttyProject`, `CullController.swift` except Previews, `WorkspaceCull.swift`, `WorkspaceMarks.swift`, `WorkspaceLibrary.swift`, the Cull views, media tiles, `ShortcutRouter`/`Shortcuts.swift`, and the CLI's media and cull commands.

### C · Pick on the card

- Scores and bursts from the camera's small pictures, for a mounted card and for Remote Shoot, without copying files. Starred first, then near the picture in view.
- Marks, bursts, piles, automatic advance and hold `Z`. Marks are kept on the Mac by picture, and are there after leaving, unplugging or changing USB mode.
- Pictures ahead are ready before they are needed.
- Starred files are fetched ahead into the private cache, within a limit that leaves the disk room, and stop when the desk closes.
- **Style N Photos** copies only the picks, marks them five stars in the project and opens the finishing screen.

Files: `Sources/LuttyCamera/Desk/`, `Sources/LuttyApp/Camera/`.

### D · The finishing screen

- The screen above, for the open project's picks. Built on existing edits, crops, presets and the export queue.
- Exports keep the Mac awake until they finish.
- Everything it does can be repeated with `edit recipe`, `edit copy-from`, `picture auto-frame` and `export batch` with `--scope picked`. Fill any gap found there.

Files: `Sources/LuttyApp/Finish/`, `WorkspaceExportRun.swift`, and small named additions elsewhere.

### Order

A, B and C run side by side in their own worktrees. D starts when one of them is done. The coordinator joins them, runs every test, looks through each screen, and measures again.

## Where it stands now

All four parts have been on `main` since 23 December 2026. The steps in Cull were made quicker afterwards. Measured in the app with 1,000 copies of one photo, at three speeds of stepping:

| Step | RAW | JPEG | Target |
|---|---|---|---|
| Next photo appears | 0.016–0.022 s | 0.015–0.024 s | under 0.05 s |
| Never shown at about 3 a second | none | none | none |
| Main thread busy for each step | 0.10–0.18 s | 0.09–0.14 s | under 0.05 s, **missed** |
| Memory | 571 MB, was about 2.4 GB | 668 MB | |
| 42 starred photos from the card to Style & Send | 2.5 s | not measured | |
| Export those 42 at 2048 px | 20 s | not measured | |

**Why the main thread misses:** the window is laid out about once a step, down from several times. Every view that watches `Workspace` is checked again when the selection changes, so the rest needs that split up ([125](125-performance-overhaul-NEXT.md)). In the calm RAW run, about 0.07 s of each step is the benchmark pressing the button through accessibility.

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
