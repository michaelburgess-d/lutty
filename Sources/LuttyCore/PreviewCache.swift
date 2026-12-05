import CoreImage
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Metal

public struct PreviewCache: Sendable {
    public static let defaultByteLimit: Int64 = 2 * 1024 * 1024 * 1024

    public static var configuredByteLimit: Int64 {
        Int64(SettingsStore.shared.int(for: "cache.preview.maxMB")) * 1024 * 1024
    }

    public struct Key: Hashable, Sendable {
        fileprivate let filename: String

        /// Include the complete rendering recipe in variant for graded or cropped previews.
        public init(source: URL, variant: String, longEdge: Int, time: Double? = nil) throws {
            let url = source.resolvingSymlinksInPath().standardizedFileURL
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let values = [url.path,
                          (attributes[.systemNumber] as? NSNumber)?.stringValue ?? "",
                          (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "",
                          (attributes[.size] as? NSNumber)?.stringValue ?? "",
                          (attributes[.modificationDate] as? Date).map { String($0.timeIntervalSinceReferenceDate) } ?? "",
                          variant, String(longEdge), time.map { String($0) } ?? ""]
            let digest = SHA256.hash(data: try JSONEncoder().encode(values))
            filename = digest.map { String(format: "%02x", $0) }.joined() + ".preview"
        }
    }

    public struct Stats: Codable, Sendable {
        public let entries: Int
        public let bytes: Int64
        public let limitBytes: Int64
    }

    public struct Benchmark: Codable, Sendable {
        public struct Latency: Codable, Sendable {
            public let medianMilliseconds: Double
            public let p95Milliseconds: Double

            fileprivate init(_ samples: [Double]) {
                let sorted = samples.sorted()
                let middle = sorted.count / 2
                medianMilliseconds = sorted.count.isMultiple(of: 2)
                    ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
                p95Milliseconds = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
            }
        }

        public let sampleCount: Int
        public var runs: Int { sampleCount }
        public let longEdge: Int
        public let cold: Latency
        public let warm: Latency
        public let residentSwitchP95Milliseconds: Double
    }

    private struct Entry {
        let url: URL
        let bytes: Int64
        let date: Date
    }

    public let directory: URL
    public let byteLimit: Int64

    public init(directory: URL = URL.cachesDirectory.appending(path: "Lutty/Previews", directoryHint: .isDirectory),
                byteLimit: Int64 = defaultByteLimit) {
        self.directory = directory
        self.byteLimit = max(0, byteLimit)
    }

    public static func configured(
        directory: URL = URL.cachesDirectory.appending(path: "Lutty/Previews", directoryHint: .isDirectory)
    ) -> PreviewCache {
        PreviewCache(directory: directory, byteLimit: configuredByteLimit)
    }

    public func get(_ key: Key) throws -> Data? {
        try locked {
            let url = directory.appending(path: key.filename)
            return try readRegularFile(at: url, updateModificationTime: true)
        }
    }

