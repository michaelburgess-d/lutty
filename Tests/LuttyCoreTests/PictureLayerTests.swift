import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func creativeStyleMaskedBlendPreservesExtendedRangeHDRValues() throws {
    let engine = GradeEngine()
    let extent = CGRect(x: 0, y: 0, width: 32, height: 32)
    // Extended-range HDR pixel (R = 2.4, G = 1.6, B = 0.5) in Rec.709 working space above SDR white 1.0.
    let pixelValues: [Float] = [2.4, 1.6, 0.5, 1.0]
    let hdrPixel = CIImage(
        bitmapData: pixelValues.withUnsafeBufferPointer { Data(buffer: $0) },
        bytesPerRow: 16,
        size: CGSize(width: 1, height: 1),
        format: .RGBAf,
        colorSpace: GradeEngine.rec709
    )
    let hdr = hdrPixel.clampedToExtent().cropped(to: extent)
    // Brush only covers the left corner; right side (x = 0.85, y = 0.5) stays unmasked and must keep R > 2.0!
    let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.15, y: 0.5)], radius: 0.12, hardness: 1.0)
    let layer = StyleLayerDecision(name: "HDR Warm Brush", styleKey: "warm", strength: 1.0, mask: .brush, strokes: [stroke])

    let rendered = engine.applyStyleLayers(hdr, layers: [layer]) { StockLook(rawValue: $0).map(Cube.init(stock:)) }
    let unmasked = sampleFloatPixel(rendered, x: 27, y: 16, engine: engine)
    #expect(unmasked[0] > 2.0, "maskedBlendKernel must preserve HDR values > 1.0 outside mask, got R=\(unmasked[0])")
    #expect(unmasked[1] > 1.4, "maskedBlendKernel must preserve HDR green > 1.0 outside mask, got G=\(unmasked[1])")
}

private func sampleFloatPixel(_ image: CIImage, x: CGFloat, y: CGFloat, engine: GradeEngine) -> [Float] {
    var floats = [Float](repeating: 0, count: 4)
    floats.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                              bounds: CGRect(x: x, y: y, width: 1, height: 1),
                              format: .RGBAf, colorSpace: GradeEngine.rec709)
    }
    return floats
}
