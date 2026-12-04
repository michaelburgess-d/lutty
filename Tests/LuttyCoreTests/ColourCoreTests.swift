import CoreGraphics
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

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

private func rec709Row(_ encoded: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = encoded.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: encoded.count, height: 1), format: .RGBAf,
                   colorSpace: GradeEngine.rec709)
}

private func renderRec709(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent, format: .RGBAf,
                          colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func oklabHueDegrees(_ linearRGB: SIMD3<Float>) -> Float {
    let r = linearRGB.x, g = linearRGB.y, b = linearRGB.z
    func cbrt(_ v: Float) -> Float { v < 0 ? -pow(-v, 1.0 / 3.0) : pow(v, 1.0 / 3.0) }
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
    let bLab = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    var deg = atan2(bLab, a) * 180 / .pi
    if deg < 0 { deg += 360 }
    return deg
}

private func hueDeltaDegrees(_ from: Float, _ to: Float) -> Float {
    var diff = (to - from).truncatingRemainder(dividingBy: 360)
    if diff > 180 { diff -= 360 }
    if diff < -180 { diff += 360 }
    return diff
}

// MARK: - colour #3: Auto black subtraction precedes Picture exposure

@Test(.fastTest, .timeLimit(.minutes(1))) func autoBlackSubtractionHappensBeforePictureExposure() {
    let engine = GradeEngine()
    let sceneLevels: [Float] = [0.02, 0.035, 0.045, 0.09, 0.18]
    let source = slog3Row(sceneLevels.map { SIMD3(repeating: $0) })
    let black: Float = 0.02

    for ev in [-2.0, -1.0, 0.0, 2.0] {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = .standard
        grade.autoMode = .tone
        grade.autoAdjustment = AutoAdjustment(mode: .tone, scope: .clip, sampleCount: 1,
                                              exposureStops: 0, gains: .one, blackPoint: black)
        grade.picture.exposure = ev
        let output = renderRec709(engine.render(source, with: grade), engine: engine)

        let gain = Float(exp2(ev))
        let sceneWhite = SceneRendering.defaultWhite * min(1, gain)
        let rendering = SceneRendering(.standard, sceneWhite: sceneWhite)

        // Scene 0.02 stays strictly above black even when pulling exposure down -2 EV
        // (previously crushed to 0 below 0.033 at -1 EV and below 0.066 at -2 EV).
        #expect(output[0].x > 0.001)
        for (level, pixel) in zip(sceneLevels, output) {
            let shadow = max(0, 1 - level / 0.18)
            let subtracted = max(0, level - black * shadow * shadow)
            let expected = rendering.display(SIMD3(repeating: subtracted * gain))
            #expect(abs(pixel.x - expected.x) < 0.004)
        }
    }
}

// MARK: - colour #2: Confidence-weighted Auto white balance

@Test(.fastTest, .timeLimit(.minutes(1))) func autoWhiteBalancePreservesDominantColourScenesAndCorrectsNeutralCasts() {
    // Report's six dominant-colour cases: none should be shifted away from their natural colour.
    let dominantCases: [(String, SIMD3<Float>)] = [
        ("lavender field", SIMD3(0.22, 0.17, 0.33)),
        ("forest", SIMD3(0.07, 0.14, 0.05)),
        ("sunset", SIMD3(0.45, 0.22, 0.10)),
        ("blue sea+sky", SIMD3(0.12, 0.22, 0.40)),
        ("portrait close-up", SIMD3(0.42, 0.26, 0.19)),
        ("tungsten interior", SIMD3(0.30, 0.20, 0.10)),
    ]
    for (name, color) in dominantCases {
        let samples = Array(repeating: color, count: 100)
        let adjustment = GradeEngine.autoAdjustment(samples: samples, frameCount: 1, isSceneReferred: false,
                                                    mode: .color, scope: .still)
        let r = adjustment.whiteBalanceGains[0]
        let g = adjustment.whiteBalanceGains[1]
        let b = adjustment.whiteBalanceGains[2]
        let rbRatio = r / b
        #expect(rbRatio > 0.99 && rbRatio < 1.01, "\(name)")
        #expect(abs(g - 1.0) < 0.01, "\(name)")
    }

    // Genuine mild warm/cool casts on neutral pixels are partially corrected and capped within +-12% R/B.
    let warmNeutral = Array(repeating: SIMD3<Float>(0.22, 0.19, 0.16), count: 100)
    let warmAdj = GradeEngine.autoAdjustment(samples: warmNeutral, frameCount: 1, isSceneReferred: false,
                                             mode: .color, scope: .still)
    let warmRB = warmAdj.whiteBalanceGains[0] / warmAdj.whiteBalanceGains[2]
    #expect(warmRB < 0.98 && warmRB >= 1.0 / 1.13)
    // Partial correction keeps a fraction of the scene's warmth instead of neutralizing 100%.
    let correctedWarm = SIMD3<Float>(0.22, 0.19, 0.16) * SIMD3(warmAdj.whiteBalanceGains[0],
                                                               warmAdj.whiteBalanceGains[1],
                                                               warmAdj.whiteBalanceGains[2])
    #expect(correctedWarm.x > correctedWarm.z)

    let coolNeutral = Array(repeating: SIMD3<Float>(0.16, 0.19, 0.23), count: 100)
    let coolAdj = GradeEngine.autoAdjustment(samples: coolNeutral, frameCount: 1, isSceneReferred: false,
                                             mode: .color, scope: .still)
    let coolRB = coolAdj.whiteBalanceGains[0] / coolAdj.whiteBalanceGains[2]
    #expect(coolRB > 1.02 && coolRB <= 1.13)

    let mixed = Array(warmNeutral.prefix(20)) + Array(repeating: SIMD3<Float>(0.42, 0.26, 0.19), count: 80)
    let mixedAdj = GradeEngine.autoAdjustment(samples: mixed, frameCount: 1, isSceneReferred: false,
                                              mode: .color, scope: .still)
    let mixedRB = mixedAdj.whiteBalanceGains[0] / mixedAdj.whiteBalanceGains[2]
    #expect(mixedRB > warmRB + 0.05 && mixedRB < 0.999)

    // Near-clipped highlights are ignored so neutral pixels remain neutral.
    let clippedPlusNeutral = Array(repeating: SIMD3<Float>(0.99, 0.95, 0.85), count: 50)
        + Array(repeating: SIMD3<Float>(0.18, 0.18, 0.18), count: 50)
    let clippedAdj = GradeEngine.autoAdjustment(samples: clippedPlusNeutral, frameCount: 1, isSceneReferred: false,
                                                mode: .color, scope: .still)
    #expect(abs(clippedAdj.whiteBalanceGains[0] / clippedAdj.whiteBalanceGains[2] - 1.0) < 0.01)
}

// MARK: - colour #5: Key-aware Auto exposure & smooth C1 display tone curve

@Test(.fastTest, .timeLimit(.minutes(1))) func autoExposureIsKeyAwareWithHighlightGuardAndPooledStats() {
    // Night scene (median ~0.01) does not get lifted to +2 EV.
    let night: [SIMD3<Float>] = (0..<98).map { i -> SIMD3<Float> in
        let v = Float(0.002 + 0.03 * pow(Double(i) / 99.0, 2.0))
        return SIMD3(repeating: v)
    } + [SIMD3(repeating: 0.15), SIMD3(repeating: 0.30)]
    let nightAdj = GradeEngine.autoAdjustment(samples: night, frameCount: 1, isSceneReferred: false,
                                              mode: .tone, scope: .still)
    #expect(nightAdj.exposureStops < 1.0)
    #expect(nightAdj.exposureStops > 0.0)

    // Snow scene (median ~0.60) does not get pulled down -1.7 EV into gray.
    let snow = (0..<100).map { i -> SIMD3<Float> in
        SIMD3(repeating: Float(0.40 + 0.45 * Double(i) / 99.0))
    }
    let snowAdj = GradeEngine.autoAdjustment(samples: snow, frameCount: 1, isSceneReferred: false,
                                             mode: .tone, scope: .still)
    #expect(snowAdj.exposureStops > -0.7)
    #expect(snowAdj.exposureStops < 0.0)

    // Highlight guard prevents blowing out bright p99 on a dim frame.
    let dimWithHighlight: [SIMD3<Float>] = Array(repeating: SIMD3(repeating: 0.04), count: 98)
        + [SIMD3(repeating: 0.85), SIMD3(repeating: 0.90)]
    let guarded = GradeEngine.autoAdjustment(samples: dimWithHighlight, frameCount: 1, isSceneReferred: false,
                                             mode: .tone, scope: .still)
    #expect(0.85 * exp2(guarded.exposureStops) <= 0.96)

    // Pooled multi-frame samples keep blackPoint/whitePoint in the pooled exposure's units.
    let frameA = (0..<50).map { i in SIMD3<Float>(repeating: 0.05 + 0.10 * Float(i) / 49) }
    let frameB = (0..<50).map { i in SIMD3<Float>(repeating: 0.20 + 0.30 * Float(i) / 49) }
    let pooled = GradeEngine.autoAdjustment(samples: frameA + frameB, frameCount: 2, isSceneReferred: false,
                                            mode: .tone, scope: .clip)
    #expect(pooled.sampleCount == 2)
    let gain = exp2(pooled.exposureStops)
    let expectedBlack: Float = (0.05 + 0.1 * (99 * 0.005) / 49) * gain
    let expectedWhite: Float = (0.20 + 0.3 * (99 * 0.98 - 50) / 49) * gain
    #expect(abs(pooled.blackPoint - expectedBlack) < 0.00001)
    #expect(abs(pooled.whitePoint - expectedWhite) < 0.00001)
    #expect(abs(pooled.highlightPeak - 0.50 * gain) < 0.00001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoDisplayToneCurveIsSmoothMonotoneAndAvoidsNearBlackNoiseAmplification() {
    let engine = GradeEngine()
    let cases: [(black: Float, white: Float, peak: Float)] = [
        (0.01, 1.1, 2.0),    // normal
        (0.01, 0.8, 1.0),    // bright normal
        (0.10, 0.30, 0.34),  // fog / flat (previously slope 2.2 below gray and 6.2 above)
        (0.15, 0.26, 0.26),  // flat floor
        (0.002, 2.0, 6.0),   // night
    ]
    for c in cases {
        let curve = AutoDisplayCurve(black: c.black, white: c.white, peak: c.peak)
        #expect(abs(curve.evaluate(0.18) - 0.18) < 0.0001)
        #expect(curve.evaluate(0) == 0)

        // Strictly monotonic with bounded slope <= 1.85 everywhere.
        var prev: Float = -1
        var maxSlope: Float = 0
        for i in 0...2000 {
            let x = Float(i) * 0.001
            let y = curve.evaluate(x)
            #expect(y >= prev)
            if i > 0 {
                let slope = (y - prev) * 1000
                maxSlope = max(maxSlope, slope)
            }
            prev = y
        }
        #expect(maxSlope <= 1.85)

        // C1 continuity across middle gray (0.18) and x2 (no slope break).
        let eps: Float = 0.0001
        let left18 = (curve.evaluate(0.18) - curve.evaluate(0.18 - eps)) / eps
        let right18 = (curve.evaluate(0.18 + eps) - curve.evaluate(0.18)) / eps
        #expect(abs(left18 - right18) < 0.02)

        let leftX2 = (curve.evaluate(curve.x2) - curve.evaluate(curve.x2 - eps)) / eps
        let rightX2 = (curve.evaluate(curve.x2 + eps) - curve.evaluate(curve.x2)) / eps
        #expect(abs(leftX2 - rightX2) < 0.02)
    }

    // Near-black chroma noise case from report: (0.0006, 0.0001, 0.0) previously amplified 26x.
    func to709(_ x: Float) -> Float { x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099 }
    let darkPixel = SIMD3<Float>(to709(0.0006), to709(0.0001), 0)
    let adj = AutoAdjustment(mode: .tone, scope: .still, sampleCount: 1,
                             exposureStops: 0, gains: .one, blackPoint: 0, whitePoint: 1.0, highlightPeak: 1.5)
    let out = renderRec709(adj.apply(to: rec709Row([darkPixel])), engine: engine)[0]
    #expect(out.x > 0.002)
    #expect(out.x - out.z < 0.003) // previously ~0.071 (26x amplification)

    let ramp = (0...200).map { Float($0) * 0.005 }
    let tone = AutoAdjustment(mode: .tone, scope: .still, sampleCount: 1,
                              blackPoint: 0.10, whitePoint: 0.30, highlightPeak: 0.34)
    let source = rec709Row(ramp.map { SIMD3(repeating: to709($0)) })
    let pixels = renderRec709(tone.apply(to: source), engine: engine)
    for (input, output) in zip(ramp, pixels) {
        #expect(abs(to709(tone.displayCurve.evaluate(input)) - output.x) < 0.003)
    }
}

// MARK: - colour #6: White-normalised tone curve reaches display white

@Test(.fastTest, .timeLimit(.minutes(1))) func toneCurveReachesDisplayWhiteWhileHoldingGrayAndSlopes() {
    for rendering in LogRendering.allCases {
        for white in [Float(0.25), 0.725, 2.9, 5.8, 11.6] {
            let curve = SceneRendering(rendering, sceneWhite: white)
            #expect(abs(curve.tone(0.18) - 0.18) < 0.00001)
            #expect(abs(curve.tone(white) - 1.0) < 0.00001)
            let eps: Float = 0.0001
            let slope = (log(curve.tone(0.18 * (1 + eps))) - log(curve.tone(0.18 * (1 - eps))))
                / (log(1 + eps) - log(1 - eps))
            #expect(abs(slope - Float(rendering.contrast)) < 0.002)
        }
    }

    // Clipped sensor highlights (11.6) reach display white even after -2 EV pull-down
    // and white-balance gains that would otherwise leave a cyan/magenta clip cast.
    let engine = GradeEngine()
    let clipped = slog3Row([SIMD3(repeating: 11.6)])
    for ev in [0.0, -1.0, -2.0, -4.0] {
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = .neutral
        grade.picture.exposure = ev
        let out = renderRec709(engine.render(clipped, with: grade), engine: engine)[0]
        #expect(out.x > 0.995 && out.y > 0.995 && out.z > 0.995)
    }

    var wbClip = Grade()
    wbClip.input = .slog3Cine
    wbClip.rendering = .standard
    wbClip.autoMode = .auto
    wbClip.autoAdjustment = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1,
                                           exposureStops: -1, gains: SIMD3(0.92, 1.0, 1.08), blackPoint: 0)
    let outWB = renderRec709(engine.render(clipped, with: wbClip), engine: engine)[0]
    #expect(outWB.min() > 0.995)
    #expect(outWB.max() - outWB.min() < 0.002)
}

