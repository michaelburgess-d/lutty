# Plan 105 · Unified Styles Core: Hybrid Local Masks, Multi-LUT Base Stack, Brush Presets & Tab Policy

> **Status:** Approved by owner (7 Dec 2026) — Ready for implementation (Wave 1).
> **Scope:** `LuttyCore`, `LuttyCLI`, `Tests/LuttyCoreTests`, `Tests/LuttyCLITests`, `Tests/Resources/cli-parity.json`.
> **Depends on:** Plans 10, 14, 15, 33, 34, 102, 104.
> **Followed by:** Plans 106 (Styles shell & Canvas HUD), 107 (`Look` inspector overhaul), 108 (`TouchUp` & `Frame` panels).

---

## 1. Goal & Motivation

Lutty's existing `StyleLayerDecision` model forces an artificial binary split between **Style layers** (LUT + Texture) and **Adjustment layers** (`PictureAdjustments`, throwing on `isHybrid`), and `StyleTileSelection.only` wipes every masked layer in the stack whenever the user clicks a whole-frame palette tile. Meanwhile, everyday tonal brushes (`Dodge`, `Burn`, `Sponge`, `Clarity`, `Sharpen`, `Blur`) live inside `Picture › Retouch` as baked pixel strokes instead of editable local masks.

This plan establishes the clean, backwards-compatible core foundation required by the Styles/Masks/TouchUp/Frame UX overhaul:

1. **Hybrid Local Masks (`StyleLayerDecision`):** Any masked layer (`brush`, `inverseBrush`, `smart`) or whole-frame layer may carry **Adjustments + Creative Style + Texture simultaneously** under a single unified `Strength` slider (`0...1`), with identical pixels in preview and export.
2. **Non-Destructive Whole-Frame Multi-LUT Stacking vs. Local Masks:** Clicking a Styles Palette tile in Whole Picture (`StyleTileSelection.only`) or `Original` replaces/clears **only whole-frame base layers (`mask == .whole`)** and **never deletes Local Masks (`mask != .whole`)**. Stacking additional LUTs (`StyleTileSelection.toggle` / explicit stack helpers) inserts whole-frame LUTs in the base-look band below Local Masks so stacked base LUTs compose cleanly underneath local masked edits.
3. **Migrated Local Mask Brush Presets (`LocalMaskBrushPreset`):** First-class preset definitions for `Dodge`, `Burn`, `Sponge (+Sat)`, `Sponge (-Sat)`, `Clarity`, `Sharpen`, and `Soften` that create real, editable Local Mask brush layers (`StyleLayerDecision`) with curated `PictureAdjustments` and default brush geometry — while preserving **100% backward compatibility** for all legacy saved `RetouchOperation` strokes in preview, export, recipes, workflows, and CLI.
4. **Unified `Styles` Tab Policy (`Look | TouchUp | Frame`):** Update `ProjectTabPolicy` and `WorkspaceSurface` so `Styles` is a single rail tab grouping `Look`, `TouchUp`, and `Frame` (while preserving `ProjectTab.picture` Codable compatibility and `"looks"` / `"picture"` / `"touchup"` page resolution).
5. **Full CLI & Automation Parity:** Expose hybrid layer editing and brush presets through `lutty-cli` while keeping every existing CLI command, recipe schema, and `cli-parity.json` check green.

---

## 2. Detailed Specification

### 2.1 Hybrid Local Masks (`Sources/LuttyCore/StyleLayers.swift`)

- **Lift the `isHybrid` rejection:**
  - Keep `public var isHybrid: Bool { adjustments != nil && (styleKey != nil || texture != nil) }` as an inspection property.
  - In `StyleLayerDecision.validateAdjustmentLayer()`, **remove** `guard !isHybrid else { throw ... }`.
  - Retain all safety invariants on `adjustments`:
    - `adjustments.hasValidBounds`
    - `adjustments.vignette == 0` (vignette always runs on the whole cropped frame)
    - `!adjustments.hasDepthEffects` (depth effects run in scene light on the whole frame)
  - Update `hasActiveContent`: `styleKey != nil || hasEffectiveAdjustments || isAdjustmentLayer || texture != nil` (preserve `isAdjustmentLayer` so newly created neutral brush layers still count as editable active layers).
