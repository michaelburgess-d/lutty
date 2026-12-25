# What the real drone does

Measured on the owner's Avata 2 on 25 December 2026, connected by USB. Nothing was written to it. Check 1 is done except for a card reader and a microSD card in the drone. Clips, places, dates and serial numbers are kept out of this repository.

## Storage

| | |
|---|---|
| **USB** | Vendor 11427 (`0x2CA3`), product 32 (`0x0020`). USB 2.0, about 38 MB/s |
| **Volumes** | Two disks on one USB device: internal storage (exFAT, about 46 GB, named "Untitled"), and one for the microSD slot, which was empty |
| **Clips** | `DCIM/DJI_001/DJI_<date and time>_<number>_D.MP4`, each with a small `.LRF` copy of the same name |
| **Other folders** | `MISC/IDX` and `MISC/THM/DJI_001`, both empty |

- **Never read or show the USB product name.** It contains the serial number.
- **Don't take the time from the file name.** It was eight hours out on one clip and one hour out on another. The creation time inside the MP4 is right, in UTC.
- Copying takes about 57 s for a clip of four and a half minutes.

## The clips

All eight clips are 1080p, 59.94 fps, 10-bit HEVC in ordinary Rec.709 colour, about 60 Mbps, with RockSteady on and the Linear view. **None has sound.** None uses D-Log M, and none holds the motion data that [186](../186-flight-stabilisation-NEXT.md) needs.

- **Preview picture:** both files hold a 1280 × 720 JPEG of the first frame (`covr`), at the end of the file. Reading it over USB takes about 0.1 s, against about 0.4 s for the first frame of the video.
- **`.LRF`:** 720p H.264 at 29.97 fps, 4 to 7 times smaller, with a keyframe each second. It can start one frame earlier than the MP4, so match them by the time in `djmd`, not by counting frames.
- **Already stabilised:** the MP4 comment says so, as in `EIS:RS;FOV:Linear;`.

## What Lutty does with them today

- **Colour and privacy pass.** Exports kept the colour. 18 kinds of export and frame were searched, and held no position, serial number or data track.
- **The original still holds everything,** and so does the `.LRF`: position, altitude and two serial numbers. Lutty hands over originals when you drag a file out of Media, copy it from the Camera page, or save a project with its media.
- **Stabilising again makes it worse.** It took 61 s, threw away 36% of the pixels, and the result was softer and moved more from frame to frame.
- **Silent clips are marked down when finding Moments.** One good clip got none.
- **WhatsApp exports keep 59.94 fps** in 2.5 Mbps. Quality fell to VMAF 81, against about 88 at 30 fps.
- **Instagram Reel exports** of a 16:9 clip have large black bars unless the shape is chosen.
- **From flight to WhatsApp:** 10 or 11 steps, and one and a half to two minutes, of which about a minute is copying.

## Settings that suit WhatsApp and Instagram

**4K, 30 fps, Standard colour, RockSteady on.** 1080p has to be enlarged 1.8 times to fill a Reel. Standard is already 10-bit, so D-Log M gains little and needs extra work every time. Choose 4:3 for mostly vertical posts, 60 fps only for slow motion, and Wide for more room to crop.

## Reading the data track (`djmd`)

Not needed for the first version of [184](../184-drone-footage-NEXT.md). It is a protobuf message for each frame. These paths were checked against the picture or a second source:

| Value | Path | Notes |
|---|---|---|
| Model | `1.1.10` | |
| Stabilisation | `1.9.1` | 6 on RockSteady clips, not 1. Treat anything but 0 as stabilised |
| Colour mode | `2.2.4` | Empty for Standard. D-Log M should be 19, not confirmed |
| ISO | `3.2.3.1` | ExifTool names `3.2.2.1`, which is always 100 |
| Aperture | `3.2.14.1` | ExifTool names `3.2.10.1`, which is the focal length |
| Position | `3.4.4.1.2` and `.3` | Radians, 10 times a second |
| Altitude | `3.4.4.2` and `3.2.11.1` | Millimetres, and metres |

- **Serial numbers** are at `1.1.5` and `2.2.3.1`. The second also masks `3.2.16.1` in every frame, so removing the first sample doesn't remove it. Leave the whole track out of anything shared.
- **`3.2.16.1` is not motion data for stabilising.** It follows the view after RockSteady.
- **Frame numbers (`3.1.1`) skip** where no frame is missing. Use the timestamps.
- **`dbgi`** is debugging data, about 45 MB a minute. Ignore it.
