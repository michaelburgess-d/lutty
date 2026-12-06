import Combine
import Foundation
import LuttyCore

/// Observable state, warm-cache hydration, and bounded background analysis for Automatic Moments (Plan 54).
///
/// Suggested moments live here and in `AnalysisCache`; they are never written to undo history until the user
/// keeps, adjusts, or dismisses one. Analysis pauses while a clip plays or an export renders, and shows one
/// cancellable `.analysis` entry in `BackgroundJobs` after 500 ms.
@MainActor
final class MomentsController: ObservableObject {
    private weak var workspace: Workspace?

    @Published private(set) var suggestedByFile: [URL: [Moment]] = [:]
    @Published private(set) var interestByFile: [URL: ClipInterest] = [:]
    @Published private(set) var analyzed: Set<URL> = []
    @Published private(set) var running = false
    @Published private(set) var paused = false
    @Published private(set) var completedCount = 0
    @Published private(set) var totalCount = 0
    @Published var playMomentsOnly = false
    @Published private(set) var revision = 0

    private var subscriptions: Set<AnyCancellable> = []
    private var analysisTask: Task<Void, Never>?
    private var cacheTask: Task<Void, Never>?
    private var jobDelayTask: Task<Void, Never>?
    private var activeJobID: UUID?
    private var runToken = UUID()
    private var cacheToken = UUID()
    private var inFlightCacheURLs: Set<URL> = []
    private var queuedCacheURLs: [URL] = []
    private var queuedCacheForceReload: Set<URL> = []
    private var activeAnalysisTargets: Set<URL> = []
    private var userPaused = false
    private var overridePause = false
    private var currentPauseReason: AnalysisScheduler.PauseReason?
    private var schedulerEventHandlerID: UUID?

    init(workspace: Workspace) {
        self.workspace = workspace
        workspace.$media
            .sink { [weak self] urls in
                MainActor.assumeIsolated { self?.mediaChanged(urls) }
            }
            .store(in: &subscriptions)
        workspace.$selection
            .removeDuplicates()
            .sink { [weak self] url in
                MainActor.assumeIsolated {
                    if let url { self?.loadWarmCache(for: [url]) }
                }
            }
            .store(in: &subscriptions)
    }

