import Foundation
import LuttyCore
import SwiftUI

enum MediaGroup: String, CaseIterable {
    case none = "None", day = "Day", event = "Event", place = "Place", camera = "Camera", orientation = "Orientation",
         stacks = "Stacks"

    /// The core grouping mode, or nil for None, Place (`placeGroups`), and Stacks (`stackGroups`).
    var mode: MediaGrouping.Mode? {
        switch self {
        case .none: nil
        case .day: .day
        case .event: .event
        case .place: nil
        case .camera: .camera
        case .orientation: .orientation
        case .stacks: nil
        }
    }
}

enum MediaOrientationFilter: String, CaseIterable {
    case any = "Any", landscape = "Landscape", portrait = "Portrait", square = "Square"

    var value: MediaMetadata.Orientation? {
        switch self {
        case .any: nil
        case .landscape: .landscape
        case .portrait: .portrait
        case .square: .square
        }
    }
}

/// Length bands for the Media filter. The bands meet without overlapping: each lower edge is included and each
/// upper edge is excluded, so a clip of exactly 15 s is in "15 s–1 min" and one of exactly 5 min is in
/// "5 min or more". `MediaGrouping.Filter` takes inclusive bounds, so an excluded upper edge is passed as the
/// largest value below it.
enum MediaLengthFilter: String, CaseIterable {
    case any = "Any", underFifteenSeconds = "Under 15 s", fifteenSecondsToOneMinute = "15 s–1 min",
         oneToFiveMinutes = "1–5 min", overFiveMinutes = "5 min or more"

    var bounds: (min: Double?, max: Double?) {
        switch self {
        case .any: (nil, nil)
        case .underFifteenSeconds: (nil, 15.0.nextDown)
        case .fifteenSecondsToOneMinute: (15, 60.0.nextDown)
        case .oneToFiveMinutes: (60, 300.0.nextDown)
        case .overFiveMinutes: (300, nil)
        }
    }

}

enum MediaFlagFilter: String, CaseIterable {
    case any = "Any", tooShort = "Too Short", duplicate = "Duplicate", accidental = "Accidental"
}

enum MediaMomentsFilter: String, CaseIterable {
    case any = "Any"
    case hasMoments = "Has Moments"
    case noMoments = "No Moments"
    case notAnalyzed = "Not Analysed"

    var value: MediaGrouping.MomentFilter? {
        switch self {
        case .any: nil
        case .hasMoments: .hasMoments
        case .noMoments: .noMoments
        case .notAnalyzed: .notAnalyzed
        }
    }
}

/// The Media inspector's metadata filters. They live only for the session, like search, and are combined with AND.
/// An active filter needs the catalog: files whose value is unknown, not yet read or unreadable do not match.
struct MediaFilterState: Equatable {
    var orientation = MediaOrientationFilter.any
    var length = MediaLengthFilter.any
    var flag = MediaFlagFilter.any
    var moments = MediaMomentsFilter.any
    var hasAudio = false
    var hdr = false
    var hasLocation = false
    /// At least this many stars, five being a pick. Zero shows every picture.
    var minStars = 0

    var isEmpty: Bool {
        minStars == 0 && orientation == .any && length == .any && flag == .any && moments == .any && !hasAudio && !hdr && !hasLocation
    }

    /// The typed core filter, or nil when nothing is active. The bands always form a valid range.
    var filter: MediaGrouping.Filter? {
        guard orientation != .any || length != .any || flag == .tooShort || moments != .any || hasAudio || hdr || hasLocation
            || minStars > 0 else {
            return nil
        }
        let bounds = length.bounds
        return try? MediaGrouping.Filter(orientation: orientation.value, minSeconds: bounds.min,
                                         maxSeconds: bounds.max, hasAudio: hasAudio, hdr: hdr,
                                         hasLocation: hasLocation, flag: flag == .tooShort ? .tooShort : nil,
                                         moments: moments.value, minStars: minStars > 0 ? minStars : nil)
    }

    static func starsTitle(_ count: Int) -> String {
        switch count {
        case 0: "Any"
        case 5: "★5"
        default: "★\(count) or More"
        }
    }
}

extension MediaSort {
    var order: MediaGrouping.Sort {
        switch self {
        case .name: .name
        case .modified: .modified
        case .captured: .captured
        case .duration: .duration
        case .size: .size
        case .interest: .score
        case .burst: .burst
        case .moments: .moments
        case .relevance: .score
        case .stars: .stars
        }
    }

    /// Name, Modified, Stars, Score, Burst, Moments and Relevance use facts already on hand. The other keys need the metadata catalog.
    var needsCatalog: Bool {
        self != .name && self != .modified && self != .interest && self != .burst && self != .moments && self != .relevance
            && self != .stars
    }

    var isDateSort: Bool { self == .captured || self == .modified }

    func displayTitle(hasCullAnalyses: Bool, hasMomentAnalyses: Bool) -> String {
        switch self {
        case .interest:
            (hasCullAnalyses || hasMomentAnalyses) ? "Score" : "Score (needs analysis)"
        case .burst:
            hasCullAnalyses ? "Burst" : "Burst (needs analysis)"
        case .moments:
            hasMomentAnalyses ? "Moments" : "Moments (needs analysis)"
        default:
            rawValue
        }
    }
}

/// Identifies a Media grid section: a core group, a Place group, a Burst stack group, or Info Pending.
enum MediaSectionKey: Hashable, Sendable {
    case standard(MediaGrouping.Group.Key)
    case place(MediaGrouping.PlaceGroup.Key)
    case stack(MediaGrouping.StackGroup.Key)
    case infoPending
}

/// One heading and its items in the Media inspector grid.
struct MediaSection: Identifiable {
    let id: MediaSectionKey
    /// The heading: a day, an event's span, a place, a camera or an orientation.
    let title: String
    let urls: [URL]
    let seconds: Double
    /// Day and Event groups' saved place names, such as "Lisbon" or "Lisbon +2", drawn on their own line so they
    /// stay legible in a narrow inspector. Nil without a saved name; never coordinates.
    var placeSubtitle: String? = nil

    /// The title with its place names, such as "12 May 2025 · Lisbon", for tooltips.
    var fullTitle: String { placeSubtitle.map { "\(title) · \($0)" } ?? title }

    /// The title with its place names for VoiceOver, with "+2" read as "and 2 more places".
    var spokenTitle: String {
        placeSubtitle.map { "\(title), \(MediaSectionTitle.spokenPlace($0))" } ?? title
    }

    var countText: String { urls.count == 1 ? "1 item" : "\(urls.count) items" }

    var durationText: String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 60 { return "\(Int(seconds.rounded())) s" }
        guard let minutes = Int(exactly: (seconds / 60).rounded()) else { return nil }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    var spokenDuration: String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 60 {
            let rounded = Int(seconds.rounded())
            return rounded == 1 ? "1 second" : "\(rounded) seconds"
        }
        guard let minutes = Int(exactly: (seconds / 60).rounded()) else { return nil }
        let hours = minutes / 60, rest = minutes % 60
        let restText = rest == 1 ? "1 minute" : "\(rest) minutes"
        guard hours > 0 else { return restText }
        return (hours == 1 ? "1 hour" : "\(hours) hours") + (rest > 0 ? " \(restText)" : "")
    }
}

/// Capture metadata for catalog-backed controls and visible video tiles, read off the main actor.
///
/// Full reads revalidate each file's fingerprint. Visible reads populate badges in the default view.
/// Results from an older refresh are dropped, and removed files drop their entries.
@MainActor
final class MediaCatalog: ObservableObject {
    enum Phase: Equatable {
        case idle
        case reading(done: Int, total: Int)
        case finished
    }

    struct SectionKey: Equatable {
        let urls: [URL]
        let revision: Int
        let group: MediaGroup
        let sort: MediaSort
        let direction: MediaGrouping.SortDirection
        let filter: MediaFilterState
        /// Saved place names change Place, Day and Event titles without changing the catalog.
        let placeNamesRevision: Int
        /// Automatic moments updates change Score/Moments sort and Moments filter without changing the catalog.
        let momentsRevision: Int
        /// Cull analysis/group counts change Score/Burst sort and Stacks grouping without changing the catalog.
        let cullAnalysesCount: Int
        let cullGroupsCount: Int
        /// Whether capture info is still streaming (surfaces trailing `Info Pending` section).
        let isReading: Bool
        /// Camera clock corrections change Captured sort and Day/Event groups without re-reading metadata.
        let cameraClocksRevision: Int
    }

