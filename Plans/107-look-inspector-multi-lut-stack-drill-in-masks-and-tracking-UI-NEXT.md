# Plan 107 · `Styles › Look` Inspector Overhaul: Multi-LUT Base Stack, Two-Level Mask Drill-In, Unified `+ Add Mask` & `Follow Motion`

> **Status:** Approved by owner (7 Dec 2026) — Ready for implementation (Wave 3A, parallel with Plan 108 after Plan 106).
> **Scope:** `StylesPanel.swift`, `StyleTile.swift`, `StyleLayerControls.swift`, `StyleLayerMaskRow.swift`, `StyleBrushToolBlock.swift`, `StyleContextMenus.swift`, `SmartMaskOverlay.swift`, `WorkspaceStyles.swift`, `WorkspaceBrushes.swift`, `WorkspaceSmartMasks.swift`, `ObjectTrackingSection.swift` (retired), plus new focused subviews under `Sources/LuttyApp/`.
> **Depends on:** Plans 105 & 106.

---

## 1. Goal & Motivation

The Styles Palette (visual live-preview grid, search, collections, hover audition) is Lutty's most loved UI, while everything surrounding it — `Style Layers`, `Layer`, `Mask`, `Object Tracking`, `Adjustments` target switching, and 5 competing mask entry points (`Mask: Click`, `Find Objects`, `Smart Brush`, `Sticky Object`, `New Adjustment Brush`) — is fragmented and confusing.

This plan rebuilds `Styles › Look` around three simple mental models while keeping the Styles Palette front-and-centre:

1. **First-Class Multi-LUT Whole-Frame Stacking right beneath the Styles Palette:**
   - The owner frequently stacks multiple LUTs and tunes each one's strength.
   - Directly below the Styles Palette grid (inside `styles.library`), show a compact **Active Looks Stack** whenever 1 or more whole-frame base looks (`mask == .whole`) are applied:
     - Each row shows: LUT name, inline `Strength` slider (`0–100%` with numeric readout), eye visibility toggle, move up/down (when ≥ 2 whole-frame looks), and remove (`×`).
     - Palette tiles support 1-click **replace base look** (never touching Local Masks!), **`+ Stack`** quick button on tile hover (and double-click / context menu `"Stack on Base Look"`) to add another LUT to the base stack immediately, and scroll-to-adjust strength.
