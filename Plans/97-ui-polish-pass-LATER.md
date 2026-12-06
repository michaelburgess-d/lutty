# UI Polish Pass

> **Status:** Deferred: re-run after the UI-NEXT set lands. Superseded for now by the 6 Dec 2026 UX review.

The whole-app UX review of Lutty v0.10.0 (228) on 6 Dec 2026 completed the first pass of this plan. Its principles, reusable patterns, workflow targets, checks and findings now live in [65 · UX Foundations](65-ux-foundations-UI-NEXT.md) and the fifteen other `-UI-NEXT` plans. Plan 97 moves to the end of the Deferred list as the post-overhaul verification pass.

## Scope

Once all sixteen `-UI-NEXT` plans have landed — [65](65-ux-foundations-UI-NEXT.md), [57](57-sections-reset-and-layout-fixes-UI-NEXT.md), [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md), [66](66-transport-and-preview-UI-NEXT.md), [34](34-brush-layers-adjustments-UI-NEXT.md), [69](69-picture-tab-UI-NEXT.md), [73](73-audio-and-text-UI-NEXT.md), [62](62-visual-nle-timeline-UI-NEXT.md), [67](67-media-library-and-culling-UI-NEXT.md), [74](74-export-and-batch-UI-NEXT.md), [63](63-visual-workflow-node-editor-UI-NEXT.md), [64](64-record-tray-media-and-timeline-integration-UI-NEXT.md), [68](68-unify-tab-UI-NEXT.md), [96](96-settings-and-configuration-pass-UI-NEXT.md), [93](93-command-palette-UI-NEXT.md) and [98](98-help-and-tutorials-pass-UI-NEXT.md) — re-run a full-app expert UX review against [plan 65](65-ux-foundations-UI-NEXT.md)'s principles and fifteen shared patterns (`UXP-1`–`UXP-15`).

- **Capture:** run `Scripts/ui-capture/lutty_ui.py tour` (passes `video`, `photo`, `tray`, `complex`) to capture every tab, mode, section, popover and menu plus the complex pass with real layered edits applied, covering the extra states noted in `TRIAGE.md` §8.3.
- **Compare:** diff screenshots, crops, AX trees and menu dumps against the v0.10.0 baseline in `.build/ui-capture/tour-0.10.0/`.
- **Output:** verified findings feed new `-UI-NEXT` items (sequenced, not cut; each fixed or declined by the owner with a reason), paired with the hands-on checklist for motion, focus, VoiceOver and both appearances.

Dependencies: [65](65-ux-foundations-UI-NEXT.md) and all other `-UI-NEXT` plans. Size: **M**.

## Method

Repeat the two-stage process used on 6 Dec 2026:

1. **Twelve-area expert review (`A`–`L`).** Read-only reviewers audit one area each against the brief, captures, AX trees, menus and plan 65's principles and patterns:
   - **A** Shell & IA · **B** Media, library & culling · **C** Preview & transport · **D** NLE timeline · **E** Styles · **F** Picture · **G** Audio & Text · **H** Record & Unify · **I** Batch, Workflows & Export · **J** Settings, Help & onboarding · **K** Language, menus & shortcuts · **L** Complex state (real layered edits).
2. **Triage and synthesis.** Extract every finding, verify critical and surprising claims against captures and `Sources/LuttyApp/`, keep every good recommendation (documenting any exclusion), cluster duplicates into one primary home, look for recurring cross-cutting patterns rather than local patches, and route the resulting items into `-UI-NEXT` plans.

## What moved out

Mapping from the original `97-ui-polish-pass-NEXT.md` (see `TRIAGE.md` §9.3):

