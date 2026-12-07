# Plan 109 · Unified `Video` Rail Tab (`Edit | Effects | Audio`), Timeline Fixes & Zero-Friction Handoff

> **Status:** Approved by owner (7 Dec 2026 — Option A, full Tier 1) — Ready for implementation.
> **Scope:** `LuttyCore` (`ProjectTabPolicy`, `WorkspaceSurface`, `EditHistory`, `EditSummaryGenerator`), `LuttyTimeline`, `LuttyApp` shell/navigation/relocation/timeline/handoff, `LuttyCLI`, `Scripts/test_section_inventory.py`, `Scripts/ui-capture/lutty_ui.py`.
> **Depends on:** Plans 62, 65, 73, 102, 103, 105, 106.
> **Coordinated with:** Plans 110 (Cut Transitions & J/L Cuts), 111 (Clip Motion, Keyframes & Video FX), 112 (Animated Titles & Text Bridge).

---

## 1. Goal & Motivation

Single-clip video editing in Lutty previously had **no rail tab or inspector home of its own**:
- `EditSummaryAdapter` routed `EditScope.timeline` onto `Media`, causing users to cut, speed-ramp, and freeze video inside a file catalogue.
- Video-only temporal and motion controls were scattered across **4 unrelated tabs**: `Stabilisation` at the bottom of `Styles › Frame` (showing `"Video only"` on every photo), `Motion Blur` buried inside `Styles › Look › Adjustments`, `Temporal Denoise` buried inside `Adjustments › Detail`, and `Optical Flow FPS` / `Enhance Resolution` isolated inside `Export › Output Settings`.
- The 6-point `SpeedRampCurveEditor` lived inside a fragile dismiss-on-outside-click popover anchored to a 26×24 icon cell.
- Four concrete bugs broke timeline and policy ergonomics:
  1. `WorkspaceTray` passed `compact: true` unconditionally, permanently suppressing Plan 42's `HighFPSConformChip`.
  2. `SingleClipNLEAdapter` tagged `.title` overlays as `.chapterCard`, while `NLEOverlayAndAudioLanes` enabled drag-move and edge-trim only on `.textOverlay`, making all 6 Title presets immovable on the timeline.
  3. `+ Moment` and `+ Text` callbacks wired in `WorkspaceTray` were ignored by `TimelineEditorLeadingControls`, and `CanvasModeBar.textEdit` was declared but never emitted.
  4. Right-clicking a video in `Photo & Video` (`.mediaEdit`) offered `"Open in Record › Composite"` and bypassed `ProjectTabPolicy`, while legitimate handoff forced an upfront modal `NSSavePanel`; meanwhile `Workspace` still spoofed `layoutPage = "record"` for `Composite`.

This plan establishes the unified **`Video`** rail tab (**Option A**), mirroring Plan 106's `Styles (Look | TouchUp | Frame)`:

