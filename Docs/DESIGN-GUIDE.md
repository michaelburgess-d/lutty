# Lutty UI Design Guide

**Status:** Locked v1.0 (approved 7 Dec 2026 — canonical developer reference for Plan 130 and all future UI work)  
**Visual specimen plates:** [`Plans/design-guide-samples/`](Plans/design-guide-samples/) (`01`–`07`)  
**Implementation roadmap:** [`Plans/130-ui-design-system-implementation-UI-NEXT.md`](Plans/130-ui-design-system-implementation-UI-NEXT.md)

This document is the canonical visual and interaction reference for all macOS UI work in `Sources/LuttyApp/` and shared layout rules in `Sources/LuttyCore/`. Every new panel, control, empty state, and theme update must adhere to these rules.

---

## 1. Design Principles

1. **Surfaces, Not Cages:** Group and separate controls with tonal elevation (`Canvas → Chrome → Panel → Surface → Elevated`) and generous whitespace — never default `1 pt` wireframe outlines around every button, card, badge, or row.
2. **Strict Accent Budget (One Focal Point Per Viewport):** At most **one** solid primary CTA (`accent` fill with dark ink foreground) per screen or inspector pane. Selected cards, segmented tabs, and view readouts use tonal elevation and subtle indicators — never competing glowing blue boxes.
3. **Media Is Sovereign & Optically Centred:** The active photo or video frame is always optically centred (`PictureAnchor.center`) on a pure neutral obsidian canvas so colour grading stays accurate.
4. **Spatial Density Without Clutter:** Use horizontal inspector width intelligently (rotary dials, spatial controls, structured 2-line summary cards) instead of endless single-column slider stacks or jammed dot-separated prose.
5. **Every Notice Is Quiet & Dismissable:** Informational banners, migration prompts, and first-use tips always include a persistent dismiss (`×`) action and never permanently cover media thumbnails.
6. **Optical Icon Unity:** One stroke weight (`1.5 pt` optical), three disciplined sizes (`13 pt`, `15 pt`, `18 pt`), and distinct semantic glyphs everywhere.

---

## 2. Colour & Theme Tokens

Lutty offers three appearance themes under `Settings › Interface › Theme` (`appearance.theme`):
- **`neon` (Neon — Default):** Pure dark-room obsidian surface ramp (`#050507 → #20232C`, zero extra borders, zero colour pollution on the canvas) with luminous, slightly more electric accent hues for CTAs, section headings, active scrubber edges, and progress indicators.
- **`nearBlack` (Near Black):** Same pure obsidian surface ramp with muted pastel tab accents.
- **`graphite` (Graphite):** Slightly lifted charcoal surfaces for brighter rooms with the muted pastel tab accents.

### 2.1 Five-Step Surface Elevation Ramp

| Role | Swift Token | Near Black / Neon | Graphite | Usage |
|---|---|---|---|---|
| **01 · Canvas** | `LuttyTheme.canvas` | `#050507` | `#111216` | Preview dark room, recessed segmented tracks, search fields |
| **02 · Chrome** | `LuttyTheme.chrome` *(alias `rail`)* | `#0A0B0E` | `#17191E` | Top strip, transport bar, timeline deck, bottom status tray |
| **03 · Panel** | `LuttyTheme.panel` *(alias `inspector`)* | `#0F1014` | `#1E2026` | Inspector backdrop, main navigation rail, empty-stage card |
| **04 · Surface** | `LuttyTheme.surface` | `#171920` | `#272A32` | Resting tonal buttons, mode cards, pickers, dial wells, quiet notices |
| **05 · Elevated** | `LuttyTheme.elevated` *(alias `raised`)* | `#20232C` | `#313540` | Hover lifts, selected mode cards, active segmented pills, popovers (`#272B36` / `#383D4A`) |

### 2.2 Structural Hairlines & Text Hierarchy