- **Render pipeline (`GradeEngine.applyStyleLayers` & `sceneBloom`):**
  - Replace the mutually exclusive `enum LayerEffect { case adjustments(...); case style(...) }` with a unified per-layer evaluation struct holding optional `adjustments: PictureAdjustments?` (non-identity, `withoutVignette`), optional `style: Cube?`, and optional `texture: StyleTexture?`.
  - A layer is active if `layer.enabled`, `strength > 0`, and at least one of `(effectiveAdjustments != nil, resolvedStyle != nil, texture?.isActive == true)` is present.
  - **Exact evaluation order within a single layer:**
    1. **Style-only (no effective adjustments):** preserve the exact existing code path (`style.apply(to: base, strength: entry.strength)` + texture bloom/grain + `maskedBlend(..., 1.0)`) so existing LUT-only rendering stays bit-identical.
    2. **Adjustments-only (no style/texture):** preserve the exact existing code path (`adjustPicture(base, with: local, includeVignette: false)` + `maskedBlend(..., entry.strength)` or whole-frame `StyleKernels.blend`).
    3. **Hybrid (effective adjustments AND style and/or texture):**
       - Start from `base`.
       - Apply `working = adjustPicture(base, with: local, includeVignette: false)`.
       - If `let style`, apply `working = style.apply(to: working, strength: 1.0)`.
       - If `let texture`:
         - If `!bloomsFromSceneLight`, apply `working = texture.applyBloom(to: working, strength: 1.0, referenceBounds: cropBounds)`.
         - Accumulate `grain` scaled by `StyleTexture.unit(texture.grain) * entry.strength` (and masked by `mask` if present).
       - Blend `base` → `working`:
         - If `let mask`: `StyleKernels.apply(Self.maskedBlendKernel, to: base, arguments: [working, mask, entry.strength])`.
         - Else if `entry.strength >= 1`: `working`.
         - Else: `StyleKernels.apply(StyleKernels.blend, to: base, arguments: [working, entry.strength])`.
  - **Complementary inverted smart-mask pairs (`areComplementarySmartPair`):**
    - Both paired layers evaluate their full unified effect (adjustments + style + texture) against the same pre-pair `image` before `maskedBlendKernel` composites `mask1 * out1 + (1 - mask1) * out2`.
    - For a hybrid layer inside a complementary pair, `evaluateEffect` returns the strength-blended `out` (blending `base` → full hybrid output by `entry.strength`), ensuring zero seam bleed and identical strength scaling.
  - **`sceneBloom`:** Ensure scene-light bloom evaluates on any enabled layer with `texture != nil && strength > 0` regardless of whether `adjustments != nil`.
  - **Preview / Export parity:** Both `GradeEngine.renderPicture` (preview) and `ProductionExport` / `StillExport` call `applyStyleLayers` and `sceneBloom`, guaranteeing identical pixels.

### 2.2 Non-Destructive Base Looks vs. Local Masks (`StyleLayers.swift` & `StyleStackEditing.swift`)

- Add clear semantic classification properties on `StyleLayerDecision`:
  - `public var isLocalMask: Bool { mask != .whole }`
  - `public var isWholeFrameLook: Bool { mask == .whole }`
- **Fix `StyleTileSelection.apply(key:name:to:)`:**
  - `.only`:
    - When `key == nil` (`Original`): remove ONLY whole-frame base layers (`layers.removeAll { $0.mask == .whole }`), leaving all Local Masks (`mask != .whole`) untouched! Return `nil`.
    - When `key != nil`: preserve all Local Masks (`let localMasks = layers.filter { $0.mask != .whole }`). Reuse existing whole-frame layer for `key` if present (preserving its `strength`/`texture`/`adjustments` and setting `enabled = true`), else create `StyleLayerDecision(name: name, styleKey: key)`. Write `layers = [chosen] + localMasks` so base looks stay at the bottom of the render pipeline beneath Local Masks!
  - `.toggle`:
    - If `key == nil`: no-op, return `nil`.
    - If a whole-frame layer (`mask == .whole`) with `styleKey == key` already exists: toggle `enabled` and return its `id`.
    - Otherwise, create `StyleLayerDecision(name: name, styleKey: key)` and **insert it at the end of the whole-frame base block** (immediately before the first `mask != .whole` layer, or appended if there are no local masks). Return its `id`.
