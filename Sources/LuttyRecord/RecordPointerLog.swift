import CoreGraphics
import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

/// Errors thrown while configuring, writing, or reading a Stage 4 pointer-telemetry NDJSON log.
public enum RecordPointerLogError: LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case invalidSample(String)
    case malformedLog(String)
    case payloadTooLarge(byteCount: Int64, limitBytes: Int64)
    case ioFailed(operation: String, path: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(detail):
            return "Invalid pointer log configuration: \(detail)"
        case let .invalidSample(detail):
            return "Invalid pointer sample: \(detail)"
        case let .malformedLog(detail):
            return "Malformed pointer log: \(detail)"
        case let .payloadTooLarge(byteCount, limitBytes):
            return "Pointer log size (\(byteCount) bytes) exceeds the \(limitBytes)-byte limit."
        case let .ioFailed(operation, path, code):
            let reason = String(cString: strerror(code))
            return "Failed to \(operation) pointer log '\(path)': \(reason) (errno \(code))."
        }
    }
}

/// One pointer-position sample stamped on the take's shared monotonic host clock (Plan 82 Stage 4).
///
/// Records pointer position only (no click event tap or Accessibility/Input Monitoring prompt).
public struct RecordPointerSample: Codable, Equatable, Hashable, Sendable {
    public let clockNanoseconds: Int64
    public let x: Double
    public let y: Double
    public let displayID: UInt32?

    public init(
        clockNanoseconds: Int64,
        x: Double,
        y: Double,
        displayID: UInt32? = nil
    ) {
        self.clockNanoseconds = clockNanoseconds
        self.x = x
        self.y = y
        self.displayID = displayID
    }
}

/// Sampling cadence, filename, flush cadence, and file-size bound for Stage 4 pointer telemetry.
public struct RecordPointerSamplingConfiguration: Codable, Equatable, Hashable, Sendable {
    /// Default ~30 Hz sampling interval (33.333 ms).
    public static let defaultIntervalNanoseconds: Int64 = 33_333_333
    public static let defaultFileName = "pointer.ndjson"
    public static let defaultFlushIntervalSamples = 30
    /// Bounded 32 MiB size guard (~3.5+ hours at 30 Hz) so a runaway take cannot fill disk.
    public static let defaultMaxFileBytes: Int64 = 32 * 1024 * 1024

    public let intervalNanoseconds: Int64
    public let fileName: String
    public let flushIntervalSamples: Int
    public let maxFileBytes: Int64

    public init(
        intervalNanoseconds: Int64 = RecordPointerSamplingConfiguration.defaultIntervalNanoseconds,
        fileName: String = RecordPointerSamplingConfiguration.defaultFileName,
        flushIntervalSamples: Int = RecordPointerSamplingConfiguration.defaultFlushIntervalSamples,
        maxFileBytes: Int64 = RecordPointerSamplingConfiguration.defaultMaxFileBytes
    ) {
        self.intervalNanoseconds = intervalNanoseconds
        self.fileName = fileName
        self.flushIntervalSamples = flushIntervalSamples
        self.maxFileBytes = maxFileBytes
    }

    public func validate() throws {
        guard intervalNanoseconds > 0 else {
            throw RecordPointerLogError.invalidConfiguration(
                "Pointer sampling intervalNanoseconds must be positive."
            )
        }
        do {
            _ = try RecordSessionPath.validateLocalFileName(fileName)
        } catch {
            throw RecordPointerLogError.invalidConfiguration(error.localizedDescription)
        }
        guard flushIntervalSamples >= 1 else {
            throw RecordPointerLogError.invalidConfiguration(
                "Pointer log flushIntervalSamples must be at least 1."
            )
        }
        guard maxFileBytes > 0 else {
            throw RecordPointerLogError.invalidConfiguration(
                "Pointer log maxFileBytes must be positive."
            )
        }
    }
}

/// Pure position sampler seam for Stage 4 pointer telemetry.
///
/// Implementations sample pointer coordinates only and NEVER install an Accessibility or
/// Input Monitoring click-tap event monitor (Plan 82 line 149).
public protocol RecordPointerSampler: Sendable {
    func samplePointer(at clockNanoseconds: Int64) -> RecordPointerSample?
}

/// Live macOS pointer-position sampler using `CGEvent(source: nil)?.location` (no event tap, no TCC prompt).
public struct SystemRecordPointerSampler: RecordPointerSampler {
    public init() {}

    public func samplePointer(at clockNanoseconds: Int64) -> RecordPointerSample? {
        guard let location = CGEvent(source: nil)?.location,
              location.x.isFinite, location.y.isFinite else {
            return nil
        }
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        let status = CGGetDisplaysWithPoint(location, 1, &displayID, &count)
        let resolvedDisplay: UInt32? = (status == .success && count > 0) ? UInt32(displayID) : nil
        return RecordPointerSample(
            clockNanoseconds: clockNanoseconds,
            x: Double(location.x),
            y: Double(location.y),
            displayID: resolvedDisplay
        )
    }
}

