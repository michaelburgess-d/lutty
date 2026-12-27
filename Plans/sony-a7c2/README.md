# Sony A7C II integration

Camera support shipped in v2.1.0 and v2.2.0. Remaining hardware checks are in [camera-checks.md](camera-checks.md), open limits in [OPEN_ISSUES.md](../../Docs/OPEN_ISSUES.md), and the companion phone app plan in [iphone-app.md](iphone-app.md).

## Modules

- `Sources/LuttyCamera`: PTP 3 protocol, session lifecycle, card access, Camera Desk watcher/rolls, and the FTP receiver. Depends on `LuttyFoundation` only.
- `Sources/LuttyCore/Sony`: MP4 box/`rtmd` reader, S-Log3 detection, embedded LUT extraction, and gyro motion. `LookBake.swift` bakes grades to `.cube`.
- `Sources/LuttyApp/Camera` and `Sources/LuttyCLI/CameraCommands.swift`: Camera page, quick delivery, and CLI commands.

## Rules

- **No Sony SDK.** Raw Sony Camera Control PTP 3 (`0x012C`) over `ImageCaptureCore` handles everything needed. Sony warns PTP 2 commands may stop working from 2027.
- **Never write to the card.** No delete, format, firmware, reset, or settings-restore command exists. Editing files on the card breaks Sony's movie database.
- **Read back every write.** The camera returns OK for writes it ignores. Wait for property `enable == 1` instead of sleeping.
- **Restore every changed setting.** Put every device behind a protocol with a fake so tests never need hardware.
- **Sending to another person is always the user's tap.** Joining the camera's own Wi-Fi is ruled out; use home Wi-Fi or the iPhone Personal Hotspot.

## Remaining unbuilt work

