import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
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

/// Visual cut detector over downsampled 64×36 frames. A cut fires on *either* a large
/// global RGB histogram change *or* a large spatial `4×4` block-color change, so
/// same-luminance editorial cuts (shot/reverse-shot, red→blue) are caught without the
/// old `histogramL1 > 0.45 && lumaJump > 0.25` luminance gate. Single-frame flashes are
/// rejected with the one-frame `isSingleFrameFlash(before:spike:after:)` confirmation.
public enum MaskCutDetector {
    public static let sampleWidth = 64
    public static let sampleHeight = 36
    public static let binsPerChannel = 16
    public static let histogramL1Threshold: Double = 0.45
    public static let lumaJumpThreshold: Double = 0.25
    public static let blockGridSide = 4
    /// Mean absolute `4×4` block RGB change (in `[0, 1]`) that alone signals a cut.
    public static let spatialThreshold: Double = 0.20

    public struct Signature: Equatable, Sendable {
        /// Normalized 16-bin histograms for R, G, B (48 bins total; each channel sums to 1.0).
        public let histogram: [Float]
        /// Mean Rec.709 luminance in `[0, 1]`.
        public let meanLuma: Double
        /// Per-block mean RGB (`4×4×3 = 48` values in `[0, 1]`, row-major blocks, R/G/B minor).
        /// Empty for signatures built by older callers; spatial checks then read as `0`.
        public let blockMeans: [Float]

        public init(histogram: [Float], meanLuma: Double, blockMeans: [Float] = []) {
            self.histogram = histogram
            self.meanLuma = meanLuma
            self.blockMeans = blockMeans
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
            return Signature(
                histogram: [Float](repeating: 0, count: binsPerChannel * 3),
                meanLuma: 0,
                blockMeans: [Float](repeating: 0, count: blockGridSide * blockGridSide * 3)
            )
        }
        var hist = [Float](repeating: 0, count: binsPerChannel * 3)
        var lumaSum: Double = 0
        let invPixels = Float(1.0 / Double(pixelCount))
        // Spatial layout assumes the canonical 64-wide sample (height derived), which is
        // what `signature(for:)` always renders.
        let sampleW = sampleWidth
        let sampleH = max(1, pixelCount / sampleW)
        var blockSums = [Double](repeating: 0, count: blockGridSide * blockGridSide * 3)
        var blockCounts = [Int](repeating: 0, count: blockGridSide * blockGridSide)
        for i in 0..<pixelCount {
            let off = i * 4
            let r = rgba[off]
            let g = rgba[off + 1]
            let b = rgba[off + 2]
            hist[Int(r >> 4)] += invPixels
            hist[binsPerChannel + Int(g >> 4)] += invPixels
            hist[2 * binsPerChannel + Int(b >> 4)] += invPixels
            lumaSum += (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
            let x = i % sampleW
            let y = i / sampleW
            let bx = min(blockGridSide - 1, x * blockGridSide / sampleW)
            let by = min(blockGridSide - 1, y * blockGridSide / sampleH)
            let block = by * blockGridSide + bx
            blockSums[block * 3 + 0] += Double(r) / 255.0
            blockSums[block * 3 + 1] += Double(g) / 255.0
            blockSums[block * 3 + 2] += Double(b) / 255.0
            blockCounts[block] += 1
        }
        var blockMeans = [Float](repeating: 0, count: blockSums.count)
        for block in 0..<(blockGridSide * blockGridSide) where blockCounts[block] > 0 {
            let inv = 1.0 / Double(blockCounts[block])
            blockMeans[block * 3 + 0] = Float(blockSums[block * 3 + 0] * inv)
            blockMeans[block * 3 + 1] = Float(blockSums[block * 3 + 1] * inv)
            blockMeans[block * 3 + 2] = Float(blockSums[block * 3 + 2] * inv)
        }
        return Signature(
            histogram: hist,
            meanLuma: lumaSum / Double(pixelCount),
            blockMeans: blockMeans
        )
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

    /// Mean absolute `4×4` block RGB change in `[0, 1]` (`0` when either signature lacks blocks).
    public static func spatialDifference(_ lhs: Signature, _ rhs: Signature) -> Double {
        let count = min(lhs.blockMeans.count, rhs.blockMeans.count)
        guard count > 0 else { return 0 }
        var sum: Double = 0
        for i in 0..<count {
            sum += abs(Double(lhs.blockMeans[i]) - Double(rhs.blockMeans[i]))
        }
        return sum / Double(count)
    }

    public static func isCut(_ lhs: Signature, _ rhs: Signature) -> Bool {
        let diff = difference(lhs, rhs)
        // OR logic: a wholesale color/layout change is a cut even at identical mean
        // luminance; the joint gate remains as a sensitive secondary trigger.
        return diff.histogramL1 > histogramL1Threshold
            || spatialDifference(lhs, rhs) > spatialThreshold
            || (diff.histogramL1 > 0.30 && diff.lumaJump > lumaJumpThreshold)
    }

    /// True when `spike` is a one-frame flash/strobe between two frames of the same shot
    /// (`before → spike` looks like a cut but `before → after` does not).
    public static func isSingleFrameFlash(before: Signature, spike: Signature, after: Signature) -> Bool {
        isCut(before, spike) && !isCut(before, after)
    }

    /// One-frame-confirmed cut between `before` and `spike`, given the following frame.
    public static func isConfirmedCut(before: Signature, spike: Signature, after: Signature) -> Bool {
        isCut(before, spike) && !isSingleFrameFlash(before: before, spike: spike, after: after)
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

        /// Calls `body` with a sampler that returns exactly what `sampleDisplacement` does for one image size.
        /// The per-pixel kernels use it to skip the array checks and the repeated scale divisions.
        package func withSampler<Result>(
            imageWidth: Int, imageHeight: Int, _ body: (FlowSampler) -> Result
        ) -> Result {
            precondition(width > 0 && height > 0 && vectors.count >= width * height * 2)
            return vectors.withUnsafeBufferPointer { vectors in
                body(FlowSampler(
                    vectors: vectors.baseAddress!, width: width, height: height,
                    imageWidth: imageWidth, imageHeight: imageHeight
                ))
            }
        }
    }

    /// Valid only inside `FlowField.withSampler`. The vectors are never written, so threads can share it.
    package struct FlowSampler: @unchecked Sendable {
        private let vectors: UnsafePointer<Float>
        private let width: Int
        private let height: Int
        private let maxX: Float
        private let maxY: Float
        private let gridPerPixelX: Float
        private let gridPerPixelY: Float
        private let pixelPerGridX: Float
        private let pixelPerGridY: Float

        fileprivate init(
            vectors: UnsafePointer<Float>, width: Int, height: Int, imageWidth: Int, imageHeight: Int
        ) {
            let fw = Float(max(1, width))
            let fh = Float(max(1, height))
            let iw = Float(max(1, imageWidth))
            let ih = Float(max(1, imageHeight))
            self.vectors = vectors
            self.width = width
            self.height = height
            maxX = Float(width - 1)
            maxY = Float(height - 1)
            gridPerPixelX = fw / iw
            gridPerPixelY = fh / ih
            pixelPerGridX = iw / fw
            pixelPerGridY = ih / fh
        }

        @inline(__always)
        package func displacement(atPixelX x: Float, y: Float) -> (dx: Float, dy: Float) {
            let cx = min(maxX, max(0, (x + 0.5) * gridPerPixelX - 0.5))
            let cy = min(maxY, max(0, (y + 0.5) * gridPerPixelY - 0.5))
            let x0 = Int(floor(cx))
            let y0 = Int(floor(cy))
            let x1 = min(width - 1, x0 + 1)
            let y1 = min(height - 1, y0 + 1)
            let fx = cx - Float(x0)
            let fy = cy - Float(y0)
            let v00 = vectors + (y0 * width + x0) * 2
            let v10 = vectors + (y0 * width + x1) * 2
            let v01 = vectors + (y1 * width + x0) * 2
            let v11 = vectors + (y1 * width + x1) * 2
            let dx = (v00[0] * (1 - fx) + v10[0] * fx) * (1 - fy) + (v01[0] * (1 - fx) + v11[0] * fx) * fy
            let dy = (v00[1] * (1 - fx) + v10[1] * fx) * (1 - fy) + (v01[1] * (1 - fx) + v11[1] * fx) * fy
            return ((dx.isFinite ? dx : 0) * pixelPerGridX, (dy.isFinite ? dy : 0) * pixelPerGridY)
        }
    }

    /// `FlowField.withSampler` for a backward flow and an optional forward flow.
    package static func withSamplers<Result>(
        backward: FlowField, forward: FlowField?, imageWidth: Int, imageHeight: Int,
        _ body: (FlowSampler, FlowSampler?) -> Result
    ) -> Result {
        backward.withSampler(imageWidth: imageWidth, imageHeight: imageHeight) { backward in
            guard let forward else { return body(backward, nil) }
            return forward.withSampler(imageWidth: imageWidth, imageHeight: imageHeight) { body(backward, $0) }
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
        guard !warped.isEmpty else { return warped }
        precondition(previousPixels.count >= width * height)
        let disocclusionLimit = max(2.0, 0.02 * Float(min(width, height)))
        let maxX = Float(width - 1)
        let maxY = Float(height - 1)

        withSamplers(backward: backwardFlow, forward: forwardFlow, imageWidth: width, imageHeight: height) { backward, forward in
            previousPixels.withUnsafeBufferPointer { previousBuffer in
                warped.withUnsafeMutableBufferPointer { warpedBuffer in
                    nonisolated(unsafe) let previous = previousBuffer.baseAddress!
                    nonisolated(unsafe) let output = warpedBuffer.baseAddress!
                    concurrentRows(height) { rows in
                        for y in rows {
                            let dstRow = y * width
                            for x in 0..<width {
                                let (bdx, bdy) = backward.displacement(atPixelX: Float(x), y: Float(y))
                                let sx = Float(x) + bdx
                                let sy = Float(y) + bdy
                                if sx < 0 || sy < 0 || sx > maxX || sy > maxY { continue }
                                if let forward {
                                    let (fdx, fdy) = forward.displacement(atPixelX: sx, y: sy)
                                    if hypot(bdx + fdx, bdy + fdy) > disocclusionLimit { continue }
                                }
                                let val = bilinear(previous, width: width, height: height, x: sx, y: sy)
                                output[dstRow + x] = UInt8(min(255, max(0, Int(val.rounded()))))
                            }
                        }
                    }
                }
            }
        }
        return warped
    }

    /// Samples `pixels` between its four nearest neighbours. `x` and `y` must be inside the image.
    @inline(__always)
    private static func bilinear(
        _ pixels: UnsafePointer<UInt8>, width: Int, height: Int, x: Float, y: Float
    ) -> Float {
        let x0 = Int(floor(x))
        let y0 = Int(floor(y))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let wx = x - Float(x0)
        let wy = y - Float(y0)
        let v00 = Float(pixels[y0 * width + x0])
        let v10 = Float(pixels[y0 * width + x1])
        let v01 = Float(pixels[y1 * width + x0])
        let v11 = Float(pixels[y1 * width + x1])
        return (v00 * (1 - wx) + v10 * wx) * (1 - wy) + (v01 * (1 - wx) + v11 * wx) * wy
    }

    /// Blends 25% of backward-warped previous mask with 75% of current Vision mask on low-motion pixels
    /// (gated by `backwardFlow` `curr -> prev` in current frame coordinates) to suppress edge chatter without ghosting.
    /// Single fused pass: each flow vector is sampled once and the warped previous value is
    /// bilinearly fetched inline (no intermediate warped buffer, no second flow sampling).
    package static func temporalEMA(
        current: [UInt8],
        previous: [UInt8],
        backwardFlow: FlowField,
        width: Int,
        height: Int
    ) -> [UInt8] {
        let motionThreshold = max(2.0, 0.015 * Float(min(width, height)))
        var blended = current
        guard previous.count >= width * height, current.count >= width * height, width > 0, height > 0 else {
            return blended
        }
        let maxX = Float(width - 1)
        let maxY = Float(height - 1)
        backwardFlow.withSampler(imageWidth: width, imageHeight: height) { flow in
            previous.withUnsafeBufferPointer { previousBuffer in
                blended.withUnsafeMutableBufferPointer { blendedBuffer in
                    nonisolated(unsafe) let previous = previousBuffer.baseAddress!
                    // Holds `current` on entry. Each pixel is read and written by one thread only.
                    nonisolated(unsafe) let output = blendedBuffer.baseAddress!
                    concurrentRows(height) { rows in
                        for y in rows {
                            let row = y * width
                            for x in 0..<width {
                                let (bdx, bdy) = flow.displacement(atPixelX: Float(x), y: Float(y))
                                guard hypot(bdx, bdy) <= motionThreshold else { continue }
                                let sx = Float(x) + bdx
                                let sy = Float(y) + bdy
                                guard sx >= 0, sy >= 0, sx <= maxX, sy <= maxY else { continue }
                                let warped = bilinear(previous, width: width, height: height, x: sx, y: sy)
                                let idx = row + x
                                let value = 0.75 * Float(output[idx]) + 0.25 * warped
                                output[idx] = UInt8(min(255, max(0, Int(value.rounded()))))
                            }
                        }
                    }
                }
            }
        }
        return blended
    }

    /// Samples up to 5 interior positive points, up to 4 exterior negative points, and a tight bounding box
    /// from an L8 mask in normalized `[0, 1]^2` top-left coordinates.
    ///
    /// Full-resolution scan (no grid step): objects only a few pixels across (bees, balls,
    /// distant people) still yield prompts. Positives sit at chamfer distance-transform
    /// peaks — deep interior pixels farthest from any boundary — spread across the shape.
    package static func samplePrompts(from pixels: [UInt8], width: Int, height: Int) -> (prompts: [SmartMaskPrompt], box: CGRect)? {
        guard width > 0, height > 0, pixels.count >= width * height else { return nil }
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        var fgCount = 0
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where pixels[row + x] >= 180 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                fgCount += 1
            }
        }
        guard fgCount > 0, maxX >= minX, maxY >= minY else { return nil }

        // Two-pass chamfer distance (×10 integers; orthogonal 10, diagonal 14) restricted
        // to the tight bbox (padded by 1) so cost scales with object size, not frame size.
        let bx0 = max(0, minX - 1)
        let by0 = max(0, minY - 1)
        let bx1 = min(width - 1, maxX + 1)
        let by1 = min(height - 1, maxY + 1)
        let bw = bx1 - bx0 + 1
        let bh = by1 - by0 + 1
        let inf = 1_000_000
        var dist = [Int](repeating: 0, count: bw * bh)
        for y in 0..<bh {
            let srcRow = (by0 + y) * width
            let dstRow = y * bw
            for x in 0..<bw {
                dist[dstRow + x] = pixels[srcRow + bx0 + x] >= 180 ? inf : 0
            }
        }
        for y in 0..<bh {
            let row = y * bw
            for x in 0..<bw {
                var d = dist[row + x]
                guard d > 0 else { continue }
                if x > 0 { d = min(d, dist[row + x - 1] + 10) }
                if y > 0 {
                    d = min(d, dist[row - bw + x] + 10)
                    if x > 0 { d = min(d, dist[row - bw + x - 1] + 14) }
                    if x + 1 < bw { d = min(d, dist[row - bw + x + 1] + 14) }
                }
                dist[row + x] = d
            }
        }
        for y in stride(from: bh - 1, through: 0, by: -1) {
            let row = y * bw
            for x in stride(from: bw - 1, through: 0, by: -1) {
                var d = dist[row + x]
                guard d > 0 else { continue }
                if x + 1 < bw { d = min(d, dist[row + x + 1] + 10) }
                if y + 1 < bh {
                    d = min(d, dist[row + bw + x] + 10)
                    if x + 1 < bw { d = min(d, dist[row + bw + x + 1] + 14) }
                    if x > 0 { d = min(d, dist[row + bw + x - 1] + 14) }
                }
                dist[row + x] = d
            }
        }

        // Rank interior pixels by clearance; greedily keep spread-out peaks.
        var ranked: [(x: Int, y: Int, d: Int)] = []
        ranked.reserveCapacity(min(fgCount, 4096))
        for y in 0..<bh {
            let row = y * bw
            for x in 0..<bw where dist[row + x] > 0 {
                ranked.append((bx0 + x, by0 + y, dist[row + x]))
            }
        }
        ranked.sort { $0.d > $1.d }
        let diag = hypot(Double(maxX - minX + 1), Double(maxY - minY + 1))
        let minSeparation = max(1.0, diag / 4.0)
        var chosen: [(x: Int, y: Int)] = []
        for cand in ranked {
            if chosen.allSatisfy({ hypot(Double($0.x - cand.x), Double($0.y - cand.y)) >= minSeparation }) {
                chosen.append((cand.x, cand.y))
                if chosen.count == 5 { break }
            }
        }
        if chosen.isEmpty, let peak = ranked.first {
            chosen.append((peak.x, peak.y))
        }

        var prompts: [SmartMaskPrompt] = chosen.map { pt in
            SmartMaskPrompt(kind: .point(
                x: (Double(pt.x) + 0.5) / Double(width),
                y: (Double(pt.y) + 0.5) / Double(height),
                positive: true
            ))
        }

        let box = CGRect(
            x: Double(minX) / Double(width),
            y: Double(minY) / Double(height),
            width: max(1.0 / Double(width), Double(maxX - minX + 1) / Double(width)),
            height: max(1.0 / Double(height), Double(maxY - minY + 1) / Double(height))
        )
        prompts.append(contentsOf: Self.negativePrompts(
            outside: pixels, width: width, height: height, box: box
        ))
        prompts.append(SmartMaskPrompt(kind: .box(
            x: box.minX, y: box.minY,
            width: min(1.0 - box.minX, box.width),
            height: min(1.0 - box.minY, box.height)
        )))
        return (prompts, box)
    }

