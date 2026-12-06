# Transport and Preview

**Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

Regroup the preview transport row by consequence, label controls that act on the file, reconcile the duplicate scrubbers and speeds, put a plain-language front door on Enhance, add a visible hold-to-Compare control, make canvas gestures consistent, surface preview identity and stage labels, fix Multi preview layout and captions, make the Moments and Save Frame menus speak plainly, and add second-display viewing (**Show Viewer On…**).

Takes the preview and transport UI follow-ons from [plan 56](56-one-preview-area-and-custom-layout.md), [plan 60](60-scopes-LATER.md), [plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md), [plan 90](90-one-press-enhance-LATER.md), [plan 94](94-macos-platform-apis-NEXT.md), and the viewer slice of [plan 97](97-ui-polish-pass-LATER.md).

## Why

The preview canvas is generous and calm, but the 34 pt row directly beneath it packs roughly fifteen targets into one undifferentiated strip (`crops/tray-menus--tray.png`, `shots/00-launch.png`) that interleaves playback, file-writing, undoable edits, AI navigation and window layout as if they carried the same consequence. Enhance sits 30 px from Full Screen Preview; Grab Frame sits between playback menus; three "magic" glyphs (Moments, Enhance, Clean Up), two diagonal-arrow glyphs (Expand Preview, Full Screen Preview), two identical circular reset glyphs, and up to three grid glyphs compete without labels.

Four deeper preview failures compound this:

