# Live Transcription and Live Captions

Transcribe speech **while it is being taught**: a live caption bar rendered into the Stream composition so Zoom/Teams viewers get captions from Lutty itself, a private live transcript for the presenter, and a time-stamped transcript draft saved with every recorded session, ready for [Plan 20](20-captions-and-transcript-editing-NEXT.md) to refine into finished captions. Approved for `-NEXT` on 7 Dec 2026 as part of the live technical educator set (plans 118–124).

## Why

Meeting-app captions are outside the presenter's control: they may be off by policy, unavailable to guests, styled illegibly, or absent from the recording students rewatch later. A technical educator also needs the *record* — searchable words aligned to the lesson timeline — without waiting for a post-hoc transcription pass before they can find, clip or caption anything. Doing it live, on-device, covers accessibility in the room and produces the draft that plans 20 and 121 consume afterwards.

Live is a different trade-off from Plan 20's file transcription: latency and stability matter more than the last point of accuracy, and partial results must be revised in place without flickering the audience's caption bar. The two plans share vocabulary, caption styling and storage, but the live engine is its own component.

## Experience

### Live captions on air (Stream)

- `Record › Stream › Live Captions` toggle (also menu bar, Plan 118): when On Air, the programme picture gains a caption bar rendered by the live compositor, so captions are part of the shared display in every meeting app and in `Record too` captures.
- The bar follows Plan 119's configurability rule: position (bottom/top/custom slot), size as a percentage of frame height, backing opacity, one/two lines, and text colour — bundled into the same profile system (`Off · Subtle · Classroom · Code Demo · Custom`) with a `Captions` element. Presenter Programme shows the caption engine's state (`Listening · English`, `No speech detected`, model needed) outside the on-air picture.
- Words appear incrementally; only the still-uncertain tail of the current line may change, committed words never rewrite — the bar must read calmly for viewers who depend on it.

### Presenter transcript

- A private, scrolling transcript in the Stream/Capture inspector (never on the virtual display): click a line to drop a Mark at that moment, search the words said so far, and see filler-heavy or low-confidence spans subtly flagged. Copying from it mid-session gives accurate quotes for chat answers.

### Recorded sessions

- With Capture recording or Stream's `Record too`, the live transcript is written as a time-stamped sidecar (`transcript-live.json` + plain-text rendering) in the session manifest, on the shared clock. Opening the session in Composite shows it immediately; running Plan 20 later replaces it with the refined offline transcript through Plan 20's existing `Replace Captions…` review, preserving any corrections made to the draft.
- Clip Sequence ([Plan 121](121-lesson-to-clips-NEXT.md)) can use the live draft for speech-bounded trims and title suggestions before offline transcription has ever run.

## Design

