import Accelerate
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import Vision

// MARK: - BrushMotionTracker (0 MB Native-Res ROI Hybrid Kalman + Vision + NCC Tracker)

/// Tracks a painted brush group's native-resolution ROI forward and backward within segment/clip bounds,
/// combining `VNTrackObjectRequest`, constant-velocity Kalman coasting across brief occlusions, and
/// appearance-template normalized cross-correlation (NCC) verification in an expanded search window.
/// Produces a compact parametric `BrushMotionTrack` (`~32 bytes/frame`) that keeps vector brush strokes
/// 16-bit lossless and resolution-independent across preview and 4K export.
public enum BrushMotionTracker {
    private static let maxOcclusionFrames = 8
    private static let backwardChunkFrames = 48
    /// Decoded frames one backward batch may hold. A 4K frame is 25 MB, and two batches exist at once.
    package static let backwardBatchBytes = 384 << 20
    private static let minTemplatePixels = 16
    private static let maxTemplatePixels = 48
    private static let cutGridSize = 4
    private static let cutSignatureWidth = 64
    private static let cutSignatureHeight = 36

    /// Tracks `strokes` forward and backward from `anchorTime` across `source` within `scope`,
    /// stopping cleanly at timeline cuts and visual scene cuts.
    public static func trackBrush(
        strokes: [StyleBrushStroke],
        anchorTime: Double,
        source: URL,
        timeline: TimelineEdits,
        scope: SmartMaskTrackScope,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> BrushMotionTrack {
        try await trackBrush(
            strokes: strokes, anchorTime: anchorTime, source: source, timeline: timeline, scope: scope,
            backwardBatchBytes: backwardBatchBytes, onProgress: onProgress
        )
    }

    /// `backwardBatchBytes` limits memory only. The result must not depend on it.
    package static func trackBrush(
        strokes: [StyleBrushStroke],
        anchorTime: Double,
        source: URL,
        timeline: TimelineEdits,
        scope: SmartMaskTrackScope,
        backwardBatchBytes: Int,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> BrushMotionTrack {
        guard !strokes.isEmpty else {
            throw LuttyError.message("Draw at least one brush stroke before tracking.")
        }
        guard anchorTime.isFinite, anchorTime >= 0 else {
            throw LuttyError.message("Brush tracking requires a valid anchor timestamp.")
        }
        let anchorBounds = computeAnchorBounds(for: strokes)
        onProgress?(0.0)

        let prepared = try await MediaFormats.prepareVideoWithWarnings(source)
        let asset = prepared.makeAsset(preciseTiming: true)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("Video file has no video track for brush tracking.")
        }
        let (naturalSize, preferredTransform, nominalRate, assetDuration) = try await (
            track.load(.naturalSize),
            track.load(.preferredTransform),
            track.load(.nominalFrameRate),
            asset.load(.duration)
        )
        let bounds = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform).integral
        let geometry = VideoFrameGeometry(orientation: preferredTransform, bounds: bounds)
        let pixelSettings = try await GradeEngine.videoPixelSettings(for: track)
        let fps = (nominalRate.isFinite && nominalRate > 1) ? Double(nominalRate) : 30.0
        let nominalFrameDuration = 1.0 / fps
        let duration = assetDuration.isNumeric ? max(0, assetDuration.seconds) : 0
        guard duration > 0 else {
            return BrushMotionTrack(
                anchorTime: anchorTime,
                anchorBounds: anchorBounds,
                keyframes: [BrushTrackKeyframe(sourceTime: anchorTime)],
                trackedRanges: [SmartMaskTimeRange(start: anchorTime, end: anchorTime)]
            )
        }

        let clampedAnchor = min(duration, max(0, anchorTime))
        let segments = timeline.segments(sourceDuration: duration).filter { !$0.isGap }
        let rangeStart: Double
        let rangeEnd: Double
        if scope == .segment,
           let enclosing = segments.first(where: { $0.sourceStart - 1e-4 <= clampedAnchor && clampedAnchor <= $0.sourceEnd + 1e-4 }) {
            rangeStart = max(0, enclosing.sourceStart)
            rangeEnd = min(duration, enclosing.sourceEnd)
        } else {
            rangeStart = 0
            rangeEnd = duration
        }

        var explicitCuts: [Double] = []
        for seg in segments where !seg.isFreeze {
            if seg.sourceStart > rangeStart + 1e-4 && seg.sourceStart < rangeEnd - 1e-4 {
                explicitCuts.append(seg.sourceStart)
            }
            if seg.sourceEnd > rangeStart + 1e-4 && seg.sourceEnd < rangeEnd - 1e-4 {
                explicitCuts.append(seg.sourceEnd)
            }
        }
        explicitCuts.sort()

        let stream = NativeVideoStream(
            asset: asset,
            track: track,
            geometry: geometry,
            pixelSettings: pixelSettings,
            nominalFrameDuration: nominalFrameDuration
        )

        guard let anchorFrame = try stream.frameNearest(to: clampedAnchor, in: rangeStart, end: rangeEnd)
            .flatMap(stream.renderNativeFrame) else {
            throw LuttyError.message("Could not decode the anchor video frame for brush tracking.")
        }
        let actualAnchorTime = anchorFrame.pts
        let totalSpan = max(nominalFrameDuration, rangeEnd - rangeStart)

        let anchorKeyframe = BrushTrackKeyframe(
            sourceTime: actualAnchorTime, tx: 0, ty: 0, scale: 1, rotation: 0, confidence: 1, visible: true
        )

        // Forward pass: `actualAnchorTime -> rangeEnd`
        var forwardKeyframes: [BrushTrackKeyframe] = []
        let forwardEnd = explicitCuts.first(where: { $0 > actualAnchorTime + 1e-4 }) ?? rangeEnd
        if forwardEnd > actualAnchorTime + nominalFrameDuration * 0.25 {
            var session = DirectionTracker(anchorFrame: anchorFrame, anchorBounds: anchorBounds)
            let frames = try FrameSequence(
                stream: stream, from: actualAnchorTime + nominalFrameDuration * 0.2, to: forwardEnd
            )
            defer { frames.cancel() }
            let queue = MediaReaderQueue("brush-tracking")
            // Decode, render and cut signatures run ahead. Vision and the Kalman filter stay in frame order.
            try await withOrderedAnalysis(limit: 3) { () -> DecodedFrame? in
                while let frame = await frames.next(on: queue) {
                    try Task.checkCancellation()
                    if frame.pts > actualAnchorTime + 1e-5 { return frame }
                }
                return nil
            } analyse: { (frame: DecodedFrame) -> PreparedFrame? in
                stream.prepare(frame)
            } consume: { prepared in
                try Task.checkCancellation()
                guard let prepared else { return true }
                let keepGoing = session.step(frame: prepared.frame, signature: prepared.signature)
                let progress = min(0.5, 0.5 * ((prepared.frame.pts - actualAnchorTime) / totalSpan))
                onProgress?(progress)
                return keepGoing
            }
            forwardKeyframes = session.finalizedKeyframes()
        }

        // Backward pass: `actualAnchorTime -> rangeStart` in adaptive bounded chunks (VFR-safe).
        var backwardKeyframes: [BrushTrackKeyframe] = []
        let backwardStart = explicitCuts.last(where: { $0 < actualAnchorTime - 1e-4 }) ?? rangeStart
        if actualAnchorTime > backwardStart + nominalFrameDuration * 0.25 {
            var session = DirectionTracker(anchorFrame: anchorFrame, anchorBounds: anchorBounds)
            let batches = BackwardFrameReader(
                stream: stream, from: actualAnchorTime, to: backwardStart, batchBytes: backwardBatchBytes
            )
            let queue = MediaReaderQueue("brush-tracking")
            try await withOrderedAnalysis(limit: 2) {
                try await batches.next(on: queue)
            } analyse: { (batch: BackwardBatch) -> BackwardBatch in
                batch
            } consume: { batch in
                let nextIndex = OSAllocatedUnfairLock(initialState: 0)
                var keepTracking = true
                try await withOrderedAnalysis(limit: 3) { () -> DecodedFrame? in
                    try Task.checkCancellation()
                    let index = nextIndex.withLock { index in
                        defer { index += 1 }
                        return index
                    }
                    return index < batch.frames.count ? batch.frames[index] : nil
                } analyse: { (frame: DecodedFrame) -> PreparedFrame? in
                    stream.prepare(frame)
                } consume: { prepared in
                    try Task.checkCancellation()
                    guard let prepared else { return true }
                    keepTracking = session.step(frame: prepared.frame, signature: prepared.signature)
                    if batch.reportsProgress {
                        let progress = 0.5 + min(0.5, 0.5 * ((actualAnchorTime - prepared.frame.pts) / totalSpan))
                        onProgress?(progress)
                    }
                    return keepTracking
                }
                return keepTracking
            }
            backwardKeyframes = session.finalizedKeyframes().reversed()
        }

        var allKeyframes: [BrushTrackKeyframe] = []
        allKeyframes.reserveCapacity(backwardKeyframes.count + 1 + forwardKeyframes.count)
        allKeyframes.append(contentsOf: backwardKeyframes)
        allKeyframes.append(anchorKeyframe)
        allKeyframes.append(contentsOf: forwardKeyframes)
        allKeyframes.sort { $0.sourceTime < $1.sourceTime }

        let ranges = buildTrackedRanges(from: allKeyframes, nominalFrameDuration: nominalFrameDuration)
        onProgress?(1.0)
        return BrushMotionTrack(
            anchorTime: actualAnchorTime,
            anchorBounds: anchorBounds,
            keyframes: allKeyframes,
            trackedRanges: ranges
        )
    }

