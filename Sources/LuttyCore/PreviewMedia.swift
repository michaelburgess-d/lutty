import CoreImage
import Foundation
import ImageIO

public enum PreviewMedia {
    public struct Poster: Sendable {
        public let image: CIImage
        public let time: Double?
    }

    /// Uses the embedded photo thumbnail when available, or the first displayed video frame.
    public static func poster(from source: URL, longEdge: Int = 320) async throws -> Poster {
        guard longEdge > 0 else { throw LuttyError.message("Preview size must be positive.") }
        try Task.checkCancellation()
        if GradeEngine.isVideo(source) {
            let frame = try await VideoScrubber(source: source, longEdge: longEdge).frame(at: 0, precision: .exact)
            return Poster(image: frame.image, time: frame.time)
        }
        guard GradeEngine.isStill(source),
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            throw LuttyError.message("Could not open a preview for \(source.lastPathComponent).")
        }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let index = CGImageSourceGetPrimaryImageIndex(imageSource)
        if let embedded = CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary) {
            return Poster(image: scaled(CIImage(cgImage: embedded), longEdge: longEdge), time: nil)
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary) else {
            throw LuttyError.message("Could not decode a preview for \(source.lastPathComponent).")
        }
        return Poster(image: scaled(CIImage(cgImage: image), longEdge: longEdge), time: nil)
    }

    static func scaled(_ image: CIImage, longEdge: Int) -> CIImage {
        let extent = image.extent
        let edge = max(extent.width, extent.height)
        if extent.origin == .zero, edge <= CGFloat(longEdge) { return image }
        let scale = min(1, CGFloat(longEdge) / edge)
        let size = CGSize(width: max(1, (extent.width * scale).rounded()),
                          height: max(1, (extent.height * scale).rounded()))
        let fitted = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / extent.width, y: size.height / extent.height))
        return fitted.cropped(to: CGRect(origin: .zero, size: size))
    }
}
