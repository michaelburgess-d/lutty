import AVFoundation
import CoreMedia
import Foundation
import LuttyCore

/// Undoable clip-version actions: picking keepers, rejecting duplicates/flagged items,
/// and committing confirmed trim ranges as `.trim` Moments on the keeper clip (plan 53).
@MainActor
extension Workspace {
    /// True when clip-version stacks are enabled outside Cull mode and at least one stack exists.
    var versionStacksActive: Bool {
        !cullActive && versions.stacksEnabled && !versions.stacks.isEmpty
    }

    /// Displayed version tiles for `urls`, honoring `mediaSections` boundaries when `mediaGroup != .none`.
    func versionStackedTiles(for urls: [URL]) -> [MediaVersionTile] {
        if let sections = mediaSections(urls) {
            return sections.flatMap { versions.tiles(for: $0.urls) }
        }
        return versions.tiles(for: urls)
    }

    /// Displayed URLs for `urls` under clip-version stacking (honoring `mediaSections` boundaries when grouped).
    func versionStackedURLs(for urls: [URL]) -> [URL] {
        guard versionStacksActive else { return urls }
        guard let sections = mediaSections(urls) else { return versions.tileURLs(for: urls) }
        return sections.flatMap { versions.tileURLs(for: $0.urls) }
    }

    func pickVersionKeeper(for url: URL) {
        guard let stack = versions.stack(for: url) else { return }
        let changes = MediaVersions.pickKeeperChanges(stack: stack, existingMarks: { workflow.mark(for: $0) })
        guard !changes.isEmpty else {
            reportWorkflowStatus("The keeper has five stars already.")
            return
        }
        if applyMarkChanges(changes, label: "Five Stars for the Keeper") {
            reportWorkflowStatus("Gave \(mediaTitle(stack.keeperURL)) five stars.")
        }
    }

    func rejectVersionDuplicates(inStackOf url: URL) {
        guard let stack = versions.stack(for: url) else { return }
        let changes = MediaVersions.rejectDuplicatesChanges(
            stack: stack,
            existingMarks: { workflow.mark(for: $0) },
            overwrite: false
        )
        guard !changes.isEmpty else {
            reportWorkflowStatus("No duplicates without a mark in this stack.")
            return
        }
        if applyMarkChanges(changes, label: "Reject Duplicates in Stack") {
            reportWorkflowStatus("Rejected \(changes.count) duplicate\(changes.count == 1 ? "" : "s") in stack.")
        }
    }

    func rejectOtherVersions(keeping url: URL) {
        guard let stack = versions.stack(for: url) else { return }
        let changes = MediaVersions.rejectOthersChanges(
            stack: stack,
            keeping: url,
            existingMarks: { workflow.mark(for: $0) },
            overwrite: false
        )
        guard !changes.isEmpty else {
            reportWorkflowStatus("No other versions without a mark in this stack.")
            return
        }
        if applyMarkChanges(changes, label: "Reject Other Versions") {
            reportWorkflowStatus("Rejected \(changes.count) other version\(changes.count == 1 ? "" : "s").")
        }
    }

    func rejectVersionFlagged(_ category: MediaVersions.FlaggedCategory) {
        let changes = MediaVersions.rejectFlaggedChanges(
            in: pictures,
            catalog: mediaCatalog.entries,
            stacks: versions.stacks,
            cullAnalyses: cull.analyses,
            category: category,
            existingMarks: { workflow.mark(for: $0) },
            overwrite: false
        )
        guard !changes.isEmpty else {
            reportWorkflowStatus("No \(category.title.lowercased()) items without a mark to reject.")
            return
        }
        let label = category == .all ? "Reject Flagged Media" : "Reject Flagged (\(category.title))"
        if applyMarkChanges(changes, label: label) {
            reportWorkflowStatus("Rejected \(changes.count) flagged item\(changes.count == 1 ? "" : "s").")
        }
    }

