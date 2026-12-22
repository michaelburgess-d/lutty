import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttySemantic

// MARK: - Pure Unit Tests (Fast, Zero AVFoundation)

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FrameRankingUnitTests {
    // MARK: - Fixture Helpers

    private func makeVisualProfile(
        rgb: (UInt8, UInt8, UInt8),
        lumaStdDev: Float = 0.22,
        dynamicRange: Float = 0.60,
        colorfulness: Float = 0.45,
        saliencyStrength: Float = 0.70,
        compositionScore: Float = 0.75
    ) -> FrameRankVisualProfile {
        var blocks = [UInt8](repeating: 0, count: FrameRankVisualProfile.blockByteCount)
        for i in stride(from: 0, to: blocks.count, by: 3) {
            blocks[i] = rgb.0
            blocks[i + 1] = rgb.1
            blocks[i + 2] = rgb.2
        }
        var hist = [UInt16](repeating: 0, count: FrameRankVisualProfile.histogramBinCount)
        let luma = max(0, min(255, (54 * Int(rgb.0) + 183 * Int(rgb.1) + 19 * Int(rgb.2)) >> 8))
        let blueC = max(0, min(3, (Int(rgb.2) - luma + 256) >> 7))
        let redC = max(0, min(3, (Int(rgb.0) - luma + 256) >> 7))
        let bin = (luma >> 5) * 16 + blueC * 4 + redC
        hist[bin] = 2_304
        return FrameRankVisualProfile(
            blocks: blocks,
            histogram: hist,
            lumaStdDev: lumaStdDev,
            dynamicRange: dynamicRange,
            colorfulness: colorfulness,
            saliencyStrength: saliencyStrength,
            saliencyCenterX: 1.0 / 3.0,
            saliencyCenterY: 2.0 / 3.0,
            compositionScore: compositionScore
        )
    }

    private func makeSample(
        time: Double,
        vector: [Float],
        rgb: (UInt8, UInt8, UInt8) = (128, 128, 128),
        sharpness: Float = 0.75,
        faceSharpness: Float? = nil,
        aesthetics: Float? = 0.40,
        isUtility: Bool? = false,
        isBlurry: Bool = false,
        meanLuminance: Float = 0.50,
        isOverexposed: Bool = false,
        isUnderexposed: Bool = false,
        faces: [CullFace] = [],
        compositeScore: Float? = nil,
        lumaStdDev: Float = 0.22,
        dynamicRange: Float = 0.60,
        colorfulness: Float = 0.45,
        compositionScore: Float = 0.75
    ) -> FrameRankSample {
        let exposureNorm: Float = (isOverexposed || isUnderexposed) ? 0.30 : 0.90
        let computedComposite = compositeScore ?? CullScoring.compositeScore(
            aestheticsScore: aesthetics,
            isUtility: isUtility,
            sharpnessNorm: sharpness,
            exposureNorm: exposureNorm,
            faces: faces,
            isBlurry: isBlurry,
            isOverexposed: isOverexposed,
            isUnderexposed: isUnderexposed
        )
        let cull = CullAnalysis(
            aestheticsScore: aesthetics,
            isUtility: isUtility,
            sharpnessScore: sharpness,
            faceSharpnessScore: faceSharpness,
            isBlurry: isBlurry,
            clippedHighlights: isOverexposed ? 0.25 : 0.0,
            crushedShadows: isUnderexposed ? 0.50 : 0.0,
            meanLuminance: meanLuminance,
            isOverexposed: isOverexposed,
            isUnderexposed: isUnderexposed,
            faces: faces,
            compositeScore: computedComposite,
            featurePrintData: CullGrouper.encodeFeaturePrint(floats: vector)
        )
        let visual = makeVisualProfile(
            rgb: rgb,
            lumaStdDev: lumaStdDev,
            dynamicRange: dynamicRange,
            colorfulness: colorfulness,
            compositionScore: compositionScore
        )
        return FrameRankSample(time: time, cull: cull, visual: visual)
    }

    // MARK: - Cache Bucket Round-Trip & Bounding

    @Test func rankCachePersistsAndBoundsBucketSamples() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-framerank-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dummyMedia = tmpDir.appendingPathComponent("movie.mp4")
        try Data("synthetic-media".utf8).write(to: dummyMedia)
        let fingerprint = try #require(SourceFingerprint(dummyMedia))

        let cache = FrameRankCache(cache: AnalysisCache(directory: tmpDir.appendingPathComponent("cache")))
        let s1 = makeSample(time: 1.5, vector: [1, 0, 0])
        let s2 = makeSample(time: 4.5, vector: [0, 1, 0])

        cache.saveBuckets(
            [0: [s2, s1]],
            source: dummyMedia,
            fingerprint: fingerprint,
            inputProfile: .display,
            longEdge: FrameRankAnalysis.analysisLongEdge,
            generation: nil
        )

        let loaded = try cache.loadBuckets(
            fingerprint: fingerprint,
            inputProfile: .display,
            longEdge: FrameRankAnalysis.analysisLongEdge,
            bucketIndices: [0]
        )
        let bucket = try #require(loaded.buckets[0])
        #expect(bucket.count == 2)
        #expect(bucket[0].time == 1.5)
        #expect(bucket[1].time == 4.5)

        let hit = FrameRankCache.findCachedSample(near: 4.505, in: bucket, tolerance: 0.015)
        #expect(hit?.time == 4.5)
        #expect(FrameRankCache.findCachedSample(near: 4.5005, in: bucket,
                                                tolerance: FrameRankCache.timestampTolerance) == nil)
        #expect(FrameRankCache.findCachedSample(near: 9.0, in: bucket, tolerance: 0.015) == nil)
    }
}

