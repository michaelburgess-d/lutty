# 181 · Professional scopes and monitoring

**DEFER.** [Exposure guidance](60-exposure-guidance-NEXT.md) ships independently. Reuse its measurements. Revisit this design if people repeatedly need precise traces to finish a job. Keep diagnostic controls optional.

> **UX overhaul follow-ons (6 Dec 2026):** Viewer controls such as Compare and zoom live in the transport's Preview group (O-17, plan 66 UX-029, and plan 69 UX-060). Scopes should adopt that placement instead of a separate top-right viewer bar.

Live GPU video scopes—luma waveform, RGB parade, vectorscope, and histogram—plus false colour and zebra overlays on the viewer, computed directly from the same rendered frame the user sees. Scopes support SDR (IRE), HDR/EDR (nits with display headroom), and scene-referred (stops) scales, link directly to viewer pixel hover and vectorscope sampling, and overlay Auto and shot-matching references without stalling 4K playback.

## Experience

Use one dock below the Picture/Styles inspector body and the existing viewer overlay menu, with no right-rail destination. When plan 31 shows a side-by-side reference, draw the active picture trace and the same reference as its ghost overlay. A manual Pin Reference persists for the session and returns on leaving Match. A split view never mixes both pictures into one histogram. Keep ⌥⌘S for this dock and leave comparison chords with the viewer.

### Where it lives and why

Scopes and viewer overlays split into two surfaces that match how Lutty already separates inspection from canvas editing:

1. **Docked Scopes Strip in the Picture and Styles inspectors (primary home).** A collapsible panel docked at the bottom of `PicturePanel` and `StylesPanel` (outside the `ScrollView`, pinned above the bottom divider—mirroring how `AudioVisualizer` sits fixed at the bottom of `AudioPanel`). Putting scopes in the inspector rather than floating over the canvas keeps the viewer unobstructed while dragging crops (`CropOverlay`), painting style masks (`StyleBrushCanvas`), or positioning text (`TextOverlay`). It also leaves `PreviewLayout` untouched so the viewer canvas, timeline lanes, and filmstrip do not jump when scopes toggle.
2. **Pin toggle and Pop-Out floating panel.** A Pin button in the scopes header keeps the docked strip visible when switching to `Styles`, `Text`, `Audio`, or `Export` (rendering inside the shared right inspector column). A Pop-Out button detaches scopes into a non-activating `NSPanel` (`ScopePanelWindow`) with a 1-up, 2-up, or 4-up grid for dual-monitor or full-width grading. While popped out, the inspector strip collapses to a single compact status row ("Scopes popped out · Dock").
3. **Viewer Overlays pill in the top-trailing viewer bar.** False Colour and Zebras are spatial overlays on the image itself, so their toggle sits in `WorkspaceView.previewCanvas`'s top-trailing control bar alongside the existing zoom/compare/fullscreen controls (`ViewerOverlayMenu`: Off / False Colour / Zebras). An optional compact floating legend strip (18 pt tall) appears along the bottom-left edge of the viewer only while False Colour or Zebras are active, showing the active scale stops or zebra threshold.

Why not a viewer-corner HUD overlay for scopes? At standard laptop widths (~1280×800), a readable 280×150 pt scope HUD covers ~25% of the video frame and collides with text watermark placement (`position = (0.78, 0.08)`), brush painting, and crop handles. Docked inspector + pop-out `NSPanel` covers both single-screen laptop grading and dual-display colour grading with zero canvas occlusion.

### Primary workflow

1. User opens a clip (for example `SLog3-Cine-MovingChart.mp4`) and switches to **Picture** (`⌘3`) or **Styles** (`⌘2`).
2. User opens scopes via the collapsed header bar at the bottom of the inspector (`Scopes ▸`) or presses `⌥⌘S`. The strip expands to 176 pt height and immediately displays the **Luma Waveform** for the current rendered frame.
3. User drags **Exposure**, **Highlights**, **Shadows**, or **Warmth** in `PictureAdjustmentControls`. The waveform updates live at display cadence from the same Metal frame shown in the viewer.
4. User switches the scope picker to **Parade** to check RGB balance, then **Vectorscope** to inspect skin tones against the 123° `+I` skin-tone line and saturation against the 75% and 100% BT.709 targets.
5. User hovers the pointer across the subject's face or a specular highlight in the viewer. A hairline reticle appears at the corresponding coordinate on the active scope (horizontal column + luma level on Waveform, three channel dots on Parade, chroma point + hue/sat readout on Vectorscope, vertical marker on Histogram) alongside an exact numeric readout in the scope footer (`Y 64.2% · R 71 G 62 B 54` or `182 nit · +0.4 EV`).
6. User clicks **Overlays › Zebras** (or presses `Z` in Picture/Styles) to confirm highlight roll-off at 95% IRE, or **False Colour** (`⌥Z`) to verify skin tones sit in the 55–70% IRE / 18% grey bands.
7. User exports from **Export** (`⌘5`). Scopes and viewer overlays are monitoring state and are excluded from frame grabs (`FrameCapture`) or video exports (`VideoExport`).

### Secondary workflows

