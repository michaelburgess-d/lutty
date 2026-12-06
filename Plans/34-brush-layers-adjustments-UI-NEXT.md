# Styles Tab: Brush, Layers, Masks and Adjustments

> **Status (`-UI-NEXT`):** Slices 1–3 (`StyleBrushDefaults` `5%` size / `75%` hardness / `20%` feather in `Settings › Editing › Brushes`, chrome deduplication, single-row Target bar, compact Layer list, promoted `Layer` and `Mask` sections, fixed `Invert` + `Overlay` row, single-column `Size` / `Hardness` / `Feather` `StyleBrushToolBlock`, retitled `Adjustments` (`styles.controls`) + `⋯` actions) and Slice 4 style-brush `[` / `]` + Escape/Delete shortcut routing are implemented, `xhigh`-reviewed (all findings resolved), and verified headlessly on `ws3/d-brush-layers-ui`. Slice 4 Retouch row-geometry alignment & optional `editing.retouch.*` defaults remain deferred (outside `ws3/d-brush-layers-ui` file ownership; Retouch UI follow-ons now live in [plan 69](69-picture-tab-UI-NEXT.md)), and live GUI checks remain open in [Open issues](../OPEN_ISSUES.md#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34).
> **UX overhaul (`-UI-NEXT`, appended below):** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026. Extends this plan with UX-047–UX-058, UX-212, UX-213 and UX-280 (taking the Styles UI slices of plans 10, 31 and 33). Depends on [plan 65](65-ux-foundations-UI-NEXT.md) (stages 1, 3, 4, 5, 6, 7 and 8) and [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md). Applies O-1, O-6, O-8, O-12, O-13, O-18, O-21 and O-22 as settled.

**Headline findings**
- The Styles inspector edits one selected layer in two sibling sections and names it five times; several actions exist in two or three places.
- Mask controls are split across two files and six separate toggles and buttons.
- "5% size" maps to `0.05` stored as radius ÷ the picture's shorter side, the unit the inspector slider and saved strokes already use.
- Default Brush settings can ship first as an independent slice with no CLI source change.

**Owner decisions** (my recommendation is what the spec assumes)
1. **Size unit.** The setting is a radius, so a 5% brush spans 10% of the shorter side. If the owner meant diameter, that is a relabel of the whole inspector, not a reinterpretation of this setting.
2. **New brush layers.** They start from the configured defaults, where today they inherit the session's last brush. The alternative is sticky values, with defaults used only at launch and by the reset arrows.
3. **Section rename.** "Style Controls" becomes "Adjustments"; the id stays `styles.controls`.
4. **Paired sliders.** Plan 33's side-by-side Brush Size and Hardness are reversed to single-column rows.

---

## A. Diagnosis

### A1. Duplicated chrome

| What | Where | Count |
|---|---|---|
| Layer name | Target bar `StylesPanel.swift:578`; layer row; `"Settings for \(layer.name)"` `StyleLayerControls.swift:93`; name field `:183`; `PictureAdjustmentControls.swift:53` header; plus the status line | 5 + 1 |
| `Adjustment Layer` label | `StyleLayerControls.swift:194`, `StylesPanel.swift:84` | 2 |
| `Save as Custom Style…` | `StyleLayerControls.swift:200`, `StylesPanel.swift:90`, `StyleContextMenus.swift:107` | 3 |
| New brush layer, under two names | `New Brush` `StylesPanel.swift:599`; icon-only `New Adjustment Brush` `StyleLayerControls.swift:54` | 2 |
| Move adjustments to a brush | `Move to Brush…` `StylesPanel.swift:141`; icon-only `StyleLayerControls.swift:59` | 2 |
| `Duplicate Layer with Inverted Mask` in the same menu | `StyleContextMenus.swift:85` and `:122` | 2 |

### A2. Target bar
- `StylesEditingTargetHeader` (`StylesPanel.swift:559-630`) takes two rows.
- The title is `"\(layer.name) · Brush Layer"` (`WorkspaceBrushes.swift:27-39`) with tail truncation, so the suffix eats the name: the screenshot shows `Red Adjustment Brush · B…`.
- Row 2 (`New Brush`, `Library`) repeats actions that sit directly below it.
- Selecting a plain style layer leaves the bar on "Whole Image" while the layer's settings are open. Nothing explains that the sliders still change the whole image.

### A3. Two sections edit one layer
- `Style Layers › Settings for X` (`StyleLayerControls.swift:93-98`) and `Style Controls` (`StylesPanel.swift:80-113`) both edit the selected layer.
- The deepest path is six levels: Styles › Style Layers › Settings for X › Mask row › Refine Mask (`StyleLayerMaskRow.swift:891`) › Refine with Brush (`:918`).
- The sliders that `Refine with Brush` reveals render outside that disclosure, in a different file (`StyleLayerControls.swift:234-285`).

### A4. Unlabeled icon-only buttons
- Toolbar: `StyleLayerControls.swift:54`, `:59`, `:64`, `:71`. Two of the four glyphs mean "brush".
- A red trash on every row (`:171`).
- Move Up and Move Down beside the name field (`:183-190`).
- `Undo Stroke` (`:256`) and `Clear Mask` (`:260`, an eraser glyph sitting next to an `Erase` checkbox).

### A5. Cramped sliders
- Brush Size and Hardness share a row (`StyleLayerControls.swift:244-249`).
- Each gets (304 − 10) ÷ 2 = 147 pt at 340 pt. After the 21 pt reset arrow the track is at most 126 pt, or 145 pt at 378 pt, before disclosure indentation.
- Plan 33 asks for about 160 pt of travel.
- Feather sits alone at full width, so the three related controls have two geometries.

### A6. Fragmented mask state
- A brush mask is controlled from six places:
  - the Mask picker
  - `Invert` (`StyleLayerMaskRow.swift:696`)
  - the Overlay menu (`:703-737`)
  - the `Paint on Picture` checkbox (`StyleLayerControls.swift:240`)
  - the `Erase` checkbox (`:252`)
  - Undo, Clear and Fill (`:256-268`)
- The paint and erase labels have six variants by layer kind and inversion (`:237-239`, `:252`).
- `actionRow` renders after status, depth controls, instructions and banners (`StyleLayerMaskRow.swift:119-121`), so Invert and Overlay change position with the mask type.

### A7. Inconsistent brush semantics
- The readout uses whole percent (`StyleLayerControls.swift:292`), so the stock `radius = 0.045` (`:6`) cannot be shown exactly.
- Size and Hardness reset to struct literals; Feather resets to 0 through a default parameter (`:250`, `:290`).
- Two sliders are called "Feather": brush feather (`:250`) and the first Refine Mask slider (`StyleLayerMaskRow.swift:892`).
- One unpersisted `styleBrush` (`Workspace.swift:598`) serves every layer and smart-mask refinement.

### A8. Friction between Styles, Picture and Retouch
- Light, Color, RGB and Detail live under Styles › "Style Controls"; the Picture tab holds crop, geometry, retouch and depth.
- The style brush is radius ÷ shorter side (`StyleLayers.swift:403-407`). The Retouch brush is diameter ÷ long edge (`DESIGN.md:155`).
- `[` and `]` work only in Retouch (`WorkspaceShortcuts.swift:224`, `:328-329`). The style brush has no size or hardness keys.

---

## B. Redesigned information architecture (340–378 pt)

### B1. Mental model

> **Revised by the v0.10.0 UX overhaul (settled decisions O-1, O-13 and O-22):** See [UX overhaul (v0.10.0 review, 6 Dec 2026)](#ux-overhaul-v0100-review-6-dec-2026) below. Under O-22 ([`UX-047`](#ux-047--styles-opens-on-the-style-library-order-by-task)), Styles now opens on **Style Library** first and orders sections by task frequency: **Style Library → Adjustments → Style Layers (with Layer & Mask) → Source → Recipes**, with a source-problem banner raised under the target bar when log/HDR decoding looks wrong ([`UX-050`](#ux-050--split-source--recipes-surface-input-problems-at-the-top)). The Target bar shows only when there is a choice or while painting ([`UX-049`](#ux-049--one-whole-image-target-shown-once)), and Style Library tiles preview the user's current picture by default under O-13 ([`UX-051`](#ux-051--library-tiles-show-the-users-picture-curated)).

The page reads top to bottom as: **what am I editing → the stack → this layer → its mask → its adjustments**.

| Zone | Contents | Shown when |
|---|---|---|
| Target bar (pinned, one row) | What sliders and painting affect, and one exit | Always |
| Style Layers (`styles.layers`) | The stack only: rows and one `Add` menu | Always |
| Layer (`styleLayers.settings`, promoted to a section) | Name, Style, Strength, Texture | A layer is selected |
| Mask (new `styles.mask`) | Source picker, Invert and Overlay, source-specific block | A layer is selected |
| Adjustments (`styles.controls`, retitled) | Auto and Match (whole image), Light, Color, RGB, Detail | Always |
| Style Library, Source & Recipes | Unchanged | Always |

### B2. Rules
1. **One home per action.** Inline chrome shows an action once. Context menus may mirror it, also once.
2. **Each section header names its subject** through `detail:`; no body row repeats it.
   - Layer shows the layer name.
   - Mask shows a summary such as `Brush · 3 strokes`, reusing `StyleStackEditing.summary`.
   - Adjustments shows `Whole Image`, `Shot 3` or the adjustment layer's name.
3. **The target bar never appends a kind suffix.** Kind is a leading glyph. The name gets `layoutPriority(1)`, middle truncation, and the full name in `.help` and the accessibility label.
4. **Brush tool controls show only while painting.** Idle shows one prominent `Paint on Picture` button.
5. **Sliders are single-column `LuttyInlineSliderRow`s** with `labelWidth: 65, readoutWidth: 44`. That gives about 160 pt of track at 340 pt.
6. **Icon-only is allowed for three glyphs**: the eye, the row `⋯`, and slider reset arrows. Everything else is titled.
7. **`Paint | Erase` is one two-segment control.** A `LuttyRowNote` states the effect ("Painting reveals this layer." or "Painting hides this layer."). This replaces the six label variants.
8. **Invert and Overlay sit directly under the Mask picker** for every mask type.
9. **While painting, `styles.mask` is locked open** (today the lock is on `styleLayers.settings`). Layer can collapse.
10. **Behaviour is preserved for style layers.** Selecting one keeps Adjustments on the whole image, and a note says so. Forcing a switch would break the common flow of picking a style and then adjusting it, because `Workspace.swift:754` selects the layer on apply.

### B3. Control placement

| Control | Today | New home |
|---|---|---|
| New Adjustment Brush, Brush In a Style, Add Layer, Move Adjustments to Brush… | Four icons plus the header `New Brush` | One titled `Add` menu in the Style Layers title row (`.accessory`) |
| `Library` | Target bar row 2 | `Add › Browse Style Library` (same scroll request, `WorkspacePane.swift:85`) |
| Delete layer | Red trash per row | Row `⋯` (the existing `StyleLayerMenu`) and the Delete key |
| Move Up and Move Down | Icons beside the name | Row `⋯`, existing shortcuts |
| `Save as Custom Style…`, `Save Style…`, `Move to Brush…`, Reset | Inline buttons, duplicated | Adjustments title-row `⋯` menu ("Adjustment Actions") |
| `Adjustment Layer` label | Two places | Removed; the row glyph and section detail carry it |
| Paint on Picture | Checkbox | Prominent full-width button when idle; `Done` in the target bar while painting |
| Erase | Checkbox | `Paint | Erase` segments |
| Undo Stroke, Fill, Clear | Two icons and one titled button | Three titled buttons in the brush block |
| Invert, Overlay | After status rows | Fixed second row of Mask |
| Refine's "Feather" | Same label as the brush | "Edge Feather" (label only) |

### B4. Wireframes (304 pt content at 340 pt)

**1a. Whole Image, no layers**
```
┌────────────────────────────────────────────┐
│ ◐ Whole Image                              │  pinned, 30 pt
└────────────────────────────────────────────┘
▾ Style Layers              None    [+ Add ▾]
   Click a style to use it. Add a layer to
   change part of the picture.
▾ Adjustments           Whole Image    [ ⋯ ]
   [ Clip | Shot 3 ]               video only
   [ Auto ]        [ Match to Reference… ]
   ▸ Light                        2 adjusted
   ▸ Color
   ▸ RGB
   ▸ Detail
▸ Style Library
▸ Source & Recipes
```

**1b. Whole Image, with layers**
```
┌────────────────────────────────────────────┐
│ ◐ Whole Image                              │
└────────────────────────────────────────────┘
▾ Style Layers           2 layers   [+ Add ▾]
   👁 ▤ Red Adjustment Brush  🖌  100%   ⋯
   👁 ◈ Warm Film                  75%   ⋯
▾ Adjustments           Whole Image    [ ⋯ ]
   …as 1a
```
Row budget: eye 28, kind 18, mask glyph 16, strength 40, `⋯` 28, spacing 30. That leaves about 144 pt for the name (about 19 characters).

**2a. Adjustment layer, Brush mask, idle**
```
┌────────────────────────────────────────────┐
│ ▤ Red Adjustment Brush       [Whole Image] │
└────────────────────────────────────────────┘
▾ Style Layers           2 layers   [+ Add ▾]
  ▌👁 ▤ Red Adjustment Brush  🖌  100%   ⋯
   👁 ◈ Warm Film                  75%   ⋯
▾ Layer               Red Adjustment Brush
   Name      [ Red Adjustment Brush        ]
   Strength  ─────────────────●  100%   ↺
▾ Mask                    Brush · 3 strokes
   Mask      [ Brush                     ▾ ]
   ☐ Invert                    [ Overlay ▾ ]
   [ 🖌  Paint on Picture                B ]
   [ Fill ]  [ Clear ]
▾ Adjustments   Red Adjustment Brush   [ ⋯ ]
   ▸ Light   ▸ Color   ▸ RGB   ▸ Detail
```
Bar budget: 284 pt inside the card, minus glyph 24 and a text-only `Whole Image` button of about 92, leaves about 160 pt for the name (about 22 characters).

**2b. Same layer, painting**
```
┌────────────────────────────────────────────┐  accent outline
│ 🖌 Red Adjustment Brush            [ Done ]│
└────────────────────────────────────────────┘
▾ Mask (locked open)       Brush · painting
   Mask      [ Brush                     ▾ ]
   ☐ Invert                    [ Overlay ▾ ]
   [      Paint       |       Erase       ]
   Size      ───●──────────────    5%   ↺
   Hardness  ────────────●─────   75%   ↺
   Feather   ───●──────────────   20%   ↺
   [ ↶ Undo Stroke ]     [ Fill ]  [ Clear ]
   Painting reveals this layer.
```
`Done` turns the brush off and keeps the layer selected. B and Escape do the same.

**2c. Style layer, Brush mask**
Same as 2a and 2b, with these differences:
- Layer adds `Style [ Warm Film ▾ ]` and `▸ Texture`.
- The bar reads `◐ Whole Image` when idle and `🖌 Warm Film [Done]` while painting.
- Adjustments shows detail `Whole Image` and one note: "Style layers have no sliders of their own. These change the whole image."

**3a. Smart mask (Subject, Person, Click, From Camera)**
```
▾ Mask                 Subject · inverted
   Mask      [ Subject          On-device ▾]
   ☑ Invert               [ Overlay: Ruby ▾]
   ◌ Tracking… 42%                 status row
   [ Track Segment ]  [ Track Whole Clip ]
   ( Person 1 ) ( Person 2 )       ≥ 2 people
   ▸ Refine Mask
       Edge Feather / Expand / Fine Edges
       ☐ Refine with Brush
       └ on: the 2b brush block renders here
   3 points   [ Undo Point ] [ Clear Points ]
```

**3b. Depth mask**
```
▾ Mask                     Depth · 0–45%
   Mask      [ Depth                     ▾ ]
   ☐ Invert                    [ Overlay ▾ ]
   ( Near ) ( Mid ) ( Far ) ( ⌖ Pick )
   Near      ●─────────────────    0%   ↺
   Far       ────────●─────────   45%   ↺
   Falloff   ───●──────────────   18%   ↺
   [ Analyze Shot ]  [ Analyze Clip ]   video
   ▸ Refine Mask
```

### B5. Forward compatibility
- **`StyleLayerMaskRow.swift`** keeps every source-specific block (`depthRangeControls` `:278`, `videoDepthAnalysisRow` `:397`, `refineDisclosure` `:878`). Only `body` `:80-146` is reordered, so later depth work merges cleanly.
- **The brush block** becomes one view, `StyleBrushToolBlock`, used by Brush masks and by Refine with Brush. A future mask type gets it for free.
- **Retouch** stays in Picture › Retouch with its own state. After Plan 14 merges it adopts the same row geometry and the Size, Hardness, Feather order. It shares no state with the style brush.

---

## C. Default Brush options in Settings › Editing

### C1. Registry keys
All three go in `Sources/LuttyCore/Settings/SettingsRegistry.swift`, section `.editing`, between `editing.stylePreviewDelay` (order 30, `:56`) and `editing.styleAuto.method` (order 40, `:67`). They use `affectsRendering: false`, no `legacyStorage`, and the same flags as `editing.stylePreviewDelay`. They need no migration.

| Key | Kind | Default | Order | UI |
|---|---|---|---|---|
| `editing.brush.defaultSize` | `.double(min: 0.005, max: 0.2, step: 0.005, unit: nil)` | `.double(0.05)` | 32 | 0.5–20%, shown as 5% |
| `editing.brush.defaultHardness` | `.double(min: 0, max: 1, step: 0.05, unit: nil)` | `.double(0.75)` | 34 | 0–100%, shown as 75% |
| `editing.brush.defaultFeather` | `.double(min: 0, max: 1, step: 0.05, unit: nil)` | `.double(0.20)` | 36 | 0–100%, shown as 20% |

- **Mapping:** percent = stored value × 100, identical in Settings, the inspector, and CLI stroke JSON (`"radius": 0.05`).
- **Ranges** match the inspector sliders (`StyleLayerControls.swift:245-250`).
- **Meaning** (`StyleLayers.swift:403-407`): size is the radius; hardness 75% is a solid core to 0.75 r; feather 20% extends the soft edge to 1.2 r.
- **Titles:** "Default brush size", "Default brush hardness", "Default brush feather".
- **Summaries** (one sentence each, no decimals):
  - "Sets the radius new mask brushes start with, as a fraction of the picture's shorter side."
  - "Sets how much of a new mask brush is solid before its edge softens."
  - "Sets how far a new mask brush's soft edge extends beyond its size."
- **Search terms** per key: `brush, default, mask, paint, adjustment brush, style layer`, plus `size, radius`, or `hardness, hard, soft, edge`, or `feather, soft, falloff`.
- **Reserved:** `editing.retouch.*` for Plan 14.
- **Section text:**
  - `SettingsDescriptor.swift:64`: "Enhance steps, style previews, brush defaults, framing guides, and edit history."
  - `LuttySettingsPanel.swift:42`: "Enhance, style previews, brush defaults, My Auto, place names and media tools."

### C2. Settings UI
Add a disclosure in `editingSection`, after Styles (`LuttySettingsPanel.swift:800-808`):

```swift
LuttyDisclosure("Brushes", id: "settings.editing.brushes", systemImage: "paintbrush.pointed") {
    LuttySettingSliderRow(key: "editing.brush.defaultSize", …, title: "Size",
        accessibilityTitle: "Default brush size")      // readout: percent, 0...1 fraction digits
    LuttySettingSliderRow(key: "editing.brush.defaultHardness", …, title: "Hardness", …)
    LuttySettingSliderRow(key: "editing.brush.defaultFeather", …, title: "Feather", …)
    LuttyRowNote("New brush layers start with these, and the reset arrows beside the brush sliders "
               + "return to them. Size is relative to the picture's shorter side. Retouch tools keep their own size.")
    LuttyIconButton(title: "Restore Brush Defaults", …, showsTitle: true)   // resets the three keys
}
```

- Follow the argument shape of the `editing.stylePreviewDelay` row at `:801`. Fallback range, step and reset equal the table values.
- Snap writes with `(v * 1000).rounded() / 1000`, so returning to 5% equals the default literal and clears the override.
- Add `.section("settings.editing.brushes", .settings(.editing))` between `LuttySectionRegistry.swift:244` and `:245`.

### C3. Runtime consumption

**New pure type** `Sources/LuttyCore/Settings/StyleBrushDefaults.swift` (unit-testable; no `Package.swift` change, since the target globs its folder):
```swift
public struct StyleBrushDefaults: Equatable, Sendable {
    public var size, hardness, feather: Double
    public static let factory = StyleBrushDefaults(size: 0.05, hardness: 0.75, feather: 0.20)
    public init(store: SettingsStore)                 // reads the three keys
    /// A live value still equal to the old default follows the new one; a moved value is kept.
    public static func rebase(_ live: Double, from old: Double, to new: Double) -> Double
}
```

| Moment | Behaviour | Where |
|---|---|---|
| Launch | `styleBrush` starts from the configured defaults | `Workspace.swift:598` becomes `StyleBrushSettings(defaults: LuttySettings.shared.brushDefaults)`, following the `cropGuide` precedent at `:1180` |
| Struct literals | `radius = 0.05, hardness = 0.75, feather = 0.2`; add `init(defaults:)` and `mutating apply(_:)` | `StyleLayerControls.swift:4-10` |
| Reset arrows | Size, Hardness and Feather reset to the configured default | `StyleLayerControls.swift:244-250`, later `StyleBrushToolBlock`; observe `LuttySettings.shared` as `WorkspaceStage.swift:16` does |
| Size readout | `.percent.precision(.fractionLength(0...1))` | `StyleLayerControls.swift:292` |
| Settings change | Each live parameter is rebased: an untouched one follows, a moved one is kept | New `brushDefaultsObserver` beside `cropGuideObserver`, `Workspace.swift:1335` |
| Live slider edits | Session-only; never written back to Settings | No change |
| New brush layer | Applies the defaults, then starts painting | One helper `beginBrushing(fresh:erases:)` replaces the four copies at `WorkspaceBrushes.swift:123-124`, `:159-160`, `:277-278` and `WorkspaceStyles.swift:178-181` |
| Resuming a layer | Keeps the live brush: `startBrushing` (`WorkspaceStyles.swift:160`), `.toggleBrush` (`WorkspaceShortcuts.swift:355`), Fill Mask, Refine with Brush (`WorkspaceSmartMasks.swift:1674-1675`) | No change |
| Saved strokes | Carry their own values; `StyleBrushStroke.init(hardness: = 0.8)` (`StyleLayers.swift:43`) is left alone | Several tests omit `hardness` and rely on that default; settings must never change a saved render |

- `LuttySettings.swift` gains `@Published private(set) var brushDefaults`, refreshed in `syncPublishedFromStore` (`:531`).
- Brush settings stay tool state: not in the Grade, not undoable, not recorded by Automation.
- CLI writes are seen at the next app launch, as with every other setting; there is no live observer of the settings file.

**Retouch stays distinct**, for four reasons:
- Its unit differs: diameter ÷ long edge, capped at 15%.
- `retouchBrush` doubles as the selected-spot editor (`WorkspaceRetouch.swift:204-212`).
- On `ws2/b`, feather is computed as 1 − hardness, so 20% feather and 75% hardness cannot both hold.
- That branch is rewriting the Retouch defaults (0.04 and 0.6).

### C4. Tests and CLI parity

**`Tests/LuttyCoreTests/SettingsRegistryTests.swift`**
- `:28`: `all.count == 39` becomes `42`.
- `uiPilotMetadataHelpersMatchRegistryKeys` (`:897`): add the three keys with exact `DoubleSliderSpec`s.
- The existing sweeps then cover the new keys: search terms, single-sentence summary, `affectsRendering == false`, valid slider specs, and `changingEverySettingHasNoEffectOnSavedEditRender` (`:455`).

**New `Tests/LuttyCoreTests/StyleBrushDefaultsTests.swift`** (`.timeLimit(.minutes(1))`)
- `factory` equals the registry defaults.
- `init(store:)` reads overrides.
- Setting the default value removes the override.
- An out-of-range value is rejected.
- `rebase` follows an untouched value and keeps a moved one.

**`Scripts/test_cli.py`, `settings` scenario** — add a block that leaves no overrides behind, so the existing exact-set checks on `--changed` and `reset --section editing` still hold:
- `get editing.brush.defaultSize` returns `value 0.05, default 0.05, isOverridden false, min 0.005, max 0.2, step 0.005, affectsRendering false`.
- `set … 0.08` returns `isOverridden true`.
- `set … 0.5` returns `E_USAGE` and leaves the value unchanged.
- `reset` returns the key in `resetKeys`.
- `list --search brush` includes all three keys.

**`LuttyCLI`** needs no source change, because `SettingsCommands.swift` is registry-driven. `cli-parity.json` is untouched by this slice.

---

## D. Phased implementation and verification

### Slice 1 — Default Brush settings
Independent; ships first; one builder.

| Target | Files |
|---|---|
| LuttyCore | `Settings/SettingsRegistry.swift`, `Settings/SettingsDescriptor.swift:64`, new `Settings/StyleBrushDefaults.swift` |
| LuttyApp | `LuttySettings.swift`, `LuttySettingsPanel.swift`, `LuttySectionRegistry.swift`, `StyleLayerControls.swift`, `Workspace.swift`, `WorkspaceBrushes.swift`, `WorkspaceStyles.swift` |
| LuttyCLI | none |
| Tests | `SettingsRegistryTests.swift`, new `StyleBrushDefaultsTests.swift`, `Scripts/test_cli.py` |

### Slice 2 — Remove duplicated chrome
No structural move.

- **`StylesPanel.swift`**
  - Make the target bar one row.
  - Delete `:83-102` and `:139-163`, replacing them with the Adjustments `⋯` accessory.
  - Retitle the section and update the string at `:226`.
- **`StyleLayerControls.swift`**
  - Replace the toolbar with the `Add` menu.
  - Replace the row trash with `⋯`.
  - Delete `:192-208`'s label and button, and the up and down icons.
- **`StyleContextMenus.swift`**: drop the duplicate at `:122`.
- **`WorkspaceBrushes.swift:27-39`**: drop the suffix and add a kind glyph accessor.
- **`PictureAdjustmentControls.swift:51-66`**: remove the header row in `.adjustmentLayer` mode.
- **Accessibility ids**: keep `lutty.styles.target.wholeImage` and `lutty.styles.targetHeader`. Move `…newBrush` and `…library` onto the `Add` menu items. They are referenced only in `StylesPanel.swift`.

### Slice 3 — Layer, Mask and Adjustments sections
- **New `StyleBrushToolBlock.swift`** and a `StyleMaskSection` wrapper.
- **`StyleLayerControls.swift`**: split into the list and the Layer section.
- **`StyleLayerMaskRow.swift`**: move `actionRow` up to directly after the picker; relabel "Edge Feather".
- **`EditorControls.swift`**: add a titled variant of `LuttySegments` (`:312`), which is icon-only today.
- **`LuttySectionRegistry.swift`**
  - `:106` becomes `.section("styleLayers.settings", …)` with the same `.defaults` storage, so "Show Layer Settings" (`StyleContextMenus.swift:32`) and the `LuttyStyleLayerSettingsExpanded` key keep working.
  - Add `.section("styles.mask", .page(.looks))`.
- **`PaletteDestination.swift`**: add terms "adjustments" and "mask" only if titles are indexed.

### Slice 4 — After Plan 14 merges
- Route `[` and `]` to the style brush while `styleBrush.enabled`, inside the existing `smallerRetouchBrush` and `largerRetouchBrush` handlers (`WorkspaceShortcuts.swift:224`, `:328-329`, `:498`). Adding no new `ShortcutAction` avoids `cli-parity.json` churn.
- Align Retouch row geometry.
- Optionally add `editing.retouch.*` defaults.

### Invariants
- **Section registry:** every `LuttyDisclosure` id is in `LuttySectionRegistry`, uses the `styles.` / `styleLayers.` / `settings.editing.` prefixes, and never sets `defaultExpanded: true` *(revised by O-1 / O-22 / [`UX-047`](#ux-047--styles-opens-on-the-style-library-order-by-task) and [`UX-055`](#ux-055--slider-hierarchy-essentials-first-tonal-rgb-one-step-away): global `defaultExpanded = false` is replaced by a per-tab starting-section entry and per-group defaults verified by `Scripts/test_section_inventory.py`)*. `Scripts/test_section_inventory.py` passes.
- **Stable ids:** `styles.layers`, `styles.controls`, `styles.controls.*`, `styles.layer.texture`, `styles.layer.maskRefine`, and palette `.styleLayers` and `.tonalRGB` are unchanged.
- **CLI parity:** `cli-parity.json` is keyed by `file:line` for Workspace methods. Slices 1–3 move lines in `WorkspaceBrushes.swift` and `WorkspaceStyles.swift`, so re-sync it and run the `cli_parity` scenario.
- **Edits:** every commit stays undoable, Automation-recorded and CLI-reachable. No stroke or mask call path changes.
- **Accessibility:** every icon-only control keeps a label and `.help`. Segments expose `.isSelected`. `Done` is reachable by VoiceOver without scrolling.
- **Off limits:** `Package.swift`, `Sources/LuttyCore/Unify/` and `Sources/LuttyApp/Unify*` are not touched.

### Headless verification
Coordinator or the single builder; `uptime` load below 12 first.
```sh
LUTTY_NATIVE_DEBUG=1 Scripts/build.sh core
LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'SettingsRegistryTests|StyleBrushDefaultsTests'
LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all
python3 Scripts/test_section_inventory.py
python3 Scripts/test_cli.py --cli .build/debug/lutty-cli --match settings
python3 Scripts/test_cli.py --cli .build/debug/lutty-cli --match cli_parity
```
After Slice 3, also run `--filter 'AdjustmentBrushTests|StyleControlsTests|SmartMaskTests'`.

### Live GUI checklist
Owner only; agents cannot launch the app.
1. **Settings › Editing › Brushes** shows 5%, 75%, 20%. Drag each slider, restore defaults, and search "brush".
2. **Fresh launch**: New Adjustment Brush gives a 5 / 75 / 20 brush and reset arrows return to it. Change Settings while painting: untouched sliders follow, a moved one stays.
3. **At 340 pt and 378 pt** (windows 1280×820 and 820×570): no fixed label truncates, a 20-character layer name fits the bar, and slider travel is about 160 pt.
4. **Each wireframe state** (1a, 1b, 2a, 2b, 2c, 3a, 3b): Invert and Overlay sit in the same place for every mask type.
5. **Painting**: `Done`, B and Escape all exit. Paint and Erase work on normal and inverted masks. Undo Stroke, Fill and Clear each undo with ⌘Z.
6. **VoiceOver** reads the bar as "Editing target: …" and names every row action.
7. **Unverified from code alone**: whether stepped SwiftUI sliders draw tick marks in Settings, and how much the disclosures indent their content.

---

## UX overhaul (v0.10.0 review, 6 Dec 2026)

### Why

Slices 1–3 cleaned up the internal chrome of the Styles inspector (one-row target bar, one `Add` menu, promoted Layer and Mask sections, single-column brush sliders), but the v0.10.0 full-app review (`E-styles.md`, `L-complex-state.md`, evidence under `.build/ui-capture/tour-0.10.0/`) exposed the layer above that structural work:

1. **Inverted front door.** On first visit (`crops/video-looks--inspector.png`, `shots/video-looks.png`), Styles opens to a non-interactive `Whole Image` pill and four collapsed headers (`Style Layers · None`, `Adjustments · Whole Image`, `Style Library`, `Source & Recipes`) above 60% empty space. The one-click looks sit third and collapsed, while the teaching hint ("Click a style to use it…") hides inside `Style Layers`, roughly 1,100 pt above the tiles.
2. **Hidden tile interactions and sample-scene tiles.** Single-click replace, double-click stack, scroll-to-strength and hover-preview exist only inside tooltips (`StyleTile.swift:131-137`), while tiles render a shared sample scene (`crops/video-looks--expanded-p2--inspector.png`) instead of the user's current picture, with duplicate names ("Warm", "Cool") qualified only by 8 pt filenames.
3. **Competing "Auto" and grading vocabularies.** Four controls use the word "Auto" (`Auto`, `Source Auto`, `Make This My Auto`, per-slider `Auto <Control>`), plus the transport's `Enhance`; `Auto`'s method ("Subtle") is static text; `Match to…` exposes implementation words ("Classical Oklab + Vision"); and `Source & Recipes` fuses urgent log/RAW decoding with unrelated multi-group Recipes at the very bottom of the tab.
4. **Overflow menus, ambiguous resets, and flat sliders.** At neutral, the Adjustments `⋯` menu is entirely disabled with no reasons (`menus/video-looks--adjustment-actions.txt`), `Save as Custom Style…` lives only inside `⋯`, `Move Adjustments to Brush…` is duplicated in `Add`, RGB has two simultaneous reset buttons ("Reset All" / "Reset All RGB"), and all seventeen sliders appear at one level.
5. **Unbounded brush mode and invisible masks.** Under layered edits (`shots/complex-video-expanded-preview.png`, `shots/complex-video-styles-brush-painted.png`), brush mode persists into Expand Preview where the inspector's `Done` is hidden, reframes without showing the delivered crop outline, defaults `Mask overlay mode` to `Off` with no mask thumbnail or stroke count while painting, and lists layers top-first while timeline chips run bottom-first.
6. **Unfinished Smart Mask and Shot Match UI follow-ons.** Plan 10's >4-person Vision crowd fallback (`StyleLayerMaskRow.swift:815-830`) and Plan 31's Shot Match reference scrubbing, weak/shared-Style warnings, non-blocking Skin-Aware re-solve, and `Settings › Editing › Shot Match` defaults remain open.

### Patterns applied

This overhaul implements the shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md) without inventing local variants:

- **UXP-1 Disclosure ladder** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — `UX-047`, `UX-050`, `UX-055`
- **UXP-3 What's applied** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — `UX-049`, `UX-058`
- **UXP-4 Mode bar** ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — `UX-049`, `UX-057`
- **UXP-5 Scope and target grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) — `UX-056`
- **UXP-6 Status contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — `UX-057` (mode mirroring in the info area, [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md))
- **UXP-7 Reset and undo grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar)) — `UX-048`, `UX-050`, `UX-054`
- **UXP-8 Glossary and copy style** ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) — `UX-052` (plus en-GB spelling and O-18 tooltips across all items)
- **UXP-9 Explain the unavailable** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — `UX-053`, `UX-212`, `UX-213`, `UX-280`
- **UXP-10 Command and menu contract** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — `UX-049`, `UX-052`, `UX-053`
- **UXP-11 Labels over glyphs** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — `UX-056`
- **UXP-12 Gesture grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) — `UX-048`
- **UXP-13 Preview truth** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — `UX-048`, `UX-051`, `UX-213`, `UX-280`
- **UXP-14 Learn in place** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — `UX-055`

