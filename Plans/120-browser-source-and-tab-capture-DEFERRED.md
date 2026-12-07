# Browser Source and Chrome Tab Capture

> **Status:** Deferred on 7 Dec 2026 by owner decision. Every other plan in the live technical educator set (118, 119, 121–124 and promoted plan 20) went to `-NEXT`; this one is parked as `-DEFERRED` until the capture route below is chosen. In the meantime, detaching a browser tab into its own window and using the existing single-window screen capture covers most teaching cases.

Add a web page as a first-class video source in Capture, Composite and Stream: point Lutty at one browser tab (documentation, a web app being demonstrated, slides hosted online) and treat it like a camera or screen slot — positioned in layouts, switched between scenes, recorded as its own synced stream and streamed on the virtual display.

## Why

Technical teaching constantly shows web content. Today that means sharing a whole browser window: other tabs, bookmarks bar, extensions and notifications come along, the useful content shares space with browser chrome, and the window must stay in the foreground arrangement the layout expects. A true per-tab source would show only the page, at the canvas size, even while the presenter works in other windows.

What already works, and why this is deferrable: Capture already records a single window or application through ScreenCaptureKit ([Plan 82](82-record.md), [Plan 89](89-record-live-screen-share-and-layout-studio-NEXT.md)). Dragging the tab being taught into its own Chrome window and selecting that window gives a clean, supported source today. The remaining value is capturing a tab *inside* a multi-tab window, capturing a tab that is not the visible one, and rendering a page that no window is showing at all.

## The two candidate routes (decision needed)

### Route A — Embedded Browser Source (OBS-style)

Lutty renders the page itself in a `WKWebView` at the slot's size and composites its frames directly.

- **Pros:** fully native, no extension or store review; the page renders at exact canvas resolution even with no visible window; presenter interaction can be routed into the web view from the Composite stage; deterministic for docs, dashboards and slide decks.
- **Cons:** it is Safari's engine, not the presenter's Chrome — logins, cookies, extensions and Chrome-only behaviour from the real session are absent; some sites behave differently or refuse embedded contexts; DRM video will not play.

### Route B — Chrome companion extension (true tab capture)

A small Chrome extension uses `chrome.tabCapture` on the chosen tab and forwards the stream to Lutty over a local connection (WebRTC or WebSocket to a loopback listener), where it becomes a normal source.

- **Pros:** the real tab, with the real login session and extensions, including tabs that are not frontmost.
- **Cons:** an extension to build, sign, distribute and keep reviewed in the Chrome Web Store; a local IPC surface to secure (loopback only, per-session token, explicit per-tab user gesture to start capture); Chrome's active-tab and offscreen-document APIs change under Manifest V3; captured-tab indicators and resolution are Chrome's choices, not Lutty's.

The deferred decision is whether Route A's "a page, but not *your* tab" is good enough for teaching (documentation and hosted slides: probably yes; demonstrating a logged-in web app exactly as students see it: no), or whether Route B's maintenance and store overhead is justified.

## Experience (when built)

1. In Capture or Composite, `Add Source › Browser…` offers `Web Page (URL)` (Route A) and/or `Chrome Tab…` (Route B, listing capturable tabs by title).
2. The tab/page appears as a source with role `.browser`, usable in every layout slot a screen can occupy, with its own crop/focus region like the Screen source.
3. Audio: page audio (Route B tab audio, Route A web-view audio where available) joins the session as its own track with the shared clock, or is explicitly muted in setup. Silence must be a visible state, not a surprise.
4. Interaction: in setup and in Composite, `Interact` forwards clicks/scrolling/typing to the page; in Stream, a `Control Browser` toggle routes the presenter's pointer when the browser slot is selected, so the live arrangement is never disturbed.
5. Capture records the browser source as its own file (`browser.mov`) in the session manifest, so the lesson can be re-laid-out afterwards like any other source.

## Design sketch

- Both routes converge on one core type: a browser source producing timed `CVPixelBuffer` frames (and optional PCM) on the session clock, registered beside the camera/screen adapters in `Sources/LuttyCore/Record/` and consumed by `LiveCompositor` like any other source.
- Route A renders offscreen with `WKWebView` snapshotting/`CADisplayLink`-driven capture into an `IOSurface`, throttled to the project frame rate, with a private data store per project so teaching logins persist only where the project keeps them — and are listed in the project so they can be forgotten.
- Route B (if chosen) ships as a separate signed extension plus a loopback-only receiver; capture starts only from an explicit click in the tab, the receiver refuses non-loopback peers, and the session token rotates per recording.

## Implementation sketch

### New files

- `Sources/LuttyCore/Record/BrowserSource.swift` — source model, role and manifest entries.
- `Sources/LuttyApp/Record/BrowserSourceHost.swift` — Route A `WKWebView` host and frame pump; Route B receiver if that stage is approved.

### Existing files to change

- `Sources/LuttyApp/Record/RecordWorkspace.swift`, `CompositeWorkspace.swift`, `StreamWorkspace.swift` — add/select browser sources beside display/window/application.
- `Sources/LuttyCore/Composite/CompositeLayout.swift` — `.browser` source role in layouts and scenes.

## CLI contract sketch

```sh
lutty-cli record sources list            # gains browser sources
lutty-cli record plan --browser-url URL --folder PATH
```

## Verification sketch

- A local test page with a frame counter and audio blip proves frame timing and audio sync against the shared clock for the chosen route.
- The composited browser slot matches the source pixels at 1:1 (no double scaling) at project sizes 720p/1080p.
- Route B only: the receiver rejects a second local process presenting a wrong token, and capture stops when the tab closes.

## Stages (if promoted)

0. **Spike and decision:** half-day prototypes of both routes against the owner's real teaching pages; pick one (or A now, B later) with the owner.
1. Browser source in Capture/Composite/Stream for the chosen route.
2. Interaction forwarding and page-audio track.

## Dependencies

[Plan 80](80-composite-NEXT.md) source/layout model, [Plan 82](82-record.md) Capture and session manifest, [Plan 83](83-stream-NEXT.md) live compositor, [Plan 89](89-record-live-screen-share-and-layout-studio-NEXT.md) screen-source selection UX.

## Risks and open questions

- Route B's Chrome Web Store review and Manifest V3 churn are ongoing costs, not one-off work.
- Embedded web views and tab capture both raise the "am I showing a logged-in page?" stakes; whichever route lands should reuse the legibility/privacy wording from plans 119 and 12 rather than inventing new warnings.
- Revisit trigger: if teaching from logged-in web apps becomes a weekly need that the detach-tab-to-window workaround handles badly, promote this plan and run stage 0.
