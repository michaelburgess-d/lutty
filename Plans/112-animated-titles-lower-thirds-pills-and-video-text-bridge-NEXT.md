# Plan 112 · Animated Titles, Styled Lower-Thirds, Background Pills & Video-Text Bridge

> **Status:** Approved by owner (7 Dec 2026 — Option A, full Tier 1) — Ready for implementation.
> **Scope:** `LuttyCore` (`TextAnimation`, `TextOverlay`, `TextOverlayLayout`, `TextPreset`, `PortableEditRecipe` v10, `AutomationWorkflow` v19), `LuttyTimeline`, `LuttyApp` (`TextPanel`, `VideoEditPanel`, `CanvasModeBar`, `Viewer`, `NLEOverlayAndAudioLanes`), `LuttyCLI`, tests.
> **Depends on:** Plans 62, 73, 106, 109.
> **Boundary:** Zero edits to `Sources/LuttyCore/Unify/`.

---

## 1. Goal & Motivation

`Text` in Lutty is genuinely dual-nature: photographers rely on its 5 watermark presets and 7 EXIF metadata tokens (`{camera}`, `{place}`, `{date}`, `{index}`), while video editors rely on timed titles, lower-thirds, and captions. Today, video text has four painful gaps:
1. **Broken timeline drag/trim for Titles:** `SingleClipNLEAdapter` classifies `.title` as `.chapterCard`, while `NLEOverlayAndAudioLanes` only permits drag/trim on `.textOverlay`.
2. **No pill, lower-third bar, or frosted backing for `.text` overlays:** `TextOverlay.swift:144` only draws `background` as a full-frame card when `kind == .title`, silently ignoring `background` on `Lower Third` and `Subtitle` presets!
3. **Zero enter/exit animations + CoreText opacity cache thrash:** Titles snap on/off abruptly, and `OverlayGlyphs.RasterKey` bakes `opacity` into the CoreText bitmap cache key — which would force a CPU re-rasterisation on every video frame during fades.
4. **No seamless bridge from `Video`:** Clicking a text bar on the timeline while in `Video` gives no inspector feedback, and `CanvasModeBar.textEdit` is never activated so users cannot drag/resize text on-canvas outside the `Text` tab.

This plan upgrades `Text` into a first-class **60 fps animated video title & lower-third engine** while keeping photo watermarks & EXIF tokens 100% intact:

1. **GPU Opacity Cache Fix:**
   - Remove `opacity` from `OverlayGlyphs.RasterKey` (always rasterise glyphs at alpha `1.0`) and apply overlay opacity via GPU `CIColorMatrix` in `TextOverlay.compositeText(...)` — achieving 100% glyph cache hit rate during fades, slides, and pops.
2. **Styled Backings, Stroke & Shadow (`TextBackingStyle`):**
   - Add backward-compatible fields on `TextOverlay`:
     - `backingStyle: TextBackingStyle` (`.none`, `.pill`, `.lowerThirdBar`, `.frosted`), `backingColor` (optional hex/RGBA), `backingOpacity` (`0...1`), `accentColor` (for `.lowerThirdBar` leading accent stripe), `cornerRadius`
     - `strokeColor`, `strokeWidth`, `shadowOpacity`
   - Works on `.text` overlays (especially `Lower Third` and `Subtitle`) AND `.title` cards, rendered deterministically in Core Image for **100% Preview == Export parity**.
3. **Enter & Exit GPU Animations (`TextAnimation.swift`):**
   - `TextAnimationKind`: `.none`, `.fade`, `.slideUp`, `.slideDown`, `.slideLeft`, `.slideRight`, `.pop` (spring overshoot scale), `.blurReveal` (`CIGaussianBlur` + opacity), `.typewriter` (character-count clip per progress; re-rasterises only when integer character count changes).
   - Fields on `TextOverlay`: `enterAnimation: TextAnimationKind`, `exitAnimation: TextAnimationKind`, `enterDuration: Double` (default `0.35 s`), `exitDuration: Double` (default `0.30 s`).
   - Evaluated directly inside `TextOverlay.compositeText(over:overlays:at:context:)` using the overlay's `[start, end)` window (or clip duration when untimed), guaranteeing identical output in `Viewer`, `StillExport`, and `VideoExport` with zero export-side special cases!
