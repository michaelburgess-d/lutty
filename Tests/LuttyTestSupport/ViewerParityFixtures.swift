import CoreGraphics
import CoreImage
import Foundation
import simd
import LuttyCore

/// Shared synthetic chart, export plan, and pixel-difference helpers for viewer/export parity tests.
public enum ViewerParityFixtures {
    private struct PlanPayload: Encodable {
        let width: Int
        let height: Int
        let crop: CGRect
        let normalizedCrop: CGRect
        let codec: String
        let container: String
        let backend: String
        let preservesAlpha: Bool
        let audioMode: DeliveryBudget.Audio
        let warnings: [String]
    }

    /// Six colour patches over a horizontal ramp, with one-pixel stripes on the right.
    public static func chart(width: Int = 64, height: Int = 36) -> CIImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<width {
            let level = CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(red: level, green: level, blue: level, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height / 2))
        }
        let patches: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.2, 0.2), (0.2, 0.7, 0.3), (0.2, 0.3, 0.8),
                                                      (0.9, 0.8, 0.2), (0.6, 0.3, 0.7), (0.45, 0.45, 0.45)]
        let patchWidth = (width - 8) / patches.count
        for (index, patch) in patches.enumerated() {
            context.setFillColor(red: patch.0, green: patch.1, blue: patch.2, alpha: 1)
            context.fill(CGRect(x: index * patchWidth, y: height / 2, width: patchWidth, height: height - height / 2))
        }
        for x in stride(from: width - 8, to: width, by: 2) {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: x, y: height / 2, width: 1, height: height - height / 2))
        }
        return CIImage(cgImage: context.makeImage()!)
    }

    public static func plan(width: Int, height: Int, normalizedCrop: CGRect) -> ProductionExport.Plan {
        let payload = PlanPayload(
            width: width,
            height: height,
            crop: CGRect(x: 0, y: 0, width: width, height: height),
            normalizedCrop: normalizedCrop,
            codec: "jpeg",
            container: "jpg",
            backend: "coreimage",
            preservesAlpha: false,
            audioMode: .none,
            warnings: []
        )
        let data = try! JSONEncoder().encode(payload)
        return try! JSONDecoder().decode(ProductionExport.Plan.self, from: data)
    }

    public static func pixels(_ image: CIImage, in rect: CGRect, engine: GradeEngine) -> [SIMD4<Float>] {
        let width = max(1, Int(rect.width))
        let height = max(1, Int(rect.height))
        var output = [SIMD4<Float>](repeating: .zero, count: width * height)
        engine.context.render(image, toBitmap: &output, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                              bounds: rect, format: .RGBAf, colorSpace: GradeEngine.rec709)
        return output
    }

    public static func maximumDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        zip(pixels(a, in: rect, engine: engine), pixels(b, in: rect, engine: engine)).reduce(0) { result, pair in
            let delta = abs(pair.0 - pair.1)
            return max(result, max(delta.x, max(delta.y, delta.z)))
        }
    }

    public static func meanDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        let pairs = zip(pixels(a, in: rect, engine: engine), pixels(b, in: rect, engine: engine))
        var total: Float = 0
        var count: Float = 0
        for (x, y) in pairs {
            let delta = abs(x - y)
            total += (delta.x + delta.y + delta.z) / 3
            count += 1
        }
        return count > 0 ? total / count : 0
    }
}
