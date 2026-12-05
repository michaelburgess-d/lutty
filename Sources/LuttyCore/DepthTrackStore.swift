import Compression
import CoreGraphics
import CoreMedia
import Foundation
import os

/// Continuous analyzed depth source-time interval in seconds.
public struct DepthTrackRange: Codable, Hashable, Sendable {
    public let start: Double
    public let end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = max(start, end)
    }

    public func contains(_ seconds: Double, tolerance: Double) -> Bool {
        seconds >= start - tolerance && seconds <= end + tolerance
    }
}

/// Summary metadata for one temporally stabilized shot inside a `.ldepth` pack.
public struct DepthShotSummary: Codable, Equatable, Hashable, Sendable {
    public let start: Double
    public let end: Double
    public let temporalJitter: Double

    public init(start: Double, end: Double, temporalJitter: Double) {
        self.start = start
        self.end = max(start, end)
        self.temporalJitter = max(0, temporalJitter)
    }
}

/// One uncompressed 16-bit (`UInt16`, `0 = near`, `65535 = far`) depth frame handed to `DepthTrackStore`.
public struct DepthTrackFrameInput: Sendable {
    public let pts: CMTime
    public let shotIndex: Int32
    public let pixels: [UInt16]
    public let flags: UInt32

    public init(pts: CMTime, shotIndex: Int32 = 0, pixels: [UInt16], flags: UInt32 = 0) {
        self.pts = pts
        self.shotIndex = shotIndex
        self.pixels = pixels
        self.flags = flags
    }
}

/// Pre-compressed 16-bit depth frame stored while streaming video stabilization so full clips never stay uncompressed in RAM.
internal struct DepthTrackCompressedFrame: Sendable {
    let pts: CMTime
    let shotIndex: Int32
    let payload: Data
    let flags: UInt32
}

/// Indexed frame record inside a `.ldepth` v1 pack.
public struct DepthTrackFrameRecord: Equatable, Sendable {
    public let ptsValue: Int64
    public let ptsScale: Int32
    public let shotIndex: Int32
    public let chunkOffset: UInt64
    public let compressedSize: UInt32
    public let flags: UInt32

    public var pts: CMTime {
        CMTime(value: ptsValue, timescale: max(1, ptsScale))
    }

    public var seconds: Double {
        pts.seconds
    }
}

/// Global bounded decoded-frame LRU cache for `.ldepth` playback and export.
/// Enforces Plan 11's memory budget: at most 24 decoded frames per track and a hard 32 MB RAM cap across all tracks.
public final class DepthTrackFrameCache: @unchecked Sendable {
    public static let shared = DepthTrackFrameCache()
    public static let defaultMaxFramesPerTrack = 24
    public static let defaultMaxTotalBytes = 32 * 1024 * 1024

    private struct CacheKey: Hashable {
        let trackKey: String
        let frameIndex: Int
    }

    private struct Entry {
        let key: CacheKey
        let image: CGImage
        let pixels: [UInt16]?
        let bytes: Int
        var sequence: UInt64
    }

    private struct State {
        var entries: [CacheKey: Entry] = [:]
        var trackIndices: [String: Set<Int>] = [:]
        var totalBytes: Int = 0
        var clock: UInt64 = 0
    }

    public let maxFramesPerTrack: Int
    public let maxTotalBytes: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(
        maxFramesPerTrack: Int = defaultMaxFramesPerTrack,
        maxTotalBytes: Int = defaultMaxTotalBytes
    ) {
        self.maxFramesPerTrack = max(1, maxFramesPerTrack)
        self.maxTotalBytes = max(1024, maxTotalBytes)
    }

    public func image(trackKey: String, frameIndex: Int) -> CGImage? {
        frame(trackKey: trackKey, frameIndex: frameIndex)?.image
    }

    public func pixels(trackKey: String, frameIndex: Int) -> [UInt16]? {
        state.withLock { s in
            let key = CacheKey(trackKey: trackKey, frameIndex: frameIndex)
            guard var entry = s.entries[key], let pixels = entry.pixels else { return nil }
            s.clock &+= 1
            entry.sequence = s.clock
            s.entries[key] = entry
            return pixels
        }
    }

