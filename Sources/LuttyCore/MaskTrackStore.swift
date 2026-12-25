import Compression
import CoreGraphics
import CoreMedia
import CryptoKit
import Darwin
import Foundation
import os

/// Continuous tracked source-time interval in seconds.
public struct MaskTrackRange: Codable, Hashable, Sendable {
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

/// One uncompressed `L8` frame handed to `MaskTrackStore` for `.lmask` serialization.
public struct MaskTrackFrameInput: Sendable {
    public let pts: CMTime
    public let shotIndex: Int32
    public let pixels: [UInt8]
    public let flags: UInt32

    public init(pts: CMTime, shotIndex: Int32 = 0, pixels: [UInt8], flags: UInt32 = 0) {
        self.pts = pts
        self.shotIndex = shotIndex
        self.pixels = pixels
        self.flags = flags
    }
}

/// Pre-compressed frame payload stored in memory while streaming video tracking so full-clip uncompressed L8 frames
/// are never retained simultaneously in RAM.
internal struct MaskTrackCompressedFrame: Sendable {
    let pts: CMTime
    let shotIndex: Int32
    let payload: Data
    let flags: UInt32
}

/// Indexed frame metadata entry inside a `.lmask` v1 pack.
public struct MaskTrackFrameRecord: Equatable, Sendable {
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

/// Global bounded decoded-frame LRU cache for `.lmask` playback and export.
/// Enforces at most 32 decoded frames per track and a hard 64 MB RAM cap across all active tracks.
public final class MaskTrackFrameCache: @unchecked Sendable {
    public static let shared = MaskTrackFrameCache()
    public static let defaultMaxFramesPerTrack = 32
    public static let defaultMaxTotalBytes = 64 * 1024 * 1024

    private struct CacheKey: Hashable {
        let trackKey: String
        let frameIndex: Int
    }

    private struct Entry {
        let key: CacheKey
        let image: CGImage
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

    public init(maxFramesPerTrack: Int = defaultMaxFramesPerTrack,
                maxTotalBytes: Int = defaultMaxTotalBytes) {
        self.maxFramesPerTrack = max(1, maxFramesPerTrack)
        self.maxTotalBytes = max(1024, maxTotalBytes)
        // Decoded `.lmask` frames (up to 64 MB) must yield immediately under pressure.
        ModelRuntime.addMemoryPressureObserver { [weak self] event in
            guard event.contains(.warning) || event.contains(.critical) else { return }
            self?.removeAll()
        }
    }

    public func image(trackKey: String, frameIndex: Int) -> CGImage? {
        state.withLock { s in
            let key = CacheKey(trackKey: trackKey, frameIndex: frameIndex)
            guard var entry = s.entries[key] else { return nil }
            s.clock &+= 1
            entry.sequence = s.clock
            s.entries[key] = entry
            return entry.image
        }
    }

