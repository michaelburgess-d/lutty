# Lutty examples

Open Media and choose the examples to practise. Export to a folder you own. The installer keeps these files outside the app and reuses the pack when it is unchanged.

- **Media/Sony-a7IV.ARW** comes from [raw.pixls.us](https://raw.pixls.us/), Sony ILCE-7M4 entry 6932, under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). Only the internal camera serial field has been cleared. RAW sensor data is unchanged.
- **Media/SLog3-Cine-MovingChart.mp4** and the **Looks** folder contain Lutty’s generated moving chart and Warm and Cool LUTs, dedicated to the public domain under CC0 1.0.
- **Extra** includes a Sony RX100 V flower photograph, three Lavender clips and Sarah Stierch’s Pacific Ocean at Arena Cove with stereo surf. See the [credits, modifications and licences](Extra/README.md), including CC BY 4.0 for Arena Cove.

In a source checkout, install Git LFS and run `git lfs pull` to fetch the media. The installer pack contains only the examples above and these notices. Developer test fixtures and local verification downloads are separate.

For Mac photogrammetry and Three.js work, see the [optional spatial fixtures](Spatial.md). They are excluded from the installer.

### Optional RAW burst checks

Run `python3 Scripts/samples/fetch-reference-fixtures.py --bursts` to fetch and verify eight Android DNGs from the [Google HDR+ dataset](https://storage.googleapis.com/hdrplusdata/README.html). The [manifest](burst-fixtures.json) records authorship, CC BY-SA 4.0 terms and checksums. The two four-frame sequences occupy about 145 MB under `.build/burst-fixtures` and stay out of the sample ZIP. Run `Scripts/dev test all --filter cleanPredictsHeldOutExposure` to compare a three-frame Clean proof to a held-out exposure.
