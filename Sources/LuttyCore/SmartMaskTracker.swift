import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Vision

/// Tracking span requested by the user or CLI (`segment` = current shot/timeline segment; `clip` = whole clip).
public enum MaskTrackScope: String, Codable, CaseIterable, Sendable {
    case segment
    case clip
}

/// Summary returned when `SmartMaskTracker` finishes tracking a video smart mask.
public struct MaskTrackResult: Sendable {
    public let handle: MaskTrackHandle
    public let modelID: String
    public let framesTracked: Int
    public let cutsDetected: [Double]
    public let coverage: [MaskTrackRange]
    public let cacheBytes: Int64
    public let elapsedMilliseconds: Int
    public let trackedSegmentIDs: [UUID]

    public init(
        handle: MaskTrackHandle,
        modelID: String,
        framesTracked: Int,
        cutsDetected: [Double],
        coverage: [MaskTrackRange],
        cacheBytes: Int64,
        elapsedMilliseconds: Int,
        trackedSegmentIDs: [UUID]
    ) {
        self.handle = handle
        self.modelID = modelID
        self.framesTracked = framesTracked
        self.cutsDetected = cutsDetected
        self.coverage = coverage
        self.cacheBytes = cacheBytes
        self.elapsedMilliseconds = elapsedMilliseconds
        self.trackedSegmentIDs = trackedSegmentIDs
    }
}

/// Visual cut detector combining downsampled 64×36 RGB histogram L1 distance (> 0.45) and
/// mean absolute luminance jump (> 0.25) so un-split clips with camera cuts stop cleanly.
public enum MaskCutDetector {
    public static let sampleWidth = 64
    public static let sampleHeight = 36
    public static let binsPerChannel = 16
    public static let histogramL1Threshold: Double = 0.45
    public static let lumaJumpThreshold: Double = 0.25

    public struct Signature: Equatable, Sendable {
        /// Normalized 16-bin histograms for R, G, B (48 bins total; each channel sums to 1.0).
        public let histogram: [Float]
        /// Mean Rec.709 luminance in `[0, 1]`.
        public let meanLuma: Double

        public init(histogram: [Float], meanLuma: Double) {
            self.histogram = histogram
            self.meanLuma = meanLuma
        }
    }