    public func insert(_ image: CGImage, bytes: Int, trackKey: String, frameIndex: Int) {
        let clampedBytes = max(1, bytes)
        state.withLock { s in
            let key = CacheKey(trackKey: trackKey, frameIndex: frameIndex)
            if let existing = s.entries.removeValue(forKey: key) {
                s.totalBytes -= existing.bytes
            }
            s.clock &+= 1
            s.entries[key] = Entry(key: key, image: image, bytes: clampedBytes, sequence: s.clock)
            s.trackIndices[trackKey, default: []].insert(frameIndex)
            s.totalBytes += clampedBytes

            // 1. Enforce per-track frame cap (32 frames).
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

            // 2. Enforce global RAM cap (64 MB across all tracks).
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
        state.withLock { s in
            let prefix = "\(trackKey)@"
            return s.trackIndices.reduce(into: 0) { count, pair in
                if pair.key == trackKey || pair.key.hasPrefix(prefix) {
                    count += pair.value.count
                }
            }
        }
    }

    public func removeAll(forTrack trackKey: String? = nil) {
        state.withLock { s in
            guard let trackKey else {
                s.entries.removeAll()
                s.trackIndices.removeAll()
                s.totalBytes = 0
                return
            }
            let prefix = "\(trackKey)@"
            let matching = s.trackIndices.keys.filter { $0 == trackKey || $0.hasPrefix(prefix) }
            for key in matching {
                guard let indices = s.trackIndices.removeValue(forKey: key) else { continue }
                for idx in indices {
                    if let removed = s.entries.removeValue(forKey: CacheKey(trackKey: key, frameIndex: idx)) {
                        s.totalBytes -= removed.bytes
                    }
                }
            }
        }
    }
}

/// Read-only handle to a `.lmask` v1 chunked LZ4 mask pack, holding an `ArtifactLease`
/// (when backed by `AnalysisArtifactStore`) so eviction cannot delete the pack while in use.
public final class MaskTrackHandle: @unchecked Sendable, Equatable {
    public let key: String
    /// Immutable pack content identity (`ArtifactLease.sha256` prefix, or SHA-256 of the
    /// pack bytes for standalone files). Folded into every `frameWithTag` cache tag so
    /// merging/re-tracking a pack can never poison downstream refinement caches.
    public let contentDigest: String
    public let width: Int
    public let height: Int
    public let records: [MaskTrackFrameRecord]
    public let cutsDetected: [Double]
    public let coverageRanges: [MaskTrackRange]
    public let nominalFrameDuration: Double
    public let byteSize: Int64

    public var frameCount: Int { records.count }

    private let lease: ArtifactLease?
    private let packData: Data
    private let frameCache: MaskTrackFrameCache

    internal init(
        key: String,
        contentDigest: String,
        width: Int,
        height: Int,
        records: [MaskTrackFrameRecord],
        cutsDetected: [Double],
        coverageRanges: [MaskTrackRange],
        nominalFrameDuration: Double,
        byteSize: Int64,
        lease: ArtifactLease?,
        packData: Data,
        frameCache: MaskTrackFrameCache
    ) {
        self.key = key
        self.contentDigest = contentDigest
        self.width = width
        self.height = height
        self.records = records
        self.cutsDetected = cutsDetected
        self.coverageRanges = coverageRanges
        self.nominalFrameDuration = nominalFrameDuration
        self.byteSize = byteSize
        self.lease = lease
        self.packData = packData
        self.frameCache = frameCache
    }

    public static func == (lhs: MaskTrackHandle, rhs: MaskTrackHandle) -> Bool {
        lhs.key == rhs.key && lhs.contentDigest == rhs.contentDigest &&
            lhs.frameCount == rhs.frameCount && lhs.byteSize == rhs.byteSize
    }

    /// Returns true if `seconds` falls within any tracked coverage range.
    public func covers(sourceSeconds seconds: Double) -> Bool {
        guard seconds.isFinite, !coverageRanges.isEmpty else { return false }
        let tolerance = max(1e-3, 1.5 * nominalFrameDuration)
        return coverageRanges.contains { $0.contains(seconds, tolerance: tolerance) }
    }

    /// Returns true if the entire source-time span `[rangeStart, rangeEnd]` is covered by
    /// merged coverage intervals (each expanded by the nominal frame tolerance).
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

    /// Whether the mask picks anything out in the frame shown at `time`, or nil when that time was never tracked.
    /// `known` keeps the answer for each frame.
    func findsAnything(atSourceTime time: CMTime, known: inout [Int: Bool]) -> Bool? {
        guard time.isNumeric, let first = records.first, let last = records.last else { return nil }
        // The same tolerances as `frameWithTag`, which finds the frame to draw.
        let tolerance = localTolerance(atSeconds: time.seconds)
        let coverageTolerance = max(1e-3, 1.5 * nominalFrameDuration, tolerance)
        guard coverageRanges.contains(where: { $0.contains(time.seconds, tolerance: coverageTolerance) }) else { return nil }
        // Times before the first picture frame or after the last have no video frame to mask (e.g. a late-starting video track).
        guard time.seconds >= first.seconds - tolerance, time.seconds <= last.seconds + tolerance else { return nil }
        guard let index = nearestRecordIndex(to: time.seconds, maxDistance: tolerance) else { return false }
        if let found = known[index] { return found }
        // A blank frame packs down to almost nothing, so most frames needn't be unpacked.
        let mayBeBlank = Int(records[index].compressedSize) <= width * height / 16 + 256
        let blank = mayBeBlank && decodePixels(at: index)?.allSatisfy { $0 == 0 } != false
        known[index] = !blank
        return !blank
    }

