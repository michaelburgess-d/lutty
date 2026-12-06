import Combine
import CoreImage
import Foundation
import LuttyCore

/// How far Cull mode's folder analysis has got.
struct CullProgress: Equatable {
    var completed = 0
    var total = 0
    var failed = 0
    var running = false
    /// Waiting while a clip plays or an export renders.
    var paused = false
}

/// Memoized Cull inspector and filter counts for the current library and analysis state.
struct CullSummary: Equatable {
    var picks = 0
    var rejects = 0
    var unreviewed = 0
    var flaggedCount = 0
    var bestCount = 0
    var issuesCount = 0
    var failedURLs: [URL] = []
}

/// Cull mode's state (plan 51): the mode itself, its filter, burst stacks and viewer toggles, and the folder's
/// quality analysis. Owned by `Workspace` as `cull`; the workspace's commands are in WorkspaceCull.swift.
///
/// Analysis runs `CullAnalyzer` over the library in small chunks, the current file and its neighbours first, so
/// P and X work on early shots while the rest scores. Results stream into `analyses` at most every 300 ms and
/// burst groups are recomputed off the main actor from the cached feature prints (throttled while a run is
/// active, immediate on completion or sensitivity change), so changing sensitivity never runs Vision again. One
/// cancellable `.analysis` job appears in Jobs after 500 ms. Analysis waits while a clip plays or an export
/// renders, and restarts when the folder changes.
///
/// Cull mode, its filter and toggles are session view state, like the library filter: not undoable and not
/// recorded by Automation. Marks made from it go through `markMedia`/`applyMarkChanges`, which are undoable.
@MainActor
final class CullController: ObservableObject {
    private weak var workspace: Workspace?
    private let analyzer = CullAnalyzer()
    private let featurePrintCache = CullFeaturePrintCache()

    @Published var isCullMode = false {
        didSet { if oldValue != isCullMode { modeChanged() } }
    }
    @Published var filter = CullFilter.all
    @Published var stacksEnabled = true
    @Published var sensitivity = CullSensitivity.normal {
        didSet { if oldValue != sensitivity { regroup(immediate: true) } }
    }
    /// Step to the next item after P, X or U. On by default in Cull mode.
    @Published var autoAdvance = true
    /// The viewer HUD (I).
    @Published var showOverlay = true
    /// The Eye Loupe (F). When off it still opens for eyes closed or a soft face, unless turned off on that file.
    @Published var showFaceLoupe = true
    /// The 2-up comparison with the group's best (⌥Space).
    @Published var compareWithBest = false {
        didSet { if oldValue && !compareWithBest { cancelPreviewTasks() } }
    }
    @Published var expandedGroups: Set<String> = []
    @Published private(set) var analyses: [URL: CullAnalysis] = [:]
    @Published private(set) var groups: [CullGroup] = []
    @Published private(set) var progress = CullProgress()
    /// The file whose loupe the person turned off while it was auto-shown.
    @Published var loupeDismissed: URL?
    /// Decoded previews for Compare Best, at most `previewLimit`.
    @Published private(set) var previews: [URL: CGImage] = [:]
    /// The Eye Loupe's face crops for one file, indexed to match the top-3 faces without shifting on nil crops.
    @Published private(set) var faceCrops: (url: URL, images: [CGImage?])?

    private let teardownBag = KeyedTaskBag()
    private(set) var membership: [URL: CullGroup] = [:]
    private var analysisTask: Task<Void, Never>? {
        didSet { teardownBag.track("analysis", task: analysisTask) }
    }
    private var jobDelay: Task<Void, Never>? {
        didSet { teardownBag.track("jobDelay", task: jobDelay) }
    }
    private var groupingTask: Task<Void, Never>? {
        didSet { teardownBag.track("grouping", task: groupingTask) }
    }
    private var groupingPending = false
    private var groupingRevision: UInt64 = 0
    private var lastRegroup = Date.distantPast
    private var analysesDirtyForGrouping = false
    private var liveProgress = CullProgress()
    private var jobID: UUID?
    private var runID = UUID()
    private var userPaused = false
    private var overridePause = false
    private var currentPauseReason: AnalysisScheduler.PauseReason?
    private var schedulerEventHandlerID: UUID? {
        didSet {
            if let handlerID = schedulerEventHandlerID {
                teardownBag.storeCleanup("schedulerEventHandler") {
                    Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
                }
            } else {
                teardownBag.removeCleanup("schedulerEventHandler")
            }
        }
    }
    /// The library the current or last run covered.
    private var analyzedMedia: [URL] = []
    private var pending: [URL: CullAnalysis] = [:]
    private var lastFlush = Date.distantPast
    private var subscriptions: Set<AnyCancellable> = []
    private var prefetchTask: Task<Void, Never>? {
        didSet { teardownBag.track("prefetch", task: prefetchTask) }
    }
    private var previewTasks: [URL: (token: UUID, task: Task<Void, Never>)] = [:] {
        didSet {
            let handles = previewTasks.values.map(\.task)
            if handles.isEmpty {
                teardownBag.removeCleanup("previewTasks")
            } else {
                teardownBag.storeCleanup("previewTasks") {
                    for task in handles { task.cancel() }
                }
            }
        }
    }
    private var previewOrder: [URL] = []
    private var analyzedInputProfiles: [URL: ProfileSnapshot] = [:]
    private var faceCropTask: Task<Void, Never>? {
        didSet { teardownBag.track("faceCrop", task: faceCropTask) }
    }
    private var faceCropRequestedURL: URL?
    private var faceCropFrameRevision: Int?
    private var dataRevision: UInt64 = 0
    private var mediaRevision: UInt64 = 0
    private var cachedTilesToken: TilesCacheToken?
    private var cachedTiles: [TilesCacheEntry] = []
    private var cachedSummaryToken: SummaryCacheToken?
    private var cachedSummaryMedia: [URL] = []
    private var cachedSummary = CullSummary()
    private static let previewLimit = 6
    private static let chunkSize = 4
    private static let flushInterval: TimeInterval = 0.3
    private static let regroupInterval: TimeInterval = 2.0

