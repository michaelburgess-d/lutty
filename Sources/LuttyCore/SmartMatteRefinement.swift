import Accelerate
import CoreGraphics
import Foundation

/// Memoised matte refinery (circular EDT expand/contract -> clean black/white -> Gaussian feather -> invert)
/// at matte resolution. Uses O(N) separable Felzenszwalb-Huttenlocher Euclidean Distance Transform for organic
/// circular morphology and 16-bit grayscale output for smooth feathered mattes.
public enum SmartMatteRefinement {
    private final class Storage: @unchecked Sendable {
        let cache = NSCache<NSString, CGImage>()

        init() {
            cache.totalCostLimit = 16 * 1024 * 1024
            cache.countLimit = 32
            ModelRuntime.addMemoryPressureObserver { [weak self] _ in
                self?.cache.removeAllObjects()
            }
        }
    }

    private static let storage = Storage()

    /// Clears all cached refined mattes (also invoked automatically on system memory pressure).
    public static func clearCache() {
        storage.cache.removeAllObjects()
    }

    /// Runs `Expand/Contract → Clean Black/White → Feather → Invert` at matte resolution with memoization.
    public static func refined(_ matte: SmartMatte, _ refinement: SmartMaskRefinement) -> CGImage? {
        if refinement.isIdentity { return matte.image }
        let cacheKey = "\(matte.key)|v\(SmartMaskRefinement.algorithmVersion)|\(refinement.cacheFragment)" as NSString
        if let cached = storage.cache.object(forKey: cacheKey) {
            return cached
        }
        guard let output = refineImage(matte.image, refinement: refinement) else { return nil }
        let bytesPerPixel = max(1, output.bitsPerPixel / 8)
        storage.cache.setObject(output, forKey: cacheKey, cost: output.width * output.height * bytesPerPixel)
        return output
    }