- **Vectorscope click-to-sample & quick balance:** Clicking or dragging inside the Vectorscope reticle samples a hue/chroma target. While pressed (or locked via Shift-click), pixels in the viewer within a narrow hue/chroma tolerance around the clicked point highlight with a subtle desaturated-background matte (showing exactly which parts of the scene sit at that vectorscope cluster). A compact inline action pill appears in the scope footer: **Neutralize** (when clicking near the center neutral zone, chroma < 18%) or **Align to Skin Line** (when clicking near the skin-tone sector, 100°–145°). Clicking the pill computes a deterministic `PictureAdjustments.warmth` (and green-magenta tint once scene tint is exposed) delta and commits it through the standard grade edit transaction so it is undoable in `EditHistory`.
- **Shot matching & Auto target overlay:**
  - *Shot matching:* Clicking **Pin Reference** (camera/pin icon in the scope header) snapshots the current frame's scope trace (waveform, parade, vectorscope, and histogram buffers—about 1.2 MB total) as a frozen ghost reference. When the user selects another clip in the filmstrip, the reference trace renders behind the live trace in muted cyan (`#56C8FF` at 30% opacity) so the user can match black floor, midtone exposure, highlight ceiling, and colour cast visually across shots. A small badge (`Ref: Shot_02.mp4 ×`) lets the user clear or swap the reference at any time.
  - *Auto markers:* When `grade.autoMode` resolves to `.auto`, `.tone`, or `.color` and `grade.autoAdjustment` is present, a toggleable **Auto Targets** indicator (on by default when Auto is active) draws subtle tick marks on the Waveform/Histogram showing the computed `blackPoint`, middle grey (0.18 / 40.9% Rec.709), `whitePoint`, and `highlightPeak` shoulder, plus a white-balance shift vector arrow on the Vectorscope from pre-Auto neutral to post-Auto neutral.
- **HDR / EDR and scene-referred inspection:** On an XDR/EDR display (or when grading HLG/PQ/S-Log3), the scale selector switches between **IRE** (0–100%, with `-5%` to `+109%` visible headroom), **Nits** (0–1000 / 0–4000 nits on PQ perceptual or HLG relative grid with the ITU-R BT.2408 203-nit diffuse white dashed line), and **Stops** (`-6` to `+6` EV relative to 18% middle grey, inspecting scene-referred linear light before display tone mapping when `grade.rendersScene` is true). On EDR displays, a thin dashed amber line marks the current screen's live `maximumExtendedDynamicRangeColorComponentValue` ceiling so the user knows whether a clipped highlight is clipped in the signal or only on the current monitor.
- **CLI-driven verification and QC:** Colorists or CI scripts run `lutty-cli scopes analyze` to extract numeric metrics (min/max/percentiles, clipped pixel %, out-of-gamut %, skin-line alignment, BT.709/BT.2020 peak nits) or `lutty-cli scopes render` to export PNG scope plots alongside `export frame`.

### Controls, layout, defaults, and states

#### Inspector docked scopes strip (340–378 pt wide)

Collapsed state (default on first launch, 30 pt tall):
```
┌──────────────────────────────────────────────────────┐
│ ▸ Scopes   [Waveform]                        [↗] [📌] │
└──────────────────────────────────────────────────────┘
```

Expanded state (default height 176 pt, resizable drag handle 140–280 pt):
```
┌──────────────────────────────────────────────────────┐
│ ▾ Scopes  [Wave|Parade|Vect|Hist] [IRE▾] [Ref] [📌][↗]│
├──────────────────────────────────────────────────────┤
│ 109 ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
│ 100 ─────────────────────────── EDR 1.6× ┄┄┄┄┄┄┄┄┄┄ │
│  75 ┄┄┄┄┄┄┄┄┄┄┄┄▓▓▓▓▓▓▓▓▓┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
│  50 ┄┄┄┄┄▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
│  25 ┄┄▓▓▓▓▓┄┄┄┄┄┄┄┄┄┄▓▓▓▓▓▓▓▓▓▓▓▓▓┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
│   0 ──────────────────────────────────────────────── │
│  -5 ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
├──────────────────────────────────────────────────────┤
│ Y 62.4% · R 68 G 61 B 54 · Clip 0.2%     [Pre-Text▾] │
└──────────────────────────────────────────────────────┘
```

Pop-Out `NSPanel` (default 560×340 pt, min 340×220 pt, 1-up / 2-up / 4-up switcher):
```
┌─ Scopes — SLog3-Cine-MovingChart.mp4 ─────────────────┐
│ [1-Up|2-Up|4-Up]  [IRE▾] [Trace ●━○] [Ref: None] [Dock]│
├───────────────────────────┬───────────────────────────┤
│ 100 ─────── Wave ──────── │       ╭───+Pr(R)───╮      │
│  75 ┄┄┄┄┄▓▓▓▓▓┄┄┄┄┄┄┄┄┄┄ │      ╱  [R]   \Skin ╲     │
│  50 ┄┄▓▓▓▓▓▓▓▓▓▓▓▓┄┄┄┄┄┄ │    [Yl]   ●   +   [Mg]    │
│  25 ▓▓▓▓┄┄┄┄┄┄▓▓▓▓▓▓┄┄┄┄ │      ╲  [G]   [B]   ╱     │
│   0 ───────────────────── │       ╰────[Cy]───╯      │
├───────────────────────────┴───────────────────────────┤
│ Hover (0.42, 0.51): Y 58.1% · H 121° S 28%   [Neutral]│
└───────────────────────────────────────────────────────┘
```

Viewer top-trailing overlay control pill (placed next to existing zoom/compare controls):
```
[ Compare ]  [ Overlays: Off ▾ ]  [ 100% ]  [ ⤢ ]
                 ├─ Off
                 ├─ False Colour (IRE / Nits)
                 ├─ Zebras (95% IRE)
                 ├─ ───────────────
                 ├─ Clip Warning (Highlights & Shadows)
                 └─ Configure Thresholds…
```

