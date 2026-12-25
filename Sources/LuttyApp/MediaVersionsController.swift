import Combine
import Foundation
import LuttyCore

/// Manages clip-version stacks (duplicates and trimmed copies) for the open library,
/// including bounded background confirmation via `MediaVersionLocator` (plan 53).
@MainActor
final class MediaVersionsController: ObservableObject {
    private weak var workspace: Workspace?

    @Published var stacksEnabled = true {
        didSet {
            if oldValue != stacksEnabled {
                workspace?.invalidateMediaLists()
            }
        }
    }
    @Published private(set) var stacks: [MediaVersions.Stack] = [] { didSet { cachedTiles = [] } }
    @Published var expandedStacks: Set<String> = [] { didSet { cachedTiles = [] } }
    @Published private(set) var confirming = false
    @Published private(set) var confirmedCount = 0
    @Published private(set) var totalToConfirm = 0

    /// Tiles for the lists and grid sections shown, matched by the list itself. Any change to `stacks` or
    /// `expandedStacks` empties it.
    private var cachedTiles: [(order: [URL], stacksEnabled: Bool, tiles: [MediaVersionTile], urls: [URL])] = []
    /// Enough for a grid with a section per day of a long shoot.
    private static let cachedTileLists = 256
    private var stackByPath: [String: MediaVersions.Stack] = [:]
    private var memberByPath: [String: MediaVersions.Member] = [:]
    private let analysisGate: BackgroundAnalysisGate
    private nonisolated(unsafe) var confirmTask: Task<Void, Never>?
    private var delayedJob: DelayedBackgroundJob?
    private var isPausedForBusy = false
    private var busyPauseDetail: String?
    private var runID = UUID()
    private var candidateTask: Task<Void, Never>?
    private var confirmsAfterRebuild = false
    private var subscriptions: Set<AnyCancellable> = []

    init(workspace: Workspace) {
        self.workspace = workspace
        self.analysisGate = BackgroundAnalysisGate(workspace: workspace, respectScheduler: false)
        workspace.$media
            .sink { [weak self] urls in
                MainActor.assumeIsolated { self?.mediaChanged(urls) }
            }
            .store(in: &subscriptions)
    }

    deinit {
        confirmTask?.cancel()
    }

    // MARK: - Lookup

    func stack(for url: URL) -> MediaVersions.Stack? {
        stackByPath.isEmpty ? nil : stackByPath[MediaVersions.normalizedPath(url)]
    }

    func member(for url: URL) -> MediaVersions.Member? {
        memberByPath.isEmpty ? nil : memberByPath[MediaVersions.normalizedPath(url)]
    }

    func isKeeper(_ url: URL) -> Bool {
        guard let stack = stack(for: url) else { return false }
        return MediaVersions.stackKey(stack) == MediaVersions.normalizedPath(url)
    }

    func confirmedTrimMembers(in stack: MediaVersions.Stack) -> [MediaVersions.Member] {
        stack.members.filter { $0.isConfirmedTrim && $0.range?.isValid == true }
    }

    func tiles(for order: [URL], stacksEnabled override: Bool? = nil) -> [MediaVersionTile] {
        tileList(for: order, stacksEnabled: override ?? stacksEnabled).tiles
    }

    /// The files `tiles(for:)` shows, in order.
    func tileURLs(for order: [URL]) -> [URL] {
        tileList(for: order, stacksEnabled: stacksEnabled).urls
    }

    private func tileList(for order: [URL], stacksEnabled: Bool) -> (tiles: [MediaVersionTile], urls: [URL]) {
        if let hit = cachedTiles.first(where: { $0.stacksEnabled == stacksEnabled && $0.order == order }) {
            return (hit.tiles, hit.urls)
        }
        let tiles = MediaVersions.tiles(
            order: order,
            stacks: stacks,
            stacksEnabled: stacksEnabled,
            expanded: expandedStacks
        )
        let urls = tiles.map(\.url)
        if cachedTiles.count >= Self.cachedTileLists { cachedTiles.removeFirst() }
        cachedTiles.append((order, stacksEnabled, tiles, urls))
        return (tiles, urls)
    }

