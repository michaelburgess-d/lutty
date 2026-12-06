# Export and Batch

> **Status:** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

Carries the Export and Batch tabs' UI overhaul, taking the open UI slices of [plan 59](59-photo-and-video-export-presets-NEXT.md), [plan 85](85-instagram-carousel-and-split-panorama-NEXT.md), [plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md), [plan 87](87-instagram-presets-and-preflight-NEXT.md) and [plan 88](88-instagram-phone-handoff-NEXT.md), and coordinating with [plan 55](55-selection-batch-and-workflows.md) and [plan 00](00-ml-foundation-NEXT.md) (`ModelPreflight`).

---

## Why

The `tour-0.10.0` captures (`I-batch-export`, `L-complex-state`) show that Export and Batch pack rich delivery engines ([plan 59](59-photo-and-video-export-presets-NEXT.md) Photo/Video presets, [plans 85–88](85-instagram-carousel-and-split-panorama-NEXT.md) Instagram workflows, Export Sets, Batch Apply) behind collapsed, silent chrome and fragmented decision paths:

1. **Both tabs open silent.** Every disclosure in Batch and Export starts collapsed with no `detail:` summary (`shots/video-batch.png`, `shots/video-export.png`, `shots/photo-export.png`, `ax/complex-batch-selection--expanded-p1.txt`), so answering *"which files, which preset, where to?"* requires opening three sections and scrolling across three inspector pages.
2. **Export splits one decision across three sections and two competing buttons.** On expanded page 1 (`crops/video-export--expanded-p1--inspector.png`), `Export Set` looks like the primary button while the single-preset `Export` sits on page 3 below `Post Notes` (`crops/video-export--expanded-p3--inspector.png`). `Media scope` and `Destination` — the highest-risk choices — sit at the bottom of `Output Settings` with no counts and no filename preview.
3. **Photo | Video means two different things.** In Export it filters one preset grid and follows the current file; in Batch it edits one of two simultaneously live presets, defaults to Photo even while a video is current (`crops/video-batch--expanded-p2--inspector.png`), and hides the Video preset until tapped.
4. **Framing, crop, preset and text do not reconcile visibly.** A 9:16 cropped video and a 1:1 cropped photo both open under Feed 4:5 with unlabelled black padding and a watermark straddling the matte (`shots/complex-video-export.png`, `shots/complex-photo-export.png`), while preflight warnings sit two scrolls down. Batch has no export-framing preview at all (`shots/video-batch.png`), no aggregated preflight, and hides Carousel slide order behind a toggle pointing to Profile Grid.
5. **Batch Apply and Quick Export invite mode errors.** Batch's four Apply kinds are icon-only (`crops/video-batch--expanded-p1--inspector.png`), Apply counts can include skipped files, non-Enhance applies lack in-place Cancel, and `Quick Export` sits beside `Export` at equal visual weight without naming its payload or warning when it diverges from the visible settings.

---

## Patterns applied

This plan implements the shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md):

- [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder) — stateful starting sections (`Selection` when empty in Batch; `Export Presets` in Export), Level 1 `Recent` presets and `Quick Export`, Level 2 `Export Sets`, `Custom`, `Post Notes` and `Carousel`.
- [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) — pinned `Export` / `Quick Export` header on Export and pinned `Apply` / `Export` header on Batch with live `export plan` consequence lines, model preflight and blocking fix links.
- [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied) — always-populated configuration header summaries on every Batch and Export section, plus `"Exports this file with: …"` Edits summary line above Export.
- [UXP-4 Mode bar](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar) — passive stage label on Export and Batch export previews (`"Export preview · Feed 4:5 · 1080 × 1350 · padded"`).
- [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) — `Export which files` with live counts (`Current file`, `Selected files (n)`, `Shown files (x of y)`, `Picked files (n)`), explicit Batch Apply target counts, `Select All (n)` / `Select Shown (m)` / `Select Picks (k)` / `Clear`.
- [UXP-6 Status contract](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract) — live selection/filter scope renders in the **info area** under the inspector ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132); Batch Apply and cancellation confirmations appear in the **preview tray's** last-command read-out (UX-131).
- [UXP-8 Glossary and copy style](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style) — en-GB spelling; `When Shapes Differ` (`Fill Frame (crop)`, `Fit Whole Picture`, `Blurred Backdrop`, `Matte Colour`), `Preset` (Export & Batch only), `Shown files`, `Clear Filters`.
- [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable) — disabled zero-count scopes, disabled Framing note under Carousel split, missing-model preflight reasons, Batch preflight blockers.
- [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract) — visible `⋯` menu on saved preset tiles mirroring right-click Rename/Delete.
- [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs) — permanent text labels on Batch's four Apply kinds (`Enhance · Copied Edits · Recipe · Workflow`) and Selection action buttons.
- [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar) — numbered drag-and-keyboard (`⌥←`/`⌥→`) Carousel slide strip.
- [UXP-13 Preview truth](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth) — Batch reuses `exportPreviewPlan` when `Batch › Export` is open; Export overlays clearly separate crop edge from padding without rendering into output.
- [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output) — deciding-attribute preset subtitles, compact Print Size picker, uniform destination phrasing with example filename, payload-labelled Quick Export, crop-vs-preset reconciliation.

---

## Decisions applied

- **O-1 (First-visit disclosure, revises [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md)):** Batch opens `Selection` while the selection is empty; Export opens `Export Presets`. Later user expand/collapse choices are remembered; `Reset UI` returns to these starting sections.
- **O-9 / UXP-11 (Labels over glyphs):** Permanent short labels on Batch Apply kinds and Selection actions (no adaptive first-use-only chrome).
- **O-11 (Safe-Zone Guide home and default, revises [plan 84](84-instagram-safe-zones-NEXT.md)):** One global view setting, default `Off`, surfaced as the shared control in Picture › Guides ([plan 69](69-picture-tab-UI-NEXT.md), UX-117), Text and Export › Output Settings › Framing (not defaulted to `Follow Export Preset`).
- **O-12 (en-GB spelling):** British spelling across display strings (`Colour`, `Matte Colour`, `Normalise`, `Centre`, `Cancelled`, `Customise`, `Organise`).
- **O-18 (Tooltip style):** Title Case control names with 1–2 sentence body stating effect and scope/reversibility.
- **O-21 (Reset arrows at default):** Header `↺` arrows stay visible and dimmed at default with `"Nothing to reset"`.
- **OA-2 (Two-tray status contract):** Scope read-outs live in the **info area** (UX-132); Batch Apply undo confirmations live in the **preview tray** read-out (UX-131).

---

## Items

### UX-096 — Batch and Export say what will happen before you open anything

- **Sources:** `I-batch-export-01`, `OPEN_ISSUES#workstream-g-local-first-instagram-workflow-plans-8488`
- **Pattern:** [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) · [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied) · [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)
- **Severity:** critical · **Effort:** M
- **Experience change:**
  1. **Configuration header summaries (`detail:` slot, always shown per UXP-3):**
     - `Batch › Selection`: `"3 selected · 6 shown"` (or `"0 selected · 6 shown"`).
     - `Batch › Apply`: active kind (e.g. `"Enhance"`, `"Workflow: Warm Grade"`).
     - `Batch › Audio`: `"2 selected videos"` (or `"No videos selected"`).
     - `Batch › Match`: reference/target summary when configured.
     - `Batch › Export`: `"Photos → Web Crisp 2048 · Videos → YouTube 1080p"`, or the chosen Export Set name, or `"Carousel of 6 · Feed 4:5"`.
     - `Export › Export Presets`: chosen preset title (e.g. `"Instagram Feed 4:5"`).
     - `Export › Export Sets`: chosen set name (e.g. `"Video + Vertical + Poster"`).
     - `Export › Output Settings`: `"Current file · Beside source, in export/"`.
     - `Export › Post Notes`: `"Caption · Alt text"` when populated, blank when empty (UX-105).
     - Middle-truncate long summaries; put the full string in the tooltip.
  2. **Stateful starting sections (O-1):** Batch opens `Selection` while `batchSelection.isEmpty`; Export opens `Export Presets`. User choices are persisted thereafter; `Reset UI` restores these defaults.
  3. **Pinned primary action header above all disclosures (UXP-2):**
     - **Export:** prominent **Export** button + secondary **Quick Export: `<preset>`** (UX-105), with one live consequence line derived directly from `export plan`: *"Export · Feed 4:5 · Current file · Beside source, in export/"*.
     - **Batch:** pinned action header showing **Apply to N** + *"Enhance on 3 selected files"* and a second row **Export N** + *"Export 3: Photos (1) → Web Crisp 2048 · Videos (2) → YouTube 1080p · export-batch/ beside each source"*.
     - When blocked, the consequence line states the exact reason as a clickable link that opens and highlights the fixing section (e.g. *"Select files first — Selection"*).
