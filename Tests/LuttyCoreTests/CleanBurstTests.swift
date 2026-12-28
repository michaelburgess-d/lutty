import LuttyFoundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CleanBurstTests {
    private typealias RGB = SIMD3<Float>
    private let width = 64, height = 36

    private func scene(_ x: Int, _ y: Int) -> RGB {
        if x < 24 { return RGB(repeating: 0.04) }
        let pattern = (x * 73 + y * 47 + x * y * 13) % 251
        let level = 0.06 + Float(pattern) / 800
        return RGB(level, level * 0.8, level * 0.6)
    }

    private func frame(_ seed: Int, dx: Int = 0, dy: Int = 0) -> [RGB] {
        var state = UInt32(seed + 1)
        return (0..<(width * height)).map { i in
            let x = (i % width - dx + width) % width
            let y = (i / width - dy + height) % height
            state = state &* 1664525 &+ 1013904223
            let noise = Float(Int(state >> 24) - 128) / 32000
            return scene(x, y) + RGB(repeating: noise)
        }
    }

    @Test(arguments: [3, 8])
    func translatedBurstReducesShadowNoiseAndPreservesTexture(count: Int) throws {
        let frames = (0..<count).map { frame($0, dx: $0, dy: -($0 % 3)) }
        let result = try CleanBurst.merge(frames, width: width, height: height)
        let r = result.referenceIndex
        var before: Float = 0, after: Float = 0
        var worstError: Float = 0
        for y in 3..<height - 3 {
            for x in 8..<width - 8 {
                let i = y * width + x
                let truth = scene(x - r, y + r % 3)
                if x - r < 24 {
                    let a = frames[r][i].x - truth.x
                    let b = result.pixels[i].x - truth.x
                    before += a * a
                    after += b * b
                } else {
                    worstError = max(worstError, abs(result.pixels[i].x - truth.x))
                }
            }
        }
        #expect(after < before * (1.5 / Float(count)))
        #expect(worstError <= 0.0041)
        #expect(result.motionPixels == 0)
        let uncovered = r == 0 ? width - 1 : 0
        #expect(result.pixels[uncovered] == frames[r][uncovered])
    }

    @Test func keepsSharpReferenceAtBothPositionsOfAColourEdge() throws {
        var frames = (0..<3).map { frame($0) }
        for f in frames.indices {
            if f != 1 {
                // Soften the textured half without changing the flat shadows.
                for i in frames[f].indices where i % width > 24 {
                    frames[f][i] = frames[f][i] * 0.88 + scene(i % width - 1, i / width) * 0.12
                }
            }
            for y in 10..<22 {
                for x in 5..<17 {
                    // Equal luminance, different chroma.
                    let subject = f == 1 ? x < 11 : x >= 11
                    frames[f][y * width + x] = subject ? RGB(0.14, 0.04, 0.02) : RGB(0.02, 0.04, 0.14)
                }
            }
        }
        let result = try CleanBurst.merge(frames, width: width, height: height)
        #expect(result.referenceIndex == 1)
        #expect(result.motionPixels >= 14 * 14)
        for y in 9...22 {
            let row = (y * width + 4)...(y * width + 17)
            #expect(result.pixels[row] == frames[1][row])
        }
    }

    @Test func rejectsIncompleteUnregistrableAndUnhelpfulBursts() throws {
        let a = frame(0), b = frame(1)
        var invalid = frame(2)
        invalid[0].z = .nan
        // Tied sharpness, with noise added only inside the first frame's
        // perfectly clean shadow. A changed output would be worse here.
        let clean = a.indices.map { scene($0 % width, $0 / width) }
        var noisy = clean
        for i in noisy.indices where i % width < 20 { noisy[i] = a[i] }
        // A textured target with no quiet patches offers no evidence that
        // averaging is removing noise rather than softening detail.
        let texture = [a, b, frame(2)].map { pixels in
            pixels.enumerated().map { i, pixel in
                pixel + RGB(repeating: (i % width + i / width).isMultiple(of: 2) ? 0.4 : 0)
            }
        }
        let failures: [[[RGB]]] = [
            texture,
            [a, b], Array(repeating: a, count: 9), [a, b, []],
            [a, b, invalid], [a, b, Array(a.reversed())], [a, a, a], [clean, noisy, noisy]
        ]
        for frames in failures {
            #expect(throws: LuttyError.self) {
                _ = try CleanBurst.merge(frames, width: width, height: height)
            }
        }
    }
}
