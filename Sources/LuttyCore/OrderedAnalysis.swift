import Dispatch
import Foundation

/// Overlaps a serial reader, stateless per-item analysis and an ordered consumer.
///
/// `read` runs one call at a time, in order, until it returns nil. `analyse` runs for several items at once, so it
/// must depend only on its input. `consume` sees the results in read order, one at a time, on the caller's
/// isolation, and stops the run by returning false. At most `limit` items exist between `read` and `consume`.
///
/// The first error in item order is thrown once the items before it are consumed, as a serial loop would.
/// The call returns only when every child task has stopped.
package func withOrderedAnalysis<Input: Sendable, Output: Sendable>(
    limit: Int, isolation: isolated (any Actor)? = #isolation,
    read: @escaping @Sendable () async throws -> Input?,
    analyse: @escaping @Sendable (Input) async throws -> Output,
    consume: (Output) async throws -> Bool
) async throws {
    precondition(limit > 0)
    try await withThrowingTaskGroup(of: OrderedAnalysisEvent<Input, Output>.self) { group in
        defer { group.cancelAll() }
        var ready: [Int: Result<Output, any Error>] = [:]
        var nextRead = 0
        var nextConsumed = 0
        var isReading = false
        var reachedEnd = false

        while true {
            if !isReading, !reachedEnd, nextRead - nextConsumed < limit {
                isReading = true
                group.addTask {
                    do { return .read(.success(try await read())) } catch { return .read(.failure(error)) }
                }
            }
            guard let event = try await group.next() else { return }
            switch event {
            case .read(.success(.none)):
                isReading = false
                reachedEnd = true
            case .read(.success(.some(let input))):
                isReading = false
                let index = nextRead
                nextRead += 1
                group.addTask {
                    do { return .analysed(index, .success(try await analyse(input))) } catch {
                        return .analysed(index, .failure(error))
                    }
                }
            case .read(.failure(let error)):
                isReading = false
                reachedEnd = true
                ready[nextRead] = .failure(error)
                nextRead += 1
            case .analysed(let index, let result):
                ready[index] = result
            }
            while let result = ready.removeValue(forKey: nextConsumed) {
                nextConsumed += 1
                guard try await consume(result.get()) else { return }
            }
        }
    }
}

private enum OrderedAnalysisEvent<Input: Sendable, Output: Sendable>: Sendable {
    case read(Result<Input?, any Error>)
    case analysed(Int, Result<Output, any Error>)
}

/// Reads one item ahead while the current one is processed. Calls to `next` must not overlap.
///
/// An error from reading ahead is thrown by the call that would have read that item.
package actor ReadAhead<Item: Sendable> {
    private let read: @Sendable () async throws -> Item?
    private var pending: Result<Item?, any Error>?

    package init(_ read: @escaping @Sendable () async throws -> Item?) {
        self.read = read
    }

    /// The processed next item, or nil at the end.
    package func next<Output: Sendable>(
        _ process: @Sendable (Item) async throws -> Output
    ) async throws -> Output? {
        let current: Result<Item?, any Error>
        if let pending {
            current = pending
        } else {
            current = await Self.result(of: read)
        }
        pending = nil
        guard let item = try current.get() else {
            pending = .success(nil)
            return nil
        }
        async let following = Self.result(of: read)
        let output = try await process(item)
        pending = await following
        return output
    }

    private static func result(of read: @Sendable () async throws -> Item?) async -> Result<Item?, any Error> {
        do { return .success(try await read()) } catch { return .failure(error) }
    }
}

/// Runs `body` over the rows `0..<count`, split across at most half the cores. Rows must be independent.
package func concurrentRows(_ count: Int, _ body: @Sendable (Range<Int>) -> Void) {
    let bands = min(count, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    guard bands > 1 else {
        if count > 0 { body(0..<count) }
        return
    }
    DispatchQueue.concurrentPerform(iterations: bands) { band in
        body(band * count / bands..<(band + 1) * count / bands)
    }
}