1. **Duplicate scrubbers and confusable speeds.** A thin transport playhead sits 30 px above the precise, snapping timeline ruler with a second clock format, and **Playback speed** (view-only, never exported) shares the word "Speed" with exported **Shot Speed**.
2. **Blind Enhance and invisible Compare.** Enhance runs two defaults with drifting names ("Color", "Audio", "Source Auto") and no pre-run explanation, and there is no visible Compare button anywhere in the UI — before/after relies on knowing the unlabelled grave-accent hold chord (`` ` ``).
3. **Inconsistent canvas gestures and silent state.** Click-to-play works only on Media (with a double-click delay caused by a hidden Media-only double-click → Full Screen gesture), plain vertical scroll silently alters preview speed, and the canvas gives no stage identity for Export letterboxing, Compare, Multi, or stills (which face a nearly empty row).
4. **Hard-to-read Multi preview.** Selecting several files never hints at Multi; landscape clips render as thin strips in tall black cells with detached top labels, tiny 11 px solo targets, no per-file edit summaries, and an ambiguous `Profile Grid` / `Compare` toggle in the transport row.

None of this changes Lutty's visual language or edit pipeline. Every fix regroups, labels, clarifies or defaults within the existing dark preview-and-tray chrome.

## Patterns applied

This plan implements shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md); do not invent local variants:

- **UXP-3 What's applied** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — per-file edit summaries on Multi cell captions (`UX-032`).
- **UXP-4 Mode bar (and passive stage label)** ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — locking group (c) file-acting controls while an editing mode owns the canvas (`UX-025`), and passive stage labels for `"Original"` / `"Before Styles"`, `"Export preview · …"`, `"Multi · N files"` and `"Frame preview"` (`UX-029`, `UX-031`).
- **UXP-5 Scope and target grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) — Multi entry hint and scoped `Find Moments in N Selected Videos` (`UX-032`, `UX-033`).
- **UXP-6 Status contract (two trays)** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — post-Enhance confirmation in the preview tray's middle last-command read-out (`UX-028`); idle identity and second-display state in the info area's slot 1 (`UX-031`, `UX-252`, implemented with [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)).
- **UXP-7 Reset and undo grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — removing standalone Reset Playhead and Reset Speed glyphs in favour of clicking the timecode / `"1×"` (`UX-025`, `UX-027`).
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — en-GB spelling (`Colour`, `Normalise`, `Centre`), **Save Frame**, **AI Clean Up**, **Preview Speed** vs **Shot Speed**, **Clear Suggested Moments**, **Reel Cover**, and O-18 tooltips (`UX-026`, `UX-027`, `UX-028`, `UX-033`).
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — disabled reasons on mode-locked transport actions, Compare during crop, Moments items with no moments, Multi fallback on video, and **Show Viewer On…** with one display (`UX-025`, `UX-029`, `UX-032`, `UX-033`, `UX-252`).
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — Moments, Save Frame and **View › Show Viewer On ›** menus showing shortcuts and checkmarks (`UX-033`, `UX-252`).
- **UXP-11 Labels over glyphs** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — permanent short labels on file-acting transport controls and `Side by Side | Profile Grid`; view-only controls grouped and icon-only (`UX-025`, `UX-026`, `UX-032`).
- **UXP-12 Gesture grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) — uniform canvas click precedence, immediate click-to-play, retiring hidden double-click-to-Full-Screen and plain-scroll-to-speed (`UX-030`).
- **UXP-13 Preview truth (view vs output)** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — visible hold-to-Compare, Preview Speed separated from Shot Speed, zoom readout in the Preview group, stage labels, and clean second-screen output (`UX-027`, `UX-028`, `UX-029`, `UX-030`, `UX-031`, `UX-252`).

## Decisions applied

All decisions below were approved on 6 Dec 2026 and are settled:

- **O-5 (Enhance's first press):** The first Enhance press per media kind (photo, video) opens the popover with outcome lines instead of running; earlier Enhance history counts as having seen it. Subsequent presses run directly.
- **O-6 (Names of the automatic tools):** Enhance, **Auto Adjust**, **Normalise Source**, **Input Profile**, **Remember My Tweaks** (value `"Auto Adjust + my tweaks"`). Enhance steps are named **Colour**, **Level & Frame**, and **Loudness** everywhere.
- **O-7 (Unify vocabulary):** Keep **Reel Cover** (do not rename to "Cover Frame").
- **O-9 (Text labels in the transport; revises plan 56):** Permanent short text labels on controls that act on the file or enter a mode (**Moments**, **Save Frame**, **Enhance**, **AI Clean Up**); view-only controls (**Expand Preview**, **Full Screen Preview**) stay icon-only. Adaptive "label until first use" is not adopted.
- **O-10 (Layout vocabulary):** Region is named **Inspector** everywhere; Expand Preview tooltip reads `"Expand Preview — hides the inspector"`.
- **O-12 (Spelling):** British English (`Colour`, `Normalise`, `Centre`) in all display strings.
- **O-17 (Where Compare and zoom live):** In the transport's **Preview** (view-only) group, with [plan 60](60-scopes-LATER.md)'s viewer bar adopting the same location instead of a separate top-right bar. Viewer zoom controls themselves migrate out of Picture in [plan 69](69-picture-tab-UI-NEXT.md) (`UX-060`).
- **O-18 (Tooltip style):** Title Case control name, then one or two sentence-case sentences stating what it changes and its scope or reversibility; ~3 s display duration.
- **OA-1 / OA-2 (Two split trays):** Preview tray under the preview (Left: Timeline & Media toggles; Middle: Undo/Redo + last-command read-out; Right: `Reset UI · Jobs · History · Reset Edits`); Info area under the inspector (Identity, Scope, Applied, Mode, Progress). Identity text (`UX-031`, `UX-252`) lives in the info area's slot 1; Enhance's after-run confirmation (`UX-028`) writes to the preview tray's last-command read-out.

## Items

### UX-025 — Group the transport row by consequence

- **Sources:** `C-preview-01` · Evidence: `.build/ui-capture/tour-0.10.0/shots/00-launch.png`, `crops/tray-menus--tray.png`, `ax/00-launch.txt`, `ax/tray-enhance-popover.txt`.
- **Extends:** [Plan 56](56-one-preview-area-and-custom-layout.md) §Overlays in the preview (revises "plain icons in a row" per O-9); [Plan 90](90-one-press-enhance-LATER.md) §Enhance control; [Plan 97](97-ui-polish-pass-LATER.md) §4.
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)); UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Keep one 34 pt transport row and its existing glyphs, but split it into **three groups** separated by the existing divider and group gap, ordered left to right by consequence:
    1. **Playback:** Play/Pause, coarse scrubber (`UX-027`), time readout (`"0:04.5 / 0:10.0"`), and Preview Speed (`UX-027`).
    2. **Preview (view-only, icon-only allowed except labelled Compare):** **Compare** (`UX-029`), **Single | Multi**, viewer zoom readout/control (`UX-030` / [69](69-picture-tab-UI-NEXT.md) `UX-060`), **Expand Preview**, and **Full Screen Preview** (with the group gap between Expand and Full Screen, and optional **Show Viewer On…** menu item per `UX-252`).
    3. **Act on file (labelled, behind a divider):** **Moments**, **Save Frame**, **Enhance**, and **AI Clean Up** (`UX-026`).
  - Nothing that writes a file or edits the grade sits between view toggles, and Enhance is separated from Full Screen Preview by the divider and group gap.
  - Remove the standalone **Reset Playhead** and **Reset Playback Speed** icon buttons from the row (per `UX-008` in [65](65-ux-foundations-UI-NEXT.md) and `UX-027`), freeing width for the permanent labels.
  - **Compact width degradation** (in `ViewThatFits`, preserving usability down to 820 pt window width):
    1. Drop the total duration from the time readout (`"0:04.5"`).
    2. Fold **Moments**, **Save Frame** and **AI Clean Up** into one labelled **`Actions ▾`** menu.
    3. **Enhance** always retains its text label, and the scrubber never shrinks below `TimelineControl.comfortableWidth`.
  - **Mode lock (UXP-4):** While an active canvas mode owns the pointer (brush painting, retouch, crop draft, on-canvas text edit), group (c) controls are disabled with the active mode's reason tooltip (for example `"Finish painting first — Done or Esc"` or `"Apply or cancel the crop first"`).
- **Code anchors:** `../Sources/LuttyApp/WorkspaceTray.swift` (`WorkspaceTray.transportRow`, `ViewThatFits` tiers at lines 33, 81), `../Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControls` at line 144, `PreviewControlsRow` at line 254), `../Sources/LuttyApp/TransportView.swift` (`TransportView` at line 6, `TimelineControl.comfortableWidth` at line 88).
- **CLI, Automation and undo:** Arrangement only. Enhance, Moments, Save Frame and AI Clean Up keep their existing undo transactions, Automation steps and CLI paths (`edit enhance`, `media moments`, `export frame`). `ui action` identifiers and shortcuts do not change. Automation must never record blocked mode-lock clicks. Re-anchor tutorial spotlights targeting transport controls (coordinate with [98](98-help-and-tutorials-pass-UI-NEXT.md)).
- **Acceptance checks:**
  - Three visually distinct groups appear in order Playback | Preview | Act on file across video and still states (stills omit Playback and Moments/Save Frame, keeping Preview | Act on file).
  - At 820 pt width, Enhance still displays its text label, the scrubber stays ≥ `TimelineControl.comfortableWidth`, and Moments/Save Frame/AI Clean Up fold cleanly into `Actions ▾` without clipping.
  - Entering brush, retouch or crop mode disables every button in group (c) and surfaces the mode's reason tooltip.

---

### UX-026 — Label the file-acting transport controls; remove duplicate glyphs

- **Sources:** `C-preview-02` (parts 1, 2, 4; part 3 resets in `UX-008`; "label until first use" excluded per O-9) · Evidence: `crops/tray-menus--tray.png`, `ax/tray-enhance-popover.txt`, `ax/tray-multi-preview.txt`.
- **Extends:** [Plan 56](56-one-preview-area-and-custom-layout.md) §Overlays in the preview (revises "plain icons in a row" per O-9); [Plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md) (Profile Grid).
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)); UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)).
- **Severity:** major · **Effort:** S.
- **Experience change:**
  - Give all four file-acting controls permanent short text labels beside their existing glyphs in the secondary control font (O-9): **Moments**, **Save Frame** (renamed from Grab Frame per glossary), **Enhance**, and **AI Clean Up** (renamed from bare Clean Up to distinguish from Audio's Cleanup section). The three "magic" glyphs (`wand.and.rays`, `sparkles`, sparkle-in-box) no longer rely on iconography alone.
  - **Expand Preview** and **Full Screen Preview** remain icon-only view controls (O-9) with clearly distinct glyphs and visible pressed/active fill when active:
    - Expand Preview shows an unmistakable pressed/active state while the inspector is hidden; tooltip reads `"Expand Preview — Hides the inspector."` (O-10, O-18).
    - Full Screen Preview tooltip reads `"Full Screen Preview — Fills the screen with the picture. Esc returns."` (O-18).
  - Sweep every tooltip in the transport row to O-18 style (Title Case control name + what it changes + scope/reversibility), including:
    - `"Save Frame — Save or copy this frame as an image at full resolution."`
    - `"AI Clean Up — Remove or replace objects with generative AI. Opens in AI with the selected media."`
  - Remove the flipping **Profile Grid** / **Compare** icon button from the transport row; move it into the Multi paging cluster as a labelled segmented control **`Side by Side | Profile Grid`** (`UX-032`), freeing the word **Compare** exclusively for before/after (`UX-029`).
- **Code anchors:** `../Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControls` line 144, `Clean Up` line 170, `Expand Preview` line 236), `../Sources/LuttyApp/EnhanceControl.swift` (`EnhanceControl` line 10, `wand.and.rays` line 34), `../Sources/LuttyApp/WorkflowActions.swift` (`VideoFrameActions` line 191), `../Sources/LuttyApp/PreviewFullscreen.swift` (`PreviewFullscreenButton` line 4).
- **CLI, Automation and undo:** Display labels and tooltips only. Existing `ui action` names, accessibility identifiers and `view layout` Multi-mode fields remain unchanged.
- **Acceptance checks:**
  - Moments, Save Frame, Enhance and AI Clean Up render icon + text label at standard widths; no control outside the UX-012 allowlist is icon-only.
  - Expand Preview visually indicates pressed/active state while the inspector is hidden.
  - No control in the transport or Multi paging cluster uses the word "Compare" for Profile Grid.
  - Every transport control passes the O-18 tooltip check.

---

### UX-027 — One precise scrubber; Preview Speed named apart from Shot Speed

- **Sources:** `C-preview-03`, `D-timeline-12` (part: clocks and timecode) · Evidence: `shots/00-launch.png`, `ax/00-launch.txt`, `ax/complex-video-timeline-zoomed.txt`.
- **Extends:** [Plan 62](62-visual-nle-timeline-UI-NEXT.md) (ruler, scrubbing, snapping); [Plan 42](42-speed-changes-NEXT.md) (speed changes); [Plan 56](56-one-preview-area-and-custom-layout.md) (transport row).
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **One playhead story:** When timeline lanes are visible, the timeline ruler and video lane are the precise, snapping scrubber. Demote the transport `TimelineControl` to a thin **progress bar with coarse click-to-seek** by removing its prominent circular thumb styling, so the two stacked bars no longer compete. When timeline lanes are hidden, promote the transport bar back to the full interactive scrubber (thumb restored).
  - **One clock, one format:** Show time in one format on the transport (`"0:04.5 / 0:10.0"`) and remove the duplicate corner clock (`WorkspaceTrayRulerReadout`) on the timeline. Clicking the timecode returns the playhead to `0:00.0` (replacing the removed Reset Playhead icon, with tooltip `"Click to return to start (Home)."` and preserving `Reset Playhead` as an accessibility custom action on the scrubber). When edited and source durations differ, format the total as `"0:10.0 edited"` with `"0:08.0 source"` on hover.
  - **Preview Speed vs Shot Speed:** Rename `"Playback speed"` to **Preview Speed** in its tooltip, accessibility label, Settings row, palette and History (glossary).
    - Tooltip (O-18): `"Preview Speed — How fast the preview plays. Never exported; Shot Speed on the timeline changes the video."`
    - While hovering or dragging across the dotted speed stops (`0.1×, 0.33×, 1×, 1.5×, 2×, 3×`), show the rate under the pointer.
    - At full width, label the readout **`"1× preview"`** (or `"2× preview"` etc.). Clicking the `"1× preview"` readout resets speed to `1×` (replacing the standalone Reset Speed icon; slider right-click reset also stays).
  - Coordinate with [62](62-visual-nle-timeline-UI-NEXT.md) (`UX-090`) for the timeline's own zoom readout (`Fit` / `180%`) and with `UX-032` for Multi's progress-only cell bars.
- **Code anchors:** `../Sources/LuttyApp/TransportView.swift` (`TransportView` line 6, `TimelineControl` line 88, `SpeedMenu` line 140, `SpeedControl` line 169), `../Sources/LuttyApp/WorkspaceTray.swift` (`WorkspaceTrayRulerReadout` line 525), `../Sources/LuttyCore/Shortcuts.swift` (display titles for speed actions).
- **CLI, Automation and undo:** `scrub(to:)` semantics are unchanged; keep existing `ui action` names as aliases. Preview Speed stays view state outside undo history and Automation. Exported Shot Speed ([42](42-speed-changes-NEXT.md) / [62](62-visual-nle-timeline-UI-NEXT.md)) is untouched.
- **Acceptance checks:**
  - With timeline lanes visible, only one clock renders (`0:04.5 / 0:10.0`), and the transport bar renders as a clean progress fill without a competing scrubber thumb; hiding lanes restores full scrubber styling.
  - On a clip with a freeze or cut changing length, the clock reads `"… / 0:10.0 edited"` and reveals `"0:08.0 source"` on hover.
  - Clicking timecode seeks to start; clicking `"1× preview"` (or any speed readout) resets Preview Speed to `1×`; VoiceOver exposes `Reset Playhead` on the scrubber.
  - Hovering/dragging the Preview Speed track displays the stop rate under the pointer, and no UI string calls it "Playback speed".

---

### UX-028 — Enhance front door: explain before the first run, consistent names, an after-run summary

- **Sources:** `C-preview-04`, `I-batch-export-08` (part b), `G-audio-text-02` (part: Enhance note); `plan97-§4` · Evidence: `shots/tray-enhance-popover.png`, `ax/tray-enhance-popover.txt`, `ax/video-batch--expanded-p1.txt`.
- **Extends:** [Plan 90](90-one-press-enhance-LATER.md) §Enhance control, §Chips, §Settings › Editing › Enhance; [Plan 55](55-selection-batch-and-workflows.md) §Apply commits; cross-plan hand-offs to [73](73-audio-and-text-UI-NEXT.md) (`UX-071`) and [74](74-export-and-batch-UI-NEXT.md) (`UX-103`).
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)); UXP-6 Status contract ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - **First-press opens popover (O-5):** Keep one-press `E` and direct click for regulars. On the *first* Enhance press for each media kind (`photo`, `video`), open `EnhancePopover` instead of committing immediately; any prior Enhance history for that kind counts as already seen. Inside the popover, clicking **Enhance** runs the steps and marks that media kind as seen; all subsequent presses run directly.
  - **Outcome lines from the real step plan:** Lead `EnhancePopover` with plain-English outcome lines generated from the same step plan as `edit enhance --dry-run`:
    - `"Colour — Auto Adjust sets exposure and white balance"` (or Normalise Source + Auto Adjust per configured step)
    - `"Loudness — normalise to Social −14 LUFS (follows the export preset)"`
    - `"Level & Frame — off: straightens and crops. Turn on in Settings ›"`
  - **One unified step vocabulary (O-6, O-12):** Use **Colour**, **Level & Frame**, and **Loudness** everywhere — `EnhancePopover`, result chips, `Settings › Editing › Enhance`, History entries, and Batch (`BatchPanel`). Retire `"Color"`, `"Audio"` (as the Enhance step name) and `"Source Auto"` from Enhance copy.
  - **After-run summary (OA-2):** When Enhance finishes, post a last-action confirmation to the preview tray's middle last-command read-out (UXP-6): `"Enhanced: Colour applied · Loudness +8.0 dB — hold Compare to see the original, ⌘Z undoes all"`. Pulse the **Compare** control (`UX-029`) once (static under Reduce Motion).
  - **Hit target:** Widen the Enhance split-button chevron hit area from `14 × 28 pt` to **`30 × 28 pt`**.
  - **Batch & Audio mirrors:**
    - In `Batch › Apply › Enhance` (coordinate with [74](74-export-and-batch-UI-NEXT.md) `UX-103`), populate its explanation with the live plan: `"Will run: Colour · Loudness. Level & Frame is off. Change in Settings ›"`.
    - In `Audio › Loudness` (coordinate with [73](73-audio-and-text-UI-NEXT.md) `UX-071`), show `"Turned on by Enhance"` when Enhance enabled normalise, using the same Loudness wording.
- **Code anchors:** `../Sources/LuttyCore/Enhance.swift` (`EnhanceStep` line 4, `EnhancePlan.knownOutcome` / dry-run plan), `../Sources/LuttyApp/EnhanceControl.swift` (`EnhanceControl` line 10, `EnhancePopover` line 94, `EnhanceSettings` line 184), `../Sources/LuttyApp/EnhancePresentation.swift` (`EnhancePresentation` line 9), `../Sources/LuttyApp/WorkspaceEnhance.swift` (`EnhanceStep.barTitle` line 12, `EnhancePreferences` line 63, `enhanceCurrent()` line 274), `../Sources/LuttyApp/BatchPanel.swift`, `../Sources/LuttyApp/AudioPanel.swift`.
- **CLI, Automation and undo:** Enhance stays one atomic undo transaction (Plan 90), recorded by Automation, with `edit enhance` unchanged. Opening the popover on first press is view state (not undoable, not recorded). The per-kind `seen` flag (`editing.enhance.seenStill` / `editing.enhance.seenVideo` or equivalent preference) lives outside edit history and resets with Settings reset (not Reset UI). Outcome lines must share a single core helper with `edit enhance --dry-run` so app and CLI never disagree.
- **Acceptance checks:**
  - On a fresh preference state with no prior Enhance history, pressing Enhance on a video opens the popover showing outcome lines for Colour, Loudness and Level & Frame; clicking Enhance inside it runs the steps; pressing Enhance a second time on any video runs immediately.
  - On a fresh photo, first press opens the photo popover once, independent of video.
  - Popover, chips, Settings › Editing › Enhance, Batch › Apply › Enhance and History all use **Colour**, **Level & Frame** and **Loudness** (en-GB).
  - Chevron hit area measures ≥ 30 pt wide; post-run confirmation appears in the preview tray read-out and Compare pulses once.

---

### UX-029 — A visible hold-to-Compare control

- **Sources:** `C-preview-05` · Evidence: no Compare control in any `tour-0.10.0/ax/*.txt`; shortcut-only at `WorkspaceShortcuts.swift:349-350`.
- **Extends:** [Plan 60](60-scopes-LATER.md) §Controls (viewer pill adopts O-17 transport placement); [Plan 90](90-one-press-enhance-LATER.md) (walkthrough compare step); [Plan 14](14-retouch-brushes-NEXT.md) (retouch hold-to-compare); [Plan 97](97-ui-polish-pass-LATER.md) §7 Viewer.
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-4 Mode bar passive variant ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)).
- **Severity:** critical · **Effort:** M.
- **Experience change:**
  - Add a press-and-hold **Compare** control (icon + short label `"Compare"`) at the leading end of the transport's **Preview** group (O-17).
  - Tooltip (O-18): `"Compare — Hold to see the original. Hold ⇧ to see it before styles only. Shortcut: hold \`."`
  - Works identically by mouse press-and-hold, trackpad press-and-hold, and keyboard hold (`` ` `` / `` ⇧` ``). Holding `⇧` while pressing Compare shows Before Styles.
  - **Accessibility:** For VoiceOver and keyboard-focus activation (`Space` / `Return` on the button), the accessibility action latches Compare on until pressed again (and announces `"Showing original"` / `"Showing edited"`).
  - **Passive stage label (UXP-4):** While Compare is active, the shared mode-bar slot top-centre displays a passive pill reading **`"Original"`** (or **`"Before Styles"`** when `⇧` is held).
  - **Teaching pulse:** When Enhance, Auto Adjust or a Style change alters the current file, pulse the Compare control once (existing accent highlight; no motion under `accessibilityDisplayShouldReduceMotion`).
  - **Multi & crop interactions:**
    - In Multi preview, Compare applies to the **current cell only**.
    - While a crop draft is open (`cropEditing == true`), Compare is disabled with the reason `"Finish the crop first — Apply or Esc"` (UXP-9).
  - Neither Compare's original frame nor its `"Original"` / `"Before Styles"` stage label ever renders into Save Frame or export.
- **Code anchors:** `../Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControls` line 144), `../Sources/LuttyApp/Workspace.swift` (`compareMode`), `../Sources/LuttyApp/WorkspaceShortcuts.swift` (compare hold handlers lines 349–350, 483), `../Sources/LuttyApp/Viewer.swift` (render key / compare state), `../Sources/LuttyApp/WorkspaceStage.swift` (passive stage pill slot from [65](65-ux-foundations-UI-NEXT.md) `UX-005`).
- **CLI, Automation and undo:** Pure view state — never undoable, never recorded by Automation. Optionally report `compareMode` in `lutty-cli view layout`. Must add a headless export-exclusion test confirming `export frame` and full export render the edited frame even when `compareMode` is active.
- **Acceptance checks:**
  - Mouse press-and-hold on Compare displays the original picture and the top-centre `"Original"` pill; releasing returns immediately to the edited frame.
  - `⇧` + Compare displays Before Styles and the `"Before Styles"` pill.
  - Keyboard/VoiceOver click latches and unlatches Compare cleanly.
  - Entering crop draft disables Compare with `"Finish the crop first — Apply or Esc"`.
  - Save Frame and Export while Compare is active output the edited pixels with no pill.

---

### UX-030 — Consistent, visible canvas gestures

- **Sources:** `C-preview-10` (plus hidden vertical-scroll-to-speed gesture verified in code) · Evidence: `Viewer.swift:128-142,260-299`, `Workspace.swift:323-326`, `README.md:72,80`.
- **Extends:** [Plan 56](56-one-preview-area-and-custom-layout.md) §The preview; [Plan 60](60-scopes-LATER.md) (hover-probe rules); [Plan 97](97-ui-polish-pass-LATER.md) §7 Viewer; coordinates with [Plan 69](69-picture-tab-UI-NEXT.md) (`UX-060`).
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)); UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)).
- **Severity:** major · **Effort:** M.
- **Experience change:**
  - **Uniform canvas click precedence:** Apply one rule on every tab: `active canvas mode (crop / brush / retouch / pick focus) > text layer hit > playback`.
    - Where the pointer is otherwise idle (Media, Styles outside brush mode, Audio, Text away from a text layer, Export, Batch, Picture at rest), a single click on the canvas toggles video playback **immediately**, with zero `doubleClickInterval` delay.
    - Show a brief centred play/pause glyph (< 1 s; static fade under Reduce Motion) to confirm the toggle at the point of action.
  - **Retire canvas double-click → Full Screen:** Removing the Media-only double-click → Full Screen gesture eliminates the ~0.5 s click-to-play lag. Full Screen remains available via its Preview-group button, View menu and shortcut. Text double-click-to-edit continues to win when hitting a text layer.
  - **Retire plain vertical scroll → Preview Speed:** Plain vertical scroll over video no longer silently changes Preview Speed (trackpads trigger it by accident). Preview Speed lives on the transport control and `[` / `]`. `⌘`-scroll and trackpad pinch continue to zoom the viewer (and drag/scroll pans when zoomed).
  - **Zoom readout in the Preview group (O-17):** Whenever viewer zoom is not Fit, show a compact zoom readout in the transport's **Preview** group (replacing `C-10`'s bottom-leading canvas pill and pairing with [69](69-picture-tab-UI-NEXT.md) `UX-060`'s full zoom control). It reads e.g. `"240% of fit"` or `"100% (actual pixels)"`, opens **Zoom to Fit (`1`)** and **Actual Size (`2`)**, and double-clicking it resets to Fit. Readout wording and basis follow `UX-060` (never bare `"100%"` for Fit).
  - Document every canvas gesture once in Help's preview reference ([98](98-help-and-tutorials-pass-UI-NEXT.md) `UX-127`).
- **Code anchors:** `../Sources/LuttyApp/Viewer.swift` (`mouseUp` click-to-play delay lines 128–142, pinch zoom lines 260–264, plain scroll-to-speed lines 270–299), `../Sources/LuttyApp/Workspace.swift` (`doubleClickPreview()` lines 323–326), `../Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControls` Preview group), `../Sources/LuttyApp/WorkspaceShortcuts.swift` (`fit()`, `zoomToActual()`).
- **CLI, Automation and undo:** View state only (zoom, playback, preview speed); not undoable and not recorded. Optionally report `zoom` and `zoomBasis` in `lutty-cli view layout`. Update `README.md:80` to drop the retired vertical-scroll speed sentence.
- **Acceptance checks:**
  - Single-clicking empty canvas on Media, Styles (non-brush), Picture (at rest), Audio, Text (off any text layer), Export and Batch toggles video playback immediately with a transient centre glyph.
  - Single-clicking or double-clicking a text layer selects/edits the text without toggling playback; clicking while brush/retouch/crop is active runs that tool only.
  - Plain vertical trackpad scroll over video never alters Preview Speed.
  - Zooming in displays the zoom readout in the transport's Preview group; double-clicking it returns to Fit.

---

### UX-031 — Preview identity: what am I looking at?

- **Sources:** `C-preview-11`, `A-shell-13` (part: Export stage label) · Evidence: `LayoutPreferences.swift:87-90`, `TransportView.swift:23`, `shots/complex-photo-styles-brush-style-layer.png`, `shots/video-export.png`.
- **Extends:** [Plan 56](56-one-preview-area-and-custom-layout.md) §Overlays in the preview (Info overlay stays hidden by default); [Plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md); [Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (`UX-132`); [Plan 97](97-ui-polish-pass-LATER.md) §5.
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-4 Mode bar passive variant ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)); UXP-6 Status contract ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)).
- **Severity:** major · **Effort:** S.
- **Experience change:**
  - **Always-on identity in the info area (OA-2):** Per the owner adaptation, always-on file identity (`"Lavender-Rec709.mp4 · Rec.709 ●"`) lives in the info area's slot 1 ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-132`), not on the canvas. `PreviewInfoOverlay` remains hidden by default (`hidden: true`, preserving Plan 56).
  - **Full Screen transient identity:** Because Full Screen Preview hides the info area and selector, show a transient `"filename · style"` overlay pill for ~2 s on each file switch in Full Screen (and on entering Full Screen alongside `"Full Screen Preview — Esc to return"`).
  - **Still row leading identity:** For photos, use the empty leading space of `PreviewControlsRow` to always show `"filename · 4032 × 3024 · Teal & Amber"` in secondary text (middle-truncating the filename as width narrows) rather than leaving ~1000 px empty.
  - **Passive stage label (UXP-4):** Whenever the stage shows anything other than plain Single preview of the edited file, show a passive label (no buttons) in the shared mode-bar slot top-centre:
    - Export preview: `"Export preview · Feed 4:5 · 1080 × 1350 · padded"` (derived from `exportPreviewPlan`, so the Export letterbox no longer looks like a rendering glitch).
    - Compare held: `"Original"` or `"Before Styles"` (`UX-029`).
    - Multi preview: `"Multi · 3 files"` (`UX-032`).
    - Unify frame view: `"Frame preview"` (coordinate with [68](68-unify-tab-UI-NEXT.md) `UX-043`).
    - Picture's active crop bar is owned by [69](69-picture-tab-UI-NEXT.md) (`UX-059`).
  - **Hover outlines on Text:** On the Text tab, draw a faint bounding outline on hover over unselected text layers so users can see they are clickable/draggable objects (no outline on non-Text tabs).
  - Stale mode hints (such as the lingering Retouch instruction across Text/Export) are cleared on tab change by `UX-006` ([65](65-ux-foundations-UI-NEXT.md)).
  - None of these overlays or outlines ever renders into Save Frame or export.
- **Code anchors:** `../Sources/LuttyCore/LayoutPreferences.swift` (`PreviewInfoOverlay` default lines 87–90), `../Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControlsRow` line 254, `PreviewInfoOverlay` line 336), `../Sources/LuttyApp/TransportView.swift` (collapsed-selector filename line 23), `../Sources/LuttyApp/WorkspaceStage.swift` (stage label slot), `../Sources/LuttyApp/Viewer.swift` (Text hover outline).
- **CLI, Automation and undo:** Pure view chrome; preference defaults unchanged; never recorded and never exported. Export-exclusion tests cover all passive stage labels and hover outlines.
- **Acceptance checks:**
  - Viewing a photo shows `"filename · W × H · Style"` in the still row's leading space; switching files updates it live.
  - In Full Screen Preview, stepping to the next file shows `"filename · style"` for ~2 s and fades cleanly.
  - Switching to Export with a 9:16 crop under Feed 4:5 shows `"Export preview · Feed 4:5 · 1080 × 1350 · padded"` top-centre; Save Frame and Export contain no label.
  - Hovering an unselected text layer on the Text tab shows a faint outline; hovering on Styles or Export does not.

---

### UX-032 — Multi preview: entry, fitted cells, per-file edits

- **Sources:** `C-preview-08`, `L-complex-state-11`; `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`, `plan86-preview-controls-row` · Evidence: `shots/tray-three-selected.png`, `shots/tray-multi-preview.png`, `shots/complex-multi-preview.png`, `crops/complex-multi-preview--tray.png`, `ax/tray-multi-preview.txt`.
- **Extends:** [Plan 56](56-one-preview-area-and-custom-layout.md) §The preview: Single and Multi; [Plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md) (Profile Grid).
- **Pattern:** UXP-5 Scope and target grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)); UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)).
- **Severity:** major · **Effort:** L.
- **Experience change:**
  - **Discoverable entry & honest fallback:**
    - When 2 or more files become selected while in Single preview, show a dismissible one-line offer in the transport note slot (and info area scope slot): **`"3 selected — View Together (Multi)"`**, wired to `setPreviewArrangement(.multi)` (shows once per selection change).
    - When Multi is chosen but cannot take effect on video (for example < 2 files selected, or current file unselected), display the same plain-text explanation in the transport note slot that stills already receive — never only a dimmed icon tooltip.
  - **Aspect-fitted cells & per-file edit captions:**
    - Top-align cells on a shared grid whose row/column layout matches the dominant aspect of the page (so landscape clips stack 2-high rather than sitting as narrow strips under 70% black).
    - Use the Profile Grid ratios as the default cell fit for mixed-aspect selections, centring each picture in its frame.
    - Attach a **caption bar directly under each image** (not pinned to the top of an empty column) carrying the filename and its UXP-3 Edits string from [65](65-ux-foundations-UI-NEXT.md) (`UX-004`), for example `"Sony… · Crop 1:1 · Watermark · Pick"` or `"Pacific… · EQ"`.
  - **Clear current-file mapping:**
    - The current file's cell caption reads **`"Current — the timeline and inspector edit this file"`** (abbreviated cleanly at narrow widths), and the tray header/note carries the same current-file caption while in Multi.
    - Transport timecode tooltip in Multi reads `"Times are for <current file>; Play plays the page."`
  - **Cleaner cell driving:**
    - Clicking a cell image *or* its caption makes that file current, with a visible hover outline signalling clickability.
    - Make per-cell progress bars (`MultiPreviewScrubBar`) **progress-only** (no competing per-cell drag scrub against the shared transport).
    - Enlarge each cell's solo speaker button (`MultiPreviewAudioBand`) from `11 × 11 pt` to the standard **`30 × 28 pt`** target and display `"Solo"` text beside the icon while soloed (Option-click to mix stays documented in its O-18 tooltip).
  - **Multi style & paging controls:**
    - Move Profile Grid out of the transport row into `MultiPreviewPaging` as a labelled segmented switch **`Side by Side | Profile Grid`**, visible only in Multi.
    - Expose page size (`2`, `4`, `6`, `9` per page) directly in the paging control's menu in addition to `Settings › Interface › Layout`.
  - Active canvas modes (crop draft, brush painting, retouch, text editing) continue to force Single preview, with the mode bar announcing it (`UXP-4`).
- **Code anchors:** `../Sources/LuttyApp/MultiPreview.swift` (`MultiPreview` line 13, `MultiPreviewCellView` line 97, `MultiPreviewAudioBand` line 199, `MultiPreviewScrubBar` line 228), `../Sources/LuttyApp/MultiPreviewPlayback.swift`, `../Sources/LuttyApp/PreviewOverlays.swift` (`PreviewControls` lines 187–195, `PreviewControlsRow` lines 262–268, `MultiPreviewPaging` line 286), `../Sources/LuttyCore/MultiPreviewLayout.swift` (or layout math in `PreviewLayout.swift`).
- **CLI, Automation and undo:** View state only; not undoable and not recorded. Keep CLI `view layout` fields (`previewArrangement`, `multiColumns`, per-page count, Profile Grid style) accurate, and preserve Plan 56's bounded-decoder/page-cap performance guards and export-pause rules.
- **Acceptance checks:**
  - Selecting 3 files in Single offers `"3 selected — View Together (Multi)"`; clicking switches to Multi; dismissing hides it for that selection.
  - Clicking Multi on video with 1 file selected shows the inline text reason, matching stills.
  - Two or four 16:9 clips in Multi stack cleanly with no vast black columns; each cell shows its filename and UXP-3 Edits string directly beneath the image.
  - Clicking a cell or caption switches the current file; speaker solo hit target is ≥ `30 × 28 pt` and labels `"Solo"` when active.
  - `Side by Side | Profile Grid` and per-page selector (`2/4/6/9`) appear inside the Multi paging cluster only while Multi is active.

---

### UX-033 — Moments and Save Frame menus speak plainly

- **Sources:** `C-preview-12`; `plan86-reel-cover-selection` · Evidence: `menus/tray-menus--moments.txt`, `menus/tray-three-selected--moments.txt`, `menus/tray-menus--grab-frame.txt`.
- **Extends:** [Plan 54](54-moments-NEXT.md) §Controls; [Plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md); [Plan 97](97-ui-polish-pass-LATER.md) §4; coordinates with [Plan 62](62-visual-nle-timeline-UI-NEXT.md) (`UX-088` removes the duplicate Reel Cover item from the timeline `⋯` menu).
- **Pattern:** UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)); UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)).
- **Severity:** minor · **Effort:** S.
- **Experience change:**
  - **Moments menu** (ordered by consequence, with shortcuts per UXP-10 and inline reasons per UXP-9):
    1. `Find Moments` (`⇧M`) — scoped with a live count per UXP-5 when multiple videos are selected (`"Find Moments in 3 Selected Videos"`).
    2. `Add Moment at Playhead` (`M`).
    3. *Divider*
    4. `Play Moments Only` — when disabled, reads **`"Play Moments Only (no moments yet)"`**.
    5. *Divider* (separating viewing from destructive editing)
    6. `Keep Only Moments` — destructive, alone in its group with `Clear Suggested Moments` (glossary, was `Clear Suggestions`). When disabled: **`"Keep Only Moments (no moments yet)"`**, **`"Clear Suggested Moments (no suggestions)"`**. Tooltip on `Keep Only Moments`: `"Removes everything outside the moments. ⌘Z restores it."`
  - **Moments parent button tooltip (O-18):** `"Moments — Find the lively parts of this clip. Press M during playback, or Find Moments to analyse sound and motion."`
  - **Save Frame menu** (renamed from Grab Frame, glossary):
    1. `Save Frame…` (with effective shortcut)
    2. `Copy Frame` (with effective shortcut)
    3. *Divider*
    4. `Set as Reel Cover` (keeps **Reel Cover** per O-7) — tooltip: `"Use this frame as the reel cover, the opening still, when this clip is in a Unify reel."`
  - Show effective user-remapped shortcuts in trailing columns per `UX-011` ([65](65-ux-foundations-UI-NEXT.md)).
- **Code anchors:** `../Sources/LuttyApp/WorkflowActions.swift` (`VideoFrameActions` line 191), `../Sources/LuttyApp/WorkspaceMoments.swift` (or moments action enablement predicate).
- **CLI, Automation and undo:** Menu text, grouping and tooltips only. Automation must never record disabled or explanatory no-op clicks. Scoped Find Moments routes through the existing `media moments` path; Keep Only Moments and Clear Suggested Moments keep their existing single-step undo and CLI paths.
- **Acceptance checks:**
  - Moments menu separates `Play Moments Only` from `Keep Only Moments` with a divider and names `(no moments yet)` / `(no suggestions)` when disabled.
  - With 3 videos selected, the first item reads `"Find Moments in 3 Selected Videos"`.
  - Save Frame menu displays `Save Frame…`, `Copy Frame`, divider, `Set as Reel Cover` with shortcuts and the Reel Cover tooltip.

---

### UX-252 — Show Viewer On… a second display

- **Sources:** `plan94-the-viewer-on-a-second-screen` · Evidence: `Sources/LuttyApp/Record/OutputWindow.swift` exists for Stream; no `Show Viewer On` exists yet.
- **Extends:** [Plan 94](94-macos-platform-apis-NEXT.md) §The viewer on a second screen (Stage 8); [Plan 83](83-stream-NEXT.md) (`StreamOutputWindowController`).
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)); UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)); UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)).
- **Severity:** minor · **Effort:** M.
- **Experience change:**
  - Build a second-screen viewer on top of Stream's existing borderless full-display output window (`StreamOutputWindowController` / `presentFullDisplay`).
  - **Entry points:**
    - Menu bar: **`View › Show Viewer On ›`** listing every connected secondary display by its macOS localised name (including an AirPlay TV when presented as a display), with a `✓` checkmark on the active display (UXP-10) and **`Main Window Only`** to stop.
    - Command Palette (`⌘K`) entries for each display and `Main Window Only`.
    - An item inside the transport's **Preview** (view-only) group menu (O-17).
  - **Disabled reason (UXP-9):** When only one display is connected, **Show Viewer On** stays visible and disabled with the reason `"Connect a display or AirPlay to a TV first"`.
  - **Presentation:** The chosen external display shows the graded picture full-screen at **Zoom to Fit**, with zero chrome. The main window retains every control and keeps its own viewer live.
  - **Overlay & parity rules:** Compare and Multi follow the main viewer's state; **safe-zone guides, crop handles, retouch/brush overlays and mode bars stay on the main screen only**, so the external TV/monitor always shows clean deliverable output.
  - **Status & unplug handling (OA-2):** While active, the info area's Identity slot appends **`"· Viewer on <Display Name>"`** (e.g. `"· Viewer on LG TV"`). If the display disconnects or sleeps, close the output window cleanly, return to `Main Window Only`, and show a transient confirmation (`"External display disconnected — showing viewer in main window"`).
- **Code anchors:** `../Sources/LuttyApp/Record/OutputWindow.swift` (`StreamOutputWindowController.presentFullDisplay` line 111 — extract or share a generic `DisplayOutputWindowController`), `../Sources/LuttyApp/LuttyApp.swift` (`View` menu), `../Sources/LuttyApp/PreviewOverlays.swift` (Preview group menu), `../Sources/LuttyApp/Viewer.swift` (secondary mirror view / Metal/CI frame feed), `../Sources/LuttyCLI/WorkspaceOperation+View.swift` (optional `ui action viewer-display` + `view layout` field).
- **CLI, Automation and undo:** View/navigation state only — not undoable, not recorded by Automation. Optional `ui action viewer-display --value <name|off>` and `viewerDisplay` field in `view layout` for headless testing.
- **Acceptance checks:**
  - With one display connected, `View › Show Viewer On` is disabled with `"Connect a display or AirPlay to a TV first"`.
  - With a second display (or virtual/AirPlay display), selecting it opens a borderless full-screen graded view at Zoom to Fit while the main window stays live, and the info area reads `"· Viewer on <Name>"`.
  - Turning on Safe-Zone Guides or entering Edit Crop draws overlays on the main window only, never on the second display.
  - Choosing `Main Window Only` or disconnecting the display restores single-window viewing cleanly without dangling windows.

## Stages and dependencies

**Dependencies:**
- **[Plan 65](65-ux-foundations-UI-NEXT.md)** stages 1 (glossary & tooltips), 4 (mode bar & passive stage label), 5 (scope & disabled-reason predicates) and 7 (menu, icon & gesture contracts).
- **[Plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)** for the split preview tray last-command read-out (`UX-028`) and info area Identity slot (`UX-031`, `UX-252`).
- Coordinate with **[Plan 69](69-picture-tab-UI-NEXT.md)** (`UX-060`) on the Preview-group zoom readout/control, **[Plan 62](62-visual-nle-timeline-UI-NEXT.md)** (`UX-088`, `UX-090`) on removing the duplicate corner clock and timeline Reel Cover item, **[Plan 73](73-audio-and-text-UI-NEXT.md)** (`UX-071`) and **[Plan 74](74-export-and-batch-UI-NEXT.md)** (`UX-103`) on Enhance copy, and **[Plan 98](98-help-and-tutorials-pass-UI-NEXT.md)** on tutorial anchor updates.

Order slices quick wins first, then core preview work, then Multi and second-display:

| Stage | Items | Scope | Owned files (primary) | Dependencies |
|---|---|---|---|---|
| **Stage 1 · Quick wins: labels, menus, identity** | `UX-026`, `UX-031`, `UX-033` | Label Moments / Save Frame / Enhance / AI Clean Up; pressed Expand state; O-18 transport tooltips; still-row leading identity; passive stage labels; Text hover outlines; Moments & Save Frame menus | `PreviewOverlays.swift`, `WorkflowActions.swift`, `PreviewFullscreen.swift`, `WorkspaceStage.swift`, `Viewer.swift` | 65 stages 1, 4, 7; 58 (slot 1) |
| **Stage 2 · Transport grouping, scrubber & Compare** | `UX-025`, `UX-027`, `UX-029`, `UX-030` | Consequence grouping & 820 pt `ViewThatFits` fold; remove standalone reset icons; progress-only transport bar when lanes shown; single clock; Preview Speed naming & hover rates; hold-to-Compare control + `"Original"` pill; uniform immediate click-to-play; retire hidden scroll-speed & double-click Full Screen; Preview-group zoom readout | `WorkspaceTray.swift`, `TransportView.swift`, `PreviewOverlays.swift`, `Viewer.swift`, `Workspace.swift`, `WorkspaceShortcuts.swift` | Stage 1; 65 stages 4, 7; coordinate `UX-060` in 69 and `UX-090` in 62 |
| **Stage 3 · Enhance front door** | `UX-028` | First-press-opens-popover per media kind (O-5); dry-run outcome lines; unified Colour / Level & Frame / Loudness names; 30 pt chevron; post-run last-command summary + Compare pulse; Batch & Audio wording mirrors | `Enhance.swift`, `EnhanceControl.swift`, `EnhancePresentation.swift`, `WorkspaceEnhance.swift`, `BatchPanel.swift`, `AudioPanel.swift` | Stage 2 (`UX-029` pulse); 58 (last-command read-out) |
| **Stage 4 · Multi preview overhaul** | `UX-032` | Multi entry offer & video fallback text; aspect-fitted top-aligned cells; per-file UXP-3 caption bars; current-file banner; progress-only cell bars; 30×28 Solo button; `Side by Side \| Profile Grid` + per-page menu in paging cluster | `MultiPreview.swift`, `MultiPreviewPlayback.swift`, `PreviewOverlays.swift`, `PreviewLayout.swift` | Stage 1; 65 stage 3 (`UX-004` summaries) |
| **Stage 5 · Second-screen viewer** | `UX-252` | Extract shared display output window; `View › Show Viewer On ›`, palette & Preview menu; Zoom-to-Fit clean feed without main-window overlays; info-area display status & unplug recovery | `OutputWindow.swift`, `LuttyApp.swift`, `PreviewOverlays.swift`, `Viewer.swift`, `WorkspaceOperation+View.swift` | Stage 2; 58 (slot 1) |

## Invariants

- **Look and feel unchanged:** Keep the existing 34 pt row height, dark inspector-and-rail palette (Near Black and Graphite), existing divider and overlay-pill styling, and typography tokens (`UX-205` in [65](65-ux-foundations-UI-NEXT.md)).
- **Preview = export pixels:** Every preview arrangement, zoom level, Preview Speed, and second-screen view renders through the same Core Image / AVFoundation graph as export.
- **No chrome in output:** Mode bars, passive stage labels (`"Original"`, `"Before Styles"`, `"Export preview · …"`, `"Multi · N files"`), Compare's original frame, transient play/pause glyphs, Text hover outlines, and external-display chrome never render into Save Frame or export.
- **View state stays out of edit history:** Preview Speed, Compare, zoom, Multi layout, Show Viewer On, and Enhance's first-press `seen` flag never enter undo history or Automation workflows.

## Verification

### Headless tests

- **Transport & mode lock:** Unit test verifying `PreviewControls` group (c) enablement predicate disables Enhance, Moments, Save Frame and AI Clean Up with the active mode's reason whenever brush, retouch, crop or text-edit mode is active, and enables them at rest.
- **Enhance front door (`EnhanceFrontDoorTests`):** Verify first-press-opens-popover per media kind (still vs video), prior Enhance history bypassing first-press, dry-run outcome string parity between `EnhancePlan` and `lutty-cli edit enhance --dry-run`, and en-GB step names (`Colour`, `Level & Frame`, `Loudness`).
- **Export-exclusion parity:** Render a graded clip and still via `export frame` and full export while Compare (`compareMode = .input` and `.beforeStyles`), passive stage labels, and Text hover state are active; assert bit-identical pixels to clean export.
- **Canvas gesture precedence:** Unit/controller tests for click routing (`active mode > text layer > playback`), confirming immediate playback toggle with zero delay on idle tabs, text hit/double-click winning on Text, and plain vertical scroll leaving `previewSpeed` untouched.
- **Menus & Multi layout:** Unit tests for Moments disabled-reason labels, scoped `Find Moments in N Selected Videos`, Save Frame menu structure, and Multi cell layout math (landscape 2-up stacking, Profile Grid mixed-aspect default, `view layout` JSON truth).
- **CLI parity:** Run `Scripts/test.sh fast` and `Scripts/test_cli.py` scenarios covering `edit enhance --dry-run`, `media moments`, `export frame`, and `view layout` (including `previewArrangement`, `multiColumns`, and optional `viewerDisplay`).

### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)

Capture before-and-after pairs and inspect both full shots and `--tray.png` crops (adding open captures from TRIAGE §8.3):

- **Existing states to re-capture and compare:** `00-launch`, `tray-menus`, `tray-enhance-popover`, `tray-expand-preview`, `tray-full-screen-preview`, `tray-three-selected`, `tray-multi-preview`, `complex-multi-preview`, `complex-video-expanded-preview`, `complex-photo-styles-brush-style-layer`, `complex-video-export`, `complex-photo-export`.
- **New states to add to `lutty_ui.py`:**
  - Narrow window at `820 × 570` and `960 pt` wide (verifying `ViewThatFits` compact tiers: duration drop, `Actions ▾` fold, Enhance keeping its label, scrubber ≥ `comfortableWidth`).
  - Enhance after a run (chips in Applied / OK / Off / Edited / Kept states, post-run confirmation in the preview tray, and running `"Enhancing…"` state on a long clip).
  - Compare held (`` ` `` and `` ⇧` ``) on a graded clip and on a RAW still, showing the `"Original"` / `"Before Styles"` passive pill.
  - Zoomed and panned viewer (~300% off-centre on video and still) showing the Preview-group zoom readout.
  - Multi with mixed aspects (vertical, landscape, still), Multi with > 4 files (paging + `Side by Side | Profile Grid` + per-page menu), Multi with 0 and 1 selected on video (inline reason), and Multi on the Batch tab.
  - Playing state (Pause glyph, moving playhead, meters) and Full Screen after file switch (transient identity pill) and after pointer idle.
  - Rendered menu images (after fixing `LuttyUICapture.m` menu update + modifier flags) for Moments (empty vs populated, 1 vs 3 selected) and Save Frame.

### Live GUI checklist

Hands-on checks assigned to Plan 66 from TRIAGE Appendix 8.4 plus new items from this plan (must be verified interactively by a person):

- [ ] **Transport row widths & still row:** Check the grouped transport row at `820 pt`, `1120 pt` and wider, including with Multi paging (`Actions ▾` fold, Enhance label preserved, scrubber comfortable). Check the still row on Media (above style carousel), Batch, Settings, with no media, and in Full Screen, confirming `"filename · W × H · Style"` renders cleanly. Check Expand Preview pressed state and recovery. *(OI#inspector-preview-controls-and-hideshow-pass-2026-12-04)*
- [ ] **Picture placement & Retina alignment:** Letterboxed clips and stills sit on the transport/controls row when Timeline or Media is visible and centre when both are hidden or in Full Screen. Move the window between 2× Retina and 1× displays: no 2× pan jump, crisp 2 pt Export outline, aligned 12 pt checkerboard, no 1 px seams at any pan edge, and no drift of crop, brush, retouch or text overlays. *(P2 ui-foundation; OI#sections-reset-ui-and-help; OI#ui-foundation-review)*
- [ ] **Overlays:** Info overlay right-click Move To, Hide, Reset Position after resize, and accessibility Hide; clicks beside overlays still reach the canvas. *(OI#one-preview-area-and-a-custom-layout-plan-56; OI#ui-foundation-review)*
- [ ] **Enhance end to end:** First press per media kind opens the popover with outcome lines; subsequent presses run immediately. Verify borderless look, spinner after ~500 ms, 30 pt chevron hit area, popover stays closed if selection changes mid-run, chips, owner arrows, `Enhance Settings…`, `Enhance Again`, live `"Runs on…"`, post-run preview-tray summary, Compare pulse (static under Reduce Motion), single Undo, compact width, VoiceOver on both targets, and Level & Frame migration. *(P2 ui-foundation; OI#one-press-enhance)*
- [ ] **Compare & Reference Compare (`⌥V`):** Press-and-hold Compare with mouse, trackpad, `` ` `` and `` ⇧` ``; VoiceOver latch; `"Original"` / `"Before Styles"` pill; disabled with reason during crop draft; Save Frame while held saves edited pixels. Also verify Shot Match reference compare (`⌥V`): SDR and HDR on EDR, narrow stage (< 560 pt), wipe handle hover/keyboard, badges near 0/100%, Graded ↔ Source atomicity, and suppression in Compare modes and on Export, Text, Multi, Crop, Retouch and Brush. *(P1 plan 31; OI#workstream-b-shot-matching-plan-31)*
- [ ] **Canvas gestures & scrubber:** Single-click empty canvas toggles playback immediately on every non-modal tab with transient play/pause glyph; text double-click still edits text; plain vertical scroll never changes Preview Speed; clicking timecode seeks to start; clicking `"1× preview"` resets speed; hovering speed track shows stop rates; timeline corner clock is gone.
- [ ] **Multi preview & Profile Grid:** Test 4 and 9 4K clips (frame rate, drift), joining during playback, reverse and 3×, 30×28 Solo and `⌥`-click mix, audio edits heard, live edits in the current cell, Page Up/Down, per-page menu (`2/4/6/9`), entry offer banner, inline fallback text on video, caption edit summaries, returning to Single, and `ui screenshot` with Multi on. In **Profile Grid** (via `Side by Side | Profile Grid` in the paging cluster): drag to reorder, `3:4` / `4:5` / `1:1` switching, accent selection border, scrolling with > 18 items, and switching cleanly between Side by Side and Profile Grid. *(P2 plan 86; OI#one-preview-area-and-a-custom-layout-plan-56; OI#workstream-g-local-first-instagram-workflow-plans-8488)*
- [ ] **Moments & Save Frame menus:** Moments menu ordering, disabled reasons, Return keeping suggestions without hijacking Media open or Crop commit, and Play Moments Only gap-skipping on retimed clips. Save Frame menu opening, disabled dimming, shortcuts, and Play/Pause tutorial target alignment. *(P1 plan 54; OI#workstream-c-batch-culling-clip-organisation-moments-and-speed; OI#ui-foundation-review)*
- [ ] **Show Viewer On… (second display):** Connect an external display or AirPlay TV; verify `View › Show Viewer On ›` checkmark, clean Zoom-to-Fit output with no safe-zone/crop/mode chrome, Compare and Multi mirroring, info-area `"· Viewer on …"`, unplug recovery, and single-display disabled reason.
