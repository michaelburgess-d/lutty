import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttySemantic

/// Transient search state for the open collection. Never persisted or logged.
enum CollectionSearchPhase: Equatable {
    case idle
    case searching(query: String)
    case results(query: String, result: CollectionSearchResult)
    case failed(query: String, message: String)
}

/// Snapshot of a source's searchable identity so source changes invalidate stale results.
struct CollectionSearchSourceKey: Equatable {
    let id: UUID
    let path: String
    let revision: CollectionRevision
    let credit: FrameCredit?
}

/// Cache key for search result thumbnails on `@MainActor`.
@MainActor
struct CollectionSearchThumbKey: Hashable {
    let sourceID: UUID
    let path: String
    let revision: CollectionRevision
    let frameMillis: Int64?
    let showsEdits: Bool
    let sourceLook: CollectionsController.LookKey?
    let collectionLook: CollectionsController.LookKey?
    let editsRevision: Int
}

/// One search match enriched with its collection source metadata for presentation and actions.
struct CollectionSearchMatchItem: Identifiable, Equatable {
    let id: String
    let match: CollectionSearchResult.Match
    let sourceID: UUID?
    let sourceKind: CollectionSource.Kind
    let coverage: CollectionSearchResult.Coverage?
}

/// Search matches grouped by film or photo in the collection's source order.
struct CollectionSearchGroup: Identifiable, Equatable {
    let id: String
    let sourceID: UUID?
    let sourceName: String
    let disambiguator: String?
    let kind: CollectionSource.Kind
    let items: [CollectionSearchMatchItem]
    let coverage: CollectionSearchResult.Coverage?
}

