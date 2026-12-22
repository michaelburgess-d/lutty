import Foundation
import LuttyTestSupport
import os
import Testing
@testable import LuttyCore

@Suite("Ordered analysis", .fastTest, .timeLimit(.minutes(1)))
struct OrderedAnalysisTests {
    private struct Stop: Error, Equatable { let id: Int }

    private final class Counter: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (next: 0, running: 0, peak: 0))
        func take(_ count: Int) -> Int? {
            state.withLock { state in
                guard state.next < count else { return nil }
                defer { state.next += 1 }
                return state.next
            }
        }
        func enter() { state.withLock { $0.running += 1; $0.peak = max($0.peak, $0.running) } }
        func leave() { state.withLock { $0.running -= 1 } }
        var taken: Int { state.withLock { $0.next } }
        var running: Int { state.withLock { $0.running } }
        var peak: Int { state.withLock { $0.peak } }
    }

    @Test func consumesInOrderWithinTheLimit() async throws {
        let counter = Counter()
        var seen: [Int] = []
        try await withOrderedAnalysis(limit: 3) { () -> Int? in
            counter.take(60)
        } analyse: { (value: Int) -> Int in
            counter.enter()
            defer { counter.leave() }
            // Later items finish first.
            try await Task.sleep(for: .milliseconds(3 - value % 3))
            return value * 10
        } consume: { value in
            #expect(counter.taken <= value / 10 + 4)
            seen.append(value)
            return true
        }
        #expect(seen == (0..<60).map { $0 * 10 })
        #expect(counter.peak <= 3)
    }

    @Test func throwsTheFirstErrorInItemOrder() async {
        let counter = Counter()
        var seen: [Int] = []
        await #expect(throws: Stop(id: 4)) {
            try await withOrderedAnalysis(limit: 4) { () -> Int? in
                counter.take(20)
            } analyse: { (value: Int) -> Int in
                if value == 5 { throw Stop(id: 5) }
                if value == 4 {
                    try await Task.sleep(for: .milliseconds(20))
                    throw Stop(id: 4)
                }
                return value
            } consume: { value in
                seen.append(value)
                return true
            }
        }
        #expect(seen == [0, 1, 2, 3])
    }

    @Test func readErrorArrivesAfterEarlierItems() async {
        let counter = Counter()
        var seen: [Int] = []
        await #expect(throws: Stop(id: 3)) {
            try await withOrderedAnalysis(limit: 3) { () -> Int? in
                let value = counter.take(20)
                if value == 3 { throw Stop(id: 3) }
                return value
            } analyse: { (value: Int) -> Int in
                try await Task.sleep(for: .milliseconds(2))
                return value
            } consume: { value in
                seen.append(value)
                return true
            }
        }
        #expect(seen == [0, 1, 2])
    }

    @Test func stoppingLeavesNothingRunning() async throws {
        let counter = Counter()
        var seen: [Int] = []
        try await withOrderedAnalysis(limit: 3) { () -> Int? in
            counter.take(.max)
        } analyse: { (value: Int) -> Int in
            counter.enter()
            defer { counter.leave() }
            try? await Task.sleep(for: .milliseconds(5))
            return value
        } consume: { value in
            seen.append(value)
            return value < 2
        }
        #expect(seen == [0, 1, 2])
        #expect(counter.running == 0)
        let taken = counter.taken
        try await Task.sleep(for: .milliseconds(20))
        #expect(counter.taken == taken)
    }

    @Test func cancellationStopsTheRun() async {
        let counter = Counter()
        let task = Task {
            try await withOrderedAnalysis(limit: 2) { () -> Int? in
                try Task.checkCancellation()
                return counter.take(.max)
            } analyse: { (value: Int) -> Int in
                try await Task.sleep(for: .milliseconds(1))
                return value
            } consume: { _ in true }
        }
        while counter.taken < 3 { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(counter.running == 0)
    }

    @Test func readAheadKeepsOrderAndDelaysErrors() async throws {
        let counter = Counter()
        let items = ReadAhead { () -> Int? in
            let value = counter.take(5)
            if value == 3 { throw Stop(id: 3) }
            return value
        }
        for expected in 0..<3 {
            let value = try await items.next { value in value }
            #expect(value == expected)
        }
        await #expect(throws: Stop(id: 3)) { _ = try await items.next { value in value } }

        let short = ReadAhead { () -> Int? in nil }
        #expect(try await short.next { value in value } == nil)
        #expect(try await short.next { value in value } == nil)
    }

    @Test func concurrentRowsCoverEveryRowOnce() {
        for count in [0, 1, 2, 7, 64, 361] {
            var hits = [Int](repeating: 0, count: count)
            hits.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let hits = buffer
                concurrentRows(count) { rows in
                    for row in rows { hits[row] += 1 }
                }
            }
            #expect(hits.allSatisfy { $0 == 1 })
        }
    }
}
