import CoreImage
import Darwin
import Foundation
import Testing
@testable import LuttyCore

private func pixel(in image: CIImage, at bounds: CGRect, engine: GradeEngine) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4,
                              bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    return bytes
}
