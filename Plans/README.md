# Lutty feature plans

The [development handoff](development-resume.md) records the v0.7.0 baseline, the Mac mini build setup and the first remaining slices.

The roadmap groups related features and the five closing passes:

- Plans 22, 53, 54 and 70 turn a folder of clips into finished films. See [Folder to film](#folder-to-film).
- Plans 13, 71 and 90–93 make everyday editing faster. See [Workflow speed](#workflow-speed).
- The [UI foundation proposal](ui-foundation-proposal-NEXT.md) records the architecture review. The owner approved it on 5 Dec 2026, and workstream F is implementing it. Slices A, B, G, D, C and E are done.
- Plans 80–83 add one Record tab with Capture, Composite and Stream subtabs, for recording, multi-source videos, meeting recordings and presenting live into calls. See [The Record tab](#the-record-tab).
- Plan 94 lists macOS system features to adopt, where each goes, and what is deferred until Lutty is properly signed.
- Plans 95–99 are closing passes run after the features: CLI parity, settings, UI polish, help and tutorials, and a final robustness, performance and code quality pass. See [Closing passes](#closing-passes).

Sizes describe implementation scope. **S** is a narrow change, **M** is a few coordinated PRs, and **L** is a multi-stage change with persistence, pipeline or platform work. A dependency listed as optional adds integration after both plans land.

## Next

The next backlog includes the remaining workflow plans, the selected editing and ML work, and Composite and Stream. The [UI foundation proposal](ui-foundation-proposal-NEXT.md) and the remaining Generation and Workflows layout changes (plan 57 slice E) were approved on 5 Dec 2026 and are in progress. Plans 96–99 keep their closing order. The [quick workflow additions](../NEXT-FEATURES.md#next-workflow-additions) are tracked in the implementation notes.

| Plan | User value | Primary UI | Models or APIs | Plan dependencies | In-flight prerequisites | Size |
|---|---|---|---|---|---|---|
| [00 · On-device ML foundation](00-ml-foundation-NEXT.md) | Install local models and manage analysis from one place. | Settings › Models, inline prompts, Jobs | Core ML, URLSession, SQLite, Apple asset APIs | — | Stage 1 model store hardened & Settings › Models landed; ModelRuntime + AnalysisArtifactStore next | L |
| [10 · Smart Masks](10-smart-masks-NEXT.md) | Isolate a person, subject or clicked object for a style. | Styles › Style Layers › Mask, viewer prompt overlay | Vision, Apple SAM 2.1 Small Core ML | 00; 30/41 optional for cuts and stabilisation | Stage 1 (Vision Subject/Person, CLI, SwiftUI) landed; Stage 2 Click (SAM 2.1) & Stage 3 video tracking next | L |
| [11 · Depth Effects](11-depth-effects-NEXT.md) | Add depth-based blur, haze and masks. | Picture › Depth Effects, Styles › Mask | Depth Anything V2 Small Core ML, Vision flow | 00; 10 for Depth mask; 30/41/61 optional | B3 scene spine, B8 HDR, B11 parity | L |
| [31 · Shot Matching](31-shot-matching-NEXT.md) | Match a shot’s colour and exposure to a reference with editable controls. Stages 1–4 implemented, reviewed and verified on `ws/b-match-brushes-stabilise` (HLG/PQ transfer & 3-zone split-toning follow-up next). | Styles beside Auto, viewer reference comparison | Oklab/MKL, Accelerate, Vision faces | 00; 30 for per-shot attachment; 60 optional | B3 Oklab and scene spine, B5 input LUT classification, B8/B11 | M |
| [33 · Custom adjustment brushes and media tray](33-style-controls-brushes-and-media-tray-NEXT.md) | Paint slider settings locally, edit RGB by tonal range and choose when to show the media selector. | Styles inspector, Style Library and shared tray toggle | Core Image, existing brush masks and style layers | 10 optional for additional masks | Compare compact layouts and confirm scene/display parity | L |
| [41 · Stabilisation](41-stabilisation-NEXT.md) | Smooth handheld video or lock framing while controlling crop loss. | Picture › Stabilisation and viewer crop guide | Vision registration/flow, optional VT flow, Core Image/Metal | 00; 40 for optional VT wrapper; 10/11/12 share geometry, 30 for cuts | B3 scene geometry, B4 crop/texture, B9 clean aperture, B11 parity | L |
| [42 · Speed Changes](42-speed-changes-NEXT.md) | Retime, freeze or conform high-frame-rate footage. | Segment Speed badge and Freeze action | AVFoundation, AVAudioUnitTimePitch, plan 40 interpolation | 00; 40 for optical flow; 20/30/32/61 integration | Rational time and frame policy; B7 audio, B9 reverse/preview, B11 parity | L |
| [51 · Batch Culling](51-batch-culling-NEXT.md) | Review bursts, find weak frames and mark picks. Stages 1–4 (library marks with undo, `CullAnalyzer` v2, Accelerate `CullGrouper`, Media › Cull UI, `media cull` CLI, `Cull a Shoot` tutorial, and `Scripts/cull-metrics-probe.sh`) are built; `Quality`/`Group` sort, Compare Best zoom/pan, and live GUI/footage tuning remain open. | Media › Cull, viewer loupe, Batch marks filter | Vision, Core Image, Accelerate | 00; 50 optional shared prints and search | B3/B8 neutral previews, B9 viewer/loupe | M |
| [53 · Capture Metadata, Grouping and Clip Versions](53-capture-metadata-and-clip-organisation-NEXT.md) | Sort and group by capture date, named place, length and camera; stack duplicate and trimmed copies; flag junk clips. Milestone 1 (in-app version stacks, ShazamKit + envelope trim confirmation, Reject Flagged, Batch grouping, Spotlight provisional metadata, Quick Look thumbnails & `⌘Y`, CLI `media versions` & `--flag`) built and verified headlessly; Unify browser grouping (Unify thread) and live GUI checks remain open. | Media Sort/Group/filters, grid headers and stacks, Batch and Unify browsers, Settings › Editing › Place Names | AVFoundation and ImageIO metadata, Spotlight, Quick Look, ShazamKit, Core Location reverse geocoding | 00 optional for caching; 51 for undoable marks and the accidental flag | — | M |
| [54 · Moments](54-moments-NEXT.md) | Flag the interesting parts of a clip by hand or automatically, then scrub, cut and sort by them. | Timeline moments lane, transport menu, Media sort/filter/tiles/inspector | SoundAnalysis, Vision, Accelerate | 00 for the signal cache; 53 for trim evidence; 30 shares the timeline; 70 consumes it | Neutral render tap for HLG and log frames | L |
| [57 · Sections, Reset UI and Layout Fixes](57-sections-reset-and-layout-fixes-NEXT.md) | Every tab is collapsible sections with Collapse All; Reset UI; the picture centres when the tray is hidden; a steady, smaller rail; full screen reaches the top; Help, AI Generation and Workflows move into the inspector so no tab replaces the preview. | Inspector header and panels, status line, rail, preview | — | 56 | UI architecture review (lutty-work) informs the components | M |
| [80 · Composite](80-composite-NEXT.md) | Build one video from a camera, a screen recording, slides, a background and audio, using layout templates and switching. | Record › Composite: sources bin, canvas, scenes lane, layouts | AVFoundation, Core Image, Vision faces | 53 sync fallback; 54 shared signals; 22/21 audio; 10 background removal; 32 transitions | Stage 0 spike done (Route A); `LuttyCompositionCore` & `CompositeLayout` schema lock ready; Stage 1 next | L |
| [81 · Composite from a Single Recording](81-composite-single-recording-NEXT.md) | Treat regions of one meeting or screen recording as separate sources, then re-lay it out and clean it up. | Composite › Regions editor, clean-up presets | Vision faces, edge-profile layout detection | 80 stage 1; 12 for hiding others; 40 for enlargement | — | M |
| [83 · Stream](83-stream-NEXT.md) | Show the live composition on a virtual display of a chosen size, to share into Zoom, Teams, Slack, Meet and others. | Record › Stream: programme view, display size, On Air, Connect to… help | An undocumented virtual-display interface; real-display and window fallbacks | 82 stages 1 and 3; 80 layouts | A spike on each supported macOS first | L |
| [93 · Command Palette](93-command-palette-NEXT.md) | Find and run any action, style, preset or setting from one search field. | ⌘K panel | Existing action registry | — | — | S–M |
| [94 · macOS Platform APIs](94-macos-platform-apis-NEXT.md) | Use more of what macOS already provides: instant folder metadata and thumbnails, text recognition, camera-made masks and depth, Cinematic focus, spatial audio, and more. | Spread across the plans it feeds; adds Focus for Cinematic clips and Show Viewer On… | Spotlight, Quick Look, Vision, ShazamKit, ImageIO, Cinematic, Core Audio, MapKit, TipKit, MetricKit | Feeds 10, 11, 20, 22, 53, 80–82, 97–99 | Probes on macOS 14, 15 and current first; all six probes exist and have run on macOS 26; Spotlight provisional metadata, Quick Look thumbnails/`⌘Y`, and ShazamKit trim confirmation landed in Plan 53 Milestone 1; three items deferred until signing | M |
| [96 · Settings and Configuration Pass](96-settings-and-configuration-pass-NEXT.md) | Bring fixed behaviour that people would want to change into an organised Settings screen. | Settings sections, search, resets; `settings` commands | One settings registry | 95; 93 for palette entries; 00 for Models | Constants audit done; owner decisions open | M |
| [97 · UI Polish Pass](97-ui-polish-pass-NEXT.md) | Review every screen, state and common workflow against written principles, and fix what is found. | Whole app; theme, shared controls, glossary | — | 95, 96 and the feature plans | — | L |
| [98 · Help and Tutorials Pass](98-help-and-tutorials-pass-NEXT.md) | Tutorials, in-place help and reference docs for everything new. | Help page, first-run guide, tooltips, generated references | — | 97; 93 for anchors and palette; 95 and 96 for generated references | — | M–L |
| [99 · Robustness, Performance and Code Quality Pass](99-robustness-performance-and-code-quality-pass-NEXT.md) | Make the finished app dependable, measurably fast and maintainable. Runs last. | Whole app | Existing profiler; sanitisers where supported | 95–98 and all chosen features | Build and test speed work in `OPEN_ISSUES.md` section 1 should already be done | L |

## Deferred

These plans and follow-ons remain in the backlog for later.

| Plan | User value | Primary UI | Models or APIs | Plan dependencies | In-flight prerequisites | Size |
|---|---|---|---|---|---|---|
| [12 · Face Privacy](12-face-privacy-LATER.md) | Review and blur faces or tracked manual regions before sharing. | Picture › Privacy, Export/Batch privacy option | Vision faces, landmarks and tracking, Core Image | 00; 30/41 optional for cuts and geometry | B3 neutral input, B8/B11 export parity | M |
| [13 · Spot Removal](13-spot-removal-LATER.md) | Click a blemish, dust spot or small distraction to remove it. | Picture › Retouch, viewer heal brush | Core Image patch healing; optional inpainting model later | 00 only for the later model; 91 for copying dust spots; 10/12 for tracked spots | B3 neutral input, B11 parity | M |
| [20 · Captions and Transcript Editing](20-captions-and-transcript-editing-LATER.md) | Edit captions and cut video by selecting spoken words. | Text › Captions/Transcript, timeline menu | WhisperKit Turbo and Small, Apple Speech, existing FFmpeg | 00; 32/42/61 integration | Rational time and frame policy; B7/B10/B11 audio, mux and delivery parity | L |
| [21 · Music Ducking and Stem Separation](21-music-ducking-and-stem-separation-LATER.md) | Reduce music under speech or audition separated stems. | Audio › Stems, envelope on waveform | Apple Sound Isolation/Sound Analysis; conditional SCNet Base | 00; 20/32/42/61 shared edit and audio mapping | B7/B12 isolation, denoise and true-peak/loudness; B11 parity | L |
| [32 · Transitions](32-transitions-LATER.md) | Add crossfades and dips at committed cuts. | Video strip joins, audio fade indications | AVFoundation composition, Core Image, audio DSP | 30 optional for cut suggestions; share retime and keyframe mapping with 42/61 | Rational cuts and frame policy; B3/B7/B11 blend and audio parity | L |
| [40 · Video Frame Processing](40-frame-processing-LATER.md) | Smooth cadence, reduce temporal noise, add motion blur and enhance video resolution. | Picture › Motion, video Export › Frame Processing | VideoToolbox 15.4/26, Core Image blend and Lanczos | 00; 32/41/42 shared windows and branch mapping | Rational frame policy; B8 HDR, B9 viewer, B10 scaling, B11 parity | L |
| [50 · Semantic Search and Style Suggestions](50-semantic-search-and-style-suggestions-LATER.md) | Find media visually and suggest looks from the Style Library. | Media/Batch search, Styles › Style Library | Vision feature prints; conditional OpenCLIP DataComp-XL | 00; 51 optional shared search and prints | B3/B5 consistent neutral/creative render taps | L |
| [52 · Still Image Upscaling](52-image-upscaling-LATER.md) | Enlarge a cropped still and compare the result at delivery size. | Still Export › Enhance Resolution, Picture shortcut, viewer curtain | VideoToolbox 26 and Lanczos | 00; 40 shared VideoToolbox wrapper | B4 texture order, B8 colour formats, B10 scaler, B11 parity | M |
| [60 · Scopes](60-scopes-LATER.md) | Inspect luminance, colour and clipping during a grade. | Picture/Styles inspector dock and viewer overlay menu | Metal/Core Image and AppKit EDR | 31 optional for reference traces | B3 scene spine, B8 HDR/P3, B9 rgba16Float/EDR, B11 parity | M |
| [61 · Keyframes](61-keyframes-LATER.md) | Animate adjustments in the inspector and edit their timing. | Slider diamonds and optional Keyframe Lane | Core Media, Metal/Core Image, audio tap | 30/32/42 for composed timing; 11/21 optional integration | Rational timeline/frame policy; B7 audio and B9/B11 presentation parity | L |
| [90 · One-Press Enhance](90-one-press-enhance-LATER.md) | Run every suitable automatic correction with one key, then toggle or tweak each from a chip. | Enhance button in the preview controls below the preview; Batch | Existing Auto, Auto Frame and loudness | 92 optional; 41/54/20 add steps later | — | M |
| [92 · Personal Auto](92-personal-auto-LATER.md) | Save your usual nudge after Auto so Auto includes it next time. | Styles beside Auto, Settings › Editing › My Auto | Existing Auto | 53 for per-camera keys | B3 scene spine for where the offset applies | S–M |

## Existing workstreams and shipped plans

Plans 22, 30, 82 and the current 95 tranche stay in the [development handoff](development-resume.md). Plans 70 and 71 stay with the [Unify workstream](../UNIFY-RESUME.md). Plans 55, 56 and 91 have shipped core implementations. The suffix on a partially shipped plan in the tables above applies to its remaining backlog, including the later clip-version work in Plan 53 and Personal Auto suggestions in Plan 92.

| Plan | User value | Primary UI | Models or APIs | Plan dependencies | In-flight prerequisites | Size |
|---|---|---|---|---|---|---|
| [22 · Match Audio](22-match-audio.md) | Give a set of clips one consistent level and tone. | Batch › Audio, Unify › Audio, Audio › Match to… | Accelerate, existing loudness meter; SoundAnalysis via 54 | 54 optional for speech detection; 21 shared loudness measurement; 70 uses it | B7 audio chain parity for the new high-pass field | M |
| [30 · Shot Detection and Per-Shot Grading](30-shot-detection-and-per-shot-grading.md) | Find cuts and grade each shot independently. | Video strip and Picture/Styles Clip/Shot selector | Classical histogram/luma; conditional TransNetV2 | 00; 32/42/61 integration | Rational cuts and frame policy; B3 and B11 | L |
| [55 · Selection, Batch and Workflows](55-selection-batch-and-workflows.md) | Apply committed edits and export a shared selection. | Media selector, Batch and Workflows | Shared selection and existing workflows | — | Selection and preview stay independent | L |
| [56 · One Preview Area and a Custom Layout](56-one-preview-area-and-custom-layout.md) | Shrink, hide or grow the media selector, compare selected files side by side and keep the layout you arrange. | Preview Single/Multi, tray selector, Settings inspector | Existing GradeEngine and AVFoundation | 55 | Preview and export parity for Multi cells | L |
| [70 · Unify Auto Edit and Parts](70-unify-auto-edit-and-parts.md) | Start a Unify film automatically: several excerpts per long clip, split into parts of a chosen length, with chapter cards. | Unify browser Auto, inspector Pacing/Output/Cards/Audio, storyboard | Existing Unify engine | 54 for excerpts; 53 for groups and exclusions; 22 for audio | Owned by the Unify thread; qualify HLG reels | L |
| [71 · Unify Storyboard Tweaks](71-unify-storyboard-tweaks.md) | Adjust an automatic cut: slip, trim, swap, lock or remove one segment, and keep the project between launches. | Unify inspector › Segment, storyboard | Existing Unify engine | 70 for excerpts; 54 for swap | Owned by the Unify thread; Unify undo review | M |
| [82 · Record](82-record.md) | Record webcam, microphone and screen as separate synced files in one press, ready for Composite. Stage 1, review and Capture hardening (`SCContentSharingPicker`, per-stream real-time writer, `420v`/NCLC, `AVAudioConverter` + fault decoupling, RIFF WAV crash repair, `record session recover`, ExFAT durability, `CompositeLayout` schema lock) are built; hand-over waits for plan 80 stage 1. | New Record tab and its Capture subtab: device pickers, live layout preview, floating control strip, review | ScreenCaptureKit, AVFoundation capture | 80 stage 1 for review and hand-over; 54 for marks; 22 for the primary-track rule | Camera, microphone and screen permissions; ad hoc signing; live hardware soak & GUI checks open | L |
| [91 · Copy and Paste Edits](91-copy-paste-edits.md) | Copy edits between items, or apply the previous item's edits with one key. | Edit menu, tile menus, Batch toolbar | Existing recipes | — | — | S |
| [95 · CLI Parity Pass](95-cli-parity-pass.md) | Make every committed edit possible from the command line, and keep it that way with a check. | `lutty-cli`: picture, text, style layers, history, jobs | — | The feature plans it covers | Inventory, report-only check, `export quick` and compound CLI history done | M–L |

In-flight names are from the planning queue. Rational time, exact frame-rate policy and pending B work are inputs. B5 technical LUTs use the A3/B2 path described in the queue. B6, B1 and the preset research need no new work for these features.

## Recommended build waves

The waves describe dependencies across both buckets. Use the Next and Deferred tables to schedule work. Within the Next bucket, Composite starts with a playback spike and manual layouts, and Analyse on Open adds culling and moment suggestions as those analysers land.

1. **Foundation and shared contracts.** Land 00, the rational timeline and frame-policy fixes, and shared inspector, timeline and transfer-function interfaces. Set up the SDK probe and baseline build before adding SDK-specific code. Agree on the source/display geometry contract early so mask, depth and stabilisation work can proceed independently.
2. **Built-in analysis and monitoring.** Ship 60, 51, 12’s still/manual path, 30’s classical detector and Clip/Shot grading, and 10’s Vision mask path. These exercise the common jobs and cache paths without large downloads. Start native 40 capability and fallback plumbing on the side.
3. **Shared video and audio timeline.** Build the rational speed/freeze map from 42 with frame blend first, then the transition resolver in 32, then 61 against the resolved source branches. Integrate 20’s caption projection and transcript cuts against the same mapping. Stage 40’s native interpolation, motion blur and temporal filter against the resulting frame windows. Validate B7 audio parity before layering 21’s Voice/Residual and any full-stem engine onto those audio branches.
4. **Colour and frame geometry.** Build 31 on the Clip/Shot selector and scope reference, 41 on the shared geometry, and the depth effects in 11 on B3’s scene-linear taps. Qualify 10’s downloadable prompted selection and video tracking. Add 52 using 40’s session wrapper after B8–B11 parity work.
5. **Conditional model releases.** Ship 50’s filename/Vision base and evaluate semantic retrieval in-domain. Publish only the selected artifacts after their release gates. Keep opt-in checkpoint work independent of the core feature PRs so blocked conversions or provenance questions do not delay the native features.

## Folder to film

Plans 53, 54, 22 and 70 form one chain: organise a folder, find the good parts, even out the sound, and assemble films. They came from a reference folder of 59 clips (114 minutes over seven shooting days) in which six long clips hold two thirds of the footage.

Capture-date sort, grouping and filters are available. The moments probe, manual moments, and opt-in place-name app and CLI wiring (with live lookup and restart checks open) are available too. The audio matching model is ready for its app and CLI wiring. Next match Match Audio into Batch and CLI, then confirm trim ranges and stacks. Automatic moment suggestions can proceed independently. Match Audio still needs its shared track-selection and application rules. Multi-excerpt planning and the rest of Unify's reel work go through the owning thread.

## Workflow speed

Plans 90–93, 13 and 71 serve one aim: automatic first, then a small tweak, with everything reachable quickly.

Copy and Paste Edits, the command palette, One-Press Enhance, Personal Auto and circular still Heal and Clone are available. Camera-based Personal Auto has tagged CLI coverage and still needs a live check. Add palette destinations as features land. Retouch strokes, video and dust detection are deferred. Unify storyboard changes follow the reel work in its owning thread.

Explicit HLG input now works in the shared ingest and delivery path. [Open issues](../OPEN_ISSUES.md) records the remaining HLG checks for Unify and display hardware.

Share… and Tokens in text are implemented (remaining live GUI checks are tracked in [Open issues](../OPEN_ISSUES.md)); Export Sets and Analyse on Open stay in the [next workflow additions](../NEXT-FEATURES.md#next-workflow-additions). Fit Music to Length stays with Unify.

## The Record tab

Plans 80–83 add one rail tab, **Record**, with three subtabs that share one project (sources, layout, title cards, output size):

| Subtab | Plans | What it does |
|---|---|---|
| Capture | 82 | Record camera, microphone and screen as separate synced files |
| Composite | 80, 81 | Arrange and switch sources with layouts; export. Plan 81 handles one pre-composited recording |
| Stream | 83 | Show the live composition on a virtual display for sharing into a call |

The owner set this structure and the names Record, Composite and Stream on 4 December 2026. "Capture" is plan 82's name for the first subtab.

- **Scope.** Composite is scenes and layouts only: no free layer stack, no per-layer animation, no multi-track editing. Per-file work stays in the existing tabs. Plan 80 states this as a guard. It is the largest plan in this index.
- **Order.** Plan 82 stage 1 (record three synced streams to a folder) needs nothing else and is useful alone. Plan 80 stage 0 (a real-time preview spike) decides the render route; its stage 1 is a usable manual Composite. Plan 81 stage 1 (hand-drawn regions) follows and is small. Plan 83 starts with its own spike.
- **Recording removes guesswork.** A session made in Capture carries exact offsets, roles and live cues, so Composite's audio sync and role guessing are only needed for files made elsewhere.
- **Stream uses a virtual display.** The owner chose it over a virtual camera on 4 December 2026: the audience gets a fixed frame size, apps treat a shared screen as the main content, it carries sound, and it needs no system extension or signing change. It depends on an undocumented macOS interface, so plan 83 keeps two fallbacks and holds the research, including the deferred virtual-camera findings.
- **Shared with Unify.** The export writer, PCM reader and audio mixer exist inside `Sources/LuttyCore/Unify/`. Extracting a shared core, or copying a smaller one for Composite, is a decision for the Unify thread and the owner.

## Closing passes

Five passes run after the features, in this order. Each is a sweep across the whole app, not a feature.

| Order | Pass | Why here |
|---|---|---|
| 1 | 95 · CLI parity | Agents verify the app through the CLI, so it must be complete before the passes that rely on it. |
| 2 | 96 · Settings | Settles what is configurable before the interface is reviewed. |
| 3 | 97 · UI polish | Reviews the whole interface, including the new Settings screen. |
| 4 | 98 · Help and tutorials | Documents the interface once it has stopped changing. |
| 5 | 99 · Robustness, performance and code quality | Last, when the code has stopped moving. |

- **Each pass audits first, then fixes.** Audits are done by agents that read and do not build, so several can run at once. Fixes follow `AGENTS.md`: at most two or three agents compiling, each owning its files.
- **Findings are sequenced, not cut.** Every finding is fixed or declined by the owner with a reason.
- **Each pass leaves a check behind** so its result does not erode: a CLI parity test, a settings registry test, a scan for styling outside the theme, a tutorial checker, and a performance script.
- **Two things should not wait for pass 99:** the build and test speed work in `OPEN_ISSUES.md` section 1, and splitting `LuttyApp.swift`. Both make everything before pass 99 cheaper.

## Shared UI and composition

- **Rail and Settings.** The right rail has eight tabs in this order: Media, Styles, Picture, Audio, Text, Unify, Batch and Export. Two tabs have clickable titles: **Media | AI** and **Batch | Workflows**. AI opens generation, and Workflows records, edits and runs workflows ([plan 55](55-selection-batch-and-workflows.md)). One selection and one library filter are shared by every tab except Unify's reel sources. [Plan 56](56-one-preview-area-and-custom-layout.md) puts every setting in the inspector, lets the tray's selector hide or grow into a grid that carries the library filter, and adds a Multi preview of the selection. Unify and Export are rail tabs with plain titles. Shortcuts, Jobs and CLI commands open their destination directly. Jobs shows model downloads immediately and analysis after 500 ms. Settings › AI owns model inventory, availability, notices and cache management. Feature controls own the inline first-use prompt.
- **Editing and recording shortcuts.** `E` Enhance, `⇧⌘C` / `⇧⌘V` / `⌥⇧⌘V` copy and paste edits, `⌘D` same as previous, `⌘K` command palette, `M` / `⇧M` moments, `H` retouch, `⇧⌘R` Record. Record is proposed. Check the final recording chords against the current registry. Plain `1`, `2`, `0`, `K`, `L`, comma and period are taken globally, so Composite's layout keys and Unify's segment keys need their own scopes.
- **Enhance control.** Plan 90's Enhance button sits in the preview controls below the preview on every editing tab, and its chips are in the button's popover. Plan 92's suggestion and "+ mine" marker appear there and beside Auto.
- **Rail.** The lower group becomes Record, Unify, Batch (plan 82). Record is the only new tab; Capture, Composite and Stream are subtabs inside it, switched with `⌃1`–`⌃3`. A separate, editable set of global cue keys on `⌃⌥` is active only while recording or on air.
- **Picture and Styles.** Picture keeps Stabilisation next to Crop Presets. Motion, Depth Effects and Privacy have their own disclosures. Styles keeps suggestions inside Style Library and Match to… beside Auto. One Clip/Shot selector is shared between the Picture and Styles inspectors. Mask is one compact picker in StyleLayerControls with Whole, Subject, Person, Click, optional Depth, and Brush in that order. Legacy inverse brush appears as Brush with Invert selected.
- **Text and Audio.** Text keeps Overlays, Captions and Transcript in its inspector. Audio keeps the B7 Voice, Gain, Denoise, EQ, loudness and limiter controls. Stems adds a disclosure below Voice. The audio lane shows its waveform and labelled passive duck and master gain traces, with transition fades behind them. Master gain nodes are editable in the Keyframe Lane.
- **Media.** Sort, Group and filter chips from plan 53 are shared by the Media, Batch and Unify browsers. Plan 54 adds Interest and Moments sort keys and a heat strip under video tiles. Plan 51's Cull mode keeps its own filters and reuses the same group headers and stacks.
- **Moments lane.** Plan 54's lane sits above the video section strip on the same time scale. Suggested cuts from plan 30 stay as ticks inside the strip, so the two never overlap. `M` adds a moment at the playhead and `⇧M` finds them; settle these with plan 51's single-key Media shortcuts before binding either set.
- **Timeline.** Video segment interiors hold shot labels and speed badges. Suggested cuts are ticks, while transition controls sit at committed joins. Put captions, secondary shot and speed actions, and narrow-window overflow in the timeline menu. The optional Keyframe Lane sits between video and audio. Keep one rational edited playhead. ⇧B detects shots, ⇧F inserts a freeze, ⌥[ and ⌥] navigate keyframes and ⌥K toggles their lane. Shot suggestion navigation, privacy overlay and the Speed popover have no default chord.
- **Viewer.** Crop/stabilisation, click-to-mask or focus, and privacy editing use the shared source transform; interactive authoring takes pointer priority. Use separate context actions for monitoring and comparison. Scopes dock at the bottom of Picture/Styles, with ⌥⌘S to toggle and an optional pop-out. Match supplies a temporary scopes reference and restores the user’s pin on exit. Still Enhance uses its labelled curtain. Existing Compare Styles and Compare Input chords stay in the viewer.
- **Export and Batch.** One media-aware Enhance Resolution slot hosts the still or video card. Export also owns caption delivery options and opt-in privacy settings. Batch follows the same resolved settings per file and reports unavailable engines. Apply retimes before joins and use both source branches for crossfades. Source analyses stay in source time. Captions pick one branch at the midpoint, exclude removed handles and silent freezes, and render once over the picture.

## Model footprint

| Group | Approximate decimal MB |
|---|---:|
| Subject Masks, Depth Effects and default Whisper Transcription | 789.5 |
| Whisper Small for translation or the smaller transcription option | +217.4 |
| Qualified baseline with both Whisper variants | 1,006.9 |
| Conditional TransNetV2, SCNet Base and palettized OpenCLIP | +193.5 |
| With all conditional entries at target sizes | 1,200.4 |
| With all conditional entries at their estimated FP32/FP16 upper budgets | 1,388.4 |

These are planning totals, mixing known unpacked upstream sizes and conversion budgets. Settings and CLI calculate exact transfer, installed and temporary space from the pinned release artifacts. SCNet’s example Core ML archive is 34.5 MB, between the 23 MB and 46 MB budgets. The shared RNNoise resource contributes 2.85 MB bundled and zero first-use bytes. Apple Speech locale and VideoToolbox super-resolution assets are managed by Apple and have unpublished byte sizes. Sky, plate detection, RIFE and Real-ESRGAN add zero bytes to the initial catalogue.

## Owner decisions

- v0.3.0 release builds use CLT 27.0, Swift 6.4.0.34.1 and SDK build 26A425, targeting macOS 14. Later SDK adapters must retain runtime availability checks.
- Use versioned Lutty GitHub release assets and pin each approved model digest in the shipped manifest. v0.3.0 excludes TransNetV2, SCNet, HTDemucs and OpenCLIP checkpoints. Revisit individual models after provenance and deployment review.
- Keep prompted sky selection and manual tracked redaction in the initial feature plans. Revisit automatic sky and plate models after provenance, platform and accuracy checks.
- Confirm whether to pursue neural fallback on older Macs for video interpolation or still/video enhancement after explicit RIFE/Real-ESRGAN checkpoint clearance. Current fallbacks are Frame Blend, Preserve Cadence and Lanczos.
- Decided 4 December 2026: Media looks up place names from clip coordinates (plan 53), controlled by **Settings › Editing › Look up place names**. Still open: whether that setting starts on or off. The plan starts it off because it sends rounded coordinates to Apple.
- Agree plan 70 and the Unify parts of plan 22 with the Unify thread, which owns `Sources/LuttyCore/Unify/` and the Unify tab. Confirm the primary-audio-track rule in plan 22, since it changes how clips with a spatial audio track sound in Unify today.
- Choose Composite's render route after plan 80's spike: several synced players, or one composition with a custom compositor. Decide with the Unify thread whether to extract a shared export core from Unify.
- Decide whether to move from ad hoc signing to a stable Developer ID signature. With ad hoc signing, each update is expected to ask again for camera, microphone and screen-recording permission, which matters once plan 82 ships. It is no longer required for live output: the virtual camera that needed it is deferred.
- Decided 4 December 2026: Stream uses the undocumented virtual-display interface (plan 83), with real-display and window fallbacks.
- Confirm the proposed shortcuts above, in particular `⌘D` for Same as Previous and `E` for Enhance.
- Decide whether large object removal (plan 13 stage 4) should use an on-device model, the existing cloud AI Generation route, or neither.
- Decided 4 December 2026: Intel support is removed and Lutty is Apple silicon only, with M1 Pro, M2 Pro, M3, M4 and later as the working set. Still open: whether to state the floor as 16 GB of memory, with 8 GB Macs as "works, with limits". Older plans that describe Intel fallbacks (00, 10, 11, 40, 50, 51, 52) drop them when built.
- Decide whether to split `LuttyApp.swift` before the UI polish pass (cheaper polish) or leave it to plan 99.
- Review local thresholds for transcript alignment, stem separation, masks and depth, semantic retrieval, and HDR/EDR effects on representative user media before releasing the associated optional engines.
