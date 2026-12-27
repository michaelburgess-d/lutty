import AppKit
import Combine
import LuttyAppServices
import LuttyCore
import LuttyProject
import SwiftUI

/// The last press of Export once it has settled, shown where the button was pressed until the next one starts.
struct ExportRunResult: Identifiable {
    let id = UUID()
    let report: ExportRunReport
    let outputs: [URL]
    /// The jobs of that press, so Retry runs only what failed.
    let jobIDs: [UUID]
    let canRetry: Bool
    let projectID: UUID?
    let findingsCount: Int
    let checkState: ExportSuccessNotice.CheckState
    let hasDeliveries: Bool
    /// The Activity row representing this export run (the group ID for combined exports, or the single job ID).
    let activityJobID: UUID?
}

/// Keeps the Mac awake while anything exports: photos, videos, Reels and Composites. The display may still sleep.
@MainActor
final class ExportWake {
    private var activity: (any NSObjectProtocol)?
    private var observer: AnyCancellable?
    private var isPending = false

    /// Every export says in Activity when it starts and ends, so nothing else has to remember to let go.
    init(_ workspace: Workspace) {
        observer = workspace.jobs.$entries.sink { [weak self, weak workspace] entries in
            MainActor.assumeIsolated {
                let dropResult = workspace?.lastExportRun?.activityJobID.map { id in
                    !entries.contains(where: { $0.id == id })
                } ?? false
                if dropResult {
                    Task { @MainActor [weak workspace] in
                        if let id = workspace?.lastExportRun?.activityJobID,
                           workspace?.jobs.contains(id) == false {
                            workspace?.lastExportRun = nil
                        }
                    }
                }
                // Later in this turn, when the queue has settled.
                guard let self, !self.isPending else { return }
                self.isPending = true
                Task { @MainActor in
                    self.isPending = false
                    self.keepAwake(workspace?.isExportingAnything ?? false)
                }
            }
        }
    }

    private func keepAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Exporting")
        } else if !on, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }
}

extension Workspace {
    /// Files are being made, or will be without anyone doing anything. Exports that wait for the person to free some
    /// disk space do not count, because that could take all night.
    fileprivate var isExportingAnything: Bool {
        if !exportTasks.isEmpty { return true }
        let isWaiting = exportJobs.contains { job in
            job.status == .waiting && (job.missingFacts != nil || !ExportFailure.Storage(destination: job.destination)
                .isPaused(in: pausedExportVolumes, retrying: exportSpaceRetries[job.id] ?? []))
        }
        return isWaiting || jobs.entries.contains { [.unify, .composite].contains($0.kind) && $0.state.isActive }
    }
}

/// One press of Export is one thing: one progress, one Cancel, one notice, one reveal and one caption, however many
/// files it makes.
@MainActor
extension Workspace {
    // MARK: Starting

    /// Queues what one press of Export made. More than one file becomes a group, so it is reported once.
    /// Queues nothing, says why in `status` and returns false when Hide Participants covers people in one of the files. Every
    /// export of a file on its own comes through here.
    func queueExportRun(_ pending: [AppExportJob], name: @autoclosure () -> String, clearOneTimeScope: Bool = true) -> Bool {
        if let reason = pending.lazy.compactMap({ self.rawPictureUnavailableReason(for: $0.source) }).first {
            status = reason
            return false
        }
        var run = pending.map { capturingExport($0) }
        if run.count > 1, run.allSatisfy({ $0.groupID == nil }) {
            let id = UUID()
            let groupName = name()
            let folders = Set(run.map { $0.destination.deletingLastPathComponent().standardizedFileURL })
            for index in run.indices {
                run[index].groupID = id
                run[index].groupKind = .files
                run[index].groupName = groupName
                run[index].groupDirectory = folders.count == 1 ? folders.first : nil
            }
        }
        exportJobs += run
        trackQueuedExports(run)
        if clearOneTimeScope {
            exportRunStarted()
        } else {
            lastExportRun = nil
        }
        scheduleExports()
        readExportFacts(for: run)
        return true
    }

    // MARK: Copy for WhatsApp

    /// The files Copy for WhatsApp acts on when invoked from a menu, shortcut, or palette:
    /// the current multi-selection in library order, or the current file on screen.
    var copyForWhatsAppTargets: [URL] {
        if !batchSelection.isEmpty {
            return LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        }
        return selection.map { [$0] } ?? []
    }

    var copyForWhatsAppUnavailableReason: String? {
        copyForWhatsAppUnavailableReason(for: copyForWhatsAppTargets)
    }

