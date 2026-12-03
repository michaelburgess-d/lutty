import CoreImage
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ProductionExport {
    static func writeStill(_ image: CIImage, from source: URL, to destination: URL, plan: Plan,
                           grade: Grade, engine: GradeEngine, includeLocation: Bool) throws {
        guard let format = MediaFormats.StillFormat(rawValue: plan.codec) else {
            throw LuttyError.message("This still format is unavailable.")
        }
        let rendered = renderPreview(image, plan: plan, grade: grade, engine: engine)
        guard let picture = engine.context.createCGImage(rendered, from: rendered.extent,
                                                         format: format == .tiff ? .RGBA16 : .RGBA8,
                                                         colorSpace: GradeEngine.sRGB),
              let encoder = CGImageDestinationCreateWithURL(destination as CFURL,
                  format.type.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create the export image.")
        }

        let input = CGImageSourceCreateWithURL(source as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), nil) as? [String: Any] } ?? [:]
        var metadata: [String: Any] = [kCGImagePropertyOrientation as String: 1]
        let exifKey = kCGImagePropertyExifDictionary as String
        if var exif = input[exifKey] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = plan.width
            exif[kCGImagePropertyExifPixelYDimension as String] = plan.height
            exif[kCGImagePropertyExifMakerNote as String] = nil
            exif[kCGImagePropertyExifColorSpace as String] = 1
            metadata[exifKey] = exif
        }
        if includeLocation {
            let gps = kCGImagePropertyGPSDictionary as String
            metadata[gps] = input[gps]
        }
        let tiffKey = kCGImagePropertyTIFFDictionary as String
        let sourceTIFF = input[tiffKey] as? [String: Any] ?? [:]
        let cameraTags = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
                          kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright].map { $0 as String }
        var tiffProperties = sourceTIFF.filter { cameraTags.contains($0.key) }
        if format == .tiff {
            tiffProperties[kCGImagePropertyTIFFCompression as String] = 8
        } else if format == .jpeg {
            metadata[kCGImageDestinationLossyCompressionQuality as String] = plan.jpegQuality
        }
        metadata[tiffKey] = tiffProperties

        let iptcKey = kCGImagePropertyIPTCDictionary as String
        let keywordsKey = kCGImagePropertyIPTCKeywords as String
        let iptc = input[iptcKey] as? [String: Any]
        let keywords = iptc?[keywordsKey] as? [String] ?? []
        metadata[iptcKey] = [keywordsKey: keywords + [gradeKeyword(grade)]]
        CGImageDestinationAddImage(encoder, picture, metadata as CFDictionary)
        errno = 0
        guard !CGImageDestinationFinalize(encoder) else { return }
        let failure = errno
        let directory = destination.deletingLastPathComponent()
        let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if failure == ENOSPC || failure == EDQUOT || capacity.map({ $0 < 1_048_576 }) == true {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
                          userInfo: [NSFilePathErrorKey: destination.path])
        }
        throw LuttyError.message("Could not write the export image.")
    }
}
