# Unify Comic Split-Screen (3-Panel Marvel / Comic Cuts)

> **UX overhaul follow-ons (6 Dec 2026):** this plan's remaining UI/UX work is tracked in [68](68-unify-tab-UI-NEXT.md) as UX-245. See [plan 65](65-ux-foundations-UI-NEXT.md) for the shared patterns.

Create dynamic Marvel-intro / comic-book split-screen reels in Unify that alternate rhythmically between **3 videos on screen in comic panels** and the **middle video expanding ("going big") to full screen**, repeating with modulo wrap-around so even non-multiple-of-3 clip lists end cleanly on the opening video (`(a, b, c) -> b -> (d, e, f) -> e -> (g, a, b) -> a`), with customizable cut geometry, borders, ink keylines, timing, transitions, and Beat Sync.

Owner request, 5 December 2026. Coordinates with [plan 22](22-match-audio.md), [plan 54](54-moments-NEXT.md), [plan 62](62-visual-nle-timeline-UI-NEXT.md), [plan 70](70-unify-auto-edit-and-parts.md), [plan 71](71-unify-storyboard-tweaks.md), [UnifyPlan.swift](../Sources/LuttyCore/Unify/UnifyPlan.swift), [UnifyStyle.swift](../Sources/LuttyCore/Unify/UnifyStyle.swift), [UnifyCompositor.swift](../Sources/LuttyCore/Unify/UnifyCompositor.swift), and [UnifyBrowser.swift](../Sources/LuttyApp/UnifyBrowser.swift).

> **Ownership note (`AGENTS.md`, `UNIFY-RESUME.md`):** The Unify generator and tab (`Sources/LuttyCore/Unify/`, `UnifyBrowser.swift`, `UnifyPanel.swift`, `UnifyWorkspace.swift`, `UnifyAutomation.swift`) are owned by the Unify thread (`UNIFY-RESUME.md`). This plan specifies the feature for that thread to schedule and implement. Nothing here should be built by another agent without its agreement.

---

## Why

Unify styles currently present one full-screen photo or video at a time ([`UnifyStyle`](../Sources/LuttyCore/Unify/UnifyStyle.swift)). For multi-clip highlight reels, travel recaps, events, and team/cast introductions, creators want an energetic **comic-book / Marvel-style split-screen** rhythm: showing three related shots side by side in styled panels, punching into the center panel at full scale, then bursting back into the next three-panel layout. Hand-keyframing polygons and manually calculating wrap-around sequences in a traditional NLE is slow and error-prone when clips are reordered or Beat Sync changes segment lengths.

---

## Experience

### 1. Rhythm & Sequence Rule (3 -> 1 -> 3 -> 1)

Given an ordered input sequence $S = [s_0, s_1, \dots, s_{n-1}]$ of $n$ clips or photos (for example `[a, b, c, d, e, f, g]`):

1. For $n \ge 2$, the planner generates $C = \lceil n / 3 \rceil = \lfloor (n + 2) / 3 \rfloor$ cycles.
2. For each cycle $k \in 0 \dots C - 1$ with base index $i = 3k$:
   - **Triple split-screen segment (`comicTriple`):** Displays three slots simultaneously:
     - **Left:** $S[i \bmod n]$
     - **Middle ("Hero"):** $S[(i + 1) \bmod n]$
     - **Right:** $S[(i + 2) \bmod n]$
   - **Big Solo segment:** Expands the **middle** clip $S[(i + 1) \bmod n]$ to fill the frame.
3. Because every index wraps modulo $n$, whenever $n$ is not divisible by 3 the final triple seamlessly pulls from the start of the list—and for $n \equiv 1 \pmod 3$ (such as the 7-item list `a..g`), the final hero ("big one") is guaranteed to land back on **`a`**, giving the reel a natural full-circle ending.

#### Worked examples ($n = 1 \dots 8$)

| Count ($n$) | Input sequence $S$ | Generated segment flow | Big ("Hero") videos |
|---:|---|---|---|
| **7** | `a, b, c, d, e, f, g` | **`(a, b, c)` -> `b` -> `(d, e, f)` -> `e` -> `(g, a, b)` -> `a`** | **`b`, `e`, `a`** *(wraps `a, b`; ends on `a`)* |
| **6** | `a, b, c, d, e, f` | `(a, b, c)` -> `b` -> `(d, e, f)` -> `e` | `b`, `e` *(exact multiple of 3)* |
| **8** | `a, b, c, d, e, f, g, h` | `(a, b, c)` -> `b` -> `(d, e, f)` -> `e` -> `(g, h, a)` -> `h` | `b`, `e`, `h` *(wraps `a`)* |
| **5** | `a, b, c, d, e` | `(a, b, c)` -> `b` -> `(d, e, a)` -> `e` | `b`, `e` *(wraps `a`)* |
| **4** | `a, b, c, d` | `(a, b, c)` -> `b` -> `(d, a, b)` -> `a` | `b`, `a` *(wraps `a, b`; ends on `a`)* |
| **3** | `a, b, c` | `(a, b, c)` -> `b` | `b` |
| **2** | `a, b` | `(a, b, a)` -> `b` | `b` *(soft plan hint: add >= 3 clips for full variety)* |
| **1** | `a` | `a` | `a` *(plan warning: at least 2 clips needed for split panels)* |

