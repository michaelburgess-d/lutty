import CoreImage
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ProductionExport {
    static func writeStill(_ image: CIImage, from source: URL, to destination: URL, plan: Plan,
                           grade: Grade, engine: GradeEngine, includeLocation: Bool,
                           time: Double? = nil, pictureUnavailable: Bool = false,
                           pictureOwner: UUID? = nil) throws {
        guard let format = MediaFormats.StillFormat(rawValue: plan.codec) else {
            throw LuttyError.message("This still format is unavailable.")
        }
        let rendered = render(image, plan: plan, grade: grade, engine: engine,
                              opaque: !plan.preservesAlpha, time: time,
                              pictureUnavailable: pictureUnavailable, pictureOwner: pictureOwner)
        let space = plan.stillColorSpace
        // Viewing transform, then gamut mapping into the output space, then dither for 8-bit output.
        let mapped = StillGamutMapping.apply(plan.viewingTransform.apply(to: rendered), to: space)
        let sixteenBit = format == .tiff || (format == .png && plan.stillBitDepth == 16)
        let quantized = sixteenBit ? mapped : ExportDither.apply8Bit(mapped, in: space.cgColorSpace, seed: 0)
        guard let picture = engine.context.createCGImage(quantized, from: quantized.extent,
                                                         format: sixteenBit ? .RGBA16 : .RGBA8,
                                                         colorSpace: space.cgColorSpace),
              let encoder = CGImageDestinationCreateWithURL(destination as CFURL,
                  format.type.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create the export image.")
        }

        let input: [String: Any] = GradeEngine.isVideo(source) ? [:]
            : (CGImageSourceCreateWithURL(source as CFURL, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), nil) as? [String: Any] } ?? [:])
        var metadata: [String: Any] = [kCGImagePropertyOrientation as String: 1]
        let exifKey = kCGImagePropertyExifDictionary as String
        if var exif = input[exifKey] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = plan.width
            exif[kCGImagePropertyExifPixelYDimension as String] = plan.height
            exif[kCGImagePropertyExifMakerNote as String] = nil
            // EXIF 1 is sRGB; 0xFFFF (uncalibrated) defers to the embedded Display P3 profile.
            exif[kCGImagePropertyExifColorSpace as String] = space == .sRGB ? 1 : 0xFFFF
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

/// Deterministic triangular-PDF (±1 LSB at 8-bit) dithering applied right before 8-bit quantization.
enum ExportDither {
    static func apply8Bit(_ image: CIImage, in colorSpace: CGColorSpace = GradeEngine.sRGB,
                          seed: Int = 0) -> CIImage {
        let frameSeed = Float(seed & 4095)
        guard !image.extent.isEmpty,
              let encoded = image.matchedFromWorkingSpace(to: colorSpace),
              let dithered = kernel?.apply(extent: image.extent, arguments: [encoded, frameSeed]) else { return image }
        return dithered.matchedToWorkingSpace(from: colorSpace) ?? image
    }

    private static let kernel = CIColorKernel(source: """
        float ditherHash(vec3 p) {
            p = fract(p * 0.1031);
            p += dot(p, p.zyx + 33.33);
            return fract((p.x + p.y) * p.z);
        }
        kernel vec4 tpdfDither8(__sample pixel, float seed) {
            vec4 p = unpremultiply(pixel);
            if (p.a <= 0.0) { return vec4(0.0); }
            vec2 pos = floor(destCoord());
            float s = seed * 6.0;
            vec3 u1 = vec3(
                ditherHash(vec3(pos, s + 0.17)),
                ditherHash(vec3(pos, s + 2.47)),
                ditherHash(vec3(pos, s + 4.79))
            );
            vec3 u2 = vec3(
                ditherHash(vec3(pos + vec2(37.0, 17.0), s + 1.31)),
                ditherHash(vec3(pos + vec2(59.0, 29.0), s + 3.63)),
                ditherHash(vec3(pos + vec2(83.0, 43.0), s + 5.91))
            );
            vec3 noise = (u1 - u2) * (1.0 / 255.0);
            vec3 rgb = clamp(p.rgb + noise, 0.0, 1.0);
            return premultiply(vec4(rgb, p.a));
        }
        """)
}
