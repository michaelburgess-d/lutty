import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureExposureAndSaturationChangePixels() throws {
    let engine = GradeEngine()
    let red = CIImage(color: CIColor(red: 0.6, green: 0.18, blue: 0.18))
        .cropped(to: CGRect(x: 0, y: 0, width: 72, height: 48))
    var adjustments = PictureAdjustments()
    let before = samplePixel(red, x: 30, y: 20, engine: engine)
    #expect(samplePixel(engine.adjustPicture(red, with: adjustments), x: 30, y: 20, engine: engine) == before)
    adjustments.exposure = 1
    let brighter = samplePixel(engine.adjustPicture(red, with: adjustments), x: 30, y: 20, engine: engine)
    #expect(adjustments.isoEquivalent == 200)
    #expect(brighter[0] > before[0] + 25)
    adjustments.saturation = -1
    let monochrome = samplePixel(engine.adjustPicture(red, with: adjustments), x: 30, y: 20, engine: engine)
    #expect(abs(Int(monochrome[0]) - Int(monochrome[1])) <= 1)
    #expect(abs(Int(monochrome[1]) - Int(monochrome[2])) <= 1)
    #expect(try JSONDecoder().decode(PictureAdjustments.self, from: JSONEncoder().encode(adjustments)) == adjustments)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func brushMaskUsesBottomLeftCoordinatesAndSupportsErasing() throws {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.12))
        .cropped(to: CGRect(x: 16, y: 32, width: 120, height: 80))
    let lowerLeft = StyleMaskPoint(x: 0.25, y: 0.25)
    let sameColumnUpper = StyleMaskPoint(x: 0.25, y: 0.75)
    let sample: (CIImage, StyleMaskPoint) -> [UInt8] = { image, position in
        samplePixel(image, x: source.extent.minX + source.extent.width * position.x,
                    y: source.extent.minY + source.extent.height * position.y, engine: engine)
    }
    let paint = StyleBrushStroke(points: [lowerLeft], radius: 0.28, hardness: 0.65)
    var layer = StyleLayerDecision(styleKey: "mono", mask: .brush, strokes: [paint])
    let render: (StyleLayerDecision) -> CIImage = { layer in
        engine.applyStyleLayers(source, layers: [layer], resolve: { StockLook(rawValue: $0).map(Cube.init(stock:)) })
    }
    let painted = render(layer)
    let before = sample(source, lowerLeft)
    let inside = sample(painted, lowerLeft)
    #expect(painted.extent == source.extent)
    #expect(inside[0] < before[0] - 20)
    #expect(sample(painted, sameColumnUpper) == sample(source, sameColumnUpper))

    layer.strokes.append(StyleBrushStroke(points: [lowerLeft], radius: 0.1, hardness: 1, erases: true))
    let erased = render(layer)
    #expect(sample(erased, lowerLeft) == before)
    let paintRing = StyleMaskPoint(x: 0.38, y: 0.25)
    #expect(sample(erased, paintRing) == sample(painted, paintRing))
    #expect(sample(erased, paintRing)[0] < before[0] - 20)

    layer.enabled = false
    #expect(sample(render(layer), paintRing) == sample(source, paintRing))
    #expect(try JSONDecoder().decode(StyleLayerDecision.self, from: JSONEncoder().encode(layer)) == layer)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func stylesRenderFromTheBottomLayerToTheTopLayer() {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.65, green: 0.4, blue: 0.27))
        .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
    let warm = StyleLayerDecision(styleKey: "warm")
    let mono = StyleLayerDecision(styleKey: "mono")
    var grade = Grade()
    grade.styleLayers = [warm, mono]
    let monoOnTop = samplePixel(engine.render(source, with: grade), x: 8, y: 8, engine: engine)
    grade.styleLayers = [mono, warm]
    let warmOnTop = samplePixel(engine.render(source, with: grade), x: 8, y: 8, engine: engine)

    #expect(abs(Int(monoOnTop[0]) - Int(monoOnTop[2])) <= 1)
    #expect(Int(warmOnTop[0]) > Int(warmOnTop[2]) + 5)
}

private func samplePixel(_ image: CIImage, x: CGFloat, y: CGFloat, engine: GradeEngine) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4,
                              bounds: CGRect(x: x, y: y, width: 1, height: 1),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    return bytes
}
