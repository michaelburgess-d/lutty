import Darwin
import Foundation
import SQLite3
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// SQLite rebuildable projection storing semantic embeddings for stills and sampled video frames
/// (Plan 50 Stage 3 Core).
///
/// Mirrors `AnalysisCache`'s SQLite hardening:
/// - `0o700` store directory + `0o600` `index.sqlite` published atomically via `O_CREAT | O_EXCL | O_NOFOLLOW`
///   and `renamex_np(..., RENAME_EXCL)`.
/// - `NSURLIsExcludedFromBackupKey = true` on both directory and database file.
/// - WAL journal mode, `SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW`, `PRAGMA foreign_keys = ON`,
///   and configurable `sqlite3_busy_timeout`.
/// - Per-operation connections (matching `AnalysisCache`'s `Sendable` struct concurrency model so SQLite
///   serializes writers across threads and processes with no shared mutable Swift state).
/// - Lazy creation: read-only queries (`contains`, `fetchAll`, `stats`, `removeAll`) never create
///   directories or SQLite files when no index exists yet.
///
/// ### `identity_hash` derivation
/// Derived from `AnalysisCacheKey.digest` (64-char lowercase SHA-256 hex) using `SourceFingerprint`
/// (resolved canonical path + device, inode, byte size, mtime), `featureID = "media.embedding"`,
/// `modelID`, `modelVersion`, embedding parameters, and schema version.
/// - Any file content/size/mtime change alters `SourceFingerprint` and therefore `identity_hash`.
/// - Indexing the same file under two different `(modelID, modelVersion)` pairs yields distinct
///   `identity_hash` primary keys so versions remain cleanly isolated without overwriting each other.
public struct SemanticIndexStore: Sendable {
    public static let featureID = "media.embedding"
    public static let keySchemaVersion = 2
    public static let defaultByteLimit: Int64 = 256 * 1024 * 1024
    public static let defaultBusyTimeoutMilliseconds: Int32 = 1000
    public static let databaseFileName = "index.sqlite"

    /// Environment variable overriding `defaultDirectory` for isolated dev/test runs.
    ///
    /// Mirrors `LUTTY_ANALYSIS_CACHE_DIR` conventions for path overrides, but is directory-only
    /// (there is no `"off"` mode): any non-empty trimmed value resolves to that standardized
    /// directory URL; unset or empty falls back to `~/Library/Caches/Lutty/SemanticIndex`.
    public static let environmentDirectoryKey = "LUTTY_SEMANTIC_INDEX_DIR"

    public static var defaultDirectory: URL {
        defaultDirectory(environment: ProcessInfo.processInfo.environment)
    }

