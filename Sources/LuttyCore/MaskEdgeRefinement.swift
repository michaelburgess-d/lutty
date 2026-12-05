import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import simd

/// Stage 2–3 smart-mask edge refinement (CPU Guided Filter) and brush-over-smart-mask compositing.
/// Runs on CPU in matte coordinates so preview and export produce identical pixels across every CIContext.
public enum MaskEdgeRefinement {
    private final class Storage: @unchecked Sendable {
        let refinedCache = NSCache<NSString, CGImage>()
        let compositeCache = NSCache<NSString, CompositeEntry>()

        init() {
            refinedCache.totalCostLimit = 24 * 1024 * 1024
            refinedCache.countLimit = 48
            compositeCache.totalCostLimit = 16 * 1024 * 1024
            compositeCache.countLimit = 32
        }
    }

    private final class CompositeEntry {
        let strokes: [StyleBrushStroke]
        let bitmap: CGImage

        init(strokes: [StyleBrushStroke], bitmap: CGImage) {
            self.strokes = strokes
            self.bitmap = bitmap
        }
    }

    private static let storage = Storage()
    private static let guideContext = CIContext(options: [
        .workingColorSpace: GradeEngine.sRGB,
        .outputColorSpace: GradeEngine.sRGB,
        .cacheIntermediates: false,
    ])

