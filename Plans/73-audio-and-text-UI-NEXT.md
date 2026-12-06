# Audio and Text: Task-First Controls

**Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026. Takes the UI slices of Plan 22 (Match Audio, shipped) and Plan 84 (Safe-Zone Guides — Text placement).

---

## Why

Audio and Text are the two tabs a non-specialist opens with one plain goal — "make this louder and less hissy" or "put a title on it" — yet both currently answer that goal with an engineer's inventory rather than a task flow (see `Plans/ux-review-2026-12-06/G-audio-text.md` and `L-complex-state.md`):

- **Collapsed Audio shows six bare nouns with no state.** Opening Audio presents `Stereo Track`, `Equalizer`, `Level`, `Cleanup`, `Match` and `Waveform` collapsed with zero summaries and only `"Expands this section."` tooltips (`tour-0.10.0/crops/video-audio--inspector.png`, `tour-0.10.0/ax/video-audio.txt`, `tour-0.10.0/ax/complex-audio.txt`). Answering "is this clip muted, normalised or denoised?" requires opening sections one by one.
- **Loudness — the most common fix — is buried, gated and spoken in delivery jargon.** `Level` sits third, puts `Gain` ahead of `Normalize Loudness`, hides the `Target` picker, note and LUFS reading until after you tick the box, and shows raw dBTP rules (`−1 dBTP` / `−2 dBTP for AAC at 48 kbps…`) in the primary surface (`tour-0.10.0/crops/video-audio--expanded-p1--inspector.png`, `Sources/LuttyApp/AudioPanel.swift:172-211`).
- **Equaliser leads with 12 music-genre presets, channel tabs and five Hz sliders.** Every preset shares the identical tooltip `"Apply this curve to both channels together."`, `Voice` collides with Cleanup's `Voice` control, there is no bass-cut preset for boomy rooms, and nudging a band erases which preset you started from (`tour-0.10.0/ax/complex-audio--expanded-p1.txt:81-90`).
- **Cleanup uses wordless icons and hides its wind/rumble fix.** `Voice` is three icon-only segments with empty tooltips; `Denoise` is an unanchored `0–100%` slider; and `highPassHz` (wind/handling rumble) only exists as an unlabelled side-effect of Match Audio (`AudioPanel.swift:250-304`).
- **Two mute/remove vocabularies and two unlabelled waveforms.** The tray says `Mute Audio` and puts a second trash can (`Remove Audio Track`) right beside `Delete Shot`, while the panel says `Mute Track` and ignores per-channel mute on the tray icon; `Open Audio` jumps to the still-collapsed tab; and the timeline's source waveform flat-lines on quiet surf audio while the post-edit output meters sit collapsed at the bottom of the inspector (`tour-0.10.0/crops/video-audio--tray.png`, `video-audio--expanded-p2--inspector.png`).
- **Text leads with a disabled Font row, unpreviewed tiles and hidden words.** Opening Text puts a silently disabled `Font` grid above 16 look-alike tiles whose subtitles describe position instead of purpose (`tour-0.10.0/crops/video-text--expanded-p1--inspector.png`, `photo-text--expanded-p1--inspector.png`). Clicking adds a layer at once with no hover preview — and once added, there is no text field in the inspector (`tour-0.10.0/ax/complex-video-text-layers--expanded-p1.txt`), forcing users to discover double-click or `⋯ › Adjust Text…`. Meanwhile, the global `Safe-Zone Guide` sits at the top of `Text Layers`, token capabilities are never signposted, and the two `↺` header icons have wildly different blast radii (`Restore style` vs `Remove all layers`).

Nothing here needs new DSP or a new visual theme. The work is task order, plain wording, one level of progressive disclosure inside each section, live state on collapsed headers and tray icons, hover preview on text presets, and an inline text editor once a layer exists.

---

## Patterns applied

This plan implements the shared patterns defined in [65-ux-foundations-UI-NEXT.md](65-ux-foundations-UI-NEXT.md) without redefining them:

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — starting sections (`Loudness` on Audio, `Add Text` on Text); Level 0 task presets and toggles first; Level 1 inline controls on activation (`Cutoff`, inline text editor); Level 2 bands, `More Curves`, per-channel EQ and `Adjust Text…` one deliberate step away (`UX-071`, `UX-072`, `UX-074`, `UX-077`, `UX-078`).
- **UXP-3 What's applied** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — collapsed section `detail:` summaries (blank at default), Audio rail dot / Edits line feed, three-state tray Audio icon, and `Placeholder` row tag (`UX-070`, `UX-075`, `UX-078`).
- **UXP-7 Reset and undo grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — scope-and-Undo reset tooltips across Audio and Text; `Remove All Text Layers` without confirmation dialog or ellipsis (`UX-079`).
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — plain task names (`Loudness`, `Add Text`, `Speech Boost`, `More Curves`, `Mute Audio`, `Silent`), reserving `"Preset"` for output presets, British spelling (`Normalise`, `Centre`), and O-18 tooltips (`UX-071`, `UX-072`, `UX-073`, `UX-075`, `UX-077`).
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — disabled `Target` picker with reason line when Normalise is off; single `No audio track` line in tray; dimmed `"Font — add or select text first"` line when no text layer is selected (`UX-071`, `UX-075`, `UX-077`).
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — `Remove Audio Track` moved out of the prime tray bar into the tray audio context menu (`UX-075`).
- **UXP-11 Labels over glyphs** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — visible text on file-acting Cleanup `Voice` segments (`UX-073`).
- **UXP-13 Preview truth** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — `Source` vs `Output` waveform/meter captions, compact output meter inside `Loudness`, log-scaled timeline waveform floor, and non-destructive hover preview on text tiles through the export overlay renderer (`UX-076`, `UX-077`).
- **UXP-14 Learn in place** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — Denoise reference anchors (`Gentle · Balanced · Strong`) + hint, token signposting on `Date` and empty `Text Layers`, and a one-line preview-drag hint (`UX-073`, `UX-078`, `UX-079`).

---

## Decisions applied

Settled owner decisions from `TRIAGE.md` §7 that govern this plan:

- **O-1 (Starting sections):** Opening Audio expands **Loudness** (collapsed sections carry UXP-3 summaries); opening Text expands **Add Text** (and **Text Layers** reveals the inline editor once a layer exists).
- **O-11 (Safe-Zone Guide):** Stays one global view-only setting, default `Off`. The picker leaves the top of `Text Layers` (`UX-078`; its single inspector home and binding live in [69-picture-tab-UI-NEXT.md](69-picture-tab-UI-NEXT.md) `UX-117`), while `Text Layers` keeps its per-layer safe-zone overlap warning when a guide is active.
- **O-12 (British English):** UI strings use British spelling (`Normalise`, `Normalised`, `Normalising`, `Centre`, `Colour`).
- **O-18 (Tooltip style sheet):** Plain-language "what it does and why" tooltips; `…` only when an action opens a sheet or popover; no `…` and no confirmation dialog on `Remove All Text Layers` because `⌘Z` restores it.
- **O-21 (Reset affordance):** Per-section `↺` buttons stay always shown and dimmed at default (per [65](65-ux-foundations-UI-NEXT.md) `UX-008`), with scope-and-Undo tooltips on Audio's four edit sections and Text's two sections; `Match to Another Clip` and `Waveform` keep no `↺`.

