import CoreImage
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func aBrushedStyleKeepsHDRLightOutsideItsMask() {
    let engine = GradeEngine()
    let light = SIMD3<Float>(2.4, 1.6, 0.5)
    let picture = pixelRow([light]).clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
    let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.15, y: 0.5)], radius: 0.12, hardness: 1)
    let layer = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 1, mask: .brush, strokes: [stroke])
    let rendered = engine.applyStyleLayers(picture, layers: [layer]) { StockLook(rawValue: $0).map(Cube.init(stock:)) }
    #expect(largestDifference(engine.readPixel(rendered, x: 27, y: 16), light) < 0.01)
    #expect(largestDifference(engine.readPixel(rendered, x: 4, y: 16), light) > 0.05)
}
