import AppKit
import Foundation
import LuttyCore
import SwiftUI

/// Profile Grid ordering, Reel Cover editing & export, Post Notes persistence/undo, and Phone Handoff helpers
/// (Plans 86 & 88).
@MainActor
extension Workspace {
    // MARK: Profile Grid (Plan 86)

    var profileGridOrderKey: String {
        currentFolder.map { LibraryPathKey.normalizedFolderPath($0.path) } ?? "__session__"
    }

    var hasCustomProfileGridOrder: Bool {
        !(libraryGlobal.profileGridOrder?[profileGridOrderKey]?.isEmpty ?? true)
    }

    /// Selected files ordered for Profile Grid preview, applying any custom folder drag order over library order.
    var profileGridFiles: [URL] {
        _ = profileGridOrderRevision
        return ProfileGridLayout.ordered(multiPreviewFiles, customOrder: libraryGlobal.profileGridOrder?[profileGridOrderKey])
    }

    func setMultiStyle(_ style: MultiPreviewStyle) {
        changeLayout { $0.setMultiStyle(style) }
        multiPreview.layoutStyleChanged()
    }

    func toggleProfileGrid() {
        changeLayout {
            if $0.arrangement != .multi {
                $0.setArrangement(.multi)
                $0.setMultiStyle(.profileGrid)
            } else {
                $0.toggleProfileGrid()
            }
        }
        multiPreview.layoutStyleChanged()
    }

    func setProfileGridAspect(_ aspect: ProfileGridAspect) {
        changeLayout { $0.setProfileGridAspect(aspect) }
        multiPreview.layoutStyleChanged()
    }

    func reorderProfileGrid(moving source: URL, before destination: URL) {
        let current = profileGridFiles
        let reordered = ProfileGridLayout.move(current, from: source, to: destination)
        guard reordered != current else { return }
        var orders = libraryGlobal.profileGridOrder ?? [:]
        orders[profileGridOrderKey] = reordered.map { LibraryPathKey.normalizedFilePath($0.path) }
        libraryGlobal.profileGridOrder = orders
        pendingLibraryMutations.profileGridOrder = .some(libraryGlobal.profileGridOrder)
        profileGridOrderRevision += 1
        scheduleLibraryWrite()
    }

    func resetProfileGridOrder() {
        guard var orders = libraryGlobal.profileGridOrder, orders.removeValue(forKey: profileGridOrderKey) != nil else {
            return
        }
        libraryGlobal.profileGridOrder = orders.isEmpty ? nil : orders
        pendingLibraryMutations.profileGridOrder = .some(libraryGlobal.profileGridOrder)
        profileGridOrderRevision += 1
        scheduleLibraryWrite()
    }

    func relinkProfileGridOrder(from missing: URL, to replacement: URL) {
        let oldKey = LibraryPathKey.normalizedFilePath(missing.path)
        let newKey = LibraryPathKey.normalizedFilePath(replacement.path)
        guard oldKey != newKey, var orders = libraryGlobal.profileGridOrder else { return }
        var updated = false
        for (folderKey, list) in orders {
            var replaced = false
            var seen: Set<String> = []
            var nextList: [String] = []
            nextList.reserveCapacity(list.count)
            for raw in list {
                let normalized = LibraryPathKey.normalizedFilePath(raw)
                let mapped = normalized == oldKey ? newKey : raw
                if normalized == oldKey { replaced = true }
                let dedupKey = LibraryPathKey.normalizedFilePath(mapped)
                if seen.insert(dedupKey).inserted {
                    nextList.append(mapped)
                }
            }
            if replaced {
                orders[folderKey] = nextList
                updated = true
            }
        }
        guard updated else { return }
        libraryGlobal.profileGridOrder = orders
        pendingLibraryMutations.profileGridOrder = .some(libraryGlobal.profileGridOrder)
        profileGridOrderRevision += 1
        scheduleLibraryWrite()
    }

    // MARK: Reel Cover (Plan 86)

    var currentReelCoverResolved: ReelCover.ResolvedTime? {
        guard isVideo else { return nil }
        let cover = grade.reelCover ?? ReelCover(timeSeconds: 0)
        return cover.resolvedTime(in: grade.timeline, sourceDuration: sourceDuration)
    }