/// Crash-safe append-only NDJSON sidecar writer (`pointer.ndjson`) with periodic `fsync` and bounded size guard.
public final class RecordPointerLogWriter: @unchecked Sendable {
    public let url: URL
    public let configuration: RecordPointerSamplingConfiguration

    private let lock = NSLock()
    private let encoder: JSONEncoder
    private var fd: Int32 = -1
    private var isClosed = false
    private var samplesSinceSync = 0
    private var _writtenSampleCount = 0
    private var _writtenByteCount: Int64 = 0
    private var _didReachSizeLimit = false

    public init(
        url: URL,
        configuration: RecordPointerSamplingConfiguration = RecordPointerSamplingConfiguration()
    ) throws {
        try configuration.validate()
        guard url.isFileURL else {
            throw RecordPointerLogError.invalidConfiguration("Pointer log URL must be a file URL.")
        }
        let standardized = url.standardizedFileURL
        self.url = standardized
        self.configuration = configuration

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let openedFD = standardized.path.withCString { cPath in
            Darwin.open(cPath, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        }
        guard openedFD >= 0 else {
            throw RecordPointerLogError.ioFailed(operation: "open", path: standardized.path, code: errno)
        }

        var statInfo = stat()
        guard Darwin.fstat(openedFD, &statInfo) == 0 else {
            let code = errno
            _ = Darwin.close(openedFD)
            throw RecordPointerLogError.ioFailed(operation: "stat", path: standardized.path, code: code)
        }
        guard (statInfo.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(openedFD)
            throw RecordPointerLogError.invalidConfiguration(
                "Pointer log target '\(standardized.path)' must be a regular file."
            )
        }

        self.fd = openedFD
        self._writtenByteCount = Int64(statInfo.st_size)
    }

    public convenience init(
        inTakeDirectory takeDirectory: URL,
        configuration: RecordPointerSamplingConfiguration = RecordPointerSamplingConfiguration()
    ) throws {
        try configuration.validate()
        let fileURL = takeDirectory.standardizedFileURL
            .appendingPathComponent(configuration.fileName)
            .standardizedFileURL
        try self.init(url: fileURL, configuration: configuration)
    }

    deinit {
        close()
    }

    public var writtenSampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _writtenSampleCount
    }

    public var writtenByteCount: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _writtenByteCount
    }

    public var didReachSizeLimit: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _didReachSizeLimit
    }

    /// Appends one NDJSON sample line. Returns `false` cleanly if the writer is closed or the
    /// configured `maxFileBytes` size guard has been reached (never crashes an active take).
    @discardableResult
    public func append(_ sample: RecordPointerSample) throws -> Bool {
        guard sample.clockNanoseconds >= 0 else {
            throw RecordPointerLogError.invalidSample("clockNanoseconds must be non-negative.")
        }
        guard sample.x.isFinite, sample.y.isFinite else {
            throw RecordPointerLogError.invalidSample("Pointer coordinates x and y must be finite.")
        }

        lock.lock()
        defer { lock.unlock() }

        guard !isClosed, fd >= 0 else { return false }
        if _didReachSizeLimit { return false }

        var lineData = try encoder.encode(sample)
        lineData.append(0x0A)

        let lineBytes = Int64(lineData.count)
        if _writtenByteCount + lineBytes > configuration.maxFileBytes {
            _didReachSizeLimit = true
            _ = Darwin.fsync(fd)
            samplesSinceSync = 0
            return false
        }

        try writeAll(lineData, to: fd)
        _writtenByteCount += lineBytes
        _writtenSampleCount += 1
        samplesSinceSync += 1

        if samplesSinceSync >= configuration.flushIntervalSamples {
            guard Darwin.fsync(fd) == 0 else {
                throw RecordPointerLogError.ioFailed(operation: "fsync", path: url.path, code: errno)
            }
            samplesSinceSync = 0
        }
        return true
    }

    /// Forces an `fsync` of all appended pointer samples to disk.
    public func flush() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed, fd >= 0 else { return }
        guard Darwin.fsync(fd) == 0 else {
            throw RecordPointerLogError.ioFailed(operation: "fsync", path: url.path, code: errno)
        }
        samplesSinceSync = 0
    }

    /// Flushes and closes the underlying file descriptor. Safe to call multiple times.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        if fd >= 0 {
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
            fd = -1
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw RecordPointerLogError.ioFailed(operation: "write", path: url.path, code: errno)
                }
                offset += written
                remaining -= written
            }
        }
    }
}

