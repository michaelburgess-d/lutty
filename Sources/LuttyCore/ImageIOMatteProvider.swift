import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Reads camera-captured portrait and semantic segmentation mattes embedded inside iPhone/ImageIO photos (Plan 94).
/// Mattes are oriented with the primary picture and scaled to `targetSize` in oriented, uncropped source space.
package struct ImageIOMatteProvider: Sendable {
    package static let modelIDPrefix = "apple.imageio.auxiliary"
    private static let renderContext = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .cacheIntermediates: false,
    ])

    package init() {}

    /// Maps a `SmartMaskKind` to its ImageIO auxiliary data key.
    package static func auxiliaryKey(for kind: SmartMaskKind) -> CFString? {
        switch kind {
        case .person:
            return kCGImageAuxiliaryDataTypePortraitEffectsMatte
        case .cameraHair:
            return kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte
        case .cameraSkin:
            return kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte
        case .cameraSky:
            return kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte
        default:
            return nil
        }
    }

    package static func ciImageOption(for kind: SmartMaskKind) -> CIImageOption? {
        switch kind {
        case .person:
            return .auxiliaryPortraitEffectsMatte
        case .cameraHair:
            return .auxiliarySemanticSegmentationHairMatte
        case .cameraSkin:
            return .auxiliarySemanticSegmentationSkinMatte
        case .cameraSky:
            return .auxiliarySemanticSegmentationSkyMatte
        default:
            return nil
        }
    }

    package static func modelID(for kind: SmartMaskKind) -> String {
        switch kind {
        case .person: "\(modelIDPrefix).portrait-effects-matte"
        case .cameraHair: "\(modelIDPrefix).hair-matte"
        case .cameraSkin: "\(modelIDPrefix).skin-matte"
        case .cameraSky: "\(modelIDPrefix).sky-matte"
        default: "\(modelIDPrefix).\(kind.rawValue)"
        }
    }

    /// Inspects a still file via ImageIO and returns all available camera auxiliary matte kinds in display order.
    /// Returns `[]` for videos or files without ImageIO auxiliary mattes.
    package func availableMattes(for source: URL) -> [SmartMaskKind] {
        guard !GradeEngine.isVideo(source),
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            return []
        }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        let candidates: [SmartMaskKind] = [.person, .cameraHair, .cameraSkin, .cameraSky]
        var found: [SmartMaskKind] = []
        for kind in candidates {
            guard let auxKey = Self.auxiliaryKey(for: kind) else { continue }
            if CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, primaryIndex, auxKey) != nil {
                found.append(kind)
            }
        }
        return found
    }

    /// Extracts an embedded camera auxiliary matte for `kind`, applying primary EXIF orientation and scaling
    /// cleanly to `targetSize` as an 8-bit grayscale `CGImage`. Returns `nil` if the file has no matching matte.
    package func matte(kind: SmartMaskKind, source: URL, targetSize: CGSize) throws -> SmartMatteResult? {
        guard !GradeEngine.isVideo(source),
              let auxKey = Self.auxiliaryKey(for: kind) else {
            return nil
        }
        let targetWidth = max(1, Int(targetSize.width.rounded()))
        let targetHeight = max(1, Int(targetSize.height.rounded()))
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            return nil
        }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
        guard let auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, primaryIndex, auxKey) as? [CFString: Any] else {
            return nil
        }

        // Primary EXIF orientation (1 = up). Core Image applies it when `.applyOrientationProperty` is true;
        // our direct-data decoder applies the same orientation so both paths align identically with `openStill`.
        let primaryProps = CGImageSourceCopyPropertiesAtIndex(imageSource, primaryIndex, nil) as? [CFString: Any]
        let exifOrientation = (primaryProps?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1

        let orientedMatte: CIImage
        if let option = Self.ciImageOption(for: kind),
           let ciMatte = CIImage(contentsOf: source, options: [
               option: true,
               .applyOrientationProperty: true,
           ]),
           !ciMatte.extent.isEmpty, !ciMatte.extent.isInfinite {
            orientedMatte = ciMatte
        } else if let direct = Self.decodeAuxiliaryDictionary(auxDict, exifOrientation: exifOrientation) {
            orientedMatte = direct
        } else {
            return nil
        }

        guard let pixels = Self.renderGray8(orientedMatte, targetWidth: targetWidth, targetHeight: targetHeight) else {
            return nil
        }
        let stats = SmartMatteResult.measure(gray8: pixels)
        guard let cgImage = SmartMatteResult.makeGray8Image(pixels: pixels, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build ImageIO auxiliary matte image.")
        }
        return SmartMatteResult(
            image: cgImage,
            instanceCount: stats.isEmpty ? 0 : 1,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty,
            origin: .cameraAuxiliary
        )
    }

    private static func decodeAuxiliaryDictionary(_ info: [CFString: Any], exifOrientation: Int32) -> CIImage? {
        guard let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
              let desc = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
              let width = (desc[kCGImagePropertyWidth] as? NSNumber)?.intValue,
              let height = (desc[kCGImagePropertyHeight] as? NSNumber)?.intValue,
              let bytesPerRow = (desc[kCGImagePropertyBytesPerRow] as? NSNumber)?.intValue,
              width > 0, height > 0, bytesPerRow >= width else {
            return nil
        }
        let pixelFormat = (desc[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value ?? kCVPixelFormatType_OneComponent8
        guard pixelFormat == kCVPixelFormatType_OneComponent8 else {
            return nil
        }
        let requiredBytes = (height - 1) * bytesPerRow + width
        guard data.count >= requiredBytes else { return nil }

        var packed = [UInt8](repeating: 0, count: width * height)
        data.withUnsafeBytes { raw in
            let src = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = src.advanced(by: y * bytesPerRow)
                packed.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.advanced(by: y * width).update(from: row, count: width)
                }
            }
        }
        guard let cg = SmartMatteResult.makeGray8Image(pixels: packed, width: width, height: height) else {
            return nil
        }
        let base = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        if exifOrientation >= 1 && exifOrientation <= 8 && exifOrientation != 1 {
            return base.oriented(forExifOrientation: exifOrientation)
        }
        return base
    }

    private static func renderGray8(_ image: CIImage, targetWidth: Int, targetHeight: Int) -> [UInt8]? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0 else { return nil }
        let aligned = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scaleX = CGFloat(targetWidth) / extent.width
        let scaleY = CGFloat(targetHeight) / extent.height
        let scaled: CIImage
        if abs(scaleX - 1) > 1e-4 || abs(scaleY - 1) > 1e-4 {
            scaled = aligned.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        } else {
            scaled = aligned.cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        }
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        pixels.withUnsafeMutableBytes { dst in
            renderContext.render(
                scaled,
                toBitmap: dst.baseAddress!,
                rowBytes: targetWidth,
                bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
                format: .L8,
                colorSpace: nil
            )
        }
        return pixels
    }
}
