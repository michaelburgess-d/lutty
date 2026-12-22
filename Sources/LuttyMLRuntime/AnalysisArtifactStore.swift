import CryptoKit
import Darwin
import Foundation
import os
import SQLite3

// MARK: - ArtifactLease

/// Read-only lease protecting a cached binary artifact from cross-process eviction
/// while a preview session or queued export reads from it.
///
/// Side-store leases hold a shared POSIX `flock` (`LOCK_SH`) on `leases/<sha256>.lease`.
/// Inline-backed leases return the inline `Data` directly from `mappedData()`. Only reading `url` writes it to a
/// private `0o600` temp file, which release/`deinit` removes.
package final class ArtifactLease: @unchecked Sendable {
    package let byteSize: Int64
    package let sha256: String

    private enum Backing {
        case sideStore(leaseFD: Int32)
        case inline(isMaterialized: Bool)
        case released
    }

    private let fileURL: URL
    private let inlineData: Data?
    private let backing: OSAllocatedUnfairLock<Backing>

    internal init(url: URL, byteSize: Int64, sha256: String, leaseFD: Int32) {
        self.fileURL = url
        self.byteSize = byteSize
        self.sha256 = sha256
        self.inlineData = nil
        self.backing = OSAllocatedUnfairLock(initialState: .sideStore(leaseFD: leaseFD))
    }

    internal init(inlineData: Data, sha256: String, ephemeralDirectory: URL) {
        self.fileURL = ephemeralDirectory.appending(path: ".inline-lease-\(UUID().uuidString)")
        self.byteSize = Int64(inlineData.count)
        self.sha256 = sha256
        self.inlineData = inlineData
        self.backing = OSAllocatedUnfairLock(initialState: .inline(isMaterialized: false))
    }

    /// The artifact's file. If an inline artifact can't be written out, no file exists at the returned URL.
    package var url: URL {
        backing.withLock { current in
            if case .inline(isMaterialized: false) = current, let inlineData,
               (try? Self.write(inlineData, toNewFileAt: fileURL)) != nil {
                current = .inline(isMaterialized: true)
            }
        }
        return fileURL
    }

    private static func write(_ data: Data, toNewFileAt url: URL) throws {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else {
            throw CacheError.unavailable
        }
        do {
            try AnalysisArtifactSideStore.writeAll(data, to: fd)
            close(fd)
        } catch {
            close(fd)
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Returns memory-mapped `Data` for side-store artifacts or the inline `Data` directly.
    package func mappedData() throws -> Data {
        try backing.withLock { current in
            switch current {
            case .released:
                throw CacheError.unavailable
            case .inline:
                guard let inlineData else { throw CacheError.unavailable }
                return inlineData
            case .sideStore:
                return try Data(contentsOf: fileURL, options: .mappedIfSafe)
            }
        }
    }

    /// Explicitly releases the underlying `flock` descriptor and removes any ephemeral temp file (idempotent).
    package func release() {
        let previous: Backing = backing.withLock { current in
            let old = current
            current = .released
            return old
        }
        switch previous {
        case .sideStore(let fd):
            close(fd)
        case .inline(isMaterialized: true):
            try? FileManager.default.removeItem(at: fileURL)
        case .inline(isMaterialized: false), .released:
            break
        }
    }

    deinit {
        release()
    }
}

// MARK: - Side-Store POSIX Helper

internal struct AnalysisArtifactSideStore: Sendable {
    private static let streamChunkSize = 256 * 1024

    let rootDirectory: URL
    var blobsDirectory: URL { rootDirectory.appending(path: "blobs", directoryHint: .isDirectory) }
    var leasesDirectory: URL { rootDirectory.appending(path: "leases", directoryHint: .isDirectory) }

    func blobPrefixDirectory(for sha256: String) -> URL {
        blobsDirectory.appending(path: String(sha256.prefix(2)), directoryHint: .isDirectory)
    }

    func blobURL(for sha256: String) -> URL {
        blobPrefixDirectory(for: sha256).appending(path: "\(sha256).luttybin")
    }

    func leaseURL(for sha256: String) -> URL {
        leasesDirectory.appending(path: "\(sha256).lease")
    }

    struct PublishedBlob {
        let sha256Hex: String
        let sha256Raw: Data
        let byteSize: Int64
        let blobURL: URL
        let leaseFD: Int32?
    }

    enum BlobReadResult {
        case valid(Data)
        case damaged
    }

    // MARK: - Private Directory & Sync Helpers

    func ensurePrivateDirectory(at url: URL) throws {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CacheError.unavailable }
            let created = mkdir(path, 0o700)
            guard created == 0 || errno == EEXIST else { throw CacheError.unavailable }
            var info = stat()
            guard lstat(path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR,
                  info.st_uid == geteuid(),
                  (info.st_mode & 0o077) == 0 else {
                throw CacheError.unavailable
            }
        }
    }

    private func syncDescriptor(_ fd: Int32) throws {
        while true {
            if fcntl(fd, F_FULLFSYNC) == 0 { return }
            let code = errno
            if code == EINTR { continue }
            if code == ENOTSUP || code == EINVAL || code == ENOTTY { break }
            throw CacheError.unavailable
        }
        while true {
            if Darwin.fsync(fd) == 0 { return }
            if errno == EINTR { continue }
            throw CacheError.unavailable
        }
    }

    private func syncDirectory(at url: URL) throws {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw CacheError.unavailable }
        defer { close(fd) }
        try syncDescriptor(fd)
    }

    static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw CacheError.unavailable
                }
                written += count
            }
        }
    }

    // MARK: - Lease Protocol (ABA-Safe Inode Verification)

    /// Acquires `LOCK_SH | LOCK_NB` on `leases/<sha256>.lease` with inode verification.
    /// Returns `nil` if exclusively locked (`EWOULDBLOCK`) or unavailable.
    func openSharedLeaseNonBlocking(sha256: String) -> Int32? {
        guard Self.isLowercaseSHA256Hex(sha256) else { return nil }
        guard (try? ensurePrivateDirectory(at: leasesDirectory)) != nil else { return nil }
        let url = leaseURL(for: sha256)

        for _ in 0..<4 {
            let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else { return nil }

            var fdStat = stat()
            guard fstat(fd, &fdStat) == 0,
                  (fdStat.st_mode & S_IFMT) == S_IFREG,
                  fdStat.st_uid == geteuid(),
                  (fdStat.st_mode & 0o077) == 0 else {
                close(fd)
                return nil
            }

            var lockOK = false
            while true {
                if flock(fd, LOCK_SH | LOCK_NB) == 0 {
                    lockOK = true
                    break
                }
                let code = errno
                if code == EINTR { continue }
                break
            }
            guard lockOK else {
                close(fd)
                return nil
            }

            var pathStat = stat()
            let pathOK = url.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &pathStat) == 0
            }
            if pathOK && pathStat.st_ino == fdStat.st_ino && pathStat.st_dev == fdStat.st_dev {
                return fd
            }
            close(fd)
        }
        return nil
    }

    /// Acquires blocking `LOCK_SH` on `leases/<sha256>.lease` with `EINTR` retry and inode verification.
    func openSharedLeaseBlocking(sha256: String) throws -> Int32 {
        guard Self.isLowercaseSHA256Hex(sha256) else { throw CacheError.unavailable }
        try ensurePrivateDirectory(at: leasesDirectory)
        let url = leaseURL(for: sha256)

        for _ in 0..<8 {
            try Task.checkCancellation()
            let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else { throw CacheError.unavailable }

            var fdStat = stat()
            guard fstat(fd, &fdStat) == 0,
                  (fdStat.st_mode & S_IFMT) == S_IFREG,
                  fdStat.st_uid == geteuid(),
                  (fdStat.st_mode & 0o077) == 0 else {
                close(fd)
                throw CacheError.unavailable
            }

            while flock(fd, LOCK_SH) != 0 {
                if errno == EINTR {
                    if Task.isCancelled {
                        close(fd)
                        throw CancellationError()
                    }
                    continue
                }
                close(fd)
                throw CacheError.unavailable
            }

            var pathStat = stat()
            let pathOK = url.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &pathStat) == 0
            }
            if pathOK && pathStat.st_ino == fdStat.st_ino && pathStat.st_dev == fdStat.st_dev {
                return fd
            }
            close(fd)
        }
        throw CacheError.unavailable
    }

    /// Attempts `LOCK_EX | LOCK_NB` on `leases/<sha256>.lease` with inode verification.
    /// Returns `nil` immediately on `EWOULDBLOCK` (leased by another reader/writer).
    func tryOpenExclusiveLease(sha256: String) -> Int32? {
        guard Self.isLowercaseSHA256Hex(sha256) else { return nil }
        guard (try? ensurePrivateDirectory(at: leasesDirectory)) != nil else { return nil }
        let url = leaseURL(for: sha256)

        for _ in 0..<4 {
            let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            }
            guard fd >= 0 else { return nil }

            var fdStat = stat()
            guard fstat(fd, &fdStat) == 0,
                  (fdStat.st_mode & S_IFMT) == S_IFREG,
                  fdStat.st_uid == geteuid(),
                  (fdStat.st_mode & 0o077) == 0 else {
                close(fd)
                return nil
            }

            var lockOK = false
            while true {
                if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                    lockOK = true
                    break
                }
                if errno == EINTR { continue }
                break
            }
            guard lockOK else {
                close(fd)
                return nil
            }

            var pathStat = stat()
            let pathOK = url.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &pathStat) == 0
            }
            if pathOK && pathStat.st_ino == fdStat.st_ino && pathStat.st_dev == fdStat.st_dev {
                return fd
            }
            close(fd)
        }
        return nil
    }

    func closeLocks(_ locks: inout [String: Int32]) {
        for fd in locks.values {
            close(fd)
        }
        locks.removeAll()
    }

    // MARK: - Staging & Atomic Publish

    /// Stages in-memory `data` (> 64 KiB) to a `0o600` temp file, acquires `LOCK_SH`, and publishes it atomically.
    func stageAndPublish(
        data: Data,
        existingSharedLocks: inout [String: Int32]
    ) throws -> PublishedBlob {
        try ensurePrivateDirectory(at: blobsDirectory)
        let tempURL = blobsDirectory.appending(path: ".tmp-\(UUID().uuidString)")
        let tmpFD = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard tmpFD >= 0 else { throw CacheError.unavailable }

        var tmpClosed = false
        var published = false
        defer {
            if !tmpClosed { close(tmpFD) }
            if !published { try? FileManager.default.removeItem(at: tempURL) }
        }

        let digest = SHA256.hash(data: data)
        let shaHex = AnalysisCacheKey.hexString(digest)
        let shaRaw = Data(digest)
        let byteSize = Int64(data.count)

        try Self.writeAll(data, to: tmpFD)
        try syncDescriptor(tmpFD)
        close(tmpFD)
        tmpClosed = true

        if existingSharedLocks[shaHex] == nil {
            let lockFD = try openSharedLeaseBlocking(sha256: shaHex)
            existingSharedLocks[shaHex] = lockFD
        }

        let targetURL = try publishTempFile(tempURL, sha256: shaHex)
        published = true
        return PublishedBlob(
            sha256Hex: shaHex,
            sha256Raw: shaRaw,
            byteSize: byteSize,
            blobURL: targetURL,
            leaseFD: nil
        )
    }

    /// Streams `sourceFD` through SHA-256 into `blobs/.tmp-<uuid>`, acquires `LOCK_SH`,
    /// publishes atomically, and returns ownership of the `LOCK_SH` FD.
    func stageAndPublishFromDescriptor(
        sourceFD: Int32,
        maxBytes: Int64
    ) throws -> (sha256Hex: String, sha256Raw: Data, byteSize: Int64, blobURL: URL, leaseFD: Int32) {
        try ensurePrivateDirectory(at: blobsDirectory)
        let tempURL = blobsDirectory.appending(path: ".tmp-\(UUID().uuidString)")
        let tmpFD = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard tmpFD >= 0 else { throw CacheError.unavailable }

        var tmpClosed = false
        var published = false
        defer {
            if !tmpClosed { close(tmpFD) }
            if !published { try? FileManager.default.removeItem(at: tempURL) }
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: Self.streamChunkSize)
        var totalBytes: Int64 = 0

        while true {
            try Task.checkCancellation()
            let readCount = Darwin.read(sourceFD, &buffer, buffer.count)
            if readCount == 0 { break }
            if readCount < 0 {
                if errno == EINTR { continue }
                throw CacheError.unavailable
            }
            totalBytes += Int64(readCount)
            if totalBytes > maxBytes {
                throw CacheError.payloadTooLarge(maxBytes)
            }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: readCount))
            }
            var written = 0
            while written < readCount {
                let writeCount = buffer.withUnsafeBytes { raw in
                    Darwin.write(tmpFD, raw.baseAddress!.advanced(by: written), readCount - written)
                }
                if writeCount < 0 {
                    if errno == EINTR { continue }
                    throw CacheError.unavailable
                }
                written += writeCount
            }
        }

        try syncDescriptor(tmpFD)
        close(tmpFD)
        tmpClosed = true

        let digest = hasher.finalize()
        let shaHex = AnalysisCacheKey.hexString(digest)
        let shaRaw = Data(digest)

        let leaseFD = try openSharedLeaseBlocking(sha256: shaHex)
        do {
            let targetURL = try publishTempFile(tempURL, sha256: shaHex)
            published = true
            return (shaHex, shaRaw, totalBytes, targetURL, leaseFD)
        } catch {
            close(leaseFD)
            throw error
        }
    }

    private func publishTempFile(_ tempURL: URL, sha256: String) throws -> URL {
        guard Self.isLowercaseSHA256Hex(sha256) else { throw CacheError.unavailable }
        let prefixDir = blobPrefixDirectory(for: sha256)
        try ensurePrivateDirectory(at: prefixDir)
        let targetURL = blobURL(for: sha256)

        let renameResult: Int32 = tempURL.withUnsafeFileSystemRepresentation { src in
            targetURL.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { errno = EINVAL; return -1 }
                return renamex_np(src, dst, UInt32(RENAME_EXCL))
            }
        }

        if renameResult == 0 {
            try syncDirectory(at: prefixDir)
            return targetURL
        }

        if errno == EEXIST {
            // Verify targetURL is not a symlink or directory, then atomically replace it with our
            // freshly hashed, 0o600, F_FULLFSYNC'd tempURL so re-writing valid bytes always
            // self-heals same-size corruption while keeping already-open reader inodes alive.
            var targetInfo = stat()
            let targetSafe = targetURL.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                if lstat(path, &targetInfo) == 0 {
                    return (targetInfo.st_mode & S_IFMT) == S_IFREG
                }
                return errno == ENOENT
            }
            guard targetSafe else { throw CacheError.unavailable }

            let replaceResult: Int32 = tempURL.withUnsafeFileSystemRepresentation { src in
                targetURL.withUnsafeFileSystemRepresentation { dst in
                    guard let src, let dst else { errno = EINVAL; return -1 }
                    return Darwin.rename(src, dst)
                }
            }
            guard replaceResult == 0 else { throw CacheError.unavailable }
            try syncDirectory(at: prefixDir)
            return targetURL
        }

        throw CacheError.unavailable
    }

    // MARK: - Verification & Unlinking

    func verifyRegularBlob(at url: URL, expectedSize: Int64) -> Bool {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              (info.st_mode & 0o077) == 0,
              Int64(info.st_size) == expectedSize else {
            return false
        }
        return true
    }

    func readAndVerifyBlob(sha256: String, expectedHash: Data, expectedSize: Int64) -> BlobReadResult {
        guard Self.isLowercaseSHA256Hex(sha256), expectedSize >= 0 else { return .damaged }
        let url = blobURL(for: sha256)
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return .damaged }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(),
              (info.st_mode & 0o077) == 0,
              Int64(info.st_size) == expectedSize else {
            return .damaged
        }

        var data = Data()
        data.reserveCapacity(Int(expectedSize))
        var buffer = [UInt8](repeating: 0, count: min(Self.streamChunkSize, max(4096, Int(expectedSize))))
        while Int64(data.count) <= expectedSize {
            let remaining = Int(expectedSize) + 1 - data.count
            let count = Darwin.read(fd, &buffer, min(buffer.count, remaining))
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                return .damaged
            }
            data.append(contentsOf: buffer.prefix(count))
        }

        guard Int64(data.count) == expectedSize else { return .damaged }
        let digest = SHA256.hash(data: data)
        guard Data(digest) == expectedHash, AnalysisCacheKey.hexString(digest) == sha256 else {
            return .damaged
        }
        return .valid(data)
    }

    func unlinkBlobs(_ shas: [String]) {
        for sha in shas {
            unlinkBlob(sha256: sha)
            unlinkLease(sha256: sha)
        }
    }

    func unlinkBlob(sha256: String) {
        guard Self.isLowercaseSHA256Hex(sha256) else { return }
        let url = blobURL(for: sha256)
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = Darwin.unlink(path)
        }
    }

    func unlinkLease(sha256: String) {
        guard Self.isLowercaseSHA256Hex(sha256) else { return }
        let url = leaseURL(for: sha256)
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = Darwin.unlink(path)
        }
    }

    static func isLowercaseSHA256Hex(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }
}

