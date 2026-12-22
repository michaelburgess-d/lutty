import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyGeneration
@testable import LuttyWorkflow

// Picture controls, the scene spine, RAW scene development, texture placement and export fill.
// Fixtures are generated rows and small flat frames; only the RAW development test reads a sample file.

private func encodedRow(_ encoded: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = encoded.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: encoded.count, height: 1), format: .RGBAf,
                   colorSpace: GradeEngine.rec709)
}

private func slog3(_ scene: Float) -> Float {
    scene >= 0.01125 ? (420 + 261.5 * log10((scene + 0.01) / 0.19)) / 1023
        : (scene * (171.2102946929 - 95) / 0.01125 + 95) / 1023
}

private func slog3Row(_ scene: [SIMD3<Float>]) -> CIImage {
    encodedRow(scene.map { SIMD3(slog3($0.x), slog3($0.y), slog3($0.z)) })
}

private func readRow(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    let line = CGRect(x: image.extent.minX, y: image.extent.minY, width: CGFloat(count), height: 1)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: line, format: .RGBAf,
                          colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func readRGBA(_ image: CIImage, rect: CGRect, engine: GradeEngine) -> [SIMD4<Float>] {
    let width = Int(rect.width), height = Int(rect.height)
    var output = [SIMD4<Float>](repeating: .zero, count: width * height)
    engine.context.render(image, toBitmap: &output, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                          bounds: rect, format: .RGBAf, colorSpace: GradeEngine.rec709)
    return output
}

private struct Bytes {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    /// Top-left origin.
    func pixel(_ x: Int, _ y: Int) -> SIMD4<Int> {
        let offset = (y * width + x) * 4
        return SIMD4(Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]), Int(pixels[offset + 3]))
    }
}

private func bytes(_ image: CIImage, engine: GradeEngine) -> Bytes {
    let width = Int(image.extent.width.rounded()), height = Int(image.extent.height.rounded())
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    engine.context.render(image, toBitmap: &pixels, rowBytes: width * 4, bounds: image.extent, format: .RGBA8,
                          colorSpace: GradeEngine.sRGB)
    return Bytes(width: width, height: height, pixels: pixels)
}

private func flat(_ rgb: SIMD3<Double>, _ rect: CGRect) -> CIImage {
    CIImage(color: CIColor(red: rgb.x, green: rgb.y, blue: rgb.z, colorSpace: GradeEngine.rec709)!).cropped(to: rect)
}

private func maxDifference(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_reduce_max(simd_abs(a - b)) }

private func hueDelta(_ a: Float, _ b: Float) -> Float {
    var difference = (b - a).truncatingRemainder(dividingBy: 360)
    if difference > 180 { difference -= 360 }
    if difference < -180 { difference += 360 }
    return abs(difference)
}

/// Deterministic colours spread over the encoded cube, plus named patches.
private let colourGrid: [SIMD3<Float>] = {
    var state: UInt64 = 0x2545_F491_4F6C_DD1D
    func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(state >> 40) / Float(1 << 24)
    }
    let random = (0..<40).map { _ in SIMD3(next(), next(), next()) }
    return random + [SIMD3(0.78, 0.57, 0.46), SIMD3(0.55, 0.47, 0.42), SIMD3(0.9, 0.25, 0.1), SIMD3(1, 0, 0),
                     SIMD3(0.2, 0.3, 0.75), SIMD3(0.5, 0.5, 0.5), SIMD3(0.02, 0.01, 0.03), SIMD3(0, 0, 0), SIMD3(1, 1, 1)]
}()

