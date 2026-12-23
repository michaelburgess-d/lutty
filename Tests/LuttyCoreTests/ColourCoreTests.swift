import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func autoWhiteBalancePreservesDominantColourScenesAndCorrectsNeutralCasts() {
    // Scenes with a colour of their own keep it.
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

    // Log pictures are measured in scene light, so the rendering chosen for them makes no difference.
    let engine = GradeEngine()
    let source = slog3Row([0.02, 0.09, 0.18, 0.5, 3].map { SIMD3(repeating: $0) })
    var grade = Grade()
    grade.input = .slog3Cine
    let measured = [LogRendering.neutral, .punchy].map { rendering in
        grade.rendering = rendering
        return engine.measureAuto(source, with: grade, mode: .auto, scope: .clip)
    }
    #expect(measured[0] == measured[1])
    // Applied there too, it leaves the highlight under white.
    grade.rendering = .standard
    grade.autoMode = .tone
    grade.autoAdjustment = engine.measureAuto(source, with: grade, mode: .tone, scope: .clip)
    let output = engine.readRow(engine.render(source, with: grade))
    #expect(output[4].x < 1 && output[4].x > output[3].x)
}

/// Core Image's own Rec.709 curve has changed between SDKs. The working space keeps Core Media's.
@Test(.fastTest, .timeLimit(.minutes(1))) func rec709WorkingColorSpaceMatchesCoreMedia709GoldenValues() {
    let source = pixelRow([SIMD3(repeating: 0.10), SIMD3(repeating: 0.25)])
    let sRGB = GradeEngine().readPixels(source, in: source.extent, colorSpace: GradeEngine.sRGB)
    #expect(abs(sRGB[0].x - 0.106) < 0.003)
    #expect(abs(sRGB[1].x - 0.285) < 0.003)
}