    func copyForWhatsAppUnavailableReason(for targets: [URL]) -> String? {
        if !loadedExamples { return "Library is still loading." }
        if activeProject?.kind == .stream {
            return "Live Stream projects present On Air rather than exporting files."
        }
        if collectionsActive { return "Not available in Collections." }
        if targets.isEmpty { return "Select a photo or video first." }
        return targets.lazy.compactMap { self.rawPictureUnavailableReason(for: $0) }.first
    }

    /// Exports the current or selected files with the `whatsapp` preset through the ordinary export queue,
    /// then copies the finished files to the clipboard without changing export settings or the edit history.
    @discardableResult
    func copyForWhatsApp(urls requestedURLs: [URL]? = nil) -> Bool {
        let targets = requestedURLs ?? copyForWhatsAppTargets
        if let reason = copyForWhatsAppUnavailableReason(for: targets) {
            status = reason
            return false
        }
        let requested = Set(targets.map(\.standardizedFileURL))
        let activeWhatsAppSources = Set(
            exportJobs
                .filter { [.waiting, .rendering].contains($0.status) && $0.copyToClipboardAtChangeCount != nil }
                .map { $0.source.standardizedFileURL }
        )
        if requested.isSubset(of: activeWhatsAppSources) {
            status = targets.count == 1
                ? "Already exporting \(targets[0].lastPathComponent) for WhatsApp."
                : "Already exporting these files for WhatsApp."
            return false
        }
        finishPendingRetouchCommits()
        let preflightReport = modelPreflightReport(for: targets)
        if preflightReport.isFullyBlocked {
            status = preflightReport.headerSummary ?? "Missing required ML model."
            return false
        }
        let eligibleSources: [URL] = if preflightReport.isPartiallyBlocked {
            targets.filter { !preflightReport.blockedFileIDs.contains($0.standardizedFileURL.path) }
        } else {
            targets
        }
        guard !eligibleSources.isEmpty else {
            status = preflightReport.headerSummary ?? "Missing required ML model."
            return false
        }

        let changeCount = ExportSuccessCenter.shared.pasteboard.changeCount
        let includeLocation = ExportTarget.whatsapp.defaultIncludeLocation
        let filenameSlug = ProductionExport.presetFilenameSlug(ExportTarget.whatsapp.rawValue)
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []

        for source in eligibleSources {
            do {
                let isVideo = GradeEngine.isVideo(source)
                let directory = exportDirectory ?? defaultExportDirectory(for: source, batch: false)
                var settings: [String: String] = includeLocation ? [:] : ["stripGPS": "true"]
                if !isVideo, !exportIncludeMetadata {
                    settings["includeMetadata"] = "false"
                }
                if isVideo, !exportAutoTrackMasks {
                    settings["autoTrackMasks"] = "false"
                }
                let formats = try ProductionExport.outputExtensions(
                    source: source,
                    preset: ExportTarget.whatsapp.rawValue,
                    settings: settings
                )
                guard !formats.isEmpty else {
                    skipped.append("\(source.itemName) is incompatible with WhatsApp.")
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
                    let stem = source.itemStem + "__" + filenameSlug
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    pending.append(AppExportJob(
                        source: source,
                        destination: destination,
                        grade: decision,
                        preset: .whatsapp,
                        aspect: .keep,
                        location: includeLocation,
                        settings: settings,
                        writeCaptionSidecar: false,
                        copyToClipboardAtChangeCount: changeCount
                    ))
                }
            } catch {
                skipped.append("\(source.itemName) · \(FailureText.plainReason(for: error))")
            }
        }

        guard !pending.isEmpty else {
            status = skipped.first ?? "Select a photo or video first."
            if tutorials.expected == .copyForWhatsApp, let source = tutorials.run?.source, targets.contains(source) {
                tutorials.exportFailed(status)
            }
            return false
        }
        guard queueExportRun(pending, name: exportRunName(pending), clearOneTimeScope: false) else { return false }
        if let job = pending.first(where: { $0.source == tutorials.run?.source }) { tutorials.exportQueued(job) }
        if let first = skipped.first {
            status = "Exporting \(pending.count) for WhatsApp. Skipped \(skipped.count). \(first)"
        } else if preflightReport.isPartiallyBlocked {
            let skippedCount = targets.count - eligibleSources.count
            status = "Exporting \(eligibleSources.count) of \(targets.count) for WhatsApp — \(skippedCount) skipped (need model)"
        } else {
            status = pending.count == 1
                ? "Exporting \(pending[0].destination.lastPathComponent) for WhatsApp…"
                : "Exporting \(pending.count) files for WhatsApp…"
        }
        return true
    }

