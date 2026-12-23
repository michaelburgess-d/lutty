# macOS Platform APIs

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in 65, 66, 58 as UX-207, 252, 254. See plan 65 for the shared patterns.

A catalogue of macOS system features Lutty does not use yet and should, with where each one goes. Most are adopted inside another plan; this document is the single list, holds the items that have no other home, and records what is deferred and why.

The owner asked for this on 4 December 2026, with one rule: **defer anything that needs proper signing.**

## How firm this is

The list came from knowledge of the SDK, not from documentation looked up at the time. Every name and version below must be confirmed against the SDK before it is built. Each item therefore starts with a small probe that checks the API exists and behaves as expected on macOS 14, 15 and the current release.

The original inventory dates to 4 December. Check current imports and shipped behaviour before scheduling any item.

## Rules for adopting a system feature

- **Check at run time.** Lutty targets macOS 14. Anything newer is used only behind an availability check.
- **Always have a fallback.** A missing or failing system feature degrades to the existing behaviour, never to an error.
- **Say when data leaves the Mac.** Anything that uses the network is off by default and listed in Settings › Privacy (plan 96).
- **Ask for a permission only when the feature is used,** with a plain explanation first.
- **No private interfaces** beyond the one already accepted for the virtual display in plan 83.

## Catalogue

### Adopted in other plans

| System feature | Used for | Goes in | Fallback |
|---|---|---|---|
| Spotlight metadata | Capture date, location, duration, size and codecs for a whole folder without opening each file | 53 | Read each file with AVFoundation |
| Quick Look thumbnails and preview | Instant tiles from the system's thumbnail cache; preview an original | 53 | Lutty's own poster decode |
| ShazamKit custom catalogues | Find where a trimmed copy sits in its original; line up separately recorded sources by sound | 53, 80 | Envelope cross-correlation |
| Vision text recognition | Name scenes from slide titles; read name labels in meeting recordings; tell screen content from camera | 80, 81 | Unnamed scenes; user picks |
| Spatial audio mix | Use the iPhone's extra spatial track to bring voice forward | 22 | Use the stereo track only |
| Core Audio process taps | Record sound from one chosen app | 82 | Whole-system audio |
| Continuity Camera | Desk View as an overhead content camera; system video effects | 82 | Ordinary camera list |
| MapKit snapshots | A map of where clips were shot as a title-card background | 80, 70 | Colour or picture background |
| TipKit | Timely tips that introduce a feature once | 98 | Tooltips and tutorials only |
| MetricKit and signposts | Hang and crash diagnostics; Instruments traces | [99](99-robustness-performance-and-code-quality-pass-NEXT.md) | The existing profiler log |
| Haptics, Dock progress, notifications | Small feedback for snaps and long jobs | [97](97-ui-polish-pass-NEXT.md) | None needed |

### Adopted here

These have no natural home in another plan and are specified below:

- depth and mattes carried inside iPhone photos;
- Cinematic-mode video;
- showing the viewer on a second screen or television.

### Conditional on a newer macOS

Used behind availability checks; each could replace a model download in [plan 20](20-captions-and-transcript-editing-NEXT.md).

| System feature | Used for | Believed to need |
|---|---|---|
| On-device speech transcription (`SpeechAnalyzer`) | Captions and transcript editing without downloading a speech model | macOS 26 |
| Translation | Translated captions | macOS 15 |
| On-device language model (Foundation Models) | Draft titles, chapter names and a description from a transcript | macOS 26, on a Mac with Apple Intelligence turned on |

### Deferred until Lutty is properly signed

Each needs an extension, an entitlement or Xcode's build step, none of which the current ad hoc, Xcode-free build can provide.

| System feature | Would give | Blocked by |
|---|---|---|
| App Intents | Enhance, Export with preset and Unify as actions in Shortcuts, Spotlight and Siri | The metadata step is believed to need Xcode's build tools |
| Finder Quick Actions | Right-click files in Finder and export with a Lutty preset | An app extension |
| Photos editing extension | "Edit in Lutty" inside Photos | An app extension |

They join the virtual camera (plan 83) as things a Developer ID signature would unlock. That signing decision is open in `OPEN_ISSUES.md`.

## Items specified here

### Depth and mattes inside iPhone photos

Portrait photos, and many ordinary iPhone photos, carry extra images alongside the picture: a depth map, and mattes for the person, hair, skin, teeth and sometimes glasses and sky. ImageIO can read them.

