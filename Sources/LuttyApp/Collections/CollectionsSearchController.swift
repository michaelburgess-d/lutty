import AppKit
import CoreMedia
import Foundation
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttySemantic

/// The search in the open collection. Never saved or logged.
enum CollectionSearchPhase: Equatable {
    case idle
    case searching(query: String, status: String? = nil)
    case results(query: String, result: CollectionSearchResult)
    case failed(query: String, message: String)

    var query: String? {
        switch self {
        case .idle: nil
        case .searching(let query, _), .results(let query, _), .failed(let query, _): query
        }
    }
}

/// What a search read from each source. A change to any of it makes the results out of date.
struct CollectionSearchSourceKey: Equatable {
    let id: UUID
    let path: String
    let revision: CollectionRevision
    let credit: FrameCredit?
}

struct CollectionSearchMatchItem: Identifiable, Equatable {
    /// Its place in the results.
    let id: Int
    let match: CollectionSearchResult.Match
    let source: CollectionSource
    /// Seconds between the pictures the search looked at.
    let pictureInterval: Double?
}

struct CollectionSearchGroup: Identifiable, Equatable {
    let source: CollectionSource
    /// The folder's name, when two files have the same name.
    let disambiguator: String?
    let items: [CollectionSearchMatchItem]

    var id: UUID { source.id }
}

/// What a search looked at and what it had to leave out, in the search's own words.
struct CollectionSearchCoverageSummary: Equatable {
    struct FileDetail: Identifiable, Equatable {
        let id: String
        let name: String
        let disambiguator: String?
        let kind: CollectionSource.Kind
        let statusText: String
        let hasGap: Bool
    }

    let searchedAnything: Bool
    let searchedLine: String
    let gapItems: [String]
    let fileDetails: [FileDetail]

    init(result: CollectionSearchResult, collection: MediaCollection) {
        let sources = Dictionary(collection.sources.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let repeated = Self.repeatedNames(collection)
        // A reason that holds for every file, such as no search model, is said once.
        let shared = result.coverage.count < 2 ? [] : result.coverage[0].problems.filter { problem in
            result.coverage.allSatisfy { $0.problems.contains(problem) }
        }
        var subtitled = 0, texted = 0, pictured = 0, partly = 0
        fileDetails = result.coverage.map { row in
            let kind = sources[row.file]?.kind ?? .film
            let hasText = row.textInterval != nil
            let hasPictures = row.pictureInterval != nil
            if !row.tracks.isEmpty { subtitled += 1 }
            if hasText { texted += 1 }
            if hasPictures { pictured += 1 }
            let own = row.problems.filter { !shared.contains($0) }
            if !own.isEmpty { partly += 1 }
            var parts = row.tracks
            if let interval = row.textInterval {
                parts.append(interval > 0 ? "On-screen text every \(Self.seconds(interval))" : "On-screen text")
            }
            if let interval = row.pictureInterval {
                parts.append(interval > 0 ? "Pictures every \(Self.seconds(interval))" : "Picture")
            }
            let searched = parts.isEmpty ? [] : ["Searched: \(parts.joined(separator: ", "))."]
            return FileDetail(id: row.file, name: row.source,
                              disambiguator: repeated.contains(row.source) ? Self.folderName(row.file) : nil, kind: kind,
                              statusText: (searched + (own.isEmpty && parts.isEmpty ? row.problems : own)).joined(separator: " "),
                              hasGap: !row.problems.isEmpty)
        }
        var clauses: [String] = []
        if subtitled > 0 {
            clauses.append("subtitles in \(subtitled == 1 ? "1 film" : "\(subtitled) films")")
        }
        if texted > 0 {
            clauses.append("on-screen text in \(texted == 1 ? "1 file" : "\(texted) files")")
        }
        if pictured > 0 {
            clauses.append("pictures in \(pictured == 1 ? "1 file" : "\(pictured) files")")
        }
        searchedAnything = !clauses.isEmpty
        searchedLine = switch clauses.count {
        case 0: "Nothing in this collection could be searched."
        case 1: "Searched \(clauses[0])."
        case 2: "Searched \(clauses[0]) and \(clauses[1])."
        default: "Searched \(clauses.dropLast().joined(separator: ", ")) and \(clauses[clauses.count - 1])."
        }
        gapItems = shared + (partly == 0 ? [] : [
            partly == 1 ? "1 file could not be fully searched." : "\(partly) files could not be fully searched.",
        ])
    }

    static func repeatedNames(_ collection: MediaCollection) -> Set<String> {
        Set(Dictionary(grouping: collection.sources, by: \.name).filter { $0.value.count > 1 }.keys)
    }

    static func folderName(_ path: String) -> String {
        URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
    }

    private static func seconds(_ interval: Double) -> String {
        "\(interval.formatted(.number.precision(.fractionLength(0...1)))) s"
    }
}

/// Keeps a few films' frame times, so several thumbnails from one film read them once.
actor CollectionSearchTimelineCache {
    private var timelines: [String: (revision: CollectionRevision, timeline: VideoFrameTimeline)] = [:]

    /// The frame Add would choose, or an error where Add would refuse.
    func frame(of source: CollectionSource, at seconds: Double) async throws -> CollectionFrame {
        let timeline: VideoFrameTimeline
        if let cached = timelines[source.path], cached.revision == source.revision {
            timeline = cached.timeline
        } else {
            timeline = try await VideoFrameTimeline.load(from: source.url)
            if timelines.count >= 6 { timelines = [:] }
            timelines[source.path] = (source.revision, timeline)
        }
        let duration = await timeline.duration
        guard (0..<duration).contains(seconds),
              let time = try await timeline.nearestFrame(to: seconds, within: 0..<duration, excluding: []) else {
            throw LuttyError.message("\(source.name) has no frame at \(FrameSearch.timecode(max(0, seconds))).")
        }
        return CollectionFrame(value: time.value, timescale: time.timescale)
    }

    func reset() {
        timelines = [:]
    }
}

@MainActor
extension CollectionsController {
    private static let maxConcurrentSearchThumbTasks = 3