    /// `job` with everything it uses fixed now, so nothing done after Export is pressed changes it. Only what has to
    /// be read from the file is left for later, in `missingFacts`.
    private func capturingExport(_ job: AppExportJob) -> AppExportJob {
        var job = job
        if let id = job.userPresetID, let saved = UserExportPresetStore.shared.preset(id: id) {
            job.settings = saved.capturedSettings(overriding: job.settings)
        }
        job.notes = postNotes(for: job.source)
        let usesTokens = job.grade?.textOverlays.contains { TextTokens.containsTokens($0.content) } ?? false
        job.missingFacts = ExportFacts(
            needsCameraTag: !videosAwaitingCameraTags([job.source]).isEmpty || openClipAwaitsCameraTag(job),
            needsCaptureDetails: usesTokens && cachedTextTokenMetadata(for: job.source) == nil
                && !textTokenMetadata.failed.contains(job.source),
            savedPlaces: placeNames.savedNames,
            index: textTokenIndex(for: job.source)
        )
        return job
    }

    /// The viewer reads the open clip's tag as it loads, so an export asked for before that has to read it too. An input
    /// the person has already picked is theirs.
    private func openClipAwaitsCameraTag(_ job: AppExportJob) -> Bool {
        job.source == selection && inputFollowsCameraTag(job.source)
            && PreviewMedia.CameraLogTags.shared.profile(for: job.source) == nil
            && job.grade?.input == PreviewMedia.defaultInput(for: job.source, inherited: nil, detected: .some(nil))
    }

    /// Reads what `run` is missing, then starts it. A cancelled export is filled in too, so Retry has what it needs.
    private func readExportFacts(for run: [AppExportJob]) {
        let waiting = run.filter { $0.missingFacts != nil }
        guard !waiting.isEmpty else { return }
        let ids = Set(waiting.map(\.id))
        let videos = uniqueSources(waiting, needing: { $0.needsCameraTag })
        let tokenFiles = uniqueSources(waiting, needing: { $0.needsCaptureDetails })
        Task { [weak self] in
            if !videos.isEmpty {
                let changed = await PreviewMedia.CameraLogTags.shared.inspect(videos)
                if !changed.isEmpty { self?.cameraTagsChanged(changed) }
            }
            var metadata: [URL: MediaMetadata] = [:]
            if !tokenFiles.isEmpty, let read = await self?.readTextTokenMetadata(tokenFiles) { metadata = read }
            self?.fillExportFacts(ids, metadata: metadata)
        }
    }

    private func uniqueSources(_ jobs: [AppExportJob], needing need: (ExportFacts) -> Bool) -> [URL] {
        var seen = Set<URL>()
        return jobs.filter { $0.missingFacts.map(need) ?? false }.map(\.source).filter { seen.insert($0).inserted }
    }

    private func fillExportFacts(_ ids: Set<UUID>, metadata: [URL: MediaMetadata]) {
        for index in exportJobs.indices where ids.contains(exportJobs[index].id) {
            let job = exportJobs[index]
            guard let facts = job.missingFacts else { continue }
            exportJobs[index].grade = job.grade.map {
                facts.filling($0, source: job.source,
                              cameraTag: PreviewMedia.CameraLogTags.shared.profile(for: job.source) ?? nil,
                              metadata: metadata[job.source])
            }
            exportJobs[index].missingFacts = nil
        }
        scheduleExports()
    }

    /// The old result no longer describes what is happening, and a one-time choice of files has been used.
    func exportRunStarted() {
        lastExportRun = nil
        endOneTimeExportScope()
    }

    /// "20 files · Instagram Feed", for the queue and Activity.
    func exportRunName(_ jobs: [AppExportJob]) -> String {
        let presets = Set(jobs.map(\.effectivePresetTitle))
        let count = "\(jobs.count) \(jobs.count == 1 ? "file" : "files")"
        return presets.count == 1 ? "\(count) · \(presets.first ?? "")" : count
    }

    // MARK: Running

    /// Every media export job in a press that is still going, finished ones included.
    private var runningExportJobs: [AppExportJob] {
        recentExportDeliveries.filter(\.isActive).flatMap(\.jobs)
    }