- **Remainder policy (`remainderPolicy`, default `.wrapAround`):**
  - **Wrap around** *(default)*: Uses modulo $n$ wrap as above so every sequence length produces balanced 3-panel cycles (`(g, a, b) -> a`).
  - **Trim to full triples:** Drops trailing $n \bmod 3$ items from comic cycles (optional toggle).
  - **Play remaining solo:** Plays full triples then appends any leftover 1–2 clips as solo segments without wrapping.

#### Visual progression

```text
Cycle 0                          Solo 0              Cycle 2 (n = 7 wrap)            Final Solo
+---------+---------+---------+  +----------------+  +---------+---------+---------+  +----------------+
|         |         |         |  |                |  |         |         |         |  |                |
|    a    |    b    |    c    |=>|       b        |..|    g    |    a    |    b    |=>|       a        |
|         |  (hero) |         |  |   (goes big)   |  |         |  (hero) |         |  |  (ends on a!)  |
+---------+---------+---------+  +----------------+  +---------+---------+---------+  +----------------+
```

### 2. Seamless Action Continuity (`Triple -> Solo`)

- During Cycle $k$, the middle panel clip $M = S[(i + 1) \bmod n]$ plays continuously from `tripleSourceStart` through the expand transition and into the Solo segment (`soloSourceStart = tripleSourceStart + tripleDuration` when video duration allows, or Ken Burns motion continues monotonically for stills) — so the viewer sees a single unbroken action as the center panel bursts outward to full screen.
- When a clip reappears via wrap-around in the closing triple (for example `a` and `b` in `(g, a, b)`), the planner advances `sourceStart` to a second distinct excerpt/moment from [plan 54](54-moments-NEXT.md) / [plan 70](70-unify-auto-edit-and-parts.md) when the clip has enough edited duration, falling back smoothly to the primary window for short clips or photos.

### 3. Panel Cut Layouts & Comic Styling

```text
  Three Vertical (`vertical`)      Marvel V-Cut (`marvelV`)       Slanted Comic (`diagonalSlash`)
  +-------+-------+-------+        +---------+----+---------+       +---------+---------+-------+
  |       |       |       |        | \       |    |       / |       |        /         /        |
  |   L   |   M   |   R   |        |   \  L  | M  |  R  /   |       |   L   /    M    /    R    |
  |       |       |       |        |     \   |    |   /     |       |      /         /          |
  +-------+-------+-------+        +-------\-+----+-/-------+       +-----+---------+-----------+

  Inset Comic Page (`triptychInset`)         9:16 Portrait Option (`horizontalStack` / `horizontalV`)
  +====+=======+=======+=======+====+        +-----------------+
  ||   |   L   |   M   |   R   |   ||        |     Top (L)     |
  +====+=======+=======+=======+====+        +-----------------+
  *Matching outer margin + inner ink*        |  Middle (M)     |  -> expands vertically/full-screen
                                             +-----------------+
                                             |   Bottom (R)    |
                                             +-----------------+
```

All customization controls live in **Unify › Comic Split** (`unify.comicSplit`):

