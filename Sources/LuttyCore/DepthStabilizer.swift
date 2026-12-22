import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// Analysis scope for `depth analyze` and video depth stabilization.
public enum DepthTrackScope: String, Codable, CaseIterable, Sendable {
    case frame
    case shot
    case clip
}

/// Result of video depth stabilization persisted in `DepthTrackStore`.
public struct DepthTrackResult: Sendable {
    public let handle: DepthTrackHandle
    public let modelID: String
    public let framesAnalyzed: Int
    public let shots: [DepthShotSummary]
    public let depthRange: DepthMapStatistics
    public let cacheBytes: Int64
    public let elapsedMilliseconds: Int

    public init(
        handle: DepthTrackHandle,
        modelID: String,
        framesAnalyzed: Int,
        shots: [DepthShotSummary],
        depthRange: DepthMapStatistics,
        cacheBytes: Int64,
        elapsedMilliseconds: Int
    ) {
        self.handle = handle
        self.modelID = modelID
        self.framesAnalyzed = framesAnalyzed
        self.shots = shots
        self.depthRange = depthRange
        self.cacheBytes = cacheBytes
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// Streaming per-shot video depth stabilization (Plan 11):
/// 1. Shot boundary segmentation (explicit `TimelineEdits` cuts + `MaskCutDetector` visual cuts).
/// 2. Per-shot robust affine alignment (optical-flow warp via Vision Rev 2 + occlusion masking +
///    3-iteration scale-invariant Huber-reweighted WLS with drift regularization).
/// 3. Edge-preserving temporal EMA (`alpha = 0.45 + 0.55 * motionWeight * colorDiffWeight`)
///    using flow-warped luminance difference, streamed frame-by-frame in O(1) RAM.
public enum DepthStabilizer {
    public static let algorithmVersion = 1
    public static let baseAlpha: Float = 0.45
    public static let huberDelta: Float = 0.05
    public static let flowConsistencyLimitPx: Float = 2.5
    public static let lumaMismatchLimit: Float = 0.12

    /// One raw frame passed to the pure shot-stabilization solver (also directly unit-testable).
    public struct RawShotFrame: Sendable {
        public let pts: CMTime
        /// Raw relative inverse depth (higher = closer) or unaligned depth values, length `width * height`.
        public let rawDepth: [Float]
        /// Optional Rec.709 grayscale luminance in `[0, 1]`, length `width * height`.
        public let luminance: [Float]?
        /// Optional backward flow (`curr -> prev`) in flow-grid pixel units.
        package let backwardFlow: MaskOpticalFlow.FlowField?
        /// Optional forward flow (`prev -> curr`) for occlusion rejection.
        package let forwardFlow: MaskOpticalFlow.FlowField?

        public init(
            pts: CMTime,
            rawDepth: [Float],
            luminance: [Float]? = nil
        ) {
            self.pts = pts
            self.rawDepth = rawDepth
            self.luminance = luminance
            self.backwardFlow = nil
            self.forwardFlow = nil
        }

        package init(
            pts: CMTime,
            rawDepth: [Float],
            luminance: [Float]?,
            backwardFlow: MaskOpticalFlow.FlowField?,
            forwardFlow: MaskOpticalFlow.FlowField?
        ) {
            self.pts = pts
            self.rawDepth = rawDepth
            self.luminance = luminance
            self.backwardFlow = backwardFlow
            self.forwardFlow = forwardFlow
        }
    }

    public struct StabilizedShot: Sendable {
        public let frames: [(pts: CMTime, pixels: [UInt16])]
        public let summary: DepthShotSummary
    }

    // MARK: - Streaming Per-Shot Stabilization

    private struct StreamingShotStabilizer {
        let width: Int
        let height: Int
        let rawIsInverseDepth: Bool

        private var anchorScaleShift: (a: Float, b: Float) = (1, 0)
        private var prevAligned: [Float]?
        private var prevEMA: [Float]?
        private var prevLuma: [Float]?
        private var firstPTS: Double?
        private var lastPTS: Double?
        private var totalJitter: Double = 0
        private var jitterPairs: Int = 0
        private(set) var frameCount: Int = 0

        init(width: Int, height: Int, rawIsInverseDepth: Bool) {
            self.width = width
            self.height = height
            self.rawIsInverseDepth = rawIsInverseDepth
        }

        mutating func step(
            pts: CMTime,
            rawDepth: [Float],
            luminance: [Float]?,
            backwardFlow: MaskOpticalFlow.FlowField?,
            forwardFlow: MaskOpticalFlow.FlowField?
        ) -> [UInt16] {
            let count = width * height
            let rawAsDepth: [Float] = rawIsInverseDepth
                ? rawDepth.map { $0.isFinite ? -$0 : 0 }
                : rawDepth.map { $0.isFinite ? $0 : 0 }

            let ptsSec = pts.isNumeric ? pts.seconds : (lastPTS ?? 0)

            guard let prevAlignedField = prevAligned, let prevEMAField = prevEMA else {
                anchorScaleShift = DepthStabilizer.anchorAffine(for: rawDepth, rawIsInverseDepth: rawIsInverseDepth)
                let aligned0 = DepthStabilizer.applyAffine(rawAsDepth, a: anchorScaleShift.a, b: anchorScaleShift.b)
                prevAligned = aligned0
                prevEMA = aligned0
                prevLuma = luminance
                firstPTS = ptsSec
                lastPTS = ptsSec
                frameCount = 1
                return DepthStabilizer.quantizeDepth(aligned0)
            }

            let warped = DepthStabilizer.warpTwoFloatFields(
                first: prevAlignedField,
                second: prevEMAField,
                width: width,
                height: height,
                backwardFlow: backwardFlow,
                forwardFlow: forwardFlow,
                prevLuma: prevLuma,
                currLuma: luminance
            )

            // Pass 1 (streamed): scale-invariant Huber-reweighted WLS affine alignment against warped previous aligned frame.
            let fit = DepthStabilizer.solveHuberAffine(
                source: rawAsDepth,
                target: warped.first,
                validWeights: warped.weights,
                priorA: anchorScaleShift.a,
                priorB: anchorScaleShift.b,
                priorWeight: 0.0005
            )
            let currAligned = DepthStabilizer.applyAffine(rawAsDepth, a: fit.a, b: fit.b)

            // Pass 2 (streamed): edge-preserving temporal EMA using flow-warped luminance difference.
            let currEMA = DepthStabilizer.temporalEMA(aligned: currAligned, warped: warped, width: width, height: height)
            var frameMADSum: Double = 0
            var frameMADCount = 0
            for i in 0..<count where !(warped.weights[i] <= 0.01) {
                frameMADSum += abs(Double(currEMA[i] - warped.second[i]))
                frameMADCount += 1
            }

            if frameMADCount > 0 {
                totalJitter += frameMADSum / Double(frameMADCount)
                jitterPairs += 1
            }

            prevAligned = currAligned
            prevEMA = currEMA
            prevLuma = luminance
            lastPTS = ptsSec
            frameCount += 1
            return DepthStabilizer.quantizeDepth(currEMA)
        }

        var summary: DepthShotSummary? {
            guard frameCount > 0, let start = firstPTS else { return nil }
            let end = max(start, lastPTS ?? start)
            let meanJitter = jitterPairs > 0 ? totalJitter / Double(jitterPairs) : 0
            return DepthShotSummary(start: start, end: end, temporalJitter: meanJitter)
        }
    }

    /// Runs streaming scale-invariant Huber affine alignment + edge-preserving temporal EMA on one shot.
    /// `rawIsInverseDepth`: when true (Depth Anything V2 output), converts anchor via `d = 1 - norm(raw)` so `0 = near, 1 = far`.
    public static func stabilizeShot(
        _ frames: [RawShotFrame],
        width: Int,
        height: Int,
        rawIsInverseDepth: Bool = true
    ) -> StabilizedShot {
        guard !frames.isEmpty, width > 0, height > 0 else {
            return StabilizedShot(frames: [], summary: DepthShotSummary(start: 0, end: 0, temporalJitter: 0))
        }
        let count = width * height
        guard frames.allSatisfy({ $0.rawDepth.count == count }) else {
            return StabilizedShot(frames: [], summary: DepthShotSummary(start: 0, end: 0, temporalJitter: 0))
        }

        var state = StreamingShotStabilizer(width: width, height: height, rawIsInverseDepth: rawIsInverseDepth)
        var output: [(pts: CMTime, pixels: [UInt16])] = []
        output.reserveCapacity(frames.count)
        for frame in frames {
            let pixels = state.step(
                pts: frame.pts,
                rawDepth: frame.rawDepth,
                luminance: frame.luminance,
                backwardFlow: frame.backwardFlow,
                forwardFlow: frame.forwardFlow
            )
            output.append((frame.pts, pixels))
        }
        let summary = state.summary ?? DepthShotSummary(start: 0, end: 0, temporalJitter: 0)
        return StabilizedShot(frames: output, summary: summary)
    }

    // MARK: - Math Helpers

    private static func anchorAffine(for raw: [Float], rawIsInverseDepth: Bool) -> (a: Float, b: Float) {
        let converted = raw.compactMap { v -> Float? in
            guard v.isFinite else { return nil }
            return rawIsInverseDepth ? -v : v
        }
        guard !converted.isEmpty else { return (1, 0) }
        let sorted = converted.sorted()
        let p02 = sorted[max(0, min(sorted.count - 1, Int((Float(sorted.count - 1) * 0.02).rounded())))]
        let p98 = sorted[max(0, min(sorted.count - 1, Int((Float(sorted.count - 1) * 0.98).rounded())))]
        let span = max(1e-6, p98 - p02)
        let a = 1.0 / span
        let b = -p02 * a
        return (a, b)
    }

    private static func applyAffine(_ raw: [Float], a: Float, b: Float) -> [Float] {
        var out = [Float](repeating: 0, count: raw.count)
        for i in 0..<raw.count {
            let v = a * raw[i] + b
            out[i] = v.isFinite ? min(1.0, max(0.0, v)) : 0
        }
        return out
    }

    private static func quantizeDepth(_ depth: [Float]) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: depth.count)
        for i in 0..<depth.count {
            let v = depth[i].isFinite ? min(1.0, max(0.0, depth[i])) : 0
            out[i] = UInt16((v * 65535.0).rounded())
        }
        return out
    }