    /// Extracts the already-compressed chunk payload for `index` so multi-segment pack merges
    /// can copy untouched frames without decompressing them into RAM.
    internal func rawCompressedFrame(at index: Int) -> MaskTrackCompressedFrame? {
        guard records.indices.contains(index) else { return nil }
        let record = records[index]
        guard let start = Int(exactly: record.chunkOffset),
              let length = Int(exactly: record.compressedSize),
              start >= MaskTrackStore.headerBytes,
              length > 0 else { return nil }
        let (end, addOverflow) = start.addingReportingOverflow(length)
        guard !addOverflow, end <= packData.count else { return nil }
        return MaskTrackCompressedFrame(
            pts: record.pts,
            shotIndex: record.shotIndex,
            payload: Data(packData[start..<end]),
            flags: record.flags
        )
    }

    /// Decodes the nearest tracked frame at rational source time `sourceTime`, or `nil` outside covered ranges.
    public func frame(atSourceTime sourceTime: CMTime) -> CGImage? {
        frameWithTag(atSourceTime: sourceTime)?.image
    }

    /// Decodes the nearest tracked frame at `seconds`, or `nil` outside covered ranges.
    public func frame(atSourceSeconds seconds: Double) -> CGImage? {
        guard seconds.isFinite else { return nil }
        return frame(atSourceTime: CMTime(seconds: max(0, seconds), preferredTimescale: 600_000))
    }

    /// Decodes the nearest tracked frame and returns a stable per-frame cache tag for downstream refinement caching.
    /// The tag embeds the immutable pack `contentDigest` plus the frame's rational PTS —
    /// never the mutable array index — so prepending/merging segments cannot alias tags.
    public func frameWithTag(atSourceTime sourceTime: CMTime) -> (image: CGImage, cacheTag: String)? {
        guard sourceTime.isNumeric, !records.isEmpty else { return nil }
        let targetSeconds = sourceTime.seconds
        guard targetSeconds.isFinite else { return nil }
        let tolerance = localTolerance(atSeconds: targetSeconds)
        let coverageTolerance = max(1e-3, 1.5 * nominalFrameDuration, tolerance)
        guard coverageRanges.isEmpty || coverageRanges.contains(where: { $0.contains(targetSeconds, tolerance: coverageTolerance) }) else {
            return nil
        }
        guard let index = nearestRecordIndex(to: targetSeconds, maxDistance: tolerance),
              let cgImage = decodeFrame(at: index) else {
            return nil
        }
        let record = records[index]
        return (cgImage, "\(key)@\(contentDigest)#\(record.ptsValue)/\(record.ptsScale)")
    }