    /// What the Export header shows while files are being made. Nil when nothing is.
    var exportRunning: PrimaryActionHeader.Running? {
        let jobs = runningExportJobs
        guard !jobs.isEmpty else { return nil }
        if jobs.allSatisfy({ $0.status == .waiting && $0.missingFacts != nil }) {
            return .init(title: "Preparing to export",
                         detail: jobs.count == 1 ? "Reading details from the file" : "Reading details from the files",
                         cancelTitle: "Cancel Export", cancelDetail: "Nothing has been written yet.",
                         cancel: { [weak self] in self?.cancelRunningExports() })
        }
        let finished = jobs.count { $0.status != .waiting && $0.status != .rendering }
        let failed = jobs.count { $0.status == .failed }
        var details: [String] = []
        if !pausedExportVolumes.isEmpty, !jobs.contains(where: { $0.status == .rendering }) {
            details.append("Waiting for space on the disk")
        } else if let left = exportProgressStore.timeEstimate.remaining(at: ProcessInfo.processInfo.systemUptime) {
            details.append(ExportTimeEstimate.text(left))
        }
        if failed > 0 { details.append("\(failed) failed") }
        let isOne = jobs.count == 1
        return .init(
            title: ExportRunReport.runningTitle(finished: finished, total: jobs.count,
                                                onlyFile: jobs.first?.destination.lastPathComponent),
            fraction: exportRunFraction(jobs),
            detail: details.isEmpty ? nil : details.joined(separator: " · "),
            cancelTitle: isOne ? "Cancel Export" : "Cancel All",
            cancelDetail: isOne ? "Stops this export. Your edits stay as they are."
                : "Stops every file not finished yet. Finished files stay.",
            cancel: { [weak self] in self?.cancelRunningExports() }
        )
    }

    private func exportRunFraction(_ jobs: [AppExportJob]) -> Double {
        guard !jobs.isEmpty else { return 0 }
        let sum = jobs.reduce(0.0) { total, job in
            switch job.status {
            case .waiting: total
            case .rendering: total + min(1, max(0, exportJobProgress[job.id] ?? 0))
            case .done, .failed, .cancelled: total + 1
            }
        }
        return sum / Double(jobs.count)
    }

    /// Feeds the time left. Called with each progress report and each finished file.
    func noteExportRunProgress() {
        let jobs = runningExportJobs
        guard !jobs.isEmpty else {
            exportProgressStore.timeEstimate = ExportTimeEstimate()
            return
        }
        exportProgressStore.timeEstimate.record(exportRunFraction(jobs), at: ProcessInfo.processInfo.systemUptime)
    }

    /// Cancels every media export that hasn't finished.
    func cancelRunningExports() {
        // Waiting files first, so none of them starts when a running one stops.
        let waiting = exportJobs.filter { $0.status == .waiting }.map(\.id)
        let rendering = exportJobs.filter { $0.status == .rendering }.map(\.id)
        for id in waiting + rendering { cancelExport(id) }
    }

    /// The last result, while the project it belongs to is open and its Activity row still exists.
    var currentExportResult: ExportRunResult? {
        guard let run = lastExportRun, run.projectID == activeProject?.id else { return nil }
        if let jobID = run.activityJobID, !jobs.contains(jobID) { return nil }
        return run
    }

    // MARK: Finishing

    /// Reports the press `id` belongs to, once none of its files is waiting or being made. Called for every way a job
    /// can end, so a failed or cancelled last file doesn't leave the others unreported.
    func reportExportRunIfSettled(_ id: UUID) {
        guard let job = exportJobs.first(where: { $0.id == id }) else { return }
        let jobs = job.isCombinedGroup ? exportJobs.filter { $0.groupID == job.groupID } : [job]
        guard jobs.allSatisfy({ $0.status != .waiting && $0.status != .rendering }) else { return }
        let done = jobs.filter { $0.status == .done }
        let outputs = done.flatMap { exportActivityShareableOutputs(for: $0) }
        let deliveries = done.flatMap(\.deliveries)
        let findingsCount = deliveries.reduce(0) { $0 + $1.findingAlertCount }
        let checkState = ExportSuccessNotice.checkState(for: deliveries, outputs: outputs)
        let warnings = done.flatMap(\.warnings)
        let activityJobID = job.isCombinedGroup ? job.groupID : job.id
        let copyChangeCount = jobs.compactMap(\.copyToClipboardAtChangeCount).first
        let report = ExportRunReport(
            outputs: outputs,
            done: job.carouselSplitOutputs.isEmpty ? done.count : outputs.count,
            failures: jobs.filter { $0.status == .failed }.map {
                .init(file: $0.destination.lastPathComponent, reason: $0.error ?? "")
            },
            cancelled: jobs.count { $0.status == .cancelled },
            findingsCount: findingsCount,
            warnings: warnings
        )
        let result = ExportRunResult(
            report: report,
            outputs: outputs,
            jobIDs: jobs.map(\.id),
            canRetry: jobs.contains { [.failed, .cancelled].contains($0.status) && $0.grade != nil },
            projectID: activeProject?.id,
            findingsCount: findingsCount,
            checkState: checkState,
            hasDeliveries: !deliveries.isEmpty,
            activityJobID: activityJobID
        )
        lastExportRun = report.outcome == .cancelled ? nil : result

        writeCarouselCaption(for: job, in: jobs)
        // A carousel is one post, so it has one caption: its first slide's.
        let captions = jobs.allSatisfy { $0.groupKind == .carousel }
            ? jobs.prefix(1).map(\.notes.caption)
            : jobs.map(\.notes.caption)
        _ = didCompleteExportHandoff(
            outputs: outputs,
            captionText: (done.isEmpty || copyChangeCount != nil) ? nil : ExportRunReport.sharedCaption(Array(captions)),
            copyCaption: copyChangeCount == nil,
            announceCompletion: false
        )
        if let copyChangeCount {
            announceCopyForWhatsAppRun(result, startedChangeCount: copyChangeCount)
        } else {
            announceExportRun(result)
        }
    }