    public func frame(trackKey: String, frameIndex: Int) -> (image: CGImage, pixels: [UInt16]?)? {
        state.withLock { s in
            let key = CacheKey(trackKey: trackKey, frameIndex: frameIndex)
            guard var entry = s.entries[key] else { return nil }
            s.clock &+= 1
            entry.sequence = s.clock
            s.entries[key] = entry
            return (entry.image, entry.pixels)
        }
    }

    public func insert(_ image: CGImage, bytes: Int, trackKey: String, frameIndex: Int) {
        insert(image, pixels: nil, bytes: bytes, trackKey: trackKey, frameIndex: frameIndex)
    }

    public func insert(_ image: CGImage, pixels: [UInt16]?, bytes: Int, trackKey: String, frameIndex: Int) {
        let clampedBytes = max(1, bytes)
        state.withLock { s in
            let key = CacheKey(trackKey: trackKey, frameIndex: frameIndex)
            if let existing = s.entries.removeValue(forKey: key) {
                s.totalBytes -= existing.bytes
            }
            s.clock &+= 1
            s.entries[key] = Entry(key: key, image: image, pixels: pixels, bytes: clampedBytes, sequence: s.clock)
            s.trackIndices[trackKey, default: []].insert(frameIndex)
            s.totalBytes += clampedBytes

            // 1. Enforce per-track frame cap (24 frames).
            while let indices = s.trackIndices[trackKey], indices.count > maxFramesPerTrack {
                guard let victimIndex = indices.min(by: { lhs, rhs in
                    let a = s.entries[CacheKey(trackKey: trackKey, frameIndex: lhs)]?.sequence ?? 0
                    let b = s.entries[CacheKey(trackKey: trackKey, frameIndex: rhs)]?.sequence ?? 0
                    return a < b
                }) else { break }
                let victimKey = CacheKey(trackKey: trackKey, frameIndex: victimIndex)
                if let removed = s.entries.removeValue(forKey: victimKey) {
                    s.totalBytes -= removed.bytes
                }
                s.trackIndices[trackKey]?.remove(victimIndex)
            }

            // 2. Enforce global RAM cap (32 MB across all tracks).
            while s.totalBytes > maxTotalBytes, !s.entries.isEmpty {
                guard let victim = s.entries.values.min(by: { $0.sequence < $1.sequence }) else { break }
                s.entries.removeValue(forKey: victim.key)
                s.totalBytes -= victim.bytes
                s.trackIndices[victim.key.trackKey]?.remove(victim.key.frameIndex)
                if s.trackIndices[victim.key.trackKey]?.isEmpty == true {
                    s.trackIndices.removeValue(forKey: victim.key.trackKey)
                }
            }
        }
    }

    public var totalBytes: Int {
        state.withLock(\.totalBytes)
    }

    public func frameCount(forTrack trackKey: String) -> Int {
        state.withLock { $0.trackIndices[trackKey]?.count ?? 0 }
    }

    public func removeAll(forTrack trackKey: String? = nil) {
        state.withLock { s in
            guard let trackKey else {
                s.entries.removeAll()
                s.trackIndices.removeAll()
                s.totalBytes = 0
                return
            }
            guard let indices = s.trackIndices.removeValue(forKey: trackKey) else { return }
            for idx in indices {
                if let removed = s.entries.removeValue(forKey: CacheKey(trackKey: trackKey, frameIndex: idx)) {
                    s.totalBytes -= removed.bytes
                }
            }
        }
    }
}

/// Read-only handle to a `.ldepth` v1 chunked LZ4 16-bit depth pack, holding an `ArtifactLease`
/// (when backed by `AnalysisArtifactStore`) so LRU eviction cannot delete the pack while active.
public final class DepthTrackHandle: @unchecked Sendable, Equatable {
    public let key: String
    public let width: Int
    public let height: Int
    public let records: [DepthTrackFrameRecord]
    public let shots: [DepthShotSummary]
    public let coverageRanges: [DepthTrackRange]
    public let nominalFrameDuration: Double
    public let byteSize: Int64

    public var frameCount: Int { records.count }

    private let lease: ArtifactLease?
    private let packData: Data
    private let frameCache: DepthTrackFrameCache