    /// VFR-safe lookup tolerance from the local bracketing interval inside one `shotIndex`
    /// (a clip ramping 60 fps → 15 fps must not inherit the opening frames' tight spacing).
    /// Records in different coverage ranges have a Lost span or cut between them, and the length of
    /// that gap says nothing about frame spacing.
    private func localTolerance(atSeconds seconds: Double) -> Double {
        let fallback = max(1e-3, 1.5 * nominalFrameDuration)
        guard records.count >= 2 else { return fallback }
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
        /// Spacing up to the record at `index`, or `nil` when the two records are in different ranges.
        func spacing(upTo index: Int) -> Double? {
            let start = records[index - 1].seconds
            let end = records[index].seconds
            guard coverageRanges.isEmpty || coverageRanges.contains(where: {
                $0.contains(start, tolerance: 1e-6) && $0.contains(end, tolerance: 1e-6)
            }) else { return nil }
            return end - start
        }
        // Prefer the interval that brackets `seconds`; otherwise the nearest same-shot gap.
        var localDt: Double?
        if lo > 0, lo < records.count,
           records[lo].shotIndex == records[lo - 1].shotIndex {
            localDt = spacing(upTo: lo)
        } else if lo >= 2, lo - 1 < records.count,
                  records[lo - 1].shotIndex == records[lo - 2].shotIndex {
            localDt = spacing(upTo: lo - 1)
        } else if lo + 1 < records.count,
                  records[lo + 1].shotIndex == records[lo].shotIndex {
            localDt = spacing(upTo: lo + 1)
        }
        guard let localDt, localDt.isFinite, localDt > 1e-5, localDt < 2.0 else { return fallback }
        return max(1e-3, 1.5 * localDt)
    }

