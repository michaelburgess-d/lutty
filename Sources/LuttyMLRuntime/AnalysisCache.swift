import CryptoKit
import Darwin
import Foundation
import LuttyFoundation
import LuttySettings
import SQLite3

package struct SourceFingerprint: Hashable, Codable, Sendable {
    private let path: String
    private let file: UnifyFileFingerprint

    package init?(_ url: URL) {
        guard url.isFileURL else { return nil }
        let resolved = url.mediaFile.resolvingSymlinksInPath().standardizedFileURL
        guard let file = UnifyFileFingerprint.resolved(resolved) else { return nil }
        self.path = resolved.path
        self.file = file
    }
}

package struct AnalysisCacheKey: Hashable, Sendable {
    package let digest: String
    package let featureID: String
    package let modelID: String
    package let modelVersion: String
    package let schemaVersion: Int

    package init(source: SourceFingerprint, featureID: String, modelID: String, modelVersion: String,
                 parameters: some Encodable, schemaVersion: Int) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let input = DigestInput(source: source, featureID: featureID, modelID: modelID, modelVersion: modelVersion,
                                parameters: parameters, schemaVersion: schemaVersion)
        let hash = SHA256.hash(data: try encoder.encode(input))
        digest = Self.hexString(hash)
        self.featureID = featureID
        self.modelID = modelID
        self.modelVersion = modelVersion
        self.schemaVersion = schemaVersion
    }

    internal static func hexString(_ digest: SHA256.Digest) -> String {
        digest.withUnsafeBytes { bytes in
            let count = bytes.count * 2
            return String(unsafeUninitializedCapacity: count) { utf8 in
                for (index, byte) in bytes.enumerated() {
                    utf8[index * 2] = Self.hexDigits[Int(byte >> 4)]
                    utf8[index * 2 + 1] = Self.hexDigits[Int(byte & 0x0f)]
                }
                return count
            }
        }
    }

    internal static func hexString(_ data: Data) -> String {
        data.withUnsafeBytes { bytes in
            let count = bytes.count * 2
            return String(unsafeUninitializedCapacity: count) { utf8 in
                for (index, byte) in bytes.enumerated() {
                    utf8[index * 2] = Self.hexDigits[Int(byte >> 4)]
                    utf8[index * 2 + 1] = Self.hexDigits[Int(byte & 0x0f)]
                }
                return count
            }
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private struct DigestInput<Parameters: Encodable>: Encodable {
        let source: SourceFingerprint
        let featureID: String
        let modelID: String
        let modelVersion: String
        let parameters: Parameters
        let schemaVersion: Int
    }
}

package struct AnalysisCache: Sendable {
    package struct Stats: Codable, Sendable {
        package let entries: Int
        package let bytes: Int64
        package let limit: Int64
    }

    package struct Snapshot: Sendable {
        package let hits: [AnalysisCacheKey: Data]
        package let generation: String
    }

    package static let shared: AnalysisCache? = {
        if let override = ProcessInfo.processInfo.environment["LUTTY_ANALYSIS_CACHE_DIR"], !override.isEmpty {
            guard override.lowercased() != "off" else { return nil }
            return AnalysisCache(
                directory: URL(fileURLWithPath: override, isDirectory: true),
                byteLimit: Self.configuredByteLimit
            )
        }
        return AnalysisCache(
            directory: URL.cachesDirectory.appending(path: "Lutty/Analysis", directoryHint: .isDirectory),
            byteLimit: Self.configuredByteLimit
        )
    }()

    package static let inlinePayloadThresholdBytes: Int64 = 65_536
    package static let maximumPayloadBytes: Int64 = 2 << 20
    package static let maximumArtifactBytes: Int64 = 512 << 20

    package static let defaultByteLimit: Int64 = 4 << 30

    package static func byteLimit(forMaxMB mb: Int) -> Int64 {
        guard mb > 0 else { return .max }
        return Int64(mb) * 1024 * 1024
    }

    package static var configuredByteLimit: Int64 {
        byteLimit(forMaxMB: SettingsStore.shared.int(for: "cache.analysis.maxMB"))
    }

    package let directory: URL
    internal let byteLimit: Int64
    internal let busyTimeoutMilliseconds: Int32

    package init(directory: URL, byteLimit: Int64 = defaultByteLimit, busyTimeoutMilliseconds: Int32 = 1000) {
        self.directory = directory
        self.byteLimit = max(0, byteLimit)
        self.busyTimeoutMilliseconds = max(0, busyTimeoutMilliseconds)
    }

    package func generation() throws -> String {
        try openDatabase().database.generation()
    }

    /// One open connection for several reads. It is valid only inside the `withSession` closure that receives it.
    package struct Session {
        fileprivate let cache: AnalysisCache
        fileprivate let opened: (database: CacheDatabase, canonicalDirectory: URL)

        package func generation() throws -> String {
            try opened.database.generation()
        }

        package func get(_ keys: [AnalysisCacheKey], touchLRU: Bool = true) throws -> Snapshot {
            try cache.get(keys, touchLRU: touchLRU, using: opened)
        }

        package func contains(_ keys: [AnalysisCacheKey]) throws -> Set<AnalysisCacheKey> {
            try cache.contains(keys, using: opened)
        }

        package func openArtifacts(for keys: [AnalysisCacheKey],
                                   touchLRU: Bool = true) throws -> [AnalysisCacheKey: ArtifactLease] {
            try cache.openArtifacts(for: keys, touchLRU: touchLRU, using: opened)
        }
    }

    /// Keep sessions short: a cleared or replaced cache directory is noticed only when the next one opens.
    package func withSession<T>(_ body: (Session) throws -> T) throws -> T {
        try body(Session(cache: self, opened: openDatabase()))
    }

    /// Returns the keys that have an entry, without reading payloads or touching LRU order.
    /// A present entry can still turn out to be damaged when it is read.
    package func contains(_ keys: [AnalysisCacheKey]) throws -> Set<AnalysisCacheKey> {
        guard !keys.isEmpty else { return [] }
        return try contains(keys, using: openDatabase())
    }

    private func contains(
        _ keys: [AnalysisCacheKey], using opened: (database: CacheDatabase, canonicalDirectory: URL)
    ) throws -> Set<AnalysisCacheKey> {
        let database = opened.database
        return try database.readTransaction {
            try database.withStatement("SELECT 1 FROM entries WHERE digest = ?") { row in
                var present: Set<AnalysisCacheKey> = []
                for key in keys where !present.contains(key) {
                    try Task.checkCancellation()
                    try database.bind(key.digest, to: row, at: 1)
                    let status = sqlite3_step(row)
                    if status == SQLITE_ROW {
                        present.insert(key)
                    } else {
                        try database.check(status, expecting: SQLITE_DONE)
                    }
                    try database.reset(row)
                }
                return present
            }
        }
    }

    /// The batch form of `openArtifact(for:touchLRU:)`: same results and LRU order as calling it once per key, in order.
    /// Each payload stays in memory, or holds a file descriptor when it is over 64 KiB, until its lease is released.
    /// Ask for a few hundred keys at a time.
    package func openArtifacts(for keys: [AnalysisCacheKey],
                               touchLRU: Bool = true) throws -> [AnalysisCacheKey: ArtifactLease] {
        guard !keys.isEmpty else { return [:] }
        return try openArtifacts(for: keys, touchLRU: touchLRU, using: openDatabase())
    }

    private func openArtifacts(
        for keys: [AnalysisCacheKey], touchLRU: Bool,
        using opened: (database: CacheDatabase, canonicalDirectory: URL)
    ) throws -> [AnalysisCacheKey: ArtifactLease] {
        let database = opened.database
        var leases: [AnalysisCacheKey: ArtifactLease] = [:]
        var others: [AnalysisCacheKey] = []
        try database.readTransaction {
            try database.withStatement("""
                SELECT byte_size, CASE WHEN blob_sha256 IS NULL THEN payload END, payload_hash, blob_sha256
                FROM entries WHERE digest = ?2
                """) { row in
                var seen: Set<AnalysisCacheKey> = []
                for key in keys where seen.insert(key).inserted {
                    try Task.checkCancellation()
                    let found = try database.lookup(key.digest, using: row)
                    try database.reset(row)
                    switch found {
                    case .missing:
                        continue
                    case .inlineHit(let data):
                        leases[key] = ArtifactLease(
                            inlineData: data,
                            sha256: AnalysisCacheKey.hexString(SHA256.hash(data: data)),
                            ephemeralDirectory: opened.canonicalDirectory
                        )
                    case .damaged, .blob:
                        others.append(key)
                    }
                }
            }
        }
        // Side-store leases and damaged-row cleanup need work outside the read transaction.
        for key in others {
            if let lease = try openArtifact(for: key, touchLRU: false) { leases[key] = lease }
        }
        if touchLRU, !leases.isEmpty {
            touchInOrder(keys.filter { leases[$0] != nil }.map(\.digest), database: database)
        }
        return leases
    }

    /// Later digests become more recent. Best effort, as an LRU touch must never fail a verified read.
    private func touchInOrder(_ digests: [String], database: CacheDatabase) {
        sqlite3_busy_timeout(database.connection, min(busyTimeoutMilliseconds, 10))
        defer { sqlite3_busy_timeout(database.connection, busyTimeoutMilliseconds) }
        try? database.transaction {
            let first = try database.nextAccessOrder()
            try database.withStatement("UPDATE entries SET access_order = ? WHERE digest = ?") { touch in
                for (index, digest) in digests.enumerated() {
                    let (order, overflow) = first.addingReportingOverflow(Int64(index))
                    guard !overflow else { throw CacheError.unavailable }
                    try database.check(sqlite3_bind_int64(touch, 1, order))
                    try database.bind(digest, to: touch, at: 2)
                    try database.done(touch)
                    try database.reset(touch)
                }
            }
        }
    }

    /// Reads inline payloads without creating, migrating, repairing or touching anything on disk.
    /// Whatever can't be read that way, including payloads over 64 KiB, is a miss.
    package func peek(_ keys: [AnalysisCacheKey]) -> [AnalysisCacheKey: Data] {
        guard !keys.isEmpty, directory.isFileURL,
              let canonicalPath = directory.withUnsafeFileSystemRepresentation({ path -> String? in
                  var info = stat()
                  guard let path, lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                        info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                        let resolved = realpath(path, nil) else { return nil }
                  defer { free(resolved) }
                  return String(cString: resolved)
              }) else { return [:] }
        let file = URL(fileURLWithPath: canonicalPath, isDirectory: true).appending(path: "index.sqlite")
        // SQLite creates a missing -wal or -shm file even for a read-only connection.
        for suffix in ["", "-wal", "-shm"] {
            var info = stat()
            guard lstat(file.path + suffix, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { return [:] }
        }
        guard let database = try? CacheDatabase(readOnlyFile: file, busyTimeoutMilliseconds: busyTimeoutMilliseconds),
              (try? database.hasCurrentSchema()) == true else { return [:] }
        let hits: [AnalysisCacheKey: Data]? = try? database.readTransaction {
            try database.withStatement("""
                SELECT byte_size, CASE WHEN blob_sha256 IS NULL THEN payload END, payload_hash, blob_sha256
                FROM entries WHERE digest = ?2
                """) { row in
                var hits: [AnalysisCacheKey: Data] = [:]
                for key in keys where hits[key] == nil {
                    try Task.checkCancellation()
                    if case .inlineHit(let data) = try database.lookup(key.digest, using: row) { hits[key] = data }
                    try database.reset(row)
                }
                return hits
            }
        }
        return hits ?? [:]
    }

    package func get(_ keys: [AnalysisCacheKey], touchLRU: Bool = true) throws -> Snapshot {
        try get(keys, touchLRU: touchLRU, using: openDatabase())
    }

    private func get(_ keys: [AnalysisCacheKey], touchLRU: Bool,
                     using opened: (database: CacheDatabase, canonicalDirectory: URL)) throws -> Snapshot {
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)
        let uniqueKeys = Set(keys)

        struct SideStoreCandidate {
            let key: AnalysisCacheKey
            let sha256: String
            let expectedSize: Int64
            let expectedHash: Data
        }

        var accessOrders: [String: Int64] = [:]
        var newest: (order: Int64, count: Int64) = (0, 0)
        let readResult: (
            generation: String,
            hits: [AnalysisCacheKey: Data],
            hitDigests: [String],
            damagedEntries: [DamagedEntryRef],
            sideStoreCandidates: [SideStoreCandidate]
        ) = try database.readTransaction {
            let generation = try database.generation()
            var hits: [AnalysisCacheKey: Data] = [:]
            var hitDigests: [String] = []
            var damagedEntries: [DamagedEntryRef] = []
            var sideStoreCandidates: [SideStoreCandidate] = []
            guard !uniqueKeys.isEmpty else {
                return (generation, hits, hitDigests, damagedEntries, sideStoreCandidates)
            }
            hits.reserveCapacity(uniqueKeys.count)
            if touchLRU { newest = try database.newestAccessOrder() }
            try database.withStatement("""
                SELECT byte_size,
                       CASE WHEN blob_sha256 IS NULL AND length(payload) <= ? THEN payload END,
                       payload_hash,
                       blob_sha256,
                       access_order
                FROM entries WHERE digest = ?
                """) { lookup in
                try database.check(sqlite3_bind_int64(lookup, 1, Self.maximumPayloadBytes))
                for key in uniqueKeys {
                    try Task.checkCancellation()
                    let result = try database.lookup(key.digest, using: lookup)
                    if touchLRU { accessOrders[key.digest] = sqlite3_column_int64(lookup, 4) }
                    try database.reset(lookup)
                    switch result {
                    case .missing:
                        continue
                    case .damaged(let payloadHash, let blobSHA256):
                        damagedEntries.append(DamagedEntryRef(
                            digest: key.digest,
                            payloadHash: payloadHash,
                            blobSHA256: blobSHA256
                        ))
                    case .inlineHit(let data):
                        hits[key] = data
                        hitDigests.append(key.digest)
                    case .blob(let sha256, let byteSize, let hash):
                        // Entries > 2 MiB are opened via openArtifact(for:), not get(_:).
                        guard byteSize <= Self.maximumPayloadBytes else { continue }
                        sideStoreCandidates.append(SideStoreCandidate(
                            key: key,
                            sha256: sha256,
                            expectedSize: byteSize,
                            expectedHash: hash
                        ))
                    }
                }
            }
            return (generation, hits, hitDigests, damagedEntries, sideStoreCandidates)
        }

        var hits = readResult.hits
        var hitDigests = readResult.hitDigests
        var damagedEntries = readResult.damagedEntries

        for candidate in readResult.sideStoreCandidates {
            try Task.checkCancellation()
            guard let leaseFD = sideStore.openSharedLeaseNonBlocking(sha256: candidate.sha256) else {
                // Being evicted concurrently; treat as cache miss without marking damaged.
                continue
            }
            defer { close(leaseFD) }

            // Re-verify row still maps to this blob while holding LOCK_SH.
            let stillValid: Bool = (try? database.readTransaction {
                try database.entryMatchesBlob(
                    digest: candidate.key.digest,
                    sha256: candidate.sha256,
                    byteSize: candidate.expectedSize
                )
            }) ?? false
            guard stillValid else { continue }

            switch sideStore.readAndVerifyBlob(
                sha256: candidate.sha256,
                expectedHash: candidate.expectedHash,
                expectedSize: candidate.expectedSize
            ) {
            case .valid(let data):
                hits[candidate.key] = data
                hitDigests.append(candidate.key.digest)
            case .damaged:
                damagedEntries.append(DamagedEntryRef(
                    digest: candidate.key.digest,
                    payloadHash: candidate.expectedHash,
                    blobSHA256: candidate.sha256
                ))
            }
        }

        let hasDamaged = !damagedEntries.isEmpty
        // Touching exactly the entries that already share the newest position would leave the eviction order unchanged.
        let shouldTouch = touchLRU && !hitDigests.isEmpty
            && !(Int64(hitDigests.count) == newest.count && hitDigests.allSatisfy { accessOrders[$0] == newest.order })
        if hasDamaged || shouldTouch {
            let shortTouchTimeout = !hasDamaged && shouldTouch
            if shortTouchTimeout {
                sqlite3_busy_timeout(database.connection, min(busyTimeoutMilliseconds, 10))
            }
            defer {
                if shortTouchTimeout {
                    sqlite3_busy_timeout(database.connection, busyTimeoutMilliseconds)
                }
            }
            var heldExclusiveLocks: [String: Int32] = [:]
            var blobsToUnlink: [String] = []
            defer { sideStore.closeLocks(&heldExclusiveLocks) }
            do {
                try database.transaction {
                    if hasDamaged {
                        try database.deleteDamagedEntries(damagedEntries)
                        try database.reclaimZeroRefBlobs(
                            sideStore: sideStore,
                            heldExclusiveLocks: &heldExclusiveLocks,
                            blobsToUnlink: &blobsToUnlink
                        )
                    }
                    if shouldTouch {
                        let order = try database.nextAccessOrder()
                        try database.withStatement("UPDATE entries SET access_order = ? WHERE digest = ?") { touch in
                            try database.check(sqlite3_bind_int64(touch, 1, order))
                            for digest in hitDigests {
                                try Task.checkCancellation()
                                try database.bind(digest, to: touch, at: 2)
                                try database.done(touch)
                                try database.reset(touch)
                            }
                        }
                    }
                }
                sideStore.unlinkBlobs(blobsToUnlink)
            } catch CacheError.sqlite(let code) where (code & 0xFF) == SQLITE_BUSY || (code & 0xFF) == SQLITE_LOCKED {
                // Verified hits from the read transaction stay valid; best-effort LRU bookkeeping and
                // damaged-row cleanup must never fail concurrent readers on writer contention.
            }
        }

        return Snapshot(hits: hits, generation: readResult.generation)
    }

    package func put(_ data: Data, for key: AnalysisCacheKey, generation: String? = nil) throws {
        let maximumBytes = min(byteLimit, Self.maximumPayloadBytes)
        guard byteLimit > 0, Int64(data.count) <= maximumBytes else { throw CacheError.payloadTooLarge(maximumBytes) }
        try write([(key, data)], generation: generation)
    }

    /// Publishes a catalog chunk atomically. One oversized payload must not discard the other results.
    package func put(_ entries: [(key: AnalysisCacheKey, payload: Data)], generation: String,
                     deadline: ContinuousClock.Instant? = nil) throws {
        let maximumBytes = min(byteLimit, Self.maximumPayloadBytes)
        guard byteLimit > 0 else { return }
        try write(entries.filter { Int64($0.payload.count) <= maximumBytes }, generation: generation, deadline: deadline)
    }

    private func write(_ entries: [(key: AnalysisCacheKey, payload: Data)], generation: String?,
                       deadline: ContinuousClock.Instant? = nil) throws {
        guard !entries.isEmpty else { return }
        if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }

        let opened = try openDatabase()
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)

        struct PreparedRecord {
            let key: AnalysisCacheKey
            let inlinePayload: Data
            let hashRaw: Data
            let byteSize: Int64
            let blobSHA256: String?
        }

        // Deduplicate repeated keys in the batch (keeping last write per digest) and trim to the
        // surviving suffix that fits within `byteLimit` BEFORE staging/locking side-store blobs.
        // This ensures `write` never self-blocks eviction with its own `LOCK_SH` and never double-counts keys.
        var dedupedReversed: [(key: AnalysisCacheKey, payload: Data)] = []
        dedupedReversed.reserveCapacity(entries.count)
        var seenDigests: Set<String> = []
        seenDigests.reserveCapacity(entries.count)
        for entry in entries.reversed() {
            if seenDigests.insert(entry.key.digest).inserted {
                dedupedReversed.append(entry)
            }
        }

        var survivingReversed: [(key: AnalysisCacheKey, payload: Data)] = []
        survivingReversed.reserveCapacity(dedupedReversed.count)
        var survivingBytes: Int64 = 0
        for entry in dedupedReversed {
            let size = Int64(entry.payload.count)
            if survivingReversed.isEmpty || survivingBytes + size <= byteLimit {
                survivingReversed.append(entry)
                survivingBytes += size
            } else {
                break
            }
        }
        let survivingEntries = Array(survivingReversed.reversed())

        // Pre-hash all surviving records and publish any spilled (> 64 KiB) payloads under LOCK_SH
        // BEFORE opening the SQLite write transaction (prevents lock-order deadlocks).
        var sharedLocks: [String: Int32] = [:]
        defer { sideStore.closeLocks(&sharedLocks) }

        var records: [PreparedRecord] = []
        records.reserveCapacity(survivingEntries.count)
        for (key, data) in survivingEntries {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }

            if Int64(data.count) <= Self.inlinePayloadThresholdBytes {
                let digest = SHA256.hash(data: data)
                records.append(PreparedRecord(
                    key: key,
                    inlinePayload: data,
                    hashRaw: Data(digest),
                    byteSize: Int64(data.count),
                    blobSHA256: nil
                ))
            } else {
                let published = try sideStore.stageAndPublish(
                    data: data,
                    existingSharedLocks: &sharedLocks
                )
                records.append(PreparedRecord(
                    key: key,
                    inlinePayload: Data(),
                    hashRaw: published.sha256Raw,
                    byteSize: published.byteSize,
                    blobSHA256: published.sha256Hex
                ))
            }
        }

        var heldExclusiveLocks: [String: Int32] = [:]
        var blobsToUnlink: [String] = []
        defer { sideStore.closeLocks(&heldExclusiveLocks) }

        let protectedDigests = Set(records.map(\.key.digest))

        try database.transaction(deadline: deadline) {
            if let generation, try database.generation() != generation { return }
            let firstOrder = try database.nextAccessOrder()
            try database.withStatement("""
                INSERT INTO entries (digest, feature_id, model_id, model_version, schema_version,
                                     payload, payload_hash, byte_size, access_order, blob_sha256)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (digest) DO UPDATE SET payload = excluded.payload,
                                                  payload_hash = excluded.payload_hash,
                                                  byte_size = excluded.byte_size,
                                                  access_order = excluded.access_order,
                                                  blob_sha256 = excluded.blob_sha256
                """) { row in
                for (index, record) in records.enumerated() {
                    try Task.checkCancellation()
                    let (order, overflow) = firstOrder.addingReportingOverflow(Int64(index))
                    guard !overflow else { throw CacheError.unavailable }
                    try database.bind(record.key.digest, to: row, at: 1)
                    try database.bind(record.key.featureID, to: row, at: 2)
                    try database.bind(record.key.modelID, to: row, at: 3)
                    try database.bind(record.key.modelVersion, to: row, at: 4)
                    try database.check(sqlite3_bind_int64(row, 5, Int64(record.key.schemaVersion)))
                    try database.bind(record.inlinePayload, to: row, at: 6)
                    try database.bind(record.hashRaw, to: row, at: 7)
                    try database.check(sqlite3_bind_int64(row, 8, record.byteSize))
                    try database.check(sqlite3_bind_int64(row, 9, order))
                    if let sha = record.blobSHA256 {
                        try database.bind(sha, to: row, at: 10)
                    } else {
                        try database.check(sqlite3_bind_null(row, 10))
                    }
                    try database.done(row)
                    try database.reset(row)
                }
            }

            try database.evictToLimit(
                byteLimit: byteLimit,
                protectedDigests: protectedDigests,
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks
            )
            try database.reclaimZeroRefBlobs(
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks,
                blobsToUnlink: &blobsToUnlink
            )
        }

        // Unlink evicted/replaced zero-ref blobs while still holding LOCK_EX.
        sideStore.unlinkBlobs(blobsToUnlink)
    }

    package func stats(feature: String? = nil) throws -> Stats {
        let database = try openDatabase().database
        let totals = try database.totals(feature: feature)
        return Stats(entries: totals.entries, bytes: totals.bytes, limit: byteLimit)
    }

    @discardableResult
    package func clear(feature: String? = nil) throws -> Int {
        let opened = try openDatabase()
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)
        let sql = feature == nil ? "DELETE FROM entries" : "DELETE FROM entries WHERE feature_id = ?"

        var heldExclusiveLocks: [String: Int32] = [:]
        var blobsToUnlink: [String] = []
        defer { sideStore.closeLocks(&heldExclusiveLocks) }

        let removed = try database.transaction {
            try database.advanceGeneration()
            let deletedCount = try database.withStatement(sql) { row in
                if let feature { try database.bind(feature, to: row, at: 1) }
                try database.done(row)
                return Int(sqlite3_changes64(database.connection))
            }
            try database.reclaimZeroRefBlobs(
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks,
                blobsToUnlink: &blobsToUnlink
            )
            return deletedCount
        }

        sideStore.unlinkBlobs(blobsToUnlink)

        // The deletion is committed even if another connection prevents the checkpoint.
        sqlite3_busy_timeout(database.connection, 0)
        sqlite3_wal_checkpoint_v2(database.connection, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        return removed
    }

    /// Deletes cached entries for `modelID` (optionally retaining `exceptVersion`), reclaiming
    /// unleased zero-reference side-store blobs while leaving leased blobs intact for active readers.
    @discardableResult
    package func invalidate(modelID: String, exceptVersion: String? = nil) throws -> Int {
        let opened = try openDatabase()
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)
        let sql = exceptVersion == nil
            ? "DELETE FROM entries WHERE model_id = ?"
            : "DELETE FROM entries WHERE model_id = ? AND model_version != ?"

        var heldExclusiveLocks: [String: Int32] = [:]
        var blobsToUnlink: [String] = []
        defer { sideStore.closeLocks(&heldExclusiveLocks) }

        let removed = try database.transaction {
            try database.advanceGeneration()
            let deletedCount = try database.withStatement(sql) { row in
                try database.bind(modelID, to: row, at: 1)
                if let exceptVersion {
                    try database.bind(exceptVersion, to: row, at: 2)
                }
                try database.done(row)
                return Int(sqlite3_changes64(database.connection))
            }
            try database.reclaimZeroRefBlobs(
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks,
                blobsToUnlink: &blobsToUnlink
            )
            return deletedCount
        }

        sideStore.unlinkBlobs(blobsToUnlink)

        sqlite3_busy_timeout(database.connection, 0)
        sqlite3_wal_checkpoint_v2(database.connection, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        return removed
    }

    internal func openDatabase() throws -> (database: CacheDatabase, canonicalDirectory: URL) {
        guard directory.isFileURL else { throw CacheError.unavailable }
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CacheError.unavailable }
            let created = mkdir(path, 0o700)
            guard created == 0 || errno == EEXIST else { throw CacheError.unavailable }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CacheError.unavailable }
        }

        let canonicalDirectory = try directory.withUnsafeFileSystemRepresentation { path in
            // Foundation can preserve macOS's /var alias, which SQLite NOFOLLOW rejects.
            guard let path, let resolved = realpath(path, nil) else { throw CacheError.unavailable }
            defer { free(resolved) }
            return URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: true, relativeTo: nil)
        }
        let file = canonicalDirectory.appending(path: "index.sqlite")
        let missing = try file.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CacheError.unavailable }
            var info = stat()
            if lstat(path, &info) != 0, errno == ENOENT { return true }
            return false
        }
        if missing {
            try initializeDatabase(file, in: canonicalDirectory)
        }
        try file.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CacheError.unavailable }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CacheError.unavailable }
        }
        let database = try CacheDatabase(file: file, busyTimeoutMilliseconds: busyTimeoutMilliseconds)
        try database.validateSchema()
        try database.enableWAL(busyTimeoutMilliseconds: busyTimeoutMilliseconds)
        return (database, canonicalDirectory)
    }

    private func initializeDatabase(_ destination: URL, in directory: URL) throws {
        let candidate = directory.appending(path: ".index-\(UUID().uuidString)")
        let descriptor = candidate.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard descriptor >= 0 else { throw CacheError.unavailable }
        close(descriptor)
        defer { try? FileManager.default.removeItem(at: candidate) }
        do {
            let database = try CacheDatabase(file: candidate, busyTimeoutMilliseconds: busyTimeoutMilliseconds)
            try database.initializeSchema()
        }
        try candidate.withUnsafeFileSystemRepresentation { source in
            try destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else { throw CacheError.unavailable }
                // Publish a complete schema or use the database another process just published.
                guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else {
                    throw CacheError.unavailable
                }
            }
        }
    }
}

