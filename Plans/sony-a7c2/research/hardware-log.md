# Hardware log: what the real ILCE-7CM2 did

Run on 2026-12-22 against the owner's body, firmware 2.01, USB 2 link (480 Mb/s), macOS 26, from an unsigned command-line tool using `ICCameraDevice.requestSendPTPCommand`. No permission prompt appeared. Where this file and another report disagree, this file wins. Never commit raw dumps: they hold serial numbers and card IDs.

## Session

| Step | Result |
|---|---|
| Browse, open session | 0.1 s. `capabilities` contains only `ICCameraDeviceCanAcceptPTPCommands`. The catalog is empty in remote mode |
| `0x9201 [1,0,0]`, `[2,0,0]`, `0x9202 [0x12C]`, `0x9201 [3,0,0]` | All 0x2001 in about 10 ms |
| `0x9209 [0,1]` | 8 to 22 ms, about 11 KB. `u64 count`, then per property: `u16 code, u16 type, u8 getset, u8 enable, default, current, u8 form` and range (3 values) or two enum lists (`u16 n` + values, settable then reportable). Parses to the last byte |
| Completion handler argument order | data-in first, then the PTP response container. Response code is at bytes 6-7 |
| Closing the session | D25A returns to 0 and 500E returns to the dial. **E000 (log mode) and other settings persist**, so restore them |

`enable`: 0 = not available, 1 = writable, 2 = display only. Values become writable only once the camera catches up, so wait for `enable` to change rather than sleeping.

## Verified operations

| What | How | Observed |
|---|---|---|
| Host priority | `9205 [D25A]` u8 1 | Needed before 500E. ISO also worked without it |
| ISO | `9205 [D21E]` u32 | First live view frame sampled, 330 ms later, already showed the change |
| File format | `9205 [D253]` u8: 3 JPEG, 2 RAW+JPEG | Restored after tests |
| Transfer size | `9205 [D268]` u8: 1 original, 2 = 2 MP proof (1616x1080) | |
| What is sent with RAW+JPEG | `9205 [D269]` u8: 1 both, 2 JPEG only | Enabled only when D253 = 2 |
| Save destination | D222 = 0x11 (card and Mac), as found | Every shot was also on the card |
| Half press, release | `9207 [D2C1]`, `9207 [D2C2]` u16 2 down, 1 up | |
| Movie toggle | `9207 [D2C8]` 2, then 1 | Works from the still position too. D21D = 1 while recording |
| Image ready | event C201 (param FFFFC001), D215 bit 15 | 2 MP proof about 0.2 s after release |
| Fetch image | `1008` then `1009` on FFFFC001, repeat until bit 15 clears | ARW 34.6 MB in 0.8 s, full JPEG 4.4 MB in 0.11 s, ARW sent first |
| Live view | `1009 [FFFFC002]` | 25 fps for 8 s with no gap over 82 ms. 0x200F = no new frame yet, not an error |
| Movie mode over the dial | D25A = 1, then `9205 [500E, 1]` u32 0x00078053 | Took effect within 330 ms |
| Log Shooting on | `9205 [E000, 1]` u16 0x0501, movie mode only | Worked. E001 then read 1 (S-Gamut3.Cine) |
| Card dates | `923B [1]` | 35 ms |
| Card listing | `923C [timeLow, timeHigh, 100, 1, 1]` with a local-time day start | 34 ms, layout in `usb-sdk-ptp.md` 3.3 parsed to the last byte. Includes rating, protect, Shot Mark flags (a byte per kind, **not a count**: ordinary clips have two zero bytes), paths, sizes and codec |
| Pull a card file | `923D [contentID, 0x01000000\|fileID, offLow, offHigh, size]`, 3 MiB chunks, bit 31 on the last | 67 MB in 2.3 s, 28 to 29 MB/s, exact size, plays |
| LUT slots | `9215 [3]` | Names such as `User16:(No Import)`. All 16 were empty |
| **Upload a LUT** | `921A [0x20001]` + dataset, 0.5 s, `921B [0x20000]` + `64 00 00 00 ss 00` | Event C214 `[1, 0x20000]` 2.7 s later. The slot was then named after the file |
| **Monitor through it** | D0C8 = slot, D0C9 = 2, D03C = 0x0100 + slot | **PTP live view shows the LUT.** Verified with an inverting 17-point cube, CRLF line ends, TITLE and DOMAIN lines present |
| Remove a LUT | `9205 [D0C7]` u16 slot | That slot returned to `(No Import)` |
| Touch focus point | `9207 [D2E4, 1]` u32 `x<<16 \| y`, x 0-639, y 0-479 | The focus frame moved to (0.5, 0.5) and (0.25, 0.5) in the live view overlay block. It did not report a lock in AF-A on a flat subject. Later, on a detailed subject, touching it moved a fully blurred picture to sharp focus on that subject |
| Cancel touch | `9207 [D2E5, 1]` 2, then 1 | Accepted |

