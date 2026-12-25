import Combine
import Foundation
import LuttyCore
import LuttyRecord
import SwiftUI
import LuttyProject

// Analyse on Open (NEXT-FEATURES.md:107). An opt-in setting on the open folder queues capture metadata (plan 53),
// cull scores (plan 51) and moments (plan 54, when available) as low-priority background jobs, visible in Jobs
// and paused during playback, export or workflows. When enabled, a real macOS FSEventStream (`FolderWatcher`)
// also watches the open folder so newly arriving media files are added and analysed automatically.
//
// Cache reuse: `FolderAnalysisRunner` pre-checks `AnalysisCache` before starting any work. If 100% of files
// already hit cache, it returns immediately with zero decoding and without creating a `BackgroundJob`.
//
// Safety: never runs a step that requires the network or a model download without explicit opt-in, and never
// writes edit decisions or history entries.

@MainActor
private final class FolderAnalyzeControlState {
    var userPaused = false
    var overridePause = false
    var schedulerPauseReason: AnalysisScheduler.PauseReason?
    var schedulerEventHandlerID: UUID?
    let pauseSignal = PassthroughSubject<Void, Never>()

    func cleanupHandler() {
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
    }
}

@MainActor
enum FolderAnalyzeControlRegistry {
    fileprivate static var states: [ObjectIdentifier: FolderAnalyzeControlState] = [:]

    fileprivate static func state(for workspace: Workspace) -> FolderAnalyzeControlState {
        let key = ObjectIdentifier(workspace)
        if let existing = states[key] { return existing }
        let created = FolderAnalyzeControlState()
        states[key] = created
        workspace.teardownBag.storeCleanup("folderAnalyzeControl") {
            Task { @MainActor in
                FolderAnalyzeControlRegistry.remove(forKey: key)
            }
        }
        return created
    }

    static func remove(for workspace: Workspace) {
        workspace.teardownBag.removeCleanup("folderAnalyzeControl")
        remove(forKey: ObjectIdentifier(workspace))
    }

    static func clear(for workspace: Workspace) {
        remove(for: workspace)
    }

    private static func remove(forKey key: ObjectIdentifier) {
        states.removeValue(forKey: key)?.cleanupHandler()
    }
}

@MainActor
extension Workspace {
    // MARK: Setting

    /// Whether the open folder has Analyse on Open switched on. Off when the library cannot be saved.
    var folderAnalyzeSetting: Bool {
        guard saveEnabled, let currentFolder else { return false }
        return libraryGlobal.defaults[LibraryPathKey.normalizedFolderPath(currentFolder.path)]?.analyzeOnOpen == true
    }

    /// Switches Analyse on Open for the open folder. A folder preference saved with the library, never an edit.
    func setFolderAnalyze(_ enabled: Bool) {
        guard saveEnabled, let currentFolder else { return }
        let folderKey = LibraryPathKey.normalizedFolderPath(currentFolder.path)
        var settings = libraryGlobal.defaults[folderKey] ?? .init()
        guard (settings.analyzeOnOpen == true) != enabled else { return }
        settings.analyzeOnOpen = enabled ? true : nil
        libraryGlobal.defaults[folderKey] = settings
        pendingLibraryMutations.setFolderDefaults(settings, forFolderPath: folderKey)
        scheduleLibraryWrite()
        folderAnalyzeEnabled = enabled
        if enabled {
            status = "Analyse on Open is on for \(currentFolder.lastPathComponent)."
            updateFolderWatcher()
            scheduleFolderAnalyze()
        } else {
            cancelFolderAnalyze(detail: "Switched off.", stopWatcher: true)
            status = "Analyse on Open is off for \(currentFolder.lastPathComponent)."
        }
    }

    // MARK: Scheduling & Cancellation