    @Published private(set) var phase = Phase.idle
    /// Files whose metadata could not be read or timed out. They stay listed and sort or group as undated.
    @Published private(set) var unreadable: Set<URL> = []
    /// Per-sort direction overrides toggled by the user (`UX-095`).
    @Published private(set) var sortDirectionOverrides: [MediaSort: MediaGrouping.SortDirection] = [:]
    /// Per-folder remembered sort/group/direction preferences (`UX-095` / O-16).
    private(set) var folderOrderMemory: [URL: (sort: MediaSort, group: MediaGroup, direction: MediaGrouping.SortDirection?)] = [:]
    private(set) var folderDefaultApplied: Set<URL> = []
    private(set) var entries: [URL: MediaMetadata] = [:]
    /// Bumped whenever `entries` changes, so cached orders and sections are rebuilt.
    private(set) var revision = 0
    /// Project-wide camera clock corrections, mirrored here so tile tooltips reflect them automatically.
    private(set) var cameraClocks = CameraClocks()
    var onChange: (@MainActor () -> Void)?
    var onFinish: (@MainActor () -> Void)?
    var sectionCache: (key: SectionKey, sections: [MediaSection])?
    /// Bumped whenever new entries are published, so duration badges and tile tooltips redraw. Unlike `onChange`,
    /// it never re-sorts the list, so badge reads for the default Name order stay cheap.
    @Published private(set) var badgeRevision = 0
    /// Collapsed group headers. Kept here rather than in the view so a collapse survives a tab switch, and in its
    /// own object so catalog reads never redraw the grids. Collapsing only hides tiles; the selection is untouched.
    let collapse = MediaSectionCollapse()

    private var fingerprints: [URL: UnifyFileFingerprint] = [:]
    /// URLs currently holding provisional Spotlight metadata that has not yet been confirmed natively.
    private var provisionalURLs: Set<URL> = []
    private var generation = 0
    private var task: Task<Void, Never>?
    private var publishedRevision = 0
    private var lastPublish = ContinuousClock.now
    /// Files from the last refresh. Visible-tile reads apply only to files still listed.
    private var listed: Set<URL> = []
    /// Standardized folder URL from the last refresh, to skip redundant full rescans when already `.finished`.
    private var lastRefreshedFolder: URL?
    /// Video tiles on screen that asked for a duration badge, counted because the tray and the inspector can show
    /// the same file at once.
    private var visible: [URL: Int] = [:]
    private var visibilityChangedAt = ContinuousClock.now
    /// Badge reads that failed or timed out. They are not marked unreadable, because a background read can time
    /// out under load; the next full read for a sort, group or filter tries them again.
    private var visibleFailed: Set<URL> = []
    private var visibleTask: Task<Void, Never>?
    /// Single cancellable prefetch task for the currently selected file's header metadata, replaced on each selection.
    private var prefetchTask: Task<Void, Never>?

    func metadata(for url: URL) -> MediaMetadata? { entries[url] }

    /// Confirmed native metadata for `url`, excluding provisional Spotlight entries whose dates have no time zone.
    func confirmedMetadata(for url: URL) -> MediaMetadata? {
        guard !provisionalURLs.contains(url) else { return nil }
        return entries[url]
    }

    func setCameraClocks(_ clocks: CameraClocks) {
        guard cameraClocks != clocks else { return }
        cameraClocks = clocks
        sectionCache = nil
        badgeRevision &+= 1
    }

    var isReading: Bool {
        if case .reading = phase { return true }
        return false
    }

    func sortDirection(for sort: MediaSort) -> MediaGrouping.SortDirection {
        sortDirectionOverrides[sort] ?? MediaGrouping.defaultDirection(for: sort.order)
    }

    func isSortDirectionOverridden(for sort: MediaSort) -> Bool {
        sortDirectionOverrides[sort] != nil
    }

    func setSortDirection(_ direction: MediaGrouping.SortDirection, for sort: MediaSort) {
        let defaultDir = MediaGrouping.defaultDirection(for: sort.order)
        let next: MediaGrouping.SortDirection? = (direction == defaultDir) ? nil : direction
        guard sortDirectionOverrides[sort] != next else { return }
        sortDirectionOverrides[sort] = next
        changed(force: true)
    }

    func toggleSortDirection(for sort: MediaSort) {
        let current = sortDirection(for: sort)
        setSortDirection(current == .ascending ? .descending : .ascending, for: sort)
    }

    func resetSortDirections() {
        guard !sortDirectionOverrides.isEmpty else { return }
        sortDirectionOverrides.removeAll()
        changed(force: true)
    }

    func clearSortDirectionOverride(for sort: MediaSort) {
        guard sortDirectionOverrides.removeValue(forKey: sort) != nil else { return }
        changed(force: true)
    }

    func rememberFolderOrder(folder: URL, sort: MediaSort, group: MediaGroup) {
        let key = folder.standardizedFileURL
        folderOrderMemory[key] = (sort, group, sortDirectionOverrides[sort])
        folderDefaultApplied.insert(key)
    }

    func markFolderDefaultApplied(_ folder: URL) {
        folderDefaultApplied.insert(folder.standardizedFileURL)
    }

    func hasAppliedFolderDefault(_ folder: URL) -> Bool {
        folderDefaultApplied.contains(folder.standardizedFileURL)
    }

    /// Adopts capture metadata populated by background analysis (such as Analyse on Open) so badges,
    /// tooltips, sorts and groups update without redundant SQLite reads, preserving the 400 ms publish throttle.
    func adoptCachedMetadata(_ results: [URL: MediaMetadata], fingerprints prints: [URL: UnifyFileFingerprint]) {
        guard !results.isEmpty else { return }
        var updated = false
        for (url, metadata) in results where listed.contains(url) {
            guard let incomingPrint = prints[url] else { continue }
            if let existingPrint = fingerprints[url],
               existingPrint == incomingPrint, !provisionalURLs.contains(url), entries[url] != nil {
                continue
            }
            provisionalURLs.remove(url)
            unreadable.remove(url)
            visibleFailed.remove(url)
            entries[url] = metadata
            fingerprints[url] = incomingPrint
            updated = true
        }
        guard updated else { return }
        changed(force: false)
    }

    /// Publishes any throttled metadata adopted from background analysis once streaming finishes.
    func flushAdoptedMetadata() {
        if publishedRevision != revision { publish() }
    }

