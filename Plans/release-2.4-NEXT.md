# v2.4.0 · From shutter to finished photograph

**Approved 27 December 2026. Work starts after [v2.3.0](release-2.3-NEXT.md) ships.** Take the Sony α7C II and iPhone 18 Pro Max out for an afternoon, share a good picture immediately and come home to an editable selection. For teaching, turn a recording into a lesson students can navigate.

These twelve scenarios define the release. They extend the [ten everyday jobs](scenarios/README.md). A linked plan may cover more than this release. The nine Essential scenarios are required. The three High scenarios are also scheduled. Report any unfinished part explicitly at release review. A demonstrated Sony wireless limitation can ship with the documented fallback. All timings below are targets awaiting measurement.

## Take the photograph

### 24.1 · Someone against a bright window · Essential · S1, S4

> I want the person in the café and the sunny street outside to look right.

Take three handheld ARWs two stops apart. Import the card and accept one suggestion for the group. [Develop the bracket](148-raw-development-NEXT.md) and compare with the best single exposure at 100%. Look for real detail outside and cleaner shadows inside, with no doubled fingers, faces or window edges. Change the reference and reopen the editable result. Check [SDR and HDR delivery](147-automatic-colour-NEXT.md) against their previews.

### 24.2 · A city at night without a tripod · Essential · S1, S4

> Keep the signs readable, the buildings sharp and the people natural.

Start with eight equal exposures for Clean. Compare with Night using short and longer exposures, then repeat with a moving person for Night portrait. [Measure noise and texture](148-raw-development-NEXT.md) against the best single RAW at equal brightness. Require cleaner still shadows without smearing detail. Use one sharp reference around movement. If nothing improves, show the original and explain why.

### 24.3 · The best expression · Essential · S4

> I took fifteen family photographs. Show me the one to keep.

[Cull](149-finish-shoot-NEXT.md) offers one frame using face focus, open eyes, expression, motion, composition, exposure and camera stars. Scrub all alternatives and override in one action. Try a group blinking at different times and a burst with no faces. Keep every alternative and star. Offer compatible improvements without swapping faces.

### 24.4 · One press on the connected Sony · Essential · S1

> I frame the shot in live view and press once. The developed photograph appears.

Offer Single, HDR, Clean, Night, Best moment and Auto on the [Sony shooting page](sony-a7c2/README.md) and through the CLI. Prove three-frame HDR first, then five where supported. Show progress through transfer and development. [Test the real body](sony-a7c2/camera-checks.md) for cancellation, unplugging, missing frames, shutter release and restoring settings without overwriting later changes. Explain any body-side setup. Card imports must work independently.

### 24.5 · I only took one RAW · Essential · S1, S4

> Rescue a dark picture with a bright sky and leaning buildings.

Enhance offers [recoverable highlights, shadow detail, early denoising, camera colour, lens and geometry corrections](148-raw-development-NEXT.md), subject exposure and [Personal Auto](92-personal-auto-NEXT.md). Compare and reject each change independently. Flag unrecoverable clipping. Blindly compare held-out pictures with Sony JPEGs and available established RAW developers at matched size and brightness. Record which treatments reliably help.

## Share while away from the Mac

### 24.6 · From the iPhone shutter to WhatsApp · Essential · S1, S2

> I press the Action button and my newest picture already has my look.

On the real phone, [Lutty Snap](190-lutty-snap-iphone-NEXT.md) opens the newest item, applies the remembered look and Auto, and offers crop or clip trim. Check HDR appearance on receipt, Instagram output and original preservation. Target ten seconds from shutter to ready in WhatsApp and at most two taps beyond Photos. Try a Live Photo with playback and another key frame. Ordinary sharing stays immediate.

### 24.7 · Share a starred Sony photo from the phone · High · S1

> I star a Sony photograph while out. It appears in Snap ready to share.

[Probe transfer early](sony-a7c2/iphone-app.md) on an existing network or phone hotspot. Keep the phone off the camera’s own Wi-Fi. Target under fifteen seconds from capture to ready in WhatsApp once connected. Offer the best available camera picture now and develop the originals later on the Mac. If transfer fails on the real body, record the limitation and retain Mac delivery. A Mac-assisted run does not count as a phone-only pass.

## Finish the shoot

### 24.8 · A draft is waiting when I get home · Essential · S4, S10

> I connect the card and phone, make tea and return to ten suggestions.

Combine 200 mixed files in capture order, including mismatched camera clocks, RAW companions, bursts, brackets and clips. Show the first picture within one second. Prepare an editable [Style & Send](149-finish-shoot-NEXT.md) selection with matched colour, crops, a carousel and optional Reel. Explain the picks. Swap one and finish within five minutes of hands-on time. Interrupt and reconnect without missed files or duplicates. Pause background work while teaching live. Review the parked `drafts-on-arrival` work first.

### 24.9 · Saturday’s WhatsApp photo becomes Tuesday’s post · Essential · S3, S5

