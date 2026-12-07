# Plan 116 · Top-Level `Cloud AI` Tab, Zero-Egress Composer, Local-Only Stage Strip & `TouchUp` Handoff

> **Status:** Approved by owner (7 Dec 2026 — Decision **1B**) — Wave 2B parallel worktree.
> **Scope:** `GenerationPanel`, `GenerationComposer`, `GenerationDraft`, `GenerationDraftEditor`, `GenerationModelShelf`, `GenerationOutputs`, `GenerationSheets`, `GenerationWorkspace`, `PreviewTopStrip`, `TouchUpPanel`, `RetouchControls`, `TabArtwork`, `LuttyTheme`.
> **Depends on:** Plan 114 (Wave 1).
> **Parallel with:** Plan 115 (Wave 2A — zero overlapping files).

---

## 1. Goal & Motivation

Cloud AI (OpenRouter) was previously tucked under `Media | Cull | AI`, silently fired an unauthenticated HTTPS `GET` to `openrouter.ai` on tab visit even while Disconnected, and placed an unmarked icon-only `sparkles` (`AI Clean Up`) button right beside local `Enhance` on `StagePreviewTopStrip` (bypassing `ProjectTabPolicy` and hijacking navigation without any cloud or cost cue).

This plan implements **Decision 1B (Always-Discoverable `Cloud AI` Rail Tab + Strict Zero-Egress Gate)**:

1. **Pure `Media | Cull` Masthead & Top-Level `Cloud AI` Masthead (`TabArtwork.swift`):**
   - Remove `AI` from `LuttyPaneMasthead.mediaMastheadTitle` so Media renders strictly **`Media | Cull`** (or single **`Media`** when Cull is hidden by `ProjectTabPolicy`).
   - Give `Page.generation` its own clean **`Cloud AI`** masthead title and cloud-tinted `LuttyTheme` rail accent.
2. **Strict Zero-Egress Gate (`GenerationWorkspace.swift` & `GenerationModelShelf.swift`):**
   - When `LuttySettings.shared.cloudAIEnabled == false`, **zero** HTTP calls to `openrouter.ai` fire — `loadModels`, `refreshDetails`, `refreshKeyUsage`, and `GenerationModelShelfGrid.task` all short-circuit cleanly with zero network traffic.
   - When `cloudAIEnabled == false` (or no API key is configured), the `Cloud AI` tab shows a calm, zero-network setup card: *"Cloud AI uses OpenRouter (paid third-party API). Nothing leaves this Mac until you enable it and approve a cost quote."* with **`Connect OpenRouter…`** (enables Cloud AI + opens `GenerationKeySheet`) and **`Cloud AI Settings…`**.
3. **Local-Only `StagePreviewTopStrip` & Explicit `TouchUp` Cloud Handoff:**
   - Remove the icon-only `sparkles` (`AI Clean Up`) button from `StagePreviewTopStrip` ([PreviewTopStrip.swift](file:///Users/remote/.t3/worktrees/lutty/t3-c242fbc8-d27c6b657c10360e/Sources/LuttyApp/PreviewTopStrip.swift)) so the stage top strip is 100% local, instant, and reversible.
   - Add a calm, cloud-badged handoff card at the bottom of `Styles › TouchUp` (`TouchUpPanel` / `RetouchControls`), mirroring Plan 108's existing cross-links: **`☁ Cloud Edit (OpenRouter · Paid)`** (*"Need generative object removal or restoration? Uploads current photo/frame to OpenRouter after cost review."*) with **`Open in Cloud AI →`** (hidden when `ProjectTabPolicy` disables `.generation`).
4. **Streamlined `Cloud AI` Composer (9 Disclosures → 3 Sections + Pinned Header & Footer):**
   - **Pinned Header:** Compact `[ Image | Video | Cloud Edit ]` mode switcher (renaming `"Clean Up"` → **`Cloud Edit`** throughout) + slim live status strip (`☁ OpenRouter · $XX.XX left · Cap $X.XX/job · [Settings…]`). Retires `generation.task` and `generation.account` disclosures.
   - **Body Disclosures:**
     1. `[Cloud Edit only]` **`Source Media`** (`id: "generation.source"`) — expands automatically when no source is picked; explicitly notes Frame vs Full MP4 upload; drops the defensive `"Local Audio Tools"` rescue button now that `"Clean Up"` ambiguity is gone.
     2. **`Prompt`** (`id: "generation.prompt"`, starting section) — includes Cloud Edit presets + nested `References` group (reading `stripGenerationReferenceMetadata` default from `LuttySettings`).
     3. **`Model & Options`** (`id: "generation.models"`) — 6-tile model shelf + nested collapsible `Options` group (`id: "generation.options"`, retiring the bespoke `.drafts` storage special case!).
     4. `[Only when outputs exist]` **`Generated Outputs`** (`id: "generation.jobs"`) — compact stage preview / multi-file switcher / `Show in Media` / `Use as Reference` strip with an **`Activity →`** header link opening `Activity` filtered to `Cloud AI`.
   - **Pinned Footer (UXP-2 parity with Export / Batch / Unify):** `Saves to: <folder>/generated · Est. ~$0.04` + prominent **`☁ Review Cloud Cost…`** button (retiring collapsible `generation.review` as a hiding spot for the submit CTA).
   - **Enhanced `GenerationReviewSheet`:** Displays current rolling-period local spend vs local period cap (`$X.XX of $Y.YY in last N days`) right beside the per-job quote.
5. **Fix Stuck-Running Cloud AI Job Bug & Wire Activity Actions (`GenerationWorkspace.swift`):**
   - Replace every `monitor.finish(id, state: .paused, ...)` call with `monitor.markPaused(id, ...)` so stopped/pending/ready remote AI jobs never stick as `.running` in `Activity`, `InfoTray`, or the Dock.
   - Pass `outputURL` on completion and attach `ActivityAttachment` (cost pill, result count, `.ready` / `.unresolved` flags) + `ActivityRowActions` (`Stop/Resume Monitoring`, `Download`, `Preview in Cloud AI`, `Show in Media`, `Reveal in Finder`).
   - Standardise `"Show in Finder"` → **`Reveal in Finder`**.

---

## 2. File Ownership (Wave 2B — Strictly Disjoint)

- `Sources/LuttyApp/GenerationPanel.swift`
- `Sources/LuttyApp/GenerationComposer.swift`
- `Sources/LuttyApp/GenerationDraft.swift`
- `Sources/LuttyApp/GenerationDraftEditor.swift`
- `Sources/LuttyApp/GenerationModelShelf.swift`
- `Sources/LuttyApp/GenerationOutputs.swift`
- `Sources/LuttyApp/GenerationSheets.swift`
- `Sources/LuttyApp/GenerationWorkspace.swift`
- `Sources/LuttyApp/PreviewTopStrip.swift`
- `Sources/LuttyApp/TouchUpPanel.swift`
- `Sources/LuttyApp/RetouchControls.swift`
- `Sources/LuttyApp/TabArtwork.swift`
- `Sources/LuttyApp/LuttyTheme.swift`

---

## 3. Compliance & Verification Gates

- Glossary (`en-GB`), Theme literals, Icon-only, Accessibility checks clean on owned files.
- `LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all`
- Targeted tests covering `Generation`, `PreviewTopStrip`, `ProjectTabPolicy`, and zero-egress behavior.
