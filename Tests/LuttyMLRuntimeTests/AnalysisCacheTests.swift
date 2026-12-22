import Foundation
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AnalysisCacheTests {
    @Test func keysIncludeAllInputs() throws {
        let fixture = try AnalysisFixture()
        let source = try fixture.fingerprint()
        let alias = fixture.root.appending(path: "source-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.source)
        #expect(SourceFingerprint(alias) == source)
        #expect(SourceFingerprint(fixture.root) == nil)
        let encoded = try JSONEncoder().encode(source)
        let decoded = try JSONDecoder().decode(SourceFingerprint.self, from: encoded)
        #expect(decoded == source)

        let parameters = ["first": 1, "second": 2]
        let key = try fixture.key(parameters: parameters)
        #expect(try key == fixture.key(parameters: ["second": 2, "first": 1]))
        let changedKeys = try [
            fixture.key(feature: "shots.detect", parameters: parameters),
            fixture.key(model: "other-model", parameters: parameters),
            fixture.key(version: "2", parameters: parameters),
            fixture.key(parameters: ["first": 2, "second": 2]),
            fixture.key(parameters: parameters, schema: 2),
        ]
        #expect(Set(changedKeys + [key]).count == 6)

        let cache = AnalysisCache(directory: fixture.cacheDirectory)
        try cache.put(Data([1]), for: key)
        #expect(try cache.get([key]).hits == [key: Data([1])])
        try Data("source, edited".utf8).write(to: fixture.source)
        let changedSource = try fixture.fingerprint()
        #expect(changedSource != source)
        let changedSourceKey = try fixture.key(source: changedSource, parameters: parameters)
        #expect(try cache.get(changedKeys + [changedSourceKey]).hits.isEmpty)
    }

    @Test func evictsLeastRecentlyUsedAndRejectsOversizedWrites() throws {
        let fixture = try AnalysisFixture()
        let cache = AnalysisCache(directory: fixture.cacheDirectory, byteLimit: 4)
        let keys = try (0..<4).map { try fixture.key($0) }
        let data = Data([1, 2])
        try cache.put(data, for: keys[0])
        try cache.put(data, for: keys[1])
        #expect(try cache.get([keys[0]]).hits == [keys[0]: data])
        try cache.put(data, for: keys[2])
        #expect(try cache.get(keys).hits == [keys[0]: data, keys[2]: data])
        #expect(throws: (any Error).self) {
            try cache.put(Data(repeating: 0, count: 5), for: keys[0])
        }
        #expect(try cache.get([keys[0]]).hits == [keys[0]: data])
        #expect(try cache.stats().bytes == 4)

        // A batch counts what it replaces, leaves out what can't fit, and evicts the oldest.
        try cache.put([
            (keys[0], Data([3])),
            (keys[1], Data(repeating: 0, count: 5)),
            (keys[3], data),
        ], generation: cache.generation())
        #expect(try cache.get(keys).hits == [keys[0]: Data([3]), keys[3]: data])
        #expect(try cache.stats().bytes == 3)

        // Many small entries make room for a large one, and no more of them go than needed.
        let crowded = try AnalysisFixture()
        let small = try (0..<600).map { try crowded.key($0) }
        let many = AnalysisCache(directory: crowded.cacheDirectory, byteLimit: 600)
        try many.put(small.map { (key: $0, payload: Data([1])) }, generation: many.generation())
        // The oldest entry becomes the newest, so eviction starts at the second.
        _ = try many.get([small[0]])
        let large = try crowded.key(feature: "shots.detect")
        try many.put(Data(repeating: 2, count: 520), for: large)
        #expect(try many.contains(small + [large]) == Set(small.suffix(79) + [small[0], large]))
        #expect(try many.stats().bytes == 600)
    }

    @Test func clearFencesAnOutstandingWrite() async throws {
        let fixture = try AnalysisFixture()
        let first = AnalysisCache(directory: fixture.cacheDirectory)
        let second = AnalysisCache(directory: fixture.cacheDirectory)
        let key = try fixture.key(1)
        let other = try fixture.key(2)
        let before = try first.get([key, other])
        try first.put([(key, Data([1]))], generation: before.generation)
        #expect(try second.clear(feature: key.featureID) == 1)
        try first.put(Data([1]), for: key, generation: before.generation)
        try first.put([(key, Data([1])), (other, Data([3]))], generation: before.generation)
        let after = try second.get([key, other])
        #expect(after.hits.isEmpty)
        #expect(after.generation != before.generation)
        try first.put(Data([2]), for: key, generation: after.generation)
        try first.put([(other, Data([3]))], generation: after.generation)
        #expect(try second.get([key, other]).hits == [key: Data([2]), other: Data([3])])

        // A clear that finds nothing still counts: the scan may have started before it.
        #expect(try second.clear() == 2)
        let scan = try first.generation()
        #expect(try second.clear(feature: key.featureID) == 0)
        try first.put([(key, Data([1]))], generation: scan)
        #expect(try first.get([key]).hits.isEmpty)

        // A batch that took too long publishes nothing.
        #expect(throws: CancellationError.self) {
            try first.put([(key, Data([1]))], generation: first.generation(),
                          deadline: ContinuousClock.now.advanced(by: .milliseconds(-1)))
        }
        #expect(try first.get([key]).hits.isEmpty)

        // The same through the scheduler: a job that was running keeps its result to itself.
        let scheduler = AnalysisScheduler(cache: first, initialResourceState: SystemResourceState(),
                                          observeSystemNotifications: false)
        let request = AnalysisJobRequest(cacheKey: key, title: "Mask", featureID: key.featureID, sourceURL: fixture.source,
                                         modelID: "test-model", weightClass: .light, priority: .interactive)
        let started = Gate(), finish = Gate()
        let job = Task {
            try await scheduler.submitCached(request) { _ in
                started.open()
                await finish.wait()
                return Data([4])
            }
        }
        await started.wait()
        _ = try second.clear()
        finish.open()
        #expect(try await job.value == Data([4]))
        #expect(try first.stats().entries == 0)
    }
}
