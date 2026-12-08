import CoreGraphics
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

// MARK: - Helpers

private func row(_ encoded: [SIMD3<Float>], height: Int = 1) -> CIImage {
    let values: [Float] = encoded.flatMap { [$0.x, $0.y, $0.z, 1] }
    let image = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                        bytesPerRow: values.count * 4, size: CGSize(width: encoded.count, height: 1), format: .RGBAf,
                        colorSpace: GradeEngine.rec709)
    guard height > 1 else { return image }
    return image.clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: encoded.count, height: height))
}

private func gray(_ values: [Float], height: Int = 1) -> CIImage {
    row(values.map { SIMD3(repeating: $0) }, height: height)
}

/// One row of working-space (encoded Rec.709) values, read from the middle of the image.
private func values(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    let line = CGRect(x: image.extent.minX, y: (image.extent.midY - 0.5).rounded(.down), width: CGFloat(count), height: 1)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: line, format: .RGBAf,
                          colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private struct Bitmap {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    /// Top-left origin, as Core Image writes bitmaps.
    func pixel(_ x: Int, _ y: Int) -> SIMD4<Int> {
        let offset = (y * width + x) * 4
        return SIMD4(Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]), Int(pixels[offset + 3]))
    }

    func luma(_ x: Int, _ y: Int) -> Int { pixel(x, y).y }
}

private func bitmap(_ image: CIImage, engine: GradeEngine) -> Bitmap {
    let width = Int(image.extent.width.rounded())
    let height = Int(image.extent.height.rounded())
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    engine.context.render(image, toBitmap: &pixels, rowBytes: width * 4, bounds: image.extent, format: .RGBA8,
                          colorSpace: GradeEngine.sRGB)
    return Bitmap(width: width, height: height, pixels: pixels)
}

private func from709(_ x: Float) -> Float { x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1 / 0.45) }

private func oklab(_ encoded: SIMD3<Float>) -> (lightness: Float, chroma: Float, hue: Float) {
    let r = from709(encoded.x), g = from709(encoded.y), b = from709(encoded.z)
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
    let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, hypot(a, bb), atan2(bb, a) * 180 / .pi)
}

/// CPU mirror of the picture kernel's neutral tone path: highlights, shadows and brilliance,
/// then pivoted contrast, then the Black Point toe.
private func referenceTone(_ input: Double, contrast: Double, brilliance: Double, highlights: Double,
                           shadows: Double, blackPoint: Double) -> Double {
    var x = input
    if x > 0, x < 1 {
        let inv = 1 - x
        x += 0.85 * shadows * x * inv * inv * inv + 0.85 * highlights * x * x * x * inv
            + 1.80 * brilliance * x * x * inv * inv
    }
    let slope = exp2(contrast * 0.85)
    let pivot = 0.409
    if x > 0, x < 1 {
        x = x < pivot ? pivot * pow(x / pivot, slope) : 1 - (1 - pivot) * pow((1 - x) / (1 - pivot), slope)
    }
    if x < pivot {
        let weight = 1 - max(0, x) / pivot
        x = max(0, x - 0.15 * blackPoint * weight * weight)
    }
    return x
}

private let extremes: [Double] = [-1, 0, 1]

// MARK: - Picture: identity

