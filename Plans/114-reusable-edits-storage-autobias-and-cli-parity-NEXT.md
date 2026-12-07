# Plan 114 · Reusable Edits Foundation: App-Wide Storage, `PortableEditRecipe` v10, Honest `AutoBias` & CLI Parity

> **Status:** Approved by owner (7 Dec 2026, Decision 1A + 2A + 3A) — Ready for implementation (Wave 1).
> **Scope:** `LuttyCore`, `LuttyCLI`, `Tests/LuttyCoreTests`, `Tests/LuttyCLITests`, `Tests/Resources/cli-parity.json`.
> **Depends on:** Plans 59, 63, 65, 84–92, 101–108.
> **Followed by:** Plans 115 (Apply-Across-Files, Custom Styles & Enhance UX), 116 (Clean `Batch | Workflows`), 117 (Deliverable-First `Export` & Social Delivery).

---

## 1. Goal & Motivation

Lutty currently splits reusable edits across five incompatible storage locations and seven overlapping transfer paths:
- `CustomAdjustmentStyle` only captures `PictureAdjustments.withoutVignette` (silently dropping LUTs & Texture on hybrid masks) and persists inside per-project SQLite (`library_meta.customStyles`), disappearing in new projects.
- App Edit Recipes live in `UserDefaults` (`lutty.workflow.v1`), invisible to `lutty-cli`.
- `Remembered Tweaks` (`AutoBias`) promises `"Auto Adjust + my tweaks"`, yet `StyleControlsAuto` (`Auto Adjust` / `Enhance`) never reads or applies `AutoBias` (only `Normalise Source` does).
- `PortableEditRecipe` has no `.source` group for Input Profile / Log Rendering / Technical LUT, forcing `Styles › Look › Apply to…` to maintain a separate, inconsistent copy path.
- Three CLI parity bugs exist (`EditRecipe.swift:98` drops `autoBias`; `WorkspaceOperation+Looks.swift:46` copies raw unsanitised `styleLayers`; `StyleLayerCommands.swift:274` violates Plan 105's non-destructive Local Mask invariant).
- `ProjectTabPolicy.allowedWorkflowRunScopes` omits `"picked"` for `.mediaEdit`, and `ReelExportSettings` lacks Reel Cover fields.

This plan delivers the 100% backwards-compatible `LuttyCore` + `LuttyCLI` foundation for Plans 115–117.

---

## 2. Detailed Specification

### 2.1 `PortableEditRecipe` v10 — Optional `.source` Group (`Sources/LuttyCore/PortableEditRecipe.swift`)
- Add `case source` to `RecipeGroup` (title: `"Source Profile"`, summary description of Input Profile, Log Rendering, and Technical Look LUT).
- **Keep `defaultCopyGroups = [.styles, .picture, .auto, .match]`** unchanged so existing Copy/Paste (`⇧⌘C` / `⇧⌘V`) and CLI defaults stay 100% compatible.
- Add optional `SourcePayload` (`input: InputProfile`, `rendering: LogRendering`, `technicalLook: String?`, `technicalLookHash: String?`) to `PortableEditRecipe`:
  - Bump `currentVersion = 10`, keeping v1–v9 decoding untouched.
  - When encoding a recipe that does **not** include `.source`, preserve the lowest compatible version (`<= 9`) so older tools/recipes remain compatible.
  - Applying `.source` to a target copies `input`, `rendering`, and `technicalLook` (respecting video/RAW applicability and resolving LUT hash/fallback cleanly).
- Fix `RecipeGroup.auto` display title to `"Normalise Source"` (resolving `check_glossary.py` bare `"Auto"` hit on `PortableEditRecipe.swift:12`, keeping raw value `"auto"` unchanged for JSON/CLI compatibility).

### 2.2 App-Wide `CustomStyleStore` & Additive LUT/Texture Support (`Sources/LuttyCore/AdjustmentBrush.swift`, new `Sources/LuttyCore/CustomStyleStore.swift`)
- Extend `CustomAdjustmentStyle` additively (100% backwards-compatible with v1 JSON in `library_meta.customStyles`):
  - `public var styleKey: String?` (optional primary creative LUT key)
  - `public var texture: StyleTexture?` (optional bloom/grain texture)
  - `public var baseLayers: [StyleLayerDecision]?` (optional whole-frame multi-LUT base stack, sanitised `mask == .whole`, without strokes/smart masks)
  - Helper `public var hasStyleOrTexture: Bool` and `public var isAdjustmentsOnly: Bool`
  - Keep existing `init(id:name:adjustments:createdAt:updatedAt:)` signature intact (defaulting new optional fields to `nil`) so all existing call sites and tests compile unchanged.
  - Update `makeLayer(id:mask:strength:)` so a Custom Style with `styleKey` and/or `texture` builds a hybrid `StyleLayerDecision` (valid per Plan 105!) carrying `styleKey`, `texture`, and `adjustments.withoutVignette`.
  - Add `public func makeBaseLayers(strength: Double = 1) -> [StyleLayerDecision]` returning the sanitised whole-frame layers (for multi-LUT custom styles) or `[makeLayer(mask: .whole, strength: strength)]`.
- Create `public final class CustomStyleStore: Sendable` backed by app-wide JSON at `~/Library/Application Support/Lutty/Custom Styles/styles.json` (configurable `directory:` init for isolated tests, POSIX file lock, atomic write, 4 MiB limit):
  - `load() -> [CustomAdjustmentStyle]`
  - `save(_ styles: [CustomAdjustmentStyle]) throws`
  - `upsert(_ style: CustomAdjustmentStyle) throws -> [CustomAdjustmentStyle]`
  - `rename(id: UUID, to name: String) throws -> [CustomAdjustmentStyle]`
  - `remove(id: UUID) throws -> [CustomAdjustmentStyle]`
  - `mergeLegacyStyles(_ legacy: [CustomAdjustmentStyle]) throws -> [CustomAdjustmentStyle]` (idempotent union-by-`id` / deduplicate-by-name import used when opening any project whose `library_meta.customStyles` contains legacy per-project styles; never deletes legacy SQLite rows for downgrade safety).

### 2.3 App-Wide `RecipeLibraryStore` (App + CLI Shared) (`Sources/LuttyCore/RecipeLibraryStore.swift`)
- Create `public struct SavedEditRecipe: Codable, Equatable, Identifiable, Sendable` (`id: UUID`, `name: String`, `recipe: PortableEditRecipe`, `createdAt: Date`, `updatedAt: Date`).
- Create `public final class RecipeLibraryStore: Sendable` storing one `.lutty-recipe.json` (plus lightweight index or direct directory scan) under `~/Library/Application Support/Lutty/Recipes/` (configurable `directory:` init for isolated tests, POSIX lock, atomic writes, 4 MiB per file cap):
  - `list() -> [SavedEditRecipe]` (sorted by `updatedAt` desc, deterministic tie-break by name)
  - `find(nameOrID: String) -> SavedEditRecipe?` (case-insensitive name match or UUID match)
  - `save(_ entry: SavedEditRecipe) throws -> SavedEditRecipe`
  - `rename(id: UUID, to name: String) throws -> SavedEditRecipe`
  - `remove(id: UUID) throws`
  - `importLegacyRecipesIfNeeded(_ legacy: [SavedEditRecipe]) throws -> Int` (idempotent one-time migration from `UserDefaults` `"lutty.workflow.v1"` without destroying `UserDefaults` for downgrade safety).

### 2.4 Honest `Remembered Tweaks` (`AutoBias`) Wiring into `Auto Adjust` & `Enhance` (`Sources/LuttyCore/StyleControlsAuto.swift`, `Sources/LuttyCore/Enhance.swift`)
- Add additive `autoBias: AutoBias? = nil` parameter to:
  - `StyleAutoEstimate.applying(to:controls:autoBias:)` / `StyleControlsAuto.apply(...)` (and keep existing default `nil` overloads so zero callers break).
  - `Enhance.apply(...)` / `Enhance.plan(...)` so Enhance's picture steps (`.tone`, `.whiteBalance`, `.vibrance`) apply the matching camera/profile `AutoBias` offsets to the controls each enabled step touches!
  - Rule: when `autoBias` is non-empty, each control estimated by `StyleControlsAuto` (`exposure`, `contrast`, `brilliance`, `blackPoint`, `highlights`, `shadows`, `vibrance`, `warmth`, `tint`) has the corresponding `AutoBias` offset added and clamped to its legal slider range, rounded to `control.step` so sliders remain clean and editable.
  - Keep `Normalise Source` (`Grade.swift:468`) applying `grade.autoBias` untouched so legacy `autoMode != .off` grades render bit-identically!
  - Add a pure helper `AutoBias.applying(to picture: PictureAdjustments, onlyControls controls: Set<StyleAutoControl>) -> PictureAdjustments` so partial Auto Adjust (e.g. Tone-only or WB-only) and Enhance steps only shift the controls that step owns.

### 2.5 Project Policy & Export Model Extensions
- **`ProjectTabPolicy.swift`:** Add `"picked"` to `allowedWorkflowRunScopes` for `.mediaEdit` (`["current", "selected", "picked", "shown"]`).
- **`ProjectExportConfiguration.swift`:**
  - Add optional additive Reel Cover fields to `ReelExportSettings` (lossless defaults, backwards-compatible):
    - `public var exportReelCover: Bool` (default `false`)
    - `public var coverTimeSeconds: Double?` (default `nil`)
    - `public var coverGridOffset: Double` (default `0`, clamped `-1...1`)
  - Add `public var carouselSplitEnabled: Bool` (optional/default `false`) or preserve lossless `unknownFields` so `.mediaEdit` `Carousel` sub-mode state round-trips cleanly.
- **`ProjectExportPlan.swift`:**
  - Ensure `resolveMediaEdit` for `.carousel` honours `configuration.destination` (`Exports/<Project>/<name>-carousel/` for saved projects, `export-carousel/` for scratch) rather than hardcoding `"export-carousel/ beside source"`.
- **`CarouselExport.swift`:**
  - Ensure `BatchCarouselOptions` has explicit `includeLocation: Bool` (already present, verified) and clean `destinationDirectory` resolution helper matching `ProjectExportDestination`.

### 2.6 CLI Parity & Bug Fixes (`Sources/LuttyCLI/`)
1. **Fix `EditRecipe.swift:98`:** Copy `decision.autoBias = edited.autoBias` when `.auto` group is applied (fixes silent `autoBias` drop in `edit recipe` and `edit copy-from`).
2. **Fix `WorkspaceOperation+Looks.swift:46`:** Run `PortableEditRecipe.sanitizedStyleLayers(source.styleLayers, copyingEdits: true)` in `look apply` instead of copying raw `source.styleLayers` (prevents stamping clip-specific brush strokes and object tracks onto other files).
3. **Fix `StyleLayerCommands.swift:274`:** In `style custom apply --mode only`, preserve Local Masks (`mask != .whole`) and replace only whole-frame base layers; in `--mode stack`, insert below Local Masks (matching Plan 105 & App `WorkspaceBrushes.swift:692`), and route `style custom list|save|apply|rename|delete` through `CustomStyleStore` (merging legacy project custom styles automatically).
4. **Shared Saved Recipes CLI (`Sources/LuttyCLI/EditRecipe.swift`, `Contract.swift`):**
   - Add `--saved NAME` option to `edit recipe` (`lutty-cli edit recipe --saved "Editorial Warm" --scope selection`) reading from `RecipeLibraryStore`.
   - Add `recipe list|save|show|rename|remove` commands in `Contract.swift` and update `Tests/Resources/cli-parity.json` if required by CLI parity tests.
5. **Workflow `picked` scope CLI (`Sources/LuttyCLI/AutomationCommands.swift`):** Support `--scope picked` in `automation apply` / `automation preview` / `automation run` / `automation dry-run`.
6. **Clean up glossary hits in touched Core files (`PortableEditRecipe.swift`, `AutomationWorkflow.swift`):** Update retired `"Style Controls"` / bare `"Auto"` display strings in touched lines so `Scripts/check_glossary.py` strictly improves.

---

## 3. Verification & Acceptance
- Unit tests in `Tests/LuttyCoreTests/` covering:
  - `PortableEditRecipe` v10 `.source` encode/decode/apply + v1–v9 backwards compatibility.
  - `CustomStyleStore` app-wide CRUD, legacy SQLite union-merge, hybrid LUT+Texture+Adjustments `makeLayer` & `makeBaseLayers`.
  - `RecipeLibraryStore` app-wide CRUD, name/UUID lookup, and idempotent legacy `UserDefaults` import.
  - `AutoBias` applied selectively via `StyleControlsAuto` & `Enhance` (respecting step ownership & slider bounds) without breaking `Normalise Source`.
  - `ProjectTabPolicy` `.mediaEdit` includes `"picked"`, `ReelExportSettings` cover round-trip, `ProjectExportPlan` Carousel destination parity.
- CLI tests in `Tests/LuttyCLITests/` covering all 3 fixed parity bugs + `edit recipe --saved` + `recipe list/save/remove` + `style custom` app-wide & Local Mask preservation.
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` and `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast` pass with zero regressions.
