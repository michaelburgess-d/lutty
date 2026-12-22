import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ShotDetectionTests {
    enum Footage: CaseIterable {
        case fadesAndFlashes, fastMotion

        var frameCount: Int { self == .fadesAndFlashes ? 120 : 60 }

        func level(frame: Int, x: Int) -> UInt8 {
            switch self {
            case .fadesAndFlashes:
                if frame == 24 || (80...81).contains(frame) { return 245 }
                // A still segment, a one-second ramp, and a second still segment.
                return UInt8(36 + min(max(frame - 36, 0), 30) * 3)
            case .fastMotion:
                return (x + frame * 6) % 32 < 16 ? 24 : 225
            }
        }
    }

    @Test(arguments: Footage.allCases)
    func fadesFlashesAndMotionAreNotCuts(_ footage: Footage) async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "shot-detection") { folder in
            let video = folder.appending(path: "source.mov")
            try await writeTestVideo(to: video, frameCount: footage.frameCount, colorForPixel: { frame, x, _ in
                let level = footage.level(frame: frame, x: x)
                return (level, level, level)
            })
            let result = try await ShotDetection.detect(video, sensitivity: .high, minimumShotDuration: 0, cache: nil)
            #expect(result.boundaries.isEmpty)
        }
    }
}
