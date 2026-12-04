# Open issues

This file lists known work that is not done yet, as of 4 December 2026. Covered: the review fixes merged to `main` in `ae24def` and `2776392`, the expert pass merged in `d0c77a9`, and the feature plans in `Plans/`. The Unify generator is tracked separately in `UNIFY-RESUME.md`.

## 1. Build and test speed (top priority)

Slow builds and slow, hanging test runs have been the biggest drag on this project. Several agents stalled for 10 minutes or more and the machine was overloaded. Fix both before more feature work, and measure before and after each change.

### 1a. Build and compilation

#### What we know

- **Builds cost minutes.** Full debug builds took 3–8 minutes depending on load: 178 s for one agent alone, and about 510 s while several agents built at once. A universal release build took 103 s. Incremental builds after small edits took 15–45 s.
- **Scratch folders defeat incremental reuse.** Each agent used its own `--scratch-path`, so every agent paid for a full build, and with several running, load reached about 300 on 8 cores.
- **One very large app file.** `LuttyApp.swift` has 3,683 lines. Any edit to it recompiles a large part of the app target, and long SwiftUI bodies are slow to type-check. Other large files are `StyleCLF.swift` (1,922), `VideoExport.swift` (1,359), `StyleLUT.swift`, `StylePresets.swift`, `ProductionExport.swift` and `WorkspaceOperation.swift` (each about 1,000).
- **A 15 MB C file.** `Sources/CRNNoise/src/rnnoise_data.c` holds the RNNoise model weights and is compiled in every fresh build folder.
- **Tests build the app.** The test target depends on `LuttyCore`, but `swift test` also builds the `LuttyApp` and `LuttyCLI` executables.
- **Toolchain gaps.** The build runs on Command Line Tools without Xcode: Swift Testing macros need the plugin-path workaround, and the linker warns that `/Library/Developer/CommandLineTools/Developer/Library/Frameworks` is missing.

#### Investigation and fixes

1. **Measure first.** Record clean and incremental build times per target. Find slow type-checking with `-Xfrontend -debug-time-function-bodies` and `-Xfrontend -warn-long-function-bodies=200`, and per-file times with `-driver-time-compilation`. Commit the numbers and the script that produces them.
2. **Split `LuttyApp.swift`.** Move the workspace model, media loading, playback and audio tap, and each page's view code into separate files. Break long SwiftUI `body` expressions and give explicit types where the checker is slow.
3. **Isolate RNNoise weights.** Ship the weights as a compressed resource loaded at runtime instead of a 15 MB C array. This also shrinks the universal binary. Alternatively keep `CRNNoise` in its own pre-built product so it is rarely recompiled.
4. **Build only what is needed.** Add a test-only path that skips the app and CLI executables, for example `swift build --target LuttyCoreTests`, or by splitting the package. Consider splitting `LuttyCore` into smaller modules (colour/LUT, media/export, audio, generation) so an edit rebuilds one module, not all 48 files.
5. **One shared build folder per worktree.** Never use per-agent scratch folders. Serialise builds with a lock in the wrapper script, and cap `--jobs` to leave cores free.
6. **Toolchain.** Decide whether to require full Xcode, which fixes the Testing macro plugin and the framework search path, or to keep Command Line Tools and bake the workarounds into the scripts. Pin the version (this is also decision 1 in section 5).
7. **Release builds.** Check whether `release.sh` builds each architecture from scratch; cache where possible.

### 1b. Testing approach

The test suite regularly runs far longer than it should, and agents have stalled on it.

#### What goes wrong