---

## Items

### Audio

#### UX-070 — Audio headers show state
- **Sources:** `G-audio-text-01`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity & Effort:** Major · S
- **Experience change:**
  - Keep the Audio disclosure rows and populate each edit section's existing secondary `detail:` slot with a concise state summary, with no label prefix, derived from the same `AudioEdits` model that drives reset enablement.
  - Because Audio sections are edit sections, every header summary is **blank at default** — a non-blank header always means "changed here" (no neutral `"Off"` or `"Flat"` glosses).
  - Exact summary formats:
    1. **Loudness** (renamed from `Level` in `UX-071`): `Normalised · Social −14 LUFS · Trim +2.0 dB` (omitting `Trim` when `0.0 dB`), or `Gain −3.0 dB` when Normalise is off and Gain is non-zero.
    2. **Equaliser:** the active preset name (e.g. `Speech Clearer`), `Speech Clearer · Modified` once a band moves away from its applied preset (`UX-072`), or `Custom` when bands are edited with no origin preset.
    3. **Cleanup:** active members joined with `·`, e.g. `Denoise 50% · Isolate Voice · Rumble 80 Hz`.
    4. **Track header** (`Stereo Track`, `Mono Track`, `Audio Removed`): keeps its title and adds `Muted` or `Left muted` / `Right muted` only when non-neutral.
    5. **Match to Another Clip** (renamed from `Match`): header summary always stays blank because its results live in Loudness, Equaliser and Cleanup. The button inside stays `Match to…` because it opens a sheet (O-18).
    6. **Waveform:** view section; never gets a summary.
    7. **Text Layers** (in Text tab): shows `2 layers` (`1 layer`) when non-empty, blank when empty.
  - Replace generic `"Expands this section."` header tooltips with concise descriptions of what each section does (per [65](65-ux-foundations-UI-NEXT.md) `UX-003`).
  - Feed the same summary generator into the Audio rail edited dot and the status Edits summary ([65](65-ux-foundations-UI-NEXT.md) `UX-004`).
- **Code anchors:**
  - `Sources/LuttyApp/AudioPanel.swift:17-37` (section disclosure headers; currently pass no `detail:`)
  - `Sources/LuttyApp/AudioPanel.swift:308,328` (`Match` section and `Match to…` button)
  - `Sources/LuttyApp/TextPanel.swift:71` (`Text Layers` section header)
  - `Sources/LuttyApp/LuttySectionRegistry.swift` (section titles and stable IDs — keep `audio.match`)
- **CLI, Automation and undo implications:** None stored (derived read-out only). Summaries must update immediately on Undo, Redo, Reset, Match Audio and file switch, reading the exact committed state that `lutty-cli inspect` reports. Renaming `Match` keeps section ID `audio.match`.
- **Acceptance checks:**
  - Opening Audio on an unedited video clip shows blank `detail:` on every header.
  - Applying Normalise, EQ, Cleanup, channel mute or Text layers populates each corresponding collapsed header immediately and matches the Audio rail dot.
  - `Match to Another Clip` and `Waveform` never show `detail:` text; no Audio or Text header tooltip reads `"Expands this section."`.
  - Undo/Redo and switching between clips update all header summaries on the next frame without stale text.

---

#### UX-071 — Loudness first, in plain words
- **Sources:** `G-audio-text-02`; `OPEN_ISSUES#3-deferred-follow-on-work-from-the-review`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) / UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity & Effort:** Critical · M
- **Experience change:**
  - No audio processing changes.
  - Rename `Level` to **Loudness** (keeping section ID `audio.level` and adding `Level` as a Command Palette synonym) and make it Audio's **starting section** (O-1).
  - Reorder Audio sections to task frequency: **Loudness**, **Cleanup**, **Equaliser**, **Stereo/Mono Track**, **Match to Another Clip**, **Waveform**.
  - Inside **Loudness**:
    1. **Normalise Loudness** toggle comes first (O-12 spelling).
    2. **Target** picker is always visible directly below it — never hidden behind the checkbox. When Normalise is off, it is disabled with the inline reason `"Turn on Normalise to choose a target"` (UXP-9) and displays the resolved automatic target (`Automatic · Social · −14 LUFS`). Keep `Automatic` as the default and keep the preset-following note (`"Automatic follows your export preset: Instagram Reel uses Social."`).
    3. **Measured reading** displays whenever loudness analysis is available, even with Normalise off: `"Source −22.0 LUFS · would normalise +8.0 dB"`, switching to `"Source −22.0 LUFS · normalising +8.0 dB"` when Normalise is on. Run measurement cancellably in the background (gated on section expansion or clip load cache, never blocking tab open) and cache per file; show `"Measuring…"` while pending.
    4. **Gain** moves below Normalise and Target. Label it **`Trim after normalising`** when Normalise is on and **`Gain`** when Normalise is off.
    5. Replace the visible dBTP sentence (`AudioPanel.swift:202-211`) with `"Lutty checks the exported file so it doesn't distort."`; move the exact dBTP ceiling figures (`−1 dBTP`, `−2 dBTP for AAC at 48 kbps…`) into the help tooltip for engineers.
    6. Add O-18 tooltips:
       - Normalise Loudness: `"Makes this clip as loud as the target platform expects. Turn off to return to the source level."`
       - Gain / Trim after normalising: `"Makes the whole clip louder or quieter. With Normalise on, this nudges the normalised result."`
  - Align One-Press Enhance's loudness outcome chip copy ([66-transport-and-preview-UI-NEXT.md](66-transport-and-preview-UI-NEXT.md) `UX-028`) to the same wording (`Normalised` / `Loudness`).
- **Code anchors:**
  - `Sources/LuttyApp/AudioPanel.swift:17-37` (section order)
  - `Sources/LuttyApp/AudioPanel.swift:172-211` (`Level` section body, `Target` picker, `loudnessDetail`, dBTP copy)
  - `Sources/LuttyApp/LuttySectionRegistry.swift:133-138` (`audio.level` registration & default expansion)
  - `Sources/LuttyApp/CommandPalette.swift` / palette index (`.audioGain`, `.normalizeLoudness` targets and `Level` synonym)
- **CLI, Automation and undo implications:** `AudioEdits` storage (`normalizeLoudness`, `loudnessTarget`, `gainDB`) is unchanged; recipes, Automation recordings and CLI loudness fields remain untouched. Each toggle, target pick or slider drag stays one undoable edit. Background loudness measurement is read-only analysis, outside edit history and Automation. Palette targets `.audioGain` and `.normalizeLoudness` keep working (expanding `audio.level`).
- **Acceptance checks:**
  - Opening Audio on a clip lands with **Loudness** expanded at the top and `Normalise Loudness` first.
  - With Normalise off, `Target` is visible, disabled with `"Turn on Normalise to choose a target"`, and the measured source reading appears (`Measuring…` → `Source … LUFS · would normalise … dB`) without stalling UI interaction.
  - Turning Normalise on enables `Target`, changes `would normalise` to `normalising`, and relabels `Gain` to `Trim after normalising`.
  - No dBTP jargon appears in the visible panel text; both dBTP details and plain-language control explanations are present in AX help/tooltips.
  - Palette search for `"Level"`, `"Gain"` and `"Normalise"` all jump into `Loudness` and highlight the control even when collapsed.