internal struct DamagedEntryRef {
    let digest: String
    let payloadHash: Data?
    let blobSHA256: String?
}

internal enum CacheError: LocalizedError {
    case unavailable
    case unsupportedSchema(Int32)
    case sqlite(Int32)
    case payloadTooLarge(Int64)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "The analysis cache is unavailable."
        case .unsupportedSchema(let version):
            "The analysis cache schema version \(version) is unsupported."
        case .sqlite(let code):
            "The analysis cache is unavailable (SQLite error \(code))."
        case .payloadTooLarge(let maximum):
            "The analysis cache cannot store this payload. The current maximum is \(maximum) bytes."
        }
    }
}

/// Each operation owns its connection. SQLite serializes transactions across cache instances and processes.
internal final class CacheDatabase {
    let connection: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let schemaVersion: Int32 = 2
    private static let applicationID: Int32 = 0x4C414E41 // LANA

    init(file: URL, busyTimeoutMilliseconds: Int32) throws {
        var opened: OpaquePointer?
        let result = file.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil)
        }
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw CacheError.sqlite(result)
        }
        connection = opened
        sqlite3_busy_timeout(connection, busyTimeoutMilliseconds)
    }

    /// Never creates or changes a file, including the shared-memory index.
    init(readOnlyFile file: URL, busyTimeoutMilliseconds: Int32) throws {
        var opened: OpaquePointer?
        let result = sqlite3_open_v2(
            file.absoluteString + "?readonly_shm=1", &opened,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil
        )
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw CacheError.sqlite(result)
        }
        connection = opened
        sqlite3_busy_timeout(connection, busyTimeoutMilliseconds)
    }

    deinit { sqlite3_close(connection) }

    func initializeSchema() throws {
        try transaction {
            try execute("""
                CREATE TABLE cache_state (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    generation TEXT NOT NULL,
                    bytes INTEGER NOT NULL
                );
                INSERT INTO cache_state VALUES (1, lower(hex(randomblob(16))), 0);
                CREATE TABLE blobs (
                    sha256 TEXT PRIMARY KEY NOT NULL CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
                    byte_size INTEGER NOT NULL CHECK (byte_size >= 0),
                    ref_count INTEGER NOT NULL CHECK (ref_count >= 0)
                );
                CREATE TABLE entries (
                    digest TEXT PRIMARY KEY NOT NULL,
                    feature_id TEXT NOT NULL,
                    model_id TEXT NOT NULL,
                    model_version TEXT NOT NULL,
                    schema_version INTEGER NOT NULL,
                    payload BLOB NOT NULL,
                    payload_hash BLOB NOT NULL CHECK (length(payload_hash) = 32),
                    byte_size INTEGER NOT NULL,
                    access_order INTEGER NOT NULL,
                    blob_sha256 TEXT,
                    CHECK (
                        (blob_sha256 IS NULL AND byte_size >= 0 AND byte_size = length(payload))
                        OR
                        (blob_sha256 IS NOT NULL AND length(payload) = 0 AND length(blob_sha256) = 64 AND blob_sha256 NOT GLOB '*[^0-9a-f]*' AND byte_size >= 0)
                    )
                );
                CREATE INDEX entries_access ON entries (access_order, digest);
                CREATE INDEX entries_feature ON entries (feature_id);
                CREATE INDEX entries_model ON entries (model_id, model_version);
                CREATE INDEX entries_blob_sha256 ON entries (blob_sha256) WHERE blob_sha256 IS NOT NULL;
                \(Self.v2TriggersSQL)
                PRAGMA application_id = \(Self.applicationID);
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        }
    }

    private static let v2TriggersSQL = """
        CREATE TRIGGER entries_insert AFTER INSERT ON entries BEGIN
            UPDATE cache_state SET bytes = bytes + NEW.byte_size WHERE id = 1;
        END;
        CREATE TRIGGER entries_insert_blob AFTER INSERT ON entries WHEN NEW.blob_sha256 IS NOT NULL BEGIN
            INSERT OR IGNORE INTO blobs (sha256, byte_size, ref_count)
            VALUES (NEW.blob_sha256, NEW.byte_size, 0);
            UPDATE blobs SET ref_count = ref_count + 1 WHERE sha256 = NEW.blob_sha256;
        END;
        CREATE TRIGGER entries_resize AFTER UPDATE OF byte_size ON entries BEGIN
            UPDATE cache_state SET bytes = bytes + NEW.byte_size - OLD.byte_size WHERE id = 1;
        END;
        CREATE TRIGGER entries_update_blob_inc AFTER UPDATE OF blob_sha256 ON entries
        WHEN NEW.blob_sha256 IS NOT NULL AND (OLD.blob_sha256 IS NULL OR OLD.blob_sha256 != NEW.blob_sha256) BEGIN
            INSERT OR IGNORE INTO blobs (sha256, byte_size, ref_count)
            VALUES (NEW.blob_sha256, NEW.byte_size, 0);
            UPDATE blobs SET ref_count = ref_count + 1 WHERE sha256 = NEW.blob_sha256;
        END;
        CREATE TRIGGER entries_update_blob_dec AFTER UPDATE OF blob_sha256 ON entries
        WHEN OLD.blob_sha256 IS NOT NULL AND (NEW.blob_sha256 IS NULL OR OLD.blob_sha256 != NEW.blob_sha256) BEGIN
            UPDATE blobs SET ref_count = ref_count - 1 WHERE sha256 = OLD.blob_sha256;
        END;
        CREATE TRIGGER entries_delete AFTER DELETE ON entries BEGIN
            UPDATE cache_state SET bytes = bytes - OLD.byte_size WHERE id = 1;
        END;
        CREATE TRIGGER entries_delete_blob AFTER DELETE ON entries WHEN OLD.blob_sha256 IS NOT NULL BEGIN
            UPDATE blobs SET ref_count = ref_count - 1 WHERE sha256 = OLD.blob_sha256;
        END;
        """

    func hasCurrentSchema() throws -> Bool {
        try scalar("PRAGMA application_id") == Self.applicationID && scalar("PRAGMA user_version") == Self.schemaVersion
    }

    func validateSchema() throws {
        guard try scalar("PRAGMA application_id") == Self.applicationID else { throw CacheError.unavailable }
        let version = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
        if version == Self.schemaVersion {
            return
        }
        if version == 1 {
            try migrateV1ToV2()
            return
        }
        throw CacheError.unsupportedSchema(version)
    }

    private func migrateV1ToV2() throws {
        try transaction {
            let currentVersion = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
            if currentVersion == Self.schemaVersion {
                return
            }
            guard currentVersion == 1 else {
                throw CacheError.unsupportedSchema(currentVersion)
            }
            try execute("""
                DROP TRIGGER IF EXISTS entries_insert;
                DROP TRIGGER IF EXISTS entries_resize;
                DROP TRIGGER IF EXISTS entries_delete;
                CREATE TABLE blobs (
                    sha256 TEXT PRIMARY KEY NOT NULL CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
                    byte_size INTEGER NOT NULL CHECK (byte_size >= 0),
                    ref_count INTEGER NOT NULL CHECK (ref_count >= 0)
                );
                CREATE TABLE entries_v2 (
                    digest TEXT PRIMARY KEY NOT NULL,
                    feature_id TEXT NOT NULL,
                    model_id TEXT NOT NULL,
                    model_version TEXT NOT NULL,
                    schema_version INTEGER NOT NULL,
                    payload BLOB NOT NULL,
                    payload_hash BLOB NOT NULL CHECK (length(payload_hash) = 32),
                    byte_size INTEGER NOT NULL,
                    access_order INTEGER NOT NULL,
                    blob_sha256 TEXT,
                    CHECK (
                        (blob_sha256 IS NULL AND byte_size >= 0 AND byte_size = length(payload))
                        OR
                        (blob_sha256 IS NOT NULL AND length(payload) = 0 AND length(blob_sha256) = 64 AND blob_sha256 NOT GLOB '*[^0-9a-f]*' AND byte_size >= 0)
                    )
                );
                INSERT INTO entries_v2 (
                    digest, feature_id, model_id, model_version, schema_version,
                    payload, payload_hash, byte_size, access_order, blob_sha256
                )
                SELECT digest, feature_id, model_id, model_version, schema_version,
                       payload, payload_hash, byte_size, access_order, NULL
                FROM entries;
                DROP TABLE entries;
                ALTER TABLE entries_v2 RENAME TO entries;
                CREATE INDEX entries_access ON entries (access_order, digest);
                CREATE INDEX entries_feature ON entries (feature_id);
                CREATE INDEX entries_model ON entries (model_id, model_version);
                CREATE INDEX entries_blob_sha256 ON entries (blob_sha256) WHERE blob_sha256 IS NOT NULL;
                \(Self.v2TriggersSQL)
                UPDATE cache_state SET bytes = (SELECT COALESCE(SUM(byte_size), 0) FROM entries) WHERE id = 1;
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        }
    }

    func generation() throws -> String {
        try withStatement("SELECT generation FROM cache_state WHERE id = 1") { row in
            try check(sqlite3_step(row), expecting: SQLITE_ROW)
            guard let value = sqlite3_column_text(row, 0) else { throw CacheError.unavailable }
            return String(cString: value)
        }
    }

    func advanceGeneration() throws {
        try execute("UPDATE cache_state SET generation = lower(hex(randomblob(16))) WHERE id = 1")
    }

    func storedBytes() throws -> Int64 {
        try scalar("SELECT bytes FROM cache_state WHERE id = 1")
    }

    func enableWAL(busyTimeoutMilliseconds: Int32) throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int64(busyTimeoutMilliseconds)))
        while true {
            do {
                // Switching a freshly created database to WAL can race another opener.
                try withStatement("PRAGMA journal_mode = WAL") { row in
                    try check(sqlite3_step(row), expecting: SQLITE_ROW)
                    guard let mode = sqlite3_column_text(row, 0), String(cString: mode) == "wal" else {
                        throw CacheError.unavailable
                    }
                    try done(row)
                }
                break
            } catch CacheError.sqlite(SQLITE_BUSY) where ContinuousClock.now < deadline {
                sqlite3_sleep(5)
            }
        }
        try execute("PRAGMA synchronous = NORMAL; PRAGMA secure_delete = ON")
    }

    enum Lookup {
        case missing
        case damaged(payloadHash: Data?, blobSHA256: String?)
        case inlineHit(Data)
        case blob(sha256: String, byteSize: Int64, hash: Data)
    }

    func lookup(_ digest: String, using row: OpaquePointer) throws -> Lookup {
        try bind(digest, to: row, at: 2)
        let status = sqlite3_step(row)
        if status == SQLITE_DONE { return .missing }
        try check(status, expecting: SQLITE_ROW)
        let byteSize = sqlite3_column_int64(row, 0)
        let rawHash = blob(row, at: 2)
        let sha = text(row, at: 3)
        guard let hash = rawHash, hash.count == 32 else {
            return .damaged(payloadHash: rawHash, blobSHA256: sha)
        }
        if let sha {
            guard AnalysisArtifactSideStore.isLowercaseSHA256Hex(sha),
                  AnalysisCacheKey.hexString(hash) == sha,
                  byteSize >= 0 else {
                return .damaged(payloadHash: hash, blobSHA256: sha)
            }
            return .blob(sha256: sha, byteSize: byteSize, hash: hash)
        }
        guard let payload = blob(row, at: 1),
              Int64(payload.count) == byteSize,
              hash == Data(SHA256.hash(data: payload)) else {
            return .damaged(payloadHash: hash, blobSHA256: nil)
        }
        return .inlineHit(payload)
    }

    func deleteDamagedEntries(_ entries: [DamagedEntryRef]) throws {
        guard !entries.isEmpty else { return }
        try withStatement("DELETE FROM entries WHERE digest = ? AND payload_hash IS ? AND blob_sha256 IS ?") { row in
            for entry in entries {
                try Task.checkCancellation()
                try bind(entry.digest, to: row, at: 1)
                if let hash = entry.payloadHash {
                    try bind(hash, to: row, at: 2)
                } else {
                    try check(sqlite3_bind_null(row, 2))
                }
                if let sha = entry.blobSHA256 {
                    try bind(sha, to: row, at: 3)
                } else {
                    try check(sqlite3_bind_null(row, 3))
                }
                try done(row)
                try reset(row)
            }
        }
    }

    func entryMatchesBlob(digest: String, sha256: String, byteSize: Int64) throws -> Bool {
        try withStatement("""
            SELECT 1
            FROM entries e
            JOIN blobs b ON b.sha256 = e.blob_sha256
            WHERE e.digest = ? AND e.blob_sha256 = ? AND e.byte_size = ? AND b.ref_count > 0
            """) { row in
            try bind(digest, to: row, at: 1)
            try bind(sha256, to: row, at: 2)
            try check(sqlite3_bind_int64(row, 3, byteSize))
            let status = sqlite3_step(row)
            if status == SQLITE_ROW { return true }
            if status == SQLITE_DONE { return false }
            throw CacheError.sqlite(status)
        }
    }

    /// Evicts oldest unleased entries in LRU order until `storedBytes() <= byteLimit`
    /// or no evictable entries remain. Leased side-store blobs are skipped without blocking.
    func evictToLimit(
        byteLimit: Int64,
        protectedDigests: Set<String>,
        sideStore: AnalysisArtifactSideStore,
        heldExclusiveLocks: inout [String: Int32]
    ) throws {
        var currentBytes = try storedBytes()
        guard currentBytes > byteLimit else { return }

        struct Candidate {
            let accessOrder: Int64
            let digest: String
            let byteSize: Int64
            let blobSHA256: String?
            let blobRefCount: Int64?
        }

        // A full cache evicts on nearly every write, so read only as many of the oldest entries as it takes.
        func oldest(after last: Candidate?) throws -> [Candidate] {
            var candidates: [Candidate] = []
            try withStatement("""
                SELECT e.digest, e.byte_size, e.blob_sha256, b.ref_count, e.access_order
                FROM entries e
                LEFT JOIN blobs b ON b.sha256 = e.blob_sha256
                WHERE (e.access_order, e.digest) > (?, ?)
                ORDER BY e.access_order ASC, e.digest ASC
                LIMIT 256
                """) { row in
                try check(sqlite3_bind_int64(row, 1, last?.accessOrder ?? .min))
                try bind(last?.digest ?? "", to: row, at: 2)
                while true {
                    let status = sqlite3_step(row)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW)
                    guard let digest = text(row, at: 0) else { continue }
                    let size = sqlite3_column_int64(row, 1)
                    let sha = text(row, at: 2)
                    let refCount: Int64? = sqlite3_column_type(row, 3) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 3)
                    candidates.append(Candidate(accessOrder: sqlite3_column_int64(row, 4), digest: digest, byteSize: size,
                                                blobSHA256: sha, blobRefCount: refCount))
                }
            }
            return candidates
        }

        var remainingRefCounts: [String: Int64] = [:]
        var batch = try oldest(after: nil)
        try withStatement("DELETE FROM entries WHERE digest = ?") { deleteStmt in
            while !batch.isEmpty, currentBytes > byteLimit {
                for candidate in batch {
                    guard currentBytes > byteLimit else { break }
                    if protectedDigests.contains(candidate.digest) { continue }
                    try Task.checkCancellation()

                    if let sha = candidate.blobSHA256 {
                        let currentRef = remainingRefCounts[sha] ?? candidate.blobRefCount ?? 1
                        if currentRef <= 1 {
                            if heldExclusiveLocks[sha] == nil {
                                guard let exFD = sideStore.tryOpenExclusiveLease(sha256: sha) else {
                                    // Leased by an active reader or export: skip and try next LRU entry.
                                    continue
                                }
                                heldExclusiveLocks[sha] = exFD
                            }
                        }
                        remainingRefCounts[sha] = max(0, currentRef - 1)
                    }

                    try bind(candidate.digest, to: deleteStmt, at: 1)
                    try done(deleteStmt)
                    try reset(deleteStmt)
                    currentBytes -= candidate.byteSize
                }
                if currentBytes > byteLimit { batch = try oldest(after: batch.last) }
            }
        }
    }

    /// Removes `blobs` rows whose `ref_count == 0` when an exclusive lease can be acquired
    /// without blocking, recording their SHA-256 digests for post-commit file unlinking.
    func reclaimZeroRefBlobs(
        sideStore: AnalysisArtifactSideStore,
        heldExclusiveLocks: inout [String: Int32],
        blobsToUnlink: inout [String]
    ) throws {
        var zeroRefSHAs: [String] = []
        try withStatement("SELECT sha256 FROM blobs WHERE ref_count = 0") { row in
            while true {
                let status = sqlite3_step(row)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW)
                if let sha = text(row, at: 0) {
                    zeroRefSHAs.append(sha)
                }
            }
        }
        guard !zeroRefSHAs.isEmpty else { return }

        try withStatement("DELETE FROM blobs WHERE sha256 = ? AND ref_count = 0") { deleteBlob in
            for sha in zeroRefSHAs {
                if heldExclusiveLocks[sha] == nil {
                    guard let exFD = sideStore.tryOpenExclusiveLease(sha256: sha) else {
                        // Still leased by a live reader; leave blobs row (ref_count = 0) and file for sweepOrphanBlobs.
                        continue
                    }
                    heldExclusiveLocks[sha] = exFD
                }
                try bind(sha, to: deleteBlob, at: 1)
                try done(deleteBlob)
                try reset(deleteBlob)
                if sqlite3_changes64(connection) > 0 {
                    blobsToUnlink.append(sha)
                }
            }
        }
    }

    func totals(feature: String?) throws -> (entries: Int, bytes: Int64) {
        let sql = "SELECT COUNT(*), COALESCE(SUM(byte_size), 0) FROM entries"
        return try withStatement(feature == nil ? sql : sql + " WHERE feature_id = ?") { row in
            if let feature { try bind(feature, to: row, at: 1) }
            try check(sqlite3_step(row), expecting: SQLITE_ROW)
            return (Int(sqlite3_column_int64(row, 0)), sqlite3_column_int64(row, 1))
        }
    }

    func newestAccessOrder() throws -> (order: Int64, count: Int64) {
        try withStatement("""
            SELECT access_order, COUNT(*) FROM entries WHERE access_order = (SELECT MAX(access_order) FROM entries)
            """) { row in
            try check(sqlite3_step(row), expecting: SQLITE_ROW)
            return (sqlite3_column_int64(row, 0), sqlite3_column_int64(row, 1))
        }
    }

    func nextAccessOrder() throws -> Int64 {
        let last = try scalar("SELECT COALESCE(MAX(access_order), 0) FROM entries")
        guard last < Int64.max else { throw CacheError.unavailable }
        return last + 1
    }

    func readTransaction<T>(_ operation: () throws -> T) throws -> T {
        try Task.checkCancellation()
        try execute("BEGIN DEFERRED")
        do {
            try Task.checkCancellation()
            let result = try operation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func transaction<T>(deadline: ContinuousClock.Instant? = nil, _ operation: () throws -> T) throws -> T {
        try Task.checkCancellation()
        try execute("BEGIN IMMEDIATE")
        do {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }
            let result = try operation()
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func check(_ result: Int32, expecting expected: Int32 = SQLITE_OK) throws {
        guard result == expected else { throw CacheError.sqlite(result) }
    }

    func withStatement<T>(_ sql: String, _ operation: (OpaquePointer) throws -> T) throws -> T {
        var prepared: OpaquePointer?
        try check(sqlite3_prepare_v2(connection, sql, -1, &prepared, nil))
        guard let prepared else { throw CacheError.unavailable }
        defer { sqlite3_finalize(prepared) }
        return try operation(prepared)
    }

    func bind(_ value: String, to row: OpaquePointer, at index: Int32) throws {
        let utf8 = value.utf8CString
        guard let length = Int32(exactly: utf8.count - 1) else { throw CacheError.unavailable }
        try utf8.withUnsafeBufferPointer { buffer in
            try check(sqlite3_bind_text(row, index, buffer.baseAddress, length, transient))
        }
    }

    func bind(_ value: Data, to row: OpaquePointer, at index: Int32) throws {
        if value.isEmpty {
            try check(sqlite3_bind_zeroblob(row, index, 0))
        } else {
            try value.withUnsafeBytes { bytes in
                try check(sqlite3_bind_blob(row, index, bytes.baseAddress, Int32(bytes.count), transient))
            }
        }
    }

    func done(_ row: OpaquePointer) throws {
        try check(sqlite3_step(row), expecting: SQLITE_DONE)
    }

    func reset(_ row: OpaquePointer) throws {
        try check(sqlite3_reset(row))
    }

    func blob(_ row: OpaquePointer, at index: Int32) -> Data? {
        guard sqlite3_column_type(row, index) == SQLITE_BLOB else { return nil }
        let count = Int(sqlite3_column_bytes(row, index))
        if count == 0 { return Data() }
        guard let bytes = sqlite3_column_blob(row, index) else { return nil }
        return Data(bytes: bytes, count: count)
    }

    func text(_ row: OpaquePointer, at index: Int32) -> String? {
        guard sqlite3_column_type(row, index) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(row, index) else {
            return nil
        }
        return String(cString: pointer)
    }

    private func scalar(_ sql: String) throws -> Int64 {
        try withStatement(sql) { row in
            try check(sqlite3_step(row), expecting: SQLITE_ROW)
            return sqlite3_column_int64(row, 0)
        }
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(connection, sql, nil, nil, nil))
    }
}