    /// Prunes entries to `files`. When `needed`, revalidates what is stored and reads anything new or changed.
    /// `retryFailed` reads unreadable files again, as on a folder open or add.
    func refresh(_ files: [URL], needed: Bool, retryFailed: Bool, folder: URL? = nil) {
        let normalizedFolder = folder?.standardizedFileURL
        let wanted = Set(files)
        if needed, !retryFailed, !files.isEmpty, phase == .finished,
           listed == wanted, lastRefreshedFolder == normalizedFolder {
            return
        }
        lastRefreshedFolder = normalizedFolder
        generation += 1
        task?.cancel()
        task = nil
        visibleTask?.cancel()
        visibleTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        visibleFailed = []
        listed = wanted
        let removed = entries.keys.filter { !wanted.contains($0) || (retryFailed && !needed) }
        for url in removed {
            entries.removeValue(forKey: url)
            fingerprints.removeValue(forKey: url)
            provisionalURLs.remove(url)
        }
        fingerprints = fingerprints.filter { wanted.contains($0.key) }
        provisionalURLs = provisionalURLs.filter { wanted.contains($0) }
        let unread = unreadable.filter { wanted.contains($0) }
        if retryFailed { for url in unread { fingerprints.removeValue(forKey: url) } }
        if unread != unreadable { unreadable = unread }
        if !removed.isEmpty { changed(force: true) }

        guard needed, !files.isEmpty else {
            var removedProvisional = false
            for url in provisionalURLs {
                if entries.removeValue(forKey: url) != nil { removedProvisional = true }
            }
            provisionalURLs.removeAll()
            if removedProvisional { changed(force: true) }
            if phase != .idle { phase = .idle }
            scheduleVisibleReads()
            return
        }
        phase = .reading(done: 0, total: files.count)
        let generation = generation
        let known = fingerprints
        task = Task.detached(priority: .utility) { [weak self] in
            var stale: [(URL, UnifyFileFingerprint)] = []
            var missing: [URL] = []
            for file in files {
                guard !Task.isCancelled else { return }
                if let current = UnifyFileFingerprint.resolved(file) {
                    if known[file] != current { stale.append((file, current)) }
                } else {
                    missing.append(file)
                }
            }
            guard let catalog = self else { return }
            await catalog.begin(generation, rereading: stale.map(\.0), missing: missing)

            // Run Spotlight concurrently alongside native/AnalysisCache reads so warm caches never wait
            // on Spotlight, while cold folders still benefit from fast provisional metadata.
            let staleURLs = stale.map(\.0)
            let spotlightTask: Task<Void, Never>? = staleURLs.isEmpty ? nil : Task.detached(priority: .utility) { [weak self] in
                let provisional = await SpotlightMetadataReader.readProvisional(staleURLs, in: folder)
                guard !Task.isCancelled, !provisional.isEmpty else { return }
                await self?.applyProvisional(generation, results: provisional)
            }

            await withTaskCancellationHandler {
                defer { spotlightTask?.cancel() }
                var start = 0
                while start < stale.count {
                    guard !Task.isCancelled else { return }
                    let chunk = Array(stale[start..<min(start + 8, stale.count)])
                    start += chunk.count
                    let urls = chunk.map(\.0)
                    var results: [URL: MediaMetadata] = [:]
                    var failed: [URL] = []
                    do {
                        results = try await MediaMetadataReader.readCatalog(urls)
                    } catch {
                        // One slow or broken file fails the whole chunk. Read the files singly so the rest still load.
                        for url in urls {
                            guard !Task.isCancelled else { return }
                            do { results[url] = try await MediaMetadataReader.read(url) } catch { failed.append(url) }
                        }
                    }
                    guard !Task.isCancelled else { return }
                    let prints = Dictionary(chunk, uniquingKeysWith: { first, _ in first })
                    await self?.apply(generation, results: results, failed: failed, fingerprints: prints)
                }
                spotlightTask?.cancel()
                await self?.finish(generation)
            } onCancel: {
                spotlightTask?.cancel()
            }
        }
    }

    private func begin(_ generation: Int, rereading stale: [URL], missing: [URL]) {
        guard generation == self.generation else { return }
        var removed = false
        for url in stale + missing {
            // Never show an old entry for a file that is being read again.
            if entries.removeValue(forKey: url) != nil { removed = true }
            fingerprints.removeValue(forKey: url)
            provisionalURLs.remove(url)
        }
        var unread = unreadable.subtracting(stale)
        unread.formUnion(missing)
        let unreadChanged = unread != unreadable
        if unreadChanged { unreadable = unread }
        if removed || unreadChanged { changed(force: true) }
        phase = stale.isEmpty ? .finished : .reading(done: 0, total: stale.count)
        if stale.isEmpty { onFinish?() }
    }

    private func applyProvisional(_ generation: Int, results: [URL: MediaMetadata]) {
        guard generation == self.generation else { return }
        var added = false
        for (url, metadata) in results where listed.contains(url) && entries[url] == nil && fingerprints[url] == nil {
            entries[url] = metadata
            provisionalURLs.insert(url)
            added = true
        }
        if added { changed(force: true) }
    }

    private func apply(_ generation: Int, results: [URL: MediaMetadata], failed: [URL],
                       fingerprints prints: [URL: UnifyFileFingerprint]) {
        guard generation == self.generation else { return }
        for (url, metadata) in results {
            provisionalURLs.remove(url)
            entries[url] = metadata
            fingerprints[url] = prints[url]
        }
        for url in failed {
            provisionalURLs.remove(url)
            entries.removeValue(forKey: url)
            fingerprints[url] = prints[url]
        }
        if !failed.isEmpty { unreadable.formUnion(failed) }
        if case .reading(let done, let total) = phase {
            phase = .reading(done: min(total, done + results.count + failed.count), total: total)
        }
        if !results.isEmpty || !failed.isEmpty { changed(force: false) }
    }

    private func finish(_ generation: Int) {
        guard generation == self.generation else { return }
        task = nil
        phase = .finished
        if publishedRevision != revision { publish() }
        onFinish?()
        scheduleVisibleReads()
    }

    /// Re-sorting a large grid on every chunk is wasteful; publish at most a few times a second while reading.
    private func changed(force: Bool) {
        revision &+= 1
        sectionCache = nil
        if force || ContinuousClock.now - lastPublish > .milliseconds(400) { publish() }
    }

    private func publish() {
        publishedRevision = revision
        lastPublish = .now
        badgeRevision &+= 1
        onChange?()
    }

    // MARK: Duration badges for visible tiles

    /// Whether a tile for `url` should ask for its duration: a listed video with no entry and no failed read.
    private func wantsBadge(_ url: URL) -> Bool {
        listed.contains(url) && entries[url] == nil && !unreadable.contains(url) && !visibleFailed.contains(url)
            && MediaFormats.isVideo(url) && !MediaFormats.isMatroska(url)
    }

