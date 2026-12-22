import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func logPicturesMatchSonysPublishedValuesInEveryRendering() {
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

    // Each rendering holds middle grey, matches the formula and has more contrast than the one before.
    let engine = GradeEngine()
    let scene: [Float] = [0.045, 0.18, 0.72]
    let source = slog3Row(scene.map { SIMD3(repeating: $0) })
    var rendered: [LogRendering: [SIMD3<Float>]] = [:]
    for rendering in LogRendering.allCases {
        let output = engine.readRow(engine.render(source, with: logGrade(rendering)))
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

private func logGrade(_ rendering: LogRendering = .standard) -> Grade {
    var grade = Grade()
    grade.input = .slog3Cine
    grade.rendering = rendering
    return grade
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
        let output = engine.readRow(engine.render(slog3Row(scene), with: grade))
        for (dominant, pixel) in output.enumerated() {
            #expect(pixel.min() > 0)
            #expect(pixel[dominant] == pixel.max())
            let reference = SonyColor.toRec709(scene[dominant], input: input)
            #expect(simd_reduce_max(simd_abs(pixel - reference)) < 0.004)
        }
    }
}