// MARK: - colour #7: Hue-preserving tone curve reduces hue skew and matches CPU reference

@Test(.fastTest, .timeLimit(.minutes(1))) func huePreservingToneCurveReducesOklabHueSkewAndMatchesCPU() {
    let engine = GradeEngine()
    let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
    let rendering = SceneRendering(.standard)
    func from709(_ x: Float) -> Float { x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1.0 / 0.45) }

    let patches: [(name: String, rgb: SIMD3<Float>, maxSkew3Stops: Float)] = [
        ("skin", SIMD3(0.45, 0.28, 0.20), 5.0),        // was +21 deg
        ("orange/fire", SIMD3(1.0, 0.35, 0.05), 14.0), // was +40 deg
        ("sky blue", SIMD3(0.20, 0.35, 0.80), 5.0),    // was -30 deg
    ]
    for patch in patches {
        let lum = dot(patch.rgb, weights)
        let baseHue = oklabHueDegrees(patch.rgb)
        for stops in [1, 2, 3] {
            let scaled = patch.rgb * (0.18 * exp2(Float(stops)) / lum)
            let encoded = rendering.display(scaled)
            let linearOut = SIMD3(from709(encoded.x), from709(encoded.y), from709(encoded.z))
            let skew = abs(hueDeltaDegrees(baseHue, oklabHueDegrees(linearOut)))
            if stops == 3 {
                #expect(skew < patch.maxSkew3Stops)
            }
        }
    }

    // Verify GPU kernel matches SonyColor.toRec709 CPU reference for bright coloured S-Gamut patches.
    let sgamutSamples: [SIMD3<Float>] = [
        SIMD3(0.45, 0.28, 0.20),
        SIMD3(0.90, 0.56, 0.40),
        SIMD3(1.80, 0.63, 0.09),
        SIMD3(0.40, 0.70, 1.60),
    ]
    var grade = Grade()
    grade.input = .slog3Cine
    grade.rendering = .standard
    let gpu = renderRec709(engine.render(slog3Row(sgamutSamples), with: grade), engine: engine)
    for (scene, pixel) in zip(sgamutSamples, gpu) {
        let cpu = SonyColor.toRec709(scene, input: .slog3Cine, rendering: .standard)
        #expect(simd_reduce_max(simd_abs(pixel - cpu)) < 0.004)
    }
}

