import AppKit
import Foundation
import LuttyCore
import SwiftUI

/// Export Sets: loading, saving, deleting, grouped enqueueing, and shared progress tracking.
@MainActor
extension Workspace {
    func loadExportSets() {
        let loaded = ExportSetStore.shared.allSets()
        exportSets = loaded
        if selectedExportSetID == nil || !loaded.contains(where: { $0.id == selectedExportSetID }) {
            selectedExportSetID = loaded.first?.id
            exportSetChosenDespiteMediaKind = false
        }
        if batchExportSetID == nil || !loaded.contains(where: { $0.id == batchExportSetID }) {
            batchExportSetID = loaded.first?.id
        }
    }

    /// The set Export › Sets shows and Export uses: the chosen set when it fits the current media kind (or was chosen
    /// deliberately from Show All), otherwise the first set that fits. See `ExportSet.resolveSelection`.
    var selectedExportSet: ExportSet? {
        ExportSet.resolveSelection(
            in: exportSets,
            selectedID: selectedExportSetID,
            mediaKind: exportMediaMode,
            keepsUnmatchedChoice: exportSetChosenDespiteMediaKind
        )
    }

    /// Records the person's choice of export set. A set that doesn't fit the current media kind is kept as chosen
    /// rather than replaced by the first set that fits.
    func chooseExportSet(_ id: UUID?) {
        let set = id.flatMap { id in exportSets.first { $0.id == id } }
        exportSetChosenDespiteMediaKind = set.map { !$0.supports(exportMediaMode) } ?? false
        selectedExportSetID = id
    }

    var selectedBatchExportSet: ExportSet? {
        exportSets.first(where: { $0.id == batchExportSetID }) ?? exportSets.first
    }

    @discardableResult
    func saveExportSet(id: UUID? = nil, name: String, members: [ExportSetMember]) throws -> ExportSet {
        let draft = ExportSet(id: id ?? UUID(), name: name, members: members, isBuiltIn: false)
        let saved = try ExportSetStore.shared.save(draft)
        loadExportSets()
        chooseExportSet(saved.id)
        if batchExportSetID == nil { batchExportSetID = saved.id }
        status = "Saved export set \"\(saved.name)\"."
        return saved
    }

    func deleteExportSet(_ set: ExportSet) throws {
        _ = try ExportSetStore.shared.remove(id: set.id)
        loadExportSets()
        status = "Removed export set \"\(set.name)\"."
    }

    func exportSetUnavailableReason(_ set: ExportSet?, scope: AppExportScope) -> String? {
        guard let set else { return "Choose an export set." }
        guard !set.members.isEmpty else { return "This export set has no presets." }
        guard selection != nil else { return "Select media to export." }
        if scope == .selected, batchSelection.isEmpty {
            return "Select files to export, or choose Current file."
        }
        if scope == .picked, pickedMedia.isEmpty {
            return "Give files five stars to export them, or choose another scope."
        }
        let scoped = exportScopedURLs(for: scope)
        guard !scoped.isEmpty else { return "Select media to export." }
        let compatibleOutputs = exportSetCompatibleOutputCount(set, in: scoped)
        if compatibleOutputs == 0 {
            return "None of the selected media is compatible with \"\(set.name)\"."
        }
        return nil
    }

    func exportSetCompatibleOutputCount(_ set: ExportSet, in sources: [URL]) -> Int {
        var count = 0
        for source in sources {
            for member in set.members {
                let settings = member.resolvedSettings(for: source)
                if let formats = try? ProductionExport.outputExtensions(source: source, preset: member.preset, settings: settings) {
                    count += formats.count
                }
            }
        }
        return count
    }

    /// Export sets containing at least one preset compatible with `mediaKind` (`UX-106`).
    func exportSets(matching mediaKind: ExportMediaKind) -> [ExportSet] {
        ExportSet.sets(exportSets, matching: mediaKind)
    }

