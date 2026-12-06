import CryptoKit
import Darwin
import Foundation
import os

/// Caches parsed table LUTs in memory and as binary files, keyed by the SHA-256 of the file's
/// bytes together with the extension and the parser version.
///
/// Invalidation is by construction: any change to the file's contents gives a new key, and a
/// parser change bumps `parserVersion`, so stale entries are never read. Each binary entry also
/// stores the digest of its own payload and is fully validated before use; anything that does not
/// validate is deleted and the file is parsed again. Values are stored bit for bit, so a cached
/// table renders exactly the pixels a fresh parse would.
final class LUTParseCache: @unchecked Sendable {
    /// Bump whenever parsing, baking or analysis changes what a file produces.
    static let parserVersion = 3
    static let magic = Data("LUTCACHE".utf8)
    static let formatVersion: UInt32 = 1

    /// `LUTTY_LUT_CACHE=off` disables caching; any other value is used as the cache folder.
    static let shared: LUTParseCache? = {
        let setting = ProcessInfo.processInfo.environment["LUTTY_LUT_CACHE"]
        if setting == "off" { return nil }
        if let setting, !setting.isEmpty { return LUTParseCache(directory: URL(fileURLWithPath: setting)) }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        return LUTParseCache(directory: caches?.appending(path: "Lutty/LUTCache", directoryHint: .isDirectory))
    }()

    private final class Entry {
        let content: LUTContent
        init(_ content: LUTContent) { self.content = content }
    }

    private struct Header: Codable {
        struct Table: Codable {
            let dimension: Int
            let isCurve: Bool
            let low: SIMD3<Float>
            let high: SIMD3<Float>
            let extrapolates: Bool
            let byteCount: Int
        }

        let key: String
        let fileTitle: String?
        let kind: Cube.Kind
        let metadata: Cube.Metadata
        let tables: [Table]
        let payloadDigest: String
    }

    private struct Metrics: Sendable {
        var diskHits = 0
        var parses = 0
    }

    let directory: URL?
    let byteLimit: Int
    private let memory = NSCache<NSString, Entry>()
    private let metrics = OSAllocatedUnfairLock(initialState: Metrics())
    private let diskLock = NSLock()

    var diskHits: Int { metrics.withLock { $0.diskHits } }
    var parses: Int { metrics.withLock { $0.parses } }

    init(directory: URL?, byteLimit: Int = 512 * 1024 * 1024, memoryLimit: Int = 256 * 1024 * 1024) {
        self.directory = directory
        self.byteLimit = byteLimit
        memory.totalCostLimit = memoryLimit
    }

    static func key(for data: Data, ext: String) -> String {
        let digest = Self.digest(data)
        return "\(digest)-\(ext)-p\(parserVersion)"
    }

    /// The parsed content of these bytes, from memory, disk or a fresh parse.
    func content(_ data: Data, ext: String) throws -> LUTContent {
        let key = Self.key(for: data, ext: ext)
        if let entry = memory.object(forKey: key as NSString) { return entry.content }
        if let stored = read(key) {
            metrics.withLock { $0.diskHits += 1 }
            memory.setObject(Entry(stored), forKey: key as NSString, cost: Self.byteCount(stored))
            return stored
        }
        let fresh = try Cube.parseContent(data, ext: ext)
        metrics.withLock { $0.parses += 1 }
        memory.setObject(Entry(fresh), forKey: key as NSString, cost: Self.byteCount(fresh))
        write(fresh, key: key)
        return fresh
    }

    /// Drops the in-memory entries, so the next lookup reads the binary files.
    func clearMemory() {
        memory.removeAllObjects()
    }

    static func byteCount(_ content: LUTContent) -> Int {
        content.tables.reduce(0) { $0 + $1.storage.count }
    }

    func fileURL(for key: String) -> URL? {
        directory?.appending(path: key + ".lutcache")
    }