/// Plain-English summary of what `CollectionSearch.find` searched and what it had to leave out.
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
    let hasPictureModelMissing: Bool
    let fileDetails: [FileDetail]

    init(
        result: CollectionSearchResult,
        collection: MediaCollection,
        sourceStates: [UUID: CollectionSourceState]
    ) {
        var nameCounts: [String: Int] = [:]
        for row in result.coverage {
            nameCounts[row.source, default: 0] += 1
        }

        var subtitledFilms = 0
        var pictureSearchedFiles = 0
        var missingFiles: [String] = []
        var changedFiles: [String] = []
        var unavailableFiles: [String] = []
        var noSubtitleFilms: [String] = []
        var unreadableStreamFilms: [String] = []
        var unreadableSubtitleFiles: [String] = []
        var noPictureModelCount = 0
        var otherPictureFailureCount = 0
        var details: [FileDetail] = []

        for row in result.coverage {
            let source = collection.sources.first { $0.path == row.file }
            let kind: CollectionSource.Kind = source?.kind
                ?? ((row.tracks.isEmpty && !row.problems.contains("No subtitles.") && row.pictureInterval == nil) ? .photo : .film)
            let disambiguator: String? = (nameCounts[row.source] ?? 0) > 1
                ? URL(fileURLWithPath: row.file).deletingLastPathComponent().lastPathComponent
                : nil

            let isUnavailable = row.problems.contains("The file is missing or changed.")
            if isUnavailable {
                let state = source.flatMap { sourceStates[$0.id] }
                let status: String
                switch state {
                case .missing:
                    missingFiles.append(row.source)
                    status = "File is missing"
                case .changed:
                    changedFiles.append(row.source)
                    status = "File changed on disk"
                default:
                    unavailableFiles.append(row.source)
                    status = "File is missing or changed"
                }
                details.append(FileDetail(
                    id: row.file,
                    name: row.source,
                    disambiguator: disambiguator,
                    kind: kind,
                    statusText: status,
                    hasGap: true
                ))
                continue
            }

            let hasSubtitlesSearched = !row.tracks.isEmpty
            let hasNoSubtitles = kind == .film && row.tracks.isEmpty && row.problems.contains("No subtitles.")
            let hasNoPictureModel = row.problems.contains {
                $0.localizedCaseInsensitiveContains("no search model is installed")
            }
            let hasUnreadableStreams = row.problems.contains {
                $0.hasPrefix("The film’s own subtitle streams were not searched:")
            }
            let hasPictureProblem = row.problems.contains {
                $0.hasPrefix("Pictures were not searched:") || $0 == "Its pictures could not be read."
            }
            let hasOtherSubtitleError = row.problems.contains { problem in
                problem != "No subtitles."
                    && problem != "The file is missing or changed."
                    && !problem.hasPrefix("Pictures were not searched:")
                    && problem != "Its pictures could not be read."
                    && !problem.hasPrefix("The film’s own subtitle streams were not searched:")
            }
            let hasPicturesSearched = !hasPictureProblem

            if hasSubtitlesSearched { subtitledFilms += 1 }
            if hasNoSubtitles { noSubtitleFilms.append(row.source) }
            if hasUnreadableStreams { unreadableStreamFilms.append(row.source) }
            if hasOtherSubtitleError { unreadableSubtitleFiles.append(row.source) }
            if hasPicturesSearched {
                pictureSearchedFiles += 1
            } else if hasNoPictureModel {
                noPictureModelCount += 1
            } else {
                otherPictureFailureCount += 1
            }

            var statusParts: [String] = []
            if kind == .film {
                if hasSubtitlesSearched {
                    let tracksText = row.tracks.count == 1
                        ? row.tracks[0]
                        : "\(row.tracks.count) subtitle tracks"
                    statusParts.append("Subtitles (\(tracksText))")
                } else if hasNoSubtitles {
                    statusParts.append("No subtitles")
                }
                if hasUnreadableStreams {
                    statusParts.append("Embedded subtitles couldn’t be read")
                }
                if hasOtherSubtitleError {
                    statusParts.append("Some subtitles couldn’t be read")
                }
            }
            if hasPicturesSearched {
                if let interval = row.pictureInterval, interval > 0 {
                    statusParts.append("Pictures every \(Self.formatInterval(interval))")
                } else {
                    statusParts.append("Pictures searched")
                }
            } else if hasNoPictureModel {
                statusParts.append("Pictures not searched (no picture model installed)")
            } else {
                statusParts.append("Pictures couldn’t be searched")
            }

            let fileHasGap = hasNoSubtitles || hasUnreadableStreams || hasOtherSubtitleError || !hasPicturesSearched
            details.append(FileDetail(
                id: row.file,
                name: row.source,
                disambiguator: disambiguator,
                kind: kind,
                statusText: statusParts.joined(separator: " · "),
                hasGap: fileHasGap
            ))
        }

        searchedAnything = subtitledFilms > 0 || pictureSearchedFiles > 0
        hasPictureModelMissing = noPictureModelCount > 0

        if subtitledFilms > 0 && pictureSearchedFiles > 0 {
            searchedLine = "Searched subtitles in \(Self.plural(subtitledFilms, "film")) and pictures in \(Self.plural(pictureSearchedFiles, "file"))."
        } else if subtitledFilms > 0 {
            searchedLine = "Searched subtitles in \(Self.plural(subtitledFilms, "film"))."
        } else if pictureSearchedFiles > 0 {
            searchedLine = "Searched pictures in \(Self.plural(pictureSearchedFiles, "file"))."
        } else {
            searchedLine = "Nothing in this collection could be searched."
        }

        var gaps: [String] = []
        if noPictureModelCount > 0 {
            gaps.append("No picture search model is installed")
        } else if otherPictureFailureCount > 0 {
            gaps.append("Pictures couldn’t be searched in \(Self.plural(otherPictureFailureCount, "file"))")
        }
        if !noSubtitleFilms.isEmpty {
            gaps.append(
                noSubtitleFilms.count == 1
                    ? "\(noSubtitleFilms[0]) has no subtitles"
                    : "\(noSubtitleFilms.count) films have no subtitles"
            )
        }
        if !unreadableStreamFilms.isEmpty {
            gaps.append(
                unreadableStreamFilms.count == 1
                    ? "\(unreadableStreamFilms[0])’s embedded subtitles couldn’t be read"
                    : "\(unreadableStreamFilms.count) films’ embedded subtitles couldn’t be read"
            )
        }
        if !unreadableSubtitleFiles.isEmpty {
            gaps.append(
                unreadableSubtitleFiles.count == 1
                    ? "Some subtitles in \(unreadableSubtitleFiles[0]) couldn’t be read"
                    : "Some subtitles in \(unreadableSubtitleFiles.count) films couldn’t be read"
            )
        }
        if !missingFiles.isEmpty {
            gaps.append(
                missingFiles.count == 1
                    ? "\(missingFiles[0]) is missing"
                    : "\(missingFiles.count) files are missing"
            )
        }
        if !changedFiles.isEmpty {
            gaps.append(
                changedFiles.count == 1
                    ? "\(changedFiles[0]) changed on disk"
                    : "\(changedFiles.count) files changed on disk"
            )
        }
        if !unavailableFiles.isEmpty {
            gaps.append(
                unavailableFiles.count == 1
                    ? "\(unavailableFiles[0]) is missing or changed"
                    : "\(unavailableFiles.count) files are missing or changed"
            )
        }
        gapItems = gaps
        fileDetails = details
    }

    private static func plural(_ count: Int, _ singular: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(singular)s"
    }

    private static func formatInterval(_ seconds: Double) -> String {
        let rounded = (seconds * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.05 {
            return "\(Int(rounded.rounded())) s"
        }
        return String(format: "%.1f s", rounded)
    }
}

