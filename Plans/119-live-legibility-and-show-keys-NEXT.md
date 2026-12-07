# Live Legibility and Show Keys

Make a shared screen readable and reproducible for people watching on a downscaled Zoom or Teams feed: an amplified cursor with click feedback, a laser/annotate overlay, a spotlight, smooth follow-cursor zoom, and on-screen display of the shortcuts being pressed. Everything renders live into the Stream/Composite picture, is controllable from the menu bar ([Plan 118](118-menu-bar-companion-and-quick-capture-NEXT.md)), and — as a hard design requirement — is configurable element by element, because legibility aids easily go overboard. Approved for `-NEXT` on 7 Dec 2026 as part of the live technical educator set (plans 118–124).

## Why

A 4K desktop of code and terminal text, sent through a meeting app at 1080p (or watched in a quarter-size window or on a phone), is often simply unreadable. The cursor vanishes, clicks are invisible, and learners cannot tell which shortcut produced what they just saw. Lutty already samples a 30 Hz pointer log in Capture ([Plan 82](82-record.md)) and zooms on activity after the fact in [Plan 81](81-composite-single-recording-NEXT.md); this plan brings the same ideas into the live picture and adds the keyboard half of the story.

## Experience

### The elements

1. **Cursor** — a larger, high-contrast cursor drawn into the composition (size, outline and colour adjustable), replacing or backing the system cursor in the screen source so its size survives meeting-app downscaling.
2. **Click feedback** — a brief ripple or ring where a click lands, distinct colours for left/right clicks if wanted.
3. **Laser and annotate** — a hold-a-key laser dot, and freehand drawing on the shared picture that fades after a few seconds (or persists until cleared). Annotation exists only in the composition, never in the app being demonstrated.
4. **Spotlight** — dims the picture outside a soft region around the cursor to direct attention, with adjustable radius and dim amount.
5. **Follow-cursor zoom** — the screen source smoothly pans and zooms to keep the working area large (this is Plan 81's zoom-on-activity, live). Zoom level, smoothing and dead-zone are adjustable; a key toggles between zoomed and full-desktop views. Enlargements past about 1.5× of real pixels are flagged in setup, reusing Plan 81's rule.
6. **Show Keys** — shortcuts appear as a compact caption stack in a chosen corner (`⌘⇧P`, then `⌃C`) and fade after a set time. Show Keys displays **shortcuts and modifier chords only — never typed text** — and suppresses itself entirely while a secure input field (password prompt, `sudo` with hidden echo where detectable) has focus.

### Configurability (the core requirement)

- **Profiles** bundle the elements: `Off`, `Subtle` (default: modest cursor, click ripple, nothing else), `Classroom`, `Code Demo`, and `Custom`. Switching profile is one menu-bar item (Plan 118) or one global key.
- Every element is independently on/off, with its own size, opacity/intensity, colour and duration sliders in `Record › Legibility`, grouped under `Settings › Record › Legibility` for defaults. No element is all-or-nothing with another.
- Scope can be per scene and per source: legibility can apply to the Screen slot only, leaving the camera picture clean, which is the normal teaching setup.
- A single **master kill switch** (menu bar, floating strip and global key) turns the whole stack off mid-sentence. Turning it back on restores the exact previous configuration.
- A `Preview Overlay` rehearsal mode shows the effects in the presenter’s Programme view only, so settings can be tuned before going on air.

### Recorded sessions

Show Keys events and annotation strokes are written to time-stamped sidecar logs beside the pointer log in the session folder. In Composite, the overlays can therefore be restyled, re-timed or removed after recording; burning them in happens at export, not at capture. The key log doubles as a draft step list (`Export › Step List…` writes the shortcut/command sequence as text for student handouts).

## Design

- Rendering happens in `LiveCompositor` as a final overlay pass over the screen source (Core Image/Metal), so preview, Stream output and Composite export draw the same pixels. Overlay state (cursor position, ripples, strokes, zoom transform, key captions) is a pure function of timed input events, which is what makes the sidecar-log replay in Composite possible.
- Pointer input reuses the existing 30 Hz pointer sampling; click events and key chords need an event tap, which needs Accessibility/Input Monitoring permission. The plan-89 TCC status flow gains one more chip (`Keyboard (shortcuts only)`) with plain wording about what is and is not captured. If the permission is refused, cursor/zoom/spotlight still work from pointer position alone and Show Keys is unavailable with the reason shown.
- Follow-cursor zoom works on the same focus-region transform Composite already uses for screen regions (plans 80/81), driven live instead of from analysis, with velocity smoothing so the picture glides rather than jumping.

## Implementation

### New files

- `Sources/LuttyCore/Record/LegibilityProfile.swift` — profile and per-element settings model (Codable, stored per project with app-level defaults in the settings registry).
- `Sources/LuttyCore/Record/LegibilityEvents.swift` — timed cursor/click/key/annotation event model and the `.ndjson` sidecar writer/reader, beside the existing pointer log.
- `Sources/LuttyApp/Record/LegibilityOverlay.swift` — the compositor overlay pass (cursor, ripples, laser, strokes, spotlight, key captions).
- `Sources/LuttyApp/Record/KeyChordMonitor.swift` — the event tap, shortcut-only filtering and secure-input suppression.

### Existing files to change

- `Sources/LuttyApp/Record/LiveCompositor.swift` — overlay pass and live focus-region transform for follow-cursor zoom.
- `Sources/LuttyApp/Record/RecordWorkspace.swift`, `CompositeWorkspace.swift`, `StreamWorkspace.swift` — profile state per scene/source, rehearsal mode, sidecar replay in Composite.
- `Sources/LuttyApp/Record/RecordPanel.swift`, `StreamPanel.swift` — `Legibility` sections and permission chip.
- `Sources/LuttyCore/Record/RecordSession.swift` — manifest entries for the new sidecar logs.

## CLI contract

```sh
lutty-cli record legibility show
lutty-cli record legibility set --profile classroom
lutty-cli record legibility set --element showKeys --on true --duration 2.5
lutty-cli composite steps export --session PATH --out steps.md
```

## Verification

- Event-model tests: a scripted sequence of cursor moves, clicks and chords renders identical overlay state live and when replayed from the sidecar in Composite (frame-compare at sampled times).
- Show Keys never emits typed characters: drive the monitor with synthetic typing including a password field fixture and assert only chord events exist in the log.
- Follow-cursor zoom: on a generated desktop fixture, the zoomed region contains the cursor at every sampled frame and never enlarges past the configured cap without the setup flag.
- Hands-on on Zoom and Teams at 720p receive quality: terminal text remains readable with `Code Demo`, and the kill switch removes every overlay within one frame.

## Stages

1. **Cursor, clicks and profiles** (no new permission): amplified cursor, click ripples, profile system, kill switch, menu-bar control.
2. **Spotlight, laser/annotate and live follow-cursor zoom.**
3. **Show Keys** with the keyboard permission flow, sidecar logs, Composite replay/restyle and step-list export.

## Dependencies

[Plan 80](80-composite-NEXT.md) layouts/focus regions, [Plan 81](81-composite-single-recording-NEXT.md) zoom-on-activity rules, [Plan 82](82-record.md) pointer log and session manifest, [Plan 83](83-stream-NEXT.md) live compositor, [Plan 89](89-record-live-screen-share-and-layout-studio-NEXT.md) TCC flow, [Plan 118](118-menu-bar-companion-and-quick-capture-NEXT.md) toggles.

## Risks and open questions

- Event taps are the most permission- and trust-sensitive part of Lutty so far. The shortcut-only filter and secure-input suppression are release gates, not polish.
- Overlay latency must stay under one frame of the screen source or the cursor will visibly trail; measure on the slowest supported Mac before enabling zoom smoothing by default.
- Confirm with the owner whether annotation strokes should also be available in plain video editing (as timed overlays) or stay Record-only; this plan assumes Record/Composite only.