    /// Decodes the raw L8 bytes for a specific frame index (used by tests and verification).
    public func decodePixels(at index: Int) -> [UInt8]? {
        guard records.indices.contains(index) else { return nil }
        let record = records[index]
        guard width > 0, height > 0,
              width <= MaskTrackStore.maxDimension,
              height <= MaskTrackStore.maxDimension else { return nil }
        let (expectedBytes, mulOverflow) = width.multipliedReportingOverflow(by: height)
        guard !mulOverflow, expectedBytes > 0, expectedBytes <= MaskTrackStore.maxFrameBytes else { return nil }
        guard let start = Int(exactly: record.chunkOffset),
              let length = Int(exactly: record.compressedSize),
              start >= MaskTrackStore.headerBytes,
              length > 0 else { return nil }
        let (end, addOverflow) = start.addingReportingOverflow(length)
        guard !addOverflow, end <= packData.count else { return nil }

        let isUncompressed = (record.flags & MaskTrackStore.flagUncompressed) != 0
        if isUncompressed {
            guard length == expectedBytes else { return nil }
            return Array(packData[start..<end])
        }

        var decoded = [UInt8](repeating: 0, count: expectedBytes)
        let written: Int = packData.withUnsafeBytes { rawSrc in
            decoded.withUnsafeMutableBytes { rawDst in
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
        return decoded
    }

    /// Decodes frame `index` as an 8-bit grayscale `CGImage`, backed by `MaskTrackFrameCache`.
    public func decodeFrame(at index: Int) -> CGImage? {
        guard records.indices.contains(index) else { return nil }
        let cacheKey = "\(key)@\(contentDigest)"
        if let cached = frameCache.image(trackKey: cacheKey, frameIndex: index) {
            return cached
        }
        guard let pixels = decodePixels(at: index),
              let image = SmartMatteResult.makeGray8Image(pixels: pixels, width: width, height: height) else {
            return nil
        }
        frameCache.insert(image, bytes: pixels.count, trackKey: cacheKey, frameIndex: index)
        return image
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

/// Binary `.lmask` v1 chunked LZ4 writer/reader persisted through `AnalysisArtifactStore`.
public enum MaskTrackStore {
    public static let magic: [UInt8] = [0x4C, 0x4D, 0x4B, 0x31] // "LMK1"
    public static let formatVersion: UInt32 = 1
    public static let headerBytes = 40
    public static let recordBytes = 32
    public static let maxDimension = 16_384
    public static let maxFrameBytes = 64 * 1024 * 1024
    internal static let flagUncompressed: UInt32 = 1

    /// LZ4-compresses one L8 mask frame immediately for streaming tracking without retaining raw buffers.
    internal static func compressFrame(
        pts: CMTime,
        shotIndex: Int32 = 0,
        pixels: [UInt8],
        flags: UInt32 = 0
    ) -> MaskTrackCompressedFrame {
        let expectedBytes = pixels.count
        let dstCapacity = max(expectedBytes + 128, 4096)
        var scratch = [UInt8](repeating: 0, count: dstCapacity)
        let compressedCount: Int = pixels.withUnsafeBytes { rawSrc in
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
            return MaskTrackCompressedFrame(
                pts: pts.isNumeric ? pts : .zero,
                shotIndex: shotIndex,
                payload: Data(scratch.prefix(compressedCount)),
                flags: flags & ~flagUncompressed
            )
        } else {
            return MaskTrackCompressedFrame(
                pts: pts.isNumeric ? pts : .zero,
                shotIndex: shotIndex,
                payload: Data(pixels),
                flags: flags | flagUncompressed
            )
        }
    }

    /// Writes a `.lmask` v1 pack atomically from pre-compressed frames.
    internal static func writeCompressedPack(
        to url: URL,
        width: Int,
        height: Int,
        frames: [MaskTrackCompressedFrame],
        cuts: [Double],
        coverage: [MaskTrackRange]
    ) throws {
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            throw LuttyError.message("Mask track pack requires dimensions within 1...\(maxDimension).")
        }
        let (expectedBytes, mulOverflow) = width.multipliedReportingOverflow(by: height)
        guard !mulOverflow, expectedBytes > 0, expectedBytes <= maxFrameBytes else {
            throw LuttyError.message("Mask track pack frame size exceeds allowed bounds.")
        }
        let sortedFrames = frames.sorted { $0.pts < $1.pts }
        let sortedCuts = cuts.filter(\.isFinite).sorted()
        let validRanges = coverage.filter { $0.start.isFinite && $0.end.isFinite && $0.start <= $0.end }

        // Fail before writing a byte when the finished pack cannot fit the artifact cap,
        // instead of discovering it after a multi-minute track.
        let payloadBytes = sortedFrames.reduce(Int64(0)) { $0 + Int64($1.payload.count) }
        let estimatedTotal = Int64(headerBytes) + payloadBytes
            + Int64(sortedFrames.count * recordBytes)
            + Int64(sortedCuts.count * 8) + Int64(validRanges.count * 16)
        guard estimatedTotal <= AnalysisCache.maximumArtifactBytes else {
            throw LuttyError.message(
                "Mask track pack (\(estimatedTotal) bytes) exceeds the \(AnalysisCache.maximumArtifactBytes)-byte artifact limit."
            )
        }

        // Stream chunks to a staged file so peak RAM holds only the pre-compressed frames,
        // never a second full-pack `Data` copy on top of them.
        let stagedURL = url.deletingLastPathComponent()
            .appending(path: ".lutty-lmask-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: stagedURL.path, contents: nil) else {
            throw LuttyError.message("Could not create staged mask track pack.")
        }
        var published = false
        defer {
            if !published { try? FileManager.default.removeItem(at: stagedURL) }
        }
        do {
            let handle = try FileHandle(forWritingTo: stagedURL)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(repeating: 0, count: headerBytes))
            var written = Int64(headerBytes)

            var records: [MaskTrackFrameRecord] = []
            records.reserveCapacity(sortedFrames.count)
            for frame in sortedFrames {
                guard !frame.payload.isEmpty, let storedSize = UInt32(exactly: frame.payload.count) else {
                    throw LuttyError.message("Mask track frame payload size is invalid.")
                }
                written += Int64(frame.payload.count)
                guard written <= AnalysisCache.maximumArtifactBytes else {
                    throw LuttyError.message("Mask track pack exceeds the artifact size limit.")
                }
                let chunkOffset = try handle.offset()
                try handle.write(contentsOf: frame.payload)
                let pts = frame.pts.isNumeric ? frame.pts : .zero
                records.append(MaskTrackFrameRecord(
                    ptsValue: pts.value,
                    ptsScale: max(1, pts.timescale),
                    shotIndex: frame.shotIndex,
                    chunkOffset: chunkOffset,
                    compressedSize: storedSize,
                    flags: frame.flags
                ))
            }

            let indexOffset = try handle.offset()
            var indexData = Data()
            indexData.reserveCapacity(records.count * recordBytes + sortedCuts.count * 8 + validRanges.count * 16)
            for record in records {
                appendLE(record.ptsValue, to: &indexData)
                appendLE(record.ptsScale, to: &indexData)
                appendLE(record.shotIndex, to: &indexData)
                appendLE(record.chunkOffset, to: &indexData)
                appendLE(record.compressedSize, to: &indexData)
                appendLE(record.flags, to: &indexData)
            }
            for cut in sortedCuts {
                appendLE(cut.bitPattern, to: &indexData)
            }
            for range in validRanges {
                appendLE(range.start.bitPattern, to: &indexData)
                appendLE(range.end.bitPattern, to: &indexData)
            }
            try handle.write(contentsOf: indexData)

            var header = Data()
            header.reserveCapacity(headerBytes)
            header.append(contentsOf: magic)
            appendLE(formatVersion, to: &header)
            appendLE(UInt32(width), to: &header)
            appendLE(UInt32(height), to: &header)
            appendLE(UInt32(records.count), to: &header)
            appendLE(UInt32(sortedCuts.count), to: &header)
            appendLE(UInt32(validRanges.count), to: &header)
            appendLE(UInt32(0), to: &header)
            appendLE(indexOffset, to: &header)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: header)
            try handle.synchronize()
        }

        // Publish atomically over `url` with a single rename so an existing pack is never missing.
        var renameErrno: Int32 = 0
        let renamed = stagedURL.withUnsafeFileSystemRepresentation { src in
            url.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else {
                    renameErrno = EINVAL
                    return Int32(-1)
                }
                let result = Darwin.rename(src, dst)
                if result != 0 { renameErrno = errno }
                return result
            }
        }
        guard renamed == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: renameErrno) ?? .EIO)
        }
        published = true
    }

