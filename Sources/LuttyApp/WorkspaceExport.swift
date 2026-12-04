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
        guard !key.isEmpty, let selection else { return }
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

    func export() {
        guard let selection else { return }
        let sources: [URL]
        switch exportScope {
        case .current: sources = [selection]
        case .selected: sources = media.filter { mediaSelection.contains($0) }
        case .filtered: sources = visibleMedia
        }
        enqueueExports(sources, preset: exportTarget, aspect: exportAspect, location: exportLocation, batch: false)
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
                                workflowGrades: [URL: Grade]? = nil, workflowExportSettings: CustomExportSettings? = nil) -> Bool {
        // A clip that was never opened takes its camera's log tag as its default input, as the viewer would.
        guard workflowGrades != nil || whenCameraTagsKnown(sources, { [weak self] in
            self?.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: batch, quick: quick,
                                 workflowGrades: workflowGrades, workflowExportSettings: workflowExportSettings)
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
            let inputs = sources.map { ($0, batchRecipe.applying(to: resolvedGrade(for: $0))) }
            Task {
                do {
                    var framed = [URL: Grade]()
                    for (url, input) in inputs {
                        framed[url] = try await GradeEngine().autoFramed(input, source: url)
                    }
                    enqueueExports(sources, preset: preset, aspect: aspect, location: location,
                                   batch: true, workflowGrades: framed, workflowExportSettings: workflowExportSettings)
                } catch { status = error.localizedDescription }
            }
            return true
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
            return false
        }
        if !batch && quick == nil {
            workflow.lastExport = QuickExportConfiguration(preset: preset.rawValue, aspect: aspect.rawValue,
                location: location, settings: firstJob.settings, destination: overrideDirectory,
                stillSettings: exportSettings(video: false), videoSettings: exportSettings(video: true))
        }
        exportJobs += pending
        trackQueuedExports(pending)
        scheduleExports()
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        }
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
            if pausedExportVolumes.contains(ExportFailure.volume(for: job.destination)) {
                jobs.update(job.id, detail: "Waiting for storage space")
                continue
            }
            if GradeEngine.isVideo(job.source) {
                if video { continue }
                video = true
            } else {
                if stills >= 2 { continue }
                stills += 1
            }
            exportJobs[index].status = .rendering
            jobs.run(job.id, detail: "Preparing export")
            let profile = LuttyProfiler.active
            let trace = profile?.begin("export.start", page: page.automationName, outcome: job.preset.rawValue)
            exportTasks[job.id] = Task.detached(priority: .userInitiated) { [weak self] in
                // A published export is a success even if cancelled afterwards. Anything an interrupted export
                // may have left keeps its reason and location, and a file-system failure keeps its cause, even
                // when a cancellation was pending; only a clean cancellation is reported as cancelled.
                let outcome = await ExportJobOutcome.run(destination: job.destination) {
                    try await ProductionExport.run(source: job.source, grade: job.grade, destination: job.destination,
                        preset: job.preset.rawValue, aspect: job.aspect.rawValue, includeLocation: job.location,
                        settings: job.settings) { [weak self] progress in
                            await self?.reportExportProgress(progress, id: job.id)
                        }
                }
                profile?.record("export.end", trace: trace, since: trace, outcome: String(describing: outcome.state))
                await self?.finishExport(job.id, outcome)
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
            jobs.finish(id, state: .cancelled)
        } else if let task = exportTasks[id] {
            jobs.markCancelRequested(id)
            task.cancel()
        }
    }

    func retryExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(exportJobs[index].status) else { return }
        var names = ExportNames(reserving: reservedExportDestinations)
        let path = names.allocate(exportJobs[index].destination)
        exportJobs[index].destination = path
        pausedExportVolumes.remove(ExportFailure.volume(for: path))
        exportJobs[index].status = .waiting
        exportJobs[index].error = nil
        exportJobs[index].remaining = nil
        trackQueuedExports([exportJobs[index]])
        scheduleExports()
    }

    var hasPendingExports: Bool {
        !exportTasks.isEmpty || exportJobs.contains { $0.status == .waiting } || (unifyLoaded && unify.hasActiveWork)
    }

    /// Cancel every export and wait for each to stop. Returns what interrupted ordinary and Unify exports may
    /// have left on disk for the user to check. A job that finished publishing first keeps its success.
    @discardableResult
    func cancelAllExports() async -> [UnifyWorkspace.Remaining] {
        let active = Array(exportTasks.values)
        let pending = exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.id)
        for id in pending { cancelExport(id) }
        let unifyRemaining = unifyLoaded ? await unify.cancelAllWork() : []
        for task in active { await task.value }
        let interrupted = Set(pending)
        let ordinary = exportJobs.compactMap { job -> UnifyWorkspace.Remaining? in
            guard interrupted.contains(job.id), job.status == .failed, let url = job.remaining,
                  let message = job.error else { return nil }
            return UnifyWorkspace.Remaining(message: message, url: url)
        }
        return ordinary + unifyRemaining
    }

    private func finishExport(_ id: UUID, _ outcome: ExportJobOutcome) {
        exportTasks[id] = nil
        let result: AppExportJob.Status
        switch outcome.state {
        case .done:
            result = .done
            jobs.finish(id)
        case .failed:
            result = .failed
            jobs.finish(id, state: .failed, detail: outcome.detail)
        case .cancelled:
            result = .cancelled
            jobs.finish(id, state: .cancelled)
        }
        if let index = exportJobs.firstIndex(where: { $0.id == id }) {
            exportJobs[index].status = result
            exportJobs[index].error = outcome.detail
            exportJobs[index].remaining = outcome.remaining
            if result == .done,
               let bytes = try? exportJobs[index].destination.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                exportJobs[index].actualBytes = Int64(bytes)
            }
            if outcome.diskFull { pausedExportVolumes.insert(ExportFailure.volume(for: exportJobs[index].destination)) }
            status = outcome.detail
                ?? "\(result.rawValue.capitalized) · \(exportJobs[index].destination.lastPathComponent)"
        }
        scheduleExports()
    }
}