    /// Exact named compatibility summary for an Export Set (`UX-106`), e.g.
    /// `"Poster Frame will export. Skipped for photos: YouTube 1080p, Instagram Reel."`
    func exportSetSkipSummary(_ set: ExportSet, in sources: [URL]) -> String? {
        guard !sources.isEmpty else { return nil }
        var exportedNames: [String] = []
        var skippedForPhotos: [String] = []
        var skippedForVideos: [String] = []
        var compatibleOutputs = 0

        let hasPhotos = sources.contains(where: GradeEngine.isStill)
        let hasVideos = sources.contains(where: GradeEngine.isVideo)

        for member in set.members {
            let title = exportPresetTitle(for: member.preset)
            var memberExported = false
            var memberSkippedPhoto = false
            var memberSkippedVideo = false
            for source in sources {
                let settings = member.resolvedSettings(for: source)
                let formats = (try? ProductionExport.outputExtensions(source: source, preset: member.preset, settings: settings)) ?? []
                if formats.isEmpty {
                    if GradeEngine.isVideo(source) { memberSkippedVideo = true } else { memberSkippedPhoto = true }
                } else {
                    compatibleOutputs += formats.count
                    memberExported = true
                }
            }
            if memberExported && !exportedNames.contains(title) {
                exportedNames.append(title)
            }
            if memberSkippedPhoto && !skippedForPhotos.contains(title) {
                skippedForPhotos.append(title)
            }
            if memberSkippedVideo && !skippedForVideos.contains(title) {
                skippedForVideos.append(title)
            }
        }

        guard compatibleOutputs > 0, (!skippedForPhotos.isEmpty || !skippedForVideos.isEmpty) else { return nil }

        let exportPhrase = exportedNames.isEmpty
            ? "\(compatibleOutputs) \(compatibleOutputs == 1 ? "output" : "outputs") will export."
            : "\(exportedNames.joined(separator: ", ")) will export."

        if hasPhotos && !hasVideos && !skippedForPhotos.isEmpty {
            return "\(exportPhrase) Skipped for photos: \(skippedForPhotos.joined(separator: ", "))."
        }
        if hasVideos && !hasPhotos && !skippedForVideos.isEmpty {
            return "\(exportPhrase) Skipped for video: \(skippedForVideos.joined(separator: ", "))."
        }
        var skipParts: [String] = []
        if !skippedForPhotos.isEmpty {
            skipParts.append("for photos: \(skippedForPhotos.joined(separator: ", "))")
        }
        if !skippedForVideos.isEmpty {
            skipParts.append("for video: \(skippedForVideos.joined(separator: ", "))")
        }
        return "\(exportPhrase) Skipped \(skipParts.joined(separator: "; "))."
    }

    @discardableResult
    func exportSelectedSet(scope requestedScope: AppExportScope? = nil) -> Bool {
        let scope = requestedScope ?? exportScope
        guard let set = selectedExportSet else {
            status = "Choose an export set."
            return false
        }
        if let reason = exportSetUnavailableReason(set, scope: scope) {
            status = reason
            return false
        }
        let sources = exportScopedURLs(for: scope)
        return enqueueExportSet(set, sources: sources, batch: false)
    }

    @discardableResult
    func exportBatchSet() -> Bool {
        guard let set = selectedBatchExportSet else {
            status = "Choose an export set."
            return false
        }
        let sources = LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        guard !sources.isEmpty else {
            status = "Select files to export."
            return false
        }
        return enqueueExportSet(set, sources: sources, batch: true)
    }