---

#### UX-072 — Equaliser: task presets first, bands one step away
- **Sources:** `G-audio-text-03`; `L-complex-state-13` (part: EQ preset provenance)
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) / UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style))
- **Severity & Effort:** Major · M
- **Experience change:**
  - Two disclosure levels inside the existing Equaliser section (visual style unchanged):
    - **Level 1 (front row):** Four task presets only, each with an O-18 tooltip describing the problem it fixes (replacing the identical `"Apply this curve to both channels together."` tooltip):
      1. **Flat** — `"Resets all frequency bands to 0 dB."`
      2. **Speech Clearer** (today's `Podcast` curve) — `"Lifts voices out of a muddy or boomy recording."`
      3. **Less Boomy** (new bass-cut curve) — `"Cuts the low rumble and boom that makes rooms and cars sound muddy."`
      4. **Brighter** (today's `Treble` curve) — `"Adds crispness to dull or muffled recordings."`
    - **Level 2 (`Show Bands…` disclosure):** Reveals the five Hz band sliders (`Bass 180 Hz` … `Treble 4.5 kHz`), a **More Curves** menu (avoiding `"Preset"`, which is output-only in the UX-001 glossary), and an **Edit Channels Separately** toggle.
      - **More Curves** holds **Speech Boost** (renamed from `Voice` / `Voice Boost` to end the collision with Cleanup `Voice`), `Bass Boost`, the genre curves (`Jazz`, `Rock`, `Classical`, `Pop`, `Acoustic`), `W` and `V`.
      - **Edit Channels Separately** defaults off (`Both`); mono clips continue to hide it (`AudioPanel.swift:83`). The `Mixed` readout when Left and Right differ stays inside the disclosure.
  - **Provenance:** Moving a band away from an applied preset keeps the origin tile outlined (not solid-selected) with a quiet readout `Custom (from Speech Clearer)` and updates the section header to `Speech Clearer · Modified` (`UX-070`). Store an optional `eqPresetID` on `AudioEdits` that preset application sets, band edits preserve, and `Flat` or `Reset Equalizer` clears (fallback if omitted in older recipes: nearest matching curve or `Custom`).
  - Command Palette and tutorial jumps targeting any band slider or channel selector auto-expand `Show Bands…` before scrolling and highlighting.
- **Code anchors:**
  - `Sources/LuttyApp/AudioPanel.swift:83,117-169` (channel selector, EQ preset tiles, AX labels/tooltips, `Mixed` readout, band sliders)
  - `Sources/LuttyCore/AudioEQPreset.swift` (preset definitions, `matches`, new `lessBoomy` curve)
  - `Sources/LuttyCore/EditRecipe.swift` / `AudioEdits` (optional `eqPresetID` provenance field and recipe codec)
- **CLI, Automation and undo implications:** Applying a preset uses the same `AudioEQPreset.apply` edit and keeps all existing preset IDs intact for backward compatibility (`podcast`, `treble`, `voice`, etc.). **New CLI / recipe additions:** add `lessBoomy` to the CLI EQ preset list and recipe schema; if `eqPresetID` is persisted, round-trip it through edit recipes, `lutty-cli inspect` output and Automation records. `Show Bands…` open/closed state is a UI preference outside edit history.
- **Acceptance checks:**
  - Opening Equaliser shows only the four task tiles (`Flat`, `Speech Clearer`, `Less Boomy`, `Brighter`) and the `Show Bands…` disclosure; each tile has a distinct problem-fixing tooltip.
  - Expanding `Show Bands…` reveals all five sliders, `More Curves` (containing `Speech Boost` and all legacy curves, without the word `"Preset"`), and `Edit Channels Separately` (hidden on mono clips).
  - Picking `Speech Clearer` and nudging one band keeps `Speech Clearer` outlined, displays `Custom (from Speech Clearer)`, sets the header summary to `Speech Clearer · Modified`, and survives save/reopen and `lutty-cli inspect`.
  - Applying `Less Boomy` works identically from the GUI and `lutty-cli`, and produces the same audible/exported EQ curve.
  - Jumping to a band slider via `⌘K` auto-expands both `Equalizer` and `Show Bands…`.

---

#### UX-073 — Cleanup in words, with reference points
- **Sources:** `G-audio-text-04`
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) / UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) / UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity & Effort:** Major · S
- **Experience change:**
  - Keep the section name **Cleanup** (distinct from generative **AI Clean Up** in the UX-001 glossary).
  - Order inside Cleanup: **Denoise**, **Voice**, **Reduce Rumble** (`UX-074`).
  - Switch the file-acting **Voice** `LuttySegments` control from icon-only to the existing icon+text variant (`EditorControls.swift:363-372`): **Off | Isolate Voice | Reduce Voice**.
  - Add O-18 tooltips to the Voice segments:
    - `Off`: `"Leaves speech and background untouched."`
    - `Isolate Voice`: `"Keeps speech and removes steady background noise. Try it for talking in a noisy room."`
    - `Reduce Voice`: `"Lowers speech and keeps the surroundings."`
  - Add three muted reference anchors beneath the **Denoise** slider track: **`Gentle · Balanced · Strong`** at roughly `25%`, `50%` and `75%`.
  - When `Denoise > 0`, show a one-line hint below the anchors: `"Start around 50%. Higher can make speech sound watery."`
  - Move the implementation caption (`Denoise: RNNoise · Voice: Apple Sound Isolation`) into the Cleanup header tooltip (or below the hint when expanded) while keeping the existing accessibility sentence intact. Keep the conditional playback-latency note in place.
- **Code anchors:**
  - `Sources/LuttyApp/AudioPanel.swift:250-273` (`Cleanup` section, `LuttySegments` call, engine caption, latency note)
  - `Sources/LuttyApp/EditorControls.swift:363-372` (titled icon+text `LuttySegments` variant)
- **CLI, Automation and undo implications:** None (`noiseReduction` and `voiceMode` values and undo steps are unchanged; presentation and labels only). Sets the visible-label precedent ahead of Plan 21 (Stems, LATER).
- **Acceptance checks:**
  - Cleanup displays `Off | Isolate Voice | Reduce Voice` with visible text at 340 pt and 378 pt inspector widths without truncation.
  - Every Voice segment exposes its non-empty O-18 help tooltip in AX.
  - Denoise shows `Gentle`, `Balanced`, `Strong` anchors and reveals the `"Start around 50%…"` hint once above `0%`.
  - The engine caption no longer competes above the hint, while VoiceOver still reads `"Denoise uses RNNoise. Voice uses Apple Sound Isolation."`

