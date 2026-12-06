import CryptoKit
import Darwin
import Foundation

/// Lightweight non-blocking POSIX file identity snapshot `(device, inode, size, mtime, mode)`
/// used to detect cross-process file mutations without reading file contents.
public struct FileStatIdentity: Equatable, Hashable, Sendable {
    public let device: Int32
    public let inode: UInt64
    public let size: Int64
    public let mtimeSeconds: Int
    public let mtimeNanoseconds: Int
    public let mode: UInt16

    public init(stat info: Darwin.stat) {
        self.device = Int32(info.st_dev)
        self.inode = UInt64(info.st_ino)
        self.size = Int64(info.st_size)
        self.mtimeSeconds = Int(info.st_mtimespec.tv_sec)
        self.mtimeNanoseconds = Int(info.st_mtimespec.tv_nsec)
        self.mode = UInt16(info.st_mode)
    }

    /// Captures a non-blocking `lstat` snapshot of `url`, or returns `nil` when the path does not exist.
    public static func stat(at url: URL) -> FileStatIdentity? {
        var info = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &info)
        }
        guard rc == 0 else { return nil }
        return FileStatIdentity(stat: info)
    }
}

/// Hardened cross-process POSIX `flock` helper using `O_NOFOLLOW` + `fstat(S_IFREG)` verification.
public enum POSIXFileLock: Sendable {
    /// Opens (creating if needed) a regular lock file at `lockURL` with `O_NOFOLLOW` and mode `0o600`,
    /// verifies via `fstat` that it is a regular file, acquires `LOCK_EX`, runs `operation`, and closes cleanly.
    public static func withExclusiveLock<T>(
        at lockURL: URL,
        createParentDirectory: Bool = true,
        timeout: Duration? = nil,
        checkCancellation: Bool = false,
        pollInterval: Duration = .milliseconds(10),
        _ operation: () throws -> T
    ) throws -> T {
        let descriptor = try openRegularLockFile(
            at: lockURL,
            createParentDirectory: createParentDirectory
        )
        defer { _ = Darwin.close(descriptor) }
        try acquireFlock(
            descriptor: descriptor,
            operation: LOCK_EX,
            timeout: timeout,
            wait: true,
            checkCancellation: checkCancellation,
            pollInterval: pollInterval
        )
        return try operation()
    }

    /// Async variant of `withExclusiveLock` that uses `Task.sleep` rather than blocking the cooperative thread pool
    /// while waiting on lock contention.
    public static func withExclusiveLockAsync<T>(
        at lockURL: URL,
        createParentDirectory: Bool = true,
        timeout: Duration? = nil,
        pollInterval: Duration = .milliseconds(10),
        _ operation: () async throws -> T
    ) async throws -> T {
        let descriptor = try openRegularLockFile(
            at: lockURL,
            createParentDirectory: createParentDirectory
        )
        defer { _ = Darwin.close(descriptor) }
        try await acquireFlockAsync(
            descriptor: descriptor,
            operation: LOCK_EX,
            timeout: timeout,
            pollInterval: pollInterval
        )
        return try await operation()
    }