    func setReelCoverToPlayhead() {
        guard isVideo, selection != nil else { return }
        let time = max(0, playhead)
        let sourceTime = grade.timeline.sourceTime(at: time, sourceDuration: sourceDuration)
        let offset = grade.reelCover?.gridOffset ?? 0
        var next = grade
        next.reelCover = ReelCover(timeSeconds: time, sourceTimeSeconds: sourceTime, gridOffset: offset)
        edit("Set Reel Cover", scope: .timeline, grade: next)
        exportReelCover = true
        status = "Reel cover set to \(Self.formatCoverTime(time))."
    }

    func setReelCover(timeSeconds: Double, gridOffset: Double? = nil) {
        guard isVideo, selection != nil, timeSeconds.isFinite else { return }
        let clamped = max(0, timeSeconds)
        let sourceTime = grade.timeline.sourceTime(at: clamped, sourceDuration: sourceDuration)
        let offset = gridOffset ?? grade.reelCover?.gridOffset ?? 0
        var next = grade
        next.reelCover = ReelCover(timeSeconds: clamped, sourceTimeSeconds: sourceTime, gridOffset: offset)
        edit("Set Reel Cover", scope: .timeline, grade: next)
    }

    func setReelCoverGridOffset(_ offset: Double) {
        guard isVideo, selection != nil, offset.isFinite else { return }
        let clamped = min(1, max(-1, offset))
        var next = grade
        if var cover = next.reelCover {
            guard abs(cover.gridOffset - clamped) > 0.0001 else { return }
            cover.gridOffset = clamped
            next.reelCover = cover
            // Mutate directly without editIntent so continuousEditKey + sliderGesture coalesce a drag into one Undo/Automation step.
            grade = next
        } else {
            let time = max(0, playhead)
            let sourceTime = grade.timeline.sourceTime(at: time, sourceDuration: sourceDuration)
            next.reelCover = ReelCover(timeSeconds: time, sourceTimeSeconds: sourceTime, gridOffset: clamped)
            edit("Adjust Reel Cover", scope: .timeline, grade: next)
        }
    }

    func clearReelCover() {
        guard isVideo, grade.reelCover != nil else { return }
        var next = grade
        next.reelCover = nil
        edit("Clear Reel Cover", scope: .timeline, grade: next)
        exportReelCover = false
        status = "Reel cover cleared."
    }

    func jumpToReelCover() {
        guard isVideo, let resolved = currentReelCoverResolved else { return }
        scrub(to: resolved.editedSeconds, precise: true)
    }