    /// Up to 4 negative points just outside `box` that sit on background (`<= 30`) in `pixels`.
    /// Used both for fresh sampling and to *regenerate* negatives around a predicted mask —
    /// stale negatives are never warped with background flow.
    package static func negativePrompts(
        outside pixels: [UInt8],
        width: Int,
        height: Int,
        box: CGRect
    ) -> [SmartMaskPrompt] {
        guard width > 0, height > 0, pixels.count >= width * height else { return [] }
        let minX = Int((box.minX * Double(width)).rounded(.down))
        let minY = Int((box.minY * Double(height)).rounded(.down))
        let maxX = Int((box.maxX * Double(width)).rounded(.up)) - 1
        let maxY = Int((box.maxY * Double(height)).rounded(.up)) - 1
        let padX = max(2, (maxX - minX) / 8)
        let padY = max(2, (maxY - minY) / 8)
        let midX = (minX + maxX) / 2
        let midY = (minY + maxY) / 2
        let candidates: [(Int, Int)] = [
            (max(0, minX - padX), max(0, minY - padY)),
            (min(width - 1, maxX + padX), max(0, minY - padY)),
            (max(0, minX - padX), min(height - 1, maxY + padY)),
            (min(width - 1, maxX + padX), min(height - 1, maxY + padY)),
            (midX, max(0, minY - padY)),
            (midX, min(height - 1, maxY + padY)),
            (max(0, minX - padX), midY),
            (min(width - 1, maxX + padX), midY),
        ]
        var negatives: [SmartMaskPrompt] = []
        for (cx, cy) in candidates where pixels[cy * width + cx] <= 30 {
            negatives.append(SmartMaskPrompt(kind: .point(
                x: (Double(cx) + 0.5) / Double(width),
                y: (Double(cy) + 0.5) / Double(height),
                positive: false
            )))
            if negatives.count == 4 { break }
        }
        return negatives
    }

    /// Foreground pixel count at threshold 128.
    package static func foregroundArea(_ pixels: [UInt8]) -> Int {
        pixels.reduce(0) { $0 + ($1 >= 128 ? 1 : 0) }
    }

    /// Forward-backward warp consistency in `[0, 1]`: warps `previous` into the current
    /// frame (`backwardFlow`), warps the result back with `forwardFlow`, and IoUs against
    /// the original. Steady rigid motion scores ~1 (unlike raw `IoU(prev, warped)`).
    package static func warpConsistency(
        previous: [UInt8],
        warped: [UInt8],
        forwardFlow: FlowField?,
        width: Int,
        height: Int
    ) -> Double {
        guard let forwardFlow else { return maskIoU(previous, warped) }
        let roundTripped = warpMask(warped, width: width, height: height, backwardFlow: forwardFlow)
        return maskIoU(previous, roundTripped)
    }

