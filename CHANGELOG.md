# Lutty Changelog

Release notes shown in **Help | Updates** and `lutty-cli updates`. Each bullet uses `- **Feature** — Short description.`

## Unreleased

- **Settings, Command Palette & Compose › Unify Overhaul (UI-NEXT Wave 5, Plans 96, 93 & 68)** — Single-row **Settings** switcher (`UI | Edit | Plugins | AI | Privacy | Keys`) with full glossary tooltips and VoiceOver names, sticky pinned Settings search (`⌘F`) + `"Changed only"` filter, 1-to-1 registry-driven row chrome across all 61 settings (overridden dot, inline `↺` reset, pre-edit flags, one-time `.appliesToNewEdits` note with `Show Control` jump, scoped multi-key reset confirmations with `"Export First…"`, and JSON Export/Import with dry-run diff preview), strictly read-only **Privacy** index (live TCC status for Camera, Microphone, Screen Recording, and Photos without prompting), **On-Device Models** storage (`0` = true `"No limit"` analysis cache), live-wired `models.computeUnits` / `models.pauseOnLowPowerMode` / `models.removeOlderVersionsAfterUpdate` runtime controls, and update-available badges, plus reference-first **Shortcuts** (`Assigned only` default on, `Find by Key`, inline conflict resolution, auto-unlocked Global Recording Cues, and printable HTML cheat sheet); shared `LuttyCore` **Command Palette** search index covering Settings, Tutorials, 18 Help Topics, What's New, Actions, Controls, per-setting jumps, and retired glossary synonyms; and complete **Compose › Unify** UX overhaul with empty-reel get-started guidance, `"0 in the reel"` / `"Add All Shown (n)"` / `"Clear Reel"`, `2×2` starter **Templates** + `More Templates…` + hover auditioning + single-source template override diffing/reset, single preview-tray Play control, causal `"Updating…"` state, storyboard `Order` picker, `Delete`/`Backspace` removal, `"N from other folders — Show"` filter, per-card read-error isolation (`UX-292`) with inline Retry/Remove and CLI `itemIssues`, Before/After `≥ 0.5 s` short-shot hold + dark scrim, UXP-2 **Reel** finish line with `Format` scroll jump, `Instagram Reel 9:16` destination presets, orientation mismatch helper, and live section `detail:` summaries.
- **Library, Output, Workflows, Record & Unified Preview Chrome (UI-NEXT Wave 4, Plans 67, 74, 63, 64 & Owner UX Overhaul)** — Unified masthead subtab switcher across every multi-mode tab (`Media | Cull | AI`, `Compose: Unify | Composite`, `Record: Capture | Stream`, `Export: Photo | Video`, `Batch | Workflows`, `Help | Updates`, `Settings: UI | Edit | Plugins | AI | Keys`), renaming the Unify rail tab to **Compose** and moving **Composite** under **Compose › Unify | Composite** while hiding the irrelevant Media tray on **Record**; global flat, borderless **Preview Top Strip** across all stages moving **Moments**, **Save Frame**, **Enhance**, **AI Clean Up**, and **External Viewer (AirPlay)** out of the bottom transport bar, unifying Capture/Composite/Stream template pickers, flattening Workflow Graph controls with zero overflow/truncation, and removing double-bordering; removed **Compact Timeline** and converted timeline LHS controls into sleek `54 pt` vertical icon rails; universal `LargeIconButton` and `LargeIconMenu` components shrinking Text preset tiles to ≤80% with zero truncation across Text, Export, and Tutorials (plus clearer Batch & Workflows tutorial discovery); direct `trash` delete buttons on every layer list; double-click-to-config on Text overlays across all non-modal tabs plus Crop, Depth, Smart Mask, Composite/Capture slots, and Workflow Graph nodes; Stream's left-hand **Sources** sidebar moved into a collapsible **Stream › Sources** inspector section; eliminated hidden horizontal icon/chip scrolling trays via wrapping `LuttyFlowLayout`; redesigned **Compose › Unify** Storyboard empty state; and complete Plan 67/74/63/64 UX passes including capture-date defaults, Cull dry-run counts & Compare Best, `ModelPreflight` blocking/partial-export filtering with CLI parity (`model-missing`), Export framing hairline legends & Batch export preview, Workflows `Record Steps` & canvas-scoped `S` skip, Record mic channel isolation (`--mic-channels`), hardware HDR capture (`--hdr`), and direct Focus Region drawing.
- **Editing Surfaces, Visual NLE Timeline & Owner UX Overhaul (UI-NEXT Wave 3, Plans 66, 62, 34, 69, 73 & `IDEAS.md`)** — Permanent `56 pt` labelled navigation rail with per-tab artwork colours (retiring the hover fold-out tray); single-row Settings switcher (`UI | Edit | Plugins | AI | Keys`) with wider default inspector; modal section collapse locks removed across Crop, Brush, and Retouch; opt-in **Media › Examples › Load Examples**; top-level **Export › Photo | Video** mode switcher governing presets, output settings, and validation; AppKit-backed stable native context menus (`LuttyNativeMenu`) across Styles, Media, Timeline, Text, Workflows, Record, and Export; explicit **Multi Preview** selection screen when fewer than 2 items are selected plus larger opaque video play bars placed below shifted-up video frames; grouped labelled transport row with compact `820 pt` folding, first-press per-kind **Enhance** front door, hold/keyboard-latch **Compare**, and **View › Show Viewer On ›** external display output; direct NLE **Timeline** edge trimming, interior cut rolling, cut healing, gap closing (`timeline trim|remove-cut|close-gap`), unified **Shot**/**Freeze** naming, difference-only shot badges, Compact/Standard height classes, multi-row draggable Text overlay lanes, and live shot-detection sensitivity review; calm **Picture** entry with explicit **Edit Crop** / `Apply crop?` confirmation, destinations before ratios, unified diameter brush Size unit across Style Brush and Retouch, `Settings › Edit › Brushes` and `Shot Match` defaults, and retired duplicate Viewer zoom section; and task-first **Audio** (`Loudness` first with live source LUFS probe, 4 task **Equaliser** presets with provenance, plain-word **Cleanup** + `Reduce Rumble`, single timeline Mute button, and labelled waveforms) and **Text** (job-grouped presets with live hover preview, words-first inline editing, and preset-aware `Reset Text Style`).
- **Shell, Layout & Split Status Trays (UI-NEXT Wave 2, Plans 57 & 58)** — Bottom-pinned Settings and Help on a divider-free navigation rail with selected-tab caption and hover-widening `Edit` / `Make` label overlay; persistent active underline and hover pills on header switches (`Media | AI`, `Batch | Workflows`, `Help | Updates`) and full Settings switcher labels (`Interface · Editing · On-Device Models · AI Generation · Shortcuts`); labelled `Collapse All` / `Expand All` button; left- or right-biased layout (`Settings › Interface › Layout › Side: Right | Left`, `appearance.layout.side`) with inspector popover flipping; draggable 300–520 pt Inspector divider with 340/378 pt detents and double-click auto reset; automatic Inspector reveal on arriving at Settings with a clickable recovery line if explicitly hidden; clip lanes starting hidden on Settings, Help, and Updates without changing saved preferences, and the still style shelf on both Media and Styles; labelled `Exit Full Screen` with a passive `"Full Screen Preview — Esc to return"` pill; split **Preview Tray** (`Timeline · Media [+ Show Inspector]` | `Undo · Redo` + live last-command readout | `Reset UI · Jobs · History · Revert Edits`) and **Info Area** (`Identity · Scope · Applied · Mode · Progress · Version`) aligned to their columns; complete macOS menu bar (`Lutty`, `File`, `Edit`, `View`, `Go`, `Media`, `Help`, dissolving `Lutty Tools`); rail-aligned Scheme 2 tab shortcuts (`⌘1` Media, `⌘2` Styles, `⌘3` Picture, `⌘4` Audio [was `⌘0`], `⌘5` Text [was `⌘4`], `⌘6` Record [was `⇧⌘R`], `⌘7` Unify [was `⇧⌘U`], `⌘8` Batch [was `⌘6`], `⌘9` Export [was `⌘5`], `⌘,` Settings, `⌘?` Help, `⌥⌘1` AI Generation [was `⌘7`], `⌥⌘8` Workflows [was `⌘8`/`⌘9`], `⌥⌘?` Updates — preserving customised user profiles untouched) plus defaults for Revert Edits (`⌥⇧⌘R`), Save Frame (`⇧⌘S`), Copy Frame (`⌥⇧⌘C`), Show History (`⇧⌘H`), Select Shown (`⌥⌘A`), Clear Selection (`⇧⌘A`), Shot Speed (`S`), and Add Text (`T`); and unified Background Jobs with pause/resume/Run Now, plain-language pause reasons (`Low Power Mode`, `Mac is warm`, `Low memory`, `playing`), quit-to-relaunch download resume persistence, and typed `Show` source jumps.
- **UX Foundations (UI-NEXT Wave 1, Plan 65)** — Glossary foundation in British English with distinct names for the automatic tools (Enhance, Auto Adjust, Normalise Source, Input Profile, Remember My Tweaks) in Styles, Export, and Settings, and old words still finding their controls in ⌘K (tab-by-tab copy sweeps follow in Waves 2–5); tooltips stay for 3 seconds; every tab opens on its first useful section and Reset UI restores those starting sections; collapsed sections, the rail, and Export now show what is applied to the current file; cropping, retouching, and painting show an on-canvas mode bar with a clear exit; scope pickers name their files with live counts (Export Which Files) and disabled controls explain why; History opens on the current file and the Edit menu has one Undo/Redo pair naming the exact step; sliders accept typed values, scroll and keyboard steps, and Option-drag fine control; shared analysis status rows and On-Device/Cloud badges, plus Dock progress and long-job notifications (configurable via `appearance.notifications.longJobs`).

## v0.10.0 — 2026-12-06

- **Record, Composite & Stream Shared Tray & Timeline** — Unified Record Capture, Review, Composite, and Stream with the shared bottom tray, Plan 62 zoomable Composite timeline, Media Selector role badges, `Library | Takes` scope, drag-to-slot assignment, round-trip `Grade / Trim Source…` editing, unified transport shortcuts, and CLI parity (`view layout`, `composite sources add-selection`, `record attach`).
- **Photo & Video Export Split and Photo Presets** — Split Export and Batch › Export into Photo and Video views with 18 curated Photo presets (Social, Web, 300 DPI auto-oriented Print, Transparent PNG, Archival TIFF, 10-bit HDR HEIF), DPI and EXIF/GPS privacy controls, mixed-batch routing, and reusable saved export presets.
- **Visual NLE Timeline** — Zoomable multi-lane timeline with async filmstrip thumbnails, magnetic snapping, active-only effect badges with click-to-jump and ⌥-click bypass, and `timeline inspect` CLI output.
- **Workflow Graphs & Visual Node Editor** — Switch Workflows or Batch › Workflow between List and an interactive Graph node canvas (`WorkflowNodeCanvas`) with If/Else, Switch, Filter, Merge, and per-branch Export routing, a visual 36-predicate condition builder, snap alignment, drop-on-wire insertion, live Preview Flow wire counts, mini-map, starter templates, dedicated graph Undo/Redo, and full CLI parity (v18).
- **Per-Subheading Inspector Resets** — Added compact reset buttons to collapsible subheadings across Styles, Picture, Audio, Text, Media, Record, Export, Batch, AI Generation, and Settings to restore just each section's edits or controls.
- **Stabilisation at End of Picture** — Moved Stabilisation to the bottom of Picture and kept it visible and greyed out for still photos.
- **Three-Zone Status Bar with Undo/Redo** — Grouped Show/Hide toggles on the far left, centred status and progress in the middle, and placed Resets, Jobs, History, and live Undo/Redo on the far right.
- **Record Tab Crash Fix** — Fixed a stack-overflow crash when opening the Record tab with a saved Composite project in the library.
- **Live Stream & Virtual Display** — Go On Air in Record › Stream onto a dedicated `Lutty Stream` virtual display (or secondary display / output window fallback) with live layout switching, preview-only safe-area guides, Connect to… steps, and optional simultaneous raw recording.
- **Default Brush Settings & Streamlined Styles Inspector** — Configure default mask brush size, hardness, and feather in Settings › Editing › Brushes, and edit layers, masks, and adjustments from a unified single-context Styles inspector.
- **Single-Recording Composite & Regions** — Carve screen, camera, and ignored regions from one meeting or screen recording across stretches with shared playback, clean-up presets, resolution warnings, and Hide Others masking.
- **Live Screen Share Preview & ⌘Tab Continuity** — Stream displays, windows, and apps live into Record › Capture slots while keeping previews alive across app switches.
- **Interactive Layout Studio, Visual Borders & Part Styles** — Click, drag, and resize slots or custom image/text overlays directly on the canvas with magnetic guides, alpha-cutout visual frames, reusable part styles, and saved custom layouts.
- **Manual Composite** — Combine screen, camera, microphone, audio, and title cards in Record › Composite with synced live preview and export.
- **Global Recording Cues & Pointer Log** — Trigger layout and mark cues across apps with ⌃⌥ shortcuts and optionally log cursor coordinates alongside takes.
- **Release Changelog** — Browse concise per-release summaries in Help | Updates or inspect them from `lutty-cli updates`.

## v0.9.0 — 2026-12-05

- **Custom Adjustment Brushes** — Paint local edits with named brush layers alongside existing style stacks and masks.
- **Tonal-Range RGB Controls** — Shape reds, greens, and blues across shadows, midtones, and highlights.
- **Instagram Presets & Safe-Zone Guides** — Export Feed 4:5, Feed 3:4, Reel, and Story presets with preflight checks and overlay guides.
- **Clip Stacks, Spotlight & Quick Look** — Stack clip trim versions cleanly, find media with Spotlight metadata, and inspect items with Quick Look.
- **AI Generation & Workflows in Inspector** — Preview selected generation outputs and workflow sources on the shared stage with controls in the inspector.
- **Typed Settings & CLI Parity** — Configure app settings cleanly through `SettingsRegistry` and matching CLI commands.

## v0.8.0 — 2026-12-05

- **Shot Match** — Match colour and exposure to a reference photo or frame with a side-by-side compare viewer and strength slider.
- **Smart Masks** — Generate on-device Apple Vision subject and person mattes directly inside style layers.
- **Batch Culling** — Group near-duplicate bursts automatically, review faces with the Eye Loupe, and auto-pick the best shots.
- **Dynamic Text Tokens** — Insert clip, camera, date, and place tokens into text overlays with live issue hints.
- **Compound CLI History & Capture Hardening** — Record multi-step CLI runs as single undoable transactions and harden Record capture durability and recovery.
- **Retina Preview & System Share** — Align viewport scaling to device pixels, unify HDR/SDR compare compositing, and share exports with macOS Share.

## v0.7.0 — 2026-12-05

- **Collapsible Inspector Sections & Reset UI** — Collapse or expand every tab's sections together and restore the default workspace layout from the status line.
- **Help Beside the Preview** — Keep the shared preview and tray visible while browsing guided tutorials and reviewing completion feedback.
- **Synchronized Capture Recovery** — Write synchronized take manifests and recover interrupted camera, mic, and screen recordings cleanly.
- **Audio Match & Per-Shot Picture** — Match dialogue tone across clips or Batch selections and adjust per-shot picture framing without destructive splits.
- **Per-Camera My Auto & Place Names** — Store personal Auto adjustments per camera profile and group libraries by opt-in local place names.

## v0.6.0 — 2026-12-04

- **Unified Inspector Header & Form Alignment** — Standardize tabs around the 60 pt Lutty masthead, larger artwork, and aligned rows inside collapsible sections.
- **Settings Section Switcher** — Switch Settings subsections directly with the plain-word **Keys | UI | Edit | AI** switcher.
- **Inline Preview Controls & Compact Hiding** — Move preview actions below the stage and hide or restore Media, Timeline, and Inspector without empty gaps.

## v0.5.0 — 2026-12-04

- **Multi Preview** — Inspect up to 9 graded cells in a paged grid with synced playback, audio solo/mix, and click-to-focus.
- **Expandable Media Selector** — Switch Media between Strip, Rows, and resizable Grid views with shared filtering across tabs.
- **Unified Selection & Workflow Controls** — Keep one selection across Media, Batch, and Workflows and manage layout preferences inside Settings.
- **Movable Info Overlay** — Move or hide the clip info overlay across viewer corners, edges, or center.

## v0.3.1 — 2026-12-04

- **Command Palette (⌘K)** — Search tabs, actions, styles, recipes, export presets, and recent folders from anywhere outside text fields.
- **One-Press Enhance (E)** — Run automatic picture, colour, framing, and audio improvements with undoable result chips and Enhance on Open.
- **Copy/Paste Edits & Paste Special** — Copy edit groups across items with selective Paste Special.
- **Make This My Auto** — Save personal adjustments on top of Source Auto for repeat use across shoots.
- **Timeline Moments (M)** — Mark and adjust interesting clip ranges in source time across edits and automation.

## v0.3.0 — 2026-12-04

- **Grouped Tab Switchers & Right Rail** — Navigate Media, Styles, Picture, Audio, Text, Unify, Batch, and Export cleanly with **Media | AI** and **Batch | Workflows** titles.
- **Log Input & SDR Viewing** — Adjust exposure in S-Log3 scene light, auto-detect Apple Log clips, and inspect standard or BT.1886 SDR output.
- **AI Generation Model Shelf & Gallery** — Browse curated image/video models, adjust generation drafts, and review generated outputs.
- **Photos Integration** — Import assets directly from the macOS Photos library and save finished exports back to Photos.

## v0.2.0 — 2026-12-03

- **Audio Tab & Stereo EQ** — Balance left, right, or linked stereo channels with a 5-band equalizer, loudness presets, and live visualizer.
- **Still Photo Style Carousel** — Preview and audition creative looks directly beneath still images in Media.
- **Guided Tutorials & AI Cleanup** — Follow step-by-step interactive tutorials in Help and remove unwanted objects with AI cleanup.
- **gopass Credential Support** — Load OpenRouter API keys directly from `gopass` with clean shell-based credential storage.

## v0.1.0 — 2026-12-03

- **Initial macOS Release** — Edit photos and video across Media, Styles/LUTs, Picture framing, Text overlays, Timeline cuts, Unify reels, Batch, Workflows, and Export, with companion `lutty-cli` automation.