/// Caches parsed `VideoFrameTimeline` instances per film while browsing search results, so
/// decoding several thumbnails from the same film parses its sample table once.
actor CollectionSearchTimelineCache {
    private var timelines: [String: (revision: CollectionRevision, timeline: VideoFrameTimeline)] = [:]

    func nearestFrame(for source: CollectionSource, at seconds: Double) async throws -> CollectionFrame {
        let timeline: VideoFrameTimeline
        if let cached = timelines[source.path], cached.revision == source.revision {
            timeline = cached.timeline
        } else {
            let loaded = try await VideoFrameTimeline.load(from: source.url)
            if timelines.count >= 6 { timelines = [:] }
            timelines[source.path] = (source.revision, loaded)
            timeline = loaded
        }
        let duration = await timeline.duration
        guard duration > 0 else {
            throw LuttyError.message("\(source.name) has no video frames.")
        }
        let clamped = min(max(0, seconds), max(0, duration - 1e-6))
        let exactTime: CMTime
        if let nearest = try await timeline.nearestFrame(to: clamped, within: 0..<duration, excluding: []) {
            exactTime = nearest
        } else {
            exactTime = try await timeline.steppedTimestamp(from: clamped, by: 0)
        }
        return CollectionFrame(value: exactTime.value, timescale: exactTime.timescale)
    }

    func reset() {
        timelines = [:]
    }
}

/// Search execution, cancellation, invalidation, result grouping, thumbnail loading and add/select
/// actions for `CollectionsController`.
@MainActor
extension CollectionsController {
    private static let searchDebounceNanoseconds: UInt64 = 200_000_000
    private static let searchThumbCacheLimit = 120
    private static let maxConcurrentSearchThumbTasks = 3

    var canSearch: Bool {
        activeCollection.map { !$0.sources.isEmpty } ?? false
    }

    var isSearchActive: Bool {
        searchPhase != .idle || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasPictureSearchModel: Bool {
        resolveSearchModel() != nil
    }

    func focusSearchField() {
        guard canSearch else { return }
        if viewMode == .large {
            setViewMode(.grid)
        }
        searchFocusSerial &+= 1
    }

    func updateSearchQuery(_ raw: String) {
        searchQuery = raw
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return
        }
        runSearch(for: trimmed, immediate: false)
    }

