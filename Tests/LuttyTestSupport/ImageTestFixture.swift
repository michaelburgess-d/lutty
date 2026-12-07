import CoreGraphics
import Foundation
import ImageIO
import LuttyFoundation
import UniformTypeIdentifiers

/// Shared synthetic still-image writer for fast, bounded unit and media tests.
public enum ImageTestFixture {
    public static func writeSolidPNG(
        to url: URL,
        width: Int = 32,
        height: Int = 24,
        rgba: (UInt8, UInt8, UInt8, UInt8) = (128, 128, 128, 255)
    ) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let alpha = Int(rgba.3)
        let premulR = UInt8((Int(rgba.0) * alpha + 127) / 255)
        let premulG = UInt8((Int(rgba.1) * alpha + 127) / 255)
        let premulB = UInt8((Int(rgba.2) * alpha + 127) / 255)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = premulR
            bytes[i + 1] = premulG
            bytes[i + 2] = premulB
            bytes[i + 3] = rgba.3
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to create synthetic PNG at \(url.path).")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw LuttyError.message("Failed to finalize synthetic PNG at \(url.path).")
        }
    }
}
