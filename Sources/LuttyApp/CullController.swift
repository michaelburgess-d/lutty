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

/// Memoized Cull inspector and pile counts for the current library and analysis state.
struct CullSummary: Equatable {
    var picks = 0
    var rejects = 0
    /// Rows in To Review, where a burst counts once.
    var review = 0
    var total = 0
    var flaggedCount = 0
    /// What Five Stars for the Best of Each Burst would change.
    var bestToMark = 0
    /// What Reject Blurred and Screenshots would change.
    var badToReject = 0
    /// Five-star still photos (videos excluded), used by Suggest Ten Photos.
    var pickedPhotos = 0
    /// Total still photos in the library.
    var photoCount = 0
    /// Whether at least one unmarked photo is eligible for Suggest Ten Photos (no feature-print decoding).
    var hasSuggestiblePhotos = false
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
    @Published var filter = CullFilter.unreviewed {
        didSet {
            guard oldValue != filter else { return }
            // The other pile starts in its own order, and with a picture of its own.
            cachedRows.removeAll()
            workspace?.showPictureOfCullPile()
        }
    }
    @Published var stacksEnabled = true
    @Published var sensitivity = CullSensitivity.normal {
        didSet { if oldValue != sensitivity { regroup(immediate: true) } }
    }
    /// Step to the next item after P or X. On by default in Cull mode.
    @Published var autoAdvance = true
    /// The label in the viewer when something is wrong with the picture (I).
    @Published var showOverlay = true
    /// The Eye Loupe (F). When off it still opens for eyes closed or a soft face, unless turned off on that file.
    @Published var showFaceLoupe = true
    /// The 2-up comparison with the group's best (⌥Space).
    @Published var compareWithBest = false {
        didSet { if oldValue && !compareWithBest { cancelPreviewTasks() } }
    }
    @Published var expandedGroups: Set<String> = []
    /// Z is held: the viewer shows the eyes, or the point the camera focused on, at actual pixels.
    @Published private(set) var isLookingClosely = false
    /// The file the close look is on. Another file is looked at closely as soon as its picture is there.
    private var closeLookURL: URL?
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
    private let analysisGate: BackgroundAnalysisGate
    private(set) var membership: [URL: CullGroup] = [:]
    private var analysisTask: Task<Void, Never>? {
        didSet { teardownBag.track("analysis", task: analysisTask) }
    }
    private var delayedJob: DelayedBackgroundJob?
    private var groupingTask: Task<Void, Never>? {
        didSet { teardownBag.track("grouping", task: groupingTask) }
    }
    private var groupingPending = false
    private var groupingRevision: UInt64 = 0
    private var lastRegroup = Date.distantPast
    private var analysesDirtyForGrouping = false
    private var liveProgress = CullProgress()
    private var runID = UUID()
    private var currentPauseReason: AnalysisScheduler.PauseReason?
    @Published private(set) var pauseDetail: String?
    /// The library the current or last run covered.
    private var analyzedMedia: [URL] = []
    private var pending: [URL: CullAnalysis] = [:]
    private var lastFlush = Date.distantPast
    private var subscriptions: Set<AnyCancellable> = []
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
    private var bursts: [URL: String] = [:] {
        didSet { burstsRevision &+= 1 }
    }
    private var burstsRevision: UInt64 = 0
    private var rowsRevision: UInt64 = 0
    private var cachedRows: [RowsCacheEntry] = []
    private var cachedSorted: [Sorted] = []
    private var cachedProblems: (revision: UInt64, found: Problems)?
    private var cachedTiles: [TilesCacheEntry] = []
    private var cachedSummaryToken: SummaryCacheToken?
    private var cachedSummaryMedia: [URL] = []
    private var cachedSummary = CullSummary()
    private static let previewLimit = 6
    /// Stored analyses read at once.
    private static let lookupBatchSize = 256
    private static let flushInterval: TimeInterval = 0.3
    private static let regroupInterval: TimeInterval = 2.0

    private enum ProfileSnapshot: Equatable {
        case auto
        case explicit(InputProfile)

        init(_ profile: InputProfile?) {
            self = profile.map(Self.explicit) ?? .auto
        }
    }

    /// Everything the rows of a pile depend on besides the files and the pile.
    private struct RowsToken: Equatable {
        let dataRevision: UInt64
        let markRevision: Int
    }

