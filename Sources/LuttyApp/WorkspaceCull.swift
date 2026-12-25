import Foundation
import LuttyCore

/// Cull mode's commands (plan 51): the mode switch, bulk actions, group marks, auto-advance, group stepping and the
/// hand-offs to Batch and Export. Marks go through `applyMarkChanges`, so each command is one undo step and is never
/// recorded by Automation; the CLI's `media cull auto-pick|suggest|reject-flagged` make the same changes.
@MainActor
extension Workspace {
    /// Cull mode is on and Media is showing it.
    var cullActive: Bool { page == .media && cull.isCullMode }

    func setCullMode(_ on: Bool) {
        guard cull.isCullMode != on else { return }
        cull.isCullMode = on
        guard on else { return }
        if collectionsLoaded { collections.close() }
        if clipsLoaded { clips.close() }
        page = .media
        // Entering Cull opens its section, as a choice the person made; Reset UI collapses it again.
        LuttySectionRegistry.open("media.cull")
        // The piles sort by mark, and Cull has no control for another mark filter.
        if workflow.mediaMarkFilter != nil { workflow.mediaMarkFilter = nil }
        // Everything is decided already, so there is nothing to ask.
        if cull.filter == .unreviewed, cull.tiles(for: visibleMedia).isEmpty { cull.filter = .all }
        showPictureOfCullPile()
        tutorials.perform(.cullEnter)
    }

    func toggleCullMode() { setCullMode(!cull.isCullMode) }

    /// Batch's Cull Folder…: Media in Cull mode, opening a folder first when the library is empty.
    func cullFolder() {
        if media.isEmpty { openFolder() }
        setCullMode(true)
        page = .media
    }

    /// Puts the first picture of the pile on screen when the one in view is not in it.
    func showPictureOfCullPile() {
        guard cullActive else { return }
        let tiles = cull.tiles(for: visibleMedia)
        if let selection, tiles.contains(where: { $0.url == selection }) { return }
        if let first = tiles.first { chooseMedia(first.url, modifiers: []) }
    }

    // MARK: Bulk and group marks

    /// Suggest Ten Photos, as `media cull suggest`. Gives up to ten varied, sharp photos five stars
    /// in one undo step, keeping any existing five-star photos and showing the ★5 pile.
    func cullSuggestPhotos() {
        guard !cull.progress.running else {
            reportWorkflowStatus("Still checking pictures.")
            return
        }
        let existingPicks = cull.summary.pickedPhotos
        if existingPicks >= CullActions.defaultSuggestCount {
            reportWorkflowStatus(
                "You already have \(existingPicks == CullActions.defaultSuggestCount ? "ten" : "\(existingPicks)") five-star photos."
            )
            return
        }
        let changes = cull.suggestPhotoChanges()
        guard !changes.isEmpty else {
            reportWorkflowStatus(existingPicks == 0 ? "No good photos to suggest." : "No other distinct photos to suggest.")
            return
        }
        if applyMarkChanges(changes, label: "Suggest Ten Photos") {
            cull.filter = .picks
            if let selection, workflow.mark(for: selection) != .pick,
               let firstNew = pictures.first(where: { changes[$0] == .pick }) {
                chooseMedia(firstNew, modifiers: [])
            } else {
                showPictureOfCullPile()
            }
            let added = changes.count
            let total = existingPicks + added
            let noun = added == 1 ? "1 photo" : "\(added) photos"
            if total == CullActions.defaultSuggestCount {
                if existingPicks > 0 {
                    reportWorkflowStatus("Gave \(noun) five stars, to make ten. Reject one and press again for another.")
                } else {
                    reportWorkflowStatus("Gave \(noun) five stars. Reject one and press again for another.")
                }
            } else if existingPicks > 0 {
                reportWorkflowStatus("Gave \(noun) five stars (\(total) of ten). Press ⌘Z to undo.")
            } else {
                reportWorkflowStatus("Gave \(noun) five stars. Press ⌘Z to undo.")
            }
            tutorials.perform(.mark(.pick))
        }
    }