#### Control inventory

| Control | Placement | Default | States | Shortcut (`ShortcutAction`) | Accessibility Name |
| --- | --- | --- | --- | --- | --- |
| Collapse/Expand Scopes | Docked strip header | Collapsed (`false`) | Collapsed, Expanded, Popped Out | `toggleScopes` (`⌥⌘S`, scope `.asset`) | `Scopes Disclosure` |
| Scope Picker | Strip header segmented control | `Waveform` | `Waveform`, `Parade`, `Vectorscope`, `Histogram` | `cycleScope` (`⌃S`, scope `.asset`) | `Scope Type` |
| Scale Menu | Strip header compact menu | `Auto (IRE / Nits)` | `IRE`, `Nits (1000)`, `Nits (4000)`, `Stops (EV)` | None (rebindable) | `Scope Scale` |
| Pin Across Tabs | Strip header icon button | Off (`false`) | Off, Pinned | None | `Pin Scopes Across Tabs` |
| Pop-Out / Dock | Strip header icon button | Docked | Docked, Popped Out | `popOutScopes` (`⌥⇧⌘S`, scope `.asset`) | `Pop Out Scopes Window` |
| Reference Pin | Strip header icon button | Empty | Empty, Reference Pinned (shows clip basename tooltip) | `pinScopeReference` (unbound) | `Pin Scope Reference` |
| Tap Point Menu | Strip footer compact menu | `Pre-Text` | `Pre-Text (Grade Only)`, `Post-Text (Final)`, `Scene Light (Pre-Tone)` | None | `Scope Tap Point` |
| Trace Gain Slider | Pop-out header / strip gear popover | `1.0` (`0.4...2.5`) | Active | None | `Scope Trace Brightness` |
| Viewer Overlay Menu | Viewer top-trailing pill | `Off` | `Off`, `False Colour`, `Zebras`, `Clip Warning` | `toggleZebras` (`Z`), `toggleFalseColor` (`⌥Z`) — scope `.picture`/`.styles` | `Viewer Overlays` |
| Vectorscope Action Pill | Scope footer (conditional) | Hidden | `Neutralize` / `Align to Skin` / `Clear Sample` | None | `Apply Vectorscope Balance` |

All icon buttons use `OptionTooltip` (consistent with `RailIcon` and `StylesPanel`) showing the action name and current shortcut chord from `ShortcutProfile`.

#### Component states

- **No media selected:** Strip shows a centered near-black placeholder (`"Select a photo or video to view scopes"`). Viewer overlays pill is disabled.
- **Idle / paused (high precision):** Computes from full 960 px-wide analysis proxy within 3 ms, rendering crisp 16-bit density trace with exact hover pixel readout.
- **Playing / scrubbing:** Runs asynchronously at up to 30 Hz (or display rate up to 60 Hz when GPU frame time < 8 ms) without ever blocking `MTKView` presentation; if a previous scope compute is still in flight on the GPU, the new frame is skipped rather than queued.
- **Comparing (`compareCreative` / `compareNormalized`):** Scopes automatically reflect the exact image currently shown in the viewer (when holding `` ` `` or `` ⇧` ``, scopes switch to the unstyled/input frame so the user can visually compare traces before/after).
- **HDR / EDR headroom exceeded:** Waveform/Parade scale label shows an amber dot + `EDR 1.6×` badge when pixels exceed the current screen's EDR headroom (`maxEDR`) even if they are legal in the HLG/PQ signal.
- **Slow GPU / thermal throttle:** Adaptive downscale drops analysis proxy from 960×540 to 640×360 or 480×270 and caps refresh at 15 Hz whenever rolling median scope GPU time exceeds 3.5 ms; shows no error banner, keeping playback smooth.
- **GPU failure (unsupported device / shader compile error):** Falls back cleanly to a CPU-downsampled 256×144 histogram/luma waveform on a background queue, with an inline muted footnote `"Software scopes (reduced resolution)"`.

### Integration across Lutty

- **History (`EditHistory`):** Opening scopes, switching scope type, toggling False Colour or Zebras, pinning a reference, and hovering/sampling are pure view state and never create `EditHistory` entries. Clicking **Neutralize** or **Align to Skin** from Vectorscope sampling mutates `Grade.picture` through the existing grade transaction path and records `"Balance White (Vectorscope)"` under `EditScope.picture`.
- **Automation (`AutomationWorkflow`):** View-only scope toggles are ignored by Automation recording. Committed Vectorscope balance edits record as standard `PictureAdjustments` changes.
- **Batch (`BatchPanel`):** Scopes remain live when stepping through batch items so users can verify exposure consistency across a batch using a pinned Reference trace.
- **Export (`VideoExport`, `ProductionExport`, `FrameCapture`):** False Colour, Zebras, Clip Warning, and Vectorscope sample mattes are strictly display overlays applied in `ViewerRenderFrame` after the scope tap and are **never** included in exported frames, copied frames, or rendered videos.
- **Help Tutorials (`TutorialGuide`):** Add a `"Check Exposure with Scopes"` tutorial in `TutorialGuide.swift` anchored to the Scopes disclosure header, Waveform trace, and Zebras overlay menu.
- **Settings (`LuttySettings` › Tools & Appearance):** Add a compact **Scopes** section storing:
  - Default scale (`Auto`, `IRE`, `Nits`, `Stops`)
  - Graticule opacity (`0.2...0.9`, default `0.45`)
  - Zebra upper threshold (`70...105%` IRE, default `95%`) and lower threshold (`Off` or `0...15%`, default `Off`)
  - False Colour palette (`Lutty IRE 11-Band` default, `HDR Nits`, `Stops / Exposure`)
  - GPU quality (`Auto`, `High 960p`, `Battery 480p`)
  Persisted in `StoredSettings` (`LuttyPreferences.v1`) as optional fields for backward compatibility.