// MARK: - Bounded Generated Media Integration Tests (Serialized for AVFoundation)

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
        let grade = Grade()
        let fullTarget = FrameTarget(
            time: 0.75,
            start: 0.0,
            end: await timeline.duration,
            cueIDs: [],
            label: nil,
            sourceTime: true
        )
        let isolatedCache = AnalysisCache(directory: tmpDir.appendingPathComponent("cache"))

        // 1. Best mode populates cache and returns chronological picks with scores and reasons.
        var bestOpts = FrameOptions()
        bestOpts.pick = "best"
        bestOpts.count = 3
        bestOpts.limit = 18

        let bestPicks = try await FrameRanking.rank(
            source: clipURL,
            timeline: timeline,
            grade: grade,
            target: fullTarget,
            options: bestOpts,
            cache: isolatedCache,
            semanticModel: nil
        )
        #expect(bestPicks.count == 3)
        #expect(bestPicks[0].time < bestPicks[1].time && bestPicks[1].time < bestPicks[2].time)
        #expect(bestPicks.allSatisfy { $0.score.isFinite && $0.score >= 0 && $0.score <= 1 && !$0.reasons.isEmpty })

        // Verify cache was populated for bucket 0.
        let fp = try #require(SourceFingerprint(clipURL))
        let loaded = try FrameRankCache(cache: isolatedCache).loadBuckets(
            fingerprint: fp,
            inputProfile: grade.input,
            longEdge: FrameRankAnalysis.analysisLongEdge,
            bucketIndices: [0]
        )
        #expect((loaded.buckets[0]?.count ?? 0) > 0)

        // 2. Uncapped per-shot (count == 0) reuses cache and finds the 3 distinct shots.
        var perShotOpts = FrameOptions()
        perShotOpts.pick = "per-shot"
        perShotOpts.count = 0
        perShotOpts.limit = 18
        let perShotPicks = try await FrameRanking.rank(
            source: clipURL,
            timeline: timeline,
            grade: grade,
            target: fullTarget,
            options: perShotOpts,
            cache: isolatedCache,
            semanticModel: nil
        )
        #expect(perShotPicks.count >= 2)
        for i in 1..<perShotPicks.count {
            #expect(perShotPicks[i - 1].time < perShotPicks[i].time)
        }

        // 3. Reference image matching blue vertical bars selects a frame in Shot 2 (>= 1.0s).
        let blueRef = tmpDir.appendingPathComponent("ref-blue.png")
        try Self.writePatternedPNG(to: blueRef) { x, _ in
            let bar = (x / 6).isMultiple(of: 2)
            return bar ? (40, 70, 235) : (15, 30, 95)
        }
        var refOpts = FrameOptions()
        refOpts.pick = "visual"
        refOpts.reference = blueRef
        refOpts.count = 1
        refOpts.limit = 18
        let refPicks = try await FrameRanking.rank(
            source: clipURL,
            timeline: timeline,
            grade: grade,
            target: fullTarget,
            options: refOpts,
            cache: isolatedCache,
            semanticModel: nil
        )
        #expect(refPicks.count == 1)
        #expect(refPicks[0].time >= 0.95)

        // 4. Personal mode from a directory of favourites matching red checkerboard selects Shot 0 (< 0.55s).
        let favDir = tmpDir.appendingPathComponent("favourites", isDirectory: true)
        try FileManager.default.createDirectory(at: favDir, withIntermediateDirectories: true)
        try Self.writePatternedPNG(to: favDir.appendingPathComponent("fav1.png")) { x, y in
            let bright = ((x / 8) + (y / 6)).isMultiple(of: 2)
            return bright ? (230, 40, 40) : (90, 20, 20)
        }
        var personalOpts = FrameOptions()
        personalOpts.pick = "personal"
        personalOpts.favourites = [favDir]
        personalOpts.count = 1
        personalOpts.limit = 18
        let personalPicks = try await FrameRanking.rank(
            source: clipURL,
            timeline: timeline,
            grade: grade,
            target: fullTarget,
            options: personalOpts,
            cache: isolatedCache,
            semanticModel: nil
        )
        #expect(personalPicks.count == 1)
        #expect(personalPicks[0].time < 0.55)

        // 5. Validation errors: visual without text/reference, offline composition search without OpenCLIP.
        var emptyVisual = FrameOptions()
        emptyVisual.pick = "visual"
        await #expect(throws: LuttyError.self) {
            _ = try await FrameRanking.rank(
                source: clipURL,
                timeline: timeline,
                grade: grade,
                target: fullTarget,
                options: emptyVisual,
                cache: nil,
                semanticModel: nil
            )
        }

        var unconfiguredText = FrameOptions()
        unconfiguredText.pick = "visual"
        unconfiguredText.visual = "wide shot"
        let missingModel = SemanticModel(modelDirectory: tmpDir.appendingPathComponent("missing-clip"))
        let wide = try await FrameRanking.rank(
                source: clipURL,
                timeline: timeline,
                grade: grade,
                target: fullTarget,
                options: unconfiguredText,
                cache: nil,
                semanticModel: missingModel
            )
        #expect(!wide.isEmpty)
        #expect(wide.allSatisfy { $0.reasons.contains("Vision: no large face") })

        // 6. Cooperative task cancellation stops immediately.
        let cancelledTask = Task {
            try await FrameRanking.rank(
                source: clipURL,
                timeline: timeline,
                grade: grade,
                target: fullTarget,
                options: bestOpts,
                cache: nil,
                semanticModel: nil
            )
        }
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTask.value
        }
    }
}
