# Lutty

| | |
|---|---|
| Status | Draft |
| Date | 2026-12-03 |
| Author | Michael Burgess |
| Repo | `~/repo/lutty` · `michaelburgess-d/lutty` |
| Platform | macOS 14+, Apple Silicon first |

## Overview

Lutty is a native macOS app for applying one saved look to a folder of stills and video, then exporting for a destination. The look is either a built-in heuristic (including an iPhone-style Auto), a stock grade, or a file (`.cube` first, then other LUT and style files the parser actually understands). The picture updates as the user moves through looks. Nothing is written back over the camera original.

The grade normalizes the capture to Rec.709, applies optional Auto and Picture adjustments, then composites the creative style stack in order. Crop, zoom, and playback are part of the same window. Export presets are named for the place the file is going: Instagram, YouTube, WhatsApp, a high-def still, a high-def master.

## Background and motivation

High-quality camera files do not carry a finished look. A Sony Alpha RAW (`.ARW`) is scene data. S-Log3 / S-Gamut3.Cine video is a log encoding, and the camera's Creative Look is disabled while that picture profile is selected. An iPhone Photographic Style is the opposite shape: a reusable recipe, with exposure still free to change per frame.

The current tools each cover one slice:

- Lightroom previews `.xmp` presets on RAW and can apply one on import. Its video tools do not implement an S-Log3 input transform.
- DaVinci Resolve 21 grades log and RAW behind a page tab bar. It is the right color pipeline and the wrong weight for "pick a look, export for Instagram."
- darktable previews a `.dtstyle` on hover and applies a `.cube` in the LUT 3D module. `darktable-cli` can batch that. It is not a video player.
- Lattice (Video Village) previews a `.cube` on a still or a clip, compares several in a grid, and knows Sony log spaces. It does not browse a camera folder, crop, or export use-case files.
- `ffmpeg` `lut3d` and `ffplay` preview a cube from the shell. An 8-bit pass bands 10-bit log. There is no look browser.

Lutty is the missing folder workflow: open the card or the shoot folder, see the look on the current frame immediately, apply it to the selection, export a file whose settings match the destination.

## Goals and non-goals

### Goals

- Open one folder of mixed stills and video, or drop files, folders, and look files on the window.
- Switch looks with a preview that feels immediate: under 100 ms from selection change to an updated viewer when the graded preview texture is already on the GPU.
- Browse looks as thumbnails of the **current** frame, not as abstract cubes.
- Apply a look to the current item, the multi-selection, or the filtered folder. The apply is non-destructive.
- Crop, zoom, pan, scrub, and play at 1×, 1.5×, 2×, and 3×, plus coarser faster and reverse speeds.
- Export through named presets: Instagram Feed 4:5, Instagram Feed 3:4, Instagram Reel, Instagram Story, YouTube, WhatsApp, high-def image, high-def video, and Custom.
- Ship Auto, Auto Color, Auto Tone, and stock looks so the app is useful with an empty look folder.
- Keep the S-Log3 normalize step and the creative LUT as separate stages so they are not applied twice by accident.

### Non-goals for v1

- Timeline editing, trimming, multicam, titles, audio mixing, or Fairlight-style sound. Audio plays along with the picture when present. It is not edited.
- A catalog of every shoot on disk. One open folder is the library.
- Matching Lightroom or Capture One color on Sony RAW. RAW goes through Apple's RAW pipeline.
- Faithful playback of an entire darktable history stack, Lightroom mask stack, or RawTherapee profile. Partial parsers are explicit and badged.
- Facial recognition, semantic scene detection, or an iPhone Neural Engine HDR merge.
- Windows or iOS.
- Accounts, cloud libraries, or upload.

## Proposed design

### Workspace

One window. A Resolve-style page bar across the top. Four pages:

| Page | Job |
|---|---|
| Media | Choose the folder and the item |
| Looks | Choose the input profile, Auto, and the creative look |
| Picture | Zoom, pan, crop, scrub, play |
| Export | Pick a destination preset and run the batch |

Selection, look, crop, input profile, and playhead live in one document model. Changing pages does not reset them.

The viewer is persistent. On Looks, Picture, and Export it occupies the center. Media uses the same viewer as a large selected-item preview beside the grid, so a dropped LUT is visible without leaving the page. A filmstrip of the open folder sits under the viewer on every page.

```mermaid
flowchart LR
  subgraph window [Lutty window]
    tabs[Media / Looks / Picture / Export]
    film[Filmstrip]
    viewer[Viewer]
    page[Page panel]
  end
  tabs --> page
  tabs --> viewer
  film --> viewer
```

Empty state, before a folder is open: a drop target that names the two things it accepts, media and looks, and a button that opens a folder. Recent folders are listed under the button.

Enhance uses the current item's Auto mode, framing and audio settings. It runs Auto Frame and loudness analysis off the main actor and uses the existing edit transaction to commit applicable changes together. Undo carries the resulting fields. Recorded Enhance steps run the selected corrections against each replay target. Earlier workflows keep the edit fields they recorded. The app checks the source revision and crop draft again before applying the result. The CLI uses the same runner for saved decisions and dry runs.

### Media page

- Toolbar: Open Folder, Include Subfolders (off by default), filter chips All / Stills / Video, a search field on filename.
- Grid of the folder. Cells show an embedded preview when the file has one (Sony `.ARW` embedded JPEG, video poster frame), the filename, a short badge for the input profile if it is log, and a dot if a look or crop is stored for that item.
- Click selects. Shift-click and Command-click extend the selection. Arrow keys move the current item. The filmstrip mirrors the filtered order.
- Double-click, or Enter, opens that item for editing.
- Sorting: name, date modified. Default is name, because camera cards are chronological by name.
- Subfolders: off means only the chosen directory. On means a breadth-first walk, skipping hidden directories and `Lutty Export`. A folder of more than 5,000 media files stops the walk and shows a count so a home directory drop cannot index the disk.

Drop behavior:

| Dropped item | Result |
|---|---|
| Media files | Added to an in-memory bin if no folder is open. If a folder is open, files already in the grid are selected there. Other files appear in a Dropped group with the same preview, edit, and export controls. The app references them in place. |
| A directory | Becomes the open folder. |
| A look file | Imports into the look library and becomes the hovered, then selected, creative look. |
| A mix | Media follows the rule above. Look files import. |

Recent folders: ten security-scoped bookmarks, shown in the empty state and in the File menu.

### Looks page

Left column is the look library. The center is the viewer. A narrow inspector on the right holds the switches that are not a look thumbnail.

Look library sections, top to bottom:

1. **Built-in.** The Auto menu sits above the stock creative looks. Choose from Natural, Rich Contrast, Vibrant, Warm, Cool, and Mono in the look grid.
2. **Library.** Every imported `.cube` and other parsed file, grouped by the folder they were imported from.
3. **Unsupported.** Files that were dropped and recognized by extension but failed the parser, each with the reason.

Each creative cell renders the **current frame** through that look, at about 160 px on the long edge. The cell title is the look name. A badge reads `partial` when the parser applied only a subset.

Interactions:

- Moving the selection (click, arrows, hover-with-a-modifier) updates the viewer. Hover previews without committing. Click commits the creative slot for the current item. Option-click commits it for the whole multi-selection.
- “Apply to Selection” and “Apply to Filtered” preview the target count and copy the creative look, strength, and Auto setting. An unchecked “Include input profile” option applies the profile to eligible clips and shows how many will change. Each item keeps its crop.
- Strength, 0–100%, sits under the grid. 100% is the look. 0% is identity in the creative slot. Strength is part of the committed decision.
- Hold the grave accent key to compare against the current input transform and Auto setting. Hold Shift with the same key to compare against the normalized capture alone.
- Search matches look filename and the built-in names.

Inspector:

- Input profile: Display, S-Log3 / S-Gamut3.Cine, S-Log3 / S-Gamut3. Default for a new video item is Display. A folder default can be set from the inspector ("Use for new clips in this folder"). Stills that are RAW ignore the log profiles and decode as RAW. JPEG, HEIF, PNG, and TIFF are Display.
- Rendering: Neutral, Standard, Punchy. Shown for a log profile that uses the built-in conversion. It sets the base contrast of the picture before any style.
- The Auto menu offers Folder Default, Auto, Auto Color, Auto Tone, and Off. Folder Default resolves to Auto for RAW and S-Log3 and Off for display-referred files unless the user sets a folder override.
- The import inspector lets users assign a cube to either the creative slot or the input stage. A filename containing S-Log3 and 709 or LC-709 prompts the user to choose the role. For an input LUT, the user confirms the source gamut and that the LUT produces Rec.709. It then replaces the built-in S-Log3 conversion for that clip and leaves the creative slot available.

### Picture page

The viewer fills the window. The inspector becomes crop and transport.

Zoom and pan:

- Pinch, or Command-scroll, zooms. A hand tool or two-finger drag pans.
- `Z` switches between fit and 100% of the preview texture. In Cull and on the Camera page, hold it to look closely.
- Range is from a fit that leaves a margin, out to 8× the preview texture.
- While video is playing, zoom magnifies the playback texture. It does not trigger a higher-resolution redecode. When playback is paused, a still requests a sharper texture for the visible region, capped at the source pixel size for JPEG, HEIF, PNG, TIFF, and the embedded or developed RAW preview. A full RAW redevelop at screen size is requested if the user rests at 100% for 200 ms.
- Zoom and pan are view state. They are not saved on the item and they are not burned into the export. Crop is saved and is burned in.

Crop:

- `C` toggles crop mode. The crop is a rectangle in source pixels, stored normalized so a preview-resolution interaction maps back to the file.
- Aspect locks: Original or free crop, 1:1, 4:5, 3:4, 2:3, 9:16, 4:3, 3:2, 16:9, 2:1, and 2.39:1. Default is Original, meaning the full frame.
- Rule-of-thirds grid while the crop is being dragged. Handles on corners and edges. Arrow keys nudge one source pixel. Shift-arrow nudges ten.
- Choosing an export preset whose aspect differs from the current crop asks once: "Set the crop to 4:5?" with Set and Keep. The preset does not silently replace a crop the user already drew.
- Export rasterizes the crop, then scales it proportionally. Keeping a crop with a different aspect fits it inside the fixed-size preset frame with black padding. The export preview includes the padding.

**Retouch** shares the viewer with crop editing. Opening it applies the crop draft and shows the delivered still. Pointer placement reverses the viewport, crop and picture geometry transforms. Spots use oriented source coordinates measured from the lower left. The marked size is a diameter relative to the long edge. Heal matches the donor ring to the surrounding pixels. Clone copies the donor through the mask. Donors sample the original source. Rendering and Auto use the same repaired input before framing. Moving a donor or adjusting a spot commits one Picture edit and records it for Automation.

Transport, under the viewer:

- Timeline. Click or drag to seek. Moving the pointer over the timeline leaves the frame unchanged.
- Play / pause on Space.
- Speed chips: 1×, 1.5×, 2×, 3×. A menu on the speed chip adds 4× and 8×.
- `J` / `K` / `L`. `K` pauses. `L` cycles 1×, 1.5×, 2×, 3×. `J` cycles −1×, −1.5×, −2×, −3×. Shift-`L` and Shift-`J` step to 4× then 8× in that direction.
- `,` and `.` always step one frame. `←` and `→` do too on a video (`⇧` for ten), `↑` and `↓` move between cuts, and Home and End go to the ends.
- `Q` and `W` trim the shot to the playhead. `⌘B` splits there, a tap of `B` does the same, and holding `B` cuts where you click. `N` toggles snapping and `⇧Z` fits the timeline.
- The time readout is `current / duration` plus the speed.

### Export page

The page shows the file you will get, then **Files**, **Save to** and **Include location**, then three sections: **Preset**, **Size, Format & Framing** and **Checks**. Exporting many files is one run: one progress row, one message and one Finder window. A new project starts with the **Original** preset, or the one chosen in Settings.

**Export › Preset** and **Batch › Export** use a **Photo | Video** mode switcher (`ExportMediaKind`) that automatically follows the active media item when switching between a still and a video unless manually pinned (in which case a subtle compatibility note is shown when viewing the opposite media mode). Within each mode, compact 2-column preset cards are grouped by category (*Social & Messaging*, *Web & Portfolio* / *YouTube & Web*, *Print (300 DPI)*, *Masters & HDR* / *Masters & Stills*, and *Custom & Saved*), and **Size, Format & Framing** adapts cleanly to Photo options (format, dimensions, DPI density, still color space across sRGB / Display P3 / Adobe RGB / ProPhoto RGB, EXIF/camera metadata & GPS privacy toggles, JPEG/TIFF/HDR options) or Video options (codec, dynamic range, frame rate, loudness). Users can save reusable Photo and Video presets via **+ Save Current Settings as Preset…** (`user:<slug>` stored in `~/Library/Application Support/Lutty/ExportPresets.json`). The current item is previewed through its crop in the destination aspect.

