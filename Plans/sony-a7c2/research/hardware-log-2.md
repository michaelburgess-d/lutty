# Hardware log 2: what the camera engine learned

Run on 2026-12-22 against the owner's ILCE-7CM2, firmware 2.01, USB 2 link, FE 85mm F1.8, through `Sources/LuttyCamera` and `lutty-cli camera`. It adds to `hardware-log.md`. Where the two differ, this file is newer. No serial numbers, card IDs or raw dumps are kept here.

## Session

| Finding | Evidence |
|---|---|
| macOS gives the camera to a **new process** only about 10 s after the last process let go | Second CLI runs take 9 to 11 s, whatever the order of closing. The old probe does the same. Reopening inside one process takes about 0.4 s |
| A reopened session once answered `9201` with 0xA101 | Seen once with a probe, never with the engine. The engine tries once more after 2 s |
| `9209 [1, 1]` returns only what changed | 213 bytes in 2.5 ms, against 11 KB in 8 to 22 ms. After every experiment the kept state equalled a full read |
| Many settings turn display-only during a half press and while shooting | Wait for `enable` = 1, do not fail at once |
| The mode dial (500E) and D25A fall back when the session closes. Log mode and other settings stay | As in the first log |
| **Frame rate is remembered per movie format, and quality per format and rate** | Going from XAVC S HD 50p to 100p, then to XAVC S 4K and back, leaves HD at 100p. Undo these changes one by one in reverse. A list of first values is not enough |

## Display strings (`9215`)

`9215 [0]` returns 1100 bytes in 8 lists: base looks (3), Creative Looks (19), Off/On (21), camera buttons (24), dials (26) and three empty or nearly empty lists (9, 20, 25). It has **no** names for ISO, drive, focus or formats, so Lutty needs its own. Slot names can be read in photo mode too. Look labels read `User16:Name.cube`, or `User16:(No Import)`.

## Live view and copying at once

Live view alone runs at 25.0 fps, with a longest gap of 43 to 71 ms and about 47 to 60 KB a frame. During a `923D` copy:

| Piece size | Copy | Live view |
|---|---|---|
| 3 MiB | 26.7 MB/s | 8.7 fps |
| 2 MiB | 22.3 MB/s | 10.6 fps |
| **1 MiB (used)** | **18.3 MB/s** | **17.4 fps, longest gap 114 ms** |
| 512 KiB | 12.4 MB/s | 19.7 fps |
| 256 KiB | 8.4 MB/s | 20.6 fps |

Without live view 3 MiB pieces reach 31 MB/s and are used then.

## Shots

- **Route.** The 2 MP proof comes from the pending object (`1008`, `1009` on FFFFC001 with D268 = 2). The originals come from the card with `923C` and `923D`. The two are joined by file name. A RAW-only shot also gives a proof.
- With RAW+JPEG and D268 = 2 the camera fixes D269 at 2, so exactly one proof arrives per shot.
- D215 bits 0 to 14 count the images waiting. C206 fires once per frame. Together they say when a burst is complete.
- **The camera stalls the link when it lists or reads files while it writes to the card**, by up to 450 ms a time. Listing after every proof delayed a 12-shot burst's last proof to 4.9 s and froze live view for 1.5 s. Fetching all proofs first, then listing once, then copying when D197 leaves 2 fixed it.

| Test (RAW+JPEG, live view on) | Proofs | Listed | First RAW | All RAW | Live view |
|---|---|---|---|---|---|
| Single | 0.66 s | 0.70 s | 3.9 s (after the 5.5 MB JPEG at 1.6 s) | | 16.8 fps, gap 324 ms |
| Single, no live view | 0.62 s | 0.66 s | 2.5 s (JPEG at 1.2 s) | | |
| Hi+, 0.6 s hold, 6 shots | 0.66 to 1.13 s | 1.2 s | 5.8 s | 16.9 s | 16.6 fps, gap 193 ms |
| Hi+, 2 s hold, 20 shots | 0.65 to 5.0 s | 5.1 s | 12.4 s | 53 s | 16.8 fps, gap 240 ms |

Times count from the release press. Every burst gave as many C206 events, proofs, listings and originals as shots, with none lost or repeated. No proof queue limit appeared up to 20 shots. A longer burst was not tried.

## Focus

