import CryptoKit
import Foundation
import LuttyFoundation
import os

/// Copies one file from a camera or a card into a folder, which it makes if needed, and checks it. Nothing is ever
/// overwritten: a different file with the same name makes this copy `name (2)`, and an identical one is left alone.
///
/// Bytes go to a hidden file first. An interrupted copy resumes from it. A cancelled one removes it.
struct VerifiedCopy: Sendable {
    private static let sample = 64 << 10
    /// Hidden files this process is writing now.
    private static let active = OSAllocatedUnfairLock(initialState: Set<String>())

    var name: String
    var size: UInt64
    /// Tells apart two files that share a name while either is unfinished.
    var key: String
    var modified: Date
    /// How many bytes to read next.
    var piece: @Sendable () async -> Int
    var read: @Sendable (_ offset: UInt64, _ count: Int) async throws -> Data
    /// The same file, fetched and checked before. On one APFS disk it becomes the copy at once.
    var ready: URL?
    var freeSpace: @Sendable (URL) -> Int64? = { VolumeSpace.availableBytes(for: $0) }

    func run(into folder: URL, progress: (@Sendable (PullProgress) -> Void)? = nil) async throws -> PulledFile {
        let start = ContinuousClock.now
        if let existing = try await identicalCopy(in: folder) {
            return PulledFile(url: existing, bytes: size, sha256: nil, seconds: Self.seconds(since: start), outcome: .alreadyThere)
        }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            throw CameraError.card("\(folder.lastPathComponent) cannot be made: \(error.localizedDescription)")
        }
        let partial = folder.appendingPathComponent(".\(name).\(key).lutty-part")
        guard Self.active.withLock({ $0.insert(partial.path).inserted }) else {
            throw CameraError.card("\(name) is already being copied.")
        }
        defer { Self.active.withLock { _ = $0.remove(partial.path) } }
        if let ready, try await isSame(ready) {
            try? FileManager.default.removeItem(at: partial)
            if clonefile(ready.path, partial.path, 0) == 0 {
                let url: URL
                do { url = try Self.publish(partial, as: name, in: folder) } catch {
                    try? FileManager.default.removeItem(at: partial)
                    throw error
                }
                try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
                progress?(PullProgress(bytes: size, total: size))
                return PulledFile(url: url, bytes: size, sha256: nil, seconds: Self.seconds(since: start), outcome: .copied)
            }
        }
        // The bytes of an earlier attempt already have their space: they are kept, or freed for a new start.
        let held = (try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? UInt64) ?? 0
        if let free = freeSpace(folder), free < Int64(clamping: size - min(size, held)) + 64 << 20 {
            throw CameraError.card("There is not enough space for \(name).")
        }
        do {
            let writer = try PartialFile(partial)
            defer { writer.close() }
            let resumed = try await resume(writer)
            while writer.count < size {
                try Task.checkCancellation()
                let count = min(size - writer.count, UInt64(await piece()))
                try writer.append(try await read(writer.count, Int(count)))
                progress?(PullProgress(bytes: writer.count, total: size))
            }
            try Task.checkCancellation()
            let digest = try writer.finish(expecting: size, name: name)
            let url = try Self.publish(partial, as: name, in: folder)
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            return PulledFile(url: url, bytes: size, sha256: digest, seconds: Self.seconds(since: start),
                              outcome: resumed ? .resumed : .copied)
        } catch {
            // A failed check means the bytes are wrong, so resuming from them would fail again.
            var isDamaged = error is CancellationError
            if case CameraError.verification = error { isDamaged = true }
            if isDamaged { try? FileManager.default.removeItem(at: partial) }
            throw error
        }
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// Keeps the bytes of an earlier attempt if its last part still matches the source.
    private func resume(_ writer: PartialFile) async throws -> Bool {
        guard writer.count > 0, writer.count <= size else {
            try writer.restart()
            return false
        }
        let count = min(UInt64(Self.sample), writer.count)
        let tail = try await read(writer.count - count, Int(count))
        guard try writer.adopt(tail: tail) else {
            try writer.restart()
            return false
        }
        return true
    }