    @discardableResult
    func enqueueExportSet(
        _ set: ExportSet,
        sources: [URL],
        batch: Bool,
        quick: QuickExportConfiguration? = nil
    ) -> Bool {
        finishPendingRetouchCommits()
        guard !set.members.isEmpty else {
            status = "This export set has no presets."
            return false
        }

        let overrideDirectory = batch ? nil : (quick == nil ? exportDirectory : quick?.destination)
        let groupID = UUID()
        let groupName = set.name
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []

        for source in sources {
            let directory = overrideDirectory ?? defaultExportDirectory(for: source, batch: batch)
            var decision = resolvedGrade(for: source)
            if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
            if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                decision.textTokenContext = textTokenContext(for: source)
            }
            for member in set.members {
                let savedUserPreset = member.preset.hasPrefix(UserExportPreset.idPrefix)
                    ? UserExportPresetStore.shared.preset(id: member.preset)
                    : nil
                let target: ExportTarget?
                if let savedUserPreset {
                    target = ExportTarget(rawValue: savedUserPreset.basePreset)
                        ?? (savedUserPreset.mediaKind == .video ? .customVideo : .customPhoto)
                } else {
                    target = ExportTarget(rawValue: member.preset)
                }
                guard let target,
                      let aspect = ExportAspect(rawValue: member.aspect) else {
                    skipped.append("\(source.itemName) · Unknown preset \(member.preset).")
                    continue
                }
                let presetTitle = savedUserPreset?.name ?? target.title
                do {
                    var settings = member.resolvedSettings(for: source)
                    let formats = try ProductionExport.outputExtensions(source: source, preset: member.preset, settings: settings)
                    guard !formats.isEmpty else {
                        skipped.append("\(source.itemName) is incompatible with \(presetTitle).")
                        continue
                    }
                    if !preparedFolders.contains(directory) {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        preparedFolders.insert(directory)
                    }
                    let defaultLocation = batch
                        // The setting never adds location to a project that leaves it out.
                        ? member.defaultLocation(following: exportLocation ? .current() : .omit)
                        : (quick?.location ?? exportLocation)
                    let includeLocation = member.resolvedLocation(defaultLocation: defaultLocation)
                    if savedUserPreset != nil, settings["stripGPS"] == nil {
                        settings["stripGPS"] = includeLocation ? "false" : "true"
                    }
                    let slug = Self.exportPresetFilenameSlug(member.preset)
                    let includeCover = !batch && target == .instagramReel && GradeEngine.isVideo(source) && exportReelCover
                    let writeSidecar = !batch && exportWriteCaptionSidecar
                    for ext in formats {
                        let stem = source.itemStem + "__" + slug
                        let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                        pending.append(AppExportJob(
                            source: source,
                            destination: destination,
                            grade: decision,
                            preset: target,
                            aspect: aspect,
                            location: includeLocation,
                            settings: settings,
                            groupID: groupID,
                            groupKind: .exportSet,
                            groupName: groupName,
                            exportCover: includeCover,
                            writeCaptionSidecar: writeSidecar,
                            userPresetID: savedUserPreset?.id,
                            userPresetTitle: savedUserPreset?.name
                        ))
                    }
                } catch {
                    skipped.append("\(source.itemName) · \(presetTitle) · \(FailureText.plainReason(for: error))")
                }
            }
        }

        guard let firstJob = pending.first, let firstMember = set.members.first else {
            status = skipped.first ?? "Select media to export."
            return false
        }

        if !batch && quick == nil {
            let snapshottedMembers = set.members.map { member -> ExportSetMember in
                var copy = member
                copy.location = member.resolvedLocation(defaultLocation: exportLocation)
                return copy
            }
            workflow.lastExport = QuickExportConfiguration(
                preset: firstMember.preset,
                aspect: firstMember.aspect,
                location: exportLocation,
                settings: firstMember.settings,
                destination: overrideDirectory,
                stillSettings: firstMember.stillSettings,
                videoSettings: firstMember.videoSettings,
                exportSetName: set.name,
                exportSetMembers: snapshottedMembers,
                requestedAt: Date().timeIntervalSinceReferenceDate
            )
        }

        guard queueExportRun(pending, name: groupName) else { return false }
        if !batch && quick == nil { tutorials.exportSetQueued(pending) }