- **Lutty Snap (iPhone companion):** see [iphone-app.md](iphone-app.md) and [Plan 190](../190-lutty-snap-iphone-NEXT.md).
- **Bluetooth trigger** (start and stop the camera with Lutty's recording) and **Match exposure** (nudge ISO, shutter and white balance against a reference): not started.

## Hard-won hardware facts (ILCE-7CM2, firmware 2.01)

Tested on firmware 2.01 over USB 2 (480 Mb/s); require firmware 2.00+ for current FTP and LUT features. Earlier detailed logs and research live in git history.

- **USB modes & IDs:** Remote Shoot is `054C:0E8C` (~28–31 MB/s); Mass Storage is `054C:0E8A` (~40 MB/s). PC Remote and USB Streaming are mutually exclusive.
- **macOS permission & process hand-off:** `ptpcamerad` requests Removable Volumes access (`kTCCServiceSystemPolicyRemovableVolumes`) even in Remote Shoot; until granted, ImageCaptureCore lists no camera, though IOKit still sees `IOUSBHostDevice`. macOS hands the camera to a new process only ~10 s after the previous process releases it (~0.4 s inside one process).
- **Mass Storage traps:** ImageCaptureCore also reports the mounted card as a nameless PTP device (vendor 0) that cannot be controlled — ignore it. Two simultaneous folder listings on the card can error or drop files; list one folder at a time, and read XMP star ratings (`<xmp:Rating>5</xmp:Rating>`) newest first.
- **Session & property quirks:** Closing a session resets host priority (`D25A`) and dial override (`500E`), **not** log mode (`E000`) or other settings. Frame rate is remembered per movie format, and quality per format and rate, so restore changed settings one by one in reverse order. Extended codes `0xE000–0xEFFF` appear only in `0x9209 (0, 1)` and require second parameter `1` on `0x9205`/`0x9207`. `0x9215` has no display strings for ISO, drive, focus or formats. Movie quality codes `0x35, 0x37, 0x3A, 0x3E, 0x41` in `CameraSetting` are inferred, not seen on PAL hardware.
- **Shooting & bursts:** Never read pending object `0xFFFFC001` before `0xD215` bit 15 is set (can hang firmware); always call `0x1008` before `0x1009`. In RAW+JPEG, ARW arrives before JPEG. Only event `0xC206` proves a new frame was taken; wait 0.5 s between shutter presses (0.25 s can drop). Listing or reading files while the camera writes to the card stalls USB by up to 450 ms — fetch all proofs first, list once, and copy once `D197 != 2`. Use 1 MiB `923D` chunks during live view (~17 fps / 18 MB/s) and 3 MiB without (~31 MB/s).
- **Live view & LUTs:** Live view arrives as sRGB JPEG (`1024×680` photo, `1024×576` movie) with the camera's monitoring LUT already applied; do not apply a log LUT on top unless `D03C = 1`. LUT upload accepts 17- or 33-point `.cube` files with CRLF, `TITLE` and `DOMAIN` lines (limit `0x1FFFF4` bytes). Remove a monitored LUT only after switching monitoring back to s709.
- **Focus & movie timing:** In photo mode, touch focus (`D2E4`) moves the box but needs a half-press to focus (wait 250 ms after releasing half-press in AF-S, or the camera replies OK and ignores it). In movie mode `D2E4` is off; move a spot area with `D2DC` (works while recording). `D21D` turns 1 at ~120 ms, but the first frame starts at event `C224 [1]` (~550 ms); clip length steps in 0.48 s increments.
- **Wireless (FTP) traps:** Over the iPhone Personal Hotspot, a 5.9 MB JPEG lands ~2 s after the shutter (0.5 s transfer); offline shots queue and drain over two connections when the receiver returns. While FTP Function (`D041`) is on, USB card listing is disabled (`D1D4 = 0`). While previews wait (`D215 != 0`), `921F` returns `0x2019` and `9220` returns OK without saving. `921F` returns empty passwords, so always write a single-entry dataset (`count = 1`) in `9220`. USB cannot delete a server entry; overwrite with placeholder host `192.0.2.1` and no password. Interrupted transfers resend with an `_n` suffix even when overwrite is on, and removing the card/battery or connecting USB Mass Storage clears the queue.
- **Files & metadata:** `AVFoundation` hides the `rtmd` timed-metadata track; Lutty parses the MP4 directly. Clip `mdat` boxes are padded to 64 MiB multiples (a 2.4 s HD clip is 67 MB on disk). S-Log3 clips report unknown transfer, primaries and matrix to `ffprobe` (full-range pixel format); detect S-Log3 from the embedded XML or `rtmd` track. Monitoring 33-point LUTs are embedded in the clip's `meta` box. Clip names are user-configurable, so pair sidecars (`M01`, `S03`, `T01`) by stem, case-insensitively. SteadyShot Standard sensor shift is recorded in `rtmd` and removed during gyro stabilisation; Active/Dynamic Active per-frame crop (`e409`) and OSS lenses are untested, and S&Q clips carry no motion data.

## NEXT · Computational capture on the α7C II

Keep **Single** as the direct path. Add these choices to the shooting page and lutty-cli camera controls. Pass complete originals to [Plan 148](../148-raw-development-NEXT.md) and keep shooting separate from the reversible edit.

| Mode | First capture to prove |
|---|---|
| High dynamic range | One native continuous exposure bracket, three RAWs two stops apart |
| Clean | One continuous burst of eight equal exposures |
| Night | Short reference exposures plus longer frames as motion and available light allow |
| Best moment | A timed burst with a scrubber and optional buffered motion around the press |
| Automatic | Assess clipping, shadow noise and movement, show the chosen sequence and allow an override. Prefer Single when extra frames add little. |

Discover exposure-bracket drive values on the body. The existing focus bracket changes focus. If remote selection is unavailable, explain how to set Continuous Bracket on the camera. Use a held release, confirm each exposure and reconcile complete files after writing finishes. Always release on cancellation and restore only settings Lutty changed that still match its last write.

For moving photos, try a bounded in-memory live-view buffer covering 1.5 seconds either side of the press. Measure shutter blackout and timing. The 1024 × 680 JPEG stream can supply a motion preview only. Use full-resolution stills for selection and merging. Never promise pre-shutter RAWs without hardware evidence. See [camera checks](camera-checks.md).
