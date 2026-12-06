# Instagram Safe-Zone Guides

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [69](69-picture-tab-UI-NEXT.md) as UX-117. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns. `Picture › Viewer` is retired. The safe-zone guide is one global view setting, default Off, shown as the same control in Picture › Crop & Framing › Guides, Text and Export › Framing (O-11, UX-065, UX-117).

Overlay Instagram Reel, Story and profile-grid safe zones on the viewer while cropping, placing text or checking an export. Users see where Instagram places its header, right-hand action buttons, bottom caption/audio bar and profile-grid crop before they export, so titles, watermarks and faces never disappear behind app chrome.

Builds on `CropGuideOverlay` in [CropOverlay.swift](../Sources/LuttyApp/CropOverlay.swift), [PicturePanel.swift](../Sources/LuttyApp/PicturePanel.swift), [PreviewOverlays.swift](../Sources/LuttyApp/PreviewOverlays.swift) and the shared fitting helper from [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md).

## Why

Lutty's existing `Safe Area` guide draws generic 5% and 10% broadcast margins inside the crop editor only. Instagram's mobile UI is strongly asymmetric on 9:16 video and stills:

- The **top bar** covers roughly the top 14% (profile badge, camera/audio controls, progress segments in Stories).
- The **right column** on Reels covers roughly the rightmost 15% of the lower half (like, comment, share, remix and audio disc buttons).
- The **bottom bar** covers roughly the bottom 20–24% on Reels (handle, caption lines, audio marquee, navigation bar) and ~18–20% on Stories (reply field and send button).
- On a profile grid, a 9:16 Reel thumbnail crops to a centred **3:4** (or legacy 4:5 / 1:1) window, so titles placed near the top or bottom vanish on the grid.

Users also place titles and watermarks on the **Text** tab and inspect framing on the **Export** tab, not only during crop editing. Keeping safe-zone guides locked inside `CropOverlay` leaves them invisible at the exact moments text is dragged into place.

## Experience

### Where it lives

- **Picture › Crop & Framing (`PicturePanel.swift`).** Extends the existing **Overlay Guide** picker with Instagram guides, or pairs it with a compact **Safe-Zone Guide** picker.
- **Text inspector (`TextPanel.swift`) and Export inspector (`ExportPanel.swift`).** A compact **Guide** toggle/menu inside an existing section (never outside a `LuttyDisclosure` section, per plan 57) so users can toggle the active safe-zone overlay while dragging titles or checking an Instagram export preset.
- **View › Safe-Zone Guides menu and Command Palette (`⌘K`).** Lets users cycle or toggle guides from any editing tab without leaving the canvas.
- **Viewer canvas (`Viewer.swift` / `CropOverlay.swift`).** Draws non-interactive, subtle translucent regions and hairline boundaries directly over the delivered picture rect. Never intercepts clicks, drags, crop handles or text overlay selection.
- **No new tab.** Guides are a view-only framing aid.

### Guide presets

```
┌───────────────────────────┐
│▓▓▓▓▓▓▓▓▓ Top UI ▓▓▓▓▓▓▓▓▓▓│  ~14% (Story progress / Reel header)
│                           │
│  ┌─────────────────────┐  │  ← Profile grid 3:4 window (optional dashed frame)
│  │                     │  │
│  │     Safe canvas     │▓▓│  ← Right action column (~15% width, lower ~45% on Reels)
│  │                     │▓▓│
│  └─────────────────────┘▓▓│
│▓▓▓▓▓▓▓▓ Bottom UI ▓▓▓▓▓▓▓▓│  ~22% Reels / ~19% Stories (caption, audio, reply)
└───────────────────────────┘
```

| Guide | Intended aspect | What it draws |
|---|---|---|
| Off | Any | Nothing |
| Instagram Reel | 9:16 (`1080 × 1920`) | Top header band, right-side action stack, bottom caption/audio band, plus a subtle dashed 3:4 centred profile-grid frame |
| Instagram Story | 9:16 (`1080 × 1920`) | Top progress/handle band and bottom reply/send bar, leaving full side-to-side width clear |
| Instagram Grid Crop | 9:16 or 4:5 | Centred 3:4 (current grid) and subtle tick marks for 1:1 square centre, showing what survives on the profile grid |
| Follow Export Preset | Automatic | Shows **Instagram Reel** when `instagram-reel` is active, **Instagram Story** when `instagram-story` is active, **Instagram Grid Crop** on `instagram-feed` / `instagram-portrait`, and nothing for non-Instagram presets |