---

#### UX-074 — The rumble and wind fix on its own
- **Sources:** `G-audio-text-05`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity & Effort:** Major · S
- **Experience change:**
  - Add a permanent **Reduce Rumble** toggle inside **Cleanup**, directly below **Voice**, replacing the Match-only conditional row and its separate `×` Clear button (`AudioPanel.swift:260,283-304`).
  - Tooltip (O-18): `"Cuts wind, handling and traffic rumble below the cutoff. Turn off or ⌘Z to restore."`
  - Turning **Reduce Rumble** on writes a sensible default cutoff (`80 Hz` — verify final default by listening on both speech and music) into the existing `AudioEdits.highPassHz` field; turning it off sets `highPassHz = nil`.
  - When the toggle is on (Level 1), reveal a compact **Cutoff** slider or stepper (`20–200 Hz`) for fine-tuning.
  - When Match Audio sets `highPassHz`, the toggle displays as on with Match's chosen Hz value and a quiet caption `"Set by Match"`.
  - The Cleanup header summary appends `Rumble 80 Hz` (`UX-070`), and `Reset Cleanup` continues to clear `highPassHz`.
  - Keep `Rumble Filter` and `High-pass` as Command Palette synonyms alongside `Reduce Rumble`.
- **Code anchors:**
  - `Sources/LuttyApp/AudioPanel.swift:260,283-304` (conditional `rumbleFilter(highPassHz)` row and `workspace.edit` clear action)
  - `Sources/LuttyApp/AudioMatchToSheet.swift` (`Rumble Filter` Match row)
  - `Sources/LuttyCore/EditRecipe.swift:398-423` (existing `highPassHz` 20–200 Hz validation/codec)
- **CLI, Automation and undo implications:** `lutty-cli` and edit recipes already support `highPassHz` (`20–200 Hz`). Both the toggle and Cutoff slider commit through `workspace.edit`, so Automation records them and Undo produces one step for the toggle and one step per slider drag gesture. Match Audio continues to write the same field.
- **Acceptance checks:**
  - On a freshly opened clip with no Match applied, `Cleanup` shows `Reduce Rumble` off and no `Cutoff` slider.
  - Turning `Reduce Rumble` on sets `highPassHz` to the default (`80 Hz`), reveals the `20–200 Hz` Cutoff control, updates the Cleanup header to `Rumble 80 Hz`, and reverts cleanly with one `⌘Z`.
  - Running `Match to…` when Match chooses a high-pass cutoff flips `Reduce Rumble` on with Match's Hz value and displays `"Set by Match"`.
  - Palette searches for `"Reduce Rumble"`, `"Rumble Filter"` and `"High-pass"` all jump to the control.

---

#### UX-075 — One mute, one remove, and a useful tray Audio control
- **Sources:** `G-audio-text-06`; `D-timeline-11`
- **Pattern:** UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) / UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity & Effort:** Major · M
- **Experience change:**
  - **One vocabulary across tray and inspector:** Both surfaces use **Mute Audio**. Rename the Audio panel's `Mute Track` checkbox to **Mute Audio**, and group `Mute Left` / `Mute Right` underneath a quiet **Channels** sub-row so per-channel mute reads as refinement rather than a peer. Tooltip on both tray and panel: `"Silences this clip in preview and export. The source file keeps its audio."`
  - **De-duplicate the tray trash cans:** Remove the prime trash-can icon (`Remove Audio Track`) from the timeline tray bar beside `Delete Shot` so the tray no longer shows two different-scope trash buttons. Move **Remove Audio Track** into the tray audio lane's right-click context menu (UXP-10) with tooltip `"Exports without an audio track. ⌘Z restores it."` **Restore Audio Track** stays in the Audio inspector panel (and in the lane context menu when removed).
  - **Three tray mute icon states:**
    1. Plain speaker — neutral (unmuted, no audio edits).
    2. Speaker with the UXP-3 edited dot — any channel mute (`leftMuted` / `rightMuted`), Normalise, EQ or Cleanup edit is active.
    3. Slashed speaker — clip audio is fully muted or removed; the timeline waveform dims and reads `Muted` (or `Audio Removed`).
  - **Useful tray `Open Audio` control:** Clicking `Open Audio` switches to the Audio tab **and** expands and reveals **Loudness** (reusing the Command Palette reveal path), instead of landing on collapsed sections. If a compact tray Audio popover is introduced (coordinated with [62](62-visual-nle-timeline-UI-NEXT.md) and [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md)), restrict it strictly to **Mute Audio**, **Normalise Loudness + Target**, **Denoise**, and a **`More in Audio Tab…`** exit link — never a duplicate panel.
  - **No audio track (UXP-9):** When `audioChannelCount == 0`, replace the disabled tray audio button group with a single quiet line: `No audio track`.
  - **Decoding progress:** Replace static `"Reading audio…"` with live percentage progress (`"Reading audio 40%…"`).
  - **End-of-clip fade triangles:** Identify the unexplained triangles at the audio lane ends (`tour-0.10.0/crops/video-audio--tray.png`) — either label them clearly with a tooltip/AX description or wire them as draggable fade handles with tooltip `"Drag to fade out"` / `"Drag to fade in"`.
  - **Shot Speed pitch-mode label:** In Shot Speed ([62-visual-nle-timeline-UI-NEXT.md](62-visual-nle-timeline-UI-NEXT.md) `UX-085`), relabel the pitch-mode option `Mute` to **Silent** with tooltip `"Silences this shot's audio only."`, cleanly separating per-shot silence from clip-wide **Mute Audio**.
- **Code anchors:**
  - `Sources/LuttyApp/AudioTimeline.swift:104-147` (`AudioTimelineLeadingControls` shared by full and compact trays, mute/remove buttons, `audioChannelCount == 0` disabled path, reading state)
  - `Sources/LuttyApp/AudioPanel.swift:66-75` (`Mute Track` / `Mute Left` / `Mute Right`, `Restore Audio Track`)
  - `Sources/LuttyApp/WorkspacePlayback.swift:14-17` (`openAudioTools()`)
  - `Sources/LuttyApp/SegmentSpeedPopover.swift` (pitch-mode `Mute` → `Silent` label)
- **CLI, Automation and undo implications:** Storage fields (`muted`, `leftMuted`, `rightMuted`, `removed`, pitch-mode enum) are unchanged; the three-state tray icon is derived. Moving `Remove Audio Track` to the lane context menu keeps its undoable edit, Automation record and CLI field identical. Update `AudioTimelineLeadingControls` once and verify both full and compact trays (and Record/Review per [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md)). Per-shot mute/gain badges remain deferred to Plan 61.
- **Acceptance checks:**
  - The timeline tray shows no second trash icon beside `Delete Shot`; right-clicking the audio lane offers `Remove Audio Track` (or `Restore Audio Track` when removed) with single-step `⌘Z`.
  - Panel and tray both say `Mute Audio` with matching scope tooltips; muting only the Left channel adds the UXP-3 edited dot to the tray speaker icon.
  - Clicking `Open Audio` in the tray switches to Audio with `Loudness` expanded and visible.
  - A silent video (`audioChannelCount == 0`) displays one `No audio track` line instead of disabled buttons.
  - Shot Speed pitch mode reads `Silent` with its per-shot tooltip; Audio fade triangles have explicit tooltips/AX labels (and drag behaviour if wired).

