import CoreGraphics
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func sonyReferencePatches() {
    #expect(abs(SonyColor.decode(95.0 / 1023)) < 0.000001)
    #expect(abs(SonyColor.decode(420.0 / 1023) - 0.18) < 0.000001)
    let gray = SonyColor.toRec709(SIMD3(repeating: 0.18))
    #expect(abs(gray.x - 0.409) < 0.002)
    #expect(abs(gray.x - gray.y) < 0.00001)
    #expect(abs(gray.x - gray.z) < 0.00001)
    let red = SonyColor.toRec709(SIMD3(0.42, 0.16, 0.10))
    #expect(red.x > red.y)
    #expect(red.y > red.z)
    for rendering in LogRendering.allCases {
        #expect(abs(SceneRendering(rendering).tone(0.18) - 0.18) < 0.00001)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func incompleteCubeIsRejected() {
    #expect(throws: LuttyError.self) {
        _ = try Cube(text: "LUT_3D_SIZE 2\n0 0 0\n", name: "Incomplete")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cropHandlesKeepTheSelectedAspectAndAnchor() {
    let start = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.3)
    let crop = CropGeometry.adjust(start, edges: [.top, .right],
                                  delta: CGSize(width: 0.6, height: 0.6),
                                  minimum: CGSize(width: 0.02, height: 0.02), lockAspect: true)
    #expect(CropGeometry.isValid(crop))
    #expect(abs(crop.minX - start.minX) < 0.0001)
    #expect(abs(crop.minY - start.minY) < 0.0001)
    #expect(abs(crop.width / crop.height - start.width / start.height) < 0.0001)
}

/// Encodes scene-linear S-Gamut values as one row of S-Log3 pixels.
private func slog3Row(_ scene: [SIMD3<Float>]) -> CIImage {
    func encode(_ value: Float) -> Float {
        value >= 0.01125 ? (420 + 261.5 * log10((value + 0.01) / 0.19)) / 1023
            : (value * (171.2102946929 - 95) / 0.01125 + 95) / 1023
    }
    let values: [Float] = scene.flatMap { [encode($0.x), encode($0.y), encode($0.z), 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: scene.count, height: 1), format: .RGBAf,
                   colorSpace: GradeEngine.rec709)
}

private func pixels(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent, format: .RGBAf,
                          colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func logGrade(_ rendering: LogRendering = .standard) -> Grade {
    var grade = Grade()
    grade.input = .slog3Cine
    grade.rendering = rendering
    return grade
}

@Test(.fastTest, .timeLimit(.minutes(1))) func sonyHighlightsRollOffToWhite() {
    let engine = GradeEngine()
    let scene: [Float] = [1.25, 2, 6, 11.6, 30]
    let output = pixels(engine.render(slog3Row(scene.map { SIMD3(repeating: $0) }), with: logGrade()), engine: engine)
    for (lower, upper) in zip(output.prefix(3), output.dropFirst().prefix(3)) {
        #expect(upper.x > lower.x + 0.002)
    }
    #expect(output[0].x > 0.85)
    #expect(output[2].x < 1)
    #expect(abs(output[3].x - 1) < 0.001)
    #expect(abs(output[4].x - 1) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func logRenderingsHoldGrayAndOrderContrast() {
    let engine = GradeEngine()
    let scene: [Float] = [0.045, 0.18, 0.72]
    let source = slog3Row(scene.map { SIMD3(repeating: $0) })
    var rendered: [LogRendering: [SIMD3<Float>]] = [:]
    for rendering in LogRendering.allCases {
        let output = pixels(engine.render(source, with: logGrade(rendering)), engine: engine)
        #expect(abs(output[1].x - 0.409) < 0.003)
        for (value, pixel) in zip(scene, output) {
            let reference = SonyColor.toRec709(SIMD3(repeating: value), rendering: rendering)
            #expect(simd_reduce_max(simd_abs(pixel - reference)) < 0.003)
        }
        rendered[rendering] = output
    }
    let neutral = rendered[.neutral]!, standard = rendered[.standard]!, punchy = rendered[.punchy]!
    #expect(punchy[0].x < standard[0].x - 0.01 && standard[0].x < neutral[0].x - 0.01)
    #expect(punchy[2].x > standard[2].x + 0.01 && standard[2].x > neutral[2].x + 0.01)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func logExposureAndWarmthActOnSceneLight() {
    let engine = GradeEngine()
    var raised = logGrade()
    raised.picture.exposure = 2
    let lifted = pixels(engine.render(slog3Row([SIMD3(repeating: 2)]), with: raised), engine: engine)[0]
    let brighter = pixels(engine.render(slog3Row([SIMD3(repeating: 8)]), with: logGrade()), engine: engine)[0]
    // Two stops of exposure match a scene two stops brighter, shoulder included.
    #expect(abs(lifted.x - brighter.x) < 0.003)
    #expect(lifted.x < 1)

    var warm = logGrade()
    warm.picture.warmth = 1
    let gray = pixels(engine.render(slog3Row([SIMD3(repeating: 0.18)]), with: warm), engine: engine)[0]
    #expect(gray.x > gray.y && gray.y > gray.z)

    // A technical input LUT renders the frame itself, so Picture stays display-referred.
    var technical = logGrade()
    technical.technicalLook = try? Cube(text: "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n", name: "Identity")
    #expect(technical.technicalLook != nil)
    #expect(!technical.rendersScene)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func gamutCompressionKeepsSaturatedLogColorsInRange() {
    let engine = GradeEngine()
    for input in [InputProfile.slog3Cine, .slog3Gamut3] {
        let gamut = GamutCompression(input)
        // Inside the threshold nothing moves.
        let mild = SIMD3<Float>(0.5, 0.3, 0.2)
        #expect(simd_reduce_max(simd_abs(gamut.apply(mild) - mild)) < 0.00001)
        // Colors outside Rec.709 stay distinct instead of clipping together.
        let near = gamut.apply(SIMD3(-0.05, 1, 0.5)).x
        let far = gamut.apply(SIMD3(-0.25, 1, 0.5)).x
        #expect(near > far && far > 0)
        // Every primary of the camera gamut lands inside or on the Rec.709 boundary.
        let (red, green, blue) = SonyColor.rows(input)
        for primary in 0..<3 {
            let color = SIMD3(red[primary], green[primary], blue[primary])
            #expect(color.min() < 0)
            let compressed = gamut.apply(color)
            #expect(compressed.min() >= 0 && compressed.min() < 0.12)
            #expect(compressed[primary] == color[primary])
        }

        var grade = logGrade()
        grade.input = input
        let scene = [SIMD3<Float>(0.5, 0.02, 0.02), SIMD3(0.02, 0.5, 0.02), SIMD3(0.02, 0.02, 0.5)]
        let output = pixels(engine.render(slog3Row(scene), with: grade), engine: engine)
        for (dominant, pixel) in output.enumerated() {
            #expect(pixel.min() > 0)
            #expect(pixel[dominant] == pixel.max())
            let reference = SonyColor.toRec709(scene[dominant], input: input)
            #expect(simd_reduce_max(simd_abs(pixel - reference)) < 0.004)
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoMeasuresSceneLightBeforeTheRendering() {
    let engine = GradeEngine()
    let source = slog3Row([0.02, 0.09, 0.18, 0.5, 3].map { SIMD3(repeating: $0) })
    let neutral = engine.measureAuto(source, with: logGrade(.neutral), mode: .auto, scope: .clip)
    let punchy = engine.measureAuto(source, with: logGrade(.punchy), mode: .auto, scope: .clip)
    #expect(neutral == punchy)

    // Auto exposure is a scene gain: the highlight still lands under white.
    var grade = logGrade()
    grade.autoMode = .tone
    grade.autoAdjustment = engine.measureAuto(source, with: grade, mode: .tone, scope: .clip)
    let output = pixels(engine.render(source, with: grade), engine: engine)
    #expect(output[4].x < 1 && output[4].x > output[3].x)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func previewCacheTracksBytesAndEvictsLeastRecentlyUsedItem() throws {
    let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCacheTest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let source = scratch.appending(path: "source")
    try Data([1]).write(to: source)
    let cache = PreviewCache(directory: scratch.appending(path: "cache"), byteLimit: 24)
    let first = try PreviewCache.Key(source: source, variant: "first", longEdge: 10)
    let second = try PreviewCache.Key(source: source, variant: "second", longEdge: 10)
    let third = try PreviewCache.Key(source: source, variant: "third", longEdge: 10)
    let pixels = Data(repeating: 1, count: 12)
    try cache.put(pixels, for: first)
    try cache.put(pixels, for: second)
    #expect(try cache.get(first) == pixels)
    try cache.put(pixels, for: third)
    #expect(try cache.get(first) == pixels)
    #expect(try cache.get(second) == nil)
    #expect(try cache.stats().bytes == 24)
    try cache.put(Data([1]), for: first)
    #expect(try cache.stats().bytes == 13)
    #expect(try cache.clear().bytes == 0)
}
