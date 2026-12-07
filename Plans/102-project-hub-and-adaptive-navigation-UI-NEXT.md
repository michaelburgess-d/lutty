# Plan 102 — Opening Project Hub, Project Type Selection & Adaptive Tab Visibility

> **Status:** Approved (7 Dec 2026) — In Progress on `feature/per-project-architecture`. UI/UX plan for the opening screen, project creation/switching, and per-project adaptive navigation rail.
> **Depends on:** [Plan 101 — Project Model & Storage](101-project-model-and-storage-NEXT.md).
> **Follow-on:** [Plan 103 — Unified Project Export & History](103-unified-project-export-and-history-UI-NEXT.md), [Plan 104 — CLI, Automation & Parity](104-project-cli-automation-and-parity-NEXT.md).
> **Baseline audited:** `origin/main` (`e946033`, Lutty v1.1.0).

---

## 1. Why

In Lutty v1.1.0 (`origin/main`), opening the app lands on `WorkspaceStage.emptyStage` (`Sources/LuttyApp/WorkspaceStage.swift:267-335`) with three buttons (`Open Folder`, `Load Examples`, `Add Media Files`) surrounded by **all 11 rail tabs** (`Media`, `Styles`, `Picture`, `Audio`, `Text`, `Record`, `Compose`, `Batch`, `Export`, `Settings`, `Help`) and an empty `MediaPanel` inspector.

That creates three immediate UX problems:
1. **No concept of "what am I making?"** A user who wants to grade 5 photos, build a 30-second Unify reel, record a screen+camera talk, or stream live to Zoom all face the exact same 11-tab shell with hidden subtabs (`Media | Cull | AI`, `Capture | Stream`, `Unify | Composite`, `Batch | Workflows`).
2. **Competing surfaces stay exposed at all times.** Clicking `Compose` while working on a photo folder starts an unrelated storyboard; clicking `Record` loads Capture/Stream controls unrelated to the folder; `Unify` and `Composite` share one rail tab (`Compose`) even though they are completely different deliverables.
3. **No entry point for opening or switching saved projects.** There is nowhere on the opening preview screen to pick a project type, open a `.luttyproj`, or resume a recent project.

This plan turns the opening preview screen into a calm, immediate **Project Hub** right where `Load Examples` lives today, and makes the navigation rail, masthead subtabs, command palette, and shortcuts adapt cleanly to the active project's type.

---

## 2. Opening Screen: The Project Hub (`ProjectHubView`)