// MARK: - colour #8: Picture adjustments preserve endpoints, mid-gray, and monotonicity

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureAdjustmentsPreserveEndpointsMidGrayAndMonotonicity() {
    let engine = GradeEngine()
    let ramp = (0...256).map { i in SIMD3<Float>(repeating: Float(i) / 256.0) }
    let source = rec709Row(ramp)

    // Contrast +1 holds mid-gray (0.409) and does not clip 0.10 or 0.90.
    var highContrast = PictureAdjustments()
    highContrast.contrast = 1.0
    let contrastCheck = renderRec709(engine.adjustPicture(rec709Row([
        SIMD3(repeating: 0.0), SIMD3(repeating: 0.10), SIMD3(repeating: 0.409),
        SIMD3(repeating: 0.90), SIMD3(repeating: 1.0)
    ]), with: highContrast), engine: engine)
    #expect(abs(contrastCheck[0].x) < 0.002)
    #expect(contrastCheck[1].x > 0.02)
    #expect(abs(contrastCheck[2].x - 0.409) < 0.003)
    #expect(contrastCheck[3].x < 0.98)
    #expect(abs(contrastCheck[4].x - 1.0) < 0.002)

    // Shadows +1 preserves black at 0; Highlights -1 preserves white at 1.
    var liftShadows = PictureAdjustments()
    liftShadows.shadows = 1.0
    let shadowOut = renderRec709(engine.adjustPicture(rec709Row([
        SIMD3(repeating: 0.0), SIMD3(repeating: 0.25), SIMD3(repeating: 1.0)
    ]), with: liftShadows), engine: engine)
    #expect(shadowOut[0].x < 0.002)
    #expect(shadowOut[1].x > 0.30)
    #expect(abs(shadowOut[2].x - 1.0) < 0.002)

    var pullHighlights = PictureAdjustments()
    pullHighlights.highlights = -1.0
    let highlightOut = renderRec709(engine.adjustPicture(rec709Row([
        SIMD3(repeating: 0.0), SIMD3(repeating: 0.75), SIMD3(repeating: 1.0)
    ]), with: pullHighlights), engine: engine)
    #expect(highlightOut[0].x < 0.002)
    #expect(highlightOut[1].x < 0.70)
    #expect(highlightOut[2].x > 0.998)

    // Report's tone-inversion combo (brilliance +1, highlights -1) and all extreme combinations
    // are strictly monotonic across the entire neutral ramp.
    for contrast in [-1.0, 0.0, 1.0] {
        for brilliance in [-1.0, 1.0] {
            for highlights in [-1.0, 1.0] {
                for shadows in [-1.0, 1.0] {
                    var adj = PictureAdjustments()
                    adj.contrast = contrast
                    adj.brilliance = brilliance
                    adj.highlights = highlights
                    adj.shadows = shadows
                    let out = renderRec709(engine.adjustPicture(source, with: adj), engine: engine)
                    for (lower, upper) in zip(out, out.dropFirst()) {
                        #expect(upper.x >= lower.x - 0.0005)
                    }
                    #expect(out.first!.x < 0.002)
                    #expect(out.last!.x > 0.998)
                }
            }
        }
    }
}