### Latency targets

- Scope trace update while dragging a Picture slider at 4K: **≤ 16 ms** end-to-end (same frame as viewer redraw).
- Playback frame drops caused by scopes at 4K 60 fps on M1 or newer: **0 dropped frames** (strictly non-blocking).
- Viewer hover → scope crosshair update: **≤ 8 ms** (CPU coordinate projection + lightweight overlay redraw; does not re-run GPU scatter).
- Pop-out window open/dock transition: **≤ 50 ms** (reuses existing `ScopeEngine` and `MTLTexture` ring).

## Model and platform

No machine learning models are used. All computation runs on-device using Apple's native GPU and display frameworks on macOS 14+ (matching `Package.swift`).

| Component | Apple API / Standard | Source / Documentation | Availability & Fallback |
| --- | --- | --- | --- |
| Scope scatter accumulation (Waveform, Parade, Vectorscope, Histogram) | Metal Compute Shaders (`MTLComputePipelineState`, threadgroup-local `atomic_uint` histograms, runtime-compiled via `MTLDevice.makeLibrary(source:options:)`) | [Metal Shading Language Specification](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf), [`MTLComputeCommandEncoder`](https://developer.apple.com/documentation/metal/mtlcomputecommandencoder) | macOS 14+ on all Metal GPUs (Apple Silicon & Intel/AMD). Fallback: CPU vImage/Accelerate 256×144 sampler if Metal pipeline creation fails. |
| Frame analysis proxy & False Colour / Zebra viewer overlays | Core Image (`CIContext`, `CIColorKernel`, `CIRenderDestination`) | [`CIContext`](https://developer.apple.com/documentation/coreimage/cicontext), [`CIAreaHistogram`](https://developer.apple.com/documentation/coreimage/ciareahistogram) | macOS 14+ native. Scope kernels require no separate compiled shader bundle (MSL and CIKL source strings compiled once and cached, matching `StyleKernels.swift` so `lutty-cli` and `swift test` need no `.metallib` bundle lookup). |
| HDR / EDR headroom detection | AppKit `NSScreen.maximumExtendedDynamicRangeColorComponentValue` & `CAMetalLayer.wantsExtendedDynamicRangeContent` | [`NSScreen.maximumExtendedDynamicRangeColorComponentValue`](https://developer.apple.com/documentation/appkit/nsscreen/3180381-maximumextendeddynamicrangecolor), [`CAMetalLayer.wantsExtendedDynamicRangeContent`](https://developer.apple.com/documentation/quartzcore/cametallayer/1478161-wantsextendeddynamicrangecontent) | macOS 14+. SDR displays report `1.0`, which hides the EDR headroom marker automatically. |
| Colorimetry & graticule geometry | ITU-R BT.709-6, ITU-R BT.2020-2, ITU-R BT.2100-2 (PQ/HLG), ITU-R BT.2408-7 (203-nit HDR reference white) | [ITU-R BT.709](https://www.itu.int/rec/R-REC-BT.709), [ITU-R BT.2100](https://www.itu.int/rec/R-REC-BT.2100), [ITU-R BT.2408](https://www.itu.int/rec/R-REC-BT.2408) | Pure math in MSL & Swift; no external dependency. |

### Why custom Metal compute instead of `CIAreaHistogram`

`CIAreaHistogram` only computes a 1D per-channel histogram (up to 256 bins) and cannot scatter pixels by `(x, luma)` for a Waveform, `(x, R/G/B)` for an RGB Parade, or `(Pb, Pr)` for a Vectorscope. Using `CIAreaHistogram` for Histogram plus custom Metal for the other three scopes would require two separate GPU passes and two full-frame reads. Instead, **one unified Metal compute pipeline** reads the downsampled `rgba16Float` analysis texture once per frame and populates only the active scope buffers (for example, Waveform + Histogram in 2-up mode) using threadgroup-local `atomic_uint` reduction before coalescing into global device buffers. On Apple Silicon (M1–M4), a 960×540 `rgba16Float` texture is ~4.1 MB (fits in SLC/L2) and scatters in under 0.9 ms.

### Colorimetry and scaling math

- **SDR Rec.709 (default for Rec.709 / sRGB output):**
  - Transfer: Rec.709 / display-referred `[0, 1]` mapped to `0–100%` IRE, plotted across `[-5%, +109%]` so sub-black and super-white float values in `.RGBAh` remain visible instead of disappearing off-edge.
  - Luma & chroma (ITU-R BT.709):
    - `Y' = 0.2126 R' + 0.7152 G' + 0.0722 B'`
    - `Pb = (B' - Y') / 1.8556`, `Pr = (R' - Y') / 1.5748`
  - Vectorscope graticule: `+Pb` at 0° (3 o'clock), `+Pr` at 90° (12 o'clock). Skin-tone `+I` line at **123°** CCW from `+Pb` (33° CCW from `+Pr`). 75% and 100% BT.709 colour-bar target boxes placed at exact `(angle, magnitude)` coordinates: Red `102.91°` (`0.3847` / `0.5130`), Yellow `174.76°` (`0.3766` / `0.5021`), Green `229.68°` (`0.4467` / `0.5957`), Cyan `282.91°`, Blue `354.76°`, Magenta `49.68°`.
- **HDR / BT.2020 (when HLG/PQ output or EDR wide-gamut rendering is active):**
  - Switches luma/chroma matrix to ITU-R BT.2020 (`Kr = 0.2627, Kg = 0.6780, Kb = 0.0593`) and updates the 75%/100% vectorscope targets to BT.2020 primaries.
  - **Nits scale:** Converts linear HDR pixel luminance (where `1.0` = SDR diffuse white = `203 nits` per ITU-R BT.2408, or PQ code value inverted via ST 2084 EOTF) to `cd/m²` and plots vertically using ST 2084 perceptual spacing across `0–1000` (default) or `0–4000` nits, with graticule ticks at `0, 10, 50, 100, 203 (diffuse white), 400, 600, 1000` nits.
- **Scene-referred Stops scale (`EV`):**
  - Available when `grade.rendersScene` is true (S-Log3, Apple Log, Sony RAW) and **Tap Point = Scene Light (Pre-Tone)** (or converted via inverse display OETF on display-referred media with a `"Display-estimated EV"` badge).
  - Maps `ev = log2(max(Y_linear, 1e-5) / 0.18)` linearly across `[-6, +6]` stops with `0 EV` (18% middle grey) centered.

## Implementation

### New files and types

#### `Sources/LuttyCore/`
1. **`Scopes.swift`**
   - `ScopeKind: String, CaseIterable, Codable, Sendable` (`.waveform`, `.parade`, `.vectorscope`, `.histogram`)
   - `ScopeScale: String, CaseIterable, Codable, Sendable` (`.auto`, `.ire`, `.nits1000`, `.nits4000`, `.stops`)
   - `ScopeTapPoint: String, CaseIterable, Codable, Sendable` (`.preText`, `.postText`, `.sceneLight`)
   - `ViewerOverlayMode: String, CaseIterable, Codable, Sendable` (`.off`, `.falseColor`, `.zebras`, `.clipWarning`)
   - `FalseColorPalette: String, CaseIterable, Codable, Sendable` (`.ire11Band`, `.hdrNits`, `.stops`)
   - `ScopeConfiguration: Codable, Equatable, Sendable` (active layout, kinds, scale, tap point, trace gain, graticule opacity, zebra upper/lower thresholds, false-colour palette, quality preset)
   - `ScopePixelProbe: Equatable, Sendable` (normalized image `(x, y)`, `rgb: SIMD3<Float>`, `luma: Float`, `pb: Float`, `pr: Float`, `hueDegrees: Float`, `saturation: Float`, `nits: Float?`, `stopsEV: Float?`)
   - `ScopeMetrics: Codable, Equatable, Sendable` (min/max/mean/p01/p50/p99 luma, clipped high %, crushed low %, out-of-gamut %, peak nits, dominant skin-sector offset)
   - `ScopeReferenceSnapshot: Sendable` (frozen `label: String`, `timestamp: Date`, compact `MTLTexture` or `[UInt16]` density planes for ghost overlay)
   - `ScopeBalanceSuggestion: Equatable, Sendable` (`.neutralize(warmthDelta: Double)` / `.alignSkin(warmthDelta: Double)`)
2. **`ScopeShaders.swift`**
   - Runtime-compiled Metal Shading Language source string (`ScopeShaders.mslSource`) with four compute kernels + one resolve kernel:
     - `scope_accumulate_waveform`: `512 × 256` `atomic_uint` grid; writes luma density per horizontal column.
     - `scope_accumulate_parade`: `3 × 256 × 256` `atomic_uint` grids (R, G, B side-by-side).
     - `scope_accumulate_vectorscope`: `256 × 256` `atomic_uint` grid in `(Pb, Pr)` space with optional colour-tinted trace accumulation (`rSum, gSum, bSum, count`).
     - `scope_accumulate_histogram`: `4 × 256` `atomic_uint` bins (R, G, B, Y) + atomic clip/crush/gamut counters for `ScopeMetrics`.
     - `scope_resolve_trace`: Converts accumulated `uint` counts via logarithmic density tone-mapping `log2(1 + count * gain) / log2(1 + maxCount)` into a ready-to-display `rgba16Float` or `bgra8Unorm` `MTLTexture` (and composites the optional frozen `ScopeReferenceSnapshot` ghost texture in the same pass).
   - `ScopeEngine`: Thread-safe actor/locked Metal helper owning cached `MTLComputePipelineState`s, a 2-slot reusable ring of analysis proxy `MTLTexture`s (`rgba16Float`, max 960×540), scratch `MTLBuffer`s, and resolved trace `MTLTexture`s. Exposes both live GPU dispatch (`enqueue(from:commandBuffer:...)`) and synchronous headless evaluation (`analyze(_:config:context:)` and `renderTraceImage(_:kind:config:context:)`) for `lutty-cli` and tests.
3. **`ViewerOverlays.swift`**
   - Core Image `CIColorKernel` implementations (compiled once, matching `StyleKernels.swift`):
     - `FalseColorKernel`: Maps luma (IRE / Nits / Stops) to discrete high-contrast false-colour bands (purple `< 2%` crush, blue `2–10%`, teal `10–25%`, dark grey `25–38%`, green `38–44%` middle grey, light grey `44–54%`, pink `54–68%` skin tone, light grey `68–78%`, yellow `78–92%`, orange `92–98%`, red `> 98%` clip; plus equivalent BT.2408 nits bands in HDR mode).
     - `ZebraKernel`: Diagonal 45° animated-phase or static 6 px stripes on pixels exceeding `upperThreshold` (and opposing-angle blue stripes below `lowerThreshold` when enabled).
     - `ClipWarningKernel`: Highlights saturated channel clipping (`max(R,G,B) >= 1.0` in red, `min(R,G,B) <= 0.0` in blue) over dimmed luma.
     - `VectorscopeMatteKernel`: Transient viewer highlight used while dragging/locking a point on the Vectorscope; preserves pixels within `(Δhue, Δchroma)` of the sampled `(Pb, Pr)` and dims/desaturates everything else to 25%.

#### `Sources/LuttyApp/`
1. **`ScopesView.swift`** — `ScopesStripView` (docked inspector strip), `ScopeCanvasView` (`MTKView` or `NSView` layer-backed `CAMetalLayer` displaying the GPU-resolved trace texture with crisp SwiftUI/CoreGraphics vector graticules, hover crosshair, Auto target ticks, and vectorscope click/drag gesture).
2. **`ScopePanelWindow.swift`** — Non-activating floating `NSPanel` controller (`styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel]`, `level: .floating`, remembers frame in `UserDefaults`).
3. **`ViewerOverlayControls.swift`** — Top-trailing `ViewerOverlayMenu` pill and compact bottom-left `ViewerOverlayLegend`.

### Existing files to change

- **`Sources/LuttyApp/Viewer.swift`**:
  - In `ViewerRenderFrame.image(using:)`: separate the rendered frame into two clean stages:
    1. `gradedContent`: `engine.render(source, with: grade, at: time, includeText: scopeTap == .postText)` (or pre-tone scene image when `scopeTap == .sceneLight` and `grade.rendersScene`).
    2. `displayContent`: applies `ViewerOverlays` (`falseColor` / `zebras` / `clipWarning` / transient `vectorscopeSample`) on top of `gradedContent` (after text if `includeText` was deferred) and then composites into the letterboxed viewport bounds.
  - In `Renderer.draw(in:)`: when scopes are visible (docked expanded or popped out) and `scopeInFlight` lock is free, encode a fast `CIContext.startTask(toRender:from:to:at:)` into the next free `960×540` `rgba16Float` analysis proxy texture (bilinear downscale of `gradedContent` without letterbox bars) and immediately encode the active `ScopeEngine` compute passes into the **same `MTLCommandBuffer`** (or a dedicated low-priority command buffer sharing `Renderer.queue` after committing the drawable so presentation is never delayed). Use `commandBuffer.addCompletedHandler` to publish the updated trace texture & `ScopeMetrics` to `ScopesView` and release `scopeInFlight`.
  - In `CanvasView`: add `NSTrackingArea` (`mouseMoved`, `mouseExited`) projecting pointer location through the inverse viewport/zoom/pan transform into normalized `[0, 1]` `gradedContent` coordinates, sampling the CPU-accessible 1×1 pixel or cached downscaled mip for instant hover probe readouts (suppressed while actively dragging crop or painting brush).
- **`Sources/LuttyApp/PicturePanel.swift` & `StylesPanel.swift`**:
  - Dock `ScopesStripView` at the bottom of the inspector column when unpinned, or inside `WorkspacePane` inspector container when pinned across tabs.
- **`Sources/LuttyApp/LuttyApp.swift`**:
  - Add view-only state on `Workspace`: `scopesExpanded`, `scopesPinned`, `scopesPoppedOut`, `scopeConfig`, `viewerOverlayMode`, `scopeReference`, `hoverProbe`, `vectorscopeSample`.
  - Add `applyVectorscopeBalance(_:)` mutating `grade.picture` through `Workspace.commitGrade(...)` so it enters `EditHistory`.
  - Wire `ViewerOverlayMenu` and `ViewerOverlayLegend` into `WorkspaceView.previewCanvas`.
  - Read `NSScreen.maximumExtendedDynamicRangeColorComponentValue` on screen/window change (`NSWindow.didChangeScreenNotification`) and pass `displayEDRHeadroom` into `ScopeConfiguration`.
- **`Sources/LuttyCore/Shortcuts.swift` & `Sources/LuttyApp/ShortcutRouter.swift`**:
  - Register `toggleScopes`, `cycleScope`, `popOutScopes`, `pinScopeReference`, `toggleZebras`, `toggleFalseColor`. Ensure backward-compatible conflict avoidance in `ShortcutProfile.init(from:)` (same pattern as `.importMedia` and `.workflowsTab`).
- **`Sources/LuttyApp/LuttySettings.swift` & `LuttySettingsPanel.swift`**:
  - Persist scope defaults in `StoredSettings` and expose them in Settings › Tools.
- **`Sources/LuttyCore/TutorialGuide.swift`**:
  - Add `"scopes-exposure"` guided tutorial.

### Pipeline placement

```
Source Frame (4K / RAW / S-Log3)
   │
   ▼
GradeEngine: Input → Auto → Picture → Scene Rendering → Style Layers → Crop
   │
   ├── [Tap: Scene Light (optional, before Scene Rendering)] ─────────┐
   ├── [Tap: Pre-Text (default)] ─────────────────────────────────────┤
   ▼                                                                  ▼
Text Overlays                                            Analysis Proxy (≤960×540 rgba16Float)
   │                                                                  │
   ├── [Tap: Post-Text (optional)] ───────────────────────────────────┤
   ▼                                                                  ▼
Viewer Overlays (False Colour / Zebras / Sample Matte)     ScopeEngine Metal Compute
   │                                                       (Accumulate → Resolve + Ref Ghost)
   ▼                                                                  │
Viewport Fit / Zoom / EDR CAMetalLayer Drawable                       ▼
                                                           ScopesStripView / ScopePanelWindow
```

Notice that `VideoExport.swift`, `ProductionExport.swift`, and `FrameCapture.swift` stop at Text Overlays and never touch Viewer Overlays or `ScopeEngine`.

### Concurrency and 4K performance budget

- **Zero playback stalls:** Viewer rendering uses `frameSlots = DispatchSemaphore(value: 2)`. Scope computation uses its own atomic `scopeBusy` flag (not holding `frameSlots`) and commits on a separate command buffer on `Renderer.queue` *after* the drawable's `present` command buffer is committed. If the GPU is busy, the scope pass for that frame is dropped cleanly; the last completed trace stays on screen until the next available slot.
- **4K (3840×2160) per-frame budget on Apple Silicon (M1 baseline):**

| Stage | Resolution / Size | Target Time (M1) | Target Time (M3/M4) | VRAM |
| --- | --- | --- | --- | --- |
| Core Image downscale into analysis proxy (`rgba16Float`) | 3840×2160 → 960×540 | 0.25 ms | 0.12 ms | 4.1 MB (×2 ring = 8.2 MB) |
| Unified compute scatter (1 active scope + metrics) | 518,400 pixels | 0.45–0.75 ms | 0.20–0.35 ms | 1.6 MB atomic buffers |
| Unified compute scatter (4-up pop-out: all 4 scopes) | 518,400 pixels | 1.20–1.55 ms | 0.55–0.75 ms | 2.4 MB atomic buffers |
| Log-density resolve + Reference ghost composite | 512×256 / 256×256 | 0.15 ms | 0.08 ms | 1.0 MB trace textures |
| False Colour / Zebra viewer overlay (`CIColorKernel` fused into viewer pass) | Viewport size | 0.20 ms | 0.10 ms | 0 MB (fused in CI DAG) |
| **Total (1-up docked, 4K)** | | **~1.15 ms** | **~0.55 ms** | **~10.8 MB** |
| **Total (4-up pop-out, 4K)** | | **~1.90 ms** | **~0.95 ms** | **~11.6 MB** |

At 60 fps (16.67 ms frame budget), 1-up scopes consume ~7% of a frame on base M1 and < 4% on M3/M4; 4-up stays under 12% of a frame. On Intel Macs or under thermal throttling, adaptive proxy scaling (`640×360` at 15 Hz) keeps GPU cost under 2.0 ms.

## CLI contract

Consistent with `CLI.md` (`{ "version": 1, "ok": true, "result": ... }`, exit codes `0/1/2/3`):

- **`lutty-cli scopes analyze <media> [--time <seconds>] [--scale ire|nits1000|nits4000|stops] [--tap pre-text|post-text|scene-light] [--with-grade <workspace-or-recipe>]`**
  Returns structured numeric QC metrics for the rendered frame:
  ```json
  {
    "version": 1,
    "ok": true,
    "result": {
      "media": "/abs/path/SLog3-Cine-MovingChart.mp4",
      "time": 1.0,
      "scale": "ire",
      "tap": "pre-text",
      "colorSpace": "rec709",
      "luma": { "min": 2.1, "p01": 4.8, "p50": 42.3, "p99": 94.6, "max": 98.9, "mean": 44.1 },
      "channels": {
        "red": { "min": 1.9, "p50": 45.2, "max": 99.1 },
        "green": { "min": 2.1, "p50": 42.0, "max": 98.4 },
        "blue": { "min": 2.4, "p50": 39.8, "max": 97.2 }
      },
      "clippedHighPercent": 0.14,
      "crushedLowPercent": 0.0,
      "outOfGamutPercent": 0.0,
      "peakNits": null,
      "skinSectorMeanHueOffsetDegrees": -1.8
    }
  }
  ```
- **`lutty-cli scopes render <media> --kind waveform|parade|vectorscope|histogram --output <path.png> [--time <seconds>] [--scale ...] [--size 512x256] [--reference <other-media>]`**
  Renders the GPU scope trace with graticule to a PNG file and returns `{ "output": "...", "width": 512, "height": 256, "metrics": { ... } }`.
- **`lutty-cli ui action`** additions:
  - `scopes.show`, `scopes.hide`, `scopes.set-kind <waveform|parade|vectorscope|histogram>`, `scopes.set-scale <ire|nits1000|nits4000|stops>`, `scopes.pin`, `scopes.unpin`, `scopes.pop-out`, `scopes.dock`, `scopes.pin-reference`, `scopes.clear-reference`
  - `viewer.overlay <off|false-color|zebras|clip-warning>`
- **`lutty-cli view layout`** includes `scopesVisible`, `scopesPoppedOut`, `scopeKind`, `viewerOverlay` fields for automated UI layout checks.

## Verification

### Unit and integration tests (`Tests/LuttyCoreTests/ScopesTests.swift`)

1. **BT.709 color-bar target accuracy:** Generate synthetic 75% and 100% SMPTE RP 219 / BT.709 colour bars (`R, Yl, G, Cy, B, Mg`) as `CIImage`, run `ScopeEngine.analyze` and `ScopeEngine.renderTraceImage(.vectorscope)`. Assert peak cluster centers land within **±0.5° angle** and **±0.5% radius** of exact ITU-R BT.709 theoretical coordinates, and skin-tone test patch `(R'=0.76, G'=0.56, B'=0.45)` lands at 126.57° within ±0.5°. Generate a separate chroma vector at exactly 123° for the skin-line check. A 73% wedge must display the specified light grey.
2. **Waveform & Parade linearity:** Generate horizontal 0–100% ramp and `-5%` / `+109%` out-of-range test strips in `rgba16Float`. Assert luma waveform bin accuracy within **±0.4% IRE** (1 bin on 256-row grid) and verify sub-black (`-0.04`) and super-white (`1.06`) remain plotted inside the headroom margins rather than clamping to 0/100%.
3. **HDR Nits & Scene Stops accuracy:** Feed linear `1.0` (203 nits diffuse white) and `0.18` (0 EV middle grey) float frames. Assert `nits1000` places `1.0` at `203 ± 1 nits` and `stops` places `0.18` at `0.00 ± 0.02 EV` and `0.72` at `+2.00 ± 0.02 EV`.
4. **Real bundled media fixtures:** Run `ScopeEngine.analyze` on `Samples/Media/SLog3-Cine-MovingChart.mp4`, `Samples/Media/Sony-a7IV.ARW`, and `Samples/Extra/Lavender-SLog3-Cine-Derived.mp4` with default grade vs `+2.0 EV` exposure; verify `luma.p50` increases monotonically and `clippedHighPercent` increases as expected.
5. **False Colour & Zebra boundary tests:** Evaluate `FalseColorKernel` and `ZebraKernel` on a 0–100% step wedge; verify exact band transitions and confirm `VideoExport` / `FrameCapture` outputs are bit-identical regardless of `viewerOverlayMode`.
6. **Vectorscope neutral balance round-trip:** Feed a warm-tinted grey patch, compute `ScopeBalanceSuggestion`, apply to `PictureAdjustments.warmth`, re-analyze, and assert residual chroma magnitude drops by **≥ 70%**.
7. **4K GPU performance benchmark:** Measure 60 consecutive dispatches of `ScopeEngine` on a 3840×2160 `rgba16Float` image on Apple Silicon; assert median GPU execution time **< 2.0 ms** (1-up) and **< 2.5 ms** (4-up), with **0** dropped frames during a 5-second 4K playback soak test.
8. **UI & layout checks:** Run `lutty-cli ui action scopes.show`, `scopes.set-kind vectorscope`, `viewer.overlay false-color`, verify `view layout` reports valid non-zero canvas/filmstrip bounds without clipping, and capture `ui screenshot` fixtures for Picture (collapsed, expanded, false colour) and Pop-Out 2-up. Verify `"scopes-exposure"` tutorial anchors resolve cleanly.

## Stages

1. **Stage 1 — Core GPU `ScopeEngine` + CLI QC (`LuttyCore`, `LuttyCLI`):** Add `Scopes.swift`, `ScopeShaders.swift` (Waveform, Parade, Vectorscope, Histogram MSL compute + resolve), HDR/Stops math, `lutty-cli scopes analyze|render`, and synthetic + `Samples/` unit tests.
2. **Stage 2 — Docked Inspector Scopes Strip + Viewer Tap (`LuttyApp`):** Tap `gradedContent` in `Viewer.swift` with non-blocking GPU dispatch, add collapsible `ScopesStripView` to `PicturePanel` and `StylesPanel`, add scope picker, scale selector, Pin toggle, shortcuts, and `ui action` support.
3. **Stage 3 — False Colour & Zebra Viewer Overlays (`LuttyCore`, `LuttyApp`):** Add `ViewerOverlays.swift` kernels, `ViewerOverlayMenu` + legend in `previewCanvas`, Settings › Tools thresholds, export-exclusion tests, and CLI `viewer.overlay`.
4. **Stage 4 — Interactive Grading: Hover Probe, Vectorscope Sampling, Reference Pin & Auto Markers (`LuttyCore`, `LuttyApp`):** Wire `CanvasView` hover tracking → scope crosshairs, Vectorscope click-to-sample + transient viewer matte + undoable Neutralize/Skin-Align transaction, frozen Reference trace for shot matching, Auto target ticks, and pop-out `ScopePanelWindow` (1-up/2-up/4-up) plus Help tutorial.

## Risks and open questions

- **Green-magenta tint for Vectorscope Neutralize:** `PictureAdjustments` currently has `warmth` (blue–amber axis) without a separate green–magenta `tint` slider. Neutralize can correct the blue–amber component immediately via `warmth` (and display a note when a green–magenta residual remains), or wait for a `tint` slider in `PictureAdjustments` if one lands on the colour spine. Plan Stage 4 to support `warmth` immediately and automatically extend to `tint` if present.
- **Pop-out window & `CAMetalLayer` EDR across mixed displays:** If the main viewer sits on a MacBook Pro XDR screen (EDR 1.6×) and the pop-out scope panel is dragged onto an external SDR monitor, the EDR headroom line on the scope should reflect the **viewer's** screen (the display the user is judging the image on), not the secondary scope monitor. `ScopePanelWindow` must read `displayEDRHeadroom` from the main viewer's `NSWindow.screen`.
- **Scene-light tap with third-party creative LUTs:** When `tap == .sceneLight` on a clip with a technical LUT (`technicalLook`) instead of Lutty's built-in `SceneRendering`, the pre-LUT image is camera log, not linear light. In that case, decode camera log (`SonyColor.decode` / Apple Log inverse) before computing `EV` stops, or disable `Stops (EV)` when an unknown custom `.cube` LUT handles the log transform.