    /// Queues Analyse on Open for the open folder (or a newly arrived subset of `urls`).
    /// Skips creating a `BackgroundJob` when all files already hit `AnalysisCache`.
    func scheduleFolderAnalyze(urls: [URL]? = nil) {
        let enabled = folderAnalyzeSetting
        if folderAnalyzeEnabled != enabled { folderAnalyzeEnabled = enabled }
        guard enabled, !isCaptureSession, let folder = currentFolder, folderScan == nil else { return }

        let folderPrefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        let sourceURLs = picturePairs.pictures(urls ?? media)
        let targets = sourceURLs.filter { url in
            url.path.hasPrefix(folderPrefix) && MediaFiles.isMedia(url)
        }
        guard !targets.isEmpty else { return }

        if folderAnalyzeTask != nil {
            if urls == nil {
                folderAnalyzeHasPendingFullScan = true
            } else {
                var existing = Set(folderAnalyzePendingURLs)
                for url in targets where existing.insert(url).inserted {
                    folderAnalyzePendingURLs.append(url)
                }
            }
            return
        }

        folderAnalyzeRequest += 1
        let request = folderAnalyzeRequest
        let scan = folderScanRequest
        folderAnalyzeTask = Task(priority: .utility) { [weak self] in
            await self?.runFolderAnalyze(targets, folder: folder, request: request, scan: scan)
        }
    }

    /// Cancels any queued or running Analyse on Open work, and optionally stops the folder watcher.
    func cancelFolderAnalyze(detail: String? = nil, stopWatcher: Bool = false) {
        folderAnalyzeRequest += 1
        folderAnalyzeTask?.cancel()
        folderAnalyzeTask = nil
        folderAnalyzePendingURLs.removeAll()
        folderAnalyzeHasPendingFullScan = false
        FolderAnalyzeControlRegistry.clear(for: self)
        releaseFolderAnalyzeWaiter(throwing: CancellationError())
        mediaCatalog.flushAdoptedMetadata()
        if stopWatcher {
            stopFolderWatcher()
        }
        if let job = folderAnalyzeJob {
            jobs.finish(job, state: .cancelled, detail: detail)
            folderAnalyzeJob = nil
        }
    }

    // MARK: Folder Watcher

    /// Starts, restarts, or stops the open folder's `FolderWatcher` to match `folderAnalyzeSetting`,
    /// `currentFolder`, and `includeSubfolders`.
    func updateFolderWatcher() {
        let enabled = folderAnalyzeSetting
        if folderAnalyzeEnabled != enabled { folderAnalyzeEnabled = enabled }
        guard enabled, !isCaptureSession, let folder = currentFolder, folderScan == nil else {
            stopFolderWatcher()
            return
        }
        if let watcher = folderAnalyzeWatcher,
           watcher.isRunning,
           folderAnalyzeWatchedFolder == folder,
           folderAnalyzeWatchedRecursive == includeSubfolders {
            watcher.markKnown(media)
            return
        }
        stopFolderWatcher()
        let watcher = FolderWatcher(
            folder: folder,
            includeSubfolders: includeSubfolders,
            initialKnownURLs: media
        ) { [weak self] newFiles in
            Task { @MainActor [weak self] in
                self?.handleWatchedFolderNewFiles(newFiles, in: folder)
            }
        }
        if watcher.start() {
            folderAnalyzeWatcher = watcher
            folderAnalyzeWatchedFolder = folder
            folderAnalyzeWatchedRecursive = includeSubfolders
        }
    }

    private func stopFolderWatcher() {
        folderAnalyzeWatcher?.stop()
        folderAnalyzeWatcher = nil
        folderAnalyzeWatchedFolder = nil
        folderAnalyzeWatchedRecursive = false
    }

    /// Appends newly arrived watched-folder media without disrupting the current selection or playhead,
    /// then analyses only those newly arrived files.
    private func handleWatchedFolderNewFiles(_ newFiles: [URL], in folder: URL) {
        guard currentFolder == folder, folderAnalyzeSetting, folderScan == nil else { return }
        let existing = Set(media).union(removedMedia)
        let arrivals = newFiles
            .map(\.standardizedFileURL)
            .filter { MediaFiles.isMedia($0) && !existing.contains($0) }
        guard !arrivals.isEmpty else { return }
        folderFiles.formUnion(arrivals)
        // `finishAdd` preserves `selection` and `playhead` when `replaceMedia == false` and `selection != nil`,
        // records `inheritedDefaults` without `analyzeOnOpen`/`enhance`, and schedules analysis on `imported`.
        add(arrivals, replaceMedia: false, preservingOrder: true, individually: false)
    }

