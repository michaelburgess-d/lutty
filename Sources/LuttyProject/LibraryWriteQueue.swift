import Foundation

/// Edits on their way to a project's database. One write runs at a time and a failed one goes back in line, so an
/// edit is always waiting, being written, or on disk. Cancelling a caller never cancels a write that has started.
@MainActor
public final class LibraryWriteQueue {
    /// Edits not handed to a write yet.
    public var pending = LibraryMutationBatch()
    public private(set) var inFlight: LibraryMutationBatch?

    private var running: Task<Result<Void, any Error>, Never>?
    /// Changes when another project's edits take over, so the result of an older write can't touch them.
    private var generation = 0
    private var journal: LibraryMutationBatch?

    public init() {}

    /// Nothing is waiting and nothing is being written.
    public var isIdle: Bool { running == nil && pending.isEmpty }

    /// Every edit that may not be on disk yet.
    public var unsaved: LibraryMutationBatch {
        guard var combined = inFlight else { return pending }
        combined.merge(pending)
        return combined
    }

    /// Writes what is pending once any write already running has finished. Throws when this write fails; its edits
    /// are then pending again, under anything newer.
    public func write(_ save: @escaping @Sendable (LibraryMutationBatch) async throws -> Void) async throws {
        let owner = generation
        await waitForRunningWrite()
        guard owner == generation, !pending.isEmpty else { return }
        let batch = pending
        pending = LibraryMutationBatch()
        inFlight = batch
        let task = Task { @MainActor () -> Result<Void, any Error> in
            let result: Result<Void, any Error>
            do {
                try await save(batch)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            self.finish(batch, with: result, owner: owner)
            return result
        }
        running = task
        try await task.value.get()
    }

    /// Returns when no write is running. A write clears itself before its task ends, so this never spins.
    public func waitForRunningWrite() async {
        while let running { _ = await running.value }
    }

    private func finish(_ batch: LibraryMutationBatch, with result: Result<Void, any Error>, owner: Int) {
        guard owner == generation else { return }
        running = nil
        inFlight = nil
        switch result {
        case .success:
            journal?.merge(batch)
        case .failure:
            var restored = batch
            restored.merge(pending)
            pending = restored
        }
    }

    /// Drops everything and starts again, for a different project. `pending` is what that project still has to write.
    public func reset(pending: LibraryMutationBatch = LibraryMutationBatch()) {
        generation += 1
        running = nil
        inFlight = nil
        journal = nil
        self.pending = pending
    }

    // MARK: - Changes made during a copy

    /// Starts remembering every edit, so the ones made while the project is copied can follow it.
    public func beginJournal() { journal = LibraryMutationBatch() }

    /// Every edit since `beginJournal()`, on disk or not.
    public var journaled: LibraryMutationBatch {
        var all = journal ?? LibraryMutationBatch()
        all.merge(unsaved)
        return all
    }

    public func endJournal() { journal = nil }
}