- Half press: focused in 230 to 300 ms in AF-S and AF-A, 140 to 190 ms in AF-C. C223 `[2]` means focused, `[1]` means idle.
- **Photo mode touch (`D2E4`)** moves the focus frame within 30 to 115 ms but does not focus. The next half press focuses there. Frames show the can sharp, then the vase.
- **A touch sent right after the half press is let go in AF-S is answered OK and ignored** (5 of 6). After 150 ms it always worked (12 of 12). The engine waits 250 ms.
- The camera keeps the frame inside the picture: x = 0.08 becomes 0.12.
- **Movie mode has Touch Function off** (D283 = 1), so D2E4 does nothing with a wide or zone area. `9207 [D2DC, 1]` with a spot area moves the frame, and AF-C then moves focus by itself. This also works **while recording**: the clip shows a clean pull from can to vase.
- Movie mode offers only AF-C and MF.
- Level readings were x = 10, y = -3 on the table. Their unit is still unknown.

## Looks

| Test | Result |
|---|---|
| 33 points, 1,006,321 bytes | Stored in 4.0 s |
| 17 points, 137,660 bytes | Stored in 2.5 s |
| Name with spaces, dots, brackets and plus | Shown in full |
| Name of 63 characters | Shown in full |
| Monitor S-Log3, s709 or the user look | 115 to 160 ms, visible in live view |
| Remove a slot that is being monitored | Works after switching to s709 first, 160 ms |

A 33-point file with six decimals is under half of the camera's own limit (D0C1, 0x1FFFF4 bytes), so that limit cannot be reached with allowed sizes. Larger files were not tried.

## Movie

- D21D turns 1 about 120 ms after the press, but the first frame comes with event C224 `[1]` at about 550 ms. Waiting for the event makes a clip at least as long as asked. Length moves in steps of 0.48 s, and a 3 s request gave 3.36 s.
- Stop is confirmed in 265 ms. The clip is on the card list about 1.6 s later.
- Live view runs at 24.8 fps while recording, longest gap 81 ms.
- Log on, XAVC S 4K, 140M 4:2:2 10-bit gave H.264 High 4:2:2, `yuv422p10le`, 140 Mb/s, with transfer, primaries and matrix **unknown** to ffprobe.
- In the contents list, video word 16 was 85 on both S-Log3 clips and 53 on the rest. The engine reads 85 as S-Log3. Two samples, both S-Gamut3.Cine.

### 0xD242 quality codes (PAL)

Found by stepping through every format and rate, and matching the lists with the camera's menu choices. 0x34 was checked with a recording.

| Format, rate | Codes |
|---|---|
| XAVC HS 4K 50p | 2E 200M 4:2:2 10, 32 150M 4:2:0 10, 36 100M 4:2:2 10, 3B 75M 4:2:0 10, 40 45M 4:2:0 10 |
| XAVC S 4K 50p | 2E 200M 4:2:2 10, 33 150M 4:2:0 8 |
| XAVC S 4K 25p | 34 140M 4:2:2 10, 38 100M 4:2:0 8, 3C 60M 4:2:0 8 |
| XAVC S HD 50p | 3D 50M 4:2:2 10, 3F 50M 4:2:0 8, 42 25M 4:2:0 8 |
| XAVC S HD 25p | 3D, 3F, 43 16M 4:2:0 8 |
| XAVC S HD 100p | 38, 3C |
| XAVC S-I 4K 50p, 25p | 27 500M, 2B 250M (fixed) |
| XAVC S-I HD 50p, 25p | 31 185M, 39 93M (fixed) |

35, 37, 3A, 3E and 41 are inferred from their place in the sequence and have not been seen.

## Card

- `923B` returns one entry per day, in camera local time. `923C` with time type 0 takes UTC and works for "since" queries.
- 67 MB copied in 2.4 s. The SHA-256 equalled a separate earlier copy.
- Ctrl-C during a copy leaves an empty folder. After `kill -9` at 41 MB of 134 MB the next run resumed, and the file was byte-identical to a full copy.
- Previews: stills give 160x120 or 1616x1080, clips only 160x120.

## Not tested

Unplugging, the camera's own shutter button, sleep and wake, playback open on the camera, a full card, manual focus drive, bracketing, NTSC, USB 3, bursts over 20 shots, and a packaged Lutty.app.
