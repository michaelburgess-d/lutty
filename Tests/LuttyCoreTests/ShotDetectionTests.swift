import AVFoundation
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ShotDetectionTests {
    @Test func ignoresStillFramesGradualChangeAndShortFlashes() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video, frameCount: 120) { frame in
            let level: UInt8 = if frame == 24 || (80...81).contains(frame) {
                245
            } else {
                // A still segment, a one-second ramp, and a second still segment.
                UInt8(36 + min(max(frame - 36, 0), 30) * 3)
            }
            return (level, level, level)
        }
        let result = try await ShotDetection.detect(fixture.video, sensitivity: .high,
                                                     minimumShotDuration: 0, cache: nil)
        #expect(result.boundaries.isEmpty)
    }

    @Test func ignoresSteadyHighMotion() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video, frameCount: 60, colorForPixel: { frame, x, _ in
            let level: UInt8 = (x + frame * 6) % 32 < 16 ? 24 : 225
            return (level, level, level)
        })
        let result = try await ShotDetection.detect(fixture.video, sensitivity: .high,
                                                     minimumShotDuration: 0, cache: nil)
        #expect(result.boundaries.isEmpty)
    }

    private final class Fixture {
        let root: URL
        var video: URL { root.appending(path: "source.mov") }
        var cache: AnalysisCache { AnalysisCache(directory: root.appending(path: "cache", directoryHint: .isDirectory)) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }
}