    public static func signature(for image: CGImage) -> Signature? {
        let width = sampleWidth
        let height = sampleHeight
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let ok = rgba.withUnsafeMutableBytes { dst -> Bool in
            guard let ctx = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        return signature(rgba: rgba, pixelCount: width * height)
    }

    public static func signature(rgba: [UInt8], pixelCount: Int) -> Signature {
        guard pixelCount > 0, rgba.count >= pixelCount * 4 else {
            return Signature(histogram: [Float](repeating: 0, count: binsPerChannel * 3), meanLuma: 0)
        }
        var hist = [Float](repeating: 0, count: binsPerChannel * 3)
        var lumaSum: Double = 0
        let invPixels = Float(1.0 / Double(pixelCount))
        for i in 0..<pixelCount {
            let off = i * 4
            let r = rgba[off]
            let g = rgba[off + 1]
            let b = rgba[off + 2]
            hist[Int(r >> 4)] += invPixels
            hist[binsPerChannel + Int(g >> 4)] += invPixels
            hist[2 * binsPerChannel + Int(b >> 4)] += invPixels
            lumaSum += (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
        }
        return Signature(histogram: hist, meanLuma: lumaSum / Double(pixelCount))
    }

    /// Returns normalized RGB histogram L1 distance in `[0, 1]` and absolute mean luminance jump in `[0, 1]`.
    public static func difference(_ lhs: Signature, _ rhs: Signature) -> (histogramL1: Double, lumaJump: Double) {
        let count = min(lhs.histogram.count, rhs.histogram.count)
        var l1: Double = 0
        for i in 0..<count {
            l1 += abs(Double(lhs.histogram[i]) - Double(rhs.histogram[i]))
        }
        // Each channel's L1 distance is in [0, 2]; dividing by (2 * 3) normalizes across RGB to [0, 1].
        return (l1 / 6.0, abs(lhs.meanLuma - rhs.meanLuma))
    }

    public static func isCut(_ lhs: Signature, _ rhs: Signature) -> Bool {
        let diff = difference(lhs, rhs)
        return diff.histogramL1 > histogramL1Threshold && diff.lumaJump > lumaJumpThreshold
    }
}

/// Dense optical-flow helpers using Apple Vision `VNGenerateOpticalFlowRequest` (Rev 2)
/// for temporal EMA smoothing (`Subject`/`Person`) and bidirectional point/box/mask propagation (`Click`).
package enum MaskOpticalFlow {
    package struct FlowField: Sendable {
        package let width: Int
        package let height: Int
        /// Interleaved `(dx, dy)` displacement in flow-grid pixel units (top-left origin):
        /// for `computeFlow(from: source, to: target)`, indexed in `source`'s grid and pointing toward `target`.
        package let vectors: [Float]

        package init(width: Int, height: Int, vectors: [Float]) {
            self.width = width
            self.height = height
            self.vectors = vectors
        }

        package func sample(x: Float, y: Float) -> (dx: Float, dy: Float) {
            let cx = min(Float(width - 1), max(0, x))
            let cy = min(Float(height - 1), max(0, y))
            let x0 = Int(floor(cx))
            let y0 = Int(floor(cy))
            let x1 = min(width - 1, x0 + 1)
            let y1 = min(height - 1, y0 + 1)
            let fx = cx - Float(x0)
            let fy = cy - Float(y0)

            func at(_ px: Int, _ py: Int) -> (Float, Float) {
                let idx = (py * width + px) * 2
                return (vectors[idx], vectors[idx + 1])
            }
            let (a00, b00) = at(x0, y0)
            let (a10, b10) = at(x1, y0)
            let (a01, b01) = at(x0, y1)
            let (a11, b11) = at(x1, y1)

            let dx = (a00 * (1 - fx) + a10 * fx) * (1 - fy) + (a01 * (1 - fx) + a11 * fx) * fy
            let dy = (b00 * (1 - fx) + b10 * fx) * (1 - fy) + (b01 * (1 - fx) + b11 * fx) * fy
            return (dx.isFinite ? dx : 0, dy.isFinite ? dy : 0)
        }

        /// Samples displacement at pixel `(x, y)` in an `imageWidth × imageHeight` frame,
        /// returning `(dx, dy)` scaled to `imageWidth × imageHeight` pixel units (top-left origin).
        package func sampleDisplacement(
            atPixelX x: Float,
            y: Float,
            imageWidth: Int,
            imageHeight: Int
        ) -> (dx: Float, dy: Float) {
            let fw = Float(max(1, width))
            let fh = Float(max(1, height))
            let iw = Float(max(1, imageWidth))
            let ih = Float(max(1, imageHeight))
            let gx = (x + 0.5) * (fw / iw) - 0.5
            let gy = (y + 0.5) * (fh / ih) - 0.5
            let (dx, dy) = sample(x: gx, y: gy)
            return (dx * (iw / fw), dy * (ih / fh))
        }
    }

    /// Computes optical flow from `source` -> `target` via Vision Rev 2 (`keepNetworkOutput = true` so
    /// vectors remain in exact flow-grid pixel units without Rev 2's non-linear post-rescaling distortion).
    package static func computeFlow(from source: CGImage, to target: CGImage) -> FlowField? {
        let request = VNGenerateOpticalFlowRequest(targetedCGImage: target, orientation: .up, options: [:])
        request.revision = VNGenerateOpticalFlowRequestRevision2
        request.computationAccuracy = .medium
        request.keepNetworkOutput = true
        let handler = VNImageRequestHandler(cgImage: source, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first as? VNPixelBufferObservation else { return nil }
        let pb = observation.pixelBuffer
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let format = CVPixelBufferGetPixelFormatType(pb)
        guard w > 0, h > 0, let base = CVPixelBufferGetBaseAddress(pb) else { return nil }

        var vectors = [Float](repeating: 0, count: w * h * 2)
        switch format {
        case kCVPixelFormatType_TwoComponent16Half:
            for y in 0..<h {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float16.self)
                let dstRow = y * w * 2
                for x in 0..<(w * 2) {
                    let v = Float(row[x])
                    vectors[dstRow + x] = v.isFinite ? v : 0
                }
            }
        case kCVPixelFormatType_TwoComponent32Float:
            for y in 0..<h {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float.self)
                let dstRow = y * w * 2
                for x in 0..<(w * 2) {
                    let v = row[x]
                    vectors[dstRow + x] = v.isFinite ? v : 0
                }
            }
        default:
            return nil
        }
        return FlowField(width: w, height: h, vectors: vectors)
    }

    /// Backward-warps `previousPixels` (`width × height`) into the current frame's pixel grid using
    /// `backwardFlow` (`curr -> prev`, indexed in `curr`'s coordinates), sampling `(x + bdx, y + bdy)`.
    /// When `forwardFlow` (`prev -> curr`) is provided, rejects disoccluded pixels where
    /// `|bwd(x, y) + fwd(sx, sy)|` exceeds consistency tolerance so moving objects leave no ghost trails.
    package static func warpMask(
        _ previousPixels: [UInt8],
        width: Int,
        height: Int,
        backwardFlow: FlowField,
        forwardFlow: FlowField? = nil
    ) -> [UInt8] {
        var warped = [UInt8](repeating: 0, count: width * height)
        let disocclusionLimit = max(2.0, 0.02 * Float(min(width, height)))

        for y in 0..<height {
            let dstRow = y * width
            for x in 0..<width {
                let (bdx, bdy) = backwardFlow.sampleDisplacement(
                    atPixelX: Float(x), y: Float(y), imageWidth: width, imageHeight: height
                )
                let sx = Float(x) + bdx
                let sy = Float(y) + bdy
                if sx < 0 || sy < 0 || sx > Float(width - 1) || sy > Float(height - 1) {
                    warped[dstRow + x] = 0
                    continue
                }
                if let forwardFlow {
                    let (fdx, fdy) = forwardFlow.sampleDisplacement(
                        atPixelX: sx, y: sy, imageWidth: width, imageHeight: height
                    )
                    if hypot(bdx + fdx, bdy + fdy) > disocclusionLimit {
                        warped[dstRow + x] = 0
                        continue
                    }
                }
                let x0 = Int(floor(sx))
                let y0 = Int(floor(sy))
                let x1 = min(width - 1, x0 + 1)
                let y1 = min(height - 1, y0 + 1)
                let wx = sx - Float(x0)
                let wy = sy - Float(y0)
                let v00 = Float(previousPixels[y0 * width + x0])
                let v10 = Float(previousPixels[y0 * width + x1])
                let v01 = Float(previousPixels[y1 * width + x0])
                let v11 = Float(previousPixels[y1 * width + x1])
                let val = (v00 * (1 - wx) + v10 * wx) * (1 - wy) + (v01 * (1 - wx) + v11 * wx) * wy
                warped[dstRow + x] = UInt8(min(255, max(0, Int(val.rounded()))))
            }
        }
        return warped
    }

    /// Blends 25% of backward-warped previous mask with 75% of current Vision mask on low-motion pixels
    /// (gated by `backwardFlow` `curr -> prev` in current frame coordinates) to suppress edge chatter without ghosting.
    package static func temporalEMA(
        current: [UInt8],
        previous: [UInt8],
        backwardFlow: FlowField,
        width: Int,
        height: Int
    ) -> [UInt8] {
        let warpedPrev = warpMask(previous, width: width, height: height, backwardFlow: backwardFlow)
        let motionThreshold = max(2.0, 0.015 * Float(min(width, height)))

        var blended = current
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let (bdx, bdy) = backwardFlow.sampleDisplacement(
                    atPixelX: Float(x), y: Float(y), imageWidth: width, imageHeight: height
                )
                if hypot(bdx, bdy) <= motionThreshold {
                    let idx = row + x
                    let value = 0.75 * Float(current[idx]) + 0.25 * Float(warpedPrev[idx])
                    blended[idx] = UInt8(min(255, max(0, Int(value.rounded()))))
                }
            }
        }
        return blended
    }

    /// Samples up to 5 interior positive points, up to 4 exterior negative points, and a tight bounding box
    /// from an L8 mask in normalized `[0, 1]^2` top-left coordinates.
    package static func samplePrompts(from pixels: [UInt8], width: Int, height: Int) -> (prompts: [SmartMaskPrompt], box: CGRect)? {
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        var fgPoints: [(x: Int, y: Int)] = []

        let step = max(1, min(width, height) / 32)
        for y in stride(from: 0, to: height, by: step) {
            let row = y * width
            for x in stride(from: 0, to: width, by: step) {
                if pixels[row + x] >= 180 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    fgPoints.append((x, y))
                }
            }
        }
        guard !fgPoints.isEmpty, maxX > minX, maxY > minY else { return nil }

        let posCount = min(5, fgPoints.count)
        var prompts: [SmartMaskPrompt] = []
        let stridePos = max(1, fgPoints.count / posCount)
        for i in 0..<posCount {
            let pt = fgPoints[min(fgPoints.count - 1, i * stridePos + stridePos / 2)]
            prompts.append(SmartMaskPrompt(kind: .point(
                x: (Double(pt.x) + 0.5) / Double(width),
                y: (Double(pt.y) + 0.5) / Double(height),
                positive: true
            )))
        }

        let padX = max(2, (maxX - minX) / 8)
        let padY = max(2, (maxY - minY) / 8)
        let candidates: [(Int, Int)] = [
            (max(0, minX - padX), max(0, minY - padY)),
            (min(width - 1, maxX + padX), max(0, minY - padY)),
            (max(0, minX - padX), min(height - 1, maxY + padY)),
            (min(width - 1, maxX + padX), min(height - 1, maxY + padY)),
        ]
        var negAdded = 0
        for (cx, cy) in candidates where pixels[cy * width + cx] <= 30 {
            prompts.append(SmartMaskPrompt(kind: .point(
                x: (Double(cx) + 0.5) / Double(width),
                y: (Double(cy) + 0.5) / Double(height),
                positive: false
            )))
            negAdded += 1
            if negAdded == 4 { break }
        }

        let box = CGRect(
            x: Double(minX) / Double(width),
            y: Double(minY) / Double(height),
            width: max(1.0 / Double(width), Double(maxX - minX + 1) / Double(width)),
            height: max(1.0 / Double(height), Double(maxY - minY + 1) / Double(height))
        )
        prompts.append(SmartMaskPrompt(kind: .box(
            x: box.minX, y: box.minY,
            width: min(1.0 - box.minX, box.width),
            height: min(1.0 - box.minY, box.height)
        )))
        return (prompts, box)
    }

    /// Warps sampled prompts forward from frame A to frame B using `forward` (`A -> B`, indexed in A)
    /// and optional `backward` (`B -> A`, indexed in B) forward-backward consistency check.
    /// Returns `(warpedPrompts, survivalFraction)`.
    package static func warpPrompts(
        _ prompts: [SmartMaskPrompt],
        forward: FlowField,
        backward: FlowField?,
        width: Int,
        height: Int
    ) -> (prompts: [SmartMaskPrompt], survivalFraction: Double) {
        let consistencyLimit = max(3.0, 0.02 * Float(min(width, height)))

        func warpPoint(_ nx: Double, _ ny: Double) -> (x: Double, y: Double)? {
            let px = Float(nx * Double(width)) - 0.5
            let py = Float(ny * Double(height)) - 0.5
            let (dx, dy) = forward.sampleDisplacement(atPixelX: px, y: py, imageWidth: width, imageHeight: height)
            let nxPx = px + dx
            let nyPx = py + dy
            guard nxPx >= -0.5, nyPx >= -0.5, nxPx < Float(width), nyPx < Float(height) else { return nil }
            if let backward {
                let (bdx, bdy) = backward.sampleDisplacement(atPixelX: nxPx, y: nyPx, imageWidth: width, imageHeight: height)
                if hypot(dx + bdx, dy + bdy) > consistencyLimit { return nil }
            }
            return (
                min(1.0, max(0.0, Double(nxPx + 0.5) / Double(width))),
                min(1.0, max(0.0, Double(nyPx + 0.5) / Double(height)))
            )
        }

        var totalPoints = 0
        var survivedPoints = 0
        var warped: [SmartMaskPrompt] = []

        for prompt in prompts {
            switch prompt.kind {
            case let .point(x, y, positive):
                totalPoints += 1
                if let moved = warpPoint(x, y) {
                    survivedPoints += 1
                    warped.append(SmartMaskPrompt(kind: .point(x: moved.x, y: moved.y, positive: positive)))
                }
            case let .box(x, y, w, h):
                totalPoints += 2
                let tl = warpPoint(x, y)
                let br = warpPoint(min(1, x + w), min(1, y + h))
                if tl != nil { survivedPoints += 1 }
                if br != nil { survivedPoints += 1 }
                if let tl, let br {
                    let minX = min(tl.x, br.x)
                    let minY = min(tl.y, br.y)
                    let maxX = max(tl.x, br.x)
                    let maxY = max(tl.y, br.y)
                    let bw = maxX - minX
                    let bh = maxY - minY
                    if bw > 1e-3 && bh > 1e-3 {
                        warped.append(SmartMaskPrompt(kind: .box(x: minX, y: minY, width: bw, height: bh)))
                    }
                }
            }
        }
        let fraction = totalPoints > 0 ? Double(survivedPoints) / Double(totalPoints) : 0
        return (warped, fraction)
    }

    /// Binary mask IoU at threshold 128 (`[0, 1]`).
    package static func maskIoU(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        var inter = 0
        var union = 0
        for i in 0..<count {
            let fa = a[i] >= 128
            let fb = b[i] >= 128
            if fa && fb { inter += 1 }
            if fa || fb { union += 1 }
        }
        guard union > 0 else { return 1.0 }
        return Double(inter) / Double(union)
    }
}

