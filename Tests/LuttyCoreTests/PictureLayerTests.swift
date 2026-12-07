import CoreImage
import CoreMedia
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

@Test(.fastTest, .timeLimit(.minutes(1))) func trackedBrushMovesAndScalesWithMotionTrackAndHidesOutsideCoverage() throws {
    let engine = GradeEngine()
    let extent = CGRect(x: 0, y: 0, width: 64, height: 64)
    let source = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.15)).cropped(to: extent)

    let stroke = StyleBrushStroke(
        points: [StyleMaskPoint(x: 0.25, y: 0.5)], radius: 0.12, hardness: 1.0, sourceTime: 0.0
    )
    let track = BrushMotionTrack(
        anchorTime: 0.0,
        anchorBounds: CGRect(x: 0.13, y: 0.38, width: 0.24, height: 0.24),
        keyframes: [
            BrushTrackKeyframe(sourceTime: 0.0, tx: 0.0, ty: 0.0, scale: 1.0, rotation: 0, confidence: 1, visible: true),
            BrushTrackKeyframe(sourceTime: 1.0, tx: 0.5, ty: 0.0, scale: 1.5, rotation: 0, confidence: 1, visible: true),
        ],
        trackedRanges: [SmartMaskTimeRange(start: 0.0, end: 1.0)]
    )
    let layer = StyleLayerDecision(
        name: "Tracked Mono Brush", styleKey: "mono", strength: 1.0,
        mask: .brush, strokes: [stroke], brushTrack: track
    )

    // At t = 0.0: left side (x = 16, y = 32) is monochrome, right side (x = 48, y = 32) is red.
    let at0 = engine.applyStyleLayers(
        source, layers: [layer], at: 0.0, sourceTime: CMTime(seconds: 0.0, preferredTimescale: 600)
    ) { StockLook(rawValue: $0).map(Cube.init(stock:)) }
    let left0 = samplePixel(at0, x: 16, y: 32, engine: engine)
    let right0 = samplePixel(at0, x: 48, y: 32, engine: engine)
    #expect(abs(Int(left0[0]) - Int(left0[2])) <= 3, "Anchor frame should apply mono at x=0.25")
    #expect(Int(right0[0]) > Int(right0[2]) + 40, "Anchor frame should leave x=0.75 untouched")

    // At t = 1.0: brush moved tx = +0.5 to x = 0.75 -> right side is monochrome, left side is red!
    let at1 = engine.applyStyleLayers(
        source, layers: [layer], at: 1.0, sourceTime: CMTime(seconds: 1.0, preferredTimescale: 600)
    ) { StockLook(rawValue: $0).map(Cube.init(stock:)) }
    let left1 = samplePixel(at1, x: 16, y: 32, engine: engine)
    let right1 = samplePixel(at1, x: 48, y: 32, engine: engine)
    #expect(Int(left1[0]) > Int(left1[2]) + 40, "At t=1.0 brush should have moved off x=0.25")
    #expect(abs(Int(right1[0]) - Int(right1[2])) <= 3, "At t=1.0 brush should cover x=0.75")

    // At t = 2.0 (outside tracked coverage): returns .none, whole frame stays untouched red!
    let at2 = engine.applyStyleLayers(
        source, layers: [layer], at: 2.0, sourceTime: CMTime(seconds: 2.0, preferredTimescale: 600)
    ) { StockLook(rawValue: $0).map(Cube.init(stock:)) }
    let right2 = samplePixel(at2, x: 48, y: 32, engine: engine)
    #expect(Int(right2[0]) > Int(right2[2]) + 40, "Outside tracked coverage, tracked brush must not render")

    // Codable round-trip preserves brushTrack and stroke sourceTime.
    let decoded = try JSONDecoder().decode(StyleLayerDecision.self, from: JSONEncoder().encode(layer))
    #expect(decoded == layer)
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

private func samplePixel(_ image: CIImage, x: CGFloat, y: CGFloat, engine: GradeEngine) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4,
                              bounds: CGRect(x: x, y: y, width: 1, height: 1),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    return bytes
}