    private func withDiskLock<T>(in directory: URL, createDirectory: Bool, _ operation: () throws -> T) -> T? {
        diskLock.withLock {
            if createDirectory {
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                } catch {
                    return nil
                }
            } else if !FileManager.default.fileExists(atPath: directory.path) {
                return nil
            }
            let lockURL = directory.appending(path: ".lutcache.lock")
            let descriptor = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return open(path, O_CREAT | O_CLOEXEC | O_RDWR | O_NOFOLLOW, 0o600)
            }
            guard descriptor >= 0 else { return nil }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                return nil
            }
            while flock(descriptor, LOCK_EX) != 0 {
                if errno != EINTR { return nil }
            }
            return try? operation()
        }
    }

    // MARK: Disk format: magic, version, header length, JSON header, payload.

    private func write(_ content: LUTContent, key: String) {
        guard let directory, let url = fileURL(for: key) else { return }
        var payload = Data()
        var tables: [Header.Table] = []
        for table in content.tables {
            let bytes = StyleTable.valueCount(dimension: table.dimension, isCurve: table.isCurve) * MemoryLayout<Float>.size
            payload.append(table.storage.prefix(bytes))
            tables.append(Header.Table(dimension: table.dimension, isCurve: table.isCurve, low: table.low,
                                       high: table.high, extrapolates: table.extrapolates, byteCount: bytes))
        }
        let header = Header(key: key, fileTitle: content.fileTitle, kind: content.kind, metadata: content.metadata,
                            tables: tables, payloadDigest: Self.digest(payload))
        guard let json = try? JSONEncoder().encode(header) else { return }
        var file = Self.magic
        withUnsafeBytes(of: Self.formatVersion.littleEndian) { file.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { file.append(contentsOf: $0) }
        file.append(json)
        file.append(payload)
        _ = withDiskLock(in: directory, createDirectory: true) {
            try file.write(to: url, options: .atomic)
            pruneLocked(in: directory, keeping: url)
        }
    }

    private func read(_ key: String) -> LUTContent? {
        guard let directory, let url = fileURL(for: key) else { return nil }
        return withDiskLock(in: directory, createDirectory: false) { () -> LUTContent? in
            guard let file = try? Data(contentsOf: url) else {
                return nil
            }
            guard let stored = Self.decode(file, key: key) else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return stored
        } ?? nil
    }

    static func decode(_ file: Data, key: String) -> LUTContent? {
        let prefix = magic.count + 8
        guard file.count >= prefix, file.prefix(magic.count) == magic else { return nil }
        let words = file.dropFirst(magic.count)
        let version = words.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let headerLength = words.withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        }
        guard version == formatVersion, headerLength > 0, file.count >= prefix + headerLength,
              let header = try? JSONDecoder().decode(Header.self, from: file.subdata(in: (file.startIndex + prefix)
                ..< (file.startIndex + prefix + headerLength))),
              header.key == key, !header.tables.isEmpty, header.tables.count <= 4 else { return nil }
        let payload = file.subdata(in: (file.startIndex + prefix + headerLength) ..< file.endIndex)
        guard digest(payload) == header.payloadDigest else { return nil }
        var tables: [StyleTable] = []
        var offset = payload.startIndex
        for descriptor in header.tables {
            let limit = descriptor.isCurve ? 65_536 : 144
            guard (2...limit).contains(descriptor.dimension),
                  descriptor.byteCount == StyleTable.valueCount(dimension: descriptor.dimension,
                                                                isCurve: descriptor.isCurve) * MemoryLayout<Float>.size,
                  descriptor.byteCount <= payload.endIndex - offset,
                  validSpan(descriptor.low, descriptor.high) else { return nil }
            let bytes = payload.subdata(in: offset ..< offset + descriptor.byteCount)
            offset += descriptor.byteCount
            let finite = bytes.withUnsafeBytes { raw in
                raw.bindMemory(to: Float.self).allSatisfy(\.isFinite)
            }
            guard finite else { return nil }
            tables.append(StyleTable(dimension: descriptor.dimension, isCurve: descriptor.isCurve, storage: bytes,
                                     low: descriptor.low, high: descriptor.high, extrapolates: descriptor.extrapolates))
        }
        guard offset == payload.endIndex else { return nil }
        return LUTContent(fileTitle: header.fileTitle, kind: header.kind, tables: tables, metadata: header.metadata)
    }

    private static func validSpan(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Bool {
        let span = high - low
        return (0..<3).allSatisfy { span[$0].isFinite && span[$0] > 0 && low[$0].isFinite }
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).withUnsafeBytes { bytes in
            let count = bytes.count * 2
            return String(unsafeUninitializedCapacity: count) { utf8 in
                for (index, byte) in bytes.enumerated() {
                    utf8[index * 2] = hexDigits[Int(byte >> 4)]
                    utf8[index * 2 + 1] = hexDigits[Int(byte & 0x0f)]
                }
                return count
            }
        }
    }

    /// Removes the least recently used entries once the folder exceeds `byteLimit`.
    /// Must be called while holding `withDiskLock`.
    private func pruneLocked(in directory: URL, keeping kept: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: .skipsHiddenFiles) else { return }
        var entries = files.filter { $0.pathExtension == "lutcache" }.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                return nil
            }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > byteLimit else { return }
        entries.sort { $0.2 < $1.2 }
        for (url, size, _) in entries where total > byteLimit && url.standardizedFileURL != kept.standardizedFileURL {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}