    /// Deterministic in-memory frame-sequence entry point (used by fast unit tests without AVFoundation I/O).
    package static func trackBrush(
        strokes: [StyleBrushStroke],
        anchorTime: Double,
        frames: [(pts: Double, image: CGImage)],
        explicitCuts: [Double] = [],
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> BrushMotionTrack {
        guard !strokes.isEmpty else {
            throw LuttyError.message("Draw at least one brush stroke before tracking.")
        }
        guard !frames.isEmpty else {
            throw LuttyError.message("No frames provided for brush tracking.")
        }
        let sortedFrames = frames.sorted { $0.pts < $1.pts }
        let anchorIndex = sortedFrames.indices.min(by: {
            abs(sortedFrames[$0].pts - anchorTime) < abs(sortedFrames[$1].pts - anchorTime)
        }) ?? 0
        let anchorFrame = NativeFrame(pts: sortedFrames[anchorIndex].pts, image: sortedFrames[anchorIndex].image)
        let anchorBounds = computeAnchorBounds(for: strokes)
        let cuts = explicitCuts.sorted()

        let nominalFrameDuration: Double = if sortedFrames.count >= 2 {
            max(1.0 / 240.0, (sortedFrames.last!.pts - sortedFrames.first!.pts) / Double(sortedFrames.count - 1))
        } else {
            1.0 / 30.0
        }

        var forwardKeyframes: [BrushTrackKeyframe] = []
        let forwardLimit = cuts.first(where: { $0 > anchorFrame.pts + 1e-4 }) ?? .infinity
        if anchorIndex + 1 < sortedFrames.count {
            var session = DirectionTracker(anchorFrame: anchorFrame, anchorBounds: anchorBounds)
            for idx in (anchorIndex + 1)..<sortedFrames.count {
                let f = sortedFrames[idx]
                if f.pts > forwardLimit + 1e-5 { break }
                if !session.step(frame: NativeFrame(pts: f.pts, image: f.image), signature: CutSignature.compute(from: f.image)) { break }
            }
            forwardKeyframes = session.finalizedKeyframes()
        }

        var backwardKeyframes: [BrushTrackKeyframe] = []
        let backwardLimit = cuts.last(where: { $0 < anchorFrame.pts - 1e-4 }) ?? -.infinity
        if anchorIndex > 0 {
            var session = DirectionTracker(anchorFrame: anchorFrame, anchorBounds: anchorBounds)
            for idx in stride(from: anchorIndex - 1, through: 0, by: -1) {
                let f = sortedFrames[idx]
                if f.pts < backwardLimit - 1e-5 { break }
                if !session.step(frame: NativeFrame(pts: f.pts, image: f.image), signature: CutSignature.compute(from: f.image)) { break }
            }
            backwardKeyframes = session.finalizedKeyframes().reversed()
        }

        let anchorKF = BrushTrackKeyframe(
            sourceTime: anchorFrame.pts, tx: 0, ty: 0, scale: 1, rotation: 0, confidence: 1, visible: true
        )
        var all = backwardKeyframes
        all.append(anchorKF)
        all.append(contentsOf: forwardKeyframes)
        all.sort { $0.sourceTime < $1.sourceTime }
        let ranges = buildTrackedRanges(from: all, nominalFrameDuration: nominalFrameDuration)
        onProgress?(1.0)
        return BrushMotionTrack(
            anchorTime: anchorFrame.pts,
            anchorBounds: anchorBounds,
            keyframes: all,
            trackedRanges: ranges
        )
    }

    // MARK: - Anchor Bounding Box & Coverage Ranges

    /// Computes normalized `[0, 1]^2` bottom-left bounding box enclosing `strokes` (including radii).
    public static func computeAnchorBounds(for strokes: [StyleBrushStroke]) -> CGRect {
        var minX = 1.0
        var minY = 1.0
        var maxX = 0.0
        var maxY = 0.0
        var found = false
        for stroke in strokes {
            let r = stroke.radius.isFinite ? max(0.005, min(0.5, stroke.radius)) : 0.03
            for pt in stroke.points where pt.x.isFinite && pt.y.isFinite {
                let x = min(1.0, max(0.0, pt.x))
                let y = min(1.0, max(0.0, pt.y))
                minX = min(minX, x - r)
                maxX = max(maxX, x + r)
                minY = min(minY, y - r)
                maxY = max(maxY, y + r)
                found = true
            }
        }
        guard found else {
            return CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1)
        }
        minX = max(0.0, minX)
        minY = max(0.0, minY)
        maxX = min(1.0, maxX)
        maxY = min(1.0, maxY)
        let minSide = 0.02
        var w = maxX - minX
        var h = maxY - minY
        if w < minSide {
            let cx = 0.5 * (minX + maxX)
            minX = max(0.0, min(1.0 - minSide, cx - minSide * 0.5))
            w = minSide
        }
        if h < minSide {
            let cy = 0.5 * (minY + maxY)
            minY = max(0.0, min(1.0 - minSide, cy - minSide * 0.5))
            h = minSide
        }
        return CGRect(x: minX, y: minY, width: min(1.0 - minX, w), height: min(1.0 - minY, h))
    }

    private static func buildTrackedRanges(
        from keyframes: [BrushTrackKeyframe],
        nominalFrameDuration: Double
    ) -> [SmartMaskTimeRange] {
        guard !keyframes.isEmpty else { return [] }
        let gapThreshold = max(0.2, nominalFrameDuration * Double(maxOcclusionFrames + 3))
        var ranges: [SmartMaskTimeRange] = []
        var runStart = keyframes[0].sourceTime
        var runEnd = keyframes[0].sourceTime
        for kf in keyframes.dropFirst() {
            if kf.sourceTime - runEnd <= gapThreshold {
                runEnd = kf.sourceTime
            } else {
                ranges.append(SmartMaskTimeRange(start: runStart, end: runEnd))
                runStart = kf.sourceTime
                runEnd = kf.sourceTime
            }
        }
        ranges.append(SmartMaskTimeRange(start: runStart, end: runEnd))
        return ranges
    }