    /// The rows of the open pile. Pictures are their places in `order`, because comparing and hashing the files of a whole
    /// shoot on every step takes too long.
    private struct RowsCacheEntry {
        let order: [URL]
        let token: RowsToken
        let selection: URL?
        let burstsRevision: UInt64
        /// Also what is on screen when the next rows are made, so nothing moves under the person.
        let rows: [PickRow<Int>]
        /// Stays the same while the rows and their bursts do, so the tiles made from them can be kept.
        let revision: UInt64
    }

    private struct TilesCacheEntry {
        let rowsRevision: UInt64
        let stacksEnabled: Bool
        let expandedGroups: Set<String>
        let tiles: [CullTile]
        /// Each picture's place in `tiles`, by its place in the order.
        let places: [Int?]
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
        self.analysisGate = BackgroundAnalysisGate(workspace: workspace, respectScheduler: true)
        workspace.pictureFacts.changed
            .sink { [weak self] in MainActor.assumeIsolated { self?.picturesChanged() } }
            .store(in: &subscriptions)
        mediaChanged(workspace.pictures)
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

    /// Each picture of a burst by the burst's stable key.
    var burstKeys: [URL: String] { bursts }

    var summary: CullSummary {
        let urls = workspace?.pictures ?? analyzedMedia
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
        // One look at every picture answers all of these, because this runs after every mark.
        let sorted = sorted(urls), problems = problems
        var result = CullSummary(total: urls.count, bestCount: groups.count)
        var settledPhotoBursts: Set<String> = []
        for picture in sorted.pictures {
            let url = sorted.order[picture.id]
            let isPhoto = MediaFormats.isStill(url)
            if isPhoto { result.photoCount += 1 }
            switch picture.mark {
            case .pick:
                result.picks += 1
                if isPhoto {
                    result.pickedPhotos += 1
                    if let burst = picture.burst { settledPhotoBursts.insert(burst) }
                }
            case .reject: result.rejects += 1
            case .unmarked: break
            }
        }
        result.review = sorted.review.count
        // The best of each open burst gets five stars, and nothing else changes.
        result.bestToMark = sorted.review.count { sorted.pictures[$0.id].burst != nil }
        result.badToReject = rejectFlaggedCount()
        if result.pickedPhotos < CullActions.defaultSuggestCount {
            result.hasSuggestiblePhotos = sorted.pictures.contains { picture in
                let url = sorted.order[picture.id]
                return CullActions.isSuggestiblePhoto(
                    url: url,
                    mark: picture.mark,
                    cameraStars: picture.cameraStars,
                    burst: picture.burst,
                    analysis: analyses[url],
                    settledBursts: settledPhotoBursts
                )
            }
        }
        result.failedURLs = problems.failed
        result.flaggedCount = problems.flagged
        result.issuesCount = problems.flagged + problems.failed.count
        cachedSummaryToken = token
        cachedSummaryMedia = urls
        cachedSummary = result
        return result
    }

    var failedURLs: [URL] { summary.failedURLs }

    var flaggedCount: Int { summary.flaggedCount }

    var bestCount: Int { summary.bestCount }

    var issuesCount: Int { summary.issuesCount }

    /// What Five Stars for the Best of Each Burst would change, as `lutty-cli media cull auto-pick` does it.
    func autoPickChanges() -> [URL: MediaMark] {
        guard let workspace else { return [:] }
        let sorted = sorted(workspace.pictures)
        return CullActions.autoPickChanges(sorted.pictures.map { $0.identified(as: sorted.order[$0.id]) })
    }

    /// What Suggest Ten Photos would give five stars to, as `lutty-cli media cull suggest` does it.
    func suggestPhotoChanges(count: Int = CullActions.defaultSuggestCount) -> [URL: MediaMark] {
        guard let workspace else { return [:] }
        let sorted = sorted(workspace.pictures)
        return CullActions.suggestChanges(
            sorted.pictures.map { $0.identified(as: sorted.order[$0.id]) },
            analyses: analyses,
            count: count,
            featurePrints: featurePrintCache
        )
    }

    /// What `PickOrder` needs about each picture of a list, and the review pile's order. Only the marks are read again after
    /// a mark, because the rest stays the same until scores, bursts or camera stars change. Pictures are their places in
    /// `order`.
    private struct Sorted {
        let order: [URL]
        /// Where each file is in `order`, and its name in the table of marks.
        let places: [URL: Int]
        let markKeys: [String]
        let token: RowsToken
        let pictures: [PickCandidate<Int>]
        let review: [PickRow<Int>]
    }