    /// Called from a video tile's task while it is on screen; returns when the tile goes away. With the default
    /// Name or Modified order and no group or filter, the catalog is otherwise not read at all, so this reads
    /// only the videos actually shown: in small batches, after scrolling settles, at background priority, cache
    /// first, and never while a full catalog read is already running.
    func trackBadge(_ url: URL) async {
        guard !Task.isCancelled, MediaFormats.isVideo(url), !MediaFormats.isMatroska(url) else { return }
        if visible[url] == nil { visibilityChangedAt = .now }
        visible[url, default: 0] += 1
        defer {
            if let count = visible[url], count > 1 {
                visible[url] = count - 1
            } else {
                visible.removeValue(forKey: url)
                visibilityChangedAt = .now
            }
        }
        scheduleVisibleReads()
        let (lifetime, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        var iterator = lifetime.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func scheduleVisibleReads() {
        guard visibleTask == nil, task == nil, visible.keys.contains(where: wantsBadge) else { return }
        let generation = generation
        visibleTask = Task { [weak self] in
            while !Task.isCancelled, let catalog = self, catalog.generation == generation, catalog.task == nil {
                let settled = catalog.visibilityChangedAt.advanced(by: .milliseconds(300))
                if settled > .now {
                    try? await Task.sleep(until: settled, clock: .continuous)
                    continue
                }
                let batch = Array(catalog.visible.keys.lazy.filter { catalog.wantsBadge($0) }.prefix(8))
                guard !batch.isEmpty else { break }
                let read = Task.detached(priority: .background) { await MediaBadgeRead.read(batch) }
                let result = await withTaskCancellationHandler(operation: { await read.value },
                                                               onCancel: { read.cancel() })
                guard !Task.isCancelled else { return }
                catalog.applyVisible(generation, result)
            }
            if let catalog = self, catalog.generation == generation { catalog.visibleTask = nil }
        }
    }

    private func applyVisible(_ generation: Int, _ result: MediaBadgeRead) {
        guard generation == self.generation, task == nil else { return }
        // A vanished file, a failed read or a read cut short is not asked for again until the next refresh.
        visibleFailed.formUnion(result.requested.filter { result.results[$0] == nil })
        var added = false
        for (url, metadata) in result.results where listed.contains(url) && entries[url] == nil {
            provisionalURLs.remove(url)
            entries[url] = metadata
            fingerprints[url] = result.fingerprints[url]
            added = true
        }
        guard added else { return }
        // The list order does not depend on the catalog here (no full read is running or needed), so only the
        // badges redraw. A later sort, group or filter revalidates these entries by fingerprint.
        revision &+= 1
        sectionCache = nil
        badgeRevision &+= 1
    }

    /// Reads lightweight header metadata for the currently selected file off the main actor so
    /// location notices and tooltips know immediately without reading files during a drag.
    /// Cancels and replaces any earlier in-flight selection prefetch.
    func prefetchMetadata(for urls: [URL]) {
        prefetchTask?.cancel()
        prefetchTask = nil
        let pending = urls.filter { url in
            listed.contains(url) && entries[url] == nil && !unreadable.contains(url) && !visibleFailed.contains(url)
                && !MediaFormats.isMatroska(url)
                && (MediaFormats.isVideo(url) || MediaFormats.isStill(url))
        }
        guard !pending.isEmpty else { return }
        let batch = Array(pending.prefix(64))
        let generation = generation
        prefetchTask = Task { [weak self] in
            let read = Task.detached(priority: .utility) { await MediaBadgeRead.read(batch) }
            let result = await withTaskCancellationHandler(operation: { await read.value },
                                                           onCancel: { read.cancel() })
            guard !Task.isCancelled else { return }
            self?.applyPrefetched(generation, result)
        }
    }

    /// Stores header metadata read on demand for currently listed files without re-sorting the library list.
    func adoptBackgroundMetadata(_ results: [URL: MediaMetadata], fingerprints prints: [URL: UnifyFileFingerprint]) {
        guard !results.isEmpty else { return }
        var added = false
        for (url, metadata) in results where listed.contains(url) && entries[url] == nil {
            provisionalURLs.remove(url)
            entries[url] = metadata
            if let print = prints[url] { fingerprints[url] = print }
            added = true
        }
        guard added else { return }
        revision &+= 1
        sectionCache = nil
        badgeRevision &+= 1
    }

    private func applyPrefetched(_ generation: Int, _ result: MediaBadgeRead) {
        guard generation == self.generation else { return }
        prefetchTask = nil
        visibleFailed.formUnion(result.requested.filter { listed.contains($0) && result.results[$0] == nil })
        var added = false
        for (url, metadata) in result.results where listed.contains(url) && entries[url] == nil {
            provisionalURLs.remove(url)
            entries[url] = metadata
            fingerprints[url] = result.fingerprints[url]
            added = true
        }
        guard added else { return }
        revision &+= 1
        sectionCache = nil
        badgeRevision &+= 1
    }

}

/// One batch of duration-badge reads for visible tiles. Files without a result are not asked for again until the
/// catalog next refreshes.
private struct MediaBadgeRead: Sendable {
    let requested: [URL]
    var results: [URL: MediaMetadata] = [:]
    var fingerprints: [URL: UnifyFileFingerprint] = [:]

    /// Reads a small batch of visible videos for their badges: AnalysisCache first, then the file.
    static func read(_ urls: [URL]) async -> MediaBadgeRead {
        var result = MediaBadgeRead(requested: urls)
        var present: [URL] = []
        for url in urls {
            guard !Task.isCancelled else { return result }
            // Files that vanished are left for the next folder refresh to report.
            if let print = UnifyFileFingerprint.resolved(url) {
                result.fingerprints[url] = print
                present.append(url)
            }
        }
        guard !present.isEmpty, !Task.isCancelled else { return result }
        do {
            result.results = try await MediaMetadataReader.readCatalog(present)
        } catch {
            // The full catalog tries failed files separately when a user needs them for a sort or filter.
        }
        return result
    }
}

extension Workspace {

    /// Whether capture metadata reads from disk are needed for the active sort, group, filter, search, or version stacks.
    var mediaCatalogMetadataNeeded: Bool {
        mediaSort.needsCatalog || (mediaGroup != .none && mediaGroup != .stacks) || !mediaFilter.isEmpty
            || (!mediaSearch.isEmpty && !placeNames.savedNames.isEmpty)
            || hasVersionableVideoPair
    }

    /// True when `Workspace.filteredMedia` should route through `catalogOrdered(_:)` — either because metadata is
    /// needed or because Score/Burst/Moments/Stacks/reversed-direction ordering is handled by `MediaGrouping`.
    var mediaCatalogNeeded: Bool {
        mediaCatalogMetadataNeeded || mediaSort == .interest || mediaSort == .burst || mediaSort == .moments
            || mediaSort == .stars
            || mediaGroup == .stacks || mediaCatalog.isSortDirectionOverridden(for: mediaSort)
    }

    /// Active sort direction (`ascending` or `descending`) for the current `mediaSort` (`UX-095`).
    var mediaSortDirection: MediaGrouping.SortDirection {
        mediaCatalog.sortDirection(for: mediaSort)
    }

    var mediaSortNewestFirst: Bool {
        mediaSortDirection == .descending
    }

    func setMediaSortDirection(_ direction: MediaGrouping.SortDirection) {
        mediaCatalog.setSortDirection(direction, for: mediaSort)
        recordExplicitFolderOrder()
    }

    func toggleMediaSortDirection() {
        mediaCatalog.toggleSortDirection(for: mediaSort)
        recordExplicitFolderOrder()
    }

    func recordExplicitFolderOrder() {
        guard let folder = currentFolder, mediaSort != .relevance else { return }
        mediaCatalog.rememberFolderOrder(folder: folder, sort: mediaSort, group: mediaGroup)
    }

    /// Applies O-16 capture-date folder defaults (Captured / Day for dated folders, Name / None for undated)
    /// or restores the user's remembered per-folder choice (`UX-095`). Exposed for Batch 2 wiring in `WorkspaceLoading`.
    func applyFolderDefaultOrderIfNeeded() {
        guard let folder = currentFolder else { return }
        let key = folder.standardizedFileURL
        if let remembered = mediaCatalog.folderOrderMemory[key] {
            mediaSort = remembered.sort
            mediaGroup = remembered.group
            if let dir = remembered.direction {
                mediaCatalog.setSortDirection(dir, for: remembered.sort)
            } else {
                mediaCatalog.clearSortDirectionOverride(for: remembered.sort)
            }
            return
        }
        guard !mediaCatalog.hasAppliedFolderDefault(key) else { return }
        let exampleSet = Set(examples)
        let folderFiles = media.filter { !exampleSet.contains($0) }
        guard !folderFiles.isEmpty else { return }
        let defaults = MediaGrouping.defaultOrder(for: mediaGroupingItems(folderFiles))
        mediaCatalog.markFolderDefaultApplied(key)
        mediaSort = defaults.sort == .captured ? .captured : .name
        mediaGroup = defaults.mode == .day ? .day : .none
    }

    /// Active human-readable filter recipe parts for empty-state readouts (`UX-092`, `UX-036`).
    var activeMediaFilterRecipe: [String] {
        var parts: [String] = []
        let query = mediaSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { parts.append("Search: \"\(query)\"") }
        if mediaKind != .all { parts.append("Kind: \(mediaKind.rawValue)") }
        if cullActive {
            if cull.filter.pile == nil { parts.append("Cull: \(cull.filter.title)") }
        } else if let mark = workflow.mediaMarkFilter {
            parts.append("Mark: \(mark.title)")
        }
        if mediaFilter.orientation != .any { parts.append("Orientation: \(mediaFilter.orientation.rawValue)") }
        if mediaFilter.length != .any { parts.append("Length: \(mediaFilter.length.rawValue)") }
        if mediaFilter.flag != .any { parts.append("Issue: \(mediaFilter.flag.rawValue)") }
        if mediaFilter.moments != .any { parts.append("Moments: \(mediaFilter.moments.rawValue)") }
        if mediaFilter.hasAudio { parts.append("Has Audio") }
        if mediaFilter.hdr { parts.append("HDR") }
        if mediaFilter.hasLocation { parts.append("Has Location") }
        if mediaFilter.minStars > 0 { parts.append("Stars: \(MediaFilterState.starsTitle(mediaFilter.minStars))") }
        return parts
    }

    /// Called when the media list, examples, sort, group or filter change.
    func refreshMediaCatalog(retryFailed: Bool = false) {
        if mediaCatalog.onChange == nil {
            mediaCatalog.onChange = { [weak self] in self?.mediaCatalogChanged() }
        }
        if mediaCatalog.onFinish == nil {
            mediaCatalog.onFinish = { [weak self] in
                self?.resolvePlaceNamesIfNeeded()
                self?.versions.catalogFinished()
            }
        }
        // Reopening a folder also retries place-name lookups that failed or ran offline this session.
        if retryFailed {
            placeNames.resetSessionAttempts()
            clearFailedTextTokenMetadata()
        }
        var seen = Set<URL>()
        let files = (media + examples).filter { seen.insert($0).inserted }
        mediaCatalog.refresh(files, needed: mediaCatalogMetadataNeeded, retryFailed: retryFailed, folder: currentFolder)
    }

    private func mediaCatalogChanged() {
        versions.catalogChanged()
        invalidateMediaLists()
        objectWillChange.send()
        if grade.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            requestViewerRedraw()
        }
    }

    /// Asks for names of the places in the loaded capture info, when lookups are on and a catalog-backed view
    /// has finished reading. Never called from a view body; the store skips saved, queued and already-tried places,
    /// and sends nothing while lookups are off or in a capture.
    func resolvePlaceNamesIfNeeded() {
        guard !isCaptureSession, placeNames.isLookupEnabled, mediaCatalog.phase == .finished,
              !mediaCatalog.entries.isEmpty, mediaCatalogNeeded else { return }
        var seen = Set<URL>()
        let items = (media + examples).compactMap { url -> MediaGrouping.Item? in
            guard seen.insert(url).inserted, let metadata = mediaCatalog.metadata(for: url) else { return nil }
            return MediaGrouping.Item(url: url, modificationDate: mediaDates[url], metadata: metadata)
        }
        guard !items.isEmpty else { return }
        placeNames.resolveIfNeeded(for: items)
    }

    func mediaGroupingItems(_ urls: [URL]) -> [MediaGrouping.Item] {
        urls.map { url in
            let analysis = cull.analyses[url]
            let score: Double? = analysis.flatMap { $0.analysisFailed ? nil : Double($0.compositeScore) }
            let group = cull.group(for: url)
            let groupID = group.map(CullBrowsing.groupKey)
            let rank = group.flatMap { $0.members.firstIndex(of: url) }
            return MediaGrouping.Item(
                url: url,
                modificationDate: mediaDates[url],
                metadata: mediaCatalog.metadata(for: url),
                interest: moments.interest(for: url, committed: clipMoments(for: url)),
                cullScore: score,
                burstGroupID: groupID,
                burstRank: rank,
                stars: stars(of: url),
                cameraClocks: cameraClocks
            )
        }
    }

    /// The catalog order for the list. Metadata filters apply first, so groups count only matching items. With a
    /// group, the list follows the grid's section order, as the CLI's `media list --group` does, so the tray and
    /// keyboard navigation match the grid.
    func catalogOrdered(_ urls: [URL]) -> [URL] {
        var items = mediaGroupingItems(urls)
        if let active = mediaFilter.filter { items = items.filter { active.matches($0) } }
        if mediaFilter.flag == .duplicate || mediaFilter.flag == .accidental {
            let category: MediaVersions.FlaggedCategory = mediaFilter.flag == .duplicate ? .duplicates : .accidental
            let allowed = Set(MediaVersions.flaggedURLs(
                in: items.map(\.url),
                catalog: mediaCatalog.entries,
                stacks: versions.stacks,
                cullAnalyses: cull.analyses,
                category: category
            ).map(MediaVersions.normalizedPath))
            items = items.filter { allowed.contains(MediaVersions.normalizedPath($0.url)) }
        }
        let direction = mediaSortDirection
        if mediaGroup == .stacks {
            return MediaGrouping.stackGroups(items, groups: cull.groups, sortedBy: mediaSort.order, direction: direction)
                .flatMap { $0.items.map(\.url) }
        }
        let isReading: Bool = {
            if case .reading = mediaCatalog.phase { return true }
            return false
        }()
        if mediaGroup == .place {
            let (ready, pending) = MediaGrouping.partitionPendingInfo(items, isReading: isReading, unreadable: mediaCatalog.unreadable)
            let orderedReady = MediaGrouping.placeGroups(ready, sortedBy: mediaSort.order, direction: direction)
                .flatMap { $0.items.map(\.url) }
            return orderedReady + pending.map(\.url)
        }
        guard let mode = mediaGroup.mode else {
            return MediaGrouping.sort(items, by: mediaSort.order, direction: direction).map(\.url)
        }
        let (ready, pending) = MediaGrouping.partitionPendingInfo(items, isReading: isReading, unreadable: mediaCatalog.unreadable)
        let orderedReady = MediaGrouping.group(ready, by: mode, sortedBy: mediaSort.order,
                                               direction: direction, fallbackTimeZone: .current)
            .flatMap { $0.items.map(\.url) }
        return orderedReady + pending.map(\.url)
    }

    /// Sections for the grid, or nil when Group is None.
    /// Reads saved place names only; it never starts a lookup (`resolvePlaceNamesIfNeeded` does, outside views).
    func mediaSections(_ urls: [URL]) -> [MediaSection]? {
        guard mediaGroup != .none, !(semanticLoaded && semantic.similarAnchor != nil) else { return nil }
        let direction = mediaSortDirection
        let isReading: Bool = {
            if case .reading = mediaCatalog.phase { return true }
            return false
        }()
        let key = MediaCatalog.SectionKey(urls: urls, revision: mediaCatalog.revision, group: mediaGroup,
                                          sort: mediaSort, direction: direction, filter: mediaFilter,
                                          placeNamesRevision: placeNames.revision,
                                          momentsRevision: moments.revision,
                                          cullAnalysesCount: cull.analyses.count,
                                          cullGroupsCount: cull.groups.count,
                                          isReading: isReading,
                                          cameraClocksRevision: cameraClocksRevision)
        if let cached = mediaCatalog.sectionCache, cached.key == key { return cached.sections }
        var sections: [MediaSection]
        if mediaGroup == .stacks {
            sections = MediaGrouping.stackGroups(mediaGroupingItems(urls), groups: cull.groups,
                                                 sortedBy: mediaSort.order, direction: direction).map { group in
                let title: String
                switch group.key {
                case .burst(_, let bestURL):
                    title = "Burst · Best \(mediaTitle(bestURL))"
                case .singles:
                    title = "Single Shots"
                }
                return MediaSection(id: .stack(group.key), title: title, urls: group.items.map(\.url),
                                    seconds: group.seconds)
            }
        } else if mediaGroup == .place {
            let (ready, pending) = MediaGrouping.partitionPendingInfo(mediaGroupingItems(urls),
                                                                      isReading: isReading,
                                                                      unreadable: mediaCatalog.unreadable)
            sections = MediaGrouping.placeGroups(ready, sortedBy: mediaSort.order, direction: direction).map { group in
                let title = group.center.map { placeNames.displayName(for: $0) } ?? MediaPlaces.noLocationTitle
                return MediaSection(id: .place(group.key), title: title, urls: group.items.map(\.url),
                                    seconds: group.seconds)
            }
            if !pending.isEmpty {
                sections.append(MediaSection(id: .infoPending, title: "Info Pending",
                                             urls: pending.map(\.url), seconds: 0))
            }
        } else if let mode = mediaGroup.mode {
            let savedNames = placeNames.savedNames
            let (ready, pending) = MediaGrouping.partitionPendingInfo(mediaGroupingItems(urls),
                                                                      isReading: isReading,
                                                                      unreadable: mediaCatalog.unreadable)
            sections = MediaGrouping.group(ready, by: mode, sortedBy: mediaSort.order,
                                           direction: direction, fallbackTimeZone: .current).map { group in
                let parts = MediaSectionTitle.parts(group, savedNames: savedNames)
                return MediaSection(id: .standard(group.key), title: parts.title, urls: group.items.map(\.url),
                                    seconds: group.seconds, placeSubtitle: parts.place)
            }
            if !pending.isEmpty {
                sections.append(MediaSection(id: .infoPending, title: "Info Pending",
                                             urls: pending.map(\.url), seconds: 0))
            }
        } else {
            return nil
        }
        mediaCatalog.sectionCache = (key, sections)
        return sections
    }
}

/// Which Media group headers are collapsed.
final class MediaSectionCollapse: ObservableObject {
    @Published private(set) var keys: Set<MediaSectionKey> = []

