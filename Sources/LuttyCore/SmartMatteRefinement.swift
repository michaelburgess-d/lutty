import Accelerate
import CoreGraphics
import Foundation

/// Memoised CPU matte refinery (expand -> feather -> invert) at matte resolution using vImage.
/// Running on CPU keeps the refined bytes identical across every Core Image context.
public enum SmartMatteRefinement {
    private final class Storage: @unchecked Sendable {
        let cache = NSCache<NSString, CGImage>()

        init() {
            cache.totalCostLimit = 16 * 1024 * 1024
            cache.countLimit = 32
        }
    }

    private static let storage = Storage()

    public static func refined(_ matte: SmartMatte, _ refinement: SmartMaskRefinement) -> CGImage? {
        if refinement.isIdentity { return matte.image }
        let cacheKey = "\(matte.key)|v\(SmartMaskRefinement.algorithmVersion)|\(refinement.cacheFragment)" as NSString
        if let cached = storage.cache.object(forKey: cacheKey) {
            return cached
        }
        guard let output = refineImage(matte.image, refinement: refinement) else { return nil }
        storage.cache.setObject(output, forKey: cacheKey, cost: output.width * output.height)
        return output
    }

    private static func refineImage(_ image: CGImage, refinement: SmartMaskRefinement) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        guard var pixels = extractGray8(from: image) else { return nil }
        let shortEdge = Double(min(width, height))

        // 1. Expand / Contract (dilate or erode)
        let expand = refinement.expand.isFinite
            ? PictureAdjustments.clamp(refinement.expand, to: SmartMaskRefinement.expandRange) : 0
        if expand != 0 {
            let radius = max(1, Int((abs(expand) * 0.2 * shortEdge).rounded()))
            let kernelSize = vImagePixelCount(2 * radius + 1)
            var output = [UInt8](repeating: 0, count: pixels.count)
            let err = pixels.withUnsafeMutableBytes { srcBytes in
                output.withUnsafeMutableBytes { dstBytes -> vImage_Error in
                    var srcBuf = vImage_Buffer(
                        data: srcBytes.baseAddress!,
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: width
                    )
                    var dstBuf = vImage_Buffer(
                        data: dstBytes.baseAddress!,
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: width
                    )
                    if expand > 0 {
                        return vImageMax_Planar8(&srcBuf, &dstBuf, nil, 0, 0, kernelSize, kernelSize,
                                                 vImage_Flags(kvImageNoFlags))
                    } else {
                        return vImageMin_Planar8(&srcBuf, &dstBuf, nil, 0, 0, kernelSize, kernelSize,
                                                 vImage_Flags(kvImageNoFlags))
                    }
                }
            }
            if err == kvImageNoError {
                pixels = output
            }
        }

        // 2. Feather (separable Gaussian blur in PlanarF on CPU via vImage)
        let feather = refinement.feather.isFinite
            ? PictureAdjustments.clamp(refinement.feather, to: SmartMaskRefinement.featherRange) : 0
        if feather > 0 {
            let sigma = max(0.35, feather * 0.03 * shortEdge)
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

            var floatSrc = [Float](repeating: 0, count: pixels.count)
            var floatMid = [Float](repeating: 0, count: pixels.count)
            var floatDst = [Float](repeating: 0, count: pixels.count)
            var blurred = [UInt8](repeating: 0, count: pixels.count)

            let floatRowBytes = width * MemoryLayout<Float>.stride
            let err: vImage_Error = pixels.withUnsafeMutableBytes { u8Src in
                floatSrc.withUnsafeMutableBytes { fSrc in
                    floatMid.withUnsafeMutableBytes { fMid in
                        floatDst.withUnsafeMutableBytes { fDst in
                            blurred.withUnsafeMutableBytes { u8Dst in
                                var u8SrcBuf = vImage_Buffer(data: u8Src.baseAddress!, height: vImagePixelCount(height),
                                                             width: vImagePixelCount(width), rowBytes: width)
                                var fSrcBuf = vImage_Buffer(data: fSrc.baseAddress!, height: vImagePixelCount(height),
                                                            width: vImagePixelCount(width), rowBytes: floatRowBytes)
                                var fMidBuf = vImage_Buffer(data: fMid.baseAddress!, height: vImagePixelCount(height),
                                                            width: vImagePixelCount(width), rowBytes: floatRowBytes)
                                var fDstBuf = vImage_Buffer(data: fDst.baseAddress!, height: vImagePixelCount(height),
                                                            width: vImagePixelCount(width), rowBytes: floatRowBytes)
                                var u8DstBuf = vImage_Buffer(data: u8Dst.baseAddress!, height: vImagePixelCount(height),
                                                             width: vImagePixelCount(width), rowBytes: width)

                                let e1 = vImageConvert_Planar8toPlanarF(&u8SrcBuf, &fSrcBuf, 1.0, 0.0, vImage_Flags(kvImageNoFlags))
                                guard e1 == kvImageNoError else { return e1 }
                                let e2 = kernel.withUnsafeBufferPointer { k in
                                    vImageConvolve_PlanarF(&fSrcBuf, &fMidBuf, nil, 0, 0, k.baseAddress!,
                                                           1, UInt32(kernelLength), 0, vImage_Flags(kvImageEdgeExtend))
                                }
                                guard e2 == kvImageNoError else { return e2 }
                                let e3 = kernel.withUnsafeBufferPointer { k in
                                    vImageConvolve_PlanarF(&fMidBuf, &fDstBuf, nil, 0, 0, k.baseAddress!,
                                                           UInt32(kernelLength), 1, 0, vImage_Flags(kvImageEdgeExtend))
                                }
                                guard e3 == kvImageNoError else { return e3 }
                                return vImageConvert_PlanarFtoPlanar8(&fDstBuf, &u8DstBuf, 1.0, 0.0, vImage_Flags(kvImageNoFlags))
                            }
                        }
                    }
                }
            }
            if err == kvImageNoError {
                pixels = blurred
            }
        }

        // 3. Invert
        if refinement.invert {
            for index in pixels.indices {
                pixels[index] = 255 &- pixels[index]
            }
        }

        return SmartMatteResult.makeGray8Image(pixels: pixels, width: width, height: height)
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