| Control | Options / Range | Default | Notes |
|---|---|---|---|
| **Layout Style** | `Three Vertical`, `Marvel V-Cut`, `Slanted Comic`, `Framed Comic Page`, `Alternating Cuts` | `Marvel V-Cut` | `Alternating Cuts` cycles V-cut / inverted-V / diagonal slashes per triple; auto-offers horizontal bands in `9:16` portrait |
| **Portrait Orientation** | `Vertical Panels`, `Stacked Rows`, `Stacked V` | `Vertical Panels` | Used when Unify canvas aspect is portrait (`9:16`, `3:4`) |
| **Hero Width Bias** | `33% (Equal)` … `48% (Wide Center)` | `38%` | Widens middle panel $M$ relative to $L$ and $R$ |
| **Slant Angle** | `0°` … `20°` (mirrored for `Marvel V-Cut`, parallel for `Slanted Comic`) | `9°` | Continuous geometry angle; clamped to keep valid panel areas |
| **Border / Gutter Color** | Swatches: **Black** (`#000000`), **White** (`#FFFFFF`), **Comic Cream** (`#F5EFE0`), **Crimson** (`#C8102E`), **Gold** (`#F5C518`), Custom RGBA picker, **None** | `Black (#000000)` | Applied consistently to inner dividers and outer frame |
| **Gutter Width** | `0` … `32 px` (@ 1080p height; scales proportionally) | `12 px` | Resolution-independent divider thickness |
| **Outer Page Margin** | `0` … `48 px` (@ 1080p height) | `0 px` (`16 px` in `Framed Comic Page`) | Optional comic-page outer frame border |
| **Ink Keyline Outline** | `0` … `6 px` + Ink Color (defaults to Black on light gutters, White subtle/Off on dark gutters) | `0 px` (`2 px` when White/Cream preset chosen) | Draws sharp inner comic ink border around each panel polygon |
| **Panel Corner Radius** | `0` … `24 px` | `0 px` | Crisp right-angled/sharp comic corners vs rounded editorial panels |
| **Hero Pop Shadow** | `Off`, `Subtle`, `Bold` | `Subtle` | Soft drop shadow behind middle panel as it elevates and expands over $L$/$R$ |
| **Wrap Remainder** | `Wrap around` (`(g,a,b) -> a`), `Trim to full triples`, `Remainder solo` | `Wrap around` | Follows the modulo wrap rule by default |
| **Triple Duration** | `1.0` … `8.0 s` | `2.5 s` | Scales with `targetSeconds` and Beat Sync grid |
| **Solo Duration** | `1.5` … `10.0 s` | `3.5 s` | Duration of the expanded hero clip before cutting back to 3 |
| **Expand Transition (3 -> 1)** | `Expand Middle`, `Pop Zoom`, `Cut`, `Flash Cut`, `Dissolve` | `Expand Middle` (`0.35 s`) | `Expand Middle` smoothly morphs center panel polygon vertices to full screen `[0,0,1,1]` |
| **Return Transition (1 -> 3)** | `Panel Slam`, `Cut`, `Flash Cut`, `Slide`, `Dissolve` | `Panel Slam` (`0.30 s`) | `Panel Slam` animates dividers snapping cleanly into place |
| **Triple Audio Mode** | `Hero Panel (Middle)`, `Balanced Mix`, `Music Only` | `Hero Panel (Middle)` | Plays middle clip audio across Triple -> Solo to avoid 3 overlapping voices; mixes cleanly with [Match Audio](22-match-audio.md) |
| **Subject Framing** | `Auto Subject / Face`, `Center` | `Auto Subject / Face` | Auto-centers each cropped panel on Vision face/salience bounds; respects per-segment nudge overrides ([plan 71](71-unify-storyboard-tweaks.md)) |

---

## Design

### 1. Style & Data Model (`Sources/LuttyCore/Unify/`)

Keep Unify planning 100% pure and deterministic (`Unify.plan(items:options:soundtrack:)`):

- **`UnifyStyle.comicSplit = "comic-split"`:** Registered in [`UnifyStyle`](../Sources/LuttyCore/Unify/UnifyStyle.swift) (`"Comic Split"`, SF Symbol e.g. `rectangle.split.3x1.fill`), with its own `UnifyRecipe` tuned for punchy triple/solo pacing and optional Beat Sync snapping.
- **`UnifyComicSplitOptions` (`Codable, Equatable, Sendable`):** Added as `public var comicSplit: UnifyComicSplitOptions?` on `UnifyOptions` (populated with defaults when `style == .comicSplit`), holding layout preset, hero width bias, slant degrees, gutter/border/ink/corner colors and widths, drop shadow, remainder policy, triple/solo durations, expand/return transition modes and durations, audio focus mode, and auto-subject framing flag.
- **Deterministic Sequence Planner (`ComicSplitSequencePlanner`):**
  - Pure function mapping `[UnifyItem]` + `UnifyComicSplitOptions` (+ optional Plan 54/70 excerpt picks) into ordered sequence entries (`triple(left, center, right, cycleIndex)` and `solo(hero, cycleIndex)`), reusing distinct clip moments when an item appears twice via wrap-around and aligning `solo.sourceStart = triple.center.sourceStart + triple.duration` (clamped safely to edited bounds).
