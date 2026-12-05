import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Export: the preview plan, the export queue, scheduling and job progress.
@MainActor
extension Workspace {
    func refreshExportPreview() async {
        let key = exportPreviewKey
        exportPreviewPlan = nil
        guard let key, let selection, key.source == selection else { return }
        let settings = exportSettings(for: selection)
        let profile = exportTarget
        do {
            let options = try ProductionExport.outputExtensions(source: selection, preset: profile.rawValue, settings: settings)
            guard let ext = options.first else { return }
            let plan = try await ProductionExport.plan(source: selection, grade: grade,
                destination: URL(fileURLWithPath: "/preview").appendingPathExtension(ext),
                preset: profile.rawValue, aspect: exportAspect.rawValue, settings: settings)
            if !Task.isCancelled, exportPreviewKey == key { exportPreviewPlan = plan }
        } catch where !Task.isCancelled {
            status = error.localizedDescription
        } catch {}
    }

    var mainExportDestination: URL? {
        exportDirectory ?? selection.map { defaultExportDirectory(for: $0, batch: false) }
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = exportDirectory ?? currentFolder ?? selection?.deletingLastPathComponent()
        if panel.runModal() == .OK { exportDirectory = panel.url }
    }

    func defaultExportDirectory(for source: URL, batch: Bool) -> URL {
        let parent = source.deletingLastPathComponent()
        if source.path.hasPrefix((Bundle.main.resourceURL?.path ?? "\u{0}") + "/") {
            return URL.documentsDirectory.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
        }
        return parent.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
    }

    func exportUnavailableReason(preset: ExportTarget, scope: AppExportScope) -> String? {
        guard let selection else { return "Select media to export." }
        // Selected Media is the one selection, which a plain click no longer fills.
        if scope == .selected, batchSelection.isEmpty { return "Select files to export, or choose Current Media." }
        if scope == .picked, !media.contains(where: { workflow.mark(for: $0) == .pick }) {
            return "Mark files Pick to export them, or choose another scope."
        }
        let scoped: [URL] = switch scope {
        case .current: [selection]
        case .selected: media.filter { batchSelection.contains($0) }
        case .filtered: visibleMedia
        case .picked: media.filter { workflow.mark(for: $0) == .pick }
        }
        if !scoped.isEmpty, exportMediaIncompatibleCount(for: preset, in: scoped) == scoped.count {
            if preset == .instagramReel {
                return "Instagram Reel exports video only. Choose Instagram Story or Instagram Feed for photos."
            }
            if preset == .instagramPortrait {
                return "Instagram Feed (3:4) exports photos only. Choose Instagram Feed (4:5) or Instagram Reel for video."
            }
        }
        guard deliveryBudget.enabled else { return nil }
        guard deliveryBudget.targetBytes != nil else { return "Set a delivery size target." }
        if preset == .custom && !isVideo && customExport.imageFormat == .png && scope == .current {
            return "Choose a different image format for a delivery size target."
        }
        return nil
    }

    @discardableResult
    func export(scope requestedScope: AppExportScope? = nil) -> Bool {
        let scope = requestedScope ?? exportScope
        if let reason = exportUnavailableReason(preset: exportTarget, scope: scope) {
            status = reason
            return false
        }
        guard let selection else { return false }
        let tutorialSource: URL?
        if tutorials.expected == .export {
            guard tutorials.run?.pendingExport == nil else {
                status = "Wait for the tutorial export to finish."
                return false
            }
            guard let source = tutorials.run?.source, selection == source, scope == .current else {
                status = "Choose Current Media under Media scope to export the sample."
                tutorials.exportFailed(status)
                return false
            }
            tutorialSource = source
        } else {
            tutorialSource = nil
        }
        let sources: [URL]
        switch scope {
        case .current: sources = [selection]
        case .selected: sources = media.filter { batchSelection.contains($0) }
        case .filtered: sources = visibleMedia
        case .picked: sources = media.filter { workflow.mark(for: $0) == .pick }
        }
        return enqueueExports(sources, preset: exportTarget, aspect: exportAspect, location: exportLocation,
                              batch: false, tutorialSource: tutorialSource)
    }

