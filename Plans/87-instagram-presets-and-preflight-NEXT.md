# Instagram Export Presets and Preflight

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [74](74-export-and-batch-UI-NEXT.md) as UX-251. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Separate **Instagram Reel** from **Instagram Story**, add the native **Instagram Feed 3:4** (`1080 × 1440`) portrait preset alongside 4:5, and run local preflight checks in `ProductionExport.Plan` for file size, colour space, duration, aspect ratio and audio loudness before export starts.

Builds on [ProductionExport.swift](../Sources/LuttyCore/ProductionExport.swift), [TargetSizeExport.swift](../Sources/LuttyCore/TargetSizeExport.swift), [ExportPanel.swift](../Sources/LuttyApp/ExportPanel.swift) and [AudioEdits.swift](../Sources/LuttyCore/AudioEdits.swift).

## Why

Today Lutty merges Reels and Stories into a single preset (`instagram-story`, labelled `"Instagram Story / Reel"`) and silently rewrites `--preset instagram-reel` to `instagram-story` ([ProductionExport.swift:813](../Sources/LuttyCore/ProductionExport.swift#L813)). That causes several mismatches with current Instagram delivery:

1. **Different duration rules.** Instagram Stories cap individual cards at **60 seconds** (not 90 s), whereas Instagram Reels accept videos from **3 seconds up to 15 minutes** (with 90 s as a soft recommendation boundary for some discovery placements).
2. **Missing 3:4 portrait feed preset.** Instagram now displays profile grids in **3:4** and natively accepts **3:4 (`1080 × 1440`)** feed stills without cropping top/bottom edges, whereas `instagram-feed` only offers `4:5` (`1080 × 1350`).
3. **Silent recompression traps.** Instagram recompresses stills over ~8 MB aggressively, shifts wide-gamut or unprofiled stills on non-Apple devices, rejects or crops extreme aspects outside `3:4`–`1.91:1`, and clamps loud audio above −14 LUFS. Catching these in `ProductionExport.Plan` before encoding — with an optional one-click **Auto-fit ≤ 8 MB** for stills — saves trial-and-error re-exports.

## Experience

### Where it lives

- **Export › Export Presets (`ExportPanel.swift`).** Updates the Instagram preset tiles without crowding the 2-column grid:
  - **Feed 4:5** (`instagram-feed`, `1080 × 1350`)
  - **Feed 3:4** (`instagram-portrait`, `1080 × 1440`) — or a compact `4:5 | 3:4` aspect toggle inside **Feed** when `instagram-feed` is chosen (see Open Questions; keeping distinct CLI preset IDs either way)
  - **Reel** (`instagram-reel`, `1080 × 1920`, video)
  - **Story** (`instagram-story`, `1080 × 1920`, photo or video)
- **Export › Output Settings (`ExportPanel.swift`).** Displays preflight findings cleanly alongside existing `plan.warnings` (using severity icons: info vs warning) and offers a compact **Fit under 8 MB** toggle for Instagram stills when estimated size approaches the cap, plus an optional **Dynamic Range** (`SDR · H.264` default, `HLG · HEVC 10-bit` opt-in) picker on **Instagram Reel** for HDR sources.
- **Batch › Export (`BatchPanel.swift`).** Lists the same preset choices and surfaces aggregated preflight counts before queueing.

### Preset specifications

| Preset ID | UI Title | Media | Dimensions | Video | Still | Loudness (Auto) | Duration guidance |
|---|---|---|---|---|---|---|---|
| `instagram-feed` | Instagram Feed (4:5) | Photo, Video | `1080 × 1350` | H.264 High, 8 Mbps, AAC 160 kbps, ≤ 30 fps | JPEG q 0.85, 8-bit sRGB | Social (−14 LUFS) | Warn if video > 60 min (or > 90 s feed-reel note) |
| `instagram-portrait` | Instagram Feed (3:4) | Photo | `1080 × 1440` | — (photo-only; warn/redirect to 4:5 or Reel for video) | JPEG q 0.85, 8-bit sRGB | — | — |
| `instagram-reel` | Instagram Reel | Video | `1080 × 1920` | H.264 High 10 Mbps (default SDR) or HEVC 10-bit HLG 12 Mbps (opt-in), AAC 160 kbps, up to 30 or 60 fps | — (video-only) | Social (−14 LUFS) | Warn if < 3 s or > 15 min; note if > 90 s |
| `instagram-story` | Instagram Story | Photo, Video | `1080 × 1920` | H.264 High, 10 Mbps, AAC 160 kbps, ≤ 30 fps | JPEG q 0.85, 8-bit sRGB | Social (−14 LUFS) | Warn if video > 60 s (Instagram splits/trims Stories past 60 s) |

### Preflight checks

Every check runs deterministically inside `ProductionExport.plan` with zero network access:

| Check | Condition | Severity | Message / Action |
|---|---|---|---|
| Still file size | Instagram still estimated > 7.5 MB (or > 8 MB actual cap) | Warning | `"Estimated JPEG may exceed Instagram's 8 MB upload ceiling."` Offers one-click **Auto-fit ≤ 8 MB** (uses existing `DeliveryBudget` target-byte solver with 7.8 MB safety margin). |
| Reel / Story duration | Story > 60 s; Reel < 3 s or > 900 s; Reel > 90 s | Warning / Info | Story: `"Instagram Story clips longer than 60 seconds may be split or trimmed."` Reel: clear bound message; whole clip still exports. |
| Source upscaling | Cropped source < 85% of target width (`< 918 px` for 1080 px output) | Info | `"Source crop is smaller than 1080 px wide and will upscale."` |
| HDR source → SDR preset | HLG/PQ clip exporting to SDR Instagram preset | Info | `"HDR clip will tone-map to SDR Rec.709 for Instagram."` (On `instagram-reel`, notes optional HLG HEVC 10-bit toggle.) |
| Aspect framing | `Keep Crop` with source aspect outside `[0.75, 1.91]` on Feed without matte/fill | Info | Notes how fill/matte pads the frame so Instagram will not crop it on upload. |
| Audio loudness off | Instagram video with audio where Loudness Normalize is manually turned off | Info | `"Loudness normalisation is off; Instagram targets about −14 LUFS."` |
| Reel on still / 3:4 on video | Incompatible media kind for preset | Blocked | Clear unavailable reason via `exportUnavailableReason` (same pattern as `youtube-1080p` on stills). |

## Design

### Pure Core validator (`InstagramPreflight.swift`)

- Keep all Instagram preset limits and preflight rules in one small Core file (`Sources/LuttyCore/InstagramPreflight.swift`), returning `[PreflightNotice]` (`code`, `severity: .info | .warning`, `message`) that feeds `ProductionExport.Plan.warnings` (for warnings) and a new optional `preflight: [PreflightNotice]` array on `ProductionExport.Plan` (for structured CLI output and UI icons).
- **Remove silent alias.** In `ProductionExport.swift`, stop collapsing `instagram-reel` into `instagram-story`. Both IDs become first-class cases in `ProductionExport.Configuration`, `ExportTarget`, `ProductionExport.defaultLoudnessTarget(forPreset:)` and `Sources/LuttyCLI/Rendering.swift`.
- **Keep existing presets & tutorials working.**
  - `instagram-feed` keeps its exact ID, `1080 × 1350` output and tutorial anchor `.preset(.instagramFeed)` (`TutorialGuide.swift:157`).
  - `instagram-story` keeps its exact ID and `1080 × 1920` output; its duration warning threshold updates from 90 s to 60 s.
  - `instagram-reel` accepts `1080 × 1920` video, adds optional `"dynamicRange": "sdr|hlg"` + `"codec": "h264|hevc-10bit"` (mirroring `youtube-1080p` in `ProductionExport.swift:868-877`), and accepts up to 60 fps (`[.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]`).
  - `instagram-portrait` targets `1080 × 1440` sRGB JPEG for stills.
- **Reuse `DeliveryBudget` for ≤ 8 MB still auto-fit.** When the user enables `"Fit under 8 MB"` on an Instagram still preset, pass `targetBytes = 7_800_000` into `DeliveryBudget.Request` rather than inventing a second JPEG quality search loop.

## Implementation

### New files

- `Sources/LuttyCore/InstagramPreflight.swift` — `PreflightNotice`, `PreflightSeverity`, and `InstagramPreflight.evaluate(preset:plan:sourceCrop:sourceTransfer:hasAudio:loudnessNormalized:)`.

### Existing files to change

| File | Change |
|---|---|
| `Sources/LuttyCore/ProductionExport.swift` | Split `instagram-reel` from `instagram-story`; add `instagram-portrait` (`1080 × 1440` still); allow optional `dynamicRange`/`codec` on `instagram-reel`; attach `preflight` notices and update `defaultLoudnessTarget` & `sharingPresets` lists. |
| `Sources/LuttyApp/ExportPanel.swift` | Update `ExportTarget` with `.instagramPortrait` and `.instagramReel`; show preflight notices with info/warning icons, `Dynamic range` picker on Reel, and `Auto-fit ≤ 8 MB` convenience toggle on Instagram stills. |
| `Sources/LuttyApp/Workspace.swift`, `WorkspaceExport.swift` | Wire `instagramReelDynamicRange` / `instagramStillAutoFit` and preset availability checks (`exportUnavailableReason`). |
| `Sources/LuttyApp/BatchPanel.swift` | Support the updated `ExportTarget` list and warn cleanly when a mixed selection skips incompatible items (e.g., stills skipped by `Instagram Reel`). |
| `Sources/LuttyCLI/Rendering.swift`, `WorkspaceOperation+Export.swift` | Register `instagram-portrait` and first-class `instagram-reel` in CLI preset metadata; include `"preflight": [...]` in `export plan` JSON. |

## CLI contract

```sh
lutty-cli export presets
lutty-cli --workspace "$session" export plan out/ --preset instagram-portrait
lutty-cli --workspace "$session" export plan out/ --preset instagram-reel --settings '{"dynamicRange":"hlg","codec":"hevc-10bit"}'
lutty-cli --workspace "$session" export run out/ --preset instagram-story
```

`export presets` lists `instagram-feed`, `instagram-portrait`, `instagram-reel` and `instagram-story` with their supported media types and dimensions. `export plan` includes `"preflight": [{"code": "story-duration", "severity": "warning", "message": "..."}]` alongside existing `"warnings"` for backwards compatibility.

## Verification

- **Unit tests (`InstagramPreflightTests`, `.timeLimit`).**
  - Verify `instagram-reel` and `instagram-story` resolve as distinct preset IDs with 60 s Story warning vs < 3 s / > 90 s / > 900 s Reel notices.
  - Verify `instagram-portrait` resolves to `1080 × 1440` sRGB JPEG for stills and rejects videos with a clear error.
  - Verify `instagram-reel` rejects stills, defaults to H.264 SDR, and accepts `dynamicRange=hlg` only with `hevc-10bit`.
  - Verify Social (−14 LUFS) automatic loudness applies to all Instagram video presets.
  - Verify ≤ 8 MB preflight warning and `targetBytes` auto-fit invocation.
- **Media render test.** Export a generated 64×114 one-second video with `instagram-reel` and a generated 64×86 still with `instagram-portrait`; verify container, dimensions, codec, sRGB colour space and zero regressions on `instagram-feed` / `instagram-story`.
- **CLI parity check.** Update and run `export presets`, `export plan` and `export run` scenarios; confirm existing `--preset instagram-feed` and `--preset instagram-story` tutorial and CLI tests still pass.
- **GUI check.** Build `LuttyApp`; inspect the preset grid height and visual balance in `ExportPanel` and `BatchPanel`.

## Stages

1. **Core preset split & preflight engine.** `InstagramPreflight.swift`, `ProductionExport.swift`, `Rendering.swift`, unit tests and CLI `export plan` output.
2. **App UI integration.** `ExportPanel.swift`, `BatchPanel.swift`, `WorkspaceExport.swift` (preset tiles, preflight notices, Reel HDR option and ≤ 8 MB auto-fit toggle).

Size: **S–M**.

## Not in scope

- Direct upload or API validation against Meta's servers.
- Automatic clip trimming to 60 s for Stories (Lutty warns and exports the full clip, keeping non-destructive timeline edits under user control).
- Adding Instagram-specific presets for other platforms (TikTok/Shorts) in this plan.

## Risks and open questions

- **Preset grid compactness in `ExportPanel`.** Going from 9 to 11 tiles in the 2-column preset grid makes `Export Presets` taller by one row. Decide during Stage 2 GUI check whether `Feed 4:5` and `Feed 3:4` should be two tiles or one **Feed** tile with a `4:5 | 3:4` segmented control in `Output Settings` (both options keep the distinct CLI preset IDs `instagram-feed` and `instagram-portrait`).
- **HLG Reels compatibility.** Instagram HDR Reels rendering varies by client OS and upload path; keep SDR H.264 as the default and label HLG clearly as opt-in for iOS/HDR devices.