    // MARK: - Native-Resolution Frame Decoding

    private struct NativeFrame: @unchecked Sendable {
        let pts: Double
        let image: CGImage
    }

    private struct DecodedFrame: @unchecked Sendable {
        let pts: Double
        let pixelBuffer: CVPixelBuffer
    }

    /// A rendered frame and its cut signature, which depend on that frame alone.
    private struct PreparedFrame: Sendable {
        let frame: NativeFrame
        let signature: CutSignature?
    }

    /// Decodes a time range in order. Calls to `next` must not overlap.
    private final class FrameSequence: @unchecked Sendable {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let endSeconds: Double

        init(stream: NativeVideoStream, from startSeconds: Double, to endSeconds: Double) throws {
            let reader = try AVAssetReader(asset: stream.asset)
            let clampedStart = max(0, startSeconds)
            let span = max(0.05, endSeconds - clampedStart + 0.08)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: clampedStart, preferredTimescale: 600_000),
                duration: CMTime(seconds: span, preferredTimescale: 600_000)
            )
            let trackOutput = AVAssetReaderTrackOutput(track: stream.track, outputSettings: stream.pixelSettings)
            trackOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(trackOutput) else {
                throw LuttyError.message("Could not read video frames for brush tracking.")
            }
            reader.add(trackOutput)
            guard reader.startReading() else {
                throw reader.error ?? LuttyError.message("Could not start reading video frames.")
            }
            self.reader = reader
            output = trackOutput
            self.endSeconds = endSeconds
        }

        func cancel() { reader.cancelReading() }

        func next(on queue: isolated MediaReaderQueue) -> DecodedFrame? { next() }

        func next() -> DecodedFrame? {
            while true {
                var reachedEnd = false
                let frame: DecodedFrame? = autoreleasepool {
                    guard let sampleBuffer = output.copyNextSampleBuffer() else {
                        reachedEnd = true
                        return nil
                    }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    guard pts.isNumeric, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
                    if pts.seconds > endSeconds + 0.05 {
                        reachedEnd = true
                        return nil
                    }
                    return DecodedFrame(pts: pts.seconds, pixelBuffer: pixelBuffer)
                }
                if frame != nil || reachedEnd { return frame }
            }
        }
    }

    /// Consecutive frames of a backward pass, newest first.
    private struct BackwardBatch: Sendable {
        let frames: [DecodedFrame]
        let reportsProgress: Bool
    }

    /// Reads the frames before a time, newest first, in adaptive chunks (VFR-safe). A chunk too large to hold is
    /// returned in several batches, each decoded when it is needed. `next` runs only on the reader queue.
    private final class BackwardFrameReader: @unchecked Sendable {
        private struct Chunk {
            /// The chunk's frame times not returned yet, oldest first.
            var times: [Double]
            /// Decoded frames for the last of `times`.
            var held: [DecodedFrame]
            let batchFrames: Int
            let start: Double
            let reportsProgress: Bool
        }

        private let stream: NativeVideoStream
        private let rangeStart: Double
        private let batchBytes: Int
        private var cursorEnd: Double
        private var chunkSpan: Double
        /// Chunks to return, the next one last.
        private var chunks: [Chunk] = []

        init(stream: NativeVideoStream, from anchorTime: Double, to rangeStart: Double, batchBytes: Int) {
            self.stream = stream
            self.batchBytes = batchBytes
            self.rangeStart = rangeStart
            cursorEnd = anchorTime - 1e-5
            chunkSpan = max(0.5, Double(backwardChunkFrames) * stream.nominalFrameDuration)
        }

        func next(on queue: isolated MediaReaderQueue) throws -> BackwardBatch? {
            if chunks.isEmpty { try readChunk() }
            guard var chunk = chunks.popLast() else { return nil }
            let frames = try chunk.held.isEmpty ? reread(chunk) : chunk.held
            chunk.held = []
            chunk.times.removeLast(min(frames.count, chunk.times.count))
            if !chunk.times.isEmpty, !frames.isEmpty { chunks.append(chunk) }
            return BackwardBatch(frames: frames.reversed(), reportsProgress: chunk.reportsProgress)
        }

        private func readChunk() throws {
            while chunks.isEmpty, cursorEnd > rangeStart + 1e-5 {
                let end = cursorEnd
                let chunkStart = max(rangeStart, end - chunkSpan)
                let chunk = try read(from: chunkStart, to: end, maxFrames: backwardChunkFrames + 16, reportsProgress: true) {
                    $0 < end - 1e-5 && $0 >= chunkStart - 1e-5
                }
                guard let first = chunk.times.first, let last = chunk.times.last else {
                    cursorEnd = chunkStart - stream.nominalFrameDuration * 0.5
                    continue
                }
                chunks = [chunk]
                // VFR guard: if `maxFrames` truncated before reaching `cursorEnd`, step down `chunkSpan` and cover tail first.
                if chunk.times.count >= backwardChunkFrames + 16, end - last > stream.nominalFrameDuration * 2.5 {
                    chunkSpan = max(stream.nominalFrameDuration * 8.0, chunkSpan * 0.5)
                    let tail = try read(from: last + 1e-5, to: end, maxFrames: backwardChunkFrames + 32, reportsProgress: false) {
                        $0 < end - 1e-5
                    }
                    if !tail.times.isEmpty { chunks.append(tail) }
                }
                cursorEnd = first - 1e-5
            }
        }

        /// Reads up to `maxFrames` frames and keeps the newest wanted ones that fit in a batch.
        private func read(
            from start: Double, to end: Double, maxFrames: Int, reportsProgress: Bool, wanted: (Double) -> Bool
        ) throws -> Chunk {
            let sequence = try FrameSequence(stream: stream, from: start, to: end)
            defer { sequence.cancel() }
            var times: [Double] = []
            var held: [DecodedFrame] = []
            var count = 0
            while count < maxFrames, let frame = sequence.next() {
                try Task.checkCancellation()
                count += 1
                guard wanted(frame.pts) else { continue }
                times.append(frame.pts)
                held.append(frame)
                let limit = max(1, batchBytes / max(1, CVPixelBufferGetDataSize(frame.pixelBuffer)))
                if held.count > limit { held.removeFirst(held.count - limit) }
            }
            return Chunk(
                times: times, held: held, batchFrames: held.count, start: start, reportsProgress: reportsProgress
            )
        }

        /// Decodes the newest remaining frames of a chunk, which were dropped to save memory.
        private func reread(_ chunk: Chunk) throws -> [DecodedFrame] {
            guard let newest = chunk.times.last else { return [] }
            func decode(from start: Double, _ times: ArraySlice<Double>) throws -> [DecodedFrame] {
                let wanted = Set(times)
                return try read(from: start, to: newest, maxFrames: .max, reportsProgress: false) {
                    wanted.contains($0)
                }.held
            }
            // Start one frame early, because a reader may move the time of the frame its range starts in.
            let first = chunk.times.count - chunk.batchFrames
            if first > 0 {
                let times = chunk.times[first...]
                let frames = try decode(from: chunk.times[first - 1], times)
                if frames.map(\.pts) == Array(times) { return frames }
            }
            return try decode(from: chunk.start, chunk.times[...])
        }
    }

    private struct NativeVideoStream: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let geometry: VideoFrameGeometry
        let pixelSettings: [String: NSNumber]
        let nominalFrameDuration: Double

        private func forEachFrame(
            from startSeconds: Double,
            to endSeconds: Double,
            body: (DecodedFrame) throws -> Bool
        ) throws {
            let frames = try FrameSequence(stream: self, from: startSeconds, to: endSeconds)
            defer { frames.cancel() }
            while let frame = frames.next() {
                if try !body(frame) { break }
            }
        }

        func frameNearest(to targetSeconds: Double, in rangeStart: Double, end rangeEnd: Double) throws -> DecodedFrame? {
            let window = max(0.35, 6.0 * nominalFrameDuration)
            let lo = max(rangeStart, targetSeconds - window)
            let hi = min(rangeEnd, targetSeconds + window)
            var best: DecodedFrame?
            var bestDist = Double.infinity
            try forEachFrame(from: lo, to: hi) { frame in
                let d = abs(frame.pts - targetSeconds)
                if d < bestDist {
                    bestDist = d
                    best = frame
                }
                return frame.pts <= targetSeconds + nominalFrameDuration
            }
            if best != nil { return best }
            try forEachFrame(from: rangeStart, to: rangeEnd) { frame in
                let d = abs(frame.pts - targetSeconds)
                if d < bestDist {
                    bestDist = d
                    best = frame
                }
                return frame.pts <= targetSeconds + nominalFrameDuration
            }
            return best
        }

        /// Renders oriented native-resolution frame (capped only above 4K so tiny objects keep 1:1 native detail).
        func renderNativeFrame(_ frame: DecodedFrame) -> NativeFrame? {
            let engine = GradeEngine(context: SharedCIContexts.working)
            let presented = geometry.present(frame.pixelBuffer, using: engine, input: .display)
            let extent = presented.extent
            guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0 else { return nil }
            let aligned = extent.origin == .zero
                ? presented
                : presented.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            let targetRect = CGRect(origin: .zero, size: extent.size)
            return SharedCIContexts.working.createCGImage(
                aligned.cropped(to: targetRect),
                from: targetRect,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            ).map { NativeFrame(pts: frame.pts, image: $0) }
        }

        func prepare(_ frame: DecodedFrame) -> PreparedFrame? {
            autoreleasepool {
                renderNativeFrame(frame).map { PreparedFrame(frame: $0, signature: CutSignature.compute(from: $0.image)) }
            }
        }
    }

    // MARK: - Single-Direction Hybrid Tracker (Kalman + VNTrackObjectRequest + Native-Res NCC)

    private struct Kalman2D {
        // State: (cx, cy, vx, vy) in normalized bottom-left coordinates.
        var cx: Double
        var cy: Double
        var vx: Double = 0
        var vy: Double = 0
        // Position & velocity variances (decoupled X/Y 2×2 covariance blocks).
        var pPos: Double = 1e-4
        var pVel: Double = 1e-2
        var pCov: Double = 0

        mutating func predict(dt: Double) -> (cx: Double, cy: Double) {
            let clampedDT = max(1e-4, min(0.5, abs(dt)))
            cx += vx * clampedDT
            cy += vy * clampedDT
            let qPos = 2e-5 * clampedDT
            let qVel = 5e-3 * clampedDT
            let newPPos = pPos + 2.0 * clampedDT * pCov + clampedDT * clampedDT * pVel + qPos
            let newPCov = pCov + clampedDT * pVel
            let newPVel = pVel + qVel
            pPos = newPPos
            pCov = newPCov
            pVel = newPVel
            // Gently damp velocity while coasting so velocity doesn't run away during long occlusions.
            vx *= 0.96
            vy *= 0.96
            return (cx, cy)
        }

        mutating func update(measuredCX: Double, measuredCY: Double, dt: Double, measurementNoise: Double = 4e-5) {
            let r = max(1e-6, measurementNoise)
            let s = pPos + r
            let kPos = pPos / s
            let kVel = pCov / s
            let innovX = measuredCX - cx
            let innovY = measuredCY - cy
            cx += kPos * innovX
            cy += kPos * innovY
            vx += kVel * innovX
            vy += kVel * innovY
            // Keep velocity bounded to plausible motion (< 3 frame widths / sec).
            vx = max(-3.0, min(3.0, vx))
            vy = max(-3.0, min(3.0, vy))
            let newPPos = max(1e-7, (1.0 - kPos) * pPos)
            let newPCov = (1.0 - kPos) * pCov
            let newPVel = max(1e-6, pVel - kVel * pCov)
            pPos = newPPos
            pCov = newPCov
            pVel = newPVel
            _ = dt
        }
    }

    package struct TemplatePatch: Sendable {
        let width: Int
        let height: Int
        /// Zero-mean, unit-L2-norm luminance template in top-left image coordinates.
        let values: [Float]
        let hasTexture: Bool

        package init(width: Int, height: Int, values: [Float], hasTexture: Bool) {
            precondition(values.count == width * height)
            self.width = width
            self.height = height
            self.values = values
            self.hasTexture = hasTexture
        }

        /// Normalised cross-correlation with the patch of `pixels` whose top-left corner is `(x, y)`.
        package func score(in pixels: [Float], width rowWidth: Int, x: Int, y: Int) -> Float {
            precondition(x >= 0 && y >= 0 && x + width <= rowWidth && (y + height) * rowWidth <= pixels.count)
            return pixels.withUnsafeBufferPointer { pixels in
                values.withUnsafeBufferPointer { values in
                    score(pixels.baseAddress! + y * rowWidth + x, rowWidth: rowWidth, values: values.baseAddress!)
                }
            }
        }

        /// The highest score over a grid of offsets, or nil when none is above -2. The first in row order wins a tie.
        package func bestMatch(
            in pixels: [Float], width rowWidth: Int, xRange: ClosedRange<Int>, yRange: ClosedRange<Int>, step: Int
        ) -> (x: Int, y: Int, score: Float)? {
            precondition(step == 1 || step == 2)
            precondition(xRange.lowerBound >= 0 && yRange.lowerBound >= 0)
            precondition(xRange.upperBound + width <= rowWidth)
            precondition((yRange.upperBound + height) * rowWidth <= pixels.count)
            let rowCount = (yRange.upperBound - yRange.lowerBound) / step + 1
            var rows = [(x: Int, score: Float)](repeating: (0, -2), count: rowCount)
            pixels.withUnsafeBufferPointer { pixelBuffer in
                values.withUnsafeBufferPointer { valueBuffer in
                    rows.withUnsafeMutableBufferPointer { rowBuffer in
                        nonisolated(unsafe) let pixels = pixelBuffer.baseAddress!
                        nonisolated(unsafe) let values = valueBuffer.baseAddress!
                        nonisolated(unsafe) let rows = rowBuffer.baseAddress!
                        concurrentRows(rowCount) { range in
                            for row in range {
                                let line = pixels + (yRange.lowerBound + row * step) * rowWidth
                                rows[row] = bestInRow(line, rowWidth: rowWidth, values: values, xRange: xRange, step: step)
                            }
                        }
                    }
                }
            }
            var best: (x: Int, y: Int, score: Float)?
            for (row, candidate) in rows.enumerated() where candidate.score > best?.score ?? -2 {
                best = (candidate.x, yRange.lowerBound + row * step, candidate.score)
            }
            return best
        }

        private func bestInRow(
            _ line: UnsafePointer<Float>, rowWidth: Int, values: UnsafePointer<Float>, xRange: ClosedRange<Int>, step: Int
        ) -> (x: Int, score: Float) {
            var best: (x: Int, score: Float) = (0, -2)
            var x = xRange.lowerBound
            while x + 7 * step <= xRange.upperBound {
                let sums = eightSums(line + x, rowWidth: rowWidth, values: values, step: step)
                for lane in 0..<8 {
                    let value = score(sum: sums.sum[lane], sumSq: sums.sumSq[lane], dot: sums.dot[lane])
                    if value > best.score { best = (x + lane * step, value) }
                }
                x += 8 * step
            }
            while x <= xRange.upperBound {
                let value = score(line + x, rowWidth: rowWidth, values: values)
                if value > best.score { best = (x, value) }
                x += step
            }
            return best
        }

        private func score(_ patch: UnsafePointer<Float>, rowWidth: Int, values: UnsafePointer<Float>) -> Float {
            var sum: Float = 0
            var sumSq: Float = 0
            var dot: Float = 0
            for row in 0..<height {
                let line = patch + row * rowWidth
                let templateLine = values + row * width
                for col in 0..<width {
                    let v = line[col]
                    sum += v
                    sumSq += v * v
                    dot += v * templateLine[col]
                }
            }
            return score(sum: sum, sumSq: sumSq, dot: dot)
        }

        /// The sums of `score` for eight offsets `step` apart, one per lane. Each lane adds in the same order as
        /// `score`, so the results are the same to the bit.
        private func eightSums(
            _ patch: UnsafePointer<Float>, rowWidth: Int, values: UnsafePointer<Float>, step: Int
        ) -> (sum: SIMD8<Float>, sumSq: SIMD8<Float>, dot: SIMD8<Float>) {
            var sum = SIMD8<Float>.zero
            var sumSq = SIMD8<Float>.zero
            var dot = SIMD8<Float>.zero
            for row in 0..<height {
                let line = UnsafeRawPointer(patch + row * rowWidth)
                let templateLine = values + row * width
                for col in 0..<width {
                    let start = line + col * MemoryLayout<Float>.stride
                    var v = start.loadUnaligned(as: SIMD8<Float>.self)
                    if step == 2 {
                        // Offsets 0, 2, 4, 6 from here and 8, 10, 12, 14 from seven on, reading nothing past 14.
                        let rest = (start + 7 * MemoryLayout<Float>.stride).loadUnaligned(as: SIMD8<Float>.self)
                        v = SIMD8(lowHalf: v.evenHalf, highHalf: rest.oddHalf)
                    }
                    sum += v
                    sumSq += v * v
                    dot += v * templateLine[col]
                }
            }
            return (sum, sumSq, dot)
        }

        private func score(sum: Float, sumSq: Float, dot: Float) -> Float {
            // Since template is zero-mean and unit-norm: dot(v - mean, T) == dot(v, T).
            let variance = max(0, sumSq - (sum * sum) / Float(width * height))
            let denom = variance.squareRoot()
            guard denom > 1e-4 else { return 0 }
            return dot / denom
        }
    }

    private struct CutSignature: Sendable {
        /// 4×4 spatial cell average RGB (48 floats in `[0, 1]`).
        let gridRGB: [Float]
        /// 16-bin RGB histograms (48 floats, each channel summing to 1).
        let histogram: [Float]

        static func compute(from image: CGImage) -> CutSignature? {
            let w = BrushMotionTracker.cutSignatureWidth
            let h = BrushMotionTracker.cutSignatureHeight
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let ok = rgba.withUnsafeMutableBytes { dst -> Bool in
                guard let ctx = CGContext(
                    data: dst.baseAddress, width: w, height: h,
                    bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: GradeEngine.sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                ctx.interpolationQuality = .medium
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            let cells = BrushMotionTracker.cutGridSize
            var grid = [Float](repeating: 0, count: cells * cells * 3)
            var counts = [Float](repeating: 0, count: cells * cells)
            var hist = [Float](repeating: 0, count: 48)
            let invPixels = Float(1.0 / Double(w * h))
            let inv255: Float = 1.0 / 255.0
            for y in 0..<h {
                let gy = min(cells - 1, (y * cells) / h)
                for x in 0..<w {
                    let gx = min(cells - 1, (x * cells) / w)
                    let off = (y * w + x) * 4
                    let r = rgba[off]
                    let g = rgba[off + 1]
                    let b = rgba[off + 2]
                    hist[Int(r >> 4)] += invPixels
                    hist[16 + Int(g >> 4)] += invPixels
                    hist[32 + Int(b >> 4)] += invPixels
                    let cellIdx = gy * cells + gx
                    grid[cellIdx * 3] += Float(r) * inv255
                    grid[cellIdx * 3 + 1] += Float(g) * inv255
                    grid[cellIdx * 3 + 2] += Float(b) * inv255
                    counts[cellIdx] += 1
                }
            }
            for c in 0..<(cells * cells) where counts[c] > 0 {
                let inv = 1.0 / counts[c]
                grid[c * 3] *= inv
                grid[c * 3 + 1] *= inv
                grid[c * 3 + 2] *= inv
            }
            return CutSignature(gridRGB: grid, histogram: hist)
        }

        func isHardCut(to other: CutSignature) -> Bool {
            var histL1: Float = 0
            for i in 0..<min(histogram.count, other.histogram.count) {
                histL1 += abs(histogram[i] - other.histogram[i])
            }
            let normHistL1 = histL1 / 6.0

            var gridDiff: Float = 0
            let nGrid = min(gridRGB.count, other.gridRGB.count)
            for i in 0..<nGrid {
                gridDiff += abs(gridRGB[i] - other.gridRGB[i])
            }
            let meanGridMAD = nGrid > 0 ? (gridDiff / Float(nGrid)) : 0

            // Catch both same-luminance chromatic cuts (spatial block RGB jump) and exposure/scene cuts.
            return normHistL1 > 0.52 || meanGridMAD > 0.28 || (normHistL1 > 0.34 && meanGridMAD > 0.17)
        }
    }

    private struct DirectionTracker {
        let anchorBounds: CGRect
        let anchorCenter: CGPoint
        let visionBox: CGRect
        let template: TemplatePatch?

        var lastTime: Double
        var lastSignature: CutSignature?
        var kalman: Kalman2D
        var currentBox: CGRect
        var currentScale: Double = 1.0
        var currentRotation: Double = 0.0
        var sequenceHandler: VNSequenceRequestHandler
        var trackRequest: VNTrackObjectRequest
        var occludedRun: Int = 0
        var keyframes: [BrushTrackKeyframe] = []

        init(anchorFrame: NativeFrame, anchorBounds: CGRect) {
            self.anchorBounds = anchorBounds
            self.anchorCenter = CGPoint(x: anchorBounds.midX, y: anchorBounds.midY)
            self.lastTime = anchorFrame.pts
            self.lastSignature = CutSignature.compute(from: anchorFrame.image)
            self.kalman = Kalman2D(cx: Double(anchorBounds.midX), cy: Double(anchorBounds.midY))

            // Ensure Vision ROI has at least 24 native pixels on each edge for reliable feature lock.
            let minNormW = min(0.5, 24.0 / Double(max(1, anchorFrame.image.width)))
            let minNormH = min(0.5, 24.0 / Double(max(1, anchorFrame.image.height)))
            let vw = max(Double(anchorBounds.width), minNormW)
            let vh = max(Double(anchorBounds.height), minNormH)
            let vx = max(0.0, min(1.0 - vw, Double(anchorBounds.midX) - vw * 0.5))
            let vy = max(0.0, min(1.0 - vh, Double(anchorBounds.midY) - vh * 0.5))
            let initialBox = CGRect(x: vx, y: vy, width: vw, height: vh)
            self.visionBox = initialBox
            self.currentBox = initialBox

            let obs = VNDetectedObjectObservation(boundingBox: initialBox)
            let req = VNTrackObjectRequest(detectedObjectObservation: obs)
            req.trackingLevel = .accurate
            self.trackRequest = req
            self.sequenceHandler = VNSequenceRequestHandler()
            try? self.sequenceHandler.perform([req], on: anchorFrame.image)

            self.template = Self.extractTemplate(from: anchorFrame.image, normalizedBox: anchorBounds)
        }

        mutating func step(frame: NativeFrame, signature: CutSignature?) -> Bool {
            let dt = frame.pts - lastTime
            defer { lastTime = frame.pts }

            // 1. Visual scene-cut guard.
            if let sig = signature {
                if let prev = lastSignature, prev.isHardCut(to: sig) {
                    return false
                }
                lastSignature = sig
            }

            // 2. Kalman constant-velocity prediction (in normalized bottom-left space).
            let predicted = kalman.predict(dt: dt)
            let predCX = max(0.0, min(1.0, predicted.cx))
            let predCY = max(0.0, min(1.0, predicted.cy))

            // 3. Vision `VNTrackObjectRequest` step.
            var vnBox: CGRect?
            var vnConf: Double = 0
            do {
                try sequenceHandler.perform([trackRequest], on: frame.image)
                if let obs = trackRequest.results?.first as? VNDetectedObjectObservation,
                   obs.boundingBox.width > 0.002, obs.boundingBox.height > 0.002,
                   obs.boundingBox.minX.isFinite, obs.boundingBox.minY.isFinite {
                    vnBox = obs.boundingBox
                    vnConf = Double(obs.confidence)
                    trackRequest.inputObservation = obs
                }
            } catch {
                vnBox = nil
                vnConf = 0
            }

            // 4. Native-resolution appearance template verification & expanded Kalman search (NCC).
            let imgW = frame.image.width
            let imgH = frame.image.height
            var nccMatch: (cx: Double, cy: Double, score: Double)?
            var nccAtVN: Double = -1

            if let template, template.hasTexture, imgW > 0, imgH > 0 {
                let baseRadiusPx = max(28, Int(Double(max(template.width, template.height)) * 1.6))
                let expandedRadiusPx = min(
                    max(imgW, imgH) / 3,
                    baseRadiusPx + occludedRun * max(12, baseRadiusPx / 3)
                )
                nccMatch = Self.searchTemplateNCC(
                    template: template,
                    in: frame.image,
                    centerNormalized: CGPoint(x: predCX, y: predCY),
                    searchRadiusPx: expandedRadiusPx
                )
                if let vnBox {
                    nccAtVN = Self.evaluateTemplateNCC(
                        template: template,
                        in: frame.image,
                        centerNormalized: CGPoint(x: vnBox.midX, y: vnBox.midY)
                    )
                }
            }

            // 5. Fuse Vision + NCC + Kalman.
            var chosenCX: Double?
            var chosenCY: Double?
            var chosenScale = currentScale
            var chosenConf: Double = 0
            var needsVisionReset = false

            if let vnBox, vnConf >= 0.35, (template == nil || template?.hasTexture == false || nccAtVN >= 0.45) {
                // Vision locked and verified by appearance template (or low-texture region).
                var cx = Double(vnBox.midX)
                var cy = Double(vnBox.midY)
                if let nccMatch, nccMatch.score > max(0.65, nccAtVN + 0.08) {
                    let distPx = hypot((nccMatch.cx - cx) * Double(imgW), (nccMatch.cy - cy) * Double(imgH))
                    if distPx <= Double(max(template?.width ?? 16, template?.height ?? 16)) * 0.5 {
                        cx = nccMatch.cx
                        cy = nccMatch.cy
                    }
                }
                let rawScale = sqrt(
                    max(0.05, (Double(vnBox.width) / max(1e-4, Double(visionBox.width)))
                        * (Double(vnBox.height) / max(1e-4, Double(visionBox.height))))
                )
                let clampedScale = max(0.25, min(4.0, rawScale))
                chosenScale = currentScale * 0.75 + clampedScale * 0.25
                chosenCX = cx
                chosenCY = cy
                chosenConf = max(vnConf, max(0, nccAtVN))
            } else if let nccMatch, nccMatch.score >= 0.55 {
                // Appearance NCC locked onto fast/small target or re-acquired after brief occlusion!
                chosenCX = nccMatch.cx
                chosenCY = nccMatch.cy
                chosenConf = nccMatch.score
                needsVisionReset = true
            } else if let vnBox, vnConf >= 0.55 {
                // High-confidence Vision lock despite lighting/rotation appearance shift.
                chosenCX = Double(vnBox.midX)
                chosenCY = Double(vnBox.midY)
                let rawScale = sqrt(
                    max(0.05, (Double(vnBox.width) / max(1e-4, Double(visionBox.width)))
                        * (Double(vnBox.height) / max(1e-4, Double(visionBox.height))))
                )
                chosenScale = currentScale * 0.8 + max(0.25, min(4.0, rawScale)) * 0.2
                chosenConf = vnConf
            }

            if let cx = chosenCX, let cy = chosenCY {
                occludedRun = 0
                kalman.update(measuredCX: cx, measuredCY: cy, dt: dt)
                currentScale = chosenScale

                let boxW = min(0.95, Double(visionBox.width) * currentScale)
                let boxH = min(0.95, Double(visionBox.height) * currentScale)
                currentBox = CGRect(
                    x: max(0.0, min(1.0 - boxW, cx - boxW * 0.5)),
                    y: max(0.0, min(1.0 - boxH, cy - boxH * 0.5)),
                    width: boxW,
                    height: boxH
                )
                if needsVisionReset {
                    let resetObs = VNDetectedObjectObservation(boundingBox: currentBox)
                    let req = VNTrackObjectRequest(detectedObjectObservation: resetObs)
                    req.trackingLevel = .accurate
                    trackRequest = req
                    sequenceHandler = VNSequenceRequestHandler()
                    try? sequenceHandler.perform([req], on: frame.image)
                }

                keyframes.append(BrushTrackKeyframe(
                    sourceTime: frame.pts,
                    tx: cx - Double(anchorCenter.x),
                    ty: cy - Double(anchorCenter.y),
                    scale: currentScale,
                    rotation: currentRotation,
                    confidence: min(1.0, max(0.0, chosenConf)),
                    visible: true
                ))
                return true
            } else {
                // Brief occlusion grace window: coast on Kalman velocity with `visible = false`.
                occludedRun += 1
                if occludedRun > BrushMotionTracker.maxOcclusionFrames {
                    return false
                }
                keyframes.append(BrushTrackKeyframe(
                    sourceTime: frame.pts,
                    tx: predCX - Double(anchorCenter.x),
                    ty: predCY - Double(anchorCenter.y),
                    scale: currentScale,
                    rotation: currentRotation,
                    confidence: 0,
                    visible: false
                ))
                return true
            }
        }

        /// Trims any trailing invisible coasting keyframes if tracking ended due to permanent loss/occlusion.
        func finalizedKeyframes() -> [BrushTrackKeyframe] {
            var trimmed = keyframes
            while let last = trimmed.last, !last.visible {
                trimmed.removeLast()
            }
            return trimmed
        }

        // MARK: - Native-Resolution Grayscale ROI Extraction & NCC Template Matching

        private static func extractGrayROI(
            from image: CGImage,
            pixelRect: CGRect
        ) -> (pixels: [Float], width: Int, height: Int, originX: Int, originY: Int)? {
            let imgW = image.width
            let imgH = image.height
            guard imgW > 0, imgH > 0 else { return nil }
            let clamped = pixelRect.integral.intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
            let w = Int(clamped.width)
            let h = Int(clamped.height)
            guard w > 0, h > 0, let cropped = image.cropping(to: clamped) else { return nil }
            guard let bytes = SmartMatteRefinement.extractGray8(from: cropped) else { return nil }
            let inv255: Float = 1.0 / 255.0
            var floats = [Float](repeating: 0, count: w * h)
            for i in 0..<bytes.count {
                floats[i] = Float(bytes[i]) * inv255
            }
            return (floats, w, h, Int(clamped.minX), Int(clamped.minY))
        }

        private static func extractTemplate(from image: CGImage, normalizedBox: CGRect) -> TemplatePatch? {
            let imgW = image.width
            let imgH = image.height
            guard imgW > 0, imgH > 0 else { return nil }
            // Convert bottom-left normalized center to top-left pixel center.
            let centerX = Double(normalizedBox.midX) * Double(imgW)
            let centerY = (1.0 - Double(normalizedBox.midY)) * Double(imgH)
            let rawW = Int((Double(normalizedBox.width) * Double(imgW)).rounded())
            let rawH = Int((Double(normalizedBox.height) * Double(imgH)).rounded())
            let tW = max(minTemplatePixels, min(maxTemplatePixels, min(imgW, rawW)))
            let tH = max(minTemplatePixels, min(maxTemplatePixels, min(imgH, rawH)))
            let ox = max(0, min(imgW - tW, Int((centerX - Double(tW) * 0.5).rounded())))
            let oy = max(0, min(imgH - tH, Int((centerY - Double(tH) * 0.5).rounded())))
            guard let roi = extractGrayROI(from: image, pixelRect: CGRect(x: ox, y: oy, width: tW, height: tH)),
                  roi.width == tW, roi.height == tH else {
                return nil
            }
            let n = tW * tH
            var mean: Float = 0
            vDSP_meanv(roi.pixels, 1, &mean, vDSP_Length(n))
            var centered = [Float](repeating: 0, count: n)
            var negMean = -mean
            vDSP_vsadd(roi.pixels, 1, &negMean, &centered, 1, vDSP_Length(n))
            var sumSq: Float = 0
            vDSP_svesq(centered, 1, &sumSq, vDSP_Length(n))
            let norm = sumSq.squareRoot()
            guard norm > 1e-3 else {
                return TemplatePatch(width: tW, height: tH, values: centered, hasTexture: false)
            }
            var normalized = [Float](repeating: 0, count: n)
            var invNorm = 1.0 / norm
            vDSP_vsmul(centered, 1, &invNorm, &normalized, 1, vDSP_Length(n))
            return TemplatePatch(width: tW, height: tH, values: normalized, hasTexture: true)
        }

        private static func evaluateTemplateNCC(
            template: TemplatePatch,
            in image: CGImage,
            centerNormalized: CGPoint
        ) -> Double {
            let imgW = image.width
            let imgH = image.height
            let cx = Double(centerNormalized.x) * Double(imgW)
            let cy = (1.0 - Double(centerNormalized.y)) * Double(imgH)
            let ox = max(0, min(imgW - template.width, Int((cx - Double(template.width) * 0.5).rounded())))
            let oy = max(0, min(imgH - template.height, Int((cy - Double(template.height) * 0.5).rounded())))
            guard let roi = extractGrayROI(
                from: image,
                pixelRect: CGRect(x: ox, y: oy, width: template.width, height: template.height)
            ), roi.width == template.width, roi.height == template.height else {
                return -1
            }
            return Double(template.score(in: roi.pixels, width: roi.width, x: 0, y: 0))
        }

        private static func searchTemplateNCC(
            template: TemplatePatch,
            in image: CGImage,
            centerNormalized: CGPoint,
            searchRadiusPx: Int
        ) -> (cx: Double, cy: Double, score: Double)? {
            let imgW = image.width
            let imgH = image.height
            let cx = Double(centerNormalized.x) * Double(imgW)
            let cy = (1.0 - Double(centerNormalized.y)) * Double(imgH)
            let halfW = Double(template.width) * 0.5
            let halfH = Double(template.height) * 0.5
            let minX = max(0, Int(floor(cx - halfW - Double(searchRadiusPx))))
            let minY = max(0, Int(floor(cy - halfH - Double(searchRadiusPx))))
            let maxX = min(imgW, Int(ceil(cx + halfW + Double(searchRadiusPx))))
            let maxY = min(imgH, Int(ceil(cy + halfH + Double(searchRadiusPx))))
            let roiW = maxX - minX
            let roiH = maxY - minY
            guard roiW >= template.width, roiH >= template.height,
                  let roi = extractGrayROI(from: image, pixelRect: CGRect(x: minX, y: minY, width: roiW, height: roiH)),
                  roi.width >= template.width, roi.height >= template.height else {
                return nil
            }

            let maxOffsetX = roi.width - template.width
            let maxOffsetY = roi.height - template.height

            // Coarse search (step 2) then 1-pixel refinement around best coarse candidate.
            let step = (maxOffsetX > 12 || maxOffsetY > 12) ? 2 : 1
            let coarse = template.bestMatch(
                in: roi.pixels, width: roi.width, xRange: 0...maxOffsetX, yRange: 0...maxOffsetY, step: step
            )
            var bestX = coarse?.x ?? 0
            var bestY = coarse?.y ?? 0
            var bestScore = coarse?.score ?? -2.0

            if step > 1, let fine = template.bestMatch(
                in: roi.pixels, width: roi.width,
                xRange: max(0, bestX - step)...min(maxOffsetX, bestX + step),
                yRange: max(0, bestY - step)...min(maxOffsetY, bestY + step),
                step: 1
            ), fine.score > bestScore {
                bestX = fine.x
                bestY = fine.y
                bestScore = fine.score
            }

            // Sub-pixel parabolic peak refinement in X and Y when interior to search window.
            var subX = Double(bestX)
            var subY = Double(bestY)
            if bestX > 0 && bestX < maxOffsetX {
                let sL = Double(template.score(in: roi.pixels, width: roi.width, x: bestX - 1, y: bestY))
                let sC = Double(bestScore)
                let sR = Double(template.score(in: roi.pixels, width: roi.width, x: bestX + 1, y: bestY))
                let denom = 2.0 * (sL - 2.0 * sC + sR)
                if abs(denom) > 1e-6 {
                    subX += max(-0.5, min(0.5, (sL - sR) / denom))
                }
            }
            if bestY > 0 && bestY < maxOffsetY {
                let sU = Double(template.score(in: roi.pixels, width: roi.width, x: bestX, y: bestY - 1))
                let sC = Double(bestScore)
                let sD = Double(template.score(in: roi.pixels, width: roi.width, x: bestX, y: bestY + 1))
                let denom = 2.0 * (sU - 2.0 * sC + sD)
                if abs(denom) > 1e-6 {
                    subY += max(-0.5, min(0.5, (sU - sD) / denom))
                }
            }

            let absCenterX = Double(roi.originX) + subX + Double(template.width) * 0.5
            let absCenterY = Double(roi.originY) + subY + Double(template.height) * 0.5
            let normX = max(0.0, min(1.0, absCenterX / Double(imgW)))
            let normY = max(0.0, min(1.0, 1.0 - absCenterY / Double(imgH)))
            return (normX, normY, Double(bestScore))
        }
    }
}

// MARK: - SmartBrushPromptExtractor (Scribble-to-SAM Prompts & Native-Res ROI Crop)

/// Converts rough `+`/`−` Smart Brush scribbles into compact SAM 2.1 interior point + box prompts
/// and computes padded native-resolution ROI crop windows so small targets (like bees) fill
/// SAM 2.1's `1024×1024` encoder input with crisp detail.
public enum SmartBrushPromptExtractor {
    /// Extracts up to `maxPoints` evenly spaced interior SAM 2.1 prompts from a rough scribble polyline
    /// in normalized `[0, 1]^2` top-left coordinates (matching `SmartMaskPrompt`).
    /// For positive multi-point strokes with meaningful extent, also emits a tight bounding-box prompt
    /// while respecting both `maxPoints` and `SmartMaskPrompt.maximumTokens`.
    public static func extractPrompts(
        fromNormalizedPoints points: [CGPoint],
        positive: Bool,
        sourceTime: Double? = nil,
        segmentID: UUID? = nil,
        maxPoints: Int = 5
    ) -> [SmartMaskPrompt] {
        guard maxPoints > 0 else { return [] }
        let valid: [CGPoint] = points.compactMap { pt in
            guard pt.x.isFinite, pt.y.isFinite else { return nil }
            return CGPoint(
                x: min(1.0, max(0.0, Double(pt.x))),
                y: min(1.0, max(0.0, Double(pt.y)))
            )
        }
        guard let first = valid.first else { return [] }

        let safeSourceTime: Double? = if let sourceTime, sourceTime.isFinite, sourceTime >= 0 {
            sourceTime
        } else {
            nil
        }

        if valid.count == 1 {
            return [SmartMaskPrompt(
                kind: .point(x: Double(first.x), y: Double(first.y), positive: positive),
                sourceTime: safeSourceTime,
                segmentID: segmentID
            )]
        }

        // Compute cumulative arc length and tight bounding box along the scribble.
        var cumulative: [Double] = [0.0]
        cumulative.reserveCapacity(valid.count)
        var minX = Double(first.x)
        var maxX = Double(first.x)
        var minY = Double(first.y)
        var maxY = Double(first.y)
        for i in 1..<valid.count {
            let prev = valid[i - 1]
            let curr = valid[i]
            let dist = hypot(Double(curr.x - prev.x), Double(curr.y - prev.y))
            cumulative.append(cumulative[i - 1] + dist)
            minX = min(minX, Double(curr.x))
            maxX = max(maxX, Double(curr.x))
            minY = min(minY, Double(curr.y))
            maxY = max(maxY, Double(curr.y))
        }
        let totalLength = cumulative.last ?? 0.0

        if totalLength < 1e-4 {
            let cx = 0.5 * (minX + maxX)
            let cy = 0.5 * (minY + maxY)
            return [SmartMaskPrompt(
                kind: .point(x: cx, y: cy, positive: positive),
                sourceTime: safeSourceTime,
                segmentID: segmentID
            )]
        }

        let boxW = maxX - minX
        let boxH = maxY - minY
        // Emit a tight positive box alongside interior points when positive scribble has clear 2D span.
        let includeBox = positive && boxW >= 0.015 && boxH >= 0.015 && maxPoints >= 2
        let tokenCap = SmartMaskPrompt.maximumTokens - (includeBox ? 2 : 0)
        let promptSlotCap = includeBox ? (maxPoints - 1) : maxPoints
        let desiredPoints = max(1, Int(ceil(totalLength / 0.05)))
        let sampleCount = max(1, min(min(promptSlotCap, tokenCap), desiredPoints))

        var result: [SmartMaskPrompt] = []
        result.reserveCapacity(sampleCount + (includeBox ? 1 : 0))

        for i in 0..<sampleCount {
            // Sample evenly spaced interior arc positions `(i + 0.5) / sampleCount` to stay well inside the stroke.
            let targetDist = totalLength * (Double(i) + 0.5) / Double(sampleCount)
            let pt = samplePolyline(valid, cumulativeLengths: cumulative, atDistance: targetDist)
            result.append(SmartMaskPrompt(
                kind: .point(x: Double(pt.x), y: Double(pt.y), positive: positive),
                sourceTime: safeSourceTime,
                segmentID: segmentID
            ))
        }

        if includeBox {
            // Pad slightly by 10% of span (clamped to [0, 1]) so the box encloses brush edges cleanly.
            let padX = min(0.03, max(0.004, boxW * 0.1))
            let padY = min(0.03, max(0.004, boxH * 0.1))
            let bx = max(0.0, minX - padX)
            let by = max(0.0, minY - padY)
            let bw = min(1.0 - bx, (maxX + padX) - bx)
            let bh = min(1.0 - by, (maxY + padY) - by)
            if bw > 1e-4 && bh > 1e-4 {
                result.append(SmartMaskPrompt(
                    kind: .box(x: bx, y: by, width: bw, height: bh),
                    sourceTime: safeSourceTime,
                    segmentID: segmentID
                ))
            }
        }
        return result
    }

    /// Computes a padded `2.5×` native-resolution ROI crop rectangle (minimum `256×256` px, clamped to `imageSize`)
    /// centered on the positive prompts so tiny objects (e.g. a bee) zoom cleanly into SAM 2.1.
    /// Returns `nil` when there are no positive prompts or when the ROI already spans ≥ 90% of the full frame.
    public static func roiCropRect(
        for prompts: [SmartMaskPrompt],
        imageSize: CGSize
    ) -> CGRect? {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0 else {
            return nil
        }

        let w = Double(imageSize.width)
        let h = Double(imageSize.height)
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity

        for prompt in prompts {
            switch prompt.kind {
            case let .point(x, y, positive) where positive:
                let px = min(1.0, max(0.0, x)) * w
                let py = min(1.0, max(0.0, y)) * h
                minX = min(minX, px)
                maxX = max(maxX, px)
                minY = min(minY, py)
                maxY = max(maxY, py)
            case let .box(x, y, bw, bh):
                let x0 = min(1.0, max(0.0, x)) * w
                let y0 = min(1.0, max(0.0, y)) * h
                let x1 = min(1.0, max(0.0, x + bw)) * w
                let y1 = min(1.0, max(0.0, y + bh)) * h
                minX = min(minX, x0)
                maxX = max(maxX, x1)
                minY = min(minY, y0)
                maxY = max(maxY, y1)
            default:
                continue
            }
        }

        guard minX.isFinite, minY.isFinite, maxX >= minX, maxY >= minY else {
            return nil
        }

        let cx = 0.5 * (minX + maxX)
        let cy = 0.5 * (minY + maxY)
        let spanW = maxX - minX
        let spanH = maxY - minY
        let targetW = min(w, max(256.0, spanW * 2.5))
        let targetH = min(h, max(256.0, spanH * 2.5))

        // If the padded ROI already covers essentially the entire frame, full-frame SAM needs no zoom crop.
        if targetW >= w * 0.90 && targetH >= h * 0.90 {
            return nil
        }

        let originX = max(0.0, min(w - targetW, cx - targetW * 0.5))
        let originY = max(0.0, min(h - targetH, cy - targetH * 0.5))
        let rect = CGRect(x: originX, y: originY, width: targetW, height: targetH)
            .integral
            .intersection(CGRect(origin: .zero, size: imageSize))
        return rect.isEmpty ? nil : rect
    }

    private static func samplePolyline(
        _ points: [CGPoint],
        cumulativeLengths: [Double],
        atDistance target: Double
    ) -> CGPoint {
        guard points.count == cumulativeLengths.count, let first = points.first, let last = points.last else {
            return points.first ?? .zero
        }
        if target <= 0 { return first }
        if target >= (cumulativeLengths.last ?? 0) { return last }
        for i in 1..<cumulativeLengths.count {
            if cumulativeLengths[i] >= target {
                let d0 = cumulativeLengths[i - 1]
                let d1 = cumulativeLengths[i]
                let seg = d1 - d0
                guard seg > 1e-9 else { return points[i] }
                let t = (target - d0) / seg
                let p0 = points[i - 1]
                let p1 = points[i]
                return CGPoint(
                    x: p0.x + (p1.x - p0.x) * CGFloat(t),
                    y: p0.y + (p1.y - p0.y) * CGFloat(t)
                )
            }
        }
        return last
    }
}