        if let first = skipped.first {
            status = "Queued \(pending.count) outputs for \"\(set.name)\". Skipped \(skipped.count). \(first)"
        } else if let quick {
            let outputFolder = quick.destination ?? defaultExportDirectory(for: firstJob.source, batch: false)
            status = "Queued \(set.name) (\(pending.count)) · \(outputFolder.lastPathComponent)"
        } else {
            status = "Queued \(set.name) (\(pending.count) \(pending.count == 1 ? "output" : "outputs"))."
        }
        return true
    }

    func exportGroupSummary(for groupID: UUID) -> ExportGroupSummary? {
        let groupJobs = exportJobs.filter { $0.groupID == groupID }
        guard let first = groupJobs.first else { return nil }
        let items: [(state: ExportJobProgressState, fraction: Double)] = groupJobs.map { job in
            let state: ExportJobProgressState = switch job.status {
            case .waiting: .waiting
            case .rendering: .rendering
            case .done: .done
            case .failed: .failed
            case .cancelled: .cancelled
            }
            return (state, exportJobProgress[job.id] ?? 0)
        }
        return ExportGroupSummary.summarize(id: groupID, name: first.groupName ?? first.groupTitle ?? "Export", items: items)
    }

    func cancelExportGroup(_ groupID: UUID) {
        let isCombined = exportJobs.contains { $0.groupID == groupID && $0.isCombinedGroup }
        let hasRendering = exportJobs.contains { $0.groupID == groupID && $0.status == .rendering }
        if isCombined && hasRendering {
            jobs.markCancelRequested(groupID)
        }
        let activeIDs = exportJobs
            .filter { $0.groupID == groupID && ($0.status == .waiting || $0.status == .rendering) }
            .map(\.id)
        for id in activeIDs {
            cancelExport(id)
        }
        if isCombined {
            syncExportGroupBackgroundJob(groupID)
        }
    }

    func retryFailedInExportGroup(_ groupID: UUID) {
        let retryIndices = exportJobs.indices.filter { index in
            let job = exportJobs[index]
            return job.groupID == groupID
                && [.failed, .cancelled].contains(job.status)
                && job.grade != nil
        }
        guard !retryIndices.isEmpty,
              !retryIndices.contains(where: { refusesRawPicture(of: exportJobs[$0].source) }) else { return }
        jobs.cancelFullDeliveryScan(for: groupID)
        lastExportRun = nil
        let refreshedChangeCount = ExportSuccessCenter.shared.pasteboard.changeCount
        for index in exportJobs.indices where exportJobs[index].groupID == groupID && exportJobs[index].copyToClipboardAtChangeCount != nil {
            exportJobs[index].copyToClipboardAtChangeCount = refreshedChangeCount
        }
        var names = ExportNames(reserving: reservedExportDestinations)
        for index in retryIndices {
            let id = exportJobs[index].id
            let path = names.allocate(exportJobs[index].destination)
            exportJobs[index].destination = path
            let storage = ExportFailure.Storage(destination: path)
            exportSpaceRetries[id] = storage.pauses(in: pausedExportVolumes)
            exportJobProgress[id] = nil
            exportJobs[index].status = .waiting
            exportJobs[index].error = nil
            exportJobs[index].remaining = nil
            exportJobs[index].deliveries = []
        }
        ensureExportGroupBackgroundJob(groupID)
        syncExportGroupBackgroundJob(groupID, allowFractionDecrease: true)
        scheduleExports()
    }

    func ensureExportGroupBackgroundJob(_ groupID: UUID) {
        guard let summary = exportGroupSummary(for: groupID) else { return }
        if !jobs.contains(groupID) || jobs.entries.first(where: { $0.id == groupID })?.state.isActive != true {
            let entry = BackgroundJob(
                id: groupID,
                title: summary.name,
                kind: .export,
                state: .queued,
                detail: summary.statusText
            )
            jobs.queue([entry]) { [weak self] id in
                self?.cancelExportGroup(id)
            }
        }
    }

    func syncExportGroupBackgroundJob(
        _ groupID: UUID,
        activeDetail: String? = nil,
        remaining: URL? = nil,
        failureDetail: String? = nil,
        allowFractionDecrease: Bool = false
    ) {
        let groupJobs = exportJobs.filter { $0.groupID == groupID }
        guard let summary = exportGroupSummary(for: groupID) else { return }
        if summary.isFinished {
            let finalState: BackgroundJob.State
            if summary.failedCount > 0 {
                finalState = .failed
            } else if summary.cancelledCount > 0 {
                finalState = .cancelled
            } else {
                finalState = .completed
            }
            let doneJobs = groupJobs.filter { $0.status == .done }
            let failedJobs = groupJobs.filter { $0.status == .failed }
            let namedFailure = failedJobs.first(where: { $0.error != nil }).flatMap { job in
                job.error.map { error in
                    let name = job.destination.lastPathComponent
                    return error.contains(name) ? error : "\(name): \(error)"
                }
            }
            let effectiveFailureDetail = namedFailure ?? failureDetail
            let effectiveRemaining = remaining ?? failedJobs.compactMap(\.remaining).first
            for failedJob in failedJobs {
                if let leftURL = failedJob.remaining {
                    jobs.recordRemainingFile(
                        message: failedJob.error ?? effectiveFailureDetail ?? "Export failed.",
                        url: leftURL
                    )
                }
            }
            let allOutputs = doneJobs.flatMap { [$0.destination] + ($0.coverOutput.map { [$0] } ?? []) }
            let allDeliveries = doneJobs.flatMap(\.deliveries)
            let allExportWarnings = doneJobs.flatMap(\.warnings)
            let primaryOutputURL = allOutputs.first
            let totalBytes = doneJobs.compactMap(\.actualBytes).reduce(Int64(0), +)
            let warningCount = doneJobs.reduce(0) { $0 + $1.warnings.count }
            let canRetry = groupJobs.contains { ($0.status == .failed || $0.status == .cancelled) && $0.grade != nil }
            let savableOutputs = allOutputs.filter { PhotosWorkspace.canSave($0) }
            let canSaveToPhotos = !savableOutputs.isEmpty
            let firstSource = doneJobs.first?.source ?? groupJobs.first?.source
            let hasCaption = firstSource.map {
                !postNotes(for: $0).caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ?? false

            let attachment = ActivityAttachment(
                byteSize: totalBytes > 0 ? totalBytes : nil,
                warningCount: warningCount,
                resultCount: allOutputs.count,
                canRetry: canRetry,
                canSaveToPhotos: canSaveToPhotos,
                hasCaption: hasCaption,
                secondaryURLs: Array(allOutputs.dropFirst()),
                remainingFileURL: effectiveRemaining
            )
            let actions = ActivityRowActions(
                onReveal: !allOutputs.isEmpty ? {
                    let existing = allOutputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !existing.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(existing)
                    }
                } : nil,
                onShare: !allOutputs.isEmpty ? {
                    let shareable = ShareButton.shareableOutputs(finished: true, outputs: allOutputs)
                    guard !shareable.isEmpty else { return }
                    ShareButton.present(urls: shareable)
                } : nil,
                onSaveToPhotos: canSaveToPhotos ? { [weak self] in
                    guard let self else { return }
                    self.photos.saveBatch(
                        savableOutputs,
                        groupID: groupID,
                        albumName: LuttySettings.shared.photosDestinationAlbum,
                        jobs: self.jobs
                    )
                } : nil,
                onCopyPath: primaryOutputURL.map { primary in
                    { [weak self] in
                        let pathToCopy = allOutputs.count == 1
                            ? primary.path
                            : primary.deletingLastPathComponent().path
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(pathToCopy, forType: .string)
                        self?.status = "Copied path to clipboard."
                    }
                },
                onCopyCaption: (hasCaption && firstSource != nil) ? { [weak self] in
                    if let firstSource {
                        _ = self?.copyCaptionToPasteboard(for: firstSource)
                    }
                } : nil,
                onRetry: canRetry ? { [weak self] in
                    self?.retryFailedInExportGroup(groupID)
                } : nil,
                onShowRemaining: effectiveRemaining.map { url in
                    { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                },
                onDismiss: { [weak self] in
                    self?.exportJobs.removeAll {
                        $0.groupID == groupID && $0.status != .waiting && $0.status != .rendering
                    }
                    if self?.lastExportRun?.activityJobID == groupID {
                        self?.lastExportRun = nil
                    }
                }
            )
            let detail = (finalState == .failed ? effectiveFailureDetail : nil)
                .map { "\(summary.statusText) · \($0)" } ?? summary.statusText
            jobs.finish(
                groupID,
                state: finalState,
                detail: detail,
                remaining: effectiveRemaining,
                outputURL: finalState == .completed ? primaryOutputURL : nil,
                attachment: attachment,
                actions: actions,
                deliveries: allDeliveries,
                exportWarnings: allExportWarnings
            )
        } else if summary.renderingCount > 0 {
            let detail = activeDetail.map { "\(summary.statusText) · \($0)" } ?? summary.statusText
            if jobs.entries.first(where: { $0.id == groupID })?.state == .queued {
                jobs.run(groupID, detail: detail)
            }
            jobs.updateFraction(groupID, fraction: summary.fraction, detail: detail, allowDecrease: allowFractionDecrease)
        } else {
            let detail = activeDetail.map { "\(summary.statusText) · \($0)" } ?? summary.statusText
            jobs.updateFraction(groupID, fraction: summary.fraction, detail: detail, allowDecrease: allowFractionDecrease)
        }
    }
}
