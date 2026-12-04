import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ShotDetectionTests {
    @Test func reportsExactNTSCBoundaryTimes() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video, frameRate: .ntsc29_97, frameCount: 90) { frame in
            let level: UInt8 = frame < 24 ? 32 : (frame < 54 ? 216 : 81)
            return (level, level, level)
        }

        let result = try await ShotDetection.detect(fixture.video, cache: nil)
        #expect(result.boundaries.map(\.sourceTime) == [
            CMTime(value: 24 * 1001, timescale: 30_000),
            CMTime(value: 54 * 1001, timescale: 30_000),
        ])
        let asset = AVURLAsset(url: fixture.video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let sourceDuration = try await asset.load(.duration)
        #expect(result.sourceDuration == sourceDuration)
        #expect(result.boundaries.allSatisfy { (0...1).contains($0.score) })
    }

    @Test func detectsSpatialCutWithTheSameColourDistribution() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video, frameCount: 60, colorForPixel: { frame, x, _ in
            let level: UInt8 = (frame < 30) == (x < 32) ? 24 : 225
            return (level, level, level)
        })
        let result = try await ShotDetection.detect(fixture.video, cache: nil)
        #expect(result.boundaries.map(\.sourceTime) == [CMTime(value: 1, timescale: 1)])
    }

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

    @Test func cachePreservesScoresAndReprojectsSensitivityAndSpacing() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video, frameRate: .ntsc29_97, frameCount: 90) { frame in
            let level: UInt8 = frame < 30 ? 38 : (frame < 42 ? 78 : 225)
            return (level, level, level)
        }
        let fresh = try await ShotDetection.detect(fixture.video, sensitivity: .high,
                                                    minimumShotDuration: 0, cache: nil)
        let initial = try await ShotDetection.detect(fixture.video, sensitivity: .high,
                                                      minimumShotDuration: 0, cache: fixture.cache)
        let cached = try await ShotDetection.detect(fixture.video, sensitivity: .high,
                                                     minimumShotDuration: 0, cache: fixture.cache)
        try #require(fresh.boundaries.count == 2)
        for result in [initial, cached] {
            #expect(result.sourceDuration.value == fresh.sourceDuration.value)
            #expect(result.sourceDuration.timescale == fresh.sourceDuration.timescale)
            #expect(result.boundaries.map(\.sourceTime.value) == fresh.boundaries.map(\.sourceTime.value))
            #expect(result.boundaries.map(\.sourceTime.timescale) == fresh.boundaries.map(\.sourceTime.timescale))
            #expect(result.boundaries.map(\.score) == fresh.boundaries.map(\.score))
        }

        let low = try await ShotDetection.detect(fixture.video, sensitivity: .low, cache: fixture.cache)
        let strongerCut = CMTime(value: 42 * 1001, timescale: 30_000)
        #expect(low.boundaries.map(\.sourceTime) == [strongerCut])
        let spaced = try await ShotDetection.detect(fixture.video, sensitivity: .high, cache: fixture.cache)
        #expect(spaced.boundaries.map(\.sourceTime) == [strongerCut])
        let tooShort = try await ShotDetection.detect(fixture.video, sensitivity: .high,
                                                       minimumShotDuration: 1.5, cache: fixture.cache)
        #expect(tooShort.boundaries.isEmpty)
        #expect(try fixture.cache.stats(feature: "shots.heuristic").entries == 1)
    }

    @Test func cancelledDetectionDoesNotPublishCacheData() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video)
        let video = fixture.video
        let cache = fixture.cache
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ShotDetection.detect(video, cache: cache)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try cache.stats(feature: "shots.heuristic").entries == 0)
    }

    @Test func readerStopsBetweenFramesOnCancellation() async throws {
        let fixture = try Fixture()
        try await writeTestVideo(to: fixture.video)
        let video = fixture.video
        let cancelled = Task {
            try await Self.cancelDuringRead(video, on: MediaReaderQueue("test.shots.cancel"))
        }
        try await cancelled.value
    }

    @Test func rejectsMKVAndInvalidMinimumDuration() async {
        let video = URL(fileURLWithPath: "/unused-shot-input.mov")
        for invalid in [-0.1, Double.infinity, Double.nan] {
            await #expect(throws: LuttyError.self) {
                try await ShotDetection.detect(video, minimumShotDuration: invalid, cache: nil)
            }
        }
        let mkv = URL(fileURLWithPath: "/unused-shot-input.MKV")
        await #expect(throws: LuttyError.self) { try await ShotDetection.detect(mkv, cache: nil) }
    }

    private static func cancelDuringRead(_ video: URL, on queue: isolated MediaReaderQueue) async throws {
        var frames = 0
        do {
            _ = try await SourceFrameReader.read(video, deadline: ContinuousClock.now + .seconds(15),
                                                 on: queue) { _, _ in
                frames += 1
                if frames == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            Issue.record("The native reader continued after cancellation.")
        } catch is CancellationError {
            #expect(frames == 3)
        }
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