    // MARK: Pausing

    func pauseFolderAnalyze() {
        guard folderAnalyzeTask != nil else { return }
        let control = FolderAnalyzeControlRegistry.state(for: self)
        control.userPaused = true
        control.overridePause = false
        if let job = folderAnalyzeJob {
            jobs.markPaused(job, reason: .userPaused)
        }
        control.pauseSignal.send()
    }

    func resumeFolderAnalyze(overrideSystem: Bool = false) {
        guard folderAnalyzeTask != nil else { return }
        let control = FolderAnalyzeControlRegistry.state(for: self)
        control.userPaused = false
        if overrideSystem {
            control.overridePause = true
        }
        if let job = folderAnalyzeJob {
            if let reason = folderAnalyzeStructuredPauseReason() {
                jobs.markPaused(job, reason: reason)
            } else {
                jobs.markResumed(job)
            }
        }
        control.pauseSignal.send()
    }

    private func folderAnalyzeStructuredPauseReason() -> AnalysisScheduler.PauseReason? {
        let control = FolderAnalyzeControlRegistry.states[ObjectIdentifier(self)]
        if control?.userPaused == true { return .userPaused }
        if control?.overridePause == true { return nil }
        if let schedulerReason = control?.schedulerPauseReason { return schedulerReason }
        if liveActivityPauseReason == nil, playing { return .playbackActive }
        return nil
    }

    /// Why Analyse on Open should pause before the next chunk of `step`, or nil when ready to proceed.
    func folderAnalyzePauseReason(for step: FolderAnalysisStep) -> String? {
        let control = FolderAnalyzeControlRegistry.states[ObjectIdentifier(self)]
        if control?.userPaused == true { return "Paused" }
        if control?.overridePause == true { return nil }
        if let schedulerReason = control?.schedulerPauseReason {
            return schedulerReason.statusLine
        }
        if let livePause = liveActivityPauseReason {
            return livePause.statusLine
        }
        if playing { return "Paused during playback" }
        if isExportBusy { return "Paused during export" }
        if automation.running { return "Paused during workflow" }
        if step == .cull, cull.progress.running { return "Paused during Cull analysis" }
        if step == .moments, moments.running { return "Paused during Find Moments" }
        return nil
    }