### Decisions applied (settled)

- **O-1 (First-visit disclosure):** Each tab opens one starting section on first visit and after Reset UI; the user's open/closed choices win thereafter. On Styles, the starting section is `styles.library` (revises Plan 57's all-collapsed default and Plan 34 §D's global `defaultExpanded = false`).
- **O-6 (Automatic tool names):** **Enhance** (file-wide transport), **Auto Adjust** (Styles sliders; per-control `Auto <Control>`), **Normalise Source** (was Source Auto; values: `Folder Default` / `Exposure & White Balance` / `Colour Only` / `Tone Only` / `Off`), **Input Profile** (was bare Input), **Remember My Tweaks** (was Make This My Auto; badge/value `Auto Adjust + my tweaks`, replacing `+ mine`).
- **O-8 (Timeline effects policy):** File-wide style badges appear once at the timeline lane head in top-first order matching the Style Layers list (coordinated with [plan 62](62-visual-nle-timeline-UI-NEXT.md) `UX-084`).
- **O-12 (Spelling):** British spelling in all display strings (**Colour**, **Normalise**, **Normalised**, **Centre**, **Stabilisation**).
- **O-13 (Style Library tile previews):** Library tiles render the user's current frame (or clip poster) at rest, with the sample scene only as a loading fallback and behind a view preference ("Tile Preview: This Picture / Sample Scene").
- **O-18 (Tooltip style sheet):** Title Case control names; 1–2 sentence-case sentences stating what changes, then scope or reversibility; no `...`, use `…` only for dialog-opening titles.
- **O-21 (Reset arrows at default):** Always shown, dimmed at default with `"Nothing to reset"`, as implemented in `146323e`.
- **O-22 (Styles section order — revises Plan 34 §B1):** **Style Library → Adjustments → Style Layers (with Layer & Mask) → Source → Recipes**, with a source-problem banner raised under the target bar when log/HDR input looks mis-decoded.