    func contains(_ key: MediaSectionKey) -> Bool { keys.contains(key) }
    func toggle(_ key: MediaSectionKey) {
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
    }
    func expand(_ key: MediaSectionKey) {
        if keys.contains(key) { keys.remove(key) }
    }
}

/// How much of a group the selection holds. Only the group's shown items count.
enum MediaSectionCoverage: Equatable {
    case empty, partial(Int), full

    init(_ urls: [URL], in set: Set<URL>) {
        let count = urls.reduce(0) { $0 + (set.contains($1) ? 1 : 0) }
        self = count == 0 ? .empty : count == urls.count ? .full : .partial(count)
    }
}

extension Workspace {
    /// The header checkbox. Selecting adds the group's shown items to the selection and keeps any other selected
    /// items, like Command-click does for one item. Deselecting removes only this group's items. The current item
    /// never changes.
    func toggleMediaSectionSelection(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if MediaSectionCoverage(urls, in: batchSelection) == .full {
            batchSelection.subtract(urls)
            if let anchor = selectionAnchor, urls.contains(anchor) { selectionAnchor = nil }
        } else {
            batchSelection.formUnion(urls)
            selectionAnchor = urls.last
        }
    }
}

enum MediaSectionTitle {
    /// Day and Event titles add the group's saved place names, such as "12 May 2025 · Lisbon". Unnamed places add
    /// nothing; a title never shows coordinates.
    static func title(_ group: MediaGrouping.Group, savedNames: MediaPlaces.SavedNames = .init(),
                      currentZone: TimeZone = .current) -> String {
        let split = parts(group, savedNames: savedNames, currentZone: currentZone)
        return split.place.map { "\(split.title) · \($0)" } ?? split.title
    }