> The card is gone. Give me an Instagram version without repeating my edits.

From Shared, reopen the retained originals, contributing frames, reference, recipe, look, crop and delivery choices. Make an [independent version](123-edit-snapshots-and-virtual-copies-NEXT.md) in at most six actions. Confirm the first delivery is unchanged. Repeat with a clip, Clip Sequence and Reel. If sources are missing, offer relinking and never silently grade the compressed copy. Review `clip-exports-shared-history`.

### 24.10 · Make the moment move · High · S1, S4

> Show the candles going out, or turn waterfall spray into a long exposure.

Use a Sony burst or the paired motion of an [iPhone Live Photo](191-iphone-to-mac-NEXT.md). Choose the key still, play a short moving photo, loop, bounce or align a long exposure. Check timing, available audio, gaps and the stationary background. A still-only file remains a still. Removing passers-by is optional and may use only background actually observed.

## Teach and delegate

### 24.11 · A class students can navigate · Essential · S7, S8

> I remove breaks from a two-hour class and give students named chapters.

[Finish Recording](178-finish-recording-NEXT.md) suggests editable names from marks or transcript changes. Cut five minutes, then verify later chapters, screen, sound and captions stay aligned. Seek to the exported MP4 and MOV chapters and compare the optional website list. Preserve privacy checks and export refusals. Target under ten hands-on minutes per recorded hour, timing required privacy review separately. Review `name-class-chapters`.

### 24.12 · Ask an agent to finish yesterday’s shoot · High · S4, S10

> Merge the brackets, clean up the night shots and prepare an eight-picture carousel.

Using [lutty-cli and Automation](142-automation-and-cli-NEXT.md), inspect proofs and return an ordinary editable draft with reasons. Ask for three alternatives or a warmer version. Replace one pick without losing the rest. Replay from the same originals and compare to the app. Report a missing input explicitly. Never send, post, delete originals or upload private material as part of preparing a draft.

## Preserve inputs for v2.5.0

This supports [Lutty 3D](release-2.5-NEXT.md) within the existing milestones. No scan UI or scene reconstruction is required in v2.4.

- **M1–M2 · Photographic quality.** Keep original pixels, exposure groups, lens and calibration metadata, masks and alignment transforms separate from developed stills. Record crop, orientation and lens correction so points can be traced to source pixels. A burst merge must never replace the original viewpoints.
- **M3–M4 · Capture and mobile.** Define a session containing viewpoints, each with one or more frames. Retain stable IDs, source times and timebases, device and lens profiles without serial numbers, and available calibration and motion. Prototype a short ARKit capture on the real phone to check timing, pose, depth and confidence pairing. Record missing observations explicitly. Keep normal Snap fast and free of extra permissions.
- **M5–M6 · Shoot and delivery, Recording and protection.** Round-trip two overlapping viewpoints with a bracket at each through import, development, draft, reopen, relink and CLI inspection. Recover the original frames and associations even after changing the chosen still. Check a plain untracked photo too. Keep private sensor data out of shared exports.

## Milestone demonstrations

| Milestone | Show the result | Scenarios |
|---|---|---|
| M1 | Import a three-frame bracket and compare it with an enhanced single RAW in SDR and HDR. | 24.1, 24.5 |
| M2 | Clean up a handheld night shot, pick an expression and play the burst. | 24.2, 24.3, 24.10 |
| M3 | Take and develop a photograph with one Sony shutter action. | 24.4 |
| M4 | Share from the actual iPhone and report the Sony transfer result. | 24.6, 24.7 |
| M5 | Prepare a mixed shoot, remove the card and make a second delivery. | 24.8, 24.9 |
| M6 | Navigate an edited lesson, replay an agent draft and verify recovery across the release. | 24.11, 24.12 |

The [four streams](parallel-streams.md) may overlap. Start device feasibility checks early. Inspect parked branches against current main before reuse. A branch or a generated fixture alone cannot establish a real-device result.

## Release trial

Use [Plan 160](160-workflow-benchmarks-NEXT.md) to record the build, device, elapsed and hands-on times, corrections, failures and preference per scenario. Mark untried cases explicitly. Keep private originals local. Give each workflow a tutorial and help. Check reversible edits, CLI and Automation replay where supported, cancellation, reopening, metadata privacy and preview/export agreement. Keep ordinary sharing, trimming and live teaching fast.

On one outing photograph a backlit portrait, cloudy landscape, dim restaurant, moving group, night street and everyday scene with both cameras. Blindly compare the iPhone result, Sony JPEG, single developed ARW and Lutty merge at matched output size. Judge colour, detail, motion, noise, naturalness and overall preference. Time both WhatsApp and Instagram routes, including transfer. Record when the best single shot wins.

**Outside v2.4.0.** Leave full RAW burst processing on the phone, face replacement, super-resolution, focus stacking, panoramas, custom model training, advanced video HDR mastering and major timeline or collection work for later consideration.