// MARK: - lut.md #1: Soft preset contrast and exposure in sliders kernel

@Test(.fastTest, .timeLimit(.minutes(1))) func presetSlidersRollOffContrastAndExposureInsteadOfClipping() {
    let engine = GradeEngine()
    let probeValues: [Float] = [0.0, 0.10, 0.20, 0.409, 0.70, 0.80, 0.90, 0.95, 1.0]
    let source = rec709Row(probeValues.map { SIMD3(repeating: $0) })

    // Identity sliders leave values untouched.
    let identity = renderRec709(StyleSliders().apply(to: source), engine: engine)
    for (expected, actual) in zip(probeValues, identity) {
        #expect(abs(actual.x - expected) < 0.002)
    }

    // Lightroom Contrast2012 = +100 (contrast = 1.0) must not clip 0.10/0.20 to black or 0.80/0.90 to white.
    var contrast100 = StyleSliders()
    contrast100.contrast = 1.0
    let cOut = renderRec709(contrast100.apply(to: source), engine: engine)
    #expect(cOut[1].x > 0.015)  // 0.10 stays above black
    #expect(cOut[2].x > 0.08)   // 0.20 stays well above black (previously -0.04)
    #expect(abs(cOut[3].x - 0.409) < 0.003) // mid gray holds
    #expect(cOut[5].x < 0.95)   // 0.80 stays below white (previously 1.04)
    #expect(cOut[6].x < 0.99)   // 0.90 stays below white
    for (a, b) in zip(cOut, cOut.dropFirst()) {
        #expect(b.x > a.x)
    }

    // Lightroom Exposure2012 = +1.00 doubles linear light below the 0.6 knee (preset-spec TV-3) and rolls off
    // highlights above it instead of clipping everything above 0.70.
    var exposurePlus1 = StyleSliders()
    exposurePlus1.exposure = 1.0
    let eOut = renderRec709(exposurePlus1.apply(to: source), engine: engine)
    #expect(abs(eOut[3].x - 0.594948) < 0.002) // mid gray 0.18 becomes 0.36 linear
    #expect(eOut[4].x > 0.88 && eOut[4].x < 0.92) // 0.70 rolls off softly (previously 0.992)
    #expect(eOut[5].x > eOut[4].x + 0.03 && eOut[5].x < 0.96) // 0.80 stays distinct below white
    #expect(eOut[6].x > eOut[5].x + 0.02 && eOut[6].x < 0.985) // 0.90 stays distinct below white
    #expect(eOut[7].x > eOut[6].x + 0.008 && eOut[7].x < 0.995) // 0.95 stays distinct below white
    #expect(abs(eOut[8].x - 1) < 0.002) // input white lands on display white
}