| Preset | Still | Video | Pixels | Other |
|---|---|---|---|---|
| Instagram Feed (4:5) | JPEG q 0.85, sRGB (optional `autoFit8MB` 7.8 MB target) | H.264 High, ~8 Mbps, AAC 160 kbps, source rate up to 30 fps | 1080×1350, default crop 4:5 | MP4 for video; local preflight notices in `Plan.preflight`. |
| Instagram Feed (3:4) | JPEG q 0.85, sRGB (optional `autoFit8MB` 7.8 MB target) | n/a (photo-only) | 1080×1440, default crop 3:4 | Native 3:4 profile-grid still preset; local preflight notices. |
| Instagram Square (1:1) | JPEG q 0.85, sRGB (optional `autoFit8MB` 7.8 MB target) | n/a (photo-only) | 1080×1080, default crop 1:1 | Classic 1:1 square post. |
| Instagram Reel | n/a (video-only) | H.264 High ~10 Mbps (default SDR) or HEVC 10-bit ~12 Mbps (opt-in HLG), AAC 160 kbps, up to 60 fps | 1080×1920, default crop 9:16 | Warn if < 3 s or > 15 min; note > 90 s. The whole clip is exported. |
| Instagram Story | JPEG q 0.85, sRGB (optional `autoFit8MB` 7.8 MB target) | H.264 High, ~10 Mbps, AAC 160 kbps, source rate up to 30 fps | 1080×1920, default crop 9:16 | Warn if duration exceeds 60 s. The whole clip is exported. |
| Shorts / TikTok 9:16 (`vertical-hd`) | n/a (video-only) | H.264 ~12 Mbps or HEVC / HEVC 10-bit HLG ~16 Mbps, AAC 160 kbps, up to 60 fps | 1080×1920, default crop 9:16 | Vertical HD video preset. |
| WhatsApp | JPEG q 0.82, max long edge 1600 | H.264, ~2.5 Mbps, AAC 96 kbps, long edge 1280 | Original aspect | Video drops bitrate to 1.2 Mbps once if estimated size exceeds 16 MB. |
| X / Threads / Social (`social-wide`) | JPEG q 0.88, sRGB, max long edge 2048 | n/a (photo-only) | Original aspect | Fast sharing without upscaling. |
| Web Crisp 2048 (`web-2048`) | JPEG q 0.88, sRGB, 72 DPI, max long edge 2048 | n/a (photo-only) | Original aspect | Gallery/web delivery with 72 DPI metadata. |
| Web Light / Email (`web-email`) | JPEG q 0.85 ≤ 500 KB (`DeliveryBudget`), sRGB, 72 DPI, max long edge 1280 | n/a (photo-only) | Original aspect | Guaranteed ≤ 500 KB email/web attachment. |
| Portfolio 4K (`portfolio-4k`) | JPEG q 0.92 or HEIF, Display P3, max long edge 3840 | n/a (photo-only) | Original aspect | Wide-gamut showcase quality. |
| Transparent PNG (`png-alpha`) | 8/16-bit PNG, Display P3 (or sRGB/Adobe/ProPhoto) | n/a (photo-only) | Cropped source (or custom long edge) | Preserves alpha transparency. |
| Print 4×6 / 5×7 (`print-4x6`, `print-5x7`) | JPEG q 0.95 or TIFF, 300 DPI | n/a (photo-only) | 1800×1200 / 2100×1500 (auto-oriented) | Auto-rotates for landscape vs portrait unless overridden; writes 300 DPI density tags. |
| Print 8×10 / A4 (`print-8x10`, `print-a4`) | 16/8-bit TIFF or JPEG q 0.95, 300 DPI | n/a (photo-only) | 3000×2400 / 3508×2480 (auto-oriented) | Lab/ISO 300 DPI print masters with auto-orientation. |
| YouTube 1080p | n/a, hidden for stills | H.264 High or HEVC 10-bit, AAC 320 kbps, Rec.709 / HLG | 1920×1080, default crop 16:9 | Keep the source rate up to 30 fps, including 23.976 and 29.97. Faster sources drop to a whole fraction of their rate. |
| YouTube 4K | n/a | H.264 High or HEVC 10-bit ~45 Mbps (56 Mbps HLG), AAC 320 kbps, Rec.709 / HLG | 3840×2160, default crop 16:9 | Keep the source rate up to 60 fps, including NTSC rates. Faster sources drop to a whole fraction of their rate. |
| WhatsApp 480p | — | H.264, ~1 Mbps, AAC 64 kbps, up to 854 × 480 or its portrait equivalent | Original aspect | Smaller video preset. Keeps source dimensions when they already fit. Drops the bitrate to 0.5 Mbps for clips expected to exceed 16 MB. |
| High-def image (`high-def-image`) | 16-bit TIFF (Deflate) and a JPEG q 0.95 sibling | n/a, hidden for video | Cropped source pixel size | Copy EXIF where ImageIO can; location left out unless asked for. |
| Archival TIFF 16-bit (`archival-tiff`) | 16/8-bit TIFF (LZW, None, or Deflate), Display P3 | n/a (photo-only) | Cropped source pixel size | Single archival master; supports sRGB, Display P3, Adobe RGB, ProPhoto RGB; location left out unless asked for. |
| HDR Still (`hdr-heif`) | 10-bit Display P3 HLG HEIF | n/a (photo-only) | Cropped source pixel size | Enforces Display P3 (`displayP3_HLG`, `EXIF ColorSpace = 0xFFFF`) preserving HDR highlight headroom in the exported file (live still viewer stays SDR); location left out unless asked for. |
| High-def video (`high-def-video`) | n/a | ProRes 422 in a `.mov` | Cropped source size, source fps | Rec.709 tags. A second radio, HEVC 10-bit at 0.5 bits per pixel per frame, is on the same card for when ProRes is too large. |
| Poster Frame (`poster-frame`) | JPEG q 0.9 or PNG at selected time | Still frame from video | Cropped source size | Exports a single frame at the chosen timestamp without copying video GPS tags. |
| Custom Photo / Custom Video *(legacy `custom`)* | User JPEG / HEIF / PNG / TIFF, DPI, Color Space (`srgb`, `display-p3`, `adobe-rgb`, `prophoto-rgb`), bit depth, HDR, Target Size | User H.264 / HEVC / ProRes 422 bitrate & container (MP4 / MOV / MKV) | User long edge, user aspect | Supports `+ Save Current Settings as Preset…` for reusable custom presets. |

Destination defaults to `<open folder>/Lutty Export/`, created on the first export. The user can pick another folder. The export filename is `<original-stem>__<preset-slug>.<ext>` (sanitizing `:` to `-` for `user:<slug>` presets). An existing file gets `-<n>` before the extension. The source path is never opened for writing.

Batch: the one app-wide selection, including selected files a filter hides. Batch's Apply section commits edits to the selection first, with one undo; Export then renders each file's committed edits, so the preview matches the output. In **Batch › Export**, mixed Photo + Video selections can specify an independent **Photo Preset** for stills and **Video Preset** for clips (or use a universal preset) while queuing stills and videos together. Stills and video form one queue. Two still encodes run at once. One video encode runs at a time. Each row shows waiting, rendering, writing, done, or the error string. When a cancelled job may have left a file, its row reports the failure and its location. The quit prompt collects those locations for inspection. The queue survives a page change and is cancelled on quit only after a confirm if a job is running.

The photo settings offer explicit **Include EXIF / Camera Info** and **Strip Location (GPS)** privacy controls alongside DPI density (`72` / `150` / `300` / `600` in the picker, or `1...2400` via CLI `--dpi`) written into JPEG (`JFIF` / EXIF), TIFF, PNG (`pHYs`), and HEIF properties. Location is left out of every preset by default. **Include location**, or the `export.location` setting for new projects, adds it. JPEG, HEIF, PNG, and TIFF can retain supported EXIF/IPTC fields when `includeMetadata` is enabled; a `Lutty` keyword records the look name, strength, Auto setting, and input profile. Video can retain creation date through QuickTime metadata. GPS is copied only when `includeLocation` is on, `stripGPS` is off (for both stills and videos), and the output format supports it. Export Sets and repeatable `--preset` runs also support saved `user:` presets.

### Color pipeline

Every preview and every export uses the same graph. Preview and export differ in resolution and in the final scale, not in the order of operations.

```mermaid
flowchart TD
  decode[Decode to float RGB]
  input{Input profile}
  display[Tag as display Rec.709]
  slog[Inverse S-Log3, gamut matrix and compression, scene gains, rendering curve]
  technical[Technical LUT to Rec.709]
  raw[CIRAWFilter baseline develop]
  auto{Auto enabled?}
  heur[Heuristic Auto]
  creative{Creative slot}
  stock[Stock parametric look]
  file[File LUT at strength]
  ident[Identity]
  crop[Crop]
  scale[Scale to viewer or export size]

  decode --> input
  input -->|Display| display
  input -->|S-Log3| slog
  input -->|User-selected input LUT| technical
  input -->|RAW still| raw
  display --> auto
  slog -->|Auto and Picture exposure applied as scene gains| creative
  technical --> auto
  raw --> auto
  auto -->|yes| heur --> creative
  auto -->|no| creative
  creative -->|stock| stock --> crop
  creative -->|file| file --> crop
  creative -->|Natural at 0 strength| ident --> crop
  crop --> scale
```

The input stage produces floating-point display-referred Rec.709. Creative LUTs operate in that space. An assigned technical LUT receives the declared log encoding directly and produces Rec.709 for the remaining stages.

S-Log3 is the published Sony curve, not a bundled `.cube`. The implementation is tested against Sony's published middle gray: code value 420/1023 (about 41% IRE) maps to scene-linear 0.18, which every rendering holds at the Rec.709 code for 0.18. S-Gamut3.Cine and S-Gamut3 use the published matrices into Rec.709 primaries. Chromatic test patches cover the two gamut matrices independently.

The built-in log stage renders scene light the way a camera's own picture profile does, so a creative style starts from the same kind of picture on log and display sources. A technical input LUT replaces the whole stage and supplies its own rendering.

1. Decode S-Log3 and apply the gamut matrix.
2. Multiply by the scene gains: Auto white balance and exposure, and the Picture exposure and warmth. More exposure moves highlights along the shoulder, and less exposure brings back highlights that are still in the recording.
3. Compress the gamut. A color's distance from the neutral axis is unchanged below 0.8 and compressed above it, so the farthest primary of the camera gamut lands on the Rec.709 boundary and saturated colors keep their separation.
4. Subtract the Auto black level below middle gray, fading to nothing at gray.
5. Apply the rendering curve to each channel. It keeps middle gray, steepens the midtones, eases back to scene contrast in deep shadows and rolls highlights off toward display white. Working per channel adds midtone color and fades bright colors toward white.
6. Encode with the Rec.709 transfer.

The Rendering menu sets the midtone slope of the curve in stops out per stop in: Neutral 1.0, Standard 1.3 and Punchy 1.5 with a small saturation gain. Standard is the default. The choice is stored per clip with the input profile.

Auto analyzes a 256 px long-edge proxy in linear light after the input transform. Auto applies all five steps below. Auto Color uses steps 1, 2, and 5. Auto Tone uses steps 1, 3, and 4.

1. Ignore pixels below the 2nd percentile and above the 95th percentile of luminance.
2. Gray-world white balance on what remains. Gains are clamped so no channel moves more than 1.5× relative to the others.
3. Exposure moves the 50th percentile of luminance to linear 0.18, clamped to ±2 stops.
4. Contrast sets the 0.5th percentile near a lifted black (linear 0.005) and the 98th percentile near a display white that is not hard-clipped (the shoulder keeps the top 2% of the original histogram from becoming 1.0).
5. A fixed vibrance of 0.15 lifts saturation on pixels whose saturation is under 0.4, and does nothing above that.

For a built-in log profile, Auto measures scene light before the rendering, so the result does not depend on the Rendering choice. Steps 2 and 3 become scene gains, step 4 contributes only the black level, and the rendering curve supplies the contrast and the shoulder.

For video, measure up to five frames at evenly spaced points between 10% and 90% of the clip. Use the median of the resulting parameters for the entire clip to prevent changes in brightness or white balance during playback. Preview, scrub, and export use the same parameters. The inspector displays the exposure and white-balance adjustments for the selected mode.