/// Off-actor cancellable video mask tracker orchestrated through `AnalysisScheduler`
/// and persisted as chunked LZ4 `.lmask` packs via `MaskTrackStore` (`AnalysisArtifactStore`).
public enum SmartMaskTracker {
    package static let trackSchemaVersion = 2
    private static let samKeyframeInterval = 3
    private static let samIoURepromptThreshold = 0.88
    private static let minPointSurvivalFraction = 0.20
    package static let backwardChunkFrames = 48

    /// Source-space cache key decoupled from timeline splits/trims and tracking scope so
    /// splitting or trimming a clip never invalidates tracked source-space `.lmask` frames
    /// and multi-segment re-tracking merges seamlessly into one pack.
    package struct TrackCacheParameters: Encodable, Sendable {
        let kind: String
        let instances: [Int]?
        let prompts: [SmartMaskPrompt.Canonical]
        let objectTrack: String?
        let input: String
        let analysisLongEdge: Int
    }

    package struct DecodedVideoFrame: Sendable {
        package let pts: CMTime
        package let image: CGImage
    }

    /// Looks up a previously tracked `.lmask` pack from `AnalysisArtifactStore` without running inference.
    package static func cachedTrack(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        scope: MaskTrackScope = .clip,
        anchorSourceTime: Double? = nil,
        cache: AnalysisCache? = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live
    ) async -> MaskTrackHandle? {
        guard GradeEngine.isVideo(source), config.kind.isSupported,
              !config.kind.isCameraAuxiliary,
              let key = try? await buildTrackCacheKey(
                  config: config, source: source, grade: grade, scope: scope,
                  anchorSourceTime: anchorSourceTime, visionProvider: visionProvider, samProvider: samProvider
              ) else {
            return nil
        }
        return try? MaskTrackStore.open(for: key.cacheKey, cache: cache)
    }

    /// Looks up any cached track for `config` in source space.
    package static func anyCachedTrack(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        cache: AnalysisCache? = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live
    ) async -> MaskTrackHandle? {
        await cachedTrack(
            config: config, source: source, grade: grade, scope: .clip,
            anchorSourceTime: config.sourceTime, cache: cache,
            visionProvider: visionProvider, samProvider: samProvider
        )
    }