    private func sorted(_ order: [URL]) -> Sorted {
        let token = rowsToken, index = cachedSorted.firstIndex { $0.order == order }
        if let index, cachedSorted[index].token == token { return cachedSorted[index] }
        let known = index.map { cachedSorted[$0] }
        let places = known?.places ?? Dictionary(zip(order, order.indices)) { first, _ in first }
        let markKeys = known?.markKeys ?? order.map(MediaMarkTable.pathKey(for:))
        let marks = workspace?.workflow.marks(forKeys: markKeys) ?? []
        guard marks.count == order.count else {
            return Sorted(order: order, places: places, markKeys: markKeys, token: token, pictures: [], review: [])
        }
        var pictures: [PickCandidate<Int>], isSame = false
        if let known, known.token.dataRevision == token.dataRevision {
            pictures = known.pictures
            isSame = true
        } else {
            pictures = CullBrowsing.candidates(order, analyses: analyses, bursts: bursts, stars: workspace?.cameraStars ?? { _ in 0 },
                                               mark: { _ in .unmarked })
                .enumerated().map { $1.identified(as: $0) }
        }
        for (place, mark) in marks.enumerated() where pictures[place].mark != mark {
            pictures[place].mark = mark
            isSame = false
        }
        let review = known.flatMap { isSame ? $0.review : nil } ?? PickOrder.review(pictures)
        let sorted = Sorted(order: order, places: places, markKeys: markKeys, token: token, pictures: pictures, review: review)
        if let index { cachedSorted.remove(at: index) }
        cachedSorted.append(sorted)
        if cachedSorted.count > 4 { cachedSorted.removeFirst() }
        return sorted
    }

    private struct Problems {
        /// Files that could not be checked.
        var failed: [URL]
        /// How many files have something wrong. What is wrong with the pictures among them, and their names in the table
        /// of marks.
        var flagged: Int
        var issues: [[CullIssue]]
        var markKeys: [String]
    }

    /// The pictures with something wrong, found once for each change of the scores.
    private var problems: Problems {
        if let known = cachedProblems, known.revision == dataRevision { return known.found }
        var failed: Set<URL> = [], flagged: [URL: [CullIssue]] = [:]
        for (url, analysis) in analyses {
            if analysis.analysisFailed {
                failed.insert(url)
            } else {
                let issues = analysis.issues
                if !issues.isEmpty { flagged[url] = issues }
            }
        }
        let pictures = flagged.isEmpty ? [] : (workspace?.pictures ?? []).filter { flagged[$0] != nil }
        let found = Problems(failed: failed.isEmpty ? [] : analyzedMedia.filter(failed.contains), flagged: flagged.count,
                             issues: pictures.map { flagged[$0] ?? [] }, markKeys: pictures.map(MediaMarkTable.pathKey(for:)))
        cachedProblems = (dataRevision, found)
        return found
    }

    /// Shared dry-run count for `Reject Blurred and Screenshots` (`UX-094`), using the exact same
    /// `CullActions` logic as execution and `lutty-cli media cull reject-flagged --dry-run`.
    func rejectFlaggedCount(issues: Set<CullIssue> = CullActions.defaultRejectIssues) -> Int {
        // The others have nothing to reject them for.
        let problems = problems
        guard let marks = workspace?.workflow.marks(forKeys: problems.markKeys) else { return 0 }
        return zip(problems.issues, marks).count { CullActions.rejects($0, for: issues, mark: $1) }
    }

    /// The rows of the open pile or list for `order`, as `PickOrder` sorts them. The picture in view and the next few keep
    /// their places while scores arrive and marks change.
    func rows(for order: [URL]) -> [PickRow<URL>] {
        placedRows(for: order).rows.map { Self.row($0, of: order) }
    }

    /// The row of the open pile or list that `url` belongs to.
    func row(of url: URL, in order: [URL]) -> PickRow<URL>? {
        guard let place = sorted(order).places[url] else { return nil }
        return placedRows(for: order).rows.first { $0.members.contains(place) }.map { Self.row($0, of: order) }
    }

    private static func row(_ row: PickRow<Int>, of order: [URL]) -> PickRow<URL> {
        PickRow(id: order[row.id], members: row.members.map { order[$0] })
    }

