import Combine
import CoreGraphics
import CoreImage
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySemantic

/// On-device visual similarity, env-gated semantic text search, and style suggestion browsing state
/// (Plan 50 Stages 1, 3, and 4).
///
/// Owned by `Workspace` as `semantic`.
/// - Stage 1 (always available): runs `VisionSimilarity.shared.findSimilar` over the full library
///   list (`workspace.media`) in a cancellable task with a generation guard.
/// - Stages 3 & 4 (STRICTLY INERT unless `LUTTY_SEMANTIC_MODEL_DIR` points to a local directory with
///   all four OpenCLIP artifacts): resolves `SemanticModel.fromEnvironment()` lazily on first semantic
///   use, indexes incrementally into a lazy `SemanticIndexStore`, ranks text queries with hybrid
///   filename-first merging, and computes style suggestions from optional `StyleScenePrototypes.json`.
///
/// Non-destructive browsing state: not undoable and not recorded by Automation.
@MainActor
final class SemanticSearchController: ObservableObject {
    /// Background indexing status for env-gated semantic text search.
    enum IndexState: Equatable {
        case idle
        case indexing(done: Int, total: Int)
        case ready
        case failed(String)
    }

    /// Spike-calibrated cosine similarity threshold for OpenCLIP ViT-B/32 text queries.
    ///
    /// Calibrated from Stage 2 local corpus evaluation (`Scripts/openclip-spike-results.md`), where
    /// true positives clustered in `0.17–0.23` and negative queries stayed below `0.11`. Must be
    /// recalibrated on a full 50-query benchmark at the owner approval gate before shipping Stage 3.
    nonisolated static let spikeCalibratedThreshold: Float = 0.16

    private nonisolated static let scenePrototypesFileName = "StyleScenePrototypes.json"
    private static let textDebounceNanoseconds: UInt64 = 150_000_000

    private weak var workspace: Workspace?

    // MARK: - Stage 1: Vision Find Similar

    @Published private(set) var similarAnchor: URL?
    @Published private(set) var rankedMatches: [SemanticMatch] = []
    @Published private(set) var isFinding = false

    // MARK: - Stage 3: Env-Gated Semantic Text Search

    @Published private(set) var textMatches: [SemanticMatch] = []
    @Published private(set) var isSearchingText = false
    @Published private(set) var indexState: IndexState = .idle
    @Published private(set) var indexedItemCount = 0
    @Published private(set) var activeTextQuery = ""

    // MARK: - Stage 4: Env-Gated Style Suggestions

    @Published private(set) var suggestedStyles: [StyleSuggestion] = []

    // MARK: - Internal State

    private var priorSort: MediaSort?
    private var generation: UInt64 = 0
    private var textQueryGeneration: UInt64 = 0
    private var suggestionsGeneration: UInt64 = 0

    /// Lazily resolved once on first semantic text/suggestion access (never during `init`).
    private var hasResolvedTextModel = false
    private var cachedTextModel: SemanticModel?

    /// Lazily constructed ONLY inside the env-gated text/suggestion paths once a model is present,
    /// guaranteeing zero `SemanticIndexStore` directory/file activity when `LUTTY_SEMANTIC_MODEL_DIR` is unset.
    private var lazyIndexStore: SemanticIndexStore?
    private let indexer = SemanticIndexer()
    private var indexedLibrary: IndexedLibrary?

    /// Cached parsed `StyleScenePrototypes.json` keyed by `modelDirectory` (nil when absent or malformed).
    private var loadedPrototypesDirectory: URL?
    private var cachedPrototypes: ScenePrototypeSet?

    /// Fast lookup of active text-query matches by standardized file URL (for `bestTime` & hybrid split).
    private var textMatchByStandardizedURL: [URL: SemanticMatch] = [:]

    /// One-shot seek guard: standardized URLs already auto-seeked during the current text query.
    private var consumedSeekURLs: Set<URL> = []

    /// Last standardized URL for which suggestions were requested (for cleanup & cold-mount dedup).
    private var lastSuggestionURL: URL?

