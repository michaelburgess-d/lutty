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

    private func defaultExportDirectory(for source: URL, batch: Bool) -> URL {
        let parent = source.deletingLastPathComponent()
        if source.path.hasPrefix((Bundle.main.resourceURL?.path ?? "\u{0}") + "/") {
            return URL.documentsDirectory.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
        }
        return parent.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
    }

    func exportUnavailableReason(preset: ExportTarget, scope: AppExportScope) -> String? {
        guard selection != nil else { return "Select media to export." }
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
        case .selected: sources = media.filter { mediaSelection.contains($0) }
        case .filtered: sources = visibleMedia
        }
        return enqueueExports(sources, preset: exportTarget, aspect: exportAspect, location: exportLocation,
                              batch: false, tutorialSource: tutorialSource)
    }

    func enqueueQuickExport(source: URL, configuration: QuickExportConfiguration) -> Bool {
        guard let preset = ExportTarget(rawValue: configuration.preset),
              let aspect = ExportAspect(rawValue: configuration.aspect) else { return false }
        let outputFolder = configuration.destination ?? defaultExportDirectory(for: source, batch: false)
        if let destination = configuration.destination,
           !FileManager.default.isWritableFile(atPath: destination.path) { return false }
        let queued = enqueueExports([source], preset: preset, aspect: aspect, location: configuration.location,
                                    batch: false, quick: configuration)
        if queued { status = "Queued \(preset.title) · \(outputFolder.lastPathComponent)" }
        return queued
    }

    func exportBatch() {
        let sources = media.filter { batchSelection.contains($0) }
        if let automationWorkflow = automation.batchWorkflow {
            runAutomation(automationWorkflow, on: sources, purpose: .export)
            return
        }
        enqueueExports(sources, preset: batchTarget, aspect: .keep,
                       location: [.highDefImage, .highDefVideo].contains(batchTarget), batch: true)
    }

    private var reservedExportDestinations: [URL] {
        exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.destination)
    }

    @discardableResult
    func enqueueExports(_ sources: [URL], preset: ExportTarget, aspect: ExportAspect,
                                location: Bool, batch: Bool, quick: QuickExportConfiguration? = nil,
                                workflowGrades: [URL: Grade]? = nil, workflowExportSettings: CustomExportSettings? = nil,
                                tutorialSource: URL? = nil) -> Bool {
        if let tutorialSource, tutorials.run?.source == tutorialSource, tutorials.run?.pendingExport != nil {
            return false
        }
        // A clip that was never opened takes its camera's log tag as its default input, as the viewer would.
        guard workflowGrades != nil || whenCameraTagsKnown(sources, { [weak self] in
            self?.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: batch, quick: quick,
                                 workflowGrades: workflowGrades, workflowExportSettings: workflowExportSettings,
                                 tutorialSource: tutorialSource)
        }) else { return true }
        let batchRecipe: PortableEditRecipe.Prepared?
        do {
            batchRecipe = batch && workflowGrades == nil ? try workflow.batchRecipe?.prepared(groups: workflow.batchRecipeGroups,
                                                                      availableStyles: importedLayerStyles) : nil
        } catch {
            status = error.localizedDescription
            return false
        }
        if let batchRecipe, batchRecipe.runsAutoFrame {
            return prepareAutoFramedBatch(sources, recipe: batchRecipe, preset: preset, aspect: aspect,
                                          location: location, workflowExportSettings: workflowExportSettings)
        }
        let overrideDirectory = batch ? nil : (quick == nil ? exportDirectory : quick?.destination)
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []
        for source in sources {
            do {
                let directory = overrideDirectory ?? defaultExportDirectory(for: source, batch: batch)
                let settings = batch
                    ? (preset == .custom ? (workflowExportSettings ?? batchCustomExport).settings(video: GradeEngine.isVideo(source)) : [:])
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
                var decision = workflowGrades?[source] ?? resolvedGrade(for: source)
                if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
                if let batchRecipe {
                    decision = batchRecipe.applying(to: decision)
                } else if batch, workflowGrades == nil {
                    if batchStyle == "current" {
                        decision.look = grade.look
                        decision.strength = grade.strength
                        decision.styleLayers = grade.styleLayers
                    } else if batchStyle != "" {
                        decision.look = StockLook(rawValue: batchStyle).map(Cube.init(stock:)) ?? importedLayerStyles[batchStyle]
                        decision.strength = batchStyleStrength
                        decision.styleLayers = []
                    }
                    if batchApplyPicture { decision.picture = batchPicture }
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
        trackQueuedExports(pending)
        scheduleExports()
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        }
        return true
    }

    /// Frame each source with Auto Frame, then queue the batch once. The preparation is a background job: it can
    /// be cancelled, quitting waits for it, and nothing is queued after it is cancelled. While one batch is being
    /// prepared, another is not started.
    private func prepareAutoFramedBatch(_ sources: [URL], recipe: PortableEditRecipe.Prepared, preset: ExportTarget,
                                        aspect: ExportAspect, location: Bool,
                                        workflowExportSettings: CustomExportSettings?) -> Bool {
        guard exportPreparation == nil else {
            status = "Auto Frame is still preparing the previous batch. Cancel it or wait for it to queue."
            return false
        }
        let inputs = sources.map { ($0, recipe.applying(to: resolvedGrade(for: $0))) }
        let title = sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) files"
        let id = jobs.start("Auto Frame · \(title)", kind: .export, detail: "Preparing Auto Frame") { [weak self] in
            self?.exportPreparation?.task.cancel()
        }
        let task = Task { [weak self] in
            var framed = [URL: Grade]()
            var failure: Error?
            do {
                for (index, (url, input)) in inputs.enumerated() {
                    try Task.checkCancellation()
                    framed[url] = try await GradeEngine().autoFramed(input, source: url)
                    self?.jobs.update(id, detail: "Preparing Auto Frame", completed: index + 1, total: inputs.count)
                }
            } catch {
                failure = error
            }
            guard let self else { return }
            if self.exportPreparation?.id == id { self.exportPreparation = nil }
            // No suspension between this check and queueing, so a cancellation always wins.
            if Task.isCancelled || failure is CancellationError {
                self.jobs.finish(id, state: .cancelled)
                return
            }
            if let failure {
                self.jobs.finish(id, state: .failed, detail: failure.localizedDescription)
                self.status = failure.localizedDescription
                return
            }
            let queued = self.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: true,
                                             workflowGrades: framed, workflowExportSettings: workflowExportSettings)
            if queued {
                self.jobs.finish(id, detail: "Queued exports")
            } else {
                self.jobs.finish(id, state: .failed, detail: self.status)
            }
        }
        exportPreparation = (id, task)
        return true
    }

    func exportSettings(for source: URL) -> [String: String] {
        exportSettings(video: GradeEngine.isVideo(source))
    }

    private func exportSettings(video: Bool) -> [String: String] {
        var settings = deliveryBudget.settings(forVideo: video)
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
        guard exportTarget == .custom else { return settings }
        settings.merge(customExport.settings(video: video, targetSize: deliveryBudget.enabled)) { _, custom in custom }
        return settings
    }

    private func scheduleExports() {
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
                jobs.finish(job.id, state: .failed, detail: exportJobs[index].error)
                continue
            }
            let storage = ExportFailure.Storage(destination: job.destination)
            let retry = exportSpaceRetries[job.id] ?? []
            if storage.isPaused(in: pausedExportVolumes, retrying: retry) {
                jobs.update(job.id, detail: "Waiting for storage space")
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
            jobs.run(job.id, detail: "Preparing export")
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
        switch progress {
        case let .encoding(fraction): jobs.updateFraction(id, fraction: fraction, detail: "Encoding video")
        case .finalizing: jobs.run(id, detail: "Finishing video")
        case .remuxing: jobs.run(id, detail: "Packaging MKV")
        case .retrying: jobs.run(id, detail: "Adjusting export to fit target size")
        }
    }

    func cancelExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        if exportJobs[index].status == .waiting {
            exportJobs[index].status = .cancelled
            exportSpaceRetries[id] = nil
            jobs.finish(id, state: .cancelled)
            trimExportHistory()
        } else if let task = exportTasks[id] {
            jobs.markCancelRequested(id)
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
        exportJobs[index].status = .waiting
        exportJobs[index].error = nil
        exportJobs[index].remaining = nil
        trackQueuedExports([exportJobs[index]])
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
        let storage = activeExportStorage.removeValue(forKey: id)
        let retry = exportSpaceRetries.removeValue(forKey: id)
        // Warnings describe a published file, so only a success shows them.
        let warnings = outcome.state == .done ? reported : []
        let result: AppExportJob.Status
        switch outcome.state {
        case .done:
            result = .done
            jobs.finish(id, detail: warnings.isEmpty ? nil : warnings.joined(separator: " "))
        case .failed:
            result = .failed
            jobs.finish(id, state: .failed, detail: outcome.detail, remaining: outcome.remaining)
        case .cancelled:
            result = .cancelled
            jobs.finish(id, state: .cancelled)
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
        trimExportHistory()
        scheduleExports()
    }

    /// Keep the export queue bounded. Waiting and rendering rows always stay; so do the most recent failures that
    /// left a file somewhere, which are the only record of that location. See `ExportHistoryRetention`.
    private func trimExportHistory() {
        let rows = exportJobs.map {
            ExportHistoryRetention.Row(active: [.waiting, .rendering].contains($0.status) || exportTasks[$0.id] != nil,
                                       leftFile: $0.status == .failed && $0.remaining != nil)
        }
        let kept = ExportHistoryRetention.retained(rows)
        guard kept.count < exportJobs.count else { return }
        exportJobs = kept.map { exportJobs[$0] }
    }
}