---

### Items

#### UX-047 — Styles opens on the Style Library; order by task
- **Sources:** `E-styles-01`, `plan33-styles-order`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity:** critical · **Effort:** M
- **Revises:** Plan 34 §B1 (Mental model table), §B4 wireframe 1a, and §D Invariants (no `defaultExpanded: true`).
- **Experience change:**
  - Reorder Styles sections by task frequency while keeping all existing section IDs (`styles.library`, `styles.controls`, `styles.layers`, `styleLayers.settings`, `styles.mask`, `styles.source`, plus the new `styles.recipes` from `UX-050`):
    1. **Style Library** (`styles.library`) — **starting section**, open on first visit and after Reset UI (O-1, O-22); user's own open/closed state wins thereafter.
    2. **Adjustments** (`styles.controls`) — collapsed at Level 0, showing its UXP-3 summary when non-neutral.
    3. **Style Layers** (`styles.layers`) — collapsed at Level 0, showing its UXP-3 summary (e.g. `1 layer · Warm 100%`), with the conditional **Layer** (`styleLayers.settings`) and **Mask** (`styles.mask`) sections directly beneath it whenever a layer is selected.
    4. **Source** (`styles.source`) — collapsed at Level 0, always showing its decoded value (configuration section, `UX-050`).
    5. **Recipes** (`styles.recipes`, split out in `UX-050`).
  - Move the teaching line out of `Style Layers` to directly above the Style Library grid, updated to: `"Click a style to use it on its own. Double-click to add it as a layer."`
  - Give `Style Layers` a real empty state: `"No layers yet. Double-click a style, or use Add to brush a change onto part of the picture."`
  - Exception to frequency order: when the container reports log or HDR but `Input Profile` is `Display`, raise the Source problem banner directly under the target bar (`UX-050`).
  - Replace the global `LuttySectionRegistry.defaultExpanded = false` with a per-tab starting-section entry (`styles.library` for `.looks`) and update `Scripts/test_section_inventory.py` to enforce one starting section per tab.