    /// Scale-invariant 3-iteration Huber-reweighted WLS solving `min sum w_i * (a * x_i + b - y_i)^2`.
    /// Pre-normalizes `u_i = priorA * x_i + priorB` into `[0, 1]` and solves for residual `(da, db)` around `(1, 0)`
    /// with relative bounds (`da in 0.1...10.0`), so real Depth Anything V2 inverse depth magnitudes (`priorA < 0.01`)
    /// are handled with exact scale invariance.
    public static func solveHuberAffine(
        source x: [Float],
        target y: [Float],
        validWeights baseW: [Float],
        priorA: Float,
        priorB: Float,
        priorWeight: Float = 0.02
    ) -> (a: Float, b: Float) {
        let n = min(x.count, min(y.count, baseW.count))
        let pA = Double(priorA)
        let pB = Double(priorB)
        guard n > 0, pA.isFinite, pB.isFinite, abs(pA) > 1e-12 else { return (priorA, priorB) }

        var da = 1.0
        var db = 0.0
        let delta = Double(huberDelta)

        for iter in 0..<3 {
            var sw = 0.0
            var su = 0.0
            var sy = 0.0
            var suu = 0.0
            var suy = 0.0

            // Serial: splitting these sums across threads would change their rounding.
            x.withUnsafeBufferPointer { x in
                y.withUnsafeBufferPointer { y in
                    baseW.withUnsafeBufferPointer { baseW in
                        for i in 0..<n {
                            let bw = Double(baseW[i])
                            guard bw > 1e-4 else { continue }
                            let xi = Double(x[i])
                            let yi = Double(y[i])
                            guard xi.isFinite, yi.isFinite else { continue }
                            let ui = pA * xi + pB
                            guard ui.isFinite else { continue }

                            var w = bw
                            if iter > 0 {
                                let residual = abs(da * ui + db - yi)
                                if residual > delta {
                                    w *= delta / residual
                                }
                            }
                            sw += w
                            su += w * ui
                            sy += w * yi
                            suu += w * ui * ui
                            suy += w * ui * yi
                        }
                    }
                }
            }

            guard sw > 1e-5 else { return (priorA, priorB) }
            // Scale-invariant ridge regularization toward residual identity (da = 1, db = 0).
            let reg = Double(priorWeight) * sw
            let m00 = suu + reg
            let m01 = su
            let m11 = sw + reg
            let r0 = suy + reg * 1.0
            let r1 = sy
            let det = m00 * m11 - m01 * m01
            guard abs(det) > 1e-10 else { break }

            let nextDA = (r0 * m11 - r1 * m01) / det
            let nextDB = (m00 * r1 - m01 * r0) / det
            if nextDA.isFinite && nextDB.isFinite && nextDA >= 0.1 && nextDA <= 10.0 {
                da = nextDA
                db = nextDB
            } else {
                break
            }
        }

        let a = da * pA
        let b = da * pB + db
        guard a.isFinite, b.isFinite else { return (priorA, priorB) }
        return (Float(a), Float(b))
    }