    private func announceCopyForWhatsAppRun(_ result: ExportRunResult, startedChangeCount: Int) {
        let seeReport: (() -> Void)? = (result.findingsCount > 0 && result.activityJobID != nil) ? { [weak self] in
            if let jobID = result.activityJobID {
                self?.jobs.requestShowDeliveryReport(for: jobID)
            }
        } : nil
        switch result.report.outcome {
        case .done where !result.outputs.isEmpty:
            func keepWhatWasCopied() {
                let readyDetail = result.outputs.count == 1
                    ? "File is ready. Kept what you copied — click Copy to copy it."
                    : "\(result.outputs.count) files are ready. Kept what you copied — click Copy to copy them."
                ExportSuccessCenter.shared.show(result, detailOverride: readyDetail, seeReport: seeReport)
                let notice = ([readyDetail] + result.report.warnings).joined(separator: " ")
                lastCommandNotice = notice
                status = notice
            }
            guard ExportSuccessCenter.shared.pasteboard.changeCount == startedChangeCount else {
                keepWhatWasCopied()
                return
            }
            ExportSuccessCenter.shared.show(result, seeReport: seeReport)
            Task { @MainActor in
                guard let copied = await ExportSuccessCenter.shared.copyOutputs(result.outputs) else {
                    keepWhatWasCopied()
                    return
                }
                let notice = ([copied.message] + result.report.warnings).filter { !$0.isEmpty }.joined(separator: " ")
                lastCommandNotice = notice
                status = notice
            }
        case .cancelled:
            let title = "Copy for WhatsApp cancelled"
            let detail = "Your clipboard was not changed."
            ExportSuccessCenter.shared.show(result, titleOverride: title, detailOverride: detail)
            let notice = "\(title). \(detail)"
            lastCommandNotice = notice
            status = notice
        case .done, .partly, .failed:
            announceExportRun(result)
        }
    }

    private func announceExportRun(_ result: ExportRunResult) {
        // Style & Send makes a Reel from the same press, and tells about both together.
        if FinishScreen.loaded?.takesNotice(for: result.jobIDs) == true { return }
        guard result.report.outcome != .cancelled else { return }
        let checkNote: String? = if result.report.done > 0 && result.findingsCount == 0 {
            switch result.checkState {
            case .checked: nil
            case .notChecked: "Not checked."
            case .partlyChecked: "Partly checked."
            }
        } else {
            nil
        }
        lastCommandNotice = [result.report.sentence, checkNote].compactMap { $0 }.joined(separator: " ")
        let needsReport = result.findingsCount > 0 || result.checkState != .checked
        let seeReport: (() -> Void)? = (needsReport && result.hasDeliveries && result.activityJobID != nil) ? { [weak self] in
            if let jobID = result.activityJobID {
                self?.jobs.requestShowDeliveryReport(for: jobID)
            }
        } : nil
        ExportSuccessCenter.shared.show(
            result,
            retry: result.canRetry ? { [weak self] in self?.retryExportRun(result) } : nil,
            seeReport: seeReport
        )
        // Finder comes forward only when everything worked, was checked and passed; otherwise it would cover what needs checking.
        guard result.report.outcome == .done, result.findingsCount == 0, result.checkState == .checked else { return }
        revealAfterExport(result.outputs)
    }

    /// Runs the files of `result` that failed or were cancelled again.
    func retryExportRun(_ result: ExportRunResult) {
        if let jobID = result.activityJobID {
            jobs.cancelFullDeliveryScan(for: jobID)
        }
        guard let first = exportJobs.first(where: { result.jobIDs.contains($0.id) }) else { return }
        if first.isCombinedGroup, let groupID = first.groupID {
            retryFailedInExportGroup(groupID)
        } else {
            retryExport(first.id)
        }
    }

