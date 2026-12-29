import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct BracketFusionTests {
    private typealias RGB = SIMD3<Float>

    @Test func recoversColourAndHighlightTextureOnlyWhereMeasured() throws {
        let white = RGB(repeating: 1)
        let result = try BracketFusion.merge(
            short: [RGB(0.75, 0.5, 0.125), RGB(repeating: 0.625), white],
            reference: [RGB(1, 1, 0.5), white, white], long: [white, white, white],
            width: 3, height: 1, shortRatio: 0.25, longRatio: 4
        )
        #expect(result.pixels == [RGB(3, 2, 0.5), RGB(repeating: 2.5), white])
        #expect(result.recovered == 2)
        #expect(result.clipped == 1)
        #expect(result.motion == 0)
    }

    @Test func reducesShadowNoiseWithoutFlatteningDetail() throws {
        let result = try BracketFusion.merge(
            short: [RGB(repeating: 0.005), RGB(repeating: 0.01)],
            reference: [RGB(repeating: 0.03), RGB(repeating: 0.03)],
            long: [RGB(repeating: 0.08), RGB(repeating: 0.16)],
            width: 2, height: 1, shortRatio: 0.25, longRatio: 4
        )
        #expect(abs(result.pixels[0].x - 0.02) < 0.003)
        #expect(abs(result.pixels[1].x - 0.04) < 0.003)
        #expect(result.motion == 0)
    }

    @Test func movingEdgeProtectsAdjacentClippedDetail() throws {
        let white = RGB(repeating: 1)
        var short = Array(repeating: RGB(repeating: 0.5), count: 15)
        short[7] = RGB(0.5, 0.05, 0.5)
        let reference = Array(repeating: white, count: 15)
        let result = try BracketFusion.merge(
            short: short, reference: reference, long: reference,
            width: 5, height: 3, shortRatio: 0.25, longRatio: 4
        )
        for i in reference.indices {
            let protected = (1...3).contains(i % 5)
            #expect(result.pixels[i] == (protected ? white : RGB(repeating: 2)))
        }
        #expect(result.motion == 9)
        #expect(result.clipped == 9)
        #expect(result.recovered == 6)
    }

    @Test func displacedLightCannotReplaceANearWhiteSurface() throws {
        let surface = RGB(repeating: 0.94)
        let result = try BracketFusion.merge(
            short: [RGB(0.65, 0.235, 0.235)], reference: [surface], long: [RGB(repeating: 1)],
            width: 1, height: 1, shortRatio: 0.25, longRatio: 4)
        #expect(result.pixels == [surface])
        #expect(result.motion == 1)
    }

    @Test func missingBordersKeepReference() throws {
        let missing = RGB(repeating: .nan)
        let reference = [RGB(repeating: 1), RGB(repeating: 1)]
        let result = try BracketFusion.merge(
            short: [missing, RGB(repeating: 0.5)],
            reference: reference, long: [RGB(repeating: 1), missing],
            width: 2, height: 1, shortRatio: 0.25, longRatio: 4
        )
        #expect(result.pixels == reference)
        #expect(result.motion == 0)
        #expect(result.clipped == 2)
    }

    @Test func rejectsMovementVisibleOnlyInLongExposure() throws {
        let reference = [RGB(repeating: 0.04)]
        let result = try BracketFusion.merge(
            short: [RGB(repeating: 0.01)], reference: reference, long: [RGB(repeating: 0.8)],
            width: 1, height: 1, shortRatio: 0.25, longRatio: 4
        )
        #expect(result.pixels == reference)
        #expect(result.motion == 1)
    }

    @Test func rejectsMalformedSamplesAndGeometry() {
        let grey = RGB(repeating: 0.5)
        func merge(_ sample: RGB, width: Int = 1, ratio: Float = 0.25) throws {
            _ = try BracketFusion.merge(
                short: [sample], reference: [grey], long: [grey],
                width: width, height: width, shortRatio: ratio, longRatio: 4
            )
        }
        #expect(throws: BracketFusion.Failure.self) { try merge(RGB(0, .nan, 0)) }
        #expect(throws: BracketFusion.Failure.self) { try merge(grey, width: .max) }
        #expect(throws: BracketFusion.Failure.self) { try merge(grey, ratio: 0) }
    }
}
