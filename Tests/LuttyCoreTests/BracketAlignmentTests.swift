import LuttyTestSupport
import Testing
import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct BracketAlignmentTests {
    private let width = 64
    private let height = 36

    private func texture(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let pattern = (x * 73 + y * 47 + x * y * 13) % 251
        let level = 0.025 + Float(pattern) / 800
        return SIMD3(level, level * 0.8, level * 0.6)
    }

    @Test(arguments: [Float(0.25), Float(4)])
    func cameraShiftSurvivesMovingEdgeAndClipping(ratio: Float) throws {
        let dx = ratio < 1 ? 5 : -3
        let dy = ratio < 1 ? -2 : 4
        var reference: [SIMD3<Float>] = []
        var frame = Array(repeating: SIMD3<Float>.zero, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let background = texture(x, y)
                reference.append(x < 14 ? SIMD3(repeating: 0.18) : background)
                guard (0..<width).contains(x + dx), (0..<height).contains(y + dy) else { continue }
                let rgb = (x < 19 ? SIMD3(repeating: 0.18) : background) * ratio
                frame[(y + dy) * width + x + dx] = SIMD3(min(1, rgb.x), min(1, rgb.y), min(1, rgb.z))
            }
        }
        let result = try #require(try BracketAlignment.align(
            frame, to: reference, width: width, height: height, exposureRatio: ratio
        ))
        #expect(result.dx == dx)
        #expect(result.dy == dy)
        #expect(result.confidence > 0 && result.confidence <= 1)
        for y in 0..<height {
            for x in 0..<width {
                let actual = result.pixels[y * width + x]
                if (0..<width).contains(x + dx), (0..<height).contains(y + dy) {
                    #expect(actual == frame[(y + dy) * width + x + dx])
                } else {
                    #expect(actual.x.isNaN && actual.y.isNaN && actual.z.isNaN)
                }
            }
        }
    }

    @Test func refusesAmbiguousOrUnrelatedFrames() throws {
        let repeated = (0..<(width * height)).map { texture($0 % 4, $0 / width) }
        let scene = (0..<(width * height)).map { texture($0 % width, $0 / width) }
        let reversed = Array(scene.reversed())
        #expect(try BracketAlignment.align(
            repeated, to: repeated, width: width, height: height, exposureRatio: 1
        ) == nil)
        #expect(try BracketAlignment.align(
            reversed, to: scene, width: width, height: height, exposureRatio: 1
        ) == nil)
    }
}