    /// Tracks a video smart mask across `scope` (`.segment` or `.clip`), streaming frames with bounded RAM,
    /// LZ4-compressing each finished mask frame immediately, merging with any existing `.lmask` pack on disk,
    /// and reporting progress both through `AnalysisScheduler` and directly via `onProgress`.
    package static func track(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        scope: MaskTrackScope = .segment,
        anchorSourceTime: Double? = nil,
        priority: AnalysisPriority = .interactive,
        cache: AnalysisCache? = .shared,
        scheduler: AnalysisScheduler = .shared,
        visionProvider: any SmartMatteProvider = VisionMatteProvider(),
        samProvider: SAM2MatteProvider = .live,
        forceRetrack: Bool = false,
        onProgress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> MaskTrackResult {
        try Task.checkCancellation()
        guard GradeEngine.isVideo(source) else {
            throw LuttyError.message("Mask tracking requires a video clip.")
        }
        guard config.kind.isSupported, !config.kind.isCameraAuxiliary else {
            throw LuttyError.message("Mask kind '\(config.kind.rawValue)' does not support video tracking.")
        }
        if config.kind == .click && config.prompts.isEmpty {
            throw LuttyError.message("Click mask tracking requires at least one point or box prompt.")
        }

        let startClock = ContinuousClock.now
        let prepared = try await buildTrackCacheKey(
            config: config, source: source, grade: grade, scope: scope,
            anchorSourceTime: anchorSourceTime, visionProvider: visionProvider, samProvider: samProvider
        )

        let existingTrack = try? MaskTrackStore.open(for: prepared.cacheKey, cache: cache)
        // Return cached pack immediately only when it already covers the full requested span and we aren't forcing a re-track.
        if !forceRetrack,
           let existingTrack,
           existingTrack.covers(rangeStart: prepared.rangeStart, rangeEnd: prepared.rangeEnd) {
            let coveredIDs = coveredSegmentIDs(in: prepared.clipSegments, track: existingTrack)
            return MaskTrackResult(
                handle: existingTrack,
                modelID: prepared.modelID,
                framesTracked: existingTrack.frameCount,
                cutsDetected: existingTrack.cutsDetected,
                coverage: existingTrack.coverageRanges,
                cacheBytes: existingTrack.byteSize,
                elapsedMilliseconds: elapsedMilliseconds(since: startClock),
                trackedSegmentIDs: coveredIDs
            )
        }

        let request = AnalysisJobRequest(
            cacheKey: prepared.cacheKey,
            title: "Track \(config.kind.title) Mask",
            featureID: prepared.cacheKey.featureID,
            sourceURL: source,
            modelID: config.kind == .click ? CoreMLSAM2Backend.manifestModelID : nil,
            weightClass: config.kind == .click ? .heavy : .light,
            priority: priority
        )

        let handle = try await scheduler.submit(request) { context in
            let report: @Sendable (AnalysisProgress) -> Void = { progress in
                context.reportProgress(progress)
                onProgress?(progress)
            }
            try await context.checkpoint()
            report(AnalysisProgress(fraction: 0.0, stage: "Preparing video stream", detail: source.lastPathComponent))

            let streamSource = try await VideoStreamSource.open(source: source, input: prepared.input)

            let tracked: StreamTrackOutput
            if config.kind == .click {
                tracked = try await trackClickStreaming(
                    stream: streamSource,
                    rangeStart: prepared.rangeStart,
                    rangeEnd: prepared.rangeEnd,
                    anchorSeconds: prepared.anchorSeconds,
                    prompts: config.prompts,
                    explicitCuts: prepared.explicitCutTimes,
                    samProvider: samProvider,
                    sourceKeyPrefix: prepared.cacheKey.digest,
                    context: context,
                    report: report
                )
            } else {
                tracked = try await trackSemanticStreaming(
                    stream: streamSource,
                    rangeStart: prepared.rangeStart,
                    rangeEnd: prepared.rangeEnd,
                    anchorSeconds: prepared.anchorSeconds,
                    kind: config.kind,
                    instances: config.identity.instances,
                    explicitCuts: prepared.explicitCutTimes,
                    scope: scope,
                    visionProvider: visionProvider,
                    context: context,
                    report: report
                )
            }

            guard !tracked.frames.isEmpty, tracked.width > 0, tracked.height > 0 else {
                throw LuttyError.message("No video frames found in the requested tracking range.")
            }

            // Merge with existing non-overlapping frames from `existingTrack` so re-tracking one segment
            // preserves previously tracked segments across the clip.
            let merged = mergeWithExisting(
                newOutput: tracked,
                existing: existingTrack,
                nominalFrameDuration: streamSource.nominalFrameDuration
            )

            try await context.checkpoint()
            report(AnalysisProgress(fraction: 0.98, stage: "Saving mask pack"))
            let saved = try MaskTrackStore.saveCompressed(
                width: tracked.width,
                height: tracked.height,
                frames: merged.frames,
                cuts: merged.cuts,
                coverage: merged.ranges,
                for: prepared.cacheKey,
                cache: cache
            )
            report(AnalysisProgress(fraction: 1.0, stage: "Tracked \(saved.frameCount) frames"))
            return saved
        }

        let coveredIDs = coveredSegmentIDs(in: prepared.clipSegments, track: handle)
        return MaskTrackResult(
            handle: handle,
            modelID: prepared.modelID,
            framesTracked: handle.frameCount,
            cutsDetected: handle.cutsDetected,
            coverage: handle.coverageRanges,
            cacheBytes: handle.byteSize,
            elapsedMilliseconds: elapsedMilliseconds(since: startClock),
            trackedSegmentIDs: coveredIDs
        )
    }

    // MARK: - Streaming Video Frame Source

    private struct StreamTrackOutput {
        let width: Int
        let height: Int
        let frames: [MaskTrackCompressedFrame]
        let cuts: [Double]
        let ranges: [MaskTrackRange]
    }

    package struct VideoStreamSource {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let geometry: VideoFrameGeometry
        let pixelSettings: [String: NSNumber]
        let input: InputProfile
        let duration: Double
        let nominalFrameDuration: Double
        let nominalFPS: Double

        static func open(source: URL, input: InputProfile) async throws -> VideoStreamSource {
            let preparedVideo = try await MediaFormats.prepareVideoWithWarnings(source)
            let asset = preparedVideo.makeAsset(preciseTiming: true)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw LuttyError.message("Video file has no video track.")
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
            let dur = assetDuration.isNumeric ? max(0, assetDuration.seconds) : 0
            return VideoStreamSource(
                asset: asset,
                track: track,
                geometry: geometry,
                pixelSettings: pixelSettings,
                input: input,
                duration: dur,
                nominalFrameDuration: 1.0 / fps,
                nominalFPS: fps
            )
        }

        /// Streams decoded analysis-resolution frames sequentially across `[startSeconds, endSeconds]`
        /// without buffering the clip in RAM. Returning `false` from `body` stops reading immediately.
        func forEachFrame(
            from startSeconds: Double,
            to endSeconds: Double,
            context: AnalysisJobContext,
            body: (DecodedVideoFrame) async throws -> Bool
        ) async throws {
            let reader = try AVAssetReader(asset: asset)
            let clampedStart = max(0, startSeconds)
            let span = max(0.05, endSeconds - clampedStart + 0.08)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: clampedStart, preferredTimescale: 600_000),
                duration: CMTime(seconds: span, preferredTimescale: 600_000)
            )
            let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: pixelSettings)
            trackOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(trackOutput) else {
                throw LuttyError.message("Could not read video frames for mask tracking.")
            }
            reader.add(trackOutput)
            guard reader.startReading() else {
                throw reader.error ?? LuttyError.message("Could not start reading video frames.")
            }
            defer { reader.cancelReading() }

            let engine = GradeEngine(context: SharedCIContexts.working)
            var reduced = Grade()
            reduced.input = input
            reduced.rendering = .neutral
            reduced.autoMode = .off