4. **Sensible Video Timing Defaults & Upgraded Presets (`TextPreset.swift`):**
   - Upgrade `Lower Third` preset to default to `.lowerThirdBar` backing + `.slideUp` enter / `.fade` exit + sensible timed duration (`titleDefaultDurationSeconds` on videos, matching `.title`!).
   - Upgrade `Subtitle` preset to default to `.pill` translucent backing + timed duration on videos; keep Watermarks (`Signature`, `Copyright`, `Centre Stamp`, `Proof`, `Studio`) and `Date` `"Throughout"` by default.
   - Add `Chapter Card` and `Social Caption Pill` presets with curated animation defaults.
5. **`Video › Edit` Bridge & `CanvasModeBar.textEdit`:**
   - Selecting any text overlay bar on the timeline while in `Video › Edit` drills the inspector into a compact **Selected Overlay** card: inline words field, exact `In` / `Out` / `Duration` readouts (`At Playhead` / `Show Throughout`), Backing picker, Enter/Exit Animation picker, and **`Style & Font in Text →`**.
   - Activate `CanvasModeBar.textEdit` (`"Editing Text: 'Opening Title' · 0:00–0:03 — [Show Throughout] [Style in Text…] [Done] (Esc)"`) when editing text on *any* stage tab, enabling direct canvas drag/resize handles while locking conflicting tools (`UXP-4`).

---

## 2. File Ownership & Key APIs

### 2.1 Core Engine (Wave 1B)
- **`Sources/LuttyCore/TextAnimation.swift` (new):** `TextBackingStyle`, `TextAnimationKind`, `TextAnimationState`, evaluation math (`enter`/`exit` progress, ease curves, transform, opacity, blur radius, typewriter visible character count), backing image generator (`.pill`, `.lowerThirdBar`, `.frosted`).
- **`Sources/LuttyCore/TextOverlay.swift` & `TextOverlayLayout.swift`:** Remove `opacity` from `OverlayGlyphs.RasterKey`, add backward-compatible Codable backing/stroke/shadow/animation fields, evaluate backing + animation in `compositeText(over:overlays:at:context:)`.
- **`Sources/LuttyCore/TextPreset.swift`:** Upgrade `Lower Third`, `Subtitle`, `Chapter`, and add `Social Caption` defaults.
- **`Tests/LuttyCoreTests/TextAnimationTests.swift` (new):** Codable backward-compatibility with legacy overlays, animation curve bounds at `t = start`, mid-enter, hold, mid-exit, `end`, typewriter progression, and Core Image pixel checks for `.pill`, `.lowerThirdBar`, `.frosted`, `.fade`, `.slideUp`, `.pop`, `.blurReveal`.

### 2.2 Integration, UI & CLI (Waves 2, 3A, 3B, 4A)
- **Wave 2:** Include new `TextOverlay` backing & animation fields in `PortableEditRecipe` v10 and `AutomationWorkflow` v19; fix `.chapterCard` / `.title` timeline drag/trim metadata in `SingleClipNLEAdapter.swift`.
- **Wave 3A:** Wire `CanvasModeBar.textEdit` in `CanvasModeBar.swift` + cross-tab canvas drag/resize when text-edit mode is active in `Viewer.swift` / `TextCanvasInteraction.swift`.
- **Wave 3B:** Extend `Sources/LuttyCLI/TextCommands.swift` (`--backing`, `--enter-animation`, `--exit-animation`, `--enter-duration`, `--exit-duration`, `--stroke-width`) and add Preview == Export parity tests in `VideoFXParityTests.swift`.
- **Wave 4A:** Add Backing & Enter/Exit Animation + exact `In`/`Out`/`Duration` timing controls in `TextPanel.swift`, and build the `Selected Overlay` drill-in bridge in `VideoEditPanel.swift`.