    func exportReelCoverOnly() {
        guard let source = selection, isVideo else { return }
        let directory = mainExportDestination ?? defaultExportDirectory(for: source, batch: false)
        let stem = source.deletingPathExtension().lastPathComponent + "__" + Self.exportPresetFilenameSlug(activeExportPresetID)
        let videoPlaceholder = directory.appending(path: "\(stem).mp4")
        let destination = ReelCover.coverDestination(for: videoPlaceholder, reserving: reservedExportDestinations)
        activeCoverExportDestinations.insert(destination)
        var decision = resolvedGrade(for: source)
        if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
        if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            decision.textTokenContext = textTokenContext(for: source)
        }
        let exportGrade = decision
        let preset = activeExportPresetID
        let aspect = exportAspect.rawValue
        let includeLocation = exportLocation
        let settings = exportSettings(for: source, includeCarouselSplit: false)
        let jobID = jobs.start("Export Reel Cover", kind: .export, detail: destination.lastPathComponent)
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try await ReelCover.exportCover(
                    from: source,
                    grade: exportGrade,
                    to: destination,
                    preset: preset,
                    aspect: aspect,
                    includeLocation: includeLocation,
                    settings: settings
                )
                await MainActor.run {
                    guard let self else { return }
                    self.activeCoverExportDestinations.remove(destination)
                    self.lastCompletedExportOutputs = [result.destination]
                    let summary = (["Exported cover \(result.destination.lastPathComponent)"] + result.warnings).joined(separator: " · ")
                    self.jobs.finish(jobID, detail: summary)
                    self.status = summary
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.activeCoverExportDestinations.remove(destination)
                    self.jobs.finish(jobID, state: .failed, detail: error.localizedDescription)
                    self.status = error.localizedDescription
                }
            }
        }
    }

    private static func formatCoverTime(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }

    // MARK: Post Notes (Plan 88)

    func postNotes(for file: URL) -> PostNotes {
        _ = postNotesRevision
        let key = LibraryPathKey.normalizedFilePath(file.path)
        return librarySlice.postNotes[key] ?? PostNotes()
    }

    var currentPostNotes: PostNotes {
        selection.map(postNotes(for:)) ?? PostNotes()
    }

    @discardableResult
    func setPostNotes(_ notes: PostNotes, for file: URL? = nil, coalescingKey: String? = nil) -> Bool {
        guard let target = (file ?? selection)?.standardizedFileURL else { return false }
        let before = postNotes(for: target)
        guard before != notes else { return false }
        let label = (notes.caption.isEmpty && notes.altText.isEmpty) ? "Clear Post Notes" : "Edit Post Notes"
        let change = EditHistoryNoteChange(media: target, before: before, after: notes)
        guard editHistory.record([change], label: label, scope: .media, coalescingKey: coalescingKey) else {
            return false
        }
        persistPostNotes(notes, for: target)
        return true
    }

    func applyHistoryNotes(_ notesByURL: [URL: PostNotes]) {
        guard !notesByURL.isEmpty else { return }
        for (url, notes) in notesByURL {
            persistPostNotes(notes, for: url.standardizedFileURL, scheduleWrite: false)
        }
    }

    func relinkPostNotes(from missing: URL, to replacement: URL) {
        let sourceKey = LibraryPathKey.normalizedFilePath(missing.path)
        let destKey = LibraryPathKey.normalizedFilePath(replacement.path)
        guard sourceKey != destKey else { return }
        if let existing = librarySlice.postNotes.removeValue(forKey: sourceKey) {
            if librarySlice.postNotes[destKey] == nil {
                librarySlice.postNotes[destKey] = existing
                pendingLibraryMutations.setPostNotes(existing, forFilePath: destKey)
            }
            pendingLibraryMutations.setPostNotes(PostNotes(), forFilePath: sourceKey)
            loadedLibraryFiles.insert(destKey)
            postNotesRevision += 1
        } else {
            pendingLibraryMutations.removePostNotes(forFilePath: sourceKey)
        }
    }

    private func persistPostNotes(_ notes: PostNotes, for file: URL, scheduleWrite: Bool = true) {
        let key = LibraryPathKey.normalizedFilePath(file.path)
        if notes.caption.isEmpty && notes.altText.isEmpty {
            librarySlice.postNotes.removeValue(forKey: key)
        } else {
            librarySlice.postNotes[key] = notes
        }
        pendingLibraryMutations.setPostNotes(notes, forFilePath: key)
        loadedLibraryFiles.insert(key)
        postNotesRevision += 1
        if scheduleWrite { scheduleLibraryWrite() }
    }

    func clearPostNotes(for file: URL? = nil) {
        _ = setPostNotes(PostNotes(), for: file)
    }

    @discardableResult
    func copyCaptionToPasteboard(for file: URL? = nil) -> Bool {
        guard let target = file ?? selection else { return false }
        let caption = postNotes(for: target).caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !caption.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(caption, forType: .string)
        status = "Caption copied to clipboard."
        return true
    }

    @discardableResult
    func copyAltTextToPasteboard(for file: URL? = nil) -> Bool {
        guard let target = file ?? selection else { return false }
        let altText = postNotes(for: target).altText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !altText.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(altText, forType: .string)
        status = "Alt text copied to clipboard."
        return true
    }

    /// Finished output URLs from the most recent completed export (or group), filtered to files still on disk.
    var lastShareableExportOutputs: [URL] {
        if !lastCompletedExportOutputs.isEmpty {
            return ShareButton.shareableOutputs(finished: true, outputs: lastCompletedExportOutputs)
        }
        guard let lastDone = exportJobs.last(where: { $0.status == .done }) else { return [] }
        if let groupID = lastDone.groupID {
            let groupJobs = exportJobs.filter { $0.groupID == groupID }
            let allDone = !groupJobs.isEmpty && groupJobs.allSatisfy { $0.status == .done }
            let outputs = groupJobs.flatMap { job in
                job.carouselSplitOutputs.isEmpty ? [job.destination] : job.carouselSplitOutputs
            }
            return ShareButton.shareableOutputs(finished: allDone, outputs: outputs)
        }
        var outputs = lastDone.carouselSplitOutputs.isEmpty ? [lastDone.destination] : lastDone.carouselSplitOutputs
        if let cover = lastDone.coverOutput { outputs.append(cover) }
        return ShareButton.shareableOutputs(finished: true, outputs: outputs)
    }

    func shareLastExportOutputs() {
        let outputs = lastShareableExportOutputs
        guard !outputs.isEmpty else {
            status = "No finished export to share."
            return
        }
        ShareButton.present(urls: outputs)
    }
}