Imported creative, technical and layer styles are checked when Lutty becomes active, a file is selected or Unify plans a reel. Reloading a changed file keeps its style identity for undo, saved grades and recipes. A missing or unreadable replacement keeps the last loaded style and displays a status message.

Stock looks are parametric and run after Auto, in the creative slot. Natural is identity. Rich Contrast is an S-curve with slightly lifted blacks and a warm shadow bias. Vibrant raises mid-tone saturation and leaves a hue window around orange (about 20°–45°) less boosted, so skin does not get the full saturation move. Warm and Cool are white-balance biases of about ±800 K in the grade, not a rewrite of camera white balance. Mono uses Rec.709 luminance weights. One creative occupant at a time: choosing a file look replaces the stock look, and choosing a stock look replaces the file look. Auto stays as it was.

File LUT application is tetrahedral interpolation in float. Strength lerps the LUT output toward the input. Map input values into the cube’s declared domain and clamp at its bounds. Use [0, 1] for a cube with no declared domain.

Shot Matching (`ShotMatchLayer`, clip-level and per-shot) runs after normalization/Auto and optical lens corrections and before display Picture controls, creative looks and style layers. For `rendersScene` inputs (S-Log3, Apple Log, Sony RAW), exposure EV and white-balance gains apply in scene light ahead of `sceneLookGain`, `sceneBloom`, and the rendering curve (aligned with pre-existing `Picture` / `autoBias` / `shotGrades.pictureDelta` controls), while the 7-knot Oklab PCHIP tone curve, contrast, trace-scaled 2×2 Monge–Kantorovich linear chroma transfer (`0.0...2.2` eigenvalue bounds with near-black and near-white chroma tapers), and exposure-invariant `chroma / L` post-WB skin protection run after `renderScene`; display-referred inputs run both in one pass. `ShotMatcher` uses 2D stratified sampling (`shots.match-stats`, `statsRevision = 3`, filtered against crushed blacks, clipped channels and HDR speculars), neutral-cue white balance (with Vision faces excluded from the neutral bucket), `ShotMatchReference.shotSectionID` / `targetFacesDetected`, widened fine-tune delta ranges (`-7.5...7.5` EV, `-3...3` warmth/tint, `-2...2` contrast), and Automation v11 `.resolveWhenAvailable` re-solving (falling back cleanly to the recorded layer when no saved reference grade is available or the reference file is unreadable).

Tonal-range RGB (`TonalRGBAdjustments`) stores 12 values (`All`, `Shadows`, `Midtones`, `Highlights` × `Red`, `Green`, `Blue`, each in `−1…1`, omitted from JSON when neutral) and executes in `GradeEngine.applyTonalRGB` after tone rendering via smooth overlapping partition-of-unity luminance weights (`wS + wM + wH = 1`, so equal `Shadows`/`Midtones`/`Highlights` adjustments match `All`) and a monotone SDR/HDR/wide-gamut transfer mirrored step-for-step in `ColourReference.tonalRGB`. Custom adjustment brush layers (`StyleLayerDecision.adjustments`, mutually exclusive with `styleKey` and `texture`, rejecting `vignette`) render in `GradeEngine.applyStyleLayers` using `adjustPicture(..., includeVignette: false)`, extended-range-safe `maskedBlendKernel`, and Smart Mask compatibility via `hasActiveContent`. `AdjustmentBrushTransfer` guarantees filled-mask pixel equivalence when moving global `PictureAdjustments` to `styleLayers[0]`—blocking `vignette`, the 6 `rendersScene` scene controls, active `autoBias` / `shotGrades` forced-global controls and earlier/coupled stages, `sceneLookGain` creative slots, and `unresolvedCreativeStyle`, while promoting non-scene-gain legacy looks into `styleLayers`. Reusable `CustomAdjustmentStyle` entries persist in `LibrarySnapshot.customStyles`, copy independent layers on apply (so renaming or deleting a library entry leaves applied layers unchanged), and serialize across `PortableEditRecipe` v6 and `AutomationWorkflow` v12.

Automatic Moments (`MomentDetector`, `MomentAnalyzer`) extract SoundAnalysis audio windows plus 50 ms RMS loudness novelty (`moments.signals.audio`) and Vision camera-registration, shift-compensated 64×36 grayscale subject motion, face presence, and saliency (`moments.signals.visual`) into `AnalysisCache` / `AnalysisArtifactStore`, emit deterministic SHA-256 suggestion IDs, project all source-time moments through `TimelineTimeMap.visibleEditedRanges(forSourceRange:includeFreezes: false)`, and support undoable `Keep Only Moments` cuts and `AutomationWorkflow` v13 `momentsAction` (`findMoments`, `keepOnlyMoments`) replay.

Timeline retiming (`SpeedRamp`, `HighFPSConform`, `SlowMotionSynthesizer`, `RampAudioRenderer`, `TimelineRetimingMap`) fits a 2–6 point Fritsch-Carlson monotone cubic Hermite spline in slowness `s(u) = 1/r(u)` with closed-form cubic integration and Newton-Raphson inversion inside `TimelineTimeMap`, maps ≥ 95 fps clips 1:1 via `HighFPSConform` (tracking per-section `isConformed`), synthesizes slow-motion frames identically in Save Frame and export (the live viewer still holds source frames) via `SlowMotionSynthesizer` (`extendedLinearSRGB` Frame Blend and macOS 15.4+ `VTFrameProcessor` `64RGBAHalf` optical flow on already-presented working-space frames), renders continuous speed-ramp pitch-preserved or varispeed PCM cached under `AnalysisCache` (`audio.retime`) with clipped sub-range support, remaps timed overlays atomically across retimes with `TimelineRetimingMap`, supports retimed Target-Size (with FPS step-down) and MKV input/output delivery, and persists across `AutomationWorkflow` v15. `TimelineRetimingMap` moves titles, effect spans with their intensity tracks, motion keyframes, and timed style layers and retouching with the footage. Every edit that shifts time goes through `Grade.keepTimedItemsInStep`.

### Preview architecture

```mermaid
sequenceDiagram
  participant UI
  participant Cache
  participant Decode
  participant Metal
  UI->>Cache: preview key for item, time, look, size
  alt hit
    Cache-->>UI: texture
  else miss
    UI->>Decode: frame at preview size
    Decode-->>Metal: float RGB
    Metal-->>Cache: graded texture
    Cache-->>UI: texture
  end
```

Layers:

- **Session document.** The open folder, selection, and per-item decisions. In memory, mirrored to SQLite on change.
- **Decode.** Stills: ImageIO for JPEG, HEIF, PNG, TIFF. RAW: the embedded preview for the grid immediately, then `CIRAWFilter` at preview size for the viewer. Video: `AVAssetImageGenerator` for posters and for scrubbing, `AVPlayer` for 1×–3× playback.
- **Grade.** A Metal command buffer samples the float texture through the pipeline above. The LUT is a 3D texture. Stock looks and Auto are small compute kernels, not baked cubes, so strength and Auto can change without rebuilding a file.
- **Cache.** `~/Library/Caches/Lutty/`, LRU, 2 GB. Key is file resource id, file size, modification time, look id, look file modification time, resolved Auto mode and parameter revision, input profile and technical LUT revision, strength, crop (for cropped thumbnails only), preview long edge, and source frame timestamp. Playback grades decoded frames at their presentation timestamps. Look-cell thumbnails do not update during playback. They refresh when playback pauses or a scrub gesture ends. That keeps the GPU on the viewer.

Latency budget on an M-series Mac, viewer long edge ≤ 2048:

| Event | Target |
|---|---|
| Look change, texture resident, LUT resident | < 16 ms GPU, < 100 ms to pixels on screen |
| Look change, JPEG already decoded this session | < 100 ms |
| First view of a JPEG in the folder | < 300 ms |
| Grid cell from an ARW embedded JPEG | < 200 ms |
| First CIRAW develop at preview size | < 500 ms |
| Scrub seek to a nearby H.264/HEVC frame | < 150 ms when the keyframe is within about a second |

Export ignores the preview cache and runs the same graph at the export pixel size. A 33-point or 65-point cube is the expected LUT size. A cube larger than 128 on a side is rejected.

Look-cell generation is ordered by visibility in the look grid. Offscreen cells wait. Changing the current frame cancels queued cell renders.

### Video playback and scrub

| Speed | Mechanism |
|---|---|
| 1×, 1.5×, 2×, 3× forward | `AVPlayer.rate` |
| −1×, −1.5×, −2×, −3× | `AVPlayer.rate` when the asset supports reverse. If playback stalls for more than 250 ms, fall through to stepped scrub. |
| 4×, 8×, and failed reverse | A timer steps the playhead by `speed / nominalFrameRate` seconds and asks the image generator for that time. The picture is coarser. The speed chip stays accurate. |

Scrubbing prefers `AVAssetImageGenerator` with a tolerance of half a frame when paused or dragging slowly, and a tolerance of about 0.25 s when the pointer is moving quickly, so a fast drag stays on the GPU budget. The generator's requested size is the viewer size, not the source size.

Frame step uses the asset's nominal frame rate. If the track reports nothing usable, the step is 1/30 s.

### Find Frames

In Deliver, Still Colour & Looks offers independent Film and Book layers with a style or a local .cube file and a strength for each. Compare Looks previews the inspected frame in four variants. Choosing one updates the tray and the delivery recipe without changing the timeline or pinned selections. Auto matches ordinary SDR source video. Old plans keep their managed sRGB conversion. Credits remain above both layers.

The Frame menu, Media menu and palette open a temporary inspector for the current video. The inspector hosts subtitle search, elapsed time and Moments. The transport time readout retains click-to-start and offers Go to Time in its contextual menu. Closing the inspector restores the previous inspector and tray. The selection belongs to this review session. Adding a Moment uses the existing project edit path.

The tray replaces the selector with a candidate strip or grouped contact sheet. Inclusion controls determine delivery. A pin preserves a reviewed choice on regeneration. The window ruler shows the cue, time bounds, selected samples and playhead. Frame stepping and replacement support exact choices. The inspector offers one primary export action. Copy CLI Command carries the resolved timestamps or a matching saved plan into a headless job.

LuttyCore reads timed text and resolves real presentation timestamps. LuttySemantic shares planning, scoring, preview and export between LuttyApp and LuttyCLI. Apple Vision and local image statistics supply quality, face, composition and similarity evidence. Scene boundaries and reactions are estimates. A configured OpenCLIP encoder enables semantic text search. Without it, visual queries use English label matches and face size. No network access is required. The saved plan stores rational render times and group membership. Publishing uses exclusive staged writes and a source and grade identity check.

### Audio playback and delivery

The Audio panel applies denoising, voice processing, EQ, gain and true-peak limiting. Where available, denoising uses RNNoise and Voice uses Apple's Sound Isolation unit. The panel reports the engines that the playback session prepared. Ripple joins use 20 ms equal-power crossfades. The preview tap reads ahead by the chain latency on start and seek. The current player can reach end of stream one latency early, approximately 2 ms with limiting alone and up to about 0.1 s with both cleanup engines. Export drains the tail.

Normalization measures the delivered sample rate and channel layout for each track. Downmixing uses speaker labels to retain left and right placement and excludes LFE. On mono tracks the inspector’s Left EQ controls the single delivered channel. Automatic chooses −14 LUFS for social destinations and −16 LUFS elsewhere. Existing normalized edits retain their previous target. Users can also select −23 LUFS for broadcast. Eligible unchanged bitstreams pass through. Neutral PCM masters keep the decoded levels when their layout and timeline are unchanged. AAC transcodes run through the limiter, with 0.1 dB internal headroom. Calibration encodes and decodes the track to account for codec overshoot, and the writer checks the completed file before publication. The delivery ceiling is −1 dBTP or −2 dBTP at up to 48 kbps per channel.

### Look file support

| Format | v1 | Behavior |
|---|---|---|
| `.cube` | Yes | 3D LUT, `LUT_3D_SIZE`, `DOMAIN_MIN/MAX` defaulting to 0 and 1. 1D cubes are applied as a per-channel curve. Title from `TITLE` or the filename. |
| `.3dl` | Yes | Autodesk 3D LUT, 12-bit mesh scaled into 0–1. |
| Hald CLUT `.png` | Yes | Square image whose side is a cube of N³ identity, applied like a cube. |
| Built-in Auto and stock looks | Yes | Kernels, not files. |
| `.xmp` Lightroom preset | Partial | Read `crs:` exposure, contrast, highlights, shadows, whites, blacks, temperature, tint, saturation, vibrance, and the tone curve. Ignore masks, profiles, color mix, and local edits. Badge `partial`. If none of those fields exist, the file is listed as unsupported. |
| `.pp3` RawTherapee | Partial | Read exposure, contrast, saturation, and the curve if present. Badge `partial`. |
| `.dtstyle` | Partial | darktable style XML. Apply only `exposure`, `colorbalancergb` global sliders, and a `lut3d` module when the referenced cube is in the look library. Any other module puts the file in Unsupported with the module names listed. |
| `.look`, `.drx`, ICC as a grade | No | Listed as unsupported with the extension. |

