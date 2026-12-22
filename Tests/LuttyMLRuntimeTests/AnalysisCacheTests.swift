import CryptoKit
import Foundation
import SQLite3
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AnalysisCacheTests {
    @Test func keysIncludeAllInputs() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let alias = fixture.root.appending(path: "source-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.source)
        #expect(SourceFingerprint(alias) == source)
        #expect(SourceFingerprint(fixture.root) == nil)
        let encoded = try JSONEncoder().encode(source)
        let decoded = try JSONDecoder().decode(SourceFingerprint.self, from: encoded)
        #expect(decoded == source)

        let key = try makeKey(source, parameters: ["first": 1, "second": 2])
        let reordered = try makeKey(source, parameters: ["second": 2, "first": 1])
        #expect(key == reordered)
        #expect(key.digest.count == 64)
        #expect(key.digest.allSatisfy { "0123456789abcdef".contains($0) })
        let changedKeys = try [
            makeKey(source, feature: "shots.detect", parameters: ["first": 1, "second": 2]),
            makeKey(source, model: "other-model", parameters: ["first": 1, "second": 2]),
            makeKey(source, version: "2", parameters: ["first": 1, "second": 2]),
            makeKey(source, parameters: ["first": 2, "second": 2]),
            makeKey(source, parameters: ["first": 1, "second": 2], schema: 2)
        ]
        #expect(Set(changedKeys + [key]).count == 6)

        let cache = AnalysisCache(directory: fixture.directory)
        try cache.put(Data([1]), for: key)
        try Data([0, 1]).write(to: fixture.source)
        let changedSource = try fixture.fingerprint()
        #expect(changedSource != source)
        let changedSourceKey = try makeKey(changedSource, parameters: ["first": 1, "second": 2])
        #expect(try cache.get(changedKeys + [changedSourceKey]).hits.isEmpty)
    }

    @Test func validatesPayloadsAndClearsOnlyMatchingRows() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let bad = try makeKey(source)
        let good = try makeKey(source, parameters: ["sample": 2])
        let empty = try makeKey(source, feature: "shots.detect")
        let cache = AnalysisCache(directory: fixture.directory)
        try cache.put(Data([1, 2]), for: bad)
        try cache.put(Data([3, 4]), for: good)
        try cache.put(Data(), for: empty)
        #expect(try cache.get([bad, good, empty, good]).hits == [bad: Data([1, 2]), good: Data([3, 4]), empty: Data()])

        try runSQL("UPDATE entries SET payload = x'FFFF' WHERE digest = '\(bad.digest)'", at: fixture.database)
        #expect(try cache.get([bad, good, empty]).hits == [good: Data([3, 4]), empty: Data()])
        let stats = try cache.stats(feature: good.featureID)
        #expect(stats.entries == 1)
        #expect(stats.bytes == 2)
        #expect(stats.limit == 4 << 30)
        let unrelated = fixture.directory.appending(path: "unrelated")
        try Data([9]).write(to: unrelated)
        #expect(try cache.clear(feature: "masks") == 0)
        #expect(try cache.clear(feature: good.featureID) == 1)
        #expect(try cache.get([good, empty]).hits == [empty: Data()])
        #expect(try cache.clear() == 1)
        #expect(try cache.stats().entries == 0)
        #expect(try Data(contentsOf: unrelated) == Data([9]))
    }

    @Test func evictsLeastRecentlyUsedAndRejectsOversizedWrites() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let first = try makeKey(source, parameters: ["sample": 1])
        let second = try makeKey(source, parameters: ["sample": 2])
        let third = try makeKey(source, parameters: ["sample": 3])
        let cache = AnalysisCache(directory: fixture.directory, byteLimit: 4)
        let data = Data([1, 2])
        try cache.put(data, for: first)
        try cache.put(data, for: second)
        #expect(try cache.get([first]).hits == [first: data])
        try cache.put(data, for: third)
        #expect(try cache.get([first, second, third]).hits == [first: data, third: data])
        #expect(throws: (any Error).self) {
            try cache.put(Data(repeating: 0, count: 5), for: first)
        }
        let stats = try cache.stats()
        #expect(stats.bytes == 4)
        #expect(stats.limit == 4)
        #expect(try cache.get([first]).hits == [first: data])

        let largerCache = AnalysisCache(directory: fixture.directory)
        #expect(throws: (any Error).self) {
            try largerCache.put(Data(repeating: 0, count: (2 << 20) + 1), for: first)
        }
        #expect(try largerCache.get([first]).hits == [first: data])
        let replacement = Data([3])
        try cache.put(replacement, for: first)
        #expect(try cache.stats().bytes == 3)
        #expect(try cache.get([first, third]).hits == [first: replacement, third: data])
    }

    @Test func batchAccountsForReplacementsAndEvictsOldestRows() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let keys = try (0..<4).map { try makeKey(source, parameters: ["sample": $0]) }
        let cache = AnalysisCache(directory: fixture.directory, byteLimit: 4)
        let data = Data([1, 2])
        try cache.put(data, for: keys[0])
        try cache.put(data, for: keys[1])
        let snapshot = try cache.get([keys[0]])
        try cache.put([
            (keys[1], Data([3])),
            (keys[2], Data(repeating: 0, count: 5)),
            (keys[3], data),
        ], generation: snapshot.generation)
        #expect(try cache.stats().bytes == 3)
        #expect(try cache.get(keys).hits == [keys[1]: Data([3]), keys[3]: data])
    }

    @Test func evictionStopsAtTheSameEntryAcrossBatches() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let keys = try (0..<600).map { try makeKey(source, parameters: ["sample": $0]) }
        let cache = AnalysisCache(directory: fixture.directory, byteLimit: 600)
        try cache.put(keys.map { (key: $0, payload: Data([1])) }, generation: cache.generation())
        // The oldest entry becomes the newest, so eviction starts at the second.
        _ = try cache.get([keys[0]])

        let large = try makeKey(source, feature: "shots.detect")
        try cache.put(Data(repeating: 2, count: 520), for: large)

        let kept = try cache.contains(keys + [large])
        #expect(kept == Set(Array(keys.suffix(79)) + [keys[0], large]))
        #expect(try cache.stats().bytes == 600)
    }

    @Test func clearFencesAnOutstandingWrite() throws {
        let fixture = try Fixture()
        let first = AnalysisCache(directory: fixture.directory)
        let second = AnalysisCache(directory: fixture.directory)
        let source = try fixture.fingerprint()
        let key = try makeKey(source)
        let other = try makeKey(source, parameters: ["sample": 2])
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
    }

    @Test func clearAfterScanStartsAndBeforeLookupFencesTheScan() throws {
        let fixture = try Fixture()
        let reader = AnalysisCache(directory: fixture.directory)
        let clearer = AnalysisCache(directory: fixture.directory)
        let scanGeneration = try reader.generation()
        let key = try makeKey(fixture.fingerprint())
        #expect(try clearer.clear(feature: key.featureID) == 0)

        let snapshot = try reader.get([key])
        #expect(snapshot.generation != scanGeneration)
        try reader.put([(key, Data([1]))], generation: scanGeneration)
        #expect(try reader.get([key]).hits.isEmpty)
    }

    @Test func expiredBatchDoesNotPublishAnyRows() throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.directory)
        let key = try makeKey(fixture.fingerprint())
        let generation = try cache.generation()
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(-1))
        #expect(throws: CancellationError.self) {
            try cache.put([(key, Data([1]))], generation: generation, deadline: deadline)
        }
        #expect(try cache.get([key]).hits.isEmpty)
    }

    private func makeKey(_ source: SourceFingerprint, feature: String = "masks.foreground",
                         model: String = "test-model", version: String = "1",
                         parameters: [String: Int] = ["sample": 1], schema: Int = 1) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(source: source, featureID: feature, modelID: model, modelVersion: version,
                             parameters: parameters, schemaVersion: schema)
    }

    private func mode(of url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    private func runSQL(_ sql: String, at url: URL) throws {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        let status = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        try #require(status == SQLITE_OK)
        let result = sqlite3_exec(connection, sql, nil, nil, nil)
        try #require(result == SQLITE_OK)
    }

    private final class Fixture {
        let root: URL
        let source: URL
        let directory: URL
        var database: URL { directory.appending(path: "index.sqlite") }

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            source = root.appending(path: "source")
            directory = root.appending(path: "cache", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try Data([0]).write(to: source)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func fingerprint() throws -> SourceFingerprint {
            try #require(SourceFingerprint(source))
        }
    }
}