    internal init(
        key: String,
        width: Int,
        height: Int,
        records: [DepthTrackFrameRecord],
        shots: [DepthShotSummary],
        coverageRanges: [DepthTrackRange],
        nominalFrameDuration: Double,
        byteSize: Int64,
        lease: ArtifactLease?,
        packData: Data,
        frameCache: DepthTrackFrameCache
    ) {
        self.key = key
        self.width = width
        self.height = height
        self.records = records
        self.shots = shots
        self.coverageRanges = coverageRanges
        self.nominalFrameDuration = nominalFrameDuration
        self.byteSize = byteSize
        self.lease = lease
        self.packData = packData
        self.frameCache = frameCache
    }

    public static func == (lhs: DepthTrackHandle, rhs: DepthTrackHandle) -> Bool {
        lhs.key == rhs.key && lhs.frameCount == rhs.frameCount && lhs.byteSize == rhs.byteSize
    }

    public func covers(sourceSeconds seconds: Double) -> Bool {
        guard seconds.isFinite, !coverageRanges.isEmpty else { return false }
        let tolerance = max(1e-3, 1.5 * nominalFrameDuration)
        return coverageRanges.contains { $0.contains(seconds, tolerance: tolerance) }
    }

    public func covers(rangeStart: Double, rangeEnd: Double) -> Bool {
        guard rangeStart.isFinite, rangeEnd.isFinite, !coverageRanges.isEmpty else { return false }
        let lo = min(rangeStart, rangeEnd)
        let hi = max(rangeStart, rangeEnd)
        let tolerance = max(1e-3, 1.5 * nominalFrameDuration)
        let expanded = coverageRanges
            .filter { $0.start.isFinite && $0.end.isFinite }
            .map { (start: $0.start - tolerance, end: $0.end + tolerance) }
            .sorted { $0.start < $1.start }
        guard !expanded.isEmpty else { return false }
        var merged: [(start: Double, end: Double)] = []
        for interval in expanded {
            if let last = merged.last, interval.start <= last.end + 1e-6 {
                merged[merged.count - 1].end = max(last.end, interval.end)
            } else {
                merged.append(interval)
            }
        }
        return merged.contains { $0.start <= lo && $0.end >= hi }
    }

    internal func rawCompressedFrame(at index: Int) -> DepthTrackCompressedFrame? {
        guard records.indices.contains(index) else { return nil }
        let record = records[index]
        guard let start = Int(exactly: record.chunkOffset),
              let length = Int(exactly: record.compressedSize),
              start >= DepthTrackStore.headerBytes,
              length > 0 else { return nil }
        let (end, overflow) = start.addingReportingOverflow(length)
        guard !overflow, end <= packData.count else { return nil }
        return DepthTrackCompressedFrame(
            pts: record.pts,
            shotIndex: record.shotIndex,
            payload: Data(packData[start..<end]),
            flags: record.flags
        )
    }

    public func frame(atSourceTime sourceTime: CMTime) -> CGImage? {
        frameWithTag(atSourceTime: sourceTime)?.image
    }

    public func frame(atSourceSeconds seconds: Double) -> CGImage? {
        guard seconds.isFinite else { return nil }
        return frame(atSourceTime: CMTime(seconds: max(0, seconds), preferredTimescale: 600_000))
    }

    public func frameWithTag(atSourceTime sourceTime: CMTime) -> (image: CGImage, cacheTag: String)? {
        guard sourceTime.isNumeric, !records.isEmpty else { return nil }
        let targetSeconds = sourceTime.seconds
        guard targetSeconds.isFinite else { return nil }
        let tolerance = max(1e-3, 1.5 * nominalFrameDuration)
        guard coverageRanges.isEmpty || coverageRanges.contains(where: { $0.contains(targetSeconds, tolerance: tolerance) }) else {
            return nil
        }
        guard let index = nearestRecordIndex(to: targetSeconds, maxDistance: tolerance),
              let cgImage = decodeFrame(at: index) else {
            return nil
        }
        return (cgImage, "\(key)#\(index)")
    }

    public func sampleDepth(atNormalizedSourcePoint point: CGPoint, atSourceTime sourceTime: CMTime) -> Double? {
        guard sourceTime.isNumeric, !records.isEmpty else { return nil }
        let targetSeconds = sourceTime.seconds
        guard targetSeconds.isFinite else { return nil }
        let tolerance = max(1e-3, 1.5 * nominalFrameDuration)
        guard let index = nearestRecordIndex(to: targetSeconds, maxDistance: tolerance),
              let pixels = decodePixels(at: index) else {
            return nil
        }
        return DepthMap.bilinearSample(pixels: pixels, width: width, height: height, nx: Double(point.x), ny: Double(point.y))
    }