---

#### UX-076 — Label the two waveforms
- **Sources:** `G-audio-text-07`
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth))
- **Severity & Effort:** Major · M
- **Experience change:**
  - Every audio level surface explicitly declares whether it shows the original recording or the post-edit output:
    1. **Timeline audio lane:** Add a small secondary `Source` tag, with tooltip and AX help `"Source waveform: the original recording, before Gain, Normalise and Cleanup."`
    2. **Inspector Waveform section:** Label the scrolling scope **Source Waveform** and the live peak meter column **Output**.
    3. **Compact output meter inside Loudness:** Extract and reuse the existing two-bar post-processing output meter (~13 pt wide, `AudioVisualizer.swift:188-197`) inside **Loudness** beside `Gain` / `Trim after normalising`. It animates live during playback and holds the last peak when paused so cause (`+10 dB` or Normalise) and effect share one screen. The full scope + overview + meter visualizer remains in `Waveform`.
    4. **Minimum visible amplitude on quiet clips:** Apply the log-style scaling with `−48 dB` floor already used by `AudioVisualizerCanvas.display` to the timeline waveform lane so quiet recordings (such as surf ambience in `Pacific-Arena-Cove-Stereo.mp4`) read as quiet rather than flat-lined "no signal". Do not build a processed timeline waveform — the `Source` caption keeps the lane truthful.
- **Code anchors:**
  - `Sources/LuttyApp/AudioVisualizer.swift:5-43,151,188-197` (scope vs post-processing meters, `AudioVisualizerCanvas.display`, two-bar meter drawing)
  - `Sources/LuttyApp/AudioTimeline.swift:48-59` (timeline waveform rendering and scrubbing)
  - `Sources/LuttyApp/AudioPanel.swift:172` (`Loudness` section layout hosting the compact output meter)
- **CLI, Automation and undo implications:** None (display only). Waveforms, meters and captions never render into Export or Save Frame, and preview-vs-export pixels and audio are untouched. Reuse the existing `Equatable` canvas and 4 Hz paused idle cadence so expanding `Loudness` while paused adds no extra polling cost.
- **Acceptance checks:**
  - Timeline audio lane displays the `Source` tag with its full help/AX sentence; inspector `Waveform` labels `Source Waveform` and `Output`.
  - Playing a clip with `Loudness` expanded animates the compact two-bar output meter beside `Gain`/`Trim`; adjusting Gain or toggling Normalise visibly changes the meter in place, and pausing holds the last peak.
  - On `Pacific-Arena-Cove-Stereo.mp4`, the timeline waveform renders readable low-level contours rather than a flat dotted line.
  - Exported frames and Save Frame outputs contain zero waveform/meter/caption artefacts.

---

### Text

#### UX-077 — Text starts with the job (Title, Caption, Watermark), previewed
- **Sources:** `G-audio-text-08`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) / UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity & Effort:** Critical · M
- **Experience change:**
  - Same tile visuals and look, reordered for task flow and given live preview:
    1. Rename `Text Presets` to **Add Text** (keeping section ID `text.presets`; `"Preset"` is reserved for output presets in UX-001) and make it Text's **starting section** (O-1).
    2. Group titles: **Titles**, **Captions & Labels** (renamed from `Text`), and **Watermarks**.
    3. **Move `Font` below the groups.** Enable it only when a text layer is selected; when no layer is selected, collapse it to one dimmed line: `"Font — add or select text first"` (UXP-9). Replace internal PostScript font tooltips (`AvenirNext-Medium`, `SnellRoundhand`) with readable family names (`Avenir Next`, `Snell Roundhand`).
    4. **Purpose-first tile subtitles** (purpose first, position second):
       - `Caption — one line, bottom centre`
       - `Subtitle — dialogue, bottom centre`
       - `Lower Third — name and role, bottom left`
       - `Date — capture date · {date}, top right` (combined with `UX-079`)
       - `Signature — your name, bottom right`
       - `Copyright — © line, bottom right`
       - `Proof — large translucent marker`
       - `Black Card — title on black`
       - `End Card — closing credit on black`
       - Give the remaining tiles (`Opening`, `Colour Card`, `Editorial`, `Chapter`, `Corner Note`, `Stamp`, `Studio`) matching purpose-first subtitles in British spelling (O-12).
    5. **Non-destructive hover and keyboard-focus preview:** Hovering a tile with the pointer or focusing it via keyboard previews that preset on the current preview frame with its real default words, rendered through the exact same text overlay renderer used for Export (UXP-13), using the shared Styles hover-preview scheduling (`StyleTile.swift:76-79`, [65](65-ux-foundations-UI-NEXT.md) `UX-016`). Leaving the tile or moving focus off dismisses the preview; clicking still adds the layer.
    6. Keep Photo and Video Text panels identical except for timing chrome (timed layer rows and timeline ranges live in [62-visual-nle-timeline-UI-NEXT.md](62-visual-nle-timeline-UI-NEXT.md) `UX-091`).
- **Code anchors:**
  - `Sources/LuttyApp/TextPanel.swift:13-28` (tile definitions and subtitles)
  - `Sources/LuttyApp/TextPanel.swift:45-47,289-319` (`Font` grid, `.disabled(overlay == nil)`, tile click handler)
  - `Sources/LuttyApp/WorkspaceEditing.swift:83-95` (`addTextOverlay`)
  - `Sources/LuttyApp/StyleTile.swift:76-79` (shared hover-preview debounce/dismiss scheduling)
  - `Sources/LuttyApp/LuttySectionRegistry.swift` (`text.presets` title, default expansion, palette/tutorial anchors)
- **CLI, Automation and undo implications:** Hover/focus preview is strictly transient: it creates no undo step, no Automation record, and never appears in Export or Save Frame. All preset IDs, edit recipes and CLI commands (`lutty-cli text presets`, `{"preset":"copyright"}`) remain unchanged. Re-point Command Palette and tutorial anchors (`Plan 98`) to the renamed `Add Text` section while keeping `Text Presets` as a palette synonym.
- **Acceptance checks:**
  - Opening Text on a clip or photo expands **Add Text** with `Titles`, `Captions & Labels`, and `Watermarks` first, and shows `"Font — add or select text first"` below when no layer exists.
  - Hovering or keyboard-focusing any tile renders its default words on the preview frame via the export overlay renderer with zero undo/history entries; leaving removes the transient preview cleanly.
  - Clicking a tile adds the layer, enables `Font` with readable family-name tooltips, and matches the hover preview pixel-for-pixel.
  - Subtitle copy distinguishes `Caption` vs `Subtitle` and `Black Card` vs `End Card` without trial-and-error.

