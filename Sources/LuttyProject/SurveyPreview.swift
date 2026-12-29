import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SurveyView: String, CaseIterable, Sendable {
    case xy, yz, zx
    var axes: (Int,Int,Int) {
        switch self {
        case .xy: (0,1,2)
        case .yz: (1,2,0)
        case .zx: (2,0,1)
        }
    }
}

/// A pixel and a click on that pixel always refer to the same nearest return.
public struct SurveyPreview: Sendable {
    public static let side = 768
    public let image: CGImage
    private let ids: [Int]

    public init(_ cloud: SurveyCloud, view: SurveyView, depth: Bool) throws {
        let n = Self.side
        let (x,y,z) = view.axes
        let extent = cloud.high - cloud.low
        let span = max(extent[x], extent[y], 1e-120)
        var indices = Array(repeating: -1, count: n * n)
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        for (i, point) in cloud.points.enumerated() {
            let p = point.position - cloud.low
            func pixel(_ axis: Int) -> Int {
                Int(((p[axis] - extent[axis] / 2) / span * Double(n - 12) + Double(n / 2)).rounded())
            }
            let u = pixel(x), v = n - 1 - pixel(y)
            let t = extent[z] > 0 ? p[z] / extent[z] : 0.5
            let ramp = SIMD3<UInt8>(UInt8(35 + 210 * t), UInt8(105 + 130 * t), UInt8(245 - 190 * t))
            let color = depth ? ramp : point.color ?? SIMD3<UInt8>(180,210,220)
            for row in (v-2)...(v+2) {
                for col in (u-2)...(u+2) {
                    let index = row * n + col
                    if indices[index] >= 0 && cloud.points[indices[index]].position[z] >= point.position[z] { continue }
                    indices[index] = i
                    pixels[index * 4] = color.x
                    pixels[index * 4 + 1] = color.y
                    pixels[index * 4 + 2] = color.z
                    pixels[index * 4 + 3] = 255
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw SurveyError("Could not render the survey.") }
        self.image = image
        ids = indices
    }

    public func point(x: Int, y: Int) -> Int? {
        guard (0..<Self.side).contains(x), (0..<Self.side).contains(y) else { return nil }
        let index = ids[y * Self.side + x]
        return index >= 0 ? index : nil
    }

    public func save(to url: URL) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw SurveyError("Cannot create PNG.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw SurveyError("Cannot encode PNG.") }
        try (data as Data).write(to: url, options: .withoutOverwriting)
    }
}