    /// Decodes the raw 16-bit (`UInt16`) depth pixels for frame `index`, backed by `DepthTrackFrameCache`
    /// so repeated `sampleDepth` calls on hover or per-frame renders are O(1) without LZ4 decompression.
    public func decodePixels(at index: Int) -> [UInt16]? {
        guard records.indices.contains(index) else { return nil }
        if let cached = frameCache.pixels(trackKey: key, frameIndex: index) {
            return cached
        }
        if let decoded = decodeFrameAndPixels(at: index) {
            return decoded.pixels
        }
        return decodePixelsFromPack(at: index)
    }

    /// Decodes frame `index` as a 16-bit grayscale `CGImage`, backed by `DepthTrackFrameCache` (24-frame / 32 MB LRU).
    public func decodeFrame(at index: Int) -> CGImage? {
        decodeFrameAndPixels(at: index)?.image
    }

    private func decodeFrameAndPixels(at index: Int) -> (image: CGImage, pixels: [UInt16])? {
        guard records.indices.contains(index) else { return nil }
        if let cached = frameCache.frame(trackKey: key, frameIndex: index), let pixels = cached.pixels {
            return (cached.image, pixels)
        }
        guard let pixels = decodePixelsFromPack(at: index),
              let image = DepthMap.makeGray16Image(pixels: pixels, width: width, height: height) else {
            return nil
        }
        // Account for both the CGImage 16-bit backing buffer and the cached [UInt16] pixel array.
        let totalBytes = pixels.count * MemoryLayout<UInt16>.stride * 2
        frameCache.insert(image, pixels: pixels, bytes: totalBytes, trackKey: key, frameIndex: index)
        return (image, pixels)
    }

    private func decodePixelsFromPack(at index: Int) -> [UInt16]? {
        guard records.indices.contains(index) else { return nil }
        let record = records[index]
        guard width > 0, height > 0,
              width <= DepthTrackStore.maxDimension,
              height <= DepthTrackStore.maxDimension else { return nil }
        let (pixelCount, mulOverflow1) = width.multipliedReportingOverflow(by: height)
        let (expectedBytes, mulOverflow2) = pixelCount.multipliedReportingOverflow(by: MemoryLayout<UInt16>.stride)
        guard !mulOverflow1, !mulOverflow2, expectedBytes > 0, expectedBytes <= DepthTrackStore.maxFrameBytes else { return nil }
        guard let start = Int(exactly: record.chunkOffset),
              let length = Int(exactly: record.compressedSize),
              start >= DepthTrackStore.headerBytes,
              length > 0 else { return nil }
        let (end, addOverflow) = start.addingReportingOverflow(length)
        guard !addOverflow, end <= packData.count else { return nil }

        var rawBytes = [UInt8](repeating: 0, count: expectedBytes)
        let isUncompressed = (record.flags & DepthTrackStore.flagUncompressed) != 0
        if isUncompressed {
            guard length == expectedBytes else { return nil }
            packData.copyBytes(to: &rawBytes, from: start..<end)
        } else {
            let written: Int = packData.withUnsafeBytes { rawSrc in
                rawBytes.withUnsafeMutableBytes { rawDst in
                    guard let srcBase = rawSrc.baseAddress?.advanced(by: start).assumingMemoryBound(to: UInt8.self),
                          let dstBase = rawDst.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return 0
                    }
                    return compression_decode_buffer(
                        dstBase,
                        expectedBytes,
                        srcBase,
                        length,
                        nil,
                        COMPRESSION_LZ4
                    )
                }
            }
            guard written == expectedBytes else { return nil }
        }

        var pixels = [UInt16](repeating: 0, count: pixelCount)
        rawBytes.withUnsafeBytes { src in
            let le = src.bindMemory(to: UInt16.self)
            for i in 0..<pixelCount {
                pixels[i] = UInt16(littleEndian: le[i])
            }
        }
        return pixels
    }

    private func nearestRecordIndex(to seconds: Double, maxDistance: Double) -> Int? {
        var lo = 0
        var hi = records.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if records[mid].seconds < seconds {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var bestIndex: Int?
        var bestDist = Double.infinity
        for candidate in [lo - 1, lo] where records.indices.contains(candidate) {
            let dist = abs(records[candidate].seconds - seconds)
            if dist < bestDist {
                bestDist = dist
                bestIndex = candidate
            }
        }
        guard let bestIndex, bestDist <= maxDistance else { return nil }
        return bestIndex
    }
}