    func toggleExpanded(_ key: String) {
        if expandedStacks.contains(key) {
            expandedStacks.remove(key)
        } else {
            expandedStacks.insert(key)
        }
        workspace?.invalidateMediaLists()
    }

    func flaggedCount(_ category: MediaVersions.FlaggedCategory) -> Int {
        guard let workspace else { return 0 }
        return MediaVersions.flaggedURLs(
            in: workspace.media,
            catalog: workspace.mediaCatalog.entries,
            stacks: stacks,
            cullAnalyses: workspace.cull.analyses,
            category: category
        ).count
    }

    /// Count of `.unmarked` flagged items in `category` eligible for `Reject Flagged`.
    func unmarkedFlaggedCount(_ category: MediaVersions.FlaggedCategory) -> Int {
        guard let workspace else { return 0 }
        return MediaVersions.rejectFlaggedChanges(
            in: workspace.media,
            catalog: workspace.mediaCatalog.entries,
            stacks: stacks,
            cullAnalyses: workspace.cull.analyses,
            category: category,
            existingMarks: { workspace.workflow.mark(for: $0) },
            overwrite: false
        ).count
    }

    // MARK: - Catalog Updates & Background Confirmation

    func catalogChanged() {
        rebuildCandidates()
    }

    func catalogFinished() {
        confirmsAfterRebuild = true
        rebuildCandidates()
    }

    private func stackMembershipSignature(_ list: [MediaVersions.Stack]) -> [String: Set<String>] {
        var signature: [String: Set<String>] = [:]
        signature.reserveCapacity(list.count)
        for stack in list {
            let keeperKey = MediaVersions.stackKey(stack)
            signature[keeperKey] = Set(stack.members.map { MediaVersions.normalizedPath($0.url) })
        }
        return signature
    }

    private func mediaChanged(_ urls: [URL]) {
        // The catalog refresh that follows a new list finishes again and asks for its own confirmation.
        confirmsAfterRebuild = false
        defer { rebuildCandidates() }
        guard !stacks.isEmpty else { return }
        let validPaths = Set(urls.map(MediaVersions.normalizedPath))
        var pruned: [MediaVersions.Stack] = []
        var membershipChanged = false
        for stack in stacks {
            let keeperKey = MediaVersions.stackKey(stack)
            guard validPaths.contains(keeperKey) else {
                membershipChanged = true
                continue
            }
            let surviving = stack.members.filter { validPaths.contains(MediaVersions.normalizedPath($0.url)) }
            if surviving.count != stack.members.count {
                membershipChanged = true
            }
            guard !surviving.isEmpty else { continue }
            let strongest = surviving
                .filter(\.isConfirmed)
                .compactMap(\.evidence)
                .max(by: { $0.strength < $1.strength }) ?? .metadataOnly
            pruned.append(MediaVersions.Stack(keeper: stack.keeper, members: surviving, evidence: strongest))
        }
        if membershipChanged || stackMembershipSignature(pruned) != stackMembershipSignature(stacks) {
            cancelConfirmation()
            applyStacks(pruned)
        }
    }

    /// Groups the catalog off the main actor. A later call replaces one still running, so only the newest list and
    /// catalog are ever applied.
    private func rebuildCandidates() {
        candidateTask?.cancel()
        candidateTask = Task { [weak self] in
            guard !Task.isCancelled, let workspace = self?.workspace else { return }
            let media = workspace.media
            let entries = workspace.mediaCatalog.entries
            let candidates = await Task.detached(priority: .userInitiated) {
                let mediaSet = Set(media)
                return MediaVersions.candidates(entries.filter { mediaSet.contains($0.key) })
            }.value
            guard !Task.isCancelled, let self else { return }
            self.applyCandidates(candidates)
            if self.confirmsAfterRebuild {
                self.confirmsAfterRebuild = false
                self.scheduleConfirmationIfNeeded()
            }
        }
    }

