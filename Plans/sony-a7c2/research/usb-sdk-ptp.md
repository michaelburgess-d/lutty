# Sony A7C II (ILCE-7CM2) over USB-C: protocol, SDK, macOS route and opportunities

Research report, 2026-12-22. Camera side only.

## How to read this

Every important claim carries one of these marks.

| Mark | Meaning |
|---|---|
| **HW** | Confirmed on the real ILCE-7CM2, firmware 2.01, attached to this Mac by USB on 2026-12-22. The coordinator ran the commands. I decoded the saved dumps and logs |
| **Confirmed** | Stated by the linked source, for this body unless noted |
| **Sibling** | Verified by the source on another Sony body (named), not yet on this one |
| **Inferred** | My conclusion from the evidence given |
| **Unknown** | Nobody has shown it |

Source keys used in the tables:

| Key | Source |
|---|---|
| SDK | https://support.d-imaging.sony.co.jp/app/sdk/en/index.html |
| SDK-REF | Camera Remote SDK API Reference v2.00.00 mirror, https://github.com/Johnnybyzhang/CrSDK-API-Reference (includes the per-model function list) |
| PTPDOC | https://support.d-imaging.sony.co.jp/app/cameraremotecommand/en/index.html |
| A2G | https://github.com/Knallli/alpha2go `docs/protocol.md` (a6700 fw 2.00, PTP/IP) |
| SLATE | https://github.com/darkgrade/darkgrade `packages/slate` (a6700 and FX2, USB) |
| SHK | https://github.com/shingkai/sony-camera-ptp (names from Sony's PTP 3 reference; a7 III, RX100 IV) |
| CCTL | https://github.com/itsnauman/cameractl (PTP 3 names and enum values; ZV-1M2) |
| SARNAU | https://github.com/sarnau/sony-camera-protocol (a7R V, PTP/IP) |
| SCAM | https://github.com/talayolabs/sonycam (**real a7C II**, fw 1.02, through the SDK) |
| GP2 | https://github.com/gphoto/libgphoto2/blob/master/camlibs/ptp2/library.c |
| HELP | A7C II help guide, `https://helpguide.sony.net/ilc/2360/v1/en/contents/<page>.html` |

These are protocol facts in my own words. No code was copied. libgphoto2 is LGPL, so do not port from it.

---

## 1. Conclusions

1. **Build on raw PTP through ImageCaptureCore. No SDK, no libusb.** The full Sony vendor handshake, property reads and writes, shutter, movie, live view and RAW transfer already work on this body from an unsigned command-line tool with no prompt (HW).
2. **This is Sony "Camera Control PTP 3"**: version 0x012C, 392 properties, 420 with the extended flag, 59 controls, 81 operations (HW). Sony says PTP 2 commands may stop working from 2027 (Confirmed, PTPDOC), so write only the PTP 3 path.
3. **The body can probably hold the user's Lutty look.** It has 16 user LUT slots, accepts 17 or 33 point `.cube` files (Confirmed, HELP `211h_manage_lut`), advertises both upload operations (HW), and the SDK matrix lists LUT import for 7CM2 (Confirmed, SDK-REF). The byte layout is verified on the a6700 (Sibling, A2G). This is the strongest and least common opportunity.
4. **The dial has to be on Movie, or the mode has to be taken over remotely,** before log, base look and LUT import unlock. In the Still position the body reports them all as off (HW).
5. **The current cable runs at USB 2 (480 Mb/s).** 40 to 43 MB/s is already reached (HW). A SuperSpeed cable is needed for 1080p or 4K USB Streaming (Confirmed, HELP) and should speed up ARW and movie transfer.
6. **PC Remote and webcam mode are exclusive** (Confirmed, HELP). "Graded webcam" and "tethered control" are two modes, not one.

---

## 2. Verified transport facts on this body (HW)

| Fact | Value |
|---|---|
| USB ID in PC Remote | 054c:0e8c, interface class 6/1/1. Matches the GP2 entry |
| Link speed as connected | 480 Mb/s |
| Device info | "Sony PTP Extensions", vendor extension 0x11, model ILCE-7CM2, version 2.01, functional mode 0, no standard device properties |
| ImageCaptureCore | Device appears with `ICCameraDeviceCanAcceptPTPCommands`. Session open and "catalog ready" in about 10 ms, because PC Remote exposes no card catalogue |
| Handshake cost | About 20 ms of transactions. Wait 0.1 s for the first 0xC203 before trusting properties |
| 0x9209 full read | 10,675 bytes, 392 entries. With (0, 1): 11,266 bytes, 420 entries |
| Live view | 0x1009 on 0xFFFFC002: 1024x680 JPEG, 32 to 63 KB, about 7 ms per frame. No new frame gives response 0x200F |
| Half press to focus event | About 0.12 s in that light, FE 85mm F1.8 |
| Release to small JPEG offered | About 0.2 s (1616x1080, 221 KB) |
| Release to full JPEG on the Mac | About 0.55 s after release up, 0.65 s after release down (4.4 MB) |
| Release to ARW on the Mac | Offered 0.5 s after release down, 34.6 MB received at 1.3 s, its JPEG at 1.5 s |
| Transfer rate | 40.2 to 43.3 MB/s over USB 2 |
| Order in RAW+JPEG | **ARW first, then JPEG** (some other bodies are reported the other way round) |

### Pending-image rule