## Mass Storage mode and star ratings

| Topic | Observed |
|---|---|
| USB identity | Vendor 0x054C, product 0x0E8A, `ILCE-7CM2`. Remote Shoot is 0x0E8C |
| Volumes | Two. The card (exFAT, writable, here named "Untitled") and `PMHOME` (67 MB, read-only, from the camera). Both removable, ejectable, external |
| Which camera a volume belongs to | DiskArbitration's `DADiskCopyIOMedia`, then IORegistry parents up to `idVendor`. No prompt |
| **Trap** | ImageCaptureCore also lists the mounted card as a camera, with vendor 0, mass-storage transport and `ICCameraDeviceCanAcceptPTPCommands`. It cannot be controlled |
| **Trap** | Two listings of one folder at the same moment can give an I/O error or silently leave files out. List one folder at a time |
| Read speed | About 40 MB/s, against 24 to 29 in Remote Shoot |
| Listing | 2,057 photo files in about 0.1 s. Reading the start of 101 photos took 2.9 s, so ratings must be read newest first |
| Add Rating (five stars) on C1 while shooting | The contents list returned rating 5, and the JPEG holds `<xmp:Rating>5</xmp:Rating>` in an XMP packet near byte 44,000 |
| Copy only starred photos in Remote Shoot | One 5.7 MB JPEG in 0.8 s for the whole command |

## Camera sends photos over the iPhone's hotspot (FTP), set up over USB

Camera and Mac both on the owner's iPhone hotspot. The iPhone passes traffic between its clients. No Sony app, no typing on the camera.

| Step | Observed |
|---|---|
| Read the server list | `921F`, no parameters. `u32 8, u32 size, u32 version 0x66, u32 count 9`, then per server: `u16 id, u8 type 1, str name, str host, u16 port, str user, u8 has password, str password, u8 passive (1 off, 2 on), str folder, u8 secure 1 = off, u8 hierarchy, u8 overwrite, u8 certificate error`. `str` is `u16 length` + UTF-8, no terminator. The password reads back empty |
| Write it | `9220`, no parameters, same dataset. FTP Function (D041) becomes writable once a server exists |
| Switch on | `9205` D04E = 2 auto transfer, D216 = 1 all stills, D199 = 2 movies with a Shot Mark only, D041 = 2. D27F = 2 means connected, 4 error; D280 is the error code |
| Write one entry | A dataset with count 1 changes only that server. Never send the whole list back: passwords read back empty |
| Forget a login | An entry with an empty host is accepted and ignored. Write the entry again with host 192.0.2.1 and no password |
| Speed | 5.9 MB JPEG about 2 s after the shutter, 0.5 s of it transfer (about 11 MB/s) |
| After almost 4 minutes idle | Camera logged in again by itself. Same speed |
| Receiver off, then on | Photos queued. All four arrived within 4 s of its return, over two connections at once |
| RAW+JPEG | Only the JPEG was sent |
| Commands the camera used | USER, PASS, PWD, PASV, TYPE A, TYPE I, STOR |
| **Trap** | While FTP Function is on, the card listing over USB is off (D1D4 = 0) |
| **Trap** | While shot previews wait to be fetched (D215 not 0), `921F` answers 0x2019, and `9220` answers OK but changes nothing. Fetch previews first and read the list back |

