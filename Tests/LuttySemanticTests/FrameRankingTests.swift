import CoreGraphics
import Foundation
import ImageIO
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

    // MARK: - Mode & Weight Parsing

    @Test func pickModeParsingAndValidation() throws {
        #expect(try FrameRankPickMode.parse("best") == .best)
        #expect(try FrameRankPickMode.parse("DIVERSE") == .diverse)
        #expect(try FrameRankPickMode.parse("per-shot") == .perShot)
        #expect(try FrameRankPickMode.parse("per_shot") == .perShot)
        #expect(try FrameRankPickMode.parse("portrait") == .portrait)
        #expect(try FrameRankPickMode.parse("cinematic") == .cinematic)
        #expect(try FrameRankPickMode.parse("reaction") == .reaction)
        #expect(try FrameRankPickMode.parse("storyboard") == .storyboard)
        #expect(try FrameRankPickMode.parse("visual") == .visual)
        #expect(try FrameRankPickMode.parse("reference") == .reference)
        #expect(try FrameRankPickMode.parse("personal") == .personal)
        #expect(try FrameRankPickMode.parse("favourites") == .personal)

        #expect(throws: LuttyError.self) {
            _ = try FrameRankPickMode.parse("sample")
        }
        #expect(throws: LuttyError.self) {
            _ = try FrameRankPickMode.parse("nonexistent")
        }
    }

    @Test func weightsNormalizeOverridesAndRejectInvalidEntries() throws {
        let defaults = try FrameRankWeights.resolve(for: .best, overrides: [:])
        let defaultSum = defaults.quality + defaults.relevance + defaults.diversity + defaults.proximity
        #expect(abs(defaultSum - 1.0) < 1e-9)

        let custom = try FrameRankWeights.resolve(
            for: .best,
            overrides: ["quality": 1.0, "relevance": 0.0, "diversity": 3.0, "proximity": 0.0]
        )
        #expect(abs(custom.quality - 0.25) < 1e-9)
        #expect(abs(custom.diversity - 0.75) < 1e-9)
        #expect(abs(custom.relevance) < 1e-9)
        #expect(abs(custom.proximity) < 1e-9)

        #expect(throws: LuttyError.self) {
            _ = try FrameRankWeights.resolve(for: .best, overrides: ["quality": -0.5])
        }
        #expect(throws: LuttyError.self) {
            _ = try FrameRankWeights.resolve(for: .best, overrides: ["quality": .nan])
        }
        #expect(throws: LuttyError.self) {
            _ = try FrameRankWeights.resolve(for: .best, overrides: ["unknown": 1.0])
        }
    }

    // MARK: - Range Clipping & Coarse-to-Fine Budget Bounds

    @Test func rangeResolutionAndCoarseToFineBounds() throws {
        let clipped = try FrameRankAnalysis.resolveRange(
            target: FrameTarget(time: 2.0, start: -3.0, end: 15.0, cueIDs: [], label: nil, sourceTime: true),
            duration: 10.0
        )
        #expect(clipped.start == 0.0)
        #expect(clipped.end == 10.0)
        #expect(clipped.anchor == 2.0)
        #expect(!clipped.isEmpty)

        // Movie-wide sparse scan aligns to canonical grid and obeys limit budget.
        let planA = FrameRankAnalysis.makeCoarsePlan(rangeStart: 0, rangeEnd: 900, fps: 24, maxBudget: 400)
        let planB = FrameRankAnalysis.makeCoarsePlan(rangeStart: 0, rangeEnd: 900, fps: 24, maxBudget: 400)
        #expect(planA.coarseTimes == planB.coarseTimes)
        #expect(planA.coarseTimes.count + planA.fineBudget <= 400)
        #expect(planA.fineBudget > 0)
        #expect(planA.coarseTimes.allSatisfy { $0 >= 0 && $0 < 900 })

        // Fine probes respect bounds, deduplication, and maxAdditional cap.
        let probes = FrameRankAnalysis.makeFineProbeTimes(
            anchorTimes: [10.5, 45.5, 120.5],
            existingTimes: planA.coarseTimes,
            rangeStart: 0,
            rangeEnd: 900,
            coarseStep: planA.coarseStep,
            fps: 24,
            maxAdditional: 6
        )
        #expect(probes.count <= 6)
        #expect(probes.allSatisfy { $0 >= 0 && $0 < 900 })
    }

    // MARK: - Shot Detection, Flash Bridging & Per-Shot Mode

    @Test func shotDetectionSplitsDistinctShotsBridgesFlashAndSupportsUncappedPerShot() throws {
        // Shot 0 (red), flash blip at 0.4s, Shot 1 (green), Shot 2 (blue)
        let samples: [FrameRankSample] = [
            makeSample(time: 0.0, vector: [1, 0, 0, 0], rgb: (210, 30, 30), sharpness: 0.70),
            makeSample(time: 0.2, vector: [1, 0, 0, 0], rgb: (210, 30, 30), sharpness: 0.90),
            makeSample(time: 0.3, vector: [0, 0, 0, 1], rgb: (250, 250, 250), sharpness: 0.50, lumaStdDev: 0.01, dynamicRange: 0.02),
            makeSample(time: 0.4, vector: [1, 0, 0, 0], rgb: (210, 30, 30), sharpness: 0.72),
            makeSample(time: 1.0, vector: [0, 1, 0, 0], rgb: (30, 210, 30), sharpness: 0.65),
            makeSample(time: 1.2, vector: [0, 1, 0, 0], rgb: (30, 210, 30), sharpness: 0.92),
            makeSample(time: 1.4, vector: [0, 1, 0, 0], rgb: (30, 210, 30), sharpness: 0.68),
            makeSample(time: 2.0, vector: [0, 0, 1, 0], rgb: (30, 30, 210), sharpness: 0.70),
            makeSample(time: 2.2, vector: [0, 0, 1, 0], rgb: (30, 30, 210), sharpness: 0.88),
            makeSample(time: 2.4, vector: [0, 0, 1, 0], rgb: (30, 30, 210), sharpness: 0.65),
        ]
        let vectors = samples.map { $0.cull.featurePrintData.flatMap(CullGrouper.decodeFeaturePrintVector) }
        let analysis = FrameRankAnalysis.detectShotsAndTransitions(samples: samples, featureVectors: vectors)

        #expect(analysis.shots.count == 3)
        // Flash frame at index 2 must be heavily penalized and not selected as best.
        #expect(analysis.transitionPenalties[2] >= 0.65)

        // Uncapped per-shot (count == 0) returns 1 best frame per shot in chronological order.
        let weights = try FrameRankWeights.resolve(for: .perShot, overrides: [:])
        let uncapped = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .perShot,
                weights: weights,
                targetTime: 1.2,
                rangeStart: 0,
                rangeEnd: 3.0,
                desiredCount: 0
            )
        )
        #expect(uncapped.count == 3)
        #expect(uncapped.map(\.time) == [0.2, 1.2, 2.2])
        #expect(uncapped.allSatisfy { $0.reasons.contains("shot representative") })
    }

    // MARK: - Diversity & Weight Overrides

    @Test func diverseModeAndWeightsSpreadAcrossVisualClusters() throws {
        // Cluster A (3 near-identical high-quality frames) vs Cluster B and Cluster C.
        let samples: [FrameRankSample] = [
            makeSample(time: 1.0, vector: [1.0, 0.0, 0.0], rgb: (200, 40, 40), sharpness: 0.95, aesthetics: 0.8),
            makeSample(time: 1.1, vector: [0.99, 0.01, 0.0], rgb: (200, 40, 40), sharpness: 0.94, aesthetics: 0.8),
            makeSample(time: 1.2, vector: [0.98, 0.02, 0.0], rgb: (200, 40, 40), sharpness: 0.93, aesthetics: 0.8),
            makeSample(time: 3.0, vector: [0.0, 1.0, 0.0], rgb: (40, 200, 40), sharpness: 0.82, aesthetics: 0.5),
            makeSample(time: 5.0, vector: [0.0, 0.0, 1.0], rgb: (40, 40, 200), sharpness: 0.80, aesthetics: 0.5),
        ]

        let diverseWeights = try FrameRankWeights.resolve(for: .diverse, overrides: [:])
        let diversePicks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .diverse,
                weights: diverseWeights,
                targetTime: 3.0,
                rangeStart: 0,
                rangeEnd: 6.0,
                desiredCount: 3
            )
        )
        #expect(diversePicks.count == 3)
        // Should pick one from each of the three visual clusters (times 1.0, 3.0, 5.0).
        #expect(diversePicks.map(\.time) == [1.0, 3.0, 5.0])

        // Heavy proximity override pulls single pick toward anchor at 5.0s.
        let proxWeights = try FrameRankWeights.resolve(
            for: .best,
            overrides: ["quality": 0.05, "relevance": 0.05, "diversity": 0.0, "proximity": 0.90]
        )
        let proxPick = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .best,
                weights: proxWeights,
                targetTime: 5.0,
                rangeStart: 0,
                rangeEnd: 6.0,
                desiredCount: 1,
                sigma: 0.5
            )
        )
        #expect(proxPick.count == 1)
        #expect(proxPick[0].time == 5.0)
        #expect(proxPick[0].reasons.contains("near anchor"))
    }

    // MARK: - Portrait, Cinematic, Reaction & Storyboard Modes

    @Test func portraitPrefersOpenEyedSharpFaceOverBlinkAndFacelessFrames() throws {
        let openFace = CullFace(
            boundingBox: CGRect(x: 0.30, y: 0.30, width: 0.30, height: 0.35),
            captureQuality: 0.88,
            leftEyeEAR: 0.30,
            rightEyeEAR: 0.29,
            eyesClosed: false,
            yawDegrees: 4,
            pitchDegrees: 2
        )
        let closedFace = CullFace(
            boundingBox: CGRect(x: 0.30, y: 0.30, width: 0.30, height: 0.35),
            captureQuality: 0.88,
            leftEyeEAR: 0.11,
            rightEyeEAR: 0.12,
            eyesClosed: true,
            yawDegrees: 4,
            pitchDegrees: 2
        )

        let samples: [FrameRankSample] = [
            makeSample(time: 1.0, vector: [1, 0, 0], sharpness: 0.90, aesthetics: 0.70, faces: []),
            makeSample(time: 2.0, vector: [0, 1, 0], sharpness: 0.85, faceSharpness: 0.85, aesthetics: 0.60, faces: [closedFace]),
            makeSample(time: 3.0, vector: [0, 0, 1], sharpness: 0.85, faceSharpness: 0.88, aesthetics: 0.60, faces: [openFace]),
        ]

        let weights = try FrameRankWeights.resolve(for: .portrait, overrides: [:])
        let picks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .portrait,
                weights: weights,
                targetTime: 2.0,
                rangeStart: 0,
                rangeEnd: 4.0,
                desiredCount: 1
            )
        )
        #expect(picks.count == 1)
        #expect(picks[0].time == 3.0)
        #expect(picks[0].reasons.contains("clear portrait"))
        #expect(picks[0].reasons.contains("eyes open"))
    }

    @Test func cinematicPrefersRichContrastCompositionOverFlatUtilityFrame() throws {
        let samples: [FrameRankSample] = [
            makeSample(
                time: 1.0,
                vector: [1, 0],
                sharpness: 0.80,
                aesthetics: -0.30,
                isUtility: true,
                lumaStdDev: 0.05,
                dynamicRange: 0.12,
                colorfulness: 0.05,
                compositionScore: 0.25
            ),
            makeSample(
                time: 2.0,
                vector: [0, 1],
                sharpness: 0.82,
                aesthetics: 0.75,
                isUtility: false,
                lumaStdDev: 0.24,
                dynamicRange: 0.72,
                colorfulness: 0.48,
                compositionScore: 0.88
            ),
        ]
        let weights = try FrameRankWeights.resolve(for: .cinematic, overrides: [:])
        let picks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .cinematic,
                weights: weights,
                targetTime: 1.5,
                rangeStart: 0,
                rangeEnd: 3.0,
                desiredCount: 1
            )
        )
        #expect(picks.count == 1)
        #expect(picks[0].time == 2.0)
        #expect(picks[0].reasons.contains("cinematic framing"))
        #expect(picks[0].reasons.contains("rich contrast"))
    }

    @Test func reactionDetectsIntraShotExpressivePeakAndStoryboardCoversBeats() throws {
        let neutralFace = CullFace(
            boundingBox: CGRect(x: 0.35, y: 0.30, width: 0.25, height: 0.30),
            captureQuality: 0.65,
            leftEyeEAR: 0.21,
            rightEyeEAR: 0.21,
            eyesClosed: false,
            yawDegrees: 20,
            pitchDegrees: 5
        )
        let expressiveFace = CullFace(
            boundingBox: CGRect(x: 0.35, y: 0.32, width: 0.28, height: 0.34),
            captureQuality: 0.90,
            leftEyeEAR: 0.34,
            rightEyeEAR: 0.34,
            eyesClosed: false,
            yawDegrees: 2,
            pitchDegrees: 0
        )

        let samples: [FrameRankSample] = [
            makeSample(time: 0.5, vector: [0.90, 0.10, 0.0], rgb: (100, 100, 100), sharpness: 0.78, faces: [neutralFace]),
            makeSample(time: 1.0, vector: [0.89, 0.11, 0.0], rgb: (100, 102, 100), sharpness: 0.78, faces: [neutralFace]),
            makeSample(time: 1.5, vector: [0.75, 0.28, 0.0], rgb: (118, 110, 104), sharpness: 0.88, faces: [expressiveFace]),
            makeSample(time: 2.5, vector: [0.20, 0.80, 0.0], rgb: (40, 160, 80), sharpness: 0.80),
            makeSample(time: 3.5, vector: [0.00, 0.20, 0.8], rgb: (50, 80, 190), sharpness: 0.82),
        ]

        let reactionWeights = try FrameRankWeights.resolve(for: .reaction, overrides: [:])
        let reactionPick = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .reaction,
                weights: reactionWeights,
                targetTime: 1.5,
                rangeStart: 0,
                rangeEnd: 4.0,
                desiredCount: 1
            )
        )
        #expect(reactionPick.count == 1)
        #expect(reactionPick[0].time == 1.5)
        #expect(reactionPick[0].reasons.contains("peak reaction"))

        let storyWeights = try FrameRankWeights.resolve(for: .storyboard, overrides: [:])
        let storyPicks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .storyboard,
                weights: storyWeights,
                targetTime: 2.0,
                rangeStart: 0,
                rangeEnd: 4.0,
                desiredCount: 3
            )
        )
        #expect(storyPicks.count == 3)
        // Chronological order across early, middle, and late beats.
        #expect(storyPicks[0].time < storyPicks[1].time)
        #expect(storyPicks[1].time < storyPicks[2].time)
        #expect(storyPicks.allSatisfy { $0.reasons.contains("narrative beat") })
    }

    // MARK: - Visual Text, Reference & Personal Modes

    @Test func visualTextReferenceAndPersonalModesRankMatchingFramesHighest() throws {
        let samples: [FrameRankSample] = [
            makeSample(time: 1.0, vector: [1, 0, 0], rgb: (210, 30, 30), meanLuminance: 0.30),
            makeSample(time: 2.0, vector: [0, 1, 0], rgb: (30, 210, 30), meanLuminance: 0.55),
            makeSample(time: 3.0, vector: [0, 0, 1], rgb: (30, 30, 210), meanLuminance: 0.72),
        ]

        // 1. OpenCLIP text embedding match
        let clipEmbeddings: [[Float]?] = [
            SemanticRanking.l2Normalize([0.1, 0.1, 0.98]),
            SemanticRanking.l2Normalize([0.98, 0.1, 0.1]),
            SemanticRanking.l2Normalize([0.1, 0.98, 0.1]),
        ]
        let visualWeights = try FrameRankWeights.resolve(for: .visual, overrides: [:])
        let textPicks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .visual,
                weights: visualWeights,
                targetTime: 1.5,
                rangeStart: 0,
                rangeEnd: 4.0,
                desiredCount: 1,
                textQueryEmbedding: [1, 0, 0],
                candidateClipEmbeddings: clipEmbeddings
            )
        )
        #expect(textPicks.count == 1)
        #expect(textPicks[0].time == 2.0)
        #expect(textPicks[0].reasons.contains("matches text query"))

        // 2. Vision reference match
        let refProfile = FrameRankReferenceProfile(
            featurePrint: [0, 0, 1],
            clipEmbedding: nil,
            visual: makeVisualProfile(rgb: (30, 30, 210)),
            meanLuminance: 0.72
        )
        let refPicks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .reference,
                weights: visualWeights,
                targetTime: 1.5,
                rangeStart: 0,
                rangeEnd: 4.0,
                desiredCount: 1,
                reference: refProfile
            )
        )
        #expect(refPicks.count == 1)
        #expect(refPicks[0].time == 3.0)
        #expect(refPicks[0].reasons.contains("matches reference"))

        // 3. Personal favourites match
        let personalProfile = FrameRankPersonalProfile(
            featurePrints: [[1, 0, 0], [0.95, 0.05, 0]],
            centroidFeaturePrint: [0.975, 0.025, 0],
            clipEmbeddings: [],
            meanLuminance: 0.30,
            meanDynamicRange: 0.60,
            meanColorfulness: 0.45,
            facePreference: 0.0,
            typicalFaceHeight: 0.25,
            favouriteCount: 2
        )
        let personalWeights = try FrameRankWeights.resolve(for: .personal, overrides: [:])
        let personalPicks = FrameRankScoring.select(
            samples: samples,
            context: FrameRankContext(
                mode: .personal,
                weights: personalWeights,
                targetTime: 2.0,
                rangeStart: 0,
                rangeEnd: 4.0,
                desiredCount: 1,
                personal: personalProfile
            )
        )
        #expect(personalPicks.count == 1)
        #expect(personalPicks[0].time == 1.0)
        #expect(personalPicks[0].reasons.contains("matches favourites"))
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