- **Code anchors:** `Sources/LuttyApp/StylesPanel.swift` (`StylesPanel.body` at `:40`, `:101`, `:183`, `:295`; conditional Layer/Mask at `:72-99`); `Sources/LuttyApp/StyleLayerControls.swift` (`:65` teaching line); `Sources/LuttyApp/LuttySectionRegistry.swift` (`defaultExpanded` at `:79`, `styles.*` entries at `:102-113`); `Scripts/test_section_inventory.py`.
- **CLI, Automation and undo implications:** View order and disclosure defaults only — no CLI, Automation or edit-history change. Re-check tutorial `revealed:` targets on `styles.layers`, `styles.controls` and `styles.library`, and Command Palette jump-and-highlight scroll targets.
- **Acceptance checks:**
  - Fresh launch or Reset UI on Styles shows `Style Library` open with `Original` ticked and the two-sentence hint above the grid, followed by collapsed headers (`Adjustments`, `Style Layers`, `Source`, `Recipes`) with summaries.
  - Collapsing `Style Library` and expanding `Style Layers` persists across tab switches and relaunch until Reset UI.
  - `Scripts/test_section_inventory.py` passes with per-tab starting sections.

#### UX-048 — Make tile behaviour visible (replace, stack, brush, strength)
- **Sources:** `E-styles-04`
- **Pattern:** UXP-12 Gesture grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) / UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth))
- **Severity:** critical · **Effort:** M
- **Experience change:**
  - Keep existing gestures (single-click replaces, double-click stacks/toggles, scroll adjusts strength, hover previews, `⌥`-click applies to selection) and expose visible equivalents:
    1. Keep the permanent two-sentence hint above the grid (`UX-047`).
    2. On pointer hover, show a compact bottom verb bar on the tile in the existing badge style: unapplied tiles read `"Click: use alone · Double-click: add as layer"`; applied tiles read `"Scroll: strength 60%"`.
    3. On the selected or in-use tile, include two titled buttons in the bar — **Add as Layer** and **Brush In** — mirroring the existing VoiceOver actions (`StyleTile.swift:105`) and context menu.
    4. When a single click replaces a stack of two or more layers, apply immediately and post the shared transient notice `"Replaced 3 layers — Undo"` (UXP-7, [65](65-ux-foundations-UI-NEXT.md) `UX-016`) rather than a confirmation dialog.
    5. Document `⌥`-click in the tooltip and add a matching tile context-menu item: `"Apply to Selected files (n)"` (using UXP-5 live counts).
    6. Update tile tooltips to O-18 style: Title Case style name, then `"Click to use it alone; double-click to add it as a layer. ⌘Z undoes a replace."`
  - Hover preview remains side-effect-free and obeys `editing.stylePreviewDelay`. Tile commits are locked while brush painting is active (`UX-057`).
- **Code anchors:** `Sources/LuttyApp/StyleTile.swift` (`StyleTile` at `:5`, `.accessibilityActions` at `:105`, tooltip at `:131-137`, badge overlay at `:204`); `Sources/LuttyApp/StyleContextMenus.swift`; `Sources/LuttyApp/WorkspaceStyles.swift` (`activateStyleTile`).
- **CLI, Automation and undo implications:** No change to `activateStyleTile` undo or Automation recording; the notice's Undo invokes standard undo. Hover bar is view chrome and never renders into Save Frame or export. `editing.stylePreviewDelay` remains a preference outside edit history.
- **Acceptance checks:**
  - Hovering an unapplied tile shows the verb bar without breaking `editing.stylePreviewDelay`; hovering an applied tile shows its scroll-strength caption.
  - Clicking **Add as Layer** or **Brush In** on the selected tile executes the same undoable action as the context menu and VoiceOver action.
  - Replacing a 2+ layer stack via single-click posts `"Replaced N layers — Undo"` and clicking Undo restores the stack in one step.

#### UX-049 — One Whole Image target, shown once
- **Sources:** `E-styles-05`, `A-shell-11` (part 3: Whole Image chip outside any section)
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) / UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar))
- **Severity:** major · **Effort:** M
- **Extends / revises:** Plan 34 §B1 (Target bar changes from "Always" to "when there is a choice or while painting"), §B2 rules 2, 3 and 10, and §B4 wireframes 1a–2c.
- **Experience change:**
  - Turn `StylesEditingTargetHeader`'s `"◐ Whole Image"` pill from a static `AXGroup` into a real menu button with accessibility label `"Editing target"` and stable identifier `lutty.styles.targetHeader`. Clicking opens a menu listing `Whole Image`, each adjustment layer, and the shot under the playhead when shots exist, with a `✓` on the active target (UXP-10).
  - Show the pinned target bar **only when there is a choice** (the file has at least one adjustment layer or detected/split shots) **or while painting** (when it carries `Done` as the inspector mirror of the on-canvas mode bar, `UX-057`). At Level 0 on an unlayered single-shot file, the orphan chip disappears.
  - Stop repeating `"Whole Image"` in the `Adjustments` header `detail:` slot. Show only its UXP-3 adjusted-state summary (e.g. `"2 adjusted"`, blank at neutral), except when editing per-shot offsets (`"Shot 3 offsets"`).
  - Move the note `"Style layers have no sliders of their own…"` out of the `Adjustments` body into the `Layer` section of a selected plain style layer: `"This layer is a style. The sliders in Adjustments change the whole image."` Keep Plan 34 §B2 rule 10 binding behaviour unchanged.