- **Code anchors:**
  - `Sources/LuttyApp/BatchPanel.swift` (`BatchPanel.body` lines 34–57)
  - `Sources/LuttyApp/ExportPanel.swift` (`ExportPanel.body` lines 218–310)
  - `Sources/LuttyApp/WorkspaceExport.swift` (`exportPreviewPlan` and export plan helpers)
  - `Sources/LuttyApp/LuttySectionRegistry.swift` (starting sections for Batch and Export)
- **CLI, Automation and undo:** Summaries and pinned headers are read-only projections of `export plan`, so app and CLI (`lutty-cli export plan`) cannot disagree. Section open state is a UI preference outside edit history. Tutorial targets and section IDs remain valid.
- **Links:** Extends [plan 59](59-photo-and-video-export-presets-NEXT.md) and [plan 55](55-selection-batch-and-workflows.md).
- **Acceptance checks:**
  - Opening Batch or Export with all other sections collapsed immediately answers *which files, which preset, where to* in both the pinned header and every section's `detail:` summary.
  - Changing selection, preset, scope or destination updates the pinned consequence line live and matches `lutty-cli export plan`.
  - Clicking a blocked reason link (`Select files first — Selection`) opens and scrolls to `Selection`.

---

### UX-097 — One export decision, one Export button

- **Sources:** `I-batch-export-02`
- **Pattern:** [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) · [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)
- **Severity:** critical · **Effort:** M
- **Experience change:**
  1. **Single primary Export button in the pinned header:** Move the prominent **Export** button and secondary payload-labelled **Quick Export** (UX-105) into Export's pinned UXP-2 header (UX-096) so the primary action is visible in every expanded state. Retire the bottom `export.deliver` disclosure (`ExportPanel.swift:286`) while keeping `export.deliver` as a palette and tutorial alias pointing to the pinned header.
  2. **Task-ordered Export sections below the header:** **Export Presets** → **Output Settings** → **Export Sets** → **Post Notes** → **Export Queue**.
  3. **Task-ordered Output Settings:** Start with the output frame/format readout, then **Export which files** (UX-098) and **Destination** (UX-102), then the **Framing** group (UX-101), then format/codec/DPI/colour/audio details, metadata privacy toggles, and finally the single **Save Current Settings as Preset…** button (UX-106).
  4. **Export Sets as Level 2:** Start `Export Sets` collapsed until the user has exported a set. Add an explicit orienting first line: *"Exports every preset in the set; the preset chosen above is not used."* Label its action button **`Export Set (3 outputs)`** (live compatible/total count) so it never competes visually with single-preset **Export**.
  5. Keep single-preset Export and Export Set as distinct actions; update `exportScope` and `export` tutorial targets and command-palette jumps.
- **Code anchors:**
  - `Sources/LuttyApp/ExportPanel.swift` (`ExportPanel.body` lines 234–292, `export.deliver` line 286)
  - `Sources/LuttyApp/ExportSetsView.swift` (`ExportSetsControls` line 6)
  - `Sources/LuttyApp/TutorialGuide.swift` (`exportScope`, `export` targets)
- **CLI, Automation and undo:** No operation changes. Single-preset `export run` and set export remain distinct in app, Automation and CLI. `export.deliver` remains an alias target for palette and tutorials.
- **Links:** Extends [plan 59](59-photo-and-video-export-presets-NEXT.md).
- **Acceptance checks:**
  - Export's prominent `Export` button stays pinned at the top regardless of how many sections are expanded.
  - `Output Settings` presents frame readout → `Export which files` → `Destination` → `Framing` → format details → `Save Current Settings as Preset…`.
  - `Export Sets` starts collapsed on first visit, states that it ignores the preset tile above, and labels its button `Export Set (N outputs)`.

---

### UX-098 — Export scope visible, with counts

- **Sources:** `I-batch-export-03`
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** critical · **Effort:** M
- **Experience change:**
  1. **Rename and promote scope picker:** Rename `"Media scope"` (`ExportPanel.swift:255-264`) to **Export which files**, place it at the top of `Output Settings` (UX-097), and give it a style-sheet tooltip (UX-003).
  2. **Self-counting UXP-5 labels:** Relabel `AppExportScope` (`ExportPanel.swift:161-167`) rows with live counts sourced directly from `exportScopedURLs(for:)` (`WorkspaceInstagram.swift:20-27`):
     - **Current file**
     - **Selected files (3)**
     - **Shown files (4 of 6)**
     - **Picked files (2)**
     *(Do not offer `Whole folder`, since CLI has no such scope.)*
  3. **Explain zero counts (UXP-9):** Any row whose count is `0` is disabled with an inline reason: e.g. `"Selected files (0) — select files in the tray, or open Batch"`.
  4. **Cross-reference Export vs Batch:** Whenever scope ≠ `Current file`:
     - Update the pinned consequence line to name the scope and count (*"Export · Feed 4:5 · Selected files (3) · Beside each source, in export/"*).
     - Show a persistent line directly under the picker: *"Exports 3 files with Feed 4:5. For separate photo and video presets, use Batch › Export."* with a **Go to Batch** jump button.
     - Move the existing partial-skip compatibility notice directly under the picker.
     - In `Batch › Export`, add the mirror line: *"Exports the selected files. To export one file with framing and captions, use the Export tab."*
  5. Mirror the same live selection/filter scope in the **info area** ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), UX-132).
- **Code anchors:**
  - `Sources/LuttyApp/ExportPanel.swift` (`AppExportScope` lines 161–167, scope picker lines 255–264)
  - `Sources/LuttyApp/WorkspaceInstagram.swift` (`exportScopedURLs(for:)` lines 20–27)
  - `Sources/LuttyApp/BatchPanel.swift` (`exportSection`)
- **CLI, Automation and undo:** Display labels only. CLI `--scope current|selection|filtered|picked`, enum raw values and Automation recording are unchanged. Human-readable CLI output may adopt the same scope wording.
- **Links:** Extends [plan 55](55-selection-batch-and-workflows.md) and [plan 59](59-photo-and-video-export-presets-NEXT.md).
- **Acceptance checks:**
  - Every scope menu row shows a live count identical to `exportScopedURLs(for:)`, and zero-count scopes are disabled with an actionable reason.
  - Selecting `Selected files (3)` updates the pinned header consequence line immediately and renders the `Go to Batch` cross-reference.

---

### UX-099 — Presets distinguishable without hovering