    private enum ProfileSnapshot: Equatable {
        case auto
        case explicit(InputProfile)

        init(_ profile: InputProfile?) {
            self = profile.map(Self.explicit) ?? .auto
        }
    }

    private struct TilesCacheToken: Equatable {
        let dataRevision: UInt64
        let filter: CullFilter
        let stacksEnabled: Bool
        let expandedGroups: Set<String>
        let selection: URL?
        let markRevision: Int
    }

    private struct TilesCacheEntry {
        let stacksEnabled: Bool
        let baseAddress: UnsafePointer<URL>?
        let count: Int
        let order: [URL]
        let tiles: [CullTile]
    }

    private struct SummaryCacheToken: Equatable {
        let dataRevision: UInt64
        let mediaRevision: UInt64
        let markRevision: Int
        let mediaCount: Int
        let mediaBase: UnsafePointer<URL>?
    }

    /// Thread-safe; used from detached render tasks.
    nonisolated private static let renderContext = CIContext(options: [.cacheIntermediates: false])

    init(workspace: Workspace) {
        self.workspace = workspace
        workspace.$media
            .sink { [weak self] urls in MainActor.assumeIsolated { self?.mediaChanged(urls) } }
            .store(in: &subscriptions)
        workspace.$selection
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.selectionChanged() } }
            .store(in: &subscriptions)
        workspace.$page
            .removeDuplicates()
            .sink { [weak self] page in MainActor.assumeIsolated { self?.pageChanged(page) } }
            .store(in: &subscriptions)
        workspace.$playing
            .removeDuplicates()
            .sink { [weak self] playing in
                MainActor.assumeIsolated {
                    if playing, self?.compareWithBest == true {
                        self?.compareWithBest = false
                    }
                }
            }
            .store(in: &subscriptions)
        workspace.viewerRedraw
            .sink { [weak self] in MainActor.assumeIsolated { self?.viewerFrameUpdated() } }
            .store(in: &subscriptions)
        workspace.$previewLoadFailed
            .removeDuplicates()
            .sink { [weak self] failed in
                MainActor.assumeIsolated {
                    if failed { self?.previewLoadDidFail() }
                }
            }
            .store(in: &subscriptions)
    }

    deinit {
        teardownBag.cancelAll()
    }

    // MARK: - Lookup

    func group(for url: URL) -> CullGroup? { membership[url] }

    func isBest(_ url: URL) -> Bool { membership[url]?.bestURL == url }

    var summary: CullSummary {
        let urls = workspace?.media ?? analyzedMedia
        let base = urls.withUnsafeBufferPointer(\.baseAddress)
        let token = SummaryCacheToken(
            dataRevision: dataRevision,
            mediaRevision: mediaRevision,
            markRevision: workspace?.workflow.markRevision ?? 0,
            mediaCount: urls.count,
            mediaBase: base
        )
        if cachedSummaryToken == token {
            return cachedSummary
        }
        var result = CullSummary(bestCount: groups.count)
        if let workflow = workspace?.workflow {
            for url in urls {
                switch workflow.mark(for: url) {
                case .pick: result.picks += 1
                case .reject: result.rejects += 1
                case .unmarked: result.unreviewed += 1
                }
            }
        }
        for url in analyzedMedia {
            guard let analysis = analyses[url] else { continue }
            if analysis.analysisFailed {
                result.failedURLs.append(url)
                result.issuesCount += 1
            } else if !analysis.issues.isEmpty {
                result.flaggedCount += 1
                result.issuesCount += 1
            }
        }
        cachedSummaryToken = token
        cachedSummaryMedia = urls
        cachedSummary = result
        return result
    }

    var failedURLs: [URL] { summary.failedURLs }

    var flaggedCount: Int { summary.flaggedCount }

    var bestCount: Int { summary.bestCount }

    var issuesCount: Int { summary.issuesCount }

    /// Shared dry-run preview counts for `Auto-Pick Best in Groups` (`UX-094`), using the exact same
    /// `CullActions` logic as execution and `lutty-cli media cull auto-pick --dry-run`.
    func autoPickPreview() -> CullActions.AutoPickPreview {
        guard let workspace else { return CullActions.AutoPickPreview(picks: 0, rejects: 0) }
        return CullActions.autoPickPreview(groups: groups, existingMarks: { workspace.workflow.mark(for: $0) })
    }

    /// Shared dry-run count for `Reject Blurry & Utility` / `Reject Flagged` (`UX-094`), using the exact same
    /// `CullActions` logic as execution and `lutty-cli media cull reject-flagged --dry-run`.
    func rejectFlaggedCount(issues: Set<CullIssue> = CullActions.defaultRejectIssues) -> Int {
        guard let workspace else { return 0 }
        return CullActions.rejectFlaggedCount(
            urls: workspace.media,
            analyses: analyses,
            issues: issues,
            existingMarks: { workspace.workflow.mark(for: $0) }
        )
    }

    /// Whether a file passes the current filter. The file in the preview always does, so it stays in view
    /// after it is marked until the person moves on.
    func includes(_ url: URL) -> Bool {
        guard let workspace else { return true }
        if url == workspace.selection { return true }
        return CullBrowsing.matches(url, filter: filter, mark: workspace.workflow.mark(for: url),
                                    analysis: analyses[url], group: membership[url])
    }

    /// The tiles Cull mode shows for `order`, with the filter and stacks applied. Pass `stacksEnabled: false`
    /// for views that don't render stack chrome (such as Strip/Rows). Memoized per state revision.
    func tiles(for order: [URL], stacksEnabled override: Bool? = nil) -> [CullTile] {
        let effectiveStacks = override ?? stacksEnabled
        let token = TilesCacheToken(
            dataRevision: dataRevision,
            filter: filter,
            stacksEnabled: stacksEnabled,
            expandedGroups: expandedGroups,
            selection: workspace?.selection,
            markRevision: workspace?.workflow.markRevision ?? 0
        )
        if cachedTilesToken != token {
            cachedTilesToken = token
            cachedTiles.removeAll(keepingCapacity: true)
        }
        let base = order.withUnsafeBufferPointer(\.baseAddress)
        if let hit = cachedTiles.first(where: {
            $0.stacksEnabled == effectiveStacks && $0.count == order.count
                && (($0.baseAddress != nil && $0.baseAddress == base) || $0.order == order)
        }) {
            return hit.tiles
        }
        let computed = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: effectiveStacks,
                                          expanded: expandedGroups, include: includes)
        if cachedTiles.count >= 32 { cachedTiles.removeFirst() }
        cachedTiles.append(TilesCacheEntry(stacksEnabled: effectiveStacks, baseAddress: base, count: order.count,
                                           order: order, tiles: computed))
        return computed
    }

    func toggleExpanded(_ key: String) {
        if expandedGroups.contains(key) { expandedGroups.remove(key) } else { expandedGroups.insert(key) }
    }

    /// One line for the inspector header, such as "Analysing 64/192 · 14 groups".
    var statusLine: String {
        let groupText = groups.isEmpty ? "no burst groups" : "\(groups.count) group\(groups.count == 1 ? "" : "s")"
        if progress.total == 0 { return "No media to analyse" }
        if progress.running {
            let paused = progress.paused ? " · paused while playing or exporting" : ""
            return "Analysing \(progress.completed)/\(progress.total) · \(groupText)\(paused)"
        }
        let flagged = flaggedCount
        return "Analysed \(progress.completed)/\(progress.total) · \(groupText)"
            + (flagged > 0 ? " · \(flagged) flagged" : "")
    }

    // MARK: - Mode and library changes

    private func modeChanged() {
        if isCullMode {
            startAnalysis()
        } else {
            compareWithBest = false
            cancelAnalysis()
            cancelSecondaryWork(clearCaches: true)
            featurePrintCache.removeAll()
        }
    }

    private func pageChanged(_ page: Page) {
        if page == .media {
            if isCullMode, hasStaleAnalyzedInputProfiles() {
                startAnalysis()
            }
            return
        }
        prefetchTask?.cancel()
        prefetchTask = nil
        faceCropTask?.cancel()
        faceCropTask = nil
        faceCropRequestedURL = nil
        faceCropFrameRevision = nil
        cancelPreviewTasks()
        if compareWithBest { compareWithBest = false }
    }

    private func mediaChanged(_ urls: [URL]) {
        let current = Set(urls)
        guard current != Set(analyzedMedia) else { return }
        // A new folder: immediately drop stale grouping/preview tasks and state so an in-flight regroup
        // or previous folder's analyses cannot bleed into the new folder.
        cancelSecondaryWork(clearCaches: true)
        analyses = analyses.filter { current.contains($0.key) }
        pending = pending.filter { current.contains($0.key) }
        analyzedInputProfiles = analyzedInputProfiles.filter { current.contains($0.key) }
        evictStaleAnalyzedInputProfiles()
        featurePrintCache.retain(only: current)
        if !groups.isEmpty { groups = [] }
        membership = [:]
        if !expandedGroups.isEmpty { expandedGroups = [] }
        if compareWithBest { compareWithBest = false }
        analysesDirtyForGrouping = false
        mediaRevision &+= 1
        markDataChanged()
        if isCullMode || workspace?.mediaFilter.flag == .accidental {
            startAnalysis(urls: urls)
        } else {
            analyzedMedia = urls
            liveProgress = CullProgress()
            if progress != liveProgress { progress = liveProgress }
            if !analyses.isEmpty { regroup(immediate: true) }
        }
    }

    private func selectionChanged() {
        faceCropTask?.cancel()
        faceCropTask = nil
        faceCropRequestedURL = nil
        faceCropFrameRevision = nil
        guard workspace?.cullActive == true else { return }
        // Compare Best ends on a file that is its group's best or in no group.
        if compareWithBest, let current = workspace?.selection,
           membership[current].map({ $0.bestURL == current }) ?? true {
            compareWithBest = false
        }
        prefetchNext()
    }

    private func cancelPreviewTasks() {
        for entry in previewTasks.values { entry.task.cancel() }
        previewTasks.removeAll()
    }

    private func cancelSecondaryWork(clearCaches: Bool) {
        prefetchTask?.cancel()
        prefetchTask = nil
        cancelPreviewTasks()
        faceCropTask?.cancel()
        faceCropTask = nil
        faceCropRequestedURL = nil
        faceCropFrameRevision = nil
        groupingTask?.cancel()
        groupingTask = nil
        groupingPending = false
        groupingRevision &+= 1
        if clearCaches {
            if !previews.isEmpty { previews.removeAll() }
            previewOrder.removeAll()
            if faceCrops != nil { faceCrops = nil }
            if loupeDismissed != nil { loupeDismissed = nil }
        }
    }

    private func markDataChanged() {
        dataRevision &+= 1
        cachedTilesToken = nil
        cachedTiles.removeAll(keepingCapacity: true)
        cachedSummaryToken = nil
    }

    // MARK: - Analysis

    /// Starts background Cull quality analysis without entering Cull mode when the Media
    /// `Flag: Accidental` filter is active and unanalyzed library files remain.
    func ensureAnalyzedForAccidentalFilter() {
        guard let workspace, !workspace.isCaptureSession, !workspace.media.isEmpty else { return }
        guard !progress.running else { return }
        guard workspace.media.contains(where: { analyses[$0] == nil }) else { return }
        startAnalysis(retryFailed: false, urls: workspace.media)
    }

    /// Starts or restarts the folder's analysis. `retryFailed` analyses files that failed before again.
    func startAnalysis(retryFailed: Bool = false, urls explicitURLs: [URL]? = nil) {
        cancelAnalysis(restarting: true)
        guard let workspace else { return }
        let urls = explicitURLs ?? workspace.media
        let current = Set(urls)
        analyzedMedia = urls
        mediaRevision &+= 1
        analyses = analyses.filter { current.contains($0.key) }
        pending = pending.filter { current.contains($0.key) }
        analyzedInputProfiles = analyzedInputProfiles.filter { current.contains($0.key) }
        evictStaleAnalyzedInputProfiles()
        featurePrintCache.retain(only: current)
        if retryFailed {
            let failedKeys = analyses.compactMap { $0.value.analysisFailed ? $0.key : nil }
            for url in failedKeys {
                analyses[url] = nil
                analyzedInputProfiles[url] = nil
            }
        }
        markDataChanged()
        let todo = current.subtracting(analyses.keys)
        liveProgress = CullProgress(completed: urls.count - todo.count, total: urls.count,
                                    failed: urls.count { analyses[$0]?.analysisFailed == true }, running: !todo.isEmpty)
        progress = liveProgress
        lastFlush = Date()
        regroup(immediate: true)
        guard !todo.isEmpty else { return }
        let run = UUID()
        runID = run
        userPaused = false
        overridePause = false
        currentPauseReason = nil
        analysisTask = Task { [weak self] in await self?.analyze(todo, run: run) }
        jobDelay = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.registerJob(run: run)
        }
    }

    /// Returns an explicit per-file or folder-default `InputProfile` override for `url`, or `nil` when `url`
    /// should follow its container camera-log tag / media default via `CullAnalyzer.resolvedInputProfile`.
    private func explicitInputProfile(for url: URL) -> InputProfile? {
        guard let workspace else { return nil }
        if workspace.inputFollowsCameraTag(url) {
            return nil
        }
        return workspace.resolvedGrade(for: url).input
    }

    private func hasStaleAnalyzedInputProfiles() -> Bool {
        analyses.keys.contains { url in
            analyzedInputProfiles[url] != ProfileSnapshot(explicitInputProfile(for: url))
        }
    }

    private func evictStaleAnalyzedInputProfiles() {
        for url in Array(analyses.keys) {
            if analyzedInputProfiles[url] != ProfileSnapshot(explicitInputProfile(for: url)) {
                analyses[url] = nil
                pending[url] = nil
                analyzedInputProfiles[url] = nil
            }
        }
    }

    private func analyze(_ todo: Set<URL>, run: UUID) async {
        let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] _, event in
            switch event {
            case .paused, .resumed:
                Task { @MainActor [weak self] in
                    guard let self, run == self.runID, self.liveProgress.running else { return }
                    let reason = await self.effectivePauseReason()
                    guard run == self.runID, self.liveProgress.running else { return }
                    self.applyPauseState(reason, exportBusy: self.isExportBusy())
                }
            default:
                break
            }
        }
        if run == runID && liveProgress.running {
            schedulerEventHandlerID = handlerID
        } else {
            await AnalysisScheduler.shared.removeEventHandler(handlerID)
            return
        }

        var queue = CullAnalysisQueue(order: workspace?.visibleMedia ?? analyzedMedia, pending: todo)
        while !queue.isEmpty {
            guard !Task.isCancelled, run == runID else {
                await removeSchedulerEventHandler(handlerID)
                return
            }
            guard await waitWhileBusy(run: run) else {
                await removeSchedulerEventHandler(handlerID)
                return
            }
            let chunk = queue.next(limit: Self.chunkSize, around: workspace?.selection)
            guard !chunk.isEmpty else { break }
            var chunkProfiles: [URL: InputProfile] = [:]
            var chunkSnapshots: [URL: ProfileSnapshot] = [:]
            for url in chunk {
                let profile = explicitInputProfile(for: url)
                if let profile { chunkProfiles[url] = profile }
                chunkSnapshots[url] = ProfileSnapshot(profile)
            }
            let immutableProfiles = chunkProfiles
            let results: [URL: CullAnalysis]
            do {
                results = try await analyzer.analyzeBatch(
                    chunk,
                    inputProfileForURL: { immutableProfiles[$0] }
                )
            } catch is CancellationError {
                await removeSchedulerEventHandler(handlerID)
                return
            } catch {
                await removeSchedulerEventHandler(handlerID)
                guard !Task.isCancelled, run == runID else { return }
                failRun(error)
                return
            }
            guard !Task.isCancelled, run == runID else {
                await removeSchedulerEventHandler(handlerID)
                return
            }
            var received: [URL: CullAnalysis] = [:]
            for url in chunk {
                analyzedInputProfiles[url] = chunkSnapshots[url]
                received[url] = results[url] ?? .failed(reason: "Analysis returned no result.")
            }
            receive(received)
        }
        await removeSchedulerEventHandler(handlerID)
        guard run == runID else { return }
        finishRun()
    }

    private func removeSchedulerEventHandler(_ handlerID: UUID) async {
        if schedulerEventHandlerID == handlerID {
            schedulerEventHandlerID = nil
        }
        await AnalysisScheduler.shared.removeEventHandler(handlerID)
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
        guard !overridePause, let workspace else { return false }
        return workspace.exporting || workspace.exportJobs.contains(where: { $0.status == .rendering })
    }

    private func applyPauseState(_ reason: AnalysisScheduler.PauseReason?, exportBusy: Bool = false) {
        let shouldPause = reason != nil || exportBusy
        let wasPaused = liveProgress.paused
        let previousReason = currentPauseReason
        if shouldPause && !wasPaused {
            flush(regroupImmediately: false)
        }
        liveProgress.paused = shouldPause
        currentPauseReason = reason
        if progress != liveProgress {
            progress = liveProgress
        }
        guard let jobID, let workspace else { return }
        if let reason {
            workspace.jobs.markPaused(jobID, reason: reason)
        } else if exportBusy {
            workspace.jobs.update(jobID, detail: "Paused while exporting", completed: progress.completed, total: progress.total)
        } else if wasPaused || previousReason != nil {
            workspace.jobs.markResumed(jobID, detail: jobDetail)
        }
    }

    func pauseAnalysis() {
        guard liveProgress.running else { return }
        userPaused = true
        overridePause = false
        applyPauseState(.userPaused)
    }

    func resumeAnalysis(overrideSystem: Bool = false) {
        guard liveProgress.running else { return }
        userPaused = false
        if overrideSystem {
            overridePause = true
        }
        if overridePause {
            applyPauseState(nil)
        } else {
            let run = runID
            Task { @MainActor [weak self] in
                guard let self, run == self.runID, self.liveProgress.running else { return }
                let reason = await self.effectivePauseReason()
                guard run == self.runID, self.liveProgress.running else { return }
                self.applyPauseState(reason, exportBusy: self.isExportBusy())
            }
        }
    }

    /// Waits while user-paused, playing, exporting, or under scheduler system holds. False when cancelled meanwhile.
    private func waitWhileBusy(run: UUID) async -> Bool {
        while true {
            guard !Task.isCancelled, run == runID else { return false }
            let reason = await effectivePauseReason()
            let exportBusy = isExportBusy()
            guard !Task.isCancelled, run == runID else { return false }
            if reason == nil && !exportBusy {
                if liveProgress.paused || currentPauseReason != nil {
                    applyPauseState(nil)
                }
                return true
            }
            applyPauseState(reason, exportBusy: exportBusy)
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private func receive(_ results: [URL: CullAnalysis]) {
        pending.merge(results) { $1 }
        liveProgress.completed = min(liveProgress.total, liveProgress.completed + results.count)
        liveProgress.failed += results.values.count(where: \.analysisFailed)
        if Date().timeIntervalSince(lastFlush) >= Self.flushInterval {
            flush(regroupImmediately: false)
        }
    }

    private func flush(regroupImmediately: Bool) {
        let hadPending = !pending.isEmpty
        if hadPending {
            analyses.merge(pending) { $1 }
            pending = [:]
            lastFlush = Date()
            analysesDirtyForGrouping = true
            markDataChanged()
            if workspace?.mediaFilter.flag == .accidental
                || workspace?.mediaSort == .interest
                || workspace?.mediaSort == .burst
                || workspace?.mediaGroup == .stacks {
                workspace?.invalidateMediaLists()
            }
        }
        if progress != liveProgress {
            progress = liveProgress
        }
        updateJob()
        if regroupImmediately {
            if analysesDirtyForGrouping { regroup(immediate: true) }
        } else if hadPending, !liveProgress.running || Date().timeIntervalSince(lastRegroup) >= Self.regroupInterval {
            regroup(immediate: false)
        }
    }

    private func finishRun() {
        liveProgress.running = false
        liveProgress.paused = false
        userPaused = false
        overridePause = false
        currentPauseReason = nil
        flush(regroupImmediately: true)
        jobDelay?.cancel()
        jobDelay = nil
        analysisTask = nil
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        if let jobID, let workspace {
            let failed = progress.failed
            workspace.jobs.finish(jobID, state: .completed,
                                  detail: "\(progress.completed - failed) analysed" + (failed > 0 ? " · \(failed) failed" : ""))
        }
        jobID = nil
    }

    private func failRun(_ error: Error) {
        liveProgress.running = false
        liveProgress.paused = false
        userPaused = false
        overridePause = false
        currentPauseReason = nil
        flush(regroupImmediately: true)
        jobDelay?.cancel()
        jobDelay = nil
        analysisTask = nil
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        if let jobID, let workspace {
            workspace.jobs.finish(jobID, state: .failed, detail: error.localizedDescription)
        }
        jobID = nil
    }

    /// Stops the current run. Results so far are kept.
    func cancelAnalysis(restarting: Bool = false) {
        let wasRunning = liveProgress.running
        analysisTask?.cancel()
        analysisTask = nil
        jobDelay?.cancel()
        jobDelay = nil
        if let handlerID = schedulerEventHandlerID {
            schedulerEventHandlerID = nil
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        runID = UUID()
        userPaused = false
        overridePause = false
        currentPauseReason = nil
        if liveProgress.running {
            liveProgress.running = false
            liveProgress.paused = false
        }
        flush(regroupImmediately: true)
        if let jobID, let workspace {
            workspace.jobs.finish(jobID, state: .cancelled, detail: "Stopped at \(progress.completed)/\(progress.total)")
        }
        jobID = nil
        if !restarting, wasRunning, let workspace, workspace.folderAnalyzeSetting {
            workspace.scheduleFolderAnalyze()
        }
    }

    private func registerJob(run: UUID) {
        guard run == runID, liveProgress.running, jobID == nil, let workspace else { return }
        if progress != liveProgress { progress = liveProgress }
        let scope = workspace.currentFolder?.lastPathComponent ?? "\(progress.total) items"
        let dedupKey = "cull-analysis:\(workspace.currentFolder?.standardizedFileURL.path ?? "library")"
        jobID = workspace.jobs.start(
            "Cull Analysis",
            kind: .analysis,
            detail: jobDetail,
            scope: scope,
            resumable: true,
            sourceDestination: .mediaCull,
            deduplicationKey: dedupKey,
            pauseControls: BackgroundJob.PauseControls(
                onPause: { [weak self] in self?.pauseAnalysis() },
                onResume: { [weak self] in self?.resumeAnalysis(overrideSystem: false) },
                onRunNow: { [weak self] in self?.resumeAnalysis(overrideSystem: true) }
            ),
            cancellation: { [weak self] in
                self?.cancelAnalysis()
            }
        )
        updateJob()
        if let jobID, let reason = currentPauseReason {
            workspace.jobs.markPaused(jobID, reason: reason)
        }
    }

    private var jobDetail: String {
        if let currentPauseReason { return currentPauseReason.statusLine }
        return progress.paused ? "Paused while exporting" : "\(progress.completed) of \(progress.total)"
    }

    private func updateJob() {
        guard let jobID, let workspace else { return }
        if let currentPauseReason {
            workspace.jobs.markPaused(jobID, reason: currentPauseReason)
        } else {
            workspace.jobs.update(jobID, detail: jobDetail, completed: progress.completed, total: progress.total)
        }
    }

    // MARK: - Groups

    /// Recomputes burst groups off the main actor from cached feature prints. Never runs Vision.
    private func regroup(immediate: Bool = false) {
        if !immediate, liveProgress.running, Date().timeIntervalSince(lastRegroup) < Self.regroupInterval {
            return
        }
        if groupingTask != nil {
            groupingPending = true
            return
        }
        let urls = analyzedMedia
        let snapshot = analyses
        let sensitivity = sensitivity
        let cache = featurePrintCache
        groupingRevision &+= 1
        let revision = groupingRevision
        lastRegroup = Date()
        analysesDirtyForGrouping = false
        groupingTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                CullGrouper.group(urls: urls, analyses: snapshot, sensitivity: sensitivity, featurePrints: cache)
            }.value
            guard let self, !Task.isCancelled, revision == self.groupingRevision else { return }
            self.groupingTask = nil
            self.apply(result)
            if self.groupingPending {
                self.groupingPending = false
                self.regroup(immediate: true)
            }
        }
    }

    private func apply(_ result: [CullGroup]) {
        let newMembership = CullBrowsing.membership(result)
        let keys = Set(result.map(CullBrowsing.groupKey))
        let kept = expandedGroups.intersection(keys)
        let groupsChanged = result != groups
        let membershipChanged = newMembership != membership
        let expandedChanged = kept != expandedGroups
        guard groupsChanged || membershipChanged || expandedChanged else { return }
        if !groupsChanged && !expandedChanged {
            objectWillChange.send()
        }
        membership = newMembership
        if groupsChanged { groups = result }
        if expandedChanged { expandedGroups = kept }
        markDataChanged()
        if workspace?.mediaSort == .burst || workspace?.mediaGroup == .stacks {
            workspace?.invalidateMediaLists()
        }
    }

    // MARK: - Previews

    /// Warms the RAW preview cache for the next file in Cull order, so P/X with auto-advance shows it at once.
    /// The cache keeps two developed previews, so only the next one is prefetched. Other formats decode quickly.
    private func prefetchNext() {
        prefetchTask?.cancel()
        prefetchTask = nil
        guard let workspace, workspace.cullActive, let current = workspace.selection,
              let next = CullBrowsing.advanceTarget(from: current, tiles: tiles(for: workspace.visibleMedia),
                                                    membership: membership),
              next.pathExtension.lowercased() == "arw" else { return }
        let grade = workspace.resolvedGrade(for: next)
        let lensCorrection = grade.geometry.rawLensCorrection
        let input = grade.input.supported(for: next)
        let cache = workspace.rawPreviewCache
        let engine = workspace.previewEngine
        prefetchTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            _ = try? cache.openStill(next, using: engine, lensCorrection: lensCorrection, input: input)
        }
    }

    /// Loads previews for Compare Best and cancels any stale in-flight preview tasks from rapid stepping.
    func requestComparePreviews(current: URL, best: URL) {
        let wanted: Set<URL> = [current, best]
        for (url, entry) in previewTasks where !wanted.contains(url) {
            entry.task.cancel()
            previewTasks[url] = nil
        }
        requestPreview(current)
        requestPreview(best)
    }

    /// Loads an unedited preview of `url` for Compare Best. The camera's embedded preview for stills, the first
    /// frame decoded through Lutty's canonical video pipeline (tone-mapped when camera log or HDR) for clips.
    func requestPreview(_ url: URL) {
        guard previews[url] == nil, previewTasks[url] == nil else { return }
        let engine = workspace?.previewEngine
        let resolvedGrade = workspace?.resolvedGrade(for: url)
        let inheritedInput = explicitInputProfile(for: url)
        let rendering = resolvedGrade?.rendering ?? .standard
        let requestToken = UUID()
        let task = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                let output: CIImage
                let context: CIContext
                if GradeEngine.isVideo(url) {
                    let inputProfile = await CullAnalyzer.resolvedInputProfile(for: url, inherited: inheritedInput)
                    guard !Task.isCancelled,
                          let frame = try? await VideoScrubber(source: url, longEdge: 1600, input: inputProfile)
                              .frame(at: 0, precision: .exact) else { return nil }
                    let renderEngine = engine ?? GradeEngine()
                    context = renderEngine.context
                    if inputProfile.isLog {
                        var logGrade = Grade()
                        logGrade.input = inputProfile
                        logGrade.rendering = rendering
                        logGrade.autoMode = .off
                        output = renderEngine.render(frame.image, with: logGrade, includeText: false)
                    } else {
                        output = frame.image
                    }
                } else {
                    guard let poster = try? await PreviewMedia.poster(from: url, longEdge: 1600) else { return nil }
                    output = poster.image
                    context = Self.renderContext
                }
                guard !Task.isCancelled else { return nil }
                let extent = output.extent.integral
                guard !extent.isEmpty, !extent.isInfinite else { return nil }
                return context.createCGImage(output, from: extent,
                                             format: .RGBA8, colorSpace: GradeEngine.sRGB)
            }
            let image = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self else { return }
            guard !Task.isCancelled else { return }
            if self.previewTasks[url]?.token == requestToken {
                self.previewTasks[url] = nil
            }
            guard let image else { return }
            previewOrder.removeAll { $0 == url }
            previewOrder.append(url)
            previews[url] = image
            while previewOrder.count > Self.previewLimit {
                previews[previewOrder.removeFirst()] = nil
            }
        }
        previewTasks[url] = (token: requestToken, task: task)
    }

    /// Crops up to three faces from the preview the viewer already decoded, for the Eye Loupe. Stills only:
    /// a clip's face boxes come from a sampled frame, not the frame on screen. Reacts to viewer frame readiness
    /// and failure signals rather than polling.
    func requestFaceCrops(for url: URL) {
        guard let workspace, workspace.selection == url else { return }
        guard let analysis = analyses[url], !analysis.faces.isEmpty, GradeEngine.isStill(url) else {
            faceCropTask?.cancel()
            faceCropTask = nil
            faceCropRequestedURL = nil
            faceCropFrameRevision = nil
            if faceCrops != nil { faceCrops = nil }
            return
        }
        faceCropRequestedURL = url
        let faceCount = min(3, analysis.faces.count)
        if workspace.previewLoadFailed {
            faceCropTask?.cancel()
            faceCropTask = nil
            faceCropFrameRevision = nil
            faceCrops = (url, Array(repeating: nil, count: faceCount))
            return
        }
        if let still = workspace.stillImage {
            if faceCrops?.url == url && faceCropFrameRevision == workspace.frameRevision { return }
            startFaceCropTask(for: url, analysis: analysis, still: still, input: workspace.stillInput,
                              rendering: workspace.grade.rendering, frameRevision: workspace.frameRevision,
                              engine: workspace.previewEngine)
        } else {
            faceCropTask?.cancel()
            faceCropTask = nil
            faceCropFrameRevision = nil
            if faceCrops?.url != url { faceCrops = nil }
        }
    }

    private func viewerFrameUpdated() {
        guard let workspace, workspace.cullActive,
              let url = faceCropRequestedURL, workspace.selection == url,
              !workspace.previewLoadFailed, let still = workspace.stillImage else { return }
        if faceCrops?.url == url && faceCropFrameRevision == workspace.frameRevision { return }
        guard let analysis = analyses[url], !analysis.faces.isEmpty, GradeEngine.isStill(url) else { return }
        startFaceCropTask(for: url, analysis: analysis, still: still, input: workspace.stillInput,
                          rendering: workspace.grade.rendering, frameRevision: workspace.frameRevision,
                          engine: workspace.previewEngine)
    }

    private func previewLoadDidFail() {
        faceCropTask?.cancel()
        faceCropTask = nil
        faceCropFrameRevision = nil
        guard let workspace, let url = faceCropRequestedURL, workspace.selection == url,
              let analysis = analyses[url], !analysis.faces.isEmpty else { return }
        faceCrops = (url, Array(repeating: nil, count: min(3, analysis.faces.count)))
    }

    private func startFaceCropTask(for url: URL, analysis: CullAnalysis, still: CIImage, input: InputProfile,
                                   rendering: LogRendering, frameRevision: Int, engine: GradeEngine) {
        faceCropTask?.cancel()
        faceCropFrameRevision = frameRevision
        let faces = Array(analysis.faces.sorted { $0.area > $1.area }.prefix(3))
        faceCropTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> [CGImage?] in
                faces.map { face in
                    guard !Task.isCancelled else { return nil }
                    return Self.crop(still, face: face, input: input, rendering: rendering, engine: engine)
                }
            }
            let crops = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self, !Task.isCancelled, self.workspace?.selection == url,
                  self.faceCropFrameRevision == frameRevision else { return }
            self.faceCropTask = nil
            self.faceCrops = (url, crops)
        }
    }

    /// Crops a square around the eye line sized from the face box (with a 176 px 1:1 floor), clamped strictly
    /// inside `image.extent.integral`. Scene-linear RAW stills render through the same display transform the viewer uses.
    nonisolated private static func crop(_ image: CIImage, face: CullFace, input: InputProfile,
                                         rendering: LogRendering, engine: GradeEngine) -> CGImage? {
        guard let rect = CullBrowsing.faceLoupeCropRect(faceBox: face.boundingBox, imageExtent: image.extent) else {
            return nil
        }
        let cropped = image.cropped(to: rect)
        if input == .cameraRaw {
            var displayGrade = Grade()
            displayGrade.input = .cameraRaw
            displayGrade.rendering = rendering
            displayGrade.autoMode = .off
            let developed = engine.render(cropped, with: displayGrade, includeText: false)
            let extent = developed.extent.integral
            guard !extent.isEmpty, !extent.isInfinite else { return nil }
            return engine.context.createCGImage(developed, from: extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        return renderContext.createCGImage(cropped, from: rect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
}