- **Additional explicit stack helpers on `StyleStackEditing`:**
  - `public static func baseLookLayers(in layers: [StyleLayerDecision]) -> [StyleLayerDecision]` (`layers.filter { $0.mask == .whole }`)
  - `public static func localMaskLayers(in layers: [StyleLayerDecision]) -> [StyleLayerDecision]` (`layers.filter { $0.mask != .whole }`)
  - `public static func stackBaseLook(key: String, name: String, strength: Double = 1.0, in layers: inout [StyleLayerDecision]) -> UUID`: explicitly adds (or re-enables if already present whole-frame) a whole-frame LUT in the base-look band below Local Masks.
  - **Update `StyleStackEditing.assign(key:name:toLayer:in:)` & `audition(...)`:**
    - Remove the `!layers[index].isAdjustmentLayer` block! A Local Mask layer that already has `adjustments` can now receive a creative `styleKey` (turning it cleanly into a hybrid layer), and hovering a Styles Palette tile while drilled into ANY Local Mask auditions that style inside the mask (preserving the mask's existing adjustments!).
    - Add `public static func clearStyle(onLayer id: UUID, in layers: inout [StyleLayerDecision]) -> Bool`: sets `styleKey = nil` and `texture = nil` on a masked layer while preserving its mask, strokes, smartMask, brushTrack, and adjustments!
    - Update `StyleStackEditing.summary(_:)` so hybrid layers describe themselves cleanly (e.g. `"80%, Style + Adjustments, Subject"` instead of hiding style or adjustments).

### 2.3 Migrated Local Mask Brush Presets (`Sources/LuttyCore/LocalMaskBrushPresets.swift`)

Create a new file `Sources/LuttyCore/LocalMaskBrushPresets.swift`:

- `public enum LocalMaskBrushPreset: String, CaseIterable, Codable, Identifiable, Sendable`:
  - `dodge` — `"Dodge"` — lifts local exposure & shadows (`exposure: +0.65`, `shadows: +0.20`), soft brush (`size: 0.06`, `feather: 0.55`, `hardness: 0.30`).
  - `burn` — `"Burn"` — deepens local exposure & highlights (`exposure: -0.65`, `highlights: -0.20`), soft brush (`size: 0.06`, `feather: 0.55`, `hardness: 0.30`).
  - `spongeSaturate` — `"Sponge +"` (accessibility `"Sponge Saturate"`) — boosts local saturation & vibrance (`saturation: +0.35`, `vibrance: +0.20`), soft brush (`size: 0.06`, `feather: 0.50`, `hardness: 0.35`).
  - `spongeDesaturate` — `"Sponge −"` (accessibility `"Sponge Desaturate"`) — reduces local saturation (`saturation: -0.45`), soft brush (`size: 0.06`, `feather: 0.50`, `hardness: 0.35`).
  - `clarity` — `"Clarity"` — local micro-contrast (`definition: +0.45`, `contrast: +0.10`), medium brush (`size: 0.05`, `feather: 0.40`, `hardness: 0.50`).
  - `sharpen` — `"Sharpen"` — crisp local detail (`sharpness: +0.55`, `definition: +0.15`), fine brush (`size: 0.04`, `feather: 0.35`, `hardness: 0.60`).
  - `soften` — `"Soften"` — gentle local softening (`definition: -0.35`, `noiseReduction: +0.35`), soft brush (`size: 0.06`, `feather: 0.60`, `hardness: 0.25`).
- Properties on `LocalMaskBrushPreset`:
  - `title: String`, `accessibilityTitle: String`, `detail: String` (en-GB!), `systemImage: String`
  - `adjustments: PictureAdjustments` (always `.withoutVignette`, validated within bounds)
  - `defaultBrushSize: Double`, `defaultBrushFeather: Double`, `defaultBrushHardness: Double`
  - `public func makeLayer(id: UUID = UUID(), existingLayers: [StyleLayerDecision] = [], mask: StyleMaskMode = .brush, strength: Double = 1.0) -> StyleLayerDecision`: uses `StyleStackEditing.uniqueLayerName(base: "\(title) Mask", in: existingLayers)` (or `title`) and returns a ready-to-paint `StyleLayerDecision`.
- **Backward Compatibility Guarantee:**
  - Do NOT remove or break any `RetouchToolKind` case (`dodge`, `burn`, `sponge`, `clarity`, `sharpen`, `blur`) in `Sources/LuttyCore/Retouch.swift` or `RetouchEngine`. All existing saved files, recipes, and CLI retouch commands continue to decode and render identically.
  - Add helper `RetouchToolKind.isMigratedTonalBrush: Bool` returning `true` for `.dodge`, `.burn`, `.sponge`, `.clarity`, `.sharpen`, `.blur` (so Plan 108's TouchUp UI can neatly group any legacy saved tonal strokes into a `"Legacy Tonal Strokes"` group without showing those tools in the primary TouchUp palette).

### 2.4 Unified `Styles` Tab Policy (`ProjectTabPolicy.swift` & `WorkspaceSurface.swift`)

- **`Sources/LuttyCore/Project/ProjectTabPolicy.swift`:**
  - Keep `ProjectTab.picture` in the enum for 100% `.luttyproj` Codable compatibility!
  - Set `ProjectTab.picture.railPageName` to `"looks"` (sharing the single `"Styles"` rail tab with `.styles`).
  - Update `ProjectTab.picture.displayTitle` to `"Frame"` (or keep `"Picture"`? Check tests & Hub UI: since `visibleTabsSummary` now lists only `"Styles"` for the merged rail tab, keeping `ProjectTab.styles.displayTitle == "Styles"` and updating `ProjectTab.picture.displayTitle` to `"Frame"` matches the masthead!).
  - Update `visibleRailPages` order array:
    `["media", "looks", "audio", "text", "record", "unify", "batch", "export", "settings", "help"]` (10 rail tabs — `"picture"` merged under `"looks"`!).
  - Update `isPageAllowed(_ automationName: String)`:
    - `"looks"`, `"touchup"`, `"picture"` are all allowed whenever `isVisible(.styles) || isVisible(.picture)`.
  - Update `visibleTabsSummary`:
    - Omit `.picture` from the top-level rail summary loop (since `.styles` represents the whole `Styles` rail tab `Look | TouchUp | Frame`), producing e.g. `"Media · Styles · Audio · Text · Batch · Export"`.
- **`Sources/LuttyCore/WorkspaceSurface.swift`:**
  - Add `"touchup"` to `WorkspaceSurface.stagePages`:
    `["media", "looks", "touchup", "picture", "audio", "text", "export"]`
  - Verify `WorkspaceSurface(page: "touchup") == .stage`, `keepsPlayback(for: "touchup") == true`, `historyDocument(page: "touchup") == .edits`.
- **`Sources/LuttyCore/PaletteDestination.swift` & `Shortcuts.swift`:**
  - Ensure `PaletteDestination.retouch.pageName` returns `"touchup"` (and any depth destination returns `"touchup"`), while `cropPresets`, `autoFrame`, `cropScale`, `straighten`, `safeZoneGuide`, `perspective`, `lensCorrection`, `stabilisation` keep `"picture"` (which now routes to `Styles › Frame`).
  - Keep `ShortcutAction.pictureTab` raw value intact for saved user shortcut profiles; update its display title to `"Go to Styles › Frame"` (or `"Go to Frame"`) and add `PaletteIndex` search keywords (`["picture", "framing", "crop", "touchup", "retouch"]`) so searching old names still works!

### 2.5 CLI & Recipe Parity (`Sources/LuttyCLI/` & `PortableEditRecipe.swift` / `AutomationWorkflow.swift`)

- Audit `EditRecipe.swift`, `StyleLayerCommands.swift`, `MaskCommands.swift`, `PortableEditRecipe.swift`, `AutomationWorkflow.swift`, and `Contract.swift`:
  - `style layers set` must permit setting `styleKey` / `texture` on a layer that already has `adjustments`, and setting `adjustments` on a layer that already has `styleKey` / `texture` (hybrid!).
  - Add `--preset <id>` option to `style layers add-adjustment` (or a subcommand `style layers add-preset <preset>` — check `Contract.swift` & `cli-parity.json`!) accepting any `LocalMaskBrushPreset.rawValue` (`dodge`, `burn`, `spongeSaturate`, `spongeDesaturate`, `clarity`, `sharpen`, `soften`).
  - Verify `PortableEditRecipe` round-trips hybrid `StyleLayerDecision` cleanly (both `styleKey`/`texture` and `adjustments` encode/decode together — already `Codable` properties on `StyleLayerDecision`, just verify validation doesn't block hybrid!).
  - Verify `AutomationWorkflow` round-trips hybrid layers cleanly.

---

## 3. Verification & Tests

- Update/add focused tests in `Tests/LuttyCoreTests/`:
  - `AdjustmentBrushTests.swift`: update the old `isHybrid` rejection test to verify hybrid layers **pass** `validateAdjustmentLayer()`, render **both** adjustments AND style/texture identically through `applyStyleLayers` (whole-frame, brush mask, smart mask, complementary inverted smart-mask pair, and `sceneBloom`), and scale cleanly with `strength`.
  - `StyleTileSelectionTests.swift`: verify `.only` replaces only whole-frame base looks and **preserves all Local Masks** (`brush`, `inverseBrush`, `smart`); verify `Original` (`key: nil`) clears only base looks and preserves Local Masks; verify `.toggle` / `stackBaseLook` stacks multiple base LUTs below Local Masks.
  - `LocalMaskBrushPresetsTests.swift` (new): verify all 7 presets validate cleanly, carry non-identity adjustments without vignette/depth, produce unique layer names, and render non-trivial pixels when painted on a 64×36 test image.
  - `ProjectModelAndExportTests.swift`, `WorkspaceStageTests.swift`, `InteractionReducerTests.swift`, `PaletteIndexTests.swift`: update expectations for unified `Styles` rail tab (`visibleRailPages`, `visibleTabsSummary`, `"touchup"` in `WorkspaceSurface.stagePages`, `isPageAllowed("touchup")`).
- CLI tests (`Tests/LuttyCLITests/`): test hybrid `style layers set` and `--preset` creation.
- Build & run:
  - `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh core`
  - `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'AdjustmentBrushTests|StyleTileSelectionTests|StyleStackEditingTests|SmartMaskTests|LocalMaskBrushPresetsTests|ProjectModelAndExportTests|WorkspaceStageTests|InteractionReducerTests|PaletteIndexTests'`