    /// Writes the caption file of a finished job, where the person asked for one. Carousels write theirs once, when
    /// the last slide settles.
    func writeCaptionFile(at index: Int) {
        let job = exportJobs[index]
        guard job.writeCaptionSidecar, !(job.isCombinedGroup && job.groupKind == .carousel) else { return }
        let notes = job.notes
        if !job.carouselSplitOutputs.isEmpty {
            let folder = job.groupDirectory ?? job.destination.deletingLastPathComponent()
            guard let text = notes.sidecarText() else { return }
            exportJobs[index].captionSidecarOutput = try? PostNotes.writeSidecar(
                text: text, beside: folder.appending(path: "caption.txt"))
            return
        }
        // One file per picture: two formats, or two presets in a set, don't need the same words twice.
        let source = job.source.standardizedFileURL
        let folder = job.destination.deletingLastPathComponent().standardizedFileURL
        let stem = job.destination.deletingPathExtension().lastPathComponent
        let written = exportJobs.contains { other in
            other.id != job.id && other.status == .done && other.captionSidecarOutput != nil
                && other.source.standardizedFileURL == source
                && other.destination.deletingLastPathComponent().standardizedFileURL == folder
                && (job.groupID != nil && other.groupID == job.groupID
                    || other.destination.deletingPathExtension().lastPathComponent == stem)
        }
        guard !written else { return }
        exportJobs[index].captionSidecarOutput = try? PostNotes.writeSidecar(notes, beside: job.destination)
    }

    private func writeCarouselCaption(for job: AppExportJob, in jobs: [AppExportJob]) {
        // Style & Send can make separate files in the same press.
        let slides = jobs.filter { $0.groupKind == .carousel }
        guard job.isCombinedGroup,
              slides.contains(where: { $0.writeCaptionSidecar }), slides.contains(where: { $0.status == .done }),
              !slides.contains(where: { $0.captionSidecarOutput != nil }), let first = slides.first else { return }
        // Every slide keeps its number, so a slide exported again later still matches the file.
        let altTexts = slides.enumerated().map { (index: $0.offset + 1, altText: $0.element.notes.altText) }
        guard let text = PostNotes.carouselSidecarText(caption: first.notes.caption,
                                                       slideAltTexts: altTexts) else { return }
        let folder = first.destination.deletingLastPathComponent()
        guard let written = try? PostNotes.writeSidecar(text: text, beside: folder.appending(path: "caption.txt")),
              let index = exportJobs.firstIndex(where: { $0.id == first.id }) else { return }
        exportJobs[index].captionSidecarOutput = written
    }
}

/// What the last export came to, under the Export button: what was made, and Show in Finder, Share or Retry.
struct ExportRunResultRow: View {
    let workspace: Workspace
    @ObservedObject private var jobs: BackgroundJobs
    let result: ExportRunResult

    init(workspace: Workspace, result: ExportRunResult) {
        self.workspace = workspace
        self.jobs = workspace.jobs
        self.result = result
    }

    private struct CheckLine {
        enum Severity {
            case fault, warning, passed, inspecting, neutral
        }

        let symbol: String
        let iconTint: Color
        let text: String
        let spokenText: String
        let textTint: Color
        let severity: Severity

        init(
            symbol: String,
            iconTint: Color,
            text: String,
            spokenText: String? = nil,
            textTint: Color,
            severity: Severity
        ) {
            self.symbol = symbol
            self.iconTint = iconTint
            self.text = text
            self.spokenText = spokenText ?? text
            self.textTint = textTint
            self.severity = severity
        }
    }