/// Binary `.ldepth` v1 chunked LZ4 16-bit depth pack writer/reader persisted through `AnalysisArtifactStore`.
public enum DepthTrackStore {
    public static let magic: [UInt8] = [0x4C, 0x44, 0x50, 0x31] // "LDP1"
    public static let formatVersion: UInt32 = 1
    public static let headerBytes = 40
    public static let recordBytes = 32
    public static let shotBytes = 24
    public static let maxDimension = 16_384
    public static let maxFrameBytes = 64 * 1024 * 1024
    internal static let flagUncompressed: UInt32 = 1

    /// LZ4-compresses one 16-bit depth frame immediately for streaming stabilization.
    internal static func compressFrame(
        pts: CMTime,
        shotIndex: Int32 = 0,
        pixels: [UInt16],
        flags: UInt32 = 0
    ) -> DepthTrackCompressedFrame {
        let expectedBytes = pixels.count * MemoryLayout<UInt16>.stride
        var leBytes = [UInt8](repeating: 0, count: expectedBytes)
        leBytes.withUnsafeMutableBytes { dst in
            let out = dst.bindMemory(to: UInt16.self)
            for i in 0..<pixels.count {
                out[i] = pixels[i].littleEndian
            }
        }
        let dstCapacity = max(expectedBytes + 128, 4096)
        var scratch = [UInt8](repeating: 0, count: dstCapacity)
        let compressedCount: Int = leBytes.withUnsafeBytes { rawSrc in
            scratch.withUnsafeMutableBytes { rawDst in
                guard let srcBase = rawSrc.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstBase = rawDst.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_encode_buffer(
                    dstBase,
                    dstCapacity,
                    srcBase,
                    expectedBytes,
                    nil,
                    COMPRESSION_LZ4
                )
            }
        }
        if compressedCount > 0 && compressedCount < expectedBytes {
            return DepthTrackCompressedFrame(
                pts: pts.isNumeric ? pts : .zero,
                shotIndex: shotIndex,
                payload: Data(scratch.prefix(compressedCount)),
                flags: flags & ~flagUncompressed
            )
        } else {
            return DepthTrackCompressedFrame(
                pts: pts.isNumeric ? pts : .zero,
                shotIndex: shotIndex,
                payload: Data(leBytes),
                flags: flags | flagUncompressed
            )
        }
    }

    internal static func writeCompressedPack(
        to url: URL,
        width: Int,
        height: Int,
        frames: [DepthTrackCompressedFrame],
        shots: [DepthShotSummary],
        coverage: [DepthTrackRange]
    ) throws {
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            throw LuttyError.message("Depth track pack requires dimensions within 1...\(maxDimension).")
        }
        let (pixelCount, mul1) = width.multipliedReportingOverflow(by: height)
        let (expectedBytes, mul2) = pixelCount.multipliedReportingOverflow(by: MemoryLayout<UInt16>.stride)
        guard !mul1, !mul2, expectedBytes > 0, expectedBytes <= maxFrameBytes else {
            throw LuttyError.message("Depth track pack frame size exceeds allowed bounds.")
        }
        let sortedFrames = frames.sorted { $0.pts < $1.pts }

        var payload = Data()
        let estimatedDataBytes = sortedFrames.reduce(0) { $0 + $1.payload.count }
        payload.reserveCapacity(headerBytes + estimatedDataBytes + sortedFrames.count * recordBytes + shots.count * shotBytes + coverage.count * 16)
        payload.append(Data(repeating: 0, count: headerBytes))

        var records: [DepthTrackFrameRecord] = []
        records.reserveCapacity(sortedFrames.count)

        for frame in sortedFrames {
            guard !frame.payload.isEmpty, let storedSize = UInt32(exactly: frame.payload.count) else {
                throw LuttyError.message("Depth track frame payload size is invalid.")
            }
            let chunkOffset = UInt64(payload.count)
            payload.append(frame.payload)
            let pts = frame.pts.isNumeric ? frame.pts : .zero
            records.append(DepthTrackFrameRecord(
                ptsValue: pts.value,
                ptsScale: max(1, pts.timescale),
                shotIndex: frame.shotIndex,
                chunkOffset: chunkOffset,
                compressedSize: storedSize,
                flags: frame.flags
            ))
        }

