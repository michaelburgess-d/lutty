# Lutty plans

## [Release roadmaps](roadmaps/README.md)

**Released · [v2.3.0 for Mac](roadmaps/v2.3.0.md).** Published on GitHub on 27 December 2026.

**Next · [v2.4.0 — Computational Photography & Lutty 3D Foundations](roadmaps/v2.4.0.md).** [Expanded Mac scenarios and sixteen milestones](roadmaps/v2.4.0-mac-studio.md) include Mac photogrammetry, Three.js delivery and an experimental game export.

**Following · [v2.5.0 — Lutty Snap & Spatial Capture](roadmaps/v2.5.0.md).** Share iPhone and starred Sony pictures from Snap. Capture objects and rooms, combine LiDAR and photos, then [export playable scenes](roadmaps/v2.5.0-spatial-scenes.md). Build on the v2.4 Mac object workflow. The remaining NEXT work stays in the backlog.

## Product workflows

Open the material, see a useful first result, fix exceptions and choose what to deliver. Keep ordinary edits and direct sharing available throughout.

| Start with | Main action | First useful result |
|---|---|---|
| A camera or mixed folder | [149 · Finish Shoot](149-finish-shoot-NEXT.md) | A set of picks with a consistent look, ready for a carousel or Reel |
| A live demo or saved talk | [178 · Finish Recording](178-finish-recording-NEXT.md) | A playable lesson with clear sound, suggested edits and optional clips |
| Films, stills or both | [179 · Make Collection](179-make-collection-NEXT.md) | A sequence of exact frames and photographs ready to proof as a book |

Photos, Video, Reel, Record, Lessons and Collections are activities. Use contextual entry points and focused views. **Opening one video, trimming and sharing it must take no extra steps.** The same applies to a quick camera pick, recording a take and saving one frame.