- **Code anchors:** `Sources/LuttyApp/StylesPanel.swift` (`StylesEditingTargetHeader` at `:688`, `StylesPanel` note at `:116-122`, `Adjustments` disclosure at `:101`); `Sources/LuttyApp/StyleLayerControls.swift` (`StyleLayerSettingsSection` at `:229`).
- **CLI, Automation and undo implications:** Switching the editing target is view navigation (not undoable, not Automation-recorded, no CLI change). The target menu must never swallow the brush-mode `Done` button.
- **Acceptance checks:**
  - On a clean file with no layers or shots, no `Whole Image` pill appears above `Style Library`.
  - Adding an adjustment layer or splitting into shots reveals the pinned target bar; clicking it switches between `Whole Image`, each adjustment layer and the active shot with a `✓` on the current target.
  - Selecting a plain style layer shows the whole-image explanation inside `Layer`, not two sections down in `Adjustments`.

#### UX-050 — Split Source & Recipes; surface input problems at the top
- **Sources:** `E-styles-06`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder))
- **Severity:** major · **Effort:** M
- **Revises:** Plan 34 §B1 ("Style Library, Source & Recipes — Unchanged").
- **Experience change:**
  - Split `Source & Recipes` (`styles.source`) into two disclosures in the existing idiom:
    1. **Source** (`styles.source`) — holds decoding and normalisation: **Input Profile** (O-6; **RAW Rendering** for stills), conditional log pickers renamed per UX-001 (**Conversion** replacing Input Style; **Base Contrast** replacing log Rendering), RAW Rendering values (`Camera` / `Lutty (scene light)`), **Normalise Source** (O-6), **Remember My Tweaks** (O-6), and `"Use Settings for New Media"`. Because decoding has no neutral state, Source is a configuration section and always shows a collapsed `detail:` summary (UXP-3), e.g. `"Display · Normalise: Folder Default"` or `"Camera RAW · +0.2 EV"`.
    2. **Recipes** (new section id `styles.recipes`, last on the tab) — hosts `RecipeControls` (keeping its Batch instance). Because Recipes holds no file edit state, it is a documented UXP-7 exception with no `↺` reset button.
  - **Problem badge (UXP-1):** When container metadata indicates log or HDR (reusing the existing Apple Log / log-tag detection) while `Input Profile` is `Display`, badge the `Source` header and raise one inline banner directly under the target bar at the top of Styles: `"This clip looks like S-Log3. Set Input Profile in Source."` with a **Fix in Source** button that opens `styles.source` and focuses the picker (reusing `StylesPanel.swift:388`).
  - Add O-18 tooltips to `Input Profile` and `RAW Rendering`, e.g. `"Input Profile — Tells Lutty how the file was recorded. Display means it needs no conversion."`
  - **Reset Source Settings** keeps its exact scope (input, rendering, Normalise Source) and never touches recipes.
- **Code anchors:** `Sources/LuttyApp/StylesPanel.swift` (`styles.source` at `:295-346`, open-and-focus helper at `:388`); `Sources/LuttyApp/RecipeControls.swift` (`:6-60`); `Sources/LuttyApp/PersonalAutoControls.swift` (`:7-95`); `Sources/LuttyApp/LuttySectionRegistry.swift` (add `styles.recipes`, migrate open state); `Sources/LuttyApp/PaletteDestination.swift` (`sourceAuto`, `personalAuto`); `Sources/LuttyApp/Workspace.swift` (`:1755` undo label `"Change Input Profile"`).
- **CLI, Automation and undo implications:** `Reset Source Settings` remains one undoable step; CLI `grade auto` / `auto bias` and `AutoMode` enum identifiers stay unchanged (`CLI.md` maps UI terms via `UX-002`). Palette destination IDs stay stable. Undo/History labels adopt `"Input Profile"`, `"Normalise Source"`, `"Remember My Tweaks"`.
- **Acceptance checks:**
  - `Source` and `Recipes` appear as separate sections; `Source` always shows its collapsed summary; `Recipes` has no `↺`.
  - Opening an S-Log3 clip decoded as `Display` shows the top banner; clicking **Fix in Source** expands `Source` and focuses `Input Profile`.
  - `Reset Source Settings` resets decoding and normalisation only, in one undo step, without affecting saved recipes.

#### UX-051 — Library tiles show the user's picture, curated
- **Sources:** `E-styles-07`
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth))
- **Severity:** major · **Effort:** M
- **Revises:** Plan 34 §B1 ("Style Library — Unchanged"); settles O-13 (reconciling `README.md:26` and `DESIGN.md:118`).
- **Experience change:**
  - Render Style Library tiles through the user's current frame (or clip poster for video) at rest using the export renderer at thumbnail size, reusing `StyleTile.swift:85` per-generation rendering and `DESIGN.md:305`'s pause-during-playback rule. Show the shared sample scene only as a loading fallback while thumbnails render.
  - Add a Library view option: **Tile Preview: This Picture / Sample Scene** (defaulting to `This Picture`), persisted as a view preference so colourists who want a fixed cross-file reference keep it.
  - Curate tile presentation and labels:
    1. Keep `Original` pinned first with the readable qualifier `"No style"`.
    2. Disambiguate duplicate display names by kind at readable size (`"Warm — Built-in"`, `"Warm — LUT file"`) instead of 8 pt filenames; keep the full filename in the tooltip. Apply the same qualifiers in `Add › Brush In a Style`.
    3. Lead each built-in tile tooltip with a one-line intent statement per O-18 (e.g. `"Soft, lifted shadows and pastel highlights."`).
    4. Add O-18 tooltips for each collection (`All Styles`, `Photo`, `Artistic`, `Cinematic`, `Custom`). Keep the `Custom` empty state explaining `Save as Custom Style…`.
- **Code anchors:** `Sources/LuttyApp/StyleTile.swift` (`StyleTile` at `:5`, generation render at `:85`, qualifier at `:239`); `Sources/LuttyApp/StylesPanel.swift` (`styles.library` at `:183-265`, Custom empty state at `:220`); `Sources/LuttyApp/StyleLayerControls.swift` (`Add › Brush In a Style` menu); `Sources/LuttyCore/Settings/SettingsRegistry.swift` (view preference if registry-backed, or `LayoutPreferences`).
- **CLI, Automation and undo implications:** View-only; thumbnails and the `Tile Preview` preference are outside edit history, Automation and recipes. Tiles run through the shared grade renderer so preview matches export. Measure GPU cost while scrubbing to confirm pause-during-playback keeps playback smooth.
- **Acceptance checks:**
  - Opening Styles on a still or video renders tiles from the current picture/poster; switching `Tile Preview` to `Sample Scene` restores the fixed scene.
  - Duplicate `Warm` / `Cool` tiles show readable kind qualifiers in both the grid and `Add › Brush In a Style`.
  - Playback pauses tile re-renders without frame drops.

#### UX-052 — Auto Adjust method, Match to…, and per-slider Auto made visible
- **Sources:** `E-styles-08`
- **Pattern:** UXP-8 Glossary and copy style ([65](65-ux-foundations-UI-NEXT.md#uxp-8-glossary-and-copy-style)) / UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Apply O-6 naming: rename the button to **Auto Adjust** and per-slider items to `Auto <Control>` (`Auto Exposure`, `Auto Warmth`, etc.).
  - Replace the orphan static `"Subtle"` text beneath Auto Adjust with a titled menu button (`"Method: Subtle"`), containing a `✓`-ticked radio group with outcome subtitles:
    - `Balanced — full correction`
    - `Subtle — half of Balanced`
    - `Levels — stretches blacks and whites`
  - Remove Method items from the Auto Adjust chevron menu so the chevron holds only one-shot run actions under `"Run Auto Adjust On"`: `Everything Auto Adjust Can Set` (replacing `All Supported Controls`), `Exposure`, `Warmth & Tint` (replacing `Temperature`), `Brilliance`, `Tone`, `Vibrance`. This serves as the visible UXP-12 equivalent of right-click `Auto <Control>`, and each slider tooltip appends `"Right-click for Auto <Control>."`
  - After Auto Adjust runs, replace the closed `"Why Auto Chose These Values"` disclosure (`styles.autoNotes`) with a single visible summary line: `"Exposure +0.4 EV · Warmth −8 — Details"`, where **Details** expands the full measurement notes.
  - Update **Match to…** tooltip to O-18 outcome copy: `"Match to Reference — Makes this file's exposure and colour match a reference photo or frame. Runs on this Mac."` Move `"Classical Oklab + Vision"` out of the UI into Help.
  - When a Shot Match is active on the file/shot, show a reciprocal status line in Adjustments: `"Matched to Beach.jpg — Adjust"`, linking to the Shot Match card. Also show the normalisation status line from `UX-002` whenever `Normalise Source` is active (`"Source normalised (+0.2 EV) — change in Source"`).
- **Code anchors:** `Sources/LuttyApp/StylesPanel.swift` (`Auto` + chevron menu at `:482-515`, `autoNotes` at `:151`, source normalisation summary at `:337`); `Sources/LuttyApp/ShotMatchControls.swift` (`:122`, `:221`); `Sources/LuttyApp/PictureAdjustmentControls.swift` (slider tooltips & context menus).
- **CLI, Automation and undo implications:** `editing.styleAuto.method` remains a saved setting outside edit history. Auto Adjust runs stay single undoable steps recorded by Automation (`style auto`, CLI `grade auto`). Undo and History labels adopt `"Auto Adjust"` and `"Auto <Control>"`.
- **Acceptance checks:**
  - Changing the Auto Adjust method via `"Method: Subtle"` ticks the active option and updates `editing.styleAuto.method`; the chevron menu contains only run-on actions.
  - Running Auto Adjust immediately displays a one-line summary with `Details` rather than a closed disclosure.
  - `"Classical Oklab + Vision"` no longer appears in the Match button tooltip or picker chrome.

#### UX-053 — Saving and rescue actions out of overflow menus
- **Sources:** `E-styles-09`
- **Pattern:** UXP-10 Command and menu contract ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** major · **Effort:** M
- **Revises:** Plan 34 §B3 rows for the `Add` menu and Adjustments `⋯` ("Adjustment Actions").
- **Experience change:**
  - Generalise the single-predicate disabled-reason pattern (`StylesPanel.swift:482`) across Styles so every disabled control and menu item states why it is unavailable (UXP-9, [65](65-ux-foundations-UI-NEXT.md) `UX-010`). Put reasons in help tags, Command Palette disabled reasons, and short menu parentheticals where space permits:
    - `"Save as Custom Style… (move a slider first)"`
    - `"Selected files (select another file; this one is the source)"`
    - `"Remember My Tweaks (turn on Normalise Source, then move a slider)"` — and explicitly state why it is unavailable on video when applicable.
  - Promote **Save as Custom Style…** out of `⋯`: once Adjustments is non-neutral (Level 1), show a titled **Save as Custom Style…** button at the foot of `Adjustments` and remove it from the `⋯` overflow menu, leaving `⋯` for secondary actions only.
  - Remove `"Move Adjustments to Brush…"` from the `Style Layers` `Add` menu (`StylesPanel.swift:459`) so `Add` creates new things only (Plan 34 §B2 rule 1); keep it in `Adjustments ⋯` (`:376`).
  - Give **Recipes** titled controls at rest: **Save Recipe…** and a **Recipes** menu (replacing the icon-only `+` and `⋯` in `RecipeControls.swift:44,52`).
  - When no recipes exist, collapse Manage Recipes into an empty-state block modelled on the Custom collection: `"Recipes save styles, adjustments, framing, audio and text together, to reuse or share."` with **Save Recipe…** and **Import Recipe…** buttons.
- **Code anchors:** `Sources/LuttyApp/StylesPanel.swift` (`:199`, `:376`, `:459`, `:482`); `Sources/LuttyApp/RecipeControls.swift` (`:44`, `:52`); `Sources/LuttyApp/PersonalAutoControls.swift` (`:15-25`).
- **CLI, Automation and undo implications:** Labels, placement and disabled-reason strings only; existing save, import and move-to-brush transactions, undo steps, Automation records and CLI commands are unchanged.
- **Acceptance checks:**
  - At neutral, every disabled item in Styles menus exposes a non-empty reason derived from its enablement predicate.
  - Moving any Adjustments slider reveals **Save as Custom Style…** at the foot of `Adjustments`.
  - `"Move Adjustments to Brush…"` appears once (in `Adjustments ⋯`), not in `Add`.
  - `Recipes` shows titled **Save Recipe…** and **Import Recipe…** controls when empty.

#### UX-054 — Styles resets: one per scope, no duplicates
- **Sources:** `E-styles-10`
- **Pattern:** UXP-7 Reset and undo grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-7-reset-and-undo-grammar))
- **Severity:** minor · **Effort:** S
- **Revises:** Plan 34 §B3 (`Adjustments ⋯` drops duplicate Reset). Keeps O-21's always-present `↺` dimmed at default (`146323e`).
- **Experience change:**
  - **RGB resets:** Rename inline buttons to **Reset This Range** and drop the in-body **Reset All Ranges** button because the RGB group-header `↺` already resets all four ranges (one reset idiom per surface). In the RGB slider context menu, replace the duplicate `"Reset All RGB"` with `"Reset <Range> Range"` (omitted when range is `All`) and `"Reset All Ranges"`. Update the RGB group-header `↺` tooltip to list its members: `"Resets All, Shadows, Midtones and Highlights RGB to neutral. ⌘Z restores it."`
  - **Style Library filter clear:** Change `"Reset Style Library Filters"` (`StylesPanel.swift:254`) from `↺` to a text button **Clear Search & Collection** (scoped to this instance via its title parameter), so `↺` means edit reset only.
  - **Scope words on section resets:**
    - `Style Layers` header reset becomes **Remove All Layers**, tooltip `"Removes every style layer and the base style. ⌘Z restores them."` (dropping the inaccurate `"and look adjustments"`).
    - `Adjustments` header reset becomes dynamic: `"Reset Adjustments (Whole Image)"` or `"Reset Warm Brush"` (`StylesPanel.swift:110`).
  - Remove `"Reset Adjustments"` from `Adjustments ⋯`, where it duplicates the header `↺`.
