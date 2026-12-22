# Lutty UX criteria and objectives

**Status:** Experimental, on `experiment/ux-overhaul`. Not yet approved by the owner.

[DESIGN-GUIDE.md](DESIGN-GUIDE.md) says what Lutty should look like. This document says what using it must be like, with thresholds that can fail. Where the two conflict, the conflict is listed under [Proposed guide amendments](#proposed-guide-amendments) for the owner to decide.

## Who it is for

| Person | Comes to Lutty to | Judges it by |
|---|---|---|
| **Newcomer** | Make a photo or clip look good and post it | Whether they get a result without learning anything |
| **Regular creator** | Grade, cut, caption and export a batch every week | How few steps the weekly job takes, and whether it is predictable |
| **Expert** | Work by keyboard across hundreds of files, or script it | Speed, precision, and never being interrupted |
| **Anyone using assistive technology** | Any of the above | Whether every control can be seen, reached, named and operated |

## Objectives

1. **A result in the first minute.** A newcomer goes from launch to an exported file without help.
2. **The picture answers the hand.** Every adjustment shows on the picture while the control is moving.
3. **Always know where you are.** What is selected, what is being edited, what has changed and what is running are visible without opening anything.
4. **Nothing is lost, nothing is a trap.** Every edit can be undone, every mode has a visible way out, and every failure says what to do next.
5. **One idea, one look, one name.** The same action has the same control, word, icon and shortcut everywhere.
6. **Quiet until needed.** The picture is the brightest thing on screen. Depth appears on request.
7. **Everyone can operate it.** WCAG 2.2 AA is the floor, not the aim.

## How criteria are checked

| Code | Method |
|---|---|
| **M** | Measured by `Scripts/ui-capture/ux_audit.py` from the captured accessibility trees, or computed from theme tokens |
| **S** | Static check (`Scripts/dev check`) |
| **T** | Unit test |
| **V** | Judged from captured screenshots by a reviewer, citing the capture |
| **C** | Judged from code by a reviewer, citing file and line |
| **H** | Needs a person at the Mac. Never claimed as passed by an agent |

**Severity.** *Blocker*: a task can't be finished, or work is lost. *Major*: a criterion fails on a common path. *Minor*: a criterion fails on an uncommon path. *Polish*: no criterion fails, but it could be better.

## Criteria

### 1 · Task efficiency (T)

One step is one click, one shortcut, one drag, or one typed entry. Scrolling to find a control counts as a step.

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| T1 | Launch to first graded picture, with the examples | ≤ 3 steps | V |
| T2 | Open a folder, enhance one photo, export it | ≤ 5 steps | V |
| T3 | Copy one file's look to a selection | ≤ 3 steps after selecting | V |
| T4 | Export again with the same settings | ≤ 2 steps from any tab | V |
| T5 | Split a clip and delete a section | ≤ 3 steps | V |
| T6 | Add a title and change its words | ≤ 3 steps | V |
| T7 | Primary action of each tab is visible without scrolling at 1280 × 800 | Every tab | V |
| T8 | Any command can be reached from the command palette by its visible name | 100 % of visible commands | C |
| T9 | Unaided newcomers export a file within 60 seconds of first launch | 4 of 5 people | H |

### 2 · Feedback and responsiveness (F)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| F1 | A press, hover or drag shows a visible response | Next frame, ≤ 100 ms | C, H |
| F2 | The picture follows a slider while it moves | No "apply on release" | C |
| F3 | Work over 1 s shows progress. Over 10 s it shows a determinate bar or a count, and Cancel | Every job | C, V |
| F4 | Long work never blocks editing something else | Every job | C |
| F5 | Finished work says what happened and where the result is | Every job | C, V |

### 3 · Orientation and hierarchy (L)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| L1 | Filled accent buttons per pane | ≤ 1 | V |
| L2 | Inspector text is not cut off at the default width, in any state | 0 truncated labels. File names may truncate in the middle | V |
| L3 | The picture's share of the window, default layout, 1440 × 900 | ≥ 45 % of the area | M |
| L4 | Rows a section shows before it needs scrolling | Most-used controls in the first 600 pt | V |
| L5 | The current tab, section, target and selection are each shown by more than colour | Every selected state | V, C |
| L6 | Nesting of disclosures | ≤ 2 levels | C, V |
| L7 | Edited values, sections and files are marked, and can be reset where they are marked | Every adjustable control | V, C |
| L8 | Controls that sit together align to one grid with one spacing rhythm | Guide §3 values only | V |

### 4 · Accessibility (A)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| A1 | Text contrast on the surface it sits on | ≥ 4.5 : 1 in every theme. ≥ 7 : 1 for primary text | M, T |
| A2 | Contrast of icons and of anything needed to see a control's state | ≥ 3 : 1 | M, T |
| A3 | Click target | ≥ 24 × 24 pt always. ≥ 28 × 28 pt for controls used constantly | M |
| A4 | Text that carries information | ≥ 11 pt. 10 pt only for uppercase group labels | S |
| A5 | Every control has a spoken name that isn't an icon name | 100 % | M |
| A6 | Every value control speaks its value with a unit | 100 % | M |
| A7 | Every command works from the keyboard, focus is always visible, and Escape leaves every mode | 100 % | C, H |
| A8 | Reduce Motion removes movement that isn't essential | Every animation | C |
| A9 | Increase Contrast and Differentiate Without Colour leave no state shown by colour alone | Every state | C, H |
| A10 | Spoken names are unique in their region, or are told apart by context | 0 ambiguous duplicates | M |

### 5 · Consistency and control behaviour (I)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| I1 | Sliders all share: drag, ⌥ or ⇧ for fine, double-click to reset, arrows to nudge, type a value | 100 % | C |
| I2 | One gesture makes one undo step | 100 % | C, T |
| I3 | The same job uses the same component | No hand-made copy of a design-system control | C |
| I4 | Colours, fonts and radii come from `LuttyTheme` | 0 unexplained literals | S |
| I5 | A context menu never holds the only route to a command | 100 % | C |
| I6 | Hover previews never commit, and always restore | 100 % | C |

### 6 · States and recovery (R)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| R1 | Empty states say what goes here and offer the action that fills it | Every empty state | V, C |
| R2 | Errors say what happened, what is unaffected and what to do next, in plain words | Every user-facing error | C |
| R3 | A disabled control says why | Every disabled control, in its tooltip and to VoiceOver | M, C |
| R4 | Every banner can be dismissed and stays dismissed | 100 % | C |
| R5 | Destructive actions can be undone. Those that can't ask first and name what will go | 100 % | C |
| R6 | Every mode shows that it is on, and how to leave | 100 % | V, C |
| R7 | Relaunching returns to the same project, file and place | Project, selection, tab | C, H |

### 7 · Language (W)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| W1 | Glossary terms only, British spelling | 0 glossary warnings in user-facing text | S |
| W2 | Buttons start with a verb and name the result | Every action button | V |
| W3 | No implementation terms in the interface | 0 (no "sidecar", "tensor", "nil", raw error codes) | C, V |
| W4 | Tooltips add something the label doesn't say, in ≤ 2 sentences | 100 % | M |
| W5 | Values carry units and don't jitter | Monospaced digits everywhere a value changes | C |

### 8 · Discovery (D)

| ID | Criterion | Threshold | Check |
|---|---|---|---|
| D1 | Shortcuts are shown in the control's tooltip and in the menu | 100 % of commands with one | M |
| D2 | Advanced controls are grouped behind a disclosure whose header summarises what is set | Every section | V |
| D3 | First launch shows one obvious next action | 1 | V |
| D4 | Features needing a download, a permission or a key say so before they are pressed | 100 % | V, C |

## Proposed guide amendments

DESIGN-GUIDE.md is locked, so each change here needs the owner's approval before it reaches `main`.

| Guide rule | Problem | Proposal |
|---|---|---|
| §2.2 `muted` is `#666C7A`, used for eyebrows, hints and neutral values | 2.1 – 3.9 : 1 on every surface in every theme. Fails A1 everywhere it is used for text | Lift the token until it passes A1 on the surfaces it is used on |