- **Parallel runs hang.** Media tests wait forever on AVFoundation sample-buffer reads when the suite runs in parallel. The same 114 tests passed in 17.7 s with `swift test --no-parallel` (see `UNIFY-RESUME.md`). The likely cause is async tests making blocking AVFoundation calls on the Swift concurrency cooperative pool, which starves the pool until it deadlocks. This is not yet confirmed.
- **No time limits.** A hung test runs until whoever started it gives up. One Auto Frame run went past 10 minutes on a single core.
- **Heavy work in the default suite.** Real-video exports, repeated-export stress runs and Vision accuracy sweeps run every time.
- **Workaround needed on every run.** With Command Line Tools, Swift Testing's `TestingMacros` plugin is not found. Every `swift test` needs `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
- **One full build per agent.** Each agent compiled the whole package in its own scratch folder, so several agents meant several full builds competing for 8 cores. Load reached about 300.
- **Merged main has never had a full run.** The full test suite and `Scripts/test_cli.py` have not completed on `main` since the merge. The last full run stopped after 116 tests had passed, none had failed, and the rest had not finished.

#### Plan

1. **One entry point.** Add `Scripts/test.sh` with `fast`, `media` and `all` modes. It passes the plugin path, runs serially by default and caps `--jobs`. Agents, CI and people all use it.
2. **Time limits.** Give every suite a `.timeLimit` trait: a few seconds for unit suites and about one minute for media suites. A hang then fails quickly and names the test.
3. **Tiers.**
   - **fast** (default): logic and numeric tests on small generated images and buffers. Target under one minute.
   - **media**: tests that decode or encode video, run Vision, or use the bundled camera samples. Mark them with a `media` tag and enable them only in `media` and `all` modes.
   - **soak/accuracy**: repeated-export stress runs, Auto Frame accuracy sweeps and benchmarks. Move them to scripts that print numbers; they are not tests.
4. **Small fixtures.** Generate tiny clips (about 64×36, one second, with known code values) for most media tests. Keep the real 1080p, 4K and RAW samples for the few tests that need them.
5. **Fix the hang.** Move blocking `AVAssetReader` reads out of async test bodies, and out of production code where it shares the pattern, onto dedicated queues. Then turn parallel runs back on.
6. **Agent rules.** One shared build folder per worktree; `test.sh fast` while iterating; only the coordinator runs `media` or `all`; at most two or three agents building at once.

## 2. Expert pass on Auto Frame, geometry and Picture controls

This pass ran on branch `worktree-expert-pass` and is merged into `main` in `d0c77a9`.

- **Picture controls and export fill:** done (55 tests pass). Open items from that pass:
  - **Owner decision:** a matte now always draws its border on opaque exports, not only when the crop and preset frame differ. This differs from `GEOMETRY-PLANS.md`. Confirm or revert.
  - The video-frame reference sent to AI Generation carries exposure and warmth but not tint (`LuttyApp.swift` ~547, `GenerationCommands.swift` ~184, `GenerationTypes.swift`).
  - Unify's adjustable list omits Black Point, Vibrance, Tint and Definition (`UnifyStyle.swift` ~307). This belongs to the Unify thread.
  - CLI `export preview` reports `padding` from aspect only, so it says false for a matte on a matching frame (`WorkspaceOperation.swift` ~882).
  - In `high-def-image`, the JPEG copy gets a matte and the TIFF master does not.
  - Video colour fill is always black, with no colour choice.
  - Saturation still uses an encoded-RGB luma mix. Moving it to Oklab would match Vibrance.
  - Vibrance has no skin-tone protection.
- **Geometry and lens: stopped before it reported.** Its edits are merged because the package builds, but nobody has reviewed them and its tests have not been run since. Changed: `Geometry.swift`, `GeometryTests.swift` (+604), `StyleBrushCanvas.swift`, `CropOverlay.swift`, the geometry section of `PicturePanel.swift`, `Viewer.swift`, and geometry CLI commands in `WorkspaceOperation.swift` and `UIActions.swift`. To do:
  - Review the diff against `2e04959`.
  - Run `GeometryTests`.
  - Confirm brush masks, text and style layers stay registered after rotate, straighten and perspective.
  - Check resampling edges and lens maths.
  - Check preview/export parity.
  - Check undo, automation replay and CLI parity.