@Test(.fastTest, .timeLimit(.minutes(1))) func zeroedPictureSlidersAreTheIdentity() {
    let engine = GradeEngine()
    let patches: [SIMD3<Float>] = [
        SIMD3(repeating: 0), SIMD3(repeating: 0.02), SIMD3(repeating: 0.409), SIMD3(repeating: 1),
        SIMD3(0.8, 0.2, 0.1), SIMD3(0.1, 0.5, 0.9), SIMD3(0.31, 0.3, 0.29), SIMD3(1.4, 1.2, 0.9),
    ]
    let source = row(patches, height: 16)
    let untouched = values(source, engine: engine)
    #expect(values(engine.adjustPicture(source, with: PictureAdjustments()), engine: engine) == untouched)

    // Out-of-range input (a hand-edited recipe) is treated as zero and still renders the identity.
    var invalid = PictureAdjustments()
    invalid.blackPoint = .nan
    invalid.vibrance = .infinity
    invalid.tint = -.infinity
    invalid.definition = .nan
    #expect(values(engine.adjustPicture(source, with: invalid), engine: engine) == untouched)

    // A recipe written before these sliders existed decodes them as zero.
    let legacy = try? JSONDecoder().decode(PictureAdjustments.self, from: Data(#"{"exposure":0.5,"warmth":0.2}"#.utf8))
    #expect(legacy?.blackPoint == 0 && legacy?.vibrance == 0 && legacy?.tint == 0 && legacy?.definition == 0)
    #expect(PictureAdjustments().sceneGains == SIMD3<Float>(repeating: 1))
}

// MARK: - Picture: one kernel, no tone inversion

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureKernelMatchesItsToneReferenceForEveryExtremeCombination() {
    let engine = GradeEngine()
    let steps = 256
    let ramp = (0...steps).map { Float($0) / Float(steps) }
    let source = gray(ramp)
    var worstError: Float = 0
    var worstDrop: Float = 0
    for contrast in extremes { for brilliance in extremes { for highlights in extremes {
        for shadows in extremes { for blackPoint in extremes { for vibrance in [-1.0, 1.0] {
            var adjustment = PictureAdjustments()
            adjustment.contrast = contrast
            adjustment.brilliance = brilliance
            adjustment.highlights = highlights
            adjustment.shadows = shadows
            adjustment.blackPoint = blackPoint
            adjustment.vibrance = vibrance
            let out = values(engine.adjustPicture(source, with: adjustment), engine: engine)
            for (index, pixel) in out.enumerated() {
                let expected = Float(referenceTone(Double(ramp[index]), contrast: contrast, brilliance: brilliance,
                                                   highlights: highlights, shadows: shadows, blackPoint: blackPoint))
                worstError = max(worstError, abs(pixel.x - expected))
            }
            for (lower, upper) in zip(out, out.dropFirst()) {
                worstDrop = max(worstDrop, lower.x - upper.x)
            }
            // White never moves. Black moves only when Black Point lifts it.
            #expect(abs(out[steps].x - 1) < 0.002)
            #expect(abs(out[0].x - Float(blackPoint < 0 ? 0.15 : 0)) < 0.002)
        } } }
    } } }
    // The GPU kernel is the reference function (to half-float precision), and never steps down.
    #expect(worstError < 0.002)
    #expect(worstDrop < 0.0003)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureToneReferenceIsStrictlyMonotonicForEverySliderCombination() {
    // The kernel equals this reference (previous test). Here the reference is sampled densely for
    // every corner of the slider cube and a seeded sweep of its interior.
    var combinations: [[Double]] = []
    for contrast in extremes { for brilliance in extremes { for highlights in extremes {
        for shadows in extremes { for blackPoint in extremes {
            combinations.append([contrast, brilliance, highlights, shadows, blackPoint])
        } }
    } } }
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53) * 2 - 1
    }
    for _ in 0..<400 { combinations.append((0..<5).map { _ in next() }) }

    let steps = 4096
    var minimumSlope = Double.infinity
    for combo in combinations {
        var previous = referenceTone(0, contrast: combo[0], brilliance: combo[1], highlights: combo[2],
                                     shadows: combo[3], blackPoint: combo[4])
        var failed = false
        for index in 1...steps {
            let x = Double(index) / Double(steps)
            let y = referenceTone(x, contrast: combo[0], brilliance: combo[1], highlights: combo[2],
                                  shadows: combo[3], blackPoint: combo[4])
            // Deepened blacks rest at zero below the new black point; everything else must rise.
            if y > 0 || previous > 0 {
                if y <= previous { failed = true }
                // Through the midtones the slope also stays well clear of zero.
                if x > 0.2, x < 0.8, previous > 0 { minimumSlope = min(minimumSlope, (y - previous) * Double(steps)) }
            }
            previous = y
        }
        #expect(!failed, "tone inversion for contrast, brilliance, highlights, shadows, blackPoint = \(combo)")
        #expect(abs(previous - 1) < 1e-12)
    }
    // Measured minimum is 0.054 (contrast -1 with the other sliders pulling the same way).
    #expect(minimumSlope > 0.03)
}

/// Saturation and Vibrance scale Oklab chroma at constant lightness, so a ramp of one hue stays ordered in Oklab
/// lightness and in linear-light luminance. Rec.709 weights applied to *encoded* values are not luminance: doubling the
/// chroma of a magenta at constant lightness lowers its encoded green enough to drop that weighted sum by up to 0.0076
/// while Y and L still rise. The CPU reference measured this for these hues with every slider extreme, with no gamut
/// clipping and with GPU output matching the reference.
@Test(.fastTest, .timeLimit(.minutes(1))) func colouredRampsKeepTheirLuminanceOrderUnderSaturationAndVibrance() {
    let engine = GradeEngine()
    let hues: [SIMD3<Float>] = [SIMD3(1, 0.6, 0.3), SIMD3(0.3, 0.7, 1), SIMD3(0.5, 1, 0.45), SIMD3(1, 0.45, 0.9)]
    let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    func luminance(_ encoded: SIMD3<Float>) -> Float { dot(ColourReference.linear(simd_max(encoded, .zero)), weights) }
    for hue in hues {
        let ramp = (0...128).map { hue * (Float($0) / 128) }
        let source = row(ramp)
        for saturation in extremes { for vibrance in extremes { for blackPoint in extremes {
            for contrast in [-1.0, 1.0] {
                var adjustment = PictureAdjustments()
                adjustment.saturation = saturation
                adjustment.vibrance = vibrance
                adjustment.blackPoint = blackPoint
                adjustment.contrast = contrast
                let out = values(engine.adjustPicture(source, with: adjustment), engine: engine)
                for (lower, upper) in zip(out, out.dropFirst()) {
                    #expect(luminance(upper) >= luminance(lower) - 0.00002)
                    #expect(oklab(upper).lightness >= oklab(lower).lightness - 0.0005)
                    #expect(upper.min() >= 0)
                }
                // The order is judged on the GPU output, which must still follow the CPU reference.
                var worst: Float = 0
                for (input, output) in zip(ramp, out) {
                    let difference = output - ColourReference.picture(input, adjustment)
                    worst = max(worst, abs(difference.x), abs(difference.y), abs(difference.z))
                }
                #expect(worst < 0.003, "GPU differs from the CPU reference by \(worst)")
            }
        } } }
    }
}

// MARK: - Picture: neutrality