    internal static func defaultDirectory(environment: [String: String]) -> URL {
        if let raw = environment[environmentDirectoryKey] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let expanded = (trimmed as NSString).expandingTildeInPath
                return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            }
        }
        return URL.cachesDirectory.appending(path: "Lutty/SemanticIndex", directoryHint: .isDirectory)
    }

    /// One sampled video frame embedding associated with a stored item.
    public struct FrameEmbedding: Hashable, Sendable {
        public let timeSeconds: Double
        public let vector: [Float]

        public init(timeSeconds: Double, vector: [Float]) {
            self.timeSeconds = timeSeconds
            self.vector = vector
        }
    }

    /// One stored media item embedding and its optional sampled frame embeddings.
    public struct StoredItem: Hashable, Sendable {
        public let identityHash: String
        public let url: URL
        public let modelID: String
        public let modelVersion: String
        public let meanEmbedding: [Float]
        public let frames: [FrameEmbedding]
        public let updatedAt: TimeInterval

        public init(
            identityHash: String,
            url: URL,
            modelID: String,
            modelVersion: String,
            meanEmbedding: [Float],
            frames: [FrameEmbedding] = [],
            updatedAt: TimeInterval
        ) {
            self.identityHash = identityHash
            self.url = url
            self.modelID = modelID
            self.modelVersion = modelVersion
            self.meanEmbedding = meanEmbedding
            self.frames = frames
            self.updatedAt = updatedAt
        }
    }

    /// Disk and entry statistics for the semantic index store.
    public struct Stats: Hashable, Codable, Sendable {
        public let items: Int
        public let frames: Int
        public let bytesOnDisk: Int64
        public let payloadBytes: Int64
        public let byteLimit: Int64

        public init(
            items: Int,
            frames: Int,
            bytesOnDisk: Int64,
            payloadBytes: Int64,
            byteLimit: Int64
        ) {
            self.items = items
            self.frames = frames
            self.bytesOnDisk = bytesOnDisk
            self.payloadBytes = payloadBytes
            self.byteLimit = byteLimit
        }
    }

    private struct KeyParameters: Encodable {
        let embeddingDimension: Int
        let preprocessing: String
    }

    public let directory: URL
    public let byteLimit: Int64
    public let busyTimeoutMilliseconds: Int32

    public init(
        directory: URL = SemanticIndexStore.defaultDirectory,
        byteLimit: Int64 = SemanticIndexStore.defaultByteLimit,
        busyTimeoutMilliseconds: Int32 = SemanticIndexStore.defaultBusyTimeoutMilliseconds
    ) {
        self.directory = directory.standardizedFileURL
        self.byteLimit = max(0, byteLimit)
        self.busyTimeoutMilliseconds = max(0, busyTimeoutMilliseconds)
    }

    // MARK: - Float16 Blob Encoding

    /// Packs a `[Float]` embedding vector into little-endian `Float16` raw bytes (`2 * count` bytes;
    /// 512 dims = 1,024 bytes).
    public static func packFloat16(_ vector: [Float]) -> Data {
        var data = Data(capacity: vector.count * MemoryLayout<UInt16>.size)
        for value in vector {
            var bits = Float16(value).bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { bytes in
                data.append(bytes.bindMemory(to: UInt8.self))
            }
        }
        return data
    }

    /// Unpacks little-endian `Float16` raw bytes back into `[Float]`.
    /// Returns `nil` when `data.count` is odd or any unpacked value is non-finite.
    public static func unpackFloat16(_ data: Data) -> [Float]? {
        guard data.count % MemoryLayout<UInt16>.size == 0 else { return nil }
        let count = data.count / MemoryLayout<UInt16>.size
        if count == 0 { return [] }
        var result = [Float]()
        result.reserveCapacity(count)
        return data.withUnsafeBytes { raw in
            for index in 0..<count {
                let offset = index * 2
                let lo = UInt16(raw[offset])
                let hi = UInt16(raw[offset + 1])
                let bitPattern = lo | (hi << 8)
                let value = Float(Float16(bitPattern: bitPattern))
                guard value.isFinite else { return nil }
                result.append(value)
            }
            return result
        }
    }

    // MARK: - Identity Hash Derivation

    /// Computes the stable 64-char SHA-256 `identity_hash` for a `SourceFingerprint` and model space
    /// via `AnalysisCacheKey`.
    package static func identityHash(
        for fingerprint: SourceFingerprint,
        modelID: String,
        modelVersion: String
    ) throws -> String {
        let key = try AnalysisCacheKey(
            source: fingerprint,
            featureID: featureID,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: KeyParameters(
                embeddingDimension: SemanticModel.embeddingDimension,
                preprocessing: "center-crop-224-l2"
            ),
            schemaVersion: keySchemaVersion
        )
        return key.digest
    }

    /// Computes the stable `identity_hash` for a file URL and model space.
    public static func identityHash(
        for url: URL,
        modelID: String,
        modelVersion: String
    ) throws -> String {
        guard let fingerprint = SourceFingerprint(url.standardizedFileURL) else {
            throw LuttyError.message("Could not fingerprint media file at \(url.path).")
        }
        return try identityHash(for: fingerprint, modelID: modelID, modelVersion: modelVersion)
    }

    // MARK: - Store Operations

    /// Upserts an item's mean embedding and optional sampled frame embeddings, replacing any stale
    /// entry for the same `(path, modelID, modelVersion)` and enforcing LRU eviction against `byteLimit`.
    public func upsert(
        url: URL,
        modelID: String,
        modelVersion: String,
        meanEmbedding: [Float],
        frames: [FrameEmbedding] = [],
        updatedAt: TimeInterval? = nil
    ) throws {
        let standardized = url.standardizedFileURL
        guard let fingerprint = SourceFingerprint(standardized) else {
            throw LuttyError.message("Could not fingerprint media file at \(standardized.path).")
        }
        try upsert(
            url: standardized,
            fingerprint: fingerprint,
            modelID: modelID,
            modelVersion: modelVersion,
            meanEmbedding: meanEmbedding,
            frames: frames,
            updatedAt: updatedAt
        )
    }

    /// Package overload accepting a pre-computed `SourceFingerprint` to avoid redundant `stat` calls.
    package func upsert(
        url: URL,
        fingerprint: SourceFingerprint,
        modelID: String,
        modelVersion: String,
        meanEmbedding: [Float],
        frames: [FrameEmbedding] = [],
        updatedAt: TimeInterval? = nil
    ) throws {
        try Task.checkCancellation()
        guard !meanEmbedding.isEmpty, meanEmbedding.allSatisfy(\.isFinite) else {
            throw LuttyError.message("Cannot store an empty or non-finite mean embedding.")
        }

        let standardized = url.standardizedFileURL
        let identityHash = try Self.identityHash(
            for: fingerprint,
            modelID: modelID,
            modelVersion: modelVersion
        )
        let meanBlob = Self.packFloat16(meanEmbedding)
        let timestamp = updatedAt ?? Date().timeIntervalSince1970

        var packedFrames: [(time: Double, blob: Data)] = []
        packedFrames.reserveCapacity(frames.count)
        for frame in frames {
            guard frame.timeSeconds.isFinite, !frame.vector.isEmpty, frame.vector.allSatisfy(\.isFinite) else {
                throw LuttyError.message("Cannot store a frame embedding with non-finite time or vector.")
            }
            packedFrames.append((frame.timeSeconds, Self.packFloat16(frame.vector)))
        }

        let database = try openDatabase(createIfMissing: true)
        guard let database else {
            throw LuttyError.message("The semantic index store is unavailable.")
        }

        try database.transaction {
            // Remove any stale fingerprint rows for the same path in the same model space so
            // modified files do not leave duplicate entries behind.
            try database.withStatement("""
                DELETE FROM items
                WHERE path = ? AND model_id = ? AND model_version = ? AND identity_hash != ?
                """) { stmt in
                try database.bind(standardized.path, to: stmt, at: 1)
                try database.bind(modelID, to: stmt, at: 2)
                try database.bind(modelVersion, to: stmt, at: 3)
                try database.bind(identityHash, to: stmt, at: 4)
                try database.done(stmt)
            }

            try database.withStatement("""
                INSERT INTO items (identity_hash, path, model_id, model_version, mean_embedding, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT (identity_hash) DO UPDATE SET
                    path = excluded.path,
                    model_id = excluded.model_id,
                    model_version = excluded.model_version,
                    mean_embedding = excluded.mean_embedding,
                    updated_at = excluded.updated_at
                """) { stmt in
                try database.bind(identityHash, to: stmt, at: 1)
                try database.bind(standardized.path, to: stmt, at: 2)
                try database.bind(modelID, to: stmt, at: 3)
                try database.bind(modelVersion, to: stmt, at: 4)
                try database.bind(meanBlob, to: stmt, at: 5)
                try database.check(sqlite3_bind_double(stmt, 6, timestamp))
                try database.done(stmt)
            }

            try database.withStatement("DELETE FROM frames WHERE identity_hash = ?") { stmt in
                try database.bind(identityHash, to: stmt, at: 1)
                try database.done(stmt)
            }

            if !packedFrames.isEmpty {
                try database.withStatement("""
                    INSERT INTO frames (identity_hash, time_seconds, embedding)
                    VALUES (?, ?, ?)
                    ON CONFLICT (identity_hash, time_seconds) DO UPDATE SET
                        embedding = excluded.embedding
                    """) { stmt in
                    for frame in packedFrames {
                        try Task.checkCancellation()
                        try database.bind(identityHash, to: stmt, at: 1)
                        try database.check(sqlite3_bind_double(stmt, 2, frame.time))
                        try database.bind(frame.blob, to: stmt, at: 3)
                        try database.done(stmt)
                        try database.reset(stmt)
                    }
                }
            }

            try database.evictLRU(byteLimit: byteLimit, protectedIdentityHash: identityHash)
        }
    }

    /// Returns `true` if the store already contains an item matching `url`'s current on-disk
    /// fingerprint for `(modelID, modelVersion)`. Returns `false` if the file or store does not exist.
    public func contains(url: URL, modelID: String, modelVersion: String) throws -> Bool {
        guard let fingerprint = SourceFingerprint(url.standardizedFileURL) else { return false }
        return try contains(fingerprint: fingerprint, modelID: modelID, modelVersion: modelVersion)
    }

    /// Package overload checking membership for a pre-computed `SourceFingerprint`.
    package func contains(
        fingerprint: SourceFingerprint,
        modelID: String,
        modelVersion: String
    ) throws -> Bool {
        try Task.checkCancellation()
        guard let database = try openDatabase(createIfMissing: false) else { return false }
        let hash = try Self.identityHash(
            for: fingerprint,
            modelID: modelID,
            modelVersion: modelVersion
        )
        return try database.readTransaction {
            try database.withStatement("""
                SELECT 1 FROM items
                WHERE identity_hash = ? AND model_id = ? AND model_version = ?
                LIMIT 1
                """) { stmt in
                try database.bind(hash, to: stmt, at: 1)
                try database.bind(modelID, to: stmt, at: 2)
                try database.bind(modelVersion, to: stmt, at: 3)
                let status = sqlite3_step(stmt)
                if status == SQLITE_ROW { return true }
                if status == SQLITE_DONE { return false }
                throw LuttyError.message("Semantic index lookup failed (SQLite error \(status)).")
            }
        }
    }

    /// Fetches all stored items and their sampled frame embeddings for `(modelID, modelVersion)`.
    public func fetchAll(modelID: String, modelVersion: String) throws -> [StoredItem] {
        try Task.checkCancellation()
        guard let database = try openDatabase(createIfMissing: false) else { return [] }

        return try database.readTransaction {
            var framesByHash: [String: [FrameEmbedding]] = [:]
            try database.withStatement("""
                SELECT f.identity_hash, f.time_seconds, f.embedding
                FROM frames f
                INNER JOIN items i ON i.identity_hash = f.identity_hash
                WHERE i.model_id = ? AND i.model_version = ?
                ORDER BY f.identity_hash ASC, f.time_seconds ASC
                """) { stmt in
                try database.bind(modelID, to: stmt, at: 1)
                try database.bind(modelVersion, to: stmt, at: 2)
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try database.check(status, expecting: SQLITE_ROW)
                    guard let hash = database.text(stmt, at: 0),
                          let blob = database.blob(stmt, at: 2),
                          let vector = Self.unpackFloat16(blob),
                          !vector.isEmpty else {
                        continue
                    }
                    let time = sqlite3_column_double(stmt, 1)
                    framesByHash[hash, default: []].append(
                        FrameEmbedding(timeSeconds: time, vector: vector)
                    )
                }
            }

            var items: [StoredItem] = []
            try database.withStatement("""
                SELECT identity_hash, path, mean_embedding, updated_at
                FROM items
                WHERE model_id = ? AND model_version = ?
                ORDER BY path ASC, identity_hash ASC
                """) { stmt in
                try database.bind(modelID, to: stmt, at: 1)
                try database.bind(modelVersion, to: stmt, at: 2)
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try database.check(status, expecting: SQLITE_ROW)
                    guard let hash = database.text(stmt, at: 0),
                          let path = database.text(stmt, at: 1),
                          let blob = database.blob(stmt, at: 2),
                          let mean = Self.unpackFloat16(blob),
                          !mean.isEmpty else {
                        continue
                    }
                    let updatedAt = sqlite3_column_double(stmt, 3)
                    items.append(StoredItem(
                        identityHash: hash,
                        url: URL(fileURLWithPath: path),
                        modelID: modelID,
                        modelVersion: modelVersion,
                        meanEmbedding: mean,
                        frames: framesByHash[hash] ?? [],
                        updatedAt: updatedAt
                    ))
                }
            }
            return items
        }
    }

    /// The mean embedding stored for `identityHash` in `(modelID, modelVersion)`, if any.
    public func embedding(identityHash: String, modelID: String, modelVersion: String) throws -> [Float]? {
        try Task.checkCancellation()
        guard let database = try openDatabase(createIfMissing: false) else { return nil }
        return try database.readTransaction {
            try database.withStatement("""
                SELECT mean_embedding FROM items
                WHERE identity_hash = ? AND model_id = ? AND model_version = ?
                """) { stmt in
                try database.bind(identityHash, to: stmt, at: 1)
                try database.bind(modelID, to: stmt, at: 2)
                try database.bind(modelVersion, to: stmt, at: 3)
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return nil }
                try database.check(status, expecting: SQLITE_ROW)
                guard let blob = database.blob(stmt, at: 0), let mean = Self.unpackFloat16(blob),
                      !mean.isEmpty else { return nil }
                return mean
            }
        }
    }

    /// Compares equal while no item was added, replaced or removed.
    public struct Revision: Hashable, Sendable {
        let items: Int64
        let latestUpdate: Double
    }

    public func revision() throws -> Revision {
        try Task.checkCancellation()
        guard let database = try openDatabase(createIfMissing: false) else {
            return Revision(items: 0, latestUpdate: 0)
        }
        return try database.withStatement("SELECT COUNT(*), COALESCE(MAX(updated_at), 0) FROM items") { stmt in
            try database.check(sqlite3_step(stmt), expecting: SQLITE_ROW)
            return Revision(items: sqlite3_column_int64(stmt, 0), latestUpdate: sqlite3_column_double(stmt, 1))
        }
    }

    /// Removes all items and frame embeddings from the store and attempts to truncate the WAL file.
    public func removeAll() throws {
        try Task.checkCancellation()
        guard let database = try openDatabase(createIfMissing: false) else { return }
        try database.transaction {
            try database.execute("DELETE FROM frames; DELETE FROM items;")
        }
        sqlite3_busy_timeout(database.connection, 0)
        sqlite3_wal_checkpoint_v2(database.connection, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    }

    /// Returns item/frame counts, logical embedding payload bytes, and actual bytes on disk.
    public func stats() throws -> Stats {
        try Task.checkCancellation()
        guard let database = try openDatabase(createIfMissing: false) else {
            return Stats(items: 0, frames: 0, bytesOnDisk: 0, payloadBytes: 0, byteLimit: byteLimit)
        }
        let counts = try database.readTransaction {
            let itemCount = Int(try database.scalar("SELECT COUNT(*) FROM items"))
            let frameCount = Int(try database.scalar("SELECT COUNT(*) FROM frames"))
            let payloadBytes = try database.totalPayloadBytes()
            return (itemCount, frameCount, payloadBytes)
        }
        let diskBytes = databaseFileBytes(in: database.fileURL.deletingLastPathComponent())
        return Stats(
            items: counts.0,
            frames: counts.1,
            bytesOnDisk: diskBytes,
            payloadBytes: counts.2,
            byteLimit: byteLimit
        )
    }

    // MARK: - Database Lifecycle

    private func openDatabase(createIfMissing: Bool) throws -> IndexDatabase? {
        guard directory.isFileURL else {
            throw LuttyError.message("Semantic index store directory must be a file URL.")
        }

        if !createIfMissing {
            var dirFlag: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &dirFlag),
                  dirFlag.boolValue else {
                return nil
            }
        } else {
            let parent = directory.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try directory.withUnsafeFileSystemRepresentation { path in
                guard let path else {
                    throw LuttyError.message("Semantic index store directory path is invalid.")
                }
                let created = mkdir(path, 0o700)
                guard created == 0 || errno == EEXIST else {
                    throw LuttyError.message("Could not create semantic index directory (errno \(errno)).")
                }
                var info = stat()
                guard lstat(path, &info) == 0,
                      info.st_mode & S_IFMT == S_IFDIR,
                      info.st_uid == geteuid(),
                      info.st_mode & 0o077 == 0 else {
                    throw LuttyError.message("Semantic index directory failed permission checks.")
                }
            }
        }

        let canonicalDirectory = try directory.withUnsafeFileSystemRepresentation { path -> URL in
            // Resolve symlinks (such as /var -> /private/var) so SQLITE_OPEN_NOFOLLOW succeeds.
            guard let path, let resolved = realpath(path, nil) else {
                throw LuttyError.message("Could not resolve canonical path for semantic index directory.")
            }
            defer { free(resolved) }
            return URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: true, relativeTo: nil)
        }

        if createIfMissing {
            Self.excludeFromBackup(canonicalDirectory)
        }

        let file = canonicalDirectory.appending(path: Self.databaseFileName)
        let missing = try file.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else {
                throw LuttyError.message("Semantic index database path is invalid.")
            }
            var info = stat()
            if lstat(path, &info) != 0, errno == ENOENT { return true }
            return false
        }

        if missing {
            guard createIfMissing else { return nil }
            try initializeDatabase(file, in: canonicalDirectory)
        }

        try file.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                throw LuttyError.message("Semantic index database path is invalid.")
            }
            var info = stat()
            guard lstat(path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(),
                  info.st_mode & 0o077 == 0 else {
                throw LuttyError.message("Semantic index database failed permission checks.")
            }
        }

        let database = try IndexDatabase(file: file, busyTimeoutMilliseconds: busyTimeoutMilliseconds)
        try database.validateSchema()
        try database.enableWAL(busyTimeoutMilliseconds: busyTimeoutMilliseconds)
        try database.execute("PRAGMA foreign_keys = ON;")
        return database
    }

    private func initializeDatabase(_ destination: URL, in directory: URL) throws {
        let candidate = directory.appending(path: ".index-\(UUID().uuidString)")
        let descriptor = candidate.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard descriptor >= 0 else {
            throw LuttyError.message("Could not create semantic index database file (errno \(errno)).")
        }
        close(descriptor)
        defer { try? FileManager.default.removeItem(at: candidate) }

        Self.excludeFromBackup(candidate)
        do {
            let database = try IndexDatabase(file: candidate, busyTimeoutMilliseconds: busyTimeoutMilliseconds)
            try database.initializeSchema()
        }

        try candidate.withUnsafeFileSystemRepresentation { source in
            try destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else {
                    throw LuttyError.message("Semantic index database publish path is invalid.")
                }
                guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else {
                    throw LuttyError.message("Could not publish semantic index database (errno \(errno)).")
                }
            }
        }
        Self.excludeFromBackup(destination)
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private func databaseFileBytes(in canonicalDirectory: URL) -> Int64 {
        let names = [
            Self.databaseFileName,
            "\(Self.databaseFileName)-wal",
            "\(Self.databaseFileName)-shm",
        ]
        var total: Int64 = 0
        for name in names {
            let url = canonicalDirectory.appending(path: name)
            url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return }
                var info = stat()
                if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
                    total += Int64(info.st_size)
                }
            }
        }
        return total
    }
}