- **Engine:** Apple Speech where available (macOS `SpeechAnalyzer`/`SpeechTranscriber` on newer systems behind availability checks per [Plan 94](94-macos-platform-apis-NEXT.md), `Speech` framework recognition otherwise), chosen for streaming latency and zero download; the Plan 00 model store only gets involved if a future stage adds a streaming Whisper option. Everything runs on-device; audio never leaves the Mac.
- **Input:** the same microphone stream Capture records (plus, optionally, a second input for a guest/room mic), tapped before voice processing so captions reflect what was said, with voice-activity gating to idle cheaply during exercises and breaks.
- **Timing:** every result carries session-clock timestamps at recognition time; the caption bar renders from a small ring of recent cues in `LiveCompositor` (an overlay pass beside Plan 119's), so preview, Stream output and `Record too` pixels agree.
- **Stability policy:** partial hypotheses are held in a short commit window (configurable, default ~0.8 s) so the visible line settles instead of jittering; end-to-end target is captions on screen within about 1–2 s of speech on supported hardware, measured and shown in setup (`Engine: Apple Speech · ~1.2 s`).
- **Storage:** the live draft uses Plan 20's cue/token model with a `liveDraft` provenance flag, so promotion to a finished `CaptionTrack` is a Plan 20 operation, not a format conversion.

## Implementation

### New files

- `Sources/LuttyCore/LiveTranscript.swift` — live cue model (Plan 20-compatible), stability/commit policy as pure logic over timed partial results, sidecar writer/reader.
- `Sources/LuttyApp/Record/LiveCaptionEngine.swift` — Apple Speech streaming adapters, availability/engine selection, latency measurement.
- `Sources/LuttyApp/Record/LiveCaptionOverlay.swift` — caption-bar rendering pass for the live compositor and its profile settings UI.

### Existing files to change

- `Sources/LuttyApp/Record/LiveCompositor.swift`, `StreamWorkspace.swift`, `StreamPanel.swift`, `RecordWorkspace.swift` — overlay pass, engine lifecycle with On Air/recording, presenter transcript UI.
- `Sources/LuttyCore/Record/RecordSession.swift` — `transcript-live` manifest entries.
- Plan 20's `CaptionTrack` import path — accept a `liveDraft` as the starting track in `Text › Captions`.

## CLI contract

```sh
lutty-cli stream captions show
lutty-cli stream captions set --on true --position bottom --size 5
lutty-cli transcript live show --session PATH
lutty-cli transcript live promote --session PATH   # hand the draft to Plan 20 as the caption track
```

## Verification

- Commit-policy unit tests over recorded partial-result streams: committed words never change, visible-line churn stays within the configured window, and cue timestamps are monotonic on the session clock.
- Latency harness: a spoken-number fixture through a virtual audio device measures speech-to-caption delay on the test Mac; the setup readout matches the measured value within tolerance.
- Accuracy spot-check on a technical-vocabulary script (command names, flags, file paths) reports word error honestly in the plan's verification notes — live captions are an aid, and Plan 20 remains the accuracy path for published captions.
- Hands-on: teach a 10-minute session to Zoom and Teams with `Record too`; viewers confirm legibility at 720p, and the saved draft opens in Composite aligned to the spoken words.

## Stages

1. **Live draft + presenter transcript** during Capture/Stream recording (no on-air bar yet): sidecar, search/mark, Composite hand-off.
2. **On-air caption bar** in Stream with profile-controlled styling and the menu-bar toggle.
3. **Polish:** second-input (guest mic) captions with speaker labels, engine choice (Apple Speech vs future streaming model via Plan 00), latency readout in Settings.

## Dependencies

[Plan 20](20-captions-and-transcript-editing-NEXT.md) for the shared caption model and offline refinement (stage 1 here can land on the provisional model if it goes first, but the pair should be designed together), Plan 83 live compositor, Plan 82 session clock/manifest, [Plan 119](119-live-legibility-and-show-keys-NEXT.md) profile system, [Plan 94](94-macos-platform-apis-NEXT.md) availability strategy.

## Risks and open questions

- Live recognition of dense technical vocabulary (identifiers, flags, acronyms) will be visibly imperfect; the UI must present captions as live aid, not transcript truth, and Plan 20 correction remains the publishing step.
- Speech-recognition permission and per-locale asset downloads are system-managed; the setup panel must state engine, language and download state plainly before a session, never mid-lesson.
- Offer saved sessions to [project search](143-shoot-search-NEXT.md) only when imported and indexing is enabled. Keep private presenter text and unstable live hypotheses out of search, on-air overlays and export. Wider cross-project archives remain out of scope.

## Reconcile a saved recording

Store finalised spans, stream IDs and the capture time basis separately from transient on-screen hypotheses. After recording, [141](141-edited-sources-and-sync-NEXT.md) maps them to session time once. [20](20-captions-and-transcript-editing-NEXT.md) refines against original audio and aligns overlapping spans by time and text. Preserve presenter bookmarks and user corrections, offering a comparison where alignment is ambiguous. Replace the indexed draft atomically and retain a draft badge if refinement fails.

Simulate a revised partial sentence, input dropout and a clock correction. Verify one search hit for the finished sentence at the correct playback time, no duplicate cues and no private text in the shared picture. Stopping transcription must leave recording and streaming running.