    /// Fast deterministic 64-bit FNV-1a content digest for cache-keying luminance guide pixels.
    public static func contentDigest(of bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    /// Applies the full Plan 10 refinement pipeline and returns both the refined matte and a cache tag
    /// that includes the guide luminance content digest when `fineEdges == true`.
    public static func refinedWithTag(
        _ matteImage: CGImage,
        cacheKey: String,
        refinement: SmartMaskRefinement,
        guide: CGImage? = nil
    ) -> (image: CGImage, cacheTag: String)? {
        if refinement.isIdentity { return (matteImage, cacheKey) }

        if !refinement.fineEdges || guide == nil {
            let synthetic = SmartMatte(key: cacheKey, image: matteImage, instanceCount: 1, coverage: 0.5, isEmpty: false)
            guard let out = SmartMatteRefinement.refined(synthetic, refinement) else { return nil }
            return (out, "\(cacheKey)|v\(SmartMaskRefinement.algorithmVersion)|\(refinement.cacheFragment)")
        }

        guard let guide,
              let guideBytes = extractLuminance(from: guide, width: matteImage.width, height: matteImage.height) else {
            return nil
        }
        let digestHex = String(contentDigest(of: guideBytes), radix: 16)
        let fullTag = "\(cacheKey)|v\(SmartMaskRefinement.algorithmVersion)|\(refinement.cacheFragment)|g:\(matteImage.width)x\(matteImage.height):\(digestHex)"
        let key = fullTag as NSString
        if let cached = storage.refinedCache.object(forKey: key) {
            return (cached, fullTag)
        }

        guard let guided = applyGuidedFilter(to: matteImage, guideBytes: guideBytes) else { return nil }

        var remaining = refinement
        remaining.fineEdges = false
        let output: CGImage
        if remaining.isIdentity {
            output = guided
        } else {
            let temp = SmartMatte(key: "\(cacheKey)|guided:\(digestHex)", image: guided, instanceCount: 1, coverage: 0.5, isEmpty: false)
            guard let post = SmartMatteRefinement.refined(temp, remaining) else { return nil }
            output = post
        }
        storage.refinedCache.setObject(output, forKey: key, cost: output.width * output.height)
        return (output, fullTag)
    }

    /// Applies the full Plan 10 refinement pipeline:
    /// 1. Guided filter (`fineEdges == true` when `guide` is provided)
    /// 2. Expand / Contract (`vImage` morphology)
    /// 3. Feather (`vImage` Gaussian)
    /// 4. Invert
    /// When `fineEdges == false`, delegates directly to `SmartMatteRefinement` for 100% Stage 1 parity.
    public static func refined(
        _ matteImage: CGImage,
        cacheKey: String,
        refinement: SmartMaskRefinement,
        guide: CGImage? = nil
    ) -> CGImage? {
        refinedWithTag(matteImage, cacheKey: cacheKey, refinement: refinement, guide: guide)?.image
    }

    /// Convenience overload taking a `SmartMatte`.
    public static func refined(
        _ matte: SmartMatte,
        _ refinement: SmartMaskRefinement,
        guide: CGImage? = nil
    ) -> CGImage? {
        refined(matte.image, cacheKey: matte.key, refinement: refinement, guide: guide)
    }

    /// Renders a deterministic luminance guide `CGImage` matching `(width, height)` from a source `CIImage`.
    public static func makeGuideImage(from source: CIImage, width: Int, height: Int) -> CGImage? {
        let extent = source.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0,
              width > 0, height > 0 else { return nil }
        let aligned = extent.origin == .zero
            ? source
            : source.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaleX = CGFloat(width) / extent.width
        let scaleY = CGFloat(height) / extent.height
        let sized = aligned.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        return guideContext.createCGImage(
            sized,
            from: CGRect(x: 0, y: 0, width: width, height: height),
            format: .L8,
            colorSpace: CGColorSpaceCreateDeviceGray()
        )
    }

    /// Fast O(N) CPU Guided Filter (He et al.) using source luminance as guide.
    /// Radius scales with matte short edge in `[4, 8]` px; `epsilon = 1e-3`.
    public static func applyGuidedFilter(
        to matte: CGImage,
        guide: CGImage,
        radius overrideRadius: Int? = nil,
        epsilon: Float = 1e-3
    ) -> CGImage? {
        let width = matte.width
        let height = matte.height
        guard width > 0, height > 0,
              let guideBytes = extractLuminance(from: guide, width: width, height: height) else {
            return nil
        }
        return applyGuidedFilter(to: matte, guideBytes: guideBytes, radius: overrideRadius, epsilon: epsilon)
    }

    private static func applyGuidedFilter(
        to matte: CGImage,
        guideBytes: [UInt8],
        radius overrideRadius: Int? = nil,
        epsilon: Float = 1e-3
    ) -> CGImage? {
        let width = matte.width
        let height = matte.height
        guard width > 0, height > 0,
              guideBytes.count == width * height,
              let matteBytes = SmartMatteRefinement.extractGray8(from: matte) else {
            return nil
        }

        let shortEdge = min(width, height)
        let defaultRadius = max(4, min(8, Int((Double(shortEdge) * 0.01).rounded())))
        let radius = max(1, min(overrideRadius ?? defaultRadius, max(1, shortEdge / 2)))
        let count = width * height
        let inv255: Float = 1.0 / 255.0

        var p = [Float](repeating: 0, count: count)
        var I = [Float](repeating: 0, count: count)
        for i in 0..<count {
            p[i] = Float(matteBytes[i]) * inv255
            I[i] = Float(guideBytes[i]) * inv255
        }

        var II = [Float](repeating: 0, count: count)
        var Ip = [Float](repeating: 0, count: count)
        vDSP_vmul(I, 1, I, 1, &II, 1, vDSP_Length(count))
        vDSP_vmul(I, 1, p, 1, &Ip, 1, vDSP_Length(count))

        var scratch = [Float](repeating: 0, count: count)
        let meanI = boxMean(I, width: width, height: height, radius: radius, scratch: &scratch)
        let meanP = boxMean(p, width: width, height: height, radius: radius, scratch: &scratch)
        let corrI = boxMean(II, width: width, height: height, radius: radius, scratch: &scratch)
        let corrIp = boxMean(Ip, width: width, height: height, radius: radius, scratch: &scratch)

        var a = [Float](repeating: 0, count: count)
        var b = [Float](repeating: 0, count: count)
        let eps = max(1e-6, epsilon)
        for i in 0..<count {
            let mI = meanI[i]
            let mP = meanP[i]
            let varI = max(0, corrI[i] - mI * mI)
            let covIp = corrIp[i] - mI * mP
            let ai = covIp / (varI + eps)
            a[i] = ai
            b[i] = mP - ai * mI
        }

        let meanA = boxMean(a, width: width, height: height, radius: radius, scratch: &scratch)
        let meanB = boxMean(b, width: width, height: height, radius: radius, scratch: &scratch)

        var outBytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            let q = meanA[i] * I[i] + meanB[i]
            let clamped = q.isFinite ? min(1.0, max(0.0, q)) : 0.0
            outBytes[i] = UInt8((clamped * 255.0).rounded())
        }
        return SmartMatteResult.makeGray8Image(pixels: outBytes, width: width, height: height)
    }

