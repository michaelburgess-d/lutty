# Brush, Layers, Masks & Adjustments UI Overhaul and Default Brush Settings

> **Status (`-NEXT`):** Slices 1–3 (`StyleBrushDefaults` `5%` size / `75%` hardness / `20%` feather in `Settings › Editing › Brushes`, chrome deduplication, single-row Target bar, compact Layer list, promoted `Layer` and `Mask` sections, fixed `Invert` + `Overlay` row, single-column `Size` / `Hardness` / `Feather` `StyleBrushToolBlock`, retitled `Adjustments` (`styles.controls`) + `⋯` actions) and Slice 4 style-brush `[` / `]` + Escape/Delete shortcut routing are implemented, `xhigh`-reviewed (all findings resolved), and verified headlessly on `ws3/d-brush-layers-ui`. Slice 4 Retouch row-geometry alignment & optional `editing.retouch.*` defaults remain deferred (outside `ws3/d-brush-layers-ui` file ownership), and live GUI checks remain open in [Open issues](../OPEN_ISSUES.md#workstream-3d-brush-layers-masks--adjustments-ui-overhaul--default-brush-settings-plan-34).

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
- **Section registry:** every `LuttyDisclosure` id is in `LuttySectionRegistry`, uses the `styles.` / `styleLayers.` / `settings.editing.` prefixes, and never sets `defaultExpanded: true`. `Scripts/test_section_inventory.py` passes.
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