0xD215 goes 0, then 0x0001 (processing), then 0x8001 (ready). Event 0xC201 with 0xFFFFC001 arrives at the same time. **Never touch 0xFFFFC001 before bit 15 is set.** INDIGO, SHK and others report firmware hangs when it is read early (https://github.com/indigo-astronomy/indigo). Always send 0x1008 before each 0x1009.

### An important flag for writes

Codes 0xE000 to 0xEFFF only appear when 0x9209 is called with (0, 1). SLATE, CCTL and SARNAU all send a second parameter of **1** on 0x9205 and 0x9207 for bodies whose vendor code version is 310 or higher. Use:

- `0x9205 [code, 1]` + value
- `0x9207 [code, 1]` + value

The one-parameter form is proven for D-codes (HW). **For E000, E001 and E042 the second parameter is probably required** (Inferred). The body accepts invalid or ignored writes with OK, so always re-read.

---

## 3. Browsing and pulling card contents in remote mode

This answers coordinator question (a). None of these four operations locks the camera UI, and none needs 0x9212.

**Status on this body:** operations 0x923B, 0x923C, 0x923D and 0x923E are advertised, and 0xD1D4 (contents list enable, slot 1) reads 1 in plain remote mode (HW). Behaviour is Sibling: A2G on the a6700, SARNAU on the a7R V. The a7R V answered 0xA106 when connected as a phone remote, so 0xD1D4 = 1 is the encouraging sign here.

### 3.1 Request order

| Step | Operation and parameters | Data phase | Result |
|---|---|---|---|
| 0 | Read 0xD1D4 and 0xE0D9 from 0x9209 (0, 1) | in | Continue only if 0xD1D4 = 1 and 0xD197 = 1 (card idle) |
| 1 | **0x923B** `[slot = 1]` | in | u32 n, then n x u64 capture dates in ms, camera local time. n = 0 means empty |
| 2 | **0x923C** `[timeLow, timeHigh, limit = 100, slot = 1, timeType = 0]` | in | Contents created at or after the time. timeType 0 = UTC, 1 = local time |
| 3 | **0x923E** `[contentID, slot<<24 \| fileID, 1 or 2]` | in | Bare image file: 1 thumbnail, 2 screennail |
| 4 | **0x923D** `[contentID, slot<<24 \| fileID, offsetLow, offsetHigh, size \| last<<31]` | in | File bytes |

Notes:

- **Send 0x923B first.** If it says 0, do not send 0x923C. On the a6700 an empty slot leaves 0x923C unanswered until timeout (A2G). Guessed 0x923C parameters crashed that body (A2G).
- **Slot 2 does not exist here.** Always use 1.
- **To fetch only the newest file,** pass a time close to now. Start from a value from 0x923B with timeType 1, or from (0xE0D9 minus a few minutes) with timeType 0. 0xE0D9 is the list update time in ms and moved on each shot (HW).
- **Paging:** if 100 come back, use the last content's created UTC as the next time, and drop duplicates by content ID.
- **0x923D chunk:** Sony's app uses at most 3 MiB (SARNAU) and A2G uses 4 MiB. Start at 3 MiB (0x300000). Set bit 31 only on the chunk that reaches the end of the file.
- Setting 0x10000 in parameter 2 of 0x923D asks for a size reply instead of data (SARNAU, from the app). Not needed, since the list gives the size.
- 0x923D returns a timestamp in the response parameters, not a length. Count the data bytes.
- Errors: 0x2005 or 0xA106 mean "not now" (menu or playback open, card writing). Do not loop on them.

### 3.2 Worked example: fetch the movie just recorded

1. `0x923B [1]`. Take the last u64 as `T`.
2. `0x923C [T & 0xFFFFFFFF, T >> 32, 100, 1, 1]`. If the list lacks the clip, repeat once with `[0, 0, 100, 1, 0]`.
3. Find the content whose file has format 0xB982 and a path like `A:/PRIVATE/M4ROOT/CLIP/C0001.MP4`. Note `contentID`, `fileID`, `size`. The clip may also list an XML sidecar (0xBA82).
4. `0x923E [contentID, 0x01000000 | fileID, 1]` for a poster frame.
5. For each 3 MiB: `0x923D [contentID, 0x01000000 | fileID, offLow, offHigh, 0x00300000]`, and for the last one `remaining | 0x80000000`.
6. Check the total against `size` and that bytes 4 to 7 are `ftyp`.

At about 40 MB/s a 10 second 50 Mb/s HD clip (roughly 63 MB) should take about 1.6 s on the current cable (Inferred).

### 3.3 0x923C reply layout

Little-endian, packed. SLATE and SARNAU agree on every field. SARNAU parsed real replies to the last byte.

| Field | Type |
|---|---|
| version (100) | u16, then 2 bytes padding |
| list time | u64 ms |
| physical media ID | 64 bytes ASCII. **Contains the card serial: do not log** |
| database ID | 64 bytes |
| slot | u32 |
| content count (offset 0x90) | u32 |

Each content:

| Field | Type |
|---|---|
| content type (1 still, 4 clip, 8 XD style, 16 PX style, **0 = deleted filler, skip**) | u32 |
| content ID | u32 |
| directory number, file number, group type, group ID | 4 x u32 |
| representative | u32 |
| created UTC, modified UTC, created local, modified local | 4 x u64 ms |
| rating | i32 |
| protected, dummy | 2 x u32 |
| shot mark count, then one byte each | u32 + n |
| file count, then the files | u32 |

Each file:

| Field | Type |
|---|---|
| file ID | u16, then 2 bytes padding |
| path length including NUL, then UTF-8 path | u32 + n |
| format: 0x3801 JPEG, 0xB101 ARW, 0xB110 HEIF, 0xB982 MP4, 0xBA82 XML, 0x3008 WAV | u32 |
| size | u64 |
| UMID (contains the camera MAC: do not log) | 32 bytes |
| has image: if not 0, width and height | u32, then 2 x u32 |
| has video: if not 0, **19 x u32** | u32, then 76 bytes |
| has audio: if not 0, 4 x u32 | u32, then 16 bytes |

The 19 video words in order (SLATE): start timecode, end timecode, codec, proxy status, GOP structure, width, height, aspect, colour format, bit depth, frame rate x 1000, scan type, bitrate in Mb/s, frame-count field, profile, level, three RDD18 fields. The last six are lightly evidenced.

### 3.4 Fallback: contents transfer mode

Use this only if section 3.1 is refused. SCAM pulled a 34 MB ARW from a real a7C II this way through the SDK (Confirmed), but it stops shooting and costs about 15 s of mode switching.

1. `0x9212 [2, 1, 0]`. The body shows an importing screen and sends 0xC203 and 0x4004.
2. `0x1004` storage IDs, then `0x1007 [storage, 0, 0]`. **Get handles before any 0x1008**, or the a6700 closes the connection.
3. `0x1008 [handle]`, then `0x9211 [handle, offLow, offHigh, maxBytes]`. The data container may carry code 0x101B. Response parameter 1 is the byte count.
4. `0x9212 [2, 0, 1]` to leave.

### 3.5 The 0x98xx group

These are the standard MTP object property operations. They need object handles, so they only help in transfer mode.

| Op | Meaning | Evidence |
|---|---|---|
| 0x9801 `[format]` | Supported object properties | Works in remote mode (Sibling, A2G) |
| 0x9802, 0x9803 | Property description, value | Listed but refused on the a6700 |
| 0x9805 `[handle, 0, 0xFFFFFFFF, 0, 0]` | Property list | Transfer mode only |

**Do not build on 0x98xx.** The 0x923x group gives more, faster, without locking the camera.

### 3.6 Related operations

| Op | Purpose | Changes state |
|---|---|---|
| 0x9250 `[contentID, slot]` | **Deletes the content from the card.** SDK lists delete for 7CM2 since v2.00 | Yes, destructive |
| 0x923F, 0x9240 | List or cancel a selection made on the camera | Not tested by anyone |
| 0x9243, 0x9244 | Movie playback on the camera | Refused with 0xA106 on the a6700 |
| Event 0xC234 `[slot, kind, x]` | Contents list changed. (1, 1, 0) after each recording or photo (HW), (1, 2, 0) after a delete (A2G). So kind 1 = added, 2 = removed (Inferred) | |

**Best design:** listen for 0xC234 with kind 1, then run 0x923C from the last known time. That finds every shot, including those taken with the camera's own button, with full paths.

---

## 4. Uploading a LUT or settings to this body

This answers coordinator question (c). **Yes for both, very likely.** 0x921A, 0x921B, 0x100D, 0x9229, 0x9234 and 0x9252 are all advertised, and 0xD057 and 0xD059 (upload dataset version and base look import version) both read 0x64 (HW). The layouts below use version 0x64 = 100, which matches.

### 4.1 LUT upload (Sibling: verified by A2G on the a6700)

**Preconditions:** Movie mode (section 5.2), card inserted, and **0xD08B reads 1**. In the Still position it reads 0 and off (HW).

`0x921A [0x00020001]`, data out:

| Offset | Type | Value |
|---|---|---|
| 0 | u32 | 100 (0x64) |
| 4 | u32 | 0x18, offset of the name |
| 8 | u32 | name length N including the NUL |
| 12 | u32 | 0x18 + N, offset of the file |
| 16 | u32 | file size |
| 20 | u32 | 0 |
| 24 | N bytes | ASCII name, for example `LUTTY_01.cube` + NUL |
| 24+N | bytes | the `.cube` text |

Then `0x921B [0x00020000]`, data out of 6 bytes: u32 100, u16 slot (1 to 16).

Example for slot 16: `64 00 00 00 10 00`.

Result: event **0xC214** `[result, 0x00020000]`, 1 = OK, 4 = busy (wrong mode). Then read `0x9215 [3]`: the slot's string becomes `User16:<file name>`.

File limits:

| Rule | Source |
|---|---|
| 17 or 33 point 3D `.cube` | HELP `211h_manage_lut` |
| Name up to 63 single-byte characters including `.cube`, not starting with a dot | HELP, SDK-REF |
| Under 3 MB | SDK-REF |
| Keep the whole dataset under 2,097,140 bytes. 0xD0C1, "maximum number of bytes", reads 0x1FFFF4 | HW value, Inferred use |

A 33 point cube with 6 decimals is about 1 MB, so it fits.

**Input space matters.** The slot has an input setting of its own (0xD0C9): the cube must be authored for S-Gamut3.Cine/S-Log3 or S-Gamut3/S-Log3 in, display Rec.709 out.

**Replacing a slot:** import overwrites. 0xD0C7 "Delete UserBaseLook" takes 1 to 16, **and 0xFFFF deletes all 16**. Never offer 0xFFFF. Check that a slot reads `(No Import)` before using it, or ask the user.

### 4.2 Using the LUT

| Goal | Write |
|---|---|
| Slot input = S-Gamut3.Cine/S-Log3 | 0xD0C8 = slot, then 0xD0C9 = 2 |
| Exposure offset for the look | 0xD0CA (see enum table) |
| Monitor through the look while shooting log | 0xD03C = 0x0100 + slot |
| Bake the look into the recording or JPEG | 0xD0CC = slot, then 0xD23F = 0x41 (PP LUT1) |
| Travel with the clip | 0xD196 = 2. Locked off with SD and SDHC cards, so an SDXC card is needed (HELP `211h_log_shoot_setting`) |

0xD0CC is writable even in the Still position (HW), but 0xD23F does not offer 0x41 to 0x44 there. SDK-REF says the PP LUT choice is movie only.

### 4.3 Settings file

| Step | Command | Evidence |
|---|---|---|
| Back up | `0x1008 [0xFFFFC004]`, then `0x1009 [0xFFFFC004]`. About 160 KB, starting `SONY1ILCE-...` | Sibling, A2G |
| Check allowed | 0xD271 (save) and 0xD272 (read) must be 1. Both were 1 at rest (HW) | |
| Restore | `0x100D [0xFFFFC004]` with the file as data. Event 0xC209, 1 = OK | Sibling, A2G |

SCAM did the same on a real a7C II through the SDK (Confirmed): still mode only, the camera **reboots** after a restore for 30 to 60 s, and asks for the USB mode again unless it is pinned. Treat the backup as private data because it may hold network settings.

---

## 5. Property reference

This answers coordinator question (b). Names come from SHK and CCTL, which follow Sony's PTP 3 reference. Allowed values marked HW were read from this body. The full 420-entry table is in Appendix A.

### 5.1 Log and gamut

| Code | Type | Name | Values |
|---|---|---|---|
| **0xE000** | u16 | Movie shooting mode, the "Log Shooting" menu item | 1 = off, **0x0501 = Flexible ISO (S-Log3 on)**. This body reports only these two (HW). Others exist: 0x0101 SDR, 0x0201 HDR, 0x0301 Cine EI, 0x0302 Cine EI Quick |
| **0xE001** | u8 | Log colour gamut | **1 = S-Gamut3.Cine, 2 = S-Gamut3** |
| 0xD0E1 | u16 | Picture profile gamma | 1 Movie, 2 Still, 3 S-Cinetone, 0x101 to 0x104 Cine1 to 4, 0x201 ITU709, 0x202 ITU709 (800%), 0x302 S-Log2, **0x303 S-Log3**, 0x401 HLG, 0x402 to 0x404 HLG1 to 3 |
| 0xD0E9 | u16 | Picture profile colour mode | 1 Movie, 2 Still, 3 S-Cinetone, 4 Cinema, 5 Pro, 6 ITU709 Matrix, 7 B&W, **8 S-Gamut3.Cine, 9 S-Gamut3**, 0xA BT.2020, 0xB 709, 0xC S-Gamut |
| 0xD1FE | u8 | Gamma display assist | 1 off, 2 on |
| 0xD1FF | u16 | Assist type | 1 auto, 0x303 S-Log3 to 709(800%), 0x401 HLG BT.2020, 0x402 HLG 709 |

SCAM reports that this body, on firmware 1.02, **refused log shooting through the SDK**. Firmware 2.01 now reports a two-value list for 0xE000. Whether it can be set is experiment 3.

### 5.2 Exposure mode, 0x500E (u32), and taking over the dial

| Mode | Photo | Movie | S&Q | Interval movie |
|---|---|---|---|---|
| Auto | 0x00048000 | 0x00078054 | 0x0009805D | 0x000C8097 |
| P | 0x00010002 | 0x00078050 | 0x00098059 | 0x000C8093 |
| A | 0x00020003 | 0x00078051 | 0x0009805A | 0x000C8094 |
| S | 0x00030004 | 0x00078052 | 0x0009805B | 0x000C8095 |
| M | 0x00000001 | 0x00078053 | 0x0009805C | 0x000C8096 |

All of these are in this body's reportable list (HW). It is display-only while the dial has priority. **Set 0xD25A = 1 first**, then write 0x500E. SCAM switches modes this way on a real a7C II, including movie modes (Confirmed through the SDK). It returns to the dial when the session closes (HW for 0xD25A).

### 5.3 Base look, user LUT and picture profile

| Code | Type | Name | Values |
|---|---|---|---|
| 0xD03C | u16 | Base look for log monitoring | 1 S-Log3, 2 s709, 3 709(800%), 0x101 to 0x110 User1 to User16. Current 2 (HW). Label order from A2G and HELP |
| 0xD08B | u8 | Base look import allowed | 0 no, 1 yes |
| 0xD0C7 | u16 | Delete user base look | 1 to 16, **0xFFFF = all** (HW list) |
| 0xD0C8 | u16 | User base look to edit | 1 to 16 (HW list) |
| 0xD0C9 | u8 | Its input space | **1 = S-Gamut3/S-Log3, 2 = S-Gamut3.Cine/S-Log3.** The order is the reverse of 0xE001 |
| 0xD0CA | u16 | Its AE offset | 0, 0x0103, 0x0203, 0x0101, 0x0403, 0x0503, 0x0201 (HW list) = 0, 1/3, 2/3, 1, 4/3, 5/3, 2 EV. High byte is the numerator, low byte the denominator (Inferred, matches the help guide's seven choices) |
| 0xD0CC | u16 | User base look placed in the PP LUT | 1 to 16 |
| 0xD196 | u8 | Embed LUT file | 1 off, 2 on |
| 0xD23F | u8 | Picture profile | 0 off, 1 to 0xB = PP1 to PP11, 0x41 to 0x44 = PP LUT1 to 4. In the Still position this body offers 0 to 6, 0xA and 0xB, and **not PP7 to PP9** (HW) |
| 0xD0E0 to 0xD0F8 | mixed | Profile parameters | Off until a profile is active (HW). Ranges in Appendix A |
| 0xD0FA | u16 | Creative Look | 1 ST, 2 PT, 3 NT, 4 VV, 5 VV2, 6 FL, 7 IN, 8 SH, 9 BW, 0xA SE, 0x101 to 0x106 custom 1 to 6 |
| 0xD0FB to 0xD102 | i8 | Look contrast, highlights, shadows, fade, saturation, sharpness, range, clarity | Writable now (HW) |
| 0xD04D | u8 | Monitor LUT, all lines | 1 off, 2 on. Currently 2 (HW). Likely the "Display LUT" menu item (Inferred) |

### 5.4 Focus, touch and manual drive

| Code | Kind, type | Meaning |
|---|---|---|
| 0x500A | prop u16 | 1 MF, 2 AF-S, 0x8004 AF-C, 0x8005 AF-A, 0x8006 DMF |
| 0xD22C | prop u16 | 1 wide, 2 zone, 3 centre, 0x101 spot S, 0x102 M, 0x103 L, 0x104 expand. 0x201 to 0x207 are the tracking versions, reportable but not settable in AF-A (HW) |
| 0xD213 | prop u8 | 1 unlocked, 2 AF-S locked, 3 AF-S failed, 5 AF-C tracking, 6 AF-C focused, 7 AF-C failed. The body in AF-A went 2, then 6, then 1 (HW) |
| **0xD2DC** | control u32 | **Move the AF area:** `x<<16 \| y`, x 0 to 639, y 0 to 479, top left origin. Needs a zone or spot area |
| **0xD2E4** | control u32 | **Remote touch at a point,** same packing. Works while 0xD284 = 1 (it is 1, HW). The result follows 0xD283 |
| 0xD2E5 | control u16 | Cancel touch: 2 then 1. Works while 0xD285 = 1 |
| 0xD283 | prop u8 | Touch function: 1 off, 2 shutter, 3 focus, 4 tracking, 5 AE, 8 focus + AE, 9 focus without AE, 0xA tracking + AE, 0xB tracking without AE. This body offers 9, 8, 0xB, 0xA, 5, 1. Current 9 (HW) |
| **0xD2D1** | control i16 | **Relative focus drive:** -7 to 7, not 0. Positive is far, larger is a bigger step. Needs MF or DMF and 0xD235 = 1 |
| **0xE042** | prop u16 | **Absolute focus target,** 0 to 0xFFFF, step 1. Writable at rest, disabled while half pressed (HW) |
| **0xE043** | prop u16 | Current focus position. Read 0x5C21 with this lens (HW) |
| 0xD004 | prop u32 | Focal distance. Read 0x7D0 = 2000, so millimetres (Inferred) |
| 0xD19C | prop u8 | 1 not driving, 2 driving |
| 0xF002 | control u16 | Cancel an absolute move |
| 0xD2E9, 0xD2EA | control u8 | Save or load zoom and focus position, slot 0 to 4 |
| 0xD157, 0xD158 | prop | Subject recognition 1 off, 2 on. Target 1 person, 2 animal + bird, 3 animal, 4 bird, 5 insect, 6 car or train, 7 plane, 0xFFFF auto |
| 0xD179, 0xD17A | prop u8 | Release priority in AF-S and AF-C: 1 AF, 2 release, 3 balanced |

**Direction conflict:** SLATE reads 0 as the far end of 0xE043. SCAM, on a real a7C II, says lower values are nearer. Experiment 4 settles it. Do not hard-code it.

To convert a click in the live view to touch coordinates, use `x = u * 639`, `y = v * 479` with u and v as fractions of the picture. The axes are normalised separately, so the 3:2 shape does not matter.

### 5.5 Live view

| Code | Type | Meaning |
|---|---|---|
| 0xD221 | u8 | 0 off, 1 available, 2 not supported |
| 0xD26A | u8 | 1 low, 2 high. High gives 1024x680 here (HW). Low is 640 wide per SDK-REF |
| 0xD231 | u8 | Display effect: 1 = setting effect on, 2 = off. Decides whether white balance, look and exposure show in the picture |
| 0xD313 | control u16 | Live view enable, needed only in the combined transfer mode |
| 0xD207 | u8 | OSD image mode, 0 or 1. Writable here (HW), although the SDK v2.00 list says 7CM2 has no OSD image |

Frame dataset from 0x1009 on 0xFFFFC002 (HW):

| Offset | Type | Value on this body |
|---|---|---|
| 0 | u32 | JPEG offset, 1012 |
| 4 | u32 | JPEG size, 32,000 to 63,360, padded to a multiple of 128 |
| 8 | u32 | focal frame offset, 500 |
| 12 | u32 | focal frame size, 512 |
| 16 to 499 | | zero |

The real JPEG end marker sits up to 128 bytes before the padded end. ImageIO should cope. Trim if a decoder complains.

### 5.6 Focal frame block

Decoded fully from this body, with no leftover data (HW).

| Offset | Type | Meaning |
|---|---|---|
| 0 | u16 | version, 104 |
| 16 | u32 | level state, 2 = valid |
| 24 | i32 | level x. Changed from -13 to -7 between frames |
| 28 | i32 | level y. 4, then 8 |
| 32 | i32 | level z, 32767 = no value |
| 48 | u16 | number of 24-byte reserved entries that follow the header, 0 here |
| 56 | group | focus frames |
| next | group | face frames |
| next | group | tracking frames |

Group: u32 x denominator (655360), u32 y denominator (491520), u16 count, padding to 16 bytes, then `count` x 24 bytes:

| Offset | Type | Meaning |
|---|---|---|
| 0 | u16 | frame type |
| 2 | u16 | state, 2 = focused |
| 4 | u8 | priority, smaller is more important. In face frames the byte at 4 is selection and 5 is priority |
| 8 | u32 | centre x |
| 12 | u32 | centre y |
| 16 | u32 | **height** |
| 20 | u32 | **width** |

With the shutter half pressed, this body returned four focused frames, a 2 x 2 grid. The first was at centre (0.275, 0.500), size 0.022 x 0.029. Level units are Unknown.

### 5.7 Movie

| Code | Values |
|---|---|
| 0xD21D | 0 idle, 1 recording, 2 failed, 3 waiting for interval |
| 0xD241 format | 8 XAVC S 4K, 9 XAVC S HD, 0xB XAVC HS 4K, 0xE XAVC S-I 4K, 0xF XAVC S-I HD. All five offered (HW). Current 9 |
| 0xD242 setting | For XAVC S HD: 0x3D 50M 4:2:2 10-bit, 0x3F 50M 4:2:0 8-bit (current), 0x42 25M 4:2:0 8-bit. The list changes with the format |
| 0xD286 frame rate | 2 = 100p, 4 = 50p (current), 6 = 25p here. The body is set to PAL. In NTSC expect 1 = 120p, 3 = 60p, 5 = 30p, 7 = 24p |
| 0xD261 | recorded seconds (HW, named by observation) |
| 0xD24A | remaining seconds, valid only while recording or in movie mode |
| 0xD197 | card writing: 1 idle, 2 writing (HW) |
| 0xD251 | overheating 0 none, 1 warning, 2 hot |

For log work the test clip settings were 8-bit. Set 0xD242 to a 10-bit value before any S-Log3 recording.

### 5.8 Stills, saving and exposure

| Code | Values |
|---|---|
| 0xD222 u16 | 1 host only, 0x10 card, 0x11 both (current, HW) |
| 0xD253 | 1 RAW, 2 RAW+JPEG, 3 JPEG. With HEIF selected by 0xD287 the list becomes 1, 4, 5 |
| 0xD268 | 1 original, 2 small |
| 0xD269 | 1 RAW and JPEG, 2 JPEG only, 3 RAW only. Only active when 0xD253 = 2 (HW) |
| 0xD288 | 1 compressed (current), 2 lossless L, 3 M, 4 S, 5 uncompressed |
| 0xD20D u32 | shutter `num<<16 \| den`. 0x00010064 is 1/100. 0 is bulb |
| 0x5007 u16 | f-number x 100 |
| 0xD21E u32 | bits 0 to 23 ISO, 0xFFFFFF auto, high nibble 1 = extended range |
| 0xD023 u32 | ISO actually in use. Valid while half pressed (HW) |
| 0xD1B5 i16 | metered manual level, EV x 1000 (range -8000 to 8000 here). Off outside manual |
| 0x5010 i16 | exposure compensation x 1000, thirds |
| 0xD210, 0xD21C u8 | white balance shift G-M and A-B, 0xC0 is centre |
| 0xD20F u16 | colour temperature 2500 to 9900 K, step 100, needs 0x5005 = 0x8012 |

Drive modes, 0x5013 (u32), all offered here (HW):

| Value | Mode |
|---|---|
| 1 | single |
| 0x00018010, 0x00010002, 0x00018015, 0x00018012 | continuous Hi+, Hi, Mid, Lo (current) |
| 0x00038003, 38004, 38005 | self timer 5, 10, 2 s |
| 0x0004C2xx, 0x000483xx to 489xx | continuous exposure bracket |
| 0x0005C2xx, 0x000583xx to 589xx | single exposure bracket. 0x00058310 is 1 EV x 3, 0x00058510 is 1 EV x 5, 0x00058320 is 2 EV x 3 |
| 0x000A8040 | **focus bracket** |

Focus bracket: 0xD2A1 shots 2 to 299, 0xD2A2 step width 1 to 10, 0xD167 order, 0xD168 exposure lock, 0xD169 interval, 0xD1A6 save folder, 0xD0AB running status (HW ranges).

### 5.9 Events

| Code | Name | Parameters seen |
|---|---|---|
| 0xC201, 0xC202 | object added, removed | 0xFFFFC001 (HW) |
| 0xC203 | property changed | 0xFFFFFFFF, does not say which (HW) |
| 0xC206 | captured | none, 0.10 s after release (HW). The best "shutter fired" signal |
| 0xC209 | settings restore result | 1 OK |
| 0xC20F | display string list changed | list type |
| 0xC214 | upload result | result, kind |
| 0xC218 | focus position result | result |
| 0xC223 | AF status | same values as 0xD213 (HW) |
| 0xC224 | movie operation result | (1, 0, 0) at start and at stop (HW) |
| 0xC225 | preset list changed, old form | (0, 0x10001, 0) and (0, 3, 0) after stopping a movie (HW). Ignore |
| 0xC228 | caution shown on the camera | |
| 0xC234 | contents list changed | slot, kind |
| 0xC240 | delete result | |

Events arrive through ICC as whole containers, length first. Debounce 0xC203 and then read 0x9209 (1, 1) for changes only.

### 5.10 Dataset layouts

**0x9202 reply (HW, 912 bytes):** u16 version, u32 n, n x u16 properties, u32 m, m x u16 controls.

**0x9209 reply (HW, parsed to the last byte):** u64 count, then entries of u16 code, u16 type, u8 writable, u8 enabled (0 off, 1 on, 2 display only), default, current, u8 form. Form 1 adds min, max, step. Form 2 adds u16 n + n settable values, then u16 m + m reportable values. Types 1 to 8 are i8, u8, i16, u16, i32, u32, i64, u64. 0xFFFF is a PTP string (u8 character count, UTF-16LE).

- This body's lists of settable values are honest: they shrink with mode. Build the UI from them.
- `enabled` flickers to 2 for about 0.3 to 1 s around a shot (HW). Do not redraw controls on every flicker.

**0x9215 [type, 0 = all]:** u32 8, u32 payload size, u32 list count, then for each list u32 type, u16 datatype, u16 n, and n x (value, u16 length, UTF-8 text). Type 3 is base looks (Sibling, A2G). It gives the camera's own labels, so it can replace most hard-coded tables.

---

## 6. Sony Camera Remote SDK

| Question | Answer |
|---|---|
| Version | 2.02.00, 2026-06-10 (Confirmed, SDK) |
| 7CM2 support | Since 1.10.00, 2023-09-13 (Confirmed). USB remote, contents transfer and remote transfer |
| macOS | 14.1, 15.1 and 26.0 onwards. Universal binary since 1.08 |
| Coverage | 383 functions for 7CM2 in the v2.00 list, including absolute focus, focus bracket, LUT import, user base look, remote transfer list, settings file (Confirmed, SDK-REF) |
| Not for 7CM2 | OSD image, peaking and zebra control, monitoring stream, wired LAN, log mode for stills |
| Access | Free, but a regional application and licence acceptance are required |
| Shape | C++ dylib `libCr_Core` plus a `CrAdapter` plug-in folder, callbacks, polled live view |
| Licence | https://support.d-imaging.sony.co.jp/app/sdk/licenseagreement_d/en.html |

**Licence points that matter:** binaries may ship only inside an application "in an inseparable way". No separate redistribution. The app must tell users, and get their consent, that a remotely controlled camera falls outside the manufacturer's warranty (with some country exceptions). No implied Sony endorsement. Indemnity to Sony. Sony can terminate, with copies destroyed in two weeks.

**Verdict:** do not bundle it, and do not put it in a public repository. Since raw PTP already works, the SDK is not needed. If ever wanted, the only clean form is a separate helper that the user points at their own downloaded copy. Whether the "inseparable" clause allows even that is a legal question I cannot settle.

**Sony's official PTP documents** (PTPDOC, v2.02.00) cover this body over USB, but the site limits them to corporate customers, not individuals. I did not request them. I used public work that cites them.

---

## 7. macOS access

### Recommendation

Bet on **ImageCaptureCore pass-through**, behind one small transport protocol with `transact(op, params, dataOut)` and an event stream.

| Route | For | Against |
|---|---|---|
| **ImageCaptureCore** | Works on this body today, both data directions, no prompt, no fight with `ptpcamerad` (HW). INDIGO ships a Sony driver on it | Little control over timeouts. Behaviour differs by brand |
| IOUSBHost or libusb | Full control, longer timeouts, any chunk size | `ptpcamerad` claims the interface and respawns. Projects kill it repeatedly. Possible accessory prompt |
| Camera Remote SDK | Official, wide coverage | Licence, third-party dylib, the same `ptpcamerad` fight |

### Implementation notes

- The command argument is the full request container: u32 length, u16 1, u16 op, u32 transaction ID, then parameters. `outData` is the bare value with no header (HW).
- ICC opens the PTP session. Do not send 0x1002 or 0x9210. This means the session is always plain remote mode. SLATE uses 0x9210 mode 2 for the contents list, but A2G reads it in plain mode.
- **Serialise.** One command in flight, one owner queue. Property reads take about 10 to 30 ms, live view 7 ms, so interleave them and drop frames when behind.
- A 35 MB ARW in one 0x1009 blocks the link for 0.8 s, so live view freezes. Reading card files with 0x923D in 3 MiB chunks (about 75 ms each on USB 2) keeps live view moving.
- Add your own watchdog. INDIGO uses 10 s, and 30 s for the first live view frame. After a timeout, close and reopen the ICC session.
- A hardened, notarised or sandboxed build behaves differently from the test tool. A sandbox needs `com.apple.security.device.usb`. One vendor reports a Files and Folders prompt for removable volumes on macOS 15 and later (source: https://github.com/pdcgomes/redlamp research notes). Neither has been checked with Lutty's own bundle: Unknown.
- Apple's forum thread https://developer.apple.com/forums/thread/798202 reports an a7 III failing on commands with data-out through ICC. I only saw the search snippet, because the site blocks automated reads. This body does not show that problem (HW).
- Only one app can hold the camera well. Detect "camera already in use" and tell the user to close Image Capture, Photos, Lightroom, Imaging Edge and similar.

---

## 8. USB modes

Menu path: MENU, Setup, USB, **USB Connection Mode** (Confirmed, HELP `0601_usb_connection`).

| Mode | Mac sees | Good for | Limits |
|---|---|---|---|
| **PC Remote** | PTP, 054c:0e8c | Control, live view, capture, card pull | Not a disk, not a webcam |
| **USB Streaming** | UVC video + UAC audio | Clean picture to any app | No PTP control, no playback, no network functions, movie mode forced, **Picture Profile disabled** |
| MTP | Media device | Card import | No camera control |
| Mass Storage | Disk | Card import through Finder | No camera control |
| Sel. When Connect | Asks each time | | Needs a tap on the camera at every connect |

Ask the user to pin **PC Remote** for tethering.

### USB Streaming details (Confirmed, HELP `211h_usb_streaming`)

| Item | Value |
|---|---|
| 4K 2160p | 30, 25, 15, 12.5 p |
| 1080p | 60, 50, 30, 25 p |
| 720p | 30, 25 p, MJPEG only |
| Video format | MJPEG or YUV420 |
| Audio | PCM 48 kHz, 16-bit, stereo |
| Cable | 4K and 1080p need SuperSpeed 5 Gb/s. **On USB 2 the output silently drops to 720p** |
| Record to card while streaming | Yes: Network, Streaming, USB Streaming, Movie Rec During Streaming, Enable |
| Changing settings mid-stream | Resolution, file format or auto framing changes may pause the stream |
| Heat | Sony warns that streaming time may be shortened |

Because Picture Profile is off, **the UVC picture is display-referred, not S-Log3**. Lutty's look must be applied as a Rec.709 look. Whether the separate Log Shooting mode also passes through UVC is Unknown.

**Combination worth testing:** HDMI into a capture device for full-quality picture, plus PC Remote over USB for control. The body keeps its HDMI settings live in PC Remote (0xD180 to 0xD187, HW). The combination itself is Unknown.

### Power

USB Power Supply (0xD150, currently 2 = on, HW) feeds the body while it shoots, but **does not charge the battery, and the body will not start without one** (Confirmed, HELP `0601B_usb_power_supply`). One project saw bodies renegotiate power mid-session and turns it off for long tethers. For all-day use, watch 0xD218 (58% during the tests). Raise Auto Power OFF Temp. to High on a tripod.

### Firmware

2.01 (2025-11-11) is the installed version. Release summaries say it fixes a failure to start after power-off during a USB streaming connection (Sony page https://support.d-imaging.sony.co.jp/www/cscs/firm/?mdl=ILCE-7CM2, read through a search summary). Sony warns that absolute focus values saved before 2.00 must be measured again (Confirmed, SDK).

---

## 9. What to build, ranked

Value and feasibility out of 5. Order is value x feasibility, weighted to what others do not offer.

| # | Idea | V | F | Why it changes the work | Main risk |
|---|---|---|---|---|---|
| 1 | **Look round trip.** Grade a frame in Lutty, press "Send to camera", the look sits in a user slot and shows on the camera's monitor in log. Clips carry it back | 5 | 4 | Shot and grade share one look from the first take. No card shuffling | LUT upload unproven here. Movie mode needed. One 3D cube cannot hold local or spatial edits |
| 2 | **Tethered stills that arrive graded.** Small JPEG first (0.2 s), graded at once, ARW swapped in behind it | 5 | 5 | The client sees the finished look, not a flat preview | All parts proven. The small JPEG has the camera's own look baked in, so match it before the swap |
| 3 | **Live view through the edit.** 1024x680 with the current look, scopes, false colour, peaking, and click to focus | 5 | 4 | A graded, measured director's monitor | JPEG 8-bit, so banding if the source is log. Peaking is only as good as 1024 pixels |
| 4 | **Match a reference frame.** Overlay an existing timeline shot on live view. The app proposes ISO, shutter, white balance and framing until they match | 5 | 4 | Pickups that cut together. Only an editor can offer this | Lighting is still the user's job |
| 5 | **Card browser without leaving remote mode.** Thumbnails, ratings, pull only selects, proxies first, straight into the timeline | 4 | 4 | Takes are in the edit seconds after "cut" | Contents list unproven here |
| 6 | **Closed-loop ETTR and smart bracketing.** Read the histogram, choose the bracket the scene needs, stop when both ends are covered | 4 | 4 | Fewer frames, no blown highlights | Live view is display-referred. Confirm with the ARW, not the preview |
| 7 | **Focus stack with real steps.** Pick near and far by clicking. The app plans the steps from the lens position and merges | 4 | 3 | Repeatable macro and product work | Position is per lens and drifts. The built-in focus bracket is a safe fallback |
| 8 | **Shot recipes.** Store every camera setting with a project or take, and restore later | 4 | 4 | Continuity across days | Use property writes. The settings file restore reboots the camera |
| 9 | **Stop motion.** Onion skin, locked exposure and white balance, straight to the timeline | 3 | 5 | Complete tool with little new code | Shutter wear, power |
| 10 | **Camera as scanner.** Fixed distance, flat field, colour chart, negative conversion | 3 | 4 | Film and document digitising | Needs a flat field and calibration in the app |
| 11 | **Graded webcam** | 3 | 3 | Clean 4K into calls | Needs the other USB mode, a SuperSpeed cable and a virtual camera |
| 12 | **Remote menu control** through 0xD309 and the OSD image | 2 | 3 | Reach any menu item from the Mac | Fragile. The SDK list says unsupported |

**Do first:** 2 and 3 together, since every part is proven on hardware. Then 5, then 1.

### Suggested still path (Inferred from HW timings)

1. Set 0xD222 = 0x11, 0xD253 = 2, 0xD268 = 2, 0xD269 = 2.
2. On 0xC206 show "captured".
3. Pull the 221 KB JPEG, apply the look and show it. Target: under 0.6 s from release.
4. On 0xC234 kind 1, list the new content and pull the ARW with 0x923D in chunks between live view frames.
5. Swap the ARW in with the same edit.

This keeps live view alive during RAW transfer, which 0x1009 cannot do.

---

## 10. Hard limits

- **Live view is 1024x680 8-bit JPEG, about 30 fps at best.** Glass-to-glass delay is unmeasured. Do not promise lip sync or critical focus from it.
- **No RAW or log video over USB.** Clips must be recorded to card and pulled.
- **RAW tethering tops out near 1.2 compressed ARW per second on the current cable** (34.6 MB at 43 MB/s). A continuous burst will queue in the camera.
- **Closed loops are slow.** A property write takes about 3 ms, but the change shows up about 0.1 s later (HW). Plan 200 to 400 ms per step. Not usable for follow focus on moving subjects.
- **The camera says OK to things it ignores.** Every write needs a read-back.
- **Remote overrides vanish** when the session closes.
- **The physical controls still win** in places: an aperture ring off "A", the lens AF/MF switch, power, a menu left open.
- **PC Remote and USB Streaming exclude each other.**
- **Closing the session during a capture can cancel it**, and unplugging mid-transfer leaves the image only on the card. Keep 0x11, never host only, as the default.
- **Firmware updates can change behaviour.** Gate features on the advertised code lists, not on the model name.

---

## 11. Hardware experiments to run, most valuable first

Rules: one new operation per run, camera screen in view, and note the old value before each write. "State" says what stays changed.

| # | Experiment | Exact steps | State |
|---|---|---|---|
| 1 | **List the card** | `0x923B [1]`. If n > 0: `0x923C [0, 0, 100, 1, 0]`. Save the bytes, but do not log offsets 12 to 139 (card IDs) | None |
| 2 | **Pull the test movie** | From the list: `0x923E [cid, 0x01000000\|fid, 1]`, the same with 2, then `0x923D [cid, 0x01000000\|fid, off, 0, 0x300000]` with bit 31 set on the last chunk. Time it. Repeat while reading live view between chunks | None |
| 3 | **Unlock movie and log remotely** | `0x9205 [0xD25A, 1]` u8 `01`. `0x9205 [0x500E, 1]` u32 `53 80 07 00`. Wait 1 s. Dump 0x9209 (0, 1). Check that E000, E001, D03C, D08B, D0C8, D0C9 and D23F are enabled. Then `0x9205 [0xE000, 1]` u16 `01 05`, and `0x9205 [0xE001, 1]` u8 `01`. Dump again. If refused, turn the dial to Movie and repeat, to separate the two causes | Mode returns to the dial on close. **Log setting may persist:** restore E000 = `01 00` |
| 4 | **Absolute focus** | `0x9205 [0x500A, 1]` u16 `01 00`. Read E043 and D004. `0x9205 [0xE042, 1]` u16 with current + 0x0800, poll D19C until 1, read E043 and D004. Repeat at five points, then return to the first point from both sides | Focus mode. Restore 0x500A |
| 5 | **Send a LUT** | In movie mode with D08B = 1. First `0x9215 [3]` to find a `(No Import)` slot. Build an obvious 17-point test cube, for example inverted colours. `0x921A [0x20001]` + dataset, `0x921B [0x20000]` + `64 00 00 00 ss 00`. Wait for 0xC214. `0x9215 [3]` again. Then D0C8 = ss, D0C9 = 2, D03C = 0x0100 + ss | **Yes: fills one user slot.** Remove with D0C7 = ss. Never 0xFFFF |
| 6 | **Does live view show the LUT?** | After 5, grab frames with D03C = 1, then 0x0100 + ss. Repeat with D04D = 1 and 2, and D231 = 1 and 2 | Restore all three |
| 7 | **Display strings** | `0x9215 [0]`. One read gives the camera's own labels | None |
| 8 | **Touch focus** | `0x9207 [0xD2E4, 1]` u32 `f0 00 40 01` (x 320, y 240), then `f0 00 a0 00` (x 160). Read the focal frame block, D213 and D285 each time. Cancel: `0x9207 [0xD2E5, 1]` `02 00`, `01 00`. Then D22C = 0x0102 and the same points with 0xD2DC | Focus area. Restore D22C |
| 9 | **Manual drive** | In MF, D235 should read 1. `0x9207 [0xD2D1, 1]` i16 `01 00`, `03 00`, `07 00`, `ff ff`. Read E043 after each | Focus position |
| 10 | **Live view rate and delay** | Read for 60 s at D26A = 2, then 1. Log fps, bytes and longest gap. Film a running clock on the Mac screen and compare it with its own live view window for real delay | D26A |
| 11 | **Loop speed** | In photo M, step ISO, shutter and aperture one stop. Measure from write to first changed live view brightness | Exposure values |
| 12 | **Settings backup** | `0x1008 [0xFFFFC004]`, `0x1009 [0xFFFFC004]`. Twice, then compare. Treat the file as private. **Do not restore yet** | None |
| 13 | **SuperSpeed cable** | Same tests with a 5 Gb/s cable. Check the link speed, ARW MB/s and movie MB/s | None |
| 14 | **Card shot flow** | D222 = 0x11, D268 = 2, D269 = 2, D253 = 2. Shoot, take the small JPEG, then get the ARW through 1 and 2. Also shoot with the camera's own button | Restore D253, D268, D269 |
| 15 | **Burst** | D253 = 1, drive 0x00018012, hold D2C2 for 2 s. Watch D215 count and total drain time. Confirm nothing is lost on the card | Drive, format. Several shutter counts |
| 16 | **Bracket** | 0x5013 = 0x00058310, then 0x000A8040 with D2A1 = 5, D2A2 = 3. See how many presses each needs and watch D0AB | Drive |
| 17 | **OSD image** | `0x9205 [0xD207, 1]` u8 `01`, re-read that it is 1, **only then** `0x9238 []`. Sending it with the mode off gave 6 MB of junk and a timeout on the a6700 | Resets on close |
| 18 | **USB Streaming** | Switch the USB mode by menu. List AVFoundation formats on both cables, with Log Shooting off and on. Test card recording at the same time | USB mode |
| 19 | **HDMI plus PC Remote** | HDMI into a capture device while the PTP session is open | None |
| 20 | **Failure tests** | Unplug during live view and during an ARW pull, sleep and wake the Mac, open Image Capture at the same time, let the camera sleep | Possible battery pull |
| 21 | **Packaged app** | Repeat the handshake from Lutty's ad-hoc signed bundle. Note every prompt | macOS permission |

### Do not send

| Code | Why |
|---|---|
| 0x9250, 0xD2E2, 0xD0C7 = 0xFFFF | Delete a file, format the card, delete all LUTs |
| 0x9227, 0x9228, 0x9232, 0x9252 with firmware types | Firmware and licence update paths |
| 0xD300 to 0xD306 | Pixel mapping, power off, resets, sensor cleaning |
| 0x100D to 0xFFFFC004 | Overwrites all settings and reboots. Only after 12, with the owner's agreement |
| 0xE0D5 (reads "Debug Mode"), 0xD2DA, 0xD2DB, 0xD2E8, 0xD308, 0xD30F to 0xD311 | Undocumented |
| 0x923C with a guessed parameter count | Crashed an a6700 |

---

## 12. Only the camera can answer

| Question | Experiment |
|---|---|
| Does the contents list work in an ICC session? | 1, 2 |
| Can log mode be switched remotely on 2.01? | 3 |
| Does LUT upload work, and does live view carry the look? | 5, 6 |
| Which end of the focus range is near? How repeatable is it? | 4 |
| Real live view rate and delay | 10 |
| Loop time per exposure step | 11 |
| Transfer rate at 5 Gb/s | 13 |
| Is UVC output ever log? | 18 |
| HDMI and PC Remote together | 19 |
| What a packaged build is asked to permit | 21 |

---

## Appendix A. Every property this body reported

Decoded from the 0x9209 (0, 1) reply: firmware 2.01, Still position, photo M, FE 85mm F1.8 (HW). All values are hexadecimal except negative numbers, which are decimal. "Values" lists what could be set at that moment. "Reportable" lists the second enumeration when it differs. Names are from SHK. "unknown" means no public name.

| Code | Name | Type | Access | State | Current | Values |
|---|---|---|---|---|---|---|
| 5005 | White Balance | u16 | RW | on | 2 | 2 4 8011 8010 6 8001 8002 8003 8004 7 8030 8012 8020 8021 8022 |
| 5007 | F-Number | u16 | RW | on | B4 | B4 C8 DC FA 118 140 15E 190 1C2 1F4 230 276 2C6 320 384 3E8 44C 514 578 640 708 7D0 898 |
| 500A | Focus Mode | u16 | RW | on | 8005 | 2 8005 8004 8006 1 |
| 500B | Exposure Metering Mode | u16 | RW | on | 8001 | 8001 8002 8004 8005 8003 8006 |
| 500C | Flash Mode | u16 | RW | on | 3 | 3 8001 8003; reportable 2 1 3 8001 8003 |
| 500E | Exposure Program Mode | u32 | RW | display | 1 | reportable 48000 10002 20003 30004 1 7 58011 58015 58014 58012 58013 58017 78054 78050 78051 78052 78053 9805D 98059 9805A 9805B 9805C C8097 C8093 C8094 C8095 C8096 |
| 5010 | Exposure Bias Compensation | i16 | RW | on | 0 | 1388 125C 10CC FA0 E74 CE4 BB8 A8C 8FC 7D0 6A4 514 3E8 2BC 12C 0 -300 -700 -1000 -1300 -1700 -2000 -2300 -2700 -3000 -3300 -3700 -4000 -4300 -4700 -5000 |
| 5013 | Still Capture Mode | u32 | RW | on | 18012 | 160+ values  see drive table |
| D001 | Iris Mode Setting | u8 | RW | off | 0 | reportable 1 2 |
| D004 | Focal Distance in Meter | u32 | RO | display | 7D0 | range 0 .. FFFFFFFF step 1 |
| D007 | Focus Mode Setting | u8 | RW | off | 0 | reportable 1 2 |
| D00B | Zoom Distance | u32 | RO | display | 14C08 | range 14C08 .. 14C08 step 64 |
| D013 | Shutter Mode Setting | u8 | RW | off | 0 | reportable 1 2 |
| D01C | Gain Control Setting | u8 | RW | off | 0 | reportable 1 2 |
| D022 | Exposure Index | u16 | RW | off | 0 |  |
| D023 | ISO Current Sensitivity | u32 | RO | off | 0 |  |
| D027 | Proxy File Format (Movie) | u8 | RW | on | 9 | 13 9 |
| D03C | BaseLook Value | u16 | RW | off | 2 | reportable 1 2 3 101 102 103 104 105 106 107 108 109 10A 10B 10C 10D 10E 10F 110 |
| D040 | Software Version | str | RO | on | 2.01 |  |
| D041 | FTP Function | u8 | RW | display | 1 | reportable 1 2 |
| D043 | REC Settings Reset Enable Status | u8 | RO | on | 1 |  |
| D044 | Monitor DISP (Screen Display) Mode Candidates | u32 | RO | on | 0 | 2 4 8 10 20 40 80 100 |
| D045 | Monitor DISP (Screen Display) Mode Setting | u32 | RW | on | DE | range 1 .. FFFFFFFF step 1 |
| D046 | Monitor DISP (Screen Display) Mode | u8 | RW | on | 4 | 2 3 4 5 6; reportable 1 2 3 4 5 6 7 |
| D047 | Touch Operation | u8 | RW | on | 2 | 1 2 |
| D048 | Select Finder/Monitor | u8 | RW | on | 1 | 1 2 3 |
| D049 | Auto Power OFF Temperature | u8 | RW | on | 1 | 1 2 |
| D04A | Body Key Lock | u8 | RW | on | 1 | 1 2 |
| D04B | Image ID (Numerical Value) | u64 | RW | on | 0 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| D04C | Image ID (String) | str | RW | on | - |  |
| D04D | Monitor LUT Setting (All Line) | u8 | RW | on | 2 | 1 2 |
| D04E | Auto FTP Transfer | u8 | RW | on | 1 | 1 2 |
| D04F | Auto FTP Transfer Target | u8 | RW | on | 1 | 1 2 3 |
| D052 | S&Q Frame Rate | u16 | RW | on | 64 | 64 32 19 C 6 3 2 1 |
| D055 | Interval REC (Movie) Time | u32 | RW | on | 1 | 3C 32 28 1E 14 A 9 8 7 6 5 4 3 2 1 |
| D057 | Upload Dataset Version | u32 | RO | display | 64 | 64 |
| D059 | BaseLookImport Command Version | u32 | RO | display | 64 | 64 |
| D05A | unknown | u32 | RO | off | 0 | 0 |
| D060 | Subject Recognition AF | u8 | RW | on | 3 | 1 3 |
| D061 | AF Transition Speed | u8 | RW | off | 5 | range 1 .. 7 step 1 |
| D062 | AF Subj Shift Sens | u8 | RW | off | 5 | range 1 .. 5 step 1 |
| D079 | Monitoring Output Display HDMI | u8 | RW | on | 2 | 2 1 |
| D07B | Lens Model Name | str | RO | on | FE 85mm F1.8 |  |
| D07D | Lens Version Number | str | RO | on | 01 |  |
| D08B | BaseLookImport Operation Enable Status | u8 | RO | off | 0 | reportable 0 1 |
| D092 | Image ID (Numerical Value) Setting | u8 | RW | on | 1 | 1 2 |
| D099 | Exposure Ctrl Type | u8 | RW | off | 0 |  |
| D09A | FTPSettingList Operation Enable Status | u8 | RO | on | 1 |  |
| D0AB | Focus Bracket Shooting Status | u8 | RO | on | 0 |  |
| D0BC | Camera Operating Mode | u8 | RO | display | 1 |  |
| D0BF | Firmware Update Command Version | u32 | RO | display | 65 | 65 |
| D0C0 | Firmware Update Status | u8 | RO | off | 0 |  |
| D0C1 | Maximum number of bytes | u32 | RO | on | 1FFFF4 | range 0 .. FFFFFFFF step 1 |
| D0C5 | Type-C Accessory Mode | u8 | RW | on | 1 | 1 2 |
| D0C6 | Pixel Mapping Enable Status | u8 | RO | on | 1 |  |
| D0C7 | Delete UserBaseLook | u16 | RW | off | 0 | reportable 1 2 3 4 5 6 7 8 9 A B C D E F 10 FFFF |
| D0C8 | Select UserBaseLook to Edit | u16 | RW | off | 0 | reportable 1 2 3 4 5 6 7 8 9 A B C D E F 10 |
| D0C9 | UserBaseLook Input | u8 | RW | off | 0 | reportable 1 2 |
| D0CA | UserBaseLook AE Level Offset | u16 | RW | off | 0 | reportable 0 103 203 101 403 503 201 |
| D0CC | Select BaseLook to Set in PPLUT | u16 | RW | on | 0 | 1 2 3 4 5 6 7 8 9 A B C D E F 10 |
| D0CD | Eframing Scale (Auto) | u8 | RW | on | 2 | 1 2 3 |
| D0CE | Eframing Speed (Auto) | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D0CF | Camera Eframing | u8 | RW | display | 1 | reportable 1 2 |
| D0D0 | S&Q Rec Frame Rate | u8 | RW | on | 4 | 4 6 2 |
| D0D1 | S&Q Record Setting | u16 | RW | on | 3F | 3D 3F 42 |
| D0D2 | Audio Recording | u8 | RW | off | 1 | reportable 1 0 |
| D0D3 | Time Code Preset | u32 | RW | off | 0 | range 0 .. FFFFFFFF step 1 |
| D0D4 | User Bit Preset | u32 | RW | off | 0 | range 0 .. FFFFFFFF step 1 |
| D0D5 | Time Code Format | u8 | RW | off | 2 | reportable 1 2 |
| D0D6 | Time Code Run | u8 | RW | off | 1 | reportable 1 2 |
| D0D7 | Time Code Make | u8 | RW | off | 1 | reportable 1 2 |
| D0D8 | User Bit Time Rec | u8 | RW | off | 1 | reportable 2 1 |
| D0D9 | Image Stabilization Steady Shot | u8 | RW | on | 2 | 2 1 |
| D0DA | Image Stabilization Steady Shot (Movie) | u8 | RW | off | 0 |  |
| D0DB | Silent Mode | u8 | RW | on | 1 | 2 1 |
| D0DC | Silent Mode Aperture Drive in AF | u8 | RW | on | 2 | 1 2 3 |
| D0DD | Silent Mode Shutter When Power OFF | u8 | RW | on | 2 | 1 2 |
| D0DE | Silent Mode Auto Pixel Mapping | u8 | RW | on | 2 | 1 2 |
| D0DF | Shutter Type | u8 | RW | on | 2 | 2 3 |
| D0E0 | Picture Profile BlackLevel | i8 | RW | off | 0 | range -15 .. F step 1 |
| D0E1 | Picture Profile Gamma | u16 | RW | off | 0 |  |
| D0E2 | Picture Profile BlackGamma Range | u8 | RW | off | 0 |  |
| D0E3 | Picture Profile BlackGamma Level | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0E4 | Picture Profile Knee Mode | u8 | RW | off | 0 |  |
| D0E5 | Picture Profile Knee AutoSet MaxPoint | u16 | RW | off | 0 |  |
| D0E6 | Picture Profile Knee AutoSet Sensitivity | u8 | RW | off | 0 |  |
| D0E7 | Picture Profile Knee ManualSet Point | u16 | RW | off | 0 |  |
| D0E8 | Picture Profile Knee ManualSet Slope | i8 | RW | off | 0 | range -5 .. 5 step 1 |
| D0E9 | Picture Profile Color Mode | u16 | RW | off | 0 |  |
| D0EA | Picture Profile Saturation | i8 | RW | off | 0 | range -32 .. 20 step 1 |
| D0EB | Picture Profile ColorPhase | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0EC | Picture Profile Color Depth Red | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0ED | Picture Profile Color Depth Green | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0EE | Picture Profile Color Depth Blue | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0EF | Picture Profile Color Depth Cyan | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0F0 | Picture Profile Color Depth Magenta | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0F1 | Picture Profile Color Depth Yellow | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0F2 | Picture Profile Detail Level | i8 | RW | off | 0 | range -7 .. 7 step 1 |
| D0F3 | Picture Profile Detail Adjust Mode | u8 | RW | off | 0 |  |
| D0F4 | Picture Profile Detail Adjust V/H Balance | i8 | RW | off | 0 | range -2 .. 2 step 1 |
| D0F5 | Picture Profile Detail Adjust B/W Balance | u8 | RW | off | 0 |  |
| D0F6 | Picture Profile Detail Adjust Limit | i8 | RW | off | 0 | range 0 .. 7 step 1 |
| D0F7 | Picture Profile Detail Adjust Crispening | i8 | RW | off | 0 | range 0 .. 7 step 1 |
| D0F8 | Picture Profile Detail Adjust Highlight Detail | i8 | RW | off | 0 | range 0 .. 4 step 1 |
| D0F9 | Copy Picture Profile | u8 | RW | off | 0 |  |
| D0FA | Creative Look | u16 | RW | on | 1 | 1 2 3 4 5 6 7 8 9 A 101 102 103 104 105 106 |
| D0FB | Creative Look Contrast | i8 | RW | on | 0 | range -9 .. 9 step 1 |
| D0FC | Creative Look Highlights | i8 | RW | on | 0 | range -9 .. 9 step 1 |
| D0FD | Creative Look Shadows | i8 | RW | on | 0 | range -9 .. 9 step 1 |
| D0FE | Creative Look Fade | i8 | RW | on | 0 | range 0 .. 9 step 1 |
| D0FF | Creative Look Saturation | i8 | RW | on | 0 | range -9 .. 9 step 1 |
| D100 | Creative Look Sharpness | i8 | RW | on | 4 | range 0 .. 9 step 1 |
| D101 | Creative Look Sharpness Range | i8 | RW | on | 3 | range 1 .. 5 step 1 |
| D102 | Creative Look Clarity | i8 | RW | on | 1 | range 0 .. 9 step 1 |
| D103 | Custom Look Image Style | u16 | RW | off | 0 |  |
| D104 | Time Code Preset Reset Enable Status | u8 | RO | display | 0 |  |
| D105 | User Bit Preset Reset Enable Status | u8 | RO | display | 0 |  |
| D106 | Sensor Cleaning Enable Status | u8 | RO | on | 1 |  |
| D107 | Reset Picture Profile Enable Status | u8 | RO | display | 0 |  |
| D108 | Reset Creative Look Enable Status | u8 | RO | on | 1 |  |
| D109 | Proxy Record Setting | u16 | RW | display | 3 | reportable 3 |
| D11F | Interval REC (Movie) Count Down Interval Time | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D120 | Recording Duration | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D124 | Eframing Mode (Auto) | u8 | RW | on | 1 | 1 2 4 3 |
| D128 | unknown | i16 | RW | display | 0 | BB8 A8C 8FC 7D0 6A4 514 3E8 2BC 12C 0 -300 -700 -1000 -1300 -1700 -2000 -2300 -2700 -3000 |
| D129 | unknown | u8 | RO | off | 0 | 29 |
| D12A | unknown | u8 | RO | off | 0 | 2A |
| D12B | unknown | u8 | RO | off | 0 |  |
| D12D | Second Battery Remaining | i8 | RO | off | -1 | range -1 .. 64 step 1 |
| D12E | Second Battery Level Indicator | u8 | RO | off | FF |  |
| D132 | Select IPTC Metadata | u8 | RW | display | 0 | 0 |
| D133 | Flicker Less Shooting | u8 | RW | on | 1 | 1 2 |
| D134 | Flicker Less Shooting Status | u8 | RO | off | 0 |  |
| D138 | AF Free Size and Position Setting | u64 | RW | off | 0 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| D14B | FTP Transfer Target (Proxy) | u8 | RW | on | 1 | 1 2 3 |
| D14C | FTP Power Save | u8 | RW | on | 1 | 1 2 |
| D14D | ISO Auto Min Shutter Speed Mode | u8 | RW | display | 1 | 1 2 |
| D150 | USB Power Supply | u8 | RW | on | 2 | 2 1 |
| D151 | Interval REC (Movie) Frame Rate | u8 | RW | on | 4 | 4 6 |
| D152 | Interval REC (Movie) Record Setting | u16 | RW | on | 3F | 3D 3F 42 |
| D153 | Eframing Recording Image Crop | u8 | RW | on | 2 | 2 1 |
| D154 | Eframing HDMI Crop | u8 | RW | on | 2 | 2 1 |
| D157 | Subject Recognition in AF | u8 | RW | on | 2 | 2 1 |
| D158 | Recognition Target | u16 | RW | on | 1 | 1 2 3 4 5 6 7 FFFF |
| D159 | Right/Left Eye Select | u8 | RW | on | 1 | 1 2 3 |
| D15B | Long Exposure NR | u8 | RW | display | 1 | reportable 2 1 |
| D15C | High ISO NR | u8 | RW | on | 3 | 3 2 1 |
| D15D | HLG Still Image | u8 | RW | display | 1 | reportable 2 1 |
| D15E | Color Space (Still Image) | u8 | RW | on | 1 | 1 2 |
| D166 | Bracket order | u8 | RW | on | 1 | 1 2 |
| D167 | Focus Bracket order | u8 | RW | on | 2 | 2 1 |
| D168 | Focus Bracket Exposure Lock 1st Img | u8 | RW | on | 1 | 2 1 |
| D169 | Focus Bracket Interval Until Next Shot | u16 | RW | on | FFFF | FFFF A 14 1E 32 64 96 12C |
| D16A | Interval REC (Still) Shooting Start Time | u16 | RW | on | 1 | range 1 .. 176F step 1 |
| D16B | Interval REC (Still) Shooting Interval | u16 | RW | on | 1E | range A .. 258 step A |
| D16C | Shots | u16 | RW | on | 1E | range 1 .. 270F step 1 |
| D16D | Interval REC (Still) AE Tracking Sensitivity | u8 | RW | on | 3 | 4 3 2 |
| D16E | Interval REC (Still) Shutter Type | u8 | RW | on | 3 | 2 3 |
| D16F | Interval REC (Still) Shoot Interval Priority | u8 | RW | display | 1 | reportable 1 2 |
| D171 | Wind Noise Reduct | u8 | RW | off | 0 |  |
| D173 | Auto Slow Shutter | u8 | RW | off | 2 | reportable 2 1 |
| D176 | ISO Auto Min Shutter Speed Manual | u64 | RW | off | 0 | reportable 0 100001F40 100000FA0 1000007D0 1000003E8 1000001F4 1000000FA 10000007D 10000003C 10000001E 10000000F 100000008 100000004 50000000A A0000000A 140000000A 2 ... |
| D177 | ISO Auto Min Shutter Speed Preset | u8 | RW | display | 3 | reportable 1 2 3 4 5 |
| D178 | Soft Skin Effect | u8 | RW | display | 1 | reportable 1 4 3 2 |
| D179 | Priority Set in AF-S | u8 | RW | on | 3 | 1 2 3 |
| D17A | Priority Set in AF-C | u8 | RW | on | 3 | 1 2 3 |
| D17B | Focus Magnification Time | u8 | RW | on | FF | 2 5 FF |
| D17C | Playback Volume Settings | u8 | RW | on | 7 | range 0 .. F step 1 |
| D17D | Auto Review | u8 | RW | on | 0 | A 5 2 0 |
| D17E | Audio Signals | u8 | RW | on | 2 | 2 1 |
| D17F | HDMI Resolution (Still/Play) | u16 | RW | on | FFFF | FFFF 2 4 104 |
| D180 | HDMI Output Rec Media (Movie) | u8 | RW | on | 2 | 2 1 |
| D181 | HDMI Output Resolution (Movie) | u16 | RW | on | FFFF | FFFF 2 4 104 |
| D182 | HDMI Output 4K Set (Movie) | u16 | RW | off | 0 | reportable 2 4 |
| D186 | HDMI Output Time Code (Movie) | u8 | RW | on | 1 | 2 1 |
| D187 | HDMI Output REC Control (Movie) | u8 | RW | off | 0 | reportable 2 1 |
| D192 | Image Stabilization Steady Shot Adjust | u8 | RW | on | 1 | 1 2 |
| D193 | Image Stabilization Steady Shot Focal Length | u16 | RW | off | 0 | reportable 8 9 A B C D E F 10 11 12 13 14 15 18 19 1C 1E 20 23 28 2D 32 37 3C 46 4B 50 55 5A 64 69 78 87 96 B4 C8 D2 FA 12C 15E 190 1C2 1F4 258 320 3E8 |
| D194 | Camera Shake Status | u8 | RO | on | 1 |  |
| D195 | Update Body Status | u16 | RO | on | 1 |  |
| D196 | Embed LUT File | u8 | RW | off | 0 | reportable 2 1 |
| D197 | Media SLOT1 Writing State | u8 | RO | on | 1 |  |
| D199 | Auto FTP Transfer Target (Movie) | u8 | RW | on | 1 | 1 2 3 |
| D19A | FTP Transfer Target | u8 | RW | on | 1 | 1 2 3 |
| D19C | Focus Driving Status (Absolute) | u8 | RO | on | 1 |  |
| D19D | Zoom Driving Status (Absolute) | u8 | RO | on | 1 |  |
| D19E | Default AF Free Size and Position Setting | u64 | RO | off | 0 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| D1A0 | unknown | u8 | RW | on | 0 | 0 1 |
| D1A1 | unknown | u8 | RW | on | 1 | 1 2 3 4 5 6 |
| D1A2 | Lens Compensation Shading | u8 | RW | on | 2 | 2 3 1 |
| D1A3 | Lens Compensation Chromatic Aberration | u8 | RW | on | 2 | 2 1 |
| D1A4 | Lens Compensation Distortion | u8 | RW | on | 1 | 2 1 |
| D1A5 | Lens Compensation Breathing | u8 | RW | off | 1 | reportable 2 1 |
| D1A6 | Focus Bracket Recording Folder | u8 | RW | on | 1 | 1 2 |
| D1A7 | Release without Lens | u8 | RW | on | 2 | 2 1 |
| D1A8 | Release without Card | u8 | RW | on | 2 | 2 1 |
| D1A9 | Image Stabilization Framing Stabilizer | u8 | RW | off | 1 | reportable 3 2 1 |
| D1AA | Priority Set in AWB | u8 | RW | on | 1 | 1 2 3 |
| D1AB | AF Illuminator | u8 | RW | on | 2 | 2 1 |
| D1AC | Aperture Drive in AF | u8 | RW | on | 1 | 2 1; reportable 2 1 3 |
| D1AD | AF with Shutter | u8 | RW | on | 2 | 2 1 |
| D1AE | Full Time DMF | u8 | RW | on | 1 | 2 1 |
| D1AF | Pre-AF | u8 | RW | on | 1 | 2 1 |
| D1B0 | Display Quality (Finder/Monitor) | u8 | RW | on | 1 | 2 1 |
| D1B2 | HDMI | u8 | RW | on | 2 | 2 1 |
| D1B3 | Anti-dust Shutter When Power Off | u8 | RW | on | 1 | 2 1 |
| D1B4 | Shooting Self-timer Status | u8 | RO | on | 1 |  |
| D1B5 | Metered Manual Level | i16 | RO | off | 0 | range -8000 .. 1F40 step 64 |
| D1B6 | ISO Auto Range Limit (min) | u32 | RW | on | 64 | 64 ... (full list in dump) |
| D1B7 | ISO Auto Range Limit (max) | u32 | RW | on | 3200 | 64 ... (full list in dump) |
| D1B8 | Face/Eye Frame Display | u8 | RW | on | 1 | 2 1 |
| D1B9 | unknown | u8 | RW | off | 1 | reportable 2 1 |
| D1BA | AF in Focus Magnifier | u8 | RW | on | 2 | 2 1 |
| D1BB | Camera Error Caution Status | u8 | RO | on | 1 |  |
| D1BC | System Error Caution Status | u8 | RO | on | 1 |  |
| D1BD | Initial Focus Magnifier (Still) | u16 | RW | on | A | A 45 |
| D1BF | Program Shift Status | u8 | RO | off | 0 |  |
| D1C0 | unknown | u32 | RO | on | 64 | 64 |
| D1C2 | unknown | u8 | RW | off | 0 | reportable 0 1 2 |
| D1C3 | unknown | u32 | RO | off | 64 | reportable 64 |
| D1C4 | unknown | u32 | RO | off | 64 | reportable 64 |
| D1C5 | unknown | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D1C6 | Tracking On + AF On Enable Status | u8 | RO | on | 1 |  |
| D1C7 | APS-C/Super 35mm Shooting | u8 | RW | on | 1 | 2 3 1 |
| D1C8 | Recording File Number (Still) | u8 | RW | on | 2 | 2 1 |
| D1C9 | Forced File Number Reset Enable Status | u8 | RO | on | 1 |  |
| D1CA | Recording Setting File Name | str | RW | on | DSC |  |
| D1CB | Recording Folder Format | u8 | RW | on | 1 | 1 2 |
| D1CD | Write Copyright Info | u8 | RW | on | 1 | 2 1 |
| D1CE | Set Photographer | str | RW | on | - |  |
| D1CF | Set Copyright | str | RW | on | - |  |
| D1D4 | ContentInfoList Enable Status (SLOT1) | u8 | RO | on | 1 |  |
| D1D5 | ContentInfoList Enable Status (SLOT2) | u8 | RO | on | 0 |  |
| D1D6 | ContentInfoList regenerate time (SLOT1) | u64 | RO | on | 0 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| D1D7 | ContentInfoList regenerate time (SLOT2) | u64 | RO | on | 0 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| D1D8 | unknown | u8 | RO | on | 0 |  |
| D1D9 | unknown | u8 | RO | on | 1 |  |
| D1DA | PostView Transfer Resource Status | u8 | RO | on | 2 |  |
| D1DB | Create New Folder (Still) Enable Status | u8 | RO | on | 1 |  |
| D1DC | File Settings Title Name Settings | str | RW | on | C |  |
| D1DE | Grid Line Display | u8 | RW | on | 2 | 2 1 |
| D1E5 | Face Priority in Multi Metering | u8 | RW | on | 2 | 2 1 |
| D1E6 | Subject Recognition Person Tracking Subject Shift Range | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1E7 | Subject Recognition Animal+Bird Priority | u8 | RW | on | 1 | 1 2 3 |
| D1E8 | Subject Recognition Animal+Bird Detection Parts | u8 | RW | on | 1 | 1 2 3 FF |
| D1E9 | Subject Recognition Animal (Still) Tracking Subject Shift Range | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1EA | Subject Recognition Animal (Still) Tracking Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1EB | Subject Recognition Animal (Still) Detection Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1EC | Subject Recognition Animal (Still) Detection Parts | u8 | RW | on | 1 | 1 2 3 |
| D1ED | Subject Recognition Bird Tracking Subject Shift Range | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1EE | Subject Recognition Bird Tracking Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1EF | Subject Recognition Bird Detection Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F0 | Subject Recognition Bird Detection Parts | u8 | RW | on | 1 | 1 2 3 |
| D1F1 | Subject Recognition Insect Tracking Subject Shift Range | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F2 | Subject Recognition Insect Tracking Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F3 | Subject Recognition Insect Detection Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F4 | Subject Recognition Car/Train Tracking Subject Shift Range | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F5 | Subject Recognition Car/Train Tracking Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F6 | Subject Recognition Car/Train Detection Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F7 | Subject Recognition Plane Tracking Subject Shift Range | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F8 | Subject Recognition Plane Tracking Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1F9 | Subject Recognition Plane Detection Sensitivity | u8 | RW | on | 3 | range 1 .. 5 step 1 |
| D1FA | Subject Recognition Priority on registered face | u8 | RW | on | 2 | 2 1 |
| D1FB | Monitor Brightness Type | u8 | RW | on | 1 | 1 2 |
| D1FC | Monitor Brightness Manual | i16 | RW | on | 0 | range -2 .. 2 step 1 |
| D1FD | TC/UB Display Setting | u8 | RW | on | 1 | 1 2 3 |
| D1FE | Gamma Display Assist | u8 | RW | on | 1 | 2 1 |
| D1FF | Gamma Display Assist Type | u16 | RW | on | 1 | 1 303 401 402 |
| D200 | Flash Compensation | i16 | RW | on | 0 | BB8 A8C 8FC 7D0 6A4 514 3E8 2BC 12C 0 -300 -700 -1000 -1300 -1700 -2000 -2300 -2700 -3000 |
| D201 | Dynamic Range Optimizer | u8 | RW | on | 1F | 1 1F 11 12 13 14 15 |
| D202 | unknown | u8 | RW | on | 1 | 1 2 |
| D203 | Image Size | u8 | RW | on | 1 | 1 2 3 |
| D204 | Total Battery Remaining | i16 | RO | on | 3A | range 0 .. 0 step 0 |
| D205 | Total Battery Level Indicator | u8 | RO | on | E |  |
| D206 | unknown | u8 | RO | off | 0 |  |
| D207 | OSD Image Mode | u8 | RW | on | 0 | 0 1 |
| D208 | Camera Button Function capability | u16 | RO | on | 0 | 1 2 3 4 5 6 10 11 14 15 1A 1C |
| D209 | Camera Button Function Multi capability | u16 | RO | on | 0 | 5 14 15 1A 1C |
| D20A | Camera Dial Function capability | u16 | RO | on | 0 | 4001 4002 4003 4004 |
| D20B | Camera Lever Function capability | u16 | RO | on | 0 |  |
| D20C | Camera Button Function Status | u16 | RO | on | 1 |  |
| D20D | Shutter Speed | u32 | RW | on | 10064 | 12C000A ... (full list in dump) |
| D20E | Battery Level Indicator | u8 | RO | on | E |  |
| D20F | Color Temperature | u16 | RW | off | 0 | range 9C4 .. 26AC step 64 |
| D210 | Biaxial Fine-Tuning G-M Direction | u8 | RW | on | C0 | range A4 .. DC step 1 |
| D211 | Aspect Ratio | u8 | RW | on | 1 | 1 3 2 4 |
| D213 | Focus Indication | u8 | RO | on | 1 | 1 2 3 2 5 6 7 |
| D214 | Predicted Maximum File Size | u32 | RO | on | 4D8E7E0 | range 0 .. FFFFFFFF step 1 |
| D215 | Shooting File Info | u16 | RO | on | 0 | range 0 .. FFFF step 1 |
| D216 | Auto FTP Transfer Target (Still) | u8 | RW | on | 1 | 1 2 |
| D217 | AELock Indication | u8 | RO | on | 1 |  |
| D218 | Battery Remaining | i8 | RO | on | 3A | range -1 .. 64 step 1 |
| D219 | unknown | u8 | RO | on | 1 | 2 1 |
| D21C | Biaxial Fine-Tuning A-B Direction | u8 | RW | on | C0 | range A4 .. DC step 2 |
| D21D | Movie Recording State | u8 | RO | display | 0 | range 0 .. 3 step 1 |
| D21E | ISO Sensitivity | u32 | RW | on | FFFFFF | FFFFFF ... (full list in dump) |
| D21F | FELock Indication | u8 | RO | on | 1 |  |
| D220 | Audio Signals (Start/End) | u8 | RW | on | 1 | 2 1 |
| D221 | Live View Status | u8 | RO | on | 1 |  |
| D222 | Still Image Save Destination | u16 | RW | on | 11 | 1 11 10 |
| D223 | Date/Time Setting | str | RW | on | - |  |
| D225 | Protect Image in FTP Transfer | u8 | RW | on | 1 | 1 2 |
| D229 | Auto Recognition Target Candidates | u32 | RO | on | 0 | 1 2 4 8 10 20 |
| D22C | Focus Area | u16 | RW | on | 1 | 1 2 3 103 102 101 104; reportable 1 2 3 103 102 101 104 201 202 203 206 205 204 207 |
| D231 | Live View Display Effect | u8 | RW | on | 1 | 1 2 |
| D234 | Auto Recognition Target Setting | u32 | RW | on | 3F | range 1 .. FFFFFFFF step 1 |
| D235 | Near/Far Enable Status | u8 | RO | off | 0 |  |
| D236 | unknown | u8 | RO | on | 1 |  |
| D23F | Picture Profile | u8 | RW | on | 0 | 0 1 2 3 4 5 6 A B |
| D241 | File Format (Movie) | u8 | RW | on | 9 | B 8 9 E F |
| D242 | Recording Setting (Movie) | u16 | RW | on | 3F | 3D 3F 42 |
| D248 | Media SLOT1 Status | u8 | RO | display | 1 |  |
| D249 | Media SLOT1 Remaining number shots | u32 | RO | display | 4DA4 | range 0 .. FFFFFFFF step 1 |
| D24A | Media SLOT1 Remaining shooting time | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D24C | Focal position | u8 | RO | display | 0 | range 0 .. 64 step 1 |
| D24E | AWBLock Indication | u16 | RO | on | 1 |  |
| D24F | Interval REC (Still) Mode | u8 | RW | on | 1 | 1 2 |
| D250 | Interval REC (Still) Status | u8 | RO | on | 0 |  |
| D251 | Device Overheating State | u8 | RO | display | 0 | range 0 .. 2 step 1 |
| D252 | Still Image Quality | u8 | RW | on | 2 | 1 2 3 4 |
| D253 | File Format (Still) | u8 | RW | on | 3 | 1 2 3 |
| D254 | Focus Magnifier Setting | u64 | RW | display | 1B000A4 | reportable FFFFFFFF AFFFFFFFF 45FFFFFFFF 89FFFFFFFF |
| D255 | AF Tracking Sensitivity (Still) | u8 | RW | on | 3 | 1 2 3 4 5 |
| D25A | Position Key Setting | u8 | RW | on | 0 | 0 1 |
| D25B | Zoom Operation Enable Status | u8 | RO | off | 0 | reportable 0 1 |
| D25C | Zoom Scale | u32 | RW | off | 3E8 | range 3E8 .. 3E8 step 64 |
| D25D | Zoom Bar Information | u32 | RO | off | 1000000 |  |
| D25E | Zoom Speed Range | i8 | RO | on | 0 | range -8 .. 8 step 1 |
| D25F | Zoom Setting | u8 | RW | on | 1 | 1 3 4 |
| D260 | Zoom Type Status | u8 | RO | off | 1 |  |
| D261 | Movie recorded seconds (observed) | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D262 | Wireless Flash Setting | u8 | RW | on | 0 | 0 1 |
| D263 | Red Eye Reduction | u8 | RW | on | 0 | 1 0 |
| D264 | Remote Control Restriction Status | u8 | RO | on | 0 |  |
| D267 | Live View Area (x, y) | u32 | RO | on | 0 | range 0 .. 28001E0 step 1 |
| D268 | Still Image Trans Size | u8 | RW | on | 2 | 1 2 |
| D269 | RAW+J PC Save Image | u8 | RW | off | 0 | reportable 1 2 3 |
| D26A | Live View Image Quality | u8 | RW | on | 2 | 1 2 |
| D26B | Custom WB Capturable Area (x, y) | u32 | RO | off | 0 | range 0 .. 0 step 1 |
| D26C | Custom WB Capture Frame Size (x, y) | u32 | RO | off | 0 | range 0 .. 0 step 1 |
| D26D | Custom WB Capture Standby Operation | u8 | RO | off | 0 |  |
| D26E | Custom WB Capture Standby Cancel Operation | u8 | RO | off | 0 |  |
| D26F | Custom WB Capture Operation | u8 | RO | off | 0 |  |
| D270 | Custom WB Execution State | u8 | RO | on | 0 |  |
| D271 | Camera-Setting Save Operation | u8 | RO | on | 1 |  |
| D272 | Camera-Setting Read Operation | u8 | RO | on | 1 |  |
| D273 | Camera-Setting Save/Read State | u8 | RO | display | 0 |  |
| D274 | FTP-Setting Save Operation | u8 | RO | on | 1 |  |
| D275 | FTP-Setting Read Operation | u8 | RO | on | 1 |  |
| D276 | FTP-Setting Save/Read State | u8 | RO | display | 0 |  |
| D278 | LiveViewURL | str | RO | off | - |  |
| D279 | Media SLOT1 Format Enable Status | u8 | RO | on | 1 |  |
| D27B | Media Format Progress Rate | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D27C | Select FTP Server | u8 | RW | on | 1 | 1 2 3 4 5 6 7 8 9 |
| D27D | unknown | u8 | RO | off | 0 |  |
| D27E | unknown | u8 | RO | off | 0 |  |
| D27F | FTP Connection Status | u8 | RO | off | 4 |  |
| D280 | FTP Connection Error Info | u16 | RO | off | 0 |  |
| D281 | High Resolution SS Setting | u8 | RW | on | 0 | 1 0 |
| D282 | High Resolution Shutter Speed | u64 | RO | off | 0 | range 0 .. 0 step 1 |
| D283 | Function of Touch Operation | u8 | RW | on | 9 | 9 8 B A 5 1 |
| D284 | Remote Touch Operation Enable Status | u8 | RO | on | 1 |  |
| D285 | Cancel Remote Touch Operation Enable Status | u8 | RO | off | 0 |  |
| D286 | Recording Frame Rate Setting (Movie) | u8 | RW | on | 4 | 4 6 2 |
| D287 | Compression File Format (Still) | u8 | RW | on | 1 | 1 3 2 |
| D288 | RAW File Type | u8 | RW | on | 1 | 5 2 3 4 1 |
| D292 | Media SLOT1 Quick Format Enable Status | u8 | RO | on | 1 |  |
| D294 | Cancel Media Format Enable Status | u8 | RO | off | 0 |  |
| D295 | Contents Transfer Enable Status | u8 | RO | off | 0 |  |
| D296 | unknown | u8 | RO | off | 0 |  |
| D297 | Focus Position | u8 | RO | on | 0 | 0 1 2 3 4 |
| D298 | Focus Position | u8 | RO | off | 0 |  |
| D299 | Remote Control Zoom Speed Type | u8 | RW | on | 1 | 1 2 |
| D29A | APS-C or Full Switching Setting | u8 | RO | on | 1 |  |
| D29B | APS-C or Full Switching Enable Status | u8 | RO | on | 1 | 0 1 |
| D29C | Movie Rec Self timer | u8 | RW | off | 0 | reportable 0 1 |
| D29D | Movie Rec Self timer Count time | u16 | RW | on | 3 | 3 5 A |
| D29F | Movie Rec Self timer Continuous | u8 | RW | on | 0 | 1 0 |
| D2A0 | Movie Rec Self timer Status | u8 | RO | on | 0 |  |
| D2A1 | Focus Bracket Shot Num | u16 | RW | on | 3 | range 2 .. 12B step 1 |
| D2A2 | Focus Bracket Focus Range | u8 | RW | on | 4 | range 1 .. A step 1 |
| D2A4 | Bulb Timer Setting | u8 | RW | on | 0 | 1 0 |
| D2A5 | Bulb Exposure Time Setting | u16 | RW | on | 3C | range 2 .. 384 step 1 |
| D2A6 | Elapsed Bulb Exposure Time | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D2A7 | Remaining Bulb Exposure Time | u16 | RO | off | 0 | range 0 .. FFFF step 1 |
| D2A8 | Remaining Noise Reduction Time | u32 | RO | off | 0 | range 0 .. FFFFFFFF step 1 |
| D2B4 | unknown | u32 | RO | display | 64 |  |
| D2B5 | Recording File Number (Movie) | u8 | RW | on | 2 | 2 1 |
| D2B9 | unknown | u8 | RO | on | F | 3C 1E F 0 |
| D2BA | Flicker Scan Status | u8 | RO | on | 1 |  |
| D2BB | Flicker Scan Enable Status | u8 | RO | off | 0 |  |
| D2BD | Tele/Wide Lever Value capability | i8 | RO | on | 0 | range 0 .. 0 step 0 |
| E000 | Movie Shooting Mode | u16 | RW | off | 1 | reportable 1 501 |
| E001 | Movie Shooting Mode Color Gamut | u8 | RW | off | 0 | reportable 1 2 |
| E004 | Focus TouchSpot Status | u8 | RO | on | 1 | reportable 1 2 |
| E005 | Focus Tracking Status | u8 | RO | on | 1 |  |
| E00B | Recorder Clip Name | str | RO | off | - |  |
| E00D | Recorder Control Proxy Setting | u8 | RW | on | 0 | 1 0 |
| E040 | Zoom Position Setting | u16 | RW | off | 0 | range 0 .. 4000 step 1 |
| E041 | Zoom Position Current Value | u16 | RO | display | 4000 | range 0 .. FFFF step 1 |
| E042 | Focus Position Setting | u16 | RW | on | 0 | range 0 .. FFFF step 1 |
| E043 | Focus Position Current Value | u16 | RO | on | 5C21 | range 0 .. FFFF step 1 |
| E050 | Audio Input Master Level | u16 | RW | display | 20 | range 0 .. 1F step 1 |
| E059 | Audio Output HDMI Monitor CH | u16 | RW | on | 3 | 3 C |
| E084 | AF Assist | u8 | RW | off | 1 | reportable 1 2 |
| E086 | Lens Information Enable Status | u8 | RO | on | 0 | 0 1 |
| E088 | Follow Focus Position Setting | u16 | RW | display | 0 | range 0 .. 0 step 1 |
| E089 | Follow Focus Position Current Value | u16 | RO | on | 0 | range 0 .. 0 step 1 |
| E097 | unknown | u8 | RW | on | 0 | range 1 .. FF step 1 |
| E0B3 | unknown | u64 | RO | on | 0 | 203 |
| E0CD | Enlarge Screen Setting | u8 | RW | on | 1 | 1 2 |
| E0CF | unknown | u8 | RO | on | 13 |  |
| E0D0 | unknown | str | RO | display | (opaque string, not reproduced) |  |
| E0D1 | unknown | str | RO | display | (opaque string, not reproduced) |  |
| E0D5 | Debug Mode | u8 | RW | on | 1 | 1 2 |
| E0D9 | ContentInfoList update time (SLOT1) | u64 | RO | on | 1A29D5637F9 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| E0DA | ContentInfoList update time (SLOT2) | u64 | RO | on | 0 | range 0 .. FFFFFFFFFFFFFFFF step 1 |
| E0F3 | DeleteContent Operation Enable Status (SLOT1) | u8 | RO | on | 1 |  |
| E0F4 | DeleteContent Operation Enable Status (SLOT2) | u8 | RO | on | 0 |  |
| E0F5 | Different Set for S&Q/Mv | u8 | RW | off | 1 |  |

## Appendix B. Operations, controls and events advertised by this body (HW)

**Operations (81):** 1001 1002 1003 1004 1005 1006 1007 1008 1009 100A 100D 101B 9201 9202 9203 9204 9205 9206 9207 9208 9209 920A 920B 920C 920D 920E 920F 9210 9211 9212 9213 9214 9215 9216 9219 921A 921B 921C 921D 921E 921F 9220 9221 9222 9223 9224 9225 9226 9227 9228 9229 922B 922C 922F 9230 9231 9232 9233 9234 9238 9239 923A 923B 923C 923D 923E 923F 9240 9243 9244 9248 9249 9250 9251 9252 9253 9254 9801 9802 9803 9805

**Events (48):** 4004 4005 C201 to C211 C213 C214 C216 to C229 C230 C231 C232 C234 C235 C237 C240

**Controls (59), names from SHK, types from CCTL:**

| Code | Name | Type |
|---|---|---|
| D2C1, D2C2 | half press, release | u16 2 down, 1 up |
| D2C3, D2C4 | AE lock, AF lock | u16 |
| D2C7 | request one shooting | u16 |
| D2C8 | movie record button | u16 |
| D2C9 | flash exposure lock | u16 |
| D2CD to D2D0 | remote key up, down, left, right | u16 |
| D2D1 | near or far | i16 |
| D2D2 | AF/MF hold | u16 |
| D2D7, D2D8 | focus step near, far | u16 |
| D2D9 | white balance lock | u16 |
| D2DC | AF area position | u32 |
| D2DD | zoom operation | i8 |
| D2DF, D2E0, D2E1 | custom white balance standby, cancel, capture | u16, u16, u32 xy |
| D2E2, D2E7 | format card, cancel format | u16 |
| D2E3, D2F0 | high resolution shutter adjust | i16 |
| D2E4, D2E5 | remote touch, cancel | u32, u16 |
| D2E6 | half press and release together | u16 |
| D2E9, D2EA | save, load zoom and focus | u8 |
| D2EB | APS-C or full frame switch | u16 |
| D2F1 | flicker scan | u16 |
| D2F2, D2F3 | preset zoom only, recording settings reset | u16 |
| D300, D301, D304 | pixel mapping, power off, sensor cleaning | u16 |
| D302, D303, D305, D306, D30E | resets: time code, user bit, picture profile, creative look, file number | u16 |
| D309, D30A | camera button, several buttons | u32 `button<<16 \| 2 or 1` |
| D30B, D30C | camera dial, lever | i32 `dial<<16 \| steps` |
| D30D | tracking on + AF on | u16 |
| D312, D313 | postview enable, live view enable | u16 |
| D314 | create new folder | string |
| F002, F00C | cancel focus position, cancel zoom position | u16 |
| D2DA, D2DB, D2E8, D308, D30F, D310, D311 | unknown | do not send |
