import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Reads camera-captured auxiliary depth or disparity maps embedded inside iPhone / ImageIO photos (Plan 94).
/// Maps are oriented with the primary picture (honoring EXIF orientation) and normalized to Plan 11's
/// `UInt16` convention (`0 = near`, `65535 = far`).
package struct ImageIODepthProvider: Sendable {
    package static let disparityModelID = "apple.imageio.auxiliary.disparity"
    package static let depthModelID = "apple.imageio.auxiliary.depth"

    private static let renderContext = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .cacheIntermediates: false,
    ])

    package enum AuxiliaryKind: String, Sendable {
        case disparity
        case depth

        package var auxiliaryKey: CFString {
            switch self {
            case .disparity: kCGImageAuxiliaryDataTypeDisparity
            case .depth: kCGImageAuxiliaryDataTypeDepth
            }
        }

        package var ciImageOption: CIImageOption {
            switch self {
            case .disparity: .auxiliaryDisparity
            case .depth: .auxiliaryDepth
            }
        }

        package var modelID: String {
            switch self {
            case .disparity: ImageIODepthProvider.disparityModelID
            case .depth: ImageIODepthProvider.depthModelID
            }
        }
    }

    package init() {}

    /// Returns the preferred camera auxiliary depth kind present on `source` (`disparity` preferred over `depth`),
    /// or `nil` for videos and files without embedded depth data.
    package func availableDepthKind(for source: URL) -> AuxiliaryKind? {
        guard !GradeEngine.isVideo(source),
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            return nil
        }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, primaryIndex, kCGImageAuxiliaryDataTypeDisparity) != nil {
            return .disparity
        }
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, primaryIndex, kCGImageAuxiliaryDataTypeDepth) != nil {
            return .depth
        }
        return nil
    }

    /// True if `source` carries an ImageIO auxiliary disparity or depth map.
    package func hasAuxiliaryDepth(for source: URL) -> Bool {
        availableDepthKind(for: source) != nil
    }

    /// Extracts an embedded camera auxiliary disparity or depth map, applies EXIF orientation matching `openStill`,
    /// scales to `targetSize` (or keeps native oriented size when `targetSize == nil`), and normalizes to
    /// `UInt16` `[0, 65535]` where `0 = near` and `65535 = far`.
    package func depth(source: URL, targetSize: CGSize? = nil) -> DepthInferenceResult? {
        guard !GradeEngine.isVideo(source),
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            return nil
        }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        let primaryProps = CGImageSourceCopyPropertiesAtIndex(imageSource, primaryIndex, nil) as? [CFString: Any]
        let exifOrientation = (primaryProps?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1

        let candidates: [AuxiliaryKind] = [.disparity, .depth]
        for kind in candidates {
            guard let auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                imageSource, primaryIndex, kind.auxiliaryKey
            ) as? [CFString: Any] else {
                continue
            }

            let oriented: CIImage
            if let direct = Self.decodeAuxiliaryDictionary(auxDict, kind: kind, exifOrientation: exifOrientation) {
                // Direct decode preserves exact Float16/Float32 disparity/depth values without tone clamping.
                oriented = direct
            } else if let ciAux = CIImage(contentsOf: source, options: [
                kind.ciImageOption: true,
                .applyOrientationProperty: true,
            ]), !ciAux.extent.isEmpty, !ciAux.extent.isInfinite {
                oriented = ciAux
            } else {
                continue
            }

            let extent = oriented.extent
            guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0 else {
                continue
            }
            let outWidth = targetSize.map { max(1, Int($0.width.rounded())) } ?? max(1, Int(extent.width.rounded()))
            let outHeight = targetSize.map { max(1, Int($0.height.rounded())) } ?? max(1, Int(extent.height.rounded()))

            guard let floats = Self.renderFloat32(oriented, targetWidth: outWidth, targetHeight: outHeight) else {
                continue
            }
            let normalized = Self.normalizeToNearFar(floats, kind: kind)
            return DepthInferenceResult(
                pixels: normalized.pixels,
                rawInverseDepth: normalized.inverseDepth,
                width: outWidth,
                height: outHeight,
                origin: .cameraAuxiliary,
                modelID: kind.modelID
            )
        }
        return nil
    }

    // MARK: - Direct Auxiliary Data Decode & Normalization

    /// Decodes the raw ImageIO auxiliary dictionary into an oriented float `CIImage` (values in R channel).
    package static func decodeAuxiliaryDictionary(
        _ info: [CFString: Any],
        kind: AuxiliaryKind,
        exifOrientation: Int32
    ) -> CIImage? {
        guard let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
              let desc = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
              let width = (desc[kCGImagePropertyWidth] as? NSNumber)?.intValue,
              let height = (desc[kCGImagePropertyHeight] as? NSNumber)?.intValue,
              let bytesPerRow = (desc[kCGImagePropertyBytesPerRow] as? NSNumber)?.intValue,
              width > 0, height > 0, bytesPerRow > 0 else {
            return nil
        }

        let pixelFormat = (desc[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value ?? 0
        var floats = [Float](repeating: 0, count: width * height)

        switch pixelFormat {
        case kCVPixelFormatType_DisparityFloat16,
             kCVPixelFormatType_DepthFloat16,
             kCVPixelFormatType_OneComponent16Half:
            let minRow = width * MemoryLayout<UInt16>.stride
            guard bytesPerRow >= minRow, data.count >= (height - 1) * bytesPerRow + minRow else { return nil }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for y in 0..<height {
                    let src = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float16.self)
                    let dstRow = y * width
                    for x in 0..<width {
                        let v = Float(src[x])
                        floats[dstRow + x] = v.isFinite ? v : .nan
                    }
                }
            }

        case kCVPixelFormatType_DisparityFloat32,
             kCVPixelFormatType_DepthFloat32,
             kCVPixelFormatType_OneComponent32Float:
            let minRow = width * MemoryLayout<Float>.stride
            guard bytesPerRow >= minRow, data.count >= (height - 1) * bytesPerRow + minRow else { return nil }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for y in 0..<height {
                    let src = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                    let dstRow = y * width
                    for x in 0..<width {
                        let v = src[x]
                        floats[dstRow + x] = v.isFinite ? v : .nan
                    }
                }
            }

        case kCVPixelFormatType_OneComponent16:
            let minRow = width * MemoryLayout<UInt16>.stride
            guard bytesPerRow >= minRow, data.count >= (height - 1) * bytesPerRow + minRow else { return nil }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for y in 0..<height {
                    let src = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                    let dstRow = y * width
                    for x in 0..<width {
                        floats[dstRow + x] = Float(src[x]) / 65535.0
                    }
                }
            }

        case kCVPixelFormatType_OneComponent8:
            guard bytesPerRow >= width, data.count >= (height - 1) * bytesPerRow + width else { return nil }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for y in 0..<height {
                    let src = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                    let dstRow = y * width
                    for x in 0..<width {
                        floats[dstRow + x] = Float(src[x]) / 255.0
                    }
                }
            }

        default:
            return nil
        }

        // Replace NaN / non-finite pixels (and `<= 0` for depth) with the far percentile before geometric
        // orientation/resampling so invalid/sky/out-of-range pixels map to `far` and never propagate NaNs.
        let valid = floats.filter { v in
            guard v.isFinite else { return false }
            return kind == .depth ? v > 0 : true
        }
        let fallback: Float
        if valid.isEmpty {
            fallback = kind == .depth ? 1.0 : 0.0
        } else {
            let sorted = valid.sorted()
            let percentile: Float = (kind == .depth) ? 0.98 : 0.02
            let idx = max(0, min(sorted.count - 1, Int((Float(sorted.count - 1) * percentile).rounded())))
            fallback = sorted[idx]
        }
        for i in floats.indices {
            let v = floats[i]
            if !v.isFinite || (kind == .depth && v <= 0) {
                floats[i] = fallback
            }
        }

        let bitmapData = floats.withUnsafeBytes { Data($0) }
        let base = CIImage(
            bitmapData: bitmapData,
            bytesPerRow: width * MemoryLayout<Float>.stride,
            size: CGSize(width: width, height: height),
            format: .Rf,
            colorSpace: nil
        )
        if exifOrientation >= 1 && exifOrientation <= 8 && exifOrientation != 1 {
            return base.oriented(forExifOrientation: exifOrientation)
        }
        return base
    }

    private static func renderFloat32(_ image: CIImage, targetWidth: Int, targetHeight: Int) -> [Float]? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0 else { return nil }
        let aligned = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaleX = CGFloat(targetWidth) / extent.width
        let scaleY = CGFloat(targetHeight) / extent.height
        let sized: CIImage
        if abs(scaleX - 1) > 1e-4 || abs(scaleY - 1) > 1e-4 {
            sized = aligned.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        } else {
            sized = aligned.cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        }

        var pixels = [Float](repeating: 0, count: targetWidth * targetHeight)
        pixels.withUnsafeMutableBytes { dst in
            renderContext.render(
                sized,
                toBitmap: dst.baseAddress!,
                rowBytes: targetWidth * MemoryLayout<Float>.stride,
                bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
                format: .Rf,
                colorSpace: nil
            )
        }
        return pixels
    }

    /// Normalizes raw camera disparity (higher = near) or depth (higher = far) into Plan 11's
    /// `UInt16` near-to-far range (`0 = near`, `65535 = far`).
    package static func normalizeToNearFar(_ raw: [Float], kind: AuxiliaryKind) -> (pixels: [UInt16], inverseDepth: [Float]) {
        let count = raw.count
        guard count > 0 else { return ([], []) }

        var valid: [Float] = []
        valid.reserveCapacity(count)
        for v in raw where v.isFinite {
            if kind == .depth && v <= 0 { continue }
            valid.append(v)
        }
        guard !valid.isEmpty else {
            return ([UInt16](repeating: 32768, count: count), [Float](repeating: 0.5, count: count))
        }
        valid.sort()
        let loIdx = Int((Float(valid.count - 1) * 0.02).rounded())
        let hiIdx = Int((Float(valid.count - 1) * 0.98).rounded())
        let lo = valid[max(0, min(valid.count - 1, loIdx))]
        let hi = valid[max(0, min(valid.count - 1, hiIdx))]
        let span = max(1e-6, hi - lo)
        let invSpan = 1.0 / span

        var pixels = [UInt16](repeating: 0, count: count)
        var inverseDepth = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let v = raw[i]
            let safeV: Float = if !v.isFinite || (kind == .depth && v <= 0) {
                kind == .disparity ? lo : hi
            } else {
                v
            }
            let t = min(1.0, max(0.0, (safeV - lo) * invSpan))
            // Disparity: larger values are closer -> d = 1 - t (0 = near, 1 = far).
            // Depth: larger values are farther -> d = t (0 = near, 1 = far).
            let d: Float = (kind == .disparity) ? (1.0 - t) : t
            pixels[i] = UInt16((d * 65535.0).rounded())
            inverseDepth[i] = 1.0 - d
        }
        return (pixels, inverseDepth)
    }
}
