# Follow-ups from the overhaul

Everything built, and every gap that affects someone using Lutty, is recorded elsewhere: gaps, owner questions and hardware checks in [OPEN_ISSUES.md](../../Docs/OPEN_ISSUES.md), and changes in [CHANGELOG.md](../../Docs/CHANGELOG.md). This file keeps what only matters to the next person working on this code.

## To look at on screen

The captures show each screen at rest. Nobody has clicked through these yet.

- **Focus and buttons** — The focus ring inside button styles, tooltips on disabled controls, controls dimmed twice, ⌃Return on tiles, section-header popovers attached to a `Menu`, style previews on keyboard focus.
- **Values** — Return inside the speed popover (Done is the default button), focus after typing, "Black Point" with Auto and ↺ showing.
- **Timeline** — Trimming in and out with linked audio, Escape mid-drag, bringing trimmed footage back, B held across both lanes, a shot about 30 pt wide, a trim beside a dissolve, Split Here's position, holding an arrow key on a shot edge (it reloads the timeline at each step), and losing the key release while B is held.
- **Typing on the picture** — A wrapped, outlined title at Fit and 200 %, `{date}` as one unit, Space, B and Delete while typing, each way to finish followed by one ⌘Z, and all four card fields.
- **Reels** — Play on a new Reel, an edit while playing, scrubbing and looping, the Live chip when narrow, the skipped-frames notice, Full-Quality Preview.
- **Projects** — ⌘W with a panel in front, Space under Full Keyboard Access, Escape in Full Screen Preview, cancelling and quitting a tutorial, the Batch tutorial from start to finish.
- **Export and menu bar** — Retrying and cancelling part of an export run, a read-only export folder, dropping several files on the menu bar icon with Enhance & Export, Share when the save panel stays open.
- **Failures** — The failure line, its popover and a fading result at narrow and wide widths; the Spending Limits sheet when the limits can't be read.
- **Speed** — Scrolling dense lists and a long timeline, and how fast a draft Reel renders.

## For whoever merges next

- The performance branch has `ProjectSidecarWriter`. Call its `close(packageURL)` inside `Workspace.settlePendingProjectSaves()`, before the project moves to the Trash. Test: edit, quit at once, Don't Save, relaunch; the project must not come back.
- Conflicts with 585f3de: in `PreviewOverlays.viewerZoomScale`, keep our `shown = …` line and their `ignoringSliderTicks { grade }.normalizedCrop(for:)`. Then run `Scripts/dev check --only raw_errors`.
- A capture once stopped at `photo-batch` when the app left a command unanswered for 15 s, on a heavily loaded Mac. Later captures passed that point. The cause is unknown.
