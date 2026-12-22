import Foundation
import LuttyFoundation
import os

/// Runs a few preview jobs at a time, in the order they were asked for, with large previews before tiles.
/// A job that is cancelled while it waits never starts, so scrolling past a thousand tiles costs nothing.
final class PreviewGate: Sendable {
    private struct State {
        var free: Int
        var waiting: [(gate: CancellableContinuationGate<Void>, size: RollPreview)] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(slots: Int) { state = OSAllocatedUnfairLock(uncheckedState: State(free: slots)) }

    func run<T: Sendable>(_ size: RollPreview, _ body: () async throws -> T) async throws -> T {
        let gate = CancellableContinuationGate<Void>()
        let runsNow = state.withLockUnchecked { state in
            guard state.free == 0 else {
                state.free -= 1
                return true
            }
            state.waiting.append((gate, size))
            return false
        }
        if !runsNow {
            try await withTaskCancellationHandler { try await gate.wait() } onCancel: {
                gate.cancel()
                state.withLockUnchecked { $0.waiting.removeAll { $0.gate === gate } }
            }
        }
        defer { release() }
        try Task.checkCancellation()
        return try await body()
    }

    private func release() {
        while true {
            let next = state.withLockUnchecked { state -> CancellableContinuationGate<Void>? in
                guard !state.waiting.isEmpty else {
                    state.free += 1
                    return nil
                }
                return state.waiting.remove(at: state.waiting.firstIndex { $0.size == .screen } ?? 0).gate
            }
            // A waiter cancelled at this moment does not take its turn, so the next one gets it.
            guard let next, !next.resolve(.success(())) else { return }
        }
    }
}

/// Previews seen in this session. Memory only, and macOS may empty it at any time.
final class PreviewMemory: @unchecked Sendable {
    private let cache = NSCache<NSString, NSData>()

    init(limit: Int = 96 << 20) { cache.totalCostLimit = limit }

    subscript(_ id: RollItem.ID, _ size: RollPreview) -> Data? {
        get { cache.object(forKey: Self.key(id, size)) as Data? }
        set {
            guard let newValue else { return cache.removeObject(forKey: Self.key(id, size)) }
            cache.setObject(newValue as NSData, forKey: Self.key(id, size), cost: newValue.count)
        }
    }

    private static func key(_ id: RollItem.ID, _ size: RollPreview) -> NSString { "\(size)/\(id)" as NSString }
}
