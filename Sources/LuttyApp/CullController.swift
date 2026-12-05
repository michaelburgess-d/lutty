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

/// Cull mode's state (plan 51): the mode itself, its filter, burst stacks and viewer toggles, and the folder's
/// quality analysis. Owned by `Workspace` as `cull`; the workspace's commands are in WorkspaceCull.swift.
///
/// Analysis runs `CullAnalyzer` over the library in small chunks, the current file and its neighbours first, so
/// P and X work on early shots while the rest scores. Results stream into `analyses` at most every 300 ms and
/// burst groups are recomputed off the main actor from the cached feature prints, so changing the sensitivity
/// never runs Vision again. One cancellable `.analysis` job appears in Jobs after 500 ms. Analysis waits while a
/// clip plays or an export renders, and restarts when the folder changes.
///
/// Cull mode, its filter and toggles are session view state, like the library filter: not undoable and not
/// recorded by Automation. Marks made from it go through `markMedia`/`applyMarkChanges`, which are undoable.
@MainActor
final class CullController: ObservableObject {
    private weak var workspace: Workspace?
    private let analyzer = CullAnalyzer()

    @Published var isCullMode = false {
        didSet { if oldValue != isCullMode { modeChanged() } }
    }
    @Published var filter = CullFilter.all
    @Published var stacksEnabled = true
    @Published var sensitivity = CullSensitivity.normal {
        didSet { if oldValue != sensitivity { regroup() } }
    }
    /// Step to the next item after P, X or U. On by default in Cull mode.
    @Published var autoAdvance = true
    /// The viewer HUD (I).
    @Published var showOverlay = true
    /// The Eye Loupe (F). When off it still opens for eyes closed or a soft face, unless turned off on that file.
    @Published var showFaceLoupe = true
    /// The 2-up comparison with the group's best (⌥Space).
    @Published var compareWithBest = false
    @Published var expandedGroups: Set<String> = []
    @Published private(set) var analyses: [URL: CullAnalysis] = [:]
    @Published private(set) var groups: [CullGroup] = []
    @Published private(set) var progress = CullProgress()
    /// The file whose loupe the person turned off while it was auto-shown.
    @Published var loupeDismissed: URL?
    /// Decoded previews for Compare Best, at most `previewLimit`.
    @Published private(set) var previews: [URL: CGImage] = [:]
    /// The Eye Loupe's face crops for one file.
    @Published private(set) var faceCrops: (url: URL, images: [CGImage])?

    private(set) var membership: [URL: CullGroup] = [:]
    private var analysisTask: Task<Void, Never>?
    private var jobDelay: Task<Void, Never>?
    private var groupingTask: Task<Void, Never>?
    private var groupingPending = false
    private var jobID: UUID?
    private var runID = UUID()
    /// The library the current or last run covered.
    private var analyzedMedia: [URL] = []
    private var pending: [URL: CullAnalysis] = [:]
    private var lastFlush = Date.distantPast
    private var subscriptions: Set<AnyCancellable> = []
    private var prefetchTask: Task<Void, Never>?
    private var previewTasks: [URL: Task<Void, Never>] = [:]
    private var previewOrder: [URL] = []
    private var faceCropTask: Task<Void, Never>?
    private static let previewLimit = 6
    private static let chunkSize = 4
    private static let flushInterval: TimeInterval = 0.3

    /// Thread-safe; used from detached render tasks.
    nonisolated private static let renderContext = CIContext(options: [.cacheIntermediates: false])

