# Plan 113 · Multi-Context Audio Unification (Clip, Timeline, Reel, Composite, Batch & Stream)

> **Status:** Approved by owner (7 Dec 2026 — absorbed into Video Editing UX/HCI Overhaul) — Ready for implementation.
> **Scope:** `LuttyApp` (`AudioContextControls.swift`, `AudioPanel.swift`, `UnifyPanel.swift` audio section, `Record/CompositePanel.swift` audio section, `Record/StreamPanel.swift` sound section, `NLEOverlayAndAudioLanes.swift`).
> **Depends on:** Plans 22, 64, 73, 109, 110.
> **Boundaries:** Zero edits to `Sources/LuttyCore/Unify/`. Keep `BatchPanel.swift` changes minimal/non-invasive to coordinate cleanly with the sibling Batch/Export overhaul thread.

---

## 1. Goal & Motivation

While single-clip `AudioPanel` (`Loudness`, `Cleanup`, `Equaliser`, `Track`, `Match`, `Waveform`) is clean in isolation, audio splinters across **5 separate surfaces** as soon as users cut clips, build Reels, mix Composites, match multiple clips, or stream live:
1. **Single-clip `Audio` vs. Timeline Audio Lane:** Per-shot `Silent` / `Keep Pitch` / `Varispeed` audio mode lived inside `SegmentSpeedPopover`, disconnected from `Audio`, while J/L cuts and transition audio crossfades (Plan 110) need to be editable both on the Audio lane and inside `Video › Audio`.
2. **`Reel › Audio` (`UnifyPanel.swift`) vs. `Video › Audio`:** In `.reel` projects, users faced two competing audio surfaces with different vocabulary (`"File audio"`, `"Lower music under file sound"`) and no bridge from a Reel clip's audio to clip-level cleanup/EQ.
3. **`Composite › Audio` (`CompositePanel.swift`) vs. `Video › Audio`:** Composite exposed `Primary voice`, `Music ducking (dB)`, `Fade in/out`, and source toggles, with no inline bridge to clean up or EQ a voice source in `Video › Audio`.
4. **`Batch › Audio` (`BatchAudioMatchSheet`) vs. `Audio › Match` (`AudioMatchToSheet`):** Multi-clip Match Audio lived only in `Batch`, forcing users to hunt outside `Video › Audio` to match a folder or selection of clips.
5. **`Record › Stream › Sound` (`StreamPanel.swift`):** Reduced to two plain notes with no visibility into active mic/content audio routing or live sound readiness.

This plan unifies all 5 audio contexts around the **`Video › Audio`** home established in Plan 109:

1. **Shared Audio UI Grammar (`Sources/LuttyApp/AudioContextControls.swift`):**
   - `AudioContextScopeCard`: Consistent context banner in `Video › Audio` showing whether you are editing the **Current Clip** and, inside `.reel` / `.composite` projects, offering a 1-click return bridge (`"Reel Mix →"` / `"Composite Mix →"`).
   - `AudioShotAndJoinCard`: Contextual card inside `Video › Audio` when a shot or cut join is selected on the timeline — surfaces per-shot audio mode (`Keep Pitch | Varispeed | Silent`) alongside cut-join `Audio Crossfade` and `J/L Cut Offset` (synced with Plan 110!).
   - `AudioDuckingAndFadesGroup`: Shared, consistent task-first visual grouping & en-GB copy (`Music Ducking`, `Fade In`, `Fade Out`) used across `Reel › Audio` and `Composite › Audio`.
2. **Unified Match Audio Entry Point in `Video › Audio`:**
   - Inside `Video › Audio › Match`, offer both **`Match This Clip to Reference…`** (`AudioMatchToSheet`) AND **`Match Multiple Clips…`** (launching `BatchAudioMatchSheet` directly for the current selection or video clips — zero hunting into `Batch`!).
3. **Bridged `Reel › Audio` & `Composite › Audio` Mixers:**
   - Organise `UnifyPanel` audio into clean `Voice & Clip Audio` + `Music & Ducking` groups (zero changes to `Sources/LuttyCore/Unify/`!) with a `"Clean Up Current Clip in Video › Audio →"` bridge.
   - Organise `CompositePanel` audio into `Voice & Mix`, `Music Ducking & Fades`, and `Sources`, adding a direct `"Clean Up in Video › Audio"` action on every non-duplicate voice/clip source row.
4. **Actionable `Record › Stream › Sound` Card:**
   - Show active microphone & content-video audio routing status (using existing `RecordWorkspace` / `StreamWorkspace` state) alongside the meeting-app `"Share sound"` checklist so Stream sound is legible at a glance.
5. **Timeline Audio Lane Integration:**
   - Render J-Cut / L-Cut audio split badges directly on the NLE Audio lane (`NLEOverlayAndAudioLanes.swift`) so clicking a J/L badge drills straight into the cut join's Audio Crossfade & J/L controls.

---

## 2. Compliance & Verification Gates

- Passes all 5 static checks (`check_glossary.py`, `check_theme_literals.py`, `check_icon_only.py`, `check_accessibility.py`, `test_section_inventory.py`).
- Zero edits to `Sources/LuttyCore/Unify/`.
- Full `LuttyApp` build + `Scripts/test.sh fast` + `Scripts/ui-capture/lutty_ui.py` visual verification.