- **Auto Frame: stopped before it reported.** Its edits are merged because the package builds, but nobody has reviewed them. `AutoFrame.swift` grew by about 1,000 lines. To do:
  - Review the rewrite.
  - Run the Auto Frame tests with a time limit.
  - Record level-detection accuracy at known tilts. `Tests/LuttyCoreTests/AutoFrameProbeTests.swift` is a measurement harness that runs only when `LUTTY_AUTOFRAME_PROBE` points to an output folder; one earlier run took more than 10 minutes. Turn it into a script, or keep it gated.
  - Check abstention when there is no reference line, and that faces and heads are never cropped.
  - Check video sampling cost and cancellation.
  - Check recipe and automation application per target.

## 3. Deferred follow-on work from the review

These were planned after the first fixes and deferred when the work was wrapped up. The original review reports are in `/Users/michael/repo/lutty-backups/log-rendering-20261204-0116/reviews/`.

### Colour pipeline

- **Single scene-referred spine.**
  - Develop RAW into the scene path as linear/extended output from `CIRAWFilter`.
  - For log and RAW sources, map Contrast, Highlights and Shadows onto the scene curve's exponent, shoulder and toe.
  - Use Oklab/OkLCh for saturation and look chroma. Vibrance already uses Oklab.
  - Replace RGB-luma mixes and hard clamps with gamut-aware soft clipping.
  - Extend the CPU reference to the full kernel, including the Auto terms.
- **Texture.** Apply grain after the crop so a crop does not enlarge it. Add a red-orange halation variant of glow. For log sources, compute glow on scene light before the curve.

### LUTs and presets

- **LUT model.**
  - Carry shaper, domain, range and encoding on every LUT.
  - On import, probe a neutral ramp to tell creative looks from log-to-display LUTs, and flag tables that are non-monotonic or clip.
  - In the app, suggest an input style and warn about a doubled log transform.
  - Allow `.3dl` and Hald files as technical LUTs.
  - Add a binary parse cache, and soft-clip or extrapolate values beyond the LUT domain.
- **Preset fidelity.** Implement from `preset-spec.md` (backed up under `lutty-backups/.../briefs/`) and its test vectors:
  - Lightroom Colour Grading/split toning, Whites/Blacks and B&W mix.
  - RawTherapee white balance, B&W and Lab basics.
  - darktable scene-referred exposure before display rendering.
- **Known limits that remain:**
  - Absolute RAW white balance in Lightroom presets is skipped.
  - RawTherapee HSV Equalizer and control-cage (type 3) curves are unsupported.
  - Lightroom HSL and darktable colour balance are approximations.
  - Adobe's Highlights, Shadows, Clarity and Dehaze are undocumented local operators.
  - CLF/CTF is baked to a sampled 3D LUT bounded by its input domain.

### Audio

- **True-peak limiting.** The limiter caps sample peaks; a clap reached +1.7 dBTP. Add a 4× oversampled true-peak limiter.
- **Loudness targets per preset.** Social −14 LUFS, podcast −16, broadcast −23. Ceiling −1 dBTP, or −2 at low AAC rates. Loudness Normalize currently targets −16 LUFS.
- **Latency.** The limiter's 1.5 ms look-ahead delay is not compensated.
- **Crossfades.** Joins use 8 ms fades; true overlapping crossfades need a change to the single-track timeline composition.
- **RNNoise is vendored but not connected.** `AudioNeuralDenoise` (CRNNoise, BSD-3) has 25 passing tests but is not wired into Denoise. Connect it, keeping the current adaptive expander as a fallback.
- **Voice isolation.** Use Apple's `AUSoundIsolation` for Voice Isolate and Reduce.
- **CRNNoise packaging.** Update the vendor README's SSE2 wording to describe the compiler-selected x86 SIMD baseline with runtime dispatch disabled. Optionally share one compressed model asset to shrink the 7.35 MB universal footprint.

### Video, HDR and export

- **HDR and wide gamut.**
  - Explicit HLG and PQ input transforms.
  - An Apple Log input profile.
  - HLG export (HEVC Main10, 2020/HLG/2020).
  - 10-bit output by default where platforms accept it.
  - Display P3 stills, 16-bit PNG and gamut mapping.
  - An optional BT.1886 viewing transform.