- **Use.** Offer them as ready-made masks in the Mask picker of plan 10 (Person, Hair, Skin, Sky) and as the depth source for plan 11, in place of running a model.
- **Why it is better.** They were made by the camera at capture with data a later model does not have, they cost nothing to compute, and they need no download.
- **Where it shows.** A small "From camera" marker on a mask or depth map that came from the file.
- **Fallback.** When the file has none, the model path in plans 10 and 11 runs as planned.
- **Care needed.** The mattes are lower resolution than the photo and must be scaled and oriented with the picture, including after lens correction and crop.
- **Status.** ImageIO auxiliary portrait/hair/skin/sky matte detection and import (`ImageIOMatteProvider`, `"From camera"` badge, `mask set --kind hair|skin|sky` and `person` preference) landed with plan 10 Milestone 2 on `ws2/a-ml-masks-depth`; ImageIO auxiliary disparity/depth detection, EXIF orientation decode, `"From camera"` badge, `depth analyze|status|export`, and seamless ML fallback (`ImageIODepthProvider`) landed with plan 11 Milestone 3 on `ws2/a-ml-masks-depth`.

### Cinematic-mode video

iPhone Cinematic videos store per-frame depth and the focus decisions made while shooting. The Cinematic framework can read them and re-render the blur.

- **Use.** For a Cinematic clip, a **Focus** control in Picture: tap a subject to move focus, and a slider for the amount of background blur.
- **Relation to plan 11.** Plan 11 estimates depth for any clip. For Cinematic clips, the recorded depth is used instead and is better.
- **Detection.** The clip is recognised from its tracks on open; other clips never show the control.
- **Export.** The chosen focus is rendered into the exported frames like any other edit, so preview and export match.
- **Stage.** After plan 11's controls exist, since it shares them.

### The viewer on a second screen

Checking a film on a television is a common last step.

- **Use.** A **Show Viewer On…** menu listing connected displays, including a television reached by AirPlay when macOS presents it as a display. The chosen display shows the graded picture full-screen while the controls stay on the main screen.
- **Why not simply AirPlay the player.** Lutty draws its own graded picture; handing the system the original player would show the ungraded source.
- **Shared code.** The full-screen output window is the one plan 83 builds for its real-display fallback.

## Notes on items adopted elsewhere

Details that belong with the catalogue; the behaviour is specified in each home plan.

- **Spotlight metadata** is a fast first answer, not the last word. It may be missing on external or excluded volumes, and it does not keep the original time zone of a capture date. Plan 53 reads Spotlight first to sort at once, then confirms from the file in the background.
- **ShazamKit** is designed for recognising music. Whether its signatures locate speech, wind and engine noise reliably is unknown. Plan 53's script compares it with envelope correlation on real clips before either is chosen.
- **Spatial audio.** The reference folder's iPhone clips carry a 4-channel spatial track beside the stereo one, and in one of 59 clips the spatial track came first. The system's audio mix needs macOS 26: the SDK marks `Cinematic.CNAssetSpatialAudioInfo` and AudioToolbox's `kAudioUnitSubType_AUAudioMix` as macOS 26.0 and later. On macOS 14 and 15, plan 22's rule of using the stereo track stands.
- **Process taps** are believed to need macOS 14.2 and their own permission prompt for audio capture.
- **MapKit snapshots** use the network, so they sit behind the same Privacy switch as place names.
- **Notifications** from an ad hoc signed app should be checked; if they are unreliable, Dock progress alone is enough.

## Probes

One script per system feature in `Scripts/`, each printing whether the feature is available on this Mac and one real result:

| Script | Prints |
|---|---|
| `probe_spotlight.py` | Indexed fields for each file in a folder, and how many files had none |
| `probe_shazam.swift` | The offset found for a known trimmed pair, beside the envelope method's offset |
| `probe_text.py` | Text read from sampled frames of a screen recording, with time taken |
| `probe_auxiliary.py` | Which depth maps and mattes each photo in a folder carries, and their sizes |
| `probe_cinematic.py` | Whether a clip is Cinematic and its focus events |
| `probe_spatial_audio.py` | Audio tracks and layouts per clip, and whether a system mix is offered |

These are measurements, not tests. Their results are recorded in this plan and decide which items proceed.

### What the SDK confirmed

Checked against the macOS 27.2 SDK headers and Swift interfaces on 5 December 2026.

