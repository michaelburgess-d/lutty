# Brief: draft the UI-NEXT plans from the UX triage

The owner has approved the UX triage as-is, with every *(assumed)* option in its section 7 decisions now accepted. Your job is to **write plan documents only**: implement nothing, touch no code, no git, no builds, don't launch the app.

**Write only into** `/Users/michael/repo/lutty/.build/ui-capture/plans-draft/`, using the exact final filenames you're given. The coordinator reviews the drafts and installs them into `Plans/`, so don't edit anything in `Plans/` or anywhere else in the repo.

## Sources

- **`/Users/michael/repo/lutty/.build/ui-capture/reviews/TRIAGE.md`** (about 600 KB; read the parts you need):
  - §2 shared principles and patterns (UXP-1 to UXP-15);
  - §3 themes;
  - "Owner additions" (UX-131 to UX-134);
  - §4 merged recommendations: every `UX-NNN` item, with its destination plan in brackets, for example `[65]`;
  - §5 proposed plan changes;
  - §6 sequencing;
  - §7 decisions, all assumed options now approved;
  - §8 appendix (captures wanted, hands-on GUI checks per plan);
  - §9 plan file operations (9.3 says what moves out of plan 97).
- **The twelve review reports** in the same folder (`A-shell.md` … `L-complex-state.md`), for detail behind any item; each item lists its source IDs.
- **Evidence:** `/Users/michael/repo/lutty/.build/ui-capture/tour-0.10.0/` (`shots/`, `crops/`, `ax/`, `menus/`, `MANIFEST.md`). Cite screenshots by path where they help.
- **Existing plans:** `/Users/michael/repo/lutty/Plans/`. Read `README.md` and two or three plans to match the house style: title, status line, Why, Experience, stages or slices, invariants, verification, a live GUI checklist, and dependencies. Plain, direct English; specific file and symbol references where known.
- **Code:** `/Users/michael/repo/lutty/Sources/LuttyApp/`, to anchor items to real files and symbols. Read only.

## Corrections that override TRIAGE.md

1. **Owner layout of the tray under the preview (OA-1):** Timeline and Media toggles on the **left**; Undo/Redo with the "last command" readout in the **middle**; **Reset UI · Jobs · History · Reset Edits** on the **right**.
   - The tray ends at the right edge of the preview area. A second tray, the **info area** (UX-132), sits under the inspector column.
   - TRIAGE §7's "Other reviewer disagreements" bullet that puts Reset UI at the left of the status line is **superseded**. Don't repeat it.
2. **Renamed plans:** use the new filenames when you link to each other:
   - 34 → `34-brush-layers-adjustments-UI-NEXT.md`;
   - 57, 58, 62, 63, 64, 93, 96 and 98 each gain `-UI-NEXT` in place of `-NEXT`, for example `57-sections-reset-and-layout-fixes-UI-NEXT.md`;
   - 97 → `97-ui-polish-pass-LATER.md`.
3. **New plans:**
   - `65-ux-foundations-UI-NEXT.md`
   - `66-transport-and-preview-UI-NEXT.md`
   - `67-media-library-and-culling-UI-NEXT.md`
   - `68-unify-tab-UI-NEXT.md`
   - `69-picture-tab-UI-NEXT.md`
   - `73-audio-and-text-UI-NEXT.md`
   - `74-export-and-batch-UI-NEXT.md`

## What each plan must contain

- **New plans:**
  - title, and a status line: "Proposed — from the UX review of v0.10.0 (228), approved 6 Dec 2026";
  - **Why** (the area diagnosis from the reports);
  - **Patterns applied**: which UXP patterns this plan implements, linking to `65-ux-foundations-UI-NEXT.md`;
  - **Decisions applied**: the O-/OA- decisions that shape it, stated as settled;
  - **Items**: every `UX-NNN` whose destination is this plan, none dropped. Each item gives its ID and title; sources; pattern; severity and effort; the experience change (concrete: what moves, hides, merges, is renamed, its default, the new flow); the code anchors you can find; CLI, Automation and undo implications (anything committed stays undoable, recorded by Automation and available from the CLI); and its acceptance checks;
  - **Stages or slices**, ordered quick wins first, then the rest, with **dependencies** on other plans (65 first);
  - **Invariants:** no change to the look and feel; preview and export render the same pixels; mode bars, guides and overlays never render into export;
  - **Verification:** headless tests where they make sense, a `Scripts/ui-capture/lutty_ui.py` tour comparing before and after for the affected states (name them), and a **live GUI checklist**, which includes the hands-on checks the TRIAGE appendix assigns to this plan.
- **Existing plans being renamed and extended:**
  - Start from the current file's full text.
  - Keep its history and status and everything already there.
  - Update its title, status line and internal links to the new names.
  - **Append** a section `## UX overhaul (v0.10.0 review, 6 Dec 2026)` with the same per-item structure for every `UX-NNN` assigned to it, plus any open UI items TRIAGE folded in from that plan or `OPEN_ISSUES.md`. Where an item revises the plan's earlier design (marked "revises plan N" in §7), say exactly which earlier section it supersedes, and edit that earlier text minimally to point forward.
- **Coherence:** don't redefine shared patterns. Reference them, for example "applies UXP-4 Mode bar ([65](65-ux-foundations-UI-NEXT.md#uxp-4-mode-bar))". Use the glossary terms from UX-001: "Shot", British spelling, the five auto-tool names (Enhance, Auto Adjust, Normalise Source, Input Profile, Remember My Tweaks), the scope words, and so on.

## Report

Your final message lists:
- each file written, with its size and item count;
- the `UX-NNN` IDs covered per file, with confirmation that no item assigned to your files was dropped (cross-check against TRIAGE §4 and §5);
- any item you couldn't place or that seemed wrong, with the reason;
- any cross-file edits the coordinator should make, for example a line other plans need.