    /// Writes a `.lmask` v1 pack atomically to `url`.
    public static func writePack(
        to url: URL,
        width: Int,
        height: Int,
        frames: [MaskTrackFrameInput],
        cuts: [Double],
        coverage: [MaskTrackRange]
    ) throws {
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            throw LuttyError.message("Mask track pack requires dimensions within 1...\(maxDimension).")
        }
        let (expectedBytes, mulOverflow) = width.multipliedReportingOverflow(by: height)
        guard !mulOverflow, expectedBytes > 0, expectedBytes <= maxFrameBytes else {
            throw LuttyError.message("Mask track pack frame size exceeds allowed bounds.")
        }
        var compressed: [MaskTrackCompressedFrame] = []
        compressed.reserveCapacity(frames.count)
        for frame in frames {
            guard frame.pixels.count == expectedBytes else {
                throw LuttyError.message("Mask track frame byte count does not match \(width)x\(height).")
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
            cuts: cuts,
            coverage: coverage
        )
    }

    /// Writes a pre-compressed `.lmask` pack and stores it in `AnalysisArtifactStore`, invalidating stale decoded frames.
    internal static func saveCompressed(
        width: Int,
        height: Int,
        frames: [MaskTrackCompressedFrame],
        cuts: [Double],
        coverage: [MaskTrackRange],
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        generation: String? = nil,
        frameCache: MaskTrackFrameCache = .shared
    ) throws -> MaskTrackHandle {
        guard let cache else {
            throw LuttyError.message("Analysis cache is unavailable for mask track persistence.")
        }
        let staged = FileManager.default.temporaryDirectory
            .appending(path: "lutty-track-\(UUID().uuidString).lmask")
        defer { try? FileManager.default.removeItem(at: staged) }
        try writeCompressedPack(to: staged, width: width, height: height, frames: frames, cuts: cuts, coverage: coverage)
        let lease = try cache.putArtifact(fromFile: staged, for: key, generation: generation)
        frameCache.removeAll(forTrack: key.digest)
        return try parse(lease: lease, key: key.digest, frameCache: frameCache)
    }