// MARK: - Private SQLite Connection Wrapper

private final class IndexDatabase {
    let connection: OpaquePointer
    let fileURL: URL
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let schemaVersion: Int32 = 1
    private static let applicationID: Int32 = 0x4C53454D // LSEM

    init(file: URL, busyTimeoutMilliseconds: Int32) throws {
        var opened: OpaquePointer?
        let result = file.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(
                path,
                &opened,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
                nil
            )
        }
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw LuttyError.message("Could not open semantic index database (SQLite error \(result)).")
        }
        self.connection = opened
        self.fileURL = file
        sqlite3_busy_timeout(connection, busyTimeoutMilliseconds)
    }

    deinit {
        sqlite3_close(connection)
    }

    func initializeSchema() throws {
        try transaction {
            try execute("""
                PRAGMA foreign_keys = ON;
                CREATE TABLE items (
                    identity_hash TEXT PRIMARY KEY NOT NULL,
                    path TEXT NOT NULL,
                    model_id TEXT NOT NULL,
                    model_version TEXT NOT NULL,
                    mean_embedding BLOB NOT NULL,
                    updated_at REAL NOT NULL
                );
                CREATE TABLE frames (
                    identity_hash TEXT NOT NULL,
                    time_seconds REAL NOT NULL,
                    embedding BLOB NOT NULL,
                    PRIMARY KEY (identity_hash, time_seconds),
                    FOREIGN KEY (identity_hash) REFERENCES items(identity_hash) ON DELETE CASCADE
                );
                CREATE INDEX items_model ON items (model_id, model_version);
                CREATE INDEX items_path_model ON items (path, model_id, model_version);
                CREATE INDEX items_updated_at ON items (updated_at, identity_hash);
                PRAGMA application_id = \(Self.applicationID);
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        }
    }

    func validateSchema() throws {
        guard try scalar("PRAGMA application_id") == Self.applicationID else {
            throw LuttyError.message("Semantic index database has an unexpected application ID.")
        }
        let version = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
        guard version == Self.schemaVersion else {
            throw LuttyError.message("Semantic index database schema version \(version) is unsupported.")
        }
    }

    func enableWAL(busyTimeoutMilliseconds: Int32) throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int64(busyTimeoutMilliseconds)))
        while true {
            var busy = false
            do {
                try withStatement("PRAGMA journal_mode = WAL") { row in
                    let stepResult = sqlite3_step(row)
                    if (stepResult & 0xFF) == SQLITE_BUSY {
                        busy = true
                        return
                    }
                    try check(stepResult, expecting: SQLITE_ROW)
                    guard let mode = sqlite3_column_text(row, 0),
                          String(cString: mode).lowercased() == "wal" else {
                        throw LuttyError.message("Could not enable WAL mode on semantic index database.")
                    }
                    try done(row)
                }
            } catch {
                if !busy { throw error }
            }
            if !busy { break }
            guard ContinuousClock.now < deadline else {
                throw LuttyError.message("Timed out enabling WAL mode on semantic index database.")
            }
            sqlite3_sleep(5)
        }
        try execute("PRAGMA synchronous = NORMAL; PRAGMA secure_delete = ON;")
    }

    func totalPayloadBytes() throws -> Int64 {
        try scalar("""
            SELECT COALESCE((SELECT SUM(length(mean_embedding)) FROM items), 0)
                 + COALESCE((SELECT SUM(length(embedding)) FROM frames), 0)
            """)
    }

    func evictLRU(byteLimit: Int64, protectedIdentityHash: String) throws {
        if byteLimit <= 0 {
            try execute("DELETE FROM frames; DELETE FROM items;")
            return
        }

        // Payloads are stored whole, so the pages in use bound their total without reading every row.
        let usedPages = try scalar("PRAGMA page_count") - scalar("PRAGMA freelist_count")
        guard try usedPages * scalar("PRAGMA page_size") > byteLimit else { return }
        var currentBytes = try totalPayloadBytes()
        guard currentBytes > byteLimit else { return }

        struct Candidate {
            let identityHash: String
            let byteSize: Int64
        }

        var candidates: [Candidate] = []
        try withStatement("""
            SELECT i.identity_hash,
                   length(i.mean_embedding)
                     + COALESCE((SELECT SUM(length(f.embedding)) FROM frames f WHERE f.identity_hash = i.identity_hash), 0)
            FROM items i
            ORDER BY i.updated_at ASC, i.identity_hash ASC
            """) { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW)
                guard let hash = text(stmt, at: 0) else { continue }
                let bytes = sqlite3_column_int64(stmt, 1)
                candidates.append(Candidate(identityHash: hash, byteSize: bytes))
            }
        }

        try withStatement("DELETE FROM frames WHERE identity_hash = ?") { deleteFrames in
            try withStatement("DELETE FROM items WHERE identity_hash = ?") { deleteItem in
                for candidate in candidates {
                    guard currentBytes > byteLimit else { break }
                    if candidate.identityHash == protectedIdentityHash { continue }
                    try Task.checkCancellation()

                    try bind(candidate.identityHash, to: deleteFrames, at: 1)
                    try done(deleteFrames)
                    try reset(deleteFrames)

                    try bind(candidate.identityHash, to: deleteItem, at: 1)
                    try done(deleteItem)
                    try reset(deleteItem)

                    currentBytes -= candidate.byteSize
                }
            }
        }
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

    func transaction<T>(_ operation: () throws -> T) throws -> T {
        try Task.checkCancellation()
        try execute("BEGIN IMMEDIATE")
        do {
            try Task.checkCancellation()
            let result = try operation()
            try Task.checkCancellation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func check(_ result: Int32, expecting expected: Int32 = SQLITE_OK) throws {
        guard result == expected else {
            throw LuttyError.message("Semantic index SQLite error \(result).")
        }
    }

    func withStatement<T>(_ sql: String, _ operation: (OpaquePointer) throws -> T) throws -> T {
        var prepared: OpaquePointer?
        try check(sqlite3_prepare_v2(connection, sql, -1, &prepared, nil))
        guard let prepared else {
            throw LuttyError.message("Failed to prepare SQLite statement for semantic index.")
        }
        defer { sqlite3_finalize(prepared) }
        return try operation(prepared)
    }

    func bind(_ value: String, to stmt: OpaquePointer, at index: Int32) throws {
        let utf8 = value.utf8CString
        guard let length = Int32(exactly: utf8.count - 1) else {
            throw LuttyError.message("String parameter exceeds SQLite length limit.")
        }
        try utf8.withUnsafeBufferPointer { buffer in
            try check(sqlite3_bind_text(stmt, index, buffer.baseAddress, length, transient))
        }
    }

    func bind(_ value: Data, to stmt: OpaquePointer, at index: Int32) throws {
        if value.isEmpty {
            try check(sqlite3_bind_zeroblob(stmt, index, 0))
        } else {
            try value.withUnsafeBytes { bytes in
                try check(sqlite3_bind_blob(stmt, index, bytes.baseAddress, Int32(bytes.count), transient))
            }
        }
    }

    func done(_ stmt: OpaquePointer) throws {
        try check(sqlite3_step(stmt), expecting: SQLITE_DONE)
    }

    func reset(_ stmt: OpaquePointer) throws {
        try check(sqlite3_reset(stmt))
    }

    func blob(_ stmt: OpaquePointer, at index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) == SQLITE_BLOB else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        if count == 0 { return Data() }
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: count)
    }

    func text(_ stmt: OpaquePointer, at index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: pointer)
    }

    func scalar(_ sql: String) throws -> Int64 {
        try withStatement(sql) { row in
            try check(sqlite3_step(row), expecting: SQLITE_ROW)
            return sqlite3_column_int64(row, 0)
        }
    }

    func execute(_ sql: String) throws {
        try check(sqlite3_exec(connection, sql, nil, nil, nil))
    }
}