- **Text recognition.** `VNRecognizeTextRequest` revision 3, with automatic language detection, works from macOS 13, so it covers Lutty's macOS 14 floor. The Swift `RecognizeTextRequest` needs macOS 15. `RecognizeDocumentsRequest`, which returns a document's title, paragraphs and tables directly, needs macOS 26; it suits naming scenes from slide titles where available.
- **Depth and mattes.** All ImageIO auxiliary types Lutty needs (depth, disparity, portrait matte, skin, hair, teeth, glasses and sky mattes) are available well below macOS 14. Only the ISO gain map needs macOS 15.
- **Cinematic.** `CNAssetInfo`, `CNScript`, `CNDecision` and `CNRenderingSession` are macOS 14. `CNAssetInfo.isCinematic(asset:)` is deprecated in macOS 27 in favour of `cinematicCapability(for:)`, which needs an availability check.
- **Spatial audio mix.** macOS 26 only, through `Cinematic.CNAssetSpatialAudioInfo` and `AUAudioMix`, as noted above.

### What the probes found

The Spotlight probe, on macOS 26.6.2, found dates, durations, sizes, codecs and pixel dimensions for every video in a 59-file folder, coordinates for 53, and no camera make or model. The dates matched Lutty's own reading on every clip. A pass took 22 to 58 ms. Folders Spotlight doesn't index, and removable drives, are untested.

The remaining four Plan 94 probes now exist, run on macOS 26.6.2 with the 27.2 SDK. Each compiles a small Swift helper into `.build/probes/`, prints what is available on this Mac, and anonymises file names. No real iPhone Portrait photos, Cinematic clips or spatial-audio clips are on this Mac, so three of the probes were checked on the bundled samples, plus throwaway synthetic files for the positive paths.
- `Scripts/probe_text.py` read five frames of a 20.5-second, 1560 × 972 screen recording. Accurate mode took 378 ms a frame on average (283–298 ms warm) and found 36–69 lines a frame. Fast mode took 58 ms a frame (48–51 ms warm), with lower confidence on small interface text. `RecognizeDocumentsRequest` took 318–363 ms on one frame and returned a title, paragraphs and a table.
- `Scripts/probe_auxiliary.py` found no depth or mattes in the three bundled photos (144 ms). A synthetic HEIC confirmed that it reports a disparity map and a portrait matte with their sizes.
- `Scripts/probe_cinematic.py` reported the four bundled clips as not Cinematic (32 ms). `CNObjectTracker` is supported on this Mac.
- `Scripts/probe_spatial_audio.py` listed tracks, channel layouts and the default track for the four bundled clips (48 ms). A synthetic MOV with a quad track and a stereo track confirmed that it reports track order, layouts and the default track correctly. The system spatial mix is available on this Mac (macOS 26).
- Still open: runs on real Portrait photos, Cinematic clips (focus events) and spatial-audio clips from the 59-clip reference folder; recordings with slides and name labels; and runs on macOS 14 and 15.

## Verification

- **Availability.** Each adoption is tested with the feature present and with a stub that reports it absent; the fallback gives a correct result.
- **No surprises on the network.** With every Privacy switch off, nothing in this plan makes a request.
- **Per item,** in its home plan's tests: sort order from Spotlight equals sort order from files; a camera matte lines up with the photo after crop and rotation; a Cinematic focus change renders the same in preview and export.
- **Hands-on.** Haptics, notifications, Desk View, system video effects and a television display need a person.

## Stages

1. **Probes.** Run all six on real footage and record the results.
2. **Spotlight and Quick Look** in plan 53. Small, and they serve the folder-open budget in plan 99.
3. **Text recognition** in plans 80 and 81.
4. **Camera mattes and depth** with plans 10 and 11.
5. **Spatial audio mix** in plan 22, if the probe confirms it.
6. **Record additions:** Desk View, system effects, per-app audio, in plan 82.
7. **Cinematic focus,** after plan 11.
8. **Viewer on a second screen,** with plan 83's output window.
9. **Conditional items** for newer macOS, with plan 20.
10. **Small polish** in pass 97; TipKit in pass 98; MetricKit in pass 99.

Size: **M** for the items specified here. The rest is counted in the home plans.

## Risks and open questions

- **Unconfirmed availability.** Several versions above are from memory. The probes exist to settle them.
- **System features change between releases.** Each is isolated behind one small type with a fallback, as the virtual display is.
- **Raising the minimum macOS.** Three items need a newer system than 14. They work behind checks, but supporting two code paths has a cost. Whether to raise the floor is an owner decision; dropping Intel has already removed the oldest machines.
- **Apple Intelligence** must be turned on by the user for the language model. Lutty cannot assume it.
- **Permissions add friction.** Per-app audio and notifications each prompt. Ask only on first use.
- **Deferred items may become cheap later.** If signing is adopted for other reasons, App Intents is the first to revisit: the action registry already names every command.
