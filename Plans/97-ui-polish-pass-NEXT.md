# Task-based entry points and UX review

The 6 December review and December overhaul have landed. Start from the current [UX criteria](../Docs/UX-CRITERIA.md), [design guide](../Docs/DESIGN-GUIDE.md) and [hands-on list](ux-overhaul/FOLLOWUPS.md). The first deliverable is a measured baseline on the merged app.

## Protect the common paths

Measure launch to first useful picture, required choices, actions to first result, unsuccessful attempts and time to export. Repeat with keyboard alone and VoiceOver. Test starting from the Hub, Finder, an open project and the menu bar. Record which tests were observed by a person and which used capture automation.

| Intent | Destination and first useful action |
|---|---|
| Edit a video to share | Existing Video editor, trim and Quick Export. One dropped video opens directly, including when advanced editing exists. |
| Edit a photograph | Picture or Styles with an immediately visible original and Compare. |
| Finish a shoot | Mixed folder in Media, optional [review of picks and proposed looks](149-finish-shoot-NEXT.md). |
| Make a Reel | Existing storyboard with manual ordering available before analysis. |
| Record a tutorial | Capture with source checks and a clear Record button. |
| Turn a talk into clips | [Clip review](121-lesson-to-clips-NEXT.md) for an existing take. |
| Find a frame | Existing Find Frames window with the selected video and current playhead. |

Use shortcuts into existing project kinds from the Hub, command palette and contextual menus. Show only available destinations. Keep recent projects, Open and drag-and-drop prominent. Reveal advanced options in place after the first result. Preserve relaunch settings, selection, history and cancellation when switching tasks. No new startup questionnaire, project conversion or automatic model download. [Advanced multi-clip work](150-multi-clip-editor-DEFER.md) gets its own tab if built.

## Review and delivery

1. Capture video, photo, tray and complex states with `Scripts/ui-capture/lutty_ui.py tour` after checking preference isolation. Include empty, busy, stale, failed, offline and edited states. Save the build, window sizes, appearances, crops, accessibility trees and menu dumps with the baseline.
2. Review shell, Media, transport, timeline, Styles, Picture, Audio/Text, Record/Reel, Batch/Export, Settings/Help, language and layered edits. Check narrow layouts, focus return, escape during a drag, disabled reasons, small timeline targets, safe keyboard routing and progress. Measure tab and slider work with [125](125-performance-overhaul-NEXT.md).
3. Compare task results before and after each entry point. Reject any added mandatory step on single-video sharing. Verify identical output from the direct and guided routes. Exercise recovery after a failed import, missing model and interrupted export. Test system feedback from [94](94-macos-platform-apis-NEXT.md) with notifications denied.
4. File reproducible findings in [open issues](../Docs/OPEN_ISSUES.md) by impact. Fix repeated problems in shared controls. Update Help, tutorials, CLI capability mappings and shortcuts with each change. Keep a separate checklist for human checks of motion, typing and assistive technology.

## Continuity with the December review

Use the earlier v0.10.0 screen atlas where available as a historical reference. Repeat the two passes of observation and triage against today's build. Retain evidence for each finding with the affected task, screenshot or interaction, severity, proposed change and verification result. Preserve unresolved findings even when a higher-impact item goes first.

| Earlier review area | What to check again |
|---|---|
| UI patterns and vocabulary (UX-001–003, 012, 014–015, 209) | Theme, icons, labels, tooltips, layout at narrow widths and appearance changes. |
| Structure (UX-011, 017, 023, 028–030, 036, 060, 131–132) | Discoverability in the rail, menus, viewer, search and status areas. |
| Interaction and access (UX-007, 035, 202–204, 207) | Selection, focus, slider behaviour, system feedback, progress and errors. |
| Coverage and evidence (UX-205–206) | Component drift, action counts and recordings of the original workflows alongside the new task routes. |

## Three journeys, six activities

Use Photos, Video, Reel, Record, Lessons and Collections as language for activities. Avoid six new permanent tabs. Show **Finish Shoot** in Media, **Finish Recording** after a take and in Composite, and **Make Collection** in Media and Find Frames. Give Collections a focused working view. Opening a film to grab one frame must remain direct. One-off recording, manual editing and direct export remain available throughout.

Each journey starts with a useful, editable proposal. Put the result first, unresolved exceptions next, detailed settings behind the relevant action. Support preview, pin, change one item, regenerate the rest, undo and resume. A background job may add suggestions but cannot displace a person's work. Reuse the same approval and failure language in the app and CLI. Give every workflow preference a SettingsRegistry entry.

Verify the three journeys with [160](160-workflow-benchmarks-NEXT.md). Reject a redesign that requires a template, model download, compulsory project conversion or an extra choice before a simple share.