    func submitSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return
        }
        if case .searching(let active) = searchPhase, active == trimmed, !searchTaskIsDebouncing {
            return
        }
        runSearch(for: trimmed, immediate: true)
    }

    func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchTaskIsDebouncing = false
        searchGeneration &+= 1
        searchQuery = ""
        searchPhase = .idle
        searchedCollectionID = nil
        searchedSourceKeys = []
        addingSearchMatchIDs = []
        resolvedAddedPlacementIDs = [:]
        visibleSearchItems = []
        cancelSearchThumbnails()
        searchThumbCache = [:]
        searchThumbOrder = []
        failedSearchThumbKeys = []
        let timelines = searchTimelineCache
        Task { await timelines.reset() }
    }

    func resetSearch() {
        clearSearch()
    }

    /// Keeps search consistent after any collection edit, undo, redo or relink so stale results never remain on screen.
    func handleCollectionChangedForSearch(relinked: Bool) {
        guard isSearchActive else {
            if !searchThumbCache.isEmpty || !searchThumbTasks.isEmpty {
                cancelSearchThumbnails()
                searchThumbCache = [:]
                searchThumbOrder = []
                failedSearchThumbKeys = []
            }
            return
        }
        guard let collection = activeCollection,
              !collection.sources.isEmpty,
              searchedCollectionID == nil || searchedCollectionID == collection.id else {
            clearSearch()
            return
        }
        let currentKeys = Self.searchSourceKeys(for: collection)
        let sourcesChanged = relinked || currentKeys != searchedSourceKeys
        if sourcesChanged || searchTask != nil {
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            cancelSearchThumbnails()
            searchThumbCache = [:]
            searchThumbOrder = []
            failedSearchThumbKeys = []
            resolvedAddedPlacementIDs = [:]
            let timelines = searchTimelineCache
            Task { await timelines.reset() }
            if !trimmed.isEmpty {
                runSearch(for: trimmed, immediate: true)
            } else {
                clearSearch()
            }
            return
        }

        // Same sources: keep results open, drop any recorded IDs undone out of the collection,
        // and redraw thumbnails if looks changed.
        let validIDs = Set(collection.placements.map(\.id))
        resolvedAddedPlacementIDs = resolvedAddedPlacementIDs.filter { validIDs.contains($0.value) }
        scheduleVisibleSearchThumbnails()
    }

    func refreshSearchThumbnailsAfterEdits() {
        cancelSearchThumbnails()
        searchThumbCache = [:]
        searchThumbOrder = []
        failedSearchThumbKeys = []
        searchThumbRevision &+= 1
        scheduleVisibleSearchThumbnails()
    }

    private func runSearch(for trimmed: String, immediate: Bool) {
        guard let collection = activeCollection, !collection.sources.isEmpty else {
            clearSearch()
            return
        }

        let previousTask = searchTask
        previousTask?.cancel()
        searchTask = nil
        cancelSearchThumbnails()
        visibleSearchItems = []
        resolvedAddedPlacementIDs = [:]

        searchGeneration &+= 1
        let runGeneration = searchGeneration
        let project = projectGeneration
        let snapshot = collection
        let sourceKeys = Self.searchSourceKeys(for: snapshot)
        let model = resolveSearchModel()

        searchedCollectionID = snapshot.id
        searchedSourceKeys = sourceKeys
        searchPhase = .searching(query: trimmed)
        searchTaskIsDebouncing = !immediate

        searchTask = Task { [weak self] in
            if !immediate {
                do {
                    try await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            await previousTask?.value
            guard let self,
                  !Task.isCancelled,
                  self.projectGeneration == project,
                  self.searchGeneration == runGeneration,
                  self.activeCollection?.id == snapshot.id,
                  Self.searchSourceKeys(for: self.activeCollection) == sourceKeys else {
                return
            }
            self.searchTaskIsDebouncing = false

            do {
                let detached = Task.detached(priority: .userInitiated) {
                    try await CollectionSearch.find(trimmed, in: snapshot, model: model)
                }
                let result = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }
                guard !Task.isCancelled,
                      self.projectGeneration == project,
                      self.searchGeneration == runGeneration,
                      self.activeCollection?.id == snapshot.id,
                      Self.searchSourceKeys(for: self.activeCollection) == sourceKeys else {
                    return
                }
                self.searchTask = nil
                self.searchPhase = .results(query: trimmed, result: result)
                self.announceSearchOutcome(result: result, in: snapshot)
            } catch {
                guard !Task.isCancelled,
                      !FailureText.isCancellation(error),
                      self.projectGeneration == project,
                      self.searchGeneration == runGeneration,
                      self.activeCollection?.id == snapshot.id else {
                    return
                }
                self.searchTask = nil
                let reason = FailureText.plainReason(for: error)
                self.searchPhase = .failed(query: trimmed, message: reason)
                luttyAnnounce(reason, group: "collections.search")
            }
        }
    }

    private func resolveSearchModel() -> SemanticModel? {
        if !hasResolvedSearchModel {
            hasResolvedSearchModel = true
            cachedSearchModel = SemanticModel.fromEnvironment()
        }
        return cachedSearchModel
    }

    private func announceSearchOutcome(result: CollectionSearchResult, in collection: MediaCollection) {
        let summary = CollectionSearchCoverageSummary(
            result: result,
            collection: collection,
            sourceStates: sourceStates
        )
        if !summary.searchedAnything {
            luttyAnnounce("Nothing could be searched in \(collection.name).", group: "collections.search")
        } else if result.matches.isEmpty {
            luttyAnnounce("Nothing found.", group: "collections.search")
        } else {
            let groups = Set(result.matches.map(\.file)).count
            let matchWord = result.matches.count == 1 ? "match" : "matches"
            let fileWord = groups == 1 ? "file" : "files"
            luttyAnnounce("\(result.matches.count) \(matchWord) in \(groups) \(fileWord).", group: "collections.search")
        }
    }

    private static func searchSourceKeys(for collection: MediaCollection?) -> [CollectionSearchSourceKey] {
        guard let collection else { return [] }
        return collection.sources.map {
            CollectionSearchSourceKey(id: $0.id, path: $0.path, revision: $0.revision, credit: $0.credit)
        }
    }

    // MARK: - Grouping & Placement Matching

    func searchGroups(for result: CollectionSearchResult, in collection: MediaCollection) -> [CollectionSearchGroup] {
        let coverageByFile = Dictionary(
            result.coverage.map { ($0.file, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let sourceByFile = Dictionary(
            collection.sources.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var nameCounts: [String: Int] = [:]
        for source in collection.sources {
            nameCounts[source.name, default: 0] += 1
        }

        var itemsByFile: [String: [CollectionSearchMatchItem]] = [:]
        var fallbackOrder: [String] = []
        for (index, match) in result.matches.enumerated() {
            let source = sourceByFile[match.file]
            let kind: CollectionSource.Kind = source?.kind ?? (match.seconds == nil ? .photo : .film)
            let id = "match-\(index)-\(match.file)-\(match.evidence.rawValue)-\(match.seconds.map { String($0.bitPattern) } ?? "photo")"
            let item = CollectionSearchMatchItem(
                id: id,
                match: match,
                sourceID: source?.id,
                sourceKind: kind,
                coverage: coverageByFile[match.file]
            )
            if itemsByFile[match.file] == nil {
                fallbackOrder.append(match.file)
            }
            itemsByFile[match.file, default: []].append(item)
        }

        var orderedFiles: [String] = []
        var seen: Set<String> = []
        for source in collection.sources where itemsByFile[source.path] != nil {
            if seen.insert(source.path).inserted { orderedFiles.append(source.path) }
        }
        for file in fallbackOrder where seen.insert(file).inserted {
            orderedFiles.append(file)
        }

        return orderedFiles.compactMap { file in
            guard let items = itemsByFile[file], let first = items.first else { return nil }
            let source = sourceByFile[file]
            let name = source?.name ?? first.match.source
            let disambiguator: String? = (nameCounts[name] ?? 0) > 1
                ? URL(fileURLWithPath: file).deletingLastPathComponent().lastPathComponent
                : nil
            return CollectionSearchGroup(
                id: file,
                sourceID: source?.id,
                sourceName: name,
                disambiguator: disambiguator,
                kind: first.sourceKind,
                items: items,
                coverage: coverageByFile[file]
            )
        }
    }

    /// Finds the existing placement in `collection` for `item`, matching `CollectionSearch.find`'s
    /// placement rules while staying live across adds and undos.
    func existingPlacement(
        for item: CollectionSearchMatchItem,
        in collection: MediaCollection
    ) -> CollectionPlacement? {
        if let recordedID = resolvedAddedPlacementIDs[item.id],
           let recorded = collection.placements.first(where: { $0.id == recordedID }) {
            return recorded
        }
        guard let source = collection.sources.first(where: { $0.path == item.match.file }) else {
            return nil
        }
        let placements = collection.placements.filter { $0.sourceID == source.id }
        guard !placements.isEmpty else { return nil }

        guard let seconds = item.match.seconds else {
            return placements.first { $0.frame == nil }
        }
        switch item.match.evidence {
        case .dialogue:
            let start = item.match.start ?? seconds
            let end = max(start, item.match.end ?? seconds)
            let matching = placements.filter { placement in
                guard let frame = placement.frame else { return false }
                return (start...end).contains(frame.seconds)
            }
            return matching.min { lhs, rhs in
                abs((lhs.frame?.seconds ?? 0) - seconds) < abs((rhs.frame?.seconds ?? 0) - seconds)
            }
        case .picture:
            let halfInterval = (item.coverage?.pictureInterval ?? 0) / 2
            let matching = placements.filter { placement in
                guard let frame = placement.frame else { return false }
                return abs(frame.seconds - seconds) <= halfInterval
            }
            return matching.min { lhs, rhs in
                abs((lhs.frame?.seconds ?? 0) - seconds) < abs((rhs.frame?.seconds ?? 0) - seconds)
            }
        }
    }

    // MARK: - Actions (Add at Exact Frame / Select in Grid)

    func showPlacementFromSearch(_ placementID: UUID) {
        clearSearch()
        setViewMode(.grid)
        click(placementID, modifiers: [])
        if let collection = activeCollection,
           let index = collection.placements.firstIndex(where: { $0.id == placementID }) {
            luttyAnnounce("Selected picture \(index + 1) of \(collection.placements.count)")
        }
    }

    func addSearchMatch(_ item: CollectionSearchMatchItem) {
        guard let collection = activeCollection,
              let source = collection.sources.first(where: { $0.path == item.match.file }) else { return }
        if let existing = existingPlacement(for: item, in: collection) {
            showPlacementFromSearch(existing.id)
            return
        }
        guard !addingSearchMatchIDs.contains(item.id) else { return }
        commitPendingGesture()

        let collectionID = collection.id
        let targetName = collection.name
        let sourceURL = source.url
        let sourceName = source.name
        let sourceKind = source.kind
        let seconds = item.match.seconds
        let itemID = item.id
        let showsEdits: Bool = {
            if let existing = collection.placements.first(where: { $0.sourceID == source.id }) {
                return existing.showsEdits
            }
            return sourceKind == .photo
        }()

        addingSearchMatchIDs.insert(itemID)
        let previous = addTask
        let project = projectGeneration
        let runSearchGen = searchGeneration

        addTask = Task { [weak self] in
            await previous?.value
            do {
                let detached = Task.detached(priority: .userInitiated) {
                    if sourceKind == .photo {
                        return [try CollectionIntake.photo(sourceURL, showsEdits: showsEdits)]
                    }
                    guard let seconds else {
                        throw LuttyError.message("\(sourceName) has no frame time for this result.")
                    }
                    return try await CollectionIntake.frames(sourceURL, at: [seconds], showsEdits: showsEdits)
                }
                let additions: [CollectionAddition] = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }
                guard !Task.isCancelled, let self, self.projectGeneration == project else { return }
                self.addingSearchMatchIDs.remove(itemID)
                self.finishSearchAdd(
                    additions,
                    matchItemID: itemID,
                    searchGeneration: runSearchGen,
                    to: collectionID,
                    targetName: targetName
                )
            } catch {
                guard !Task.isCancelled, let self, self.projectGeneration == project else { return }
                self.addingSearchMatchIDs.remove(itemID)
                let reason = FailureText.plainReason(for: error)
                self.workspace?.reportWorkflowStatus(reason)
                luttyAnnounce(reason)
            }
        }
    }

    private func finishSearchAdd(
        _ additions: [CollectionAddition],
        matchItemID: String,
        searchGeneration runGen: Int,
        to collectionID: UUID,
        targetName: String
    ) {
        guard store[collectionID] != nil, !additions.isEmpty else { return }
        do {
            let addedIDs = try mutate { try $0.edit(collectionID, "Add Picture") { try $0.add(additions) } }
            markRecent(collectionID)
            if let newID = addedIDs.first {
                if searchGeneration == runGen {
                    resolvedAddedPlacementIDs[matchItemID] = newID
                }
                LayoutUndoNotices.shared.show(
                    "Added 1 picture to “\(targetName)”",
                    systemImage: "square.stack",
                    onUndo: undoIfLatest()
                )
                luttyAnnounce("Added picture to \(targetName)")
            } else if let collection = store[collectionID],
                      let addition = additions.first,
                      let source = collection.sources.first(where: { $0.path == addition.source.path }),
                      let existing = collection.placements.first(where: { placement in
                          guard placement.sourceID == source.id else { return false }
                          if let addedFrame = addition.placement.frame, let existingFrame = placement.frame {
                              return existingFrame.time == addedFrame.time
                          }
                          return addition.placement.frame == nil && placement.frame == nil
                      }) {
                if searchGeneration == runGen {
                    resolvedAddedPlacementIDs[matchItemID] = existing.id
                }
                let message = "Already in “\(targetName)”."
                workspace?.reportWorkflowStatus(message)
                luttyAnnounce(message)
            }
        } catch {
            let reason = FailureText.plainReason(for: error)
            workspace?.reportWorkflowStatus(reason)
            luttyAnnounce(reason)
        }
    }

    // MARK: - Search Result Thumbnails

    func searchThumbnail(
        for item: CollectionSearchMatchItem,
        in collection: MediaCollection
    ) -> (image: CGImage?, isLoading: Bool) {
        if let placed = existingPlacement(for: item, in: collection) {
            if let key = thumbKey(for: placed, in: collection), let cached = thumbCache[key] {
                return (cached, false)
            }
            if let stale = lastKnownThumbs[placed.id] {
                return (stale, false)
            }
        }
        guard let key = searchThumbKey(for: item, in: collection) else {
            return (nil, false)
        }
        if let cached = searchThumbCache[key] {
            return (cached, false)
        }
        return (nil, searchThumbTasks[key] != nil)
    }

    func searchItemAppeared(_ item: CollectionSearchMatchItem) {
        if !visibleSearchItems.contains(where: { $0.id == item.id }) {
            visibleSearchItems.append(item)
        }
        scheduleVisibleSearchThumbnails()
    }

    func searchItemDisappeared(_ itemID: String) {
        visibleSearchItems.removeAll { $0.id == itemID }
        if let collection = activeCollection,
           case .results = searchPhase {
            let visibleKeys = Set(visibleSearchItems.compactMap { searchThumbKey(for: $0, in: collection) })
            for (key, task) in searchThumbTasks where !visibleKeys.contains(key) {
                task.cancel()
                searchThumbTasks.removeValue(forKey: key)
            }
        }
    }

    func cancelSearchThumbnails() {
        for task in searchThumbTasks.values { task.cancel() }
        searchThumbTasks = [:]
    }

    func scheduleVisibleSearchThumbnails() {
        guard workspace?.collectionsActive == true,
              isSearchActive,
              let collection = activeCollection else { return }
        for item in visibleSearchItems {
            guard searchThumbTasks.count < Self.maxConcurrentSearchThumbTasks else { break }
            if let placed = existingPlacement(for: item, in: collection),
               let key = thumbKey(for: placed, in: collection),
               thumbCache[key] != nil {
                continue
            }
            guard let source = collection.sources.first(where: { $0.path == item.match.file }),
                  (sourceStates[source.id] ?? .ready) == .ready,
                  let key = searchThumbKey(for: item, in: collection) else {
                continue
            }
            if searchThumbCache[key] != nil || searchThumbTasks[key] != nil || failedSearchThumbKeys.contains(key) {
                continue
            }
            startSearchThumbTask(for: item, source: source, key: key, in: collection)
        }
    }

    private func searchThumbKey(
        for item: CollectionSearchMatchItem,
        in collection: MediaCollection
    ) -> CollectionSearchThumbKey? {
        guard let source = collection.sources.first(where: { $0.path == item.match.file }) else {
            return nil
        }
        let showsEdits: Bool = {
            if source.kind == .photo,
               let existing = collection.placements.first(where: { $0.sourceID == source.id }) {
                return existing.showsEdits
            }
            return source.kind == .photo
        }()
        let frameMillis = item.match.seconds.map { Int64(($0 * 1000.0).rounded()) }
        return CollectionSearchThumbKey(
            sourceID: source.id,
            path: source.path,
            revision: source.revision,
            frameMillis: frameMillis,
            showsEdits: showsEdits,
            sourceLook: source.look.map(LookKey.init),
            collectionLook: collection.look.map(LookKey.init),
            editsRevision: showsEdits ? editsRevision : 0
        )
    }

    private func startSearchThumbTask(
        for item: CollectionSearchMatchItem,
        source: CollectionSource,
        key: CollectionSearchThumbKey,
        in collection: MediaCollection
    ) {
        let currentRenderer = renderer
        let timelines = searchTimelineCache
        let seconds = item.match.seconds
        let showsEdits = key.showsEdits
        let project = projectGeneration
        let runSearchGen = searchGeneration

        searchThumbTasks[key] = Task { [weak self] in
            do {
                let detached = Task.detached(priority: .utility) {
                    if source.kind == .photo {
                        let probe = CollectionPlacement(sourceID: source.id, frame: nil, showsEdits: showsEdits)
                        return try await currentRenderer.thumbnail(probe, in: collection, longEdge: 320)
                    }
                    guard let seconds else {
                        throw LuttyError.message("No frame time.")
                    }
                    let frame = try await timelines.nearestFrame(for: source, at: seconds)
                    let probe = CollectionPlacement(sourceID: source.id, frame: frame, showsEdits: false)
                    return try await currentRenderer.thumbnail(probe, in: collection, longEdge: 320)
                }
                let image: CGImage = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }
                guard !Task.isCancelled, let self,
                      self.projectGeneration == project,
                      self.searchGeneration == runSearchGen else { return }
                self.searchThumbTasks[key] = nil
                self.storeSearchThumb(image, for: key)
                self.searchThumbRevision &+= 1
                self.scheduleVisibleSearchThumbnails()
            } catch {
                guard !Task.isCancelled, let self,
                      self.projectGeneration == project,
                      self.searchGeneration == runSearchGen else { return }
                self.searchThumbTasks[key] = nil
                if !FailureText.isCancellation(error) {
                    self.failedSearchThumbKeys.insert(key)
                }
                self.scheduleVisibleSearchThumbnails()
            }
        }
    }

    private func storeSearchThumb(_ image: CGImage, for key: CollectionSearchThumbKey) {
        searchThumbCache[key] = image
        searchThumbOrder.removeAll { $0 == key }
        searchThumbOrder.append(key)
        while searchThumbOrder.count > Self.searchThumbCacheLimit {
            let oldest = searchThumbOrder.removeFirst()
            searchThumbCache.removeValue(forKey: oldest)
        }
    }
}
