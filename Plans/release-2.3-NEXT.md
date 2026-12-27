# v2.3.0 Mac release · NEXT

**27 December 2026 · Packaged locally, publication still pending.** The [release decisions](../DECISIONS.md#2-releases) keep feature work on hold. Use this checklist before starting the stream backlogs.

## Evidence so far

- Local main includes the four streams’ release fixes, Privacy Check, restrictions on sharing the original recording and the Composite title-card fix. The [changelog](../Docs/CHANGELOG.md) is ready. At review, remote main was at `a5ca8c77`, before the latest notes and title-card fix.
- The local package in `dist/releases/v2.3.0.990f4af` identifies itself as 2.3.0. The ZIP and CLI match their recorded checksums. Only planning documents changed between that source commit and the review at `b865edc4`.
- Doctor accepted CLT 27.0 and the Shared dry run resolved the right destination. A dry run skips checks and tests. The Shared build record still says 2.2.0 (687) and GitHub lists v2.2.0 as latest. No v2.3.0 tag was found.

## Before publication

- [ ] **Resolve Hide Others first.** Privacy Check and refusal of unchecked exports are on main. The [known misses](../Docs/OPEN_ISSUES.md#hiding-learners-in-a-class-recording--25-december-2026) remain. No passing one-hour result was found. Replay the [original failure](scenarios/investigation.md) and inspect the full one-hour export for exposed faces and names, including fades, swaps and brief labels. Record duration, coverage and result without private material. Keep tidied classes unshared.
  - **If safety remains unproven, refuse exports with Hide Others on.** Review and adapt the unmerged fallback `051a91d9` on `fallback-no-hide-others-export` against current main. Verify the app, queued jobs and CLI refuse even after questions are answered, that raw sharing stays blocked and that ordinary exports still work. Align Help and release notes with the behaviour shipped.
- [ ] **Close the release fixes on main.** Confirm any remaining agreed fixes with the four stream reports. Keep Shared clip history, drafts on arrival and named chapters for v2.4. Lutty Snap and computational photography wait until the freeze ends.
- [ ] **Coordinator checks the finished, tested app** with [ui-capture](../Scripts/ui-capture/README.md). Record which screens were seen and the build. Recheck Privacy Check (Show Screen and Me), Composite opening on a title card, Camera sources, Style & Send, repeated shots, Suggest Ten, Check Exposure, Shared, linked looks, selective colour and remembered tweaks. Reuse confirmed results and correct stale entries in [Open issues](../Docs/OPEN_ISSUES.md).
- [ ] **Record the four owner results** in [Open actions](../OPEN_ACTIONS.md#v230-mac-release). Keep optional hardware experiments separate.
- [ ] **Test the exact final commit.** Record the SHA and results outside the candidate tree. No complete passing record for the current head was found. The coordinator runs `Scripts/dev test all` and `Scripts/dev test cli --tier full`. If a test hangs, check for a surviving test helper and investigate the decoder stall recorded in Open issues. Repeat on any changed release commit.
- [ ] **Publish to Shared** with `Scripts/dev release shared --version v2.3.0`. Leave its built-in static, fast, media and full CLI checks enabled. Verify the installed build record, SHA and checksums. GitHub publication requires a separate owner request.