    private static func checkLine(
        for activityJob: BackgroundJob,
        activeScan: ActiveDeliveryScan?,
        result: ExportRunResult
    ) -> CheckLine? {
        guard !activityJob.deliveries.isEmpty else { return nil }
        if let activeScan {
            return CheckLine(
                symbol: "doc.text.magnifyingglass",
                iconTint: LuttyTheme.accent,
                text: "Inspecting · \(activeScan.percent)%",
                spokenText: "Inspecting, \(activeScan.percent) per cent",
                textTint: LuttyTheme.secondary,
                severity: .inspecting
            )
        }
        if activityJob.allDeliveredFilesMissing {
            return CheckLine(
                symbol: "info.circle",
                iconTint: LuttyTheme.secondary,
                text: activityJob.deliveries.count == 1 ? "File moved or deleted" : "Files moved or deleted",
                textTint: LuttyTheme.secondary,
                severity: .neutral
            )
        }
        if activityJob.deliveryHasFault {
            let faultCount = activityJob.deliveries.reduce(0) { total, file in
                file.fileState == .unchanged ? total + file.failureCount : total
            }
            let warningCount = activityJob.deliveryWarningCount
            let text: String = if faultCount > 0 && warningCount > 0 {
                "\(faultCount == 1 ? "1 problem" : "\(faultCount) problems"), \(warningCount) to check"
            } else if faultCount > 0 {
                faultCount == 1 ? "1 problem" : "\(faultCount) problems"
            } else {
                activityJob.deliveries.count == 1 ? "The file has a fault" : "A file has a fault"
            }
            return CheckLine(
                symbol: "xmark.octagon",
                iconTint: LuttyTheme.error,
                text: text,
                textTint: LuttyTheme.error,
                severity: .fault
            )
        }
        let warnings = activityJob.deliveryWarningCount
        if warnings > 0 {
            return CheckLine(
                symbol: "exclamationmark.triangle",
                iconTint: LuttyTheme.warning,
                text: DeliveredFile.thingsToCheckPhrase(warnings),
                textTint: LuttyTheme.secondary,
                severity: .warning
            )
        }
        if activityJob.deliveries.contains(where: { $0.fileState == .missing }) {
            return CheckLine(
                symbol: "exclamationmark.triangle",
                iconTint: LuttyTheme.warning,
                text: "File moved or deleted",
                textTint: LuttyTheme.secondary,
                severity: .warning
            )
        }
        if activityJob.deliveries.contains(where: { $0.fileState == .replaced }) {
            return CheckLine(
                symbol: "exclamationmark.triangle",
                iconTint: LuttyTheme.warning,
                text: "File changed since it was checked",
                textTint: LuttyTheme.secondary,
                severity: .warning
            )
        }
        if let cancelled = activityJob.deliveries.compactMap(\.cancelledScan).last {
            return CheckLine(
                symbol: "info.circle",
                iconTint: LuttyTheme.secondary,
                text: "Inspection cancelled at \(cancelled.percent)%",
                spokenText: "Inspection cancelled at \(cancelled.percent) per cent",
                textTint: LuttyTheme.secondary,
                severity: .neutral
            )
        }
        if activityJob.deliveries.allSatisfy(\.isNotChecked) {
            return CheckLine(
                symbol: "info.circle",
                iconTint: LuttyTheme.secondary,
                text: "Not checked",
                textTint: LuttyTheme.secondary,
                severity: .neutral
            )
        }
        let writtenURLs = Set(result.outputs.map(\.standardizedFileURL))
        let checkedURLs = Set(activityJob.deliveries.map(\.url))
        let allWrittenPassed = !writtenURLs.isEmpty
            && writtenURLs.isSubset(of: checkedURLs)
            && activityJob.deliveries.allSatisfy { file in
                file.fileState == .unchanged
                    && !file.isNotChecked
                    && !file.isPartlyChecked
                    && file.record.report.outcome == .passed
            }
        if !allWrittenPassed {
            return CheckLine(
                symbol: "info.circle",
                iconTint: LuttyTheme.secondary,
                text: "Partly checked",
                textTint: LuttyTheme.secondary,
                severity: .neutral
            )
        }
        let isPartialExport = result.report.outcome == .partly
        let singleWritten = writtenURLs.count == 1
        if activityJob.deliveries.allSatisfy(\.isFullScanned) {
            let text = isPartialExport
                ? (singleWritten ? "Written file inspected, no problems" : "Written files inspected, no problems")
                : "Inspected, no problems found"
            return CheckLine(
                symbol: "checkmark.circle",
                iconTint: LuttyTheme.success,
                text: text,
                textTint: LuttyTheme.secondary,
                severity: .passed
            )
        }
        let text = isPartialExport
            ? (singleWritten ? "Written file checked, no problems" : "Written files checked, no problems")
            : "No problems in the quick check"
        return CheckLine(
            symbol: "checkmark.circle",
            iconTint: LuttyTheme.success,
            text: text,
            textTint: LuttyTheme.secondary,
            severity: .passed
        )
    }

    private func refreshFileStates() {
        if let jobID = result.activityJobID {
            jobs.refreshDeliveryFileStates(for: jobID)
        }
    }