    func enqueueQuickExport(source: URL, configuration: QuickExportConfiguration) -> Bool {
        if let destination = configuration.destination,
           (try? QuickExportValidation.validateDestination(destination, allowCreatableParent: false)) == nil {
            return false
        }
        if configuration.isExportSet, let members = configuration.exportSetMembers, !members.isEmpty {
            let set = ExportSet(name: configuration.exportSetName ?? "Export Set", members: members)
            return enqueueExportSet(set, sources: [source], batch: false, quick: configuration)
        }
        guard let preset = ExportTarget(rawValue: configuration.preset),
              let aspect = ExportAspect(rawValue: configuration.aspect) else { return false }
        return enqueueExports([source], preset: preset, aspect: aspect, location: configuration.location,
                              batch: false, quick: configuration)
    }

    /// Batch's Export N: every selected file, including files the filters hide, with its committed edits. Nothing
    /// is applied at export time; Batch's Apply section commits edits first, so the preview shows what exports.
    func exportBatch() {
        let sources = LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        // The Batch tutorial's last step waits for every queued job, so it must export its samples once.
        let guided = tutorials.expected == .batchExport
        if guided {
            guard tutorials.run?.isWaiting == false else {
                status = "Wait for the tutorial export to finish."
                return
            }
            guard tutorials.includesTutorialSamples(sources) else {
                status = "Select the highlighted samples, then click Export again."
                tutorials.exportFailed(status)
                return
            }
        }
        if batchExportUsesSet && !guided {
            exportBatchSet()
            return
        }
        enqueueExports(sources, preset: batchTarget, aspect: .keep,
                       location: [.highDefImage, .highDefVideo].contains(batchTarget), batch: true,
                       tutorialBatch: guided)
    }