---

#### UX-078 — The words come first once a text layer exists
- **Sources:** `G-audio-text-09`; `L-complex-state-13` (part: placeholder text)
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) / UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity & Effort:** Critical · M
- **Experience change:**
  - Keep the `Adjust Text…` popover and right-click menus for detailed adjustments, and fix the first ten seconds after adding a layer:
    1. **Inline editor at Level 1:** Whenever a text layer is selected, show an inline editor at the top of **Text Layers**, above the layer list, containing:
       - the **text content field** (sharing the exact resolved/raw token state machine from `TextOverlayMenu.swift:329-443`, never forked),
       - **Size** slider,
       - **Opacity** slider,
       - three **alignment** buttons (`Left`, `Centre`, `Right`),
       - **Insert Token** button (`UX-079`).
       - On video clips, pair with the compact timing line (`Shows 0:00–0:03 · at playhead` + `Show throughout`) specified in [62-visual-nle-timeline-UI-NEXT.md](62-visual-nle-timeline-UI-NEXT.md) `UX-091`.
    2. **Immediate focus on Add:** Right after clicking an `Add Text` tile (or Add Title/Text/Watermark shortcut), expand `Text Layers` if collapsed and focus the inline content field with the default words selected so typing immediately replaces them.
    3. **Remove duplicate placement controls:** Delete the duplicated `placementChoices` alignment/position icon row from `Add Text` (`TextPanel.swift:47,321-341`); alignment lives in the inline editor and right-click menus.
    4. **Adjust Text… popover & preview double-click:** Keep `Adjust Text…` for text colour, exact Horizontal/Vertical position, Canvas Scale, solid background, precise timing sliders and `Visible`. Double-clicking text in the preview focuses the inline content field when the inspector is visible, and opens the `Adjust Text…` popover when the inspector is hidden (e.g. Expand Preview).
    5. **Concise hint:** Replace the multi-sentence guidance paragraph (`TextPanel.swift:92`) with one line: `"Drag text in the preview to move it; drag a corner to resize. Right-click for more."`
    6. **Placeholder detection:** Any preset-created layer whose text content still equals its preset default displays a quiet **`Placeholder`** tag in its `Text Layers` row. Feed this derived check into Export preflight ([74-export-and-batch-UI-NEXT.md](74-export-and-batch-UI-NEXT.md) `UX-107`) so users are warned before exporting `"Your Title Here"`.
    7. **Remove Safe-Zone Guide picker from Text Layers:** Remove the `Safe-Zone Guide` picker from the top of `Text Layers` (O-11; its single inspector home and binding belong to [69-picture-tab-UI-NEXT.md](69-picture-tab-UI-NEXT.md) `UX-117`). Keep the per-layer safe-zone overlap callout when a guide is active (`TextPanel.swift:86-91`), naming the active guide (`"Guide: Instagram Reel — 1 layer may be covered"`).
- **Code anchors:**
  - `Sources/LuttyApp/TextPanel.swift:47,71-95,321-341` (`placementChoices`, `Safe-Zone Guide` picker, overlap callout, guidance paragraph, layer list)
  - `Sources/LuttyApp/TextOverlayMenu.swift:58-85,251-443` (context menu, `TextOverlayEditor` popover, shared resolved/raw token editor state machine)
  - `Sources/LuttyApp/WorkspaceEditing.swift:83-95` (`addTextOverlay` selection/focus handoff)
- **CLI, Automation and undo implications:** The inline content field and `TextOverlayEditor` popover share one token state machine (`TextOverlayMenu.swift:329-443`) and commit through the same overlay bindings. Adding a layer and typing replacement words stay separate undo and Automation steps, as today. The `Placeholder` tag is derived by comparing layer text against preset defaults — no recipe schema change. Optionally expose `"placeholder": true` in `lutty-cli inspect` / text JSON output (new derived output field) so scripts and agents can detect unedited titles before export.
- **Acceptance checks:**
  - Adding any text preset selects the layer, focuses the inline content field at the top of `Text Layers` with default text selected, and typing replaces the words on the preview frame immediately.
  - Token resolution, raw editing, `Return`/`Space`, `Esc` and focus loss behave identically in the inline field and the `Adjust Text…` popover.
  - `Add Text` no longer renders the duplicate `placementChoices` icon row; `Text Layers` no longer renders the `Safe-Zone Guide` picker at the top, while still warning when an active guide covers a layer.
  - Double-clicking preview text focuses the inline field with the inspector open, and opens `Adjust Text…` when the inspector is hidden.
  - An unedited preset layer displays the `Placeholder` tag; typing custom words clears the tag immediately; `⌘Z` back to default restores it.

---

#### UX-079 — Tokens discoverable; text resets explained
- **Sources:** `G-audio-text-12`
- **Pattern:** UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) / UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar))
- **Severity & Effort:** Minor · S
- **Experience change:**
  - **Signpost tokens where users encounter text:**
    - `Date` tile subtitle: `Date — capture date · {date}, top right` (shared with `UX-077`).
    - Empty `Text Layers` copy: `"Add a title, caption or watermark above. Text can fill in each file's date, place or name: use Insert Token while editing."`
    - Labelled **`Insert Token`** button directly inside the inline text editor (`UX-078`), not only as a curly-braces menu inside the popover.
  - **Explicit scope-and-Undo resets (UXP-7, O-18, O-21):**
    - `Text Layers` header `↺` → label **`Remove All Text Layers`**, tooltip `"Removes every text layer from this file. ⌘Z brings them back."` No confirmation dialog and no ellipsis (Undo exists).
    - `Add Text` header `↺` → label **`Reset Text Style`**, tooltip `"Resets the selected layer's font, alignment and position to its preset. ⌘Z restores them."`
    - Audio's four edit-section `↺` buttons list their exact members and end with the Undo clause, e.g.:
      - **Loudness:** `"Reset Loudness: Gain to 0 dB and Normalise off. ⌘Z restores it."`
      - **Cleanup:** `"Reset Cleanup: Denoise 0%, Voice off and Reduce Rumble off. ⌘Z restores it."`
      - **Equaliser:** `"Reset Equalizer: all bands to 0 dB (Flat). ⌘Z restores it."`
      - **Track:** `"Reset Track: unmutes audio and both channels. ⌘Z restores it."`
    - `Match to Another Clip` and `Waveform` keep no `↺` button (one is an action, the other a view).
  - Disabled `Font` row carries the one-line reason from `UX-077`.
- **Code anchors:**
  - `Sources/LuttyApp/TextPanel.swift:65-67,98-100` (Text section reset buttons and empty state)
  - `Sources/LuttyApp/TextOverlayMenu.swift:280-287` (`Insert Token` menu)
  - `Sources/LuttyApp/AudioPanel.swift` (Audio section reset tooltips)
  - `Sources/LuttyApp/WorkspaceSectionResets.swift:358-430` (Audio and Text reset actions and Undo labels)