        let indexOffset = UInt64(payload.count)

        for record in records {
            appendLE(record.ptsValue, to: &payload)
            appendLE(record.ptsScale, to: &payload)
            appendLE(record.shotIndex, to: &payload)
            appendLE(record.chunkOffset, to: &payload)
            appendLE(record.compressedSize, to: &payload)
            appendLE(record.flags, to: &payload)
        }

        let validShots = shots.filter { $0.start.isFinite && $0.end.isFinite && $0.temporalJitter.isFinite && $0.start <= $0.end }
        for shot in validShots {
            appendLE(shot.start.bitPattern, to: &payload)
            appendLE(shot.end.bitPattern, to: &payload)
            appendLE(shot.temporalJitter.bitPattern, to: &payload)
        }

        let validRanges = coverage.filter { $0.start.isFinite && $0.end.isFinite && $0.start <= $0.end }
        for range in validRanges {
            appendLE(range.start.bitPattern, to: &payload)
            appendLE(range.end.bitPattern, to: &payload)
        }

        var header = Data()
        header.reserveCapacity(headerBytes)
        header.append(contentsOf: magic)
        appendLE(formatVersion, to: &header)
        appendLE(UInt32(width), to: &header)
        appendLE(UInt32(height), to: &header)
        appendLE(UInt32(records.count), to: &header)
        appendLE(UInt32(validShots.count), to: &header)
        appendLE(UInt32(validRanges.count), to: &header)
        appendLE(UInt32(0), to: &header)
        appendLE(indexOffset, to: &header)
        payload.replaceSubrange(0..<headerBytes, with: header)