- **`UnifyPlan.Segment` Extensions (`Sources/LuttyCore/Unify/UnifyPlan.swift`):**
  - Add `.comicTriple` case to `UnifyPlan.Segment.Kind`.
  - Add optional `comicPanels: [UnifyComicPanel]?` (length 3 for `.comicTriple`: `slot` `.left | .center | .right`, `item`, `source`, `sourceStart`, `sourceDuration`, `focalPoint`, `motion`, `grading`, `look`, `brightness`) and `comicTransition: UnifyComicTransitionSpec?` (in/out polygon morph spec so transition rendering is explicit in the serialized plan).
  - Existing solo segments continue to use `.clip` / `.photo`, keeping title cards, end cards, beat sync, and target-length scaling unified.

### 2. Shared Geometry & Pixel-Parity Rendering (`ComicSplitGeometry` + `UnifyCompositor`)

Preview (`UnifyPreview`) and Export (`UnifyRender`) MUST execute the exact same pure geometry math and Core Image / Metal compositing path:

1. **Resolution-independent Normalized Geometry (`ComicSplitGeometry`):**
   - Computes exact 2D polygon vertices in normalized `[0, 1] × [0, 1]` coordinates for Left, Middle, and Right panels given canvas aspect ratio, `layout`, `slantDegrees`, `heroWidthBias`, scaled `gutterFraction`, and scaled `outerMarginFraction`.
   - Applies strict geometric invariants: panels never invert or collapse to zero width even on narrow `9:16` canvases at maximum slant and gutter thickness (auto-clamps slant/gutter safely and exposes effective geometry in `UnifyPlan`).
   - Evaluates smooth eased interpolation $p \in [0, 1]$ for:
     - **3 -> 1 Expand Middle:** Outer panels ($L, R$) slide/dim smoothly underneath while Middle panel ($M$) polygon vertices + corner radius morph from center panel bounds to full frame (with optional pop drop-shadow).
     - **1 -> 3 Panel Slam:** Dividers and side panels slide in crisp lockstep from frame edges to target triple positions.
2. **Core Image / Metal Polygon Rendering in `UnifyCompositor`:**
   - Draws background / gutter fill in resolved `borderColor` (pure linear/Rec.709-consistent color conversion so SDR and HLG/HDR exports render accurate blacks/whites without crushed shadows or blown highlights).
   - For each panel: samples video frame / still at normalized time, applies item grade + vibe look + subject-centered aspect-fill transform into the panel's bounding box + Ken Burns motion, masks with antialiased polygon path + corner radius, and strokes optional inner `inkOutline` keyline.
   - Guarantees zero black-frame flashes at triple<->solo handoffs and exact frame-accurate sync across all three concurrent streams (opening at most 3 reader windows concurrently per triple segment to bound decoder memory).
3. **Audio Mixing (`UnifyAudioMixer`):**
   - Under `Hero Panel` *(default)*, routes audio exclusively from the center panel slot $M$ with smooth crossfades across cuts so `Triple(a, b, c) -> Solo(b)` has zero audio glitch on **`b`**'s voice/ambient track. `Balanced Mix` normalizes all 3 active clips equally (`1/sqrt(3)` gain weighting) before soundtrack ducking; `Music Only` mutes clip tracks.

### 3. UI, Storyboard & Visual NLE Timeline Integration

- **Unify Style Picker & Inspector (`UnifyPanel.swift`):**
  - **Comic Split** style tile in the Style grid.
  - Collapsible **Comic Split** inspector section (`id: "unify.comicSplit"`, registered in `LuttySectionRegistry.swift` — auto-shown/highlighted when `.comicSplit` is active) with:
    - Cut style segmented/visual picker (`Vertical`, `V-Cut`, `Slanted`, `Framed`, `Alternating`)
    - Border color quick chips (`Black`, `White`, `Cream`, `Crimson`, `Gold`, custom color well, `None`)
    - Sliders for `Gutter Width`, `Slant Angle`, `Center Width Bias`, `Outer Margin`, `Ink Outline`, `Corner Radius`, `Triple Seconds`, `Solo Seconds`
    - Transition pickers (`3 -> 1 Expand`, `1 -> 3 Return`), `Audio Focus`, and `Wrap Trailing Clips` toggle.
- **Storyboard Tiles (`UnifyBrowser.swift`, Plan 71):**
  - `.comicTriple` segments render as a live 3-part mini-triptych thumbnail card (`[a | b | c]`) showing the configured border color/angle and highlighting the middle Hero clip (`b`), alternating with full-frame Solo tiles (`[b]`).
  - Wrap-around segments display a subtle `Wrap` pill (`(g | a | b)`) so the user immediately understands why `a` and `b` close the loop cleanly before ending on `a`.
  - Drag-reordering clips in the selection deterministically replans every triple/hero assignment.