@Test(.fastTest, .timeLimit(.minutes(1))) func neutralGraysStayNeutralExceptUnderWarmthAndTint() {
    let engine = GradeEngine()
    let ramp = (0...64).map { Float($0) / 64 }
    let source = gray(ramp, height: 32)
    var worst: Float = 0
    for blackPoint in extremes { for vibrance in extremes { for saturation in extremes {
        for definition in [0.0, 1.0] { for contrast in [-1.0, 1.0] {
            var adjustment = PictureAdjustments()
            adjustment.blackPoint = blackPoint
            adjustment.vibrance = vibrance
            adjustment.saturation = saturation
            adjustment.definition = definition
            adjustment.contrast = contrast
            adjustment.exposure = 0.7
            adjustment.shadows = 0.6
            adjustment.highlights = -0.6
            adjustment.brilliance = 0.4
            for pixel in values(engine.adjustPicture(source, with: adjustment), engine: engine) {
                worst = max(worst, pixel.max() - pixel.min())
            }
        } }
    } } }
    #expect(worst < 0.0015)

    // Warmth and Tint are the two colour-balance axes. Tint leaves red and blue equal and moves
    // green against them: magenta when positive, green when negative.
    let mid = gray([0.5])
    var magenta = PictureAdjustments()
    magenta.tint = 1
    let magentaOut = values(engine.adjustPicture(mid, with: magenta), engine: engine)[0]
    #expect(abs(magentaOut.x - magentaOut.z) < 0.001)
    #expect(magentaOut.x > magentaOut.y + 0.04)
    var green = PictureAdjustments()
    green.tint = -1
    let greenOut = values(engine.adjustPicture(mid, with: green), engine: engine)[0]
    #expect(abs(greenOut.x - greenOut.z) < 0.001)
    #expect(greenOut.y > greenOut.x + 0.04)

    // Like Warmth, Tint is not an exposure control: a neutral keeps its luminance within 3%.
    let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    func luminance(_ pixel: SIMD3<Float>) -> Float {
        dot(SIMD3(from709(pixel.x), from709(pixel.y), from709(pixel.z)), weights)
    }
    var warm = PictureAdjustments()
    warm.warmth = 1
    let warmOut = values(engine.adjustPicture(mid, with: warm), engine: engine)[0]
    let neutralLuminance = from709(0.5)
    for out in [magentaOut, greenOut, warmOut] {
        #expect(abs(luminance(out) / neutralLuminance - 1) < 0.03)
    }
    #expect(warmOut.x > warmOut.y && warmOut.y > warmOut.z)
    #expect(abs(warmOut.y - 0.5) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func tintActsOnceOnSceneLightForLogSources() {
    // Exposure, Warmth and Tint scale scene light ahead of the rendering curve. Tint must take the
    // same route as Warmth, and must not be applied a second time by the display kernel.
    func encode(_ value: Float) -> Float {
        value >= 0.01125 ? (420 + 261.5 * log10((value + 0.01) / 0.19)) / 1023
            : (value * (171.2102946929 - 95) / 0.01125 + 95) / 1023
    }
    let engine = GradeEngine()
    let scene: [Float] = [0.05, 0.18, 0.6]
    let source = gray(scene.map(encode))
    var grade = Grade()
    grade.autoMode = .off
    grade.input = .slog3Cine
    grade.rendering = .standard
    grade.picture.tint = 1
    grade.picture.warmth = -0.5
    let gains = grade.picture.sceneGains
    #expect(abs(gains.x - 0.9 * 1.2) < 1e-5 && abs(gains.y - 0.92) < 1e-5 && abs(gains.z - 1.11 * 1.2) < 1e-5)
    let rendering = SceneRendering(.standard, sceneWhite: SceneRendering.defaultWhite * min(1, gains.min()))
    let out = values(engine.render(source, with: grade), engine: engine)
    for (level, pixel) in zip(scene, out) {
        let expected = rendering.display(SIMD3(repeating: level) * gains)
        #expect(simd_reduce_max(simd_abs(pixel - expected)) < 0.004)
    }
}

// MARK: - Picture: Black Point

@Test(.fastTest, .timeLimit(.minutes(1))) func blackPointReshapesOnlyTheToe() {
    let engine = GradeEngine()
    let levels: [Float] = [0, 0.05, 0.2, 0.3, 0.409, 0.6, 0.9, 1]
    let source = gray(levels)
    var deepen = PictureAdjustments()
    deepen.blackPoint = 1
    let deep = values(engine.adjustPicture(source, with: deepen), engine: engine).map(\.x)
    #expect(deep[0] == 0 && deep[1] == 0)
    #expect(deep[2] > 0.14 && deep[2] < 0.19)
    #expect(deep[3] > deep[2] && deep[3] < 0.3)
    var lift = PictureAdjustments()
    lift.blackPoint = -1
    let lifted = values(engine.adjustPicture(source, with: lift), engine: engine).map(\.x)
    #expect(abs(lifted[0] - 0.15) < 0.001)
    #expect(lifted[1] > lifted[0] && lifted[2] > lifted[1] && lifted[3] > lifted[2])
    #expect(lifted[2] > 0.2 && lifted[2] < 0.25)
    // Middle gray and everything above it are untouched in both directions.
    for index in 4..<levels.count {
        #expect(abs(deep[index] - levels[index]) < 0.0006)
        #expect(abs(lifted[index] - levels[index]) < 0.0006)
    }
    // Half strength is half the move at black.
    lift.blackPoint = -0.5
    #expect(abs(values(engine.adjustPicture(source, with: lift), engine: engine)[0].x - 0.075) < 0.001)
}

// MARK: - Picture: Vibrance