    private func placedRows(for order: [URL]) -> RowsCacheEntry {
        let token = rowsToken, selection = workspace?.selection
        let index = cachedRows.firstIndex { $0.order == order }
        if let index, cachedRows[index].token == token, cachedRows[index].selection == selection { return cachedRows[index] }
        let known = index.map { cachedRows[$0] }
        let sorted = sorted(order)
        var rows = CullBrowsing.rows(
            filter, of: sorted.pictures, isBest: { isBest(order[$0]) },
            hasProblem: { analyses[order[$0]].map { $0.analysisFailed || !$0.issues.isEmpty } ?? false },
            shown: known?.rows ?? [], current: selection.flatMap { sorted.places[$0] }, review: sorted.review)
        var revision = rowsRevision &+ 1
        if let known, known.burstsRevision == burstsRevision, known.rows == rows {
            // Most steps move nothing, and then the tiles stay too.
            rows = known.rows
            revision = known.revision
        } else {
            rowsRevision = revision
            if let known { cachedTiles.removeAll { $0.rowsRevision == known.revision } }
        }
        let entry = RowsCacheEntry(order: order, token: token, selection: selection, burstsRevision: burstsRevision, rows: rows,
                                   revision: revision)
        if let index {
            cachedRows[index] = entry
        } else {
            if cachedRows.count >= 32 { cachedRows.removeFirst() }
            cachedRows.append(entry)
        }
        return entry
    }

    private var rowsToken: RowsToken {
        RowsToken(dataRevision: dataRevision, markRevision: workspace?.workflow.markRevision ?? 0)
    }

    /// What a mark on `url`, the picture in view, changes: the whole burst when it is rejected and not open.
    func targets(_ mark: MediaMark, on url: URL, in order: [URL]) -> [URL] {
        CullBrowsing.targets(mark, on: url, rows: row(of: url, in: order).map { [$0] } ?? [], bursts: bursts,
                             stacksEnabled: stacksEnabled, expanded: expandedGroups)
    }

    /// The next picture that still needs a decision once `targets` have `mark`.
    func next(after url: URL, marking mark: MediaMark, targets: Set<URL>, in order: [URL]) -> URL? {
        CullBrowsing.nextAfterMarking(url, tiles: tiles(for: order), bursts: bursts, marked: targets,
                                      settledBurst: mark == .pick && filter == .unreviewed ? bursts[url] : nil)
    }

    /// The tiles Cull mode shows for `order`: the open pile's rows, with a burst that needs a decision as one tile until it
    /// is opened. Pass `stacksEnabled: false` for the same files without bursts. The same list comes back until the tiles
    /// change, so views can compare it at no cost.
    func tiles(for order: [URL], stacksEnabled override: Bool? = nil) -> [CullTile] {
        placedTiles(for: order, stacksEnabled: override ?? stacksEnabled).tiles
    }

    private func placedTiles(for order: [URL], stacksEnabled: Bool) -> TilesCacheEntry {
        let rows = placedRows(for: order)
        if let hit = cachedTiles.first(where: {
            $0.rowsRevision == rows.revision && $0.stacksEnabled == stacksEnabled && $0.expandedGroups == expandedGroups
        }) {
            return hit
        }
        let pictures = sorted(order).pictures
        let tiles = CullBrowsing.tiles(rows.rows, url: { order[$0] }, burst: { pictures[$0].burst }, stacksEnabled: stacksEnabled,
                                       expanded: expandedGroups)
        let entry = TilesCacheEntry(rowsRevision: rows.revision, stacksEnabled: stacksEnabled, expandedGroups: expandedGroups,
                                    tiles: tiles, places: CullBrowsing.tilePlaces(tiles, of: rows.rows, count: order.count))
        if cachedTiles.count >= 32 { cachedTiles.removeFirst() }
        cachedTiles.append(entry)
        return entry
    }

    func toggleExpanded(_ key: String) {
        if expandedGroups.contains(key) { expandedGroups.remove(key) } else { expandedGroups.insert(key) }
    }

    /// One line for the inspector while pictures are being checked, or nil.
    var statusLine: String? {
        guard progress.running, progress.total > 0 else { return nil }
        return "Checking \(progress.completed) of \(progress.total)"
            + (progress.paused ? " · \(pauseDetail ?? "Paused while playing or exporting")" : "")
    }