    /// Five Stars for the Best of Each Burst, as `media cull auto-pick`. A burst with a five-star picture is settled and
    /// stays as it is, and the other pictures of a burst are not rejected.
    func cullAutoPick() {
        let changes = cull.autoPickChanges()
        guard !changes.isEmpty else {
            reportWorkflowStatus(cull.groups.isEmpty ? "No bursts found." : "Every burst is settled already.")
            return
        }
        if applyMarkChanges(changes, label: "Five Stars for the Best of Each Burst") {
            reportWorkflowStatus("Gave the best of \(changes.count == 1 ? "1 burst" : "\(changes.count) bursts") five stars. Press ⌘Z to undo.")
            tutorials.perform(.mark(.pick))
        }
    }

    /// Rejects pictures without a mark that have any of `issues`, as `media cull reject-flagged`.
    func cullRejectFlagged(_ issues: Set<CullIssue>, label: String) {
        let changes = CullActions.rejectFlaggedChanges(urls: pictures, analyses: cull.analyses, issues: issues,
                                                       existingMarks: { workflow.mark(for: $0) })
        guard !changes.isEmpty else {
            reportWorkflowStatus("Nothing to reject. Pictures you already decided on keep their mark.")
            return
        }
        if applyMarkChanges(changes, label: label) {
            reportWorkflowStatus("Rejected \(changes.count == 1 ? "1 picture" : "\(changes.count) pictures"). Press ⌘Z to undo.")
        }
    }

    func cullPickBest(inGroupOf url: URL) {
        guard let group = cull.group(for: url) else { return }
        let changes = CullBrowsing.pickBestChanges(group: group, existingMarks: { workflow.mark(for: $0) })
        if applyMarkChanges(changes, label: "Five Stars for the Best") {
            reportWorkflowStatus("Gave the best of the burst five stars.")
            tutorials.perform(.mark(.pick))
        }
    }

    func cullRejectOthers(keeping url: URL) {
        guard let group = cull.group(for: url) else { return }
        let changes = CullBrowsing.rejectOthersChanges(group: group, keeping: url,
                                                       existingMarks: { workflow.mark(for: $0) })
        if applyMarkChanges(changes, label: "Reject the Rest of the Burst") {
            reportWorkflowStatus("Rejected the other \(changes.count == 1 ? "picture" : "\(changes.count) pictures") of the burst.")
        }
    }

    // MARK: Hand-offs

    /// "Cull · 12 left to review", for the info area.
    var cullReviewProgressSummary: String {
        let left = cull.summary.review
        return left == 0 ? "Cull · Nothing left to review" : "Cull · \(left) left to review"
    }

    /// Whether any filter hides files in the current view, including Cull's quiet lists while in Cull mode
    /// and Compose › Composite's "In Composite only" filter. The three piles are places to work, not filters.
    var activeFiltersIncludeCull: Bool {
        libraryFiltersActive
            || (cullActive && cull.filter.pile == nil)
            || (traySelectorRole == .compositeSources && recordTrayState.filterInCompositeOnly)
    }

