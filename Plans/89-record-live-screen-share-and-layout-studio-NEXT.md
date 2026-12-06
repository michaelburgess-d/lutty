# Record Live Screen Share Fixes and Interactive Layout Studio

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) as UX-111–113. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Fix **screen-sharing live preview & compositing** and **preview continuity when Alt/Cmd-Tabbing away from Lutty** (with a clear macOS TCC permission workflow and test protocol), and upgrade the **Record** layout canvas across Capture, Composite, and Stream into an **interactive Layout Studio**: click-select, drag, resize, layer-reorder, rich right-click context menu, custom alpha-cutout visual borders / image & font layers, and a dedicated **Styles** panel.

Owner request, 5 December 2026 (hands-on testing of `v0.8.0`). Builds directly on [plan 82](82-record.md), [plan 80](80-composite-NEXT.md), [plan 83](83-stream-NEXT.md), [RecordStage.swift](../Sources/LuttyApp/Record/RecordStage.swift), [RecordWorkspace.swift](../Sources/LuttyApp/Record/RecordWorkspace.swift), [RecordScreenSharingPicker.swift](../Sources/LuttyApp/Record/RecordScreenSharingPicker.swift) and [CompositeLayout.swift](../Sources/LuttyCore/Composite/CompositeLayout.swift).

---

## Why

Hands-on testing of Record (`Capture`) revealed two immediate blockers and one major studio workflow need:

