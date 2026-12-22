import CoreGraphics
import CoreImage
import LuttyCore

/// A picture drawn to 8-bit pixels, read at fractions of its width and height from the top left.
public struct RenderedPixels: Equatable, Sendable {
    public struct Pixel: Equatable, Sendable, CustomStringConvertible {
        public let r, g, b: Int
        public var description: String { "(\(r), \(g), \(b))" }
    }

    public let width: Int
    public let height: Int
    private let bytes: [UInt8]

    public init(_ image: CIImage, canvas: CGRect, engine: GradeEngine) {
        width = Int(canvas.width)
        height = Int(canvas.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        engine.context.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: canvas,
                              format: .RGBA8, colorSpace: GradeEngine.rec709)
        self.bytes = bytes
    }

    public subscript(x: Double, y: Double) -> Pixel {
        let column = min(width - 1, max(0, Int(x * Double(width))))
        let row = min(height - 1, max(0, Int(y * Double(height))))
        return pixel(row * width + column)
    }

    /// Every pixel, row by row from the top left.
    public var all: [Pixel] { (0..<(width * height)).map(pixel) }

    private func pixel(_ index: Int) -> Pixel {
        Pixel(r: Int(bytes[index * 4]), g: Int(bytes[index * 4 + 1]), b: Int(bytes[index * 4 + 2]))
    }
}
