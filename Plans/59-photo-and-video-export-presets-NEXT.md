# Photo and Video Export Split and Photo Export Presets

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [74](74-export-and-batch-UI-NEXT.md) as UX-096–107, 215, 250, 286. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

> **Status (Workstream 3A, Dec 2026):** Stages 1–3 implemented and verified headlessly (Core catalog, DPI/EXIF/GPS privacy, 4 color spaces, 10-bit HDR HEIF, Print auto-orientation, `UserExportPresetStore`, App Photo|Video Export & mixed Batch UI, CLI commands & parity); live GUI checks remain open in [Open issues](../OPEN_ISSUES.md#workstream-3a-photo--video-export-split-and-photo-presets-plan-59).

Split **Export** and **Batch › Export** cleanly into **Photo** and **Video** export views, and dramatically expand **Photo** with a rich, curated library of ready-to-deliver photo presets (Social, Web & Portfolio, Print at 300 DPI, HDR/HEIF, Transparent PNG, and Archival TIFF Masters), plus user-saved presets.

Owner request, 5 December 2026 (hands-on testing of `v0.8.0`). Coordinates directly with [plan 87](87-instagram-presets-and-preflight-NEXT.md) (`instagram-feed`, `instagram-portrait`, `instagram-reel`, `instagram-story`), [ExportPanel.swift](../Sources/LuttyApp/ExportPanel.swift), [BatchPanel.swift](../Sources/LuttyApp/BatchPanel.swift), [CustomExportControls.swift](../Sources/LuttyApp/CustomExportControls.swift), [ProductionExport.swift](../Sources/LuttyCore/ProductionExport.swift), [StillExport.swift](../Sources/LuttyCore/StillExport.swift) and [Rendering.swift](../Sources/LuttyCLI/Rendering.swift).

---

## Why

Today `ExportPanel` ([ExportPanel.swift:5-104](../Sources/LuttyApp/ExportPanel.swift#L5-L104)) mixes still-only presets (`high-def-image`), video-only presets (`youtube-1080p`, `youtube-4k`, `whatsapp-480p`, `high-def-video`), and dual-mode presets inside a single flat list (`ExportTarget`). That creates two everyday problems:

1. **Cluttered mixed grid & disabled video buttons on photos.** While editing a photo, half the Export Presets grid is YouTube / Video Master / 480p video presets; while editing a video, photo options sit alongside video codecs.
2. **Thin photo preset selection.** Photographers only get generic `Instagram Feed`, `Instagram Story`, `WhatsApp`, `Photo Master (16-bit TIFF + JPEG)`, and `Custom` — missing essential one-click Photo presets for **3:4 Instagram Feed** (from Plan 87), **1:1 Square**, **Web 2048 px**, **Portfolio 4K**, **Email ≤ 500 KB**, **Transparent PNG**, **Print 4×6 / 5×7 / 8×10 / A4 at 300 DPI**, **10-bit HDR HEIF**, and **Archival 16-bit TIFF**.

---

## Experience

### Where it lives

- **`Export › Export Presets` (`ExportPanel.swift`):** Adds a crisp top **Photo | Video** mode switcher (`LuttySegments` with `photo` and `film` icons).
  - Auto-follows the active item when switching between a still and a video (unless the user explicitly clicks the other tab to inspect or edit custom presets), eliminating irrelevant presets from cluttering the grid.
  - Shows a subtle active-media compatibility note only if the user manually inspects Video presets while a photo is selected (or vice versa).
- **`Batch › Export` (`BatchPanel.swift`):** Uses the same **Photo** and **Video** split! When a Batch selection contains **both photos and videos**, users can pick a **Photo Preset** for stills and a **Video Preset** for clips (or pick one universal preset such as Instagram / WhatsApp) instead of skipping stills or failing mixed batches.
- **`Output Settings`:** Adapts cleanly to Photo or Video options (JPEG/HEIF/PNG/TIFF format, DPI metadata, Output Sharpening, Color Space, Metadata/GPS privacy toggle on Photos vs Codec/Dynamic Range/Frame Rate/Loudness on Video).

### Curated Photo Export Preset Library

Compact 2-column preset cards inside **Photo** (with subtle category dividers: *Social & Messaging*, *Web & Portfolio*, *Print (300 DPI)*, *Masters & HDR*, *Custom & Saved*):

| Preset ID | UI Title | Category | Dimensions / Sizing | Format & Colour | Key Defaults / Features |
|---|---|---|---|---|---|
| `instagram-feed` | Feed 4:5 | Social | `1080 × 1350` | JPEG q 0.85, 8-bit sRGB | Shared with [plan 87](87-instagram-presets-and-preflight-NEXT.md); optional ≤ 8 MB fit |
| `instagram-portrait` | Feed 3:4 | Social | `1080 × 1440` | JPEG q 0.85, 8-bit sRGB | Native 3:4 Instagram profile grid ([plan 87](87-instagram-presets-and-preflight-NEXT.md)) |
| `instagram-square` | Square 1:1 | Social | `1080 × 1080` | JPEG q 0.85, 8-bit sRGB | Classic 1:1 square post |
| `instagram-story` | Story 9:16 | Social | `1080 × 1920` | JPEG q 0.85, 8-bit sRGB | Vertical 9:16 story still |
| `whatsapp` | WhatsApp | Social | `1600 px` long edge | JPEG q 0.82, 8-bit sRGB | Fast compact messaging |
| `social-wide` | X / Threads / Social | Social | `2048 px` long edge | JPEG q 0.88, 8-bit sRGB | Preserves aspect, strips GPS by default |
| `web-2048` | Web Crisp 2048 | Web | `2048 px` long edge | JPEG q 0.88, 8-bit sRGB | Fast retina-ready blog/gallery stills |
| `web-email` | Web Light / Email | Web | `1280 px` long edge | JPEG ≤ 500 KB (`DeliveryBudget`), sRGB | Guaranteed lightweight attachment |
| `portfolio-4k` | Portfolio 4K | Web | `3840 px` long edge | JPEG q 0.92 or HEIF, Display P3 | Showcase quality, wider gamut |
| `png-alpha` | Transparent PNG | Web | Cropped source (or fit) | 8/16-bit PNG, Display P3/sRGB | Preserves alpha transparency (Smart Masks / stickers / borders) |
| `print-4x6` | Print 4×6 in | Print | `1800 × 1200` (auto landscape/portrait) | JPEG q 0.95 or TIFF, 300 DPI, sRGB / Adobe RGB | Writes exact 300 DPI EXIF/JFIF/TIFF density tags |
| `print-5x7` | Print 5×7 in | Print | `2100 × 1500` (auto rotate) | JPEG q 0.95 or TIFF, 300 DPI | Writes exact 300 DPI metadata |
| `print-8x10` | Print 8×10 in | Print | `3000 × 2400` (auto rotate) | TIFF 8/16-bit or JPEG q 0.95, 300 DPI | Lab-ready high-res print master |
| `print-a4` | Print A4 | Print | `3508 × 2480` (auto rotate) | TIFF / JPEG q 0.95, 300 DPI | ISO A4 300 DPI layout |
| `high-def-image` | Photo Master | Master | Cropped source size | 16-bit TIFF + JPEG copy, P3/sRGB/ProPhoto | Existing Lutty master preset |
| `archival-tiff` | Archival TIFF 16-bit | Master | Cropped source size | Uncompressed / LZW 16-bit TIFF, Display P3 / ProPhoto | Single archival file, full metadata |
| `hdr-heif` | HDR Still (HEIF 10-bit) | Master | Cropped source size | 10-bit HEIF (Display P3 / HDR headroom) | Keeps Apple Photos / HDR still highlights |
| `custom-photo` *(alias `custom`)* | Custom Photo | Custom | User configurable | JPEG / HEIF / PNG / TIFF, DPI, Colour Space, Target Size | Supports **Save Preset…** for custom reuse |

### Video Export Presets (cleanly grouped under **Video**)

Includes existing & Plan 87 Video presets cleanly separated from still-only options:
- `instagram-reel` (**Instagram Reel**, `1080×1920`, SDR H.264 / opt-in HLG HEVC 10-bit, up to 60 fps)
- `instagram-story` (**Instagram Story**, `1080×1920`, ≤ 60 s guidance)
- `instagram-feed` (**Instagram Feed Video**, `1080×1350`)
- `vertical-hd` (**Shorts / TikTok 9:16**, `1080×1920`, up to 60 fps H.264/HEVC)
- `youtube-1080p` (**YouTube 1080p**, `1920×1080`)
- `youtube-4k` (**YouTube 4K**, `3840×2160`)
- `whatsapp` (**WhatsApp**, `1280 px` ≤ 16 MB) & `whatsapp-480p` (**WhatsApp 480p**, `854×480`)
- `high-def-video` (**Video Master**, ProRes 422 / HEVC 10-bit SDR & HLG)
- `custom-video` *(alias `custom`)* (**Custom Video**)

### Auto-orientation on Print & Fixed-Aspect Photo Presets

For Print presets (`4×6`, `5×7`, `8×10`, `A4`), when a photo is vertical (portrait) vs horizontal (landscape), Lutty automatically orients the long edge (`1800×1200` → `1200×1800`) unless overridden in `Framing`, preventing accidental sideways cropping.

### Additional Photo Output Controls

- **DPI / Print Density metadata** (`72`, `150`, `300`, `600` DPI) written cleanly into JPEG (`JFIF` / `kCGImagePropertyDPIWidth`), TIFF, PNG (`pHYs`), and HEIF properties.
- **Metadata Privacy (`Include EXIF/Camera Info`, `Strip Location (GPS)`):** Quick toggle right in Photo `Output Settings` so social/web exports never leak home GPS coordinates unless opted in.
- **Saved User Photo & Video Presets:** A `+ Save Current Settings as Preset…` action saves custom format/dimensions/DPI/colour space/budget setups under a custom name (`~/Library/Application Support/Lutty/ExportPresets.json`) and appears in both **Export**, **Batch**, and CLI.

---

## Design

### Pure Core Registry (`ProductionExport.swift` & `StillExport.swift`)

1. **`ExportMediaKind` (`.photo`, `.video`):** Every `ProductionExport.Preset` declares `supportedKinds: Set<ExportMediaKind>` and `uiSection: ExportMediaKind` (dual presets like `instagram-feed`, `instagram-story`, and `whatsapp` resolve tailored photo vs video defaults cleanly under whichever tab invokes them).
2. **`StillExport` enhancements:**
   - Support writing `dpi: Int?` (`kCGImagePropertyDPIWidth` / `Height`) cleanly into ImageIO properties for JPEG, TIFF, PNG, and HEIF.
   - Support `stripGPSLocation: Bool` cleanly alongside existing metadata preservation.
   - Support 10-bit Display P3 / HDR HEIF encoding (`AVFileType.heic` via `CIContext.writeHEIF10Representation` / ImageIO) on supported Apple silicon codecs.
3. **Zero duplication with Plan 87:** Keep exact preset IDs `instagram-feed`, `instagram-portrait`, `instagram-reel`, `instagram-story` defined once in `ProductionExport.swift` and surface `InstagramPreflight` notices automatically inside the Photo / Video tabs.
4. **Backwards compatibility:** Legacy `--preset custom` maps cleanly to `custom-photo` when exporting a still and `custom-video` when exporting a video; existing Automation workflows & `lastExport` receipts continue decoding unchanged.

---

## Implementation

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/ProductionExport.swift` | Add `ExportMediaKind`, Photo preset definitions (`instagram-square`, `social-wide`, `web-2048`, `web-email`, `portfolio-4k`, `png-alpha`, `print-4x6`, `print-5x7`, `print-8x10`, `print-a4`, `archival-tiff`, `hdr-heif`), `vertical-hd` video preset, auto-orientation print sizing, and user-saved custom preset store. |
| `Sources/LuttyCore/StillExport.swift` | Support `dpi` metadata embedding (`kCGImagePropertyDPIWidth`/`Height`), `stripGPSLocation`, and 10-bit HEIF export path. |
| `Sources/LuttyApp/ExportPanel.swift`, `CustomExportControls.swift` | Split **Export Presets** UI with **Photo \| Video** segmented switcher, category headers in Photo, Photo-specific `Output Settings` (DPI, GPS privacy), and **Save Preset…** popover. |
| `Sources/LuttyApp/BatchPanel.swift`, `WorkspaceExport.swift` | Support selecting Photo vs Video target presets independently on mixed Batch selections + compatibility feedback. |
| `Sources/LuttyCLI/Rendering.swift`, `WorkspaceOperation+Export.swift` | Support `lutty-cli export presets [--kind photo|video|all]` and all new preset IDs + `--dpi` / `--strip-gps` overrides. |

---

## CLI contract

```sh
lutty-cli export presets --kind photo
lutty-cli export presets --kind video
lutty-cli --workspace "$session" export plan out/ --preset print-8x10
lutty-cli --workspace "$session" export run out/ --preset web-email --strip-gps
lutty-cli --workspace "$session" export run out/ --preset hdr-heif
```

`export presets` reports JSON with `id`, `title`, `category`, `mediaKinds` (`["photo"]`, `["video"]`, `["photo","video"]`), `container`, `dpi`, and `dimensions`.

---

## Verification

- **Unit tests (`PhotoExportPresetsTests`, `.timeLimit`):**
  - Verify all new preset IDs resolve uniquely, declare valid dimensions/containers, and preserve all legacy preset IDs + Plan 87 Instagram IDs.
  - Auto-orientation test: `print-4x6` resolves to `1800×1200` on landscape input and `1200×1800` on portrait input under `Keep Framing` / `Crop to Preset`.
  - Metadata & DPI verification on generated 64×48 still: ImageIO properties on exported `print-8x10` read exact `DPIWidth == 300`, `DPIHeight == 300`; `--strip-gps` strips EXIF GPS dict while keeping camera model; `png-alpha` preserves transparent alpha pixels; `web-email` stays `≤ 500_000` bytes; `hdr-heif` writes valid 10-bit HEIF on supported Apple silicon runner.
- **Mixed Batch test:** Exporting a mixed 1 still + 1 synthetic 1 s clip selection routes stills through chosen Photo preset (`web-2048`) and videos through chosen Video preset (`youtube-1080p`) cleanly.
- **CLI parity:** `Scripts/test_cli.py` exercises `export presets --kind photo`, `print-8x10`, `png-alpha`, `web-email`, and `custom` alias; `ui screenshot --page export` checks compact layout density in 378 pt inspector.

---

## Stages

1. **Core Photo presets, DPI/GPS/HEIF support & CLI parity:** `ProductionExport.swift`, `StillExport.swift`, `Rendering.swift`, `PhotoExportPresetsTests`, CLI tests.
2. **Photo / Video split UI in Export & Mixed-Batch support:** `ExportPanel.swift`, `BatchPanel.swift`, `WorkspaceExport.swift`, `CustomExportControls.swift`, category headers & responsive auto-switching.
3. **Saved User Export Presets:** Custom user preset persistence, UI create/rename/delete, and CLI support.

Size: **M**.

---

## Not in scope

- Multi-image print contact-sheet / collage page layout (covered cleanly as one image per exported print file; collage/grid layout templates can build on top later).
- CMYK TIFF conversion with press ICC profiles (Photos export stays in standard RGB print lab profiles: sRGB, Display P3, Adobe RGB, ProPhoto RGB).

---

## Risks and open questions

1. **Grid scrolling inside a 378 pt inspector column:** 18 Photo presets cleanly grouped into 3–4 compact subsections (Social, Web & Portfolio, Print, Masters) with concise 2-line tiles keep vertical height manageable inside `Export › Export Presets`; keep Print/Masters optionally compact (e.g. a compact **Print Size** picker pill `4×6 | 5×7 | 8×10 | A4` inside a single `Print (300 DPI)` tile or 4 separate quick tiles — confirm exact visual density on first `ui screenshot`).
2. **Coordinating with Workstream G (Plan 87):** Land Plan 87’s `instagram-portrait` and `instagram-reel` IDs cleanly as shared foundation so Photo/Video split adopts them directly with zero merge conflict.