    /// Acquires a POSIX `flock` on an already-open descriptor (regular file or directory).
    /// Throws `POSIXError(.EWOULDBLOCK)` when `wait == false` or `timeout` elapses, or `CancellationError`
    /// when `checkCancellation` is enabled and the current task is cancelled.
    public static func acquireFlock(
        descriptor: Int32,
        operation: Int32,
        timeout: Duration? = nil,
        wait: Bool = true,
        checkCancellation: Bool = false,
        pollInterval: Duration = .milliseconds(10)
    ) throws {
        if !wait {
            while flock(descriptor, operation | LOCK_NB) != 0 {
                let code = errno
                if checkCancellation { try Task.checkCancellation() }
                if code == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            if checkCancellation { try Task.checkCancellation() }
            return
        }

        if timeout == nil && !checkCancellation {
            while flock(descriptor, operation) != 0 {
                let code = errno
                if code == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            return
        }

        let clock = ContinuousClock()
        let deadline = timeout.map { clock.now.advanced(by: $0) }
        while flock(descriptor, operation | LOCK_NB) != 0 {
            let code = errno
            if checkCancellation { try Task.checkCancellation() }
            if code == EINTR { continue }
            guard code == EWOULDBLOCK else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            if let deadline, clock.now >= deadline {
                throw POSIXError(.EWOULDBLOCK)
            }
            sleepSync(pollInterval)
        }
        if checkCancellation { try Task.checkCancellation() }
    }

    /// Async `flock` acquisition helper using `Task.sleep` for backoff on contention.
    public static func acquireFlockAsync(
        descriptor: Int32,
        operation: Int32,
        timeout: Duration? = nil,
        pollInterval: Duration = .milliseconds(10)
    ) async throws {
        let clock = ContinuousClock()
        let deadline = timeout.map { clock.now.advanced(by: $0) }
        while flock(descriptor, operation | LOCK_NB) != 0 {
            let code = errno
            try Task.checkCancellation()
            if code == EINTR { continue }
            guard code == EWOULDBLOCK else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            if let deadline, clock.now >= deadline {
                throw POSIXError(.EWOULDBLOCK)
            }
            try await Task.sleep(for: pollInterval)
        }
        try Task.checkCancellation()
    }

    private static func openRegularLockFile(
        at lockURL: URL,
        createParentDirectory: Bool
    ) throws -> Int32 {
        if createParentDirectory {
            try FileManager.default.createDirectory(
                at: lockURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let descriptor = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_CREAT | O_CLOEXEC | O_RDWR | O_NOFOLLOW, mode_t(0o600))
        }
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var info = Darwin.stat()
        guard Darwin.fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(descriptor)
            throw POSIXError(.EPERM)
        }
        return descriptor
    }

    private static func sleepSync(_ duration: Duration) {
        let (seconds, attoseconds) = duration.components
        guard seconds > 0 || attoseconds > 0 else { return }
        var req = timespec(
            tv_sec: Int(clamping: max(0, seconds)),
            tv_nsec: Int(max(0, attoseconds / 1_000_000_000))
        )
        _ = Darwin.nanosleep(&req, nil)
    }
}

/// Fast zero-printf lowercase hexadecimal encoder for SHA-256 digests and raw byte buffers.
public enum SHA256Hex: Sendable {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    public static func encode(_ digest: SHA256.Digest) -> String {
        digest.withUnsafeBytes { encode($0) }
    }

    public static func encode(_ data: Data) -> String {
        data.withUnsafeBytes { encode($0) }
    }

    public static func encode(_ bytes: UnsafeRawBufferPointer) -> String {
        let count = bytes.count * 2
        return String(unsafeUninitializedCapacity: count) { utf8 in
            for (index, byte) in bytes.enumerated() {
                utf8[index * 2] = hexDigits[Int(byte >> 4)]
                utf8[index * 2 + 1] = hexDigits[Int(byte & 0x0f)]
            }
            return count
        }
    }

    public static func hash(_ data: Data) -> String {
        encode(SHA256.hash(data: data))
    }
}

/// Deterministic dual-lane 64-bit FNV-1a UUID builder producing RFC 4122 v5-shaped UUIDs.
public enum DeterministicFNV1a: Sendable {
    public static let defaultSeed1: UInt64 = 0xcbf29ce484222325
    public static let defaultSeed2: UInt64 = 0x517cc1b727220a95
    public static let defaultSalt2: UInt64 = 0x3b
    private static let prime: UInt64 = 0x100000001b3

    public static func uuid(
        for input: String,
        seed1: UInt64 = defaultSeed1,
        seed2: UInt64 = defaultSeed2,
        salt2: UInt64 = defaultSalt2
    ) -> UUID {
        var h1 = seed1
        var h2 = seed2
        for byte in input.utf8 {
            h1 ^= UInt64(byte)
            h1 = h1 &* prime
            h2 ^= UInt64(byte) &+ salt2
            h2 = h2 &* prime
        }
        let b0 = UInt8(truncatingIfNeeded: h1 >> 56)
        let b1 = UInt8(truncatingIfNeeded: h1 >> 48)
        let b2 = UInt8(truncatingIfNeeded: h1 >> 40)
        let b3 = UInt8(truncatingIfNeeded: h1 >> 32)
        let b4 = UInt8(truncatingIfNeeded: h1 >> 24)
        let b5 = UInt8(truncatingIfNeeded: h1 >> 16)
        let b6 = (UInt8(truncatingIfNeeded: h1 >> 8) & 0x0F) | 0x50
        let b7 = UInt8(truncatingIfNeeded: h1)
        let b8 = (UInt8(truncatingIfNeeded: h2 >> 56) & 0x3F) | 0x80
        let b9 = UInt8(truncatingIfNeeded: h2 >> 48)
        let b10 = UInt8(truncatingIfNeeded: h2 >> 40)
        let b11 = UInt8(truncatingIfNeeded: h2 >> 32)
        let b12 = UInt8(truncatingIfNeeded: h2 >> 24)
        let b13 = UInt8(truncatingIfNeeded: h2 >> 16)
        let b14 = UInt8(truncatingIfNeeded: h2 >> 8)
        let b15 = UInt8(truncatingIfNeeded: h2)
        return UUID(uuid: (b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15))
    }
}
