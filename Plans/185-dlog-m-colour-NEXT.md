# 185 · Natural colour from D-Log M

**Deferred, 25 December 2026.** None of the owner's clips uses D-Log M, and Standard is already 10-bit. If one ever does, step 1 works today without code.

**M.** Flat Avata 2 clips should open looking right, with exposure and white balance behaving as they do on Sony and Apple log. [Research](dji-avata-2/README.md).

DJI publishes no curve or colour space for D-Log M. It is not D-Log, and [measurements of two Osmo cameras](https://github.com/jens-krause/dlogm-dctl) gave two different curves. So the Avata 2 needs its own, and no other camera's numbers should be used unchecked.

1. **Start with DJI's own LUT.** DJI offers an [Avata 2 D-Log M to Rec.709 LUT](https://www.dji.com/lut). Import it as a look and compare it with clip B from the [checks](dji-avata-2/camera-checks.md). This needs no code and gives usable colour at once. Its terms are unread, so do not ship it with Lutty.
2. **Measure the curve.** Fit code value to light from the chart series in check 3. Take the colour matrix from the chart, or from the unclipped part of DJI's LUT. Hold back some exposures, and report the error on those in stops and colour difference. Keep the fitting program and its numbers in `Scripts/`.
3. **Add the input profile.** Add D-Log M (Avata 2) to `InputProfile`. Convert it to S-Log3 / S-Gamut3 in `CameraLog`, as Apple Log does, so grading, masks, scopes and export need no second path. DJI's LUT can then also be used as the technical LUT, which Lutty allows only for log inputs. Name the camera in the profile, so that other DJI models are not assumed to match.
4. **Choose it with little effort.** The clip data has a colour mode at `2.2.4`, empty for Standard and probably 19 for D-Log M. Compare clips A and B to confirm it. If it does, detect it through `CameraLogTags`. If not, ask once per import, "These clips look flat. Were they shot in D-Log M?", with a preview of both answers. Never switch a clip silently on a guess. The choice is undoable, recorded by Automation and available in the CLI.

**If the chart is never filmed,** stop after step 1. A guessed curve would look plausible and make exposure wrong.

**Done when** the same scene at different exposures matches after correction within the measured error, greys stay neutral, skies do not break into bands, and preview and export agree. Compare against DJI's LUT and clip B. Existing Sony and Apple log projects must render the same pixels as before.