    var canSearch: Bool {
        activeCollection.map { !$0.sources.isEmpty } ?? false
    }

    /// Whether results, or the search for them, are showing in place of the grid.
    var isSearchActive: Bool { searchPhase != .idle }

    var hasPictureSearchModel: Bool { searchModel != nil }

    private var searchModel: SemanticModel? {
        if !hasResolvedSearchModel {
            hasResolvedSearchModel = true
            cachedSearchModel = SemanticModel.fromEnvironment()
        }
        return cachedSearchModel
    }

    func focusSearchField() {
        guard canSearch else { return }
        setViewMode(.grid)
        wantsSearchFocus = true
    }

    func updateSearchQuery(_ raw: String) {
        searchQuery = raw
        if raw.isEmpty, isSearchActive { clearSearch() }
    }

    /// Searches on Return only. Each search can read whole films.
    func submitSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return clearSearch() }
        if case .searching(query: query, _) = searchPhase { return }
        runSearch(for: query)
    }

    func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchQuery = ""
        searchPhase = .idle
        forgetSearchResults()
        let timelines = searchTimelineCache
        Task { await timelines.reset() }
    }

    /// Clears the search and gives the keys back to the grid.
    func closeSearch() {
        clearSearch()
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// Stops looking and keeps what was found, or closes the search when nothing was.
    func stopSearch() {
        guard case .searching(let query, _) = searchPhase, let found = searchSoFar else { return closeSearch() }
        searchGeneration &+= 1
        searchTask?.cancel()
        searchSoFar = nil
        addingSearchMatchIDs = []
        searchPhase = .results(query: query, result: found)
        if let collection = activeCollection { announce(found, in: collection) }
    }

    private func forgetSearchResults() {
        searchSoFar = nil
        searchGeneration &+= 1
        searchedSourceKeys = []
        addingSearchMatchIDs = []
        visibleSearchItems = [:]
        cancelSearchThumbnails()
        failedSearchThumbKeys = []
    }

    /// Searches again when the collection's files changed, so results never outlive them.
    func handleCollectionChangedForSearch() {
        guard let query = searchPhase.query else { return }
        if Self.searchSourceKeys(activeCollection) != searchedSourceKeys {
            runSearch(for: query)
        } else {
            scheduleVisibleSearchThumbnails()
        }
    }

    private func runSearch(for query: String) {
        guard let collection = activeCollection, !collection.sources.isEmpty else { return clearSearch() }
        let previous = searchTask
        previous?.cancel()
        forgetSearchResults()
        // Clearing, searching again and changing collection or project all move this on.
        let generation = searchGeneration
        let model = searchModel
        searchedSourceKeys = Self.searchSourceKeys(collection)
        searchPhase = .searching(query: query)
        let report: @Sendable (CollectionSearch.Progress) -> Void = { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                guard self.searchGeneration == generation,
                      case .searching(let activeQuery, _) = self.searchPhase else { return }
                switch update {
                case .subtitles(let result): self.searchSoFar = result
                case .readingText(let current, let total):
                    let files = total == 1 ? "1 file" : "\(total) files"
                    self.searchPhase = .searching(
                        query: activeQuery,
                        status: "Reading on-screen text · \(current) of \(files)"
                    )
                }
            }
        }
        searchTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let search = Task.detached(priority: .userInitiated) {
                try await CollectionSearch.find(query, in: collection, model: model, progress: report)
            }
            do {
                let result = try await withTaskCancellationHandler { try await search.value } onCancel: { search.cancel() }
                guard let self, self.searchGeneration == generation else { return }
                self.searchTask = nil
                self.searchSoFar = nil
                self.searchPhase = .results(query: query, result: result)
                self.announce(result, in: collection)
            } catch {
                guard let self, self.searchGeneration == generation else { return }
                self.searchTask = nil
                let reason = FailureText.plainReason(for: error)
                self.searchPhase = .failed(query: query, message: reason)
                luttyAnnounce(reason, group: "collections.search")
            }
        }
    }

    private func announce(_ result: CollectionSearchResult, in collection: MediaCollection) {
        let count = result.matches.count, files = Set(result.matches.map(\.file)).count
        let text = if !CollectionSearchCoverageSummary(result: result, collection: collection).searchedAnything {
            "Nothing could be searched in \(collection.name)."
        } else if count == 0 {
            "Nothing found."
        } else {
            "\(count) \(count == 1 ? "match" : "matches") in \(files) \(files == 1 ? "file" : "files")."
        }
        luttyAnnounce(text, group: "collections.search")
    }

    private static func searchSourceKeys(_ collection: MediaCollection?) -> [CollectionSearchSourceKey] {
        (collection?.sources ?? []).map { .init(id: $0.id, path: $0.path, revision: $0.revision, credit: $0.credit) }
    }

    // MARK: - Results

    /// Matches by file, in the collection's order.
    func searchGroups(for result: CollectionSearchResult, in collection: MediaCollection) -> [CollectionSearchGroup] {
        let matches = Dictionary(grouping: result.matches.enumerated(), by: \.element.file)
        let intervals = Dictionary(result.coverage.map { ($0.file, $0.pictureInterval) }, uniquingKeysWith: { first, _ in first })
        let repeated = CollectionSearchCoverageSummary.repeatedNames(collection)
        return collection.sources.compactMap { source in
            guard let found = matches[source.path] else { return nil }
            return CollectionSearchGroup(
                source: source,
                disambiguator: repeated.contains(source.name) ? CollectionSearchCoverageSummary.folderName(source.path) : nil,
                items: found.map {
                    .init(id: $0.offset, match: $0.element, source: source, pictureInterval: intervals[source.path] ?? nil)
                })
        }
    }

    /// The picture already in the collection from this moment, by the search's own rule. It stays right after Add and Undo.
    func existingPlacement(for item: CollectionSearchMatchItem, in collection: MediaCollection) -> CollectionPlacement? {
        let placements = collection.placements.filter { $0.sourceID == item.source.id }
        guard let seconds = item.match.seconds else { return placements.first }
        // The nearest frame can start a little before the words do.
        let slack = 0.05
        let from: Double, to: Double
        switch item.match.evidence {
        case .dialogue, .text:
            from = item.match.start ?? seconds
            to = max(from, item.match.end ?? seconds)
        case .picture:
            let half = (item.pictureInterval ?? 0) / 2
            (from, to) = (seconds - half, seconds + half)
        }
        func distance(_ placement: CollectionPlacement) -> Double { abs((placement.frame?.seconds ?? 0) - seconds) }
        return placements
            .filter { $0.frame.map { (from - slack...to + slack).contains($0.seconds) } ?? false }
            .min { distance($0) < distance($1) }
    }

    func showPlacementFromSearch(_ placementID: UUID) {
        closeSearch()
        click(placementID)
        if let index = activePlacements.firstIndex(where: { $0.id == placementID }) {
            luttyAnnounce("Selected picture \(index + 1) of \(activePlacements.count)")
        }
    }

    /// Adds the film's frame at the match, from the original film, as `collection add --at` does. A photo that
    /// matches is in the collection already.
    func addSearchMatch(_ item: CollectionSearchMatchItem) {
        guard let collection = activeCollection, let seconds = item.match.seconds,
              existingPlacement(for: item, in: collection) == nil,
              addingSearchMatchIDs.insert(item.id).inserted else { return }
        commitPendingGesture()
        let file = item.source.url
        let previous = addTask
        let project = projectGeneration, generation = searchGeneration
        addTask = Task { [weak self] in
            await previous?.value
            var additions: [CollectionAddition] = []
            var failures: [String] = []
            do {
                additions = try await Task.detached(priority: .userInitiated) {
                    try await CollectionIntake.frames(file, at: [seconds])
                }.value
            } catch {
                failures = [FailureText.plainReason(for: error)]
            }
            guard !Task.isCancelled, let self, self.projectGeneration == project else { return }
            if self.searchGeneration == generation { self.addingSearchMatchIDs.remove(item.id) }
            self.finishAdd(additions, to: collection.id, targetName: collection.name,
                           skippedFilms: 0, hadFilmSettingsKept: false, failures: failures)
        }
    }

    // MARK: - Thumbnails

    /// What a result's thumbnail shows: a photo as it is in the collection, or the film at the match, as Add would add
    /// it. A film's frame is only named by the match's time here; its exact time is found when it is drawn.
    private func searchPicture(for item: CollectionSearchMatchItem, in collection: MediaCollection) -> CollectionPlacement? {
        guard let seconds = item.match.seconds else { return existingPlacement(for: item, in: collection) }
        return CollectionPlacement(id: item.source.id, sourceID: item.source.id,
                                   frame: CollectionFrame(value: Int64((seconds * 1000).rounded()), timescale: 1000))
    }

    func searchThumbnail(for item: CollectionSearchMatchItem,
                         in collection: MediaCollection) -> (image: CGImage?, isLoading: Bool) {
        guard let picture = searchPicture(for: item, in: collection), let key = thumbKey(for: picture, in: collection) else {
            return (nil, false)
        }
        return (thumbCache[key], searchThumbTasks[key] != nil)
    }

    func searchItemAppeared(_ item: CollectionSearchMatchItem) {
        visibleSearchItems[item.id] = item
        scheduleVisibleSearchThumbnails()
    }

    func searchItemDisappeared(_ id: Int) {
        visibleSearchItems[id] = nil
    }

    func cancelSearchThumbnails() {
        for task in searchThumbTasks.values { task.cancel() }
        searchThumbTasks = [:]
    }

    func scheduleVisibleSearchThumbnails() {
        guard workspace?.collectionsActive == true, isSearchActive, let collection = activeCollection else { return }
        for item in visibleSearchItems.values.sorted(by: { $0.id < $1.id }) {
            guard searchThumbTasks.count < Self.maxConcurrentSearchThumbTasks else { break }
            guard (sourceStates[item.source.id] ?? .ready) == .ready,
                  let picture = searchPicture(for: item, in: collection),
                  let key = thumbKey(for: picture, in: collection),
                  thumbCache[key] == nil, searchThumbTasks[key] == nil, !failedSearchThumbKeys.contains(key) else { continue }
            drawSearchThumbnail(picture, at: item.match.seconds, of: item.source, key: key, in: collection)
        }
    }

    private func drawSearchThumbnail(_ picture: CollectionPlacement, at seconds: Double?, of source: CollectionSource,
                                     key: ThumbKey, in collection: MediaCollection) {
        let currentRenderer = renderer, timelines = searchTimelineCache
        searchThumbTasks[key] = Task { [weak self] in
            var image: CGImage?
            do {
                var exact = picture
                if let seconds { exact.frame = try await timelines.frame(of: source, at: seconds) }
                image = try await currentRenderer.thumbnail(exact, in: collection, longEdge: 480)
            } catch {}
            guard !Task.isCancelled, let self else { return }
            self.searchThumbTasks[key] = nil
            if let image {
                self.storeThumb(image, for: key)
            } else {
                self.failedSearchThumbKeys.insert(key)
            }
            self.thumbRevision &+= 1
            self.scheduleVisibleSearchThumbnails()
        }
    }
}