    func addTrimMoment(for memberURL: URL) {
        guard let stack = versions.stack(for: memberURL),
              let member = versions.member(for: memberURL),
              member.isConfirmedTrim else { return }
        let keeperURL = stack.keeperURL
        Task { [weak self] in
            guard let self, let keeperDuration = await self.resolvedKeeperDuration(for: keeperURL) else {
                self?.report(FailureText(doing: "add the trim moment", unaffected: "The clip’s moments are unchanged.",
                                         reason: "Lutty couldn’t read how long the kept clip is.", details: nil))
                return
            }
            guard self.media.contains(keeperURL) else { return }
            do {
                guard let candidate = try MediaVersions.trimMoment(for: member, keeperDuration: keeperDuration) else {
                    self.reportWorkflowStatus("No confirmed trim range available.")
                    return
                }
                var moments = self.clipMoments(for: keeperURL)
                guard !MediaVersions.hasMatchingTrimMoment(candidate, in: moments) else {
                    self.reportWorkflowStatus("A matching trim moment is already on \(self.mediaTitle(keeperURL)).")
                    return
                }
                try moments.upsert(candidate)
                self.commitMoments(moments, for: keeperURL, label: "Add Trim Moment")
                self.succeeded(doing: "add the trim moment")
                self.reportWorkflowStatus("Added trim moment to \(self.mediaTitle(keeperURL)).")
            } catch {
                self.report(error, doing: "add the trim moment", unaffected: "The clip’s moments are unchanged.")
            }
        }
    }

    func addConfirmedTrimMoments(inStackOf url: URL) {
        guard let stack = versions.stack(for: url) else { return }
        let trims = versions.confirmedTrimMembers(in: stack)
        guard !trims.isEmpty else {
            reportWorkflowStatus("No confirmed trims in this stack.")
            return
        }
        let keeperURL = stack.keeperURL
        Task { [weak self] in
            guard let self, let keeperDuration = await self.resolvedKeeperDuration(for: keeperURL) else {
                self?.report(FailureText(doing: "add the trim moment", unaffected: "The clip’s moments are unchanged.",
                                         reason: "Lutty couldn’t read how long the kept clip is.", details: nil))
                return
            }
            guard self.media.contains(keeperURL) else { return }
            do {
                var moments = self.clipMoments(for: keeperURL)
                var added = 0
                for member in trims {
                    guard let candidate = try MediaVersions.trimMoment(for: member, keeperDuration: keeperDuration),
                          !MediaVersions.hasMatchingTrimMoment(candidate, in: moments) else { continue }
                    try moments.upsert(candidate)
                    added += 1
                }
                guard added > 0 else {
                    self.reportWorkflowStatus("All confirmed trim moments are already on \(self.mediaTitle(keeperURL)).")
                    return
                }
                let label = added == 1 ? "Add Trim Moment" : "Add Confirmed Trim Moments"
                self.commitMoments(moments, for: keeperURL, label: label)
                self.succeeded(doing: "add the trim moment")
                self.reportWorkflowStatus("Added \(added) trim moment\(added == 1 ? "" : "s") to \(self.mediaTitle(keeperURL)).")
            } catch {
                self.report(error, doing: "add the trim moment", unaffected: "The clip’s moments are unchanged.")
            }
        }
    }

    private func resolvedKeeperDuration(for keeperURL: URL) async -> CMTime? {
        if selection?.standardizedFileURL == keeperURL.standardizedFileURL, isSourceDurationReady {
            return sourceDurationTime
        }
        if let seconds = mediaCatalog.metadata(for: keeperURL)?.duration, seconds.isFinite, seconds > 0 {
            return CMTime(seconds: seconds, preferredTimescale: 600)
        }
        let asset = AVURLAsset(url: keeperURL)
        if let loaded = try? await asset.load(.duration), loaded.isNumeric, loaded > .zero {
            return loaded
        }
        return nil
    }
}