        try payload.write(to: url, options: .atomic)
    }

    public static func writePack(
        to url: URL,
        width: Int,
        height: Int,
        frames: [DepthTrackFrameInput],
        shots: [DepthShotSummary],
        coverage: [DepthTrackRange]
    ) throws {
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            throw LuttyError.message("Depth track pack requires dimensions within 1...\(maxDimension).")
        }
        let expectedPixels = width * height
        var compressed: [DepthTrackCompressedFrame] = []
        compressed.reserveCapacity(frames.count)
        for frame in frames {
            guard frame.pixels.count == expectedPixels else {
                throw LuttyError.message("Depth track frame pixel count does not match \(width)x\(height).")
            }
            compressed.append(compressFrame(
                pts: frame.pts,
                shotIndex: frame.shotIndex,
                pixels: frame.pixels,
                flags: frame.flags
            ))
        }
        try writeCompressedPack(
            to: url,
            width: width,
            height: height,
            frames: compressed,
            shots: shots,
            coverage: coverage
        )
    }

    internal static func saveCompressed(
        width: Int,
        height: Int,
        frames: [DepthTrackCompressedFrame],
        shots: [DepthShotSummary],
        coverage: [DepthTrackRange],
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        generation: String? = nil,
        frameCache: DepthTrackFrameCache = .shared
    ) throws -> DepthTrackHandle {
        guard let cache else {
            throw LuttyError.message("Analysis cache is unavailable for depth track persistence.")
        }
        let staged = FileManager.default.temporaryDirectory
            .appending(path: "lutty-depth-\(UUID().uuidString).ldepth")
        defer { try? FileManager.default.removeItem(at: staged) }
        try writeCompressedPack(to: staged, width: width, height: height, frames: frames, shots: shots, coverage: coverage)
        let lease = try cache.putArtifact(fromFile: staged, for: key, generation: generation)
        frameCache.removeAll(forTrack: key.digest)
        return try parse(lease: lease, key: key.digest, frameCache: frameCache)
    }

    package static func save(
        width: Int,
        height: Int,
        frames: [DepthTrackFrameInput],
        shots: [DepthShotSummary],
        coverage: [DepthTrackRange],
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        generation: String? = nil,
        frameCache: DepthTrackFrameCache = .shared
    ) throws -> DepthTrackHandle {
        guard let cache else {
            throw LuttyError.message("Analysis cache is unavailable for depth track persistence.")
        }
        let staged = FileManager.default.temporaryDirectory
            .appending(path: "lutty-depth-\(UUID().uuidString).ldepth")
        defer { try? FileManager.default.removeItem(at: staged) }
        try writePack(to: staged, width: width, height: height, frames: frames, shots: shots, coverage: coverage)
        let lease = try cache.putArtifact(fromFile: staged, for: key, generation: generation)
        frameCache.removeAll(forTrack: key.digest)
        return try parse(lease: lease, key: key.digest, frameCache: frameCache)
    }

    package static func open(
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        frameCache: DepthTrackFrameCache = .shared
    ) throws -> DepthTrackHandle? {
        guard let cache, let lease = try cache.openArtifact(for: key) else { return nil }
        return try parse(lease: lease, key: key.digest, frameCache: frameCache)
    }

    public static func open(
        fileURL: URL,
        key: String? = nil,
        frameCache: DepthTrackFrameCache = .shared
    ) throws -> DepthTrackHandle {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        return try parse(
            data: data,
            lease: nil,
            key: key ?? fileURL.standardizedFileURL.path,
            frameCache: frameCache
        )
    }

    package static func parse(
        lease: ArtifactLease,
        key: String,
        frameCache: DepthTrackFrameCache = .shared
    ) throws -> DepthTrackHandle {
        let data = try lease.mappedData()
        return try parse(data: data, lease: lease, key: key, frameCache: frameCache)
    }

    package static func parse(
        data: Data,
        key: String,
        frameCache: DepthTrackFrameCache = .shared
    ) throws -> DepthTrackHandle {
        try parse(data: data, lease: nil, key: key, frameCache: frameCache)
    }

    private static func parse(
        data: Data,
        lease: ArtifactLease?,
        key: String,
        frameCache: DepthTrackFrameCache
    ) throws -> DepthTrackHandle {
        guard data.count >= headerBytes else {
            throw LuttyError.message("Depth track pack is truncated.")
        }
        guard Array(data[0..<4]) == magic else {
            throw LuttyError.message("Depth track pack has an invalid magic header.")
        }
        let version = readLE(UInt32.self, from: data, at: 4)
        guard version == formatVersion else {
            throw LuttyError.message("Unsupported depth track pack version \(version).")
        }
        guard let width = Int(exactly: readLE(UInt32.self, from: data, at: 8)),
              let height = Int(exactly: readLE(UInt32.self, from: data, at: 12)),
              let frameCount = Int(exactly: readLE(UInt32.self, from: data, at: 16)),
              let shotCount = Int(exactly: readLE(UInt32.self, from: data, at: 20)),
              let rangeCount = Int(exactly: readLE(UInt32.self, from: data, at: 24)),
              let indexOffset = Int(exactly: readLE(UInt64.self, from: data, at: 32)) else {
            throw LuttyError.message("Depth track pack header contains out-of-range integer values.")
        }
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            throw LuttyError.message("Depth track pack header has invalid dimensions.")
        }
        let (pixelCount, mul1) = width.multipliedReportingOverflow(by: height)
        let (expectedBytes, mul2) = pixelCount.multipliedReportingOverflow(by: MemoryLayout<UInt16>.stride)
        guard !mul1, !mul2, expectedBytes > 0, expectedBytes <= maxFrameBytes else {
            throw LuttyError.message("Depth track pack frame size exceeds allowed bounds.")
        }
        guard indexOffset >= headerBytes, indexOffset <= data.count else {
            throw LuttyError.message("Depth track pack header has invalid offset.")
        }

        let (recBytes, recOverflow) = frameCount.multipliedReportingOverflow(by: recordBytes)
        let (sBytes, shotOverflow) = shotCount.multipliedReportingOverflow(by: shotBytes)
        let (rngBytes, rngOverflow) = rangeCount.multipliedReportingOverflow(by: 16)
        guard !recOverflow, !shotOverflow, !rngOverflow else {
            throw LuttyError.message("Depth track pack index counts overflow.")
        }
        let (sum1, sum1Overflow) = recBytes.addingReportingOverflow(sBytes)
        let (requiredIndexBytes, sum2Overflow) = sum1.addingReportingOverflow(rngBytes)
        let (indexEnd, endOverflow) = indexOffset.addingReportingOverflow(requiredIndexBytes)
        guard !sum1Overflow, !sum2Overflow, !endOverflow, indexEnd <= data.count else {
            throw LuttyError.message("Depth track pack index is truncated.")
        }

        var cursor = indexOffset
        var records: [DepthTrackFrameRecord] = []
        records.reserveCapacity(frameCount)
        var previousSeconds: Double?
        for _ in 0..<frameCount {
            let ptsValue = readLE(Int64.self, from: data, at: cursor)
            let ptsScale = readLE(Int32.self, from: data, at: cursor + 8)
            let shotIndex = readLE(Int32.self, from: data, at: cursor + 12)
            let chunkOffset = readLE(UInt64.self, from: data, at: cursor + 16)
            let compressedSize = readLE(UInt32.self, from: data, at: cursor + 24)
            let flags = readLE(UInt32.self, from: data, at: cursor + 28)
            guard ptsScale > 0 else {
                throw LuttyError.message("Depth track pack record has non-positive timescale.")
            }
            guard let chunkStart = Int(exactly: chunkOffset),
                  let chunkLen = Int(exactly: compressedSize),
                  chunkStart >= headerBytes,
                  chunkLen > 0 else {
                throw LuttyError.message("Depth track pack record has invalid chunk bounds.")
            }
            let (chunkEnd, chunkOverflow) = chunkStart.addingReportingOverflow(chunkLen)
            guard !chunkOverflow, chunkEnd <= indexOffset else {
                throw LuttyError.message("Depth track pack record chunk exceeds payload bounds.")
            }
            let record = DepthTrackFrameRecord(
                ptsValue: ptsValue,
                ptsScale: ptsScale,
                shotIndex: shotIndex,
                chunkOffset: chunkOffset,
                compressedSize: compressedSize,
                flags: flags
            )
            let seconds = record.seconds
            guard seconds.isFinite else {
                throw LuttyError.message("Depth track pack record has non-finite timestamp.")
            }
            if let prev = previousSeconds, seconds < prev {
                throw LuttyError.message("Depth track pack timestamps are not monotonically sorted.")
            }
            previousSeconds = seconds
            records.append(record)
            cursor += recordBytes
        }

        var shots: [DepthShotSummary] = []
        shots.reserveCapacity(shotCount)
        for _ in 0..<shotCount {
            let start = Double(bitPattern: readLE(UInt64.self, from: data, at: cursor))
            let end = Double(bitPattern: readLE(UInt64.self, from: data, at: cursor + 8))
            let jitter = Double(bitPattern: readLE(UInt64.self, from: data, at: cursor + 16))
            guard start.isFinite, end.isFinite, jitter.isFinite, start <= end else {
                throw LuttyError.message("Depth track pack contains invalid shot record.")
            }
            shots.append(DepthShotSummary(start: start, end: end, temporalJitter: jitter))
            cursor += shotBytes
        }

        var ranges: [DepthTrackRange] = []
        ranges.reserveCapacity(rangeCount)
        for _ in 0..<rangeCount {
            let start = Double(bitPattern: readLE(UInt64.self, from: data, at: cursor))
            let end = Double(bitPattern: readLE(UInt64.self, from: data, at: cursor + 8))
            guard start.isFinite, end.isFinite, start <= end else {
                throw LuttyError.message("Depth track pack contains invalid coverage range.")
            }
            ranges.append(DepthTrackRange(start: start, end: end))
            cursor += 16
        }

        let nominalDuration: Double
        if records.count >= 2 {
            var diffs: [Double] = []
            diffs.reserveCapacity(min(records.count - 1, 32))
            for i in 1..<min(records.count, 33) {
                let dt = records[i].seconds - records[i - 1].seconds
                if dt > 1e-5 && dt < 2.0 { diffs.append(dt) }
            }
            diffs.sort()
            nominalDuration = diffs.isEmpty ? (1.0 / 30.0) : diffs[diffs.count / 2]
        } else {
            nominalDuration = 1.0 / 30.0
        }

        return DepthTrackHandle(
            key: key,
            width: width,
            height: height,
            records: records,
            shots: shots,
            coverageRanges: ranges,
            nominalFrameDuration: nominalDuration,
            byteSize: Int64(data.count),
            lease: lease,
            packData: data,
            frameCache: frameCache
        )
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readLE<T: FixedWidthInteger>(_ type: T.Type, from data: Data, at offset: Int) -> T {
        var value: T = 0
        _ = withUnsafeMutableBytes(of: &value) { dst in
            data.copyBytes(to: dst, from: offset..<(offset + MemoryLayout<T>.size))
        }
        return T(littleEndian: value)
    }
}