            while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
                try await context.checkpoint()
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                guard pts.isNumeric, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
                if pts.seconds > endSeconds + 0.05 { break }
                guard let cg = renderAnalysisFrame(pixelBuffer, engine: engine, reduced: reduced) else { continue }
                let keepGoing = try await body(DecodedVideoFrame(pts: pts, image: cg))
                if !keepGoing { break }
            }
        }

        /// Decodes a bounded chunk of frames in `[startSeconds, endSeconds]` (used for bounded backward passes).
        func decodeChunk(
            from startSeconds: Double,
            to endSeconds: Double,
            maxFrames: Int,
            context: AnalysisJobContext
        ) async throws -> [DecodedVideoFrame] {
            var chunk: [DecodedVideoFrame] = []
            chunk.reserveCapacity(min(maxFrames, 64))
            try await forEachFrame(from: startSeconds, to: endSeconds, context: context) { frame in
                chunk.append(frame)
                return chunk.count < maxFrames
            }
            return chunk
        }

        /// Reads the single frame closest to `targetSeconds` within `[rangeStart, rangeEnd]`.
        func frameNearest(
            to targetSeconds: Double,
            in rangeStart: Double,
            end rangeEnd: Double,
            context: AnalysisJobContext
        ) async throws -> DecodedVideoFrame? {
            let window = max(0.35, 6.0 * nominalFrameDuration)
            let lo = max(rangeStart, targetSeconds - window)
            let hi = min(rangeEnd, targetSeconds + window)
            var best: DecodedVideoFrame?
            var bestDist = Double.infinity
            try await forEachFrame(from: lo, to: hi, context: context) { frame in
                let d = abs(frame.pts.seconds - targetSeconds)
                if d < bestDist {
                    bestDist = d
                    best = frame
                }
                // Once we have passed targetSeconds and distance starts increasing, we can stop immediately.
                return frame.pts.seconds <= targetSeconds + nominalFrameDuration
            }
            if best != nil { return best }
            // Fallback to first frame in [rangeStart, rangeEnd] if window missed due to sparse keyframes.
            try await forEachFrame(from: rangeStart, to: rangeEnd, context: context) { frame in
                let d = abs(frame.pts.seconds - targetSeconds)
                if d < bestDist {
                    bestDist = d
                    best = frame
                }
                return frame.pts.seconds <= targetSeconds + nominalFrameDuration
            }
            return best
        }

        private func renderAnalysisFrame(
            _ pixelBuffer: CVPixelBuffer,
            engine: GradeEngine,
            reduced: Grade
        ) -> CGImage? {
            let raw = geometry.present(pixelBuffer, using: engine, input: input)
            let normalized = reduced.rendersScene
                ? engine.renderScene(raw, with: reduced, auto: nil)
                : engine.normalize(raw, with: reduced)

            let extent = normalized.extent
            let longEdge = max(extent.width, extent.height)
            guard !extent.isInfinite, !extent.isEmpty, longEdge > 0 else { return nil }
            let aligned = extent.origin == .zero
                ? normalized
                : normalized.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            let scale = min(1.0, CGFloat(SmartMaskResolver.analysisLongEdge) / longEdge)
            let w = max(1, Int((extent.width * scale).rounded()))
            let h = max(1, Int((extent.height * scale).rounded()))
            let sized: CIImage
            if scale < 1.0 {
                let scaleY = Double(h) / Double(extent.height)
                let aspect = (Double(w) / Double(extent.width)) / scaleY
                sized = aligned.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                    "inputScale": scaleY,
                    "inputAspectRatio": aspect,
                ]).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            } else {
                sized = aligned.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return SharedCIContexts.working.createCGImage(
                sized,
                from: CGRect(x: 0, y: 0, width: w, height: h),
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
    }

    // MARK: - Streaming Semantic Tracking (Subject / Person)

    private static func trackSemanticStreaming(
        stream: VideoStreamSource,
        rangeStart: Double,
        rangeEnd: Double,
        anchorSeconds: Double,
        kind: SmartMaskKind,
        instances: [Int]?,
        explicitCuts: [Double],
        scope: MaskTrackScope,
        visionProvider: any SmartMatteProvider,
        context: AnalysisJobContext,
        report: @Sendable (AnalysisProgress) -> Void
    ) async throws -> StreamTrackOutput {
        let totalSpan = max(stream.nominalFrameDuration, rangeEnd - rangeStart)
        var detectedCuts: [Double] = []

        if scope == .clip {
            // Single sequential forward stream: holds only `prev` + `curr` in RAM and LZ4-compresses every frame immediately.
            var compressed: [MaskTrackCompressedFrame] = []
            var width = 0
            var height = 0
            var prevPixels: [UInt8]?
            var prevImage: CGImage?
            var prevSig: MaskCutDetector.Signature?
            var prevTime: Double?
            var shotIndex: Int32 = 0

            try await stream.forEachFrame(from: rangeStart, to: rangeEnd, context: context) { frame in
                if width == 0 {
                    width = frame.image.width
                    height = frame.image.height
                }
                let sig = MaskCutDetector.signature(for: frame.image)
                let currTime = frame.pts.seconds
                let isVisualCut = (prevSig != nil && sig != nil && MaskCutDetector.isCut(prevSig!, sig!))
                let isExplicitCut = prevTime.map { pt in
                    explicitCuts.contains(where: { $0 > pt + 1e-4 && $0 <= currTime + 1e-4 })
                } ?? false
                if prevTime != nil && (isVisualCut || isExplicitCut) {
                    shotIndex += 1
                    prevPixels = nil
                    prevImage = nil
                    detectedCuts.append(currTime)
                }

                let result = try visionProvider.matte(kind: kind, instances: instances, image: frame.image)
                guard var pixels = SmartMatteRefinement.extractGray8(from: result.image) else {
                    throw LuttyError.message("Could not read Vision matte bytes during video tracking.")
                }
                if let pPixels = prevPixels, let pImage = prevImage,
                   let bwdFlow = MaskOpticalFlow.computeFlow(from: frame.image, to: pImage) {
                    pixels = MaskOpticalFlow.temporalEMA(
                        current: pixels, previous: pPixels, backwardFlow: bwdFlow, width: width, height: height
                    )
                }
                compressed.append(MaskTrackStore.compressFrame(pts: frame.pts, shotIndex: shotIndex, pixels: pixels))
                prevPixels = pixels
                prevImage = frame.image
                prevSig = sig
                prevTime = currTime

                let frac = min(1.0, max(0.0, (currTime - rangeStart) / totalSpan))
                report(AnalysisProgress(
                    fraction: 0.05 + 0.90 * frac,
                    stage: "Tracking frame \(compressed.count)"
                ))
                return true
            }

            let ranges = coverageRanges(from: compressed)
            return StreamTrackOutput(
                width: width,
                height: height,
                frames: compressed,
                cuts: deduplicateCuts(detectedCuts),
                ranges: ranges
            )
        }

        // Segment scope: stream forward from anchor stopping at the first cut,
        // then stream backward from anchor in bounded chunks stopping at the preceding cut.
        guard let anchorFrame = try await stream.frameNearest(
            to: anchorSeconds, in: rangeStart, end: rangeEnd, context: context
        ) else {
            throw LuttyError.message("No video frames found in the requested tracking range.")
        }
        let width = anchorFrame.image.width
        let height = anchorFrame.image.height
        let anchorSig = MaskCutDetector.signature(for: anchorFrame.image)
        let anchorResult = try visionProvider.matte(kind: kind, instances: instances, image: anchorFrame.image)
        guard let anchorPixels = SmartMatteRefinement.extractGray8(from: anchorResult.image) else {
            throw LuttyError.message("Could not read Vision matte bytes at anchor frame.")
        }

        var compressed: [MaskTrackCompressedFrame] = [
            MaskTrackStore.compressFrame(pts: anchorFrame.pts, shotIndex: 0, pixels: anchorPixels)
        ]

        // 1. Forward pass from anchor -> rangeEnd
        var prevPixels = anchorPixels
        var prevImage = anchorFrame.image
        var prevSig = anchorSig
        var prevTime = anchorFrame.pts.seconds

        try await stream.forEachFrame(from: anchorFrame.pts.seconds, to: rangeEnd, context: context) { frame in
            let currTime = frame.pts.seconds
            if currTime <= anchorFrame.pts.seconds + 1e-5 { return true }
            let sig = MaskCutDetector.signature(for: frame.image)
            let isVisualCut = (prevSig != nil && sig != nil && MaskCutDetector.isCut(prevSig!, sig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > prevTime + 1e-4 && $0 <= currTime + 1e-4 })
            if isVisualCut || isExplicitCut {
                detectedCuts.append(currTime)
                return false
            }
            let result = try visionProvider.matte(kind: kind, instances: instances, image: frame.image)
            guard var pixels = SmartMatteRefinement.extractGray8(from: result.image) else {
                throw LuttyError.message("Could not read Vision matte bytes during video tracking.")
            }
            if let bwdFlow = MaskOpticalFlow.computeFlow(from: frame.image, to: prevImage) {
                pixels = MaskOpticalFlow.temporalEMA(
                    current: pixels, previous: prevPixels, backwardFlow: bwdFlow, width: width, height: height
                )
            }
            compressed.append(MaskTrackStore.compressFrame(pts: frame.pts, shotIndex: 0, pixels: pixels))
            prevPixels = pixels
            prevImage = frame.image
            prevSig = sig
            prevTime = currTime

            let frac = min(1.0, max(0.0, (currTime - rangeStart) / totalSpan))
            report(AnalysisProgress(
                fraction: 0.05 + 0.45 * frac,
                stage: "Tracking frame \(compressed.count)"
            ))
            return true
        }

        // 2. Bounded-chunk backward pass from anchor -> rangeStart
        prevPixels = anchorPixels
        prevImage = anchorFrame.image
        prevSig = anchorSig
        var lastProcessedTime = anchorFrame.pts.seconds
        let chunkSpan = max(0.5, Double(backwardChunkFrames) * stream.nominalFrameDuration)
        var chunkEnd = lastProcessedTime
        var hitBackwardCut = false

        while chunkEnd > rangeStart + 1e-5 && !hitBackwardCut {
            try await context.checkpoint()
            let chunkStart = max(rangeStart, chunkEnd - chunkSpan)
            let chunk = try await stream.decodeChunk(
                from: chunkStart,
                to: chunkEnd,
                maxFrames: backwardChunkFrames + 16,
                context: context
            )
            let earlier = chunk.filter { $0.pts.seconds < lastProcessedTime - 1e-5 }
            if earlier.isEmpty {
                if chunkStart <= rangeStart + 1e-5 { break }
                chunkEnd = chunkStart
                continue
            }
            for frame in earlier.reversed() {
                try await context.checkpoint()
                let currTime = frame.pts.seconds
                let sig = MaskCutDetector.signature(for: frame.image)
                let isVisualCut = (sig != nil && prevSig != nil && MaskCutDetector.isCut(sig!, prevSig!))
                let isExplicitCut = explicitCuts.contains(where: { $0 > currTime + 1e-4 && $0 <= lastProcessedTime + 1e-4 })
                if isVisualCut || isExplicitCut {
                    detectedCuts.append(lastProcessedTime)
                    hitBackwardCut = true
                    break
                }
                let result = try visionProvider.matte(kind: kind, instances: instances, image: frame.image)
                guard var pixels = SmartMatteRefinement.extractGray8(from: result.image) else {
                    throw LuttyError.message("Could not read Vision matte bytes during video tracking.")
                }
                if let bwdFlow = MaskOpticalFlow.computeFlow(from: frame.image, to: prevImage) {
                    pixels = MaskOpticalFlow.temporalEMA(
                        current: pixels, previous: prevPixels, backwardFlow: bwdFlow, width: width, height: height
                    )
                }
                compressed.append(MaskTrackStore.compressFrame(pts: frame.pts, shotIndex: 0, pixels: pixels))
                prevPixels = pixels
                prevImage = frame.image
                prevSig = sig
                lastProcessedTime = currTime

                let frac = min(1.0, max(0.0, (anchorFrame.pts.seconds - currTime) / totalSpan))
                report(AnalysisProgress(
                    fraction: 0.50 + 0.45 * frac,
                    stage: "Tracking frame \(compressed.count)"
                ))
            }
            if chunkStart <= rangeStart + 1e-5 { break }
            chunkEnd = min(chunkStart, lastProcessedTime)
        }

        let ordered = compressed.sorted { $0.pts < $1.pts }
        return StreamTrackOutput(
            width: width,
            height: height,
            frames: ordered,
            cuts: deduplicateCuts(detectedCuts),
            ranges: coverageRanges(from: ordered)
        )
    }

    // MARK: - Streaming Click Tracking (SAM 2.1 + Bidirectional Flow)

    private static func trackClickStreaming(
        stream: VideoStreamSource,
        rangeStart: Double,
        rangeEnd: Double,
        anchorSeconds: Double,
        prompts: [SmartMaskPrompt],
        explicitCuts: [Double],
        samProvider: SAM2MatteProvider,
        sourceKeyPrefix: String,
        context: AnalysisJobContext,
        report: @Sendable (AnalysisProgress) -> Void
    ) async throws -> StreamTrackOutput {
        try await context.checkpoint()
        guard let anchorFrame = try await stream.frameNearest(
            to: anchorSeconds, in: rangeStart, end: rangeEnd, context: context
        ) else {
            throw LuttyError.message("No video frames found in the requested tracking range.")
        }
        let width = anchorFrame.image.width
        let height = anchorFrame.image.height
        let anchorSig = MaskCutDetector.signature(for: anchorFrame.image)
        let totalSpan = max(stream.nominalFrameDuration, rangeEnd - rangeStart)

        let anchorResult = try await samProvider.matte(
            prompts: prompts,
            image: anchorFrame.image,
            imageCacheKey: "\(sourceKeyPrefix)#\(Int64((anchorFrame.pts.seconds * 1000.0).rounded()))"
        )
        guard let anchorPixels = SmartMatteRefinement.extractGray8(from: anchorResult.image) else {
            throw LuttyError.message("Could not read anchor SAM matte bytes.")
        }

        var compressed: [MaskTrackCompressedFrame] = [
            MaskTrackStore.compressFrame(pts: anchorFrame.pts, shotIndex: 0, pixels: anchorPixels)
        ]
        var detectedCuts: [Double] = []

        func stepFrame(
            prevImage: CGImage,
            prevPixels: [UInt8],
            currFrame: DecodedVideoFrame,
            stepsSinceKeyframe: inout Int
        ) async throws -> [UInt8]? {
            let fwdFlow = MaskOpticalFlow.computeFlow(from: prevImage, to: currFrame.image)
            let bwdFlow = MaskOpticalFlow.computeFlow(from: currFrame.image, to: prevImage)

            let warpedMask: [UInt8]
            if let bwdFlow {
                warpedMask = MaskOpticalFlow.warpMask(
                    prevPixels, width: width, height: height, backwardFlow: bwdFlow, forwardFlow: fwdFlow
                )
            } else {
                warpedMask = prevPixels
            }

            stepsSinceKeyframe += 1
            let iou = MaskOpticalFlow.maskIoU(prevPixels, warpedMask)
            let needsKeyframe = (stepsSinceKeyframe >= samKeyframeInterval) || (iou < samIoURepromptThreshold)

            var nextPixels = warpedMask
            if needsKeyframe, let fwdFlow,
               let sampled = MaskOpticalFlow.samplePrompts(from: prevPixels, width: width, height: height) {
                let warpedPrompts = MaskOpticalFlow.warpPrompts(
                    sampled.prompts, forward: fwdFlow, backward: bwdFlow, width: width, height: height
                )
                if warpedPrompts.survivalFraction < minPointSurvivalFraction || warpedPrompts.prompts.isEmpty {
                    return nil
                }
                let cappedPrompts = capPromptsToTokenBudget(warpedPrompts.prompts)
                if !cappedPrompts.isEmpty {
                    let keyResult = try await samProvider.matte(
                        prompts: cappedPrompts,
                        image: currFrame.image,
                        imageCacheKey: "\(sourceKeyPrefix)#\(Int64((currFrame.pts.seconds * 1000.0).rounded()))"
                    )
                    if let keyBytes = SmartMatteRefinement.extractGray8(from: keyResult.image) {
                        nextPixels = keyBytes
                        stepsSinceKeyframe = 0
                    }
                }
            } else if let warpedCG = SmartMatteResult.makeGray8Image(pixels: warpedMask, width: width, height: height),
                      let snapped = MaskEdgeRefinement.applyGuidedFilter(to: warpedCG, guide: currFrame.image),
                      let snappedBytes = SmartMatteRefinement.extractGray8(from: snapped) {
                nextPixels = snappedBytes
            }
            return nextPixels
        }

        // 1. Forward pass from anchor -> rangeEnd (streaming 2 frames at a time)
        var prevImage = anchorFrame.image
        var prevPixels = anchorPixels
        var prevSig = anchorSig
        var prevTime = anchorFrame.pts.seconds
        var stepsSinceKeyframe = 0

        try await stream.forEachFrame(from: anchorFrame.pts.seconds, to: rangeEnd, context: context) { currFrame in
            let currTime = currFrame.pts.seconds
            if currTime <= anchorFrame.pts.seconds + 1e-5 { return true }
            let currSig = MaskCutDetector.signature(for: currFrame.image)
            let isVisualCut = (prevSig != nil && currSig != nil && MaskCutDetector.isCut(prevSig!, currSig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > prevTime + 1e-4 && $0 <= currTime + 1e-4 })
            if isVisualCut || isExplicitCut {
                detectedCuts.append(currTime)
                return false
            }
            guard let nextPixels = try await stepFrame(
                prevImage: prevImage,
                prevPixels: prevPixels,
                currFrame: currFrame,
                stepsSinceKeyframe: &stepsSinceKeyframe
            ) else {
                detectedCuts.append(currTime)
                return false
            }
            compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: 0, pixels: nextPixels))
            prevImage = currFrame.image
            prevPixels = nextPixels
            prevSig = currSig
            prevTime = currTime

            let frac = min(1.0, max(0.0, (currTime - rangeStart) / totalSpan))
            report(AnalysisProgress(
                fraction: 0.05 + 0.45 * frac,
                stage: "Tracking frame \(compressed.count)"
            ))
            return true
        }

        // 2. Bounded-chunk backward pass from anchor -> rangeStart (at most `backwardChunkFrames` frames buffered per chunk)
        prevImage = anchorFrame.image
        prevPixels = anchorPixels
        prevSig = anchorSig
        stepsSinceKeyframe = 0
        var lastProcessedTime = anchorFrame.pts.seconds
        let chunkSpan = max(0.5, Double(backwardChunkFrames) * stream.nominalFrameDuration)
        var chunkEnd = lastProcessedTime
        var hitBackwardCut = false

        while chunkEnd > rangeStart + 1e-5 && !hitBackwardCut {
            try await context.checkpoint()
            let chunkStart = max(rangeStart, chunkEnd - chunkSpan)
            let chunk = try await stream.decodeChunk(
                from: chunkStart,
                to: chunkEnd,
                maxFrames: backwardChunkFrames + 16,
                context: context
            )
            let earlier = chunk.filter { $0.pts.seconds < lastProcessedTime - 1e-5 }
            if earlier.isEmpty {
                if chunkStart <= rangeStart + 1e-5 { break }
                chunkEnd = chunkStart
                continue
            }
            for currFrame in earlier.reversed() {
                try await context.checkpoint()
                let currTime = currFrame.pts.seconds
                let currSig = MaskCutDetector.signature(for: currFrame.image)
                let isVisualCut = (currSig != nil && prevSig != nil && MaskCutDetector.isCut(currSig!, prevSig!))
                let isExplicitCut = explicitCuts.contains(where: { $0 > currTime + 1e-4 && $0 <= lastProcessedTime + 1e-4 })
                if isVisualCut || isExplicitCut {
                    detectedCuts.append(lastProcessedTime)
                    hitBackwardCut = true
                    break
                }
                guard let nextPixels = try await stepFrame(
                    prevImage: prevImage,
                    prevPixels: prevPixels,
                    currFrame: currFrame,
                    stepsSinceKeyframe: &stepsSinceKeyframe
                ) else {
                    detectedCuts.append(currTime)
                    hitBackwardCut = true
                    break
                }
                compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: 0, pixels: nextPixels))
                prevImage = currFrame.image
                prevPixels = nextPixels
                prevSig = currSig
                lastProcessedTime = currTime

                let frac = min(1.0, max(0.0, (anchorFrame.pts.seconds - currTime) / totalSpan))
                report(AnalysisProgress(
                    fraction: 0.50 + 0.45 * frac,
                    stage: "Tracking frame \(compressed.count)"
                ))
            }
            if chunkStart <= rangeStart + 1e-5 { break }
            chunkEnd = min(chunkStart, lastProcessedTime)
        }

        let ordered = compressed.sorted { $0.pts < $1.pts }
        return StreamTrackOutput(
            width: width,
            height: height,
            frames: ordered,
            cuts: deduplicateCuts(detectedCuts),
            ranges: coverageRanges(from: ordered)
        )
    }

    // MARK: - Merge & Coverage Helpers

    private static func mergeWithExisting(
        newOutput: StreamTrackOutput,
        existing: MaskTrackHandle?,
        nominalFrameDuration: Double
    ) -> (frames: [MaskTrackCompressedFrame], cuts: [Double], ranges: [MaskTrackRange]) {
        guard let existing,
              existing.width == newOutput.width,
              existing.height == newOutput.height,
              let newFirst = newOutput.frames.first?.pts.seconds,
              let newLast = newOutput.frames.last?.pts.seconds else {
            return (newOutput.frames, newOutput.cuts, newOutput.ranges)
        }

        let eps = max(1e-4, 0.25 * nominalFrameDuration)
        var combined: [MaskTrackCompressedFrame] = []
        combined.reserveCapacity(existing.frameCount + newOutput.frames.count)
        for i in 0..<existing.frameCount {
            let t = existing.records[i].seconds
            if t < newFirst - eps || t > newLast + eps {
                if let raw = existing.rawCompressedFrame(at: i) {
                    combined.append(raw)
                }
            }
        }
        combined.append(contentsOf: newOutput.frames)
        combined.sort { $0.pts < $1.pts }

        let mergedRanges = mergeRanges(
            existing.coverageRanges + newOutput.ranges,
            joinTolerance: max(1e-3, 1.5 * nominalFrameDuration)
        )
        let mergedCuts = deduplicateCuts(existing.cutsDetected + newOutput.cuts)
        return (combined, mergedCuts, mergedRanges)
    }

    private static func mergeRanges(_ ranges: [MaskTrackRange], joinTolerance: Double) -> [MaskTrackRange] {
        let valid = ranges
            .filter { $0.start.isFinite && $0.end.isFinite }
            .sorted { $0.start < $1.start }
        var merged: [MaskTrackRange] = []
        for r in valid {
            if let last = merged.last, r.start <= last.end + joinTolerance {
                merged[merged.count - 1] = MaskTrackRange(start: last.start, end: max(last.end, r.end))
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    package static func deduplicateCuts(_ cuts: [Double]) -> [Double] {
        let sorted = cuts.filter(\.isFinite).sorted()
        var result: [Double] = []
        for c in sorted {
            if let last = result.last, abs(c - last) < 0.02 { continue }
            result.append(c)
        }
        return result
    }

    package static func coveredSegmentIDs(in segments: [TimelineSegment], track: MaskTrackHandle) -> [UUID] {
        segments.compactMap { seg in
            if seg.isFreeze {
                return track.covers(sourceSeconds: seg.sourceStart) ? seg.id : nil
            }
            return track.covers(rangeStart: seg.sourceStart, rangeEnd: seg.sourceEnd) ? seg.id : nil
        }
    }

    package static func capPromptsToTokenBudget(_ prompts: [SmartMaskPrompt]) -> [SmartMaskPrompt] {
        var kept: [SmartMaskPrompt] = []
        var tokens = 0
        for prompt in prompts {
            if tokens + prompt.tokenCount <= SmartMaskPrompt.maximumTokens {
                kept.append(prompt)
                tokens += prompt.tokenCount
            }
        }
        return kept
    }

    private static func coverageRanges(from frames: [MaskTrackCompressedFrame]) -> [MaskTrackRange] {
        guard let first = frames.first, let last = frames.last else { return [] }
        return [MaskTrackRange(start: first.pts.seconds, end: last.pts.seconds)]
    }

    // MARK: - Cache Key

    package struct PreparedTrackKey: Sendable {
        let cacheKey: AnalysisCacheKey
        let fingerprint: SourceFingerprint
        let modelID: String
        let modelVersion: String
        let parameters: TrackCacheParameters
        let input: InputProfile
        let anchorSeconds: Double
        let rangeStart: Double
        let rangeEnd: Double
        let explicitCutTimes: [Double]
        let clipSegments: [TimelineSegment]
    }

    package static func buildTrackCacheKey(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        scope: MaskTrackScope,
        anchorSourceTime: Double?,
        visionProvider: any SmartMatteProvider,
        samProvider: SAM2MatteProvider
    ) async throws -> PreparedTrackKey {
        guard let fingerprint = SourceFingerprint(source) else {
            throw LuttyError.message("Source file is missing or unreadable: \(source.lastPathComponent).")
        }
        let info = try await GradeEngine.videoInfo(source)
        let duration = max(0, info.duration)
        let input = grade.input.supported(for: source)
        let segments = grade.timeline.segments(sourceDuration: duration)
        let clipSegments = segments.filter { !$0.isGap }

        let anchor: Double
        if let explicit = anchorSourceTime ?? config.sourceTime, explicit.isFinite, explicit >= 0 {
            anchor = min(duration, explicit)
        } else if config.kind == .object,
                  let seedTime = config.objectTrack?.keyframes.first?.sourceTime,
                  seedTime.isFinite, seedTime >= 0 {
            anchor = min(duration, seedTime)
        } else {
            anchor = clipSegments.first?.sourceStart ?? 0
        }

        let rangeStart: Double
        let rangeEnd: Double
        if scope == .segment,
           let enclosing = clipSegments.first(where: { $0.sourceStart - 1e-4 <= anchor && anchor <= $0.sourceEnd + 1e-4 }) {
            rangeStart = max(0, enclosing.sourceStart)
            rangeEnd = min(duration, enclosing.sourceEnd)
        } else {
            rangeStart = 0
            rangeEnd = duration
        }

        var explicitCuts: [Double] = []
        for seg in clipSegments where !seg.isFreeze {
            if seg.sourceStart > rangeStart + 1e-4 && seg.sourceStart < rangeEnd - 1e-4 {
                explicitCuts.append(seg.sourceStart)
            }
            if seg.sourceEnd > rangeStart + 1e-4 && seg.sourceEnd < rangeEnd - 1e-4 {
                explicitCuts.append(seg.sourceEnd)
            }
        }

        let modelID: String
        let modelVersion: String
        if config.kind == .click || config.kind == .object {
            modelID = samProvider.modelID
            modelVersion = await samProvider.modelVersion()
        } else {
            modelID = visionProvider.modelID(kind: config.kind, instances: config.identity.instances)
            modelVersion = visionProvider.modelVersion(kind: config.kind, instances: config.identity.instances)
        }

        let objectTrackFragment: String? = if config.kind == .object {
            SmartMaskResolver.objectTrackCacheFragment(for: config.identity.objectTrack)
        } else {
            nil
        }
        let params = TrackCacheParameters(
            kind: config.kind.rawValue,
            instances: config.identity.instances,
            prompts: config.identity.prompts,
            objectTrack: objectTrackFragment,
            input: input.rawValue,
            analysisLongEdge: SmartMaskResolver.analysisLongEdge
        )
        let key = try AnalysisCacheKey(
            source: fingerprint,
            featureID: "\(config.kind.featureID).track",
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            schemaVersion: trackSchemaVersion
        )
        return PreparedTrackKey(
            cacheKey: key,
            fingerprint: fingerprint,
            modelID: modelID,
            modelVersion: modelVersion,
            parameters: params,
            input: input,
            anchorSeconds: anchor,
            rangeStart: rangeStart,
            rangeEnd: rangeEnd,
            explicitCutTimes: deduplicateCuts(explicitCuts),
            clipSegments: clipSegments
        )
    }

    package static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now)
        let ms = Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }
}