// MARK: - AnalysisCache Side-Store Extensions

extension AnalysisCache {
    /// Stores an artifact from a regular file on disk, keeping payloads `<= 65_536 B` inline in SQLite
    /// and spilling larger payloads (up to `min(byteLimit, 512 MiB)`) to the content-addressed side-store,
    /// returning a live `ArtifactLease` protecting the stored artifact from eviction.
    package func putArtifact(
        fromFile stagedURL: URL,
        for key: AnalysisCacheKey,
        generation: String? = nil
    ) throws -> ArtifactLease {
        try Task.checkCancellation()
        guard stagedURL.isFileURL else { throw CacheError.unavailable }

        let maximumBytes = min(byteLimit, Self.maximumArtifactBytes)
        guard byteLimit > 0 else { throw CacheError.payloadTooLarge(0) }

        let srcFD = stagedURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else { throw CacheError.unavailable }
        defer { close(srcFD) }

        var srcInfo = stat()
        guard fstat(srcFD, &srcInfo) == 0, (srcInfo.st_mode & S_IFMT) == S_IFREG else {
            throw CacheError.unavailable
        }
        let fileSize = Int64(srcInfo.st_size)
        guard fileSize >= 0, fileSize <= maximumBytes else {
            throw CacheError.payloadTooLarge(maximumBytes)
        }

        let opened = try openDatabase()
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)

