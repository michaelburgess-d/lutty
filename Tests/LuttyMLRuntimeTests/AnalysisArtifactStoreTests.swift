import CryptoKit
import Darwin
import Foundation
import SQLite3
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AnalysisArtifactStoreTests {
    private final class Fixture {
        let root: URL
        let source: URL
        let cacheDir: URL
        var database: URL { cacheDir.appending(path: "index.sqlite") }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-artifact-store-\(UUID().uuidString)", isDirectory: true)
            source = root.appending(path: "source.mov")
            cacheDir = root.appending(path: "cache", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("source-bytes".utf8).write(to: source)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func fingerprint() throws -> SourceFingerprint {
            try #require(SourceFingerprint(source))
        }

        func makeKey(
            feature: String = "masks.video",
            model: String = "sam2.1-small",
            version: String = "2.1.0",
            sample: Int = 1
        ) throws -> AnalysisCacheKey {
            try AnalysisCacheKey(
                source: try fingerprint(),
                featureID: feature,
                modelID: model,
                modelVersion: version,
                parameters: ["sample": sample],
                schemaVersion: 1
            )
        }

        func writeStagedFile(name: String, data: Data) throws -> URL {
            let url = root.appending(path: name)
            try data.write(to: url, options: .atomic)
            return url
        }
    }

    private func mode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require((attrs[.posixPermissions] as? NSNumber)?.intValue)
    }

    private func queryInt64(_ sql: String, at dbURL: URL) throws -> Int64? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK)
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        try #require(rc == SQLITE_ROW)
        return sqlite3_column_int64(stmt, 0)
    }

    private func runSQL(_ sql: String, at dbURL: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    // MARK: - Tests

    @Test func contentAddressedDedupAndRefCountLifecycle() throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.cacheDir)

        let payload = Data((0..<80_000).map { UInt8($0 & 0xFF) })
        let staged = try fixture.writeStagedFile(name: "shared.bin", data: payload)
        let k1 = try fixture.makeKey(feature: "f1", sample: 1)
        let k2 = try fixture.makeKey(feature: "f2", sample: 2)

        let lease1 = try cache.putArtifact(fromFile: staged, for: k1)
        let lease2 = try cache.putArtifact(fromFile: staged, for: k2)
        #expect(lease1.sha256 == lease2.sha256)
        #expect(lease1.url == lease2.url)
        let sha = lease1.sha256
        lease1.release()
        lease2.release()

        #expect(try queryInt64("SELECT ref_count FROM blobs WHERE sha256 = '\(sha)'", at: fixture.database) == 2)

        // Clearing f1 decrements ref_count to 1 and keeps blob intact for f2.
        #expect(try cache.clear(feature: "f1") == 1)
        #expect(try queryInt64("SELECT ref_count FROM blobs WHERE sha256 = '\(sha)'", at: fixture.database) == 1)
        #expect(FileManager.default.fileExists(atPath: lease1.url.path))
        let stillOpen = try #require(try cache.openArtifact(for: k2))
        #expect(try stillOpen.mappedData() == payload)
        stillOpen.release()

        // Clearing f2 drops ref_count to 0 and immediately removes unleased blob & row.
        #expect(try cache.clear(feature: "f2") == 1)
        #expect(try queryInt64("SELECT ref_count FROM blobs WHERE sha256 = '\(sha)'", at: fixture.database) == nil)
        #expect(!FileManager.default.fileExists(atPath: lease1.url.path))
    }

    @Test func leasedBlobSurvivesLRUEvictionAndEvictsAfterRelease() throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.cacheDir, byteLimit: 180_000)

        let keyA = try fixture.makeKey(sample: 1)
        let keyB = try fixture.makeKey(sample: 2)
        let keyC = try fixture.makeKey(sample: 3)
        let keyD = try fixture.makeKey(sample: 4)

        let dataA = Data(repeating: 0xA1, count: 80_000)
        let dataB = Data(repeating: 0xB2, count: 80_000)
        let dataC = Data(repeating: 0xC3, count: 80_000)
        let dataD = Data(repeating: 0xD4, count: 80_000)

        let fileA = try fixture.writeStagedFile(name: "a.bin", data: dataA)
        let fileB = try fixture.writeStagedFile(name: "b.bin", data: dataB)
        let fileC = try fixture.writeStagedFile(name: "c.bin", data: dataC)
        let fileD = try fixture.writeStagedFile(name: "d.bin", data: dataD)

        // Hold active lease on A (oldest LRU); release B (newer LRU).
        let leaseA = try cache.putArtifact(fromFile: fileA, for: keyA)
        let leaseB = try cache.putArtifact(fromFile: fileB, for: keyB)
        let blobBURL = leaseB.url
        leaseB.release()

        // Insert C (total 240k > 180k): evictor must SKIP leased A and evict unleased B!
        let leaseC = try cache.putArtifact(fromFile: fileC, for: keyC)
        leaseC.release()

        #expect(FileManager.default.fileExists(atPath: leaseA.url.path))
        #expect(try leaseA.mappedData() == dataA)
        #expect(!FileManager.default.fileExists(atPath: blobBURL.path))
        #expect(try cache.openArtifact(for: keyB) == nil)
        let checkC = try #require(try cache.openArtifact(for: keyC))
        checkC.release()

        // Release A's lease, then insert D: now A is oldest unleased and gets evicted & unlinked!
        let blobAURL = leaseA.url
        leaseA.release()
        let leaseD = try cache.putArtifact(fromFile: fileD, for: keyD)
        leaseD.release()

        #expect(!FileManager.default.fileExists(atPath: blobAURL.path))
        #expect(try cache.openArtifact(for: keyA) == nil)
    }

    @Test func clearAndInvalidatePreserveLeasedBlobsUntilSweep() throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.cacheDir)

        let keyV1 = try fixture.makeKey(model: "sam2.1-small", version: "1.0", sample: 1)
        let keyV2 = try fixture.makeKey(model: "sam2.1-small", version: "2.0", sample: 2)
        let dataV1 = Data(repeating: 0x11, count: 75_000)
        let dataV2 = Data(repeating: 0x22, count: 75_000)

        let leaseV1 = try cache.putArtifact(fromFile: try fixture.writeStagedFile(name: "v1.bin", data: dataV1), for: keyV1)
        let leaseV2 = try cache.putArtifact(fromFile: try fixture.writeStagedFile(name: "v2.bin", data: dataV2), for: keyV2)
        leaseV2.release()

        // Invalidate v1 while leased: v1 entry removed, v2 kept, v1 blob file stays readable!
        #expect(try cache.invalidate(modelID: "sam2.1-small", exceptVersion: "2.0") == 1)
        #expect(FileManager.default.fileExists(atPath: leaseV1.url.path))
        #expect(try leaseV1.mappedData() == dataV1)
        #expect(try cache.openArtifact(for: keyV2) != nil)

        // sweepOrphanBlobs while still leased does NOT delete v1 blob!
        #expect(try cache.sweepOrphanBlobs() == 0)
        #expect(FileManager.default.fileExists(atPath: leaseV1.url.path))

        // Release lease -> sweepOrphanBlobs reclaims v1 blob and zero-ref row!
        let v1Path = leaseV1.url.path
        leaseV1.release()
        #expect(try cache.sweepOrphanBlobs() == 1)
        #expect(!FileManager.default.fileExists(atPath: v1Path))

        // Clear with active lease on v2 + stale .tmp-* file -> sweeps both after release!
        let activeV2 = try #require(try cache.openArtifact(for: keyV2))
        let staleTmp = fixture.cacheDir.appending(path: "blobs/.tmp-stale-test")
        try Data("stale".utf8).write(to: staleTmp)
        #expect(try cache.clear() == 1)
        #expect(FileManager.default.fileExists(atPath: activeV2.url.path))
        #expect(try cache.sweepOrphanBlobs(olderThanTempAge: 0) == 1) // sweeps stale .tmp only
        #expect(!FileManager.default.fileExists(atPath: staleTmp.path))
        #expect(FileManager.default.fileExists(atPath: activeV2.url.path))

        let v2Path = activeV2.url.path
        activeV2.release()
        #expect(try cache.sweepOrphanBlobs() == 1)
        #expect(!FileManager.default.fileExists(atPath: v2Path))
    }

    @Test func getReadsSpilledBlobsTransparentlyAndHandlesCorruptionOrLargeArtifacts() throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.cacheDir)

        // 1. put(Data) > 64 KiB spills to side-store and get(_:) reads it transparently.
        let key100K = try fixture.makeKey(sample: 1)
        let data100K = Data((0..<100_000).map { UInt8(($0 * 13) & 0xFF) })
        try cache.put(data100K, for: key100K)
        #expect(try cache.get([key100K]).hits == [key100K: data100K])

        // 2. Corrupting the blob file is detected by get(_:), returns miss, and cleans damaged row.
        let lease100K = try #require(try cache.openArtifact(for: key100K))
        let blobURL = lease100K.url
        lease100K.release()
        var tampered = data100K
        tampered[0] ^= 0xFF
        try tampered.write(to: blobURL)
        #expect(try cache.get([key100K]).hits.isEmpty)
        #expect(try cache.stats().entries == 0)

        // 3. Missing blob file is detected by openArtifact and cleans damaged row.
        let keyMissing = try fixture.makeKey(sample: 2)
        let leaseMissing = try cache.putArtifact(
            fromFile: try fixture.writeStagedFile(name: "missing.bin", data: data100K),
            for: keyMissing
        )
        let missingURL = leaseMissing.url
        leaseMissing.release()
        try FileManager.default.removeItem(at: missingURL)
        #expect(try cache.openArtifact(for: keyMissing) == nil)
        #expect(try cache.stats().entries == 0)

        // 4. Artifact > 2 MiB is skipped by get(_:) (not treated as damaged!) and readable via openArtifact.
        let key3M = try fixture.makeKey(sample: 3)
        let data3M = Data(repeating: 0x5A, count: (2 << 20) + 128)
        let lease3M = try cache.putArtifact(
            fromFile: try fixture.writeStagedFile(name: "three-meg.bin", data: data3M),
            for: key3M
        )
        lease3M.release()
        #expect(try cache.get([key3M]).hits.isEmpty)
        #expect(try cache.stats().entries == 1) // still intact!
        let reopened3M = try #require(try cache.openArtifact(for: key3M))
        defer { reopened3M.release() }
        #expect(reopened3M.byteSize == Int64(data3M.count))
        #expect(try reopened3M.mappedData() == data3M)
    }

    @Test func securityPathTraversalSelfHealingSweepConcurrencyLeaseHygieneAndUserVersionZero() async throws {
        // 1. Tampered 64-char `../` blob_sha256 rejected as damaged without escaping blobs/ or leases/.
        let secFixture = try Fixture()
        let secCache = AnalysisCache(directory: secFixture.cacheDir)
        let seedKey = try secFixture.makeKey(sample: 1)
        try secCache.put(Data("seed".utf8), for: seedKey)

        // Fresh schema CHECK rejects non-hex traversal paths directly.
        let traversalSHA = "../" + String(repeating: "a", count: 61)
        #expect(traversalSHA.count == 64)
        do {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open_v2(secFixture.database.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK)
            let badSQL = "INSERT INTO blobs VALUES ('\(traversalSHA)', 10, 1)"
            #expect(sqlite3_exec(db, badSQL, nil, nil, nil) != SQLITE_OK)
        }

        // Bypass CHECK constraints to simulate an externally tampered database file.
        let outsideSecret = secFixture.root.appending(path: "outside-secret.txt")
        try Data("top-secret".utf8).write(to: outsideSecret)
        let badKeyGet = try secFixture.makeKey(sample: 2)
        let badKeyOpen = try secFixture.makeKey(sample: 3)
        let fakeHashHex = String(repeating: "0", count: 64)
        try runSQL("""
            PRAGMA ignore_check_constraints = ON;
            INSERT INTO entries (digest, feature_id, model_id, model_version, schema_version,
                                 payload, payload_hash, byte_size, access_order, blob_sha256)
            VALUES ('\(badKeyGet.digest)', 'f', 'm', '1', 1, X'', X'\(fakeHashHex)', 10, 99, '\(traversalSHA)'),
                   ('\(badKeyOpen.digest)', 'f', 'm', '1', 1, X'', X'\(fakeHashHex)', 10, 100, '\(traversalSHA)');
            """, at: secFixture.database)

        #expect(try secCache.get([badKeyGet]).hits.isEmpty)
        #expect(try secCache.openArtifact(for: badKeyOpen) == nil)
        #expect(try secCache.stats().entries == 1) // only seedKey remains; both tampered rows cleaned
        #expect(try Data(contentsOf: outsideSecret) == Data("top-secret".utf8))
        #expect(!FileManager.default.fileExists(atPath: secFixture.cacheDir.appending(path: "\(String(repeating: "a", count: 61)).lease").path))

        // 2. Re-writing valid data over a same-size corrupted blob self-heals it.
        let healFixture = try Fixture()
        let healCache = AnalysisCache(directory: healFixture.cacheDir)
        let healKey = try healFixture.makeKey(sample: 1)
        let validBytes = Data((0..<72_000).map { UInt8(($0 * 11) & 0xFF) })
        let lease1 = try healCache.putArtifact(
            fromFile: try healFixture.writeStagedFile(name: "valid.bin", data: validBytes),
            for: healKey
        )
        let blobURL = lease1.url
        lease1.release()

        // Corrupt bytes in-place while keeping exact same byte length!
        var corrupted = validBytes
        corrupted[0] ^= 0xFF
        corrupted[corrupted.count - 1] ^= 0xAA
        try corrupted.write(to: blobURL)
        #expect(try Data(contentsOf: blobURL) == corrupted)

        // Re-write valid bytes -> publishTempFile atomically replaces corrupted file and heals it.
        try healCache.put(validBytes, for: healKey)
        #expect(try healCache.get([healKey]).hits[healKey] == validBytes)
        let healedLease = try #require(try healCache.openArtifact(for: healKey))
        #expect(try healedLease.mappedData() == validBytes)
        healedLease.release()

        // 3. mappedData() throws after release() for both side-store and inline leases.
        #expect(throws: (any Error).self) {
            _ = try healedLease.mappedData()
        }
        let inlineKey = try healFixture.makeKey(sample: 2)
        let inlineLease = try healCache.putArtifact(
            fromFile: try healFixture.writeStagedFile(name: "small.bin", data: Data("hello".utf8)),
            for: inlineKey
        )
        #expect(try inlineLease.mappedData() == Data("hello".utf8))
        inlineLease.release()
        #expect(throws: (any Error).self) {
            _ = try inlineLease.mappedData()
        }

        // 4. sweepOrphanBlobs does NOT cause cache misses on concurrent live openArtifact reads
        //    AND cleans orphan .lease and stale .inline-lease-* files.
        let orphanSHA = String(repeating: "f", count: 64)
        let orphanLeaseURL = healFixture.cacheDir.appending(path: "leases/\(orphanSHA).lease")
        try FileManager.default.createDirectory(at: orphanLeaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: orphanLeaseURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: orphanLeaseURL.path)

        let staleInlineLease = healFixture.cacheDir.appending(path: ".inline-lease-crashed-test")
        try Data("crashed".utf8).write(to: staleInlineLease)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<25 {
                    let lease = try #require(try healCache.openArtifact(for: healKey, touchLRU: false))
                    #expect(try lease.mappedData() == validBytes)
                    lease.release()
                }
            }
            group.addTask {
                for _ in 0..<10 {
                    _ = try healCache.sweepOrphanBlobs(olderThanTempAge: 0)
                }
            }
            try await group.waitForAll()
        }
        #expect(!FileManager.default.fileExists(atPath: orphanLeaseURL.path))
        #expect(!FileManager.default.fileExists(atPath: staleInlineLease.path))
        let stillAlive = try #require(try healCache.openArtifact(for: healKey))
        #expect(try stillAlive.mappedData() == validBytes)
        stillAlive.release()

        // 5. user_version = 0 is rejected cleanly.
        let v0Fixture = try Fixture()
        let v0Cache = AnalysisCache(directory: v0Fixture.cacheDir)
        _ = try v0Cache.stats()
        try runSQL("PRAGMA user_version = 0", at: v0Fixture.database)
        #expect(throws: (any Error).self) {
            _ = try v0Cache.stats()
        }
    }
}