    private func folderAnalyzePauseTriggers(for step: FolderAnalysisStep) -> [AnyPublisher<Void, Never>] {
        let control = FolderAnalyzeControlRegistry.state(for: self)
        var triggers: [AnyPublisher<Void, Never>] = [
            control.pauseSignal.eraseToAnyPublisher(),
        ] + backgroundAnalysisPauseTriggers + [
            automation.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        if step == .cull {
            triggers.append(cull.$progress.map { _ in () }.eraseToAnyPublisher())
        }
        if step == .moments {
            triggers.append(moments.$running.map { _ in () }.eraseToAnyPublisher())
        }
        return triggers
    }

    func releaseFolderAnalyzeWaiter(forRequest request: Int? = nil, throwing error: (any Error)? = nil) {
        folderAnalyzePauseWaiter.release(forRequest: request, throwing: error)
    }

    // MARK: Running

    private func folderAnalyzeCurrent(_ request: Int, scan: Int, folder: URL) -> Bool {
        folderAnalyzeTask != nil && folderAnalyzeRequest == request && folderScanRequest == scan
            && currentFolder == folder && folderAnalyzeSetting && !Task.isCancelled
    }

    private func runFolderAnalyze(_ targets: [URL], folder: URL, request: Int, scan: Int) async {
        var explicitProfiles: [URL: InputProfile] = [:]
        for url in targets {
            if !inputFollowsCameraTag(url) {
                let profile = resolvedGrade(for: url).input
                explicitProfiles[url] = profile
                explicitProfiles[url.standardizedFileURL] = profile
            }
        }
        let immutableProfiles = explicitProfiles

        let control = FolderAnalyzeControlRegistry.state(for: self)
        control.userPaused = false
        control.overridePause = false
        control.cleanupHandler()
        control.schedulerPauseReason = await AnalysisScheduler.shared.currentSystemPauseReason()
        let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] _, event in
            switch event {
            case .paused, .resumed:
                Task { @MainActor [weak self] in
                    guard let self, self.folderAnalyzeCurrent(request, scan: scan, folder: folder) else { return }
                    let systemReason = await AnalysisScheduler.shared.currentSystemPauseReason()
                    guard self.folderAnalyzeCurrent(request, scan: scan, folder: folder) else { return }
                    let state = FolderAnalyzeControlRegistry.state(for: self)
                    state.schedulerPauseReason = systemReason
                    state.pauseSignal.send()
                    if let job = self.folderAnalyzeJob {
                        if let reason = self.folderAnalyzeStructuredPauseReason() {
                            self.jobs.markPaused(job, reason: reason)
                        } else {
                            self.jobs.markResumed(job)
                        }
                    }
                }
            default:
                break
            }
        }
        guard folderAnalyzeCurrent(request, scan: scan, folder: folder) else {
            await AnalysisScheduler.shared.removeEventHandler(handlerID)
            return
        }
        control.schedulerEventHandlerID = handlerID