2. **Two-Level Drill-In Inspector (`Whole Picture` ↔ `Mask: <Name>`):**
   - **Level 1 — Whole Picture (`workspace.stylesDrilledMaskID == nil`):**
     1. **`Style Library`** (`styles.library`) — beloved Styles Palette + inline **Active Looks Stack** + `+ Stack` affordance.
     2. **`Local Masks`** (`styles.layers`) — compact list of Local Masks (`mask != .whole`) showing mask badge (Subject, Object, Brush, Depth, Person/Sky), name, hybrid content chips (`Style` / `Adjustments` / `Tracked`), inline `Strength` slider, eye toggle, overflow menu (Duplicate, Mask Opposite, Rename, Delete), click-row-to-drill-in, and a prominent **`+ Add Mask`** button.
     3. **`Adjustments`** (`styles.controls`) — global picture adjustments (Auto Adjust, Shot Match, Light, Colour, RGB, Detail, Motion). No confusing `"Whole Image | Layer"` picker at Level 1!
     4. **`Source`** (`styles.source`) & **`Recipes`** (`styles.recipes`) — collapsed by default.
   - **Level 2 — Drilled Into One Mask (`workspace.stylesDrilledMaskID != nil`):**
     - Pinned breadcrumb bar at top of `StylesPanel` (`// section-inventory: header`): **`← Whole Picture`** / **`Mask: <Editable Name>`** + unified **`Strength` slider** + **`Done`** button.
     - Hides whole-frame clutter (`Active Looks Stack`, global `Source`, `Recipes`, sibling masks) and shows ONLY three clear sections for this mask:
       1. **`Selection & Motion`** (`styles.mask`) — `Inside | Outside` invert toggle, `+ Add / − Subtract` refine actions (Brush or Click/Object depending on mask kind), compact **`Edges…`** popover (Feather, Expand/Contract, Smooth, Refine Edges, Overlay colour/opacity), `Mask Opposite` button, and for video clips ONE unified **`Follow Motion`** toggle (default ON for Subject & Object masks, opt-in for Brush masks) with inline progress/status and a single **`Click object to re-lock here`** recovery pill when drift or loss is detected.
       2. **`Style on Mask`** (`styles.library` reused scoped to this mask) — the exact same beloved **Styles Palette** (with `None` chip to clear just the mask's LUT while keeping its adjustments!) + optional `Texture` (`styles.layer.texture`) disclosure! Hovering a tile auditions that LUT inside this mask's matte!
       3. **`Adjustments on Mask`** (`styles.controls` reused scoped to this mask) — Light, Colour, RGB, Detail sliders editing `layer.adjustments` directly (working **simultaneously** with the mask's Style thanks to Plan 105 hybrid layers!).
3. **One Unified 5-Choice `+ Add Mask` Chooser:**
   - Retire `ObjectTrackingSection.swift` completely (removing its duplicate layout and `StylesPanel` suppression hacks).
   - Pressing **`+ Add Mask`** opens a clean popover/sheet with 5 plain-English choices:
     1. **Subject** — instant 1-click main subject isolation (auto-enables `Follow Motion` on video) and drills straight into the new mask.
     2. **Select Object** — enters unified interactive hover-preview + click / box / scribble mode on the canvas (merges legacy `Mask: Click` + `Find Objects` + `Sticky Object`; auto-detects & tracks on video with `Follow Motion` ON).
     3. **Brush** — shows **`Freehand Brush`** + optional **`Snap to Edges`** toggle (replaces separate `Smart Brush` / `Sticky Object` toggles) + **1-click Brush Presets** migrated from Retouch (`Dodge`, `Burn`, `Sponge +`, `Sponge −`, `Clarity`, `Sharpen`, `Soften`, `Custom`). Clicking any preset creates the Local Mask layer with its preset adjustments, activates brushing immediately, and drills into the mask!
     4. **Depth** — 1-click range presets (`Near / Foreground`, `Midground`, `Far / Background`) + compact Near–Far range control + `Pick on Picture` (reusing the cached Depth Anything V2 map!).
     5. **People & Sky** — Person chips (with Face/Hair/Skin options) + Sky camera auxiliary mattes.
   - When `workspace.pendingOpenBrushPresets == true` (triggered from `TouchUp`'s migration link), automatically open the `+ Add Mask` chooser focused on the **Brush Presets** tab and clear the flag!

---

## 2. File Ownership & Key Implementation Rules

### Owned Files (disjoint from Plan 108!)
- `Sources/LuttyApp/StylesPanel.swift`
- `Sources/LuttyApp/StyleTile.swift`
- `Sources/LuttyApp/StyleLayerControls.swift`
- `Sources/LuttyApp/StyleLayerMaskRow.swift`
- `Sources/LuttyApp/StyleBrushToolBlock.swift`
- `Sources/LuttyApp/StyleContextMenus.swift`
- `Sources/LuttyApp/SmartMaskOverlay.swift`
- `Sources/LuttyApp/WorkspaceStyles.swift`
- `Sources/LuttyApp/WorkspaceBrushes.swift`
- `Sources/LuttyApp/WorkspaceSmartMasks.swift`
- `Sources/LuttyApp/ObjectTrackingSection.swift` (retire / remove unused file and any `styles.objectTracking` entries from `LuttySectionRegistry.swift` — coordinate cleanly during Wave 3A or Wave 4)
- New modular files under `Sources/LuttyApp/`:
  - `LookBaseStackView.swift` — compact Multi-LUT Base Stack rows beneath the Styles Palette.
  - `LookLocalMasksSection.swift` — Level 1 `Local Masks` list + `+ Add Mask` trigger.
  - `AddMaskChooserPopover.swift` — unified 5-choice `+ Add Mask` chooser including migrated Brush Presets.
  - `LookMaskDrillInHeader.swift` — pinned `← Whole Picture / Mask: <Name>` + unified `Strength` + `Done` bar.

### Critical Invariants & Anti-Regression Rules
1. **Non-destructive tile clicking:**
   - At Level 1 (`Whole Picture`): single-click tile calls `StyleTileSelection.only` (which Plan 105 made non-destructive to Local Masks!), hover `+ Stack` or double-click calls `StyleStackEditing.stackBaseLook(...)`.
   - At Level 2 (`Drilled into Mask`): single-click tile assigns `styleKey` to the drilled mask (preserving `adjustments` — hybrid!), clicking `None` clears ONLY `styleKey` & `texture` on that mask (preserving `adjustments` & mask!).
   - Hover audition at Level 1 previews whole-frame without breaking Local Masks; hover audition at Level 2 previews inside the drilled mask's matte!
2. **Unified `CanvasModeBar` (no duplicate canvas pills):**
   - Remove the bespoke top-center pill from `SmartMaskOverlay.swift` so `CanvasModeBar` is the ONLY top-center pill during Click/Object selection and tracking. Keep only the interactive canvas mask tint, hover silhouette, prompt dots/boxes, and a small inline recovery pill (`"Click object to re-lock here"`) when tracking reports `.lost` or drift at the current frame.
3. **Section Inventory Compliance (`Scripts/test_section_inventory.py`):**
   - Re-use registered section IDs (`styles.library`, `styles.layers`, `styles.controls`, `styles.mask`, `styles.source`, `styles.recipes` and their registered groups) cleanly across Level 1 and Level 2 so every `LuttyDisclosure` id matches `LuttySectionRegistry` and never passes `defaultExpanded: true`.
   - Mark the Level 2 breadcrumb header with `// section-inventory: header`.
   - Remove `"styles.objectTracking"` and `"styles.objectTracking.refine"` from `LuttySectionRegistry.swift` once `ObjectTrackingSection` is retired (verify with `python3 Scripts/test_section_inventory.py`).
4. **Glossary, Theme, Icon-Only & Accessibility:**
   - Strict en-GB (`Colour`, `Centre`, `Normalise`, `Analyse`, `Stabilisation`).
   - Strictly `LuttyTheme.*` tokens — zero raw font sizes, hex/RGB colours, or numeric corner radii.
   - All buttons/segments labelled (no icon-only `LuttySegments` or unallowlisted icon buttons).
   - Meaningful accessibility labels & tooltips on every control.
   - Every committed edit stays undoable and recorded via existing `Workspace` commit paths!