| Role | Token | Value | Notes |
|---|---|---|---|
| **Subtle structural hairline** | `LuttyTheme.subtleHairline` | `white @ 6%` | Pane-to-pane splits & outer floating menus only; never inside panels |
| **High-contrast stroke** | `LuttyTheme.divider` | `#808792` (Increase Contrast) / `#292B32` | Applied automatically to controls only under macOS Increase Contrast / Differentiate Without Color |
| **Primary text** | `LuttyTheme.primary` | `#F0F1F3` | Titles, active labels, active numeric readouts |
| **Secondary text** | `LuttyTheme.secondary` | `#9CA2B0` | Descriptions, inactive labels, paths, timecodes |
| **Muted text** | `LuttyTheme.muted` | `#666C7A` | Eyebrows, neutral `0%` readouts, passive hints, chevrons |

### 2.3 Accent & Per-Tab Palette (Default vs Neon)

| Role | Near Black & Graphite | Neon | Dark Ink (on solid CTA) |
|---|---|---|---|
| **Primary CTA** | `#72A6FF` | `#38C7FF` *(Electric Sky)* | `#071120` / `#04131E` |
| **Media** | `#82ABC5` | `#35D6FF` *(Neon Cyan)* | — |
| **Styles** | `#B599DB` | `#CC7AFF` *(Electric Violet)* | — |
| **Picture / TouchUp** | `#81ABAA` | `#2BE8C8` *(Neon Mint)* | — |
| **Video / Audio** | `#8AC4CE` | `#3DE3FF` *(Aqua Pulse)* | — |
| **Text** | `#AF9D7F` | `#FFD25A` *(Luminous Gold)* | — |
| **Record / Live** | `#D98282` | `#FF5484` *(Neon Coral)* | — |
| **Unify / Batch** | `#7FA1C3` / `#96A6C9` | `#6B9CFF` *(Electric Cobalt)* | — |
| **Export** | `#C19D78` | `#FFA142` *(Solar Amber)* | — |
| **Settings** | `#A0B197` | `#52EB8C` *(Neon Emerald)* | — |
| **Warning / Error / Success / Live** | `#E0A85B` / `#E07373` / `#7EC48F` / `#E5484D` | `#FFA142` / `#FF5C72` / `#52EB8C` / `#FF3B5C` | — |

**Neon Bloom Constraint:** In `neon` mode, an ultra-subtle soft optical glow (`radius: 4–6 pt`, `opacity: 0.25–0.35`) is permitted **only** on the solid primary CTA, active dial arc stroke, and active progress bar fill. Never add glowing outlines or neon boxes around resting controls, cards, zoom readouts, or tabs.

---

## 3. Spacing, Radii & Typography

- **Spacing Rhythm:**
  - `4 pt` — intra-group icon spacing
  - `8 pt` — row spacing & dial grid gutters
  - `12 pt` — control spacing inside a section
  - `16–20 pt` — top-strip inter-group separation (replaces `|` vertical pipes) and between inspector sections (replaces horizontal `1 pt` dividers)
  - `18 pt` — inspector horizontal inset (`paneInset`)
- **Corner Radii:** `12–16 pt` outer cards & empty-stage deck · `10 pt` summary cards & dial wells · `8 pt` buttons, segmented tracks & search fields · `6 pt` compact toolbar buttons & active segmented pills · `5 pt` monospace spec tokens.
- **Typography:**
  - Native SF Pro (`title 21–22 pt semibold`, `section 14.5–15.5 pt semibold`, `body 13–14 pt`, `secondary 12–12.5 pt`, `caption 11 pt`, `micro 10 pt uppercase tracked`).
  - Always apply `.monospacedDigit()` (and SF Mono for technical specs/timecodes/dials) so live value changes never jitter horizontally.

---

## 4. Interaction, Focus & Accessibility Rules

- **Mouse / Trackpad Focus Hygiene:** Attach `.focusEffectDisabled(!fullKeyboardAccess)` to custom-styled buttons, tabs, segmented tracks, and spatial controls so clicking never draws macOS's chunky default cyan focus box on top of custom chrome.
- **Keyboard Focus:** When macOS Full Keyboard Access (`Tab` navigation) is active, render one crisp `1.5 pt` neutral ring (`LuttyTheme.primary.opacity(0.65)`) around the focused control.
- **Increase Contrast / Differentiate Without Color:** When either system accessibility flag is enabled, automatically add `1 pt` neutral strokes (`LuttyTheme.divider`) to tonal surfaces and explicit checkmarks/underlines to selected items so zero clarity is lost.

---

## 5. Component Specifications