        // Small payloads stay inline in SQLite (<= 64 KiB).
        if fileSize <= Self.inlinePayloadThresholdBytes {
            var data = Data()
            data.reserveCapacity(Int(fileSize))
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                try Task.checkCancellation()
                let readCount = Darwin.read(srcFD, &buffer, buffer.count)
                if readCount == 0 { break }
                if readCount < 0 {
                    if errno == EINTR { continue }
                    throw CacheError.unavailable
                }
                if Int64(data.count + readCount) > Self.inlinePayloadThresholdBytes {
                    // File grew concurrently past inline threshold; reject cleanly.
                    throw CacheError.unavailable
                }
                data.append(contentsOf: buffer.prefix(readCount))
            }

            let digest = SHA256.hash(data: data)
            let shaHex = AnalysisCacheKey.hexString(digest)
            let shaRaw = Data(digest)

            var heldExclusiveLocks: [String: Int32] = [:]
            var blobsToUnlink: [String] = []
            defer { sideStore.closeLocks(&heldExclusiveLocks) }

            try database.transaction {
                if let generation, try database.generation() != generation { return }
                let order = try database.nextAccessOrder()
                try database.withStatement("""
                    INSERT INTO entries (digest, feature_id, model_id, model_version, schema_version,
                                         payload, payload_hash, byte_size, access_order, blob_sha256)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
                    ON CONFLICT (digest) DO UPDATE SET payload = excluded.payload,
                                                      payload_hash = excluded.payload_hash,
                                                      byte_size = excluded.byte_size,
                                                      access_order = excluded.access_order,
                                                      blob_sha256 = NULL
                    """) { row in
                    try database.bind(key.digest, to: row, at: 1)
                    try database.bind(key.featureID, to: row, at: 2)
                    try database.bind(key.modelID, to: row, at: 3)
                    try database.bind(key.modelVersion, to: row, at: 4)
                    try database.check(sqlite3_bind_int64(row, 5, Int64(key.schemaVersion)))
                    try database.bind(data, to: row, at: 6)
                    try database.bind(shaRaw, to: row, at: 7)
                    try database.check(sqlite3_bind_int64(row, 8, Int64(data.count)))
                    try database.check(sqlite3_bind_int64(row, 9, order))
                    try database.done(row)
                }

                try database.evictToLimit(
                    byteLimit: byteLimit,
                    protectedDigests: [key.digest],
                    sideStore: sideStore,
                    heldExclusiveLocks: &heldExclusiveLocks
                )
                try database.reclaimZeroRefBlobs(
                    sideStore: sideStore,
                    heldExclusiveLocks: &heldExclusiveLocks,
                    blobsToUnlink: &blobsToUnlink
                )
            }
            sideStore.unlinkBlobs(blobsToUnlink)

