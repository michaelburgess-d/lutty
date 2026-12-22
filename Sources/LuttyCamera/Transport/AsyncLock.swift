import Foundation
import os

/// A first-come, first-served async lock whose release needs no `await`, so it can sit in a `defer`.
/// Waiting ignores cancellation: the sequences it protects must finish what they started.
final class AsyncLock: Sendable {
    /// Buttons and settings go first. Live view and bulk reads take turns, so neither starves the other.
    enum Priority: Int { case control, live, bulk }

    private struct State {
        var held = false
        var lastShared = Priority.bulk
        var waiting: [[CheckedContinuation<Void, Never>]] = [[], [], []]
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var waitingCount: Int { state.withLockUnchecked { $0.waiting.reduce(0) { $0 + $1.count } } }

    func acquire(_ priority: Priority = .control) async {
        await withCheckedContinuation { continuation in
            let runsNow = state.withLockUnchecked { state in
                if state.held {
                    state.waiting[priority.rawValue].append(continuation)
                    return false
                }
                state.held = true
                if priority != .control { state.lastShared = priority }
                return true
            }
            if runsNow { continuation.resume() }
        }
    }

    func release() {
        let next = state.withLockUnchecked { state -> CheckedContinuation<Void, Never>? in
            let order: [Priority] = state.lastShared == .live ? [.control, .bulk, .live] : [.control, .live, .bulk]
            for priority in order where !state.waiting[priority.rawValue].isEmpty {
                if priority != .control { state.lastShared = priority }
                return state.waiting[priority.rawValue].removeFirst()
            }
            state.held = false
            return nil
        }
        next?.resume()
    }
}

/// Serialises every command on one link.
final class CommandLane: Sendable {
    let transport: any CameraTransport
    private let lock = AsyncLock()

    init(_ transport: any CameraTransport) { self.transport = transport }

    func send(_ command: PTPCommand, data: Data? = nil, priority: AsyncLock.Priority = .control) async throws -> PTPReply {
        await lock.acquire(priority)
        defer { lock.release() }
        return try await transport.transact(command, data: data)
    }
}