    var body: some View {
        let report = result.report
        let activityJob = result.activityJobID.flatMap { id in
            jobs.entries.first(where: { $0.id == id })
        }
        let activeScan = result.activityJobID.flatMap { jobs.activeDeliveryScans[$0] }
        let checkLine: CheckLine? = if report.done > 0, let activityJob {
            Self.checkLine(for: activityJob, activeScan: activeScan, result: result)
        } else {
            nil
        }
        let (iconName, iconTint): (String, Color) = {
            if report.outcome == .failed {
                return (ExportRunStyle.icon(.failed), ExportRunStyle.tint(.failed))
            }
            if report.outcome == .cancelled {
                return (ExportRunStyle.icon(.cancelled), ExportRunStyle.tint(.cancelled))
            }
            if checkLine?.severity == .fault {
                return ("xmark.octagon.fill", LuttyTheme.error)
            }
            if report.outcome == .partly || checkLine?.severity == .warning || !report.warnings.isEmpty {
                return ("exclamationmark.triangle.fill", LuttyTheme.warning)
            }
            if checkLine?.severity == .passed {
                return (ExportRunStyle.icon(.done), ExportRunStyle.tint(.done))
            }
            if checkLine?.severity == .inspecting {
                return ("doc.text.magnifyingglass", LuttyTheme.accent)
            }
            return ("info.circle", LuttyTheme.secondary)
        }()
        let detailText: String = if checkLine != nil && report.findingsCount > 0 {
            ExportRunReport(
                outputs: result.outputs,
                done: report.done,
                failures: report.failures,
                cancelled: report.cancelled,
                findingsCount: 0
            ).detail
        } else {
            report.detail
        }
        let shareable = ShareButton.shareableOutputs(finished: true, outputs: result.outputs) {
            activityJob?.cachedDeliveredFileExists($0) ?? FileManager.default.fileExists(atPath: $0.path)
        }
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: iconName)
                    .foregroundStyle(iconTint)
                    .accessibilityHidden(true)
                Text(report.title)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                LuttyCloseButton(label: "Dismiss", detail: "Hides this result. The files stay in Exports.",
                                 accessibilityIdentifier: "lutty.export.result.dismiss") {
                    workspace.lastExportRun = nil
                }
            }
            if !detailText.isEmpty {
                Text(detailText)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            ForEach(report.warnings, id: \.self) { warning in
                Text(warning)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let checkLine, let jobID = result.activityJobID {
                Button {
                    jobs.requestShowDeliveryReport(for: jobID)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: checkLine.symbol)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(checkLine.iconTint)
                            .accessibilityHidden(true)
                        Text(checkLine.text)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(checkLine.textTint)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text("See Report")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(checkLine.spokenText). See Report")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    jobs.requestShowDeliveryReport(for: jobID)
                }
                .optionTooltip("See Report", detail: "Shows what was checked.")
                .accessibilityIdentifier("lutty.export.result.seeReport")
            }
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                if !result.outputs.isEmpty {
                    let missing = activityJob?.allDeliveredFilesMissing ?? shareable.isEmpty
                    LuttyIconButton(title: "Show in Finder", systemImage: "folder",
                                    detail: result.outputs.count == 1 ? "Selects the exported file."
                                        : "Selects all \(result.outputs.count) exported files.",
                                    showsTitle: true) {
                        ExportSuccessCenter.shared.revealOutputs(result.outputs)
                    }
                    .luttyDisabled(reason: missing ? "The file has been moved or deleted." : nil, title: "Show in Finder")
                    .accessibilityIdentifier("lutty.export.result.showInFinder")
                    .tutorialTarget(.revealExport)
                }
                if !shareable.isEmpty { ShareButton(urls: shareable) }
                if result.canRetry {
                    LuttyIconButton(title: "Retry", systemImage: "arrow.clockwise",
                                    detail: "Exports only the files that didn't finish, with the same edits and settings.",
                                    showsTitle: true) {
                        workspace.retryExportRun(result)
                    }
                    .accessibilityIdentifier("lutty.export.result.retry")
                }
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.result")
        .onAppear(perform: refreshFileStates)
        .onChange(of: result.id) { _, _ in refreshFileStates() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshFileStates()
        }
    }
}

/// How each outcome looks. The symbol changes as well as the colour.
enum ExportRunStyle {
    static func icon(_ outcome: ExportRunReport.Outcome) -> String {
        switch outcome {
        case .done: "checkmark.circle.fill"
        case .partly: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "minus.circle"
        }
    }

    @MainActor
    static func tint(_ outcome: ExportRunReport.Outcome) -> Color {
        switch outcome {
        case .done: LuttyTheme.success
        case .partly: LuttyTheme.warning
        case .failed: LuttyTheme.error
        case .cancelled: LuttyTheme.secondary
        }
    }
}