When `workspace.projectSession.activeProject == nil`, `WorkspaceView` presents the **Project Hub** directly on the main stage canvas (over `ViewerBackdrop.png`, preserving Lutty's dark visual language from `LuttyTheme` and Plan 100).

### 2.1 Visual & Structural Layout (Zero Modal Wizard Friction)

```text
┌──────────────────────────────────────────────────────────────────────────────┬──────┐
│                                                                              │ Home │
│                            [ Lutty Wordmark ]                                │      │
│              Choose what you're making, or open a saved project.             │      │
│                                                                              │      │
│   ┌─────────────────┐ ┌─────────────────┐ ┌─────────────────┐ ┌────────────┐ │      │
│   │ 📷 Photo & Video│ │ 🎞️ Reel         │ │ 🎙️ Talk &       │ │ 📡 Live    │ │      │
│   │                 │ │    (Unify)      │ │    Composite    │ │    Stream  │ │      │
│   │ Grade, cull,    │ │ Assemble photos │ │ Record & arrange│ │ Present    │ │      │
│   │ batch & export  │ │ & clips into    │ │ camera, screen  │ │ live onto  │ │      │
│   │ individual files│ │ one styled reel │ │ & slides        │ │ a call     │ │      │
│   │                 │ │                 │ │                 │ │            │ │      │
│   │ 7 tabs · Files  │ │ 7 tabs · 1 Reel │ │ 7 tabs · 1 Video│ │ 2 tabs·Live│ │      │
│   └─────────────────┘ └─────────────────┘ └─────────────────┘ └────────────┘ │      │
│                                                                              │      │
│   Shows tabs: Media · Styles · Picture · Audio · Text · Batch · Export       │      │
│   Export produces: Edited photos, clips, carousels, or export sets           │      │
│                                                                              │      │
│   [ Start Photo & Video ]  [ Open Folder… ]  [ Load Examples ]  [ Open… ]    │      │
│                                                                              │      │
│   ── Recent Projects ──────────────────────────────────────────────────────  │      │
│   [thumb] Summer Trip · Reel · 18 files · Edited 2h ago                 ⋯    │      │
│   [thumb] Product Shoot · Photo & Video · 142 files · Yesterday         ⋯    │      │
│   [thumb] Q4 Demo · Talk & Composite · 3 sources · 4 Dec                ⋯    │      │
│                                                                              │  ⚙   │
│   ▸ Recent Folders (legacy) · ▸ Recover unsaved scratch project (if any)     │  ?   │
└──────────────────────────────────────────────────────────────────────────────┴──────┘
```

### 2.2 Detailed Hub Behaviours

1. **Selectable Project Type Cards (4 cards, keyboard navigable with `←`/`→` and `1`–`4`):**
   - Each card uses the corresponding tab accent tint (`LuttyTheme.railAccent`), an SF Symbol glyph, a 1-line outcome description, and a compact deliverable badge (`Files`, `1 Reel`, `1 Video`, `On Air`).
   - Selecting a card updates two crisp one-line read-outs immediately beneath the cards (no guessing what choosing a type will do!):
     - **Tabs shown:** e.g. `Media · Styles · Picture · Audio · Text · Compose (Unify) · Export`
     - **Export produces:** e.g. `One finished Unify reel movie`
   - Double-clicking a card starts a new scratch project of that type immediately.
2. **Primary Action Row (directly evolving today's `Open Folder` / `Load Examples` / `Add Media Files` row in `WorkspaceStage.swift`):**
   - **Start `<Selected Type>`** (prominent primary button, `↩`): Creates a scratch project of the selected type (e.g., `Start Photo & Video`, `Start Reel`, `Start Talk & Composite`, `Start Live Stream`). An adjacent `▾` disclosure menu offers **Create & Save Project…** (picks `.luttyproj` path upfront, with optional `Copy Media into Project` toggle).
   - **Open Folder…** (`⌘O`): Opens a folder from disk into a new scratch project of the **currently selected Project Type** (e.g., picking `Reel` then clicking `Open Folder…` opens that folder straight into a Reel project ready to assemble!).
   - **Load Examples**: Preserves the exact `IDEAS #3` / Plan 100 entry point! Starts a scratch project of the currently selected type pre-loaded with Lutty's bundled sample media & looks (for `.reel`, pre-selects sample clips so the storyboard lights up right away; for `.mediaEdit`, selects the first sample; hidden if `!workspace.hasBundledExamples`).
   - **Open Project…** (`⇧⌘O`): Opens an existing `.luttyproj` package (or imports a legacy `.composite.json` / Unify recipe folder).
   - **Add Media Files…** (`⌘I`, compact button or under `Open Folder… ▾`): Picks individual files into a new scratch project of the selected type.
3. **Drag-and-Drop Directly onto the Hub:**
   - Dropping a `.luttyproj` opens that project immediately.
   - Dropping a folder or media files creates a scratch project of the currently selected card type and loads the dropped media (and `.cube` styles if dropped alongside).
4. **Recent Projects Strip (`RecentProjectsStore`):**
   - Displays saved `.luttyproj` entries (thumbnail from `thumbnail.jpg`, project name, `ProjectKind` pill, media/source count, relative modified time, compact parent folder path).
   - Missing `.luttyproj` entries appear dimmed with a `"Moved or on unmounted drive"` note and a `⋯` action (`Locate…` / `Remove from Recent`).
   - Context / `⋯` menu per entry: `Open`, `Reveal in Finder`, `Duplicate…`, `Remove from Recent`.
   - Collapsible **Recent Folders** footer preserves existing `recentFolders` from global `library.sqlite` so upgrading users can still open prior folders in one click (opening into the selected Project Type + importing legacy edits per Plan 101 §5.5).
5. **Rail & Inspector While on the Project Hub (Owner Decision D-6):**
   - **Recommended:** While `activeProject == nil`, the Navigation Rail stays anchored at its exact `LuttyTheme.railWidth` (respecting `LayoutSide` left/right bias!) showing only **Home / Projects** at top and bottom-pinned **`Settings`** and **`Help`** (so users can configure Settings, download ML models, or launch Tutorials before opening a project!). The Inspector stays hidden on Home (giving the Project Hub calm, balanced breathing room), and automatically opens if the user clicks `Settings` or `Help` from the rail.
   - **Zero clutter in bottom trays:** While on the Hub, `PreviewTray` hides media/timeline/undo controls (showing only `Jobs` if downloads/background tasks are active), and `InfoTray` shows `"No project open"` + app version (`AppVersion.current.displayLabel`).

---

## 3. Adaptive Navigation Rail & Subtab Matrix

Once a project is active, `NavigationRail` and `TabArtwork` (masthead subtab switchers) read **`workspace.activeTabPolicy`** (`ProjectTabPolicy` in `Sources/LuttyCore/Project/ProjectTabPolicy.swift`).

### 3.1 Exact Tab & Masthead Visibility per `ProjectKind`

| Rail Tab (`Page`) | `Photo & Video` (`.mediaEdit`) | `Reel` (`.reel`) | `Talk & Composite` (`.composite`) | `Live Stream` (`.stream`) |
|---|---|---|---|---|
| **Media** (`Media \| Cull \| AI`) | **Shown** (`Media \| Cull \| AI`) | **Shown** (`Media \| Cull \| AI`) | **Shown** (`Media \| AI` — includes Takes & Attachments) | **Shown** (`Media` — backgrounds, slides, overlays, takes) |
| **Styles** | **Shown** | **Shown** *(edits selected source clip)* | **Shown** *(edits selected source clip)* | Hidden |
| **Picture** | **Shown** | **Shown** *(crops/stabilises source clip)* | **Shown** *(crops/stabilises source clip)* | Hidden |
| **Audio** | **Shown** | **Shown** *(cleans source clip audio)* | **Shown** *(cleans source clip audio)* | Hidden |
| **Text** | **Shown** | **Shown** *(per-clip overlays)* | Hidden by default *(optional toggle in Project Settings; Composite uses native Titles & Layout text)* | Hidden |
| **Record** (`Capture \| Stream`) | Hidden | Hidden | **Shown — Capture only** *(no `Capture \| Stream` switcher clutter!)* | **Shown — Stream only** *(no `Capture \| Stream` switcher clutter!)* |
| **Compose** (`Unify \| Composite`) | Hidden | **Shown — Unify only** *(masthead title reads `"Reel"` / `"Unify"`, no `Unify \| Composite` switcher!)* | **Shown — Composite only** *(masthead title reads `"Composite"`, no `Unify \| Composite` switcher!)* | Hidden |
| **Batch** (`Batch \| Workflows`) | **Shown** (`Batch \| Workflows`) | Hidden by default *(optional `Workflows` toggle in Project Settings)* | Hidden by default *(optional `Workflows` toggle in Project Settings)* | Hidden |
| **Export** | **Shown** *(Files, Selection, Carousel, Export Sets)* | **Shown** *(Unify Reel Export)* | **Shown** *(Composite Video Export)* | Hidden *(Live output is On Air; recorded takes use Review quick export / spawn Composite)* |
| **Settings** *(pinned bottom)* | **Always Shown** | **Always Shown** | **Always Shown** | **Always Shown** |
| **Help** (`Help \| Updates`, *pinned bottom*) | **Always Shown** | **Always Shown** | **Always Shown** | **Always Shown** |

### 3.2 Why Collapsing Dual-Purpose Masthead Switchers Matters
Look at `TabArtwork.swift` (`origin/main`) today:
- `Compose` has a `Unify | Composite` word switcher.
- `Record` has a `Capture | Stream` word switcher.
- `Media` has a `Media | Cull | AI` word switcher.
- `Batch` has a `Batch | Workflows` word switcher.

Under `ProjectTabPolicy`:
- In a **Reel** project, `Compose` is **Unify only** — clicking `Compose` can NEVER accidentally mount `CompositeWorkspace`!
- In a **Talk & Composite** project, `Record` is **Capture only** and `Compose` is **Composite only** — `UnifyWorkspace` and `StreamWorkspace` are never even instantiated!
- In a **Live Stream** project, `Record` is **Stream only** — zero editing/export chrome gets in the way of going On Air!
- Whenever a rail tab has only **one** visible sub-page in the active project, `TabArtwork` renders a clean single title (not a 1-item segmented switcher).

### 3.3 Context Clue When Editing a Source Clip Inside a Composition Project
When the user is in a **Reel** or **Talk & Composite** project and switches to `Styles`, `Picture`, `Audio`, or `Text` to grade or clean up a source clip:
- `PreviewTopStrip` displays a calm, clickable breadcrumb pill at the leading edge:
  - In `.reel`: **`← Back to Reel`** (with tooltip `"Return to Compose (Unify). Edits to this clip update the Reel automatically."`)
  - In `.composite`: generalizes the existing Plan 64 **`← Back to Composite`** pill (`WorkspaceRecordTray.swift`) so it works uniformly across both composition project types!
- `InfoTray` clearly shows: `"Summer Trip (Reel) · Editing source clip: Beach-Clip.mov"`.

---

## 4. Persistent Project Chrome: Header Switcher & Project Settings

Users always need to know **which project** is open, **what kind** it is, whether it is **saved**, and how to **switch or configure** it without digging into menus.

### 4.1 Project Identity & Quick Menu (Top of Rail + `PreviewTopStrip` + Window Title)
1. **Window Titlebar (native macOS):**
   - Title: `Summer Trip` (or `Untitled Reel`)
   - Subtitle: `Reel` (or `Photo & Video · Unsaved`)
   - Proxy icon (`representedURL`) for saved `.luttyproj` packages + native dirty dot for unsaved scratch projects.
2. **Project Menu Pill in `PreviewTopStrip` (leading slot, flat borderless `PreviewTopStripMenuLabel` per Plan 100 rules — zero outer card borders!):**
   - Displays: `<kind-icon> <Project Name> · <Kind>` (compactly middle-truncated if narrow, with an amber dot when `isScratch && hasUserMutations`).
   - Clicking opens a clean native menu:
     - `Save Project` (`⌘S`) / `Save Project As…` (`⇧⌘S`)
     - `Project Settings…` (`⌥⌘,`) — rename, media storage, optional tabs, change project type
     - Divider
     - `New Project…` (`⇧⌘N`) / `Open Project…` (`⇧⌘O`) / `Open Recent ▸`
     - `Close Project (Return to Hub)` (`⌘W`)
     - Divider
     - Contextual cross-project spawn actions (e.g., in `.mediaEdit` with selection: `Create Reel Project from 6 Selected…`, `Create Composite Project from 6 Selected…`; in `.stream` with recorded take: `Open Take in New Composite Project…`).
3. **Top-of-Rail Home Button (optional / compact):**
   - Or keep the Navigation Rail strictly for the active project's tabs (preserving Plan 57's top-anchored tab-y invariance!) and place the Project Switcher cleanly in `PreviewTopStrip` + `File` menu + `⌘K` Command Palette. *(Avoids shifting rail icon positions across screens!)*

### 4.2 Project Settings Sheet (`ProjectSettingsSheet.swift`)
Opened via `File › Project Settings…`, `PreviewTopStrip` project menu, or `⌘K › Project Settings`:
- **Name:** Editable text field (renaming a saved project updates `manifest.name`; optional checkbox to rename `.luttyproj` folder on disk).
- **Project Type:** Shows current `ProjectKind` and what Export produces, with an explicit **`Change Project Type…`** disclosure/confirmation (explains which tabs will appear/hide, confirms non-destructive preservation of sidecar JSON files, and notes how `Export` will adapt).
- **Optional Tabs (Customise Visible Tools):** Toggle switches for non-conflicting optional tools within the current `ProjectKind`:
  - In `.mediaEdit`: toggle `Audio`, `Text`, `Cull`, `AI`, `Batch`, `Workflows` (e.g., lets a still photographer hide `Audio` and `Text` for a minimal photo workspace!).
  - In `.reel`: toggle `Cull`, `AI`, `Text`, `Workflows`.
  - In `.composite`: toggle `AI`, `Text`, `Workflows`.
  - In `.stream`: toggle `AI`.
  - Includes a **`Restore Default Tabs for <Kind>`** button (never affects app-global `Reset UI`).
- **Storage & Media:**
  - Location on disk (with `Reveal in Finder` button) or `"Unsaved scratch project"` with `Save Project…` button.
  - Media storage mode (`Referenced — keeps originals in place` vs `Managed — copies media inside project`) + disk usage breakdown (`edits.sqlite`, `takes/`, `media/`) + **`Consolidate Media into Project…`** button.

---

## 5. Interactions with Existing Subsystems

### 5.1 Keyboard Shortcuts (`ShortcutRouter` & `Go` Menu)
- `Go` menu lists only tabs enabled for the active project (plus `Settings` and `Help`), with disabled/explanatory fallback or hidden items for tabs outside the project's kind.
- Pressing a tab shortcut (`⌘1`–`⌘9`) for a tab hidden by the active project's `ProjectTabPolicy`:
  - Does **not** silently switch to a broken/hidden surface!
  - Posts a brief non-intrusive status message in `InfoTray`: `"Record is not part of a Photo & Video project — change type in Project Settings or start a Talk & Composite project."`
- `File` menu shortcuts: `⇧⌘N` (New Project / Hub), `⇧⌘O` (Open Project…), `⌘O` (Open Folder as Project…), `⌘S` (Save Project), `⇧⌘S` (Save Project As…), `⌘W` (Close Project back to Hub when a project is open, or closes window when already on Hub).

### 5.2 Command Palette (`⌘K`, `CommandPalette.swift`)
- Adds a top-level **Project** command group: `New Project…`, `Open Project…`, `Save Project`, `Save Project As…`, `Project Settings…`, `Consolidate Media…`, `Close Project`, `Create Reel Project from Selection…`, `Create Composite Project from Selection…`, plus quick-open results for every Recent Project!
- Commands belonging to tabs hidden by the current `ProjectKind` (e.g., `"Go to Stream"` inside a `.mediaEdit` project) are either filtered out or grouped at the bottom dimmed with a clear subtitle (`"Available in Live Stream projects"`), preventing confusing jumps into inactive silos.

### 5.3 Guided Tutorials (`GuidedTutorials.swift`)
- Starting any tutorial from `Help` (whether from the Project Hub or while another project is open):
  - If an unsaved scratch project has user edits, prompts `Save / Discard / Cancel` first (saved projects flush cleanly and remember their URL so exiting the tutorial can offer **"Return to ‘Summer Trip’"**!).
  - Automatically mounts a disposable **Tutorial Scratch Project** of the `ProjectKind` required by that `TutorialGuide` (e.g., `reel` tutorial → `.reel`, `composite` / `record` tutorial → `.composite`, editing/batch/cull/retouch/export tutorials → `.mediaEdit`), pre-loaded with only that tutorial's bundled samples.
  - Cancelling or completing the tutorial cleanly tears down the tutorial scratch project without ever touching the user's real project or `edits.sqlite`!

### 5.4 Automated UI Capture (`Scripts/ui-capture/lutty_ui.py` & Launch Arguments)
- Preserve 100% compatibility with existing capture scripts and tests:
  - `--capture-page`, `--capture-file`, `--capture-tutorial`, `--examples`, `--samples` continue to bypass the Project Hub automatically by instantiating a scratch project of the matching `ProjectKind` (`--capture-page unify` → `.reel`, `--capture-page record --capture-section composite` → `.composite`, `--capture-page record --capture-section stream` → `.stream`, otherwise `.mediaEdit`).
  - Add new launch flags:
    - `--project <path.luttyproj>`: open a specific project directly.
    - `--project-kind <mediaEdit|reel|composite|stream>`: launch into a fresh scratch project of that kind.
    - `--capture-hub`: capture the Project Hub screen itself (with optional synthetic recent projects fixture) for automated UX regression tours!

### 5.5 Strict v1.1.0 UI/UX & Accessibility Invariants
- **Zero `@State`** anywhere in new `Sources/LuttyApp/` files (CLT macro rule — use `@StateObject` + `@MainActor private final class ...: ObservableObject` or `@ObservedObject`).
- **Zero hardcoded font sizes / corner radii:** use `LuttyTheme` tokens only (`python3 Scripts/check_theme_literals.py --check` → 0 HARD).
- **Accessible & labelled controls:** every Hub card, recent row, project menu item, and settings toggle has `.accessibilityLabel`, `.accessibilityIdentifier("lutty.project.*")`, `.optionTooltip(..., detail: ...)` with non-empty body, and ≥ 24 pt hit targets (`check_accessibility.py` & `check_icon_only.py` → 0 HARD).
- **en-GB glossary compliance:** `Organise`, `Customise`, `Colour`, `Normalise`, `Centre`, `Programme` (`check_glossary.py` clean).
- **Section inventory:** any new `LuttyDisclosure` IDs registered in `LuttySectionRegistry.swift` (`python3 Scripts/test_section_inventory.py --self-test` → 0 problems).

---

## 6. Staged Implementation Plan & File Ownership

| Stage | Owned Files | Deliverables |
|---|---|---|
| **102.1 — Adaptive Navigation Rail & Masthead** | `Sources/LuttyApp/Page.swift`, `Sources/LuttyApp/WorkspaceView.swift` (`NavigationRail`, `WorkspaceColumnHost`), `Sources/LuttyApp/TabArtwork.swift`, `Sources/LuttyApp/WorkspaceShortcuts.swift`, `Sources/LuttyApp/CommandPalette.swift` | Wire `ProjectTabPolicy` into `NavigationRail`, collapse single-section mastheads (`Compose` → `Unify` or `Composite`; `Record` → `Capture` or `Stream`), guard `⌘1`–`⌘9` and `Go` menu against hidden tabs, add Project commands & tab filtering to Command Palette. |
| **102.2 — Opening Project Hub & Empty Stage Replacement** | `Sources/LuttyApp/Project/ProjectHubView.swift` (new), `Sources/LuttyApp/Project/RecentProjectsViews.swift` (new), `Sources/LuttyApp/WorkspaceStage.swift`, `Sources/LuttyApp/WorkspaceView.swift`, `Sources/LuttyApp/WorkspaceLoading.swift` | Build `ProjectHubView` (4 Project Type cards, live tabs/deliverable preview, `Start`, `Open Folder…`, `Load Examples`, `Open Project…`, Recent Projects list, drag-and-drop, crash recovery banner); mount when `activeProject == nil`; hide editing inspector on Hub while keeping `Settings` & `Help` reachable. |
| **102.3 — Project Switcher Strip, Project Settings & Tutorials** | `Sources/LuttyApp/Project/ProjectSettingsSheet.swift` (new), `Sources/LuttyApp/PreviewTopStrip.swift`, `Sources/LuttyApp/InfoTray.swift`, `Sources/LuttyApp/WorkspaceRecordTray.swift`, `Sources/LuttyApp/GuidedTutorials.swift`, `Scripts/ui-capture/lutty_ui.py` | Add flat Project Menu pill & `"← Back to Reel / Composite"` breadcrumb in `PreviewTopStrip`; add `ProjectSettingsSheet` (rename, optional tab toggles, change project type, Consolidate Media); isolate Tutorials into disposable scratch projects; add `--project`, `--project-kind`, `--capture-hub` capture flags. |

---

## 7. Verification Gates

- `python3 Scripts/check_theme_literals.py --check` — 0 HARD.
- `python3 Scripts/check_accessibility.py --check` — 0 HARD.
- `python3 Scripts/check_icon_only.py --check` — 0 HARD.
- `python3 Scripts/test_section_inventory.py --self-test` — 0 problems.
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all` — 0 errors, 0 `Sources/` warnings.
- `LUTTY_NATIVE_DEBUG=1 Scripts/test.sh fast --filter 'ProjectTabPolicy|WorkspaceNavigationReducer|PreviewLayout|CommandPalette'` — 100% pass.
- Headless UI verification via `Scripts/ui-capture/lutty_ui.py` capturing:
  1. Project Hub (`--capture-hub`) at `1120×740` and `820×570` (both left-bias and right-bias layouts).
  2. Each of the 4 `ProjectKind` modes verifying exact visible rail tabs and collapsed single-section mastheads.
  3. Switching to a source clip inside `.reel` and `.composite` verifying the `"← Back to Reel / Composite"` breadcrumb and `InfoTray` identity line.

---

## 8. Approved Owner Decisions (7 Dec 2026)

| ID | Decision | Approved Choice |
|---|---|---|
| **D-6** | **Inspector visibility on the Project Hub (`activeProject == nil`)** | **Hide the editing Inspector on Home** so the Hub gets the full calm canvas (rail shows Home + bottom `Settings` / `Help`, which reveal the inspector if clicked). |
| **D-7** | **Rail tab label for `Compose` inside `.reel` vs `.composite` projects** | **Adapt the label to the project:** show `"Reel"` in `.reel` projects and `"Composite"` in `.composite` projects (keeping `Page.unify.automationName == "unify"` internally for CLI/test stability). |
| **D-8** | **Project Switcher placement** | **Leading edge of `PreviewTopStrip` + native window titlebar/subtitle + `File` menu** (keeps Navigation Rail icons top-anchored and spatially invariant). |