    /// The heading and, for Day and Event groups, the group's saved place names, kept apart so the header can draw
    /// the place on its own line.
    static func parts(_ group: MediaGrouping.Group, savedNames: MediaPlaces.SavedNames = .init(),
                      currentZone: TimeZone = .current) -> (title: String, place: String?) {
        switch group.key {
        case .all: return ("All Media", nil)
        case .undated: return ("Undated", nil)
        case .day(let day):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? currentZone
            let components = DateComponents(era: day.era, year: day.year, month: day.month, day: day.day, hour: 12)
            let dayTitle = calendar.date(from: components).map {
                $0.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: calendar.timeZone))
            } ?? String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
            return (dayTitle, MediaPlaces.groupPlaceLabel(for: group.items, savedNames: savedNames))
        case .event(let first):
            let span = eventTitle(group.items, currentZone: currentZone) ?? "From \(first.lastPathComponent)"
            return (span, MediaPlaces.groupPlaceLabel(for: group.items, savedNames: savedNames))
        case .camera(let make, let model):
            return (MediaInfoFormatting.cameraText(make: make, model: model) ?? "Unknown Camera", nil)
        case .orientation(let value):
            return (value?.rawValue.capitalized ?? "Unknown Orientation", nil)
        }
    }

    /// A place label for VoiceOver: "Lisbon +2" reads as "Lisbon and 2 more places", "Lisbon +1" as "Lisbon and
    /// 1 more place". The compact "+N" stays on screen.
    static func spokenPlace(_ label: String) -> String {
        guard let range = label.range(of: #" \+(\d+)$"#, options: .regularExpression),
              let count = Int(label[range].dropFirst(2)) else { return label }
        return "\(label[..<range.lowerBound]) and \(count) more \(count == 1 ? "place" : "places")"
    }

    /// The event's capture span, shown in the first clip's own time zone when it stored one.
    private static func eventTitle(_ items: [MediaGrouping.Item], currentZone: TimeZone) -> String? {
        let dated = items.compactMap { item in item.captureDate.map { ($0, item.metadata?.utcOffsetSeconds) } }
            .sorted { $0.0 < $1.0 }
        guard let first = dated.first, let last = dated.last else { return nil }
        let zone = first.1.flatMap { TimeZone(secondsFromGMT: $0) } ?? currentZone
        if last.0.timeIntervalSince(first.0) < 60 {
            return first.0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
        }
        return Date.IntervalFormatStyle(date: .abbreviated, time: .shortened, timeZone: zone).format(first.0..<last.0)
    }
}

/// A group heading in the Media grid: collapse, select-all checkbox, title, item count and total duration. The title
/// is a VoiceOver header carrying the counts; the controls are separate elements beside it. In a narrow inspector
/// the title truncates first and the counts and controls keep their size. A Day or Event group's saved place names
/// get their own line under the title, so they stay legible at the inspector's narrowest; hovering either line
/// shows the whole title.
struct MediaSectionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var collapse: MediaSectionCollapse
    let section: MediaSection
    var unreadable = 0

    var body: some View {
        let collapsed = collapse.contains(section.id)
        let selected = MediaSectionCoverage(section.urls, in: workspace.batchSelection)
        let details = [section.countText, section.durationText].compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button { collapse.toggle(section.id) } label: {
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 16, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityLabel(collapsed ? "Expand \(section.spokenTitle)" : "Collapse \(section.spokenTitle)")
                .optionTooltip(collapsed ? "Expand Group" : "Collapse Group",
                               detail: "Shows or hides this group’s items. Selected items stay selected.")

                Button { workspace.toggleMediaSectionSelection(section.urls) } label: {
                    Image(systemName: checkboxSymbol(selected))
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(selected == .empty ? LuttyTheme.secondary : LuttyTheme.accent)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(section.urls.isEmpty)
                .accessibilityLabel("Select \(section.spokenTitle)")
                .accessibilityAddTraits(.isToggle)
                .accessibilityValue(selectionValue(selected))
                .accessibilityHint(selected == .full ? "Deselects this group’s items. Other selected items stay selected."
                                   : "Selects every item shown in this group. Other selected items stay selected.")
                .optionTooltip(selected == .full ? "Deselect Group" : "Select Group",
                               detail: "Applies to the items shown in this group. Other selected items stay selected; Command-click, Shift-click and the tiles' checks work as before.")

                Text(section.title)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip(section.fullTitle, detail: details)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(section.spokenTitle)
                    .accessibilityValue(spokenDetails(selected: selected, collapsed: collapsed))
                Spacer(minLength: 4)
                Text(details)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            if let place = section.placeSubtitle {
                // Lined up with the title text: past the 16 pt chevron and 20 pt checkbox and their 4 pt gaps.
                Text(place)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip(section.fullTitle, detail: details)
                    .accessibilityHidden(true)
                    .padding(.leading, 44)
            }
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .onChange(of: workspace.selection) { _, current in
            // Keyboard navigation can move the current item into a collapsed group; open it so the current item
            // stays visible.
            guard let current, collapse.contains(section.id), section.urls.contains(current) else { return }
            collapse.expand(section.id)
        }
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: section.title)
            LuttyNativeMenu.addItem(to: menu, title: selected == .full ? "Deselect Group" : "Select Group") {
                workspace.toggleMediaSectionSelection(section.urls)
            }
            LuttyNativeMenu.addItem(to: menu, title: collapsed ? "Expand Group" : "Collapse Group") {
                collapse.toggle(section.id)
            }
            return menu
        }
    }

    private func checkboxSymbol(_ coverage: MediaSectionCoverage) -> String {
        switch coverage {
        case .empty: "square"
        case .partial: "minus.square.fill"
        case .full: "checkmark.square.fill"
        }
    }

    private func selectionValue(_ coverage: MediaSectionCoverage) -> String {
        switch coverage {
        case .empty: "None selected"
        case .partial(let count): "\(count) of \(section.urls.count) selected"
        case .full: section.urls.count == 1 ? "Selected" : "All \(section.urls.count) selected"
        }
    }

    private func spokenDetails(selected: MediaSectionCoverage, collapsed: Bool) -> String {
        var parts = [section.countText]
        if let duration = section.spokenDuration { parts.append(duration) }
        if case .partial(let count) = selected { parts.append("\(count) selected") }
        if selected == .full { parts.append("all selected") }
        if unreadable > 0 { parts.append("\(unreadable) without readable info") }
        if collapsed { parts.append("collapsed") }
        return parts.joined(separator: ", ")
    }
}

