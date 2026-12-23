import CoreImage
import CoreVideo
import Foundation

/// A still opened for the viewer. Large photos open as a reduced preview, which the viewer swaps for every pixel where
/// it magnifies them.
public struct StillPreview: Sendable {
    public let image: CIImage
    /// The upright size of the whole picture in the file.
    public let fullSize: CGSize
    public let focalLength35: Double?

    package init(image: CIImage, fullSize: CGSize, focalLength35: Double? = nil) {
        self.image = image
        self.fullSize = fullSize
        self.focalLength35 = focalLength35
    }

    /// The size of `image` relative to the picture in the file, at most 1.
    public var sourceScale: CGFloat {
        let full = max(fullSize.width, fullSize.height)
        return full > 0 ? min(1, max(image.extent.width, image.extent.height) / full) : 1
    }

    // MARK: Opening

    private static let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? GradeEngine.rec709

    /// JPEG and HEIF photos with a longer edge than this open reduced. Below it a reduced copy saves too little.
    static let reducedAboveLongEdge: CGFloat = 3000

    static func isRaw(_ url: URL) -> Bool { url.pathExtension.lowercased() == "arw" }

    /// Formats that can open reduced. Others, such as PNG and TIFF, may be transparent or are rarely photos.
    static func canReduce(_ url: URL) -> Bool {
        ["arw", "jpg", "jpeg", "heic", "heif", "hif"].contains(url.pathExtension.lowercased())
    }

    /// The size of the reduced preview of a picture of `size`, or nil when it opens at its own size.
    static func reducedSize(of size: CGSize, raw: Bool) -> CGSize? {
        let target = GradeEngine.rawPreviewLongEdge, longEdge = max(size.width, size.height)
        guard longEdge.isFinite, longEdge > (raw ? target + 0.5 : reducedAboveLongEdge) else { return nil }
        let scale = target / longEdge
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    /// Opens a still for the viewer, uncached. A reduced preview is rendered here, so drawing it costs no decoding.
    static func open(_ url: URL, using engine: GradeEngine, lensCorrection: Bool, input: InputProfile) throws -> StillPreview {
        let properties = PictureMetadata.stillProperties(for: url)
        let opened = try isRaw(url)
            ? developReduced(url, using: engine, lensCorrection: lensCorrection, input: input)
            : reduce(engine.openStill(url), of: url)
        // Rendering is where the decoding happens, and it cannot be stopped once it starts.
        try Task.checkCancellation()
        let image = canReduce(url) && opened.reduced ? materialise(opened.image, using: engine) : opened.image
        return StillPreview(image: image, fullSize: fullSize(of: image, reported: properties.size),
                            focalLength35: properties.focalLength35)
    }

    /// The file's own pixel size, unless it describes a differently shaped picture from the one that was opened.
    private static func fullSize(of image: CIImage, reported: CGSize?) -> CGSize {
        let shown = image.extent.size
        guard let reported, shown.width > 0, shown.height > 0, max(reported.width, reported.height) >= max(shown.width, shown.height)
        else { return shown }
        let scale = max(reported.width, reported.height) / max(shown.width, shown.height)
        let expected = CGSize(width: (shown.width * scale).rounded(), height: (shown.height * scale).rounded())
        let matches = abs(expected.width - reported.width) <= max(2, scale) && abs(expected.height - reported.height) <= max(2, scale)
        return matches ? reported : expected
    }

    private static func reduce(_ image: CIImage, of url: URL) -> (image: CIImage, reduced: Bool) {
        guard canReduce(url), !image.extent.isInfinite, !image.extent.isEmpty,
              let size = reducedSize(of: image.extent.size, raw: false) else { return (image, false) }
        // Decoding the whole picture is as fast as asking for a small one, because the hardware does it, and this is
        // the same reduction as the export's.
        return (PreviewMedia.downscale(image, scaleX: size.width / image.extent.width,
                                       scaleY: size.height / image.extent.height, targetSize: size), true)
    }

    /// How far above preview size a RAW is developed before the Lanczos reduction to preview size.
    ///
    /// Export reduces the full-resolution development with Lanczos. Core Image's reduced-scale RAW development
    /// is softer than that and lifts the dark gaps in fine detail: on the Sony a7 IV foliage fixture the mean
    /// preview/export difference was 0.0229 (0.0080 after a 2-pixel blur). Developing at twice preview size
    /// and reducing it like export brings that to 0.0088 (0.0026 blurred), close to the 0.0016 blurred floor
    /// between two different downsamplers of the same full development. It adds 30 to 60 ms to the first
    /// open of a 33-megapixel file and nothing to cache hits. Scripts/probes/raw-preview-parity.swift measures this.
    static let developmentOversampling: CGFloat = 2

    /// Develops a RAW at preview size.
    private static func developReduced(_ url: URL, using engine: GradeEngine, lensCorrection: Bool,
                                       input: InputProfile) throws -> (image: CIImage, reduced: Bool) {
        // Linear scene development keeps light above display white, which the half-float store preserves.
        let developed = try engine.openStill(url, developingLongEdge: GradeEngine.rawPreviewLongEdge * developmentOversampling,
                                             lensCorrection: lensCorrection, input: input)
        let extent = developed.extent
        // Always rendered once, even at full size: a RAW is slow to develop.
        guard !extent.isInfinite, !extent.isEmpty, let size = reducedSize(of: extent.size, raw: true) else { return (developed, true) }
        let scaleX = size.width / extent.width
        let scaleY = size.height / extent.height
        // Same resampler and edge clamp as the export's cover placement. Keep the scaled origin, as
        // Core Image's own reduced development does.
        return (PreviewMedia.downscale(developed, scaleX: scaleX, scaleY: scaleY, targetSize: size)
            .transformed(by: CGAffineTransform(translationX: (extent.minX * scaleX).rounded(),
                                               y: (extent.minY * scaleY).rounded())), true)
    }

    private static func materialise(_ image: CIImage, using engine: GradeEngine) -> CIImage {
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return image.insertingIntermediate(cache: true) }
        let aligned = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, Int(extent.width), Int(extent.height),
                                         kCVPixelFormatType_64RGBAHalf, attributes as CFDictionary, &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            return image.insertingIntermediate(cache: true)
        }
        engine.context.render(aligned, to: buffer, bounds: CGRect(origin: .zero, size: extent.size), colorSpace: workingSpace)
        let resident = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: workingSpace])
        return resident.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: image.extent)
    }
}
