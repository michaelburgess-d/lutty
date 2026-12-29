#if os(macOS)
import AVFoundation
import Foundation
import ImageIO

extension SpatialAnalysis {
    /// Only copy capture fields used for inspection. Leave GPS, serial numbers and maker notes out.
    static func capture(_ source: CGImageSource, index: Int) -> [String: String] {
        let tags = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let exif = tags[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = tags[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let aux = tags[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        var fields = [
            "sourceTransform": "Original pixels, uncropped", "lensCorrection": "unknown",
            "pose": "unknown", "motion": "unknown", "depth": "unknown", "intrinsics": "unknown",
            "mask": "unknown", "timebase": "unknown"
        ]
        func record(_ key: String, _ value: Any?) {
            fields[key] = value.map { String(describing: $0) } ?? "unknown"
        }
        record("widthPixels", tags[kCGImagePropertyPixelWidth])
        record("heightPixels", tags[kCGImagePropertyPixelHeight])
        record("orientation", tags[kCGImagePropertyOrientation] ?? tiff[kCGImagePropertyTIFFOrientation])
        record("make", tiff[kCGImagePropertyTIFFMake])
        record("camera", tiff[kCGImagePropertyTIFFModel])
        record("lens", exif[kCGImagePropertyExifLensModel] ?? aux?[kCGImagePropertyExifAuxLensModel])
        record("focalLengthMM", exif[kCGImagePropertyExifFocalLength])
        record("focalLength35mm", exif[kCGImagePropertyExifFocalLenIn35mmFilm])
        record("aperture", exif[kCGImagePropertyExifFNumber])
        record("exposureSeconds", exif[kCGImagePropertyExifExposureTime])
        record("exposureBiasEV", exif[kCGImagePropertyExifExposureBiasValue])
        record("iso", (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first)
        record("captured", exif[kCGImagePropertyExifDateTimeOriginal])
        record("offset", exif[kCGImagePropertyExifOffsetTimeOriginal])
        let fraction = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String
        record("subseconds", fraction)
        if exif[kCGImagePropertyExifDateTimeOriginal] != nil {
            fields["timebase"] = "10^-\(fraction?.count ?? 0) seconds"
        }
        if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, kCGImageAuxiliaryDataTypePortraitEffectsMatte) != nil {
            fields["mask"] = "Embedded portrait matte"
        }
        for type in [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity] {
            guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [AnyHashable: Any] else { continue }
            fields["depth"] = type == kCGImageAuxiliaryDataTypeDepth ? "Embedded depth (m)" : "Embedded disparity (1/m)"
            guard let depth = try? AVDepthData(fromDictionaryRepresentation: info) else { continue }
            fields["depthAccuracy"] = depth.depthDataAccuracy == .absolute ? "absolute" : "relative"
            fields["depthQuality"] = depth.depthDataQuality == .high ? "high" : "low"
            if let calibration = depth.cameraCalibrationData {
                let k = calibration.intrinsicMatrix
                let size = calibration.intrinsicMatrixReferenceDimensions
                fields["intrinsics"] = "Pixels at \(size.width) × \(size.height), columns \(k.columns.0) \(k.columns.1) \(k.columns.2)"
            }
            break
        }
        return fields
    }
}
#endif