    @discardableResult
    public func put(_ data: Data, for key: Key) throws -> Bool {
        guard byteLimit > 0, data.count <= byteLimit else { return false }
        return try locked {
            let url = directory.appending(path: key.filename)
            var existing = stat()
            let oldBytes: Int64
            if url.withUnsafeFileSystemRepresentation({ lstat($0, &existing) }) == 0 {
                guard (existing.st_mode & S_IFMT) == S_IFREG else {
                    throw POSIXError((existing.st_mode & S_IFMT) == S_IFLNK ? .ELOOP : .EPERM)
                }
                oldBytes = Int64(existing.st_size)
            } else if errno == ENOENT {
                oldBytes = 0
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let growth = Int64(data.count) - oldBytes
            let roomForOtherEntries = byteLimit - Int64(data.count)
            var otherBytes = max(0, try accountedBytes() - oldBytes)
            if otherBytes > roomForOtherEntries {
                otherBytes = summarize(try prune(to: roomForOtherEntries, excluding: key.filename)).bytes
            }
            let updated = otherBytes + Int64(data.count)
            // Record growth before publishing and shrinkage after it. A stopped writer can
            // overcount, and the next eviction or stats request reconciles the total.
            if growth > 0 { try recordBytes(updated) }
            try writeRegularFile(data, to: url)
            if growth <= 0 { try recordBytes(updated) }
            return true
        }
    }

    public func stats() throws -> Stats {
        try locked {
            let total = summarize(try prune(to: byteLimit))
            try recordBytes(total.bytes)
            return total
        }
    }

    @discardableResult
    public func clear() throws -> Stats {
        try locked {
            for entry in try entries() { try FileManager.default.removeItem(at: entry.url) }
            try recordBytes(0)
            return summarize([])
        }
    }

    /// Measures poster decode, a disk cache hit, and presentation of a resident graded texture.
    /// Uses a temporary cache so benchmark runs leave the active cache intact.
    public static func benchmark(source: URL, runs: Int = 10, longEdge: Int = 320) async throws -> Benchmark {
        guard runs > 0 else { throw LuttyError.message("Benchmark runs must be positive.") }
        let directory = FileManager.default.temporaryDirectory.appending(path: "lutty-preview-\(UUID().uuidString)")
        let cache = PreviewCache(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try Key(source: source, variant: "poster", longEdge: longEdge)
        let engine = GradeEngine()
        let poster = try await PreviewMedia.poster(from: source, longEdge: longEdge)
        let resident = try benchmarkResidentSwitch(poster.image, runs: runs)
        var cold: [Double] = []
        var warm: [Double] = []
        for _ in 0..<runs {
            try Task.checkCancellation()
            var started = ContinuousClock.now
            let poster = try await PreviewMedia.poster(from: source, longEdge: longEdge)
            guard let pixels = engine.context.createCGImage(poster.image, from: poster.image.extent,
                                                            format: .RGBA8, colorSpace: GradeEngine.sRGB) else {
                throw LuttyError.message("Could not rasterize the benchmark preview.")
            }
            cold.append(started.duration(to: .now) / .milliseconds(1))

            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
                throw LuttyError.message("Could not encode the benchmark preview.")
            }
            CGImageDestinationAddImage(output, pixels, nil)
            guard CGImageDestinationFinalize(output), try cache.put(data as Data, for: key) else {
                throw LuttyError.message("Could not store the benchmark preview.")
            }
            started = .now
            guard let cached = try cache.get(key),
                  let image = CGImageSourceCreateWithData(cached as CFData, nil),
                  CGImageSourceCreateImageAtIndex(image, 0, [
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) != nil else {
                throw LuttyError.message("Could not load the benchmark preview.")
            }
            warm.append(started.duration(to: .now) / .milliseconds(1))
        }
        return Benchmark(sampleCount: runs, longEdge: longEdge, cold: .init(cold), warm: .init(warm),
                         residentSwitchP95Milliseconds: resident.p95Milliseconds)
    }

    private static func benchmarkResidentSwitch(_ image: CIImage, runs: Int) throws -> Benchmark.Latency {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw LuttyError.message("Metal is unavailable for the resident preview benchmark.")
        }
        let engine = GradeEngine(context: CIContext(mtlDevice: device, options: GradeEngine.contextOptions))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: Int(image.extent.width), height: Int(image.extent.height), mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        guard let warm = device.makeTexture(descriptor: descriptor),
              let cool = device.makeTexture(descriptor: descriptor),
              let output = device.makeTexture(descriptor: descriptor) else {
            throw LuttyError.message("Could not allocate resident preview textures.")
        }

        func render(_ image: CIImage, to texture: MTLTexture) throws {
            guard let commands = queue.makeCommandBuffer() else {
                throw LuttyError.message("Could not create a preview command buffer.")
            }
            engine.context.render(image, to: texture, commandBuffer: commands, bounds: image.extent,
                                  colorSpace: GradeEngine.sRGB)
            commands.commit()
            commands.waitUntilCompleted()
            if let error = commands.error { throw error }
        }

        var grade = Grade()
        grade.look = Cube(stock: .warm)
        try render(engine.render(image, with: grade), to: warm)
        grade.look = Cube(stock: .cool)
        try render(engine.render(image, with: grade), to: cool)
        let previews = try [warm, cool].map { texture in
            guard let image = CIImage(mtlTexture: texture, options: [.colorSpace: GradeEngine.sRGB]) else {
                throw LuttyError.message("Could not read a resident preview texture.")
            }
            try render(image, to: output)
            return image
        }
        let samples = try (0..<runs).map { index in
            try Task.checkCancellation()
            let started = ContinuousClock.now
            try render(previews[index % previews.count], to: output)
            return started.duration(to: .now) / .milliseconds(1)
        }
        return .init(samples)
    }

    private func entries() throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                            options: .skipsHiddenFiles).compactMap { url in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "preview", name.count == 64, name.allSatisfy(\.isHexDigit) else {
                return nil
            }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return Entry(url: url, bytes: Int64(values.fileSize ?? 0), date: values.contentModificationDate ?? .distantPast)
        }
    }