    package struct WarpedFields: Sendable {
        package let first: [Float]
        package let second: [Float]
        package let weights: [Float]
        package let motion: [Float]
        package let lumaDiff: [Float]?

        package init(first: [Float], second: [Float], weights: [Float], motion: [Float], lumaDiff: [Float]?) {
            self.first = first
            self.second = second
            self.weights = weights
            self.motion = motion
            self.lumaDiff = lumaDiff
        }
    }

    /// Blends each aligned value with the warped previous one, by motion and luminance difference.
    package static func temporalEMA(aligned: [Float], warped: WarpedFields, width: Int, height: Int) -> [Float] {
        let count = width * height
        let (weights, previous, motion, lumaDiff) = (warped.weights, warped.second, warped.motion, warped.lumaDiff)
        return [Float](unsafeUninitializedCapacity: count) { buffer, initializedCount in
            // Every row initializes all its own elements.
            nonisolated(unsafe) let output = buffer
            concurrentRows(height) { rows in
                for i in rows.lowerBound * width..<rows.upperBound * width {
                    let dCurr = aligned[i]
                    let wValid = weights[i]
                    if wValid <= 0.01 {
                        output.initializeElement(at: i, to: dCurr)
                        continue
                    }
                    let dPrev = previous[i]
                    let motionMag = motion[i]
                    let motionWeight = min(Float(1.0), motionMag / 8.0)
                    let colorDiff: Float = lumaDiff?[i] ?? abs(dCurr - dPrev)
                    let colorDiffWeight = min(Float(1.0), colorDiff / 0.15)
                    let alpha = min(Float(0.95), baseAlpha + (1.0 - baseAlpha) * motionWeight * colorDiffWeight)
                    let blended = alpha * dCurr + (1.0 - alpha) * dPrev
                    output.initializeElement(at: i, to: min(1.0, max(0.0, blended)))
                }
            }
            initializedCount = count
        }
    }