    private func applyCandidates(_ candidates: [MediaVersions.Stack]) {
        let previousSignature = stackMembershipSignature(stacks)

        // Preserve already-confirmed member results for unchanged (keeper, member) pairs.
        var previousConfirmed: [String: MediaVersions.Member] = [:]
        for stack in stacks {
            let keeperKey = MediaVersions.stackKey(stack)
            for member in stack.members where member.evidence != nil {
                previousConfirmed["\(keeperKey)|\(MediaVersions.normalizedPath(member.url))"] = member
            }
        }

        let merged: [MediaVersions.Stack] = candidates.map { candidate in
            let keeperKey = MediaVersions.stackKey(candidate)
            let members = candidate.members.map { member -> MediaVersions.Member in
                let pairKey = "\(keeperKey)|\(MediaVersions.normalizedPath(member.url))"
                return previousConfirmed[pairKey] ?? member
            }
            let strongest = members
                .filter(\.isConfirmed)
                .compactMap(\.evidence)
                .max(by: { $0.strength < $1.strength }) ?? .metadataOnly
            return MediaVersions.Stack(keeper: candidate.keeper, members: members, evidence: strongest)
        }
        if confirming, stackMembershipSignature(merged) != previousSignature {
            cancelConfirmation()
        }
        guard applyStacks(merged) else { return }
        workspace?.invalidateMediaLists()
        workspace?.objectWillChange.send()
    }

    @discardableResult
    private func applyStacks(_ next: [MediaVersions.Stack]) -> Bool {
        let validKeys = Set(next.map(MediaVersions.stackKey))
        let keptExpanded = expandedStacks.intersection(validKeys)
        if keptExpanded != expandedStacks { expandedStacks = keptExpanded }
        guard next != stacks else { return false }
        stacks = next
        rebuildLookupMaps()
        return true
    }

    private func rebuildLookupMaps() {
        var byStack: [String: MediaVersions.Stack] = [:]
        var byMember: [String: MediaVersions.Member] = [:]
        for stack in stacks where !stack.members.isEmpty {
            let keeperPath = MediaVersions.stackKey(stack)
            if byStack[keeperPath] == nil { byStack[keeperPath] = stack }
            for member in stack.members {
                let memberPath = MediaVersions.normalizedPath(member.url)
                if byStack[memberPath] == nil { byStack[memberPath] = stack }
                if byMember[memberPath] == nil { byMember[memberPath] = member }
            }
        }
        stackByPath = byStack
        memberByPath = byMember
    }

    func scheduleConfirmationIfNeeded() {
        guard let workspace, !workspace.isCaptureSession else { return }
        let pendingStacks = stacks.filter { stack in
            stack.members.contains { $0.evidence == nil }
        }
        guard !pendingStacks.isEmpty else { return }
        startConfirmation(for: pendingStacks)
    }

    func cancelConfirmation() {
        analysisGate.stop()
        confirmTask?.cancel()
        confirmTask = nil
        runID = UUID()
        confirming = false
        isPausedForBusy = false
        busyPauseDetail = nil
        let job = delayedJob
        delayedJob = nil
        job?.finish(state: .cancelled, detail: "Stopped at \(confirmedCount)/\(totalToConfirm)")
    }

    private func startConfirmation(for snapshot: [MediaVersions.Stack]) {
        cancelConfirmation()
        let total = snapshot.reduce(0) { $0 + $1.members.count }
        guard total > 0, let workspace else { return }
        let run = UUID()
        runID = run
        confirming = true
        isPausedForBusy = false
        busyPauseDetail = nil
        confirmedCount = 0
        totalToConfirm = total

        analysisGate.beginSync { [weak self] state in
            guard let self, self.runID == run, self.confirming else { return }
            self.applyBusyPauseState(state)
        }

        delayedJob = workspace.jobs.startDelayed(
            after: .milliseconds(500),
            "Confirming Clip Versions",
            kind: .analysis,
            detail: isPausedForBusy ? (busyPauseDetail ?? "Paused while playing or exporting") : "\(confirmedCount) of \(totalToConfirm)",
            isStillValid: { [weak self] in
                guard let self else { return false }
                return self.runID == run && self.confirming
            },
            cancellation: { [weak self] in
                self?.cancelConfirmation()
            }
        )
        updateJob()

        confirmTask = Task { [weak self] in
            guard let self else { return }
            var done = 0

            for stack in snapshot {
                guard !Task.isCancelled, self.runID == run else { return }
                guard await self.waitWhileBusy(run: run) else { return }
                let baseDone = done
                let confirmedStack: MediaVersions.Stack
                do {
                    let detached = Task.detached(priority: .utility) { [weak self] in
                        try await MediaVersionLocator.confirm(
                            [stack],
                            strategy: .auto,
                            cache: .shared,
                            beforePair: { [weak self] in
                                guard let self else { return }
                                _ = await self.waitWhileBusy(run: run)
                            },
                            onProgress: { [weak self] pairDone, _ in
                                Task { @MainActor [weak self] in
                                    guard let self, self.runID == run else { return }
                                    self.confirmedCount = min(total, baseDone + pairDone)
                                    self.updateJob()
                                }
                            }
                        )
                    }
                    let single = try await withTaskCancellationHandler {
                        try await detached.value
                    } onCancel: {
                        detached.cancel()
                    }
                    confirmedStack = single.first ?? stack
                } catch is CancellationError {
                    return
                } catch {
                    confirmedStack = stack
                }
                guard !Task.isCancelled, self.runID == run else { return }
                done += stack.members.count
                self.confirmedCount = min(total, done)
                self.updateJob()
                self.mergeConfirmedStack(confirmedStack)
            }

            guard !Task.isCancelled, self.runID == run else { return }
            self.finishConfirmation()
        }
    }

