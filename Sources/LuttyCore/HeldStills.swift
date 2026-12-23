import CoreImage
import CoreVideo
import Foundation
import os

extension GradeEngine {
    private static let holdingSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? rec709

    /// The pixels of `image` themselves, so that drawing it again does not open the file again. In half floats, so a RAW
    /// keeps the light above white.
    func hold(_ image: CIImage) throws -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1 else { return image }
        let size = CGSize(width: extent.width.rounded(), height: extent.height.rounded())
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_64RGBAHalf, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &buffer)
        guard let buffer else { throw LuttyError.message("There is not enough memory for this photo.") }
        context.render(image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)), to: buffer,
                       bounds: CGRect(origin: .zero, size: size), colorSpace: Self.holdingSpace)
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: Self.holdingSpace])
    }
}

/// RAW previews for several measurements of one photo. Developing takes about a quarter of a second each time, and the
/// measurements all look at the same preview.
final class HeldStills: Sendable {
    private struct Key: Hashable {
        let photo: URL, lensCorrection: Bool, input: InputProfile
    }

    /// One for each photo that is measured at the same time.
    private static let limit = 3
    private let stills = OSAllocatedUnfairLock(uncheckedState: [(key: Key, image: CIImage)]())

    func open(_ photo: URL, lensCorrection: Bool, input: InputProfile, engine: GradeEngine) throws -> CIImage {
        guard photo.pathExtension.lowercased() == "arw" else {
            return try engine.openStill(photo, preview: true, lensCorrection: lensCorrection, input: input)
        }
        let key = Key(photo: photo, lensCorrection: lensCorrection, input: input == .cameraRaw ? .cameraRaw : .display)
        if let held = stills.withLockUnchecked({ $0.first { $0.key == key }?.image }) { return held }
        let image = try engine.hold(engine.openStill(photo, preview: true, lensCorrection: lensCorrection, input: input))
        stills.withLockUnchecked { stills in
            stills.append((key, image))
            if stills.count > Self.limit { stills.removeFirst() }
        }
        return image
    }
}