- **Visual NLE Timeline ([plan 62](62-visual-nle-timeline-UI-NEXT.md)):**
  - `UnifyTimelineAdapter` projects `.comicTriple` segments as stacked 3-strip triptych bars on the Video lane (displaying thumbnails/titles for $L, M, R$ with a center Hero dot), joined to the following Solo bar via an unmistakable **Comic Expand (`⤢`)** transition badge and compact `Comic V-Cut · 12px` effect pill.

---

## Undo, Automation & CLI parity

- **Undo & Persistence:** Every Comic Split option edit pushes onto `UnifyWorkspace` undo history and persists cleanly inside the saved Unify project ([plan 71](71-unify-storyboard-tweaks.md)).
- **Automation (`UnifyAutomation.swift`):** Records `.comicSplit` style and `UnifyComicSplitOptions` parameters so Automation workflows and Batch presets reproduce identical Comic Split reels headlessly.
- **CLI Contract (`lutty-cli unify plan | render`) & Parity:**
  - Accepts `--style comic-split` plus explicit flags:
    - `--comic-layout vertical|marvel-v|diagonal-slash|triptych-inset|alternating`
    - `--comic-portrait-layout vertical-panels|stacked-rows|stacked-v`
    - `--comic-border-color black|white|cream|crimson|gold|none|#RRGGBB`
    - `--comic-border-width <px>`, `--comic-outer-margin <px>`, `--comic-ink-outline <px>[:#RRGGBB]`, `--comic-corner-radius <px>`
    - `--comic-slant <deg>`, `--comic-center-bias <0.33...0.48>`
    - `--comic-wrap wrap|trim|solo`
    - `--comic-triple-seconds <s>`, `--comic-solo-seconds <s>`
    - `--comic-expand expand-middle|pop-zoom|cut|flash|dissolve`
    - `--comic-return panel-slam|cut|flash|slide|dissolve`
    - `--comic-audio hero|balanced|music-only`
    - `--comic-framing auto|center`
  - `unify plan` JSON output includes each `.comicTriple` segment's `panels` array (`slot`, `source`, `sourceStart`, `sourceDuration`) and normalized polygon coordinates so headless tests verify sequence math (`[a,b,c,d,e,f,g] -> (a,b,c), b, (d,e,f), e, (g,a,b), a`), continuity, and geometry without launching GUI.
  - All flags, `LuttySectionRegistry` IDs (`unify.comicSplit`), and shortcuts are documented in `CLI.md` and covered with 0 mismatches in `Tests/Resources/cli-parity.json`.

---

## Phased delivery & verification

*(Coordinated with and scheduled on the Unify thread:)*

1. **Stage 1 — Sequence Planner, Geometry & Unit Tests:**
   - Implement `ComicSplitSequencePlanner` and `ComicSplitGeometry` cleanly in `Sources/LuttyCore/Unify/`.
   - Fast unit tests verifying sequence generation across $n = 1 \dots 12$ (explicitly asserting `a..g -> (a,b,c), b, (d,e,f), e, (g,a,b), a`), all 3 `remainderPolicy` modes, continuous `Triple -> Solo` `sourceStart` handoff, polygon divider/gutter/slant clamping invariants on `16:9`, `1:1`, and `9:16`, and deterministic `Codable` `UnifyPlan` roundtrip.
2. **Stage 2 — Multi-Stream Compositor, Audio & Pixel-Parity Media Tests:**
   - Extend `UnifyCompositor` and `UnifyAudioMixer` to composite 3 concurrent video/photo panels with polygonal masks, gutter fill, ink outlines, expand/slam transitions, HLG/HDR color consistency, and continuous Hero-panel audio.
   - Bounded media-tier tests on tiny `64x36` color-coded generated clips verifying distinct colors appear in exact L/M/R panel regions during `.comicTriple`, border pixels match exact chosen color (`#000000` vs `#FFFFFF` vs custom), middle color fills frame on Solo transition, and `UnifyPreview` frame output matches `UnifyRender` exported pixels within codec tolerance.
3. **Stage 3 — Unify UI, Timeline Integration, CLI & Docs:**
   - Wire `UnifyStyle.comicSplit`, `Unify › Comic Split` section (`LuttySectionRegistry` = 0 problems), mini-triptych storyboard cards, Plan 62 `UnifyTimelineAdapter` triptych rendering, Undo/Automation persistence, CLI flags, `CLI.md`, and `Tests/Resources/cli-parity.json` (`LUTTY_PARITY_STRICT=1` = 0 mismatches).