    /// Warps sampled prompts forward from frame A to frame B using `forward` (`A -> B`, indexed in A)
    /// and optional `backward` (`B -> A`, indexed in B) forward-backward consistency check.
    ///
    /// Only *interior positive* points sample flow. The box is moved by the robust median
    /// foreground displacement (plus spread-ratio scale) — AABB corners sit on background
    /// for any non-rectangular object and must never sample background flow. Exterior
    /// negative points are dropped, never warped; callers regenerate them outside the
    /// predicted frame-B mask with `negativePrompts(outside:width:height:box:)`.
    /// `survivalFraction` counts positive points (plus the box when a motion estimate exists).
    package static func warpPrompts(
        _ prompts: [SmartMaskPrompt],
        forward: FlowField,
        backward: FlowField?,
        width: Int,
        height: Int
    ) -> (prompts: [SmartMaskPrompt], survivalFraction: Double) {
        let consistencyLimit = max(3.0, 0.02 * Float(min(width, height)))

        func warpPositive(_ nx: Double, _ ny: Double) -> (x: Double, y: Double, dx: Double, dy: Double)? {
            let px = Float(nx * Double(width)) - 0.5
            let py = Float(ny * Double(height)) - 0.5
            let (dx, dy) = forward.sampleDisplacement(atPixelX: px, y: py, imageWidth: width, imageHeight: height)
            guard dx.isFinite, dy.isFinite else { return nil }
            let nxPx = px + dx
            let nyPx = py + dy
            guard nxPx >= -0.5, nyPx >= -0.5, nxPx < Float(width), nyPx < Float(height) else { return nil }
            if let backward {
                let (bdx, bdy) = backward.sampleDisplacement(atPixelX: nxPx, y: nyPx, imageWidth: width, imageHeight: height)
                if hypot(dx + bdx, dy + bdy) > consistencyLimit { return nil }
            }
            return (
                min(1.0, max(0.0, Double(nxPx + 0.5) / Double(width))),
                min(1.0, max(0.0, Double(nyPx + 0.5) / Double(height))),
                Double(dx), Double(dy)
            )
        }

        var totalPositives = 0
        var survived: [(srcX: Double, srcY: Double, x: Double, y: Double, dx: Double, dy: Double)] = []
        var sourceBox: (x: Double, y: Double, w: Double, h: Double)?

        for prompt in prompts {
            switch prompt.kind {
            case let .point(x, y, positive):
                guard positive else { continue } // stale negatives: dropped, regenerated by caller
                totalPositives += 1
                if let moved = warpPositive(x, y) {
                    survived.append((x, y, moved.x, moved.y, moved.dx, moved.dy))
                }
            case let .box(x, y, w, h):
                sourceBox = (x, y, w, h)
            }
        }

        var warped: [SmartMaskPrompt] = survived.map {
            SmartMaskPrompt(kind: .point(x: $0.x, y: $0.y, positive: true))
        }

        var survivedUnits = survived.count
        var totalUnits = totalPositives + (sourceBox != nil ? 1 : 0)
        if let box = sourceBox, !survived.isEmpty {
            // Robust similarity: median translation + centroid-spread scale.
            let dxs = survived.map(\.dx).sorted()
            let dys = survived.map(\.dy).sorted()
            let medDx = dxs[dxs.count / 2] / Double(max(1, width))
            let medDy = dys[dys.count / 2] / Double(max(1, height))
            var scale = 1.0
            if survived.count >= 2 {
                let srcCx = survived.map(\.srcX).reduce(0, +) / Double(survived.count)
                let srcCy = survived.map(\.srcY).reduce(0, +) / Double(survived.count)
                let dstCx = survived.map(\.x).reduce(0, +) / Double(survived.count)
                let dstCy = survived.map(\.y).reduce(0, +) / Double(survived.count)
                let srcSpread = survived.map { hypot($0.srcX - srcCx, $0.srcY - srcCy) }.reduce(0, +)
                let dstSpread = survived.map { hypot($0.x - dstCx, $0.y - dstCy) }.reduce(0, +)
                if srcSpread > 1e-9 {
                    scale = min(2.0, max(0.5, dstSpread / srcSpread))
                }
            }
            let newW = min(1.0, max(1e-3, box.w * scale))
            let newH = min(1.0, max(1e-3, box.h * scale))
            let centerX = box.x + box.w / 2 + medDx
            let centerY = box.y + box.h / 2 + medDy
            let newX = min(1.0 - newW, max(0.0, centerX - newW / 2))
            let newY = min(1.0 - newH, max(0.0, centerY - newH / 2))
            warped.append(SmartMaskPrompt(kind: .box(x: newX, y: newY, width: newW, height: newH)))
            survivedUnits += 1
        }
        if totalUnits == 0 { totalUnits = 1 }
        let fraction = Double(survivedUnits) / Double(totalUnits)
        return (warped, fraction)
    }

    /// Binary mask IoU at threshold 128 (`[0, 1]`).
    package static func maskIoU(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        var inter = 0
        var union = 0
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                // The top bit is set exactly when a value is at least 128.
                for i in 0..<count {
                    inter += Int((a[i] & b[i]) >> 7)
                    union += Int((a[i] | b[i]) >> 7)
                }
            }
        }
        guard union > 0 else { return 1.0 }
        return Double(inter) / Double(union)
    }
}

/// Off-actor cancellable video mask tracker orchestrated through `AnalysisScheduler`
/// and persisted as chunked LZ4 `.lmask` packs via `MaskTrackStore` (`AnalysisArtifactStore`).
public enum SmartMaskTracker {
    package static let trackSchemaVersion = 3
    private static let samKeyframeInterval = 3
    private static let samIoURepromptThreshold = 0.88
    /// Forward-backward warp consistency below this forces a SAM keyframe.
    private static let warpConsistencyThreshold = 0.75
    /// Warped/previous foreground-area ratio outside this band forces a SAM keyframe.
    private static let areaChangeBand: ClosedRange<Double> = 0.70...1.43
    private static let minPointSurvivalFraction = 0.20
    /// Frames a Click track coasts on flow-warped prediction through occlusion before loss.
    private static let occlusionGraceFrames = 8
    package static let backwardChunkFrames = 48

    /// SAM re-prompt safety: at least one positive point or a valid predicted box is
    /// required — negative-only prompts make SAM explode to the complement region.
    package static func hasUsableClickPrompt(_ prompts: [SmartMaskPrompt]) -> Bool {
        prompts.contains { prompt in
            switch prompt.kind {
            case .point(_, _, true): true
            case .box(_, _, _, _): prompt.isValid
            case .point(_, _, _): false
            }
        }
    }

    /// Narrowed backward-chunk start after a `maxFrames` truncation: advances toward
    /// `chunkEnd` (never past the last decoded PTS) so the retry window stays contiguous
    /// with `lastProcessedTime` and no frames fall into the truncation gap.
    package static func narrowedChunkStart(
        chunkStart: Double,
        chunkEnd: Double,
        lastDecodedPTS: Double
    ) -> Double {
        let midpoint = (chunkStart + chunkEnd) / 2
        return max(chunkStart, min(lastDecodedPTS, max(midpoint, chunkStart + 1e-4)))
    }

    package static func backwardChunkNeedsNarrowing(
        decodedCount: Int,
        maxFrames: Int,
        lastDecodedPTS: Double?,
        chunkEnd: Double
    ) -> Bool {
        guard decodedCount >= maxFrames, let lastDecodedPTS else { return false }
        return lastDecodedPTS < chunkEnd - 0.001
    }