    deinit {
        analysisTask?.cancel()
        cacheTask?.cancel()
        jobDelayTask?.cancel()
        if let handlerID = schedulerEventHandlerID {
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
    }

    // MARK: - Queries

    func suggested(for url: URL) -> [Moment] {
        suggestedByFile[url] ?? []
    }

    func resolvedMoments(for url: URL, committed: ClipMoments) -> [Moment] {
        ClipMoments.resolve(committed: committed, suggested: suggested(for: url))
    }

    func interest(for url: URL, committed: ClipMoments) -> ClipInterest? {
        let resolved = resolvedMoments(for: url, committed: committed)
        if let stored = interestByFile[url] {
            return ClipInterest.summarize(moments: resolved, heatBins: stored.heatBins)
        }
        guard !resolved.isEmpty else { return nil }
        return ClipInterest.summarize(moments: resolved)
    }

    func activeSuggestions(for url: URL) -> [Moment] {
        let committed = workspace?.clipMoments(for: url) ?? ClipMoments()
        return resolvedMoments(for: url, committed: committed).filter { $0.state == .suggested }
    }

    func hasSuggestions(for url: URL) -> Bool {
        !activeSuggestions(for: url).isEmpty
    }

    func cameraLogTagsChanged(for urls: [URL]) {
        loadWarmCache(for: urls, forceReload: true)
    }

    func notifyCommittedChanged(for url: URL) {
        guard let workspace else { return }
        if let stored = interestByFile[url] {
            let resolved = resolvedMoments(for: url, committed: workspace.clipMoments(for: url))
            interestByFile[url] = ClipInterest.summarize(moments: resolved, heatBins: stored.heatBins)
        }
        revision &+= 1
        notifyWorkspaceIfNeeded(affectsCurrentSelection: workspace.selection == url)
    }

    func clearSuggestions(for url: URL) {
        let hadSuggested = suggestedByFile.removeValue(forKey: url) != nil
        guard let workspace else { return }
        let committed = workspace.clipMoments(for: url)
        if let stored = interestByFile[url] {
            let activeCommitted = committed.moments.filter { $0.state != .dismissed }
            if activeCommitted.isEmpty {
                interestByFile[url] = ClipInterest(interest: 0, momentCount: 0, interestingSeconds: 0,
                                                   reasons: [], heatBins: stored.heatBins)
            } else {
                interestByFile[url] = ClipInterest.summarize(moments: activeCommitted, heatBins: stored.heatBins)
            }
        }
        if hadSuggested {
            revision &+= 1
            notifyWorkspaceIfNeeded(affectsCurrentSelection: workspace.selection == url)
        }
    }

    // MARK: - Warm Cache Hydration

    private func currentWorkspaceURLs(mediaOverride: [URL]? = nil) -> Set<URL> {
        let mediaURLs = mediaOverride ?? workspace?.media ?? []
        let exampleURLs = workspace?.examples ?? []
        return Set(mediaURLs).union(exampleURLs)
    }

    private func mediaChanged(_ urls: [URL]) {
        let retained = currentWorkspaceURLs(mediaOverride: urls)
        suggestedByFile = suggestedByFile.filter { retained.contains($0.key) }
        interestByFile = interestByFile.filter { retained.contains($0.key) }
        analyzed = analyzed.intersection(retained)
        queuedCacheURLs = queuedCacheURLs.filter { retained.contains($0) }
        queuedCacheForceReload = queuedCacheForceReload.intersection(retained)
        if cacheTask != nil, !inFlightCacheURLs.isSubset(of: retained) {
            cacheToken = UUID()
            cacheTask?.cancel()
            cacheTask = nil
            inFlightCacheURLs.removeAll()
        }
        if running, !activeAnalysisTargets.isSubset(of: retained) {
            cancelAnalysis(restarting: true)
        }
        loadWarmCache(for: urls)
    }

    /// Reads cached moment signals off the main actor without decoding any media,
    /// populating heat strips, Interest/Moments sort, and timeline suggestions immediately.
    func loadWarmCache(for urls: [URL], forceReload: Bool = false) {
        guard workspace != nil else { return }
        let retained = currentWorkspaceURLs()
        var seen = Set<URL>()
        let candidates = urls.filter { url in
            retained.contains(url) && GradeEngine.isVideo(url) && seen.insert(url).inserted
        }
        let targets = candidates.filter { url in
            if forceReload { return true }
            return !analyzed.contains(url) && !inFlightCacheURLs.contains(url)
        }
        guard !targets.isEmpty else { return }

        if cacheTask != nil {
            for url in targets {
                if !queuedCacheURLs.contains(url) {
                    queuedCacheURLs.append(url)
                }
                if forceReload {
                    queuedCacheForceReload.insert(url)
                }
            }
            return
        }

        startWarmCacheTask(for: targets, forceReloadSet: forceReload ? Set(targets) : [])
    }

    private func startWarmCacheTask(for targets: [URL], forceReloadSet: Set<URL>) {
        guard let workspace, !targets.isEmpty else { return }

        struct LookupSpec: Sendable {
            let url: URL
            let committed: ClipMoments
            let timeline: TimelineEdits
            let inputProfile: InputProfile?
            let forceReload: Bool
        }

        let specs: [LookupSpec] = targets.map { url in
            let grade = workspace.resolvedGrade(for: url)
            return LookupSpec(
                url: url,
                committed: workspace.clipMoments(for: url),
                timeline: grade.timeline,
                inputProfile: grade.input,
                forceReload: forceReloadSet.contains(url)
            )
        }

        let token = UUID()
        cacheToken = token
        inFlightCacheURLs = Set(targets)
        cacheTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { () -> (hits: [(URL, MomentAnalyzer.Result)], forcedMisses: [URL]) in
                var hits: [(URL, MomentAnalyzer.Result)] = []
                var forcedMisses: [URL] = []
                for spec in specs {
                    if Task.isCancelled { break }
                    if let cached = MomentAnalyzer.cachedResult(
                        for: spec.url,
                        committed: spec.committed,
                        timeline: spec.timeline,
                        inputProfile: spec.inputProfile,
                        cache: .shared
                    ) {
                        hits.append((spec.url, cached))
                    } else if spec.forceReload {
                        forcedMisses.append(spec.url)
                    }
                }
                return (hits, forcedMisses)
            }
            let outcome = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self, self.cacheToken == token else { return }
            self.cacheTask = nil
            self.inFlightCacheURLs.removeAll()

            if let workspace = self.workspace {
                let retained = self.currentWorkspaceURLs()
                var changed = false
                var affectsSelection = false
                for (url, result) in outcome.hits where retained.contains(url) {
                    self.suggestedByFile[url] = result.suggested
                    let currentCommitted = workspace.clipMoments(for: url)
                    let resolved = self.resolvedMoments(for: url, committed: currentCommitted)
                    self.interestByFile[url] = ClipInterest.summarize(moments: resolved, heatBins: result.interest.heatBins)
                    self.analyzed.insert(url)
                    changed = true
                    if workspace.selection == url { affectsSelection = true }
                }
                for url in outcome.forcedMisses where retained.contains(url) {
                    let removedSuggested = self.suggestedByFile.removeValue(forKey: url) != nil
                    let removedInterest = self.interestByFile.removeValue(forKey: url) != nil
                    let removedAnalyzed = self.analyzed.remove(url) != nil
                    if removedSuggested || removedInterest || removedAnalyzed {
                        changed = true
                        if workspace.selection == url { affectsSelection = true }
                    }
                }
                if changed {
                    self.revision &+= 1
                    self.notifyWorkspaceIfNeeded(affectsCurrentSelection: affectsSelection)
                }
            }

            if !self.queuedCacheURLs.isEmpty {
                let retained = self.currentWorkspaceURLs()
                let nextForce = self.queuedCacheForceReload.intersection(retained)
                let nextURLs = self.queuedCacheURLs.filter { url in
                    retained.contains(url) && GradeEngine.isVideo(url)
                        && (nextForce.contains(url) || !self.analyzed.contains(url))
                }
                self.queuedCacheURLs.removeAll()
                self.queuedCacheForceReload.removeAll()
                if !nextURLs.isEmpty {
                    self.startWarmCacheTask(for: nextURLs, forceReloadSet: nextForce)
                }
            }
        }
    }