// MARK: - video.md #3: Stable CoreMedia709 working color space golden values

@Test(.fastTest, .timeLimit(.minutes(1))) func rec709WorkingColorSpaceMatchesCoreMedia709GoldenValues() {
    let engine = GradeEngine()
    let source = rec709Row([SIMD3(repeating: 0.10), SIMD3(repeating: 0.25)])
    var out = [Float](repeating: 0, count: 8)
    engine.context.render(source, toBitmap: &out, rowBytes: 32, bounds: source.extent,
                          format: .RGBAf, colorSpace: GradeEngine.sRGB)
    // Report video.md #3 CoreMedia709 column: 0.10 -> 0.106, 0.25 -> 0.285
    // (neither SDK<15 0.162/0.310 nor SDK>=15 0.051/0.209).
    #expect(abs(out[0] - 0.106) < 0.003)
    #expect(abs(out[4] - 0.285) < 0.003)
}

// MARK: - colour #12: Resolution-scaled sharpening radius for RAW preview vs export

@Test(.fastTest, .timeLimit(.minutes(1))) func sharpenRadiusScalesWithImageExtent() {
    let preview = GradeEngine.sharpenRadius(for: CGRect(x: 0, y: 0, width: 2400, height: 1600))
    let fullRes = GradeEngine.sharpenRadius(for: CGRect(x: 0, y: 0, width: 5472, height: 3648))
    #expect(abs(preview - 1.69) < 0.001)
    #expect(abs(fullRes - 1.69 * (5472.0 / 2400.0)) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func noiseReductionScalesItsFootprintAndPreservesFineDetail() {
    let engine = GradeEngine()
    var adjustment = PictureAdjustments()
    adjustment.noiseReduction = 1
    func signal(_ x: Float) -> Float { 0.45 + 0.025 * sin(x * 2 * .pi / 8) }
    let preview = (0..<2400).map { signal(Float($0) + 0.5) }
    let full = (0..<4800).map { index in
        let detail: Float = index.isMultiple(of: 2) ? 0.01 : -0.01
        return signal((Float(index) + 0.5) / 2) + detail
    }
    func denoised(_ row: [Float]) -> [Float] {
        let source = rec709Row(row.map { SIMD3(repeating: $0) })
        return renderRec709(engine.adjustPicture(source, with: adjustment), engine: engine).map(\.x)
    }
    let previewResult = denoised(preview)
    let fullResult = denoised(full)
    let probes = 32..<128
    let correction = probes.map { abs(previewResult[$0] - preview[$0]) }.max()!
    let fullCorrection = probes.map { abs(fullResult[2 * $0] - full[2 * $0]) }.max()!
    let mismatch = probes.map { index in
        abs(previewResult[index] - (fullResult[2 * index] + fullResult[2 * index + 1]) / 2)
    }.max()!
    #expect(correction > 0.002)
    #expect(fullCorrection > 0.002)
    #expect(mismatch < 0.008)
    // Averaging the filtered proxy back over the original would erase the alternating detail.
    #expect(fullResult[64] - fullResult[65] > 0.012)
}
