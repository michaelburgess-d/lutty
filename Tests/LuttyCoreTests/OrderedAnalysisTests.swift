import Foundation
import LuttyTestSupport
import os
import Testing
@testable import LuttyCore

@Suite("Ordered analysis and prefetch", .fastTest, .timeLimit(.minutes(1)))
struct OrderedAnalysisTests {
    private struct Stop: Error, Equatable { let id: Int }

    /// Hands out 0, 1, 2… and tracks the work on them, so a test can hold one item back until another has got far enough.
    private final class Work: Sendable {
        private struct State { var next = 0, running = 0, peak = 0; var reached: Set<Int> = [] }
        private let state = OSAllocatedUnfairLock(initialState: State())

        func take(_ count: Int = .max) -> Int? {
            state.withLock { state in
                guard state.next < count else { return nil }
                defer { state.next += 1 }
                return state.next
            }
        }
        var taken: Int { state.withLock { $0.next } }
        var running: Int { state.withLock { $0.running } }
        var peak: Int { state.withLock { $0.peak } }

        func enter() { state.withLock { $0.running += 1; $0.peak = max($0.peak, $0.running) } }
        func leave() { state.withLock { $0.running -= 1 } }

        func reach(_ item: Int) { state.withLock { _ = $0.reached.insert(item) } }
        func wait(for item: Int) async throws {
            while !state.withLock({ $0.reached.contains(item) }) {
                try Task.checkCancellation()
                await Task.yield()
            }
        }

        /// Work that only cancelling ends, and that takes a moment to wind down.
        func runUntilCancelled(as item: Int) async throws {
            enter()
            reach(item)
            defer { leave() }
            do { try await Task.sleep(for: .seconds(3_600)) } catch {
                for _ in 0..<200 { await Task.yield() }
                throw error
            }
        }
    }

    @Test func analysisKeepsItsOrderAndLimit() async throws {
        let work = Work()
        var seen: [Int] = []
        try await withOrderedAnalysis(limit: 3) { () -> Int? in
            work.take(60)
        } analyse: { (value: Int) -> Int in
            work.enter()
            defer { work.leave(); work.reach(value) }
            // In each three, the last to be read finishes first.
            if value % 3 < 2 { try await work.wait(for: value + 1) }
            return value * 10
        } consume: { value in
            #expect(work.taken <= value / 10 + 4)
            seen.append(value)
            return true
        }
        #expect(seen == (0..<60).map { $0 * 10 })
        #expect(work.peak == 3)
    }

    @Test func prefetchKeepsItsOrderAndDepth() async throws {
        let work = Work()
        var seen: [Int] = []
        try await withOrderedPrefetch(depth: 3) { () -> Int? in
            let value = work.take(50)
            if let value { work.reach(value) }
            return value
        } consume: { value in
            // Three elements are made ready while this one is in use, and no more.
            try await work.wait(for: min(value + 3, 49))
            #expect(work.taken <= value + 4)
            seen.append(value)
        }
        #expect(seen == Array(0..<50))
    }

    @Test func anErrorArrivesAfterTheItemsBeforeIt() async {
        let analysing = Work()
        var analysed: [Int] = []
        await #expect(throws: Stop(id: 4)) {
            try await withOrderedAnalysis(limit: 4) { () -> Int? in
                analysing.take(20)
            } analyse: { (value: Int) -> Int in
                if value == 5 {
                    analysing.reach(5)
                    throw Stop(id: 5)
                }
                if value == 4 {
                    try await analysing.wait(for: 5)
                    throw Stop(id: 4)
                }
                return value
            } consume: { value in
                analysed.append(value)
                return true
            }
        }
        #expect(analysed == [0, 1, 2, 3])

        let reading = Work()
        var read: [Int] = []
        await #expect(throws: Stop(id: 3)) {
            try await withOrderedAnalysis(limit: 3) { () -> Int? in
                let value = reading.take(20)
                if value == 3 {
                    reading.reach(3)
                    throw Stop(id: 3)
                }
                return value
            } analyse: { (value: Int) -> Int in
                if value == 2 { try await reading.wait(for: 3) }
                return value
            } consume: { value in
                read.append(value)
                return true
            }
        }
        #expect(read == [0, 1, 2])

        let producing = Work()
        var consumed: [Int] = []
        await #expect(throws: Stop(id: 5)) {
            try await withOrderedPrefetch(depth: 3) { () -> Int? in
                let value = producing.take(10)
                if value == 5 {
                    producing.reach(5)
                    throw Stop(id: 5)
                }
                return value
            } consume: { value in
                if value == 4 { try await producing.wait(for: 5) }
                consumed.append(value)
            }
        }
        #expect(consumed == [0, 1, 2, 3, 4])
    }

    @Test func stoppingWaitsForTheWorkStillRunning() async {
        let analysing = Work()
        var seen: [Int] = []
        await #expect(throws: Never.self) {
            try await withOrderedAnalysis(limit: 3) { () -> Int? in
                analysing.take()
            } analyse: { (value: Int) -> Int in
                if value > 2 { try await analysing.runUntilCancelled(as: value) }
                if value == 2 { try await analysing.wait(for: 3) }
                return value
            } consume: { value in
                seen.append(value)
                return value < 2
            }
        }
        #expect(seen == [0, 1, 2])
        #expect(analysing.running == 0)

        let producing = Work()
        await #expect(throws: Stop(id: 2)) {
            try await withOrderedPrefetch(depth: 2) { () -> Int? in
                let value = producing.take() ?? 0
                if value > 2 { try await producing.runUntilCancelled(as: value) }
                return value
            } consume: { value in
                guard value == 2 else { return }
                try await producing.wait(for: 3)
                throw Stop(id: 2)
            }
        }
        #expect(producing.running == 0)
    }

    @Test func cancellingTheCallerStopsTheRun() async throws {
        let analysing = Work()
        let analysis = Task {
            try await withOrderedAnalysis(limit: 2) { () -> Int? in
                analysing.take()
            } analyse: { (value: Int) -> Int in
                if value > 2 { try await analysing.runUntilCancelled(as: value) }
                return value
            } consume: { _ in true }
        }
        try await analysing.wait(for: 3)
        analysis.cancel()
        await #expect(throws: CancellationError.self) { try await analysis.value }
        #expect(analysing.running == 0)

        let producing = Work()
        let prefetch = Task {
            try await withOrderedPrefetch(depth: 2) { () -> Int? in
                let value = producing.take() ?? 0
                if value > 2 { try await producing.runUntilCancelled(as: value) }
                return value
            } consume: { _ in }
        }
        try await producing.wait(for: 3)
        prefetch.cancel()
        await #expect(throws: CancellationError.self) { try await prefetch.value }
        #expect(producing.running == 0)
    }
}
