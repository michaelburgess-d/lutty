# Wave 3 brief

Read [IMPLEMENTER.md](IMPLEMENTER.md) first; every rule there holds, with the changes below. Then read your findings in `audits/`, and `FOLLOWUPS.md`.

## Changes to the rules
- **Start gate:** read and plan, then check for `.build/ux/GO.wave3`. If it isn't there, end your turn with a short plan (files, order, risks, needs from other streams). The coordinator wakes you when it exists.
- Waves 1 and 2 are in the tree. Read the current code, not the audits' line numbers.
- The app has no users yet. Don't write migrations, shims for older projects or upgrade warnings.
- Scope is these findings and fixes for lost work or wrong output. Report anything else you notice; don't build it.
- `lutty-perf` is changing the same timeline and playback files in another branch. Prefer new files and small edits to restructuring.

## Streams

### 3A Trimming and handles: C6, G9, F9, G5
Owns `LuttyTimelineUI/*`, `LuttyTimeline/*`, `Timeline/*`, `WorkspaceTray`, `TimelineEditor`, `ClipTimelineTools`, `SegmentSpeedPopover`, `Record/CompositeTimeline`, `UnifyTimeline` (handles only), `Record/RecordReview` (waveform scrubbing), `LuttyResizeHandles`, `LuttyCore/Shortcuts*`, `ShortcutContext`, `ShortcutRouter`, `WorkspaceShortcuts`, `LuttyApp.swift`.
- The edge follows the drag, what will be removed is shaded on video and linked audio, and the stage shows the new first or last frame. Limit seeks to one in flight; the last one wins. Esc cancels and puts the playhead back. One undo step on release.
- Snap to the playhead, never to the edge being dragged. Holding ⌘ suspends snapping.
- Both handles visible at rest on the selected shot. Tooltip at the edge, kept in view.
- `luttyDragHandle(name:value:step:onStep:)` in `LuttyDesignSystem`, applied to every surface F9 lists. Handles grow inward only where the clip is wide enough. One held key or run of steps is one undo step.
- Held `B` shows a cut line at the pointer across video and audio; click cuts there; release leaves. A tap still splits at the playhead, with no delay you can feel. It must not fire while typing.

### 3B Notices: F6, F17, the rest of F30, F31, F7
Owns `LuttyDesignSystem/StateBanners*`, notice and status types, `StatusTrayModel`, `InfoTray`, and in every other file only the lines that set a status, draw a banner or close button, use raw `.help(`, or announce. Re-read a file just before each edit: other streams are in some of them.
- One entry point for errors, as F6 describes, with a type that carries severity, an optional next step and technical detail. Convert every place a person can see raw system text, not a sample. Say what failed, what is unaffected and what to do, and only claim "Nothing was changed" where the code shows it.
- One banner with a required dismissal rule. Remove the other two.
- `LuttyCloseButton` everywhere; `luttyAnnounce` for hand-written announcements.
- Every icon-only control has a tooltip that adds to its name. The last capture found 81 controls without one, 28 repeated names and 2 with no name: lists under `found` in `.build/ux/r1c.json`, measured before wave 2.
- Add a check to `Scripts/lutty_dev/checks` that fails when `localizedDescription` alone reaches a status or banner.

### 3C Reel playback and sound: E16 (second half), preview loudness
Owns `Unify*`, `LuttyUnify/*`, `WorkspacePlayback`, `MultiPreviewPlayback`, `AudioPanel`, `CompositePlaybackEngine` (reading and reuse), `CompositeExportView`, `ReelExportView`, `FrameFinder/*`.
- Play starts a Reel at once from its source shots, with styles, trims, speed and the soundtrack, and shows the plan's transitions, at reduced quality if needed. The rendered preview stays as "Full-Quality Preview". An edit must not throw playback away. Exports don't change. Where live playback can't match the export, say so in the interface and list each case.
- If this can't be done soundly, say why with evidence before writing it. Don't ship half.
- The preview measures loudness with transitions, as the export now does (`AudioCalibrationCache.boundaries(for:transitions:)`).
- The safe-zone guide on the Reel and Composite export previews is drawn, or its control isn't offered.
- Exporting frames twice to one folder works without overwriting the first set. Composite's message about relinking names something that exists.
- Find out whether Silent on a shot also drops the sound of its dissolve. If the export contradicts what the control says, fix it.

### 3D Typing titles on the picture: G10, plus the style tile tick
Owns `Text*`, `WorkspaceEditing` (text parts), `PreviewOverlays` (text parts), `StyleTile`.
- Double-click a title to type on the picture. The caret and text match the rendered title through zoom, rotation, line wrap, alignment, spacing and style. Date and place tokens are single units.
- Escape, a click outside, or ⌘Return finishes, as one undo step. Empty text follows the existing rule for empty titles. Shortcuts don't fire while typing. Input methods, dictation, the emoji picker, copy, paste and spelling work.
- Works for clip titles and Composite title cards if they share the renderer; otherwise say why not.
- `StyleTile` uses the shared selected tick.

## Report
As in `IMPLEMENTER.md`, with a list of what to check on screen, and the captures that would show it.