- **Code anchors:** `Sources/LuttyApp/TonalRGBControls.swift` (`:28`, `:38`, `:194-198`); `Sources/LuttyApp/PictureAdjustmentControls.swift` (`:135`); `Sources/LuttyApp/StylesPanel.swift` (`:60`, `:110`, `:254`, `:376-390`); `Sources/LuttyApp/WorkspaceSectionResets.swift` (`resetStyleLayers` at `:45-55`).
- **CLI, Automation and undo implications:** Every edit reset stays a single undoable step with Undo/History labels matching the new titles (`UXP-7`). `Clear Search & Collection` is view state outside edit history.
- **Acceptance checks:**
  - RGB shows one inline **Reset This Range** button plus the group-header `↺`; the slider context menu has no duplicate item when `All` is selected.
  - `Style Library` uses text **Clear Search & Collection**, not `↺`.
  - `Adjustments ⋯` contains no duplicate reset item; `Style Layers` reset accurately names layers and base style only.

#### UX-055 — Slider hierarchy: essentials first, tonal RGB one step away
- **Sources:** `E-styles-11`, `plan33-styles-order`
- **Pattern:** UXP-1 Disclosure ladder ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) / UXP-14 Learn in place ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity:** major · **Effort:** M
- **Experience change:**
  - Tier the seventeen Adjustments sliders through first-run group defaults without hiding any group behind a mode switch:
    - On first run and after Reset UI, **Light** (`styles.controls.light`) and **Colour** (`styles.controls.color`, en-GB per O-12) default open; **RGB** (`styles.controls.rgb`) and **Detail** (`styles.controls.detail`) default closed. Saved user state wins after first visit. Each closed group shows its UXP-3 summary (e.g. `"RGB — 2 adjusted"`).
  - While every slider is neutral, show one dismissible Learn-in-place tip under `Auto Adjust` (UXP-14, [98](98-help-and-tutorials-pass-UI-NEXT.md) `UX-129`): `"New to this? Try Auto Adjust, then Exposure and Warmth."` Dismiss permanently after the first manual slider move.
  - Split `"Exposure / ISO"` by media kind: stills keep EV plus ISO-equivalent readout; video shows `"Exposure"` in EV only (matching CLI semantics).
  - Audit slider keyboard/double-click reset behaviour across `Light`, `Colour`, `RGB` and `Detail` (`UX-203` in [65](65-ux-foundations-UI-NEXT.md)), then append one consistent keyboard hint line to every slider tooltip (e.g. `"Arrow keys: 1% · Shift-arrow: 10% · Double-click resets"` — documenting only verified gestures).
- **Code anchors:** `Sources/LuttyApp/LuttySectionRegistry.swift` (`styles.controls.light/color/rgb/detail` at `:110-113`); `Sources/LuttyApp/PictureAdjustmentControls.swift` (group disclosures, Exposure/ISO label, slider tooltips); `Sources/LuttyApp/StylesPanel.swift` (starter tip).
- **CLI, Automation and undo implications:** Group open defaults and tip dismissal are UI state, not edits. Exposure storage and CLI remain in EV.
- **Acceptance checks:**
  - On first expansion of `Adjustments` (or after Reset UI), `Light` and `Colour` are open while `RGB` and `Detail` are collapsed with live summaries when adjusted.
  - Video files display `Exposure` in EV without an ISO readout; stills retain EV + ISO.
  - Every slider tooltip across all four groups lists the same verified keyboard/reset hint.

#### UX-056 — Label the Library and Recipes controls
- **Sources:** `E-styles-12`
- **Pattern:** UXP-11 Labels over glyphs ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) / UXP-5 Scope and target grammar ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar))
- **Severity:** minor · **Effort:** S
- **Experience change:**
  - Title the two icon-only buttons beside Search styles: **Import…** and **Apply to…** (slightly narrowing the Search field to fit cleanly at 340 pt).
  - Update the **Apply to…** menu to use UXP-5's shared scope words with live counts derived from the active selection/filter (`DESIGN.md:123`):
    - `"Selected files (3)"`
    - `"Shown files (6 of 214)"`
    - `"Picked files (n)"` (shown when any file is picked)
    - `"Whole folder (214)"`
    - Zero-count options stay visible, disabled with their UXP-9 reason.
  - Move `"Include Video Input Settings"` below a divider as a checkmarked toggle: `"Also Copy Input Profile"` (O-6).
  - Add O-18 tooltips:
    - **Import…**: `"Adds LUT files (.cube, .3dl) or Lightroom and darktable presets to the library."`
    - **Collection**: `"Shows one group of styles."`
    - **Search**: `"Filters styles by name."`
  - (Recipes titled buttons are covered in `UX-053`.)
- **Code anchors:** `Sources/LuttyApp/StylesPanel.swift` (Library toolbar around `:185-225`, `applyToOtherMedia` menu).
- **CLI, Automation and undo implications:** `Apply to…` remains one undoable, Automation-recorded multi-file edit reachable from the CLI; only titles and live counts change. Audit tutorials/Automation scripts so none depend on retired `"Filtered Media"` or `"Entire Folder"` strings.
- **Acceptance checks:**
  - At 340 pt and 378 pt, **Import…** and **Apply to…** render with visible labels without clipping Search.
  - **Apply to…** updates counts live as selection or filters change and disables zero-count targets with reasons.

#### UX-057 — Brush mode: bounded, escapable, mask visible
- **Sources:** `L-complex-state-02` (Styles application), `C-preview-06` (mask default and transport lock), `L-complex-state-04`
- **Pattern:** UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar))
- **Severity:** critical · **Effort:** M
- **Extends:** Plan 34 §B2 rules 4, 7 and 9, §B4 wireframe 2b, and Live GUI checklist item 5. Builds on [plan 65](65-ux-foundations-UI-NEXT.md) `UX-005` (shared mode bar).
- **Experience change:**
  - Mount the shared top-centre on-canvas mode bar (UXP-4, `UX-005`) whenever style-brush painting is active:
    - Content: `"Painting: Ethereal Brush · Paint · 5% — [Show Mask] [Done] (Esc)"`.
    - Stays visible in Expand Preview and Full Screen when the inspector (and its target-bar `Done`) is hidden; the info area ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) `UX-132`) mirrors it at top precedence; the `Mask` block footer reads `"Done, B or Esc stops painting."`
  - **Bounded lifetime:** Painting ends automatically on switching files and on leaving the Styles tab (strokes already commit one by one, so no work is lost).
  - **Conflict lock while painting:**
    - Clicking a Style Library tile does not commit or replace the stack; hover preview continues to work, and a click pulses the mode bar with `"Finish painting to change styles"`.
    - File-acting transport controls (`Enhance`, `AI Clean Up`, `Save Frame`) disable with reason `"Finish painting first — Done or Esc"`; disable `Play` too unless painting during playback is supported and verified.
  - **Delivered-crop context:** While brushing on a cropped file, draw the delivered crop outline over the source frame, dimming outside it, labelled with the ratio (e.g. `"9:16 crop"`).
  - **Visible mask feedback:**
    - Default `Mask overlay mode` to **Ruby** while painting, returning to the user's chosen overlay on `Done` (keeping `⇧⌥M`).
    - Show a `32×18` white-on-black matte thumbnail on each masked layer row and in the `Mask` header; clicking it selects the layer and shows the overlay.
    - Keep the stroke/coverage summary visible in the layer row and in the `Mask` header **even while painting**: `"Warm Brush · Brush · 3 strokes"` or `"Warm Brush · Brush · not painted yet"` (secondary colour when inert); smart masks show coverage (`"Subject · 38% of frame"`).
    - Flash each active stroke in the overlay colour while the pointer is down so subtle looks give immediate spatial feedback.