    var reservedExportDestinations: [URL] {
        exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.destination)
    }

    @discardableResult
    /// Queues each source with its committed edits. Batch exports use Batch's preset and custom settings.
    func enqueueExports(_ sources: [URL], preset: ExportTarget, aspect: ExportAspect,
                                location: Bool, batch: Bool, quick: QuickExportConfiguration? = nil,
                                tutorialSource: URL? = nil, tutorialBatch: Bool = false) -> Bool {
        if exportPreparation != nil {
            status = "Already preparing an export."
            return false
        }
        if let tutorialSource, tutorials.run?.source == tutorialSource, tutorials.run?.pendingExport != nil {
            return false
        }
        // A clip that was never opened takes its camera's log tag as its default input, as the viewer would.
        guard whenCameraTagsKnown(sources, { [weak self] in
            self?.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: batch, quick: quick,
                                 tutorialSource: tutorialSource, tutorialBatch: tutorialBatch)
        }) else { return true }
        guard whenTextTokenMetadataKnown(sources, { [weak self] in
            self?.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: batch, quick: quick,
                                 tutorialSource: tutorialSource, tutorialBatch: tutorialBatch)
        }) else { return true }
        let overrideDirectory = batch ? nil : (quick == nil ? exportDirectory : quick?.destination)
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []
        for source in sources {
            do {
                let directory = overrideDirectory ?? defaultExportDirectory(for: source, batch: batch)
                let settings = batch
                    ? (preset == .custom ? batchCustomExport.settings(video: GradeEngine.isVideo(source)) : [:])
                    : (quick?.settings(for: source) ?? exportSettings(for: source))
                let formats = try ProductionExport.outputExtensions(source: source, preset: preset.rawValue, settings: settings)
                guard !formats.isEmpty else {
                    skipped.append("\(source.lastPathComponent) is incompatible with this preset.")
                    continue
                }
                if !preparedFolders.contains(directory) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    preparedFolders.insert(directory)
                }
                var decision = resolvedGrade(for: source)
                if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
                if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                    decision.textTokenContext = textTokenContext(for: source)
                }
                for ext in formats {
                    let stem = source.deletingPathExtension().lastPathComponent + "__" + preset.rawValue
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    pending.append(AppExportJob(source: source, destination: destination, grade: decision, preset: preset,
                                                aspect: aspect, location: location, settings: settings))
                }
            } catch {
                skipped.append("\(source.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        guard let firstJob = pending.first else {
            status = skipped.first ?? "Select media to export."
            if let tutorialSource, tutorials.run?.source == tutorialSource { tutorials.exportFailed(status) }
            if tutorialBatch { tutorials.exportFailed(status) }
            return false
        }
        if !batch && quick == nil {
            workflow.lastExport = QuickExportConfiguration(preset: preset.rawValue, aspect: aspect.rawValue,
                location: location, settings: firstJob.settings, destination: overrideDirectory,
                stillSettings: exportSettings(video: false), videoSettings: exportSettings(video: true))
        }
        exportJobs += pending
        if let tutorialSource, let job = pending.first(where: { $0.source == tutorialSource }) {
            tutorials.exportQueued(job)
        }
        if tutorialBatch { tutorials.exportsQueued(pending) }
        trackQueuedExports(pending)
        scheduleExports()
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        } else if let quick {
            let outputFolder = quick.destination ?? defaultExportDirectory(for: firstJob.source, batch: false)
            status = "Queued \(preset.title) · \(outputFolder.lastPathComponent)"
        }
        return true
    }

    func exportSettings(for source: URL) -> [String: String] {
        let isVideo = GradeEngine.isVideo(source)
        var settings = exportSettings(video: isVideo)
        if exportTarget == .posterFrame && isVideo && source == selection {
            let time = playhead.isFinite ? max(0, playhead) : 0
            settings["time"] = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), time)
        }
        return settings
    }

    private func exportSettings(video: Bool) -> [String: String] {
        var settings = deliveryBudget.settings(forVideo: video && exportTarget != .posterFrame)
        if exportAspect == .keep && exportFill != .color {
            settings["fill"] = exportFill.rawValue
            if exportFill == .matte {
                settings["matteWidth"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), exportMatteWidth)
                settings["matteColor"] = exportMatteColor
            }
        } else if exportAspect == .keep && exportFillColor != "000000" {
            settings["fillColor"] = exportFillColor
        }
        if exportTarget == .highDefVideo && highDefCodec != "prores" { settings["codec"] = highDefCodec }
        if exportTarget == .highDefVideo && video && highDefDynamicRange != .sdr {
            settings["dynamicRange"] = highDefDynamicRange.rawValue
        }
        if exportTarget == .highDefImage && !video && highDefColorSpace != .sRGB {
            settings["colorSpace"] = highDefColorSpace.rawValue
        }
        if exportTarget == .instagramReel && video && instagramReelDynamicRange == .hlg {
            settings["dynamicRange"] = DynamicRange.hlg.rawValue
            settings["codec"] = MediaFormats.VideoCodec.hevc10.rawValue
        }
        if isInstagramStillTarget && !video && instagramStillAutoFit && !deliveryBudget.enabled {
            settings["targetBytes"] = String(InstagramPreflight.stillAutoFitTargetBytes)
        }
        guard exportTarget == .custom else { return settings }
        settings.merge(customExport.settings(video: video, targetSize: deliveryBudget.enabled)) { _, custom in custom }
        return settings
    }

    func scheduleExports() {
        let active = exportJobs.filter { exportTasks[$0.id] != nil }
        var stills = active.filter { !GradeEngine.isVideo($0.source) }.count
        var video = active.contains { GradeEngine.isVideo($0.source) }
        for index in exportJobs.indices where exportJobs[index].status == .waiting {
            if video && stills >= 2 { break }
            let job = exportJobs[index]
            guard let grade = job.grade else {
                // Only a finished row releases its grade; a waiting row without one cannot be rendered.
                exportJobs[index].status = .failed
                exportJobs[index].error = "This export can no longer be rendered. Export it again."
                if let groupID = job.groupID {
                    syncExportGroupBackgroundJob(groupID, failureDetail: exportJobs[index].error)
                } else {
                    jobs.finish(job.id, state: .failed, detail: exportJobs[index].error)
                }
                continue
            }
            let storage = ExportFailure.Storage(destination: job.destination)
            let retry = exportSpaceRetries[job.id] ?? []
            if storage.isPaused(in: pausedExportVolumes, retrying: retry) {
                if let groupID = job.groupID {
                    syncExportGroupBackgroundJob(groupID, activeDetail: "Waiting for storage space")
                } else {
                    jobs.update(job.id, detail: "Waiting for storage space")
                }
                continue
            }
            if activeExportStorage.contains(where: { activeID, activeStorage in
                storage.conflicts(with: activeStorage, retrying: retry, otherRetry: exportSpaceRetries[activeID] ?? [])
            }) { continue }
            if GradeEngine.isVideo(job.source) {
                if video { continue }
                video = true
            } else {
                if stills >= 2 { continue }
                stills += 1
            }
            activeExportStorage[job.id] = storage
            exportJobs[index].status = .rendering
            if let groupID = job.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: "Preparing export")
            } else {
                jobs.run(job.id, detail: "Preparing export")
            }
            let profile = LuttyProfiler.active
            let trace = profile?.begin("export.start", page: page.automationName, outcome: job.preset.rawValue)
            exportTasks[job.id] = Task.detached(priority: .userInitiated) { [weak self] in
                // A published export is a success even if cancelled afterwards. Anything an interrupted export
                // may have left keeps its reason and location, and a file-system failure keeps its cause, even
                // when a cancellation was pending; only a clean cancellation is reported as cancelled.
                // Set only when this attempt returned, so a failed or cancelled attempt has none to publish.
                var warnings: [String] = []
                let outcome = await ExportJobOutcome.run(destination: job.destination, scratch: storage.scratchParent) {
                    let result = try await ProductionExport.runVerified(
                        source: job.source, grade: grade, destination: job.destination, preset: job.preset.rawValue,
                        aspect: job.aspect.rawValue, includeLocation: job.location, settings: job.settings,
                        onStaged: { [weak self] file in
                            if !retry.isEmpty { await self?.resumeExportScratch(job.id, at: file) }
                        }
                    ) { [weak self] progress in
                            await self?.reportExportProgress(progress, id: job.id)
                        }
                    warnings = result.warnings
                }
                profile?.record("export.end", trace: trace, since: trace, outcome: String(describing: outcome.state))
                let published = outcome.state == .done ? warnings : []
                await self?.finishExport(job.id, outcome, warnings: published)
            }
        }
        exporting = !exportTasks.isEmpty
    }

    private func trackQueuedExports(_ exports: [AppExportJob]) {
        jobs.queue(exports.map {
            BackgroundJob(id: $0.id, title: $0.destination.lastPathComponent,
                          kind: .export, state: .queued, detail: $0.preset.title)
        }) { [weak self] id in
            self?.cancelExport(id)
        }
    }

    private func reportExportProgress(_ progress: ProductionExport.Progress, id: UUID) {
        let detail: String
        switch progress {
        case let .encoding(fraction):
            let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
            exportJobProgress[id] = clamped
            detail = "Encoding video"
            if let groupID = exportJobs.first(where: { $0.id == id })?.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: detail)
            } else {
                jobs.updateFraction(id, fraction: clamped, detail: detail)
            }
            return
        case .finalizing: detail = "Finishing video"
        case .remuxing: detail = "Packaging MKV"
        case .retrying: detail = "Adjusting export to fit target size"
        }
        if let groupID = exportJobs.first(where: { $0.id == id })?.groupID {
            syncExportGroupBackgroundJob(groupID, activeDetail: detail)
        } else {
            jobs.run(id, detail: detail)
        }
    }

    func cancelExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        let groupID = exportJobs[index].groupID
        if exportJobs[index].status == .waiting {
            exportJobs[index].status = .cancelled
            exportJobProgress[id] = nil
            exportSpaceRetries[id] = nil
            if let groupID {
                syncExportGroupBackgroundJob(groupID)
            } else {
                jobs.finish(id, state: .cancelled)
            }
            trimExportHistory()
        } else if let task = exportTasks[id] {
            if groupID == nil { jobs.markCancelRequested(id) }
            task.cancel()
        }
    }

    func retryExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(exportJobs[index].status), exportJobs[index].grade != nil else { return }
        var names = ExportNames(reserving: reservedExportDestinations)
        let path = names.allocate(exportJobs[index].destination)
        exportJobs[index].destination = path
        let storage = ExportFailure.Storage(destination: path)
        exportSpaceRetries[id] = storage.pauses(in: pausedExportVolumes)
        exportJobProgress[id] = nil
        exportJobs[index].status = .waiting
        exportJobs[index].error = nil
        exportJobs[index].remaining = nil
        if let groupID = exportJobs[index].groupID {
            ensureExportGroupBackgroundJob(groupID)
            syncExportGroupBackgroundJob(groupID, allowFractionDecrease: true)
        } else {
            trackQueuedExports([exportJobs[index]])
        }
        scheduleExports()
    }

    var hasPendingExports: Bool {
        !exportTasks.isEmpty || exportPreparation != nil || exportJobs.contains { $0.status == .waiting }
            || (unifyLoaded && unify.hasActiveWork)
    }

    /// Wait for every pending export, including its final status update, before replying to a quit request.
    func cancelAllExports() async {
        let preparation = exportPreparation
        if let preparation {
            jobs.markCancelRequested(preparation.id)
            preparation.task.cancel()
        }
        let active = Array(exportTasks.values)
        let pending = exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.id)
        for id in pending { cancelExport(id) }
        if unifyLoaded { await unify.cancelAllWork() }
        await preparation?.task.value
        for task in active { await task.value }
    }

    private func resumeExportScratch(_ id: UUID, at staged: URL) {
        guard let scratch = activeExportStorage[id]?.crossVolumeScratch,
              scratch == ExportFailure.volume(for: staged),
              exportSpaceRetries[id]?.remove(scratch) != nil else { return }
        pausedExportVolumes.remove(scratch)
    }

    private func finishExport(_ id: UUID, _ outcome: ExportJobOutcome, warnings reported: [String] = []) {
        exportTasks[id] = nil
        exportJobProgress[id] = nil
        let storage = activeExportStorage.removeValue(forKey: id)
        let retry = exportSpaceRetries.removeValue(forKey: id)
        // Warnings describe a published file, so only a success shows them.
        let warnings = outcome.state == .done ? reported : []
        let result: AppExportJob.Status
        let groupID = exportJobs.first(where: { $0.id == id })?.groupID
        switch outcome.state {
        case .done:
            result = .done
            if groupID == nil { jobs.finish(id, detail: warnings.isEmpty ? nil : warnings.joined(separator: " ")) }
        case .failed:
            result = .failed
            if groupID == nil { jobs.finish(id, state: .failed, detail: outcome.detail, remaining: outcome.remaining) }
        case .cancelled:
            result = .cancelled
            if groupID == nil { jobs.finish(id, state: .cancelled) }
        }
        if let index = exportJobs.firstIndex(where: { $0.id == id }) {
            exportJobs[index].status = result
            exportJobs[index].error = outcome.detail
            exportJobs[index].remaining = outcome.remaining
            exportJobs[index].warnings = warnings
            if result == .done,
               let bytes = try? exportJobs[index].destination.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                exportJobs[index].actualBytes = Int64(bytes)
            }
            // A finished export keeps a receipt: name, size, location and any leftover file, not its grade.
            if result == .done {
                exportJobs[index].grade = nil
                if let retry, let storage { pausedExportVolumes.subtract(storage.pauses(in: retry)) }
            }
            if let volume = outcome.diskFullVolume {
                pausedExportVolumes.insert(volume)
            }
            status = outcome.detail
                ?? ([result.rawValue.capitalized, exportJobs[index].destination.lastPathComponent] + warnings)
                    .joined(separator: " · ")
        }
        if let groupID {
            if outcome.state == .failed, let remaining = outcome.remaining {
                jobs.recordRemainingFile(message: outcome.detail ?? "Export failed.", url: remaining)
            }
            syncExportGroupBackgroundJob(groupID, remaining: outcome.remaining, failureDetail: outcome.detail)
        }
        trimExportHistory()
        scheduleExports()
    }

    /// Keep the export queue bounded. Waiting and rendering rows always stay; so do the most recent failures that
    /// left a file somewhere, which are the only record of that location. See `ExportHistoryRetention`.
    func trimExportHistory() {
        let activeGroupIDs = Set(exportJobs.compactMap { job -> UUID? in
            guard let groupID = job.groupID else { return nil }
            let isActive = [.waiting, .rendering].contains(job.status) || exportTasks[job.id] != nil
            return isActive ? groupID : nil
        })
        let rows = exportJobs.map { job in
            let isActive = [.waiting, .rendering].contains(job.status)
                || exportTasks[job.id] != nil
                || job.groupID.map { activeGroupIDs.contains($0) } == true
            return ExportHistoryRetention.Row(active: isActive,
                                              leftFile: job.status == .failed && job.remaining != nil)
        }
        let kept = ExportHistoryRetention.retained(rows)
        guard kept.count < exportJobs.count else { return }
        exportJobs = kept.map { exportJobs[$0] }
        let keptIDs = Set(exportJobs.map(\.id))
        exportJobProgress = exportJobProgress.filter { keptIDs.contains($0.key) }
    }
}