    /// Stage 1 helper: applies only circular `Expand/Contract` with memoization so `Fine Edges` can run
    /// after morphology (`Expand/Contract → Fine Edges → Clean Black/White → Feather → Brush → Invert`).
    internal static func refinedExpandOnly(
        _ image: CGImage,
        cacheKey: String,
        expand: Double
    ) -> CGImage? {
        let clamped = expand.isFinite
            ? PictureAdjustments.clamp(expand, to: SmartMaskRefinement.expandRange) : 0
        guard clamped != 0 else { return image }
        let key = "\(cacheKey)|v\(SmartMaskRefinement.algorithmVersion)|expand:\(clamped.bitPattern)" as NSString
        if let cached = storage.cache.object(forKey: key) {
            return cached
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, var floats = extractGrayFloat(from: image) else { return nil }
        applyCircularExpandContract(&floats, width: width, height: height, expand: clamped)
        guard let out = makeGray16Image(floats: floats, width: width, height: height) else { return nil }
        storage.cache.setObject(out, forKey: key, cost: width * height * MemoryLayout<UInt16>.stride)
        return out
    }

    /// Stages 3–4 (and optional Stage 6 invert) helper used after `Fine Edges` in CPU refinement pipelines.
    internal static func refinePostGuided(
        _ image: CGImage,
        cacheKey: String,
        cleanBlack: Double,
        cleanWhite: Double,
        feather: Double,
        invert: Bool
    ) -> CGImage? {
        let cBlack = cleanBlack.isFinite ? PictureAdjustments.clamp(cleanBlack, to: SmartMaskRefinement.cleanBlackRange) : 0
        let cWhite = cleanWhite.isFinite ? PictureAdjustments.clamp(cleanWhite, to: SmartMaskRefinement.cleanWhiteRange) : 0
        let fVal = feather.isFinite ? PictureAdjustments.clamp(feather, to: SmartMaskRefinement.featherRange) : 0
        if cBlack == 0 && cWhite == 0 && fVal == 0 && !invert {
            return image
        }
        let key = "\(cacheKey)|v\(SmartMaskRefinement.algorithmVersion)|post:\(cBlack.bitPattern):\(cWhite.bitPattern):\(fVal.bitPattern):\(invert ? 1 : 0)" as NSString
        if let cached = storage.cache.object(forKey: key) {
            return cached
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, var floats = extractGrayFloat(from: image) else { return nil }
        if cBlack > 0 || cWhite > 0 {
            applyCleanLevels(&floats, cleanBlack: cBlack, cleanWhite: cWhite)
        }
        if fVal > 0 {
            applyFeather(&floats, width: width, height: height, feather: fVal)
        }
        if invert {
            for i in floats.indices {
                floats[i] = max(0, min(1, 1.0 - floats[i]))
            }
        }
        let output: CGImage? = if fVal > 0 || cBlack > 0 || cWhite > 0 || image.bitsPerComponent > 8 {
            makeGray16Image(floats: floats, width: width, height: height)
        } else {
            makeGray8Image(floats: floats, width: width, height: height)
        }
        guard let output else { return nil }
        let bytesPerPixel = max(1, output.bitsPerPixel / 8)
        storage.cache.setObject(output, forKey: key, cost: width * height * bytesPerPixel)
        return output
    }

    private static func refineImage(_ image: CGImage, refinement: SmartMaskRefinement) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        guard var floats = extractGrayFloat(from: image) else { return nil }

        // 1. Circular Expand / Contract (O(N) Euclidean Distance Transform)
        let expand = refinement.expand.isFinite
            ? PictureAdjustments.clamp(refinement.expand, to: SmartMaskRefinement.expandRange) : 0
        if expand != 0 {
            applyCircularExpandContract(&floats, width: width, height: height, expand: expand)
        }

        // 2. Clean Black / Clean White matte levels
        let cleanBlack = refinement.cleanBlack.isFinite
            ? PictureAdjustments.clamp(refinement.cleanBlack, to: SmartMaskRefinement.cleanBlackRange) : 0
        let cleanWhite = refinement.cleanWhite.isFinite
            ? PictureAdjustments.clamp(refinement.cleanWhite, to: SmartMaskRefinement.cleanWhiteRange) : 0
        if cleanBlack > 0 || cleanWhite > 0 {
            applyCleanLevels(&floats, cleanBlack: cleanBlack, cleanWhite: cleanWhite)
        }

        // 3. Feather (separable Gaussian blur in PlanarF via vImage)
        let feather = refinement.feather.isFinite
            ? PictureAdjustments.clamp(refinement.feather, to: SmartMaskRefinement.featherRange) : 0
        if feather > 0 {
            applyFeather(&floats, width: width, height: height, feather: feather)
        }

        // 4. Invert
        if refinement.invert {
            for index in floats.indices {
                floats[index] = max(0, min(1, 1.0 - floats[index]))
            }
        }

        if feather > 0 || cleanBlack > 0 || cleanWhite > 0 || expand != 0 || image.bitsPerComponent > 8 {
            return makeGray16Image(floats: floats, width: width, height: height)
        }
        return makeGray8Image(floats: floats, width: width, height: height)
    }

    // MARK: - Circular Euclidean Distance Transform (O(N) Felzenszwalb-Huttenlocher)

    /// Applies smooth circular dilation (`expand > 0`) or erosion (`expand < 0`) with anti-aliased
    /// sub-pixel Euclidean boundaries using separable O(N) Felzenszwalb-Huttenlocher EDT.
    internal static func applyCircularExpandContract(
        _ pixels: inout [Float],
        width: Int,
        height: Int,
        expand: Double
    ) {
        guard width > 0, height > 0, pixels.count == width * height, expand != 0 else { return }
        let shortEdge = Double(min(width, height))
        let radius = Float(max(0.5, abs(expand) * 0.2 * shortEdge))
        let count = width * height
        let inf: Float = 1e20

        var maxVal: Float = 0
        for v in pixels where v > maxVal { maxVal = v }
        if maxVal <= 1e-5 { return }

        // Adapt seed threshold if the matte is entirely faint semi-transparent (< 0.5).
        let threshold: Float = maxVal >= 0.5 ? 0.5 : (maxVal * 0.5)
        let peakScale: Float = maxVal >= 0.5 ? 1.0 : maxVal

        var f = [Float](repeating: inf, count: count)
        if expand > 0 {
            // Distance to foreground (`pixels >= threshold`).
            var hasForeground = false
            for i in 0..<count {
                if pixels[i] >= threshold {
                    f[i] = 0
                    hasForeground = true
                }
            }
            guard hasForeground else { return }
            let d2 = squaredEDT2D(f, width: width, height: height, inf: inf)
            for i in 0..<count {
                let sq = d2[i]
                if sq >= inf * 0.5 { continue }
                let dist = sq.squareRoot()
                let alpha = min(1.0, max(0.0, radius + 0.5 - dist)) * peakScale
                if alpha > pixels[i] {
                    pixels[i] = alpha
                }
            }
        } else {
            // Distance to background (`pixels < threshold`).
            var hasBackground = false
            for i in 0..<count {
                if pixels[i] < threshold {
                    f[i] = 0
                    hasBackground = true
                }
            }
            guard hasBackground else { return }
            let d2 = squaredEDT2D(f, width: width, height: height, inf: inf)
            for i in 0..<count {
                let sq = d2[i]
                if sq >= inf * 0.5 { continue }
                let dist = sq.squareRoot()
                let keep = min(1.0, max(0.0, dist - radius + 0.5))
                if keep < pixels[i] {
                    pixels[i] = keep
                }
            }
        }
    }

    /// Exact 2D squared Euclidean distance transform in O(width * height).
    private static func squaredEDT2D(_ seed: [Float], width: Int, height: Int, inf: Float) -> [Float] {
        let count = width * height
        var temp = [Float](repeating: inf, count: count)
        var out = [Float](repeating: inf, count: count)
        let maxDim = max(width, height)
        var v = [Int](repeating: 0, count: maxDim)
        var z = [Float](repeating: 0, count: maxDim + 1)

        // Horizontal pass: each row of `seed` -> `temp`
        seed.withUnsafeBufferPointer { seedPtr in
            temp.withUnsafeMutableBufferPointer { tempPtr in
                let sBase = seedPtr.baseAddress!
                let tBase = tempPtr.baseAddress!
                for y in 0..<height {
                    let rowOff = y * width
                    edt1D(
                        sBase.advanced(by: rowOff), stride: 1, count: width,
                        out: tBase.advanced(by: rowOff), outStride: 1,
                        inf: inf, v: &v, z: &z
                    )
                }
            }
        }

        // Vertical pass: each column of `temp` -> `out`
        temp.withUnsafeBufferPointer { tempPtr in
            out.withUnsafeMutableBufferPointer { outPtr in
                let tBase = tempPtr.baseAddress!
                let oBase = outPtr.baseAddress!
                for x in 0..<width {
                    edt1D(
                        tBase.advanced(by: x), stride: width, count: height,
                        out: oBase.advanced(by: x), outStride: width,
                        inf: inf, v: &v, z: &z
                    )
                }
            }
        }
        return out
    }

    /// Exact O(n) 1D squared Euclidean distance transform (Felzenszwalb & Huttenlocher 2012).
    /// Skips infinite (`>= inf * 0.5`) entries so parabola intersections stay exact in Float32.
    private static func edt1D(
        _ f: UnsafePointer<Float>,
        stride: Int,
        count n: Int,
        out: UnsafeMutablePointer<Float>,
        outStride: Int,
        inf: Float,
        v: inout [Int],
        z: inout [Float]
    ) {
        let infCutoff = inf * 0.5
        var firstFinite = -1
        for p in 0..<n {
            if f[p * stride] < infCutoff {
                firstFinite = p
                break
            }
        }
        guard firstFinite >= 0 else {
            for q in 0..<n { out[q * outStride] = inf }
            return
        }

        var k = 0
        v[0] = firstFinite
        z[0] = -Float.greatestFiniteMagnitude
        z[1] = Float.greatestFiniteMagnitude

        if firstFinite + 1 < n {
            for q in (firstFinite + 1)..<n {
                let fq = f[q * stride]
                if fq >= infCutoff { continue }
                let qd = Double(q)
                let qTerm = Double(fq) + qd * qd
                var s: Float
                while true {
                    let vk = v[k]
                    let vkd = Double(vk)
                    let fvk = Double(f[vk * stride])
                    s = Float((qTerm - (fvk + vkd * vkd)) / (2.0 * (qd - vkd)))
                    if s <= z[k] {
                        k -= 1
                        if k < 0 {
                            k = 0
                            break
                        }
                    } else {
                        break
                    }
                }
                k += 1
                v[k] = q
                z[k] = s
                z[k + 1] = Float.greatestFiniteMagnitude
            }
        }

        var env = 0
        for q in 0..<n {
            let qf = Float(q)
            while z[env + 1] < qf {
                env += 1
            }
            let dq = qf - Float(v[env])
            out[q * outStride] = dq * dq + f[v[env] * stride]
        }
    }

    // MARK: - Clean Black / Clean White & Gaussian Feather

    /// Applies matte black/white point clip in float `[0, 1]` space (`[cleanBlack, 1 - cleanWhite] -> [0, 1]`).
    internal static func applyCleanLevels(_ pixels: inout [Float], cleanBlack: Double, cleanWhite: Double) {
        let lo = Float(PictureAdjustments.clamp(cleanBlack.isFinite ? cleanBlack : 0, to: 0...0.999))
        let hi = Float(1.0 - PictureAdjustments.clamp(cleanWhite.isFinite ? cleanWhite : 0, to: 0...0.999))
        guard lo > 0 || hi < 1 else { return }
        if hi <= lo + 1e-4 {
            let mid = 0.5 * (lo + hi)
            for i in pixels.indices {
                pixels[i] = pixels[i] >= mid ? 1.0 : 0.0
            }
        } else {
            let invSpan = 1.0 / (hi - lo)
            for i in pixels.indices {
                let v = (pixels[i] - lo) * invSpan
                pixels[i] = v <= 0 ? 0 : (v >= 1 ? 1 : v)
            }
        }
    }

    /// Applies resolution-invariant separable Gaussian feather (`sigma = max(0.35, feather * 0.03 * shortEdge)`).
    internal static func applyFeather(_ pixels: inout [Float], width: Int, height: Int, feather: Double) {
        let clamped = feather.isFinite ? PictureAdjustments.clamp(feather, to: SmartMaskRefinement.featherRange) : 0
        guard clamped > 0, width > 0, height > 0, pixels.count == width * height else { return }
        let shortEdge = Double(min(width, height))
        let sigma = max(0.35, clamped * 0.03 * shortEdge)
        let radius = max(1, Int(ceil(3.0 * sigma)))
        let kernelLength = 2 * radius + 1
        var kernel = [Float](repeating: 0, count: kernelLength)
        let invTwoSigmaSq = 1.0 / (2.0 * sigma * sigma)
        var sum: Float = 0
        for i in -radius...radius {
            let w = Float(exp(-Double(i * i) * invTwoSigmaSq))
            kernel[i + radius] = w
            sum += w
        }
        if sum > 0 {
            for i in 0..<kernelLength { kernel[i] /= sum }
        }

        var floatMid = [Float](repeating: 0, count: pixels.count)
        var floatDst = [Float](repeating: 0, count: pixels.count)
        let floatRowBytes = width * MemoryLayout<Float>.stride
        let err: vImage_Error = pixels.withUnsafeMutableBytes { fSrc in
            floatMid.withUnsafeMutableBytes { fMid in
                floatDst.withUnsafeMutableBytes { fDst in
                    var fSrcBuf = vImage_Buffer(
                        data: fSrc.baseAddress!, height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: floatRowBytes
                    )
                    var fMidBuf = vImage_Buffer(
                        data: fMid.baseAddress!, height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: floatRowBytes
                    )
                    var fDstBuf = vImage_Buffer(
                        data: fDst.baseAddress!, height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: floatRowBytes
                    )
                    let e1 = kernel.withUnsafeBufferPointer { k in
                        vImageConvolve_PlanarF(
                            &fSrcBuf, &fMidBuf, nil, 0, 0, k.baseAddress!,
                            1, UInt32(kernelLength), 0, vImage_Flags(kvImageEdgeExtend)
                        )
                    }
                    guard e1 == kvImageNoError else { return e1 }
                    return kernel.withUnsafeBufferPointer { k in
                        vImageConvolve_PlanarF(
                            &fMidBuf, &fDstBuf, nil, 0, 0, k.baseAddress!,
                            UInt32(kernelLength), 1, 0, vImage_Flags(kvImageEdgeExtend)
                        )
                    }
                }
            }
        }
        if err == kvImageNoError {
            pixels = floatDst
        }
    }

    // MARK: - Pixel Extraction & 8-bit / 16-bit Grayscale Image Helpers

    /// Fast zero-allocation emptiness check for 8-bit or 16-bit grayscale mattes (short-circuits on first non-zero pixel).
    public static func isAllZero(_ image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return true }
        if image.alphaInfo == .none, image.colorSpace?.model == .monochrome,
           let raw = image.dataProvider?.data as Data? {
            let bpr = image.bytesPerRow
            if image.bitsPerComponent == 8, image.bitsPerPixel == 8, bpr >= width,
               raw.count >= (height - 1) * bpr + width {
                return raw.withUnsafeBytes { buf -> Bool in
                    let base = buf.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        let row = base.advanced(by: y * bpr)
                        for x in 0..<width {
                            if row[x] != 0 { return false }
                        }
                    }
                    return true
                }
            }
            if image.bitsPerComponent == 16, image.bitsPerPixel == 16, bpr >= width * 2,
               raw.count >= (height - 1) * bpr + width * 2 {
                return raw.withUnsafeBytes { buf -> Bool in
                    let base = buf.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        let row = base.advanced(by: y * bpr)
                        for x in 0..<(width * 2) {
                            if row[x] != 0 { return false }
                        }
                    }
                    return true
                }
            }
        }
        guard let bytes = extractGray8(from: image) else { return true }
        return !bytes.contains(where: { $0 != 0 })
    }

    /// Extracts normalized `[0, 1]` float grayscale pixels losslessly from an 8-bit or 16-bit `CGImage`.
    internal static func extractGrayFloat(from image: CGImage) -> [Float]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        if image.bitsPerComponent == 16, image.bitsPerPixel == 16,
           image.alphaInfo == .none, image.colorSpace?.model == .monochrome,
           let raw = image.dataProvider?.data as Data? {
            let bpr = image.bytesPerRow
            if bpr >= width * 2, raw.count >= (height - 1) * bpr + width * 2 {
                let isLittle = image.bitmapInfo.contains(.byteOrder16Little)
                    || (!image.bitmapInfo.contains(.byteOrder16Big)
                        && Int(CFByteOrderGetCurrent()) == Int(CFByteOrderLittleEndian.rawValue))
                var floats = [Float](repeating: 0, count: width * height)
                let inv65535: Float = 1.0 / 65535.0
                raw.withUnsafeBytes { src in
                    let base = src.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        let row = base.advanced(by: y * bpr)
                        let dstRow = y * width
                        for x in 0..<width {
                            let lo = UInt16(row[x * 2])
                            let hi = UInt16(row[x * 2 + 1])
                            let u16: UInt16 = isLittle ? (lo | (hi << 8)) : ((lo << 8) | hi)
                            floats[dstRow + x] = Float(u16) * inv65535
                        }
                    }
                }
                return floats
            }
        }
        guard let bytes = extractGray8(from: image) else { return nil }
        let inv255: Float = 1.0 / 255.0
        var floats = [Float](repeating: 0, count: bytes.count)
        for i in 0..<bytes.count {
            floats[i] = Float(bytes[i]) * inv255
        }
        return floats
    }

    internal static func makeGray8Image(floats: [Float], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, floats.count == width * height else { return nil }
        var bytes = [UInt8](repeating: 0, count: floats.count)
        for i in 0..<floats.count {
            let clamped = floats[i].isFinite ? min(1.0, max(0.0, floats[i])) : 0.0
            bytes[i] = UInt8((clamped * 255.0).rounded())
        }
        return SmartMatteResult.makeGray8Image(pixels: bytes, width: width, height: height)
    }

    /// Creates a 16-bit grayscale `CGImage` matching `StyleMaskCache.draw` for banding-free feathered and brushed mattes.
    internal static func makeGray16Image(floats: [Float], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, floats.count == width * height else { return nil }
        var pixels = [UInt16](repeating: 0, count: floats.count)
        for i in 0..<floats.count {
            let clamped = floats[i].isFinite ? min(1.0, max(0.0, floats[i])) : 0.0
            pixels[i] = UInt16((clamped * 65535.0).rounded())
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let byteOrder: CGBitmapInfo = (Int(CFByteOrderGetCurrent()) == Int(CFByteOrderLittleEndian.rawValue))
            ? .byteOrder16Little : .byteOrder16Big
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | byteOrder.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 16,
            bytesPerRow: width * MemoryLayout<UInt16>.stride,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func extractGray8(from image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        if image.bitsPerComponent == 8, image.bitsPerPixel == 8,
           image.alphaInfo == .none, image.colorSpace?.model == .monochrome,
           let raw = image.dataProvider?.data as Data? {
            let bytesPerRow = image.bytesPerRow
            if bytesPerRow == width, raw.count >= width * height {
                return [UInt8](raw.prefix(width * height))
            }
            if bytesPerRow >= width, raw.count >= (height - 1) * bytesPerRow + width {
                var pixels = [UInt8](repeating: 0, count: width * height)
                raw.withUnsafeBytes { src in
                    let base = src.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        let row = base.advanced(by: y * bytesPerRow)
                        pixels.withUnsafeMutableBufferPointer { dst in
                            dst.baseAddress!.advanced(by: y * width).update(from: row, count: width)
                        }
                    }
                }
                return pixels
            }
        }
        if image.bitsPerComponent == 16, image.bitsPerPixel == 16,
           image.alphaInfo == .none, image.colorSpace?.model == .monochrome,
           let raw = image.dataProvider?.data as Data? {
            let bpr = image.bytesPerRow
            if bpr >= width * 2, raw.count >= (height - 1) * bpr + width * 2 {
                let isLittle = image.bitmapInfo.contains(.byteOrder16Little)
                    || (!image.bitmapInfo.contains(.byteOrder16Big)
                        && Int(CFByteOrderGetCurrent()) == Int(CFByteOrderLittleEndian.rawValue))
                var pixels = [UInt8](repeating: 0, count: width * height)
                raw.withUnsafeBytes { src in
                    let base = src.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        let row = base.advanced(by: y * bpr)
                        let dstRow = y * width
                        for x in 0..<width {
                            let lo = UInt16(row[x * 2])
                            let hi = UInt16(row[x * 2 + 1])
                            let u16: UInt16 = isLittle ? (lo | (hi << 8)) : ((lo << 8) | hi)
                            pixels[dstRow + x] = UInt8((UInt32(u16) * 255 + 32767) / 65535)
                        }
                    }
                }
                return pixels
            }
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
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }
}