- **Code anchors:** `Sources/LuttyApp/WorkspaceStage.swift` / shared mode bar (`UX-005`); `Sources/LuttyApp/StylesPanel.swift` (`StylesEditingTargetHeader` `:688`, tile commit guard); `Sources/LuttyApp/StyleBrushToolBlock.swift` (footer note); `Sources/LuttyApp/StyleLayerControls.swift` (row thumbnail + summary); `Sources/LuttyApp/StyleLayerMaskRow.swift` (header summary, Ruby-while-painting default, smart-mask coverage); `Sources/LuttyApp/WorkspaceBrushes.swift` (auto-exit on file/tab change).
- **CLI, Automation and undo implications:** Individual strokes remain undoable one at a time and recorded by Automation; auto-ending brush mode commits/loses nothing. The mode bar, crop outline, mask overlay, live stroke flash and matte thumbnails are strictly view-only and must never enter export, Save Frame or recipe serialisation. CLI `mask` commands are unchanged.
- **Acceptance checks:**
  - Entering brush mode and hiding the inspector (Expand Preview or Full Screen) keeps the on-canvas mode bar with `Done (Esc)` visible and functional.
  - Switching files or tabs exits brush mode cleanly without losing committed strokes.
  - Clicking a Style Library tile while painting pulses the mode bar instead of replacing the stack.
  - Painting a subtle look defaults to Ruby overlay, flashes strokes on drag, updates the `32×18` mask thumbnail and stroke count live, and restores the prior overlay mode on `Done`.

#### UX-058 — One stack order, and a clear "sliders affect" target
- **Sources:** `L-complex-state-05`, `plan31-risks`
- **Pattern:** UXP-3 What's applied ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity:** major · **Effort:** M
- **Extends:** Plan 34 §B2 rules 2 and 10, §B4 wireframes 1b and 2a; coordinates with [plan 62](62-visual-nle-timeline-UI-NEXT.md) `UX-084` (O-8).
- **Experience change:**
  - **One order everywhere:** Keep the Style Layers list top-first, and order the timeline's lane-head style badges (`UX-084`) top-first to match, with small `1 / 2 / 3` order numerals in both places so stacking order is checkable at a glance.
  - **Content-based creation names:** Auto-name new layers by content at creation in `LuttyCore` — `Brush In a Style` creates `"Warm Brush"`, and `Move Adjustments to Brush…` names the layer after its largest change (e.g. `"Exposure Brush"`). Never rewrite names on existing/saved layers.
  - **Adjustment-layer summaries:** Show a secondary-type content summary on adjustment-layer rows (e.g. `"Exposure +0.4 · Contrast +30"`) instead of only `"100%"`.
  - **Whole-image vs target-slider separation:** Visually separate `Auto Adjust` and `Match to…` inside `Adjustments` into a leading `"Whole image"` group with a horizontal rule above the target's sliders (`Light`, `Colour`, `RGB`, `Detail`). The `Adjustments` header shows only its UXP-3 adjusted summary (`"2 adjusted"`), leaving the target name to the pinned target bar (`UX-049`) so it is never repeated.
  - **Consistent Library in-use pills:** Apply the existing pill style (currently shown on `Rich Contrast`) to every in-use Style Library tile: `"100% · Layer 2"` or `"Brush · Layer 1"`, replacing the lone 12 px brush glyph.
- **Code anchors:** `Sources/LuttyCore/StyleLayers.swift` (creation naming helper); `Sources/LuttyCore/Timeline/SingleClipNLEAdapter.swift` (top-first lane-head badge ordering, coordinated with `UX-084`); `Sources/LuttyApp/StyleLayerControls.swift` (order numerals, adjustment-layer content summary); `Sources/LuttyApp/StylesPanel.swift` (`Adjustments` whole-image divider); `Sources/LuttyApp/StyleTile.swift` (unified in-use pill).
- **CLI, Automation and undo implications:** Auto-naming lives in `LuttyCore` so CLI-created layers receive identical default names and Automation records them consistently. Badge ordering and row/tile summaries are derived view state with no schema change.
- **Acceptance checks:**
  - A 3-layer stack shows `1`, `2`, `3` top-first in `Style Layers` and in the exact same order in the timeline lane-head style badges.
  - Creating an adjustment brush from an Exposure tweak names it `"Exposure Brush"` in both app and CLI; saved recipes keep their stored layer names untouched.
  - Every in-use tile in `Style Library` displays a readable pill (`100% · Layer N` or `Brush · Layer N`).

#### UX-212 — Say why individual people can't be picked
- **Sources:** `plan10-risks` (Vision's 4-person instance limit)
- **Pattern:** UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** minor · **Effort:** S
- **Extends:** Plan 10 §Risks; Plan 34 §B4 wireframe 3a.
- **Experience change:**
  - When a `Person` smart mask detects more than four people (Vision's combined-matte fallback where person chips cannot be shown), render an inline caption in place of the chip strip: `"More than 4 people — masking everyone. Use Click to pick one person."` with a **Use Click** button that switches the mask kind to `Click` on the current frame (or reveals the inline model-download card if SAM 2.1 is unavailable).
  - When exactly one person is detected, show status detail `"1 person"` and omit the chip strip.
  - On video, when the detected person count changes within a tracked shot, display `"People count changes in this shot — chips use the first frame"`.
  - Set the `Mask` header summary (UXP-3) to `"Person · all (crowd)"` in the >4-person state.
- **Code anchors:** `Sources/LuttyApp/StyleLayerMaskRow.swift` (`personChips` at `:78`, `:138`, `:815-830`); `Sources/LuttyApp/WorkspaceSmartMasks.swift`.
- **CLI, Automation and undo implications:** **Use Click** calls the existing undoable mask-kind transition, recorded by Automation and reachable via `mask set --kind click`. No new CLI surface.
- **Acceptance checks:**
  - On a portrait with 5+ people, `Mask` shows the crowd caption, header summary `"Person · all (crowd)"`, and **Use Click** button; clicking it switches cleanly to `Click` (or opens the inline model card if unbundled) as one undoable step.

#### UX-213 — Shot Match reference picking: scrub to choose, warn about unusable frames, flag a shared Look
- **Sources:** `plan31-risks` (near-black reference frame), `plan31-followups` (library picker hover-scrubbing, inline near-black warning), `plan31-deferred` (Imaging #14 shared-Look warning; Imaging #6.6 Skin-Aware non-blocking re-solve)
- **Pattern:** UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) / UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity:** major · **Effort:** M
- **Extends:** Plan 31 §Risks & Status; coordinates directly with `UX-052` and `UX-280`.
- **Experience change:**
  - **Hover-scrub reference videos:** In `MatchReferencePickerPopover`, moving the pointer horizontally across a library video tile scrubs its poster frame live; clicking locks the displayed frame, captioned beneath the tile as `"Lavender · 0:03.1"` (or `"Frame at 0:12.4"`). Video references default to the playhead, or to a non-black frame at 25% when the playhead frame is unusable.
  - **Unusable-frame warning before commit:** If the chosen reference frame is near-black, heavily clipped or flat, show an inline warning caption under the thumbnail: `"This frame is nearly black — scrub to a representative frame"` (or `"This frame is very dark, so the match may be weak. Pick another frame or Import Still Reference…"` per `UX-280`).
  - **Shared-Style warning (never auto-switch):** When `Include Reference Grade` is on and both target and reference already share the same creative Style, show an inline warning: `"Both use Warm Film — matching to the source avoids applying it twice"` with a one-click **Match Source Instead** / **Switch to Source Only** action. Never flip modes silently.
  - **Non-blocking Skin-Aware re-solve:** Toggling `Skin-Aware` re-solves off the main actor from cached statistics while showing a small `"Updating match…"` busy indicator on the Shot Match card header; sliders remain interactive and never stall.
- **Code anchors:** `Sources/LuttyApp/ShotMatchControls.swift` (`MatchReferencePickerPopover` at `:204`, `ShotMatchStatusNotes` at `:151`); `Sources/LuttyApp/WorkspaceShotMatch.swift` (or Shot Match workspace extension); `Sources/LuttyCore/ShotMatch/` (warning predicate + cached stats re-solve).
- **CLI, Automation and undo implications:** Reference selection and toggling Graded/Source stay existing undoable `.match` edits recorded by Automation. Warnings are read-only and surfaced in `grade match apply` JSON output (`warnings` array, also exposed on `--dry-run` per `UX-280`).
- **Acceptance checks:**
  - Hovering a library video tile in `MatchReferencePickerPopover` scrubs frames smoothly; clicking commits that exact timestamp.
  - Picking a black/clipped frame or a reference sharing the target's Style shows the respective inline warning before commit, and clicking the action switches to Source Only in one step.
  - Toggling `Skin-Aware` updates asynchronously without freezing the inspector.

#### UX-280 — Match to…: warn about weak references, scrub to choose, defaults in Settings
- **Sources:** `OPEN_ISSUES#workstream-b-shot-matching-plan-31` (`Settings › Tools` Shot Match defaults, inline near-black warning, library picker hover-scrubbing, Imaging #14 shared-Look warning, Imaging #6.6 Skin-Aware non-blocking re-solve)
- **Pattern:** UXP-9 Explain the unavailable ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) / UXP-13 Preview truth ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth))
- **Severity:** minor · **Effort:** M
- **Extends:** Plan 31 (`31-shot-matching-NEXT.md:3,114`), `UX-052`, `UX-213`; coordinates with [plan 96](96-settings-and-configuration-pass-UI-NEXT.md) `UX-120`.
- **Experience change:**
  - Shares the `MatchReferencePickerPopover` and Shot Match card improvements specified in `UX-213` (inline weak-frame warning, inline shared-Style warning with **Switch to Source Only** and no silent mode flip, hover-scrubbing library video tiles labelled `"Frame at 0:12.4"`, and background `Skin-Aware` re-solve with `"Updating match…"` card state).
  - **CLI `--dry-run` warnings:** Feed the shared `LuttyCore` warning predicate directly into `lutty-cli grade match apply --dry-run` as a deterministic `warnings` array.
  - **Settings › Editing › Shot Match defaults:** Add a `Shot Match` disclosure under `Settings › Editing` (not the non-existent `Settings › Tools` mentioned in Plan 31; aligns with `UX-120` in [plan 96](96-settings-and-configuration-pass-UI-NEXT.md)) backed by two `SettingsRegistry` descriptors (`affectsRendering: false`):
    1. **Default mode:** `Include Reference Grade | Source Only` (`editing.shotMatch.defaultMode`).
    2. **Turn on Skin-Aware when faces are found:** toggle, default `On` (`editing.shotMatch.skinAwareWhenFacesFound`).
- **Code anchors:** `Sources/LuttyCore/Settings/SettingsRegistry.swift` (`.editing` descriptors); `Sources/LuttyApp/LuttySettings.swift`; `Sources/LuttyApp/LuttySettingsPanel.swift` (`editingSection` beside `settings.editing.brushes` at `:858`); `Sources/LuttyApp/LuttySectionRegistry.swift` (add `settings.editing.shotMatch`); `Sources/LuttyApp/ShotMatchControls.swift`; `Sources/LuttyCLI/` (`grade match apply --dry-run`).
- **CLI, Automation and undo implications:** The match edit remains one undoable Styles history entry recorded by Automation. The two new defaults are registry-backed preferences outside edit history, reachable via `lutty-cli settings get/set/reset`, and covered by `SettingsRegistryTests`. CLI `grade match apply --dry-run` gains `warnings`.
- **Acceptance checks:**
  - `Settings › Editing › Shot Match` exposes both defaults, persists overrides, searches under `"match"` / `"skin"`, and round-trips through `lutty-cli settings get/set/reset`.
  - `lutty-cli grade match apply --dry-run` emits matching `warnings` for near-black and shared-Style references.
  - New matches honour the configured default mode and Skin-Aware preference without changing existing saved matches.