        let runner = FolderAnalysisRunner(
            cache: AnalysisCache.shared,
            steps: FolderAnalysisStep.allCases
        )
        let pauseGate = CombineFolderAnalysisPauseGate(
            waiter: folderAnalyzePauseWaiter,
            request: request,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.folderAnalyzeTask != nil && self.folderAnalyzeRequest == request
            },
            pauseReason: { [weak self] step in
                self?.folderAnalyzePauseReason(for: step)
            },
            triggers: { [weak self] step in
                self?.folderAnalyzePauseTriggers(for: step) ?? []
            }
        )

        let report = await runner.run(
            urls: targets,
            inputProfileForURL: { url in
                immutableProfiles[url] ?? immutableProfiles[url.standardizedFileURL]
            },
            pauseGate: pauseGate,
            onWorkDetected: { [weak self] totalUnits in
                await MainActor.run { [weak self] in
                    guard let self, self.folderAnalyzeCurrent(request, scan: scan, folder: folder),
                          self.folderAnalyzeJob == nil else { return }
                    let job = self.jobs.start(
                        "Analyse on Open",
                        kind: .analysis,
                        detail: "\(folder.lastPathComponent) · 0 of \(totalUnits)",
                        scope: folder.lastPathComponent,
                        resumable: true,
                        sourceDestination: .media,
                        deduplicationKey: "folder-analyze:\(folder.standardizedFileURL.path)",
                        pauseControls: BackgroundJob.PauseControls(
                            onPause: { [weak self] in self?.pauseFolderAnalyze() },
                            onResume: { [weak self] in self?.resumeFolderAnalyze(overrideSystem: false) },
                            onRunNow: { [weak self] in self?.resumeFolderAnalyze(overrideSystem: true) }
                        ),
                        cancellation: { [weak self] in
                            self?.cancelFolderAnalyze(detail: "Stopped.")
                        }
                    )
                    self.folderAnalyzeJob = job
                    if let reason = self.folderAnalyzeStructuredPauseReason() {
                        self.jobs.markPaused(job, reason: reason)
                    } else if let livePause = self.liveActivityPauseReason {
                        self.jobs.update(job, detail: livePause.statusLine)
                    }
                }
            },
            onMetadataBatch: { [weak self] results, fingerprints in
                await MainActor.run { [weak self] in
                    guard let self, self.folderAnalyzeCurrent(request, scan: scan, folder: folder) else { return }
                    self.mediaCatalog.adoptCachedMetadata(results, fingerprints: fingerprints)
                }
            },
            onMomentsBatch: { [weak self] analyzedVideos in
                await MainActor.run { [weak self] in
                    guard let self, self.folderAnalyzeCurrent(request, scan: scan, folder: folder) else { return }
                    self.moments.loadWarmCache(for: analyzedVideos)
                }
            },
            onProgress: { [weak self] progress in
                await MainActor.run { [weak self] in
                    guard let self, self.folderAnalyzeCurrent(request, scan: scan, folder: folder) else { return }
                    if progress.step != .metadata {
                        self.mediaCatalog.flushAdoptedMetadata()
                    }
                    guard let job = self.folderAnalyzeJob else { return }
                    if let pause = progress.pauseReason {
                        if let reason = self.folderAnalyzeStructuredPauseReason() {
                            self.jobs.markPaused(job, reason: reason)
                        } else {
                            self.jobs.markResumed(job, detail: pause)
                            self.jobs.update(job, detail: pause, completed: progress.completed, total: progress.total)
                        }
                    } else {
                        let detail: String
                        if let step = progress.step {
                            detail = "\(folder.lastPathComponent) · \(step.title) (\(progress.completed)/\(progress.total))"
                        } else {
                            detail = "\(folder.lastPathComponent) · \(progress.completed)/\(progress.total)"
                        }
                        self.jobs.markResumed(job, detail: detail)
                        self.jobs.update(job, detail: detail, completed: progress.completed, total: progress.total)
                    }
                }
            }
        )

        if control.schedulerEventHandlerID == handlerID {
            control.schedulerEventHandlerID = nil
        }
        await AnalysisScheduler.shared.removeEventHandler(handlerID)

        guard folderAnalyzeRequest == request else { return }
        finishFolderAnalyzeRun(report, folder: folder)
    }

    private func finishFolderAnalyzeRun(_ report: FolderAnalysisReport, folder: URL) {
        folderAnalyzeRequest += 1
        FolderAnalyzeControlRegistry.clear(for: self)
        releaseFolderAnalyzeWaiter()
        folderAnalyzeTask = nil
        mediaCatalog.flushAdoptedMetadata()
        if let job = folderAnalyzeJob {
            if report.cancelled {
                jobs.finish(job, state: .cancelled, detail: "Stopped.")
            } else {
                var parts: [String] = []
                if report.newlyAnalyzedCount > 0 {
                    parts.append("\(report.newlyAnalyzedCount) analysed")
                }
                if report.failedCount > 0 {
                    parts.append("\(report.failedCount) failed")
                }
                let summary = parts.isEmpty ? "Up to date" : parts.joined(separator: " · ")
                jobs.finish(job, state: .completed, detail: "\(folder.lastPathComponent) · \(summary)")
            }
            folderAnalyzeJob = nil
        }

        guard folderAnalyzeSetting, currentFolder == folder, folderScan == nil else {
            folderAnalyzePendingURLs.removeAll()
            folderAnalyzeHasPendingFullScan = false
            return
        }
        if folderAnalyzeHasPendingFullScan {
            folderAnalyzeHasPendingFullScan = false
            folderAnalyzePendingURLs.removeAll()
            scheduleFolderAnalyze()
        } else if !folderAnalyzePendingURLs.isEmpty {
            let next = folderAnalyzePendingURLs
            folderAnalyzePendingURLs.removeAll()
            scheduleFolderAnalyze(urls: next)
        }
    }
}

/// Media's switch for Analyse on Open, shown for an opened folder when the library can be saved.
struct FolderAnalyzeToggle: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.currentFolder != nil, workspace.saveEnabled {
            Toggle("Analyse on Open", isOn: Binding(get: { workspace.folderAnalyzeEnabled },
                                                    set: { workspace.setFolderAnalyze($0) }))
                .optionTooltip("Analyse on Open", detail: "Queue capture metadata, cull scores and moments in the background when this folder opens, "
                    + "and watch for newly arriving files. Pauses during playback and export. Never runs network "
                    + "lookups or model downloads without opt-in. Saved for this folder only.")
        }
    }
}