    /// Writes a `.lmask` pack and stores it in `AnalysisArtifactStore`, returning a leased `MaskTrackHandle`.
    package static func save(
        width: Int,
        height: Int,
        frames: [MaskTrackFrameInput],
        cuts: [Double],
        coverage: [MaskTrackRange],
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        generation: String? = nil,
        frameCache: MaskTrackFrameCache = .shared
    ) throws -> MaskTrackHandle {
        guard let cache else {
            throw LuttyError.message("Analysis cache is unavailable for mask track persistence.")
        }
        let staged = FileManager.default.temporaryDirectory
            .appending(path: "lutty-track-\(UUID().uuidString).lmask")
        defer { try? FileManager.default.removeItem(at: staged) }
        try writePack(to: staged, width: width, height: height, frames: frames, cuts: cuts, coverage: coverage)
        let lease = try cache.putArtifact(fromFile: staged, for: key, generation: generation)
        frameCache.removeAll(forTrack: key.digest)
        return try parse(lease: lease, key: key.digest, frameCache: frameCache)
    }

    /// Opens a persisted `.lmask` pack from `AnalysisArtifactStore` under an active `ArtifactLease`.
    package static func open(
        for key: AnalysisCacheKey,
        cache: AnalysisCache? = .shared,
        frameCache: MaskTrackFrameCache = .shared
    ) throws -> MaskTrackHandle? {
        guard let cache, let lease = try cache.openArtifact(for: key) else { return nil }
        return try parse(lease: lease, key: key.digest, frameCache: frameCache)
    }

    /// Opens a standalone `.lmask` file directly (without `AnalysisArtifactStore`).
    public static func open(
        fileURL: URL,
        key: String? = nil,
        frameCache: MaskTrackFrameCache = .shared
    ) throws -> MaskTrackHandle {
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
        frameCache: MaskTrackFrameCache = .shared
    ) throws -> MaskTrackHandle {
        let data = try lease.mappedData()
        return try parse(data: data, lease: lease, key: key, frameCache: frameCache)
    }

    private static func parse(
        data: Data,
        lease: ArtifactLease?,
        key: String,
        frameCache: MaskTrackFrameCache
    ) throws -> MaskTrackHandle {
        guard data.count >= headerBytes else {
            throw LuttyError.message("Mask track pack is truncated.")
        }
        guard Array(data[0..<4]) == magic else {
            throw LuttyError.message("Mask track pack has an invalid magic header.")
        }
        let version = readLE(UInt32.self, from: data, at: 4)
        guard version == formatVersion else {
            throw LuttyError.message("Unsupported mask track pack version \(version).")
        }
        guard let width = Int(exactly: readLE(UInt32.self, from: data, at: 8)),
              let height = Int(exactly: readLE(UInt32.self, from: data, at: 12)),
              let frameCount = Int(exactly: readLE(UInt32.self, from: data, at: 16)),
              let cutCount = Int(exactly: readLE(UInt32.self, from: data, at: 20)),
              let rangeCount = Int(exactly: readLE(UInt32.self, from: data, at: 24)),
              let indexOffset = Int(exactly: readLE(UInt64.self, from: data, at: 32)) else {
            throw LuttyError.message("Mask track pack header contains out-of-range integer values.")
        }

        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            throw LuttyError.message("Mask track pack header has invalid dimensions.")
        }
        let (expectedBytes, dimOverflow) = width.multipliedReportingOverflow(by: height)
        guard !dimOverflow, expectedBytes > 0, expectedBytes <= maxFrameBytes else {
            throw LuttyError.message("Mask track pack frame size exceeds allowed bounds.")
        }
        guard indexOffset >= headerBytes, indexOffset <= data.count else {
            throw LuttyError.message("Mask track pack header has invalid offset.")
        }