---

### Stages and dependencies (UX overhaul)

Depends on **[plan 65](65-ux-foundations-UI-NEXT.md)** first (stages 1 glossary/tooltips, 3 summary generator, 4 mode bar, 5 scope/disabled reasons, 6 reset grammar, 7 menu/icon/gesture contracts, 8 starting section) and **[plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)** (info area mode/applied slots). Coordinates with **[plan 62](62-visual-nle-timeline-UI-NEXT.md)** (`UX-084` lane-head stack order) and **[plan 96](96-settings-and-configuration-pass-UI-NEXT.md)** (`UX-120` Settings › Editing layout).

1. **Slice 5 — Quick wins (copy, resets, labels, crowd fallback):** `UX-054`, `UX-056`, `UX-212`. Small, low-risk sweeps; needs only Plan 65 stage 1 (glossary/tooltips) and stage 5/6 helpers.
2. **Slice 6 — Task order, Source/Recipes split, and target bar:** `UX-047`, `UX-049`, `UX-050`, `UX-055`. Reorders Styles to open on `Style Library`, splits `Source` and `Recipes`, adds the log/HDR mismatch banner, turns the target pill into a conditional menu, and tiers `Light`/`Colour` open with `RGB`/`Detail` closed. Needs Plan 65 stages 3 and 8.
3. **Slice 7 — Tile previews, tile verb bar, Auto Adjust & overflow cleanup:** `UX-048`, `UX-051`, `UX-052`, `UX-053`. Switches Library tiles to the user's current picture (O-13), adds hover verb bars and replace-stack undo notice, separates `Method: Subtle` from `Run Auto Adjust On`, and promotes `Save as Custom Style…` out of `⋯`. Needs Plan 65 stages 1, 5, 6 and 7.
4. **Slice 8 — Bounded brush mode, visible masks & unified stack order:** `UX-057`, `UX-058`. Wires the shared on-canvas mode bar (`UX-005`), auto-exits brush on file/tab switch, defaults Ruby overlay while painting, adds `32×18` mask thumbnails, enforces top-first order with `1/2/3` numerals (sync with `UX-084`), and auto-names new layers in `LuttyCore`. Needs Plan 65 stages 3 and 4, Plan 58, and coordinates with Plan 62 `UX-084`.
5. **Slice 9 — Shot Match UX & Settings defaults:** `UX-213`, `UX-280`. Adds hover-scrubbing, weak/shared-Style warnings (UI + CLI `--dry-run`), non-blocking Skin-Aware re-solve, and `Settings › Editing › Shot Match`. Coordinates with Plan 96.

---

### Invariants (UX overhaul)

- **Look and feel unchanged:** Dark theme, typography, inspector width (`340–378 pt`), and existing `LuttyDisclosure` / `LuttyInlineSliderRow` / `LuttySegments` idioms remain intact.
- **Preview == export pixels:** Style Library picture tiles, hover previews and Shot Match re-solves reuse the shared grade renderer; mode bars, Ruby/Outline/Alpha mask overlays, crop outlines while brushing, hover verb bars and `32×18` mask thumbnails never render into Save Frame or export.
- **Stable identifiers:** `styles.library`, `styles.controls`, `styles.layers`, `styleLayers.settings`, `styles.mask`, `styles.source`, `lutty.styles.targetHeader`, `ShortcutAction` cases, CLI command names and Automation step names remain unchanged; retired display terms (`Style Controls`, `Source Auto`, `Make This My Auto`, `Input Style`, `Filtered Media`) remain Command Palette search synonyms.
- **Every committed edit stays undoable, Automation-recorded and CLI-reachable.** Preferences (`Tile Preview`, `editing.styleAuto.method`, `editing.brush.*`, `editing.shotMatch.*`) stay outside edit history and Automation.

---

### Verification (UX overhaul)

#### Headless tests
- `Scripts/test_section_inventory.py` updated to verify one starting section per tab (`styles.library` on Styles) plus `styles.recipes` and `settings.editing.shotMatch`.
- `SettingsRegistryTests` updated for the two new `editing.shotMatch.*` descriptors (`affectsRendering == false`, search terms, slider/enum specs, saved-render invariance).
- Unit tests in `LuttyCoreTests` for:
  - content-based default layer naming (`UX-058`),
  - Shot Match weak-frame and shared-Style warning predicates (`UX-213`/`UX-280`),
  - disabled-reason single-predicate helpers (`UX-053`),
  - export-exclusion test confirming mode bar, mask overlay and crop outline never enter rendered export frames (`UX-057`).
- `Scripts/test_cli.py`: `settings`, `cli_parity`, `grade match apply --dry-run` warnings, and style-layer naming parity.

#### UI capture tour (`Scripts/ui-capture/lutty_ui.py`)
Compare before (`tour-0.10.0`) and after captures for:
- Existing states: `video-looks`, `video-looks--expanded-p1/p2/p3`, `photo-looks`, `photo-looks--expanded-p1/p2/p3`, `complex-video-styles-layers`, `complex-video-styles-brush-style-layer`, `complex-video-styles-brush-painted`, `complex-video-expanded-preview`, `complex-photo-styles-layers`, `complex-photo-styles-brush-painted`.
- New states required from Appendix 8.3:
  - hidden/bypassed layer (eye off) and smart-mask layer under load;
  - brush painting with Erase, Invert, Ruby/Outline/Alpha overlays, painting over an already-applied 9:16 crop, and brush mode in Full Screen Preview;
  - S-Log3 / Apple Log clip showing the Source mismatch banner and Conversion / Base Contrast pickers;
  - RAW still under `Lutty (scene light)`;
  - post-Auto Adjust summary line, measurement notes, `+ my tweaks` badge, and Remember My Tweaks review sheet;
  - Shot Match reference picker (with hover-scrub timestamp, near-black warning, shared-Style warning), Shot Match card, and compare/wipe (`⌥V`);
  - Shot scope (`Shot 3 offsets`) and Auto Adjust disabled reason;
  - rendered complex menus (layer-row `⋯` with 3 layers, `Adjustments ⋯` dirty, tile right-click, `Apply to…` with counts) and narrow-window (`820×570`) truncation checks.

#### Live GUI checklist (owner hands-on, including Appendix 8.4 checks carried by Plan 34)
1. **First-run & task order (`UX-047`, `UX-055`):** Fresh launch and Reset UI open `Style Library` first with `Original` ticked and the two-sentence hint above the grid; `Adjustments` opens with `Light` and `Colour` expanded and `RGB`/`Detail` collapsed; `Source` and `Recipes` are split.
2. **Library tiles & verb bar (`UX-048`, `UX-051`, `UX-056`):** Tiles render the current picture/poster; `Tile Preview` switches cleanly to `Sample Scene`; playback pauses tile re-renders without flicker; hover shows the verb bar and `Add as Layer` / `Brush In` without breaking `editing.stylePreviewDelay`; single-clicking a tile over a 2+ layer stack shows `"Replaced N layers — Undo"`; **Import…** and **Apply to…** show labels and live counts at 340 and 378 pt.
3. **Target bar, Source banner & Auto Adjust (`UX-049`, `UX-050`, `UX-052`, `UX-053`, `UX-054`):** Target bar hides at Level 0, appears with layers/shots, and switches targets via its menu; S-Log3 clip decoded as Display raises the top banner and **Fix in Source** focuses `Input Profile`; `Method: Subtle` radio menu and `Run Auto Adjust On` chevron stay separate; `Save as Custom Style…` appears at the foot of `Adjustments` when dirty; `Style Library` uses text `Clear Search & Collection` and RGB has no duplicate reset.
4. **Brush mode & visible masks (`UX-057`, `UX-058`):** Painting raises the on-canvas mode bar in normal, Expand Preview and Full Screen; `Done`, `B` and `Esc` exit; switching files or tabs ends painting safely; tile clicks pulse the bar while painting; Ruby overlay defaults on while painting and restores prior choice on `Done`; `32×18` matte thumbnail and stroke count stay live; 9:16 crop outline draws over source while brushing; `1/2/3` stack order matches the timeline lane-head badges.
5. **Plan 34 Slices 1–4 carryover checks (Appendix 8.4):**
   - `Settings › Editing › Brushes` 5% / 75% / 20%, Restore, search `"brush"`, live rebasing while painting.
   - Inspector at 340 and 378 pt (`1280×820` and `820×570`): pinned target header stays visible while scrolling, no label truncation, 20-character layer name middle-truncates, ~160 pt slider travel.
   - `Invert` and `Overlay` sit in the same position under `Mask` for every mask type; disclosure indentation in Layer, Mask and Adjustments; stepped slider ticks.
   - `[` / `]` sizes the style brush on stills and video; `Delete` removes a layer; `Paint | Erase` polarity notes on normal, inverse and smart masks; `Undo Stroke`, `Fill` and `Clear` undo cleanly with `⌘Z`.
   - VoiceOver reads `"Editing target: …"`, row actions, `⋯` and `Add` menus, `Paint | Erase`, Tonal RGB announcements and arrow/Home/End stepping, `⌘K` into collapsed groups, and `Vignette` switching to Whole Image.
6. **Plan 33 carryover checks (Appendix 8.4):** `Move Adjustments to Brush…`, `Save as Custom Style…`, `Rename…` sheets, Delete, snapshot independence, single-step `⌘Z`; Personal Auto live Styles interactions and style hover preview after `.cube` reload without chrome flicker.
7. **Plan 10 & Plan 11 carryover checks (Appendix 8.4 + `UX-212`):**
   - Mask picker, badge, status, Invert, Overlay and person chips fit 378 pt; Ruby/Outline/Alpha overlays never appear in Compare or Export preview; Undo/Redo of mask choices, Invert, chips, coalesced Feather/Expand, and Retry after simulated failure.
   - Multi-person chips on a group portrait and >4-person crowd fallback (`"Person · all (crowd)"` + **Use Click**).
   - `SmartMaskOverlay` pin/box alignment across crop, straighten, perspective, flip, rotate, zoom and Retina; first-use SAM download card vs bundled instant start; `Use Quick Subject` fallback; iPhone Portrait HEIC `"From camera"` badge and Hair/Skin/Sky mattes; Fine Edges and Refine with Brush; video tracking progress, Jobs cancel, coverage-bar click-to-seek and cut banner.
   - Depth mask Near–Far dual slider and Pick Depth in `Styles › Mask`.
8. **Plan 31 Shot Match carryover checks (Appendix 8.4 + `UX-213` / `UX-280`):**
   - Match card and picker at 304 pt, multi-shot list, hover-scrubbing library tiles, near-black and shared-Style warnings with **Switch to Source Only**, disabled `Frame at Playhead` on a gap, `Import Still` dismissing popover, non-blocking `Skin-Aware` re-solve, `Settings › Editing › Shot Match` defaults, `⌥V` Reference view (HDR/EDR, narrow stage <560 pt, wipe handle hover/keyboard, Graded ↔ Source atomicity, suppression in Compare/Export/Text/Multi/Crop/Retouch/Brush, Escape priority).
9. **Stacked brushing evidence:** Capture on-screen verification for stacked brushing, row menus and slider gestures (closing the black-capture gap in `OPEN_ISSUES.md`).
