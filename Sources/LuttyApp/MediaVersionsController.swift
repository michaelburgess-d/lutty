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
    @Published private(set) var stacks: [MediaVersions.Stack] = []
    @Published var expandedStacks: Set<String> = []
    @Published private(set) var confirming = false
    @Published private(set) var confirmedCount = 0
    @Published private(set) var totalToConfirm = 0

    private var stackByPath: [String: MediaVersions.Stack] = [:]
    private var memberByPath: [String: MediaVersions.Member] = [:]
    private nonisolated(unsafe) var confirmTask: Task<Void, Never>?
    private nonisolated(unsafe) var jobDelay: Task<Void, Never>?
    private var jobID: UUID?
    private var runID = UUID()
    private var subscriptions: Set<AnyCancellable> = []

    init(workspace: Workspace) {
        self.workspace = workspace
        workspace.$media
            .sink { [weak self] urls in
                MainActor.assumeIsolated { self?.mediaChanged(urls) }
            }
            .store(in: &subscriptions)
    }

    deinit {
        confirmTask?.cancel()
        jobDelay?.cancel()
    }

    // MARK: - Lookup

    func stack(for url: URL) -> MediaVersions.Stack? {
        stackByPath[MediaVersions.normalizedPath(url)]
    }

    func member(for url: URL) -> MediaVersions.Member? {
        memberByPath[MediaVersions.normalizedPath(url)]
    }

    func isKeeper(_ url: URL) -> Bool {
        guard let stack = stack(for: url) else { return false }
        return MediaVersions.stackKey(stack) == MediaVersions.normalizedPath(url)
    }

    func confirmedTrimMembers(in stack: MediaVersions.Stack) -> [MediaVersions.Member] {
        stack.members.filter { $0.isConfirmedTrim && $0.range?.isValid == true }
    }

    func tiles(for order: [URL], stacksEnabled override: Bool? = nil) -> [MediaVersionTile] {
        MediaVersions.tiles(
            order: order,
            stacks: stacks,
            stacksEnabled: override ?? stacksEnabled,
            expanded: expandedStacks
        )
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
        rebuildCandidates()
        scheduleConfirmationIfNeeded()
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
        rebuildCandidates()
    }

    private func rebuildCandidates() {
        guard let workspace else { return }
        let previousSignature = stackMembershipSignature(stacks)
        let mediaSet = Set(workspace.media)
        let folderCatalog = workspace.mediaCatalog.entries.filter { mediaSet.contains($0.key) }
        let candidates = MediaVersions.candidates(folderCatalog)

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
        applyStacks(merged)
    }

    private func applyStacks(_ next: [MediaVersions.Stack]) {
        let validKeys = Set(next.map(MediaVersions.stackKey))
        let keptExpanded = expandedStacks.intersection(validKeys)
        if keptExpanded != expandedStacks { expandedStacks = keptExpanded }
        guard next != stacks else { return }
        stacks = next
        rebuildLookupMaps()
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
        confirmTask?.cancel()
        confirmTask = nil
        jobDelay?.cancel()
        jobDelay = nil
        runID = UUID()
        confirming = false
        if let jobID, let workspace {
            workspace.jobs.finish(jobID, state: .cancelled, detail: "Stopped at \(confirmedCount)/\(totalToConfirm)")
        }
        jobID = nil
    }

    private func startConfirmation(for snapshot: [MediaVersions.Stack]) {
        cancelConfirmation()
        let total = snapshot.reduce(0) { $0 + $1.members.count }
        guard total > 0 else { return }
        let run = UUID()
        runID = run
        confirming = true
        confirmedCount = 0
        totalToConfirm = total

        jobDelay = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.registerJob(run: run)
        }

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
        guard let index = stacks.firstIndex(where: { MediaVersions.stackKey($0) == key }) else { return }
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
        var updated = stacks
        updated[index] = MediaVersions.Stack(
            keeper: liveStack.keeper,
            members: mergedMembers,
            evidence: strongest
        )
        applyStacks(updated)
        workspace?.invalidateMediaLists()
    }

    private func waitWhileBusy(run: UUID) async -> Bool {
        var wasPaused = false
        while let workspace,
              workspace.playing || workspace.exporting
                  || workspace.exportJobs.contains(where: { $0.status == .rendering }) {
            wasPaused = true
            if let jobID {
                workspace.jobs.update(jobID, detail: "Paused while playing or exporting",
                                      completed: confirmedCount, total: totalToConfirm)
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, runID == run else { return false }
        }
        if wasPaused {
            updateJob()
        }
        return true
    }

    private func registerJob(run: UUID) {
        guard run == runID, confirming, jobID == nil, let workspace else { return }
        jobID = workspace.jobs.start(
            "Confirming Clip Versions",
            kind: .analysis,
            detail: "\(confirmedCount) of \(totalToConfirm)"
        ) { [weak self] in
            self?.cancelConfirmation()
        }
        updateJob()
    }

    private func updateJob() {
        guard let jobID, let workspace else { return }
        workspace.jobs.update(
            jobID,
            detail: "\(confirmedCount) of \(totalToConfirm)",
            completed: confirmedCount,
            total: totalToConfirm
        )
    }

    private func finishConfirmation() {
        confirming = false
        jobDelay?.cancel()
        jobDelay = nil
        confirmTask = nil
        if let jobID, let workspace {
            workspace.jobs.finish(jobID, state: .completed, detail: "Checked \(totalToConfirm) version\(totalToConfirm == 1 ? "" : "s")")
        }
        jobID = nil
    }
}