    /// Source-space cache key decoupled from timeline splits/trims and tracking scope so
    /// splitting or trimming a clip never invalidates tracked source-space `.lmask` frames
    /// and multi-segment re-tracking merges seamlessly into one pack.
    package struct TrackCacheParameters: Encodable, Sendable {
        let kind: String
        let instances: [Int]?
        let prompts: [SmartMaskPrompt.Canonical]
        let objectTrack: String?
        /// Quantized anchor time for `.click` only (semantic kinds stay time-invariant so
        /// timeline edits never invalidate whole-clip Subject/Person tracks).
        let sourceTimeMilliseconds: Int64?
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
            let coveredIDs = coveredSegmentIDs(in: prepared.clipSegments, track: existingTrack, pictureRange: prepared.pictureRange)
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
                    scope: scope,
                    samProvider: samProvider,
                    fingerprintDesc: String(describing: prepared.fingerprint),
                    input: prepared.input,
                    rawLensCorrection: grade.geometry.rawLensCorrection,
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

        let coveredIDs = coveredSegmentIDs(in: prepared.clipSegments, track: handle, pictureRange: prepared.pictureRange)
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

    /// Immutable, and each read opens its own `AVAssetReader` on the asset.
    package struct VideoStreamSource: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let geometry: VideoFrameGeometry
        let pixelSettings: [String: NSNumber]
        let input: InputProfile
        let duration: Double
        let pictureStart: Double
        let pictureEnd: Double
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
            let pictureRange = await GradeEngine.videoPictureTimeRange(asset)
            let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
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
                pictureStart: pictureRange?.start ?? 0,
                pictureEnd: pictureRange?.end ?? dur,
                nominalFrameDuration: 1.0 / fps,
                nominalFPS: fps
            )
        }

        /// Streams decoded analysis-resolution frames sequentially across `[startSeconds, endSeconds]`
        /// without buffering the clip in RAM. Up to two frames decode ahead of `body`, which stops the
        /// stream by returning `false`.
        func forEachFrame(
            from startSeconds: Double,
            to endSeconds: Double,
            context: AnalysisJobContext,
            body: (DecodedVideoFrame) async throws -> Bool
        ) async throws {
            try await forEachFrame(from: startSeconds, to: endSeconds, context: context) { frame, _ in
                frame
            } body: { frame in
                try await body(frame)
            }
        }

        /// `forEachFrame` that also runs `analyse` on up to three frames at once. It gets each frame with the one
        /// decoded before it and must depend on nothing else. `body` sees the results in frame order.
        func forEachFrame<Output: Sendable>(
            from startSeconds: Double,
            to endSeconds: Double,
            context: AnalysisJobContext,
            analyse: @escaping @Sendable (DecodedVideoFrame, DecodedVideoFrame?) async throws -> Output,
            body: (Output) async throws -> Bool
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

            let frames = FrameReader(output: trackOutput, stream: self, endSeconds: endSeconds)
            let queue = MediaReaderQueue("mask-tracking")
            try await withOrderedAnalysis(limit: 3) { () -> FramePair? in
                while true {
                    try await context.checkpoint()
                    switch await frames.next(on: queue) {
                    case .frame(let pair): return pair
                    case .skipped: continue
                    case .finished: return nil
                    }
                }
            } analyse: { (pair: FramePair) -> Output in
                try await analyse(pair.frame, pair.previous)
            } consume: { output in
                try await body(output)
            }
        }

        private struct FramePair: Sendable {
            let frame: DecodedVideoFrame
            let previous: DecodedVideoFrame?
        }

        /// Decodes and renders frames in order. `next` runs only on the reader queue, one call at a time.
        private final class FrameReader: @unchecked Sendable {
            enum Step: Sendable {
                case frame(FramePair)
                case skipped
                case finished
            }

            private let output: AVAssetReaderTrackOutput
            private let stream: VideoStreamSource
            private let endSeconds: Double
            private let engine = GradeEngine(context: SharedCIContexts.working)
            private let reduced: Grade
            private var previous: DecodedVideoFrame?

            init(output: AVAssetReaderTrackOutput, stream: VideoStreamSource, endSeconds: Double) {
                self.output = output
                self.stream = stream
                self.endSeconds = endSeconds
                var reduced = Grade()
                reduced.input = stream.input
                reduced.rendering = .neutral
                reduced.autoMode = .off
                self.reduced = reduced
            }

            func next(on queue: isolated MediaReaderQueue) -> Step {
                autoreleasepool {
                    guard let sampleBuffer = output.copyNextSampleBuffer() else { return .finished }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    guard pts.isNumeric, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        return .skipped
                    }
                    if pts.seconds > endSeconds + 0.05 { return .finished }
                    guard let image = stream.renderAnalysisFrame(pixelBuffer, engine: engine, reduced: reduced) else {
                        return .skipped
                    }
                    let frame = DecodedVideoFrame(pts: pts, image: image)
                    defer { previous = frame }
                    return .frame(FramePair(frame: frame, previous: previous))
                }
            }
        }

        /// Visits the frames before `anchor` down to `rangeStart`, newest first, in chunks of at most
        /// `backwardChunkFrames + 16`. One chunk decodes ahead of the one being visited. `analyse` runs on up to
        /// three frames at once: it gets each frame with the one visited before it (`anchor` for the first) and must
        /// depend on nothing else. `body` sees the results in visiting order and stops by returning `false`.
        ///
        /// `narrowsTruncatedChunks` re-reads a chunk that hit the frame limit, so no frame is dropped. Object tracks
        /// don't do that, and they skip frames that start before the range.
        func forEachFrameBackward<Output: Sendable>(
            from anchor: DecodedVideoFrame,
            to rangeStart: Double,
            tolerance: Double = 1e-5,
            narrowsTruncatedChunks: Bool = true,
            context: AnalysisJobContext,
            analyse: @escaping @Sendable (DecodedVideoFrame, DecodedVideoFrame) async throws -> Output,
            body: (Output) async throws -> Bool
        ) async throws {
            let chunks = BackwardChunkReader(
                stream: self, anchorSeconds: anchor.pts.seconds, rangeStart: rangeStart, tolerance: tolerance,
                narrowsTruncatedChunks: narrowsTruncatedChunks, context: context
            )
            var lastVisited = anchor
            try await withOrderedAnalysis(limit: 2) {
                try await chunks.next()
            } analyse: { (chunk: [DecodedVideoFrame]) -> [DecodedVideoFrame] in
                chunk
            } consume: { chunk in
                let pairs = zip(chunk, [lastVisited] + chunk.dropLast()).map { FramePair(frame: $0, previous: $1) }
                let nextIndex = OSAllocatedUnfairLock(initialState: 0)
                var keepsGoing = true
                try await withOrderedAnalysis(limit: 3) { () -> FramePair? in
                    try await context.checkpoint()
                    let index = nextIndex.withLock { index in
                        defer { index += 1 }
                        return index
                    }
                    return index < pairs.count ? pairs[index] : nil
                } analyse: { (pair: FramePair) -> Output in
                    try await analyse(pair.frame, pair.previous ?? pair.frame)
                } consume: { output in
                    keepsGoing = try await body(output)
                    return keepsGoing
                }
                lastVisited = chunk.last ?? lastVisited
                return keepsGoing
            }
        }

        /// `forEachFrameBackward` without per-frame analysis.
        func forEachFrameBackward(
            from anchor: DecodedVideoFrame,
            to rangeStart: Double,
            tolerance: Double = 1e-5,
            narrowsTruncatedChunks: Bool = true,
            context: AnalysisJobContext,
            body: (DecodedVideoFrame) async throws -> Bool
        ) async throws {
            try await forEachFrameBackward(
                from: anchor, to: rangeStart, tolerance: tolerance,
                narrowsTruncatedChunks: narrowsTruncatedChunks, context: context
            ) { frame, _ in
                frame
            } body: { frame in
                try await body(frame)
            }
        }

        /// Decodes consecutive chunks of a backward pass. Calls to `next` must not overlap.
        private actor BackwardChunkReader {
            private let stream: VideoStreamSource
            private let rangeStart: Double
            private let tolerance: Double
            private let narrowsTruncatedChunks: Bool
            private let context: AnalysisJobContext
            private let chunkSpan: Double
            private var lastTime: Double
            private var chunkEnd: Double
            private var reachedStart = false

            init(
                stream: VideoStreamSource, anchorSeconds: Double, rangeStart: Double, tolerance: Double,
                narrowsTruncatedChunks: Bool, context: AnalysisJobContext
            ) {
                self.stream = stream
                self.rangeStart = rangeStart
                self.tolerance = tolerance
                self.narrowsTruncatedChunks = narrowsTruncatedChunks
                self.context = context
                chunkSpan = max(0.5, Double(SmartMaskTracker.backwardChunkFrames) * stream.nominalFrameDuration)
                lastTime = anchorSeconds
                chunkEnd = anchorSeconds
            }

            /// The next chunk that has frames, newest frame first, or nil once the range start is reached.
            func next() async throws -> [DecodedVideoFrame]? {
                while !reachedStart, chunkEnd > rangeStart + tolerance {
                    try await context.checkpoint()
                    var chunkStart = max(rangeStart, chunkEnd - chunkSpan)
                    let maxFrames = SmartMaskTracker.backwardChunkFrames + 16
                    var earlier: [DecodedVideoFrame]
                    if narrowsTruncatedChunks {
                        let decoded = try await stream.decodeBackwardChunk(
                            from: chunkStart, to: chunkEnd, maxFrames: maxFrames, context: context
                        )
                        chunkStart = decoded.effectiveStart
                        earlier = decoded.frames
                    } else {
                        earlier = try await stream.decodeChunk(
                            from: chunkStart, to: chunkEnd, maxFrames: maxFrames, context: context
                        ).filter { $0.pts.seconds >= rangeStart - tolerance }
                    }
                    earlier.removeAll { !($0.pts.seconds < lastTime - tolerance) }
                    reachedStart = chunkStart <= rangeStart + tolerance
                    guard let earliest = earlier.first else {
                        chunkEnd = chunkStart
                        continue
                    }
                    lastTime = earliest.pts.seconds
                    chunkEnd = min(chunkStart, lastTime)
                    return earlier.reversed()
                }
                return nil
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

        /// Backward-pass chunk that is always contiguous with `endSeconds`: when VFR/high-FPS
        /// content truncates `decodeChunk` at `maxFrames` before reaching the window top,
        /// the window is narrowed toward the top and re-read, so frames between the
        /// truncation point and `lastProcessedTime` are never silently dropped.
        /// Returns the frames plus the effective (possibly narrowed) window start.
        func decodeBackwardChunk(
            from startSeconds: Double,
            to endSeconds: Double,
            maxFrames: Int,
            context: AnalysisJobContext
        ) async throws -> (frames: [DecodedVideoFrame], effectiveStart: Double) {
            var effectiveStart = startSeconds
            var chunk = try await decodeChunk(
                from: effectiveStart, to: endSeconds, maxFrames: maxFrames, context: context
            )
            while SmartMaskTracker.backwardChunkNeedsNarrowing(
                decodedCount: chunk.count,
                maxFrames: maxFrames,
                lastDecodedPTS: chunk.last?.pts.seconds,
                chunkEnd: endSeconds
            ), let lastPTS = chunk.last?.pts.seconds {
                let narrowed = SmartMaskTracker.narrowedChunkStart(
                    chunkStart: effectiveStart, chunkEnd: endSeconds, lastDecodedPTS: lastPTS
                )
                guard narrowed > effectiveStart + 1e-6 else { break }
                effectiveStart = narrowed
                chunk = try await decodeChunk(
                    from: effectiveStart, to: endSeconds, maxFrames: maxFrames, context: context
                )
            }
            return (chunk, effectiveStart)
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
            let rawExtent = raw.extent
            let rawLongEdge = max(rawExtent.width, rawExtent.height)
            guard !rawExtent.isInfinite, !rawExtent.isEmpty, rawLongEdge > 0 else { return nil }

            // Downscale to analysis resolution *before* the neutral scene render so 4K
            // sources don't pay full-res `renderScene` per tracked frame (matching
            // `SmartMaskResolver.analysisInput`, which also shrinks first via the scrubber).
            let alignedRaw = rawExtent.origin == .zero
                ? raw
                : raw.transformed(by: CGAffineTransform(translationX: -rawExtent.minX, y: -rawExtent.minY))
            let scale = min(1.0, CGFloat(SmartMaskResolver.analysisLongEdge) / rawLongEdge)
            let w = max(1, Int((rawExtent.width * scale).rounded()))
            let h = max(1, Int((rawExtent.height * scale).rounded()))
            let sizedRaw: CIImage
            if scale < 1.0 {
                let scaleY = Double(h) / Double(rawExtent.height)
                let aspect = (Double(w) / Double(rawExtent.width)) / scaleY
                sizedRaw = alignedRaw.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                    "inputScale": scaleY,
                    "inputAspectRatio": aspect,
                ]).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            } else {
                sizedRaw = alignedRaw.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            }

            let normalized = reduced.rendersScene
                ? engine.renderScene(sizedRaw, with: reduced, auto: nil)
                : engine.normalize(sizedRaw, with: reduced)
            let extent = normalized.extent
            guard !extent.isInfinite, !extent.isEmpty else { return nil }
            let aligned = extent.origin == .zero
                ? normalized
                : normalized.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            let sized = aligned.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            return SharedCIContexts.working.createCGImage(
                sized,
                from: CGRect(x: 0, y: 0, width: w, height: h),
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
    }

    // MARK: - Streaming Semantic Tracking (Subject / Person)

    /// The parts of one semantic frame that depend only on the images, so frames can overlap.
    private struct SemanticFrame: Sendable {
        let frame: DecodedVideoFrame
        let signature: MaskCutDetector.Signature?
        /// The image `backwardFlow` points to.
        let previousImage: CGImage?
        let backwardFlow: MaskOpticalFlow.FlowField?
        /// The Vision matte, or nil when `candidates` is expected to replace it.
        let matte: Result<[UInt8], any Error>?
        let candidates: [PersonInstanceMask]?
    }

    private static func analyseSemanticFrame(
        _ frame: DecodedVideoFrame,
        previousImage: CGImage?,
        visionProvider: any SmartMatteProvider,
        kind: SmartMaskKind,
        instances: [Int]?
    ) async -> SemanticFrame {
        async let backwardFlow = previousImage.flatMap { MaskOpticalFlow.computeFlow(from: frame.image, to: $0) }
        let matte: Result<[UInt8], any Error>?
        let candidates: [PersonInstanceMask]?
        if previousImage != nil, kind == .person, let instances, !instances.isEmpty {
            matte = nil
            candidates = (try? visionProvider.personInstanceMasks(image: frame.image)) ?? []
        } else {
            matte = Result {
                try semanticMatte(visionProvider: visionProvider, kind: kind, instances: instances, image: frame.image)
            }
            candidates = nil
        }
        return SemanticFrame(
            frame: frame,
            signature: MaskCutDetector.signature(for: frame.image),
            previousImage: previousImage,
            backwardFlow: await backwardFlow,
            matte: matte,
            candidates: candidates
        )
    }

    private static func semanticMatte(
        visionProvider: any SmartMatteProvider,
        kind: SmartMaskKind,
        instances: [Int]?,
        image: CGImage
    ) throws -> [UInt8] {
        let result = try visionProvider.matte(
            kind: kind, instances: instances, image: image,
            includeInstanceCount: false, quality: .balanced
        )
        guard let mattePixels = SmartMatteRefinement.extractGray8(from: result.image) else {
            throw LuttyError.message("Could not read Vision matte bytes during video tracking.")
        }
        return mattePixels
    }

    /// One semantic frame's L8 pixels: Person-subset frames associate Vision's arbitrary
    /// per-frame instance indices against the backward-warped previous mask (greedy IoU)
    /// so `Person 1` survives crossings; everything else runs the Vision matte at video
    /// quality (`.balanced`, no instance-count side request). Temporal EMA uses the same
    /// backward flow field — computed once.
    private static func semanticFramePixels(
        _ analysed: SemanticFrame,
        visionProvider: any SmartMatteProvider,
        kind: SmartMaskKind,
        instances: [Int]?,
        prevPixels: [UInt8]?,
        prevImage: CGImage?,
        width: Int,
        height: Int
    ) throws -> [UInt8] {
        let image = analysed.frame.image
        let bwdFlow: MaskOpticalFlow.FlowField? = if let prevImage {
            // A flash restores an older previous frame than the one the analysis saw.
            prevImage === analysed.previousImage
                ? analysed.backwardFlow
                : MaskOpticalFlow.computeFlow(from: image, to: prevImage)
        } else {
            nil
        }

        var pixels: [UInt8]?
        if kind == .person, let instances, !instances.isEmpty,
           let prevPixels, let bwdFlow {
            let warpedPrev = MaskOpticalFlow.warpMask(
                prevPixels, width: width, height: height, backwardFlow: bwdFlow
            )
            let candidates = analysed.candidates ?? (try? visionProvider.personInstanceMasks(image: image)) ?? []
            let ranked = VisionMatteProvider.rankedPersonInstances(
                previousWarped: warpedPrev, candidates: candidates
            )
            if !ranked.isEmpty {
                var union = [UInt8](repeating: 0, count: width * height)
                for match in ranked.prefix(instances.count) {
                    for i in 0..<min(union.count, match.pixels.count) {
                        union[i] = max(union[i], match.pixels[i])
                    }
                }
                pixels = union
            }
        }

        if pixels == nil {
            pixels = if let matte = analysed.matte {
                try matte.get()
            } else {
                try semanticMatte(visionProvider: visionProvider, kind: kind, instances: instances, image: image)
            }
        }

        var resolved = pixels!
        if let prevPixels, let bwdFlow {
            resolved = MaskOpticalFlow.temporalEMA(
                current: resolved, previous: prevPixels, backwardFlow: bwdFlow,
                width: width, height: height
            )
        }
        return resolved
    }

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
            // Visual cuts are confirmed one frame late so a 1-frame flash never splits a shot.
            var compressed: [MaskTrackCompressedFrame] = []
            var width = 0
            var height = 0
            var prevPixels: [UInt8]?
            var prevImage: CGImage?
            var prevSig: MaskCutDetector.Signature?
            var prevTime: Double?
            var shotIndex: Int32 = 0
            var pendingCut: (time: Double, beforeSig: MaskCutDetector.Signature?, spikeSig: MaskCutDetector.Signature?, compressedIndex: Int, pixels: [UInt8], pts: CMTime)?

            @Sendable func crossesExplicitCut(after previousTime: Double, at time: Double) -> Bool {
                explicitCuts.contains(where: { $0 > previousTime + 1e-4 && $0 <= time + 1e-4 })
            }

            func confirmPendingClipCut() {
                guard let pending = pendingCut else { return }
                pendingCut = nil
                shotIndex += 1
                detectedCuts.append(pending.time)
                if compressed.indices.contains(pending.compressedIndex) {
                    compressed[pending.compressedIndex] = MaskTrackStore.compressFrame(
                        pts: pending.pts, shotIndex: shotIndex, pixels: pending.pixels
                    )
                }
            }

            try await stream.forEachFrame(from: rangeStart, to: rangeEnd, context: context) { (frame, previous) -> SemanticFrame in
                let continuing = previous.flatMap {
                    crossesExplicitCut(after: $0.pts.seconds, at: frame.pts.seconds) ? nil : $0.image
                }
                return await analyseSemanticFrame(
                    frame, previousImage: continuing,
                    visionProvider: visionProvider, kind: kind, instances: instances
                )
            } body: { analysed in
                let frame = analysed.frame
                if width == 0 {
                    width = frame.image.width
                    height = frame.image.height
                }
                let sig = analysed.signature
                let currTime = frame.pts.seconds

                var suppressCutThisFrame = false
                if let pending = pendingCut {
                    let isFlash = pending.beforeSig != nil && pending.spikeSig != nil && sig != nil &&
                        MaskCutDetector.isSingleFrameFlash(before: pending.beforeSig!, spike: pending.spikeSig!, after: sig!)
                    if isFlash {
                        pendingCut = nil
                        // The flash→return edge also looks like a cut; don't re-arm on it.
                        suppressCutThisFrame = true
                    } else {
                        confirmPendingClipCut()
                    }
                }

                let isVisualCut = (prevSig != nil && sig != nil && MaskCutDetector.isCut(prevSig!, sig!))
                let isExplicitCut = prevTime.map { crossesExplicitCut(after: $0, at: currTime) } ?? false
                var framePrevPixels = prevPixels
                var framePrevImage = prevImage
                if prevTime != nil && isExplicitCut {
                    shotIndex += 1
                    framePrevPixels = nil
                    framePrevImage = nil
                    detectedCuts.append(currTime)
                }

                let pixels = try Self.semanticFramePixels(
                    analysed, visionProvider: visionProvider, kind: kind, instances: instances,
                    prevPixels: framePrevPixels, prevImage: framePrevImage,
                    width: width, height: height
                )
                compressed.append(MaskTrackStore.compressFrame(pts: frame.pts, shotIndex: shotIndex, pixels: pixels))

                if prevTime != nil && isVisualCut && !isExplicitCut && !suppressCutThisFrame && pendingCut == nil {
                    pendingCut = (
                        time: currTime, beforeSig: prevSig, spikeSig: sig,
                        compressedIndex: compressed.count - 1, pixels: pixels, pts: frame.pts
                    )
                }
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
            // A cut on the final frame has no confirming successor; treat it as real.
            confirmPendingClipCut()

            let ranges = coverageRanges(from: compressed, coveredStart: 0, coveredEnd: max(rangeEnd, stream.duration))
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
        let analysedAnchor = await analyseSemanticFrame(
            anchorFrame, previousImage: nil,
            visionProvider: visionProvider, kind: kind, instances: instances
        )
        let anchorSig = analysedAnchor.signature
        let anchorPixels = try Self.semanticFramePixels(
            analysedAnchor, visionProvider: visionProvider, kind: kind, instances: instances,
            prevPixels: nil, prevImage: nil,
            width: width, height: height
        )

        var compressed: [MaskTrackCompressedFrame] = [
            MaskTrackStore.compressFrame(pts: anchorFrame.pts, shotIndex: 0, pixels: anchorPixels)
        ]

        // 1. Forward pass from anchor -> rangeEnd (visual cuts confirmed one frame late
        //    so a 1-frame flash is tracked through instead of ending the segment).
        var prevPixels = anchorPixels
        var prevImage = anchorFrame.image
        var prevSig = anchorSig
        var prevTime = anchorFrame.pts.seconds
        var pendingCut: (time: Double, beforeSig: MaskCutDetector.Signature?, spikeSig: MaskCutDetector.Signature?, savedPixels: [UInt8], savedImage: CGImage, savedSig: MaskCutDetector.Signature?, savedTime: Double, compressedCount: Int)?

        let forwardStart = anchorFrame.pts.seconds + 1e-5
        var stoppedForwardAtCut = false
        try await stream.forEachFrame(
            from: anchorFrame.pts.seconds, to: rangeEnd, context: context
        ) { (frame, previous) -> SemanticFrame? in
            guard frame.pts.seconds > forwardStart else { return nil }
            // The stream reads the anchor again. Tracking continues from the anchor's own image.
            let continuing = previous.flatMap { $0.pts.seconds > forwardStart ? $0 : nil } ?? anchorFrame
            return await analyseSemanticFrame(
                frame, previousImage: continuing.image,
                visionProvider: visionProvider, kind: kind, instances: instances
            )
        } body: { analysed in
            guard let analysed else { return true }
            let frame = analysed.frame
            let currTime = frame.pts.seconds
            let sig = analysed.signature

            var suppressCutThisFrame = false
            if let pending = pendingCut {
                let isFlash = pending.beforeSig != nil && pending.spikeSig != nil && sig != nil &&
                    MaskCutDetector.isSingleFrameFlash(before: pending.beforeSig!, spike: pending.spikeSig!, after: sig!)
                if isFlash {
                    pendingCut = nil
                    suppressCutThisFrame = true
                    prevPixels = pending.savedPixels
                    prevImage = pending.savedImage
                    prevSig = pending.savedSig
                    prevTime = pending.savedTime
                } else {
                    // Confirmed cut: drop the tentatively-tracked spike frame and stop.
                    compressed.removeLast(compressed.count - pending.compressedCount)
                    detectedCuts.append(pending.time)
                    pendingCut = nil
                    stoppedForwardAtCut = true
                    return false
                }
            }

            let isVisualCut = (prevSig != nil && sig != nil && MaskCutDetector.isCut(prevSig!, sig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > prevTime + 1e-4 && $0 <= currTime + 1e-4 })
            if isExplicitCut {
                detectedCuts.append(currTime)
                stoppedForwardAtCut = true
                return false
            }
            if isVisualCut && !suppressCutThisFrame && pendingCut == nil {
                pendingCut = (
                    time: currTime, beforeSig: prevSig, spikeSig: sig,
                    savedPixels: prevPixels, savedImage: prevImage, savedSig: prevSig,
                    savedTime: prevTime, compressedCount: compressed.count
                )
            }

            let pixels = try Self.semanticFramePixels(
                analysed, visionProvider: visionProvider, kind: kind, instances: instances,
                prevPixels: prevPixels, prevImage: prevImage,
                width: width, height: height
            )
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
        if let pending = pendingCut {
            compressed.removeLast(compressed.count - pending.compressedCount)
            detectedCuts.append(pending.time)
            pendingCut = nil
            stoppedForwardAtCut = true
        }

        // 2. Bounded-chunk backward pass from anchor -> rangeStart
        prevPixels = anchorPixels
        prevImage = anchorFrame.image
        prevSig = anchorSig
        var lastProcessedTime = anchorFrame.pts.seconds
        var stoppedBackwardAtCut = false

        try await stream.forEachFrameBackward(from: anchorFrame, to: rangeStart, context: context) { (frame, previous) -> SemanticFrame in
            await analyseSemanticFrame(
                frame, previousImage: previous.image,
                visionProvider: visionProvider, kind: kind, instances: instances
            )
        } body: { analysed in
            let frame = analysed.frame
            let currTime = frame.pts.seconds
            let sig = analysed.signature
            let isVisualCut = (sig != nil && prevSig != nil && MaskCutDetector.isCut(sig!, prevSig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > currTime + 1e-4 && $0 <= lastProcessedTime + 1e-4 })
            if isVisualCut || isExplicitCut {
                detectedCuts.append(lastProcessedTime)
                stoppedBackwardAtCut = true
                return false
            }
            let pixels = try Self.semanticFramePixels(
                analysed, visionProvider: visionProvider, kind: kind, instances: instances,
                prevPixels: prevPixels, prevImage: prevImage,
                width: width, height: height
            )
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
            return true
        }

        let ordered = compressed.sorted { $0.pts < $1.pts }
        let coveredStart: Double? = stoppedBackwardAtCut ? nil : (rangeStart <= stream.pictureStart + 1e-4 ? 0 : rangeStart)
        let coveredEnd: Double? = stoppedForwardAtCut ? nil : (rangeEnd >= stream.pictureEnd - 1e-4 ? max(rangeEnd, stream.duration) : rangeEnd)
        return StreamTrackOutput(
            width: width,
            height: height,
            frames: ordered,
            cuts: deduplicateCuts(detectedCuts),
            ranges: coverageRanges(from: ordered, coveredStart: coveredStart, coveredEnd: coveredEnd)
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
        scope: MaskTrackScope,
        samProvider: SAM2MatteProvider,
        fingerprintDesc: String,
        input: InputProfile,
        rawLensCorrection: Bool,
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
        let keyframeTolerance = max(0.06, 1.5 * stream.nominalFrameDuration)
        let emptyPixels = [UInt8](repeating: 0, count: width * height)

        func imageKey(at seconds: Double) -> String {
            SmartMaskResolver.imageCacheKey(
                fingerprintDesc: fingerprintDesc, input: input,
                rawLensCorrection: rawLensCorrection, frameTime: seconds
            )
        }

        func samPixels(
            prompts samPrompts: [SmartMaskPrompt], image: CGImage, seconds: Double
        ) async throws -> [UInt8]? {
            let capped = capPromptsToTokenBudget(samPrompts.filter { $0.isValid })
            guard hasUsableClickPrompt(capped) else { return nil }
            let result = try await samProvider.matte(
                prompts: capped, image: image, imageCacheKey: imageKey(at: seconds)
            )
            return SmartMatteRefinement.extractGray8(from: result.image)
        }

        func reanchorPixels(for frame: DecodedVideoFrame) async throws -> [UInt8]? {
            guard let group = SmartMaskResolver.keyframePrompts(
                prompts, atFrameTime: frame.pts.seconds, tolerance: keyframeTolerance
            ) else { return nil }
            return try await samPixels(prompts: group, image: frame.image, seconds: frame.pts.seconds)
        }

        let anchorPrompts = SmartMaskResolver.partitionedPrompts(
            prompts, forFrameTime: anchorFrame.pts.seconds
        )
        guard var anchorPixels = try await samPixels(
            prompts: anchorPrompts, image: anchorFrame.image, seconds: anchorFrame.pts.seconds
        ) else {
            throw LuttyError.message("Click mask tracking requires a positive point or box prompt at the anchor frame.")
        }

        // On real video (>= 256 px), use the ROI-zoomed SAM 2.1 + VNTrackObjectRequest +
        // discriminative appearance tracker so small objects (e.g., a 40 px bee) get magnified
        // inside SAM's 64×64 feature grid and automatically recover after brief occlusions.
        if width >= ClickROIVideoTracker.minimumFrameDimension,
           height >= ClickROIVideoTracker.minimumFrameDimension,
           let initialBounds = ClickROIVideoTracker.tightBoundsAndArea(of: anchorPixels, width: width, height: height) {
            if max(initialBounds.box.width, initialBounds.box.height) < 0.38,
               let refined = try await ClickROIVideoTracker.samPixelsWithROI(
                   prompts: anchorPrompts,
                   focusBox: initialBounds.box,
                   image: anchorFrame.image,
                   imageKey: imageKey(at: anchorFrame.pts.seconds),
                   samProvider: samProvider
               ),
               MaskOpticalFlow.foregroundArea(refined) > 0 {
                anchorPixels = refined
            }
            if let anchorRGBA = ClickROIVideoTracker.extractRGBA(from: anchorFrame.image),
               let appearance = ClickROIVideoTracker.AppearanceModel.extract(
                   from: anchorRGBA, width: width, height: height, mask: anchorPixels
               ) {
                return try await trackClickROIStreaming(
                    stream: stream,
                    anchorFrame: anchorFrame,
                    anchorPixels: anchorPixels,
                    anchorSig: anchorSig,
                    appearance: appearance,
                    rangeStart: rangeStart,
                    rangeEnd: rangeEnd,
                    prompts: prompts,
                    explicitCuts: explicitCuts,
                    scope: scope,
                    samProvider: samProvider,
                    keyframeTolerance: keyframeTolerance,
                    imageKey: imageKey,
                    reanchorPixels: reanchorPixels,
                    context: context,
                    report: report
                )
            }
        }

        var compressed: [MaskTrackCompressedFrame] = [
            MaskTrackStore.compressFrame(pts: anchorFrame.pts, shotIndex: 0, pixels: anchorPixels)
        ]
        var detectedCuts: [Double] = []

        func occludedStep(warped: [UInt8], prevPixels: [UInt8], streak: inout Int) -> [UInt8]? {
            streak += 1
            guard streak <= occlusionGraceFrames else { return nil }
            // Coast on the flow prediction (or hold the last mask when flow lost it entirely).
            return MaskOpticalFlow.foregroundArea(warped) > 0 ? warped : prevPixels
        }

        func stepFrame(
            prevImage: CGImage,
            prevPixels: [UInt8],
            currFrame: DecodedVideoFrame,
            stepsSinceKeyframe: inout Int,
            occlusionStreak: inout Int
        ) async throws -> [UInt8]? {
            let currTime = currFrame.pts.seconds

            // User correction keyframe at this timestamp wins over propagation.
            if let correction = SmartMaskResolver.keyframePrompts(
                prompts, atFrameTime: currTime, tolerance: keyframeTolerance
            ), hasUsableClickPrompt(correction),
               let corrected = try await samPixels(
                   prompts: correction, image: currFrame.image, seconds: currTime
               ), MaskOpticalFlow.foregroundArea(corrected) > 0 {
                stepsSinceKeyframe = 0
                occlusionStreak = 0
                if let bwd = MaskOpticalFlow.computeFlow(from: currFrame.image, to: prevImage) {
                    return MaskOpticalFlow.temporalEMA(
                        current: corrected, previous: prevPixels, backwardFlow: bwd,
                        width: width, height: height
                    )
                }
                return corrected
            }

            async let backwardFlow = MaskOpticalFlow.computeFlow(from: currFrame.image, to: prevImage)
            let fwdFlow = MaskOpticalFlow.computeFlow(from: prevImage, to: currFrame.image)
            let bwdFlow = await backwardFlow
            let warpedMask: [UInt8] = if let bwdFlow {
                MaskOpticalFlow.warpMask(
                    prevPixels, width: width, height: height, backwardFlow: bwdFlow, forwardFlow: fwdFlow
                )
            } else {
                prevPixels
            }

            stepsSinceKeyframe += 1
            let prevArea = MaskOpticalFlow.foregroundArea(prevPixels)
            let warpedArea = MaskOpticalFlow.foregroundArea(warpedMask)
            let areaRatio = prevArea > 0 ? Double(warpedArea) / Double(prevArea) : 1.0
            let consistency = MaskOpticalFlow.warpConsistency(
                previous: prevPixels, warped: warpedMask, forwardFlow: fwdFlow,
                width: width, height: height
            )
            let needsKeyframe = stepsSinceKeyframe >= samKeyframeInterval
                || consistency < warpConsistencyThreshold
                || !areaChangeBand.contains(areaRatio)

            if needsKeyframe {
                guard let fwdFlow,
                      let sampled = MaskOpticalFlow.samplePrompts(
                          from: prevPixels, width: width, height: height
                      ) else {
                    return occludedStep(warped: warpedMask, prevPixels: prevPixels, streak: &occlusionStreak)
                }
                let warpedPrompts = MaskOpticalFlow.warpPrompts(
                    sampled.prompts, forward: fwdFlow, backward: bwdFlow, width: width, height: height
                )
                let predictedBox: CGRect = warpedPrompts.prompts.compactMap { prompt -> CGRect? in
                    guard case let .box(x, y, w, h) = prompt.kind else { return nil }
                    return CGRect(x: x, y: y, width: w, height: h)
                }.first ?? MaskOpticalFlow.samplePrompts(
                    from: warpedMask, width: width, height: height
                )?.box ?? sampled.box
                let negatives = MaskOpticalFlow.negativePrompts(
                    outside: warpedMask, width: width, height: height, box: predictedBox
                )
                let candidate = warpedPrompts.prompts + negatives
                guard hasUsableClickPrompt(candidate) else {
                    return occludedStep(warped: warpedMask, prevPixels: prevPixels, streak: &occlusionStreak)
                }
                if let keyBytes = try await samPixels(
                    prompts: candidate, image: currFrame.image, seconds: currTime
                ) {
                    guard MaskOpticalFlow.foregroundArea(keyBytes) > 0 else {
                        return occludedStep(warped: warpedMask, prevPixels: prevPixels, streak: &occlusionStreak)
                    }
                    stepsSinceKeyframe = 0
                    occlusionStreak = 0
                    if let bwdFlow {
                        return MaskOpticalFlow.temporalEMA(
                            current: keyBytes, previous: prevPixels, backwardFlow: bwdFlow,
                            width: width, height: height
                        )
                    }
                    return keyBytes
                }
                return occludedStep(warped: warpedMask, prevPixels: prevPixels, streak: &occlusionStreak)
            }

            if warpedArea == 0 && prevArea > 0 {
                return occludedStep(warped: warpedMask, prevPixels: prevPixels, streak: &occlusionStreak)
            }
            occlusionStreak = 0
            if let warpedCG = SmartMatteResult.makeGray8Image(pixels: warpedMask, width: width, height: height),
               let snapped = MaskEdgeRefinement.applyGuidedFilter(to: warpedCG, guide: currFrame.image),
               let snappedBytes = SmartMatteRefinement.extractGray8(from: snapped) {
                return snappedBytes
            }
            return warpedMask
        }

        // 1. Forward pass from anchor -> rangeEnd (streaming 2 frames at a time).
        //    `.segment` stops at the first confirmed cut/loss; `.clip` crosses cuts,
        //    re-anchoring on the next keyframe prompt group (empty frames until then).
        var prevImage = anchorFrame.image
        var prevPixels = anchorPixels
        var prevSig = anchorSig
        var prevTime = anchorFrame.pts.seconds
        var stepsSinceKeyframe = 0
        var occlusionStreak = 0
        var shotIndex: Int32 = 0
        var awaitingReanchor = false
        var pendingCut: (frame: DecodedVideoFrame, spikeSig: MaskCutDetector.Signature?, beforeSig: MaskCutDetector.Signature?, savedPixels: [UInt8], savedImage: CGImage, savedSig: MaskCutDetector.Signature?, savedTime: Double, savedSteps: Int, savedStreak: Int, savedShot: Int32, savedAwaiting: Bool, compressedCount: Int)?

        func appendForward(_ frame: DecodedVideoFrame, pixels: [UInt8], sig: MaskCutDetector.Signature?) {
            compressed.append(MaskTrackStore.compressFrame(pts: frame.pts, shotIndex: shotIndex, pixels: pixels))
            prevImage = frame.image
            prevPixels = pixels
            prevSig = sig
            prevTime = frame.pts.seconds
            let frac = min(1.0, max(0.0, (frame.pts.seconds - rangeStart) / totalSpan))
            report(AnalysisProgress(
                fraction: 0.05 + 0.45 * frac,
                stage: "Tracking frame \(compressed.count)"
            ))
        }

        func processCutStart(_ frame: DecodedVideoFrame, sig: MaskCutDetector.Signature?) async throws {
            if let seeded = try await reanchorPixels(for: frame),
               MaskOpticalFlow.foregroundArea(seeded) > 0 {
                awaitingReanchor = false
                stepsSinceKeyframe = 0
                occlusionStreak = 0
                appendForward(frame, pixels: seeded, sig: sig)
            } else {
                awaitingReanchor = true
                appendForward(frame, pixels: emptyPixels, sig: sig)
            }
        }

        func processForward(_ frame: DecodedVideoFrame, sig: MaskCutDetector.Signature?) async throws -> Bool {
            if awaitingReanchor {
                if let seeded = try await reanchorPixels(for: frame),
                   MaskOpticalFlow.foregroundArea(seeded) > 0 {
                    awaitingReanchor = false
                    stepsSinceKeyframe = 0
                    occlusionStreak = 0
                    appendForward(frame, pixels: seeded, sig: sig)
                    return true
                }
                appendForward(frame, pixels: emptyPixels, sig: sig)
                return true
            }
            guard let nextPixels = try await stepFrame(
                prevImage: prevImage, prevPixels: prevPixels, currFrame: frame,
                stepsSinceKeyframe: &stepsSinceKeyframe, occlusionStreak: &occlusionStreak
            ) else {
                if scope == .segment {
                    detectedCuts.append(frame.pts.seconds)
                    return false
                }
                awaitingReanchor = true
                appendForward(frame, pixels: emptyPixels, sig: sig)
                return true
            }
            appendForward(frame, pixels: nextPixels, sig: sig)
            return true
        }

        try await stream.forEachFrame(from: anchorFrame.pts.seconds, to: rangeEnd, context: context) { currFrame in
            let currTime = currFrame.pts.seconds
            if currTime <= anchorFrame.pts.seconds + 1e-5 { return true }
            let currSig = MaskCutDetector.signature(for: currFrame.image)

            var suppressCutThisFrame = false
            if let pending = pendingCut {
                let isFlash = pending.beforeSig != nil && pending.spikeSig != nil && currSig != nil &&
                    MaskCutDetector.isSingleFrameFlash(before: pending.beforeSig!, spike: pending.spikeSig!, after: currSig!)
                if isFlash {
                    pendingCut = nil
                    suppressCutThisFrame = true
                    prevPixels = pending.savedPixels
                    prevImage = pending.savedImage
                    prevSig = pending.savedSig
                    prevTime = pending.savedTime
                    stepsSinceKeyframe = pending.savedSteps
                    occlusionStreak = pending.savedStreak
                } else {
                    compressed.removeLast(compressed.count - pending.compressedCount)
                    prevPixels = pending.savedPixels
                    prevImage = pending.savedImage
                    prevSig = pending.savedSig
                    prevTime = pending.savedTime
                    stepsSinceKeyframe = pending.savedSteps
                    occlusionStreak = pending.savedStreak
                    shotIndex = pending.savedShot
                    awaitingReanchor = pending.savedAwaiting
                    detectedCuts.append(pending.frame.pts.seconds)
                    pendingCut = nil
                    if scope == .segment {
                        return false
                    }
                    shotIndex += 1
                    try await processCutStart(pending.frame, sig: pending.spikeSig)
                    return try await processForward(currFrame, sig: currSig)
                }
            }

            let isVisualCut = (prevSig != nil && currSig != nil && MaskCutDetector.isCut(prevSig!, currSig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > prevTime + 1e-4 && $0 <= currTime + 1e-4 })
            if isExplicitCut {
                detectedCuts.append(currTime)
                if scope == .segment { return false }
                shotIndex += 1
                try await processCutStart(currFrame, sig: currSig)
                return true
            }
            if isVisualCut && !suppressCutThisFrame && pendingCut == nil {
                pendingCut = (
                    frame: currFrame, spikeSig: currSig, beforeSig: prevSig,
                    savedPixels: prevPixels, savedImage: prevImage, savedSig: prevSig,
                    savedTime: prevTime, savedSteps: stepsSinceKeyframe,
                    savedStreak: occlusionStreak, savedShot: shotIndex,
                    savedAwaiting: awaitingReanchor, compressedCount: compressed.count
                )
            }
            return try await processForward(currFrame, sig: currSig)
        }
        if let pending = pendingCut {
            compressed.removeLast(compressed.count - pending.compressedCount)
            detectedCuts.append(pending.frame.pts.seconds)
            pendingCut = nil
            if scope == .clip {
                prevPixels = pending.savedPixels
                prevImage = pending.savedImage
                prevSig = pending.savedSig
                prevTime = pending.savedTime
                shotIndex = pending.savedShot + 1
                awaitingReanchor = pending.savedAwaiting
                try await processCutStart(pending.frame, sig: pending.spikeSig)
            }
        }

        // 2. Bounded-chunk backward pass from anchor -> rangeStart (at most `backwardChunkFrames` frames buffered per chunk).
        //    `.clip` crosses cuts backward too (decrementing shot index, re-anchoring on keyframes).
        prevImage = anchorFrame.image
        prevPixels = anchorPixels
        prevSig = anchorSig
        stepsSinceKeyframe = 0
        occlusionStreak = 0
        shotIndex = 0
        awaitingReanchor = false
        var lastProcessedTime = anchorFrame.pts.seconds

        func appendBackward(_ frame: DecodedVideoFrame, pixels: [UInt8], sig: MaskCutDetector.Signature?) {
            compressed.append(MaskTrackStore.compressFrame(pts: frame.pts, shotIndex: shotIndex, pixels: pixels))
            prevImage = frame.image
            prevPixels = pixels
            prevSig = sig
            lastProcessedTime = frame.pts.seconds
            let frac = min(1.0, max(0.0, (anchorFrame.pts.seconds - frame.pts.seconds) / totalSpan))
            report(AnalysisProgress(
                fraction: 0.50 + 0.45 * frac,
                stage: "Tracking frame \(compressed.count)"
            ))
        }

        try await stream.forEachFrameBackward(from: anchorFrame, to: rangeStart, context: context) { currFrame in
            let currTime = currFrame.pts.seconds
            let currSig = MaskCutDetector.signature(for: currFrame.image)
            let isVisualCut = (currSig != nil && prevSig != nil && MaskCutDetector.isCut(currSig!, prevSig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > currTime + 1e-4 && $0 <= lastProcessedTime + 1e-4 })
            if isVisualCut || isExplicitCut {
                detectedCuts.append(lastProcessedTime)
                if scope == .segment {
                    return false
                }
                shotIndex -= 1
                stepsSinceKeyframe = 0
                occlusionStreak = 0
                if let seeded = try await reanchorPixels(for: currFrame),
                   MaskOpticalFlow.foregroundArea(seeded) > 0 {
                    awaitingReanchor = false
                    appendBackward(currFrame, pixels: seeded, sig: currSig)
                } else {
                    awaitingReanchor = true
                    appendBackward(currFrame, pixels: emptyPixels, sig: currSig)
                }
                return true
            }
            if awaitingReanchor {
                if let seeded = try await reanchorPixels(for: currFrame),
                   MaskOpticalFlow.foregroundArea(seeded) > 0 {
                    awaitingReanchor = false
                    stepsSinceKeyframe = 0
                    occlusionStreak = 0
                    appendBackward(currFrame, pixels: seeded, sig: currSig)
                } else {
                    appendBackward(currFrame, pixels: emptyPixels, sig: currSig)
                }
                return true
            }
            guard let nextPixels = try await stepFrame(
                prevImage: prevImage,
                prevPixels: prevPixels,
                currFrame: currFrame,
                stepsSinceKeyframe: &stepsSinceKeyframe,
                occlusionStreak: &occlusionStreak
            ) else {
                if scope == .segment {
                    detectedCuts.append(currTime)
                    return false
                }
                awaitingReanchor = true
                appendBackward(currFrame, pixels: emptyPixels, sig: currSig)
                return true
            }
            appendBackward(currFrame, pixels: nextPixels, sig: currSig)
            return true
        }

        let ordered = compressed.sorted { $0.pts < $1.pts }
        let coveredStart: Double? = scope == .clip ? 0 : nil
        let coveredEnd: Double? = scope == .clip ? max(rangeEnd, stream.duration) : nil
        return StreamTrackOutput(
            width: width,
            height: height,
            frames: ordered,
            cuts: deduplicateCuts(detectedCuts),
            ranges: coverageRanges(from: ordered, coveredStart: coveredStart, coveredEnd: coveredEnd)
        )
    }

    private static func trackClickROIStreaming(
        stream: VideoStreamSource,
        anchorFrame: DecodedVideoFrame,
        anchorPixels: [UInt8],
        anchorSig: MaskCutDetector.Signature?,
        appearance: ClickROIVideoTracker.AppearanceModel,
        rangeStart: Double,
        rangeEnd: Double,
        prompts: [SmartMaskPrompt],
        explicitCuts: [Double],
        scope: MaskTrackScope,
        samProvider: SAM2MatteProvider,
        keyframeTolerance: Double,
        imageKey: (Double) -> String,
        reanchorPixels: (DecodedVideoFrame) async throws -> [UInt8]?,
        context: AnalysisJobContext,
        report: @Sendable (AnalysisProgress) -> Void
    ) async throws -> StreamTrackOutput {
        let width = anchorFrame.image.width
        let height = anchorFrame.image.height
        let totalSpan = max(stream.nominalFrameDuration, rangeEnd - rangeStart)
        let emptyPixels = [UInt8](repeating: 0, count: width * height)

        var compressed: [MaskTrackCompressedFrame] = [
            MaskTrackStore.compressFrame(pts: anchorFrame.pts, shotIndex: 0, pixels: anchorPixels)
        ]
        var detectedCuts: [Double] = []

        // 1. Forward pass: anchor -> rangeEnd
        let forwardPass = ClickROIVideoTracker.DirectionalPass(
            width: width, height: height, appearance: appearance, anchorPixels: anchorPixels
        )
        var prevSig = anchorSig
        var prevTime = anchorFrame.pts.seconds
        var shotIndex: Int32 = 0
        var awaitingReanchor = false

        try await stream.forEachFrame(from: anchorFrame.pts.seconds, to: rangeEnd, context: context) { currFrame in
            let currTime = currFrame.pts.seconds
            if currTime <= anchorFrame.pts.seconds + 1e-5 { return true }
            let currSig = MaskCutDetector.signature(for: currFrame.image)
            let isExplicitCut = explicitCuts.contains(where: { $0 > prevTime + 1e-4 && $0 <= currTime + 1e-4 })
            let isVisualCut = (prevSig != nil && currSig != nil && MaskCutDetector.isCut(prevSig!, currSig!))
            if isExplicitCut || isVisualCut {
                detectedCuts.append(currTime)
                if scope == .segment { return false }
                shotIndex += 1
                if let seeded = try await reanchorPixels(currFrame),
                   let (box, area) = ClickROIVideoTracker.tightBoundsAndArea(of: seeded, width: width, height: height),
                   area > 0 {
                    awaitingReanchor = false
                    forwardPass.reseed(box: box, pixels: seeded)
                    compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: shotIndex, pixels: seeded))
                } else {
                    awaitingReanchor = true
                    compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: shotIndex, pixels: emptyPixels))
                }
                prevSig = currSig
                prevTime = currTime
                return true
            }

            let pixels: [UInt8]
            if awaitingReanchor {
                if let seeded = try await reanchorPixels(currFrame),
                   let (box, area) = ClickROIVideoTracker.tightBoundsAndArea(of: seeded, width: width, height: height),
                   area > 0 {
                    awaitingReanchor = false
                    forwardPass.reseed(box: box, pixels: seeded)
                    pixels = seeded
                } else {
                    pixels = emptyPixels
                }
            } else {
                pixels = try await forwardPass.step(
                    frame: currFrame,
                    prompts: prompts,
                    keyframeTolerance: keyframeTolerance,
                    samProvider: samProvider,
                    imageKey: imageKey(currTime)
                )
            }
            compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: shotIndex, pixels: pixels))
            prevSig = currSig
            prevTime = currTime
            let frac = min(1.0, max(0.0, (currTime - rangeStart) / totalSpan))
            report(AnalysisProgress(
                fraction: 0.05 + 0.45 * frac,
                stage: "Tracking frame \(compressed.count)"
            ))
            return true
        }

        // 2. Bounded-chunk backward pass: anchor -> rangeStart
        let backwardPass = ClickROIVideoTracker.DirectionalPass(
            width: width, height: height, appearance: appearance, anchorPixels: anchorPixels
        )
        prevSig = anchorSig
        shotIndex = 0
        awaitingReanchor = false
        var lastProcessedTime = anchorFrame.pts.seconds

        try await stream.forEachFrameBackward(from: anchorFrame, to: rangeStart, context: context) { currFrame in
            let currTime = currFrame.pts.seconds
            let currSig = MaskCutDetector.signature(for: currFrame.image)
            let isVisualCut = (currSig != nil && prevSig != nil && MaskCutDetector.isCut(currSig!, prevSig!))
            let isExplicitCut = explicitCuts.contains(where: { $0 > currTime + 1e-4 && $0 <= lastProcessedTime + 1e-4 })
            if isVisualCut || isExplicitCut {
                detectedCuts.append(lastProcessedTime)
                if scope == .segment {
                    return false
                }
                shotIndex -= 1
                if let seeded = try await reanchorPixels(currFrame),
                   let (box, area) = ClickROIVideoTracker.tightBoundsAndArea(of: seeded, width: width, height: height),
                   area > 0 {
                    awaitingReanchor = false
                    backwardPass.reseed(box: box, pixels: seeded)
                    compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: shotIndex, pixels: seeded))
                } else {
                    awaitingReanchor = true
                    compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: shotIndex, pixels: emptyPixels))
                }
                prevSig = currSig
                lastProcessedTime = currTime
                return true
            }

            let pixels: [UInt8]
            if awaitingReanchor {
                if let seeded = try await reanchorPixels(currFrame),
                   let (box, area) = ClickROIVideoTracker.tightBoundsAndArea(of: seeded, width: width, height: height),
                   area > 0 {
                    awaitingReanchor = false
                    backwardPass.reseed(box: box, pixels: seeded)
                    pixels = seeded
                } else {
                    pixels = emptyPixels
                }
            } else {
                pixels = try await backwardPass.step(
                    frame: currFrame,
                    prompts: prompts,
                    keyframeTolerance: keyframeTolerance,
                    samProvider: samProvider,
                    imageKey: imageKey(currTime)
                )
            }
            compressed.append(MaskTrackStore.compressFrame(pts: currFrame.pts, shotIndex: shotIndex, pixels: pixels))
            prevSig = currSig
            lastProcessedTime = currTime
            let frac = min(1.0, max(0.0, (anchorFrame.pts.seconds - currTime) / totalSpan))
            report(AnalysisProgress(
                fraction: 0.50 + 0.45 * frac,
                stage: "Tracking frame \(compressed.count)"
            ))
            return true
        }

        let ordered = compressed.sorted { $0.pts < $1.pts }
        let coveredStart: Double? = scope == .clip ? 0 : nil
        let coveredEnd: Double? = scope == .clip ? max(rangeEnd, stream.duration) : nil
        return StreamTrackOutput(
            width: width,
            height: height,
            frames: ordered,
            cuts: deduplicateCuts(detectedCuts),
            ranges: coverageRanges(from: ordered, coveredStart: coveredStart, coveredEnd: coveredEnd)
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

    package static func coveredSegmentIDs(
        in segments: [TimelineSegment],
        track: MaskTrackHandle,
        pictureRange: MaskTrackRange? = nil
    ) -> [UUID] {
        segments.compactMap { seg in
            if seg.isFreeze {
                if let pictureRange, !pictureRange.contains(seg.sourceStart, tolerance: 1e-4) { return seg.id }
                return track.covers(sourceSeconds: seg.sourceStart) ? seg.id : nil
            }
            let lo = max(min(seg.sourceStart, seg.sourceEnd), pictureRange?.start ?? 0)
            let hi = min(max(seg.sourceStart, seg.sourceEnd), pictureRange?.end ?? max(seg.sourceStart, seg.sourceEnd))
            guard lo <= hi + 1e-6 else { return seg.id }
            return track.covers(rangeStart: lo, rangeEnd: max(lo, hi)) ? seg.id : nil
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

    private static func coverageRanges(
        from frames: [MaskTrackCompressedFrame],
        coveredStart: Double? = nil,
        coveredEnd: Double? = nil
    ) -> [MaskTrackRange] {
        guard let first = frames.first, let last = frames.last else { return [] }
        let start = coveredStart.map { min($0, first.pts.seconds) } ?? first.pts.seconds
        let end = coveredEnd.map { max($0, last.pts.seconds) } ?? last.pts.seconds
        return [MaskTrackRange(start: start, end: end)]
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
        let pictureRange: MaskTrackRange?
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
        let pictureRange = await GradeEngine.videoPictureTimeRange(source)
        let picStart = pictureRange?.start ?? 0
        let picEnd = pictureRange?.end ?? duration
        let input = grade.input.supported(for: source)
        let segments = grade.timeline.segments(sourceDuration: duration)
        let clipSegments = segments.filter { !$0.isGap }

        let anchor: Double
        if let explicit = anchorSourceTime ?? config.sourceTime, explicit.isFinite, explicit >= 0 {
            anchor = min(picEnd, max(picStart, explicit))
        } else if config.kind == .object,
                  let seedTime = config.objectTrack?.keyframes.first?.sourceTime,
                  seedTime.isFinite, seedTime >= 0 {
            anchor = min(picEnd, max(picStart, seedTime))
        } else {
            anchor = min(picEnd, max(picStart, clipSegments.first?.sourceStart ?? 0))
        }

        let rangeStart: Double
        let rangeEnd: Double
        if scope == .segment,
           let enclosing = clipSegments.first(where: { $0.sourceStart - 1e-4 <= anchor && anchor <= $0.sourceEnd + 1e-4 }) {
            rangeStart = max(picStart, enclosing.sourceStart)
            rangeEnd = max(rangeStart, min(picEnd, enclosing.sourceEnd))
        } else {
            rangeStart = picStart
            rangeEnd = max(picStart, picEnd)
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
            sourceTimeMilliseconds: config.kind == .click
                ? Int64(((config.sourceTime ?? anchor) * 1000.0).rounded())
                : nil,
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
            pictureRange: pictureRange,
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
