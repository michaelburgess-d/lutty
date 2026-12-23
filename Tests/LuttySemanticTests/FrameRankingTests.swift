import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttySemantic

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct FrameRankingMediaTests {
    private static func writePatternedPNG(
        to url: URL,
        width: Int = 64,
        height: Int = 36,
        pixelColor: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixelColor(x, y)
                let idx = (y * width + x) * 4
                bytes[idx] = r
                bytes[idx + 1] = g
                bytes[idx + 2] = b
                bytes[idx + 3] = 255
            }
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let cgImage = ctx.makeImage(),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to write patterned PNG at \(url.path).")
        }
        CGImageDestinationAddImage(dst, cgImage, nil)
        guard CGImageDestinationFinalize(dst) else {
            throw LuttyError.message("Failed to finalize patterned PNG at \(url.path).")
        }
    }

    /// Generates a tiny 64×36, 36-frame (1.5s @ 24fps) H.264 clip with 3 visually distinct shots:
    /// Shot 0 (frames 0..11): red checkerboard
    /// Shot 1 (frames 12..23): green horizontal stripes
    /// Shot 2 (frames 24..35): blue vertical bars
    private static func writeThreeShotClip(to url: URL) async throws {
        try await writeTestVideo(
            to: url,
            width: 64,
            height: 36,
            frameRate: .rate24,
            frameCount: 36,
            colorForPixel: { frame, x, y in
                if frame < 12 {
                    let bright = ((x / 8) + (y / 6)).isMultiple(of: 2)
                    return bright ? (230, 40, 40) : (90, 20, 20)
                } else if frame < 24 {
                    let stripe = (y / 4).isMultiple(of: 2)
                    return stripe ? (40, 220, 60) : (20, 80, 30)
                } else {
                    let bar = (x / 6).isMultiple(of: 2)
                    return bar ? (40, 70, 235) : (15, 30, 95)
                }
            }
        )
    }

    @Test func endToEndModesReferencePersonalAndCacheReuseOnGeneratedClip() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-framerank-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let clipURL = tmpDir.appendingPathComponent("three-shots.mp4")
        try await Self.writeThreeShotClip(to: clipURL)
        let timeline = try await VideoFrameTimeline.load(from: clipURL)
        let target = FrameTarget(time: 0.75, start: 0, end: await timeline.duration, sourceTime: true)
        let cache = AnalysisCache(directory: tmpDir.appendingPathComponent("cache"))
        @Sendable func rank(_ pick: String, cache: AnalysisCache?, semanticModel: SemanticModel? = nil,
                            _ change: @Sendable (inout FrameOptions) -> Void = { _ in }) async throws -> [RankedTime] {
            var options = FrameOptions()
            options.pick = pick
            options.limit = 12
            change(&options)
            return try await FrameRanking.rank(source: clipURL, timeline: timeline, grade: Grade(), target: target,
                                               options: options, cache: cache, semanticModel: semanticModel)
        }

        // Best returns picks in order of time, with scores and reasons.
        let best = try await rank("best", cache: cache) { $0.count = 3 }
        #expect(best.count == 3)
        #expect(zip(best, best.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(best.allSatisfy { $0.score.isFinite && $0.score >= 0 && $0.score <= 1 && !$0.reasons.isEmpty })

        // It saves what it measured, in order of time, to be found again near the same moment.
        let fingerprint = try #require(SourceFingerprint(clipURL))
        let rankCache = FrameRankCache(cache: cache)
        func bucket() throws -> [FrameRankSample] {
            try #require(try rankCache.loadBuckets(fingerprint: fingerprint, inputProfile: Grade().input,
                                                   longEdge: FrameRankAnalysis.analysisLongEdge, bucketIndices: [0]).buckets[0])
        }
        let measured = try bucket()
        try #require(measured.count > 1)
        rankCache.saveBuckets([0: measured.reversed()], source: clipURL, fingerprint: fingerprint,
                              inputProfile: Grade().input, longEdge: FrameRankAnalysis.analysisLongEdge, generation: nil)
        #expect(try bucket().map(\.time) == measured.map(\.time))
        #expect(zip(measured, measured.dropFirst()).allSatisfy { $0.time < $1.time })
        let last = try #require(measured.last).time
        func found(near time: Double, tolerance: Double) -> Double? {
            FrameRankCache.findCachedSample(near: time, in: measured, tolerance: tolerance)?.time
        }
        #expect(found(near: last + 0.005, tolerance: 0.015) == last)
        #expect(found(near: last + 0.0005, tolerance: FrameRankCache.timestampTolerance) == nil)
        #expect(found(near: last + 9, tolerance: 0.015) == nil)

        // One for each shot.
        let perShot = try await rank("per-shot", cache: cache) { $0.count = 0 }
        #expect(perShot.count >= 2)
        #expect(zip(perShot, perShot.dropFirst()).allSatisfy { $0.time < $1.time })

        // A reference picture of the blue bars finds the last shot.
        let blueBars = tmpDir.appendingPathComponent("ref-blue.png")
        try Self.writePatternedPNG(to: blueBars) { x, _ in
            (x / 6).isMultiple(of: 2) ? (40, 70, 235) : (15, 30, 95)
        }
        let like = try await rank("visual", cache: cache) {
            $0.reference = blueBars
            $0.count = 1
        }
        #expect(like.count == 1)
        #expect(like.allSatisfy { $0.time >= 0.95 })

        // A folder with a favourite like the red checkerboard finds the first.
        let favourites = tmpDir.appendingPathComponent("favourites", isDirectory: true)
        try FileManager.default.createDirectory(at: favourites, withIntermediateDirectories: true)
        try Self.writePatternedPNG(to: favourites.appendingPathComponent("fav1.png")) { x, y in
            ((x / 8) + (y / 6)).isMultiple(of: 2) ? (230, 40, 40) : (90, 20, 20)
        }
        let personal = try await rank("personal", cache: cache) {
            $0.favourites = [favourites]
            $0.count = 1
        }
        #expect(personal.count == 1)
        #expect(personal.allSatisfy { $0.time < 0.55 })

        // Without words or a picture there is nothing to look for. Framing is found without the search model.
        await #expect(throws: LuttyError.self) { _ = try await rank("visual", cache: nil) }
        let missingModel = SemanticModel(modelDirectory: tmpDir.appendingPathComponent("missing-clip"))
        let wide = try await rank("visual", cache: cache, semanticModel: missingModel) { $0.visual = "wide shot" }
        #expect(!wide.isEmpty)
        #expect(wide.allSatisfy { $0.reasons.contains("Vision: no large face") })

        let cancelled = Task { try await rank("best", cache: nil) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
    }
}