- **Export polish.**
  - Add Rendering to the export metadata keyword.
  - Raise the YouTube 4K 50/60 fps bitrate to at least about 53 Mbps.
  - Base target-size planning on content complexity (a constant-quality probe).
  - The Picture pass added Lanczos to still and fit paths; check video downscaling separately.
- **MKV cache.** A single oversized prepared MOV can stay available for the current request and is evicted on the next access to a different entry.

### Preview and viewer

- **Presentation.**
  - A 10-bit or EDR viewer surface (`rgba16Float`).
  - Display-link target timestamps; the picture trails audio by about one refresh.
  - `CIRenderDestination` with a lazy drawable.
  - Full-resolution rendering of the visible region at 100% zoom and above.
  - Viewer clean-aperture and natural-size parity with export.
- **Reverse and fast playback.** Use native reverse when `canPlayReverse` is true, otherwise a GOP ring buffer. Today it is a seek loop.
- **RAW first open.** Filling the developed-RAW cache took 3.76 s on the a7 IV file. Check whether time to first image regressed compared with before the cache.
- **Parity tests.** Render the same frame through the viewer path and the export path and diff them. Add real-camera reference fixtures, such as a tv-range Sony original and a colour chart.

## 4. Documentation not yet updated

None of the merged review work is reflected in the docs yet.

- **README.md**
  - Picture: Black Point, Vibrance, Tint and Definition.
  - Exposure, warmth and tint act on scene light for log clips.
  - Grain is animated in video and deterministic in stills.
  - Glow is highlight bloom.
  - The vignette is centred on the delivered frame.
  - Behaviour of Loudness Normalize (−16 LUFS target plus a manual trim), the limiter, and the output meters versus the source waveform.
  - Mono mute behaviour.
- **CLI.md**
  - Rational preset frame rates, even-crop trimming and font-substitution warnings in export plans.
  - Nearest-sample splitting.
  - AAC bitrate rounding and passthrough eligibility.
  - Generation frame-reference fields and their legacy defaults.
  - CLF/CTF import and discovery: supported nodes and bake-domain limits.
  - `.cube` shaper and range variants, 16-bit `.3dl` and Hald level 12.
  - Export `fill`, `matteWidth` and `matteColor`.
  - The four new Picture recipe keys.
- **DESIGN.md**
  - The finite log shoulder and hue-preserving curve.
  - CoreMedia709 as the working/display space.
  - The 2400 px detail reference for sharpening, denoise and definition.
  - Camera-code normalisation (`code/1023`) versus limited-range IRE (`(code − 64)/876`).
  - The shared poster decode path and the 10 GiB prepared-MOV cache budget.
  - On-demand paused rendering and the resident RAW preview cache.
  - The export watchdog and the scope of 8-bit dither.
  - The single Picture kernel: Black Point toe, Oklab Vibrance, Tint on scene light.
- **GEOMETRY-PLANS.md:** the matte behaviour change, if confirmed.

## 5. Decisions needed for the feature plans

See `Plans/README.md` for detail.

1. **Toolchain.** Pin the Xcode release used for builds.
2. **Model host.** Choose a pinned host for downloadable models.
3. **SCNet for music separation.** The weights are MIT, but they were trained on MUSDB, whose terms are uncertain. HTDemucs weights are limited to scientific use.
4. **TransNetV2 for shot detection.** Decide whether its checkpoint can be redistributed.
5. **OpenCLIP for semantic search.** The licence is MIT, but LAION advises against deployment.
6. **Automatic sky and licence-plate detection.** Look for better-sourced models, or keep the manual and click-to-select fallbacks.

## 6. Housekeeping

- Backups of the pre-merge work are in `/Users/michael/repo/lutty-backups/`. Keep them until `main` has passed a full test run.
- The worktrees `log-rendering` and `geometry-plans` are merged into `main` and can be removed. `.claude/worktrees/` is untracked in the main checkout.
- The recovery worktree `~/Library/Caches/lutty-unify-recovery-20261203` (branch `recovery/unify-core-20261203`) is merged into `main` through `c07c9f1`. The Unify thread owns its clean-up.