    // MARK: - Background Analysis

    func pauseAnalysis() {
        guard running else { return }
        userPaused = true
        overridePause = false
        applyPauseState(.userPaused)
    }

    func resumeAnalysis(overrideSystem: Bool = false) {
        guard running else { return }
        userPaused = false
        if overrideSystem {
            overridePause = true
        }
        if overridePause {
            applyPauseState(nil)
        } else {
            Task { @MainActor [weak self] in
                guard let self, self.running else { return }
                let reason = await self.effectivePauseReason()
                self.applyPauseState(reason, exportBusy: self.isExportBusy())
            }
        }
    }

    func cancelAnalysis(restarting: Bool = false) {
        let wasRunning = running
        runToken = UUID()
        activeAnalysisTargets.removeAll()
        analysisTask?.cancel()
        analysisTask = nil
        jobDelayTask?.cancel()
        jobDelayTask = nil
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        if let jobID = activeJobID {
            workspace?.jobs.finish(jobID, state: .cancelled)
            activeJobID = nil
        }
        running = false
        paused = false
        userPaused = false
        overridePause = false
        currentPauseReason = nil
        if !restarting && wasRunning && workspace?.folderAnalyzeSetting == true {
            workspace?.scheduleFolderAnalyze()
        }
    }

    func findMoments(for urls: [URL], force: Bool = false) {
        guard let workspace else { return }
        var seen = Set<URL>()
        let videos = urls.filter { GradeEngine.isVideo($0) && seen.insert($0).inserted }
        guard !videos.isEmpty else {
            workspace.status = "Select a video clip to find moments."
            return
        }

        cancelAnalysis(restarting: true)
        let token = UUID()
        runToken = token
        activeAnalysisTargets = Set(videos)
        running = true
        paused = false
        userPaused = false
        overridePause = false
        currentPauseReason = nil
        completedCount = 0
        totalCount = videos.count

        struct TargetSpec: Sendable {
            let url: URL
            let committed: ClipMoments
            let timeline: TimelineEdits
            let inputProfile: InputProfile?
        }

        let specs: [TargetSpec] = videos.map { url in
            let grade = workspace.resolvedGrade(for: url)
            let inputProfile: InputProfile? = workspace.inputFollowsCameraTag(url) ? nil : grade.input
            return TargetSpec(
                url: url,
                committed: workspace.clipMoments(for: url),
                timeline: grade.timeline,
                inputProfile: inputProfile
            )
        }

        let jobTitle = specs.count == 1
            ? "Find Moments · \(specs[0].url.lastPathComponent)"
            : "Find Moments (\(specs.count) clips)"
        let jobScope = specs.count == 1
            ? specs[0].url.lastPathComponent
            : "\(specs.count) clips"
        let dedupKey = specs.count == 1
            ? "moments:\(specs[0].url.standardizedFileURL.path)"
            : "moments:batch:\(specs.count)"

        // Show one cancellable `.analysis` job in Jobs only if the run exceeds 500 ms.
        jobDelayTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            guard let self, self.runToken == token, self.running, let workspace = self.workspace else { return }
            let jobID = workspace.jobs.start(
                jobTitle,
                kind: .analysis,
                detail: self.jobDetailText(),
                scope: jobScope,
                resumable: true,
                sourceDestination: .mediaMoments,
                deduplicationKey: dedupKey,
                pauseControls: BackgroundJob.PauseControls(
                    onPause: { [weak self] in self?.pauseAnalysis() },
                    onResume: { [weak self] in self?.resumeAnalysis(overrideSystem: false) },
                    onRunNow: { [weak self] in self?.resumeAnalysis(overrideSystem: true) }
                ),
                cancellation: { [weak self] in
                    Task { @MainActor in self?.cancelAnalysis() }
                }
            )
            workspace.jobs.update(jobID, detail: self.jobDetailText(),
                                  completed: self.completedCount, total: self.totalCount)
            self.activeJobID = jobID
            if let reason = self.currentPauseReason {
                workspace.jobs.markPaused(jobID, reason: reason)
            }
        }

