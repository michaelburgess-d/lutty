# Spatial test media · v2.4.0

Run from the checkout to download 36 files (87,427,922 bytes) under `.build/spatial-fixtures`. The [manifest](spatial-fixtures.json) pins sizes and SHA-256 digests. Rerun to verify existing files and retry missing downloads. This command skips all unrelated viewer fixtures. Neither the installer nor the app needs the test set.

```sh
python3 Scripts/samples/fetch-reference-fixtures.py --spatial
```

## Credits and uses

- **33 unmodified photographs** · [Photogrammetry Test Set: Dice - Turntable - Strong Lights - Heavily Textured w Watercolors](https://gitlab.com/photogrammetry-test-sets/dice-turntable-strong-lights-heavily-textured-w-watercolors) by [alansartlog](https://alansartlog.com), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Keep these credits with derivatives and describe changes. For an individual photo append its number to the title. Mask the stationary background before matching views. Hold back views for comparison. No surveyed dimensions are supplied.
- **WaterBottle.glb** · [Microsoft water bottle, Khronos glTF Sample Assets](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/6927e3f720516e33929f0361d564a2c075f4b3d2/Models/WaterBottle), [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). Unmodified glTF 2.0 reference with one mesh and four images. Use to check viewer materials, orientation and loading independently of reconstruction.
- **Brooks Camp, Alaska, 2012** · [USGS 3DEP via AWS Open Data](https://registry.opendata.aws/usgs-lidar/), US Government public domain. Unmodified [EPT metadata](https://s3-us-west-2.amazonaws.com/usgs-lidar-public/AK_BrooksCamp_2012/ept.json) and the root LAZ node only. The node header reports 19,873 points. Use for point decoding, coordinate transforms and scale checks. The metadata describes the complete survey. Do not traverse the hierarchy or fetch the whole survey for this trial. Aerial points have no paired phone images, tracking or per-frame depth confidence.

## Optional silent turntable video

The following derivative of the credited Dice set resizes and sequences the 33 views at six frames per second. Use it to test extraction, ordering and duplicate rejection. The timing is synthetic. Keep the attribution and this modification description with the clip.

```sh
cd .build/spatial-fixtures
ffmpeg -n -framerate 6 -start_number 1 -i dice/%02d.JPG -frames:v 33 -vf scale=960:-2 -an -c:v libx264 -pix_fmt yuv420p -map_metadata -1 dice.mp4
```

For [24.13–24.18](../Plans/roadmaps/v2.4.0.md#lutty-3d-on-mac--planned), add generated camera paths and a room with known measurements. Reserve independent lengths and angles. Real phone scans and the physical Sony checks remain separate.