- **CLI, Automation and undo implications:** Copy and Undo-label polish only. Undo menu titles follow [65](65-ux-foundations-UI-NEXT.md) `UX-009` (`"Undo Remove All Text Layers"`, `"Undo Reset Text Style"`, `"Undo Reset Loudness"`, etc.). Coordinate signposting strings with [98-help-and-tutorials-pass-UI-NEXT.md](98-help-and-tutorials-pass-UI-NEXT.md).
- **Acceptance checks:**
  - Empty `Text Layers` mentions tokens and `Insert Token`; the `Date` tile shows `{date}`; the inline editor displays a labelled `Insert Token` button.
  - Every `↺` header button in Audio and Text states its exact scope and ends with the `⌘Z` Undo clause; `Remove All Text Layers` has no ellipsis and executes in one undoable step without a confirmation sheet.
  - Edit menu Undo reads `"Undo Remove All Text Layers"` after clearing layers and `"Undo Reset Loudness"` after resetting Loudness.

---

## Stages and dependencies

### Dependencies

- **[65-ux-foundations-UI-NEXT.md](65-ux-foundations-UI-NEXT.md) (required first):**
  - Stage 1 (`UX-001` glossary, `UX-003` tooltip style, `UX-008`/`UX-009` reset & undo grammar) before Stage 1 below.
  - Stage 3 (`UX-004` section-header `detail:` summaries and rail dot) before `UX-070` and `UX-075`.
  - Stage 6 (`UX-014` starting sections / O-1) before `UX-071` and `UX-077`.
  - Stage 7 (`UX-016` shared hover-preview scheduling) before `UX-077` hover preview.
- **Coordinated peer plans:**
  - **[58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md):** Audio/Text edits feed the unified status tray Edits readout (`UX-070`).
  - **[62-visual-nle-timeline-UI-NEXT.md](62-visual-nle-timeline-UI-NEXT.md):** Tray audio lane integration, `Silent` pitch-mode label (`UX-075` ↔ `UX-085`), and video text layer timing rows / timeline ranges (`UX-078` ↔ `UX-091`).
  - **[66-transport-and-preview-UI-NEXT.md](66-transport-and-preview-UI-NEXT.md):** Align One-Press Enhance loudness outcome wording (`UX-071` ↔ `UX-028`).
  - **[69-picture-tab-UI-NEXT.md](69-picture-tab-UI-NEXT.md):** Owns the relocated Safe-Zone Guide inspector home (`UX-078` ↔ `UX-117`, O-11).
  - **[74-export-and-batch-UI-NEXT.md](74-export-and-batch-UI-NEXT.md):** Consumes the derived `Placeholder` text flag in Export preflight (`UX-078` ↔ `UX-107`).
  - **[98-help-and-tutorials-pass-UI-NEXT.md](98-help-and-tutorials-pass-UI-NEXT.md):** Updates tutorial targets for renamed `Loudness`, `Match to Another Clip` and `Add Text` sections, auto-expanded `Show Bands…`, and token signposting.

### Stage 1 — Quick wins: summaries, plain labels, rumble toggle and reset copy
*Items:* `UX-070`, `UX-073`, `UX-074`, `UX-079` (all S effort; zero schema risk).
1. Wire `detail:` summaries on Audio edit sections and `Text Layers` (`UX-070`), rename `Match` → `Match to Another Clip`, and replace `"Expands this section."` tooltips.
2. Switch Cleanup `Voice` segments to visible icon+text (`Off | Isolate Voice | Reduce Voice`), add Denoise `Gentle · Balanced · Strong` anchors + hint, and demote the engine caption (`UX-073`).
3. Add the permanent `Reduce Rumble` toggle + conditional `20–200 Hz` Cutoff slider writing existing `highPassHz` (`UX-074`).
4. Add token signposting (`Date` subtitle, empty `Text Layers` copy) and UXP-7 scope-and-Undo reset labels/tooltips across Audio and Text (`UX-079`).

### Stage 2 — Audio core: Loudness first, task EQ, unified tray & honest waveforms
*Items:* `UX-071`, `UX-072`, `UX-075`, `UX-076`.
1. Rename `Level` → `Loudness`, promote to Audio's starting section and top order, move `Normalise Loudness` + always-visible `Target` above `Gain`/`Trim after normalising`, surface cached background LUFS measurement while off, and simplify dBTP copy (`UX-071`).
2. Rebuild Equaliser into 4 task presets (`Flat`, `Speech Clearer`, new `Less Boomy` + CLI/recipe `lessBoomy`, `Brighter`) plus `Show Bands…` disclosure (`More Curves` with `Speech Boost`, 5 sliders, `Edit Channels Separately`), optional `eqPresetID` provenance and palette auto-expand (`UX-072`).
3. Unify `Mute Audio` across tray and panel, move `Remove Audio Track` into the tray audio context menu, implement the 3-state tray mute icon, make `Open Audio` reveal `Loudness`, collapse missing-audio controls to `No audio track`, add reading % progress, clarify fade triangles, and relabel Shot Speed pitch `Mute` → `Silent` (`UX-075`).
4. Add `Source` / `Source Waveform` / `Output` labels, extract and place the compact ~13 pt output meter inside `Loudness`, and apply the `−48 dB` log floor to the timeline waveform (`UX-076`).

### Stage 3 — Text core: task-first Add Text with hover preview & inline editor
*Items:* `UX-077`, `UX-078`.
1. Rename `Text Presets` → `Add Text` (starting section), reorder groups (`Titles`, `Captions & Labels`, `Watermarks`) above dimmed/conditional `Font` with family-name tooltips, update purpose-first subtitles, and wire non-destructive hover/keyboard-focus preview via the shared overlay renderer and Styles hover scheduler (`UX-077`).
2. Build the Level 1 inline editor at the top of `Text Layers` (shared token state machine, `Size`, `Opacity`, alignment, `Insert Token`), auto-focus with default words selected on Add, remove duplicate `placementChoices` from `Add Text`, remove `Safe-Zone Guide` picker from `Text Layers` (keeping overlap warnings), update double-click routing, add the derived `Placeholder` tag (and optional CLI `placeholder` field), and trim the preview-drag hint (`UX-078`).

---

## Invariants

- **Look and feel unchanged:** No new theme colours, fonts, spacing tokens or custom chrome. Every control uses existing `Lutty*` components (`LuttyDisclosure`, `LuttySegments`, `LuttyInlineSliderRow`, `StyleTile` hover pattern).
- **Preview matches export (pixels and audio):** Text hover previews use the exact same overlay renderer as Export; Audio DSP (`Gain`, `Normalize`, `EQ`, `Denoise`, `Voice`, `highPassHz`, `Mute`/`Remove`) is unchanged so preview and export audio stay bit-for-bit aligned with existing behaviour.
- **No chrome leaks into export:** Transient text hover previews, timeline/inspector waveforms, output meters, `Source`/`Output` tags, `Placeholder` badges and Safe-Zone Guides never render into exported video, exported stills or `Save Frame`.
- **Stable identifiers and parity:** Existing section IDs (`audio.level`, `audio.match`, `text.presets`, `text.layers`) and existing CLI/recipe preset IDs remain stable so saved recipes, Automation workflows, tutorials and `lutty-cli` invocations keep working. Every committed edit stays undoable, Automation-recorded and CLI-accessible.
- **No blocking on tab open:** Background loudness measurement (`UX-071`) is cancellable and cached per file; expanding `Loudness` while paused preserves the existing 4 Hz idle meter cadence (`UX-076`).