| Original Plan 97 section | Now lives in |
|---|---|
| Principles (Lutty 1–5; general usability 6–13) | [65](65-ux-foundations-UI-NEXT.md) §Principles, above the six operational principles and `UXP-1`–`UXP-15`. |
| §1 Screen and state atlas | [65](65-ux-foundations-UI-NEXT.md) §Verification (`tour-0.10.0` + `lutty_ui.py`; remaining capture gaps in `TRIAGE.md` §8.3). |
| §2 Tokens, Components and Icons | [65](65-ux-foundations-UI-NEXT.md): `UX-205` (token/component guide & drift check, no visual change) and `UX-012` (icon-only policy). |
| §2 Layout | Superseded by `UXP-1` and `UXP-2` (`UX-014`, `UX-015` in [65](65-ux-foundations-UI-NEXT.md)); browser search/sort/filter → `UX-036` in [67](67-media-library-and-culling-UI-NEXT.md). |
| §2 Words | Superseded by `UX-001` (glossary & retired-term scan) and `UX-003` (tooltip style) in [65](65-ux-foundations-UI-NEXT.md). |
| §2 Appearances | Hands-on check in [65](65-ux-foundations-UI-NEXT.md) (Near Black and Graphite; no redesign). |
| §3 Workflows table (11 workflows) | [65](65-ux-foundations-UI-NEXT.md): `UX-206` (per-plan step-count acceptance tests). |
| §4 Structure | Superseded: rail → `UX-017`, `UX-133` ([57](57-sections-reset-and-layout-fixes-UI-NEXT.md)); menu bar → `UX-023` ([57](57-sections-reset-and-layout-fixes-UI-NEXT.md)); context menus → `UX-011` ([65](65-ux-foundations-UI-NEXT.md)), `UX-039` ([67](67-media-library-and-culling-UI-NEXT.md)); Enhance/Jobs/History/palette → `UX-028` ([66](66-transport-and-preview-UI-NEXT.md)), `UX-131`/`UX-132` ([58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md)), `UX-126` ([93](93-command-palette-UI-NEXT.md)). |
| §5 Feedback and states | [65](65-ux-foundations-UI-NEXT.md): `UX-204` (progress, empty, error and stale contract). Running app version at bottom left → `UX-209` in [58](58-status-tray-media-chrome-and-missing-samples-UI-NEXT.md). |
| §6 Accessibility | [65](65-ux-foundations-UI-NEXT.md): `UX-202` (accessibility baseline, `OA-6`). |
| §7 Interaction detail | [65](65-ux-foundations-UI-NEXT.md): `UX-203` (unified slider behaviour) and `UX-207` (Plan 94 system feedback). Selection → `UX-007` ([65](65-ux-foundations-UI-NEXT.md)), `UX-035` ([67](67-media-library-and-culling-UI-NEXT.md)). Viewer → `UX-029`, `UX-030` ([66](66-transport-and-preview-UI-NEXT.md)), `UX-060` ([69](69-picture-tab-UI-NEXT.md)). |
| Deliverables, Verification and Risks | [65](65-ux-foundations-UI-NEXT.md) §Process & §Verification (sequence-not-drop, owner sign-off, mandatory hands-on checklist, glossary & theme-literal checks). |
| How the work is split, Stages, `LuttyApp.swift` risk | Dropped: replaced by `AGENTS.md` and the `-UI-NEXT` build order; `LuttyApp.swift` is now 121 lines. |

## Review material (6 Dec 2026)

- **Capture tool:** [`Scripts/ui-capture/lutty_ui.py`](../Scripts/ui-capture/lutty_ui.py)
- **Baseline capture (v0.10.0, build 228):** [`.build/ui-capture/tour-0.10.0/`](ux-review-2026-12-06/CAPTURE-MANIFEST.md) (`shots/`, `crops/`, `ax/`, `menus/`)
- **Triage & decisions:** [`Plans/ux-review-2026-12-06/TRIAGE.md`](ux-review-2026-12-06/TRIAGE.md) (briefs: [`BRIEF.md`](ux-review-2026-12-06/BRIEF.md), [`AREAS.md`](ux-review-2026-12-06/AREAS.md), [`TRIAGE-BRIEF.md`](ux-review-2026-12-06/TRIAGE-BRIEF.md))
- **Twelve expert reports** in `Plans/ux-review-2026-12-06/`:
  - [`A-shell.md`](ux-review-2026-12-06/A-shell.md) · [`B-media.md`](ux-review-2026-12-06/B-media.md) · [`C-preview.md`](ux-review-2026-12-06/C-preview.md) · [`D-timeline.md`](ux-review-2026-12-06/D-timeline.md) · [`E-styles.md`](ux-review-2026-12-06/E-styles.md) · [`F-picture.md`](ux-review-2026-12-06/F-picture.md)
  - [`G-audio-text.md`](ux-review-2026-12-06/G-audio-text.md) · [`H-record-unify.md`](ux-review-2026-12-06/H-record-unify.md) · [`I-batch-export.md`](ux-review-2026-12-06/I-batch-export.md) · [`J-settings-help.md`](ux-review-2026-12-06/J-settings-help.md) · [`K-language-menus.md`](ux-review-2026-12-06/K-language-menus.md) · [`L-complex-state.md`](ux-review-2026-12-06/L-complex-state.md)