/// Crash-safe NDJSON reader for Stage 4 pointer-telemetry sidecar files.
public enum RecordPointerLogReader {
    public static let defaultMaxReadBytes: Int64 = 64 * 1024 * 1024

    public struct ReadResult: Equatable, Sendable {
        public let samples: [RecordPointerSample]
        public let skippedTruncatedLines: Int

        public init(samples: [RecordPointerSample], skippedTruncatedLines: Int) {
            self.samples = samples
            self.skippedTruncatedLines = skippedTruncatedLines
        }
    }

    /// Reads all valid `RecordPointerSample` entries from an NDJSON sidecar file,
    /// gracefully skipping a truncated trailing line left by an abrupt process termination.
    public static func read(
        from url: URL,
        maxBytes: Int64 = RecordPointerLogReader.defaultMaxReadBytes
    ) throws -> ReadResult {
        guard url.isFileURL else {
            throw RecordPointerLogError.invalidConfiguration("Pointer log URL must be a file URL.")
        }
        guard maxBytes > 0 else {
            throw RecordPointerLogError.invalidConfiguration("maxBytes must be positive.")
        }
        let standardized = url.standardizedFileURL
        let fd = standardized.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw RecordPointerLogError.ioFailed(operation: "open", path: standardized.path, code: errno)
        }
        defer { _ = Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            throw RecordPointerLogError.ioFailed(operation: "stat", path: standardized.path, code: errno)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw RecordPointerLogError.malformedLog("Pointer log '\(standardized.path)' is not a regular file.")
        }
        let fileSize = Int64(info.st_size)
        guard fileSize <= maxBytes else {
            throw RecordPointerLogError.payloadTooLarge(byteCount: fileSize, limitBytes: maxBytes)
        }
        guard fileSize > 0 else {
            return ReadResult(samples: [], skippedTruncatedLines: 0)
        }

        var buffer = Data(count: Int(fileSize))
        var totalRead = 0
        try buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while totalRead < Int(fileSize) {
                let count = Darwin.read(fd, base.advanced(by: totalRead), Int(fileSize) - totalRead)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw RecordPointerLogError.ioFailed(operation: "read", path: standardized.path, code: errno)
                }
                if count == 0 { break }
                totalRead += count
            }
        }
        if totalRead < buffer.count {
            buffer.removeSubrange(totalRead..<buffer.count)
        }

        return try parseNDJSON(buffer)
    }

    /// Convenience wrapper returning only the decoded samples (gracefully skipping a truncated trailing line).
    public static func readSamples(
        from url: URL,
        maxBytes: Int64 = RecordPointerLogReader.defaultMaxReadBytes
    ) throws -> [RecordPointerSample] {
        try read(from: url, maxBytes: maxBytes).samples
    }

    /// Pure NDJSON parser useful for in-memory tests and recovery verification.
    public static func parseNDJSON(_ data: Data) throws -> ReadResult {
        guard !data.isEmpty else {
            return ReadResult(samples: [], skippedTruncatedLines: 0)
        }

        // Split on LF (0x0A), keeping non-empty lines while preserving index to identify the final line.
        var nonEmptyLines: [Data] = []
        var lineStart = data.startIndex
        for idx in data.indices where data[idx] == 0x0A {
            var slice = data[lineStart..<idx]
            if slice.last == 0x0D {
                slice = slice.dropLast()
            }
            if !slice.isEmpty {
                nonEmptyLines.append(Data(slice))
            }
            lineStart = data.index(after: idx)
        }
        if lineStart < data.endIndex {
            var tail = data[lineStart..<data.endIndex]
            if tail.last == 0x0D {
                tail = tail.dropLast()
            }
            if !tail.isEmpty {
                nonEmptyLines.append(Data(tail))
            }
        }

        let decoder = JSONDecoder()
        var samples: [RecordPointerSample] = []
        samples.reserveCapacity(nonEmptyLines.count)
        var skippedTruncated = 0

        for (index, lineData) in nonEmptyLines.enumerated() {
            let isLastLine = (index == nonEmptyLines.count - 1)
            do {
                let sample = try decoder.decode(RecordPointerSample.self, from: lineData)
                guard sample.clockNanoseconds >= 0, sample.x.isFinite, sample.y.isFinite else {
                    if isLastLine {
                        skippedTruncated += 1
                        continue
                    }
                    throw RecordPointerLogError.malformedLog(
                        "Invalid pointer sample values at line \(index + 1)."
                    )
                }
                samples.append(sample)
            } catch let error as RecordPointerLogError {
                throw error
            } catch {
                if isLastLine {
                    skippedTruncated += 1
                } else {
                    throw RecordPointerLogError.malformedLog(
                        "Corrupted pointer log entry at line \(index + 1): \(error.localizedDescription)"
                    )
                }
            }
        }

        return ReadResult(samples: samples, skippedTruncatedLines: skippedTruncated)
    }
}
