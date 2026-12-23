import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import LuttyCore
import simd

/// Generated pictures and float readback for colour tests. Values are encoded Rec.709 unless a colour space is given.

/// A strip of pixels, `height` rows of the same values.
public func pixelRow(_ pixels: [SIMD3<Float>], height: Int = 1, colorSpace: CGColorSpace = GradeEngine.rec709) -> CIImage {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    let image = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                        bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                        format: .RGBAf, colorSpace: colorSpace)
    guard height > 1 else { return image }
    return image.clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: pixels.count, height: height))
}

/// Sony's published S-Log3 curve: scene light to code value.
public func slog3Code(_ light: Float) -> Float {
    light >= 0.01125 ? (420 + 261.5 * log10((light + 0.01) / 0.19)) / 1023
        : (light * (171.2102946929 - 95) / 0.01125 + 95) / 1023
}

/// Scene light as a camera records it in S-Log3, one pixel for each value.
public func slog3Row(_ light: [SIMD3<Float>]) -> CIImage {
    pixelRow(light.map { SIMD3(slog3Code($0.x), slog3Code($0.y), slog3Code($0.z)) })
}

public func flatPicture(_ rgb: SIMD3<Double>, alpha: Double = 1, in rect: CGRect) -> CIImage {
    CIImage(color: CIColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: alpha, colorSpace: GradeEngine.rec709)!)
        .cropped(to: rect)
}

public extension GradeEngine {
    /// Every pixel of `rect`, row by row from the top.
    func readPixels(_ image: CIImage, in rect: CGRect, colorSpace: CGColorSpace = GradeEngine.rec709) -> [SIMD4<Float>] {
        let width = Int(rect.width), height = Int(rect.height)
        var output = [SIMD4<Float>](repeating: .zero, count: width * height)
        context.render(image, toBitmap: &output, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                       bounds: rect, format: .RGBAf, colorSpace: colorSpace)
        return output
    }

    /// The middle row of the picture.
    func readRow(_ image: CIImage) -> [SIMD3<Float>] {
        let extent = image.extent
        return readPixels(image, in: CGRect(x: extent.minX, y: (extent.midY - 0.5).rounded(.down),
                                            width: extent.width, height: 1)).map { SIMD3($0.x, $0.y, $0.z) }
    }

    func readPixel(_ image: CIImage, x: CGFloat = 1, y: CGFloat = 1,
                   colorSpace: CGColorSpace = GradeEngine.rec709) -> SIMD3<Float> {
        let value = readPixels(image, in: CGRect(x: x, y: y, width: 1, height: 1), colorSpace: colorSpace)[0]
        return SIMD3(value.x, value.y, value.z)
    }
}

public func largestDifference(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_reduce_max(simd_abs(a - b)) }

/// The largest channel difference between two rows. Rows of different lengths never match.
public func largestDifference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return .infinity }
    return zip(a, b).map { largestDifference($0, $1) }.max()!
}

/// The angle between two hues in degrees.
public func hueDistance(_ a: Float, _ b: Float) -> Float {
    let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
    return min(difference, 360 - difference)
}

/// A 4×4 video frame of one colour carrying the given colour tags.
public func taggedFrame(_ rgb: SIMD3<UInt8>, transfer: CFString?, primaries: CFString?) throws -> CVPixelBuffer {
    var created: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &created) == kCVReturnSuccess, let pixels = created
    else { throw LuttyError.message("Failed to allocate a tagged frame.") }
    if let transfer { CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate) }
    if let primaries { CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate) }
    CVPixelBufferLockBaseAddress(pixels, [])
    defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
    guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else {
        throw LuttyError.message("A tagged frame has no memory.")
    }
    for y in 0..<4 {
        for x in 0..<4 {
            let pixel = base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels) + x * 4)
            (pixel[0], pixel[1], pixel[2], pixel[3]) = (rgb.z, rgb.y, rgb.x, 255)
        }
    }
    return pixels
}

/// A Display P3 red bitmap. Its Rec.709 values are out of range, which a `CIColor` constant can't be.
public func p3RedPicture(width: Int = 4, height: Int = 4) -> CIImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for pixel in 0..<(width * height) {
        bytes[pixel * 4] = 255
        bytes[pixel * 4 + 3] = 255
    }
    return CIImage(bitmapData: Data(bytes), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
}