### 5.1 Buttons & Split Actions
- **Primary CTA (`prominent: true`):** Solid `LuttyTheme.accent` fill + high-contrast dark ink text (`#071120` / `#04131E`). Maximum **one** per screen/pane.
- **Tonal Secondary (default):** `LuttyTheme.surface` fill, zero border, lifts to `elevated` on hover.
- **Ghost:** Transparent at rest, `surface` on hover.
- **Unified Split Button (`LuttySplitButton`):** Paired actions such as `Auto Adjust ▾` or `Start Photo & Video ▾` share one continuous rounded container separated internally by a quiet `1 pt × 16 pt` hairline (`white @ 8%` or `darkInk @ 22%`) — never two disconnected bordered boxes.

### 5.2 Unified Optical Icon Grid
- **Single stroke family:** SF Symbols `.regular` / `.medium` (`1.5 pt` optical weight). Filled symbols only for transport Play/Pause or active states.
- **Three fixed sizes:**
  - **Tier S (`13 pt`, `24×24` hit target):** Top strip, transport bar, timeline tool rail, bottom status tray. Replace raw `"Aa"` text glyph with stroke-matched `textformat`.
  - **Tier M (`15 pt`, `28×28` hit target):** Inspector section icons and `MediaSelector` view switchers (`Strip`, `Grid`, `Filter`).
  - **Tier L (`18 pt`, `36×36` hit target):** Main navigation rail tabs.
- **Distinct Panel Toggles:** Bottom-left status toggles always display distinct semantic icons at every window width (`sidebar.right` Inspector · `film` Timeline · `photo.stack` Media) — never repeat `eye`.

### 5.3 Project Hub & Empty Media Stage (Unified Entry Pattern)
- **Project Hub:** Silver cursive wordmark, quiet dismissable single-line migration strips (`3 pt` left accent bar + `Import…` + `×`), 4 border-free tonal mode cards (selected card lifts to `elevated` with `2 pt` top mode-colour indicator and uppercase micro-label `FILES` / `1 REEL` / `1 VIDEO` / `ON AIR`), single solid primary CTA (`Start …`), quiet secondary tonal actions (`Add Media ▾`, `Load Examples`), and calm Recent Projects surface separated by whitespace.
- **Empty Media Stage:** Visual sibling of the Hub — subtle contextual pill (`Photo & Video · Untitled`), clear headline, concise drag-drop copy, **one** solid primary CTA (`Open Folder…`), and consistent quiet secondary actions (`Add Files…`, `Load Examples`, `Switch Project`).

### 5.4 Studio Stage, Top Strip, Transport & Timeline
- **Centred Preview:** `PreviewLayout.Regions.resolvedPictureAnchor` defaults to `.center` so media floats with equal vertical and horizontal breathing room.
- **Pipe-Free Top Strip:** Zero vertical `|` separator bars; group `Project + Add Media` (left) and `Edit · Frame · Display` (right) with `16–20 pt` inter-group whitespace.
- **Visible `Revert` Action:** Labelled `↺ Revert` tonal button right beside `Enhance ▾`, displaying a warm amber/neon edit-count badge (`3`) whenever edits exist (dimmed clearly but legible when unedited).
- **Quiet Viewer Zoom Readout:** Concise monospaced readout (`Fit`, `100%`, `200%`) on a neutral `surface` pill when zoomed (never a glowing blue box). Full meaning (`"100% (actual pixels) — Double-click to Fit"`) lives in tooltip & VoiceOver.
- **Unobstructed Timeline:** Never glue non-dismissable instructional text over filmstrip thumbnails. First-use tips appear as a compact dismissable (`×`) hint in quiet chrome and auto-dismiss after first use.