// MARK: - CPU reference parity

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureKernelMatchesItsCPUReferenceOnColours() {
    let engine = GradeEngine()
    let source = encodedRow(colourGrid)
    let settings: [(contrast: Double, brilliance: Double, saturation: Double, blackPoint: Double,
                    highlights: Double, shadows: Double, vibrance: Double, warmth: Double, tint: Double)] = [
        (0, 0, 1, 0, 0, 0, 0, 0, 0), (0, 0, -1, 0, 0, 0, 0, 0, 0), (0, 0, 0.5, 0, 0, 0, 1, 0, 0),
        (1, -1, 0.3, 1, -1, 1, -0.5, 0, 0), (-1, 1, -0.4, -1, 1, -1, 1, 0.4, -0.3), (0, 0, 0, 0, 0, 0, -1, -1, 1),
    ]
    for setting in settings {
        var adjustments = PictureAdjustments()
        adjustments.contrast = setting.contrast
        adjustments.brilliance = setting.brilliance
        adjustments.saturation = setting.saturation
        adjustments.blackPoint = setting.blackPoint
        adjustments.highlights = setting.highlights
        adjustments.shadows = setting.shadows
        adjustments.vibrance = setting.vibrance
        adjustments.warmth = setting.warmth
        adjustments.tint = setting.tint
        let gpu = readRow(engine.adjustPicture(source, with: adjustments), engine: engine)
        for (input, output) in zip(colourGrid, gpu) {
            let cpu = ColourReference.picture(input, adjustments)
            #expect(maxDifference(output, cpu) < 0.004, "\(setting) \(input): GPU \(output) CPU \(cpu)")
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func sceneKernelMatchesItsCPUReferenceIncludingAutoAndPictureShape() {
    let engine = GradeEngine()
    // Scene light from 7 stops under to 6 stops over gray, in assorted colours, plus gray, black and the clip.
    var scene: [SIMD3<Float>] = []
    for index in 0..<36 {
        let level = 0.18 * exp2(Float(index % 13) - 7 + Float(index) / 36)
        let colour = SIMD3<Float>(0.4 + Float(index % 3) * 0.4, 0.3 + Float(index % 5) * 0.25, 0.2 + Float(index % 7) * 0.2)
        scene.append(colour * (level / dot(colour, ColourReference.lumaWeights)))
    }
    scene += [SIMD3(repeating: 0.18), SIMD3(repeating: 0), SIMD3(repeating: 11.6), SIMD3(repeating: 2)]
    let source = slog3Row(scene)
    let encoded = scene.map { SIMD3(slog3($0.x), slog3($0.y), slog3($0.z)) }

    struct Case {
        var rendering: LogRendering
        var auto: AutoAdjustment?
        var picture = PictureAdjustments()
    }
    var cases: [Case] = [Case(rendering: .standard, auto: nil)]
    var shaped = Case(rendering: .standard,
                      auto: AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 0.4,
                                           gains: SIMD3(0.95, 1, 1.06), blackPoint: 0.02))
    shaped.picture.exposure = 0.4
    shaped.picture.warmth = 0.3
    shaped.picture.tint = -0.2
    shaped.picture.contrast = 0.5
    shaped.picture.highlights = -1
    shaped.picture.shadows = 1
    cases.append(shaped)
    var punchy = Case(rendering: .punchy, auto: AutoAdjustment(mode: .tone, scope: .clip, sampleCount: 1,
                                                               exposureStops: -1, blackPoint: 0.05))
    punchy.picture.contrast = -1
    punchy.picture.highlights = 1
    punchy.picture.shadows = -1
    cases.append(punchy)
    var neutral = Case(rendering: .neutral, auto: AutoAdjustment(mode: .color, scope: .clip, sampleCount: 1,
                                                                 gains: SIMD3(1.08, 1, 0.9)))
    neutral.picture.exposure = -2
    neutral.picture.contrast = 1
    cases.append(neutral)

    for testCase in cases {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = testCase.rendering
        grade.autoMode = testCase.auto?.mode ?? .off
        grade.autoAdjustment = testCase.auto
        grade.picture = testCase.picture
        let development = SceneDevelopment(grade: grade, auto: testCase.auto)
        let gpu = readRow(engine.render(source, with: grade), engine: engine)
        for (index, output) in gpu.enumerated() {
            let cpu = development.reference(encoded[index])
            #expect(maxDifference(output, cpu) < 0.005, "\(testCase.rendering) scene \(scene[index]): GPU \(output) CPU \(cpu)")
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func displayAutoKernelMatchesItsCPUReference() {
    let engine = GradeEngine()
    let source = encodedRow(colourGrid)
    let adjustments = [
        AutoAdjustment(mode: .auto, scope: .still, sampleCount: 1, exposureStops: 0.6, gains: SIMD3(1.05, 1, 0.93),
                       blackPoint: 0.03, whitePoint: 0.9, highlightPeak: 1.4),
        AutoAdjustment(mode: .color, scope: .still, sampleCount: 1, gains: SIMD3(0.94, 1, 1.07)),
        AutoAdjustment(mode: .tone, scope: .still, sampleCount: 1, exposureStops: -0.5, blackPoint: 0.1,
                       whitePoint: 0.3, highlightPeak: 0.34),
    ]
    for adjustment in adjustments {
        let gpu = readRow(adjustment.apply(to: source), engine: engine)
        for (input, output) in zip(colourGrid, gpu) {
            let cpu = ColourReference.auto(input, adjustment)
            #expect(maxDifference(output, cpu) < 0.004 * max(1, cpu.max()), "\(adjustment.mode) \(input): GPU \(output) CPU \(cpu)")
        }
    }
}

// MARK: - Contrast, Highlights and Shadows on the scene curve

@Test(.fastTest, .timeLimit(.minutes(1))) func sceneContrastHighlightsAndShadowsHoldGrayBlackAndTheClip() {
    let engine = GradeEngine()
    let levels = (0...240).map { 0.18 * exp2(Float($0) / 16 - 9) } + [11.6]
    let source = slog3Row(levels.map { SIMD3(repeating: $0) })
    let gray = levels.firstIndex { abs($0 - 0.18) < 0.0001 }!
    func render(contrast: Double = 0, highlights: Double = 0, shadows: Double = 0,
                rendering: LogRendering = .standard) -> [Float] {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.autoMode = .off
        grade.rendering = rendering
        grade.picture.contrast = contrast
        grade.picture.highlights = highlights
        grade.picture.shadows = shadows
        return readRow(engine.render(source, with: grade), engine: engine).map(\.x)
    }
    for rendering in LogRendering.allCases {
        for contrast in [-1.0, 0, 1] { for highlights in [-1.0, 0, 1] { for shadows in [-1.0, 0, 1] {
            let out = render(contrast: contrast, highlights: highlights, shadows: shadows, rendering: rendering)
            let label = "\(rendering) contrast \(contrast) highlights \(highlights) shadows \(shadows)"
            // Middle gray renders at encoded 0.409 and the sensor clip at display white, whatever the controls.
            #expect(abs(out[gray] - 0.409) < 0.004, "\(label): gray \(out[gray])")
            #expect(out[levels.count - 1] > 0.995, "\(label): clip \(out[levels.count - 1])")
            #expect(out[0] < 0.01, "\(label): black \(out[0])")
            for (lower, upper) in zip(out, out.dropFirst()) {
                #expect(upper >= lower - 0.002, "\(label): tone reversal")
            }
        } } }
    }
    let base = render()
    let index = { (stops: Float) in levels.firstIndex { abs(log2($0 / 0.18) - stops) < 0.01 }! }
    // Highlights act above gray, Shadows below it, each in its own direction.
    #expect(render(highlights: -1)[index(1.5)] < base[index(1.5)] - 0.08)
    #expect(render(highlights: 1)[index(1.5)] > base[index(1.5)] + 0.05)
    #expect(abs(render(highlights: -1)[index(-3)] - base[index(-3)]) < 0.002)
    #expect(render(shadows: 1)[index(-3)] > base[index(-3)] + 0.05)
    #expect(render(shadows: -1)[index(-3)] < base[index(-3)] - 0.02)
    #expect(abs(render(shadows: 1)[index(1.5)] - base[index(1.5)]) < 0.002)
    // Contrast steepens the curve about gray.
    func spread(_ out: [Float]) -> Float { out[index(1)] - out[index(-1)] }
    #expect(spread(render(contrast: 1)) > spread(base) + 0.1)
    #expect(spread(render(contrast: -1)) < spread(base) - 0.08)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func technicalLUTSourcesKeepDisplaySpaceContrast() throws {
    // A log clip developed by a technical LUT is display-referred, so Contrast stays the display control.
    var grade = Grade()
    grade.input = .slog3Cine
    grade.technicalLook = try Cube(text: "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n", name: "Identity")
    #expect(!grade.rendersScene)
    let engine = GradeEngine()
    let ramp: [Float] = [0.1, 0.25, 0.409, 0.6, 0.9]
    let source = encodedRow(ramp.map { SIMD3(repeating: $0) })
    grade.autoMode = .off
    grade.picture.contrast = 1
    var display = PictureAdjustments()
    display.contrast = 1
    let rendered = readRow(engine.render(source, with: grade), engine: engine)
    for (index, value) in ramp.enumerated() {
        #expect(abs(rendered[index].x - ColourReference.picture(SIMD3(repeating: value), display).x) < 0.003)
    }
}

// MARK: - Oklab saturation, vibrance and the soft gamut knee

@Test(.fastTest, .timeLimit(.minutes(1))) func saturationScalesOklabChromaAtConstantLightnessAndHue() {
    let engine = GradeEngine()
    let muted = SIMD3<Float>(0.5, 0.45, 0.42)
    let vivid: [SIMD3<Float>] = [SIMD3(0.9, 0.25, 0.1), SIMD3(0.2, 0.3, 0.75), SIMD3(0.3, 0.7, 0.35), SIMD3(0.1, 0.9, 0.2)]
    let source = encodedRow([muted] + vivid)
    func render(_ amount: Double) -> [SIMD3<Float>] {
        var adjustments = PictureAdjustments()
        adjustments.saturation = amount
        return readRow(engine.adjustPicture(source, with: adjustments), engine: engine)
    }
    let a = ColourReference.oklch(muted)
    for (amount, gain) in [(0.5, Float(1.5)), (1.0, 2.0)] {
        let b = ColourReference.oklch(render(amount)[0])
        #expect(abs(b.chroma / a.chroma - gain) < 0.03)
        #expect(abs(b.lightness - a.lightness) < 0.003 && hueDelta(a.hue, b.hue) < 1)
    }
    // Full desaturation lands on the neutral of equal Oklab lightness.
    for (input, output) in zip([muted] + vivid, render(-1)) {
        #expect(output.max() - output.min() < 0.003)
        #expect(abs(ColourReference.oklch(output).lightness - ColourReference.oklch(input).lightness) < 0.004)
    }
    // A boost on vivid colours approaches the gamut boundary along its hue line: in range, never less
    // chroma than before, and more chroma for more saturation.
    var previous = vivid.map { ColourReference.oklch($0).chroma }
    for step in 1...10 {
        let out = render(Double(step) / 10)
        for (index, colour) in vivid.enumerated() {
            let before = ColourReference.oklch(colour), after = ColourReference.oklch(out[index + 1])
            #expect(out[index + 1].min() >= -0.001 && out[index + 1].max() <= 1.001)
            #expect(after.chroma >= before.chroma * 0.995)
            #expect(after.chroma >= previous[index] - 0.002)
            #expect(hueDelta(before.hue, after.hue) < 1.5 && abs(after.lightness - before.lightness) < 0.004)
            previous[index] = after.chroma
        }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func vibranceGivesSkinTonesLessBoost() {
    let engine = GradeEngine()
    let skin: [SIMD3<Float>] = [SIMD3(0.78, 0.57, 0.46), SIMD3(0.62, 0.44, 0.35), SIMD3(0.22, 0.15, 0.12)]
    let other: [SIMD3<Float>] = [SIMD3(0.42, 0.47, 0.55), SIMD3(0.45, 0.52, 0.42)]
    let source = encodedRow(skin + other)
    func gains(_ amount: Double) -> [Float] {
        var adjustments = PictureAdjustments()
        adjustments.vibrance = amount
        let out = readRow(engine.adjustPicture(source, with: adjustments), engine: engine)
        return zip(skin + other, out).map { ColourReference.oklch($1).chroma / ColourReference.oklch($0).chroma }
    }
    for value in skin { #expect(ColourReference.skinKey(value) > 0.95) }
    for value in other { #expect(ColourReference.skinKey(value) < 0.05) }
    let boost = gains(1)
    // Skin gets 40% of the boost a muted colour of its saturation would get; other muted colours get all of it.
    for gain in boost.prefix(3) { #expect(gain > 1.15 && gain < 1.3) }
    for gain in boost.suffix(2) { #expect(gain > 1.65 && gain < 1.9) }
    // Reducing vibrance is not protected.
    for gain in gains(-1).prefix(3) { #expect(gain < 0.5) }
}

// MARK: - RAW scene development

@Test(.fastTest, .timeLimit(.minutes(1))) func linearRawLightRendersThroughTheSceneCurve() {
    let engine = GradeEngine()
    // Colour-managed linear light, as a developed RAW arrives (PreviewMedia keeps it in extended linear sRGB),
    // including deep shadow and light above 1. The scene kernel must read this light itself.
    let light: [SIMD3<Float>] = [SIMD3(repeating: 0.18), SIMD3(repeating: 0.005), SIMD3(repeating: 1.6),
                                 SIMD3(1.4, 0.9, 0.5), SIMD3(0.09, 0.05, 0.03), SIMD3(0.02, 0.06, 0.12),
                                 SIMD3(repeating: 0.7), SIMD3(repeating: 0.011)]
    let values: [Float] = light.flatMap { [$0.x, $0.y, $0.z, 1] }
    let source = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                         bytesPerRow: values.count * 4, size: CGSize(width: light.count, height: 1), format: .RGBAf,
                         colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
    // The working-space value of that light follows the CoreMedia709 profile (about gamma 1.96), so the camera
    // BT.709 inverse OETF misreads it: about twice the light at 0.011. The checks below separate the two readings.
    let working = readRow(source, engine: engine)
    let misread = working.map(ColourReference.linear)
    #expect(misread[7].x > light[7].x * 1.6, "working code \(working[7].x) decodes to \(misread[7].x)")
    for (exposure, highlights) in [(0.0, 0.0), (0.7, -1.0), (-1.0, 1.0)] {
        var grade = Grade()
        grade.input = .cameraRaw
        grade.autoMode = .off
        grade.picture.exposure = exposure
        grade.picture.highlights = highlights
        let development = SceneDevelopment(grade: grade, auto: nil)
        let gpu = readRow(engine.render(source, with: grade), engine: engine)
        for (index, output) in gpu.enumerated() {
            #expect(maxDifference(output, development.reference(light[index])) < 0.005, "\(index): \(output)")
        }
        // The misreading renders the 0.011 shadow visibly brighter than the light it carries.
        #expect(development.reference(misread[7]).x > development.reference(light[7]).x * 1.2)
        if exposure == 0, highlights == 0 {
            // Independent of the kernel mirror: the scene rendering of the original linear triples.
            let rendering = SceneRendering(grade.rendering, sceneWhite: SceneRendering.rawWhite)
            for (index, output) in gpu.enumerated() {
                #expect(maxDifference(output, rendering.display(light[index])) < 0.005, "\(index): \(output)")
            }
            #expect(abs(gpu[0].x - 0.409) < 0.004)
            // The RAW white renders as display white rather than light gray.
            #expect(gpu[2].min() > 0.995)
        }
    }
    // Control: S-Log3 code 420 is numerical camera code, and its 18% gray renders to the same 0.409.
    var log = Grade()
    log.input = .slog3Cine
    log.autoMode = .off
    #expect(abs(readRow(engine.render(encodedRow([SIMD3(repeating: 420.0 / 1023)]), with: log), engine: engine)[0].x
                - 0.409) < 0.004)
    // Normalizing for Auto returns the scene light, which Auto reads with its documented working-code decode.
    var grade = Grade()
    grade.input = .cameraRaw
    let normalized = readRow(engine.normalize(source, with: grade), engine: engine)
    for (index, value) in normalized.enumerated() where light[index].max() <= 1 {
        let decoded = ColourReference.linear(value)
        #expect(maxDifference(decoded, light[index]) < min(0.003, max(0.0005, 0.03 * light[index].max())), "\(index): \(decoded)")
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func sonyRawDevelopsToLinearSceneLight() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Samples/Extra/Sony-RX100V-Flower.ARW")
    let engine = GradeEngine()
    let display = try engine.openStill(url, preview: true)
    let scene = try engine.openStill(url, preview: true, input: .cameraRaw)
    #expect(display.extent == scene.extent)
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    func luminance(_ image: CIImage) -> (median: Float, peak: Float) {
        let small = image.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": 256 / image.extent.width])
        let rect = small.extent.integral
        var pixels = [Float](repeating: 0, count: Int(rect.width) * Int(rect.height) * 4)
        engine.context.render(small, toBitmap: &pixels, rowBytes: Int(rect.width) * 16, bounds: rect, format: .RGBAf,
                              colorSpace: linear)
        var values: [Float] = []
        var peak: Float = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            values.append(0.2126 * pixels[index] + 0.7152 * pixels[index + 1] + 0.0722 * pixels[index + 2])
            peak = max(peak, pixels[index], pixels[index + 1], pixels[index + 2])
        }
        values.sort()
        return (values[values.count / 2], peak)
    }
    let boosted = luminance(display), sceneLight = luminance(scene)
    // Without the global tone curve the median is darker; probed 0.095 against 0.179 at a 600 px preview.
    #expect(sceneLight.median < boosted.median * 0.8)
    #expect(sceneLight.median > boosted.median * 0.3)
    // Extended range keeps some headroom (probed peak 1.56), well under twice display white. The lower bound
    // rejects a development clipped at display white.
    #expect(sceneLight.peak > 1.1, "peak \(sceneLight.peak)")
    #expect(sceneLight.peak < 2)

    var grade = Grade()
    grade.input = .cameraRaw
    grade.autoMode = .off
    let rendered = engine.render(scene, with: grade)
    let row = readRow(rendered.cropped(to: CGRect(x: 0, y: rendered.extent.midY.rounded(.down),
                                                  width: rendered.extent.width, height: 1)), engine: engine)
    #expect(row.allSatisfy { $0.min() >= -0.001 && $0.max() <= 1.001 })
}

// MARK: - Grain after the crop, at output resolution

@Test(.fastTest, .timeLimit(.minutes(1))) func grainIsPlacedOnTheDeliveredFrame() {
    let engine = GradeEngine()
    var grade = Grade()
    grade.autoMode = .off
    grade.styleLayers = [.init(styleKey: "natural", texture: StyleTexture(grain: 1))]
    // A crop delivers the same grain as an uncropped picture of the crop's size: grain is laid on the delivered
    // frame, not on the source and then cropped.
    let large = flat(SIMD3(repeating: 0.45), CGRect(x: 0, y: 0, width: 800, height: 600))
    let small = flat(SIMD3(repeating: 0.45), CGRect(x: 0, y: 0, width: 400, height: 300))
    var cropped = grade
    cropped.cropRectangle = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    func worst(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>]) -> Float {
        zip(a, b).map { simd_reduce_max(simd_abs($0 - $1)) }.max() ?? .infinity
    }
    let window = CGRect(x: 0, y: 140, width: 400, height: 20)
    let croppedGrain = readRGBA(engine.render(large, with: cropped), rect: window, engine: engine)
    #expect(worst(croppedGrain, readRGBA(engine.render(small, with: grade), rect: window, engine: engine)) < 0.001)
    #expect(Set(croppedGrain.map(\.x)).count > 100)

    // Straightening resamples the picture, not the grain: the grain matches an unwarped frame of the delivered size.
    var straightened = grade
    straightened.geometry.straighten = 7
    let turned = engine.render(large, with: straightened)
    let delivered = engine.render(flat(SIMD3(repeating: 0.45), CGRect(origin: .zero, size: turned.extent.size)), with: grade)
    let centre = CGRect(x: (turned.extent.midX - 64).rounded(), y: turned.extent.midY.rounded(), width: 128, height: 8)
    #expect(worst(readRGBA(turned, rect: centre, engine: engine), readRGBA(delivered, rect: centre, engine: engine)) < 0.002)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func exportsAddGrainAtOutputResolution() throws {
    // A small picture enlarged six times into 1080p gets grain sized for 1080p, not enlarged source grain.
    let engine = GradeEngine()
    let source = flat(SIMD3(repeating: 0.45), CGRect(x: 0, y: 0, width: 320, height: 180))
    var grade = Grade()
    grade.autoMode = .off
    grade.styleLayers = [.init(styleKey: "natural", texture: StyleTexture(grain: 1))]
    let plan = try ProductionExport.Configuration(source: URL(fileURLWithPath: "/synthetic.mp4"), preset: "youtube-1080p",
                                                  settings: [:])
        .resolve(bounds: source.extent, grade: Grade(), aspect: "keep", ext: "mp4")
    #expect(plan.width == 1920 && plan.height == 1080)
    let frame = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true, time: 0.5)
    let values = readRGBA(frame, rect: CGRect(x: 896, y: 540, width: 128, height: 1), engine: engine).map(\.x)
    let mean = values.reduce(0, +) / Float(values.count)
    let centred = values.map { $0 - mean }
    let energy = centred.reduce(0) { $0 + $1 * $1 }
    let correlation = zip(centred, centred.dropFirst()).reduce(Float(0)) { $0 + $1.0 * $1.1 } / energy
    #expect(energy > 0)
    // Native 1080p grain measures 0.15-0.8 (grainSoftensWithOutputResolution); six-times enlarged grain exceeds 0.9.
    #expect(correlation < 0.8, "neighbour correlation \(correlation)")
    // The preview of the same plan places grain the same way.
    let preview = ProductionExport.renderPreview(source, plan: plan, grade: grade, engine: engine, time: 0.5)
    #expect(readRGBA(preview, rect: CGRect(x: 0, y: 540, width: 1920, height: 1), engine: engine)
            == readRGBA(frame, rect: CGRect(x: 0, y: 540, width: 1920, height: 1), engine: engine))
}

// MARK: - Export fill, matte and padding

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1))) struct ExportFillColourTests {
    private static let video = URL(fileURLWithPath: "/synthetic.mp4")
    private static let still = URL(fileURLWithPath: "/synthetic.jpg")

    private func plan(source: URL = ExportFillColourTests.video, preset: String, settings: [String: String],
                      bounds: CGRect, ext: String? = nil) throws -> ProductionExport.Plan {
        try ProductionExport.Configuration(source: source, preset: preset, settings: settings)
            .resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: ext ?? (source == Self.video ? "mp4" : "jpg"))
    }

    @Test func videoPaddingUsesTheFillColour() throws {
        let engine = GradeEngine()
        let source = flat(SIMD3(repeating: 1), CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let story = try plan(preset: "instagram-story", settings: ["fillColor": "#336699"], bounds: source.extent)
        #expect(story.fill == nil && story.fillColor == "336699")
        let frame = bytes(ProductionExport.render(source, plan: story, grade: Grade(), engine: engine, opaque: true),
                          engine: engine)
        let padding = frame.pixel(540, 100)
        #expect(abs(padding.x - 0x33) <= 1 && abs(padding.y - 0x66) <= 1 && abs(padding.z - 0x99) <= 1)
        #expect(frame.pixel(540, 960) == SIMD4(255, 255, 255, 255))
        // Without a fill colour the padding stays black.
        let black = try plan(preset: "instagram-story", settings: [:], bounds: source.extent)
        #expect(black.fillColor == nil)
        #expect(bytes(ProductionExport.render(source, plan: black, grade: Grade(), engine: engine, opaque: true),
                      engine: engine).pixel(540, 100) == SIMD4(0, 0, 0, 255))
        // The colour belongs to Color fill on opaque outputs, and must be a six-digit colour.
        #expect(try plan(preset: "instagram-story", settings: ["fill": "blur", "fillColor": "336699"],
                         bounds: source.extent).fillColor == nil)
        #expect(try plan(source: Self.still, preset: "custom", settings: ["format": "png", "aspect": "1:1", "fillColor": "336699"],
                         bounds: source.extent, ext: "png").fillColor == nil)
        #expect(throws: LuttyError.self) {
            try ProductionExport.Configuration(source: Self.video, preset: "instagram-story", settings: ["fillColor": "blue"])
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.Configuration(source: Self.video, preset: "prototype", settings: ["fillColor": "336699"])
        }
        let decoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONEncoder().encode(story))
        #expect(decoded.fillColor == "336699")
    }

    @Test func jpegPaddingAndTransparencyUseTheirOwnColours() throws {
        let engine = GradeEngine()
        // A picture transparent on its left half: its transparency shows the JPEG background, the padding the fill.
        let half = flat(SIMD3(repeating: 0.2), CGRect(x: 500, y: 0, width: 500, height: 1000))
        let source = half.composited(over: CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        let wide = try plan(source: Self.still, preset: "custom",
                            settings: ["aspect": "2:1", "longEdge": "1000", "jpegBackground": "ffffff", "fillColor": "ff0000"],
                            bounds: source.extent)
        #expect(wide.width == 1000 && wide.height == 500)
        let frame = bytes(ProductionExport.renderPreview(source, plan: wide, grade: Grade(), engine: engine), engine: engine)
        #expect(frame.pixel(100, 250) == SIMD4(255, 0, 0, 255))
        #expect(frame.pixel(300, 250) == SIMD4(255, 255, 255, 255))
        #expect(frame.pixel(700, 250).x < 140)
    }
}
