# 146 · Edit for Me in Reel

**NEXT · L.** Offer an editable first cut inside the existing Reel storyboard. Leave the current styles, manual order, Beat Sync and direct export intact. Do not wait for the [advanced editor](150-multi-clip-editor-DEFER.md).

## Experience

Choose a selection, purpose, aspect ratio and duration. Optional inputs include a soundtrack, a spoken passage, must-use Moments and excluded files. Show a proposed opening, development and ending with durations, crop, audio choice and a short reason for each selection. Play through the actual Reel renderer. Pin a shot, range, framing, transition or sound choice. Swap a candidate, shorten a section or regenerate only unlocked sections. Show conflicts if locked content alone exceeds the budget.

## How to assemble the proposal

1. Use existing Moments, shots and cull scores first. Add [search evidence](143-shoot-search-NEXT.md) as available. Split around complete actions and sentences, reserving handles for transitions. Penalise blur, unintentional shake, poor target crops and duplicates. Respect picks, rejects and explicit ordering constraints.
2. Generate alternatives for establishing views, people, details, actions and closure. Score adjacent shots for continuity, visual variety and repetition. Keep chronological order where requested. Solve the duration including dissolves, titles and holds. Preserve significant natural sound and protect speech from beat cuts. Offer B-roll over narration only where the renderer supports the separate sound.
3. Produce a deterministic baseline from the evidence. A later optional model may propose roles and ordering from candidate IDs. Validate all ranges and constraints locally. Never let a model invent footage, modify the source or render the final movie. Keep a usable fallback without transcripts or network access.
4. Store the resolved storyboard, range IDs, seed, pinned decisions, input revisions and reasons. Commit as one reversible Reel change. Expose proposed `unify propose`, review JSON, constrained regeneration and apply in the CLI, plus Automation replay with explicit missing-source conflicts. Reopening an accepted Reel requires no inference.

## Verification

Compare the same mixed shoot under current Highlights, Beat Sync and the new proposal. Record retained choices, manual replacements, incomplete actions, repeated takes, speech cuts and time to acceptable export. Exercise an impossible target, no beat, only stills, missing files and changed source edits. Require exact preservation of pins and duration accounting to one output frame. Compare preview and final cut points via [141](141-edited-sources-and-sync-NEXT.md).