Not tested: the iPhone itself as receiver, a locked phone, longer idle times, Protect Only.

## A Lutty look on the camera

`lutty-cli camera looks bake --look warm --send --slot 16`, then monitored with Log Shooting on.

- Live view showed the look. Compared with the same `.cube` applied to the plain S-Log3 frame, the mean difference was 3.1 of 255 after Rec.709 to sRGB conversion, and 11 without it. The camera sends live view as sRGB JPEGs, as a Mac does when it shows Rec.709 video.
- Live view frames are 1024x680 in photo mode and 1024x576 in movie mode. Frames from before a mode, log or look change still arrive after the setting reads back.
- `camera latest --look warm` over USB made a 1600 px picture from the starred photo in 2.0 s, of which the copy was 0.3 s.

## Consequences for the design

- Because the camera's live view already includes the monitoring look, Lutty must not apply a log look on top of it. Set D03C = 1 (plain S-Log3) while Lutty grades the picture, or show the camera's look as it is.
- Pulling with `923D` in chunks keeps live view moving. One large `1009` blocks the link for 0.8 s.
- The first S-Log3 clip reports **unknown** transfer, primaries and matrix to ffprobe, with a full-range pixel format, while normal clips say bt709.
- Accepting a write proves nothing. Read the value back.

## Not tested

Absolute focus direction, manual drive steps, bursts, bracketing, settings backup, OSD image, unplugging mid-transfer, USB Streaming, HDMI at the same time, sleep and wake, and a packaged Lutty.app.

## Lutty's own wireless setup, by USB

Run with `lutty-cli camera receive` on 2026-12-22, after the hotspot was gone. Confirmed (HW):

- `setup` writes the entry, selects it and switches sending on. The login file is readable by its owner only, and `off` deletes it.
- With no network to join, the camera reports connection state 4 and error 5 (D280) within 12 seconds. The error number stays after sending is switched off.
- While sending is on, `card days` is refused with a message that says why.
- Look slots and the other eight server entries were unchanged afterwards.
- `off` left D199 (clips to send) at Lutty's value instead of the owner's. Fixed, then confirmed: setup run twice and switched off once left every setting as the owner had it.
- After a change to movie mode with log on, both frames `camera live` saved were 1024 × 576, the movie size. The stale photo-mode frame seen earlier did not come back.

## The merged code and the real app, by USB

Run on 2026-12-22 with nobody at the camera. The app was built from `fix/camera-checks` and driven through its accessibility labels.

| Topic | Observed |
|---|---|
| A press soon after the last one | Ignored without a word. In single drive, 0 seconds after letting go failed and 0.25 seconds worked. In continuous Hi+, 0.25 seconds failed on the third press and 0.4 seconds worked. Lutty waits 0.5 |
| Proof that a frame was taken | Only event C206 for that frame. D215 and the card events can still belong to the photo before. C206 comes 0.13 to 0.26 seconds after the press, or 0.4 when the button is held until the camera is ready |
| Autofocus that cannot lock | The camera does not fire, whether or not the half press came first. Manual focus always fires |
| Self-timer | C206 comes after the timer. Until then the drive mode cannot be changed |
| Copies | JPEG 0.2 to 0.3 seconds, RAW 1.1 to 1.2 seconds, in every run. The 29 seconds seen earlier did not return |
| 1,240 pictures on the card | Pick listed them within the 2 to 3 seconds the script waited |
| **macOS permission** | `ptpcamerad` asks for `kTCCServiceSystemPolicyRemovableVolumes` before it hands over the camera, in Remote Shoot too. Until the question is answered it lists no camera to any program, `lutty-cli` included. A program started from a terminal uses that terminal's permission |
| A camera that macOS keeps back | IOKit still shows it as an `IOUSBHostDevice` with `idVendor` and `USB Product Name` |
| Final photo test | 16 of 16 from the command line, and 4 of 4 quick presses in the app, with no extra frames |

Found and fixed: photos lost in quick succession, a self-timer photo reported as failed, `--no-focus` in autofocus, quick presses dropped by the app, Import and Open in Lutty failing when the import folder did not exist, and no hint when macOS keeps the camera back.
