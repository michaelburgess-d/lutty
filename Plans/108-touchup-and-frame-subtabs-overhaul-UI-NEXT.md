# Plan 108 · `Styles › TouchUp` & `Styles › Frame` Sub-Tabs Overhaul

> **Status:** Approved by owner (7 Dec 2026) — Ready for implementation (Wave 3B, parallel with Plan 107 after Plan 106).
> **Scope:** `TouchUpPanel.swift`, `RetouchControls.swift`, `RetouchCanvas.swift`, `DepthEffectsControls.swift`, `PicturePanel.swift`, `WorkspaceRetouch.swift`, `WorkspaceDepth.swift` (UI polish only).
> **Depends on:** Plans 105 & 106.

---

## 1. Goal & Motivation

Previously, `Picture › Retouch` presented a 9-tile Photoshop tool grid (expanding to 12 tools with Detail's 4 sub-modes) mixing pixel-repair tools with tonal/colour brushes (`Dodge`, `Burn`, `Sponge`, `Clarity`, `Sharpen`, `Blur`), exposed raw technical jargon (`Heal` vs `Clone`, `Aligned`, `Flow`, `Spacing`, `Source Transform`) up front, and listed up to 128 individual spots and strokes in a flat wall of rows. Meanwhile, `Picture` mixed pixel cleanup (`Retouch`, `Depth Effects`) with geometric framing (`Crop`, `Perspective`, `Stabilisation`).

With Plan 106 splitting `Styles` into **`Look | TouchUp | Frame`**, this plan overhauls **`TouchUp`** and polishes **`Frame`** into calm, self-explanatory workspaces:

1. **`Styles › TouchUp` — Clean 3-Mode Pixel-Repair Retouch (`picture.retouch`):**
   - Replace the 9-tile tool grid with a focused **3-mode workflow** for pure pixel repair:
     1. **Remove** — Spot Heal (auto-sample click or drag to remove dust, spots, blemishes, wires) + **Patch** loop option + **`Find Dust`** one-click sensor-speck detector.
     2. **Clone & Repair** — plain-English segmented choice: **`Blend Texture`** (Healing Brush: matches destination tone/colour) vs **`Exact Copy`** (Clone Stamp: copies exact pixels), with a clear inline donor prompt (`"Option-click or Right-click on the picture to pick a clean source area"` + live source indicator) and a collapsed **`Advanced`** disclosure (`picture.retouch.brushDynamics` + `picture.retouch.sourceTransform`) tucking away `Aligned`, `Flow`, `Spacing`, `Sample All Layers`, and `Source Transform` (`Scale`, `Rotation`, `Flip`).
     3. **Skin & Eyes** — **`Skin Smooth`** (skin-aware smoothing) + **`Red-Eye`** pupil neutraliser.
   - **Tonal Brush Migration Discoverability:**
     - `Dodge`, `Burn`, `Sponge`, `Clarity`, `Sharpen`, and `Blur` are removed from the primary Retouch tool selector (having migrated to 1-click editable Local Mask Brush Presets in `Look › + Add Mask › Brush` via Plans 105 & 107).
     - Show a calm, unobtrusive link row at the bottom of the Retouch tool block:
       `"Dodge, Burn, Clarity & Sharpen moved to Look › Brush Masks"` with button **`Open Brush Presets →`** calling `workspace.openLookBrushPresets()`.
   - **Grouped Retouch History List:**
     - Replace the flat list of up to 128 per-spot/per-stroke rows with **collapsible grouped rows by tool category**:
       - `Spot Removal · N spots` (covers `grade.retouch` spots + `.spotHeal` / `.patch` operations)
       - `Clone & Repair · N strokes` (covers `.heal` / `.clone` operations)
       - `Skin & Eyes · N edits` (covers `.smooth` / `.redEye` operations)
       - `Legacy Tonal Strokes · N strokes` (shown **only** when the loaded file contains legacy saved `.dodge` / `.burn` / `.sponge` / `.clarity` / `.sharpen` / `.blur` `RetouchOperation`s — preserves full visibility, toggle, expand, and deletion of legacy edits!)
     - Each group row offers: expand chevron (revealing individual spots/strokes for fine selection, opacity, or deletion), group visibility eye toggle (enables/disables every item in that group in one undoable step), and group delete (`×`) with confirmation/undo.
2. **`Styles › TouchUp` — Depth Effects (`picture.depth`):**
   - Sits directly beneath `Retouch` inside `TouchUpPanel`.
   - Keeps staged Background Blur (`Off | Light | Strong`), Atmospheric Haze (`Amount`), Cinematic Focus (on Cinematic clips), and `Fine-Tune` / `Bokeh` disclosures.
   - Adds a concise cross-link chip `"Need to grade foreground/background? Add a Depth Mask in Look"` (navigating cleanly to `Look`) emphasizing that both tools share the single cached Depth Anything V2 map with zero recomputation.
3. **`Styles › Frame` (`PicturePanel.swift`):**
   - Clean, focused framing workspace hosting only:
     1. **`Crop & Framing`** (`picture.crop`) — starting section, explicit `Edit Crop`, `Auto Frame`, shape-ordered aspect ratios, Rotate/Flip & Straighten, collapsed `Saved Crops` and `Scale & Guides`.
     2. **`Perspective & Lens`** (`picture.perspective`) — Vertical/Horizontal perspective tilt + collapsed `Lens Corrections`.
     3. **`Stabilisation`** (`picture.stabilisation`) — video stabilisation + collapsed `Advanced`.

---

## 2. File Ownership & Key Implementation Rules

### Owned Files (disjoint from Plan 107!)
- `Sources/LuttyApp/TouchUpPanel.swift`
- `Sources/LuttyApp/RetouchControls.swift`
- `Sources/LuttyApp/RetouchCanvas.swift`
- `Sources/LuttyApp/DepthEffectsControls.swift`
- `Sources/LuttyApp/PicturePanel.swift`
- `Sources/LuttyApp/WorkspaceRetouch.swift` (add undoable group toggle / group clear helpers + safe default tool selection if a legacy tonal tool was previously active in `retouchSession`)
- `Sources/LuttyApp/WorkspaceDepth.swift` (only if minor touch-ups needed for TouchUp depth routing)

### Critical Invariants & Anti-Regression Rules
1. **100% Legacy Retouch Compatibility:**
   - Never delete or mutate existing saved `RetouchOperation`s of kind `.dodge`, `.burn`, `.sponge`, `.clarity`, `.sharpen`, `.blur` when opening a file! They continue to render identically and appear under the `Legacy Tonal Strokes` group so the user can inspect, hide, or remove them.
   - Ensure `retouchSession.activeTool` defaults to `.spotHeal` (Remove mode) and if it was somehow set to a migrated tonal tool when entering Retouch via UI, gently normalises to `.spotHeal` unless editing a selected legacy stroke.
2. **Undo & Automation:**
   - Group visibility toggle and group clear must commit through `WorkspaceRetouch`'s existing undoable transaction path (`commitRetouch(...)`) so every action is 1-step undoable!
3. **Section Inventory Compliance (`Scripts/test_section_inventory.py`):**
   - Keep registered IDs `"picture.retouch"`, `"picture.retouch.brushDynamics"`, `"picture.retouch.sourceTransform"`, `"picture.depth"`, `"picture.depth.fineTune"`, `"picture.depth.bokeh"`, `"picture.crop"`, `"picture.crop.savedCrops"`, `"picture.crop.guides"`, `"picture.perspective"`, `"picture.perspective.lens"`, `"picture.stabilisation"`, `"picture.stabilisation.advanced"` intact (never pass `defaultExpanded: true`).
4. **Glossary, Theme, Icon-Only & Accessibility:**
   - Strict en-GB (`Colour`, `Centre`, `Stabilisation`, `Normalise`, `Analyse`).
   - Strictly `LuttyTheme.*` tokens — zero raw font sizes, hex/RGB colours, or numeric corner radii.
   - All buttons & `LuttySegments` labelled — zero icon-only violations.
   - Meaningful accessibility labels and tooltips on every control.