/// A compact duration on a video tile, for a known positive duration. Text such as `0:37`, `13:40` or
/// `1:02:03`; VoiceOver reads the tile's own value instead.
enum MediaDurationBadgeText {
    static func text(_ metadata: MediaMetadata?) -> String? {
        guard let seconds = metadata?.duration, seconds.isFinite, seconds > 0,
              let whole = Int(exactly: max(1, seconds.rounded())) else { return nil }
        let hours = whole / 3600, minutes = whole / 60 % 60, secs = whole % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// Spoken form for VoiceOver, such as "13 minutes 40 seconds".
    static func spoken(_ metadata: MediaMetadata?) -> String? {
        guard let seconds = metadata?.duration, seconds.isFinite, seconds > 0,
              let whole = Int(exactly: max(1, seconds.rounded())) else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = whole >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        return formatter.string(from: TimeInterval(whole))
    }
}

/// The duration badge drawn over a video tile's picture. It observes the catalog itself, so a badge arriving
/// redraws only the badge, and its task asks the catalog for the duration while the tile is on screen.
struct MediaDurationBadge: View {
    @ObservedObject var catalog: MediaCatalog
    let url: URL
    var fontSize: CGFloat = 10
    var inset: CGFloat = 3

    var body: some View {
        // One container keeps a single task while the badge text arrives.
        ZStack {
            if let text = MediaDurationBadgeText.text(catalog.metadata(for: url)) {
                Text(text)
                    .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    .padding(inset)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            if GradeEngine.isVideo(url) { await catalog.trackBadge(url) }
        }
    }
}

/// Facts for a media tile's tooltip: capture time, duration, size, camera and saved place name, from catalog entries
/// already read. Never the file name, which the tooltip already shows, and never coordinates.
enum MediaTileFacts {
    static func line(_ metadata: MediaMetadata?, placeName: String? = nil,
                     cameraClocks: CameraClocks = CameraClocks(),
                     currentZone: TimeZone = .current) -> String? {
        guard let metadata else { return nil }
        var parts: [String] = []
        if let date = cameraClocks.correctedCaptureDate(for: metadata) {
            let zone = metadata.utcOffsetSeconds.flatMap { TimeZone(secondsFromGMT: $0) } ?? currentZone
            parts.append(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)))
        }
        if let text = MediaDurationBadgeText.text(metadata) { parts.append(text) }
        if let size = metadata.pixelSize { parts.append("\(size.width) × \(size.height)") }
        if let bytes = metadata.fileSize, bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        if let camera = MediaInfoFormatting.cameraText(make: metadata.make, model: metadata.model) { parts.append(camera) }
        if let place = placeName?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty { parts.append(place) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func momentLine(_ interest: ClipInterest?, duration: Double? = nil) -> String? {
        guard let interest, interest.momentCount > 0 else { return nil }
        var parts: [String] = [interest.momentCount == 1 ? "1 moment" : "\(interest.momentCount) moments"]
        if !interest.reasons.isEmpty {
            parts.append(interest.reasons.prefix(3).map(\.rawValue).joined(separator: ", "))
        }
        if interest.interestingSeconds > 0 {
            let formatted = formatClock(interest.interestingSeconds)
            if let duration, duration.isFinite, duration > 0 {
                parts.append("\(formatted) of \(formatClock(duration))")
            } else {
                parts.append(formatted)
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func formatClock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        let hours = whole / 3600
        let minutes = whole / 60 % 60
        let secs = whole % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

/// Adds the catalog facts line to a tile's tooltip and the spoken duration to its VoiceOver value. As a modifier
/// with its own observation, new catalog entries redraw these without re-evaluating the tile. The tile sets no
/// accessibility value of its own; pass it as `value`.
struct MediaFactsTooltip: ViewModifier {
    @ObservedObject var catalog: MediaCatalog
    /// Saved place names only; a tooltip never starts a lookup.
    @ObservedObject var placeNames: PlaceNameStore
    var moments: MomentsController? = nil
    var committedMoments: ClipMoments = ClipMoments()
    let url: URL
    let title: String
    let detail: String
    var value = ""

    func body(content: Content) -> some View {
        let metadata = catalog.metadata(for: url)
        let placeName = placeNames.savedName(for: metadata)
        let facts = MediaTileFacts.line(metadata, placeName: placeName, cameraClocks: catalog.cameraClocks)
        let momentSummary = GradeEngine.isVideo(url)
            ? MediaTileFacts.momentLine(moments?.interest(for: url, committed: committedMoments),
                                        duration: metadata?.duration)
            : nil
        let duration = GradeEngine.isVideo(url) ? MediaDurationBadgeText.spoken(metadata) : nil
        content
            .accessibilityValue([value.isEmpty ? nil : value, duration].compactMap { $0 }.joined(separator: ", "))
            .optionTooltip(title, detail: [detail.isEmpty ? nil : detail, facts, momentSummary].compactMap { $0 }.joined(separator: "\n"))
    }
}

/// Reading progress and read failures for the catalog-backed sorts, groups and filters. Sorting and grouping
/// never hide items: files without readable info sort last and fall into the Undated or Unknown group. An active
/// filter does hide them, because an unknown value never matches; the wording says so.
struct MediaCatalogStatus: View {
    @ObservedObject var catalog: MediaCatalog
    /// The files the status describes. While filtering, pass the files before the metadata filter so hidden
    /// unreadable files are still counted.
    let files: [URL]
    var filtering = false

    var body: some View {
        let unreadable = files.reduce(0) { $0 + (catalog.unreadable.contains($1) ? 1 : 0) }
        if case .reading(let done, let total) = catalog.phase {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Reading capture info… \(done) of \(total)").foregroundStyle(LuttyTheme.secondary)
            }
            .font(LuttyTheme.secondaryFont)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(filtering
                ? "Reading capture info, \(done) of \(total) files. Matching items appear as info arrives."
                : "Reading capture info, \(done) of \(total) files. The order updates as info arrives.")
        } else if unreadable > 0 {
            Label(filtering
                  ? (unreadable == 1 ? "Couldn’t read info for 1 item. Filters hide it."
                     : "Couldn’t read info for \(unreadable) items. Filters hide them.")
                  : (unreadable == 1 ? "Couldn’t read info for 1 item. It is listed last."
                     : "Couldn’t read info for \(unreadable) items. They are listed last."),
                  systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .optionTooltip("Some files have no readable capture info",
                               detail: filtering
                               ? "A filter matches only known values, so these files are hidden until the filters are cleared. Info is read again when the folder is reopened or files are added."
                               : "They stay in the list, sorted after the others and grouped as Undated or Unknown. Info is read again when the folder is reopened or files are added.")
        }
    }
}

/// Shared Sort picker with direction toggle (`Newest First`, `↑`/`↓`) and `"(needs analysis)"` annotations (`UX-095`, `UX-210`, `UX-282`).
struct MediaSortPicker: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var cull: CullController
    @ObservedObject private var moments: MomentsController
    @ObservedObject private var catalog: MediaCatalog
    var showsTitle = true

    init(workspace: Workspace, showsTitle: Bool = true) {
        self.workspace = workspace
        _cull = ObservedObject(wrappedValue: workspace.cull)
        _moments = ObservedObject(wrappedValue: workspace.moments)
        _catalog = ObservedObject(wrappedValue: workspace.mediaCatalog)
        self.showsTitle = showsTitle
    }

    var body: some View {
        let direction = catalog.sortDirection(for: workspace.mediaSort)
        let arrow = direction == .ascending ? "↑" : "↓"
        let buttonTitle = "\(workspace.mediaSort.rawValue) \(arrow)"
        let hasCull = !cull.analyses.isEmpty
        let hasMoments = !moments.analyzed.isEmpty
        let directionLabel: String = workspace.mediaSort.isDateSort
            ? "Newest First"
            : (workspace.mediaSort == .name ? "Reverse Order (Z–A)" : "Highest First")
        let directionChecked = direction == .descending

        let menu = LuttyTitleMenu(
            buttonTitle,
            fillsWidth: showsTitle,
            detail: "Order files in the catalogue and Media Tray. Toggle direction in the menu.",
            accessibilityLabel: "Sort"
        ) {
            ForEach(MediaSort.allCases.filter {
                workspace.mediaSort == $0 || ($0 != .relevance && ($0 != .stars || workspace.hasCameraStars))
            }, id: \.self) { choice in
                let label = choice.displayTitle(hasCullAnalyses: hasCull, hasMomentAnalyses: hasMoments)
                Button {
                    workspace.mediaSort = choice
                    workspace.recordExplicitFolderOrder()
                } label: {
                    if workspace.mediaSort == choice {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
            Divider()
            Button {
                workspace.toggleMediaSortDirection()
            } label: {
                if directionChecked {
                    Label(directionLabel, systemImage: "checkmark")
                } else {
                    Text(directionLabel)
                }
            }
        }
        .accessibilityValue("\(workspace.mediaSort.rawValue), \(direction == .ascending ? "ascending" : "descending")")

        if showsTitle {
            LuttyFormRow("Sort", field: true) { menu }
        } else {
            menu
        }
    }
}

/// Shared Group by picker (`UX-092`, `UX-282`) with `Stacks (needs analysis)` annotation until Cull groups exist.
struct MediaGroupPicker: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var cull: CullController
    var showsTitle = true

    init(workspace: Workspace, showsTitle: Bool = true) {
        self.workspace = workspace
        _cull = ObservedObject(wrappedValue: workspace.cull)
        self.showsTitle = showsTitle
    }

    var body: some View {
        let hasCull = !cull.analyses.isEmpty || !cull.groups.isEmpty
        let choices = MediaGroup.allCases.map { choice in
            let label = (choice == .stacks && !hasCull) ? "Stacks (needs analysis)" : choice.rawValue
            return LuttyChoice(choice, label)
        }
        LuttyPicker(
            "Group by",
            selection: Binding(
                get: { workspace.mediaGroup },
                set: {
                    workspace.mediaGroup = $0
                    workspace.recordExplicitFolderOrder()
                }
            ),
            choices: choices,
            showsTitle: showsTitle,
            isActive: workspace.mediaGroup != .none
        )
        .optionTooltip("Group by", detail: "Organise files into collapsible sections by day, event, place, camera, orientation or burst stacks.")
    }
}

/// Compatibility alias forwarding to `LuttyPicker(..., isActive:)` for any external call sites (`Plan 100 A2-23`).
struct MediaHighlightedPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    let isActive: Bool
    var showsTitle: Bool = true
    var accessibilityTitle: String? = nil

    var body: some View {
        LuttyPicker(
            title,
            selection: $selection,
            choices: choices,
            showsTitle: showsTitle,
            accessibilityTitle: accessibilityTitle,
            isActive: isActive
        )
    }
}

/// The Media inspector's orientation, length and metadata filters (`UX-036`, `UX-095`).
struct MediaFilterControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var cull: CullController
    @ObservedObject private var moments: MomentsController

    init(workspace: Workspace) {
        self.workspace = workspace
        _cull = ObservedObject(wrappedValue: workspace.cull)
        _moments = ObservedObject(wrappedValue: workspace.moments)
    }

    private var hasStills: Bool {
        workspace.pictures.contains { !GradeEngine.isVideo($0) }
    }

    var body: some View {
        let hasCull = !cull.analyses.isEmpty
        let hasMoments = !moments.analyzed.isEmpty
        let stillsPresent = hasStills

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker(
                "Orientation",
                selection: $workspace.mediaFilter.orientation,
                choices: MediaOrientationFilter.allCases.map { .init($0, $0.rawValue) },
                isActive: workspace.mediaFilter.orientation != .any
            )
            .optionTooltip("Orientation", detail: "Show only files of this shape.")

            LuttyPicker(
                "Length",
                selection: $workspace.mediaFilter.length,
                choices: MediaLengthFilter.allCases.map { .init($0, $0.rawValue) },
                isActive: workspace.mediaFilter.length != .any
            )
            .optionTooltip("Length", detail: "Each band includes its lower edge and stops just before its upper edge. Stills and files without a known duration don’t match.")

            LuttyPicker(
                "Issue",
                selection: $workspace.mediaFilter.flag,
                choices: MediaFlagFilter.allCases.map { choice in
                    let label = (choice == .accidental && !hasCull) ? "Accidental (needs analysis)" : choice.rawValue
                    return .init(choice, label)
                },
                isActive: workspace.mediaFilter.flag != .any
            )
            .optionTooltip("Issue", detail: "Filter to sub-second clips, version duplicates, or blurry/utility shots.")

            LuttyPicker(
                "Moments",
                selection: $workspace.mediaFilter.moments,
                choices: MediaMomentsFilter.allCases.map { choice in
                    let needsAnalysis = !hasMoments && (choice == .hasMoments || choice == .noMoments)
                    return .init(choice, needsAnalysis ? "\(choice.rawValue) (needs analysis)" : choice.rawValue)
                },
                isActive: workspace.mediaFilter.moments != .any
            )
            .optionTooltip("Moments", detail: "Filter videos by whether moments were found or analysis has run.")

            if workspace.hasCameraStars || workspace.mediaFilter.minStars > 0 {
                LuttyPicker(
                    "Stars",
                    selection: $workspace.mediaFilter.minStars,
                    choices: (0...5).map { .init($0, MediaFilterState.starsTitle($0)) },
                    isActive: workspace.mediaFilter.minStars > 0
                )
                .optionTooltip("Stars", detail: "Show only pictures with this many stars or more. One to four come from the camera.")
            }

            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                LuttyChip(
                    "Has Audio",
                    detail: "Show only videos with an audio track.",
                    isSelected: workspace.mediaFilter.hasAudio
                ) {
                    workspace.mediaFilter.hasAudio.toggle()
                }
                LuttyChip(
                    "HDR",
                    detail: "Show only HDR media.",
                    isSelected: workspace.mediaFilter.hdr
                ) {
                    workspace.mediaFilter.hdr.toggle()
                }
                LuttyChip(
                    "Has Location",
                    detail: "Show only files with saved location coordinates.",
                    isSelected: workspace.mediaFilter.hasLocation
                ) {
                    workspace.mediaFilter.hasLocation.toggle()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Media filters")

            if stillsPresent {
                LuttyRowNote(
                    "Length, Moments and Has Audio match videos only — stills are hidden while set.",
                    font: LuttyTheme.captionFont
                )
            }
        }
    }
}

/// Shown in place of the grid when filters hide every folder item (`UX-092`, `UX-095`, `UX-036`).
/// Displays live progress while reading capture info, or the active filter recipe with a one-click `Clear Filters` button.
struct MediaFilterEmptyStatus: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var catalog: MediaCatalog
    @ObservedObject var cull: CullController
    var flagFilter: MediaFlagFilter = .any

    var body: some View {
        if flagFilter == .accidental && cull.progress.running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Analysing for accidental/blurry clips…")
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .font(LuttyTheme.secondaryFont)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Analysing for accidental or blurry clips. Matching items appear as analysis finishes.")
        } else if case .reading(let done, let total) = catalog.phase, total > 0 {
            let percent = Int((Double(done) / Double(total) * 100).rounded())
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Reading capture info \(percent)% — matches appear as it finishes")
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(LuttyTheme.secondaryFont)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Reading capture info \(percent) percent. Matches appear as it finishes.")
        } else {
            let recipe = workspace.activeMediaFilterRecipe
            let summary = recipe.isEmpty
                ? emptyPile
                : "0 shown · \(recipe.joined(separator: " · "))"
            LuttyEmptyState(summary, systemImage: "line.3.horizontal.decrease.circle") {
                if workspace.activeFiltersIncludeCull {
                    LuttyIconButton(
                        title: "Clear Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        detail: "Show every file in the library. The selection does not change.",
                        showsTitle: true,
                        action: workspace.clearAllMediaFilters
                    )
                } else if workspace.cullActive, cull.filter != .all {
                    LuttyIconButton(title: "Show All", systemImage: "square.grid.2x2",
                                    detail: "Every picture, whatever you decided.", shortcut: .cullAll, showsTitle: true) {
                        cull.filter = .all
                    }
                }
            }
            .accessibilityLabel(summary)
        }
    }

    /// Why a pile is empty, which is good news for To Review.
    private var emptyPile: String {
        guard workspace.cullActive else { return "0 shown" }
        return switch cull.filter {
        case .unreviewed: "Nothing left to review."
        case .picks: "No five-star pictures yet. \(ShortcutAction.markPick.pressed("keep the ones you like"))"
        default: "0 shown"
        }
    }
}
