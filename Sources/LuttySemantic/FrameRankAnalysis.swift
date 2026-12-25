import Accelerate
import CoreGraphics
import CoreImage
@preconcurrency import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime
import Vision

/// Frame decoding, compact visual feature extraction, coarse-to-fine sampling schedules,
/// reference/favourite profiling, and container-agnostic shot/transition detection.
package enum FrameRankAnalysis {
    package static let analysisLongEdge: Int = 640
    package static let maxCandidateHardCap: Int = 1_200
    package static let maxFavouriteStills: Int = 64
    private static let proxyWidth: Int = 64
    private static let proxyHeight: Int = 36
    private static let canonicalSparseSteps: [Double] = [0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 30.0, 60.0]

    package struct ResolvedRange: Equatable, Sendable {
        package let start: Double
        package let end: Double
        package let anchor: Double
        package let isPoint: Bool
        package let isEmpty: Bool
    }

    package struct CoarsePlan: Equatable, Sendable {
        package let coarseTimes: [Double]
        package let coarseStep: Double
        package let fineBudget: Int
    }

    // MARK: - Range & Coarse-to-Fine Scheduling

    /// Clips `target` onto `[0, duration)` in source seconds.
    package static func resolveRange(target: FrameTarget, duration: Double) throws -> ResolvedRange {
        guard duration.isFinite, duration > 0 else {
            throw LuttyError.message("Video duration is unavailable for smart frame selection.")
        }

        if target.start != nil || target.end != nil {
            let rawStart = target.start ?? 0
            let rawEnd = target.end ?? duration
            guard rawStart.isFinite, rawEnd.isFinite else {
                throw LuttyError.message("Target range bounds must be finite.")
            }
            guard rawEnd >= rawStart else {
                throw LuttyError.message("Target range end (\(rawEnd)s) must not precede start (\(rawStart)s).")
            }
            if rawEnd <= 0 || rawStart >= duration {
                return ResolvedRange(start: 0, end: 0, anchor: 0, isPoint: false, isEmpty: true)
            }
            let clippedStart = max(0, min(rawStart, duration))
            let clippedEnd = max(clippedStart, min(rawEnd, duration))
            let rawAnchor = target.time.isFinite ? target.time : (clippedStart + clippedEnd) * 0.5
            let anchor = min(clippedEnd, max(clippedStart, rawAnchor))
            return ResolvedRange(
                start: clippedStart,
                end: clippedEnd,
                anchor: anchor,
                isPoint: clippedEnd <= clippedStart,
                isEmpty: false
            )
        }

        guard target.time.isFinite else {
            throw LuttyError.message("Target time must be finite.")
        }
        if target.time < 0 || target.time > duration {
            return ResolvedRange(start: 0, end: 0, anchor: 0, isPoint: true, isEmpty: true)
        }
        let clamped = min(max(0, target.time), max(0, duration - 1e-4))
        return ResolvedRange(start: clamped, end: clamped, anchor: clamped, isPoint: true, isEmpty: false)
    }

    /// Computes a bounded coarse sampling schedule, aligning sparse movie-wide scans to canonical grid
    /// steps so `FrameRankCache` achieves high cache hit rates across repeated queries and modes.
    package static func makeCoarsePlan(
        rangeStart: Double,
        rangeEnd: Double,
        fps: Double,
        maxBudget: Int
    ) -> CoarsePlan {
        let safeBudget = max(1, min(maxBudget, maxCandidateHardCap))
        let safeFPS = fps.isFinite && fps > 0 ? fps : 30.0
        let span = max(0, rangeEnd - rangeStart)

        guard span > 1e-6 else {
            return CoarsePlan(coarseTimes: [rangeStart], coarseStep: 0, fineBudget: 0)
        }

        let approxFrames = max(1, Int(ceil(span * safeFPS)))
        if approxFrames <= min(safeBudget, 36) || safeBudget <= 12 {
            let count = max(1, min(approxFrames, safeBudget))
            let step = span / Double(count)
            var times: [Double] = []
            times.reserveCapacity(count)
            for idx in 0..<count {
                times.append(rangeStart + (Double(idx) + 0.5) * step)
            }
            return CoarsePlan(coarseTimes: times, coarseStep: step, fineBudget: 0)
        }

        let coarseBudget = max(min(safeBudget, 16), Int((Double(safeBudget) * 0.65).rounded(.down)))
        let fineBudget = max(0, safeBudget - coarseBudget)
        let rawStep = span / Double(coarseBudget)

        // Use canonical global grid alignment for sparse scans (>= 0.5s stride) so movie-wide and
        // sub-range queries reuse cached bucket samples across different pick modes.
        if rawStep >= 0.5 {
            let step = canonicalSparseSteps.first(where: { span / $0 <= Double(coarseBudget) }) ?? rawStep
            let firstCell = Int(floor(rangeStart / step))
            let lastCell = Int(ceil(rangeEnd / step))
            var aligned: [Double] = []
            aligned.reserveCapacity(min(coarseBudget, max(0, lastCell - firstCell + 1)))
            for cell in firstCell...lastCell {
                let t = (Double(cell) + 0.5) * step
                if t >= rangeStart && t < rangeEnd {
                    aligned.append(t)
                    if aligned.count >= coarseBudget { break }
                }
            }
            if aligned.count >= 2 {
                return CoarsePlan(coarseTimes: aligned, coarseStep: step, fineBudget: fineBudget)
            }
        }

        let count = max(1, min(approxFrames, coarseBudget))
        let step = span / Double(count)
        var times: [Double] = []
        times.reserveCapacity(count)
        for idx in 0..<count {
            times.append(rangeStart + (Double(idx) + 0.5) * step)
        }
        return CoarsePlan(coarseTimes: times, coarseStep: step, fineBudget: fineBudget)
    }

    /// Generates bounded Stage-2 local refinement timestamps around top coarse anchors.
    package static func makeFineProbeTimes(
        anchorTimes: [Double],
        existingTimes: [Double],
        rangeStart: Double,
        rangeEnd: Double,
        coarseStep: Double,
        fps: Double,
        maxAdditional: Int
    ) -> [Double] {
        guard maxAdditional > 0, !anchorTimes.isEmpty, rangeEnd > rangeStart else { return [] }
        let safeFPS = fps.isFinite && fps > 0 ? fps : 30.0
        let framePeriod = 1.0 / safeFPS
        guard coarseStep > framePeriod * 2.0 else { return [] }

        let delta = min(coarseStep * 0.30, max(framePeriod * 2.0, 0.25))
        let dedupeTol = max(0.001, framePeriod * 0.6)
        let offsets: [Double] = [-delta, delta, -2.0 * delta, 2.0 * delta]

        var probes: [Double] = []
        probes.reserveCapacity(maxAdditional)

        func isDuplicate(_ t: Double) -> Bool {
            existingTimes.contains(where: { abs($0 - t) <= dedupeTol })
                || probes.contains(where: { abs($0 - t) <= dedupeTol })
        }

        // Interleave offsets across anchors so every anchor gets its closest ±delta neighbours first.
        for offset in offsets {
            for anchor in anchorTimes {
                if probes.count >= maxAdditional { return probes.sorted() }
                let candidate = anchor + offset
                guard candidate >= rangeStart, candidate < rangeEnd, !isDuplicate(candidate) else {
                    continue
                }
                probes.append(candidate)
            }
        }
        return probes.sorted()
    }

    /// Snaps requested source times to actual presentation timestamps in `timeline`, enforcing the
    /// half-open interval `[rangeStart, rangeEnd)` and removing duplicate frames.
    package static func snapUniqueTimestamps(
        _ requested: [Double],
        rangeStart: Double,
        rangeEnd: Double,
        isPoint: Bool,
        timeline: VideoFrameTimeline
    ) async throws -> [Double] {
        guard !requested.isEmpty else { return [] }
        let duration = await timeline.duration
        let dedupeTol = FrameRankCache.timestampTolerance

        var snapped: [Double] = []
        snapped.reserveCapacity(requested.count)
        var fallbackCandidate: Double?

        for time in requested {
            try Task.checkCancellation()
            let clampedReq = min(max(0, time), duration)
            var candidate = try await timeline.steppedTime(from: clampedReq, by: 0)

            if !isPoint, rangeEnd > rangeStart {
                if candidate >= rangeEnd {
                    if let earlier = try? await timeline.steppedTime(from: candidate, by: -1),
                       earlier >= rangeStart && earlier < rangeEnd {
                        candidate = earlier
                    } else {
                        continue
                    }
                } else if candidate < rangeStart {
                    if let later = try? await timeline.steppedTime(from: candidate, by: 1),
                       later >= rangeStart && later < rangeEnd {
                        candidate = later
                    } else {
                        if fallbackCandidate == nil { fallbackCandidate = candidate }
                        continue
                    }
                }
            }

            if !snapped.contains(where: { abs($0 - candidate) <= dedupeTol }) {
                snapped.append(candidate)
            }
        }

        if snapped.isEmpty, let fallbackCandidate {
            snapped.append(fallbackCandidate)
        }
        return snapped.sorted()
    }

    // MARK: - Single-Frame Decode & Feature Extraction

    /// Decodes a single source frame via `timeline` (supporting MP4, MOV, and prepared MKV),
    /// renders display-referred pixels, runs `CullAnalyzer` + `FrameRankVisualProfile`, and optionally
    /// computes an OpenCLIP embedding when a local `SemanticModel` is active.
    package static func analyzeFrame(
        at seconds: Double,
        timeline: VideoFrameTimeline,
        grade: Grade,
        edited: Bool,
        engine: GradeEngine,
        semanticModel: SemanticModel?,
        localQuery: FrameVisualQuery? = nil,
        existingCached: FrameRankSample? = nil,
        map: TimelineTimeMap? = nil
    ) async throws -> (sample: FrameRankSample, clipEmbedding: [Float]?)? {
        try Task.checkCancellation()

        // Pure cache hit when no OpenCLIP embedding is needed.
        if let existingCached, semanticModel == nil, localQuery == nil {
            return (existingCached, nil)
        }

        let decoded = try await decodeFrame(at: seconds, timeline: timeline, grade: grade, map: map)
        guard let rendered = try measureFrame(
            decoded, grade: grade, edited: edited, engine: engine, keepsImage: semanticModel != nil,
            localQuery: localQuery, existingCached: existingCached
        ) else { return nil }
        try Task.checkCancellation()

        var clipEmbedding: [Float]?
        if let semanticModel, let cgImage = rendered.cgImageForCLIP {
            clipEmbedding = try await semanticModel.embed(image: cgImage)
        }
        return (rendered.sample, clipEmbedding)
    }

    package struct DecodedFrame: Sendable {
        let pts: CMTime
        let frame: VideoPreviewFrame
        let isHDRToneMapped: Bool
        /// Where the frame is in the edited clip, which is the time replaced screens and other timed edits use.
        let editedSeconds: Double
    }

    /// The decoding half of `analyzeFrame`. `timeline` reads fastest when times ascend.
    package static func decodeFrame(
        at seconds: Double, timeline: VideoFrameTimeline, grade: Grade, map: TimelineTimeMap? = nil
    ) async throws -> DecodedFrame {
        let pts = try await timeline.steppedTimestamp(from: seconds, by: 0)
        let decoded = try await timeline.batchFrame(at: pts, input: grade.input, longEdge: analysisLongEdge)
        try Task.checkCancellation()
        let hdr = await timeline.hasHDRTransfer
        let isHDRToneMapped = grade.input.hdrTransferOverride != nil || (grade.input == .display && hdr)
        return DecodedFrame(pts: pts, frame: decoded, isHDRToneMapped: isHDRToneMapped,
                            editedSeconds: map?.editedTimes(forSourceTime: pts).first?.seconds ?? decoded.time)
    }

    /// The per-frame half of `analyzeFrame`, except the OpenCLIP embedding of the image it returns when `keepsImage`.
    package static func measureFrame(
        _ source: DecodedFrame,
        grade: Grade,
        edited: Bool,
        engine: GradeEngine,
        keepsImage: Bool,
        localQuery: FrameVisualQuery?,
        existingCached: FrameRankSample?
    ) throws -> (sample: FrameRankSample, cgImageForCLIP: CGImage?)? {
        let pts = source.pts
        let decoded = source.frame
        let actualSeconds = decoded.time
        let isHDRToneMapped = source.isHDRToneMapped

        return try autoreleasepool {
            let outputCI: CIImage
            if edited {
                outputCI = engine.render(
                    decoded.image,
                    with: grade,
                    at: source.editedSeconds,
                    includeText: false,
                    sourceTime: pts,
                    sourceIsHDR: isHDRToneMapped,
                    skipSpatialNoiseReduction: true
                )
                try grade.pictureReplacementSession?.checkFailure()
            } else if grade.input.isLog {
                var logGrade = Grade()
                logGrade.input = grade.input
                logGrade.rendering = .standard
                logGrade.autoMode = .off
                outputCI = engine.render(decoded.image, with: logGrade, includeText: false)
            } else {
                outputCI = decoded.image
            }

            let scaled = PreviewMedia.scaled(outputCI, longEdge: analysisLongEdge)
            guard let cgImage = renderToSRGBCGImage(scaled) else {
                return nil
            }
            try Task.checkCancellation()

            var sample: FrameRankSample
            if let existingCached {
                sample = existingCached
            } else {
                let cull = try CullAnalyzer.analyzeImage(cgImage)
                let visual = extractVisualProfile(from: cgImage)
                sample = FrameRankSample(time: actualSeconds, cull: cull, visual: visual)
            }
            if let localQuery {
                let evidence = try localQuery.evidence(in: cgImage, analysis: sample.cull)
                sample.localScore = evidence.score
                sample.localReasons = evidence.reasons
            }
            return (sample, keepsImage ? cgImage : nil)
        }
    }

    /// Extracts low-level spatial blocks, histogram, tonal spread, colorfulness, and attention-saliency
    /// composition metrics from an sRGB `CGImage`.
    package static func extractVisualProfile(from cgImage: CGImage) -> FrameRankVisualProfile {
        let width = proxyWidth
        let height = proxyHeight
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let drew: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: GradeEngine.sRGB,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return .empty }

        let cols = FrameRankVisualProfile.blockColumns
        let rows = FrameRankVisualProfile.blockRows
        let cellW = width / cols   // 8
        let cellH = height / rows  // 6
        let cellPixels = max(1, cellW * cellH)

        var blockSums = [Int](repeating: 0, count: cols * rows * 3)
        var jointHist = [UInt16](repeating: 0, count: FrameRankVisualProfile.histogramBinCount)
        var lumaHist = [Int](repeating: 0, count: 256)
        var lumaGrid = [Float](repeating: 0, count: width * height)

        var lumaSum: Double = 0
        var lumaSqSum: Double = 0
        var rgSum: Double = 0
        var rgSqSum: Double = 0
        var ybSum: Double = 0
        var ybSqSum: Double = 0

        let pixelCount = width * height
        for y in 0..<height {
            let blockRow = min(rows - 1, y / cellH)
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let r = Int(pixels[offset])
                let g = Int(pixels[offset + 1])
                let b = Int(pixels[offset + 2])

                let blockCol = min(cols - 1, x / cellW)
                let blockBase = (blockRow * cols + blockCol) * 3
                blockSums[blockBase] += r
                blockSums[blockBase + 1] += g
                blockSums[blockBase + 2] += b

                let lumaInt = max(0, min(255, (54 * r + 183 * g + 19 * b) >> 8))
                lumaHist[lumaInt] += 1
                let lumaNorm = Double(lumaInt) / 255.0
                lumaGrid[y * width + x] = Float(lumaNorm)
                lumaSum += lumaNorm
                lumaSqSum += lumaNorm * lumaNorm

                let blueChroma = max(0, min(3, (b - lumaInt + 256) >> 7))
                let redChroma = max(0, min(3, (r - lumaInt + 256) >> 7))
                let histBin = (lumaInt >> 5) * 16 + blueChroma * 4 + redChroma
                if histBin >= 0 && histBin < jointHist.count && jointHist[histBin] < UInt16.max {
                    jointHist[histBin] &+= 1
                }

                let rg = Double(r - g)
                let yb = 0.5 * Double(r + g) - Double(b)
                rgSum += rg
                rgSqSum += rg * rg
                ybSum += yb
                ybSqSum += yb * yb
            }
        }

        var blocks = [UInt8](repeating: 0, count: FrameRankVisualProfile.blockByteCount)
        for index in 0..<blocks.count {
            blocks[index] = UInt8(max(0, min(255, blockSums[index] / cellPixels)))
        }

        let invN = 1.0 / Double(pixelCount)
        let meanLuma = lumaSum * invN
        let lumaVar = max(0.0, lumaSqSum * invN - meanLuma * meanLuma)
        let lumaStdDev = Float(sqrt(lumaVar))

        let p05 = luminancePercentile(lumaHist, total: pixelCount, fraction: 0.05)
        let p95 = luminancePercentile(lumaHist, total: pixelCount, fraction: 0.95)
        let dynamicRange = CullScoring.clamp01(p95 - p05)

        let meanRG = rgSum * invN
        let meanYB = ybSum * invN
        let varRG = max(0.0, rgSqSum * invN - meanRG * meanRG)
        let varYB = max(0.0, ybSqSum * invN - meanYB * meanYB)
        let rawColorfulness = sqrt(varRG + varYB) + 0.3 * sqrt(meanRG * meanRG + meanYB * meanYB)
        let colorfulness = CullScoring.clamp01(Float(rawColorfulness / 100.0))

        let saliency = computeSaliencyComposition(cgImage: cgImage, lumaGrid: lumaGrid, width: width, height: height)

        return FrameRankVisualProfile(
            blocks: blocks,
            histogram: jointHist,
            lumaStdDev: lumaStdDev,
            dynamicRange: dynamicRange,
            colorfulness: colorfulness,
            saliencyStrength: saliency.strength,
            saliencyCenterX: saliency.centerX,
            saliencyCenterY: saliency.centerY,
            compositionScore: saliency.compositionScore
        )
    }

    private static func luminancePercentile(_ hist: [Int], total: Int, fraction: Double) -> Float {
        guard total > 0 else { return 0 }
        let target = max(1, Int((Double(total) * fraction).rounded()))
        var cumulative = 0
        for bin in 0..<hist.count {
            cumulative += hist[bin]
            if cumulative >= target {
                return Float(bin) / 255.0
            }
        }
        return 1.0
    }

    private static func computeSaliencyComposition(
        cgImage: CGImage,
        lumaGrid: [Float],
        width: Int,
        height: Int
    ) -> (strength: Float, centerX: Float, centerY: Float, compositionScore: Float) {
        if cgImage.width >= 32, cgImage.height >= 32 {
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            let request = VNGenerateAttentionBasedSaliencyImageRequest()
            if (try? handler.perform([request])) != nil,
               let observation = request.results?.first as? VNSaliencyImageObservation,
               let parsed = parseSaliencyObservation(observation) {
                let comp = compositionBalanceScore(
                    centerX: parsed.centerX,
                    centerY: parsed.centerY,
                    strength: parsed.strength
                )
                return (parsed.strength, parsed.centerX, parsed.centerY, comp)
            }
        }

        // Fast gradient-energy fallback when Vision saliency is skipped or fails on tiny frames.
        var weightSum: Double = 0
        var weightedX: Double = 0
        var weightedY: Double = 0
        var maxEnergy: Double = 0
        let interiorW = max(1, width - 2)
        let interiorH = max(1, height - 2)

        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let gx = Double(lumaGrid[y * width + (x + 1)] - lumaGrid[y * width + (x - 1)])
                let gy = Double(lumaGrid[(y + 1) * width + x] - lumaGrid[(y - 1) * width + x])
                let energy = hypot(gx, gy)
                if energy > maxEnergy { maxEnergy = energy }
                weightSum += energy
                weightedX += energy * (Double(x) / Double(width - 1))
                // Flip Y so 0 = bottom, 1 = top (matching Vision normalized coordinates).
                weightedY += energy * (1.0 - Double(y) / Double(height - 1))
            }
        }

        let meanEnergy = weightSum / Double(interiorW * interiorH)
        let strength = CullScoring.clamp01(Float(min(1.0, (maxEnergy - meanEnergy) * 1.4)))
        let cx = weightSum > 1e-6 ? Float(weightedX / weightSum) : 0.5
        let cy = weightSum > 1e-6 ? Float(weightedY / weightSum) : 0.5
        let comp = compositionBalanceScore(centerX: cx, centerY: cy, strength: strength)
        return (strength, cx, cy, comp)
    }

    private static func parseSaliencyObservation(
        _ observation: VNSaliencyImageObservation
    ) -> (strength: Float, centerX: Float, centerY: Float)? {
        var objectStrength: Float = 0
        var objCenterX: Float?
        var objCenterY: Float?

        if let objects = observation.salientObjects, !objects.isEmpty {
            if let primary = objects.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
                let area = Float(primary.boundingBox.width * primary.boundingBox.height)
                let areaFactor = min(1.0, sqrt(max(0, area)) * 2.2)
                objectStrength = CullScoring.clamp01(areaFactor * primary.confidence)
                objCenterX = CullScoring.clamp01(Float(primary.boundingBox.midX))
                objCenterY = CullScoring.clamp01(Float(primary.boundingBox.midY))
            }
        }

        let buffer = observation.pixelBuffer
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else {
            guard let cx = objCenterX, let cy = objCenterY else { return nil }
            return (objectStrength, cx, cy)
        }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, bytesPerRow >= width * MemoryLayout<Float>.size else { return nil }

        var peak: Float = 0
        var sum: Double = 0
        var weightedX: Double = 0
        var weightedY: Double = 0
        var weightTotal: Double = 0

        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
            let normY = height > 1 ? (1.0 - Double(y) / Double(height - 1)) : 0.5
            for x in 0..<width {
                let v = row[x]
                guard v.isFinite, v >= 0 else { continue }
                if v > peak { peak = v }
                let dv = Double(v)
                sum += dv
                // Weight centroid quadratically toward peak attention.
                let w = dv * dv
                let normX = width > 1 ? (Double(x) / Double(width - 1)) : 0.5
                weightedX += w * normX
                weightedY += w * normY
                weightTotal += w
            }
        }

        let mean = Float(sum / Double(width * height))
        let heatmapStrength = CullScoring.clamp01((peak - mean) * 1.4)
        let strength = max(objectStrength, heatmapStrength)
        let cx = objCenterX ?? (weightTotal > 1e-9 ? CullScoring.clamp01(Float(weightedX / weightTotal)) : 0.5)
        let cy = objCenterY ?? (weightTotal > 1e-9 ? CullScoring.clamp01(Float(weightedY / weightTotal)) : 0.5)
        return (strength, cx, cy)
    }

    /// Scores how well a subject centroid aligns with rule-of-thirds power points or balanced center
    /// while penalizing subjects crowded against frame edges.
    package static func compositionBalanceScore(
        centerX: Float,
        centerY: Float,
        strength: Float
    ) -> Float {
        let cx = Double(CullScoring.clamp01(centerX))
        let cy = Double(CullScoring.clamp01(centerY))
        let anchors: [(Double, Double)] = [
            (1.0 / 3.0, 1.0 / 3.0),
            (2.0 / 3.0, 1.0 / 3.0),
            (1.0 / 3.0, 2.0 / 3.0),
            (2.0 / 3.0, 2.0 / 3.0),
            (0.5, 0.5),
        ]
        var minDist = Double.infinity
        for (ax, ay) in anchors {
            let d = hypot(cx - ax, cy - ay)
            if d < minDist { minDist = d }
        }
        let alignment = max(0.0, 1.0 - minDist / 0.35)
        let edgeMargin = min(min(cx, 1.0 - cx), min(cy, 1.0 - cy))
        let marginFactor = min(1.0, max(0.35, edgeMargin / 0.16))
        let raw = (0.55 * alignment + 0.45 * Double(CullScoring.clamp01(strength))) * marginFactor
        return CullScoring.clamp01(Float(raw))
    }

    // MARK: - Reference & Personal Favourites Profiling

    /// Loads and extracts Vision feature print, visual profile, and optional OpenCLIP embedding for `url`.
    package static func loadReferenceProfile(
        from url: URL,
        semanticModel: SemanticModel?
    ) async throws -> FrameRankReferenceProfile {
        try Task.checkCancellation()
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.mediaFile.path) else {
            throw LuttyError.message("Reference image not found at \(standardized.mediaFile.path).")
        }

        let poster = try await PreviewMedia.poster(from: standardized, longEdge: analysisLongEdge)
        try Task.checkCancellation()

        let extracted: (fp: [Float], visual: FrameRankVisualProfile, luma: Float, cgImageForCLIP: CGImage?) = try autoreleasepool {
            guard let cgImage = renderToSRGBCGImage(poster.image) else {
                throw LuttyError.message("Could not decode reference image \(standardized.itemName).")
            }
            let cull = try CullAnalyzer.analyzeImage(cgImage)
            guard let fpData = cull.featurePrintData,
                  let fpVec = CullGrouper.decodeFeaturePrintVector(fpData),
                  !fpVec.isEmpty else {
                throw LuttyError.message("Could not compute Vision feature print for reference image \(standardized.itemName).")
            }
            let visual = extractVisualProfile(from: cgImage)
            return (fpVec, visual, cull.meanLuminance, semanticModel != nil ? cgImage : nil)
        }

        var clipEmbedding: [Float]?
        if let semanticModel, let cgImage = extracted.cgImageForCLIP {
            clipEmbedding = try? await semanticModel.embed(image: cgImage)
        }

        return FrameRankReferenceProfile(
            featurePrint: extracted.fp,
            clipEmbedding: clipEmbedding,
            visual: extracted.visual,
            meanLuminance: extracted.luma
        )
    }

    /// Expands direct still URLs and directories into a bounded, deterministically sorted list of still files.
    package static func expandFavouriteURLs(_ inputs: [URL], maxCount: Int = maxFavouriteStills) -> [URL] {
        let manager = FileManager.default
        var collected: [URL] = []
        var seen: Set<URL> = []

        func appendIfStill(_ url: URL) {
            let canonical = url.mediaFile.resolvingSymlinksInPath().standardizedFileURL
            guard GradeEngine.isStill(canonical),
                  manager.isReadableFile(atPath: canonical.path),
                  seen.insert(canonical).inserted else {
                return
            }
            collected.append(canonical)
        }

        for rawURL in inputs {
            let standardized = rawURL.mediaFile.standardizedFileURL
            var isDir: ObjCBool = false
            guard manager.fileExists(atPath: standardized.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let children = (try? manager.contentsOfDirectory(
                    at: standardized,
                    includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
                    options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
                )) ?? []
                for child in children.sorted(by: { $0.path < $1.path }) {
                    appendIfStill(child)
                }
            } else {
                appendIfStill(standardized)
            }
        }

        if collected.count > maxCount {
            return Array(collected.prefix(maxCount))
        }
        return collected
    }

    /// Builds a `FrameRankPersonalProfile` from up to `maxFavouriteStills` favourite stills.
    package static func loadPersonalProfile(
        from inputs: [URL],
        semanticModel: SemanticModel?
    ) async throws -> FrameRankPersonalProfile {
        try Task.checkCancellation()
        let stillURLs = expandFavouriteURLs(inputs)
        guard !stillURLs.isEmpty else {
            throw LuttyError.message("No readable favourite still images were found.")
        }

        var featurePrints: [[Float]] = []
        featurePrints.reserveCapacity(stillURLs.count)
        var clipEmbeddings: [[Float]] = []

        var lumaSum: Double = 0
        var drSum: Double = 0
        var colorSum: Double = 0
        var faceFrames = 0
        var faceHeightSum: Double = 0
        var validCount = 0

        for url in stillURLs {
            try Task.checkCancellation()
            guard let poster = try? await PreviewMedia.poster(from: url, longEdge: analysisLongEdge) else {
                continue
            }
            try Task.checkCancellation()

            let item: (fp: [Float], cull: CullAnalysis, visual: FrameRankVisualProfile, cgImageForCLIP: CGImage?)? = autoreleasepool {
                guard let cgImage = renderToSRGBCGImage(poster.image),
                      let cull = try? CullAnalyzer.analyzeImage(cgImage),
                      !cull.analysisFailed,
                      let fpData = cull.featurePrintData,
                      let fpVec = CullGrouper.decodeFeaturePrintVector(fpData),
                      !fpVec.isEmpty else {
                    return nil
                }
                let visual = extractVisualProfile(from: cgImage)
                return (fpVec, cull, visual, semanticModel != nil ? cgImage : nil)
            }

            guard let item else { continue }
            featurePrints.append(item.fp)
            lumaSum += Double(item.cull.meanLuminance)
            drSum += Double(item.visual.dynamicRange)
            colorSum += Double(item.visual.colorfulness)

            if let primaryFace = CullScoring.primaryFaces(in: item.cull.faces).first,
               primaryFace.boundingBox.height >= CullScoring.primaryFaceMinHeightForBlur {
                faceFrames += 1
                faceHeightSum += Double(primaryFace.boundingBox.height)
            }
            validCount += 1

            if let semanticModel, let cgImage = item.cgImageForCLIP {
                if let vec = try? await semanticModel.embed(image: cgImage) {
                    clipEmbeddings.append(vec)
                }
            }
        }

        guard validCount > 0, !featurePrints.isEmpty else {
            throw LuttyError.message("Could not analyse any favourite still images for personal ranking.")
        }

        let centroid = meanVector(of: featurePrints)
        let invCount = 1.0 / Double(validCount)
        let facePref = Float(Double(faceFrames) * invCount)
        let typicalFaceHeight = faceFrames > 0 ? Float(faceHeightSum / Double(faceFrames)) : 0.25

        return FrameRankPersonalProfile(
            featurePrints: featurePrints,
            centroidFeaturePrint: centroid,
            clipEmbeddings: clipEmbeddings,
            meanLuminance: Float(lumaSum * invCount),
            meanDynamicRange: Float(drSum * invCount),
            meanColorfulness: Float(colorSum * invCount),
            facePreference: facePref,
            typicalFaceHeight: typicalFaceHeight,
            favouriteCount: validCount
        )
    }

    // MARK: - Container-Agnostic Shot & Transition Detection

    /// Detects shot boundaries, flash excursions, and per-frame transition penalties directly from
    /// time-sorted `FrameRankSample`s (works identically for MP4, MOV, and prepared MKV).
    package static func detectShotsAndTransitions(
        samples: [FrameRankSample],
        featureVectors: [[Float]?]
    ) -> FrameRankShotAnalysis {
        let n = samples.count
        guard n > 0 else {
            return FrameRankShotAnalysis(shots: [], shotIDBySample: [], transitionPenalties: [], consecutiveDeltas: [])
        }
        if n == 1 {
            let blankPenalty = samples[0].visual.isNearBlankFrame ? 0.65 : 0.0
            return FrameRankShotAnalysis(
                shots: [FrameRankShotSegment(id: 0, startIndex: 0, endIndex: 0, entryBoundaryScore: 0)],
                shotIDBySample: [0],
                transitionPenalties: [blankPenalty],
                consecutiveDeltas: [0]
            )
        }

        var deltas = [Double](repeating: 0, count: n)
        var spatialScores = [Double](repeating: 0, count: n)
        var blockScores = [Double](repeating: 0, count: n)

        for i in 1..<n {
            let sp = samples[i].visual.spatialDifference(from: samples[i - 1].visual)
            spatialScores[i] = sp.score
            blockScores[i] = sp.blocks

            if let vecA = featureVectors[i - 1], let vecB = featureVectors[i],
               let dist = euclideanDistance(vecA, vecB) {
                let fpNorm = min(1.0, Double(dist) / 0.85)
                deltas[i] = min(1.0, 0.55 * fpNorm + 0.45 * sp.score)
            } else {
                deltas[i] = sp.score
            }
        }

        // Flash / brief excursion bridging (1–2 frames jumping away and returning within 0.35s).
        var flashBridged = [Bool](repeating: false, count: n)
        for i in 1..<(n - 1) {
            guard deltas[i] >= 0.24 else { continue }
            for exitIdx in (i + 1)...min(n - 1, i + 2) {
                guard samples[exitIdx].time - samples[i - 1].time <= 0.40,
                      deltas[exitIdx] >= 0.24 else { continue }
                let bridge = pairVisualDelta(
                    lhsSample: samples[i - 1], lhsVec: featureVectors[i - 1],
                    rhsSample: samples[exitIdx], rhsVec: featureVectors[exitIdx]
                )
                let minJump = min(deltas[i], deltas[exitIdx])
                if bridge <= 0.45 * minJump {
                    for k in i..<exitIdx {
                        flashBridged[k] = true
                    }
                    break
                }
            }
        }

        // Adaptive median + MAD cut detection with an absolute floor for sparse scans / short clips.
        let totalSpan = max(0, samples[n - 1].time - samples[0].time)
        let avgStep = totalSpan / Double(max(1, n - 1))
        let minShotGap = avgStep >= 0.5 ? 0.0 : min(0.45, totalSpan / max(2.0, Double(n) * 0.4))

        var rawCuts: [(index: Int, score: Double)] = []
        let radius = 12
        for i in 1..<n where !flashBridged[i] && !flashBridged[i - 1] {
            let d = deltas[i]
            let lo = max(1, i - radius)
            let hi = min(n - 1, i + radius)
            var neighbours: [Double] = []
            neighbours.reserveCapacity(hi - lo + 1)
            for j in lo...hi where j != i && !flashBridged[j] {
                neighbours.append(deltas[j])
            }
            let baseline = median(neighbours)
            let mad = median(neighbours.map { abs($0 - baseline) })
            let adaptivePeak = d >= 0.26 && (d - baseline >= max(0.10, 3.0 * 1.4826 * mad))
            let strongCut = d >= 0.40 || (spatialScores[i] >= 0.34 && blockScores[i] >= 0.22)

            guard adaptivePeak || strongCut else { continue }

            if let last = rawCuts.last,
               minShotGap > 0,
               samples[i].time - samples[last.index].time < minShotGap {
                if d > last.score {
                    rawCuts[rawCuts.count - 1] = (i, d)
                }
            } else {
                rawCuts.append((i, d))
            }
        }

        // Build contiguous shot segments.
        var shots: [FrameRankShotSegment] = []
        shots.reserveCapacity(rawCuts.count + 1)
        var shotIDBySample = [Int](repeating: 0, count: n)

        var segmentStart = 0
        var entryScore = 0.0
        for cut in rawCuts {
            let shotID = shots.count
            let endIdx = max(segmentStart, cut.index - 1)
            shots.append(FrameRankShotSegment(
                id: shotID,
                startIndex: segmentStart,
                endIndex: endIdx,
                entryBoundaryScore: entryScore
            ))
            for idx in segmentStart...endIdx {
                shotIDBySample[idx] = shotID
            }
            segmentStart = cut.index
            entryScore = cut.score
        }
        let finalShotID = shots.count
        shots.append(FrameRankShotSegment(
            id: finalShotID,
            startIndex: segmentStart,
            endIndex: n - 1,
            entryBoundaryScore: entryScore
        ))
        for idx in segmentStart..<n {
            shotIDBySample[idx] = finalShotID
        }

        // Compute per-sample transition penalties (blank/fade, flash, mid-dissolve instability, cut edge).
        let globalMedianDelta = median(Array(deltas.dropFirst()))
        var penalties = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var penalty = 0.0
            let sample = samples[i]
            if sample.visual.isNearBlankFrame || sample.cull.meanLuminance < 0.04 || sample.cull.meanLuminance > 0.96 {
                penalty += 0.65
            }
            if flashBridged[i] {
                penalty += 0.80
            }
            if i > 0, i < n - 1 {
                let left = deltas[i]
                let right = deltas[i + 1]
                let bothMoving = min(left, right)
                // Only penalize mid-dissolve / whip-pan when within the same shot or surrounded by motion.
                if bothMoving > max(0.18, globalMedianDelta * 1.8) && shotIDBySample[i - 1] == shotIDBySample[i + 1] {
                    penalty += min(0.50, bothMoving)
                }
            }
            let shot = shots[shotIDBySample[i]]
            if shot.count >= 3 {
                let isLeadingCutEdge = (i == shot.startIndex && shot.id > 0)
                let isTrailingCutEdge = (i == shot.endIndex && shot.id < shots.count - 1)
                if isLeadingCutEdge || isTrailingCutEdge {
                    penalty += 0.14
                }
            }
            penalties[i] = min(1.0, max(0.0, penalty))
        }

        return FrameRankShotAnalysis(
            shots: shots,
            shotIDBySample: shotIDBySample,
            transitionPenalties: penalties,
            consecutiveDeltas: deltas
        )
    }

    // MARK: - Vector & Image Helpers

    package static func pairVisualDelta(
        lhsSample: FrameRankSample,
        lhsVec: [Float]?,
        rhsSample: FrameRankSample,
        rhsVec: [Float]?
    ) -> Double {
        let sp = lhsSample.visual.spatialDifference(from: rhsSample.visual).score
        if let a = lhsVec, let b = rhsVec, let dist = euclideanDistance(a, b) {
            let fpNorm = min(1.0, Double(dist) / 0.85)
            return min(1.0, 0.55 * fpNorm + 0.45 * sp)
        }
        return sp
    }

    package static func euclideanDistance(_ lhs: [Float], _ rhs: [Float]) -> Float? {
        let count = lhs.count
        guard count > 0, count == rhs.count else { return nil }
        var distSq: Float = 0
        lhs.withUnsafeBufferPointer { bufA in
            rhs.withUnsafeBufferPointer { bufB in
                guard let baseA = bufA.baseAddress, let baseB = bufB.baseAddress else {
                    distSq = .nan
                    return
                }
                vDSP_distancesq(baseA, 1, baseB, 1, &distSq, vDSP_Length(count))
            }
        }
        guard distSq.isFinite else { return nil }
        return distSq > 0 ? sqrt(distSq) : 0
    }

    package static func meanVector(of vectors: [[Float]]) -> [Float]? {
        guard let first = vectors.first, !first.isEmpty else { return nil }
        let dim = first.count
        var sums = [Double](repeating: 0, count: dim)
        var valid = 0
        for vec in vectors {
            guard vec.count == dim, vec.allSatisfy(\.isFinite) else { continue }
            for i in 0..<dim {
                sums[i] += Double(vec[i])
            }
            valid += 1
        }
        guard valid > 0 else { return nil }
        let inv = 1.0 / Double(valid)
        return sums.map { Float($0 * inv) }
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return 0.5 * (sorted[mid - 1] + sorted[mid])
        }
        return sorted[mid]
    }

    package static func renderToSRGBCGImage(_ ciImage: CIImage) -> CGImage? {
        let extent = ciImage.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let aligned = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let bounds = CGRect(origin: .zero, size: extent.size)
        return SharedCIContexts.sRGBNoCache.createCGImage(
            aligned,
            from: bounds,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
    }
}
