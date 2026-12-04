# Open issues

This file tracks the v0.3.0 backlog and its verification. The numbered sections preserve the original requests and acceptance criteria. The execution record identifies measured results and outstanding release checks.

## v0.3.0 execution record

The release worktree starts at fetched `origin/main` revision `2f27d598`. Use the signed universal app, checksum and installer produced from the verified main commit for v0.3.0.

### Integration after v0.2.10

The feature worktree applied the prepared recipe and input, storyboard and draft, and scratch-recovery changes over `daf3dca2`. The installer changes were already in that base. The worktree then advanced to `1f63978`, the published v2.0.11 navigation correction. Working-tree snapshots, binary hashes and logs are in `v030-after-0210.Av7Kfv/` under the issue-verification archive. [Lutty v2.0.11 release](https://github.com/michaelburgess-d/lutty/releases/tag/v2.0.11)

- The integrated native debug app and CLI built. The targeted Swift runs passed 60 fast and nine media checks, including recipe lock contention, verified draft cleanup, poster seek parity and `loudnessNormalizationMeasuresAfterEQAndHandlesIsolatedPeak` with its original thresholds. The accelerated reader now primes a bounded ring before its first callback.
- The poster benchmark made 1,006 requests with one validation of 1,000 segments, 10,037 boundary probes and 2,010 picture candidates. The 1,000-clip mix produced 391 blocks with 2,781 probes and 1,391 clip candidates. See `fast-final.log` and `media-final.log`.
- Targeted CLI checks passed for recipe input and cancellation, manifest Apple Log, queue recovery and waiting through a scratch retry. On temporary ExFAT and HFS+ volumes with injected ENOSPC and EDQUOT, jobs for two destinations sharing scratch waited together while an independent destination completed. The installer fixture passed offline interrupted-install, provenance, and lease tests. A signed macOS 14 installation and physical full-volume testing remain separate checks.
- On the v2.0.11 base with the pending changes, an injected AAC calibration ENOSPC paused only its HFS+ staging volume. The independent local job completed, and a retry released the pause and completed both AAC jobs. See `combined-aac-scratch-final.log`.
- A two-second synthetic AAC export published successfully and reported a 28.5 LU shortfall in the CLI receipt and the app's completed job, background job and status. Independent decoding measured −42.5 LUFS against a −14 LUFS reference. The native warning assertions passed before the harness lost focus during its quit step.
- Before the navigation fast-forward, all 125 CLI scenarios passed. Four independently decoded AAC deliveries landed within 0.1 LU of target and met their respective true-peak ceilings. See `cli-full-pre-navigation.log` and `decoded-aac-matrix.log`.
- Reversible app instrumentation verified all 14 persistence scenarios across the initial run and focused reruns. The folder-scan cases exposed a Swift access conflict while copying defaults into the library snapshot. The fix passed both scan cases with the newer tray winning and AppKit receiving input during the injected delay. The hooks were removed byte-for-byte and the rebuilt app lacks the driver marker. These runs used posted events and substituted panel results.

On the v2.0.11 code before the requested pane redesign, all 660 serial Swift tests passed in 447.839 s. The instrumented native run confirmed the grouped title clicks, distinct style-library and layer-row menus, text corner resize, the still tray on all pages and disconnected Generation. The offline options fixture showed US$0.20 at four seconds and US$0.40 at eight seconds. Cancelling both quotes left the job ledger empty and reached no credential source. The motion-tray rerun used a longer clip and passed 139 checks, including continuous playback across Styles, Batch and AI Generation and CLI plan parity.

Exposure title and arrow-key adjustments and reset passed. Posted knob drags never started AppKit tracking. On Unify, Cmd-Z restored the previous card without changing picture history. The Edit menu still offered a disabled generic Undo item, and the enabled Frame-mode slider recorded no binding writes from the posted drag. The empty tray checks reached all pages, but the simulated drop did not finish. Physical pointer, Finder drop, device output and final packaged qualification remain open.

The redesigned panes passed 46 native debug checks in `pane-verification.Gydy6b/results/debug-20261204-080449/`. Posted clicks verified Batch's preview and membership selection, Command-click and Shift ranges, the membership badge, Workflows' step browser and opening a saved workflow in Repeat. AI Generation displayed the local still and job strip at both window sizes, and a historical SVG job opened its saved PNG. The offline fixture verified the six-model limit, custom and empty lists, and a US$0.20 quote that was cancelled without submission or credential access. The rebuilt app passed the driver-marker check after hook removal. The same candidate passed 63 targeted Swift tests in `ui-panes-fast-final.log`, including SVG publication. Physical input, generated video playback and the signed package remain unverified for these panes.

| Area | Latest verified result | Outstanding |
| --- | --- | --- |
| Build and packaging | Stable debug no-ops measured under 1.25 s. The universal installer rehearsal passed on Apple silicon. Both binary slices and the packaged RNNoise resource passed inspection. | Final signed package and published download. This host cannot execute the Intel slice. |
| Geometry and colour | The 81-case level sweep completed. Decoded crop, brush and text registration passed. Original Sony RAWs, the photographed ColorChecker and limited-range Sony video passed preview/export comparisons. | Native HDR and SDR viewer scenarios passed 14 and eight checks. Recheck the final package. |
| Audio | The repair measures the delivered channel layout and sample rate. The package built and 14 selected tests passed, including loudness correction, native AAC output and limiter tests. | Live AVPlayer can return silent audio on every callback. Repair preview, surround layout, mono EQ and AAC cancellation, then repeat package qualification. |
| Export and Unify | APFS and ExFAT file-preservation checks passed, including an actual disk-full queue interruption. Repeated CLI runs reproduced plans and decoded frames for three styles. | The quit-confirmation changes passed independent review. Recheck the follow-up for uncertain swaps and finish the native interactions. |
| Editor | Signed captures cover every tab. GPU drawable samples verified the painted mask, undo and relaunch. The real quote sheet opened and cancelled with an offline catalog. | Inspector row menus, slider gestures and the connected Generation notice need native rechecks after integration. |
| Release | The earlier full CLI checkpoint passed 113 scenarios. Independent final code reviews began at `5153047` with a manifest of all 372 tracked files. | Record findings, fixes and rechecks, complete the integrated suites, then publish the verified release. |

The package built from the code at `8588b15` passed strict signing. Thirteen end-to-end CLI checks confirmed Apple Log first use, an explicit Display override, folder defaults and same-path replacement. On a mounted loopback SMB2 share, Unify exported its movie and the second attempt preserved it. The ordinary queue rendered two decodable movies under distinct names and preserved the first checksum. The 66-test camera, interruption, publication and editor selection passed in 1.665 s. See `camera-first-use.log`, `packaged-smb-wusrgzdw/result.json` and `camera-smb-final-tests.log`.

All 15 signed-package content captures succeeded, covering all 13 tabs, two Generation modes and a still. Inspection shows a decoded Batch frame, visible text selection handles, loaded style thumbnails and the Generation action row above the tray. The earlier 1280×820 Generation capture clipped the third mode row. In the `9b4604c` signed package all three rows, the selected SVG mode and Review Cost are visible together; Styles opens with Style Layers above its library. Each capture used a separate window and a disconnected catalog. Fixture-catalog references and same-window gestures need separate evidence. See `state-editor-capture-7t_9c_b9/`. See `rendered-editor-captures-5nyp3qvh/`.

The built CLI at `7260074` measured a 3.8 s soundtrack loop in a 5 s movie with two native-rate audio tracks. Two fresh processes produced identical plans. Across two loop boundaries, 18 planned beats followed the decoded clicks in a 9.708 s MP4 with 1.26 ms maximum variation around the measured 11.88 ms analysis offset. All 15 focused Swift cases passed in 41.535 s, including per-track ripple boundaries, staggered sample rates, first-block failures and cancellation. The existing CLI Beat Sync scenario also passed. See `cli-loop-edges-zxlhj29r/summary.json`, `soundtrack-integrated-tests.log` and `soundtrack-cli-regression.log`.

Independent review closed soundtrack loop drift after decoding all 20 clicks. A second fixture with every audio track starting at 0.400 s retained its leading silence and reproduced the same onset at frame 19,202 of each of three 48 kHz passes. See `finding-3-independent-recheck-1559922.md` and `all-tracks-late-x5xxvb4c/result.json`.

At `f650cb6` Lutty collects recovery locations throughout the quit confirmation and checks the identity of a displaced file before reporting its location. All 37 focused cases passed. A separate timing test retained failures from before and after confirmation through history trimming. See `quit-recovery-final-tests.log` and `quit-timing-coverage/result.txt`.

A fresh independent review closed the quit-confirmation timing, displaced-file reporting and late-name collision findings at `f650cb6`. The follow-up patch removes the second swap if staging contains an unverified item. It preserves that item, the published movie and any occupied sibling, and reports recovery. The integrated package built and 55 selected tests passed in 1.400 s. The new regression reproduced a false success on the baseline. See `final-quit-recovery-recheck.md`, `unify-ambiguous-swap-recovery/` and `ambiguous-swap-final-tests.log`.

The packaged CLI exercised Balanced, Subtle and Levels on neutral, underexposed, warm and backlit scenes. On the dark fixture they selected +1.85, +0.95 and +2.00 EV respectively. Applying a single automatic control preserved the other stored settings. See `packaged-style-auto-x1nbcs2l/summary.json`.

At `570d5e9` the package built and all 35 selected colour, optical, viewer and Auto Frame tests passed in 8.657 s. The near-blue ramp's largest measured adjacent step fell from 0.044 to 0.006. Applying the source-relative optical radius reduced the 1200-pixel preview/export fringe discrepancy from 0.37 to 0.03. Unify stills receive full-size grading; current style cards omit the optical correction. The real clip CLI returned the face-protection reason on a dry run. See `visual-scale-final-tests.log`, `visual-gamut-fringe-autoframe/REPORT.md` and `decline-reason-sfAlYy/result.json`.

The five-reference camera check passed again after the optical change, including the photographed chart (mean difference 0.001351) and limited-range Sony original (maximum difference 0). The 11 selected tests passed in 24.291 s; the workspace access guard reports zero external uses across all 127 checked members. Importing an 8.24 MB, 65-point cube took 32 ms while populating the cache and 17–18 ms in fresh processes reading that cache. See `visual-final-raw-references.log`, `visual-final-access-guard.log` and `lut-import-benchmark-9SX0S4/result.json`.

The two native v3 smoke runs used a distinct hit rectangle for each media tile and verified state changes from posted clicks. In the connected offline Generation fixture, the real quote sheet opened and cancelled, the job ledger stayed empty, and all three rows fit with a clip selected. A separate run with a simulated service error displayed two banners and pushed SVG below the visible area at 1280×820. This is a distinct state from the signed disconnected capture above. See `native-combined-v3-bin-aicd2Z/editor/debug-20261204-051914/evidence/`.

At `53f73ec` the five editor and playback fixes built and passed 177 tests. Native checks confirm that the combined service-error banner leaves all three Generation rows visible with a clip selected. Independent review verified prompt retention, the Video reference chip, SVG mode and the quote sheet. Cancel left the jobs database empty. The later Batch run command-clicked a second file into the batch while keeping the preview selection. The first paused seek used a low-level player call that left the displayed time at zero, so that run does not verify a nonzero time across all 13 tabs.

The integrated CLI at `5153047` exported the same four 44.1 kHz dual-mono fixtures used for the baseline. FFmpeg measured −14.0 LUFS and −1.3 dBTP for both Social outputs, −16.0 LUFS and −2.1 dBTP for stereo Podcast, and −23.1 LUFS and −2.1 dBTP for mono Broadcast. All four decoded files met their ceilings and landed within 0.1 LU of target. See `decoded-audio-delivery/integrated-audio-sdy86liu/summary.json`.

The Unify playback run reached the final poster and the next Play began at 0.133 s. The driver failed to locate the scrub slider. Both native HDR surface scenarios passed, including the first switch to SDR. With identical source paths in both runs, all three native plans matched exactly across the debug app, optimized app and their respective CLI binaries. The media SHA-256 values were checked before and after the second run. See `native-editor-unify-final-bin-fJ11tg/unify/compare-debug-20261204-053610-vs-release-20261204-053835.json`.

The native stack run passed 41 checks and its relaunch passed 11. A posted brush stroke changed the sampled centre from RGB (128,127,94) to (115,115,115). All three outside samples retained their prior values. Undo restored the unpainted samples. Relaunch preserved the stroke geometry, layer order and sampled drawable pixels. Pointer exit restored the committed grade without a history or Automation entry. After changing and restoring three imported styles, rereading each saved drawable at its own picture coordinates reproduced both original samples exactly. See `native-editor-unify-final-bin-fJ11tg/editor/debug-20261204-053254/` and `fable-connected-generation-tray-recheck.md`.

<details>
<summary>Earlier checkpoints and measurements, in execution order</summary>

| Item | Evidence so far | Verification still required |
| --- | --- | --- |
| 1a.1, 4–7 build measurements and tooling | `Scripts/benchmark-build.sh debug --clean --profile` measured clean Core/App/CLI/CoreTests at 32.46/50.09/35.08/48.63 seconds. Repeated Core builds took 31.02 and 0.74 seconds. CLT 27.0 can change its internal TOOLCHAINS identifier despite identical flags. Universal packaging measured 136.85 seconds cold and 1.81 seconds cached before the resource change. Core-only Geometry/Picture coverage passed 56 tests. | Recheck packaged resources and compare after the source split and weights change. Keep CLT pinned to Swift 6.4.0.34.1 / SDK 26A425. Verified opt-in LUTTY_NATIVE_DEBUG=1: eight no-op Core builds took 0.45–1.24 s, six no-op core-test builds took 0.45–0.51 s, and touching GeometryTests.swift recompiled it in 2.65 s with RNNoise reused. The default backend still awaits the upstream toolchain fix. |
| 1a.2 workspace split | The integrated split compiles. A scan of 127 widened members found zero uses outside workspace files. Core and full package builds completed in 9.65 and 26.28 seconds respectively. | Compare incremental rebuild timings and exercise the app. |
| 1a.3 RNNoise packaging | The proposed 2,849,789-byte compressed asset has SHA-256 `38d0e081c55abbe17916057a96a7b3e5bd49cc5a968189e52abe3794dbecb0b8`. The source patch applies cleanly. | Independent arm64 probes matched PCM and VAD over 60 frames. The integrated fallback sanitizes non-finite delayed samples at positive amount. Two fallback tests passed in a fresh relocated bundle without weights across mono/stereo and 44.1/48 kHz. The signed arm64 app and relocated CLI both returned a non-null RNNoise state at runtime with the expected bundle and license. Final universal packaging and Intel execution remain outstanding. |
| 1b test tiers | Integrated fast tier passed 234 tests and skipped 63 in 49.973 seconds of test execution (73.46 seconds including compilation). | The full serial run completed in 112.570 seconds with six assertions failing across three Auto Frame tests. Media-only and final integrated checks remain pending. The four-case parallel baseline passed in 28.1 seconds; the historical stall was intermittent. |

The signed arm64 release-configuration checkpoint captured seven native windows for Media, Styles, Picture, Text, Audio, Export and Generation. Each successful capture has an `editor-release-*.json` receipt and matching PNG in the verification backup. They cover the shared edit tray, Text Layers and generation layout in `72a1956`. Pointer menus, the remaining global tray work and later Style Controls still need verification.

Audio checkpoint `8b8818b` builds. Its focused 25-test run exposed two failing cases: true-peak overshoot of about 0.04 dB at the low ceiling, and the three-target loudness fixture exceeding its one-minute limit and expecting a sample peak above 0.8. See `audio-focused-2.log`. Retain these as release checks.

Unify publication checkpoint `24035c7` builds. On the disposable ExFAT volume it wrote a decodable 2.2-second 960×540 H.264 movie with AAC, then incorrectly reported that the file had been replaced. The open descriptor's inode changed at first allocation and remained stable after fsync and close. The source and destination checks need to account for that change. Staging cleanup on that volume also needs a recheck. See `exfat-r2-new.log`, `exfat-r2-unconfirmed-probe.json` and `exfat-r2-identity-probe.txt`.

The four focused Auto Frame checks passed on `ec2eee2`, including both original sharp-border regressions, the head containment suite and the new square-border suite. The shared 37-test run finished in 5.630 seconds. Eight assertions about leftover staging files still failed in Unify publication tests (`geometry-publication-checkpoint.log`). On the seven checkpoint captures the independent UX review found the transport, timeline and filmstrip aligned across all six editing tabs. Generation still needs the global tray. The review also found overlapping filmstrip labels, crop-handle interference and unclear generation controls when disconnected. One-window navigation and the text menus still need interaction evidence.

The integrated editor, viewer, Style Controls and HDR changes build together. The 64-case focused run finished in 4.742 seconds. Two failures remain: the HDR reference-white anchor differs by 0.00171 in linear light, and the generated aperture fixture retained a 0.583 red signal above its 0.12 limit (`editor-color-and-playback-tests.log`). On the Sony a7 IV RAW the three-run medians were 233.3 ms direct, 226.0 ms to fill the preview cache, 5.9 ms for a cache hit and 76.9 ms for the full-resolution region (`raw-first-open.log`).

On `e80753f` the common tray builds on all 13 pages, 12 layout and text hit-testing tests passed, and the `media_preview_layout` and `grade_and_view` CLI scenarios passed. The latter exercises both legacy style aliases and the new automatic adjustment commands. A CLI dry run measured only exposure and warmth on a real video frame. The temporary Unify gesture driver compiled and launched on its earlier checkpoint, but its in-process accessibility lookup returned just one group and missed the tab. Its 14-second parity attempt is recorded as failed. The driver was removed and the rebuilt debug binary passed the absence check.

The signed arm64 package captured all 13 tabs with a video selected. Each page in `global-tray-captures/` has a PNG and successful content-capture receipt. These are individual windows. The single-window switching and input checks remain open.

Colour, LUT and workflow checkpoints `201c8eb`, `beaed3d` and `aeec7ad` build together. In the 91-test selection, 90 passed and four luminance-order assertions failed in the remaining test (`colour-preset-workflow-tests.log`). The integrated CLI selected the expected 4,500-second start for a 600-second highlight in a two-hour source in 35.08 seconds end to end (`integrated-two-hour-window.log`). The measured search alone took 1.40 ms. Unify publication revision `958c8dc` incorporates the separate APFS writer-ownership and ExFAT descriptor-identity fixes. The standalone probe confirmed replacement and redirection. Packaged verification is in progress.

The serial `aeec7ad` build ran 470 Swift tests in 199.465 seconds, reporting 21 assertions across 12 cases. Six cases concerned staging cleanup before the `958c8dc` fix. The other six covered audio peaks and loudness, the HDR white anchor, clean-aperture pixels, colour-ramp luminance and the YouTube codec expectation. The YouTube test now explicitly requests H.264 for its compatibility path, and CLI acceptance checks require HEVC for the default. Per-case results are in `wave3-test-outcomes.json` with the full transcript in `integrated-wave3-full.log`.

Unify publication at `958c8dc` passed 32 focused cases in 1.096 seconds. The signed arm64 CLI wrote a decodable 2.2-second H.264/AAC movie to a mounted ExFAT image and returned `E_EXISTS` on the second attempt. The original checksum held. The independent review accepted the APFS cleanup and ExFAT false-failure repairs. It found remaining work on draft-file ownership, cancellation during a long copy and reporting partial outputs. First-chunk soundtrack validation now reads from the same PCM stream used for mixing. Twenty-four focused editor and soundtrack cases passed.

The full CLI run before the latest repairs had 107 passes and six failures. Five reproduced scenarios passed against the packaged R3 build with the updated YouTube expectations. The sixth exposed a genuine workflow bug: replay cleared draft quality and doubled both frame dimensions. Commit `5e5a697` preserves the caller's quality choice. All four Unify Automation CLI scenarios then passed. The optional comparison against original Sony RAWs and the bundled Rec.709 video found one remaining a7 IV preview difference (mean 0.02448, limit 0.02). See `camera-fixtures-codec.log`. A fresh-process import of a 6.59 MB, 65-point cube took 0.188 s on cold cache fill and 0.056 s on the first disk-cache hit (`lut-cache-timing.json`).

The December 4 debug and signed-release CLI checkpoints reproduced all three canonical reference plans across four fresh processes per style. Their decoded RGBA frames at 2 s matched exactly for Night Vibe, Before / After and Beat Sync. The evidence is in `debug-release-unify-parity.log`. A host capability check found no mounted network filesystem and Intel execution returned “Bad CPU type in executable”. The universal package can still be checked for its Intel slice on this host.

The full integrated CLI suite then passed **113 scenarios with zero pending and zero failures** against the binary built at `5e5a697`. It covers the two YouTube presets, the new Unify workflow grades and rendering, missing and cancelled outputs, global layout, and style aliases. See `post-workflow-full-cli.log`. The native source revision has since advanced, so this checkpoint still needs a final-candidate rerun.

Draft ownership and interrupted-copy reporting are integrated at `e8ac8c0`. The standalone filesystems checks exercised APFS and ExFAT, including a competing file at the destination. An interrupted exclusive copy identifies the path to inspect. The ordinary export and queue adopted exclusive publication in `66daab6`. The integrated publication run reported 51 tests in 2.307 s and passed, with the mounted-volume test gated for a separate run (`dec04-publication-integrated.log`). A packaged filesystem check and fresh independent review are pending.

The HDR fix in `dda75da` keeps the original 0.0001 reference-white tolerance. A decoded off-centre aperture with a neutral border distinguishes framing errors from subsampled colour bleed. In `3271ea1`, the cached RAW preview develops at twice the preview size before a Lanczos reduction. The standalone a7 IV comparison went from 0.0229 mean error to 0.0088, at an additional 30–60 ms per cold open. The fixture manifest identifies both original Sony RAW files and the graded-video derivative by checksum. A cleared Sony camera-original video and a photographed reference chart are outstanding. The integrated 33-test viewer run passed in 22.476 s (`dec04-viewer-integrated.log`). The a7 IV mean fell from 0.02448 to 0.009397 (0.002790 after a two-pixel blur). The RX100 V mean was 0.000863 and the Arena Cove decoded video matched exactly. The original HDR white anchor, off-centre clean aperture, exported ProRes comparison, EDR-light and BT.1886 pixel tests all passed.

The stable native debug backend rebuilt the split app in 2.50 s after touching WorkspaceLoading.swift. Unchanged runs on either side took 0.44 and 0.46 s. The post-split `loadVideo` frontend timing was 38.09 ms versus 33.34 ms in the earlier whole-file Swift Build profile. Auto Frame’s edge scan fell from 2252.86 ms to 21.82 ms across those profiles. Logs are in `post-split-WlftYE/`. The real default CLI build entry passed both contract cases. With the improved RAW develop the a7 IV first-open medians were 255.0 ms direct, 285.1 ms to populate the cache, 6.6 ms on a hit and 92.6 ms for the full-resolution region.

The packaged ordinary CLI queue exported twice to mounted ExFAT, preserved the first movie’s checksum and published the second with a new name. The direct production test decoded its ExFAT export and passed in 0.263 s. Queue crash recovery also passed. Receipts are in `ordinary-exfat-WAdQPB/`, `ordinary-exfat-swift.log` and `ordinary-queue-recovery.log`. Independent review at `3c96c95` accepted the observed publication and deterministic mixed-rate analysis paths. Its remaining findings cover repeated draft cleanup, ordinary export cancellation reporting, the loop period of soundtracks whose picture outlasts audio and two replacement errors whose cause can be lost during cancellation.

Style reload and the corrected lightness regression passed the 61-test run at `d1b697b` (`style-reload-integrated.log`). It covers technical and creative LUT replacement in decoded exports and preserves the loaded revision when a file disappears or becomes unreadable. Native app refresh remains under verification. The near-blue extreme-control ramp still shows an abrupt green-channel change between adjacent samples (`visual-luminance-lut-hot-reload-report.md`).

All four additional geometry regressions at `33d98df` passed in 8.196 s. The generated clip showed a face in one sampled frame across a cut and refused a crop that lost it. The 1280×720 single-GOP analysis took 1.366 s. Five in-process cancellations returned within 15 ms. Both decoded ProRes geometry variants kept the brush, reference marker and caption within the test tolerances. The reduced RAW fringe test also passed. Small style thumbnail and Unify still corrections remain under investigation (`geometry-evidence-integrated.log`).

The packaged CLI encountered real ENOSPC on ExFAT with 49,152 bytes free. The volume paused, the original 145,256-byte movie decoded and retained its SHA-256, and the failed job named its zero-length destination. Sixteen focused checks passed following `4fc6c56`, including partial writes that retained bytes. Receipts are in `verified-disk-full-al8ycg0w/` and `partial-errno-focused.log`.

The native editor driver v2 launched a key window and clicked two tabs. Eight smoke assertions passed in 5.2 s. The selector click landed on an empty part of the filmstrip while the expected file was already selected. File selection and continuity across populated tabs still need a click that changes the selection in one window. See `native-driver-v2/runs/debug-20261204-044647/` and `fable-ux-native-recheck/REVIEW.md`.

The universal checkpoint at `c4b2d00` passed strict signing checks, contained both arm64 and x86_64 executables, and included the compressed RNNoise model and its licence. A local rehearsal of the installer verified a fresh install, a checksum refusal that preserved the prior installation, and an update. It used a local download and private Applications directory. See `universal-major-checkpoint/verification.json` and `installer-rehearsal-JxqL7b/result.txt`.

The opt-in five-file comparison passed in 16.938 s. The limited-range Sony a7S camera-original clip matched exactly and the Sony a7R IV photograph of a physical ColorChecker had mean preview/export error 0.001351. Both are fetched into the ignored build folder. The FFmpeg sample is for local testing and its redistribution rights remain unverified. See `recovery-and-camera-integrated.log`.

The full Swift checkpoint built at `9ee1da2` ran 515 tests in 252.676 s. Two audio cases failed with five assertions, including one timeout. A separate decoded AAC check reproduced a three-LU mono delivery shortfall with two targets. See `current-suites-o5bYLe/swift.log` and `decoded-audio-delivery/before-audio-repair-47r4l1w9/summary.json`.

</details>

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

#### Measured: changing build flags recompiles everything, including the 15 MB C file

On 4 December the same unchanged tree was built several times in one shared build folder, and the commands were timed:

| Build | `rnnoise_data.c` recompiled | Time |
|---|---|---|
| `swift build`, right after a test build | yes | 16 s |
| `swift build` again, same flags | no | 0.2 s |
| `swift build --build-tests -Xswiftc -plugin-path …` | no (Swift rebuilt) | 23 s |
| `swift build` again, without the plugin flags | yes | 53 s |
| `swift build -Xswiftc -plugin-path …`, after the build above | yes | 14 s |
| the same command again | no | 20 s |

- **Cause: the flag set changed between commands.** `swift test` needs `-Xswiftc -plugin-path …` for the macro workaround, and plain `swift build` was run without it. SwiftPM treats a different flag set as a different build configuration, so each switch recompiles the whole package, including the unchanged 15 MB `rnnoise_data.c`. The previous `AGENTS.md` commands made this happen every time someone built and then tested.
- **Separate build folders made it worse.** Every agent with its own `--scratch-path` compiled everything, including the C file, from nothing.
- **A no-op build still took 20 s** with the plugin flags and nothing changed. Investigate why: possibly plugin or test-discovery steps that rerun, or a file that is regenerated on each build.
- **Fix:**
  1. Every build and test command in a worktree must pass exactly the same flags. Put them in one wrapper (`Scripts/build.sh` / `Scripts/test.sh`); `AGENTS.md` now uses one shared flag set.
  2. Better, remove the need for `-Xswiftc` by fixing the toolchain (full Xcode or a pinned toolchain).
  3. Move the RNNoise weights out of C source, as below, so a rebuild never recompiles 15 MB.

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

Checkpoint CLI verification against the integrated debug binary: `python3 Scripts/test_cli.py --suite full --cli .build/debug/lutty-cli` passed 109 scenarios with zero pending and zero failures (140.12 s). The Sony a7 IV fixture passed its SHA-256 check. Repeat on the release candidate after remaining changes.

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
  - **Verified on the integrated build.** Generation Tint, all four Unify tone controls, matching-aspect padding, transparent TIFF/PNG matte borders and selectable colour fill have passing regressions. The matte always reserves its border, including on matching frames. The Oklab Saturation and Vibrance changes pass neutral and skin-protection tests. The corrected luminance-order test passed on the integrated Oklab kernel. The near-blue gamut transition remains under investigation.

- **Geometry and lens: stopped before it reported.** Its edits are merged because the package builds, but nobody has reviewed them and its tests have not been run since. Changed: `Geometry.swift`, `GeometryTests.swift` (+604), `StyleBrushCanvas.swift`, `CropOverlay.swift`, the geometry section of `PicturePanel.swift`, `Viewer.swift`, and geometry CLI commands in `WorkspaceOperation.swift` and `UIActions.swift`. To do:
  - Review the diff against `2e04959`.
  - Run `GeometryTests`. The integrated serial run exercised the embedded lens profile on the Sony RX100 V Flower RAW. It verified a measurable pixel difference on toggling correction and separate cached developments (0.661 s).
  - Confirm brush masks, text and style layers stay registered after rotate, straighten and perspective.
  - Check resampling edges and lens maths.
  - Check preview/export parity.
  - Check undo, automation replay and CLI parity.
- **Auto Frame checkpoint (217d102).** The nine-scene level sweep completed all 81 cases. The 63 reference-scene analyses yielded 45 detections (44 within ±0.3°, worst 0.4°) and 18 abstentions. There were zero false corrections on directionless or upright scenes. Results are in `level-wave2/summary.json` under the v030 issue verification backup. The asymmetric panel, single-boundary crop and nonempty head fixture failed at that checkpoint and subsequently passed at `ec2eee2`. Per-target replay, cancellation, back-facing head protection and cross-sample head protection passed focused tests.
- **Auto Frame at the original handoff.** Its edits are merged because the package builds, but nobody has reviewed them. `AutoFrame.swift` grew by about 1,000 lines. To do:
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
  - RawTherapee HSV Equalizer is unsupported. See the type 3 curve update below.
  - Lightroom HSL and darktable colour balance are approximations.
  - Adobe's Highlights, Shadows, Clarity and Dehaze are undocumented local operators.
  - CLF/CTF is baked to a sampled 3D LUT bounded by its input domain.

**Verified on the integrated build.** The LUT model, neutral-ramp diagnostics, technical 3DL and Hald imports, and binary parse cache passed the focused LUT suite. The Lightroom, RawTherapee and darktable fidelity suites passed, including TV-4, TV-5 and TV-6 cases for the supported operators. Type 3 RawTherapee curves are now supported. Approximated and skipped preset operations are reported separately. The integrated hot-reload tests also covered replacement and deletion of a LUT used by an open grade. The native viewer refresh remains a separate check.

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

**Verified on the integrated build.** The encoded HLG/PQ reference-white comparison, HLG output round trip, P3 profile and 16-bit PNG, YouTube ten-bit default and high-frame-rate bitrates, and content-complexity ranking and target-size planning passed. Explicit YouTube H.264 delivery also passed with audio and the full timeline. The original SDR reference-white anchor passed after deriving the shoulder knee from the reference white and peak. Native EDR display observation is pending.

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

The README update was checked against PictureAdjustments, AudioEditing, AudioLoudness and AudioProcessing on the v0.3.0 branch. Recheck its descriptions when the colour and audio follow-on changes land.

- **README.md** (documented for the integrated baseline)
  - Picture: Black Point, Vibrance, Tint and Definition.
  - Exposure, warmth and tint act on scene light for log clips.
  - Grain is animated in video and deterministic in stills.
  - Glow is highlight bloom.
  - The vignette is centred on the delivered frame.
  - Behaviour of Loudness Normalize (−16 LUFS target plus a manual trim), the limiter, and the output meters versus the source waveform.
  - Mono mute behaviour.
- **CLI.md** (integrated baseline fields, formats and export behaviour documented)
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

Resolved for v0.3.0, with reversible decisions for the future feature plans:

1. **Toolchain.** Use Command Line Tools 27.0 with the compiler and SDK build pinned by the release wrapper. The measured universal build passed signature and architecture checks.
2. **Model host.** Use versioned assets on the existing Lutty GitHub Releases repository, with a per-asset SHA-256 in the corresponding shipped manifest. The existing v0.2.0 release confirmed that this repository serves versioned assets. The host choice does not publish any model.
3. **Music separation.** Exclude SCNet and HTDemucs checkpoints from v0.3.0 distribution. Revisit with documented commercial redistribution and training-data provenance.
4. **Shot detection.** Exclude the TransNetV2 checkpoint from v0.3.0 distribution. Retain classical shot detection in the feature plan.
5. **Semantic search.** Exclude OpenCLIP checkpoints from v0.3.0 distribution. Retain the filename and Vision paths in the feature plan.
6. **Sky and licence plates.** Keep the prompted selection and manual tracked redaction fallbacks in the feature plans. Defer automatic models until their provenance and in-domain accuracy are verified.

No SCNet, HTDemucs, TransNetV2 or OpenCLIP checkpoint is declared in the baseline package. These choices settle the release decisions listed here. The numbered feature plans describe future implementations.

## 6. Housekeeping

- Backups of the pre-merge work are in `/Users/michael/repo/lutty-backups/`. Keep them until `main` has passed a full test run.
- The merged `geometry-plans` worktree was backed up, compared and removed. Its branch was retained. See `merged-geometry-worktree-FNChYL/`. Two running CLI processes still use the merged `log-rendering` tree. It remains in place until those processes exit. The main checkout’s untracked `.claude/` is preserved.
- The recovery worktree `~/Library/Caches/lutty-unify-recovery-20261203` (branch `recovery/unify-core-20261203`) is merged into `main` through `c07c9f1`. The Unify thread owns its clean-up.

## 7. Unify generator

### Playback, storyboard and controls

The first playback/recovery implementation builds in the whole package (19.07 s). The signed arm64 release-configuration checkpoint at 81e314b produced a native content capture with seven populated picker posters (checkpoint-unify.png in the v030-issue-verification backup). Populated storyboard, gesture/audio and VoiceOver checks remain open. The coordinator process lacks macOS Accessibility, event-posting and Screen Recording access.

- Connect the storyboard timeline to draft playback. The time readout and selected tile should follow the player, the play control should reflect playback state, Space should toggle playback on Unify, and reaching the end should return to a useful still.
- Surface frame extraction errors per item with a retry action. Moving a file after analysis can leave the preview waiting for a frame.
- Make Before / After easier to read on short shots. Allow time to see the original after the incoming transition and keep both labels legible on bright backgrounds. Check posters against the outgoing transition so a short segment's thumbnail represents its own shot.
- Distinguish source order from timeline position when cards are present. Make full transition and look names available when storyboard captions truncate.
- Offer soundtrack selection beside the Beat Sync toggle. Revisit whether explicitly chosen comparison and beat-sync overrides should survive switching styles. Today the documented style-selection action restores recipe defaults.
- Connect the browser search field to the standard search shortcut. Make retained selections from earlier folders easier to find or remove. Repeated paths currently contribute a single source, following batch manifest conventions.
- Improve native capture readiness so a populated Unify library waits for visible posters. Exercise drag and drop, the native save dialog, quit/cancel, Reveal in Finder and VoiceOver in an external macOS UI session in addition to the in-process native-window checks.

### Source changes, resource usage and output

- Invalidate analysis and preview caches when media, a soundtrack or an imported LUT changes on disk at the same path. Prune obsolete grade revisions and their audio envelopes. Verify a shorter replacement clip and a new soundtrack beat grid on returning to the tab.
- Keep long-clip planning off the main actor and reduce the cost of the loudest-window search. Measure with a two-hour clip and a 600 s cap. Reduce storyboard rendering work when only pacing changes.
- Isolate draft directories across running app instances. Review undo/redo on the Unify tab so changes to a hidden editor grade cannot leave its storyboard stale.
- Present a nominal integer fps in CLI output when AVFoundation reports a value such as 29.999998 for 30 fps, while preserving genuine fractional rates.
- Check exclusive movie publication on removable and network volumes with different rename semantics. Exercise RAW lens correction with a supporting camera fixture and listen across cuts inside an edited clip.
- **Long-reel storage evaluated.** At the writer’s configured H.264 rate and stereo AAC rate, a 30-minute 1080p reel targets approximately 2.29 GB and 4K targets 9.04 GB, before container overhead. A local staging file and a destination copy may coexist during publication. Actual usage varies with the encoder and the filesystem. Keep the existing 30-minute warning and the two-hour target-length range. No additional source-count cap is needed for this release.

### Test concurrency

- Investigate the default-parallel Swift test stall under macOS AVFoundation. The integrated run exceeded both 60 s and 240 s. Samples captured concurrent sample-buffer reads in the Beat Sync and loudness tests. All three passed when isolated and run serially. Keep the explicitly serial command as the reproducible full-suite check. Commands, timings and unfiltered log locations are in [UNIFY-RESUME.md](UNIFY-RESUME.md).

**Filesystem evidence.** A disposable 64 MiB ExFAT disk image was mounted for the arm64 checkpoint. Exclusive rename rejected an occupied name with EEXIST, and both exclusive rename to a free name and atomic swap returned ENOTSUP. Hard links also returned ENOTSUP. The end-to-end CLI movie export to a free name failed with an unsupported-operation error. Ordinary APFS results do not qualify ExFAT; verification on a network share is also still pending. Evidence is in `exfat-new-name.log`, `exfat-probe.log` and `exfat-exclusive.json` in the verification backup.

On the packaged December 4 checkpoint, an ordinary production render and two queue publications succeeded on ExFAT, including decoded video and preservation of the first output. A separate mounted loopback SMB2 share reproduced a genuine failure: the encoder reported that its staging movie had changed, and a hidden staging directory survived. Its backing files and mounted CLI receipt are in `loopback-smb-u1ul9H/`. A saved file on a same-host network share exercises SMB semantics. Hardware disconnection and a separate NAS remain unverified.

### Final review follow-up

- Exercise clearing and retyping both card titles in a native window, including whitespace and a narrow inspector. Confirm the inline warning wraps and the last valid plan and draft remain usable. Test what happens if the underlying title changes while a field is blank.
- Drive forward, backward, onto-last and trailing-slot drops with a real drag gesture. Check the hover highlight, cancelled gestures and provisional tiles. The recheck confirmed the ordering code and the visible end slot; the native driver invoked the reorder model directly.
- Capture the default first poster with an opening title card and after a restyle. Check the Frame/Draft switch itself during playback and listen for the pause. The first-photo preview and pausing from a storyboard click passed in the native window.
- Simplify the nearly duplicate empty-selection hints and verify the final shipped window against the screenshots in the closeout record.

### Handoff after the final fixes

- Regenerate the native and CLI Beat Sync fixture outputs using binaries containing `819db17`. Repeat the exact plan comparison across debug and release; the nine focused tests passed. The repeatability test alone also passed on the old code, though the new resampler and FFT-alignment tests cover both causes. Check multi-track soundtracks with different native sample rates and investigate the same AVFoundation conversion pattern in clip analysis and audio mixing.
- Run the full serial Swift and CLI suites on the final merged revision. The last full runs (246 Swift tests, 109 CLI scenarios) preceded the last UX, beat-analysis, export-safety and concurrent main changes. Repeat the two existing Beat Sync fallback and tempo tests after soundtrack validation changed. Regenerate the release app bundle and evidence from that revision.
- Verify the native quit confirmation, waiting for draft and export cancellation, save-panel replacement authorization and protected input handling in the running app. Eight focused safety tests passed for `d6c86bb`. Check the final committed tests against the tested snapshot and obtain an independent code recheck of the export and beat-analysis fixes.
- Exercise replacement on filesystems without atomic swap. The identity-check/rename fallback has a race window. Review the state shown when the destination changes mid-render and a completed movie is redirected to another name, and the wording when only a draft is active at quit.
- Review redundant input protection and the cost of validating the soundtrack on every plan when addressing cache invalidation.
- **Completed:** inspected and removed the disposable Beat Sync worktrees `iso` and `iso-old` at `9a9757d`. Their native-rate/FFT and repeatability-test changes are preserved as binary-capable patches in `/Users/michael/repo/lutty-backups/v030-issue-verification/`. Both patches passed reverse application checks against their original trees. Neither tree had untracked or ignored files, and both directories were verified absent after removal.

## 8. Editor workflow and layout requested during the v0.3.0 cycle

| Issue | Acceptance check |
| --- | --- |
| Brushing with a style clears preselected styles. | Stack two distinguishable looks, brush with a third and inspect the pixels inside and outside the mask. Existing layers retain their order, strengths and masks through brushing, undo, save and reopen. |
| Hover previews appear to replace the selected stack. | Audition a tile over an existing stack. Keep the current grade and masked layers visible, avoid doubling a look already in the stack, and restore the exact committed state on pointer exit. Hover creates no history or Automation entry. |
| The tray beneath the preview changes between tabs. | Use one shared left-hand workspace component for the preview, transport, timeline and media selector. Switching tabs preserves their location, media selection and playhead. Check still, video and empty states, including how tabs with their own working surface fit the shared layout. |
| Move Picture Controls to Styles and rename them Style Controls. | Leave crop and geometry accessible in Picture. Give the adjustment sliders finer control near neutral while preserving the full range, saved values, reset and numeric precision. Verify small movements and keyboard adjustments. |
| Add automatic Style Controls. | Provide a default and selectable alternative heuristics for exposure, temperature, brilliance and other supported controls. Test neutral, underexposed, backlit and warm scenes. Show editable results and support undo, Automation and CLI replay. |
| Move Style Adjustments into context menus. | Right-click a style in the library or a specific row in Style Layers to reach the same adjustment actions for that target. Keep the layer list visible and preserve other layers. |
| Move Text Adjustments into context menus. | Right-click text directly in the preview or its row in Text Layers to edit the same overlay. Verify target selection with multiple overlays and preserve direct positioning and resizing. |
| Put AI Generation controls in the standard right inspector. | Show generated files and job history on the left. Verify Video, Image and Clean Up, the six-model limit and custom choices in Settings, reference handling and cost review with cancellation. Keep historical SVG results and CLI SVG generation available. |
| Give Batch, Workflows and Repeat the same inspector layout. | Use the left Batch browser to preview assets and choose a batch independently. Verify filter and range selection, including selected items hidden by a filter. Browse saved steps or the Repeat draft and run results on the left, and check the corresponding actions in the inspector. |

These items require implementation, native evidence and independent UX review before closeout.

**Native capture recheck.** The independent UX reviewer confirmed five fixes on the signed December 4 editor package: the scroller clears filmstrip labels, all eight crop handles are clear of preview buttons, duplicate style names show their origin, Generation has one connection action, and the disconnected mode rows explain how to load models. The common tray aligns on the ten captured clip pages. Filmstrip filenames truncate more often in the narrower tiles, and Review Cost requires scrolling when a clip is selected. Text selection chrome, Batch video, style thumbnail readiness and connected Generation remain native acceptance checks. The review and crops are in `fable-ux-recheck/REVIEW.md`.

The native stack and relaunch scenarios passed 27 and seven checks. Posted pointer events opened style menus and painted a third layer over two existing looks. Four sample points in an export render confirmed the mask changed pixels inside the stroke and preserved the reference render outside. The capture showed a black preview, so the on-screen result remains unverified. Undo and redo restored the stroke count. After relaunch, layer IDs, strengths, order, mask kinds and stroke counts matched. Pointer hover preserved the stack, avoided doubling, and restored the committed style layers on exit. Hover during painting used a direct handler call. The populated tab, empty drop, row-menu, slider and Generation scenarios require fresh input evidence. See `native-driver-v2/runs/debug-20261204-044709/SUMMARY.md` and `fable-ux-native-recheck/REVIEW.md`.

The same-window native run at `44d7ffd` scrubbed to 1.0 s and retained that value on all 13 pages. Batch Command-click changed membership and preserved the preview. All 42 LUT reload checks passed, including the restored drawable samples. The controls and text scenarios still exposed inspector hit-testing and focus faults. With a reference, a clip and a connected service notice, only 8.5 of the SVG row’s 59 points were visible. The play-while-switching assertion compared playback against a stale read after an internal seek. Its subsequent samples advanced steadily. The verification driver now resets with the normal scrub entry point. See `native-editor-followthrough-Zvuguv/results/debug-20261204-054920/`.

## 9. Final whole-codebase quality sweeps

Run these sweeps on the integrated release candidate after the preceding implementation work and before merging, pushing and publishing v0.3.0.

The review baseline is `5153047`. The Unify, publication, CLI and tooling review covered 77 of the 372 tracked paths. Its coverage records match their Git blobs. It confirmed the ambiguous-swap repair and reported 16 findings. The highest priority is an Apple Log clip introduced by a batch manifest in a fresh workspace receiving the Display input. The remaining items concern HLG bitrate budgeting, queue and recipe recovery, error propagation, CLI cancellation and wait deadlines, stalled writers, long-reel lookup cost, draft ledgers, shared file publication, the build wrappers and interrupted installation. Findings F1–F16 each have a reproduction or source trace and a completion check in `quality-sweep-coverage/5153047442259a17375434c30f1dcec1be550197/review-unify-and-publication/report.md`.

The other three reviews recorded 54 audio/vendor, 93 native app and 148 picture/media/workflow/documentation paths. All 372 path and blob pairs matched the inventory. The four reports identify 67 findings at this checkpoint. Audio findings include a real AVPlayer returning zero frames on every oversized pull, incorrect named surround mapping, ineffective mono EQ and an unbounded AAC calibration cancellation path. The native app review identified three ways to lose saved work during restore, quit and relink. Media findings include Generation accepting an unrelated destination file, dropped MKV leases and divergent crop recipes. The picture and workflow review reports targeted close reading of its largest files. Detailed line-by-line inspection and independent rechecks remain open. The per-finding acceptance checks are in the corresponding `review-*/` reports beside the inventory.

On the optimized build the four decoded AAC cases met their peak ceilings and landed within 0.1 LU of target in 3.08 s overall. Two 24-second mono Social exports took 1.59 and 1.72 s with calibration, compared with 0.93 and 0.98 s on the earlier build. These timings cover a single fixture on Apple silicon. The four concurrent reader cases passed in 25.5 s. See `audio-timed-package-uhNtKu/`.

The full Swift run at that revision exercised 556 tests. One test still required the former error type for an occupied destination. The actual error carried errno EEXIST and the attempted URL. All 113 CLI scenarios passed. At `1e392ad`, the updated Swift regression passed in 0.546 s after the package built. It checks the collision type, path, errno and original movie bytes and identity. See `integrated-candidate-5153047-iPxgQc/` and `unify-collision-contract/media.log`.

The next full checkpoint at `f4ca4b6` passed all 556 Swift tests in 395.034 seconds and all 113 CLI scenarios. See `post-collision-suites-9Je3PZ/`. These runs precede the quality-sweep repairs.

A follow-up manual review inspected all 7,315 lines of the eight preset and LUT files at the pinned review baseline. Its 14 additional findings include a PP3 diagnostic that can terminate import and omitted highlight compression at zero exposure. The 63 coverage intervals and individual acceptance checks are in `manual-preset-detail/` under the review inventory. Repair and verification remain in progress.

The integrated package built with the delivery, publication, editor, persistence, Unify, audio and recipe fixes through `38697c1`. The first 21 recipe, legacy style and editor policy tests passed. Offline installer and build-wrapper checks exercised lock contention, interrupted upgrades, executable selection and packaging without the optional 33 MP RAW. See `quality-recipe-audio-build-R9tJNY/` and `quality-shared-build-pDQuzH/installer-check.log`.

The manual colour and roadmap audits closed their assigned reading ranges at the baseline: 4,904 lines across 11 render-related blobs and 6,315 lines across 22 planning blobs. All intervals matched the Git objects. The colour audit reported eight product findings and two incomplete pixel assertions. Their runtime qualification is pending. Five documentation inconsistencies and 16 future design findings are addressed in the planning files at `c0209ca` and `dbfe6e8`. These include faces visible only between detection samples and cross-process cache reclamation. Both apply to proposed features.

The integrated quality checks passed 92 fast policy tests, 14 media/pixel tests, 27 Generation tests, 13 reel tests, six media audio-routing tests, 14 audio lifecycle tests and four written-audio tests. All four new recipe CLI cases passed after fixing two fixture setup errors. The occupied-file, queue recovery, manifest-only Apple Log and 14 CLI Unify scenarios passed. See `quality-recipe-audio-build-R9tJNY/verification.log` and `recipe-cli-rerun.log`. Following the LUT merge, all 47 selected preset/CLF tests passed in 4.248 s at `fbb06b2`. See `quality-preset-integrated-YFnvii/fast2.log`.

At `8cec80a`, native tests confirmed the 13-tab tray and playback sequence (132 passes), the connected Generation composer and cost sheet (51 passes), and the Keep/Stop choices with process exit during active draft and export work (12 and 13 passes). Posted right-clicks opened the Style Layers and Text Layers row menus. A distinct library-tile locator is needed for the duplicate-style submenu. The slider drag and keyboard update remain unverified. Four sampled handle centres were white in the text window composite and coloured in the underlying Metal drawable. Unify card Undo and storyboard slider interaction still require native evidence. See `quality-native-retry-S8e0ze/`, including `text-corner-check.json`.

The independent F1–F16 recheck at `dbfe6e8` accepted the manifest-only Apple Log fix and the verified-publication recovery path. Release remains open for preserving a readable recipe on volumes without exclusive rename, cancelling tag inspection and named-file input, and proving installer staging ownership. It also identified a main-thread wait for a recipe lock, repeated plan validation for uncached posters, a draft left after a failed ledger write, and local scratch exhaustion affecting multiple destination volumes. See `independent-quality-publication-recheck/report.md`.

1. Independent Codex `gpt-6.2-astra` reviewers at high reasoning effort review all tracked code, including the app, core, CLI, vendored integration, tests, build scripts, installer and release tooling. Record the reviewed commit and coverage by path.
2. Run an architecture sweep for duplicated responsibilities, unnecessary complexity, unsuitable implementation choices and inconsistent contracts across modules. Run a detailed sweep for local duplication, correctness, error and cancellation handling, resource lifetime, performance and gaps in verification.
3. Record each finding with its location, impact and verification criterion. Implement every confirmed finding. Assign changes with UX or UI implications, including visual and audio behavior, to `claudeAgent` `claude-opus-5-5`. Assign all other implementation to Codex `gpt-6.2-sol` at high reasoning effort. Split mixed findings by responsibility.
4. Integrate the fixes, record the fixing commits and test evidence, and obtain fresh independent Astra high rechecks. Use Fable UX review with native app evidence for experience changes. Repeat review and repair for remaining findings, then run the final serial Swift suite, full CLI suite and packaged release checks on the candidate to be published.