- **Sources:** `I-batch-export-04`, `plan59-risks-1`, `plan87-risks-1`
- **Pattern:** [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output) · [UXP-1 Disclosure ladder](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Deciding-attribute second lines on preset tiles:** Rewrite 2-line tile subtitles so neighbouring presets differ at a glance (moving full pixel dimensions to the tooltip's first line):
     - Instagram Reel: `"9:16 · up to 60 fps · HDR option"` (no longer identical to Shorts)
     - Instagram Story: `"9:16 · 30 fps · photo or video"`
     - Shorts / TikTok: `"9:16 · high bitrate"`
     - WhatsApp 480p: `"480p · longer clips · ≤16 MB"`
     - Web Email: `"≤500 KB"`
     - Print: `"300 DPI · auto orientation"`
     Apply the same short subtitles after preset names inside `BatchGroupedPresetPicker` (`ExportPresetViews.swift:629`).
  2. **Level 1 `Recent` row:** After the first successful export, reveal a compact **Recent** row at the top of `Export Presets` (above `Social & Messaging`, saving scroll) holding the last two used presets, including Quick Export's. Hidden on first visit (Level 0).
  3. **Compact Print tile + `Print Size` picker:** Adopt [plan 59](59-photo-and-video-export-presets-NEXT.md) Risks §1's compact alternative: replace the four separate Print tiles (`print-4x6`, `print-5x7`, `print-8x10`, `print-a4`) with one **Print (300 DPI)** tile plus a **Print Size** segmented picker (`4×6 | 5×7 | 8×10 | A4`) in Photo `Output Settings` that writes the exact corresponding existing preset ID. This trims the Photo grid from 18 tiles to 15.
  4. Keep category headers (`Social & Messaging`, `Web & Portfolio`, `Print (300 DPI)`, `Masters & HDR`, `Custom & Saved`) as visible jump anchors.
- **Code anchors:**
  - `Sources/LuttyCore/ExportPresetCatalog.swift` (preset display subtitles)
  - `Sources/LuttyApp/ExportPresetViews.swift` (preset tile grid, `PhotoOutputSettingsView` line 217, `BatchGroupedPresetPicker` line 629)
  - `Sources/LuttyApp/WorkspaceExportPresets.swift` (recent preset tracking preference)
- **CLI, Automation and undo:** Preset IDs (`print-4x6`, `print-5x7`, `print-8x10`, `print-a4`, etc.), `export presets` JSON and Automation steps are unchanged; `Print Size` maps directly onto the four existing IDs. `Recent` is a preference outside edit history.
- **Links:** Extends [plan 59](59-photo-and-video-export-presets-NEXT.md) and [plan 87](87-instagram-presets-and-preflight-NEXT.md).
- **Acceptance checks:**
  - Instagram Reel, Instagram Story and Shorts / TikTok display distinct subtitles without hovering.
  - Photo grid shows 15 tiles with one `Print (300 DPI)` tile; changing `Print Size` in Output Settings selects the corresponding `print-*` preset ID for both export and Automation.
  - `Recent` appears above `Social & Messaging` only after the first completed export.

---

### UX-100 — Photo | Video means the same thing in Batch and Export

- **Sources:** `I-batch-export-05`, `plan59-where-it-lives`
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)
- **Severity:** major · **Effort:** S
- **Experience change:**
  1. **Always-visible dual summary in Batch:** Above the `Photo | Video` segments in `BatchFilesExportControls` (`ExportPresetViews.swift:486`), always render a two-line live summary — even at `0 selected`:
     - `Photos → Web Crisp 2048` (becoming `Photos (1) → Web Crisp 2048` once selected)
     - `Videos → YouTube 1080p` (becoming `Videos (2) → YouTube 1080p` once selected)
     Clicking either line switches the segment below to edit that preset.
  2. **Explicit segment label in Batch:** Label the Batch switcher **`Preset to edit:`** so users understand it edits one of two active presets rather than switching an exclusive mode. Keep Export's `Photo | Video` switch unlabelled (filtering current-file presets, with auto-follow).
  3. **Smart default segment in Batch:** When `batchSelection.isEmpty`, default `batchExportMediaMode` (`Workspace.swift:1107`) to the current file's kind; for a mixed selection, default to the majority kind (extending the existing single-kind auto-follow at `WorkspaceExportPresets.swift:381-389`). An explicit click still pins the user's choice.
  4. **Dual-preset annotation & plural fix:** Append `"(photo + video)"` once beside dual presets (`Feed 4:5`, `Story 9:16`, `WhatsApp`) in Batch's grouped menu so users learn one choice covers both kinds. Keep `"1 photo · 2 videos"` beside the segments, keep `"Export 3"` on the button, and fix the `"1 photos"` singular/plural bug in its tooltip (`"Queue 1 photo through … and 2 videos through …"`). Keep Poster Frame's existing `"JPEG / PNG still"` subtitle unchanged.
- **Code anchors:**
  - `Sources/LuttyApp/ExportPresetViews.swift` (`BatchFilesExportControls` lines 486–575, `BatchGroupedPresetPicker` line 629)
  - `Sources/LuttyApp/WorkspaceExportPresets.swift` (auto-follow lines 381–389, `batchMixedSummary` line 418)
  - `Sources/LuttyApp/Workspace.swift` (`batchExportMediaMode` line 1107)
- **CLI, Automation and undo:** UI state and labels only. `export batch` routing and CLI parity are unchanged.
- **Links:** Extends [plan 59](59-photo-and-video-export-presets-NEXT.md) Stage 2.
- **Acceptance checks:**
  - Opening `Batch › Export` on a video with 0 selected defaults to the `Video` segment and displays both `Photos → …` and `Videos → …` above `Preset to edit:`.
  - Clicking the `Photos → …` summary row switches to the Photo preset editor; tooltips read `"1 photo"` (not `"1 photos"`).

---

### UX-101 — A framing contract and preview for Export and Batch

- **Sources:** `I-batch-export-06` (grouping, labels, Batch preview; Safe-Zone home is UX-117 in [plan 69](69-picture-tab-UI-NEXT.md), stage label is UX-005 in [plan 65](65-ux-foundations-UI-NEXT.md))
- **Pattern:** [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output) · [UXP-13 Preview truth](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **One `Framing` subheading in `Output Settings`:** Place all framing controls together below `Export which files` and `Destination` (UX-097) in this order:
     1. **When shapes differ** picker + backdrop options
     2. Shared **Safe-Zone Guide** control (global view setting, default `Off`, per O-11 / UX-117)
     3. **Carousel split** (photos, [plan 85](85-instagram-carousel-and-split-panorama-NEXT.md)) or **Reel Cover** (video, [plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md))
  2. **Merge `Framing` and `Fill` into one picker — `When shapes differ` (UX-001):**
     - **Fill Frame (crop)** *(was Crop to Preset)*
     - **Fit Whole Picture** *(Keep Crop + Colour, with colour well; help: `"Solid bars"`)*
     - **Blurred Backdrop** *(Keep Crop + Blur; help: `"Blurred copy of the picture"`)*
     - **Matte Colour** *(Keep Crop + Matte, with border width and colour; help: `"Border frame"`)*
     Move `"Black pads a custom JPEG with its background"` out of Framing into Custom Photo where it applies.
  3. **No silent vanishing (UXP-9):** When `isCarouselSplitActive` (`WorkspaceCarousel.swift:24`) owns framing, keep a disabled row reading `"Framing is set by Carousel split"` instead of removing the control (`ExportPanel.swift:422-457`).
  4. **Cross-tab jump:** Place **`Edit Crop in Picture →`** beside `When shapes differ`, opening Picture's explicit crop entry ([plan 69](69-picture-tab-UI-NEXT.md), UX-059).
  5. **Passive stage labels & Batch export preview (UXP-4, UXP-13):**
     - On Export, display UX-005's passive stage label driven by `exportPreviewPlan`: `"Export preview · Feed 4:5 · 1080 × 1350 · padded"` (or `"· cropped"`).
     - On Batch, whenever `Batch › Export` is expanded, render the current file's export frame through the **same** `exportPreviewPlan` path in `Viewer.swift` (no second renderer), labelled `"Export preview · current file, 1 of 3 selected"`.
- **Code anchors:**
  - `Sources/LuttyApp/ExportPanel.swift` (Framing/Fill rows lines 421–457, Output Settings order lines 245–285)
  - `Sources/LuttyApp/WorkspaceExport.swift` (`exportPreviewPlan` lines 15–45)
  - `Sources/LuttyApp/WorkspaceCarousel.swift` (`isCarouselSplitActive` line 24)
  - `Sources/LuttyApp/Viewer.swift` (`exportPreviewPlan` stage rendering)
  - `Sources/LuttyApp/BatchPanel.swift` (`batch.export` expanded state driving Batch preview)
- **CLI, Automation and undo:** Reuses existing `exportAspect` / `exportFill` values and `exportPreviewPlan`; CLI flags and Automation steps are unchanged (CLI help adopts the glossary words). Passive stage labels never render into export or Save Frame.
- **Links:** Extends [plan 85](85-instagram-carousel-and-split-panorama-NEXT.md), [plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md) and [plan 87](87-instagram-presets-and-preflight-NEXT.md); shares Safe-Zone control with [plan 69](69-picture-tab-UI-NEXT.md) (UX-117).
- **Acceptance checks:**
  - `When shapes differ` exposes all four glossary options with plain-outcome help lines and maps cleanly onto `exportAspect`/`exportFill`.
  - Enabling Carousel split shows the disabled `"Framing is set by Carousel split"` row instead of hiding Framing.
  - Expanding `Batch › Export` switches the stage to the current file's pixel-exact `exportPreviewPlan` with the `"Export preview · current file, …"` passive label; collapsing `Batch › Export` restores the normal edit preview.

---

### UX-102 — Destination visible, with an example filename

- **Sources:** `I-batch-export-07`
- **Pattern:** [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)
- **Severity:** major · **Effort:** S
- **Experience change:**
  1. **One destination phrasing everywhere** (Export, Batch, Quick Export caption and pinned consequence line; matching Unify UX-045 and Record UX-114):
     - No custom folder chosen: `"Beside each source, in export/"` (Export) or `"Beside each source, in export-batch/"` (Batch).
     - Custom folder chosen: `"Folder: Deliveries (…/Client A)"` with the full POSIX path in the tooltip (replacing the head-truncated absolute path at `ExportPanel.swift:527-553`).
     - Bundled examples: `"Documents/export/ (examples live inside the app)"` (matching `WorkspaceExport.swift:61-67`).
  2. **Example filename & collision rule:** Directly under `Destination` in both Export and Batch, show one live example derived from the first job of `export plan`: `"e.g. Pacific-Ocean-Stereo_feed-4x5.mp4"` (or `"3 files, e.g. …"` for multi-file scopes and Export Sets), followed by the verified collision rule from the export writer (e.g. `"Existing files are kept; new files get a suffix"` — confirm exact writer behaviour before shipping).
  3. **Explicit Destination row in Batch:** Add a clear read-only row in `Batch › Export`: `"Destination: export-batch/ beside each source (fixed for Batch)"` so the absence of `Choose Folder` reads as intentional rather than missing.
  4. Place `Destination` directly below `Export which files` at the top of `Output Settings` (UX-097).
- **Code anchors:**
  - `Sources/LuttyApp/ExportPanel.swift` (Destination block lines 527–553)
  - `Sources/LuttyApp/WorkspaceExport.swift` (default folder resolution lines 47–67)
  - `Sources/LuttyApp/BatchPanel.swift` (`exportSection`)
  - `Sources/LuttyCore/ProductionExport.swift` (`export plan` filename generation & collision rule)
- **CLI, Automation and undo:** Display only; no behaviour change. Example filenames must come from `export plan` (including `user:` preset slug sanitisation) so app and CLI filenames match byte-for-byte. *(If a user-chosen folder is ever added to Batch later, it will require a matching `export batch` CLI flag.)*
- **Acceptance checks:**
  - Export, Batch, Quick Export and pinned consequence lines all use the standardised destination wording.
  - The example filename matches the exact file written by `export run` / `export batch`, including `user:` saved presets.

---

### UX-103 — One Apply-to-selection family

- **Sources:** `I-batch-export-08` (parts a and c; Enhance live summary is UX-028 in [plan 66](66-transport-and-preview-UI-NEXT.md))
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major · **Effort:** S
- **Experience change:**
  1. **Permanent text labels on Batch Apply kinds (UXP-11):** Label all four `BatchApplyKind` segments (`BatchPanel.swift:6-15`) permanently: **Enhance · Copied Edits · Recipe · Workflow**, each with a style-sheet tooltip (UX-003):
     - `"Enhance — auto-correct each file on its own."`
     - `"Copied Edits — paste the edits you copied from one file."`
     - `"Recipe — apply a saved edit snapshot."`
     - `"Workflow — run recorded steps."`
  2. **Family orientation lines:** Open `Batch › Apply` with *"Commits edits to the selected files. One Undo reverses an Apply."* Open `Batch › Audio` and `Batch › Match` with *"Also commits to the selected files, like Apply above."*
  3. **Target-naming Apply button & blocking link (UXP-5, UXP-9):** Label the button **`Apply to 3 selected files`** (appending `"(1 hidden by filters)"` whenever hidden files are included, and reflecting UX-286's eligible count). Keep `"Select files first."` when empty and make it a clickable link that opens `Selection`.
  4. Display Enhance's live `"Will run: …"` summary and `Change in Settings →` jump here from [plan 66](66-transport-and-preview-UI-NEXT.md) (UX-028).
  5. Keep `Audio` and `Match` as separate sections (folding `Match` stays deferred to Plans 91/92; never fold `Audio`, whose measurement sheet differs).
- **Code anchors:**
  - `Sources/LuttyApp/BatchPanel.swift` (`BatchApplyKind` lines 6–15, `applySection` lines 168–215, `audioSection` / `MatchBatchControls` lines 47–51)
- **CLI, Automation and undo:** Labels and orientation copy only. CLI `edit enhance`, `edit copy-from`, `edit recipe`, `automation apply`, Match Audio and Match stay separately addressable with one-Undo and Automation parity intact.
- **Links:** Extends [plan 55](55-selection-batch-and-workflows.md) and [plan 91](91-copy-paste-edits.md).
- **Acceptance checks:**
  - All four Apply segments display readable text labels (`Enhance`, `Copied Edits`, `Recipe`, `Workflow`) and tooltips in 340–378 pt widths.
  - `Apply`, `Audio` and `Match` show the unifying family lines; clicking `"Select files first."` expands `Selection`.

---

### UX-104 — Select All vs Select Shown, named

- **Sources:** `I-batch-export-09`, `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55`
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-11 Labels over glyphs](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)
- **Severity:** minor · **Effort:** S
- **Experience change:**
  1. **Labelled selection buttons with counts (UXP-11):** Give the selection row (`BatchPanel.swift:101-115`) permanent short labels with live counts: **Select All (12)**, **Select Shown (6)**, **Select Picks (2)** and **Clear** (adaptive first-use-only labels are not adopted). Keep `Select All`'s tooltip explaining `"including files hidden by filters"`.
  2. **Filter-aware count & Clear Filters:** When any filter is active, read `"3 selected · 6 shown of 12"`, followed by `"1 selected file is hidden by filters"` when relevant, with an inline **Clear Filters** button calling `clearAllMediaFilters()` (UXP-5, [plan 67](67-media-library-and-culling-UI-NEXT.md) UX-036).
  3. **`Select Picks (n)` in Batch:** Enable `Select Picks (n)` whenever picked items exist, using the exact same Pick definition as `--scope picked` and Cull's `selectPicksForBatch()` (`WorkspaceCull.swift:110`), eliminating the round-trip to Media › Cull.
  4. **Visual grouping:** Place `Sort` and `Group by` below a subtle divider labelled **Arrange** (`BatchPanel.swift:117-120`) so membership actions stay grouped apart from display ordering.
- **Code anchors:**
  - `Sources/LuttyApp/BatchPanel.swift` (`selectionSection` lines 78–139)
  - `Sources/LuttyApp/WorkspaceCull.swift` (`selectPicksForBatch` line 110, `clearAllMediaFilters` line 92)
- **CLI, Automation and undo:** Selection is UI state outside undo and Automation; CLI selection and `--scope picked` semantics are unchanged. If `Select Picks` is registered in the command palette, add an unassigned `ShortcutAction`.
- **Links:** Extends [plan 55](55-selection-batch-and-workflows.md) and [plan 51](51-batch-culling-NEXT.md).
- **Acceptance checks:**
  - `Batch › Selection` renders `Select All (N)`, `Select Shown (M)`, `Select Picks (K)` and `Clear`, with `Sort` and `Group by` separated under `Arrange`.
  - Clicking `Select Picks (K)` selects the exact same set as `media cull` / `--scope picked`.

---

### UX-105 — Quick Export shows its payload; Post Notes scoped

- **Sources:** `I-batch-export-11`, `OPEN_ISSUES#workstream-e-cli-parity-probes-settings-registry-and-workflow-additions`, `plan88-export-post-notes`
- **Pattern:** [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output) · [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)
- **Severity:** major · **Effort:** S
- **Experience change:**
  1. **Payload-labelled Quick Export:** Keep `export quick`'s exact replay contract, but move **Quick Export** to secondary weight beside the prominent **Export** button in Export's pinned header (UX-097) and label it with its stored payload: **`Quick Export: Feed 4:5`**. Use UX-102's destination phrasing in its caption, and apply the same dynamic label to `Lutty Tools › Quick Export` in the menu bar. Keep it hidden until `lastExport` exists (Level 1).
  2. **Divergence warning:** Whenever the visible preset, scope or destination differs from `lastExport`, show a concise warning line beneath the pair: *"Quick Export repeats Feed 4:5 · Current file. Export uses the settings above (YouTube 4K)."*
  3. **Preset-appropriate Post Notes ([plan 88](88-instagram-phone-handoff-NEXT.md)):** Display Instagram character/hashtag counters (`0 / 2,200`, hashtag count, `Alt Text 0 / 100`) **only** when a social preset is active; Print, Web and Master presets show plain Caption and Alt Text fields with no social limits. Set the `Post Notes` collapsed header `detail:` to `"Caption · Alt text"` when filled and blank when empty.
  4. **Per-file scope note & placement:** Add one scope line inside `Post Notes`: *"Notes are saved per file. With several files, each keeps its own notes and gets its own sidecar."* Keep `Post Notes` below `Export Sets` (UX-097) so notes never interrupt settings → export.
- **Code anchors:**
  - `Sources/LuttyApp/ExportPanel.swift` (Quick Export & Post Notes lines 555–597)
  - `Sources/LuttyApp/LuttyApp.swift` (`Lutty Tools › Quick Export` menu item)
- **CLI, Automation and undo:** UI labelling only. `export quick` semantics, menu command ID and per-asset notes storage are unchanged.
- **Links:** Extends [plan 87](87-instagram-presets-and-preflight-NEXT.md) and [plan 88](88-instagram-phone-handoff-NEXT.md).
- **Acceptance checks:**
  - After exporting Feed 4:5 and selecting YouTube 4K, the header displays prominent `Export` beside secondary `Quick Export: Feed 4:5` and the divergence warning beneath them.
  - Switching between an Instagram preset and `Print (300 DPI)` / `Video Master` toggles the 2,200 / 100 counters cleanly.

---

### UX-106 — Custom and saved presets discoverable; Export Set skips named

- **Sources:** `I-batch-export-12`, `plan59-stage3`
- **Pattern:** [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output) · [UXP-10 Command and menu contract](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)
- **Severity:** minor · **Effort:** M
- **Experience change:**
  1. **Visible `⋯` on saved presets:** Add a visible **`⋯`** overflow button on each saved user-preset tile opening the same `Rename…` / `Delete` menu as right-click (`ExportPresetViews.swift:201-213`), keeping right-click intact (UXP-10).
  2. **Single Save-as-Preset button:** Keep one **`Save Current Settings as Preset…`** button at the foot of `Output Settings` (`ExportPanel.swift:268-279`). In `Custom & Saved`, replace the duplicate button with a subtle scroll-jump link: `"Save current settings as a preset ↓"`.
  3. **Custom selection feedback:** Choosing `Custom Photo` or `Custom Video` expands `Output Settings` once (opening a disclosure, never entering a mode) and prefixes its header with `"Custom — set format and size here"`.
  4. **Named Export Set skips & filtered picker:** Replace count-only Set skip text with exact member names derived from the queue's compatibility check: *"Poster Frame will export. Skipped for photos: YouTube 1080p, Instagram Reel."* Filter the Set picker by the active `Photo | Video` switch, with an **All sets** escape option.
  5. **Honest built-in Set fork:** Retitle `Edit…` on built-in Export Sets to **`Copy & Edit…`** so users choose to fork a copy rather than discovering it after clicking. Combine with UX-096's Set header summary and UX-097's `Export Set (N outputs)` button label.
- **Code anchors:**
  - `Sources/LuttyApp/ExportPresetViews.swift` (saved preset tiles lines 201–213)
  - `Sources/LuttyApp/ExportPanel.swift` (duplicate Save button lines 268–279, `Output Settings` header)
  - `Sources/LuttyApp/ExportSetsView.swift` (`ExportSetsControls` lines 6–180, built-in `Edit…` fork)
- **CLI, Automation and undo:** Saved preset storage (`ExportPresets.json`, `user:<slug>` IDs) and CLI `export presets save|rename|remove` are unchanged. Skip names derive from the same compatibility logic used by the queue.
- **Links:** Extends [plan 59](59-photo-and-video-export-presets-NEXT.md) Stage 3.
- **Acceptance checks:**
  - Saved preset tiles show a `⋯` button offering `Rename…` and `Delete` (matching right-click).
  - Only one `Save Current Settings as Preset…` button exists; clicking the link in `Custom & Saved` scrolls to it.
  - Viewing a mixed Export Set on a photo lists the exact skipped video preset names, and built-in sets offer `Copy & Edit…`.

---

### UX-107 — Export reconciles crop, preset and text

- **Sources:** `L-complex-state-10` (automatic preselection and padding hatch excluded per TRIAGE §8.1)
- **Pattern:** [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output) · [UXP-3 What's applied](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Crop-vs-preset badge & remedy strip (no silent cross-tab change):**
     - When the current file's committed crop matches a preset's aspect ratio, badge that tile **`Matches your 9:16 crop`** (or `1:1`, etc.).
     - When the active preset differs from the committed crop, display a one-line reconciliation strip directly under `Export Presets`: *"Crop 9:16 meets preset Feed 4:5 — [Use Reel 9:16] [Fit Whole Picture] [Edit Crop in Picture]"*.
     *(Do not auto-preselect a preset silently on entry.)*
  2. **Promote preflight notes ([plan 87](87-instagram-presets-and-preflight-NEXT.md)):** Move `InstagramPreflight` notices (`InstagramPreflight.swift:28`) from page 2 of `Output Settings` into a compact preflight strip directly under `Export Presets`, and repeat any blocker in the pinned consequence line (UXP-2).
  3. **Text-in-matte check & remedy:** Detect when any active text overlay / watermark intersects the padded matte area and surface a preflight row: *"Watermark sits in the padded area — it will move if you change framing"* with a one-click **`Re-anchor Text to Crop`** button (undoable Text edit).
  4. **In-canvas hairline legends:** Pair UX-005's passive Export stage label with two subtle hairline legends on the preview canvas: **`Your crop 9:16`** on the cropped picture edge and **`Fill`** on the padded margin. Never render into export or Save Frame.
  5. **Edits summary above Export buttons (UXP-3):** Render UX-004's Edits line in the pinned header above `Export` / `Quick Export` whenever the file has edits: *"Exports this file with: 3 style layers · 9:16 crop · 2 text layers · edited timeline (10.0 s)"*, with each segment jumping to its owning tab and section.
- **Code anchors:**
  - `Sources/LuttyCore/InstagramPreflight.swift` (`InstagramPreflight` line 28)
  - `Sources/LuttyApp/ExportPanel.swift` (Export Presets strip, pinned header Edits summary)
  - `Sources/LuttyApp/Viewer.swift` (`exportPreviewPlan` hairline legends)
  - `Sources/LuttyApp/TextOverlay*` (re-anchor text to crop undoable transaction)
- **CLI, Automation and undo:** `[Use Reel 9:16]` is a normal preset choice; `Re-anchor Text to Crop` is a standard undoable Text edit recorded by Automation and visible via CLI text-overlay commands. Preflight findings come from shared `InstagramPreflight` matching `lutty-cli export plan`. Hairline legends never render into output.
- **Links:** Extends [plan 87](87-instagram-presets-and-preflight-NEXT.md) and [plan 59](59-photo-and-video-export-presets-NEXT.md).
- **Acceptance checks:**
  - Opening Export on a 9:16 cropped video with Feed 4:5 selected badges `Instagram Reel` as `Matches your 9:16 crop`, displays the reconciliation strip and preflight notes directly beneath `Export Presets`, shows the `Your crop 9:16` / `Fill` legends on canvas, and shows `"Exports this file with: …"` in the header.
  - Clicking `Re-anchor Text to Crop` moves the watermark cleanly inside the crop, records one undo step and removes the warning; `⌘Z` restores it.

---

### UX-215 — Check required models before Batch and Workflow runs

- **Sources:** `plan00-secondary` (Batch and Automation preflight, `"Download Required Models · 144 MB"`), `plan00-integration` (`ModelPreflight`)
- **Pattern:** [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header) · [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Shared `ModelPreflight` helper:** Before a Batch apply/export or a Workflow run starts (especially for unbundled builds or future >100 MB models such as Whisper), inspect the queued steps/edits against installed models.
  2. **Header preflight & download action (UXP-2):** When models are missing, show them with total download size directly in the primary action header: *"Needs Subject Masks model (94 MB) — [Download Required Models · 94 MB]"*.
  3. **Honest partial-vs-full blocking (UXP-9):**
     - If every target file requires a missing model, disable `Export` / `Apply` / `Run` with that exact reason.
     - If only some files require it, keep the button enabled and state what will be skipped: **`Export 8 of 12 — 4 need the model`**.
     - When offline, state: *"Offline — connect to download, or remove the Click mask step."*
  4. Share this component directly with Workflows ([plan 63](63-visual-workflow-node-editor-UI-NEXT.md)).
- **Code anchors:**
  - `Sources/LuttyCore/ML/` (new `ModelPreflight` evaluator alongside `ModelStore`)
  - `Sources/LuttyApp/BatchPanel.swift`, `Sources/LuttyApp/ExportPanel.swift`, `Sources/LuttyApp/AutomationPanel.swift` (primary action header preflight hook)
  - `Sources/LuttyCLI/` (`export batch` and `automation run` preflight check)
- **CLI, Automation and undo:** Model downloads are not edits. CLI `export batch` and `automation run` run the same `ModelPreflight` and fail early with a structured `model-missing` error naming the `lutty-cli models fetch …` command to run.
- **Links:** Extends [plan 00](00-ml-foundation-NEXT.md), [plan 59](59-photo-and-video-export-presets-NEXT.md) and [plan 63](63-visual-workflow-node-editor-UI-NEXT.md).
- **Acceptance checks:**
  - Simulating a missing model in a Batch or Workflow target displays the size and `[Download Required Models · …]` in the header and blocks or reports exact skip counts cleanly.
  - Offline state displays the offline remediation message; CLI fails early with the structured error and `models fetch` hint.

---

### UX-250 — Batch preflight: aggregated counts and a per-file list

- **Sources:** `plan87-where-it-lives`, `OPEN_ISSUES#workstream-g-local-first-instagram-workflow-plans-8488` (Milestone 1 Deferred: aggregated per-item batch preflight warning counts)
- **Pattern:** [UXP-9 Explain the unavailable](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable) · [UXP-15 Destination-first output](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)
- **Severity:** minor · **Effort:** M
- **Experience change:**
  1. **Aggregated preflight strip in `Batch › Export`:** Beneath Batch's preset selection (matching UX-107's strip in Export), render one live summary line computed from `InstagramPreflight` across all selected targets: e.g. *"Preflight: 2 Stories over 60 s · 1 photo may exceed 8 MB · 3 skipped (stills, Reel preset)"*, using existing warning/info severity icons.
  2. **Expandable per-file breakdown:** Clicking the strip expands a per-file list (filename, finding, action) with **`Show File`** (sets that file as Current in preview) and any one-click remedy per row plus **`Apply to All`** (e.g. **`Fit under 8 MB`** for oversized stills).
  3. **Blockers in pinned header:** Repeat blocking findings in Batch's pinned consequence line (UX-096) and disable `Export` with the reason (*"All 3 selected files are stills — Instagram Reel needs video"*).
  4. Recompute reactively whenever selection, presets or framing settings change.
- **Code anchors:**
  - `Sources/LuttyCore/InstagramPreflight.swift` (`InstagramPreflight` line 28)
  - `Sources/LuttyCore/ProductionExport.swift` (`preflight` evaluation lines 2255–2270)
  - `Sources/LuttyApp/BatchPanel.swift`, `Sources/LuttyApp/ExportPresetViews.swift` (Batch preflight strip)
- **CLI, Automation and undo:** Preflight is read-only; `Fit under 8 MB` toggles the existing export setting. Counts derive from `export plan`'s per-file `preflight` array so `lutty-cli export batch --dry-run` / `export plan` match the UI.
- **Links:** Extends [plan 87](87-instagram-presets-and-preflight-NEXT.md); mirrors UX-107 and feeds UX-096.
- **Acceptance checks:**
  - Selecting a mix of >60 s videos, >8 MB stills and incompatible files under Instagram presets shows accurate aggregated counts, expands to per-file rows with `Show File` and `Fit under 8 MB` (`Apply to All`), and matches CLI `export plan` preflight output.

---

### UX-251 — Carousel slide order visible and editable where the carousel is made

- **Sources:** `plan85-risks` (slide order in Batch), `plan86-profile-grid` (drag to reorder, Grid Order, Reset to Library Order), `plan85-batch-carousel-mode`
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-12 Gesture grammar](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Numbered slide strip in `Batch › Export` Carousel mode:** Replace the blind ordering behind `"Use Profile Grid Order"` (`CarouselExportControls.swift:144`) with an inline horizontal strip of numbered thumbnails (`01`, `02`, `03` …), each cropped to the active carousel aspect ratio so users audit slide order and framing together.
  2. **Direct reorder (UXP-12):** Drag tiles horizontally within the strip to reorder; support keyboard reordering with **`⌥←`** and **`⌥→`** on the focused slide.
  3. **Order source picker:** Place one labelled picker above the strip — **Library Order · Profile Grid Order · Custom** — replacing the `"Use Profile Grid Order"` checkbox. Dragging switches the picker to `Custom`; place **`Reset to Library Order`** beside it.
  4. **Consequence line & shared order:** Reflect the order in Batch's pinned header (*"Carousel of 6 · Feed 4:5 · Custom order · 01_… to 06_…"*). Share the same per-folder order store with Profile Grid ([plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md)) so reordering in either updates both, and state this in both tooltips. Keep the existing 1-item and >20-slide warnings beside the strip.
- **Code anchors:**
  - `Sources/LuttyApp/CarouselExportControls.swift` (`BatchCarouselExportControls` lines 95–180, order toggle line 144)
  - `Sources/LuttyApp/WorkspaceCarousel.swift`, `Sources/LuttyCore/CarouselExport.swift`
- **CLI, Automation and undo:** Slide order is a per-folder export preference shared with Profile Grid (not undoable, matching Plan 86). Pass the explicit ordered URL list to export; flag CLI `export batch --carousel --order FILE…` (or order file) for [plan 95](95-cli-parity-pass.md) if not yet present.
- **Links:** Extends [plan 85](85-instagram-carousel-and-split-panorama-NEXT.md) and [plan 86](86-instagram-grid-and-reel-cover-preview-NEXT.md).
- **Acceptance checks:**
  - Switching `Batch › Export` to Carousel renders numbered, aspect-cropped slide tiles `01…N`.
  - Dragging tile `03` before `01` (or pressing `⌥←`) switches order to `Custom`, updates Profile Grid order and updates exported slide numbering (`01_…`, `02_…`).
  - `Reset to Library Order` restores library order cleanly.

---

### UX-286 — Batch Apply runs: honest count, progress and Cancel in place, and a report for this run

- **Sources:** `OPEN_ISSUES#one-selection-batch-and-workflows-plan-55` (Recipe Apply busy state; Batch run report; Apply count for Copied Edits; Stale workflow choice; Workflow cancel in place)
- **Pattern:** [UXP-5 Scope and target grammar](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar) · [UXP-2 Primary action header](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header)
- **Severity:** major · **Effort:** M
- **Experience change:**
  1. **Honest eligible counts:**
     - `Copied Edits`: count excludes the copy source itself (e.g. **`Apply Copied Edits to 4 files`** with `"(source skipped)"` in the tooltip rather than counting the whole selection at `BatchPanel.swift:203`).
     - `Recipe` and `Workflow`: count only eligible files and name skipped kinds inline (e.g. `"Apply to 4 files (2 stills skipped)"`).
  2. **In-place progress and Cancel for every Apply kind:** While `Recipe` (including Auto Frame analysis), `Copied Edits` or `Workflow` runs — not only `Enhance` (`BatchPanel.swift:295`) — replace the Apply button with live progress (`"Applying… 3 of 12"`) and a **`Cancel`** button beside it. Give `Workflows › Run` ([plan 63](63-visual-workflow-node-editor-UI-NEXT.md)) the exact same pair. Cancelling commits nothing, records nothing, and posts `"Cancelled — no files changed"` in the preview tray read-out (and still tracks the job in `Jobs` per UX-285).
  3. **Scoped Batch run report:** `Batch › Apply › Workflow` displays only the report from a run started there with the currently chosen workflow. If a newer run came from the `Workflows` tab, show a link instead: *"Last run from Workflows: Night Look — [Show]"*.
  4. **Clear stale Unify-only workflow choice:** If the workflow chosen in `automation.batchWorkflowID` (`BatchPanel.swift:336`, `AutomationPanel.swift:639-644`) is later saved containing only Unify steps, clear `batchWorkflowID` automatically and display: *"Night Look now has only Unify steps. Choose another workflow."*
- **Code anchors:**
  - `Sources/LuttyApp/BatchPanel.swift` (Apply count line 203, Enhance-only Cancel line 295, `batchWorkflowID` picker line 336)
  - `Sources/LuttyApp/AutomationPanel.swift` (`batchWorkflowID` lines 639–644)
  - `Sources/LuttyApp/AutomationWorkspace.swift` (`batchWorkflowID` line 43, run report provenance)
- **CLI, Automation and undo:** Apply remains one undoable multi-file edit recorded by Automation; Cancel commits nothing and records nothing. `automation apply` and `edit copy-from` JSON should include a `skipped` count matching the UI label (no new CLI flags needed).
- **Links:** Extends [plan 55](55-selection-batch-and-workflows.md) and coordinates with [plan 63](63-visual-workflow-node-editor-UI-NEXT.md) (UX-108).
- **Acceptance checks:**
  - Copying edits from 1 of 5 selected files labels the button `Apply Copied Edits to 4 files` with `(source skipped)` in the tooltip.
  - Starting a Recipe, Copied Edits or Workflow apply shows live `"Applying… X of Y"` + `Cancel`; cancelling leaves every file unchanged and posts `"Cancelled — no files changed"`.
  - Saving a Batch-selected workflow as Unify-only clears `batchWorkflowID` and renders the notice cleanly.

---

## Stages and dependencies

### Dependencies

- **Requires first:** [plan 65](65-ux-foundations-UI-NEXT.md) Stage 1 (UX-001 glossary, UX-003 tooltips), Stage 3 (UX-004 summaries & Edits line), Stage 5 (UX-007 scope words, UX-010 disabled reasons), Stage 7 (UX-011 menus, UX-012 labels over glyphs), and Stage 8 (UX-014 starting sections, UX-015 primary action header); [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (split trays & info area); [plan 67](67-media-library-and-culling-UI-NEXT.md) (selection channels & `Clear Filters`); [plan 69](69-picture-tab-UI-NEXT.md) (UX-059 explicit crop entry, UX-117 shared Safe-Zone Guide).
- **Unblocks:** [plan 63](63-visual-workflow-node-editor-UI-NEXT.md) (Workflows inherits Batch's primary action header, scope picker, `ModelPreflight` and in-place Cancel).

### Stages

1. **Stage 1 — Quick wins (S effort, major/minor):**
   - `UX-100`: Batch always-visible dual `Photos → … / Videos → …` summary, `Preset to edit:` label, current-file/majority default, plural fix.
   - `UX-102`: Uniform Destination phrasing, example filename from `export plan`, collision rule, Batch read-only Destination row.
   - `UX-103`: Labelled `Enhance · Copied Edits · Recipe · Workflow` segments, family orientation lines, Enhance live Settings summary, blocking `Selection` link.
   - `UX-105`: Secondary `Quick Export: <preset>` with divergence warning, social-only Post Notes counters and per-file scope line.
   - `UX-104`: Labelled `Select All (n) / Select Shown (m) / Select Picks (k) / Clear` and `Arrange` divider.
2. **Stage 2 — Pinned headers, single Export flow and self-counting scopes (critical):**
   - `UX-096`: Configuration header summaries on all Batch and Export sections, stateful starting sections (O-1), pinned UXP-2 headers driven by `export plan`.
   - `UX-097`: Single Export button in pinned header, task-ordered Export & Output Settings, Level 2 `Export Sets` with `Export Set (N outputs)`.
   - `UX-098`: `Export which files` with live counts from `exportScopedURLs(for:)`, zero-count disabled reasons, `Go to Batch` cross-reference.
3. **Stage 3 — Preset legibility, framing contract, crop reconciliation & Batch preview:**
   - `UX-099`: Deciding-attribute subtitles, Level 1 `Recent` row, single `Print (300 DPI)` tile + `Print Size` picker.
   - `UX-101`: Grouped `Framing`, merged `When shapes differ` picker, Carousel-split disabled row, `Edit Crop in Picture →`, passive Export label and Batch `exportPreviewPlan` preview.
   - `UX-106`: Saved-preset `⋯` menu, single Save-as-Preset button, Custom header cue, named Export Set skips, `Copy & Edit…`.
   - `UX-107`: Crop-match badge, reconciliation strip, promoted preflight strip, text-in-matte detection + `Re-anchor Text to Crop`, hairline canvas legends, header Edits summary.
4. **Stage 4 — Preflight, Carousel ordering and Batch Apply hardening:**
   - `UX-215`: Shared `ModelPreflight` across Batch, Export, Workflows and CLI.
   - `UX-250`: Aggregated Batch preflight counts and expandable per-file list with `Show File` and `Fit under 8 MB` (`Apply to All`).
   - `UX-251`: Inline numbered Carousel slide strip with drag + `⌥←`/`⌥→` reorder and shared Profile Grid order.
   - `UX-286`: Honest eligible Apply counts, in-place progress + Cancel for all Apply kinds, scoped run report and stale Unify-only workflow clearing.

Size: **L**.

---

## Invariants

- **Look and feel unchanged:** Preserve Lutty's dark theme (`Near Black` and `Graphite`), typography, spacing and shared inspector components ([plan 65](65-ux-foundations-UI-NEXT.md), UX-205).
- **Preview and export render the same pixels:** Batch's export preview reuses `exportPreviewPlan` (`Viewer.swift`) directly with no second render path.
- **Overlays never render into output:** Passive Export stage labels (`Export preview · …`), `Your crop 9:16` / `Fill` hairline legends, Safe-Zone Guides and Carousel seam indicators are preview-only and never bake into exported files or Save Frame.
- **CLI, Automation and undo parity:** Preset IDs, `export quick`, `export plan`, `export run`, `export batch`, `InstagramPreflight`, `ExportPresets.json` and single-step undo on Batch Apply / `Re-anchor Text to Crop` remain intact.

---

## Verification

### Headless tests

- **Unit tests:**
  - `ExportPlanUITests`: verify pinned header consequence lines, example filenames (including `user:` slugs) and scope counts match `exportScopedURLs(for:)` and `ProductionExport` `export plan` output.
  - `PresetCatalogTests`: verify `Print Size` picker maps 1:1 to `print-4x6` / `print-5x7` / `print-8x10` / `print-a4`; verify `When shapes differ` maps cleanly onto `exportAspect`/`exportFill`; verify Export Set skip names match compatibility checks.
  - `BatchPreflightTests`: verify aggregated `InstagramPreflight` counts, `ModelPreflight` missing/partial/offline states, and Carousel custom slide order persistence.
  - `BatchApplyTests`: verify eligible counts exclude copy source and incompatible kinds, Cancel commits zero edits, and saving a Unify-only workflow clears `batchWorkflowID`.
  - `ExportOverlayExclusionTests`: assert passive stage labels and `Your crop` / `Fill` legends never appear in rendered export or Save Frame pixels.
- **CLI parity:** `Scripts/test_cli.py` scenarios for `export plan`, `export presets`, `export run`, `export batch`, `export quick`, `automation apply` / `edit copy-from` `skipped` counts, and `ModelPreflight` structured `model-missing` failure.

### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)

Compare before (`tour-0.10.0`) and after on these states (including open captures from TRIAGE §8.3):

1. `video-export`, `photo-export` and `photo-batch` (including expanded pages): verify pinned headers, header `detail:` summaries, task order, `Export which files` counts, Destination + example filename and `Preset to edit:` dual summary.
2. `complex-video-export` and `complex-photo-export`: verify `Matches your 9:16 crop` badge, reconciliation strip, promoted preflight strip, text-in-matte warning + `Re-anchor Text to Crop`, hairline `Your crop` / `Fill` legends and `"Exports this file with: …"` header line.
3. `complex-batch-selection` in all three `Batch › Export` modes (`Files`, `Export Set`, `Carousel`), with 1 selected file hidden by a filter: verify Batch export preview on stage, aggregated preflight strip, Carousel numbered slide strip and hidden-file warning.
4. `batch-apply-kinds`: `Enhance` (live Settings summary), `Copied Edits` (honest count excluding source), `Recipe` (with group ticks), `Workflow` (with saved workflow and in-place progress + Cancel).
5. `export-variants`: `Custom Photo` / `Custom Video`, `Print (300 DPI)` + `Print Size` picker, `Poster Frame`, `Quick Export` divergence warning, and scopes set to `Selected`, `Shown` and `Picked`.
6. `export-queue-populated`: running job, completed job with cover/sidecar/Share/Save to Photos, failed job with Retry, and grouped Export Set card.
7. `export-sheets`: Save Export Preset, Rename Preset (via `⋯`), Export Set editor (new and built-in `Copy & Edit…`), Batch High-FPS Conform.

### Live GUI checklist (hands-on verification)

Includes every hands-on check assigned to `[74]` from TRIAGE §8.4 (Plans 55, 59, 85, 86, 87, 88 and `OPEN_ISSUES.md`):

- [ ] **Export Presets & Output Settings (Plan 59, UX-096–102, UX-106):** `Photo | Video` switcher, 2-column cards and `Recent` / `Saved` rows fit comfortably in a 378 pt inspector; auto-follow photo↔video, manual pin and `Switch to Photo/Video` banner work cleanly; Photo vs Video `Output Settings` (DPI, `Print Size` picker, Print auto-orientation, colour space, EXIF/GPS toggles, 10-bit HEIF, TIFF compression, Poster Frame hiding Audio and using playhead, TargetSize modes); Save/Rename/Delete via `⋯` and Undo Delete; detaching on change; `⌘K` preset jumps.
- [ ] **Batch › Export & Apply (Plans 55, 59, UX-100, UX-103, UX-104, UX-286):** Single and mixed selections show `Photos → …` / `Videos → …` live; Photo and Video preset pickers, privacy toggles, queue names and VoiceOver read accurately; `Batch › Export` expansion shows accurate `exportPreviewPlan` on stage; `Enhance`, `Copied Edits`, `Recipe` and `Workflow` applies show honest counts, in-place progress + `Cancel` (committing nothing on cancel) and single-step Undo.
- [ ] **Instagram presets, preflight & Carousel (Plans 85, 87, UX-107, UX-250, UX-251):** Grid balance across Video and Photo tiles; Reel HDR picker and `Fit under 8 MB` toggle; Export & Batch preflight counts and `Re-anchor Text to Crop`; Carousel seam dividers and slide badges align at 1× and Retina, anchor shifts and `All / ‹ / ›` slide stepping work smoothly; Batch Carousel numbered slide strip drags and reorders via `⌥←`/`⌥→` in sync with Profile Grid, with grouped queue actions.
- [ ] **Share…, Photos & Post Notes (Plan 88, UX-105):** `Share…` (AirDrop, Messages, Mail) from queue row button and menu for still and video, cancel cleanly, absent on failed/cancelled/running/deleted rows, VoiceOver and tooltip accurate, narrow row fits with `Save to Photos`, `Share All…`, `Quick Export Share…` and `shareLastExport`; Photos permission flow (`addOnly` vs named album `readWrite`, denial fallback) and `Save All to Photos` on a Carousel group; Reel Cover thumbnails and 3:4 grid offset; Post Notes editing, social-only counters and `Copy Caption`.
- [ ] **Export Sets & Token exports (Plan 59, UX-097, UX-106):** Create, reorder, `Copy & Edit…` built-in sets, delete with Undo, unreadable `sets.json` banner, grouped queue card, Cancel and Retry Failed, Quick Export replaying a set, Batch Export Set mode and shortcut; Token export `"Preparing export metadata…"`, `"Already preparing an export."`, cancel and Quick Export `"Queued …"` timing.
- [ ] **Model preflight (Plan 00, UX-215):** Unbundled / missing-model state displays size and `[Download Required Models · …]` in Batch/Export/Workflow headers, blocks or reports skips accurately, and handles offline state cleanly.