**Core scenarios:** [ten jobs from the owner's own work](scenarios/README.md) that Lutty must do extremely well, each with its own tutorial and help. They refine the core and exclude nothing. All ten were investigated on 25 December 2026, and [the fixes are in order here](scenarios/investigation.md). Films and books (Make Collection) are no longer a priority.

**In progress:** four [parallel streams](parallel-streams.md), started 25 December 2026.

## Backlog priorities

Use the release roadmaps above for scheduling. These longer-term priorities guide the work within each area.

1. **Check the recording clocks.** Record one real 30-minute take, as [141](141-edited-sources-and-sync-NEXT.md) sets out. The owner deferred this check. Drift correction depends on it.
2. **Protect current work.** Baseline the journeys with [97](97-ui-polish-pass-NEXT.md) and [160](160-workflow-benchmarks-NEXT.md). Fix wrong output, lost edits, recording sync and silent mask failures in [99](99-robustness-performance-and-code-quality-pass-NEXT.md), [141](141-edited-sources-and-sync-NEXT.md) and [144](144-masks-and-portraits-NEXT.md). Begin the Sony and recording hardware checks independently.
3. **Deliver one complete example per journey.** Use existing culling, Shot Match and Unify for a shoot. Use Composite presets and Clearer Speech for a talk. Use checked Find Frames picks and photos for an ordered collection with a simple PDF proof. Reuse current renderers, preview and CLI operations. None of these first versions requires a new model, an advanced editor or a full indexing pass.
4. **Remove the most manual work.** Use measured corrections to prioritise the NEXT plans below. Add richer controls only where they help finish the job. Keep the three proposals editable, resumable and useful offline.

### Where to stop the first implementation

| Journey | Demonstrate before expanding it | Can wait within NEXT |
|---|---|---|
| Finish Shoot | Pick a folder, swap one suggested keeper, adjust the shared look and export a carousel and short Reel once. | Learning preferences, richer masking and a more sophisticated cut. |
| Finish Recording | Record with remembered sources, hear a clear draft, correct one passage and export a lesson with chapters from marks. | Live captions, replay, cursor redrawing and automatic direction. |
| Make Collection | Mix a photo and exact frames from two films, reorder them, change one film look and reopen the same PDF proof. | Visual similarity, automatic sequencing, more page templates and layout packages. |

Each example needs a working direct path, an editable draft, undo and CLI replay. Use the same inputs to compare hands-on time and output quality with the manual route. A long list of implemented controls cannot substitute for a complete example.

NEXT is the active backlog across these stages. Release scope is decided separately. DEFER includes older LATER and DEFERRED filenames. [Owner decisions](../DECISIONS.md) govern scope. Plans describe proposed work, including commands and targets. See [shipped behaviour](../Docs/CHANGELOG.md) and [open verification](../Docs/OPEN_ISSUES.md).

## Photography and video

| NEXT | What gets easier |
|---|---|
| [Sony camera checks](sony-a7c2/camera-checks.md) and [v2.5.0 Lutty Snap](sony-a7c2/iphone-app.md) | Share a starred or recent picture with a remembered look. Prove camera-to-phone transfer over the owner's hotspot first. |
| [92 · Personal Auto](92-personal-auto-NEXT.md) | Reuse approved preferences by camera, light and subject. |
| [151 · Selective colour](151-selective-colour-NEXT.md) | Pick a colour, use three sliders, optionally refine the tone curve. |
| [144 · Masks and tracking](144-masks-and-portraits-NEXT.md) | Combine gradients and subject regions, detect missing coverage and repair only weak sections. |
| [153 · Linked looks](153-linked-looks-NEXT.md) | Revise a group without losing individual adjustments. Reuse this for books. |
| [123 · Snapshots and virtual copies](123-edit-snapshots-and-virtual-copies-NEXT.md) | Compare alternatives and retain approved versions. |
| [148 · Photographic quality](148-raw-development-NEXT.md) | Improve single RAWs. Combine brackets and bursts for HDR, cleaner shadows and night shots. [Shoot on Sony](sony-a7c2/README.md), [pick a moment](149-finish-shoot-NEXT.md) and [deliver SDR or HDR](147-automatic-colour-NEXT.md). |
| [145 · Stabilisation](145-stabilisation-NEXT.md) | Reduce shake while retaining deliberate motion. |
| [146 · Intelligent Reels](146-intelligent-reels-NEXT.md) | Suggest an editable cut, keep pinned choices and deliver it with the other approved formats in Finish Shoot. |
| [184 · Drone footage](184-drone-footage-NEXT.md) | Plug in the Avata 2, pick a flight and send a clip. [Measured on the real drone](dji-avata-2/hardware-log.md). Colour for flat clips ([185](185-dlog-m-colour-NEXT.md)) and stabilising from flight data ([186](186-flight-stabilisation-NEXT.md)) are deferred, because the owner's clips need neither. |

## Recording and teaching

| NEXT | What gets easier |
|---|---|
| [12 · Remove Regions](12-remove-regions-NEXT.md) | Advanced v2.4 edit for unwanted parts of the picture, including notifications, panels or faces. |
| [21 · Clear speech](21-clear-speech-NEXT.md) and [140 · Shot volume](140-volume-for-each-shot-NEXT.md) | Balance voices and existing music automatically, with simple manual correction. |
| [119 · Legibility and direction](119-live-legibility-and-show-keys-NEXT.md) | Make screen detail readable, stage a layout privately, switch safely and suggest framing after recording. |
| [124 · Live captions](124-live-transcription-and-live-captions-NEXT.md) | Show live speech and reconcile a saved draft. |
| [20 · Transcript editing](20-captions-and-transcript-editing-NEXT.md) | Review and remove mistakes by selecting words. |
| [43 · Whiteboard pacing](43-whiteboard-pacing-NEXT.md) | Speed up drawing without rushing speech or reading time. |
| [154 · Teaching annotations](154-teaching-annotations-NEXT.md) and [155 · Cursor paths](155-cursor-paths-NEXT.md) | Explain a step or correct a movement without another take. |
| [167 · Replace a passage](167-replace-a-passage-NEXT.md) | Re-record a sentence or demonstration without rebuilding the lesson. |
| [121 · Lessons to clips](121-lesson-to-clips-NEXT.md) | Publish chapters, individual explanations and vertical excerpts. |
| [166 · Instant replay](166-instant-replay-NEXT.md) | Save a recent explanation while an explicit rolling capture is active. |
| [187 · Goggles live view](187-goggles-live-view-NEXT.md) | Show the pilot's view from Goggles 3 beside a camera and voice. Experimental, with a hardware test first. |
| [190 · v2.5.0 Lutty Snap for iPhone photos and clips](190-lutty-snap-iphone-NEXT.md) | Style, trim and share what the iPhone just took, without a Mac. Starts with a test that Lutty's renderer runs on the phone. |
| [191 · iPhone and Photos to the Mac](191-iphone-to-mac-NEXT.md) | Pick, style and send the newest iPhone photos on the Camera page. Built; checks on a real iPhone and Photos library are left. |

## Film and photographic collections

| NEXT | What gets easier |
|---|---|
| [Find Frames hand-off](frame-finder/implementation.md) and [143 · Search](143-shoot-search-NEXT.md) | Search selected films by words, composition, palette and subject. Inspect neighbouring frames and keep exact picks. |
| Make Collection, above | Mix stills and frames, compare treatments, suggest pairs, pin spreads and revise the order. |
| [180 · Book proofs](180-book-proofs-NEXT.md) | Lay out facing pages, credits and subtitles. Deliver a PDF, contact sheets, clean masters and layout-ready images. |

## Shared work

| NEXT | What it protects |
|---|---|
| [97 · Everyday UX](97-ui-polish-pass-NEXT.md) and [160 · Comparative benchmarks](160-workflow-benchmarks-NEXT.md) | Measure hands-on time, corrections and quality on complete tasks. |
| [99 · Recovery and inspection](99-robustness-performance-and-code-quality-pass-NEXT.md) | Checkpoints, safe relinking and verification of delivered files. |
| [141 · Edited sources and sync](141-edited-sources-and-sync-NEXT.md) | The same edits and timing through Video, Reel and Composite. Validate clock readings on a real 30-minute take before correction. |
| [125 · Responsiveness](125-performance-overhaul-NEXT.md) | Fast browsing, accurate previews and automatic proxies. |
| [60 · Exposure guidance](60-exposure-guidance-NEXT.md) and [147 · Automatic colour](147-automatic-colour-NEXT.md) | Explain visible problems and preserve intended appearance without requiring colour setup. |
| [157 · Reusable assets](157-reusable-assets-NEXT.md) | Reuse looks, course themes, graphics and page styles locally. |
| [142 · Automation and CLI](142-automation-and-cli-NEXT.md) | Inspect, proof and apply the same decisions in every workflow. |
| [94 · macOS integration](94-macos-platform-apis-NEXT.md) | Adopt platform capabilities where they remove steps. Signing-dependent extensions stay deferred. |

## Other wanted ideas

Unbuilt follow-ups not covered by a plan above:

- **Fit music to length (musical ending):** shorten a Reel or Composite soundtrack on bar boundaries so its real ending lands on the final cut (`Ending: Fade out / Musical ending`, agreed 4 December 2026).
- **Write five-star ratings into copied files:** embed Lutty picks as XMP ratings when exporting or copying so other apps see them.
- **MKV follow-ups:** decide whether to bundle FFmpeg or keep an external install, and whether to add playback for unsupported codecs or retain subtitles and chapters.
- **Cloud AI follow-ups:** background polling after quit, image streaming, private regional routing and optional local raster-to-vector tracing.

## DEFER

Archived deferred plans (in git history). Revisit only when the simpler path is insufficient:

| Plan | What it is | Why it waits |
|---|---|---|
| 32 · Transitions | Extra transitions and handles at single-clip timeline joins | Current dissolves and hard cuts cover everyday editing |
| 52 · Still image upscaling | 2×/4× on-device still enlargement for tight crops | Wait until real tight-crop exports show Lanczos isn't enough |
| 61 · Keyframed adjustments | Animate sliders, style strength, text and audio gain over time | High complexity; simple shot-level controls and Clip Motion cover most needs |
| 72 · Unify comic split-screen | 3-panel comic cuts alternating with full-screen shots in Reels | Waits behind editable Reel proposals (Plan 146) |
| 120 · Browser source & tab capture | Capture one browser tab directly as a live source | Detaching a tab into its own window works today with single-window capture |
| 122 · True multicam | Synced multi-camera recording and live/post angle switching | Waits until Plan 141 proves single-camera sync, recovery and Composite sound |
| 150 · Multi-clip editor | General non-linear Sequence editor in a separate tab | Owner decision: keep single-video editing simple; no priority plan depends on it |
| 181 · Professional scopes | Live GPU waveform, parade, vectorscope, false colour and zebras | Plan 60 exposure guidance ships first; revisit only if traces are repeatedly needed |
| 182 · Advanced wide-gamut mastering | Second wide-gamut mastering pipeline and destination proofing | Plan 147 owns fixes within the current pipeline; revisit only if visible losses remain |
| 183 · Stem separation | Split a mixed soundtrack into voice, music and ambience stems | Revisit only if Clearer Speech and separate-track ducking (Plan 21) fall short |

Also out of scope for now: stitching, focus stacking, specialist printing, a global catalogue, full mobile editing, professional interchange, direct broadcasting, virtual devices, complex audio routing, hardware controllers, interactive course packages, free-form publishing, print production, film databases, cloud collaboration, plug-ins, distributed rendering and enterprise asset management.

Keep full VFX, general 3D modelling, game authoring, general animation or raster authoring, cinema mastering and professional audio workstation features outside this roadmap. Simple instructional graphics and presenter background replacement belong within teaching.

## Working agreements

Follow [AGENTS.md](../AGENTS.md) and the [UX criteria](../Docs/UX-CRITERIA.md). Edits to media, timelines and projects need undo, Automation and CLI coverage. Verify results against independent references as well as preview/export agreement. Prefer existing bounded tests and CLI scenarios. Keep hardware runs, model qualification and comparative benchmarks in scripts and human checks. Retain the [Sony notes](sony-a7c2/README.md) and [DJI notes](dji-avata-2/README.md).
