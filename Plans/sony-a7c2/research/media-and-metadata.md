# Sony A7C II (ILCE-7CM2): what its files know, and how Lutty can use it

Research date: 2026-12-22. Companion reports: `lutty-seams.md` (where code plugs in), `hardware-log.md` and `usb-sdk-ptp.md` (USB).

## How to read this

- **Confirmed (body)**: checked against bytes from the owner's own camera, firmware 2.01.
- **Confirmed (A7C II)**: checked against bytes from other A7C II files (review clips, CC0 raws, early firmware).
- **Confirmed (source)**: stated by the linked source, not checked here.
- **Inferred**: a reasoned conclusion that no file has proved.
- **Unknown**: not established.

All integers are big-endian unless stated. Serial numbers and UMIDs exist in these files and are deliberately left out. Section 9 lists the files used.

## 1. The five results that matter most

1. **S-Log3 can be detected with certainty from inside the MP4, without the sidecar.** Two independent places say so: an embedded copy of the XML, and every frame of the `rtmd` track. Confirmed (body). The rule is in section 4.
2. **The monitoring LUT is embedded in the clip and fully recoverable.** `C0003.MP4` holds a complete 33-point float LUT and its file name. Confirmed (body). Layout in section 5.
3. **Gyro and accelerometer run at 2,000 Hz, with sensor-shift position, readout time, exposure time and lens distortion beside them.** Compared with optical flow on two real clips, the model explains 94 to 98% of the motion variance, with SteadyShot running. Confirmed (A7C II).
4. **AVFoundation does not show the `rtmd` track at all.** Lutty needs a small MP4 sample-table reader. Confirmed on macOS 26 with six clips.
5. **Each frame carries a 65×27 phase-detect defocus map, the AF area and up to five subject boxes.** No reference I read names or decodes the map. Confirmed layout (A7C II); its unit and sign are Unknown.

## 2. Card layout

