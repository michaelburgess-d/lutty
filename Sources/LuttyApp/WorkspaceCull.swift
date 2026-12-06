import Foundation
import LuttyCore

/// Cull mode's commands (plan 51): the mode switch, bulk actions, group marks, auto-advance, group stepping and the
/// hand-offs to Batch and Export. Marks go through `applyMarkChanges`, so each command is one undo step and is never
/// recorded by Automation; the CLI's `media cull auto-pick|reject-flagged` make the same changes.
@MainActor
extension Workspace {
    /// Cull mode is on and Media is showing it.
    var cullActive: Bool { page == .media && cull.isCullMode }

    func setCullMode(_ on: Bool) {
        guard cull.isCullMode != on else { return }
        cull.isCullMode = on
        guard on else { return }
        page = .media
        // Entering Cull opens its section, as a choice the person made; Reset UI collapses it again.
        LuttySectionRegistry.open("media.cull")
        if selection == nil, let first = cull.tiles(for: visibleMedia).first?.url ?? visibleMedia.first {
            chooseMedia(first, modifiers: [])
        }
        tutorials.perform(.cullEnter)
    }

    func toggleCullMode() { setCullMode(!cull.isCullMode) }

    /// Batch's Cull Folder…: Media in Cull mode, opening a folder first when the library is empty.
    func cullFolder() {
        if media.isEmpty { openFolder() }
        setCullMode(true)
        page = .media
    }

    // MARK: Bulk and group marks

    /// Auto-Pick Best in Groups: each burst's best becomes Pick and the others Reject. Marked files keep their
    /// mark, as `media cull auto-pick` without `--overwrite`.
    func cullAutoPick() {
        let changes = CullActions.autoPickChanges(groups: cull.groups, existingMarks: { workflow.mark(for: $0) })
        guard !changes.isEmpty else {
            reportWorkflowStatus(cull.groups.isEmpty ? "No burst groups detected." : "Every burst is already marked.")
            return
        }
        if applyMarkChanges(changes, label: "Auto-Pick Best in Groups") {
            let picks = changes.values.count { $0 == .pick }
            let rejects = changes.count - picks
            reportWorkflowStatus("Auto-picked \(picks) best \(picks == 1 ? "shot" : "shots"), rejected \(rejects) — ⌘Z restores them")
            if picks > 0 { tutorials.perform(.mark(.pick)) }
        }
    }

    /// Reject Flagged: unmarked files with any of `issues` become Reject, as `media cull reject-flagged`.
    func cullRejectFlagged(_ issues: Set<CullIssue>, label: String) {
        let changes = CullActions.rejectFlaggedChanges(urls: media, analyses: cull.analyses, issues: issues,
                                                       existingMarks: { workflow.mark(for: $0) })
        guard !changes.isEmpty else {
            reportWorkflowStatus("No unmarked shots with those issues.")
            return
        }
        if applyMarkChanges(changes, label: label) {
            let noun = (issues == CullActions.defaultRejectIssues || issues == [.blurry]) ? "blurry" : "flagged"
            let count = changes.count
            reportWorkflowStatus("Rejected \(count) \(noun) \(count == 1 ? "shot" : "shots") — ⌘Z restores \(count == 1 ? "it" : "them")")
        }
    }

    func cullPickBest(inGroupOf url: URL) {
        guard let group = cull.group(for: url) else { return }
        let changes = CullBrowsing.pickBestChanges(group: group, existingMarks: { workflow.mark(for: $0) })
        if applyMarkChanges(changes, label: "Pick Best in Group") {
            reportWorkflowStatus("Marked the best shot Pick")
            tutorials.perform(.mark(.pick))
        }
    }

    func cullRejectOthers(keeping url: URL) {
        guard let group = cull.group(for: url) else { return }
        let changes = CullBrowsing.rejectOthersChanges(group: group, keeping: url,
                                                       existingMarks: { workflow.mark(for: $0) })
        if applyMarkChanges(changes, label: "Reject Others in Group") {
            reportWorkflowStatus("Rejected \(changes.count) other shot\(changes.count == 1 ? "" : "s") in the group")
        }
    }

    // MARK: Hand-offs

    var pickCount: Int { cull.summary.picks }

    /// Idle Cull identity string for the info area (`UX-092` / `UX-132`), ready for Batch 2 wiring in `StatusTrayModel`.
    var cullReviewProgressSummary: String {
        let summary = cull.summary
        let reviewed = summary.picks + summary.rejects
        let total = reviewed + summary.unreviewed
        return "Cull · \(reviewed) of \(total) reviewed"
    }

    /// Whether any filter hides files in the current view, including Cull's filter while in Cull mode
    /// and Compose › Composite's "In Composite only" filter.
    var activeFiltersIncludeCull: Bool {
        libraryFiltersActive
            || (cullActive && cull.filter != .all)
            || (traySelectorRole == .compositeSources && recordTrayState.filterInCompositeOnly)
    }

    /// Clears library filters, resets the Cull filter to All, and clears Record › Composite's filter (`UX-036`).
    func clearAllMediaFilters() {
        clearLibraryFilters()
        if cull.filter != .all { cull.filter = .all }
        if recordTrayState.filterInCompositeOnly { recordTrayState.filterInCompositeOnly = false }
    }