    // MARK: - Mode and library changes

    private func modeChanged() {
        if isCullMode {
            startAnalysis()
        } else {
            compareWithBest = false
            endCloseLook()
            cachedRows.removeAll()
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
        faceCropTask?.cancel()
        faceCropTask = nil
        faceCropRequestedURL = nil
        faceCropFrameRevision = nil
        cancelPreviewTasks()
        if compareWithBest { compareWithBest = false }
        endCloseLook()
    }

    private func picturesChanged() {
        guard let workspace else { return }
        // Camera stars and marks from the camera decide the order, so the lists are made again.
        markDataChanged()
        if isCullMode { objectWillChange.send() }
        mediaChanged(workspace.pictures)
        if !groups.isEmpty { regroup(immediate: true) }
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
        bursts = [:]
        cachedTiles.removeAll()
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
    }

    private func cancelPreviewTasks() {
        for entry in previewTasks.values { entry.task.cancel() }
        previewTasks.removeAll()
    }

    private func cancelSecondaryWork(clearCaches: Bool) {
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
        cachedSummaryToken = nil
    }

    // MARK: - Analysis

    /// Starts background Cull quality analysis without entering Cull mode when the Media
    /// `Flag: Accidental` filter is active and unanalyzed library files remain.
    func ensureAnalyzedForAccidentalFilter() {
        guard let workspace, !workspace.isCaptureSession, !workspace.pictures.isEmpty else { return }
        guard !progress.running else { return }
        guard workspace.pictures.contains(where: { analyses[$0] == nil }) else { return }
        startAnalysis(retryFailed: false, urls: workspace.pictures)
    }

    /// Starts or restarts the folder's analysis. `retryFailed` analyses files that failed before again.
    func startAnalysis(retryFailed: Bool = false, urls explicitURLs: [URL]? = nil) {
        cancelAnalysis(restarting: true)
        guard let workspace else { return }
        let urls = explicitURLs ?? workspace.pictures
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
        currentPauseReason = nil
        pauseDetail = nil
        analysisGate.beginSync { [weak self] state in
            guard let self, run == self.runID, self.liveProgress.running else { return }
            self.applyPauseState(state)
        }
        let scope = workspace.currentFolder?.lastPathComponent ?? "\(liveProgress.total) items"
        let dedupKey = "cull-analysis:\(workspace.currentFolder?.standardizedFileURL.path ?? "library")"
        delayedJob = workspace.jobs.startDelayed(
            after: .milliseconds(500),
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
            isStillValid: { [weak self] in
                guard let self else { return false }
                return run == self.runID && self.liveProgress.running
            },
            cancellation: { [weak self] in
                self?.cancelAnalysis()
            }
        )
        updateJob()
        analysisTask = Task { [weak self] in await self?.analyze(todo, run: run) }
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
        await analysisGate.attachScheduler()
        guard !Task.isCancelled, run == runID, liveProgress.running else { return }

        do {
            // Everything already stored shows first, so only the rest waits for decoding.
            let misses = try await receiveStoredAnalyses(todo, run: run)
            guard !Task.isCancelled, run == runID else { return }
            flush(regroupImmediately: false)

            let files = AnalysisFiles(queue: CullAnalysisQueue(order: analysisOrder, pending: misses))
            try await analyzer.analyzeStream(
                next: { [weak self] mayWait in
                    await self?.nextStep(files, mayWait: mayWait, run: run) ?? .finished
                },
                receive: { [weak self] url, analysis in
                    await self?.receive(url, analysis, from: files, run: run)
                }
            )
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, run == runID else { return }
            failRun(error)
            return
        }
        guard !Task.isCancelled, run == runID else { return }
        finishRun()
    }

    /// The files a run has still to hand out, and the profile each one was handed out with.
    @MainActor
    private final class AnalysisFiles {
        var queue: CullAnalysisQueue
        var snapshots: [URL: ProfileSnapshot] = [:]

        init(queue: CullAnalysisQueue) { self.queue = queue }
    }

    private var analysisOrder: [URL] { workspace?.visibleMedia ?? analyzedMedia }

    /// Receives every stored analysis among `todo` and returns the files without one.
    private func receiveStoredAnalyses(_ todo: Set<URL>, run: UUID) async throws -> Set<URL> {
        var queue = CullAnalysisQueue(order: analysisOrder, pending: todo)
        var misses: Set<URL> = []
        while !queue.isEmpty {
            guard await analysisGate.waitWhilePaused(isCurrent: { [weak self] in self?.runID == run }) else {
                throw CancellationError()
            }
            let batch = queue.next(limit: Self.lookupBatchSize, around: workspace?.selection)
            guard !batch.isEmpty else { break }
            var profiles: [URL: InputProfile] = [:]
            var snapshots: [URL: ProfileSnapshot] = [:]
            for url in batch {
                let profile = explicitInputProfile(for: url)
                if let profile { profiles[url] = profile }
                snapshots[url] = ProfileSnapshot(profile)
            }
            let batchProfiles = profiles
            let hits = try await analyzer.cachedAnalyses(for: batch, inputProfileForURL: { batchProfiles[$0] })
            guard !Task.isCancelled, run == runID else { throw CancellationError() }
            for url in batch {
                if hits[url] != nil {
                    analyzedInputProfiles[url] = snapshots[url]
                } else {
                    misses.insert(url)
                }
            }
            if !hits.isEmpty { receive(hits) }
        }
        return misses
    }

    private func nextStep(_ files: AnalysisFiles, mayWait: Bool, run: UUID) async -> CullAnalyzer.StreamStep {
        guard run == runID, !files.queue.isEmpty else { return .finished }
        if analysisGate.currentState().isPaused {
            guard mayWait else { return .wait }
            guard await analysisGate.waitWhilePaused(isCurrent: { [weak self] in self?.runID == run }) else {
                return .finished
            }
        }
        guard let url = files.queue.next(limit: 1, around: workspace?.selection).first else { return .finished }
        let profile = explicitInputProfile(for: url)
        files.snapshots[url] = ProfileSnapshot(profile)
        return .analyze(url, inputProfile: profile)
    }

    private func receive(_ url: URL, _ analysis: CullAnalysis, from files: AnalysisFiles, run: UUID) {
        guard run == runID else { return }
        analyzedInputProfiles[url] = files.snapshots.removeValue(forKey: url)
        receive([url: analysis])
    }

    private func applyPauseState(_ state: BackgroundAnalysisGate.PauseState) {
        let shouldPause = state.isPaused
        let wasPaused = liveProgress.paused
        let previousReason = currentPauseReason
        if shouldPause && !wasPaused {
            flush(regroupImmediately: false)
        }
        liveProgress.paused = shouldPause
        currentPauseReason = state.reason
        pauseDetail = state.statusLine
        if progress != liveProgress {
            progress = liveProgress
        }
        guard let delayedJob else { return }
        if let reason = state.reason {
            delayedJob.markPaused(reason: reason)
        } else if let busyDetail = state.statusLine {
            if previousReason != nil {
                delayedJob.markResumed(detail: busyDetail)
            }
            delayedJob.update(detail: busyDetail, completed: progress.completed, total: progress.total)
        } else if wasPaused || previousReason != nil {
            delayedJob.markResumed(detail: jobDetail)
            delayedJob.update(detail: jobDetail, completed: progress.completed, total: progress.total)
        }
    }

    func pauseAnalysis() {
        guard liveProgress.running else { return }
        analysisGate.pause()
    }

    func resumeAnalysis(overrideSystem: Bool = false) {
        guard liveProgress.running else { return }
        analysisGate.resume(overrideSystem: overrideSystem)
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
        analysisGate.stop()
        liveProgress.running = false
        liveProgress.paused = false
        currentPauseReason = nil
        pauseDetail = nil
        flush(regroupImmediately: true)
        analysisTask = nil
        let job = delayedJob
        delayedJob = nil
        let failed = progress.failed
        workspace?.succeeded(doing: "analyse the photos")
        job?.finish(
            state: .completed,
            detail: "\(progress.completed - failed) analysed" + (failed > 0 ? " · \(failed) failed" : "")
        )
    }

    private func failRun(_ error: Error) {
        analysisGate.stop()
        liveProgress.running = false
        liveProgress.paused = false
        currentPauseReason = nil
        pauseDetail = nil
        flush(regroupImmediately: true)
        analysisTask = nil
        let job = delayedJob
        delayedJob = nil
        workspace?.report(error, doing: "analyse the photos", unaffected: "Results so far are kept.", delayed: job)
    }

    /// Stops the current run. Results so far are kept.
    func cancelAnalysis(restarting: Bool = false) {
        let wasRunning = liveProgress.running
        analysisGate.stop()
        analysisTask?.cancel()
        analysisTask = nil
        runID = UUID()
        currentPauseReason = nil
        pauseDetail = nil
        if liveProgress.running {
            liveProgress.running = false
            liveProgress.paused = false
        }
        flush(regroupImmediately: true)
        let job = delayedJob
        delayedJob = nil
        job?.finish(state: .cancelled, detail: "Stopped at \(progress.completed)/\(progress.total)")
        if !restarting, wasRunning, let workspace, workspace.folderAnalyzeSetting {
            workspace.scheduleFolderAnalyze()
        }
    }

    private var jobDetail: String {
        if let currentPauseReason { return currentPauseReason.statusLine }
        if let pauseDetail { return pauseDetail }
        return progress.paused ? "Paused while exporting" : "\(progress.completed) of \(progress.total)"
    }

    private func updateJob() {
        guard let delayedJob else { return }
        if let currentPauseReason {
            delayedJob.markPaused(reason: currentPauseReason)
        } else {
            delayedJob.update(detail: jobDetail, completed: progress.completed, total: progress.total)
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
        let stars = Dictionary(urls.map { ($0, workspace?.cameraStars(of: $0) ?? 0) }) { first, _ in first }
        groupingRevision &+= 1
        let revision = groupingRevision
        lastRegroup = Date()
        analysesDirtyForGrouping = false
        groupingTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                CullGrouper.group(urls: urls, analyses: snapshot, sensitivity: sensitivity, featurePrints: cache, cameraStars: stars)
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
        bursts = CullBrowsing.burstKeys(result)
        if groupsChanged { groups = result }
        if expandedChanged { expandedGroups = kept }
        markDataChanged()
        if workspace?.mediaSort == .burst || workspace?.mediaGroup == .stacks {
            workspace?.invalidateMediaLists()
        }
    }

    // MARK: - Previews

    /// The picture `step` places from `url` in Cull's order, which is where P, X and the arrow keys go. The workspace gets
    /// the pictures ahead ready with it.
    func previewTarget(from url: URL, by step: Int) -> URL? {
        guard let workspace else { return nil }
        let order = workspace.visibleMedia
        let shown = placedTiles(for: order, stacksEnabled: stacksEnabled)
        // A picture inside a closed burst has no tile, and moves from the burst's.
        guard let place = sorted(order).places[url], let tile = shown.places[place] else {
            return CullBrowsing.advanceTarget(from: url, tiles: shown.tiles, membership: membership, step: step)
        }
        return shown.tiles.indices.contains(tile + step) ? shown.tiles[tile + step].url : nil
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

    // MARK: - Close look

    /// Z is down: actual pixels around the eyes or the focus point. The next picture opens the same way while it is held.
    func beginCloseLook() {
        guard !isLookingClosely else { return }
        isLookingClosely = true
        lookCloselyIfReady()
    }

    /// Z is up, or its release will never come.
    func endCloseLook() {
        guard isLookingClosely else { return }
        isLookingClosely = false
        closeLookURL = nil
        workspace?.fit()
    }

    private func lookCloselyIfReady() {
        guard isLookingClosely, let workspace, let url = workspace.selection, closeLookURL != url,
              workspace.sourceSize.width > 0, workspace.isVideo || workspace.stillImage != nil else { return }
        closeLookURL = url
        // A clip is scored on frames sampled from it, which may not be the one on screen.
        let point = GradeEngine.isStill(url) ? analyses[url]?.comparisonPoint : nil
        workspace.lookClosely(at: point ?? CGPoint(x: 0.5, y: 0.5))
    }

    private func viewerFrameUpdated() {
        lookCloselyIfReady()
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
        // Focus is judged here, so a JPEG or HEIF shows every pixel although its preview has fewer.
        let isReduced = workspace.map { $0.stillPreviewIsReduced && !$0.isRawStill && $0.detailedStill === still } ?? false
        let detailed = workspace?.detailedStill ?? still
        faceCropTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> [CGImage?] in
                guard !Task.isCancelled else { return faces.map { _ in nil } }
                let still = isReduced ? (try? engine.openDecodedStill(url)) ?? detailed : detailed
                return faces.map { face in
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