Parsers never execute file contents. They read text or pixels up to a size cap (32 MB for a LUT or style file).

### Data model

Originals stay where they are. Lutty stores decisions in SQLite at `~/Library/Application Support/Lutty/library.sqlite` using `LuttyCore`'s normalized v2 WAL schema (`library_meta`, `folder_defaults`, `media_edits`, `media_moments`, `media_marks`, `media_enhance`, `media_inherited_defaults`, `media_post_notes`, with `parent_dir` indexes for folder-scoped queries and dirty-row mutations). Opening a v1 library stages an atomic v1-to-v2 migration after writing a timestamped pre-migration backup; a read-only preflight rejects unreadable, corrupt, symlinked, or newer-capability databases without rewriting them and explains that session edits are temporary. Normal quit flushes pending edits and checkpoints/closes the WAL (`ExportAppDelegate`), a save failure keeps the editor open, and relink preserves both records if the destination already has conflicting decisions, notes, or marks.

```swift
struct ItemDecision: Codable {
    var fileBookmark: Data          // security-scoped bookmark
    var fileSize: Int64
    var modified: Date
    var inputProfile: InputProfile  // display, Sony log, or Sony log with a technical LUT
    var auto: AutoMode              // folderDefault, auto, color, tone, off
    var creative: CreativeRef       // .stock(StockLook) or .file(LookID) or .natural
    var strength: Float             // 0...1
    var crop: NormalizedCrop        // full frame if unset
}

struct LookRecord: Codable {
    var id: UUID
    var bookmark: Data
    var kind: LookKind              // cube, threeDL, hald, xmpPartial, pp3Partial, dtstylePartial
    var displayName: String
    var partial: Bool
    var unsupportedReason: String?
}
```

Identity of an item is the bookmark resolved to a path, checked against size and modification time. If the file moved and the bookmark still resolves, the decision follows. If the bookmark breaks, the decision is kept and the row is shown under Missing until the user locates the file.

No sidecar is written next to camera files in v1. A read-only camera card still works.

Project packages are saved by `ProjectSidecarWriter`, one background queue shared by the whole app. Autosave captures the project as values and returns. A newer save replaces one still waiting, and closing a project, quitting or saving by hand waits for the queue. Call `ProjectSidecarWriter.shared.close(_:)` before deleting or trashing a package: it drops the waiting save, waits for one being written and refuses later ones, so a late autosave can't bring the project back. Call `open(_:)` when the package is opened or created again.

### Failure modes

| Case | What the user sees |
|---|---|
| Sony monitoring cube imported for S-Log3 footage | The role prompt offers the input stage. The inspector shows the selected LUT and input gamut. |
| Display input on actual S-Log3 footage | The picture stays flat. The input control is the fix, and the badge on the filmstrip stays "Display". |
| JPEG with Auto left on | Auto's default for JPEG is off. If the user turns it on, the stop and gain readout shows the move. |
| 8-bit banding | Preview and export grade in float. The export codec's bit depth is what can still band. High-def video defaults to ProRes 422. |
| Unparsed style | The file sits in Unsupported with the reason. It cannot be applied. |
| Mixed log and graded clips in one folder | Input profile is per item. Apply-to-filtered copies the profile only when the user includes it. The confirm names the count of items whose profile will change. |
| RAW color differs from Lightroom | Accepted. The RAW path is `CIRAWFilter` baseline. No camera-matching profile is claimed. |
| Decode failure | The cell shows the filename and the AVFoundation or ImageIO error. Export skips that item and continues the queue. |
| Disk full during export | The queue pauses jobs on the full volume. The encoder writes into private staging, using local temporary space for destination volumes that ignore ownership. If exclusive copying runs out of space after creating the destination, the failed job records the attempted path and a partial file can remain there. A retry selects a free output name. |

## Interfaces

The grade graph is the boundary between UI and render. Pages do not call Metal.

```swift
struct GradeRequest {
    var source: SourceFrame          // texture or pixel buffer, float RGB, display or scene as declared
    var input: InputProfile
    var auto: AutoParameters?       // resolved for the still or clip
    var creative: CreativeRef
    var strength: Float
    var crop: NormalizedCrop
    var outputLongEdge: Int
}

protocol GradeEngine {
    func grade(_ request: GradeRequest) async throws -> GradedFrame
}

protocol LookParser {
    func parse(url: URL) -> ParseResult   // .look(LookRecord, LUTData?) | .unsupported(String)
}
```

`GradeEngine` is the only path that produces pixels for the viewer, the look cells, and the exporter. Tests call it with a synthetic ramp and a known cube.

## Alternatives considered

### Shell out to ffmpeg and darktable-cli

A folder watcher would write a temporary still, call `ffmpeg` `lut3d` or `darktable-cli --style`, and reload the JPEG. This reuses correct file parsers and the S-Log3 cubes the user already has.

Rejected as the interactive path. Process startup and a full encode miss the 100 ms look-switch target. Hovering a grid of forty looks would launch forty processes. `darktable-cli` also cannot play a clip or crop a timeline. A CLI export fallback can exist later for headless batch. It is not the app.

### Drive DaVinci Resolve through its scripting API

Resolve already has the page model, the log transform, and cube application. A script could load a folder, apply a still grade, and render presets.

Rejected. Resolve must be installed and running, scripting is version-fragile, and a hover preview cannot round-trip through the Resolve process inside 100 ms. Lutty would be a panel in front of another app, which fails the "one window, folder in, file out" goal.

### Native Swift, AVFoundation, Metal

Chosen. One process owns the folder, the document, the GPU grade, playback, and the encoder. `AVAssetWriter` and VideoToolbox cover H.264, HEVC, and ProRes. ImageIO and `CIRAWFilter` cover the still types. The LUT kernel is small. The cost is that we implement S-Log3 and the partial style parsers ourselves, and RAW color will not match Adobe.

## Security and privacy

- No account, no network calls, no analytics. The app does not request a network entitlement in v1.
- Media and looks are read through security-scoped bookmarks. Export writes only to the destination folder the user picked.
- LUT and style files are data. The parsers do not interpret them as code, do not follow `LUT_3D_INPUT_RANGE` into a decoder plugin, and refuse files over 32 MB or cubes over 128³.
- The cache contains decoded picture data. It lives in the user cache directory and is cleared from the app menu ("Empty Preview Cache").
- Logs do not include pixel buffers, filenames of other users, or the contents of a LUT. They include the look kind, the error code, and a hash of the path.

Sandbox: v1 is a Developer ID app with sandbox entitlements for user-selected files (`com.apple.security.files.user-selected.read-write`) and bookmarks (`com.apple.security.files.bookmarks.app-scope`). That keeps an App Store build possible later without a different file model.

## Observability

`os.Logger` subsystem `d.michaelburgess.lutty`, categories `parse`, `grade`, `decode`, `export`, `models`, `record`, `library`, `cache`, `app` (implemented via `LuttyLog` with `redactedPath(_:)` / `redactPaths(in:)` and bounded `OSLogStore` tailing for "Copy Debug Info").

Logged:

- Parse failure: extension, byte size, reason code (`cubeSize`, `cubeDomain`, `xmlModuleUnsupported`, `truncated`).
- Grade failure: which stage (decode, input, auto, lut, encode).
- Export failure: preset id, OSStatus, whether the partial file was removed.
- Cache eviction when the cap is hit, as a count, not a path list.

A "Copy Debug Info" item in the menu copies the last 200 log lines and the app version. There is no crash uploader. `ModelStore` sanitizes error paths through `LuttyLog.redactedPath(_:)`, checks volume boundaries via `VolumeSpace.availableBytes(for:)`, flushes installs with `F_FULLFSYNC` + directory sync, isolates concurrent downloads/repairs with generation-suffixed directories and an off-actor `FileLockPool`, and enforces `Accept-Encoding: identity` on byte-verified requests. `ModelRuntime`, `AnalysisScheduler`, and `AnalysisCache` v2 `AnalysisArtifactStore` provide RAM-tier Core ML lease/fallback management, priority/thermal/LPM-aware job scheduling, and `> 64 KiB` content-addressed `0o600` blobs (up to `512 MiB`) protected by cross-process `flock` `ArtifactLease`s. Under the `≤ 100 MB` model bundling policy, `Scripts/fetch-models.sh` (with per-hop HTTPS redirect allowlisting and a `≤ 100_000_000` B guard) and `Scripts/build-app.sh` (`LUTTY_BUNDLE_MODELS=1` default / `0` opt-out, CLT-native `MLModel.compileModel(at:)` fallback, `flock`-guarded build cache) package Core ML models into `Lutty.app/Contents/Resources/Models/` and sibling `dist/Lutty_Models.bundle`, while `ModelStore` gives bundled packages precedence (`LUTTY_BUNDLED_MODELS_DIR` override), rejects bundled removal (`E_MODEL_NOT_REMOVABLE`), and prunes superseded user downloads once leased generations clear. Smart Masks Stage 2–3 (`SAM2MatteProvider` via `ModelRuntime` and `AnalysisScheduler`, Plan 94 `ImageIOMatteProvider` camera portrait/hair/skin/sky mattes, `MaskEdgeRefinement` guided-filter `Fine Edges` + brush compositing, `MaskTrackStore` chunked LZ4 `.lmask` v1 packs in `AnalysisArtifactStore`, and `SmartMaskTracker` streaming Vision optical-flow propagation aligned through `TimelineTimeMap` and `FrameTransformStack`) keep preview, viewer hover/pin overlays, and full-resolution export pixel-consistent. Depth Effects & Depth Masks (Plan 11 + Plan 94 `ImageIODepthProvider`) share `DepthResolver` (`depth-anything-v2-small` via `ModelRuntime`, `DepthAnythingV2SmallF16` / camera disparity fallback), streaming O(1)-RAM `DepthStabilizer` (Vision Rev 2 flow + scale-invariant Huber WLS affine alignment + warped-luma temporal EMA into `.ldepth` v1 packs in `AnalysisArtifactStore` with 24-frame / 32 MB `[UInt16]` + `CGImage` LRU in `DepthTrackFrameCache`), and runtime-compiled `CIImageProcessorKernel` Metal compute shaders in `DepthKernels.swift` (zero `.metal` files / zero CIKL; 16×16 tile-dilated foreground scatter + prefiltered large-radius fill + Beer-Lambert Haze + post-depth Scene Glow before `SceneRendering`), sharing a single resolved `Grade.depthMap` between `Picture › Depth Effects` and `StyleMaskChoice.depth`.