            return ArtifactLease(
                inlineData: data,
                sha256: shaHex,
                ephemeralDirectory: opened.canonicalDirectory
            )
        }

        // Side-store path (> 64 KiB): stream -> F_FULLFSYNC -> LOCK_SH -> atomic rename -> SQLite commit.
        let published = try sideStore.stageAndPublishFromDescriptor(
            sourceFD: srcFD,
            maxBytes: maximumBytes
        )
        var transferLeaseFD: Int32? = published.leaseFD
        defer {
            if let fd = transferLeaseFD { close(fd) }
        }

        var heldExclusiveLocks: [String: Int32] = [:]
        var blobsToUnlink: [String] = []
        defer { sideStore.closeLocks(&heldExclusiveLocks) }

        try database.transaction {
            if let generation, try database.generation() != generation { return }
            let order = try database.nextAccessOrder()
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
                try database.bind(key.digest, to: row, at: 1)
                try database.bind(key.featureID, to: row, at: 2)
                try database.bind(key.modelID, to: row, at: 3)
                try database.bind(key.modelVersion, to: row, at: 4)
                try database.check(sqlite3_bind_int64(row, 5, Int64(key.schemaVersion)))
                try database.bind(Data(), to: row, at: 6)
                try database.bind(published.sha256Raw, to: row, at: 7)
                try database.check(sqlite3_bind_int64(row, 8, published.byteSize))
                try database.check(sqlite3_bind_int64(row, 9, order))
                try database.bind(published.sha256Hex, to: row, at: 10)
                try database.done(row)
            }

            try database.evictToLimit(
                byteLimit: byteLimit,
                protectedDigests: [key.digest],
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks
            )
            try database.reclaimZeroRefBlobs(
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks,
                blobsToUnlink: &blobsToUnlink
            )
        }

        sideStore.unlinkBlobs(blobsToUnlink)

        let ownedFD = transferLeaseFD!
        transferLeaseFD = nil
        return ArtifactLease(
            url: published.blobURL,
            byteSize: published.byteSize,
            sha256: published.sha256Hex,
            leaseFD: ownedFD
        )
    }

    /// Opens a read-only `ArtifactLease` for `key`, verifying integrity and protecting side-store
    /// blobs with a shared `flock` against concurrent eviction.
    package func openArtifact(
        for key: AnalysisCacheKey,
        touchLRU: Bool = true
    ) throws -> ArtifactLease? {
        try Task.checkCancellation()
        let opened = try openDatabase()
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)

        enum InitialLookup {
            case missing
            case damaged(payloadHash: Data?, blobSHA256: String?)
            case inline(data: Data, sha256: String)
            case sideStore(sha256: String, byteSize: Int64, payloadHash: Data)
        }

        let initial: InitialLookup = try database.readTransaction {
            try database.withStatement("""
                SELECT byte_size, payload, payload_hash, blob_sha256
                FROM entries WHERE digest = ?
                """) { row in
                try database.bind(key.digest, to: row, at: 1)
                let status = sqlite3_step(row)
                if status == SQLITE_DONE { return .missing }
                try database.check(status, expecting: SQLITE_ROW)

                let byteSize = sqlite3_column_int64(row, 0)
                let rawHash = database.blob(row, at: 2)
                let sha = database.text(row, at: 3)
                guard let hash = rawHash, hash.count == 32 else {
                    return .damaged(payloadHash: rawHash, blobSHA256: sha)
                }
                if let sha {
                    guard AnalysisArtifactSideStore.isLowercaseSHA256Hex(sha),
                          AnalysisCacheKey.hexString(hash) == sha,
                          byteSize >= 0 else {
                        return .damaged(payloadHash: hash, blobSHA256: sha)
                    }
                    return .sideStore(sha256: sha, byteSize: byteSize, payloadHash: hash)
                }
                guard let payload = database.blob(row, at: 1),
                      Int64(payload.count) == byteSize,
                      Data(SHA256.hash(data: payload)) == hash else {
                    return .damaged(payloadHash: hash, blobSHA256: nil)
                }
                return .inline(data: payload, sha256: AnalysisCacheKey.hexString(hash))
            }
        }

        switch initial {
        case .missing:
            return nil

        case .damaged(let payloadHash, let blobSHA256):
            bestEffortDeleteDamagedRow(
                DamagedEntryRef(digest: key.digest, payloadHash: payloadHash, blobSHA256: blobSHA256),
                database: database,
                sideStore: sideStore
            )
            return nil

        case .inline(let data, let sha256):
            if touchLRU {
                bestEffortTouchLRU(digest: key.digest, database: database)
            }
            return ArtifactLease(
                inlineData: data,
                sha256: sha256,
                ephemeralDirectory: opened.canonicalDirectory
            )

        case .sideStore(let sha256, let byteSize, let payloadHash):
            guard let leaseFD = sideStore.openSharedLeaseNonBlocking(sha256: sha256) else {
                return nil
            }
            var ownedFD: Int32? = leaseFD
            defer {
                if let fd = ownedFD { close(fd) }
            }

            // Re-verify mapping & ref_count > 0 while holding LOCK_SH.
            let stillValid = try database.readTransaction {
                try database.entryMatchesBlob(digest: key.digest, sha256: sha256, byteSize: byteSize)
            }
            guard stillValid else {
                return nil
            }

            let blobURL = sideStore.blobURL(for: sha256)
            guard sideStore.verifyRegularBlob(at: blobURL, expectedSize: byteSize) else {
                // Release LOCK_SH before attempting best-effort cleanup of the damaged row/blob.
                close(leaseFD)
                ownedFD = nil
                bestEffortDeleteDamagedRow(
                    DamagedEntryRef(digest: key.digest, payloadHash: payloadHash, blobSHA256: sha256),
                    database: database,
                    sideStore: sideStore
                )
                return nil
            }

            if touchLRU {
                bestEffortTouchLRU(digest: key.digest, database: database)
            }

            let transferredFD = ownedFD!
            ownedFD = nil
            return ArtifactLease(
                url: blobURL,
                byteSize: byteSize,
                sha256: sha256,
                leaseFD: transferredFD
            )
        }
    }

    /// Reclaims stale staging temp files (`blobs/.tmp-*`) older than `olderThanTempAge` and any
    /// unleased side-store blob files without a positive reference count in SQLite.
    @discardableResult
    package func sweepOrphanBlobs(olderThanTempAge: TimeInterval = 3600) throws -> Int {
        try Task.checkCancellation()
        let opened = try openDatabase()
        let database = opened.database
        let sideStore = AnalysisArtifactSideStore(rootDirectory: opened.canonicalDirectory)

        var swept = 0
        let now = Date().timeIntervalSince1970
        let cutoff = now - olderThanTempAge

        // Collect all live SHAs in a single read transaction so we never take speculative
        // LOCK_EX or BEGIN IMMEDIATE on live blobs during orphan sweeping.
        let liveSHAs: Set<String> = try database.readTransaction {
            var set: Set<String> = []
            try database.withStatement("SELECT sha256 FROM blobs WHERE ref_count > 0") { row in
                while true {
                    let status = sqlite3_step(row)
                    if status == SQLITE_DONE { break }
                    try database.check(status, expecting: SQLITE_ROW)
                    if let sha = database.text(row, at: 0) {
                        set.insert(sha)
                    }
                }
            }
            return set
        }

        var blobsInfo = stat()
        let blobsExists = sideStore.blobsDirectory.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return lstat(path, &blobsInfo) == 0 && (blobsInfo.st_mode & S_IFMT) == S_IFDIR
        }

        if blobsExists, let topNames = try? FileManager.default.contentsOfDirectory(atPath: sideStore.blobsDirectory.path) {
            for name in topNames {
                try Task.checkCancellation()
                let child = sideStore.blobsDirectory.appending(path: name)

                // 1. Sweep stale .tmp-* staging files.
                if name.hasPrefix(".tmp-") {
                    var info = stat()
                    let st = child.withUnsafeFileSystemRepresentation { path -> Int32 in
                        guard let path else { errno = EINVAL; return -1 }
                        return lstat(path, &info)
                    }
                    guard st == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
                    let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
                    if olderThanTempAge <= 0 || mtime < cutoff {
                        let unlinked = child.withUnsafeFileSystemRepresentation { path -> Bool in
                            guard let path else { return false }
                            return Darwin.unlink(path) == 0
                        }
                        if unlinked { swept += 1 }
                    }
                    continue
                }

                // 2. Scan 2-hex prefix subdirectories for unreferenced .luttybin blobs.
                guard name.utf8.count == 2 else { continue }
                var dirInfo = stat()
                let dirOK = child.withUnsafeFileSystemRepresentation { path -> Bool in
                    guard let path else { return false }
                    return lstat(path, &dirInfo) == 0 && (dirInfo.st_mode & S_IFMT) == S_IFDIR
                }
                guard dirOK, let blobNames = try? FileManager.default.contentsOfDirectory(atPath: child.path) else {
                    continue
                }

                for fileName in blobNames where fileName.hasSuffix(".luttybin") {
                    try Task.checkCancellation()
                    let sha = String(fileName.dropLast(".luttybin".count))
                    guard AnalysisArtifactSideStore.isLowercaseSHA256Hex(sha),
                          sha.hasPrefix(name) else {
                        continue
                    }
                    if liveSHAs.contains(sha) {
                        continue
                    }

                    guard let exFD = sideStore.tryOpenExclusiveLease(sha256: sha) else {
                        // Actively leased; skip.
                        continue
                    }
                    defer { close(exFD) }

                    let isOrphan: Bool = try database.transaction {
                        let refCount: Int64? = try database.withStatement("SELECT ref_count FROM blobs WHERE sha256 = ?") { row in
                            try database.bind(sha, to: row, at: 1)
                            let status = sqlite3_step(row)
                            if status == SQLITE_DONE { return nil }
                            try database.check(status, expecting: SQLITE_ROW)
                            return sqlite3_column_int64(row, 0)
                        }
                        if let refCount, refCount > 0 {
                            return false
                        }
                        if refCount != nil {
                            try database.withStatement("DELETE FROM blobs WHERE sha256 = ? AND ref_count = 0") { del in
                                try database.bind(sha, to: del, at: 1)
                                try database.done(del)
                            }
                        }
                        return true
                    }

                    if isOrphan {
                        let blobPath = child.appending(path: fileName)
                        let unlinked = blobPath.withUnsafeFileSystemRepresentation { path -> Bool in
                            guard let path else { return false }
                            return Darwin.unlink(path) == 0
                        }
                        if unlinked {
                            swept += 1
                        }
                        sideStore.unlinkLease(sha256: sha)
                    }
                }
            }
        }

        // 3. Reclaim any lingering zero-ref rows in `blobs` whose file is already gone on disk.
        var heldExclusiveLocks: [String: Int32] = [:]
        var blobsToUnlink: [String] = []
        defer { sideStore.closeLocks(&heldExclusiveLocks) }
        try database.transaction {
            try database.reclaimZeroRefBlobs(
                sideStore: sideStore,
                heldExclusiveLocks: &heldExclusiveLocks,
                blobsToUnlink: &blobsToUnlink
            )
        }
        for sha in blobsToUnlink {
            let url = sideStore.blobURL(for: sha)
            let unlinked = url.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return Darwin.unlink(path) == 0
            }
            if unlinked {
                swept += 1
            }
            sideStore.unlinkLease(sha256: sha)
        }
        sideStore.closeLocks(&heldExclusiveLocks)

        // 4. Sweep unleased orphan `.lease` files whose SHA is absent from `blobs`.
        var leasesInfo = stat()
        let leasesExists = sideStore.leasesDirectory.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return lstat(path, &leasesInfo) == 0 && (leasesInfo.st_mode & S_IFMT) == S_IFDIR
        }
        if leasesExists, let leaseNames = try? FileManager.default.contentsOfDirectory(atPath: sideStore.leasesDirectory.path) {
            for fileName in leaseNames where fileName.hasSuffix(".lease") {
                try Task.checkCancellation()
                let sha = String(fileName.dropLast(".lease".count))
                guard AnalysisArtifactSideStore.isLowercaseSHA256Hex(sha),
                      !liveSHAs.contains(sha) else {
                    continue
                }
                guard let exFD = sideStore.tryOpenExclusiveLease(sha256: sha) else {
                    continue
                }
                defer { close(exFD) }

                let absentFromBlobs: Bool = try database.transaction {
                    try database.withStatement("SELECT 1 FROM blobs WHERE sha256 = ?") { row in
                        try database.bind(sha, to: row, at: 1)
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { return true }
                        try database.check(status, expecting: SQLITE_ROW)
                        return false
                    }
                }
                if absentFromBlobs {
                    let leasePath = sideStore.leaseURL(for: sha)
                    let unlinked = leasePath.withUnsafeFileSystemRepresentation { path -> Bool in
                        guard let path else { return false }
                        return Darwin.unlink(path) == 0
                    }
                    if unlinked {
                        swept += 1
                    }
                }
            }
        }

        // 5. Sweep stale `.inline-lease-*` ephemeral files left behind by crashed processes.
        if let rootNames = try? FileManager.default.contentsOfDirectory(atPath: sideStore.rootDirectory.path) {
            for name in rootNames where name.hasPrefix(".inline-lease-") {
                try Task.checkCancellation()
                let child = sideStore.rootDirectory.appending(path: name)
                var info = stat()
                let st = child.withUnsafeFileSystemRepresentation { path -> Int32 in
                    guard let path else { errno = EINVAL; return -1 }
                    return lstat(path, &info)
                }
                guard st == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
                let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
                if olderThanTempAge <= 0 || mtime < cutoff {
                    let unlinked = child.withUnsafeFileSystemRepresentation { path -> Bool in
                        guard let path else { return false }
                        return Darwin.unlink(path) == 0
                    }
                    if unlinked { swept += 1 }
                }
            }
        }

        return swept
    }

    // MARK: - Best-Effort Bookkeeping Helpers

    private func bestEffortTouchLRU(digest: String, database: CacheDatabase) {
        sqlite3_busy_timeout(database.connection, min(busyTimeoutMilliseconds, 10))
        defer { sqlite3_busy_timeout(database.connection, busyTimeoutMilliseconds) }
        do {
            try database.transaction {
                let order = try database.nextAccessOrder()
                try database.withStatement("UPDATE entries SET access_order = ? WHERE digest = ?") { touch in
                    try database.check(sqlite3_bind_int64(touch, 1, order))
                    try database.bind(digest, to: touch, at: 2)
                    try database.done(touch)
                }
            }
        } catch {
            // Best-effort LRU touch never fails a verified read.
        }
    }

    private func bestEffortDeleteDamagedRow(
        _ damaged: DamagedEntryRef,
        database: CacheDatabase,
        sideStore: AnalysisArtifactSideStore
    ) {
        var heldExclusiveLocks: [String: Int32] = [:]
        var blobsToUnlink: [String] = []
        defer { sideStore.closeLocks(&heldExclusiveLocks) }
        do {
            try database.transaction {
                try database.deleteDamagedEntries([damaged])
                try database.reclaimZeroRefBlobs(
                    sideStore: sideStore,
                    heldExclusiveLocks: &heldExclusiveLocks,
                    blobsToUnlink: &blobsToUnlink
                )
            }
            sideStore.unlinkBlobs(blobsToUnlink)
        } catch {
            // Best-effort damaged-row cleanup never throws on reader contention.
        }
    }
}