| Path | Content | Status |
|---|---|---|
| `DCIM/100MSDCF/DSC00001.ARW`, `.JPG`, `.HIF` | Stills. Number and prefix are configurable | Folder and JPG Confirmed (body). `.HIF` Inferred |
| `PRIVATE/M4ROOT/CLIP/C0001.MP4` | Main clip | Confirmed (body, over USB) |
| `PRIVATE/M4ROOT/CLIP/C0001M01.XML` | Sidecar XML | Confirmed (source): [real A7C II sidecar in a test](https://github.com/thevedantmodi/framelog/blob/main/core/nrtmeta/nrtmeta_test.go) |
| `PRIVATE/M4ROOT/SUB/C0001S03.MP4` | Proxy | Folder Confirmed (source: Sony help pages). The `S03` suffix comes from other Sony bodies, so Inferred here |
| `PRIVATE/M4ROOT/THMBNL/C0001T01.JPG` | Clip thumbnail | Inferred from other Alpha bodies |
| `PRIVATE/M4ROOT/MEDIAPRO.XML` | Clip index | Inferred. I found no Alpha-specific source |
| `PRIVATE/M4ROOT/GENERAL/LUT/` | Copy of an embedded LUT | Confirmed (source): [Sony](https://helpguide.sony.net/di/pp/v1/en/contents/TP1000756722.html) |
| `Private/Sony/PRO/LUT/` | Where the user puts LUTs to import | Confirmed (source), help guide 2360 |

Facts that shape an ingest tool:

- **Names are not always `C0001`.** The camera offers Standard, Title, Date + Title and Title + Date ([help guide 2360](https://helpguide.sony.net/ilc/2360/v1/en/contents/0601_file_settings_mov.html)). Pair files by stem plus `M01`, `S03` or `T01`, ignoring case. Never parse the number.
- **Proxies** are XAVC HS 1920×1080 (16M or 9M, 10-bit 4:2:0) or XAVC S 1280×720 (6M, 8-bit). None are written at 100/120p or with XAVC S-I. Confirmed (source).
- **One card slot**, so there is no relay or dual recording. Confirmed (source).
- **Chaptering.** SDXC cards use exFAT, so long clips should stay one file. Splitting at 4 GB on SDHC is Inferred. Do not build chapter joining without a sample.
- **Never write to the card.** Sony warns against editing or renaming movie files there, because it breaks the image database.
- **Clips are padded.** `mdat` was an exact multiple of 64 MiB in all six clips. A 2.4 s HD clip is 67 MB but holds about 15 MB of media. File size is therefore not a bit rate, and hashing cost follows the padded size. Confirmed (body and A7C II).

## 3. The MP4 container

### Box order

Confirmed (body and A7C II), same order in every clip:

```
ftyp   28      major brand XAVC; compatible XAVC, mp42, iso6
uuid   148     "PROF" profile box: codec, size, rate. No log flag
free           padding, up to the first mdat offset (131072 or 262144)
mdat           k x 64 MiB
moov   ~3-5 KB after mdat
meta           after moov, at file level. ~10 KB, or ~445 KB with a LUT
  hdlr         handler type 'nrtm'
  iinf         item names: "Look Control data" (only with a LUT), "Lens profile"
  iloc         item offsets, relative to idat
  idat         item payloads
  xml          4 bytes version/flags, then UTF-8 XML, NUL padded
```

**Minimum read for the XML:** walk the top-level headers, then the children of `meta`. On `C0003.MP4` that took 12 reads and 2,356 bytes. The `xml ` box comes after the LUT, so skip `idat` by its size.

### Tracks

| Track | Handler | Entry | Notes |
|---|---|---|---|
| 1 | `vide` | `avc1` or `hvc1` | |
| 2 | `soun` | `twos` | 48 kHz PCM |
| 3 | `meta`, "Timed Metadata Media Handler" | `rtmd` | One sample per video frame, 19,456 bytes each |

### Reading `rtmd` on macOS

`AVURLAsset.tracks` returned only video and audio for all six clips, and `availableMetadataFormats` was empty. Confirmed on macOS 26.6; macOS 14 is untested, but nothing suggests it would differ.

So parse it directly:

1. Read `moov` (under 5 KB for the short clips; it grows with length).
2. Find the `trak` whose `stsd` first entry type is `rtmd`.
3. Read `stsz` (fixed size 19456), `stsc`, and `stco` or `co64`. Handle both.
4. Read samples with `pread`. Frame N's sample belongs to video frame N in decode-independent presentation order.

The data rate is 0.5 MB/s at 25p and about 1 MB/s at 50p. Read it once off the main actor and cache a compact result.

### Copies that lose the metadata

An ffmpeg stream copy to MOV dropped both the XML and `rtmd`, and copying all streams to MP4 failed. Any remux, trim or transcode should be assumed to lose them. Read the original, and store what was found in Lutty's library.

## 4. Log detection

### What the three clips say

Confirmed (body). `C0001` and `C0002` are normal clips; `C0003` was shot with Log Shooting, Flexible ISO, s709 monitoring.

| Where | C0001, C0002 | C0003 |
|---|---|---|
| Embedded XML `CaptureGammaEquation` | `rec709` | **`s-log3-cine`** |
| Embedded XML `CaptureColorPrimaries` | `rec709` | **`s-gamut3-cine`** |
| Embedded XML `CodingEquations` | `rec709` | `rec709` |
| Embedded XML `RelatedTo rel="LUT"` | absent | `SL3SG3Ctos709.cube` |
| `rtmd` tag 3210 (gamma) | `060E2B34 04010101 04010101 01020000` | **`060E2B34 04010106 0E060401 01010605`** |
| `rtmd` tag 3219 (primaries) | `060E2B34 04010106 04010101 03030000` | **`060E2B34 04010106 0E060401 01030105`** |
| `rtmd` tag 321a (matrix) | `… 04010101 02020000` (BT.709) | the same |
| `rtmd` tags e111, e112 | absent | same labels as 3210 and 3219 |
| `rtmd` tags e109, e113 | absent | `EMB1:SL3SG3Ctos709.cube` |
| H.264 VUI primaries, transfer, matrix | 1, 1, 1 | **2, 2, 2 (unspecified)** |
| H.264 VUI full range flag | 0 | **1** |
| AVFoundation format description | BT.709, video range | **no colour extensions, full range** |
| `ftyp`, `PROF` box | no difference | no difference |

The coordinator's quick search missed the XML values, but they are there, in the `meta` box at the end of the file.

### Detection rule for Lutty

Read the sources in this order and stop at the first that gives a result.

1. **Embedded XML** in the file-level `meta` box.
2. **First `rtmd` sample**, tags 3210 and 3219. The first 512 bytes were enough. Use this when `meta` is damaged or stripped.
3. **Sidecar** `<stem>M01.XML` in the same folder. This helps mainly when the clip has been remuxed. Check that `modelName`, duration and frame rate agree, because names such as `C0001` repeat between cards.
4. **Hint only:** no colour tags **and** full range **and** (major brand `XAVC` or an `rtmd` track). Say "This looks like log" and let the user choose. Do not switch automatically, because the gamut is unknown.

| XML gamma + primaries | `rtmd` gamma, last 4 bytes | Lutty profile | Status |
|---|---|---|---|
| `s-log3-cine` + `s-gamut3-cine` | `01010605` | `.slog3Cine` | Confirmed (body) |
| `s-log3` + `s-gamut3` | `01010604` | `.slog3Gamut3` | Inferred. Label from telemetry-parser; XML spelling from other bodies |
| `rec709` + `rec709` | `… 01020000` | `.display` | Confirmed (body) |
| `hlg-slog3ootf` + `rec2020` | `01010704` or `01010707` | `.hlg` through the normal stream tags | XML Confirmed (source): [measured on an A7C II](https://github.com/son-engr-kr/lungecuta/blob/main/docs/design/02-media.md). Labels Inferred |
| S-Cinetone | `01010705` | `.display` | Inferred |
| S-Log2 | `01010508` | none. Leave undetected | Inferred |
| Anything else | | leave undetected, show the raw value | |

Compare case-insensitively, and require **both** gamma and primaries. If XML and `rtmd` disagree, trust `rtmd`, which describes the recorded frames, and show the conflict.

The same source reports that a 4K S-Log3 clip from another A7C II is also untagged and full range, so this is not an HD quirk.

### Signal range

**The stream is full range, and Lutty should decode it as full range. Do not expand it from 16–235.**

- The VUI flag says full range. AVFoundation honours it: a `420f` read returned exactly the stored luma codes at every point checked (162, 223, 194, 141). A `420v` read rescaled them.
- The S-Log3 formula takes absolute code values. With `code = Y8 × 1023 / 255`, Sony's constants apply directly: black 95, grey 420.
- Sensor clipping in `C0003` piles up at 8-bit code 222–223. Read as full range, that is about 12.4 times diffuse white, a believable clipping point. Stretched from 16–235 it would be about 24 times, which is not. This supports the flag but is not proof.
- **Still open: chroma.** Luma barely changes between "full range" and "absolute legal codes", but chroma scale would differ by about 14%. The full-range flag is the best evidence. A clip of saturated colours would settle it.

Lutty's existing code already branches correctly: `isFullRangeVideo` in `Video.swift` selects a full-range pixel format, and `videoRangeScaleOffset` applies only to video-range buffers. Only detection is missing.

**Matrix:** the stream says unspecified. VideoToolbox guessed BT.709 at 1080p and marks the buffer `ColorInfoGuessedBy`. ffmpeg's scaler is reported to assume BT.601 for the same case. The camera says BT.709 in both XML and `rtmd`, so set it explicitly.

**Normal clips have super-whites.** `C0001` and `C0002` are video range, but luma reaches 255, and 28% of pixels are above 235. Decoding to 8-bit RGB clips them. Keeping them in 10-bit YCbCr or half float gives real highlight recovery on ordinary Sony clips. The pixels are Confirmed (body); whether Lutty clips them today is Unknown.

## 5. The embedded LUT

Confirmed (body): `C0003.MP4`, item 1 of `iinf`, named "Look Control data", 434,617 bytes. I decoded all of it.

Sony's setting is Log Shooting Setting → Embed LUT File. It is locked Off on SD and SDHC cards ([help guide 2360](https://helpguide.sony.net/ilc/2360/v1/en/contents/211h_log_shoot_setting.html)).

### Layout

Find the item with `iloc` (construction method 1, so offsets are into `idat`). Inside the item:

| Offset | Size | Value |
|---|---|---|
| 0x00 | 4 | Item length, `0006A1B9` |
| 0x04 | 4 | `ELUT` |
| 0x08 | 4 | 0 |
| 0x0C | 16 | Key `060E2B34 02130101 0E060C02 01020242` |
| 0x1C | 4 | BER length `83 06A199` |
| 0x20 | 2 + 4 + 1 | Tag `FE00`, BER length 1, value 1 |
| 0x27 | 2 + 4 | Tag `FE01`, BER length `83 06A18C` |
| 0x2D | 434,572 | The LUT block, below |

LUT block, offsets from its own start:

| Offset | Size | Value | Meaning |
|---|---|---|---|
| 0x00 | 8 | `SONYBCUB` | Magic |
| 0x08 | 4 | `01000000` | Probably a version |
| 0x0C | 4 | `0006A18C` | Block size |
| 0x10, 0x14, 0x24 | 4 each | 0x100, 0x300, 0x11 | Unknown |
| 0x80 | 4 | 33 | Grid size |
| 0x84 | 4 | 1 | Unknown |
| 0x88 | 4 | 0xD00 | Offset of the table |
| 0x8C | 4 | 431,244 | Table size = 33³ × 12 |
| 0x90 | 12 | 0, 0, 0 | Domain minimum, float32 |
| 0x9C | 12 | 1, 1, 1 | Domain maximum, float32 |
| 0x100 | text | `SL3SG3Ctos709.cube` | NUL-terminated name |
| 0xD00 | | float32 R, G, B triples | Red changes fastest, as in a `.cube` |

Checks that passed: the table ends exactly at the end of the item; all values lie in 0–1; the first axis changes only red; grey runs smoothly. Through the LUT, S-Log3 black (95) gives 3.0%, grey (420) 43.7% and 90% white (598) 76.3%. Applied to the clip, it gives a clean, neutral picture.

**Rules for a reader**

- Require the `SONYBCUB` magic, grid 2 to 65, table size = n³ × 12, table inside the item, and finite values. Do not hard-code 33.
- Feed the LUT normalised full-range code (`code / 1023`). This input scale is Inferred.
- A user `.cube` probably uses the same block, with 17 or 33 points. Untested.
- The XML gives the name (`RelevantFiles/RelatedTo rel="LUT"`), and `rtmd` tags e109 and e113 give it for every frame. `EMB1:` appears to mean "embedded item 1".
- The LUT is a monitoring look. The picture is **not** baked. Offer it as the starting look; do not apply it twice.
- Do not redistribute Sony's LUTs. Reading one from the user's own clip is a different matter.
- With Embed LUT off, expect at most the name. Untested.

## 6. The XML (NonRealTimeMeta)

Root `NonRealTimeMeta`, namespace `urn:schemas-professionalDisc:nonRealTimeMeta:ver.2.20`. Match local names and ignore the namespace version.

| Element | Meaning | Status |
|---|---|---|
| `Duration@value` | Frames, in format frames | Confirmed (body) |
| `CreationDate@value` | ISO 8601 with offset. Record start | Confirmed (body) for `Z`. `-07:00` in a [real A7C II sidecar](https://github.com/thevedantmodi/framelog/blob/main/core/nrtmeta/nrtmeta_test.go) |
| `@lastUpdate` | Same form. Record end | Confirmed (body) |
| `LtcChangeTable@tcFps@halfStep`, `LtcChange@frameCount@value@status` | Timecode, packed as below | Confirmed (body) |
| `KlvPacketTable/KlvPacket` | Marks, as below | `_RecStart` Confirmed (body) |
| `VideoFrame@videoCodec@captureFps@formatFps` | S&Q ratio = capture ÷ format, e.g. `100.00p` ÷ `25p` | Confirmed (A7C II) |
| `Device@modelName` | `ILCE-7CM2` | Confirmed (body) |
| `Device@serialNo` | `4294967295` = not recorded, but some files carry one. Never show or export it | Confirmed (body) |
| `Lens@modelName` | `FE 85mm F1.8`. Absent on early-firmware clips | Confirmed (body) |
| `RecordingMode@type` | `normal`, `slowAndQuickMotion` | Confirmed (A7C II) |
| `Group CameraUnitMetadataSet / Item` | Gamma, primaries, matrix | Confirmed (body) |
| `ChangeTable@name / Event@status` | `start` = recorded, `none` = not. Names: `ImagerControlInformation`, `LensControlInformation`, `DistortionCorrection`, `Gyroscope`, `Accelerometor` (Sony's spelling) | Confirmed (A7C II) |
| `RelevantFiles/RelatedTo@file@rel="LUT"` | LUT name | Confirmed (body) |

**Timecode** is four BCD bytes in the order frames, seconds, minutes, hours. Mask with `3F 7F 7F 3F`. Bit 6 of the frame byte means drop frame ([SonyShotMarker findings](https://github.com/lelanddutcher/SonyShotMarker/blob/main/docs/FINDINGS.md)). With `halfStep="true"`, bit 7 of the hour byte marks the second half of a frame pair at 50/60p.

**Shot marks** are `KlvPacket` entries with key `060E2B34010101050301020A02000000`. `lengthValue` is one length byte, then ASCII:

| Text | Meaning | Status |
|---|---|---|
| `_RecStart` | Automatic, frame 0 | Confirmed (body) |
| `_ShotMark1`, `_ShotMark2` | User marks | Confirmed (source) on an A7S III. Inferred here |
| `_RecEnd` | Automatic | Confirmed (source) |

`frameCount` counts **capture** frames, according to the same source. For S&Q, position in the file is therefore `frameCount ÷ formatFps`, because each captured frame becomes one file frame. Test this before trusting it. Shot marks need firmware 2.00 or later on this body.

**Security:** refuse any `DOCTYPE` or entity, cap the size at 1 MB, cut at `</NonRealTimeMeta>`, and never build a path from `RelatedTo@file`.

## 7. The `rtmd` samples

### Layout

Confirmed (body and A7C II).

- 28-byte header. Bytes 0–1 are `001C`, 13 = hours, 14 = minutes, 15 = seconds, 16–17 = frame, 18–19 = frame rate. In real 50p files the frame runs 0–49.
- Then sets, repeated: a 16-byte key, `8300`, a u16 length, and items of u16 tag, u16 length, value.
- Stop at tag `0000` or `FFFF`. The rest is padding.
- Arrays start with a u32 count and a u32 element size. The size is in **bytes** for motion tags, but in **bits** for e561, e562 and e57b.

Set keys are `060E2B34 02530101 0C020101 01010000` (lens), `… 02010000` (camera) and `… 7F010000` (private; each starts with a tag e000 set identifier). Look tags up by number, never by offset.

### Lens and exposure

All present on this body. Values are from the owner's clips.

| Tag | Type | Meaning |
|---|---|---|
| 8000 | u16 | Aperture: f = 2^(8 × (1 − v/65536)) |
| 8001 | u16 | Focus distance in metres: top 4 bits signed decimal exponent, 12-bit mantissa. `D628` = 1.576 m |
| 8005 | same | Focal length in metres. `C352` = 85 mm |
| 8004 | same | 35 mm-equivalent focal length for the recorded crop. 89.4 mm on the 85 mm lens |
| 800a, 800b | u16 | Focus and zoom ring position |
| 8104, 8105 | u16 | Active sensor width and height in µm: 35,850 × 20,183 |
| 8106 | u32/u32 | Capture frame rate |
| 8108 | u32 | Shutter angle, in 1/60° |
| 8109 | u32/u32 | Shutter speed, e.g. 1/101 |
| 810b, 8115 | u16 | ISO |
| 810d | u8 | White balance mode. 1 = automatic |
| **810e** | u16 | **White balance in Kelvin. 4000 in the S-Log3 clip; absent from all five Rec.709 clips** |
| 8114 | text | Model and **serial number. Never store or show** |
| e304 | 8 bytes | Zone byte, then BCD YYYYMMDDhhmmss, updated each second |

So white balance is available for the log clip, which is where it matters most. Whether a fixed Kelvin setting is written in Rec.709 clips is Unknown. Tint has not been found.

### Sensor and timing

| Tag | Meaning | Owner's FHD 50p | 4K 25p | 4K 50p (APS-C) |
|---|---|---|---|---|
| e405 | Sensor readout size, px | 7002 × 3942 | 7008 × 3942 | 4608 × 2592 |
| e407 | Pixel pitch, nm | 5120 | 5120 | 5120 |
| e408 | Divisor for e409, e40a | 16 | 16 | 16 |
| e409, e40a | Crop origin and size | ≈7002 × 3939 | 7008 × 3942 | 4607 × 2591 |
| e40c | First-row time, µs | 21,082 | 41,266 | 20,863 |
| e40d | Exposure, µs | 9,854 | varies | varies |
| **e40e** | **Readout time, µs** | **9,125** | **27,375** | **12,832** |

FHD 100 fps S&Q reads out in 6,503 µs, from tag e518. For comparison, CineD measured 26.8 ms (full frame) and 13 ms (APS-C) on the related A7 IV. I found no CineD test of the A7C II. Always read e40e rather than using a table.

### Gyro, accelerometer and sensor shift

| Tag | Meaning | Value on this body |
|---|---|---|
| e435, e445 | Rate | 2000 Hz both |
| e437, e447 | Time of the first sample, relative to the packet, µs | about −3,360 |
| e439 | Gyro scale, float | 70 LSB per °/s |
| e449 | Accelerometer scale, float | 8192 LSB per g |
| e43a, e44a | Axis order codes | `0430` ("XyZ"), `0431` ("xyZ") |
| e43b, e44b | Samples, 3 × i16 | 40 per frame at 50p, 80 at 25p |
| **e43d** | **Gyro zero offset, 3 × i16** | (0, −1, −11) |
| e43e | Bit 15 set = e43d is valid | set |
| e40f | Sensor shift: i32 time µs, x, y, z nm | about 200 Hz |
| e450 | Sensor roll: i32 time, 3 × i16 millidegrees | about 200 Hz |
| e410 | Distance used as focal length, nm (third value) | 82,500,000 for the 85 mm lens |
| e416 | Lens OSS samples | empty on this lens |
| e421 | Distortion table, below | ten points |
| e423, e42f | Focal-plane table, 9 × 9 mesh | empty or zero |

**At rest** (three clips, camera on a surface), Confirmed (body):

- Exactly 2,000 samples per second in every clip.
- **The gyro bias is real, and the camera reports it.** The mean is (0.8 to 1.2, −0.2 to −0.5, −10.1 to −10.7) LSB, and e43d says (0, −1, −11). Uncorrected, roll drifts 0.15°/s, or 9° per minute. Optical flow showed no more than 0.06° of real rotation where the raw gyro claimed up to 0.7°. **Subtract e43d.**
- e43d and e43e are absent in the early-firmware clips. There, estimate bias from still periods or rely on the smoothing filter.
- Noise in the quietest half second of each clip is about 0.03 to 0.2°/s (standard deviation).
- Gravity reads (0.14 to 0.15, −0.98 to −0.99, 0.16 to 0.17) g, magnitude 1.008 to 1.009. Raw y is −1 g when the camera is level, so horizon levelling is possible.

**In motion** (two review clips, optical flow against metadata), Confirmed (A7C II):

| Clip | Predicted centre-row time | Best fit | R² x, y, roll |
|---|---|---|---|
| 4K 50p | 26.5 ms | 26–27 ms | 0.956, 0.943, 0.963 |
| 4K 25p | 54.2 ms | 53–54 ms | 0.968, 0.966, 0.980 |

The residual was 0.04 to 0.06 px at 1920 wide. Raw x is pitch, y is yaw and z is roll. The fitted yaw and roll gains are 1.07 to 1.18, not exactly 1, and the cause is Unknown. Check a pure-rotation clip before release.

### When the gyro is usable

1. XML `ChangeTable name="Gyroscope"` has status `start`.
2. Tags e43b, e40a, e40c, e40d, e40e and a focal length are present in the first frames.
3. Rate and scale are above zero, and packet times are continuous.

The 100 fps S&Q clip fails test 1: it has no motion data at all. Gyroflow's [Sony page](https://docs.gyroflow.xyz/app/getting-started/supported-cameras/sony) likewise says some high-frame-rate modes lack it, and that Standard, Active and Dynamic Active are supported.

**SteadyShot may stay on.** The sensor's movement is recorded and must be removed. That corrects the "unverified" warning in `lutty-seams.md` for Standard mode. Active and Dynamic Active move the crop per frame (e409) and are untested here, as are lenses with OSS.

### Stabiliser maths

For frame `n`, frame period `T`, output row `v` from 0 to 1 over the full sensor height, times in µs:

```
t_row(n, v)  = n*T + e40c - e40d/2 + v * e40e
t_gyro(m, i) = m*T + e437(m) + i * 1e6 / e435
w            = (e43b - e43d) / e439          // deg/s
q(t)         = integrate w                   // quaternion, 2 kHz
shift(t)     = interpolate e40f              // nm, at the row time
roll(t)      = interpolate e450
f_px         = focal / (pitch * crop_width / output_width)

for each output pixel:
  ray    = K_out^-1 * p_out
  row    = estimated source row, then refine once or twice
  ray'   = R(q(t_row)) * R(q_smooth(t_mid))^-1 * ray
  p_src  = lens(ray') * f_px + principal - shift(t_row), rotated by roll(t_row)
```

- The start time uses `e40c − e40d/2`, and the middle row adds half the readout. This is the formula the test above confirmed.
- **Frame `n` needs gyro from later packets**, more than one frame ahead at 25p. Integrate the whole clip first. Trim-to-in-point must keep a margin.
- Sign conventions found by fitting: image x moves with −yaw, image y with −pitch, and sensor shift subtracts.
- **Lens curve e421:** u32 focal length nm, u32 half-height scale nm, u8, float scale (200), u32 count 10, u32 size 2, then ten u16 ray angles in 1/200°. Entry `i` (1 to 10) is the ray angle at radius `i/10 × height`. Interpolate with a cubic spline. Without e421, use a pinhole model from 8005 and 8104.
- Use an adaptive crop as Lutty does today: smooth `q`, then limit the correction so the frame stays inside the source.

Lutty today stores one homography and one shear per frame. Shipping per-frame transforms with the existing shear first is sensible, as `lutty-seams.md` says. The per-row warp comes second.

### Focus data, per frame

Confirmed layouts (A7C II, tags also present on the body). These are my own decodings, so treat them as new.

- **e55c–e560: grid geometry**, in a 7032 × 4688 sensor space (e547). First cell centre (304, 464), pitch 100 × 144, grid 65 × 27, of which rows 1 to 25 are valid. e548 and e549 give the recorded crop.
- **e561: defocus map.** u32 count 1756, u32 16, then *little-endian* u16 values. The first is a key `k`. For element `j` (from 0):
  `v = (M[(k >> ((j & 3) * 4)) & 15] & ~k) ^ e[j]`, read as i16, with `M` = each byte of `AB BC CD DE EA AC BD CE DA EB AD BE CA DB EC AE` doubled. 32000 = no value.
- **e562: reliability**, 2 bits per cell, byte-wise, most significant first, same masking with 4 key elements. 0 = reliable, 2 and 3 = unreliable.
- **e571, e572: AF area** in a 640 × 480 space. The owner's clips say (0, 0) and 640 × 480, meaning a wide area.
- **e57b: up to five subjects**, 11 bytes each: u16 id, x, y, w, h, u8 status. All `FF` = empty. Boxes followed people in the review clip. Exact anchoring is Inferred.
- **e557: a µs clock** since power-on. The step is 20,000 at 50p, and it continues between clips, so it gives true gaps and order even if the date is wrong. It resets at power-off. As a u32 it wraps after 71 minutes.

The map lines up with the picture. Its sign (front or back focus) and unit are Unknown, so it can rank "sharp here" but not yet give depth in metres.

## 8. Stills

### ARW structure

Verified on the owner's `DSC00983.ARW` and on four CC0 files. TIFF, little-endian.

| Directory | Content |
|---|---|
| IFD0 | 1616 × 1080 JPEG preview, tags 0201 and 0202 |
| IFD1 | Small thumbnail, about 7 KB |
| **IFD2** | **Full-size JPEG: 7008 × 4672, or 4608 × 3072 in APS-C. 1.3 to 6.7 MB** |
| SubIFD | Raw data, black and white levels, white balance, lens correction |

| Raw type | Compression tag | Bits | Status |
|---|---|---|---|
| Uncompressed | 1 | 14 | Confirmed (A7C II) |
| Lossless compressed L | 7, 512 × 512 tiles | 14 | Confirmed (A7C II) |
| Lossless M and S | – | – | Unknown |
| Compressed (lossy) | 32767 | 14 single, **12 in continuous shooting** | 12-bit Confirmed (body) |

**Apple support.** Sony Alpha ILCE-7C II is on Apple's lists for [macOS Sonoma](https://support.apple.com/en-us/105094) and [Sequoia](https://support.apple.com/en-us/120534). On macOS 26, `CIRAWFilter` developed every variant above in 86 to 258 ms at quarter size. Which formats macOS 14 handles is untested.

**The culling win.** Image I/O offers only the 1616 × 1080 preview. The full-size JPEG is there, and reading it by offset took 60 to 80 ms, against 0.2 to 3.3 s for a forced full thumbnail. This gives true 1:1 culling without developing the raw. Validate `offset + length ≤ file size` and the `FFD8` start.

HEIF is untested: no sample.

### Maker notes

In ARW, the maker-note IFD starts at the EXIF MakerNote offset. In JPEG, skip the 12-byte `SONY DSC ` header first. Value offsets are relative to the TIFF start.

**Plain tags**, verified on this body unless noted:

| Tag | Content |
|---|---|
| **2027** | **Focus location: u16 image width, height, x, y** |
| **2037** | **Focus frame: u16 width, height, then `0101` when valid.** Centred on 2027 |
| 202a | AF points in use: count, 640 × 428 grid, x/y pairs |
| 201b, 201c | Focus mode (0 MF, 2 AF-S, 3 AF-C, 4 AF-A, 6 DMF) and AF area |
| 2002 | Rating. Also in XMP `xmp:Rating`. Non-zero values untested |
| b020, b025 | Creative look name, DRO |
| b04a | Sequence number |
| 2029, 202e | Raw type, quality |
| 202f | Pixel shift: u32 group, u8 shot, u8 total. Layout only; no pixel-shift file seen |
| 2039 | JPEG or HEIF |

**Enciphered tags** (9050, 9400, 9416 and others). Each stored byte below 249 is the cube of the original, modulo 249. Bytes 249 to 255 are unchanged. Build a 256-entry inverse table once.

| Tag and offset | Content |
|---|---|
| 9400 + 0x09 | Release mode |
| 9400 + 0x12 (u32) | Image number in the sequence, from 0 |
| 9400 + 0x16, 0x1e | Sequence length in shots, in files |
| 9400 + 0x1a (u32) | File number in the sequence, from 0 |
| 9416 + 0x04, 0x0c, 0x10 | ISO, exposure, aperture |
| 9416 + 0x4b | Lens id |
| **9416 + 0x8e5** | **APS-C mode** |
| 9050 + 0x0a (u32, low 24 bits) | Mechanical shutter count. Personal, so show it only on request |
| 9050 + 0x38 | Internal serial. Never show |

Offsets in enciphered blocks change between camera models. Use them only when tag b001 is 397 and the block has the expected length.

Not found: detected subject type, focus-bracket marks. For focus stacks, rely on the sequence fields, equal exposure and changing focus.

## 9. What to build, ranked

Value and feasibility run from 1 to 5. "Bytes" is the least Lutty must read.

| # | Feature | Value | Feasible | Minimum bytes | Notes |
|---|---|---|---|---|---|
| 1 | **Automatic S-Log3 input** | 5 | 5 | 2 to 3 KB: box headers + `xml ` | Section 4. Fallback: `moov` + 512 bytes of `rtmd` |
| 2 | **"Use the look I shot with"** | 5 | 5 | + 434 KB: Look Control item | Read only when chosen. Section 5 |
| 3 | **Verified card ingest** | 5 | 4 | Whole files | Read-only card, stem grouping, hash both sides, group by session |
| 4 | **Gyro stabilisation** | 5 | 3 | `moov` + about 4 KB of each `rtmd` sample | Near-instant analysis, works in the dark and on blank walls. Per-frame first, per-row second |
| 5 | **Focus-aware culling** | 5 | 5 | About 64 KB: maker-note IFD, tags 2027 and 2037 + IFD2 JPEG | Judge sharpness where the camera focused |
| 6 | **Instant 1:1 raw preview** | 4 | 5 | TIFF directories + IFD2 JPEG | 60 to 80 ms |
| 7 | **Shot marks as Moments** | 4 | 5 | The same XML | Needs one real sample |
| 8 | **Conform S&Q automatically** | 3 | 5 | The same XML | Capture and format rate give true speed |
| 9 | **White balance and exposure in log** | 4 | 3 | First 512 bytes of `rtmd` | Kelvin and ISO are there. Tint is not. Correct in scene light |
| 10 | **Shot info and smart sorting** | 3 | 5 | The same XML + 512 bytes | Lens, focal, f-number, shutter, ISO. Fixes missing make and model |
| 11 | **Horizon levelling** | 3 | 4 | Tag e44b | Gravity is accurate at rest. Lens or body tilt must be told apart |
| 12 | **Proxy-first editing** | 4 | 3 | Whole proxy | Lutty has no media proxies today |
| 13 | **Focus checker for video** | 4 | 3 | Tags e561, e562, e571, e57b: about 5.3 KB per frame | Flag soft moments, rank best frames, follow the camera's subject. New ground |
| 14 | **Depth blur from the defocus map** | 3 | 2 | The same + 8000, 8001 | Needs sign and unit calibration |
| 15 | **Bursts and stacks from the camera** | 3 | 4 | Tag 9400 | Exact grouping instead of guessing by time |

Items 1, 2, 7, 8 and 10 share one small reader. **Build that first**: a `SonyClipInfo` type in LuttyCore, fed by a bounded MP4 box reader and a TLV reader, with the parsed result cached.

Two ideas with extra reach:

- **Look preview before copying.** USB file reads accept an offset (`hardware-log.md`, operation 923D). Reading only the tail `meta` box should give Lutty the log state, the shot marks and the LUT before the clip is copied. Inferred, but each piece has been shown separately.
- **Shoot and edit with one look.** The camera accepts LUT uploads over USB. A Lutty look can go to the camera, be embedded in each clip, and be recognised on import by its name or table hash.

### Licences

| Source | Licence | Use |
|---|---|---|
| [telemetry-parser](https://github.com/AdrianEddy/telemetry-parser) | MIT or Apache-2.0 | May be used with attribution. A Rust dependency is not needed |
| [Gyroflow](https://github.com/gyroflow/gyroflow) | GPL-3.0 | Facts only |
| ExifTool 13.70 | GPL or Artistic | Facts only |
| [SonyShotMarker](https://github.com/lelanddutcher/SonyShotMarker), [lungecuta](https://github.com/son-engr-kr/lungecuta) | MIT | Findings cited |
| framelog | None stated | Cited as evidence only |
| Sony's s709 and other LUTs | Sony | Do not bundle |

No code was copied. The defocus-map decoding, the LUT block layout and the timing test are original work for this report.

## 10. Risks and hard limits

- **`rtmd` needs our own parser.** It is small, but it reads untrusted files: check every length, cap counts, and never trust a size beyond the box.
- **Remuxed or edited clips lose everything.** Fall back to the hint in section 4.
- **No gyro in at least one high-speed S&Q mode.** Normal 100/120p recording is untested.
- **Motion blur stays.** Gyro stabilisation cannot remove blur. Tag e40d tells Lutty when to warn: the shutter should be about 1/(4 × frame rate) or faster for strong smoothing.
- **Personal data.** Tags 8114 and 9050, `serialNo` and the UMID identify the camera. Keep them out of logs, recipes, exports and bug reports.
- **Offsets may move with firmware.** Early-firmware clips lack `Lens`, e103, e43d and e43e, and have tag 800b (that may be the zoom lens instead).

## 11. Files used

Everything is under a temporary folder on the development Mac, which is temporary. Nothing was added to the repo.

| Path | Content | Licence |
|---|---|---|
| `hw/card/C0001.MP4`, `C0002.MP4` | Owner's clips: XAVC S HD 50p, 8-bit, Rec.709, FW 2.01 | Owner's |
| `hw/card/C0003.MP4` | Owner's clip: the same format, S-Log3 / S-Gamut3.Cine | Owner's |
| `hw/shots/DSC00983.ARW`, `DSC00980–983.JPG` | Owner's stills, FW 2.01 | Owner's |
| `media/a7c2-video/sony_a7c_ii_01.mp4` | XAVC HS 4K 50p, 336 MB | © [Photography Blog](https://www.photographyblog.com/reviews/sony_a7c_ii_review/sample_images). No licence stated: local tests only |
| `media/a7c2-video/sony_a7c_ii_03.mp4` | XAVC S 4K 25p, 201 MB | same |
| `media/a7c2-video/sony_a7c_ii_04.mp4` | FHD S&Q 100 to 25 fps, 336 MB | same |
| `media/pixls-arw/*.ARW` | Four raw variants | CC0, [raw.pixls.us](https://raw.pixls.us) |
| `media/look/embedded.cube` | The LUT decoded from `C0003.MP4` | Sony's LUT: do not distribute |
| `mm-scripts/` | `meta.py`, `rtmd.py`, `look.py`, `bcub.py`, `bias.py`, `fit.py`, `grid.py`, `mn.py`, `av/r.swift` and others | Written for this work |

About 1.05 GB was downloaded.

### Tables verified against real bytes

| Table | Owner's body (FW 2.01) | Other A7C II files |
|---|---|---|
| Box order, embedded XML | Yes | Yes |
| Log detection, embedded LUT | Yes, one clip | – |
| `rtmd` header, lens and exposure | Yes | Yes |
| Gyro and accelerometer rate, scale, bias, gravity | Yes, at rest | Rate and scale |
| Gyro axes, signs, timing, sensor shift | – | Yes, two clips |
| Defocus map, subjects | Present, not re-checked | Yes |
| ARW structure, maker notes | Yes | Yes |
| Shot marks, proxies, HEIF, card tree on disk | – | – |

## 12. Clips that would settle the rest, most valuable first

Each needs only 5 to 10 seconds. Copy the whole card tree once, so sidecars, `SUB`, `THMBNL` and `MEDIAPRO.XML` can be checked.

| # | Settings | Proves or disproves |
|---|---|---|
| 1 | **S-Log3 / S-Gamut3.Cine, 4K 25p XAVC S 10-bit.** Press Shot Mark 1 at about 2 s and 5 s, Shot Mark 2 at 7 s | Mark names and frame counting; that 10-bit 4K is also full range and untagged |
| 2 | **Handheld walk, SteadyShot Off, Standard, Active, Dynamic Active.** Same lens and 1/200 s shutter | Sensor-shift removal, moving crop, yaw gain on this body |
| 3 | **Tripod: pan only, then tilt only, then roll only**, at 1/200 s | Axis signs and the unexplained 1.07 to 1.18 gain |
| 4 | **S-Log3 of a saturated red and blue object, plus a few seconds with the lens cap on** | Chroma scaling and black at code 95 (8-bit 24) |
| 5 | **S-Log3 with a user LUT, 17-point then 33-point, Embed LUT On; then Embed LUT Off** | User LUT layout, and what remains when it is off |
| 6 | **4K 50/60p; FHD 100/120p normal; FHD 100/120p S&Q** | Which modes record gyro, and their readout times |
| 7 | **Fixed white balance 5600 K, then 3200 K**, in Rec.709 and in S-Log3 | When tag 810e is written, and whether tint appears |
| 8 | **Manual focus pull from near to far on a ruler, then one close face** | Defocus sign and unit; subject box anchoring |
| 9 | **S-Log3 / S-Gamut3 (not Cine), S-Cinetone, HLG** | The Inferred rows of the detection table |
| 10 | **Proxy On, both proxy formats, one S&Q clip with a shot mark** | Proxy names, contents, and mark position in S&Q |
| 11 | **The same scene with an OSS lens** | Tag e416 |
| 12 | **Clock set to a non-UTC zone with daylight saving** | `CreationDate` offset and tag e304 zone byte |
| 13 | **Stills: lossless M and S, HEIF, focus bracket, burst, rated image, pixel shift** | The remaining still tables |