### Controls

| Control | Placement | Default | States |
|---|---|---|---|
| Safe-Zone Guide | View › Safe-Zone Guides; Picture › Viewer; Text › Overlays; Export › Output Settings | Off | Off, Follow Export Preset, Instagram Reel, Instagram Story, Instagram Grid Crop |
| Show Grid Crop on Reel | Menu / Settings › UI › Layout | On | Toggles the dashed 3:4 centre frame inside the Reel guide |
| Overlay Guide (Crop) | Picture › Crop & Framing (`CropGuideOverlay`) | Rule of Thirds | Keeps existing composition guides (Thirds, Golden, Grid, Diagonal, Crosshair, Broadcast Safe, Off); Safe-Zone Guide can layer cleanly alongside composition lines |

### Behaviour rules

- **Aspect mismatch note.** If the user explicitly chooses **Instagram Reel** or **Instagram Story** on a landscape (16:9) or square (1:1) frame, the guide still renders inside the delivered frame (or the active export preset frame when on Export) with a subtle corner pill (`"9:16 guide on 16:9 crop"`), rather than silently disappearing.
- **View preference only.** Safe-zone guides never burn into exports, Grab Frame or Multi cells, are not undoable, and are not recorded by Automation (matching `CropGuideOverlay` and plan 56's layout preferences).
- **Non-interactive.** Drawn with `.allowsHitTesting(false)` beneath crop handles and text resize handles, and above the graded picture.
- **High contrast on bright and dark footage.** Hairlines draw a thin dark halo beneath a light stroke (same technique as `CropOverlay.Handle.marker`), and masked chrome zones use a low-opacity tinted hatch/veil (~18% opacity) so footage remains readable underneath.
- **Captures.** Excluded from exported media and Grab Frame; visible in `ui screenshot` when active so visual checks can verify alignment.

## Design

### Pure Core geometry (`SafeZoneGuide.swift`)

Keep all zone percentages and rect calculations in `LuttyCore` so unit tests and the CLI can inspect exact pixel coordinates and check text-overlay intersections without AppKit:

```swift
public enum SafeZoneGuide: String, CaseIterable, Codable, Sendable, Identifiable {
    case off
    case followExportPreset = "follow-export-preset"
    case instagramReel = "instagram-reel"
    case instagramStory = "instagram-story"
    case instagramGridCrop = "instagram-grid-crop"
}
```

- `SafeZoneLayout.regions(for:in:exportPreset:showGridCrop:)` takes a normalised or pixel `CGRect` and returns typed `SafeZoneRegion` items:
  - `excludedRects`: labelled chrome rectangles (`.topBar`, `.rightActions`, `.bottomBar`)
  - `safeRect`: the largest unobstructed rectangle for primary text/subjects
  - `gridCropRect`: optional centred 3:4 (and optional 1:1 ticks) crop box inside the frame
- **Text overlap check (optional helper).** `SafeZoneLayout.overlappingRegions(for:in:)` takes a `TextOverlay` bounding box and reports whether a title/caption intersects an excluded Instagram UI zone, allowing a subtle non-blocking warning in the Text inspector (`"Title overlaps Reel bottom bar"`).
- **Exact coordinates.** Use the shared picture fitting helper (plan 57) in `Viewer.swift` and `CropOverlay.swift` so guides align pixel-for-pixel with the active crop rect (during crop editing), the delivered export rect (on Export), or the cropped canvas rect (on Text/Styles/Media).

## Implementation

### New files

- `Sources/LuttyCore/SafeZoneGuide.swift` — `SafeZoneGuide`, `SafeZoneRegion`, `SafeZoneLayout` (zone constants, resolution against export presets, safe-rect calculation, and `TextOverlay` overlap helper).
- `Sources/LuttyApp/SafeZoneOverlayView.swift` — SwiftUI `Canvas` renderer drawing masked chrome zones, hairline labels and dashed 3:4 profile-grid frame with dark/light stroke contrast.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/PreviewLayout.swift` | Add `safeZoneGuide: SafeZoneGuide` and `showReelGridCrop: Bool` to `LayoutPreferences` (default `.off`, `true`), persisted alongside `overlays`. |
| `Sources/LuttyCore/Shortcuts.swift` | Add `.toggleSafeZoneGuide` action (unassigned by default, global editing scope, keywords `"safe zone"`, `"instagram"`, `"reel"`, `"story"`, `"overlay"`). |
| `Sources/LuttyApp/Viewer.swift` | Mount `SafeZoneOverlayView` over the fitted picture frame when `!workspace.cropEditing` and a guide resolves to active. |
| `Sources/LuttyApp/CropOverlay.swift` | Render `SafeZoneOverlayView` clipped to `screen` (the live crop rectangle) while cropping, beneath the crop handles. |
| `Sources/LuttyApp/PicturePanel.swift`, `TextPanel.swift`, `ExportPanel.swift` | Add the compact Safe-Zone Guide picker inside existing sections (`picture.viewer`, `text.overlays`, `export.settings`) and surface any `TextOverlay` overlap warning in `TextPanel`. |
| `Sources/LuttyApp/LuttyApp.swift` | Add **View › Safe-Zone Guides** submenu. |
| `Sources/LuttyCLI/WorkspaceOperation+View.swift` | Expose `safeZoneGuide` in `view layout`, accept `ui action safe-zone-guide --value ...`, and include an overlap report in `text list` when a guide is active. |

## CLI contract

```sh
lutty-cli --workspace "$session" view layout
lutty-cli --workspace "$session" ui action safe-zone-guide --value instagram-reel
lutty-cli --workspace "$session" ui action safe-zone-guide --value off
```

`view layout` includes `"safeZoneGuide": "instagram-reel"` and `"safeZoneActive": true` (plus normalised `safeRect` and `excludedRects` when active). `text list` optionally includes `"safeZoneOverlaps": ["bottomBar"]` when a text overlay enters a masked region of the active guide.

## Verification

- **Unit tests (`SafeZoneGuideTests`, `.timeLimit`).**
  - Verify exact normalised bounds for Reel, Story and Grid Crop on `1080 × 1920`, `1080 × 1350` and `1080 × 1440`.
  - Verify `followExportPreset` maps `instagram-reel`, `instagram-story`, `instagram-feed`, `instagram-portrait` and returns empty for `youtube-1080p` / `high-def-video`.
  - Verify `safeRect` never intersects any `excludedRect`.
  - Verify `TextOverlay` overlap detection for a centred title (no overlap) vs a bottom-anchored caption (hits `.bottomBar`) vs a right-aligned watermark (hits `.rightActions`).
  - Verify `LayoutPreferences` backwards-compatible decoding when `safeZoneGuide` is absent.
- **Export parity check.** Render a 64×114 still and 64×114 one-second clip with `safeZoneGuide = .instagramReel` active; confirm exported pixels and `export frame` pixels are bit-identical to `.off`.
- **CLI scenario.** Set `instagram-reel` via `ui action safe-zone-guide`, verify `view layout` reports it, and confirm Reset UI resets `safeZoneGuide` to `.off`.
- **GUI check.** Build `LuttyApp`; verify alignment during crop drag, zoom/pan, Text overlay dragging, and across dark and bright footage.

## Stages

1. **Core model and viewer/crop overlay.** `SafeZoneGuide.swift`, `SafeZoneOverlayView.swift`, `LayoutPreferences`, `Viewer.swift`, `CropOverlay.swift` and View menu.
2. **Inspector pickers, Text overlap hints and CLI/palette wiring.** Pickers in Picture/Text/Export, `TextPanel` overlap warning, `view layout` / `ui action` and command palette keywords.

Size: **S**.

## Not in scope

- Direct publishing or querying live Instagram layout dimensions from the network (Instagram chrome proportions are local constants that can be updated in `SafeZoneGuide.swift` when Instagram changes its UI).
- Burning guides into exported files.
- TikTok / YouTube Shorts safe zones in stage 1 (the `SafeZoneGuide` enum is designed to accept them later without breaking persistence).

## Risks and open questions

- **Instagram UI drift.** Instagram periodically tweaks caption height and Reel button placement. Keep all margins in one table in `SafeZoneGuide.swift` with clear comments citing the reference phone aspect (`9:16` / `1080 × 1920`) so tuning takes one edit.
- **Visual clutter during crop.** When both Rule of Thirds and Instagram Reel are active, keep the composition lines crisp and the safe-zone tint very light (~15–18%) so the picture stays easy to judge.
