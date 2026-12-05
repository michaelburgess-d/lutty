import CryptoKit
import Darwin
import Foundation
import SQLite3

package struct SourceFingerprint: Hashable, Codable, Sendable {
    private let path: String
    private let file: UnifyFileFingerprint

    package init?(_ url: URL) {
        guard url.isFileURL else { return nil }
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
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
        digest = hash.withUnsafeBytes { bytes in
            let count = bytes.count * 2
            return String(unsafeUninitializedCapacity: count) { utf8 in
                for (index, byte) in bytes.enumerated() {
                    utf8[index * 2] = Self.hexDigits[Int(byte >> 4)]
                    utf8[index * 2 + 1] = Self.hexDigits[Int(byte & 0x0f)]
                }
                return count
            }
        }
        self.featureID = featureID
        self.modelID = modelID
        self.modelVersion = modelVersion
        self.schemaVersion = schemaVersion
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

    package static let defaultByteLimit: Int64 = 4 << 30

    package static var configuredByteLimit: Int64 {
        Int64(SettingsStore.shared.int(for: "cache.analysis.maxMB")) * 1024 * 1024
    }

    package let directory: URL
    private let byteLimit: Int64
    private let busyTimeoutMilliseconds: Int32
    private static let maximumPayloadBytes: Int64 = 2 << 20

    package init(directory: URL, byteLimit: Int64 = defaultByteLimit, busyTimeoutMilliseconds: Int32 = 1000) {
        self.directory = directory
        self.byteLimit = max(0, byteLimit)
        self.busyTimeoutMilliseconds = max(0, busyTimeoutMilliseconds)
    }

    package func generation() throws -> String {
        try openDatabase().generation()
    }

    package func get(_ keys: [AnalysisCacheKey], touchLRU: Bool = true) throws -> Snapshot {
        let database = try openDatabase()
        let uniqueKeys = Set(keys)
        let readResult: (
            generation: String,
            hits: [AnalysisCacheKey: Data],
            hitDigests: [String],
            damagedDigests: [String]
        ) = try database.readTransaction {
            let generation = try database.generation()
            var hits: [AnalysisCacheKey: Data] = [:]
            var hitDigests: [String] = []
            var damagedDigests: [String] = []
            guard !uniqueKeys.isEmpty else {
                return (generation, hits, hitDigests, damagedDigests)
            }
            hits.reserveCapacity(uniqueKeys.count)
            try database.withStatement("""
                SELECT byte_size, CASE WHEN length(payload) <= ? THEN payload END,
                       CASE WHEN length(payload_hash) = 32 THEN payload_hash END
                FROM entries WHERE digest = ?
                """) { lookup in
                try database.check(sqlite3_bind_int64(lookup, 1, Self.maximumPayloadBytes))
                for key in uniqueKeys {
                    try Task.checkCancellation()
                    let result = try database.lookup(key.digest, using: lookup)
                    try database.reset(lookup)
                    switch result {
                    case .missing:
                        continue
                    case .damaged:
                        damagedDigests.append(key.digest)
                    case .hit(let data):
                        hits[key] = data
                        hitDigests.append(key.digest)
                    }
                }
            }
            return (generation, hits, hitDigests, damagedDigests)
        }

        let hasDamaged = !readResult.damagedDigests.isEmpty
        let shouldTouch = touchLRU && !readResult.hitDigests.isEmpty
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
            do {
                try database.transaction {
                    if hasDamaged {
                        try database.withStatement("DELETE FROM entries WHERE digest = ?") { row in
                            for digest in readResult.damagedDigests {
                                try Task.checkCancellation()
                                try database.bind(digest, to: row, at: 1)
                                try database.done(row)
                                try database.reset(row)
                            }
                        }
                    }
                    if shouldTouch {
                        let order = try database.nextAccessOrder()
                        try database.withStatement("UPDATE entries SET access_order = ? WHERE digest = ?") { touch in
                            try database.check(sqlite3_bind_int64(touch, 1, order))
                            for digest in readResult.hitDigests {
                                try Task.checkCancellation()
                                try database.bind(digest, to: touch, at: 2)
                                try database.done(touch)
                                try database.reset(touch)
                            }
                        }
                    }
                }
            } catch CacheError.sqlite(let code) where (code & 0xFF) == SQLITE_BUSY || (code & 0xFF) == SQLITE_LOCKED {
                // Verified hits from the read transaction stay valid; best-effort LRU bookkeeping and
                // damaged-row cleanup must never fail concurrent readers on writer contention.
            }
        }

        return Snapshot(hits: readResult.hits, generation: readResult.generation)
    }

    package func put(_ data: Data, for key: AnalysisCacheKey, generation: String? = nil) throws {
        let maximumBytes = min(byteLimit, Self.maximumPayloadBytes)
        guard byteLimit > 0, data.count <= maximumBytes else { throw CacheError.payloadTooLarge(maximumBytes) }
        try write([(key, data)], generation: generation)
    }

    /// Publishes a catalog chunk atomically. One oversized payload must not discard the other results.
    package func put(_ entries: [(key: AnalysisCacheKey, payload: Data)], generation: String,
                     deadline: ContinuousClock.Instant? = nil) throws {
        let maximumBytes = min(byteLimit, Self.maximumPayloadBytes)
        guard byteLimit > 0 else { return }
        try write(entries.filter { $0.payload.count <= maximumBytes }, generation: generation, deadline: deadline)
    }

    private func write(_ entries: [(key: AnalysisCacheKey, payload: Data)], generation: String?,
                       deadline: ContinuousClock.Instant? = nil) throws {
        guard !entries.isEmpty else { return }
        if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }
        let records = try entries.map { key, data in
            try Task.checkCancellation()
            return (key, data, Data(SHA256.hash(data: data)))
        }
        let database = try openDatabase()
        try database.transaction(deadline: deadline) {
            if let generation, try database.generation() != generation { return }
            let firstOrder = try database.nextAccessOrder()
            try database.withStatement("""
                INSERT INTO entries (digest, feature_id, model_id, model_version, schema_version,
                                     payload, payload_hash, byte_size, access_order)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (digest) DO UPDATE SET payload = excluded.payload, payload_hash = excluded.payload_hash,
                                                  byte_size = excluded.byte_size, access_order = excluded.access_order
                """) { row in
                for (index, record) in records.enumerated() {
                    try Task.checkCancellation()
                    let (key, data, hash) = record
                    let (order, overflow) = firstOrder.addingReportingOverflow(Int64(index))
                    guard !overflow else { throw CacheError.unavailable }
                    try database.bind(key.digest, to: row, at: 1)
                    try database.bind(key.featureID, to: row, at: 2)
                    try database.bind(key.modelID, to: row, at: 3)
                    try database.bind(key.modelVersion, to: row, at: 4)
                    try database.check(sqlite3_bind_int64(row, 5, Int64(key.schemaVersion)))
                    try database.bind(data, to: row, at: 6)
                    try database.bind(hash, to: row, at: 7)
                    try database.check(sqlite3_bind_int64(row, 8, Int64(data.count)))
                    try database.check(sqlite3_bind_int64(row, 9, order))
                    try database.done(row)
                    try database.reset(row)
                }
            }

            if try database.storedBytes() > byteLimit {
                // Retain the newest rows whose running total fits. The new entry fits on its own.
                try database.withStatement("""
                    DELETE FROM entries WHERE digest IN (
                        SELECT digest FROM (
                            SELECT digest, SUM(byte_size) OVER (ORDER BY access_order DESC, digest DESC) AS retained_bytes
                            FROM entries
                        ) WHERE retained_bytes > ?
                    )
                    """) { row in
                    try database.check(sqlite3_bind_int64(row, 1, byteLimit))
                    try database.done(row)
                }
            }
        }
    }

    package func stats(feature: String? = nil) throws -> Stats {
        let database = try openDatabase()
        let totals = try database.totals(feature: feature)
        return Stats(entries: totals.entries, bytes: totals.bytes, limit: byteLimit)
    }

    @discardableResult
    package func clear(feature: String? = nil) throws -> Int {
        let database = try openDatabase()
        let sql = feature == nil ? "DELETE FROM entries" : "DELETE FROM entries WHERE feature_id = ?"
        let removed = try database.transaction {
            try database.advanceGeneration()
            return try database.withStatement(sql) { row in
                if let feature { try database.bind(feature, to: row, at: 1) }
                try database.done(row)
                return Int(sqlite3_changes64(database.connection))
            }
        }
        // The deletion is committed even if another connection prevents the checkpoint.
        sqlite3_busy_timeout(database.connection, 0)
        sqlite3_wal_checkpoint_v2(database.connection, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        return removed
    }

    private func openDatabase() throws -> CacheDatabase {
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
        return database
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

private enum CacheError: LocalizedError {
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
private final class CacheDatabase {
    let connection: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let schemaVersion: Int32 = 1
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
                CREATE TABLE entries (
                    digest TEXT PRIMARY KEY NOT NULL,
                    feature_id TEXT NOT NULL,
                    model_id TEXT NOT NULL,
                    model_version TEXT NOT NULL,
                    schema_version INTEGER NOT NULL,
                    payload BLOB NOT NULL,
                    payload_hash BLOB NOT NULL CHECK (length(payload_hash) = 32),
                    byte_size INTEGER NOT NULL CHECK (byte_size >= 0 AND byte_size = length(payload)),
                    access_order INTEGER NOT NULL
                );
                CREATE INDEX entries_access ON entries (access_order, digest);
                CREATE INDEX entries_feature ON entries (feature_id);
                CREATE TRIGGER entries_insert AFTER INSERT ON entries BEGIN
                    UPDATE cache_state SET bytes = bytes + NEW.byte_size WHERE id = 1;
                END;
                CREATE TRIGGER entries_resize AFTER UPDATE OF byte_size ON entries BEGIN
                    UPDATE cache_state SET bytes = bytes + NEW.byte_size - OLD.byte_size WHERE id = 1;
                END;
                CREATE TRIGGER entries_delete AFTER DELETE ON entries BEGIN
                    UPDATE cache_state SET bytes = bytes - OLD.byte_size WHERE id = 1;
                END;
                PRAGMA application_id = \(Self.applicationID);
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        }
    }

    func validateSchema() throws {
        let version = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
        guard try scalar("PRAGMA application_id") == Self.applicationID else { throw CacheError.unavailable }
        guard version == Self.schemaVersion else { throw CacheError.unsupportedSchema(version) }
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
        case damaged
        case hit(Data)
    }

    func lookup(_ digest: String, using row: OpaquePointer) throws -> Lookup {
        try bind(digest, to: row, at: 2)
        let status = sqlite3_step(row)
        if status == SQLITE_DONE { return .missing }
        try check(status, expecting: SQLITE_ROW)
        guard let payload = blob(row, at: 1),
              payload.count == sqlite3_column_int64(row, 0),
              let hash = blob(row, at: 2), hash == Data(SHA256.hash(data: payload)) else {
            return .damaged
        }
        return .hit(payload)
    }

    func totals(feature: String?) throws -> (entries: Int, bytes: Int64) {
        let sql = "SELECT COUNT(*), COALESCE(SUM(byte_size), 0) FROM entries"
        return try withStatement(feature == nil ? sql : sql + " WHERE feature_id = ?") { row in
            if let feature { try bind(feature, to: row, at: 1) }
            try check(sqlite3_step(row), expecting: SQLITE_ROW)
            return (Int(sqlite3_column_int64(row, 0)), sqlite3_column_int64(row, 1))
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

    private func blob(_ row: OpaquePointer, at index: Int32) -> Data? {
        guard sqlite3_column_type(row, index) == SQLITE_BLOB else { return nil }
        let count = Int(sqlite3_column_bytes(row, index))
        if count == 0 { return Data() }
        guard let bytes = sqlite3_column_blob(row, index) else { return nil }
        return Data(bytes: bytes, count: count)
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
