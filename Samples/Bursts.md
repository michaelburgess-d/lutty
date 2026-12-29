# Optional RAW burst checks

Run `python3 Scripts/samples/fetch-reference-fixtures.py --bursts` to fetch and verify eight Android DNGs from the [Google HDR+ dataset](https://storage.googleapis.com/hdrplusdata/README.html). The [manifest](burst-fixtures.json) records authorship, CC BY-SA 4.0 terms and checksums. The two four-frame sequences occupy about 145 MB under `.build/burst-fixtures` and stay out of the sample ZIP. Run `Scripts/dev test all --filter cleanPredictsHeldOutExposure` to compare a three-frame Clean proof to a held-out exposure.
