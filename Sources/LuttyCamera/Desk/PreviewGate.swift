import Foundation
import LuttyFoundation
import os

/// Runs a few preview jobs at a time: first the picture in view, then the ones the person is coming to, then tiles, then
/// what nobody waits for. Within each, the one asked for first.
/// A job that is cancelled while it waits never starts, so scrolling past a thousand tiles costs nothing.
final class PreviewGate: Sendable {
    private struct State {
        var free: Int
        var waiting: [(gate: CancellableContinuationGate<Void>, rank: Int)] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(slots: Int) { state = OSAllocatedUnfairLock(uncheckedState: State(free: slots)) }

    private static func rank(_ size: RollPreview, _ urgency: RollUrgency) -> Int {
        switch urgency {
        case .now: size == .screen ? 0 : 2
        case .ahead: 1
        case .background: 3
        }
    }

    func run<T: Sendable>(_ size: RollPreview, _ urgency: RollUrgency, _ body: () async throws -> T) async throws -> T {
        let gate = CancellableContinuationGate<Void>()
        let runsNow = state.withLockUnchecked { state in
            guard state.free == 0 else {
                state.free -= 1
                return true
            }
            state.waiting.append((gate, Self.rank(size, urgency)))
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
                guard let first = state.waiting.map(\.rank).min(), let next = state.waiting.firstIndex(where: { $0.rank == first }) else {
                    state.free += 1
                    return nil
                }
                return state.waiting.remove(at: next).gate
            }
            // A waiter cancelled at this moment does not take its turn, so the next one gets it.
            guard let next, !next.resolve(.success(())) else { return }
        }
    }
}

/// Lets work that nobody waits for stand aside while the person waits for something.
final class RollPatience: Sendable {
    /// The items the person waits for, once for each request.
    private let waiting = OSAllocatedUnfairLock(initialState: [RollItem.ID]())

    /// Runs something the person waits for.
    func during<T: Sendable>(_ item: RollItem.ID, _ urgency: RollUrgency = .now, _ body: () async throws -> T) async throws -> T {
        guard urgency != .background else {
            try await quiet(for: item)
            return try await body()
        }
        waiting.withLock { $0.append(item) }
        defer { waiting.withLock { items in items.firstIndex(of: item).map { _ = items.remove(at: $0) } } }
        return try await body()
    }

    /// Returns when nobody waits for anything, or when it is `item` they wait for.
    func quiet(for item: RollItem.ID) async throws {
        try Task.checkCancellation()
        while waiting.withLock({ !$0.isEmpty && !$0.contains(item) }) { try await Task.sleep(for: .milliseconds(20)) }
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
