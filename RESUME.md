# Resume: Plan 188 (Pick, Look, Send)

Stopped by the owner on 23 December 2026. All four parts are on `main`, and the full tests passed there (720 Swift, 151 command-line). Details: `Plans/188-pick-look-send-NEXT.md`, "Where it stands now".

## To do
1. **UNTESTED code on `main`:** the last edits of `plan-188-polish` were merged at the owner's request without being compiled or tested. They are in `CullController.swift` (Cull's counts) and `FinishView.swift` (the folder name in Style & Send). If the app does not build, look there first. Then run `Scripts/dev build` and `Scripts/dev test`.
2. **Window busy for 0.1 to 0.4 s on each step in Cull.** Photos show in about 0.05 s, but the window is laid out again each time. Profile with `Scripts/dev build --debug-info dwarf --no-strip` and `benchmark_picking.py --keep DIR`.
3. **RAW at about 3 a second** still skips 2 or 3 photos of 24.
4. **Style & Send tiles** change colour slightly when the exact picture arrives.
5. **Not looked at on screen:** Cull's new inspector, hold Z, Check, a narrow window, VoiceOver, Stop, Retry and Share.
6. **Real camera, needs the owner:** choosing, scoring, Style Photos and pulling the cable, in both USB modes.

## Rules
- Only the coordinator opens Lutty, and only on a tested build. Subagents never do.
- Finished worktrees can go once checked: `t3/camera-stars-cull-bursts`, `t3/camera-desk-pick-cards`, `t3/instant-picture-previews`, `t3/d52968e1`. All are merged.
