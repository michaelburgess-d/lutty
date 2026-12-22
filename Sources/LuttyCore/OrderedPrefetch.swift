import os

/// Overlaps a producer with its consumer. `produce` runs in a child task, at most `depth` elements ahead,
/// until it returns nil; `consume` sees the elements in order on the caller's isolation.
///
/// A producer error is thrown after the elements before it have been consumed, as a serial loop would.
/// When `consume` throws or the caller is cancelled, the producer is cancelled. The call returns only once
/// the producer has stopped, so no work or decoded frame outlives it.
package func withOrderedPrefetch<Element: Sendable>(
    depth: Int, isolation: isolated (any Actor)? = #isolation,
    produce: @escaping @Sendable () async throws -> Element?,
    consume: (Element) async throws -> Void
) async throws {
    let channel = PrefetchChannel<Element>(depth: depth)
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { await channel.fill(from: produce) }
        defer {
            channel.close()
            group.cancelAll()
        }
        while let element = try await channel.next() {
            try await consume(element)
        }
    }
}

/// Single producer, single consumer. A slot is reserved before producing, so at most `depth` elements exist
/// besides the one being consumed.
private final class PrefetchChannel<Element: Sendable>: Sendable {
    private struct State {
        var items: [Result<Element?, any Error>] = []
        var closed = false
        var producer: CheckedContinuation<Bool, Never>?
        var consumer: CheckedContinuation<Result<Element?, any Error>, Never>?
    }

    private let depth: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(depth: Int) {
        precondition(depth > 0)
        self.depth = depth
    }

    func fill(from produce: @Sendable () async throws -> Element?) async {
        while await reserve() {
            do {
                let element = try await produce()
                send(.success(element))
                if element == nil { return }
            } catch {
                send(.failure(error))
                return
            }
        }
    }

    func next() async throws -> Element? {
        let result = await withCheckedContinuation { continuation in
            let ready: (Result<Element?, any Error>, CheckedContinuation<Bool, Never>?)? = state.withLock { state in
                guard !state.items.isEmpty else {
                    state.consumer = continuation
                    return nil
                }
                defer { state.producer = nil }
                return (state.items.removeFirst(), state.producer)
            }
            if let ready {
                ready.1?.resume(returning: true)
                continuation.resume(returning: ready.0)
            }
        }
        return try result.get()
    }

    /// Called after the consumer has stopped, so no consumer can be waiting.
    func close() {
        let producer = state.withLock { state in
            defer { state.producer = nil }
            state.closed = true
            state.items.removeAll()
            return state.producer
        }
        producer?.resume(returning: false)
    }

    private func reserve() async -> Bool {
        await withCheckedContinuation { continuation in
            let ready: Bool? = state.withLock { state in
                if state.closed { return false }
                if state.items.count < depth { return true }
                state.producer = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    private func send(_ result: Result<Element?, any Error>) {
        let consumer = state.withLock { state in
            guard !state.closed else { return nil as CheckedContinuation<Result<Element?, any Error>, Never>? }
            if let consumer = state.consumer {
                state.consumer = nil
                return consumer
            }
            state.items.append(result)
            return nil
        }
        consumer?.resume(returning: result)
    }
}
