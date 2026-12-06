# Unify Tab

> **Status.** Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026.

> [!IMPORTANT]
> **Ownership & sign-off boundary.** The Unify generator (`Sources/LuttyCore/Unify/`, `UNIFY-RESUME.md`) is owned by a separate thread. **This plan covers the Unify tab's UX (`Sources/LuttyApp/UnifyPanel.swift`, `UnifyBrowser.swift`, `UnifyWorkspace.swift`, `UnifyAutomation.swift`, and shared tray/browser chrome), and the Unify thread signs off before implementation.** Any generator-side change — including the open **O-24** decisions (`--style before-after|beat-sync` template deprecation mapping in `UnifyStyle.swift` and `UnifyPlanner`-backed tooltip copy), `unify plan` per-item `readError` / short-list notes, `unify timeline inspect`, and `--comic-*` / ordered-add CLI flags — is coordinated with that thread rather than edited unilaterally.
>
> **Related Unify & Timeline plans:** [plan 62](62-visual-nle-timeline-UI-NEXT.md) (shared Visual NLE Timeline — Stage 3 mounts inside Unify), [plan 70](70-unify-auto-edit-and-parts.md) (auto-edit, excerpts, and Parts), [plan 71](71-unify-storyboard-tweaks.md) (per-shot tweaks and card clicks), and [plan 72](72-unify-comic-split-screen-NEXT.md) (Comic Split template).

---

## Why

The Unify review (`H-record-unify`, Unify half) and the `v0.10.0` capture tour (`shots/video-unify.png`, `shots/video-unify--expanded-p1.png`, `crops/video-unify--tray.png`, `ax/video-unify.txt`, `ax/video-unify--expanded-p1.txt`, `menus/video-unify--expanded-p1--unify-workflows.txt`) show an ambitious reel builder held back by five structural UX problems:

1. **Cold-start dead end.** When the library has files but none are in the reel yet (`shots/video-unify.png`), the user lands on a huge empty black stage with no visible call to action. Three icon-only toolbar buttons sit at top-right (`Select Visible`, `Clear`, `Unify Workflows` — no text labels), the selector header reads `"0 in the video"`, the instruction is split across two conflicting sentences, and the inspector hides every control behind eight collapsed sections with blank `detail` summaries.
2. **Duplicate controls and competing mental models.** Two separate Play paths exist (`Render and Play Draft` / `Play Draft` inside the Reel section and the tray transport bar below the stage), alongside a `Frame | Draft` toggle that exposes rendering internals instead of hiding them behind one Play button. Undo/Redo is duplicated inside the Reel section even though the preview tray's Undo/Redo already acts on `historyReel`. `Before / After` and `Beat Sync` appear both as template tiles and as independent toggles, and `"Style"` / `"Look"` collide with Lutty's top-level `Styles` tab and Lutty Looks.
3. **Opaque settings and invisible overrides.** Every collapsed Unify section (`Reel`, `Style`, `Pacing`, `Transitions and Motion`, `Look`, `Titles and Captions`, `Audio`, `Format`) shows no summary value; users cannot see which template is active, whether they customised it, what resolution/format will be exported, or what individual sliders do (`ax/video-unify--expanded-p1.txt` records blank help strings `h=` across the inspector).
4. **Indirect storyboard manipulation and silent failures.** Reordering and removing shots rely on hidden gestures (undiscoverable drag vs. non-draggable sort orders, context menu `"Remove"` instead of `"Remove from Reel"`, no visible `×` affordance on cards), thumbnails sometimes show the tail of the previous shot across a transition, missing or offline files taint the whole storyboard with a yellow `"Out of date"` banner instead of isolating the broken card, and there is no way to add a whole capture day's clips in chronological order.
5. **Growth pressure from upcoming features.** Plans [62](62-visual-nle-timeline-UI-NEXT.md) (NLE timeline), [70](70-unify-auto-edit-and-parts.md) (Parts and excerpts), [71](71-unify-storyboard-tweaks.md) (per-shot overrides), and [72](72-unify-comic-split-screen-NEXT.md) (Comic Split with ~17 controls and a 12th template) will all land on this tab. Without starter templates, progressive disclosure, a single `Storyboard | Timeline` switch, and a clear finish-line header, those features will compound the clutter.

---

## Patterns applied

This plan implements the following shared patterns defined in [plan 65](65-ux-foundations-UI-NEXT.md) (do not redefine them here):

- **UXP-1 Starting state & empty state** ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)) — `UX-041`, `UX-245`
- **UXP-2 Primary action header** ([65](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header)) — `UX-045`
- **UXP-3 Progressive disclosure & section summaries** ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)) — `UX-042`, `UX-046`, `UX-245`, `UX-292`
- **UXP-4 Mode bar** ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)) — passive stage state label in `UX-043`
- **UXP-5 Consistent browse & selection grammar** ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar)) — `UX-211`, `UX-244`
- **UXP-6 Single transport & unified playback** ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)) — `UX-043`
- **UXP-9 Actionable errors & per-item recovery** ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable)) — `UX-292`
- **UXP-10 Menus & tooltips explain state and consequence** ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract)) — `UX-046`
- **UXP-11 Single view switcher & remembered layout** ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)) — `UX-244`
- **UXP-12 Direct manipulation with visible handles** ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar)) — `UX-044`
- **UXP-13 Live preview without undo pollution** ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)) — `UX-042`, `UX-043`
- **UXP-14 First-run guidance without dead ends** ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place)) — `UX-041`
- **UXP-15 Human-readable destination presets** ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output)) — `UX-045`

---

## Decisions applied

### Settled decisions (approved 6 Dec 2026)

- **O-7 — Unify terminology (settled):**
  - Rename the `Style` section (`unify.style`) to **Template** and the `Look` section (`unify.look`) to **Grading** (with `Strength` folded under `"Use the template's grading | Keep each file's edits"`).
  - Keep **Reel** as the output word (`Export Reel…`, `Clear Reel`, `Remove from Reel`, `0 in the reel`), and **Reel Cover** for the opening still.
  - Always call the Instagram vertical preset **`Instagram Reel`** (e.g. `Instagram Reel 9:16`) so it is never confused with Lutty's generic "reel".
  - Name the saved options file **Reel Settings** (not `Reel Recipe`), and refer to inputs as **files** (`Files`, `Trim Each File`, `File Audio`, `Longest File`, per `UX-001` in [plan 65](65-ux-foundations-UI-NEXT.md)).
- **O-1 — Starting section & default view:** On first visit and after `Reset UI`, **Template** is open while the reel is empty; once the user adds the first file, **Reel** (pinned finish-line header) and **Template** are revealed once per session. `Storyboard | Timeline` defaults to **Storyboard** on first visit and on `Reset UI`, and remembers the user's choice as UI state.
- **O-2 — Timeline & storyboard unit word:** Use **Shot** for storyboard tiles and timeline segments (`"Remove Shot 3 from Reel"`, `"12 shots · 1:04"`). Title cards and End cards are explicitly labelled (`Title`, `End`) and never numbered as shots.
- **O-8 — Effect badges on Unify timeline segments:** Segments in Unify's Timeline view show effect badges only for **per-segment differences from the active template** (reusing the `UX-084` / `UX-089` badge model from [plan 62](62-visual-nle-timeline-UI-NEXT.md) and [plan 71](71-unify-storyboard-tweaks.md)).
- **O-12 — Spelling:** British English throughout (`Colour`, `Normalise`, `Centre`, `Customised`, `Finalising`).
- **O-16 — Browser default sort and grouping:** Unify's source browser shares Media's sort/group model and defaults to **Captured** + **Day** (`UX-211`).
- **O-18 — Tooltip style sheet:** Every Unify slider, picker, and toggle carries a consequence-first tooltip (what it changes on the reel, plus unit or range where helpful; no tautologies).
- **O-19 — Workflow recording label:** The Unify Workflows `⋯` menu uses **`Record Steps`** (matching the app-wide Automation wording).
- **O-21 — Template reset button visibility:** **`Use <Template> Defaults`** (e.g. `Use Slideshow Defaults`) is always present inside **Template** and dimmed when nothing differs from the template defaults.
- **OA-1 & OA-2 — Split lower trays & single Undo/Redo:** The preview tray under the left column holds `Timeline` and `Media` toggles on the left, `Undo` / `Redo` with the last-command read-out in the middle (driving `historyReel` on Unify), and `Reset UI · Jobs · History · Reset Edits` on the right; the info area (`UX-132`, including the Progress slot) sits under the inspector column ([plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)). Reel's duplicate `Undo`/`Redo` controls are removed.