    /// The files currently shown in the active media view: Cull's active tiles (including expanded stack members)
    /// while in Cull mode on Media, stacked clip-version tiles when version stacks are active, otherwise `visibleMedia`.
    var shownMedia: [URL] {
        if cullActive {
            return cull.tiles(for: visibleMedia).map(\.url)
        }
        if versionStacksActive {
            return versionStackedURLs(for: visibleMedia)
        }
        return visibleMedia
    }

    /// Select N Picks for Batch: the selection becomes every pick, then Batch opens.
    func selectPicksForBatch() {
        selectPicks()
        page = .batch
        tutorials.perform(.cullSelectPicks)
    }

    /// Export N Picks…: Export with Picked Media as its scope.
    func exportPicks() {
        exportScope = .picked
        if selection == nil, let first = media.first(where: { workflow.mark(for: $0) == .pick }) {
            chooseMedia(first, modifiers: [])
        }
        page = .export
    }

    // MARK: Navigation

    /// Auto-advance after P, X or U on the file in the preview (`afterMarkingCurrent`).
    func cullAfterMarking(_ mark: MediaMark, targets: Set<URL>) {
        _ = mark
        guard cullActive, cull.autoAdvance, let current = selection, targets.count == 1,
              targets.first?.standardizedFileURL == current.standardizedFileURL,
              let next = CullBrowsing.advanceTarget(from: current, tiles: cull.tiles(for: visibleMedia),
                                                    membership: cull.membership) else { return }
        chooseMedia(next, modifiers: [])
    }

    /// Arrow keys in Cull mode follow the filter and collapsed stacks. False when Cull mode does not apply.
    func navigateCull(by direction: Int, extending: Bool) -> Bool {
        guard cullActive, let current = selection else { return false }
        let tiles = cull.tiles(for: visibleMedia)
        if let next = CullBrowsing.advanceTarget(from: current, tiles: tiles, membership: cull.membership,
                                                 step: direction) {
            chooseMedia(next, modifiers: extending ? .shift : [])
        }
        return true
    }

    /// ⌥← / ⌥→: the previous or next shot in the current burst, opening its stack. Follows the expanded stack's
    /// display order when stacks are on, and skips members hidden by the Cull filter.
    func stepInCullGroup(_ step: Int) {
        guard let current = selection, let group = cull.group(for: current),
              let target = CullBrowsing.stepInGroup(from: current, group: group, order: visibleMedia,
                                                    headFirst: cull.stacksEnabled, include: cull.includes, step: step)
        else { return }
        let key = CullBrowsing.groupKey(group)
        if cull.stacksEnabled, !cull.expandedGroups.contains(key) { cull.expandedGroups.insert(key) }
        chooseMedia(target, modifiers: [])
    }

    var canCompareWithBest: Bool {
        guard !multiPreviewEffective, let current = selection, let group = cull.group(for: current) else { return false }
        return group.bestURL != current
    }

    func toggleCompareWithBest() {
        cull.compareWithBest = cull.compareWithBest ? false : canCompareWithBest
    }

    func toggleFaceLoupe() {
        let visible = selection.map(cullLoupeVisible) ?? false
        let next = CullBrowsing.toggledLoupe(current: selection, showLoupe: cull.showFaceLoupe,
                                             dismissed: cull.loupeDismissed, visible: visible)
        cull.showFaceLoupe = next.showLoupe
        cull.loupeDismissed = next.dismissed
    }

    /// Why the loupe opens on its own for `url`: eyes closed or a soft primary face.
    func cullLoupeAutoReason(_ url: URL) -> String? {
        CullBrowsing.loupeAutoReason(cull.analyses[url])
    }

    /// Whether the Eye Loupe shows for `url`.
    func cullLoupeVisible(_ url: URL) -> Bool {
        CullBrowsing.loupeVisible(url, analysis: cull.analyses[url], isStill: GradeEngine.isStill(url),
                                  showLoupe: cull.showFaceLoupe, dismissed: cull.loupeDismissed)
    }

    // MARK: Shortcuts

    func canPerformCullShortcut(_ action: ShortcutAction) -> Bool {
        switch action {
        case .toggleCullMode: page == .media
        case .toggleGroupStacks, .toggleCullOverlay: cullActive
        case .toggleFaceLoupe: cullActive && selection != nil
        case .compareGroupBest: cullActive && (cull.compareWithBest || canCompareWithBest)
        case .previousInGroup, .nextInGroup: cullActive && selection.flatMap(cull.group(for:)) != nil
        default: false
        }
    }

    func cullShortcutUnavailableReason(_ action: ShortcutAction) -> String {
        guard cull.isCullMode else { return "Only in Cull mode" }
        return switch action {
        case .compareGroupBest:
            if multiPreviewEffective {
                "Only in single preview"
            } else {
                selection.flatMap(cull.group(for:)) == nil ? "Needs a shot in a burst group" : "Already the best in its group"
            }
        case .previousInGroup, .nextInGroup: "Needs a shot in a burst group"
        default: "Needs selected media"
        }
    }

    func performCullShortcut(_ action: ShortcutAction) {
        switch action {
        case .toggleCullMode: toggleCullMode()
        case .toggleGroupStacks: cull.stacksEnabled.toggle()
        case .toggleFaceLoupe: toggleFaceLoupe()
        case .toggleCullOverlay: cull.showOverlay.toggle()
        case .compareGroupBest: toggleCompareWithBest()
        case .previousInGroup: stepInCullGroup(-1)
        case .nextInGroup: stepInCullGroup(1)
        default: break
        }
    }
}
