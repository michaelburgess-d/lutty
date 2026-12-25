# macOS Platform APIs

A catalogue of macOS system features Lutty has not yet adopted, with where each goes and what stays deferred. Owner rule (4 December 2026): **defer anything that needs proper signing.**

## Already shipped

Checked against the codebase on 25 December 2026:

- **Spotlight metadata** (`SpotlightMetadataReader.swift`): provisional folder sorting before native file reads finish.
- **Quick Look thumbnails and preview** (`QuickLookThumbnails.swift`, `WorkspaceQuickLook.swift`).
- **ShazamKit** (`MediaVersionLocator.swift`): matching trimmed copies to originals, with RMS envelope fallback.
- **Vision text recognition** (`VNRecognizeTextRequest` in `CompositeAnalysis.swift`).
- **Continuity Camera & Desk View detection** (`RecordCaptureDevices.swift`).
- **ImageIO depth and mattes inside iPhone photos** (`ImageIOMatteProvider.swift`, `ImageIODepthProvider.swift`).
- **Viewer on a second screen** (`Show Viewer On…` in `ExternalViewerWindow.swift`).
- **Dock progress and long-job notifications** (`DockProgressReporter.swift`, `LongJobNotifier.swift`).

## Rules for adopting a system feature

- **Check at run time.** Lutty targets macOS 14. Anything newer runs only behind an availability check.
- **Always have a fallback.** A missing or failing system feature degrades to existing behaviour, never to an error.
- **Say when data leaves the Mac.** Anything using the network is off by default and listed in Settings › Privacy.
- **Ask for a permission only when the feature is used,** with a plain explanation first.
- **No private interfaces** beyond the virtual display already accepted for Live Stream.

## Remaining work

### Adopted in other plans

| System feature | Used for | Goes in | Fallback |
|---|---|---|---|
| Spatial audio mix (`CNAssetSpatialAudioInfo` / `AUAudioMix`) | Use the iPhone's 4-channel spatial track to bring voice forward (macOS 26+) | Audio / Clear Speech ([21](21-clear-speech-NEXT.md)) | Use the stereo track only (current behaviour on macOS 14–15) |
| Core Audio process taps | Record sound from one chosen app (believed macOS 14.2+, own permission prompt) | Record | Whole-system audio |
| Continuity Camera system video effects | Studio Light / Portrait controls alongside Desk View | Record | Ordinary camera capture |
| `RecognizeDocumentsRequest` | Read structured slide titles, paragraphs and tables directly (macOS 26+) | Composite / teaching | `VNRecognizeTextRequest` |
| MapKit snapshots | A map of where clips were shot as a title-card background (behind Privacy switch) | Reel / Composite | Colour or picture background |
| TipKit | Timely tips if replacing or extending `TimelyTips` | Everyday UX ([97](97-ui-polish-pass-NEXT.md)) | Existing `TimelyTips`, tooltips and tutorials |
| Haptics (`NSHapticFeedbackManager`) | Small feedback for snaps and long jobs | Everyday UX ([97](97-ui-polish-pass-NEXT.md)) | None needed |
| MetricKit and Instruments signposts | Hang and crash diagnostics; Instruments traces | Robustness ([99](99-robustness-performance-and-code-quality-pass-NEXT.md)) | Existing profiler log |

### Cinematic-mode video (specified here)

iPhone Cinematic videos store per-frame depth and focus decisions. `WorkspaceDepth.swift` already probes for Cinematic clips, but the UI is hidden per `DECISIONS.md` §5 because focus and aperture controls do not yet render into preview or export.

- **Use.** For a Cinematic clip, expose a **Focus** control to pick a subject and adjust background blur, using the clip's recorded depth via `Cinematic` (`CNAssetInfo`, `CNScript`, `CNDecision`, `CNRenderingSession`).
- **SDK note (27.2 SDK):** `CNAssetInfo.isCinematic(asset:)` is deprecated in macOS 27 in favour of `cinematicCapability(for:)`, which needs an availability check.
- **Export.** Render chosen focus decisions identically in preview and export before unhiding the controls.

### Conditional on a newer macOS

Used behind availability checks; each could replace a model download in [Plan 20](20-captions-and-transcript-editing-NEXT.md).

| System feature | Used for | Believed to need |
|---|---|---|
| On-device speech transcription (`SpeechAnalyzer`) | Captions and transcript editing without downloading a speech model | macOS 26 |
| Translation | Translated captions | macOS 15 |
| On-device language model (Foundation Models) | Draft titles, chapter names and a description from a transcript | macOS 26, with Apple Intelligence on |

### Deferred until Lutty is properly signed

Each needs an extension, an entitlement or Xcode's build step, none of which the current ad hoc, Xcode-free build provides. They join the virtual camera as features a Developer ID signature would unlock (open in `Docs/OPEN_ISSUES.md`).

| System feature | Would give | Blocked by |
|---|---|---|
| App Intents | Enhance, Export with preset and Unify as actions in Shortcuts, Spotlight and Siri (first to revisit if signed) | Metadata step believed to need Xcode's build tools |
| Finder Quick Actions | Right-click files in Finder and export with a Lutty preset | An app extension |
| Photos editing extension | "Edit in Lutty" inside Photos | An app extension |

## Probes still needed on real footage

Probe scripts live in `Scripts/probes/` (`probe_spotlight.py`, `probe_shazam.swift`, `probe_text.py`, `probe_auxiliary.py`, `probe_cinematic.py`, `probe_spatial_audio.py`). Earlier runs on macOS 26.6.2 used bundled samples and synthetic files; still open:

- Real iPhone Portrait photos (`probe_auxiliary.py`), Cinematic clips with focus events (`probe_cinematic.py`), and spatial-audio clips (`probe_spatial_audio.py`).
- Recordings with slides and name labels (`probe_text.py`), folders Spotlight excludes and removable drives (`probe_spotlight.py`), and runs on macOS 14 and 15.

## Verification and risks

- **Availability:** test each adoption both with the feature present and stubbed absent so the fallback stays valid.
- **Privacy:** with every Privacy switch off, nothing in this plan makes a network request.
- **Hands-on:** haptics, notifications from an ad hoc build, Desk View, system video effects and television output need a person.
- **System drift:** isolate each API behind a small type with a fallback. Raising the macOS 14 floor is an owner decision. Apple Intelligence cannot be assumed on.
