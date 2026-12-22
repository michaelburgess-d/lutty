import CryptoKit
import Foundation
import SQLite3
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

    @Test func digestMatchesTheLegacyEncoding() throws {
        struct Input: Encodable {
            let source: SourceFingerprint
            let featureID: String
            let modelID: String
            let modelVersion: String
            let parameters: [String: Int]
            let schemaVersion: Int
        }

        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let parameters = ["second": 2, "first": 1]
        let key = try makeKey(source, parameters: parameters)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let input = Input(source: source, featureID: key.featureID, modelID: key.modelID,
                          modelVersion: key.modelVersion, parameters: parameters, schemaVersion: key.schemaVersion)
        let legacyDigest = SHA256.hash(data: try encoder.encode(input)).map { String(format: "%02x", $0) }.joined()
        #expect(key.digest == legacyDigest)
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

    @Test func batchArtifactReadsMatchSingleReads() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let keys = try (0..<4).map { try makeKey(source, parameters: ["sample": $0]) }
        let missing = try makeKey(source, feature: "shots.detect")
        let blob = Data(repeating: 7, count: Int(AnalysisCache.inlinePayloadThresholdBytes) + 1)
        let cache = AnalysisCache(directory: fixture.directory, byteLimit: Int64(blob.count) + 3)
        for (index, key) in keys.enumerated() {
            try cache.put(index == 1 ? blob : Data([UInt8(index)]), for: key)
        }

        #expect(try cache.contains(keys + [missing]) == Set(keys))
        // Keys 1, 3, 2 become the most recent in that order, which leaves key 0 the oldest.
        let leases = try cache.withSession { session in
            #expect(try session.contains([missing]).isEmpty)
            return try session.openArtifacts(for: [keys[1], missing, keys[3], keys[2]])
        }
        #expect(leases.count == 3)
        #expect(try leases[keys[1]]?.mappedData() == blob)
        #expect(try leases[keys[2]]?.mappedData() == Data([2]))
        #expect(leases[keys[3]]?.sha256 == SHA256.hash(data: Data([3])).map { String(format: "%02x", $0) }.joined())
        leases.values.forEach { $0.release() }

        try cache.put(Data([9]), for: missing)
        #expect(try cache.contains(keys + [missing]) == Set(keys.dropFirst() + [missing]))
        try cache.put(Data([8]), for: makeKey(source, feature: "depth"))
        #expect(try cache.contains(keys) == [keys[2], keys[3]])
    }

    @Test func repeatedReadsOfTheNewestEntriesDoNotWrite() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let keys = try (0..<3).map { try makeKey(source, parameters: ["sample": $0]) }
        let cache = AnalysisCache(directory: fixture.directory, byteLimit: 3)
        for key in keys { try cache.put(Data([1]), for: key) }
        func newest() throws -> Int64 { try cache.openDatabase().database.newestAccessOrder().order }

        _ = try cache.get([keys[0], keys[1]])
        let settled = try newest()
        _ = try cache.get([keys[1], keys[0]])
        #expect(try newest() == settled)
        // One of the two is a different set, so it has to move ahead of the other.
        _ = try cache.get([keys[0]])
        #expect(try newest() == settled + 1)

        try cache.put(Data([1, 1]), for: makeKey(source, feature: "shots.detect"))
        #expect(try cache.contains(keys) == [keys[0]])
    }

    @Test func peekReadsWithoutTouchingTheDirectory() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let key = try makeKey(source)
        let cache = AnalysisCache(directory: fixture.directory)
        #expect(cache.peek([key]).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))

        try cache.put(Data([1, 2]), for: key)
        // SQLite may remove its -wal file when the last connection closes, which makes everything a miss.
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        try #require(sqlite3_open_v2(fixture.database.path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        try #require(sqlite3_exec(connection, "SELECT COUNT(*) FROM entries", nil, nil, nil) == SQLITE_OK)
        func contents() throws -> [String: Data] {
            let names = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
                .filter { $0.hasPrefix("index.sqlite") }
            return try Dictionary(uniqueKeysWithValues: names.map {
                ($0, try Data(contentsOf: fixture.directory.appending(path: $0)))
            })
        }
        let before = try contents()
        let hits = cache.peek([key, try makeKey(source, feature: "shots.detect")])
        #expect(before.count == 3)
        #expect(hits == [key: Data([1, 2])])
        #expect(try contents() == before)
    }

    @Test func aFailedBatchRollsBackEarlierRows() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let first = try makeKey(source)
        let rejected = try makeKey(source, parameters: ["sample": 2])
        let cache = AnalysisCache(directory: fixture.directory)
        let snapshot = try cache.get([first, rejected])
        try runSQL("""
            CREATE TRIGGER reject_test_entry BEFORE INSERT ON entries WHEN NEW.digest = '\(rejected.digest)'
            BEGIN
                SELECT RAISE(ABORT, 'test entry rejected');
            END
            """, at: fixture.database)

        #expect(throws: (any Error).self) {
            try cache.put([(first, Data([1])), (rejected, Data([2]))], generation: snapshot.generation)
        }
        let stats = try cache.stats()
        #expect(stats.entries == 0)
        #expect(stats.bytes == 0)
    }

    @Test func separateInstancesWriteAndReadConcurrently() async throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let first = AnalysisCache(directory: fixture.directory, byteLimit: 32)
        let second = AnalysisCache(directory: fixture.directory, byteLimit: 32)
        let firstKeys = try (0..<8).map { try makeKey(source, parameters: ["sample": $0]) }
        let secondKeys = try (8..<16).map { try makeKey(source, parameters: ["sample": $0]) }
        let payload = Data([4, 5])
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for key in firstKeys {
                    try first.put(payload, for: key)
                    #expect(try first.get([key]).hits == [key: payload])
                }
            }
            group.addTask {
                for key in secondKeys {
                    try second.put(payload, for: key)
                    #expect(try second.get([key]).hits == [key: payload])
                }
            }
            try await group.waitForAll()
        }
        #expect(try first.get(firstKeys + secondKeys).hits.count == 16)
        #expect(try second.stats().bytes == 32)
    }

    @Test func leavesNewerOrDamagedDatabasesInPlace() throws {
        let newer = try Fixture()
        let cache = AnalysisCache(directory: newer.directory)
        let key = try makeKey(newer.fingerprint())
        try cache.put(Data([1]), for: key)
        try runSQL("PRAGMA user_version = 3", at: newer.database)
        let original = try Data(contentsOf: newer.database)
        #expect(throws: (any Error).self) { try cache.clear() }
        #expect(throws: (any Error).self) { try cache.put(Data([2]), for: key) }
        #expect(try Data(contentsOf: newer.database) == original)

        let damaged = try Fixture()
        try FileManager.default.createDirectory(at: damaged.directory, withIntermediateDirectories: false)
        let invalid = Data(repeating: 0xA5, count: 512)
        try invalid.write(to: damaged.database)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: damaged.database.path)
        let damagedCache = AnalysisCache(directory: damaged.directory)
        #expect(throws: (any Error).self) { try damagedCache.stats() }
        #expect(try Data(contentsOf: damaged.database) == invalid)
    }

    @Test func createsPrivateStorageAndPreservesAnExistingDirectoryMode() throws {
        let fresh = try Fixture()
        let cache = AnalysisCache(directory: fresh.directory)
        #expect(try cache.stats().entries == 0)
        #expect(try mode(of: fresh.directory) == 0o700)
        #expect(try mode(of: fresh.database) == 0o600)

        let existing = try Fixture()
        try FileManager.default.createDirectory(at: existing.directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o750])
        let originalMode = try mode(of: existing.directory)
        let existingCache = AnalysisCache(directory: existing.directory)
        #expect(throws: (any Error).self) { try existingCache.stats() }
        #expect(try mode(of: existing.directory) == originalMode)
        #expect(!FileManager.default.fileExists(atPath: existing.database.path))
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

    @Test func leavesAnExistingEmptyDatabaseUnclaimed() throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try #require(FileManager.default.createFile(atPath: fixture.database.path, contents: Data(),
                                                     attributes: [.posixPermissions: 0o600]))
        let cache = AnalysisCache(directory: fixture.directory)
        #expect(throws: (any Error).self) { try cache.stats() }
        #expect(try Data(contentsOf: fixture.database).isEmpty)
    }

    @Test func clearRemovesPayloadBytesWhenTheDatabaseIsIdle() throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.directory)
        let payload = Data("Disposable metadata marker for the cache deletion test.".utf8)
        try cache.put(payload, for: makeKey(fixture.fingerprint()))
        #expect(try cache.clear() == 1)
        #expect(try Data(contentsOf: fixture.database).range(of: payload) == nil)
        let journal = URL(fileURLWithPath: fixture.database.path + "-wal")
        if let contents = try? Data(contentsOf: journal) {
            #expect(contents.range(of: payload) == nil)
        }
    }

    @Test func getReadsWithoutWriteLocksWhileAnotherConnectionHoldsWriteLock() throws {
        let fixture = try Fixture()
        let source = try fixture.fingerprint()
        let hitKey = try makeKey(source, parameters: ["sample": 1])
        let missKey = try makeKey(source, parameters: ["sample": 2])
        let payload = Data([10, 20, 30, 40])

        let cache = AnalysisCache(directory: fixture.directory, busyTimeoutMilliseconds: 1000)
        try cache.put(payload, for: hitKey)

        // Hold an active BEGIN IMMEDIATE write lock on a separate SQLite connection.
        var writer: OpaquePointer?
        defer {
            if let writer {
                sqlite3_exec(writer, "ROLLBACK", nil, nil, nil)
                sqlite3_close(writer)
            }
        }
        let openStatus = sqlite3_open_v2(fixture.database.path, &writer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        try #require(openStatus == SQLITE_OK)
        try #require(sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)

        let clock = ContinuousClock()

        // 1. touchLRU: false must return cached hits immediately without taking a write lock.
        let noTouchStart = clock.now
        let noTouchSnapshot = try cache.get([hitKey], touchLRU: false)
        let noTouchElapsed = noTouchStart.duration(to: clock.now)
        #expect(noTouchSnapshot.hits == [hitKey: payload])
        #expect(noTouchElapsed < .milliseconds(500))

        // 2. Default touchLRU: true on cache misses must also take zero write locks.
        let missStart = clock.now
        let missSnapshot = try cache.get([missKey])
        let missElapsed = missStart.duration(to: clock.now)
        #expect(missSnapshot.hits.isEmpty)
        #expect(missElapsed < .milliseconds(500))

        // 3. Default touchLRU: true on cache hits caps best-effort LRU touch timeout (~10 ms) instead of
        //    stalling for the full 1,000 ms busy timeout, and degrades cleanly on SQLITE_BUSY.
        let touchStart = clock.now
        let busyHitSnapshot = try cache.get([hitKey])
        let touchElapsed = touchStart.duration(to: clock.now)
        #expect(busyHitSnapshot.hits == [hitKey: payload])
        #expect(touchElapsed < .milliseconds(500))

        // 4. Verified hits still return if damaged-row cleanup hits SQLITE_BUSY under write contention.
        sqlite3_exec(writer, "ROLLBACK", nil, nil, nil)
        let damagedKey = try makeKey(source, parameters: ["sample": 3])
        try cache.put(Data([7, 8]), for: damagedKey)
        try runSQL("UPDATE entries SET payload = x'FFFF' WHERE digest = '\(damagedKey.digest)'", at: fixture.database)
        try #require(sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)

        let fastCache = AnalysisCache(directory: fixture.directory, busyTimeoutMilliseconds: 30)
        let damagedAndHit = try fastCache.get([damagedKey, hitKey])
        #expect(damagedAndHit.hits == [hitKey: payload])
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