    /// RAW files of one type often share an exact size, so size alone cannot tell two shots apart. The start of
    /// the file holds its capture time, and the middle and end hold picture data.
    private func identicalCopy(in folder: URL) async throws -> URL? {
        for candidate in Self.names(for: name) {
            let url = folder.appendingPathComponent(candidate)
            guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
            if try await isSame(url) { return url }
        }
        return nil
    }

    private func isSame(_ url: URL) async throws -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard try handle.seekToEnd() == size else { return false }
        let length = min(UInt64(Self.sample), size)
        for offset in Set([0, (size - length) / 2, size - length]).sorted() where length > 0 {
            try handle.seek(toOffset: offset)
            let local = try handle.read(upToCount: Int(length)) ?? Data()
            guard try await read(offset, Int(length)) == local else { return false }
        }
        return true
    }

    static func names(for name: String) -> some Sequence<String> {
        let stem = (name as NSString).deletingPathExtension, suffix = (name as NSString).pathExtension
        return (1...9_999).lazy.map { $0 == 1 ? name : "\(stem) (\($0))" + (suffix.isEmpty ? "" : ".\(suffix)") }
    }

    /// Gives the finished file its name in one step that fails if the name was taken meanwhile.
    static func publish(_ partial: URL, as name: String, in folder: URL) throws -> URL {
        for candidate in names(for: name) {
            let url = folder.appendingPathComponent(candidate)
            if renamex_np(partial.path, url.path, UInt32(RENAME_EXCL)) == 0 { return url }
            if errno == EEXIST { continue }
            guard errno == ENOTSUP || errno == EINVAL else {
                throw CameraError.card("\(name) could not be saved: \(String(cString: strerror(errno))).")
            }
            // Some network and card file systems lack an exclusive rename. Reserve the name, then take it over.
            let reserved = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if reserved < 0, errno == EEXIST { continue }
            guard reserved >= 0 else {
                throw CameraError.card("\(name) could not be saved: \(String(cString: strerror(errno))).")
            }
            Darwin.close(reserved)
            guard rename(partial.path, url.path) == 0 else {
                let reason = String(cString: strerror(errno))
                unlink(url.path)
                throw CameraError.card("\(name) could not be saved: \(reason).")
            }
            return url
        }
        throw CameraError.fileExists(name)
    }
}

/// The hidden file a copy is written to, with a running checksum.
private final class PartialFile {
    private let handle: FileHandle
    private var hash = SHA256()
    private(set) var count: UInt64 = 0

    init(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw CameraError.card("\(url.deletingLastPathComponent().lastPathComponent) cannot be written: "
                + "\(String(cString: strerror(errno))).")
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        count = try handle.seekToEnd()
    }

    func restart() throws {
        try handle.truncate(atOffset: 0)
        hash = SHA256()
        count = 0
    }

    func adopt(tail: Data) throws -> Bool {
        try handle.seek(toOffset: count - UInt64(tail.count))
        guard try handle.read(upToCount: tail.count) == tail else { return false }
        hash = try digestOnDisk()
        try handle.seekToEnd()
        return true
    }

    func append(_ data: Data) throws {
        do { try handle.write(contentsOf: data) } catch {
            throw CameraError.card("The copy could not be written: \(error.localizedDescription)")
        }
        hash.update(data: data)
        count += UInt64(data.count)
    }

    /// Flushes, reads the file back from disk and compares it with what was sent.
    func finish(expecting size: UInt64, name: String) throws -> String {
        try handle.synchronize()
        let received = hash.finalize()
        guard try handle.seekToEnd() == size, try digestOnDisk().finalize() == received else {
            throw CameraError.verification("\(name) did not match after it was written.")
        }
        return received.map { String(format: "%02x", $0) }.joined()
    }

    private func digestOnDisk() throws -> SHA256 {
        var digest = SHA256()
        try handle.seek(toOffset: 0)
        while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty { digest.update(data: data) }
        return digest
    }

    func close() { try? handle.close() }
}