    /// Clears library filters, leaves Cull's quiet lists for To Review, and clears Record › Composite's filter (`UX-036`).
    func clearAllMediaFilters() {
        clearLibraryFilters()
        if cull.filter.pile == nil { cull.filter = .unreviewed }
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

    /// Style N Photos: the finishing screen with every five-star picture.
    func styleCullPicks() {
        openFinish()
        tutorials.perform(.cullSelectPicks)
    }

    /// Select N for Batch: the selection becomes every five-star file, then Batch opens.
    func selectPicksForBatch() {
        selectPicks()
        page = .batch
    }

    /// Export N…: Export with the five-star files, for this export only.
    func exportPicks() {
        useExportScopeOnce(.picked)
        if selection == nil, let first = pickedMedia.first {
            chooseMedia(first, modifiers: [])
        }
        page = .export
    }

    // MARK: Navigation

    /// Marks the picture in view in full-size Cull. Rejecting a burst that isn't open rejects all of it. Five stars and
    /// Reject move on to the next picture that still needs a decision, unless `stays`.
    func markInCull(_ mark: MediaMark, stays: Bool) {
        guard let current = selection else { return }
        let files = visibleMedia
        let targets = Set(cull.targets(mark, on: current, in: files))
        let next = stays || mark == .unmarked || !cull.autoAdvance ? nil
            : cull.next(after: current, marking: mark, targets: targets, in: files)
        let changed = targets.count { workflow.mark(for: $0) != mark }
        if markMedia(mark, urls: targets) { reportWorkflowStatus(LibrarySelection.markStatus(mark, changed: changed)) }
        tutorials.perform(.mark(mark))
        if let next { chooseMedia(next, modifiers: []) }
    }

    /// Space in Cull: five stars on or off, without moving on.
    func toggleFiveStars() {
        guard libraryMarksLoaded, cullActive else { return }
        if cullingFullSize {
            guard let selection else { return }
            markInCull(workflow.mark(for: selection) == .pick ? .unmarked : .pick, stays: true)
        } else {
            markCurrent(markTargets.allSatisfy { workflow.mark(for: $0) == .pick } ? .unmarked : .pick)
        }
    }

    /// Arrow keys in Cull mode follow the pile and closed bursts. False when Cull mode does not apply.
    func navigateCull(by direction: Int, extending: Bool) -> Bool {
        guard cullActive, let current = selection else { return false }
        let tiles = cull.tiles(for: visibleMedia)
        // A picture opened from elsewhere may not be in the pile. The keys then go to its first one.
        let isListed = tiles.contains { $0.url == current } || cull.group(for: current).map(CullBrowsing.groupKey)
            .map { key in tiles.contains { $0.groupKey == key && $0.isStackHead } } == true
        let next = isListed
            ? CullBrowsing.advanceTarget(from: current, tiles: tiles, membership: cull.membership, step: direction)
            : tiles.first?.url
        if let next { chooseMedia(next, modifiers: extending ? .shift : []) }
        return true
    }

    /// ⌥← / ⌥→: the previous or next picture in the current burst, opening it. Pictures the pile leaves out are skipped.
    func stepInCullGroup(_ step: Int) {
        guard let current = selection, let group = cull.group(for: current) else { return }
        let files = visibleMedia
        guard let target = CullBrowsing.stepInBurst(
            from: current, rows: cull.row(of: current, in: files).map { [$0] } ?? [], group: group,
            order: cull.tiles(for: files, stacksEnabled: false).map(\.url), step: step) else { return }
        let key = CullBrowsing.groupKey(group)
        if cull.stacksEnabled, !cull.expandedGroups.contains(key) { cull.expandedGroups.insert(key) }
        chooseMedia(target, modifiers: [])
    }

    /// Where `url` is in its burst, as ⌥← and ⌥→ walk it: "Best of 6" or "3 of 6". Nil outside a burst.
    func cullBurstPosition(_ url: URL) -> String? {
        guard let group = cull.group(for: url) else { return nil }
        let files = visibleMedia
        let members = CullBrowsing.burstMembers(around: url, rows: cull.row(of: url, in: files).map { [$0] } ?? [], group: group,
                                                order: cull.tiles(for: files, stacksEnabled: false).map(\.url))
        guard members.count > 1, let index = members.firstIndex(of: url) else {
            return "In a burst of \(group.members.count)"
        }
        return group.bestURL == url ? "Best of \(members.count)" : "\(index + 1) of \(members.count)"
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

    func performCullShortcut(_ action: ShortcutAction) {
        switch action {
        case .toggleCullMode: toggleCullMode()
        case .toggleGroupStacks: cull.stacksEnabled.toggle()
        case .toggleFaceLoupe: toggleFaceLoupe()
        case .toggleCullOverlay: cull.showOverlay.toggle()
        case .compareGroupBest: toggleCompareWithBest()
        case .previousInGroup: stepInCullGroup(-1)
        case .nextInGroup: stepInCullGroup(1)
        case .cullPicks: cull.filter = .picks
        case .cullReview: cull.filter = .unreviewed
        case .cullAll: cull.filter = .all
        case .toggleFiveStars: toggleFiveStars()
        default: break
        }
    }
}