    private func mergeConfirmedStack(_ confirmed: MediaVersions.Stack) {
        let key = MediaVersions.stackKey(confirmed)
        guard let index = stacks.firstIndex(where: { $0.keeper == confirmed.keeper })
                ?? stacks.firstIndex(where: { MediaVersions.stackKey($0) == key }) else { return }
        let liveStack = stacks[index]
        var confirmedByPath: [String: MediaVersions.Member] = [:]
        confirmedByPath.reserveCapacity(confirmed.members.count)
        for member in confirmed.members {
            confirmedByPath[MediaVersions.normalizedPath(member.url)] = member
        }
        let mergedMembers = liveStack.members.map { liveMember -> MediaVersions.Member in
            confirmedByPath[MediaVersions.normalizedPath(liveMember.url)] ?? liveMember
        }
        let strongest = mergedMembers
            .filter(\.isConfirmed)
            .compactMap(\.evidence)
            .max(by: { $0.strength < $1.strength }) ?? .metadataOnly
        let updated = MediaVersions.Stack(
            keeper: liveStack.keeper,
            members: mergedMembers,
            evidence: strongest
        )
        if updated != liveStack {
            stacks[index] = updated
            // The keeper and the member files are unchanged, so only this stack's own entries are stale.
            for path in [key] + mergedMembers.map({ MediaVersions.normalizedPath($0.url) })
            where stackByPath[path] == liveStack {
                stackByPath[path] = updated
            }
            for (old, new) in zip(liveStack.members, mergedMembers) {
                let path = MediaVersions.normalizedPath(old.url)
                if memberByPath[path] == old { memberByPath[path] = new }
            }
        }
        workspace?.invalidateMediaLists()
    }

    private func applyBusyPauseState(_ state: BackgroundAnalysisGate.PauseState) {
        let shouldPause = state.isPaused
        let wasPaused = isPausedForBusy
        isPausedForBusy = shouldPause
        busyPauseDetail = state.statusLine
        if shouldPause {
            delayedJob?.update(
                detail: busyPauseDetail ?? "Paused while playing or exporting",
                completed: confirmedCount,
                total: totalToConfirm
            )
        } else if wasPaused {
            updateJob()
        }
    }

    private func waitWhileBusy(run: UUID) async -> Bool {
        await analysisGate.waitWhilePaused(isCurrent: { [weak self] in
            self?.runID == run
        })
    }

    private func updateJob() {
        guard let delayedJob else { return }
        let detail = isPausedForBusy
            ? (busyPauseDetail ?? "Paused while playing or exporting")
            : "\(confirmedCount) of \(totalToConfirm)"
        delayedJob.update(
            detail: detail,
            completed: confirmedCount,
            total: totalToConfirm
        )
    }

    private func finishConfirmation() {
        analysisGate.stop()
        confirming = false
        isPausedForBusy = false
        busyPauseDetail = nil
        confirmTask = nil
        let job = delayedJob
        delayedJob = nil
        job?.finish(
            state: .completed,
            detail: "Checked \(totalToConfirm) version\(totalToConfirm == 1 ? "" : "s")"
        )
    }
}