@Test(.fastTest, .timeLimit(.minutes(1))) func vibranceScalesPerceptualChromaByHowMutedAColourIs() {
    let engine = GradeEngine()
    // A muted blue-gray: the muted beige used before is skin-hued, and skin now gets less boost.
    let muted = SIMD3<Float>(0.42, 0.47, 0.55)
    let skin = SIMD3<Float>(0.78, 0.57, 0.46)
    let vivid = SIMD3<Float>(0.9, 0.25, 0.1)
    let primary = SIMD3<Float>(1, 0, 0)
    let patches = [muted, skin, vivid, primary, SIMD3(0.2, 0.3, 0.75), SIMD3(0.3, 0.7, 0.35), SIMD3(0.04, 0.03, 0.02)]
    let source = row(patches)
    var boost = PictureAdjustments()
    boost.vibrance = 1
    let boosted = values(engine.adjustPicture(source, with: boost), engine: engine)
    var gains: [Float] = []
    for (before, after) in zip(patches, boosted) {
        let a = oklab(before), b = oklab(after)
        // Lightness and hue hold; only chroma moves, and the result stays in gamut.
        #expect(abs(a.lightness - b.lightness) < 0.004)
        if a.chroma > 0.02 { #expect(abs(a.hue - b.hue) < 1.5) }
        #expect(after.min() >= 0 && after.max() <= 1.001)
        gains.append(b.chroma / a.chroma)
    }
    // Muted colours gain the most, skin 40% of its boost, vivid colours little, and a full primary nothing.
    #expect(gains[0] > 1.6 && gains[0] < 1.9)
    #expect(gains[1] > 1.15 && gains[1] < 1.3)
    #expect(gains[2] > 1.0 && gains[2] < 1.2)
    #expect(abs(gains[3] - 1) < 0.01)
    #expect(simd_reduce_max(simd_abs(boosted[3] - primary)) < 0.002)

    var mute = PictureAdjustments()
    mute.vibrance = -1
    let reduced = values(engine.adjustPicture(source, with: mute), engine: engine)
    #expect(oklab(reduced[0]).chroma < 0.25 * oklab(muted).chroma)
    #expect(oklab(reduced[2]).chroma > 0.8 * oklab(vivid).chroma)
    #expect(abs(oklab(reduced[0]).lightness - oklab(muted).lightness) < 0.004)

    // Vibrance never reorders chroma along a fixed hue: more saturated in, more saturated out.
    let grayPoint = SIMD3<Float>(repeating: 0.5)
    let target = SIMD3<Float>(0.95, 0.3, 0.12)
    let sweep = row((0...64).map { grayPoint + (target - grayPoint) * (Float($0) / 64) })
    for amount in [-1.0, -0.5, 0.5, 1.0] {
        var adjustment = PictureAdjustments()
        adjustment.vibrance = amount
        let chroma = values(engine.adjustPicture(sweep, with: adjustment), engine: engine).map { oklab($0).chroma }
        for (lower, upper) in zip(chroma, chroma.dropFirst()) {
            #expect(upper >= lower - 0.0015)
        }
    }
}

// MARK: - Picture: Definition

@Test(.fastTest, .timeLimit(.minutes(1))) func definitionRadiusScalesWithImageExtent() {
    let preview = GradeEngine.definitionRadius(for: CGRect(x: 0, y: 0, width: 2400, height: 1600))
    let fullRes = GradeEngine.definitionRadius(for: CGRect(x: 0, y: 0, width: 5472, height: 3648))
    let video = GradeEngine.definitionRadius(for: CGRect(x: 0, y: 0, width: 1080, height: 1920))
    #expect(abs(preview - 48) < 0.001)
    #expect(abs(fullRes - 48 * 5472.0 / 2400.0) < 0.001)
    #expect(abs(video - 0.02 * 1920) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func definitionMatchesBetweenPreviewAndFullResolution() {
    let engine = GradeEngine()
    var adjustment = PictureAdjustments()
    adjustment.definition = 1
    // The same scene at preview size and at twice that: broad shading with finer structure on top.
    func signal(_ x: Float) -> Float {
        0.45 + 0.12 * sin(x * 2 * .pi / 900) + 0.06 * sin(x * 2 * .pi / 70)
    }
    let preview = (0..<2400).map { signal(Float($0) + 0.5) }
    let full = (0..<4800).map { signal((Float($0) + 0.5) / 2) }
    func defined(_ line: [Float]) -> [Float] {
        values(engine.adjustPicture(gray(line, height: 24), with: adjustment), engine: engine).map(\.x)
    }
    let previewResult = defined(preview)
    let fullResult = defined(full)
    let probes = 300..<2100
    let effect = probes.map { abs(previewResult[$0] - preview[$0]) }.max()!
    let mismatch = probes.map { abs(previewResult[$0] - (fullResult[2 * $0] + fullResult[2 * $0 + 1]) / 2) }.max()!
    #expect(effect > 0.02)
    #expect(mismatch < 0.004)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func definitionIsLuminanceOnlyAndKeepsBlackAndWhite() {
    let engine = GradeEngine()
    var adjustment = PictureAdjustments()
    adjustment.definition = 1
    // A hard black-to-white edge with gray texture either side: the worst case for halos and clipping.
    var line = [Float](repeating: 0, count: 1200)
    for index in line.indices {
        let base: Float = index < 600 ? 0 : 1
        line[index] = (index / 40).isMultiple(of: 3) ? base : (index < 600 ? 0.25 : 0.75)
    }
    let result = values(engine.adjustPicture(gray(line, height: 24), with: adjustment), engine: engine)
    for (before, after) in zip(line, result) {
        #expect(after.max() - after.min() < 0.001)
        #expect(after.x >= 0 && after.x <= 1.0005)
        if before == 0 { #expect(after.x < 0.001) }
        if before == 1 { #expect(after.x > 0.999) }
    }
    // Midtones move away from their surround: dark texture beside white darkens, and the reverse.
    #expect(result[590].x < 0.23)
    #expect(result[520].x > 0.27)
    // A flat field has no local contrast to enhance.
    let flat = values(engine.adjustPicture(gray([Float](repeating: 0.4, count: 600), height: 24), with: adjustment),
                      engine: engine)
    #expect(flat.allSatisfy { abs($0.x - 0.4) < 0.0006 })
    // Colour is carried by the luminance change alone, so the channel differences survive.
    let tinted = row([SIMD3<Float>](repeating: SIMD3(0.6, 0.4, 0.3), count: 300)
        + [SIMD3<Float>](repeating: SIMD3(0.3, 0.2, 0.15), count: 300), height: 24)
    let tintedResult = values(engine.adjustPicture(tinted, with: adjustment), engine: engine)
    #expect(abs((tintedResult[295].x - tintedResult[295].y) - 0.2) < 0.002)
    #expect(abs((tintedResult[295].y - tintedResult[295].z) - 0.1) < 0.002)
    #expect(tintedResult[295].x > 0.61)
}

// MARK: - Export fill

@Suite(.fastTest, .timeLimit(.minutes(1))) struct ExportFillTests {
    fileprivate static let video = URL(fileURLWithPath: "/synthetic.mp4")
    fileprivate static let still = URL(fileURLWithPath: "/synthetic.jpg")

    fileprivate static func makePlan(source: URL = ExportFillTests.video, preset: String, settings: [String: String],
                      bounds: CGRect, aspect: String = "keep", ext: String? = nil) throws -> ProductionExport.Plan {
        let configuration = try ProductionExport.Configuration(source: source, preset: preset, settings: settings)
        return try configuration.resolve(bounds: bounds, grade: Grade(), aspect: aspect,
                                         ext: ext ?? (source == Self.video ? "mp4" : "jpg"))
    }

    private func makePlan(source: URL = ExportFillTests.video, preset: String, settings: [String: String],
                      bounds: CGRect, aspect: String = "keep", ext: String? = nil) throws -> ProductionExport.Plan {
        try Self.makePlan(source: source, preset: preset, settings: settings, bounds: bounds, aspect: aspect, ext: ext)
    }

    private func white(_ width: Int, _ height: Int) -> CIImage {
        CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    @Test func fillSettingsResolveIntoThePlan() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(try makePlan(preset: "instagram-story", settings: [:], bounds: bounds).fill == nil)
        #expect(try makePlan(preset: "instagram-story", settings: ["fill": "color"], bounds: bounds).fill == nil)
        let blur = try makePlan(preset: "instagram-story", settings: ["fill": "Blur"], bounds: bounds)
        #expect(blur.fill == .blur && blur.matteWidth == nil && blur.matteColor == nil)
        // A matte without explicit settings is the app's default: a 4% white border.
        let matte = try makePlan(preset: "instagram-story", settings: ["fill": "matte"], bounds: bounds)
        #expect(matte.fill == .matte && matte.matteWidth == 0.04 && matte.matteColor == "ffffff")
        let stillMatte = try makePlan(source: Self.still, preset: "instagram-feed", settings: ["fill": "matte"], bounds: bounds)
        #expect(stillMatte.matteColor == "ffffff" && stillMatte.jpegBackground == "000000")
        let custom = try makePlan(preset: "instagram-story",
                              settings: ["fill": "matte", "matteWidth": "0.1", "matteColor": "#1A2B3C"], bounds: bounds)
        #expect(custom.matteWidth == 0.1 && custom.matteColor == "1a2b3c")
        // The plan round-trips through JSON for the CLI.
        let decoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONEncoder().encode(custom))
        #expect(decoded.fill == .matte && decoded.matteWidth == 0.1 && decoded.matteColor == "1a2b3c")
        // Formats that keep transparency leave padding transparent, and the plan says so.
        let png = try makePlan(source: Self.still, preset: "custom",
                           settings: ["fill": "blur", "format": "png", "aspect": "1:1"], bounds: bounds, ext: "png")
        #expect(png.preservesAlpha && png.fill == nil)

        for settings in [["fill": "gradient"], ["matteWidth": "0.3"], ["matteWidth": "-0.1"], ["matteWidth": "wide"],
                         ["matteColor": "fff"], ["matteColor": "zzzzzz"]] {
            #expect(throws: LuttyError.self) {
                try ProductionExport.Configuration(source: Self.video, preset: "instagram-story", settings: settings)
            }
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.Configuration(source: Self.video, preset: "prototype", settings: ["fill": "blur"])
        }
    }

    @Test func fittedRectUsesWholePixelsWithEqualMargins() throws {
        // Landscape in a portrait frame: full width, equal bars.
        let story = try #require(ProductionExport.fittedRect(for: CGSize(width: 1920, height: 1080),
                                                             in: CGRect(x: 0, y: 0, width: 1080, height: 1920)))
        #expect(story == CGRect(x: 0, y: 656, width: 1080, height: 608))
        // Odd frame and odd picture: margins stay equal and whole.
        let odd = try #require(ProductionExport.fittedRect(for: CGSize(width: 1501, height: 1000),
                                                           in: CGRect(x: 0, y: 0, width: 1001, height: 1001)))
        #expect(odd.minX == 0 && odd.width == 1001)
        #expect(odd.minY == 1001 - odd.maxY && odd.minY == odd.minY.rounded())
        #expect(abs(odd.height - 1001 * 1000.0 / 1501) <= 1)
        // A sub-pixel mismatch fills the frame instead of leaving a partly covered edge.
        let near = try #require(ProductionExport.fittedRect(for: CGSize(width: 6000, height: 4000),
                                                            in: CGRect(x: 0, y: 0, width: 1280, height: 853)))
        #expect(near == CGRect(x: 0, y: 0, width: 1280, height: 853))
        // Offsets carry through, and a degenerate frame is rejected rather than inverted.
        let inset = try #require(ProductionExport.fittedRect(for: CGSize(width: 100, height: 100),
                                                             in: CGRect(x: 43, y: 43, width: 994, height: 1264)))
        #expect(inset == CGRect(x: 43, y: 178, width: 994, height: 994))
        #expect(ProductionExport.fittedRect(for: CGSize(width: 100, height: 100), in: CGRect(x: 0, y: 0, width: 0.5, height: 9)) == nil)
        #expect(ProductionExport.fittedRect(for: .zero, in: CGRect(x: 0, y: 0, width: 10, height: 10)) == nil)
        let sliver = try #require(ProductionExport.fittedRect(for: CGSize(width: 10_000, height: 1),
                                                              in: CGRect(x: 0, y: 0, width: 100, height: 100)))
        #expect(sliver.height >= 1 && sliver.width == 100)
    }

    @Test func blurFillHasNoDarkVignetteAndKeepsThePictureCrisp() throws {
        let engine = GradeEngine()
        let source = white(1920, 1080)
        let plan = try makePlan(preset: "instagram-story", settings: ["fill": "blur"], bounds: source.extent)
        #expect(plan.width == 1080 && plan.height == 1920)
        let frame = bitmap(ProductionExport.render(source, plan: plan, grade: Grade(), engine: engine, opaque: true),
                           engine: engine)
        // The picture occupies rows 656..<1264 at full brightness, with a hard edge.
        #expect(frame.luma(540, 960) == 255)
        #expect(frame.luma(0, 656) == 255 && frame.luma(1079, 1263) == 255)
        // The blurred surround of a white picture is one flat tone right out to the frame corners:
        // extending the picture's edges before the blur keeps black from bleeding in.
        var lowest = 255, highest = 0
        for y in Array(0..<656) + Array(1264..<1920) where y % 7 == 0 || y < 3 || y > 1916 || y == 655 || y == 1264 {
            for x in Array(stride(from: 0, to: 1080, by: 9)) + [1079] {
                lowest = min(lowest, frame.luma(x, y))
                highest = max(highest, frame.luma(x, y))
            }
        }
        #expect(highest - lowest <= 2)
        #expect(lowest > 150 && highest < 215)
        #expect(frame.pixel(3, 3).w == 255)
    }

    @Test func blurFillSurroundFollowsThePictureAtTheFrameEdges() throws {
        let engine = GradeEngine()
        // Left half dark, right half bright. The surround must carry that through to the corners.
        let dark = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 960, height: 1080))
        let source = dark.composited(over: white(1920, 1080))
        let plan = try makePlan(preset: "instagram-story", settings: ["fill": "blur"], bounds: source.extent)
        let frame = bitmap(ProductionExport.render(source, plan: plan, grade: Grade(), engine: engine, opaque: true),
                           engine: engine)
        for y in [0, 300, 1500, 1919] {
            #expect(frame.luma(0, y) < 40)
            #expect(frame.luma(1079, y) > 150)
            // Corners are as bright as the middle of the same edge column.
            #expect(abs(frame.luma(1079, y) - frame.luma(1079, 300)) <= 2)
        }
    }

    @Test func matteAlwaysFramesThePictureOnWholePixels() throws {
        let engine = GradeEngine()
        // Matching aspect: the matte is still a border. 1080 x 1350 at 4% gives 43 px on every side
        // of a 994 x 1264 window; the 4:5 picture fits its width and is centred vertically.
        let matched = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2))
            .cropped(to: CGRect(x: 0, y: 0, width: 1080, height: 1350))
        let feed = try makePlan(preset: "instagram-feed", settings: ["fill": "matte"], bounds: matched.extent)
        #expect(ProductionExport.matteBorder(for: CGSize(width: 1080, height: 1350), plan: feed) == 43)
        let frame = bitmap(ProductionExport.render(matched, plan: feed, grade: Grade(), engine: engine, opaque: true),
                           engine: engine)
        func isMatte(_ x: Int, _ y: Int) -> Bool { frame.luma(x, y) >= 254 }
        func isPicture(_ x: Int, _ y: Int) -> Bool { frame.luma(x, y) < 140 }
        #expect(isMatte(42, 675) && isPicture(43, 675) && isPicture(1036, 675) && isMatte(1037, 675))
        let window = try #require(ProductionExport.fittedRect(for: matched.extent.size,
                                                              in: CGRect(x: 43, y: 43, width: 994, height: 1264)))
        #expect(window.width == 994 && window.minY == 1350 - window.maxY)
        let top = Int(window.minY)
        #expect(isMatte(540, top - 1) && isPicture(540, top) && isPicture(540, 1349 - top) && isMatte(540, 1350 - top))
        // Every pixel is either matte or picture: no blended rows or columns at the picture edge.
        for y in 0..<1350 where y % 3 == 0 || abs(y - top) < 3 || abs(y - (1350 - top)) < 3 {
            for x in [0, 42, 43, 44, 540, 1035, 1036, 1037, 1079] {
                #expect(isMatte(x, y) || isPicture(x, y), "blended pixel at \(x), \(y)")
            }
        }

        // A zero-width matte is no border at all, so the frame is the picture.
        let none = try makePlan(preset: "instagram-feed", settings: ["fill": "matte", "matteWidth": "0"], bounds: matched.extent)
        let bare = bitmap(ProductionExport.render(matched, plan: none, grade: Grade(), engine: engine, opaque: true),
                          engine: engine)
        #expect(bare.luma(0, 0) < 140 && bare.luma(1079, 1349) < 140)
    }

    @Test func upscaledPicturesKeepHardEdgesAgainstTheFill() throws {
        let engine = GradeEngine()
        // A small dark clip enlarged into a white matte: the first and last picture pixels must be
        // as dark as its middle. Unclamped enlargement fades the outer half source pixel into the fill.
        let source = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        for settings in [["fill": "matte"], [:]] {
            let plan = try makePlan(preset: "instagram-feed", settings: settings, bounds: source.extent)
            let frame = bitmap(ProductionExport.render(source, plan: plan, grade: Grade(), engine: engine, opaque: true),
                               engine: engine)
            let inset = settings.isEmpty ? 0.0 : 43.0
            let window = try #require(ProductionExport.fittedRect(
                for: source.extent.size, in: CGRect(x: 0, y: 0, width: 1080, height: 1350).insetBy(dx: inset, dy: inset)))
            let centre = frame.luma(540, 675)
            let fill = settings.isEmpty ? 0 : 255
            let left = Int(window.minX), right = Int(window.maxX) - 1, top = Int(window.minY), bottom = Int(window.maxY) - 1
            #expect(frame.luma(left, 675) == centre && frame.luma(right, 675) == centre)
            #expect(frame.luma(540, top) == centre && frame.luma(540, bottom) == centre)
            #expect(frame.luma(540, top - 1) == fill && frame.luma(540, bottom + 1) == fill)
            if left > 0 { #expect(frame.luma(left - 1, 675) == fill && frame.luma(right + 1, 675) == fill) }
        }
    }

    @Test func matteUsesItsColourAndWidthAtOddSizes() throws {
        let engine = GradeEngine()
        let source = white(1501, 1000)
        let plan = try makePlan(source: Self.still, preset: "custom",
                            settings: ["fill": "matte", "matteWidth": "0.1", "matteColor": "204080",
                                       "aspect": "1:1", "longEdge": "1001"], bounds: source.extent)
        #expect(plan.width == 1001 && plan.height == 1001)
        let frame = bitmap(ProductionExport.renderPreview(source, plan: plan, grade: Grade(), engine: engine), engine: engine)
        let border = Int(ProductionExport.matteBorder(for: CGSize(width: 1001, height: 1001), plan: plan))
        #expect(border == 100)
        let colour = frame.pixel(5, 5)
        #expect(abs(colour.x - 0x20) <= 1 && abs(colour.y - 0x40) <= 1 && abs(colour.z - 0x80) <= 1 && colour.w == 255)
        // Left and right borders are exactly the matte width; the picture is centred vertically.
        #expect(frame.pixel(border - 1, 500).z < 200 && frame.pixel(border, 500) == SIMD4(255, 255, 255, 255))
        #expect(frame.pixel(1000 - border, 500) == SIMD4(255, 255, 255, 255) && frame.pixel(1001 - border, 500).x < 200)
        let column = (0..<1001).map { frame.pixel(500, $0).x == 255 }
        let first = try #require(column.firstIndex(of: true))
        let last = try #require(column.lastIndex(of: true))
        #expect(first == 1000 - last)
        #expect(abs((last - first + 1) - Int((801 * 1000.0 / 1501).rounded())) <= 1)
        // No blended pixels anywhere along the centre lines.
        for index in 0..<1001 {
            let horizontal = frame.pixel(index, 500).x, vertical = frame.pixel(500, index).x
            #expect(horizontal == 255 || abs(horizontal - 0x20) <= 1)
            #expect(vertical == 255 || abs(vertical - 0x20) <= 1)
        }
    }

    @Test func colourFillLeavesNoEdgeLinesOnStillsAndKeepsCoverForNearAspectVideo() throws {
        let engine = GradeEngine()
        func darkestBorder(_ frame: Bitmap) -> Int {
            var lowest = 255
            for x in 0..<frame.width { lowest = min(lowest, frame.luma(x, 0), frame.luma(x, frame.height - 1)) }
            for y in 0..<frame.height { lowest = min(lowest, frame.luma(0, y), frame.luma(frame.width - 1, y)) }
            return lowest
        }
        // 6000 x 4000 to a 1280 long edge is 1280 x 853.33. Fitting that inside 1280 x 853 used to leave
        // quarter-pixel black columns (edge value 209 against 255).
        let large = white(6000, 4000)
        let still = try makePlan(source: Self.still, preset: "custom", settings: ["longEdge": "1280"], bounds: large.extent)
        #expect(still.width == 1280 && still.height == 853)
        #expect(darkestBorder(bitmap(ProductionExport.renderPreview(large, plan: still, grade: Grade(), engine: engine),
                                     engine: engine)) >= 254)

        // The reviewed rule still holds with every fill: a near-aspect video frame covers and crops.
        let hd = white(1920, 1080)
        for fill in ["color", "blur"] {
            let plan = try makePlan(preset: "whatsapp-480p", settings: ["fill": fill], bounds: hd.extent)
            #expect(plan.width == 854 && plan.height == 480)
            let frame = bitmap(ProductionExport.render(hd, plan: plan, grade: Grade(), engine: engine, opaque: true),
                               engine: engine)
            #expect(darkestBorder(frame) >= 250)
        }
        // A real mismatch letterboxes on black, with a hard edge on a whole pixel row.
        let story = try makePlan(preset: "instagram-story", settings: [:], bounds: hd.extent)
        let frame = bitmap(ProductionExport.render(hd, plan: story, grade: Grade(), engine: engine, opaque: true),
                           engine: engine)
        #expect(frame.luma(540, 655) == 0 && frame.luma(540, 656) == 255)
        #expect(frame.luma(540, 1263) == 255 && frame.luma(540, 1264) == 0)
    }

    @Test func transparentFormatsKeepTransparentPadding() throws {
        let engine = GradeEngine()
        let source = white(1500, 1000)
        // A matte is a border and frames transparent formats too (ExportFillColourTests).
        for fill in ["color", "blur"] {
            let plan = try makePlan(source: Self.still, preset: "custom",
                                settings: ["fill": fill, "format": "png", "aspect": "1:1", "longEdge": "501"],
                                bounds: source.extent, ext: "png")
            #expect(plan.width == 501 && plan.height == 501 && plan.preservesAlpha)
            let frame = bitmap(ProductionExport.renderPreview(source, plan: plan, grade: Grade(), engine: engine), engine: engine)
            #expect(frame.pixel(250, 4).w == 0 && frame.pixel(250, 496).w == 0)
            #expect(frame.pixel(250, 250) == SIMD4(255, 255, 255, 255))
            #expect(frame.pixel(0, 250).w == 255 && frame.pixel(500, 250).w == 255)
            // Whole-pixel placement: each row is fully picture or fully clear.
            for y in 0..<501 { #expect([0, 255].contains(frame.pixel(250, y).w)) }
        }
    }

    @Test func blurFillFlattensATransparentPictureOntoTheJPEGBackground() throws {
        let engine = GradeEngine()
        // A picture that is transparent on its left half must not leave transparent export pixels.
        let half = white(1000, 1000).cropped(to: CGRect(x: 500, y: 0, width: 500, height: 1000))
        let source = half.composited(over: CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        let plan = try makePlan(source: Self.still, preset: "instagram-story", settings: ["fill": "blur"], bounds: source.extent)
        let frame = bitmap(ProductionExport.renderPreview(source, plan: plan, grade: Grade(), engine: engine), engine: engine)
        for (x, y) in [(2, 2), (1077, 2), (2, 1917), (540, 100), (10, 960)] {
            #expect(frame.pixel(x, y).w == 255)
        }
    }
}

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(2))) struct ExportFillMediaTests {
    @Test func fittedPicturesAreDownscaledWithLanczos() throws {
        let engine = GradeEngine()
        // Three-pixel stripes reduced 4.3x average to mid gray. Bilinear minification leaves strong
        // moire (standard deviation 0.167 in the preview review); Lanczos leaves almost none.
        let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
            "inputColor0": CIColor.white, "inputColor1": CIColor.black, "inputWidth": 3, "inputSharpness": 1,
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 4300, height: 2000))
        for (preset, settings, source) in [
            ("custom", ["longEdge": "1000"], ExportFillTests.still),
            ("instagram-story", ["fill": "blur"], ExportFillTests.video),
            ("instagram-story", ["fill": "matte"], ExportFillTests.video),
        ] {
            let plan = try ExportFillTests.makePlan(source: source, preset: preset, settings: settings, bounds: stripes.extent)
            let rendered = ProductionExport.renderPreview(stripes, plan: plan, grade: Grade(), engine: engine)
            let frame = bitmap(rendered, engine: engine)
            let y = frame.height / 2
            let samples = (frame.width / 4..<frame.width * 3 / 4).map { Double(frame.luma($0, y)) / 255 }
            let mean = samples.reduce(0, +) / Double(samples.count)
            let deviation = (samples.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(samples.count)).squareRoot()
            #expect(deviation < 0.03, "\(preset) \(settings) deviation \(deviation)")
        }
    }

    @Test func scaledPreviewMatchesTheExportForEveryFill() throws {
        let engine = GradeEngine()
        // A picture with structure: a light field with a dark band and a coloured block.
        let base = CIImage(color: CIColor(red: 0.8, green: 0.75, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let band = CIImage(color: CIColor(red: 0.1, green: 0.15, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 300))
        let block = CIImage(color: CIColor(red: 0.9, green: 0.2, blue: 0.1)).cropped(to: CGRect(x: 1300, y: 500, width: 620, height: 580))
        let source = block.composited(over: band.composited(over: base))
        // The app previews a proxy of the source in a frame smaller than the output.
        let proxy = source.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        for settings in [[:], ["fill": "blur"], ["fill": "matte"], ["fill": "matte", "matteWidth": "0.15", "matteColor": "808080"]] {
            for preset in ["instagram-story", "instagram-feed", "whatsapp-480p", "youtube-1080p"] {
                let plan = try ExportFillTests.makePlan(preset: preset, settings: settings, bounds: source.extent)
                let exported = bitmap(ProductionExport.render(source, plan: plan, grade: Grade(), engine: engine, opaque: true),
                                      engine: engine)
                let size = CGSize(width: plan.width / 2, height: plan.height / 2)
                let preview = ProductionExport.renderPreview(proxy, plan: plan, grade: Grade(), engine: engine, size: size)
                #expect(preview.extent == CGRect(origin: .zero, size: size))
                let scaled = bitmap(preview, engine: engine)
                // Whole-pixel placement at two scales can differ by a preview pixel, so each export
                // sample is matched against the preview pixel at the same place or its neighbours.
                var worst = 0
                for v in stride(from: 0.02, through: 0.98, by: 0.04) {
                    for u in stride(from: 0.02, through: 0.98, by: 0.04) {
                        let a = exported.pixel(Int(u * Double(exported.width)), Int(v * Double(exported.height)))
                        let x = Int(u * Double(scaled.width)), y = Int(v * Double(scaled.height))
                        var closest = Int.max
                        for dy in -1...1 { for dx in -1...1 {
                            let b = scaled.pixel(min(scaled.width - 1, max(0, x + dx)), min(scaled.height - 1, max(0, y + dy)))
                            closest = min(closest, max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)))
                        } }
                        worst = max(worst, closest)
                    }
                }
                #expect(worst <= 10, "\(preset) \(settings): preview differs from export by \(worst)")
            }
        }
    }

    @Test func videoExportFrameEqualsThePreviewFrame() throws {
        let engine = GradeEngine()
        let source = CIImage(color: CIColor(red: 0.2, green: 0.6, blue: 0.9)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        for settings in [[:], ["fill": "blur"], ["fill": "matte"]] {
            let plan = try ExportFillTests.makePlan(preset: "instagram-feed", settings: settings, bounds: source.extent)
            let exported = bitmap(ProductionExport.render(source, plan: plan, grade: Grade(), engine: engine, opaque: true),
                                  engine: engine)
            let preview = bitmap(ProductionExport.renderPreview(source, plan: plan, grade: Grade(), engine: engine),
                                 engine: engine)
            #expect(exported.pixels == preview.pixels)
        }
    }
}