        let (recBytes, recOverflow) = frameCount.multipliedReportingOverflow(by: recordBytes)
        let (cutBytes, cutOverflow) = cutCount.multipliedReportingOverflow(by: 8)
        let (rngBytes, rngOverflow) = rangeCount.multipliedReportingOverflow(by: 16)
        guard !recOverflow, !cutOverflow, !rngOverflow else {
            throw LuttyError.message("Mask track pack index counts overflow.")
        }
        let (sum1, sum1Overflow) = recBytes.addingReportingOverflow(cutBytes)
        let (requiredIndexBytes, sum2Overflow) = sum1.addingReportingOverflow(rngBytes)
        let (indexEnd, endOverflow) = indexOffset.addingReportingOverflow(requiredIndexBytes)
        guard !sum1Overflow, !sum2Overflow, !endOverflow, indexEnd <= data.count else {
            throw LuttyError.message("Mask track pack index is truncated.")
        }

        var cursor = indexOffset
        var records: [MaskTrackFrameRecord] = []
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
                throw LuttyError.message("Mask track pack record has non-positive timescale.")
            }
            guard let chunkStart = Int(exactly: chunkOffset),
                  let chunkLen = Int(exactly: compressedSize),
                  chunkStart >= headerBytes,
                  chunkLen > 0 else {
                throw LuttyError.message("Mask track pack record has invalid chunk bounds.")
            }
            let (chunkEnd, chunkEndOverflow) = chunkStart.addingReportingOverflow(chunkLen)
            guard !chunkEndOverflow, chunkEnd <= indexOffset else {
                throw LuttyError.message("Mask track pack record chunk exceeds payload bounds.")
            }
            let record = MaskTrackFrameRecord(
                ptsValue: ptsValue,
                ptsScale: ptsScale,
                shotIndex: shotIndex,
                chunkOffset: chunkOffset,
                compressedSize: compressedSize,
                flags: flags
            )
            let seconds = record.seconds
            guard seconds.isFinite else {
                throw LuttyError.message("Mask track pack record has non-finite timestamp.")
            }
            if let prev = previousSeconds, seconds < prev {
                throw LuttyError.message("Mask track pack frame timestamps are not monotonically sorted.")
            }
            previousSeconds = seconds
            records.append(record)
            cursor += recordBytes
        }

        var cuts: [Double] = []
        cuts.reserveCapacity(cutCount)
        for _ in 0..<cutCount {
            let bits = readLE(UInt64.self, from: data, at: cursor)
            let cut = Double(bitPattern: bits)
            guard cut.isFinite else {
                throw LuttyError.message("Mask track pack contains non-finite cut timestamp.")
            }
            cuts.append(cut)
            cursor += 8
        }

        var ranges: [MaskTrackRange] = []
        ranges.reserveCapacity(rangeCount)
        for _ in 0..<rangeCount {
            let startBits = readLE(UInt64.self, from: data, at: cursor)
            let endBits = readLE(UInt64.self, from: data, at: cursor + 8)
            let start = Double(bitPattern: startBits)
            let end = Double(bitPattern: endBits)
            guard start.isFinite, end.isFinite, start <= end else {
                throw LuttyError.message("Mask track pack contains invalid coverage range.")
            }
            ranges.append(MaskTrackRange(start: start, end: end))
            cursor += 16
        }

        // Estimate nominal frame duration from median adjacent record spacing (fallback 1/30 s).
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

        let contentDigest: String = if let lease {
            String(lease.sha256.prefix(16))
        } else {
            String(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16))
        }

        return MaskTrackHandle(
            key: key,
            contentDigest: contentDigest,
            width: width,
            height: height,
            records: records,
            cutsDetected: cuts,
            coverageRanges: ranges,
            nominalFrameDuration: nominalDuration,
            byteSize: Int64(data.count),
            lease: lease,
            packData: data,
            frameCache: frameCache
        )
    }

    // MARK: - Little-Endian Helpers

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