    private let teardownBag = KeyedTaskBag()
    private var searchTask: Task<Void, Never>? {
        didSet { teardownBag.track("findSimilar", task: searchTask) }
    }
    private var textQueryTask: Task<Void, Never>? {
        didSet { teardownBag.track("textSearch", task: textQueryTask) }
    }
    private var suggestionsTask: Task<Void, Never>? {
        didSet { teardownBag.track("styleSuggestions", task: suggestionsTask) }
    }
    private var subscriptions: Set<AnyCancellable> = []

    init(workspace: Workspace) {
        self.workspace = workspace
        workspace.$media
            .dropFirst()
            .sink { [weak self] urls in
                MainActor.assumeIsolated { self?.mediaChanged(urls) }
            }
            .store(in: &subscriptions)
    }

    deinit {
        teardownBag.cancelAll()
    }

    // MARK: - Env-Gated Availability

    /// Lazily resolves `SemanticModel.fromEnvironment()` once on first semantic access.
    private func resolveTextModel() -> SemanticModel? {
        if !hasResolvedTextModel {
            hasResolvedTextModel = true
            cachedTextModel = SemanticModel.fromEnvironment()
        }
        return cachedTextModel
    }

    /// True iff `LUTTY_SEMANTIC_MODEL_DIR` is configured with all four required OpenCLIP artifacts.
    var isTextSearchAvailable: Bool {
        resolveTextModel() != nil
    }

    /// True while background semantic indexing is actively running.
    var isIndexing: Bool {
        if case .indexing = indexState { return true }
        return false
    }

    /// Lazily returns the store only when called after `resolveTextModel()` succeeded.
    private func requireIndexStore() -> SemanticIndexStore {
        if let existing = lazyIndexStore {
            return existing
        }
        let created = SemanticIndexStore()
        lazyIndexStore = created
        return created
    }

    // MARK: - Stage 1: Find Similar

    /// Starts a Vision similarity search anchored on `url` across the full library list (`workspace.media`).
    ///
    /// Remembers the user's prior `mediaSort` (preserving the original sort across repeated Find Similar calls),
    /// engages `.relevance`, and publishes ranked results while invalidating `workspace` media lists.
    func findSimilar(to url: URL) {
        guard let workspace else { return }
        searchTask?.cancel()
        searchTask = nil
        generation &+= 1
        let runGeneration = generation

        if priorSort == nil {
            priorSort = workspace.mediaSort == .relevance ? .name : workspace.mediaSort
        }

        similarAnchor = url
        rankedMatches = []
        isFinding = true
        if url == workspace.tutorials.run?.source { workspace.tutorials.perform(.findSimilar) }

        if workspace.mediaSort != .relevance {
            workspace.mediaSort = .relevance
        }
        workspace.invalidateMediaLists()
        workspace.objectWillChange.send()

        let candidates = workspace.pictures
        searchTask = Task { [weak self] in
            let matches = await VisionSimilarity.shared.findSimilar(to: url, among: candidates, limit: nil)
            guard let self, !Task.isCancelled, self.generation == runGeneration else { return }
            self.searchTask = nil
            self.rankedMatches = matches
            self.isFinding = false
            self.workspace?.invalidateMediaLists()
            self.workspace?.objectWillChange.send()
        }
    }

    /// Cancels any active similarity search, clears similarity state, and optionally restores the user's prior sort.
    func clearSimilar(restoreSort: Bool = true) {
        searchTask?.cancel()
        searchTask = nil
        generation &+= 1

        let hadState = similarAnchor != nil || !rankedMatches.isEmpty || isFinding || priorSort != nil
        let sortToRestore = priorSort
        similarAnchor = nil
        rankedMatches = []
        isFinding = false
        priorSort = nil

        guard hadState, let workspace else { return }
        if restoreSort, let sortToRestore, workspace.mediaSort == .relevance {
            workspace.mediaSort = sortToRestore
        }
        workspace.invalidateMediaLists()
        workspace.objectWillChange.send()
    }

    // MARK: - Stage 3: Env-Gated Semantic Text Search

