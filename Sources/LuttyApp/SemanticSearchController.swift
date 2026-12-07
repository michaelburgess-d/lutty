import Combine
import Foundation
import LuttyCore

/// On-device visual similarity browsing state (Plan 50 Stage 1: Apple Vision Find Similar).
///
/// Owned by `Workspace` as `semantic`. Runs `VisionSimilarity.shared.findSimilar` over the full
/// library list (`workspace.media`) in a cancellable task with a generation guard so stale or
/// cancelled runs never overwrite newer results. Non-destructive browsing state: not undoable and
/// not recorded by Automation.
@MainActor
final class SemanticSearchController: ObservableObject {
    private weak var workspace: Workspace?

    @Published private(set) var similarAnchor: URL?
    @Published private(set) var rankedMatches: [SemanticMatch] = []
    @Published private(set) var isFinding = false

    private var priorSort: MediaSort?
    private var generation: UInt64 = 0
    private let teardownBag = KeyedTaskBag()
    private var searchTask: Task<Void, Never>? {
        didSet { teardownBag.track("findSimilar", task: searchTask) }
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

        if workspace.mediaSort != .relevance {
            workspace.mediaSort = .relevance
        }
        workspace.invalidateMediaLists()
        workspace.objectWillChange.send()

        let candidates = workspace.media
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

    private func mediaChanged(_ urls: [URL]) {
        guard let anchor = similarAnchor else { return }
        let available = Set(urls).union(workspace?.examples ?? [])
        if !available.contains(anchor) {
            clearSimilar()
        }
    }
}