1. **One `Video` Rail Tab (`Edit | Effects | Audio`):**
   - Consolidate single-clip editing (`Page.video` → **`Edit`**), video effects/motion/stabilisation/frame-processing (`Page.videoEffects` → **`Effects`**), and clip audio (`Page.audio` → **`Audio`**) under one **`Video`** rail tab (`railPage == .video`).
   - Keep the Edit rail group at **4 tabs**: `Media · Styles · Video · Text`.
   - Photographers in `.mediaEdit` (and photo-only `.reel` creators) get a 100% universal `Styles (Look | TouchUp | Frame)` with zero `"Video only"` dead weight, and can toggle off `Video` in Project Settings with **one switch** (`Media · Styles · Text | Batch · Export`).
   - Eliminates the competing top-level `Audio` rail icon beside `Reel › Audio` and `Composite › Audio` in `.reel` and `.composite` projects while keeping `Page.audio`, `automationName == "audio"`, `"audio.*"` section IDs, and `⌘4` 100% backward-compatible.
   - Keep `Text` top-level in `Edit` (protecting still-photo watermarks, EXIF tokens, and Batch proofing) and bridge it directly into `Video › Edit` and `CanvasModeBar.textEdit` (Plan 112).
   - Keep `Reel` and `Composite` deliverable-scoped in `Make` (preserving Plan 103's single-deliverable Export, `WorkspaceSurface` invariance, `Record → Composite → Export`, and `← Back to Reel / Composite` breadcrumbs).
2. **Relocate Video-Only Controls & Clean Up `Styles`, `Media`, and `StagePreviewTopStrip`:**
   - Move `MomentsInspectorSection` (`media.moments` ID preserved) into `Video › Edit` (keeping folder-level `Find Moments in Folder` & sort/filter in `Media`).
   - Move `StabilisationControls` (`picture.stabilisation` ID preserved) out of `Styles › Frame` into `Video › Effects`.
   - Move `MotionFrameFXControls` (`styles.controls.motion` ID preserved) and Temporal Denoise out of `Styles › Look` into `Video › Effects`, and mirror synced `Optical Flow FPS` / `Enhance Resolution` status with `Export › Output Settings` (keeping a quiet `"Edit in Video › Effects"` link in `Export`).
   - Remove video-only `Detect Shots` and `Find Moments` icon buttons from global `StagePreviewTopStrip` (moving them into `Video › Edit` and the timeline menu), keeping only universal stage actions (`Save Frame`).
3. **Inline Non-Dismissing `Video › Edit` Two-Level Drill-In (Plan 107 Pattern):**
   - **Clip level:** Duration (`Source → Edited`), `Split at Playhead (B)`, `Close Gap (Ripple)` toggle, `Detect Shots`, `High-FPS Conform` card (auto-surfaced when `sourceFPS >= 95`), `Moments`, and a calm **Zero-Friction Handoff** card (`Make Reel from Selection →` / `Open in Composite →`) in `.mediaEdit`.
   - **Drilled-in Shot / Freeze level (`← Clip · Shot N`):** Inline `Shot Speed`, full-width non-dismissing 6-point `SpeedRampCurveEditor`, `Keep Pitch | Varispeed | Silent`, `Slow-Mo Quality`, and `Freeze Length`. Keep `SegmentSpeedPopover` as quick fallback when editing from another tab or when the inspector is hidden.
   - **Drilled-in Cut Join (`← Clip · Cut A → B`)** → Plan 110 Transitions + Audio Crossfade + J/L Cut offset.
   - **Drilled-in Text Bar (`← Clip · Title`)** → Plan 112 timing, backing, animation + `"Style in Text →"`.
4. **Fix All 4 Live Timeline, Surface & Policy Regressions:**
   - Restore `HighFPSConformChip` on the trailing timeline rail.
   - Enable drag-move and edge-trim for `.chapterCard` (`.title`) overlays alongside `.textOverlay` in `NLEOverlayAndAudioLanes`.
   - Wire `+ Moment` and `+ Text` lane-header buttons in `WorkspaceTray` / `TimelineEditor`.
   - Retire `Workspace` `layoutPage = "record"` spoofing by giving `WorkspaceSurface` a clean `.composite` case.
   - Fix `CanonicalMediaThumbnailMenu` (`WorkflowActions.swift`) and `MediaSelector` so `"Open in Composite"` / `"Make Reel"` in `.mediaEdit` never bypass `ProjectTabPolicy`, instead routing through **zero-friction scratch project creation** (`spawnScratchProjectFromSelection(kind:)` carrying over clip `Grade` edits without forcing an upfront `NSSavePanel`).
   - Update stale pre-Plan-106 labels (`CompositePanel` `Fix in Editor…`, `WorkflowActions` `"Open in Picture"`).

---

## 2. File Ownership & Exact Changes

### 2.1 `LuttyCore` (Wave 1A)
- **`Sources/LuttyCore/Project/ProjectTabPolicy.swift`:**
  - Add `case video` (`displayTitle: "Video"`, `automationPageName: "video"`, `railPageName: "video"`) and `case videoEffects` (`displayTitle: "Effects"`, `automationPageName: "video-effects"`, `railPageName: "video"`).
  - Map `ProjectTab.audio.railPageName` to `"video"`.
  - Update `visibleRailPages` order: `["media", "looks", "video", "text", "record", "unify", "batch", "export", "settings", "help"]`.
  - Update `defaultTabs(for:)`:
    - `.mediaEdit`, `.reel`, `.composite`: include `.video`, `.videoEffects`, `.audio`.
    - `.stream`: none of them.
  - Update `toggleableOptionalTabs(for:)`:
    - `.mediaEdit`: `[.video, .text, .cull, .generation, .batch, .workflows]`.
    - `.reel`: `[.video, .cull, .generation, .text, .workflows]`.
    - `.composite`: `[.generation, .text, .workflows]`.
    - `.stream`: `[.generation]`.
  - Ensure disabling `.video` hides the entire `Video` rail tab (`Edit | Effects | Audio`), while preserving backward compatibility for existing manifests whose `overrides.disabled` contains `.audio` (or `viewState.lastPage == "audio"`).
  - Update `visibleTabsSummary` to emit `"Video"` (instead of separate `"Audio"`).
- **`Sources/LuttyCore/WorkspaceSurface.swift`:**
  - Add `"video"` and `"video-effects"` (and `"effects"` alias if used) to `stagePages` (sharing `.stage`, `keepsPlayback == true`, `TrayTransport.clip` on videos, `TraySelectorRole.choose`, `HistoryDocument.edits`).
  - Add first-class `WorkspaceSurface.composite` resolution for Composite without requiring `layoutPage = "record"` spoofing, while preserving `"record"` + `RecordSection.composite` CLI/automation backward compatibility.

### 2.2 `LuttyApp` Shell, Panels & Timeline (Waves 3A, 4A, 4B)
- **`Sources/LuttyApp/Page.swift`:**
  - Add `case video = "Video"` (`sectionTitle: "Edit"`, `automationName: "video"`, `icon: "film"`) and `case videoEffects = "Video Effects"` (`sectionTitle: "Effects"`, `automationName: "video-effects"`, `icon: "wand.and.stars"`).
  - `railPage`: `.video`, `.videoEffects`, `.audio` all return `.video`.
  - `sectionPages` for `.video`: `[.video, .videoEffects, .audio]`.
  - `NavigationRail.editTabs`: `[.media, .looks, .video, .text]`.
  - `goMenuGroups`: Edit `[.media, .looks, .video, .text]`, Make `[.record, .unify, .batch, .export]`, App `[.settings, .help]`, Header sub-pages `[.generation, .touchUp, .picture, .videoEffects, .audio, .automation, .updates]`.
  - Rich `paletteKeywords` (`"timeline"`, `"cuts"`, `"speed"`, `"ramp"`, `"freeze"`, `"moments"`, `"transitions"`, `"stabilisation"`, `"motion"`, `"effects"`, `"fx"`, `"audio"`, `"equaliser"`).
- **`Sources/LuttyApp/TabArtwork.swift` & `LuttyTheme.swift`:**
  - Add `videoMastheadTitle(policy:)` using `LuttyWordSwitcher` for **`Edit | Effects | Audio`** (`"lutty.section.video"`, `"lutty.section.videoEffects"`, `"lutty.section.audio"`, container `"lutty.sections.video"`).
  - Add artwork & `railAccent` mapping for `.video` and `.videoEffects`.
- **`Sources/LuttyApp/EditSummaryAdapter.swift`:**
  - Route `EditScope.timeline` AND `EditScope.audio` (and new `.motion` / `.videoFX` scopes) to `Page.railPage = .video`.
- **`Sources/LuttyApp/LuttySectionRegistry.swift` & `Scripts/test_section_inventory.py`:**
  - `.page(.video)`: `video.clip` *(starting)*, `video.shot`, `video.transitions`, `video.shots`, `media.moments` *(moved from `.page(.media)` keeping ID)*.
  - `.page(.videoEffects)`: `video.fx` *(starting)*, `video.motion`, `picture.stabilisation` + `picture.stabilisation.advanced` *(moved from `.page(.picture)` keeping IDs)*, `styles.controls.motion` *(moved from `.page(.looks)` keeping ID)*, `video.frameProcessing`.
  - `.page(.audio)`: unchanged (`audio.level` starting, `audio.cleanup`, `audio.equalizer`, `audio.track`, `audio.match`, `audio.waveform`).
- **`Sources/LuttyApp/VideoEditPanel.swift` (new) & `Sources/LuttyApp/VideoEffectsPanel.swift` (new):**
  - Calm single-line empty state on stills (`UXP-9` / `O-20`).
  - Full two-level drill-in in `VideoEditPanel`, hosting inline `Shot Speed & Ramp`, `Transitions + J/L Cut` (Plan 110), `Selected Text Overlay` bridge (Plan 112), `Shot Detection`, `Moments`, `High-FPS Conform`, and zero-friction Reel/Composite handoff.
  - `VideoEffectsPanel` hosting Creative Video FX (Plan 111), Clip Motion & Follow Subject (Plan 111), `StabilisationControls`, and unified Plan 40 `FrameProcessing`.
- **Relocation & Cleanup:**
  - Remove `StabilisationControls` from `PicturePanel.swift`, `MotionFrameFXControls` from `StylesPanel.swift`, Temporal Denoise video toggle from `PictureAdjustmentControls.swift`, `MomentsInspectorSection` from `MediaPanel.swift`, and `Detect Shots` / `Find Moments` from `PreviewTopStrip.swift`.
  - Update `WorkspaceProject.swift`, `WorkflowActions.swift`, `MediaSelector.swift`, `CompositePanel.swift`, `ProjectTopStripPill.swift`, `WorkspacePane.swift`, `WorkspaceTray.swift`, `TimelineEditor.swift`, `NLEOverlayAndAudioLanes.swift`, `CanvasModeBar.swift`.

---

## 3. Compliance & Verification Gates

- `python3 Scripts/check_glossary.py` — en-GB spelling (`Colour`, `Centre`, `Stabilisation`, `Analyse`, `Equaliser`, `Normalise`), 0 violations.
- `python3 Scripts/check_theme_literals.py --check` — 0 raw font/color/radius literals.
- `python3 Scripts/check_icon_only.py --check` — 0 unlabelled buttons/segments.
- `python3 Scripts/check_accessibility.py --check` — 0 hard violations.
- `python3 Scripts/test_section_inventory.py --self-test` — 0 errors.
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` & `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` — 100% green.
- `Scripts/ui-capture/lutty_ui.py` — updated tour capturing `Video › Edit`, `Video › Effects`, `Video › Audio`, and `Styles › Frame` with visual inspection.