1. **Screen sharing does not composite live into the app.** Today `RecordLayoutPreview.slotView(_:)` ([RecordStage.swift:180-206](../Sources/LuttyApp/Record/RecordStage.swift#L180-L206)) only attaches live frames when `slot.isCamera` (`RecordCameraPreviewView`). Selecting a display, window, application, or `SCContentSharingPicker` target draws only a static grey placeholder box with a symbol and label — the chosen screen/app/window is never composited live inside the layout preview!
2. **Alt/Cmd-Tabbing away stops the camera and preview.** `RecordWorkspace.swift:336-339, 1236-1255, 1334` gates `refreshMonitors()` behind `appActive` (`NSApplication.didResignActiveNotification`). Switching to another app (to arrange a demo window, test dual-monitor presenting, or position slides while watching Lutty’s preview) immediately shuts off the camera preview and mic meter, and TCC Screen Recording permission quirks need an explicit verification flow during testing.
3. **Layouts are read-only templates today.** Users need direct manipulation right on the Record canvas — clicking parts to select, dragging and resizing them cleanly, right-clicking for rich layout/layer/appearance actions (bring forward/send back, quick resizes, shape switching, visual styles), dropping in custom images & fonts (for example, a circular PNG border with a transparent alpha circle around the presenter camera), and picking/saving reusable looks from a **Styles** panel.

---

## Experience

### Part A — Live Screen Sharing & Background Continuity (Bugfixes & TCC Flow)

1. **Live Screen Share Preview inside Layout Slots (`RecordScreenPreview`):**
   - Whenever `Screen` is set to Display, Window, Application, or `Choose Screen…` (`SCContentSharingPicker`), Lutty runs a lightweight preview `SCStream` alongside `RecordCameraPreview` and renders the live screen frames directly inside the screen/focus slot of `RecordLayoutPreview` (clipped to its rectangle, rounded rectangle, circle, or custom shape, with visual border applied live!).
   - When the user picks an Application or Window (`NSRunningApplication` / `SCWindow`), or completes `SCContentSharingPicker`, the screen slot transitions within `< 300 ms` from `"Connecting screen preview…"` to live frames; excluded Lutty windows stay hidden on display shares so there is no infinity mirror.
   - Moving into `countdown` / `recording` cleanly hands off preview streams via `releaseMonitors()` so recording writers take exclusive/smooth ownership without starving capture.
2. **Keep Camera, Mic Meter & Screen Preview Alive Across App Switches:**
   - Remove the `appActive` shutoff from `refreshMonitors()` ([RecordWorkspace.swift:1334](../Sources/LuttyApp/Record/RecordWorkspace.swift#L1334)).
   - As long as `stageVisible && phase == .idle && windowVisible` (Lutty’s Record window is open and visible on screen or a secondary display), switching focus via `⌘Tab` to Xcode, Safari, Keynote, or Terminal keeps the live camera, screen preview, and mic meter running smoothly!
   - Preview pauses *only* when the window is minimised/fully covered (`window.occlusionState` has no `.visible`), the user switches away from Record, the user clicks an optional compact **Pause Preview** control, or `releaseMonitors()` runs to start recording.
   - Surface a subtle status pill on the stage if `NSWindow.occlusionState` genuinely suspends preview on a minimized window, never silently blacking out while visible.
3. **macOS Permissions (TCC) Testing & Onboarding Clarity:**
   - In Record › Permissions / Sources, show exact per-permission status chips (`Camera`, `Microphone`, `Screen Recording`) with one-click actions: **Allow…** (prompts if `.notDetermined`), **Open System Settings** (deep-links to `Privacy_ScreenCapture` / `Privacy_Camera` / `Privacy_Microphone`), and **Restart Lutty to Apply** notice when macOS grants Screen Recording permission mid-session (since TCC often requires process relaunch for new `SCShareableContent` / `SCStream` entitlements).
   - Provide an explicit testing script/runbook (`Scripts/record-tcc-check.sh` + `OPEN_ISSUES.md` protocol) covering permission verification on first launch, Display/Window/App share validation, and Cmd-Tab multi-app continuity checks. Note: Developer ID signing (tracked in [README.md](README.md#owner-decisions)) avoids macOS invalidating Screen Recording TCC approvals across new app builds.

### Part B — Interactive Layout Studio, Custom Visual Borders & Styles Panel

> **Scope update (5 December 2026):** Extends [plan 80](80-composite-NEXT.md)’s Scope guard while preserving its fast scene-and-layout backbone: Composite remains scene/layout-based (no keyframe motion-graphics timeline), **and** every layout part in Capture, Composite, and Stream becomes directly editable on the shared canvas with custom assets and per-part visual styles.

1. **Direct Canvas Manipulation (`RecordLayoutEditorCanvas`):**
   - **Click-select any part** (Camera, Screen/Focus, Secondary Content, Background, Title/Text Area, Custom Image Layer).
   - **Drag to reposition** with smart magnetic snap guides (`0.25`, `0.5` centre lines, rule of thirds, `16 px` / `32 px` safe margins, sibling slot edges & centres, toggled temporarily with `⌘`).
   - **8-point resize handles** on corners and edges (`⇧` locks aspect ratio, `⌥` scales symmetrically around centre, double-clicking a rounded corner handle adjusts corner radius directly!).
   - **`Tab` / `⇧Tab`** cycles parts; arrow keys nudge `1 px` (`⇧+Arrow` nudges `10 px`); **Lock / Unlock** badge stops accidental drags on fixed backgrounds.
   - Changes edit the active layout (`CustomLayout` instance on the session/scene) live and can be saved as a new named layout or applied across all scenes using that layout.
2. **Powerful Right-Click Context Menu on Every Part:**
   Right-clicking any slot or custom layer opens a rich studio menu:
   - **Quick Resize & Snap ›** `Fill Canvas`, `Fit Inside Canvas`, `Half Left`, `Half Right`, `Top Half`, `Bottom Half`, `Left 1/3`, `Right 2/3`, `Quarter Corner (TL / TR / BL / BR)`, `PiP Small / Medium / Large (TL / TR / BL / BR)`, `Centre Horizontally`, `Centre Vertically`, `Match Source Aspect`, `Reset Part to Template`.
   - **Change Shape ›** `Rectangle`, `Rounded (Small 4% · Medium 8% · Large 16%)`, `Circle`, `Oval / Ellipse`, `Squircle`, `Capsule / Pill`, `Match Source Circle (1:1)`, `Clear Shape`.
   - **Layer Order ›** `Bring to Front`, `Bring Forward`, `Send Backward`, `Send to Back`.
   - **Visual Border & Effects ›** `Set Visual Border Image…`, `Clear Visual Border`, `Solid Border Colour & Width…`, `Soft Shadow (Off / Subtle / Medium / Deep)`, `Glass / Card Backdrop`.
   - **Framing & Source ›** `Fill Slot (Crop)` / `Fit Whole Source`, `Flip Horizontal (Mirror)`, `Assign Source ›`, `Zoom to Focus Region…`.
   - **Style ›** Submenu applying any saved/built-in Part Style (`Apply Style › …`), `Copy Part Style`, `Paste Part Style`, `Save Selection as Style…`.
   - **Manage:** `Duplicate Part`, `Lock Position`, `Hide Part`, `Delete Custom Part` (for added image/text areas).
3. **Custom Images, Fonts & Alpha-Cutout Visual Borders:**
   - **Visual Borders (Alpha-Hole Image Frames):** Attach any transparent PNG/HEIC/WebP/SVG frame asset to a slot (for instance, a circular PNG decorative ring, webcam bezel, neon glow ring, or branded badge with a transparent alpha cutout in the middle!). Lutty renders the clipped slot content cleanly behind the border graphic, auto-fits the graphic tightly to the slot bounds with optional **Border Inset / Outset (`-20%…+20%`)**, **Scale**, and **Opacity/Tint**, so presenter circles and PiP boxes look studio-finished in Capture preview, Composite export, and Stream.
   - **Added Image & Graphic Layers:** `+ Add Image / Overlay` (or drag-and-drop PNG/SVG/JPEG onto canvas) adds logos, corner bugs, frames, lower-third plates, or custom backgrounds anywhere in the Z-order stack.
   - **Added Text & Custom Font Areas:** `+ Add Text Area` adds styled labels, speaker badges, episode numbers, or live tokens (`{date}`, `{camera}`, `{title}`) reusing `TextOverlay` font rendering — supporting any macOS system font or user-imported `.ttf`/`.otf` font files in Lutty’s font manager, with background pill/card styling and padding.
   - Portable asset storage copies/links imported border & font assets neatly alongside saved custom layouts (`~/Library/Application Support/Lutty/Layouts/Assets/` and session exports) so custom layouts survive moving projects.
4. **Dedicated "Styles" Inspector Section (`Record › Styles`):**
   - Mounted cleanly as a collapsible `LuttyDisclosure` section in [RecordPanel.swift](../Sources/LuttyApp/Record/RecordPanel.swift) (following Plan 57 rules!) alongside Sources, Layout, and Audio.
   - **Built-in Curated Part Styles & Border Library:** Ships ready-made looks + starter vector/PNG circular & rounded alpha borders (*Minimal Dark Hairline*, *Soft Studio Elevation*, *Broadcast Accent Ring*, *Gradient Glow Ring*, *Rounded Frosted Card*, *Pill Callout*).
   - **Per-Part Styling Controls (for selected slot/layer):** Shape picker, Corner Radius slider, Fill/Fit, Mirror, Opacity, Solid Stroke colour/width, Shadow preset, Visual Border picker (`None` / Built-in / `Choose Image…` + Inset/Scale sliders), Font & Text backdrop controls (when text selected).
   - **Save & Apply:** One click applies a style to the selected part, **Copy/Paste Style** transfers styling between slots, and **Save Style Preset…** stores user styles locally for instant reuse across Capture, Composite, and Stream.

```text
+-------------------------------------------------------------------+
| [Add Image] [Add Text] [Styles]   Snap: On   Selected: Camera    |
|  ┌─────────────────────────────────────────────────────────────┐  |
|  │              ╭─ Screen / Focus Slot ─╮                     │  |
|  │              │  LIVE App / Window    │   ┌──────────────┐   │  |
|  │    ( 📷 )    │  composited in app    │   │ Quick Resize │   │  |
|  │   Circular   └───────────────────────┘   │ Change Shape │   │  |
|  │   Alpha PNG  (click/drag + 8 handles)    │ Bring Front  │   │  |
|  │   Border!                                │ Send Back    │   │  |
|  │                                          │ Visual Border│   │  |
|  └──────────────────────────────────────────│ Apply Style ▸│   │  |
|                                             └──────────────┘   |
+-------------------------------------------------------------------+
```

---

## Design

### Capture & Preview Core (`Sources/LuttyApp/Record/` & `Sources/LuttyCore/Record/`)

1. **`RecordScreenPreview`:**
   - Wraps `SCStream` configured with `SCStreamConfiguration` (`showsCursor: true`, capped preview pixel dimensions matching slot render scale up to `1920×1080`, `minimumFrameInterval = CMTime(value: 1, timescale: 30)`, `queueDepth = 3`, `pixelFormat = kCVPixelFormatType_32BGRA`).
   - Resolves `SCContentFilter` identically to `RecordScreenCaptureAdapter` (`pickerScreenFilter`, `.display`, `.window`, `.application` with Lutty’s own windows automatically excluded for display shares!).
   - Streams decoded `CVPixelBuffer`s (wrapped cleanly for Metal/CIImage or `CALayer.contents = ioSurface`) at zero extra copy cost into `RecordLayoutPreview` so Capture setup, Composite canvas, and Stream share one screen feed path.
2. **Lifecycle decoupling (`RecordWorkspace`):**
   - `refreshMonitors()` requires `stageVisible && phase == .idle && windowVisible && section.usesLivePreview`, deliberately removing `appActive` so switching focus (`⌘Tab`) keeps both camera and screen previews running.
   - `RecordScreenSelection` + `pickerScreenFilter` change debouncing cleanly swaps or tears down preview `SCStream` on a dedicated serial actor/queue without blocking the main thread, and `releaseMonitors()` awaits full `stopCapture()` before starting a recording session.

### Extended `CompositeLayout` Schema (`Sources/LuttyCore/Composite/CompositeLayout.swift`)

Keep full backwards compatibility with `CompositeLayout` v2 (`LayoutPreset` built-ins still decode unchanged) via additive optional fields:

- **On `CompositeSlot`:**
  - `zIndex: Int?` (explicit draw order; defaults to declaration index when nil)
  - `fitMode: CompositeFitMode?` (`.fill` | `.fit`)
  - `shape` extended with `.squircle`, `.ellipse`, `.pill` alongside existing `.rectangle`, `.rounded(cornerFraction:)`, `.circle`
  - `visualBorder: VisualBorderSpec?` (`assetID`, `relativePath`, `insetFraction`, `scale`, `opacity`, `tintHex`)
  - `styleID: String?` (links to applied `RecordPartStyle` preset)
  - `locked: Bool?`, `hidden: Bool?`
- **New `CompositeOverlayPart` array (`customParts: [CompositeOverlayPart]?` on `CompositeLayout`):**
  - Supports standalone `.image` layers (custom logo/border/frame file reference) and `.text` layers (text/tokens, custom font family/postscript name + optional imported font asset ref, weight, size, colour, pill/card background, shadow) sharing the exact same `CompositeRect`, `zIndex`, `shape`, right-click menu, and drag/resize UX!
- **`RecordLayoutStyle` catalog (`Sources/LuttyCore/Composite/RecordLayoutStyle.swift`):**
  - Pure `Codable`, `Sendable` definition of reusable part styles and starter alpha-cutout borders, persisted alongside user layouts (`LibraryStore` / `RecordPreferences`).
- **One Renderer Rule (Preview = Export = Stream):**
  - Core Image / Metal compositing path in `CompositeRenderer` draws slots & `customParts` sorted by `(zIndex, arrayIndex)`: draws content clipped to `CompositeSlotShape`, draws optional drop shadow beneath, draws solid border stroke and/or `visualBorder` PNG/SVG image aligned accurately around/over the slot rect. Both `RecordLayoutPreview` (live setup & interactive editor), `CompositeRenderer` (export), and Stream render through matching geometry & visual styling.

---

## Implementation

### New files

- `Sources/LuttyApp/Record/RecordScreenPreview.swift` — Live preview `SCStream` manager + low-overhead `IOSurface`/`MTLView`/`CALayer` preview renderer for Display, Window, App, and `SCContentSharingPicker`.
- `Sources/LuttyCore/Composite/RecordLayoutStyle.swift` — `RecordPartStyle`, `VisualBorderSpec`, `CompositeOverlayPart`, built-in starter Styles & starter SVG/PNG alpha-cutout frame generators, and user style persistence.
- `Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift` — Interactive direct-manipulation overlay (selection handles, smart snap guides, arrow-key nudge, drag-and-drop image layers, right-click studio context menu).
- `Sources/LuttyApp/Record/RecordStylesSection.swift` — `Record › Styles` inspector disclosure, Visual Border picker, alpha-cutout border framing controls, and font/overlay controls.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyApp/Record/RecordWorkspace.swift` | Decouple `refreshMonitors()` from `appActive` so `⌘Tab` keeps live preview running; own `RecordScreenPreview` alongside `RecordCameraPreview`; manage editable layout state, undo stack, part styles, custom parts, and imported border/font assets. |
| `Sources/LuttyApp/Record/RecordStage.swift` | Mount live `RecordScreenPreview` frames inside screen/focus slots; host `RecordLayoutEditorCanvas` on Capture / Composite / Stream canvases; add optional pause preview toggle and TCC permission status banner. |
| `Sources/LuttyApp/Record/RecordPanel.swift` | Add collapsible **Styles** & **Layout Parts** inspector sections (Plan 57 compliant), `+ Image` / `+ Text` / `+ Visual Border` actions, and clear Screen Recording TCC restart guidance. |
| `Sources/LuttyCore/Composite/CompositeLayout.swift` | Add `zIndex`, `.squircle`/`.ellipse`/`.pill` shapes, `VisualBorderSpec`, `CompositeOverlayPart`, `styleID`, Z-order helpers, quick-resize rect helpers (`fill`, `halfLeft`, `thirds`, `pip`, etc.), and lossless validation. |
| `Sources/LuttyCore/Composite/CompositeRenderer.swift` *(Plan 80)* | Composite `visualBorder` alpha-cutout image frames and `customParts` in Z-order identically for export and Stream. |
| `Sources/LuttyCore/Record/RecordScreenCaptureAdapter.swift` | Expose unified `SCContentFilter` construction shared cleanly between preview (`RecordScreenPreview`) and writer recording. |
| `Sources/LuttyCLI/Contract.swift`, `UIActions.swift` | Add `record screen-preview` status diagnostics and `composite layout` slot/order/border/style commands for headless verification & parity. |

---

## CLI contract

```sh
lutty-cli composite layouts
lutty-cli composite layout inspect LAYOUT.json
lutty-cli composite layout slot set LAYOUT.json camera --shape circle --z-index 20 --border-image /path/circle-ring.png --rect 0.04,0.04,0.22,0.22
lutty-cli composite layout style list
lutty-cli composite layout style apply LAYOUT.json camera studio-ring
lutty-cli --workspace "$session" ui action record.bring-to-front
```

---

## Verification

- **Unit tests (`CompositeLayoutStudioTests`, `.timeLimit`):**
  - Existing v2 `CompositeLayout` JSON fixtures decode identically with default Z-order (`0, 1, 2…`) and zero regressions.
  - Z-order mutations (`bringToFront`, `bringForward`, `sendBackward`, `sendToBack`), quick-resize geometry presets (`halfLeft`, `leftThird`, `pipBottomRight`), and aspect-preserving handle drag math produce valid normalized `CompositeRect`s across 16:9, 9:16, and 1:1.
  - **Alpha-cutout visual border pixel test (generated 128×128 fixture):** Place a bright-green square source inside a circular slot overlaid with a synthetic red-ring PNG containing a transparent centre alpha hole (`alpha = 0` inside radius 40%): rendered composite shows red ring pixels on the border and pure green live source pixels through the alpha cutout!
- **Record live preview & continuity tests (`RecordWorkspaceTests`, `.timeLimit`):**
  - Mocked `appActive = false` with `windowVisible = true` keeps both `cameraPreview` and `screenPreview` running; setting `windowVisible = false` or switching off Record stops both cleanly; `releaseMonitors()` stops both synchronously before recording starts.
  - Mocked `RecordScreenSelection` transitions (`.none` → `.display` → `.window` → `.application` → `.picker`) build valid `SCContentFilter` inputs and transition state without leaks.
- **Hardware / macOS TCC verification runbook (`Scripts/` / `OPEN_ISSUES.md`):**
  - Grant Screen Recording, Camera, and Microphone permissions cleanly in System Settings, launch `Lutty.app`, verify **Display**, **Single Window**, **Application**, and **Choose Screen…** all render live video inside `RecordLayoutPreview` within 1 second, press `⌘Tab` to another app and confirm camera + screen preview stay live in Lutty’s window, then record a 5-second take and inspect `camera.mov` + `screen.mov`.
- **CLI parity:** `Scripts/build.sh all`, `Scripts/test.sh fast`, `Scripts/test_cli.py`, and `ui screenshot --page record` pass.

---

## Stages

1. **Live Screen Share Preview, Background Continuity & TCC UX (Urgent Fix — Item #4):** `RecordScreenPreview` live `SCStream` into `RecordLayoutPreview`, remove `appActive` shutoff in `RecordWorkspace.refreshMonitors()`, permission/relaunch banner + live TCC test protocol.
2. **Interactive Layout Canvas & Rich Right-Click Menu:** `CompositeLayout` Z-order & extended shapes, `RecordLayoutEditorCanvas` (click-select, drag, 8-point resize, snap guides, nudge), and complete Right-Click menu (quick resizes, shapes, bring forward/send back, lock/hide).
3. **Custom Alpha Visual Borders, Image/Text Layers & Styles Panel:** `VisualBorderSpec` & `CompositeOverlayPart` rendering in preview and Core Image compositor, custom image & font picker/import, starter border assets, `Record › Styles` inspector panel, save/apply/copy-paste styles, Undo, Automation, and CLI parity.

Size: **L** (Stage 1 alone is **S–M** and ships independently).

---

## Not in scope

- Keyframed per-frame motion-graphics animation or arbitrary nested pre-comps (layout switches between scenes in [plan 80](80-composite-NEXT.md) cover timeline changes cleanly).
- Bundling third-party copyrighted border packs or commercial fonts (Lutty ships clean MIT/original geometric borders and lets users import their own PNG/SVG borders and installed/local fonts).

---

## Risks and open questions

1. **Ad-hoc code signing vs TCC Screen Recording persistence:** With `LUTTY_CODESIGN_IDENTITY="-"` (ad hoc signing), each new build of `Lutty.app` can force macOS TCC to invalidate Screen Recording approval or require re-ticking Lutty in *System Settings › Privacy & Security › Screen & System Audio Recording* + relaunch. Using a consistent Developer ID certificate ([README.md](README.md#owner-decisions)) resolves this permanently.
2. **`SCContentSharingPicker` window preview handoff:** On macOS 14/15/26, `SCContentFilter` obtained from `SCContentSharingPicker` can be attached cleanly to `SCStream` for preview and later handed to a new recording `SCStream` *only* if the preview stream stops cleanly before or reuses the same filter without double-locking virtual-window capture; test explicitly across Display, Window, and App targets on real macOS hardware.
3. **High-DPI 5K/6K Studio Display preview CPU/GPU load:** Downsample preview `SCStreamConfiguration` dynamically to the slot’s actual on-screen pixel dimensions (`≤ 1920×1080` at 30 fps) during Setup/Composite while keeping full requested resolution (`screenFullRetina` / native) exclusively when recording to disk.
4. **Coordinate alignment with Workstream D2:** Because Stage 1–3 touch `RecordWorkspace`, `RecordStage`, and `CompositeLayout`, sequence cleanly onto `Plans/80-composite-NEXT.md` / `82-record.md` so live Capture fixes land first without duplicating compositor code.