### Open decision (deferred to the Unify thread)

- **O-24 — Generator-side changes (Unify thread decides):**
  1. **Template grid vs. CLI compatibility (`UX-042`):** Removing `Before / After` and `Beat Sync` from the UI template grid (keeping only their toggles) while preserving `--style before-after` and `--style beat-sync` in `Sources/LuttyCore/Unify/UnifyStyle.swift` by mapping them cleanly to `Slideshow` + the corresponding toggle.
  2. **Planner-verified tooltip copy (`UX-046` part 3):** Verifying that every consequence-first tooltip on Pacing, Transitions, Audio, and Format controls matches `Sources/LuttyCore/Unify/UnifyPlanner.swift` behaviour (especially fit-to-target overrides, beat-sync timing, and per-shot caps).
  3. **Companion generator hooks:** Confirming `unify plan` per-item `readError` (`UX-292`), short-list plan notes (`UX-245`), `unify timeline inspect` (`UX-244`), and ordered group-add CLI flags (`UX-211`).

---

## Items

### Core Unify UX (`UX-041` – `UX-046`)

#### UX-041 — Unify's first screen shows the path
- **Sources:** `H-record-unify-09`, `OPEN_ISSUES#final-review-follow-up`; evidence `shots/video-unify.png`, `crops/video-unify--tray.png`, `ax/video-unify.txt:3-5,29-43`
- **Patterns:** UXP-1 ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)), UXP-14 ([65](65-ux-foundations-UI-NEXT.md#uxp-14-learn-in-place))
- **Severity / Effort:** Critical / M
- **Experience change:**
  - **Keep the true empty-library state intact:** when the active library folder has zero files (`emptyLibrary` in `UnifyBrowser.swift:116`), keep the existing empty-library guidance unchanged.
  - **Replace the empty black stage when the library has files but the reel is empty:** show a structured get-started view centred on the stage:
    - Headline: `"Turn photos and videos into one finished reel."`
    - Ghost storyboard strip of 3–4 dimmed placeholder tiles (`1`, `2`, `3` with a dissolve glyph between them) so the user immediately sees the play-order mental model.
    - Two labelled action buttons: **`Add All Shown (n)`** (primary; adds the currently visible media-selector files in display order) and **`Choose a Template First`** (secondary; expands and scrolls to the `Template` section in the inspector).
    - One unified instruction line used consistently in both the stage and the selector header (replacing the two competing sentences): `"Or click files below to add them in play order — click again to remove."`
  - **Label top-right toolbar buttons with text:** replace the icon-only buttons (`UnifyBrowser.swift:64-73`) with text-labelled controls: **`Add All Shown (n)`** and **`Clear Reel`** (disabled when empty with tooltip `"Nothing in the reel to clear"`). Keep `Unify Workflows` in the Reel header `⋯` menu (`UX-045`) rather than floating icon-only in the stage toolbar.
  - **Fix selector header wording:** change `"0 in the video"` (`MediaSelector.swift:554`) to **`"0 in the reel"`** (and `"<k> in the reel"` when populated, per O-7).
  - **Starting sections & first-add transition:** while the reel is empty, **Template** starts open (O-1) and **Reel** stays visible at the top of the inspector as a pinned header with `Export Reel…` disabled and reason `"Add media to export"`, plus a one-time subtle gloss `"Reel — your finished video"` dismissed after the first export or on dismiss. On the user's first added file in a session, automatically reveal **Reel** + **Template** once (without overriding later manual collapses), shrink the preview/stage proportionally (`UnifyBrowser.swift:38-40`), and swap the ghost storyboard strip smoothly for the live storyboard.
  - **Tutorial anchor preserved:** keep `.reelAdd` tutorial target anchored to the media-selector tray so [plan 98](98-help-and-tutorials-pass-UI-NEXT.md) walkthroughs continue to highlight the tray accurately.
- **Code anchors:**
  - `Sources/LuttyApp/UnifyBrowser.swift:38-40` (preview/storyboard height split), `:64-73` (top-right toolbar buttons), `:116` (`emptyLibrary`), empty-reel branch
  - `Sources/LuttyApp/MediaSelector.swift:554` (`"in the video"` counter string)
  - `Sources/LuttyApp/UnifyPanel.swift:21-31` (initial disclosure defaults and `Reel` pinned header)
  - `Sources/LuttyApp/UnifyWorkspace.swift` (`selectVisible` / add-visible action)
- **CLI, Automation & undo implications:**
  - `Add All Shown (n)` dispatches the existing `.selectVisible` / `unify.add(visible)` path so it records in `UnifyAutomation`, writes one compound undo step to `HistoryDocument.reel` (`"Add n Files to Reel"`), and matches CLI `unify add` semantics.
  - `Choose a Template First` is pure UI navigation (no undo or Automation step).
- **Acceptance checks:**
  - Opening Unify with a populated library and an empty reel never shows an unexplained black rectangle; the ghost storyboard, `Add All Shown (n)`, `Choose a Template First`, and single unified instruction line are visible.
  - Top-right buttons show text labels (`Add All Shown (n)`, `Clear Reel`), and the selector counter reads `"0 in the reel"`.
  - Clicking `Add All Shown (n)` adds the visible files in order as a single undoable step (`⌘Z` returns to the get-started view).
  - Opening Unify with an empty folder still shows the empty-library state (`emptyLibrary`), not the ghost storyboard.

---

#### UX-042 — Unify templates previewed; overrides visible
- **Sources:** `H-record-unify-10`, `OPEN_ISSUES#playback-storyboard-and-controls`; evidence `shots/video-unify--expanded-p1.png`, `ax/video-unify--expanded-p1.txt:48-52`
- **Patterns:** UXP-13 ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth)), UXP-3 ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity / Effort:** Major / M
- **Experience change:**
  - **Apply O-7 section renames:** rename `Style` (`unify.style`) → **Template**, and `Look` (`unify.look`) → **Grading**. Keep the full underlying recipe engine (`Sources/LuttyCore/Unify/UnifyStyle.swift` and `UnifyPanel.swift:189-272`).
  - **Four starter tiles + `More Templates…`:** display 4 starter template tiles by default — **`Slideshow`**, **`Cinematic`**, **`Memories`**, and **`Highlights`** — each rendered with a cached live thumbnail generated from the reel's first shot (or a tasteful sample frame when the reel is empty) and a concise 2-line `detail` caption describing pace and feel. Place a **`More Templates…`** disclosure button directly below to expand the remaining templates in place (keeping the grid manageable when [plan 72](72-unify-comic-split-screen-NEXT.md) adds Comic Split as the 12th recipe). If the active template is outside the starter four, auto-expand or promote it into view so the active choice is never hidden.
  - **Live hover preview without undo pollution (UXP-13):** hovering a template tile previews that template's framing/grading on the current stage frame using a non-committed preview override; moving the pointer away restores the committed template immediately, with zero `HistoryDocument.reel` entries and zero `UnifyAutomation` records. Clicking commits the template as one undoable step.
  - **Remove duplicate template tiles (`Before / After` and `Beat Sync`):** remove `Before / After` and `Beat Sync` from the template tile grid and keep only their dedicated toggles (`UnifyPanel.swift:230-257`) so users can combine them with any template rather than wondering why the same feature exists in two places.
    - **O-24 (Unify thread decides):** confirm preserving `--style before-after` and `--style beat-sync` in `Sources/LuttyCore/Unify/UnifyStyle.swift` and `UnifyAutomation` by mapping them to `Slideshow` + the matching toggle, so existing CLI scripts and saved Reel Settings continue to load identically.
  - **Visible overrides & always-present reset (O-21):**
    - The **Template** section header detail displays `"Slideshow"` when unmodified and `"Slideshow · Customised"` when any template-owned setting differs.
    - Inside **Template**, when customised, show a plain-English divergence summary listing what differs from the template defaults — e.g. `"Photo duration 3 s (template: 5 s) · Transition: Cut (template: Dissolve)"` — directly above **`Use <Template> Defaults`** (e.g. `Use Slideshow Defaults`). Per **O-21**, the reset button is always present and dimmed when nothing differs.
  - **Grading section (`unify.look`, `UnifyPanel.swift:346-358`):** house the two-way grading mode `"Use the template's grading | Keep each file's edits"` with `Strength` folded neatly underneath `"Use the template's grading"` (hidden or dimmed with reason when keeping each file's edits).
- **Code anchors:**
  - `Sources/LuttyApp/UnifyPanel.swift:189-272` (`Style` / Template grid, `Before / After` & `Beat Sync` toggles), `:346-358` (`Look` / Grading controls)
  - `Sources/LuttyApp/UnifyWorkspace.swift` (template selection, preview hover state, reset-to-defaults)
  - `Sources/LuttyCore/Unify/UnifyStyle.swift` (11 recipes, default fields, O-24 CLI mapping for `before-after` / `beat-sync`)
  - `Sources/LuttyCore/Unify/UnifyOptions.swift` (override diffing against template defaults)
- **CLI, Automation & undo implications:**
  - Hover preview is transient UI state only (never touches `HistoryDocument.reel` or `UnifyAutomation`).
  - Clicking a template tile or clicking `Use <Template> Defaults` records one undoable reel edit (`"Change Template to Cinematic"`, `"Reset to Slideshow Defaults"`) and an Automation action.
  - CLI `--style <name>` continues to accept all recipes; O-24 covers deprecated aliases `before-after` and `beat-sync`.
- **Acceptance checks:**
  - Sections read **Template** and **Grading** (no residual `"Style"` or `"Look"` headers in Unify).
  - Only the 4 starter tiles show initially; clicking `More Templates…` expands the rest in place; `Before / After` and `Beat Sync` are toggles only, not grid tiles.
  - Hovering any template updates the stage preview and reverts on pointer exit with `historyReel` undo count unchanged.
  - Changing Photo duration updates the Template header to `"Slideshow · Customised"`, displays the plain-English diff line, and enables `Use Slideshow Defaults`; clicking it restores defaults and dims the button again.

---

#### UX-043 — One Unify preview loop and one Play
- **Sources:** `H-record-unify-11`, `OPEN_ISSUES#playback-storyboard-and-controls`, `OPEN_ISSUES#one-preview-area-and-a-custom-layout-plan-56`; evidence `crops/video-unify--tray.png`, `ax/video-unify.txt`
- **Patterns:** UXP-6 ([65](65-ux-foundations-UI-NEXT.md#uxp-6-status-contract)), UXP-4 ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar)), UXP-13 ([65](65-ux-foundations-UI-NEXT.md#uxp-13-preview-truth))
- **Severity / Effort:** Major / M
- **Experience change:**
  - **One Play button, in the tray:** `UnifyTransport` (`UnifyBrowser.swift:259-302`) in the shared tray is the sole playback transport for Unify. Remove `Render and Play Draft` and `Play Draft` buttons from the **Reel** section (`UnifyPanel.swift:48-63`), leaving **Reel** focused on `Export Reel…` and draft/export readiness status.
  - **Smart Play behaviour:** pressing Play (or `Space`) plays the current draft immediately when up to date, or renders the draft and starts playback automatically when stale or not yet rendered — showing inline progress directly on the Play button (with Cancel) and mirroring progress in the info-area Progress slot (`UX-132`, [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)). The same Play button drives both `Storyboard` and `Timeline` views ([plan 62](62-visual-nle-timeline-UI-NEXT.md), `UX-244`).
  - **Hide `Frame | Draft` from the default path:** remove the `Frame | Draft` segmented control (`UnifyBrowser.swift:292-296`) from the transport bar:
    - Before a current draft exists, scrubbing the playhead shows instant frame previews with a passive UXP-4 stage label: **`"Frame preview — press Play to watch it move"`**.
    - Once a current draft exists, scrubbing scrubs the rendered draft seamlessly.
    - Experts who explicitly want frame-only stepping while a draft exists can toggle **`Show Frame Preview`** in the storyboard `⋯` menu.
  - **Causal status copy instead of yellow `"Out of date"` banner:** replace the yellow `"Out of date"` badge (`UnifyBrowser.swift:370-373`) and technical implementation note (`UnifyPanel.swift:45-47`) with plain causal states:
    - While updating: **`"Updating…"`**
    - On recoverable failure: **`"Couldn't update: <first warning>. Showing the previous version."`** with an inline **`Retry`** action.
    - Keep per-file issue rows (`UnifyBrowser.swift:399-423`) and connect them to per-card recovery (`UX-292`).
  - **Eliminate summary duplication:** show the plan summary (`planSummary`, `UnifyBrowser.swift:425-432`) **once** in the storyboard header; carry the concise readiness summary in the **Reel** header detail (`"12 shots · 1:04 · Ready to export"`).
  - **Shot click previews shot:** clicking a shot tile selects and previews that shot (coordinating cleanly with [plan 71](71-unify-storyboard-tweaks.md) per-shot inspection).
- **Code anchors:**
  - `Sources/LuttyApp/UnifyBrowser.swift:259-302` (`UnifyTransport`, `Frame | Draft` segmented picker), `:370-373` (`"Out of date"` pill), `:399-423` (per-file issue rows), `:425-432` (`planSummary`)
  - `Sources/LuttyApp/UnifyPanel.swift:45-63` (duplicate draft buttons & implementation note)
  - `Sources/LuttyApp/UnifyWorkspace.swift` (draft render lifecycle, scrub mode resolution)
- **CLI, Automation & undo implications:**
  - Playback, scrubbing, and `Show Frame Preview` are view/transport state (no undo entry).
  - Existing CLI `unify draft` / `unify plan` commands remain unchanged; `lutty-cli view layout` reflects the cleaner transport bar without the `Frame | Draft` control.
- **Acceptance checks:**
  - Exactly one Play control exists on Unify (in `UnifyTransport`), and no `Render and Play Draft` / `Play Draft` buttons remain in the `Reel` section.
  - Pressing Play on a fresh or edited reel shows inline progress on Play + info-area Progress slot and automatically starts playback once ready.
  - Before a draft is built, scrubbing displays `"Frame preview — press Play to watch it move"` on the stage without printing into any export; once built, scrubbing scrubs the draft.
  - `Frame | Draft` segmented control is absent from the transport bar, while `Show Frame Preview` is reachable from the storyboard `⋯` menu.
  - Editing a setting while a draft exists shows `"Updating…"` (never a yellow `"Out of date"` banner), and a simulated error shows the causal message + `Retry`.

---

#### UX-044 — Unify ordering and removal by direct manipulation
- **Sources:** `H-record-unify-12`, `OPEN_ISSUES#playback-storyboard-and-controls`
- **Patterns:** UXP-12 ([65](65-ux-foundations-UI-NEXT.md#uxp-12-gesture-grammar))
- **Severity / Effort:** Major / M
- **Experience change:**
  - **Order picker directly on the storyboard:** add a compact **`Order: As Selected ▾`** menu (`As Selected`, `Capture Date`, `Shuffle`, `Shuffle Again`) in the storyboard header right beside the summary (`UnifyBrowser.swift:358, 375-382`). Keep the existing Order control in **Pacing** (`UnifyPanel.swift:317-324`) as a synchronised mirror so users looking in either place find it.
  - **Honest drag state when `order != .given`:** when Order is `Capture Date` or `Shuffle`, storyboard tiles are visibly non-draggable — no lift animation on press, `not-allowed` cursor on drag attempt, and a tooltip explaining **`"Set Order to As Selected to drag"`**. When Order is `As Selected`, dragging forward, backward, onto the last tile, or onto `EndDropZone` works smoothly with a crisp insertion indicator and cancels cleanly on `Esc` or dropping outside.
  - **Visible removal affordance + Delete key:**
    - Show a clear **`×`** button on the hovered or selected storyboard tile (`UnifyBrowser.swift:438-670`), with accessibility label and tooltip naming the shot (`"Remove Shot 3 from Reel"`).
    - Pressing `Delete` / `Backspace` while a storyboard tile has focus on Unify removes that shot (`"Remove Shot 3 from Reel"`). Scope `Delete` strictly to storyboard/timeline focus so typing in Title/Caption text fields is never intercepted.
    - Rename the tile context-menu action from `"Remove"` (`UnifyBrowser.swift:652, 664`) to **`Remove from Reel`** so users never worry they are deleting a file from disk.
    - **Double-click never removes:** double-clicking a shot opens it for per-shot inspection/tweaking ([plan 71](71-unify-storyboard-tweaks.md)), never removes it.
  - **Cleaner tile badges & O-2 numbering:**
    - Large badge number = play position (`1`, `2`, `3`…); first caption line = file title; grading and transition details move to the hover tooltip (`UnifyBrowser.swift:526-543`) so cards stay legible at a glance.
    - Per **O-2**, Title cards and End cards are explicitly labelled (`Title`, `End`) and never consume a shot number.
    - Files belonging to another folder display a subtle folder badge on the tile (pairing with `UX-292`'s header filter link), while the existing top-bar folder menu (`UnifyBrowser.swift:81-104`) stays available for bulk removal.
  - **Plan 70 coordination:** when [plan 70](70-unify-auto-edit-and-parts.md) splits a source clip into multiple excerpts or Parts, removing a card removes that shot/excerpt cleanly and preserves Part grouping.
- **Code anchors:**
  - `Sources/LuttyApp/UnifyBrowser.swift:81-104` (other-folder bulk menu), `:358, 375-382` (storyboard header), `:438-670` (tile view, drag/drop, `EndDropZone`, badges `:526-543`, context menu `:652, 664`)
  - `Sources/LuttyApp/UnifyPanel.swift:317-324` (`Pacing` Order picker mirror)
  - `Sources/LuttyApp/WorkspaceShortcuts.swift` (focus-scoped `Delete` routing on Unify)
  - `Sources/LuttyApp/UnifyWorkspace.swift` (`unify.remove`, reorder actions)
- **CLI, Automation & undo implications:**
  - Reorder, `Order` changes, `×` removal, context-menu `Remove from Reel`, and `Delete` all commit through `HistoryDocument.reel` with object-named undo labels (`"Remove Shot 3 from Reel"`, `"Reorder Reel"`, `"Order Reel by Capture Date"`) and record in `UnifyAutomation` (`unify.remove`, `unify.reorder`, `unify.order`).
- **Acceptance checks:**
  - Changing Order in the storyboard header updates `Pacing` immediately and vice versa.
  - Under `Capture Date` or `Shuffle`, attempting to drag a tile shows no lift and surfaces `"Set Order to As Selected to drag"`.
  - Hovering or selecting a tile shows `×`; clicking `×`, choosing `Remove from Reel`, or pressing `Delete` removes the shot and offers `"Undo Remove Shot <N> from Reel"`.
  - Double-clicking a tile never removes it; Title/End cards are labelled `Title` / `End` and do not shift shot numbers.

---

#### UX-045 — Unify export as one finish line
- **Sources:** `H-record-unify-13`, `OPEN_ISSUES#handoff-after-the-final-fixes`; evidence `menus/video-unify--expanded-p1--unify-workflows.txt`, `ax/video-unify--expanded-p1.txt`
- **Patterns:** UXP-2 ([65](65-ux-foundations-UI-NEXT.md#uxp-2-primary-action-header)), UXP-15 ([65](65-ux-foundations-UI-NEXT.md#uxp-15-destination-first-output))
- **Severity / Effort:** Major / M
- **Experience change:**
  - **Pin Reel as the UXP-2 primary action header:** `Reel` (`unify.reel`, `UnifyPanel.swift:21-31, 41-183`) sits pinned at the top of the Unify inspector (summarising `"1:04 · Landscape 1080p · Ready"` when collapsed). Inside it:
    - Primary button: **`Export Reel…`** (or `"Export 2 Parts…"` / `"Exports 2 parts"` when [plan 70](70-unify-auto-edit-and-parts.md) Parts are active). When blocked, show the exact reason linked to its fix (e.g. `"Add media to export"` when empty, or link to a failing card/soundtrack).
    - One consequence line derived directly from `unify plan` (no duplicate pickers inside `Reel`): **`"Saves as MP4 (H.264) · Landscape 16:9 1080p · Blurred backdrop — Format"`**, where **`Format`** is a clickable link that opens and scrolls to the **Format** section, which moves directly beneath **Reel** (or stays one click away) so users adjust output shape without hunting.
    - **Last export shortcut; older rows go to Jobs:** after the first export, show a compact inline line beside or beneath the button: **`"Last: ~/Movies/Holiday.mp4 — Reveal"`**. Move older export history rows (`UnifyPanel.swift:76, 121-166`) out of the inspector into the shared **Jobs** popover in the preview tray (OA-1, [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)).
  - **Remove duplicate Undo/Redo from Reel:** remove `UnifyWorkflowControls`'s Undo/Redo buttons (`UnifyPanel.swift:22`) because the preview tray's Undo/Redo in the middle of the status bar already drives `historyReel` (OA-1 / OA-2).
  - **Demote Unify Workflows to `⋯` in the Reel header row:** place a `⋯` menu at the trailing edge of the `Reel` header containing:
    - **`Record Steps`** (per **O-19**)
    - **`Apply Saved Workflow`**
    - **`Edit Workflows`**
    - Separator
    - **`Open Reel Settings…`** (O-7; replaces "Open Reel Recipe…")
    - **`Save Reel Settings…`** (when empty, disabled with reason **`"Save Reel Settings… (add media first)"`** instead of silent greyed-out text)
  - **Human-readable destination canvas names (UXP-15, O-7):** rename Format canvas presets (`UnifyPanel.swift:429-439`) to pair orientation/aspect with destination — e.g. **`Landscape 16:9 · YouTube`**, **`Instagram Reel 9:16`**, **`Square 1:1 · Social`**, **`Portrait 4:5 · Feed`**. Per **O-7**, the Instagram vertical preset is always called **`Instagram Reel`**.
  - **Orientation-mismatch helper:** when the majority of clips in the reel clash with the active canvas orientation (e.g. portrait clips on a Landscape canvas), show a gentle dismissible suggestion in the storyboard header: **`"5 of 7 clips are portrait — they'll sit over a blurred backdrop on Landscape. Switch to Instagram Reel 9:16?"`** with a one-click **`Switch to Instagram Reel 9:16`** button (undoable via `HistoryDocument.reel`).
- **Code anchors:**
  - `Sources/LuttyApp/UnifyPanel.swift:21-31` (section order & `UnifyWorkflowControls`), `:41-183` (`Reel` section, export rows `:76, 121-166`), `:429-439` (`Format` presets)
  - `Sources/LuttyApp/UnifyBrowser.swift` (storyboard header orientation-mismatch banner)
  - `Sources/LuttyCore/Unify/UnifyPlan.swift` (consequence summary metadata & orientation distribution)
- **CLI, Automation & undo implications:**
  - Switching canvas via the orientation-mismatch helper commits one undoable `HistoryDocument.reel` edit (`"Switch Canvas to Instagram Reel 9:16"`) and records in `UnifyAutomation`.
  - `Open Reel Settings…` / `Save Reel Settings…` keep the exact on-disk file schema and CLI `--options` / `--save-options` compatibility.
  - Export triggers the same `UnifyRender` job pipeline visible in the shared Jobs popover (`UX-133`, [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) / [plan 74](74-export-and-batch-UI-NEXT.md)).
- **Acceptance checks:**
  - `Reel` has no duplicate Undo/Redo controls and no multi-row export history cluttering the inspector; after exporting once, `"Last: <path> — Reveal"` opens Finder on the exported file and prior runs appear in **Jobs**.
  - Clicking `Format` in the consequence line expands/focuses the Format section; Format presets use `"Instagram Reel 9:16"` and orientation + destination labels.
  - `⋯` in the Reel header shows `Record Steps`, `Apply Saved Workflow`, `Edit Workflows`, `Open Reel Settings…`, and `Save Reel Settings… (add media first)` when the reel is empty.
  - Adding mostly portrait clips on a Landscape canvas displays the orientation-mismatch suggestion; clicking it switches to `Instagram Reel 9:16` in one undoable step.

---

#### UX-046 — Unify headers and menus show current values
- **Sources:** `H-record-unify-14` (parts 1–3), `OPEN_ISSUES#playback-storyboard-and-controls`; evidence `ax/video-unify--expanded-p1.txt` (blank `detail` & `h=` strings)
- **Patterns:** UXP-3 ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)), UXP-10 ([65](65-ux-foundations-UI-NEXT.md#uxp-10-command-and-menu-contract))
- **Severity / Effort:** Minor / S
- **Experience change:**
  - **Part (1) — Populate `detail:` summaries on every Unify disclosure (`UnifyPanel.swift:21-31`):** because Unify sections are configuration sections (every section always has an effective value, per UXP-3), every header shows its live concise value with no redundant label prefix, middle-truncated on narrow widths with the full string in the header tooltip:
    - **Reel:** `"1:04 · Ready"` (or `"Empty · Add media"` when empty, `"2 parts · 3:12 · Ready"` with Plan 70 Parts)
    - **Template:** `"Slideshow"` or `"Slideshow · Customised"`
    - **Pacing:** `"5 s photos · ≤12 s clips"` (or `"Fit to 60 s"` when fit-to-target is active)
    - **Transitions and Motion:** `"Dissolve 0.8 s · Ken Burns"`
    - **Grading:** `"Template grading · 100%"` or `"Keep each file's edits"`
    - **Titles and Captions:** `"None"` or `"Title + End · Captions on"`
    - **Audio:** `"Keep · No soundtrack"` or `"Duck · Holiday.mp3"`
    - **Format:** `"Landscape 1080p · H.264"` (or `"Instagram Reel 9:16 · H.264"`)
    - *(When Comic Split is active, see `UX-245`: **Comic Split** shows `"Marvel V-Cut · Black · 2.5 s / 3.5 s"`.)*
  - **Part (2) — Record canvas context menu checkmarks & disabled reasons (cross-file handoff to [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md#ux-112--stage-slots-show-empty-filled-and-blocked)):**
    - In `TRIAGE.md`, part (2) of `H-record-unify-14` lives under `UX-046` (`[68]`), covering the **Record layout canvas context menu** (`Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift:699-825`): adding `✓` checkmarks for the current Shape, applied Built-in Style, Visual Border Frame, Solid Border, Soft Shadow, and Backdrop (Fill/Fit/Flip already have checkmarks at `:720-733`), plus disabled-reason labels `"Paste Part Style (nothing copied)"` and `"Clear Visual Border (no border set)"`.
    - **Ownership handoff:** to preserve the Unify thread boundary, **implementation of Part (2) is handed off to [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) (Slice R1 / `UX-112`)** so the Unify implementation never edits `Sources/LuttyApp/Record/`. Both plans track this item so nothing is dropped.
  - **Part (3) — Consequence-first tooltips across Unify controls (O-18, O-24):** backfill every slider, picker, and toggle in `UnifyPanel.swift` and `UnifyBrowser.swift` (currently blank `h=` in `ax/video-unify--expanded-p1.txt`) with plain, consequence-first tooltips explaining what changes on the exported reel and any interaction with overrides or fit-to-target.
    - **O-24 (Unify thread decides):** Unify thread verifies tooltip copy against `Sources/LuttyCore/Unify/UnifyPlanner.swift` before sign-off.
- **Code anchors:**
  - `Sources/LuttyApp/UnifyPanel.swift:21-31` (disclosure headers & `detail:` bindings; control `.help(...)` strings throughout)
  - `Sources/LuttyApp/UnifyBrowser.swift` (toolbar & storyboard header tooltips)
  - `Sources/LuttyCore/Unify/UnifyPlanner.swift` (O-24 behavioural verification for tooltips)
  - *(Handoff to Plan 64)* `Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift:699-825`
- **CLI, Automation & undo implications:**
  - Presentation and accessibility metadata only; no CLI, Automation, or undo schema changes.
- **Acceptance checks:**
  - All eight standard Unify disclosures (plus `Comic Split` when active) render non-empty, accurate `detail:` summaries when collapsed and update live as settings change.
  - Accessibility dump (`ax/video-unify--expanded-p1.txt`) shows zero blank `h=` help strings on visible Unify sliders, pickers, and toggles.
  - Record canvas context menu checkmarks and disabled reasons are verified under [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) Slice R1.

---

### Browser, Timeline & Template Integrations (`UX-211`, `UX-244`, `UX-245`, `UX-292`)

#### UX-211 — The Unify browser sorts and groups like Media, with Add Group in Order
- **Sources:** `plan53-stage6` ([plan 53](53-capture-metadata-and-clip-organisation-NEXT.md) Stage 6)
- **Patterns:** UXP-5 ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar))
- **Severity / Effort:** Minor / M
- **Experience change:**
  - **Shared Sort & Group model (O-16):** Unify's bottom source browser (`MediaSelector` in `.storyboardMembership` role) adopts the exact same Sort and Group values, icons, and sticky group headers as the Media library ([plan 67](67-media-library-and-culling-UI-NEXT.md) / [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md)), defaulting to **`Captured`** sort + **`Day`** grouping (O-16).
  - **`Add Group in Order` on group headers:** every group header (e.g. `"23 January · 20 clips"`) carries a group select-all checkbox and an explicit **`Add Group in Order`** button. Clicking it appends all eligible files from that group in capture order as one reel edit and shows a transient confirmation notice: **`"Added 20 clips from 23 January · Undo"`**.
  - **Respect culling & version stacks:**
    - Version stacks display only the keeper in the browser and add only the keeper when clicked or added via `Add Group in Order`.
    - Rejected files (flagged `×` in [plan 67](67-media-library-and-culling-UI-NEXT.md)) are automatically skipped by `Add Group in Order` with an honest count notice (e.g. `"Added 17 clips from 23 January (3 rejected skipped) · Undo"`).
  - **Analysis-backed sorts:** `Score` and `Moments` ([plan 54](54-moments-NEXT.md)) sort options work identically to Media once clip analysis has run (and show the same passive hint when unanalysed).
- **Code anchors:**
  - `Sources/LuttyApp/MediaSelector.swift` (`.storyboardMembership` sort/group header bar, group header checkbox + `Add Group in Order`, stack/rejected filtering)
  - `Sources/LuttyApp/UnifyWorkspace.swift` (ordered batch append to reel + undoable notice)
  - `Sources/LuttyApp/UnifyAutomation.swift` (recorded group-add step)
- **CLI, Automation & undo implications:**
  - `Add Group in Order` commits as one compound `HistoryDocument.reel` entry (`"Add 20 Clips from 23 January"`) so a single `⌘Z` or clicking `Undo` in the notice removes the whole batch.
  - Records in `UnifyAutomation` as an ordered add; CLI ordered-add flag shape (e.g. `unify add --sort captured --group-day <YYYY-MM-DD>` or explicit ordered URLs) is confirmed with the Unify thread (O-24).
- **Acceptance checks:**
  - Opening Unify shows `Captured` + `Day` grouping matching the Media tab's headers.
  - Clicking `Add Group in Order` on a day header adds all non-rejected keepers in chronological capture order in one undoable action and shows the `"Added <n> clips from <day> · Undo"` notice.
  - Rejected files are skipped with an explicit skipped count; version stacks contribute only their keeper.

---

#### UX-244 — Unify Storyboard | Timeline: one switch, a remembered choice, one selection
- **Sources:** `plan62-stage3`, `plan62-where-it-lives`, `plan62-risks-2` ([plan 62](62-visual-nle-timeline-UI-NEXT.md) Stage 3)
- **Patterns:** UXP-11 ([65](65-ux-foundations-UI-NEXT.md#uxp-11-labels-over-glyphs)), UXP-5 ([65](65-ux-foundations-UI-NEXT.md#uxp-5-scope-and-target-grammar))
- **Severity / Effort:** Minor / M
- **Experience change:**
  - **One labelled two-way switcher:** place a labelled segmented control **`Storyboard | Timeline`** in the Unify stage toolbar (revising [plan 62](62-visual-nle-timeline-UI-NEXT.md)'s earlier third `"Both"` option — drop `"Both"`). When `Timeline` is active and window height allows, render a compact one-row storyboard strip directly above the NLE lanes so shot order stays legible without a third mode.
  - **Default & memory (O-1):** defaults to **`Storyboard`** on first visit and after `Reset UI`; switching to `Timeline` or back to `Storyboard` is remembered as UI state across launches.
  - **One selection, one undo stack, one Play:**
    - Selecting a shot in Storyboard highlights the same shot in Timeline and vice versa, keeping inspector focus and per-shot tweaks ([plan 71](71-unify-storyboard-tweaks.md)) in sync.
    - Reordering, removing, or trimming shots on the Timeline executes the exact same `HistoryDocument.reel` actions as Storyboard (`UX-044`), and the single tray Play button (`UX-043`) plays both views.
  - **Template-diff effect badges (O-8):** timeline segments display effect badges only for **per-segment differences from the active template** (consistent with `UX-084` / `UX-089` in [plan 62](62-visual-nle-timeline-UI-NEXT.md) and [plan 71](71-unify-storyboard-tweaks.md)), avoiding repetitive template badges on every clip.
  - **Compact height on short windows:** honours the shared compact-timeline rules (`UX-243` in [plan 62](62-visual-nle-timeline-UI-NEXT.md)) so the stage never collapses to an unusable sliver on 13″ laptops.
- **Code anchors:**
  - `Sources/LuttyApp/UnifyBrowser.swift` (toolbar `Storyboard | Timeline` switcher, compact one-row strip above Timeline, shared selection binding)
  - `Sources/LuttyApp/UnifyWorkspace.swift` (remembered view preference, Reset UI hook, NLE adapter to `HistoryDocument.reel`)
  - [plan 62](62-visual-nle-timeline-UI-NEXT.md) `NLETimelineView` / `NLETimelineModel` (Stage 3 host)
- **CLI, Automation & undo implications:**
  - Switching `Storyboard | Timeline` is pure UI state (no undo entry; reset by `Reset UI`).
  - Timeline segment edits commit through `HistoryDocument.reel` and `UnifyAutomation` identically to Storyboard edits.
  - CLI `unify timeline inspect` (reporting lanes, shot ranges, transitions, and per-shot overrides) is coordinated with the Unify thread (O-24) and [plan 62](62-visual-nle-timeline-UI-NEXT.md).
- **Acceptance checks:**
  - Toolbar shows a two-way **`Storyboard | Timeline`** switch (no `"Both"` option).
  - First visit and `Reset UI` open on `Storyboard`; selecting `Timeline` persists across tab switches and relaunch.
  - Selecting or deleting Shot 3 in Timeline selects or deletes Shot 3 in Storyboard with identical undo wording (`"Remove Shot 3 from Reel"`).
  - Unmodified segments carry zero template-noise badges; adding a per-shot tweak surfaces its badge on that segment only.

---

#### UX-245 — Comic Split template: essentials first, a triptych card, honest short-list notes
- **Sources:** `plan72-section3-panel-cut-layouts`, `plan72-design-UI`, `plan72-worked-examples` ([plan 72](72-unify-comic-split-screen-NEXT.md))
- **Patterns:** UXP-1 ([65](65-ux-foundations-UI-NEXT.md#uxp-1-disclosure-ladder)), UXP-3 ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied))
- **Severity / Effort:** Major / M
- **Experience change:**
  - **Template tile & contextual section (O-7):** under **O-7**, Comic Split appears as a **Template** tile (`UnifyStyle.comicSplit`, reachable via `More Templates…` in `UX-042`). When selected, its dedicated **`Comic Split`** (`unify.comicSplit`) inspector section appears and opens automatically with live header summary **`"Marvel V-Cut · Black · 2.5 s / 3.5 s"`** (hidden when another template is active).
  - **Two-level control ladder (replacing a flat wall of ~17 controls):**
    - **Level 1 (always visible when Comic Split is open):**
      1. **Layout** — 5 visual panel-cut tiles showing the exact geometry.
      2. **Border Colour** — colour swatch chips (British spelling, O-12).
      3. **Triple Seconds** — duration of the 3-panel spread.
      4. **Solo Seconds** — duration of the hero solo expansion.
    - **Level 2a — `Panel Styling` (collapsed by default):** Gutter Width, Slant, **Hero Width** (renamed from `"Center Width Bias"`), Outer Margin, Ink Outline, Corner Radius, Hero Shadow.
    - **Level 2b — `Timing & Sound` (collapsed by default):** Expand Transition, Return Transition, Triple Audio, Subject Framing, and **Wrap Remainder** (`Loop back to start · Drop extras · Play extras alone`).
    - **Contextual control:** **Portrait Orientation** appears only when the active Format canvas is portrait (e.g. `Instagram Reel 9:16`).
  - **Triptych storyboard cards & `Wrap` pill:** when Comic Split is active, each storyboard card renders a **mini-triptych** thumbnail showing all three clips in the beat with the hero panel clearly marked. Whenever `Loop back to start` reuses an earlier clip to fill the trailing spread, display a **`Wrap`** pill on that card (with tooltip explaining why clip `a` reappears so users do not mistake it for a duplicate import).
  - **Honest inline short-list notes:** surface `unify plan` short-list notes inline above the storyboard instead of silently behaving unexpectedly:
    - 2 clips: **`"Add a third clip for three different panels"`**
    - 1 clip: **`"Comic Split needs at least 2 clips"`**
- **Code anchors:**
  - `Sources/LuttyApp/UnifyPanel.swift` (`unify.comicSplit` section, Level 1 + `Panel Styling` / `Timing & Sound` disclosures, header `detail:`)
  - `Sources/LuttyApp/UnifyBrowser.swift` (mini-triptych card renderer, hero indicator, `Wrap` pill, inline short-list note banner)
  - `Sources/LuttyApp/UnifyWorkspace.swift` & `Sources/LuttyApp/UnifyAutomation.swift` (Comic Split parameter undo & Automation recording)
  - `Sources/LuttyCore/Unify/{UnifyStyle,UnifyOptions,UnifyPlan,UnifyCompositor}.swift` ([plan 72](72-unify-comic-split-screen-NEXT.md) — Unify thread)
- **CLI, Automation & undo implications:**
  - Every Comic Split Level 1 and Level 2 control commits through `UnifyWorkspace` (`HistoryDocument.reel`), records in `UnifyAutomation`, and maps 1:1 to [plan 72](72-unify-comic-split-screen-NEXT.md)'s `--comic-*` CLI flags.
  - Renaming `"Center Width Bias"` → `"Hero Width"` is UI copy only; CLI flag compatibility follows Plan 72 and Unify-thread sign-off.
- **Acceptance checks:**
  - Selecting Comic Split opens the `Comic Split` section showing only the 4 Level 1 controls; `Panel Styling` and `Timing & Sound` start collapsed; `"Center Width Bias"` never appears in the UI (`"Hero Width"` is shown).
  - Portrait Orientation is hidden on Landscape 16:9 and appears automatically when switching Format to `Instagram Reel 9:16`.
  - Storyboard displays mini-triptych cards with the hero marked; trailing wrapped spreads show the `Wrap` pill; 1-clip and 2-clip reels show the exact inline notes.
  - Hovering Comic Split in the Template grid previews without dirtying undo history (`UX-042`).

---

#### UX-292 — Unify storyboard cards report their own state
- **Sources:** `OPEN_ISSUES#playback-storyboard-and-controls`
- **Patterns:** UXP-3 ([65](65-ux-foundations-UI-NEXT.md#uxp-3-whats-applied)), UXP-9 ([65](65-ux-foundations-UI-NEXT.md#uxp-9-explain-the-unavailable))
- **Severity / Effort:** Minor / M
- **Experience change:**
  - **Per-card read-error isolation & recovery:** when one file in the reel is missing, moved, or offline, do not fail the entire storyboard. Render a crisp error badge on that specific card with inline caption **`"Can't read this file. It may have moved or be offline"`** and two direct actions on the card — **`Retry`** and **`Remove from Reel`** — while all healthy cards continue rendering thumbnails and previews normally. Keep the storyboard-wide `Retry` banner (`UnifyBrowser.swift:399-423`) solely for global or soundtrack failures.
  - **Before / After legibility on short shots:** when `Before / After` is enabled on a short shot, guarantee the original ("Before") state holds for at least **0.5 s** after the incoming transition finishes before wiping/cutting to "After", and draw the **`"Before"`** and **`"After"`** labels on a subtle dark scrim so they stay readable over bright highlights. *(Generator/compositor timing coordinated with Unify thread per O-24.)*
  - **Honest card posters across transitions:** extract each storyboard card's poster frame from **that shot's own content after the outgoing transition boundary**, never from the previous shot's cross-dissolve tail (`UnifyBrowser.swift:210-229`).
  - **Other-folder members surfaced clearly:** when the reel includes files from outside the currently open library folder, mark those cards with a folder badge (matching `UX-044`), show a clickable filter link in the storyboard header — e.g. **`"2 from other folders — Show"`** (toggling to `"Showing 2 from other folders — Show All"`) — and keep each card's visible `×` removal button active.
- **Code anchors:**
  - `Sources/LuttyApp/UnifyBrowser.swift:210-229` (card poster extraction timing), `:399-423` (issue rows & storyboard-wide retry), storyboard header & card error overlay
  - `Sources/LuttyCore/Unify/UnifyPlan.swift` & `UnifyPlanner.swift` (per-item `readError` field in `unify plan` — Unify thread)
  - `Sources/LuttyCore/Unify/UnifyCompositor.swift` (Before/After ≥ 0.5 s hold & dark scrim — Unify thread)
- **CLI, Automation & undo implications:**
  - `unify plan` (JSON and text) reports per-item `readError` alongside global warnings so CLI scripts and headless tests detect isolated unreadable files deterministically.
  - Clicking `Remove from Reel` on a broken card commits one undoable `HistoryDocument.reel` edit (`"Remove <name> from Reel"`); `Retry` re-probes without dirtying undo.
- **Acceptance checks:**
  - Moving or making one reel file unreadable shows the per-card error badge, `"Can't read this file. It may have moved or be offline"`, `Retry`, and `Remove from Reel` on that card only; neighbouring cards still render posters.
  - Card posters after a dissolve show the shot's own image (including the first shot following a Title card and after restyling).
  - Enabling `Before / After` on a 1.5 s clip holds `"Before"` for ≥ 0.5 s after the incoming transition and draws readable `"Before"` / `"After"` labels on a dark scrim.
  - Adding files from two folders displays `"<k> from other folders — Show"` in the storyboard header and filters/restores cleanly on click.

---

## Stages & Slices

Ordered quick wins first, then core flow changes, then integrations with external plans. **Prerequisite gate:** Unify-thread sign-off on this plan and **O-24** before starting implementation.

### Slice U1 — Copy, Summaries, Tooltips & Clean Chrome (Quick Wins)
- **Items:** `UX-046` (parts 1 & 3), O-7 section/preset renames (`Template`, `Grading`, `Instagram Reel 9:16`, `Reel Settings`, `"0 in the reel"`), toolbar text labels (`Add All Shown (n)`, `Clear Reel`), `Remove from Reel` menu wording, remove duplicate Undo/Redo from `Reel`, demote `Unify Workflows` to `⋯` (`Record Steps`).
- **Dependencies:** [plan 65](65-ux-foundations-UI-NEXT.md) (glossary & UXP-3/UXP-10 primitives), [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (OA-1 preview tray Undo/Redo & Jobs slot), Unify-thread sign-off on O-24 part 2 (planner-verified tooltips).
- **Parallel note:** `UX-046` part (2) (Record canvas menu checkmarks) lands in [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md) Slice R1 independently.

### Slice U2 — First-Screen Path & Single Finish Line
- **Items:** `UX-041` (get-started view, ghost storyboard, `Add All Shown (n)` / `Choose a Template First`, first-add reveal, `.reelAdd` tutorial anchor), `UX-045` (pinned `Reel` finish-line header, `unify plan` consequence line linking to `Format`, `"Last: <path> — Reveal"`, older export rows routed to Jobs, orientation-mismatch banner).
- **Dependencies:** Slice U1, [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md) (Jobs popover & info area).

### Slice U3 — Starter Templates, Hover Preview, Single Transport & Direct Storyboard Manipulation
- **Items:** `UX-042` (4 starter tiles + `More Templates…`, UXP-13 hover preview, remove `Before / After` and `Beat Sync` grid tiles pending O-24 part 1, override diff summary + dimmed `Use <Template> Defaults`, `Grading` fold), `UX-043` (single tray Play, inline progress + info-area Progress slot, hide `Frame | Draft`, passive stage label, causal status copy), `UX-044` (storyboard header `Order` menu, non-draggable visual feedback when `order != .given`, card `×` & `Delete`, O-2 Title/End card labelling, cleaner badges).
- **Dependencies:** Slice U2, Unify-thread sign-off on O-24 part 1 (`--style before-after|beat-sync` mapping).

### Slice U4 — Resilient Storyboard Cards & Unify Browser Grouping
- **Items:** `UX-292` (per-card read-error isolation + `Retry`/`Remove from Reel`, honest post-transition posters, Before/After ≥ 0.5 s hold + scrim, other-folder filter link), `UX-211` (shared Sort/Group with `Captured` + `Day` default, `Add Group in Order`, version stack & rejected filtering).
- **Dependencies:** Slice U3, [plan 67](67-media-library-and-culling-UI-NEXT.md) / [plan 53](53-capture-metadata-and-clip-organisation-NEXT.md) (shared browser sort/group headers & rejection/stack metadata), Unify-thread hooks for `unify plan` `readError` and Before/After compositor timing.

### Slice U5 — Shared Timeline & Comic Split Template UI
- **Items:** `UX-244` (`Storyboard | Timeline` two-way switcher, remembered state, one selection/undo, compact strip, O-8 template-diff badges), `UX-245` (Comic Split template tile, two-level control ladder, `Hero Width`, contextual Portrait Orientation, mini-triptych card + `Wrap` pill, inline 1-clip / 2-clip plan notes).
- **Dependencies:** Slice U3, [plan 62](62-visual-nle-timeline-UI-NEXT.md) Stage 3 (NLE timeline component), [plan 71](71-unify-storyboard-tweaks.md) (per-shot overrides for O-8 badges & double-click inspection), [plan 70](70-unify-auto-edit-and-parts.md) (Parts summary & excerpt handling), [plan 72](72-unify-comic-split-screen-NEXT.md) (Comic Split generator).

---

## Invariants

1. **Look and feel preserved.** No redesign of Lutty's dark chrome, spacing tokens, typography, or shared `WorkspaceTray` / `MediaSelector` geometry established by [plan 56](56-one-preview-area-and-custom-layout.md), [plan 57](57-sections-reset-and-layout-fixes-UI-NEXT.md), and [plan 58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md).
2. **Preview, draft, and export render the same pixels.** Every template, grading mode, transition, Before/After wipe, and Comic Split panel layout renders identically between live preview, draft playback, and final exported MP4/MOV.
3. **Zero UI chrome in export.** Passive stage labels (`"Frame preview — press Play to watch it move"`), hover-preview overrides, ghost storyboard tiles, drag insertion lines, `×` buttons, folder badges, `Wrap` pills, and error overlays never render into draft or exported frames.
4. **Undo & Automation parity.** Every committed reel mutation (`Add All Shown`, `Add Group in Order`, template change, reset to defaults, reorder, remove, orientation switch, Comic Split tweaks) writes a descriptive entry to `HistoryDocument.reel`, records in `UnifyAutomation`, and remains reachable from `lutty-cli`; transient UI states (hover preview, `Storyboard | Timeline` view choice, other-folder filter) never pollute undo history.
5. **Strict ownership boundary.** No edits to `Sources/LuttyCore/Unify/` happen without Unify-thread sign-off, and no edits to `Sources/LuttyApp/Record/` happen from this plan (`UX-046` part 2 executes in [plan 64](64-record-tray-media-and-timeline-integration-UI-NEXT.md)).

---

## Verification

### 1. Headless & Unit Tests
- `UnifyOptions` / `UnifyStyle` tests: verify template override diffing (`"Photo duration 3 s (template: 5 s)"`), `Use <Template> Defaults` round-trip, O-7 display names (`Template`, `Grading`, `Instagram Reel 9:16`), and O-24 CLI backwards-compatibility for `--style before-after` and `--style beat-sync`.
- `UnifyPlan` / `UnifyWorkspace` tests: verify per-item `readError` isolation (`UX-292`), short-list Comic Split plan notes for 1-clip and 2-clip reels (`UX-245`), orientation-mismatch detection (`UX-045`), `Add Group in Order` rejecting flagged clips and picking version-stack keepers in one compound undo step (`UX-211`), and `HistoryDocument.reel` undo invariance during template hover preview (`UX-042`).
- `LuttySectionRegistry` & CLI parity: `python3 Scripts/test_section_inventory.py --self-test` (`0 problems`, confirming `unify.style` → Template, `unify.look` → Grading, `unify.comicSplit` IDs and `detail:` formatters) and `Scripts/test_cli.py` covering `unify plan` `readError`, ordered add, `unify timeline inspect`, and `--comic-*`.

### 2. Visual Capture Tour (`Scripts/ui-capture/lutty_ui.py`)
Run before/after captures comparing against `tour-0.10.0` (`shots/video-unify.png`, `shots/video-unify--expanded-p1.png`, `crops/video-unify--tray.png`) and closing every capture gap logged in `TRIAGE.md` §8.3 for Unify:
- **Empty & onboarding states:** empty-library state (`emptyLibrary`); populated-library empty-reel get-started screen with ghost storyboard, labelled buttons, and `"0 in the reel"`; `reelAdd` tutorial overlay anchored to tray.
- **Inspector & templates:** `crops/video-unify*--inspector.png` showing all collapsed section `detail:` summaries (`UX-046`); expanded `Template` with 4 starter tiles + `More Templates…`, customised diff line, and `Use Slideshow Defaults`; expanded `Grading` with Strength folded; `Format` presets showing `Instagram Reel 9:16`.
- **Populated storyboard states:** 3+ mixed clips with selected tile, visible `×`, `Order` menu (`As Selected`, `Capture Date`, `Shuffle`), `EndDropZone`, analysing/planning state, per-card read-error overlay with `Retry`/`Remove from Reel`, other-folder badge + `"<k> from other folders — Show"` header link.
- **Draft & editorial states:** draft rendering (inline Play progress + info-area Progress slot), draft playing, causal updating/failure copy (no yellow `"Out of date"`), `"Frame preview — press Play to watch it move"` stage label, Beat Sync with and without soundtrack, Title & End cards (labelled, unnumbered), `Keep each file's edits`, Fit-to-target, portrait canvas + orientation-mismatch banner.
- **Export & workflows:** `Reel` finish-line header with consequence line, `"Last: <path> — Reveal"`, enabled `⋯` Unify Workflows menu (`Record Steps`, `Open Reel Settings…`, `Save Reel Settings…`), and save panel defaults.
- **Browser, Timeline & Comic Split states:** `Captured` + `Day` grouped browser with `Add Group in Order`; `Storyboard | Timeline` in Timeline mode with compact strip and O-8 template-diff badges; Comic Split Level 1 vs. expanded `Panel Styling` / `Timing & Sound`, mini-triptych card with `Wrap` pill, and 1-clip / 2-clip inline notes.
- **Accessibility dump:** verify `ax/video-unify--expanded-p1.txt` has populated `detail` labels and zero blank `h=` tooltips on Unify controls.

### 3. Workflow Target (`UX-206`)
- **Folder to film:** starting from a fresh folder of mixed photos and portrait/landscape clips on an empty Unify tab, go from cold start → `Add Group in Order` or `Add All Shown` → hover & pick a starter Template → preview via the single tray Play button → fix orientation via the one-click banner → export a finished MP4 and reveal it in Finder, with zero dead ends, zero duplicate controls, and every step undoable.

### 4. Live GUI Checklist
Includes every hands-on check assigned to `[68]` in `TRIAGE.md` §8.4 plus the new interaction paths:
- [ ] **First screen & cold start:** open Unify with a populated folder and empty reel; verify ghost storyboard, `Add All Shown (n)`, `Choose a Template First`, `"0 in the reel"`, and that adding the first clip reveals `Reel` + `Template` once and swaps in the live storyboard.
- [ ] **Starter templates & hover preview:** hover all 4 starter templates and `More Templates…`; confirm stage previews live without adding an undo entry (`Edit › Undo` unchanged); click to commit; tweak Pacing and verify `"Slideshow · Customised"`, diff text, and `Use Slideshow Defaults`.
- [ ] **Populated storyboard gestures, audio, and VoiceOver:** navigate tiles with keyboard and VoiceOver; verify every tile announces shot position, title, and `"Remove Shot N from Reel"`, and Title/End cards announce as Title/End (unnumbered).
- [ ] **Real drag drops:** under `Order: As Selected`, drag a tile forward, backward, onto the last tile, and onto the trailing `EndDropZone`; verify hover insertion feedback and `Esc` cancel; switch to `Capture Date` and `Shuffle` and confirm tiles show no lift and `"Set Order to As Selected to drag"`.
- [ ] **Direct removal & double-click safety:** remove a shot via hover `×`, context menu `Remove from Reel`, and `Delete` (while verifying `Delete` inside a Title text box edits text instead); verify `⌘Z` restores the shot; verify double-clicking a tile opens per-shot inspection ([plan 71](71-unify-storyboard-tweaks.md)) and never removes it.
- [ ] **Clearing card titles with inline warning:** clear Title/End card text and verify inline feedback behaves cleanly without breaking layout or export.
- [ ] **Honest first poster:** verify the first shot's poster with a Title card enabled, across dissolves, and immediately after restyling shows the shot's own frame (never the Title card or previous shot's tail).
- [ ] **Single Play & Frame/Draft switching during playback:** press tray Play on an unrendered reel, confirm inline Play progress + info-area Progress slot and auto-playback; toggle `Show Frame Preview` from storyboard `⋯` menu during playback and verify smooth transition with no audio glitch or stuck state.
- [ ] **Export save dialog, cancel, quit confirmation & Reveal in Finder:** trigger `Export Reel…`, inspect default filename/folder in save panel, cancel once cleanly, run a real export, confirm `"Last: <path> — Reveal"` opens Finder on the output, confirm older exports appear in **Jobs**, and test quitting mid-export to verify the quit confirmation sheet.
- [ ] **Browser grouping & `Add Group in Order`:** confirm `Captured` + `Day` default; mark a clip rejected and stack two versions in Media, then click `Add Group in Order` in Unify and verify only non-rejected keepers are added in capture order with `"Added <n> clips from <day> (… skipped) · Undo"`.
- [ ] **`Storyboard | Timeline` switcher:** switch to Timeline, select/reorder/delete a shot, confirm Storyboard stays synced and `Reset UI` returns to `Storyboard`; verify O-8 badges appear only on shots with per-shot tweaks.
- [ ] **Comic Split & short-list notes:** pick Comic Split, verify 4 Level 1 controls and collapsed `Panel Styling` / `Timing & Sound`, verify Portrait Orientation toggles with canvas aspect, test 1-clip and 2-clip inline notes, and verify mini-triptych card + `Wrap` pill on a 4-clip reel.
- [ ] **Per-card error, Before/After scrim & other-folder filter:** move one source file offline and verify isolated card error + `Retry` / `Remove from Reel` while other cards stay live; enable `Before / After` on a short clip and verify ≥ 0.5 s hold + dark scrim; add a file from a second folder and verify `"1 from other folders — Show"` filters and clears cleanly.