### 5.5 Adjustments Inspector (`Styles › Adjustments`)
- **2-Column Tactile Scrubber Pills (Light, Colour & Detail):**
  - Compact `34 pt`-tall borderless `surface` pills arranged in a 2-column grid (`Exposure`, `Brilliance`, `Contrast`, `Highlights`, `Shadows`, `Black Point` in 3 rows; `Saturation`, `Vibrance`, `Warmth`, `Tint` in 2 rows; `Definition`, `Noise Reduction`, `Sharpness`, `Vignette` in 2 rows).
  - Full parameter names stay readable with zero abbreviations and zero knobby circular slider thumbs.
  - Bipolar controls show a subtle centre hairline (`white @ 8%`) and grow a quiet tinted fill (`18–20%` opacity) from centre with a crisp `2 pt` leading accent edge (tab accent or warm amber/mint tint for Warmth/Tint); unipolar (`0–100%`) controls fill cleanly from the leading edge.
  - **Ergonomics:** Horizontal click-drag (`⌥` or `⇧` fine precision), deliberate scroll-wheel nudging while hovered without hijacking outer ScrollView momentum, double-click to reset to neutral, keyboard arrow nudging, full VoiceOver `.accessibilityAdjustableAction`, and single coalesced Undo transaction per gesture.
- **Interactive 2D RGB Colour Balance Wheel:**
  - Quiet recessed tonal range switcher (`All · Shadows · Midtones · Highlights`) above a compact `108 pt` desaturated dark-room colour wheel (`surface` card) with draggable puck, centre crosshair, live tabular `Red / Green / Blue` percentage readouts (each also scrubbable or clickable to reset), and inline `Reset` action.
- **Zero Interior Rules:** Lavender/Electric-Violet `Adjustments` header + unified `Auto Adjust ▾` split pill + quiet `Match to…` button, separated from Light/Colour/RGB/Detail purely by spacing.

### 5.6 Export Inspector & Single-Row Settings Navigation
- **Top-Aligned Masthead & Bottom-Left Watermark:** Remove the wordmark from tab headers so tab subtitles (`Media  Cull`, `Look  TouchUp  Frame`, `Edit  Effects  Audio`, `Files  Carousel  Sets`, etc.) align flush at the very top of every tab (`34 pt` header height matching `PreviewTopStripBar`), beside an inline quiet `Collapse All` / `Expand All` toggle with zero overhanging divider line. Place a 1.5× (`102 × 34 pt`) watermarked Lutty wordmark (`LuttyWatermarkWordmark`) in the bottom-left of every tab at low resting opacity (`0.18`, zero idle animation) that illuminates with a radial glow, masked calligraphic sheen, and twinkling 4-pointed sparkles on mouse-over.
- **Structured 2-Line Output Summary Card (`PrimaryActionHeader`):**
  - Line 1: Output filename (`#F0F1F3` semibold) + trailing clickable destination path (`Documents/export/ ↗`).
  - Line 2: Cleanly spaced monospaced spec tokens (`1920×1080`, `30 fps`, `H.264 SDR`, `0:40 · 6 shots`).
  - Disclosure headers below show concise summaries (`16:9 HD`) rather than repeating the full spec string.
- **Settings Navigation (Locked Option 1 — Quiet Segmented Track):**
  - Concise single-row labels guaranteed never to wrap at `368 pt`: **`Interface` · `Edit` · `Models` · `AI` · `Privacy` · `Keys`**.
  - VoiceOver, Settings search, and `⌘K` Command Palette retain full glossary names (`Editing`, `On-Device Models`, `Cloud AI`, `Shortcuts`).
  - Rendered inside a recessed `canvas` pill track (`3 pt` padding) with an `elevated` active pill — zero `|` pipes, zero blue focus rings.

---

## 6. Quick Developer Do / Don't Checklist

| Do | Don't |
|---|---|
| Use `surface` / `elevated` tonal fills to group controls | Wrap every button, card, or pill in `1 pt` grey borders |
| Use solid `accent` + dark ink for the **one** primary CTA | Give cards, zoom readouts, or secondary buttons glowing blue outlines |
| Separate toolbar & section groups with `16–20 pt` whitespace | Stack horizontal `1 pt` dividers or vertical `|` pipes |
| Give every info/migration/tip banner an explicit `×` dismiss | Pin non-dismissable banners or glue hints over thumbnails |
| Keep labels concise so tabs fit one row at `368 pt` | Let a 6th tab wrap onto an orphan second line |
| Keep all icons on the `13 / 15 / 18 pt`, `1.5 pt` stroke grid | Mix giant thick icons, raw `"Aa"` text, or duplicate `eye` toggles |
| Suppress mouse focus rings via `.focusEffectDisabled(!fullKeyboardAccess)` | Let AppKit paint chunky cyan focus halos on clicked tabs |
