import AppKit
import Foundation
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject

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

    /// True when Profile Grid should render virtual Panorama Split tiles for the current single photo (Plan 117 §2.3).
    var showsPanoramaSplitProfileGrid: Bool {
        layout.arrangement == .multi
            && layout.multiStyle == .profileGrid
            && !singleCanvasToolActive
            && isCarouselSplitActive
            && currentCarouselSplitPlan != nil
            && selection != nil
            && !isVideo
    }

    /// Opens the Profile Grid preview directly from Export › Carousel, Export › Reel Cover, or the stage Guides HUD.
    func openProfileGridPreview() {
        if !isCarouselSplitActive {
            let scoped = exportScopedURLs(for: exportScope)
            if scoped.count >= 2 {
                batchSelection = Set(scoped)
            } else if batchSelection.count < 2, visibleMedia.count >= 2 {
                var initial = Array(visibleMedia.prefix(9))
                if let current = selection, !initial.contains(current) {
                    initial.insert(current, at: 0)
                }
                batchSelection = Set(initial)
            }
        }
        changeLayout {
            $0.setArrangement(.multi)
            $0.setMultiStyle(.profileGrid)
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
        let coverJob = AppExportJob(
            source: source,
            destination: destination,
            grade: nil,
            preset: .posterFrame,
            aspect: exportAspect,
            location: includeLocation,
            settings: settings,
            status: .rendering,
            writeCaptionSidecar: exportWriteCaptionSidecar,
            userPresetTitle: "Reel Cover"
        )
        let deliveryID = coverJob.id
        exportJobs.append(coverJob)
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
                    if let idx = self.exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                        self.exportJobs[idx].status = .done
                        self.exportJobs[idx].actualBytes = result.bytes
                        self.exportJobs[idx].warnings = result.warnings
                    }
                    let notes = self.postNotes(for: source)
                    let sidecarText = self.exportWriteCaptionSidecar ? notes.sidecarText() : nil
                    let writtenSidecar = self.didCompleteExportHandoff(
                        outputs: [result.destination],
                        captionText: notes.caption,
                        sidecarText: sidecarText,
                        sidecarDestination: result.destination
                    )
                    if let writtenSidecar, let idx = self.exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                        self.exportJobs[idx].captionSidecarOutput = writtenSidecar
                    }
                    self.trimExportHistory()
                    let summary = (["Exported cover \(result.destination.lastPathComponent)"] + result.warnings).joined(separator: " · ")
                    self.jobs.finish(jobID, detail: summary)
                    self.succeeded(doing: "export the cover")
                    self.status = summary
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.activeCoverExportDestinations.remove(destination)
                    if let idx = self.exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                        self.exportJobs[idx].status = .failed
                        self.exportJobs[idx].error = FailureText.plainReason(for: error)
                    }
                    self.trimExportHistory()
                    self.report(error, doing: "export the cover", job: jobID)
                }
            }
        }
    }

    /// Exports a standalone JPEG cover for the active `.reel` (Unify) project from `ReelExportSettings` (Plan 117 §2.3).
    func exportUnifyReelCoverOnly() {
        guard unifyLoaded, let prepared = unify.prepared else {
            status = "Build the Reel before exporting its cover."
            return
        }
        let reelSettings = activeProject?.exportConfiguration.reel ?? ReelExportSettings()
        let folder = projectExportDestinationURL()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            succeeded(doing: "create the export folder")
        } catch {
            report(error, doing: "create the export folder", unaffected: "Nothing was exported.",
                   next: chooseExportFolderRemedy)
            return
        }
        let stem = (reelSettings.filenameStem?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (activeProject?.displayName ?? "Reel")
        let safeStem = stem.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let placeholder = folder.appending(path: "\(safeStem).mp4")
        exportUnifyReelCover(
            beside: placeholder,
            prepared: prepared,
            reelSettings: reelSettings,
            logStandaloneDelivery: true
        )
    }

    /// Renders and writes `<stem>__cover.jpg` for a `.reel` project at `reelSettings.coverTimeSeconds ?? 0`.
    func exportUnifyReelCover(
        beside videoDestination: URL,
        prepared: UnifyWorkspace.Prepared,
        reelSettings: ReelExportSettings,
        logStandaloneDelivery: Bool
    ) {
        let destination = ReelCover.coverDestination(for: videoDestination, reserving: reservedExportDestinations)
        activeCoverExportDestinations.insert(destination)
        let coverTime = min(max(0, reelSettings.coverTimeSeconds ?? 0), max(0, prepared.plan.duration))
        let sources = prepared.sources
        let plan = prepared.plan
        let options = prepared.options
        let fallbackSource = unify.selection.first ?? selection ?? destination

        let deliveryID: UUID?
        if logStandaloneDelivery {
            let coverJob = AppExportJob(
                source: fallbackSource,
                destination: destination,
                grade: nil,
                preset: .posterFrame,
                aspect: .set,
                location: false,
                settings: [:],
                status: .rendering,
                writeCaptionSidecar: reelSettings.writeCaptionSidecar,
                userPresetTitle: "Reel Cover"
            )
            deliveryID = coverJob.id
            exportJobs.append(coverJob)
        } else {
            deliveryID = nil
        }
        let jobID = jobs.start("Export Reel Cover", kind: .export, detail: destination.lastPathComponent)
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let engine = GradeEngine()
                let image = try await Unify.frame(sources: sources, plan: plan, options: options, at: coverTime, engine: engine)
                try engine.writeCapturedFrame(image, to: destination)
                let bytes = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                await MainActor.run {
                    guard let self else { return }
                    self.activeCoverExportDestinations.remove(destination)
                    if let deliveryID, let idx = self.exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                        self.exportJobs[idx].status = .done
                        self.exportJobs[idx].actualBytes = bytes
                    }
                    if logStandaloneDelivery {
                        let notes = PostNotes(caption: reelSettings.postCaption, altText: reelSettings.postAltText)
                        let writtenSidecar = self.didCompleteExportHandoff(
                            outputs: [destination],
                            captionText: reelSettings.postCaption,
                            sidecarText: reelSettings.writeCaptionSidecar ? notes.sidecarText() : nil,
                            sidecarDestination: destination
                        )
                        if let writtenSidecar, let deliveryID, let idx = self.exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                            self.exportJobs[idx].captionSidecarOutput = writtenSidecar
                        }
                        self.trimExportHistory()
                    }
                    let summary = "Exported cover \(destination.lastPathComponent)"
                    self.jobs.finish(jobID, detail: summary)
                    self.succeeded(doing: "export the cover")
                    self.status = summary
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.activeCoverExportDestinations.remove(destination)
                    if let deliveryID, let idx = self.exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                        self.exportJobs[idx].status = .failed
                        self.exportJobs[idx].error = FailureText.plainReason(for: error)
                    }
                    self.trimExportHistory()
                    self.report(error, doing: "export the cover", job: jobID)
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
            let settled = groupJobs.allSatisfy { $0.status != .waiting && $0.status != .rendering }
            let outputs = groupJobs.filter { $0.status == .done }.flatMap(exportActivityShareableOutputs)
            return ShareButton.shareableOutputs(finished: settled, outputs: outputs)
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