        analysisTask = Task { [weak self] in
            guard let self else { return }
            let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] _, event in
                switch event {
                case .paused, .resumed:
                    Task { @MainActor [weak self] in
                        guard let self, self.runToken == token, self.running else { return }
                        let reason = await self.effectivePauseReason()
                        guard self.runToken == token, self.running else { return }
                        self.applyPauseState(reason, exportBusy: self.isExportBusy())
                    }
                default:
                    break
                }
            }
            if self.runToken == token && self.running {
                self.schedulerEventHandlerID = handlerID
            } else {
                await AnalysisScheduler.shared.removeEventHandler(handlerID)
                return
            }

            var failedCount = 0
            var totalFound = 0

            for (index, spec) in specs.enumerated() {
                guard !Task.isCancelled, self.runToken == token else { break }

                // Pause cleanly while user-paused, playing, exporting, or under scheduler system holds.
                while !Task.isCancelled && self.runToken == token {
                    let reason = await self.effectivePauseReason()
                    let exportBusy = self.isExportBusy()
                    guard !Task.isCancelled, self.runToken == token else { break }
                    if reason == nil && !exportBusy {
                        if self.paused || self.currentPauseReason != nil {
                            self.applyPauseState(nil)
                        }
                        break
                    }
                    self.applyPauseState(reason, exportBusy: exportBusy)
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard !Task.isCancelled, self.runToken == token else { break }

                let checkpointHandler: @Sendable () async throws -> Void = { [weak self] in
                    while true {
                        try Task.checkCancellation()
                        guard let self else { return }
                        let effective = await self.effectivePauseReason()
                        let exportBusy = await MainActor.run { [weak self] in
                            guard let self, self.runToken == token else { return false }
                            return self.isExportBusy()
                        }
                        let mustWait = effective != nil || exportBusy
                        await MainActor.run { [weak self] in
                            guard let self, self.runToken == token else { return }
                            if mustWait {
                                self.applyPauseState(effective, exportBusy: exportBusy)
                            } else if self.paused || self.currentPauseReason != nil {
                                self.applyPauseState(nil)
                            }
                        }
                        if !mustWait { break }
                        try await Task.sleep(for: .milliseconds(250))
                    }
                }

                let clipIndex = index
                let clipCount = specs.count
                let progressHandler: @Sendable (AnalysisProgress) -> Void = { [weak self] progress in
                    guard let frac = progress.fraction else { return }
                    let overall = (Double(clipIndex) + min(1, max(0, frac))) / Double(max(1, clipCount))
                    Task { @MainActor [weak self] in
                        guard let self, self.runToken == token, let jobID = self.activeJobID else { return }
                        self.workspace?.jobs.updateFraction(jobID, fraction: overall, detail: progress.stage)
                    }
                }

                let context = AnalysisJobContext(onProgress: progressHandler, onCheckpoint: checkpointHandler)
                let worker = Task.detached(priority: .utility) {
                    try await MomentAnalyzer.analyze(
                        url: spec.url,
                        committed: spec.committed,
                        timeline: spec.timeline,
                        inputProfile: spec.inputProfile,
                        force: force,
                        cache: .shared,
                        context: context
                    )
                }

                do {
                    let result = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    guard !Task.isCancelled, self.runToken == token, let workspace = self.workspace else { break }
                    guard self.currentWorkspaceURLs().contains(spec.url) else {
                        self.completedCount = index + 1
                        self.updateActiveJob()
                        continue
                    }
                    self.suggestedByFile[spec.url] = result.suggested
                    let currentCommitted = workspace.clipMoments(for: spec.url)
                    let resolved = self.resolvedMoments(for: spec.url, committed: currentCommitted)
                    self.interestByFile[spec.url] = ClipInterest.summarize(moments: resolved, heatBins: result.interest.heatBins)
                    self.analyzed.insert(spec.url)
                    totalFound += resolved.filter { $0.state == .suggested }.count
                    self.completedCount = index + 1
                    self.revision &+= 1
                    self.updateActiveJob()
                    self.notifyWorkspaceIfNeeded(affectsCurrentSelection: workspace.selection == spec.url)
                } catch is CancellationError {
                    break
                } catch {
                    failedCount += 1
                    self.completedCount = index + 1
                    self.updateActiveJob()
                }
            }

            if self.schedulerEventHandlerID == handlerID {
                self.schedulerEventHandlerID = nil
            }
            await AnalysisScheduler.shared.removeEventHandler(handlerID)

            guard self.runToken == token else { return }
            self.jobDelayTask?.cancel()
            self.jobDelayTask = nil
            self.activeAnalysisTargets.removeAll()
            self.running = false
            self.paused = false
            self.userPaused = false
            self.overridePause = false
            self.currentPauseReason = nil
            self.analysisTask = nil

            let summary: String
            if Task.isCancelled {
                summary = "Cancelled"
                if let jobID = self.activeJobID {
                    self.workspace?.jobs.finish(jobID, state: .cancelled)
                    self.activeJobID = nil
                }
            } else if failedCount == specs.count {
                summary = "Could not analyze moments for \(specs.count == 1 ? specs[0].url.lastPathComponent : "these clips")."
                if let jobID = self.activeJobID {
                    self.workspace?.jobs.finish(jobID, state: .failed, detail: summary)
                    self.activeJobID = nil
                }
                self.workspace?.status = summary
            } else {
                if specs.count == 1 {
                    let count = self.activeSuggestions(for: specs[0].url).count
                    summary = count == 0
                        ? "No automatic moments found in \(specs[0].url.lastPathComponent)."
                        : (count == 1 ? "Found 1 moment." : "Found \(count) moments.")
                } else {
                    summary = "Analyzed \(specs.count - failedCount) of \(specs.count) clips (\(totalFound) suggested moments)."
                }
                if let jobID = self.activeJobID {
                    self.workspace?.jobs.finish(jobID, state: .completed, detail: summary)
                    self.activeJobID = nil
                }
                self.workspace?.status = summary
            }
        }
    }

    private func effectivePauseReason() async -> AnalysisScheduler.PauseReason? {
        if userPaused { return .userPaused }
        if overridePause { return nil }
        if let systemReason = await AnalysisScheduler.shared.currentSystemPauseReason() {
            return systemReason
        }
        if workspace?.playing == true { return .playbackActive }
        return nil
    }

    private func isExportBusy() -> Bool {
        !overridePause && workspace?.exporting == true
    }

    private func applyPauseState(_ reason: AnalysisScheduler.PauseReason?, exportBusy: Bool = false) {
        let shouldBePaused = reason != nil || exportBusy
        let stateChanged = paused != shouldBePaused || currentPauseReason != reason
        paused = shouldBePaused
        currentPauseReason = reason
        guard let jobID = activeJobID else { return }
        if let reason {
            workspace?.jobs.markPaused(jobID, reason: reason)
        } else if exportBusy {
            workspace?.jobs.update(jobID, detail: "Paused while exporting", completed: completedCount, total: totalCount)
        } else if stateChanged {
            workspace?.jobs.markResumed(jobID, detail: jobDetailText())
        }
    }

    private func jobDetailText() -> String {
        if let currentPauseReason { return currentPauseReason.statusLine }
        if paused { return "Paused while exporting" }
        return "\(completedCount) of \(totalCount)"
    }

    private func updateActiveJob() {
        guard let jobID = activeJobID else { return }
        if let currentPauseReason {
            workspace?.jobs.markPaused(jobID, reason: currentPauseReason)
        } else {
            workspace?.jobs.update(jobID, detail: jobDetailText(), completed: completedCount, total: totalCount)
        }
    }

    private func notifyWorkspaceIfNeeded(affectsCurrentSelection: Bool) {
        guard let workspace else { return }
        let sortNeedsRefresh = workspace.mediaSort == .interest || workspace.mediaSort == .moments
        let filterNeedsRefresh = workspace.mediaFilter.moments != .any
        if sortNeedsRefresh || filterNeedsRefresh {
            workspace.invalidateMediaLists()
        }
        if affectsCurrentSelection || sortNeedsRefresh || filterNeedsRefresh {
            workspace.objectWillChange.send()
        }
    }
}