---

## Verification

### 1. Headless tests (`swift test`)
- **Summary formatter (`UX-070`):** Unit tests covering blank defaults on every Audio section and `Text Layers`, combined `Loudness` (`Normalised · Social −14 LUFS · Trim +2.0 dB` vs `Gain −3.0 dB`), `Equalizer` (`Speech Clearer`, `Speech Clearer · Modified`, `Custom`), `Cleanup` (`Denoise 50% · Isolate Voice · Rumble 80 Hz`), and `Track` (`Muted`, `Left muted`).
- **EQ presets & provenance (`UX-072`):** Verify `lessBoomy` curve values, CLI/recipe round-trip, `eqPresetID` persistence across band tweaks, clearing on `Flat` / `Reset Equalizer`, and `lutty-cli inspect` output.
- **Rumble toggle (`UX-074`):** Verify default `80 Hz` write, `20–200 Hz` clamp, clear on toggle off, single undo step, and Match Audio `"Set by Match"` state.
- **Text placeholder & token parity (`UX-078`):** Verify `Placeholder` detection across all 16 presets (true on default words, false once edited, true again on Undo), shared token state machine equivalence between inline editor and popover, and optional `placeholder: true` CLI JSON field.
- **Export cleanliness (`UX-076`, `UX-077`):** Verify neither active hover preview nor `Placeholder` / Safe-Zone states alter rendered export frames or `Save Frame`.

### 2. Visual & AX capture tour (`Scripts/ui-capture/lutty_ui.py`)
Run before and after captures and diff both screenshots and AX dumps (`h=` tooltips, labels, roles) for:
- **Existing tour states:** `video-audio`, `video-audio--expanded-p1`, `video-audio--expanded-p2`, `complex-audio`, `complex-audio--expanded-p1`, `video-text`, `video-text--expanded-p1`, `photo-text--expanded-p1`, `complex-video-text-layers--expanded-p1`, `tray-audio-popover` (if implemented).
- **New states to capture (closing `G-audio-text.md` §5 gaps):**
  - `photo-audio` (still selected on Audio tab: `"Select a video with audio."` empty state).
  - `video-audio-normalise-on` (Loudness expanded with Normalise on, Target enabled, `Trim after normalising`, compact output meter, measured reading).
  - `video-audio-eq-bands` (`Show Bands…` expanded, `Speech Clearer · Modified`, `More Curves` menu open, `Edit Channels Separately` with `Mixed` readout).
  - `video-audio-rumble-on` (Cleanup with `Reduce Rumble` on, Cutoff slider, and post-Match `"Set by Match"` variant).
  - `video-audio-no-track` (clip with `audioChannelCount == 0`: single `No audio track` tray line) and `video-audio-removed` (Audio Removed + `Restore Audio Track`).
  - `video-text-hover-preview` (pointer hovering a tile showing live preview on current frame without creating a layer).
  - `video-text-inline-editor` (layer selected: inline editor focused at top of `Text Layers`, `Placeholder` tag visible, `Insert Token` button, timing readout, safe-zone overlap warning).

### 3. Live GUI checklist (mandatory hands-on sign-off)
Includes all hands-on GUI checks assigned to `[73]` in `TRIAGE.md` Appendix 8.4:

- [ ] **Audio task flow (`UX-070`–`UX-076`):** Open Audio on a quiet clip (`Pacific-Arena-Cove-Stereo.mp4`); confirm **Loudness** is expanded first, `Target` is visible-but-disabled with reason, `Measuring…` resolves to `Source … LUFS · would normalise … dB` without hitching, and toggling Normalise switches to `Trim after normalising` and animates the compact output meter during playback.
- [ ] **Audio widths & palette jump (Appendix 8.4):** Test Audio inline EQ, Gain/Trim, Denoise (`Gentle · Balanced · Strong`) and icon+text Voice segments at **340 pt** and **378 pt** inspector widths — zero truncation. Trigger `⌘K` jump to Audio Gain and to an EQ band slider with sections collapsed; confirm auto-expand, scroll, highlight and VoiceOver announcement.
- [ ] **Audio Match live GUI (Appendix 8.4):** Run `Match to Another Clip` (`Match to…` sheet) on a two-clip folder; confirm Loudness/EQ/Cleanup headers summarise applied changes, `Reduce Rumble` flips on with `"Set by Match"`, and single-step Undo reverts cleanly.
- [ ] **Tray Audio & quiet waveform (`UX-075`, `UX-076`):** Confirm no second trash icon in the tray, `Remove Audio Track` works from the tray audio context menu with `⌘Z`, speaker icon shows all three states (plain / UXP-3 dot on Left-mute or EQ / slashed on Mute), `Open Audio` reveals `Loudness`, timeline waveform shows readable surf contours with `Source` tag, and fade triangles have clear behaviour/tooltips.
- [ ] **Text task flow & hover preview (`UX-077`, `UX-078`):** Open Text on a video and a photo; confirm **Add Text** is expanded first, `Font` is one dimmed line below until a layer exists, hovering and Tab-focusing tiles previews smoothly on the current frame with zero History/Undo entries, and clicking a tile focuses the inline content field with default words selected so typing replaces them immediately.
- [ ] **Token text live behaviour (Appendix 8.4):** Verify both the inline editor and `TextOverlayEditor` popover open on the resolved display without stealing focus unexpectedly, support raw editing with `Return`/`Space`, commit cleanly on `Esc`/`Done`/focus loss, preview `Insert Token` with single-step `⌘Z`, show issue badges with legible callout contrast and 3-line cap, and redraw `{index}` immediately on mark changes.
- [ ] **Safe-Zone Guide & overlap callout (Appendix 8.4, Plan 84):** Confirm `Safe-Zone Guide` is gone from the top of `Text Layers`; test `View › Safe-Zone Guides` menu and `Settings › UI › Layout` grid-crop toggle; drag a caption into an unsafe margin and verify the `Text Layers` safe-zone overlap callout appears naming the active guide.
- [ ] **Text selection chrome, menus & hit-testing (Appendix 8.4):** Verify preview text selection chrome, right-click menus on preview text and layer rows, double-click focusing inline editor (inspector visible) vs opening popover (Expand Preview), `Placeholder` tag clearing on edit, `Remove All Text Layers` executing with no dialog and one-step `⌘Z`, and re-test inspector hit-testing and focus faults previously seen at `44d7ffd`.
- [ ] **Accessibility & themes:** Walk Audio and Text with keyboard-only and VoiceOver in both Near Black and Graphite themes; verify every `↺` tooltip names its members and `⌘Z`, and no header reads `"Expands this section."`