    init(workspace: Workspace) {
        self.workspace = workspace
        workspace.$media
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] urls in MainActor.assumeIsolated { self?.mediaChanged(urls) } }
            .store(in: &subscriptions)
        workspace.$selection
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.selectionChanged() } }
            .store(in: &subscriptions)
    }

    // MARK: - Lookup

    func group(for url: URL) -> CullGroup? { membership[url] }

    func isBest(_ url: URL) -> Bool { membership[url]?.bestURL == url }

    var failedURLs: [URL] {
        analyzedMedia.filter { analyses[$0]?.analysisFailed == true }
    }

    var flaggedCount: Int {
        analyzedMedia.count { analyses[$0].map { !$0.analysisFailed && !$0.issues.isEmpty } ?? false }
    }

    /// Whether a file passes the current filter. The file in the preview always does, so it stays in view
    /// after it is marked until the person moves on.
    func includes(_ url: URL) -> Bool {
        guard let workspace else { return true }
        if url == workspace.selection { return true }
        return CullBrowsing.matches(url, filter: filter, mark: workspace.workflow.mark(for: url),
                                    analysis: analyses[url], group: membership[url])
    }

    /// The tiles Cull mode shows for `order`, with the filter and stacks applied.
    func tiles(for order: [URL]) -> [CullTile] {
        CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: stacksEnabled,
                           expanded: expandedGroups, include: includes)
    }

    func toggleExpanded(_ key: String) {
        if expandedGroups.contains(key) { expandedGroups.remove(key) } else { expandedGroups.insert(key) }
    }

    /// One line for the inspector header, such as "Analyzing 64/192 · 14 groups".
    var statusLine: String {
        let groupText = groups.isEmpty ? "no burst groups" : "\(groups.count) group\(groups.count == 1 ? "" : "s")"
        if progress.total == 0 { return "No media to analyze" }
        if progress.running {
            let paused = progress.paused ? " · paused while playing or exporting" : ""
            return "Analyzing \(progress.completed)/\(progress.total) · \(groupText)\(paused)"
        }
        let flagged = flaggedCount
        return "Analyzed \(progress.completed)/\(progress.total) · \(groupText)"
            + (flagged > 0 ? " · \(flagged) flagged" : "")
    }

    // MARK: - Mode and library changes

    private func modeChanged() {
        if isCullMode {
            startAnalysis()
        } else {
            compareWithBest = false
            cancelAnalysis()
        }
    }

    private func mediaChanged(_ urls: [URL]) {
        let current = Set(urls)
        guard current != Set(analyzedMedia) else { return }
        // A new folder: keep only what still applies; the cache brings the rest back quickly.
        analyses = analyses.filter { current.contains($0.key) }
        pending = pending.filter { current.contains($0.key) }
        expandedGroups = []
        compareWithBest = false
        if isCullMode {
            startAnalysis()
        } else {
            analyzedMedia = urls
            regroup()
        }
    }

    private func selectionChanged() {
        guard isCullMode else { return }
        // Compare Best ends on a file that is its group's best or in no group.
        if compareWithBest, let current = workspace?.selection,
           membership[current].map({ $0.bestURL == current }) ?? true {
            compareWithBest = false
        }
        prefetchNext()
    }

    // MARK: - Analysis

    /// Starts or restarts the folder's analysis. `retryFailed` analyses files that failed before again.
    func startAnalysis(retryFailed: Bool = false) {
        cancelAnalysis()
        guard let workspace else { return }
        let urls = workspace.media
        analyzedMedia = urls
        if retryFailed { analyses = analyses.filter { !$0.value.analysisFailed } }
        let todo = Set(urls).subtracting(analyses.keys)
        progress = CullProgress(completed: urls.count - todo.count, total: urls.count,
                                failed: urls.count { analyses[$0]?.analysisFailed == true }, running: !todo.isEmpty)
        regroup()
        guard !todo.isEmpty else { return }
        let run = UUID()
        runID = run
        analysisTask = Task { [weak self] in await self?.analyze(todo, run: run) }
        jobDelay = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.registerJob(run: run)
        }
    }

    private func analyze(_ todo: Set<URL>, run: UUID) async {
        var remaining = todo
        while !remaining.isEmpty {
            guard !Task.isCancelled, run == runID else { return }
            guard await waitWhileBusy(run: run) else { return }
            let order = workspace?.visibleMedia ?? analyzedMedia
            let chunk = CullBrowsing.prioritized(order: order, around: workspace?.selection, pending: remaining,
                                                 limit: Self.chunkSize)
            guard !chunk.isEmpty else { break }
            remaining.subtract(chunk)
            let results: [URL: CullAnalysis]
            do {
                results = try await analyzer.analyzeBatch(chunk)
            } catch {
                return
            }
            guard !Task.isCancelled, run == runID else { return }
            var received: [URL: CullAnalysis] = [:]
            for url in chunk {
                received[url] = results[url] ?? .failed(reason: "Analysis returned no result.")
            }
            receive(received)
        }
        guard run == runID else { return }
        finishRun()
    }

    /// Waits while a clip plays or an export renders. False when the run was cancelled meanwhile.
    private func waitWhileBusy(run: UUID) async -> Bool {
        while let workspace, workspace.playing || workspace.exporting
                || workspace.exportJobs.contains(where: { $0.status == .rendering }) {
            if !progress.paused {
                flush()
                progress.paused = true
                updateJob()
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, run == runID else { return false }
        }
        if progress.paused {
            progress.paused = false
            updateJob()
        }
        return true
    }

    private func receive(_ results: [URL: CullAnalysis]) {
        pending.merge(results) { $1 }
        progress.completed = min(progress.total, progress.completed + results.count)
        progress.failed += results.values.count(where: \.analysisFailed)
        updateJob()
        if Date().timeIntervalSince(lastFlush) >= Self.flushInterval { flush() }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        analyses.merge(pending) { $1 }
        pending = [:]
        lastFlush = Date()
        regroup()
    }

    private func finishRun() {
        flush()
        progress.running = false
        progress.paused = false
        jobDelay?.cancel()
        jobDelay = nil
        analysisTask = nil
        if let jobID, let workspace {
            let failed = progress.failed
            workspace.jobs.finish(jobID, state: .completed,
                                  detail: "\(progress.completed - failed) analyzed" + (failed > 0 ? " · \(failed) failed" : ""))
        }
        jobID = nil
    }

    /// Stops the current run. Results so far are kept.
    func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        jobDelay?.cancel()
        jobDelay = nil
        runID = UUID()
        flush()
        if progress.running {
            progress.running = false
            progress.paused = false
        }
        if let jobID, let workspace {
            workspace.jobs.finish(jobID, state: .cancelled, detail: "Stopped at \(progress.completed)/\(progress.total)")
        }
        jobID = nil
    }

    private func registerJob(run: UUID) {
        guard run == runID, progress.running, jobID == nil, let workspace else { return }
        jobID = workspace.jobs.start("Cull Analysis", kind: .analysis, detail: jobDetail) { [weak self] in
            self?.cancelAnalysis()
        }
        updateJob()
    }

    private var jobDetail: String {
        progress.paused ? "Paused while playing or exporting" : "\(progress.completed) of \(progress.total)"
    }

    private func updateJob() {
        guard let jobID, let workspace else { return }
        workspace.jobs.update(jobID, detail: jobDetail, completed: progress.completed, total: progress.total)
    }

    // MARK: - Groups

    /// Recomputes burst groups off the main actor from cached feature prints. Never runs Vision.
    private func regroup() {
        guard groupingTask == nil else {
            groupingPending = true
            return
        }
        let urls = analyzedMedia
        let snapshot = analyses
        let sensitivity = sensitivity
        groupingTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                CullGrouper.group(urls: urls, analyses: snapshot, sensitivity: sensitivity)
            }.value
            guard let self else { return }
            groupingTask = nil
            apply(result)
            if groupingPending {
                groupingPending = false
                regroup()
            }
        }
    }

    private func apply(_ result: [CullGroup]) {
        if result != groups { groups = result }
        membership = CullBrowsing.membership(result)
        let keys = Set(result.map(CullBrowsing.groupKey))
        let kept = expandedGroups.intersection(keys)
        if kept != expandedGroups { expandedGroups = kept }
        // `membership` is not published; the groups change above republishes, but a regroup with equal groups
        // after a sensitivity change still needs the stacks redrawn.
        objectWillChange.send()
    }

    // MARK: - Previews

    /// Warms the RAW preview cache for the next file in Cull order, so P/X with auto-advance shows it at once.
    /// The cache keeps two developed previews, so only the next one is prefetched. Other formats decode quickly.
    private func prefetchNext() {
        prefetchTask?.cancel()
        guard let workspace, let current = workspace.selection,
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

    /// Loads an unedited preview of `url` for Compare Best. The camera's embedded preview for stills, the first
    /// frame for clips.
    func requestPreview(_ url: URL) {
        guard previews[url] == nil, previewTasks[url] == nil else { return }
        previewTasks[url] = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let poster = try? await PreviewMedia.poster(from: url, longEdge: 1600) else { return nil }
                return Self.renderContext.createCGImage(poster.image, from: poster.image.extent.integral,
                                                        format: .RGBA8, colorSpace: GradeEngine.sRGB)
            }.value
            guard let self else { return }
            previewTasks[url] = nil
            guard let image else { return }
            previewOrder.removeAll { $0 == url }
            previewOrder.append(url)
            previews[url] = image
            while previewOrder.count > Self.previewLimit {
                previews[previewOrder.removeFirst()] = nil
            }
        }
    }

    /// Crops up to three faces at 1:1 from the preview the viewer already decoded, for the Eye Loupe. Stills only:
    /// a clip's face boxes come from a sampled frame, not the frame on screen.
    func requestFaceCrops(for url: URL) {
        guard faceCrops?.url != url || faceCrops?.images.isEmpty == true else { return }
        faceCropTask?.cancel()
        guard let analysis = analyses[url], !analysis.faces.isEmpty, GradeEngine.isStill(url) else {
            faceCrops = nil
            return
        }
        let faces = Array(analysis.faces.sorted { $0.area > $1.area }.prefix(3))
        faceCropTask = Task { [weak self] in
            // The viewer decodes the still after selection; wait briefly for it rather than decoding again.
            var image: CIImage?
            for _ in 0..<40 {
                guard let self, !Task.isCancelled, self.workspace?.selection == url else { return }
                if let still = self.workspace?.stillImage, self.workspace?.previewLoadFailed == false {
                    image = still
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let image, !Task.isCancelled else { return }
            let crops = await Task.detached(priority: .userInitiated) { () -> [CGImage] in
                faces.compactMap { Self.crop(image, face: $0) }
            }.value
            guard let self, !Task.isCancelled, self.workspace?.selection == url else { return }
            faceCrops = (url, crops)
        }
    }

    /// A 176-pixel square at the eye line, so it shows at 1:1 in an 88-point loupe on a Retina display.
    nonisolated private static func crop(_ image: CIImage, face: CullFace) -> CGImage? {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return nil }
        let box = face.boundingBox
        // Vision's normalized boxes have their origin at the bottom left, as Core Image does.
        let centerX = extent.minX + box.midX * extent.width
        let eyeY = extent.minY + (box.minY + box.height * 0.62) * extent.height
        let side = min(176, extent.width, extent.height)
        var rect = CGRect(x: centerX - side / 2, y: eyeY - side / 2, width: side, height: side).integral
        rect.origin.x = min(max(rect.minX, extent.minX), extent.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, extent.minY), extent.maxY - rect.height)
        return renderContext.createCGImage(image.cropped(to: rect), from: rect, format: .RGBA8,
                                           colorSpace: GradeEngine.sRGB)
    }
}
