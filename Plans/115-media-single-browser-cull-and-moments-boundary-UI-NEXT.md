# Plan 115 · Single Browser Surface: `Media | Cull`, Full-Parity `MediaSelector` & `lutty-vid` Moments Boundary

> **Status:** Approved by owner (7 Dec 2026 — Decision **2A**) — Wave 2A parallel worktree.
> **Scope:** `MediaPanel`, `MediaSelector`, `MediaCatalogSection`, `MediaVersionsUI`, `CullInspectorControls`, `CullOverlayView`, `WorkspaceCull`, `WorkspaceTray`, `WorkspaceShortcuts`, `MomentsInspector`, `TimelyTips`, `EditSummaryAdapter`.
> **Depends on:** Plan 114 (Wave 1).
> **Parallel with:** Plan 116 (Wave 2B — zero overlapping files).

---

## 1. Goal & Motivation

Today, opening a folder on `Media` renders the exact same files twice — once in `MediaPanel`'s cramped 2-column `media.folder` grid and simultaneously in the bottom `MediaSelector` tray — with 8+ behavioral divergences between the two grids. Meanwhile, switching to `Cull` leaves all Browse sections stacked underneath plus `PhotoStyleCarousel` stealing 132 pt of loupe height, and `media.moments` mounts single-clip video timeline cutting inside the library panel (even on stills and Live Stream projects).

This plan implements **Decision 2A (Single Browser Surface)**:

1. **100% `MediaSelector` Parity:** Port every missing capability from `MediaTileGrid` into `MediaSelector` so there is one authoritative file browser across Strip and Grid:
   - Cull score / `…`, `CullQualityBadges`, and `MediaVersionMemberPill` (`Duplicate` / `Trim`) on both `stripTile` and `gridTile`.
   - Preserve `MediaSectionHeader` Day/Event/Place/Camera group headers in `MediaSelector` Grid **during Cull mode** as well as Browse (fixing the `MediaSelector.swift:700` drop).
   - Port `MediaVersionsAccessory` (`Stacks` toggle + `Reject Flagged` menu) into `MediaSelector` Grid header.
   - Port `MediaCatalogStatus` (`Reading capture info…`), `"Confirming versions…"`, and rich `MediaFilterEmptyStatus` (reading % + active filter recipe) into `MediaSelector`.
   - Port hybrid search split headings (`Filename matches (N)` / `Visual matches (N)`) and matched video timestamp pills into `MediaSelector` Grid.
   - Add `PlaceNameLookupPrompt` inside `SelectorFilterPopover` when grouping/filtering by place, fix `gridTile` tooltip missing `moments`/`committedMoments` parity, fix `"Marks are filtered by the Cull pills above."` spatial copy, add double-click to edit (`Styles › Look` or `Frame`) on `.choose`, and remove the ~250 lines of dead `recordAttachments` UI.
   - Unify `⌘F` (`WorkspaceShortcuts.swift`): focus `MediaSelector` Grid search when Grid is open; otherwise open/focus `media.filter` search (or Strip filter popover).
2. **Retire `media.folder` & Temporary Auto-Reveal (Decision 2A):**
   - Remove the duplicate `media.folder` grid from `MediaPanel`.
   - When the user enters `Media` with `layout.selector == .hidden`, `WorkspaceLayout` temporarily auto-reveals Strip/Grid without mutating their hidden preference on other tabs. If the user explicitly hides the tray while on `Media`, show a calm inline banner at top of `MediaPanel`: *"Media tray is hidden — [Show Strip] [Show Grid]"*.
3. **Dedicated Mode-Pure `Media | Cull` Inspector Decks:**
   - **Browse (`Media`):** Pinned `Open Folder…` / `Add Files…` bar → conditional `Missing Media` → **`Search & Filter`** (starting section when media exists) → conditional `Selection` (hidden when library is empty or `.stream`) → `Info` (when `selection != nil`) → `Library` (starting section when empty; includes `Check Missing Media` so it is always reachable, plus renamed **`Folder Automation`** group keeping ID `"media.library.settings"`) → conditional `Examples` (shown only when examples are loaded or no user folder is open; hidden in `.stream`).
   - **Cull (`Cull`):** Dedicated Cull deck rendering **only**: conditional `Missing Media` → **`Cull`** (starting section, + `Options`) → collapsed `Search & Filter` (omitting Mark filter since Cull pills own marks) → `Info`. Suppresses `PhotoStyleCarousel` on stills while `cullActive` (reclaiming 132 pt for preview/loupe) and hints when `Multi` preview suppresses Cull HUD.
4. **Clean `Moments` Boundary with `lutty-vid`:**
   - Remove single-clip `media.moments` (`MomentsInspector`) from `MediaPanel`.
   - Preserve all folder/clip-level discovery in Media: `Sort: Score` & `Sort: Moments`, `Filter: Moments`, `MomentHeatStripView` + tooltips on `MediaSelector` tiles, `Analyse on Open`, and a lightweight batch **`Find Moments in Videos`** action in `Library` / `Selection`.
   - Safely route any remaining `.mediaMoments` jump/tip anchors cleanly (opening Media's Moments filter or Video Timeline lane without crashing, ready for `lutty-vid` to own the single-clip Moments inspector).

---

## 2. File Ownership (Wave 2A — Strictly Disjoint)

- `Sources/LuttyApp/MediaPanel.swift`
- `Sources/LuttyApp/MediaSelector.swift`
- `Sources/LuttyApp/MediaCatalogSection.swift`
- `Sources/LuttyApp/MediaVersionsUI.swift`
- `Sources/LuttyApp/CullInspectorControls.swift`
- `Sources/LuttyApp/CullOverlayView.swift`
- `Sources/LuttyApp/WorkspaceCull.swift`
- `Sources/LuttyApp/WorkspaceTray.swift`
- `Sources/LuttyApp/WorkspaceShortcuts.swift`
- `Sources/LuttyApp/MomentsInspector.swift`
- `Sources/LuttyApp/TimelyTips.swift`
- `Sources/LuttyApp/EditSummaryAdapter.swift`

---

## 3. Compliance & Verification Gates

- Glossary (`en-GB`), Theme literals, Icon-only, Accessibility checks clean on owned files.
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`
- Targeted tests covering `MediaSelector`, `Cull`, `MediaVersions`, and `WorkspaceSurface`.