    /// Debounces (150 ms), incrementally indexes `library`, embeds `query`, and publishes ranked
    /// semantic matches. Completely inert when `LUTTY_SEMANTIC_MODEL_DIR` is unset.
    func updateTextQuery(_ query: String, library: [URL]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let model = resolveTextModel() else {
            clearTextQuery()
            return
        }

        let previousTask = textQueryTask
        previousTask?.cancel()
        textQueryTask = nil
        textQueryGeneration &+= 1
        let runGeneration = textQueryGeneration

        activeTextQuery = trimmed
        isSearchingText = true
        consumedSeekURLs.removeAll()

        let store = requireIndexStore()
        let indexer = self.indexer
        let modelID = model.modelID
        let modelVersion = model.modelVersion

        textQueryTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.textDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            // Wait for any cancelled prior task to unwind so at most one index pass executes at a time.
            await previousTask?.value
            guard let self, !Task.isCancelled, self.textQueryGeneration == runGeneration else { return }

            do {
                // Typing on doesn't index again while neither the files nor the store have changed.
                let previous = self.indexedLibrary
                let (fingerprints, revision) = try await Task.detached(priority: .userInitiated) {
                    () -> ([SourceFingerprint?], SemanticIndexStore.Revision?) in
                    try model.validateAvailability()
                    let fingerprints = concurrentMap(library) { SourceFingerprint($0.standardizedFileURL) }
                    return (fingerprints, try? store.revision())
                }.value
                guard !Task.isCancelled, self.textQueryGeneration == runGeneration else { return }

                let current: IndexedLibrary
                if let previous, let revision, previous.revision == revision, previous.urls == library,
                   previous.fingerprints == fingerprints, !previous.shouldRetryFailures {
                    current = previous
                } else {
                    self.indexedLibrary = nil
                    if !library.isEmpty {
                        self.indexState = .indexing(done: 0, total: library.count)
                    }
                    let summary = try await indexer.index(
                        urls: library,
                        model: model,
                        store: store,
                        progress: { [weak self] done, total in
                            Task { @MainActor [weak self] in
                                guard let self, self.textQueryGeneration == runGeneration else { return }
                                self.indexState = .indexing(done: done, total: total)
                            }
                        }
                    )
                    guard !Task.isCancelled, self.textQueryGeneration == runGeneration else { return }
                    current = await Task.detached(priority: .userInitiated) {
                        IndexedLibrary(
                            urls: library, fingerprints: fingerprints, revision: try? store.revision(),
                            processedCount: summary.indexed + summary.skipped, failedCount: summary.failed
                        )
                    }.value
                }

                let loaded: SearchCandidates
                if let kept = current.candidates {
                    loaded = kept
                } else {
                    loaded = try await Task.detached(priority: .userInitiated) {
                        try Self.loadCandidates(
                            library: library, store: store, modelID: modelID, modelVersion: modelVersion
                        )
                    }.value
                }
                guard !Task.isCancelled, self.textQueryGeneration == runGeneration else { return }
                self.indexedLibrary = current.keeping(loaded)
                let candidates = loaded.candidates

                let matches: [SemanticMatch]
                if candidates.isEmpty {
                    matches = []
                } else {
                    let queryVector = try await model.embedQuery(trimmed)
                    guard !Task.isCancelled, self.textQueryGeneration == runGeneration else { return }
                    matches = await Task.detached(priority: .userInitiated) {
                        SemanticRanking.rank(
                            query: queryVector,
                            candidates: candidates,
                            threshold: Self.spikeCalibratedThreshold,
                            limit: nil
                        )
                    }.value
                }

                guard !Task.isCancelled, self.textQueryGeneration == runGeneration else { return }
                self.textQueryTask = nil
                self.textMatches = matches
                self.rebuildTextMatchLookup()
                self.isSearchingText = false
                self.indexedItemCount = loaded.itemCount == 0 ? current.processedCount : loaded.itemCount
                self.indexState = .ready
                self.workspace?.succeeded(doing: "search your media")
                self.workspace?.invalidateMediaLists()
                self.workspace?.objectWillChange.send()
            } catch is CancellationError {
                return
            } catch {
                guard self.textQueryGeneration == runGeneration else { return }
                self.textQueryTask = nil
                self.textMatches = []
                self.rebuildTextMatchLookup()
                self.isSearchingText = false
                let failure = FailureText(doing: "search your media", error: error)
                self.indexState = .failed(failure.text)
                self.workspace?.report(failure)
                self.workspace?.invalidateMediaLists()
                self.workspace?.objectWillChange.send()
            }
        }
    }

    /// The embeddings of a library's files, ready to rank.
    private struct SearchCandidates: Sendable {
        let candidates: [SemanticRanking.Candidate]
        let itemCount: Int

        var byteCount: Int { candidates.reduce(0) { $0 + $1.vector.count * MemoryLayout<Float>.stride } }
    }

    /// What the last index pass covered. It holds while the files and the store stay the same.
    private struct IndexedLibrary: Sendable {
        let urls: [URL]
        let fingerprints: [SourceFingerprint?]
        let revision: SemanticIndexStore.Revision?
        let processedCount: Int
        let failedCount: Int
        let indexedAt = ContinuousClock.now
        var candidates: SearchCandidates?

        /// A decode can fail for a passing reason, such as low memory, so try those files again after a while.
        var shouldRetryFailures: Bool { failedCount > 0 && indexedAt.duration(to: .now) > .seconds(30) }

        /// Keeps the embeddings for the next query unless they are large.
        func keeping(_ loaded: SearchCandidates) -> IndexedLibrary {
            var copy = self
            copy.candidates = loaded.byteCount <= 64 << 20 ? loaded : nil
            return copy
        }
    }

    private nonisolated static func loadCandidates(
        library: [URL], store: SemanticIndexStore, modelID: String, modelVersion: String
    ) throws -> SearchCandidates {
        let storedItems = try store.fetchAll(modelID: modelID, modelVersion: modelVersion)
        var libraryURLByStandardized: [URL: URL] = [:]
        libraryURLByStandardized.reserveCapacity(library.count)
        for url in library {
            libraryURLByStandardized[url.standardizedFileURL] = url
        }

        let libraryItems = storedItems.filter {
            libraryURLByStandardized[$0.url.standardizedFileURL] != nil
        }

        var candidates: [SemanticRanking.Candidate] = []
        candidates.reserveCapacity(libraryItems.reduce(0) { $0 + 1 + $1.frames.count })
        for item in libraryItems {
            let canonicalURL = libraryURLByStandardized[item.url.standardizedFileURL] ?? item.url
            for frame in item.frames {
                candidates.append(
                    SemanticRanking.Candidate(
                        url: canonicalURL,
                        vector: frame.vector,
                        bestTime: frame.timeSeconds
                    )
                )
            }
            candidates.append(
                SemanticRanking.Candidate(
                    url: canonicalURL,
                    vector: item.meanEmbedding,
                    bestTime: nil
                )
            )
        }
        return SearchCandidates(candidates: candidates, itemCount: libraryItems.count)
    }

    /// Cancels any active text search and clears text matches. Cheap no-op when already clear.
    func clearTextQuery() {
        indexedLibrary = nil
        textQueryTask?.cancel()
        textQueryTask = nil
        textQueryGeneration &+= 1

        let hadState = !textMatches.isEmpty || isSearchingText || !activeTextQuery.isEmpty || !consumedSeekURLs.isEmpty
        textMatches = []
        textMatchByStandardizedURL = [:]
        isSearchingText = false
        activeTextQuery = ""
        consumedSeekURLs.removeAll()
        if case .indexing = indexState {
            indexState = .idle
        } else if case .failed = indexState {
            indexState = .idle
        }

        guard hadState, let workspace else { return }
        workspace.invalidateMediaLists()
        workspace.objectWillChange.send()
    }

    /// Best-matching video timestamp (seconds) for `url` under the current active text query, if any.
    func bestTime(for url: URL) -> Double? {
        guard similarAnchor == nil, !activeTextQuery.isEmpty else { return nil }
        guard let time = textMatchByStandardizedURL[url.standardizedFileURL]?.bestTime,
              time.isFinite, time >= 0 else {
            return nil
        }
        return time
    }

    /// One-shot lookup used by `Workspace.selection.didSet` so selecting a semantic video match
    /// seeks once to its `bestTime` without re-seeking on repeated updates for the same query.
    func consumePendingSeekTime(for url: URL) -> Double? {
        guard let time = bestTime(for: url) else { return nil }
        let key = url.standardizedFileURL
        guard consumedSeekURLs.insert(key).inserted else { return nil }
        return time
    }

    /// Resolves whether `url` belongs to filename/both matches or semantic-only visual matches
    /// under the active hybrid text search (mirrors `SemanticRanking.mergeHybrid` source semantics).
    func hybridMatchSource(for url: URL, matchesFilename: Bool) -> SemanticMatch.Source {
        let hasSemantic = textMatchByStandardizedURL[url.standardizedFileURL] != nil
        switch (matchesFilename, hasSemantic) {
        case (true, true): return .both
        case (true, false): return .filename
        case (false, true): return .semantic
        case (false, false): return .filename
        }
    }

    /// Formats a non-negative video timestamp in seconds as `m:ss` (for example `0:14`, `1:05`).
    static func formatTimestamp(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let whole = Int(seconds.rounded(.down))
        let minutes = whole / 60
        let secs = whole % 60
        return String(format: "%d:%02d", minutes, secs)
    }

    // MARK: - Stage 4: Env-Gated Style Suggestions

    /// Recomputes on-device style suggestions for `url`. Inert (clears to `[]`) when no model is
    /// available, no file is selected, or `StyleScenePrototypes.json` is absent/malformed.
    func refreshSuggestions(for url: URL?) {
        suggestionsTask?.cancel()
        suggestionsTask = nil
        suggestionsGeneration &+= 1
        let runGeneration = suggestionsGeneration

        guard let url, let model = resolveTextModel() else {
            lastSuggestionURL = nil
            if !suggestedStyles.isEmpty {
                suggestedStyles = []
            }
            return
        }

        lastSuggestionURL = url.standardizedFileURL
        if !suggestedStyles.isEmpty {
            suggestedStyles = []
        }

        let store = requireIndexStore()
        let modelDirectory = model.modelDirectory
        let modelID = model.modelID
        let modelVersion = model.modelVersion
        let spaceID = model.spaceID
        let prototypesAlreadyLoaded = loadedPrototypesDirectory == modelDirectory
        let previouslyLoadedPrototypes = prototypesAlreadyLoaded ? cachedPrototypes : nil

        suggestionsTask = Task(priority: .userInitiated) { [weak self] in
            do {
                try Task.checkCancellation()
                let prototypes: ScenePrototypeSet?
                if prototypesAlreadyLoaded {
                    prototypes = previouslyLoadedPrototypes
                } else {
                    let loaded = await Task.detached(priority: .userInitiated) {
                        Self.loadScenePrototypes(in: modelDirectory)
                    }.value
                    guard let self, !Task.isCancelled, self.suggestionsGeneration == runGeneration else { return }
                    self.loadedPrototypesDirectory = modelDirectory
                    self.cachedPrototypes = loaded
                    prototypes = loaded
                }

                // POST-GATE: Style usage history persistence (`style_history` in LibraryStore /
                // library.sqlite) is intentionally deferred past the owner model-approval gate.
                // History is ALWAYS empty in Slice 3C; when prototypes are absent/malformed too,
                // no signal exists so avoid decoding or embedding the image.
                let history: [StyleUsageRecord] = []
                guard let prototypes else {
                    guard let self, !Task.isCancelled, self.suggestionsGeneration == runGeneration else { return }
                    self.suggestionsTask = nil
                    self.suggestedStyles = []
                    return
                }

                let cachedEmbedding: [Float]? = await Task.detached(priority: .userInitiated) {
                    guard let targetHash = try? SemanticIndexStore.identityHash(
                        for: url,
                        modelID: modelID,
                        modelVersion: modelVersion
                    ) else {
                        return nil
                    }
                    return try? store.embedding(
                        identityHash: targetHash, modelID: modelID, modelVersion: modelVersion
                    )
                }.value
                try Task.checkCancellation()

                let embedding: [Float]
                if let cachedEmbedding, !cachedEmbedding.isEmpty {
                    embedding = cachedEmbedding
                } else {
                    embedding = try await Self.embedPoster(at: url, using: model)
                }
                try Task.checkCancellation()

                let engine = StyleSuggestionEngine()
                let suggestions = engine.suggest(
                    for: embedding,
                    embeddingSpaceID: spaceID,
                    prototypes: prototypes,
                    history: history,
                    availableStyles: StyleSuggestionEngine.availableStockStyles(),
                    now: Date().timeIntervalSince1970
                )

                guard let self, !Task.isCancelled, self.suggestionsGeneration == runGeneration else { return }
                self.suggestionsTask = nil
                self.suggestedStyles = suggestions
            } catch {
                guard let self, self.suggestionsGeneration == runGeneration else { return }
                self.suggestionsTask = nil
                if !self.suggestedStyles.isEmpty {
                    self.suggestedStyles = []
                }
            }
        }
    }

    /// Triggers an async suggestions refresh if `url` was already selected before the controller
    /// became loaded. Never mutates `@Published` state synchronously (safe from SwiftUI view init)
    /// and is a complete no-op when `LUTTY_SEMANTIC_MODEL_DIR` is unset.
    func scheduleSuggestionsRefreshIfNeeded(for url: URL?) {
        guard let url, resolveTextModel() != nil else { return }
        let standardized = url.standardizedFileURL
        guard lastSuggestionURL != standardized else { return }
        lastSuggestionURL = standardized
        Task { @MainActor [weak self] in
            guard let self, self.lastSuggestionURL == standardized else { return }
            self.refreshSuggestions(for: url)
        }
    }

    private func clearSuggestions() {
        suggestionsTask?.cancel()
        suggestionsTask = nil
        suggestionsGeneration &+= 1
        lastSuggestionURL = nil
        if !suggestedStyles.isEmpty {
            suggestedStyles = []
        }
    }

    // MARK: - Library Change Cleanup & Helpers

    private func mediaChanged(_ urls: [URL]) {
        let available = Set(urls).union(workspace?.examples ?? [])
        if let anchor = similarAnchor, !available.contains(anchor) {
            clearSimilar()
        }

        if !activeTextQuery.isEmpty {
            let availableStandardized = Set(available.map(\.standardizedFileURL))
            let filtered = textMatches.filter { availableStandardized.contains($0.url.standardizedFileURL) }
            if filtered.count != textMatches.count {
                textMatches = filtered
                rebuildTextMatchLookup()
                workspace?.invalidateMediaLists()
                workspace?.objectWillChange.send()
            }
            if urls.isEmpty {
                clearTextQuery()
            } else if resolveTextModel() != nil,
                      let currentSearch = workspace?.mediaSearch,
                      !currentSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updateTextQuery(currentSearch, library: urls)
            }
        }

        if let suggestedURL = lastSuggestionURL {
            let availableStandardized = Set(available.map(\.standardizedFileURL))
            if !availableStandardized.contains(suggestedURL) {
                clearSuggestions()
            }
        }
    }

    private func rebuildTextMatchLookup() {
        var lookup: [URL: SemanticMatch] = [:]
        lookup.reserveCapacity(textMatches.count)
        for match in textMatches {
            lookup[match.url.standardizedFileURL] = match
        }
        textMatchByStandardizedURL = lookup
    }

    private nonisolated static func loadScenePrototypes(in modelDirectory: URL) -> ScenePrototypeSet? {
        let prototypesURL = modelDirectory.appendingPathComponent(scenePrototypesFileName)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: prototypesURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let data = try? Data(contentsOf: prototypesURL) else {
            return nil
        }
        return try? ScenePrototypeSet(jsonData: data)
    }

    private nonisolated static func embedPoster(at url: URL, using model: SemanticModel) async throws -> [Float] {
        let poster = try await PreviewMedia.poster(from: url, longEdge: SemanticIndexer.defaultLongEdge)
        try Task.checkCancellation()
        guard let cgImage = renderToSRGBCGImage(poster.image) else {
            throw LuttyError.message("Could not render preview image for \(url.lastPathComponent).")
        }
        return try await model.embed(image: cgImage)
    }

    private nonisolated static func renderToSRGBCGImage(_ ciImage: CIImage) -> CGImage? {
        let extent = ciImage.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let aligned = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let targetBounds = CGRect(origin: .zero, size: extent.size)
        return SharedCIContexts.sRGBNoCache.createCGImage(
            aligned,
            from: targetBounds,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
    }
}
