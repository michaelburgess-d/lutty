# Extra Lutty fixtures

Open this folder in Lutty to test real motion and a camera RAW still.

| Fixture | Lutty input profile | Format | Bytes |
| --- | --- | --- | ---: |
| `Lavender-Rec709.mp4` | Display (`display`) | H.264, 8-bit 4:2:0, limited-range Rec.709 | 5,226,248 |
| `Lavender-SLog3-Cine-Derived.mp4` | S-Log3 / S-Gamut3.Cine (`slog3-cine`) | HEVC Main 10 (`hvc1`), 10-bit 4:2:0, full range | 3,360,638 |
| `Lavender-Stereo-Demo.mp4` | Display (`display`) | H.264 with a synthetic stereo AAC soundtrack | 1,384,546 |
| `Pacific-Arena-Cove-Stereo.mp4` | Display (`display`) | Rec.709 H.264 with the original stereo surf recording encoded as AAC | 5,341,598 |
| `Sony-RX100V-Flower.ARW` | Display (`display`) | Sony DSC-RX100M5 camera RAW, 12-bit compressed, 5472 × 3648 developed | 20,655,616 |

Set the log clip's profile explicitly. In a CLI workspace use `grade input slog3-cine` after selecting the clip, or pass `--slog3` to a direct `frame` or `export` command.

## Video provenance

The three clips use **Lavender - 17156** by **Tetzemann**, who published the footage of bumblebees and butterflies as their own work under CC0 1.0. [Wikimedia Commons source and license declaration](https://commons.wikimedia.org/wiki/File:Lavender_-_17156.webm) · [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) · [WebM download](https://upload.wikimedia.org/wikipedia/commons/4/4e/Lavender_-_17156.webm)

The source is a 1920 × 1080, 8-bit VP8 WebM. The SDR and log versions use the first 240 frames on a 30000/1001 fps timeline (8.008 s). They are downscaled to 1280 × 720 with Lanczos and have no audio. The source lacks container color tags, so the conversion assumes limited-range BT.601 for VP8 YCbCr and Rec.709 primaries and transfer for the decoded RGB. [VP8 decoding guide, §9.2](https://www.rfc-editor.org/rfc/rfc6386.html#section-9.2)

The log derivative uses an inverse Rec.709 transfer, a linear D65 gamut conversion from Rec.709 to S-Gamut3.Cine, and Sony's S-Log3 encoding formula. The MP4 signals the BT.709 YCbCr matrix and full range. Its primaries and transfer tags are unspecified, so use the named Lutty profile for normalization. [Sony technical summary](https://pro.sony/s3/cms-static-content/uploadfile/06/1237494271406.pdf#page=6)

The log clip supports normalization, LUT, playback and export tests on real motion. Its source is already SDR and compressed, so the conversion cannot recover camera latitude, highlight detail beyond the SDR source, or original sensor noise. Camera metadata and native XAVC decoding require a separately sourced camera original. The SDR clip is a visual reference for the same scene. The derived scene values already carry the SDR picture's contrast, so Lutty's Standard rendering looks more contrasty than the reference. Neutral is the closest match. Independent encodes and chroma subsampling make pixel-exact comparison inappropriate.

## Photo provenance

**Rolf Meyerhoff** is credited in the original EXIF as artist and copyright holder. The raw.pixls.us repository lists file **1324** under CC0 1.0. The ARW is byte-for-byte identical to the archive file. The red pot, green leaves and white flower give strong color and neutral references in a single frame. Lutty develops the file through macOS Core Image. [raw.pixls.us repository](https://raw.pixls.us/) · [Per-file EXIF](https://raw.pixls.us/getfile.php/1324/exif/RAW_SONY_RX100M5.ARW.exif.txt) · [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)

## Stereo demo

`Lavender-Stereo-Demo.mp4` uses the CC0 Rec.709 Lavender clip and a synthetic stereo soundtrack dedicated to the public domain under CC0. Each channel has a different pulsing tone and both share a quiet center tone. Use it to check waveform alignment, channel mutes, EQ and audio export. The synthetic tones contain no speech.

**Pacific Ocean at Arena Cove** by Sarah Stierch was filmed in April 2023. `Pacific-Arena-Cove-Stereo.mp4` retains the original surf recording in stereo. The video was downscaled to 960 × 540, tone mapped from HLG to SDR Rec.709, and re-encoded with H.264 and stereo AAC for native playback. The recording has distinct left and right channels. [Original recording and attribution](https://commons.wikimedia.org/wiki/File:Pacific_Ocean_at_Arena_Cove_-_April_2023_-_Sarah_Stierch.webm) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)

## Integrity and reproduction

`Scripts/samples/fetch-extra-samples.sh` restores the original RAW, SDR and log fixtures and verifies upstream bytes before use. Rebuilding those videos requires Python 3 and FFmpeg with libx264 and libx265. These hashes identify the supplied files. Local rebuilds may differ across encoder versions or architectures.

```text
24c4a5feff414e7477774eda11c395a701d26d50779c28b099ef99a3baefdcfc  Lavender-Rec709.mp4
4e18ea9d3e624ae3f700071cb5968568534e67ceda1b47179148ff2034b4833f  Lavender-SLog3-Cine-Derived.mp4
ff19bb29253447f22071ab5ba87754c02d406dd272fd9f2fefd1dff95b73758b  Lavender-Stereo-Demo.mp4
d9d43cb6c628fe3c5611192fd3f9a7213d9976626776d2fc258a2f5e1a00f1e7  Pacific-Arena-Cove-Stereo.mp4
82a4c49ca797eb67732021be9fb2ed19b4dc1f6d90286167b1fc80f688f21bce  Sony-RX100V-Flower.ARW
```

Upstream WebM SHA-256 is `bdce24cd02fae1782b75a83cd7240ca08abffe723607828f95ef37f3df01f7bc`. The upstream ARW has the same SHA-256 as the supplied file.

To reproduce the Arena Cove derivative with FFmpeg 9.0.2, save the original WebM as `ocean.webm` and verify its SHA-256 is `453cc2d44379bf3bd4d1a5408b4e625f12ac0e3dd39bad47fc2f3f529efec4a3`. [Original WebM](https://upload.wikimedia.org/wikipedia/commons/c/c6/Pacific_Ocean_at_Arena_Cove_-_April_2023_-_Sarah_Stierch.webm)

```sh
ffmpeg -i ocean.webm -map 0:v:0 -map 0:a:0 -map_metadata -1 \
  -vf 'scale=960:540:flags=lanczos:out_color_matrix=bt709:out_primaries=bt709:out_transfer=bt709:out_range=tv:intent=perceptual,format=yuv420p' \
  -c:v libx264 -preset fast -crf 20 -threads:v 1 \
  -color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
  -c:a aac -b:a 160k -movflags +faststart \
  -metadata title='Pacific Ocean at Arena Cove' -metadata artist='Sarah Stierch' \
  -metadata copyright='CC BY 4.0 https://creativecommons.org/licenses/by/4.0/' \
  -metadata comment='Downscaled, converted to SDR Rec.709 and re-encoded for Lutty. Original: https://commons.wikimedia.org/wiki/File:Pacific_Ocean_at_Arena_Cove_-_April_2023_-_Sarah_Stierch.webm' \
  Pacific-Arena-Cove-Stereo.mp4
```