    private var accountingFile: URL { directory.appending(path: ".bytes") }

    private func accountedBytes() throws -> Int64 {
        if let data = try? readRegularFile(at: accountingFile, updateModificationTime: false),
           let text = String(data: data, encoding: .utf8),
           let count = Int64(text), count >= 0 { return count }
        let count = summarize(try entries()).bytes
        try recordBytes(count)
        return count
    }

    private func recordBytes(_ count: Int64) throws {
        try writeRegularFile(Data(String(count).utf8), to: accountingFile)
    }

    private func readRegularFile(at url: URL, updateModificationTime: Bool) throws -> Data? {
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            if errno == ENOENT || errno == ELOOP || errno == ENOTDIR { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let data = try handle.readToEnd() ?? Data()
        if updateModificationTime, futimens(descriptor, nil) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return data
    }

    private func writeRegularFile(_ data: Data, to destination: URL) throws {
        var existing = stat()
        if destination.withUnsafeFileSystemRepresentation({ lstat($0, &existing) }) == 0 {
            guard (existing.st_mode & S_IFMT) == S_IFREG else {
                throw POSIXError((existing.st_mode & S_IFMT) == S_IFLNK ? .ELOOP : .EPERM)
            }
        } else if errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let staging = directory.appending(path: ".tmp-\(UUID().uuidString)")
        let descriptor = staging.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var closed = false
        defer {
            if !closed { close(descriptor) }
            try? FileManager.default.removeItem(at: staging)
        }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                offset += written
            }
        }
        if close(descriptor) != 0 {
            closed = true
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        closed = true
        let renamed = staging.withUnsafeFileSystemRepresentation { stagedPath in
            destination.withUnsafeFileSystemRepresentation { targetPath in
                rename(stagedPath, targetPath)
            }
        }
        if renamed != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func prune(to limit: Int64, excluding replacement: String? = nil) throws -> [Entry] {
        let entries = try entries().filter { $0.url.lastPathComponent != replacement }
        var bytes = summarize(entries).bytes
        if bytes <= limit { return entries }
        let ordered = entries.sorted { first, second in
            if first.date != second.date { return first.date < second.date }
            return first.url.lastPathComponent < second.url.lastPathComponent
        }
        var removed = 0
        for entry in ordered where bytes > limit {
            try FileManager.default.removeItem(at: entry.url)
            bytes -= entry.bytes
            removed += 1
        }
        return Array(ordered.dropFirst(removed))
    }

    private func summarize(_ entries: [Entry]) -> Stats {
        Stats(entries: entries.count, bytes: entries.reduce(0) { $0 + $1.bytes }, limitBytes: byteLimit)
    }

    private func locked<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = directory.appending(path: ".lock")
        let descriptor = lock.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_CLOEXEC | O_RDWR | O_NOFOLLOW, 0o600)
        }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXError(.EPERM)
        }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return try operation()
    }
}

/// Tracks poster eviction order while visible tiles hold pins.
public struct PinnedLRUCache<Key: Hashable & Sendable>: Sendable {
    private let capacity: Int
    private var accessOrder: [Key] = []
    private var pinnedCounts: [Key: Int] = [:]

    public init(capacity: Int = 256) {
        self.capacity = max(1, capacity)
    }

    public func contains(_ key: Key) -> Bool { accessOrder.contains(key) }
    public func isPinned(_ key: Key) -> Bool { pinnedCounts[key] != nil }

    public mutating func touch(_ key: Key) {
        guard let index = accessOrder.firstIndex(of: key) else { return }
        accessOrder.remove(at: index)
        accessOrder.append(key)
    }

    public mutating func pin(_ key: Key) {
        pinnedCounts[key, default: 0] += 1
        touch(key)
    }

    public mutating func unpin(_ key: Key) -> [Key] {
        guard let count = pinnedCounts[key] else { return [] }
        pinnedCounts[key] = count == 1 ? nil : count - 1
        return evictIfNeeded()
    }

    public mutating func insert(_ key: Key) -> [Key] {
        if let index = accessOrder.firstIndex(of: key) { accessOrder.remove(at: index) }
        accessOrder.append(key)
        return evictIfNeeded()
    }

    /// Clears stored cache membership while preserving active pins.
    public mutating func clearEntries() {
        accessOrder.removeAll()
    }

    private mutating func evictIfNeeded() -> [Key] {
        var evicted: [Key] = []
        while accessOrder.count > capacity, let index = accessOrder.firstIndex(where: { !isPinned($0) }) {
            evicted.append(accessOrder.remove(at: index))
        }
        return evicted
    }
}