    package static func warpTwoFloatFields(
        first prevFirst: [Float],
        second prevSecond: [Float],
        width: Int,
        height: Int,
        backwardFlow: MaskOpticalFlow.FlowField?,
        forwardFlow: MaskOpticalFlow.FlowField?,
        prevLuma: [Float]?,
        currLuma: [Float]?
    ) -> WarpedFields {
        let count = width * height
        let hasLuma = (prevLuma?.count == count) && (currLuma?.count == count)

        guard let backwardFlow else {
            var weights = [Float](repeating: 1.0, count: count)
            var lumaDiff: [Float]? = hasLuma ? [Float](repeating: 0, count: count) : nil
            if let pL = prevLuma, let cL = currLuma, hasLuma {
                for i in 0..<count {
                    let diff = abs(pL[i] - cL[i])
                    lumaDiff?[i] = diff
                    if diff > lumaMismatchLimit {
                        weights[i] = 0
                    }
                }
            }
            return WarpedFields(
                first: prevFirst,
                second: prevSecond,
                weights: weights,
                motion: [Float](repeating: 0, count: count),
                lumaDiff: lumaDiff
            )
        }

        var firstOut = [Float](repeating: 0, count: count)
        var secondOut = [Float](repeating: 0, count: count)
        var weights = [Float](repeating: 0, count: count)
        var motion = [Float](repeating: 0, count: count)
        var lumaDiffOut = [Float](repeating: 0, count: hasLuma ? count : 0)

        MaskOpticalFlow.withSamplers(
            backward: backwardFlow, forward: forwardFlow, imageWidth: width, imageHeight: height
        ) { backward, forward in
            firstOut.withUnsafeMutableBufferPointer { firstBuffer in
                secondOut.withUnsafeMutableBufferPointer { secondBuffer in
                    weights.withUnsafeMutableBufferPointer { weightBuffer in
                        motion.withUnsafeMutableBufferPointer { motionBuffer in
                            lumaDiffOut.withUnsafeMutableBufferPointer { lumaBuffer in
                                // Each pixel is written by one thread only.
                                nonisolated(unsafe) let firstOut = firstBuffer
                                nonisolated(unsafe) let secondOut = secondBuffer
                                nonisolated(unsafe) let weights = weightBuffer
                                nonisolated(unsafe) let motion = motionBuffer
                                nonisolated(unsafe) let lumaDiff = lumaBuffer
                                concurrentRows(height) { rows in
                                    for y in rows {
                                        let row = y * width
                                        for x in 0..<width {
                                            let idx = row + x
                                            let (bdx, bdy) = backward.displacement(atPixelX: Float(x), y: Float(y))
                                            let sx = Float(x) + bdx
                                            let sy = Float(y) + bdy
                                            motion[idx] = hypot(bdx, bdy)
                                            guard sx >= 0, sy >= 0, sx <= Float(width - 1), sy <= Float(height - 1) else {
                                                continue
                                            }
                                            if let forward {
                                                let (fdx, fdy) = forward.displacement(atPixelX: sx, y: sy)
                                                let consistency = hypot(bdx + fdx, bdy + fdy)
                                                if consistency > flowConsistencyLimitPx {
                                                    continue
                                                }
                                            }
                                            if let pL = prevLuma, let cL = currLuma, hasLuma {
                                                let prevL = bilinear(pL, width: width, height: height, x: sx, y: sy)
                                                let diff = abs(prevL - cL[idx])
                                                lumaDiff[idx] = diff
                                                if diff > lumaMismatchLimit {
                                                    continue
                                                }
                                            }
                                            firstOut[idx] = bilinear(prevFirst, width: width, height: height, x: sx, y: sy)
                                            secondOut[idx] = bilinear(prevSecond, width: width, height: height, x: sx, y: sy)
                                            weights[idx] = 1.0
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return WarpedFields(
            first: firstOut,
            second: secondOut,
            weights: weights,
            motion: motion,
            lumaDiff: hasLuma ? lumaDiffOut : nil
        )
    }

    @inline(__always)
    private static func bilinear(_ data: [Float], width: Int, height: Int, x: Float, y: Float) -> Float {
        let cx = min(Float(width - 1), max(0, x))
        let cy = min(Float(height - 1), max(0, y))
        let x0 = Int(floor(cx))
        let y0 = Int(floor(cy))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let fx = cx - Float(x0)
        let fy = cy - Float(y0)
        let v00 = data[y0 * width + x0]
        let v10 = data[y0 * width + x1]
        let v01 = data[y1 * width + x0]
        let v11 = data[y1 * width + x1]
        return (v00 * (1 - fx) + v10 * fx) * (1 - fy) + (v01 * (1 - fx) + v11 * fx) * fy
    }

    // MARK: - Full Video Track Stabilization Pipeline

    package static func stabilizeVideo(
        source: URL,
        grade: Grade,
        scope: DepthTrackScope,
        anchorSourceTime: Double?,
        maximumSourceSeconds: Double? = nil,
        priority: AnalysisPriority = .interactive,
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared,
        depthEngine: DepthEngine = .live,
        force: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> DepthTrackResult {
        let clockStart = ContinuousClock.now
        try Task.checkCancellation()
        guard GradeEngine.isVideo(source) else {
            throw LuttyError.message("Video depth stabilisation requires a video clip.")
        }

        let inputProfile = grade.input.supported(for: source)
        let modelID = depthEngine.modelID
        let modelVersion = await depthEngine.modelVersion()
        guard let fingerprint = SourceFingerprint(source) else {
            throw LuttyError.message("Source file is missing or unreadable: \(source.lastPathComponent).")
        }

        let trackKey = try trackCacheKey(
            fingerprint: fingerprint,
            input: inputProfile,
            modelID: modelID,
            modelVersion: modelVersion
        )

        let asset = try await MediaFormats.prepareVideoAsset(source)
        guard try await asset.loadTracks(withMediaType: .video).first != nil else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration)
        let durationSeconds = duration.isNumeric ? duration.seconds : 0
        guard durationSeconds > 0 else {
            throw LuttyError.message("Video duration is unavailable.")
        }

        // Determine and deduplicate source-time spans to analyze.
        let timelineSegments = grade.timeline.segments(sourceDuration: durationSeconds).filter { !$0.isGap }
        let rawSpans: [(start: Double, end: Double)]
        if scope == .shot {
            let t = anchorSourceTime ?? timelineSegments.first?.sourceStart ?? 0
            if let matching = timelineSegments.first(where: { t >= $0.sourceStart - 0.05 && t <= $0.sourceEnd + 0.05 }) {
                rawSpans = [(matching.sourceStart, matching.sourceEnd)]
            } else {
                rawSpans = [(0, durationSeconds)]
            }
        } else {
            if timelineSegments.isEmpty {
                rawSpans = [(0, durationSeconds)]
            } else {
                rawSpans = timelineSegments.map { ($0.sourceStart, $0.sourceEnd) }
            }
        }
        let effectiveLimit = maximumSourceSeconds.flatMap { $0.isFinite && $0 > 0 ? min(durationSeconds, $0) : nil } ?? durationSeconds
        let targetSpans = mergeSpans(rawSpans, maxDuration: effectiveLimit)

        // Fast cache hit if existing `.ldepth` covers every requested span and not forced.
        let existingTrack = force ? nil : (try? DepthTrackStore.open(for: trackKey, cache: cache))
        if let existing = existingTrack {
            let allCovered = targetSpans.allSatisfy { span in
                span.end <= span.start + 1e-3
                    ? existing.covers(sourceSeconds: span.start)
                    : existing.covers(rangeStart: span.start, rangeEnd: span.end)
            }
            if allCovered, let firstPixels = existing.decodePixels(at: 0) {
                let stats = DepthMap.computeStatistics(pixels: firstPixels, width: existing.width, height: existing.height)
                let elapsed = elapsedMillis(since: clockStart)
                return DepthTrackResult(
                    handle: existing,
                    modelID: modelID,
                    framesAnalyzed: existing.frameCount,
                    shots: existing.shots,
                    depthRange: stats,
                    cacheBytes: existing.byteSize,
                    elapsedMilliseconds: elapsed
                )
            }
        }

        let job = AnalysisJobRequest(
            cacheKey: trackKey,
            title: "Depth Stabilisation",
            featureID: "depth.map",
            sourceURL: source,
            modelID: modelID,
            weightClass: .heavy,
            priority: priority
        )

        return try await scheduler.submit(job) { context in
            try await context.checkpoint()
            let preparedVideo = try await MediaFormats.prepareVideoWithWarnings(source)
            let jobAsset = preparedVideo.makeAsset(preciseTiming: true)
            guard let jobTrack = try await jobAsset.loadTracks(withMediaType: .video).first else {
                throw LuttyError.message("This file has no video track.")
            }
            let (naturalSize, preferredTransform, nominalRate) = try await (
                jobTrack.load(.naturalSize),
                jobTrack.load(.preferredTransform),
                jobTrack.load(.nominalFrameRate)
            )
            let orientedBounds = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform).integral
            let geometry = VideoFrameGeometry(orientation: preferredTransform, bounds: orientedBounds)
            let pixelSettings = try await GradeEngine.videoPixelSettings(for: jobTrack)
            let fps = (nominalRate.isFinite && nominalRate > 1) ? Double(nominalRate) : 30.0
            let nominalFrameDuration = 1.0 / fps
            let trailingSlack = max(0.08, 2.0 * nominalFrameDuration)

            let analysisContext = CIContext(options: GradeEngine.contextOptions)
            let engine = GradeEngine(context: analysisContext)

            var reducedGrade = Grade()
            reducedGrade.input = inputProfile
            reducedGrade.rendering = .neutral
            reducedGrade.autoMode = .off

            let initialExisting = force ? nil : (try? DepthTrackStore.open(for: trackKey, cache: cache))
            var allCompressed: [DepthTrackCompressedFrame] = []
            var allShots: [DepthShotSummary] = []
            var coverageRanges: [DepthTrackRange] = []
            var depthWidth = 0
            var depthHeight = 0
            var firstFrameStats: DepthMapStatistics?
            var shotIndexCounter: Int32 = (initialExisting?.records.map(\.shotIndex).max() ?? -1) + 1

            // Stream Pass 1 (Huber affine alignment) and Pass 2 (temporal EMA) frame-by-frame in O(1) RAM,
            // LZ4-compressing each stabilized 16-bit depth frame immediately.
            let totalDuration = max(0.001, targetSpans.reduce(0.0) { $0 + max(0.01, $1.end - $1.start) })
            var processedDuration = 0.0

            for span in targetSpans {
                try await context.checkpoint()
                let reader = try AVAssetReader(asset: jobAsset)
                let clampedStart = max(0, span.start)
                let isZeroLength = span.end <= clampedStart + 1e-4
                let spanDuration = max(0.01, span.end - clampedStart)
                let readDuration = max(0.04, (span.end - clampedStart) + trailingSlack)
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: clampedStart, preferredTimescale: 600_000),
                    duration: CMTime(seconds: readDuration, preferredTimescale: 600_000)
                )
                let trackOutput = AVAssetReaderTrackOutput(track: jobTrack, outputSettings: pixelSettings)
                trackOutput.alwaysCopiesSampleData = false
                guard reader.canAdd(trackOutput) else {
                    throw LuttyError.message("Could not read video frames for depth stabilisation.")
                }
                reader.add(trackOutput)
                guard reader.startReading() else {
                    throw reader.error ?? LuttyError.message("Could not read video frames for depth stabilisation.")
                }
                defer { reader.cancelReading() }

                var shotState: StreamingShotStabilizer?
                var spanStartPTS: Double?
                var spanEndPTS: Double?

                func finishShot() {
                    if let summary = shotState?.summary {
                        allShots.append(summary)
                        shotIndexCounter += 1
                    }
                    shotState = nil
                }

                let stopPastEnd = span.end + max(0.02, 0.5 * nominalFrameDuration)

                let neutralFrames = NeutralFrameSource(
                    output: trackOutput, geometry: geometry, engine: engine, grade: reducedGrade,
                    context: analysisContext, stopPastEnd: stopPastEnd, singleFrame: isZeroLength
                )
                let readerQueue = MediaReaderQueue("depth")
                let inferredFrames = InferredFrameSource(
                    engine: depthEngine, context: context,
                    size: depthWidth > 0 ? (width: depthWidth, height: depthHeight) : nil
                ) {
                    while true {
                        try await context.checkpoint()
                        switch try await neutralFrames.next(on: readerQueue) {
                        case .frame(let frame): return frame
                        case .skipped: continue
                        case .finished: return nil
                        }
                    }
                }
                // The next frame decodes while Core ML runs on this one, one inference at a time. The flows and the
                // luminance depend only on the images, so those overlap. The shot state steps through frames in order.
                try await withOrderedAnalysis(limit: 3) {
                    try await inferredFrames.next()
                } analyse: { (frame: InferredFrame) -> MeasuredFrame in
                    async let backwardFlow = frame.previous.flatMap {
                        MaskOpticalFlow.computeFlow(from: frame.image, to: $0)
                    }
                    async let forwardFlow = frame.previous.flatMap {
                        MaskOpticalFlow.computeFlow(from: $0, to: frame.image)
                    }
                    let luminance = extractNormalizedLuminance(
                        from: frame.image, width: frame.depth.width, height: frame.depth.height
                    )
                    return MeasuredFrame(
                        frame: frame, luminance: luminance,
                        backwardFlow: await backwardFlow, forwardFlow: await forwardFlow
                    )
                } consume: { measured in
                    let inference = measured.frame.depth
                    let pts = measured.frame.pts
                    let ptsSec = pts.seconds
                    let luma = measured.luminance
                    if measured.frame.followsCut { finishShot() }
                    depthWidth = inference.width
                    depthHeight = inference.height

                    if shotState == nil {
                        shotState = StreamingShotStabilizer(
                            width: depthWidth,
                            height: depthHeight,
                            rawIsInverseDepth: true
                        )
                    }
                    let stabilizedPixels = shotState!.step(
                        pts: pts,
                        rawDepth: inference.rawInverseDepth,
                        luminance: luma,
                        backwardFlow: measured.backwardFlow,
                        forwardFlow: measured.forwardFlow
                    )
                    if firstFrameStats == nil {
                        let guideLuma: [UInt8]? = luma?.map { value in
                            UInt8(max(0, min(255, (value * 255.0).rounded())))
                        }
                        firstFrameStats = DepthMap.computeStatistics(
                            pixels: stabilizedPixels,
                            width: depthWidth,
                            height: depthHeight,
                            guideLuma: guideLuma
                        )
                    }
                    allCompressed.append(DepthTrackStore.compressFrame(
                        pts: pts,
                        shotIndex: shotIndexCounter,
                        pixels: stabilizedPixels
                    ))

                    if spanStartPTS == nil { spanStartPTS = ptsSec }
                    spanEndPTS = ptsSec

                    let fraction = min(0.99, (processedDuration + max(0, ptsSec - clampedStart)) / totalDuration)
                    let progress = AnalysisProgress(
                        fraction: fraction,
                        stage: "Stabilizing depth",
                        detail: "\(allCompressed.count) frames"
                    )
                    context.reportProgress(progress)
                    onProgress?(progress)
                    return true
                }

                finishShot()
                if let s = spanStartPTS, let e = spanEndPTS {
                    coverageRanges.append(DepthTrackRange(start: s, end: e))
                }
                processedDuration += spanDuration
            }

            guard !allCompressed.isEmpty, depthWidth > 0, depthHeight > 0 else {
                throw LuttyError.message("No video frames could be analysed for depth.")
            }

            // Merge with any previously cached frames & shots outside our newly analyzed spans so partial shot updates accumulate.
            if !force, let existing = try? DepthTrackStore.open(for: trackKey, cache: cache),
               existing.width == depthWidth, existing.height == depthHeight {
                var mergedByMS: [Int64: DepthTrackCompressedFrame] = [:]
                for idx in 0..<existing.frameCount {
                    if let raw = existing.rawCompressedFrame(at: idx) {
                        mergedByMS[Int64((raw.pts.seconds * 1000.0).rounded())] = raw
                    }
                }
                for frame in allCompressed {
                    mergedByMS[Int64((frame.pts.seconds * 1000.0).rounded())] = frame
                }
                allCompressed = mergedByMS.values.sorted { $0.pts < $1.pts }
                coverageRanges = mergeRanges(existing.coverageRanges + coverageRanges)
                allShots = mergeShots(existing: existing.shots, incoming: allShots)
            } else {
                coverageRanges = mergeRanges(coverageRanges)
                allShots.sort { $0.start < $1.start }
            }

            let handle: DepthTrackHandle
            if let cache {
                handle = try DepthTrackStore.saveCompressed(
                    width: depthWidth,
                    height: depthHeight,
                    frames: allCompressed,
                    shots: allShots,
                    coverage: coverageRanges,
                    for: trackKey,
                    cache: cache
                )
            } else {
                let tmp = FileManager.default.temporaryDirectory
                    .appending(path: "lutty-depth-mem-\(UUID().uuidString).ldepth")
                defer { try? FileManager.default.removeItem(at: tmp) }
                try DepthTrackStore.writeCompressedPack(
                    to: tmp,
                    width: depthWidth,
                    height: depthHeight,
                    frames: allCompressed,
                    shots: allShots,
                    coverage: coverageRanges
                )
                handle = try DepthTrackStore.open(fileURL: tmp, key: trackKey.digest)
            }

            let stats = firstFrameStats ?? DepthMapStatistics(p05: 0, p95: 1, autoForegroundFocus: 0.25)
            let elapsed = elapsedMillis(since: clockStart)
            return DepthTrackResult(
                handle: handle,
                modelID: modelID,
                framesAnalyzed: handle.frameCount,
                shots: handle.shots,
                depthRange: stats,
                cacheBytes: handle.byteSize,
                elapsedMilliseconds: elapsed
            )
        }
    }

    // MARK: - Frame Pipeline

    private struct NeutralFrame: Sendable {
        let pts: CMTime
        let image: CGImage
        /// A cut separates this frame from the one decoded before it.
        let isCut: Bool
    }

    private struct InferredFrame: Sendable {
        let pts: CMTime
        let image: CGImage
        let depth: DepthInferenceResult
        /// The previous frame of the same shot.
        let previous: CGImage?
        let followsCut: Bool
    }

    private struct MeasuredFrame: Sendable {
        let frame: InferredFrame
        let luminance: [Float]?
        let backwardFlow: MaskOpticalFlow.FlowField?
        let forwardFlow: MaskOpticalFlow.FlowField?
    }

    /// Decodes and renders one span's frames in order. `next` runs only on the reader queue, one call at a time.
    private final class NeutralFrameSource: @unchecked Sendable {
        enum Step: Sendable {
            case frame(NeutralFrame)
            case skipped
            case finished
        }

        private let output: AVAssetReaderTrackOutput
        private let geometry: VideoFrameGeometry
        private let engine: GradeEngine
        private let grade: Grade
        private let context: CIContext
        private let stopPastEnd: Double
        private let singleFrame: Bool
        private var previousSignature: MaskCutDetector.Signature?
        private var hasFrame = false

        init(
            output: AVAssetReaderTrackOutput, geometry: VideoFrameGeometry, engine: GradeEngine, grade: Grade,
            context: CIContext, stopPastEnd: Double, singleFrame: Bool
        ) {
            self.output = output
            self.geometry = geometry
            self.engine = engine
            self.grade = grade
            self.context = context
            self.stopPastEnd = stopPastEnd
            self.singleFrame = singleFrame
        }

        func next(on queue: isolated MediaReaderQueue) throws -> Step {
            try autoreleasepool {
                if singleFrame, hasFrame { return .finished }
                guard let sample = output.copyNextSampleBuffer() else { return .finished }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                guard pts.isNumeric, let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return .skipped }
                guard pts.seconds.isFinite else { return .skipped }
                if hasFrame, pts.seconds > stopPastEnd { return .finished }

                let raw = geometry.present(pixelBuffer, using: engine, input: grade.input)
                let neutral = grade.rendersScene
                    ? engine.renderScene(raw, with: grade, auto: nil)
                    : engine.normalize(raw, with: grade)
                let image = try DepthStabilizer.renderNeutralCGImage(neutral, context: context)
                let signature = MaskCutDetector.signature(for: image)
                let isCut = previousSignature.flatMap { previous in
                    signature.map { MaskCutDetector.isCut(previous, $0) }
                } ?? false
                previousSignature = signature
                hasFrame = true
                return .frame(NeutralFrame(pts: pts, image: image, isCut: isCut))
            }
        }
    }

    /// Runs inference on one frame at a time while the next one decodes, and drops frames whose depth map has a
    /// different size from the track. Calls to `next` must not overlap.
    private actor InferredFrameSource {
        private let engine: DepthEngine
        private let context: AnalysisJobContext
        private let frames: ReadAhead<NeutralFrame>
        private var size: (width: Int, height: Int)?
        private var previous: CGImage?
        private var followsCut = false

        init(
            engine: DepthEngine, context: AnalysisJobContext, size: (width: Int, height: Int)?,
            read: @escaping @Sendable () async throws -> NeutralFrame?
        ) {
            self.engine = engine
            self.context = context
            self.size = size
            frames = ReadAhead(read)
        }

        func next() async throws -> InferredFrame? {
            while let (frame, depth) = try await frames.next({ [engine, context] frame in
                try await context.checkpoint()
                return (frame, try await engine.estimateDepth(frame.image))
            }) {
                if frame.isCut {
                    previous = nil
                    followsCut = true
                }
                let trackSize = size ?? (width: depth.width, height: depth.height)
                size = trackSize
                guard depth.width == trackSize.width, depth.height == trackSize.height else { continue }
                defer {
                    previous = frame.image
                    followsCut = false
                }
                return InferredFrame(
                    pts: frame.pts, image: frame.image, depth: depth, previous: previous, followsCut: followsCut
                )
            }
            return nil
        }
    }

    // MARK: - Cache Key & Rendering Helpers

    private struct TrackKeyParameters: Encodable {
        let input: String
        let algorithmVersion: Int
    }

    package static func trackCacheKey(
        fingerprint: SourceFingerprint,
        input: InputProfile,
        modelID: String,
        modelVersion: String
    ) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: fingerprint,
            featureID: "depth.map.track",
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: TrackKeyParameters(input: input.rawValue, algorithmVersion: algorithmVersion),
            schemaVersion: 1
        )
    }

    private static func renderNeutralCGImage(
        _ image: CIImage,
        context: CIContext
    ) throws -> CGImage {
        let extent = image.extent
        let aligned = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let longEdge = max(extent.width, extent.height)
        let maxSide: CGFloat = 518
        let scale = min(1.0, maxSide / max(1, longEdge))
        let w = max(1, Int((extent.width * scale).rounded()))
        let h = max(1, Int((extent.height * scale).rounded()))
        let sized = aligned.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / extent.width, y: CGFloat(h) / extent.height))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        guard let cg = context.createCGImage(
            sized,
            from: CGRect(x: 0, y: 0, width: w, height: h),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        ) else {
            throw LuttyError.message("Could not render video frame for depth estimation.")
        }
        return cg
    }

    private static func extractNormalizedLuminance(from image: CGImage, width: Int, height: Int) -> [Float]? {
        var gray = [UInt8](repeating: 0, count: width * height)
        let ok = gray.withUnsafeMutableBytes { dst -> Bool in
            guard let ctx = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        let inv255: Float = 1.0 / 255.0
        return gray.map { Float($0) * inv255 }
    }

    private static func mergeSpans(
        _ spans: [(start: Double, end: Double)],
        maxDuration: Double
    ) -> [(start: Double, end: Double)] {
        let clamped = spans
            .filter { $0.start.isFinite && $0.end.isFinite }
            .map { span -> (start: Double, end: Double) in
                let lo = max(0.0, min(maxDuration, min(span.start, span.end)))
                let hi = max(lo, min(maxDuration, max(span.start, span.end)))
                return (lo, hi)
            }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.end < rhs.end
            }
        var merged: [(start: Double, end: Double)] = []
        for span in clamped {
            if let last = merged.last, span.start <= last.end + 0.08 {
                merged[merged.count - 1] = (last.start, max(last.end, span.end))
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    private static func mergeShots(
        existing: [DepthShotSummary],
        incoming: [DepthShotSummary]
    ) -> [DepthShotSummary] {
        var kept = existing.filter { oldShot in
            !incoming.contains { newShot in
                let overlap = min(oldShot.end, newShot.end) - max(oldShot.start, newShot.start)
                let oldLen = max(1e-3, oldShot.end - oldShot.start)
                return overlap > 0.5 * oldLen
                    || (abs(oldShot.start - newShot.start) <= 0.05 && abs(oldShot.end - newShot.end) <= 0.05)
            }
        }
        kept.append(contentsOf: incoming)
        kept.sort { $0.start < $1.start }
        return kept
    }

    private static func mergeRanges(_ ranges: [DepthTrackRange]) -> [DepthTrackRange] {
        let sorted = ranges.filter { $0.start.isFinite && $0.end.isFinite }.sorted { $0.start < $1.start }
        var merged: [DepthTrackRange] = []
        for r in sorted {
            if let last = merged.last, r.start <= last.end + 0.08 {
                merged[merged.count - 1] = DepthTrackRange(start: last.start, end: max(last.end, r.end))
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    private static func elapsedMillis(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return max(0, Int((Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15).rounded()))
    }
}