    /// Replays brush refinement strokes in authoring order over a refined smart matte (Plan 10:183):
    /// - Paint (`erases == false`): `m' = m + c * (1 - m)`
    /// - Erase (`erases == true`):  `m' = m * (1 - c)`
    /// Untouched pixels are preserved verbatim within `±1/255`.
    public static func compositeBrushStrokes(
        _ strokes: [StyleBrushStroke],
        over baseMatte: CGImage,
        cacheKey: String
    ) -> CGImage? {
        guard !strokes.isEmpty else { return baseMatte }
        let width = baseMatte.width
        let height = baseMatte.height
        guard width > 0, height > 0 else { return nil }

        let key = "\(cacheKey)/\(width)x\(height)" as NSString
        if let cached = storage.compositeCache.object(forKey: key), cached.strokes == strokes {
            return cached.bitmap
        }

        guard let baseBytes = SmartMatteRefinement.extractGray8(from: baseMatte) else { return nil }
        var mask = [Float](repeating: 0, count: width * height)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<baseBytes.count {
            mask[i] = Float(baseBytes[i]) * inv255
        }

        let shortEdge = Double(min(width, height))
        for stroke in strokes {
            guard stroke.radius.isFinite, stroke.radius > 0 else { continue }
            let points: [SIMD2<Float>] = stroke.points.compactMap { point in
                guard point.x.isFinite, point.y.isFinite else { return nil }
                let x = PictureAdjustments.clamp(point.x, to: 0...1)
                let y = PictureAdjustments.clamp(point.y, to: 0...1)
                // CGImage row 0 is top; StyleBrushStroke y=0 is bottom (matching StyleMaskCache.draw).
                return SIMD2(Float(x * Double(width)), Float((1.0 - y) * Double(height)))
            }
            guard let first = points.first else { continue }

            let radius = Float(min(0.5, stroke.radius) * shortEdge)
            let hardness = Float(PictureAdjustments.clamp(stroke.hardness, to: 0...1))
            let feather = Float(PictureAdjustments.clamp(stroke.feather ?? 0, to: 0...1))
            let core = radius * hardness
            let edge = max(0.5, radius * (1 + feather))
            let inner = min(core, max(0, edge - 0.5))
            let outer = max(edge, inner + 1)
            let innerSquared = inner * inner
            let outerSquared = outer * outer

            func columns(_ lower: Float, _ upper: Float) -> ClosedRange<Int> {
                max(0, Int(floor(lower - outer)))...min(width - 1, Int(ceil(upper + outer)))
            }
            func rows(_ lower: Float, _ upper: Float) -> ClosedRange<Int> {
                max(0, Int(floor(lower - outer)))...min(height - 1, Int(ceil(upper + outer)))
            }

            var lower = first
            var upper = first
            for point in points.dropFirst() {
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
            let columnsInStroke = columns(lower.x, upper.x)
            let rowsInStroke = rows(lower.y, upper.y)
            let boxWidth = columnsInStroke.count
            let firstColumn = columnsInStroke.lowerBound
            let firstRow = rowsInStroke.lowerBound
            var distances = [Float](repeating: outerSquared, count: boxWidth * rowsInStroke.count)

            var start = first
            for end in points.count == 1 ? points[...] : points.dropFirst() {
                let segment = end - start
                let lengthSquared = simd_length_squared(segment)
                let inverseLengthSquared = lengthSquared > 1e-8 ? 1 / lengthSquared : 0
                let segmentColumns = columns(min(start.x, end.x), max(start.x, end.x))
                let segmentRows = rows(min(start.y, end.y), max(start.y, end.y))
                for row in segmentRows {
                    let rowOffset = (row - firstRow) * boxWidth
                    for column in segmentColumns {
                        let index = rowOffset + column - firstColumn
                        if distances[index] <= innerSquared { continue }
                        let offset = SIMD2(Float(column) + 0.5, Float(row) + 0.5) - start
                        let t = min(1, max(0, simd_dot(offset, segment) * inverseLengthSquared))
                        let distanceSquared = simd_length_squared(offset - t * segment)
                        distances[index] = min(distances[index], distanceSquared)
                    }
                }
                start = end
            }

            let inverseSpan = 1 / (outer - inner)
            for row in rowsInStroke {
                let distanceRow = (row - firstRow) * boxWidth
                for column in columnsInStroke {
                    let distanceSquared = distances[distanceRow + column - firstColumn]
                    if distanceSquared >= outerSquared { continue }
                    let t = max(0, (distanceSquared.squareRoot() - inner) * inverseSpan)
                    let coverage = 1 - t * t * (3 - 2 * t)
                    let index = row * width + column
                    let current = mask[index]
                    if stroke.erases {
                        mask[index] = current * (1.0 - coverage)
                    } else {
                        mask[index] = current + coverage * (1.0 - current)
                    }
                }
            }
        }

        var outBytes = [UInt8](repeating: 0, count: width * height)
        for i in 0..<mask.count {
            let clamped = min(1.0, max(0.0, mask[i]))
            outBytes[i] = UInt8((clamped * 255.0).rounded())
        }
        guard let result = SmartMatteResult.makeGray8Image(pixels: outBytes, width: width, height: height) else {
            return nil
        }
        storage.compositeCache.setObject(
            CompositeEntry(strokes: strokes, bitmap: result),
            forKey: key,
            cost: width * height
        )
        return result
    }

    // MARK: - Separable O(N) Box Filter & Guide Extraction

    private static func extractLuminance(from image: CGImage, width: Int, height: Int) -> [UInt8]? {
        if image.width == width && image.height == height,
           let direct = SmartMatteRefinement.extractGray8(from: image) {
            return direct
        }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { dst -> Bool in
            guard let context = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    /// Separable O(N) box mean with edge-clamp boundary handling.
    private static func boxMean(_ input: [Float], width: Int, height: Int, radius: Int, scratch: inout [Float]) -> [Float] {
        var output = [Float](repeating: 0, count: width * height)
        let window = Float(2 * radius + 1)
        let invWindow = 1.0 / window

        // Horizontal pass: input -> scratch
        for y in 0..<height {
            let row = y * width
            var acc: Float = 0
            for dx in -radius...radius {
                let x = min(width - 1, max(0, dx))
                acc += input[row + x]
            }
            scratch[row] = acc * invWindow
            if width > 1 {
                for x in 1..<width {
                    let removeX = max(0, x - radius - 1)
                    let addX = min(width - 1, x + radius)
                    acc += input[row + addX] - input[row + removeX]
                    scratch[row + x] = acc * invWindow
                }
            }
        }

        // Vertical pass: scratch -> output
        for x in 0..<width {
            var acc: Float = 0
            for dy in -radius...radius {
                let y = min(height - 1, max(0, dy))
                acc += scratch[y * width + x]
            }
            output[x] = acc * invWindow
            if height > 1 {
                for y in 1..<height {
                    let removeY = max(0, y - radius - 1)
                    let addY = min(height - 1, y + radius)
                    acc += scratch[addY * width + x] - scratch[removeY * width + x]
                    output[y * width + x] = acc * invWindow
                }
            }
        }

        return output
    }
}