**Overlapped work:** `withOrderedPrefetch` (read ahead), `withOrderedAnalysis` (read in order, analyse several at once, consume in order) and `OrderedRenderWindow` (start the next frame's GPU work before the last one is appended) all deliver results in source order with a fixed number in flight. Use them instead of a new task group when order matters.

**Slider drags:** while a slider moves, `Workspace` publishes quiet ticks. A view that doesn't show the changing value reads its state through `workspace.ignoringSliderTicks { … }` and isn't redrawn until the drag ends. Never wrap a view that shows the value being dragged.

**Shared coordinate contracts:** `FrameTransformStack` (`source <-> stabilised <-> geometry canvas <-> cropped output <-> viewport`) and `TimelineTimeMap` (`edited CMTime <-> source CMTime`) are the shared `LuttyCore` spatial and temporal coordinate contracts.

**Shared composition core (`Sources/LuttyCore/Composition/`):** `MultiSourceTimelineClock`, `CompositionSourceReaderPool`, `CompositionAudioMixer`, and `CompositionExportPipeline` provide the Unify-independent multi-source timing, working-space frame pooling, 48 kHz float32 PCM mixing/limiting, and bounded-queue atomic offline export shared by Composite Stage 1 (and available for future Unify convergence).

## Rollout

v1 ships as one Mac app behind the PR sequence at the bottom of this document. There is no feature flag service. The partial parsers are always on and always badged, so a bad parse is visible rather than gated.

Rollback of a bad build is the previous Developer ID build. The SQLite schema is versioned (`schema_version`, `min_supported_schema_version`, and `required_capabilities` including `smartMasks.v1`, `shotMatch.v1`, `compositeProjects.v1`, `customStyles.v1`, `stabilisation.v1`, `reelCover.v1`, and `depthEffects.v1`). A newer app migrates or reads an older library cleanly. An older app checks schema/capability requirements during read-only preflight, refuses a newer library, and says so without rewriting it.

## Risks

| Risk | Severity | Mitigation |
|---|---|---|
| S-Log3 matrix or curve is slightly wrong and every log clip looks off | Major | Test the curve on published middle gray and a second neutral patch. Test the gamut matrix with chromatic patches for both Sony gamuts. Show the input profile on the filmstrip. |
| Users assign a Sony monitoring cube as a creative look | Major | Prompt for the LUT role and display Input, Auto, and Look in the inspector. |
| `CIRAWFilter` color disappoints next to Lightroom | Major | Stated in the UI the first time an `.ARW` is opened, one sentence, dismissible. Not papered over with a fake camera profile. |
| Fast scrub on long-GOP HEVC misses the 150 ms target | Major | Wider generator tolerance while the pointer is moving. 4× and 8× are defined as stepped, not as realtime decode. |
| Partial `.xmp` / `.dtstyle` support is mistaken for a full develop | Major | `partial` badge, and the inspector lists which fields were applied and which modules were skipped. |
| Preview cache grows with 4K frame grabs | Minor | 2 GB LRU and an explicit empty command. |
| Apply-to-filtered changes input profile on graded clips in the same folder | Major | Confirm dialog names how many profiles will change. |

## Key decisions

1. **One native app, not a wrapper around Resolve, darktable, or ffmpeg.** Hover preview at the stated latency requires an in-process GPU grade. CLI tools remain a possible later batch path, not the viewer.
2. **Three-stage grade: input, Auto, one creative look.** This is the iPhone split between develop and style, and it is how a technical log transform and a Rec.709 cube stay from being stacked by accident.
3. **Built-in S-Log3 normalization uses the Sony curve and gamut matrices.** An assigned technical LUT can supply Rec.709 for a clip. Creative cubes operate in Rec.709.
4. **Auto combines histogram-based tonal and color adjustments.** RAW and log use Auto by default. Auto Color and Auto Tone are available independently.
5. **Four pages, persistent viewer and filmstrip.** Media, Looks, Picture, and Export match the work (choose files, choose a look, adjust the frame, write the file) without a second window and without dropping the playhead on a page change.
6. **Decisions live in an Application Support database. Originals are never written.** Camera cards can be read-only. No sidecar in v1.
7. **`.cube` ships first, followed by `.3dl` and Hald PNG in v1.** Lightroom, RawTherapee, and darktable imports show which fields Lutty can apply or why the file is unsupported.
8. **Export presets are use cases with fixed numbers.** Custom exists for everything else. The source file is not an output path.
9. **Playback at 1×–3× is a player rate. Faster and failed reverse are stepped scrubs.** The control does not pretend a long-GOP file can decode at 8×.
10. **Developer ID with sandbox file entitlements.** Local, no network, bookmarks from the first build.

## Open questions

None that block the PR sequence. Two choices were made here and can be reversed before the export PR if you want them reversed:

- High-def video defaults to ProRes 422 rather than HEVC. HEVC 10-bit is the other radio on that same card.
- Instagram Story exports the whole clip and warns past 60 seconds (while Reels warn below 3 s or past 15 minutes and note > 90 s). Trimming is out of v1. `InstagramPreflight` attaches local preflight notices onto `ProductionExport.Plan.preflight` and reuses `DeliveryBudget` for optional ≤ 8 MB (`7.8 MB` target) still auto-fit.

## PR plan

Each PR is mergeable on its own and leaves the app building. Later PRs depend on earlier ones as listed. This document is the spec, not one of these PRs.

### PR 1 — App shell and page bar

- Files: `Lutty.xcodeproj`, `Lutty/App`, `Lutty/Pages`, `Lutty/Viewer/EmptyViewer.swift`
- Dependencies: none
- Description: SwiftUI app, four-page bar, empty viewer, empty filmstrip, menu with Open Folder disabled behind a command. Window state restores the last page index only.

### PR 2 — Open a folder and drag media

- Files: `Lutty/Media/FolderSession.swift`, `Lutty/Media/Grid.swift`, `Lutty/Media/Filmstrip.swift`, `Lutty/Bookmarks.swift`
- Dependencies: PR 1
- Description: Security-scoped folder bookmark, grid and filmstrip, still/video filter, subfolder toggle, drag-and-drop of files and folders, recent folders. Cells use a generic icon until PR 3.

### PR 3 — Still viewer, zoom, and pan

- Files: `Lutty/Viewer/StillDecoder.swift`, `Lutty/Viewer/ZoomPan.swift`
- Dependencies: PR 2
- Description: ImageIO decode of JPEG, HEIF, PNG, TIFF, and the ARW embedded preview. Fit and 100%, pinch zoom, pan. Keyboard `Z`.

### PR 4 — Video play, scrub, and speed

- Files: `Lutty/Viewer/Player.swift`, `Lutty/Viewer/Scrubber.swift`, `Lutty/Viewer/Transport.swift`
- Dependencies: PR 3
- Description: `AVPlayer` for 1×, 1.5×, 2×, 3×. Click or drag to scrub. `J`/`K`/`L`. Frame step. 4× and 8× stepped playback. Audio only at 1×.

### PR 5 — Cube parser and Metal grade

- Files: `Lutty/Grade/CubeParser.swift`, `Lutty/Grade/GradeEngine.swift`, `Lutty/Grade/LUT.metal`, `Lutty/Grade/GradeEngineTests.swift`
- Dependencies: PR 3
- Description: Parse `.cube`, upload a 3D texture, tetrahedral sample, strength mix. Viewer shows the graded still. Tests cover a known identity cube and a known gain cube. Can land in parallel with PR 4, and must merge before PR 6.

### PR 6 — Look library, live thumbnails, compare

- Files: `Lutty/Looks/LookLibrary.swift`, `Lutty/Looks/LookGrid.swift`, `Lutty/Cache/PreviewCache.swift`
- Dependencies: PR 4, PR 5
- Description: Import cubes by drop or folder. Cells show the current frame. Hover previews, click commits for the item, Option-click commits for the selection. Hold `\`` to bypass the creative slot. LRU preview cache.

### PR 7 — Input profiles, Auto, and stock looks

- Files: `Lutty/Grade/SLog3.swift`, `Lutty/Grade/Auto.swift`, `Lutty/Grade/StockLooks.swift`, tests beside them
- Dependencies: PR 5
- Description: S-Log3 inverse and both gamut matrices, with the middle-gray test. Auto, Auto Color, and Auto Tone with parameter readouts and clip-level analysis. Six stock looks. Auto defaults to enabled for RAW and log. Add the input LUT role and gamut selector. Can merge after PR 5 and wire into the inspector in PR 6's UI, or land just after PR 6.

### PR 8 — Crop

- Files: `Lutty/Viewer/Crop.swift`
- Dependencies: PR 3
- Description: Normalized crop, aspect locks, thirds overlay, keyboard nudge. Viewer and later export honor it. Independent of the grade PRs aside from the viewer.

### PR 9 — Decision store

- Files: `Lutty/Store/LibraryStore.swift`, `Lutty/Store/Schema.sql`
- Dependencies: PR 2, PR 6, PR 7, PR 8
- Description: SQLite decisions for input, Auto, creative look, strength, and crop. Bookmarks. Missing-file state. Apply to the filtered folder with the profile-change confirm.

### PR 10 — Export presets and queue

- Files: `Lutty/Export/Presets.swift`, `Lutty/Export/StillExporter.swift`, `Lutty/Export/VideoExporter.swift`, `Lutty/Export/Queue.swift`
- Dependencies: PR 7, PR 8, PR 9
- Description: The preset table in this document, destination folder, non-overwrite filenames, still and video encode through the same `GradeEngine`, batch queue, EXIF copy and the Lutty keyword, WhatsApp size retry, story duration warning.

### PR 11 — 3DL, Hald, and partial style parsers

- Files: `Lutty/Grade/ThreeDLParser.swift`, `Lutty/Grade/HaldParser.swift`, `Lutty/Grade/PartialStyles.swift`
- Dependencies: PR 6
- Description: `.3dl` and Hald PNG as full LUTs. Partial `.xmp`, `.pp3`, and `.dtstyle` with the `partial` badge and the unsupported-module list. Size caps.

### PR 12 — Preview performance pass

- Files: touch `PreviewCache`, `LookGrid`, `Player`
- Dependencies: PR 6, PR 10
- Description: Visible-cell priority, cancel on frame change, frozen look thumbnails during playback, scrub tolerance while the pointer moves quickly. Check the latency table on an M-series Mac with a folder of JPEG, one ARW, and one 10-bit HEVC clip.

## References

- Sony, *Technical Summary for S-Gamut3.Cine/S-Log3 and S-Gamut3/S-Log3*. Middle gray at 41% IRE is the test point for the inverse curve.
- darktable user manual, `darktable-cli` and the LUT 3D module. A `.cube` is display-referred and clips to 0–1. A `.dtstyle` is a history stack, which is why Lutty only maps a subset.
- Video Village, Lattice. Prior art for cube preview, grid compare, and Quick Look. Lutty does not try to be a LUT laboratory. It adds the folder, the crop, and the use-case export.
- DaVinci Resolve page bar. The interaction model for "one window, several jobs, shared playhead." Lutty’s pages are Media, Styles, Picture, Text, Export, and Batch.
- FFmpeg `lut3d` filter. Tetrahedral interpolation is the method the Metal kernel should match closely enough that a cube preview agrees with an `ffmpeg` render of the same display-referred frame.

## Integrated rendering and delivery

The Rec.709 working and display space matches the CoreMedia709 profile used by AVFoundation. The S-Log3 inverse uses normalized camera code values (10-bit code divided by 1023). Limited-range IRE uses a different scale, (code − 64) / 876. Scene exposure, warmth and tint precede the rendering curve. Its finite shoulder rolls off highlights, and luminance scaling preserves hue. The combined Picture colour kernel includes a Black Point toe and Oklab Vibrance. Sharpening, spatial denoise and Definition scale their radii against a 2400-pixel detail reference.

Posters use the shared preview decode path. Paused playback renders on demand, and the resident developed-RAW preview can be reused for subsequent grade changes. Prepared MOV files for MKV playback share a 10 GiB cache budget. Shared file locks protect active prepared movies. Once released, an oversized movie is the first candidate for eviction.

The video export watchdog reports the stalled phase when progress stops. AAC candidate writing and decoded readback also have inactivity deadlines. A cancelled worker retains its scratch files while any blocked framework call unwinds. The delivery path applies triangular dither immediately before 8-bit quantization, with a repeatable still seed and a changing video frame seed. Higher-bit-depth output bypasses this 8-bit dither. For split panoramas (`CarouselExport.swift`), `StillExport.renderQuantizedStill` and `ProductionExport.runCarouselSplitVerified` render the unified `(N × slideWidth) × slideHeight` strip in a single pass—applying styles, vignette, glow, grain, text overlays, gamut mapping, and 8-bit TPDF dither before slicing—while `CarouselSplitOverlay` projects seam dividers and slide focus via `PictureFit` to match `ViewerRenderFrame.exportFrame`. Video **Reel Cover** export (`ReelCover.swift`, Automation v13 `ReelCoverChange`) decodes the resolved edited timestamp via `FrameCapture` / `ProductionExport.renderPreview` through that same quantization path into a companion `<stem>__cover.jpg`.

### Scene rendering, LUTs and delivery colour

Sony RAW stills use the camera rendering by default. The optional Lutty Scene rendering develops linear light and uses the same scene controls as the built-in log profiles. Exposure, warmth and tint act before the display curve. Contrast, Highlights and Shadows shape the curve around middle gray. Scene exposure imported from a darktable preset runs at this stage too. On scene-rendered sources, Glow and the red-orange Halation effect use highlight light before the curve. Film grain is evaluated at the delivery resolution after crop, geometry and vignette, beneath text.

Style Controls use Oklab chroma for Saturation and Vibrance. Positive Vibrance reduces the boost on skin colours. The soft gamut limit follows the hue direction and blends between adjacent channel boundaries when a hue just grazes the gamut edge. This keeps saturated blue ramps continuous. Optical fringe correction measures its radius in source pixels, including for a reduced RAW preview and the 512-pixel Auto Frame analysis. Imported table LUTs carry domain, shaper, range, encoding and neutral-ramp diagnostics. Ramp classifications can suggest a technical input transform or flag two log conversions. A file with inconclusive evidence keeps an unknown encoding. Above the upper domain, cube, 3DL and Hald tables use bounded edge extrapolation. Sampled CLF/CTF tables clamp to their domain.

The table parser caches results by file contents, extension and parser version. Disk entries have an integrity digest and a 512 MB budget. Set `LUTTY_LUT_CACHE` to a directory to use a separate cache, or to `off` to bypass it. Imported preset reports distinguish applied, approximated and skipped operations. RawTherapee Contrast uses a fixed pivot, and Lightroom absolute RAW white balance requires development data that a preset alone cannot supply.

Preset import validates the parameter record before using a darktable module. Its LUT interpolation selector distinguishes tetrahedral, trilinear and pyramid modes. Lutty reports resampled trilinear tables and its tetrahedral approximation of pyramid mode. [darktable LUT 3D source](https://github.com/darktable-org/darktable/blob/master/src/iop/lut3d.c)

A one-sided CLF Range clamps at the specified boundary. Input and output values must match after bit-depth normalization. Lutty samples supported hue-adjusted 1D CLFs into a 3D table and reports unsupported modes. [ACES Common LUT Format specification](https://docs.acescentral.com/clf/specification/#range)

Apple Log detection is keyed by file revision. Batch, Automation, Unify and the CLI use the same input default as the viewer, including for clips the user has never opened. Explicit saved and folder inputs take priority. HLG and PQ input use the tagged primaries, including P3-D65, DCI-P3, Rec.709, EBU and SMPTE C. Unspecified primaries default to BT.2020. The SDR curve maps 203 cd/m² reference white to 0.8 linear and reaches white at 1000 cd/m². On a capable display the viewer presents HDR in extended linear light and scales highlights to the available headroom. View → SDR Viewing sets the `LuttyViewingTransform` preference for standard or BT.1886 SDR viewing. A still-export preview uses the delivery plan’s transform. Supported video presets can write HLG through a 10-bit HEVC or ProRes path. YouTube presets default to HEVC 10-bit. Stills can use Display P3, 16-bit PNG or BT.1886 viewing. A matte reserves its border even when the image already fits. PNG and TIFF preserve picture transparency inside the matte.

The **HLG / Rec.2020** and **PQ / Rec.2020** video input profiles force the selected transfer decoding. **Display** follows the transfer tag on each frame. These paths use the source’s YCbCr matrix when provided and fall back to Core Image’s matrix selection for untagged YCbCr. The viewer and HLG export restore highlights only for frames that received the HDR input transform. `ShotMatcher` (`statsRevision = 4`) and `luttyShotMatch` (GPU CIKL + CPU mirror) thread `sourceIsHDR` through all preview, capture, multi-preview, composite, and export paths, decoding and re-encoding HDR working frames with BT.1886 gamma 2.4 + BT.2408 shoulder (`HDRToneMapping.extendedLinear` / `rec709`, up to `1000/203`), solving optional 3-zone Oklab `L` split-toning MKL (`0.18–0.45` / `0.55–0.82` partition-of-unity with sparse-zone shrinkage), and widening the white-balance solver basis to `[-2.0, 2.0]` (`±4.0` delta).

## How the app behaves

These rules hold on every tab. Component rules are in [DESIGN-GUIDE.md](DESIGN-GUIDE.md), and measurable targets in [UX-CRITERIA.md](UX-CRITERIA.md).

- **Projects.** Lutty reopens the last project, or shows the Project Hub if that setting is chosen or `⌥` is held at launch. Don't Save and Discard move an unsaved project to the Trash, or keep a copy, by setting. If the last changes can't be saved, closing and quitting ask, and keep the project open by default. A tutorial's practice project goes to the Trash without a question while it holds only Lutty's samples. Closing and quitting share one flow: ask everything, try the save, then stop work. The manifest records the package's own path (`packagePath`), so opening a moved project updates every path inside it. Project transitions take turns (`ProjectTransitionGate`), and edits reach the database through one queue (`LibraryWriteQueue`) that puts a failed write back under newer edits.
- **Failures and results.** `Workspace.report` is the one way to report a failure. The status bar shows it until it is dismissed or the action works; Activity keeps the technical text. Its second page, `DeliveryReportView`, shows the check of each exported file, which `BackgroundJob` holds as a `DeliveredFile`. Results show for a few seconds. A failure shows once: beside the button that started it if that is on screen, or in the status bar if not. The jobs list only marks the job as failed.
- **Live state.** Recording and On Air show on every tab and in the menu bar. The stop cue ends the recording and leaves the broadcast on, by setting.
- **Reels.** Play streams the export's own renderer and mixer at half size (`UnifyLivePlayer`), so styles, trims, transitions and music come from the same code. Pictures may be skipped, sound never is. An edit takes over while the reel plays. Full-Quality Preview renders at the export's size. A Reel refuses a clip with a speed change, hold or Silent shot, and says so.
- **Find Frames.** Export stays above the scroll and counts what it has saved. Expert controls are under Advanced. A second set in one folder is numbered.
- **Composite.** Title cards stay editable, on the picture and in the inspector. Export results show beside the Export button. In the preview, a retimed clip with a dissolve plays its edited sound through `CompositeEditedSoundPlayer`, built from the same plan as the export.
- **Composite drafts and live recovery.** `CompositeProject.appliedDraft` holds what the draft wrote. Compare Original is the project with those changes turned off; it is never saved, and ends before any edit or on leaving Compose. `ScreenFeedRecovery` allows one retry per failure, only when ScreenCaptureKit stops or errors. `ProjectRecordSetupWatch` tells a person's changes from Lutty's.
- **Hiding others.** With Hide Others on, only what a person has confirmed is shown. `CompositeRegions.frameRedaction` decides that for the preview and the export alike, and covers are solid. Detection compares every frame with the one before, looks closely where something appears, and shows a layout only between two looks that agree. Where too much moves to tell, it asks one question for the whole part. Each answer holds for its own part only. A different file clears them all, whether relinked or put at the same path. Its size and date (`fileRevision`) tell, so a copy of the same file keeps its answers. A frame still on screen from the part before shows only what both parts allow. A replayed workflow can turn Hide Others on, never off, and keeps its answers only for the file they were given about. An open question refuses the export. Nothing else may make a picture or movie from the recording: in the app `queueExportRun`, the frame actions and Cloud AI ask `rawPictureUnavailableReason`, and in a project the command line refuses `rawPictureCommands`. The scenario `composite_regions_cli` lists every command that writes files, and fails when a new one isn't sorted.
- **Cutting a whole take.** Each Composite recording keeps its cuts as `removedRanges`, in the recording's own time. `CompositePlanner` adds them to the file's own edits from Video, which don't change. Scenes, marks and later recordings move up. Music, backgrounds and stills play on uncut.
- **Cloud AI.** Off until it is turned on; saving a key doesn't turn it on. Setup suggests a US$20 monthly limit, and prices show before a quote.
- **Cinematic Focus** is hidden (`CinematicFocusFeature.isAvailable`) until it changes the picture.

## Timeline, layers, text, and delivery

**Collections** is the third page in Media, beside Media and Cull. It is saved in the project as `collections.json`, and its preview and export use the same renderer.

**Level Dialogue** writes ordinary shot volumes and uses Match Audio's speech measure, within ±9 dB and a −1 dBTP ceiling.

**Shot volume** is one control, `ShotVolumeControl`, shared by both inspectors and the transport popover. A volume-only edit never reloads playback. The line on the audio lane has a 24 pt grab zone and decides between volume and scrubbing after 3 pt. Reel and Composite lanes show a line that can't be dragged.

Manual moments store exact source times in records beside the grade. The timeline projects each range through retained footage and can draw separate fragments after cuts. The lane fits above the section strip and leaves the Media Tray anchored. Moment and timeline changes share the edit journal. Automation workflow version 4 interleaves moment operations with existing steps and validates each target's footage before saving a batch.

All edits remain attached to the workspace or media item. Crop and style masks use normalized source coordinates. Text uses normalized output canvas coordinates. Preview and export share the same render pipeline. Existing decisions load with an identity value for each new field.

| Feature | Interaction | Verification |
|---|---|---|
| Video cuts | Split at the playhead, select a segment, and press Delete. A default-on Ripple Delete toggle closes removed spans. With it off, excluded spans retain their timing and export as black and silence. | Split a fixture, remove its middle segment, verify duration and mapped playback positions in both modes. |
| Visual NLE Timeline | Shared projection (`Sources/LuttyCore/Timeline/NLETimelineModel.swift`, `SingleClipNLEAdapter`, `NLETimelineGeometry`) and reusable SwiftUI multi-lane canvas (`Sources/LuttyApp/Timeline/NLETimelineView.swift`, `NLEFilmstripCache`, `NLETimelineViewState`, `WorkspaceNLETimeline`) integrated into the single-clip tray (`WorkspaceTray`, `TimelineEditor`, `AudioTimeline`, `MomentsLane`) within Plan 56/57's fixed `lanesHeight`. Surfaces zoomable adaptive 1-frame–10s ruler, magnetic snapping, async LRU filmstrip thumbnails, speed-ramp sparklines, cut joins, active-only effect badges (click to jump/focus via `PaletteDestination.forInspectorSection` / `SegmentSpeedPopover`, `⌥`-click reversible undoable bypass), conditional Moments/Text/Focus Keyframe lanes, and audio gain envelopes, plus read-only `timeline inspect [--file PATH]` JSON output. | `NLETimelineTests` (geometry, 1×/2× snapping, adaptive ruler ticks, magnetic snap, hit-test precedence, active-only badges incl. Plan 14 `retouchOperations`, bypassed layers, audio envelope, `NLETimelineActionHandler`), `LayoutPreferencesTests` / `InteractionReducerTests`, `nle_timeline` CLI scenario, and `LUTTY_PARITY_STRICT=1 cli_parity`. |
| Titles and watermarks | The Text tab owns editable text overlays. A title card can cover the canvas with a color or overlay the current frame transparently. Text settings include font, size, color, opacity, alignment, position, and optional video timing. Preset tiles cover title cards, captions, lower thirds, notes, and watermarks. The selected preset remains editable. Watermarks apply across the item unless timed. | Render both background modes, change placement, and check text appears in final exports. |
| Picture | Keep crop and zoom. Add exposure compensation with an ISO-equivalent control, contrast, brilliance, saturation, and noise reduction. Reset adjustments without affecting crop or styles. | Compare changed pixels and confirm identity after reset. |
| Retouch Brushes | `Picture › Retouch` (`RetouchControls.swift`, `RetouchCanvas.swift`, `RetouchOverlayCursor.swift`, `WorkspaceRetouch.swift`, `RetouchBrushEngine.swift`, `RetouchDustDetector`) adds 12 Photoshop-style tools on stills and videos (Spot Heal, Healing Brush, Clone Stamp, Patch, Dodge, Burn, Sponge, Smooth, Blur, Sharpen, Clarity, Smudge, Red-Eye): Right-click/`⌥`-click manual donor picking & live donor overlay preview gated on manual-donor tools (Healing Brush, Clone Stamp), aligned/unaligned synchronized crosshairs, `picture.retouch.sourceTransform` (`LuttySectionRegistry`), `RetouchBakeCache` incremental GPU stroke preview (bypassed on `.isLog`/RAW/HDR with RAW/log-accurate `preStyleImage` donor preview), timed video ranges aligned through `FrameTransformStack`, `PortableEditRecipe` v9 (`.retouch`), `AutomationWorkflow` v17 (`retouchOperations`), and scoped `.retouch` shortcuts (`1`–`9`/`0`, `[`/`]`, `⇧[`/`⇧]`, `Space` play/pause on fitted video and pan when zoomed). | Continuous stroke & catmull dab coverage, Heal vs Clone vs Dodge/Burn HDR/P3 vs Sponge vs Detail/Red-Eye kernels, Spot Heal offset persistence, Recipe v9 & Automation v17 round-trips, still/video viewer-vs-export parity, and `retouch_brushes` CLI parity. |
| Video Stabilisation | `Picture › Stabilisation` (`StabilisationControls.swift`, video-only, `picture.stabilisation` disclosure + collapsed `picture.stabilisation.advanced` group) runs on-device Vision homographic/translational motion registration and optional 8-strip optical-flow rolling-shutter shear estimation (`StabilisationAnalyzer.swift`), caching raw per-frame tracks in `AnalysisCache` / `AnalysisArtifactStore` under feature `stabilisation.motion`. `StabilisationSolver` partitions by `TimelineTimeMap` and scene cuts, smooths with O(N) Voronoi time-weighted 3-pass VFR Gaussian filtering (`Smooth`) or locks to a reference pose (`Tripod`), computes inscribed constant segment zoom (`cropToFill` reusing crop margin, or `keepFullFrame`) with smoothed soft clamping under `maxZoom`, and surfaces a pre-zoom safe-area margin guide in `CropOverlay`. `FrameTransformStack` applies rolling-shutter `CIWarpKernel`, projective/similarity warp, and zoom ahead of Stage 2 geometry so Picture, Crop, Smart Masks, Style Brushes, Safe-Zone Guides, Preview, Export (`ProductionExport.Progress.analysing`, `< 85%` resolution warning, `poster-frame`), `PortableEditRecipe` v7, and `AutomationWorkflow` v14 stay sub-pixel aligned. | Synthetic `64×36` shake attenuation, rolling-shutter slant reduction, 0 black-border pixels across crops/geometry, cache reuse across timeline cuts, and preview-vs-export PSNR parity. |
| Depth Effects & Depth Mask | `Picture › Depth Effects` (`DepthEffectsControls.swift`, `picture.depth`, with `picture.depth.blur` and `picture.depth.haze`, `F` Pick Focus / `D` Depth View shortcuts) and `Styles › Mask › Depth` (`StyleLayerMaskRow.swift` + `DepthFocusOverlay.swift` via `FrameTransformStack`, shared `Grade.depthMap`, `Near`/`Mid`/`Far` presets, viewer **Pick**, timeline 4 pt coverage bar + cyan keyframe diamonds) run Plan 94 `ImageIODepthProvider` `"From camera"` disparity/depth or `DepthAnythingV2SmallF16` + streaming Vision optical-flow `.ldepth` v1 stabilization into Beer-Lambert haze and two-layer Vogel-disk bokeh ahead of `SceneRendering` (`postDepthBloom`, `AutomationWorkflow` v16, `PortableEditRecipe` v8, `BatchPanel` auto-foreground override, `lutty-cli depth …` & `mask set --kind depth`). | Preview-vs-export parity (`PSNR ≥ 42 dB`), S-Log3/`cameraRaw` scene parity, sloping-background `edgeProtect`, HDR/SDR `highlightBoost`, `.ldepth` corruption/LRU/merge tests, EXIF quadrant orientation, and `depth_effects` CLI parity. |
| Styles | Toggle whole-frame styles from their tiles and adjust each strength by scrolling over that tile or using the layer slider. Reorder layers and define regional masks with a brush or on-device Smart Masks (`Whole`, `Subject`, `Person` via Apple Vision; `StyleLayerMaskRow` + `SmartMaskSession`, `styles.layer.maskRefine` disclosure, `Viewer.RenderKey` matte/overlay invalidation, and media-switch `smartMattes` clearing). Both preview and export resolve identical CPU vImage-refined mattes via `preparedGrade`; video stage 1 holds one source frame across the clip. | Compare pixels inside and outside a mask, change layer order, inspect Ruby/Outline/Alpha overlays without leaking into export, and export a masked frame. |
| Target size | Accept a target size and derive a video bitrate after container and audio allowances. Estimate a compression ratio and label expected loss. Prefer reducing audio bitrate, dimensions, and frame rate at aggressive targets instead of starving a high-resolution video stream. Support mono, stereo, and no audio with an audio bitrate choice. | Check the budget and quality classification at several ratios, then measure real exports. |
| Batch | Select items in the Media Tray (any size, including Grid), apply Enhance, copied edits, a recipe or a workflow to the selection with one undo, then export every selected item with its committed edits in standard **Files** mode (`export-batch/`) or unified **Carousel** mode (`CarouselBatchPlan`, `4:5` / `3:4` / `1:1` frames with `FillMode` and collision-safe `ExportNames.allocateNumbered` / `allocateDirectory` into `export-carousel/`). CLI batches can take a media manifest, JSON recipe and settings files, and a dry run. | Export a mixed selection and check that each item gets the requested settings and a unique output path, plus unified frame dimensions and numbered prefixes in Carousel mode. |
| Workflow Graphs (v18) | `AutomationWorkflow` **v18** adds optional acyclic `WorkflowGraph` DAGs (`WorkflowCondition` compound `All`/`Any`/`Not` predicates across media kind/format, geometry/timing, metadata/EXIF/place/library filters, audio/cull/moments analysis, and edit state; `.ifElse`, `.switchRoute`, `.filter`, `.merge`, `.exportPreset`, `.step`, `.unify`, `.audioMatch`, and `.composite` nodes) evaluated identically by `WorkflowGraphEvaluator` for lock-free header/cache-only `automation dry-run` and branched `automation preview`/`apply`/`run` (with per-branch export routing, filter-out semantics, branch-scoped `applyAudioMatchSteps`, and undoable `WorkspaceHistory`), while preserving byte-identical serialization for linear v1–v17 workflows. In `LuttyApp`, **Workflows** (`AutomationPanel`) and **Batch › Apply › Workflow** (`BatchPanel` `workflowControls`) offer a **`List | Graph`** mode switch (`PaletteDestination.workflowGraph`) preserving Plan 57's anchored 378 pt right inspector and bottom `WorkspaceTray`: `List` mode displays indented inline branch pills (`WorkflowGraph.listTreeProjection()`), while `Graph` mode mounts interactive `WorkflowNodeCanvas` in the left stage column (snap-aligned dragging with alignment guides, port-to-port Bezier wiring, drop-node-onto-wire splicing via `spliceExistingNode`, `B` bypass / `⌘D` duplicate / `Delete` edge healing, Tidy Layout, Fit + corner mini-map, optional floating mini Preview card, clickable live **Preview Flow** wire count badges selecting routed files, active-file path highlighting, and **+ New from Template** starter workflows) beside registered `workflows.nodeInspector` (`WorkflowNodeInspectorView` + recursive 36-predicate `WorkflowConditionBuilder` with live sample evaluation) and `workflows.nodePalette` disclosures, with dedicated graph Undo/Redo routed through `HistoryDocument.workflowGraph`. | `WorkflowGraphTests` (cycle/depth/version validation, all 36 predicate operators, linear equivalence, mutation/tidy layout, dry-run/execution parity, 3 starter templates), `WorkflowNodeCanvasTests` (geometry, Bezier wire hit-testing, snap guides, fit/bounds, bounded undo stack, list tree projection, node splicing), `test_section_inventory.py --self-test`, and `automation_workflow_graph` / `command_palette` CLI parity. |
| Main export | Default to `export/` inside the source folder, or a dedicated numbered subfolder (`<stem>__carousel`) when **Carousel split** (`2–5` slides) is enabled on a 4:5 or 3:4 still. Individual clips and images keep their edits when exported from a multi-item selection. | Verify paths for workspace folders, direct file input, name collisions, and bit-for-bit unified strip-to-tile parity on split panoramas. |
| Record, Composite & Stream | Record (`⌘5`, pages `⌃1` and `⌃2`) captures camera, microphone and screen on one monotonic host clock (`session.json` v2 + optional Stage 4 global `⌃⌥` Carbon cue hotkeys and 30 Hz `pointer.ndjson` telemetry sidecar with configurable `showsCursor`). Live Setup Preview streams ScreenCaptureKit `SCStream` frames into screen slots via `RecordScreenPreview` (zero-copy `IOSurface` `CALayer`, shared `RecordScreenPreviewSupport` filter/config up to `3840×2160` @ 60 fps, self-window exclusion for `SCContentSharingPicker`, reference-counted release in `releaseMonitors()`, and `Scripts/record-tcc-check.sh` CLI vs `.app` TCC diagnostics) while `RecordMonitorPolicy` keeps monitors active across `⌘Tab` (`appActive == false`) during Capture and keeps Stream camera/screen video active in `.idle`/`.review` while On Air. Capture and Composite share the interactive Layout Studio (`RecordLayoutEditorCanvas`, `RecordLayoutPartsContent`, `RecordStylesContent`, `RecordLayoutStyle.swift`, `RecordLayoutAssetStore` persisted user styles/layouts & Capture layout state): six `CompositeSlotShape` masks rendered through `CompositeRenderer.shapePath(for:in:)` & inset borders, built-in and imported PNG/WebP/SVG/PDF alpha-cutout `VisualBorderSpec` frames rasterized into RGBA, backdrops (`none`, `frosted-glass`, `dark-card`), custom image/text `CompositeOverlayPart` layers in unified Z-order with shared CoreText rendering and `{title}`/`{camera}`/`{date}` tokens, Undo/Redo via `HistoryDocument.recordCapture` / `.composite` (`HistoryStatusItem`), Automation v12 `sceneID`-targeted `.layoutStudio` / `.partStyle` steps, Route A off-main asset preloading (`CompositeRender.preloadLayoutAssets`), **Continue in Composite**, **Quick Export**, Single-Recording Composite virtual sources (`CompositeSourceRegion`, `CompositeIgnoreRegion`) sharing one decoder across Route A (`CompositePlaybackEngine` `PlayerChannel`) and offline export (`CompositeRender` `SharedDecodeKey`) with `CompositeRenderer.prepareSourceImage` (`applyIgnoredRegions` `.blur`/`.cover` before native-time crop), pure `CompositeRegions` + Vision/AVFoundation `CompositeAnalysis` (`Scripts/composite_regions.py`), `CompositeRegionsEditor` + `.compositeRegions` Command Palette anchor, and `lutty-cli composite regions detect|list|set` / `composite new --recording`. **Shared Tray, Media Selector & Timeline Integration (Plan 64):** `WorkspaceSurface` (`RecordSection`, `RecordPhaseKind`, `TrayTransport.composite`/`.recordReview`, `TraySelectorRole.compositeSources`/`.recordAttachments`, `keepsPlayback(for:recordSection:)`, `historyDocument(page:recordSection:recordPhase:)`) and `PreviewLayout` host `CompositeTransportBar` + Plan 62 `CompositeNLEAdapter`-backed `CompositeTimeline` (`122 pt`) and `RecordReviewTransportBar` + collapsible `RecordReviewCueStrip` (`44 pt`) inside `WorkspaceTray`, retiring `CompositeStage`'s `204 pt` `sourcesBin` (covered by upgraded `CompositePanel` `record.composite.sources`) and removing inline `AVPlayerView` controls and phantom clip lanes on Capture/Stream. `MediaSelector` adds `.compositeSources`/`.recordAttachments` role badges, smart click/popovers without mutating off-screen `workspace.selection`, `Library \| Takes` scope, `In Composite` filter, `.onDrag` + `RecordCanvasSlotDropDelegate` slot drops, bidirectional selection scrolling, unified 10-action transport routing in `WorkspaceShortcuts`/`ShortcutContext`, `"Compose Selected in Record › Composite…"`, and `"Grade / Trim Source…"` → dismissible `"← Back to Composite"` round-trip cache invalidation, plus CLI `view layout --page/--record-section/--record-phase`, `composite sources add-selection`, and `record attach`. **Stream** (`StreamWorkspace`, `StreamPanel`/`StreamStage`, pure-Swift `VirtualDisplay` ObjC runtime `CGVirtualDisplay` backend with zero C targets or `Package.swift` changes and per-mode `serialNum` avoiding macOS 26 mode caching, `StreamOutputRouter` automatic fallback `virtualDisplay` → secondary `realDisplay` → `outputWindow`, off-`@MainActor` `LiveCompositor` `CADisplayLink`/`IOSurface` serial `renderQueue` reusing `CompositeRenderer` + `preloadLayoutAssets` + `VideoFrameGeometry` + `StreamFrameDeliveryHub`, `StreamOutputWindow` borderless `.readOnly` cover & aspect-locked window, `StreamVirtualDisplayExclusion` self-capture filtering, `StreamPointerGuard`, simultaneous **Record too** capture with `onVideoFrame` taps, `ExportAppDelegate` Off Air quit cleanup, `.recordStream` palette anchor, `Scripts/stream_check.py`, and `lutty-cli stream sizes|status|help`). | `PreviewLayoutTests`, `WorkspaceNavigationReducerTests`, `RecordMonitorPolicyTests`, `CompositeLayoutStudioTests` (`64×36` / `128×128` pixel parity), `CompositeRegionsTests` / `CompositeRegionsTestsMedia`, `StreamTests` (presets/validation/guides/router/placement/probe/exclusion/delivery/monitor policy), planner/session/pointer-log/Automation v12 fast tests, and `record_tray_integration` / `stream_cli` / `composite_cli` / `composite_regions_cli` / `record_cli` / `record_layout_studio_cli` CLI checks. |
| Per-Project Architecture (`.luttyproj`) | [Plans 101–104](../Plans/README.md) convert Lutty into a per-project macOS app backed by portable `.luttyproj` directory packages (`com.michaelburgess-d.lutty.project`), with `ProjectKind` (`.mediaEdit` Photo & Video, `.reel` Reel, `.composite` Talk & Composite, `.stream` Live Stream), `ProjectTabPolicy` adaptive rail/subtab visibility + optional helper toggles in `ProjectSettingsSheet`, `ProjectPackageStore` hardened POSIX package I/O + Continuous Auto-Save + `ScratchProjectManager` untitled sessions, opening `ProjectHubView` (housing `Load Examples`, `Add Media`, and `Recent Projects` with opt-in `interface.reopenLastProject`), `ProjectTopStripPill` switcher + Finder proxy icon, pinned project-aware `Export` tab (`ExportPanel`, `ReelExportView`, `CompositeExportView`, `UnifiedExportQueueView`, read-only Reel/Composite Export stages with passive `CanvasModeBar` and matching storyboard/composite timelines, `.exportReel`/`.exportComposite` section scopes), coherent domain-prefixed Undo/Redo & interactive History across tabs, `WorkflowRunScope` scoping, and full `lutty-cli --project PATH.luttyproj` (`project init\|info\|rename\|kind set\|tabs\|media\|consolidate\|save-as\|spawn\|export\|import\|validate`) parity. | `ProjectExportPlanTests`, `ProjectPackageStoreTests`, `LibraryStoreTests`, `ProjectSafetyTests`, `SettingsRegistryTests`, `project_lifecycle` & strict `LUTTY_PARITY_STRICT=1 cli_parity`, `test_section_inventory.py --self-test`, theme/accessibility/icon-only checks, and live 9-shot `lutty_ui.py project-tour` visual + AX verification. |
| Apply-Across-Files, Clean `Batch \| Workflows` & Deliverable-First `Export` | [Plans 114–117](../Plans/README.md) collapse seven overlapping edit-reuse paths into three orthogonal jobs backed by app-wide `CustomStyleStore` (`~/Library/Application Support/Lutty/Custom Styles/styles.json`, hybrid LUT + Texture + Adjustments with live current-frame thumbnails & whole-frame slider editability) and App+CLI shared `RecipeLibraryStore` (`~/Library/Application Support/Lutty/Recipes/*.lutty-recipe.json`), extend `PortableEditRecipe` to v10 (optional `.source` group) powering unified `Apply Edits to…` / `Paste Special` / `Batch › Copied Edits`, wire `AutoBias` honestly into `StyleControlsAuto` (`Auto Adjust` + `Enhance` picture steps) alongside `Normalise Source` with inline `EnhancePopover` step toggles, strip `Batch` down to one pinned `PrimaryActionHeader` with an inline Target Scope strip (`Enhance \| Copied Edits \| Recipe \| Match`) + quiet Export link while truly pinning `Workflows` (`+Picked` scope, sole Graph host, `+ Apply Saved Recipe` / `+ Apply Custom Style` nodes), and rebuild `.mediaEdit` `Export` around a 2-axis deliverable masthead (`Files \| Carousel \| Sets`) with auto-adapting presets, unified `Carousel` (`Split Panorama \| Multi-Slide`, honouring `ProjectExportDestination` & positive-polarity `Include Location (GPS)`), fixed Export Set sidecars/covers, rescued multi-file `High-FPS Conform`, Stage `Guides` HUD (`Safe-Zone Guide`, `3:4 Grid Crop`, `Profile Grid`), labelled `Frame ▾` capture, top-level `Preflight & Notes` + inline `Phone & Photos Handoff` across all project kinds, single `ExportPreviewStageLabel`, and live-config `Quick Export` (`⇧⌘E`). | `ReusableEditsTests`, `TutorialGuideTests`, `CLIParityTests`, full `Scripts/test.sh fast`, `Scripts/test_cli.py`, and all 5 static checks (`check_glossary`, `check_icon_only`, `check_theme_literals`, `check_accessibility`, `test_section_inventory`). |

### One preview area and a custom layout

The left column is content above one tray on every tab. Every tab except Unify (storyboard) and Record (its own capture stage) uses the shared preview: full-page surfaces (`WorkspaceSurface.fullPages` / `LuttyWorkspacePage`) are retired, and AI Generation and Workflows sit in the standard inspector beside the shared preview. `WorkspaceView` builds `WorkspaceTray` once, so it keeps its identity and playhead across tabs.

- **Layout preferences.** `LuttyCore.LayoutPreferences` holds the selector size (hidden, strip, rows or grid), the grid's share of the column, lanes, inspector, the Single or Multi arrangement, cells per page, `multiStyle` (`compare` / `profileGrid`) and `profileGridAspect` (`3:4` / `4:5` / `1:1`), the Info overlay's anchor, and the Instagram `safeZoneGuide` and `showReelGridCrop` framing guide toggles (`SafeZoneLayout` projects Reel, Story, and 3:4 profile-grid overlays via `PictureFit` and `FrameTransformStack` as view-only overlays excluded from exports and Grab Frame). The app stores it in `LuttySettings` and the CLI in its view state. `PreviewLayout` computes the column from it. The grid's height is a fraction of the whole column, so the selector never moves between tabs or between a still and a clip. Layout is a preference: it is not undoable and Automation does not record it.
- **Media Tray.** `MediaSelector` replaced `Filmstrip`, Batch's thumbnail grid, Composite's retired `204 pt` left `sourcesBin` sidebar, and their toolbars. The library filter lives on the selector, in a popover for Strip and Rows or a header for Grid. Unify (`.storyboardMembership`) and Record (`.compositeSources` / `.recordAttachments`, with `Library | Takes` scope, role badges, smart click/popovers, and drag-to-slot) share the same tray strip without mutating off-screen `workspace.selection`.
- **Multi preview.** `MultiPreview` shows either the comparison grid (`MultiPreviewLayout`, in shown order then hidden selected files) or the 3-column `ProfileGridView` (`ProfileGridLayout`, custom folder order persisted in `LibrarySnapshot.profileGridOrder`, bounded visible-viewport rendering, `MultiPreviewCell.Request` un-letterboxed aspect fill anchored by `ReelCover.gridCropRect`). Paused cells and stills use the Viewer's own render recipe with the committed grade at cell resolution. A test checks that it matches `ProductionExport.render` within 2/255. While playing, a cell grades a reduced copy of its source, while in Profile Grid video cells seek to their resolved `ReelCover` frame. The tray's transport drives every cell through the hooks at the end of `WorkspacePlayback.swift`. The current file's player stays the audio source unless a cell is soloed or mixed in. Crop, brush and Text-tab editing force Single, as do Picture with a current file and a current file that is not selected. Then the Controls overlay says why. A soloed or mixed-in cell plays its file's audio edits through the same mix as the main player. Captures use an in-memory default layout and never save layout changes.
- **Preview controls.** `PreviewControls` sit below the canvas on the right: at the end of a clip's transport row, or in their own 34 pt row (`PreviewLayout.controlsRowHeight`) for a still or an empty preview. They are plain borderless icons in the transport's style: Single | Multi, `EnhanceControl`, Clean Up, Expand Preview (the inspector toggle) and Full Screen. `PreviewInfoOverlay` is the one overlay. It is anchored at one of nine points, moves from its right-click menu, Settings, the View menu and the CLI, and hides while cropping.
- **Which files are in a project.** A folder brings its own files and takes them away again when another replaces it. Files the person added (`ProjectMediaRef.addedIndividually`) stay. Files they removed (`ProjectManifest.removedMedia`) are left out of every folder read, and keep their rows in `edits.sqlite`. Adding or removing is one step in `EditHistory`, which holds only where each file goes. A file's edits must be read before it enters the tray, or the next save writes a blank edit over them.
- **Hide and show.** The status line always shows outside full screen. Its left end holds `Revert Edits`, `Reset UI`, `History` (opening its popover anchored `.top`), `Jobs` (opening its `.top` popover with active/failure indicators), and the fixed region toggles (`Timeline`, `Media`, and `Inspector` on Unify), while the right `NavigationRail` holds tab navigation icons only. Status information and export progress are right-aligned. The Inspector toggle in the status line serves Unify (the only surface without preview controls), while every `stage` tab toggles the inspector via Expand Preview. Each eye shows whether its region is on screen, and a toggle keeps its place even when greyed out (Timeline for a still). A hidden region takes no height, and the lanes keep the column's full width. The Media Tray's 30 pt left column switches Strip, Rows and Grid and opens the filter.
- **Picture placement.** `PreviewLayout.pictureAnchor` chooses bottom alignment when the lanes or selector show, and centre alignment when neither shows or preview is full screen. `PictureFit` gives the viewer, Export preview and interactive overlays a consistent fitted frame. Horizontal centring and zoomed pan bounds use the same geometry in both layouts.
- **Inspector header.** `LuttyPaneMasthead` is one 60 pt row on every tab: the wordmark above the title, or above a grouped page's "Media | AI" title, on the left, and the tab art (up to 124 × 76 pt) on the right. The title is at the same place on every tab. Settings switches its sections with the same clickable words, "Keys | UI | Edit | AI" (`LuttyWordSwitcher`).
- **Inspector forms and sections.** `LuttyFormRow` puts a label at the leading edge and its control in a 150 pt (`LuttyTheme.fieldWidth`) value column at the trailing edge, so values line up down the pane. `LuttyPicker` (supporting an optional `accessibilityTitle`), `LuttyValueRow` and `LuttySlider` use it, alongside shared Slice F components in `EditorControls.swift` (`TrayIconGlyph`, `TrayIconButton`, `TrayIconMenu`, `LuttyRowNote`, `LuttyToggleRow`, and compact `LuttyInlineSliderRow`) and `SettingsRegistry`-backed rows (`LuttySettingToggleRow`, `LuttySettingPickerRow`, `LuttySettingSliderRow`) built on `SettingDescriptor` metadata helpers (`doubleSliderSpec`, `allowedIntChoices`, `choices`). Every subtitle is a `LuttyDisclosure`: a semibold title with a trailing chevron and a hairline under it. The section registry scopes Collapse All and Expand All to the current tab or Settings subsection. Reset UI clears every saved section state. A tutorial reveal can keep a targeted section open temporarily. Palette jumps and context actions still open the sections they need. Help keeps Tutorials and Feedback in the inspector, and completion opens Feedback with a recap and the exported file when present. AI Generation merges saved and active jobs into a **Jobs** inspector section (previewing the selected job's output or placeholder on the shared stage while keeping Clean Up's source on the canvas), and Workflows moves its draft (**Workflow**) and **Last Run** results into the inspector above Library, Record, Save, and Run. Media's **Browse | Cull** switcher uses icon-based `LuttySegments`, and `Missing Media` auto-rebinds relocated bundled samples, prunes unmodified unbundled `Sony-a7IV.ARW`, and offers confirmed **Remove** and **Clear Missing** actions. Shared pure `LuttyCore/Interaction/` reducers (`ShortcutContext`, `PaletteCatalog`, `WorkspaceNavigationReducer`) drive shortcuts, palette catalogs, and workspace navigation across both the app and CLI. Option surfaces are flat. Unselected is a hairline on the pane's own background. Selected is an accent outline over a faint tint, with a heavier text-coloured outline under Increase Contrast or Differentiate Without Color.
- **Settings, handoff & `@Observable` UI stores.** `LuttySettingsPanel` is inspector content with Shortcuts, UI, Editing and AI sections, injected directly with `ModelStoreController` rather than `@EnvironmentObject var workspace`. `LuttyDisclosure` saves each section's open state per user, and `LuttySettings.layout` is `private(set)` updated through `LuttySettings.setLayout(_:)`. High-frequency and layout UI state (`LayoutStore`, `EnhanceStore`, `StylePreviewStore` in `WorkspaceStores.swift`) runs on `@MainActor @Observable` stores owned by `Workspace` so layout, Enhance status, and style hover updates avoid triggering window-wide `ObservableObject` redraws. **Settings → Editing → Place Names** controls opt-in reverse geocoding through `PlaceNameStore` (persisted in `LibrarySnapshot.placeNames`, off by default, making zero network lookups while disabled or during captures). **Settings → Editing → Export & Photos** (`export.photosAlbum`, `export.copyCaptionAfterExport`) keeps `.addOnly` authorization by default when `albumName == nil`, requesting `.readWrite` only for a named destination album (with fallback to Recents on denial). **Export › Post Notes** (`export.notes`, `PostNotes.swift`) keeps caption & alt-text edits undoable (`EditHistoryNoteChange`) yet independent of `Grade` so `Revert Edits` preserves written copy, redacts raw note text in `description`/`debugDescription`, and writes collision-safe UTF-8 `.txt` sidecars atomically when enabled, while `ShareButton` (`NSSharingServicePicker`) shares only existing finished outputs. Developer mode puts `.devLabel` type names on the major components and never draws them in captures.

The edit pipeline reads and adjusts the source, applies creative style layers, crops, and then composites canvas-relative text. Video timing and overlays use the edited timeline so ripple cuts can shorten the result without modifying source media. File-size predictions are estimates. Report the actual byte count after encoding.
